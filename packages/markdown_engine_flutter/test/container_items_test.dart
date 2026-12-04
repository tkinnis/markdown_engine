import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownContainerItemWidget;
import 'package:markdown_engine_flutter/src/block_selection.dart'
    show MarkdownBlockSelectionHost;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;

const MarkdownEngine _engine = MarkdownEngine();
const Size _viewport = Size(600.0, 300.0);
const MarkdownRenderOptions _virtual = MarkdownRenderOptions(
  virtualizeContainerItems: true,
);

/// Source of a list of [count] items `Item k`, numbered from [start] when
/// [ordered].
String _listSource(
  int count, {
  bool ordered = false,
  int start = 1,
  bool loose = false,
  String Function(int k)? body,
}) {
  final String sep = loose ? '\n\n' : '\n';
  return <String>[
    for (int k = 0; k < count; k++)
      '${ordered ? '${start + k}.' : '-'} ${body != null ? body(k) : 'Item $k'}',
  ].join(sep);
}

MarkdownDocument _doc(String source, {bool resolveHtml = false}) =>
    _engine.parse(
      source,
      options: resolveHtml
          ? const MarkdownOptions.gfm().copyWith(resolveHtml: true)
          : const MarkdownOptions.gfm(),
    );

Widget _app(
  MarkdownDocument doc, {
  MarkdownRenderOptions options = const MarkdownRenderOptions(),
  MarkdownController? controller,
  ScrollController? scroll,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool scrollable = true,
  double height = 300.0,
  FocusNode? focus,
}) {
  final Widget view = MarkdownView.document(
    focusNode: focus,
    document: doc,
    renderOptions: options,
    controller: controller,
    scrollController: scroll,
    delegates: delegates,
    scrollable: scrollable,
  );
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: _viewport.width,
          height: height,
          child: scrollable ? view : SingleChildScrollView(child: view),
        ),
      ),
    ),
  );
}

Finder _text(String t) => find.text(t, skipOffstage: false);

int _mountedItems() => find
    .byWidgetPredicate(
      (Widget w) => w is Text && (w.data ?? '').startsWith('Item '),
      skipOffstage: false,
    )
    .evaluate()
    .length;

