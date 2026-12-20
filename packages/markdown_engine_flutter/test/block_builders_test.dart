import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show blockUsesConsumerPositionBuilder;
import 'package:markdown_engine_flutter/src/block_selection.dart'
    show blockNeedsOwnSelectionContainer;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show hasConsumerNodeBuilders, hasInlineConsumerBuilders;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, canUseStreamingCanvasDelegates;

String _corpus(String name) =>
    File('../../corpus/github/inputs/$name.md').readAsStringSync();

Future<void> _pump(WidgetTester tester, Widget body) async {
  await tester.binding.setSurfaceSize(const Size(800, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
  await tester.pump();
  await tester.pump();
}

/// Mounts a source in each host that reaches the block builders.
final Map<
  String,
  Widget Function(String, MarkdownBuilderDelegates, MarkdownOptions)
>
_hosts =
    <
      String,
      Widget Function(String, MarkdownBuilderDelegates, MarkdownOptions)
    >{
      'scrollable view': (
        String src,
        MarkdownBuilderDelegates d,
        MarkdownOptions o,
      ) => MarkdownView(src, options: o, delegates: d),
      'non-scrollable view': (
        String src,
        MarkdownBuilderDelegates d,
        MarkdownOptions o,
      ) => MarkdownView(src, options: o, delegates: d, scrollable: false),
      'document view':
          (String src, MarkdownBuilderDelegates d, MarkdownOptions o) =>
              MarkdownView.document(
                document: const MarkdownEngine().parse(src, options: o),
                delegates: d,
              ),
      'sliver': (String src, MarkdownBuilderDelegates d, MarkdownOptions o) =>
          CustomScrollView(
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: const MarkdownEngine().parse(src, options: o),
                delegates: d,
              ),
            ],
          ),
    };

Widget _alert(BuildContext c, AlertNode n, Widget b) => b;
Widget _notes(BuildContext c, FootnoteSectionNode n, List<Widget> w) =>
    const SizedBox();
Widget _items(BuildContext c, DefinitionListNode n, List<Widget> w) =>
    const SizedBox();
Widget _front(BuildContext c, FrontmatterNode n) => const SizedBox();
Widget _abbr(BuildContext c, AbbrInlineNode n, Widget w) => w;
Widget _notice(BuildContext c, MarkdownOmission o) => const SizedBox();
Widget _otherNotice(BuildContext c, MarkdownOmission o) => const SizedBox();

