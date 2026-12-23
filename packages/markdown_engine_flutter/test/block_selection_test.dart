import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        PaintingContext,
        RenderBox,
        RenderObject,
        RenderObjectVisitor,
        RenderProxyBox,
        ScrollCacheExtent,
        SelectAllSelectionEvent,
        Selectable,
        SelectionRegistrar;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockRenderContext;
import 'package:markdown_engine_flutter/src/block_selection.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, MarkdownRenderEnvironment;

String? _copied;

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          final Map<Object?, Object?> args =
              call.arguments as Map<Object?, Object?>;
          _copied = args['text'] as String?;
        }
        return null;
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
}

Future<String> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

/// A deterministic mixed document: paragraph, heading, two-paragraph alert,
/// 2x2 table, three-item list and fenced code, repeating.
String _mixedSource(int blocks) {
  final List<String> out = <String>[];
  for (int i = 0; i < blocks; i++) {
    switch (i % 6) {
      case 0:
        out.add('Para$i text');
      case 1:
        out.add('## Head$i');
      case 2:
        out.add('> [!NOTE]\n> AlertA$i\n>\n> AlertB$i');
      case 3:
        out.add('| T${i}a | T${i}b |\n|---|---|\n| T${i}c | T${i}d |');
      case 4:
        out.add('- Item${i}a\n- Item${i}b\n- Item${i}c');
      case 5:
        out.add('```dart\ncode$i();\n```');
    }
  }
  return out.join('\n\n');
}

const MarkdownEngine _engine = MarkdownEngine();

/// Horizontal offset inside the last word of the 'Lead0 link Tail0' line.
const double _midParagraphX = 110;

/// Finds the paragraph leaf holding [plain], mounted or kept alive off screen.
Finder _leaf(String plain) => find.byWidgetPredicate(
  (Widget w) => w is MarkdownParagraphLeaf && w.plainText == plain,
  skipOffstage: false,
);

Future<String> _referenceCopy(WidgetTester tester, String source) async {
  final FocusNode focus = FocusNode();
  addTearDown(focus.dispose);
  final MarkdownDocument doc = _engine.parse(source);
  await tester.binding.setSurfaceSize(const Size(800, 12000));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SelectionArea(
          focusNode: focus,
          child: SingleChildScrollView(
            child: MarkdownView.document(document: doc, scrollable: false),
          ),
        ),
      ),
    ),
  );
  final Rect first = tester.getRect(find.textContaining('Para0'));
  final Rect last = tester.getRect(
    find.textContaining('code${_lastCode(source)}'),
  );
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(first.topLeft + const Offset(1, 5));
  await tester.pump();
  await g.moveTo(last.bottomRight - const Offset(1, 5));
  await tester.pump();
  await g.up();
  await tester.pump();
  final String copied = await _copy(tester, focus);
  await tester.pumpWidget(const SizedBox.shrink());
  return copied;
}

Future<String> _referenceCopyBetween(
  WidgetTester tester,
  String source,
  String first,
  String last, {
  double startX = 1,
}) async {
  final FocusNode focus = FocusNode();
  addTearDown(focus.dispose);
  await tester.binding.setSurfaceSize(const Size(800, 2000));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SelectionArea(
          focusNode: focus,
          child: SingleChildScrollView(
            child: MarkdownView(source, scrollable: false),
          ),
        ),
      ),
    ),
  );
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(
    tester.getTopLeft(find.textContaining(first)) + Offset(startX, 5),
  );
  await tester.pump();
  await g.moveTo(
    tester.getBottomRight(find.textContaining(last)) - const Offset(1, 5),
  );
  await tester.pump();
  await g.up();
  await tester.pump();
  return _copy(tester, focus);
}

String _lastCode(String source) {
  final Iterable<RegExpMatch> m = RegExp(r'code(\d+)\(\)').allMatches(source);
  return '${m.last.group(1)}()';
}

/// Drags from [from] to the bottom edge, scrolling [controller] in steps so
/// blocks between the two ends are mounted only while passing the viewport.
Future<void> _dragDown(
  WidgetTester tester,
  ScrollController controller,
  Offset from,
  Offset Function() finalPoint,
) async {
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(from);
  await tester.pump();
  await g.moveTo(const Offset(300, 200));
  await tester.pump();
  int i = 0;
  while (controller.offset < controller.position.maxScrollExtent) {
    controller.jumpTo(
      (controller.offset + 250).clamp(0.0, controller.position.maxScrollExtent),
    );
    await tester.pump();
    await g.moveTo(Offset(700.0 + (i++ % 2), 390));
    await tester.pump();
  }
  await g.moveTo(finalPoint());
  await tester.pump();
  await g.up();
  await tester.pump();
}

