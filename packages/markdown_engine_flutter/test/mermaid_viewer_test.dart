// The built-in Mermaid viewer: the card and view geometry of a diagram, as
// pure functions of its natural size, the available width and the view
// state.

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/diagram_view.dart';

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
  });
}
