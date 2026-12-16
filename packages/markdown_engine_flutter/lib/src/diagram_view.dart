import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueGetter, immutable, precisionErrorTolerance, visibleForTesting;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart' show CodeBlockNode;

import 'fast_text.dart' show resolveBlockArrowKey;
import 'theme.dart' show MarkdownChromeMetrics, themeDrawsLine;

const CharacterActivator _diagramZoomInPlusActivator = CharacterActivator('+');
const CharacterActivator _diagramZoomInEqualActivator = CharacterActivator('=');
const CharacterActivator _diagramZoomOutMinusActivator = CharacterActivator(
  '-',
);
const CharacterActivator _diagramResetZeroActivator = CharacterActivator('0');

/// Returns the verbatim clipboard text copied for a fenced or indented
/// [CodeBlockNode], shared across code blocks and built-in Mermaid views.
String fencedBlockCopyText(CodeBlockNode node) => node.literal;

/// Computes a diagram's natural display size by scaling [logicalSize] from the
/// reference 16 px body font size using [fontSize], clamped to `[0.75, 2.5]`.
Size diagramNaturalSize(Size logicalSize, double fontSize) {
  final double scaleFactor = (fontSize / 16.0).clamp(0.75, 2.5);
  return Size(
    logicalSize.width * scaleFactor,
    logicalSize.height * scaleFactor,
  );
}

/// Formats a diagram's [scale] relative to its [fit] scale as a rounded
/// percentage label (for example `'100%'` at fit and `'125%'` after one step).
String formatDiagramZoomPercent(double scale, double fit) =>
    '${((fit > 0 ? scale / fit : 1.0) * 100).round()}%';

/// Returns the physical viewport pan offset in logical pixels for a keyboard
/// or control move toward [direction] by [step].
Offset diagramPanDeltaForDirection(AxisDirection direction, double step) =>
    switch (direction) {
      AxisDirection.left => Offset(step, 0.0),
      AxisDirection.right => Offset(-step, 0.0),
      AxisDirection.up => Offset(0.0, step),
      AxisDirection.down => Offset(0.0, -step),
    };

/// Handles diagram viewer zoom (`+`, `=`, `-`), reset (`0`), and arrow-key pan
/// events against [chrome] and [view], returning [KeyEventResult.handled] when
/// a viewer shortcut or an active pan axis consumes [event].
///
/// Ignores events while Control, Meta, or Alt is held so host shortcuts retain
/// priority. When [view] is `null`, zoom and reset keys still invoke their
/// callbacks while arrow panning is skipped.
KeyEventResult handleDiagramViewKeyEvent(
  KeyEvent event, {
  required MarkdownChromeMetrics chrome,
  required DiagramViewGeometry? view,
  required ValueChanged<double> onZoomBy,
  required VoidCallback onReset,
  required ValueChanged<Offset> onPanBy,
}) {
  final HardwareKeyboard kb = HardwareKeyboard.instance;
  if (kb.isControlPressed || kb.isMetaPressed || kb.isAltPressed) {
    return KeyEventResult.ignored;
  }
  if (_diagramZoomInPlusActivator.accepts(event, kb) ||
      _diagramZoomInEqualActivator.accepts(event, kb)) {
    onZoomBy(chrome.mermaidZoomStep);
    return KeyEventResult.handled;
  }
  if (_diagramZoomOutMinusActivator.accepts(event, kb)) {
    onZoomBy(1.0 / chrome.mermaidZoomStep);
    return KeyEventResult.handled;
  }
  if (_diagramResetZeroActivator.accepts(event, kb)) {
    onReset();
    return KeyEventResult.handled;
  }
  if (view != null) {
    final AxisDirection? dir = resolveBlockArrowKey(
      event,
      canMoveHorizontally: view.pansHorizontally,
      canMoveVertically: view.pansVertically,
    );
    if (dir != null) {
      onPanBy(diagramPanDeltaForDirection(dir, chrome.scrollbarKeyboardStep));
      return KeyEventResult.handled;
    }
  }
  return KeyEventResult.ignored;
}

/// Resolved zoom semantics labels for a diagram viewer's [Semantics] node.
@immutable
final class DiagramZoomSemantics {
  /// Creates resolved zoom semantics labels.
  const DiagramZoomSemantics({
    required this.value,
    required this.increasedValue,
    required this.decreasedValue,
  });