/// Walks [scroll] to its end in viewport steps, so every extent estimate has
/// been replaced by a measurement, and returns the settled end.
Future<void> _scrollToEnd(WidgetTester tester, ScrollController scroll) async {
  double last = -1;
  for (int i = 0; i < 2000; i++) {
    final double max = scroll.position.maxScrollExtent;
    if (scroll.position.pixels >= max && max == last) {
      return;
    }
    last = max;
    scroll.jumpTo(
      (scroll.position.pixels + 200).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
}

ListNode _list(MarkdownDocument d) => d.blocks.whereType<ListNode>().first;

void main() {
  group('virtualized list items', () {
    testWidgets('default options build the whole list', (
      WidgetTester tester,
    ) async {
      // Guard, not red-first. Mutation that fails this test: honour
      // virtualizeContainerItems when it is false.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(_doc(_listSource(60)), controller: controller),
      );
      expect(_text('Item 59'), findsOneWidget);
      expect(controller.readingPlace.itemIndex, isNull);
    });

    testWidgets('the flag mounts a window of items', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: ignore the flag in the sliver build.
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(_doc(_listSource(60)), options: _virtual, scroll: scroll),
      );
      expect(_text('Item 59'), findsNothing);
      expect(_mountedItems(), lessThan(30));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(_text('Item 59'), findsOneWidget);
      expect(_text('Item 0'), findsNothing);
    });

    for (final ({String name, String source}) c
        in <({String name, String source})>[
          (name: 'tight bullets', source: _listSource(120)),
          (
            name: 'multi-digit ordered markers',
            source: _listSource(120, ordered: true, start: 95),
          ),
          (
            name: 'loose ordered',
            source: _listSource(60, ordered: true, loose: true),
          ),
        ]) {
      testWidgets('layout matches the whole list: ${c.name}', (
        WidgetTester tester,
      ) async {
        // Mutation that fails this test: compute the ordered gutter width
        // from itemCount: index + 1.
        final MarkdownDocument doc = _doc('Lead\n\n${c.source}\n\nTail');
        final ScrollController whole = ScrollController();
        final ScrollController rows = ScrollController();
        addTearDown(whole.dispose);
        addTearDown(rows.dispose);
        await tester.pumpWidget(_app(doc, scroll: whole));
        await _scrollToEnd(tester, whole);
        final double wholeExtent = whole.position.maxScrollExtent;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(_app(doc, options: _virtual, scroll: rows));
        await _scrollToEnd(tester, rows);
        expect(rows.position.maxScrollExtent, closeTo(wholeExtent, 0.5));
      });
    }

    testWidgets('ordered gutter width is the same for every row', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: compute the ordered gutter width
      // from itemCount: index + 1.
      final MarkdownDocument doc = _doc(
        _listSource(120, ordered: true, start: 95),
      );
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      Future<List<double>> widths() async {
        final List<double> out = <double>[];
        for (final double at in <double>[0, 1500, 1e9]) {
          scroll.jumpTo(at.clamp(0.0, scroll.position.maxScrollExtent));
          await tester.pump();
          await tester.pump();
          final Finder markers = find.byWidgetPredicate(
            (Widget w) =>
                w is SizedBox &&
                w.child is FastMarkdownText &&
                RegExp(r'^\d+\.$')
                    .hasMatch((w.child! as FastMarkdownText).plainText),
          );
          final RenderBox box = tester.renderObject<RenderBox>(markers.first);
          out.add(box.size.width);
        }
        return out;
      }

      await tester.pumpWidget(_app(doc, scroll: scroll));
      final double whole = (await widths()).first;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(_app(doc, options: _virtual, scroll: scroll));
      final List<double> got = await widths();
      expect(got, everyElement(whole));

      // The gutter grows with the digits of the last label, which only the
      // whole AST knows.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _app(_doc(_listSource(16, ordered: true)), options: _virtual),
      );
      final Finder first = find.byWidgetPredicate(
        (Widget w) =>
            w is SizedBox &&
            w.child is FastMarkdownText &&
            (w.child! as FastMarkdownText).plainText == '1.',
      );
      final double narrow = tester.getSize(first).width;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _app(_doc(_listSource(120, ordered: true)), options: _virtual),
      );
      expect(tester.getSize(first).width, greaterThan(narrow));
    });

    testWidgets('an edit rebuilds only the edited item', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: compare identical(entry.node, item)
      // instead of contentIdentity when reusing an item entry.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);
      String body(int k) => 'Item $k\n\n  ```text\n  code $k\n  ```';
      final String source0 = _listSource(80, body: body);
      final MarkdownDocument d0 = await reader.update(source0);
      final Map<String, int> calls = <String, int>{};
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        buildersReadPositionsLate: true,
        codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
          calls.update(
            node.literal.trim(),
            (int v) => v + 1,
            ifAbsent: () => 1,
          );
          return Text(node.literal.trim());
        },
      );
      late StateSetter rebuild;
      MarkdownDocument current = d0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 300,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  rebuild = setState;
                  return MarkdownView.document(
                    document: current,
                    renderOptions: _virtual,
                    delegates: delegates,
                  );
                },
              ),
            ),
          ),
        ),
      );
      expect(calls.keys, contains('code 0'));
      expect(calls.keys, contains('code 3'));
      final List<String> idsBefore = <String>[
        for (final ListItemNode i in _list(d0).items.take(5)) i.blockId,
      ];
      calls.clear();

      final int at = source0.indexOf('code 2');
      final String source1 = source0.replaceFirst('code 2', 'code two');
      final MarkdownDocument d1 = await reader.update(
        source1,
        edit: MarkdownTextEdit.lengths(
          startOffset: at,
          deletedLength: 'code 2'.length,
          insertedLength: 'code two'.length,
        ),
      );
      current = d1;
      rebuild(() {});
      await tester.pump();
      expect(<String>[
        for (final ListItemNode i in _list(d1).items.take(5)) i.blockId,
      ], idsBefore);
      expect(calls['code two'], 1);
      expect(calls.keys.where((String k) => k != 'code two'), isEmpty);

      final MarkdownDocument fresh = _doc(source1);
      expect(_list(fresh).items.length, _list(d1).items.length);
    });

    testWidgets('select all, drag copy and keep-alive match the whole list', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: omit the keep-alive notification
      // dispatch of the paragraph leaf.
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              copied =
                  (call.arguments as Map<Object?, Object?>)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final MarkdownDocument doc = _doc(
        _listSource(18, body: (int k) => 'Item $k\n\n  Second $k'),
      );
      Future<(String, String)> run(MarkdownRenderOptions options) async {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          _app(doc, options: options, height: 1500, focus: focus),
        );
        await tester.pump();
        final TestGesture g = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await g.down(tester.getTopLeft(_text('Item 2')) + const Offset(1, 5));
        await tester.pump();
        await g.moveTo(
          tester.getBottomRight(_text('Second 4')) - const Offset(1, 5),
        );
        await tester.pump();
        await g.up();
        await tester.pump();
        copied = null;
        Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        final String drag = copied ?? '';
        Actions.invoke(
          focus.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        copied = null;
        Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        final String all = copied ?? '';
        await tester.pumpWidget(const SizedBox.shrink());
        return (drag, all);
      }

      final (String, String) whole = await run(const MarkdownRenderOptions());
      final (String, String) rows = await run(_virtual);
      expect(whole.$1, contains('Item 3'));
      expect(rows.$1, whole.$1);
      expect(whole.$2, contains('Second 17'));
      expect(rows.$2, whole.$2);
    });

    testWidgets('an item row registers one selectable with the registrar', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: return a null delegate from the item
      // selection book for an item that holds two paragraphs.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final MarkdownDocument doc = _doc(
        _listSource(40, body: (int k) => 'Item $k\n\n  Second $k'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              child: CustomScrollView(
                slivers: <Widget>[
                  SliverMarkdownDocument(
                    document: doc,
                    renderOptions: _virtual,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final int rows = find
          .byType(MarkdownContainerItemWidget)
          .evaluate()
          .length;
      expect(rows, greaterThan(5));
      final List<MarkdownBlockSelectionHost> hosts = tester
          .widgetList<MarkdownBlockSelectionHost>(
            find.byType(MarkdownBlockSelectionHost),
          )
          .toList();
      expect(hosts.length, rows);
      for (final MarkdownBlockSelectionHost host in hosts) {
        expect(host.delegate.selectables.length, 2);
      }
    });

    testWidgets('a selected paragraph of an item stays alive off screen', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: omit the KeepAliveNotification
      // dispatch of the paragraph leaf.
      final FocusNode focus = FocusNode();
      final ScrollController scroll = ScrollController();
      addTearDown(focus.dispose);
      addTearDown(scroll.dispose);
      final MarkdownDocument doc = _doc(_listSource(80));
      await tester.pumpWidget(
        _app(doc, options: _virtual, scroll: scroll, focus: focus),
      );
      final TestGesture g = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await g.down(tester.getTopLeft(_text('Item 1')) + const Offset(1, 5));
      await tester.pump();
      await g.moveTo(
        tester.getBottomRight(_text('Item 3')) - const Offset(1, 5),
      );
      await tester.pump();
      await g.up();
      await tester.pump();
      scroll.jumpTo(1500);
      await tester.pump();
      await tester.pump();
      expect(_text('Item 3'), findsOneWidget);
      expect(_text('Item 50'), findsOneWidget);
      expect(_text('Item 20'), findsNothing);
    });

    testWidgets('streaming and non-scrolling views build the list whole', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: drop the slotListenableFor == null
      // condition from the rows decision.
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.gfm(),
      );
      final MarkdownController streamView = MarkdownController();
      addTearDown(streamView.dispose);
      stream.append(_listSource(60));
      stream.finish();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 300,
              child: MarkdownView.streaming(
                controller: stream,
                markdownController: streamView,
                renderOptions: _virtual,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_text('Item 59'), findsOneWidget);
      expect(find.byType(MarkdownContainerItemWidget), findsNothing);

      await tester.pumpWidget(
        _app(_doc(_listSource(60)), options: _virtual, scrollable: false),
      );
      expect(_text('Item 59'), findsOneWidget);
      expect(find.byType(MarkdownContainerItemWidget), findsNothing);
    });

    testWidgets('an inserted item moves later rows without rebuilding them', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: leave itemIndex out of the item
      // cache's reuse test.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);
      final List<String> lines = <String>[
        for (int k = 0; k < 50; k++) '1. Item $k',
      ];
      final String source0 = lines.join('\n');
      final MarkdownDocument d0 = await reader.update(source0);
      late StateSetter rebuild;
      MarkdownDocument current = d0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 300,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  rebuild = setState;
                  return MarkdownView.document(
                    document: current,
                    renderOptions: _virtual,
                    controller: null,
                  );
                },
              ),
            ),
          ),
        ),
      );
      final String movedId = _list(d0).items[8].blockId;
      final Element before = tester.element(
        find.byKey(ValueKey<String>(movedId), skipOffstage: false),
      );
      String markerOf(String id) {
        final Finder marker = find.descendant(
          of: find.byKey(ValueKey<String>(id), skipOffstage: false),
          skipOffstage: false,
          matching: find.byWidgetPredicate(
            (Widget w) =>
                w is FastMarkdownText &&
                RegExp(r'^\d+\.$').hasMatch(w.plainText),
            skipOffstage: false,
          ),
        );
        return (tester.widget(marker) as FastMarkdownText).plainText;
      }

      expect(markerOf(movedId), '9.');
      final int at = lines.take(5).join('\n').length + 1;
      final String source1 = <String>[
        ...lines.take(5),
        '1. Inserted',
        ...lines.skip(5),
      ].join('\n');
      current = await reader.update(
        source1,
        edit: MarkdownTextEdit.lengths(
          startOffset: at,
          insertedLength: '1. Inserted\n'.length,
        ),
      );
      rebuild(() {});
      await tester.pump();
      expect(_list(current).items[9].blockId, movedId);
      expect(
        tester.element(
          find.byKey(ValueKey<String>(movedId), skipOffstage: false),
        ),
        same(before),
      );
      expect(markerOf(movedId), '10.');
    });

    testWidgets('two slivers keep independent item caches', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: share the item cache between states.
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      final MarkdownDocument a = _doc(
        _listSource(40, body: (int k) => 'Alpha $k'),
      );
      final MarkdownDocument b = _doc(
        _listSource(40, body: (int k) => 'Beta $k'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 300,
              child: CustomScrollView(
                controller: scroll,
                slivers: <Widget>[
                  SliverMarkdownDocument(document: a, renderOptions: _virtual),
                  SliverMarkdownDocument(document: b, renderOptions: _virtual),
                ],
              ),
            ),
          ),
        ),
      );
      expect(_text('Alpha 0'), findsOneWidget);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(_text('Beta 39'), findsOneWidget);
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(_text('Alpha 0'), findsOneWidget);
      expect(_text('Beta 39'), findsNothing);
    });

    testWidgets('toggling the flag swaps the row builder without a reparse', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: keep the previous delegate when only
      // renderOptions changed.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final MarkdownDocument doc = _doc(_listSource(60));
      Future<void> pumpOptions(MarkdownRenderOptions o) =>
          tester.pumpWidget(_app(doc, options: o, controller: controller));
      await pumpOptions(const MarkdownRenderOptions());
      expect(_text('Item 59'), findsOneWidget);
      final int parses = controller.parseCount;
      await pumpOptions(_virtual);
      expect(_text('Item 59'), findsNothing);
      await pumpOptions(const MarkdownRenderOptions());
      expect(_text('Item 59'), findsOneWidget);
      expect(controller.parseCount, parses);
    });
  });
}
