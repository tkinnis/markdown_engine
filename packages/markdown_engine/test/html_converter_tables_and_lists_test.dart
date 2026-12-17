import 'dart:convert';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/list_nesting.dart'
    show countListNestingWalks;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
final MarkdownOptions _engineSet = const MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

HtmlBlockNode _htmlBlock(String source, {MarkdownOptions options = _github}) =>
    _engine.parse(source, options: options).blocks.single as HtmlBlockNode;

/// The resolved blocks of [source]'s one HTML block, whose spans are the
/// document spans under either `resolveHtml` value.
List<MarkdownBlockNode> _trackedBlocks(
  String source, {
  MarkdownOptions options = _github,
}) => _htmlBlock(source, options: options).resolvedBlocks;

void _assertAllInlineLeavesNonZeroSpan(
  List<MarkdownInlineNode> nodes, {
  required SourceSpan enclosing,
}) {
  void walk(List<MarkdownInlineNode> list) {
    for (final MarkdownInlineNode node in list) {
      expect(node.span, isNot(SourceSpan.zero), reason: '$node');
      expect(
        node.span.startOffset,
        greaterThanOrEqualTo(enclosing.startOffset),
        reason: '$node start',
      );
      expect(
        node.span.endOffset,
        lessThanOrEqualTo(enclosing.endOffset),
        reason: '$node end',
      );
      switch (node) {
        case StrongNode():
          walk(node.children);
        case EmphasisNode():
          walk(node.children);
        case StrikethroughNode():
          walk(node.children);
        case HighlightNode():
          walk(node.children);
        case SubscriptNode():
          walk(node.children);
        case SuperscriptNode():
          walk(node.children);
        case LinkNode():
          walk(node.children);
        case KbdInlineNode():
          walk(node.children);
        case AbbrInlineNode():
          walk(node.children);
        case AnchorInlineNode():
          walk(node.children);
        default:
          break;
      }
    }
  }

  walk(nodes);
}

int _listDepth(List<MarkdownBlockNode> blocks) {
  int deepest = 0;
  for (final MarkdownBlockNode b in blocks) {
    final List<MarkdownBlockNode> children = switch (b) {
      ListNode() => b.items,
      ListItemNode() => b.children,
      HtmlBlockNode() => b.resolvedBlocks,
      BlockQuoteNode() => b.children,
      AlignedBlockNode() => b.children,
      DetailsBlockNode() => b.children,
      _ => const <MarkdownBlockNode>[],
    };
    final int below = _listDepth(children);
    final int here = b is ListNode ? below + 1 : below;
    if (here > deepest) {
      deepest = here;
    }
  }
  return deepest;
}