  /// The current zoom percentage label, or `null` when viewer zoom is disabled.
  final String? value;

  /// The next zoom-in percentage label, or `null` at maximum zoom or when
  /// viewer zoom is disabled.
  final String? increasedValue;

  /// The next zoom-out percentage label, or `null` at fit or when viewer zoom
  /// is disabled.
  final String? decreasedValue;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiagramZoomSemantics &&
          value == other.value &&
          increasedValue == other.increasedValue &&
          decreasedValue == other.decreasedValue;

  @override
  int get hashCode => Object.hash(value, increasedValue, decreasedValue);

  @override
  String toString() =>
      'DiagramZoomSemantics(value: $value, increasedValue: $increasedValue, '
      'decreasedValue: $decreasedValue)';
}

/// Computes `value`, `increasedValue`, and `decreasedValue` semantics labels
/// for [view] under [chrome], returning `null` labels when [enabled] is
/// `false`.
DiagramZoomSemantics resolveDiagramZoomSemantics(
  DiagramViewGeometry view,
  MarkdownChromeMetrics chrome, {
  bool enabled = true,
}) {
  if (!enabled) {
    return const DiagramZoomSemantics(
      value: null,
      increasedValue: null,
      decreasedValue: null,
    );
  }
  final double maxScale = math.max(view.fit, chrome.mermaidMaxZoom);
  return DiagramZoomSemantics(
    value: formatDiagramZoomPercent(view.scale, view.fit),
    increasedValue: view.canZoomIn
        ? formatDiagramZoomPercent(
            math.min(maxScale, view.scale * chrome.mermaidZoomStep),
            view.fit,
          )
        : null,
    decreasedValue: view.canZoomOut
        ? formatDiagramZoomPercent(
            math.max(view.fit, view.scale / chrome.mermaidZoomStep),
            view.fit,
          )
        : null,
  );
}

/// Wraps [child] in a diagram viewer [Semantics] container with resolved zoom
/// labels, zoom increase/decrease actions, pan scroll actions, and the custom
/// actions.
///
/// The custom actions come either from [customSemanticsActions], a map built
/// with the widget, or from [describeCustomSemanticsActions], which the render
/// object calls only when it describes its semantics for a semantics owner,
/// so a view with semantics off builds no map and runs none of the lookups
/// the map needs. Exactly one of the two is given.
Widget buildDiagramViewportSemantics({
  Key? key,
  required String label,
  required DiagramViewGeometry view,
  required MarkdownChromeMetrics chrome,
  required bool viewerEnabled,
  required ValueChanged<double> onZoomBy,
  required ValueChanged<Offset> onPanBy,
  Map<CustomSemanticsAction, VoidCallback>? customSemanticsActions,
  ValueGetter<Map<CustomSemanticsAction, VoidCallback>>?
  describeCustomSemanticsActions,
  required Widget child,
}) {
  assert(
    (customSemanticsActions == null) !=
        (describeCustomSemanticsActions == null),
    'Give either customSemanticsActions or describeCustomSemanticsActions.',
  );
  final DiagramZoomSemantics zoom = resolveDiagramZoomSemantics(
    view,
    chrome,
    enabled: viewerEnabled,
  );
  final SemanticsProperties properties = SemanticsProperties(
    label: label,
    value: zoom.value,
    increasedValue: zoom.increasedValue,
    decreasedValue: zoom.decreasedValue,
    onIncrease: viewerEnabled && view.canZoomIn
        ? () => onZoomBy(chrome.mermaidZoomStep)
        : null,
    onDecrease: viewerEnabled && view.canZoomOut
        ? () => onZoomBy(1.0 / chrome.mermaidZoomStep)
        : null,
    onScrollLeft: viewerEnabled && view.canPanRight
        ? () => onPanBy(Offset(-chrome.scrollbarKeyboardStep, 0.0))
        : null,
    onScrollRight: viewerEnabled && view.canPanLeft
        ? () => onPanBy(Offset(chrome.scrollbarKeyboardStep, 0.0))
        : null,
    onScrollUp: viewerEnabled && view.canPanDown
        ? () => onPanBy(Offset(0.0, -chrome.scrollbarKeyboardStep))
        : null,
    onScrollDown: viewerEnabled && view.canPanUp
        ? () => onPanBy(Offset(0.0, chrome.scrollbarKeyboardStep))
        : null,
    customSemanticsActions: customSemanticsActions,
  );
  if (describeCustomSemanticsActions == null) {
    return Semantics.fromProperties(
      key: key,
      container: true,
      properties: properties,
      child: child,
    );
  }
  return _DescribedActionsSemantics(
    key: key,
    properties: properties,
    describeCustomSemanticsActions: describeCustomSemanticsActions,
    child: child,
  );
}

