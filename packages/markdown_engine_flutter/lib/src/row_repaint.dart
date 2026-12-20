import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';

import 'flow_transparent.dart';

/// Package-internal interface for render boxes that expose their laid-out
/// alphabetic baseline directly without populating `RenderBox._cachedBaselines`.
abstract interface class DirectAlphabeticBaselineBox {
  /// Sentinel returned by [directAlphabeticBaseline] when this box cannot
  /// report its laid-out alphabetic baseline directly and the parent must fall
  /// back to `RenderBox.getDistanceToBaseline` on its direct child.
  static const double useFallback = double.nan;

  /// Laid-out alphabetic baseline offset from the top of this box, `null` when
  /// the box definitively has no alphabetic baseline, or [useFallback] when
  /// the parent must fall back to `getDistanceToBaseline`.
  ///
  /// Implementations must never call `getDistanceToBaseline` on their own
  /// children here, because this getter runs while the parent is laying out.
  double? get directAlphabeticBaseline;
}

/// Package-internal interface for render boxes that report the alphabetic
/// baseline of their last line box, as CSS reads an inline block's baseline:
/// the paragraph render objects (their last line), the block columns and
/// rows (their last child that has one), and the padding boxes (their
/// child's, offset by the padding).
///
/// Each box also answers the same distance for a layout under given
/// constraints without laying out ([computeDryLastAlphabeticBaseline]), as
/// [RenderBox.computeDryBaseline] answers the first baseline: a box that
/// reports a last baseline as its baseline must give its dry and its laid-out
/// baseline alike, since [RenderBox] keeps both in one cache keyed by the
/// constraints.
abstract interface class MarkdownLastBaselineBox {
  /// The distance from the top of this laid-out box to the alphabetic
  /// baseline of its last line box, or `null` when it holds no line box.
  double? get lastAlphabeticBaseline;

  /// The [lastAlphabeticBaseline] this box has once laid out under
  /// [constraints], computed from dry layouts alone.
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints);
}

/// The distance from the top of the laid-out [box] to the alphabetic baseline
/// of its last line box, read through the transparent proxies above the
/// first [MarkdownLastBaselineBox] ([isFlowTransparent]); `null` when [box]
/// reaches none, or that box holds no line box.
double? markdownLastBaselineOf(RenderBox box) {
  RenderBox current = box;
  while (true) {
    if (current case final MarkdownLastBaselineBox last) {
      return last.lastAlphabeticBaseline;
    }
    if (!isFlowTransparent(current) ||
        current is! RenderObjectWithChildMixin<RenderBox>) {
      return null;
    }
    final RenderBox? child =
        (current as RenderObjectWithChildMixin<RenderBox>).child;
    if (child == null) {
      return null;
    }
    current = child;
  }
}

/// [markdownLastBaselineOf] for [box] laid out under [constraints], computed
/// from dry layouts alone: the transparent proxies above the first
/// [MarkdownLastBaselineBox] pass [constraints] on unchanged.
double? markdownDryLastBaselineOf(RenderBox box, BoxConstraints constraints) {
  RenderBox current = box;
  while (true) {
    if (current case final MarkdownLastBaselineBox last) {
      return last.computeDryLastAlphabeticBaseline(constraints);
    }
    if (!isFlowTransparent(current) ||
        current is! RenderObjectWithChildMixin<RenderBox>) {
      return null;
    }
    final RenderBox? child =
        (current as RenderObjectWithChildMixin<RenderBox>).child;
    if (child == null) {
      return null;
    }
    current = child;
  }
}

/// The dry last line box baseline of a padding box inset by [padding] under
/// [constraints], whose [child] is laid out under [constraints] less
/// [padding], as [RenderPadding] lays it out.
double? markdownDryPaddedLastBaseline(
  RenderBox? child,
  EdgeInsets padding,
  BoxConstraints constraints,
) {
  if (child == null) {
    return null;
  }
  final double? baseline = markdownDryLastBaselineOf(
    child,
    constraints.deflate(padding),
  );
  return baseline == null ? null : padding.top + baseline;
}

