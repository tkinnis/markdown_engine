// Floated images in a flow: their boxes, the room they take from the lines
// beside them, the constraints that carry them to the blocks that follow,
// and where each one is placed.
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show
        FlutterError,
        debugPrint,
        immutable,
        listEquals,
        precisionErrorTolerance,
        protected,
        visibleForTesting;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, SingleChildRenderObjectWidget;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;

import 'fast_text.dart'
    show RenderHorizontalOverflowBox, RenderMarkdownFlowText;
import 'flow_transparent.dart';
import 'row_repaint.dart' show RenderMarkdownRowBox;

/// The most floated images one flow places; the floats after them in the
/// same flow are drawn as inline images on the baseline.
///
/// Placing a float reads every float placed before it, so the cap bounds the
/// placement work of one flow.
const int maxFloatsPerFlow = 256;

bool _debugFloatCapLogged = false;

/// How many rows after a row that hosts a float the top-level flow carries
/// that float: the blocks of the rows within this reach may receive floats
/// and are built to lay their lines out beside them.
///
/// It also bounds a chain of floats, the rows from a row that hosts a float
/// and receives none to the last row its floats and those of the hosts after
/// it reach: the last of the [maxFloatReachRows] rows from a chain's start
/// contains every float it carries ([endFloatReachAt]), so the row after it
/// starts below the lowest float, as `clear: both` places a block. It moves
/// that row down whenever a float reaches past the chain's last row: below a
/// float taller than that many rows of content, and below the last floats of
/// any run of more than that many rows that each receive a float, such as
/// short floats that each reach into the row after them.
const int maxFloatReachRows = 128;

bool _debugReachCapLogged = false;