/// A container [Semantics] whose custom actions are produced by
/// [describeCustomSemanticsActions] when its render object describes its
/// semantics, rather than by a map held in [properties].
final class _DescribedActionsSemantics extends Semantics {
  const _DescribedActionsSemantics({
    super.key,
    required super.properties,
    required this.describeCustomSemanticsActions,
    super.child,
  }) : super.fromProperties(container: true);

  final ValueGetter<Map<CustomSemanticsAction, VoidCallback>>
  describeCustomSemanticsActions;

  @override
  RenderSemanticsAnnotations createRenderObject(BuildContext context) {
    return _RenderDescribedActionsSemantics(
      properties: properties,
      container: container,
      explicitChildNodes: explicitChildNodes,
      excludeSemantics: excludeSemantics,
      blockUserActions: blockUserActions,
      localeForSubtree: localeForSubtree,
      // The label is always set, so the text direction is the ambient one,
      // as for any Semantics that carries text.
      textDirection:
          properties.textDirection ?? Directionality.maybeOf(context),
      describeCustomSemanticsActions: describeCustomSemanticsActions,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSemanticsAnnotations renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _RenderDescribedActionsSemantics)
            .describeCustomSemanticsActions =
        describeCustomSemanticsActions;
  }
}

final class _RenderDescribedActionsSemantics
    extends RenderSemanticsAnnotations {
  _RenderDescribedActionsSemantics({
    required super.properties,
    required super.container,
    required super.explicitChildNodes,
    required super.excludeSemantics,
    required super.blockUserActions,
    required super.localeForSubtree,
    required super.textDirection,
    required this._describeCustomSemanticsActions,
  });

  ValueGetter<Map<CustomSemanticsAction, VoidCallback>>
  _describeCustomSemanticsActions;
  set describeCustomSemanticsActions(
    ValueGetter<Map<CustomSemanticsAction, VoidCallback>> value,
  ) {
    if (identical(_describeCustomSemanticsActions, value)) {
      return;
    }
    _describeCustomSemanticsActions = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    // A render object describes itself when it attaches, with semantics on
    // or off. With no semantics owner nothing reads the actions, and turning
    // semantics on clears every description, so this one is described again
    // with its actions.
    if (owner?.semanticsOwner == null) {
      return;
    }
    config.customSemanticsActions = _describeCustomSemanticsActions();
  }
}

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
double controlRowMinHeight(MarkdownChromeMetrics m) {
  final DiagramControlMetrics metrics = DiagramControlMetrics.fromChrome(m);
  return 2 * metrics.offset + metrics.toolbarHeight;
}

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

  /// Number of [performLayout] passes executed by this render object in debug
  /// builds.
  @visibleForTesting
  int debugLayoutCount = 0;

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
    assert(() {
      debugLayoutCount++;
      return true;
    }());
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

  /// Number of [performLayout] passes executed by this render object in debug
  /// builds.
  @visibleForTesting
  int debugLayoutCount = 0;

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
    assert(() {
      debugLayoutCount++;
      return true;
    }());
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

/// Layout inputs used to resolve a [DiagramViewState] through
/// [resolveDiagramView].
///
/// The diagram card's [LayoutBuilder] stores these once per build so the
/// controls, semantics, cursor, gestures, and keyboard handler all resolve
/// against the same natural size, viewport size, and zoom ceiling.
@immutable
final class DiagramViewInputs {
  /// Creates diagram view resolution inputs.
  const DiagramViewInputs({
    required this.natural,
    required this.viewport,
    required this.fitHeight,
    required this.maxZoom,
  });

  /// The diagram's natural size.
  final Size natural;

  /// The viewport's inner size.
  final Size viewport;

  /// Whether the fit constrains both width and height.
  final bool fitHeight;

  /// The largest allowed scale, in natural-size units.
  final double maxZoom;

