import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show immutable, precisionErrorTolerance;
import 'package:flutter/painting.dart' show EdgeInsets, Offset, Size;

import 'theme.dart' show MarkdownChromeMetrics;

/// What a reader looks at in a diagram: how far it is zoomed past the fit,
/// and which diagram point sits at the centre of the viewport.
///
/// Both values are relative, so a resize or a change of natural size keeps
/// what the reader was looking at, and a view at the fit follows the new fit.
@immutable
final class DiagramViewState {
  /// Creates a view state at [zoom] times the fit, centred on [focus].
  const DiagramViewState({required this.zoom, required this.focus})
    : assert(zoom >= 1);

  /// The view at the fit, centred on the middle of the diagram.
  static const DiagramViewState fit = DiagramViewState(
    zoom: 1,
    focus: Offset(0.5, 0.5),
  );

  /// The scale as a factor over the fit, at least 1.
  final double zoom;

  /// The diagram point at the viewport centre, as fractions of the natural
  /// width and height.
  final Offset focus;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiagramViewState && zoom == other.zoom && focus == other.focus;

  @override
  int get hashCode => Object.hash(zoom, focus);

  @override
  String toString() => 'DiagramViewState(zoom: $zoom, focus: $focus)';
}

/// The size of a diagram card and of the viewport inside it, from
/// [resolveDiagramCard].
@immutable
final class DiagramCardGeometry {
  const DiagramCardGeometry._({
    required this.fit,
    required this.viewport,
    required this.card,
  });

  /// The scale that fits the natural width into the viewport, never above 1.
  final double fit;

  /// The area the diagram paints in: the card's inner width, and the fitted
  /// diagram's height raised to the card's minimum height less its insets.
  final Size viewport;

  /// The card's size: the viewport plus the insets.
  final Size card;
}

/// The transform and the control state of a diagram's view, from
/// [resolveDiagramView].
@immutable
final class DiagramViewGeometry {
  const DiagramViewGeometry._({
    required this.fit,
    required this.scale,
    required this.offset,
    required this.canZoomIn,
    required this.canZoomOut,
    required this.canReset,
    required this.canPanLeft,
    required this.canPanRight,
    required this.canPanUp,
    required this.canPanDown,
    required this.pansHorizontally,
    required this.pansVertically,
  });

  /// The scale that fits the diagram into the viewport, never above 1.
  final double fit;

  /// The scale the diagram paints at, in natural-size units.
  final double scale;

  /// Where the scaled diagram's top-left corner sits in the viewport.
  final Offset offset;

  /// Whether the scale is below its largest value.
  final bool canZoomIn;

  /// Whether the scale is above the fit.
  final bool canZoomOut;

  /// Whether the view differs from the fit.
  final bool canReset;

  /// Whether the view can move to show more of the diagram's left side.
  final bool canPanLeft;

  /// Whether the view can move to show more of the diagram's right side.
  final bool canPanRight;

  /// Whether the view can move to show more of the diagram's top.
  final bool canPanUp;

  /// Whether the view can move to show more of the diagram's bottom.
  final bool canPanDown;

  /// Whether the scaled diagram is wider than the viewport.
  final bool pansHorizontally;

  /// Whether the scaled diagram is taller than the viewport.
  final bool pansVertically;
}

/// The minimum height of a diagram card that can show controls: one control
/// row, the toolbar with its padding and border, inset from the card's top
/// and bottom by the toolbar offset.
double controlRowMinHeight(MarkdownChromeMetrics m) =>
    2 * m.mermaidToolbarOffset +
    m.mermaidControlSize +
    2 * (m.mermaidToolbarPaddingVertical + m.cardBorderWidth);

/// The size of a diagram card and its viewport for a diagram of [natural]
/// size in at most [maxWidth].
///
/// [insets] is the card's padding plus its border, the value the card's
/// padding uses. [minHeight] is the card's minimum height:
/// [controlRowMinHeight] when the card can show a control, and 0 otherwise.
///
/// The viewport is the card's inner width wide, or the natural width when
/// [maxWidth] is unbounded, and the fitted diagram's height tall, raised to
/// [minHeight] less the insets. The fit scales a diagram down to the inner
/// width and never up.
///
/// A size is empty when a side is not finite or not greater than 0. An empty
/// [natural] size fits at 1 and has no height, so its card is the insets
/// plus the minimum height, as wide as [maxWidth] or, when that is
/// unbounded, as the insets.
DiagramCardGeometry resolveDiagramCard({
  required Size natural,
  required double maxWidth,
  required EdgeInsets insets,
  required double minHeight,
}) {
  assert(insets.isNonNegative && insets.horizontal.isFinite);
  assert(insets.vertical.isFinite);
  assert(minHeight.isFinite && minHeight >= 0);
  final bool empty = _isEmpty(natural);
  final double innerWidth = maxWidth.isFinite
      ? math.max(0, maxWidth - insets.horizontal)
      : (empty ? 0 : natural.width);
  final double fit = _fitScale(natural, Size(innerWidth, 0), fitHeight: false);
  final double contentHeight = empty ? 0 : natural.height * fit;
  final Size viewport = Size(
    innerWidth,
    math.max(contentHeight, minHeight - insets.vertical),
  );
  return DiagramCardGeometry._(
    fit: fit,
    viewport: viewport,
    card: insets.inflateSize(viewport),
  );
}