/// Whether the top-level [row] may receive floats: it hosts one, or it lies
/// within [maxFloatReachRows] rows after a row of [hostRows], the ascending
/// rows that host floats.
///
/// One empty check when no row hosts a float; a binary search otherwise.
bool rowMayReceiveFloats(List<int> hostRows, int row) {
  if (hostRows.isEmpty || row < hostRows.first) {
    return false;
  }
  int low = 0;
  int high = hostRows.length;
  while (low < high) {
    final int mid = (low + high) >> 1;
    if (hostRows[mid] <= row) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return row - hostRows[low - 1] <= maxFloatReachRows;
}

/// How many of the [floats] floated images of one flow are placed as floats:
/// all of them up to [maxFloatsPerFlow], and that many past it.
///
/// In a debug build, the first flow the cap shortens logs it once.
int floatedCountOf(int floats) {
  if (floats <= maxFloatsPerFlow) {
    return floats;
  }
  assert(() {
    if (!_debugFloatCapLogged) {
      _debugFloatCapLogged = true;
      debugPrint(
        'markdown_engine_flutter: a flow holds $floats floated images; the '
        'first $maxFloatsPerFlow are placed as floats and the rest are drawn '
        'as inline images.',
      );
    }
    return true;
  }());
  return maxFloatsPerFlow;
}

/// The width a float of [imageWidth] reserves in its line band: its image and
/// the [gap] on its text side (`MarkdownBlockMetrics.floatGap`).
double floatMarginWidthOf(double imageWidth, double gap) => imageWidth + gap;

/// The margin box of a float whose image is drawn at [imageRect]: the image
/// with [gap] added on the side the text beside it runs, the right for a
/// [MarkdownFloatSide.left] float and the left for a right one.
Rect floatMarginRectOf(MarkdownFloatSide side, Rect imageRect, double gap) {
  final double marginWidth = floatMarginWidthOf(imageRect.width, gap);
  return switch (side) {
    MarkdownFloatSide.left => Rect.fromLTRB(
      imageRect.left,
      imageRect.top,
      imageRect.left + marginWidth,
      imageRect.bottom,
    ),
    MarkdownFloatSide.right => Rect.fromLTRB(
      imageRect.right - marginWidth,
      imageRect.top,
      imageRect.right,
      imageRect.bottom,
    ),
  };
}

/// A placed float as the flow reads it: its side, the rectangle its image is
/// drawn in and its margin box, in the coordinates of the box that holds it.
///
/// Lines, placement and the boxes that avoid floats read [marginRect];
/// decorations are clipped to stay outside [imageRect], so they show in the
/// gap between the image and the text.
@immutable
final class FloatExclusion {
  /// Creates an exclusion from its rectangles.
  const FloatExclusion({
    required this.side,
    required this.imageRect,
    required this.marginRect,
  });

  /// The exclusion of an image drawn at [imageRect] on [side], whose margin
  /// box adds [gap] on its text side ([floatMarginRectOf]).
  FloatExclusion.ofImage({
    required this.side,
    required this.imageRect,
    required double gap,
  }) : marginRect = floatMarginRectOf(side, imageRect, gap);

  /// The edge of the containing block the float sits against, the same in
  /// either text direction.
  final MarkdownFloatSide side;

  /// Where the image is drawn.
  final Rect imageRect;

  /// The image and the gap on its text side.
  final Rect marginRect;

  /// This exclusion moved by [offset].
  FloatExclusion translate(Offset offset) => FloatExclusion(
    side: side,
    imageRect: imageRect.shift(offset),
    marginRect: marginRect.shift(offset),
  );

  @override
  bool operator ==(Object other) =>
      other is FloatExclusion &&
      other.side == side &&
      other.imageRect == imageRect &&
      other.marginRect == marginRect;

  @override
  int get hashCode => Object.hash(side, imageRect, marginRect);

  @override
  String toString() => 'FloatExclusion($side, image: $imageRect)';
}

/// A float laid out in a flow: its side, the rectangle its image is drawn
/// in, its margin box and the render box that draws the image.
final class FloatBox {
  /// Creates a float whose image [box] is drawn at [imageRect] on [side],
  /// with a margin box [gap] wider on its text side
  /// (`MarkdownBlockMetrics.floatGap`).
  FloatBox({
    required this.side,
    required this.imageRect,
    required double gap,
    required this.box,
  }) : marginRect = floatMarginRectOf(side, imageRect, gap);

  /// The edge of the containing block the float sits against.
  final MarkdownFloatSide side;

  /// Where the image is drawn; decorations stay outside it.
  final Rect imageRect;

  /// The image and the gap on its text side; the flow reads this one.
  final Rect marginRect;

  /// The render box that draws the image.
  final RenderBox box;

  /// The float as the flow reads it.
  FloatExclusion get exclusion =>
      FloatExclusion(side: side, imageRect: imageRect, marginRect: marginRect);
}

/// The floats a box's lines and children must leave room for, in the box's
/// coordinates and in the order they were placed. A value: two sets of the
/// same floats are equal.
@immutable
final class FloatExclusions {
  /// Creates the set of [floats].
  const FloatExclusions([this.floats = const <FloatExclusion>[]]);

  /// No floats.
  static const FloatExclusions none = FloatExclusions();

  /// The floats, in the order they were placed.
  final List<FloatExclusion> floats;

  /// Whether the set holds no float.
  bool get isEmpty => floats.isEmpty;

  /// The number of floats in the set.
  int get length => floats.length;

  /// This set with [float] placed after the others.
  FloatExclusions adding(FloatExclusion float) =>
      FloatExclusions(<FloatExclusion>[...floats, float]);

  /// The floats of this set followed by those of [other].
  FloatExclusions union(FloatExclusions other) {
    if (other.isEmpty) {
      return this;
    }
    if (isEmpty) {
      return other;
    }
    return FloatExclusions(<FloatExclusion>[...floats, ...other.floats]);
  }

  /// Whether [margin] and the band between [top] and [bottom] share more
  /// height than [_fitTolerance]: a line that starts a rounding error above a
  /// float's bottom is below the float.
  static bool _crosses(Rect margin, double top, double bottom) =>
      margin.top < bottom - _fitTolerance &&
      margin.bottom > top + _fitTolerance;

  /// The room the floats leave between [top] and [bottom]: `left` is the
  /// right edge of the rightmost left float whose margin box crosses that
  /// band (negative infinity when none does), and `right` the left edge of
  /// the leftmost right float that crosses it (infinity when none does).
  ///
  /// The caller intersects the result with its own content box.
  ({double left, double right}) band(double top, double bottom) {
    double left = double.negativeInfinity;
    double right = double.infinity;
    for (final FloatExclusion float in floats) {
      final Rect margin = float.marginRect;
      if (!_crosses(margin, top, bottom)) {
        continue;
      }
      switch (float.side) {
        case MarkdownFloatSide.left:
          left = math.max(left, margin.right);
        case MarkdownFloatSide.right:
          right = math.min(right, margin.left);
      }
    }
    return (left: left, right: right);
  }

  /// The indices of the floats whose margin boxes cross the band between
  /// [top] and [bottom], ascending.
  List<int> crossing(double top, double bottom) => <int>[
    for (int i = 0; i < floats.length; i++)
      if (_crosses(floats[i].marginRect, top, bottom)) i,
  ];

  /// The nearest margin-box bottom more than [_fitTolerance] below [y], where
  /// the room beside the floats next grows, or infinity when no float reaches
  /// below it.
  double nextEdgeBelow(double y) {
    double next = double.infinity;
    for (final FloatExclusion float in floats) {
      final double bottom = float.marginRect.bottom;
      if (bottom > y + _fitTolerance && bottom < next) {
        next = bottom;
      }
    }
    return next;
  }

  /// This set moved by [offset], as the box at [offset] reads it.
  FloatExclusions translate(Offset offset) {
    if (isEmpty || offset == Offset.zero) {
      return this;
    }
    return FloatExclusions(<FloatExclusion>[
      for (final FloatExclusion float in floats) float.translate(offset),
    ]);
  }

  /// The lowest margin-box bottom, or negative infinity for no floats.
  double get bottom {
    double bottom = double.negativeInfinity;
    for (final FloatExclusion float in floats) {
      bottom = math.max(bottom, float.marginRect.bottom);
    }
    return bottom;
  }

  /// The margin-box top furthest down in the set, at or below which a float
  /// placed after them starts, or negative infinity for no floats.
  double get lowestTop {
    double top = double.negativeInfinity;
    for (final FloatExclusion float in floats) {
      top = math.max(top, float.marginRect.top);
    }
    return top;
  }

  /// The rectangles the images are drawn in, which decorations stay outside.
  List<Rect> get imageRects => <Rect>[
    for (final FloatExclusion float in floats) float.imageRect,
  ];

  @override
  bool operator ==(Object other) =>
      other is FloatExclusions && listEquals(other.floats, floats);

  @override
  int get hashCode => Object.hashAll(floats);

  @override
  String toString() => 'FloatExclusions($floats)';
}

/// Box constraints that also carry the floats a box's content must leave
/// room for.
///
/// A box that knows the float protocol reads [exclusions] and lays its lines
/// or children out beside them; a box that does not sees ordinary
/// constraints. [deflate], [loosen] and [tighten] return plain
/// [BoxConstraints], so a box that derives its child's constraints from them
/// hands no floats on, and that child avoids the floats as a whole.
class MarkdownFlowConstraints extends BoxConstraints {
  /// Creates constraints that carry [exclusions].
  MarkdownFlowConstraints({
    super.minWidth,
    super.maxWidth,
    super.minHeight,
    super.maxHeight,
    required this.exclusions,
  }) : assert(_debugCountCreated());

  /// The constraints of [constraints] carrying [exclusions].
  MarkdownFlowConstraints.from(
    BoxConstraints constraints, {
    required this.exclusions,
  }) : assert(_debugCountCreated()),
       super(
         minWidth: constraints.minWidth,
         maxWidth: constraints.maxWidth,
         minHeight: constraints.minHeight,
         maxHeight: constraints.maxHeight,
       );

  static bool _debugCountCreated() {
    _debugFlowConstraintsCreated++;
    return true;
  }

  /// The floats placed before the box, in its coordinates.
  final FloatExclusions exclusions;

  static BoxConstraints _plain(BoxConstraints constraints) =>
      constraints is MarkdownFlowConstraints
      ? BoxConstraints(
          minWidth: constraints.minWidth,
          maxWidth: constraints.maxWidth,
          minHeight: constraints.minHeight,
          maxHeight: constraints.maxHeight,
        )
      : constraints;

  @override
  BoxConstraints deflate(EdgeInsetsGeometry edges) =>
      _plain(super.deflate(edges));

  @override
  BoxConstraints loosen() => _plain(super.loosen());

  @override
  BoxConstraints tighten({double? width, double? height}) =>
      _plain(super.tighten(width: width, height: height));

  @override
  bool operator ==(Object other) =>
      other is MarkdownFlowConstraints &&
      super == other &&
      other.exclusions == exclusions;

  @override
  int get hashCode => Object.hash(super.hashCode, exclusions);

  @override
  String toString() =>
      'MarkdownFlowConstraints(${super.toString()}, $exclusions)';
}

int _debugFlowConstraintsCreated = 0;

/// The number of [MarkdownFlowConstraints] created in assert-enabled builds
/// since the last [debugResetFlowConstraintsCreated].
@visibleForTesting
int get debugFlowConstraintsCreated => _debugFlowConstraintsCreated;

/// Resets [debugFlowConstraintsCreated] to `0`.
@visibleForTesting
void debugResetFlowConstraintsCreated() {
  _debugFlowConstraintsCreated = 0;
}

/// A box that lays its content out beside the floats of the
/// [MarkdownFlowConstraints] it receives.
abstract interface class MarkdownFlowBox {
  /// The floats the box placed in its last layout, in its coordinates.
  FloatExclusions get placedFloats;

  /// The floats a layout under [constraints] would place, in the box's
  /// coordinates, computed without a layout, as [RenderBox.getDryLayout]
  /// computes the size: the dry run that answers the box's dry size under
  /// [constraints] also answers these ([DryPlacedFloats]).
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints);

  /// How far a float pushes the start of the box's first line in from its
  /// start edge, where a list marker beside that line is drawn.
  double get firstLineStartInset;
}

