import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/ast_walkers.dart';
import 'package:markdown_engine/src/block_direction.dart' show HtmlDirection;
import 'package:markdown_engine/src/block_parser.dart'
    show Phase1Result, RawFootnoteDef, parseBlocks;
import 'package:markdown_engine/src/document.dart'
    show
        createFrozenDocument,
        documentMarkdownLayer,
        documentRunIndex,
        rawDocumentBlocks;
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlElement, ResolvedHtmlFragment;
import 'package:markdown_engine/src/inline_parser.dart'
    show FallbackIdCarryOver, Phase2Result, parseInlines;
import 'package:markdown_engine/src/reconcile.dart'
    show maxIdGenerationInBlock, reconcileBlockIds, reconcileFallbackWindow;
import 'package:test/test.dart';

SourceSpan _lineSpan(int startLine, int endLine, [int offsetBase = 0]) =>
    SourceSpan(
      startOffset: offsetBase + (startLine - 1) * 20,
      endOffset: offsetBase + endLine * 20,
      startLine: startLine,
      endLine: endLine,
    );

ParagraphNode _para(
  String id,
  String text, {
  int startLine = 1,
  int endLine = 1,
}) => createFrozenParagraphNode(
  blockId: id,
  children: freezeFreshList(<MarkdownInlineNode>[
    TextNode(text, span: _lineSpan(startLine, endLine)),
  ]),
  span: _lineSpan(startLine, endLine),
);

HeadingNode _heading(
  String id,
  String text, {
  int level = 2,
  int startLine = 1,
  String? slug,
}) => createFrozenHeadingNode(
  blockId: id,
  level: level,
  text: text,
  slug: slug,
  explicitId: null,
  children: freezeFreshList(<MarkdownInlineNode>[
    TextNode(text, span: _lineSpan(startLine, startLine)),
  ]),
  isSetext: false,
  span: _lineSpan(startLine, startLine),
);

TableCellNode _textCell(
  String text, {
  int colspan = 1,
  int rowspan = 1,
  bool isHtmlHeaderCell = false,
  TableAlignment alignment = TableAlignment.none,
  SourceSpan span = SourceSpan.zero,
}) => createFrozenTableCellNode(
  children: freezeFreshList(<MarkdownInlineNode>[TextNode(text, span: span)]),
  alignment: alignment,
  span: span,
  colspan: colspan,
  rowspan: rowspan,
  isHtmlHeaderCell: isHtmlHeaderCell,
);

