import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';

import 'float_flow.dart';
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

/// Package-internal interface for the render boxes of an inline list's subtree
/// that answer how narrow they can be laid out with every text in them
/// readable: the paragraphs, the block columns, the list item and disclosure
/// rows, the padding boxes, the inline blocks and the boxes that scroll
/// sideways on their own.
abstract interface class MarkdownLeastWidthBox {
  /// The width this box needs so that each text in it has either the width of
  /// its longest line or [leastTextWidth], whichever is less, with every end
  /// padding that can be given up given up and every inline block on a line of
  /// its own.
  double leastWidthFor(double leastTextWidth);
}

/// Package-internal interface for the box of a block drawn inside a line of
/// text ([MarkdownLeastWidthBox]), which wraps to a line of its own as one
/// unit.
abstract interface class MarkdownInlineBlockBox
    implements MarkdownLeastWidthBox {}

/// The [MarkdownLeastWidthBox.leastWidthFor] of [box], read through the
/// transparent proxies above it ([isFlowTransparent]). Any other box needs its
/// max-content width, which no width below it is known to serve.
double markdownLeastWidthOf(RenderBox box, double leastTextWidth) {
  RenderBox current = box;
  while (true) {
    if (current case final MarkdownLeastWidthBox least) {
      return least.leastWidthFor(leastTextWidth);
    }
    final RenderBox? child =
        isFlowTransparent(current) &&
            current is RenderObjectWithChildMixin<RenderBox>
        ? (current as RenderObjectWithChildMixin<RenderBox>).child
        : null;
    if (child == null) {
      return current.getMaxIntrinsicWidth(double.infinity);
    }
    current = child;
  }
}