/// The last line box's alphabetic baseline of the flex [flex], from the top
/// of [flex]: that of its last child, searching back from the end, that has
/// one, offset by the child's position.
double? _lastBaselineOfFlex(RenderFlex flex) {
  for (RenderBox? child = flex.lastChild; child != null;) {
    final FlexParentData data = child.parentData! as FlexParentData;
    final double? baseline = markdownLastBaselineOf(child);
    if (baseline != null) {
      return data.offset.dy + baseline;
    }
    child = data.previousSibling;
  }
  return null;
}

double? _readDirectAlphabeticBaseline(
  RenderBox child, {
  bool countFallback = false,
}) {
  if (child case final DirectAlphabeticBaselineBox direct) {
    final double? value = direct.directAlphabeticBaseline;
    if (value == null || !value.isNaN) {
      return value;
    }
  }
  if (countFallback) {
    assert(() {
      RenderMarkdownItemRow.debugBaselineMapFallbackCount++;
      return true;
    }());
  }
  return child.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true);
}

/// Whether the innermost row or list item box painting now paints because
/// something inside it changed (`true`), or because an ancestor repainted
/// (`false`), or `null` outside every such box.
bool? _boxPaintsForOwnChange;

/// Runs [paint] with [_boxPaintsForOwnChange] forced to `false` so repainting
/// an enclosing horizontal overflow box solely for a scroll offset or
/// scrollbar visual change does not promote unchanged descendant
/// [RenderMarkdownItemRow]s into repaint boundaries.
void paintInsideHorizontalScroll(void Function() paint) {
  final bool? outer = _boxPaintsForOwnChange;
  _boxPaintsForOwnChange = false;
  try {
    paint();
  } finally {
    _boxPaintsForOwnChange = outer;
  }
}

/// Computes vertical offsets and aligned row height for aligning a marker and
/// its leading content block on their alphabetic baselines.
///
/// Shifts whichever side has the shallower baseline downward so both baselines
/// meet at `max(markerBaseline, contentBaseline)`, and extends `rowHeight` when
/// the shifted box extends past the other child.
({double markerDy, double contentDy, double alignedBaseline, double rowHeight})
alignBaselinePair({
  required double markerBaseline,
  required double contentBaseline,
  required double markerHeight,
  required double contentHeight,
}) {
  final double alignedBaseline = math.max(markerBaseline, contentBaseline);
  final double markerDy = alignedBaseline - markerBaseline;
  final double contentDy = alignedBaseline - contentBaseline;
  final double rowHeight = math.max(
    markerDy + markerHeight,
    contentDy + contentHeight,
  );
  return (
    markerDy: markerDy,
    contentDy: contentDy,
    alignedBaseline: alignedBaseline,
    rowHeight: rowHeight,
  );
}

/// The constraints the horizontal flex [flex] lays each child out under
/// within [constraints]: a non-flexible child its height bound alone, a
/// flexible one its share of the width the others leave.
BoxConstraints Function(RenderBox child) _dryHorizontalChildConstraints(
  RenderFlex flex,
  BoxConstraints constraints,
) {
  final BoxConstraints nonFlexConstraints = BoxConstraints(
    maxHeight: constraints.maxHeight,
  );
  double allocatedWidth = 0.0;
  int childCount = 0;
  int totalFlex = 0;
  RenderBox? child = flex.firstChild;
  while (child != null) {
    final FlexParentData data = child.parentData! as FlexParentData;
    final int childFlex = data.flex ?? 0;
    if (childFlex > 0) {
      totalFlex += childFlex;
    } else {
      allocatedWidth += child.getDryLayout(nonFlexConstraints).width;
    }
    childCount++;
    child = data.nextSibling;
  }
  final double totalSpacing = childCount > 1
      ? flex.spacing * (childCount - 1)
      : 0.0;
  final double freeSpace = constraints.maxWidth.isFinite
      ? math.max(0.0, constraints.maxWidth - allocatedWidth - totalSpacing)
      : double.infinity;

  return (RenderBox box) {
    final FlexParentData data = box.parentData! as FlexParentData;
    final int childFlex = data.flex ?? 0;
    if (childFlex > 0 && totalFlex > 0 && freeSpace.isFinite) {
      final double share = freeSpace * (childFlex / totalFlex);
      final FlexFit fit = data.fit ?? FlexFit.tight;
      return BoxConstraints(
        minWidth: fit == FlexFit.tight ? share : 0.0,
        maxWidth: share,
        maxHeight: constraints.maxHeight,
      );
    }
    return nonFlexConstraints;
  };
}

