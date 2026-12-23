import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'fast_text.dart' show resolveNestedInset;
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
        markdownDryLastBaselineOf,
        markdownDryPaddedLastBaseline,
        markdownLastBaselineOf;

/// The horizontal inset budget a container uses to decide whether a
/// [MarkdownFlowPadding] keeps its end padding at a given bounded width.
///
/// [resolveNestedInset] keeps end padding when the incoming width covers
/// `decisionFixed + decisionYieldable + requiredBelow`, and drops the box's
/// own end padding down to any end border inset of
/// [MarkdownFlowPadding.decoration] otherwise. Separating `decisionFixed` and
/// `decisionYieldable` from the box's own padding lets sibling rows with
/// distinct horizontal paddings (such as a `<details>` summary row and its
/// body row) decide from one shared budget and align their yielded end edges.
typedef MarkdownFlowYieldSpec = ({
  double decisionFixed,
  double decisionYieldable,
  double requiredBelow,
});

/// The one box a block container draws its inset and chrome with: the space
/// between its edge and its content, the decoration painted behind that
/// content, whether it takes the full width it is offered, and an optional
/// [yieldSpec] that lets it give up its end padding when horizontal room is
/// tight while keeping any end border drawn by [decoration].
///
/// [padding] is the whole inset. A border drawn by [decoration] lies inside
/// that inset, so its width is counted once, in [padding], and is not added a
/// second time from the decoration's own padding. When [yieldSpec] is set and
/// the incoming width is bounded, [resolveNestedInset] decides whether the box
/// keeps its end padding regardless of [expandWidth]; when it yields, the
/// directional end side (`right` in left-to-right, `left` in right-to-left)
/// clamps to the resolved end border inset of [decoration], and unbounded
/// incoming widths keep the full [padding].
class MarkdownFlowPadding extends SingleChildRenderObjectWidget {
  /// Creates a container box with the inset [padding].
  const MarkdownFlowPadding({
    super.key,
    required this.padding,
    this.decoration,
    this.expandWidth = false,
    this.yieldSpec,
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

  /// The horizontal budget that determines whether this box drops its end
  /// padding at tight widths, or `null` to always keep the full [padding].
  final MarkdownFlowYieldSpec? yieldSpec;

  @override
  RenderMarkdownFlowPadding createRenderObject(BuildContext context) =>
      RenderMarkdownFlowPadding(
        padding: padding,
        decoration: decoration,
        expandWidth: expandWidth,
        yieldSpec: yieldSpec,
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
      ..yieldSpec = yieldSpec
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
      )
      ..add(
        DiagnosticsProperty<MarkdownFlowYieldSpec>(
          'yieldSpec',
          yieldSpec,
          defaultValue: null,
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
/// optional [decoration] behind its child, optionally takes the full bounded
/// width it is offered with [expandWidth], and optionally gives up its end
/// padding under [yieldSpec] while retaining any end border inset of
/// [decoration].
///
/// With [expandWidth] and a bounded incoming width, the child is laid out at
/// that width less the effective horizontal padding; with [yieldSpec] set and
/// a bounded incoming width, the child is laid out with the width-resolved
/// padding even when [expandWidth] is `false`. With an unbounded incoming
/// width, or when both [expandWidth] is `false` and [yieldSpec] is `null`,
/// layout keeps the full [padding] through [RenderPadding]. Maximum intrinsic
/// width always keeps the full horizontal [padding], while minimum intrinsic
/// width, intrinsic heights, dry layout, dry baselines,
/// [computeDryLastAlphabeticBaseline], and layout use the width-resolved
/// padding when [yieldSpec] is set.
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
    this._yieldSpec,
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
    final EdgeInsetsGeometry? previousPadding = _decoration?.padding;
    _painter?.dispose();
    _painter = null;
    _decoration = value;
    if (_yieldSpec != null && value?.padding != previousPadding) {
      markNeedsLayout();
    }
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

  /// The horizontal budget that determines whether this box drops its end
  /// padding at tight widths, or `null` to always keep the full [padding].
  MarkdownFlowYieldSpec? get yieldSpec => _yieldSpec;
  MarkdownFlowYieldSpec? _yieldSpec;
  set yieldSpec(MarkdownFlowYieldSpec? value) {
    if (value == _yieldSpec) {
      return;
    }
    _yieldSpec = value;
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

  /// The effective padding at incoming width [maxWidth]: [_resolved] when
  /// [_yieldSpec] is unset, [maxWidth] is unbounded, or [resolveNestedInset]
  /// keeps the end inset; otherwise [_resolved] with its directional end side
  /// clamped down to the decoration's own end border inset.
  EdgeInsets _paddingForWidth(double maxWidth) {
    final MarkdownFlowYieldSpec? spec = _yieldSpec;
    if (spec == null || !maxWidth.isFinite) {
      return _resolved;
    }
    final EdgeInsets resolved = _resolved;
    final ({double childWidth, bool keepsEnd}) decision = resolveNestedInset(
      width: maxWidth,
      fixed: spec.decisionFixed,
      yieldable: spec.decisionYieldable,
      requiredBelow: spec.requiredBelow,
    );
    if (decision.keepsEnd) {
      return resolved;
    }
    final TextDirection direction = textDirection ?? TextDirection.ltr;
    final EdgeInsets borderInsets = _decoration == null
        ? EdgeInsets.zero
        : _decoration!.padding.resolve(direction);
    return switch (direction) {
      TextDirection.ltr => resolved.copyWith(
        right: math.min(resolved.right, borderInsets.right),
      ),
      TextDirection.rtl => resolved.copyWith(
        left: math.min(resolved.left, borderInsets.left),
      ),
    };
  }

  /// [constraints] with the width tightened to its maximum when this box
  /// expands and that maximum is bounded, and [constraints] itself otherwise.
  BoxConstraints _effective(BoxConstraints constraints) =>
      _expandWidth && constraints.hasBoundedWidth
      ? constraints.tighten(width: constraints.maxWidth)
      : constraints;

  /// The child constraints matching [performLayout] for [child] under
  /// [constraints] with effective [resolved] padding.
  BoxConstraints _dryChildConstraints(
    RenderBox child,
    BoxConstraints constraints,
    EdgeInsets resolved,
  ) {
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final double width = math.max(
        0.0,
        constraints.maxWidth - resolved.horizontal,
      );
      final BoxConstraints inner = constraints
          .deflate(resolved)
          .copyWith(minHeight: 0.0);
      final bool flows = flowChildOf(child) is MarkdownFlowBox;
      final BoxConstraints plain = flows || _expandWidth
          ? BoxConstraints(
              minWidth: width,
              maxWidth: width,
              maxHeight: inner.maxHeight,
            )
          : inner;
      if (flows) {
        return MarkdownFlowConstraints.from(
          plain,
          exclusions: constraints.exclusions.translate(
            -Offset(resolved.left, resolved.top),
          ),
        );
      }
      return plain;
    }
    return _effective(constraints).deflate(resolved);
  }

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
  double computeMinIntrinsicWidth(double height) {
    if (_yieldSpec == null) {
      return super.computeMinIntrinsicWidth(height);
    }
    final EdgeInsets base = _resolved;
    final RenderBox? child = this.child;
    final double childMin = child == null
        ? 0.0
        : child.getMinIntrinsicWidth(math.max(0.0, height - base.vertical));
    return _paddingForWidth(base.horizontal + childMin).horizontal + childMin;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    if (_yieldSpec == null) {
      return super.computeMinIntrinsicHeight(width);
    }
    final EdgeInsets resolved = _paddingForWidth(width);
    final RenderBox? child = this.child;
    if (child == null) {
      return resolved.vertical;
    }
    return child.getMinIntrinsicHeight(
          math.max(0.0, width - resolved.horizontal),
        ) +
        resolved.vertical;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    if (_yieldSpec == null) {
      return super.computeMaxIntrinsicHeight(width);
    }
    final EdgeInsets resolved = _paddingForWidth(width);
    final RenderBox? child = this.child;
    if (child == null) {
      return resolved.vertical;
    }
    return child.getMaxIntrinsicHeight(
          math.max(0.0, width - resolved.horizontal),
        ) +
        resolved.vertical;
  }

  @override
  @protected
  Size computeDryLayout(covariant BoxConstraints constraints) {
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final ({Size size, FloatExclusions placed}) laid = layoutPaddedInFlow(
        this,
        constraints,
        _paddingForWidth(constraints.maxWidth),
        expandWidth: _expandWidth,
        dry: true,
      );
      _dryFloats.record(constraints, laid.placed);
      return laid.size;
    }
    final BoxConstraints effective = _effective(constraints);
    if (_yieldSpec == null || !effective.hasBoundedWidth) {
      return super.computeDryLayout(effective);
    }
    final EdgeInsets resolved = _paddingForWidth(effective.maxWidth);
    final RenderBox? child = this.child;
    if (child == null) {
      return effective.constrain(Size(resolved.horizontal, resolved.vertical));
    }
    final Size childSize = child.getDryLayout(effective.deflate(resolved));
    return effective.constrain(
      Size(
        resolved.horizontal + childSize.width,
        resolved.vertical + childSize.height,
      ),
    );
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final RenderBox? child = this.child;
    if (child == null) {
      return null;
    }
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final EdgeInsets resolved = _paddingForWidth(constraints.maxWidth);
      final double? result = child.getDryBaseline(
        _dryChildConstraints(child, constraints, resolved),
        baseline,
      );
      return result == null ? null : resolved.top + result;
    }
    final BoxConstraints effective = _effective(constraints);
    if (_yieldSpec == null || !effective.hasBoundedWidth) {
      return super.computeDryBaseline(effective, baseline);
    }
    final EdgeInsets resolved = _paddingForWidth(effective.maxWidth);
    final double? result = child.getDryBaseline(
      effective.deflate(resolved),
      baseline,
    );
    return result == null ? null : resolved.top + result;
  }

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
        _paddingForWidth(constraints.maxWidth),
        expandWidth: _expandWidth,
      );
      size = laid.size;
      _placedFloats = laid.placed;
      return;
    }
    _placedFloats = FloatExclusions.none;
    if ((!_expandWidth && _yieldSpec == null) || !constraints.hasBoundedWidth) {
      super.performLayout();
      return;
    }
    final BoxConstraints effective = _effective(constraints);
    final EdgeInsets resolved = _paddingForWidth(effective.maxWidth);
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
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return null;
    }
    final EdgeInsets resolved = _paddingForWidth(constraints.maxWidth);
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final double? baseline = markdownDryLastBaselineOf(
        child,
        _dryChildConstraints(child, constraints, resolved),
      );
      return baseline == null ? null : resolved.top + baseline;
    }
    return markdownDryPaddedLastBaseline(
      child,
      resolved,
      _effective(constraints),
    );
  }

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
  void debugPaintSize(PaintingContext context, Offset offset) {
    if (_yieldSpec == null &&
        !_expandWidth &&
        constraints is! MarkdownFlowConstraints) {
      super.debugPaintSize(context, offset);
      return;
    }
    assert(() {
      final Rect outerRect = offset & size;
      final Paint paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = const Color(0xFF00FFFF);
      context.canvas.drawRect(outerRect.deflate(0.5), paint);
      final RenderBox? child = this.child;
      debugPaintPadding(
        context.canvas,
        outerRect,
        child != null
            ? _paddingForWidth(constraints.maxWidth).deflateRect(outerRect)
            : null,
      );
      return true;
    }());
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
      )
      ..add(
        DiagnosticsProperty<MarkdownFlowYieldSpec>(
          'yieldSpec',
          _yieldSpec,
          defaultValue: null,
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
