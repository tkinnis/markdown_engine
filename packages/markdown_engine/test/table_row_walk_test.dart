// The active-cell row walker has a loop for a walk without a column limit and
// one for a walk with it, and both skip the covered empty filler slots after a
// spanning cell. A shifted table is a copy of its source with a new span and
// child deltas.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:test/test.dart';

const TableCellNode _filler = TableCellNode();

TableCellNode _cell(String text, {int colspan = 1}) => TableCellNode(
  children: <MarkdownInlineNode>[TextNode(text)],
  colspan: colspan,
);

String _label(TableCellNode cell) =>
    cell.children.isEmpty ? '_' : cell.toPlainText();

/// Every visit of a walk over [row], as `label@col+span`.
List<String> _walk(List<TableCellNode> row, {int? maxColumns}) {
  final List<String> visits = <String>[];
  forEachActiveTableCell(row, (TableCellNode cell, int col, int span) {
    visits.add('${_label(cell)}@$col+$span');
  }, maxColumns: maxColumns);
  return visits;
}

void main() {
  final Map<String, List<TableCellNode>> rows = <String, List<TableCellNode>>{
    'rectangular': <TableCellNode>[
      _cell('A', colspan: 2),
      _filler,
      _cell('B'),
      _cell('C', colspan: 3),
      _filler,
      _filler,
    ],
    'unpadded': <TableCellNode>[_cell('A', colspan: 2), _cell('B'), _cell('C')],
    'filler past the span': <TableCellNode>[
      _cell('A', colspan: 2),
      _filler,
      _filler,
    ],
    'span at the end, fewer fillers than it covers': <TableCellNode>[
      _cell('A'),
      _cell('B', colspan: 4),
      _filler,
    ],
    'single-column cells only': <TableCellNode>[_filler, _cell('A'), _filler],
  };

  const Map<String, List<String>> expected = <String, List<String>>{
    'rectangular': <String>['A@0+2', 'B@2+1', 'C@3+3'],
    'unpadded': <String>['A@0+2', 'B@2+1', 'C@3+1'],
    'filler past the span': <String>['A@0+2', '_@2+1'],
    'span at the end, fewer fillers than it covers': <String>['A@0+1', 'B@1+4'],
    'single-column cells only': <String>['_@0+1', 'A@1+1', '_@2+1'],
  };

  const Map<String, int> columnCounts = <String, int>{
    'rectangular': 6,
    'unpadded': 4,
    'filler past the span': 3,
    'span at the end, fewer fillers than it covers': 5,
    'single-column cells only': 3,
  };

  group('forEachActiveTableCell', () {
    // Mutation: in the walk without a column limit, drop the filler scan
    // after a spanning cell, or report span 1 for every cell -> the
    // rectangular row visits its fillers and the spans read 1.
    test('without a column limit skips the fillers a spanning cell covers '
        'and nothing else', () {
      for (final MapEntry<String, List<TableCellNode>> row in rows.entries) {
        expect(_walk(row.value), expected[row.key], reason: row.key);
      }
    });

    // Mutation: in the walk with a column limit, drop the filler scan or the
    // clamp -> fillers are visited or a span reaches past the limit.
    test('with a column limit wide enough visits what the walk without one '
        'visits', () {
      for (final MapEntry<String, List<TableCellNode>> row in rows.entries) {
        expect(
          _walk(row.value, maxColumns: 1 << 20),
          expected[row.key],
          reason: row.key,
        );
        expect(
          _walk(row.value, maxColumns: columnCounts[row.key]),
          expected[row.key],
          reason: row.key,
        );
      }
    });

    test('with a column limit stops at the limit and clamps the last span', () {
      final List<TableCellNode> row = rows['rectangular']!;
      expect(_walk(row, maxColumns: 1), <String>['A@0+1']);
      expect(_walk(row, maxColumns: 2), <String>['A@0+2']);
      expect(_walk(row, maxColumns: 4), <String>['A@0+2', 'B@2+1', 'C@3+1']);
      expect(_walk(row, maxColumns: 5), <String>['A@0+2', 'B@2+1', 'C@3+2']);
      expect(_walk(row, maxColumns: 0), isEmpty);
      expect(_walk(const <TableCellNode>[]), isEmpty);
      expect(_walk(const <TableCellNode>[], maxColumns: 3), isEmpty);
    });

    test('tableRowColumnCount counts the columns the walk covers', () {
      for (final MapEntry<String, List<TableCellNode>> row in rows.entries) {
        expect(
          tableRowColumnCount(row.value),
          columnCounts[row.key],
          reason: row.key,
        );
      }
    });
  });

  group('TableNode.shiftSpan', () {
    // Mutation: leave the omitted row count, the alignments, a row list or
    // the content identity out of the shifted copy -> the copy differs from
    // its source in that field.
    test('copies every field of its source and shifts the span and '
        'children', () {
      const MarkdownEngine engine = MarkdownEngine();
      final MarkdownDocument doc = engine.parse(
        'Lead\n\n'
        '<table><tr><th align="right">H</th><th>I</th></tr>'
        '<tr><td colspan="2">R1</td></tr><tr><td>R2</td><td>X</td></tr>'
        '<tr><td>R3</td><td>Y</td></tr></table>\n',
        options: const MarkdownOptions(
          resolveHtml: true,
          budgets: MarkdownBudgets(maxHtmlTableRows: 2),
        ),
      );
      final TableNode source =
          (doc.blocks[1] as HtmlBlockNode).resolvedBlocks.single as TableNode;
      expect(source.omittedRowCount, 2);

      final TableNode pipe =
          engine.parse('Lead\n\n| a | b |\n|:-|-:|\n| 1 | 2 |\n').blocks[1]
              as TableNode;

      for (final TableNode table in <TableNode>[source, pipe]) {
        expect(identical(table.shiftSpan(0, 0), table), isTrue);
        final TableNode shifted = table.shiftSpan(7, 2);
        expect(shifted.blockId, table.blockId);
        expect(
          identical(shifted.contentIdentity, table.contentIdentity),
          isTrue,
        );
        expect(shifted.omittedRowCount, table.omittedRowCount);
        expect(shifted.alignments, table.alignments);
        expect(shifted.contentHash, table.contentHash);
        expect(shifted.span.startOffset, table.span.startOffset + 7);
        expect(shifted.span.endOffset, table.span.endOffset + 7);
        expect(shifted.span.startLine, table.span.startLine + 2);
        expect(shifted.span.endLine, table.span.endLine + 2);
        expect(shifted.headers, <TableCellNode>[
          for (final TableCellNode c in table.headers) c.shiftSpan(7, 2),
        ]);
        expect(shifted.rows, <List<TableCellNode>>[
          for (final List<TableCellNode> r in table.rows)
            <TableCellNode>[for (final TableCellNode c in r) c.shiftSpan(7, 2)],
        ]);

        final TableNode back = shifted.shiftSpan(-7, -2);
        expect(back, table);
        expect(back.hashCode, table.hashCode);
        expect(back.headers, table.headers);
        expect(back.rows, table.rows);
        expect(identical(back.contentIdentity, table.contentIdentity), isTrue);
        expect(back.omittedRowCount, table.omittedRowCount);
      }
    });
  });
}