  /// Resolves [state] against these inputs via [resolveDiagramView].
  DiagramViewGeometry resolve(DiagramViewState state) => resolveDiagramView(
    natural: natural,
    viewport: viewport,
    fitHeight: fitHeight,
    state: state,
    maxZoom: maxZoom,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiagramViewInputs &&
          natural == other.natural &&
          viewport == other.viewport &&
          fitHeight == other.fitHeight &&
          maxZoom == other.maxZoom;

  @override
  int get hashCode => Object.hash(natural, viewport, fitHeight, maxZoom);

  @override
  String toString() =>
      'DiagramViewInputs(natural: $natural, viewport: $viewport, '
      'fitHeight: $fitHeight, maxZoom: $maxZoom)';
}

/// State controller for a diagram viewer's zoom and focal point.
///
/// Every command resolves against the caller's [DiagramViewInputs] through
/// [resolveDiagramView] and stores the clamped [DiagramViewState] back.
/// Commands whose resolved geometry does not change make no change and notify
/// no listener.
final class DiagramViewController extends ValueNotifier<DiagramViewState> {
  /// Creates a controller starting at [DiagramViewState.fit].
  DiagramViewController() : super(DiagramViewState.fit);

  /// Multiplies the current scale by [factor], clamped to `[fit, maxScale]`,
  /// keeping the diagram point under [anchor] (or the viewport centre when
  /// omitted) fixed whenever the resulting offset is unclamped.
  void zoomBy(double factor, DiagramViewInputs inputs, {Offset? anchor}) {
    if (!factor.isFinite ||
        factor <= 0 ||
        (anchor != null && (!anchor.dx.isFinite || !anchor.dy.isFinite)) ||
        _isEmpty(inputs.natural) ||
        _isEmpty(inputs.viewport)) {
      return;
    }
    final DiagramViewGeometry cur = inputs.resolve(value);
    if (cur.fit <= 0) {
      return;
    }
    final double maxScale = math.max(cur.fit, inputs.maxZoom);
    final double nextScale = (cur.scale * factor).clamp(cur.fit, maxScale);
    if ((nextScale - cur.scale).abs() <= precisionErrorTolerance) {
      return;
    }
    if (nextScale <= cur.fit + precisionErrorTolerance) {
      value = DiagramViewState.fit;
      return;
    }
    final Offset a =
        anchor ?? Offset(inputs.viewport.width / 2, inputs.viewport.height / 2);
    final double uX =
        (a.dx - cur.offset.dx) / (inputs.natural.width * cur.scale);
    final double uY =
        (a.dy - cur.offset.dy) / (inputs.natural.height * cur.scale);
    final Size nextContent = inputs.natural * nextScale;
    final double w = inputs.viewport.width;
    final double h = inputs.viewport.height;
    final double cw = nextContent.width;
    final double ch = nextContent.height;
    final double focusX;
    if (cw > w + precisionErrorTolerance) {
      final double clampedDx = (a.dx - uX * cw).clamp(w - cw, 0.0);
      focusX = ((w / 2 - clampedDx) / cw).clamp(0.0, 1.0);
    } else {
      focusX = uX.clamp(0.0, 1.0);
    }
    final double focusY;
    if (ch > h + precisionErrorTolerance) {
      final double clampedDy = (a.dy - uY * ch).clamp(h - ch, 0.0);
      focusY = ((h / 2 - clampedDy) / ch).clamp(0.0, 1.0);
    } else {
      focusY = uY.clamp(0.0, 1.0);
    }
    final DiagramViewState nextState = DiagramViewState(
      zoom: math.max(1.0, nextScale / cur.fit),
      focus: Offset(focusX, focusY),
    );
    final DiagramViewGeometry nextGeom = inputs.resolve(nextState);
    if ((nextGeom.scale - cur.scale).abs() <= precisionErrorTolerance &&
        (nextGeom.offset - cur.offset).distance <= precisionErrorTolerance) {
      return;
    }
    value = nextState;
  }

