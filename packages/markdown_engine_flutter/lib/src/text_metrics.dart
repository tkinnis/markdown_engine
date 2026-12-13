import 'dart:collection' show LinkedHashMap;

import 'package:flutter/widgets.dart';

/// The vertical metrics of a text style's primary font at a text scale.
///
/// [ascent] is the distance from the alphabetic baseline up to the top of the
/// font's ascent, and [descent] the distance down to the bottom of its
/// descent, both in logical pixels at the scaled font size and both as the
/// font reports them: the style's line height (`TextStyle.height`) adds
/// leading around them and changes neither.
///
/// A layout that needs the x-height takes it as `0.5em`, the value CSS
/// Values and Units 4 §6.1.1 gives the `ex` unit when the font's own
/// x-height is not read.
@immutable
final class FontVerticalMetrics {
  const FontVerticalMetrics._({required this.ascent, required this.descent});

  /// Distance from the alphabetic baseline to the top of the font's ascent.
  final double ascent;

  /// Distance from the alphabetic baseline to the bottom of the font's
  /// descent.
  final double descent;

  /// The metrics of [style]'s primary font scaled by [scaler].
  ///
  /// Each distinct style and scaler is measured once, with one `TextPainter`
  /// layout, and cached; the cache is cleared when the system fonts change.
  static FontVerticalMetrics of(TextStyle style, TextScaler scaler) {
    final FontVerticalMetrics? last = _lastMetrics;
    if (last != null && identical(style, _lastStyle) && scaler == _lastScaler) {
      return last;
    }
    _ensureSystemFontsListener();
    final _MetricsKey key = _MetricsKey(style, scaler);
    final FontVerticalMetrics metrics =
        _metrics[key] ?? _measure(key, style, scaler);
    _lastStyle = style;
    _lastScaler = scaler;
    _lastMetrics = metrics;
    return metrics;
  }

  static FontVerticalMetrics _measure(
    _MetricsKey key,
    TextStyle style,
    TextScaler scaler,
  ) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: 'x', style: _fontOnly(style)),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final List<LineMetrics> lines = painter.computeLineMetrics();
    final FontVerticalMetrics metrics = lines.isEmpty
        ? const FontVerticalMetrics._(ascent: 0.0, descent: 0.0)
        : FontVerticalMetrics._(
            ascent: lines.first.ascent,
            descent: lines.first.descent,
          );
    painter.dispose();
    if (_metrics.length >= _maxEntries) {
      _metrics.remove(_metrics.keys.first);
    }
    _metrics[key] = metrics;
    return metrics;
  }

  /// [style]'s font selection without its line height, so the laid-out line
  /// reports the font's own ascent and descent.
  static TextStyle _fontOnly(TextStyle style) => TextStyle(
    fontFamily: style.fontFamily,
    fontFamilyFallback: style.fontFamilyFallback,
    fontSize: style.fontSize,
    fontWeight: style.fontWeight,
    fontStyle: style.fontStyle,
    fontFeatures: style.fontFeatures,
    fontVariations: style.fontVariations,
    locale: style.locale,
  );

  @override
  bool operator ==(Object other) =>
      other is FontVerticalMetrics &&
      ascent == other.ascent &&
      descent == other.descent;

  @override
  int get hashCode => Object.hash(ascent, descent);

  @override
  String toString() =>
      'FontVerticalMetrics(ascent: $ascent, descent: $descent)';
}

@immutable
final class _MetricsKey {
  const _MetricsKey(this.style, this.scaler);

  final TextStyle style;
  final TextScaler scaler;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _MetricsKey && scaler == other.scaler && style == other.style;

  @override
  int get hashCode => Object.hash(style, scaler);
}

const int _maxEntries = 64;

final LinkedHashMap<_MetricsKey, FontVerticalMetrics> _metrics =
    LinkedHashMap<_MetricsKey, FontVerticalMetrics>();

// Single-entry identity cache for consecutive queries with the same style
// object, which skips the key allocation and `TextStyle.hashCode`.
TextStyle? _lastStyle;
TextScaler? _lastScaler;
FontVerticalMetrics? _lastMetrics;

bool _systemFontsListenerRegistered = false;

void _clearMetrics() {
  _metrics.clear();
  _lastStyle = null;
  _lastScaler = null;
  _lastMetrics = null;
}

void _ensureSystemFontsListener() {
  if (_systemFontsListenerRegistered) {
    return;
  }
  try {
    PaintingBinding.instance.systemFonts.addListener(_clearMetrics);
    _systemFontsListenerRegistered = true;
  } on Object {
    // Pure unit tests may run before a Flutter binding is initialized.
  }
}
