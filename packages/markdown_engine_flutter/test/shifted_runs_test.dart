import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show HitTestEntry, PointerDeviceKind, TapGestureRecognizer;
import 'package:flutter/material.dart'
    show MaterialApp, Scaffold, SelectionArea;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        RenderBox,
        RenderParagraph,
        RenderProxyBox,
        RenderRepaintBoundary,
        SelectAllSelectionEvent,
        SelectWordSelectionEvent,
        Selectable,
        SelectedContent,
        SelectionEdgeUpdateEvent,
        SelectionGeometry,
        SelectionRegistrar,
        SelectionStatus,
        TextParentData;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ParagraphNode, SubscriptNode, SuperscriptNode, TextNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/raw_inline_directive.dart'
    show maxInlineHtmlWidgetDepth;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        MarkdownParagraphLeaf,
        MarkdownRichText,
        RenderMarkdownParagraph,
        createMarkdownRichText,
        debugHasParagraphMirrorPainter,
        debugParagraphLayoutVersion,
        debugParagraphTables,
        debugRtlPlaceholderProbeCount,
        debugRtlPlaceholderSlots,
        debugSetParagraphTables,
        markdownTextLayoutOf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show
        InlineControlKind,
        InlineControlScope,
        InlineRunControl,
        InlineRunTables;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/shifted_runs.dart'
    show
        ShiftedRun,
        ShiftedRunGeometry,
        debugResetShiftedRunGeometryCount,
        debugShiftedRunGeometryCount,
        maxShiftedRunsPerParagraph,
        paintParagraphText,
        shiftedCaretDy;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show
        MarkdownMirroredText,
        MarkdownTextLayout,
        RenderParagraphLayout,
        TextPainterLayout,
        lineIndexForBox;

const Color _inkColor = Color(0xFF000000);
const Color _bgColor = Color(0xFFFFFFFF);
const Color _mirrorColor = Color(0xFFFF0000);

const TextStyle _ahem16 = TextStyle(
  inherit: false,
  fontFamily: 'Ahem',
  fontSize: 16.0,
  height: 1.0,
  color: _inkColor,
);

const TextStyle _ahem16Loose = TextStyle(
  inherit: false,
  fontFamily: 'Ahem',
  fontSize: 16.0,
  height: 1.5,
  color: _inkColor,
);

Future<Uint8List> _captureBoundaryPixels(
  WidgetTester tester,
  GlobalKey boundaryKey, {
  double pixelRatio = 1.0,
}) async {
  final RenderRepaintBoundary boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData? bytes = await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      return await image.toByteData();
    } finally {
      image.dispose();
    }
  });
  return bytes!.buffer.asUint8List();
}

Color _pixelInBoundary(
  Uint8List rgba,
  GlobalKey boundaryKey,
  RenderBox paragraphBox,
  Offset localInParagraph, {
  double pixelRatio = 1.0,
}) {
  final RenderBox boundaryBox =
      boundaryKey.currentContext!.findRenderObject()! as RenderBox;
  final Offset localInBoundary =
      paragraphBox.localToGlobal(localInParagraph) -
      boundaryBox.localToGlobal(Offset.zero);
  final int width = (boundaryBox.size.width * pixelRatio).round();
  final int x = (localInBoundary.dx * pixelRatio).floor();
  final int y = (localInBoundary.dy * pixelRatio).floor();
  final int i = (y * width + x) * 4;
  return Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]);
}

Color _pixelInImage(Uint8List rgba, int imageWidth, int x, int y) {
  final int i = (y * imageWidth + x) * 4;
  return Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]);
}

bool _isDarkInk(Color c) =>
    (c.r * 255).round() < 40 &&
    (c.g * 255).round() < 40 &&
    (c.b * 255).round() < 40;

bool _isWhiteBg(Color c) =>
    (c.r * 255).round() > 240 &&
    (c.g * 255).round() > 240 &&
    (c.b * 255).round() > 240;

bool _isRedInk(Color c) =>
    (c.r * 255).round() > 220 &&
    (c.g * 255).round() < 40 &&
    (c.b * 255).round() < 40;

Finder _findMarkdownRichParagraph() => find.descendant(
  of: find.byType(MarkdownRichText),
  matching: find.byWidgetPredicate((Widget widget) => widget is RichText),
);

final class _RecordingRegistrar extends SelectionRegistrar {
  final List<Selectable> selectables = <Selectable>[];

  @override
  void add(Selectable selectable) {
    selectables.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    selectables.remove(selectable);
  }
}

final class _HitCountingBox extends SingleChildRenderObjectWidget {
  const _HitCountingBox({required this.onHitTest, required super.child});

  final VoidCallback onHitTest;

  @override
  _RenderHitCountingBox createRenderObject(BuildContext context) =>
      _RenderHitCountingBox(onHitTest);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHitCountingBox renderObject,
  ) {
    renderObject.onHitTest = onHitTest;
  }
}

final class _RenderHitCountingBox extends RenderProxyBox {
  _RenderHitCountingBox(this.onHitTest);

  VoidCallback onHitTest;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    onHitTest();
    return super.hitTest(result, position: position);
  }
}

