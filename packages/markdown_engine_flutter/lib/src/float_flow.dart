// Floated images in a flow: their boxes, the room they take from the lines
// beside them, the constraints that carry them to the blocks that follow,
// and where each one is placed.
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show debugPrint, immutable, listEquals, visibleForTesting;
import 'package:flutter/rendering.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;

/// The most floated images one flow places; the floats after them in the
/// same flow are drawn as inline images on the baseline.
///
/// Placing a float reads every float placed before it, so the cap bounds the
/// placement work of one flow.
const int maxFloatsPerFlow = 256;

bool _debugFloatCapLogged = false;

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

/// The margin box of a float whose image is drawn at [imageRect]: the image
/// with [gap] added on the side the text beside it runs, the right for a
/// [MarkdownFloatSide.left] float and the left for a right one.
Rect floatMarginRectOf(MarkdownFloatSide side, Rect imageRect, double gap) =>
    switch (side) {
      MarkdownFloatSide.left => Rect.fromLTRB(
        imageRect.left,
        imageRect.top,
        imageRect.right + gap,
        imageRect.bottom,
      ),
      MarkdownFloatSide.right => Rect.fromLTRB(
        imageRect.left - gap,
        imageRect.top,
        imageRect.right,
        imageRect.bottom,
      ),
    };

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

  static bool _crosses(Rect margin, double top, double bottom) =>
      margin.top < bottom && margin.bottom > top;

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

  /// The nearest margin-box bottom below [y], where the room beside the
  /// floats next grows, or infinity when no float reaches below [y].
  double nextEdgeBelow(double y) {
    double next = double.infinity;
    for (final FloatExclusion float in floats) {
      final double bottom = float.marginRect.bottom;
      if (bottom > y && bottom < next) {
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

  /// How far a float pushes the start of the box's first line in from its
  /// start edge, where a list marker beside that line is drawn.
  double get firstLineStartInset;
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

/// How much narrower than the room a float may be and still fit, which
/// absorbs the single-precision positions of text layout.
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
  if (room >= imageWidth + gap + reserve - _fitTolerance) {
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
  final double marginWidth = imageWidth + gap;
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
