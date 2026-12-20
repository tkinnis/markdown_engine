import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'find_highlight.dart' show MarkdownFillSource;
import 'float_flow.dart'
    show
        DryPlacedFloats,
        FloatExclusions,
        MarkdownFlowBox,
        MarkdownFlowConstraints,
        decorationExclusionsOf,
        flowChildOf,
        paintOutsideFloats;
import 'row_repaint.dart'
    show
        MarkdownLastBaselineBox,
        layoutPaddedInFlow,
        markdownDryPaddedLastBaseline,
        markdownLastBaselineOf;

/// The one box a block container draws its inset and chrome with: the space
/// between its edge and its content, the decoration painted behind that
/// content, and whether it takes the full width it is offered.
///
/// [padding] is the whole inset. A border drawn by [decoration] lies inside
/// that inset, so its width is counted once, in [padding], and is not added a
/// second time from the decoration's own padding.
class MarkdownFlowPadding extends SingleChildRenderObjectWidget {
  /// Creates a container box with the inset [padding].
  const MarkdownFlowPadding({
    super.key,
    required this.padding,
    this.decoration,
    this.expandWidth = false,
    super.child,
  });

  /// The whole inset between this box's edge and [child], any border width
  /// included.
  final EdgeInsetsGeometry padding;

  /// The decoration painted behind [child] across the whole box, or `null`
  /// for none.
  final BoxDecoration? decoration;

  /// Whether this box takes the full bounded width it is offered instead of
  /// its child's width plus [padding].
  final bool expandWidth;

  @override
  RenderMarkdownFlowPadding createRenderObject(BuildContext context) =>
      RenderMarkdownFlowPadding(
        padding: padding,
        decoration: decoration,
        expandWidth: expandWidth,
        textDirection: Directionality.maybeOf(context),
        configuration: _configurationFor(context, decoration),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownFlowPadding renderObject,
  ) {
    renderObject
      ..padding = padding
      ..decoration = decoration
      ..expandWidth = expandWidth
      ..textDirection = Directionality.maybeOf(context)
      ..configuration = _configurationFor(context, decoration);
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<EdgeInsetsGeometry>('padding', padding))
      ..add(
        DiagnosticsProperty<BoxDecoration>(
          'decoration',
          decoration,
          defaultValue: null,
        ),
      )
      ..add(
        FlagProperty(
          'expandWidth',
          value: expandWidth,
          ifTrue: 'expands width',
        ),
      );
  }
}

/// The image configuration a decoration paints with: the local one when the
/// decoration holds an image, and the empty one otherwise, so a container
/// without an image reads no media query or asset bundle.
ImageConfiguration _configurationFor(
  BuildContext context,
  BoxDecoration? decoration,
) => decoration?.image != null
    ? createLocalImageConfiguration(context)
    : ImageConfiguration.empty;

