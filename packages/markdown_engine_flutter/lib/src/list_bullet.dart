import 'dart:collection' show LinkedHashMap;
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/widgets.dart';

import 'fast_text.dart' show MarkdownRenderEnvironment;
import 'row_repaint.dart' show DirectAlphabeticBaselineBox;
import 'text_metrics.dart';
import 'theme.dart' show MarkdownListMetrics;

/// Cache key for the body-line alphabetic baseline measured under a style and
/// ambient text environment.
@immutable
final class _BodyBaselineKey {
  const _BodyBaselineKey({
    required this.style,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
  });

  final TextStyle style;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _BodyBaselineKey &&
          textDirection == other.textDirection &&
          textScaler == other.textScaler &&
          locale == other.locale &&
          style == other.style;

  @override
  int get hashCode => Object.hash(style, textDirection, textScaler, locale);
}

/// Returns the body line height in logical pixels under [textScaler].
double scaledBodyLineHeight({
  required double fontSize,
  required double lineHeight,
  required TextScaler textScaler,
}) => textScaler.scale(fontSize) * lineHeight;

/// Returns the top padding that vertically centres a task-list checkbox of
/// [checkboxSize] inside a single line of [lineHeightPx].
double taskCheckboxTopOffset({
  required double lineHeightPx,
  required double checkboxSize,
}) => math.max(0.0, (lineHeightPx - checkboxSize) * 0.5);

const int _maxSharedBodyBaselines = 64;

/// The alphabetic baseline and height of one body line.
typedef BodyLineMetrics = ({double baseline, double height});

final LinkedHashMap<_BodyBaselineKey, BodyLineMetrics> _sharedBodyBaselines =
    LinkedHashMap<_BodyBaselineKey, BodyLineMetrics>();
bool _systemFontsListenerRegistered = false;

// Single-entry identity fast cache avoiding `_BodyBaselineKey` allocation and
// `TextStyle.hashCode` when a host queries the same resolved body style across
// consecutive list items.
TextStyle? _lastBaselineStyle;
TextDirection? _lastBaselineDirection;
TextScaler? _lastBaselineScaler;
Locale? _lastBaselineLocale;
BodyLineMetrics? _lastBaselineValue;

/// Number of uncached `TextPainter` layouts performed by
/// [measureBodyAlphabeticBaseline] in debug builds.
@visibleForTesting
int debugBodyBaselineMeasureCount = 0;

void _clearSharedBodyBaselines() {
  _sharedBodyBaselines.clear();
  BulletGeometry._lastGeometry = null;
  _lastBaselineStyle = null;
  _lastBaselineDirection = null;
  _lastBaselineScaler = null;
  _lastBaselineLocale = null;
  _lastBaselineValue = null;
}

/// Clears the shared body-baseline cache for package tests.
@visibleForTesting
void debugClearBodyBaselineCache() {
  _clearSharedBodyBaselines();
}

/// Detaches the `systemFonts` listener without clearing cached baselines,
/// simulating entries cached before [PaintingBinding] initialized.
@visibleForTesting
void debugDetachBodyBaselineSystemFontsListener() {
  if (!_systemFontsListenerRegistered) {
    return;
  }
  try {
    PaintingBinding.instance.systemFonts.removeListener(
      _clearSharedBodyBaselines,
    );
  } on Object {
    // Pure unit tests may run before a Flutter binding is initialized.
  }
  _systemFontsListenerRegistered = false;
}

/// Compares two body-baseline cache keys for equality in package tests.
@visibleForTesting
bool debugBodyBaselineKeysEqual({
  required TextStyle styleA,
  required TextDirection textDirectionA,
  required TextScaler textScalerA,
  required Locale? localeA,
  required TextStyle styleB,
  required TextDirection textDirectionB,
  required TextScaler textScalerB,
  required Locale? localeB,
}) {
  final _BodyBaselineKey a = _BodyBaselineKey(
    style: styleA,
    textDirection: textDirectionA,
    textScaler: textScalerA,
    locale: localeA,
  );
  final _BodyBaselineKey b = _BodyBaselineKey(
    style: styleB,
    textDirection: textDirectionB,
    textScaler: textScalerB,
    locale: localeB,
  );
  return a == b;
}

void _ensureSystemFontsListener() {
  if (_systemFontsListenerRegistered) {
    return;
  }
  try {
    PaintingBinding.instance.systemFonts.addListener(_clearSharedBodyBaselines);
    _systemFontsListenerRegistered = true;
  } on Object {
    // Pure unit tests may run before a Flutter binding is initialized.
  }
}

