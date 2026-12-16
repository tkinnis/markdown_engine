import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;

final class _RecordedRRect {
  const _RecordedRRect({
    required this.rrect,
    required this.color,
    required this.style,
  });

  final RRect rrect;
  final Color color;
  final PaintingStyle style;
}

final class _RecordedLine {
  const _RecordedLine({required this.p1, required this.p2});

  final Offset p1;
  final Offset p2;
}

final class _RecordingCanvas implements Canvas {
  final List<_RecordedRRect> rrects = <_RecordedRRect>[];
  final List<_RecordedLine> lines = <_RecordedLine>[];
  final List<Rect> rects = <Rect>[];

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add(
      _RecordedRRect(rrect: rrect, color: paint.color, style: paint.style),
    );
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    lines.add(_RecordedLine(p1: p1, p2: p2));
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add(rect);
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 2000.0, 2000.0);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _RecordingPaintingContext extends PaintingContext {
  _RecordingPaintingContext(this._canvas, Rect estimatedBounds)
    : super(ContainerLayer(), estimatedBounds);

  final _RecordingCanvas _canvas;
  int clipRectLayerCount = 0;
  int offsetLayerCount = 0;

  @override
  Canvas get canvas => _canvas;

  @override
  ClipRectLayer? pushClipRect(
    bool needsCompositing,
    Offset offset,
    Rect clipRect,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.hardEdge,
    ClipRectLayer? oldLayer,
  }) {
    if (needsCompositing) {
      clipRectLayerCount++;
    }
    painter(this, offset);
    return oldLayer;
  }

  @override
  void pushLayer(
    ContainerLayer childLayer,
    PaintingContextCallback painter,
    Offset offset, {
    Rect? childPaintBounds,
  }) {
    if (childLayer is ClipRectLayer) {
      clipRectLayerCount++;
    } else if (childLayer is OffsetLayer) {
      offsetLayerCount++;
    }
    painter(this, offset);
  }
}

({
  List<_RecordedRRect> rrects,
  List<_RecordedLine> lines,
  int clipRectLayers,
  int offsetLayers,
})
_recordPaint(RenderBox box) {
  final _RecordingCanvas canvas = _RecordingCanvas();
  final _RecordingPaintingContext ctx = _RecordingPaintingContext(
    canvas,
    Offset.zero & box.size,
  );
  box.paint(ctx, Offset.zero);
  return (
    rrects: canvas.rrects,
    lines: canvas.lines,
    clipRectLayers: ctx.clipRectLayerCount,
    offsetLayers: ctx.offsetLayerCount,
  );
}

Future<Uint8List> _capturePixels(WidgetTester tester, GlobalKey key) async {
  final RenderRepaintBoundary boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData? bytes = await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final ByteData? data = await image.toByteData();
    image.dispose();
    return data;
  });
  return bytes!.buffer.asUint8List();
}

bool _pixelBandDiffers({
  required Uint8List a,
  required Uint8List b,
  required int width,
  required int startRow,
  required int endRow,
}) {
  final int clampedStart = startRow.clamp(0, a.length ~/ (width * 4));
  final int clampedEnd = endRow.clamp(clampedStart, a.length ~/ (width * 4));
  for (int y = clampedStart; y < clampedEnd; y++) {
    final int rowStart = y * width * 4;
    final int rowEnd = rowStart + width * 4;
    for (int i = rowStart; i < rowEnd; i++) {
      if (a[i] != b[i]) {
        return true;
      }
    }
  }
  return false;
}

String _wideTableMarkdown({
  int columns = 12,
  int rows = 3,
  String? col1Text,
  String? lastColText,
}) {
  final List<String> headers = <String>[
    for (int c = 1; c <= columns; c++) 'ColumnHeader$c',
  ];
  final List<String> seps = List<String>.filled(columns, '---');
  final StringBuffer sb = StringBuffer()
    ..writeln('| ${headers.join(' | ')} |')
    ..writeln('| ${seps.join(' | ')} |');
  for (int r = 1; r <= rows; r++) {
    final List<String> cells = <String>[
      for (int c = 1; c <= columns; c++)
        if (r == 1 && c == 1 && col1Text != null)
          col1Text
        else if (r == 1 && c == columns && lastColText != null)
          lastColText
        else
          'Row${r}WideCell$c',
    ];
    sb.writeln('| ${cells.join(' | ')} |');
  }
  return sb.toString();
}

Finder _findLeafByText(String text) => find.byWidgetPredicate(
  (Widget w) => w is MarkdownParagraphLeaf && w.plainText == text,
);

Rect _matchGlobalRect(WidgetTester tester, String needle) {
  final RenderMarkdownParagraph leaf = tester
      .renderObject<RenderMarkdownParagraph>(_findLeafByText(needle));
  final Rect localRect = leaf.textRangeRect(0, needle.length)!;
  return MatrixUtils.transformRect(leaf.getTransformTo(null), localRect);
}

String _longCodeMarkdown({String? suffix}) {
  final String words = <String>[
    for (int i = 1; i <= 36; i++) 'tok${i.toString().padLeft(2, '0')}',
  ].join(' ');
  final String body =
      'final String longHorizontalLine = "$words${suffix ?? ''}";';
  return '```dart\n$body\n```\n';
}

String _fillerParagraphs(int count, {String prefix = 'Filler paragraph'}) {
  final StringBuffer sb = StringBuffer();
  for (int i = 1; i <= count; i++) {
    sb.writeln('$prefix number $i with enough prose to give vertical extent.');
    sb.writeln();
  }
  return sb.toString();
}

Widget _wrapViewport({
  required Widget child,
  Size size = const Size(600.0, 400.0),
  TextDirection textDirection = TextDirection.ltr,
  TargetPlatform platform = TargetPlatform.macOS,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(platform: platform, useMaterial3: true),
    home: Directionality(
      textDirection: textDirection,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: size.width, height: size.height, child: child),
        ),
      ),
    ),
  );
}

Offset _visibleLeafCenterIn(WidgetTester tester, Finder boxFinder) {
  final Rect boxRect = tester.getRect(boxFinder);
  final Finder leaves = find.descendant(
    of: boxFinder,
    matching: find.byType(MarkdownParagraphLeaf),
  );
  for (final Element el in leaves.evaluate()) {
    final RenderBox rb = el.renderObject! as RenderBox;
    final Offset center = rb.localToGlobal(rb.size.center(Offset.zero));
    if (center.dx > boxRect.left + 4.0 &&
        center.dx < boxRect.right - 4.0 &&
        center.dy > boxRect.top + 4.0 &&
        center.dy < boxRect.bottom - 20.0) {
      return center;
    }
  }
  throw StateError('No visible MarkdownParagraphLeaf inside $boxFinder');
}

final class _IntrinsicProbeBox extends LeafRenderObjectWidget {
  const _IntrinsicProbeBox({
    super.key,
    required this.minIntrinsicW,
    required this.maxIntrinsicW,
    this.fixedHeight = 40.0,
  });

  final double minIntrinsicW;
  final double maxIntrinsicW;
  final double fixedHeight;

  @override
  _RenderIntrinsicProbeBox createRenderObject(BuildContext context) {
    return _RenderIntrinsicProbeBox(
      minIntrinsicW: minIntrinsicW,
      maxIntrinsicW: maxIntrinsicW,
      fixedHeight: fixedHeight,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderIntrinsicProbeBox renderObject,
  ) {
    renderObject
      ..minIntrinsicW = minIntrinsicW
      ..maxIntrinsicW = maxIntrinsicW
      ..fixedHeight = fixedHeight;
  }
}

final class _RenderIntrinsicProbeBox extends RenderBox {
  _RenderIntrinsicProbeBox({
    required this._minIntrinsicW,
    required this._maxIntrinsicW,
    required this._fixedHeight,
  });

  double _minIntrinsicW;
  double _maxIntrinsicW;
  double _fixedHeight;

  int minIntrinsicWidthCalls = 0;
  int maxIntrinsicWidthCalls = 0;
  BoxConstraints? lastConstraints;
  double? lastMinIntrinsicHeightQueryWidth;
  double? lastMaxIntrinsicHeightQueryWidth;

  set minIntrinsicW(double value) {
    if (_minIntrinsicW == value) {
      return;
    }
    _minIntrinsicW = value;
    markNeedsLayout();
  }

  set maxIntrinsicW(double value) {
    if (_maxIntrinsicW == value) {
      return;
    }
    _maxIntrinsicW = value;
    markNeedsLayout();
  }

  set fixedHeight(double value) {
    if (_fixedHeight == value) {
      return;
    }
    _fixedHeight = value;
    markNeedsLayout();
  }

  double _preferredWidthFor(BoxConstraints constraints) =>
      constraints.constrainWidth(_maxIntrinsicW);

  @override
  double computeMinIntrinsicWidth(double height) {
    minIntrinsicWidthCalls++;
    return _minIntrinsicW;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    maxIntrinsicWidthCalls++;
    return _maxIntrinsicW;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    lastMinIntrinsicHeightQueryWidth = width;
    return _fixedHeight;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    lastMaxIntrinsicHeightQueryWidth = width;
    return _fixedHeight;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    return constraints.constrain(
      Size(_preferredWidthFor(constraints), _fixedHeight),
    );
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    return _preferredWidthFor(constraints) / 10.0;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    return size.width / 10.0;
  }

  @override
  void performLayout() {
    lastConstraints = constraints;
    size = constraints.constrain(
      Size(_preferredWidthFor(constraints), _fixedHeight),
    );
  }
}

final class _BaselineProbeBox extends SingleChildRenderObjectWidget {
  const _BaselineProbeBox({super.key, required super.child});

  @override
  _RenderBaselineProbeBox createRenderObject(BuildContext context) =>
      _RenderBaselineProbeBox();
}

final class _RenderBaselineProbeBox extends RenderProxyBox {
  double? lastActualBaseline;

