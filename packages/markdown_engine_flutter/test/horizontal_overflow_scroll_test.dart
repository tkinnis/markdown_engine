import 'dart:ui' as ui;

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
        final Rect tableRect = tester.getRect(find.byType(Table));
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
        const String richTableMd =
            '| ColA | ColB | RichCol | ColD | ColE |\n'
            '| --- | --- | --- | --- | --- |\n'
            '| Alpha | Beta | Start [link_here](https://example.com) end | Delta | Epsilon |\n';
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
  });
}
