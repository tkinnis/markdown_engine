import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        BoxParentData,
        ContainerBoxParentData,
        ContainerLayer,
        PaintingContext,
        RenderParagraph,
        SemanticsNode;
import 'package:flutter/semantics.dart' show SemanticsData, SemanticsRole;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        DetailsBlockNode,
        HeadingNode,
        ParagraphNode,
        TableCellNode,
        TableNode,
        TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_selection.dart'
    show blockNeedsOwnSelectionContainer;
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show BuiltInMermaidDiagram;
import 'package:markdown_engine_flutter/src/controller.dart'
    show findAnchorBlockPath;
import 'package:markdown_engine_flutter/src/design_values.dart'
    show bodyRunFontWeight, tableHeaderFontWeight;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, RenderHorizontalOverflowBox, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show MarkdownListBullet;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show
        MarkdownTable,
        MarkdownTableCell,
        MarkdownTableUnit,
        RenderMarkdownTable,
        RenderMarkdownTableUnit;

typedef _Line = ({Offset p1, Offset p2});
typedef _PaintedRect = ({Rect rect, Color color});

final class _LineSpyCanvas implements Canvas {
  final List<_Line> lines = <_Line>[];
  final List<_PaintedRect> rects = <_PaintedRect>[];

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    lines.add((p1: p1, p2: p2));
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    if (paint.style == PaintingStyle.fill) {
      rects.add((rect: rect, color: paint.color));
    }
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 4000.0, 4000.0);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _LineSpyPaintingContext extends PaintingContext {
  _LineSpyPaintingContext(this._canvas, Rect bounds)
    : super(ContainerLayer(), bounds);

  final _LineSpyCanvas _canvas;

  @override
  Canvas get canvas => _canvas;

  @override
  void paintChild(RenderObject child, Offset offset) {}
}

({List<_Line> lines, List<_PaintedRect> rects}) _recordPaintedTable(
  RenderBox box,
) {
  final _LineSpyCanvas canvas = _LineSpyCanvas();
  final _LineSpyPaintingContext ctx = _LineSpyPaintingContext(
    canvas,
    Offset.zero & box.size,
  );
  box.paint(ctx, Offset.zero);
  return (lines: canvas.lines, rects: canvas.rects);
}

List<_Line> _recordBorderLines(RenderBox box) => _recordPaintedTable(box).lines;

TextStyle _textStyleFor(WidgetTester tester, String text) {
  final Finder finder = find.text(text);
  expect(finder, findsOneWidget, reason: 'Expected single text "$text"');
  final RenderObject ro = tester.renderObject(finder);
  final InlineSpan rootSpan = switch (ro) {
    RenderMarkdownParagraph() => ro.paintedText,
    RenderParagraph() => ro.text,
    _ => throw StateError('Unexpected render object ${ro.runtimeType}'),
  };
  TextStyle? matched;
  void walk(InlineSpan span, TextStyle inherited) {
    if (span is! TextSpan) {
      return;
    }
    final TextStyle merged = inherited.merge(span.style);
    if (span.text == text) {
      matched = merged;
    }
    for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
      walk(child, merged);
    }
  }

  walk(rootSpan, const TextStyle());
  expect(matched, isNotNull, reason: 'No TextSpan matched "$text"');
  return matched!;
}

List<SemanticsNode> _semanticsChildren(SemanticsNode node) {
  final List<SemanticsNode> children = <SemanticsNode>[];
  node.visitChildren((SemanticsNode child) {
    children.add(child);
    return true;
  });
  return children;
}

