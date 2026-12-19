import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/container_rows.dart'
    show MarkdownRowDescriptor, MarkdownRowTable, rowTableOf;
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerRowTables;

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
}