({double? leaderBaseline, double? contentBaseline})
_dryHorizontalEndChildBaselines(
  RenderFlex flex,
  BoxConstraints constraints,
  TextBaseline baseline,
) {
  final RenderBox? first = flex.firstChild;
  final RenderBox? last = flex.lastChild;
  if (first == null || last == null || identical(first, last)) {
    return (leaderBaseline: null, contentBaseline: null);
  }
  final BoxConstraints Function(RenderBox) constraintsFor =
      _dryHorizontalChildConstraints(flex, constraints);
  return (
    leaderBaseline: first.getDryBaseline(constraintsFor(first), baseline),
    contentBaseline: last.getDryBaseline(constraintsFor(last), baseline),
  );
}

/// Vertical [Column] whose alphabetic baseline comes solely from its first
/// visually non-empty child ([firstBaselineChildIndex]) rather than falling
/// through to later siblings when that child has no baseline (such as an
/// image or thematic break above a caption).
final class FirstChildBaselineColumn extends Column {
  /// Creates a [FirstChildBaselineColumn].
  const FirstChildBaselineColumn({
    super.key,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.spacing,
    this.firstBaselineChildIndex = 0,
    super.children,
  });

  /// Zero-based index of the child whose baseline represents this column.
  final int firstBaselineChildIndex;

  @override
  RenderFirstChildBaselineColumn createRenderObject(BuildContext context) =>
      RenderFirstChildBaselineColumn(
        direction: direction,
        mainAxisAlignment: mainAxisAlignment,
        mainAxisSize: mainAxisSize,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: getEffectiveTextDirection(context),
        verticalDirection: verticalDirection,
        textBaseline: textBaseline,
        clipBehavior: clipBehavior,
        spacing: spacing,
        firstBaselineChildIndex: firstBaselineChildIndex,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderFirstChildBaselineColumn renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.firstBaselineChildIndex = firstBaselineChildIndex;
  }
}

/// Render box backing [FirstChildBaselineColumn].
final class RenderFirstChildBaselineColumn extends RenderFlex
    implements DirectAlphabeticBaselineBox, MarkdownLastBaselineBox {
  /// Creates a [RenderFirstChildBaselineColumn].
  RenderFirstChildBaselineColumn({
    super.direction,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
    super.spacing,
    int firstBaselineChildIndex = 0,
    // ignore: prefer_initializing_formals
  }) : _firstBaselineChildIndex = firstBaselineChildIndex;

  int _firstBaselineChildIndex;

  /// Zero-based index of the child whose baseline represents this column.
  int get firstBaselineChildIndex => _firstBaselineChildIndex;
  set firstBaselineChildIndex(int value) {
    if (value == _firstBaselineChildIndex) {
      return;
    }
    _firstBaselineChildIndex = value;
    markNeedsLayout();
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final BoxConstraints childConstraints = _dryChildConstraints(constraints);
    RenderBox? child = firstChild;
    double dy = 0.0;
    int i = 0;
    while (child != null && i < _firstBaselineChildIndex) {
      dy += child.getDryLayout(childConstraints).height + spacing;
      child = (child.parentData! as FlexParentData).nextSibling;
      i++;
    }
    if (child == null) {
      return null;
    }
    final double? result = child.getDryBaseline(childConstraints, baseline);
    return result == null ? null : dy + result;
  }

  @override
  double? get directAlphabeticBaseline {
    RenderBox? child = firstChild;
    int i = 0;
    while (child != null && i < _firstBaselineChildIndex) {
      child = (child.parentData! as FlexParentData).nextSibling;
      i++;
    }
    if (child == null) {
      return null;
    }
    if (child case final DirectAlphabeticBaselineBox direct) {
      final double? result = direct.directAlphabeticBaseline;
      if (result == null) {
        return null;
      }
      if (result.isNaN) {
        return DirectAlphabeticBaselineBox.useFallback;
      }
      return result + (child.parentData! as BoxParentData).offset.dy;
    }
    return DirectAlphabeticBaselineBox.useFallback;
  }

  /// The last line box's baseline of the last child that has one.
  @override
  double? get lastAlphabeticBaseline => _lastBaselineOfFlex(this);

  /// The dry last line box baseline of the last child that has one, below
  /// the dry heights of the children above it, as [computeDryBaseline]
  /// places the first.
  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    final BoxConstraints childConstraints = _dryChildConstraints(constraints);
    final List<RenderBox> children = getChildrenAsList();
    final List<double> tops = List<double>.filled(children.length, 0.0);
    for (int i = 1; i < children.length; i++) {
      tops[i] =
          tops[i - 1] +
          children[i - 1].getDryLayout(childConstraints).height +
          spacing;
    }
    for (int i = children.length - 1; i >= 0; i--) {
      final double? baseline = markdownDryLastBaselineOf(
        children[i],
        childConstraints,
      );
      if (baseline != null) {
        return tops[i] + baseline;
      }
    }
    return null;
  }

  /// The constraints each child is laid out under, within [constraints].
  BoxConstraints _dryChildConstraints(BoxConstraints constraints) {
    final double maxW = constraints.maxWidth;
    return crossAxisAlignment == CrossAxisAlignment.stretch && maxW.isFinite
        ? BoxConstraints(minWidth: maxW, maxWidth: maxW)
        : BoxConstraints(maxWidth: maxW);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    RenderBox? child = firstChild;
    int i = 0;
    while (child != null && i < _firstBaselineChildIndex) {
      child = (child.parentData! as FlexParentData).nextSibling;
      i++;
    }
    if (child == null) {
      return null;
    }
    final double? result = child.getDistanceToActualBaseline(baseline);
    if (result == null) {
      return null;
    }
    return result + (child.parentData! as BoxParentData).offset.dy;
  }
}

