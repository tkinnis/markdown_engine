import 'dart:collection' show LinkedHashMap;
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/widgets.dart';

import 'row_repaint.dart' show DirectAlphabeticBaselineBox;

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

final LinkedHashMap<_BodyBaselineKey, double> _sharedBodyBaselines =
    LinkedHashMap<_BodyBaselineKey, double>();
bool _systemFontsListenerRegistered = false;

// Single-entry identity fast cache avoiding `_BodyBaselineKey` allocation and
// `TextStyle.hashCode` when a host queries the same resolved body style across
// consecutive list items.
TextStyle? _lastBaselineStyle;
TextDirection? _lastBaselineDirection;
TextScaler? _lastBaselineScaler;
Locale? _lastBaselineLocale;
double? _lastBaselineValue;

/// Number of uncached `TextPainter` layouts performed by
/// [measureBodyAlphabeticBaseline] in debug builds.
@visibleForTesting
int debugBodyBaselineMeasureCount = 0;

void _clearSharedBodyBaselines() {
  _sharedBodyBaselines.clear();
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
}) {
  if (!_systemFontsListenerRegistered) {
    _ensureSystemFontsListener();
  }
  if (_lastBaselineValue != null &&
      identical(style, _lastBaselineStyle) &&
      textDirection == _lastBaselineDirection &&
      textScaler == _lastBaselineScaler &&
      locale == _lastBaselineLocale) {
    return _lastBaselineValue!;
  }
  final _BodyBaselineKey key = _BodyBaselineKey(
    style: style,
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
  );
  final double? cached = _sharedBodyBaselines[key];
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
  final double baseline = painter.computeDistanceToActualBaseline(
    TextBaseline.alphabetic,
  );
  painter.dispose();
  if (_sharedBodyBaselines.length >= _maxSharedBodyBaselines) {
    _sharedBodyBaselines.remove(_sharedBodyBaselines.keys.first);
  }
  _sharedBodyBaselines[key] = baseline;
  _lastBaselineStyle = style;
  _lastBaselineDirection = textDirection;
  _lastBaselineScaler = textScaler;
  _lastBaselineLocale = locale;
  _lastBaselineValue = baseline;
  return baseline;
}

typedef _ListMarkerEntry = ({
  TextPainter painter,
  double bodyBaseline,
  double paintDy,
});

/// The laid-out painters of the unordered list markers one host draws, one
/// per [ListMarkerKey], owned by that host.
///
/// Every bullet with the same key paints the same painter, so a list of N
/// items lays out one marker painter instead of N marker paragraphs. The
/// painter is configured as a text leaf's painter is (the glyph centred in
/// the marker column), and each cached entry records the vertical baseline
/// adjustment (`paintDy`) needed so fallback-font glyphs align to the body
/// alphabetic baseline. The host clears it when its theme, environment or
/// options change and disposes it with itself; a bullet holds the entry it
/// looked up only until the cache is cleared, and looks it up again by key
/// afterwards.
final class ListMarkerPainters {
  final Map<ListMarkerKey, _ListMarkerEntry> _entries =
      <ListMarkerKey, _ListMarkerEntry>{};

  /// Advances whenever [clear] disposes the painters, so a bullet that
  /// resolved a painter before can tell it is gone.
  int _generation = 0;

  /// Number of painters this cache holds.
  @visibleForTesting
  int get debugPainterCount => _entries.length;

  _ListMarkerEntry _entryFor(ListMarkerKey key) {
    final _ListMarkerEntry? existing = _entries[key];
    if (existing != null) {
      return existing;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(text: key.glyph, style: key.style),
      textAlign: TextAlign.center,
      textDirection: key.textDirection,
      textScaler: key.textScaler,
      locale: key.locale,
    )..layout(minWidth: key.width, maxWidth: key.width);
    final double bodyBaseline = bodyBaselineFor(
      style: key.style,
      textDirection: key.textDirection,
      textScaler: key.textScaler,
      locale: key.locale,
    );
    final double glyphBaseline = painter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    final _ListMarkerEntry entry = (
      painter: painter,
      bodyBaseline: bodyBaseline,
      paintDy: bodyBaseline - glyphBaseline,
    );
    _entries[key] = entry;
    return entry;
  }

  /// The painter for [key], laid out in its column; created on first use.
  TextPainter painterFor(ListMarkerKey key) => _entryFor(key).painter;

  /// The alphabetic baseline of body text in [style] under the given ambient
  /// text settings, cached once per unique style and environment.
  double bodyBaselineFor({
    required TextStyle style,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
  }) => measureBodyAlphabeticBaseline(
    style: style,
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
  );

  /// Disposes every painter; a bullet that asks afterwards gets a new one.
  void clear() {
    if (_entries.isEmpty) {
      return;
    }
    for (final _ListMarkerEntry entry in _entries.values) {
      entry.painter.dispose();
    }
    _entries.clear();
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
final class RenderMarkdownListBullet extends RenderBox
    implements DirectAlphabeticBaselineBox {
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
    _entry = null;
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
    _entry = null;
    markNeedsLayout();
  }

  _ListMarkerEntry? _entry;
  int _painterGeneration = -1;

  /// The cached marker entry for [markerKey], resolved once and held while the
  /// cache keeps it.
  _ListMarkerEntry get _resolvedEntry {
    final _ListMarkerEntry? held = _entry;
    if (held != null && _painterGeneration == _painters._generation) {
      return held;
    }
    _painterGeneration = _painters._generation;
    return _entry = _painters._entryFor(_markerKey);
  }

  /// Vertical paint shift applied so fallback-font marker glyphs land on the
  /// body alphabetic baseline, exposed for package tests.
  @visibleForTesting
  double get debugPaintDy => _resolvedEntry.paintDy;

  Size _sizeFor(BoxConstraints constraints) => constraints.constrain(
    Size(_markerKey.width, _resolvedEntry.painter.height),
  );

  @override
  double computeMinIntrinsicWidth(double height) => _markerKey.width;

  @override
  double computeMaxIntrinsicWidth(double height) => _markerKey.width;

  @override
  double computeMinIntrinsicHeight(double width) =>
      _resolvedEntry.painter.height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _resolvedEntry.painter.height;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _sizeFor(constraints);

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _resolvedEntry.bodyBaseline;

  @override
  double get directAlphabeticBaseline => _resolvedEntry.bodyBaseline;

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) =>
      _resolvedEntry.bodyBaseline;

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
    final _ListMarkerEntry entry = _resolvedEntry;
    final Offset paintOffset = entry.paintDy == 0.0
        ? offset
        : Offset(offset.dx, offset.dy + entry.paintDy);
    entry.painter.paint(context.canvas, paintOffset);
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
