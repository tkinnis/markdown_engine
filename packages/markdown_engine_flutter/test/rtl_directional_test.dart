import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show BuiltInMermaidDiagram;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownParagraphLeaf, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/flow_padding.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;

String _readGithubFixture(String fileName) {
  return File('../../corpus/github/inputs/$fileName').readAsStringSync();
}

final class _RecordedRect {
  const _RecordedRect(this.rect, this.color, this.style, this.strokeWidth);

  final Rect rect;
  final Color color;
  final PaintingStyle style;
  final double strokeWidth;
}

final class _RecordedLine {
  const _RecordedLine(this.p1, this.p2, this.color, this.strokeWidth);

  final Offset p1;
  final Offset p2;
  final Color color;
  final double strokeWidth;
}

final class _RecordedCircle {
  const _RecordedCircle(this.center, this.radius, this.color);

  final Offset center;
  final double radius;
  final Color color;
}

final class _RecordedRRect {
  const _RecordedRRect(this.rrect, this.color, this.style);

  final RRect rrect;
  final Color color;
  final PaintingStyle style;
}

final class _RecordedParagraph {
  const _RecordedParagraph(this.paragraph, this.offset);

  final ui.Paragraph paragraph;
  final Offset offset;
}

final class _RtlRecordingCanvas implements Canvas {
  final List<_RecordedRect> rects = <_RecordedRect>[];
  final List<_RecordedLine> lines = <_RecordedLine>[];
  final List<_RecordedCircle> circles = <_RecordedCircle>[];
  final List<_RecordedRRect> rrects = <_RecordedRRect>[];
  final List<_RecordedParagraph> paragraphs = <_RecordedParagraph>[];

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add(_RecordedRect(rect, paint.color, paint.style, paint.strokeWidth));
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    lines.add(_RecordedLine(p1, p2, paint.color, paint.strokeWidth));
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    circles.add(_RecordedCircle(c, radius, paint.color));
  }

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add(_RecordedRRect(rrect, paint.color, paint.style));
  }

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {
    paragraphs.add(_RecordedParagraph(paragraph, offset));
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 10000.0, 10000.0);

  @override
  void save() {}

  @override
  void restore() {}

  @override
  void translate(double dx, double dy) {}

  @override
  void clipRect(
    Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {}

  @override
  void drawPath(Path path, Paint paint) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _RtlRecordingPaintingContext extends PaintingContext {
  _RtlRecordingPaintingContext(this._canvas, Rect bounds)
    : super(ContainerLayer(), bounds);

  final Canvas _canvas;

  @override
  Canvas get canvas => _canvas;
}

_RtlRecordingCanvas _recordPaint(RenderBox box) {
  final _RtlRecordingCanvas canvas = _RtlRecordingCanvas();
  final _RtlRecordingPaintingContext ctx = _RtlRecordingPaintingContext(
    canvas,
    Offset.zero & box.size,
  );
  box.paint(ctx, Offset.zero);
  return canvas;
}

Widget _wrapRtl(Widget child, {TextDirection direction = TextDirection.rtl}) {
  return MaterialApp(
    home: Directionality(
      textDirection: direction,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  setUp(() {
    MarkdownBuiltInRenderers.clearCaches();
    MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
  });

  tearDown(() async {
    MarkdownBuiltInRenderers.clearCaches();
    await MarkdownBuiltInRenderers.dispose();
  });

  group('RTL directional layout across widgets, fast leaves, and streaming canvas', () {
    testWidgets(
      'rtl-blockquote-bar mirrors accent bar and insets across fast leaf, container, and streaming canvas',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping leftBorderColor at
        // offset.dx in RenderMarkdownParagraph, Border(left:) in
        // _buildBlockQuote, or topLeft.dx / +18.0 in
        // RenderMarkdownStreamingCanvas.
        final String fixture = _readGithubFixture('rtl-blockquote-bar.md');

        // 1. Single-paragraph fast leaf (RenderMarkdownParagraph).
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView(
              fixture,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf).first,
            );
        final _RtlRecordingCanvas leafRec = _recordPaint(leaf);
        final _RecordedRect barRect = leafRec.rects.firstWhere(
          (_RecordedRect r) => (r.rect.width - 4.0).abs() < 1e-6,
        );
        expect(barRect.rect.right, closeTo(leaf.size.width, 1e-6));
        expect(barRect.rect.left, closeTo(leaf.size.width - 4.0, 1e-6));
        expect(leafRec.paragraphs.single.offset.dx, closeTo(12.0, 1e-6));

        // 2. Multi-block container blockquote.
        await tester.pumpWidget(
          _wrapRtl(
            const MarkdownView(
              '> سطر أول\n>\n> سطر ثان\n',
              theme: MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final MarkdownFlowPadding quoteContainer = tester
            .widget<MarkdownFlowPadding>(
              find.byWidgetPredicate(
                (Widget w) =>
                    w is MarkdownFlowPadding &&
                    w.decoration?.border is BorderDirectional,
              ),
            );
        final BorderDirectional border =
            quoteContainer.decoration!.border! as BorderDirectional;
        expect(border.start.width, 4.0);
        expect(border.end.width, 0.0);
        final EdgeInsets resolvedPad = quoteContainer.padding.resolve(
          TextDirection.rtl,
        );
        // The 4 px start bar and the 14 px start padding, on the right.
        expect(resolvedPad.right, 18.0);
        expect(resolvedPad.left, 12.0);

        // 3. Multi-block streaming canvas (2+ blocks so canvasFull mounts).
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append('# ع\n\n$fixture\n');
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView.streaming(
              controller: stream,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RtlRecordingCanvas canvasRec = _recordPaint(canvasBox);
        final _RecordedRect canvasBar = canvasRec.rects.firstWhere(
          (_RecordedRect r) => (r.rect.width - 4.0).abs() < 1e-6,
        );
        expect(canvasBar.rect.right, closeTo(canvasBox.size.width, 1e-6));
        expect(canvasBar.rect.left, closeTo(canvasBox.size.width - 4.0, 1e-6));
        // Second text run is the blockquote body, offset by paddingEnd (12.0).
        expect(canvasBox.debugTextRuns[1].offset.dx, closeTo(12.0, 1e-6));
      },
    );

    testWidgets(
      'rtl-alert-bar-and-corners mirrors border and radii and right-aligns nested fillWidth blocks',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping Border(left:) /
        // BorderRadius.only(topRight:) in _buildAlert, or passing
        // textMinW = 0.0 in RenderMarkdownParagraph._layoutFor when fillWidth
        // is true inside loose-width parents.
        final String fixture = _readGithubFixture(
          'rtl-alert-bar-and-corners.md',
        );
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView(
              fixture,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final MarkdownFlowPadding alertContainer = tester
            .widget<MarkdownFlowPadding>(
              find.byWidgetPredicate(
                (Widget w) =>
                    w is MarkdownFlowPadding &&
                    w.decoration?.border is BorderDirectional &&
                    w.decoration?.borderRadius is BorderRadiusDirectional,
              ),
            );
        final BoxDecoration dec = alertContainer.decoration!;
        final BorderDirectional alertBorder = dec.border! as BorderDirectional;
        expect(alertBorder.start.width, 4.0);
        expect(alertBorder.end.width, 0.0);
        final BorderRadius resolvedRadius =
            (dec.borderRadius! as BorderRadiusDirectional).resolve(
              TextDirection.rtl,
            );
        expect(resolvedRadius.topLeft, const Radius.circular(8.0));
        expect(resolvedRadius.bottomLeft, const Radius.circular(8.0));
        expect(resolvedRadius.topRight, Radius.zero);
        expect(resolvedRadius.bottomRight, Radius.zero);

        // Nested blockquote and H1 inside an RTL alert expand to cappedMaxW
        // and must lay out TextPainter at minWidth == textMaxW so RTL glyphs
        // align to the right edge rather than painting at dx == 0. The
        // alert's title leaf takes its own width in the header row.
        await tester.pumpWidget(
          _wrapRtl(
            const MarkdownView(
              '> [!NOTE]\n> > اقتباس\n>\n> # عنوان\n',
              theme: MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final List<RenderMarkdownParagraph> paras = tester
            .renderObjectList<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            )
            .where((RenderMarkdownParagraph p) => p.leafText != 'Note')
            .toList();
        expect(paras, hasLength(2));
        for (final RenderMarkdownParagraph para in paras) {
          final _RtlRecordingCanvas rec = _recordPaint(para);
          final _RecordedParagraph drawn = rec.paragraphs.single;
          final List<ui.TextBox> boxes = drawn.paragraph.getBoxesForRange(0, 3);
          expect(boxes, isNotEmpty);
          expect(boxes.first.right, greaterThan(drawn.paragraph.width * 0.5));
        }
      },
    );

    testWidgets(
      'rtl-definition-list-indent mirrors dd indentation and vertical bar',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping EdgeInsets.only(left:) or
        // Border(left:) in _buildDefinitionList.
        final String fixture = _readGithubFixture(
          'rtl-definition-list-indent.md',
        );
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView(
              fixture,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final MarkdownFlowPadding ddBarContainer = tester
            .widget<MarkdownFlowPadding>(
              find.byWidgetPredicate(
                (Widget w) =>
                    w is MarkdownFlowPadding &&
                    w.decoration?.border is BorderDirectional,
              ),
            );
        final BorderDirectional ddBorder =
            ddBarContainer.decoration!.border! as BorderDirectional;
        expect(ddBorder.start.width, 2.0);
        expect(ddBorder.end.width, 0.0);
        final EdgeInsets innerPad = ddBarContainer.padding.resolve(
          TextDirection.rtl,
        );
        // The 2 px start bar and the 10 px content padding, on the right.
        expect(innerPad.right, 12.0);
        expect(innerPad.left, 0.0);

        final MarkdownFlowPadding outerIndent = tester
            .widget<MarkdownFlowPadding>(
              find
                  .ancestor(
                    of: find.byWidget(ddBarContainer),
                    matching: find.byType(MarkdownFlowPadding),
                  )
                  .first,
            );
        final EdgeInsets resolvedIndent = outerIndent.padding.resolve(
          TextDirection.rtl,
        );
        expect(resolvedIndent.right, 16.0);
        expect(resolvedIndent.left, 0.0);
      },
    );

    testWidgets(
      'rtl-footnote-backlink-gap places ordinal gutter on right with TextAlign.end and keeps the back-link in the note text run',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping TextAlign.right on
        // footnote ordinals, or a gap widget before the back-link instead of
        // the space in the note's text.
        final String fixture = _readGithubFixture(
          'rtl-footnote-backlink-gap.md',
        );
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView(
              fixture,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final Finder ordinalFinder = find.text('1.');
        final FastMarkdownText ordinalWidget = tester.widget<FastMarkdownText>(
          ordinalFinder,
        );
        expect(ordinalWidget.resolvedTextAlign, TextAlign.end);

        final Set<RenderObject> seen = Set<RenderObject>.identity();
        final RenderParagraph note = <RenderParagraph>[
          for (final RenderObject ro in tester.allRenderObjects)
            if (seen.add(ro) &&
                ro is RenderParagraph &&
                ro.text
                    .toPlainText(includeSemanticsLabels: false)
                    .contains('↩'))
              ro,
        ].single;
        final String plain = note.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(plain, endsWith(' ↩'));
        expect(plain, isNot(contains('\uFFFC')));
        final int arrowAt = plain.lastIndexOf('↩');
        final Rect backlinkRect = note
            .getBoxesForSelection(
              TextSelection(baseOffset: arrowAt, extentOffset: arrowAt + 1),
            )
            .first
            .toRect()
            .shift(note.localToGlobal(Offset.zero));
        final Rect ordinalRect = tester.getRect(ordinalFinder);
        expect(ordinalRect.left, greaterThan(backlinkRect.right));
      },
    );

    testWidgets(
      'rtl table alignments (:---, ---, :---:, ---:) and aligned blocks follow GitHub parity across MarkdownView and MarkdownView.streaming',
      (WidgetTester tester) async {
        // Mutation that must fail this test: flipping TableAlignment.left or
        // TableAlignment.right to directional start/end in RTL across
        // _buildTable, _layoutTable, or _buildAlignedBlock; keeping
        // TextAlign.left / Alignment.centerLeft on unaligned cells; LTR-only
        // offset in RenderHorizontalOverflowBox; or omitting tableStartX / RTL
        // column order in _layoutTable and _paintLayout.
        final String fixture = _readGithubFixture(
          'rtl-unaligned-table-cells.md',
        );

        // 1. Widget MarkdownView on narrow unaligned RTL table (800px viewport).
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView(
              fixture,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
        expect(tableRect.right, closeTo(800.0, 1e-6));
        expect(tableRect.left, greaterThan(0.0));

        final Finder col0 = find.byWidgetPredicate(
          (Widget w) => w is FastMarkdownText && w.plainText == 'عمود أول',
        );
        final Finder col1 = find.byWidgetPredicate(
          (Widget w) => w is FastMarkdownText && w.plainText == 'عمود ثان',
        );
        expect(
          tester.widget<FastMarkdownText>(col0).resolvedTextAlign,
          TextAlign.start,
        );
        expect(
          tester.getTopLeft(col0).dx,
          greaterThan(tester.getTopLeft(col1).dx),
        );

        // 2. All four GFM column alignments (:---, ---, :---:, ---:) in RTL on
        // MarkdownView: :--- stays left, --- follows start (right), :---:
        // centers, and ---: stays right.
        const String fourColTable = '''
| Left | Unaligned | Centered | Right |
| :--- | --- | :---: | ---: |
| L | U | C | R |
| Wide left | Wide unaligned | Wide center | Wide right |
''';
        await tester.pumpWidget(
          _wrapRtl(
            const MarkdownView(
              fourColTable,
              theme: MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        ({
          Rect cellRect,
          double glyphLeft,
          double glyphRight,
          double innerW,
          TextAlign textAlign,
        })
        measureWidgetCell(String text) {
          final Finder cellFinder = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == text,
          );
          expect(cellFinder, findsOneWidget);
          final FastMarkdownText widget = tester.widget<FastMarkdownText>(
            cellFinder,
          );
          final Rect cellRect = tester.getRect(cellFinder);
          final RenderMarkdownParagraph para = tester
              .renderObject<RenderMarkdownParagraph>(
                find.descendant(
                  of: cellFinder,
                  matching: find.byType(MarkdownParagraphLeaf),
                ),
              );
          final _RtlRecordingCanvas rec = _recordPaint(para);
          final _RecordedParagraph drawn = rec.paragraphs.single;
          final ui.TextBox box = drawn.paragraph
              .getBoxesForRange(0, text.length)
              .single;
          return (
            cellRect: cellRect,
            glyphLeft: cellRect.left + drawn.offset.dx + box.left,
            glyphRight: cellRect.left + drawn.offset.dx + box.right,
            innerW: drawn.paragraph.width,
            textAlign: widget.resolvedTextAlign,
          );
        }

        final leftCell = measureWidgetCell('L');
        final unalignedCell = measureWidgetCell('U');
        final centeredCell = measureWidgetCell('C');
        final rightCell = measureWidgetCell('R');

        // Columns order right-to-left in RTL: Left > Unaligned > Centered > Right.
        expect(
          leftCell.cellRect.left,
          greaterThan(unalignedCell.cellRect.left),
        );
        expect(
          unalignedCell.cellRect.left,
          greaterThan(centeredCell.cellRect.left),
        );
        expect(
          centeredCell.cellRect.left,
          greaterThan(rightCell.cellRect.left),
        );

        expect(leftCell.textAlign, TextAlign.left);
        expect(unalignedCell.textAlign, TextAlign.start);
        expect(centeredCell.textAlign, TextAlign.center);
        expect(rightCell.textAlign, TextAlign.right);

        // :--- stays flush left inside its cell in RTL.
        expect(leftCell.glyphLeft, closeTo(leftCell.cellRect.left + 12.0, 1.0));
        expect(leftCell.glyphRight, lessThan(leftCell.cellRect.center.dx));

        // --- follows RTL start (flush right inside its cell).
        expect(
          unalignedCell.glyphRight,
          closeTo(unalignedCell.cellRect.right - 12.0, 1.0),
        );
        expect(
          unalignedCell.glyphLeft,
          greaterThan(unalignedCell.cellRect.center.dx),
        );

        // :---: centers inside its cell.
        expect(
          (centeredCell.glyphLeft + centeredCell.glyphRight) * 0.5,
          closeTo(centeredCell.cellRect.center.dx, 1.0),
        );
        expect(
          centeredCell.glyphLeft,
          greaterThan(centeredCell.cellRect.left + 13.0),
        );
        expect(
          centeredCell.glyphRight,
          lessThan(centeredCell.cellRect.right - 13.0),
        );

        // ---: stays flush right inside its cell in RTL.
        expect(
          rightCell.glyphRight,
          closeTo(rightCell.cellRect.right - 12.0, 1.0),
        );
        expect(rightCell.glyphLeft, greaterThan(rightCell.cellRect.center.dx));

        // 3. All four GFM column alignments in RTL on MarkdownView.streaming.
        final StreamingMarkdownController fourColStream =
            StreamingMarkdownController();
        addTearDown(fourColStream.dispose);
        fourColStream.append('# ع\n\n$fourColTable');
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView.streaming(
              controller: fourColStream,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas fourColCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        ({double left, double right, double center}) streamRunSpan(
          String text,
        ) {
          final run = fourColCanvas.debugTextRuns.firstWhere(
            (r) => r.plainText == text,
          );
          final double left = run.offset.dx;
          final double right = run.offset.dx + run.width;
          return (left: left, right: right, center: (left + right) * 0.5);
        }

        final wideL = streamRunSpan('Wide left');
        final wideU = streamRunSpan('Wide unaligned');
        final wideC = streamRunSpan('Wide center');
        final wideR = streamRunSpan('Wide right');
        final shortL = streamRunSpan('L');
        final shortU = streamRunSpan('U');
        final shortC = streamRunSpan('C');
        final shortR = streamRunSpan('R');

        expect(wideL.left, greaterThan(wideU.left));
        expect(wideU.left, greaterThan(wideC.left));
        expect(wideC.left, greaterThan(wideR.left));

        // :--- stays flush left in RTL streaming table.
        expect(shortL.left, closeTo(wideL.left, 1.0));
        expect(shortL.right, lessThan(wideL.center));

        // --- follows RTL start (flush right).
        expect(shortU.right, closeTo(wideU.right, 1.0));
        expect(shortU.left, greaterThan(wideU.center));

        // :---: centers.
        expect(shortC.center, closeTo(wideC.center, 1.0));
        expect(shortC.left, greaterThan(wideC.left + 1.0));
        expect(shortC.right, lessThan(wideC.right - 1.0));

        // ---: stays flush right in RTL streaming table.
        expect(shortR.right, closeTo(wideR.right, 1.0));
        expect(shortR.left, greaterThan(wideR.center));

        // 4. RTL <div align="left"> and <div align="right"> (single and multi
        // child) keep physical left/right placement via LTR Column axis.
        const String alignedBlocksMd = '''
<div align="left">

LeftShort

</div>

<div align="right">

RightShort

</div>

<div align="left">

LeftMulti1

LeftMulti2

</div>

<div align="right">

RightMulti1

RightMulti2

</div>
''';
        await tester.pumpWidget(
          _wrapRtl(
            const MarkdownView(
              alignedBlocksMd,
              theme: MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();

        for (final String label in const <String>[
          'LeftShort',
          'LeftMulti1',
          'LeftMulti2',
        ]) {
          final Finder finder = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == label,
          );
          expect(finder, findsOneWidget);
          expect(
            tester.widget<FastMarkdownText>(finder).resolvedTextAlign,
            TextAlign.left,
          );
          final Rect rect = tester.getRect(finder);
          expect(rect.left, closeTo(0.0, 1.0));
          expect(rect.right, lessThan(400.0));
        }

        for (final String label in const <String>[
          'RightShort',
          'RightMulti1',
          'RightMulti2',
        ]) {
          final Finder finder = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == label,
          );
          expect(finder, findsOneWidget);
          expect(
            tester.widget<FastMarkdownText>(finder).resolvedTextAlign,
            TextAlign.right,
          );
          final Rect rect = tester.getRect(finder);
          expect(rect.right, closeTo(800.0, 1.0));
          expect(rect.left, greaterThan(400.0));
        }

        // 5. Overflowing 10-column RTL table in MarkdownView anchors its right
        // (start) edge to 800.0 instead of clipping at dx == 0.0. Words are
        // joined with U+00A0 so every cell is one unbreakable run and the sum
        // of minimum column widths exceeds 800.0.
        final String wideHeader = <String>[
          for (int i = 0; i < 10; i++) 'عمود\u00A0طويل\u00A0رقم\u00A0$i',
        ].join(' | ');
        final String wideSep = List<String>.filled(10, '---').join(' | ');
        final String wideRow = <String>[
          for (int i = 0; i < 10; i++) 'قيمة\u00A0طويلة\u00A0رقم\u00A0$i',
        ].join(' | ');
        final String wideTableMd =
            '| $wideHeader |\n| $wideSep |\n| $wideRow |\n';
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView(
              wideTableMd,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final Rect wideTableRect = tester.getRect(find.byType(MarkdownTable));
        expect(wideTableRect.width, greaterThan(800.0));
        expect(wideTableRect.right, closeTo(800.0, 1e-6));

        // 6. Streaming canvas unequal-width RTL table (2+ blocks).
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append(
          '# ع\n\n| قصير | عمود طويل جداً |\n| - | - |\n| ١ | نص طويل |\n',
        );
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView.streaming(
              controller: stream,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RtlRecordingCanvas rec = _recordPaint(canvasBox);

        // Outer border rect right edge aligns to viewport right (800.0 - 0.5).
        final _RecordedRect outerBorder = rec.rects.firstWhere(
          (_RecordedRect r) => r.style == PaintingStyle.stroke,
        );
        expect(outerBorder.rect.right, closeTo(800.0 - 0.5, 1.0));
        expect(outerBorder.rect.left, greaterThan(0.0));

        // Column 0 ('قصير') sits to the right of column 1 ('عمود طويل جداً').
        final double col0Dx = canvasBox.debugTextRuns
            .firstWhere((r) => r.plainText == 'قصير')
            .offset
            .dx;
        final double col1Dx = canvasBox.debugTextRuns
            .firstWhere((r) => r.plainText == 'عمود طويل جداً')
            .offset
            .dx;
        expect(col0Dx, greaterThan(col1Dx));

        // Vertical divider line separates narrow col 0 (on right) from wide
        // col 1 (on left), so divider X is closer to right edge than left edge.
        final _RecordedLine verticalDivider = rec.lines.firstWhere(
          (_RecordedLine l) => (l.p1.dx - l.p2.dx).abs() < 1e-6,
        );
        final double tableMidX =
            (outerBorder.rect.left + outerBorder.rect.right) * 0.5;
        expect(verticalDivider.p1.dx, greaterThan(tableMidX));

        // 7. Overflowing 10-column RTL table on streaming canvas keeps col 0
        // (start edge) visible within [0, 800].
        final StreamingMarkdownController wideStream =
            StreamingMarkdownController();
        addTearDown(wideStream.dispose);
        wideStream.append('# ع\n\n$wideTableMd');
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView.streaming(
              controller: wideStream,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas wideCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final double wideCol0Dx = wideCanvas.debugTextRuns
            .firstWhere((r) => r.plainText == 'عمود\u00A0طويل\u00A0رقم\u00A00')
            .offset
            .dx;
        expect(wideCol0Dx, greaterThan(0.0));
        expect(wideCol0Dx, lessThan(800.0));
      },
    );

    testWidgets(
      'streaming canvas RTL lists and fenced code blocks mirror markers, prevent overlap, and mirror copy button',
      (WidgetTester tester) async {
        // Mutation that must fail this test: leaving markerDx = 0 in RTL,
        // leaving childMaxW = maxWidth - contentDx (= maxWidth in RTL), or
        // leaving badge on left and copy button on right in _layoutCodeBlock.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append(
          '# ع\n\n- عنصر أول\n- عنصر ثان\n\n1. واحد\n2. اثنان\n\n- [x] مهمة\n\n```dart\ncode()\n```\n',
        );
        await tester.pumpWidget(
          _wrapRtl(
            MarkdownView.streaming(
              controller: stream,
              theme: const MarkdownThemeData.light(),
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);

        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RtlRecordingCanvas rec = _recordPaint(canvasBox);

        // Unordered bullet circles sit near the right edge (800 - 9 = 791).
        expect(rec.circles, isNotEmpty);
        for (final _RecordedCircle c in rec.circles) {
          expect(c.center.dx, greaterThan(750.0));
        }

        // Task checkbox RRect sits near the right edge (800 - 16 = 784).
        final _RecordedRRect checkboxRRect = rec.rrects.firstWhere(
          (_RecordedRRect r) =>
              (r.rrect.width - 16.0).abs() < 1e-6 &&
              (r.rrect.height - 16.0).abs() < 1e-6,
        );
        expect(checkboxRRect.rrect.left, greaterThan(750.0));

        // List item text run starts at dx == 0.0 and fits within maxWidth -
        // (markerWidth + markerGap) so it never paints over the right marker.
        final ({
          String plainText,
          InlineSpan? span,
          Offset offset,
          double width,
          int lineCount,
        })
        firstListItemRun = canvasBox.debugTextRuns.firstWhere(
          (r) => r.plainText == 'عنصر أول',
        );
        expect(firstListItemRun.offset.dx, closeTo(0.0, 1e-6));
        expect(
          firstListItemRun.offset.dx + firstListItemRun.width,
          lessThanOrEqualTo(800.0 - 26.0 + 1e-3),
        );

        // Fenced code block mirrors copy button to left and badge pill to right.
        final Rect copyRect = canvasBox.debugCopyTargetRects.single;
        expect(copyRect.left, lessThan(100.0));
        final _RecordedRRect badgePill = rec.rrects.firstWhere(
          (_RecordedRRect r) =>
              r.style == PaintingStyle.fill &&
              r.rrect.width < 200.0 &&
              r.rrect.width > 20.0,
        );
        expect(badgePill.rrect.right, greaterThan(700.0));
      },
    );

    testWidgets(
      'standalone RTL media aligns to AlignmentDirectional.centerStart, details uses ◂, and Mermaid toolbar mirrors',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping Alignment.centerLeft in
        // _alignmentForTextAlign, keeping '▸' in _MarkdownDetailsBlock, or
        // keeping Positioned(right: 8.0) in BuiltInMermaidDiagram.
        const String md = '''
![صورة](https://example.com/a.png)

<details>
<summary>تفاصيل</summary>

محتوى مخفي

</details>
''';
        await tester.pumpWidget(
          _wrapRtl(
            const MarkdownView(
              md,
              theme: MarkdownThemeData.light(),
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                imagePolicy: MarkdownImagePolicy.block,
              ),
            ),
          ),
        );
        await tester.pump();

        final Align mediaAlign = tester.widget<Align>(
          find
              .ancestor(of: find.text('صورة'), matching: find.byType(Align))
              .first,
        );
        expect(mediaAlign.alignment, AlignmentDirectional.centerStart);
        final Rect placeholderRect = tester.getRect(
          find
              .ancestor(of: find.text('صورة'), matching: find.byType(Container))
              .first,
        );
        expect(placeholderRect.right, closeTo(800.0, 1e-6));

        // Closed <details> renders '◂' in RTL and '▸' in LTR.
        expect(find.text('◂'), findsOneWidget);
        expect(find.text('▸'), findsNothing);

        await tester.pumpWidget(
          _wrapRtl(
            const MarkdownView(
              md,
              theme: MarkdownThemeData.light(),
              selectable: false,
              delegates: MarkdownBuilderDelegates(
                imagePolicy: MarkdownImagePolicy.block,
              ),
            ),
            direction: TextDirection.ltr,
          ),
        );
        await tester.pump();
        expect(find.text('▸'), findsOneWidget);
        expect(find.text('◂'), findsNothing);

        // Hovered interactive Mermaid diagram positions toolbar at end (left in
        // RTL).
        await tester.pumpWidget(
          _wrapRtl(
            SizedBox(
              width: 600.0,
              height: 400.0,
              child: MarkdownView(
                '```mermaid\nflowchart LR\n  A --> B\n```',
                theme: const MarkdownThemeData.light(),
                selectable: false,
                delegates: MarkdownBuilderDelegates(
                  onTapMermaid: (BuildContext ctx, MarkdownMermaidDiagram d) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();
        await mouse.moveTo(
          tester.getCenter(find.byType(BuiltInMermaidDiagram)),
        );
        await tester.pump();

        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        final PositionedDirectional toolbarPos = tester
            .widget<PositionedDirectional>(
              find
                  .ancestor(
                    of: find.bySemanticsLabel('Expand diagram'),
                    matching: find.byType(PositionedDirectional),
                  )
                  .first,
            );
        expect(toolbarPos.end, 8.0);
        final Rect expandRect = tester.getRect(
          find.bySemanticsLabel('Expand diagram'),
        );
        expect(expandRect.left, lessThan(200.0));
      },
    );
  });
}