void main() {
  group('delegates value semantics', () {
    // Mutation: drop abbrBuilder (or any one of the five) from `==`, from
    // `copyWith`, or from the precomputed consumer-builder flags.
    final List<MarkdownBuilderDelegates Function()> single =
        <MarkdownBuilderDelegates Function()>[
          () => const MarkdownBuilderDelegates(alertBuilder: _alert),
          () => const MarkdownBuilderDelegates(footnoteSectionBuilder: _notes),
          () => const MarkdownBuilderDelegates(definitionListBuilder: _items),
          () => const MarkdownBuilderDelegates(frontmatterBuilder: _front),
          () => const MarkdownBuilderDelegates(abbrBuilder: _abbr),
        ];

    test('defaults are null and the flags are false', () {
      const MarkdownBuilderDelegates d = MarkdownBuilderDelegates();
      expect(d.alertBuilder, isNull);
      expect(d.footnoteSectionBuilder, isNull);
      expect(d.definitionListBuilder, isNull);
      expect(d.frontmatterBuilder, isNull);
      expect(d.abbrBuilder, isNull);
      expect(hasConsumerNodeBuilders(d), isFalse);
      expect(hasInlineConsumerBuilders(d), isFalse);
    });

    test('each builder is its own equality and flag dimension', () {
      const MarkdownBuilderDelegates base = MarkdownBuilderDelegates();
      for (int i = 0; i < single.length; i++) {
        final MarkdownBuilderDelegates d = single[i]();
        expect(d == base, isFalse, reason: 'field $i in ==');
        expect(base == d, isFalse, reason: 'field $i in == (reverse)');
        expect(d, single[i]());
        expect(d.hashCode, single[i]().hashCode);
        expect(
          base.copyWith(
            alertBuilder: d.alertBuilder,
            footnoteSectionBuilder: d.footnoteSectionBuilder,
            definitionListBuilder: d.definitionListBuilder,
            frontmatterBuilder: d.frontmatterBuilder,
            abbrBuilder: d.abbrBuilder,
          ),
          d,
        );
        expect(hasConsumerNodeBuilders(d), isTrue, reason: 'field $i');
        expect(hasInlineConsumerBuilders(d), i == 4, reason: 'field $i');
        for (int j = 0; j < single.length; j++) {
          if (i != j) {
            expect(single[i]() == single[j](), isFalse);
          }
        }
      }
    });
  });

  group('omission builder value semantics', () {
    // Mutation: leave omissionBuilder out of `==` (the unequal pairs compare
    // equal) or out of `copyWith` (the copy drops it).
    test('omissionBuilder takes part in ==, hashCode and copyWith', () {
      const MarkdownBuilderDelegates base = MarkdownBuilderDelegates();
      const MarkdownBuilderDelegates d = MarkdownBuilderDelegates(
        omissionBuilder: _notice,
      );
      expect(base.omissionBuilder, isNull);
      expect(d == base, isFalse);
      expect(base == d, isFalse);
      expect(
        d == const MarkdownBuilderDelegates(omissionBuilder: _otherNotice),
        isFalse,
      );
      expect(d, const MarkdownBuilderDelegates(omissionBuilder: _notice));
      expect(
        d.hashCode,
        const MarkdownBuilderDelegates(omissionBuilder: _notice).hashCode,
      );
      expect(base.copyWith(omissionBuilder: _notice), d);
      expect(d.copyWith(abbrBuilder: _abbr).omissionBuilder, same(_notice));
    });

    test('omissionBuilder is not a consumer node builder', () {
      // It receives an omission, never a node or a span, so it takes no part
      // in the position-capture flags.
      const MarkdownBuilderDelegates d = MarkdownBuilderDelegates(
        omissionBuilder: _notice,
      );
      expect(hasConsumerNodeBuilders(d), isFalse);
      expect(hasInlineConsumerBuilders(d), isFalse);
    });
  });

  group('alert builder', () {
    for (final MapEntry<
          String,
          Widget Function(String, MarkdownBuilderDelegates, MarkdownOptions)
        >
        host
        in _hosts.entries) {
      testWidgets('rtl-alert-bar-and-corners replaces the chrome in the '
          '${host.key}', (WidgetTester tester) async {
        // Mutation that fails this test: delete the builder branch in
        // _buildAlert, or pass SizedBox.shrink() as the body.
        final SemanticsHandle semantics = tester.ensureSemantics();
        final List<AlertNode> seen = <AlertNode>[];
        await _pump(
          tester,
          host.value(
            _corpus('rtl-alert-bar-and-corners'),
            MarkdownBuilderDelegates(
              alertBuilder: (BuildContext c, AlertNode n, Widget body) {
                seen.add(n);
                return KeyedSubtree(
                  key: const ValueKey<String>('alert'),
                  child: body,
                );
              },
            ),
            MarkdownOptions.github(),
          ),
        );
        expect(seen, hasLength(1));
        expect(seen.single.kind, AlertKind.note);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('alert')),
            matching: find.textContaining('تنبيه عربي'),
          ),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel(RegExp('Note alert')), findsNothing);
        expect(find.text('i'), findsNothing);
        semantics.dispose();
      });
    }

    testWidgets('a streaming view hands the same alert to the builder', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: reconstruct the node in one host.
      final List<AlertNode> seen = <AlertNode>[];
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: MarkdownOptions.github(),
      );
      await _pump(
        tester,
        MarkdownView.streaming(
          controller: stream,
          delegates: MarkdownBuilderDelegates(
            alertBuilder: (BuildContext c, AlertNode n, Widget body) {
              seen.add(n);
              return body;
            },
          ),
        ),
      );
      stream.append(_corpus('rtl-alert-bar-and-corners'));
      stream.finish();
      await tester.pump();
      await tester.pump();
      expect(seen, isNotEmpty);
      expect(seen.last.kind, AlertKind.note);
      expect(find.textContaining('تنبيه عربي'), findsOneWidget);
      final List<AlertNode> viaString = <AlertNode>[];
      await _pump(
        tester,
        MarkdownView(
          _corpus('rtl-alert-bar-and-corners'),
          options: MarkdownOptions.github(),
          delegates: MarkdownBuilderDelegates(
            alertBuilder: (BuildContext c, AlertNode n, Widget body) {
              viaString.add(n);
              return body;
            },
          ),
        ),
      );
      expect(viaString.last.kind, seen.last.kind);
      expect(viaString.last.title, seen.last.title);
      expect(viaString.last.children.length, seen.last.children.length);
    });

    testWidgets('alert-nested-in-blockquote reaches the builder only at any '
        'depth', (WidgetTester tester) async {
      // Mutation that fails this test: call the builder for BlockQuoteNode.
      int calls = 0;
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        alertBuilder: (BuildContext c, AlertNode n, Widget body) {
          calls++;
          return body;
        },
      );
      await _pump(
        tester,
        MarkdownView(
          _corpus('alert-nested-in-blockquote'),
          options: MarkdownOptions.github(),
          delegates: delegates,
        ),
      );
      expect(calls, 0);
      await _pump(
        tester,
        MarkdownView(
          _corpus('alert-nested-in-blockquote'),
          options: const MarkdownOptions(
            alertPlacement: MarkdownAlertPlacement.anyDepth,
          ),
          delegates: delegates,
        ),
      );
      expect(calls, 1);
    });

    test('a titled alert with a body has its own selection container, and '
        'an alert builder gives a title-only alert one', () {
      // Mutation that fails this test: drop `alertBuilder != null ||` from
      // the AlertNode rule.
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '> [!NOTE]\n> one\n',
        options: MarkdownOptions.github(),
      );
      final MarkdownBlockNode alert = doc.blocks.single;
      expect(alert, isA<AlertNode>());
      expect(
        blockNeedsOwnSelectionContainer(
          alert,
          const MarkdownBuilderDelegates(),
          showFrontmatter: true,
        ),
        isTrue,
      );
      final MarkdownBlockNode titleOnly = const MarkdownEngine()
          .parse('> [!NOTE]\n', options: MarkdownOptions.github())
          .blocks
          .single;
      expect(titleOnly, isA<AlertNode>());
      expect((titleOnly as AlertNode).children, isEmpty);
      expect(
        blockNeedsOwnSelectionContainer(
          titleOnly,
          const MarkdownBuilderDelegates(),
          showFrontmatter: true,
        ),
        isFalse,
      );
      expect(
        blockNeedsOwnSelectionContainer(
          titleOnly,
          MarkdownBuilderDelegates(
            alertBuilder: (BuildContext c, AlertNode n, Widget b) => b,
          ),
          showFrontmatter: true,
        ),
        isTrue,
      );
    });

    testWidgets('a builder that labels itself is the only labelled node', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: wrap the builder result in the engine's
      // own alert Semantics.
      final SemanticsHandle semantics = tester.ensureSemantics();
      await _pump(
        tester,
        MarkdownView(
          _corpus('rtl-alert-bar-and-corners'),
          options: MarkdownOptions.github(),
          delegates: MarkdownBuilderDelegates(
            alertBuilder: (BuildContext c, AlertNode n, Widget body) =>
                Semantics(container: true, label: 'Mine', child: body),
          ),
        ),
      );
      expect(find.bySemanticsLabel(RegExp('^Mine')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Note alert')), findsNothing);
      semantics.dispose();
    });
  });

  group('footnote section builder', () {
    testWidgets('look-footnote-section-muted-gutter hands over the notes', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: pass a rebuilt list without
      // _buildFootnoteDefinition, or an empty list.
      List<Widget>? received;
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        MarkdownView(
          _corpus('look-footnote-section-muted-gutter'),
          controller: controller,
          delegates: MarkdownBuilderDelegates(
            footnoteSectionBuilder:
                (BuildContext c, FootnoteSectionNode n, List<Widget> notes) {
                  received = notes;
                  return Column(
                    key: const ValueKey<String>('notes'),
                    children: notes,
                  );
                },
          ),
        ),
      );
      expect(received, hasLength(2));
      final Finder section = find.byKey(const ValueKey<String>('notes'));
      expect(
        find.descendant(
          of: section,
          matching: find.textContaining('First footnote note text'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: section,
          matching: find.textContaining('Second footnote note text'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: section, matching: find.textContaining('\u21A9')),
        findsWidgets,
      );
      expect(await controller.scrollToAnchor('fn-1'), isTrue);
      expect(await controller.scrollToAnchor('fn-2'), isTrue);
    });
  });

  group('definition list builder', () {
    testWidgets('rtl-definition-list-indent hands over one item per group', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: pass one merged widget, or drop the
      // term.
      List<Widget>? received;
      DefinitionListNode? node;
      await _pump(
        tester,
        Directionality(
          textDirection: TextDirection.rtl,
          child: MarkdownView(
            _corpus('rtl-definition-list-indent'),
            options: MarkdownOptions.extended(),
            delegates: MarkdownBuilderDelegates(
              definitionListBuilder:
                  (BuildContext c, DefinitionListNode n, List<Widget> items) {
                    node = n;
                    received = items;
                    return Column(
                      key: const ValueKey<String>('defs'),
                      children: items,
                    );
                  },
            ),
          ),
        ),
      );
      expect(received, hasLength(node!.groups.length));
      final Finder list = find.byKey(const ValueKey<String>('defs'));
      expect(
        find.descendant(of: list, matching: find.text('مصطلح')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: list, matching: find.textContaining('تعريف عربي')),
        findsOneWidget,
      );
    });
  });

  group('frontmatter builder', () {
    testWidgets('frontmatter-nested-yaml replaces the card', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: ignore the builder, or call it when
      // showFrontmatter is false.
      final List<FrontmatterNode> seen = <FrontmatterNode>[];
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        frontmatterBuilder: (BuildContext c, FrontmatterNode n) {
          seen.add(n);
          return const Text('custom card');
        },
      );
      await _pump(
        tester,
        MarkdownView(
          _corpus('frontmatter-nested-yaml'),
          options: MarkdownOptions.github(),
          delegates: delegates,
        ),
      );
      expect(seen, hasLength(1));
      expect(seen.single.format, 'yaml');
      expect(seen.single.entries.keys, <String>['title', 'author', 'summary']);
      expect(seen.single.entries['author'], <String, Object?>{
        'name': 'Ada Lovelace',
        'role': 'Maintainer',
      });
      expect(
        seen.single.entries['summary'],
        'Multi-line scalar\nvalue in YAML.\n',
      );
      expect(find.text('custom card'), findsOneWidget);
      expect(find.text('YAML'), findsNothing);
      expect(find.textContaining('Body After Nested Frontmatter'), findsOne);
      seen.clear();
      await _pump(
        tester,
        MarkdownView(
          _corpus('frontmatter-nested-yaml'),
          options: MarkdownOptions.github(),
          delegates: delegates,
          showFrontmatter: false,
        ),
      );
      expect(seen, isEmpty);
    });
  });

  group('abbr builder', () {
    testWidgets('inline-widget-span-runs routes a raw abbr pair', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: wrap the result in Tooltip anyway, or
      // drop the engine Semantics when a builder is set.
      final SemanticsHandle semantics = tester.ensureSemantics();
      final List<AbbrInlineNode> seen = <AbbrInlineNode>[];
      await _pump(
        tester,
        MarkdownView(
          _corpus('inline-widget-span-runs'),
          options: const MarkdownOptions(),
          delegates: MarkdownBuilderDelegates(
            abbrBuilder: (BuildContext c, AbbrInlineNode n, Widget child) {
              seen.add(n);
              return KeyedSubtree(
                key: const ValueKey<String>('abbr'),
                child: child,
              );
            },
          ),
        ),
      );
      expect(seen, hasLength(1));
      expect(seen.single.title, 'Abstract Syntax Tree');
      expect(seen.single.children, hasLength(1));
      expect(seen.single.span, isNotNull);
      expect(find.byType(Tooltip), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('abbr')),
          matching: find.byType(MarkdownRichText),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(find.byKey(const ValueKey<String>('abbr'))).tooltip,
        'Abstract Syntax Tree',
      );
      semantics.dispose();
    });

    testWidgets('a *[X] definition reaches the builder with its node', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: skip the builder for AbbrInlineNode.
      final List<AbbrInlineNode> seen = <AbbrInlineNode>[];
      await _pump(
        tester,
        MarkdownView(
          'The AST here.\n\n*[AST]: Abstract Syntax Tree\n',
          options: MarkdownOptions.extended(),
          delegates: MarkdownBuilderDelegates(
            abbrBuilder: (BuildContext c, AbbrInlineNode n, Widget w) {
              seen.add(n);
              return w;
            },
          ),
        ),
      );
      expect(seen, hasLength(1));
      expect(seen.single.title, 'Abstract Syntax Tree');
    });

    for (final bool late in <bool>[false, true]) {
      testWidgets('an abbr in an HTML block is ${late ? 'kept' : 're-run'} '
          'after a top insertion (buildersReadPositionsLate: $late)', (
        WidgetTester tester,
      ) async {
        // Mutation that fails this test: drop abbrBuilder != null from
        // hasInlineConsumerBuilders or the <abbr check in the HTML case.
        int calls = 0;
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          buildersReadPositionsLate: late,
          abbrBuilder: (BuildContext c, AbbrInlineNode n, Widget w) {
            calls++;
            return w;
          },
        );
        Widget view(String src) => MarkdownView(
          src,
          options: const MarkdownOptions(),
          delegates: delegates,
        );
        await _pump(tester, view('<p><abbr title="t">X</abbr></p>\n'));
        expect(calls, greaterThan(0));
        calls = 0;
        await _pump(tester, view('top\n\n<p><abbr title="t">X</abbr></p>\n'));
        expect(calls, late ? 0 : greaterThan(0));
      });
    }
  });

  group('streaming canvas', () {
    testWidgets('a prose stream stays on the canvas with every builder set', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: add the five builders to
      // canUseStreamingCanvasDelegates.
      expect(
        canUseStreamingCanvasDelegates(
          MarkdownBuilderDelegates(
            alertBuilder: _alert,
            footnoteSectionBuilder: _notes,
            definitionListBuilder: _items,
            frontmatterBuilder: _front,
            abbrBuilder: _abbr,
          ),
        ),
        isTrue,
      );
      final StreamingMarkdownController stream = StreamingMarkdownController();
      stream.append('Just prose here.\n\nMore prose.\n');
      await _pump(
        tester,
        MarkdownView.streaming(
          controller: stream,
          delegates: MarkdownBuilderDelegates(
            alertBuilder: _alert,
            footnoteSectionBuilder: _notes,
            definitionListBuilder: _items,
            frontmatterBuilder: _front,
            abbrBuilder: _abbr,
          ),
        ),
      );
      final int withBuilders = find
          .byType(MarkdownStreamingCanvasLeaf)
          .evaluate()
          .length;
      await _pump(tester, MarkdownView.streaming(controller: stream));
      expect(withBuilders, greaterThan(0));
      expect(
        withBuilders,
        find.byType(MarkdownStreamingCanvasLeaf).evaluate().length,
      );
    });
  });

  group('position reuse', () {
    test('every decorated block is a consumer position block', () {
      // Mutation that fails this test: omit a builder from
      // _blockUsesConsumerBuilder.
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '---\na: b\n---\n\n> [!NOTE]\n> x\n\nterm\n: def\n\nfn[^1]\n\n[^1]: n\n',
        options: MarkdownOptions.extended(),
      );
      final MarkdownBuilderDelegates all = MarkdownBuilderDelegates(
        alertBuilder: _alert,
        footnoteSectionBuilder: _notes,
        definitionListBuilder: _items,
        frontmatterBuilder: _front,
      );
      for (final MarkdownBlockNode b in doc.blocks) {
        final bool decorated =
            b is AlertNode ||
            b is DefinitionListNode ||
            b is FootnoteSectionNode ||
            b is FrontmatterNode;
        expect(
          blockUsesConsumerPositionBuilder(b, all),
          decorated,
          reason: '${b.runtimeType}',
        );
        expect(
          blockUsesConsumerPositionBuilder(b, const MarkdownBuilderDelegates()),
          isFalse,
        );
      }
      expect(doc.blocks.whereType<AlertNode>(), isNotEmpty);
    });
  });
}