/// Proxy widget whose render box reports no text baseline, used for decorative
/// icon badges inside header rows (such as alert callout badges) so the row's
/// baseline comes from its title text.
final class MarkdownSuppressBaseline extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownSuppressBaseline].
  const MarkdownSuppressBaseline({super.key, required super.child});

  @override
  RenderMarkdownSuppressBaseline createRenderObject(BuildContext context) =>
      RenderMarkdownSuppressBaseline();
}

/// Render box backing [MarkdownSuppressBaseline].
final class RenderMarkdownSuppressBaseline extends RenderProxyBox {
  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => null;

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => null;
}

/// Horizontal [Row] that aligns its leading child (for example a `<details>`
/// disclosure chevron) to the first line's alphabetic baseline of its trailing
/// content child without expanding the row's cross-axis height.
final class MarkdownBaselineLeaderRow extends Row {
  /// Creates a [MarkdownBaselineLeaderRow].
  const MarkdownBaselineLeaderRow({super.key, required super.children})
    : super(crossAxisAlignment: CrossAxisAlignment.start);

  @override
  RenderMarkdownBaselineLeaderRow createRenderObject(BuildContext context) =>
      RenderMarkdownBaselineLeaderRow(
        direction: direction,
        mainAxisAlignment: mainAxisAlignment,
        mainAxisSize: mainAxisSize,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: getEffectiveTextDirection(context),
        verticalDirection: verticalDirection,
        textBaseline: textBaseline,
        clipBehavior: clipBehavior,
        spacing: spacing,
      );
}

/// Render box backing [MarkdownBaselineLeaderRow].
final class RenderMarkdownBaselineLeaderRow extends RenderFlex {
  /// Creates a [RenderMarkdownBaselineLeaderRow].
  RenderMarkdownBaselineLeaderRow({
    super.direction,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
    super.spacing,
  });

