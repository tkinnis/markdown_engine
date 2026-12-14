// `MarkdownOptions.softBreakAsHardBreak` across the Flutter views, and the
// GitHub rule enums reached through the Flutter barrel alone.
//
// Each test names the one-line mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockRenderContext;
import 'package:markdown_engine_flutter/src/block_scope.dart'
    show RootBlockSpanHandle;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownRenderEnvironment;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;

const MarkdownOptions _soft = MarkdownOptions(softBreakAsHardBreak: false);
const MarkdownOptions _hard = MarkdownOptions(softBreakAsHardBreak: true);

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

/// The text of every fast leaf and rich inline run under the tree.
List<String> _texts(WidgetTester tester) => <String>[
  for (final FastMarkdownText t in tester.widgetList<FastMarkdownText>(
    find.byType(FastMarkdownText),
  ))
    t.plainText,
  for (final RichText t in tester.widgetList<RichText>(find.byType(RichText)))
    t.text.toPlainText(),
  for (final MarkdownRichText t in tester.widgetList<MarkdownRichText>(
    find.byType(MarkdownRichText),
  ))
    t.textSpan?.toPlainText() ?? t.data ?? '',
];

void main() {
  group('barrel', () {
    // Mutation: omit the three enums from the `show` list of
    // `markdown_engine_flutter.dart`.
    test('re-exports the GitHub rule enums', () {
      const MarkdownOptions options = MarkdownOptions(
        mathSyntax: MarkdownMathSyntax.github,
        alertPlacement: MarkdownAlertPlacement.topLevel,
        scriptRule: MarkdownScriptRule.tight,
        softBreakAsHardBreak: true,
      );
      expect(options.mathSyntax, MarkdownMathSyntax.github);
      expect(options.alertPlacement, MarkdownAlertPlacement.topLevel);
      expect(options.scriptRule, MarkdownScriptRule.tight);
    });
  });

  group('scripts holding whitespace', () {
    // Mutation: keep `MarkdownScriptRule.any` in `MarkdownOptions()` (the
    // spaced tilde span draws as a subscript with no line through it). Every
    // `Text` subclass the views build (the fast leaf and the rich run) and
    // every `RichText` is read.
    testWidgets('a spaced tilde span draws struck through', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const MarkdownView(
            'Single-tilde ~a phrase~ and ~**marked**~ alongside double-tilde '
            '~~struck text~~.',
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      // The texts drawn with a line through them, each decoration read with
      // the styles of the spans that enclose it.
      final List<String> struck = <String>[];
      void visit(InlineSpan span, bool inherited) {
        final bool through =
            inherited ||
            (span.style?.decoration?.contains(TextDecoration.lineThrough) ??
                false);
        if (span is TextSpan) {
          if (through && span.text != null) {
            struck.add(span.text!);
          }
          for (final InlineSpan child in span.children ?? <InlineSpan>[]) {
            visit(child, through);
          }
        }
      }

      for (final Widget w in tester.widgetList(
        find.byWidgetPredicate((Widget w) => w is Text || w is RichText),
      )) {
        final InlineSpan? root = switch (w) {
          Text(:final InlineSpan? textSpan) => textSpan,
          RichText(:final InlineSpan text) => text,
          _ => null,
        };
        if (root != null) {
          visit(root, false);
        }
      }
      expect(struck, contains('a phrase'));
      expect(struck, contains('struck text'));
    });
  });

  group('softBreakAsHardBreak in views', () {
    Future<void> pumpView(
      WidgetTester tester,
      String source,
      MarkdownOptions options, {
      required bool scrollable,
    }) async {
      await tester.pumpWidget(
        _app(
          MarkdownView(
            source,
            options: options,
            scrollable: scrollable,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
    }

    for (final bool scrollable in <bool>[true, false]) {
      final String mode = scrollable ? 'sliver' : 'column';

      // Mutation: drop `softBreakAsHardBreak` from one of the render-context
      // derivations or from a `buildFastOrRichInlineText` /
      // `buildFastSimpleInlineSpan` call of `block_renderer.dart`.
      testWidgets('fast and rich text, headings and quotes ($mode)', (
        WidgetTester tester,
      ) async {
        const String source =
            'Line one\nLine two\n\n'
            'Rich [link](https://example.org)\nafter\n\n'
            'Setext\nheading\n===\n\n'
            'Rich [setext](https://example.org)\nheading\n---\n\n'
            '> quote a\n> quote b\n\n'
            '- item a\n  item b\n';
        for (final (MarkdownOptions o, String sep)
            in <(MarkdownOptions, String)>[(_soft, ' '), (_hard, '\n')]) {
          await pumpView(tester, source, o, scrollable: scrollable);
          final List<String> texts = _texts(tester);
          expect(texts, contains('Line one${sep}Line two'));
          expect(texts, contains('Rich link${sep}after'));
          expect(texts, contains('Setext${sep}heading'));
          expect(texts, contains('Rich setext${sep}heading'));
          expect(texts, contains('quote a${sep}quote b'));
          expect(texts, contains('item a${sep}item b'));
        }
      });
    }

    // Mutation: drop the flag from the table cell, details summary, figure
    // caption, definition term or footnote paragraph construction.
    testWidgets('containers pass the flag to their inline text', (
      WidgetTester tester,
    ) async {
      for (final (String source, String want) in <(String, String)>[
        (
          '<details>\n<summary>sum a\nsum b</summary>\n\nbody\n</details>\n',
          'sum a\nsum b',
        ),
        (
          '<figure>\n\nimg\n\n<figcaption>cap a\ncap b</figcaption>\n</figure>\n',
          'cap a\ncap b',
        ),
        ('Term a\nterm b\n: def\n', 'Term a\nterm b'),
        ('Ref[^1]\n\n[^1]: note a\n    note b\n', 'note a\nnote b'),
      ]) {
        await tester.pumpWidget(
          _app(MarkdownView(source, options: _hard, selectable: false)),
        );
        await tester.pump();
        expect(
          _texts(tester).where((String t) => t.contains(want)),
          isNotEmpty,
          reason: '$want in ${_texts(tester)}',
        );
      }
    });

    // Mutation: omit `softBreakAsHardBreak` from
    // `MarkdownBlockRenderContext.==`, so the cached sliver survives.
    testWidgets('a document with the same blocks and new options rebuilds', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument one = const MarkdownEngine().parse(
        'Alpha\nBeta\n\nGamma [link](https://example.org)\nDelta',
        options: _soft,
      );
      final MarkdownDocument two = MarkdownDocument(
        source: one.source,
        options: _hard,
        blocks: one.blocks,
      );
      expect(identical(one.blocks[0], two.blocks[0]), isTrue);
      expect(identical(one.blocks[1], two.blocks[1]), isTrue);
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);

      Future<void> pumpSliver(MarkdownDocument d) async {
        await tester.pumpWidget(
          _app(
            CustomScrollView(
              slivers: <Widget>[
                SliverMarkdownDocument(document: d, controller: controller),
              ],
            ),
          ),
        );
        await tester.pump();
      }

      Future<void> pumpDocumentView(MarkdownDocument d) async {
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: d,
              scrollable: false,
              controller: controller,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
      }

      for (final Future<void> Function(MarkdownDocument) pump
          in <Future<void> Function(MarkdownDocument)>[
            pumpSliver,
            pumpDocumentView,
          ]) {
        await pump(one);
        expect(_texts(tester), contains('Alpha Beta'));
        expect(_texts(tester), contains('Gamma link Delta'));
        await pump(two);
        expect(_texts(tester), contains('Alpha\nBeta'));
        expect(_texts(tester), contains('Gamma link\nDelta'));
      }
    });

    // Mutation: omit `_cachedSoftBreakAsHardBreak` from the memo check of
    // `_MarkdownInlineTextState.build`.
    testWidgets('a rich inline run does not keep its memoized spans', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument one = const MarkdownEngine().parse(
        'Gamma [link](https://example.org)\nDelta',
        options: _soft,
      );
      final MarkdownDocument two = MarkdownDocument(
        source: one.source,
        options: _hard,
        blocks: one.blocks,
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      Future<void> pump(MarkdownDocument d) async {
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: d,
              scrollable: false,
              controller: controller,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
      }

      await pump(one);
      expect(_texts(tester), contains('Gamma link Delta'));
      await pump(two);
      expect(_texts(tester), contains('Gamma link\nDelta'));
    });

    // Mutation: omit `_laidOutSoftBreakAsHardBreak != softBreakAsHardBreak`
    // from `_ensureLayoutSynced`.
    testWidgets(
      'the streaming canvas relays out when only the option changes',
      (WidgetTester tester) async {
        final MarkdownDocument one = const MarkdownEngine().parse(
          'Alpha\nBeta',
          options: _soft,
        );
        final MarkdownDocument two = MarkdownDocument(
          source: one.source,
          options: _hard,
          blocks: one.blocks,
        );
        MarkdownStreamingCanvasPayload payload(MarkdownDocument d, int rev) =>
            MarkdownStreamingCanvasPayload(
              document: d,
              themeOverride: null,
              padding: EdgeInsets.zero,
              showFrontmatter: false,
              revision: rev,
            );
        final ValueNotifier<MarkdownStreamingCanvasPayload> notifier =
            ValueNotifier<MarkdownStreamingCanvasPayload>(payload(one, 1));
        addTearDown(notifier.dispose);
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
                listenable: notifier,
                ambientTheme: const MarkdownThemeData.light(),
                environment: MarkdownRenderEnvironment.resolve(context),
              ),
            ),
          ),
        );
        await tester.pump();
        RenderMarkdownStreamingCanvas box() =>
            tester.renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(box().debugTextRuns.single.plainText, 'Alpha Beta');
        notifier.value = payload(two, 2);
        await tester.pump();
        expect(box().debugTextRuns.single.plainText, 'Alpha\nBeta');
      },
    );

    // Mutation: omit `softBreakAsHardBreak` from the three
    // `buildFastSimpleInlineSpan` calls of `_ResolvedCanvasStyles`.
    testWidgets('MarkdownView.streaming draws hard breaks on its canvas', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: _hard,
      );
      addTearDown(stream.dispose);
      stream.append(
        'Setext\nhead\n===\n\nAlpha\nBeta\n\n> quote a\n> quote b\n\nGamma\nDelta',
      );
      await tester.pumpWidget(
        _app(MarkdownView.streaming(controller: stream, selectable: false)),
      );
      await tester.pump();
      final RenderMarkdownStreamingCanvas canvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      final List<String> runs = <String>[
        for (final run in canvas.debugTextRuns) run.plainText,
      ];
      expect(runs, contains('Alpha\nBeta'));
      expect(runs, contains('Setext\nhead'));
      expect(runs, contains('quote a\nquote b'));
    });

    // Mutation: leave `rendered_text.dart` emitting a space when the option
    // is on, so the copied text and the drawn text disagree.
    testWidgets('drawn text equals the rendered text the document reports', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        'First line\nSecond line',
        options: _hard,
      );
      await tester.pumpWidget(
        _app(MarkdownView.document(document: doc, selectable: false)),
      );
      await tester.pump();
      final String expected = doc.renderedTextOf(doc.blocks.single).text;
      expect(expected, 'First line\nSecond line');
      expect(doc.toPlainText(style: MarkdownTextStyle.rendered), expected);
      expect(_texts(tester), contains(expected));
    });
  });

  group('render context', () {
    // Mutation: drop the flag from `copyWith`, `withSpanRoot`,
    // `withSuppressNestedBlockScope`, `withInlinePositionSpan` or `==`.
    test('every derivation keeps softBreakAsHardBreak', () {
      const MarkdownBlockRenderContext hard = MarkdownBlockRenderContext(
        theme: MarkdownThemeData.light(),
        delegates: MarkdownBuilderDelegates(),
        urlPolicy: MarkdownUrlPolicy(),
        softBreakAsHardBreak: true,
      );
      final MarkdownDocument doc = const MarkdownEngine().parse('a');
      final RootBlockSpanHandle root = RootBlockSpanHandle(
        doc.blocks.single,
        blockIndex: 0,
      );
      final SourceSpan span = doc.blocks.single.span;
      expect(hard.copyWith(listDepth: 1).softBreakAsHardBreak, isTrue);
      expect(hard.withSpanRoot(root).softBreakAsHardBreak, isTrue);
      expect(hard.withSuppressNestedBlockScope().softBreakAsHardBreak, isTrue);
      expect(hard.withInlinePositionSpan(span).softBreakAsHardBreak, isTrue);
      const MarkdownBlockRenderContext soft = MarkdownBlockRenderContext(
        theme: MarkdownThemeData.light(),
        delegates: MarkdownBuilderDelegates(),
        urlPolicy: MarkdownUrlPolicy(),
      );
      expect(hard, isNot(soft));
      expect(hard.hashCode, isNot(soft.hashCode));
    });
  });

  group('fenced math through the views', () {
    // Mutation: omit the fenced `math` conversion in `block_parser.dart`.
    testWidgets('a math fence reaches the math block builder', (
      WidgetTester tester,
    ) async {
      final List<String> built = <String>[];
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        mathBlockBuilder: (BuildContext context, MathBlockNode node) {
          built.add(node.latex);
          return Text('math:${node.latex}');
        },
      );
      const MarkdownOptions options = MarkdownOptions(
        mathSyntax: MarkdownMathSyntax.github,
      );
      await tester.pumpWidget(
        _app(
          MarkdownView(
            '```math\nx^2 + y^2 = z^2\n```',
            options: options,
            delegates: delegates,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      expect(built, <String>['x^2 + y^2 = z^2']);
      expect(find.text('math:x^2 + y^2 = z^2'), findsOneWidget);

      built.clear();
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: options,
      );
      addTearDown(stream.dispose);
      stream.append('```math\nx^2 + y^2');
      await tester.pumpWidget(
        _app(
          MarkdownView.streaming(
            controller: stream,
            delegates: delegates,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      expect(built, isNotEmpty);
      expect(built.last, 'x^2 + y^2');
    });
  });
}