/// The floats each dry layout of a [MarkdownFlowBox] placed, by the
/// constraints of that dry layout.
///
/// The box records them from its [RenderBox.computeDryLayout] and reads
/// them through [RenderBox.getDryLayout], so one dry run answers both its
/// dry size and its dry floats, and a container asking its children for
/// both runs each child's dry flow once. The box clears them in
/// [RenderObject.markNeedsLayout], where its dry layouts are cleared.
final class DryPlacedFloats {
  final Map<BoxConstraints, FloatExclusions> _byConstraints =
      <BoxConstraints, FloatExclusions>{};

  /// Records the floats [placed] by a dry layout under [constraints].
  void record(BoxConstraints constraints, FloatExclusions placed) {
    if (placed.isEmpty) {
      _byConstraints.remove(constraints);
    } else {
      _byConstraints[constraints] = placed;
    }
  }

  /// The floats [box]'s dry layout under [constraints] placed, running that
  /// dry layout when [box] has not cached it.
  FloatExclusions read(RenderBox box, BoxConstraints constraints) {
    box.getDryLayout(constraints);
    return _byConstraints[constraints] ?? FloatExclusions.none;
  }

  /// Forgets every recorded dry layout.
  void clear() => _byConstraints.clear();
}

/// The box a container places for [box]: [box] itself or, through the
/// layout-transparent proxies above it ([isFlowTransparent]), the first
/// descendant that is not one. A proxy lays its child out with its own
/// constraints at offset zero, so that descendant receives the constraints
/// [box] receives, and its floats are in [box]'s coordinates.
RenderBox flowChildOf(RenderBox box) {
  RenderBox current = box;
  while (isFlowTransparent(current) &&
      current is RenderObjectWithChildMixin<RenderBox>) {
    final RenderBox? child =
        (current as RenderObjectWithChildMixin<RenderBox>).child;
    if (child == null) {
      return current;
    }
    current = child;
  }
  return current;
}

/// How a box that does not lay its content out beside floats avoids them,
/// as CSS 2.1 §9.5 places a box that establishes a block formatting context.
enum FloatAvoidance {
  /// The box takes the width of the band beside the floats, at the first
  /// band where it fits: a code block, display math, a diagram, a thematic
  /// break, an HTML or consumer widget, a frontmatter card.
  shrinkToBand,

  /// The box keeps its own width and goes beside the floats when it fits
  /// there, and below them otherwise: a table.
  besideIfFits,
}

/// How [box] avoids floats: through [flowChildOf] and through a horizontal
/// overflow box to its content, a table is [FloatAvoidance.besideIfFits]
/// and every other box [FloatAvoidance.shrinkToBand].
FloatAvoidance floatAvoidanceOf(RenderBox box) {
  final RenderBox content = flowChildOf(box);
  return content is RenderHorizontalOverflowBox && content.shrinksToFit
      ? FloatAvoidance.besideIfFits
      : FloatAvoidance.shrinkToBand;
}

/// Where a flow container placed a child, the child's size, the floats the
/// child placed, in the container's coordinates, and the constraints the
/// child was laid out under, which its dry baselines are read with.
typedef FlowChildLayout = ({
  Offset offset,
  Size size,
  FloatExclusions placed,
  BoxConstraints constraints,
});