  double? _alignedBaseline;

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (baseline == TextBaseline.alphabetic) {
      final ({double? leaderBaseline, double? contentBaseline}) pair =
          _dryHorizontalEndChildBaselines(this, constraints, baseline);
      if (pair.leaderBaseline != null && pair.contentBaseline != null) {
        return pair.contentBaseline;
      }
    }
    return super.computeDryBaseline(constraints, baseline);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    if (baseline == TextBaseline.alphabetic && _alignedBaseline != null) {
      return _alignedBaseline;
    }
    return super.computeDistanceToActualBaseline(baseline);
  }

  @override
  void performLayout() {
    super.performLayout();
    _alignedBaseline = null;
    final RenderBox? leader = firstChild;
    final RenderBox? content = lastChild;
    if (leader == null || content == null || identical(leader, content)) {
      return;
    }
    final double? leaderBaseline = _readDirectAlphabeticBaseline(leader);
    final double? contentBaseline = _readDirectAlphabeticBaseline(
      content,
      countFallback: true,
    );
    if (leaderBaseline == null || contentBaseline == null) {
      return;
    }
    final double leaderDy = contentBaseline - leaderBaseline;
    if (leaderDy != 0.0) {
      final BoxParentData leaderData = leader.parentData! as BoxParentData;
      leaderData.offset = Offset(leaderData.offset.dx, leaderDy);
    }
    _alignedBaseline = contentBaseline;
  }
}

/// The row of one list item (its marker, the marker gap and its blocks),
/// which becomes its own repaint boundary once its siblings' edits have
/// repainted it unchanged twice.
///
/// A paint counts only when the item itself is unchanged and its nearest
/// enclosing row box or item row paints because something inside that box
/// changed, so scrolling, a theme change or an ancestor's repaint never
/// promotes an item, and the items of a nested list count against the item
/// that holds the list. The promotion is applied after the frame that
/// reaches the count and painted in the next frame, and an item stays
/// promoted until its render object is disposed. It is the item's own
/// `Row`, so an item adds no render object for it.
final class MarkdownItemRow extends Row {
  /// Creates a [MarkdownItemRow].
  const MarkdownItemRow({super.key, required super.children})
    : super(crossAxisAlignment: CrossAxisAlignment.start);

  @override
  RenderMarkdownItemRow createRenderObject(BuildContext context) =>
      RenderMarkdownItemRow(
        direction: direction,
        mainAxisAlignment: mainAxisAlignment,
        mainAxisSize: mainAxisSize,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: getEffectiveTextDirection(context),
        verticalDirection: verticalDirection,
        textBaseline: textBaseline,
        clipBehavior: clipBehavior,
        spacing: spacing,
      );
}