/// The transform and control state of a diagram of [natural] size seen
/// through [viewport] in [state].
///
/// The fit scales the natural width into the viewport, and also its height
/// when [fitHeight], and never scales up. The scale is the fit times
/// [DiagramViewState.zoom], at most the larger of the fit and [maxZoom] (in
/// natural-size units). On each axis, a scaled diagram no larger than the
/// viewport is centred; a larger one is placed so the focus point sits at
/// the viewport centre, clamped so no gap opens at either edge.
///
/// Pan directions are physical, because a diagram is a picture: a left pan
/// shows more of the diagram's left side in any text direction.
///
/// An empty [natural] size or [viewport] (a side not finite or not greater
/// than 0) gives the scale of the fit, a zero offset and no flag, so no
/// control acts and nothing divides by zero.
DiagramViewGeometry resolveDiagramView({
  required Size natural,
  required Size viewport,
  required bool fitHeight,
  required DiagramViewState state,
  required double maxZoom,
}) {
  assert(maxZoom.isFinite && maxZoom > 0);
  final double fit = _fitScale(natural, viewport, fitHeight: fitHeight);
  if (_isEmpty(natural) || _isEmpty(viewport)) {
    return DiagramViewGeometry._(
      fit: fit,
      scale: fit,
      offset: Offset.zero,
      canZoomIn: false,
      canZoomOut: false,
      canReset: false,
      canPanLeft: false,
      canPanRight: false,
      canPanUp: false,
      canPanDown: false,
      pansHorizontally: false,
      pansVertically: false,
    );
  }
  final double maxScale = math.max(fit, maxZoom);
  final double scale = (fit * state.zoom).clamp(fit, maxScale);
  final Size content = natural * scale;
  final bool pansHorizontally =
      content.width > viewport.width + precisionErrorTolerance;
  final bool pansVertically =
      content.height > viewport.height + precisionErrorTolerance;
  final double dx = _axisOffset(
    viewport.width,
    content.width,
    state.focus.dx,
    pans: pansHorizontally,
  );
  final double dy = _axisOffset(
    viewport.height,
    content.height,
    state.focus.dy,
    pans: pansVertically,
  );
  return DiagramViewGeometry._(
    fit: fit,
    scale: scale,
    offset: Offset(dx, dy),
    canZoomIn: scale < maxScale - precisionErrorTolerance,
    canZoomOut: scale > fit + precisionErrorTolerance,
    canReset: scale > fit + precisionErrorTolerance,
    canPanLeft: pansHorizontally && dx < -precisionErrorTolerance,
    canPanRight:
        pansHorizontally &&
        dx > viewport.width - content.width + precisionErrorTolerance,
    canPanUp: pansVertically && dy < -precisionErrorTolerance,
    canPanDown:
        pansVertically &&
        dy > viewport.height - content.height + precisionErrorTolerance,
    pansHorizontally: pansHorizontally,
    pansVertically: pansVertically,
  );
}

/// Whether [size] has a side that is not finite or not greater than 0.
bool _isEmpty(Size size) =>
    !(size.width.isFinite && size.width > 0) ||
    !(size.height.isFinite && size.height > 0);

/// The scale that fits [natural] into [available]'s width, and also its
/// height when [fitHeight], never above 1 and never below 0; 1 for an empty
/// [natural] size. An unbounded available side does not limit the fit, and
/// a side that is not a number fits at 0.
double _fitScale(Size natural, Size available, {required bool fitHeight}) {
  if (_isEmpty(natural)) {
    return 1;
  }
  double fit = math.min(1, _ratio(available.width, natural.width));
  if (fitHeight) {
    fit = math.min(fit, _ratio(available.height, natural.height));
  }
  return fit;
}

double _ratio(double available, double natural) =>
    available.isNaN ? 0 : math.max(0, available / natural);

/// One axis of the view's offset: centred when the content fits the
/// viewport, otherwise the focus at the viewport centre, clamped so the
/// content covers the viewport.
double _axisOffset(
  double viewport,
  double content,
  double focus, {
  required bool pans,
}) {
  if (!pans) {
    return (viewport - content) / 2;
  }
  return (viewport / 2 - focus * content).clamp(viewport - content, 0);
}
