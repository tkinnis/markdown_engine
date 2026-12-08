import 'package:flutter/widgets.dart';

/// What an unordered list marker paints: its glyph, its style, the width of
/// its column and the ambient text settings it is laid out with.
@immutable
final class ListMarkerKey {
  /// Creates a [ListMarkerKey].
  ListMarkerKey({
    required this.glyph,
    required this.style,
    required this.width,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
  });

  /// The marker glyph.
  final String glyph;

  /// The resolved marker style.
  final TextStyle style;

  /// Width of the marker column the glyph is centred in.
  final double width;

  /// Ambient text direction.
  final TextDirection textDirection;

  /// Ambient text scaler.
  final TextScaler textScaler;

  /// Ambient locale.
  final Locale? locale;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ListMarkerKey &&
          glyph == other.glyph &&
          width == other.width &&
          textDirection == other.textDirection &&
          textScaler == other.textScaler &&
          locale == other.locale &&
          style == other.style;

  @override
  late final int hashCode = Object.hash(
    glyph,
    style,
    width,
    textDirection,
    textScaler,
    locale,
  );
}

/// The laid-out painters of the unordered list markers one host draws, one
/// per [ListMarkerKey], owned by that host.
///
/// Every bullet with the same key paints the same painter, so a list of N
/// items lays out one marker painter instead of N marker paragraphs. The
/// painter is configured as a text leaf's painter is (the glyph centred in
/// the marker column), so it places the glyph on the pixels a text leaf
/// would. The host clears it when its theme, environment or options change
/// and disposes it with itself; a bullet holds the painter it looked up only
/// until the cache is cleared, and looks it up again by key afterwards.
final class ListMarkerPainters {
  final Map<ListMarkerKey, TextPainter> _painters =
      <ListMarkerKey, TextPainter>{};

  /// Advances whenever [clear] disposes the painters, so a bullet that
  /// resolved a painter before can tell it is gone.
  int _generation = 0;

  /// Number of painters this cache holds.
  @visibleForTesting
  int get debugPainterCount => _painters.length;

  /// The painter for [key], laid out in its column; created on first use.
  TextPainter painterFor(ListMarkerKey key) => _painters[key] ??= TextPainter(
    text: TextSpan(text: key.glyph, style: key.style),
    textAlign: TextAlign.center,
    textDirection: key.textDirection,
    textScaler: key.textScaler,
    locale: key.locale,
  )..layout(minWidth: key.width, maxWidth: key.width);

  /// Disposes every painter; a bullet that asks afterwards gets a new one.
  void clear() {
    if (_painters.isEmpty) {
      return;
    }
    for (final TextPainter painter in _painters.values) {
      painter.dispose();
    }
    _painters.clear();
    _generation++;
  }
}

/// An unordered list marker drawn from its host's [ListMarkerPainters].
///
/// It has no semantics and is not selectable, as the marker of a list item
/// is neither read out nor copied.
final class MarkdownListBullet extends LeafRenderObjectWidget {
  /// Creates a [MarkdownListBullet].
  const MarkdownListBullet({
    super.key,
    required this.markerKey,
    required this.painters,
  });

  /// What the marker paints.
  final ListMarkerKey markerKey;

  /// The host's painter cache.
  final ListMarkerPainters painters;

  @override
  RenderMarkdownListBullet createRenderObject(BuildContext context) =>
      RenderMarkdownListBullet(markerKey: markerKey, painters: painters);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownListBullet renderObject,
  ) {
    renderObject
      ..markerKey = markerKey
      ..painters = painters;
  }
}

/// Render box of a [MarkdownListBullet]: the marker column's width by the
/// painter's line height.
final class RenderMarkdownListBullet extends RenderBox {
  /// Creates a [RenderMarkdownListBullet].
  RenderMarkdownListBullet({
    required ListMarkerKey markerKey,
    required ListMarkerPainters painters,
    // ignore: prefer_initializing_formals
  }) : _markerKey = markerKey,
       // ignore: prefer_initializing_formals
       _painters = painters;

  ListMarkerKey _markerKey;

  /// What the marker paints; an equal key changes nothing.
  ListMarkerKey get markerKey => _markerKey;
  set markerKey(ListMarkerKey value) {
    if (value == _markerKey) {
      return;
    }
    _markerKey = value;
    _painter = null;
    markNeedsLayout();
  }

  ListMarkerPainters _painters;

  /// The host's painter cache.
  ListMarkerPainters get painters => _painters;
  set painters(ListMarkerPainters value) {
    if (identical(value, _painters)) {
      return;
    }
    _painters = value;
    _painter = null;
    markNeedsLayout();
  }

  TextPainter? _painter;
  int _painterGeneration = -1;

  /// The painter for [markerKey], resolved once and held while the cache
  /// keeps it.
  TextPainter get _resolvedPainter {
    final TextPainter? held = _painter;
    if (held != null && _painterGeneration == _painters._generation) {
      return held;
    }
    _painterGeneration = _painters._generation;
    return _painter = _painters.painterFor(_markerKey);
  }

  Size _sizeFor(BoxConstraints constraints) =>
      constraints.constrain(Size(_markerKey.width, _resolvedPainter.height));

  @override
  double computeMinIntrinsicWidth(double height) => _markerKey.width;

  @override
  double computeMaxIntrinsicWidth(double height) => _markerKey.width;

  @override
  double computeMinIntrinsicHeight(double width) => _resolvedPainter.height;

  @override
  double computeMaxIntrinsicHeight(double width) => _resolvedPainter.height;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _sizeFor(constraints);

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) =>
      _resolvedPainter.computeDistanceToActualBaseline(TextBaseline.alphabetic);

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) =>
      _resolvedPainter.computeDistanceToActualBaseline(TextBaseline.alphabetic);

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
    _resolvedPainter.paint(context.canvas, offset);
  }
}