  /// Shifts the diagram's painted offset by [delta] in viewport pixels,
  /// clamped on each panning axis so no gap opens at either edge.
  void panBy(Offset delta, DiagramViewInputs inputs) {
    if (!delta.dx.isFinite ||
        !delta.dy.isFinite ||
        _isEmpty(inputs.natural) ||
        _isEmpty(inputs.viewport)) {
      return;
    }
    final DiagramViewGeometry cur = inputs.resolve(value);
    final Size content = inputs.natural * cur.scale;
    final double nextDx = cur.pansHorizontally
        ? (cur.offset.dx + delta.dx).clamp(
            inputs.viewport.width - content.width,
            0.0,
          )
        : cur.offset.dx;
    final double nextDy = cur.pansVertically
        ? (cur.offset.dy + delta.dy).clamp(
            inputs.viewport.height - content.height,
            0.0,
          )
        : cur.offset.dy;
    if ((nextDx - cur.offset.dx).abs() <= precisionErrorTolerance &&
        (nextDy - cur.offset.dy).abs() <= precisionErrorTolerance) {
      return;
    }
    final Offset nextFocus = Offset(
      cur.pansHorizontally
          ? ((inputs.viewport.width / 2 - nextDx) / content.width).clamp(
              0.0,
              1.0,
            )
          : value.focus.dx,
      cur.pansVertically
          ? ((inputs.viewport.height / 2 - nextDy) / content.height).clamp(
              0.0,
              1.0,
            )
          : value.focus.dy,
    );
    value = DiagramViewState(zoom: value.zoom, focus: nextFocus);
  }

  /// Resets the view to [DiagramViewState.fit], notifying only if the state
  /// changes.
  void reset() {
    if (value == DiagramViewState.fit) {
      return;
    }
    value = DiagramViewState.fit;
  }
}

/// Vector glyph shapes drawn by [DiagramGlyphPainter] for diagram viewer
/// controls.
enum DiagramGlyph {
  /// Plus sign for zoom in.
  plus,

  /// Minus sign for zoom out.
  minus,

  /// Circular arrow for reset view.
  reset,

  /// Upward chevron for pan up.
  chevronUp,

  /// Downward chevron for pan down.
  chevronDown,

  /// Leftward chevron for pan left.
  chevronLeft,

  /// Rightward chevron for pan right.
  chevronRight,

  /// Outward corner arrows for expand diagram.
  expand,

  /// Overlapping sheets for copy source.
  copy,

  /// Checkmark for copied confirmation.
  check,

  /// Cross mark for closing the expanded view.
  close,
}

/// Interactive controls offered by the diagram viewer toolbar and pad.
enum DiagramControlKind {
  /// Zoom in one step.
  zoomIn(DiagramGlyph.plus),

  /// Zoom out one step.
  zoomOut(DiagramGlyph.minus),

  /// Reset zoom and pan to fit.
  reset(DiagramGlyph.reset),

  /// Pan toward the top of the diagram.
  panUp(DiagramGlyph.chevronUp),

  /// Pan toward the bottom of the diagram.
  panDown(DiagramGlyph.chevronDown),

  /// Pan toward the left of the diagram.
  panLeft(DiagramGlyph.chevronLeft),

  /// Pan toward the right of the diagram.
  panRight(DiagramGlyph.chevronRight),

  /// Open the expanded view or invoke the host expand callback.
  expand(DiagramGlyph.expand),

  /// Copy the diagram source to the clipboard.
  copy(DiagramGlyph.copy),

  /// Confirmation state shown briefly after copying.
  copied(DiagramGlyph.check),

  /// Close the expanded diagram view.
  close(DiagramGlyph.close);

  const DiagramControlKind(this.glyph);

  /// The vector glyph painted for this control.
  final DiagramGlyph glyph;
}

/// Geometry metrics consumed by [resolveDiagramControls].
@immutable
final class DiagramControlMetrics {
  /// Creates diagram control geometry metrics.
  const DiagramControlMetrics({
    required this.size,
    required this.gap,
    required this.offset,
    required this.paddingHorizontal,
    required this.paddingVertical,
    required this.borderWidth,
  });

  /// Extracts viewer control metrics from [MarkdownChromeMetrics], zeroing
  /// [borderWidth] when [MarkdownChromeMetrics.cardBorderWidth] draws no line.
  factory DiagramControlMetrics.fromChrome(MarkdownChromeMetrics m) =>
      DiagramControlMetrics(
        size: m.mermaidControlSize,
        gap: m.mermaidControlGap,
        offset: m.mermaidToolbarOffset,
        paddingHorizontal: m.mermaidToolbarPaddingHorizontal,
        paddingVertical: m.mermaidToolbarPaddingVertical,
        borderWidth: themeDrawsLine(m.cardBorderWidth)
            ? m.cardBorderWidth
            : 0.0,
      );

