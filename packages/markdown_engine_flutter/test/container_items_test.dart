import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownContainerItemWidget;
import 'package:markdown_engine_flutter/src/block_selection.dart'
    show MarkdownBlockSelectionHost;
import 'package:markdown_engine_flutter/src/container_rows.dart'
    show MarkdownRowTable;
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerPostFrameScrollSyncs, findAnchorBlockPath;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;

const MarkdownEngine _engine = MarkdownEngine();
const Size _viewport = Size(600.0, 300.0);
const MarkdownRenderOptions _virtual = MarkdownRenderOptions(
  virtualizeContainerItems: true,
);
const MarkdownRenderOptions _whole = MarkdownRenderOptions(
  virtualizeContainerItems: false,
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
  MarkdownRenderOptions options = _whole,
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

({double top, double height}) _row(WidgetTester tester, String id) {
  final RenderBox box = tester.renderObject<RenderBox>(
    find.byKey(ValueKey<String>(id), skipOffstage: false),
  );
  return (
    top: RenderAbstractViewport.of(box).getOffsetToReveal(box, 0.0).offset,
    height: box.size.height,
  );
}

({double top, double height}) _blockExtent(WidgetTester tester, String id) =>
    _row(tester, id);

bool _rowMounted(String id) =>
    find.byKey(ValueKey<String>(id), skipOffstage: false).evaluate().isNotEmpty;

ListNode _list(MarkdownDocument d) => d.blocks.whereType<ListNode>().first;

void main() {
  // Mutation: scan the block list on every call (drop the cached table
  // lookup in `rowTableOf`).
  testWidgets('every host that shows a document scans its blocks for long '
      'lists once', (WidgetTester tester) async {
    for (final String source in <String>[
      'short\n\n- a\n- b\n',
      'long\n\n${<String>[for (int i = 0; i < 20; i++) '- item $i'].join('\n')}\n',
    ]) {
      final MarkdownDocument doc = const MarkdownEngine().parse(source);
      final int before = MarkdownRowTable.debugScanCount;
      for (int i = 0; i < 3; i++) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 600,
                child: CustomScrollView(
                  key: ValueKey<int>(i),
                  slivers: <Widget>[
                    SliverMarkdownDocument(document: doc),
                    SliverMarkdownDocument(document: doc),
                  ],
                ),
              ),
            ),
          ),
        );
      }
      expect(MarkdownRowTable.debugScanCount - before, 1);
    }
  });

  group('virtualized list items', () {
    testWidgets('the flag off builds the whole list', (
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

    testWidgets('default options build a long list item by item and a short '
        'list whole', (WidgetTester tester) async {
      // Mutation that fails this test: default virtualizeContainerItems to
      // false.
      expect(const MarkdownRenderOptions(), _virtual);
      final MarkdownDocument d = _doc(
        '${_listSource(15)}\n\npara\n\n${_listSource(60)}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: _viewport.width,
              height: _viewport.height,
              child: MarkdownView.document(document: d),
            ),
          ),
        ),
      );
      final ListNode short = d.blocks[0] as ListNode;
      final ListNode long = d.blocks[2] as ListNode;
      expect(_rowMounted(short.blockId), isTrue);
      expect(_rowMounted(long.blockId), isFalse);
      expect(_rowMounted(long.items[59].blockId), isFalse);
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

      final (String, String) whole = await run(_whole);
      final (String, String) rows = await run(_virtual);
      expect(whole.$1, contains('Item 3'));
      expect(rows.$1, whole.$1);
      expect(whole.$2, contains('Second 17'));
      expect(rows.$2, whole.$2);
    });

    testWidgets('a drag across either edge of a list copies what the whole '
        'list copies, under the default options', (WidgetTester tester) async {
      // Guard, not red-first: pins that the default's item rows copy what
      // the whole list copies across the list's edges.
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
        'Before the list\n\n${_listSource(20)}\n\nAfter the list\n',
      );
      Future<List<String>> run(MarkdownRenderOptions options) async {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          _app(doc, options: options, height: 1500, focus: focus),
        );
        await tester.pump();
        final List<String> out = <String>[];
        for (final (String, String) span in <(String, String)>[
          ('Before the list', 'Item 5'),
          ('Item 14', 'After the list'),
        ]) {
          final TestGesture g = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await g.down(tester.getTopLeft(_text(span.$1)) + const Offset(1, 5));
          await tester.pump();
          await g.moveTo(
            tester.getBottomRight(_text(span.$2)) - const Offset(1, 5),
          );
          await tester.pump();
          await g.up();
          await tester.pump();
          copied = null;
          Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
          await tester.pump();
          out.add(copied ?? '');
        }
        await tester.pumpWidget(const SizedBox.shrink());
        return out;
      }

      final List<String> whole = await run(_whole);
      final List<String> rows = await run(const MarkdownRenderOptions());
      expect(whole[0], allOf(contains('Before'), contains('Item 4')));
      expect(whole[1], allOf(contains('Item 15'), contains('After')));
      expect(rows, whole);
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

    testWidgets('a streaming view builds the list whole while its stream is '
        'live and item by item once it has finished, and a non-scrolling '
        'view builds it whole', (WidgetTester tester) async {
      // Mutations that fail this test: build rows while the stream is live;
      // build the finished stream's rows with the flag off.
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.gfm(),
      );
      addTearDown(stream.dispose);
      final MarkdownController streamView = MarkdownController();
      addTearDown(streamView.dispose);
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
      stream.append('${_listSource(60)}\n\nafter\n');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(MarkdownContainerItemWidget), findsNothing);
      stream.finish();
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownContainerItemWidget), findsWidgets);
      expect(_text('Item 0'), findsOneWidget);
      expect(_text('Item 59'), findsNothing);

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

    testWidgets('an appended item gives the former last row the item gap', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: drop the bottomSpacing comparison from
      // the item cache's returned-row test.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);
      final String source0 = _listSource(20);
      final MarkdownDocument d0 = await reader.update(source0);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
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
                    scrollController: scroll,
                  );
                },
              ),
            ),
          ),
        ),
      );
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      final String lastId = _list(d0).items.last.blockId;
      final String middleId = _list(d0).items[17].blockId;
      final double asLast = _row(tester, lastId).height;
      final double gap = _row(tester, middleId).height;
      expect(asLast, isNot(closeTo(gap, 0.01)));

      current = await reader.update(
        '$source0\n- Item 20',
        edit: MarkdownTextEdit.lengths(
          startOffset: source0.length,
          insertedLength: '\n- Item 20'.length,
        ),
      );
      expect(_list(current).items[19].blockId, lastId);
      rebuild(() {});
      await tester.pump();
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(_row(tester, lastId).height, closeTo(gap, 0.01));
    });

    testWidgets('a wider ordered gutter reaches an unchanged mounted row', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: drop the identical(entry.plan, plan)
      // clause from the item cache's content-reuse test.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);
      final String source0 = _listSource(99, ordered: true);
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
                  );
                },
              ),
            ),
          ),
        ),
      );
      final Finder firstMarker = find.byWidgetPredicate(
        (Widget w) =>
            w is SizedBox &&
            w.child is FastMarkdownText &&
            (w.child! as FastMarkdownText).plainText == '1.',
      );
      final double narrow = tester.getSize(firstMarker).width;
      final String firstId = _list(d0).items.first.blockId;
      final Element before = tester.element(
        find.byKey(ValueKey<String>(firstId), skipOffstage: false),
      );

      current = await reader.update(
        '$source0\n100. Item 99',
        edit: MarkdownTextEdit.lengths(
          startOffset: source0.length,
          insertedLength: '\n100. Item 99'.length,
        ),
      );
      rebuild(() {});
      await tester.pump();
      expect(
        tester.element(
          find.byKey(ValueKey<String>(firstId), skipOffstage: false),
        ),
        same(before),
      );
      final double widened = tester.getSize(firstMarker).width;
      expect(widened, greaterThan(narrow));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _app(_doc(_listSource(100, ordered: true)), options: _virtual),
      );
      expect(tester.getSize(firstMarker).width, widened);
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
      await pumpOptions(_whole);
      expect(_text('Item 59'), findsOneWidget);
      final int parses = controller.parseCount;
      await pumpOptions(_virtual);
      expect(_text('Item 59'), findsNothing);
      await pumpOptions(_whole);
      expect(_text('Item 59'), findsOneWidget);
      expect(controller.parseCount, parses);
    });
  });

  group('virtualized list navigation', () {
    final MarkdownDocument doc = _doc(
      'Lead\n\n${_listSource(100)}\n\n# Tail heading\n\nTail text',
    );
    final ListNode list = doc.blocks[1] as ListNode;

    Future<({MarkdownController controller, ScrollController scroll})> pumpView(
      WidgetTester tester, {
      MarkdownRenderOptions options = _virtual,
      MarkdownDocument? document,
    }) async {
      final MarkdownController controller = MarkdownController();
      final ScrollController scroll = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          document ?? doc,
          options: options,
          controller: controller,
          scroll: scroll,
        ),
      );
      await tester.pumpAndSettle();
      return (controller: controller, scroll: scroll);
    }

    testWidgets('the reading place names the item at the viewport top', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: build the place without the item
      // arguments in _syncReadingPlaceFromPosition.
      final h = await pumpView(tester);
      h.scroll.jumpTo(h.scroll.position.maxScrollExtent * 0.4);
      await tester.pump();
      await tester.pump();
      final double offset = h.scroll.offset;
      int best = -1;
      double bestTop = -1e9;
      for (int i = 0; i < list.items.length; i++) {
        if (!_rowMounted(list.items[i].blockId)) {
          continue;
        }
        final double top = _row(tester, list.items[i].blockId).top;
        if (top <= offset + 0.5 && top > bestTop) {
          best = i;
          bestTop = top;
        }
      }
      final MarkdownReadingPlace place = h.controller.readingPlace;
      expect(best, greaterThan(0));
      expect(place.blockIndex, 1);
      expect(place.itemIndex, best);
      expect(place.itemId, list.items[best].blockId);
      expect(
        place.offsetFraction,
        closeTo(
          (offset - bestTop) / _row(tester, list.items[best].blockId).height,
          1e-9,
        ),
      );
    });

    testWidgets(
      'jumpTo(0) after unmounting block 0 above a long list settles readingPlace on block 0 in MarkdownView',
      (WidgetTester tester) async {
        // Mutation that fails this test: returning early from the bestAfter
        // branch in _syncReadingPlaceFromPosition without scheduling
        // _schedulePostFrameScrollSync() (for example accepting
        // `bestAfter.topOffset - offset <= viewportDim`), or removing
        // `_schedulePostFrameScrollSync()`.
        final MarkdownDocument positioned = _doc(
          '# Positioned\n\n${_listSource(200)}',
        );
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: positioned,
                    controller: controller,
                    scrollController: scroll,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ({double top, double height}) heading = _blockExtent(
          tester,
          positioned.blocks[0].blockId,
        );
        final double midHeading = heading.top + heading.height * 0.5;

        scroll.jumpTo(600.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(positioned.blocks[0].blockId), isFalse);
        expect(controller.readingPlace.blockIndex, 1);

        scroll.jumpTo(0.0);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 0,
            blockId: positioned.blocks[0].blockId,
            offsetFraction: 0.0,
          ),
        );

        scroll.jumpTo(600.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(positioned.blocks[0].blockId), isFalse);

        scroll.jumpTo(midHeading);
        await tester.pump();
        expect(controller.readingPlace.blockIndex, 0);
        expect(controller.readingPlace.blockId, positioned.blocks[0].blockId);
        expect(controller.readingPlace.itemIndex, isNull);
        expect(controller.readingPlace.itemId, isNull);
        expect(controller.readingPlace.offsetFraction, closeTo(0.5, 0.02));
      },
    );

    testWidgets(
      'jumpTo(0) after unmounting block 0 above a long list settles readingPlace on block 0 in SliverMarkdownDocument',
      (WidgetTester tester) async {
        // Mutation that fails this test: returning early from the bestAfter
        // branch in _syncReadingPlaceFromPosition without scheduling
        // _schedulePostFrameScrollSync() (for example accepting
        // `bestAfter.topOffset - offset <= viewportDim`), or removing
        // `_schedulePostFrameScrollSync()`.
        final MarkdownDocument positioned = _doc(
          '# Positioned\n\n${_listSource(200)}',
        );
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        controller.attachScrollController(scroll);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: CustomScrollView(
                    controller: scroll,
                    slivers: <Widget>[
                      SliverMarkdownDocument(
                        document: positioned,
                        controller: controller,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ({double top, double height}) heading = _blockExtent(
          tester,
          positioned.blocks[0].blockId,
        );
        final double midHeading = heading.top + heading.height * 0.5;

        scroll.jumpTo(600.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(positioned.blocks[0].blockId), isFalse);
        expect(controller.readingPlace.blockIndex, 1);

        scroll.jumpTo(0.0);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 0,
            blockId: positioned.blocks[0].blockId,
            offsetFraction: 0.0,
          ),
        );

        scroll.jumpTo(600.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(positioned.blocks[0].blockId), isFalse);

        scroll.jumpTo(midHeading);
        await tester.pump();
        expect(controller.readingPlace.blockIndex, 0);
        expect(controller.readingPlace.blockId, positioned.blocks[0].blockId);
        expect(controller.readingPlace.itemIndex, isNull);
        expect(controller.readingPlace.itemId, isNull);
        expect(controller.readingPlace.offsetFraction, closeTo(0.5, 0.02));
      },
    );

    testWidgets(
      'jumpTo(0) after unmounting item 0 of a leading virtualized list settles readingPlace on item 0',
      (WidgetTester tester) async {
        // Mutation that fails this test: dropping `bestAfter.hasFirstItem` in
        // _syncReadingPlaceFromPosition so an extrapolated leading list returns
        // early on `bestAfter.visibleIndex == 0`, or removing
        // `_schedulePostFrameScrollSync()`.
        final MarkdownDocument listOnly = _doc(_listSource(200));
        final ListNode longList = listOnly.blocks.first as ListNode;
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: listOnly,
                    controller: controller,
                    scrollController: scroll,
                    padding: const EdgeInsets.all(16.0),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        scroll.jumpTo(600.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(longList.items[0].blockId), isFalse);
        expect(controller.readingPlace.blockIndex, 0);
        expect(controller.readingPlace.itemIndex, greaterThan(0));

        scroll.jumpTo(0.0);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 0,
            blockId: longList.blockId,
            offsetFraction: 0.0,
            itemId: longList.items[0].blockId,
            itemIndex: 0,
          ),
        );
      },
    );

    testWidgets(
      'forward jumpTo trailing edge of last mounted top-level block settles on next block',
      (WidgetTester tester) async {
        // Mutation that fails this test: allowing `offset <= bottom + 0.5`
        // when the next block is unmounted in _measuredReadingPlaceAt.
        final MarkdownDocument paras = _doc(
          <String>[for (int i = 0; i < 50; i++) 'Paragraph $i'].join('\n\n'),
        );
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: paras,
                    controller: controller,
                    scrollController: scroll,
                    cacheExtent: 0.0,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        int? lastIdx;
        for (int i = 0; i < paras.blocks.length - 1; i++) {
          if (_rowMounted(paras.blocks[i].blockId) &&
              !_rowMounted(paras.blocks[i + 1].blockId)) {
            lastIdx = i;
            break;
          }
        }
        expect(lastIdx, isNotNull);
        final int k = lastIdx!;
        final ({double top, double height}) lastBlock = _blockExtent(
          tester,
          paras.blocks[k].blockId,
        );
        final double edge = lastBlock.top + lastBlock.height;

        scroll.jumpTo(edge);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: k + 1,
            blockId: paras.blocks[k + 1].blockId,
            offsetFraction: 0.0,
          ),
        );

        scroll.jumpTo(0.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(paras.blocks[k + 1].blockId), isFalse);

        scroll.jumpTo(edge - 0.25);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: k + 1,
            blockId: paras.blocks[k + 1].blockId,
            offsetFraction: 0.0,
          ),
        );
      },
    );

    testWidgets(
      'forward jumpTo trailing edge of last mounted virtualized item settles on next item',
      (WidgetTester tester) async {
        // Mutation that fails this test: allowing
        // `offset <= last.topOffset + last.height + 0.5` in
        // _MountedListMetrics.coversOffset when !hasLastItem.
        final MarkdownDocument listOnly = _doc(_listSource(200));
        final ListNode longList = listOnly.blocks.first as ListNode;
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: listOnly,
                    renderOptions: _virtual,
                    controller: controller,
                    scrollController: scroll,
                    cacheExtent: 0.0,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        int? lastItemIdx;
        for (int i = 0; i < longList.items.length - 1; i++) {
          if (_rowMounted(longList.items[i].blockId) &&
              !_rowMounted(longList.items[i + 1].blockId)) {
            lastItemIdx = i;
            break;
          }
        }
        expect(lastItemIdx, isNotNull);
        final int m = lastItemIdx!;
        final ({double top, double height}) lastItem = _row(
          tester,
          longList.items[m].blockId,
        );
        final double edge = lastItem.top + lastItem.height;

        scroll.jumpTo(edge);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 0,
            blockId: longList.blockId,
            offsetFraction: 0.0,
            itemId: longList.items[m + 1].blockId,
            itemIndex: m + 1,
          ),
        );

        scroll.jumpTo(0.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(longList.items[m + 1].blockId), isFalse);

        scroll.jumpTo(edge - 0.25);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 0,
            blockId: longList.blockId,
            offsetFraction: 0.0,
            itemId: longList.items[m + 1].blockId,
            itemIndex: m + 1,
          ),
        );
      },
    );

    testWidgets(
      'scrolling into footer sliver past a trailing virtualized list keeps final item without post-frame syncs',
      (WidgetTester tester) async {
        // Mutation that fails this test: omitting `hasLastItem ||` from
        // _MountedListMetrics.coversOffset so trailing offsets past the last
        // item fall back to the proportional estimate and re-queue syncs.
        final MarkdownDocument trailing = _doc('Lead\n\n${_listSource(40)}');
        final ListNode trailingList = trailing.blocks[1] as ListNode;
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        controller.attachScrollController(scroll);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: CustomScrollView(
                    controller: scroll,
                    slivers: <Widget>[
                      SliverMarkdownDocument(
                        document: trailing,
                        renderOptions: _virtual,
                        controller: controller,
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 600.0)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Future<bool> toEnd = controller.jumpToPlace(
          MarkdownReadingPlace(
            blockIndex: 1,
            itemIndex: trailingList.items.length - 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(await toEnd, isTrue);

        final ({double top, double height}) lastItem = _row(
          tester,
          trailingList.items.last.blockId,
        );
        final double listBottom = lastItem.top + lastItem.height;
        final int syncsBefore = debugControllerPostFrameScrollSyncs(controller);

        for (final double extra in <double>[50.0, 80.0]) {
          scroll.jumpTo(listBottom + extra);
          await tester.pump();
          expect(_rowMounted(trailingList.items.last.blockId), isTrue);
          expect(
            controller.readingPlace,
            MarkdownReadingPlace(
              blockIndex: 1,
              blockId: trailingList.blockId,
              offsetFraction: 1.0,
              itemId: trailingList.items.last.blockId,
              itemIndex: trailingList.items.length - 1,
            ),
          );
          expect(debugControllerPostFrameScrollSyncs(controller), syncsBefore);
        }
      },
    );

    testWidgets(
      'scrollToAnchor inside a virtualized list item preserves item identity and measured offset',
      (WidgetTester tester) async {
        // Mutation that fails this test: overwriting _readingPlace without
        // itemId/itemIndex in scrollToAnchor or skipping
        // _syncAnchorReadingPlace after Scrollable.ensureVisible.
        String itemBody(int k) {
          if (k == 77) {
            return '<a id="deep"></a>Item 77';
          }
          if (k == 55) {
            return '### Deep Heading';
          }
          if (k == 40) {
            return 'Item 40 lead\n\n'
                '  Paragraph A\n\n'
                '  Paragraph B\n\n'
                '  <a id="mid"></a>Paragraph C';
          }
          return 'Item $k';
        }

        final MarkdownDocument anchored = _doc(
          'Lead\n\n${_listSource(100, body: itemBody)}',
          resolveHtml: true,
        );
        final ListNode longList = _list(anchored);
        final h = await pumpView(tester, options: _virtual, document: anchored);

        final Future<bool> deep = h.controller.scrollToAnchor(
          'deep',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await deep, isTrue);
        expect(h.controller.readingPlace.blockIndex, 1);
        expect(h.controller.readingPlace.blockId, longList.blockId);
        expect(h.controller.readingPlace.itemIndex, 77);
        expect(h.controller.readingPlace.itemId, longList.items[77].blockId);
        expect(
          h.controller.lineOfPlace(h.controller.readingPlace),
          longList.items[77].span.startLine,
        );

        final Future<bool> deepAgain = h.controller.scrollToAnchor(
          'deep',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await deepAgain, isTrue);
        expect(h.controller.readingPlace.itemIndex, 77);
        expect(h.controller.readingPlace.itemId, longList.items[77].blockId);

        final Future<bool> heading = h.controller.scrollToAnchor(
          'deep-heading',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await heading, isTrue);
        expect(h.controller.readingPlace.itemIndex, 55);
        expect(h.controller.readingPlace.itemId, longList.items[55].blockId);
        expect(
          h.controller.lineOfPlace(h.controller.readingPlace),
          longList.items[55].span.startLine,
        );

        final Future<bool> mid = h.controller.scrollToAnchor(
          'mid',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await mid, isTrue);
        final MarkdownReadingPlace firstMid = h.controller.readingPlace;
        expect(firstMid.itemIndex, 40);
        expect(firstMid.itemId, longList.items[40].blockId);
        expect(firstMid.offsetFraction, greaterThan(0.0));

        final Future<bool> midAgain = h.controller.scrollToAnchor(
          'mid',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await midAgain, isTrue);
        expect(h.controller.readingPlace, firstMid);
      },
    );

    testWidgets(
      'backward jump under viewportDimension onto unmounted block 0 settles when bestAfter is plain or hasFirstItem list',
      (WidgetTester tester) async {
        // Mutation that fails this test: deleting
        // `bestAfter.visibleIndex == bounds.first` in _measuredReadingPlaceAt
        // (or allowing `bestAfter.topOffset - offset <= viewportDim`).
        final String tallBlock0 = List<String>.filled(
          10,
          'Lead line',
        ).join('  \n');
        final List<({String label, MarkdownDocument doc, String secondId})>
        cases = <({String label, MarkdownDocument doc, String secondId})>[];
        final MarkdownDocument plainDoc = _doc(
          '$tallBlock0\n\n${<String>[for (int i = 1; i <= 40; i++) 'Block $i'].join('\n\n')}',
        );
        cases.add((
          label: 'plain block 1',
          doc: plainDoc,
          secondId: plainDoc.blocks[1].blockId,
        ));
        final MarkdownDocument listDoc = _doc(
          '$tallBlock0\n\n${_listSource(200)}',
        );
        cases.add((
          label: 'virtualized list block 1 with item 0 mounted',
          doc: listDoc,
          secondId: (listDoc.blocks[1] as ListNode).items[0].blockId,
        ));

        for (final ({String label, MarkdownDocument doc, String secondId}) c
            in cases) {
          final MarkdownController controller = MarkdownController();
          final ScrollController scroll = ScrollController();
          addTearDown(scroll.dispose);
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: _viewport.width,
                    height: _viewport.height,
                    child: MarkdownView.document(
                      document: c.doc,
                      renderOptions: _virtual,
                      controller: controller,
                      scrollController: scroll,
                      cacheExtent: 100.0,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final ({double top, double height}) b0 = _blockExtent(
            tester,
            c.doc.blocks[0].blockId,
          );
          final double b1Top = b0.top + b0.height;

          scroll.jumpTo(b1Top + 102.0);
          await tester.pump();
          await tester.pump();
          expect(
            _rowMounted(c.doc.blocks[0].blockId),
            isFalse,
            reason: c.label,
          );
          expect(_rowMounted(c.secondId), isTrue, reason: c.label);

          final double target = math.max(0.0, b1Top - 50.0);
          scroll.jumpTo(target);
          await tester.pump();
          expect(controller.readingPlace.blockIndex, 0, reason: c.label);
          expect(
            controller.readingPlace.blockId,
            c.doc.blocks[0].blockId,
            reason: c.label,
          );
          expect(controller.readingPlace.itemIndex, isNull, reason: c.label);
          expect(controller.readingPlace.itemId, isNull, reason: c.label);

          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );

    testWidgets(
      'non-zero offset in top padding with hidden frontmatter settles on first visible block with zero fraction and zero syncs',
      (WidgetTester tester) async {
        // Mutation that fails this test: comparing `bestAfter.blockIndex`
        // instead of `bestAfter.visibleIndex`, dropping
        // `bestAfter is! _MountedListMetrics`, or passing a non-zero fraction
        // to `_placeFromMetrics(bestAfter, offset, 0.0)`.
        final MarkdownDocument fmDoc = _engine.parse(
          '---\ntitle: Hidden\n---\n\n# First Visible\n\nBody paragraph\n\n${_listSource(30)}',
          options: const MarkdownOptions(),
        );
        expect(fmDoc.blocks.first, isA<FrontmatterNode>());
        expect(fmDoc.blocks[1], isA<HeadingNode>());
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: fmDoc,
                    controller: controller,
                    scrollController: scroll,
                    showFrontmatter: false,
                    padding: const EdgeInsets.only(top: 60.0),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final int syncsBefore = debugControllerPostFrameScrollSyncs(controller);
        for (final double offset in <double>[20.0, 35.0]) {
          scroll.jumpTo(offset);
          await tester.pump();
          expect(
            controller.readingPlace,
            MarkdownReadingPlace(
              blockIndex: 1,
              blockId: fmDoc.blocks[1].blockId,
              offsetFraction: 0.0,
            ),
          );
          expect(debugControllerPostFrameScrollSyncs(controller), syncsBefore);
        }
      },
    );

    testWidgets(
      'backward jump when only item 0 has unmounted settles readingPlace on item 0',
      (WidgetTester tester) async {
        // Mutation that fails this test: relaxing `items.first.itemIndex == 0`
        // to `items.first.itemIndex <= 1` in _MountedListMetrics.hasFirstItem.
        final MarkdownDocument listOnly = _doc(_listSource(200));
        final ListNode longList = listOnly.blocks.first as ListNode;
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: listOnly,
                    renderOptions: _virtual,
                    controller: controller,
                    scrollController: scroll,
                    padding: const EdgeInsets.all(16.0),
                    cacheExtent: 0.0,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ({double top, double height}) item1 = _row(
          tester,
          longList.items[1].blockId,
        );
        scroll.jumpTo(item1.top + 1.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(longList.items[0].blockId), isFalse);
        expect(_rowMounted(longList.items[1].blockId), isTrue);

        scroll.jumpTo(0.0);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 0,
            blockId: longList.blockId,
            offsetFraction: 0.0,
            itemId: longList.items[0].blockId,
            itemIndex: 0,
          ),
        );
      },
    );

    testWidgets(
      'normal scroll frames over measured blocks and items schedule zero post-frame syncs',
      (WidgetTester tester) async {
        // Mutation that fails this test: calling
        // `_schedulePostFrameScrollSync()` on normal measured scroll frames.
        final MarkdownDocument mixed = _doc(
          '# Top\n\nIntro paragraph\n\n${_listSource(100)}',
        );
        final ListNode longList = mixed.blocks[2] as ListNode;
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: MarkdownView.document(
                    document: mixed,
                    renderOptions: _virtual,
                    controller: controller,
                    scrollController: scroll,
                    padding: const EdgeInsets.only(top: 40.0),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ({double top, double height}) heading = _blockExtent(
          tester,
          mixed.blocks[0].blockId,
        );
        final ({double top, double height}) intro = _blockExtent(
          tester,
          mixed.blocks[1].blockId,
        );
        final double listTop = _row(tester, longList.items[0].blockId).top;
        final int syncsBefore = debugControllerPostFrameScrollSyncs(controller);

        for (final double offset in <double>[
          10.0,
          25.0,
          heading.top + heading.height * 0.5,
          intro.top + intro.height * 0.5,
          listTop + 10.0,
          listTop + 40.0,
          listTop + 70.0,
        ]) {
          scroll.jumpTo(offset);
          await tester.pump();
        }
        expect(controller.readingPlace.blockIndex, 2);
        expect(controller.readingPlace.itemIndex, isNotNull);
        expect(debugControllerPostFrameScrollSyncs(controller), syncsBefore);
      },
    );

    testWidgets(
      'standalone sliced SliverMarkdownDocument with header sliver settles on startBlockIndex without post-frame syncs',
      (WidgetTester tester) async {
        // Mutation that fails this test: comparing `bestAfter.visibleIndex == 0`
        // instead of the attached host's minimum visible index in
        // _measuredReadingPlaceAt.
        final MarkdownDocument slicedDoc = _doc(
          <String>[for (int i = 0; i < 60; i++) 'Paragraph $i'].join('\n\n'),
        );
        final MarkdownController controller = MarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(controller.dispose);
        controller.attachScrollController(scroll);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewport.width,
                  height: _viewport.height,
                  child: CustomScrollView(
                    controller: scroll,
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 60.0)),
                      SliverMarkdownDocument(
                        document: slicedDoc,
                        controller: controller,
                        startBlockIndex: 5,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final int syncsBefore = debugControllerPostFrameScrollSyncs(controller);
        for (final double offset in <double>[15.0, 30.0]) {
          scroll.jumpTo(offset);
          await tester.pump();
          expect(
            controller.readingPlace,
            MarkdownReadingPlace(
              blockIndex: 5,
              blockId: slicedDoc.blocks[5].blockId,
              offsetFraction: 0.0,
            ),
          );
          expect(debugControllerPostFrameScrollSyncs(controller), syncsBefore);
        }

        scroll.jumpTo(600.0);
        await tester.pump();
        await tester.pump();
        expect(_rowMounted(slicedDoc.blocks[5].blockId), isFalse);

        scroll.jumpTo(0.0);
        await tester.pump();
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 5,
            blockId: slicedDoc.blocks[5].blockId,
            offsetFraction: 0.0,
          ),
        );

        final int settledSyncs = debugControllerPostFrameScrollSyncs(
          controller,
        );
        scroll.jumpTo(10.0);
        await tester.pump();
        expect(debugControllerPostFrameScrollSyncs(controller), settledSyncs);
      },
    );

    testWidgets('a place round trips through an unmounted item', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: match any mounted item of the list in
      // _convergeViewportToPlace instead of the item asked for.
      final h = await pumpView(tester);
      final MarkdownReadingPlace requested = MarkdownReadingPlace(
        blockIndex: 1,
        blockId: list.blockId,
        offsetFraction: 0.25,
        itemId: list.items[77].blockId,
        itemIndex: 77,
      );
      expect(_rowMounted(list.items[77].blockId), isFalse);
      final Future<bool> jump = h.controller.jumpToPlace(
        const MarkdownReadingPlace(
          blockIndex: 1,
          offsetFraction: 0.25,
          itemIndex: 77,
        ),
      );
      await tester.pumpAndSettle();
      expect(await jump, isTrue);
      final ({double top, double height}) row = _row(
        tester,
        list.items[77].blockId,
      );
      expect(h.scroll.offset - row.top, closeTo(0.25 * row.height, 0.5));
      expect(h.controller.readingPlace, requested);

      final double settled = h.scroll.offset;
      final Future<bool> again = h.controller.jumpToPlace(
        h.controller.readingPlace,
      );
      await tester.pumpAndSettle();
      expect(await again, isTrue);
      expect(h.scroll.offset, closeTo(settled, 0.5));
    });

    testWidgets('a block-only place bins into an item', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: skip the binning in _itemFraction.
      final h = await pumpView(tester);
      final Future<bool> jump = h.controller.jumpToPlace(
        const MarkdownReadingPlace(blockIndex: 1, offsetFraction: 0.5),
      );
      await tester.pumpAndSettle();
      expect(await jump, isTrue);
      expect(h.controller.readingPlace.itemIndex, 50);
      expect(h.controller.readingPlace.itemId, list.items[50].blockId);
    });

    testWidgets('scrollToLine and lineOfPlace agree on an item', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: make lineOfPlace ignore itemIndex.
      final h = await pumpView(tester);
      final int line = list.items[37].span.startLine;
      final Future<bool> jump = h.controller.scrollToLine(
        line,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await jump, isTrue);
      expect(h.controller.readingPlace.itemIndex, 37);
      expect(h.controller.lineOfPlace(h.controller.readingPlace), line);
    });

    testWidgets('an anchor in an unmounted item is reached', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: skip _mountVirtualItem in
      // scrollToAnchor.
      final MarkdownDocument anchored = _doc(
        'Lead\n\n${_listSource(100, body: (int k) => k == 77 ? '<a id="deep"></a>Item 77' : 'Item $k')}',
        resolveHtml: true,
      );
      // Where the item is on the screen: the scroll offset rests on the
      // heights estimated above it.
      final List<double> tops = <double>[];
      for (final MarkdownRenderOptions options in <MarkdownRenderOptions>[
        _whole,
        _virtual,
      ]) {
        final h = await pumpView(tester, options: options, document: anchored);
        final Future<bool> reached = h.controller.scrollToAnchor(
          'deep',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await reached, isTrue, reason: '$options');
        tops.add(tester.getTopLeft(_text('Item 77')).dy);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      expect(tops.last, closeTo(tops.first, 0.5));
    });

    testWidgets('visibleBlocks keeps a list with any mounted item in view', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: read only the last registered
      // context of a list in _computeVisibleRange.
      final MarkdownDocument tall = _doc(
        'Lead\n\n${_listSource(30)}\n\n${<String>[for (int i = 0; i < 40; i++) 'Tail $i'].join('\n\n')}',
      );
      final h = await pumpView(tester, document: tall);
      final ValueListenable<MarkdownBlockRange> visible =
          h.controller.visibleBlocks;
      h.scroll.jumpTo(600);
      await tester.pump();
      await tester.pump();
      h.scroll.jumpTo(300);
      await tester.pump();
      await tester.pump();
      expect(visible.value.startBlockIndex, lessThanOrEqualTo(1));
      expect(visible.value.endBlockIndex, greaterThan(1));
      h.scroll.jumpTo(h.scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(visible.value.startBlockIndex, greaterThan(1));
    });

    testWidgets('block jumps cross a long list within the hop budget', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: hand raw item rows to _BlockSearch as
      // if each were a whole block.
      final MarkdownDocument big = _doc(
        'Before\n\n${_listSource(300)}\n\n# After heading\n\nTail',
      );
      final h = await pumpView(tester, document: big);
      final ListNode bigList = big.blocks[1] as ListNode;
      final Future<bool> into = h.controller.jumpToPlace(
        MarkdownReadingPlace(blockIndex: 1, itemIndex: 150),
      );
      await tester.pumpAndSettle();
      expect(await into, isTrue);
      expect(_rowMounted(bigList.items[150].blockId), isTrue);

      for (final int target in <int>[2, 0]) {
        int moves = 0;
        void count() => moves++;
        h.scroll.addListener(count);
        final Future<bool> jump = h.controller.jumpToPlace(
          MarkdownReadingPlace(blockIndex: target),
        );
        await tester.pumpAndSettle();
        h.scroll.removeListener(count);
        expect(await jump, isTrue);
        // Exact list bounds reach a block beyond the list in a few moves;
        // item rows taken as whole blocks need more.
        expect(moves, lessThanOrEqualTo(4), reason: 'block $target');
        final ({double top, double height}) block = _blockExtent(
          tester,
          big.blocks[target].blockId,
        );
        expect(
          h.scroll.offset,
          closeTo(math.min(block.top, h.scroll.position.maxScrollExtent), 1.0),
        );
        // Return into the list for the second direction.
        final Future<bool> back = h.controller.jumpToPlace(
          MarkdownReadingPlace(blockIndex: 1, itemIndex: 150),
        );
        await tester.pumpAndSettle();
        expect(await back, isTrue);
      }
    });

    testWidgets('a place saved under one mode restores under the other', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: read itemIndex as given when the
      // host does not virtualize.
      final h = await pumpView(tester);
      final Future<bool> jump = h.controller.jumpToPlace(
        const MarkdownReadingPlace(
          blockIndex: 1,
          itemIndex: 40,
          offsetFraction: 0.5,
        ),
      );
      await tester.pumpAndSettle();
      expect(await jump, isTrue);
      final MarkdownReadingPlace saved = h.controller.readingPlace;
      expect(saved.itemIndex, 40);

      await tester.pumpWidget(const SizedBox.shrink());
      final whole = await pumpView(tester, options: _whole);
      final Future<bool> restore = whole.controller.jumpToPlace(saved);
      await tester.pumpAndSettle();
      expect(await restore, isTrue);
      expect(whole.controller.readingPlace.itemIndex, isNull);
      expect(whole.controller.readingPlace.itemId, isNull);
      expect(
        whole.controller.readingPlace.offsetFraction,
        closeTo(40.5 / 100, 1e-9),
      );

      final Future<bool> back = whole.controller.jumpToPlace(
        const MarkdownReadingPlace(blockIndex: 1, offsetFraction: 0.5),
      );
      await tester.pumpAndSettle();
      expect(await back, isTrue);
      expect(whole.controller.readingPlace.itemIndex, isNull);
    });

    testWidgets('mounted rows read current positions after an upstream edit', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: skip RootBlockSpanHandle.updateNode
      // both in the row builder and in the reconcile of span handles.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);
      final String source0 =
          'Lead\n\n${_listSource(40, body: (int k) => 'Item $k\n\n  ```text\n  c$k\n  ```')}';
      MarkdownDocument current = await reader.update(source0);
      late StateSetter rebuild;
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        buildersReadPositionsLate: true,
        codeBlockBuilder: (BuildContext context, CodeBlockNode node) => Builder(
          builder: (BuildContext inner) => ValueListenableBuilder<SourceSpan>(
            valueListenable: MarkdownBlockScope.spanOf(inner),
            builder: (BuildContext c, SourceSpan span, Widget? _) =>
                Text('line ${span.startLine}'),
          ),
        ),
      );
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
      List<int> lines() => <int>[
        for (final Element e
            in find
                .byWidgetPredicate(
                  (Widget w) => w is Text && (w.data ?? '').startsWith('line '),
                  skipOffstage: false,
                )
                .evaluate())
          int.parse((e.widget as Text).data!.substring(5)),
      ]..sort();
      final List<int> before = lines();
      expect(before, isNotEmpty);
      current = await reader.update(
        'New\n\n$source0',
        edit: const MarkdownTextEdit.lengths(startOffset: 0, insertedLength: 5),
      );
      rebuild(() {});
      await tester.pump();
      final List<int> after = lines();
      expect(after.length, greaterThan(4));
      expect(
        <int>[for (final int n in after) n - 2],
        <int>[...before.take(after.length)],
      );
    });

    testWidgets(
      'a details element inside an unmounted item resolves as in the whole list',
      (WidgetTester tester) async {
        // Mutation that fails this test: skip _mountVirtualItem in
        // scrollToAnchor.
        final MarkdownDocument d = _doc(
          'Lead\n\n${_listSource(100, body: (int k) => k == 77 ? 'Item 77\n\n  <details><summary>Sum</summary>\n\n  <a id="hid"></a>Hidden\n\n  </details>' : 'Item $k')}',
          resolveHtml: true,
        );
        expect(
          findAnchorBlockPath(MarkdownController(initialDocument: d), 'hid'),
          contains(isA<DetailsBlockNode>()),
        );
        final List<List<bool>> results = <List<bool>>[];
        for (final MarkdownRenderOptions options in <MarkdownRenderOptions>[
          _whole,
          _virtual,
        ]) {
          final MarkdownController controller = MarkdownController();
          final ScrollController scroll = ScrollController();
          addTearDown(controller.dispose);
          addTearDown(scroll.dispose);
          await tester.pumpWidget(
            _app(d, options: options, controller: controller, scroll: scroll),
          );
          await tester.pumpAndSettle();
          final Future<bool> closed = controller.scrollToAnchor(
            'hid',
            duration: Duration.zero,
          );
          await tester.pumpAndSettle();
          final bool closedResult = await closed;
          final Future<bool> opened = controller.scrollToAnchor(
            'hid',
            duration: Duration.zero,
            revealCollapsed: true,
          );
          await tester.pumpAndSettle();
          results.add(<bool>[closedResult, await opened]);
          await tester.pumpWidget(const SizedBox.shrink());
        }
        // The details element holds the anchor's paragraph across the
        // blank lines, so the anchor is hidden until the disclosure opens.
        expect(results.first, <bool>[false, true]);
        expect(results.last, results.first);
      },
    );

    testWidgets('the semantics tree lists the same items in order', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: wrap each item row in
      // ExcludeSemantics.
      final SemanticsHandle handle = tester.ensureSemantics();
      final MarkdownDocument d = _doc(_listSource(60));
      List<String> labels() {
        final List<String> out = <String>[];
        void walk(SemanticsNode node) {
          if (node.label.startsWith('Item ')) {
            out.add(node.label);
          }
          node.visitChildren((SemanticsNode c) {
            walk(c);
            return true;
          });
        }

        walk(tester.getSemantics(find.byType(MarkdownView)));
        return out;
      }

      await tester.pumpWidget(_app(d));
      await tester.pump();
      final List<String> whole = labels();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(_app(d, options: _virtual));
      await tester.pump();
      final List<String> rows = labels();
      expect(rows, isNotEmpty);
      // The whole list is one merged node; rows are one node per item. The
      // text, in order, is the same.
      expect(whole.join('\n'), startsWith(rows.take(8).join('\n')));
      handle.dispose();
    });
  });
}
