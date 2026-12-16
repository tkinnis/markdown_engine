// The built-in Mermaid viewer: the card and view geometry of a diagram, as
// pure functions of its natural size, the available width and the view
// state, and the viewport that paints a diagram through that geometry.

import 'dart:math' as math;
import 'dart:typed_data' show Float64List;
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart'
    show MaterialApp, Scaffold, SelectionArea, ThemeData;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show
        KeyDownEvent,
        LogicalKeyboardKey,
        MethodCall,
        PhysicalKeyboardKey,
        SystemChannels;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show
        BuiltInMermaidCache,
        BuiltInMermaidDiagram,
        BuiltInMermaidSuccess,
        debugDiagramHasGlobalPointerRoute,
        debugDiagramHasPanRecognizer,
        debugDiagramVisibilityState,
        debugExpandedMermaidSurfaceKey,
        debugExpandedMermaidViewportKey,
        deriveMermaidTheme;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/diagram_view.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

/// The card insets the tests use: 14 px of padding and a 1 px border on
/// every side.
const EdgeInsets _insets = EdgeInsets.all(15);

/// A zoomed, off-centre view state, to show that a state the geometry
/// cannot honour changes nothing.
const DiagramViewState _zoomed = DiagramViewState(
  zoom: 3,
  focus: Offset(0.9, 0.1),
);

void _expectFiniteCard(DiagramCardGeometry card, String reason) {
  for (final double value in <double>[
    card.fit,
    card.viewport.width,
    card.viewport.height,
    card.card.width,
    card.card.height,
  ]) {
    expect(value.isFinite, isTrue, reason: '$reason: $value');
  }
}

void _expectInertView(DiagramViewGeometry view, String reason) {
  expect(view.fit.isFinite, isTrue, reason: '$reason: fit ${view.fit}');
  expect(view.scale, view.fit, reason: '$reason: scale is the fit');
  expect(view.offset, Offset.zero, reason: '$reason: offset');
  expect(
    <bool>[
      view.canZoomIn,
      view.canZoomOut,
      view.canReset,
      view.canPanLeft,
      view.canPanRight,
      view.canPanUp,
      view.canPanDown,
      view.pansHorizontally,
      view.pansVertically,
    ],
    everyElement(isFalse),
    reason: '$reason: every flag',
  );
}