/// Lays [child] out as a block of a flow container, with its top at [top]
/// and its start edge at [left], beside the floats of [exclusions] (the
/// floats the container received united with those its children placed
/// before [child], in the container's coordinates), and returns where it
/// goes, its size and the floats it placed.
///
/// [constraints] are the plain constraints the container gives [child]
/// without floats; their width is bounded.
///
/// * A child whose [flowChildOf] is a [MarkdownFlowBox] lays its lines and
///   children out beside the floats: it receives [constraints] as
///   [MarkdownFlowConstraints] carrying [exclusions] moved into its
///   coordinates, at ([left], [top]).
/// * Any other child avoids the floats that cross it ([floatAvoidanceOf]):
///   it is laid out under plain constraints at the first band at or below
///   [top] where it fits, against the band's start edge in [textDirection].
///   A child that no float crosses is laid out under [constraints] at
///   ([left], [top]).
///
/// With [dry], [child] is measured with [RenderBox.getDryLayout] and its
/// floats read with [MarkdownFlowBox.getDryPlacedFloats], and nothing is
/// laid out: the answer of a container's dry layout.
FlowChildLayout layoutFlowChild(
  RenderBox child, {
  required BoxConstraints constraints,
  required FloatExclusions exclusions,
  required double left,
  required double top,
  required TextDirection textDirection,
  bool dry = false,
}) {
  BoxConstraints given = constraints;
  Size lay(BoxConstraints constraints) {
    given = constraints;
    if (dry) {
      return child.getDryLayout(constraints);
    }
    child.layout(constraints, parentUsesSize: true);
    return child.size;
  }

  final RenderBox flow = flowChildOf(child);
  if (flow is MarkdownFlowBox) {
    final Offset offset = Offset(left, top);
    final MarkdownFlowConstraints inFlow = MarkdownFlowConstraints.from(
      constraints,
      exclusions: exclusions.translate(-offset),
    );
    final Size size = lay(inFlow);
    final FloatExclusions placed = dry
        ? (flow as MarkdownFlowBox).getDryPlacedFloats(inFlow)
        : (flow as MarkdownFlowBox).placedFloats;
    return (
      offset: offset,
      size: size,
      placed: placed.translate(offset),
      constraints: inFlow,
    );
  }
  final double width = constraints.maxWidth;
  if (exclusions.isEmpty || exclusions.bottom <= top || !width.isFinite) {
    return (
      offset: Offset(left, top),
      size: lay(constraints),
      placed: FloatExclusions.none,
      constraints: constraints,
    );
  }
  final FloatExclusions local = exclusions.translate(Offset(-left, 0));
  BoxConstraints at(double w) => BoxConstraints(
    minWidth: math.min(constraints.minWidth, w),
    maxWidth: w,
    minHeight: constraints.minHeight,
    maxHeight: constraints.maxHeight,
  );
  FloatBand band;
  Size size;
  switch (floatAvoidanceOf(child)) {
    case FloatAvoidance.besideIfFits:
      size = lay(at(width).loosen());
      band = nextBandFor(
        local,
        top: top,
        height: size.height,
        width: width,
        minWidth: size.width,
      );
    case FloatAvoidance.shrinkToBand:
      size = lay(constraints);
      double height = size.height;
      double y = top;
      band = nextBandFor(
        local,
        top: y,
        height: height,
        width: width,
        minWidth: _minAvoiderWidth,
      );
      for (int tries = 0; tries <= local.length; tries++) {
        final double room = band.right - band.left;
        if (room >= width - _fitTolerance) {
          break;
        }
        size = lay(at(room));
        if (size.height <= height + _fitTolerance) {
          break;
        }
        height = size.height;
        y = band.top;
        band = nextBandFor(
          local,
          top: y,
          height: height,
          width: width,
          minWidth: _minAvoiderWidth,
        );
      }
  }
  if (band.left <= _fitTolerance && band.right >= width - _fitTolerance) {
    // No float crosses the band: the child is laid out as without floats.
    return (
      offset: Offset(left, band.top),
      size: lay(constraints),
      placed: FloatExclusions.none,
      constraints: constraints,
    );
  }
  final double dx = switch (textDirection) {
    TextDirection.ltr => band.left,
    TextDirection.rtl => band.right - size.width,
  };
  return (
    offset: Offset(left + dx, band.top),
    size: size,
    placed: FloatExclusions.none,
    constraints: given,
  );
}

/// In a debug build, the ancestor of [leaf] that breaks the flow of floats
/// to it, for a leaf built to receive floats that received plain
/// [BoxConstraints]; `null` when nothing breaks it.
///
/// The walk goes up from [leaf] to its row (the nearest
/// [RenderMarkdownRowBox], or the nearest ancestor that is not a
/// [RenderBox]) through transparent proxies ([isFlowTransparent]) and
/// [MarkdownFlowBox]es, which pass floats on. The first other ancestor
/// breaks the flow unless it lies inside a box its flow container places by
/// [FloatAvoidance.besideIfFits] (a table, whose cells hold their own
/// lines), which is meant to avoid floats.
RenderBox? debugFlowBreakAbove(RenderBox leaf) {
  RenderBox? breaking;
  RenderObject? node = leaf.parent;
  RenderBox below = leaf;
  while (node is RenderBox) {
    if (node is MarkdownFlowBox) {
      if (breaking != null) {
        return floatAvoidanceOf(below) == FloatAvoidance.besideIfFits
            ? null
            : breaking;
      }
      if (node is RenderMarkdownRowBox) {
        return null;
      }
    } else if (!isFlowTransparent(node) && breaking == null) {
      breaking = node;
    }
    below = node;
    node = node.parent;
  }
  return breaking;
}

