import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_anchor_registry.dart'
    show
        BlockAnchorHostDebug,
        MarkdownBlockAnchorRegistry,
        MarkdownRowDecorationAnchor;
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockLinkTarget, MarkdownContainerItemWidget;
import 'package:markdown_engine_flutter/src/container_rows.dart'
    show MarkdownRowDescriptor, MarkdownRowTable, rowChildrenOf, rowTableOf;
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerRowTables;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownTextLeaf, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show MarkdownListBullet, RenderMarkdownListBullet;

const MarkdownEngine _engine = MarkdownEngine();

MarkdownDocument _github(
  String source, {
  MarkdownBudgets budgets = const MarkdownBudgets(),
}) => _engine.parse(source, options: MarkdownOptions.github(budgets: budgets));

String _items(int count, {String Function(int k)? body}) => <String>[
  for (int k = 0; k < count; k++) '- ${body != null ? body(k) : 'item $k'}',
].join('\n');

String _htmlList(int count) =>
    '<ul>\n${<String>[for (int k = 0; k < count; k++) '<li>item $k</li>'].join('\n')}\n</ul>\n';

/// The list an HTML block of [count] `<li>` items resolves to under a
/// `maxHtmlListItems` of [kept].
ListNode _resolvedHtmlList(int count, int kept) {
  final MarkdownDocument doc = _github(
    _htmlList(count),
    budgets: MarkdownBudgets(maxHtmlListItems: kept),
  );
  final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
  return run.resolvedBlocks.single as ListNode;
}

MarkdownRowTable _table(List<MarkdownBlockNode> blocks) => rowTableOf(
  blocks,
  fallbackOptions: const MarkdownOptions.github(),
  virtualizeContainerItems: true,
);

void _expectUnsplit(MarkdownRowDescriptor row, MarkdownBlockNode block) {
  expect(row.path, hasLength(1));
  expect(row.path.single, same(block));
  expect(row.rowInBlock, isNull);
  expect(row.listItemIndex, isNull);
  expect(row.trailingNotices, isEmpty);
}

const MarkdownRenderOptions _rowsOn = MarkdownRenderOptions(
  virtualizeContainerItems: true,
);
const MarkdownRenderOptions _rowsOff = MarkdownRenderOptions(
  virtualizeContainerItems: false,
);

/// [count] `<p>` elements, one per line, reading `para k` unless [body]
/// gives the paragraph's inner HTML.
String _paras(int count, {String Function(int k)? body}) => <String>[
  for (int k = 0; k < count; k++)
    '<p>${body != null ? body(k) : 'para $k'}</p>',
].join('\n');

/// [count] `<li>` elements, one per line, reading `item k` unless [body]
/// gives the item's inner HTML.
String _lis(int count, {String Function(int k)? body}) => <String>[
  for (int k = 0; k < count; k++)
    '<li>${body != null ? body(k) : 'item $k'}</li>',
].join('\n');