Future<void> _dragUp(
  WidgetTester tester,
  ScrollController controller,
  Offset from,
  Offset Function() finalPoint,
) async {
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(from);
  await tester.pump();
  await g.moveTo(const Offset(300, 200));
  await tester.pump();
  int i = 0;
  while (controller.offset > 0) {
    controller.jumpTo((controller.offset - 250).clamp(0.0, double.infinity));
    await tester.pump();
    await g.moveTo(Offset(100.0 + (i++ % 2), 10));
    await tester.pump();
  }
  await g.moveTo(finalPoint());
  await tester.pump();
  await g.up();
  await tester.pump();
}

Widget _sliverApp(
  MarkdownDocument doc,
  ScrollController controller,
  FocusNode focus, {
  bool keepAlives = true,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SelectionArea(
        focusNode: focus,
        child: CustomScrollView(
          controller: controller,
          scrollCacheExtent: const ScrollCacheExtent.pixels(250),
          slivers: <Widget>[
            SliverMarkdownDocument(
              document: doc,
              addAutomaticKeepAlives: keepAlives,
            ),
          ],
        ),
      ),
    ),
  );
}

/// Counts the selectables handed to it, standing in for a scroll view or
/// document-level registrar.
final class _SpyDelegate extends StaticSelectionContainerDelegate {
  int adds = 0;

  @override
  void add(Selectable selectable) {
    adds += 1;
    super.add(selectable);
  }
}

String _sectionSource(int sections, {String item0 = 'Item 0', int items = 4}) {
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < sections; i++) {
    b
      ..writeln('# Heading $i\n')
      ..writeln('Paragraph $i text.\n')
      ..writeln('> [!NOTE]\n> Alert $i first\n>\n> Alert $i second\n')
      ..writeln('| A$i | B$i | C$i |\n|---|---|---|')
      ..writeln('| a$i | b$i | c$i |\n| d$i | e$i | f$i |\n');
    for (int k = 0; k < items; k++) {
      b.writeln('- ${k == 0 ? item0 : 'Item $k'}');
    }
    b.writeln('\n```dart\ncode$i();\n```\n');
  }
  return b.toString();
}

/// Sizes itself without laying out its child, leaving the child's render
/// objects attached but without a size.
final class _SkipChildLayoutBox extends SingleChildRenderObjectWidget {
  const _SkipChildLayoutBox({required this.layoutChild, super.child});

  final bool layoutChild;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSkipChildLayout(layoutChild);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSkipChildLayout renderObject,
  ) {
    renderObject.layoutChild = layoutChild;
  }
}

final class _RenderSkipChildLayout extends RenderProxyBox {
  _RenderSkipChildLayout(this._layoutChild);

  bool _layoutChild;

  set layoutChild(bool value) {
    if (_layoutChild != value) {
      _layoutChild = value;
      markNeedsLayout();
    }
  }

  @override
  void performLayout() {
    if (_layoutChild) {
      super.performLayout();
    } else {
      size = constraints.smallest;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_layoutChild) {
      super.paint(context, offset);
    }
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_layoutChild) {
      super.visitChildrenForSemantics(visitor);
    }
  }
}

final class _NullRegistrar implements SelectionRegistrar {
  @override
  void add(Selectable selectable) {}

  @override
  void remove(Selectable selectable) {}
}

MarkdownRenderEnvironment _environment(SelectionRegistrar? registrar) =>
    MarkdownRenderEnvironment(
      textScaler: TextScaler.noScaling,
      textDirection: TextDirection.ltr,
      selectionRegistrar: registrar,
      selectionColor: const Color(0x33000000),
      locale: null,
      hasOverlay: false,
      defaultTextStyle: const TextStyle(),
      boldText: false,
    );