/// In a debug build, whether [constraints], the constraints of a paragraph
/// built without `mayReceiveFloats`, carry no float that reaches below the
/// paragraph's top: its block was not built to lay its lines out beside
/// floats, so the containers above it must not hand it any.
bool debugReceivesNoCrossingFloats(BoxConstraints constraints) {
  if (constraints is MarkdownFlowConstraints &&
      constraints.exclusions.bottom > 0) {
    throw FlutterError(
      'A paragraph built without mayReceiveFloats received '
      'MarkdownFlowConstraints whose floats cross it: '
      '${constraints.exclusions}.',
    );
  }
  return true;
}

/// The narrowest band a box that avoids floats is placed in; a narrower one
/// moves it down to the next float bottom.
const double _minAvoiderWidth = 1.0;

/// Whether [hostRows], ascending, holds [row].
bool _holdsRow(List<int> hostRows, int row) {
  int low = 0;
  int high = hostRows.length;
  while (low < high) {
    final int mid = (low + high) >> 1;
    final int at = hostRows[mid];
    if (at == row) {
      return true;
    }
    if (at < row) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return false;
}

/// The constraints the top-level flow lays [row] out under, laid out forward
/// after [previous], the row before it, or first when [previous] is `null`:
/// [plain] carrying the floats [previous] hands on ([outgoingFloatsOf], moved
/// by its extent), as [MarkdownFlowConstraints], for a row that may receive
/// floats ([rowMayReceiveFloats]) and either receives some or hosts one of
/// its own; [plain] for any other row.
///
/// One empty check when [hostRows], the ascending rows that host floats, is
/// empty.
BoxConstraints topLevelRowConstraints(
  BoxConstraints plain, {
  required List<int> hostRows,
  required int row,
  required RenderBox? previous,
}) {
  if (hostRows.isEmpty || !rowMayReceiveFloats(hostRows, row)) {
    return plain;
  }
  final FloatExclusions incoming = previous == null || !previous.hasSize
      ? FloatExclusions.none
      : outgoingFloatsOf(previous, extent: previous.size.height);
  if (incoming.isEmpty && !_holdsRow(hostRows, row)) {
    return plain;
  }
  return MarkdownFlowConstraints.from(plain, exclusions: incoming);
}

/// The floats a top-level [row] laid out at the top of its flow carries to
/// the row after it, which starts [extent] below the row's top: those it
/// received ([MarkdownFlowConstraints]) and those it placed, moved by
/// [extent], less those that end above that row.
FloatExclusions outgoingFloatsOf(RenderBox row, {required double extent}) {
  final BoxConstraints constraints = row.constraints;
  FloatExclusions all = constraints is MarkdownFlowConstraints
      ? constraints.exclusions
      : FloatExclusions.none;
  final RenderBox flow = flowChildOf(row);
  if (flow is MarkdownFlowBox) {
    all = all.union((flow as MarkdownFlowBox).placedFloats);
  }
  if (all.isEmpty || all.bottom <= extent) {
    return FloatExclusions.none;
  }
  return FloatExclusions(<FloatExclusion>[
    for (final FloatExclusion float in all.floats)
      if (float.marginRect.bottom > extent) float.translate(Offset(0, -extent)),
  ]);
}

/// The lowest float bottom a top-level [row] reaches, below its own top:
/// that of the floats it received and placed, or negative infinity for
/// none. The document's last row extends to it.
double floatBottomOf(RenderBox row) {
  final BoxConstraints constraints = row.constraints;
  double bottom = constraints is MarkdownFlowConstraints
      ? constraints.exclusions.bottom
      : double.negativeInfinity;
  final RenderBox flow = flowChildOf(row);
  if (flow is MarkdownFlowBox) {
    bottom = math.max(bottom, (flow as MarkdownFlowBox).placedFloats.bottom);
  }
  return bottom;
}

/// The row that starts the chain of floats a top-level [row] belongs to,
/// once it is laid out under [constraints] after the row before it, whose
/// chain [previousChainStart] started: that chain when [row] receives floats
/// ([MarkdownFlowConstraints]); [row] itself when it receives none and is
/// one of [hostRows], the ascending rows that host floats; `null` otherwise.
///
/// A chain runs from a row that hosts a float and receives none to the last
/// row that receives a float from it or from the hosts after it, so a row
/// laid out from its chain's start receives every float it would in a
/// layout of the whole document.
int? topLevelChainStartOf(
  BoxConstraints constraints, {
  required List<int> hostRows,
  required int row,
  required int? previousChainStart,
}) {
  if (constraints is MarkdownFlowConstraints &&
      !constraints.exclusions.isEmpty) {
    return previousChainStart ?? row;
  }
  return _holdsRow(hostRows, row) ? row : null;
}

/// Whether [row] is one of [hostRows], the ascending rows that host floats.
bool rowHostsFloats(List<int> hostRows, int row) => _holdsRow(hostRows, row);

/// Lays a top-level [row] out again as tall as the lowest float it received
/// or placed when that float reaches below it ([floatBottomOf]), so nothing
/// it carries reaches the row after it, and returns whether it grew.
///
/// The document's last row holds its floats this way, and so does the last
/// row of a chain's reach ([endFloatReachAt]).
bool layoutRowAroundFloats(RenderBox row) {
  final double bottom = floatBottomOf(row);
  if (bottom <= row.size.height + precisionErrorTolerance) {
    return false;
  }
  final BoxConstraints rowConstraints = row.constraints;
  final BoxConstraints taller = rowConstraints.copyWith(
    minHeight: math.min(bottom, rowConstraints.maxHeight),
  );
  row.layout(
    rowConstraints is MarkdownFlowConstraints
        ? MarkdownFlowConstraints.from(
            taller,
            exclusions: rowConstraints.exclusions,
          )
        : taller,
    parentUsesSize: true,
  );
  return true;
}

/// Ends the reach of the chain of floats [chainStart] starts at the top-level
/// [row] laid out at [index], when it is the chain's last row, the
/// [maxFloatReachRows]th from its start: the row grows to contain every
/// float it carries ([layoutRowAroundFloats]), so the row after it starts
/// below the lowest float and no chain is longer than [maxFloatReachRows]
/// rows.
///
/// In a debug build, the first time the cap moves a row it logs it once.
void endFloatReachAt(
  RenderBox row, {
  required int index,
  required int? chainStart,
}) {
  if (chainStart == null || index - chainStart != maxFloatReachRows - 1) {
    return;
  }
  if (!layoutRowAroundFloats(row)) {
    return;
  }
  assert(() {
    if (!_debugReachCapLogged) {
      _debugReachCapLogged = true;
      debugPrint(
        'markdown_engine_flutter: a chain of floats reaches '
        '$maxFloatReachRows rows; its last row contains its floats and the '
        'rows after it start below them.',
      );
    }
    return true;
  }());
}

/// Hit tests the floats a top-level [row] placed at [position], in the row's
/// coordinates, before anything else in the flow, and returns whether one
/// was hit.
///
/// A float may reach below its row and below every box between the row and
/// the flow text that draws it, each of which rejects a point outside its
/// own size, so an ordinary hit test never reaches it there. When a float's
/// image holds [position], that flow text is hit tested through its
/// transform to [row], and every box from its parent up to [row] is then
/// added to [result], as a hit test that reached the float through them
/// adds them, so the hover and pointer regions around the float's run
/// receive the point. Nothing is added when no image holds [position] or a
/// box on the way ignores, absorbs or hides pointers.
bool hitTestRowFloats(
  BoxHitTestResult result, {
  required RenderBox row,
  required Offset position,
}) {
  final RenderBox flow = flowChildOf(row);
  if (flow is! MarkdownFlowBox ||
      !_imageHolds((flow as MarkdownFlowBox).placedFloats, position)) {
    return false;
  }
  final RenderMarkdownFlowText? text = _flowTextWithFloatAt(flow, position);
  if (text == null) {
    return false;
  }
  final List<RenderBox> path = <RenderBox>[];
  RenderObject? node = text.parent;
  while (true) {
    if (node is! RenderBox || _blocksPointers(node)) {
      return false;
    }
    path.add(node);
    if (identical(node, row)) {
      break;
    }
    node = node.parent;
  }
  final bool hit = result.addWithPaintTransform(
    transform: text.getTransformTo(row),
    position: position,
    hitTest: (BoxHitTestResult result, Offset local) =>
        text.hitTest(result, position: local),
  );
  if (!hit) {
    return false;
  }
  for (final RenderBox box in path) {
    result.addWithPaintTransform(
      transform: box.getTransformTo(row),
      position: position,
      hitTest: (BoxHitTestResult result, Offset local) {
        result.add(BoxHitTestEntry(box, local));
        return true;
      },
    );
  }
  return true;
}

/// Whether the image of one of [floats] holds [position].
bool _imageHolds(FloatExclusions floats, Offset position) {
  for (final FloatExclusion float in floats.floats) {
    if (float.imageRect.contains(position)) {
      return true;
    }
  }
  return false;
}

/// The flow text at or below [box], a [MarkdownFlowBox] one of whose placed
/// floats holds [position] (in [box]'s coordinates), that draws that float:
/// found by following, from container to container, the child whose placed
/// floats hold the point.
RenderMarkdownFlowText? _flowTextWithFloatAt(RenderBox box, Offset position) {
  if (box is RenderMarkdownFlowText) {
    return box;
  }
  RenderMarkdownFlowText? found;
  box.visitChildren((RenderObject child) {
    if (found != null || child is! RenderBox) {
      return;
    }
    final RenderBox flow = flowChildOf(child);
    if (flow is! MarkdownFlowBox) {
      return;
    }
    final Matrix4 transform = Matrix4.identity();
    box.applyPaintTransform(child, transform);
    final Offset? offset = MatrixUtils.getAsTranslation(transform);
    if (offset == null) {
      return;
    }
    final Offset local = position - offset;
    if (_imageHolds((flow as MarkdownFlowBox).placedFloats, local)) {
      found = _flowTextWithFloatAt(flow, local);
    }
  });
  return found;
}

/// Whether [box] keeps pointers from the boxes below it.
bool _blocksPointers(RenderBox box) => switch (box) {
  final RenderIgnorePointer ignore => ignore.ignoring,
  final RenderAbsorbPointer absorb => absorb.absorbing,
  final RenderOffstage offstage => offstage.offstage,
  _ => false,
};

/// The content of a box that contains its floats, such as a table cell: a
/// flow of its own, as a box that establishes a block formatting context is
/// in CSS 2.1 §9.4.1.
///
/// Its render object is a [RenderMarkdownFlowRoot].
final class MarkdownFlowRoot extends SingleChildRenderObjectWidget {
  /// Creates a flow root around [child].
  const MarkdownFlowRoot({super.key, required super.child});

  @override
  RenderMarkdownFlowRoot createRenderObject(BuildContext context) =>
      RenderMarkdownFlowRoot();
}

/// A box whose content is a flow of its own: it lays its child out under
/// [MarkdownFlowConstraints] that carry no floats, so a flow text inside
/// places its own floats and the containers between them lay their blocks
/// out beside those floats, and grows to contain every float its content
/// placed.
///
/// It hands no float on ([placedFloats] is empty), so the boxes beside and
/// after it never receive its content's floats. Its dry layout and
/// intrinsic heights are its child's dry flow under the same constraints
/// ([MarkdownFlowBox.getDryPlacedFloats]), grown to the floats that flow
/// places, so they match its layout. Its intrinsic widths and baselines are
/// its child's: a flow text's max-content width holds its floats' margin
/// boxes beside its text and its min-content width the widest of them, so a
/// table sizes a column over a cell that holds a float from them.
///
/// A float may reach below the boxes between the root and the flow text
/// that draws it, each of which rejects a point outside its own size, so
/// the root hit tests its content's floats first ([hitTestRowFloats]).
final class RenderMarkdownFlowRoot extends RenderProxyBox
    implements MarkdownFlowBox {
  /// Creates a flow root around [child].
  RenderMarkdownFlowRoot([super.child]);

  @override
  FloatExclusions get placedFloats => FloatExclusions.none;

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      FloatExclusions.none;

  @override
  double get firstLineStartInset => 0.0;

  /// [constraints] carrying no floats: what the child is laid out under.
  static MarkdownFlowConstraints _inFlow(BoxConstraints constraints) =>
      MarkdownFlowConstraints.from(
        constraints,
        exclusions: FloatExclusions.none,
      );

  /// The root's size under [constraints] around a child of [childSize]
  /// whose content placed [floats], in the child's coordinates.
  static Size _sizeAround(
    BoxConstraints constraints,
    Size childSize,
    FloatExclusions floats,
  ) {
    double width = childSize.width;
    double height = childSize.height;
    for (final FloatExclusion float in floats.floats) {
      width = math.max(width, float.marginRect.right);
      height = math.max(height, float.marginRect.bottom);
    }
    return constraints.constrain(Size(width, height));
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_inFlow(constraints), parentUsesSize: true);
    final RenderBox flow = flowChildOf(child);
    size = _sizeAround(
      constraints,
      child.size,
      flow is MarkdownFlowBox
          ? (flow as MarkdownFlowBox).placedFloats
          : FloatExclusions.none,
    );
  }

  @override
  @protected
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.smallest;
    }
    final MarkdownFlowConstraints inFlow = _inFlow(constraints);
    final Size childSize = child.getDryLayout(inFlow);
    final RenderBox flow = flowChildOf(child);
    return _sizeAround(
      constraints,
      childSize,
      flow is MarkdownFlowBox
          ? (flow as MarkdownFlowBox).getDryPlacedFloats(inFlow)
          : FloatExclusions.none,
    );
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => child?.getDryBaseline(_inFlow(constraints), baseline);

  @override
  double computeMinIntrinsicHeight(double width) =>
      getDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      getDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final RenderBox? child = this.child;
    if (child != null &&
        hitTestRowFloats(result, row: child, position: position)) {
      return true;
    }
    return super.hitTestChildren(result, position: position);
  }
}