/// The resolved container of a document whose one block is an HTML block
/// resolving to one block.
AlignedBlockNode _divOf(MarkdownDocument doc) =>
    (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
        as AlignedBlockNode;

Future<({MarkdownController controller, ScrollController scroll})> _pumpView(
  WidgetTester tester,
  MarkdownDocument doc, {
  MarkdownRenderOptions options = _rowsOn,
  double height = 300.0,
  MarkdownThemeData? theme,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  MarkdownBlockDecorations? decorations,
  Color? backdrop,
  MarkdownController? controller,
  ScrollController? scroll,
}) async {
  final MarkdownController c = controller ?? MarkdownController();
  final ScrollController s = scroll ?? ScrollController();
  if (controller == null) {
    addTearDown(c.dispose);
  }
  if (scroll == null) {
    addTearDown(s.dispose);
  }
  final Widget view = MarkdownView.document(
    document: doc,
    controller: c,
    scrollController: s,
    renderOptions: options,
    theme: theme,
    delegates: delegates,
    blockDecorations: decorations,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            height: height,
            child: backdrop == null
                ? view
                : DecoratedBox(
                    decoration: BoxDecoration(color: backdrop),
                    child: view,
                  ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (controller: c, scroll: s);
}

/// The mounted content leaves whose text is exactly [text].
List<MarkdownTextLeaf> _leavesReading(WidgetTester tester, String text) =>
    <MarkdownTextLeaf>[
      for (final RenderObject ro
          in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        if (ro case final MarkdownTextLeaf leaf
            when leaf.isContentLeaf && leaf.leafText == text)
          leaf,
    ];

/// The one mounted content leaf reading [text], or `null` when none is
/// mounted.
MarkdownTextLeaf? _leafReading(WidgetTester tester, String text) {
  final List<MarkdownTextLeaf> leaves = _leavesReading(tester, text);
  expect(leaves.length, lessThanOrEqualTo(1), reason: 'one leaf reads $text');
  return leaves.isEmpty ? null : leaves.single;
}

/// Mounted content leaves whose text starts with [prefix].
int _mountedLeaves(WidgetTester tester, String prefix) => <MarkdownTextLeaf>[
  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
    if (ro case final MarkdownTextLeaf leaf
        when leaf.isContentLeaf && leaf.leafText.startsWith(prefix))
      leaf,
].length;

/// [box]'s rectangle with its top as a scroll offset of the view and its
/// left edge in global coordinates.
Rect _contentRect(RenderBox box) => Rect.fromLTWH(
  box.localToGlobal(Offset.zero).dx,
  RenderAbstractViewport.of(box).getOffsetToReveal(box, 0.0).offset,
  box.size.width,
  box.size.height,
);

/// Scroll offset at which the leaf reading [text] starts.
double _topOf(WidgetTester tester, String text) =>
    _contentRect(_leafReading(tester, text)!.leafBox).top;

/// Scrolls [scroll] down from the top in short steps and records the
/// rectangle of each leaf in [texts] the first time it is mounted.
Future<Map<String, Rect>> _collectRects(
  WidgetTester tester,
  ScrollController scroll,
  List<String> texts,
) async {
  final Map<String, Rect> rects = <String, Rect>{};
  scroll.jumpTo(0);
  await tester.pump();
  for (int i = 0; i < 400; i++) {
    for (final String t in texts) {
      if (rects.containsKey(t)) {
        continue;
      }
      final MarkdownTextLeaf? leaf = _leafReading(tester, t);
      if (leaf != null) {
        rects[t] = _contentRect(leaf.leafBox);
      }
    }
    if (rects.length == texts.length ||
        scroll.position.pixels >= scroll.position.maxScrollExtent) {
      break;
    }
    scroll.jumpTo(
      (scroll.position.pixels + 100).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
  return rects;
}

/// Scrolls [scroll] down from the top until the leaf reading [text] is
/// mounted, then puts its top [into] pixels above the viewport top.
Future<double> _scrollLeafToTop(
  WidgetTester tester,
  ScrollController scroll,
  String text, {
  double into = 2.0,
}) async {
  scroll.jumpTo(0);
  await tester.pump();
  for (int i = 0; i < 400 && _leafReading(tester, text) == null; i++) {
    scroll.jumpTo(
      (scroll.position.pixels + 150).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
  final double top = _topOf(tester, text);
  scroll.jumpTo(top + into);
  await tester.pump();
  await tester.pump();
  return scroll.position.pixels;
}

/// Rectangles of the mounted list bullets, keyed by the text of the item
/// leaf beside each, read at the view's present offset.
Map<String, Rect> _bulletsBeside(WidgetTester tester, String prefix) {
  final List<RenderMarkdownListBullet> bullets = tester
      .renderObjectList<RenderMarkdownListBullet>(
        find.byType(MarkdownListBullet, skipOffstage: false),
      )
      .toList();
  final List<MarkdownTextLeaf> leaves = <MarkdownTextLeaf>[
    for (final RenderObject ro
        in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
      if (ro case final MarkdownTextLeaf leaf
          when leaf.isContentLeaf && leaf.leafText.startsWith(prefix))
        leaf,
  ];
  final Map<String, Rect> out = <String, Rect>{};
  for (final MarkdownTextLeaf leaf in leaves) {
    final Rect at = _contentRect(leaf.leafBox);
    for (final RenderMarkdownListBullet bullet in bullets) {
      final Rect b = _contentRect(bullet);
      if (b.top >= at.top - 1 && b.top < at.bottom) {
        out[leaf.leafText] = b;
      }
    }
  }
  return out;
}

/// The resolved container of the HTML block at [index] of [doc].
AlignedBlockNode _divOfAt(MarkdownDocument doc, int index) =>
    (doc.blocks[index] as HtmlBlockNode).resolvedBlocks.single
        as AlignedBlockNode;

/// [count] Markdown paragraphs reading `para k`, a blank line between each
/// two.
String _blankParas(int count) =>
    <String>[for (int k = 0; k < count; k++) 'para $k'].join('\n\n');

/// The rectangle of each mounted content leaf whose text starts with
/// [prefix], keyed by its text, read in one pass at the view's offset.
Map<String, Rect> _mountedRects(WidgetTester tester, String prefix) =>
    <String, Rect>{
      for (final RenderObject ro
          in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        if (ro case final MarkdownTextLeaf leaf
            when leaf.isContentLeaf && leaf.leafText.startsWith(prefix))
          leaf.leafText: _contentRect(leaf.leafBox),
    };

/// Scrolls [scroll] from the top to the end in steps of half the viewport
/// and records the rectangle of each content leaf starting with [prefix]
/// the first time it is mounted, with the most leaves mounted at once.
Future<({Map<String, Rect> rects, int mostMounted})> _scrollRects(
  WidgetTester tester,
  ScrollController scroll,
  String prefix,
) async {
  final Map<String, Rect> rects = <String, Rect>{};
  int most = 0;
  scroll.jumpTo(0);
  await tester.pump();
  while (true) {
    final Map<String, Rect> mounted = _mountedRects(tester, prefix);
    if (mounted.length > most) {
      most = mounted.length;
    }
    mounted.forEach((String text, Rect rect) => rects[text] ??= rect);
    if (scroll.position.pixels >= scroll.position.maxScrollExtent) {
      break;
    }
    scroll.jumpTo(
      (scroll.position.pixels + scroll.position.viewportDimension / 2).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
  return (rects: rects, mostMounted: most);
}

/// The weight each mounted content leaf whose text starts with [prefix]
/// paints its text with, keyed by its text.
Map<String, FontWeight?> _weightsOf(WidgetTester tester, String prefix) {
  final Map<String, FontWeight?> out = <String, FontWeight?>{};
  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    if (ro case final RenderMarkdownParagraph leaf
        when leaf.isContentLeaf && leaf.leafText.startsWith(prefix)) {
      FontWeight? weight;
      void walk(InlineSpan span, TextStyle inherited) {
        if (span is! TextSpan) {
          return;
        }
        final TextStyle merged = inherited.merge(span.style);
        if ((span.text ?? '').contains(prefix)) {
          weight = merged.fontWeight;
        }
        for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
          walk(child, merged);
        }
      }

      walk(leaf.paintedText, const TextStyle());
      out[leaf.leafText] = weight;
    }
  }
  return out;
}

/// The distinct nodes Tab reaches in [presses] presses, leaving out the
/// route's focus scope.
Future<List<FocusNode>> _tabStops(WidgetTester tester, int presses) async {
  final List<FocusNode> stops = <FocusNode>[];
  for (int i = 0; i < presses; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (focused != null &&
        focused is! FocusScopeNode &&
        !stops.contains(focused)) {
      stops.add(focused);
    }
  }
  return stops;
}

/// Every semantics node with the link flag.
List<SemanticsNode> _linkNodes(WidgetTester tester) {
  final List<SemanticsNode> out = <SemanticsNode>[];
  bool visit(SemanticsNode node) {
    if (node.getSemanticsData().flagsCollection.isLink) {
      out.add(node);
    }
    node.visitChildren(visit);
    return true;
  }

  tester
      .renderObject(find.byType(MaterialApp))
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!
      .visitChildren(visit);
  return out;
}

/// Every label in [node]'s subtree, [node]'s own first.
List<String> _subtreeLabels(SemanticsNode node) {
  final List<String> labels = <String>[node.getSemanticsData().label];
  node.visitChildren((SemanticsNode child) {
    labels.addAll(_subtreeLabels(child));
    return true;
  });
  return labels;
}

void _noPaint(Canvas canvas, MarkdownBlockDecorationDetails details) {}

void main() {
  group('row table', () {
    // Red until the table exists. Mutation: give an unsplit block
    // `rowInBlock: 0`.
    test('a long list between two paragraphs gives a row per item and one '
        'row per paragraph', () {
      final MarkdownDocument doc = _github('intro\n\n${_items(40)}\n\nafter\n');
      expect(doc.blocks, hasLength(3));
      final ListNode list = doc.blocks[1] as ListNode;
      final MarkdownRowTable table = _table(doc.blocks);
      expect(table.rows, hasLength(42));
      expect(table.rowCount, 42);
      _expectUnsplit(table.rows.first, doc.blocks.first);
      expect(table.rows.first.visibleIndex, 0);
      _expectUnsplit(table.rows.last, doc.blocks.last);
      expect(table.rows.last.visibleIndex, 2);
      expect(table.rowOfVisibleIndex(0), 0);
      expect(table.rowOfVisibleIndex(1), 1);
      expect(table.rowOfVisibleIndex(2), 41);
      expect(table.rowOfId(doc.blocks.first.blockId), 0);
      expect(table.rowOfId(doc.blocks.last.blockId), 41);
      for (int k = 0; k < 40; k++) {
        final MarkdownRowDescriptor row = table.rows[1 + k];
        expect(row.visibleIndex, 1, reason: 'item $k');
        expect(row.path, hasLength(2), reason: 'item $k');
        expect(row.path.first, same(list), reason: 'item $k');
        expect(row.path.last, same(list.items[k]), reason: 'item $k');
        expect(row.rowInBlock, k, reason: 'item $k');
        expect(row.listItemIndex, k, reason: 'item $k');
        expect(table.rowOfId(list.items[k].blockId), 1 + k, reason: 'item $k');
      }
      expect(
        table.rowOfId(list.items.first.blockId),
        table.rowOfVisibleIndex(1),
      );
    });

    // Mutations: attach the notice to the first row of the list; fill
    // `trailingNotices` from the row's own block as well (the short list's
    // row and the long list's last item row then carry their own block's
    // notices).
    test('the last item row of a split list carries the list\'s notice and '
        'no other row does', () {
      final ListNode long = _resolvedHtmlList(40, 30);
      final ListNode short = _resolvedHtmlList(12, 10);
      expect(long.items, hasLength(30));
      expect(long.omissions, const <MarkdownOmission>[
        MarkdownOmission(kind: MarkdownOmissionKind.htmlListItems, count: 10),
      ]);
      expect(short.items, hasLength(10));
      expect(short.omissions, isNotEmpty);
      final MarkdownRowTable table = _table(<MarkdownBlockNode>[long, short]);
      expect(table.rows, hasLength(31));
      for (int r = 0; r < 29; r++) {
        expect(table.rows[r].trailingNotices, isEmpty, reason: 'row $r');
      }
      expect(table.rows[29].path.last, same(long.items.last));
      expect(table.rows[29].trailingNotices, long.omissions);
      _expectUnsplit(table.rows[30], short);
    });

    // Mutation: split every list (the short list gives ten rows).
    test('a list below the split bound is one unsplit row whose block draws '
        'its own notice', () {
      final ListNode short = _resolvedHtmlList(12, 10);
      final MarkdownRowTable table = _table(<MarkdownBlockNode>[short]);
      expect(table.rows, hasLength(1));
      _expectUnsplit(table.rows.single, short);
      expect(table.rowOfId(short.blockId), 0);
      expect(table.rowOfId(short.items.first.blockId), isNull);
    });

    // Mutation: key the cache on the block list alone (the table built
    // with the flag off is not built again).
    testWidgets('one block list and options instance build their table once '
        'across rebuilds, and again for another flag or options instance', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github('intro\n\n${_items(40)}\n');
      final int before = MarkdownRowTable.debugScanCount;
      for (int i = 0; i < 3; i++) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600,
                height: 300,
                child: CustomScrollView(
                  key: ValueKey<int>(i),
                  slivers: <Widget>[SliverMarkdownDocument(document: doc)],
                ),
              ),
            ),
          ),
        );
      }
      expect(MarkdownRowTable.debugScanCount - before, 1);
      final MarkdownRowTable shown = rowTableOf(
        doc.blocks,
        fallbackOptions: doc.options,
        virtualizeContainerItems: true,
      );
      expect(MarkdownRowTable.debugScanCount - before, 1);
      final MarkdownRowTable whole = rowTableOf(
        doc.blocks,
        fallbackOptions: doc.options,
        virtualizeContainerItems: false,
      );
      expect(MarkdownRowTable.debugScanCount - before, 2);
      expect(whole.rows, hasLength(2));
      expect(whole.hasSplitBlocks, isFalse);
      final MarkdownRowTable again = rowTableOf(
        doc.blocks,
        fallbackOptions: doc.options,
        virtualizeContainerItems: true,
      );
      expect(MarkdownRowTable.debugScanCount - before, 3);
      expect(again.rows, hasLength(41));
      expect(shown.rows, hasLength(41));
      rowTableOf(
        doc.blocks,
        fallbackOptions: doc.options.copyWith(),
        virtualizeContainerItems: true,
      );
      expect(MarkdownRowTable.debugScanCount - before, 4);
    });
  });

  group('one table per view', () {
    const String source =
        '---\ntitle: rows\n---\n\nintro\n\n'
        '- item 0\n- item 1\n- item 2\n'
        '- item 3 <img src="a.png" align="left" alt="f">\n'
        '- item 4\n- item 5\n- item 6\n- item 7\n- item 8\n- item 9\n'
        '- item 10\n- item 11\n- item 12\n- item 13\n- item 14\n'
        '- item 15\n- item 16\n- item 17\n- item 18\n- item 19\n\n'
        'after\n';

    Future<(MarkdownDocument, MarkdownController)> pump(
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github(source);
      expect(doc.blocks.first, isA<FrontmatterNode>());
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 300,
              child: MarkdownView.document(
                document: doc,
                controller: controller,
                showFrontmatter: false,
                renderOptions: const MarkdownRenderOptions(
                  virtualizeContainerItems: true,
                ),
              ),
            ),
          ),
        ),
      );
      return (doc, controller);
    }

    // Mutation: let the controller build its own table from
    // `document.blocks` (a second table is built, and its first row is the
    // hidden frontmatter).
    testWidgets('the controller reads the table the sliver builds rows from', (
      WidgetTester tester,
    ) async {
      final int before = MarkdownRowTable.debugScanCount;
      final (MarkdownDocument doc, MarkdownController controller) = await pump(
        tester,
      );
      expect(MarkdownRowTable.debugScanCount - before, 1);
      final List<MarkdownRowTable> tables = debugControllerRowTables(
        controller,
      );
      expect(tables, hasLength(1));
      final MarkdownRowTable table = tables.single;
      expect(table.rows, hasLength(22));
      expect(table.rows.first.path.single, same(doc.blocks[1]));
      expect(table.rows.last.path.single, same(doc.blocks.last));
      await tester.drag(find.byType(Scrollable), const Offset(0, -200));
      await tester.pump();
      expect(debugControllerRowTables(controller).single, same(table));
      expect(MarkdownRowTable.debugScanCount - before, 1);
    });

    // Mutations: index `document.blocks` (the frontmatter moves every row
    // down by one); mark the first row of the list that holds the float.
    testWidgets('the float host rows are the rows of the items that hold a '
        'float, counted over visible rows', (WidgetTester tester) async {
      final (MarkdownDocument _, MarkdownController controller) = await pump(
        tester,
      );
      final MarkdownRowTable table = debugControllerRowTables(controller)
          .single;
      expect(table.rows, hasLength(22));
      expect(table.floatHostRows, <int>[4]);
      for (int r = 0; r < table.rows.length; r++) {
        expect(table.rows[r].hostsFloats, r == 4, reason: 'row $r');
      }
    });

    // Guard: a document whose blocks host no float has no float host rows.
    test('a document with no float has no float host rows', () {
      final MarkdownDocument doc = _github('intro\n\n${_items(20)}\n');
      final MarkdownRowTable table = _table(doc.blocks);
      expect(table.floatHostRows, isEmpty);
      expect(
        table.rows.any((MarkdownRowDescriptor row) => row.hostsFloats),
        isFalse,
      );
    });
  });

  group('split containers', () {
    // Mutation: `rowChildrenOf` ignores aligned blocks (the div is one row
    // and every paragraph is built).
    testWidgets('a long right-to-left div builds only its visible children, '
        'each where the whole column puts it', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '<div dir="rtl">\n${_paras(40)}\n</div>\n',
      );
      final List<String> texts = <String>[
        for (int k = 0; k < 40; k++) 'para $k',
      ];
      final ({MarkdownController controller, ScrollController scroll}) whole =
          await _pumpView(tester, doc, options: _rowsOff);
      expect(_mountedLeaves(tester, 'para '), 40);
      final Map<String, Rect> wholeRects = await _collectRects(
        tester,
        whole.scroll,
        texts,
      );
      final double wholeExtent = whole.scroll.position.maxScrollExtent;
      await tester.pumpWidget(const SizedBox.shrink());
      final ({MarkdownController controller, ScrollController scroll}) rows =
          await _pumpView(tester, doc);
      expect(_mountedLeaves(tester, 'para '), inExclusiveRange(1, 40));
      expect(
        debugControllerRowTables(rows.controller).single.rows,
        hasLength(40),
      );
      final Map<String, Rect> rowRects = await _collectRects(
        tester,
        rows.scroll,
        texts,
      );
      expect(rowRects.keys, unorderedEquals(texts));
      for (final String t in texts) {
        final Rect a = rowRects[t]!;
        final Rect b = wholeRects[t]!;
        expect(a.left, closeTo(b.left, 0.01), reason: t);
        expect(a.top, closeTo(b.top, 0.01), reason: t);
        expect(a.size, b.size, reason: t);
      }
      expect(rows.scroll.position.maxScrollExtent, closeTo(wholeExtent, 0.5));
    });

    // Mutation: a list inside a split container stays one row (every item
    // is built).
    testWidgets('a long list inside a div builds only its visible items, '
        'with the markers of the list outside the div', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument wrapped = _github(
        '<div>\n<ul>\n${_lis(300)}\n</ul>\n</div>\n',
      );
      final MarkdownDocument bare = _github('<ul>\n${_lis(300)}\n</ul>\n');
      final ({MarkdownController controller, ScrollController scroll}) a =
          await _pumpView(tester, bare);
      a.scroll.jumpTo(1500);
      await tester.pump();
      await tester.pump();
      final Map<String, Rect> bareBullets = _bulletsBeside(tester, 'item ');
      await tester.pumpWidget(const SizedBox.shrink());
      final ({MarkdownController controller, ScrollController scroll}) b =
          await _pumpView(tester, wrapped);
      expect(_mountedLeaves(tester, 'item '), inExclusiveRange(1, 60));
      b.scroll.jumpTo(1500);
      await tester.pump();
      await tester.pump();
      expect(_mountedLeaves(tester, 'item '), inExclusiveRange(1, 60));
      final Map<String, Rect> wrappedBullets = _bulletsBeside(tester, 'item ');
      expect(wrappedBullets, isNotEmpty);
      expect(wrappedBullets.keys, unorderedEquals(bareBullets.keys));
      for (final String k in wrappedBullets.keys) {
        expect(wrappedBullets[k], bareBullets[k], reason: k);
      }
    });

    // Mutations: `_measureVirtualList` returns `null` for a block that is
    // not a list; `_resolvePlaceWithItems` ignores `itemId` outside lists.
    testWidgets('a reading place in a split div names its paragraph and '
        'restores to the same offset', (WidgetTester tester) async {
      final MarkdownDocument doc = _github('<div>\n${_paras(40)}\n</div>\n');
      final AlignedBlockNode div = _divOf(doc);
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      final double offset = await _scrollLeafToTop(tester, h.scroll, 'para 30');
      final MarkdownReadingPlace place = h.controller.readingPlace;
      expect(place.blockId, doc.blocks.single.blockId);
      expect(place.itemId, div.children[30].blockId);
      expect(place.itemIndex, 30);
      h.scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(h.controller.readingPlace.itemIndex, isNot(30));
      final Future<bool> jumped = h.controller.jumpToPlace(place);
      await tester.pumpAndSettle();
      expect(await jumped, isTrue);
      expect(h.scroll.position.pixels, closeTo(offset, 1.0));
      expect(h.controller.readingPlace.itemId, div.children[30].blockId);
    });

    // Mutation: keep the two-entry `[block, item]` path (the row of item
    // 250 is not found below the div).
    testWidgets('a line in item 250 of a list in a div maps to that item '
        'and back', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '<div>\n<ul>\n${_lis(300)}\n</ul>\n</div>\n',
      );
      final ListNode list = _divOf(doc).children.single as ListNode;
      final ListItemNode item = list.items[250];
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      final MarkdownRowTable table = debugControllerRowTables(h.controller)
          .single;
      final MarkdownRowDescriptor row =
          table.rows[table.rowOfId(item.blockId)!];
      expect(row.path, hasLength(4));
      expect(row.path.last, same(item));
      expect(row.rowInBlock, 250);
      expect(row.listItemIndex, 250);
      final MarkdownReadingPlace place = MarkdownReadingPlace(
        blockIndex: 0,
        blockId: doc.blocks.single.blockId,
        itemId: item.blockId,
        itemIndex: 250,
      );
      expect(h.controller.lineOfPlace(place), item.span.startLine);
      final Future<bool> moved = h.controller.scrollToLine(
        item.span.startLine,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await moved, isTrue);
      expect(h.controller.readingPlace.itemId, item.blockId);
      expect(h.controller.readingPlace.itemIndex, 250);
      expect(_leafReading(tester, 'item 250'), isNotNull);
    });

    // Mutations (each alone): keep `path.length <= (itemIndex == null ? 1 :
    // 2)` in `scrollToLine`; keep `containerDepth = 2`; keep
    // `containerDepth == 2 ? wantItem : null`; keep the depth-2 check in
    // `_resolvePlaceWithItems`.
    testWidgets('a line jump that aligns nested blocks puts a heading in '
        'item 250 of a list in a div at the top, and its place restores', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github(
        '<div>\n<ul>\n${_lis(300, body: (int k) => k == 250 ? '<p>lead 250</p>\n<p>more 250</p>\n<h3>Deep heading</h3>\n<p>after 250</p>' : 'item $k')}\n</ul>\n</div>\n',
      );
      final ListNode list = _divOf(doc).children.single as ListNode;
      final ListItemNode item = list.items[250];
      final HeadingNode heading = item.children.whereType<HeadingNode>().single;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(
            tester,
            doc,
            options: const MarkdownRenderOptions(
              virtualizeContainerItems: true,
              alignNestedBlocks: true,
            ),
          );
      final Future<bool> moved = h.controller.scrollToLine(
        heading.span.startLine,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await moved, isTrue);
      final double top = _topOf(tester, 'Deep heading');
      expect(h.scroll.position.pixels, closeTo(top, 1.0));
      final MarkdownReadingPlace place = h.controller.readingPlace;
      expect(place.nestedBlockId, heading.blockId);
      expect(place.itemId, item.blockId);
      expect(place.itemIndex, 250);
      h.scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final Future<bool> back = h.controller.jumpToPlace(place);
      await tester.pumpAndSettle();
      expect(await back, isTrue);
      // The offset rests on the heights estimated above the heading, so each
      // jump is held to where the heading is now.
      expect(
        h.scroll.position.pixels,
        closeTo(_topOf(tester, 'Deep heading'), 1.0),
      );
      expect(h.controller.readingPlace.nestedBlockId, heading.blockId);
    });

    // Mutation: keep the depth-2 check in `_resolvePlaceWithItems` (a place
    // whose nested block is its row's own block keeps that nested block).
    testWidgets('a line jump that aligns nested blocks to a paragraph row of '
        'a split div names the row and no nested block', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github('<div>\n${_paras(40)}\n</div>\n');
      final MarkdownBlockNode para = _divOf(doc).children[30];
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(
            tester,
            doc,
            options: const MarkdownRenderOptions(
              virtualizeContainerItems: true,
              alignNestedBlocks: true,
            ),
          );
      expect(doc.blockPathAtLine(para.span.startLine), hasLength(3));
      final Future<bool> moved = h.controller.scrollToLine(
        para.span.startLine,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await moved, isTrue);
      expect(h.controller.readingPlace.itemId, para.blockId);
      expect(h.controller.readingPlace.itemIndex, 30);
      expect(h.controller.readingPlace.nestedBlockId, isNull);

      /// Where the paragraph is on the screen: the scroll offset rests on the
      /// heights estimated above it.
      double at() => _topOf(tester, 'para 30') - h.scroll.position.pixels;
      final double landed = at();
      h.scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final Future<bool> back = h.controller.jumpToPlace(
        MarkdownReadingPlace(
          blockIndex: 0,
          blockId: doc.blocks.single.blockId,
          itemId: para.blockId,
          itemIndex: 30,
          nestedBlockId: para.blockId,
        ),
      );
      await tester.pumpAndSettle();
      expect(await back, isTrue);
      expect(at(), closeTo(landed, 1.0));
      expect(h.controller.readingPlace.itemId, para.blockId);
      expect(h.controller.readingPlace.nestedBlockId, isNull);
    });

    // Mutation: mount only list rows (the anchor's row is never built).
    testWidgets('an anchor on paragraph 35 of an unmounted split div is '
        'mounted and revealed', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        'intro\n\n<div>\n${_paras(40, body: (int k) => k == 35 ? 'para $k <a id="p35"></a>' : 'para $k')}\n</div>\n',
      );
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      expect(_leafReading(tester, 'para 35'), isNull);
      final Future<bool> moved = h.controller.scrollToAnchor(
        'p35',
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await moved, isTrue);
      final MarkdownTextLeaf? leaf = _leafReading(tester, 'para 35');
      expect(leaf, isNotNull);
      final double top = _contentRect(leaf!.leafBox).top;
      expect(top, greaterThanOrEqualTo(h.scroll.position.pixels - 1));
      expect(top, lessThan(h.scroll.position.pixels + 300));
      expect(
        h.controller.readingPlace.itemId,
        _divOfAt(doc, 1).children[35].blockId,
      );
    });

    // Mutations: `_leafGroupsOf` falls back to one context (the match in
    // row 38 is not shown); `revealMatch` looks only for `ListItemNode`
    // (the jump names no row).
    testWidgets('find paints matches in two rows of a split div and reveals '
        'the one in row 38', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '<div>\n${_paras(40, body: (int k) => k == 2 || k == 38 ? 'para $k needle' : 'para $k')}\n</div>\n',
      );
      final AlignedBlockNode div = _divOf(doc);
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      final List<MarkdownTextMatch> matches = h.controller.find('needle');
      expect(matches, hasLength(2));
      h.controller.setHighlights(matches);
      await tester.pump();
      await tester.pump();
      final MarkdownTextLeaf two = _leafReading(tester, 'para 2 needle')!;
      final int at2 = two.leafText.indexOf('needle');
      expect(two.debugFindFillAt(at2), isNotNull);
      final Future<MarkdownRevealResult> shown = h.controller.revealMatch(
        matches[1],
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await shown, MarkdownRevealResult.matchShown);
      expect(h.controller.readingPlace.itemId, div.children[38].blockId);
      final MarkdownTextLeaf last = _leafReading(tester, 'para 38 needle')!;
      expect(last.debugFindFillAt(last.leafText.indexOf('needle')), isNotNull);
    });

    // Mutation: cast the block to `ListNode` in the decorating row builder.
    testWidgets('decorations build on every row of a split div with the '
        'row position and count', (WidgetTester tester) async {
      final MarkdownDocument doc = _github('<div>\n${_paras(40)}\n</div>\n');
      final AlignedBlockNode div = _divOf(doc);
      final ValueNotifier<Set<String>> ids = ValueNotifier<Set<String>>(
        <String>{div.children[1].blockId},
      );
      addTearDown(ids.dispose);
      await _pumpView(
        tester,
        doc,
        decorations: MarkdownBlockDecorations(blockIds: ids, painter: _noPaint),
      );
      expect(tester.takeException(), isNull);
      final List<MarkdownRowDecorationAnchor> anchors = tester
          .widgetList<MarkdownRowDecorationAnchor>(
            find.byType(MarkdownRowDecorationAnchor),
          )
          .toList();
      expect(anchors.length, greaterThan(1));
      for (final MarkdownRowDecorationAnchor anchor in anchors) {
        expect(anchor.blockId, doc.blocks.single.blockId);
        expect(anchor.itemCount, 40);
      }
      expect(
        anchors.map((MarkdownRowDecorationAnchor a) => a.itemIndex).toList(),
        <int>[for (int k = 0; k < anchors.length; k++) k],
      );
    });

    // Mutation: split synthetic nodes (forty rows under the GitHub
    // options).
    test('a synthetic HTML block is one row under any fallback options', () {
      const HtmlBlockNode synthetic = HtmlBlockNode(
        blockId: 'synthetic',
        literal:
            '<div>\n<p>p0</p>\n<p>p1</p>\n<p>p2</p>\n<p>p3</p>\n<p>p4</p>\n'
            '<p>p5</p>\n<p>p6</p>\n<p>p7</p>\n<p>p8</p>\n<p>p9</p>\n'
            '<p>p10</p>\n<p>p11</p>\n<p>p12</p>\n<p>p13</p>\n<p>p14</p>\n'
            '<p>p15</p>\n<p>p16</p>\n<p>p17</p>\n</div>\n',
      );
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions(),
      ]) {
        final MarkdownRowTable table = rowTableOf(
          <MarkdownBlockNode>[synthetic],
          fallbackOptions: options,
          virtualizeContainerItems: true,
        );
        expect(table.rows, hasLength(1));
        _expectUnsplit(table.rows.single, synthetic);
      }
    });

    // Mutations: split it into zero rows (the run has no row children
    // list of its own); fill `trailingNotices` from the row's own block.
    test('a resolved run with no blocks that reports its rest is one row '
        'with no trailing notice', () {
      final MarkdownDocument doc = _github(
        '<div>\n<p>a</p>\n</div>\n',
        budgets: const MarkdownBudgets(maxHtmlBlocks: 0),
      );
      final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
      expect(run.resolvedBlocks, isEmpty);
      expect(run.omissions, isNotEmpty);
      expect(
        rowChildrenOf(run, fallbackOptions: const MarkdownOptions.github()),
        isNull,
      );
      final MarkdownRowTable table = _table(doc.blocks);
      expect(table.rows, hasLength(1));
      _expectUnsplit(table.rows.single, run);
    });

    // Mutations: list the notices outermost first; take only the first
    // split ancestor's notices.
    test('the last row of a split div holds the run\'s rest, after the '
        'notice of the split list it ends', () {
      final MarkdownDocument cut = _github(
        '<div>\n${_paras(40)}\n</div>\n',
        budgets: const MarkdownBudgets(maxHtmlBlocks: 30),
      );
      final AlignedBlockNode div = _divOf(cut);
      expect(div.omissions, hasLength(1));
      expect(div.omissions.single.kind, MarkdownOmissionKind.htmlBlockRest);
      final MarkdownRowTable table = _table(cut.blocks);
      expect(table.rows, hasLength(div.children.length));
      for (int r = 0; r < table.rows.length - 1; r++) {
        expect(table.rows[r].trailingNotices, isEmpty, reason: 'row $r');
      }
      expect(table.rows.last.trailingNotices, div.omissions);

      final MarkdownDocument listCut = _github(
        '<div>\n<p>intro</p>\n<ul>\n${_lis(40)}\n</ul>\n</div>\n'
        '<p>after</p><p>more</p><p>x</p>\n',
        budgets: const MarkdownBudgets(maxHtmlListItems: 20, maxHtmlBlocks: 43),
      );
      final AlignedBlockNode outer = _divOf(listCut);
      final ListNode list = outer.children.last as ListNode;
      expect(list.items, hasLength(20));
      expect(list.omissions.single.kind, MarkdownOmissionKind.htmlListItems);
      expect(outer.omissions.single.kind, MarkdownOmissionKind.htmlBlockRest);
      final MarkdownRowTable listTable = _table(listCut.blocks);
      expect(listTable.rows, hasLength(21));
      for (int r = 0; r < 20; r++) {
        expect(listTable.rows[r].trailingNotices, isEmpty, reason: 'row $r');
      }
      expect(listTable.rows.last.path.last, same(list.items.last));
      expect(listTable.rows.last.trailingNotices, <MarkdownOmission>[
        ...list.omissions,
        ...outer.omissions,
      ]);
    });

    // Mutations: flatten the per-level notices outermost first; give a
    // level the notices of the level inside it.
    test('a row\'s notices per closed ancestor flatten to its trailing '
        'notices, innermost first', () {
      final MarkdownDocument doc = _github(
        '<div>\n<p>intro</p>\n<ul>\n${_lis(40)}\n</ul>\n</div>\n'
        '<p>after</p><p>more</p><p>x</p>\n',
        budgets: const MarkdownBudgets(maxHtmlListItems: 20, maxHtmlBlocks: 43),
      );
      final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
      final AlignedBlockNode div = _divOf(doc);
      final ListNode list = div.children.last as ListNode;
      final MarkdownRowTable table = _table(doc.blocks);
      final MarkdownRowDescriptor last = table.rows.last;
      expect(last.path, <MarkdownBlockNode>[run, div, list, list.items.last]);
      expect(last.closedAncestors, 3);
      // The run's rest is the div's, so the HTML block lists none.
      expect(last.closingNotices, <List<MarkdownOmission>>[
        list.omissions,
        div.omissions,
        const <MarkdownOmission>[],
      ]);
      expect(last.closingNoticesAt(2), list.omissions);
      expect(last.closingNoticesAt(1), div.omissions);
      expect(last.closingNoticesAt(0), isEmpty);
      expect(last.trailingNotices, <MarkdownOmission>[
        for (final List<MarkdownOmission> level in last.closingNotices)
          ...level,
      ]);
      expect(
        last.trailingNotices.first.kind,
        MarkdownOmissionKind.htmlListItems,
      );
      expect(
        last.trailingNotices.last.kind,
        MarkdownOmissionKind.htmlBlockRest,
      );

      // A row that closes only the list lists the list's notices at its
      // level and none at the levels it leaves open.
      final MarkdownDocument open = _github(
        '<div>\n<ul>\n${_lis(40)}\n</ul>\n<p>outro</p>\n</div>\n',
        budgets: const MarkdownBudgets(maxHtmlListItems: 20),
      );
      final ListNode inner = _divOf(open).children.first as ListNode;
      final MarkdownRowTable openTable = _table(open.blocks);
      final MarkdownRowDescriptor listEnd = openTable.rows[19];
      expect(listEnd.path.last, same(inner.items.last));
      expect(listEnd.closedAncestors, 1);
      expect(listEnd.closingNotices, <List<MarkdownOmission>>[inner.omissions]);
      expect(listEnd.closingNoticesAt(2), inner.omissions);
      expect(listEnd.closingNoticesAt(1), isEmpty);
      expect(listEnd.closingNoticesAt(0), isEmpty);
      expect(listEnd.trailingNotices, inner.omissions);
      for (int r = 0; r < 19; r++) {
        expect(openTable.rows[r].closingNotices, isEmpty, reason: 'row $r');
      }
    });

    // Mutation: always leave the HTML block's rest out of its closing
    // notices (the arm that lists the rest when its last resolved block does
    // not carry it).
    test('a split HTML block whose last resolved block does not carry the '
        'rest lists it on its last row', () {
      const MarkdownOptions plain = MarkdownOptions(
        budgets: MarkdownBudgets(maxHtmlBlocks: 30),
      );
      final MarkdownDocument doc = _engine.parse(
        '${_paras(40)}\n',
        options: plain,
      );
      final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
      expect(run.omissions, isNotEmpty);
      expect(run.resolvedBlocks.last.omissions, isEmpty);
      final MarkdownRowTable table = rowTableOf(
        doc.blocks,
        fallbackOptions: plain,
        virtualizeContainerItems: true,
      );
      expect(table.rows, hasLength(30));
      for (int r = 0; r < table.rows.length - 1; r++) {
        expect(table.rows[r].trailingNotices, isEmpty, reason: 'row $r');
      }
      expect(table.rows.last.trailingNotices, run.omissions);

      const MarkdownOptions github = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlocks: 30),
      );
      final MarkdownDocument carried = _engine.parse(
        '${_paras(40)}\n',
        options: github,
      );
      final MarkdownRowTable carriedTable = rowTableOf(
        carried.blocks,
        fallbackOptions: github,
        virtualizeContainerItems: true,
      );
      expect(carriedTable.rows, hasLength(30));
      for (final MarkdownRowDescriptor row in carriedTable.rows) {
        expect(row.trailingNotices, isEmpty);
      }
    });

    // Mutations: index `document.blocks` (the frontmatter moves the row by
    // one); mark the div's first row.
    testWidgets('a float in paragraph 3 of a split div marks that row '
        'alone, counted over visible rows', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '---\ntitle: rows\n---\n\n<div>\n${_paras(40, body: (int k) => k == 3 ? 'para 3 <img src="a.png" align="left" alt="f">' : 'para $k')}\n</div>\n',
      );
      expect(doc.blocks.first, isA<FrontmatterNode>());
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 300,
              child: MarkdownView.document(
                document: doc,
                controller: controller,
                showFrontmatter: false,
                renderOptions: _rowsOn,
              ),
            ),
          ),
        ),
      );
      final MarkdownRowTable table = debugControllerRowTables(controller)
          .single;
      expect(table.rows, hasLength(40));
      expect(table.floatHostRows, <int>[3]);
    });

    // Mutations: pass `rowInBlock` to `buildMarkdownListItemRow` (the
    // numbering shifts and the last rows throw); register mounted item
    // contexts by `listItemIndex` (the two lists collide); build every
    // row that is not a list item through `buildBlock` of the top block.
    testWidgets('a div holding a paragraph and three lists numbers its rows '
        'across the lists and each list by its own items', (
      WidgetTester tester,
    ) async {
      String items(String tag, String name) =>
          '<$tag>\n${_lis(20, body: (int k) => '$name $k')}\n</$tag>';
      final MarkdownDocument doc = _github(
        '<div>\n<p>intro</p>\n${items('ol', 'ord')}\n${items('ul', 'una')}\n'
        '${items('ul', 'unb')}\n</div>\n',
      );
      final AlignedBlockNode div = _divOf(doc);
      final ListNode second = div.children[3] as ListNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      final MarkdownRowTable table = debugControllerRowTables(h.controller)
          .single;
      expect(table.rows, hasLength(61));
      final MarkdownRowDescriptor firstOrdered = table.rows[1];
      expect(firstOrdered.rowInBlock, 1);
      expect(firstOrdered.listItemIndex, 0);
      expect(
        find.byWidgetPredicate(
          (Widget w) => w is FastMarkdownText && w.plainText == '1.',
        ),
        findsOneWidget,
      );
      expect(_leafReading(tester, 'ord 0'), isNotNull);
      final double offset = await _scrollLeafToTop(tester, h.scroll, 'unb 5');
      expect(_leafReading(tester, 'ord 0'), isNull);
      expect(_leafReading(tester, 'una 0'), isNull);
      final Map<ListNode, String> names = <ListNode, String>{
        div.children[1] as ListNode: 'ord',
        div.children[2] as ListNode: 'una',
        second: 'unb',
      };
      int checked = 0;
      for (final MarkdownContainerItemWidget row
          in tester.widgetList<MarkdownContainerItemWidget>(
            find.byType(MarkdownContainerItemWidget),
          )) {
        final MarkdownRowDescriptor d =
            table.rows[table.rowOfId(row.rowBlock.blockId)!];
        expect(row.itemIndex, d.rowInBlock);
        final ListNode owner = d.path[d.path.length - 2] as ListNode;
        expect(d.path.last, same(owner.items[d.listItemIndex!]));
        expect(
          _leafReading(tester, '${names[owner]} ${d.listItemIndex}'),
          isNotNull,
          reason: 'row ${d.rowInBlock}',
        );
        checked++;
      }
      expect(checked, greaterThan(3));
      final MarkdownReadingPlace place = h.controller.readingPlace;
      expect(place.itemId, second.items[5].blockId);
      expect(place.itemIndex, 46);
      h.scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final Future<bool> back = h.controller.jumpToPlace(place);
      await tester.pumpAndSettle();
      expect(await back, isTrue);
      expect(h.scroll.position.pixels, closeTo(offset, 1.0));
    });

    // Mutation: stop splitting below the top block (the inner div is one
    // row and its paragraphs have no row).
    testWidgets('a div inside a div splits into the inner paragraphs, whose '
        'places restore', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '<div>\n<div>\n${_paras(40)}\n</div>\n</div>\n',
      );
      final AlignedBlockNode outer = _divOf(doc);
      final AlignedBlockNode inner = outer.children.single as AlignedBlockNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      final MarkdownRowTable table = debugControllerRowTables(h.controller)
          .single;
      expect(table.rows, hasLength(40));
      final MarkdownRowDescriptor row =
          table.rows[table.rowOfId(inner.children[25].blockId)!];
      expect(row.path, <MarkdownBlockNode>[
        doc.blocks.single,
        outer,
        inner,
        inner.children[25],
      ]);
      expect(row.rowInBlock, 25);
      expect(table.rowOfId(inner.blockId), 0);
      final double offset = await _scrollLeafToTop(tester, h.scroll, 'para 25');
      final MarkdownReadingPlace place = h.controller.readingPlace;
      expect(place.itemId, inner.children[25].blockId);
      expect(place.itemIndex, 25);
      h.scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final Future<bool> back = h.controller.jumpToPlace(place);
      await tester.pumpAndSettle();
      expect(await back, isTrue);
      expect(h.scroll.position.pixels, closeTo(offset, 1.0));
    });

    // Mutations: build rows without the ancestor's alignment twin (the
    // rows start at the left); put the anchor on every row.
    testWidgets('a centred div centres each row as its column does and '
        'mounts its anchor on the first row only', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '<div align="center" id="box">\n${_paras(40)}\n</div>\n',
      );
      final List<String> texts = <String>[
        for (int k = 0; k < 40; k++) 'para $k',
      ];
      final ({MarkdownController controller, ScrollController scroll}) whole =
          await _pumpView(tester, doc, options: _rowsOff);
      final Map<String, Rect> wholeRects = await _collectRects(
        tester,
        whole.scroll,
        texts,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      final ({MarkdownController controller, ScrollController scroll}) rows =
          await _pumpView(tester, doc);
      int anchorsOf(String slug) => tester
          .widgetList<MarkdownAnchorTarget>(
            find.byType(MarkdownAnchorTarget, skipOffstage: false),
          )
          .where((MarkdownAnchorTarget t) => t.slugs.contains(slug))
          .length;
      expect(anchorsOf('box'), 1);
      expect(
        find.ancestor(
          of: find.byWidgetPredicate(
            (Widget w) => w is MarkdownAnchorTarget && w.slugs.contains('box'),
          ),
          matching: find.byType(MarkdownContainerItemWidget),
        ),
        findsOneWidget,
      );
      final Map<String, Rect> rowRects = await _collectRects(
        tester,
        rows.scroll,
        texts,
      );
      for (final String t in texts) {
        expect(rowRects[t]!.left, closeTo(wholeRects[t]!.left, 0.01));
        expect(rowRects[t]!.top, closeTo(wholeRects[t]!.top, 0.01));
        expect(rowRects[t]!.size, wholeRects[t]!.size, reason: t);
      }
      expect(wholeRects['para 0']!.left, greaterThan(100));
      expect(anchorsOf('box'), 0);
      final Future<bool> moved = rows.controller.scrollToAnchor(
        'box',
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await moved, isTrue);
      expect(rows.scroll.position.pixels, closeTo(0, 1.0));
      expect(anchorsOf('box'), 1);
    });
  });

  group('facts the rows keep', () {
    // Mutation: register the top block's context as every row's host (the
    // walk from row 30 misses its host and the guard fires).
    testWidgets('a match in row 30 of a split div reads the page under a '
        'consumer fill', (WidgetTester tester) async {
      const MarkdownThemeData theme = MarkdownThemeData.dark();
      final MarkdownDocument doc = _github(
        '<div>\n${_paras(40, body: (int k) => k == 30 ? 'para 30 needle' : 'para $k')}\n</div>\n',
      );
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(
            tester,
            doc,
            theme: theme,
            backdrop: const Color(0xFFE2E8F0),
          );
      await _scrollLeafToTop(tester, h.scroll, 'para 30 needle');
      h.controller.setHighlights(h.controller.find('needle'));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      final MarkdownTextLeaf leaf = _leafReading(tester, 'para 30 needle')!;
      final int start = leaf.leafText.indexOf('needle');
      final Color want = markdownTextOnFill(
        fill: theme.findMatchColor,
        surface: theme.effectivePageBackground,
      );
      expect(want, const Color(0xFFFFFFFF));
      for (int o = start; o < start + 'needle'.length; o++) {
        expect(leaf.debugFindTextColorAt(o), want, reason: 'text at $o');
      }
    });

    // Mutation: drop the theme report from the container row host (the
    // match keeps the colour of the theme before).
    testWidgets('a match in row 30 of a split div follows a change of the '
        'page colour', (WidgetTester tester) async {
      const Color paleFind = Color(0x40FFD700);
      final MarkdownThemeData dark = const MarkdownThemeData.dark().copyWith(
        pageBackground: const Color(0xFF0F172A),
        findMatchColor: paleFind,
      );
      final MarkdownThemeData light = dark.copyWith(
        pageBackground: const Color(0xFFFFFFFF),
      );
      final MarkdownDocument doc = _github(
        '<div>\n${_paras(40, body: (int k) => k == 30 ? 'para 30 needle' : 'para $k')}\n</div>\n',
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await _pumpView(
        tester,
        doc,
        theme: dark,
        controller: controller,
        scroll: scroll,
      );
      await _scrollLeafToTop(tester, scroll, 'para 30 needle');
      controller.setHighlights(controller.find('needle'));
      await tester.pump();
      await tester.pump();
      Color textAt(MarkdownThemeData theme) => markdownTextOnFill(
        fill: theme.findMatchColor,
        surface: theme.effectivePageBackground,
      );
      expect(textAt(dark), isNot(textAt(light)));
      MarkdownTextLeaf leaf = _leafReading(tester, 'para 30 needle')!;
      int start = leaf.leafText.indexOf('needle');
      expect(leaf.debugFindTextColorAt(start), textAt(dark));
      await _pumpView(
        tester,
        doc,
        theme: light,
        controller: controller,
        scroll: scroll,
      );
      await tester.pump();
      leaf = _leafReading(tester, 'para 30 needle')!;
      start = leaf.leafText.indexOf('needle');
      expect(leaf.debugFindTextColorAt(start), textAt(light));
    });

    // Mutation: split inside the run (forty rows, forty link targets).
    testWidgets('blocks inside one link are one row with one link target', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github(
        '<a href="https://example.com/u">\n${_paras(40)}\n</a>\n',
      );
      final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
      expect(run.resolvedBlocks, hasLength(40));
      expect(_table(doc.blocks).rows, hasLength(1));
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(
            tester,
            doc,
            delegates: MarkdownBuilderDelegates(
              onTapLink: (String destination, String? title) {},
            ),
          );
      expect(debugControllerRowTables(h.controller), isEmpty);
      expect(
        find.byType(MarkdownBlockLinkTarget, skipOffstage: false),
        findsOneWidget,
      );
      final Finder inLink = find.descendant(
        of: find.byType(MarkdownBlockLinkTarget, skipOffstage: false),
        matching: find.byWidgetPredicate((Widget w) => true),
        skipOffstage: false,
      );
      expect(inLink, findsWidgets);
      expect(_mountedLeaves(tester, 'para '), 40);
    });

    // Mutation: `lastChildIndex` without `+ blocks.length - 1` (the run's
    // row builds its first paragraph alone, and every later row sits
    // higher than the unsplit column puts it).
    testWidgets('a link around three paragraphs of a split div is one row '
        'building all three where the whole column puts them', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github(
        '<div>\n${<String>[for (int k = 0; k < 40; k++) switch (k) {
            10 => '<a href="https://example.com/u"><p>para 10</p>',
            12 => '<p>para 12</p></a>',
            _ => '<p>para $k</p>',
          }].join('\n')}\n</div>\n',
      );
      final AlignedBlockNode div = _divOf(doc);
      final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
        onTapLink: (String destination, String? title) {},
      );
      final List<String> texts = <String>[
        for (int k = 0; k < 40; k++) 'para $k',
      ];
      final MarkdownRowTable table = _table(doc.blocks);
      expect(table.rows, hasLength(38));
      expect(table.rows[10].blocks, <MarkdownBlockNode>[
        div.children[10],
        div.children[11],
        div.children[12],
      ]);
      expect(table.rows[11].path.last, same(div.children[13]));

      final ({MarkdownController controller, ScrollController scroll}) whole =
          await _pumpView(tester, doc, options: _rowsOff, delegates: delegates);
      final Map<String, Rect> wholeRects = await _collectRects(
        tester,
        whole.scroll,
        texts,
      );
      final double wholeExtent = whole.scroll.position.maxScrollExtent;
      await tester.pumpWidget(const SizedBox.shrink());

      final ({MarkdownController controller, ScrollController scroll}) rows =
          await _pumpView(tester, doc, delegates: delegates);
      expect(
        debugControllerRowTables(rows.controller).single.rows,
        hasLength(38),
      );
      final Map<String, Rect> rowRects = await _collectRects(
        tester,
        rows.scroll,
        texts,
      );
      expect(rowRects.keys, unorderedEquals(texts));
      for (final String t in texts) {
        final Rect a = rowRects[t]!;
        final Rect b = wholeRects[t]!;
        expect(a.left, closeTo(b.left, 0.01), reason: t);
        expect(a.top, closeTo(b.top, 0.01), reason: t);
        expect(a.size, b.size, reason: t);
      }
      expect(rows.scroll.position.maxScrollExtent, closeTo(wholeExtent, 0.5));

      final List<MarkdownTextMatch> matches = rows.controller.find('para 11');
      expect(matches, hasLength(1));
      rows.scroll.jumpTo(0);
      await tester.pump();
      final Future<MarkdownRevealResult> shown = rows.controller.revealMatch(
        matches.single,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await shown, MarkdownRevealResult.matchShown);
      expect(rows.controller.readingPlace.itemIndex, 10);

      final Finder target = find.byType(
        MarkdownBlockLinkTarget,
        skipOffstage: false,
      );
      expect(target, findsOneWidget);
      final RenderObject targetBox = tester.renderObject(target);
      for (final String t in <String>['para 10', 'para 11', 'para 12']) {
        RenderObject? node = _leafReading(tester, t)!.leafBox;
        while (node != null && !identical(node, targetBox)) {
          node = node.parent;
        }
        expect(node, same(targetBox), reason: t);
      }
    });
  });

  group('blocks across blank lines', () {
    const List<(String, MarkdownOptions)> presets = <(String, MarkdownOptions)>[
      ('github', MarkdownOptions.github()),
      ('githubComment', MarkdownOptions.githubComment()),
    ];

    // Mutation: `rowChildrenOf` returns `null` for an aligned block (the div
    // is one row and every paragraph is built).
    for (final (String name, MarkdownOptions options) in presets) {
      testWidgets('a div holding 400 paragraphs across blank lines builds '
          'only its visible paragraphs, each where the whole div puts it, '
          'under $name', (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse(
          '<div>\n\n${_blankParas(400)}\n\n</div>\n',
          options: options,
        );
        expect(doc.blocks.single, isA<AlignedBlockNode>());
        final ({MarkdownController controller, ScrollController scroll}) whole =
            await _pumpView(tester, doc, options: _rowsOff);
        final Map<String, Rect> wholeRects = _mountedRects(tester, 'para ');
        expect(wholeRects, hasLength(400));
        final double wholeExtent = whole.scroll.position.maxScrollExtent;
        await tester.pumpWidget(const SizedBox.shrink());
        final ({MarkdownController controller, ScrollController scroll}) rows =
            await _pumpView(tester, doc);
        expect(
          debugControllerRowTables(rows.controller).single.rows,
          hasLength(400),
        );
        final ({Map<String, Rect> rects, int mostMounted}) seen =
            await _scrollRects(tester, rows.scroll, 'para ');
        expect(seen.mostMounted, inExclusiveRange(1, 40));
        expect(seen.rects.keys, unorderedEquals(wholeRects.keys));
        for (final String t in wholeRects.keys) {
          final Rect a = seen.rects[t]!;
          final Rect b = wholeRects[t]!;
          expect(a.left, closeTo(b.left, 0.01), reason: t);
          expect(a.top, closeTo(b.top, 0.01), reason: t);
          expect(a.size, b.size, reason: t);
        }
        expect(rows.scroll.position.maxScrollExtent, closeTo(wholeExtent, 0.5));
      });
    }

    // Mutation: keep consecutive top-level blocks that share a wrapper
    // entry of any kind in one row (the 400 bold paragraphs are one row and
    // every one is built).
    for (final (String name, MarkdownOptions options) in presets) {
      testWidgets('a stray <b> above 400 paragraphs builds only the visible '
          'paragraphs, each drawn bold, under $name', (
        WidgetTester tester,
      ) async {
        final MarkdownDocument doc = _engine.parse(
          '<b>\n\n${_blankParas(400)}\n',
          options: options,
        );
        expect(doc.blocks.length, greaterThanOrEqualTo(400));
        final ({MarkdownController controller, ScrollController scroll}) h =
            await _pumpView(tester, doc);
        expect(_mountedLeaves(tester, 'para '), inExclusiveRange(1, 40));
        h.scroll.jumpTo(h.scroll.position.maxScrollExtent / 2);
        await tester.pump();
        final Map<String, FontWeight?> weights = _weightsOf(tester, 'para ');
        expect(weights.length, inExclusiveRange(1, 40));
        expect(weights.keys, isNot(contains('para 0')));
        weights.forEach((String text, FontWeight? weight) {
          expect(weight, FontWeight.w700, reason: text);
        });
      });
    }

    // Mutation: a list inside a split container stays one row (every item
    // is built).
    testWidgets('a long list between <div> and </div> across blank lines '
        'builds only its visible items, with the markers of the list '
        'outside the div', (WidgetTester tester) async {
      final MarkdownDocument wrapped = _github(
        '<div>\n\n<ul>\n${_lis(300)}\n</ul>\n\n</div>\n',
      );
      expect(wrapped.blocks.single, isA<AlignedBlockNode>());
      final MarkdownDocument bare = _github('<ul>\n${_lis(300)}\n</ul>\n');
      final ({MarkdownController controller, ScrollController scroll}) a =
          await _pumpView(tester, bare);
      a.scroll.jumpTo(1500);
      await tester.pump();
      await tester.pump();
      final Map<String, Rect> bareBullets = _bulletsBeside(tester, 'item ');
      await tester.pumpWidget(const SizedBox.shrink());
      final ({MarkdownController controller, ScrollController scroll}) b =
          await _pumpView(tester, wrapped);
      expect(_mountedLeaves(tester, 'item '), inExclusiveRange(1, 60));
      b.scroll.jumpTo(1500);
      await tester.pump();
      await tester.pump();
      expect(_mountedLeaves(tester, 'item '), inExclusiveRange(1, 60));
      final Map<String, Rect> wrappedBullets = _bulletsBeside(tester, 'item ');
      expect(wrappedBullets, isNotEmpty);
      expect(wrappedBullets.keys, unorderedEquals(bareBullets.keys));
      for (final String k in wrappedBullets.keys) {
        expect(wrappedBullets[k], bareBullets[k], reason: k);
      }
    });

    // Mutation: pass `rowInBlock` to `buildMarkdownListItemRow` in place of
    // the item's index in its own list (the first ordered row draws `2.`).
    testWidgets('a div across blank lines holding a paragraph and three lists '
        'numbers each list by its own items and restores a place in the '
        'third list', (WidgetTester tester) async {
      String items(String tag, String name) =>
          '<$tag>\n${_lis(20, body: (int k) => '$name $k')}\n</$tag>';
      final MarkdownDocument doc = _github(
        '<div>\n\n<p>intro</p>\n\n${items('ol', 'ord')}\n\n'
        '${items('ul', 'una')}\n\n${items('ul', 'unb')}\n\n</div>\n',
      );
      final AlignedBlockNode div = doc.blocks.single as AlignedBlockNode;
      expect(div.children, hasLength(4));
      final ListNode second = div.children[3] as ListNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc);
      final MarkdownRowTable table = debugControllerRowTables(h.controller)
          .single;
      expect(table.rows, hasLength(61));
      expect(table.rows[1].listItemIndex, 0);
      expect(
        find.byWidgetPredicate(
          (Widget w) => w is FastMarkdownText && w.plainText == '1.',
        ),
        findsOneWidget,
      );
      expect(_leafReading(tester, 'ord 0'), isNotNull);
      final double offset = await _scrollLeafToTop(tester, h.scroll, 'unb 5');
      expect(_leafReading(tester, 'ord 0'), isNull);
      expect(_leafReading(tester, 'una 0'), isNull);
      final Map<ListNode, String> names = <ListNode, String>{
        div.children[1] as ListNode: 'ord',
        div.children[2] as ListNode: 'una',
        second: 'unb',
      };
      int checked = 0;
      for (final MarkdownContainerItemWidget row
          in tester.widgetList<MarkdownContainerItemWidget>(
            find.byType(MarkdownContainerItemWidget),
          )) {
        final MarkdownRowDescriptor d =
            table.rows[table.rowOfId(row.rowBlock.blockId)!];
        final ListNode owner = d.path[d.path.length - 2] as ListNode;
        expect(
          _leafReading(tester, '${names[owner]} ${d.listItemIndex}'),
          isNotNull,
          reason: 'row ${d.rowInBlock}',
        );
        checked++;
      }
      expect(checked, greaterThan(3));
      final MarkdownReadingPlace place = h.controller.readingPlace;
      expect(place.itemId, second.items[5].blockId);
      expect(place.itemIndex, 46);
      h.scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final Future<bool> back = h.controller.jumpToPlace(place);
      await tester.pumpAndSettle();
      expect(await back, isTrue);
      expect(h.scroll.position.pixels, closeTo(offset, 1.0));
    });

    // Mutation: split a run with no resolved blocks (it gives no row and its
    // notice is drawn nowhere).
    testWidgets('a div across blank lines cut to nothing is one row that '
        'draws its own rest notice', (WidgetTester tester) async {
      final MarkdownDocument doc = _github(
        '<div>\n\n${_blankParas(40)}\n\n</div>\n',
        budgets: const MarkdownBudgets(maxHtmlBlocks: 0),
      );
      final HtmlBlockNode run = doc.blocks.single as HtmlBlockNode;
      expect(run.resolvedBlocks, isEmpty);
      expect(run.omissions.single.kind, MarkdownOmissionKind.htmlBlockRest);
      final MarkdownRowTable table = _table(doc.blocks);
      expect(table.rows, hasLength(1));
      _expectUnsplit(table.rows.single, run);
      final List<MarkdownOmission> drawn = <MarkdownOmission>[];
      await _pumpView(
        tester,
        doc,
        delegates: MarkdownBuilderDelegates(
          omissionBuilder: (BuildContext context, MarkdownOmission omission) {
            drawn.add(omission);
            return const Text('rest notice');
          },
        ),
      );
      expect(find.text('rest notice'), findsOneWidget);
      expect(drawn, run.omissions);
    });
  });

  group('top-level blocks under one link', () {
    final MarkdownBuilderDelegates linked = MarkdownBuilderDelegates(
      onTapLink: (String destination, String? title) {},
    );
    final String linkSource =
        '<a href="https://example.com/u">\n\n${_blankParas(30)}\n\n</a>\n\n'
        'after\n';

    // Mutations: one row per top-level block (thirty link targets, thirty
    // stops and thirty link nodes); twice the gap below each block inside
    // the run's row (every paragraph after the first moves down).
    for (final (String name, MarkdownRenderOptions options)
        in <(String, MarkdownRenderOptions)>[
          ('rows on', _rowsOn),
          ('rows off', _rowsOff),
        ]) {
      testWidgets('thirty paragraphs one <a> holds across blank lines are one '
          'row with one Tab stop and one link node holding them, placed as '
          'the same paragraphs with no <a>, and the paragraph after is its '
          'own row, '
          '$name', (WidgetTester tester) async {
        final MarkdownDocument doc = _github(linkSource);
        expect(doc.blocks, hasLength(31));
        final MarkdownRowTable table = rowTableOf(
          doc.blocks,
          fallbackOptions: doc.options,
          virtualizeContainerItems: options.virtualizeContainerItems,
        );
        expect(table.rows, hasLength(2));
        expect(table.rows.first.blocks, doc.blocks.sublist(0, 30));
        expect(table.rows.first.path.single, same(doc.blocks.first));
        expect(table.rows.last.blocks.single, same(doc.blocks.last));
        expect(table.rows.last.visibleIndex, 30);
        expect(table.rowOfVisibleIndex(29), 0);
        expect(table.rowCountOfBlock(29), 1);
        expect(table.rowOfId(doc.blocks[17].blockId), 0);

        tester.view.physicalSize = const Size(800, 6000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final MarkdownDocument bare = _github('${_blankParas(30)}\n\nafter\n');
        expect(bare.blocks, hasLength(31));
        await _pumpView(tester, bare, options: options, height: 6000);
        final Map<String, Rect> plain = _mountedRects(tester, '');
        await tester.pumpWidget(const SizedBox.shrink());

        final ({MarkdownController controller, ScrollController scroll}) h =
            await _pumpView(
              tester,
              doc,
              options: options,
              height: 6000,
              delegates: linked,
            );
        expect(h.scroll.position.maxScrollExtent, 0.0);
        expect(
          find.byType(MarkdownBlockLinkTarget, skipOffstage: false),
          findsOneWidget,
        );
        final Map<String, Rect> grouped = _mountedRects(tester, '');
        expect(grouped.keys, unorderedEquals(plain.keys));
        expect(grouped.keys, hasLength(31));
        for (final String t in plain.keys) {
          expect(grouped[t], plain[t], reason: t);
        }
        final RenderObject targetBox = tester.renderObject(
          find.byType(MarkdownBlockLinkTarget),
        );
        for (int k = 0; k < 30; k++) {
          RenderObject? node = _leafReading(tester, 'para $k')!.leafBox;
          while (node != null && !identical(node, targetBox)) {
            node = node.parent;
          }
          expect(node, same(targetBox), reason: 'para $k');
        }
        RenderObject? after = _leafReading(tester, 'after')!.leafBox;
        while (after != null && !identical(after, targetBox)) {
          after = after.parent;
        }
        expect(after, isNull);

        final List<SemanticsNode> links = _linkNodes(tester);
        expect(links, hasLength(1));
        final List<String> labels = _subtreeLabels(links.single);
        for (int k = 0; k < 30; k++) {
          expect(labels.join('\n'), contains('para $k'), reason: 'para $k');
        }
        expect(labels.join('\n'), isNot(contains('after')));
        final List<FocusNode> stops = await _tabStops(tester, 6);
        expect(
          <String?>[
            for (final FocusNode stop in stops)
              if (stop.debugLabel != 'SelectableRegion') stop.debugLabel,
          ],
          <String>['Markdown block link'],
        );
      });
    }

    // Mutation: one decoration anchor per link-run row, keyed to its first
    // block (block 0 paints the whole run's box, block 2 paints nothing).
    for (final (String name, MarkdownRenderOptions options)
        in <(String, MarkdownRenderOptions)>[
          ('rows on', _rowsOn),
          ('rows off', _rowsOff),
        ]) {
      testWidgets('each block of a run one <a> holds paints its own '
          'decoration box, as the same paragraphs with no <a> do, $name', (
        WidgetTester tester,
      ) async {
        Future<Map<int, MarkdownBlockDecorationDetails>> decorated(
          MarkdownDocument doc,
          MarkdownBuilderDelegates delegates,
        ) async {
          final ValueNotifier<Set<String>> ids = ValueNotifier<Set<String>>(
            <String>{
              for (final int i in <int>[0, 2, 5]) doc.blocks[i].blockId,
            },
          );
          addTearDown(ids.dispose);
          await _pumpView(
            tester,
            doc,
            options: options,
            delegates: delegates,
            decorations: MarkdownBlockDecorations(
              blockIds: ids,
              painter: _noPaint,
            ),
          );
          expect(tester.takeException(), isNull);
          final MarkdownBlockAnchorRegistry registry = tester.allStates
              .whereType<BlockAnchorHostDebug>()
              .map((BlockAnchorHostDebug h) => h.debugAnchorRegistry)
              .nonNulls
              .single;
          final Map<int, MarkdownBlockDecorationDetails> boxes =
              <int, MarkdownBlockDecorationDetails>{
                for (final int i in <int>[0, 2, 5])
                  i: registry
                      .debugDecorationDetailsOf(doc.blocks[i].blockId)
                      .single,
              };
          await tester.pumpWidget(const SizedBox.shrink());
          return boxes;
        }

        final MarkdownDocument doc = _github(
          '<a href="https://example.com/u">\n\n${_blankParas(5)}\n\n</a>'
          '\n\nafter\n',
        );
        expect(doc.blocks, hasLength(6));
        expect(_table(doc.blocks).rows, hasLength(2));
        final Map<int, MarkdownBlockDecorationDetails> linkedBoxes =
            await decorated(doc, linked);
        final Map<int, MarkdownBlockDecorationDetails> bareBoxes =
            await decorated(
              _github('${_blankParas(5)}\n\nafter\n'),
              const MarkdownBuilderDelegates(),
            );
        for (final int i in <int>[0, 2, 5]) {
          expect(linkedBoxes[i]!.rect, bareBoxes[i]!.rect, reason: 'block $i');
          expect(linkedBoxes[i]!.rowRect, bareBoxes[i]!.rect, reason: '$i');
          expect(linkedBoxes[i]!.depth, 0, reason: 'block $i');
        }
        expect(bareBoxes[0]!.rect.height, lessThan(bareBoxes[2]!.rect.top));
      });
    }

    // Mutation: one row per top-level block (400 rows, a few built).
    testWidgets('an <a href> left open above 400 paragraphs is one row that '
        'builds every paragraph, the cost an element open to the end takes', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _github(
        '<a href="https://example.com/u">\n\n${_blankParas(400)}\n',
      );
      expect(doc.blocks, hasLength(400));
      expect(_table(doc.blocks).rows, hasLength(1));
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpView(tester, doc, delegates: linked);
      expect(debugControllerRowTables(h.controller).single.rows, hasLength(1));
      expect(_mountedLeaves(tester, 'para '), 400);
      expect(
        find.byType(MarkdownBlockLinkTarget, skipOffstage: false),
        findsOneWidget,
      );
    });
  });

  group('a table after an edit', () {
    const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
      engine: MarkdownEngine(defaultOptions: MarkdownOptions.github()),
    );

    /// The document [r] holds with [text] typed at the end of the first
    /// line that reads [at].
    IncrementalParseResult typeAfter(
      IncrementalParseResult r,
      String at,
      String text,
    ) {
      final String source = r.document.source;
      final int offset = source.indexOf(at) + at.length;
      return parser.parseIncremental(
        '${source.substring(0, offset)}$text${source.substring(offset)}',
        previousResult: r,
        editStartOffset: offset,
        editOldEndOffset: offset,
        editNewEndOffset: offset + text.length,
      );
    }

    /// The table a scan of [blocks] gives, read from a copy of the list so
    /// no table kept on [blocks] answers.
    MarkdownRowTable scanned(List<MarkdownBlockNode> blocks) => rowTableOf(
      List<MarkdownBlockNode>.of(blocks),
      fallbackOptions: const MarkdownOptions.github(),
      virtualizeContainerItems: true,
    );

    void expectSameRows(MarkdownRowTable table, MarkdownRowTable expected) {
      expect(table.rowCount, expected.rowCount);
      expect(table.rowsAreBlocks, expected.rowsAreBlocks);
      expect(table.hasSplitBlocks, expected.hasSplitBlocks);
      for (int r = 0; r < expected.rowCount; r++) {
        expect(table.rows[r].blocks, expected.rows[r].blocks, reason: '$r');
        expect(table.rows[r].path, expected.rows[r].path, reason: '$r');
      }
    }

    // Mutation: scan every edited list (drop the `previous` table in
    // `rowTableOf`).
    test('typing in a paragraph of a long document reads the table from the '
        'table before the edit, with the rows a scan gives', () {
      IncrementalParseResult r = parser.parseIncremental(
        '${_blankParas(300)}\n',
      );
      MarkdownRowTable table = _table(r.document.blocks);
      final int before = MarkdownRowTable.debugScanCount;
      for (int i = 0; i < 3; i++) {
        r = typeAfter(r, 'para 150', 'x');
        table = rowTableOf(
          r.document.blocks,
          fallbackOptions: const MarkdownOptions.github(),
          virtualizeContainerItems: true,
          previous: table,
        );
      }
      expect(MarkdownRowTable.debugScanCount, before);
      expect(table.rowsAreBlocks, isTrue);
      expect(table.rowCount, 300);
      expect(table.rows[150].blocks.single, same(r.document.blocks[150]));
      expectSameRows(table, scanned(r.document.blocks));
    });

    // Mutation: read no edited block for a split (drop the `_splitOf` check
    // in `_wholeRowsAfterEdit`), so the long list stays one row.
    test('an edit that makes a paragraph a long list splits its rows as a '
        'scan does', () {
      IncrementalParseResult r = parser.parseIncremental(
        '${_blankParas(40)}\n',
      );
      final MarkdownRowTable whole = _table(r.document.blocks);
      final String source = r.document.source;
      final int start = source.indexOf('para 20');
      final int end = start + 'para 20'.length;
      final String list = _items(20);
      r = parser.parseIncremental(
        '${source.substring(0, start)}$list${source.substring(end)}',
        previousResult: r,
        editStartOffset: start,
        editOldEndOffset: end,
        editNewEndOffset: start + list.length,
      );
      final MarkdownRowTable table = rowTableOf(
        r.document.blocks,
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
        previous: whole,
      );
      expect(r.document.blocks[20], isA<ListNode>());
      expect(table.hasSplitBlocks, isTrue);
      expect(table.rowCount, 39 + 20);
      expectSameRows(table, scanned(r.document.blocks));
    });

    // Mutation: start the pair loop in `_wholeRowsAfterEdit` after the
    // first edited block (`math.max(1, start + 1)`), so the two blocks a
    // removal brings together stay two rows.
    test('removing the block between two blocks one link holds makes them '
        'the one row a scan gives', () {
      final MarkdownDocument linked = _github(
        '<a href="https://example.com/u">\n\n${_blankParas(2)}\n\n</a>\n',
      );
      final MarkdownBlockNode first = linked.blocks[0];
      final MarkdownBlockNode second = linked.blocks[1];
      final MarkdownBlockNode other = _github('other\n').blocks.single;
      final MarkdownRowTable apart = rowTableOf(
        <MarkdownBlockNode>[first, other, second],
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
      );
      expect(apart.rowsAreBlocks, isTrue);
      final MarkdownRowTable together = rowTableOf(
        <MarkdownBlockNode>[first, second],
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
        previous: apart,
      );
      expect(together.rowCount, 1);
      expect(together.rows.single.blocks, <MarkdownBlockNode>[first, second]);
    });

    /// The first two blocks of a document one link holds across them.
    (MarkdownBlockNode, MarkdownBlockNode) linkedPair() {
      final MarkdownDocument linked = _github(
        '<a href="https://example.com/u">\n\n${_blankParas(2)}\n\n</a>\n',
      );
      return (linked.blocks[0], linked.blocks[1]);
    }

    // Mutation: stop the pair loop in `_wholeRowsAfterEdit` before the pair
    // of the last replaced block and the kept block after it
    // (`lastPair = math.min(count - 1, start == end ? end : end - 1)`), so
    // the replaced block and the kept one stay two rows.
    test('replacing a block with one that shares a link with the kept block '
        'after it makes them the one row a scan gives', () {
      final (MarkdownBlockNode first, MarkdownBlockNode second) = linkedPair();
      final MarkdownBlockNode other = _github('other\n').blocks.single;
      final MarkdownRowTable apart = rowTableOf(
        <MarkdownBlockNode>[other, second],
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
      );
      expect(apart.rowsAreBlocks, isTrue);
      final List<MarkdownBlockNode> edited = <MarkdownBlockNode>[first, second];
      final MarkdownRowTable together = rowTableOf(
        edited,
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
        previous: apart,
      );
      expect(together.rowCount, 1);
      expect(together.rows.single.blocks, <MarkdownBlockNode>[first, second]);
      expectSameRows(together, scanned(edited));
    });

    // Mutation: start the pair loop in `_wholeRowsAfterEdit` after the pair
    // of the kept block before the edit and the first replaced block
    // (`math.max(1, start == end ? start : start + 1)`), so the kept block
    // and the replaced one stay two rows.
    test('replacing a block with one that shares a link with the kept block '
        'before it makes them the one row a scan gives', () {
      final (MarkdownBlockNode first, MarkdownBlockNode second) = linkedPair();
      final MarkdownBlockNode other = _github('other\n').blocks.single;
      final MarkdownRowTable apart = rowTableOf(
        <MarkdownBlockNode>[first, other],
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
      );
      expect(apart.rowsAreBlocks, isTrue);
      final List<MarkdownBlockNode> edited = <MarkdownBlockNode>[first, second];
      final MarkdownRowTable together = rowTableOf(
        edited,
        fallbackOptions: const MarkdownOptions.github(),
        virtualizeContainerItems: true,
        previous: apart,
      );
      expect(together.rowCount, 1);
      expect(together.rows.single.blocks, <MarkdownBlockNode>[first, second]);
      expectSameRows(together, scanned(edited));
    });
  });
}