/// The [MarkdownLeastWidthBox.leastWidthFor] of the flex [flex]: its widest
/// child's in a column, and in a row its flexible children's beside the full
/// width of the others.
double _leastWidthOfFlex(RenderFlex flex, double leastTextWidth) {
  final bool row = flex.direction == Axis.horizontal;
  double width = row ? flex.spacing * math.max(0, flex.childCount - 1) : 0.0;
  for (
    RenderBox? child = flex.firstChild;
    child != null;
    child = flex.childAfter(child)
  ) {
    if (!row) {
      width = math.max(width, markdownLeastWidthOf(child, leastTextWidth));
      continue;
    }
    final int flexFactor = (child.parentData! as FlexParentData).flex ?? 0;
    width += flexFactor > 0
        ? markdownLeastWidthOf(child, leastTextWidth)
        : child.getMaxIntrinsicWidth(double.infinity);
  }
  return width;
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

/// The first line start inset of [child]'s flow box ([flowChildOf]), or `0`
/// when it is not a [MarkdownFlowBox].
double _firstLineStartInsetOf(RenderBox? child) {
  if (child == null) {
    return 0.0;
  }
  final RenderBox flow = flowChildOf(child);
  return flow is MarkdownFlowBox
      ? (flow as MarkdownFlowBox).firstLineStartInset
      : 0.0;
}

/// How [layoutPaddedInFlow] lays a padding box out: the box's size, the
/// floats its child placed, in the box's coordinates, and the child's own
/// layout, or `null` without a child.
typedef PaddedFlowLayout = ({
  Size size,
  FloatExclusions placed,
  FlowChildLayout? child,
});

/// Lays the child of [box], inset by [padding], out beside the floats of
/// [constraints], which are moved by the padding into the child's
/// coordinates ([layoutFlowChild]), and returns [box]'s size around it and
/// the floats the child placed, in [box]'s coordinates, and the child's own
/// layout, or `null` without a child. With [expandWidth], [box] takes the
/// whole width it is offered. With [dry], nothing is laid out and the answer
/// is [box]'s dry layout under [constraints].
PaddedFlowLayout layoutPaddedInFlow(
  RenderShiftedBox box,
  MarkdownFlowConstraints constraints,
  EdgeInsets padding, {
  bool expandWidth = false,
  bool dry = false,
}) {
  final RenderBox? child = box.child;
  if (child == null) {
    return (
      size: constraints.constrain(
        Size(
          expandWidth ? constraints.maxWidth : padding.horizontal,
          padding.vertical,
        ),
      ),
      placed: FloatExclusions.none,
      child: null,
    );
  }
  final double width = math.max(0.0, constraints.maxWidth - padding.horizontal);
  final bool flows = flowChildOf(child) is MarkdownFlowBox;
  // A box taller than its child (the document's last row grown to its
  // floats) keeps its child at the child's own height.
  final BoxConstraints inner = constraints
      .deflate(padding)
      .copyWith(minHeight: 0.0);
  final FlowChildLayout laid = layoutFlowChild(
    child,
    constraints: flows || expandWidth
        ? BoxConstraints(
            minWidth: width,
            maxWidth: width,
            maxHeight: inner.maxHeight,
          )
        : inner,
    exclusions: constraints.exclusions,
    left: padding.left,
    top: padding.top,
    textDirection: box is RenderPadding
        ? (box.textDirection ?? TextDirection.ltr)
        : TextDirection.ltr,
    dry: dry,
  );
  if (!dry) {
    (child.parentData! as BoxParentData).offset = laid.offset;
  }
  return (
    size: constraints.constrain(
      Size(
        flows || expandWidth
            ? constraints.maxWidth
            : padding.horizontal + laid.size.width,
        laid.offset.dy + laid.size.height + padding.bottom,
      ),
    ),
    placed: laid.placed,
    child: laid,
  );
}

/// The dry baseline [baseline] of the child [layoutPaddedInFlow] placed in
/// [box] at [laid], from the top of [box].
double? dryBaselineInFlow(
  RenderShiftedBox box,
  FlowChildLayout? laid,
  TextBaseline baseline,
) {
  final RenderBox? child = box.child;
  if (child == null || laid == null) {
    return null;
  }
  final double? result = child.getDryBaseline(laid.constraints, baseline);
  return result == null ? null : laid.offset.dy + result;
}

/// The dry last line box baseline of the child [layoutPaddedInFlow] placed
/// in [box] at [laid], from the top of [box].
double? dryLastBaselineInFlow(RenderShiftedBox box, FlowChildLayout? laid) {
  final RenderBox? child = box.child;
  if (child == null || laid == null) {
    return null;
  }
  final double? result = markdownDryLastBaselineOf(child, laid.constraints);
  return result == null ? null : laid.offset.dy + result;
}

/// Lays the children of the vertical [flex] out in sequence beside the
/// floats of [constraints], as blocks of one flow: each child receives the
/// floats [flex] received united with those its earlier children placed,
/// moved into its coordinates ([layoutFlowChild]). A child that lays its
/// lines out beside floats takes the whole width; any other child keeps the
/// cross alignment of [flex] unless a float moves it. Returns the size of
/// [flex] and the floats the children placed; [onPlaced] receives each child
/// with its own layout. With [dry], nothing is laid out and the answer is
/// [flex]'s dry layout under [constraints].
({Size size, FloatExclusions placed}) _layoutColumnInFlow(
  RenderFlex flex,
  MarkdownFlowConstraints constraints, {
  bool dry = false,
  void Function(RenderBox child, FlowChildLayout laid)? onPlaced,
}) {
  final double width = constraints.maxWidth;
  final TextDirection direction = flex.textDirection ?? TextDirection.ltr;
  final CrossAxisAlignment cross = flex.crossAxisAlignment;
  final BoxConstraints tight = BoxConstraints.tightFor(width: width);
  final BoxConstraints avoider = cross == CrossAxisAlignment.stretch
      ? tight
      : BoxConstraints(maxWidth: width);
  FloatExclusions placed = FloatExclusions.none;
  double y = 0.0;
  RenderBox? child = flex.firstChild;
  while (child != null) {
    final FlexParentData data = child.parentData! as FlexParentData;
    final bool flows = flowChildOf(child) is MarkdownFlowBox;
    final FlowChildLayout laid = layoutFlowChild(
      child,
      constraints: flows ? tight : avoider,
      exclusions: constraints.exclusions.union(placed),
      left: 0.0,
      top: y,
      textDirection: direction,
      dry: dry,
    );
    Offset offset = laid.offset;
    if (!flows && offset.dx == 0.0 && laid.size.width < width) {
      final double free = width - laid.size.width;
      final double dx = switch (cross) {
        CrossAxisAlignment.center => free / 2,
        CrossAxisAlignment.end => direction == TextDirection.ltr ? free : 0.0,
        _ => direction == TextDirection.ltr ? 0.0 : free,
      };
      offset = Offset(dx, offset.dy);
    }
    if (!dry) {
      data.offset = offset;
    }
    onPlaced?.call(child, laid);
    placed = placed.union(laid.placed);
    y = offset.dy + laid.size.height;
    child = data.nextSibling;
    if (child != null) {
      y += flex.spacing;
    }
  }
  return (size: constraints.constrain(Size(width, y)), placed: placed);
}

/// How [_layoutLeaderRowInFlow] lays a leader row out: the row's size, the
/// aligned baseline of its leader and its content, or `null` for none, how
/// far its leader moves down, the constraints of the leader and of any gap
/// after it, and its content's own layout with the floats it placed.
typedef _LeaderRowFlowLayout = ({
  Size size,
  double? baseline,
  double leaderDy,
  BoxConstraints leaderConstraints,
  FlowChildLayout content,
});

/// Lays the horizontal [flex] out beside the floats of [constraints] as a
/// leader row: its first child is the leader (a list marker, a disclosure
/// arrow), its last child the content, and any child between them a fixed
/// gap. The content takes the width the others leave and lays its lines out
/// beside the floats ([layoutFlowChild]); the leader sits before the
/// content's first line, moved in by the content's
/// [MarkdownFlowBox.firstLineStartInset] on the content's start side, and
/// [alignBaselines] lines the two up on their first baselines.
///
/// A content that starts below its row's top, because it avoids a float it
/// does not fit beside, takes the leader's line down with it.
///
/// Returns where everything goes ([_LeaderRowFlowLayout]). With [dry],
/// nothing is laid out, the baselines are dry baselines, and the answer is
/// [flex]'s dry layout under [constraints].
_LeaderRowFlowLayout _layoutLeaderRowInFlow(
  RenderFlex flex,
  MarkdownFlowConstraints constraints, {
  required bool alignBaselines,
  bool dry = false,
}) {
  final double width = constraints.maxWidth;
  final TextDirection direction = flex.textDirection ?? TextDirection.ltr;
  final RenderBox leader = flex.firstChild!;
  final RenderBox content = flex.lastChild!;
  final BoxConstraints fixed = BoxConstraints(maxHeight: constraints.maxHeight);
  double fixedWidth = 0.0;
  Size leaderSize = Size.zero;
  int count = 0;
  for (RenderBox? child = leader; child != null;) {
    count++;
    if (!identical(child, content)) {
      final Size size;
      if (dry) {
        size = child.getDryLayout(fixed);
      } else {
        child.layout(fixed, parentUsesSize: true);
        size = child.size;
      }
      if (identical(child, leader)) {
        leaderSize = size;
      }
      fixedWidth += size.width;
    }
    child = (child.parentData! as FlexParentData).nextSibling;
  }
  fixedWidth += flex.spacing * (count - 1);
  final double contentWidth = math.max(0.0, width - fixedWidth);
  final double contentLeft = direction == TextDirection.ltr ? fixedWidth : 0.0;
  final BoxConstraints contentConstraints = BoxConstraints.tightFor(
    width: contentWidth,
  );
  FlowChildLayout layOutContent(double top) => layoutFlowChild(
    content,
    constraints: contentConstraints,
    exclusions: constraints.exclusions,
    left: contentLeft,
    top: top,
    textDirection: direction,
    dry: dry,
  );
  FlowChildLayout laid = layOutContent(0.0);
  double leaderDy = 0.0;
  double? baseline;
  if (alignBaselines) {
    final double? leaderBaseline = dry
        ? leader.getDryBaseline(fixed, TextBaseline.alphabetic)
        : _readDirectAlphabeticBaseline(leader);
    double? contentBaselineOf(FlowChildLayout laid) {
      final double? own = dry
          ? content.getDryBaseline(laid.constraints, TextBaseline.alphabetic)
          : _readDirectAlphabeticBaseline(content, countFallback: true);
      return own == null ? null : laid.offset.dy + own;
    }

    double? contentBaseline = contentBaselineOf(laid);
    if (leaderBaseline != null && contentBaseline != null) {
      if (contentBaseline < leaderBaseline) {
        laid = layOutContent(leaderBaseline - contentBaseline);
        contentBaseline = contentBaselineOf(laid) ?? leaderBaseline;
      }
      baseline = math.max(leaderBaseline, contentBaseline);
      leaderDy = baseline - leaderBaseline;
    }
  }
  final double height = math.max(
    leaderDy + leaderSize.height,
    laid.offset.dy + laid.size.height,
  );
  if (!dry) {
    (content.parentData! as FlexParentData).offset = laid.offset;
    final double inset = _firstLineStartInsetOf(content);
    double x = direction == TextDirection.ltr ? inset : width - inset;
    for (RenderBox? child = leader; child != null;) {
      final FlexParentData data = child.parentData! as FlexParentData;
      if (identical(child, content)) {
        break;
      }
      final double w = child.size.width;
      final double dy = identical(child, leader) ? leaderDy : 0.0;
      if (direction == TextDirection.ltr) {
        data.offset = Offset(x, dy);
        x += w + flex.spacing;
      } else {
        x -= w;
        data.offset = Offset(x, dy);
        x -= flex.spacing;
      }
      child = data.nextSibling;
    }
  }
  return (
    size: constraints.constrain(Size(width, height)),
    baseline: baseline,
    leaderDy: leaderDy,
    leaderConstraints: fixed,
    content: laid,
  );
}

/// Whether the leader row [flex] lays its children out beside the floats of
/// [constraints] itself ([_layoutLeaderRowInFlow]): it holds a leader and a
/// content, and receives a flow's constraints of a bounded width.
bool _laysOutInFlow(RenderFlex flex, BoxConstraints constraints) =>
    constraints is MarkdownFlowConstraints &&
    constraints.hasBoundedWidth &&
    flex.firstChild != null &&
    !identical(flex.firstChild, flex.lastChild);

/// The dry first [baseline] of the leader row [flex] whose children go where
/// the dry layout [laid] puts them: the line its leader and content share,
/// or the higher of the two when they share none. With
/// [leaderFollowsContent], the leader is moved to the content's line after
/// the layout, so the content's line is the row's when both have one.
double? _dryLeaderRowBaseline(
  RenderFlex flex,
  _LeaderRowFlowLayout laid,
  TextBaseline baseline, {
  bool leaderFollowsContent = false,
}) {
  final bool alphabetic = baseline == TextBaseline.alphabetic;
  if (alphabetic && laid.baseline != null) {
    return laid.baseline;
  }
  final double? leader = flex.firstChild!.getDryBaseline(
    laid.leaderConstraints,
    baseline,
  );
  final double? content = flex.lastChild!.getDryBaseline(
    laid.content.constraints,
    baseline,
  );
  if (content == null) {
    return leader == null ? null : laid.leaderDy + leader;
  }
  final double contentLine = laid.content.offset.dy + content;
  return leader == null || (alphabetic && leaderFollowsContent)
      ? contentLine
      : math.min(laid.leaderDy + leader, contentLine);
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
    this.mayReceiveFloats = false,
    this.floatHostRows = const <int>[],
    super.children,
  });

  /// Zero-based index of the child whose baseline represents this column.
  final int firstBaselineChildIndex;

  /// The column's text direction, read from the ambient [Directionality]
  /// even where its cross alignment does not need one: a child that avoids
  /// floats sits against the start edge of the band beside them. Creating
  /// and updating the column both read it here, so an update that keeps the
  /// direction leaves the column's layout as it is.
  @override
  TextDirection? getEffectiveTextDirection(BuildContext context) =>
      textDirection ?? Directionality.maybeOf(context);

  /// Whether the column's blocks were built to receive floats, so the
  /// column may receive [MarkdownFlowConstraints].
  final bool mayReceiveFloats;

  /// For a column whose children are a document's top-level rows, the
  /// ascending rows that host floats: the column lays its rows out in one
  /// top-level flow, each row after the one before it
  /// ([topLevelRowConstraints]), and grows to its lowest float, as a
  /// document holds its floats. Empty for any other column.
  final List<int> floatHostRows;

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
        mayReceiveFloats: mayReceiveFloats,
        floatHostRows: floatHostRows,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderFirstChildBaselineColumn renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject
      ..firstBaselineChildIndex = firstBaselineChildIndex
      ..mayReceiveFloats = mayReceiveFloats
      ..floatHostRows = floatHostRows;
  }
}

