// The built-in Mermaid viewer: the card and view geometry of a diagram, as
// pure functions of its natural size, the available width and the view
// state, and the viewport that paints a diagram through that geometry.

import 'dart:typed_data' show Float64List;

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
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
}