  @override
  void performLayout() {
    super.performLayout();
    lastActualBaseline = child?.getDistanceToBaseline(TextBaseline.alphabetic);
  }
}

void main() {
  group('Horizontal overflow scrolling', () {
    testWidgets(
      '1. trackpad horizontal pan, pinch/rotate rejection, touch/stylus drag, vertical-dominant page pass-through, and nested-overflow arena handoff',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omitting PointerPanZoomStartEvent
        // arena registration; returning false from isPointerAllowed or deleting
        // PointerMoveEvent / touch addPointer branches; deleting pinch/rotate
        // rejection ((scale - 1).abs() > 0.01 || rotation.abs() > 0.01);
        // accepting the arena without |dx| >= |dy|; blocking an outer
        // RenderHorizontalOverflowBox when a pinned inner box rejects; or
        // omitting _isPanning scrollbar brightening.
        final ScrollController sc = ScrollController();
        addTearDown(sc.dispose);

        final String md =
            '${_wideTableMarkdown()}\n'
            '${_longCodeMarkdown()}\n'
            '${_fillerParagraphs(40)}';

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 500.0),
            child: MarkdownView(
              md,
              scrollController: sc,
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        final Finder overflowBoxes = find.byType(MarkdownHorizontalOverflowBox);
        expect(overflowBoxes, findsNWidgets(2));
        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(overflowBoxes.at(0));
        final RenderHorizontalOverflowBox codeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(overflowBoxes.at(1));
        expect(tableBox.debugMaxScrollOffset, greaterThan(200.0));
        expect(codeBox.debugMaxScrollOffset, greaterThan(200.0));

        // Resting scrollbar thumb alpha is 0.35.
        final double restingAlpha = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .last
            .color
            .a;
        expect(restingAlpha, closeTo(0.35, 0.02));

        // Trackpad horizontal-dominant pan on table scrolls table only and
        // brightens scrollbar to 0.55 while panning.
        final Offset tableCenter = tester.getCenter(overflowBoxes.at(0));
        final TestPointer p1 = TestPointer(1, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(p1.panZoomStart(tableCenter));
        await tester.sendEventToBinding(
          p1.panZoomUpdate(tableCenter, pan: const Offset(-140.0, -15.0)),
        );
        await tester.pump();

        expect(tableBox.debugScrollOffset, closeTo(140.0, 1.0));
        expect(sc.offset, 0.0);
        expect(tableBox.debugIsPanning, isTrue);
        final double activePanAlpha = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .last
            .color
            .a;
        expect(activePanAlpha, closeTo(0.55, 0.02));

        await tester.sendEventToBinding(p1.panZoomEnd());
        await tester.pump();
        expect(tableBox.debugIsPanning, isFalse);
        final double settledAlpha = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .last
            .color
            .a;
        expect(settledAlpha, closeTo(0.35, 0.02));

        // Trackpad horizontal-dominant pan on code block scrolls code only.
        final Offset codeCenter = tester.getCenter(overflowBoxes.at(1));
        final TestPointer p2 = TestPointer(2, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(p2.panZoomStart(codeCenter));
        await tester.sendEventToBinding(
          p2.panZoomUpdate(codeCenter, pan: const Offset(-140.0, -12.0)),
        );
        await tester.sendEventToBinding(p2.panZoomEnd());
        await tester.pump();

        expect(codeBox.debugScrollOffset, closeTo(140.0, 1.0));
        expect(sc.offset, 0.0);

        // Trackpad pinch and rotation gestures are rejected without scrolling.
        final double tableOffsetBeforePinch = tableBox.debugScrollOffset;
        final TestPointer pinchPtr = TestPointer(7, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pinchPtr.panZoomStart(tableCenter));
        await tester.sendEventToBinding(
          pinchPtr.panZoomUpdate(
            tableCenter,
            pan: const Offset(-80.0, 0.0),
            scale: 1.5,
          ),
        );
        await tester.sendEventToBinding(pinchPtr.panZoomEnd());
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(tableOffsetBeforePinch, 1e-6),
        );
        expect(tableBox.debugIsPanning, isFalse);

        final TestPointer rotatePtr = TestPointer(
          8,
          PointerDeviceKind.trackpad,
        );
        await tester.sendEventToBinding(rotatePtr.panZoomStart(tableCenter));
        await tester.sendEventToBinding(
          rotatePtr.panZoomUpdate(
            tableCenter,
            pan: const Offset(-80.0, 0.0),
            rotation: 0.25,
          ),
        );
        await tester.sendEventToBinding(rotatePtr.panZoomEnd());
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(tableOffsetBeforePinch, 1e-6),
        );
        expect(tableBox.debugIsPanning, isFalse);

        // Touch and stylus content drags scroll horizontally without moving
        // the outer vertical Scrollable.
        final TestGesture touchDrag = await tester.startGesture(
          tableCenter,
          kind: PointerDeviceKind.touch,
        );
        await touchDrag.moveBy(const Offset(-90.0, 0.0));
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(tableOffsetBeforePinch + 90.0, 1.0),
        );
        expect(tableBox.debugIsPanning, isTrue);
        expect(sc.offset, 0.0);
        await touchDrag.up();
        await tester.pump();
        expect(tableBox.debugIsPanning, isFalse);

        final TestGesture stylusDrag = await tester.startGesture(
          tableCenter,
          kind: PointerDeviceKind.stylus,
        );
        await stylusDrag.moveBy(const Offset(-50.0, 0.0));
        await tester.pump();
        await stylusDrag.up();
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(tableOffsetBeforePinch + 140.0, 1.0),
        );
        expect(sc.offset, 0.0);

        // Vertical-dominant trackpad pan passes through to outer Scrollable.
        // Send a second update after crossing drag slop because Scrollable uses
        // DragStartBehavior.start and consumes the threshold-crossing delta.
        final double tableOffsetBefore = tableBox.debugScrollOffset;
        final TestPointer p3 = TestPointer(3, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(p3.panZoomStart(tableCenter));
        await tester.sendEventToBinding(
          p3.panZoomUpdate(tableCenter, pan: const Offset(-5.0, -40.0)),
        );
        await tester.sendEventToBinding(
          p3.panZoomUpdate(tableCenter, pan: const Offset(-25.0, -140.0)),
        );
        await tester.sendEventToBinding(p3.panZoomEnd());
        await tester.pump();

        expect(sc.offset, greaterThan(0.0));
        expect(tableBox.debugScrollOffset, closeTo(tableOffsetBefore, 1e-6));

        // Nested overflowing MarkdownHorizontalOverflowBox inside an
        // overflowing outer MarkdownHorizontalOverflowBox (arena handoff L2).
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(500.0, 400.0),
            child: const CustomScrollView(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: MarkdownHorizontalOverflowBox(
                    theme: MarkdownThemeData.fallback,
                    showScrollbar: true,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SizedBox(
                          width: 240.0,
                          child: MarkdownHorizontalOverflowBox(
                            theme: MarkdownThemeData.fallback,
                            showScrollbar: true,
                            child: SizedBox(width: 520.0, height: 60.0),
                          ),
                        ),
                        SizedBox(width: 600.0, height: 60.0),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        final Finder nestedBoxes = find.byType(MarkdownHorizontalOverflowBox);
        expect(nestedBoxes, findsNWidgets(2));
        final RenderHorizontalOverflowBox outerTable = tester
            .renderObject<RenderHorizontalOverflowBox>(nestedBoxes.at(0));
        final RenderHorizontalOverflowBox innerCode = tester
            .renderObject<RenderHorizontalOverflowBox>(nestedBoxes.at(1));
        expect(outerTable.debugMaxScrollOffset, closeTo(340.0, 1.0));
        expect(innerCode.debugMaxScrollOffset, closeTo(280.0, 1.0));

        // Swipe inside inner box: inner scrolls first while outer stays at 0.
        final Rect innerRect = tester.getRect(nestedBoxes.at(1));
        final Offset innerHit = Offset(
          innerRect.left + 40.0,
          innerRect.top + 20.0,
        );
        final TestPointer pInner = TestPointer(4, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pInner.panZoomStart(innerHit));
        await tester.sendEventToBinding(
          pInner.panZoomUpdate(innerHit, pan: const Offset(-60.0, 0.0)),
        );
        await tester.sendEventToBinding(pInner.panZoomEnd());
        await tester.pump();
        expect(innerCode.debugScrollOffset, closeTo(60.0, 1.0));
        expect(outerTable.debugScrollOffset, 0.0);

        // Pin inner box to its far end, then swipe again in the same direction:
        // inner rejects in the arena so the outer table scrolls immediately.
        final TestPointer pPin = TestPointer(5, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pPin.panZoomStart(innerHit));
        await tester.sendEventToBinding(
          pPin.panZoomUpdate(
            innerHit,
            pan: Offset(-(innerCode.debugMaxScrollOffset + 100.0), 0.0),
          ),
        );
        await tester.sendEventToBinding(pPin.panZoomEnd());
        await tester.pump();
        expect(
          innerCode.debugScrollOffset,
          closeTo(innerCode.debugMaxScrollOffset, 1e-3),
        );

        final TestPointer pHandoff = TestPointer(6, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pHandoff.panZoomStart(innerHit));
        await tester.sendEventToBinding(
          pHandoff.panZoomUpdate(innerHit, pan: const Offset(-80.0, 0.0)),
        );
        await tester.sendEventToBinding(pHandoff.panZoomEnd());
        await tester.pump();
        expect(outerTable.debugScrollOffset, closeTo(80.0, 1.0));
      },
    );

    testWidgets(
      '2. Shift+wheel, horizontal wheel, pointerSignalResolver isolation, nested wheel handoff, and mouse-drag selection',
      (WidgetTester tester) async {
        // Mutations that must redden this test: dropping isShiftPressed wheel
        // swap; omitting pointerSignalResolver.register (outer scroll moves by
        // 30); omitting !_hasTravelInDirection && _hasOverflowingAncestor
        // nested wheel boundary handoff; or retaining raw PointerMoveEvent
        // mouse content panning.
        final ScrollController sc = ScrollController();
        addTearDown(sc.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView(
              '${_wideTableMarkdown()}\n${_fillerParagraphs(40)}',
              scrollController: sc,
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        final Finder boxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(boxFinder);
        final Offset tableCenter = tester.getCenter(boxFinder);

        // Mouse primary drag across table cells selects text without panning.
        final Rect cellRect = tester.getRect(boxFinder);
        final Offset dragStart = Offset(
          cellRect.left + 12.0,
          cellRect.top + 14.0,
        );
        final Offset dragEnd = Offset(
          cellRect.left + 140.0,
          cellRect.top + 14.0,
        );
        final TestGesture mouseDrag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        addTearDown(mouseDrag.removePointer);
        await mouseDrag.down(dragStart);
        await tester.pump();
        await mouseDrag.moveTo(dragEnd);
        await tester.pump();
        await mouseDrag.up();
        await tester.pump();

        expect(tableBox.debugScrollOffset, 0.0);
        final List<RenderMarkdownParagraph> cellParagraphs = tester
            .renderObjectList<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            )
            .toList();
        expect(
          cellParagraphs.any(
            (RenderMarkdownParagraph p) =>
                p.debugSelectable?.value.status == SelectionStatus.uncollapsed,
          ),
          isTrue,
        );

        // Shift + vertical wheel scrolls horizontally without moving outer scroll.
        final TestPointer wheelPointer = TestPointer(
          10,
          PointerDeviceKind.mouse,
        );
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        try {
          await tester.sendEventToBinding(wheelPointer.hover(tableCenter));
          await tester.sendEventToBinding(
            wheelPointer.scroll(const Offset(0.0, 120.0)),
          );
          await tester.pump();
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        expect(tableBox.debugScrollOffset, closeTo(120.0, 1.0));
        expect(sc.offset, 0.0);

        // Diagonal horizontal-dominant wheel claims pointerSignalResolver so
        // outer vertical scroll stays at 0.0.
        await tester.sendEventToBinding(
          wheelPointer.scroll(const Offset(100.0, 30.0)),
        );
        await tester.pump();
        expect(tableBox.debugScrollOffset, closeTo(220.0, 1.0));
        expect(sc.offset, 0.0);

        // Nested overflowing boxes hand off horizontal wheel signals to the
        // outer box once the inner box is pinned at its boundary.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(500.0, 400.0),
            child: const CustomScrollView(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: MarkdownHorizontalOverflowBox(
                    theme: MarkdownThemeData.fallback,
                    showScrollbar: true,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SizedBox(
                          width: 240.0,
                          child: MarkdownHorizontalOverflowBox(
                            theme: MarkdownThemeData.fallback,
                            showScrollbar: true,
                            child: SizedBox(width: 520.0, height: 60.0),
                          ),
                        ),
                        SizedBox(width: 600.0, height: 60.0),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        final Finder nestedBoxes = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox outerBox = tester
            .renderObject<RenderHorizontalOverflowBox>(nestedBoxes.at(0));
        final RenderHorizontalOverflowBox innerBox = tester
            .renderObject<RenderHorizontalOverflowBox>(nestedBoxes.at(1));
        final Rect innerRect = tester.getRect(nestedBoxes.at(1));
        final Offset innerHit = Offset(
          innerRect.left + 40.0,
          innerRect.top + 20.0,
        );

        final TestPointer nestedWheel = TestPointer(
          11,
          PointerDeviceKind.mouse,
        );
        await tester.sendEventToBinding(nestedWheel.hover(innerHit));
        await tester.sendEventToBinding(
          nestedWheel.scroll(const Offset(60.0, 0.0)),
        );
        await tester.pump();
        expect(innerBox.debugScrollOffset, closeTo(60.0, 1.0));
        expect(outerBox.debugScrollOffset, 0.0);

        await tester.sendEventToBinding(
          nestedWheel.scroll(
            Offset(innerBox.debugMaxScrollOffset + 100.0, 0.0),
          ),
        );
        await tester.pump();
        expect(
          innerBox.debugScrollOffset,
          closeTo(innerBox.debugMaxScrollOffset, 1e-3),
        );
        expect(outerBox.debugScrollOffset, 0.0);

        await tester.sendEventToBinding(
          nestedWheel.scroll(const Offset(70.0, 0.0)),
        );
        await tester.pump();
        expect(outerBox.debugScrollOffset, closeTo(70.0, 1.0));
      },
    );

    testWidgets(
      '3. fitting table and code block allocate zero extra layers, scrollbars, focus nodes, or recognizers, and dispose releases handles',
      (WidgetTester tester) async {
        // Mutations that must redden this test: pushing ClipRectLayer or
        // reserving scrollbarBandExtent when _maxScrollOffset == 0.0; eagerly
        // allocating recognizers or FocusNode on mount; or omitting handle and
        // recognizer cleanup in dispose().
        const String fittingMd =
            '| A | B | C |\n'
            '| - | - | - |\n'
            '| 1 | 2 | 3 |\n\n'
            '```dart\nfinal int x = 1;\n```\n';

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 600.0),
            child: const MarkdownView(
              fittingMd,
              theme: MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        final Finder boxes = find.byType(MarkdownHorizontalOverflowBox);
        expect(boxes, findsNWidgets(2));

        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(boxes.at(0));
        final RenderHorizontalOverflowBox codeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(boxes.at(1));

        for (final RenderHorizontalOverflowBox box
            in <RenderHorizontalOverflowBox>[tableBox, codeBox]) {
          expect(box.debugMaxScrollOffset, 0.0);
          expect(box.debugHasClipLayer, isFalse);
          expect(box.debugRecognizerCount, 0);
          expect(box.debugHasFocusNode, isFalse);

          final SemanticsConfiguration semConfig = SemanticsConfiguration();
          box.describeSemanticsConfiguration(semConfig);
          expect(semConfig.isSemanticBoundary, isFalse);

          final rec = _recordPaint(box);
          expect(rec.clipRectLayers, 0);
          expect(rec.offsetLayers, 0);
          expect(
            rec.rrects.where(
              (_RecordedRRect r) => r.style == PaintingStyle.fill,
            ),
            isEmpty,
          );
        }

        // Exact zero bottom clearance on fitting table and fitting code block.
        final RenderBox tableChild = tableBox.child!;
        expect(tableBox.size.height, closeTo(tableChild.size.height, 1e-6));
        final RenderBox codeChild = codeBox.child!;
        expect(
          codeBox.size.height,
          closeTo(codeChild.size.height + 24.0, 1e-6),
        );

        // Overflowing table allocates recognizers lazily on pan and thumb drag,
        // and dispose() releases all handles cleanly on unmount.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 400.0),
            child: MarkdownView(
              _wideTableMarkdown(),
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        final Finder wideFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox wideBox = tester
            .renderObject<RenderHorizontalOverflowBox>(wideFinder);
        expect(wideBox.debugMaxScrollOffset, greaterThan(100.0));
        expect(wideBox.debugRecognizerCount, 0);
        expect(wideBox.debugHasFocusNode, isTrue);

        // Pan allocates pan recognizer.
        final Rect boxRect = tester.getRect(wideFinder);
        final TestPointer panPtr = TestPointer(20, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(panPtr.panZoomStart(boxRect.center));
        await tester.sendEventToBinding(
          panPtr.panZoomUpdate(boxRect.center, pan: const Offset(-40.0, 0.0)),
        );
        await tester.sendEventToBinding(panPtr.panZoomEnd());
        await tester.pump();
        expect(wideBox.debugRecognizerCount, 1);

        // Pressing inside scrollbar band allocates thumb drag recognizer.
        final Offset barPt = Offset(boxRect.left + 20.0, boxRect.bottom - 5.0);
        final TestGesture barGesture = await tester.startGesture(
          barPt,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await barGesture.up();
        await tester.pump();
        expect(wideBox.debugRecognizerCount, 2);

        // Unmount and verify clean disposal with zero leaked handles/routes.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(wideBox.debugRecognizerCount, 0);
        expect(wideBox.debugHasClipLayer, isFalse);
        expect(wideBox.debugHasFocusNode, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '4. always-on-overflow scrollbar across platforms, fixed clearance (14px table, 2px code), intrinsic heights, brightening, thumb drag, track page-step, hover reset on drag/up, and cursors',
      (WidgetTester tester) async {
        // Mutations that must redden this test: gating scrollbar on desktop or
        // hover; failing to reserve 14px (table) or 2px (code) bottom clearance
        // in layout or computeMinIntrinsicHeight/computeMaxIntrinsicHeight, or
        // shifting height on hover; jumping thumb directly to click X instead
        // of stepping 0.8 * viewportWidth; omitting mouse PointerMoveEvent or
        // PointerUpEvent scrollbar hover updates; or returning wrong mouse
        // cursor over content vs scrollbar band.
        final String md =
            '${_wideTableMarkdown(col1Text: '[LinkCell](https://example.com)')}\n'
            '${_longCodeMarkdown()}\n';

        for (final TargetPlatform platform in <TargetPlatform>[
          TargetPlatform.macOS,
          TargetPlatform.iOS,
          TargetPlatform.android,
        ]) {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(480.0, 480.0),
              platform: platform,
              child: MarkdownView(md, theme: const MarkdownThemeData.light()),
            ),
          );
          await tester.pump();

          final Finder boxes = find.byType(MarkdownHorizontalOverflowBox);
          final RenderHorizontalOverflowBox tableBox = tester
              .renderObject<RenderHorizontalOverflowBox>(boxes.at(0));
          final RenderHorizontalOverflowBox codeBox = tester
              .renderObject<RenderHorizontalOverflowBox>(boxes.at(1));

          // Table reserves full 14.0px band; code block with 12.0px bottom
          // padding reserves max(0, 14 - 12) = 2.0px.
          expect(
            tableBox.size.height - tableBox.child!.size.height,
            closeTo(14.0, 1e-6),
          );
          expect(
            codeBox.size.height - (codeBox.child!.size.height + 24.0),
            closeTo(2.0, 1e-6),
          );

          // Intrinsic height queries agree with layout at finite overflowing
          // widths and omit extraBottom at infinite width.
          expect(
            tableBox.getMinIntrinsicHeight(480.0),
            closeTo(tableBox.size.height, 1e-6),
          );
          expect(
            tableBox.getMaxIntrinsicHeight(480.0),
            closeTo(tableBox.size.height, 1e-6),
          );
          expect(
            tableBox.getMinIntrinsicHeight(double.infinity),
            closeTo(tableBox.child!.size.height, 1e-6),
          );
          expect(
            codeBox.getMinIntrinsicHeight(480.0),
            closeTo(codeBox.size.height, 1e-6),
          );
          expect(
            codeBox.getMaxIntrinsicHeight(480.0),
            closeTo(codeBox.size.height, 1e-6),
          );
          expect(
            codeBox.getMinIntrinsicHeight(double.infinity),
            closeTo(codeBox.child!.size.height + 24.0, 1e-6),
          );

          // Resting scrollbar draws immediately on every platform at 0.35 alpha
          // strictly below child content, with no track fill.
          final List<_RecordedRRect> tableFills = _recordPaint(tableBox).rrects
              .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
              .toList();
          expect(tableFills.length, 1);
          expect(tableFills.single.color.a, closeTo(0.35, 0.02));
          expect(
            tableFills.single.rrect.top,
            greaterThanOrEqualTo(tableBox.child!.size.height + 4.0 - 1e-6),
          );

          final List<_RecordedRRect> codeFills = _recordPaint(codeBox).rrects
              .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
              .toList();
          expect(codeFills.length, 1);
          expect(codeFills.single.color.a, closeTo(0.35, 0.02));
          expect(
            codeFills.single.rrect.top,
            greaterThanOrEqualTo(
              12.0 + codeBox.child!.size.height + 4.0 - 1e-6,
            ),
          );
        }

        // Interactive hover, cursor, thumb drag, track page-step, widen-to-fit,
        // and horizontalScrollbar: false opt-out on macOS.
        tester.view.physicalSize = const Size(4200.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        double hostWidth = 480.0;
        MarkdownRenderOptions renderOpts = const MarkdownRenderOptions();
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              platform: TargetPlatform.macOS,
              useMaterial3: true,
            ),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: hostWidth,
                      height: 480.0,
                      child: MarkdownView(
                        md,
                        renderOptions: renderOpts,
                        delegates: MarkdownBuilderDelegates(
                          onTapLink: (String _, String? _) {},
                        ),
                        theme: const MarkdownThemeData.light(),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder boxes = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(boxes.at(0));
        final double initialHeight = tableBox.size.height;
        final Rect tableRect = tester.getRect(boxes.at(0));

        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(479.0, 479.0));
        await tester.pump();

        // Hover over selectable text in content area: height unchanged, thumb
        // brightens to 0.55, cursor is SystemMouseCursors.text.
        final Offset textContentPt = Offset(
          tableRect.left + 120.0,
          tableRect.top + 14.0,
        );
        await mouse.moveTo(textContentPt);
        await tester.pump();
        expect(tableBox.size.height, initialHeight);
        final List<_RecordedRRect> hoverContentFills = _recordPaint(tableBox)
            .rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .toList();
        expect(hoverContentFills.length, 1);
        expect(hoverContentFills.single.color.a, closeTo(0.55, 0.02));
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.text,
        );

        // Hover over link inside table cell: SystemMouseCursors.click wins.
        final Offset linkCenter = tester.getCenter(find.text('LinkCell'));
        await mouse.moveTo(linkCenter);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );

        // Hover over bottom scrollbar band: height unchanged, track draws at
        // 0.20, thumb at 0.55, cursor is SystemMouseCursors.basic.
        final Offset barLeftPt = Offset(
          tableRect.left + 20.0,
          tableRect.bottom - 7.0,
        );
        await mouse.moveTo(barLeftPt);
        await tester.pump();
        expect(tableBox.size.height, initialHeight);
        final List<_RecordedRRect> barHoverFills = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .toList();
        expect(barHoverFills.length, 2);
        expect(barHoverFills[0].color.a, closeTo(0.20, 0.02));
        expect(barHoverFills[1].color.a, closeTo(0.55, 0.02));
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        // Drag thumb right: thumb brightens to 0.75 while dragging and advances
        // scrollOffset proportionally.
        final RRect restingThumb = barHoverFills[1].rrect;
        final Offset thumbCenter = Offset(
          tableRect.left + restingThumb.center.dx,
          tableRect.top + restingThumb.center.dy,
        );
        await mouse.down(thumbCenter);
        await tester.pump();
        await mouse.moveBy(const Offset(40.0, 0.0));
        await tester.pump();
        expect(tableBox.debugIsThumbDragging, isTrue);
        final List<_RecordedRRect> dragFills = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .toList();
        expect(dragFills.length, 2);
        expect(dragFills[1].color.a, closeTo(0.75, 0.02));
        final double afterDrag = tableBox.debugScrollOffset;
        expect(afterDrag, greaterThan(40.0));
        await mouse.up();
        await tester.pump();
        expect(tableBox.debugIsThumbDragging, isFalse);

        // Primary click on open track right of thumb steps by 0.8 * viewportW.
        final double expectedPage = 0.8 * tableBox.size.width;
        final Offset trackRightPt = Offset(
          tableRect.right - 12.0,
          tableRect.bottom - 7.0,
        );
        await mouse.moveTo(trackRightPt);
        await mouse.down(trackRightPt);
        await mouse.up();
        await tester.pump();
        final double afterRightClick = tableBox.debugScrollOffset;
        expect(
          afterRightClick,
          closeTo(
            (afterDrag + expectedPage).clamp(
              0.0,
              tableBox.debugMaxScrollOffset,
            ),
            1.0,
          ),
        );

        // Primary click on open track left of thumb steps back by 0.8 * viewportW.
        final Offset trackLeftPt = Offset(
          tableRect.left + 8.0,
          tableRect.bottom - 7.0,
        );
        await mouse.moveTo(trackLeftPt);
        await mouse.down(trackLeftPt);
        await mouse.up();
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(
            (afterRightClick - expectedPage).clamp(
              0.0,
              tableBox.debugMaxScrollOffset,
            ),
            1.0,
          ),
        );

        // Pressing on thumb, dragging vertically onto content, and releasing
        // without a subsequent PointerHoverEvent clears scrollbar hover so the
        // track pill hides and cursor returns to MouseCursor.defer.
        await mouse.moveTo(barLeftPt);
        await tester.pump();
        final List<_RecordedRRect> barFills = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .toList();
        expect(barFills.length, 2);
        final Offset currentThumbCenter = Offset(
          tableRect.left + barFills[1].rrect.center.dx,
          tableRect.top + barFills[1].rrect.center.dy,
        );
        await mouse.moveTo(currentThumbCenter);
        await tester.pump();
        await mouse.down(currentThumbCenter);
        await tester.pump();
        expect(tableBox.debugIsThumbDragging, isTrue);
        await mouse.moveTo(Offset(currentThumbCenter.dx, tableRect.top + 16.0));
        await tester.pump();
        await mouse.up();
        await tester.pump();
        expect(tableBox.debugIsThumbDragging, isFalse);
        expect(tableBox.cursor, MouseCursor.defer);
        final List<_RecordedRRect> upFills = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .toList();
        expect(upFills.length, 1);
        expect(upFills.single.color.a, closeTo(0.55, 0.02));

        // Pressing on open track and moving onto a visible table cell while
        // holding the button clears the track pill on PointerMoveEvent and
        // restores SystemMouseCursors.text without any subsequent hover.
        await mouse.moveTo(trackRightPt);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );
        await mouse.down(trackRightPt);
        await tester.pump();
        final Offset visibleCellPt = _visibleLeafCenterIn(tester, boxes.at(0));
        await mouse.moveTo(visibleCellPt);
        await tester.pump();
        expect(
          _recordPaint(tableBox).rrects
              .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
              .length,
          1,
        );
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.text,
        );
        await mouse.up();
        await tester.pump();
        expect(
          _recordPaint(tableBox).rrects
              .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
              .length,
          1,
        );
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.text,
        );

        // Widening viewport until content fits hides scrollbar and drops reserve.
        setHostState(() {
          hostWidth = 4000.0;
        });
        await tester.pump();
        expect(tableBox.debugMaxScrollOffset, 0.0);
        expect(
          tableBox.size.height,
          closeTo(tableBox.child!.size.height, 1e-6),
        );
        expect(
          tableBox.getMinIntrinsicHeight(4000.0),
          closeTo(tableBox.child!.size.height, 1e-6),
        );
        expect(
          _recordPaint(tableBox).rrects
              .where((_RecordedRRect r) => r.style == PaintingStyle.fill),
          isEmpty,
        );

        // Narrow again with horizontalScrollbar: false -> zero bar and zero
        // reserve, yet trackpad pan still scrolls horizontally.
        setHostState(() {
          hostWidth = 480.0;
          renderOpts = const MarkdownRenderOptions(horizontalScrollbar: false);
        });
        await tester.pump();
        expect(tableBox.debugMaxScrollOffset, greaterThan(100.0));
        expect(
          tableBox.size.height,
          closeTo(tableBox.child!.size.height, 1e-6),
        );
        expect(
          tableBox.getMinIntrinsicHeight(480.0),
          closeTo(tableBox.child!.size.height, 1e-6),
        );
        expect(
          _recordPaint(tableBox).rrects
              .where((_RecordedRRect r) => r.style == PaintingStyle.fill),
          isEmpty,
        );

        final TestPointer panNoBar = TestPointer(
          30,
          PointerDeviceKind.trackpad,
        );
        final Offset narrowCenter = tester.getCenter(boxes.at(0));
        await tester.sendEventToBinding(panNoBar.panZoomStart(narrowCenter));
        await tester.sendEventToBinding(
          panNoBar.panZoomUpdate(narrowCenter, pan: const Offset(-90.0, 0.0)),
        );
        await tester.sendEventToBinding(panNoBar.panZoomEnd());
        await tester.pump();
        expect(tableBox.debugScrollOffset, closeTo(90.0, 1.0));
      },
    );

    testWidgets(
      '5. MarkdownController.revealMatch scrolls horizontally to column 12 and back to column 1 from far end',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omitting showOnScreen on
        // RenderHorizontalOverflowBox; transforming into child instead of
        // box-local coordinates with inverted sign; or ignoring left-edge
        // clipping when scrolled to maxScrollOffset.
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        final String md =
            '${_fillerParagraphs(150)}'
            '${_wideTableMarkdown(col1Text: 'col1_needle', lastColText: 'col12_needle')}\n'
            '${_longCodeMarkdown(suffix: 'far_code_needle')}\n';

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 300.0),
            child: MarkdownView(
              md,
              controller: controller,
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final MarkdownTextMatch col1Match = controller
            .find('col1_needle')
            .single;
        final MarkdownTextMatch col12Match = controller
            .find('col12_needle')
            .single;
        final MarkdownTextMatch farCodeMatch = controller
            .find('far_code_needle')
            .single;

        // Reveal column 12 (far right end of table).
        final Future<MarkdownRevealResult> f12 = controller.revealMatch(
          col12Match,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await f12, MarkdownRevealResult.matchShown);

        final Finder tableBoxFinder = find
            .byType(MarkdownHorizontalOverflowBox)
            .first;
        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(tableBoxFinder);
        expect(tableBox.debugScrollOffset, greaterThan(0.0));

        final Rect col12Rect = _matchGlobalRect(tester, 'col12_needle');
        expect(col12Rect.left, greaterThanOrEqualTo(-1.0));
        expect(col12Rect.right, lessThanOrEqualTo(601.0));

        // Scroll box all the way to its far end, then reveal column 1 back in.
        final TestPointer panEnd = TestPointer(40, PointerDeviceKind.trackpad);
        final Offset tableCenter = tester.getCenter(tableBoxFinder);
        await tester.sendEventToBinding(panEnd.panZoomStart(tableCenter));
        await tester.sendEventToBinding(
          panEnd.panZoomUpdate(
            tableCenter,
            pan: Offset(-(tableBox.debugMaxScrollOffset + 100.0), 0.0),
          ),
        );
        await tester.sendEventToBinding(panEnd.panZoomEnd());
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(tableBox.debugMaxScrollOffset, 1e-3),
        );

        final Future<MarkdownRevealResult> f1 = controller.revealMatch(
          col1Match,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await f1, MarkdownRevealResult.matchShown);

        final Rect col1Rect = _matchGlobalRect(tester, 'col1_needle');
        expect(col1Rect.left, greaterThanOrEqualTo(-1.0));
        expect(col1Rect.right, lessThanOrEqualTo(601.0));

        // Reveal far_code_needle at column ~180 of the code block.
        final Future<MarkdownRevealResult> fCode = controller.revealMatch(
          farCodeMatch,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await fCode, MarkdownRevealResult.matchShown);

        final RenderHorizontalOverflowBox codeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox).last,
            );
        expect(codeBox.debugScrollOffset, greaterThan(0.0));
      },
    );

    testWidgets(
      '6. RTL mirroring across trackpad pan, Shift+wheel, thumb drag, track page-click, semantics scroll actions, keyboard arrows, and far-end to column 1 revealMatch',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omitting RTL sign inversion on
        // pan/wheel/thumb/track-step/keyboard arrows, omitting RTL branches in
        // describeSemanticsConfiguration, placing the resting thumb on the
        // left, or checking targetLocal.left instead of targetLocal.right in
        // RTL showOnScreen.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        final String md = _wideTableMarkdown(
          col1Text: 'rtl_col1_needle',
          lastColText: 'rtl_col12_needle',
        );

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 300.0),
            textDirection: TextDirection.rtl,
            child: MarkdownView(
              md,
              controller: controller,
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Finder boxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox tableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(boxFinder);
        final Rect boxRect = tester.getRect(boxFinder);

        // Column 0 starts flush right; resting scrollbar thumb is at right end.
        final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
        expect(tableRect.right, closeTo(600.0, 1.0));
        final RRect restingThumb = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .single
            .rrect;
        expect(restingThumb.right, closeTo(600.0 - 4.0, 1.0));

        // RTL semantics actions mirror LTR: at offset 0 (flush right), only
        // scrollRight is enabled and advances _scrollOffset; scrollLeft brings
        // _scrollOffset back to 0.
        final SemanticsNode rtlSem = tester.getSemantics(boxFinder);
        expect(
          rtlSem.getSemanticsData().hasAction(SemanticsAction.scrollRight),
          isTrue,
        );
        expect(
          rtlSem.getSemanticsData().hasAction(SemanticsAction.scrollLeft),
          isFalse,
        );
        rtlSem.owner!.performAction(rtlSem.id, SemanticsAction.scrollRight);
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(0.8 * tableBox.size.width, 1.0),
        );
        expect(
          tester
              .getSemantics(boxFinder)
              .getSemanticsData()
              .hasAction(SemanticsAction.scrollLeft),
          isTrue,
        );
        rtlSem.owner!.performAction(rtlSem.id, SemanticsAction.scrollLeft);
        await tester.pump();
        expect(tableBox.debugScrollOffset, closeTo(0.0, 1.0));