  /// Side length of each square control button.
  final double size;

  /// Gap between adjacent control buttons.
  final double gap;

  /// Inset of control groups from the card edges.
  final double offset;

  /// Horizontal inner padding of control containers.
  final double paddingHorizontal;

  /// Vertical inner padding of control containers.
  final double paddingVertical;

  /// Border width of control containers (`0` when no border line is drawn).
  final double borderWidth;

  /// Outer height (including vertical padding and border) of a single-row
  /// control toolbar.
  double get toolbarHeight => size + 2 * (paddingVertical + borderWidth);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiagramControlMetrics &&
          size == other.size &&
          gap == other.gap &&
          offset == other.offset &&
          paddingHorizontal == other.paddingHorizontal &&
          paddingVertical == other.paddingVertical &&
          borderWidth == other.borderWidth;

  @override
  int get hashCode => Object.hash(
    size,
    gap,
    offset,
    paddingHorizontal,
    paddingVertical,
    borderWidth,
  );
}

/// Control placement returned by [resolveDiagramControls].
@immutable
final class DiagramControlsLayout {
  const DiagramControlsLayout._({
    required this.isCompact,
    required this.toolbarControls,
    required this.padRows,
    required this.toolbarSize,
    required this.padSize,
  });

  /// Whether the controls collapsed into one top-end row instead of a separate
  /// top-end toolbar and bottom-end 3×3 pad.
  final bool isCompact;

  /// Controls placed in the top-end row, in logical start-to-end order.
  final List<DiagramControlKind> toolbarControls;

  /// The 3×3 pad grid at the bottom-end corner in full layout, or empty when
  /// no pad is placed. Empty grid cells are `null`.
  final List<List<DiagramControlKind?>> padRows;

  /// Whether a bottom-end 3×3 pad is placed.
  bool get hasPad => padRows.isNotEmpty;

  /// Outer size (including padding and border) of the top-end toolbar row.
  final Size toolbarSize;