/// The floats whose images the decorations a box paints stay outside: those
/// its [constraints] carry ([MarkdownFlowConstraints]) united with those the
/// box placed itself, [placed], both in the box's coordinates.
///
/// So a quote's fill is clipped under a float placed before it and under a
/// float its own content holds. One type test when no float reaches the box.
FloatExclusions decorationExclusionsOf(
  BoxConstraints constraints, [
  FloatExclusions placed = FloatExclusions.none,
]) => constraints is MarkdownFlowConstraints
    ? constraints.exclusions.union(placed)
    : placed;

/// Calls [painter], which paints a decoration on [canvas], so that it draws
/// nothing inside the image rectangles of [exclusions], given in [canvas]'s
/// coordinates, and draws everywhere else as it would alone.
///
/// The area outside the images, within the canvas's clip, is cut into
/// rectangles ([rectsOutside]) and [painter] runs once under each as a hard
/// clip, so the rectangles meet without a seam and no pixel is painted twice.
/// The gap on a float's text side lies outside its image, so a decoration
/// shows in it, as a browser draws a block's background under the margin box
/// of a float. With no float, [painter] runs once, unclipped.
///
/// When [area] is given, [painter] draws only within it, and only the images
/// that overlap it are cut out: when no image overlaps [area], as for a float
/// that ends above it, [painter] runs once, unclipped.
void paintOutsideFloats(
  Canvas canvas,
  FloatExclusions exclusions,
  void Function() painter, {
  Rect? area,
}) {
  if (exclusions.isEmpty) {
    painter();
    return;
  }
  Rect bounds = canvas.getLocalClipBounds();
  if (area != null) {
    if (!area.overlaps(bounds)) {
      painter();
      return;
    }
    bounds = bounds.intersect(area);
  }
  final List<Rect> clips = rectsOutside(bounds, exclusions.imageRects);
  if (clips.length == 1 && clips.first == bounds) {
    painter();
    return;
  }
  for (final Rect clip in clips) {
    canvas
      ..save()
      ..clipRect(clip, doAntiAlias: false);
    painter();
    canvas.restore();
  }
}