void main() {
  group('packed AST model and value semantics', () {
    // Mutations: omit `rowspan` or `blocks` from `_tableRowContentHash` or
    // `TableCellNode.==` (cells with different rowspan or block children
    // collide); omit `captions` from `TableNode.==` / `_computeContentHash`
    // (tables with different captions collide).
    test(
      'TableCellNode rowspan, block cells, and TableNode.captions hash, compare, shift, and rebind',
      () {
        const TableCellNode defaultCell = TableCellNode();
        expect(defaultCell.rowspan, 1);
        expect(defaultCell.blocks, isEmpty);

        const TableCellNode constSpanCell = TableCellNode(
          children: <MarkdownInlineNode>[TextNode('A')],
          colspan: 2,
          rowspan: 3,
        );
        expect(constSpanCell.colspan, 2);
        expect(constSpanCell.rowspan, 3);
        expect(constSpanCell.blocks, isEmpty);

        final ParagraphNode cellP1 = _para(
          'cp1',
          'Alpha',
          startLine: 2,
          endLine: 2,
        );
        final ParagraphNode cellP2 = _para(
          'cp2',
          'Beta',
          startLine: 3,
          endLine: 3,
        );
        final TableCellNode blockCell = createHtmlTableCellNode(
          direction: HtmlDirection.none,
          children: emptyFrozenInlineList,
          blocks: freezeFreshList(<MarkdownBlockNode>[cellP1, cellP2]),
          alignment: TableAlignment.left,
          span: _lineSpan(2, 3),
          colspan: 2,
          rowspan: 2,
          isHtmlHeaderCell: true,
        );
        final TableCellNode blockCellOtherBlocks = createHtmlTableCellNode(
          direction: HtmlDirection.none,
          children: emptyFrozenInlineList,
          blocks: freezeFreshList(<MarkdownBlockNode>[cellP1]),
          alignment: TableAlignment.left,
          span: _lineSpan(2, 3),
          colspan: 2,
          rowspan: 2,
          isHtmlHeaderCell: true,
        );
        final TableCellNode blockCellOtherRowspan = createHtmlTableCellNode(
          direction: HtmlDirection.none,
          children: emptyFrozenInlineList,
          blocks: freezeFreshList(<MarkdownBlockNode>[cellP1, cellP2]),
          alignment: TableAlignment.left,
          span: _lineSpan(2, 3),
          colspan: 2,
          rowspan: 3,
          isHtmlHeaderCell: true,
        );

        expect(blockCell.rowspan, 2);
        expect(blockCell.colspan, 2);
        expect(rawTableCellIsHtmlHeader(blockCell), isTrue);
        expect(blockCell.blocks, hasLength(2));
        expect(blockCell.toPlainText(), 'Alpha\n\nBeta');
        expect(blockCell, isNot(equals(blockCellOtherBlocks)));
        expect(blockCell, isNot(equals(blockCellOtherRowspan)));

        final TableCellNode shiftedCell = blockCell.shiftSpan(40, 2);
        expect(shiftedCell.rowspan, 2);
        expect(shiftedCell.colspan, 2);
        expect(rawTableCellIsHtmlHeader(shiftedCell), isTrue);
        expect(shiftedCell.span, _lineSpan(4, 5));
        expect(shiftedCell.blocks[0].span, _lineSpan(4, 4));
        expect(shiftedCell.blocks[1].span, _lineSpan(5, 5));

        final TableCellNode reboundCell = rebindFrozenTableCell(
          blockCell,
          rowspan: 4,
        );
        expect(reboundCell.rowspan, 4);
        expect(reboundCell.blocks, equals(blockCell.blocks));
        expect(rawTableCellIsHtmlHeader(reboundCell), isTrue);

        final ParagraphNode captionPara = _para(
          'cap1',
          'Quarterly totals',
          startLine: 1,
          endLine: 1,
        );
        final Int32List rowScopes = Int32List.fromList(<int>[0, 1, 2]);
        final TableNode htmlTable = createHtmlTableNode(
          blockId: 't1',
          alignments: freezeFreshList(<TableAlignment>[
            TableAlignment.left,
            TableAlignment.none,
          ]),
          headers: freezeFreshList(<TableCellNode>[
            blockCell,
            const TableCellNode(),
          ]),
          rows: freezeFreshList(<List<TableCellNode>>[
            freezeFreshList(<TableCellNode>[
              _textCell('Row 1', span: _lineSpan(4, 4)),
              _textCell('Val', span: _lineSpan(4, 4)),
            ]),
          ]),
          captions: freezeFreshList(<List<MarkdownBlockNode>>[
            freezeFreshList(<MarkdownBlockNode>[captionPara]),
          ]),
          span: _lineSpan(1, 5),
          rowScopes: rowScopes,
          hasRowSpans: true,
          holdsBlocks: true,
        );

        final TableNode noCaptionTable = createHtmlTableNode(
          blockId: 't1',
          alignments: htmlTable.alignments,
          headers: htmlTable.headers,
          rows: htmlTable.rows,
          span: _lineSpan(1, 5),
          rowScopes: rowScopes,
          hasRowSpans: true,
          holdsBlocks: true,
        );
        final TableNode diffRowspanTable = createHtmlTableNode(
          blockId: 't1',
          alignments: htmlTable.alignments,
          headers: freezeFreshList(<TableCellNode>[
            blockCellOtherRowspan,
            const TableCellNode(),
          ]),
          rows: htmlTable.rows,
          captions: htmlTable.captions,
          span: _lineSpan(1, 5),
          rowScopes: rowScopes,
          hasRowSpans: true,
          holdsBlocks: true,
        );
        final TableNode diffBlockCellTable = createHtmlTableNode(
          blockId: 't1',
          alignments: htmlTable.alignments,
          headers: freezeFreshList(<TableCellNode>[
            blockCellOtherBlocks,
            const TableCellNode(),
          ]),
          rows: htmlTable.rows,
          captions: htmlTable.captions,
          span: _lineSpan(1, 5),
          rowScopes: rowScopes,
          hasRowSpans: true,
          holdsBlocks: true,
        );

        expect(htmlTable.captions, hasLength(1));
        expect(htmlTable.captions.single.single, equals(captionPara));
        expect(htmlTable.toPlainText(), startsWith('Quarterly totals\n'));
        expect(htmlTable, isNot(equals(noCaptionTable)));
        expect(
          htmlTable.contentHash,
          isNot(equals(noCaptionTable.contentHash)),
        );
        expect(htmlTable, isNot(equals(diffRowspanTable)));
        expect(
          htmlTable.contentHash,
          isNot(equals(diffRowspanTable.contentHash)),
        );
        expect(htmlTable, isNot(equals(diffBlockCellTable)));
        expect(
          htmlTable.contentHash,
          isNot(equals(diffBlockCellTable.contentHash)),
        );

        final TableNode shiftedTable = htmlTable.shiftSpan(60, 3);
        expect(shiftedTable.captions.single.single.span, _lineSpan(4, 4));
        expect(shiftedTable.headers.first.blocks.first.span, _lineSpan(5, 5));
        expect(rawTableRowScopes(shiftedTable), equals(rowScopes));

        final TableNode reboundTable = rebindFrozenTable(
          htmlTable,
          blockId: 't2',
        );
        expect(reboundTable.blockId, 't2');
        expect(reboundTable.captions, equals(htmlTable.captions));
        expect(rawTableRowScopes(reboundTable), equals(rowScopes));
      },
    );

    // Mutation: omit paragraph kind bits from `ParagraphNode.==`, `hashCode`,
    // `_computeContentHash`, or `shiftSpan` (anonymous or empty paragraph
    // compares equal to a plain paragraph or loses its kind on shift/rebind).
    test(
      'ParagraphNode distinguishes plain, anonymous, and empty kinds across equality, hash, shift, and rebind',
      () {
        final List<MarkdownInlineNode> inlines = freezeFreshList(
          <MarkdownInlineNode>[TextNode('hi', span: _lineSpan(1, 1))],
        );
        final ParagraphNode plain = createFrozenParagraphNode(
          blockId: 'p1',
          children: inlines,
          span: _lineSpan(1, 1),
        );
        final ParagraphNode anonymous = createAnonymousParagraphNode(
          blockId: 'p1',
          children: inlines,
          span: _lineSpan(1, 1),
        );
        final ParagraphNode emptyPlain = createFrozenParagraphNode(
          blockId: 'p1',
          children: emptyFrozenInlineList,
          span: _lineSpan(1, 1),
        );
        final ParagraphNode emptyHtml = createEmptyParagraphNode(
          blockId: 'p1',
          span: _lineSpan(1, 1),
        );

        expect(isAnonymousParagraph(plain), isFalse);
        expect(isEmptyParagraphNode(plain), isFalse);
        expect(isAnonymousParagraph(anonymous), isTrue);
        expect(isEmptyParagraphNode(anonymous), isFalse);
        expect(isAnonymousParagraph(emptyHtml), isFalse);
        expect(isEmptyParagraphNode(emptyHtml), isTrue);

        expect(plain, isNot(equals(anonymous)));
        expect(plain.hashCode, isNot(equals(anonymous.hashCode)));
        expect(plain.contentHash, isNot(equals(anonymous.contentHash)));
        expect(blockContentEqualsNoHash(plain, anonymous), isFalse);

        expect(emptyPlain, isNot(equals(emptyHtml)));
        expect(emptyPlain.contentHash, isNot(equals(emptyHtml.contentHash)));
        expect(blockContentEqualsNoHash(emptyPlain, emptyHtml), isFalse);

        final ParagraphNode shiftedAnon = anonymous.shiftSpan(20, 1);
        expect(isAnonymousParagraph(shiftedAnon), isTrue);
        expect(isEmptyParagraphNode(shiftedAnon), isFalse);

        final ParagraphNode shiftedEmpty = emptyHtml.shiftSpan(20, 1);
        expect(isEmptyParagraphNode(shiftedEmpty), isTrue);
        expect(isAnonymousParagraph(shiftedEmpty), isFalse);

        final ParagraphNode reboundAnon = rebindFrozenParagraphNode(
          anonymous,
          blockId: 'p2',
        );
        expect(reboundAnon.blockId, 'p2');
        expect(isAnonymousParagraph(reboundAnon), isTrue);

        final ParagraphNode matchedAnon =
            rebindMatchedBlock(
                  anonymous,
                  createAnonymousParagraphNode(
                    blockId: 'p99',
                    children: inlines,
                    span: _lineSpan(3, 3),
                  ),
                )
                as ParagraphNode;
        expect(matchedAnon.blockId, 'p1');
        expect(isAnonymousParagraph(matchedAnon), isTrue);
      },
    );

    // Mutations: decode `_frozen` with `_state >= 4` instead of
    // `(_state & 4) != 0`, or overwrite direction bits 5-6 when encoding
    // tightness bits 3-4 (item loses `HtmlDirection.rtl` or `tight`).
    test(
      'ListItemNode.tight and ListNode.isItemTight preserve task state and direction bits',
      () {
        final ListItemNode inherited = createFrozenListItemNode(
          blockId: 'li1',
          taskState: true,
          children: freezeFreshList(<MarkdownBlockNode>[_para('p1', 'One')]),
          span: _lineSpan(1, 1),
          direction: HtmlDirection.rtl,
        );
        final ListItemNode forcedLoose = createFrozenListItemNode(
          blockId: 'li2',
          taskState: false,
          children: freezeFreshList(<MarkdownBlockNode>[_para('p2', 'Two')]),
          span: _lineSpan(2, 2),
          direction: HtmlDirection.rtl,
          tight: false,
        );
        final ListItemNode forcedTight = createFrozenListItemNode(
          blockId: 'li3',
          taskState: null,
          children: freezeFreshList(<MarkdownBlockNode>[_para('p3', 'Three')]),
          span: _lineSpan(3, 3),
          direction: HtmlDirection.ltr,
          tight: true,
        );

        expect(inherited.tight, isNull);
        expect(inherited.taskState, isTrue);
        expect(rawListItemDirection(inherited), HtmlDirection.rtl);

        expect(forcedLoose.tight, isFalse);
        expect(forcedLoose.taskState, isFalse);
        expect(rawListItemDirection(forcedLoose), HtmlDirection.rtl);

        expect(forcedTight.tight, isTrue);
        expect(forcedTight.taskState, isNull);
        expect(rawListItemDirection(forcedTight), HtmlDirection.ltr);

        final ListItemNode flipped = rebindFrozenListItem(
          forcedLoose,
          tight: true,
        );
        expect(flipped.tight, isTrue);
        expect(flipped.taskState, isFalse);
        expect(rawListItemDirection(flipped), HtmlDirection.rtl);

        final ListItemNode cleared = rebindFrozenListItem(flipped, tight: null);
        expect(cleared.tight, isNull);
        expect(cleared.taskState, isFalse);
        expect(rawListItemDirection(cleared), HtmlDirection.rtl);

        final ListItemNode kept = rebindFrozenListItem(
          forcedLoose,
          blockId: 'li2b',
        );
        expect(kept.tight, isFalse);
        expect(rawListItemDirection(kept), HtmlDirection.rtl);

        final ListItemNode sameNoTight = createFrozenListItemNode(
          blockId: 'li2',
          taskState: false,
          children: forcedLoose.children,
          span: forcedLoose.span,
          direction: HtmlDirection.rtl,
        );
        expect(forcedLoose, isNot(equals(sameNoTight)));
        expect(forcedLoose.hashCode, isNot(equals(sameNoTight.hashCode)));
        expect(forcedLoose.contentHash, isNot(equals(sameNoTight.contentHash)));

        final ListItemNode shifted = forcedLoose.shiftSpan(40, 2);
        expect(shifted.tight, isFalse);
        expect(shifted.taskState, isFalse);
        expect(rawListItemDirection(shifted), HtmlDirection.rtl);

        final ListNode tightList = createFrozenListNode(
          blockId: 'ul1',
          ordered: false,
          start: 1,
          tight: true,
          delimiter: '-',
          items: freezeFreshList(<ListItemNode>[
            inherited,
            forcedLoose,
            forcedTight,
          ]),
          span: _lineSpan(1, 3),
        );
        expect(tightList.isItemTight(0), isTrue);
        expect(tightList.isItemTight(1), isFalse);
        expect(tightList.isItemTight(2), isTrue);

        final ListNode looseList = createFrozenListNode(
          blockId: 'ul2',
          ordered: false,
          start: 1,
          tight: false,
          delimiter: '-',
          items: tightList.items,
          span: _lineSpan(1, 3),
        );
        expect(looseList.isItemTight(0), isFalse);
        expect(looseList.isItemTight(1), isFalse);
        expect(looseList.isItemTight(2), isTrue);
      },
    );

    // Mutations: decode `_frozen` with `_state >= 4` on `ListItemNode` or
    // `_flags >= 1` on `TableCellNode` (non-const public constructors expose
    // mutable lists); zero `tight` in `const ListItemNode`; ignore `captions`
    // in `const TableNode`.
    test(
      'public non-const ListItemNode, TableCellNode, and TableNode constructors preserve new fields and wrap mutable lists',
      () {
        final List<MarkdownBlockNode> mutableItemChildren = <MarkdownBlockNode>[
          _para('pubLiP', 'Item body'),
        ];
        final ListItemNode publicItem = ListItemNode(
          blockId: 'x',
          tight: true,
          children: mutableItemChildren,
        );
        expect(publicItem.tight, isTrue);
        expect(
          () => publicItem.children.add(_para('pubLiExtra', 'Extra')),
          throwsUnsupportedError,
        );

        final List<MarkdownInlineNode> mutableCellInlines =
            <MarkdownInlineNode>[const TextNode('Cell')];
        final TableCellNode publicCell = TableCellNode(
          children: mutableCellInlines,
          rowspan: 2,
        );
        expect(publicCell.rowspan, 2);
        expect(
          () => publicCell.children.add(const TextNode('More')),
          throwsUnsupportedError,
        );

        final ParagraphNode publicCapPara = _para('pubCap', 'Table caption');
        final List<List<MarkdownBlockNode>> mutableCaptions =
            <List<MarkdownBlockNode>>[
              <MarkdownBlockNode>[publicCapPara],
            ];
        final TableNode publicTable = TableNode(
          blockId: 't',
          captions: mutableCaptions,
        );
        expect(publicTable.captions, hasLength(1));
        expect(publicTable.captions.single.single, equals(publicCapPara));
        expect(
          () => publicTable.captions.add(<MarkdownBlockNode>[]),
          throwsUnsupportedError,
        );
        expect(
          () => publicTable.captions.single.add(_para('pubCapExtra', 'Extra')),
          throwsUnsupportedError,
        );
      },
    );
  });

  group('htmlTableGrid 2D placement and coverage', () {
    // Mutations: omit downward-coverage column shift (subsequent cells collide
    // at col 0); fail to clamp `rowspan` at row-group boundary (`thead` bleeds
    // into `tbody` or `rowspan == 0` bleeds into `tfoot`); apply `maxColumns`
    // before downward coverage shifts column index (wrong cell kept).
    test(
      'buildHtmlTableGrid handles rowspan, colspan, group clamping, rowspan 0, and row/column caps',
      () {
        ({String cell, int colspan, int rowspan}) c(
          String label, {
          int cs = 1,
          int rs = 1,
        }) => (cell: label, colspan: cs, rowspan: rs);

        // 2x2 grid with rowspan: 2 in col 0 pushing row 1's cell right to col 1.
        final HtmlTableGrid<String> grid2x2 = buildHtmlTableGrid<String>(
          <HtmlTableRawGroup<String>>[
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[
                  c('A', rs: 2),
                  c('B'),
                ],
                <({String cell, int colspan, int rowspan})>[c('C')],
              ],
            ),
          ],
        );
        expect(grid2x2.rowCount, 2);
        expect(grid2x2.columnCount, 2);
        expect(grid2x2.hasRowSpans, isTrue);
        expect(
          grid2x2.rows[0].map(
            (HtmlTablePlacedCell<String> p) => (p.cell, p.col, p.rowspan),
          ),
          <Object>[('A', 0, 2), ('B', 1, 1)],
        );
        expect(
          grid2x2.rows[1].map(
            (HtmlTablePlacedCell<String> p) => (p.cell, p.col, p.rowspan),
          ),
          <Object>[('C', 1, 1)],
        );

        // 3x3 grid with overlapping rowspan + colspan (2x2 block at (0,0)).
        final HtmlTableGrid<String> grid3x3 = buildHtmlTableGrid<String>(
          <HtmlTableRawGroup<String>>[
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[
                  c('TL', cs: 2, rs: 2),
                  c('TR'),
                ],
                <({String cell, int colspan, int rowspan})>[c('MR', rs: 2)],
                <({String cell, int colspan, int rowspan})>[c('BL'), c('BM')],
              ],
            ),
          ],
        );
        expect(grid3x3.rowCount, 3);
        expect(grid3x3.columnCount, 3);
        expect(grid3x3.rows[1].single.col, 2);
        expect(
          grid3x3.rows[2].map(
            (HtmlTablePlacedCell<String> p) => (p.cell, p.col),
          ),
          <Object>[('BL', 0), ('BM', 1)],
        );

        // Row-group clamping: thead rowspan: 5 clamps to 1; tbody rowspan: 0
        // spans remaining 2 tbody rows and does not bleed into tfoot.
        final HtmlTableGrid<String> grouped = buildHtmlTableGrid<String>(
          <HtmlTableRawGroup<String>>[
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[
                  c('H0', rs: 5),
                  c('H1'),
                ],
              ],
            ),
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[
                  c('B0', rs: 0),
                  c('B1'),
                ],
                <({String cell, int colspan, int rowspan})>[c('B2')],
              ],
            ),
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[c('F0'), c('F1')],
              ],
            ),
          ],
        );
        expect(grouped.rowCount, 4);
        expect(grouped.columnCount, 2);
        expect(grouped.rows[0][0].rowspan, 1);
        expect(grouped.rows[1][0].rowspan, 2);
        expect(grouped.rows[2].single.cell, 'B2');
        expect(grouped.rows[2].single.col, 1);
        expect(grouped.rows[3][0].cell, 'F0');
        expect(grouped.rows[3][0].col, 0);

        // maxRows truncates and clamps rowspan to kept rows.
        final HtmlTableGrid<String> cappedRows = buildHtmlTableGrid<String>(
          <HtmlTableRawGroup<String>>[
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[c('R0', rs: 4)],
                <({String cell, int colspan, int rowspan})>[c('R1')],
                <({String cell, int colspan, int rowspan})>[c('R2')],
              ],
            ),
          ],
          maxRows: 2,
        );
        expect(cappedRows.rowCount, 2);
        expect(cappedRows.omittedRowCount, 1);
        expect(cappedRows.rows[0].single.rowspan, 2);

        // maxColumns is applied AFTER downward coverage shifts column index:
        // col 0 is covered in row 1 by A (rowspan: 2), so C lands at col 1,
        // and with maxColumns == 1, C is omitted rather than placed at col 0.
        final HtmlTableGrid<String> cappedCols = buildHtmlTableGrid<String>(
          <HtmlTableRawGroup<String>>[
            HtmlTableRawGroup<String>(
              rows: <List<({String cell, int colspan, int rowspan})>>[
                <({String cell, int colspan, int rowspan})>[
                  c('A', rs: 2),
                  c('B'),
                ],
                <({String cell, int colspan, int rowspan})>[c('C')],
              ],
            ),
          ],
          maxColumns: 1,
        );
        expect(cappedCols.columnCount, 1);
        expect(cappedCols.omittedColumnCount, 1);
        expect(
          cappedCols.rows[0].map((HtmlTablePlacedCell<String> p) => p.cell),
          <String>['A'],
        );
        expect(cappedCols.rows[1], isEmpty);
      },
    );

    // Mutation: skip the rowspan-free fast path or treat non-empty unpadded
    // sibling cells as covered fillers (red: active cell order breaks on
    // manually constructed unpadded `TableNode`s).
    test(
      'htmlTableGrid and forEachTableGridCell preserve unpadded rowspan-free tables and skip covered fillers on rowspan tables',
      () {
        const TableNode manualUnpadded = TableNode(
          blockId: 'ut1',
          headers: <TableCellNode>[
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('Span2')],
              colspan: 2,
            ),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('Third')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('C')]),
            ],
          ],
        );
        expect(tableHasRowspan(manualUnpadded), isFalse);
        expect(tableColumnCount(manualUnpadded), 3);

        final List<(String, int, int, int, int, bool)> visited =
            <(String, int, int, int, int, bool)>[];
        forEachTableGridCell(manualUnpadded, (
          TableCellNode cell,
          int row,
          int col,
          int colspan,
          int rowspan,
          bool isHeader,
        ) {
          visited.add((
            cell.toPlainText(),
            row,
            col,
            colspan,
            rowspan,
            isHeader,
          ));
        });
        expect(visited, <(String, int, int, int, int, bool)>[
          ('Span2', 0, 0, 2, 1, true),
          ('Third', 0, 2, 1, 1, true),
          ('A', 1, 0, 1, 1, false),
          ('B', 1, 1, 1, 1, false),
          ('C', 1, 2, 1, 1, false),
        ]);

        final TableNode paddedRowspan = createFrozenTableNode(
          blockId: 'rt1',
          alignments: freezeFreshList(<TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
          ]),
          headers: freezeFreshList(<TableCellNode>[
            _textCell('H0'),
            _textCell('H1'),
          ]),
          rows: freezeFreshList(<List<TableCellNode>>[
            freezeFreshList(<TableCellNode>[
              _textCell('A', rowspan: 2),
              _textCell('B'),
            ]),
            freezeFreshList(<TableCellNode>[
              const TableCellNode(),
              _textCell('C'),
            ]),
          ]),
          span: _lineSpan(1, 3),
          hasRowSpans: true,
        );
        expect(tableHasRowspan(paddedRowspan), isTrue);
        final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(paddedRowspan);
        expect(grid.rowCount, 3);
        expect(grid.columnCount, 2);
        expect(grid.hasRowSpans, isTrue);
        expect(grid.rows[2].single.cell.toPlainText(), 'C');
        expect(grid.rows[2].single.col, 1);
      },
    );

    // Mutation: restore unconditional `forEachActiveTableCell` in
    // `TableNode.toPlainText` (covered rowspan filler writes a leading tab).
    test(
      'TableNode.toPlainText omits covered filler cells on a rowspan table',
      () {
        final TableNode paddedRowspan = createFrozenTableNode(
          blockId: 'rtPlain1',
          alignments: freezeFreshList(<TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
          ]),
          headers: freezeFreshList(<TableCellNode>[
            _textCell('H0'),
            _textCell('H1'),
          ]),
          rows: freezeFreshList(<List<TableCellNode>>[
            freezeFreshList(<TableCellNode>[
              _textCell('A', rowspan: 2),
              _textCell('B'),
            ]),
            freezeFreshList(<TableCellNode>[
              const TableCellNode(),
              _textCell('C'),
            ]),
          ]),
          span: _lineSpan(1, 3),
          hasRowSpans: true,
        );
        expect(paddedRowspan.toPlainText(), 'H0\tH1\nA\tB\nC');
      },
    );

    // Mutation: restore unconditional `forEachActiveTableCell` in
    // `_writeBlockPlainTextIfNonEmpty` (document plain-text writer emits a
    // leading tab for the covered rowspan filler).
    test(
      'document plain-text writer omits covered filler cells on a rowspan table',
      () {
        final TableNode paddedRowspan = createFrozenTableNode(
          blockId: 'rtPlain2',
          alignments: freezeFreshList(<TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
          ]),
          headers: freezeFreshList(<TableCellNode>[
            _textCell('H0'),
            _textCell('H1'),
          ]),
          rows: freezeFreshList(<List<TableCellNode>>[
            freezeFreshList(<TableCellNode>[
              _textCell('A', rowspan: 2),
              _textCell('B'),
            ]),
            freezeFreshList(<TableCellNode>[
              const TableCellNode(),
              _textCell('C'),
            ]),
          ]),
          span: _lineSpan(1, 3),
          hasRowSpans: true,
        );
        // Include a second (empty) block so `blocksToPlainText` routes through
        // `_writeBlockPlainTextIfNonEmpty` rather than the single-block shortcut.
        final MarkdownDocument doc = createFrozenDocument(
          source: 'rowspan',
          blocks: freezeFreshList(<MarkdownBlockNode>[
            paddedRowspan,
            createEmptyParagraphNode(blockId: 'rtEmpty', span: _lineSpan(4, 4)),
          ]),
          omittedFrom: null,
        );
        expect(doc.toPlainText(), 'H0\tH1\nA\tB\nC');
      },
    );
  });

  group('HtmlInheritedContext, HtmlRunAttachment, and carryRunAttachment', () {
    // Mutations: omit `HtmlInheritedContext` from `contentHash` or `==`
    // (wrapped block hashes/compares equal to unwrapped block and pairs during
    // reconciliation); let `rebindMatchedBlock` early-return `prev` when spans
    // match on an attached block (output holds `prev`'s stale `runTree`); drop
    // `carryRunAttachment` in `materialize`, `reconcileFallbackWindow`, or
    // `recomputeSlugsAndOutline` (attachment or context lost and debug check
    // fails).
    test(
      'HtmlInheritedContext distinguishes wrapped vs unwrapped blocks and survives fresh identity',
      () {
        final HtmlInheritedContext boldLinkCtx = const HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(
              kind: HtmlWrapperKind.link,
              tagName: 'a',
              destination: 'https://example.com',
            ),
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'strong'),
          ],
          headingLevel: 2,
        );

        final CodeBlockNode unwrapped = createFrozenCodeBlockNode(
          blockId: 'c1',
          literal: 'print(1);\n',
          info: 'dart',
          language: 'dart',
          isFenced: true,
          span: _lineSpan(1, 3),
        );
        CodeBlockNode wrapped = createFrozenCodeBlockNode(
          blockId: 'c2',
          literal: 'print(1);\n',
          info: 'dart',
          language: 'dart',
          isFenced: true,
          span: _lineSpan(1, 3),
        );
        wrapped = attachHtmlInheritedContext(wrapped, boldLinkCtx);

        expect(unwrapped, isNot(equals(wrapped)));
        expect(unwrapped.contentHash, isNot(equals(wrapped.contentHash)));
        expect(blockContentEqualsNoHash(unwrapped, wrapped), isFalse);

        // Fresh identity prevents reading an unwrapped node's cached hash.
        final int unwrappedHash = unwrapped.contentHash;
        CodeBlockNode wrappedFresh = createFrozenCodeBlockNode(
          blockId: 'c3',
          literal: unwrapped.literal,
          info: unwrapped.info,
          language: unwrapped.language,
          isFenced: unwrapped.isFenced,
          span: unwrapped.span,
        );
        wrappedFresh = attachHtmlInheritedContext(wrappedFresh, boldLinkCtx);
        expect(wrappedFresh.contentHash, isNot(equals(unwrappedHash)));
        expect(wrappedFresh.contentHash, equals(wrapped.contentHash));

        // Reconciliation does not share `contentIdentity` between unwrapped
        // and wrapped code blocks.
        final MarkdownDocument prevDoc = createFrozenDocument(
          source: 'prev',
          blocks: freezeFreshList(<MarkdownBlockNode>[unwrapped]),
          omittedFrom: null,
        );
        final MarkdownDocument nextDoc = createFrozenDocument(
          source: 'next',
          blocks: freezeFreshList(<MarkdownBlockNode>[wrappedFresh]),
          omittedFrom: null,
        );
        final MarkdownDocument rec = reconcileBlockIds(prevDoc, nextDoc);
        expect(
          identical(
            rec.blocks.single.contentIdentity,
            unwrapped.contentIdentity,
          ),
          isFalse,
        );
        expect(htmlInheritedContextOf(rec.blocks.single), equals(boldLinkCtx));

        // A block whose hash was read gives a copy under the context with a
        // hash of its own, and keeps its own content.
        // Mutation: keep the block's identity on the copy (red).
        final ParagraphNode hashedFirst = _para(
          'hf1',
          'cached',
          startLine: 1,
          endLine: 1,
        );
        final int plainHash = hashedFirst.contentHash;
        final ParagraphNode underLink = attachHtmlInheritedContext(
          hashedFirst,
          boldLinkCtx,
        );
        expect(underLink.contentHash, isNot(plainHash));
        expect(underLink, isNot(hashedFirst));
        expect(htmlInheritedContextOf(underLink), boldLinkCtx);
        expect(htmlInheritedContextOf(hashedFirst), isNull);
        expect(hashedFirst.contentHash, plainHash);
      },
    );

    test(
      'shiftSpan advances attachment deltas and every rebind/reconcile/slug exit carries next attachment and context',
      () {
        final Object prevTree = Object();
        final Object nextTree = Object();
        final List<({SourceSpan span, List<int> path})> parts =
            <({SourceSpan span, List<int> path})>[
              (span: _lineSpan(1, 1), path: const <int>[0]),
            ];
        const HtmlInheritedContext ctx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'em'),
          ],
        );

        // shiftSpan advances deltas without rebuilding `partToPath`.
        ParagraphNode pShift = _para('ps1', 'hello', startLine: 1, endLine: 1);
        final HtmlRunAttachment shiftAtt = HtmlRunAttachment(
          runTree: nextTree,
          startNodeIndex: 0,
          endNodeIndex: 1,
          partToPath: parts,
        );
        pShift = attachHtmlRunAttachment(pShift, shiftAtt);
        pShift = attachHtmlInheritedContext(pShift, ctx);
        final ParagraphNode shifted = pShift.shiftSpan(40, 2);
        final HtmlRunAttachment? shiftedAtt = htmlRunAttachmentOf(shifted);
        expect(shiftedAtt, isNotNull);
        expect(identical(shiftedAtt!.runTree, nextTree), isTrue);
        expect(identical(shiftedAtt.partToPath, parts), isTrue);
        expect(shiftedAtt.offsetDelta, 40);
        expect(shiftedAtt.lineDelta, 2);
        expect(htmlInheritedContextOf(shifted), equals(ctx));

        // rebindMatchedBlock with IDENTICAL spans never early-returns `prev`
        // when `next` carries an attachment; output carries `next`'s runTree.
        ParagraphNode prevLeaf = _para('b1', 'same', startLine: 1, endLine: 1);
        prevLeaf = attachHtmlRunAttachment(
          prevLeaf,
          HtmlRunAttachment(runTree: prevTree),
        );
        prevLeaf = attachHtmlInheritedContext(prevLeaf, ctx);
        ParagraphNode nextLeaf = _para('n1', 'same', startLine: 1, endLine: 1);
        nextLeaf = attachHtmlRunAttachment(
          nextLeaf,
          HtmlRunAttachment(runTree: nextTree),
        );
        nextLeaf = attachHtmlInheritedContext(nextLeaf, ctx);

        final MarkdownBlockNode matched = rebindMatchedBlock(
          prevLeaf,
          nextLeaf,
        );
        expect(matched.blockId, 'b1');
        expect(identical(matched, prevLeaf), isFalse);
        expect(
          identical(htmlRunAttachmentOf(matched)?.runTree, nextTree),
          isTrue,
        );
        expect(htmlInheritedContextOf(matched), equals(ctx));

        // rebindChangedBlock and rebindBlockIdsWithAllocator preserve
        // attachment and context.
        ParagraphNode changedNext = _para(
          'n2',
          'edited',
          startLine: 1,
          endLine: 1,
        );
        changedNext = attachHtmlRunAttachment(
          changedNext,
          HtmlRunAttachment(runTree: nextTree),
        );
        changedNext = attachHtmlInheritedContext(changedNext, ctx);
        final MarkdownBlockNode changed = rebindChangedBlock(
          prevLeaf,
          changedNext,
          children: (List<MarkdownBlockNode> _, List<MarkdownBlockNode> n) => n,
          allocateId: (String _) => 'fresh1',
        );
        expect(changed.blockId, 'b1');
        expect(
          identical(htmlRunAttachmentOf(changed)?.runTree, nextTree),
          isTrue,
        );
        expect(htmlInheritedContextOf(changed), equals(ctx));

        final MarkdownBlockNode allocated = rebindBlockIdsWithAllocator(
          changedNext,
          (String _) => 'alloc1',
        );
        expect(allocated.blockId, 'alloc1');
        expect(
          identical(htmlRunAttachmentOf(allocated)?.runTree, nextTree),
          isTrue,
        );
        expect(htmlInheritedContextOf(allocated), equals(ctx));

        // _PendingListReconcile & _PendingItemNestedReconcile materialize via
        // reconcileBlockIds on a partially edited list with attachments.
        ListNode prevList = createFrozenListNode(
          blockId: 'list1',
          ordered: false,
          start: 1,
          tight: true,
          delimiter: '-',
          items: freezeFreshList(<ListItemNode>[
            createFrozenListItemNode(
              blockId: 'li1',
              taskState: null,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('lp1', 'alpha', startLine: 1, endLine: 1),
              ]),
              span: _lineSpan(1, 1),
              direction: HtmlDirection.none,
            ),
            createFrozenListItemNode(
              blockId: 'li2',
              taskState: null,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('lp2', 'beta', startLine: 2, endLine: 2),
              ]),
              span: _lineSpan(2, 2),
              direction: HtmlDirection.none,
            ),
          ]),
          span: _lineSpan(1, 2),
        );
        prevList = attachHtmlRunAttachment(
          prevList,
          HtmlRunAttachment(runTree: prevTree),
        );

        final ListItemNode nextItem1 = createFrozenListItemNode(
          blockId: 'nli1',
          taskState: null,
          children: freezeFreshList(<MarkdownBlockNode>[
            _para('nlp1', 'alpha', startLine: 1, endLine: 1),
          ]),
          span: _lineSpan(1, 1),
          direction: HtmlDirection.none,
        );
        ListItemNode nextItem2 = createFrozenListItemNode(
          blockId: 'nli2',
          taskState: null,
          children: freezeFreshList(<MarkdownBlockNode>[
            _para('nlp2', 'beta', startLine: 2, endLine: 2),
            _para('nlp3', 'gamma', startLine: 3, endLine: 3),
          ]),
          span: _lineSpan(2, 3),
          direction: HtmlDirection.none,
        );
        nextItem2 = attachHtmlRunAttachment(
          nextItem2,
          HtmlRunAttachment(runTree: nextTree),
        );
        nextItem2 = attachHtmlInheritedContext(nextItem2, ctx);
        ListNode nextList = createFrozenListNode(
          blockId: 'nlist1',
          ordered: false,
          start: 1,
          tight: true,
          delimiter: '-',
          items: freezeFreshList(<ListItemNode>[nextItem1, nextItem2]),
          span: _lineSpan(1, 3),
        );
        nextList = attachHtmlRunAttachment(
          nextList,
          HtmlRunAttachment(runTree: nextTree),
        );
        nextList = attachHtmlInheritedContext(nextList, ctx);

        final MarkdownDocument listRec = reconcileBlockIds(
          createFrozenDocument(
            source: 'prev',
            blocks: freezeFreshList(<MarkdownBlockNode>[prevList]),
            omittedFrom: null,
          ),
          createFrozenDocument(
            source: 'next',
            blocks: freezeFreshList(<MarkdownBlockNode>[nextList]),
            omittedFrom: null,
          ),
        );
        final ListNode outList = listRec.blocks.single as ListNode;
        expect(outList.blockId, 'list1');
        expect(
          identical(htmlRunAttachmentOf(outList)?.runTree, nextTree),
          isTrue,
        );
        expect(htmlInheritedContextOf(outList), equals(ctx));
        expect(
          identical(htmlRunAttachmentOf(outList.items[1])?.runTree, nextTree),
          isTrue,
        );
        expect(htmlInheritedContextOf(outList.items[1]), equals(ctx));

        // recomputeSlugsAndOutline preserves attachments & contexts when
        // deduplicated slugs rewrite a HeadingNode, a TableNode caption/cell,
        // and an enclosing AlignedBlockNode.
        HeadingNode dupTop = _heading(
          'h1',
          'Topic',
          startLine: 1,
          slug: 'topic',
        );
        dupTop = attachHtmlRunAttachment(
          dupTop,
          HtmlRunAttachment(runTree: nextTree),
        );
        dupTop = attachHtmlInheritedContext(dupTop, ctx);

        HeadingNode dupCaption = _heading(
          'h2',
          'Topic',
          startLine: 2,
          slug: 'topic',
        );
        dupCaption = attachHtmlRunAttachment(
          dupCaption,
          HtmlRunAttachment(runTree: nextTree),
        );
        dupCaption = attachHtmlInheritedContext(dupCaption, ctx);

        HeadingNode dupCell = _heading(
          'h3',
          'Topic',
          startLine: 3,
          slug: 'topic',
        );
        dupCell = attachHtmlRunAttachment(
          dupCell,
          HtmlRunAttachment(runTree: nextTree),
        );
        dupCell = attachHtmlInheritedContext(dupCell, ctx);

        TableNode tableWithHeadings = createFrozenTableNode(
          blockId: 'th1',
          alignments: freezeFreshList(<TableAlignment>[TableAlignment.none]),
          headers: freezeFreshList(<TableCellNode>[
            createHtmlTableCellNode(
              direction: HtmlDirection.none,
              children: emptyFrozenInlineList,
              blocks: freezeFreshList(<MarkdownBlockNode>[dupCell]),
              alignment: TableAlignment.none,
              span: _lineSpan(3, 3),
              isHtmlHeaderCell: true,
            ),
          ]),
          rows: const <List<TableCellNode>>[],
          captions: freezeFreshList(<List<MarkdownBlockNode>>[
            freezeFreshList(<MarkdownBlockNode>[dupCaption]),
          ]),
          span: _lineSpan(2, 3),
          holdsBlocks: true,
        );
        tableWithHeadings = attachHtmlRunAttachment(
          tableWithHeadings,
          HtmlRunAttachment(runTree: nextTree),
        );
        tableWithHeadings = attachHtmlInheritedContext(tableWithHeadings, ctx);

        AlignedBlockNode container = createFrozenAlignedBlockNode(
          blockId: 'al1',
          alignment: TableAlignment.center,
          children: freezeFreshList(<MarkdownBlockNode>[tableWithHeadings]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: _lineSpan(2, 4),
        );
        container = attachHtmlRunAttachment(
          container,
          HtmlRunAttachment(runTree: nextTree),
        );
        container = attachHtmlInheritedContext(container, ctx);

        final ({
          List<MarkdownBlockNode> blocks,
          List<MarkdownOutlineItem> outline,
        })
        recomputed = recomputeSlugsAndOutline(<MarkdownBlockNode>[
          dupTop,
          container,
        ], const MarkdownOptions());
        expect(
          recomputed.outline.map((MarkdownOutlineItem i) => i.slug).toList(),
          <String>['topic', 'topic-1', 'topic-2'],
        );
        final AlignedBlockNode outContainer =
            recomputed.blocks[1] as AlignedBlockNode;
        final TableNode outTable = outContainer.children.single as TableNode;
        final HeadingNode outCapH =
            outTable.captions.single.single as HeadingNode;
        final HeadingNode outCellH =
            outTable.headers.single.blocks.single as HeadingNode;
        expect(outCapH.slug, 'topic-1');
        expect(outCellH.slug, 'topic-2');
        for (final MarkdownBlockNode node in <MarkdownBlockNode>[
          recomputed.blocks[0],
          outContainer,
          outTable,
          outCapH,
          outCellH,
        ]) {
          expect(
            identical(htmlRunAttachmentOf(node)?.runTree, nextTree),
            isTrue,
          );
          expect(htmlInheritedContextOf(node), equals(ctx));
        }
      },
    );

    // Mutations: restore the `else { visitedChild = child; }` fall-through in
    // `visitHtmlChild` for `FootnoteSectionNode` / `FootnoteDefinitionNode`
    // (nested heading leaves the outline and keeps stale slug); drop attachment
    // carry on the `HtmlBlockNode` arm (rebuilt `HtmlBlockNode` loses run
    // attachment or inherited context).
    test(
      'recomputeSlugsAndOutline walks FootnoteSectionNode and nested HtmlBlockNode inside HtmlBlockNode and carries attachments',
      () {
        final Object nextTree = Object();
        const HtmlInheritedContext ctx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'strong'),
          ],
        );

        final HeadingNode topHeading = _heading(
          'hbTop',
          'Topic',
          startLine: 1,
          slug: 'topic',
        );
        HeadingNode fnHeading = _heading(
          'hbFnH',
          'Topic',
          startLine: 2,
          slug: 'topic',
        );
        fnHeading = attachHtmlRunAttachment(
          fnHeading,
          HtmlRunAttachment(runTree: nextTree),
        );
        fnHeading = attachHtmlInheritedContext(fnHeading, ctx);

        FootnoteDefinitionNode fnDef = createFrozenFootnoteDefinitionNode(
          blockId: 'hbFnDef',
          label: 'n',
          index: 1,
          referenceCount: 1,
          children: freezeFreshList(<MarkdownBlockNode>[fnHeading]),
          span: _lineSpan(2, 2),
        );
        fnDef = attachHtmlRunAttachment(
          fnDef,
          HtmlRunAttachment(runTree: nextTree),
        );
        fnDef = attachHtmlInheritedContext(fnDef, ctx);

        FootnoteSectionNode fnSec = createFrozenFootnoteSectionNode(
          blockId: 'hbFnSec',
          definitions: freezeFreshList(<FootnoteDefinitionNode>[fnDef]),
          span: _lineSpan(2, 2),
        );
        fnSec = attachHtmlRunAttachment(
          fnSec,
          HtmlRunAttachment(runTree: nextTree),
        );
        fnSec = attachHtmlInheritedContext(fnSec, ctx);

        HeadingNode innerHtmlHeading = _heading(
          'hbInnerH',
          'Topic',
          startLine: 3,
          slug: 'topic',
        );
        innerHtmlHeading = attachHtmlRunAttachment(
          innerHtmlHeading,
          HtmlRunAttachment(runTree: nextTree),
        );
        innerHtmlHeading = attachHtmlInheritedContext(innerHtmlHeading, ctx);

        HtmlBlockNode innerHtml = createFrozenHtmlBlockNode(
          blockId: 'hbInner',
          literal: '<div><h2>Topic</h2></div>',
          span: _lineSpan(3, 3),
          literalMap: null,
          preResolved: ResolvedHtmlFragment(
            blocks: freezeFreshList(<MarkdownBlockNode>[innerHtmlHeading]),
            hasHeadings: true,
            headingBindings: const <({HtmlElement element, List<int> path})>[],
            restOmitted: false,
          ),
        );
        innerHtml = attachHtmlRunAttachment(
          innerHtml,
          HtmlRunAttachment(runTree: nextTree),
        );
        innerHtml = attachHtmlInheritedContext(innerHtml, ctx);

        HtmlBlockNode outerHtml = createFrozenHtmlBlockNode(
          blockId: 'hbOuter',
          literal: '<div>nested</div>',
          span: _lineSpan(2, 4),
          literalMap: null,
          preResolved: ResolvedHtmlFragment(
            blocks: freezeFreshList(<MarkdownBlockNode>[fnSec, innerHtml]),
            hasHeadings: true,
            headingBindings: const <({HtmlElement element, List<int> path})>[],
            restOmitted: false,
          ),
        );
        outerHtml = attachHtmlRunAttachment(
          outerHtml,
          HtmlRunAttachment(runTree: nextTree),
        );
        outerHtml = attachHtmlInheritedContext(outerHtml, ctx);

        final ({
          List<MarkdownBlockNode> blocks,
          List<MarkdownOutlineItem> outline,
        })
        recomputed = recomputeSlugsAndOutline(<MarkdownBlockNode>[
          topHeading,
          outerHtml,
        ], const MarkdownOptions());

        expect(
          recomputed.outline.map((MarkdownOutlineItem i) => i.slug).toList(),
          <String>['topic', 'topic-1', 'topic-2'],
        );
        final HtmlBlockNode outOuter = recomputed.blocks[1] as HtmlBlockNode;
        expect(identical(outOuter, outerHtml), isFalse);
        final List<MarkdownBlockNode> outPreBlocks = rawPreResolvedHtmlFragment(
          outOuter,
        )!.blocks;
        final FootnoteSectionNode outFnSec =
            outPreBlocks[0] as FootnoteSectionNode;
        final FootnoteDefinitionNode outFnDef = outFnSec.definitions.single;
        final HeadingNode outFnH = outFnDef.children.single as HeadingNode;
        final HtmlBlockNode outInner = outPreBlocks[1] as HtmlBlockNode;
        final HeadingNode outInnerH =
            rawPreResolvedHtmlFragment(outInner)!.blocks.single as HeadingNode;

        expect(outFnH.slug, 'topic-1');
        expect(outInnerH.slug, 'topic-2');
        for (final MarkdownBlockNode node in <MarkdownBlockNode>[
          outOuter,
          outFnSec,
          outFnDef,
          outFnH,
          outInner,
          outInnerH,
        ]) {
          expect(
            identical(htmlRunAttachmentOf(node)?.runTree, nextTree),
            isTrue,
          );
          expect(htmlInheritedContextOf(node), equals(ctx));
        }
      },
    );
  });

  group('walkers, line lookup, and nested FootnoteSectionNode', () {
    // Mutations: omit `TableNode` captions or cell `blocks` from
    // `childBlockListsOf` or `_LazyRemoteImageCollector` (red: block count,
    // outline, `toJson`, `everyDocumentHeading`, and `remoteImageAddresses`
    // miss table descendants); skip `_planFootnoteSectionReconcile` in
    // `_planChildBlocks` (red: nested cited definitions get fresh IDs); cast
    // `nextBlocks.last as FootnoteSectionNode` in `reconcileFallbackWindow`
    // (red: throws `TypeError` when the footnote section is nested inside a
    // run container).
    test(
      'walkers cover TableNode captions and block cells for count, outline, remote images, toJson, and headings',
      () {
        final HeadingNode capHeading = _heading(
          'capH',
          'Table Caption Heading',
          startLine: 1,
          slug: 'table-caption-heading',
        );
        final ParagraphNode capImgPara = createFrozenParagraphNode(
          blockId: 'capImg',
          children: freezeFreshList(<MarkdownInlineNode>[
            ImageNode(
              destination: 'https://example.com/caption.png',
              alt: 'cap',
              span: _lineSpan(2, 2),
            ),
          ]),
          span: _lineSpan(2, 2),
        );
        final HeadingNode cellHeading = _heading(
          'cellH',
          'Cell Heading',
          startLine: 3,
          slug: 'cell-heading',
        );
        final ParagraphNode cellImgPara = createFrozenParagraphNode(
          blockId: 'cellImg',
          children: freezeFreshList(<MarkdownInlineNode>[
            ImageNode(
              destination: 'https://example.com/cell.png',
              alt: 'cell',
              span: _lineSpan(4, 4),
            ),
          ]),
          span: _lineSpan(4, 4),
        );
        final TableNode table = createFrozenTableNode(
          blockId: 'tbl1',
          alignments: freezeFreshList(<TableAlignment>[TableAlignment.none]),
          headers: freezeFreshList(<TableCellNode>[
            createHtmlTableCellNode(
              direction: HtmlDirection.none,
              children: emptyFrozenInlineList,
              blocks: freezeFreshList(<MarkdownBlockNode>[cellHeading]),
              alignment: TableAlignment.none,
              span: _lineSpan(3, 3),
              isHtmlHeaderCell: true,
            ),
          ]),
          rows: freezeFreshList(<List<TableCellNode>>[
            freezeFreshList(<TableCellNode>[
              createHtmlTableCellNode(
                direction: HtmlDirection.none,
                children: emptyFrozenInlineList,
                blocks: freezeFreshList(<MarkdownBlockNode>[cellImgPara]),
                alignment: TableAlignment.none,
                span: _lineSpan(4, 4),
              ),
            ]),
          ]),
          captions: freezeFreshList(<List<MarkdownBlockNode>>[
            freezeFreshList(<MarkdownBlockNode>[capHeading, capImgPara]),
          ]),
          span: _lineSpan(1, 5),
          holdsBlocks: true,
        );

        expect(childBlockListsOf(table).toList(), hasLength(3));
        expect(countTotalBlocks(<MarkdownBlockNode>[table]), 5);
        expect(blockContainsHeading(table), isTrue);

        final List<String> visitedHeadings = <String>[];
        everyDocumentHeading(
          <MarkdownBlockNode>[table],
          const <FootnoteDefinitionNode>[],
          (HeadingNode h) {
            visitedHeadings.add(h.text);
            return true;
          },
        );
        expect(visitedHeadings, <String>[
          'Table Caption Heading',
          'Cell Heading',
        ]);

        final MarkdownDocument doc = createFrozenDocument(
          source: 'table',
          blocks: freezeFreshList(<MarkdownBlockNode>[table]),
          omittedFrom: null,
        );
        expect(
          doc.outline.map((MarkdownOutlineItem i) => i.text).toList(),
          <String>['Table Caption Heading', 'Cell Heading'],
        );
        expect(doc.remoteImageAddresses, <String>[
          'https://example.com/caption.png',
          'https://example.com/cell.png',
        ]);
        final Map<String, Object?> json = doc.toJson();
        expect((json['outline'] as List<Object?>).length, 2);
        expect(json['remoteImageAddresses'], <String>[
          'https://example.com/caption.png',
          'https://example.com/cell.png',
        ]);

        // blockPathAtLine and resolveBlockPathToId descend into table blocks.
        final List<MarkdownBlockNode> capPath = doc.blockPathAtLine(2);
        expect(capPath, <MarkdownBlockNode>[table, capImgPara]);
        expect(resolveBlockPathToId(table, 'capImg'), capPath);
        final List<MarkdownBlockNode> cellPath = doc.blockPathAtLine(4);
        expect(cellPath, <MarkdownBlockNode>[table, cellImgPara]);
        expect(resolveBlockPathToId(table, 'cellImg'), cellPath);
      },
    );

    // Mutation: restore `firstStart > 0 && lastEnd >= line` without checking
    // `firstStart <= line` in `_descendTableAtLine` (bottom caption on line 3
    // is picked ahead of body cell on line 2, so `blockPathAtLine(2)` stops at
    // `[table]`).
    test(
      'blockPathAtLine on TableNode with a bottom caption descends into an earlier body cell',
      () {
        final ParagraphNode cellBlock = _para(
          'tBodyCell',
          'Cell body',
          startLine: 2,
          endLine: 2,
        );
        final ParagraphNode capBlock = _para(
          'tBotCap',
          'Bottom caption',
          startLine: 3,
          endLine: 3,
        );
        final TableNode table = createFrozenTableNode(
          blockId: 'tBot1',
          alignments: freezeFreshList(<TableAlignment>[TableAlignment.none]),
          headers: const <TableCellNode>[],
          rows: freezeFreshList(<List<TableCellNode>>[
            freezeFreshList(<TableCellNode>[
              createHtmlTableCellNode(
                direction: HtmlDirection.none,
                children: emptyFrozenInlineList,
                blocks: freezeFreshList(<MarkdownBlockNode>[cellBlock]),
                alignment: TableAlignment.none,
                span: _lineSpan(2, 2),
              ),
            ]),
          ]),
          captions: freezeFreshList(<List<MarkdownBlockNode>>[
            freezeFreshList(<MarkdownBlockNode>[capBlock]),
          ]),
          span: _lineSpan(1, 4),
          holdsBlocks: true,
        );
        final MarkdownDocument doc = createFrozenDocument(
          source: 'table',
          blocks: freezeFreshList(<MarkdownBlockNode>[table]),
          omittedFrom: null,
        );

        expect(doc.blockPathAtLine(2), <MarkdownBlockNode>[table, cellBlock]);
        expect(doc.blockPathAtLine(3), <MarkdownBlockNode>[table, capBlock]);
        expect(doc.blockPathAtLine(1), <MarkdownBlockNode>[table]);
        expect(doc.blockPathAtLine(4), <MarkdownBlockNode>[table]);
      },
    );

    test(
      'partToPath handles fostered out-of-DOM-order lines and nested FootnoteSectionNode reconciles across both full and fallback window paths',
      () {
        final Object runTree = Object();
        final Object nextRunTree = Object();

        // Fostering order: DOM child 0 is at line 5, DOM child 1 is at line 2.
        final ParagraphNode domChild0 = _para(
          'fost0',
          'late line',
          startLine: 5,
          endLine: 5,
        );
        final ParagraphNode domChild1 = _para(
          'fost1',
          'early line',
          startLine: 2,
          endLine: 2,
        );
        final ParagraphNode fn1Para = _para(
          'fn1p',
          'note one',
          startLine: 7,
          endLine: 7,
        );
        final ParagraphNode fn2ParaKeep = _para(
          'fn2pKeep',
          'note two keep',
          startLine: 8,
          endLine: 8,
        );
        final ParagraphNode fn2ParaEdit = _para(
          'fn2pEdit',
          'note two',
          startLine: 9,
          endLine: 9,
        );
        FootnoteDefinitionNode fn1 = createFrozenFootnoteDefinitionNode(
          blockId: 'fnDef1',
          label: 'a',
          index: 1,
          referenceCount: 1,
          children: freezeFreshList(<MarkdownBlockNode>[fn1Para]),
          span: _lineSpan(7, 7),
        );
        FootnoteDefinitionNode fn2 = createFrozenFootnoteDefinitionNode(
          blockId: 'fnDef2',
          label: 'b',
          index: 2,
          referenceCount: 1,
          children: freezeFreshList(<MarkdownBlockNode>[
            fn2ParaKeep,
            fn2ParaEdit,
          ]),
          span: _lineSpan(8, 9),
        );
        FootnoteSectionNode nestedSec = createFrozenFootnoteSectionNode(
          blockId: 'fnSec1',
          definitions: freezeFreshList(<FootnoteDefinitionNode>[fn1, fn2]),
          span: _lineSpan(7, 9),
        );
        AlignedBlockNode runContainer = createFrozenAlignedBlockNode(
          blockId: 'run1',
          alignment: TableAlignment.left,
          children: freezeFreshList(<MarkdownBlockNode>[
            domChild0,
            domChild1,
            nestedSec,
          ]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: _lineSpan(1, 10),
        );
        runContainer = attachHtmlRunAttachment(
          runContainer,
          HtmlRunAttachment(
            runTree: runTree,
            footnoteSectionPath: const <int>[2],
            partToPath: <({SourceSpan span, List<int> path})>[
              (span: _lineSpan(2, 2), path: const <int>[1]),
              (span: _lineSpan(5, 5), path: const <int>[0]),
            ],
          ),
        );

        final List<MarkdownBlockNode> prevBlocks = freezeFreshList(
          <MarkdownBlockNode>[runContainer],
        );

        // footnoteSectionOf locates the nested section and its container chain.
        final ({
          FootnoteSectionNode section,
          List<MarkdownBlockNode> containers,
        })?
        located = footnoteSectionOf(prevBlocks);
        expect(located, isNotNull);
        expect(located!.section.blockId, 'fnSec1');
        expect(located.containers, <MarkdownBlockNode>[runContainer]);

        // blockPathAtLine resolves fostered lines via partToPath and footnote
        // definition lines via [container, section, def, para].
        final List<MarkdownBlockNode> earlyPath = resolveBlockPathAtLine(
          prevBlocks,
          2,
        );
        expect(earlyPath, <MarkdownBlockNode>[runContainer, domChild1]);
        expect(resolveBlockPathToId(runContainer, 'fost1'), earlyPath);

        final List<MarkdownBlockNode> latePath = resolveBlockPathAtLine(
          prevBlocks,
          5,
        );
        expect(latePath, <MarkdownBlockNode>[runContainer, domChild0]);
        expect(resolveBlockPathToId(runContainer, 'fost0'), latePath);

        final List<MarkdownBlockNode> fnPath = resolveBlockPathAtLine(
          prevBlocks,
          7,
        );
        expect(fnPath, <MarkdownBlockNode>[
          runContainer,
          nestedSec,
          fn1,
          fn1Para,
        ]);
        expect(resolveBlockPathToId(runContainer, 'fn1p'), fnPath);
        // Trailing gap after `partToPath` (last end line 5) redirects to the
        // nested footnote definition at line 7.
        expect(resolveBlockPathAtLine(prevBlocks, 6), <MarkdownBlockNode>[
          runContainer,
          nestedSec,
          fn1,
          fn1Para,
        ]);

        // Full reconcileBlockIds pairs an unmatched nested FootnoteSectionNode
        // inside a container through `_planChildBlocks` so unchanged cited
        // definitions keep their IDs.
        const HtmlInheritedContext secCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'em'),
          ],
        );
        const HtmlInheritedContext defCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'strong'),
          ],
        );
        fn1 = attachHtmlInheritedContext(fn1, defCtx);
        fn2 = attachHtmlInheritedContext(fn2, defCtx);
        nestedSec = attachHtmlInheritedContext(nestedSec, secCtx);

        final ParagraphNode nextFn1Para = _para(
          'nfn1p',
          'note one',
          startLine: 7,
          endLine: 7,
        );
        final ParagraphNode nextFn2ParaKeep = _para(
          'nfn2pKeep',
          'note two keep',
          startLine: 8,
          endLine: 8,
        );
        final ParagraphNode nextFn2ParaEdit = _para(
          'nfn2pEdit',
          'note two edited',
          startLine: 9,
          endLine: 9,
        );
        FootnoteDefinitionNode nextFn1 = createFrozenFootnoteDefinitionNode(
          blockId: 'nfnDef1',
          label: 'a',
          index: 1,
          referenceCount: 1,
          children: freezeFreshList(<MarkdownBlockNode>[nextFn1Para]),
          span: _lineSpan(7, 7),
        );
        nextFn1 = attachHtmlRunAttachment(
          nextFn1,
          HtmlRunAttachment(runTree: nextRunTree),
        );
        nextFn1 = attachHtmlInheritedContext(nextFn1, defCtx);
        FootnoteDefinitionNode nextFn2 = createFrozenFootnoteDefinitionNode(
          blockId: 'nfnDef2',
          label: 'b',
          index: 2,
          referenceCount: 1,
          children: freezeFreshList(<MarkdownBlockNode>[
            nextFn2ParaKeep,
            nextFn2ParaEdit,
          ]),
          span: _lineSpan(8, 9),
        );
        nextFn2 = attachHtmlRunAttachment(
          nextFn2,
          HtmlRunAttachment(runTree: nextRunTree),
        );
        nextFn2 = attachHtmlInheritedContext(nextFn2, defCtx);
        FootnoteSectionNode nextNestedSec = createFrozenFootnoteSectionNode(
          blockId: 'nfnSec',
          definitions: freezeFreshList(<FootnoteDefinitionNode>[
            nextFn1,
            nextFn2,
          ]),
          span: _lineSpan(7, 9),
        );
        nextNestedSec = attachHtmlRunAttachment(
          nextNestedSec,
          HtmlRunAttachment(runTree: nextRunTree),
        );
        nextNestedSec = attachHtmlInheritedContext(nextNestedSec, secCtx);
        AlignedBlockNode nextContainer = createFrozenAlignedBlockNode(
          blockId: 'nrun',
          alignment: TableAlignment.left,
          children: freezeFreshList(<MarkdownBlockNode>[
            domChild0,
            domChild1,
            nextNestedSec,
          ]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: _lineSpan(1, 10),
        );
        nextContainer = attachHtmlRunAttachment(
          nextContainer,
          HtmlRunAttachment(
            runTree: nextRunTree,
            footnoteSectionPath: const <int>[2],
            partToPath: <({SourceSpan span, List<int> path})>[
              (span: _lineSpan(2, 2), path: const <int>[1]),
              (span: _lineSpan(5, 5), path: const <int>[0]),
            ],
          ),
        );

        final MarkdownDocument prevDoc = createFrozenDocument(
          source: 'prev',
          blocks: prevBlocks,
          footnotes: freezeFreshList(<FootnoteDefinitionNode>[fn1, fn2]),
          omittedFrom: null,
        );
        final MarkdownDocument nextDoc = createFrozenDocument(
          source: 'next',
          blocks: freezeFreshList(<MarkdownBlockNode>[nextContainer]),
          footnotes: freezeFreshList(<FootnoteDefinitionNode>[
            nextFn1,
            nextFn2,
          ]),
          omittedFrom: null,
        );
        final MarkdownDocument fullRec = reconcileBlockIds(prevDoc, nextDoc);
        final AlignedBlockNode fullOutContainer =
            fullRec.blocks.single as AlignedBlockNode;
        final FootnoteSectionNode fullOutSec =
            fullOutContainer.children[2] as FootnoteSectionNode;
        expect(fullOutContainer.blockId, 'run1');
        expect(
          identical(
            htmlRunAttachmentOf(fullOutContainer)?.runTree,
            nextRunTree,
          ),
          isTrue,
        );
        expect(fullOutSec.blockId, 'fnSec1');
        expect(
          identical(htmlRunAttachmentOf(fullOutSec)?.runTree, nextRunTree),
          isTrue,
        );
        expect(htmlInheritedContextOf(fullOutSec), equals(secCtx));
        expect(fullOutSec.definitions[0].blockId, 'fnDef1');
        expect(fullOutSec.definitions[0].children.single.blockId, 'fn1p');
        expect(
          identical(
            htmlRunAttachmentOf(fullOutSec.definitions[0])?.runTree,
            nextRunTree,
          ),
          isTrue,
        );
        expect(
          htmlInheritedContextOf(fullOutSec.definitions[0]),
          equals(defCtx),
        );
        expect(fullOutSec.definitions[1].blockId, 'fnDef2');
        expect(fullOutSec.definitions[1].children[0].blockId, 'fn2pKeep');
        expect(
          identical(
            htmlRunAttachmentOf(fullOutSec.definitions[1])?.runTree,
            nextRunTree,
          ),
          isTrue,
        );
        expect(
          htmlInheritedContextOf(fullOutSec.definitions[1]),
          equals(defCtx),
        );
        expect(
          identical(fullOutSec.definitions[0], fullRec.footnotes[0]),
          isTrue,
        );

        // Two-layer carry-over: no-run alias check (zero separate fold mask).
        final FallbackIdCarryOver plainCarry = FallbackIdCarryOver(
          prevBlocks: prevBlocks,
          prevLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          prevAbbreviations: const <String, String>{},
          prevFootnotes: <FootnoteDefinitionNode>[fn1, fn2],
          nextLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          nextAbbreviations: const <String, String>{},
          nextRawFootnotes: const <String, RawFootnoteDef>{},
          normStart: 0,
          normOldEnd: 0,
          normNewEnd: 0,
          oldWithinBudgets: true,
        );
        expect(
          identical(plainCarry.foldUsedPrevMask, plainCarry.usedPrevMask),
          isTrue,
        );
        expect(
          identical(plainCarry.foldCarriedTopMask, plainCarry.carriedTopMask),
          isTrue,
        );
        expect(plainCarry.prevFootnoteSection?.blockId, 'fnSec1');

        // Separate fold-view carry-over where Markdown layer had 2 blocks and
        // fold layer merged them into 1 container holding the nested section.
        final FallbackIdCarryOver foldCarry = FallbackIdCarryOver(
          prevBlocks: <MarkdownBlockNode>[domChild0, domChild1],
          prevFoldBlocks: prevBlocks,
          prevLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          prevAbbreviations: const <String, String>{},
          prevFootnotes: <FootnoteDefinitionNode>[fn1, fn2],
          nextLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          nextAbbreviations: const <String, String>{},
          nextRawFootnotes: const <String, RawFootnoteDef>{},
          normStart: 140,
          normOldEnd: 160,
          normNewEnd: 165,
          oldWithinBudgets: true,
        );
        foldCarry.foldUsedPrevMask[0] = 1;
        foldCarry.foldCarriedTopMask = Uint8List.fromList(<int>[1]);
        foldCarry.foldUncarriedTopCount = 0;
        foldCarry.carriedFootnoteSectionId = true;
        foldCarry.uncarriedFootnoteCount = 2;

        final ({
          List<MarkdownBlockNode> blocks,
          List<FootnoteDefinitionNode> footnotes,
          int nextIdGen,
        })
        fbRec = reconcileFallbackWindow(
          previous: prevDoc,
          nextBlocks: freezeFreshList(<MarkdownBlockNode>[nextContainer]),
          nextFootnotes: freezeFreshList(<FootnoteDefinitionNode>[
            nextFn1,
            nextFn2,
          ]),
          carry: foldCarry,
        );
        final AlignedBlockNode fbContainer =
            fbRec.blocks.single as AlignedBlockNode;
        final FootnoteSectionNode fbSection =
            fbContainer.children[2] as FootnoteSectionNode;
        expect(
          identical(htmlRunAttachmentOf(fbContainer)?.runTree, nextRunTree),
          isTrue,
        );
        expect(fbSection.blockId, 'nfnSec');
        expect(
          identical(htmlRunAttachmentOf(fbSection)?.runTree, nextRunTree),
          isTrue,
        );
        expect(fbSection.definitions[0].blockId, 'fnDef1');
        expect(fbSection.definitions[1].blockId, 'fnDef2');
        expect(fbSection.definitions[1].children[0].blockId, 'fn2pKeep');
        expect(
          identical(
            htmlRunAttachmentOf(fbSection.definitions[1])?.runTree,
            nextRunTree,
          ),
          isTrue,
        );
        expect(identical(fbSection.definitions[1], fbRec.footnotes[1]), isTrue);
        expect(htmlInheritedContextOf(fbSection), equals(secCtx));
        expect(
          htmlInheritedContextOf(fbSection.definitions[1]),
          equals(defCtx),
        );
        expect(fbContainer.children[0], equals(domChild0));
        expect(fbContainer.children[1], equals(domChild1));
      },
    );

    // Mutations: replace `carry.prevFoldBlocks` with `carry.prevBlocks` in
    // `reconcileFallbackWindow`; replace `foldUsedPrevMask` /
    // `foldCarriedTopMask` with their Markdown-view fields; delete the skip of
    // the second-pass footnote overwrite when the fold pass reconciles a
    // run-nested footnote section.
    test(
      'reconcileFallbackWindow with foldUncarriedTopCount > 0 avoids double-reconciling run-nested footnotes',
      () {
        List<String> collectAllIds(
          List<MarkdownBlockNode> blocks,
          List<FootnoteDefinitionNode> footnotes,
          int citedCount,
        ) {
          final List<String> ids = <String>[];
          void walk(List<MarkdownBlockNode> list) {
            for (int i = 0; i < list.length; i++) {
              ids.add(list[i].blockId);
              forEachChildBlockList(list[i], walk);
            }
          }

          walk(blocks);
          if (citedCount < footnotes.length) {
            walk(footnotes.sublist(citedCount));
          }
          return ids;
        }

        final Object prevTree = Object();
        final Object nextTree = Object();

        AlignedBlockNode buildRunContainer({
          required String containerId,
          required String sectionId,
          required List<FootnoteDefinitionNode> defs,
          required Object tree,
          int startLine = 1,
          int endLine = 10,
        }) {
          final ParagraphNode body = _para(
            '${containerId}_body',
            'run body',
            startLine: startLine,
            endLine: startLine,
          );
          FootnoteSectionNode sec = createFrozenFootnoteSectionNode(
            blockId: sectionId,
            definitions: freezeFreshList(defs),
            span: _lineSpan(endLine - 2, endLine),
          );
          sec = attachHtmlRunAttachment(sec, HtmlRunAttachment(runTree: tree));
          AlignedBlockNode box = createFrozenAlignedBlockNode(
            blockId: containerId,
            alignment: TableAlignment.left,
            children: freezeFreshList(<MarkdownBlockNode>[body, sec]),
            anchorId: null,
            scope: AlignedBlockScope.div,
            direction: HtmlDirection.none,
            span: _lineSpan(startLine, endLine),
          );
          box = attachHtmlRunAttachment(
            box,
            HtmlRunAttachment(
              runTree: tree,
              footnoteSectionPath: const <int>[1],
              partToPath: <({SourceSpan span, List<int> path})>[
                (span: _lineSpan(startLine, startLine), path: const <int>[0]),
              ],
            ),
          );
          return box;
        }

        // (a) Fewer fold blocks (1) than Markdown-view prevBlocks (3).
        final FootnoteDefinitionNode prevDefA1 =
            createFrozenFootnoteDefinitionNode(
              blockId: 'faDef1',
              label: 'a',
              index: 1,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('faP1', 'keep one', startLine: 8, endLine: 8),
              ]),
              span: _lineSpan(8, 8),
            );
        final FootnoteDefinitionNode prevDefA2 =
            createFrozenFootnoteDefinitionNode(
              blockId: 'faDef2',
              label: 'b',
              index: 2,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('faP2Keep', 'keep two', startLine: 9, endLine: 9),
                _para('faP2Edit', 'old two', startLine: 10, endLine: 10),
              ]),
              span: _lineSpan(9, 10),
            );
        final AlignedBlockNode prevRunA = buildRunContainer(
          containerId: 'runA',
          sectionId: 'fnSecA',
          defs: <FootnoteDefinitionNode>[prevDefA1, prevDefA2],
          tree: prevTree,
        );
        final FootnoteDefinitionNode nextDefA1 =
            createFrozenFootnoteDefinitionNode(
              blockId: 'nfaDef1',
              label: 'a',
              index: 1,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('nfaP1', 'keep one', startLine: 8, endLine: 8),
              ]),
              span: _lineSpan(8, 8),
            );
        final FootnoteDefinitionNode nextDefA2 =
            createFrozenFootnoteDefinitionNode(
              blockId: 'nfaDef2',
              label: 'b',
              index: 2,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('nfaP2Keep', 'keep two', startLine: 9, endLine: 9),
                _para('nfaP2Edit', 'new two', startLine: 10, endLine: 10),
                _para('nfaP2Add', 'added para', startLine: 11, endLine: 11),
              ]),
              span: _lineSpan(9, 11),
            );
        final AlignedBlockNode nextRunA = buildRunContainer(
          containerId: 'nrunA',
          sectionId: 'nfnSecA',
          defs: <FootnoteDefinitionNode>[nextDefA1, nextDefA2],
          tree: nextTree,
          endLine: 11,
        );
        final MarkdownDocument prevDocA = createFrozenDocument(
          source: 'prevA',
          blocks: freezeFreshList(<MarkdownBlockNode>[prevRunA]),
          footnotes: freezeFreshList(<FootnoteDefinitionNode>[
            prevDefA1,
            prevDefA2,
          ]),
          omittedFrom: null,
        );
        final FallbackIdCarryOver carryA = FallbackIdCarryOver(
          prevBlocks: <MarkdownBlockNode>[
            _para('mdA0', 'raw 0', startLine: 1, endLine: 1),
            _para('mdA1', 'raw 1', startLine: 2, endLine: 2),
            _para('mdA2', 'raw 2', startLine: 3, endLine: 3),
          ],
          prevFoldBlocks: <MarkdownBlockNode>[prevRunA],
          prevLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          prevAbbreviations: const <String, String>{},
          prevFootnotes: <FootnoteDefinitionNode>[prevDefA1, prevDefA2],
          nextLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          nextAbbreviations: const <String, String>{},
          nextRawFootnotes: const <String, RawFootnoteDef>{},
          normStart: 100,
          normOldEnd: 120,
          normNewEnd: 130,
          oldWithinBudgets: true,
        );
        // Set Markdown-view masks opposite to fold-view masks so using the
        // Markdown masks breaks reconciliation.
        carryA.usedPrevMask.fillRange(0, 3, 1);
        carryA.carriedTopMask = Uint8List.fromList(<int>[1]);
        carryA.foldUsedPrevMask[0] = 0;
        carryA.foldCarriedTopMask = Uint8List.fromList(<int>[0]);
        carryA.foldUncarriedTopCount = 1;
        carryA.carriedFootnoteSectionId = false;
        carryA.uncarriedFootnoteCount = 2;

        final ({
          List<MarkdownBlockNode> blocks,
          List<FootnoteDefinitionNode> footnotes,
          int nextIdGen,
        })
        recA = reconcileFallbackWindow(
          previous: prevDocA,
          nextBlocks: freezeFreshList(<MarkdownBlockNode>[nextRunA]),
          nextFootnotes: freezeFreshList(<FootnoteDefinitionNode>[
            nextDefA1,
            nextDefA2,
          ]),
          carry: carryA,
        );
        final AlignedBlockNode outRunA = recA.blocks.single as AlignedBlockNode;
        final FootnoteSectionNode outSecA =
            outRunA.children[1] as FootnoteSectionNode;
        expect(outRunA.blockId, 'runA');
        expect(outSecA.blockId, 'fnSecA');
        expect(outSecA.definitions[0].blockId, 'faDef1');
        expect(outSecA.definitions[1].blockId, 'faDef2');
        expect(outSecA.definitions[0].blockId, isNot(startsWith('inc')));
        expect(outSecA.definitions[1].blockId, isNot(startsWith('inc')));
        expect(identical(outSecA.definitions[0], recA.footnotes[0]), isTrue);
        expect(identical(outSecA.definitions[1], recA.footnotes[1]), isTrue);
        final List<String> idsA = collectAllIds(recA.blocks, recA.footnotes, 2);
        expect(idsA.toSet().length, idsA.length);

        // (b) More fold blocks (3) than Markdown-view prevBlocks (1).
        final ParagraphNode leadB = _para(
          'leadB',
          'lead',
          startLine: 1,
          endLine: 1,
        );
        final ParagraphNode midPrevB = _para(
          'midB',
          'mid',
          startLine: 2,
          endLine: 2,
        );
        final ParagraphNode midNextB = _para(
          'nmidB',
          'mid',
          startLine: 2,
          endLine: 2,
        );
        final AlignedBlockNode prevRunB = buildRunContainer(
          containerId: 'runB',
          sectionId: 'fnSecB',
          defs: <FootnoteDefinitionNode>[prevDefA1, prevDefA2],
          tree: prevTree,
          startLine: 3,
          endLine: 10,
        );
        final AlignedBlockNode nextRunB = buildRunContainer(
          containerId: 'nrunB',
          sectionId: 'nfnSecB',
          defs: <FootnoteDefinitionNode>[nextDefA1, nextDefA2],
          tree: nextTree,
          startLine: 3,
          endLine: 11,
        );
        final MarkdownDocument prevDocB = createFrozenDocument(
          source: 'prevB',
          blocks: freezeFreshList(<MarkdownBlockNode>[
            leadB,
            midPrevB,
            prevRunB,
          ]),
          footnotes: freezeFreshList(<FootnoteDefinitionNode>[
            prevDefA1,
            prevDefA2,
          ]),
          omittedFrom: null,
        );
        final FallbackIdCarryOver carryB = FallbackIdCarryOver(
          prevBlocks: <MarkdownBlockNode>[
            _para('mdOnly', 'single raw block', startLine: 1, endLine: 10),
          ],
          prevFoldBlocks: <MarkdownBlockNode>[leadB, midPrevB, prevRunB],
          prevLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          prevAbbreviations: const <String, String>{},
          prevFootnotes: <FootnoteDefinitionNode>[prevDefA1, prevDefA2],
          nextLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          nextAbbreviations: const <String, String>{},
          nextRawFootnotes: const <String, RawFootnoteDef>{},
          normStart: 20,
          normOldEnd: 120,
          normNewEnd: 130,
          oldWithinBudgets: true,
        );
        carryB.usedPrevMask[0] = 1;
        carryB.carriedTopMask = Uint8List.fromList(<int>[1, 1, 1]);
        carryB.foldUsedPrevMask[0] = 1;
        carryB.foldUsedPrevMask[1] = 0;
        carryB.foldUsedPrevMask[2] = 0;
        carryB.foldCarriedTopMask = Uint8List.fromList(<int>[1, 0, 0]);
        carryB.foldUncarriedTopCount = 2;
        carryB.carriedFootnoteSectionId = false;
        carryB.uncarriedFootnoteCount = 2;

        final ({
          List<MarkdownBlockNode> blocks,
          List<FootnoteDefinitionNode> footnotes,
          int nextIdGen,
        })
        recB = reconcileFallbackWindow(
          previous: prevDocB,
          nextBlocks: freezeFreshList(<MarkdownBlockNode>[
            leadB,
            midNextB,
            nextRunB,
          ]),
          nextFootnotes: freezeFreshList(<FootnoteDefinitionNode>[
            nextDefA1,
            nextDefA2,
          ]),
          carry: carryB,
        );
        final AlignedBlockNode outRunB = recB.blocks[2] as AlignedBlockNode;
        final FootnoteSectionNode outSecB =
            outRunB.children[1] as FootnoteSectionNode;
        expect(recB.blocks[1].blockId, 'midB');
        expect(outRunB.blockId, 'runB');
        expect(outSecB.blockId, 'fnSecB');
        expect(outSecB.definitions[0].blockId, 'faDef1');
        expect(outSecB.definitions[1].blockId, 'faDef2');
        expect(outSecB.definitions[0].blockId, isNot(startsWith('inc')));
        expect(outSecB.definitions[1].blockId, isNot(startsWith('inc')));
        expect(identical(outSecB.definitions[0], recB.footnotes[0]), isTrue);
        expect(identical(outSecB.definitions[1], recB.footnotes[1]), isTrue);
        final List<String> idsB = collectAllIds(recB.blocks, recB.footnotes, 2);
        expect(idsB.toSet().length, idsB.length);

        // (c) One-paragraph edited cited footnote plus an uncited footnote.
        final FootnoteDefinitionNode prevOnePara =
            createFrozenFootnoteDefinitionNode(
              blockId: 'oneDef',
              label: 'c',
              index: 1,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('onePara', 'original note', startLine: 8, endLine: 8),
              ]),
              span: _lineSpan(8, 8),
            );
        final FootnoteDefinitionNode prevUncited =
            createFrozenFootnoteDefinitionNode(
              blockId: 'uncDef',
              label: 'u',
              index: 0,
              referenceCount: 0,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('uncPara', 'unused note', startLine: 9, endLine: 9),
              ]),
              span: _lineSpan(9, 9),
            );
        final AlignedBlockNode prevRunC = buildRunContainer(
          containerId: 'runC',
          sectionId: 'fnSecC',
          defs: <FootnoteDefinitionNode>[prevOnePara],
          tree: prevTree,
        );
        final FootnoteDefinitionNode nextOnePara =
            createFrozenFootnoteDefinitionNode(
              blockId: 'noneDef',
              label: 'c',
              index: 1,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('nonePara', 'edited note', startLine: 8, endLine: 8),
              ]),
              span: _lineSpan(8, 8),
            );
        final FootnoteDefinitionNode nextUncited =
            createFrozenFootnoteDefinitionNode(
              blockId: 'nuncDef',
              label: 'u',
              index: 0,
              referenceCount: 0,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('nuncPara', 'unused note', startLine: 9, endLine: 9),
              ]),
              span: _lineSpan(9, 9),
            );
        final FootnoteDefinitionNode nextBrandNewUncited =
            createFrozenFootnoteDefinitionNode(
              blockId: 'nnewUnc',
              label: 'v',
              index: 0,
              referenceCount: 0,
              children: freezeFreshList(<MarkdownBlockNode>[
                _para('nnewUncP', 'brand new', startLine: 10, endLine: 10),
              ]),
              span: _lineSpan(10, 10),
            );
        final AlignedBlockNode nextRunC = buildRunContainer(
          containerId: 'nrunC',
          sectionId: 'nfnSecC',
          defs: <FootnoteDefinitionNode>[nextOnePara],
          tree: nextTree,
        );
        final MarkdownDocument prevDocC = createFrozenDocument(
          source: 'prevC',
          blocks: freezeFreshList(<MarkdownBlockNode>[prevRunC]),
          footnotes: freezeFreshList(<FootnoteDefinitionNode>[
            prevOnePara,
            prevUncited,
          ]),
          omittedFrom: null,
        );
        final FallbackIdCarryOver carryC = FallbackIdCarryOver(
          prevBlocks: <MarkdownBlockNode>[
            _para('mdC0', 'raw 0', startLine: 1, endLine: 1),
            _para('mdC1', 'raw 1', startLine: 2, endLine: 2),
          ],
          prevFoldBlocks: <MarkdownBlockNode>[prevRunC],
          prevLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          prevAbbreviations: const <String, String>{},
          prevFootnotes: <FootnoteDefinitionNode>[prevOnePara, prevUncited],
          nextLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          nextAbbreviations: const <String, String>{},
          nextRawFootnotes: const <String, RawFootnoteDef>{},
          normStart: 100,
          normOldEnd: 120,
          normNewEnd: 125,
          oldWithinBudgets: true,
        );
        carryC.usedPrevMask.fillRange(0, 2, 1);
        carryC.carriedTopMask = Uint8List.fromList(<int>[1]);
        carryC.foldUsedPrevMask[0] = 0;
        carryC.foldCarriedTopMask = Uint8List.fromList(<int>[0]);
        carryC.foldUncarriedTopCount = 1;
        carryC.carriedFootnoteSectionId = false;
        carryC.uncarriedFootnoteCount = 3;

        final ({
          List<MarkdownBlockNode> blocks,
          List<FootnoteDefinitionNode> footnotes,
          int nextIdGen,
        })
        recC = reconcileFallbackWindow(
          previous: prevDocC,
          nextBlocks: freezeFreshList(<MarkdownBlockNode>[nextRunC]),
          nextFootnotes: freezeFreshList(<FootnoteDefinitionNode>[
            nextOnePara,
            nextUncited,
            nextBrandNewUncited,
          ]),
          carry: carryC,
        );
        final AlignedBlockNode outRunC = recC.blocks.single as AlignedBlockNode;
        final FootnoteSectionNode outSecC =
            outRunC.children[1] as FootnoteSectionNode;
        expect(outRunC.blockId, 'runC');
        expect(outSecC.blockId, 'fnSecC');
        expect(outSecC.definitions.single.blockId, 'oneDef');
        expect(outSecC.definitions.single.blockId, isNot(startsWith('inc')));
        expect(outSecC.definitions.single.children.single.blockId, 'onePara');
        expect(
          identical(outSecC.definitions.single, recC.footnotes[0]),
          isTrue,
        );
        expect(recC.footnotes[1].blockId, 'uncDef');
        expect(recC.footnotes[2].blockId, startsWith('inc1-'));
        final List<String> idsC = collectAllIds(recC.blocks, recC.footnotes, 1);
        expect(idsC.toSet().length, idsC.length);
      },
    );

    // Mutations: remove the `fnCtx.findFirstInRange` check on the leading gap
    // (`line < firstStart`), inter-part gap (`line < entryStart`), or trailing
    // gap (`line > lastEnd`) in `_descendByRunAttachmentPartToPath` (each gap
    // stops at `[runContainer]` or snaps to the next part instead of redirecting
    // to the footnote definition).
    test(
      'partToPath redirects leading, inter-part, and trailing gaps to nested footnote definitions',
      () {
        final Object tree = Object();
        final ParagraphNode part0 = _para(
          'gp0',
          'part zero',
          startLine: 5,
          endLine: 5,
        );
        final ParagraphNode part1 = _para(
          'gp1',
          'part one',
          startLine: 9,
          endLine: 9,
        );
        final ParagraphNode fnLeadPara = _para(
          'gfnLeadP',
          'lead note',
          startLine: 3,
          endLine: 3,
        );
        final ParagraphNode fnMidPara = _para(
          'gfnMidP',
          'mid note',
          startLine: 7,
          endLine: 7,
        );
        final ParagraphNode fnTailPara = _para(
          'gfnTailP',
          'tail note',
          startLine: 11,
          endLine: 11,
        );
        final FootnoteDefinitionNode fnLead =
            createFrozenFootnoteDefinitionNode(
              blockId: 'gfnLead',
              label: 'l',
              index: 1,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[fnLeadPara]),
              span: _lineSpan(3, 3),
            );
        final FootnoteDefinitionNode fnMid = createFrozenFootnoteDefinitionNode(
          blockId: 'gfnMid',
          label: 'm',
          index: 2,
          referenceCount: 1,
          children: freezeFreshList(<MarkdownBlockNode>[fnMidPara]),
          span: _lineSpan(7, 7),
        );
        final FootnoteDefinitionNode fnTail =
            createFrozenFootnoteDefinitionNode(
              blockId: 'gfnTail',
              label: 't',
              index: 3,
              referenceCount: 1,
              children: freezeFreshList(<MarkdownBlockNode>[fnTailPara]),
              span: _lineSpan(11, 11),
            );
        final FootnoteSectionNode sec = createFrozenFootnoteSectionNode(
          blockId: 'gfnSec',
          definitions: freezeFreshList(<FootnoteDefinitionNode>[
            fnLead,
            fnMid,
            fnTail,
          ]),
          span: _lineSpan(3, 11),
        );
        AlignedBlockNode runBox = createFrozenAlignedBlockNode(
          blockId: 'grun',
          alignment: TableAlignment.left,
          children: freezeFreshList(<MarkdownBlockNode>[part0, part1, sec]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: _lineSpan(1, 12),
        );
        runBox = attachHtmlRunAttachment(
          runBox,
          HtmlRunAttachment(
            runTree: tree,
            footnoteSectionPath: const <int>[2],
            partToPath: <({SourceSpan span, List<int> path})>[
              (span: _lineSpan(5, 5), path: const <int>[0]),
              (span: _lineSpan(9, 9), path: const <int>[1]),
            ],
          ),
        );
        final List<MarkdownBlockNode> blocks = freezeFreshList(
          <MarkdownBlockNode>[runBox],
        );

        // Leading gap (line 2 < firstStart 5) redirects to fnLead (line 3).
        expect(resolveBlockPathAtLine(blocks, 2), <MarkdownBlockNode>[
          runBox,
          sec,
          fnLead,
          fnLeadPara,
        ]);
        // Inter-part gap (line 6 < entryStart 9) redirects to fnMid (line 7).
        expect(resolveBlockPathAtLine(blocks, 6), <MarkdownBlockNode>[
          runBox,
          sec,
          fnMid,
          fnMidPara,
        ]);
        // Trailing gap (line 10 > lastEnd 9) redirects to fnTail (line 11).
        expect(resolveBlockPathAtLine(blocks, 10), <MarkdownBlockNode>[
          runBox,
          sec,
          fnTail,
          fnTailPara,
        ]);
        // Trailing line after all footnote definitions stays on the container.
        expect(resolveBlockPathAtLine(blocks, 12), <MarkdownBlockNode>[runBox]);
      },
    );

    // Mutation: return `false` for `HtmlBlockNode` in
    // `FallbackIdCarryOver._blockCitesLabelOutside` (uncited footnote citing an
    // outside label inside a pre-resolved `HtmlBlockNode` leaves
    // `footnoteKeysUnchanged == true` and erroneously reuses `contentIdentity`).
    test(
      'FallbackIdCarryOver detects footnote labels cited inside pre-resolved HtmlBlockNode children',
      () {
        const String source = 'See [^b]\n\n[^a]: body\n';
        const MarkdownOptions opts = MarkdownOptions();
        final Phase1Result phase1 = parseBlocks(source, opts);
        final SourceSpan pSpan = phase1.blocks.first.span;
        final ParagraphNode prevPara = createFrozenParagraphNode(
          blockId: 'prev-p',
          children: freezeFreshList(<MarkdownInlineNode>[
            TextNode('See [^b]', span: pSpan),
          ]),
          span: pSpan,
        );
        final ParagraphNode refPara = createFrozenParagraphNode(
          blockId: 'htmlRefP',
          children: freezeFreshList(<MarkdownInlineNode>[
            FootnoteRefNode(label: 'b', index: 1, span: _lineSpan(3, 3)),
          ]),
          span: _lineSpan(3, 3),
        );
        final HtmlBlockNode htmlChild = createFrozenHtmlBlockNode(
          blockId: 'htmlCite',
          literal: '<p>[^b]</p>',
          span: _lineSpan(3, 3),
          literalMap: null,
          preResolved: ResolvedHtmlFragment(
            blocks: freezeFreshList(<MarkdownBlockNode>[refPara]),
            headingBindings: const <({HtmlElement element, List<int> path})>[],
            restOmitted: false,
          ),
        );
        final FootnoteDefinitionNode uncitedFn =
            createFrozenFootnoteDefinitionNode(
              blockId: 'prev-fn-a',
              label: 'a',
              index: 0,
              referenceCount: 0,
              children: freezeFreshList(<MarkdownBlockNode>[htmlChild]),
              span: _lineSpan(3, 3),
            );
        final FallbackIdCarryOver carry = FallbackIdCarryOver(
          prevBlocks: <MarkdownBlockNode>[prevPara],
          prevLinkDefinitions: const <String, MarkdownLinkDefinition>{},
          prevAbbreviations: const <String, String>{},
          prevFootnotes: <FootnoteDefinitionNode>[uncitedFn],
          nextLinkDefinitions: phase1.linkDefinitions,
          nextAbbreviations: phase1.abbreviations,
          nextRawFootnotes: phase1.footnoteDefinitions,
          normStart: pSpan.endOffset + 1,
          normOldEnd: source.length,
          normNewEnd: source.length,
          oldWithinBudgets: true,
        );
        expect(carry.footnoteKeysUnchanged, isFalse);

        final Phase2Result p2 = parseInlines(phase1, opts, idCarryOver: carry);
        expect(p2.blocks.single.blockId, 'prev-p');
        expect(
          identical(p2.blocks.single.contentIdentity, prevPara.contentIdentity),
          isFalse,
        );
      },
    );
  });

  group('recorded table facts and leaf-first walkers', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions github = MarkdownOptions.github();

    TableNode htmlTable(String html, {MarkdownOptions options = github}) =>
        (engine.parse(html, options: options).blocks.single as HtmlBlockNode)
                .resolvedBlocks
                .single
            as TableNode;

    // Mutation: give Markdown tables the unrecorded bit, as the public
    // constructor does (red: one scan per fact read).
    test('a Markdown table records no row span and no block, and its plain '
        'text scans nothing', () {
      final MarkdownDocument doc = engine.parse(
        '| a | b |\n|---|---|\n| 1 | 2 |\n|  | x |\n',
      );
      final TableNode table = doc.blocks.single as TableNode;
      final ((bool, bool, String, String), int) read = countTableFactScans(
        () => (
          tableHasRowspan(table),
          tableHoldsBlocks(table),
          table.toPlainText(),
          doc.toPlainText(),
        ),
      );
      expect(read.$1, (false, false, 'a\tb\n1\t2\n\tx', 'a\tb\n1\t2\n\tx'));
      expect(read.$2, 0);
    });

    // Mutations: drop `hasRowSpans` or `holdsBlocks` from the converter's
    // `createFrozenTableNode` call (red: the fact reads false, and the
    // build's assert that the facts match the cells fails); record them on
    // every HTML table (red: the plain table reads true).
    test('the HTML converter records a row span and a block cell, and a '
        'shifted or rebound copy keeps them', () {
      final TableNode spans = htmlTable(
        '<table>\n<tr><td rowspan="2">A</td><td>B</td></tr>\n'
        '<tr><td>C</td></tr>\n</table>\n',
      );
      final TableNode blocks = htmlTable(
        '<table>\n<tr><td><p>A</p></td><td>B</td></tr>\n</table>\n',
      );
      final TableNode captioned = htmlTable(
        '<table>\n<caption><p>Cap</p></caption>\n'
        '<tr><td>A</td></tr>\n</table>\n',
        options: github.copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
      );
      final TableNode plain = htmlTable(
        '<table>\n<tr><td>A</td><td>B</td></tr>\n</table>\n',
      );
      final (List<(bool, bool)>, int) facts = countTableFactScans(
        () => <(bool, bool)>[
          for (final TableNode t in <TableNode>[
            spans,
            blocks,
            captioned,
            plain,
            spans.shiftSpan(7, 1),
            blocks.shiftSpan(7, 1),
            rebindFrozenTable(spans, blockId: 'other', contentIdentity: null),
            rebindFrozenTable(
              blocks,
              headers: rawTableHeaders(blocks),
              rows: rawTableRows(blocks),
              captions: rawTableCaptions(blocks),
              contentIdentity: null,
            ),
          ])
            (tableHasRowspan(t), tableHoldsBlocks(t)),
        ],
      );
      expect(facts.$1, <(bool, bool)>[
        (true, false),
        (false, true),
        (false, true),
        (false, false),
        (true, false),
        (false, true),
        (true, false),
        (false, true),
      ]);
      expect(facts.$2, 0);
    });

    // Mutation: read the recorded bits on a table from the public
    // constructor (red: its row span and caption read false).
    test('a table from the public constructor scans its cells', () {
      const TableNode spans = TableNode(
        blockId: 't1',
        rows: <List<TableCellNode>>[
          <TableCellNode>[
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('A')],
              rowspan: 2,
            ),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
          ],
          <TableCellNode>[
            TableCellNode(),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('C')]),
          ],
        ],
      );
      final TableNode captioned = TableNode(
        blockId: 't2',
        rows: const <List<TableCellNode>>[
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
          ],
        ],
        captions: <List<MarkdownBlockNode>>[
          <MarkdownBlockNode>[_para('cap', 'Cap')],
        ],
      );
      final ((bool, bool, bool, String, String), int) read =
          countTableFactScans(
            () => (
              tableHasRowspan(spans),
              tableHoldsBlocks(spans),
              tableHoldsBlocks(captioned),
              spans.toPlainText(),
              captioned.toPlainText(),
            ),
          );
      expect(read.$1, (true, false, true, 'A\tB\nC', 'Cap\nA'));
      expect(read.$2, greaterThanOrEqualTo(3));
    });

    // Mutation: drop the `holdsChildBlockLists` test from any one walker
    // named below (red: that walker's visit count is above zero).
    test('every block walker skips leaves and inline-only tables without a '
        'child-list visit', () {
      final MarkdownDocument doc = engine.parse(
        '# Title\n\npara\n\n```\ncode\n```\n\n---\n\n'
        '| a | b |\n|---|---|\n| 1 | 2 |\n\n## End\n',
      );
      final List<MarkdownBlockNode> blocks = doc.blocks;
      final Map<String, Object? Function()> walkers =
          <String, Object? Function()>{
            'countTotalBlocks': () => countTotalBlocks(blocks),
            'containsHeadingInBlocks': () =>
                blocks.map(blockContainsHeading).toList(),
            'collectOutlineFromBlocks': () => collectOutlineFromBlocks(
              blocks,
              options: const MarkdownOptions(),
            ).length,
            'everyDocumentHeading': () => everyDocumentHeading(
              blocks,
              const <FootnoteDefinitionNode>[],
              (HeadingNode h) => true,
            ),
            'maxIdGenerationInBlock': () =>
                blocks.map(maxIdGenerationInBlock).toList(),
          };
      for (final MapEntry<String, Object? Function()> walker
          in walkers.entries) {
        final (Object?, int) run = countChildBlockListVisits(walker.value);
        expect(run.$2, 0, reason: walker.key);
      }
      expect(countTotalBlocks(blocks), 6);
      expect(
        collectOutlineFromBlocks(
          blocks,
          options: const MarkdownOptions(),
        ).map((MarkdownOutlineItem o) => o.text),
        <String>['Title', 'End'],
      );

      // A heading inside a block cell is still found, through one visit of
      // the table and one of its cell's paragraph-free list.
      final TableNode cellHeading = htmlTable(
        '<table>\n<tr><td><h3>Inner</h3></td><td>B</td></tr>\n</table>\n',
      );
      final (List<MarkdownOutlineItem>, int) outline =
          countChildBlockListVisits(
            () => collectOutlineFromBlocks(<MarkdownBlockNode>[
              cellHeading,
            ], options: const MarkdownOptions()),
          );
      expect(outline.$1.map((MarkdownOutlineItem o) => o.text), <String>[
        'Inner',
      ]);
      expect(outline.$2, 1);
      expect(blockContainsHeading(cellHeading), isTrue);
      expect(countTotalBlocks(<MarkdownBlockNode>[cellHeading]), 2);
    });
  });

  group('footnotes in runs', () {
    const MarkdownOptions github = MarkdownOptions.github();
    const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
    const String divFootnotes =
        '<div>\n\nText with a note.[^1]\n\nMore text.\n\n[^1]: The note.\n';
    const String alignFootnotes =
        '<div align="center">\n\nText with a note.[^1]\n\n'
        '[^1]: The note.\n';

    /// The incremental parse of [before] with [replace] in place of [find].
    ({
      IncrementalParseResult first,
      IncrementalParseResult edited,
      String after,
    })
    edit(String before, String find, String replace) {
      final int at = before.indexOf(find);
      expect(at, greaterThanOrEqualTo(0), reason: find);
      final String after = before.replaceFirst(find, replace);
      final IncrementalParseResult first = incremental.parseIncremental(
        before,
        options: github,
      );
      final IncrementalParseResult edited = incremental.parseIncremental(
        after,
        options: github,
        previousResult: first,
        edit: MarkdownTextEdit(
          startOffset: at,
          oldEndOffset: at + find.length,
          newEndOffset: at + replace.length,
        ),
      );
      return (first: first, edited: edited, after: after);
    }

    /// Expects [doc] to equal the full parse of [source] once that parse
    /// takes [doc]'s ids.
    void expectFullParse(MarkdownDocument doc, String source) {
      final MarkdownDocument full = const MarkdownEngine().parse(
        source,
        options: github,
      );
      expect(doc == reconcileBlockIds(doc, full), isTrue, reason: source);
      expect(doc.toHtml(), full.toHtml(), reason: source);
    }

    /// The fallback parse of [after], [before] edited in
    /// `[start, oldEnd)` to end at `newEnd`, with its carry-over, as the
    /// incremental parser's full reparse runs it.
    ({
      FallbackIdCarryOver carry,
      Phase2Result phase2,
      ({
        List<MarkdownBlockNode> blocks,
        List<FootnoteDefinitionNode> footnotes,
        int nextIdGen,
      })
      reconciled,
    })
    fallback(
      MarkdownDocument previous,
      String after,
      int start,
      int oldEnd,
      int newEnd,
    ) {
      final Phase1Result phase1 = parseBlocks(after, github);
      final FallbackIdCarryOver carry = FallbackIdCarryOver(
        prevBlocks: documentMarkdownLayer(previous),
        prevFoldBlocks: rawDocumentBlocks(previous),
        prevRunIndex: documentRunIndex(previous),
        prevLinkDefinitions: previous.linkDefinitions,
        prevAbbreviations: previous.abbreviations,
        prevFootnotes: previous.footnotes,
        nextLinkDefinitions: phase1.linkDefinitions,
        nextAbbreviations: phase1.abbreviations,
        nextRawFootnotes: phase1.footnoteDefinitions,
        normStart: start,
        normOldEnd: oldEnd,
        normNewEnd: newEnd,
        oldWithinBudgets: true,
      );
      final Phase2Result phase2 = parseInlines(
        phase1,
        github,
        idCarryOver: carry,
      );
      return (
        carry: carry,
        phase2: phase2,
        reconciled: reconcileFallbackWindow(
          previous: previous,
          nextBlocks: phase2.blocks,
          nextFootnotes: phase2.footnotes,
          carry: carry,
        ),
      );
    }

    // A section a run takes in is found through the last top-level node's
    // attachment, with the run's container on its path, and a line inside
    // a definition resolves through the container and the section. The
    // parts are searched in source order, so a definition written above
    // the text that cites it resolves too. Mutations: read `blocks.last`
    // only (red: no section); return the path without its containers
    // (red: no `div` on the path); search the parts in DOM order (red: the
    // definition above its citation resolves to the paragraph).
    test(
      'a section in a run is found, and its lines resolve through the run',
      () {
        for (final (String source, int noteLine) in <(String, int)>[
          (divFootnotes, 7),
          (alignFootnotes, 5),
          ('<div>\n\n[^1]: The note.\n\nText with a note.[^1]\n', 3),
        ]) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: github,
          );
          final AlignedBlockNode div = doc.blocks.single as AlignedBlockNode;
          final ({
            FootnoteSectionNode section,
            List<MarkdownBlockNode> containers,
          })?
          located = footnoteSectionOf(rawDocumentBlocks(doc));
          expect(located, isNotNull, reason: source);
          expect(located!.containers, <MarkdownBlockNode>[div], reason: source);
          expect(div.children.last, same(located.section), reason: source);
          final FootnoteDefinitionNode definition =
              located.section.definitions.single;
          expect(doc.blockPathAtLine(noteLine), <MarkdownBlockNode>[
            div,
            located.section,
            definition,
            definition.children.single,
          ], reason: source);
          final int textLine =
              source
                  .split('\n')
                  .indexWhere((String line) => line.startsWith('Text')) +
              1;
          expect(doc.blockPathAtLine(textLine), <MarkdownBlockNode>[
            div,
            div.children.first,
          ], reason: source);
        }
      },
    );

    // An edit in a run reparses in full with the window's ids: the nested
    // section is rebuilt with the cited definitions it holds, the div keeps
    // its other children, a sibling edited in the window included, and an
    // edit of one cited definition keeps the section's id and every
    // unchanged definition's id. Mutations: plan no section in
    // `_planChildBlocks` (red: the section takes a fresh id); route the
    // top-level counts through `footnoteSectionOf` (red: the div takes a
    // fresh id). Counting the cited definitions from `blocks.last` reddens
    // the window reconcile's own cases in the group above; through a parse
    // the document lists its section's definitions, so the count does not
    // show here. Starting the section splice from `nextBlocks` is
    // equivalent: a run node is never carried, so the rebuild along a path
    // runs only for a carried container, which the window left as it was.
    test('an edit in a run rebuilds the nested section with its ids', () {
      final ({
        IncrementalParseResult first,
        IncrementalParseResult edited,
        String after,
      })
      sibling = edit(divFootnotes, 'More text.', 'More text, edited.');
      final AlignedBlockNode before =
          sibling.first.document.blocks.single as AlignedBlockNode;
      final AlignedBlockNode after =
          sibling.edited.document.blocks.single as AlignedBlockNode;
      expect(after.blockId, before.blockId);
      expect(
        <String>[for (final MarkdownBlockNode b in after.children) b.blockId],
        <String>[for (final MarkdownBlockNode b in before.children) b.blockId],
      );
      expect(after.children[1].toPlainText(), 'More text, edited.');
      expect(
        footnoteSectionOf(
          rawDocumentBlocks(sibling.edited.document),
        )!.section.definitions.single.blockId,
        sibling.first.document.footnotes.single.blockId,
      );
      expectFullParse(sibling.edited.document, sibling.after);

      const String twoNotes =
          '<div>\n\nText[^1] and[^2].\n\nMore text.\n\n[^1]: One.\n\n'
          '[^2]: Two.\n';
      final ({
        IncrementalParseResult first,
        IncrementalParseResult edited,
        String after,
      })
      note = edit(twoNotes, 'One.', 'One, edited.');
      FootnoteSectionNode sectionOf(MarkdownDocument doc) =>
          footnoteSectionOf(rawDocumentBlocks(doc))!.section;
      final FootnoteSectionNode oldSection = sectionOf(note.first.document);
      final FootnoteSectionNode newSection = sectionOf(note.edited.document);
      expect(newSection.blockId, oldSection.blockId);
      expect(newSection.definitions, hasLength(2));
      expect(
        <String>[
          for (final FootnoteDefinitionNode d in newSection.definitions)
            d.blockId,
        ],
        <String>[
          for (final FootnoteDefinitionNode d in oldSection.definitions)
            d.blockId,
        ],
      );
      expect(newSection.definitions[0].toPlainText(), 'One, edited.');
      expect(
        newSection.definitions[1].children.single.blockId,
        oldSection.definitions[1].children.single.blockId,
      );
      expect(
        identical(
          newSection.definitions[1].contentIdentity,
          oldSection.definitions[1].contentIdentity,
        ),
        isTrue,
      );
      expect(
        <String>[
          for (final FootnoteDefinitionNode d in note.edited.document.footnotes)
            d.blockId,
        ],
        <String>[
          for (final FootnoteDefinitionNode d in newSection.definitions)
            d.blockId,
        ],
      );
      expectFullParse(note.edited.document, note.after);
    });

    // The fold view's top-level count takes the run's container as a
    // regular block: only a trailing section is left out of it.
    // Mutation: route the top-level counts through `footnoteSectionOf`
    // (red: the div is not counted).
    test('the fallback carry counts a run holding the section as a block', () {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        divFootnotes,
        options: github,
      );
      final FallbackIdCarryOver carry = fallback(
        doc,
        divFootnotes,
        0,
        0,
        0,
      ).carry;
      expect(carry.prevFoldNonFnCount, 1);
      expect(carry.prevNonFnCount, documentMarkdownLayer(doc).length - 1);
      expect(
        identical(
          carry.prevFootnoteSection,
          footnoteSectionOf(rawDocumentBlocks(doc))!.section,
        ),
        isTrue,
      );
    });

    // A fallback parse of a document with a footnote whose run gives more
    // fold nodes than Markdown blocks, and of one whose run gives fewer,
    // each equal the full parse; the window pairs each fold node with the
    // previous fold node, so the run's nodes keep their ids. Mutations:
    // index the fold layer with the Markdown-layer masks (red: a range
    // error or a lost id); read the previous Markdown blocks in
    // `reconcileFallbackWindow` (red: the run's node takes the id of the
    // Markdown layer's `<div>` block or a fresh one).
    test('a fallback over a run with more or fewer fold nodes than Markdown '
        'blocks keeps the run node ids', () {
      for (final (String source, String find, String replace)
          in <(String, String, String)>[
            (
              '<b>\n<details><summary>s</summary>d</details><p>x</p>\n\n'
                  'Text[^1].\n\n[^1]: n.\n',
              '<p>x',
              '<p>xy',
            ),
            (
              '<b>\n<details><summary>s</summary>d</details><p>x</p>\n\n'
                  'Text[^1].\n\n[^1]: n.\n',
              'Text',
              'Texts',
            ),
            (
              '<div>\n\na\n\nb\n\nc\n\n</div>\n\nText[^1].\n\n[^1]: n.\n',
              '\nb\n',
              '\nbb\n',
            ),
          ]) {
        final ({
          IncrementalParseResult first,
          IncrementalParseResult edited,
          String after,
        })
        result = edit(source, find, replace);
        final List<MarkdownBlockNode> before = result.first.document.blocks;
        final List<MarkdownBlockNode> after = result.edited.document.blocks;
        expect(
          documentMarkdownLayer(result.first.document).length,
          isNot(before.length),
          reason: source,
        );
        expect(
          <String>[for (final MarkdownBlockNode b in after) b.blockId],
          <String>[for (final MarkdownBlockNode b in before) b.blockId],
          reason: '$source: $find',
        );
        expect(after.first.runtimeType, before.first.runtimeType);
        expectFullParse(result.edited.document, result.after);
      }
    });

    // The carry reads the previous section from the fold view, where a run
    // took it in or rebuilt it with its context, so a fallback whose window
    // holds the run gives the rebuilt section the previous section's id and
    // allocates no fresh one. Mutation: find the previous section in the
    // Markdown layer (red: under the open `<b>`, the carry's section is the
    // Markdown layer's, not the public one).
    test(
      'the fallback carry reads the previous section from the fold view',
      () {
        List<String> blockIds(List<MarkdownBlockNode> blocks) => <String>[
          for (final MarkdownBlockNode block in blocks) ...<String>[
            block.blockId,
            for (final List<MarkdownBlockNode> children in childBlockListsOf(
              block,
            ))
              ...blockIds(children),
          ],
        ];
        for (final String source in <String>[
          divFootnotes,
          '<b>\n\nText with a note.[^1]\n\nMore text.\n\n[^1]: The note.\n',
        ]) {
          final MarkdownDocument previous = const MarkdownEngine().parse(
            source,
            options: github,
          );
          final FootnoteSectionNode public = footnoteSectionOf(
            previous.blocks,
          )!.section;
          final int at = source.indexOf('More');
          final String after = source.replaceFirst('More', 'Most');
          final FallbackIdCarryOver carry = fallback(
            previous,
            after,
            at,
            at + 4,
            at + 4,
          ).carry;
          expect(
            identical(carry.prevFootnoteSection, public),
            isTrue,
            reason: source,
          );
          final ({
            IncrementalParseResult first,
            IncrementalParseResult edited,
            String after,
          })
          result = edit(source, 'More', 'Most');
          final FootnoteSectionNode rebuilt = footnoteSectionOf(
            result.edited.document.blocks,
          )!.section;
          expect(rebuilt.blockId, public.blockId, reason: source);
          expect(
            blockIds(result.edited.document.blocks),
            blockIds(result.first.document.blocks),
            reason: source,
          );
          expectFullParse(result.edited.document, result.after);
        }
      },
    );

    // A run that wraps the footnote section rebuilds its definitions with
    // the run's context, and the document lists those definitions as its
    // cited footnotes, as a reconcile of the document with itself does.
    // Mutation: list the Markdown layer's definitions when the document is
    // created (red: the listed definition is not the section's, and the
    // document differs from its reconcile).
    test('a document lists the definitions its fold section holds', () {
      for (final String source in <String>[
        '<b>\n\nText[^1].\n\n[^1]: n.\n\n[^2]: unused.\n',
        divFootnotes,
      ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: github,
        );
        final FootnoteSectionNode section = footnoteSectionOf(
          doc.blocks,
        )!.section;
        expect(
          identical(doc.footnotes.first, section.definitions.single),
          isTrue,
          reason: source,
        );
        expect(
          doc ==
              reconcileBlockIds(
                doc,
                const MarkdownEngine().parse(source, options: github),
              ),
          isTrue,
          reason: source,
        );
      }
    });

    // A document built from reconciled blocks writes each fold node
    // outside every run back into its Markdown layer, so a second fallback
    // reads the window ids the first one gave. Mutation: skip the
    // write-back (red: the stored Markdown node is not the fold node).
    test('two fallback parses keep the window ids of the first', () {
      const String source = 'Before.\n\n<div>\n\nInside.\n\nAfter.\n';
      final ({
        IncrementalParseResult first,
        IncrementalParseResult edited,
        String after,
      })
      once = edit(source, 'Before.', 'New.\n\nBefore.');
      final MarkdownDocument doc = once.edited.document;
      final List<MarkdownBlockNode> layer = documentMarkdownLayer(doc);
      final String idAfterFirst = doc.blocks.first.blockId;
      expect(idAfterFirst, startsWith('inc'));
      for (int i = 0; i < 2; i++) {
        expect(identical(layer[i], doc.blocks[i]), isTrue, reason: '$i');
      }
      final int at = once.after.indexOf('Inside.');
      final String twice = once.after.replaceFirst('Inside.', 'Inside!');
      final IncrementalParseResult second = incremental.parseIncremental(
        twice,
        options: github,
        previousResult: once.edited,
        edit: MarkdownTextEdit(
          startOffset: at,
          oldEndOffset: at + 7,
          newEndOffset: at + 7,
        ),
      );
      expect(second.document.blocks.first.blockId, idAfterFirst);
      expectFullParse(second.document, twice);
    });

    // With no run, the fold view is the Markdown view: the carry's fold
    // fields are the Markdown fields themselves. Mutation: allocate the
    // fold-view masks when no run exists (red: the masks differ).
    test('a carry with no run keeps one view', () {
      const String source = 'Text[^1].\n\nMore.\n\n[^1]: n.\n';
      final MarkdownDocument previous = const MarkdownEngine().parse(
        source,
        options: github,
      );
      expect(documentRunIndex(previous).isEmpty, isTrue);
      final FallbackIdCarryOver carry = fallback(
        previous,
        source,
        0,
        0,
        0,
      ).carry;
      expect(identical(carry.prevFoldBlocks, carry.prevBlocks), isTrue);
      expect(identical(carry.foldUsedPrevMask, carry.usedPrevMask), isTrue);
      expect(identical(carry.foldCarriedTopMask, carry.carriedTopMask), isTrue);
      expect(carry.foldUncarriedTopCount, carry.uncarriedTopCount);
    });
  });

  group('run nodes through reconciliation and the slug recompute', () {
    const MarkdownOptions github = MarkdownOptions.github();
    MarkdownDocument parse(String source, [MarkdownOptions options = github]) =>
        const MarkdownEngine().parse(source, options: options);

    /// Expects [out], a node rebuilt to stand for [next], to carry [next]'s
    /// run attachment and inherited context and to hash as [next] does.
    void expectStandsFor(
      MarkdownBlockNode out,
      MarkdownBlockNode next,
      String why,
    ) {
      expect(htmlRunAttachmentOf(next), isNotNull, reason: why);
      expect(
        identical(htmlRunAttachmentOf(out), htmlRunAttachmentOf(next)),
        isTrue,
        reason: why,
      );
      expect(
        htmlInheritedContextOf(out),
        htmlInheritedContextOf(next),
        reason: why,
      );
      expect(out.contentHash, next.contentHash, reason: why);
    }

    /// [before] edited to [after] through `reconcileBlockIds`, the
    /// reconciled document and the parse of [after].
    ({MarkdownDocument reconciled, MarkdownDocument next}) reconcile(
      String before,
      String after, [
      MarkdownOptions options = github,
    ]) {
      final MarkdownDocument next = parse(after, options);
      return (
        reconciled: reconcileBlockIds(parse(before, options), next),
        next: next,
      );
    }

    // Each reconcile exit that rebuilds a node with a fresh identity
    // carries the run attachment and the inherited context of the node it
    // stands for: the list plan under a stray `<b>` (a), the item plan of
    // a nested list (b), the footnote definition and section plans (c),
    // and a list a budget-cut run took in, which keeps the rest (d). The
    // debug check after `reconcileBlockIds` is on in every case.
    // Mutations: carry only the attachment in `carryRunAttachment` (a, b,
    // c, d red: no context); skip the helper in
    // `_PendingListReconcile.materialize` (a, b, d red); write the context
    // only when the identities are equal (a, b, c, d red).
    test('reconcile plans carry a run node\'s attachment and context', () {
      // (a) The list plan.
      final ({MarkdownDocument reconciled, MarkdownDocument next}) list =
          reconcile(
            '<b>\n\n- one\n- two\n- three\n',
            '<b>\n\n- one\n- two!\n- three\n',
          );
      final ListNode nextList = list.next.blocks.single as ListNode;
      final ListNode outList = list.reconciled.blocks.single as ListNode;
      expect(identical(outList, nextList), isFalse);
      expectStandsFor(outList, nextList, 'list plan');
      expect(list.reconciled.toHtml(), list.next.toHtml());

      // (b) The item plan of a nested list.
      final ({MarkdownDocument reconciled, MarkdownDocument next}) item =
          reconcile(
            '<b>\n\n- one\n- two\n  - deep\n- three\n',
            '<b>\n\n- one\n- two\n  - deeper\n- three\n',
          );
      expectStandsFor(
        item.reconciled.blocks.single,
        item.next.blocks.single,
        'item plan',
      );
      expect(item.reconciled.toHtml(), item.next.toHtml());

      // (c) The footnote definition and section plans.
      final ({MarkdownDocument reconciled, MarkdownDocument next}) notes =
          reconcile(
            '<b>\n\nText[^1][^2].\n\n[^1]: one.\n\n[^2]: two.\n',
            '<b>\n\nText[^1][^2].\n\n[^1]: one!\n\n[^2]: two.\n',
          );
      final FootnoteSectionNode nextSection =
          notes.next.blocks.last as FootnoteSectionNode;
      final FootnoteSectionNode outSection =
          notes.reconciled.blocks.last as FootnoteSectionNode;
      expectStandsFor(outSection, nextSection, 'section plan');
      expect(
        htmlInheritedContextOf(outSection.definitions[0].children.single),
        htmlInheritedContextOf(nextSection.definitions[0].children.single),
      );
      expect(notes.reconciled.toHtml(), notes.next.toHtml());

      // (d) A list a budget-cut run took in keeps the rest.
      final MarkdownOptions cut = github.copyWith(
        budgets: const MarkdownBudgets(maxHtmlBlocks: 0),
      );
      final ({MarkdownDocument reconciled, MarkdownDocument next}) rest =
          reconcile(
            '<b>\n\n- x\n- y\n\n<p>a</p>\n',
            '<b>\n\n- x\n- y!\n\n<p>a</p>\n',
            cut,
          );
      final MarkdownBlockNode restList = rest.reconciled.blocks.single;
      expectStandsFor(restList, rest.next.blocks.single, 'rest');
      expect(restList.omissions.last.kind, MarkdownOmissionKind.htmlBlockRest);
      expect(
        'omitted'.allMatches(rest.reconciled.toHtml()).length,
        'omitted'.allMatches(rest.next.toHtml()).length,
      );
      expect(rest.reconciled.toHtml(), rest.next.toHtml());
    });

    /// The blocks of [source] after a heading `A`, their slugs recomputed,
    /// with the parse they came from and the parse with `# A` above them.
    ({
      List<MarkdownBlockNode> before,
      List<MarkdownBlockNode> recomputed,
      MarkdownDocument full,
    })
    renameAbove(String source) {
      final MarkdownDocument doc = parse(source);
      final MarkdownDocument full = parse('# A\n\n$source');
      final List<MarkdownBlockNode> recomputed = recomputeSlugsAndOutline(
        <MarkdownBlockNode>[full.blocks.first, ...doc.blocks],
        github,
      ).blocks.sublist(1);
      return (before: doc.blocks, recomputed: recomputed, full: full);
    }

    // A heading above a run renamed so the slug recompute rebuilds the
    // run's nodes: the HTML block a run maps (e), the aligned block of a
    // `<div>` across blank lines and the disclosure of a `<details>` across
    // blank lines (the container arms), a Markdown heading a stray `<b>`
    // takes in (the heading arm) and a GFM table whose cell holds a raw
    // `<h2>` (the table arm). Each rebuilt node is a new instance that
    // keeps its attachment and context, and its slug and export are a full
    // parse's. The debug check after the recompute is on in every case.
    // Mutations: skip `carryRunAttachment` in the recompute (red, every
    // case, through the debug check); skip it in the container arms (red:
    // the div and details cases); skip it in the heading arm (red: the
    // heading case); write a run's Markdown parts as the tree recorded them
    // when folded (red: the export keeps the slug `a`).
    test('the slug recompute carries a run node\'s attachment and context', () {
      for (final String source in <String>[
        '<b>\n\n<h2>A</h2>\n',
        '<div>\n\n## A\n\n2\n\n</div>\n',
        '<b>\n<div>\n\n## A\n\n2\n\n</div>\n',
        '<details><summary>s</summary>\n\n## A\n\n</details>\n',
        '<b>\n\n## A\n\n</b>\n',
        '| x |\n| - |\n| <h2>A</h2> |\n',
      ]) {
        final ({
          List<MarkdownBlockNode> before,
          List<MarkdownBlockNode> recomputed,
          MarkdownDocument full,
        })
        renamed = renameAbove(source);
        final MarkdownBlockNode old = renamed.before.first;
        final MarkdownBlockNode rebuilt = renamed.recomputed.first;
        expect(identical(rebuilt, old), isFalse, reason: source);
        expect(htmlRunAttachmentOf(old), isNotNull, reason: source);
        expect(
          identical(htmlRunAttachmentOf(rebuilt), htmlRunAttachmentOf(old)),
          isTrue,
          reason: source,
        );
        expect(
          htmlInheritedContextOf(rebuilt),
          htmlInheritedContextOf(old),
          reason: source,
        );
        expect(
          createFrozenDocument(
            options: github,
            blocks: <MarkdownBlockNode>[
              renamed.full.blocks.first,
              ...renamed.recomputed,
            ],
            omittedFrom: null,
          ).toHtml(),
          renamed.full.toHtml(),
          reason: source,
        );
      }
    });
  });
}
