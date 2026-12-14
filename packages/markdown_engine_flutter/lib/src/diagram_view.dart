import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show immutable, precisionErrorTolerance;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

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

  /// The area the diagram paints in: the card less its insets.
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

/// The card and viewport of a diagram of [natural] size laid out under
/// [constraints]: the card [resolveDiagramCard] gives at the maximum width,
/// constrained, and the viewport that card less its [insets].
///
/// This is the size the card takes, so a card a parent forces taller or
/// wider than its diagram keeps the diagram centred in its inner area, and
/// one forced shorter clips the diagram to it.
DiagramCardGeometry resolveDiagramCardWithin(
  BoxConstraints constraints, {
  required Size natural,
  required EdgeInsets insets,
  required double minHeight,
}) {
  final DiagramCardGeometry free = resolveDiagramCard(
    natural: natural,
    maxWidth: constraints.maxWidth,
    insets: insets,
    minHeight: minHeight,
  );
  final Size card = constraints.constrain(free.card);
  return DiagramCardGeometry._(
    fit: free.fit,
    viewport: Size(
      math.max(0, card.width - insets.horizontal),
      math.max(0, card.height - insets.vertical),
    ),
    card: card,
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

/// Answers a diagram card's intrinsic sizes and dry layout as replaced
/// content, from [resolveDiagramCard], so no intrinsic or dry query reaches
/// the card-level [LayoutBuilder] below it.
///
/// The card's min-content width is its insets, since a diagram scales down
/// to any width; its max-content width is the natural width plus the insets;
/// its height at a width is the card height [resolveDiagramCard] gives at
/// that width. Layout and the dry layout both take the card size
/// [resolveDiagramCardWithin] gives under the incoming constraints, and
/// layout gives the child that size, so the two agree.
final class MarkdownDiagramCardSizing extends SingleChildRenderObjectWidget {
  /// Sizes a diagram card of [natural] size with [insets] and [minHeight].
  const MarkdownDiagramCardSizing({
    super.key,
    required this.natural,
    required this.insets,
    required this.minHeight,
    super.child,
  });

  /// The diagram's natural size.
  final Size natural;

  /// The card's padding plus its border, as [resolveDiagramCard] takes it.
  final EdgeInsets insets;

  /// The card's minimum height, as [resolveDiagramCard] takes it.
  final double minHeight;

  @override
  RenderMarkdownDiagramCardSizing createRenderObject(BuildContext context) =>
      RenderMarkdownDiagramCardSizing(
        natural: natural,
        insets: insets,
        minHeight: minHeight,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownDiagramCardSizing renderObject,
  ) {
    renderObject._configure(
      natural: natural,
      insets: insets,
      minHeight: minHeight,
    );
  }
}

/// The render object of [MarkdownDiagramCardSizing].
final class RenderMarkdownDiagramCardSizing extends RenderProxyBox {
  /// Creates the sizing box for a card of [natural] size with [insets] and
  /// [minHeight].
  RenderMarkdownDiagramCardSizing({
    required this._natural,
    required this._insets,
    required this._minHeight,
    RenderBox? child,
  }) : super(child);

  Size _natural;
  EdgeInsets _insets;
  double _minHeight;

  /// The diagram's natural size.
  Size get natural => _natural;

  /// The card's padding plus its border.
  EdgeInsets get insets => _insets;

  /// The card's minimum height.
  double get minHeight => _minHeight;

  void _configure({
    required Size natural,
    required EdgeInsets insets,
    required double minHeight,
  }) {
    if (natural == _natural && insets == _insets && minHeight == _minHeight) {
      return;
    }
    _natural = natural;
    _insets = insets;
    _minHeight = minHeight;
    markNeedsLayout();
  }

  Size _cardAt(double maxWidth) => resolveDiagramCard(
    natural: _natural,
    maxWidth: maxWidth,
    insets: _insets,
    minHeight: _minHeight,
  ).card;

  @override
  double computeMinIntrinsicWidth(double height) => _insets.horizontal;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _cardAt(double.infinity).width;

  @override
  double computeMinIntrinsicHeight(double width) => _cardAt(width).height;

  @override
  double computeMaxIntrinsicHeight(double width) => _cardAt(width).height;

  @override
  Size computeDryLayout(BoxConstraints constraints) => _cardSize(constraints);

  Size _cardSize(BoxConstraints constraints) => resolveDiagramCardWithin(
    constraints,
    natural: _natural,
    insets: _insets,
    minHeight: _minHeight,
  ).card;

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => null;

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => null;

  @override
  void performLayout() {
    size = _cardSize(constraints);
    child?.layout(BoxConstraints.tight(size));
  }
}

/// Paints a diagram through one transform: [geometry]'s offset, then its
/// scale.
///
/// The child, the diagram in a box of the [natural] size, is laid out at
/// that size; the viewport itself is [viewport] in size. The viewport clips
/// while the scaled diagram exceeds it, and takes no pointer for its child.
/// Its paint transform and [RenderObject.applyPaintTransform] use the same
/// offset and scale, so a point of the diagram maps to the place it is
/// painted. A repaint boundary belongs around the viewport, never inside the
/// transform.
final class MarkdownDiagramViewport extends SingleChildRenderObjectWidget {
  /// Paints [child], of [natural] size, in a [viewport] through [geometry].
  const MarkdownDiagramViewport({
    super.key,
    required this.natural,
    required this.viewport,
    required this.geometry,
    super.child,
  });

  /// The diagram's natural size, at which the child is laid out.
  final Size natural;

  /// The viewport's size.
  final Size viewport;

  /// The transform the diagram paints through, from [resolveDiagramView].
  final DiagramViewGeometry geometry;

  @override
  RenderMarkdownDiagramViewport createRenderObject(BuildContext context) =>
      RenderMarkdownDiagramViewport(
        natural: natural,
        viewport: viewport,
        geometry: geometry,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownDiagramViewport renderObject,
  ) {
    renderObject._configure(
      natural: natural,
      viewport: viewport,
      geometry: geometry,
    );
  }
}

/// The render object of [MarkdownDiagramViewport].
final class RenderMarkdownDiagramViewport extends RenderProxyBox {
  /// Creates a viewport of [viewport] size painting a child of [natural]
  /// size through [geometry].
  RenderMarkdownDiagramViewport({
    required this._natural,
    required this._viewport,
    required this._geometry,
    RenderBox? child,
  }) : super(child);

  Size _natural;
  Size _viewport;
  DiagramViewGeometry _geometry;
  final LayerHandle<ClipRectLayer> _clipLayer = LayerHandle<ClipRectLayer>();
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();

  /// The diagram's natural size, at which the child is laid out.
  Size get natural => _natural;

  /// The viewport's size.
  Size get viewport => _viewport;

  /// The transform the diagram currently paints through.
  DiagramViewGeometry get geometry => _geometry;

  void _configure({
    required Size natural,
    required Size viewport,
    required DiagramViewGeometry geometry,
  }) {
    if (natural != _natural || viewport != _viewport) {
      _natural = natural;
      _viewport = viewport;
      _geometry = geometry;
      markNeedsLayout();
      return;
    }
    if (geometry.scale == _geometry.scale &&
        geometry.offset == _geometry.offset) {
      _geometry = geometry;
      return;
    }
    _geometry = geometry;
    markNeedsPaint();
  }

  /// The paint transform: translate by the geometry's offset, then scale by
  /// its scale.
  Matrix4 get _transform =>
      Matrix4.translationValues(_geometry.offset.dx, _geometry.offset.dy, 0)
        ..scaleByDouble(_geometry.scale, _geometry.scale, 1, 1);

  /// Whether the scaled diagram exceeds the viewport on either axis.
  bool get _exceedsViewport {
    final Rect painted =
        _geometry.offset & (_finite(_natural) * _geometry.scale);
    final Rect bounds = Offset.zero & size;
    return painted.left < bounds.left - precisionErrorTolerance ||
        painted.top < bounds.top - precisionErrorTolerance ||
        painted.right > bounds.right + precisionErrorTolerance ||
        painted.bottom > bounds.bottom + precisionErrorTolerance;
  }

  @override
  double computeMinIntrinsicWidth(double height) => _viewport.width;

  @override
  double computeMaxIntrinsicWidth(double height) => _viewport.width;

  @override
  double computeMinIntrinsicHeight(double width) => _viewport.height;

  @override
  double computeMaxIntrinsicHeight(double width) => _viewport.height;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(_viewport);

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => null;

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => null;

  @override
  void performLayout() {
    child?.layout(BoxConstraints.tight(_finite(_natural)));
    size = constraints.constrain(_viewport);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      false;

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform
      ..translateByDouble(_geometry.offset.dx, _geometry.offset.dy, 0, 1)
      ..scaleByDouble(_geometry.scale, _geometry.scale, 1, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      _clipLayer.layer = null;
      _transformLayer.layer = null;
      return;
    }
    if (_exceedsViewport) {
      _clipLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        _paintTransformed,
        oldLayer: _clipLayer.layer,
      );
    } else {
      _clipLayer.layer = null;
      _paintTransformed(context, offset);
    }
  }

  void _paintTransformed(PaintingContext context, Offset offset) {
    _transformLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      (PaintingContext context, Offset offset) =>
          context.paintChild(child!, offset),
      oldLayer: _transformLayer.layer,
    );
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    _transformLayer.layer = null;
    super.dispose();
  }
}

/// [size] with each side that is not finite set to 0.
Size _finite(Size size) => Size(
  size.width.isFinite ? size.width : 0,
  size.height.isFinite ? size.height : 0,
);