/// Render box of a [MarkdownItemRow].
final class RenderMarkdownItemRow extends RenderFlex
    implements DirectAlphabeticBaselineBox, MarkdownLastBaselineBox {
  /// Creates a [RenderMarkdownItemRow].
  RenderMarkdownItemRow({
    super.direction,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
    super.spacing,
  });

  /// Unchanged repaints caused by a sibling's change that promote an item.
  static const int promotionThreshold = 2;

  bool _ownChange = true;
  int _siblingPaints = 0;
  bool _promotionScheduled = false;
  bool _promoted = false;
  double? _alignedBaseline;

  /// Whether the item paints into a layer of its own.
  bool get isPromoted => _promoted;

  @override
  bool get isRepaintBoundary => _promoted;

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (baseline == TextBaseline.alphabetic) {
      final ({double? leaderBaseline, double? contentBaseline}) pair =
          _dryHorizontalEndChildBaselines(this, constraints, baseline);
      if (pair.leaderBaseline != null && pair.contentBaseline != null) {
        return math.max(pair.leaderBaseline!, pair.contentBaseline!);
      }
    }
    return super.computeDryBaseline(constraints, baseline);
  }

  /// Fallbacks to `RenderBox.getDistanceToBaseline` (which allocates
  /// `RenderBox._cachedBaselines`) during [performLayout], counted in debug
  /// builds only.
  @visibleForTesting
  static int debugBaselineMapFallbackCount = 0;

  @override
  double get directAlphabeticBaseline =>
      _alignedBaseline ?? DirectAlphabeticBaselineBox.useFallback;

  /// The last line box's baseline of the item's content, or of its marker
  /// when the content holds no line box.
  @override
  double? get lastAlphabeticBaseline => _lastBaselineOfFlex(this);

  /// The dry last line box baseline of the item's content, or of its
  /// marker, each moved down as [performLayout] aligns the marker's and the
  /// content's first baselines.
  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    final RenderBox? marker = firstChild;
    final RenderBox? content = lastChild;
    if (marker == null || content == null) {
      return null;
    }
    final BoxConstraints Function(RenderBox) constraintsFor =
        _dryHorizontalChildConstraints(this, constraints);
    double markerDy = 0.0;
    double contentDy = 0.0;
    if (!identical(marker, content)) {
      final double? markerBaseline = marker.getDryBaseline(
        constraintsFor(marker),
        TextBaseline.alphabetic,
      );
      final double? contentBaseline = markerBaseline == null
          ? null
          : content.getDryBaseline(
              constraintsFor(content),
              TextBaseline.alphabetic,
            );
      if (markerBaseline != null &&
          contentBaseline != null &&
          markerBaseline != contentBaseline) {
        final ({
          double markerDy,
          double contentDy,
          double alignedBaseline,
          double rowHeight,
        })
        aligned = alignBaselinePair(
          markerBaseline: markerBaseline,
          contentBaseline: contentBaseline,
          markerHeight: marker.getDryLayout(constraintsFor(marker)).height,
          contentHeight: content.getDryLayout(constraintsFor(content)).height,
        );
        markerDy = aligned.markerDy;
        contentDy = aligned.contentDy;
      }
    }
    for (RenderBox? child = content; child != null;) {
      final double? baseline = markdownDryLastBaselineOf(
        child,
        constraintsFor(child),
      );
      if (baseline != null) {
        final double dy = identical(child, content)
            ? contentDy
            : identical(child, marker)
            ? markerDy
            : 0.0;
        return dy + baseline;
      }
      child = (child.parentData! as FlexParentData).previousSibling;
    }
    return null;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    if (baseline == TextBaseline.alphabetic && _alignedBaseline != null) {
      return _alignedBaseline;
    }
    return super.computeDistanceToActualBaseline(baseline);
  }

  @override
  void performLayout() {
    super.performLayout();
    _alignedBaseline = null;
    final RenderBox? marker = firstChild;
    final RenderBox? content = lastChild;
    if (marker == null || content == null || identical(marker, content)) {
      return;
    }
    final double? markerBaseline = _readDirectAlphabeticBaseline(
      marker,
      countFallback: true,
    );
    if (markerBaseline == null) {
      return;
    }
    final double? contentBaseline = _readDirectAlphabeticBaseline(
      content,
      countFallback: true,
    );
    if (contentBaseline == null) {
      return;
    }
    if (markerBaseline == contentBaseline) {
      _alignedBaseline = markerBaseline;
      return;
    }
    final ({
      double markerDy,
      double contentDy,
      double alignedBaseline,
      double rowHeight,
    })
    aligned = alignBaselinePair(
      markerBaseline: markerBaseline,
      contentBaseline: contentBaseline,
      markerHeight: marker.size.height,
      contentHeight: content.size.height,
    );
    if (aligned.markerDy != 0.0) {
      final BoxParentData markerData = marker.parentData! as BoxParentData;
      markerData.offset = Offset(markerData.offset.dx, aligned.markerDy);
    }
    if (aligned.contentDy != 0.0) {
      final BoxParentData contentData = content.parentData! as BoxParentData;
      contentData.offset = Offset(contentData.offset.dx, aligned.contentDy);
    }
    final double nextHeight = constraints.constrainHeight(
      math.max(size.height, aligned.rowHeight),
    );
    if (nextHeight != size.height) {
      size = Size(size.width, nextHeight);
    }
    _alignedBaseline = aligned.alignedBaseline;
  }

  @override
  void markNeedsPaint() {
    _ownChange = true;
    _siblingPaints = 0;
    super.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final bool ownChange = _ownChange;
    final bool? outer = _boxPaintsForOwnChange;
    if (!_promoted && !ownChange && outer == true) {
      _siblingPaints++;
      if (_siblingPaints >= promotionThreshold && !_promotionScheduled) {
        _promotionScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback(_promote);
      }
    }
    _ownChange = false;
    _boxPaintsForOwnChange = ownChange;
    try {
      super.paint(context, offset);
    } finally {
      _boxPaintsForOwnChange = outer;
    }
  }

  void _promote(Duration _) {
    _promotionScheduled = false;
    if (!attached || _promoted) {
      return;
    }
    _promoted = true;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}