void main() {
  group('HTML table rowspan, colspan, own-row spans, and block cells', () {
    // Mutations:
    // - ignore `rowspan` in `_convertTable` (red: rowspan reads 1 and row 1
    //   cells land in column 0 instead of column 1);
    // - assign a row's span to shifted cells from an earlier row (red: row 1
    //   cell startLine != its own `<tr>` line);
    // - skip `createHtmlTableCellNode` when a cell holds block elements
    //   (red: `cell.blocks` is empty).
    test('rowspan, rowspan=0, colspan overlap, and own-row spans', () {
      const String overlapSource =
          '<table>\n'
          '  <tbody>\n'
          '    <tr><td rowspan="2" colspan="2">A</td><td>B</td></tr>\n'
          '    <tr><td>C</td></tr>\n'
          '  </tbody>\n'
          '</table>\n';
      final TableNode overlapTable =
          _trackedBlocks(overlapSource).single as TableNode;
      expect(overlapTable.rows, hasLength(2));
      expect(overlapTable.rows[0], hasLength(3));
      expect(overlapTable.rows[0][0].toPlainText(), 'A');
      expect(overlapTable.rows[0][0].colspan, 2);
      expect(overlapTable.rows[0][0].rowspan, 2);
      expect(overlapTable.rows[0][0].span.startLine, 3);
      expect(overlapTable.rows[0][1].span, SourceSpan.zero);
      expect(overlapTable.rows[0][2].toPlainText(), 'B');
      expect(overlapTable.rows[0][2].span.startLine, 3);

      // Row 1 cols 0 and 1 are fillers covered by A; C lands at col 2 on line 4.
      expect(overlapTable.rows[1][0].span, SourceSpan.zero);
      expect(overlapTable.rows[1][1].span, SourceSpan.zero);
      expect(overlapTable.rows[1][2].toPlainText(), 'C');
      expect(overlapTable.rows[1][2].span.startLine, 4);
      expect(
        overlapSource.substring(
          overlapTable.rows[1][2].span.startOffset,
          overlapTable.rows[1][2].span.endOffset,
        ),
        '<td>C</td>',
      );

      final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(overlapTable);
      expect(grid.hasRowSpans, isTrue);
      expect(grid.columnCount, 3);
      expect(
        grid.rows[0].map((HtmlTablePlacedCell<TableCellNode> c) => c.col),
        <int>[0, 2],
      );
      expect(
        grid.rows[1].map((HtmlTablePlacedCell<TableCellNode> c) => c.col),
        <int>[2],
      );

      // rowspan="0" spans to end of tbody and does not cross into tfoot.
      const String zeroSpanSource =
          '<table>\n'
          '  <tbody>\n'
          '    <tr><td rowspan="0">Tall</td><td>R1</td></tr>\n'
          '    <tr><td>R2</td></tr>\n'
          '  </tbody>\n'
          '  <tfoot>\n'
          '    <tr><td>Foot1</td><td>Foot2</td></tr>\n'
          '  </tfoot>\n'
          '</table>\n';
      final TableNode zeroTable =
          _trackedBlocks(zeroSpanSource).single as TableNode;
      expect(zeroTable.rows, hasLength(3));
      expect(zeroTable.rows[0][0].rowspan, 2);
      expect(zeroTable.rows[1][0].span, SourceSpan.zero);
      expect(zeroTable.rows[1][1].toPlainText(), 'R2');
      expect(zeroTable.rows[1][1].span.startLine, 4);
      expect(zeroTable.rows[2][0].toPlainText(), 'Foot1');
      expect(zeroTable.rows[2][0].span.startLine, 7);
      expect(zeroTable.rows[2][1].toPlainText(), 'Foot2');

      // maxHtmlTableRows clamps rowspan to kept rows and keeps omittedRowCount.
      final MarkdownOptions twoRows = _github.copyWith(
        budgets: const MarkdownBudgets(maxHtmlTableRows: 2),
      );
      final TableNode truncated =
          _trackedBlocks(zeroSpanSource, options: twoRows).single as TableNode;
      expect(truncated.rows, hasLength(2));
      expect(truncated.omittedRowCount, 1);
      expect(truncated.rows[0][0].rowspan, 2);

      final MarkdownOptions oneRow = _github.copyWith(
        budgets: const MarkdownBudgets(maxHtmlTableRows: 1),
      );
      final TableNode truncatedToOne =
          _trackedBlocks(zeroSpanSource, options: oneRow).single as TableNode;
      expect(truncatedToOne.rows, hasLength(1));
      expect(truncatedToOne.omittedRowCount, 2);
      expect(truncatedToOne.rows[0][0].rowspan, 1);
    });

    test('block cells with AST blocks and inline projection spans', () {
      const String source =
          '<table>\n'
          '  <tr>\n'
          '    <td>lead<p>p1</p><ul><li>item</li></ul>tail</td>\n'
          '    <td><table><tr><td>inner</td></tr></table></td>\n'
          '    <td><pre>code</pre></td>\n'
          '  </tr>\n'
          '</table>\n';
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions(),
      ]) {
        final TableNode table =
            _trackedBlocks(source, options: options).single as TableNode;
        final List<TableCellNode> row = table.rows.single;
        expect(row, hasLength(3));

        // Cell 0: anonymous paragraph, explicit paragraph, list, anonymous paragraph.
        final TableCellNode blockCell = row[0];
        expect(blockCell.blocks, hasLength(4));
        expect(blockCell.blocks[0], isA<ParagraphNode>());
        expect(
          isAnonymousParagraph(blockCell.blocks[0] as ParagraphNode),
          isTrue,
        );
        expect(blockCell.blocks[0].toPlainText(), 'lead');
        expect(blockCell.blocks[1], isA<ParagraphNode>());
        expect(
          isAnonymousParagraph(blockCell.blocks[1] as ParagraphNode),
          isFalse,
        );
        expect(blockCell.blocks[1].toPlainText(), 'p1');
        expect(blockCell.blocks[2], isA<ListNode>());
        expect(blockCell.blocks[2].toPlainText(), 'item');
        expect(blockCell.blocks[3], isA<ParagraphNode>());
        expect(
          isAnonymousParagraph(blockCell.blocks[3] as ParagraphNode),
          isTrue,
        );
        expect(blockCell.blocks[3].toPlainText(), 'tail');
        expect(blockCell.children, isNotEmpty);
        _assertAllInlineLeavesNonZeroSpan(
          blockCell.children,
          enclosing: table.span,
        );

        // Cell 1: nested TableNode in cell.blocks plus flattened inline projection.
        final TableCellNode nestedTableCell = row[1];
        expect(nestedTableCell.blocks, hasLength(1));
        expect(nestedTableCell.blocks.single, isA<TableNode>());
        final TableNode innerTable = nestedTableCell.blocks.single as TableNode;
        expect(innerTable.rows.single.single.toPlainText(), 'inner');
        expect(nestedTableCell.children, isNotEmpty);
        _assertAllInlineLeavesNonZeroSpan(
          nestedTableCell.children,
          enclosing: table.span,
        );

        // Cell 2: CodeBlockNode in cell.blocks and CodeSpanNode in cell.children.
        final TableCellNode preCell = row[2];
        expect(preCell.blocks, hasLength(1));
        expect(preCell.blocks.single, isA<CodeBlockNode>());
        expect((preCell.blocks.single as CodeBlockNode).literal, 'code');
        final CodeSpanNode codeLeaf = preCell.children.single as CodeSpanNode;
        expect(codeLeaf.literal, 'code');
        expect(
          source.substring(codeLeaf.span.startOffset, codeLeaf.span.endOffset),
          '<pre>code</pre>',
        );
      }

      // Extra <thead> row demoted to body bolds inline children and block-cell
      // paragraphs with non-zero spans.
      const String demotedTheadSource =
          '<table><thead>'
          '<tr><th>H1</th></tr>'
          '<tr><th><p>Sub</p><ul><li>Item</li></ul></th></tr>'
          '</thead><tbody><tr><td>B</td></tr></tbody></table>\n';
      final TableNode demotedTable =
          _trackedBlocks(demotedTheadSource).single as TableNode;
      expect(demotedTable.headers, hasLength(1));
      expect(demotedTable.rows, hasLength(2));
      final TableCellNode demotedCell = demotedTable.rows.first.single;
      expect(demotedCell.blocks, hasLength(2));
      final ParagraphNode boldPara = demotedCell.blocks.first as ParagraphNode;
      expect(boldPara.children.single, isA<StrongNode>());
      expect(boldPara.children.single.span, isNot(SourceSpan.zero));
      expect(demotedCell.children.single, isA<StrongNode>());
      expect(demotedCell.children.single.span, isNot(SourceSpan.zero));
    });

    // Each `td` and `th` of a row carries its element's facts from the row
    // walk to the placed cell, and no other child of the row reaches a
    // cell: white space stays in the row, and `input`, `form`, `script`,
    // `style`, `template` and text are dropped or placed before the table.
    // Mutations at the row walk's cell conversion:
    // - `TableAlignment.none` for the element's alignment (red: alignment);
    // - `colspan: 1` or `rowspan: 1` (red: colspan, rowspan, row length);
    // - `isTh: false` (red: `h` loses its strong wrapper);
    // - the row's span for the element's span (red: span);
    // - a row filler test that refuses white space (red: its assertion).
    test('a row walk cell keeps its element facts', () {
      const String cellA = '<td align="right" colspan="2" rowspan="2">a</td>';
      for (final String between in <String>[
        '',
        ' \n\t',
        '<input type="hidden" value="v"><form></form><script>s</script>'
            '<style>p{}</style><template>t</template>x ',
      ]) {
        final String source =
            '<table><tr>$cellA$between<th>h</th> </tr>'
            '<tr><td>c</td></tr></table>\n';
        final int cellAStart = source.indexOf(cellA);
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(),
          _github,
          _engineSet,
        ]) {
          final String reason = '${options.resolveHtml} ${jsonEncode(between)}';
          final TableNode table = _trackedBlocks(
            source,
            options: options,
          ).whereType<TableNode>().single;
          expect(table.headers, isEmpty, reason: reason);
          expect(table.rows, hasLength(2), reason: reason);
          final List<TableCellNode> first = table.rows.first;
          expect(
            first,
            hasLength(3),
            reason: 'a, the slot its colspan covers, h: $reason',
          );
          final TableCellNode a = first.first;
          expect(a.toPlainText(), 'a', reason: reason);
          expect(a.alignment, TableAlignment.right, reason: reason);
          expect(a.colspan, 2, reason: reason);
          expect(a.rowspan, 2, reason: reason);
          expect(a.span.startOffset, cellAStart, reason: reason);
          expect(a.span.endOffset, cellAStart + cellA.length, reason: reason);
          final TableCellNode h = first.last;
          expect(h.toPlainText(), 'h', reason: reason);
          expect(h.children.single, isA<StrongNode>(), reason: reason);
          expect(table.rows.last.last.toPlainText(), 'c', reason: reason);
        }
      }
    });
  });

  group('HTML table captions on TableNode.captions', () {
    // Mutation: keep only the first `<caption>` or drop rowless captioned
    // tables in `_convertTable`.
    test('captions on TableNode.captions under engine and default', () {
      const String multiCaption =
          '<table><caption>First</caption><caption><b>Second</b></caption>'
          '<tr><td>1</td></tr></table>\n';
      const String rowlessCaption = '<table><caption>Only</caption></table>\n';

      for (final MarkdownOptions options in <MarkdownOptions>[
        _engineSet,
        const MarkdownOptions(),
      ]) {
        final TableNode table =
            _trackedBlocks(multiCaption, options: options).single as TableNode;
        expect(table.captions, hasLength(2));
        expect(table.captions[0].single.toPlainText(), 'First');
        expect(table.captions[1].single.toPlainText(), 'Second');
        final ParagraphNode secondPara =
            table.captions[1].single as ParagraphNode;
        expect(secondPara.children.single, isA<StrongNode>());

        final List<MarkdownBlockNode> rowlessBlocks = _trackedBlocks(
          rowlessCaption,
          options: options,
        );
        final TableNode rowless = rowlessBlocks.single as TableNode;
        expect(rowless.headers, isEmpty);
        expect(rowless.rows, isEmpty);
        expect(rowless.alignments, isEmpty);
        expect(rowless.captions, hasLength(1));
        expect(rowless.captions.single.single.toPlainText(), 'Only');
      }

      // Under github tag set, sanitizer unwraps <caption> and pass 2 fosters
      // its content before the TableNode.
      final List<MarkdownBlockNode> ghBlocks = _trackedBlocks(
        multiCaption,
        options: _github,
      );
      expect(ghBlocks, hasLength(2));
      expect(ghBlocks[0], isA<ParagraphNode>());
      expect(ghBlocks[0].toPlainText(), 'FirstSecond');
      expect(ghBlocks[1], isA<TableNode>());
      expect((ghBlocks[1] as TableNode).captions, isEmpty);
    });
  });

  group('HTML depth admission owned solely by tree construction', () {
    // Mutation: restore `if (depth >= budgets.maxHtmlBlockDepth) return null;`
    // in `_appendBlockElement` (red: inner TableNode, CodeBlockNode, and deep
    // text vanish or fall back to fallbackPlainText).
    test('depth shapes stay structured without fallback plain text', () {
      int quoteDepth(MarkdownBlockNode node) {
        int count = 0;
        MarkdownBlockNode cur = node;
        while (cur is BlockQuoteNode) {
          count++;
          cur = cur.children.single;
        }
        expect(cur, isA<ParagraphNode>());
        expect(cur.toPlainText(), 'deep');
        return count;
      }

      final String quotes32 =
          '${'<blockquote>' * 32}deep${'</blockquote>' * 32}\n';
      final HtmlBlockNode q32Html = _htmlBlock(quotes32);
      expect(quoteDepth(q32Html.resolvedBlocks.single), 32);
      expect(resolveHtmlBlockFragment(q32Html).fallbackPlainText, isEmpty);

      final String quotes40 =
          '${'<blockquote>' * 40}deep${'</blockquote>' * 40}\n';
      final HtmlBlockNode q40Html = _htmlBlock(quotes40);
      expect(quoteDepth(q40Html.resolvedBlocks.single), 32);
      expect(resolveHtmlBlockFragment(q40Html).fallbackPlainText, isEmpty);

      MarkdownBlockNode unwrapDivs(MarkdownBlockNode block) {
        MarkdownBlockNode cur = block;
        while (cur is AlignedBlockNode && cur.children.length == 1) {
          cur = cur.children.single;
        }
        return cur;
      }

      final String tableIn28Divs =
          '${'<div>' * 28}<table><tr><td>cell</td></tr></table>'
          '${'</div>' * 28}\n';
      final HtmlBlockNode tableHtml = _htmlBlock(tableIn28Divs);
      final MarkdownBlockNode innerTable = unwrapDivs(
        tableHtml.resolvedBlocks.single,
      );
      expect(innerTable, isA<TableNode>());
      expect(innerTable.toPlainText(), 'cell');
      expect(resolveHtmlBlockFragment(tableHtml).fallbackPlainText, isEmpty);

      final String preIn32Divs =
          '${'<div>' * 32}<pre>verbatim\nline</pre>${'</div>' * 32}\n';
      final HtmlBlockNode preHtml = _htmlBlock(preIn32Divs);
      final MarkdownBlockNode innerPre = unwrapDivs(
        preHtml.resolvedBlocks.single,
      );
      expect(innerPre, isA<CodeBlockNode>());
      expect((innerPre as CodeBlockNode).literal, 'verbatim\nline');
      expect(resolveHtmlBlockFragment(preHtml).fallbackPlainText, isEmpty);

      // With maxHtmlBlockDepth: 12, 15 nested quotes keep 12 BlockQuoteNodes
      // with deep text flowing into the 12th container.
      final MarkdownOptions depth12 = _github.copyWith(
        budgets: const MarkdownBudgets(maxHtmlBlockDepth: 12),
      );
      final String quotes15 =
          '${'<blockquote>' * 15}deep${'</blockquote>' * 15}\n';
      final HtmlBlockNode q15Html = _htmlBlock(quotes15, options: depth12);
      expect(quoteDepth(q15Html.resolvedBlocks.single), 12);
      expect(resolveHtmlBlockFragment(q15Html).fallbackPlainText, isEmpty);
    });
  });

  group('Past-limit skipped tag markers in flow and phrasing conversion', () {
    // Mutation: ignore `_HtmlSkippedTag` in `_convertBlockChildren` (red:
    // adjacent words fuse into `'alphabeta'` and `'onetwo'`).
    test('block markers split paragraphs while phrasing markers join', () {
      final MarkdownOptions depth12 = _github.copyWith(
        budgets: const MarkdownBudgets(maxHtmlBlockDepth: 12),
      );
      String wrap12(String inner) => '${'<div>' * 12}$inner${'</div>' * 12}\n';

      List<MarkdownBlockNode> unwrapDivChain(List<MarkdownBlockNode> blocks) {
        List<MarkdownBlockNode> cur = blocks;
        while (cur.length == 1 && cur.single is AlignedBlockNode) {
          cur = (cur.single as AlignedBlockNode).children;
        }
        return cur;
      }

      List<String> paragraphTexts(String source) {
        final List<MarkdownBlockNode> blocks = unwrapDivChain(
          _trackedBlocks(source, options: depth12),
        );
        expect(
          blocks.every((MarkdownBlockNode b) => b is ParagraphNode),
          isTrue,
        );
        return blocks.map((MarkdownBlockNode b) => b.toPlainText()).toList();
      }

      expect(
        paragraphTexts(wrap12('<div>alpha</div><div>beta</div>')),
        <String>['alpha', 'beta'],
      );
      expect(
        paragraphTexts(wrap12('<ul><li>one</li><li>two</li></ul>')),
        <String>['one', 'two'],
      );
      expect(paragraphTexts(wrap12('<dl><dt>t</dt><dd>d</dd></dl>')), <String>[
        't',
        'd',
      ]);
      expect(
        paragraphTexts(wrap12('<details><summary>s</summary>body</details>')),
        <String>['s', 'body'],
      );
      expect(
        paragraphTexts(
          wrap12('<table><tr><td>a</td><td><p>p</p>b</td></tr></table>'),
        ),
        <String>['a', 'p', 'b'],
      );

      // Inside a leaf block (heading), a skipped block tag inserts a word
      // boundary space so adjacent words do not fuse.
      final String headingPastDepth =
          '${'<div>' * 11}<h1><div>alpha</div><div>beta</div></h1>'
          '${'</div>' * 11}\n';
      final List<MarkdownBlockNode> headingBlocks = unwrapDivChain(
        _trackedBlocks(headingPastDepth, options: depth12),
      );
      expect(headingBlocks, hasLength(1));
      expect(headingBlocks.single, isA<HeadingNode>());
      expect(headingBlocks.single.toPlainText(), 'alpha beta');

      // Phrasing elements past maxHtmlInlineDepth (64) do not split paragraphs
      // or insert separator spaces.
      final String deepBold = '<div>${'<b>' * 70}x${'</b>' * 70}y</div>\n';
      final List<MarkdownBlockNode> boldBlocks = unwrapDivChain(
        _trackedBlocks(deepBold, options: _github),
      );
      expect(boldBlocks, hasLength(1));
      expect(boldBlocks.single, isA<ParagraphNode>());
      expect(boldBlocks.single.toPlainText(), 'xy');
    });
  });

  group('Bare container content and standalone list items', () {
    // Mutations:
    // - drop non-`<li>` children in `_appendList` (red: `'para'` and `'s'`
    //   disappear);
    // - drop non-`dt`/`dd` children or pass `fromHtml: false` in
    //   `_appendDefinitionList` (red: `'lead'`, `'tail'`, `'text'`, or
    //   `rawDefinitionListFromHtml` fails).
    test('bare content in ul/ol, dl, details, and standalone li', () {
      // Bare content before and after <li> in <ul>.
      final List<MarkdownBlockNode> listBlocks = _trackedBlocks(
        '<ul><p>para</p><li>a</li><span>s</span></ul>\n',
      );
      expect(listBlocks, hasLength(2));
      expect(listBlocks[0], isA<ParagraphNode>());
      expect(isAnonymousParagraph(listBlocks[0] as ParagraphNode), isFalse);
      expect(listBlocks[0].toPlainText(), 'para');
      final ListNode ul = listBlocks[1] as ListNode;
      expect(ul.items, hasLength(1));
      expect(ul.items.single.children, hasLength(2));
      expect(
        isAnonymousParagraph(ul.items.single.children[0] as ParagraphNode),
        isTrue,
      );
      expect(ul.items.single.children[0].toPlainText(), 'a');
      expect(
        isAnonymousParagraph(ul.items.single.children[1] as ParagraphNode),
        isTrue,
      );
      expect(ul.items.single.children[1].toPlainText(), 's');

      // Inline wrapper around <li> distributes over the item's content.
      const String wrappedSource =
          '<ul><li><b>x</b></li><b><li>y</li></b></ul>\n';
      final ListNode wrappedList =
          _trackedBlocks(wrappedSource).single as ListNode;
      expect(wrappedList.items, hasLength(2));
      expect(wrappedList.items[0].toPlainText(), 'x');
      expect(wrappedList.items[1].toPlainText(), 'y');
      final ParagraphNode secondItemPara =
          wrappedList.items[1].children.single as ParagraphNode;
      expect(secondItemPara.children.single, isA<StrongNode>());

      // List containing only bare content emits its blocks without dropping.
      final List<MarkdownBlockNode> bareOnlyList = _trackedBlocks(
        '<ul><p>only</p></ul>\n',
      );
      expect(bareOnlyList, hasLength(1));
      expect(bareOnlyList.single.toPlainText(), 'only');

      // Standalone <li> at root becomes a 1-item unordered ListNode.
      final ListNode standaloneLi =
          _trackedBlocks('<li>next</li>\n').single as ListNode;
      expect(standaloneLi.ordered, isFalse);
      expect(standaloneLi.items, hasLength(1));
      expect(standaloneLi.items.single.toPlainText(), 'next');

      // <dl> sets fromHtml: true, keeps leading bare content before the list,
      // attaches trailing bare content, and preserves non-dt/dd-only <dl>.
      final List<MarkdownBlockNode> dlBlocks = _trackedBlocks(
        '<dl>lead<dt>Term</dt><dd>Def</dd>tail</dl>\n',
      );
      expect(dlBlocks, hasLength(2));
      expect(dlBlocks[0], isA<ParagraphNode>());
      expect(isAnonymousParagraph(dlBlocks[0] as ParagraphNode), isTrue);
      expect(dlBlocks[0].toPlainText(), 'lead');
      final DefinitionListNode dl = dlBlocks[1] as DefinitionListNode;
      expect(rawDefinitionListFromHtml(dl), isTrue);
      expect(dl.groups, hasLength(1));
      expect(dl.groups.single.span, isNot(SourceSpan.zero));
      expect(
        dl.groups.single.term
            .map((MarkdownInlineNode n) => n.toPlainText())
            .join(),
        'Term',
      );
      expect(dl.groups.single.definitions, hasLength(1));
      expect(dl.groups.single.definitions.single, hasLength(2));
      expect(dl.groups.single.definitions.single[0].toPlainText(), 'Def');
      expect(dl.groups.single.definitions.single[1].toPlainText(), 'tail');

      const String dlBareSource = '<dl><dt>t</dt>bare</dl>\n';
      final DefinitionListNode dlBareAfterDt =
          _trackedBlocks(dlBareSource).single as DefinitionListNode;
      expect(rawDefinitionListFromHtml(dlBareAfterDt), isTrue);
      expect(dlBareAfterDt.groups.single.definitions, hasLength(1));
      expect(
        dlBareAfterDt.groups.single.definitions.single.single.toPlainText(),
        'bare',
      );

      final List<MarkdownBlockNode> dlBareOnly = _trackedBlocks(
        '<dl>text<p>x</p></dl>\n',
      );
      expect(dlBareOnly, hasLength(2));
      expect(dlBareOnly[0].toPlainText(), 'text');
      expect(dlBareOnly[1].toPlainText(), 'x');

      // <details> keeps bare text before and after <summary> as separate blocks.
      const String detailsSource =
          '<details>before<summary>Sum</summary>after</details>\n';
      final DetailsBlockNode details =
          _trackedBlocks(detailsSource).single as DetailsBlockNode;
      expect(details.summary, 'Sum');
      expect(details.children, hasLength(2));
      expect(details.children[0].toPlainText(), 'before');
      expect(details.children[1].toPlainText(), 'after');
    });
  });

  group('HTML per-item tightness and single-pass GitHub list nesting', () {
    // Mutations:
    // - leave `item.tight` always `null` in `_appendList` (red:
    //   `list.isItemTight(0)` becomes `false`);
    // - omit `inheritedListAncestry` in `parseHtmlBlockFragment` (red: a
    //   3-level HTML list inside 9 Markdown lists stays at depth 12).
    test('per-item tightness on mixed and uniform HTML lists', () {
      const String mixedSource =
          '<ul><li>tight</li><li><p>loose</p></li></ul>\n';
      final ListNode mixed = _trackedBlocks(mixedSource).single as ListNode;
      expect(mixed.tight, isFalse);
      expect(mixed.items[0].tight, isTrue);
      expect(mixed.isItemTight(0), isTrue);
      expect(mixed.items[1].tight, isNull);
      expect(mixed.isItemTight(1), isFalse);

      const String mixedThreeSource =
          '<ul><li><p>a</p></li><li>b</li><li>c</li></ul>\n';
      final ListNode mixedThree =
          _trackedBlocks(mixedThreeSource).single as ListNode;
      expect(mixedThree.tight, isFalse);
      expect(mixedThree.items[0].tight, isNull);
      expect(mixedThree.isItemTight(0), isFalse);
      expect(mixedThree.items[1].tight, isTrue);
      expect(mixedThree.isItemTight(1), isTrue);
      expect(mixedThree.items[2].tight, isTrue);
      expect(mixedThree.isItemTight(2), isTrue);

      final ListNode uniformTight =
          _trackedBlocks('<ul><li>a</li><li>b</li></ul>\n').single as ListNode;
      expect(uniformTight.tight, isTrue);
      expect(uniformTight.items[0].tight, isNull);
      expect(uniformTight.items[1].tight, isNull);
      expect(uniformTight.isItemTight(0), isTrue);
      expect(uniformTight.isItemTight(1), isTrue);
    });

    test('hoists over-deep HTML lists once preserving item tightness', () {
      // 11-level HTML list where level 10 is tight and level 11 has a loose
      // <p> item and a tight item.
      String deepHtml = '<ul><li><p>L11loose</p></li><li>L11tight</li></ul>';
      for (int i = 10; i >= 1; i--) {
        deepHtml = '<ul><li>L$i$deepHtml</li></ul>';
      }
      final (MarkdownDocument deepDoc, int htmlWalks) = countListNestingWalks(
        () => _engine.parse('$deepHtml\n', options: _github),
      );
      expect(htmlWalks, 0);
      expect(_listDepth(deepDoc.blocks), 10);

      // Walk to level-10 list.
      final HtmlBlockNode deepBlock = deepDoc.blocks.single as HtmlBlockNode;
      ListNode current = deepBlock.resolvedBlocks.single as ListNode;
      for (int i = 1; i < 10; i++) {
        current = current.items.single.children.last as ListNode;
      }
      expect(current.tight, isFalse);
      expect(
        current.items.map((ListItemNode it) => it.children.first.toPlainText()),
        <String>['L10', 'L11loose', 'L11tight'],
      );
      expect(current.isItemTight(0), isTrue);
      expect(current.items[0].tight, isTrue);
      expect(current.items[1].tight, isNull);
      expect(current.items[2].tight, isTrue);
      expect(current.isItemTight(1), isFalse);
      expect(current.isItemTight(2), isTrue);

      // 9-level Markdown bullet list containing a 3-level HTML <ul>.
      final StringBuffer mdAndHtml = StringBuffer();
      for (int i = 1; i <= 9; i++) {
        mdAndHtml.writeln('${'  ' * (i - 1)}- M$i');
      }
      mdAndHtml.writeln(
        '${'  ' * 9}<ul><li>H1<ul><li>H2<ul><li>H3</li></ul></li></ul>'
        '</li></ul>',
      );
      final (MarkdownDocument combDoc, int combWalks) = countListNestingWalks(
        () => _engine.parse(mdAndHtml.toString(), options: _github),
      );
      expect(combWalks, 0);
      expect(_listDepth(combDoc.blocks), 10);
    });
  });
}