void main() {
  group('geometry', () {
    test('the fit never scales a diagram up', () {
      final DiagramCardGeometry small = resolveDiagramCard(
        natural: const Size(200, 80),
        maxWidth: 420,
        insets: _insets,
        minHeight: 0,
      );
      expect(small.fit, 1);
      expect(small.viewport, const Size(390, 80));
      expect(small.card, const Size(420, 110));

      final DiagramCardGeometry wide = resolveDiagramCard(
        natural: const Size(1200, 300),
        maxWidth: 420,
        insets: _insets,
        minHeight: 0,
      );
      expect(wide.fit, closeTo(390 / 1200, 1e-12));
      expect(wide.viewport.width, 390);
      expect(wide.viewport.height, closeTo(300 * 390 / 1200, 1e-9));
      expect(wide.card.height, closeTo(300 * 390 / 1200 + 30, 1e-9));

      final DiagramCardGeometry unbounded = resolveDiagramCard(
        natural: const Size(1200, 300),
        maxWidth: double.infinity,
        insets: _insets,
        minHeight: 0,
      );
      expect(unbounded.fit, 1);
      expect(unbounded.viewport, const Size(1200, 300));
      expect(unbounded.card, const Size(1230, 330));

      final DiagramViewGeometry smallView = resolveDiagramView(
        natural: const Size(200, 80),
        viewport: const Size(390, 80),
        fitHeight: false,
        state: DiagramViewState.fit,
        maxZoom: 4,
      );
      expect(smallView.fit, 1);
      expect(smallView.scale, 1);

      final DiagramViewGeometry fitHeight = resolveDiagramView(
        natural: const Size(200, 80),
        viewport: const Size(390, 40),
        fitHeight: true,
        state: DiagramViewState.fit,
        maxZoom: 4,
      );
      expect(fitHeight.fit, 0.5);
      expect(fitHeight.scale, 0.5);
    });

    test('a diagram smaller than the viewport is centred at the fit', () {
      final DiagramViewGeometry small = resolveDiagramView(
        natural: const Size(200, 80),
        viewport: const Size(390, 130),
        fitHeight: false,
        state: DiagramViewState.fit,
        maxZoom: 4,
      );
      expect(small.scale, 1);
      expect(small.offset, const Offset((390 - 200) / 2, (130 - 80) / 2));
      expect(small.pansHorizontally, isFalse);
      expect(small.pansVertically, isFalse);
      expect(small.canZoomIn, isTrue);
      expect(small.canZoomOut, isFalse);
      expect(small.canReset, isFalse);

      final DiagramViewGeometry square = resolveDiagramView(
        natural: const Size(400, 400),
        viewport: const Size(800, 200),
        fitHeight: true,
        state: DiagramViewState.fit,
        maxZoom: 4,
      );
      expect(square.scale, 0.5);
      expect(square.offset, const Offset((800 - 200) / 2, 0));

      final DiagramCardGeometry wideCard = resolveDiagramCard(
        natural: const Size(1200, 300),
        maxWidth: 420,
        insets: _insets,
        minHeight: 0,
      );
      final DiagramViewGeometry wide = resolveDiagramView(
        natural: const Size(1200, 300),
        viewport: wideCard.viewport,
        fitHeight: false,
        state: DiagramViewState.fit,
        maxZoom: 4,
      );
      expect(wide.scale, wideCard.fit);
      expect(wide.offset.dx, closeTo(0, 1e-9));
      expect(wide.offset.dy, closeTo(0, 1e-9));
    });

    test(
      'the card is one control row tall only when controls are possible',
      () {
        const MarkdownChromeMetrics metrics = MarkdownChromeMetrics();
        expect(controlRowMinHeight(metrics), 52);
        expect(
          controlRowMinHeight(metrics.copyWith(mermaidControlSize: 40)),
          64,
        );

        final DiagramCardGeometry withControls = resolveDiagramCard(
          natural: const Size(300, 20),
          maxWidth: 420,
          insets: _insets,
          minHeight: controlRowMinHeight(metrics),
        );
        expect(withControls.viewport, const Size(390, 52 - 30));
        expect(withControls.card, const Size(420, 52));

        final DiagramViewGeometry view = resolveDiagramView(
          natural: const Size(300, 20),
          viewport: withControls.viewport,
          fitHeight: false,
          state: DiagramViewState.fit,
          maxZoom: 4,
        );
        expect(view.offset, const Offset((390 - 300) / 2, (22 - 20) / 2));

        final DiagramCardGeometry withoutControls = resolveDiagramCard(
          natural: const Size(300, 20),
          maxWidth: 420,
          insets: _insets,
          minHeight: 0,
        );
        expect(withoutControls.viewport, const Size(390, 20));
        expect(withoutControls.card, const Size(420, 50));

        final DiagramCardGeometry tall = resolveDiagramCard(
          natural: const Size(300, 200),
          maxWidth: 420,
          insets: _insets,
          minHeight: controlRowMinHeight(metrics),
        );
        expect(tall.viewport, const Size(390, 200));
      },
    );

    test('controlRowMinHeight clamps non-positive cardBorderWidth', () {
      // Mutation that must redden this test: compute controlRowMinHeight
      // from the raw cardBorderWidth instead of DiagramControlMetrics.
      const MarkdownChromeMetrics defaults = MarkdownChromeMetrics();
      expect(DiagramControlMetrics.fromChrome(defaults).toolbarHeight, 36.0);
      expect(controlRowMinHeight(defaults), 52.0);

      const MarkdownChromeMetrics zeroBorder = MarkdownChromeMetrics(
        cardBorderWidth: 0.0,
      );
      const MarkdownChromeMetrics negativeBorder = MarkdownChromeMetrics(
        cardBorderWidth: -50.0,
      );
      final double zeroHeight = controlRowMinHeight(zeroBorder);
      final double negativeHeight = controlRowMinHeight(negativeBorder);
      expect(zeroHeight, 50.0);
      expect(negativeHeight, zeroHeight);
      expect(negativeHeight, greaterThanOrEqualTo(0.0));

      final DiagramCardGeometry card = resolveDiagramCard(
        natural: const Size(300, 20),
        maxWidth: 420,
        insets: _insets,
        minHeight: negativeHeight,
      );
      expect(card.card.height, 50.0);
    });

    test('empty sizes give finite numbers, no flag and an inset card', () {
      const List<Size> emptyNatural = <Size>[
        Size.zero,
        Size(0, 50),
        Size(50, 0),
        Size(double.infinity, 50),
        Size(50, double.infinity),
        Size(double.nan, 50),
        Size(50, double.nan),
        Size(-10, 50),
      ];
      for (final Size natural in emptyNatural) {
        for (final double minHeight in <double>[0, 52]) {
          for (final double maxWidth in <double>[420, double.infinity]) {
            final String reason =
                'natural $natural, maxWidth $maxWidth, minHeight $minHeight';
            final DiagramCardGeometry card = resolveDiagramCard(
              natural: natural,
              maxWidth: maxWidth,
              insets: _insets,
              minHeight: minHeight,
            );
            _expectFiniteCard(card, reason);
            expect(card.fit, 1, reason: reason);
            expect(
              card.card,
              Size(maxWidth.isFinite ? maxWidth : 30, minHeight < 30 ? 30 : 52),
              reason: reason,
            );
            for (final bool fitHeight in <bool>[false, true]) {
              for (final DiagramViewState state in <DiagramViewState>[
                DiagramViewState.fit,
                _zoomed,
              ]) {
                final DiagramViewGeometry view = resolveDiagramView(
                  natural: natural,
                  viewport: card.viewport,
                  fitHeight: fitHeight,
                  state: state,
                  maxZoom: 4,
                );
                expect(view.fit, 1, reason: reason);
                _expectInertView(view, '$reason, fitHeight $fitHeight');
              }
            }
          }
        }
      }

      for (final double maxWidth in <double>[30, 10, 0, -5]) {
        for (final double minHeight in <double>[0, 52]) {
          final String reason = 'maxWidth $maxWidth, minHeight $minHeight';
          final DiagramCardGeometry card = resolveDiagramCard(
            natural: const Size(1200, 300),
            maxWidth: maxWidth,
            insets: _insets,
            minHeight: minHeight,
          );
          _expectFiniteCard(card, reason);
          expect(card.viewport.width, 0, reason: reason);
          expect(card.card, Size(30, minHeight < 30 ? 30 : 52), reason: reason);
          for (final DiagramViewState state in <DiagramViewState>[
            DiagramViewState.fit,
            _zoomed,
          ]) {
            _expectInertView(
              resolveDiagramView(
                natural: const Size(1200, 300),
                viewport: card.viewport,
                fitHeight: false,
                state: state,
                maxZoom: 4,
              ),
              reason,
            );
          }
        }
      }

      const List<Size> emptyViewports = <Size>[
        Size.zero,
        Size(390, 0),
        Size(0, 100),
        Size(double.infinity, 100),
        Size(390, double.infinity),
        Size(double.nan, 100),
        Size(390, double.nan),
      ];
      for (final Size viewport in emptyViewports) {
        for (final bool fitHeight in <bool>[false, true]) {
          for (final DiagramViewState state in <DiagramViewState>[
            DiagramViewState.fit,
            _zoomed,
          ]) {
            _expectInertView(
              resolveDiagramView(
                natural: const Size(1200, 300),
                viewport: viewport,
                fitHeight: fitHeight,
                state: state,
                maxZoom: 4,
              ),
              'viewport $viewport, fitHeight $fitHeight, state $state',
            );
          }
        }
      }
    });

    test('the view state compares by value', () {
      const DiagramViewState fit = DiagramViewState(
        zoom: 1,
        focus: Offset(0.5, 0.5),
      );
      expect(fit, DiagramViewState.fit);
      expect(fit.hashCode, DiagramViewState.fit.hashCode);
      expect(DiagramViewState.fit.zoom, 1);
      expect(DiagramViewState.fit.focus, const Offset(0.5, 0.5));
      expect(_zoomed, isNot(DiagramViewState.fit));
      expect(
        const DiagramViewState(zoom: 1, focus: Offset(0.2, 0.5)),
        isNot(DiagramViewState.fit),
      );
    });

    test('under constraints, the card is the free card constrained and the viewport that card less its insets', () {
      const Size natural = Size(1200, 300);
      final DiagramCardGeometry free = resolveDiagramCard(
        natural: natural,
        maxWidth: 420,
        insets: _insets,
        minHeight: 0,
      );
      final DiagramCardGeometry loose = resolveDiagramCardWithin(
        const BoxConstraints(maxWidth: 420),
        natural: natural,
        insets: _insets,
        minHeight: 0,
      );
      expect(loose.fit, free.fit);
      expect(loose.card, free.card);
      expect(loose.viewport, free.viewport);

      final DiagramCardGeometry taller = resolveDiagramCardWithin(
        BoxConstraints.tight(Size(420, free.card.height + 100)),
        natural: natural,
        insets: _insets,
        minHeight: 0,
      );
      expect(taller.fit, free.fit);
      expect(taller.card, Size(420, free.card.height + 100));
      expect(taller.viewport, Size(390, free.card.height + 70));

      final DiagramCardGeometry wider = resolveDiagramCardWithin(
        const BoxConstraints(minWidth: 1500),
        natural: natural,
        insets: _insets,
        minHeight: 0,
      );
      expect(wider.fit, 1);
      expect(wider.card, const Size(1500, 330));
      expect(wider.viewport, const Size(1470, 300));

      final DiagramCardGeometry crushed = resolveDiagramCardWithin(
        BoxConstraints.tight(const Size(20, 10)),
        natural: natural,
        insets: _insets,
        minHeight: 0,
      );
      expect(crushed.card, const Size(20, 10));
      expect(crushed.viewport, Size.zero);
      _expectFiniteCard(crushed, 'crushed');
    });
  });

  group('viewport', () {
    /// Pumps a wide, flat chain at 420 px whose card has controls, so the
    /// fitted diagram is scaled well down and centred vertically in a taller
    /// viewport, and returns that viewport.
    Future<RenderMarkdownDiagramViewport> pumpFlatChain(
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final String chain = List<String>.generate(
        20,
        (int i) => 'N$i',
      ).join(' --> ');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '```mermaid\nflowchart LR\n  $chain\n```\n',
              delegates: MarkdownBuilderDelegates(
                onTapMermaid: (
                  BuildContext context,
                  MarkdownMermaidDiagram diagram,
                ) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.renderObject<RenderMarkdownDiagramViewport>(
        find.byType(MarkdownDiagramViewport),
      );
    }

    testWidgets(
      'at the fit, the child transform is the paint transform: translate by the offset, then scale',
      (WidgetTester tester) async {
        final RenderMarkdownDiagramViewport viewport = await pumpFlatChain(
          tester,
        );
        final RenderBox graphic = tester.renderObject<RenderBox>(
          find.byType(VectorGraphic),
        );
        final DiagramViewGeometry geometry = viewport.geometry;
        // Both parts of the transform act, so their order shows.
        expect(geometry.scale, lessThan(0.5));
        expect(geometry.offset.dy, greaterThan(2));

        final Matrix4 expected = Matrix4.translationValues(
          geometry.offset.dx,
          geometry.offset.dy,
          0,
        )..scaleByDouble(geometry.scale, geometry.scale, 1, 1);
        expect(
          graphic.getTransformTo(viewport),
          matrixMoreOrLessEquals(expected),
        );

        // Record the viewport's paint and take the canvas transform its
        // child is painted under.
        final TestRecordingCanvas canvas = TestRecordingCanvas();
        viewport.paint(TestRecordingPaintingContext(canvas), Offset.zero);
        final Matrix4 painted = Matrix4.identity();
        for (final RecordedInvocation call in canvas.invocations) {
          final Invocation invocation = call.invocation;
          if (invocation.memberName == #transform) {
            painted.multiply(
              Matrix4.fromFloat64List(
                invocation.positionalArguments.single as Float64List,
              ),
            );
          } else if (invocation.memberName != #save) {
            break;
          }
        }
        final Offset viewportOrigin = viewport.localToGlobal(Offset.zero);
        for (final Offset point in <Offset>[
          Offset.zero,
          Offset(graphic.size.width * 0.75, graphic.size.height * 0.25),
          graphic.size.bottomRight(Offset.zero),
        ]) {
          final Offset paintedPoint = MatrixUtils.transformPoint(
            painted,
            point,
          );
          final Offset mapped = graphic.localToGlobal(point) - viewportOrigin;
          expect(
            mapped.dx,
            moreOrLessEquals(paintedPoint.dx, epsilon: 0.5),
            reason: 'x of $point',
          );
          expect(
            mapped.dy,
            moreOrLessEquals(paintedPoint.dy, epsilon: 0.5),
            reason: 'y of $point',
          );
        }
      },
    );

    testWidgets(
      'the viewport sits directly under a repaint boundary and takes no pointer for the diagram',
      (WidgetTester tester) async {
        final RenderMarkdownDiagramViewport viewport = await pumpFlatChain(
          tester,
        );
        expect(viewport.parent, isA<RenderRepaintBoundary>());

        final Set<RenderObject> diagram = <RenderObject>{};
        void collect(RenderObject object) {
          diagram.add(object);
          object.visitChildren(collect);
        }

        collect(viewport.child!);
        expect(
          diagram,
          contains(tester.renderObject(find.byType(VectorGraphic))),
        );
        final Offset centre = tester.getRect(find.byType(VectorGraphic)).center;
        final HitTestResult result = tester.hitTestOnBinding(centre);
        expect(
          result.path.where(
            (HitTestEntry entry) => diagram.contains(entry.target),
          ),
          isEmpty,
        );
      },
    );
  });

  group('controller', () {
    test(
      'zoomBy clamps between fit and maxScale and resets to fit on zoom out',
      () {
        // Mutation that must redden this test: omit zoom clamping at fit or
        // maxScale, or keep an off-centre focus when zooming out back to fit.
        const DiagramViewInputs inputs = DiagramViewInputs(
          natural: Size(1200, 300),
          viewport: Size(390, 97.5),
          fitHeight: false,
          maxZoom: 4.0,
        );
        final DiagramViewController controller = DiagramViewController();
        addTearDown(controller.dispose);

        expect(controller.value, DiagramViewState.fit);
        final double fit = 390 / 1200;

        controller.zoomBy(1.25, inputs);
        expect(
          inputs.resolve(controller.value).scale,
          closeTo(fit * 1.25, 1e-12),
        );

        controller.panBy(const Offset(-40, -10), inputs);
        expect(controller.value.focus, isNot(const Offset(0.5, 0.5)));

        controller.zoomBy(1 / 1.25, inputs);
        expect(controller.value, DiagramViewState.fit);
        expect(controller.value.focus, const Offset(0.5, 0.5));

        controller.zoomBy(100.0, inputs);
        final DiagramViewGeometry atMax = inputs.resolve(controller.value);
        expect(atMax.scale, closeTo(4.0, 1e-12));
        expect(atMax.canZoomIn, isFalse);
        expect(atMax.canZoomOut, isTrue);

        const DiagramViewInputs maxBelowFit = DiagramViewInputs(
          natural: Size(200, 100),
          viewport: Size(400, 200),
          fitHeight: false,
          maxZoom: 0.5,
        );
        controller.reset();
        controller.zoomBy(2.0, maxBelowFit);
        expect(controller.value, DiagramViewState.fit);
        expect(maxBelowFit.resolve(controller.value).scale, 1.0);
      },
    );

    test('zoomBy preserves the diagram point under non-centre anchors', () {
      // Mutation that must redden this test: zoom about the viewport centre or
      // origin while ignoring the anchor parameter.
      const DiagramViewInputs inputs = DiagramViewInputs(
        natural: Size(1200, 600),
        viewport: Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      final DiagramViewController controller = DiagramViewController();
      addTearDown(controller.dispose);

      // Start at 2x fit (content 800x400, offset (-200, -100)) so every test
      // anchor remains unclamped on both panning axes.
      controller.zoomBy(2.0, inputs);

      for (final Offset anchor in const <Offset>[
        Offset(80, 50),
        Offset(320, 140),
        Offset(130, 170),
      ]) {
        for (final double factor in const <double>[1.25, 0.8]) {
          final DiagramViewGeometry before = inputs.resolve(controller.value);
          final Offset beforeDiagram = (anchor - before.offset) / before.scale;

          controller.zoomBy(factor, inputs, anchor: anchor);
          final DiagramViewGeometry after = inputs.resolve(controller.value);
          final Size afterContent = inputs.natural * after.scale;

          expect(
            after.offset.dx,
            inExclusiveRange(inputs.viewport.width - afterContent.width, 0.0),
            reason: 'unclamped x for anchor $anchor factor $factor',
          );
          expect(
            after.offset.dy,
            inExclusiveRange(inputs.viewport.height - afterContent.height, 0.0),
            reason: 'unclamped y for anchor $anchor factor $factor',
          );

          final Offset afterDiagram = (anchor - after.offset) / after.scale;
          expect(
            (beforeDiagram - afterDiagram).distance,
            lessThan(1e-9),
            reason: 'anchor $anchor factor $factor',
          );
        }
      }
    });

    test(
      'panBy clamps offsets on panning axes and keeps non-panning axes centred',
      () {
        // Mutation that must redden this test: omit offset clamping in panBy or
        // move a non-panning axis off centre.
        const DiagramViewInputs horizontalOnly = DiagramViewInputs(
          natural: Size(1000, 60),
          viewport: Size(400, 200),
          fitHeight: false,
          maxZoom: 4.0,
        );
        final DiagramViewController controller = DiagramViewController();
        addTearDown(controller.dispose);

        // Zoom to 2x fit: scale = 0.8, content = 800x48 (pans X only).
        controller.zoomBy(2.0, horizontalOnly);
        controller.panBy(const Offset(-500, -100), horizontalOnly);
        DiagramViewGeometry geom = horizontalOnly.resolve(controller.value);
        expect(geom.pansHorizontally, isTrue);
        expect(geom.pansVertically, isFalse);
        expect(geom.offset.dx, closeTo(-400.0, 1e-9));
        expect(geom.offset.dy, closeTo((200 - 48) / 2, 1e-9));
        expect(geom.canPanRight, isFalse);
        expect(geom.canPanLeft, isTrue);

        controller.panBy(const Offset(1000, 100), horizontalOnly);
        geom = horizontalOnly.resolve(controller.value);
        expect(geom.offset.dx, closeTo(0.0, 1e-9));
        expect(geom.offset.dy, closeTo((200 - 48) / 2, 1e-9));
        expect(geom.canPanLeft, isFalse);
        expect(geom.canPanRight, isTrue);

        const DiagramViewInputs twoAxis = DiagramViewInputs(
          natural: Size(1200, 600),
          viewport: Size(400, 200),
          fitHeight: false,
          maxZoom: 4.0,
        );
        controller.reset();
        controller.zoomBy(2.0, twoAxis);
        controller.panBy(const Offset(-1000, -1000), twoAxis);
        geom = twoAxis.resolve(controller.value);
        expect(geom.offset.dx, closeTo(-400.0, 1e-9));
        expect(geom.offset.dy, closeTo(-200.0, 1e-9));
        expect(geom.canPanRight, isFalse);
        expect(geom.canPanDown, isFalse);

        controller.panBy(const Offset(1000, 1000), twoAxis);
        geom = twoAxis.resolve(controller.value);
        expect(geom.offset.dx, closeTo(0.0, 1e-9));
        expect(geom.offset.dy, closeTo(0.0, 1e-9));
        expect(geom.canPanLeft, isFalse);
        expect(geom.canPanUp, isFalse);
      },
    );

    test('clamped no-ops emit zero listener notifications', () {
      // Mutation that must redden this test: unconditionally assign value or
      // call notifyListeners when the resolved geometry does not change.
      const DiagramViewInputs inputs = DiagramViewInputs(
        natural: Size(1200, 600),
        viewport: Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      final DiagramViewController controller = DiagramViewController();
      addTearDown(controller.dispose);

      int notifications = 0;
      controller.addListener(() {
        notifications++;
      });

      controller.zoomBy(0.5, inputs);
      controller.panBy(const Offset(-48, -48), inputs);
      controller.reset();
      expect(notifications, 0);

      controller.zoomBy(100.0, inputs);
      expect(notifications, 1);
      notifications = 0;

      controller.zoomBy(2.0, inputs);
      expect(notifications, 0);

      controller.panBy(const Offset(-10000, -10000), inputs);
      expect(notifications, 1);
      notifications = 0;

      controller.panBy(const Offset(-48, 0), inputs);
      controller.panBy(const Offset(0, -48), inputs);
      expect(notifications, 0);

      controller.zoomBy(0, inputs);
      controller.zoomBy(-1, inputs);
      controller.zoomBy(double.nan, inputs);
      controller.zoomBy(
        1.25,
        const DiagramViewInputs(
          natural: Size.zero,
          viewport: Size(400, 200),
          fitHeight: false,
          maxZoom: 4.0,
        ),
      );
      expect(notifications, 0);
    });

    test(
      'viewport resize preserves focus when zoomed and follows fit at zoom 1',
      () {
        // Mutation that must redden this test: store absolute pixel offsets in
        // state instead of relative (zoom, focus).
        const DiagramViewInputs narrow = DiagramViewInputs(
          natural: Size(1200, 600),
          viewport: Size(400, 200),
          fitHeight: false,
          maxZoom: 4.0,
        );
        const DiagramViewInputs wide = DiagramViewInputs(
          natural: Size(1200, 600),
          viewport: Size(800, 400),
          fitHeight: false,
          maxZoom: 4.0,
        );
        final DiagramViewController controller = DiagramViewController();
        addTearDown(controller.dispose);

        final DiagramViewGeometry wideAtFit = wide.resolve(controller.value);
        expect(wideAtFit.scale, closeTo(800 / 1200, 1e-12));
        expect(wideAtFit.offset.dx, closeTo(0.0, 1e-9));
        expect(wideAtFit.offset.dy, closeTo(0.0, 1e-9));

        controller.zoomBy(2.0, narrow);
        controller.panBy(const Offset(-100, -50), narrow);
        final Offset savedFocus = controller.value.focus;
        final double savedZoom = controller.value.zoom;

        final DiagramViewGeometry wideZoomed = wide.resolve(controller.value);
        expect(controller.value.focus, savedFocus);
        expect(controller.value.zoom, savedZoom);
        expect(wideZoomed.scale, closeTo((800 / 1200) * savedZoom, 1e-12));
        final Offset centredDiagramPoint =
            (Offset(wide.viewport.width / 2, wide.viewport.height / 2) -
                wideZoomed.offset) /
            wideZoomed.scale;
        expect(centredDiagramPoint.dx, closeTo(savedFocus.dx * 1200, 1e-9));
        expect(centredDiagramPoint.dy, closeTo(savedFocus.dy * 600, 1e-9));
      },
    );

    test('DiagramViewInputs with fitHeight fits both width and height', () {
      // Mutation that must redden this test: ignore fitHeight in
      // DiagramViewInputs.resolve.
      const DiagramViewInputs inputs = DiagramViewInputs(
        natural: Size(400, 800),
        viewport: Size(600, 200),
        fitHeight: true,
        maxZoom: 4.0,
      );
      final DiagramViewGeometry geom = inputs.resolve(DiagramViewState.fit);
      expect(geom.fit, closeTo(0.25, 1e-12));
      expect(geom.scale, closeTo(0.25, 1e-12));
      expect(geom.offset.dx, closeTo((600 - 100) / 2, 1e-9));
      expect(geom.offset.dy, closeTo(0.0, 1e-9));
    });

    test(
      'zoomBy at fit keeps panned state while zoom down from above snaps',
      () {
        // Mutation that must redden this test: reset a panned state to
        // DiagramViewState.fit inside the zero-scale-delta branch, or omit the
        // separate snap when zooming out from above fit down to fit.
        const DiagramViewInputs tallAtFit = DiagramViewInputs(
          natural: Size(400, 1000),
          viewport: Size(400, 200),
          fitHeight: false,
          maxZoom: 4.0,
        );
        final DiagramViewController controller = DiagramViewController();
        addTearDown(controller.dispose);

        int notifications = 0;
        controller.addListener(() {
          notifications++;
        });

        expect(tallAtFit.resolve(controller.value).pansVertically, isTrue);
        controller.panBy(const Offset(0, -100), tallAtFit);
        expect(controller.value.focus.dy, isNot(closeTo(0.5, 1e-6)));
        final DiagramViewState pannedAtFit = controller.value;

        notifications = 0;
        controller.zoomBy(0.8, tallAtFit);
        expect(controller.value, same(pannedAtFit));
        expect(notifications, 0);

        controller.zoomBy(1.1, tallAtFit);
        controller.panBy(const Offset(-10, -50), tallAtFit);
        expect(controller.value, isNot(DiagramViewState.fit));

        notifications = 0;
        controller.zoomBy(0.8, tallAtFit);
        expect(controller.value, DiagramViewState.fit);
        expect(notifications, 1);
      },
    );

    test('zoomBy ignores non-finite anchors with zero notifications', () {
      // Mutation that must redden this test: delete the non-finite anchor
      // guard in DiagramViewController.zoomBy.
      const DiagramViewInputs inputs = DiagramViewInputs(
        natural: Size(1200, 600),
        viewport: Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      final DiagramViewController controller = DiagramViewController();
      addTearDown(controller.dispose);

      controller.zoomBy(2.0, inputs);
      final DiagramViewState before = controller.value;

      int notifications = 0;
      controller.addListener(() {
        notifications++;
      });

      controller.zoomBy(1.25, inputs, anchor: const Offset(double.nan, 10));
      controller.zoomBy(
        1.25,
        inputs,
        anchor: const Offset(10, double.infinity),
      );
      controller.zoomBy(
        1.25,
        inputs,
        anchor: const Offset(double.negativeInfinity, 10),
      );

      expect(controller.value, same(before));
      expect(notifications, 0);
      expect(controller.value.focus.dx.isFinite, isTrue);
      expect(controller.value.focus.dy.isFinite, isTrue);
    });

    test('DiagramViewInputs compares by value and hashes all fields', () {
      // Mutation that must redden this test: omit any of natural, viewport,
      // fitHeight, or maxZoom from DiagramViewInputs.operator ==.
      // ignore: prefer_const_constructors
      final DiagramViewInputs base = DiagramViewInputs(
        natural: const Size(1200, 600),
        viewport: const Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      // ignore: prefer_const_constructors
      final DiagramViewInputs equal = DiagramViewInputs(
        natural: const Size(1200, 600),
        viewport: const Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      expect(identical(base, equal), isFalse);
      expect(base, equals(equal));
      expect(base.hashCode, equal.hashCode);
      expect(
        base,
        isNot(
          const DiagramViewInputs(
            natural: Size(1000, 600),
            viewport: Size(400, 200),
            fitHeight: false,
            maxZoom: 4.0,
          ),
        ),
      );
      expect(
        base,
        isNot(
          const DiagramViewInputs(
            natural: Size(1200, 600),
            viewport: Size(500, 200),
            fitHeight: false,
            maxZoom: 4.0,
          ),
        ),
      );
      expect(
        base,
        isNot(
          const DiagramViewInputs(
            natural: Size(1200, 600),
            viewport: Size(400, 200),
            fitHeight: true,
            maxZoom: 4.0,
          ),
        ),
      );
      expect(
        base,
        isNot(
          const DiagramViewInputs(
            natural: Size(1200, 600),
            viewport: Size(400, 200),
            fitHeight: false,
            maxZoom: 8.0,
          ),
        ),
      );
    });

    test('zoomBy clamps edge-anchor offsets without opening gaps', () {
      // Mutation that must redden this test: remove .clamp(w - cw, 0.0) or
      // .clamp(h - ch, 0.0) when deriving focus in DiagramViewController.zoomBy.
      const DiagramViewInputs inputs = DiagramViewInputs(
        natural: Size(200, 100),
        viewport: Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      final DiagramViewController controller = DiagramViewController();
      addTearDown(controller.dispose);

      // At fit (scale 1, centred at (100, 50)), zooming 3x about (20, 10)
      // produces an unclamped offset of (+260, +130) that would open gaps at
      // the left and top edges.
      controller.zoomBy(3.0, inputs, anchor: const Offset(20, 10));
      DiagramViewGeometry geom = inputs.resolve(controller.value);
      Size content = inputs.natural * geom.scale;
      expect(
        geom.offset.dx,
        inInclusiveRange(inputs.viewport.width - content.width, 0.0),
      );
      expect(
        geom.offset.dy,
        inInclusiveRange(inputs.viewport.height - content.height, 0.0),
      );
      expect(geom.offset.dx, closeTo(0.0, 1e-9));
      expect(geom.offset.dy, closeTo(0.0, 1e-9));
      expect(controller.value.focus.dx, closeTo(1 / 3, 1e-9));
      expect(controller.value.focus.dy, closeTo(1 / 3, 1e-9));

      // Zooming 3x about (380, 190) produces an unclamped offset of
      // (-460, -230) past the right and bottom bounds (-200, -100).
      controller.reset();
      controller.zoomBy(3.0, inputs, anchor: const Offset(380, 190));
      geom = inputs.resolve(controller.value);
      content = inputs.natural * geom.scale;
      expect(
        geom.offset.dx,
        inInclusiveRange(inputs.viewport.width - content.width, 0.0),
      );
      expect(
        geom.offset.dy,
        inInclusiveRange(inputs.viewport.height - content.height, 0.0),
      );
      expect(geom.offset.dx, closeTo(-200.0, 1e-9));
      expect(geom.offset.dy, closeTo(-100.0, 1e-9));
      expect(controller.value.focus.dx, closeTo(2 / 3, 1e-9));
      expect(controller.value.focus.dy, closeTo(2 / 3, 1e-9));
    });

    test('zoomBy keeps anchor focus on a non-panning axis', () {
      // Mutation that must redden this test: hard-code the non-panning focus
      // component to 0.5 in DiagramViewController.zoomBy.
      const DiagramViewInputs horizontalOnly = DiagramViewInputs(
        natural: Size(1000, 60),
        viewport: Size(400, 200),
        fitHeight: false,
        maxZoom: 4.0,
      );
      final DiagramViewController controller = DiagramViewController();
      addTearDown(controller.dispose);

      controller.zoomBy(2.0, horizontalOnly);
      final DiagramViewGeometry beforeH = horizontalOnly.resolve(
        controller.value,
      );
      const Offset anchorH = Offset(150.0, 88.0);
      final double beforeDiagramX =
          (anchorH.dx - beforeH.offset.dx) / beforeH.scale;

      controller.zoomBy(1.25, horizontalOnly, anchor: anchorH);
      final DiagramViewGeometry afterH = horizontalOnly.resolve(
        controller.value,
      );
      expect(afterH.pansHorizontally, isTrue);
      expect(afterH.pansVertically, isFalse);
      expect(controller.value.focus.dy, closeTo(0.25, 1e-9));
      final double afterDiagramX =
          (anchorH.dx - afterH.offset.dx) / afterH.scale;
      expect((beforeDiagramX - afterDiagramX).abs(), lessThan(1e-9));

      const DiagramViewInputs verticalOnly = DiagramViewInputs(
        natural: Size(60, 1000),
        viewport: Size(200, 400),
        fitHeight: true,
        maxZoom: 4.0,
      );
      controller.reset();
      controller.zoomBy(2.0, verticalOnly);
      final DiagramViewGeometry beforeV = verticalOnly.resolve(
        controller.value,
      );
      const Offset anchorV = Offset(112.0, 150.0);
      final double beforeDiagramY =
          (anchorV.dy - beforeV.offset.dy) / beforeV.scale;

      controller.zoomBy(1.25, verticalOnly, anchor: anchorV);
      final DiagramViewGeometry afterV = verticalOnly.resolve(controller.value);
      expect(afterV.pansHorizontally, isFalse);
      expect(afterV.pansVertically, isTrue);
      expect(controller.value.focus.dx, closeTo(0.75, 1e-9));
      final double afterDiagramY =
          (anchorV.dy - afterV.offset.dy) / afterV.scale;
      expect((beforeDiagramY - afterDiagramY).abs(), lessThan(1e-9));
    });
  });

  group('controls layout', () {
    test('picks full 3x3 pad vs compact row at the exact thresholds', () {
      // Mutation that must redden this test: use 2 * offset + T + P instead of
      // 3 * offset + T + P for the full-layout height threshold, or misorder
      // cells in the 3x3 pad.
      final DiagramControlMetrics metrics = DiagramControlMetrics.fromChrome(
        const MarkdownChromeMetrics(),
      );
      expect(metrics.size, 28.0);
      expect(metrics.gap, 2.0);
      expect(metrics.offset, 8.0);
      expect(metrics.paddingHorizontal, 4.0);
      expect(metrics.paddingVertical, 3.0);
      expect(metrics.borderWidth, 1.0);
      expect(
        DiagramControlMetrics.fromChrome(
          const MarkdownChromeMetrics(cardBorderWidth: 0.0),
        ).borderWidth,
        0.0,
      );

      // Default metrics: T = 36, P = 96, PW = 98;
      // height threshold = 3*8 + 36 + 96 = 156, width threshold = 2*8 + 98 = 114.
      final DiagramControlsLayout full = resolveDiagramControls(
        card: const Size(420, 156),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(full.isCompact, isFalse);
      expect(full.hasPad, isTrue);
      expect(full.toolbarControls, const <DiagramControlKind>[
        DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);
      expect(full.padRows, const <List<DiagramControlKind?>>[
        <DiagramControlKind?>[
          DiagramControlKind.zoomIn,
          DiagramControlKind.panUp,
          DiagramControlKind.zoomOut,
        ],
        <DiagramControlKind?>[
          DiagramControlKind.panLeft,
          DiagramControlKind.reset,
          DiagramControlKind.panRight,
        ],
        <DiagramControlKind?>[null, DiagramControlKind.panDown, null],
      ]);

      final DiagramControlsLayout atMinWidth = resolveDiagramControls(
        card: const Size(114, 156),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(atMinWidth.isCompact, isFalse);
      expect(atMinWidth.hasPad, isTrue);

      final DiagramControlsLayout belowMinWidth = resolveDiagramControls(
        card: const Size(113, 156),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(belowMinWidth.isCompact, isTrue);
      expect(belowMinWidth.hasPad, isFalse);

      final DiagramControlsLayout compact = resolveDiagramControls(
        card: const Size(420, 155),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(compact.isCompact, isTrue);
      expect(compact.hasPad, isFalse);
      expect(compact.padRows, isEmpty);
      expect(compact.toolbarControls, const <DiagramControlKind>[
        DiagramControlKind.zoomOut,
        DiagramControlKind.zoomIn,
        DiagramControlKind.reset,
        DiagramControlKind.panLeft,
        DiagramControlKind.panUp,
        DiagramControlKind.panDown,
        DiagramControlKind.panRight,
        DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);
    });

    test('compact row drops arrows first, then zoom and reset, keeping expand and copy', () {
      // Mutation that must redden this test: drop zoom before arrows, drop
      // Copy or Expand at narrow widths, include Expand when expandOffered is
      // false, or emit a pad when padOffered is false.
      final DiagramControlMetrics metrics = DiagramControlMetrics.fromChrome(
        const MarkdownChromeMetrics(),
      );

      final DiagramControlsLayout w420 = resolveDiagramControls(
        card: const Size(420, 155),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(w420.toolbarControls, const <DiagramControlKind>[
        DiagramControlKind.zoomOut,
        DiagramControlKind.zoomIn,
        DiagramControlKind.reset,
        DiagramControlKind.panLeft,
        DiagramControlKind.panUp,
        DiagramControlKind.panDown,
        DiagramControlKind.panRight,
        DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);

      final DiagramControlsLayout w200 = resolveDiagramControls(
        card: const Size(200, 155),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(w200.isCompact, isTrue);
      expect(w200.toolbarControls, const <DiagramControlKind>[
        DiagramControlKind.zoomOut,
        DiagramControlKind.zoomIn,
        DiagramControlKind.reset,
        DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);

      final DiagramControlsLayout w120 = resolveDiagramControls(
        card: const Size(120, 155),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(w120.isCompact, isTrue);
      expect(w120.toolbarControls, const <DiagramControlKind>[
        DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);

      final DiagramControlsLayout w60 = resolveDiagramControls(
        card: const Size(60, 155),
        metrics: metrics,
        padOffered: true,
        expandOffered: true,
      );
      expect(w60.isCompact, isTrue);
      expect(w60.toolbarControls, const <DiagramControlKind>[
        DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);

      for (final Size card in const <Size>[
        Size(420, 156),
        Size(420, 155),
        Size(200, 155),
        Size(60, 155),
      ]) {
        final DiagramControlsLayout noExpand = resolveDiagramControls(
          card: card,
          metrics: metrics,
          padOffered: true,
          expandOffered: false,
        );
        expect(
          noExpand.toolbarControls,
          isNot(contains(DiagramControlKind.expand)),
          reason: 'no expand at $card',
        );
        expect(
          noExpand.toolbarControls.last,
          DiagramControlKind.copy,
          reason: 'copy remains last at $card',
        );
      }

      for (final Size card in const <Size>[Size(420, 200), Size(420, 100)]) {
        final DiagramControlsLayout noPad = resolveDiagramControls(
          card: card,
          metrics: metrics,
          padOffered: false,
          expandOffered: true,
        );
        expect(noPad.isCompact, isFalse);
        expect(noPad.hasPad, isFalse);
        expect(noPad.padRows, isEmpty);
        expect(noPad.toolbarControls, const <DiagramControlKind>[
          DiagramControlKind.expand,
          DiagramControlKind.copy,
        ]);
      }
    });

    test(
      'DiagramControlMetrics compares by value and hashes all six fields',
      () {
        // Mutation that must redden this test: omit any of the six fields from
        // DiagramControlMetrics.operator ==.
        // ignore: prefer_const_constructors
        final DiagramControlMetrics base = DiagramControlMetrics(
          size: 28.0,
          gap: 2.0,
          offset: 8.0,
          paddingHorizontal: 4.0,
          paddingVertical: 3.0,
          borderWidth: 1.0,
        );
        // ignore: prefer_const_constructors
        final DiagramControlMetrics equal = DiagramControlMetrics(
          size: 28.0,
          gap: 2.0,
          offset: 8.0,
          paddingHorizontal: 4.0,
          paddingVertical: 3.0,
          borderWidth: 1.0,
        );
        expect(identical(base, equal), isFalse);
        expect(base, equals(equal));
        expect(base.hashCode, equal.hashCode);
        expect(
          base,
          isNot(
            const DiagramControlMetrics(
              size: 32.0,
              gap: 2.0,
              offset: 8.0,
              paddingHorizontal: 4.0,
              paddingVertical: 3.0,
              borderWidth: 1.0,
            ),
          ),
        );
        expect(
          base,
          isNot(
            const DiagramControlMetrics(
              size: 28.0,
              gap: 4.0,
              offset: 8.0,
              paddingHorizontal: 4.0,
              paddingVertical: 3.0,
              borderWidth: 1.0,
            ),
          ),
        );
        expect(
          base,
          isNot(
            const DiagramControlMetrics(
              size: 28.0,
              gap: 2.0,
              offset: 12.0,
              paddingHorizontal: 4.0,
              paddingVertical: 3.0,
              borderWidth: 1.0,
            ),
          ),
        );
        expect(
          base,
          isNot(
            const DiagramControlMetrics(
              size: 28.0,
              gap: 2.0,
              offset: 8.0,
              paddingHorizontal: 6.0,
              paddingVertical: 3.0,
              borderWidth: 1.0,
            ),
          ),
        );
        expect(
          base,
          isNot(
            const DiagramControlMetrics(
              size: 28.0,
              gap: 2.0,
              offset: 8.0,
              paddingHorizontal: 4.0,
              paddingVertical: 5.0,
              borderWidth: 1.0,
            ),
          ),
        );
        expect(
          base,
          isNot(
            const DiagramControlMetrics(
              size: 28.0,
              gap: 2.0,
              offset: 8.0,
              paddingHorizontal: 4.0,
              paddingVertical: 3.0,
              borderWidth: 0.0,
            ),
          ),
        );
      },
    );
  });

  group('glyph painter', () {
    test('paints every glyph kind with non-empty strokes in color and updates shouldRepaint', () {
      // Mutation that must redden this test: leave any DiagramGlyph branch
      // unpainted, hard-code stroke colour, or return false from
      // shouldRepaint when glyph or colour changes.
      const Color strokeColor = Color(0xFF1E40AF);
      for (final double side in const <double>[28.0, 32.0]) {
        for (final DiagramGlyph glyph in DiagramGlyph.values) {
          final DiagramGlyphPainter painter = DiagramGlyphPainter(
            glyph: glyph,
            color: strokeColor,
            controlSize: side,
          );
          final TestRecordingCanvas canvas = TestRecordingCanvas();
          painter.paint(canvas, Size.square(side));
          final List<RecordedInvocation> drawCalls = canvas.invocations
              .where(
                (RecordedInvocation call) =>
                    call.invocation.memberName == #drawLine ||
                    call.invocation.memberName == #drawPath ||
                    call.invocation.memberName == #drawRRect,
              )
              .toList();
          expect(drawCalls, isNotEmpty, reason: '$glyph at $side');
          for (final RecordedInvocation call in drawCalls) {
            final Paint paint =
                call.invocation.positionalArguments.last as Paint;
            expect(
              paint.color,
              isSameColorAs(strokeColor),
              reason: '$glyph at $side colour',
            );
            expect(paint.style, PaintingStyle.stroke);
            expect(paint.strokeWidth, greaterThan(0));
          }
        }
      }

      for (final DiagramControlKind kind in DiagramControlKind.values) {
        expect(DiagramGlyph.values, contains(kind.glyph));
      }

      final TestRecordingCanvas zeroCanvas = TestRecordingCanvas();
      const DiagramGlyphPainter(
        glyph: DiagramGlyph.plus,
        color: strokeColor,
        controlSize: 0.0,
      ).paint(zeroCanvas, const Size.square(28.0));
      expect(zeroCanvas.invocations, isEmpty);

      const DiagramGlyphPainter base = DiagramGlyphPainter(
        glyph: DiagramGlyph.plus,
        color: strokeColor,
        controlSize: 28.0,
      );
      expect(
        base.shouldRepaint(
          const DiagramGlyphPainter(
            glyph: DiagramGlyph.plus,
            color: strokeColor,
            controlSize: 28.0,
          ),
        ),
        isFalse,
      );
      expect(
        base.shouldRepaint(
          const DiagramGlyphPainter(
            glyph: DiagramGlyph.minus,
            color: strokeColor,
            controlSize: 28.0,
          ),
        ),
        isTrue,
      );
      expect(
        base.shouldRepaint(
          const DiagramGlyphPainter(
            glyph: DiagramGlyph.plus,
            color: Color(0xFFDC2626),
            controlSize: 28.0,
          ),
        ),
        isTrue,
      );
      expect(
        base.shouldRepaint(
          const DiagramGlyphPainter(
            glyph: DiagramGlyph.plus,
            color: strokeColor,
            controlSize: 32.0,
          ),
        ),
        isTrue,
      );
    });

    test('painting on zero-size or non-finite canvas draws nothing', () {
      // Mutation that must redden this test: remove the empty-canvas guard
      // in DiagramGlyphPainter.paint so a zero-size or non-finite paint
      // reaches a draw call or throws.
      const Color strokeColor = Color(0xFF1E40AF);
      const List<Size> emptySizes = <Size>[
        Size.zero,
        Size(0.0, 28.0),
        Size(28.0, 0.0),
        Size(double.nan, 28.0),
        Size(28.0, double.nan),
        Size(double.infinity, 28.0),
        Size(double.infinity, double.infinity),
      ];
      for (final double? controlSize in const <double?>[28.0, null]) {
        for (final DiagramGlyph glyph in const <DiagramGlyph>[
          DiagramGlyph.plus,
          DiagramGlyph.reset,
        ]) {
          final DiagramGlyphPainter painter = DiagramGlyphPainter(
            glyph: glyph,
            color: strokeColor,
            controlSize: controlSize,
          );
          for (final Size size in emptySizes) {
            final TestRecordingCanvas canvas = TestRecordingCanvas();
            painter.paint(canvas, size);
            expect(
              canvas.invocations,
              isEmpty,
              reason: '$glyph controlSize=$controlSize size=$size',
            );
          }
        }
      }
    });
  });

  group('interactive action', () {
    testWidgets(
      'skipTraversal skips the action on Tab and toggling it to false through a rebuild makes Tab stop on it',
      (WidgetTester tester) async {
        // Mutations that must redden this test: pass skipTraversal: false
        // always (fails the first Tab assertion); or omit copying
        // skipTraversal onto the FocusNode in didUpdateWidget (fails the
        // toggled Tab assertion).
        final FocusNode firstNode = FocusNode(debugLabel: 'first');
        final FocusNode lastNode = FocusNode(debugLabel: 'last');
        final ValueNotifier<bool> skipAction = ValueNotifier<bool>(true);
        addTearDown(firstNode.dispose);
        addTearDown(lastNode.dispose);
        addTearDown(skipAction.dispose);

        int activations = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: skipAction,
                builder: (BuildContext context, bool skip, Widget? _) {
                  return Column(
                    children: <Widget>[
                      Focus(
                        focusNode: firstNode,
                        child: const SizedBox(width: 40, height: 20),
                      ),
                      MarkdownInteractiveAction(
                        onActivate: () {
                          activations++;
                        },
                        semanticLabel: 'Viewer control',
                        focusBorderColor: const Color(0xFF2563EB),
                        skipTraversal: skip,
                        child: const SizedBox(width: 40, height: 20),
                      ),
                      Focus(
                        focusNode: lastNode,
                        child: const SizedBox(width: 40, height: 20),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        firstNode.requestFocus();
        await tester.pump();
        expect(firstNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(firstNode.hasPrimaryFocus, isFalse);
        expect(lastNode.hasPrimaryFocus, isTrue);

        // Toggle skipTraversal from true to false on the same State via
        // didUpdateWidget.
        skipAction.value = false;
        await tester.pump();

        firstNode.requestFocus();
        await tester.pump();
        expect(firstNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(firstNode.hasPrimaryFocus, isFalse);
        expect(lastNode.hasPrimaryFocus, isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(activations, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(lastNode.hasPrimaryFocus, isTrue);
      },
    );
  });

  group('inline viewer', () {
    String flatFlowchart(int nodes) =>
        'flowchart LR\n  ${List<String>.generate(nodes, (int i) => 'N$i').join(' --> ')}\n';

    String tallWideFlowchart() {
      final StringBuffer buf = StringBuffer('flowchart LR\n');
      for (int row = 0; row < 5; row++) {
        final String chain = List<String>.generate(
          6,
          (int col) => 'R${row}C$col[Row $row Node $col]',
        ).join(' --> ');
        buf.writeln('  $chain');
      }
      return buf.toString();
    }

    String expectedLabelFor(
      String source, [
      MarkdownThemeData theme = const MarkdownThemeData.light(),
    ]) {
      final BuiltInMermaidSuccess result =
          BuiltInMermaidCache.instance.renderSync(
            source,
            deriveMermaidTheme(theme),
          ) as BuiltInMermaidSuccess;
      return result.semanticsLabel;
    }

    bool hasFocusInside(WidgetTester tester, Finder finder) {
      final FocusNode? primary = FocusManager.instance.primaryFocus;
      if (primary == null || primary.context == null) {
        return false;
      }
      final Element target = tester.element(finder);
      if (primary.context == target) {
        return true;
      }
      bool found = false;
      primary.context!.visitAncestorElements((Element ancestor) {
        if (ancestor == target) {
          found = true;
          return false;
        }
        return true;
      });
      return found;
    }

    List<String> customActionLabels(SemanticsData data) {
      final List<int>? ids = data.customSemanticsActionIds;
      if (ids == null) {
        return const <String>[];
      }
      return <String>[
        for (final int id in ids)
          if (CustomSemanticsAction.getAction(id)?.label case final String l) l,
      ];
    }

    Future<TestGesture> hoverDiagram(
      WidgetTester tester, {
      TestGesture? mouse,
    }) async {
      final TestGesture activeMouse =
          mouse ??
          await tester.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
      if (mouse == null) {
        addTearDown(activeMouse.removePointer);
        await activeMouse.addPointer(location: Offset.zero);
        await tester.pump();
      } else {
        await activeMouse.moveTo(Offset.zero);
        await tester.pump();
      }
      final Rect cardRect = tester.getRect(find.byType(BuiltInMermaidDiagram));
      await activeMouse.moveTo(
        Offset(cardRect.left + 20.0, cardRect.center.dy),
      );
      await tester.pump();
      return activeMouse;
    }

    testWidgets(
      'zoom and pan apply paint-only viewport transform without laying out the card or viewport',
      (WidgetTester tester) async {
        // Mutation that must redden this test: resize the graphic's SizedBox
        // on zoom or omit RenderMarkdownDiagramViewport.applyPaintTransform.
        tester.view.physicalSize = const Size(420, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String source = flatFlowchart(20);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView('```mermaid\n$source```\n')),
          ),
        );
        await tester.pumpAndSettle();

        final RenderMarkdownDiagramCardSizing sizing = tester
            .renderObject<RenderMarkdownDiagramCardSizing>(
              find.byType(MarkdownDiagramCardSizing),
            );
        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final RenderBox graphic = tester.renderObject<RenderBox>(
          find.byType(VectorGraphic),
        );

        final Size initialCardSize = sizing.size;
        final Size initialViewSize = tester.getSize(find.byType(MarkdownView));
        final int initialSizingLayouts = sizing.debugLayoutCount;
        final int initialViewportLayouts = viewport.debugLayoutCount;
        final double fit = viewport.geometry.fit;

        await hoverDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();

        final Offset offsetAfterZoom = viewport.geometry.offset;
        expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));

        await tester.tap(find.bySemanticsLabel('Pan right'));
        await tester.pump();

        final DiagramViewGeometry geometry = viewport.geometry;
        expect(geometry.scale, closeTo(fit * 1.25, 1e-9));
        expect(geometry.offset.dx, closeTo(offsetAfterZoom.dx - 48.0, 1e-9));
        expect(sizing.size, initialCardSize);
        expect(tester.getSize(find.byType(MarkdownView)), initialViewSize);
        expect(sizing.debugLayoutCount, initialSizingLayouts);
        expect(viewport.debugLayoutCount, initialViewportLayouts);

        final Matrix4 expected = Matrix4.translationValues(
          geometry.offset.dx,
          geometry.offset.dy,
          0,
        )..scaleByDouble(geometry.scale, geometry.scale, 1, 1);
        expect(
          graphic.getTransformTo(viewport),
          matrixMoreOrLessEquals(expected),
        );

        final TestRecordingCanvas canvas = TestRecordingCanvas();
        viewport.paint(TestRecordingPaintingContext(canvas), Offset.zero);
        final Matrix4 painted = Matrix4.identity();
        for (final RecordedInvocation call in canvas.invocations) {
          final Invocation invocation = call.invocation;
          if (invocation.memberName == #transform) {
            painted.multiply(
              Matrix4.fromFloat64List(
                invocation.positionalArguments.single as Float64List,
              ),
            );
          } else if (invocation.memberName != #save &&
              invocation.memberName != #clipRect) {
            break;
          }
        }
        final Offset viewportOrigin = viewport.localToGlobal(Offset.zero);
        for (final Offset point in <Offset>[
          Offset.zero,
          Offset(graphic.size.width * 0.5, graphic.size.height * 0.5),
          graphic.size.bottomRight(Offset.zero),
        ]) {
          final Offset paintedPoint = MatrixUtils.transformPoint(
            painted,
            point,
          );
          final Offset mapped = graphic.localToGlobal(point) - viewportOrigin;
          expect(mapped.dx, moreOrLessEquals(paintedPoint.dx, epsilon: 0.5));
          expect(mapped.dy, moreOrLessEquals(paintedPoint.dy, epsilon: 0.5));
        }
      },
    );

    testWidgets(
      'keyboard zoom, reset, arrows, modified pass-through, Enter expand, and Tab order skipping pad controls',
      (WidgetTester tester) async {
        // Mutations that must redden this test: leave pad buttons in Tab
        // traversal; match zoom keys with SingleActivator instead of
        // CharacterActivator; pass zoomed arrows through at a bound; consume
        // Ctrl+= or Meta+= before host Shortcuts.
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        try {
          final ScrollController sc = ScrollController();
          final FocusNode beforeNode = FocusNode(debugLabel: 'before');
          final FocusNode afterNode = FocusNode(debugLabel: 'after');
          addTearDown(sc.dispose);
          addTearDown(beforeNode.dispose);
          addTearDown(afterNode.dispose);

          final List<LogicalKeyboardKey> outerKeys = <LogicalKeyboardKey>[];
          int ctrlEqualCount = 0;
          int metaEqualCount = 0;
          int expandCount = 0;

          final String source = flatFlowchart(20);
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: TargetPlatform.macOS),
              home: Scaffold(
                body: Shortcuts(
                  shortcuts: const <ShortcutActivator, Intent>{
                    SingleActivator(LogicalKeyboardKey.equal, control: true):
                        _HostCtrlEqualIntent(),
                    SingleActivator(LogicalKeyboardKey.equal, meta: true):
                        _HostMetaEqualIntent(),
                    SingleActivator(LogicalKeyboardKey.arrowDown): ScrollIntent(
                      direction: AxisDirection.down,
                    ),
                  },
                  child: Actions(
                    actions: <Type, Action<Intent>>{
                      _HostCtrlEqualIntent:
                          CallbackAction<_HostCtrlEqualIntent>(
                            onInvoke: (_HostCtrlEqualIntent _) {
                              ctrlEqualCount++;
                              return null;
                            },
                          ),
                      _HostMetaEqualIntent:
                          CallbackAction<_HostMetaEqualIntent>(
                            onInvoke: (_HostMetaEqualIntent _) {
                              metaEqualCount++;
                              return null;
                            },
                          ),
                    },
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (FocusNode node, KeyEvent event) {
                        if (event is KeyDownEvent) {
                          outerKeys.add(event.logicalKey);
                        }
                        return KeyEventResult.ignored;
                      },
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: 420.0,
                          height: 360.0,
                          child: PrimaryScrollController(
                            controller: sc,
                            child: SingleChildScrollView(
                              primary: true,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Focus(
                                    focusNode: beforeNode,
                                    child: const SizedBox(
                                      width: 40,
                                      height: 20,
                                    ),
                                  ),
                                  MarkdownView(
                                    '```mermaid\n$source```\n',
                                    scrollable: false,
                                    selectable: false,
                                    delegates: MarkdownBuilderDelegates(
                                      onTapMermaid:
                                          (
                                            BuildContext ctx,
                                            MarkdownMermaidDiagram d,
                                          ) {
                                            expandCount++;
                                          },
                                    ),
                                  ),
                                  Focus(
                                    focusNode: afterNode,
                                    child: const SizedBox(
                                      width: 40,
                                      height: 20,
                                    ),
                                  ),
                                  const SizedBox(height: 1200.0),
                                ],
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
          await tester.pumpAndSettle();

          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          final double fit = viewport.geometry.fit;

          beforeNode.requestFocus();
          await tester.pump();
          expect(beforeNode.hasPrimaryFocus, isTrue);

          // Tab from preceding control focuses the diagram.
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
            isTrue,
          );
          expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

          // At fit, ArrowDown reaches the enclosing Scrollable.
          outerKeys.clear();
          expect(sc.offset, 0.0);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(outerKeys, contains(LogicalKeyboardKey.arrowDown));
          expect(sc.offset, greaterThan(0.0));
          sc.jumpTo(0.0);
          await tester.pump();

          // '+', Shift+'=' producing '+', '=', '-', and '0' act.
          await tester.sendKeyEvent(
            LogicalKeyboardKey.add,
            physicalKey: PhysicalKeyboardKey.equal,
          );
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));

          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(
            LogicalKeyboardKey.add,
            physicalKey: PhysicalKeyboardKey.equal,
          );
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit * 1.25 * 1.25, 1e-9));

          await tester.sendKeyEvent(LogicalKeyboardKey.equal);
          await tester.pump();
          expect(
            viewport.geometry.scale,
            closeTo(fit * 1.25 * 1.25 * 1.25, 1e-9),
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.minus);
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit * 1.25 * 1.25, 1e-9));

          await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit, 1e-9));

          // Zoom in once: ArrowRight pans by 48, Shift+ArrowRight is ignored,
          // and ArrowRight at the right bound is still consumed.
          await tester.sendKeyEvent(
            LogicalKeyboardKey.add,
            physicalKey: PhysicalKeyboardKey.equal,
          );
          await tester.pump();
          final double dxBeforePan = viewport.geometry.offset.dx;

          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(
            viewport.geometry.offset.dx,
            closeTo(dxBeforePan - 48.0, 1e-9),
          );

          final double dxBeforeShift = viewport.geometry.offset.dx;
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(viewport.geometry.offset.dx, closeTo(dxBeforeShift, 1e-9));

          for (int i = 0; i < 10 && viewport.geometry.canPanRight; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
          }
          expect(viewport.geometry.canPanRight, isFalse);
          outerKeys.clear();
          final double scrollAtBound = sc.offset;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(outerKeys, isNot(contains(LogicalKeyboardKey.arrowRight)));
          expect(sc.offset, scrollAtBound);

          // Ctrl+= and Meta+= pass through to ancestor Shortcuts.
          final double scaleBeforeHostShortcuts = viewport.geometry.scale;
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.equal);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump();
          expect(ctrlEqualCount, 1);
          expect(viewport.geometry.scale, scaleBeforeHostShortcuts);

          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.equal);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pump();
          expect(metaEqualCount, 1);
          expect(viewport.geometry.scale, scaleBeforeHostShortcuts);

          // Enter on focused diagram activates expand.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(expandCount, 1);

          // Tab order: before -> diagram -> Expand -> Copy -> after (skipping
          // all 7 pad buttons).
          beforeNode.requestFocus();
          await tester.pump();

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
            isTrue,
          );
          expect(
            hasFocusInside(tester, find.bySemanticsLabel('Expand diagram')),
            isFalse,
          );
          expect(
            hasFocusInside(
              tester,
              find.bySemanticsLabel('Copy Mermaid source'),
            ),
            isFalse,
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            hasFocusInside(tester, find.bySemanticsLabel('Expand diagram')),
            isTrue,
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            hasFocusInside(
              tester,
              find.bySemanticsLabel('Copy Mermaid source'),
            ),
            isTrue,
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(afterNode.hasPrimaryFocus, isTrue);
        } finally {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'disabled controls report Semantics isEnabled false at fit and at maxScale',
      (WidgetTester tester) async {
        // Mutation that must redden this test: omit enabled: onActivate != null
        // on MarkdownInteractiveAction Semantics.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final String source = flatFlowchart(10);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView('```mermaid\n$source```\n'),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await hoverDiagram(tester);

          Tristate enabledOf(String label) => tester
              .getSemantics(find.bySemanticsLabel(label))
              .getSemanticsData()
              .flagsCollection
              .isEnabled;

          expect(enabledOf('Zoom in'), Tristate.isTrue);
          expect(enabledOf('Zoom out'), Tristate.isFalse);
          expect(enabledOf('Reset view'), Tristate.isFalse);
          expect(enabledOf('Pan up'), Tristate.isFalse);
          expect(enabledOf('Pan down'), Tristate.isFalse);
          expect(enabledOf('Pan left'), Tristate.isFalse);
          expect(enabledOf('Pan right'), Tristate.isFalse);

          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          for (int i = 0; i < 30 && viewport.geometry.canZoomIn; i++) {
            await tester.tap(find.bySemanticsLabel('Zoom in'));
            await tester.pump();
          }
          expect(viewport.geometry.canZoomIn, isFalse);
          expect(enabledOf('Zoom in'), Tristate.isFalse);
          expect(enabledOf('Zoom out'), Tristate.isTrue);
          expect(enabledOf('Reset view'), Tristate.isTrue);
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'card semantics expose zoom percentage, increase/decrease, zoomed scroll actions, and first-frame custom actions',
      (WidgetTester tester) async {
        // Mutations that must redden this test: invert onScrollLeft and
        // onScrollRight; format zoom percentage against natural size instead of
        // fit; expose Expand diagram custom action only when hovered.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (MethodCall call) async => null,
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
          });

          final String source = flatFlowchart(20);
          final String label = expectedLabelFor(source);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView('```mermaid\n$source```\n'),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Frame 1 at fit (no hover, no focus).
          SemanticsNode semNode = tester.getSemantics(
            find.bySemanticsLabel(label),
          );
          SemanticsData data = semNode.getSemanticsData();
          expect(data.label, label);
          expect(data.value, '100%');
          expect(data.increasedValue, '125%');
          expect(data.decreasedValue, isEmpty);
          expect(data.hasAction(SemanticsAction.increase), isTrue);
          expect(data.hasAction(SemanticsAction.decrease), isFalse);
          expect(data.hasAction(SemanticsAction.scrollLeft), isFalse);
          expect(data.hasAction(SemanticsAction.scrollRight), isFalse);
          expect(data.hasAction(SemanticsAction.scrollUp), isFalse);
          expect(data.hasAction(SemanticsAction.scrollDown), isFalse);
          expect(
            customActionLabels(data),
            containsAll(<String>['Expand diagram', 'Copy Mermaid source']),
          );
          expect(customActionLabels(data), isNot(contains('Reset view')));

          // Invoke SemanticsAction.increase.
          semNode.owner!.performAction(semNode.id, SemanticsAction.increase);
          await tester.pump();

          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          data = semNode.getSemanticsData();
          expect(data.value, '125%');
          expect(data.decreasedValue, '100%');
          expect(data.hasAction(SemanticsAction.decrease), isTrue);
          expect(data.hasAction(SemanticsAction.scrollLeft), isTrue);
          expect(customActionLabels(data), contains('Reset view'));

          // Invoke SemanticsAction.scrollLeft -> reveals right part (dx - 48).
          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          final double dxBefore = viewport.geometry.offset.dx;
          semNode.owner!.performAction(semNode.id, SemanticsAction.scrollLeft);
          await tester.pump();
          expect(viewport.geometry.offset.dx, closeTo(dxBefore - 48.0, 1e-9));

          // Control button labels on hover and Copied transition.
          await hoverDiagram(tester);
          expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

          await tester.tap(find.bySemanticsLabel('Copy Mermaid source'));
          await tester.pump();
          expect(find.bySemanticsLabel('Copied'), findsOneWidget);
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'controls appear on hover, focus, and touch tap under a bare host with global pointer route active only while touch-revealed',
      (WidgetTester tester) async {
        // Mutations that must redden this test: build controls eagerly at rest;
        // use TapRegion without TapRegionSurface under a bare host; register
        // the global pointer route while hidden.
        final String source = flatFlowchart(10);

        // MaterialApp hover + focus visibility.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 400.0,
                child: MarkdownView('```mermaid\n$source```\n'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
        final TestGesture mouse = await hoverDiagram(tester);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

        await mouse.moveTo(const Offset(410.0, 390.0));
        await tester.pump();
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);

        for (
          int i = 0;
          i < 3 && !hasFocusInside(tester, find.byType(BuiltInMermaidDiagram));
          i++
        ) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

        // Bare Directionality + MediaQuery host (no WidgetsApp) on iOS.
        tester.view.physicalSize = const Size(500.0, 800.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          final FocusNode outsideFocus = FocusNode(debugLabel: 'outside');
          addTearDown(outsideFocus.dispose);
          final MarkdownDocument doc = MarkdownEngine().parse(
            '```mermaid\n$source```\n',
          );
          final CodeBlockNode codeNode = doc.blocks.single as CodeBlockNode;

          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(size: Size(420.0, 800.0)),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 420.0,
                    height: 800.0,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        BuiltInMermaidDiagram(
                          node: codeNode,
                          theme: const MarkdownThemeData.light(),
                        ),
                        const SizedBox(height: 100.0),
                        Focus(
                          focusNode: outsideFocus,
                          child: const SizedBox(width: 40.0, height: 40.0),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final State diagramState = tester.state(
            find.byType(BuiltInMermaidDiagram),
          );
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);

          // Touch tap reveals controls and mounts the global pointer route.
          await tester.tap(find.byType(BuiltInMermaidDiagram));
          await tester.pump();
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isTrue);

          // Outside pointer-down hides controls and removes the global route.
          await tester.tapAt(const Offset(10.0, 700.0));
          await tester.pump();
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);

          // Touch tap reveals again; moving focus out of the card hides and
          // detaches the global route.
          await tester.tap(find.byType(BuiltInMermaidDiagram));
          await tester.pump();
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isTrue);

          final Focus diagramFocus = tester.widget<Focus>(
            find
                .descendant(
                  of: find.byType(BuiltInMermaidDiagram),
                  matching: find.byWidgetPredicate(
                    (Widget w) => w is Focus && w.canRequestFocus,
                  ),
                )
                .first,
          );
          diagramFocus.focusNode!.requestFocus();
          await tester.pump();
          outsideFocus.requestFocus();
          await tester.pump();
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'diagramViewer: false with onTapMermaid keeps Tab stop, Expand/Copy toolbar, and Enter activation with no pad or zoom keys',
      (WidgetTester tester) async {
        // Mutation that must redden this test: gate card Focus on
        // diagramViewer alone instead of diagramViewer || onTapMermaid != null.
        final FocusNode beforeNode = FocusNode(debugLabel: 'before');
        final FocusNode afterNode = FocusNode(debugLabel: 'after');
        addTearDown(beforeNode.dispose);
        addTearDown(afterNode.dispose);

        int callbackCount = 0;
        final String source = flatFlowchart(10);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 400.0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Focus(
                      focusNode: beforeNode,
                      child: const SizedBox(width: 40, height: 20),
                    ),
                    MarkdownView(
                      '```mermaid\n$source```\n',
                      scrollable: false,
                      selectable: false,
                      renderOptions: const MarkdownRenderOptions(
                        diagramViewer: false,
                      ),
                      delegates: MarkdownBuilderDelegates(
                        onTapMermaid:
                            (BuildContext ctx, MarkdownMermaidDiagram d) {
                              callbackCount++;
                            },
                      ),
                    ),
                    Focus(
                      focusNode: afterNode,
                      child: const SizedBox(width: 40, height: 20),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final double fit = viewport.geometry.fit;

        beforeNode.requestFocus();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
        expect(find.bySemanticsLabel('Zoom in'), findsNothing);

        // '+' does not zoom when diagramViewer is false.
        await tester.sendKeyEvent(
          LogicalKeyboardKey.add,
          physicalKey: PhysicalKeyboardKey.equal,
        );
        await tester.pump();
        expect(viewport.geometry.scale, closeTo(fit, 1e-9));

        // Enter on focused diagram calls onTapMermaid.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(callbackCount, 1);

        // Tab continues to Expand -> Copy -> afterNode.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          hasFocusInside(tester, find.bySemanticsLabel('Expand diagram')),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          hasFocusInside(tester, find.bySemanticsLabel('Copy Mermaid source')),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(afterNode.hasPrimaryFocus, isTrue);
      },
    );

    testWidgets(
      'mouse drag pans zoomed diagram with grab/grabbing cursors without selecting text while touch and wheel scroll the page',
      (WidgetTester tester) async {
        // Mutations that must redden this test: mount pan recognizer at fit;
        // accept touch events on the pan recognizer; claim wheel inline; keep
        // basic cursor while zoomed.
        final ScrollController sc = ScrollController();
        addTearDown(sc.dispose);
        SelectedContent? selection;
        final String source = flatFlowchart(20);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 360.0,
                child: SelectionArea(
                  onSelectionChanged: (SelectedContent? content) {
                    selection = content;
                  },
                  child: SingleChildScrollView(
                    controller: sc,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const SizedBox(height: 120.0),
                        const Text('Prose above diagram'),
                        MarkdownView(
                          '```mermaid\n$source```\n',
                          scrollable: false,
                          selectable: false,
                        ),
                        const Text('Prose below diagram'),
                        const SizedBox(height: 1200.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final State diagramState = tester.state(
          find.byType(BuiltInMermaidDiagram),
        );
        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        expect(debugDiagramHasPanRecognizer(diagramState), isFalse);

        final TestGesture mouse = await hoverDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();
        expect(debugDiagramHasPanRecognizer(diagramState), isTrue);

        final Rect cardRect = tester.getRect(
          find.byType(BuiltInMermaidDiagram),
        );
        final Offset dragStart = Offset(
          cardRect.left + 96.0,
          cardRect.center.dy,
        );
        await mouse.moveTo(dragStart);
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.grab,
        );

        final double dxBeforeDrag = viewport.geometry.offset.dx;
        await mouse.down(dragStart);
        await tester.pump();
        await mouse.moveBy(const Offset(-36.0, 0.0));
        await tester.pump();

        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.grabbing,
        );
        expect(viewport.geometry.offset.dx, lessThan(dxBeforeDrag));
        expect(selection?.plainText ?? '', isEmpty);

        await mouse.up();
        await tester.pump();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.grab,
        );

        // Touch drag scrolls outer Scrollable without panning the diagram.
        final Offset offsetBeforeTouch = viewport.geometry.offset;
        final double scrollBeforeTouch = sc.offset;
        await tester.dragFrom(dragStart, const Offset(0.0, -120.0));
        await tester.pumpAndSettle();
        expect(sc.offset, greaterThan(scrollBeforeTouch));
        expect(viewport.geometry.offset, offsetBeforeTouch);

        // PointerScrollEvent wheel scrolls outer Scrollable without panning.
        sc.jumpTo(0.0);
        await tester.pump();
        final Offset offsetBeforeWheel = viewport.geometry.offset;
        final double scrollBeforeWheel = sc.offset;
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: dragStart,
            scrollDelta: const Offset(0.0, 120.0),
          ),
        );
        await tester.pumpAndSettle();
        expect(sc.offset, greaterThan(scrollBeforeWheel));
        expect(viewport.geometry.offset, offsetBeforeWheel);
      },
    );

    testWidgets(
      'bare host without a Navigator omits Expand diagram from controls, semantics, and keys while pad and zoom keys work',
      (WidgetTester tester) async {
        // Mutation that must redden this test: offer Expand unconditionally
        // when diagramViewer is true without checking root Navigator presence.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final String source = flatFlowchart(10);
          final String label = expectedLabelFor(source);
          final MarkdownDocument doc = MarkdownEngine().parse(
            '```mermaid\n$source```\n',
          );
          final CodeBlockNode codeNode = doc.blocks.single as CodeBlockNode;

          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(size: Size(420.0, 400.0)),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 420.0,
                    child: BuiltInMermaidDiagram(
                      node: codeNode,
                      theme: const MarkdownThemeData.light(),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final SemanticsData semData = tester
              .getSemantics(find.bySemanticsLabel(label))
              .getSemanticsData();
          expect(
            customActionLabels(semData),
            isNot(contains('Expand diagram')),
          );
          expect(customActionLabels(semData), contains('Copy Mermaid source'));

          await hoverDiagram(tester);
          expect(find.bySemanticsLabel('Expand diagram'), findsNothing);
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
          expect(find.bySemanticsLabel('Zoom in'), findsOneWidget);

          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          final double fit = viewport.geometry.fit;
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));

          final Focus diagramFocus = tester.widget<Focus>(
            find
                .descendant(
                  of: find.byType(BuiltInMermaidDiagram),
                  matching: find.byWidgetPredicate(
                    (Widget w) => w is Focus && w.canRequestFocus,
                  ),
                )
                .first,
          );
          diagramFocus.focusNode!.requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pump();
          expect(tester.takeException(), isNull);

          await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit, 1e-9));

          await tester.sendKeyEvent(
            LogicalKeyboardKey.add,
            physicalKey: PhysicalKeyboardKey.equal,
          );
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'zoom state survives sibling edits and theme switches, and resets on source change or virtualized scroll-out',
      (WidgetTester tester) async {
        // Mutations that must redden this test: reset controller on every
        // didUpdateWidget; key BuiltInMermaidDiagram on theme brightness.
        final String sourceA = flatFlowchart(10);
        final String sourceB = flatFlowchart(12);
        String siblingText = 'First sibling paragraph.';
        String mermaidSource = sourceA;
        MarkdownThemeData theme = const MarkdownThemeData.light();
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return SizedBox(
                    width: 420.0,
                    height: 400.0,
                    child: MarkdownView(
                      '$siblingText\n\n```mermaid\n$mermaidSource```\n',
                      theme: theme,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final TestGesture mouse = await hoverDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();

        RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final double zoomedScale = viewport.geometry.scale;
        expect(zoomedScale, greaterThan(viewport.geometry.fit));

        // Sibling edit preserves zoomed scale.
        setHostState(() {
          siblingText = 'Edited sibling paragraph.';
        });
        await tester.pumpAndSettle();
        viewport = tester.renderObject<RenderMarkdownDiagramViewport>(
          find.byType(MarkdownDiagramViewport),
        );
        expect(viewport.geometry.scale, closeTo(zoomedScale, 1e-9));

        // Light -> dark theme switch preserves zoomed scale.
        setHostState(() {
          theme = const MarkdownThemeData.dark();
        });
        await tester.pumpAndSettle();
        viewport = tester.renderObject<RenderMarkdownDiagramViewport>(
          find.byType(MarkdownDiagramViewport),
        );
        expect(viewport.geometry.scale, closeTo(zoomedScale, 1e-9));

        // Diagram source edit resets to fit.
        setHostState(() {
          mermaidSource = sourceB;
        });
        await tester.pumpAndSettle();
        viewport = tester.renderObject<RenderMarkdownDiagramViewport>(
          find.byType(MarkdownDiagramViewport),
        );
        expect(viewport.geometry.scale, closeTo(viewport.geometry.fit, 1e-9));

        // Virtualized scroll-out disposes state and remounts at fit.
        final ScrollController sc = ScrollController();
        addTearDown(sc.dispose);
        final String filler = List<String>.generate(
          80,
          (int i) => 'Paragraph $i with enough text to occupy vertical space.',
        ).join('\n\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 300.0,
                child: MarkdownView(
                  '```mermaid\n$sourceA```\n\n$filler',
                  scrollController: sc,
                  cacheExtent: 100.0,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverDiagram(tester, mouse: mouse);
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();
        viewport = tester.renderObject<RenderMarkdownDiagramViewport>(
          find.byType(MarkdownDiagramViewport),
        );
        expect(viewport.geometry.scale, greaterThan(viewport.geometry.fit));

        sc.jumpTo(sc.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.byType(BuiltInMermaidDiagram), findsNothing);

        sc.jumpTo(0.0);
        await tester.pumpAndSettle();
        viewport = tester.renderObject<RenderMarkdownDiagramViewport>(
          find.byType(MarkdownDiagramViewport),
        );
        expect(viewport.geometry.scale, closeTo(viewport.geometry.fit, 1e-9));
      },
    );

    testWidgets(
      'RTL places toolbar and pad at the left corners while keeping physical pad arrow order and physical pan directions',
      (WidgetTester tester) async {
        // Mutations that must redden this test: use Positioned(right:) instead
        // of PositionedDirectional; mirror the 3x3 pad columns in RTL; invert
        // pan direction in RTL.
        tester.view.physicalSize = const Size(1000.0, 700.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String source = tallWideFlowchart();

        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 900.0,
                    height: 600.0,
                    child: MarkdownView('```mermaid\n$source```\n'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverDiagram(tester);

        final Rect cardRect = tester.getRect(
          find.byType(BuiltInMermaidDiagram),
        );
        final Rect expandRect = tester.getRect(
          find.bySemanticsLabel('Expand diagram'),
        );
        final Rect panLeftRect = tester.getRect(
          find.bySemanticsLabel('Pan left'),
        );
        final Rect resetRect = tester.getRect(
          find.bySemanticsLabel('Reset view'),
        );
        final Rect panRightRect = tester.getRect(
          find.bySemanticsLabel('Pan right'),
        );

        // Controls sit near the left (end) edge of the card in RTL.
        expect(expandRect.right, lessThan(cardRect.center.dx));
        expect(panRightRect.right, lessThan(cardRect.center.dx));

        // Physical arrow ordering inside the 3x3 pad.
        expect(panLeftRect.center.dx, lessThan(resetRect.center.dx));
        expect(resetRect.center.dx, lessThan(panRightRect.center.dx));

        // Zoom in twice so both Pan right and Pan left have room.
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();

        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final double dxBeforePanLeft = viewport.geometry.offset.dx;
        await tester.tap(find.bySemanticsLabel('Pan left'));
        await tester.pump();
        expect(
          viewport.geometry.offset.dx,
          closeTo(dxBeforePanLeft + 48.0, 1e-9),
        );

        // ArrowLeft also increases offset.dx to reveal the diagram's left side.
        final Focus diagramFocus = tester.widget<Focus>(
          find
              .descendant(
                of: find.byType(BuiltInMermaidDiagram),
                matching: find.byWidgetPredicate(
                  (Widget w) => w is Focus && w.canRequestFocus,
                ),
              )
              .first,
        );
        diagramFocus.focusNode!.requestFocus();
        await tester.pump();

        final double dxBeforeKeyLeft = viewport.geometry.offset.dx;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(
          viewport.geometry.offset.dx,
          closeTo(dxBeforeKeyLeft + 48.0, 1e-9),
        );
      },
    );

    testWidgets(
      'control glyphs use foreground, muted, and accent theme colours and cardBorderWidth 0 draws zero control border',
      (WidgetTester tester) async {
        // Mutations that must redden this test: hard-code glyph colours; build
        // control borders with Border.all instead of themeBorderAll.
        tester.view.physicalSize = const Size(1000.0, 700.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (MethodCall call) async => null,
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        const Color customFg = Color(0xFF123456);
        const Color customMuted = Color(0xFF789ABC);
        const Color customAccent = Color(0xFFE11D48);
        final MarkdownThemeData customTheme = const MarkdownThemeData.light()
            .copyWith(
              foreground: customFg,
              muted: customMuted,
              accent: customAccent,
              chromeMetrics: const MarkdownChromeMetrics(cardBorderWidth: 0.0),
            );

        final String source = tallWideFlowchart();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 900.0,
                height: 600.0,
                child: MarkdownView(
                  '```mermaid\n$source```\n',
                  theme: customTheme,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverDiagram(tester);

        DiagramGlyphPainter painterOf(String label) {
          final CustomPaint paint = tester.widget<CustomPaint>(
            find.descendant(
              of: find.bySemanticsLabel(label),
              matching: find.byType(CustomPaint),
            ),
          );
          return paint.painter! as DiagramGlyphPainter;
        }

        expect(painterOf('Zoom in').color, isSameColorAs(customFg));
        expect(painterOf('Zoom out').color, isSameColorAs(customMuted));
        expect(painterOf('Copy Mermaid source').color, isSameColorAs(customFg));

        await tester.tap(find.bySemanticsLabel('Copy Mermaid source'));
        await tester.pump();
        expect(painterOf('Copied').color, isSameColorAs(customAccent));
        expect(painterOf('Copied').glyph, DiagramGlyph.check);

        final Iterable<DecoratedBox> chromeBoxes = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(PositionedDirectional),
                matching: find.byType(DecoratedBox),
              ),
            );
        expect(chromeBoxes, isNotEmpty);
        int chromeBorderCount = 0;
        for (final DecoratedBox box in chromeBoxes) {
          final Decoration decoration = box.decoration;
          if (decoration is BoxDecoration && decoration.border != null) {
            chromeBorderCount++;
            final BoxBorder border = decoration.border!;
            expect(border.top, BorderSide.none);
            expect(border.bottom, BorderSide.none);
            if (border is Border) {
              expect(border.left, BorderSide.none);
              expect(border.right, BorderSide.none);
            }
          }
        }
        expect(chromeBorderCount, 2);
      },
    );

    testWidgets(
      'streaming unclosed Mermaid fence shows preview without viewport or controls and mounts at fit once closed',
      (WidgetTester tester) async {
        // Mutation that must redden this test: mount MarkdownDiagramViewport
        // or viewer controls on an unclosed streamed Mermaid fence.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final StreamingMarkdownController stream =
              StreamingMarkdownController(options: const MarkdownOptions());
          addTearDown(stream.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: MarkdownView.streaming(controller: stream)),
            ),
          );

          stream.append('```mermaid\nflowchart LR\n  StreamA --> ');
          await tester.pump();

          expect(find.text('Mermaid diagram preview'), findsOneWidget);
          expect(find.byType(MarkdownDiagramViewport), findsNothing);
          expect(find.bySemanticsLabel('Zoom in'), findsNothing);
          expect(find.bySemanticsLabel('Expand diagram'), findsNothing);

          stream.append('StreamB\n```\n');
          await tester.pumpAndSettle();

          expect(find.byType(MarkdownDiagramViewport), findsOneWidget);
          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          expect(viewport.geometry.scale, closeTo(viewport.geometry.fit, 1e-9));

          final String label = expectedLabelFor(
            'flowchart LR\n  StreamA --> StreamB\n',
          );
          final SemanticsData semData = tester
              .getSemantics(find.bySemanticsLabel(label))
              .getSemanticsData();
          expect(semData.value, '100%');
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'resizing from 420 px to 900 px updates pad flags, semantics, cursor, and keyboard pan inputs',
      (WidgetTester tester) async {
        // Mutation that must redden this test: compute controls, semantics,
        // or inputs outside the card-level LayoutBuilder.
        tester.view.physicalSize = const Size(1000.0, 700.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          double hostWidth = 420.0;
          late StateSetter setHostState;
          final String source = tallWideFlowchart();
          final String label = expectedLabelFor(source);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) {
                    setHostState = setState;
                    return Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: hostWidth,
                        height: 600.0,
                        child: MarkdownView(
                          '```mermaid\n$source```\n',
                          scrollable: false,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final TestGesture mouse = await hoverDiagram(tester);
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();

          setHostState(() {
            hostWidth = 900.0;
          });
          await tester.pumpAndSettle();

          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          final DiagramViewGeometry geom = viewport.geometry;
          expect(viewport.viewport.width, closeTo(870.0, 0.5));

          final SemanticsData semData = tester
              .getSemantics(find.bySemanticsLabel(label))
              .getSemanticsData();
          final String expectedPct =
              '${((geom.fit > 0 ? geom.scale / geom.fit : 1.0) * 100).round()}%';
          expect(semData.value, expectedPct);
          expect(semData.hasAction(SemanticsAction.increase), geom.canZoomIn);
          expect(
            semData.hasAction(SemanticsAction.scrollLeft),
            geom.canPanRight,
          );
          expect(
            semData.hasAction(SemanticsAction.scrollRight),
            geom.canPanLeft,
          );

          final Tristate panRightEnabled = tester
              .getSemantics(find.bySemanticsLabel('Pan right'))
              .getSemanticsData()
              .flagsCollection
              .isEnabled;
          expect(
            panRightEnabled,
            geom.canPanRight ? Tristate.isTrue : Tristate.isFalse,
          );

          final Rect cardRect = tester.getRect(
            find.byType(BuiltInMermaidDiagram),
          );
          await mouse.moveTo(Offset(cardRect.left + 20.0, cardRect.center.dy));
          await tester.pump();
          expect(
            RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
            (geom.pansHorizontally || geom.pansVertically)
                ? SystemMouseCursors.grab
                : SystemMouseCursors.basic,
          );

          // ArrowRight pans against the 900 px inputs.
          final Focus diagramFocus = tester.widget<Focus>(
            find
                .descendant(
                  of: find.byType(BuiltInMermaidDiagram),
                  matching: find.byWidgetPredicate(
                    (Widget w) => w is Focus && w.canRequestFocus,
                  ),
                )
                .first,
          );
          diagramFocus.focusNode!.requestFocus();
          await tester.pump();

          final double dxBefore = viewport.geometry.offset.dx;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          final double expectedNextDx = math.max(
            viewport.viewport.width - viewport.natural.width * geom.scale,
            dxBefore - 48.0,
          );
          expect(viewport.geometry.offset.dx, closeTo(expectedNextDx, 1e-9));
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'short flowchart uses non-overlapping compact row inside card bounds and flat 25-node chain keeps controlRowMinHeight',
      (WidgetTester tester) async {
        // Mutations that must redden this test: always use full layout so pad
        // overlaps toolbar on short cards; raise minimum height to 180 px.
        const MarkdownChromeMetrics chrome = MarkdownChromeMetrics();
        final double minHeight = controlRowMinHeight(chrome);

        final String shortSource = flatFlowchart(10);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$shortSource```\n',
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Rect shortCardRect = tester.getRect(
          find.byType(BuiltInMermaidDiagram),
        );
        expect(shortCardRect.height, lessThan(156.0));

        final TestGesture mouse = await hoverDiagram(tester);

        const List<String> labels = <String>[
          'Zoom out',
          'Zoom in',
          'Reset view',
          'Pan left',
          'Pan up',
          'Pan down',
          'Pan right',
          'Expand diagram',
          'Copy Mermaid source',
        ];
        final List<Rect> rects = <Rect>[
          for (final String l in labels)
            tester.getRect(find.bySemanticsLabel(l)),
        ];
        for (int i = 0; i < rects.length; i++) {
          expect(rects[i].left, greaterThanOrEqualTo(shortCardRect.left - 0.5));
          expect(rects[i].top, greaterThanOrEqualTo(shortCardRect.top - 0.5));
          expect(rects[i].right, lessThanOrEqualTo(shortCardRect.right + 0.5));
          expect(
            rects[i].bottom,
            lessThanOrEqualTo(shortCardRect.bottom + 0.5),
          );
          expect(rects[i].top, closeTo(rects.first.top, 0.5));
          for (int j = i + 1; j < rects.length; j++) {
            expect(rects[i].overlaps(rects[j]), isFalse);
          }
        }

        // Move pointer off the card before pumping the 25-node diagram so the
        // initial measurement checks the unhovered height.
        await mouse.moveTo(const Offset(415.0, 395.0));
        await tester.pump();

        // 25-node flat flowchart has card.height == controlRowMinHeight (52.0)
        // both unhovered and hovered.
        final String flat25 = flatFlowchart(25);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$flat25```\n',
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.getSize(find.byType(BuiltInMermaidDiagram)).height,
          closeTo(minHeight, 0.5),
        );
        await hoverDiagram(tester, mouse: mouse);
        expect(
          tester.getSize(find.byType(BuiltInMermaidDiagram)).height,
          closeTo(minHeight, 0.5),
        );
      },
    );

    testWidgets(
      'viewport keeps its single RepaintBoundary outside the transform and clips zoomed paints to viewport bounds',
      (WidgetTester tester) async {
        // Mutation that must redden this test: insert a RepaintBoundary inside
        // MarkdownDiagramViewport or omit viewport clipping when zoomed.
        final String flat25 = flatFlowchart(25);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$flat25```\n',
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverDiagram(tester);
        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        for (int i = 0; i < 30 && viewport.geometry.canZoomIn; i++) {
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();
        }
        expect(viewport.geometry.scale, closeTo(4.0, 1e-6));
        expect(viewport.parent, isA<RenderRepaintBoundary>());

        final List<RenderRepaintBoundary> innerBoundaries =
            <RenderRepaintBoundary>[];
        void collectBoundaries(RenderObject node) {
          if (node is RenderRepaintBoundary) {
            innerBoundaries.add(node);
          }
          node.visitChildren(collectBoundaries);
        }

        collectBoundaries(viewport.child!);
        expect(innerBoundaries, isEmpty);

        final TestRecordingCanvas canvas = TestRecordingCanvas();
        viewport.paint(TestRecordingPaintingContext(canvas), Offset.zero);
        final List<Rect> clipRects = <Rect>[
          for (final RecordedInvocation call in canvas.invocations)
            if (call.invocation.memberName == #clipRect)
              call.invocation.positionalArguments.first as Rect,
        ];
        expect(clipRects, contains(Offset.zero & viewport.size));
      },
    );

    testWidgets(
      'hover controls survive parent rebuilds and light/dark theme switches with onTapMermaid null',
      (WidgetTester tester) async {
        // Mutation that must redden this test: clear _isHovered in
        // didUpdateWidget whenever widget.onTapMermaid is null.
        String sibling = 'Initial sibling text.';
        MarkdownThemeData theme = const MarkdownThemeData.light();
        late StateSetter setHostState;
        final String source = flatFlowchart(10);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return SizedBox(
                    width: 420.0,
                    height: 400.0,
                    child: MarkdownView(
                      '$sibling\n\n```mermaid\n$source```\n',
                      theme: theme,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverDiagram(tester);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

        setHostState(() {
          sibling = 'Updated sibling text.';
        });
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);

        setHostState(() {
          theme = const MarkdownThemeData.dark();
        });
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
      },
    );

    testWidgets(
      'full 3x3 pad and toolbar geometry follow cell order, gaps, and custom mermaidControlSize',
      (WidgetTester tester) async {
        // Mutations that must redden this test: swap Zoom in and Zoom out
        // positions; place Copy before Expand; hard-code 28 px control size.
        tester.view.physicalSize = const Size(1000.0, 700.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String source = tallWideFlowchart();

        Future<void> pumpWithSize(double controlSize) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 900.0,
                    height: 600.0,
                    child: MarkdownView(
                      '```mermaid\n$source```\n',
                      scrollable: false,
                      theme: const MarkdownThemeData.light().copyWith(
                        chromeMetrics: MarkdownChromeMetrics(
                          mermaidControlSize: controlSize,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await pumpWithSize(28.0);
        await hoverDiagram(tester);

        Rect rectOf(String label) =>
            tester.getRect(find.bySemanticsLabel(label));

        final Rect expand = rectOf('Expand diagram');
        final Rect copy = rectOf('Copy Mermaid source');
        expect(expand.size, const Size(28.0, 28.0));
        expect(copy.size, const Size(28.0, 28.0));
        expect(copy.left - expand.right, closeTo(2.0, 0.5));
        expect(expand.top, closeTo(copy.top, 0.5));

        final Rect zoomIn = rectOf('Zoom in');
        final Rect panUp = rectOf('Pan up');
        final Rect zoomOut = rectOf('Zoom out');
        final Rect panLeft = rectOf('Pan left');
        final Rect reset = rectOf('Reset view');
        final Rect panRight = rectOf('Pan right');
        final Rect panDown = rectOf('Pan down');

        for (final Rect r in <Rect>[
          zoomIn,
          panUp,
          zoomOut,
          panLeft,
          reset,
          panRight,
          panDown,
        ]) {
          expect(r.size, const Size(28.0, 28.0));
        }

        // Row 0: Zoom in, Pan up, Zoom out.
        expect(panUp.left - zoomIn.right, closeTo(2.0, 0.5));
        expect(zoomOut.left - panUp.right, closeTo(2.0, 0.5));
        expect(zoomIn.top, closeTo(panUp.top, 0.5));
        expect(panUp.top, closeTo(zoomOut.top, 0.5));

        // Row 1: Pan left, Reset view, Pan right.
        expect(reset.left - panLeft.right, closeTo(2.0, 0.5));
        expect(panRight.left - reset.right, closeTo(2.0, 0.5));
        expect(panLeft.top - zoomIn.bottom, closeTo(2.0, 0.5));
        expect(panLeft.top, closeTo(reset.top, 0.5));
        expect(reset.top, closeTo(panRight.top, 0.5));

        // Row 2: empty, Pan down, empty.
        expect(panDown.top - reset.bottom, closeTo(2.0, 0.5));
        expect(panDown.left, closeTo(reset.left, 0.5));

        // Custom mermaidControlSize: 32.0.
        await pumpWithSize(32.0);
        for (final String l in const <String>[
          'Expand diagram',
          'Copy Mermaid source',
          'Zoom in',
          'Pan up',
          'Zoom out',
          'Pan left',
          'Reset view',
          'Pan right',
          'Pan down',
        ]) {
          expect(rectOf(l).size, const Size(32.0, 32.0));
        }
      },
    );

    testWidgets(
      'zoom and pan step arithmetic follows multiplicative zoom, maxScale ceiling, and clamped 48 px pan steps',
      (WidgetTester tester) async {
        // Mutations that must redden this test: additive +0.1 zoom; allowing
        // zoom out below fit; unbounded pan; 100 px pan step.
        final String flat25 = flatFlowchart(25);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$flat25```\n',
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final double fit = viewport.geometry.fit;
        expect(fit, lessThan(0.5));

        await hoverDiagram(tester);

        // Zoom out at fit stays at fit.
        await tester.tap(find.bySemanticsLabel('Zoom out'));
        await tester.pump();
        expect(viewport.geometry.scale, closeTo(fit, 1e-9));

        // One Zoom in multiplies scale by 1.25.
        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();
        expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));

        // One Pan right shifts offset.dx by -48.0.
        final double dxBeforePan = viewport.geometry.offset.dx;
        await tester.tap(find.bySemanticsLabel('Pan right'));
        await tester.pump();
        expect(viewport.geometry.offset.dx, closeTo(dxBeforePan - 48.0, 1e-9));

        // Repeated Pan right clamps at viewport.width - natural.width * scale.
        final double minDx =
            viewport.viewport.width -
            viewport.natural.width * viewport.geometry.scale;
        for (int i = 0; i < 20; i++) {
          await tester.tap(find.bySemanticsLabel('Pan right'));
          await tester.pump();
        }
        expect(viewport.geometry.offset.dx, closeTo(minDx, 1e-6));
        expect(viewport.geometry.canPanRight, isFalse);

        // Repeated Zoom in caps at max(fit, 4.0).
        for (int i = 0; i < 30; i++) {
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();
        }
        expect(viewport.geometry.scale, closeTo(math.max(fit, 4.0), 1e-6));
        expect(viewport.geometry.canZoomIn, isFalse);
      },
    );

    testWidgets(
      'inline Mermaid Copy and fenced code block Copy write identical fencedBlockCopyText',
      (WidgetTester tester) async {
        // Mutation that must redden this test: trim source text in Mermaid
        // Copy while keeping raw literal in code block Copy.
        final List<String?> clipboardWrites = <String?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (MethodCall call) async {
            if (call.method == 'Clipboard.setData') {
              final Map<Object?, Object?>? args =
                  call.arguments as Map<Object?, Object?>?;
              clipboardWrites.add(args?['text'] as String?);
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        const String body = '  flowchart LR\n  CopyA --> CopyB  \n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 500.0,
                child: MarkdownView(
                  '```text\n$body```\n\n```mermaid\n$body```\n',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Copy'));
        await tester.pump();

        await hoverDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Copy Mermaid source'));
        await tester.pump();

        expect(clipboardWrites, hasLength(2));
        expect(clipboardWrites[0], body);
        expect(clipboardWrites[1], clipboardWrites[0]);
      },
    );

    testWidgets(
      'zoomed pan recognizer stays excluded from semantics so only the labelled diagram node exposes scroll or zoom actions',
      (WidgetTester tester) async {
        // Mutation that must redden this test: remove
        // excludeFromSemantics: true from the RawGestureDetector inside
        // _buildSuccessDiagram.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final String source = flatFlowchart(20);
          final String label = expectedLabelFor(source);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$source```\n',
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await hoverDiagram(tester);
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();

          final State diagramState = tester.state(
            find.byType(BuiltInMermaidDiagram),
          );
          expect(debugDiagramHasPanRecognizer(diagramState), isTrue);

          const List<SemanticsAction> scrollOrZoom = <SemanticsAction>[
            SemanticsAction.scrollLeft,
            SemanticsAction.scrollRight,
            SemanticsAction.scrollUp,
            SemanticsAction.scrollDown,
            SemanticsAction.increase,
            SemanticsAction.decrease,
          ];
          final List<SemanticsNode> actionNodes = <SemanticsNode>[];
          void walk(SemanticsNode node) {
            final SemanticsData data = node.getSemanticsData();
            if (scrollOrZoom.any(data.hasAction)) {
              actionNodes.add(node);
            }
            if (data.label.isEmpty) {
              for (final SemanticsAction action in scrollOrZoom) {
                expect(
                  data.hasAction(action),
                  isFalse,
                  reason: 'unlabelled node must not expose $action',
                );
              }
            }
            node.visitChildren((SemanticsNode child) {
              walk(child);
              return true;
            });
          }

          walk(tester.getSemantics(find.byType(BuiltInMermaidDiagram)));
          expect(actionNodes, hasLength(1));
          expect(actionNodes.single.getSemanticsData().label, label);
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'transitioning from a revealed focused diagram to a failure card clears chrome state and detaches the global pointer route',
      (WidgetTester tester) async {
        // Mutations that must redden this test: drop _clearViewerChromeState()
        // from the failure and loading branches; drop
        // _detachGlobalPointerRoute() from _clearViewerChromeState(); drop
        // both _clearViewerChromeState() and the hasPrimaryFocus gate.
        tester.view.physicalSize = const Size(500.0, 800.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        try {
          final String validSource = flatFlowchart(10);
          final MarkdownDocument validDoc = MarkdownEngine().parse(
            '```mermaid\n$validSource```\n',
          );
          final CodeBlockNode validNode =
              validDoc.blocks.single as CodeBlockNode;
          final MarkdownDocument invalidDoc = MarkdownEngine().parse(
            '```mermaid\ninvalid syntax @@@\n```\n',
          );
          final CodeBlockNode invalidNode =
              invalidDoc.blocks.single as CodeBlockNode;

          Widget buildHost(CodeBlockNode node) => MediaQuery(
            data: const MediaQueryData(size: Size(420.0, 800.0)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 420.0,
                  height: 800.0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      BuiltInMermaidDiagram(
                        node: node,
                        theme: const MarkdownThemeData.light(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          int ignorePointerCount() => tester
              .widgetList<IgnorePointer>(
                find.descendant(
                  of: find.byType(BuiltInMermaidDiagram),
                  matching: find.byType(IgnorePointer),
                ),
              )
              .length;

          await tester.pumpWidget(buildHost(validNode));
          await tester.pumpAndSettle();

          final State diagramState = tester.state(
            find.byType(BuiltInMermaidDiagram),
          );
          final int restIgnorePointerCount = ignorePointerCount();
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);
          expect(debugDiagramHasPanRecognizer(diagramState), isFalse);

          // Touch-tap reveals controls and attaches the global pointer route.
          await tester.tap(find.byType(BuiltInMermaidDiagram));
          await tester.pump();
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isTrue);

          // Zoom in so the pan recognizer is active too.
          await tester.tap(find.bySemanticsLabel('Zoom in'));
          await tester.pump();
          expect(debugDiagramHasPanRecognizer(diagramState), isTrue);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isTrue);

          // Focus the diagram so the focus ring IgnorePointer is mounted.
          final Focus diagramFocus = tester.widget<Focus>(
            find
                .descendant(
                  of: find.byType(BuiltInMermaidDiagram),
                  matching: find.byWidgetPredicate(
                    (Widget w) => w is Focus && w.canRequestFocus,
                  ),
                )
                .first,
          );
          diagramFocus.focusNode!.requestFocus();
          await tester.pump();
          expect(ignorePointerCount(), restIgnorePointerCount + 1);

          // Re-pump with invalid Mermaid syntax: fallback card must clear
          // chrome state, global pointer route, and pan recognizer.
          await tester.pumpWidget(buildHost(invalidNode));
          await tester.pumpAndSettle();
          expect(
            identical(
              tester.state(find.byType(BuiltInMermaidDiagram)),
              diagramState,
            ),
            isTrue,
          );
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);
          expect(debugDiagramHasPanRecognizer(diagramState), isFalse);

          // Re-pump the valid node: controls stay hidden at rest and no focus
          // ring IgnorePointer remains.
          await tester.pumpWidget(buildHost(validNode));
          await tester.pumpAndSettle();
          expect(
            identical(
              tester.state(find.byType(BuiltInMermaidDiagram)),
              diagramState,
            ),
            isTrue,
          );
          expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
          expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);
          expect(debugDiagramHasPanRecognizer(diagramState), isFalse);
          expect(ignorePointerCount(), restIgnorePointerCount);
        } finally {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'numpadEnter and space activate onTapMermaid once each when the diagram is focused',
      (WidgetTester tester) async {
        // Mutations that must redden this test: remove
        // LogicalKeyboardKey.numpadEnter or LogicalKeyboardKey.space from
        // _handleDiagramKeyEvent.
        int expandCount = 0;
        final String source = flatFlowchart(10);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 400.0,
                child: MarkdownView(
                  '```mermaid\n$source```\n',
                  scrollable: false,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    onTapMermaid: (BuildContext ctx, MarkdownMermaidDiagram d) {
                      expandCount++;
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Focus diagramFocus = tester.widget<Focus>(
          find
              .descendant(
                of: find.byType(BuiltInMermaidDiagram),
                matching: find.byWidgetPredicate(
                  (Widget w) => w is Focus && w.canRequestFocus,
                ),
              )
              .first,
        );
        diagramFocus.focusNode!.requestFocus();
        await tester.pump();
        expect(diagramFocus.focusNode!.hasPrimaryFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
        await tester.pump();
        expect(expandCount, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(expandCount, 2);
      },
    );

    testWidgets(
      'tall zoomed diagram pans vertically via ArrowUp/ArrowDown, scrollUp/scrollDown semantics actions, and Pan up/Pan down buttons',
      (WidgetTester tester) async {
        // Mutations that must redden this test: invert the sign of the
        // AxisDirection.up delta in _handleDiagramKeyEvent; swap scrollUp and
        // scrollDown in the semantics action map.
        tester.view.physicalSize = const Size(1000.0, 700.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final String source = tallWideFlowchart();
          final String label = expectedLabelFor(source);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 900.0,
                    height: 600.0,
                    child: MarkdownView(
                      '```mermaid\n$source```\n',
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await hoverDiagram(tester);
          for (int i = 0; i < 4; i++) {
            await tester.tap(find.bySemanticsLabel('Zoom in'));
            await tester.pump();
          }

          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          expect(viewport.geometry.pansVertically, isTrue);
          expect(viewport.geometry.canPanUp, isTrue);
          expect(viewport.geometry.canPanDown, isTrue);

          // Focus the diagram and verify ArrowDown (-48) and ArrowUp (+48).
          final Focus diagramFocus = tester.widget<Focus>(
            find
                .descendant(
                  of: find.byType(BuiltInMermaidDiagram),
                  matching: find.byWidgetPredicate(
                    (Widget w) => w is Focus && w.canRequestFocus,
                  ),
                )
                .first,
          );
          diagramFocus.focusNode!.requestFocus();
          await tester.pump();

          final double dyStart = viewport.geometry.offset.dy;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
          expect(viewport.geometry.offset.dy, closeTo(dyStart - 48.0, 1e-9));

          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          expect(viewport.geometry.offset.dy, closeTo(dyStart, 1e-9));

          // Verify SemanticsAction.scrollUp (-48) and scrollDown (+48).
          SemanticsNode semNode = tester.getSemantics(
            find.bySemanticsLabel(label),
          );
          semNode.owner!.performAction(semNode.id, SemanticsAction.scrollUp);
          await tester.pump();
          expect(viewport.geometry.offset.dy, closeTo(dyStart - 48.0, 1e-9));

          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          semNode.owner!.performAction(semNode.id, SemanticsAction.scrollDown);
          await tester.pump();
          expect(viewport.geometry.offset.dy, closeTo(dyStart, 1e-9));

          // Verify Pan down (-48) and Pan up (+48) buttons.
          await tester.tap(find.bySemanticsLabel('Pan down'));
          await tester.pump();
          expect(viewport.geometry.offset.dy, closeTo(dyStart - 48.0, 1e-9));

          await tester.tap(find.bySemanticsLabel('Pan up'));
          await tester.pump();
          expect(viewport.geometry.offset.dy, closeTo(dyStart, 1e-9));
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'SemanticsAction.decrease lowers zoom percentage by one step when zoomed and is a no-op at fit',
      (WidgetTester tester) async {
        // Mutation that must redden this test: make onDecrease call the
        // zoom-in method.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final String source = flatFlowchart(20);
          final String label = expectedLabelFor(source);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$source```\n',
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final RenderMarkdownDiagramViewport viewport = tester
              .renderObject<RenderMarkdownDiagramViewport>(
                find.byType(MarkdownDiagramViewport),
              );
          final double fit = viewport.geometry.fit;

          // At fit, decrease is absent and invoking it does nothing.
          SemanticsNode semNode = tester.getSemantics(
            find.bySemanticsLabel(label),
          );
          expect(semNode.getSemanticsData().value, '100%');
          expect(
            semNode.getSemanticsData().hasAction(SemanticsAction.decrease),
            isFalse,
          );
          semNode.owner!.performAction(semNode.id, SemanticsAction.decrease);
          await tester.pump();
          expect(viewport.geometry.scale, closeTo(fit, 1e-9));
          expect(
            tester
                .getSemantics(find.bySemanticsLabel(label))
                .getSemanticsData()
                .value,
            '100%',
          );

          // Zoom in twice (100% -> 125% -> 156%).
          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          semNode.owner!.performAction(semNode.id, SemanticsAction.increase);
          await tester.pump();
          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          semNode.owner!.performAction(semNode.id, SemanticsAction.increase);
          await tester.pump();

          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          expect(semNode.getSemanticsData().value, '156%');
          expect(
            semNode.getSemanticsData().hasAction(SemanticsAction.decrease),
            isTrue,
          );

          // Decrease lowers by one step (156% -> 125%), then back to 100%.
          semNode.owner!.performAction(semNode.id, SemanticsAction.decrease);
          await tester.pump();
          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          expect(semNode.getSemanticsData().value, '125%');
          expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));

          semNode.owner!.performAction(semNode.id, SemanticsAction.decrease);
          await tester.pump();
          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          expect(semNode.getSemanticsData().value, '100%');
          expect(viewport.geometry.scale, closeTo(fit, 1e-9));
          expect(
            semNode.getSemanticsData().hasAction(SemanticsAction.decrease),
            isFalse,
          );
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'custom Copy Mermaid source and Reset view semantics actions copy verbatim source and reset zoom to 100%',
      (WidgetTester tester) async {
        // Mutations that must redden this test: make the Copy custom action a
        // no-op; make the Reset custom action call zoom-in.
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final List<String?> clipboardWrites = <String?>[];
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (MethodCall call) async {
              if (call.method == 'Clipboard.setData') {
                final Map<Object?, Object?>? args =
                    call.arguments as Map<Object?, Object?>?;
                clipboardWrites.add(args?['text'] as String?);
              }
              return null;
            },
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
          });

          const String body = '  flowchart LR\n  CustomA --> CustomB  \n';
          final String label = expectedLabelFor(body);

          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: MarkdownView(
                    '```mermaid\n$body```\n',
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          int customActionIdFor(SemanticsData data, String actionLabel) {
            final List<int> ids =
                data.customSemanticsActionIds ?? const <int>[];
            return ids.singleWhere(
              (int id) =>
                  CustomSemanticsAction.getAction(id)?.label == actionLabel,
            );
          }

          SemanticsNode semNode = tester.getSemantics(
            find.bySemanticsLabel(label),
          );
          SemanticsData data = semNode.getSemanticsData();
          final int copyId = customActionIdFor(data, 'Copy Mermaid source');
          semNode.owner!.performAction(
            semNode.id,
            SemanticsAction.customAction,
            copyId,
          );
          await tester.pump();
          expect(clipboardWrites, <String?>[body]);

          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          semNode.owner!.performAction(semNode.id, SemanticsAction.increase);
          await tester.pump();

          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          data = semNode.getSemanticsData();
          expect(data.value, '125%');

          final int resetId = customActionIdFor(data, 'Reset view');
          semNode.owner!.performAction(
            semNode.id,
            SemanticsAction.customAction,
            resetId,
          );
          await tester.pump();

          semNode = tester.getSemantics(find.bySemanticsLabel(label));
          data = semNode.getSemanticsData();
          expect(data.value, '100%');
          expect(customActionLabels(data), isNot(contains('Reset view')));
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'RTL compact toolbar anchors to the card left edge where LTR anchors to the right edge',
      (WidgetTester tester) async {
        // Mutation that must redden this test: replace PositionedDirectional
        // with Positioned(right: ...) for the toolbar.
        final String source = flatFlowchart(10);

        Future<void> pumpDirection(TextDirection direction) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: direction,
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 420.0,
                      height: 400.0,
                      child: MarkdownView(
                        '```mermaid\n$source```\n',
                        scrollable: false,
                        selectable: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await pumpDirection(TextDirection.rtl);
        final TestGesture mouse = await hoverDiagram(tester);
        final Rect rtlCard = tester.getRect(find.byType(BuiltInMermaidDiagram));
        expect(rtlCard.height, lessThan(156.0));
        final Offset rtlCopyTopLeft = tester.getTopLeft(
          find.bySemanticsLabel('Copy Mermaid source'),
        );
        // Toolbar sits at end (left in RTL): offset (8) + border (1) + pad (4).
        expect(rtlCopyTopLeft.dx, closeTo(rtlCard.left + 13.0, 1.0));
        expect(
          tester.getTopLeft(find.bySemanticsLabel('Zoom in')).dy,
          closeTo(rtlCopyTopLeft.dy, 0.5),
        );

        await pumpDirection(TextDirection.ltr);
        await hoverDiagram(tester, mouse: mouse);
        final Rect ltrCard = tester.getRect(find.byType(BuiltInMermaidDiagram));
        expect(ltrCard.height, lessThan(156.0));
        final Offset ltrCopyTopLeft = tester.getTopLeft(
          find.bySemanticsLabel('Copy Mermaid source'),
        );
        // Toolbar sits at end (right in LTR): right - (13 + controlSize 28).
        expect(ltrCopyTopLeft.dx, closeTo(ltrCard.right - 41.0, 1.0));
        expect(rtlCopyTopLeft.dx, lessThan(ltrCopyTopLeft.dx));
      },
    );

    testWidgets(
      'didUpdateWidget toggles diagramViewer and onTapMermaid and updates Tab stops and toolbar controls',
      (WidgetTester tester) async {
        // Mutation that must redden this test: delete the
        // _refreshRootNavigator() call guarded by the options comparison in
        // didUpdateWidget.
        final FocusNode beforeNode = FocusNode(debugLabel: 'before');
        final FocusNode afterNode = FocusNode(debugLabel: 'after');
        addTearDown(beforeNode.dispose);
        addTearDown(afterNode.dispose);

        final MarkdownDocument doc = MarkdownEngine().parse(
          '```mermaid\n${flatFlowchart(10)}```\n',
        );
        void onTap(BuildContext ctx, MarkdownMermaidDiagram d) {}

        Future<void> pumpOptions({
          required bool diagramViewer,
          required MarkdownMermaidTapCallback? onTapMermaid,
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 420.0,
                  height: 400.0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Focus(
                        focusNode: beforeNode,
                        child: const SizedBox(width: 40, height: 20),
                      ),
                      MarkdownView.document(
                        document: doc,
                        scrollable: false,
                        selectable: false,
                        renderOptions: MarkdownRenderOptions(
                          diagramViewer: diagramViewer,
                        ),
                        delegates: MarkdownBuilderDelegates(
                          onTapMermaid: onTapMermaid,
                        ),
                      ),
                      Focus(
                        focusNode: afterNode,
                        child: const SizedBox(width: 40, height: 20),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> tabFromBefore() async {
          beforeNode.requestFocus();
          await tester.pump();
          expect(beforeNode.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }

        // Start with diagramViewer: true and non-null onTapMermaid so
        // _hasRootNavigator starts false on initial mount.
        await pumpOptions(diagramViewer: true, onTapMermaid: onTap);
        final State initialState = tester.state(
          find.byType(BuiltInMermaidDiagram),
        );
        await tabFromBefore();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
        expect(find.bySemanticsLabel('Zoom in'), findsOneWidget);

        // Toggle onTapMermaid non-null -> null: root Navigator refresh keeps
        // Expand diagram available.
        await pumpOptions(diagramViewer: true, onTapMermaid: null);
        expect(
          identical(
            tester.state(find.byType(BuiltInMermaidDiagram)),
            initialState,
          ),
          isTrue,
        );
        await tabFromBefore();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
        expect(find.bySemanticsLabel('Zoom in'), findsOneWidget);

        // Toggle diagramViewer true -> false (with onTapMermaid null): static
        // card skips Tab and shows no toolbar.
        await pumpOptions(diagramViewer: false, onTapMermaid: null);
        expect(
          identical(
            tester.state(find.byType(BuiltInMermaidDiagram)),
            initialState,
          ),
          isTrue,
        );
        await tabFromBefore();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isFalse,
        );
        expect(afterNode.hasPrimaryFocus, isTrue);
        expect(find.bySemanticsLabel('Expand diagram'), findsNothing);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsNothing);
        expect(find.bySemanticsLabel('Zoom in'), findsNothing);

        // Toggle diagramViewer false -> true (with onTapMermaid null): Tab
        // stop and full viewer toolbar including Expand return.
        await pumpOptions(diagramViewer: true, onTapMermaid: null);
        expect(
          identical(
            tester.state(find.byType(BuiltInMermaidDiagram)),
            initialState,
          ),
          isTrue,
        );
        await tabFromBefore();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
        expect(find.bySemanticsLabel('Zoom in'), findsOneWidget);

        // Toggle diagramViewer true -> false with onTapMermaid non-null: Tab
        // stop and Expand/Copy remain, Zoom in disappears.
        await pumpOptions(diagramViewer: false, onTapMermaid: onTap);
        expect(
          identical(
            tester.state(find.byType(BuiltInMermaidDiagram)),
            initialState,
          ),
          isTrue,
        );
        await tabFromBefore();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
        expect(find.bySemanticsLabel('Zoom in'), findsNothing);

        // Toggle diagramViewer false -> true with onTapMermaid non-null: Zoom
        // in returns alongside Expand and Copy.
        await pumpOptions(diagramViewer: true, onTapMermaid: onTap);
        expect(
          identical(
            tester.state(find.byType(BuiltInMermaidDiagram)),
            initialState,
          ),
          isTrue,
        );
        await tabFromBefore();
        expect(
          hasFocusInside(tester, find.byType(BuiltInMermaidDiagram)),
          isTrue,
        );
        expect(find.bySemanticsLabel('Expand diagram'), findsOneWidget);
        expect(find.bySemanticsLabel('Copy Mermaid source'), findsOneWidget);
        expect(find.bySemanticsLabel('Zoom in'), findsOneWidget);
      },
    );
  });

  group('shared viewer helpers', () {
    test('diagramNaturalSize scales from 16 px and clamps to 0.75..2.5', () {
      // Mutation that must redden this test: lower the clamp floor from 0.75
      // to 0.5 in diagramNaturalSize.
      const Size base = Size(200.0, 100.0);
      expect(diagramNaturalSize(base, 8.0), const Size(150.0, 75.0));
      expect(diagramNaturalSize(base, 12.0), const Size(150.0, 75.0));
      expect(diagramNaturalSize(base, 16.0), const Size(200.0, 100.0));
      expect(diagramNaturalSize(base, 24.0), const Size(300.0, 150.0));
      expect(diagramNaturalSize(base, 40.0), const Size(500.0, 250.0));
      expect(diagramNaturalSize(base, 64.0), const Size(500.0, 250.0));
    });

    testWidgets(
      'handleDiagramViewKeyEvent handles zoom, reset, and active pan axes and ignores Ctrl, Meta, and Alt',
      (WidgetTester tester) async {
        // Mutation that must redden this test: drop the Control/Meta/Alt guard
        // in handleDiagramViewKeyEvent (and match keys without rejecting those
        // modifiers).
        const MarkdownChromeMetrics chrome = MarkdownChromeMetrics();
        final DiagramViewGeometry horizOnly = resolveDiagramView(
          natural: const Size(400.0, 100.0),
          viewport: const Size(200.0, 100.0),
          fitHeight: false,
          state: const DiagramViewState(zoom: 1.5, focus: Offset(0.5, 0.5)),
          maxZoom: chrome.mermaidMaxZoom,
        );
        final DiagramViewGeometry vertOnly = resolveDiagramView(
          natural: const Size(100.0, 400.0),
          viewport: const Size(200.0, 200.0),
          fitHeight: true,
          state: const DiagramViewState(zoom: 1.5, focus: Offset(0.5, 0.5)),
          maxZoom: chrome.mermaidMaxZoom,
        );
        final DiagramViewGeometry bothAxes = resolveDiagramView(
          natural: const Size(400.0, 400.0),
          viewport: const Size(200.0, 200.0),
          fitHeight: true,
          state: const DiagramViewState(zoom: 2.0, focus: Offset(0.5, 0.5)),
          maxZoom: chrome.mermaidMaxZoom,
        );
        expect(horizOnly.pansHorizontally, isTrue);
        expect(horizOnly.pansVertically, isFalse);
        expect(vertOnly.pansHorizontally, isFalse);
        expect(vertOnly.pansVertically, isTrue);
        expect(bothAxes.pansHorizontally, isTrue);
        expect(bothAxes.pansVertically, isTrue);

        final List<double> zooms = <double>[];
        final List<Offset> pans = <Offset>[];
        int resets = 0;

        KeyEventResult dispatch(KeyEvent event, DiagramViewGeometry? view) {
          return handleDiagramViewKeyEvent(
            event,
            chrome: chrome,
            view: view,
            onZoomBy: zooms.add,
            onReset: () => resets++,
            onPanBy: pans.add,
          );
        }

        const KeyDownEvent plusKey = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.equal,
          logicalKey: LogicalKeyboardKey.add,
          character: '+',
          timeStamp: Duration.zero,
        );
        const KeyDownEvent equalKey = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.equal,
          logicalKey: LogicalKeyboardKey.equal,
          character: '=',
          timeStamp: Duration.zero,
        );
        const KeyDownEvent minusKey = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.minus,
          logicalKey: LogicalKeyboardKey.minus,
          character: '-',
          timeStamp: Duration.zero,
        );
        const KeyDownEvent zeroKey = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.digit0,
          logicalKey: LogicalKeyboardKey.digit0,
          character: '0',
          timeStamp: Duration.zero,
        );
        const KeyDownEvent arrowLeft = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowLeft,
          logicalKey: LogicalKeyboardKey.arrowLeft,
          timeStamp: Duration.zero,
        );
        const KeyDownEvent arrowRight = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowRight,
          logicalKey: LogicalKeyboardKey.arrowRight,
          timeStamp: Duration.zero,
        );
        const KeyDownEvent arrowUp = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowUp,
          logicalKey: LogicalKeyboardKey.arrowUp,
          timeStamp: Duration.zero,
        );
        const KeyDownEvent arrowDown = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        );

        expect(dispatch(plusKey, bothAxes), KeyEventResult.handled);
        expect(dispatch(equalKey, bothAxes), KeyEventResult.handled);
        expect(dispatch(minusKey, bothAxes), KeyEventResult.handled);
        expect(dispatch(zeroKey, bothAxes), KeyEventResult.handled);
        expect(zooms, <double>[
          chrome.mermaidZoomStep,
          chrome.mermaidZoomStep,
          1.0 / chrome.mermaidZoomStep,
        ]);
        expect(resets, 1);

        // Unmodified arrows handle only the axes that pan.
        expect(dispatch(arrowLeft, horizOnly), KeyEventResult.handled);
        expect(dispatch(arrowRight, horizOnly), KeyEventResult.handled);
        expect(dispatch(arrowUp, horizOnly), KeyEventResult.ignored);
        expect(dispatch(arrowDown, horizOnly), KeyEventResult.ignored);
        expect(pans, <Offset>[
          Offset(chrome.scrollbarKeyboardStep, 0.0),
          Offset(-chrome.scrollbarKeyboardStep, 0.0),
        ]);

        pans.clear();
        expect(dispatch(arrowUp, vertOnly), KeyEventResult.handled);
        expect(dispatch(arrowDown, vertOnly), KeyEventResult.handled);
        expect(dispatch(arrowLeft, vertOnly), KeyEventResult.ignored);
        expect(dispatch(arrowRight, vertOnly), KeyEventResult.ignored);
        expect(pans, <Offset>[
          Offset(0.0, chrome.scrollbarKeyboardStep),
          Offset(0.0, -chrome.scrollbarKeyboardStep),
        ]);

        // Shift+arrow is ignored while Shift+'+' still zooms in.
        zooms.clear();
        pans.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        try {
          expect(dispatch(arrowRight, bothAxes), KeyEventResult.ignored);
          expect(dispatch(plusKey, bothAxes), KeyEventResult.handled);
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        expect(pans, isEmpty);
        expect(zooms, <double>[chrome.mermaidZoomStep]);

        // Control, Meta, and Alt modifiers cause every viewer key to be ignored.
        for (final LogicalKeyboardKey modifier in const <LogicalKeyboardKey>[
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.metaLeft,
          LogicalKeyboardKey.altLeft,
        ]) {
          zooms.clear();
          pans.clear();
          resets = 0;
          await tester.sendKeyDownEvent(modifier);
          try {
            for (final KeyDownEvent event in const <KeyDownEvent>[
              plusKey,
              equalKey,
              minusKey,
              zeroKey,
              arrowRight,
              arrowDown,
            ]) {
              expect(
                dispatch(event, bothAxes),
                KeyEventResult.ignored,
                reason: 'expected ignored for $event with $modifier held',
              );
            }
          } finally {
            await tester.sendKeyUpEvent(modifier);
          }
          expect(zooms, isEmpty);
          expect(pans, isEmpty);
          expect(resets, 0);
        }
      },
    );

    test('resolveDiagramZoomSemantics clamps steps and omits unavailable directions', () {
      const MarkdownChromeMetrics chrome = MarkdownChromeMetrics();
      const DiagramViewInputs inputs = DiagramViewInputs(
        natural: Size(400.0, 200.0),
        viewport: Size(200.0, 200.0),
        fitHeight: false,
        maxZoom: 4.0,
      );

      final DiagramZoomSemantics atFit = resolveDiagramZoomSemantics(
        inputs.resolve(DiagramViewState.fit),
        chrome,
      );
      expect(atFit.value, '100%');
      expect(atFit.increasedValue, '125%');
      expect(atFit.decreasedValue, isNull);

      final DiagramZoomSemantics midZoom = resolveDiagramZoomSemantics(
        inputs.resolve(
          const DiagramViewState(zoom: 2.0, focus: Offset(0.5, 0.5)),
        ),
        chrome,
      );
      expect(midZoom.value, '200%');
      expect(midZoom.increasedValue, '250%');
      expect(midZoom.decreasedValue, '160%');

      final DiagramZoomSemantics nearFit = resolveDiagramZoomSemantics(
        inputs.resolve(
          const DiagramViewState(zoom: 1.1, focus: Offset(0.5, 0.5)),
        ),
        chrome,
      );
      expect(nearFit.decreasedValue, '100%');

      final DiagramZoomSemantics nearMax = resolveDiagramZoomSemantics(
        inputs.resolve(
          const DiagramViewState(zoom: 7.5, focus: Offset(0.5, 0.5)),
        ),
        chrome,
      );
      expect(nearMax.increasedValue, '800%');

      final DiagramZoomSemantics atMax = resolveDiagramZoomSemantics(
        inputs.resolve(
          const DiagramViewState(zoom: 8.0, focus: Offset(0.5, 0.5)),
        ),
        chrome,
      );
      expect(atMax.value, '800%');
      expect(atMax.increasedValue, isNull);
      expect(atMax.decreasedValue, '640%');

      final DiagramZoomSemantics disabled = resolveDiagramZoomSemantics(
        inputs.resolve(
          const DiagramViewState(zoom: 2.0, focus: Offset(0.5, 0.5)),
        ),
        chrome,
        enabled: false,
      );
      expect(disabled.value, isNull);
      expect(disabled.increasedValue, isNull);
      expect(disabled.decreasedValue, isNull);
    });
  });

  group('expanded viewer', () {
    String flatFlowchart(int nodes) =>
        'flowchart LR\n  ${List<String>.generate(nodes, (int i) => 'N$i').join(' --> ')}\n';

    String tallTopDownFlowchart(int nodes) =>
        'flowchart TD\n  ${List<String>.generate(nodes, (int i) => 'Step$i[Step $i]').join(' --> ')}\n';

    String largeGridFlowchart() {
      final StringBuffer buf = StringBuffer('flowchart LR\n');
      for (int row = 0; row < 8; row++) {
        final String chain = List<String>.generate(
          6,
          (int col) => 'G${row}C$col[Row $row Col $col]',
        ).join(' --> ');
        buf.writeln('  $chain');
      }
      return buf.toString();
    }

    String expectedLabelFor(
      String source, [
      MarkdownThemeData theme = const MarkdownThemeData.light(),
    ]) {
      final BuiltInMermaidSuccess result =
          BuiltInMermaidCache.instance.renderSync(
            source,
            deriveMermaidTheme(theme),
          ) as BuiltInMermaidSuccess;
      return result.semanticsLabel;
    }

    bool hasFocusInside(WidgetTester tester, Finder finder) {
      final FocusNode? primary = FocusManager.instance.primaryFocus;
      if (primary == null || primary.context == null) {
        return false;
      }
      final Element target = tester.element(finder);
      if (primary.context == target) {
        return true;
      }
      bool found = false;
      primary.context!.visitAncestorElements((Element ancestor) {
        if (ancestor == target) {
          found = true;
          return false;
        }
        return true;
      });
      return found;
    }

    List<String> customActionLabels(SemanticsData data) {
      final List<int>? ids = data.customSemanticsActionIds;
      if (ids == null) {
        return const <String>[];
      }
      return <String>[
        for (final int id in ids)
          if (CustomSemanticsAction.getAction(id)?.label case final String l) l,
      ];
    }

    Future<TestGesture> hoverInlineDiagram(
      WidgetTester tester, {
      TestGesture? mouse,
    }) async {
      final TestGesture activeMouse =
          mouse ??
          await tester.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
      if (mouse == null) {
        addTearDown(activeMouse.removePointer);
        await activeMouse.addPointer(location: Offset.zero);
        await tester.pump();
      } else {
        await activeMouse.moveTo(Offset.zero);
        await tester.pump();
      }
      final Rect cardRect = tester.getRect(find.byType(BuiltInMermaidDiagram));
      await activeMouse.moveTo(
        Offset(
          cardRect.left + 20.0,
          cardRect.top + math.min(cardRect.height / 2, 40.0),
        ),
      );
      await tester.pump();
      return activeMouse;
    }

    Finder expandedSurfaceFinder() =>
        find.byKey(debugExpandedMermaidSurfaceKey);

    Finder expandedViewportFocusFinder() =>
        find.byKey(debugExpandedMermaidViewportKey);

    Finder expandedViewportFinder() => find.descendant(
      of: expandedSurfaceFinder(),
      matching: find.byType(MarkdownDiagramViewport),
    );

    Finder expandedGraphicFinder() => find.descendant(
      of: expandedSurfaceFinder(),
      matching: find.byType(VectorGraphic),
    );

    testWidgets(
      'opens at fitHeight inside MediaQuery padding plus mermaidViewerInset',
      (WidgetTester tester) async {
        // Mutations that must redden this test: size the dialog to 90% width
        // ignoring MediaQuery.paddingOf and mermaidViewerInset; set fitHeight
        // to false so a tall diagram overflows vertically at fit.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const EdgeInsets safePadding = EdgeInsets.fromLTRB(
          10.0,
          20.0,
          10.0,
          16.0,
        );
        final String source = tallTopDownFlowchart(12);

        await tester.pumpWidget(
          MaterialApp(
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(padding: safePadding),
              child: child!,
            ),
            home: Scaffold(body: MarkdownView('```mermaid\n$source```\n')),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();

        expect(expandedSurfaceFinder(), findsOneWidget);
        final Rect surfaceRect = tester.getRect(expandedSurfaceFinder());
        expect(
          surfaceRect,
          const Rect.fromLTRB(
            10.0 + 24.0,
            20.0 + 24.0,
            800.0 - 10.0 - 24.0,
            600.0 - 16.0 - 24.0,
          ),
        );

        final RenderMarkdownDiagramViewport expandedViewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              expandedViewportFinder(),
            );
        final DiagramViewGeometry view = expandedViewport.geometry;
        final double paintedWidth = expandedViewport.natural.width * view.scale;
        final double paintedHeight =
            expandedViewport.natural.height * view.scale;

        expect(view.scale, closeTo(view.fit, 1e-9));
        expect(
          paintedHeight,
          lessThanOrEqualTo(expandedViewport.viewport.height + 0.5),
        );
        expect(paintedWidth, lessThan(expandedViewport.viewport.width - 1.0));
      },
    );

    testWidgets(
      'respects a custom mermaidViewerInset combined with MediaQuery padding',
      (WidgetTester tester) async {
        // Mutation that must redden this test: hardcode EdgeInsets.all(24.0)
        // in the expanded viewer dialog instead of chrome.mermaidViewerInset.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const EdgeInsets safePadding = EdgeInsets.fromLTRB(
          10.0,
          20.0,
          10.0,
          16.0,
        );
        const MarkdownThemeData customTheme = MarkdownThemeData.light(
          chromeMetrics: MarkdownChromeMetrics(mermaidViewerInset: 36.0),
        );
        final String source = tallTopDownFlowchart(12);

        await tester.pumpWidget(
          MaterialApp(
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(padding: safePadding),
              child: child!,
            ),
            home: Scaffold(
              body: MarkdownView(
                '```mermaid\n$source```\n',
                theme: customTheme,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();

        expect(expandedSurfaceFinder(), findsOneWidget);
        expect(
          tester.getRect(expandedSurfaceFinder()),
          const Rect.fromLTRB(
            10.0 + 36.0,
            20.0 + 36.0,
            800.0 - 10.0 - 36.0,
            600.0 - 16.0 - 36.0,
          ),
        );
      },
    );

    testWidgets(
      'expanded viewport focus ring follows the card inner bottom corner radius',
      (WidgetTester tester) async {
        // Mutation that must redden this test: omit borderRadius from the
        // expanded viewport focus ring BoxDecoration.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(() {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        });

        const MarkdownThemeData customTheme = MarkdownThemeData.light(
          chromeMetrics: MarkdownChromeMetrics(
            cardBorderRadius: 12.0,
            cardBorderWidth: 1.0,
          ),
        );
        final String source = flatFlowchart(8);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '```mermaid\n$source```\n',
                theme: customTheme,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();

        expect(expandedSurfaceFinder(), findsOneWidget);
        final Finder ringFinder = find.descendant(
          of: expandedSurfaceFinder(),
          matching: find.byWidgetPredicate((Widget widget) {
            if (widget is! DecoratedBox) {
              return false;
            }
            final Decoration decoration = widget.decoration;
            if (decoration is! BoxDecoration) {
              return false;
            }
            final BoxBorder? border = decoration.border;
            if (border is! Border) {
              return false;
            }
            return border.top.color == customTheme.accent &&
                border.top.width == customTheme.chromeMetrics.focusBorderWidth;
          }),
        );
        expect(ringFinder, findsOneWidget);

        final DecoratedBox ringBox = tester.widget<DecoratedBox>(ringFinder);
        final BoxDecoration ringDecoration =
            ringBox.decoration as BoxDecoration;
        expect(ringDecoration.borderRadius, isNotNull);
        expect(
          ringDecoration.borderRadius,
          const BorderRadius.vertical(bottom: Radius.circular(11.0)),
        );
      },
    );

    testWidgets(
      'header exposes Copy and Close without Expand, route semantics name the route, and expanded Copy matches inline and code block Copy',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omit Copy from the expanded
        // header; trim copied text in expanded Copy; expose Expand diagram
        // inside the expanded route.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          final List<String?> clipboardWrites = <String?>[];
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (MethodCall call) async {
              if (call.method == 'Clipboard.setData') {
                final Map<Object?, Object?>? args =
                    call.arguments as Map<Object?, Object?>?;
                clipboardWrites.add(args?['text'] as String?);
              }
              return null;
            },
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
          });

          const String body = 'flowchart LR\n  Alpha --> Beta  \n';
          final String expectedLabel = expectedLabelFor(body);
          final MarkdownDocument parsed = MarkdownEngine().parse(
            '```mermaid\n$body```\n',
          );
          final CodeBlockNode expectedNode =
              parsed.blocks.single as CodeBlockNode;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  '```text\n$body```\n\n```mermaid\n$body```\n',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Code block Copy.
          await tester.tap(find.bySemanticsLabel('Copy code'));
          await tester.pump();
          expect(clipboardWrites, hasLength(1));

          // Inline Mermaid Copy.
          await hoverInlineDiagram(tester);
          await tester.tap(find.bySemanticsLabel('Copy Mermaid source'));
          await tester.pump();
          expect(clipboardWrites, hasLength(2));

          // Open expanded view and inspect header controls and route semantics.
          await tester.tap(find.bySemanticsLabel('Expand diagram'));
          await tester.pumpAndSettle();

          final Finder expandedCopy = find.descendant(
            of: expandedSurfaceFinder(),
            matching: find.bySemanticsLabel('Copy Mermaid source'),
          );
          final Finder expandedClose = find.descendant(
            of: expandedSurfaceFinder(),
            matching: find.bySemanticsLabel('Close diagram'),
          );
          final Finder expandedExpand = find.descendant(
            of: expandedSurfaceFinder(),
            matching: find.bySemanticsLabel('Expand diagram'),
          );
          expect(expandedCopy, findsOneWidget);
          expect(expandedClose, findsOneWidget);
          expect(expandedExpand, findsNothing);

          final SemanticsData routeData = tester
              .getSemantics(expandedSurfaceFinder())
              .getSemanticsData();
          expect(routeData.flagsCollection.scopesRoute, isTrue);
          expect(routeData.flagsCollection.namesRoute, isTrue);
          expect(routeData.label, expectedLabel);

          final SemanticsData viewportData = tester
              .getSemantics(expandedViewportFinder())
              .getSemanticsData();
          expect(viewportData.label, expectedLabel);
          expect(viewportData.value, '100%');
          expect(
            customActionLabels(viewportData),
            contains('Copy Mermaid source'),
          );
          expect(
            customActionLabels(viewportData),
            isNot(contains('Expand diagram')),
          );

          await tester.tap(expandedCopy);
          await tester.pump();
          expect(clipboardWrites, hasLength(3));
          expect(
            find.descendant(
              of: expandedSurfaceFinder(),
              matching: find.bySemanticsLabel('Copied'),
            ),
            findsOneWidget,
          );

          expect(clipboardWrites[2], fencedBlockCopyText(expectedNode));
          expect(clipboardWrites[2], clipboardWrites[1]);
          expect(clipboardWrites[2], clipboardWrites[0]);
        } finally {
          semHandle.dispose();
        }
      },
    );

    testWidgets(
      'barrier colour uses effectivePageBackground at mermaidViewerBarrierAlpha',
      (WidgetTester tester) async {
        // Mutation that must redden this test: hardcode barrierColor instead of
        // using theme.effectivePageBackground with mermaidViewerBarrierAlpha.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final _RouteRecorder observer = _RouteRecorder();
        final MarkdownThemeData customTheme = const MarkdownThemeData.light(
          pageBackground: Color(0xFF123456),
          chromeMetrics: MarkdownChromeMetrics(mermaidViewerBarrierAlpha: 0.7),
        );
        final String source = flatFlowchart(8);

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[observer],
            home: Scaffold(
              body: MarkdownView(
                '```mermaid\n$source```\n',
                theme: customTheme,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();

        expect(observer.lastPushed, isA<RawDialogRoute<void>>());
        final RawDialogRoute<void> route =
            observer.lastPushed! as RawDialogRoute<void>;
        expect(route.barrierDismissible, isTrue);
        expect(route.barrierLabel, 'Close diagram');
        expect(
          route.barrierColor,
          isSameColorAs(const Color(0xFF123456).withValues(alpha: 0.7)),
        );
      },
    );

    testWidgets(
      'wheel scroll zooms one mermaidZoomStep about the pointer location',
      (WidgetTester tester) async {
        // Mutation that must redden this test: zoom on PointerScrollEvent
        // without passing anchor: event.localPosition.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String source = largeGridFlowchart();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView('```mermaid\n$source```\n')),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();

        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              expandedViewportFinder(),
            );
        final RenderBox graphic = tester.renderObject<RenderBox>(
          expandedGraphicFinder(),
        );
        final double fit = viewport.geometry.fit;
        final Rect viewportRect = tester.getRect(expandedViewportFinder());
        final Offset localAnchor = Offset(
          viewportRect.width * 0.28,
          viewportRect.height * 0.32,
        );
        final Offset globalAnchor = viewportRect.topLeft + localAnchor;

        final DiagramViewGeometry before = viewport.geometry;
        final Offset diagramPoint = Offset(
          (localAnchor.dx - before.offset.dx) / before.scale,
          (localAnchor.dy - before.offset.dy) / before.scale,
        );
        final Offset beforeGlobal = graphic.localToGlobal(diagramPoint);
        expect(beforeGlobal.dx, closeTo(globalAnchor.dx, 0.5));
        expect(beforeGlobal.dy, closeTo(globalAnchor.dy, 0.5));

        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: globalAnchor,
            scrollDelta: const Offset(0.0, -120.0),
          ),
        );
        await tester.pump();

        expect(viewport.geometry.scale, closeTo(fit * 1.25, 1e-9));
        expect(viewport.geometry.pansHorizontally, isTrue);
        expect(viewport.geometry.pansVertically, isTrue);

        final Offset afterGlobal = graphic.localToGlobal(diagramPoint);
        expect(afterGlobal.dx, closeTo(globalAnchor.dx, 0.5));
        expect(afterGlobal.dy, closeTo(globalAnchor.dy, 0.5));
      },
    );

    testWidgets(
      'drag pans zoomed expanded viewport and two-pointer pinch zooms about its focal point',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omit ScaleGestureRecognizer on
        // the expanded viewport; apply absolute details.scale instead of
        // incremental scale or ignore localFocalPoint.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String source = largeGridFlowchart();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView('```mermaid\n$source```\n')),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();

        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              expandedViewportFinder(),
            );
        final RenderBox graphic = tester.renderObject<RenderBox>(
          expandedGraphicFinder(),
        );

        // Zoom in two steps via keyboard so both axes have generous pan room.
        await tester.sendKeyEvent(
          LogicalKeyboardKey.add,
          physicalKey: PhysicalKeyboardKey.equal,
        );
        await tester.pump();
        await tester.sendKeyEvent(
          LogicalKeyboardKey.add,
          physicalKey: PhysicalKeyboardKey.equal,
        );
        await tester.pump();
        expect(viewport.geometry.pansHorizontally, isTrue);
        expect(viewport.geometry.pansVertically, isTrue);

        final Rect viewportRect = tester.getRect(expandedViewportFinder());
        final Offset offsetBeforeDrag = viewport.geometry.offset;
        final TestGesture drag = await tester.startGesture(viewportRect.center);
        await tester.pump();
        await drag.moveBy(const Offset(-60.0, -40.0));
        await tester.pump();
        await drag.up();
        await tester.pump();

        expect(
          viewport.geometry.offset.dx,
          closeTo(offsetBeforeDrag.dx - 60.0, 0.5),
        );
        expect(
          viewport.geometry.offset.dy,
          closeTo(offsetBeforeDrag.dy - 40.0, 0.5),
        );

        // Two-pointer pinch around an off-centre focal point.
        final Offset localFocal = Offset(
          viewportRect.width * 0.34,
          viewportRect.height * 0.38,
        );
        final Offset focalGlobal = viewportRect.topLeft + localFocal;
        final DiagramViewGeometry beforePinch = viewport.geometry;
        final Offset diagramPoint = Offset(
          (localFocal.dx - beforePinch.offset.dx) / beforePinch.scale,
          (localFocal.dy - beforePinch.offset.dy) / beforePinch.scale,
        );
        expect(
          graphic.localToGlobal(diagramPoint).dx,
          closeTo(focalGlobal.dx, 0.5),
        );
        expect(
          graphic.localToGlobal(diagramPoint).dy,
          closeTo(focalGlobal.dy, 0.5),
        );

        final TestGesture g1 = await tester.startGesture(
          focalGlobal - const Offset(50.0, 0.0),
        );
        final TestGesture g2 = await tester.startGesture(
          focalGlobal + const Offset(50.0, 0.0),
        );
        await tester.pump();
        await g1.moveBy(const Offset(-25.0, 0.0));
        await g2.moveBy(const Offset(25.0, 0.0));
        await tester.pump();
        await g1.up();
        await g2.up();
        await tester.pump();

        expect(viewport.geometry.scale, closeTo(beforePinch.scale * 1.5, 1e-6));
        final Offset afterPinchGlobal = graphic.localToGlobal(diagramPoint);
        expect(afterPinchGlobal.dx, closeTo(focalGlobal.dx, 1.0));
        expect(afterPinchGlobal.dy, closeTo(focalGlobal.dy, 1.0));
      },
    );

    testWidgets(
      'dismisses via Escape under a bare Navigator without WidgetsApp, via barrier tap, and via Close, and cycles Tab over viewport, Copy, and Close',
      (WidgetTester tester) async {
        // Mutation that must redden this test: rely on WidgetsApp default
        // Shortcuts for Escape instead of binding DismissIntent inside the
        // expanded view.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String source = flatFlowchart(10);
        final MarkdownDocument doc = MarkdownEngine().parse(
          '```mermaid\n$source```\n',
        );
        final CodeBlockNode codeNode = doc.blocks.single as CodeBlockNode;

        // Bare Directionality + MediaQuery + Navigator host (no WidgetsApp).
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(800.0, 600.0)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Navigator(
                onGenerateRoute: (RouteSettings settings) =>
                    PageRouteBuilder<void>(
                      transitionDuration: Duration.zero,
                      reverseTransitionDuration: Duration.zero,
                      pageBuilder:
                          (
                            BuildContext ctx,
                            Animation<double> a,
                            Animation<double> b,
                          ) => Align(
                            alignment: Alignment.topLeft,
                            child: SizedBox(
                              width: 420.0,
                              child: BuiltInMermaidDiagram(
                                node: codeNode,
                                theme: const MarkdownThemeData.light(),
                              ),
                            ),
                          ),
                    ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final TestGesture mouse = await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);

        // MaterialApp host: Tab cycle, barrier tap, and Close button.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView('```mermaid\n$source```\n')),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester, mouse: mouse);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        final Finder expandedCopy = find.descendant(
          of: expandedSurfaceFinder(),
          matching: find.bySemanticsLabel('Copy Mermaid source'),
        );
        final Finder expandedClose = find.descendant(
          of: expandedSurfaceFinder(),
          matching: find.bySemanticsLabel('Close diagram'),
        );
        const List<String> padLabels = <String>[
          'Zoom in',
          'Zoom out',
          'Reset view',
          'Pan up',
          'Pan down',
          'Pan left',
          'Pan right',
        ];
        final List<Finder> expandedPadButtons = <Finder>[
          for (final String label in padLabels)
            find.descendant(
              of: expandedSurfaceFinder(),
              matching: find.bySemanticsLabel(label),
            ),
        ];
        for (final Finder padButton in expandedPadButtons) {
          expect(padButton, findsOneWidget);
        }

        final Focus viewportFocus = tester.widget<Focus>(
          expandedViewportFocusFinder(),
        );
        final FocusNode viewportFocusNode = viewportFocus.focusNode!;

        void expectNoPadFocus() {
          for (final Finder padButton in expandedPadButtons) {
            expect(hasFocusInside(tester, padButton), isFalse);
          }
        }

        // Autofocus lands on the expanded viewport; Tab visits Copy -> Close ->
        // viewport (skipping all pad buttons).
        expect(FocusManager.instance.primaryFocus, same(viewportFocusNode));
        expect(hasFocusInside(tester, expandedViewportFocusFinder()), isTrue);
        expect(hasFocusInside(tester, expandedCopy), isFalse);
        expect(hasFocusInside(tester, expandedClose), isFalse);
        expectNoPadFocus();

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(hasFocusInside(tester, expandedCopy), isTrue);
        expect(
          FocusManager.instance.primaryFocus,
          isNot(same(viewportFocusNode)),
        );
        expect(hasFocusInside(tester, expandedViewportFocusFinder()), isFalse);
        expect(hasFocusInside(tester, expandedClose), isFalse);
        expectNoPadFocus();

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(hasFocusInside(tester, expandedClose), isTrue);
        expect(
          FocusManager.instance.primaryFocus,
          isNot(same(viewportFocusNode)),
        );
        expect(hasFocusInside(tester, expandedViewportFocusFinder()), isFalse);
        expect(hasFocusInside(tester, expandedCopy), isFalse);
        expectNoPadFocus();

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(FocusManager.instance.primaryFocus, same(viewportFocusNode));
        expect(hasFocusInside(tester, expandedViewportFocusFinder()), isTrue);
        expect(hasFocusInside(tester, expandedCopy), isFalse);
        expect(hasFocusInside(tester, expandedClose), isFalse);
        expectNoPadFocus();

        // Tap outside the inset card surface on the barrier.
        await tester.tapAt(const Offset(4.0, 4.0));
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);

        // Reopen and dismiss via Close button.
        await hoverInlineDiagram(tester, mouse: mouse);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        await tester.tap(expandedClose);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);
      },
    );

    testWidgets(
      'returns focus to Expand after keyboard Expand, to diagram after Enter on diagram, and to diagram after mouse click on Expand',
      (WidgetTester tester) async {
        // Mutation that must redden this test: allow inline controls to unmount
        // while the modal route is open so the Expand FocusNode detaches and
        // loses focus on pop.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final FocusNode beforeNode = FocusNode(debugLabel: 'before');
        addTearDown(beforeNode.dispose);
        final String source = flatFlowchart(10);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Focus(
                    focusNode: beforeNode,
                    child: const SizedBox(width: 40.0, height: 20.0),
                  ),
                  SizedBox(
                    width: 420.0,
                    child: MarkdownView(
                      '```mermaid\n$source```\n',
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Finder inlineDiagram = find.byType(BuiltInMermaidDiagram);
        final Finder inlineExpand = find.descendant(
          of: inlineDiagram,
          matching: find.bySemanticsLabel('Expand diagram'),
        );
        final Finder inlineCopy = find.descendant(
          of: inlineDiagram,
          matching: find.bySemanticsLabel('Copy Mermaid source'),
        );

        // Path (a): Tab to inline Expand -> Enter -> Escape leaves Expand focused.
        beforeNode.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(hasFocusInside(tester, inlineExpand), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);
        expect(hasFocusInside(tester, inlineExpand), isTrue);

        // Path (b): Tab to inline diagram -> Enter -> Escape leaves diagram focused.
        beforeNode.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(hasFocusInside(tester, inlineDiagram), isTrue);
        expect(hasFocusInside(tester, inlineExpand), isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);
        expect(hasFocusInside(tester, inlineDiagram), isTrue);
        expect(hasFocusInside(tester, inlineExpand), isFalse);
        expect(hasFocusInside(tester, inlineCopy), isFalse);

        // Path (c): Mouse click on inline Expand (unfocused) -> click Close
        // leaves inline diagram focused.
        beforeNode.requestFocus();
        await tester.pump();
        expect(beforeNode.hasPrimaryFocus, isTrue);

        final TestGesture mouse = await hoverInlineDiagram(tester);
        expect(inlineExpand, findsOneWidget);
        final Offset expandCenter = tester.getCenter(inlineExpand);
        await mouse.moveTo(expandCenter);
        await tester.pump();
        await mouse.down(expandCenter);
        await tester.pump();
        await mouse.up();
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        final Finder expandedClose = find.descendant(
          of: expandedSurfaceFinder(),
          matching: find.bySemanticsLabel('Close diagram'),
        );
        final Offset closeCenter = tester.getCenter(expandedClose);
        await mouse.moveTo(closeCenter);
        await tester.pump();
        await mouse.down(closeCenter);
        await tester.pump();
        await mouse.up();
        await tester.pumpAndSettle();

        expect(expandedSurfaceFinder(), findsNothing);
        expect(hasFocusInside(tester, inlineDiagram), isTrue);
        expect(hasFocusInside(tester, inlineExpand), isFalse);
        expect(hasFocusInside(tester, inlineCopy), isFalse);
      },
    );

    testWidgets(
      'snapshot stays unchanged across live MarkdownView source edits while expanded view is open',
      (WidgetTester tester) async {
        // Mutation that must redden this test: read live widget.node inside the
        // expanded route builder instead of the activation snapshot.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final List<String?> clipboardWrites = <String?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (MethodCall call) async {
            if (call.method == 'Clipboard.setData') {
              final Map<Object?, Object?>? args =
                  call.arguments as Map<Object?, Object?>?;
              clipboardWrites.add(args?['text'] as String?);
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        const String sourceA = 'flowchart LR\n  AlphaNode --> BetaNode\n';
        const String sourceB =
            'sequenceDiagram\n  Alice->>Bob: Updated while dialog open\n';
        final String labelA = expectedLabelFor(sourceA);
        final String labelB = expectedLabelFor(sourceB);
        expect(labelA, isNot(labelB));

        String currentSource = sourceA;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return MarkdownView('```mermaid\n$currentSource```\n');
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await hoverInlineDiagram(tester);
        await tester.tap(find.bySemanticsLabel('Expand diagram'));
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        // Live edit underlying MarkdownView to completely different diagram B.
        setHostState(() {
          currentSource = sourceB;
        });
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: expandedSurfaceFinder(),
            matching: find.text(labelA),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: expandedSurfaceFinder(),
            matching: find.text(labelB),
          ),
          findsNothing,
        );

        await tester.tap(
          find.descendant(
            of: expandedSurfaceFinder(),
            matching: find.bySemanticsLabel('Copy Mermaid source'),
          ),
        );
        await tester.pump();
        expect(clipboardWrites, <String>[sourceA]);
      },
    );

    testWidgets(
      'null onTapMermaid pushes built-in route on Expand only, keeps inline controls mounted while open without hover or focus, and hides them after close',
      (WidgetTester tester) async {
        // Mutations that must redden this test: omit expandedOpen from inline
        // control visibility; open the built-in route on a body tap when
        // onTapMermaid is null.
        tester.view.physicalSize = const Size(800.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final FocusNode outsideFocus = FocusNode(debugLabel: 'outside');
        addTearDown(outsideFocus.dispose);
        final String source = flatFlowchart(10);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 420.0,
                    child: MarkdownView(
                      '```mermaid\n$source```\n',
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                  Focus(
                    focusNode: outsideFocus,
                    child: const SizedBox(width: 40.0, height: 40.0),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Finder inlineDiagram = find.byType(BuiltInMermaidDiagram);
        final Finder inlineExpand = find.descendant(
          of: inlineDiagram,
          matching: find.bySemanticsLabel('Expand diagram'),
        );
        final Finder inlineCopy = find.descendant(
          of: inlineDiagram,
          matching: find.bySemanticsLabel('Copy Mermaid source'),
        );

        // Tapping the diagram body at fit with onTapMermaid == null pushes
        // nothing.
        await tester.tap(inlineDiagram);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);

        // Hover inline card, tap Expand -> pushes built-in modal route.
        final TestGesture mouse = await hoverInlineDiagram(tester);
        await tester.tap(inlineExpand);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsOneWidget);

        // Move mouse completely outside inline card while dialog is open.
        await mouse.moveTo(const Offset(790.0, 590.0));
        await tester.pump();

        final State inlineState = tester.state(inlineDiagram);
        final ({bool hovered, bool focusWithin, bool expandedOpen}) visOpen =
            debugDiagramVisibilityState(inlineState);
        expect(visOpen.hovered, isFalse);
        expect(visOpen.focusWithin, isFalse);
        expect(visOpen.expandedOpen, isTrue);
        expect(inlineExpand, findsOneWidget);
        expect(inlineCopy, findsOneWidget);

        // Close expanded view, then move focus outside with pointer outside ->
        // inline controls unmount.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(expandedSurfaceFinder(), findsNothing);

        outsideFocus.requestFocus();
        await tester.pumpAndSettle();

        final ({bool hovered, bool focusWithin, bool expandedOpen}) visClosed =
            debugDiagramVisibilityState(inlineState);
        expect(visClosed.hovered, isFalse);
        expect(visClosed.focusWithin, isFalse);
        expect(visClosed.expandedOpen, isFalse);
        expect(debugDiagramHasGlobalPointerRoute(inlineState), isFalse);
        expect(inlineExpand, findsNothing);
        expect(inlineCopy, findsNothing);
      },
    );
  });
}

final class _RouteRecorder extends NavigatorObserver {
  Route<dynamic>? lastPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastPushed = route;
  }
}

final class _HostCtrlEqualIntent extends Intent {
  const _HostCtrlEqualIntent();
}

final class _HostMetaEqualIntent extends Intent {
  const _HostMetaEqualIntent();
}