/// The render box of [MarkdownFlowPadding]: a [RenderPadding] that paints an
/// optional [decoration] behind its child and, with [expandWidth], takes the
/// full bounded width it is offered.
///
/// With [expandWidth] and a bounded incoming width, the child is laid out at
/// that width less the horizontal [padding]; with an unbounded incoming
/// width, layout is [RenderPadding]'s. Intrinsic widths are always
/// [RenderPadding]'s: the child's intrinsic width plus the horizontal
/// [padding].
///
/// Under [MarkdownFlowConstraints] it is a block container of a flow of
/// floats: it passes the floats it receives on to its child, moved by its
/// padding, and reports the floats its child placed ([placedFloats]). Its
/// [decoration] is painted outside the images of the floats it received and
/// of those its child placed ([paintOutsideFloats]).
class RenderMarkdownFlowPadding extends RenderPadding
    implements MarkdownFillSource, MarkdownLastBaselineBox, MarkdownFlowBox {
  /// Creates the render box of a container inset by [padding].
  RenderMarkdownFlowPadding({
    required super.padding,
    this._decoration,
    this._expandWidth = false,
    super.textDirection,
    this._configuration = ImageConfiguration.empty,
    super.child,
  });

  BoxPainter? _painter;

  /// The decoration painted behind the child across the whole box.
  BoxDecoration? get decoration => _decoration;
  BoxDecoration? _decoration;
  set decoration(BoxDecoration? value) {
    if (value == _decoration) {
      return;
    }
    _painter?.dispose();
    _painter = null;
    _decoration = value;
    markNeedsPaint();
  }

  /// Whether this box takes the full bounded width it is offered.
  bool get expandWidth => _expandWidth;
  bool _expandWidth;
  set expandWidth(bool value) {
    if (value == _expandWidth) {
      return;
    }
    _expandWidth = value;
    markNeedsLayout();
  }

  /// The image configuration [decoration] paints with; this box adds its size
  /// and [textDirection] when painting.
  ImageConfiguration get configuration => _configuration;
  ImageConfiguration _configuration;
  set configuration(ImageConfiguration value) {
    if (value == _configuration) {
      return;
    }
    _configuration = value;
    markNeedsPaint();
  }

  EdgeInsets get _resolved => padding.resolve(textDirection);

  /// [constraints] with the width tightened to its maximum when this box
  /// expands and that maximum is bounded, and [constraints] itself otherwise.
  BoxConstraints _effective(BoxConstraints constraints) =>
      _expandWidth && constraints.hasBoundedWidth
      ? constraints.tighten(width: constraints.maxWidth)
      : constraints;

  final DryPlacedFloats _dryFloats = DryPlacedFloats();

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      _dryFloats.read(this, constraints);

  @override
  void markNeedsLayout() {
    _dryFloats.clear();
    super.markNeedsLayout();
  }

  @override
  @protected
  Size computeDryLayout(covariant BoxConstraints constraints) {
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final ({Size size, FloatExclusions placed}) laid = layoutPaddedInFlow(
        this,
        constraints,
        _resolved,
        expandWidth: _expandWidth,
        dry: true,
      );
      _dryFloats.record(constraints, laid.placed);
      return laid.size;
    }
    return super.computeDryLayout(_effective(constraints));
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => super.computeDryBaseline(_effective(constraints), baseline);

  FloatExclusions _placedFloats = FloatExclusions.none;

  @override
  FloatExclusions get placedFloats => _placedFloats;

  @override
  double get firstLineStartInset {
    final RenderBox? child = this.child;
    if (child == null) {
      return 0.0;
    }
    final RenderBox flow = flowChildOf(child);
    return flow is MarkdownFlowBox
        ? (flow as MarkdownFlowBox).firstLineStartInset
        : 0.0;
  }

  @override
  void performLayout() {
    final BoxConstraints constraints = this.constraints;
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final ({Size size, FloatExclusions placed}) laid = layoutPaddedInFlow(
        this,
        constraints,
        _resolved,
        expandWidth: _expandWidth,
      );
      size = laid.size;
      _placedFloats = laid.placed;
      return;
    }
    _placedFloats = FloatExclusions.none;
    if (!_expandWidth || !constraints.hasBoundedWidth) {
      super.performLayout();
      return;
    }
    final BoxConstraints effective = _effective(constraints);
    final EdgeInsets resolved = _resolved;
    final RenderBox? child = this.child;
    if (child == null) {
      size = effective.constrain(Size(resolved.horizontal, resolved.vertical));
      return;
    }
    child.layout(effective.deflate(resolved), parentUsesSize: true);
    (child.parentData! as BoxParentData).offset = Offset(
      resolved.left,
      resolved.top,
    );
    size = effective.constrain(
      Size(
        resolved.horizontal + child.size.width,
        resolved.vertical + child.size.height,
      ),
    );
  }

  @override
  bool hitTestSelf(Offset position) {
    final BoxDecoration? decoration = _decoration;
    return decoration != null &&
        decoration.hitTest(size, position, textDirection: textDirection);
  }

  /// The colour of [decoration], which this box paints behind its child
  /// across the whole box.
  @override
  Color? fillBehind(RenderObject child) => _decoration?.color;

  /// The child's last line box baseline, offset by the top of [padding].
  @override
  double? get lastAlphabeticBaseline {
    final RenderBox? child = this.child;
    if (child == null) {
      return null;
    }
    final double? baseline = markdownLastBaselineOf(child);
    return baseline == null
        ? null
        : (child.parentData! as BoxParentData).offset.dy + baseline;
  }

  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) =>
      markdownDryPaddedLastBaseline(child, _resolved, _effective(constraints));

  @override
  void paint(PaintingContext context, Offset offset) {
    final BoxDecoration? decoration = _decoration;
    if (decoration != null) {
      final BoxPainter painter = _painter ??= decoration.createBoxPainter(
        markNeedsPaint,
      );
      final Canvas canvas = context.canvas;
      final ImageConfiguration configuration = _configuration.copyWith(
        size: size,
        textDirection: textDirection,
      );
      paintOutsideFloats(
        canvas,
        decorationExclusionsOf(constraints, _placedFloats).translate(offset),
        () => painter.paint(canvas, offset, configuration),
      );
      if (decoration.isComplex) {
        context.setIsComplexHint();
      }
    }
    super.paint(context, offset);
  }

  @override
  void detach() {
    _painter?.dispose();
    _painter = null;
    super.detach();
    markNeedsPaint();
  }

  @override
  void dispose() {
    _painter?.dispose();
    _painter = null;
    super.dispose();
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(
        DiagnosticsProperty<BoxDecoration>(
          'decoration',
          _decoration,
          defaultValue: null,
        ),
      )
      ..add(
        FlagProperty(
          'expandWidth',
          value: _expandWidth,
          ifTrue: 'expands width',
        ),
      );
  }
}

/// A rule its container draws across the width it is given, such as a
/// heading's divider, the line between a `details` summary and its body or
/// the footnote section's rule, painted outside the images of the floats
/// beside it.
///
/// [child] draws the rule. To a flow of floats this box is a block that lays
/// itself out beside them at its full width and places none, so the rule
/// spans the column as without floats, and the floats' images are drawn above
/// it, as a browser draws a float above a block's border.
class MarkdownFlowRule extends SingleChildRenderObjectWidget {
  /// Creates the box around the rule [child].
  const MarkdownFlowRule({super.key, required Widget super.child});

  @override
  RenderMarkdownFlowRule createRenderObject(BuildContext context) =>
      RenderMarkdownFlowRule();
}

/// The render box of [MarkdownFlowRule]: a proxy that lays its child out
/// with its own constraints and paints it outside the images of the floats
/// those constraints carry.
class RenderMarkdownFlowRule extends RenderProxyBox implements MarkdownFlowBox {
  /// Creates the render box around a rule.
  RenderMarkdownFlowRule();

  @override
  FloatExclusions get placedFloats => FloatExclusions.none;

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      FloatExclusions.none;

  @override
  double get firstLineStartInset => 0.0;

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null) {
      return;
    }
    paintOutsideFloats(
      context.canvas,
      decorationExclusionsOf(constraints).translate(offset),
      () => context.paintChild(child, offset),
    );
  }
}