void main() {
  group('InlineRunTables and ShiftedRun value semantics', () {
    test('nested ShiftedRun sums vertical shifts across text scales', () {
      const ShiftedRun nested = ShiftedRun(
        start: 1,
        end: 2,
        factor: -0.3,
        baseFontSize: 16.0,
        extraTerms: <(double, double)>[(-0.3, 12.0)],
      );
      expect(
        nested.resolveDy(TextScaler.noScaling),
        closeTo(-0.3 * 16.0 - 0.3 * 12.0, 1e-6),
      );
      expect(
        nested.resolveDy(const TextScaler.linear(2.0)),
        closeTo(-0.3 * 32.0 - 0.3 * 24.0, 1e-6),
      );

      const InlineRunTables a = InlineRunTables(
        shiftedRuns: <ShiftedRun>[nested],
        controls: <InlineRunControl>[
          InlineRunControl(id: 'c1', start: 1, end: 2),
        ],
      );
      const InlineRunTables b = InlineRunTables(
        shiftedRuns: <ShiftedRun>[nested],
        controls: <InlineRunControl>[
          InlineRunControl(id: 'c2', start: 1, end: 2),
        ],
      );
      expect(InlineRunTables.empty.isEmpty, isTrue);
      expect(a.isNotEmpty, isTrue);
      expect(a.sameShifts(b), isTrue);
      expect(a == b, isFalse);
      expect(
        a ==
            const InlineRunTables(
              shiftedRuns: <ShiftedRun>[nested],
              controls: <InlineRunControl>[
                InlineRunControl(id: 'c1', start: 1, end: 2),
              ],
            ),
        isTrue,
      );
    });

    // Mutation that reddens this test: ignore position.affinity in
    // shiftedCaretDy -> upstream at run.end returns 0.0 instead of dy, and
    // upstream at run.start returns dy instead of 0.0.
    test('shiftedCaretDy distinguishes upstream and downstream affinity at run boundaries', () {
      const List<ShiftedRun> runs = <ShiftedRun>[
        ShiftedRun(start: 1, end: 2, factor: -0.3, baseFontSize: 16.0),
      ];
      expect(
        shiftedCaretDy(
          runs,
          const TextPosition(offset: 1),
          TextScaler.noScaling,
        ),
        closeTo(-4.8, 1e-6),
      );
      expect(
        shiftedCaretDy(
          runs,
          const TextPosition(offset: 1, affinity: TextAffinity.upstream),
          TextScaler.noScaling,
        ),
        closeTo(0.0, 1e-6),
      );
      expect(
        shiftedCaretDy(
          runs,
          const TextPosition(offset: 2),
          TextScaler.noScaling,
        ),
        closeTo(0.0, 1e-6),
      );
      expect(
        shiftedCaretDy(
          runs,
          const TextPosition(offset: 2, affinity: TextAffinity.upstream),
          TextScaler.noScaling,
        ),
        closeTo(-4.8, 1e-6),
      );
      expect(
        shiftedCaretDy(
          runs,
          const TextPosition(offset: 2, affinity: TextAffinity.upstream),
          const TextScaler.linear(2.0),
        ),
        closeTo(-9.6, 1e-6),
      );
      expect(
        shiftedCaretDy(
          runs,
          const TextPosition(offset: 0, affinity: TextAffinity.upstream),
          TextScaler.noScaling,
        ),
        closeTo(0.0, 1e-6),
      );
    });
  });

  group('Two-pass scissor clip and vertical translation painting', () {
    Future<void> verifyShiftedPainting(
      WidgetTester tester, {
      required bool useRichParagraph,
      required TextScaler textScaler,
    }) async {
      final GlobalKey boundaryKey = GlobalKey();
      const InlineRunTables tables = InlineRunTables(
        shiftedRuns: <ShiftedRun>[
          ShiftedRun(start: 1, end: 2, factor: -0.38, baseFontSize: 16.0),
        ],
      );
      const TextSpan span = TextSpan(text: 'x2y', style: _ahem16);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(textScaler: textScaler),
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: _bgColor,
                  child: SizedBox(
                    width: 240.0,
                    height: 120.0,
                    child: Padding(
                      padding: const EdgeInsets.all(32.0),
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: useRichParagraph
                            ? createMarkdownRichText(
                                span,
                                style: _ahem16,
                                textDirection: TextDirection.ltr,
                                textScaler: textScaler,
                                tables: tables,
                              )
                            : MarkdownParagraphLeaf(
                                text: span,
                                plainText: 'x2y',
                                textAlign: TextAlign.start,
                                textDirection: TextDirection.ltr,
                                textScaler: textScaler,
                                tables: tables,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final RenderBox paragraphBox = useRichParagraph
          ? tester.renderObject<RenderParagraph>(_findMarkdownRichParagraph())
          : tester.renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
      final Uint8List rgba = await _captureBoundaryPixels(tester, boundaryKey);

      final double cell = textScaler.scale(16.0);
      final double dy = -0.38 * cell;

      // Raised '2' above y = 0 (at 75% of |dy| above top, which is past the
      // unscaled shift height when textScaler == 2.0).
      final Color raisedInk = _pixelInBoundary(
        rgba,
        boundaryKey,
        paragraphBox,
        Offset(cell * 1.5, dy * 0.75),
      );
      expect(
        _isDarkInk(raisedInk),
        isTrue,
        reason:
            'Raised glyph must draw ink at shifted top (color: $raisedInk, '
            'rich: $useRichParagraph, scaler: $textScaler)',
      );

      // Vacated unshifted baseline slot of '2' (below cell + dy).
      final Color vacatedSlot = _pixelInBoundary(
        rgba,
        boundaryKey,
        paragraphBox,
        Offset(cell * 1.5, cell - 2.0),
      );
      expect(
        _isWhiteBg(vacatedSlot),
        isTrue,
        reason:
            'Pass 1 scissor clip must exclude vacated baseline slot '
            '(color: $vacatedSlot, rich: $useRichParagraph, scaler: $textScaler)',
      );

      // Unshifted neighbours 'x' and 'y' stay at the baseline with no raised
      // ink above y = 0.
      expect(
        _isDarkInk(
          _pixelInBoundary(
            rgba,
            boundaryKey,
            paragraphBox,
            Offset(cell * 0.5, cell - 2.0),
          ),
        ),
        isTrue,
      );
      expect(
        _isWhiteBg(
          _pixelInBoundary(
            rgba,
            boundaryKey,
            paragraphBox,
            Offset(cell * 0.5, dy * 0.5),
          ),
        ),
        isTrue,
      );
      expect(
        _isDarkInk(
          _pixelInBoundary(
            rgba,
            boundaryKey,
            paragraphBox,
            Offset(cell * 2.5, cell - 2.0),
          ),
        ),
        isTrue,
      );
      expect(
        _isWhiteBg(
          _pixelInBoundary(
            rgba,
            boundaryKey,
            paragraphBox,
            Offset(cell * 2.5, dy * 0.5),
          ),
        ),
        isTrue,
      );
    }

    // Mutations that redden this test:
    // (a) Skip Pass 2 in paintParagraphText -> raisedInk is white.
    // (b) Omit Pass 1 scissor exclusion over sourceRect -> vacatedSlot is dark.
    // (c) Compute dy from unscaled baseFontSize -> at 2x scale raisedInk at
    //     dy * 0.75 (-9.12 px) is white because unscaled shift ends at -6.08 px.
    testWidgets(
      'paints shifted glyph and excludes baseline slot on leaf and rich paths at 1x and 2x scale',
      (WidgetTester tester) async {
        await verifyShiftedPainting(
          tester,
          useRichParagraph: false,
          textScaler: TextScaler.noScaling,
        );
        await verifyShiftedPainting(
          tester,
          useRichParagraph: true,
          textScaler: TextScaler.noScaling,
        );
        await verifyShiftedPainting(
          tester,
          useRichParagraph: false,
          textScaler: const TextScaler.linear(2.0),
        );
        await verifyShiftedPainting(
          tester,
          useRichParagraph: true,
          textScaler: const TextScaler.linear(2.0),
        );
      },
    );

    // Mutation that reddens this test: delete the inter-region Pass-1 scissor
    // loop in ShiftedRunGeometry.compute -> the unshifted 'b' between '2' and
    // '3' is not painted at its baseline slot (40, 14).
    testWidgets(
      'paints two shifted runs on one line with inter-region glyph at baseline and vacated slots clear',
      (WidgetTester tester) async {
        Future<void> verifyTwoRuns({required bool useRichParagraph}) async {
          final GlobalKey boundaryKey = GlobalKey();
          const InlineRunTables tables = InlineRunTables(
            shiftedRuns: <ShiftedRun>[
              ShiftedRun(start: 1, end: 2, factor: -0.38, baseFontSize: 16.0),
              ShiftedRun(start: 3, end: 4, factor: -0.38, baseFontSize: 16.0),
            ],
          );
          const TextSpan span = TextSpan(text: 'a2b3c', style: _ahem16);

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                alignment: Alignment.topLeft,
                child: RepaintBoundary(
                  key: boundaryKey,
                  child: ColoredBox(
                    color: _bgColor,
                    child: SizedBox(
                      width: 240.0,
                      height: 120.0,
                      child: Padding(
                        padding: const EdgeInsets.all(32.0),
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: useRichParagraph
                              ? createMarkdownRichText(
                                  span,
                                  style: _ahem16,
                                  textDirection: TextDirection.ltr,
                                  textScaler: TextScaler.noScaling,
                                  tables: tables,
                                )
                              : MarkdownParagraphLeaf(
                                  text: span,
                                  plainText: 'a2b3c',
                                  textAlign: TextAlign.start,
                                  textDirection: TextDirection.ltr,
                                  textScaler: TextScaler.noScaling,
                                  tables: tables,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final RenderBox paragraphBox = useRichParagraph
              ? tester.renderObject<RenderParagraph>(
                  _findMarkdownRichParagraph(),
                )
              : tester.renderObject<RenderMarkdownParagraph>(
                  find.byType(MarkdownParagraphLeaf),
                );
          final Uint8List rgba = await _captureBoundaryPixels(
            tester,
            boundaryKey,
          );

          Color sample(double x, double y) =>
              _pixelInBoundary(rgba, boundaryKey, paragraphBox, Offset(x, y));

          // 'a' at [0, 16]: unshifted baseline ink, white above.
          expect(_isDarkInk(sample(8.0, 14.0)), isTrue);
          expect(_isWhiteBg(sample(8.0, -3.0)), isTrue);
          // '2' at [16, 32]: raised ink at -4.5, vacated baseline white.
          expect(_isDarkInk(sample(24.0, -4.5)), isTrue);
          expect(_isWhiteBg(sample(24.0, 14.0)), isTrue);
          // 'b' at [32, 48] between the two shifted runs: baseline ink, no
          // raised ink above.
          expect(_isDarkInk(sample(40.0, 14.0)), isTrue);
          expect(_isWhiteBg(sample(40.0, -3.0)), isTrue);
          // '3' at [48, 64]: raised ink at -4.5, vacated baseline white.
          expect(_isDarkInk(sample(56.0, -4.5)), isTrue);
          expect(_isWhiteBg(sample(56.0, 14.0)), isTrue);
          // 'c' at [64, 80]: unshifted baseline ink, white above.
          expect(_isDarkInk(sample(72.0, 14.0)), isTrue);
          expect(_isWhiteBg(sample(72.0, -3.0)), isTrue);
        }

        await verifyTwoRuns(useRichParagraph: false);
        await verifyTwoRuns(useRichParagraph: true);
      },
    );
  });

  testWidgets(
    'a shift change that arrives while text layout is pending waits for the next layout before it touches selection geometry',
    (WidgetTester tester) async {
      const String rtlWord = 'مرجع';
      const TextSpan span = TextSpan(
        style: _ahem16,
        children: <InlineSpan>[
          TextSpan(text: rtlWord),
          WidgetSpan(
            alignment: ui.PlaceholderAlignment.top,
            child: SizedBox(width: 12.0, height: 16.0),
          ),
          TextSpan(text: ' $rtlWord'),
          WidgetSpan(
            alignment: ui.PlaceholderAlignment.top,
            child: SizedBox(width: 28.0, height: 16.0),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  width: 400.0,
                  child: SelectionArea(
                    child: createMarkdownRichText(
                      span,
                      style: _ahem16,
                      textDirection: TextDirection.rtl,
                      textScaler: TextScaler.noScaling,
                      selectionColor: const Color(0x330000FF),
                      tables: InlineRunTables.empty,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final RenderParagraph rich = tester.renderObject<RenderParagraph>(
        _findMarkdownRichParagraph(),
      );
      final SelectionContainer container = tester.widget<SelectionContainer>(
        find.descendant(
          of: find.byType(MarkdownRichText),
          matching: find.byType(SelectionContainer),
        ),
      );
      final StaticSelectionContainerDelegate delegate =
          container.delegate! as StaticSelectionContainerDelegate;
      delegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
      await tester.pump();
      expect(delegate.value.hasSelection, isTrue);
      final Selectable fragmentBefore = delegate.selectables.first;

      // Both properties change outside a frame, so the paragraph keeps its
      // size while its layout is dirty.
      rich.textScaler = const TextScaler.linear(2.0);
      debugSetParagraphTables(
        rich,
        const InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 4, end: 5, factor: -0.5, baseFontSize: 16.0),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      // The selectable fragments are not rebuilt while layout is pending.
      expect(identical(delegate.selectables.first, fragmentBefore), isTrue);

      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      // The next layout refreshes them and the selection survives.
      expect(identical(delegate.selectables.first, fragmentBefore), isFalse);
      expect(delegate.value.hasSelection, isTrue);
      expect(
        rich
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 5),
            )
            .isNotEmpty,
        isTrue,
      );
    },
  );

  group('MarkdownTextLayout parity and mirror painting', () {
    testWidgets(
      'TextPainterLayout and RenderParagraphLayout agree on all geometry queries',
      (WidgetTester tester) async {
        const String sample = 'abcd efgh\nijkl';
        const TextSpan span = TextSpan(text: sample, style: _ahem16Loose);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 200.0,
                  child: MarkdownParagraphLeaf(
                    text: span,
                    plainText: sample,
                    textAlign: TextAlign.start,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                  ),
                ),
                SizedBox(
                  width: 200.0,
                  child: createMarkdownRichText(
                    span,
                    style: _ahem16Loose,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                  ),
                ),
              ],
            ),
          ),
        );

        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final MarkdownTextLayout? leafLayout = markdownTextLayoutOf(leaf);
        final MarkdownTextLayout? richLayout = markdownTextLayoutOf(rich);
        expect(leafLayout, isA<TextPainterLayout>());
        expect(richLayout, isA<RenderParagraphLayout>());

        expect(leafLayout!.textLength, sample.length);
        expect(richLayout!.textLength, sample.length);
        expect(leafLayout.textScaler, TextScaler.noScaling);
        expect(richLayout.textScaler, TextScaler.noScaling);
        expect(leafLayout.textDirection, TextDirection.ltr);
        expect(richLayout.textDirection, TextDirection.ltr);

        final List<ui.LineMetrics> leafLines = leafLayout.lineMetrics;
        final List<ui.LineMetrics> richLines = richLayout.lineMetrics;
        expect(leafLines.length, 2);
        expect(richLines.length, leafLines.length);
        for (int i = 0; i < leafLines.length; i++) {
          expect(richLines[i].ascent, closeTo(leafLines[i].ascent, 1e-3));
          expect(richLines[i].descent, closeTo(leafLines[i].descent, 1e-3));
          expect(richLines[i].height, closeTo(leafLines[i].height, 1e-3));
          expect(richLines[i].baseline, closeTo(leafLines[i].baseline, 1e-3));
          expect(richLines[i].width, closeTo(leafLines[i].width, 1e-3));
          expect(richLines[i].left, closeTo(leafLines[i].left, 1e-3));
        }

        for (final (int start, int end) in <(int, int)>[
          (0, 4),
          (5, 9),
          (10, 14),
        ]) {
          final List<ui.TextBox> a = leafLayout.boxesForRange(start, end);
          final List<ui.TextBox> b = richLayout.boxesForRange(start, end);
          expect(b.length, a.length);
          for (int i = 0; i < a.length; i++) {
            expect(b[i].left, closeTo(a[i].left, 1e-3));
            expect(b[i].top, closeTo(a[i].top, 1e-3));
            expect(b[i].right, closeTo(a[i].right, 1e-3));
            expect(b[i].bottom, closeTo(a[i].bottom, 1e-3));
            expect(b[i].direction, a[i].direction);
          }
        }

        for (final Offset probe in const <Offset>[
          Offset(24.0, 12.0),
          Offset(24.0, 36.0),
        ]) {
          expect(
            richLayout.positionForOffset(probe),
            leafLayout.positionForOffset(probe),
          );
          final ui.GlyphInfo? ga = leafLayout.glyphAt(probe);
          final ui.GlyphInfo? gb = richLayout.glyphAt(probe);
          expect(ga, isNotNull);
          expect(gb, isNotNull);
          expect(
            gb!.graphemeClusterCodeUnitRange,
            ga!.graphemeClusterCodeUnitRange,
          );
          expect(
            gb.graphemeClusterLayoutBounds.left,
            closeTo(ga.graphemeClusterLayoutBounds.left, 1e-3),
          );
          expect(
            gb.graphemeClusterLayoutBounds.top,
            closeTo(ga.graphemeClusterLayoutBounds.top, 1e-3),
          );
          expect(
            gb.graphemeClusterLayoutBounds.right,
            closeTo(ga.graphemeClusterLayoutBounds.right, 1e-3),
          );
          expect(
            gb.graphemeClusterLayoutBounds.bottom,
            closeTo(ga.graphemeClusterLayoutBounds.bottom, 1e-3),
          );
        }

        for (final TextPosition pos in const <TextPosition>[
          TextPosition(offset: 2),
          TextPosition(offset: 11),
        ]) {
          final Offset ca = leafLayout.caretOffset(pos);
          final Offset cb = richLayout.caretOffset(pos);
          expect(cb.dx, closeTo(ca.dx, 1e-3));
          expect(cb.dy, closeTo(ca.dy, 1e-3));
          expect(
            richLayout.caretHeight(pos),
            closeTo(leafLayout.caretHeight(pos), 1e-3),
          );
        }
      },
    );

    // Mutation that reddens this test: return an empty list from
    // TextPainterLayout.placeholderBoxes or RenderParagraphLayout.placeholderBoxes.
    testWidgets(
      'placeholderBoxes returns non-empty boxes for WidgetSpan on both layout implementations',
      (WidgetTester tester) async {
        const TextSpan spanWithPlaceholder = TextSpan(
          style: _ahem16,
          children: <InlineSpan>[
            TextSpan(text: 'x'),
            WidgetSpan(
              alignment: ui.PlaceholderAlignment.bottom,
              child: SizedBox(width: 20.0, height: 16.0),
            ),
            TextSpan(text: 'y'),
          ],
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: createMarkdownRichText(
                spanWithPlaceholder,
                style: _ahem16,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
              ),
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final MarkdownTextLayout richLayout = markdownTextLayoutOf(rich)!;
        expect(richLayout, isA<RenderParagraphLayout>());
        expect(richLayout.placeholderBoxes, hasLength(1));
        expect(richLayout.placeholderBoxes.single.left, closeTo(16.0, 0.1));
        expect(richLayout.placeholderBoxes.single.right, closeTo(36.0, 0.1));

        final TextPainter tp = TextPainter(
          text: spanWithPlaceholder,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
        );
        addTearDown(tp.dispose);
        const List<PlaceholderDimensions> dims = <PlaceholderDimensions>[
          PlaceholderDimensions(
            size: Size(20.0, 16.0),
            alignment: ui.PlaceholderAlignment.bottom,
          ),
        ];
        tp.setPlaceholderDimensions(dims);
        tp.layout(maxWidth: 200.0);
        final TextPainterLayout tpLayout = TextPainterLayout(
          textPainter: tp,
          minWidth: () => 0.0,
          maxWidth: () => 200.0,
          codeTabStops: () => false,
          textLength: () => 3,
          layoutVersion: () => 1,
          placeholderDimensions: () => dims,
        );
        addTearDown(tpLayout.dispose);
        expect(tpLayout.placeholderBoxes, hasLength(1));
        expect(tpLayout.placeholderBoxes.single.left, closeTo(16.0, 0.1));
        expect(tpLayout.placeholderBoxes.single.right, closeTo(36.0, 0.1));
      },
    );

    testWidgets(
      'unshifted rich paragraph allocates zero mirror TextPainter across build, layout, paint, and tap',
      (WidgetTester tester) async {
        int taps = 0;
        final TapGestureRecognizer recognizer = TapGestureRecognizer()
          ..onTap = () => taps++;
        addTearDown(recognizer.dispose);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: createMarkdownRichText(
                TextSpan(text: 'tap', style: _ahem16, recognizer: recognizer),
                style: _ahem16,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
              ),
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        expect(debugHasParagraphMirrorPainter(rich), isFalse);

        final Offset center = rich.localToGlobal(const Offset(24.0, 8.0));
        await tester.tapAt(center);
        await tester.pump();
        expect(taps, 1);
        expect(debugHasParagraphMirrorPainter(rich), isFalse);
      },
    );

    // Mutation that reddens this test: remove the early return at the top of
    // _SafeRenderParagraph.hitTestChildren (or run the child walk before it) ->
    // hitting the link span visits the child or allocates the mirror painter,
    // or hitting unlinked text visits the child twice.
    testWidgets(
      'unshifted rich paragraph with WidgetSpan and link hits each target once without double-walking or allocating mirror',
      (WidgetTester tester) async {
        int widgetTaps = 0;
        int linkTaps = 0;
        int childHitChecks = 0;
        final TapGestureRecognizer linkRecognizer = TapGestureRecognizer()
          ..onTap = () => linkTaps++;
        addTearDown(linkRecognizer.dispose);
        final TextSpan linkSpan = TextSpan(
          text: 'a',
          recognizer: linkRecognizer,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: createMarkdownRichText(
                TextSpan(
                  style: _ahem16,
                  children: <InlineSpan>[
                    linkSpan,
                    WidgetSpan(
                      alignment: ui.PlaceholderAlignment.top,
                      child: _HitCountingBox(
                        onHitTest: () => childHitChecks++,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => widgetTaps++,
                          child: const SizedBox(width: 16.0, height: 16.0),
                        ),
                      ),
                    ),
                    const TextSpan(text: 'z'),
                  ],
                ),
                style: _ahem16,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
              ),
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final RenderBox inlineChild = rich.firstChild!;

        childHitChecks = 0;
        final BoxHitTestResult childHit = BoxHitTestResult();
        expect(
          rich.hitTest(childHit, position: const Offset(24.0, 8.0)),
          isTrue,
        );
        expect(childHitChecks, 1);
        expect(
          childHit.path
              .where((HitTestEntry e) => identical(e.target, inlineChild))
              .length,
          1,
        );
        expect(debugHasParagraphMirrorPainter(rich), isFalse);

        childHitChecks = 0;
        final BoxHitTestResult linkHit = BoxHitTestResult();
        expect(rich.hitTest(linkHit, position: const Offset(8.0, 8.0)), isTrue);
        expect(
          linkHit.path
              .where((HitTestEntry e) => identical(e.target, linkSpan))
              .length,
          1,
        );
        expect(childHitChecks, 0);
        expect(debugHasParagraphMirrorPainter(rich), isFalse);

        childHitChecks = 0;
        final BoxHitTestResult plainHit = BoxHitTestResult();
        expect(
          rich.hitTest(plainHit, position: const Offset(40.0, 8.0)),
          isTrue,
        );
        expect(childHitChecks, 0);
        expect(debugHasParagraphMirrorPainter(rich), isFalse);

        await tester.tapAt(rich.localToGlobal(const Offset(24.0, 8.0)));
        await tester.pump();
        expect(widgetTaps, 1);

        await tester.tapAt(rich.localToGlobal(const Offset(8.0, 8.0)));
        await tester.pump();
        expect(linkTaps, 1);
        expect(debugHasParagraphMirrorPainter(rich), isFalse);
      },
    );

    // Mutation that reddens this test: delete the `if (shiftsChanged)` body in
    // _SafeRenderParagraph.set tables or RenderMarkdownParagraph.set tables (or
    // skip refreshing selectable fragments on shift-only updates).
    testWidgets(
      'shift-only InlineRunTables update repaints and refreshes geometry, children, and selectables without re-running text layout',
      (WidgetTester tester) async {
        final GlobalKey boundaryKey = GlobalKey();
        final _RecordingRegistrar leafRegistrar = _RecordingRegistrar();
        const TextSpan leafSpan = TextSpan(text: 'x2y', style: _ahem16);
        const TextSpan richSpan = TextSpan(
          style: _ahem16,
          children: <InlineSpan>[
            TextSpan(text: 'x2y'),
            WidgetSpan(
              alignment: ui.PlaceholderAlignment.top,
              child: SizedBox(width: 16.0, height: 16.0),
            ),
          ],
        );

        Widget buildHost(
          InlineRunTables leafTables,
          InlineRunTables richTables,
        ) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: _bgColor,
                  child: SizedBox(
                    width: 240.0,
                    height: 180.0,
                    child: Padding(
                      padding: const EdgeInsets.all(32.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          MarkdownParagraphLeaf(
                            text: leafSpan,
                            plainText: 'x2y',
                            textAlign: TextAlign.start,
                            textDirection: TextDirection.ltr,
                            textScaler: TextScaler.noScaling,
                            registrar: leafRegistrar,
                            selectionColor: const Color(0x330000FF),
                            tables: leafTables,
                          ),
                          const SizedBox(height: 32.0),
                          SelectionArea(
                            child: createMarkdownRichText(
                              richSpan,
                              style: _ahem16,
                              textDirection: TextDirection.ltr,
                              textScaler: TextScaler.noScaling,
                              selectionColor: const Color(0x330000FF),
                              tables: richTables,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(
          buildHost(InlineRunTables.empty, InlineRunTables.empty),
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final int leafVersionBefore = debugParagraphLayoutVersion(leaf);
        final int richVersionBefore = debugParagraphLayoutVersion(rich);

        final Selectable leafSelectable = leafRegistrar.selectables.single;
        final SelectionContainer richContainer = tester
            .widget<SelectionContainer>(
              find.descendant(
                of: find.byType(MarkdownRichText),
                matching: find.byType(SelectionContainer),
              ),
            );
        final StaticSelectionContainerDelegate richDelegate =
            richContainer.delegate! as StaticSelectionContainerDelegate;

        // Establish active selections and populate cached selectable bounds
        // before applying the shift-only update.
        leafSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(
            globalPosition: leaf.localToGlobal(const Offset(17.0, 8.0)),
          ),
        );
        leafSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: leaf.localToGlobal(const Offset(31.0, 8.0)),
          ),
        );
        richDelegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
        await tester.pump();

        expect(leafSelectable.boundingBoxes.single.top, closeTo(0.0, 0.1));
        expect(
          leafSelectable.value.selectionRects.single.top,
          closeTo(0.0, 0.1),
        );
        expect(
          richDelegate.selectables.first.boundingBoxes.single.top,
          closeTo(0.0, 0.1),
        );
        expect(richDelegate.value.selectionRects.single.top, closeTo(0.0, 0.1));
        expect(
          (rich.firstChild!.parentData! as TextParentData).offset!.dy,
          closeTo(0.0, 0.1),
        );

        final Uint8List rgbaBefore = await _captureBoundaryPixels(
          tester,
          boundaryKey,
        );
        expect(
          _isWhiteBg(
            _pixelInBoundary(
              rgbaBefore,
              boundaryKey,
              leaf,
              const Offset(24.0, -4.5),
            ),
          ),
          isTrue,
        );
        expect(
          _isWhiteBg(
            _pixelInBoundary(
              rgbaBefore,
              boundaryKey,
              rich,
              const Offset(24.0, -4.5),
            ),
          ),
          isTrue,
        );

        // Shift-only update A (no text layout change).
        const InlineRunTables leafShiftA = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.38, baseFontSize: 16.0),
          ],
        );
        const InlineRunTables richShiftA = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.38, baseFontSize: 16.0),
            ShiftedRun(start: 3, end: 4, factor: -0.5, baseFontSize: 16.0),
          ],
        );
        await tester.pumpWidget(buildHost(leafShiftA, richShiftA));
        await tester.pump();

        expect(debugParagraphLayoutVersion(leaf), leafVersionBefore);
        expect(debugParagraphLayoutVersion(rich), richVersionBefore);

        final List<ui.TextBox> richBoxesA = rich.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3),
        );
        expect(richBoxesA.length, 3);
        expect(richBoxesA[1].top, closeTo(-6.08, 0.1));
        expect(leaf.textRangeRect(1, 2)!.top, closeTo(-6.08, 0.1));
        expect(
          (rich.firstChild!.parentData! as TextParentData).offset!.dy,
          closeTo(-8.0, 0.1),
        );

        expect(leafSelectable.boundingBoxes.single.top, closeTo(-6.08, 0.1));
        expect(
          leafSelectable.value.selectionRects.single.top,
          closeTo(-6.08, 0.1),
        );
        expect(
          leafSelectable.value.endSelectionPoint!.localPosition.dy,
          closeTo(16.0 - 6.08, 0.1),
        );
        final List<Rect> richBoundsA =
            richDelegate.selectables.first.boundingBoxes;
        expect(richBoundsA.length, 3);
        expect(richBoundsA[1].top, closeTo(-6.08, 0.1));
        final List<Rect> richFragmentRectsA =
            richDelegate.selectables.first.value.selectionRects;
        expect(richFragmentRectsA.length, 3);
        expect(richFragmentRectsA[1].top, closeTo(-6.08, 0.1));
        // The container clips the rects it reports to its own bounds, so the
        // raised glyph's rect reaches the container top and ends at the
        // shifted bottom.
        expect(richDelegate.value.selectionRects.length, 3);
        expect(richDelegate.value.selectionRects[1].top, closeTo(0.0, 0.1));
        expect(
          richDelegate.value.selectionRects[1].bottom,
          closeTo(16.0 - 6.08, 0.1),
        );

        final Uint8List rgbaA = await _captureBoundaryPixels(
          tester,
          boundaryKey,
        );
        for (final RenderBox target in <RenderBox>[leaf, rich]) {
          expect(
            _isDarkInk(
              _pixelInBoundary(
                rgbaA,
                boundaryKey,
                target,
                const Offset(24.0, -4.5),
              ),
            ),
            isTrue,
          );
          expect(
            _isWhiteBg(
              _pixelInBoundary(
                rgbaA,
                boundaryKey,
                target,
                const Offset(24.0, 14.0),
              ),
            ),
            isTrue,
          );
        }

        // Shift-only update B (replacing an already-cached shifted geometry).
        const InlineRunTables leafShiftB = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.6, baseFontSize: 16.0),
          ],
        );
        const InlineRunTables richShiftB = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.6, baseFontSize: 16.0),
            ShiftedRun(start: 3, end: 4, factor: -0.75, baseFontSize: 16.0),
          ],
        );
        await tester.pumpWidget(buildHost(leafShiftB, richShiftB));
        await tester.pump();

        expect(debugParagraphLayoutVersion(leaf), leafVersionBefore);
        expect(debugParagraphLayoutVersion(rich), richVersionBefore);
        expect(leaf.textRangeRect(1, 2)!.top, closeTo(-9.6, 0.1));
        final List<ui.TextBox> richBoxesB = rich.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3),
        );
        expect(richBoxesB[1].top, closeTo(-9.6, 0.1));
        expect(
          (rich.firstChild!.parentData! as TextParentData).offset!.dy,
          closeTo(-12.0, 0.1),
        );
        expect(
          leafSelectable.value.selectionRects.single.top,
          closeTo(-9.6, 0.1),
        );
        expect(
          richDelegate.selectables.first.boundingBoxes[1].top,
          closeTo(-9.6, 0.1),
        );
        expect(
          richDelegate.selectables.first.value.selectionRects[1].top,
          closeTo(-9.6, 0.1),
        );
        expect(richDelegate.value.selectionRects[1].top, closeTo(0.0, 0.1));
        expect(
          richDelegate.value.selectionRects[1].bottom,
          closeTo(16.0 - 9.6, 0.1),
        );

        final Uint8List rgbaB = await _captureBoundaryPixels(
          tester,
          boundaryKey,
        );
        for (final RenderBox target in <RenderBox>[leaf, rich]) {
          expect(
            _isDarkInk(
              _pixelInBoundary(
                rgbaB,
                boundaryKey,
                target,
                const Offset(24.0, -8.0),
              ),
            ),
            isTrue,
          );
        }
      },
    );

    // Mutation that reddens this test: lay out mirror(span) without the
    // paragraph's constrained width (line 1 wraps onto line 0) or paint it
    // without paintParagraphText (recolored shifted run lands at unshifted
    // baseline y = 42 instead of raised y = 26).
    testWidgets(
      'mirror paints a recolored wrapped span at identical shifted glyph coordinates on leaf and rich layouts',
      (WidgetTester tester) async {
        const String wrapped = 'aaaa bbbb';
        const TextSpan baseSpan = TextSpan(text: wrapped, style: _ahem16Loose);
        const TextSpan mirrorSpan = TextSpan(
          text: wrapped,
          style: TextStyle(
            inherit: false,
            fontFamily: 'Ahem',
            fontSize: 16.0,
            height: 1.5,
            color: _mirrorColor,
          ),
        );
        const List<ShiftedRun> runs = <ShiftedRun>[
          ShiftedRun(start: 5, end: 9, factor: -0.38, baseFontSize: 16.0),
        ];

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 80.0,
                  child: MarkdownParagraphLeaf(
                    text: baseSpan,
                    plainText: wrapped,
                    textAlign: TextAlign.start,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: const InlineRunTables(shiftedRuns: runs),
                  ),
                ),
                SizedBox(
                  width: 80.0,
                  child: createMarkdownRichText(
                    baseSpan,
                    style: _ahem16Loose,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: const InlineRunTables(shiftedRuns: runs),
                  ),
                ),
              ],
            ),
          ),
        );

        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );

        for (final MarkdownTextLayout layout in <MarkdownTextLayout>[
          markdownTextLayoutOf(leaf)!,
          markdownTextLayoutOf(rich)!,
        ]) {
          final ShiftedRunGeometry geometry = ShiftedRunGeometry.compute(
            layout,
            runs,
          );
          final void Function(Canvas, Offset) drawMirror = layout
              .mirror(mirrorSpan)
              .paint;

          const int imgW = 180;
          const int imgH = 96;
          const Offset origin = Offset(16.0, 16.0);
          final ui.PictureRecorder recorder = ui.PictureRecorder();
          final Canvas canvas = Canvas(recorder);
          canvas.drawRect(
            Rect.fromLTWH(0.0, 0.0, imgW.toDouble(), imgH.toDouble()),
            Paint()..color = _bgColor,
          );
          paintParagraphText(canvas, origin, drawMirror, geometry);
          final ui.Picture picture = recorder.endRecording();
          final Uint8List rgba = (await tester.runAsync<ByteData?>(() async {
            final ui.Image image = await picture.toImage(imgW, imgH);
            try {
              return await image.toByteData();
            } finally {
              image.dispose();
            }
          }))!.buffer.asUint8List();
          picture.dispose();

          // Line 0 unshifted 'aaaa' (y in [4, 20]): red ink at (32, 12).
          expect(
            _isRedInk(_pixelInImage(rgba, imgW, 16 + 32, 16 + 12)),
            isTrue,
          );
          // Past width 80 on line 0 (where unwrapped 'bbbb' would sit): white.
          expect(
            _isWhiteBg(_pixelInImage(rgba, imgW, 16 + 96, 16 + 12)),
            isTrue,
          );
          // Line 1 shifted 'bbbb' (Ahem 16px at height 1.5 with proportional
          // leading places line-1 tight box at [30.4, 46.4]; shifted by -6.08
          // -> [24.32, 40.32]): red ink at y = 26 (above unshifted top 30.4).
          expect(
            _isRedInk(_pixelInImage(rgba, imgW, 16 + 32, 16 + 26)),
            isTrue,
          );
          // Line 1 vacated baseline of 'bbbb' (below 40.32, inside [30.4,
          // 46.4]): white background.
          expect(
            _isWhiteBg(_pixelInImage(rgba, imgW, 16 + 32, 16 + 42)),
            isTrue,
          );
        }
      },
    );

    // Mutation that reddens this test: releaseMirror() disposes nothing (the
    // seam keeps its mirror painter and the released copy's painter is not
    // disposed).
    testWidgets(
      'mirror reports the leaf\'s unshifted boxes on leaf and rich layouts, and releaseMirror disposes its painter',
      (WidgetTester tester) async {
        const String wrapped = 'aaaa bbbb cc';
        const TextSpan baseSpan = TextSpan(text: wrapped, style: _ahem16Loose);
        const TextSpan mirrorSpan = TextSpan(
          text: wrapped,
          style: TextStyle(
            inherit: false,
            fontFamily: 'Ahem',
            fontSize: 16.0,
            height: 1.5,
            color: _mirrorColor,
          ),
        );
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 80.0,
                  child: MarkdownParagraphLeaf(
                    text: baseSpan,
                    plainText: wrapped,
                    textAlign: TextAlign.start,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                  ),
                ),
                SizedBox(
                  width: 80.0,
                  child: createMarkdownRichText(
                    baseSpan,
                    style: _ahem16Loose,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                  ),
                ),
              ],
            ),
          ),
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        // No shifted run asks either seam for its glyph painter, so the only
        // mirror painter is the one mirror() allocates.
        for (final RenderBox box in <RenderBox>[leaf, rich]) {
          final MarkdownTextLayout layout = markdownTextLayoutOf(box)!;
          bool holdsMirror() => switch (layout) {
            final TextPainterLayout l => l.hasMirrorPainter,
            final RenderParagraphLayout l => l.hasMirrorPainter,
            _ => throw StateError('unknown layout'),
          };
          expect(holdsMirror(), isFalse, reason: '${box.runtimeType}');
          final MarkdownMirroredText copy = layout.mirror(mirrorSpan);
          expect(holdsMirror(), isTrue);
          for (final (int, int) range in const <(int, int)>[
            (0, 4),
            (5, 9),
            (3, 7),
            (10, 12),
            (0, 12),
          ]) {
            expect(
              copy.boxesForRange(range.$1, range.$2),
              layout.boxesForRange(range.$1, range.$2),
              reason: '${box.runtimeType} $range',
            );
          }
          expect(
            copy.boxesForRange(5, 9).first.top,
            greaterThan(10.0),
            reason: 'the copy wraps at the paragraph\'s width',
          );
          layout.releaseMirror();
          expect(holdsMirror(), isFalse, reason: '${box.runtimeType}');
          expect(copy.debugDisposed, isTrue);
        }
        expect(debugHasParagraphMirrorPainter(rich), isFalse);
      },
    );

    // Mutation that reddens this test: the shared paragraph configuration
    // drops `textScaler` (the probe breaks the lines unscaled and puts the
    // second image on the first line).
    testWidgets(
      'the RTL placeholder probe reads the paragraph\'s text scaler through the shared configuration',
      (WidgetTester tester) async {
        const Key first = ValueKey<String>('first');
        const Key second = ValueKey<String>('second');
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topRight,
              child: SizedBox(
                width: 350.0,
                child: createMarkdownRichText(
                  const TextSpan(
                    style: _ahem16,
                    children: <InlineSpan>[
                      TextSpan(text: 'مرحبا '),
                      WidgetSpan(
                        child: SizedBox(key: first, width: 20, height: 10),
                      ),
                      TextSpan(text: ' نص '),
                      WidgetSpan(
                        child: SizedBox(key: second, width: 20, height: 10),
                      ),
                      TextSpan(text: ' نهاية'),
                    ],
                  ),
                  style: _ahem16,
                  textDirection: TextDirection.rtl,
                  textScaler: const TextScaler.linear(2.0),
                ),
              ),
            ),
          ),
        );
        final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        expect(debugRtlPlaceholderProbeCount(paragraph), greaterThan(0));
        // Painted: the scaled text wraps, so the second image starts line 2.
        final Rect firstRect = tester.getRect(find.byKey(first));
        final Rect secondRect = tester.getRect(find.byKey(second));
        final Rect paragraphRect = tester.getRect(_findMarkdownRichParagraph());
        expect(firstRect.top - paragraphRect.top, lessThan(32.0));
        expect(secondRect.top, greaterThan(firstRect.bottom));
        final ({List<int>? permutation, List<int>? slotLines}) slots =
            debugRtlPlaceholderSlots(paragraph);
        expect(slots.slotLines, isNotNull);
        int slotOf(int i) => slots.permutation?[i] ?? i;
        expect(slots.slotLines![slotOf(0)], 0);
        expect(slots.slotLines![slotOf(1)], 1);
      },
    );

    // Mutation that reddens this test: force `if (_codeTabStops())` to false
    // in TextPainterLayout.mirror -> unbounded right-aligned tab-bearing text
    // keeps SkParagraph's half-letter-spacing inset, shifting 'x' right by
    // >= 56 px so the tab-stop target column stays white.
    testWidgets(
      'TextPainterLayout.mirror with codeTabStops lays out through layoutCodeTabStopsText',
      (WidgetTester tester) async {
        final TextSpan baseSpan = applyMarkdownCodeTabStops(
          const TextSpan(text: '\tx', style: _ahem16),
          textScaler: TextScaler.noScaling,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.right,
        );
        final TextSpan mirrorSpan = applyMarkdownCodeTabStops(
          TextSpan(
            text: '\tx',
            style: _ahem16.copyWith(color: _mirrorColor),
          ),
          textScaler: TextScaler.noScaling,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.right,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 0.0,
              maxWidth: double.infinity,
              minHeight: 0.0,
              maxHeight: 40.0,
              child: MarkdownParagraphLeaf(
                text: baseSpan,
                plainText: '\tx',
                textAlign: TextAlign.right,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
                codeTabStops: true,
              ),
            ),
          ),
        );

        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final MarkdownTextLayout leafLayout = markdownTextLayoutOf(leaf)!;
        final ui.TextBox boxX = leafLayout.boxesForRange(1, 2).single;
        expect(boxX.left, closeTo(128.0, 0.5));

        final void Function(Canvas, Offset) drawMirror = leafLayout
            .mirror(mirrorSpan)
            .paint;
        const int imgW = 240;
        const int imgH = 32;
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        final Canvas canvas = Canvas(recorder);
        canvas.drawRect(
          Rect.fromLTWH(0.0, 0.0, imgW.toDouble(), imgH.toDouble()),
          Paint()..color = _bgColor,
        );
        drawMirror(canvas, Offset.zero);
        final ui.Picture picture = recorder.endRecording();
        final Uint8List rgba = (await tester.runAsync<ByteData?>(() async {
          final ui.Image image = await picture.toImage(imgW, imgH);
          try {
            return await image.toByteData();
          } finally {
            image.dispose();
          }
        }))!.buffer.asUint8List();
        picture.dispose();

        final int expectedCenterX = ((boxX.left + boxX.right) * 0.5).round();
        expect(
          _isRedInk(_pixelInImage(rgba, imgW, expectedCenterX, 8)),
          isTrue,
        );
        expect(
          _isWhiteBg(_pixelInImage(rgba, imgW, expectedCenterX + 56, 8)),
          isTrue,
        );
      },
    );

    // Mutation that reddens this test: drop `tables:` from any of the three
    // build branches in FastMarkdownText.build.
    testWidgets(
      'FastMarkdownText passes InlineRunTables to its render object in all three build branches',
      (WidgetTester tester) async {
        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.3, baseFontSize: 16.0),
          ],
        );
        const TextSpan span = TextSpan(text: 'x2y', style: _ahem16);

        // Branch 1: non-leaf, no selection registrar -> _SafeRichText.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FastMarkdownText(
              span: span,
              plainText: 'x2y',
              effectiveStyle: _ahem16,
              resolvedTextAlign: TextAlign.start,
              resolvedTextDirection: TextDirection.ltr,
              resolvedTextScaler: TextScaler.noScaling,
              useLeafRenderBox: false,
              selectionRegistrar: null,
              tables: tables,
            ),
          ),
        );
        final RenderParagraph nonSelectableRich = tester
            .renderObject<RenderParagraph>(
              find.byWidgetPredicate((Widget w) => w is RichText),
            );
        expect(debugParagraphTables(nonSelectableRich), tables);
        final List<ui.TextBox> branch1Boxes = nonSelectableRich
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 3),
            );
        expect(branch1Boxes[1].top, closeTo(-4.8, 0.1));

        // Branch 2: non-leaf, active selection registrar ->
        // _SafeSelectableTextContainer -> _SafeRenderParagraph.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SelectionArea(
                child: Builder(
                  builder: (BuildContext context) => FastMarkdownText(
                    span: span,
                    plainText: 'x2y',
                    effectiveStyle: _ahem16,
                    resolvedTextAlign: TextAlign.start,
                    resolvedTextDirection: TextDirection.ltr,
                    resolvedTextScaler: TextScaler.noScaling,
                    useLeafRenderBox: false,
                    selectionRegistrar: SelectionContainer.maybeOf(context),
                    tables: tables,
                  ),
                ),
              ),
            ),
          ),
        );
        final RenderParagraph selectableRich = tester
            .renderObject<RenderParagraph>(
              find.byWidgetPredicate((Widget w) => w is RichText),
            );
        expect(debugParagraphTables(selectableRich), tables);
        final List<ui.TextBox> branch2Boxes = selectableRich
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 3),
            );
        expect(branch2Boxes[1].top, closeTo(-4.8, 0.1));

        // Branch 3: leaf render box -> MarkdownParagraphLeaf.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: FastMarkdownText(
              span: span,
              plainText: 'x2y',
              effectiveStyle: _ahem16,
              resolvedTextAlign: TextAlign.start,
              resolvedTextDirection: TextDirection.ltr,
              resolvedTextScaler: TextScaler.noScaling,
              useLeafRenderBox: true,
              tables: tables,
            ),
          ),
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        expect(leaf.tables, tables);
        expect(debugParagraphTables(leaf), tables);
        expect(leaf.textRangeRect(1, 2)!.top, closeTo(-4.8, 0.1));
      },
    );
  });

  group('Selection boxes, carets, hit testing, and unshift', () {
    // Mutations that redden this test:
    // (a) Omit shiftBoxes in getBoxesForSelection -> single unshifted box at
    //     top == 0.0 instead of 3 boxes with middle box shifted by -4.8.
    // (b) Omit dy in getOffsetForCaret -> caret at offset 1 stays at y == 0.0.
    testWidgets(
      'getBoxesForSelection splits at shifted run boundaries and shifts caret and hitTest above y = 0',
      (WidgetTester tester) async {
        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.3, baseFontSize: 16.0),
          ],
        );
        const TextSpan span = TextSpan(text: 'x2y', style: _ahem16);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 16.0),
                  child: createMarkdownRichText(
                    span,
                    style: _ahem16,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 16.0),
                  child: MarkdownParagraphLeaf(
                    text: span,
                    plainText: 'x2y',
                    textAlign: TextAlign.start,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
              ],
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );

        final List<ui.TextBox> boxes = rich.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3),
        );
        expect(boxes.length, 3);
        expect(boxes[0].top, closeTo(0.0, 0.1));
        expect(boxes[1].top, closeTo(-4.8, 0.1));
        expect(boxes[1].bottom, closeTo(11.2, 0.1));
        expect(boxes[2].top, closeTo(0.0, 0.1));

        expect(leaf.textRangeRect(0, 1)!.top, closeTo(0.0, 0.1));
        expect(leaf.textRangeRect(1, 2)!.top, closeTo(-4.8, 0.1));
        expect(leaf.textRangeRect(2, 3)!.top, closeTo(0.0, 0.1));

        final Offset caret0 = rich.getOffsetForCaret(
          const TextPosition(offset: 0),
          Rect.zero,
        );
        final Offset caret1 = rich.getOffsetForCaret(
          const TextPosition(offset: 1),
          Rect.zero,
        );
        final Offset caret2 = rich.getOffsetForCaret(
          const TextPosition(offset: 2),
          Rect.zero,
        );
        final Offset caret2Upstream = rich.getOffsetForCaret(
          const TextPosition(offset: 2, affinity: TextAffinity.upstream),
          Rect.zero,
        );
        expect(caret0.dy, closeTo(0.0, 0.1));
        expect(caret1.dy - caret0.dy, closeTo(-4.8, 0.1));
        expect(caret2.dy, closeTo(0.0, 0.1));
        expect(caret2Upstream.dy - caret0.dy, closeTo(-4.8, 0.1));
        expect(
          rich.getFullHeightForCaret(const TextPosition(offset: 1)),
          closeTo(16.0, 0.1),
        );

        // Both render objects accept hits on the raised run above y = 0 and
        // reject hits outside both size and the shifted region.
        for (final RenderBox box in <RenderBox>[rich, leaf]) {
          expect(
            box.hitTest(BoxHitTestResult(), position: const Offset(24.0, -2.5)),
            isTrue,
          );
          expect(
            box.hitTest(BoxHitTestResult(), position: const Offset(8.0, -2.5)),
            isFalse,
          );
          expect(
            box.hitTest(
              BoxHitTestResult(),
              position: const Offset(24.0, -10.0),
            ),
            isFalse,
          );
        }
      },
    );

    // Mutation that reddens this test: check tightShiftedRect instead of
    // region.shiftedRect in hitTest outside size -> a tap at y = -6.5 (inside
    // inflated shiftedRect [-8.8, 15.2], above tightShiftedRect top -4.8) is
    // rejected.
    testWidgets(
      'hitTest accepts taps in inflated overhang above y = 0 outside tight shifted rect on rich and leaf',
      (WidgetTester tester) async {
        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.3, baseFontSize: 16.0),
          ],
        );
        const TextSpan span = TextSpan(text: 'x2y', style: _ahem16);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 16.0),
                  child: createMarkdownRichText(
                    span,
                    style: _ahem16,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 16.0),
                  child: MarkdownParagraphLeaf(
                    text: span,
                    plainText: 'x2y',
                    textAlign: TextAlign.start,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
              ],
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );

        for (final RenderBox box in <RenderBox>[rich, leaf]) {
          expect(
            box.hitTest(BoxHitTestResult(), position: const Offset(24.0, -6.5)),
            isTrue,
          );
          expect(
            box.hitTest(BoxHitTestResult(), position: const Offset(8.0, -6.5)),
            isFalse,
          );
          expect(
            box.hitTest(
              BoxHitTestResult(),
              position: const Offset(24.0, -10.0),
            ),
            isFalse,
          );
        }
      },
    );

    // Mutations that redden this test:
    // (a) Ignore affinity in shiftedCaretDy (or pass downstream for the
    //     trailing edge in _MarkdownTextSelectable._computeGeometry) ->
    //     endSelectionPoint.localPosition.dy sits on baseline 16.0 instead of
    //     raised 11.2 for [1, 2) (and startSelectionPoint for reversed [2, 1)).
    // (b) Return _box.paintBounds from _MarkdownTextSelectable.boundingBoxes ->
    //     boundingBoxes.single.top stays 0.0 and SelectionArea drag / double-tap
    //     at y < 0 misses the raised line-0 word.
    // (c) Delete the shifted branch in _MarkdownTextSelectable.dispatchSelectionEvent
    //     -> double-tapping a raised line-2 word at y = 14.0 selects line 1.
    testWidgets(
      'MarkdownParagraphLeaf shifts trailing handle with upstream affinity, expands boundingBoxes, and selects raised words via drag and double-tap',
      (WidgetTester tester) async {
        // Part A: registrar-backed [1, 2) and reversed [2, 1) selection on x2y.
        final _RecordingRegistrar registrar = _RecordingRegistrar();
        const InlineRunTables x2yTables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.3, baseFontSize: 16.0),
          ],
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: MarkdownParagraphLeaf(
                  text: const TextSpan(text: 'x2y', style: _ahem16),
                  plainText: 'x2y',
                  textAlign: TextAlign.start,
                  textDirection: TextDirection.ltr,
                  textScaler: TextScaler.noScaling,
                  registrar: registrar,
                  tables: x2yTables,
                ),
              ),
            ),
          ),
        );

        final RenderMarkdownParagraph x2yLeaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final Selectable x2ySelectable = registrar.selectables.single;
        expect(x2ySelectable.boundingBoxes.single.top, closeTo(-4.8, 0.1));

        x2ySelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(
            globalPosition: x2yLeaf.localToGlobal(const Offset(17.0, 3.0)),
          ),
        );
        x2ySelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: x2yLeaf.localToGlobal(const Offset(31.0, 3.0)),
          ),
        );
        expect(x2ySelectable.getSelectedContent()?.plainText, '2');
        final SelectionGeometry forwardGeo = x2ySelectable.value;
        expect(forwardGeo.status, SelectionStatus.uncollapsed);
        expect(
          forwardGeo.startSelectionPoint!.localPosition.dy,
          closeTo(11.2, 0.1),
        );
        expect(
          forwardGeo.endSelectionPoint!.localPosition.dy,
          closeTo(11.2, 0.1),
        );
        expect(forwardGeo.selectionRects.single.top, closeTo(-4.8, 0.1));
        expect(forwardGeo.selectionRects.single.bottom, closeTo(11.2, 0.1));

        // Reversed selection [2, 1) puts the trailing edge on start.
        x2ySelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(
            globalPosition: x2yLeaf.localToGlobal(const Offset(31.0, 3.0)),
          ),
        );
        x2ySelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: x2yLeaf.localToGlobal(const Offset(17.0, 3.0)),
          ),
        );
        expect(x2ySelectable.getSelectedContent()?.plainText, '2');
        final SelectionGeometry reversedGeo = x2ySelectable.value;
        expect(
          reversedGeo.startSelectionPoint!.localPosition.dy,
          closeTo(11.2, 0.1),
        );
        expect(
          reversedGeo.endSelectionPoint!.localPosition.dy,
          closeTo(11.2, 0.1),
        );

        // Part B: SelectionArea drag onto raised line-0 word at y < 0.
        const InlineRunTables line0WordTables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 2, end: 4, factor: -0.38, baseFontSize: 16.0),
          ],
        );
        String? selected;
        Widget buildSelectionAreaHost({
          required Key key,
          required String text,
          required InlineRunTables tables,
        }) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SelectionArea(
                key: key,
                onSelectionChanged: (SelectedContent? content) {
                  selected = content?.plainText;
                },
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Builder(
                    builder: (BuildContext context) => MarkdownParagraphLeaf(
                      text: TextSpan(text: text, style: _ahem16),
                      plainText: text,
                      textAlign: TextAlign.start,
                      textDirection: TextDirection.ltr,
                      textScaler: TextScaler.noScaling,
                      registrar: SelectionContainer.maybeOf(context),
                      tables: tables,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(
          buildSelectionAreaHost(
            key: UniqueKey(),
            text: 'a 22 b',
            tables: line0WordTables,
          ),
        );
        final RenderMarkdownParagraph line0Leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final TestGesture dragLine0 = await tester.startGesture(
          line0Leaf.localToGlobal(const Offset(33.0, -3.0)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await dragLine0.moveTo(
          line0Leaf.localToGlobal(const Offset(63.0, -3.0)),
        );
        await tester.pump();
        await dragLine0.up();
        await tester.pump();
        expect(selected, '22');

        // Part C: SelectionArea double-tap onto raised line-0 word at y < 0.
        selected = null;
        await tester.pumpWidget(
          buildSelectionAreaHost(
            key: UniqueKey(),
            text: 'a 22 b',
            tables: line0WordTables,
          ),
        );
        final RenderMarkdownParagraph line0DoubleTapLeaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final Offset line0WordTap = line0DoubleTapLeaf.localToGlobal(
          const Offset(48.0, -3.0),
        );
        final TestGesture line0Click = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await line0Click.down(line0WordTap);
        await line0Click.up();
        await line0Click.down(line0WordTap);
        await line0Click.up();
        await tester.pump();
        expect(selected, '22');

        // Part D: SelectionArea double-tap onto raised line-2 word inside
        // line 1's vertical band (y = 14.0), plus registrar SelectionGeometry.
        const InlineRunTables line2WordTables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 5, end: 8, factor: -0.3, baseFontSize: 16.0),
          ],
        );
        selected = null;
        await tester.pumpWidget(
          buildSelectionAreaHost(
            key: UniqueKey(),
            text: 'abcd\n222',
            tables: line2WordTables,
          ),
        );
        final RenderMarkdownParagraph line2Leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final Offset line2WordTap = line2Leaf.localToGlobal(
          const Offset(24.0, 14.0),
        );
        final TestGesture line2Click = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await line2Click.down(line2WordTap);
        await line2Click.up();
        await line2Click.down(line2WordTap);
        await line2Click.up();
        await tester.pump();
        expect(selected, '222');

        final _RecordingRegistrar wordRegistrar = _RecordingRegistrar();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: MarkdownParagraphLeaf(
                  text: const TextSpan(text: 'abcd\n222', style: _ahem16),
                  plainText: 'abcd\n222',
                  textAlign: TextAlign.start,
                  textDirection: TextDirection.ltr,
                  textScaler: TextScaler.noScaling,
                  registrar: wordRegistrar,
                  tables: line2WordTables,
                ),
              ),
            ),
          ),
        );
        final RenderMarkdownParagraph wordLeaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final Selectable wordSelectable = wordRegistrar.selectables.single;
        wordSelectable.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: wordLeaf.localToGlobal(const Offset(24.0, 14.0)),
          ),
        );
        expect(wordSelectable.getSelectedContent()?.plainText, '222');
        expect(
          wordSelectable.value.startSelectionPoint!.localPosition.dy,
          closeTo(27.2, 0.1),
        );
        expect(
          wordSelectable.value.endSelectionPoint!.localPosition.dy,
          closeTo(27.2, 0.1),
        );
        expect(
          wordSelectable.value.selectionRects.single.top,
          closeTo(11.2, 0.1),
        );
      },
    );

    // Mutations that redden this test:
    // (d) Omit dy in positionInlineChildren -> WidgetSpan stays at y == 0 and
    //     tap at y == -4 misses while tap at y == 12 hits.
    testWidgets(
      'hitTestChildren hits a WidgetSpan child at its shifted offset and ignores its vacated baseline slot',
      (WidgetTester tester) async {
        int widgetTaps = 0;
        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.5, baseFontSize: 16.0),
          ],
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 200.0,
                height: 100.0,
                child: Padding(
                  padding: const EdgeInsets.only(top: 24.0, left: 24.0),
                  child: createMarkdownRichText(
                    TextSpan(
                      style: _ahem16,
                      children: <InlineSpan>[
                        const TextSpan(text: 'x'),
                        WidgetSpan(
                          alignment: ui.PlaceholderAlignment.top,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widgetTaps++,
                            child: const SizedBox(width: 16.0, height: 16.0),
                          ),
                        ),
                        const TextSpan(text: 'y'),
                      ],
                    ),
                    style: _ahem16,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
              ),
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final TextParentData childData =
            rich.firstChild!.parentData! as TextParentData;
        expect(childData.offset, isNotNull);
        expect(childData.offset!.dy, closeTo(-8.0, 0.1));

        // Tap inside the shifted WidgetSpan above y = 0.
        await tester.tapAt(rich.localToGlobal(const Offset(24.0, -4.0)));
        await tester.pump();
        expect(widgetTaps, 1);

        // Tap inside the vacated baseline slot (below y = 8.0).
        await tester.tapAt(rich.localToGlobal(const Offset(24.0, 12.0)));
        await tester.pump();
        expect(widgetTaps, 1);
      },
    );

    // Mutations that redden this test:
    // (b) Omit unshift in hitTestChildren -> tap at y == -4 misses recognizer.
    // (c) Call super.hitTestChildren -> tap at vacated baseline y == 12 hits
    //     recognizer and tap at raised y == -4 misses.
    testWidgets(
      'hitTestChildren hits a TapGestureRecognizer TextSpan at its shifted glyph and ignores its vacated baseline slot',
      (WidgetTester tester) async {
        int linkTaps = 0;
        final TapGestureRecognizer recognizer = TapGestureRecognizer()
          ..onTap = () => linkTaps++;
        addTearDown(recognizer.dispose);

        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 1, end: 2, factor: -0.5, baseFontSize: 16.0),
          ],
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 200.0,
                height: 100.0,
                child: Padding(
                  padding: const EdgeInsets.only(top: 24.0, left: 24.0),
                  child: createMarkdownRichText(
                    TextSpan(
                      style: _ahem16,
                      children: <InlineSpan>[
                        const TextSpan(text: 'x'),
                        TextSpan(text: '2', recognizer: recognizer),
                        const TextSpan(text: 'y'),
                      ],
                    ),
                    style: _ahem16,
                    textDirection: TextDirection.ltr,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
              ),
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );

        // Tap raised portion of '2' above y = 0 -> hits recognizer.
        await tester.tapAt(rich.localToGlobal(const Offset(24.0, -4.0)));
        await tester.pump();
        expect(linkTaps, 1);

        // Tap lower portion of shifted '2' inside paragraph -> hits recognizer.
        await tester.tapAt(rich.localToGlobal(const Offset(24.0, 4.0)));
        await tester.pump();
        expect(linkTaps, 2);

        // Tap vacated unshifted baseline slot of '2' (y in (8, 16)) -> ignored.
        await tester.tapAt(rich.localToGlobal(const Offset(24.0, 12.0)));
        await tester.pump();
        expect(linkTaps, 2);
      },
    );

    // Mutations that redden this test:
    // (b) Omit unshift in getPositionForOffset -> tapping raised line-2
    //     superscript at y == 15.0 (above line-2 top 16.0) lands on line 1.
    // (e) Use BoxHeightStyle.max instead of BoxHeightStyle.tight for shifted
    //     hit regions -> line-2 shifted region expands up to y == 11.2, so
    //     dragging across line 1 at y == 12.5 over the superscript x-range
    //     jumps to line 2.
    testWidgets(
      'dragging across line 1 over a line-2 superscript stays on line 1 while tapping the raised glyph hits line 2',
      (WidgetTester tester) async {
        const TextStyle scriptStyle = TextStyle(
          inherit: false,
          fontFamily: 'Ahem',
          fontSize: 16.0 * 0.74,
          height: 1.0,
          color: _inkColor,
        );
        const TextSpan twoLineSpan = TextSpan(
          style: _ahem16,
          children: <InlineSpan>[
            TextSpan(text: 'abcd\nx'),
            TextSpan(text: '2', style: scriptStyle),
            TextSpan(text: 'yz'),
          ],
        );
        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 6, end: 7, factor: -0.3, baseFontSize: 16.0),
          ],
        );

        Future<void> verifyPath({required bool useRichParagraph}) async {
          String? selected;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SelectionArea(
                    onSelectionChanged: (SelectedContent? content) {
                      selected = content?.plainText;
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: useRichParagraph
                          ? createMarkdownRichText(
                              twoLineSpan,
                              style: _ahem16,
                              textDirection: TextDirection.ltr,
                              textScaler: TextScaler.noScaling,
                              tables: tables,
                            )
                          : Builder(
                              builder: (BuildContext context) =>
                                  MarkdownParagraphLeaf(
                                    text: twoLineSpan,
                                    plainText: 'abcd\nx2yz',
                                    textAlign: TextAlign.start,
                                    textDirection: TextDirection.ltr,
                                    textScaler: TextScaler.noScaling,
                                    registrar: SelectionContainer.maybeOf(
                                      context,
                                    ),
                                    tables: tables,
                                  ),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final RenderBox box = useRichParagraph
              ? tester.renderObject<RenderParagraph>(
                  _findMarkdownRichParagraph(),
                )
              : tester.renderObject<RenderMarkdownParagraph>(
                  find.byType(MarkdownParagraphLeaf),
                );

          // y == 15.0 is above line 2's top (16.0) yet inside the raised tight
          // box of line 2's superscript ([14.53, 26.37]). Dragging across '2'
          // at y == 15.0 selects '2' on both rich and leaf paths.
          final TestGesture raisedGesture = await tester.startGesture(
            box.localToGlobal(const Offset(17.0, 15.0)),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await raisedGesture.moveTo(
            box.localToGlobal(const Offset(27.0, 15.0)),
          );
          await tester.pump();
          await raisedGesture.up();
          await tester.pump();
          expect(selected, '2');

          await tester.pump(const Duration(milliseconds: 500));

          // Drag from line 1 start to x == 25.0 at y == 12.5 (over line 2's
          // superscript x-range [16.0, 27.84]): must stay on line 1.
          final TestGesture gesture = await tester.startGesture(
            box.localToGlobal(const Offset(4.0, 12.5)),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await gesture.moveTo(box.localToGlobal(const Offset(25.0, 12.5)));
          await tester.pump();
          expect(selected, 'ab');

          // Continue dragging to end of line 1 -> selects full line 1 only.
          await gesture.moveTo(box.localToGlobal(const Offset(60.0, 12.5)));
          await tester.pump();
          await gesture.up();
          await tester.pump();
          expect(selected, 'abcd');
        }

        await verifyPath(useRichParagraph: true);
        await verifyPath(useRichParagraph: false);
      },
    );

    // Mutation that reddens this test: skip sigma before applying vertical
    // shifts in positionInlineChildren or rawBoxesForSelection / rawCaretOffset
    // -> logical placeholder 0 lands at visual slot 0 (leftmost) instead of the
    // rightmost RTL slot.
    testWidgets(
      'RTL paragraph applies sigma placeholder permutation before shifting placeholder child and geometry',
      (WidgetTester tester) async {
        const String rtlWord = 'مرجع';
        // Offsets: rtlWord [0..4), ph0 at 4, ' ' + rtlWord [5..10), ph1 at 10,
        // ' ' + rtlWord [11..16), ph2 at 16.
        const InlineRunTables tables = InlineRunTables(
          shiftedRuns: <ShiftedRun>[
            ShiftedRun(start: 4, end: 5, factor: -0.5, baseFontSize: 16.0),
          ],
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: SizedBox(
                  width: 400.0,
                  child: createMarkdownRichText(
                    const TextSpan(
                      style: _ahem16,
                      children: <InlineSpan>[
                        TextSpan(text: rtlWord),
                        WidgetSpan(
                          alignment: ui.PlaceholderAlignment.top,
                          child: SizedBox(width: 12.0, height: 16.0),
                        ),
                        TextSpan(text: ' $rtlWord'),
                        WidgetSpan(
                          alignment: ui.PlaceholderAlignment.top,
                          child: SizedBox(width: 28.0, height: 16.0),
                        ),
                        TextSpan(text: ' $rtlWord'),
                        WidgetSpan(
                          alignment: ui.PlaceholderAlignment.top,
                          child: SizedBox(width: 16.0, height: 16.0),
                        ),
                      ],
                    ),
                    style: _ahem16,
                    textDirection: TextDirection.rtl,
                    textScaler: TextScaler.noScaling,
                    tables: tables,
                  ),
                ),
              ),
            ),
          ),
        );

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        expect(debugRtlPlaceholderProbeCount(rich), greaterThanOrEqualTo(1));

        final RenderBox child0 = rich.firstChild!;
        final RenderBox child1 = rich.childAfter(child0)!;
        final RenderBox child2 = rich.childAfter(child1)!;
        expect(child0.size.width, closeTo(12.0, 0.1));
        expect(child1.size.width, closeTo(28.0, 0.1));
        expect(child2.size.width, closeTo(16.0, 0.1));

        final Offset offset0 = (child0.parentData! as TextParentData).offset!;
        final Offset offset1 = (child1.parentData! as TextParentData).offset!;
        final Offset offset2 = (child2.parentData! as TextParentData).offset!;

        // In RTL, logical placeholder 0 is rightmost and logical placeholder 2
        // is leftmost; only logical placeholder 0 receives dy = -8.0.
        expect(offset0.dx, greaterThan(offset1.dx));
        expect(offset1.dx, greaterThan(offset2.dx));
        expect(offset0.dy - offset1.dy, closeTo(-8.0, 0.1));
        expect(offset1.dy - offset2.dy, closeTo(0.0, 0.1));

        final ui.TextBox box0 = rich
            .getBoxesForSelection(
              const TextSelection(baseOffset: 4, extentOffset: 5),
            )
            .single;
        final ui.TextBox box2 = rich
            .getBoxesForSelection(
              const TextSelection(baseOffset: 16, extentOffset: 17),
            )
            .single;
        expect(box0.left, closeTo(offset0.dx, 0.5));
        expect(box0.top, closeTo(offset0.dy, 0.5));
        expect(box0.left, greaterThan(box2.left));

        final Offset caret4 = rich.getOffsetForCaret(
          const TextPosition(offset: 4),
          Rect.zero,
        );
        final Offset caret16 = rich.getOffsetForCaret(
          const TextPosition(offset: 16),
          Rect.zero,
        );
        expect(caret4.dx, greaterThan(caret16.dx));
        expect(caret4.dy - caret16.dy, closeTo(-8.0, 0.5));
      },
    );
  });

  group('Hostile shifted-run cap', () {
    // Mutation that reddens this test: remove maxShiftedRunsPerParagraph cap ->
    // debugShiftedRunGeometryCount equals 2000 and run 1024 is shifted.
    testWidgets(
      'caps shifted-run geometry at maxShiftedRunsPerParagraph (1024) and leaves later runs at baseline',
      (WidgetTester tester) async {
        const int totalRuns = 2000;
        final StringBuffer buffer = StringBuffer();
        final List<ShiftedRun> runs = <ShiftedRun>[];
        for (int i = 0; i < totalRuns; i++) {
          final int start = buffer.length;
          buffer.write('ab ');
          runs.add(
            ShiftedRun(
              start: start,
              end: start + 1,
              factor: -0.3,
              baseFontSize: 16.0,
            ),
          );
        }
        final String text = buffer.toString();
        final TextSpan span = TextSpan(text: text, style: _ahem16);
        final InlineRunTables tables = InlineRunTables(shiftedRuns: runs);

        // Verify on RenderMarkdownParagraph (leaf path).
        debugResetShiftedRunGeometryCount();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 800.0,
              maxWidth: 800.0,
              minHeight: 0.0,
              maxHeight: double.infinity,
              child: MarkdownParagraphLeaf(
                text: span,
                plainText: text,
                textAlign: TextAlign.start,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
                tables: tables,
              ),
            ),
          ),
        );
        expect(debugShiftedRunGeometryCount, maxShiftedRunsPerParagraph);

        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        // Run 1023 is shifted relative to its adjacent unshifted 'b'.
        const int lastActiveStart = (maxShiftedRunsPerParagraph - 1) * 3;
        expect(
          leaf.textRangeRect(lastActiveStart, lastActiveStart + 1)!.top -
              leaf.textRangeRect(lastActiveStart + 1, lastActiveStart + 2)!.top,
          closeTo(-4.8, 0.1),
        );
        // Run 1024 and run 1999 stay at the unshifted baseline.
        const int firstCappedStart = maxShiftedRunsPerParagraph * 3;
        expect(
          leaf.textRangeRect(firstCappedStart, firstCappedStart + 1)!.top -
              leaf
                  .textRangeRect(firstCappedStart + 1, firstCappedStart + 2)!
                  .top,
          closeTo(0.0, 0.1),
        );
        const int lastCappedStart = (totalRuns - 1) * 3;
        expect(
          leaf.textRangeRect(lastCappedStart, lastCappedStart + 1)!.top -
              leaf.textRangeRect(lastCappedStart + 1, lastCappedStart + 2)!.top,
          closeTo(0.0, 0.1),
        );

        // Verify on _SafeRenderParagraph (rich path).
        debugResetShiftedRunGeometryCount();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 800.0,
              maxWidth: 800.0,
              minHeight: 0.0,
              maxHeight: double.infinity,
              child: createMarkdownRichText(
                span,
                style: _ahem16,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
                tables: tables,
              ),
            ),
          ),
        );
        expect(debugShiftedRunGeometryCount, maxShiftedRunsPerParagraph);

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph(),
        );
        final ui.TextBox activeBox = rich
            .getBoxesForSelection(
              const TextSelection(
                baseOffset: lastActiveStart,
                extentOffset: lastActiveStart + 1,
              ),
            )
            .first;
        final ui.TextBox activeNeighbor = rich
            .getBoxesForSelection(
              const TextSelection(
                baseOffset: lastActiveStart + 1,
                extentOffset: lastActiveStart + 2,
              ),
            )
            .first;
        expect(activeBox.top - activeNeighbor.top, closeTo(-4.8, 0.1));

        final ui.TextBox cappedBox = rich
            .getBoxesForSelection(
              const TextSelection(
                baseOffset: firstCappedStart,
                extentOffset: firstCappedStart + 1,
              ),
            )
            .first;
        final ui.TextBox cappedNeighbor = rich
            .getBoxesForSelection(
              const TextSelection(
                baseOffset: firstCappedStart + 1,
                extentOffset: firstCappedStart + 2,
              ),
            )
            .first;
        expect(cappedBox.top - cappedNeighbor.top, closeTo(0.0, 0.1));
      },
    );
  });

  group('Integrated MarkdownView inline scripts', () {
    const String tinyPngDataUrl =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwC'
        'AAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

    MarkdownThemeData ahemTheme({
      double fontSize = 16.0,
      double lineHeight = 1.5,
      Color foreground = _inkColor,
      Color? linkColor,
      Color? findMatchColor,
      Color? currentFindMatchColor,
    }) => const MarkdownThemeData.light().copyWith(
      fontFamily: 'Ahem',
      codeFontFamily: 'Ahem',
      fontSize: fontSize,
      lineHeight: lineHeight,
      foreground: foreground,
      linkColor: linkColor ?? foreground,
      pageBackground: _bgColor,
      findMatchColor: findMatchColor,
      currentFindMatchColor: currentFindMatchColor,
    );

    TextStyle? resolvedStyleForText(
      InlineSpan span,
      String target, {
      TextStyle? inherited,
    }) {
      if (span is! TextSpan) {
        return null;
      }
      final TextStyle? merged = inherited == null
          ? span.style
          : inherited.merge(span.style);
      if (span.text == target) {
        return merged;
      }
      final List<InlineSpan>? children = span.children;
      if (children != null) {
        for (final InlineSpan child in children) {
          final TextStyle? found = resolvedStyleForText(
            child,
            target,
            inherited: merged,
          );
          if (found != null) {
            return found;
          }
        }
      }
      return null;
    }

    double? measureInkTop(
      Uint8List rgba,
      GlobalKey boundaryKey,
      RenderBox box,
      double xInBox,
      int yStart,
      int yEnd,
    ) {
      for (int y = yStart; y <= yEnd; y++) {
        final Color c = _pixelInBoundary(
          rgba,
          boundaryKey,
          box,
          Offset(xInBox, y.toDouble()),
        );
        if (_isDarkInk(c)) {
          return y.toDouble();
        }
      }
      return null;
    }

    // Mutations that redden this test:
    // (a) Build SubscriptNode, SuperscriptNode, or paired raw <sub>/<sup> as a
    //     WidgetSpan -> 'bbbbbbbbbb' stays on line 0 and '12' wraps alone onto
    //     line 1.
    // (b) Mark KbdInlineNode or ImageNode as inRun -> 'bbbbbbbbbb' wraps with
    //     the keycap or image onto line 1 instead of staying on line 0.
    testWidgets(
      'keeps scripts attached to the preceding word when wrapping while kbd and images wrap alone',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.5,
        );
        // 'aaaa ' = 80 px, 'bbbbbbbbbb' = 160 px -> 240 px fits in 250 px.
        // Script '12' at 0.74 * 16 = 11.84 px each -> 23.68 px -> 263.68 px
        // overflows 250 px so 'bbbbbbbbbb12' must wrap together onto line 1.
        const double columnWidth = 250.0;

        for (final (String source, MarkdownOptions options)
            in const <(String, MarkdownOptions)>[
              ('aaaa bbbbbbbbbb<sup>12</sup> cc', MarkdownOptions()),
              ('aaaa bbbbbbbbbb^12^ cc', MarkdownOptions()),
              ('aaaa bbbbbbbbbb<sub>12</sub> cc', MarkdownOptions()),
              ('aaaa bbbbbbbbbb~12~ cc', MarkdownOptions()),
              (
                'aaaa bbbbbbbbbb<sup>12</sup> cc',
                MarkdownOptions(resolveHtml: true),
              ),
              (
                'aaaa bbbbbbbbbb<sub>12</sub> cc',
                MarkdownOptions(resolveHtml: true),
              ),
              ('aaaa bbbbbbbbbb<sup>12</sup> cc', MarkdownOptions.github()),
              ('aaaa bbbbbbbbbb<sub>12</sub> cc', MarkdownOptions.github()),
            ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: columnWidth,
                    child: MarkdownView(
                      source,
                      key: UniqueKey(),
                      options: options,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(leaf.leafText, 'aaaa bbbbbbbbbb12 cc', reason: source);
          final MarkdownTextLayout layout = markdownTextLayoutOf(leaf)!;
          final List<ui.LineMetrics> lines = layout.lineMetrics;
          expect(lines.length, greaterThanOrEqualTo(2), reason: source);

          final ui.TextBox firstA = layout.boxesForRange(0, 1).single;
          final ui.TextBox lastB = layout.boxesForRange(14, 15).single;
          final ui.TextBox firstScript = layout.boxesForRange(15, 16).single;
          expect(lineIndexForBox(lines, firstA), 0, reason: source);
          expect(lineIndexForBox(lines, lastB), 1, reason: source);
          expect(lineIndexForBox(lines, firstScript), 1, reason: source);
        }

        // Atomic <kbd> and inline image break away from 'bbbbbbbbbb', leaving
        // 'bbbbbbbbbb' on line 0 and wrapping the atom alone onto line 1.
        for (final String atomicSource in const <String>[
          'aaaa bbbbbbbbbb<kbd>K</kbd> cc',
          'aaaa bbbbbbbbbb![k]($tinyPngDataUrl) cc',
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: columnWidth,
                    child: MarkdownView(
                      atomicSource,
                      key: UniqueKey(),
                      options: const MarkdownOptions(
                        imageUrlPolicy: MarkdownUrlPolicy.strict(
                          allowSafeImageDataUrls: true,
                        ),
                      ),
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                      delegates: MarkdownBuilderDelegates(
                        imageUrlPolicy: const MarkdownUrlPolicy.strict(
                          allowSafeImageDataUrls: true,
                        ),
                        imageBuilder: (BuildContext _, ImageNode _) =>
                            const SizedBox(width: 24.0, height: 16.0),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderParagraph rich = tester.renderObject<RenderParagraph>(
            _findMarkdownRichParagraph().first,
          );
          final MarkdownTextLayout layout = markdownTextLayoutOf(rich)!;
          final List<ui.LineMetrics> lines = layout.lineMetrics;
          expect(lines.length, greaterThanOrEqualTo(2), reason: atomicSource);

          final ui.TextBox lastB = layout.boxesForRange(14, 15).single;
          final ui.TextBox atom = layout.boxesForRange(15, 16).single;
          expect(lineIndexForBox(lines, lastB), 0, reason: atomicSource);
          expect(lineIndexForBox(lines, atom), 1, reason: atomicSource);
        }
      },
    );

    // Mutation that reddens this test: build scripts with a child accumulator
    // or WidgetSpan -> leafText contains U+FFFC or 'b' does not start line 1.
    testWidgets(
      'matches renderedTextOf and shares paragraph break context for scripts with zero placeholders',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.5,
        );
        for (final (String source, MarkdownOptions options)
            in const <(String, MarkdownOptions)>[
              ('x <sup> 2</sup>', MarkdownOptions()),
              ('x <sup> 2</sup>', MarkdownOptions.github()),
              ('a <sup>x<br></sup> b', MarkdownOptions()),
            ]) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: options,
          );
          final String rendered = doc.renderedTextOf(doc.blocks.single).text;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 400.0,
                    child: MarkdownView(
                      source,
                      key: UniqueKey(),
                      options: options,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(leaf.leafText, rendered, reason: source);
          expect(leaf.leafText.contains('\uFFFC'), isFalse, reason: source);

          if (source == 'a <sup>x<br></sup> b') {
            expect(rendered, 'a x\nb');
            final MarkdownTextLayout layout = markdownTextLayoutOf(leaf)!;
            final List<ui.LineMetrics> lines = layout.lineMetrics;
            expect(lines.length, 2);
            final ui.TextBox bBox = layout.boxesForRange(4, 5).single;
            expect(lineIndexForBox(lines, bBox), 1);
            expect(bBox.left, closeTo(0.0, 0.5));
          }
        }
      },
    );

    // Mutations that redden this test:
    // (a) Skip Pass 2 in paintParagraphText -> ink top stays at unshifted refTop.
    // (b) Compute dy from unscaled baseFontSize -> 2x scale shift stays 6/4 px
    //     instead of 12/8 px.
    // (c) Add height: 1.0 to scriptStyle in _buildScriptSpan -> paragraph
    //     height grows at lineHeight 0.5 and script span height becomes 1.0.
    testWidgets(
      'paints x^2^ and H~2~O at scaled vertical offsets without growing line height',
      (WidgetTester tester) async {
        Future<void> verifyAtLineHeightAndScale(
          double lineHeight,
          TextScaler textScaler,
        ) async {
          final MarkdownThemeData theme = ahemTheme(
            fontSize: 20.0,
            lineHeight: lineHeight,
          );
          final MarkdownChromeMetrics chrome = theme.chromeMetrics;
          final double cell = textScaler.scale(20.0);
          final double scriptCell = cell * chrome.scriptFontScale;
          final double probeX = cell + scriptCell * 0.5;
          final int yEnd = (cell * 2.0 + 16.0).ceil();

          // Material 3's default even leading distribution subtracts half the
          // negative leading from descent at lineHeight < 0.6, which makes a
          // smaller script span's descent less negative than the base span's
          // and grows line height even when both spans share the same height
          // multiplier. Proportional distribution scales ascent and descent
          // positively so equal height multipliers keep line height invariant.
          Widget wrapBody(Widget child) => MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(textScaler: textScaler),
                child: DefaultTextStyle.merge(
                  style: const TextStyle(
                    leadingDistribution: TextLeadingDistribution.proportional,
                  ),
                  child: Align(alignment: Alignment.topLeft, child: child),
                ),
              ),
            ),
          );

          // Baseline height of plain 'x'.
          await tester.pumpWidget(
            wrapBody(
              SizedBox(
                width: 400.0,
                child: MarkdownView(
                  'x',
                  key: UniqueKey(),
                  theme: theme,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();
          final double plainHeight = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              )
              .size
              .height;

          double? refTop;
          if (lineHeight >= 1.0) {
            // Unshifted reference '2' at scriptFontScale beside 20 px 'x',
            // inside the same MaterialApp + Scaffold text environment as
            // MarkdownView.
            final GlobalKey refBoundaryKey = GlobalKey();
            Widget buildRefLeaf(BuildContext context) {
              final TextStyle inherited = DefaultTextStyle.of(context).style;
              final TextStyle baseStyle = inherited.merge(
                theme.bodyTextStyle(),
              );
              return MarkdownParagraphLeaf(
                text: TextSpan(
                  style: baseStyle,
                  children: <InlineSpan>[
                    const TextSpan(text: 'x'),
                    TextSpan(
                      text: '2',
                      style: baseStyle.copyWith(
                        fontSize: 20.0 * chrome.scriptFontScale,
                      ),
                    ),
                  ],
                ),
                plainText: 'x2',
                textAlign: TextAlign.start,
                textDirection: TextDirection.ltr,
                textScaler: textScaler,
              );
            }

            await tester.pumpWidget(
              wrapBody(
                RepaintBoundary(
                  key: refBoundaryKey,
                  child: ColoredBox(
                    color: _bgColor,
                    child: SizedBox(
                      width: 400.0,
                      height: 200.0,
                      child: Padding(
                        padding: const EdgeInsets.all(32.0),
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: Builder(builder: buildRefLeaf),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            final RenderMarkdownParagraph refLeaf = tester
                .renderObject<RenderMarkdownParagraph>(
                  find.byType(MarkdownParagraphLeaf),
                );
            final Uint8List refRgba = await _captureBoundaryPixels(
              tester,
              refBoundaryKey,
            );
            refTop = measureInkTop(
              refRgba,
              refBoundaryKey,
              refLeaf,
              probeX,
              -24,
              yEnd,
            )!;
          }

          // Superscript x^2^ raises '2' by superscriptOffsetFactor * cell.
          final GlobalKey supBoundaryKey = GlobalKey();
          await tester.pumpWidget(
            wrapBody(
              RepaintBoundary(
                key: supBoundaryKey,
                child: ColoredBox(
                  color: _bgColor,
                  child: SizedBox(
                    width: 400.0,
                    height: 200.0,
                    child: Padding(
                      padding: const EdgeInsets.all(32.0),
                      child: MarkdownView(
                        'x^2^',
                        key: UniqueKey(),
                        theme: theme,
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
          final RenderMarkdownParagraph supLeaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(
            supLeaf.size.height,
            closeTo(plainHeight, 0.1),
            reason: 'x^2^ height at lineHeight $lineHeight, $textScaler',
          );
          final MarkdownParagraphLeaf supLeafWidget = tester
              .widget<MarkdownParagraphLeaf>(
                find.byType(MarkdownParagraphLeaf),
              );
          final TextStyle? scriptStyle = resolvedStyleForText(
            supLeafWidget.text,
            '2',
          );
          expect(
            scriptStyle?.height,
            lineHeight,
            reason: 'x^2^ script span height at lineHeight $lineHeight',
          );
          if (refTop != null) {
            final Uint8List supRgba = await _captureBoundaryPixels(
              tester,
              supBoundaryKey,
            );
            final double supTop = measureInkTop(
              supRgba,
              supBoundaryKey,
              supLeaf,
              probeX,
              -24,
              yEnd,
            )!;
            expect(
              refTop - supTop,
              closeTo(chrome.superscriptOffsetFactor * cell, 1.5),
              reason: 'x^2^ shift at lineHeight $lineHeight, $textScaler',
            );
          }

          // Subscript H~2~O lowers '2' by subscriptOffsetFactor * cell.
          final GlobalKey subBoundaryKey = GlobalKey();
          await tester.pumpWidget(
            wrapBody(
              RepaintBoundary(
                key: subBoundaryKey,
                child: ColoredBox(
                  color: _bgColor,
                  child: SizedBox(
                    width: 400.0,
                    height: 200.0,
                    child: Padding(
                      padding: const EdgeInsets.all(32.0),
                      child: MarkdownView(
                        'H~2~O',
                        key: UniqueKey(),
                        theme: theme,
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
          final RenderMarkdownParagraph subLeaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(
            subLeaf.size.height,
            closeTo(plainHeight, 0.1),
            reason: 'H~2~O height at lineHeight $lineHeight, $textScaler',
          );
          if (refTop != null) {
            final Uint8List subRgba = await _captureBoundaryPixels(
              tester,
              subBoundaryKey,
            );
            final double subTop = measureInkTop(
              subRgba,
              subBoundaryKey,
              subLeaf,
              probeX,
              -24,
              yEnd,
            )!;
            expect(
              subTop - refTop,
              closeTo(chrome.subscriptOffsetFactor * cell, 1.5),
              reason: 'H~2~O shift at lineHeight $lineHeight, $textScaler',
            );
          }
        }

        for (final double lineHeight in const <double>[2.0, 0.5]) {
          await verifyAtLineHeightAndScale(lineHeight, TextScaler.noScaling);
          await verifyAtLineHeightAndScale(
            lineHeight,
            const TextScaler.linear(2.0),
          );
        }
      },
    );

    // Mutations that redden this test:
    // (a) Omit shiftBoxes on RenderMarkdownParagraph or _SafeRenderParagraph ->
    //     raised highlight pixel at y = -1.0 is unhighlighted and vacated slot
    //     at y = 17.0 is highlighted.
    // (b) Omit dy in caret geometry -> endSelectionPoint stays at baseline.
    // (c) Omit unshift on drag -> dragging onto raised '2' misses '2'.
    testWidgets(
      'selects and highlights shifted scripts on both leaf (x^2^) and rich ([x^2^](u)) paths',
      (WidgetTester tester) async {
        const Color selectionCyan = Color(0xFF00AAFF);
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 20.0,
          lineHeight: 1.0,
          foreground: const Color(0x40000000),
        );
        final double expectedDy =
            -theme.chromeMetrics.superscriptOffsetFactor * 20.0;

        bool isBlueHighlighted(Color c) =>
            (c.b * 255).round() - (c.r * 255).round() > 80;

        Future<void> verifySelectionPath({required bool linked}) async {
          final GlobalKey boundaryKey = GlobalKey();
          String? selected;
          final String source = linked ? '[x^2^](https://example.com)' : 'x^2^';

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: RepaintBoundary(
                    key: boundaryKey,
                    child: ColoredBox(
                      color: _bgColor,
                      child: SizedBox(
                        width: 240.0,
                        height: 100.0,
                        child: SelectionArea(
                          key: UniqueKey(),
                          onSelectionChanged: (SelectedContent? content) {
                            selected = content?.plainText;
                          },
                          child: DefaultSelectionStyle(
                            selectionColor: selectionCyan,
                            child: Padding(
                              padding: const EdgeInsets.all(24.0),
                              child: MarkdownView(
                                source,
                                key: UniqueKey(),
                                theme: theme,
                                scrollable: false,
                                selectable: true,
                                delegates: MarkdownBuilderDelegates(
                                  onTapLink: linked
                                      ? (String _, String? _) {}
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderBox paragraphBox;
          final MarkdownTextLayout layout;
          if (linked) {
            expect(find.byType(MarkdownParagraphLeaf), findsNothing);
            final RenderParagraph rich = tester.renderObject<RenderParagraph>(
              _findMarkdownRichParagraph(),
            );
            paragraphBox = rich;
            layout = markdownTextLayoutOf(rich)!;
            final ui.TextBox shiftedBox = rich
                .getBoxesForSelection(
                  const TextSelection(baseOffset: 1, extentOffset: 2),
                )
                .single;
            final ui.TextBox unshiftedBox = layout.boxesForRange(1, 2).single;
            expect(shiftedBox.top - unshiftedBox.top, closeTo(expectedDy, 0.2));
          } else {
            expect(_findMarkdownRichParagraph(), findsNothing);
            final RenderMarkdownParagraph leaf = tester
                .renderObject<RenderMarkdownParagraph>(
                  find.byType(MarkdownParagraphLeaf),
                );
            paragraphBox = leaf;
            layout = markdownTextLayoutOf(leaf)!;
            final Rect shiftedRect = leaf.textRangeRect(1, 2)!;
            final ui.TextBox unshiftedBox = layout.boxesForRange(1, 2).single;
            expect(
              shiftedRect.top - unshiftedBox.top,
              closeTo(expectedDy, 0.2),
            );
          }

          // Select all first: verify copied text and shifted highlight pixels.
          if (linked) {
            final SelectionContainer container = tester
                .widget<SelectionContainer>(
                  find.descendant(
                    of: find.byType(MarkdownRichText),
                    matching: find.byType(SelectionContainer),
                  ),
                );
            final StaticSelectionContainerDelegate delegate =
                container.delegate! as StaticSelectionContainerDelegate;
            delegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
            await tester.pump();
            expect(
              delegate.getSelectedContent()?.plainText,
              'x2',
              reason: 'select all on $source',
            );
          } else {
            final RenderMarkdownParagraph leaf =
                paragraphBox as RenderMarkdownParagraph;
            leaf.debugSelectable!.dispatchSelectionEvent(
              const SelectAllSelectionEvent(),
            );
            await tester.pump();
            expect(
              leaf.debugSelectable!.getSelectedContent()?.plainText,
              'x2',
              reason: 'select all on $source',
            );
          }
          final Uint8List selectAllRgba = await _captureBoundaryPixels(
            tester,
            boundaryKey,
          );
          expect(
            isBlueHighlighted(
              _pixelInBoundary(
                selectAllRgba,
                boundaryKey,
                paragraphBox,
                const Offset(27.0, -1.0),
              ),
            ),
            isTrue,
            reason: 'select-all raised highlight pixel on $source',
          );
          expect(
            isBlueHighlighted(
              _pixelInBoundary(
                selectAllRgba,
                boundaryKey,
                paragraphBox,
                const Offset(27.0, 17.0),
              ),
            ),
            isFalse,
            reason: 'select-all vacated baseline highlight pixel on $source',
          );

          // Drag-select from 'x' onto the raised '2' glyph.
          selected = null;
          final TestGesture drag = await tester.startGesture(
            paragraphBox.localToGlobal(const Offset(4.0, 10.0)),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await drag.moveTo(
            paragraphBox.localToGlobal(const Offset(33.0, 2.0)),
          );
          await tester.pump();
          await drag.up();
          await tester.pump();
          expect(selected, 'x2', reason: 'drag select on $source');

          // End selection handle sits at the shifted caret for offset 2 upstream.
          const TextPosition endPos = TextPosition(
            offset: 2,
            affinity: TextAffinity.upstream,
          );
          final double expectedEndHandleDy;
          final double actualEndHandleDy;
          if (linked) {
            final SelectionContainer container = tester
                .widget<SelectionContainer>(
                  find.descendant(
                    of: find.byType(MarkdownRichText),
                    matching: find.byType(SelectionContainer),
                  ),
                );
            final StaticSelectionContainerDelegate delegate =
                container.delegate! as StaticSelectionContainerDelegate;
            actualEndHandleDy = delegate
                .selectables
                .first
                .value
                .endSelectionPoint!
                .localPosition
                .dy;
            expectedEndHandleDy =
                layout.caretOffset(endPos).dy +
                layout.caretHeight(endPos) +
                expectedDy;
          } else {
            final RenderMarkdownParagraph leaf =
                paragraphBox as RenderMarkdownParagraph;
            actualEndHandleDy =
                leaf.debugSelectable!.value.endSelectionPoint!.localPosition.dy;
            expectedEndHandleDy =
                layout.caretOffset(endPos).dy +
                layout.lineMetrics.first.height +
                expectedDy;
          }
          expect(
            actualEndHandleDy,
            closeTo(expectedEndHandleDy, 0.5),
            reason: 'end handle dy on $source',
          );

          // Highlight pixels cover the raised '2' above y = 0 and leave the
          // vacated baseline slot unhighlighted.
          final Uint8List rgba = await _captureBoundaryPixels(
            tester,
            boundaryKey,
          );
          expect(
            isBlueHighlighted(
              _pixelInBoundary(
                rgba,
                boundaryKey,
                paragraphBox,
                const Offset(27.0, -1.0),
              ),
            ),
            isTrue,
            reason: 'raised highlight pixel on $source',
          );
          expect(
            isBlueHighlighted(
              _pixelInBoundary(
                rgba,
                boundaryKey,
                paragraphBox,
                const Offset(27.0, 17.0),
              ),
            ),
            isFalse,
            reason: 'vacated baseline highlight pixel on $source',
          );
        }

        Future<void> verifyTwoLineOverhangDrag({required bool linked}) async {
          String? selected;
          final String source = linked
              ? 'abcd<br>[x^2^](https://example.com)'
              : 'abcd<br>x^2^';

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 240.0,
                    height: 120.0,
                    child: SelectionArea(
                      key: UniqueKey(),
                      onSelectionChanged: (SelectedContent? content) {
                        selected = content?.plainText;
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: MarkdownView(
                          source,
                          key: UniqueKey(),
                          theme: theme,
                          scrollable: false,
                          selectable: true,
                          delegates: MarkdownBuilderDelegates(
                            onTapLink: linked ? (String _, String? _) {} : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderBox paragraphBox;
          if (linked) {
            expect(find.byType(MarkdownParagraphLeaf), findsNothing);
            paragraphBox = tester.renderObject<RenderParagraph>(
              _findMarkdownRichParagraph(),
            );
          } else {
            expect(_findMarkdownRichParagraph(), findsNothing);
            paragraphBox = tester.renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
          }

          // Line 0 ('abcd') occupies y in [0, 20); line 1 ('x2') occupies
          // y in [20, 40) with '2' shifted 6 px upward into y in [18.16, 32.96).
          // Dragging from the start of 'x' on line 1 to (33, 19) lands inside
          // the raised overhang of '2' (line 0 unshifted, line 1 shifted).
          final TestGesture drag = await tester.startGesture(
            paragraphBox.localToGlobal(const Offset(4.0, 30.0)),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await drag.moveTo(
            paragraphBox.localToGlobal(const Offset(33.0, 19.0)),
          );
          await tester.pump();
          await drag.up();
          await tester.pump();
          expect(
            selected,
            contains('x2'),
            reason: 'two-line overhang drag select on $source',
          );
        }

        await verifySelectionPath(linked: false);
        await verifySelectionPath(linked: true);
        await verifyTwoLineOverhangDrag(linked: false);
        await verifyTwoLineOverhangDrag(linked: true);
      },
    );

    // Mutations that redden this test:
    // (a) Carry shift on a custom TextSpan subclass dropped by
    //     highlightInlineSpan -> '2' drops to the baseline when highlighted.
    // (b) Paint match background in Pass 1 only -> raised rect has no green.
    testWidgets(
      'paints find match highlight at the raised script rect and keeps the baseline slot clear',
      (WidgetTester tester) async {
        const Color matchGreen = Color(0xFF00CC44);
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 20.0,
          lineHeight: 1.0,
          foreground: const Color(0x40000000),
          findMatchColor: matchGreen,
          currentFindMatchColor: matchGreen,
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final GlobalKey boundaryKey = GlobalKey();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: RepaintBoundary(
                  key: boundaryKey,
                  child: ColoredBox(
                    color: _bgColor,
                    child: SizedBox(
                      width: 240.0,
                      height: 100.0,
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: MarkdownView(
                          'x<sup>2 2</sup>',
                          controller: controller,
                          theme: theme,
                          scrollable: false,
                          selectable: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final List<MarkdownTextMatch> matches = controller.find('2 2');
        expect(matches, hasLength(1));
        controller.setHighlights(matches);
        await tester.pump();

        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final Uint8List rgba = await _captureBoundaryPixels(
          tester,
          boundaryKey,
        );

        // The fill is read at the raised space: a matched glyph draws in
        // markdownTextOnFill's black and an Ahem glyph covers its whole box.
        expect(leaf.leafText, 'x2 2');
        final double spaceX = leaf.textRangeRect(2, 3)!.center.dx;
        final Color raisedPixel = _pixelInBoundary(
          rgba,
          boundaryKey,
          leaf,
          Offset(spaceX, -1.0),
        );
        expect(
          (raisedPixel.g * 255).round() - (raisedPixel.r * 255).round(),
          greaterThan(80),
          reason: 'Expected find match color at raised rect, got $raisedPixel',
        );
        final Color baselinePixel = _pixelInBoundary(
          rgba,
          boundaryKey,
          leaf,
          Offset(spaceX, 17.0),
        );
        expect(
          _isWhiteBg(baselinePixel),
          isTrue,
          reason: 'Expected page background at baseline, got $baselinePixel',
        );
      },
    );

    // Mutations that redden this test:
    // (a) Omit dy in positionInlineChildren -> tapping upper band of shifted
    //     image misses onTapLink and tapping vacated baseline slot fires it.
    // (b) Use BoxHeightStyle.max for shifted hit regions -> mouse drag on line
    //     1 at y = 12.5 over line 2's superscript x-range jumps to line 2.
    testWidgets(
      '[difference: superscript-hit-row] hit-tests shifted inline images at their shifted band and keeps adjacent-line drags on line 1',
      (WidgetTester tester) async {
        // Case (c): inline image inside a linked <sup>.
        final List<String> tappedLinks = <String>[];
        final MarkdownThemeData imageTheme = ahemTheme(
          fontSize: 20.0,
          lineHeight: 2.0,
        );
        const MarkdownUrlPolicy dataPolicy = MarkdownUrlPolicy.strict(
          allowSafeImageDataUrls: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: MarkdownView(
                    'x [<sup>![sup]($tinyPngDataUrl)</sup>]'
                    '(https://example.com) ![ref]($tinyPngDataUrl)',
                    options: const MarkdownOptions(imageUrlPolicy: dataPolicy),
                    theme: imageTheme,
                    scrollable: false,
                    selectable: false,
                    delegates: MarkdownBuilderDelegates(
                      imageUrlPolicy: dataPolicy,
                      onTapLink: (String dest, String? _) =>
                          tappedLinks.add(dest),
                      imageBuilder: (BuildContext _, ImageNode node) =>
                          SizedBox(
                            key: ValueKey<String>(node.alt),
                            width: 12.0,
                            height: 12.0,
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Rect refRect = tester.getRect(
          find.byKey(const ValueKey<String>('ref')),
        );
        final Rect supRect = tester.getRect(
          find.byKey(const ValueKey<String>('sup')),
        );
        final double expectedDy =
            -imageTheme.chromeMetrics.superscriptOffsetFactor * 20.0;
        expect(supRect.top - refRect.top, closeTo(expectedDy, 0.5));
        expect(supRect.bottom - refRect.bottom, closeTo(expectedDy, 0.5));

        // Tap upper band of shifted image (above unshifted baseline top).
        await tester.tapAt(Offset(supRect.center.dx, refRect.top - 3.0));
        await tester.pump();
        expect(tappedLinks, <String>['https://example.com']);

        // Tap vacated baseline slot (below shifted image bottom).
        tappedLinks.clear();
        await tester.tapAt(Offset(supRect.center.dx, refRect.bottom - 3.0));
        await tester.pump();
        expect(tappedLinks, isEmpty);

        // Case (d): drag on line 1 over line 2's superscript x-range stays on
        // line 1.
        final MarkdownThemeData dragTheme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.0,
        );
        for (final double y in const <double>[8.0, 12.5]) {
          String? selected;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SelectionArea(
                    key: UniqueKey(),
                    onSelectionChanged: (SelectedContent? content) {
                      selected = content?.plainText;
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: SizedBox(
                        width: 200.0,
                        child: MarkdownView(
                          'abcd<br>x<sup>2</sup>',
                          key: UniqueKey(),
                          theme: dragTheme,
                          scrollable: false,
                          selectable: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          final TestGesture drag = await tester.startGesture(
            leaf.localToGlobal(Offset(22.0, y)),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await drag.moveTo(leaf.localToGlobal(Offset(60.0, y)));
          await tester.pump();
          await drag.up();
          await tester.pump();
          expect(selected, 'bcd', reason: 'drag at y = $y must stay on line 1');
        }
      },
    );

    // Mutation that reddens this test: route scripts-only paragraphs to
    // RichText or resolve shifted-run offsets before finish() inserts bidi
    // flank marks.
    testWidgets(
      'routes scripts-only paragraphs to RenderMarkdownParagraph with zero WidgetSpans and resolves offsets after bidi flanks',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'H~2~O and x^2^ and <sup>raw</sup>',
                theme: ahemTheme(),
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownParagraphLeaf), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(MarkdownView),
            matching: find.byWidgetPredicate((Widget w) => w is RichText),
          ),
          findsNothing,
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        expect(leaf.leafText, 'H2O and x2 and raw');
        expect(leaf.leafText.contains('\uFFFC'), isFalse);
        expect(debugParagraphTables(leaf)!.shiftedRuns, hasLength(3));

        // Post-finish() offset resolution after a deferred bidi-flanked <kbd>.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'Hello مرحبا <kbd>x</kbd> مرحبا<sup>2</sup>',
                key: UniqueKey(),
                theme: ahemTheme(),
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rich = tester.renderObject<RenderParagraph>(
          _findMarkdownRichParagraph().first,
        );
        final String plain = rich.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(plain.contains('\u200F'), isTrue);
        final int twoIndex = plain.indexOf('2');
        expect(twoIndex, greaterThan(0));
        final InlineRunTables tables = debugParagraphTables(rich)!;
        expect(tables.shiftedRuns, hasLength(1));
        expect(tables.shiftedRuns.single.start, twoIndex);
        expect(tables.shiftedRuns.single.end, twoIndex + 1);
      },
    );

    // Mutation that reddens this test: emit bidi flank marks around script
    // runs -> leafText contains U+200E/U+200F/U+FFFC.
    testWidgets(
      'renders RTL scripts with zero flank marks, plain bidi order, and shifted selection box',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = ahemTheme(
          fontSize: 16.0,
          lineHeight: 1.5,
        );
        final double expectedDy =
            -theme.chromeMetrics.superscriptOffsetFactor * 16.0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Directionality(
                textDirection: TextDirection.rtl,
                child: SizedBox(
                  width: 320.0,
                  child: MarkdownView(
                    'مرجع2 نص',
                    key: UniqueKey(),
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownParagraph plainLeaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        final MarkdownTextLayout plainLayout = markdownTextLayoutOf(plainLeaf)!;
        final ui.TextBox plainWordBox = plainLayout.boxesForRange(0, 4).single;
        final ui.TextBox plainTwoBox = plainLayout.boxesForRange(4, 5).single;
        final ui.TextBox plainTailBox = plainLayout.boxesForRange(6, 8).single;
        expect(plainWordBox.left, greaterThan(plainTwoBox.left));
        expect(plainTwoBox.left, greaterThan(plainTailBox.left));

        for (final String source in const <String>[
          'مرجع<sup>2</sup> نص',
          'مرجع^2^ نص',
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Directionality(
                  textDirection: TextDirection.rtl,
                  child: SizedBox(
                    width: 320.0,
                    child: MarkdownView(
                      source,
                      key: UniqueKey(),
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(leaf.leafText, 'مرجع2 نص', reason: source);
          expect(leaf.leafText.contains('\u200E'), isFalse, reason: source);
          expect(leaf.leafText.contains('\u200F'), isFalse, reason: source);
          expect(leaf.leafText.contains('\uFFFC'), isFalse, reason: source);

          final MarkdownTextLayout layout = markdownTextLayoutOf(leaf)!;
          final ui.TextBox wordBox = layout.boxesForRange(0, 4).single;
          final ui.TextBox unshiftedTwoBox = layout.boxesForRange(4, 5).single;
          final ui.TextBox tailBox = layout.boxesForRange(6, 8).single;
          expect(
            wordBox.left,
            greaterThan(unshiftedTwoBox.left),
            reason: source,
          );
          expect(
            unshiftedTwoBox.left,
            greaterThan(tailBox.left),
            reason: source,
          );

          final Rect shiftedTwoRect = leaf.textRangeRect(4, 5)!;
          expect(
            shiftedTwoRect.top - unshiftedTwoBox.top,
            closeTo(expectedDy, 0.2),
            reason: source,
          );
        }
      },
    );

    // Mutation that reddens this test: omit maxShiftedRunsPerParagraph cap ->
    // debugShiftedRunGeometryCount equals 10000 instead of 1024.
    testWidgets(
      'caps shifted-run geometry at 1024 for a hostile 10000-script paragraph while wrapping as ordinary text',
      (WidgetTester tester) async {
        final String hostile = '<sup>x</sup> ' * 10000;
        debugResetShiftedRunGeometryCount();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 400.0,
                  child: MarkdownView(
                    hostile,
                    options: const MarkdownOptions(resolveHtml: true),
                    theme: ahemTheme(fontSize: 16.0, lineHeight: 1.2),
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(debugShiftedRunGeometryCount, maxShiftedRunsPerParagraph);
        expect(find.byType(MarkdownParagraphLeaf), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(MarkdownView),
            matching: find.byWidgetPredicate((Widget w) => w is RichText),
          ),
          findsNothing,
        );
        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        expect(markdownTextLayoutOf(leaf)!.lineMetrics.length, greaterThan(10));
      },
    );

    // Mutation that reddens this test: remove the `!built.drewContent &&
    // acc.hasFloatedMedia == hadFloatedMedia` guard in `_buildScriptSpan` and
    // call `recordShift` unconditionally -> anchor-only scripts record a
    // shifted run over the 0x0 anchor placeholder.
    testWidgets(
      'omits shifted runs for collapsed-whitespace and anchor-only scripts while shifting drawn scripts',
      (WidgetTester tester) async {
        final MarkdownThemeData theme = ahemTheme();

        for (final (String source, MarkdownOptions options)
            in const <(String, MarkdownOptions)>[
              ('x <sub> </sub>y', MarkdownOptions()),
              ('x <sup> </sup>y', MarkdownOptions()),
              ('x <sub> </sub>y', MarkdownOptions(resolveHtml: true)),
              ('x <sup> </sup>y', MarkdownOptions(resolveHtml: true)),
              ('x<sub> </sub>', MarkdownOptions()),
              ('x<sup> </sup>', MarkdownOptions()),
            ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  key: UniqueKey(),
                  options: options,
                  theme: theme,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(
            debugParagraphTables(leaf)!.shiftedRuns,
            isEmpty,
            reason: '$source (resolveHtml: ${options.resolveHtml})',
          );
        }

        const MarkdownOptions resolved = MarkdownOptions(resolveHtml: true);
        // Without a controller, an anchor-only script stays on the fast-leaf
        // path with no InlineControlScope and no shifted run.
        for (final (String source, MarkdownOptions options)
            in const <(String, MarkdownOptions)>[
              ('x<sup><a id="a"></a></sup>y', MarkdownOptions()),
              ('x<sup><a id="a"></a></sup>y', resolved),
            ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  key: UniqueKey(),
                  options: options,
                  theme: theme,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(
            find.byType(InlineControlScope),
            findsNothing,
            reason: '$source without controller',
          );
          expect(
            find.byType(MarkdownAnchorTarget),
            findsNothing,
            reason: '$source without controller',
          );
          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byType(MarkdownParagraphLeaf),
              );
          expect(
            debugParagraphTables(leaf)!.shiftedRuns,
            isEmpty,
            reason: '$source without controller',
          );
          expect(
            debugParagraphTables(leaf)!.controls,
            isEmpty,
            reason: '$source without controller',
          );
        }

        const List<(String, MarkdownOptions, String)> anchorCases =
            <(String, MarkdownOptions, String)>[
              ('x<sup><a id="a"></a></sup>y', MarkdownOptions(), 'a'),
              ('x<sub><a id="b"></a></sub>y', MarkdownOptions(), 'b'),
              ('x<sup><a id="c"></a></sup>y', resolved, 'c'),
              ('x<sub><a id="d"></a></sub>y', resolved, 'd'),
            ];
        for (final (String, MarkdownOptions, String) item in anchorCases) {
          final (String source, MarkdownOptions options, String slug) = item;
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  key: UniqueKey(),
                  options: options,
                  theme: theme,
                  controller: controller,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(
            find.byType(MarkdownAnchorTarget),
            findsNothing,
            reason: '$source (resolveHtml: ${options.resolveHtml})',
          );
          expect(
            find.byType(InlineControlScope),
            findsOneWidget,
            reason: '$source (resolveHtml: ${options.resolveHtml})',
          );
          final RenderParagraph rich = tester.renderObject<RenderParagraph>(
            _findMarkdownRichParagraph(),
          );
          final InlineRunTables tables = debugParagraphTables(rich)!;
          expect(
            tables.controls,
            hasLength(1),
            reason: '$source (resolveHtml: ${options.resolveHtml})',
          );
          expect(
            tables.controls.single.kind,
            InlineControlKind.anchor,
            reason: '$source (resolveHtml: ${options.resolveHtml})',
          );
          expect(tables.controls.single.anchorSlugs, <String>[
            slug,
          ], reason: '$source (resolveHtml: ${options.resolveHtml})');
          expect(
            tables.shiftedRuns,
            isEmpty,
            reason: '$source (resolveHtml: ${options.resolveHtml})',
          );
        }

        // Positive control: a script with drawn text records one shifted run.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'x<sup>2</sup>y',
                key: UniqueKey(),
                theme: theme,
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownParagraph positiveLeaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        expect(debugParagraphTables(positiveLeaf)!.shiftedRuns, hasLength(1));
      },
    );

    // Mutation that reddens this test: use `MarkdownRichText.rich(kbdSpan)`
    // unconditionally in the `KbdInlineNode` branch of `inline_renderer.dart`
    // -> keycap paragraph has empty `shiftedRuns`.
    testWidgets('resolves shifted script tables inside <kbd> keycaps', (
      WidgetTester tester,
    ) async {
      final MarkdownThemeData theme = ahemTheme();
      for (final String source in const <String>[
        '<kbd>x^2^</kbd>',
        '<kbd>x<sup>2</sup></kbd>',
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                source,
                key: UniqueKey(),
                options: const MarkdownOptions(resolveHtml: true),
                theme: theme,
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder keycapContainer = find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(Container),
        );
        expect(keycapContainer, findsOneWidget, reason: source);
        final Finder keycapRichFinder = find.descendant(
          of: keycapContainer,
          matching: _findMarkdownRichParagraph(),
        );
        expect(keycapRichFinder, findsOneWidget, reason: source);
        final RenderParagraph keycapRich = tester.renderObject<RenderParagraph>(
          keycapRichFinder,
        );
        expect(
          keycapRich.text.toPlainText(includeSemanticsLabels: false),
          'x2',
          reason: source,
        );
        final InlineRunTables tables = debugParagraphTables(keycapRich)!;
        expect(tables.shiftedRuns, hasLength(1), reason: source);
        expect(tables.shiftedRuns.single.start, 1, reason: source);
        expect(tables.shiftedRuns.single.end, 2, reason: source);
        expect(tables.shiftedRuns.single.factor, lessThan(0.0), reason: source);
      }
    });

    // Mutation that reddens this test: pass `scriptStyle` instead of `style`
    // to `_buildInlines` inside the `inlineHtmlDepth >= maxInlineHtmlWidgetDepth`
    // guard in `_buildScriptSpan` -> innermost fontSize scales 40 times instead
    // of 32.
    testWidgets('stops scaling script fontSize past maxInlineHtmlWidgetDepth', (
      WidgetTester tester,
    ) async {
      const double baseFontSize = 16.0;
      final MarkdownThemeData theme = ahemTheme(fontSize: baseFontSize);
      final double expectedFontSize =
          baseFontSize *
          math
              .pow(
                theme.chromeMetrics.scriptFontScale,
                maxInlineHtmlWidgetDepth,
              )
              .toDouble();

      for (final (
            String label,
            MarkdownInlineNode Function(MarkdownInlineNode) wrap,
          )
          in <(String, MarkdownInlineNode Function(MarkdownInlineNode))>[
            (
              'superscript',
              (MarkdownInlineNode child) =>
                  SuperscriptNode(children: <MarkdownInlineNode>[child]),
            ),
            (
              'subscript',
              (MarkdownInlineNode child) =>
                  SubscriptNode(children: <MarkdownInlineNode>[child]),
            ),
          ]) {
        MarkdownInlineNode node = const TextNode('deep');
        for (int depth = 0; depth < 40; depth++) {
          node = wrap(node);
        }
        final MarkdownDocument document = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            ParagraphNode(blockId: 'p', children: <MarkdownInlineNode>[node]),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                key: UniqueKey(),
                document: document,
                theme: theme,
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final MarkdownParagraphLeaf leafWidget = tester
            .widget<MarkdownParagraphLeaf>(find.byType(MarkdownParagraphLeaf));
        final TextStyle? innerStyle = resolvedStyleForText(
          leafWidget.text,
          'deep',
        );
        expect(innerStyle, isNotNull, reason: label);
        expect(
          innerStyle!.fontSize,
          closeTo(expectedFontSize, expectedFontSize * 1e-6),
          reason: label,
        );
      }
    });

    // Mutation that reddens this test: pass `false` for `underlineLinkText`
    // inside `_buildScriptSpan` -> script text inside a link holding an image
    // loses `TextDecoration.underline`.
    testWidgets(
      'underlines script text inside a link that also contains an image',
      (WidgetTester tester) async {
        const MarkdownUrlPolicy dataPolicy = MarkdownUrlPolicy.strict(
          allowSafeImageDataUrls: true,
        );
        final MarkdownThemeData theme = ahemTheme();

        for (final String source in <String>[
          '[x^2^ ![i]($tinyPngDataUrl)](https://example.com)',
          '[x<sup>2</sup> ![i]($tinyPngDataUrl)](https://example.com)',
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  key: UniqueKey(),
                  options: const MarkdownOptions(imageUrlPolicy: dataPolicy),
                  theme: theme,
                  scrollable: false,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    imageUrlPolicy: dataPolicy,
                    onTapLink: (String _, String? _) {},
                    imageBuilder: (BuildContext _, ImageNode _) =>
                        const SizedBox(width: 12.0, height: 12.0),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderParagraph rich = tester.renderObject<RenderParagraph>(
            _findMarkdownRichParagraph(),
          );
          final TextStyle? scriptStyle = resolvedStyleForText(rich.text, '2');
          expect(scriptStyle, isNotNull, reason: source);
          expect(
            scriptStyle!.decoration?.contains(TextDecoration.underline),
            isTrue,
            reason: source,
          );
          expect(
            debugParagraphTables(rich)!.shiftedRuns,
            hasLength(1),
            reason: source,
          );
        }
      },
    );
  });

  group('Placeholders in a shifted run', () {
    // Mutation: shifted positioning reads the paragraph's placeholders from
    // the object replacement characters of its layout text (red: the keycap
    // takes the shift of the author's character, which is not raised).
    testWidgets('a keycap inside a superscript is raised beside an '
        'author-typed object replacement character', (
      WidgetTester tester,
    ) async {
      Future<double> keycapDy(String data) async {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: MarkdownView(data))),
        );
        await tester.pump();
        final RenderParagraph paragraph =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<RenderParagraph>()
                .singleWhere(
                  (RenderParagraph p) =>
                      p.firstChild != null &&
                      p.text
                          .toPlainText(includeSemanticsLabels: false)
                          .startsWith('a'),
                );
        final TextParentData data0 =
            paragraph.firstChild!.parentData! as TextParentData;
        final List<TextBox> boxes = paragraph.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
        );
        return data0.offset!.dy - boxes.single.top;
      }

      final double plain = await keycapDy('a x<sup><kbd>K</kbd></sup>\n');
      final double authored = await keycapDy('a ￼ x<sup><kbd>K</kbd></sup>\n');
      final double unshifted = await keycapDy('a ￼ x<kbd>K</kbd>\n');
      expect(plain, lessThan(unshifted - 1));
      expect(authored, moreOrLessEquals(plain, epsilon: 0.01));
    });
  });
}