void main() {
  group('withSelectionRegistrar', () {
    // Mutation that fails this test: build the derived context without one of
    // `resolveHtml`, `blockRegistry` or `softBreakAsHardBreak`; a block under a
    // selection container then renders HTML structure, registers its mounted
    // block and breaks soft lines differently from a block without one.
    test('keeps every field except the registrar', () {
      final MarkdownController registry = MarkdownController();
      addTearDown(registry.dispose);
      final MarkdownBlockRenderContext base = MarkdownBlockRenderContext(
        theme: const MarkdownThemeData.light(),
        delegates: const MarkdownBuilderDelegates(),
        urlPolicy: const MarkdownUrlPolicy(),
        headingSlugStyle: MarkdownSlugStyle.github,
        resolveHtml: true,
        blockRegistry: registry,
        listDepth: 2,
        remoteImagesApproved: true,
        softBreakAsHardBreak: true,
        environment: _environment(null),
      );
      final _NullRegistrar registrar = _NullRegistrar();
      final MarkdownBlockRenderContext derived = base.withSelectionRegistrar(
        registrar,
      );
      expect(derived.environment!.selectionRegistrar, same(registrar));
      expect(derived.headingSlugStyle, MarkdownSlugStyle.github);
      expect(derived.resolveHtml, isTrue);
      expect(derived.blockRegistry, same(registry));
      expect(derived.listDepth, 2);
      expect(derived.remoteImagesApproved, isTrue);
      expect(derived.softBreakAsHardBreak, isTrue);
      expect(base.withSelectionRegistrar(null), same(base));
    });
  });

  group('virtualised drag over unbuilt blocks', () {
    testWidgets('plain paragraphs: downward drag copies every block', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: Omit the KeepAliveNotification dispatch in _MarkdownParagraphLeafElement._setKeepAlive, or unregister the selectable in RenderMarkdownParagraph.detach.
      _mockClipboard();
      final String source = <String>[
        for (int i = 0; i < 120; i++) 'Block $i text',
      ].join('\n\n');
      final MarkdownDocument doc = _engine.parse(source);
      final ScrollController sc = ScrollController();
      final FocusNode focus = FocusNode();
      addTearDown(sc.dispose);
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_sliverApp(doc, sc, focus));
      await _dragDown(
        tester,
        sc,
        tester.getTopLeft(find.text('Block 0 text')) + const Offset(1, 5),
        () =>
            tester.getBottomRight(find.text('Block 119 text')) -
            const Offset(1, 5),
      );
      final String copied = await _copy(tester, focus);
      expect(
        copied,
        <String>[for (int i = 0; i < 120; i++) 'Block $i text'].join(),
      );
    });

    testWidgets('mixed blocks: downward and upward drags match the reference', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: Omit the KeepAliveNotification dispatch in _MarkdownParagraphLeafElement._setKeepAlive, or unregister the selectable in RenderMarkdownParagraph.detach.
      _mockClipboard();
      final String source = _mixedSource(120);
      final String reference = await _referenceCopy(tester, source);
      expect(reference, startsWith('Para0 text'));
      expect(reference, contains('T117d'));
      expect(reference, contains('AlertB116'));
      expect(reference, contains('code119'));
      final MarkdownDocument doc = _engine.parse(source);
      final ScrollController sc = ScrollController();
      final FocusNode focus = FocusNode();
      addTearDown(sc.dispose);
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_sliverApp(doc, sc, focus));
      expect(find.textContaining('code${_lastCode(source)}'), findsNothing);
      await _dragDown(
        tester,
        sc,
        tester.getTopLeft(find.textContaining('Para0')) + const Offset(1, 5),
        () =>
            tester.getBottomRight(
              find.textContaining('code${_lastCode(source)}'),
            ) -
            const Offset(1, 5),
      );
      expect(await _copy(tester, focus), reference);

      // From the bottom, with block 0 unbuilt, the upward drag yields the same text.
      await tester.tapAt(const Offset(799, 399));
      await tester.pump();
      sc.jumpTo(sc.position.maxScrollExtent);
      await tester.pump();
      expect(find.textContaining('Para0'), findsNothing);
      await _dragUp(
        tester,
        sc,
        tester.getBottomRight(find.textContaining('code${_lastCode(source)}')) -
            const Offset(1, 5),
        () =>
            tester.getTopLeft(find.textContaining('Para0')) +
            const Offset(1, 5),
      );
      expect(await _copy(tester, focus), reference);
    });
  });

  group('per-block selection containers', () {
    testWidgets(
      'a block registers one selectable with the enclosing registrar',
      (WidgetTester tester) async {
        // Mutation that fails this test: Make blockNeedsOwnSelectionContainer return false for TableNode.
        const int sections = 30;
        final MarkdownDocument doc = _engine.parse(_sectionSource(sections));
        expect(doc.blocks.length, sections * 6);
        final _SpyDelegate spy = _SpyDelegate();
        await tester.binding.setSurfaceSize(const Size(800, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SelectionArea(
                child: SingleChildScrollView(
                  child: SelectionContainer(
                    delegate: spy,
                    child: MarkdownView.document(
                      document: doc,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(spy.selectables.length, doc.blocks.length);
        // Alert, table and list blocks hold their leaves in their own container.
        final Iterable<MarkdownBlockSelectionHost> hosts = tester
            .widgetList<MarkdownBlockSelectionHost>(
              find.byType(MarkdownBlockSelectionHost),
            );
        expect(hosts.length, sections * 3);
        for (final MarkdownBlockSelectionHost host in hosts) {
          expect(host.delegate.selectables.length, greaterThan(1));
        }
      },
    );

    testWidgets('edits re-register at most one root selectable', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: Make MarkdownBlockSelectionBook.delegateFor create a fresh delegate on every call.
      const int sections = 30;
      String source = _sectionSource(sections);
      MarkdownDocument doc = _engine.parse(source);
      final _SpyDelegate spy = _SpyDelegate();
      late StateSetter rebuild;
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              child: SingleChildScrollView(
                child: SelectionContainer(
                  delegate: spy,
                  child: StatefulBuilder(
                    builder: (BuildContext context, StateSetter setState) {
                      rebuild = setState;
                      return MarkdownView.document(
                        document: doc,
                        scrollable: false,
                        selectable: false,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(spy.selectables.length, doc.blocks.length);

      Future<void> edit(String Function(String) change) async {
        final String next = change(source);
        doc = const IncrementalMarkdownParser()
            .parseIncremental(next, previousDocument: doc)
            .document;
        source = next;
        rebuild(() {});
        await tester.pump();
        await tester.pump();
      }

      List<MarkdownBlockSelectionHost> hosts() => tester
          .widgetList<MarkdownBlockSelectionHost>(
            find.byType(MarkdownBlockSelectionHost, skipOffstage: false),
          )
          .toList();

      // A paragraph edit swaps one block: exactly one new root registration.
      spy.adds = 0;
      await edit(
        (String s) => s.replaceFirst('Paragraph 1 text.', 'Paragraph 1 texts.'),
      );
      expect(spy.adds, lessThanOrEqualTo(1));
      expect(spy.selectables.length, doc.blocks.length);

      // A table cell edit registers the replaced table once at the root.
      spy.adds = 0;
      await edit((String s) => s.replaceFirst('| a1 |', '| a1x |'));
      expect(spy.adds, lessThanOrEqualTo(1));

      // A list item edit keeps the list block and its leaves registered.
      final List<Selectable> rootBefore = List<Selectable>.of(spy.selectables);
      spy.adds = 0;
      await edit((String s) => s.replaceFirst('- Item 0', '- Item 0!'));
      expect(spy.adds, 0);
      expect(spy.selectables, hasLength(rootBefore.length));
      for (int i = 0; i < rootBefore.length; i++) {
        expect(spy.selectables[i], same(rootBefore[i]));
      }

      // Appending a list item registers inside the list's own container only.
      spy.adds = 0;
      final MarkdownBlockSelectionHost listHost = hosts().firstWhere(
        (MarkdownBlockSelectionHost h) =>
            h.delegate.selectables.length == 4 &&
            h.delegate.selectables.every((Selectable x) => x.value.hasContent),
      );
      final int listItems = listHost.delegate.selectables.length;
      await edit(
        (String s) => s.replaceFirst('- Item 3\n', '- Item 3\n- Item 4\n'),
      );
      expect(spy.adds, 0);
      expect(
        hosts().any(
          (MarkdownBlockSelectionHost h) =>
              h.delegate.selectables.length == listItems + 1,
        ),
        isTrue,
      );
    });

    testWidgets('a double click right after the first frame selects the word', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: Omit the synchronous layoutDidChange in _MarkdownSelectionContainerDelegate.add, or in _RenderBlockSelectionBox's layout notification.
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '| \$x\$ | \$y\$ |\n|---|---|\n| 1 | 2 |',
              focusNode: focus,
            ),
          ),
        ),
      );
      final Offset at = tester.getCenter(find.text('1'));
      final TestGesture g = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await g.down(at);
      await g.up();
      await g.down(at);
      await g.up();
      await tester.pump();
      expect(await _copy(tester, focus), '1');
    });

    testWidgets(
      'a block that was never laid out selects without errors and joins once laid out',
      (WidgetTester tester) async {
        // Mutation that fails this test: Drop the !hasSize case from MarkdownBlockSelectionContainerDelegate.getSelectionGeometry.
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        Widget app({required bool layoutChild}) => MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              focusNode: focus,
              child: Stack(
                children: <Widget>[
                  const MarkdownView('Visible text', scrollable: false),
                  _SkipChildLayoutBox(
                    layoutChild: layoutChild,
                    child: const MarkdownView(
                      '| H1 | H2 |\n|---|---|\n| C1 | C2 |\n\n- L1\n- L2',
                      scrollable: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpWidget(app(layoutChild: false));
        focus.requestFocus();
        await tester.pump();
        Actions.invoke(
          focus.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        final String hidden = await _copy(tester, focus);
        expect(tester.takeException(), isNull);
        expect(hidden, contains('Visible text'));
        expect(hidden, isNot(contains('C1')));

        await tester.pumpWidget(app(layoutChild: true));
        await tester.pump();
        Actions.invoke(
          focus.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        final String shown = await _copy(tester, focus);
        expect(tester.takeException(), isNull);
        for (final String word in <String>[
          'H1',
          'H2',
          'C1',
          'C2',
          'L1',
          'L2',
        ]) {
          expect(shown, contains(word));
        }
      },
    );

    testWidgets(
      'select all reaches a leaf that is dirty inside a relayout boundary',
      (WidgetTester tester) async {
        // Mutation that fails this test: Drop the handleSelectAll override of MarkdownBlockSelectionContainerDelegate.
        Widget leaf(String text) => SizedBox(
          width: 200,
          height: 40,
          child: Builder(
            builder: (BuildContext context) => MarkdownParagraphLeaf(
              text: TextSpan(text: text),
              plainText: text,
              textAlign: TextAlign.start,
              textDirection: TextDirection.ltr,
              textScaler: TextScaler.noScaling,
              registrar: SelectionContainer.maybeOf(context),
            ),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SelectionArea(
                child: MarkdownView(
                  '```x\ncode\n```',
                  scrollable: false,
                  delegates: MarkdownBuilderDelegates(
                    codeBlockBuilder:
                        (BuildContext context, CodeBlockNode node) => Column(
                          children: <Widget>[leaf('A'), leaf('B'), leaf('C')],
                        ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final MarkdownBlockSelectionHost host = tester
            .widget<MarkdownBlockSelectionHost>(
              find.byType(MarkdownBlockSelectionHost),
            );
        expect(host.delegate.selectables, hasLength(3));
        final RenderBox leafC = tester.renderObject<RenderBox>(
          find.byType(MarkdownParagraphLeaf).at(2),
        );
        final RenderObject outer = tester.renderObject(
          find.byType(MarkdownBlockSelectionHost),
        );
        leafC.markNeedsLayout();
        expect(outer.debugNeedsLayout, isFalse);

        host.delegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(host.delegate.getSelectedContent()?.plainText, 'ABC');
      },
    );

    testWidgets(
      'removing blocks that hold the selection disposes their containers cleanly',
      (WidgetTester tester) async {
        // Mutation that fails this test: Make RetiredSelectionDelegateTracker never dispose the delegates it retires.
        _mockClipboard();
        final FocusNode focus = FocusNode();
        final ScrollController sc = ScrollController();
        addTearDown(focus.dispose);
        addTearDown(sc.dispose);
        const String source =
            'Lead\n\n> [!NOTE]\n> One\n>\n> Two\n\n| P | Q |\n|---|---|\n| r | s |\n\n- i\n- j\n\nTail';
        late StateSetter rebuild;
        MarkdownDocument doc = _engine.parse(source);
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return _sliverApp(doc, sc, focus);
            },
          ),
        );
        final TestGesture g = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await g.down(tester.getTopLeft(find.text('Lead')) + const Offset(1, 5));
        await g.moveTo(
          tester.getBottomRight(find.text('Tail')) - const Offset(1, 5),
        );
        await g.up();
        await tester.pump();
        expect(await _copy(tester, focus), contains('Two'));

        final List<MarkdownBlockSelectionContainerDelegate> delegates = tester
            .widgetList<MarkdownBlockSelectionHost>(
              find.byType(MarkdownBlockSelectionHost),
            )
            .map((MarkdownBlockSelectionHost h) => h.delegate)
            .toList();
        expect(delegates, hasLength(3));

        rebuild(() => doc = _engine.parse('Only'));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownBlockSelectionHost), findsNothing);
        expect(
          delegates.every(
            (MarkdownBlockSelectionContainerDelegate d) => d.isDisposed,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'a block that scrolled out while selected remounts without its old selection',
      (WidgetTester tester) async {
        // Mutation that fails this test: Drop _resetDetachedSelectionState from MarkdownBlockSelectionContainerDelegate.remove.
        _mockClipboard();
        final FocusNode focus = FocusNode();
        final ScrollController sc = ScrollController();
        addTearDown(focus.dispose);
        addTearDown(sc.dispose);
        final String source = <String>[
          '| Pa | Qa |\n|---|---|\n| ra | sa |',
          for (int i = 0; i < 40; i++) 'Filler $i',
        ].join('\n\n');
        await tester.binding.setSurfaceSize(const Size(800, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _sliverApp(_engine.parse(source), sc, focus, keepAlives: false),
        );
        await tester.tapAt(tester.getCenter(find.text('ra')));
        await tester.pump();
        final MarkdownBlockSelectionContainerDelegate table = tester
            .widget<MarkdownBlockSelectionHost>(
              find.byType(MarkdownBlockSelectionHost),
            )
            .delegate;
        expect(table.value.hasSelection, isTrue);

        sc.jumpTo(1200);
        await tester.pump();
        await tester.pump();
        expect(find.text('ra'), findsNothing);
        tester
            .state<SelectableRegionState>(find.byType(SelectableRegion))
            .clearSelection();
        await tester.pump();
        sc.jumpTo(0);
        await tester.pump();
        await tester.pump();

        expect(find.text('ra'), findsOneWidget);
        expect(table.value.hasSelection, isFalse);
        expect(table.getSelectedContent(), isNull);
      },
    );

    testWidgets(
      'a selected paragraph stays alive off screen until the selection clears',
      (WidgetTester tester) async {
        // Mutation that fails this test: Omit the KeepAliveNotification dispatch, release the handle only on selection and never on clear, or drop _RenderMarkdownSliverList.applyPaintTransform.
        _mockClipboard();
        final FocusNode focus = FocusNode();
        final ScrollController sc = ScrollController();
        addTearDown(focus.dispose);
        addTearDown(sc.dispose);
        final MarkdownDocument doc = _engine.parse(
          <String>[for (int i = 0; i < 120; i++) 'Block $i text'].join('\n\n'),
        );
        await tester.binding.setSurfaceSize(const Size(800, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(_sliverApp(doc, sc, focus));
        final TestGesture g = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await g.down(
          tester.getTopLeft(find.text('Block 0 text')) + const Offset(1, 5),
        );
        await g.moveTo(
          tester.getBottomRight(find.text('Block 1 text')) - const Offset(1, 5),
        );
        await g.up();
        await tester.pump();

        sc.jumpTo(3000);
        await tester.pump();
        await tester.pump();
        expect(_leaf('Block 0 text'), findsOneWidget);
        expect(_leaf('Block 1 text'), findsOneWidget);
        expect(_leaf('Block 30 text'), findsNothing);

        // The parked paragraph reports where it sits in the scrolled content.
        final Matrix4 parked = tester
            .renderObject<RenderBox>(_leaf('Block 0 text'))
            .getTransformTo(null);
        expect(parked.getTranslation().y, closeTo(-3000, 0.01));

        tester
            .state<SelectableRegionState>(find.byType(SelectableRegion))
            .clearSelection();
        await tester.pump();
        await tester.pump();
        expect(_leaf('Block 0 text'), findsNothing);
        expect(_leaf('Block 1 text'), findsNothing);
      },
    );

    testWidgets(
      'a drag that starts mid-paragraph keeps its start after the paragraph scrolls away',
      (WidgetTester tester) async {
        // Mutation that fails this test: Omit the KeepAliveNotification dispatch in _MarkdownParagraphLeafElement._setKeepAlive.
        _mockClipboard();
        final FocusNode focus = FocusNode();
        final ScrollController sc = ScrollController();
        addTearDown(focus.dispose);
        addTearDown(sc.dispose);
        final String source = <String>[
          'Lead0 [link](https://example.com) Tail0',
          for (int i = 1; i < 40; i++) 'Filler $i',
          '\$\$\nx + y = z\n\$\$',
          for (int i = 41; i < 60; i++) 'Filler $i',
        ].join('\n\n');
        await tester.binding.setSurfaceSize(const Size(800, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(_sliverApp(_engine.parse(source), sc, focus));
        await tester.pump();
        final Rect leadRect = tester.getRect(
          find.byWidgetPredicate(
            (Widget w) =>
                w is MarkdownParagraphLeaf && w.plainText.startsWith('Lead0'),
          ),
        );
        // Press inside 'Tail0', the last word after the link.
        await _dragDown(
          tester,
          sc,
          leadRect.topLeft + const Offset(_midParagraphX, 8),
          () =>
              tester.getBottomRight(find.text('Filler 59')) -
              const Offset(1, 5),
        );
        final String virtualised = await _copy(tester, focus);
        final String reference = await _referenceCopyBetween(
          tester,
          source,
          'Lead0',
          'Filler 59',
          startX: _midParagraphX,
        );
        expect(reference, isNot(startsWith('Lead0')));
        expect(reference, endsWith('Filler 59'));
        expect(virtualised, reference);
      },
    );

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.macOS,
      TargetPlatform.android,
    ]) {
      testWidgets(
        'blocks moved by reconcileBlockIds copy in their new screen order mid-drag on $platform',
        (WidgetTester tester) async {
          // Mutation that fails this test: Omit the epoch increment in MarkdownBlockSelectionBook.reconcile, or omit reannounceToParent in the host's render object.
          _mockClipboard();
          final FocusNode focus = FocusNode();
          final ScrollController sc = ScrollController();
          addTearDown(focus.dispose);
          addTearDown(sc.dispose);
          MarkdownDocument doc = _engine.parse(
            'Head text\n\nAlpha text\n\n- L1\n- L2\n\nBeta **rich** text',
          );
          late StateSetter rebuild;
          await tester.pumpWidget(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                return _sliverApp(doc, sc, focus);
              },
            ),
          );
          await tester.pump();
          final TestGesture g = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await g.down(
            tester.getTopLeft(find.text('Head text')) + const Offset(1, 5),
          );
          await tester.pump();
          await g.moveTo(const Offset(300, 100));
          await tester.pump();

          final MarkdownDocument next = reconcileBlockIds(
            doc,
            _engine.parse(
              'Head text\n\nBeta **rich** text\n\nAlpha text\n\n- L1\n- L2',
            ),
          );
          rebuild(() => doc = next);
          await tester.pump();
          await tester.pump();
          await g.moveTo(const Offset(790, 300));
          await tester.pump();
          await g.up();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            await _copy(tester, focus),
            'Head textBeta rich textAlpha textL1L2',
          );
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }

    testWidgets(
      'a reorder that coincides with a theme change keeps its order and a later theme change re-registers nothing',
      (WidgetTester tester) async {
        // Mutation that fails this test: Make MarkdownBlockSelectionBook.epochFor return and store epoch 0 instead of the stored epoch.
        MarkdownDocument doc = _engine.parse(
          'Head text\n\nAlpha text\n\n- L1\n- L2\n\nBeta **rich** text',
        );
        MarkdownThemeData theme = const MarkdownThemeData.light();
        final _SpyDelegate spy = _SpyDelegate();
        late StateSetter rebuild;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SelectionArea(
                child: SingleChildScrollView(
                  child: SelectionContainer(
                    delegate: spy,
                    child: StatefulBuilder(
                      builder: (BuildContext context, StateSetter setState) {
                        rebuild = setState;
                        return MarkdownView.document(
                          document: doc,
                          theme: theme,
                          scrollable: false,
                          selectable: false,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(spy.selectables, hasLength(4));

        final MarkdownDocument next = reconcileBlockIds(
          doc,
          _engine.parse(
            'Head text\n\nBeta **rich** text\n\nAlpha text\n\n- L1\n- L2',
          ),
        );
        rebuild(() {
          doc = next;
          theme = const MarkdownThemeData.dark();
        });
        await tester.pump();
        await tester.pump();
        final List<double> tops = <double>[
          for (final Selectable s in spy.selectables)
            s.getTransformTo(null).getTranslation().y,
        ];
        expect(tops, orderedEquals(<double>[...tops]..sort()));
        expect(tops.toSet(), hasLength(4));

        spy.adds = 0;
        rebuild(() => theme = const MarkdownThemeData.light());
        await tester.pump();
        await tester.pump();
        expect(spy.adds, 0);
      },
    );

    testWidgets(
      'streaming blocks group their leaves under one container each and keep it as the stream settles',
      (WidgetTester tester) async {
        // Mutation that fails this test: Drop the delegate from _StreamingBlockSlotState.build, or pass the unwrapped inner widget to buildTopLevelMarkdownBlockWidget.
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append(
          'Intro\n\n> [!NOTE]\n> Alert 1\n>\n> Alert 2\n\n| K | V |\n|---|---|\n| 1 | 2 |\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                focusNode: focus,
              ),
            ),
          ),
        );
        await tester.pump();
        Iterable<MarkdownBlockSelectionHost> hosts() =>
            tester.widgetList<MarkdownBlockSelectionHost>(
              find.byType(MarkdownBlockSelectionHost),
            );
        expect(hosts(), hasLength(1));
        final MarkdownBlockSelectionContainerDelegate alert =
            hosts().first.delegate;
        expect(alert.selectables, hasLength(3));

        stream.finish();
        await tester.pump();
        await tester.pump();
        expect(hosts(), hasLength(2));
        expect(hosts().first.delegate, same(alert));
        expect(hosts().last.delegate.selectables, hasLength(4));

        final TestGesture g = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await g.down(tester.getTopLeft(find.text('K')) + const Offset(1, 5));
        await tester.pump();
        await g.moveTo(
          tester.getBottomRight(find.text('2')) - const Offset(1, 5),
        );
        await tester.pump();
        await g.up();
        await tester.pump();
        expect(await _copy(tester, focus), 'KV12');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a double-clicked word stays selected after the view scrolls', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: Make _RenderBlockSelectionBox report no size to its delegate (hasSize always false).
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final String source = <String>[
        '```dart\ntargetIdentifier = 42;\n```',
        '| A | B |\n|---|---|\n| cellTargetWord | b |\n| c | d |',
        '> [!NOTE]\n> alertTargetWord here\n>\n> second alert paragraph',
        for (int i = 0; i < 30; i++) 'Trailing paragraph $i',
      ].join('\n\n');
      final ScrollController sc = ScrollController();
      addTearDown(sc.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(source, focusNode: focus, scrollController: sc),
          ),
        ),
      );
      await tester.pump();
      for (final String word in <String>[
        'cellTargetWord',
        'targetIdentifier',
        'alertTargetWord',
      ]) {
        sc.jumpTo(0);
        tester
            .state<SelectableRegionState>(find.byType(SelectableRegion))
            .clearSelection();
        // Let the previous double click's tap sequence expire.
        await tester.pump(const Duration(seconds: 1));
        final Finder at = find.byWidgetPredicate(
          (Widget w) =>
              (w is MarkdownParagraphLeaf && w.plainText.contains(word)) ||
              (w is RichText && w.text.toPlainText().contains(word)),
        );
        expect(at, findsWidgets);
        final Offset target =
            tester.getTopLeft(at.first) + const Offset(20, 10);
        final TestGesture g = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await g.down(target);
        await g.up();
        await g.down(target);
        await g.up();
        await tester.pump();
        expect(await _copy(tester, focus), word);

        sc.jumpTo(60);
        await tester.pump();
        await tester.pump();
        expect(await _copy(tester, focus), word);
      }
    });

    testWidgets(
      'a scrollable MarkdownView copies a drag over unbuilt blocks like the unvirtualised view',
      (WidgetTester tester) async {
        // Mutation that fails this test: Omit the KeepAliveNotification dispatch in _MarkdownParagraphLeafElement._setKeepAlive.
        _mockClipboard();
        final String source = _mixedSource(120);
        final String reference = await _referenceCopy(tester, source);
        final ScrollController sc = ScrollController();
        final FocusNode focus = FocusNode();
        addTearDown(sc.dispose);
        addTearDown(focus.dispose);
        await tester.binding.setSurfaceSize(const Size(800, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                scrollController: sc,
                focusNode: focus,
                cacheExtent: 250,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('code${_lastCode(source)}'), findsNothing);
        await _dragDown(
          tester,
          sc,
          tester.getTopLeft(find.textContaining('Para0')) + const Offset(1, 5),
          () =>
              tester.getBottomRight(
                find.textContaining('code${_lastCode(source)}'),
              ) -
              const Offset(1, 5),
        );
        expect(await _copy(tester, focus), reference);
      },
    );
  });

  // Mutation: dispose the view's selection delegate in `didUpdateWidget`
  // instead of after the frame -> each text unmounted by that build removes
  // itself from an emptied registrar and the framework asserts.
  testWidgets(
    'a mounted view turned from selectable to not selectable unmounts its texts without an error, and turns back',
    (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      Future<void> pump(String source, {required bool selectable}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                selectable: selectable,
                focusNode: focus,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: source);
      }

      for (final String source in <String>[
        'Plain text\n',
        '> Quote\n',
        '> - Nested item 1\n> - Nested item 2\n',
      ]) {
        await pump(source, selectable: true);
        await pump(source, selectable: false);
        await pump('Other text\n', selectable: false);
        await pump(source, selectable: true);
        Actions.invoke(
          focus.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        expect(await _copy(tester, focus), isNotEmpty, reason: source);
      }
    },
  );
}