  /// Outer size (including padding and border) of the bottom-end 3×3 pad, or
  /// [Size.zero] when [hasPad] is `false`.
  final Size padSize;
}

const List<List<DiagramControlKind?>> _fullPadRows =
    <List<DiagramControlKind?>>[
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
    ];

/// Resolves whether a diagram card of [card] size uses the full two-group
/// control layout (top-end toolbar plus bottom-end 3×3 pad) or a single
/// compact top-end row with progressive pruning as width narrows.
///
/// When [padOffered] is `false`, returns a non-compact layout with only the
/// top-end toolbar and no pad. When compact mode narrows below the full row,
/// pan arrows drop first, then zoom and reset, while Expand (when
/// [expandOffered]) and Copy always remain.
DiagramControlsLayout resolveDiagramControls({
  required Size card,
  required DiagramControlMetrics metrics,
  required bool padOffered,
  required bool expandOffered,
}) {
  final double size = metrics.size;
  final double gap = metrics.gap;
  final double offset = metrics.offset;
  final double padH = metrics.paddingHorizontal;
  final double padV = metrics.paddingVertical;
  final double border = metrics.borderWidth;

  double rowWidth(int count) =>
      count == 0 ? 0.0 : count * size + (count - 1) * gap + 2 * (padH + border);

  final double toolbarHeight = metrics.toolbarHeight;
  final List<DiagramControlKind> baseToolbar =
      List<DiagramControlKind>.unmodifiable(<DiagramControlKind>[
        if (expandOffered) DiagramControlKind.expand,
        DiagramControlKind.copy,
      ]);
  final double baseToolbarWidth = rowWidth(baseToolbar.length);

  if (!padOffered) {
    return DiagramControlsLayout._(
      isCompact: false,
      toolbarControls: baseToolbar,
      padRows: const <List<DiagramControlKind?>>[],
      toolbarSize: Size(baseToolbarWidth, toolbarHeight),
      padSize: Size.zero,
    );
  }

  final double padHeight = 3 * size + 2 * gap + 2 * (padV + border);
  final double padWidth = 3 * size + 2 * gap + 2 * (padH + border);
  final bool fullFits =
      card.height >=
          3 * offset + toolbarHeight + padHeight - precisionErrorTolerance &&
      card.width >=
          2 * offset +
              math.max(baseToolbarWidth, padWidth) -
              precisionErrorTolerance;

  if (fullFits) {
    return DiagramControlsLayout._(
      isCompact: false,
      toolbarControls: baseToolbar,
      padRows: _fullPadRows,
      toolbarSize: Size(baseToolbarWidth, toolbarHeight),
      padSize: Size(padWidth, padHeight),
    );
  }

  final List<DiagramControlKind> allCompact =
      List<DiagramControlKind>.unmodifiable(<DiagramControlKind>[
        DiagramControlKind.zoomOut,
        DiagramControlKind.zoomIn,
        DiagramControlKind.reset,
        DiagramControlKind.panLeft,
        DiagramControlKind.panUp,
        DiagramControlKind.panDown,
        DiagramControlKind.panRight,
        ...baseToolbar,
      ]);
  final double allCompactWidth = rowWidth(allCompact.length);
  if (2 * offset + allCompactWidth <= card.width + precisionErrorTolerance) {
    return DiagramControlsLayout._(
      isCompact: true,
      toolbarControls: allCompact,
      padRows: const <List<DiagramControlKind?>>[],
      toolbarSize: Size(allCompactWidth, toolbarHeight),
      padSize: Size.zero,
    );
  }

  final List<DiagramControlKind> zoomOnlyCompact =
      List<DiagramControlKind>.unmodifiable(<DiagramControlKind>[
        DiagramControlKind.zoomOut,
        DiagramControlKind.zoomIn,
        DiagramControlKind.reset,
        ...baseToolbar,
      ]);
  final double zoomOnlyWidth = rowWidth(zoomOnlyCompact.length);
  if (2 * offset + zoomOnlyWidth <= card.width + precisionErrorTolerance) {
    return DiagramControlsLayout._(
      isCompact: true,
      toolbarControls: zoomOnlyCompact,
      padRows: const <List<DiagramControlKind?>>[],
      toolbarSize: Size(zoomOnlyWidth, toolbarHeight),
      padSize: Size.zero,
    );
  }

  return DiagramControlsLayout._(
    isCompact: true,
    toolbarControls: baseToolbar,
    padRows: const <List<DiagramControlKind?>>[],
    toolbarSize: Size(baseToolbarWidth, toolbarHeight),
    padSize: Size.zero,
  );
}

/// Paints crisp stroke-based vector glyphs for diagram viewer controls without
/// any icon-font dependency.
final class DiagramGlyphPainter extends CustomPainter {
  /// Creates a painter for [glyph] in [color], scaling stroke weight from
  /// [controlSize] (or the painted box's shortest side when omitted).
  const DiagramGlyphPainter({
    required this.glyph,
    required this.color,
    this.controlSize,
  });

  /// Which viewer glyph to paint.
  final DiagramGlyph glyph;

  /// Stroke colour for the glyph.
  final Color color;

  /// Reference control size (`mermaidControlSize`) used for proportional
  /// stroke thickness; falls back to `size.shortestSide` when `null`.
  final double? controlSize;