/// Tells the slivers below a reading `MarkdownView` to give each row an
/// adaptive repaint boundary ([MarkdownRowPadding]) in place of an eager
/// one.
final class MarkdownRowBoundaryScope extends InheritedWidget {
  /// Creates a [MarkdownRowBoundaryScope].
  const MarkdownRowBoundaryScope({
    super.key,
    required this.adaptive,
    required super.child,
  });

  /// Whether rows below get adaptive boundaries.
  final bool adaptive;

  /// Whether the nearest scope asks for adaptive row boundaries; `false`
  /// without one. Registers no dependency: a host's answer never changes.
  static bool adaptiveOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<MarkdownRowBoundaryScope>()
          ?.adaptive ??
      false;

  @override
  bool updateShouldNotify(MarkdownRowBoundaryScope oldWidget) =>
      adaptive != oldWidget.adaptive;
}

/// The padding below one top-level row, which in a reading `MarkdownView`
/// ([adaptive]) becomes the row's own repaint boundary once its parent has
/// repainted it unchanged twice.
///
/// A first paint, and a paint that follows a change inside the row (an
/// edit, a theme change), never counts, so a first build and a theme toggle
/// add no layer and a row edited at every key stays in its parent's layer.
/// A row that scroll frames or its neighbours' edits keep repainting gets a
/// layer after the frame that reaches the count, painted in the next frame,
/// and keeps it until its render object is disposed or [adaptive] turns off.
/// Without [adaptive] it never becomes a boundary. In either mode it tells
/// the list item rows inside it whether it paints for a change inside the
/// row (see [MarkdownItemRow]).
final class MarkdownRowPadding extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownRowPadding].
  const MarkdownRowPadding({
    super.key,
    required this.padding,
    required this.adaptive,
    required Widget super.child,
  });

  /// Space around the row, its bottom spacing.
  final EdgeInsets padding;

  /// Whether the row may become its own repaint boundary.
  final bool adaptive;

  @override
  RenderMarkdownRowBox createRenderObject(BuildContext context) =>
      RenderMarkdownRowBox(padding: padding, adaptive: adaptive);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownRowBox renderObject,
  ) {
    renderObject
      ..padding = padding
      ..adaptive = adaptive;
  }
}

/// Render box of a [MarkdownRowPadding].
final class RenderMarkdownRowBox extends RenderPadding
    implements MarkdownLastBaselineBox {
  /// Creates a [RenderMarkdownRowBox].
  RenderMarkdownRowBox({required super.padding, required bool adaptive})
    // ignore: prefer_initializing_formals
    : _adaptive = adaptive;

  /// Unchanged repaints by the parent that promote a row.
  static const int promotionThreshold = 2;

  bool _adaptive;

  /// Whether the row may become its own repaint boundary.
  bool get adaptive => _adaptive;
  set adaptive(bool value) {
    if (value == _adaptive) {
      return;
    }
    _adaptive = value;
    _parentPaints = 0;
    if (!value && _promoted) {
      _promoted = false;
      markNeedsCompositingBitsUpdate();
      markNeedsPaint();
    }
  }

  bool _ownChange = true;
  int _parentPaints = 0;
  bool _promotionScheduled = false;
  bool _promoted = false;

  /// Whether the row paints into a layer of its own.
  bool get isPromoted => _promoted;

  @override
  bool get isRepaintBoundary => _promoted;

  /// The child's last line box baseline, offset by the top padding.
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
      markdownDryPaddedLastBaseline(
        child,
        padding.resolve(textDirection),
        constraints,
      );

  @override
  void markNeedsPaint() {
    _ownChange = true;
    _parentPaints = 0;
    super.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final bool ownChange = _ownChange;
    if (_adaptive && !_promoted && !ownChange) {
      _parentPaints++;
      if (_parentPaints >= promotionThreshold && !_promotionScheduled) {
        _promotionScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback(_promote);
      }
    }
    _ownChange = false;
    final bool? outer = _boxPaintsForOwnChange;
    _boxPaintsForOwnChange = ownChange;
    try {
      super.paint(context, offset);
    } finally {
      _boxPaintsForOwnChange = outer;
    }
  }

  void _promote(Duration _) {
    _promotionScheduled = false;
    if (!attached || !_adaptive || _promoted) {
      return;
    }
    _promoted = true;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}