        // RTL keyboard arrows mirror LTR: ArrowLeft advances _scrollOffset to
        // reveal left-side columns and ArrowRight returns toward 0.
        for (int i = 0; i < 4 && !tableBox.debugHasKeyboardFocus; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(tableBox.debugHasKeyboardFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(tableBox.debugScrollOffset, closeTo(48.0, 1e-6));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(tableBox.debugScrollOffset, closeTo(0.0, 1e-6));
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();

        // Swipe right (positive panDelta.dx) advances _scrollOffset in RTL.
        final TestPointer panPtr = TestPointer(50, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(panPtr.panZoomStart(boxRect.center));
        await tester.sendEventToBinding(
          panPtr.panZoomUpdate(boxRect.center, pan: const Offset(100.0, 0.0)),
        );
        await tester.sendEventToBinding(panPtr.panZoomEnd());
        await tester.pump();
        expect(tableBox.debugScrollOffset, closeTo(100.0, 1.0));

        // Shift + wheel with negative dy advances _scrollOffset in RTL.
        final TestPointer wheelPtr = TestPointer(51, PointerDeviceKind.mouse);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        try {
          await tester.sendEventToBinding(wheelPtr.hover(boxRect.center));
          await tester.sendEventToBinding(
            wheelPtr.scroll(const Offset(0.0, -60.0)),
          );
          await tester.pump();
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        expect(tableBox.debugScrollOffset, closeTo(160.0, 1.0));

        // Thumb drag LEFT advances _scrollOffset in RTL.
        final RRect currentThumb = _recordPaint(tableBox).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .last
            .rrect;
        final Offset thumbCenter = Offset(
          boxRect.left + currentThumb.center.dx,
          boxRect.top + currentThumb.center.dy,
        );
        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        addTearDown(drag.removePointer);
        await drag.down(thumbCenter);
        await tester.pump();
        await drag.moveBy(const Offset(-30.0, 0.0));
        await tester.pump();
        await drag.up();
        await tester.pump();
        final double afterThumbLeft = tableBox.debugScrollOffset;
        expect(afterThumbLeft, greaterThan(160.0));

        // Track click LEFT of thumb steps forward by 0.8 * viewportW in RTL.
        final double expectedPage = 0.8 * tableBox.size.width;
        final Offset leftTrackPt = Offset(
          boxRect.left + 8.0,
          boxRect.bottom - 7.0,
        );
        final TestGesture click = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        addTearDown(click.removePointer);
        await click.down(leftTrackPt);
        await click.up();
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(
            (afterThumbLeft + expectedPage).clamp(
              0.0,
              tableBox.debugMaxScrollOffset,
            ),
            1.0,
          ),
        );

        // Reset to 0 then reveal column 12 (off-screen left in RTL).
        final TestPointer resetPtr = TestPointer(
          52,
          PointerDeviceKind.trackpad,
        );
        await tester.sendEventToBinding(resetPtr.panZoomStart(boxRect.center));
        await tester.sendEventToBinding(
          resetPtr.panZoomUpdate(
            boxRect.center,
            pan: Offset(-(tableBox.debugMaxScrollOffset + 100.0), 0.0),
          ),
        );
        await tester.sendEventToBinding(resetPtr.panZoomEnd());
        await tester.pump();
        expect(tableBox.debugScrollOffset, 0.0);

        final MarkdownTextMatch col12Match = controller
            .find('rtl_col12_needle')
            .single;
        final MarkdownTextMatch col1Match = controller
            .find('rtl_col1_needle')
            .single;

        final Future<MarkdownRevealResult> f12 = controller.revealMatch(
          col12Match,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await f12, MarkdownRevealResult.matchShown);
        final Rect col12Rect = _matchGlobalRect(tester, 'rtl_col12_needle');
        expect(col12Rect.left, greaterThanOrEqualTo(-1.0));
        expect(col12Rect.right, lessThanOrEqualTo(601.0));

        // Scroll to far left end (maxScrollOffset), then reveal column 1 back.
        final TestPointer farLeft = TestPointer(53, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(farLeft.panZoomStart(boxRect.center));
        await tester.sendEventToBinding(
          farLeft.panZoomUpdate(
            boxRect.center,
            pan: Offset(tableBox.debugMaxScrollOffset + 100.0, 0.0),
          ),
        );
        await tester.sendEventToBinding(farLeft.panZoomEnd());
        await tester.pump();
        expect(
          tableBox.debugScrollOffset,
          closeTo(tableBox.debugMaxScrollOffset, 1e-3),
        );

        final Future<MarkdownRevealResult> f1 = controller.revealMatch(
          col1Match,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await f1, MarkdownRevealResult.matchShown);
        final Rect col1Rect = _matchGlobalRect(tester, 'rtl_col1_needle');
        expect(col1Rect.left, greaterThanOrEqualTo(-1.0));
        expect(col1Rect.right, lessThanOrEqualTo(601.0));
        semHandle.dispose();
      },
    );

    testWidgets(
      '7. semantics scroll actions, post-frame focus bridge across resizes, painted focus ring, modified-arrow pass-through, and ArrowLeft/ArrowRight vs Home/End pass-through',
      (WidgetTester tester) async {
        // Mutations that must redden this test: mutating FocusNode
        // synchronously during performLayout or failing to toggle
        // canRequestFocus when resize stops overflow; omitting semantics
        // scroll actions; deleting the PaintingStyle.stroke focus ring paint
        // block; deleting the modifier guard on Shift/Ctrl/Meta/Alt+Arrow; or
        // consuming Home/End in _handleKeyEvent.
        final SemanticsHandle semHandle = tester.ensureSemantics();

        tester.view.physicalSize = const Size(2600.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final ScrollController sc = ScrollController();
        addTearDown(sc.dispose);
        final List<LogicalKeyboardKey> outerDocumentKeys =
            <LogicalKeyboardKey>[];

        double viewportWidth = 400.0;
        late StateSetter setHostState;
        final String md =
            '${_wideTableMarkdown(columns: 8, rows: 2)}\n'
            '${_fillerParagraphs(40)}';

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              platform: TargetPlatform.macOS,
              useMaterial3: true,
            ),
            home: Scaffold(
              body: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (FocusNode node, KeyEvent event) {
                  if (event is KeyDownEvent) {
                    if (event.logicalKey == LogicalKeyboardKey.home) {
                      outerDocumentKeys.add(LogicalKeyboardKey.home);
                      sc.jumpTo(0.0);
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.end) {
                      outerDocumentKeys.add(LogicalKeyboardKey.end);
                      sc.jumpTo(80.0);
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      outerDocumentKeys.add(LogicalKeyboardKey.arrowDown);
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                      outerDocumentKeys.add(LogicalKeyboardKey.arrowRight);
                    }
                  }
                  return KeyEventResult.ignored;
                },
                child: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) {
                    setHostState = setState;
                    return Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: viewportWidth,
                        height: 400.0,
                        child: MarkdownView(
                          md,
                          scrollController: sc,
                          selectable: false,
                          theme: const MarkdownThemeData.light(),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder boxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(boxFinder);
        expect(box.debugIsOverflowing, isTrue);
        expect(box.debugHasFocusNode, isTrue);
        expect(box.debugCanRequestFocus, isTrue);

        // Semantics scrollLeft and scrollRight update scrollPosition.
        final SemanticsNode semNode = tester.getSemantics(boxFinder);
        expect(
          semNode.getSemanticsData().hasAction(SemanticsAction.scrollLeft),
          isTrue,
        );
        expect(
          semNode.getSemanticsData().hasAction(SemanticsAction.scrollRight),
          isFalse,
        );
        semNode.owner!.performAction(semNode.id, SemanticsAction.scrollLeft);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(0.8 * box.size.width, 1.0));
        expect(
          tester
              .getSemantics(boxFinder)
              .getSemanticsData()
              .hasAction(SemanticsAction.scrollRight),
          isTrue,
        );
        semNode.owner!.performAction(semNode.id, SemanticsAction.scrollRight);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(0.0, 1.0));

        // Resize narrow (400) -> wide (2400) -> narrow (400): canRequestFocus
        // toggles post-frame with zero layout-phase exceptions.
        setHostState(() {
          viewportWidth = 2400.0;
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(box.debugIsOverflowing, isFalse);
        expect(box.debugCanRequestFocus, isFalse);

        final SemanticsConfiguration fittingSem = SemanticsConfiguration();
        box.describeSemanticsConfiguration(fittingSem);
        expect(fittingSem.isSemanticBoundary, isFalse);

        setHostState(() {
          viewportWidth = 400.0;
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(box.debugIsOverflowing, isTrue);
        expect(box.debugCanRequestFocus, isTrue);

        // Focus via Tab, verify stroke focus ring paints only while focused,
        // then test ArrowRight/ArrowLeft vs modified arrows and Home/End.
        final Color focusAccent = const MarkdownThemeData.light().accent;
        expect(
          _recordPaint(box).rrects.where(
            (_RecordedRRect r) =>
                r.style == PaintingStyle.stroke &&
                r.color.toARGB32() == focusAccent.toARGB32(),
          ),
          isEmpty,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(box.debugHasKeyboardFocus, isTrue);
        final List<_RecordedRRect> focusRings = _recordPaint(box).rrects
            .where(
              (_RecordedRRect r) =>
                  r.style == PaintingStyle.stroke &&
                  r.color.toARGB32() == focusAccent.toARGB32(),
            )
            .toList();
        expect(focusRings, hasLength(1));
        expect(focusRings.single.color, isSameColorAs(focusAccent));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(48.0, 1e-6));
        expect(box.debugIsKeyboardScrolling, isTrue);
        final double keyScrollAlpha = _recordPaint(box).rrects
            .where((_RecordedRRect r) => r.style == PaintingStyle.fill)
            .last
            .color
            .a;
        expect(keyScrollAlpha, closeTo(0.55, 0.02));

        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(box.debugIsKeyboardScrolling, isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(0.0, 1e-6));

        // Modified ArrowRight passes through without scrolling the box.
        for (final LogicalKeyboardKey mod in const <LogicalKeyboardKey>[
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.metaLeft,
          LogicalKeyboardKey.altLeft,
        ]) {
          outerDocumentKeys.clear();
          await tester.sendKeyDownEvent(mod);
          try {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
          } finally {
            await tester.sendKeyUpEvent(mod);
          }
          expect(box.debugScrollOffset, closeTo(0.0, 1e-6));
          expect(box.debugIsKeyboardScrolling, isFalse);
          expect(outerDocumentKeys, contains(LogicalKeyboardKey.arrowRight));
        }

        // End and Home pass through untouched to the outer document handler.
        await tester.sendKeyEvent(LogicalKeyboardKey.end);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(box.debugHasKeyboardFocus, isTrue);
        expect(outerDocumentKeys, contains(LogicalKeyboardKey.end));
        expect(sc.offset, greaterThan(0.0));

        await tester.sendKeyEvent(LogicalKeyboardKey.home);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(outerDocumentKeys, contains(LogicalKeyboardKey.home));
        expect(sc.offset, 0.0);

        // ArrowDown and PageDown/PageUp pass through untouched to outer focus
        // and the vertical Scrollable's ScrollAction.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(box.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(outerDocumentKeys, contains(LogicalKeyboardKey.arrowDown));

        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
        expect(box.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(sc.offset, greaterThan(0.0));

        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await tester.pumpAndSettle();
        expect(box.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(sc.offset, closeTo(0.0, 1.0));
        semHandle.dispose();
      },
    );

    testWidgets(
      '7b. nested overflowing boxes hand ArrowRight at the inner bound to the nearest enclosing box and keep focus at the outermost bound',
      (WidgetTester tester) async {
        // Mutations that must redden this test: inner box consumes ArrowRight
        // at its bound without walking ancestor RenderHorizontalOverflowBoxes
        // (outer box stays at 0.0); or inner box returns KeyEventResult.ignored
        // at the outermost bound (outer key spy sees ArrowRight or directional
        // focus traversal moves focus off the inner box).
        tester.view.physicalSize = const Size(600.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final List<LogicalKeyboardKey> outerDocumentKeys =
            <LogicalKeyboardKey>[];
        final FocusNode siblingFocusNode = FocusNode(debugLabel: 'after-view');
        addTearDown(siblingFocusNode.dispose);

        // 10 nested blockquotes trigger nestedContainerOverflowBox at 320 px
        // (level 4 gets 200 px < 30 + 192 = 222 px, expanding to 372 px with
        // maxScrollOffset 172 px), while the innermost 192 px holds an
        // overflowing link-free GFM table whose own box also overflows.
        final String prefix = List<String>.filled(10, '>').join(' ');
        final String md =
            '$prefix | ColumnAlphaAlphaAlpha | ColumnBetaBetaBeta | ColumnGammaGammaGamma | ColumnDeltaDeltaDelta |\n'
            '$prefix | --- | --- | --- | --- |\n'
            '$prefix | CellValueAlphaAlphaAlpha | CellValueBetaBetaBeta | CellValueGammaGammaGamma | CellValueDeltaDeltaDelta |\n';

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              platform: TargetPlatform.macOS,
              useMaterial3: true,
            ),
            home: Scaffold(
              body: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (FocusNode node, KeyEvent event) {
                  if (event is KeyDownEvent) {
                    outerDocumentKeys.add(event.logicalKey);
                  }
                  return KeyEventResult.ignored;
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: 320.0,
                      height: 450.0,
                      child: MarkdownView(
                        md,
                        selectable: false,
                        theme: const MarkdownThemeData.light(),
                      ),
                    ),
                    Focus(
                      focusNode: siblingFocusNode,
                      child: const SizedBox(width: 80.0, height: 32.0),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(2));
        final RenderHorizontalOverflowBox outerBox = overflowing[0];
        final RenderHorizontalOverflowBox innerBox = overflowing[1];
        expect(outerBox.debugMaxScrollOffset, greaterThan(48.0));
        expect(innerBox.debugMaxScrollOffset, greaterThan(48.0));

        bool outerIsAncestor = false;
        for (RenderObject? p = innerBox.parent; p != null; p = p.parent) {
          if (identical(p, outerBox)) {
            outerIsAncestor = true;
            break;
          }
        }
        expect(outerIsAncestor, isTrue);

        // Tab-focus the inner box.
        for (int i = 0; i < 3 && !innerBox.debugHasKeyboardFocus; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(innerBox.debugHasKeyboardFocus, isTrue);
        final FocusNode? innerPrimaryFocus = FocusManager.instance.primaryFocus;
        expect(innerPrimaryFocus, isNotNull);
        expect(outerBox.debugScrollOffset, closeTo(0.0, 1e-6));

        // Scroll inner box to its end bound; ArrowRight advances the outer box
        // by scrollbarKeyboardStep (48.0) while keeping focus on the inner box.
        innerBox.scrollBy(innerBox.debugMaxScrollOffset);
        await tester.pump();
        expect(
          innerBox.debugScrollOffset,
          closeTo(innerBox.debugMaxScrollOffset, 1e-6),
        );

        outerDocumentKeys.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(
          innerBox.debugScrollOffset,
          closeTo(innerBox.debugMaxScrollOffset, 1e-6),
        );
        expect(outerBox.debugScrollOffset, closeTo(48.0, 1e-6));
        expect(outerBox.debugIsKeyboardScrolling, isTrue);
        expect(innerBox.debugHasKeyboardFocus, isTrue);
        expect(FocusManager.instance.primaryFocus, same(innerPrimaryFocus));
        expect(
          outerDocumentKeys,
          isNot(contains(LogicalKeyboardKey.arrowRight)),
        );

        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(outerBox.debugIsKeyboardScrolling, isFalse);

        // Scroll the outer box to its end bound too; ArrowRight moves neither
        // box, is consumed before reaching the outer handler, and keeps primary
        // focus on the inner box.
        outerBox.scrollBy(outerBox.debugMaxScrollOffset);
        await tester.pump();
        expect(
          outerBox.debugScrollOffset,
          closeTo(outerBox.debugMaxScrollOffset, 1e-6),
        );

        outerDocumentKeys.clear();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(
          innerBox.debugScrollOffset,
          closeTo(innerBox.debugMaxScrollOffset, 1e-6),
        );
        expect(
          outerBox.debugScrollOffset,
          closeTo(outerBox.debugMaxScrollOffset, 1e-6),
        );
        expect(innerBox.debugHasKeyboardFocus, isTrue);
        expect(FocusManager.instance.primaryFocus, same(innerPrimaryFocus));
        expect(siblingFocusNode.hasPrimaryFocus, isFalse);
        expect(
          outerDocumentKeys,
          isNot(contains(LogicalKeyboardKey.arrowRight)),
        );
      },
    );

    testWidgets(
      '7c. RTL nested overflowing boxes hand ArrowRight at the inner bound to the enclosing box with the RTL-negated step',
      (WidgetTester tester) async {
        // Mutation that must redden this test: drop the RTL sign negation for
        // the ancestor's ancSignedDelta in _HorizontalOverflowElement
        // ._handleKeyEvent (outerBox stays at outerStart instead of stepping
        // down by 48.0).
        tester.view.physicalSize = const Size(600.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final List<LogicalKeyboardKey> outerDocumentKeys =
            <LogicalKeyboardKey>[];
        final FocusNode siblingFocusNode = FocusNode(
          debugLabel: 'rtl-after-view',
        );
        addTearDown(siblingFocusNode.dispose);

        final String prefix = List<String>.filled(10, '>').join(' ');
        final String md =
            '$prefix | ColumnAlphaAlphaAlpha | ColumnBetaBetaBeta | ColumnGammaGammaGamma | ColumnDeltaDeltaDelta |\n'
            '$prefix | --- | --- | --- | --- |\n'
            '$prefix | CellValueAlphaAlphaAlpha | CellValueBetaBetaBeta | CellValueGammaGammaGamma | CellValueDeltaDeltaDelta |\n';

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              platform: TargetPlatform.macOS,
              useMaterial3: true,
            ),
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (FocusNode node, KeyEvent event) {
                    if (event is KeyDownEvent) {
                      outerDocumentKeys.add(event.logicalKey);
                    }
                    return KeyEventResult.ignored;
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: 320.0,
                        height: 450.0,
                        child: MarkdownView(
                          md,
                          selectable: false,
                          theme: const MarkdownThemeData.light(),
                        ),
                      ),
                      Focus(
                        focusNode: siblingFocusNode,
                        child: const SizedBox(width: 80.0, height: 32.0),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(2));
        final RenderHorizontalOverflowBox outerBox = overflowing[0];
        final RenderHorizontalOverflowBox innerBox = overflowing[1];
        expect(outerBox.textDirection, TextDirection.rtl);
        expect(innerBox.textDirection, TextDirection.rtl);
        expect(outerBox.debugMaxScrollOffset, greaterThan(48.0));
        expect(innerBox.debugMaxScrollOffset, greaterThan(48.0));

        bool outerIsAncestor = false;
        for (RenderObject? p = innerBox.parent; p != null; p = p.parent) {
          if (identical(p, outerBox)) {
            outerIsAncestor = true;
            break;
          }
        }
        expect(outerIsAncestor, isTrue);

        for (int i = 0; i < 4 && !innerBox.debugHasKeyboardFocus; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(innerBox.debugHasKeyboardFocus, isTrue);
        final FocusNode? innerPrimaryFocus = FocusManager.instance.primaryFocus;
        expect(innerPrimaryFocus, isNotNull);

        // In RTL, scrollOffset == 0.0 is the rightmost bound, so innerBox is
        // already at its bound in the direction of ArrowRight (-48.0). Scroll
        // outerBox away from 0.0 so the ancestor walk has travel in that
        // RTL-negated direction.
        expect(innerBox.debugScrollOffset, closeTo(0.0, 1e-6));
        final double outerStart = outerBox.debugMaxScrollOffset;
        outerBox.scrollBy(outerStart);
        await tester.pump();
        expect(outerBox.debugScrollOffset, closeTo(outerStart, 1e-6));

        outerDocumentKeys.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(innerBox.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(outerBox.debugScrollOffset, closeTo(outerStart - 48.0, 1e-6));
        expect(outerBox.debugIsKeyboardScrolling, isTrue);
        expect(innerBox.debugHasKeyboardFocus, isTrue);
        expect(FocusManager.instance.primaryFocus, same(innerPrimaryFocus));
        expect(
          outerDocumentKeys,
          isNot(contains(LogicalKeyboardKey.arrowRight)),
        );

        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(outerBox.debugIsKeyboardScrolling, isFalse);

        // With outerBox at 0.0 too, ArrowRight moves neither box and keeps
        // primary focus on innerBox.
        outerBox.scrollBy(-outerBox.debugScrollOffset);
        await tester.pump();
        expect(outerBox.debugScrollOffset, closeTo(0.0, 1e-6));

        outerDocumentKeys.clear();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(innerBox.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(outerBox.debugScrollOffset, closeTo(0.0, 1e-6));
        expect(innerBox.debugHasKeyboardFocus, isTrue);
        expect(FocusManager.instance.primaryFocus, same(innerPrimaryFocus));
        expect(siblingFocusNode.hasPrimaryFocus, isFalse);
        expect(
          outerDocumentKeys,
          isNot(contains(LogicalKeyboardKey.arrowRight)),
        );
      },
    );

    testWidgets(
      '7d. resolveBlockArrowKey handles repeat and key-up events and honours canMoveVertically',
      (WidgetTester tester) async {
        // Mutations that must redden this test: drop KeyRepeatEvent from the
        // event-type check (fails the repeatRight assertion); or ignore
        // canMoveVertically (fails the arrowUp / arrowDown assertions).
        const KeyRepeatEvent repeatRight = KeyRepeatEvent(
          physicalKey: PhysicalKeyboardKey.arrowRight,
          logicalKey: LogicalKeyboardKey.arrowRight,
          timeStamp: Duration.zero,
        );
        const KeyUpEvent upRight = KeyUpEvent(
          physicalKey: PhysicalKeyboardKey.arrowRight,
          logicalKey: LogicalKeyboardKey.arrowRight,
          timeStamp: Duration.zero,
        );
        const KeyDownEvent downUp = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowUp,
          logicalKey: LogicalKeyboardKey.arrowUp,
          timeStamp: Duration.zero,
        );
        const KeyDownEvent downDown = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        );
        const KeyRepeatEvent repeatDown = KeyRepeatEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        );

        expect(
          resolveBlockArrowKey(
            repeatRight,
            canMoveHorizontally: true,
            canMoveVertically: false,
          ),
          AxisDirection.right,
        );
        expect(
          resolveBlockArrowKey(
            upRight,
            canMoveHorizontally: true,
            canMoveVertically: true,
          ),
          isNull,
        );
        expect(
          resolveBlockArrowKey(
            downUp,
            canMoveHorizontally: false,
            canMoveVertically: true,
          ),
          AxisDirection.up,
        );
        expect(
          resolveBlockArrowKey(
            downDown,
            canMoveHorizontally: false,
            canMoveVertically: true,
          ),
          AxisDirection.down,
        );
        expect(
          resolveBlockArrowKey(
            repeatDown,
            canMoveHorizontally: false,
            canMoveVertically: true,
          ),
          AxisDirection.down,
        );
        expect(
          resolveBlockArrowKey(
            downUp,
            canMoveHorizontally: true,
            canMoveVertically: false,
          ),
          isNull,
        );
        expect(
          resolveBlockArrowKey(
            downDown,
            canMoveHorizontally: true,
            canMoveVertically: false,
          ),
          isNull,
        );
        expect(
          resolveBlockArrowKey(
            repeatRight,
            canMoveHorizontally: false,
            canMoveVertically: true,
          ),
          isNull,
        );
      },
    );

    testWidgets(
      '8. touch selection handle, same-offset edge update, granular/directional extend crossing clip scroll endpoint into view across code block, rich cell, and streaming canvas, and hide off-band handles',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omitting
        // revealSelectionEndpointInHorizontalOverflow or dropping
        // GranularlyExtendSelectionEvent / DirectionallyExtendSelectionEvent /
        // same-offset (event is SelectionEdgeUpdateEvent && hasSelection) in
        // _MarkdownTextSelectable, _SafeRichTextSelectionContainerDelegate, or
        // _StreamingCanvasSelectable; or pushing LeaderLayers for endpoints
        // outside the horizontal clip band on MarkdownParagraphLeaf,
        // _SafeRenderParagraph, or RenderMarkdownStreamingCanvas.

        // A. Overflowing code block inside 400px MarkdownView.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 300.0),
            child: MarkdownView(
              _longCodeMarkdown(suffix: '_tail_word'),
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        final Finder codeBoxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox codeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(codeBoxFinder);
        final RenderMarkdownParagraph codePara = tester
            .renderObject<RenderMarkdownParagraph>(
              find.descendant(
                of: codeBoxFinder,
                matching: find.byType(MarkdownParagraphLeaf),
              ),
            );
        final Selectable codeSelectable = codePara.debugSelectable!;
        final LayerLink startLink = LayerLink();
        final LayerLink endLink = LayerLink();
        codeSelectable.pushHandleLayers(startLink, endLink);

        final Rect codeBoxRect = tester.getRect(codeBoxFinder);
        final double codeMidY = codeBoxRect.top + 20.0;
        codeSelectable.dispatchSelectionEvent(
          SelectWordSelectionEvent(globalPosition: Offset(340.0, codeMidY)),
        );
        await tester.pump();
        final String beforeExtend =
            codeSelectable.getSelectedContent()?.plainText ?? '';

        // Drag end handle past right clip edge and past the selected word
        // boundary (x = 560 > 400).
        codeSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: Offset(560.0, codeMidY),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();

        expect(codeBox.debugScrollOffset, greaterThan(0.0));
        final SelectionPoint endPt = codeSelectable.value.endSelectionPoint!;
        final Offset endInBox = MatrixUtils.transformPoint(
          codePara.getTransformTo(codeBox),
          endPt.localPosition,
        );
        expect(endInBox.dx, greaterThanOrEqualTo(12.0 - 1.0));
        expect(endInBox.dx, lessThanOrEqualTo(codeBox.size.width - 12.0 + 1.0));
        final String afterExtend =
            codeSelectable.getSelectedContent()?.plainText ?? '';
        expect(afterExtend.length, greaterThan(beforeExtend.length));
        expect(codePara.debugHasEndHandleLayer, isTrue);

        // Manually pan code box far past selection: off-band LeaderLayer hides.
        final TestPointer panAway = TestPointer(60, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(
          panAway.panZoomStart(codeBoxRect.center),
        );
        await tester.sendEventToBinding(
          panAway.panZoomUpdate(
            codeBoxRect.center,
            pan: Offset(-(codeBox.debugMaxScrollOffset + 100.0), 0.0),
          ),
        );
        await tester.sendEventToBinding(panAway.panZoomEnd());
        await tester.pump();
        expect(codePara.debugHasStartHandleLayer, isFalse);

        // Pan back toward start: LeaderLayer restores.
        final TestPointer panBack = TestPointer(61, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(
          panBack.panZoomStart(codeBoxRect.center),
        );
        await tester.sendEventToBinding(
          panBack.panZoomUpdate(
            codeBoxRect.center,
            pan: Offset(codeBox.debugMaxScrollOffset + 100.0, 0.0),
          ),
        );
        await tester.sendEventToBinding(panBack.panZoomEnd());
        await tester.pump();
        expect(codePara.debugHasStartHandleLayer, isTrue);
        expect(codeBox.debugScrollOffset, 0.0);

        // Same-offset SelectionEdgeUpdateEvent reveals an already-selected
        // off-band endpoint even though selectionChanged is false.
        final SelectedContentRange rangeBeforeSameEdge = codeSelectable
            .getSelection()!;
        final SelectionPoint endPoint = codeSelectable.value.endSelectionPoint!;
        codeSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: codePara.localToGlobal(
              Offset(
                endPoint.localPosition.dx,
                endPoint.localPosition.dy - endPoint.lineHeight * 0.5,
              ),
            ),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(codeSelectable.getSelection(), rangeBeforeSameEdge);
        expect(codeBox.debugScrollOffset, greaterThan(0.0));

        // GranularlyExtendSelectionEvent advances the horizontal offset when
        // extending word-by-word past the right clip edge.
        final double scrollBeforeGranular = codeBox.debugScrollOffset;
        for (int i = 0; i < 3; i++) {
          codeSelectable.dispatchSelectionEvent(
            const GranularlyExtendSelectionEvent(
              forward: true,
              isEnd: true,
              granularity: TextGranularity.word,
            ),
          );
        }
        await tester.pump();
        expect(codeBox.debugScrollOffset, greaterThan(scrollBeforeGranular));

        // DirectionallyExtendSelectionEvent reveals the moved endpoint at the
        // end of the long code line.
        final double scrollBeforeDir = codeBox.debugScrollOffset;
        codeSelectable.dispatchSelectionEvent(
          const DirectionallyExtendSelectionEvent(
            dx: 0.0,
            isEnd: true,
            direction: SelectionExtendDirection.forward,
          ),
        );
        await tester.pump();
        expect(codeBox.debugScrollOffset, greaterThan(scrollBeforeDir));

        // B. Rich-link table cell inside 400px MarkdownView.
        // Under automatic column layout (16px Ahem = 16px/char + 24px
        // horizontal cell padding per column):
        //   Col 0 'Alpha' (5 chars) -> min 104 px
        //   Col 1 'Beta' (4 chars) -> min 88 px (Col 2 starts at 192 px < 400)
        //   Col 2 header 'RichColumnHeaderLong' (20 chars) -> min 344 px, so
        //         the 19-char body cell stays single-line within 320 px inner
        //         width and straddles the x = 400 px clip edge (192..536 px)
        //   Col 3 'DeltaDelta' (10 chars) -> min 184 px
        //   Col 4 'EpsilonEpsilon' (14 chars) -> min 248 px
        //   Total Σmin = 968 px > 400 px (overflows by 568 px > 50 px).
        const String richTableMd =
            '| ColA | ColB | RichColumnHeaderLong | ColD | ColE |\n'
            '| --- | --- | --- | --- | --- |\n'
            '| Alpha | Beta | Start [link_here](https://example.com) end | DeltaDelta | EpsilonEpsilon |\n';
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 300.0),
            child: MarkdownView(
              richTableMd,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String _, String? _) {},
              ),
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        final Finder richBoxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox richTableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(richBoxFinder);
        expect(richTableBox.debugMaxScrollOffset, greaterThan(50.0));

        // A live-link cell without WidgetSpans builds FastMarkdownText with
        // useLeafRenderBox: false, which mounts _SafeSelectableTextContainer's
        // SelectionContainer (_SafeRichTextSelectionContainerDelegate) inside
        // the table's RenderHorizontalOverflowBox.
        final Finder richContainerFinder = find.descendant(
          of: richBoxFinder,
          matching: find.byType(SelectionContainer),
        );
        expect(richContainerFinder, findsOneWidget);
        final SelectionContainer richContainer = tester
            .widget<SelectionContainer>(richContainerFinder);
        final SelectionContainerDelegate richDelegate = richContainer.delegate!;
        final Rect richCellRect = tester.getRect(richContainerFinder);
        expect(richCellRect.left, lessThan(richTableBox.size.width));
        expect(richCellRect.right, greaterThan(richTableBox.size.width));
        richDelegate.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: Offset(
              richCellRect.left + 8.0,
              richCellRect.center.dy,
            ),
          ),
        );
        await tester.pump();
        final String beforeRichExtend =
            richDelegate.getSelectedContent()?.plainText ?? '';
        richDelegate.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: Offset(
              richCellRect.right - 2.0,
              richCellRect.center.dy,
            ),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(richTableBox.debugScrollOffset, greaterThan(0.0));
        final SelectionPoint richEndPt = richDelegate.value.endSelectionPoint!;
        final RenderBox richRenderBox = tester.renderObject<RenderBox>(
          richContainerFinder,
        );
        final Offset richEndInBox = MatrixUtils.transformPoint(
          richRenderBox.getTransformTo(richTableBox),
          richEndPt.localPosition,
        );
        expect(richEndInBox.dx, greaterThanOrEqualTo(-1.0));
        expect(
          richEndInBox.dx,
          lessThanOrEqualTo(richTableBox.size.width + 1.0),
        );
        final String afterRichExtend =
            richDelegate.getSelectedContent()?.plainText ?? '';
        expect(afterRichExtend.length, greaterThan(beforeRichExtend.length));

        // Push handle LayerLinks onto _SafeRenderParagraph: in-band end handle
        // attaches a LeaderLayer, panning back to 0 moves it off-band and
        // suppresses its LeaderLayer, and revealing restores it.
        final LayerLink richStart = LayerLink();
        final LayerLink richEnd = LayerLink();
        richDelegate.pushHandleLayers(richStart, richEnd);
        await tester.pump();
        expect(richEnd.leader, isNotNull);

        final Rect richBoxRect = tester.getRect(richBoxFinder);
        Future<void> panRichToStart(int pointerId) async {
          final TestPointer p = TestPointer(
            pointerId,
            PointerDeviceKind.trackpad,
          );
          await tester.sendEventToBinding(p.panZoomStart(richBoxRect.center));
          await tester.sendEventToBinding(
            p.panZoomUpdate(
              richBoxRect.center,
              pan: Offset(richTableBox.debugMaxScrollOffset + 100.0, 0.0),
            ),
          );
          await tester.sendEventToBinding(p.panZoomEnd());
          await tester.pump();
          expect(richTableBox.debugScrollOffset, 0.0);
        }

        await panRichToStart(63);
        expect(richEnd.leader, isNull);

        // Same-offset SelectionEdgeUpdateEvent on rich cell reveals the
        // off-band endpoint and restores its LeaderLayer even with no change
        // in SelectionGeometry.
        final SelectionGeometry richGeomBefore = richDelegate.value;
        richDelegate.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: Offset(
              richCellRect.right - 2.0,
              richCellRect.center.dy,
            ),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(richDelegate.value, richGeomBefore);
        expect(richTableBox.debugScrollOffset, greaterThan(0.0));
        expect(richEnd.leader, isNotNull);

        // GranularlyExtendSelectionEvent on rich cell scrolls off-band end
        // into view.
        await panRichToStart(64);
        richDelegate.dispatchSelectionEvent(const ClearSelectionEvent());
        richDelegate.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: Offset(
              richCellRect.left + 8.0,
              richCellRect.center.dy,
            ),
          ),
        );
        await tester.pump();
        expect(richDelegate.getSelectedContent()?.plainText, 'Start');
        expect(richTableBox.debugScrollOffset, 0.0);
        richDelegate.dispatchSelectionEvent(
          const GranularlyExtendSelectionEvent(
            forward: true,
            isEnd: true,
            granularity: TextGranularity.line,
          ),
        );
        await tester.pump();
        expect(richTableBox.debugScrollOffset, greaterThan(0.0));

        // DirectionallyExtendSelectionEvent on rich cell scrolls off-band end
        // into view.
        await panRichToStart(65);
        richDelegate.dispatchSelectionEvent(const ClearSelectionEvent());
        richDelegate.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: Offset(
              richCellRect.left + 8.0,
              richCellRect.center.dy,
            ),
          ),
        );
        await tester.pump();
        expect(richDelegate.getSelectedContent()?.plainText, 'Start');
        expect(richTableBox.debugScrollOffset, 0.0);
        richDelegate.dispatchSelectionEvent(
          DirectionallyExtendSelectionEvent(
            dx: richCellRect.right - 2.0,
            isEnd: true,
            direction: SelectionExtendDirection.forward,
          ),
        );
        await tester.pump();
        expect(richTableBox.debugScrollOffset, greaterThan(0.0));

        // C. Overflowing streaming-canvas table inside 400px MarkdownView.streaming.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append(
          '# Stream\n\n${_wideTableMarkdown(columns: 10, rows: 2)}',
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 300.0),
            child: MarkdownView.streaming(
              controller: stream,
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(canvasBox.debugHorizontalScrollRegions, hasLength(1));
        final region = canvasBox.debugHorizontalScrollRegions.single;
        final Selectable canvasSelectable = canvasBox.debugSelectable!;
        final LayerLink cStart = LayerLink();
        final LayerLink cEnd = LayerLink();
        canvasSelectable.pushHandleLayers(cStart, cEnd);

        final double tableRowY = region.blockRect.top + 16.0;
        final Offset canvasOrigin = canvasBox.localToGlobal(Offset.zero);
        canvasSelectable.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: canvasOrigin + Offset(340.0, tableRowY),
          ),
        );
        await tester.pump();
        final String beforeCanvasSel =
            canvasSelectable.getSelectedContent()?.plainText ?? '';

        canvasSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: canvasOrigin + Offset(560.0, tableRowY),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();

        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          greaterThan(0.0),
        );
        expect(
          canvasSelectable.value.endSelectionPoint!.localPosition.dx,
          lessThanOrEqualTo(401.0),
        );
        final String afterCanvasSel =
            canvasSelectable.getSelectedContent()?.plainText ?? '';
        expect(afterCanvasSel.length, greaterThan(beforeCanvasSel.length));
        expect(canvasBox.debugHasEndHandleLayer, isTrue);

        // Pan streaming table far away so selection moves off-band -> handle
        // LeaderLayer suppressed until panned back.
        final Offset regionGlobalCenter =
            canvasOrigin + region.blockRect.center;
        final TestPointer cPanAway = TestPointer(
          62,
          PointerDeviceKind.trackpad,
        );
        await tester.sendEventToBinding(
          cPanAway.panZoomStart(regionGlobalCenter),
        );
        await tester.sendEventToBinding(
          cPanAway.panZoomUpdate(
            regionGlobalCenter,
            pan: Offset(-(region.maxScrollOffset + 100.0), 0.0),
          ),
        );
        await tester.sendEventToBinding(cPanAway.panZoomEnd());
        await tester.pump();
        expect(canvasBox.debugHasStartHandleLayer, isFalse);

        // Pan streaming table back to 0 so the existing end selection point is
        // off-band right, then verify same-offset SelectionEdgeUpdateEvent,
        // GranularlyExtendSelectionEvent, and DirectionallyExtendSelectionEvent
        // each scroll the streaming table horizontally.
        Future<void> panCanvasToStart(int pointerId) async {
          final TestPointer p = TestPointer(
            pointerId,
            PointerDeviceKind.trackpad,
          );
          await tester.sendEventToBinding(p.panZoomStart(regionGlobalCenter));
          await tester.sendEventToBinding(
            p.panZoomUpdate(
              regionGlobalCenter,
              pan: Offset(region.maxScrollOffset + 100.0, 0.0),
            ),
          );
          await tester.sendEventToBinding(p.panZoomEnd());
          await tester.pump();
          expect(canvasBox.debugHorizontalScrollOffsetOf(region.blockId), 0.0);
        }

        await panCanvasToStart(66);
        final SelectedContentRange cRangeBefore = canvasSelectable
            .getSelection()!;
        final SelectionPoint cEndPt = canvasSelectable.value.endSelectionPoint!;
        canvasSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition:
                canvasOrigin +
                Offset(
                  cEndPt.localPosition.dx,
                  cEndPt.localPosition.dy - cEndPt.lineHeight * 0.5,
                ),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(canvasSelectable.getSelection(), cRangeBefore);
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          greaterThan(0.0),
        );

        await panCanvasToStart(67);
        canvasSelectable.dispatchSelectionEvent(const ClearSelectionEvent());
        canvasSelectable.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: canvasOrigin + Offset(260.0, tableRowY),
          ),
        );
        canvasSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: canvasOrigin + Offset(260.0, tableRowY),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(canvasBox.debugHorizontalScrollOffsetOf(region.blockId), 0.0);
        for (int i = 0; i < 15; i++) {
          canvasSelectable.dispatchSelectionEvent(
            const GranularlyExtendSelectionEvent(
              forward: true,
              isEnd: true,
              granularity: TextGranularity.character,
            ),
          );
        }
        await tester.pump();
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          greaterThan(0.0),
        );

        await panCanvasToStart(68);
        canvasSelectable.dispatchSelectionEvent(const ClearSelectionEvent());
        canvasSelectable.dispatchSelectionEvent(
          SelectWordSelectionEvent(
            globalPosition: canvasOrigin + Offset(260.0, tableRowY),
          ),
        );
        canvasSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: canvasOrigin + Offset(260.0, tableRowY),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(canvasBox.debugHorizontalScrollOffsetOf(region.blockId), 0.0);
        canvasSelectable.dispatchSelectionEvent(
          DirectionallyExtendSelectionEvent(
            dx: canvasOrigin.dx + 455.0,
            isEnd: true,
            direction: SelectionExtendDirection.forward,
          ),
        );
        await tester.pump();
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          greaterThan(0.0),
        );
      },
    );

    testWidgets(
      '9. streaming canvas table and code block regions, scrollbar cursor and hover reset, wheel/Shift+wheel, touch drag, track page-click, band-only _viewportPic reuse, painted scroll movement, and recognizer disposal on eviction',
      (WidgetTester tester) async {
        // Mutations that must redden this test: dropping the
        // (_dirtyPictureSlots == null || _dirtyPictureSlots!.isEmpty) guard on
        // the _viewportPic early return (painted table does not move); calling
        // _invalidateViewportPicture() on horizontal scroll (re-records all 40
        // paragraphs); disabling _CanvasCodeBlockLayout region registration,
        // paint-time shiftDx/scrollbar draw, or 2.0px extraBottom reserve;
        // deleting PointerScrollEvent wheel/Shift+wheel, touch addPointer,
        // open-track page-step, or mouse PointerMoveEvent/PointerUpEvent hover
        // updates on RenderMarkdownStreamingCanvas; leaking
        // _CanvasBlockScrollState recognizers on reset; or drawing table
        // vertical borders through the bottom scrollbarRect band.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        final ScrollController sc = ScrollController();
        addTearDown(sc.dispose);
        final GlobalKey boundaryKey = GlobalKey();

        final String streamMd =
            '${_fillerParagraphs(20, prefix: 'Leading prose')}'
            '${_wideTableMarkdown(columns: 12, rows: 3)}\n'
            '${_fillerParagraphs(20, prefix: 'Trailing prose')}';
        stream.append(streamMd);

        // Verify vertical table borders stop at scrollbarRect.top, code block
        // registers its region with 2.0px extraBottom and paint-time shiftDx,
        // and scrollbar hover clears on mouse PointerMoveEvent/PointerUpEvent.
        final GlobalKey directBoundaryKey = GlobalKey();
        final StreamingMarkdownController borderStream =
            StreamingMarkdownController();
        addTearDown(borderStream.dispose);
        borderStream.append(
          '# BorderCheck\n\n'
          '${_wideTableMarkdown(columns: 12, rows: 2)}\n'
          '${_longCodeMarkdown()}',
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: RepaintBoundary(
              key: directBoundaryKey,
              child: MarkdownView.streaming(
                controller: borderStream,
                theme: const MarkdownThemeData.light(),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas borderCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(borderCanvas.debugHorizontalScrollRegions, hasLength(2));
        final borderRegion = borderCanvas.debugHorizontalScrollRegions[0];
        final borderCodeRegion = borderCanvas.debugHorizontalScrollRegions[1];
        expect(borderCodeRegion.maxScrollOffset, greaterThan(200.0));
        expect(borderCodeRegion.scrollbarRect.height, closeTo(14.0, 1e-6));
        final double codeHeightWithBar = borderCodeRegion.blockRect.height;

        final borderRec = _recordPaint(borderCanvas);
        final Iterable<_RecordedLine> verticalBorders = borderRec.lines.where(
          (_RecordedLine l) =>
              (l.p1.dx - l.p2.dx).abs() < 1e-6 &&
              l.p1.dy >= borderRegion.blockRect.top - 1.0 &&
              l.p1.dy < borderRegion.scrollbarRect.top,
        );
        expect(verticalBorders, isNotEmpty);
        for (final _RecordedLine line in verticalBorders) {
          expect(
            line.p2.dy,
            lessThanOrEqualTo(borderRegion.scrollbarRect.top + 0.5),
          );
        }
        // Code block paints its resting scrollbar thumb inside scrollbarRect.
        final List<_RecordedRRect> codeBarFills = borderRec.rrects
            .where(
              (_RecordedRRect r) =>
                  r.style == PaintingStyle.fill &&
                  borderCodeRegion.scrollbarRect.contains(r.rrect.center),
            )
            .toList();
        expect(codeBarFills, hasLength(1));

        // Streaming canvas code block scrolls horizontally and repaints code
        // pixels inside its body band.
        final Uint8List codePixelsBefore = await _capturePixels(
          tester,
          directBoundaryKey,
        );
        final Offset directOrigin = borderCanvas.localToGlobal(Offset.zero);
        final Offset codeCenterScreen =
            directOrigin +
            Offset(
              borderCodeRegion.blockRect.left + 80.0,
              borderCodeRegion.scrollbarRect.top - 10.0,
            );
        final TestPointer codePan = TestPointer(69, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(codePan.panZoomStart(codeCenterScreen));
        await tester.sendEventToBinding(
          codePan.panZoomUpdate(
            codeCenterScreen,
            pan: const Offset(-160.0, 0.0),
          ),
        );
        await tester.sendEventToBinding(codePan.panZoomEnd());
        await tester.pump();
        expect(
          borderCanvas.debugHorizontalScrollOffsetOf(borderCodeRegion.blockId),
          closeTo(160.0, 1.0),
        );
        final Uint8List codePixelsAfter = await _capturePixels(
          tester,
          directBoundaryKey,
        );
        expect(
          _pixelBandDiffers(
            a: codePixelsBefore,
            b: codePixelsAfter,
            width: 600,
            startRow: (borderCodeRegion.scrollbarRect.top - 18.0).round(),
            endRow: (borderCodeRegion.scrollbarRect.top - 2.0).round(),
          ),
          isTrue,
        );

        // Hover scrollbar on direct-painted canvas -> press thumb or open track
        // -> drag onto selectable table cell -> release without a subsequent
        // PointerHoverEvent: cursor returns to SystemMouseCursors.text and the
        // scrollbar track pill disappears.
        final Offset directTableCellPt =
            directOrigin +
            Offset(
              borderRegion.blockRect.left + 40.0,
              borderRegion.blockRect.top + 16.0,
            );
        final Offset directTrackRightPt =
            directOrigin +
            Offset(
              borderRegion.scrollbarRect.right - 12.0,
              borderRegion.scrollbarRect.center.dy,
            );
        final TestGesture directMouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        await directMouse.addPointer(location: const Offset(5.0, 5.0));
        await tester.pump();
        try {
          await directMouse.moveTo(directTrackRightPt);
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.basic,
          );
          expect(
            _recordPaint(borderCanvas).rrects
                .where(
                  (_RecordedRRect r) =>
                      r.style == PaintingStyle.fill &&
                      borderRegion.scrollbarRect.contains(r.rrect.center),
                )
                .length,
            2,
          );
          await directMouse.down(directTrackRightPt);
          await tester.pump();
          await directMouse.moveTo(directTableCellPt);
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.text,
          );
          expect(
            _recordPaint(borderCanvas).rrects
                .where(
                  (_RecordedRRect r) =>
                      r.style == PaintingStyle.fill &&
                      borderRegion.scrollbarRect.contains(r.rrect.center),
                )
                .length,
            1,
          );
          await directMouse.up();
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.text,
          );

          // Thumb drag onto selectable cell and release also clears track pill
          // and restores SystemMouseCursors.text without subsequent hover.
          final HorizontalScrollbarMetrics directBarMetrics =
              HorizontalScrollbarMetrics.compute(
                bandRect: borderRegion.scrollbarRect,
                viewportWidth: borderRegion.blockRect.width,
                maxScrollOffset: borderRegion.maxScrollOffset,
                scrollOffset: borderCanvas.debugHorizontalScrollOffsetOf(
                  borderRegion.blockId,
                ),
                textDirection: TextDirection.ltr,
                chromeMetrics: const MarkdownChromeMetrics(),
              );
          final Offset directThumbCenter =
              directOrigin + directBarMetrics.thumbRect.center;
          await directMouse.moveTo(directThumbCenter);
          await tester.pump();
          await directMouse.down(directThumbCenter);
          await tester.pump();
          await directMouse.moveTo(directTableCellPt);
          await tester.pump();
          await directMouse.up();
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            SystemMouseCursors.text,
          );
          expect(
            _recordPaint(borderCanvas).rrects
                .where(
                  (_RecordedRRect r) =>
                      r.style == PaintingStyle.fill &&
                      borderRegion.scrollbarRect.contains(r.rrect.center),
                )
                .length,
            1,
          );
        } finally {
          await directMouse.removePointer();
        }

        // Disabling horizontalScrollbar drops the 2.0px extraBottom reserve on
        // the overflowing streaming code block.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView.streaming(
              controller: borderStream,
              renderOptions: const MarkdownRenderOptions(
                horizontalScrollbar: false,
              ),
              theme: const MarkdownThemeData.light(),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas noBarCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(noBarCanvas.debugHorizontalScrollRegions, hasLength(2));
        expect(
          codeHeightWithBar -
              noBarCanvas.debugHorizontalScrollRegions[1].blockRect.height,
          closeTo(2.0, 1e-6),
        );

        // Now mount the 40-paragraph + overflowing table stream with
        // _viewportPic caching active.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: RepaintBoundary(
              key: boundaryKey,
              child: MarkdownView.streaming(
                controller: stream,
                scrollController: sc,
                theme: const MarkdownThemeData.light(),
              ),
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
        expect(canvasBox.debugHorizontalScrollRegions, hasLength(1));
        final region = canvasBox.debugHorizontalScrollRegions.single;
        expect(region.maxScrollOffset, greaterThan(200.0));
        expect(region.scrollbarRect.height, closeTo(14.0, 1e-6));

        // Scroll vertically so the table sits in the middle of the 400px
        // viewport while 20 trailing paragraphs remain below clipBottom.
        final double scrollY = (region.blockRect.top - 120.0).clamp(
          0.0,
          sc.position.maxScrollExtent,
        );
        sc.jumpTo(scrollY);
        await tester.pump();
        await tester.pump();

        expect(canvasBox.debugHasViewportPicture, isTrue);
        expect(canvasBox.debugViewportPictureFullRecordCount, greaterThan(0));

        // Hover cells -> SystemMouseCursors.text; hover scrollbarRect -> basic.
        final Offset canvasOrigin = canvasBox.localToGlobal(Offset.zero);
        final Offset cellScreenPt =
            canvasOrigin +
            Offset(region.blockRect.left + 40.0, region.blockRect.top + 16.0);
        final Offset barScreenPt = canvasOrigin + region.scrollbarRect.center;
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(10.0, 10.0));
        await tester.pump();

        await mouse.moveTo(cellScreenPt);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.text,
        );

        await mouse.moveTo(barScreenPt);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );

        // Move mouse back to a neutral position so hover state is steady, then
        // capture rendered viewport pixels before horizontal scroll.
        await mouse.moveTo(const Offset(10.0, 10.0));
        await tester.pump();

        final int fullRecordsBefore =
            canvasBox.debugViewportPictureFullRecordCount;
        final int bandReusesBefore =
            canvasBox.debugViewportPictureBandReuseCount;
        final Uint8List pixelsBefore = await _capturePixels(
          tester,
          boundaryKey,
        );

        // Trackpad pan horizontally on the streaming table.
        final TestPointer panPtr = TestPointer(70, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(panPtr.panZoomStart(cellScreenPt));
        await tester.sendEventToBinding(
          panPtr.panZoomUpdate(cellScreenPt, pan: const Offset(-160.0, 0.0)),
        );
        await tester.sendEventToBinding(panPtr.panZoomEnd());
        await tester.pump();

        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          closeTo(160.0, 1.0),
        );
        expect(
          canvasBox.debugViewportPictureFullRecordCount,
          fullRecordsBefore,
        );
        expect(
          canvasBox.debugViewportPictureBandReuseCount,
          greaterThan(bandReusesBefore),
        );
        expect(canvasBox.debugLastPaintedBlockCount, 1);
        expect(canvasBox.debugDirtyPictureSlotCount, 0);

        // Painted table pixels changed while clean prose above remained identical.
        final Uint8List pixelsAfter = await _capturePixels(tester, boundaryKey);
        final int tableTopRow = (region.blockRect.top - scrollY).round() + 4;
        final int tableBotRow =
            (region.scrollbarRect.top - scrollY).round() - 4;
        expect(
          _pixelBandDiffers(
            a: pixelsBefore,
            b: pixelsAfter,
            width: 600,
            startRow: tableTopRow,
            endRow: tableBotRow,
          ),
          isTrue,
        );
        expect(
          _pixelBandDiffers(
            a: pixelsBefore,
            b: pixelsAfter,
            width: 600,
            startRow: 10,
            endRow: 80,
          ),
          isFalse,
        );

        // Thumb drag inside scrollbarRect also uses band-only reuse.
        final int bandReusesBeforeDrag =
            canvasBox.debugViewportPictureBandReuseCount;
        final double offsetBeforeDrag = canvasBox.debugHorizontalScrollOffsetOf(
          region.blockId,
        );
        final HorizontalScrollbarMetrics barMetrics =
            HorizontalScrollbarMetrics.compute(
              bandRect: region.scrollbarRect,
              viewportWidth: region.blockRect.width,
              maxScrollOffset: region.maxScrollOffset,
              scrollOffset: offsetBeforeDrag,
              textDirection: TextDirection.ltr,
              chromeMetrics: const MarkdownChromeMetrics(),
            );
        final Offset thumbStart = canvasOrigin + barMetrics.thumbRect.center;
        await mouse.down(thumbStart);
        await tester.pump();
        await mouse.moveBy(const Offset(40.0, 0.0));
        await tester.pump();
        await mouse.up();
        await tester.pump();

        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          greaterThan(offsetBeforeDrag),
        );
        expect(
          canvasBox.debugViewportPictureFullRecordCount,
          fullRecordsBefore,
        );
        expect(
          canvasBox.debugViewportPictureBandReuseCount,
          greaterThan(bandReusesBeforeDrag),
        );
        expect(canvasBox.debugHorizontalScrollRecognizerCount, 2);

        // Horizontal wheel and Shift+wheel scroll the streaming table without
        // moving the outer vertical ScrollController.
        final double beforeWheel = canvasBox.debugHorizontalScrollOffsetOf(
          region.blockId,
        );
        final double scBeforeWheel = sc.offset;
        final TestPointer canvasWheel = TestPointer(
          71,
          PointerDeviceKind.mouse,
        );
        await tester.sendEventToBinding(canvasWheel.hover(cellScreenPt));
        await tester.sendEventToBinding(
          canvasWheel.scroll(const Offset(90.0, 15.0)),
        );
        await tester.pump();
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          closeTo(beforeWheel + 90.0, 1.0),
        );
        expect(sc.offset, closeTo(scBeforeWheel, 1e-6));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        try {
          await tester.sendEventToBinding(
            canvasWheel.scroll(const Offset(0.0, 75.0)),
          );
          await tester.pump();
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          closeTo(beforeWheel + 165.0, 1.0),
        );
        expect(sc.offset, closeTo(scBeforeWheel, 1e-6));

        // Touch drag on streaming table scrolls horizontally via addPointer.
        final double beforeTouch = canvasBox.debugHorizontalScrollOffsetOf(
          region.blockId,
        );
        final TestGesture canvasTouch = await tester.startGesture(
          cellScreenPt,
          kind: PointerDeviceKind.touch,
        );
        await canvasTouch.moveBy(const Offset(-70.0, 0.0));
        await tester.pump();
        await canvasTouch.up();
        await tester.pump();
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          closeTo(beforeTouch + 70.0, 1.0),
        );
        expect(sc.offset, closeTo(scBeforeWheel, 1e-6));

        // Open-track page-clicks step right and left by 0.8 * viewportWidth.
        final double beforeTrackClick = canvasBox.debugHorizontalScrollOffsetOf(
          region.blockId,
        );
        final double expectedCanvasPage = 0.8 * region.blockRect.width;
        final Offset canvasTrackRight = Offset(
          canvasOrigin.dx + region.scrollbarRect.right - 10.0,
          canvasOrigin.dy + region.scrollbarRect.center.dy,
        );
        await mouse.moveTo(canvasTrackRight);
        await mouse.down(canvasTrackRight);
        await mouse.up();
        await tester.pump();
        final double afterCanvasTrackRight = canvasBox
            .debugHorizontalScrollOffsetOf(region.blockId);
        expect(
          afterCanvasTrackRight,
          closeTo(
            (beforeTrackClick + expectedCanvasPage).clamp(
              0.0,
              region.maxScrollOffset,
            ),
            1.0,
          ),
        );

        final Offset canvasTrackLeft = Offset(
          canvasOrigin.dx + region.scrollbarRect.left + 8.0,
          canvasOrigin.dy + region.scrollbarRect.center.dy,
        );
        await mouse.moveTo(canvasTrackLeft);
        await mouse.down(canvasTrackLeft);
        await mouse.moveTo(cellScreenPt);
        await tester.pump();
        await mouse.up();
        await tester.pump();
        expect(
          canvasBox.debugHorizontalScrollOffsetOf(region.blockId),
          closeTo(
            (afterCanvasTrackRight - expectedCanvasPage).clamp(
              0.0,
              region.maxScrollOffset,
            ),
            1.0,
          ),
        );
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.text,
        );

        // Resetting the stream evicts the table and disposes its recognizers.
        stream.reset();
        stream.append('Fresh single paragraph.\n');
        await tester.pump();
        expect(canvasBox.debugHorizontalScrollRegions, isEmpty);
        expect(canvasBox.debugHorizontalScrollRecognizerCount, 0);
        expect(canvasBox.debugHorizontalScrollStateCount, 0);
      },
    );

    test('10. additive API value semantics: MarkdownRenderOptions.horizontalScrollbar, MarkdownThemeData scrollbar resolvers, MarkdownChromeMetrics scrollbar fields, and toCss table overflow', () {
      // Mutations that must redden this test: defaulting horizontalScrollbar
      // to false, omitting scrollbar fields from copyWith/lerp/==/hashCode,
      // or omitting table horizontal overflow CSS rules from toCss().
      const MarkdownRenderOptions defaults = MarkdownRenderOptions();
      expect(defaults.horizontalScrollbar, isTrue);
      final MarkdownRenderOptions hidden = defaults.copyWith(
        horizontalScrollbar: false,
      );
      expect(hidden.horizontalScrollbar, isFalse);
      expect(hidden, isNot(defaults));
      expect(hidden.hashCode, isNot(defaults.hashCode));
      expect(hidden.toString(), contains('horizontalScrollbar: false'));

      const MarkdownChromeMetrics defaultChrome = MarkdownChromeMetrics();
      expect(defaultChrome.scrollbarThickness, 6.0);
      expect(defaultChrome.scrollbarRadius, 3.0);
      expect(defaultChrome.scrollbarMinThumbLength, 24.0);
      expect(defaultChrome.scrollbarMainAxisMargin, 4.0);
      expect(defaultChrome.scrollbarCrossAxisMargin, 4.0);
      expect(defaultChrome.scrollbarTopSpacing, 4.0);
      expect(defaultChrome.scrollbarThumbIdleAlpha, 0.35);
      expect(defaultChrome.scrollbarThumbHoverAlpha, 0.55);
      expect(defaultChrome.scrollbarThumbDragAlpha, 0.75);
      expect(defaultChrome.scrollbarTrackHoverAlpha, 0.20);
      expect(defaultChrome.scrollbarKeyboardStep, 48.0);

      final MarkdownChromeMetrics customChrome = defaultChrome.copyWith(
        scrollbarThickness: 8.0,
        scrollbarKeyboardStep: 64.0,
      );
      expect(customChrome, isNot(defaultChrome));
      final MarkdownChromeMetrics lerpedChrome = MarkdownChromeMetrics.lerp(
        defaultChrome,
        customChrome,
        0.5,
      );
      expect(lerpedChrome.scrollbarThickness, closeTo(7.0, 1e-6));
      expect(lerpedChrome.scrollbarKeyboardStep, closeTo(56.0, 1e-6));

      const MarkdownThemeData light = MarkdownThemeData.light();
      expect(light.scrollbarThumbColor, isNull);
      expect(light.scrollbarTrackColor, isNull);
      expect(light.resolveScrollbarThumbColor().a, closeTo(0.35, 0.01));
      expect(
        light.resolveScrollbarThumbColor(active: true).a,
        closeTo(0.55, 0.01),
      );
      expect(
        light.resolveScrollbarThumbColor(dragging: true).a,
        closeTo(0.75, 0.01),
      );
      expect(light.resolveScrollbarTrackColor().a, 0.0);
      expect(
        light.resolveScrollbarTrackColor(visible: true).a,
        closeTo(0.20, 0.01),
      );

      final MarkdownThemeData tinted = light.copyWith(
        scrollbarThumbColor: const Color(0xFF112233),
        scrollbarTrackColor: const Color(0xFF445566),
      );
      expect(tinted, isNot(light));
      expect(
        MarkdownThemeData.lerp(light, tinted, 0.5).scrollbarThumbColor,
        isNotNull,
      );

      final String css = light.toCss();
      final RegExp tablePattern = RegExp(r'(?:^|\n)table \{([^}]*)\}');
      final RegExpMatch? tableRuleMatch = tablePattern.firstMatch(css);
      expect(tableRuleMatch, isNotNull);
      final String tableRule = tableRuleMatch!.group(1)!;
      expect(tableRule, contains('display: block;'));
      expect(tableRule, contains('width: max-content;'));
      expect(tableRule, contains('max-width: 100%;'));
      expect(tableRule, contains('overflow-x: auto;'));
    });

    testWidgets(
      '11. unbounded overflow box passes inner viewport minWidth under bounded parents, 0 under unbounded parents, and keeps fitting code glyphs at codeBodyPadding',
      (WidgetTester tester) async {
        // Mutations that must redden this test: passing minWidth 0.0 under a
        // bounded parent (probe child sees minWidth 0.0 instead of 420 - hPad);
        // passing parent.maxWidth without subtracting horizontal padding (the
        // padded fitting box overflows by hPad); or returning minWidth from
        // computeMinIntrinsicWidth instead of natural + hPad (intrinsic width
        // equals the viewport width instead of content width).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        final double codeBodyPad = lightTheme.chromeMetrics.codeBodyPadding;

        // A. Short fenced code block in MarkdownView at 420 px.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 300.0),
            child: DefaultTextStyle.merge(
              style: const TextStyle(letterSpacing: 0.0, wordSpacing: 0.0),
              child: const MarkdownView(
                '```dart\nfinal int x = 1;\n```\n',
                theme: lightTheme,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final Finder codeBoxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox codeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(codeBoxFinder);
        final RenderMarkdownParagraph codePara = tester
            .renderObject<RenderMarkdownParagraph>(
              find.descendant(
                of: codeBoxFinder,
                matching: find.byType(MarkdownParagraphLeaf),
              ),
            );
        expect(codeBox.debugMaxScrollOffset, 0.0);
        expect(codeBox.debugIsOverflowing, isFalse);
        expect(codeBox.debugHasFocusNode, isFalse);

        final Rect firstGlyphLocal = codePara.textRangeRect(0, 1)!;
        final Rect firstGlyphInBox = MatrixUtils.transformRect(
          codePara.getTransformTo(codeBox),
          firstGlyphLocal,
        );
        expect(firstGlyphInBox.left, closeTo(codeBodyPad, 0.01));

        final double codeHPad = codeBodyPad * 2.0;
        final double codeNaturalW = codePara.getMaxIntrinsicWidth(
          double.infinity,
        );
        expect(codeNaturalW + codeHPad, lessThan(codeBox.size.width));
        expect(
          codeBox.getMinIntrinsicWidth(double.infinity),
          closeTo(codeNaturalW + codeHPad, 0.01),
        );
        expect(
          codeBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(codeNaturalW + codeHPad, 0.01),
        );

        // B. Direct probe child inside MarkdownHorizontalOverflowBox at 420 px
        // with horizontal padding hPad = 32.0.
        const Key probeKey = ValueKey<String>('bounded-probe');
        const EdgeInsets hPadding = EdgeInsets.symmetric(horizontal: 16.0);
        const double hPad = 32.0;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: const MarkdownHorizontalOverflowBox(
              padding: hPadding,
              theme: lightTheme,
              showScrollbar: true,
              child: _IntrinsicProbeBox(
                key: probeKey,
                minIntrinsicW: 80.0,
                maxIntrinsicW: 140.0,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final RenderHorizontalOverflowBox probeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final _RenderIntrinsicProbeBox probe = tester
            .renderObject<_RenderIntrinsicProbeBox>(find.byKey(probeKey));
        expect(probe.lastConstraints!.minWidth, closeTo(420.0 - hPad, 1e-6));
        expect(probe.lastConstraints!.maxWidth, double.infinity);
        expect(probeBox.debugMaxScrollOffset, 0.0);
        expect(probeBox.debugIsOverflowing, isFalse);
        expect(probeBox.debugHasFocusNode, isFalse);
        expect(
          probeBox.getMinIntrinsicWidth(double.infinity),
          closeTo(140.0 + hPad, 1e-6),
        );
        expect(
          probeBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(140.0 + hPad, 1e-6),
        );

        // C. Under an unbounded Row and under IntrinsicWidth.
        const Key rowProbeKey = ValueKey<String>('row-probe');
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: const Align(
              alignment: Alignment.topLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  MarkdownHorizontalOverflowBox(
                    padding: hPadding,
                    theme: lightTheme,
                    showScrollbar: true,
                    child: _IntrinsicProbeBox(
                      key: rowProbeKey,
                      minIntrinsicW: 80.0,
                      maxIntrinsicW: 140.0,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        final _RenderIntrinsicProbeBox rowProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(find.byKey(rowProbeKey));
        expect(rowProbe.lastConstraints!.minWidth, 0.0);
        expect(rowProbe.lastConstraints!.maxWidth, double.infinity);

        const Key intrinsicRowProbeKey = ValueKey<String>(
          'intrinsic-row-probe',
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: const Align(
              alignment: Alignment.topLeft,
              child: IntrinsicWidth(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    MarkdownHorizontalOverflowBox(
                      padding: hPadding,
                      theme: lightTheme,
                      showScrollbar: true,
                      child: _IntrinsicProbeBox(
                        key: intrinsicRowProbeKey,
                        minIntrinsicW: 80.0,
                        maxIntrinsicW: 140.0,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderHorizontalOverflowBox intrinsicRowBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final _RenderIntrinsicProbeBox intrinsicRowProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(intrinsicRowProbeKey),
            );
        expect(intrinsicRowProbe.lastConstraints!.minWidth, 0.0);
        expect(intrinsicRowProbe.lastConstraints!.maxWidth, double.infinity);
        expect(intrinsicRowBox.size.width, closeTo(140.0 + hPad, 1e-6));

        const Key directIntrinsicProbeKey = ValueKey<String>(
          'direct-intrinsic-probe',
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: const Align(
              alignment: Alignment.topLeft,
              child: IntrinsicWidth(
                child: MarkdownHorizontalOverflowBox(
                  padding: hPadding,
                  theme: lightTheme,
                  showScrollbar: true,
                  child: _IntrinsicProbeBox(
                    key: directIntrinsicProbeKey,
                    minIntrinsicW: 80.0,
                    maxIntrinsicW: 140.0,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderHorizontalOverflowBox directIntrinsicBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        expect(directIntrinsicBox.size.width, closeTo(140.0 + hPad, 1e-6));
        expect(directIntrinsicBox.debugMaxScrollOffset, 0.0);

        // D. Public MarkdownHorizontalOverflowBox returned by codeBlockBuilder.
        const Key builderProbeKey = ValueKey<String>('builder-probe');
        const EdgeInsets builderPadding = EdgeInsets.symmetric(
          horizontal: 10.0,
        );
        const double builderHPad = 20.0;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: MarkdownView(
              '```\nshort\n```\n',
              theme: lightTheme,
              delegates: MarkdownBuilderDelegates(
                codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
                  return const MarkdownHorizontalOverflowBox(
                    padding: builderPadding,
                    theme: lightTheme,
                    showScrollbar: true,
                    child: _IntrinsicProbeBox(
                      key: builderProbeKey,
                      minIntrinsicW: 60.0,
                      maxIntrinsicW: 110.0,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final RenderHorizontalOverflowBox builderBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final _RenderIntrinsicProbeBox builderProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(builderProbeKey),
            );
        expect(
          builderProbe.lastConstraints!.minWidth,
          closeTo(420.0 - builderHPad, 1e-6),
        );
        expect(builderProbe.lastConstraints!.maxWidth, double.infinity);
        expect(builderBox.debugMaxScrollOffset, 0.0);
        expect(builderBox.debugHasFocusNode, isFalse);
        expect(
          builderBox.getMinIntrinsicWidth(double.infinity),
          closeTo(110.0 + builderHPad, 1e-6),
        );
        expect(
          builderBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(110.0 + builderHPad, 1e-6),
        );
      },
    );

    testWidgets(
      '12. overflow box intrinsic widths and layout constraints across unbounded, shrinkToFit, and threshold policies',
      (WidgetTester tester) async {
        // Mutation that must redden this test: forwarding
        // child.getMinIntrinsicWidth(innerH) + hPad from
        // RenderHorizontalOverflowBox.computeMinIntrinsicWidth (unbounded and
        // shrinkToFit return 120 + hPad instead of 300 + hPad, and the multi-
        // word code block returns its longest word instead of its full line).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        final MarkdownChromeMetrics cm = lightTheme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;

        // A. Unbounded code box: min and max intrinsic width both equal the
        // unwrapped line width + hPad even when min < max on the child leaf.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: const MarkdownView(
              '```dart\nalpha beta gamma delta epsilon zeta\n```\n',
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();

        final Finder codeBoxFinder = find.byType(MarkdownHorizontalOverflowBox);
        final RenderHorizontalOverflowBox codeBox = tester
            .renderObject<RenderHorizontalOverflowBox>(codeBoxFinder);
        final RenderMarkdownParagraph codePara = tester
            .renderObject<RenderMarkdownParagraph>(
              find.descendant(
                of: codeBoxFinder,
                matching: find.byType(MarkdownParagraphLeaf),
              ),
            );
        final double codeHPad = cm.codeBodyPadding * 2.0;
        final double childMin = codePara.getMinIntrinsicWidth(double.infinity);
        final double childMax = codePara.getMaxIntrinsicWidth(double.infinity);
        expect(childMin, lessThan(childMax));
        expect(
          codeBox.getMinIntrinsicWidth(double.infinity),
          closeTo(childMax + codeHPad, 0.01),
        );
        expect(
          codeBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(childMax + codeHPad, 0.01),
        );

        // B. shrinkToFit box around a probe with min=120, max=300 across
        // fitting (400), wrapping (200), and overflowing (100) widths.
        double hostWidth = 400.0;
        late StateSetter setHostState;
        const Key shrinkProbeKey = ValueKey<String>('shrink-probe');

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: hostWidth),
                      child: shrinkToFitOverflowBox(
                        theme: lightTheme,
                        showScrollbar: true,
                        child: const _IntrinsicProbeBox(
                          key: shrinkProbeKey,
                          minIntrinsicW: 120.0,
                          maxIntrinsicW: 300.0,
                          fixedHeight: 40.0,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderHorizontalOverflowBox shrinkBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final _RenderIntrinsicProbeBox shrinkProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(find.byKey(shrinkProbeKey));

        expect(
          shrinkBox.getMinIntrinsicWidth(double.infinity),
          closeTo(300.0, 1e-6),
        );
        expect(
          shrinkBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(300.0, 1e-6),
        );
        expect(shrinkProbe.minIntrinsicWidthCalls, 0);
        expect(shrinkProbe.lastConstraints!.minWidth, 0.0);
        expect(shrinkProbe.lastConstraints!.maxWidth, closeTo(400.0, 1e-6));
        expect(shrinkProbe.size.width, closeTo(300.0, 1e-6));
        expect(shrinkBox.size.width, closeTo(300.0, 1e-6));
        expect(shrinkBox.debugMaxScrollOffset, 0.0);
        expect(shrinkBox.debugIsOverflowing, isFalse);
        expect(shrinkBox.getMinIntrinsicHeight(400.0), closeTo(40.0, 1e-6));
        expect(shrinkBox.getMaxIntrinsicHeight(400.0), closeTo(40.0, 1e-6));

        // Narrow to 200 px (between min=120 and max=300): queries min, passes
        // loose 0..200, wraps without overflowing or reserving scrollbar band.
        setHostState(() {
          hostWidth = 200.0;
        });
        await tester.pump();
        expect(shrinkProbe.minIntrinsicWidthCalls, greaterThan(0));
        expect(shrinkProbe.lastConstraints!.minWidth, 0.0);
        expect(shrinkProbe.lastConstraints!.maxWidth, closeTo(200.0, 1e-6));
        expect(shrinkProbe.size.width, closeTo(200.0, 1e-6));
        expect(shrinkBox.size.width, closeTo(200.0, 1e-6));
        expect(shrinkBox.debugMaxScrollOffset, 0.0);
        expect(shrinkBox.debugIsOverflowing, isFalse);
        expect(shrinkBox.size.height, closeTo(40.0, 1e-6));
        expect(shrinkBox.getMinIntrinsicHeight(200.0), closeTo(40.0, 1e-6));
        expect(
          shrinkProbe.lastMinIntrinsicHeightQueryWidth,
          closeTo(200.0, 1e-6),
        );

        // Narrow to 100 px (below min=120): passes loose 0..120 and overflows
        // by 20 px, reserving the scrollbar band in layout, dry layout, and
        // intrinsic heights.
        setHostState(() {
          hostWidth = 100.0;
        });
        await tester.pump();
        expect(shrinkProbe.lastConstraints!.minWidth, 0.0);
        expect(shrinkProbe.lastConstraints!.maxWidth, closeTo(120.0, 1e-6));
        expect(shrinkProbe.size.width, closeTo(120.0, 1e-6));
        expect(shrinkBox.size.width, closeTo(100.0, 1e-6));
        expect(shrinkBox.debugMaxScrollOffset, closeTo(20.0, 1e-6));
        expect(shrinkBox.debugIsOverflowing, isTrue);
        expect(shrinkBox.size.height, closeTo(40.0 + bandExtent, 1e-6));
        expect(
          shrinkBox.getMinIntrinsicHeight(100.0),
          closeTo(40.0 + bandExtent, 1e-6),
        );
        expect(
          shrinkProbe.lastMinIntrinsicHeightQueryWidth,
          closeTo(120.0, 1e-6),
        );
        expect(
          shrinkBox.getMaxIntrinsicHeight(100.0),
          closeTo(40.0 + bandExtent, 1e-6),
        );
        expect(
          shrinkBox.getDryLayout(const BoxConstraints(maxWidth: 100.0)).height,
          closeTo(40.0 + bandExtent, 1e-6),
        );

        // Padded shrinkToFit box adds horizontal padding to both intrinsics.
        const Key paddedShrinkKey = ValueKey<String>('padded-shrink-probe');
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: Align(
              alignment: Alignment.topLeft,
              child: shrinkToFitOverflowBox(
                padding: const EdgeInsets.symmetric(horizontal: 10.0),
                theme: lightTheme,
                showScrollbar: true,
                child: const _IntrinsicProbeBox(
                  key: paddedShrinkKey,
                  minIntrinsicW: 120.0,
                  maxIntrinsicW: 300.0,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderHorizontalOverflowBox paddedShrinkBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final _RenderIntrinsicProbeBox paddedShrinkProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(paddedShrinkKey),
            );
        expect(
          paddedShrinkBox.getMinIntrinsicWidth(double.infinity),
          closeTo(320.0, 1e-6),
        );
        expect(
          paddedShrinkBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(320.0, 1e-6),
        );
        expect(paddedShrinkProbe.minIntrinsicWidthCalls, 0);

        // B2. Real MarkdownTable inside tableOverflowBox (shrinkToFit): both
        // min and max intrinsic widths equal Σmax + hPad rather than Σmin.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: const MarkdownView(
              '| Alpha | Beta |\n'
              '| --- | --- |\n'
              '| First multi word cell | Second multi word cell |\n',
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderHorizontalOverflowBox realTableBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTable realTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final double tableMinW = realTable.getMinIntrinsicWidth(
          double.infinity,
        );
        final double tableMaxW = realTable.getMaxIntrinsicWidth(
          double.infinity,
        );
        expect(tableMinW, lessThan(tableMaxW));
        expect(
          realTableBox.getMinIntrinsicWidth(double.infinity),
          closeTo(tableMaxW, 0.01),
        );
        expect(
          realTableBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(tableMaxW, 0.01),
        );

        // C. threshold (nestedContainerOverflowBox) reports expandedChildWidth
        // + hPad for both min and max intrinsic width.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(300.0, 200.0),
            child: nestedContainerOverflowBox(
              triggerWidth: 220.0,
              expandedChildWidth: 360.0,
              theme: lightTheme,
              showScrollbar: true,
              child: const _IntrinsicProbeBox(
                minIntrinsicW: 120.0,
                maxIntrinsicW: 300.0,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderHorizontalOverflowBox thresholdBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        expect(
          thresholdBox.getMinIntrinsicWidth(double.infinity),
          closeTo(360.0, 1e-6),
        );
        expect(
          thresholdBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(360.0, 1e-6),
        );
      },
    );

    testWidgets(
      '13. sub-epsilon child width excess within precisionErrorTolerance does not overflow, reserve scrollbar clearance, or attach a focus node',
      (WidgetTester tester) async {
        // Mutation that must redden this test: using raw totalW > constrainedW
        // without precisionErrorTolerance in horizontalOverflowExtent (the
        // 400.0 + 1e-10 child overflows, reserves the scrollbar band, and
        // attaches a FocusNode).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        final MarkdownChromeMetrics cm = lightTheme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;
        const double viewportW = 400.0;
        const double childH = 40.0;

        expect(horizontalOverflowExtent(viewportW + 1e-10, viewportW), 0.0);
        expect(
          horizontalOverflowExtent(viewportW + 1e-3, viewportW),
          closeTo(1e-3, 1e-9),
        );

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(viewportW, 200.0),
            child: const Align(
              alignment: Alignment.topLeft,
              child: MarkdownHorizontalOverflowBox(
                theme: lightTheme,
                showScrollbar: true,
                child: _IntrinsicProbeBox(
                  minIntrinsicW: viewportW + 1e-10,
                  maxIntrinsicW: viewportW + 1e-10,
                  fixedHeight: childH,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final RenderHorizontalOverflowBox epsilonBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        expect(epsilonBox.debugMaxScrollOffset, 0.0);
        expect(epsilonBox.debugIsOverflowing, isFalse);
        expect(epsilonBox.debugHasFocusNode, isFalse);
        expect(epsilonBox.size.height, closeTo(childH, 1e-6));
        expect(
          epsilonBox
              .getDryLayout(const BoxConstraints(maxWidth: viewportW))
              .height,
          closeTo(childH, 1e-6),
        );
        expect(
          epsilonBox.getMinIntrinsicHeight(viewportW),
          closeTo(childH, 1e-6),
        );
        expect(
          epsilonBox.getMaxIntrinsicHeight(viewportW),
          closeTo(childH, 1e-6),
        );

        // Exceeding precisionErrorTolerance (400.0 + 1e-3) overflows, reserves
        // the scrollbar band, and attaches a FocusNode post-frame.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(viewportW, 200.0),
            child: const Align(
              alignment: Alignment.topLeft,
              child: MarkdownHorizontalOverflowBox(
                theme: lightTheme,
                showScrollbar: true,
                child: _IntrinsicProbeBox(
                  minIntrinsicW: viewportW + 1e-3,
                  maxIntrinsicW: viewportW + 1e-3,
                  fixedHeight: childH,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final RenderHorizontalOverflowBox overflowBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        expect(overflowBox.debugIsOverflowing, isTrue);
        expect(overflowBox.debugMaxScrollOffset, closeTo(1e-3, 1e-6));
        expect(overflowBox.debugHasFocusNode, isTrue);
        expect(overflowBox.size.height, closeTo(childH + bandExtent, 1e-6));
        expect(
          overflowBox
              .getDryLayout(const BoxConstraints(maxWidth: viewportW))
              .height,
          closeTo(childH + bandExtent, 1e-6),
        );
        expect(
          overflowBox.getMinIntrinsicHeight(viewportW),
          closeTo(childH + bandExtent, 1e-6),
        );
        expect(
          overflowBox.getMaxIntrinsicHeight(viewportW),
          closeTo(childH + bandExtent, 1e-6),
        );
      },
    );

    testWidgets(
      '14. revealSelectionEdgeInHorizontalOverflow reveals start and end edges identically across fast-leaf and rich-text selectables and ignores non-edge events',
      (WidgetTester tester) async {
        // Mutation that must redden this test: reverting either selectable to
        // pick endSelectionPoint when isEnd is false (start-edge updates and
        // extensions fail to scroll back toward 0.0).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        const Key leafBoxKey = ValueKey<String>('reveal-leaf-box');
        const Key richBoxKey = ValueKey<String>('reveal-rich-box');
        final String lineText = <String>[
          for (int i = 1; i <= 30; i++) 'tok${i.toString().padLeft(2, '0')}',
        ].join(' ');
        final TextStyle codeStyle = lightTheme.codeTextStyle();
        final TextSpan codeSpan = TextSpan(text: lineText, style: codeStyle);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 300.0),
            child: SelectionArea(
              child: Builder(
                builder: (BuildContext context) {
                  final SelectionRegistrar? registrar =
                      SelectionContainer.maybeOf(context);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      MarkdownHorizontalOverflowBox(
                        key: leafBoxKey,
                        padding: const EdgeInsets.all(12.0),
                        theme: lightTheme,
                        showScrollbar: true,
                        child: FastMarkdownText(
                          span: codeSpan,
                          plainText: lineText,
                          effectiveStyle: codeStyle,
                          resolvedTextAlign: TextAlign.start,
                          resolvedTextDirection: TextDirection.ltr,
                          resolvedTextScaler: TextScaler.noScaling,
                          resolvedLocale: null,
                          selectionRegistrar: registrar,
                          useLeafRenderBox: true,
                        ),
                      ),
                      MarkdownHorizontalOverflowBox(
                        key: richBoxKey,
                        padding: const EdgeInsets.all(12.0),
                        theme: lightTheme,
                        showScrollbar: true,
                        child: FastMarkdownText(
                          span: codeSpan,
                          plainText: lineText,
                          effectiveStyle: codeStyle,
                          resolvedTextAlign: TextAlign.start,
                          resolvedTextDirection: TextDirection.ltr,
                          resolvedTextScaler: TextScaler.noScaling,
                          resolvedLocale: null,
                          selectionRegistrar: registrar,
                          useLeafRenderBox: false,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder leafBoxFinder = find.byKey(leafBoxKey);
        final Finder richBoxFinder = find.byKey(richBoxKey);
        final RenderHorizontalOverflowBox leafBox = tester
            .renderObject<RenderHorizontalOverflowBox>(leafBoxFinder);
        final RenderHorizontalOverflowBox richBox = tester
            .renderObject<RenderHorizontalOverflowBox>(richBoxFinder);
        expect(leafBox.debugMaxScrollOffset, greaterThan(400.0));
        expect(
          leafBox.debugMaxScrollOffset,
          closeTo(richBox.debugMaxScrollOffset, 0.5),
        );

        final RenderMarkdownParagraph leafPara = tester
            .renderObject<RenderMarkdownParagraph>(
              find.descendant(
                of: leafBoxFinder,
                matching: find.byType(MarkdownParagraphLeaf),
              ),
            );
        final Selectable leafSelectable = leafPara.debugSelectable!;

        final Finder richContainerFinder = find.descendant(
          of: richBoxFinder,
          matching: find.byType(SelectionContainer),
        );
        expect(richContainerFinder, findsOneWidget);
        final SelectionContainerDelegate richDelegate = tester
            .widget<SelectionContainer>(richContainerFinder)
            .delegate!;
        final RenderBox richPara = tester.renderObject<RenderBox>(
          richContainerFinder,
        );

        double pointDxInBox(
          RenderBox host,
          RenderHorizontalOverflowBox box,
          SelectionPoint point,
        ) {
          return MatrixUtils.transformPoint(
            host.getTransformTo(box),
            point.localPosition,
          ).dx;
        }

        Future<void> resetAndSelectMidWord() async {
          leafBox.scrollBy(-leafBox.debugScrollOffset);
          richBox.scrollBy(-richBox.debugScrollOffset);
          leafSelectable.dispatchSelectionEvent(const ClearSelectionEvent());
          richDelegate.dispatchSelectionEvent(const ClearSelectionEvent());
          await tester.pump();
          expect(leafBox.debugScrollOffset, 0.0);
          expect(richBox.debugScrollOffset, 0.0);

          leafSelectable.dispatchSelectionEvent(
            SelectWordSelectionEvent(
              globalPosition: leafPara.localToGlobal(
                Offset(120.0, leafPara.size.height * 0.5),
              ),
            ),
          );
          richDelegate.dispatchSelectionEvent(
            SelectWordSelectionEvent(
              globalPosition: richPara.localToGlobal(
                Offset(120.0, richPara.size.height * 0.5),
              ),
            ),
          );
          await tester.pump();
          expect(leafBox.debugScrollOffset, 0.0);
          expect(richBox.debugScrollOffset, 0.0);
          expect(
            leafSelectable.getSelectedContent()?.plainText,
            isNot(isEmpty),
          );
          expect(
            richDelegate.getSelectedContent()?.plainText,
            leafSelectable.getSelectedContent()?.plainText,
          );
        }

        void expectRevealedMatch({required bool isEnd}) {
          expect(
            leafBox.debugScrollOffset,
            closeTo(richBox.debugScrollOffset, 0.5),
          );
          final SelectionPoint leafPt = isEnd
              ? leafSelectable.value.endSelectionPoint!
              : leafSelectable.value.startSelectionPoint!;
          final SelectionPoint richPt = isEnd
              ? richDelegate.value.endSelectionPoint!
              : richDelegate.value.startSelectionPoint!;
          final double leafDx = pointDxInBox(leafPara, leafBox, leafPt);
          final double richDx = pointDxInBox(richPara, richBox, richPt);
          expect(leafDx, greaterThanOrEqualTo(leafBox.visibleLeft - 1.0));
          expect(leafDx, lessThanOrEqualTo(leafBox.visibleRight + 1.0));
          expect(richDx, greaterThanOrEqualTo(richBox.visibleLeft - 1.0));
          expect(richDx, lessThanOrEqualTo(richBox.visibleRight + 1.0));
          expect(leafDx, closeTo(richDx, 0.5));
        }

        // 1. SelectionEdgeUpdateEvent: end edge scrolls right, then start edge
        // scrolls back to 0.0 identically on both paths.
        await resetAndSelectMidWord();
        leafSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: leafPara.localToGlobal(
              Offset(leafPara.size.width - 2.0, leafPara.size.height * 0.5),
            ),
            granularity: TextGranularity.character,
          ),
        );
        richDelegate.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: richPara.localToGlobal(
              Offset(richPara.size.width - 2.0, richPara.size.height * 0.5),
            ),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(leafBox.debugScrollOffset, greaterThan(200.0));
        expectRevealedMatch(isEnd: true);

        leafSelectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(
            globalPosition: leafPara.localToGlobal(
              Offset(2.0, leafPara.size.height * 0.5),
            ),
            granularity: TextGranularity.character,
          ),
        );
        richDelegate.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(
            globalPosition: richPara.localToGlobal(
              Offset(2.0, richPara.size.height * 0.5),
            ),
            granularity: TextGranularity.character,
          ),
        );
        await tester.pump();
        expect(leafBox.debugScrollOffset, closeTo(0.0, 0.5));
        expect(richBox.debugScrollOffset, closeTo(0.0, 0.5));
        expectRevealedMatch(isEnd: false);

        // 2. GranularlyExtendSelectionEvent: isEnd true scrolls to far end,
        // then isEnd false scrolls back to 0.0 identically on both paths.
        await resetAndSelectMidWord();
        const GranularlyExtendSelectionEvent granularEnd =
            GranularlyExtendSelectionEvent(
              forward: true,
              isEnd: true,
              granularity: TextGranularity.line,
            );
        leafSelectable.dispatchSelectionEvent(granularEnd);
        richDelegate.dispatchSelectionEvent(granularEnd);
        await tester.pump();
        expect(leafBox.debugScrollOffset, greaterThan(200.0));
        expectRevealedMatch(isEnd: true);

        const GranularlyExtendSelectionEvent granularStart =
            GranularlyExtendSelectionEvent(
              forward: false,
              isEnd: false,
              granularity: TextGranularity.line,
            );
        leafSelectable.dispatchSelectionEvent(granularStart);
        richDelegate.dispatchSelectionEvent(granularStart);
        await tester.pump();
        expect(leafBox.debugScrollOffset, closeTo(0.0, 0.5));
        expect(richBox.debugScrollOffset, closeTo(0.0, 0.5));
        expectRevealedMatch(isEnd: false);

        // 3. DirectionallyExtendSelectionEvent: isEnd true scrolls to far end,
        // then isEnd false scrolls back to 0.0 identically on both paths.
        await resetAndSelectMidWord();
        leafSelectable.dispatchSelectionEvent(
          DirectionallyExtendSelectionEvent(
            dx: leafPara.localToGlobal(Offset(leafPara.size.width, 0.0)).dx,
            isEnd: true,
            direction: SelectionExtendDirection.forward,
          ),
        );
        richDelegate.dispatchSelectionEvent(
          DirectionallyExtendSelectionEvent(
            dx: richPara.localToGlobal(Offset(richPara.size.width, 0.0)).dx,
            isEnd: true,
            direction: SelectionExtendDirection.forward,
          ),
        );
        await tester.pump();
        expect(leafBox.debugScrollOffset, greaterThan(200.0));
        expectRevealedMatch(isEnd: true);

        leafSelectable.dispatchSelectionEvent(
          DirectionallyExtendSelectionEvent(
            dx: leafPara.localToGlobal(Offset.zero).dx,
            isEnd: false,
            direction: SelectionExtendDirection.backward,
          ),
        );
        richDelegate.dispatchSelectionEvent(
          DirectionallyExtendSelectionEvent(
            dx: richPara.localToGlobal(Offset.zero).dx,
            isEnd: false,
            direction: SelectionExtendDirection.backward,
          ),
        );
        await tester.pump();
        expect(leafBox.debugScrollOffset, closeTo(0.0, 0.5));
        expect(richBox.debugScrollOffset, closeTo(0.0, 0.5));
        expectRevealedMatch(isEnd: false);

        // 4. Non-edge events and null endpoints return false and do not scroll.
        leafBox.scrollBy(-leafBox.debugScrollOffset);
        richBox.scrollBy(-richBox.debugScrollOffset);
        leafSelectable.dispatchSelectionEvent(const ClearSelectionEvent());
        richDelegate.dispatchSelectionEvent(const ClearSelectionEvent());
        await tester.pump();

        leafSelectable.dispatchSelectionEvent(const SelectAllSelectionEvent());
        richDelegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
        await tester.pump();
        expect(leafBox.debugScrollOffset, 0.0);
        expect(richBox.debugScrollOffset, 0.0);

        expect(
          revealSelectionEdgeInHorizontalOverflow(
            leafPara,
            const SelectAllSelectionEvent(),
            leafSelectable.value,
          ),
          isFalse,
        );
        expect(
          revealSelectionEdgeInHorizontalOverflow(
            richPara,
            const ClearSelectionEvent(),
            richDelegate.value,
          ),
          isFalse,
        );
        expect(
          revealSelectionEdgeInHorizontalOverflow(
            leafPara,
            const SelectWordSelectionEvent(globalPosition: Offset.zero),
            leafSelectable.value,
          ),
          isFalse,
        );
        expect(
          revealSelectionEdgeInHorizontalOverflow(
            leafPara,
            SelectionEdgeUpdateEvent.forEnd(
              globalPosition: Offset.zero,
              granularity: TextGranularity.character,
            ),
            const SelectionGeometry(
              status: SelectionStatus.none,
              hasContent: true,
            ),
          ),
          isFalse,
        );
        expect(leafBox.debugScrollOffset, 0.0);
        expect(richBox.debugScrollOffset, 0.0);
      },
    );

    testWidgets(
      '15. unbounded-parent arms of shrinkToFit and threshold policies lay out without overflowing or reserving scrollbar clearance',
      (WidgetTester tester) async {
        // Mutations that must redden this test: _ShrinkToFitOverflowPolicy's
        // unbounded arm returning overflows: true (intrinsic heights gain the
        // scrollbar band); _ShrinkToFitOverflowPolicy's unbounded arm falling
        // through to the bounded arm (the probe sees a finite maxWidth or a
        // getMinIntrinsicWidth call); _ThresholdOverflowPolicy dropping
        // expandedChildWidth in its unbounded arm (the probe receives tight
        // infinite width and layout throws); or _ThresholdOverflowPolicy using
        // 0.0 for avail (intrinsic heights gain the scrollbar band).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();

        // A. Padded shrinkToFit box under unbounded incoming maxWidth.
        const Key shrinkBoxKey = ValueKey<String>('unbounded-shrink-box');
        const Key shrinkProbeKey = ValueKey<String>('unbounded-shrink-probe');
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                shrinkToFitOverflowBox(
                  key: shrinkBoxKey,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10.0,
                    vertical: 4.0,
                  ),
                  theme: lightTheme,
                  showScrollbar: true,
                  child: _IntrinsicProbeBox(
                    key: shrinkProbeKey,
                    minIntrinsicW: 120.0,
                    maxIntrinsicW: 300.0,
                    fixedHeight: 40.0,
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        final RenderHorizontalOverflowBox shrinkBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byKey(shrinkBoxKey),
            );
        final _RenderIntrinsicProbeBox shrinkProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(find.byKey(shrinkProbeKey));

        expect(shrinkProbe.lastConstraints!.minWidth, 0.0);
        expect(shrinkProbe.lastConstraints!.maxWidth, double.infinity);
        expect(shrinkProbe.minIntrinsicWidthCalls, 0);
        expect(shrinkBox.size, const Size(320.0, 48.0));
        expect(shrinkBox.debugMaxScrollOffset, 0.0);
        expect(shrinkBox.debugIsOverflowing, isFalse);
        expect(
          shrinkBox.getMinIntrinsicHeight(double.infinity),
          closeTo(48.0, 1e-6),
        );
        expect(
          shrinkBox.getMaxIntrinsicHeight(double.infinity),
          closeTo(48.0, 1e-6),
        );
        expect(shrinkProbe.lastMinIntrinsicHeightQueryWidth, double.infinity);
        expect(shrinkProbe.lastMaxIntrinsicHeightQueryWidth, double.infinity);
        expect(shrinkBox.getDryLayout(const BoxConstraints()), shrinkBox.size);

        // B. Threshold (nestedContainerOverflowBox) under unbounded incoming
        // maxWidth.
        const Key thresholdBoxKey = ValueKey<String>('unbounded-threshold-box');
        const Key thresholdProbeKey = ValueKey<String>(
          'unbounded-threshold-probe',
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                nestedContainerOverflowBox(
                  key: thresholdBoxKey,
                  triggerWidth: 220.0,
                  expandedChildWidth: 360.0,
                  theme: lightTheme,
                  showScrollbar: true,
                  child: _IntrinsicProbeBox(
                    key: thresholdProbeKey,
                    minIntrinsicW: 120.0,
                    maxIntrinsicW: 300.0,
                    fixedHeight: 40.0,
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        final RenderHorizontalOverflowBox thresholdBox = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byKey(thresholdBoxKey),
            );
        final _RenderIntrinsicProbeBox thresholdProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(thresholdProbeKey),
            );

        expect(thresholdProbe.lastConstraints!.minWidth, closeTo(360.0, 1e-6));
        expect(thresholdProbe.lastConstraints!.maxWidth, closeTo(360.0, 1e-6));
        expect(thresholdBox.size, const Size(360.0, 40.0));
        expect(thresholdBox.debugMaxScrollOffset, 0.0);
        expect(thresholdBox.debugIsOverflowing, isFalse);
        expect(
          thresholdBox.getMinIntrinsicHeight(double.infinity),
          closeTo(40.0, 1e-6),
        );
        expect(
          thresholdBox.getMaxIntrinsicHeight(double.infinity),
          closeTo(40.0, 1e-6),
        );
        expect(
          thresholdProbe.lastMinIntrinsicHeightQueryWidth,
          closeTo(360.0, 1e-6),
        );
        expect(
          thresholdProbe.lastMaxIntrinsicHeightQueryWidth,
          closeTo(360.0, 1e-6),
        );
        expect(
          thresholdBox.getDryLayout(const BoxConstraints()),
          thresholdBox.size,
        );
      },
    );

    testWidgets(
      '16. padded shrinkToFit across exact-fit, wrapping, overflowing, and sub-padding widths, plus sub-padding unbounded and threshold boxes',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omitting - horizontalPadding
        // from availableWidth in _ShrinkToFitOverflowPolicy.resolve (the 310
        // case gives maxWidth 310 instead of 290); changing maxC <=
        // availableWidth to < (the 320 case counts a getMinIntrinsicWidth
        // call); or removing math.max(0.0, ...) from
        // _UnboundedOverflowPolicy.resolve or _ThresholdOverflowPolicy.resolve
        // (the 10 case builds negative constraints and throws).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        final MarkdownChromeMetrics cm = lightTheme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;
        const EdgeInsets hPadding = EdgeInsets.symmetric(horizontal: 10.0);

        Future<
          ({RenderHorizontalOverflowBox box, _RenderIntrinsicProbeBox probe})
        >
        pumpShrinkAt(double w) async {
          final Key boxKey = UniqueKey();
          final Key probeKey = UniqueKey();
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 200.0),
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: w),
                  child: shrinkToFitOverflowBox(
                    key: boxKey,
                    padding: hPadding,
                    theme: lightTheme,
                    showScrollbar: true,
                    child: _IntrinsicProbeBox(
                      key: probeKey,
                      minIntrinsicW: 120.0,
                      maxIntrinsicW: 300.0,
                      fixedHeight: 40.0,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          return (
            box: tester.renderObject<RenderHorizontalOverflowBox>(
              find.byKey(boxKey),
            ),
            probe: tester.renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(probeKey),
            ),
          );
        }

        void expectIntrinsicHeightsMatch(
          RenderHorizontalOverflowBox box,
          _RenderIntrinsicProbeBox probe,
          double w,
        ) {
          final double expectedQueryW = probe.lastConstraints!.maxWidth;
          expect(box.getMinIntrinsicHeight(w), closeTo(box.size.height, 1e-6));
          expect(
            probe.lastMinIntrinsicHeightQueryWidth,
            closeTo(expectedQueryW, 1e-6),
          );
          expect(box.getMaxIntrinsicHeight(w), closeTo(box.size.height, 1e-6));
          expect(
            probe.lastMaxIntrinsicHeightQueryWidth,
            closeTo(expectedQueryW, 1e-6),
          );
        }

        // w = 320.0 (exact fit: 300 content + 20 horizontal padding).
        final ({
          RenderHorizontalOverflowBox box,
          _RenderIntrinsicProbeBox probe,
        })
        at320 = await pumpShrinkAt(320.0);
        expect(at320.probe.minIntrinsicWidthCalls, 0);
        expect(at320.probe.lastConstraints!.minWidth, 0.0);
        expect(at320.probe.lastConstraints!.maxWidth, closeTo(300.0, 1e-6));
        expect(at320.box.size.width, closeTo(320.0, 1e-6));
        expect(at320.box.debugMaxScrollOffset, 0.0);
        expect(at320.box.debugIsOverflowing, isFalse);
        expect(at320.box.size.height, closeTo(40.0, 1e-6));
        expectIntrinsicHeightsMatch(at320.box, at320.probe, 320.0);

        // w = 310.0 (wraps inside 290 inner width without overflowing).
        final ({
          RenderHorizontalOverflowBox box,
          _RenderIntrinsicProbeBox probe,
        })
        at310 = await pumpShrinkAt(310.0);
        expect(at310.probe.lastConstraints!.maxWidth, closeTo(290.0, 1e-6));
        expect(at310.probe.size.width, closeTo(290.0, 1e-6));
        expect(at310.box.size.width, closeTo(310.0, 1e-6));
        expect(at310.box.debugMaxScrollOffset, 0.0);
        expect(at310.box.debugIsOverflowing, isFalse);
        expect(at310.box.size.height, closeTo(40.0, 1e-6));
        expectIntrinsicHeightsMatch(at310.box, at310.probe, 310.0);

        // w = 130.0 (110 inner width < 120 minIntrinsicW: overflows by 10 px).
        final ({
          RenderHorizontalOverflowBox box,
          _RenderIntrinsicProbeBox probe,
        })
        at130 = await pumpShrinkAt(130.0);
        expect(at130.probe.lastConstraints!.maxWidth, closeTo(120.0, 1e-6));
        expect(at130.probe.size.width, closeTo(120.0, 1e-6));
        expect(at130.box.size.width, closeTo(130.0, 1e-6));
        expect(at130.box.debugMaxScrollOffset, closeTo(10.0, 1e-6));
        expect(at130.box.debugIsOverflowing, isTrue);
        expect(at130.box.size.height, closeTo(40.0 + bandExtent, 1e-6));
        expectIntrinsicHeightsMatch(at130.box, at130.probe, 130.0);

        // w = 10.0 (parent narrower than the 20 px horizontal padding).
        final ({
          RenderHorizontalOverflowBox box,
          _RenderIntrinsicProbeBox probe,
        })
        at10 = await pumpShrinkAt(10.0);
        expect(tester.takeException(), isNull);
        expect(at10.probe.lastConstraints!.maxWidth, closeTo(120.0, 1e-6));
        expect(at10.box.size.width, closeTo(10.0, 1e-6));
        expect(at10.box.debugMaxScrollOffset, closeTo(130.0, 1e-6));
        expect(at10.box.size.height, closeTo(40.0 + bandExtent, 1e-6));
        expectIntrinsicHeightsMatch(at10.box, at10.probe, 10.0);

        // Padded public unbounded box at w = 10.0 (narrower than padding).
        final Key unboundedProbeKey = UniqueKey();
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 10.0),
                child: MarkdownHorizontalOverflowBox(
                  padding: hPadding,
                  theme: lightTheme,
                  showScrollbar: true,
                  child: _IntrinsicProbeBox(
                    key: unboundedProbeKey,
                    minIntrinsicW: 120.0,
                    maxIntrinsicW: 300.0,
                    fixedHeight: 40.0,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final _RenderIntrinsicProbeBox unboundedProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(unboundedProbeKey),
            );
        expect(unboundedProbe.lastConstraints!.minWidth, 0.0);
        expect(unboundedProbe.lastConstraints!.maxWidth, double.infinity);

        // Threshold box at w = 10.0.
        final Key thresholdProbeKey = UniqueKey();
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 10.0),
                child: nestedContainerOverflowBox(
                  triggerWidth: 220.0,
                  expandedChildWidth: 360.0,
                  theme: lightTheme,
                  showScrollbar: true,
                  child: _IntrinsicProbeBox(
                    key: thresholdProbeKey,
                    minIntrinsicW: 120.0,
                    maxIntrinsicW: 300.0,
                    fixedHeight: 40.0,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final _RenderIntrinsicProbeBox thresholdProbe = tester
            .renderObject<_RenderIntrinsicProbeBox>(
              find.byKey(thresholdProbeKey),
            );
        expect(thresholdProbe.lastConstraints!.minWidth, closeTo(360.0, 1e-6));
        expect(thresholdProbe.lastConstraints!.maxWidth, closeTo(360.0, 1e-6));
      },
    );

    testWidgets(
      '17. dry layout, dry baseline, and intrinsic-height query widths agree across unbounded, shrinkToFit, and threshold policies',
      (WidgetTester tester) async {
        // Mutations that must redden this test: computeMaxIntrinsicHeight or
        // computeMinIntrinsicHeight querying the child at double.infinity or
        // parent width instead of resolved.layoutWidth (shrinkToFit recorded
        // query width mismatches); computeDryLayout omitting + hPad or + vPad
        // or returning constraints.maxWidth as the width (dry size disagrees
        // with size); or computeDryBaseline omitting + _padTop or forwarding
        // parent constraints instead of _childConstraints (dry baseline
        // disagrees with probe.size.width / 10 + padTop).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        const EdgeInsets asymmetricPadding = EdgeInsets.fromLTRB(
          10.0,
          6.0,
          14.0,
          8.0,
        );

        Future<void> verifyCase({
          required double width,
          required double padTop,
          required Widget Function(Key boxKey, Key probeKey) buildBox,
          required double Function(_RenderIntrinsicProbeBox probe)
          expectedQueryWidth,
          required bool expectQueryDiffersFromParentWidth,
        }) async {
          final Key baselineProbeKey = UniqueKey();
          final Key boxKey = UniqueKey();
          final Key probeKey = UniqueKey();
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(640.0, 200.0),
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width),
                  child: _BaselineProbeBox(
                    key: baselineProbeKey,
                    child: buildBox(boxKey, probeKey),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final _RenderBaselineProbeBox baselineProbe = tester
              .renderObject<_RenderBaselineProbeBox>(
                find.byKey(baselineProbeKey),
              );
          final RenderHorizontalOverflowBox box = tester
              .renderObject<RenderHorizontalOverflowBox>(find.byKey(boxKey));
          final _RenderIntrinsicProbeBox probe = tester
              .renderObject<_RenderIntrinsicProbeBox>(find.byKey(probeKey));

          final BoxConstraints parentConstraints = BoxConstraints(
            maxWidth: width,
          );
          final Size drySize = box.getDryLayout(parentConstraints);
          expect(drySize.width, closeTo(box.size.width, 1e-6));
          expect(drySize.height, closeTo(box.size.height, 1e-6));

          final double expectedBaseline = probe.size.width / 10.0 + padTop;
          final double? dryBaseline = box.getDryBaseline(
            parentConstraints,
            TextBaseline.alphabetic,
          );
          final double? actualBaseline = baselineProbe.lastActualBaseline;
          expect(dryBaseline, closeTo(expectedBaseline, 1e-6));
          expect(actualBaseline, closeTo(expectedBaseline, 1e-6));
          expect(dryBaseline, closeTo(actualBaseline!, 1e-6));

          final double queryW = expectedQueryWidth(probe);
          expect(
            box.getMaxIntrinsicHeight(width),
            closeTo(box.size.height, 1e-6),
          );
          expect(probe.lastMaxIntrinsicHeightQueryWidth, queryW);
          expect(
            box.getMinIntrinsicHeight(width),
            closeTo(box.size.height, 1e-6),
          );
          expect(probe.lastMinIntrinsicHeightQueryWidth, queryW);
          if (expectQueryDiffersFromParentWidth) {
            expect(probe.lastMaxIntrinsicHeightQueryWidth, isNot(width));
            expect(probe.lastMinIntrinsicHeightQueryWidth, isNot(width));
          }
        }

        // Unbounded policy (fitting 600 and overflowing 150).
        for (final double w in <double>[600.0, 150.0]) {
          await verifyCase(
            width: w,
            padTop: asymmetricPadding.top,
            buildBox: (Key boxKey, Key probeKey) =>
                MarkdownHorizontalOverflowBox(
                  key: boxKey,
                  padding: asymmetricPadding,
                  theme: lightTheme,
                  showScrollbar: true,
                  child: _IntrinsicProbeBox(
                    key: probeKey,
                    minIntrinsicW: 120.0,
                    maxIntrinsicW: 300.0,
                    fixedHeight: 40.0,
                  ),
                ),
            expectedQueryWidth: (_RenderIntrinsicProbeBox _) => double.infinity,
            expectQueryDiffersFromParentWidth: true,
          );
        }

        // shrinkToFit policy (fitting 400, wrapping 200, and overflowing 100).
        for (final double w in <double>[400.0, 200.0, 100.0]) {
          await verifyCase(
            width: w,
            padTop: asymmetricPadding.top,
            buildBox: (Key boxKey, Key probeKey) => shrinkToFitOverflowBox(
              key: boxKey,
              padding: asymmetricPadding,
              theme: lightTheme,
              showScrollbar: true,
              child: _IntrinsicProbeBox(
                key: probeKey,
                minIntrinsicW: 120.0,
                maxIntrinsicW: 300.0,
                fixedHeight: 40.0,
              ),
            ),
            expectedQueryWidth: (_RenderIntrinsicProbeBox p) =>
                p.lastConstraints!.maxWidth,
            expectQueryDiffersFromParentWidth: true,
          );
        }

        // Threshold policy (fitting 300 and overflowing 200).
        for (final double w in <double>[300.0, 200.0]) {
          await verifyCase(
            width: w,
            padTop: 0.0,
            buildBox: (Key boxKey, Key probeKey) => nestedContainerOverflowBox(
              key: boxKey,
              triggerWidth: 220.0,
              expandedChildWidth: 360.0,
              theme: lightTheme,
              showScrollbar: true,
              child: _IntrinsicProbeBox(
                key: probeKey,
                minIntrinsicW: 120.0,
                maxIntrinsicW: 300.0,
                fixedHeight: 40.0,
              ),
            ),
            expectedQueryWidth: (_RenderIntrinsicProbeBox p) => p.size.width,
            expectQueryDiffersFromParentWidth: w < 220.0,
          );
        }
      },
    );

    testWidgets(
      '18. updating nestedContainerOverflowBox policy parameters on a mounted box relayouts in place',
      (WidgetTester tester) async {
        // Mutations that must redden this test: making
        // RenderHorizontalOverflowBox._setPolicy a no-op (the probe stays at
        // 300 px); or loosening _ThresholdOverflowPolicy.operator == to ignore
        // expandedChildWidth (updating expandedChildWidth alone from 500 to
        // 520 leaves the probe stuck at 500 px).
        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        final MarkdownChromeMetrics cm = lightTheme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;

        const Key boxKey = ValueKey<String>('mounted-policy-box');
        const Key probeKey = ValueKey<String>('mounted-policy-probe');
        double triggerWidth = 220.0;
        double expandedChildWidth = 360.0;
        late StateSetter setPolicyState;

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(300.0, 200.0),
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                setPolicyState = setState;
                return Align(
                  alignment: Alignment.topLeft,
                  child: nestedContainerOverflowBox(
                    key: boxKey,
                    triggerWidth: triggerWidth,
                    expandedChildWidth: expandedChildWidth,
                    theme: lightTheme,
                    showScrollbar: true,
                    child: _IntrinsicProbeBox(
                      key: probeKey,
                      minIntrinsicW: 120.0,
                      maxIntrinsicW: 300.0,
                      fixedHeight: 40.0,
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump();

        final RenderHorizontalOverflowBox initialBox = tester
            .renderObject<RenderHorizontalOverflowBox>(find.byKey(boxKey));
        final _RenderIntrinsicProbeBox probe = tester
            .renderObject<_RenderIntrinsicProbeBox>(find.byKey(probeKey));

        expect(initialBox.debugMaxScrollOffset, 0.0);
        expect(initialBox.debugIsOverflowing, isFalse);
        expect(probe.lastConstraints!.minWidth, closeTo(300.0, 1e-6));
        expect(probe.lastConstraints!.maxWidth, closeTo(300.0, 1e-6));
        expect(initialBox.size.height, closeTo(40.0, 1e-6));

        // Raise triggerWidth and expandedChildWidth so the mounted box
        // overflows at the same 300 px viewport width.
        setPolicyState(() {
          triggerWidth = 400.0;
          expandedChildWidth = 500.0;
        });
        await tester.pump();

        final RenderHorizontalOverflowBox expandedBox = tester
            .renderObject<RenderHorizontalOverflowBox>(find.byKey(boxKey));
        expect(identical(expandedBox, initialBox), isTrue);
        expect(expandedBox.debugIsOverflowing, isTrue);
        expect(expandedBox.debugMaxScrollOffset, closeTo(200.0, 1e-6));
        expect(probe.lastConstraints!.minWidth, closeTo(500.0, 1e-6));
        expect(probe.lastConstraints!.maxWidth, closeTo(500.0, 1e-6));
        expect(expandedBox.size.height, closeTo(40.0 + bandExtent, 1e-6));

        // Change expandedChildWidth alone while keeping triggerWidth constant.
        setPolicyState(() {
          expandedChildWidth = 520.0;
        });
        await tester.pump();

        final RenderHorizontalOverflowBox widenedBox = tester
            .renderObject<RenderHorizontalOverflowBox>(find.byKey(boxKey));
        expect(identical(widenedBox, initialBox), isTrue);
        expect(probe.lastConstraints!.minWidth, closeTo(520.0, 1e-6));
        expect(probe.lastConstraints!.maxWidth, closeTo(520.0, 1e-6));
        expect(widenedBox.debugMaxScrollOffset, closeTo(220.0, 1e-6));
        expect(widenedBox.size.height, closeTo(40.0 + bandExtent, 1e-6));

        // Restore original thresholds and confirm overflow clears in place.
        setPolicyState(() {
          triggerWidth = 220.0;
          expandedChildWidth = 360.0;
        });
        await tester.pump();

        final RenderHorizontalOverflowBox restoredBox = tester
            .renderObject<RenderHorizontalOverflowBox>(find.byKey(boxKey));
        expect(identical(restoredBox, initialBox), isTrue);
        expect(restoredBox.debugIsOverflowing, isFalse);
        expect(restoredBox.debugMaxScrollOffset, 0.0);
        expect(probe.lastConstraints!.minWidth, closeTo(300.0, 1e-6));
        expect(probe.lastConstraints!.maxWidth, closeTo(300.0, 1e-6));
        expect(restoredBox.size.height, closeTo(40.0, 1e-6));
      },
    );

    testWidgets(
      '19. streaming canvas table suppresses horizontal overflow within precisionErrorTolerance and overflows past it',
      (WidgetTester tester) async {
        // Mutations that must redden this test: replacing
        // horizontalOverflowExtent(totalWidth, maxWidth) with raw subtraction
        // in _CanvasTableLayout.hasHorizontalOverflow / _layoutTable (reserves
        // scrollbar band height at sub-epsilon width), in
        // _collectHorizontalScrollRegionsRecursive (retains a bogus scroll
        // region when resizing from overflowing back to sub-epsilon width), or
        // in _paintLayout (paints a scrollbar thumb RRect at sub-epsilon
        // width).
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1000.0, 600.0);
        addTearDown(tester.view.reset);

        const MarkdownThemeData lightTheme = MarkdownThemeData.light();
        final MarkdownChromeMetrics cm = lightTheme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;
        const String tableMd =
            '# Tol\n\n'
            '| Alpha1 | Beta22 | Gamma3 |\n'
            '| --- | --- | --- |\n'
            '| Delta4 | Eps555 | Zeta66 |\n';

        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append(tableMd);

        Future<RenderMarkdownStreamingCanvas> pumpAtWidth(double width) async {
          await tester.pumpWidget(
            _wrapViewport(
              size: Size(width, 400.0),
              child: MarkdownView.streaming(
                controller: stream,
                theme: lightTheme,
                padding: EdgeInsets.zero,
                selectable: false,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
          expect(find.byType(SliverMarkdownDocument), findsNothing);
          return tester.renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
        }

        // Measure the single-token table's natural width (Σmin == Σmax).
        final RenderMarkdownStreamingCanvas wideCanvas = await pumpAtWidth(
          800.0,
        );
        final ({
          double totalWidth,
          double gridHeight,
          double height,
          bool hasHorizontalOverflow,
        })
        wideMetrics = wideCanvas.debugTableMetrics(1)!;
        final double naturalWidth = wideMetrics.totalWidth;
        final double baseGridHeight = wideMetrics.gridHeight;
        expect(naturalWidth, greaterThan(100.0));
        expect(wideMetrics.hasHorizontalOverflow, isFalse);
        expect(wideMetrics.height, closeTo(baseGridHeight, 1e-6));
        expect(wideCanvas.debugHorizontalScrollRegions, isEmpty);

        // At ΣcolWidths - 1e-10 (within precisionErrorTolerance), no scroll
        // region is registered, no scrollbar thumb paints, and no band height
        // is reserved.
        double subEpsilonWidth = naturalWidth - 1e-10;
        if (naturalWidth - subEpsilonWidth > precisionErrorTolerance) {
          subEpsilonWidth = naturalWidth - precisionErrorTolerance * 0.5;
        }
        expect(naturalWidth - subEpsilonWidth, greaterThan(0.0));
        expect(
          naturalWidth - subEpsilonWidth,
          lessThanOrEqualTo(precisionErrorTolerance),
        );

        final RenderMarkdownStreamingCanvas epsCanvas = await pumpAtWidth(
          subEpsilonWidth,
        );
        final ({
          double totalWidth,
          double gridHeight,
          double height,
          bool hasHorizontalOverflow,
        })
        epsMetrics = epsCanvas.debugTableMetrics(1)!;
        expect(epsMetrics.totalWidth, closeTo(naturalWidth, 1e-12));
        expect(epsMetrics.hasHorizontalOverflow, isFalse);
        expect(epsCanvas.debugHorizontalScrollRegions, isEmpty);
        expect(epsMetrics.height, closeTo(baseGridHeight, 1e-6));
        final _RecordingCanvas epsRecorder = _RecordingCanvas();
        epsCanvas.debugPaintDirect(epsRecorder);
        expect(epsRecorder.rrects, isEmpty);

        // At ΣcolWidths - 1.0, the table overflows, registers one horizontal
        // scroll region, draws a scrollbar thumb RRect, and reserves the
        // scrollbar band height.
        final RenderMarkdownStreamingCanvas overCanvas = await pumpAtWidth(
          naturalWidth - 1.0,
        );
        final ({
          double totalWidth,
          double gridHeight,
          double height,
          bool hasHorizontalOverflow,
        })
        overMetrics = overCanvas.debugTableMetrics(1)!;
        expect(overMetrics.hasHorizontalOverflow, isTrue);
        expect(overMetrics.height, closeTo(baseGridHeight + bandExtent, 1e-6));
        expect(overCanvas.debugHorizontalScrollRegions, hasLength(1));
        expect(
          overCanvas.debugHorizontalScrollRegions.single.maxScrollOffset,
          closeTo(1.0, 1e-6),
        );
        expect(
          overCanvas.debugHorizontalScrollRegions.single.scrollbarRect.height,
          closeTo(bandExtent, 1e-6),
        );
        final _RecordingCanvas overRecorder = _RecordingCanvas();
        overCanvas.debugPaintDirect(overRecorder);
        expect(overRecorder.rrects, hasLength(1));

        // Transitioning from overflowing back to sub-epsilon width keeps the
        // same render object with non-empty prior regions, exercising both
        // _collectHorizontalScrollRegionsRecursive and _paintLayout at the
        // tolerance boundary.
        final RenderMarkdownStreamingCanvas settledEpsCanvas =
            await pumpAtWidth(subEpsilonWidth);
        expect(identical(settledEpsCanvas, overCanvas), isTrue);
        final ({
          double totalWidth,
          double gridHeight,
          double height,
          bool hasHorizontalOverflow,
        })
        settledEpsMetrics = settledEpsCanvas.debugTableMetrics(1)!;
        expect(settledEpsMetrics.totalWidth, closeTo(naturalWidth, 1e-12));
        expect(settledEpsMetrics.hasHorizontalOverflow, isFalse);
        expect(settledEpsMetrics.height, closeTo(baseGridHeight, 1e-6));
        expect(settledEpsCanvas.debugHorizontalScrollRegions, isEmpty);
        final _RecordingCanvas settledEpsRecorder = _RecordingCanvas();
        settledEpsCanvas.debugPaintDirect(settledEpsRecorder);
        expect(settledEpsRecorder.rrects, isEmpty);
      },
    );
  });
}