/// Measures the alphabetic baseline of a single Latin body-text character
/// (`'x'`) laid out with [style] and the given ambient text settings, caching
/// the resulting metric across hosts and clearing it on system font changes.
double measureBodyAlphabeticBaseline({
  required TextStyle style,
  required TextDirection textDirection,
  required TextScaler textScaler,
  required Locale? locale,
}) => measureBodyLine(
  style: style,
  textDirection: textDirection,
  textScaler: textScaler,
  locale: locale,
).baseline;

/// Measures the alphabetic baseline and the height of one line holding a
/// single Latin body-text character (`'x'`) laid out with [style] and the
/// given ambient text settings, from the same cached layout as
/// [measureBodyAlphabeticBaseline].
BodyLineMetrics measureBodyLine({
  required TextStyle style,
  required TextDirection textDirection,
  required TextScaler textScaler,
  required Locale? locale,
}) {
  if (!_systemFontsListenerRegistered) {
    _ensureSystemFontsListener();
  }
  final BodyLineMetrics? last = _lastBaselineValue;
  if (last != null &&
      identical(style, _lastBaselineStyle) &&
      textDirection == _lastBaselineDirection &&
      textScaler == _lastBaselineScaler &&
      locale == _lastBaselineLocale) {
    return last;
  }
  final _BodyBaselineKey key = _BodyBaselineKey(
    style: style,
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
  );
  final BodyLineMetrics? cached = _sharedBodyBaselines[key];
  if (cached != null) {
    _lastBaselineStyle = style;
    _lastBaselineDirection = textDirection;
    _lastBaselineScaler = textScaler;
    _lastBaselineLocale = locale;
    _lastBaselineValue = cached;
    return cached;
  }
  assert(() {
    debugBodyBaselineMeasureCount++;
    return true;
  }());
  final TextPainter painter = TextPainter(
    text: TextSpan(text: 'x', style: style),
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
  )..layout();
  final BodyLineMetrics line = (
    baseline: painter.computeDistanceToActualBaseline(TextBaseline.alphabetic),
    height: painter.height,
  );
  painter.dispose();
  if (_sharedBodyBaselines.length >= _maxSharedBodyBaselines) {
    _sharedBodyBaselines.remove(_sharedBodyBaselines.keys.first);
  }
  _sharedBodyBaselines[key] = line;
  _lastBaselineStyle = style;
  _lastBaselineDirection = textDirection;
  _lastBaselineScaler = textScaler;
  _lastBaselineLocale = locale;
  _lastBaselineValue = line;
  return line;
}

/// The shape of an unordered list marker.
enum MarkdownBulletShape {
  /// A filled circle.
  disc,

  /// A stroked circle.
  circle,

  /// A filled square.
  square,
}

/// The marker shape of an unordered list nested in [depth] lists.
///
/// [depth] counts every ancestor list, ordered or not, and a footnote
/// definition as an item of the footnotes' list; a top-level list has depth
/// `0`. A list at depth `0` draws discs, at depth `1` circles, and at every
/// deeper level squares, as the HTML Standard's rendering section (§15.3.8)
/// styles nested `ul` and `ol` lists.
MarkdownBulletShape bulletShapeForDepth(int depth) => switch (depth) {
  <= 0 => MarkdownBulletShape.disc,
  1 => MarkdownBulletShape.circle,
  _ => MarkdownBulletShape.square,
};

/// Where and how large an unordered list marker is drawn in its column.
///
/// The marker box is [width] wide and one laid-out line of the marker style
/// tall, with the body alphabetic [baseline] of that style. The shape is a
/// square or circle [extent] wide whose centre is [centreDy] below the box
/// top: a third of the font's ascent above the baseline. A circle is stroked
/// [stroke] wide inside that extent.
@immutable
final class BulletGeometry {
  const BulletGeometry._({
    required this.width,
    required this.height,
    required this.baseline,
    required this.extent,
    required this.stroke,
    required this.centreDy,
  });