/// Render box backing [FirstChildBaselineColumn].
///
/// Under [MarkdownFlowConstraints] it is a block container of a flow of
/// floats: it lays its children out in sequence, each beside the floats it
/// received and those its earlier children placed, and reports the floats
/// its children placed ([placedFloats]). Under plain constraints it is the
/// [RenderFlex] it extends, unless it lays a document's top-level rows out
/// ([floatHostRows]).
final class RenderFirstChildBaselineColumn extends RenderFlex
    implements
        DirectAlphabeticBaselineBox,
        MarkdownLastBaselineBox,
        MarkdownLeastWidthBox,
        MarkdownFlowBox {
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
    this._firstBaselineChildIndex = 0,
    this.mayReceiveFloats = false,
    this._floatHostRows = const <int>[],
  });

  int _firstBaselineChildIndex;

  /// Whether the column's blocks were built to receive floats; in a debug
  /// build, a column without it asserts when it receives
  /// [MarkdownFlowConstraints].
  bool mayReceiveFloats;

  /// For a column of a document's top-level rows, the ascending rows that
  /// host floats; the rows are laid out in one top-level flow and the column
  /// grows to its lowest float. Empty for any other column.
  List<int> get floatHostRows => _floatHostRows;
  List<int> _floatHostRows;
  set floatHostRows(List<int> value) {
    if (listEquals(value, _floatHostRows)) {
      return;
    }
    _floatHostRows = value;
    markNeedsLayout();
  }

  @override
  double leastWidthFor(double leastTextWidth) =>
      _leastWidthOfFlex(this, leastTextWidth);

  FloatExclusions _placedFloats = FloatExclusions.none;

  @override
  FloatExclusions get placedFloats => _placedFloats;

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
    if (direction == Axis.vertical &&
        constraints.hasBoundedWidth &&
        constraints is MarkdownFlowConstraints) {
      final ({Size size, FloatExclusions placed}) laid = _layoutColumnInFlow(
        this,
        constraints,
        dry: true,
      );
      _dryFloats.record(constraints, laid.placed);
      return laid.size;
    }
    return super.computeDryLayout(constraints);
  }

  @override
  double get firstLineStartInset => _firstLineStartInsetOf(firstChild);

  @override
  void performLayout() {
    final BoxConstraints constraints = this.constraints;
    if (direction == Axis.vertical && constraints.hasBoundedWidth) {
      if (constraints is MarkdownFlowConstraints) {
        assert(
          mayReceiveFloats,
          'A block column built without mayReceiveFloats received '
          'MarkdownFlowConstraints.',
        );
        final ({Size size, FloatExclusions placed}) laid = _layoutColumnInFlow(
          this,
          constraints,
        );
        size = laid.size;
        _placedFloats = laid.placed;
        return;
      }
      if (_floatHostRows.isNotEmpty) {
        _placedFloats = FloatExclusions.none;
        size = _layoutTopLevelRows(constraints);
        return;
      }
    }
    _placedFloats = FloatExclusions.none;
    super.performLayout();
  }

  /// Zero-based index of the child whose baseline represents this column.
  int get firstBaselineChildIndex => _firstBaselineChildIndex;
  set firstBaselineChildIndex(int value) {
    if (value == _firstBaselineChildIndex) {
      return;
    }
    _firstBaselineChildIndex = value;
    markNeedsLayout();
  }

  /// Lays the column's rows out as a document's top-level flow: each row
  /// under [topLevelRowConstraints] after the row before it, the last row of
  /// a chain's reach containing its floats ([endFloatReachAt]), the column
  /// as tall as its rows or its lowest float, whichever is lower.
  Size _layoutTopLevelRows(BoxConstraints constraints) {
    final double width = constraints.maxWidth;
    final BoxConstraints plain = BoxConstraints.tightFor(width: width);
    double y = 0.0;
    double lowest = 0.0;
    int row = 0;
    RenderBox? previous;
    int? chainStart;
    for (RenderBox? child = firstChild; child != null; row++) {
      final FlexParentData data = child.parentData! as FlexParentData;
      final BoxConstraints rowConstraints = topLevelRowConstraints(
        plain,
        hostRows: _floatHostRows,
        row: row,
        previous: previous,
      );
      child.layout(rowConstraints, parentUsesSize: true);
      chainStart = topLevelChainStartOf(
        rowConstraints,
        hostRows: _floatHostRows,
        row: row,
        previousChainStart: chainStart,
      );
      endFloatReachAt(child, index: row, chainStart: chainStart);
      data.offset = Offset(0.0, y);
      final double bottom = floatBottomOf(child);
      if (bottom.isFinite) {
        lowest = math.max(lowest, y + bottom);
      }
      y += child.size.height;
      previous = child;
      child = data.nextSibling;
      if (child != null) {
        y += spacing;
      }
    }
    return constraints.constrain(Size(width, math.max(y, lowest)));
  }

  /// For a column of a document's top-level rows, hit tests the floats of
  /// the rows that host them first ([hitTestRowFloats]): a float reaches
  /// below its own row, into rows hit tested before it.
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_floatHostRows.isNotEmpty) {
      int row = 0;
      for (RenderBox? child = firstChild; child != null; row++) {
        final FlexParentData data = child.parentData! as FlexParentData;
        if (rowHostsFloats(_floatHostRows, row)) {
          final RenderBox host = child;
          if (result.addWithPaintOffset(
            offset: data.offset,
            position: position,
            hitTest: (BoxHitTestResult result, Offset local) =>
                hitTestRowFloats(result, row: host, position: local),
          )) {
            return true;
          }
        }
        child = data.nextSibling;
      }
    }
    return super.hitTestChildren(result, position: position);
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (_laysColumnInFlow(constraints)) {
      double? line;
      int index = 0;
      _layoutColumnInFlow(
        this,
        constraints as MarkdownFlowConstraints,
        dry: true,
        onPlaced: (RenderBox child, FlowChildLayout laid) {
          if (index++ == _firstBaselineChildIndex) {
            final double? own = child.getDryBaseline(
              laid.constraints,
              baseline,
            );
            line = own == null ? null : laid.offset.dy + own;
          }
        },
      );
      return line;
    }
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
    if (_laysColumnInFlow(constraints)) {
      double? line;
      _layoutColumnInFlow(
        this,
        constraints as MarkdownFlowConstraints,
        dry: true,
        onPlaced: (RenderBox child, FlowChildLayout laid) {
          final double? own = markdownDryLastBaselineOf(
            child,
            laid.constraints,
          );
          if (own != null) {
            line = laid.offset.dy + own;
          }
        },
      );
      return line;
    }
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

  /// Whether the column lays its blocks out in the flow of [constraints].
  bool _laysColumnInFlow(BoxConstraints constraints) =>
      direction == Axis.vertical &&
      constraints is MarkdownFlowConstraints &&
      constraints.hasBoundedWidth;

  /// The constraints each child is laid out under, within [constraints],
  /// which carry no floats.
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
///
/// Under [MarkdownFlowConstraints] it lays its content out beside the
/// floats it receives, with the leader before the content's first line, as
/// [RenderMarkdownItemRow] places a marker.
final class RenderMarkdownBaselineLeaderRow extends RenderFlex
    implements MarkdownFlowBox, MarkdownLeastWidthBox {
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
  double leastWidthFor(double leastTextWidth) =>
      _leastWidthOfFlex(this, leastTextWidth);

  FloatExclusions _placedFloats = FloatExclusions.none;

  @override
  FloatExclusions get placedFloats => _placedFloats;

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
    if (constraints is MarkdownFlowConstraints &&
        _laysOutInFlow(this, constraints)) {
      final _LeaderRowFlowLayout laid = _dryFlow(constraints);
      _dryFloats.record(constraints, laid.content.placed);
      return laid.size;
    }
    return super.computeDryLayout(constraints);
  }

  /// Where [performLayout] puts the row's children beside the floats of
  /// [constraints], computed without laying anything out.
  _LeaderRowFlowLayout _dryFlow(MarkdownFlowConstraints constraints) =>
      _layoutLeaderRowInFlow(
        this,
        constraints,
        alignBaselines: false,
        dry: true,
      );

  @override
  double get firstLineStartInset => _firstLineStartInsetOf(lastChild);

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (_laysOutInFlow(this, constraints)) {
      return _dryLeaderRowBaseline(
        this,
        _dryFlow(constraints as MarkdownFlowConstraints),
        baseline,
        leaderFollowsContent: true,
      );
    }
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
    final BoxConstraints constraints = this.constraints;
    if (constraints is MarkdownFlowConstraints &&
        _laysOutInFlow(this, constraints)) {
      final _LeaderRowFlowLayout laid = _layoutLeaderRowInFlow(
        this,
        constraints,
        alignBaselines: false,
      );
      size = laid.size;
      _placedFloats = laid.content.placed;
      _alignedBaseline = null;
      _alignLeaderToContent();
      return;
    }
    _placedFloats = FloatExclusions.none;
    super.performLayout();
    _alignedBaseline = null;
    _alignLeaderToContent();
  }

  /// Moves the leader so its baseline meets the content's first baseline,
  /// leaving the row's height as it is.
  void _alignLeaderToContent() {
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
    final BoxParentData contentData = content.parentData! as BoxParentData;
    final double leaderDy =
        contentData.offset.dy + contentBaseline - leaderBaseline;
    if (leaderDy != 0.0) {
      final BoxParentData leaderData = leader.parentData! as BoxParentData;
      leaderData.offset = Offset(leaderData.offset.dx, leaderDy);
    }
    _alignedBaseline = contentData.offset.dy + contentBaseline;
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
  const MarkdownItemRow({
    super.key,
    this.mayReceiveFloats = false,
    this.alignsBaselines = true,
    required super.children,
  }) : super(crossAxisAlignment: CrossAxisAlignment.start);

  /// Whether the item's blocks were built to receive floats, so the row may
  /// receive [MarkdownFlowConstraints].
  final bool mayReceiveFloats;

  /// Whether the marker and the content meet on their first baselines; when
  /// `false`, both keep the row's top, as a footnote definition's number
  /// does.
  final bool alignsBaselines;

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
        mayReceiveFloats: mayReceiveFloats,
        alignsBaselines: alignsBaselines,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownItemRow renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject
      ..mayReceiveFloats = mayReceiveFloats
      ..alignsBaselines = alignsBaselines;
  }
}