  @override
  void paint(Canvas canvas, Size size) {
    if (_isEmpty(size)) {
      return;
    }
    final double side = size.shortestSide;
    final double refSize = controlSize ?? side;
    final double weight = refSize.isFinite && refSize > 0
        ? (refSize * 0.062).clamp(1.25, 2.5)
        : 0.0;
    if (themeDrawsLine(weight)) {
      final Paint paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = weight
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final double cx = size.width / 2;
      final double cy = size.height / 2;
      final double r = side * 0.24;

      switch (glyph) {
        case DiagramGlyph.plus:
          canvas.drawLine(Offset(cx - r, cy), Offset(cx + r, cy), paint);
          canvas.drawLine(Offset(cx, cy - r), Offset(cx, cy + r), paint);
        case DiagramGlyph.minus:
          canvas.drawLine(Offset(cx - r, cy), Offset(cx + r, cy), paint);
        case DiagramGlyph.reset:
          final double arcR = r * 0.92;
          const double startAngle = math.pi * 0.22;
          const double sweepAngle = math.pi * 1.52;
          const double endAngle = startAngle + sweepAngle;
          final Path path = Path()
            ..addArc(
              Rect.fromCircle(center: Offset(cx, cy), radius: arcR),
              startAngle,
              sweepAngle,
            );
          final double ex = cx + arcR * math.cos(endAngle);
          final double ey = cy + arcR * math.sin(endAngle);
          const double backAngle = endAngle - math.pi / 2;
          final double head = r * 0.5;
          path
            ..moveTo(
              ex + head * math.cos(backAngle - 0.55),
              ey + head * math.sin(backAngle - 0.55),
            )
            ..lineTo(ex, ey)
            ..lineTo(
              ex + head * math.cos(backAngle + 0.55),
              ey + head * math.sin(backAngle + 0.55),
            );
          canvas.drawPath(path, paint);
        case DiagramGlyph.chevronUp:
          final double w = r * 0.92;
          final double h = r * 0.48;
          final Path path = Path()
            ..moveTo(cx - w, cy + h)
            ..lineTo(cx, cy - h)
            ..lineTo(cx + w, cy + h);
          canvas.drawPath(path, paint);
        case DiagramGlyph.chevronDown:
          final double w = r * 0.92;
          final double h = r * 0.48;
          final Path path = Path()
            ..moveTo(cx - w, cy - h)
            ..lineTo(cx, cy + h)
            ..lineTo(cx + w, cy - h);
          canvas.drawPath(path, paint);
        case DiagramGlyph.chevronLeft:
          final double w = r * 0.48;
          final double h = r * 0.92;
          final Path path = Path()
            ..moveTo(cx + w, cy - h)
            ..lineTo(cx - w, cy)
            ..lineTo(cx + w, cy + h);
          canvas.drawPath(path, paint);
        case DiagramGlyph.chevronRight:
          final double w = r * 0.48;
          final double h = r * 0.92;
          final Path path = Path()
            ..moveTo(cx - w, cy - h)
            ..lineTo(cx + w, cy)
            ..lineTo(cx - w, cy + h);
          canvas.drawPath(path, paint);
        case DiagramGlyph.expand:
          final Path path = Path()
            ..moveTo(cx + r * 0.25, cy - r)
            ..lineTo(cx + r, cy - r)
            ..lineTo(cx + r, cy - r * 0.25)
            ..moveTo(cx + r, cy - r)
            ..lineTo(cx + r * 0.22, cy - r * 0.22)
            ..moveTo(cx - r * 0.25, cy + r)
            ..lineTo(cx - r, cy + r)
            ..lineTo(cx - r, cy + r * 0.25)
            ..moveTo(cx - r, cy + r)
            ..lineTo(cx - r * 0.22, cy + r * 0.22);
          canvas.drawPath(path, paint);
        case DiagramGlyph.copy:
          final double radius = r * 0.22;
          final Rect front = Rect.fromLTRB(
            cx - r * 0.32,
            cy - r * 0.32,
            cx + r,
            cy + r,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(front, Radius.circular(radius)),
            paint,
          );
          final Path back = Path()
            ..moveTo(cx - r * 0.32, cy + r * 0.36)
            ..lineTo(cx - r + radius, cy + r * 0.36)
            ..quadraticBezierTo(
              cx - r,
              cy + r * 0.36,
              cx - r,
              cy + r * 0.36 - radius,
            )
            ..lineTo(cx - r, cy - r + radius)
            ..quadraticBezierTo(cx - r, cy - r, cx - r + radius, cy - r)
            ..lineTo(cx + r * 0.36 - radius, cy - r)
            ..quadraticBezierTo(
              cx + r * 0.36,
              cy - r,
              cx + r * 0.36,
              cy - r + radius,
            )
            ..lineTo(cx + r * 0.36, cy - r * 0.32);
          canvas.drawPath(back, paint);
        case DiagramGlyph.check:
          final Path path = Path()
            ..moveTo(cx - r * 0.95, cy + r * 0.05)
            ..lineTo(cx - r * 0.22, cy + r * 0.78)
            ..lineTo(cx + r * 0.98, cy - r * 0.68);
          canvas.drawPath(path, paint);
        case DiagramGlyph.close:
          final double d = r * 0.85;
          canvas.drawLine(
            Offset(cx - d, cy - d),
            Offset(cx + d, cy + d),
            paint,
          );
          canvas.drawLine(
            Offset(cx + d, cy - d),
            Offset(cx - d, cy + d),
            paint,
          );
      }
    }
  }

  @override
  bool shouldRepaint(covariant DiagramGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.controlSize != controlSize;
}