  /// The geometry of a [shape] marker in [markerStyle], in a list laid out
  /// with [metrics], under [env]'s text settings.
  ///
  /// With `a` the font's scaled ascent ([FontVerticalMetrics.ascent]) the
  /// shape's [extent] is `(a * 2 / 3 + 1) / 2`, about a third of the ascent,
  /// and its centre sits `a / 3` above the baseline. A circle's [stroke] is
  /// one logical pixel at a 16-pixel scaled font size and scales with it; a
  /// disc and a square have none. The column [width] is
  /// [MarkdownListMetrics.effectiveUnorderedMarkerWidth] at the style's font
  /// size.
  static BulletGeometry of(
    MarkdownBulletShape shape,
    MarkdownListMetrics metrics,
    TextStyle markerStyle,
    MarkdownRenderEnvironment env,
  ) {
    final BulletGeometry? last = _lastGeometry;
    if (last != null &&
        shape == _lastShape &&
        identical(metrics, _lastMetrics) &&
        identical(markerStyle, _lastStyle) &&
        env.textScaler == _lastScaler &&
        env.textDirection == _lastDirection &&
        env.locale == _lastLocale) {
      return last;
    }
    final double fontSize = markerStyle.fontSize ?? kDefaultFontSize;
    final double scaledFontSize = env.textScaler.scale(fontSize);
    final FontVerticalMetrics font = FontVerticalMetrics.of(
      markerStyle,
      env.textScaler,
    );
    final BodyLineMetrics line = measureBodyLine(
      style: markerStyle,
      textDirection: env.textDirection,
      textScaler: env.textScaler,
      locale: env.locale,
    );
    final double baseline = line.baseline;
    final BulletGeometry geometry = BulletGeometry._(
      width: metrics.effectiveUnorderedMarkerWidth(fontSize),
      height: line.height,
      baseline: baseline,
      extent: (font.ascent * 2 / 3 + 1) / 2,
      stroke: shape == MarkdownBulletShape.circle ? scaledFontSize / 16 : 0.0,
      centreDy: baseline - font.ascent / 3,
    );
    _lastShape = shape;
    _lastMetrics = metrics;
    _lastStyle = markerStyle;
    _lastScaler = env.textScaler;
    _lastDirection = env.textDirection;
    _lastLocale = env.locale;
    _lastGeometry = geometry;
    return geometry;
  }

  // Single-entry identity cache: the items of one list ask with the same
  // style and metrics objects.
  static MarkdownBulletShape? _lastShape;
  static MarkdownListMetrics? _lastMetrics;
  static TextStyle? _lastStyle;
  static TextScaler? _lastScaler;
  static TextDirection? _lastDirection;
  static Locale? _lastLocale;
  static BulletGeometry? _lastGeometry;

  /// Width of the marker column.
  final double width;

  /// Height of the marker box: one laid-out line of the marker style.
  final double height;

  /// Alphabetic baseline of body text in the marker style, from the box top.
  final double baseline;

  /// Side of the square, and diameter of the disc and of the circle's outer
  /// edge.
  final double extent;

  /// Stroke width of a circle; `0.0` for a filled shape.
  final double stroke;

  /// Distance from the box top to the shape's centre.
  final double centreDy;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BulletGeometry &&
          width == other.width &&
          height == other.height &&
          baseline == other.baseline &&
          extent == other.extent &&
          stroke == other.stroke &&
          centreDy == other.centreDy;

  @override
  int get hashCode =>
      Object.hash(width, height, baseline, extent, stroke, centreDy);

  @override
  String toString() =>
      'BulletGeometry(width: $width, height: $height, baseline: $baseline, '
      'extent: $extent, stroke: $stroke, centreDy: $centreDy)';
}

/// Paints a [shape] marker of [geometry] centred on [centre] with [paint]'s
/// colour: a disc and a square filled, a circle stroked inside its extent.
///
/// It sets [paint]'s style and stroke width, so a caller passes a paint kept
/// for markers only.
void paintMarkdownBullet(
  Canvas canvas,
  MarkdownBulletShape shape,
  BulletGeometry geometry,
  Offset centre,
  Paint paint,
) {
  switch (shape) {
    case MarkdownBulletShape.disc:
      paint.style = PaintingStyle.fill;
      canvas.drawCircle(centre, geometry.extent / 2, paint);
    case MarkdownBulletShape.circle:
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = geometry.stroke;
      canvas.drawCircle(centre, (geometry.extent - geometry.stroke) / 2, paint);
    case MarkdownBulletShape.square:
      paint.style = PaintingStyle.fill;
      canvas.drawRect(
        Rect.fromCenter(
          center: centre,
          width: geometry.extent,
          height: geometry.extent,
        ),
        paint,
      );
  }
}

/// An unordered list marker: a [shape] painted with [geometry] in [color].
///
/// It has no semantics and is not selectable, as the marker of a list item
/// is neither read out nor copied.
final class MarkdownListBullet extends LeafRenderObjectWidget {
  /// Creates a [MarkdownListBullet].
  const MarkdownListBullet({
    super.key,
    required this.shape,
    required this.geometry,
    required this.color,
  });