/// The part of [bounds] outside every rectangle of [holes], as rectangles
/// that do not overlap, in horizontal slabs from top to bottom and, within a
/// slab, from left to right; [bounds] alone when no hole overlaps it.
///
/// Each slab lies between two consecutive top or bottom edges of the holes
/// that overlap [bounds], so a hole crosses a slab from its top to its
/// bottom or not at all.
List<Rect> rectsOutside(Rect bounds, List<Rect> holes) {
  final List<Rect> cut = <Rect>[
    for (final Rect hole in holes)
      if (hole.overlaps(bounds)) hole.intersect(bounds),
  ];
  if (cut.isEmpty) {
    return <Rect>[bounds];
  }
  final List<double> edges = <double>{
    bounds.top,
    bounds.bottom,
    for (final Rect hole in cut) ...<double>[hole.top, hole.bottom],
  }.toList()..sort();
  final List<Rect> outside = <Rect>[];
  for (int i = 0; i + 1 < edges.length; i++) {
    final double top = edges[i];
    final double bottom = edges[i + 1];
    final List<Rect> crossing = <Rect>[
      for (final Rect hole in cut)
        if (hole.top <= top && hole.bottom >= bottom) hole,
    ]..sort((Rect a, Rect b) => a.left.compareTo(b.left));
    double x = bounds.left;
    for (final Rect hole in crossing) {
      if (hole.left > x) {
        outside.add(Rect.fromLTRB(x, top, hole.left, bottom));
      }
      x = math.max(x, hole.right);
    }
    if (x < bounds.right) {
      outside.add(Rect.fromLTRB(x, top, bounds.right, bottom));
    }
  }
  return outside;
}