Future<void> _settle(WidgetTester tester, {int frames = 6}) async {
  for (int i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  group('RenderMarkdownTable rowspan layout, borders, and semantics', () {
    const Color borderColor = Color(0xFF94A3B8);

    testWidgets(
      'two-pass rowspan distribution spreads tall spanning excess equally and '
      'matches intrinsic heights and dry layout',
      (WidgetTester tester) async {
        // Mutation: omit Pass 2 excess distribution or compute intrinsics /
        // dry layout without _distributeRowHeights (rowHeights stays [20, 20]
        // or intrinsics disagree with size.height, red).
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 2,
                rowCount: 2,
                hasHeaderRow: false,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderColor,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: null,
                stripeBackground: null,
                cells: const <MarkdownTableCell>[
                  MarkdownTableCell(
                    row: 0,
                    column: 0,
                    colspan: 1,
                    rowspan: 2,
                    child: SizedBox(width: 80.0, height: 120.0),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 80.0, height: 20.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 80.0, height: 20.0),
                  ),
                ],
              ),
            ),
          ),
        );

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(renderTable.debugRowHeights, hasLength(2));
        expect(renderTable.debugRowHeights[0], closeTo(60.0, 0.01));
        expect(renderTable.debugRowHeights[1], closeTo(60.0, 0.01));
        expect(renderTable.debugRowTops[0], closeTo(0.0, 0.01));
        expect(renderTable.debugRowTops[1], closeTo(60.0, 0.01));
        expect(renderTable.size.height, closeTo(120.0, 0.01));
        expect(renderTable.getMinIntrinsicHeight(400.0), closeTo(120.0, 0.01));
        expect(renderTable.getMaxIntrinsicHeight(400.0), closeTo(120.0, 0.01));
        const BoxConstraints dryCap = BoxConstraints(maxWidth: 400.0);
        final Size dry = renderTable.getDryLayout(dryCap);
        expect(dry.height, closeTo(120.0, 0.01));
        expect(renderTable.debugHasInteriorHorizontalBorder(0, 0), isFalse);
        expect(renderTable.debugHasInteriorHorizontalBorder(0, 1), isTrue);
      },
    );

    testWidgets(
      'overlapping rowspan=2 and rowspan=3 distribute single-row heights first '
      'and spanning excess smallest-span-first',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Distribute rowspan > 1 before rowspan == 1 (rows become
        //     [65, 65, 20] instead of [58.33, 58.33, 33.33], red).
        // (b) Sort spanning cells largest-span-first instead of
        //     smallest-span-first (rows become [50, 50, 50], red).
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 3,
                rowCount: 3,
                hasHeaderRow: false,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderColor,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: null,
                stripeBackground: null,
                cells: const <MarkdownTableCell>[
                  // Place rowspan=3 before rowspan=2 in child order so sorting
                  // by span ascending is exercised directly.
                  MarkdownTableCell(
                    row: 0,
                    column: 0,
                    colspan: 1,
                    rowspan: 3,
                    child: SizedBox(width: 60.0, height: 150.0),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 1,
                    colspan: 1,
                    rowspan: 2,
                    child: SizedBox(width: 60.0, height: 90.0),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 2,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 20.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 2,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 20.0),
                  ),
                  MarkdownTableCell(
                    row: 2,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 20.0),
                  ),
                  MarkdownTableCell(
                    row: 2,
                    column: 2,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 20.0),
                  ),
                ],
              ),
            ),
          ),
        );

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final double expectedTopTwo = 45.0 + 40.0 / 3.0;
        final double expectedBottom = 20.0 + 40.0 / 3.0;
        expect(renderTable.debugRowHeights, hasLength(3));
        expect(renderTable.debugRowHeights[0], closeTo(expectedTopTwo, 0.01));
        expect(renderTable.debugRowHeights[1], closeTo(expectedTopTwo, 0.01));
        expect(renderTable.debugRowHeights[2], closeTo(expectedBottom, 0.01));
        expect(renderTable.size.height, closeTo(150.0, 0.01));
        expect(renderTable.getMinIntrinsicHeight(400.0), closeTo(150.0, 0.01));
        expect(renderTable.getMaxIntrinsicHeight(400.0), closeTo(150.0, 0.01));
        const BoxConstraints dryCap = BoxConstraints(maxWidth: 400.0);
        final Size dry = renderTable.getDryLayout(dryCap);
        expect(dry.height, closeTo(150.0, 0.01));
      },
    );

    testWidgets(
      'combined rowspan=2 colspan=2 cell omits interior vertical and horizontal '
      'borders across all spanned rows and mirrors columns in RTL',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Mark _skipVerticalBorder only on starting row (vertical divider
        //     cuts through the 2x2 cell in row 1, red).
        // (b) Paint full-width horizontal divider lines across spanned columns
        //     (horizontal line cuts through the 2x2 cell, red).
        for (final TextDirection dir in const <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            Directionality(
              textDirection: dir,
              child: Align(
                alignment: Alignment.topLeft,
                child: MarkdownTable(
                  columnCount: 3,
                  rowCount: 2,
                  hasHeaderRow: false,
                  textDirection: dir,
                  minColumnWidth: 24.0,
                  borderColor: borderColor,
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: null,
                  stripeBackground: null,
                  cells: const <MarkdownTableCell>[
                    MarkdownTableCell(
                      row: 0,
                      column: 0,
                      colspan: 2,
                      rowspan: 2,
                      child: SizedBox(width: 160.0, height: 80.0),
                    ),
                    MarkdownTableCell(
                      row: 0,
                      column: 2,
                      colspan: 1,
                      rowspan: 1,
                      child: SizedBox(width: 60.0, height: 30.0),
                    ),
                    MarkdownTableCell(
                      row: 1,
                      column: 2,
                      colspan: 1,
                      rowspan: 1,
                      child: SizedBox(width: 60.0, height: 50.0),
                    ),
                  ],
                ),
              ),
            ),
          );

          final RenderMarkdownTable renderTable = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
          const List<double> expectedWidths = <double>[80.0, 80.0, 60.0];
          expect(renderTable.debugColumnWidths, expectedWidths);
          expect(renderTable.debugRowHeights, const <double>[30.0, 50.0]);
          expect(renderTable.size, const Size(220.0, 80.0));

          // Interior vertical divider between col 0 and col 1 is skipped in
          // both row 0 and row 1.
          expect(renderTable.debugHasInteriorVerticalBorder(0, 0), isFalse);
          expect(renderTable.debugHasInteriorVerticalBorder(1, 0), isFalse);
          expect(renderTable.debugHasInteriorVerticalBorder(0, 1), isTrue);
          expect(renderTable.debugHasInteriorVerticalBorder(1, 1), isTrue);

          // Interior horizontal divider between row 0 and row 1 is skipped
          // across columns 0 and 1, drawn only across column 2.
          expect(renderTable.debugHasInteriorHorizontalBorder(0, 0), isFalse);
          expect(renderTable.debugHasInteriorHorizontalBorder(0, 1), isFalse);
          expect(renderTable.debugHasInteriorHorizontalBorder(0, 2), isTrue);

          // First child (2x2 cell at col 0) sits on the start edge (x=0 in LTR,
          // mirrored to right edge x=60 in RTL).
          final RenderBox firstCell = renderTable.firstChild!;
          final BoxParentData firstPd = firstCell.parentData! as BoxParentData;
          expect(
            firstPd.offset.dx,
            closeTo(dir == TextDirection.ltr ? 0.0 : 60.0, 0.01),
            reason: '2x2 cell x placement in $dir',
          );
          expect(firstPd.offset.dy, closeTo(0.0, 0.01));

          final List<_Line> lines = _recordBorderLines(renderTable);
          final List<_Line> horizAtRow1 = lines
              .where(
                (_Line l) =>
                    (l.p1.dy - 30.0).abs() < 0.5 &&
                    (l.p2.dy - 30.0).abs() < 0.5,
              )
              .toList();
          expect(horizAtRow1, hasLength(1), reason: 'horizontal segments $dir');
          final double hMin = math.min(
            horizAtRow1.single.p1.dx,
            horizAtRow1.single.p2.dx,
          );
          final double hMax = math.max(
            horizAtRow1.single.p1.dx,
            horizAtRow1.single.p2.dx,
          );
          if (dir == TextDirection.ltr) {
            expect(hMin, closeTo(160.0, 0.01));
            expect(hMax, closeTo(220.0, 0.01));
          } else {
            expect(hMin, closeTo(0.0, 0.01));
            expect(hMax, closeTo(60.0, 0.01));
          }

          // Vertical divider inside the 2x2 cell (between col 0 and col 1:
          // x=80 in LTR, x=140 in RTL) must not be painted at all.
          final double skippedVertX = dir == TextDirection.ltr ? 80.0 : 140.0;
          expect(
            lines.where(
              (_Line l) =>
                  (l.p1.dx - skippedVertX).abs() < 0.5 &&
                  (l.p2.dx - skippedVertX).abs() < 0.5,
            ),
            isEmpty,
            reason: 'no vertical divider inside 2x2 cell in $dir',
          );

          // Vertical divider between col 1 and col 2 (x=160 LTR, x=60 RTL) is
          // drawn for both row 0 and row 1.
          final double drawnVertX = dir == TextDirection.ltr ? 160.0 : 60.0;
          expect(
            lines.where(
              (_Line l) =>
                  (l.p1.dx - drawnVertX).abs() < 0.5 &&
                  (l.p2.dx - drawnVertX).abs() < 0.5,
            ),
            hasLength(2),
            reason: 'vertical divider outside 2x2 cell in $dir',
          );
        }
      },
    );

    testWidgets(
      'rowspan=0 in tbody spans to the end of tbody and stops before tfoot',
      (WidgetTester tester) async {
        const String html =
            '<table>\n'
            '  <thead><tr><th>H1</th><th>H2</th></tr></thead>\n'
            '  <tbody>\n'
            '    <tr><td rowspan="0">Body span</td><td>B1</td></tr>\n'
            '    <tr><td>B2</td></tr>\n'
            '  </tbody>\n'
            '  <tfoot>\n'
            '    <tr><td>Foot 1</td><td>Foot 2</td></tr>\n'
            '  </tfoot>\n'
            '</table>\n';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                html,
                options: MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(renderTable.rowCount, 4);
        expect(renderTable.columnCount, 2);

        // Between tbody row 0 (row 1) and tbody row 1 (row 2): col 0 is spanned.
        expect(renderTable.debugHasInteriorHorizontalBorder(1, 0), isFalse);
        expect(renderTable.debugHasInteriorHorizontalBorder(1, 1), isTrue);

        // Between tbody row 1 (row 2) and tfoot row (row 3): span stops at tbody.
        expect(renderTable.debugHasInteriorHorizontalBorder(2, 0), isTrue);
        expect(renderTable.debugHasInteriorHorizontalBorder(2, 1), isTrue);

        expect(find.text('Body span'), findsOneWidget);
        expect(find.text('B1'), findsOneWidget);
        expect(find.text('B2'), findsOneWidget);
        expect(find.text('Foot 1'), findsOneWidget);
        expect(find.text('Foot 2'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Foot 1')).dy,
          greaterThan(tester.getBottomLeft(find.text('Body span')).dy),
        );
        expect(
          tester.getTopLeft(find.text('Foot 1')).dx,
          lessThan(tester.getTopLeft(find.text('Foot 2')).dx),
        );
      },
    );

    testWidgets(
      'semantics tree groups rowspan and colspan cells under table, row, '
      'columnHeader, and cell roles in LTR and RTL',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        try {
          const String html =
              '<table>\n'
              '  <thead><tr><th>H1</th><th>H2</th><th>H3</th></tr></thead>\n'
              '  <tbody>\n'
              '    <tr><td rowspan="2" colspan="2">Span 2x2</td>'
              '<td>R0C2</td></tr>\n'
              '    <tr><td>R1C2</td></tr>\n'
              '  </tbody>\n'
              '</table>\n';

          for (final TextDirection dir in const <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: Directionality(
                    textDirection: dir,
                    child: MarkdownView(
                      html,
                      key: ValueKey<TextDirection>(dir),
                      options: const MarkdownOptions.github(),
                      selectable: false,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final Finder tableFinder = find.byType(MarkdownTable);
            final SemanticsNode tableSem = tester.getSemantics(tableFinder);
            expect(
              tableSem.getSemanticsData().role,
              SemanticsRole.table,
              reason: 'table role in $dir',
            );
            final List<SemanticsNode> rows = _semanticsChildren(tableSem);
            expect(rows, hasLength(3), reason: '3 row nodes in $dir');
            for (int r = 0; r < rows.length; r++) {
              expect(
                rows[r].getSemanticsData().role,
                SemanticsRole.row,
                reason: 'row $r role in $dir',
              );
            }
            final List<SemanticsNode> headerCells = _semanticsChildren(rows[0]);
            expect(headerCells, hasLength(3));
            for (final SemanticsNode cell in headerCells) {
              expect(cell.getSemanticsData().role, SemanticsRole.columnHeader);
            }

            final List<SemanticsNode> bodyRow0Cells = _semanticsChildren(
              rows[1],
            );
            expect(bodyRow0Cells, hasLength(2));
            for (final SemanticsNode cell in bodyRow0Cells) {
              final SemanticsData data = cell.getSemanticsData();
              expect(data.role, SemanticsRole.cell);
            }

            final List<SemanticsNode> bodyRow1Cells = _semanticsChildren(
              rows[2],
            );
            expect(bodyRow1Cells, hasLength(1));
            final SemanticsNode lastCell = bodyRow1Cells.single;
            expect(lastCell.getSemanticsData().role, SemanticsRole.cell);
          }
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'short rowspan=2 cell centres vertically within the combined slot height',
      (WidgetTester tester) async {
        // Mutation: use rowHeights[row] instead of
        // _sumRange(rowHeights, row, effRowspan) for slotH in
        // RenderMarkdownTable.performLayout (short cell dy becomes 20 instead
        // of 50, red).
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 2,
                rowCount: 2,
                hasHeaderRow: false,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderColor,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: null,
                stripeBackground: null,
                cells: const <MarkdownTableCell>[
                  MarkdownTableCell(
                    row: 0,
                    column: 0,
                    colspan: 1,
                    rowspan: 2,
                    child: SizedBox(width: 80.0, height: 20.0),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 80.0, height: 60.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 80.0, height: 60.0),
                  ),
                ],
              ),
            ),
          ),
        );

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(renderTable.debugRowHeights, hasLength(2));
        expect(renderTable.debugRowHeights[0], closeTo(60.0, 0.01));
        expect(renderTable.debugRowHeights[1], closeTo(60.0, 0.01));
        expect(renderTable.size.height, closeTo(120.0, 0.01));

        final RenderBox shortSpanCell = renderTable.firstChild!;
        final BoxParentData pd = shortSpanCell.parentData! as BoxParentData;
        expect(pd.offset.dy, closeTo(50.0, 0.01));
      },
    );

    testWidgets(
      'overlapping equal-span rowspan=2 cells break ties in child order',
      (WidgetTester tester) async {
        // Two-pass arithmetic over [10, 10, 10] single-row heights:
        // Child order:
        //   1. rows 0..1 (height 100): excess = 100 - 20 = 80 (+40 each) -> [50, 50, 10]
        //   2. rows 1..2 (height 120): excess = 120 - 60 = 60 (+30 each) -> [50, 80, 40]
        //      table height = 170.
        // Reversed order (mutation: b.order.compareTo(a.order) in
        // _distributeRowHeights):
        //   1. rows 1..2 (height 120): excess = 120 - 20 = 100 (+50 each) -> [10, 60, 60]
        //   2. rows 0..1 (height 100): excess = 100 - 70 = 30 (+15 each) -> [25, 75, 60]
        //      table height = 160 (red).
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 3,
                rowCount: 3,
                hasHeaderRow: false,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderColor,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: null,
                stripeBackground: null,
                cells: const <MarkdownTableCell>[
                  MarkdownTableCell(
                    row: 0,
                    column: 0,
                    colspan: 1,
                    rowspan: 2,
                    child: SizedBox(width: 60.0, height: 100.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 1,
                    colspan: 1,
                    rowspan: 2,
                    child: SizedBox(width: 60.0, height: 120.0),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 2,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 10.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 2,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 10.0),
                  ),
                  MarkdownTableCell(
                    row: 2,
                    column: 2,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 10.0),
                  ),
                ],
              ),
            ),
          ),
        );

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(renderTable.debugRowHeights, hasLength(3));
        expect(renderTable.debugRowHeights[0], closeTo(50.0, 0.01));
        expect(renderTable.debugRowHeights[1], closeTo(80.0, 0.01));
        expect(renderTable.debugRowHeights[2], closeTo(40.0, 0.01));
        expect(renderTable.size.height, closeTo(170.0, 0.01));
        expect(renderTable.getMinIntrinsicHeight(400.0), closeTo(170.0, 0.01));
        expect(renderTable.getMaxIntrinsicHeight(400.0), closeTo(170.0, 0.01));
        const BoxConstraints dryCap = BoxConstraints(maxWidth: 400.0);
        expect(renderTable.getDryLayout(dryCap).height, closeTo(170.0, 0.01));
      },
    );

    testWidgets(
      'rowspan overshoot clamps to remaining rows in RenderMarkdownTable and '
      'HTML tables',
      (WidgetTester tester) async {
        // Mutation: remove .clamp(1, _rowCount - row) on effective rowspan in
        // table_span_layout.dart (throws RangeError when row + rowspan exceeds
        // rowCount, red).
        const Color stripeColor = Color(0xFFF1F5F9);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 2,
                rowCount: 3,
                hasHeaderRow: false,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderColor,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: null,
                stripeBackground: stripeColor,
                cells: const <MarkdownTableCell>[
                  MarkdownTableCell(
                    row: 0,
                    column: 0,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 30.0),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 30.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 0,
                    colspan: 1,
                    rowspan: 5,
                    child: SizedBox(width: 60.0, height: 20.0),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 30.0),
                  ),
                  MarkdownTableCell(
                    row: 2,
                    column: 1,
                    colspan: 1,
                    rowspan: 1,
                    child: SizedBox(width: 60.0, height: 30.0),
                  ),
                ],
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(renderTable.debugRowHeights, const <double>[30.0, 30.0, 30.0]);
        expect(renderTable.size.height, closeTo(90.0, 0.01));
        expect(renderTable.getMinIntrinsicHeight(400.0), closeTo(90.0, 0.01));
        const BoxConstraints dryCap = BoxConstraints(maxWidth: 400.0);
        expect(renderTable.getDryLayout(dryCap).height, closeTo(90.0, 0.01));
        expect(renderTable.debugHasInteriorHorizontalBorder(0, 0), isTrue);
        expect(renderTable.debugHasInteriorHorizontalBorder(1, 0), isFalse);
        expect(renderTable.debugHasInteriorHorizontalBorder(1, 1), isTrue);

        // Cell at (row: 1, col: 0) clamps to rows 1..2 (slot height 60):
        // dy = rowTops[1] (30) + (60 - 20) * 0.5 = 50.
        RenderBox nextBox(RenderBox box) {
          final ContainerBoxParentData<RenderBox> data =
              box.parentData! as ContainerBoxParentData<RenderBox>;
          return data.nextSibling!;
        }

        final RenderBox row0Col1 = nextBox(renderTable.firstChild!);
        final RenderBox overshootCell = nextBox(row0Col1);
        final BoxParentData overshootPd =
            overshootCell.parentData! as BoxParentData;
        expect(overshootPd.offset.dy, closeTo(50.0, 0.01));

        // Painted background rect for the overshooting cell spans rows 1..2.
        final ({List<_Line> lines, List<_PaintedRect> rects}) painted =
            _recordPaintedTable(renderTable);
        expect(
          painted.rects.any(
            (_PaintedRect r) =>
                r.color.toARGB32() == stripeColor.toARGB32() &&
                (r.rect.left - 0.0).abs() < 0.5 &&
                (r.rect.top - 30.0).abs() < 0.5 &&
                (r.rect.height - 60.0).abs() < 0.5,
          ),
          isTrue,
        );

        // HTML table with rowspan="5" over two tbody rows clamps cleanly.
        const String html =
            '<table><tbody>'
            '<tr><td rowspan="5">A</td><td>x</td></tr>'
            '<tr><td>y</td></tr>'
            '</tbody></table>\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                html,
                options: MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable htmlTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(htmlTable.rowCount, 2);
        expect(htmlTable.childCount, 3);
        expect(
          htmlTable.debugRowHeights[0] + htmlTable.debugRowHeights[1],
          closeTo(htmlTable.size.height, 0.01),
        );
        expect(htmlTable.debugHasInteriorHorizontalBorder(0, 0), isFalse);
        expect(htmlTable.debugHasInteriorHorizontalBorder(0, 1), isTrue);
        final RenderBox aCell = htmlTable.firstChild!;
        final BoxParentData aPd = aCell.parentData! as BoxParentData;
        expect(
          aPd.offset.dy,
          closeTo((htmlTable.size.height - aCell.size.height) * 0.5, 0.01),
        );
        expect(aPd.offset.dy, greaterThan(0.0));
      },
    );

    testWidgets(
      'short trailing row in an unpadded rowspan TableNode gets empty padding '
      'cells so row fills paint across uncovered columns',
      (WidgetTester tester) async {
        // Mutation: delete the trailing uncovered-column padding loop in
        // block_renderer.dart:_buildTable (childCount drops from 8 to 7 and
        // column 2 of row 2 receives no stripe fill, red).
        const TableNode unpaddedTable = TableNode(
          blockId: 't0',
          alignments: <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H0')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H1')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H2')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(
                rowspan: 2,
                children: <MarkdownInlineNode>[TextNode('Span')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('R0C1')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('R0C2')]),
            ],
            // Column 0 is covered by Span; only column 1 is supplied, leaving
            // column 2 uncovered and requiring an empty trailing padding cell.
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('R1C1')]),
            ],
          ],
        );
        const MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[unpaddedTable],
        );
        const MarkdownThemeData theme = MarkdownThemeData.light();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: doc,
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable renderTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(renderTable.columnCount, 3);
        expect(renderTable.rowCount, 3);
        // 3 headers + 3 row-1 cells + 1 placed row-2 cell + 1 trailing pad = 8.
        expect(renderTable.childCount, 8);

        final Color stripe = theme.effectiveTableStripeBackground;
        final double col2Left =
            renderTable.debugColumnWidths[0] + renderTable.debugColumnWidths[1];
        final double col2Width = renderTable.debugColumnWidths[2];
        final double row2Top = renderTable.debugRowTops[2];
        final double row2Height = renderTable.debugRowHeights[2];

        final ({List<_Line> lines, List<_PaintedRect> rects}) painted =
            _recordPaintedTable(renderTable);
        expect(
          painted.rects.any(
            (_PaintedRect r) =>
                r.color.toARGB32() == stripe.toARGB32() &&
                (r.rect.left - col2Left).abs() < 0.5 &&
                (r.rect.top - row2Top).abs() < 0.5 &&
                (r.rect.width - col2Width).abs() < 0.5 &&
                (r.rect.height - row2Height).abs() < 0.5,
          ),
          isTrue,
        );
      },
    );
  });

  group('HTML block cells and intrinsic widths', () {
    testWidgets(
      'leading empty paragraph inside a cell offsets content by blockSpacing',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Render cell.children inline projection instead of cell.blocks
        //     (leading offset collapses to cellPaddingVertical, red).
        // (b) Pass nested 0.75 * blockSpacing instead of theme.blockSpacing to
        //     cell _buildBlockColumn (offset is 9 px instead of 12 px, red).
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final double vPad = theme.tableMetrics.cellPaddingVertical;

        Future<({double lineBoxTop, double glyphTop})> measureInsideTopOffset(
          String html,
        ) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: MarkdownView(
                    html,
                    key: UniqueKey(),
                    options: const MarkdownOptions.github(),
                    theme: theme,
                    padding: EdgeInsets.zero,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final Finder tableFinder = find.byType(MarkdownTable);
          final double tableTop = tester.getTopLeft(tableFinder).dy;
          final Finder textFinder = find.text('inside');
          final Widget textWidget = tester.widget(textFinder);
          final double internalTopPad = textWidget is FastMarkdownText
              ? textWidget.chrome.topPadding +
                    (textWidget.chrome.contentPadding
                            ?.resolve(TextDirection.ltr)
                            .top ??
                        0.0)
              : 0.0;
          final double lineBoxTop =
              tester.getTopLeft(textFinder).dy + internalTopPad - tableTop;
          final RenderObject textRo = tester.renderObject(textFinder);
          final double glyphTop = textRo is RenderMarkdownParagraph
              ? textRo
                        .localToGlobal(
                          textRo.textRangeRect(0, 'inside'.length)!.topLeft,
                        )
                        .dy -
                    tableTop
              : lineBoxTop;
          return (lineBoxTop: lineBoxTop, glyphTop: glyphTop);
        }

        const String emptyHtml =
            '<table><tr><td><p></p>inside</td></tr></table>';
        const String plainHtml = '<table><tr><td>inside</td></tr></table>';
        final ({double lineBoxTop, double glyphTop}) withEmptyPara =
            await measureInsideTopOffset(emptyHtml);
        final ({double lineBoxTop, double glyphTop}) plainCell =
            await measureInsideTopOffset(plainHtml);
        expect(plainCell.lineBoxTop, closeTo(vPad, 0.5));
        expect(
          withEmptyPara.lineBoxTop,
          closeTo(vPad + theme.blockSpacing, 0.5),
        );
        expect(
          withEmptyPara.lineBoxTop - plainCell.lineBoxTop,
          closeTo(theme.blockSpacing, 0.5),
        );
        expect(
          withEmptyPara.glyphTop - plainCell.glyphTop,
          closeTo(theme.blockSpacing, 0.5),
        );
      },
    );

    testWidgets(
      'block cells holding lists, quotes, code cards, nested tables, and '
      'Mermaid diagrams lay out cleanly at 900 px and 420 px in light and dark '
      'themes and answer finite intrinsic and dry-layout queries',
      (WidgetTester tester) async {
        // Mutation: render cell.children inline projection instead of
        // cell.blocks when cell.blocks is non-empty (code card Copy button,
        // nested MarkdownTable, BuiltInMermaidDiagram, and MarkdownListBullet
        // all vanish, red).
        const String html =
            '<table>\n'
            '  <thead><tr><th>Kind</th><th>Block Content</th></tr></thead>\n'
            '  <tbody>\n'
            '    <tr>\n'
            '      <td>Mixed</td>\n'
            '      <td>\n'
            '        <p>Lead cell paragraph</p>\n'
            '        <ul><li>First bullet</li><li>Second bullet</li></ul>\n'
            '        <blockquote><p>Quoted cell text</p></blockquote>\n'
            '      </td>\n'
            '    </tr>\n'
            '    <tr>\n'
            '      <td>Code</td>\n'
            '      <td><pre><code>const x = 42;</code></pre></td>\n'
            '    </tr>\n'
            '    <tr>\n'
            '      <td>Nested</td>\n'
            '      <td>\n'
            '        <table>\n'
            '          <tr><td>Inner A</td><td>Inner B</td></tr>\n'
            '        </table>\n'
            '      </td>\n'
            '    </tr>\n'
            '    <tr>\n'
            '      <td>Diagram</td>\n'
            '      <td><pre lang="mermaid">flowchart LR\n'
            '  A --&gt; B</pre></td>\n'
            '    </tr>\n'
            '  </tbody>\n'
            '</table>\n';

        const List<({String label, MarkdownThemeData theme})> variants =
            <({String label, MarkdownThemeData theme})>[
              (label: 'light', theme: MarkdownThemeData.light()),
              (label: 'dark', theme: MarkdownThemeData.dark()),
            ];
        for (final ({String label, MarkdownThemeData theme}) variant
            in variants) {
          for (final double viewportWidth in const <double>[900.0, 420.0]) {
            final String viewKey = '${variant.label}-$viewportWidth';
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: viewportWidth,
                        child: MarkdownView(
                          html,
                          key: ValueKey<String>(viewKey),
                          options: const MarkdownOptions.github(),
                          theme: variant.theme,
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
            expect(
              tester.takeException(),
              isNull,
              reason: '${variant.label} at $viewportWidth px',
            );

            expect(find.text('Lead cell paragraph'), findsOneWidget);
            expect(find.byType(MarkdownListBullet), findsNWidgets(2));
            expect(find.text('First bullet'), findsOneWidget);
            expect(find.text('Second bullet'), findsOneWidget);
            expect(find.text('Quoted cell text'), findsOneWidget);
            expect(find.text('const x = 42;'), findsOneWidget);
            expect(find.text('Copy'), findsOneWidget);
            expect(find.byType(MarkdownTable), findsNWidgets(2));
            expect(find.text('Inner A'), findsOneWidget);
            expect(find.text('Inner B'), findsOneWidget);
            expect(find.byType(BuiltInMermaidDiagram), findsOneWidget);

            final Finder tableFinder = find.byType(MarkdownTable);
            final Iterable<RenderMarkdownTable> allTables = tester
                .renderObjectList<RenderMarkdownTable>(tableFinder);
            bool isOuter(RenderMarkdownTable t) => t.rowCount == 5;
            final RenderMarkdownTable table = allTables.firstWhere(isOuter);

            final double minW = table.getMinIntrinsicWidth(double.infinity);
            final double maxW = table.getMaxIntrinsicWidth(double.infinity);
            final double minH = table.getMinIntrinsicHeight(420.0);
            final double maxH = table.getMaxIntrinsicHeight(420.0);
            const BoxConstraints dryCap = BoxConstraints(maxWidth: 420.0);
            final Size dry = table.getDryLayout(dryCap);

            expect(
              minW.isFinite && minW > 0.0,
              isTrue,
              reason: 'finite positive minW (${variant.label}, $viewportWidth)',
            );
            expect(
              maxW.isFinite && maxW >= minW,
              isTrue,
              reason: 'finite maxW >= minW (${variant.label}, $viewportWidth)',
            );
            expect(
              minH.isFinite && minH > 0.0,
              isTrue,
              reason: 'finite positive minH (${variant.label}, $viewportWidth)',
            );
            expect(
              maxH.isFinite && maxH >= minH,
              isTrue,
              reason: 'finite maxH >= minH (${variant.label}, $viewportWidth)',
            );
            expect(
              dry.width.isFinite && dry.width > 0.0,
              isTrue,
              reason: 'finite positive dry width',
            );
            expect(
              dry.height.isFinite && dry.height > 0.0,
              isTrue,
              reason: 'finite positive dry height',
            );
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets(
      'header cells holding block content inherit table header font weight '
      'while body cells keep body font weight',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Ignore isHeader in buildCell's block-cell branch ('Col A' and
        //     'Row header' render at bodyRunFontWeight instead of
        //     tableHeaderFontWeight, red).
        // (b) Pass isHeader: isHeaderRow instead of
        //     isHeaderRow || rawTableCellIsHtmlHeader(cell) in the non-rowspan
        //     table path ('Row header' in a body-row <th><ul> renders at
        //     bodyRunFontWeight, red).
        const String headerRowHtml =
            '<table>'
            '<thead><tr>'
            '<th><p>Col A</p></th>'
            '<th>Col B</th>'
            '<th><p><a href="https://example.com">Header link</a></p></th>'
            '</tr></thead>'
            '<tbody><tr>'
            '<td>Cell 1</td><td>Cell 2</td><td>Cell 3</td>'
            '</tr></tbody>'
            '</table>\n';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                headerRowHtml,
                key: ValueKey<String>('header-row-blocks'),
                options: MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        expect(
          _textStyleFor(tester, 'Col A').fontWeight,
          tableHeaderFontWeight,
        );
        expect(
          _textStyleFor(tester, 'Col B').fontWeight,
          tableHeaderFontWeight,
        );
        expect(
          _textStyleFor(tester, 'Header link').fontWeight,
          tableHeaderFontWeight,
        );
        expect(_textStyleFor(tester, 'Cell 1').fontWeight, bodyRunFontWeight);
        expect(_textStyleFor(tester, 'Cell 2').fontWeight, bodyRunFontWeight);

        const String bodyRowHeaderHtml =
            '<table>'
            '<tr><th><ul><li>Row header</li></ul></th><td>Data</td></tr>'
            '</table>\n';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                bodyRowHeaderHtml,
                key: ValueKey<String>('body-row-header-list'),
                options: MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        expect(
          _textStyleFor(tester, 'Row header').fontWeight,
          tableHeaderFontWeight,
        );
        expect(_textStyleFor(tester, 'Data').fontWeight, bodyRunFontWeight);
      },
    );

    testWidgets(
      'block cells honor physical left and right alignment under RTL',
      (WidgetTester tester) async {
        // Mutation: omit textDirection on _buildBlockColumn in
        // block_renderer.dart:_buildTable (under RTL, align="left" aligns
        // 'Short' to the physical right edge and align="right" aligns it to
        // the physical left edge, red).
        for (final String align in const <String>['left', 'right']) {
          final String html =
              '<table><tr><td align="$align">'
              '<p>Short</p>'
              '<p>Much wider second paragraph</p>'
              '</td></tr></table>\n';
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Directionality(
                  textDirection: TextDirection.rtl,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: MarkdownView(
                      html,
                      key: ValueKey<String>('rtl-align-$align'),
                      options: const MarkdownOptions.github(),
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final Finder shortFinder = find.text('Short');
          final Finder wideFinder = find.text('Much wider second paragraph');
          final double shortLeft = tester.getTopLeft(shortFinder).dx;
          final double wideLeft = tester.getTopLeft(wideFinder).dx;
          final double shortRight = tester.getTopRight(shortFinder).dx;
          final double wideRight = tester.getTopRight(wideFinder).dx;

          if (align == 'left') {
            expect(
              shortLeft,
              closeTo(wideLeft, 1.0),
              reason: 'physical left edges match for align="left" under RTL',
            );
            expect(
              shortRight,
              lessThan(wideRight - 10.0),
              reason: 'short paragraph stays left of wide right edge under RTL',
            );
          } else {
            expect(
              shortRight,
              closeTo(wideRight, 1.0),
              reason: 'physical right edges match for align="right" under RTL',
            );
            expect(
              shortLeft,
              greaterThan(wideLeft + 10.0),
              reason: 'short paragraph stays right of wide left edge under RTL',
            );
          }
        }
      },
    );
  });

  group('find, reveal, anchors, reading place, and scopes in cells', () {
    testWidgets(
      'find, highlight, revealMatch, scrollToAnchor with revealCollapsed, and '
      'readingPlace resolve inside a table block cell',
      (WidgetTester tester) async {
        // Mutation: omit TableNode cell.blocks traversal in
        // controller.dart:_anchorPathInBlock (scrollToAnchor for 'deep-cell'
        // with revealCollapsed: true fails to open <details> or scroll to the
        // hidden paragraph, red).
        final String spacers = List<String>.generate(
          30,
          (int i) => 'Spacer paragraph number $i above the table.',
        ).join('\n\n');
        final String trailing = List<String>.generate(
          15,
          (int i) => 'Trailing paragraph number $i below the table.',
        ).join('\n\n');
        final String doc =
            '$spacers\n\n'
            '<table>\n'
            '  <thead><tr><th>Section</th><th>Content</th></tr></thead>\n'
            '  <tbody>\n'
            '    <tr>\n'
            '      <td>Cell Info</td>\n'
            '      <td>\n'
            '        <h3>Cell Heading</h3>\n'
            '        <p>Paragraph holding unique_cell_needle '
            'inside a cell.</p>\n'
            '        <details><summary>More</summary>'
            '<p id="deep-cell">Hidden target</p></details>\n'
            '      </td>\n'
            '    </tr>\n'
            '  </tbody>\n'
            '</table>\n\n'
            '$trailing\n';

        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(controller.dispose);
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  height: 300.0,
                  child: MarkdownView(
                    doc,
                    controller: controller,
                    scrollController: scrollController,
                    theme: theme,
                    options: const MarkdownOptions.github(),
                    renderOptions: const MarkdownRenderOptions(
                      alignNestedBlocks: true,
                    ),
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);

        // Locate the table block and its cell blocks in the parsed document.
        final HtmlBlockNode htmlBlock =
            controller.document.blocks[30] as HtmlBlockNode;
        final TableNode tableNode =
            htmlBlock.resolvedBlocks.single as TableNode;
        final List<MarkdownBlockNode> cellBlocks = tableNode.rows[0][1].blocks;
        final HeadingNode cellHeading = cellBlocks[0] as HeadingNode;
        final DetailsBlockNode cellDetails = cellBlocks[2] as DetailsBlockNode;
        final ParagraphNode hiddenPara =
            cellDetails.children.single as ParagraphNode;

        // 1. Dynamic find + highlight + revealMatch inside the cell.
        const String needle = 'unique_cell_needle';
        final List<MarkdownTextMatch> matches = controller.find(needle);
        expect(matches, hasLength(1));
        expect(matches.single.blockId, htmlBlock.blockId);

        controller.setHighlights(matches, current: matches.single);
        final Future<MarkdownRevealResult> reveal = controller.revealMatch(
          matches.single,
          duration: Duration.zero,
        );
        await _settle(tester, frames: 8);
        expect(await reveal, MarkdownRevealResult.matchShown);
        expect(scrollController.offset, greaterThan(0.0));
        expect(
          find.text('Paragraph holding unique_cell_needle inside a cell.'),
          findsOneWidget,
        );

        final List<String> paintedCurrent = <String>[];
        void collectHighlighted(InlineSpan span) {
          if (span is TextSpan) {
            final int? argb = span.style?.backgroundColor?.toARGB32();
            final bool isHighlight =
                argb == theme.currentFindMatchColor.toARGB32() ||
                argb == theme.findMatchColor.toARGB32();
            if (isHighlight && span.text != null) {
              paintedCurrent.add(span.text!);
            }
            span.children?.forEach(collectHighlighted);
          }
        }

        final Set<RenderObject> renderObjects = Set<RenderObject>.identity()
          ..addAll(tester.allRenderObjects);
        for (final RenderObject ro in renderObjects) {
          if (ro is RenderMarkdownParagraph) {
            collectHighlighted(ro.paintedText);
          } else if (ro is RenderParagraph) {
            collectHighlighted(ro.text);
          }
        }
        expect(paintedCurrent, contains('unique_cell_needle'));

        // 2. scrollToAnchor to the heading inside the cell + readingPlace.
        final Future<bool> headingJump = controller.scrollToAnchor(
          'cell-heading',
          duration: Duration.zero,
        );
        await _settle(tester, frames: 8);
        expect(await headingJump, isTrue);
        expect(controller.readingPlace.blockIndex, 30);
        expect(controller.readingPlace.blockId, htmlBlock.blockId);
        expect(controller.readingPlace.nestedBlockId, cellHeading.blockId);

        // 3. scrollToAnchor with revealCollapsed opens the cell's <details>
        //    and updates readingPlace to the revealed nested paragraph.
        expect(
          find.textContaining('Hidden target', findRichText: true),
          findsNothing,
        );
        expect(controller.isDetailsOpen(cellDetails.blockId), isFalse);

        final Future<bool> deepJump = controller.scrollToAnchor(
          'deep-cell',
          revealCollapsed: true,
          duration: Duration.zero,
        );
        await _settle(tester, frames: 8);
        expect(await deepJump, isTrue);
        expect(controller.isDetailsOpen(cellDetails.blockId), isTrue);
        expect(
          find.textContaining('Hidden target', findRichText: true),
          findsOneWidget,
        );
        expect(controller.readingPlace.blockIndex, 30);
        expect(controller.readingPlace.blockId, htmlBlock.blockId);
        expect(controller.readingPlace.nestedBlockId, hiddenPara.blockId);
      },
    );

    testWidgets('consumer builders inside table block cells receive shifted '
        'MarkdownBlockScope spans across preceding edits', (
      WidgetTester tester,
    ) async {
      // Mutation: omit the TableNode arm in block_scope.dart's
      // findNestedBlockSpanById or _updateNestedChildHandles (listened cell
      // block spans fail to shift by +2 after a top-of-document edit, red).
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      const MarkdownOptions options = MarkdownOptions.github();
      const String source =
          'Top paragraph\n\n'
          '<table>\n'
          '  <tr>\n'
          '    <td><pre><code>cell_code_a</code></pre></td>\n'
          '    <td><pre><code>cell_code_b</code></pre></td>\n'
          '  </tr>\n'
          '</table>\n';

      Widget buildHost(
        MarkdownDocument document,
        MarkdownBuilderDelegates delegates,
        int runKey,
      ) => MaterialApp(
        home: Scaffold(
          body: MarkdownView.document(
            key: ValueKey<int>(runKey),
            document: document,
            delegates: delegates,
            selectable: false,
          ),
        ),
      );

      // Exercise both single-notifier (findNestedBlockSpanById) and
      // multi-notifier (_updateNestedChildHandles) update paths.
      for (final int listenedCount in const <int>[1, 2]) {
        final List<String> targets = listenedCount == 1
            ? const <String>['cell_code_a']
            : const <String>['cell_code_a', 'cell_code_b'];
        final Map<String, ValueListenable<SourceSpan>> spans =
            <String, ValueListenable<SourceSpan>>{};
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          buildersReadPositionsLate: true,
          codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
            return Builder(
              builder: (BuildContext inner) {
                final String key = node.literal.trim();
                if (targets.contains(key)) {
                  spans[key] = MarkdownBlockScope.spanOf(inner);
                }
                return Text(node.literal);
              },
            );
          },
        );

        final IncrementalParseResult r0 = parser.parseIncremental(
          source,
          options: options,
        );
        final Widget host0 = buildHost(r0.document, delegates, listenedCount);
        await tester.pumpWidget(host0);
        await tester.pump();

        final Map<String, int> beforeOffsets = <String, int>{};
        final Map<String, List<int>> seenOffsets = <String, List<int>>{};
        for (final String key in targets) {
          final ValueListenable<SourceSpan> listenable = spans[key]!;
          beforeOffsets[key] = listenable.value.startOffset;
          final List<int> seen = <int>[];
          seenOffsets[key] = seen;
          void listener() => seen.add(listenable.value.startOffset);
          listenable.addListener(listener);
          addTearDown(() => listenable.removeListener(listener));
        }

        final IncrementalParseResult r1 = parser.parseIncremental(
          'xy$source',
          options: options,
          previousResult: r0,
          editStartOffset: 0,
          editOldEndOffset: 0,
          editNewEndOffset: 2,
        );
        final Widget host1 = buildHost(r1.document, delegates, listenedCount);
        await tester.pumpWidget(host1);
        await tester.pump();

        for (final String key in targets) {
          expect(
            seenOffsets[key],
            <int>[beforeOffsets[key]! + 2],
            reason:
                'cell block "$key" span shifted by +2 '
                '(listenedCount=$listenedCount)',
          );
        }
      }
    });

    testWidgets(
      'table id resolves and scrolls when the first body or header cell holds '
      'blocks',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Turn the standalone if (_inlinesMatchAnchor(cell.children, key))
        //     back into else if in either the headers or rows loop of
        //     controller.dart:_anchorPathInBlock (findAnchorBlockPath returns
        //     null and scrollToAnchor returns false, red).
        // (b) Drop the MarkdownAnchorTarget wrap for leading empty anchor
        //     inlines in block_renderer.dart:_buildTable (scrollToAnchor
        //     returns false, red).
        final String spacers = List<String>.generate(
          30,
          (int i) => 'Spacer paragraph $i above anchored table.',
        ).join('\n\n');
        final String trailing = List<String>.generate(
          15,
          (int i) => 'Trailing paragraph $i below anchored table.',
        ).join('\n\n');

        const List<({String label, String html, String text})> cases =
            <({String label, String html, String text})>[
              (
                label: 'body-first-cell',
                html: '<table id="summary"><tr><td><p>x</p></td></tr></table>',
                text: 'x',
              ),
              (
                label: 'header-first-cell',
                html:
                    '<table id="summary">'
                    '<thead><tr><th><p>Header</p></th></tr></thead>'
                    '<tbody><tr><td>Body</td></tr></tbody>'
                    '</table>',
                text: 'Header',
              ),
            ];

        for (final ({String label, String html, String text}) entry in cases) {
          final String doc = '$spacers\n\n${entry.html}\n\n$trailing\n';
          final MarkdownController controller = MarkdownController();
          final ScrollController scrollController = ScrollController();
          addTearDown(controller.dispose);
          addTearDown(scrollController.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 600.0,
                    height: 300.0,
                    child: MarkdownView(
                      doc,
                      key: ValueKey<String>(entry.label),
                      controller: controller,
                      scrollController: scrollController,
                      options: const MarkdownOptions.github(),
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await _settle(tester);
          expect(tester.takeException(), isNull, reason: entry.label);

          expect(
            findAnchorBlockPath(controller, 'summary'),
            isNotNull,
            reason: 'findAnchorBlockPath (${entry.label})',
          );
          expect(scrollController.offset, 0.0, reason: entry.label);

          final Future<bool> jumped = controller.scrollToAnchor(
            'summary',
            duration: Duration.zero,
          );
          await _settle(tester, frames: 8);
          expect(
            await jumped,
            isTrue,
            reason: 'scrollToAnchor (${entry.label})',
          );
          expect(
            scrollController.offset,
            greaterThan(0.0),
            reason: 'scrolled to table (${entry.label})',
          );
          final Finder cellText = find.text(entry.text);
          expect(cellText, findsOneWidget, reason: entry.label);
          final double cellTop = tester.getTopLeft(cellText).dy;
          expect(
            cellTop,
            inInclusiveRange(0.0, 300.0),
            reason: 'table visible in viewport (${entry.label})',
          );
        }
      },
    );

    testWidgets(
      'details open inside a table cell reports open state and preserves '
      'disclosure state across document edits',
      (WidgetTester tester) async {
        // Mutation: delete the TableNode arm in controller.dart:_visitDetails
        // (controller.isDetailsOpen returns false for <details open> inside a
        // cell and drops a toggled-open cell disclosure across a document
        // edit, red).
        const String tableHtml =
            '<table>\n'
            '  <tr>\n'
            '    <td><details open><summary>S</summary>'
            '<p id="in-cell">Body</p></details></td>\n'
            '  </tr>\n'
            '  <tr>\n'
            '    <td><details><summary>Toggle</summary>'
            '<p>Revealed</p></details></td>\n'
            '  </tr>\n'
            '</table>\n';

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                tableHtml,
                controller: controller,
                options: const MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final HtmlBlockNode htmlBefore =
            controller.document.blocks[0] as HtmlBlockNode;
        final TableNode tableBefore =
            htmlBefore.resolvedBlocks.single as TableNode;
        final DetailsBlockNode openBefore =
            tableBefore.rows[0][0].blocks.single as DetailsBlockNode;
        final DetailsBlockNode closedBefore =
            tableBefore.rows[1][0].blocks.single as DetailsBlockNode;

        expect(controller.isDetailsOpen(openBefore.blockId), isTrue);
        expect(controller.isDetailsOpen(closedBefore.blockId), isFalse);
        expect(find.textContaining('Body', findRichText: true), findsOneWidget);
        expect(find.text('Revealed'), findsNothing);

        controller.setDetailsOpen(closedBefore.blockId, true);
        await tester.pump();
        expect(controller.isDetailsOpen(closedBefore.blockId), isTrue);
        expect(find.text('Revealed'), findsOneWidget);

        const String editedDoc =
            'Prepended paragraph above the table.\n\n$tableHtml';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                editedDoc,
                controller: controller,
                options: const MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final HtmlBlockNode htmlAfter =
            controller.document.blocks[1] as HtmlBlockNode;
        final TableNode tableAfter =
            htmlAfter.resolvedBlocks.single as TableNode;
        final DetailsBlockNode openAfter =
            tableAfter.rows[0][0].blocks.single as DetailsBlockNode;
        final DetailsBlockNode closedAfter =
            tableAfter.rows[1][0].blocks.single as DetailsBlockNode;

        expect(controller.isDetailsOpen(openAfter.blockId), isTrue);
        expect(controller.isDetailsOpen(closedAfter.blockId), isTrue);
        expect(find.textContaining('Body', findRichText: true), findsOneWidget);
        expect(find.text('Revealed'), findsOneWidget);
      },
    );

    test(
      'blockNeedsOwnSelectionContainer delegates single-cell block tables to '
      'their cell blocks',
      () {
        // Mutation: delete the cellCount == 1 && tableHoldsBlocks(block)
        // branch in block_selection.dart:_tableNeedsContainer (multi-block,
        // nested-table, and delegate-rendered single-cell tables return false,
        // red).
        const MarkdownEngine engine = MarkdownEngine();
        const MarkdownOptions options = MarkdownOptions.github();
        const MarkdownBuilderDelegates plain = MarkdownBuilderDelegates();
        final MarkdownBuilderDelegates withCodeBuilder =
            MarkdownBuilderDelegates(
              codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
                  Text(node.literal),
            );

        TableNode parseTable(String html) {
          final HtmlBlockNode block =
              engine.parse(html, options: options).blocks.single
                  as HtmlBlockNode;
          return block.resolvedBlocks.single as TableNode;
        }

        final TableNode singleParagraphCell = parseTable(
          '<table><tr><td><p>Only paragraph</p></td></tr></table>\n',
        );
        expect(
          blockNeedsOwnSelectionContainer(
            singleParagraphCell,
            plain,
            showFrontmatter: false,
            fallbackOptions: options,
          ),
          isFalse,
        );

        final TableNode multiParagraphCell = parseTable(
          '<table><tr><td><p>First</p><p>Second</p></td></tr></table>\n',
        );
        expect(
          blockNeedsOwnSelectionContainer(
            multiParagraphCell,
            plain,
            showFrontmatter: false,
            fallbackOptions: options,
          ),
          isTrue,
        );

        final TableNode nestedTwoCellTable = parseTable(
          '<table><tr><td>'
          '<table><tr><td>Inner A</td><td>Inner B</td></tr></table>'
          '</td></tr></table>\n',
        );
        expect(
          blockNeedsOwnSelectionContainer(
            nestedTwoCellTable,
            plain,
            showFrontmatter: false,
            fallbackOptions: options,
          ),
          isTrue,
        );

        final TableNode singleHeaderCodeCell = parseTable(
          '<table><thead><tr><th><pre><code>x</code></pre></th></tr></thead>'
          '</table>\n',
        );
        expect(
          blockNeedsOwnSelectionContainer(
            singleHeaderCodeCell,
            plain,
            showFrontmatter: false,
            fallbackOptions: options,
          ),
          isFalse,
        );
        expect(
          blockNeedsOwnSelectionContainer(
            singleHeaderCodeCell,
            withCodeBuilder,
            showFrontmatter: false,
            fallbackOptions: options,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'consumer builders inside table captions and header cells receive '
      'shifted MarkdownBlockScope spans across preceding edits',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Delete the root.captions loop in block_scope.dart's
        //     findNestedBlockSpanById or _updateNestedChildHandles ('cap_code'
        //     span fails to shift by +2, red).
        // (b) Delete the root.headers loop in block_scope.dart's
        //     findNestedBlockSpanById or _updateNestedChildHandles ('hdr_code'
        //     span fails to shift by +2, red).
        const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
        final MarkdownOptions options = const MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        const String source =
            'Top paragraph\n\n'
            '<table>\n'
            '  <caption><pre><code>cap_code</code></pre></caption>\n'
            '  <thead>\n'
            '    <tr>\n'
            '      <th><pre><code>hdr_code</code></pre></th>\n'
            '    </tr>\n'
            '  </thead>\n'
            '  <tbody>\n'
            '    <tr>\n'
            '      <td>Body</td>\n'
            '    </tr>\n'
            '  </tbody>\n'
            '</table>\n';

        Widget buildHost(
          MarkdownDocument document,
          MarkdownBuilderDelegates delegates,
          int runKey,
        ) => MaterialApp(
          home: Scaffold(
            body: MarkdownView.document(
              key: ValueKey<int>(runKey),
              document: document,
              delegates: delegates,
              selectable: false,
            ),
          ),
        );

        const List<List<String>> targetSets = <List<String>>[
          <String>['cap_code'],
          <String>['hdr_code'],
          <String>['cap_code', 'hdr_code'],
        ];

        for (int run = 0; run < targetSets.length; run++) {
          final List<String> targets = targetSets[run];
          final Map<String, ValueListenable<SourceSpan>> spans =
              <String, ValueListenable<SourceSpan>>{};
          final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
            buildersReadPositionsLate: true,
            codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
              return Builder(
                builder: (BuildContext inner) {
                  final String key = node.literal.trim();
                  if (targets.contains(key)) {
                    spans[key] = MarkdownBlockScope.spanOf(inner);
                  }
                  return Text(node.literal);
                },
              );
            },
          );

          final IncrementalParseResult r0 = parser.parseIncremental(
            source,
            options: options,
          );
          await tester.pumpWidget(buildHost(r0.document, delegates, run));
          await tester.pump();
          expect(tester.takeException(), isNull);

          final Map<String, int> beforeOffsets = <String, int>{};
          final Map<String, List<int>> seenOffsets = <String, List<int>>{};
          for (final String key in targets) {
            final ValueListenable<SourceSpan> listenable = spans[key]!;
            beforeOffsets[key] = listenable.value.startOffset;
            final List<int> seen = <int>[];
            seenOffsets[key] = seen;
            void listener() => seen.add(listenable.value.startOffset);
            listenable.addListener(listener);
            addTearDown(() => listenable.removeListener(listener));
          }

          final IncrementalParseResult r1 = parser.parseIncremental(
            'xy$source',
            options: options,
            previousResult: r0,
            editStartOffset: 0,
            editOldEndOffset: 0,
            editNewEndOffset: 2,
          );
          await tester.pumpWidget(buildHost(r1.document, delegates, run));
          await tester.pump();
          expect(tester.takeException(), isNull);

          for (final String key in targets) {
            expect(seenOffsets[key], <int>[
              beforeOffsets[key]! + 2,
            ], reason: 'table "$key" span shifted by +2 (targets=$targets)');
          }
        }
      },
    );
  });

  group('MarkdownTableUnit caption centering, scrolling, intrinsics, and '
      'multiple captions', () {
    const MarkdownOptions github = MarkdownOptions.github();
    final MarkdownOptions options = github.copyWith(
      htmlTagSet: MarkdownHtmlTagSet.engine,
    );
    const MarkdownThemeData theme = MarkdownThemeData.light();

    testWidgets(
      'narrow captioned table centres its caption over the table at the start '
      'edge in LTR and RTL at 900 px, and uncaptioned tables mount no unit',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String html =
            '<table>\n'
            '  <caption>Centred table caption</caption>\n'
            '  <thead><tr><th>Col Alpha</th><th>Col Beta</th></tr></thead>\n'
            '  <tbody><tr><td>One</td><td>Two</td></tr></tbody>\n'
            '</table>\n';

        for (final TextDirection dir in const <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Directionality(
                  textDirection: dir,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 900.0,
                      child: MarkdownView(
                        html,
                        key: ValueKey<TextDirection>(dir),
                        options: options,
                        theme: theme,
                        padding: EdgeInsets.zero,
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
          expect(tester.takeException(), isNull);

          expect(find.byType(MarkdownTableUnit), findsOneWidget);
          final RenderHorizontalOverflowBox overflowBox = tester
              .renderObject<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              );
          expect(overflowBox.isOverflowing, isFalse, reason: 'no scroll $dir');

          final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
          final Rect captionRect = tester.getRect(
            find.text('Centred table caption'),
          );
          expect(
            captionRect.center.dx,
            closeTo(tableRect.center.dx, 0.5),
            reason: 'caption centre equals table centre in $dir',
          );
          expect(
            tableRect.top - captionRect.bottom,
            closeTo(theme.tableMetrics.captionBottomSpacing, 0.5),
            reason: 'caption spacing in $dir',
          );
          expect(tableRect.width, lessThan(900.0));
          if (dir == TextDirection.ltr) {
            expect(tableRect.left, closeTo(0.0, 0.5));
          } else {
            expect(tableRect.right, closeTo(900.0, 0.5));
          }
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 900.0,
                  child: MarkdownView(
                    '<table><tr><td>A</td><td>B</td></tr></table>\n',
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownTableUnit), findsNothing);
        expect(find.byType(MarkdownTable), findsOneWidget);
      },
    );

    testWidgets(
      'at 420 px a wide unbreakable captioned grid scrolls sideways with '
      'caption centred over the full grid width in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: cap the whole unit at availableWidth even when
        // gridMin > availableWidth (overflowBox.isOverflowing becomes false
        // and tableRect.width <= 420, red).
        tester.view.physicalSize = const Size(480.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String wideGridHtml =
            '<table>\n'
            '  <caption>Wide grid caption</caption>\n'
            '  <thead><tr>'
            '<th>UnbreakableCol1</th><th>UnbreakableCol2</th>'
            '<th>UnbreakableCol3</th><th>UnbreakableCol4</th>'
            '<th>UnbreakableCol5</th><th>UnbreakableCol6</th>'
            '</tr></thead>\n'
            '  <tbody><tr>'
            '<td>ValOne111</td><td>ValTwo222</td><td>ValThr333</td>'
            '<td>ValFou444</td><td>ValFiv555</td><td>ValSix666</td>'
            '</tr></tbody>\n'
            '</table>\n';

        for (final TextDirection dir in const <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Directionality(
                  textDirection: dir,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 420.0,
                      child: MarkdownView(
                        wideGridHtml,
                        key: ValueKey<TextDirection>(dir),
                        options: options,
                        theme: theme,
                        padding: EdgeInsets.zero,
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
          expect(tester.takeException(), isNull);

          final RenderHorizontalOverflowBox overflowBox = tester
              .renderObject<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              );
          expect(
            overflowBox.isOverflowing,
            isTrue,
            reason: 'wide grid must scroll in $dir',
          );

          final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
          final Rect captionRect = tester.getRect(
            find.text('Wide grid caption'),
          );
          // The caption's box spans the grid; its one line sits in the
          // middle of that box, as a centred column places its text.
          final RenderBox captionBox = tester
              .renderObject<RenderMarkdownTableUnit>(
                find.byType(MarkdownTableUnit),
              )
              .firstChild!;
          expect(tableRect.width, greaterThan(420.0));
          expect(captionBox.size.width, closeTo(tableRect.width, 0.5));
          expect(
            captionRect.center.dx,
            closeTo(tableRect.center.dx, 0.5),
            reason: 'caption stays centred over full scrolling grid in $dir',
          );
        }
      },
    );

    testWidgets(
      'at 420 px a narrow grid with an unbroken long caption wraps at 420 px '
      'without scrolling, and a multi-word caption never widens max-content '
      'past caption min-content',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Read child.getMinIntrinsicWidth instead of
        //     gridMinIntrinsicWidth in _ShrinkToFitOverflowPolicy.resolve
        //     (narrow grid with unbroken caption scrolls past 420 px, red).
        // (b) Return max(gridMax, captionMax) from
        //     RenderMarkdownTableUnit.computeMaxIntrinsicWidth (violates
        //     CSS 2.1 section 17.4 and stretches max-content to the
        //     unwrapped multi-word caption length, red).
        tester.view.physicalSize = const Size(480.0, 1200.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String unbrokenToken = 'Supercalifragilistic' * 4;
        final String unbrokenHtml =
            '<table>'
            '<caption>$unbrokenToken</caption>'
            '<tr><td>A</td><td>B</td></tr>'
            '</table>\n';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  child: MarkdownView(
                    unbrokenHtml,
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox overflowBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTableUnit unit = tester
            .renderObject<RenderMarkdownTableUnit>(
              find.byType(MarkdownTableUnit),
            );
        expect(overflowBox.isOverflowing, isFalse);
        expect(unit.size.width, closeTo(420.0, 0.5));
        expect(unit.getMinIntrinsicWidth(double.infinity), greaterThan(420.0));
        expect(unit.gridMinIntrinsicWidth(double.infinity), lessThan(200.0));

        final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
        final Rect captionRect = tester.getRect(find.text(unbrokenToken));
        expect(tableRect.width, closeTo(420.0, 0.5));
        expect(captionRect.width, closeTo(420.0, 0.5));
        expect(captionRect.center.dx, closeTo(tableRect.center.dx, 0.5));
        expect(
          captionRect.height,
          greaterThan(
            theme.fontSize * theme.tableMetrics.captionFontScale * 1.5,
          ),
        );

        final String manyWords = List<String>.filled(30, 'word').join(' ');
        final String multiWordHtml =
            '<table>'
            '<caption>$manyWords</caption>'
            '<tr><td>A</td><td>B</td></tr>'
            '</table>\n';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  child: MarkdownView(
                    multiWordHtml,
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox multiOverflow = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTableUnit multiUnit = tester
            .renderObject<RenderMarkdownTableUnit>(
              find.byType(MarkdownTableUnit),
            );
        final RenderMarkdownTable multiTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final double gridMax = multiTable.getMaxIntrinsicWidth(double.infinity);
        final double capMin = multiUnit.firstChild!.getMinIntrinsicWidth(
          double.infinity,
        );
        final double capMax = multiUnit.firstChild!.getMaxIntrinsicWidth(
          double.infinity,
        );
        expect(capMax, greaterThan(420.0));
        expect(multiOverflow.isOverflowing, isFalse);
        expect(
          multiUnit.getMaxIntrinsicWidth(double.infinity),
          closeTo(math.max(gridMax, capMin), 0.01),
        );
        expect(multiUnit.size.width, lessThan(200.0));
      },
    );

    testWidgets(
      'nested captioned table inside an outer block cell answers intrinsics '
      'and dry layout cleanly',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String nestedHtml =
            '<table>\n'
            '  <tr>\n'
            '    <td>\n'
            '      <table>\n'
            '        <caption>Inner caption text</caption>\n'
            '        <tr><td>In1</td><td>In2</td></tr>\n'
            '      </table>\n'
            '    </td>\n'
            '    <td>Outer sibling</td>\n'
            '  </tr>\n'
            '</table>\n';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 900.0,
                  child: MarkdownView(
                    nestedHtml,
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Finder unitFinder = find.byType(MarkdownTableUnit);
        expect(unitFinder, findsOneWidget);
        final RenderMarkdownTableUnit unit = tester
            .renderObject<RenderMarkdownTableUnit>(unitFinder);
        final RenderMarkdownTable innerTable = tester
            .renderObject<RenderMarkdownTable>(
              find.descendant(
                of: unitFinder,
                matching: find.byType(MarkdownTable),
              ),
            );
        final double gridMin = innerTable.getMinIntrinsicWidth(double.infinity);
        final double gridMax = innerTable.getMaxIntrinsicWidth(double.infinity);
        final double capMin = unit.firstChild!.getMinIntrinsicWidth(
          double.infinity,
        );

        expect(
          unit.getMinIntrinsicWidth(double.infinity),
          closeTo(math.max(gridMin, capMin), 0.01),
        );
        expect(
          unit.getMaxIntrinsicWidth(double.infinity),
          closeTo(math.max(gridMax, capMin), 0.01),
        );
        expect(
          unit.gridMinIntrinsicWidth(double.infinity),
          closeTo(gridMin, 0.01),
        );

        final double w = unit.size.width;
        expect(unit.getMinIntrinsicHeight(w), closeTo(unit.size.height, 0.5));
        expect(unit.getMaxIntrinsicHeight(w), closeTo(unit.size.height, 0.5));
        final Size dry = unit.getDryLayout(BoxConstraints(maxWidth: w));
        expect(dry.width, closeTo(unit.size.width, 0.01));
        expect(dry.height, closeTo(unit.size.height, 0.01));
      },
    );

    testWidgets(
      'multiple captions, heading captions, multi-paragraph captions, and '
      'lineless caption anchors render under caption theme in DOM order',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Render only captions.first (Second heading caption is absent,
        //     red).
        // (b) Rely on DefaultTextStyle.merge instead of captionContext theme
        //     (multi-block caption paragraphs draw in full body fontSize and
        //     non-muted foreground, red).
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const String multiCaptionHtml =
            '<table>\n'
            '  <caption>First caption</caption>\n'
            '  <caption><h2>Second heading caption</h2></caption>\n'
            '  <tr><td>Alpha column</td><td>Beta column</td></tr>\n'
            '</table>\n';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 900.0,
                  child: MarkdownView(
                    multiCaptionHtml,
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Rect firstRect = tester.getRect(find.text('First caption'));
        final Rect secondRect = tester.getRect(
          find.text('Second heading caption'),
        );
        final Rect tableRect = tester.getRect(find.byType(MarkdownTable));

        expect(
          secondRect.top - firstRect.bottom,
          closeTo(theme.tableMetrics.captionBottomSpacing, 0.5),
        );
        expect(
          tableRect.top - secondRect.bottom,
          closeTo(theme.tableMetrics.captionBottomSpacing, 0.5),
        );
        expect(firstRect.center.dx, closeTo(tableRect.center.dx, 0.5));
        expect(secondRect.center.dx, closeTo(tableRect.center.dx, 0.5));

        final double captionBaseSize =
            theme.fontSize * theme.tableMetrics.captionFontScale;
        final MarkdownThemeData captionTheme = theme.copyWith(
          fontSize: captionBaseSize,
        );
        final double expectedHeadingSize = captionTheme.headingFontSize(2);
        final TextStyle headingStyle = _textStyleFor(
          tester,
          'Second heading caption',
        );
        expect(headingStyle.fontSize, closeTo(expectedHeadingSize, 0.01));
        expect(headingStyle.color, theme.muted);
        expect(
          tester
              .widget<FastMarkdownText>(find.text('Second heading caption'))
              .resolvedTextAlign,
          TextAlign.center,
        );

        const String multiBlockCaptionHtml =
            '<table>\n'
            '  <caption><p>Caption para one</p>'
            '<p>Caption para two</p></caption>\n'
            '  <tr><td>Alpha column</td><td>Beta column</td></tr>\n'
            '</table>\n';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 900.0,
                  child: MarkdownView(
                    multiBlockCaptionHtml,
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final TextStyle paraOneStyle = _textStyleFor(
          tester,
          'Caption para one',
        );
        final TextStyle paraTwoStyle = _textStyleFor(
          tester,
          'Caption para two',
        );
        expect(paraOneStyle.fontSize, closeTo(captionBaseSize, 0.01));
        expect(paraOneStyle.color, theme.muted);
        expect(paraTwoStyle.fontSize, closeTo(captionBaseSize, 0.01));
        expect(paraTwoStyle.color, theme.muted);

        final Rect multiBlockTableRect = tester.getRect(
          find.byType(MarkdownTable),
        );
        expect(
          tester.getRect(find.text('Caption para one')).center.dx,
          closeTo(multiBlockTableRect.center.dx, 0.5),
        );
        expect(
          tester.getRect(find.text('Caption para two')).center.dx,
          closeTo(multiBlockTableRect.center.dx, 0.5),
        );

        const String linelessCaptionTable =
            '<table>'
            '<caption><a id="cap-id"></a></caption>'
            '<tr><td>Cell</td></tr>'
            '</table>\n';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    linelessCaptionTable,
                    options: options,
                    theme: theme,
                    padding: EdgeInsets.zero,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Rect linelessUnitRect = tester.getRect(
          find.byType(MarkdownTableUnit),
        );
        final Rect linelessTableRect = tester.getRect(
          find.byType(MarkdownTable),
        );
        expect(linelessTableRect.top, closeTo(linelessUnitRect.top, 0.01));
        expect(
          linelessUnitRect.height,
          closeTo(linelessTableRect.height, 0.01),
        );

        final StringBuffer scrollDoc = StringBuffer();
        for (int i = 1; i <= 30; i++) {
          scrollDoc.writeln('Spacer paragraph $i.\n');
        }
        scrollDoc.writeln(linelessCaptionTable);
        for (int i = 1; i <= 10; i++) {
          scrollDoc.writeln('Trailing paragraph $i.\n');
        }

        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView(
                  scrollDoc.toString(),
                  controller: controller,
                  scrollController: scrollController,
                  options: options,
                  theme: theme,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Future<bool> landed = controller.scrollToAnchor(
          'cap-id',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await landed, isTrue);
        expect(scrollController.offset, greaterThan(0.0));
      },
    );
  });
}