  /// The marker shape.
  final MarkdownBulletShape shape;

  /// The marker's box and shape geometry.
  final BulletGeometry geometry;

  /// The marker colour.
  final Color color;

  @override
  RenderMarkdownListBullet createRenderObject(BuildContext context) =>
      RenderMarkdownListBullet(shape: shape, geometry: geometry, color: color);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownListBullet renderObject,
  ) {
    renderObject.configure(shape: shape, geometry: geometry, color: color);
  }
}

/// Render box of a [MarkdownListBullet]: the marker column's width by one
/// line of the marker style, reporting that style's body baseline.
final class RenderMarkdownListBullet extends RenderBox
    implements DirectAlphabeticBaselineBox {
  /// Creates a [RenderMarkdownListBullet].
  RenderMarkdownListBullet({
    required this._shape,
    required this._geometry,
    required this._color,
  });

  MarkdownBulletShape _shape;
  BulletGeometry _geometry;
  Color _color;

  /// The shape this bullet paints, exposed for package tests.
  @visibleForTesting
  MarkdownBulletShape get debugShape => _shape;

  /// The marker's box and shape geometry.
  BulletGeometry get geometry => _geometry;

  /// The marker colour.
  Color get color => _color;

  /// Updates what the bullet paints: a new geometry lays it out again, a new
  /// shape or colour only repaints it, and equal values change nothing.
  void configure({
    required MarkdownBulletShape shape,
    required BulletGeometry geometry,
    required Color color,
  }) {
    if (geometry != _geometry) {
      _geometry = geometry;
      _shape = shape;
      _color = color;
      markNeedsLayout();
      return;
    }
    if (shape != _shape || color != _color) {
      _shape = shape;
      _color = color;
      markNeedsPaint();
    }
  }

  final Paint _paint = Paint();

  Size _sizeFor(BoxConstraints constraints) =>
      constraints.constrain(Size(_geometry.width, _geometry.height));

  @override
  double computeMinIntrinsicWidth(double height) => _geometry.width;

  @override
  double computeMaxIntrinsicWidth(double height) => _geometry.width;

  @override
  double computeMinIntrinsicHeight(double width) => _geometry.height;

  @override
  double computeMaxIntrinsicHeight(double width) => _geometry.height;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _sizeFor(constraints);

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _geometry.baseline;

  @override
  double get directAlphabeticBaseline => _geometry.baseline;

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) =>
      _geometry.baseline;

  /// Layouts of every bullet so far, counted in debug builds only.
  @visibleForTesting
  static int debugLayoutCount = 0;

  @override
  void performLayout() {
    assert(() {
      debugLayoutCount++;
      return true;
    }());
    size = _sizeFor(constraints);
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    paintMarkdownBullet(
      context.canvas,
      _shape,
      _geometry,
      offset + Offset(size.width / 2, _geometry.centreDy),
      _paint..color = _color,
    );
  }
}

/// Proxy box that reports a fixed alphabetic baseline for a GFM task-list
/// checkbox marker so `RenderMarkdownItemRow` aligns it with the first line of
/// the item's leading block.
final class MarkdownTaskCheckboxBaseline extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownTaskCheckboxBaseline].
  const MarkdownTaskCheckboxBaseline({
    super.key,
    required this.baselineOffset,
    required super.child,
  });

  /// Alphabetic baseline offset from the top of this box.
  final double baselineOffset;

  @override
  RenderMarkdownTaskCheckboxBaseline createRenderObject(BuildContext context) =>
      RenderMarkdownTaskCheckboxBaseline(baselineOffset: baselineOffset);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownTaskCheckboxBaseline renderObject,
  ) {
    renderObject.baselineOffset = baselineOffset;
  }
}

/// Render box backing [MarkdownTaskCheckboxBaseline].
final class RenderMarkdownTaskCheckboxBaseline extends RenderProxyBox
    implements DirectAlphabeticBaselineBox {
  /// Creates a [RenderMarkdownTaskCheckboxBaseline].
  RenderMarkdownTaskCheckboxBaseline({required double baselineOffset})
    // ignore: prefer_initializing_formals
    : _baselineOffset = baselineOffset;

  double _baselineOffset;

  /// Alphabetic baseline offset from the top of this box.
  double get baselineOffset => _baselineOffset;
  set baselineOffset(double value) {
    if (value == _baselineOffset) {
      return;
    }
    _baselineOffset = value;
    markNeedsLayout();
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _baselineOffset;

  @override
  double get directAlphabeticBaseline => _baselineOffset;

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) =>
      _baselineOffset;
}