/// The room beside the floats where a line or a float goes: its `top` and
/// the `left` and `right` edges of the room, within the containing block.
typedef FloatBand = ({double top, double left, double right});

/// The first band at or below [top], [height] tall, in a containing block
/// [width] wide, that is at least [minWidth] wide between [exclusions], or
/// that no float crosses.
///
/// A band too narrow moves down to the next float bottom
/// ([FloatExclusions.nextEdgeBelow]); a band no float crosses is the whole
/// width, and is taken even when [minWidth] is wider.
FloatBand nextBandFor(
  FloatExclusions exclusions, {
  required double top,
  required double height,
  required double width,
  double minWidth = 0,
}) {
  double y = top;
  while (true) {
    final ({double left, double right}) edges = exclusions.band(y, y + height);
    final double left = math.max(0.0, edges.left);
    final double right = math.min(width, edges.right);
    final bool crossed =
        edges.left != double.negativeInfinity || edges.right != double.infinity;
    if (!crossed || right - left >= minWidth - _fitTolerance) {
      return (top: y, left: left, right: math.max(left, right));
    }
    final double next = exclusions.nextEdgeBelow(y);
    if (!next.isFinite) {
      return (top: y, left: left, right: math.max(left, right));
    }
    y = next;
  }
}

/// How far a box may overrun the room beside or above a float and still fit,
/// which absorbs the single-precision positions of text layout.
const double _fitTolerance = 0.01;

/// Whether a floated image of [imageSize], whose margin box adds [gap], fits
/// at [top] of a containing block [width] wide, beside the floats already
/// [placed] and [reserve], the width of the line's content before its
/// anchor: CSS 2.1 places a float at the top of the line that holds its
/// anchor when it fits there, and at the next line's top otherwise.
///
/// A float that comes after a float placed lower down never fits above it.
/// With no float beside it and no content before its anchor, a float fits
/// however wide it is.
bool floatFitsAt(
  FloatExclusions placed, {
  required Size imageSize,
  required double gap,
  required double top,
  required double width,
  double reserve = 0,
}) {
  if (placed.lowestTop > top + _fitTolerance) {
    return false;
  }
  final ({double left, double right}) edges = placed.band(
    top,
    top + imageSize.height,
  );
  final double room = math.min(width, edges.right) - math.max(0.0, edges.left);
  final double imageWidth = width.isFinite
      ? math.min(imageSize.width, math.max(0.0, width))
      : imageSize.width;
  if (room >= floatMarginWidthOf(imageWidth, gap) + reserve - _fitTolerance) {
    return true;
  }
  return reserve <= _fitTolerance &&
      edges.left == double.negativeInfinity &&
      edges.right == double.infinity;
}

int _debugPlaceFloatCalls = 0;

/// The number of [placeFloat] calls in assert-enabled builds since the last
/// [debugResetPlaceFloatCalls].
@visibleForTesting
int get debugPlaceFloatCalls => _debugPlaceFloatCalls;

/// Resets [debugPlaceFloatCalls] to `0`.
@visibleForTesting
void debugResetPlaceFloatCalls() {
  _debugPlaceFloatCalls = 0;
}

/// Places a floated image of [imageSize] on [side] of a containing block
/// [width] wide, at or below [top], beside the floats already [placed] in
/// the flow, as CSS 2.1 §9.5 places a float, and returns where it goes.
///
/// * The image is at most [width] wide (`max-width: 100%`); its margin box
///   adds [gap] on its text side ([floatMarginRectOf]).
/// * Its top is [top] (the top of the line that holds its anchor when it
///   fits there beside that line's content, [floatFitsAt], and the next
///   line's top otherwise) when its margin box fits there beside the floats
///   already placed; otherwise it moves down to the next float bottom until
///   it fits, or until no float crosses it ([nextBandFor]).
/// * It is never higher than a float placed before it.
/// * A left float sits against the right edge of the left floats beside it,
///   so left floats stack rightward from the left edge, and a right float
///   against the left edge of the right floats beside it. The sides are
///   physical, the same in a right-to-left flow.
FloatExclusion placeFloat({
  required FloatExclusions placed,
  required MarkdownFloatSide side,
  required Size imageSize,
  required double gap,
  required double top,
  required double width,
}) {
  assert(() {
    _debugPlaceFloatCalls++;
    return true;
  }());
  final double imageWidth = width.isFinite
      ? math.min(imageSize.width, math.max(0.0, width))
      : imageSize.width;
  final double marginWidth = floatMarginWidthOf(imageWidth, gap);
  final FloatBand band = nextBandFor(
    placed,
    top: math.max(top, placed.lowestTop),
    height: imageSize.height,
    width: width,
    minWidth: marginWidth,
  );
  final double marginLeft = switch (side) {
    MarkdownFloatSide.left => band.left,
    MarkdownFloatSide.right => band.right - marginWidth,
  };
  final double imageLeft = switch (side) {
    MarkdownFloatSide.left => marginLeft,
    MarkdownFloatSide.right => marginLeft + gap,
  };
  return FloatExclusion.ofImage(
    side: side,
    imageRect: Rect.fromLTWH(imageLeft, band.top, imageWidth, imageSize.height),
    gap: gap,
  );
}