/// Render box of a [MarkdownItemRow].
///
/// Under [MarkdownFlowConstraints] it lays its marker and its content out
/// itself: the content, offset by the marker's gutter, lays its lines out
/// beside the floats it receives, and the marker sits just before the
/// content's first line, moved in by the content's
/// [MarkdownFlowBox.firstLineStartInset] on the content's start side (the
/// right in a right-to-left item).
final class RenderMarkdownItemRow extends RenderFlex
    implements
        DirectAlphabeticBaselineBox,
        MarkdownLastBaselineBox,
        MarkdownLeastWidthBox,
        MarkdownFlowBox {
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
    this.mayReceiveFloats = false,
    this._alignsBaselines = true,
  });

  /// Whether the item's blocks were built to receive floats; in a debug
  /// build, a row without it asserts when it receives
  /// [MarkdownFlowConstraints].
  bool mayReceiveFloats;

  /// Whether the marker and the content meet on their first baselines;
  /// when `false`, both keep the row's top.
  bool get alignsBaselines => _alignsBaselines;
  bool _alignsBaselines;
  set alignsBaselines(bool value) {
    if (value == _alignsBaselines) {
      return;
    }
    _alignsBaselines = value;
    markNeedsLayout();
  }

  @override
  double leastWidthFor(double leastTextWidth) =>
      _leastWidthOfFlex(this, leastTextWidth);

  FloatExclusions _placedFloats = FloatExclusions.none;

  @override
  FloatExclusions get placedFloats => _placedFloats;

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
    if (constraints is MarkdownFlowConstraints &&
        _laysOutInFlow(this, constraints)) {
      final _LeaderRowFlowLayout laid = _dryFlow(constraints);
      _dryFloats.record(constraints, laid.content.placed);
      return laid.size;
    }
    final Size drySize = super.computeDryLayout(constraints);
    final double rowHeight = _dryAlignment(constraints)?.rowHeight ?? 0.0;
    return rowHeight <= drySize.height
        ? drySize
        : constraints.constrain(Size(drySize.width, rowHeight));
  }

  /// Where [performLayout] puts the row's children beside the floats of
  /// [constraints], computed without laying anything out.
  _LeaderRowFlowLayout _dryFlow(MarkdownFlowConstraints constraints) =>
      _layoutLeaderRowInFlow(
        this,
        constraints,
        alignBaselines: _alignsBaselines,
        dry: true,
      );

  /// Where [performLayout] puts the marker and the content under
  /// [constraints], which carry no floats, so that they meet on their first baselines, computed from
  /// dry layouts alone; `null` when the row aligns no baselines, or either
  /// child has none.
  ({
    double markerDy,
    double contentDy,
    double alignedBaseline,
    double rowHeight,
  })?
  _dryAlignment(BoxConstraints constraints) {
    final RenderBox? marker = firstChild;
    final RenderBox? content = lastChild;
    if (!_alignsBaselines ||
        marker == null ||
        content == null ||
        identical(marker, content)) {
      return null;
    }
    final BoxConstraints Function(RenderBox) constraintsFor =
        _dryHorizontalChildConstraints(this, constraints);
    final double? markerBaseline = marker.getDryBaseline(
      constraintsFor(marker),
      TextBaseline.alphabetic,
    );
    if (markerBaseline == null) {
      return null;
    }
    final double? contentBaseline = content.getDryBaseline(
      constraintsFor(content),
      TextBaseline.alphabetic,
    );
    if (contentBaseline == null) {
      return null;
    }
    return alignBaselinePair(
      markerBaseline: markerBaseline,
      contentBaseline: contentBaseline,
      markerHeight: marker.getDryLayout(constraintsFor(marker)).height,
      contentHeight: content.getDryLayout(constraintsFor(content)).height,
    );
  }

  @override
  double get firstLineStartInset => _firstLineStartInsetOf(lastChild);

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
    if (_laysOutInFlow(this, constraints)) {
      return _dryLeaderRowBaseline(
        this,
        _dryFlow(constraints as MarkdownFlowConstraints),
        baseline,
      );
    }
    if (baseline == TextBaseline.alphabetic) {
      final double? aligned = _dryAlignment(constraints)?.alignedBaseline;
      if (aligned != null) {
        return aligned;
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
    if (_laysOutInFlow(this, constraints)) {
      final _LeaderRowFlowLayout laid = _dryFlow(
        constraints as MarkdownFlowConstraints,
      );
      final double? contentLast = markdownDryLastBaselineOf(
        content,
        laid.content.constraints,
      );
      if (contentLast != null) {
        return laid.content.offset.dy + contentLast;
      }
      final double? markerLast = markdownDryLastBaselineOf(
        marker,
        laid.leaderConstraints,
      );
      return markerLast == null ? null : laid.leaderDy + markerLast;
    }
    final BoxConstraints Function(RenderBox) constraintsFor =
        _dryHorizontalChildConstraints(this, constraints);
    final aligned = _dryAlignment(constraints);
    for (RenderBox? child = content; child != null;) {
      final double? baseline = markdownDryLastBaselineOf(
        child,
        constraintsFor(child),
      );
      if (baseline != null) {
        final double? dy = identical(child, content)
            ? aligned?.contentDy
            : identical(child, marker)
            ? aligned?.markerDy
            : null;
        return (dy ?? 0.0) + baseline;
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
    final BoxConstraints constraints = this.constraints;
    if (constraints is MarkdownFlowConstraints &&
        _laysOutInFlow(this, constraints)) {
      assert(
        mayReceiveFloats,
        'A list item row built without mayReceiveFloats received '
        'MarkdownFlowConstraints.',
      );
      final _LeaderRowFlowLayout laid = _layoutLeaderRowInFlow(
        this,
        constraints,
        alignBaselines: _alignsBaselines,
      );
      size = laid.size;
      _placedFloats = laid.content.placed;
      _alignedBaseline = laid.baseline;
      return;
    }
    _placedFloats = FloatExclusions.none;
    super.performLayout();
    _alignedBaseline = null;
    final RenderBox? marker = firstChild;
    final RenderBox? content = lastChild;
    if (!_alignsBaselines ||
        marker == null ||
        content == null ||
        identical(marker, content)) {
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
      RenderMarkdownRowBox(
        padding: padding,
        adaptive: adaptive,
        textDirection: Directionality.maybeOf(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownRowBox renderObject,
  ) {
    renderObject
      ..padding = padding
      ..adaptive = adaptive
      ..textDirection = Directionality.maybeOf(context);
  }
}

/// Render box of a [MarkdownRowPadding].
///
/// Under [MarkdownFlowConstraints] it passes the floats it receives on to
/// its child, moved by its padding, in place of the plain constraints
/// [RenderPadding] derives, and reports the floats its child placed. A
/// child that avoids floats sits against the start edge of the band beside
/// them in [textDirection], the ambient direction its widget passes.
final class RenderMarkdownRowBox extends RenderPadding
    implements MarkdownLastBaselineBox, MarkdownFlowBox {
  /// Creates a [RenderMarkdownRowBox].
  RenderMarkdownRowBox({
    required super.padding,
    required bool adaptive,
    super.textDirection,
  })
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

  FloatExclusions _placedFloats = FloatExclusions.none;

  @override
  FloatExclusions get placedFloats => _placedFloats;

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
      final PaddedFlowLayout laid = _dryFlow(constraints);
      _dryFloats.record(constraints, laid.placed);
      return laid.size;
    }
    return super.computeDryLayout(constraints);
  }

  /// Where [performLayout] puts the child beside the floats of
  /// [constraints], computed without laying it out.
  PaddedFlowLayout _dryFlow(MarkdownFlowConstraints constraints) =>
      layoutPaddedInFlow(
        this,
        constraints,
        padding.resolve(textDirection),
        dry: true,
      );

  @override
  double get firstLineStartInset => _firstLineStartInsetOf(child);

  @override
  void performLayout() {
    final BoxConstraints constraints = this.constraints;
    if (constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth) {
      final PaddedFlowLayout laid = layoutPaddedInFlow(
        this,
        constraints,
        padding.resolve(textDirection),
      );
      size = laid.size;
      _placedFloats = laid.placed;
      return;
    }
    _placedFloats = FloatExclusions.none;
    super.performLayout();
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth
      ? dryBaselineInFlow(this, _dryFlow(constraints).child, baseline)
      : super.computeDryBaseline(constraints, baseline);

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
      constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth
      ? dryLastBaselineInFlow(this, _dryFlow(constraints).child)
      : markdownDryPaddedLastBaseline(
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
