import 'dart:math' as math;

// Keeps ColorScheme/Theme/ThemeData compatibility with Flutter 3.32-3.50+ callers.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' show ColorScheme, Theme, ThemeData;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart' show AlertKind;

import 'design_values.dart';

double _lerpDouble(double a, double b, double t) => a + (b - a) * t;

Duration _lerpDuration(Duration a, Duration b, double t) => Duration(
  microseconds: (a.inMicroseconds + (b.inMicroseconds - a.inMicroseconds) * t)
      .round(),
);

Color? _lerpNullableColor(
  Color? a,
  Color? b,
  Color aFallback,
  Color bFallback,
  double t,
) {
  if (a == null && b == null) {
    return null;
  }
  return Color.lerp(a ?? aFallback, b ?? bFallback, t);
}

/// Color triple styling a single GitHub-style alert callout block.
@immutable
final class MarkdownAlertColors {
  /// Creates a [MarkdownAlertColors] specification.
  const MarkdownAlertColors({
    required this.border,
    required this.background,
    required this.foreground,
  });

  /// Accent color painted along the alert leading border.
  final Color border;

  /// Soft surface tint painted behind the alert body.
  final Color background;

  /// Foreground color used for the alert icon and title label.
  final Color foreground;

  /// Returns a copy with selected color fields replaced.
  MarkdownAlertColors copyWith({
    Color? border,
    Color? background,
    Color? foreground,
  }) {
    return MarkdownAlertColors(
      border: border ?? this.border,
      background: background ?? this.background,
      foreground: foreground ?? this.foreground,
    );
  }

  /// Linearly interpolates between two [MarkdownAlertColors] instances.
  static MarkdownAlertColors lerp(
    MarkdownAlertColors a,
    MarkdownAlertColors b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownAlertColors(
      border: Color.lerp(a.border, b.border, t) ?? b.border,
      background: Color.lerp(a.background, b.background, t) ?? b.background,
      foreground: Color.lerp(a.foreground, b.foreground, t) ?? b.foreground,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownAlertColors &&
          border == other.border &&
          background == other.background &&
          foreground == other.foreground;

  @override
  int get hashCode => Object.hash(border, background, foreground);
}

/// Complete palette styling all five [AlertKind] callout severities.
@immutable
final class MarkdownAlertPalette {
  /// Creates a [MarkdownAlertPalette] for all five GitHub alert kinds.
  const MarkdownAlertPalette({
    required this.note,
    required this.tip,
    required this.important,
    required this.warning,
    required this.caution,
  });

  /// Default light-mode alert palette aligned with GitHub callout conventions.
  const MarkdownAlertPalette.light()
    : note = const MarkdownAlertColors(
        border: Color(0xFF0969DA),
        background: Color(0x140969DA),
        foreground: Color(0xFF0969DA),
      ),
      tip = const MarkdownAlertColors(
        border: Color(0xFF1A7F37),
        background: Color(0x141A7F37),
        foreground: Color(0xFF1A7F37),
      ),
      important = const MarkdownAlertColors(
        border: Color(0xFF8250DF),
        background: Color(0x148250DF),
        foreground: Color(0xFF8250DF),
      ),
      warning = const MarkdownAlertColors(
        border: Color(0xFF9A6700),
        background: Color(0x18D29922),
        foreground: Color(0xFF9A6700),
      ),
      caution = const MarkdownAlertColors(
        border: Color(0xFFCF222E),
        background: Color(0x14CF222E),
        foreground: Color(0xFFCF222E),
      );

  /// Default dark-mode alert palette with accessible high-contrast tones.
  const MarkdownAlertPalette.dark()
    : note = const MarkdownAlertColors(
        border: Color(0xFF58A6FF),
        background: Color(0x2258A6FF),
        foreground: Color(0xFF79C0FF),
      ),
      tip = const MarkdownAlertColors(
        border: Color(0xFF3FB950),
        background: Color(0x223FB950),
        foreground: Color(0xFF56D364),
      ),
      important = const MarkdownAlertColors(
        border: Color(0xFFA371F7),
        background: Color(0x22A371F7),
        foreground: Color(0xFFD2A8FF),
      ),
      warning = const MarkdownAlertColors(
        border: Color(0xFFD29922),
        background: Color(0x22D29922),
        foreground: Color(0xFFE3B341),
      ),
      caution = const MarkdownAlertColors(
        border: Color(0xFFF85149),
        background: Color(0x22F85149),
        foreground: Color(0xFFFF7B72),
      );

  /// Colors for `[!NOTE]` callouts.
  final MarkdownAlertColors note;

  /// Colors for `[!TIP]` callouts.
  final MarkdownAlertColors tip;

  /// Colors for `[!IMPORTANT]` callouts.
  final MarkdownAlertColors important;

  /// Colors for `[!WARNING]` callouts.
  final MarkdownAlertColors warning;

  /// Colors for `[!CAUTION]` callouts.
  final MarkdownAlertColors caution;

  /// Returns the [MarkdownAlertColors] assigned to [kind].
  MarkdownAlertColors forKind(AlertKind kind) {
    switch (kind) {
      case AlertKind.note:
        return note;
      case AlertKind.tip:
        return tip;
      case AlertKind.important:
        return important;
      case AlertKind.warning:
        return warning;
      case AlertKind.caution:
        return caution;
    }
  }

  /// Returns a copy of this palette with selected alert kinds replaced.
  MarkdownAlertPalette copyWith({
    MarkdownAlertColors? note,
    MarkdownAlertColors? tip,
    MarkdownAlertColors? important,
    MarkdownAlertColors? warning,
    MarkdownAlertColors? caution,
  }) {
    return MarkdownAlertPalette(
      note: note ?? this.note,
      tip: tip ?? this.tip,
      important: important ?? this.important,
      warning: warning ?? this.warning,
      caution: caution ?? this.caution,
    );
  }

  /// Linearly interpolates between two [MarkdownAlertPalette] instances.
  static MarkdownAlertPalette lerp(
    MarkdownAlertPalette a,
    MarkdownAlertPalette b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownAlertPalette(
      note: MarkdownAlertColors.lerp(a.note, b.note, t),
      tip: MarkdownAlertColors.lerp(a.tip, b.tip, t),
      important: MarkdownAlertColors.lerp(a.important, b.important, t),
      warning: MarkdownAlertColors.lerp(a.warning, b.warning, t),
      caution: MarkdownAlertColors.lerp(a.caution, b.caution, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownAlertPalette &&
          note == other.note &&
          tip == other.tip &&
          important == other.important &&
          warning == other.warning &&
          caution == other.caution;

  @override
  int get hashCode => Object.hash(note, tip, important, warning, caution);
}

/// The border side a theme width of [width] draws in [color].
///
/// A width of 0 draws no line: the side is [BorderSide.none], since Flutter
/// paints a `BorderSide(width: 0)` as a hairline one physical pixel wide.
BorderSide themeBorderSide(Color color, double width) => themeDrawsLine(width)
    ? BorderSide(color: color, width: width)
    : BorderSide.none;

/// A [Border] whose four sides are the [themeBorderSide] of [color] and
/// [width].
///
/// A width of 0 draws no line: every side is [BorderSide.none], since Flutter
/// paints a `BorderSide(width: 0)` as a hairline one physical pixel wide.
Border themeBorderAll(Color color, double width) =>
    Border.fromBorderSide(themeBorderSide(color, width));

/// A [TableBorder] whose outer and inner lines are the [themeBorderSide] of
/// [color] and [width], with corners of [radius].
///
/// A width of 0 draws no line: the border keeps [radius] and has no sides,
/// since Flutter paints a `BorderSide(width: 0)` as a hairline one physical
/// pixel wide.
TableBorder themeTableBorder(Color color, double width, BorderRadius radius) {
  final BorderSide side = themeBorderSide(color, width);
  return TableBorder(
    top: side,
    right: side,
    bottom: side,
    left: side,
    horizontalInside: side,
    verticalInside: side,
    borderRadius: radius,
  );
}

/// Whether a painter strokes a line of the theme width [width].
///
/// A width of 0 draws no line: a painter skips the stroke when this is false,
/// since Flutter paints a `Paint` whose `strokeWidth` is 0 as a hairline one
/// physical pixel wide. The border helpers and every painter that draws a
/// theme width read this one test.
bool themeDrawsLine(double width) => width > 0;

/// Spacing, border-width, rule, and callout geometry for block-level Markdown
/// elements (headings, thematic breaks, blockquotes, alerts, definition lists,
/// and footnote sections), and the gap between a floated image and the text
/// beside it.
@immutable
final class MarkdownBlockMetrics {
  /// Creates a [MarkdownBlockMetrics] specification with built-in defaults.
  const MarkdownBlockMetrics({
    this.nestedBlockSpacingFactor = 0.75,
    this.majorHeadingTopPadding = 8.0,
    this.minorHeadingTopPadding = 4.0,
    this.headingDividerSpacing = 6.0,
    this.headingDividerThickness = 1.0,
    this.thematicBreakVerticalPadding = 8.0,
    this.thematicBreakThickness = 1.0,
    this.blockquoteBorderWidth = 4.0,
    this.blockquotePaddingStart = 14.0,
    this.blockquotePaddingEnd = 12.0,
    this.blockquotePaddingVertical = 10.0,
    this.blockquoteFallbackAlpha = 0.45,
    this.alertBorderWidth = 4.0,
    this.alertBorderRadius = 8.0,
    this.alertPaddingStart = 14.0,
    this.alertPaddingEnd = 14.0,
    this.alertPaddingTop = 10.0,
    this.alertPaddingBottom = 12.0,
    this.alertIconBadgeSize = 20.0,
    this.alertIconBadgeFillAlpha = 0.18,
    this.alertIconFontSize = 12.0,
    this.alertHeaderGap = 8.0,
    this.alertTitleFontScale = 0.94,
    this.alertBodySpacing = 8.0,
    this.definitionGroupSpacing = 10.0,
    this.definitionIndent = 16.0,
    this.definitionTopSpacing = 4.0,
    this.definitionBarWidth = 2.0,
    this.definitionContentPaddingStart = 10.0,
    this.footnoteRuleTopPadding = 8.0,
    this.footnoteRuleBottomPadding = 10.0,
    this.footnoteRuleThickness = 1.0,
    this.footnoteItemSpacing = 8.0,
    this.footnoteFontScale = 0.9,
    this.footnoteGutterWidth = 24.0,
    this.footnoteGutterGap = 8.0,
    this.footnoteTrailingWrapTopGap = 2.0,
    this.minNestedContentEm = 12.0,
    this.floatGap = defaultFloatGap,
  });

  /// Multiplier applied to [MarkdownThemeData.blockSpacing] inside nested
  /// containers such as blockquotes, alerts, and multi-block footnotes.
  final double nestedBlockSpacingFactor;

  /// Top padding applied above H1 and H2 headings.
  final double majorHeadingTopPadding;

  /// Top padding applied above H3 through H6 headings.
  final double minorHeadingTopPadding;

  /// Gap between H1/H2 heading text and its bottom rule.
  final double headingDividerSpacing;

  /// Height of the bottom rule under H1 and H2 headings.
  final double headingDividerThickness;

  /// Vertical padding above and below a thematic break rule.
  final double thematicBreakVerticalPadding;

  /// Height of a thematic break rule.
  final double thematicBreakThickness;

  /// Thickness of the leading accent bar on blockquotes.
  ///
  /// A width of 0 draws no line.
  final double blockquoteBorderWidth;

  /// Inner leading padding between the blockquote accent bar and content.
  final double blockquotePaddingStart;

  /// Inner trailing padding on blockquotes.
  final double blockquotePaddingEnd;

  /// Top and bottom inner padding on blockquotes.
  ///
  /// A blockquote whose first or last visible content is a blockquote,
  /// directly or through lists, aligned blocks, HTML blocks, the top of a
  /// footnote definition or the end of a definition list, leaves its padding
  /// at that edge to the inner blockquote, so nested quote bars start and end
  /// together.
  final double blockquotePaddingVertical;

  /// Fallback alpha applied to [MarkdownThemeData.codeBackground] when
  /// [MarkdownThemeData.blockquoteBackground] is `null`.
  final double blockquoteFallbackAlpha;

  /// Thickness of the leading accent bar on GitHub alerts.
  ///
  /// A width of 0 draws no line.
  final double alertBorderWidth;

  /// Trailing corner radius on GitHub alert callout containers.
  final double alertBorderRadius;

  /// Inner leading padding on GitHub alerts.
  final double alertPaddingStart;

  /// Inner trailing padding on GitHub alerts.
  final double alertPaddingEnd;

  /// Inner top padding on GitHub alerts.
  final double alertPaddingTop;

  /// Inner bottom padding on GitHub alerts.
  final double alertPaddingBottom;

  /// Diameter of the circular icon badge in GitHub alert headers.
  final double alertIconBadgeSize;

  /// Fill alpha applied to the alert border color inside the circular icon
  /// badge.
  final double alertIconBadgeFillAlpha;

  /// Font size of the glyph inside the alert icon badge.
  final double alertIconFontSize;

  /// Horizontal gap between the alert icon badge and the alert title.
  final double alertHeaderGap;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for alert titles.
  final double alertTitleFontScale;

  /// Vertical spacing between an alert header row and its body blocks.
  final double alertBodySpacing;

  /// Bottom spacing between adjacent groups in a definition list.
  final double definitionGroupSpacing;

  /// Leading indentation applied to definition list descriptions (`<dd>`).
  final double definitionIndent;

  /// Top spacing above each definition list description (`<dd>`).
  final double definitionTopSpacing;

  /// Width of the leading vertical accent bar on definition descriptions.
  ///
  /// A width of 0 draws no line.
  final double definitionBarWidth;

  /// Leading inner padding between the definition bar and description blocks.
  final double definitionContentPaddingStart;

  /// Top padding above the footnote section divider rule.
  final double footnoteRuleTopPadding;

  /// Bottom padding below the footnote section divider rule.
  final double footnoteRuleBottomPadding;

  /// Height of the footnote section divider rule.
  final double footnoteRuleThickness;

  /// Vertical spacing between adjacent footnote definitions.
  final double footnoteItemSpacing;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for footnote
  /// definitions.
  final double footnoteFontScale;

  /// Width of the end-aligned ordinal gutter for footnote definitions.
  final double footnoteGutterWidth;

  /// Horizontal gap between the footnote ordinal gutter and body content.
  final double footnoteGutterGap;

  /// Top spacing before the back-link line under a footnote definition whose
  /// last block is not a paragraph.
  final double footnoteTrailingWrapTopGap;

  /// Minimum readable content width, in multiples of
  /// [MarkdownThemeData.fontSize] (em), preserved inside deeply nested
  /// containers (blockquotes, alerts, lists, definition lists, `<details>`,
  /// `<figure>`, and footnote definitions reaching three or more container
  /// levels).
  ///
  /// When a deep container branch is tight, containers with yieldable end
  /// padding (blockquotes, default alerts, `<details>`, and `<figure>`) drop
  /// their end padding while keeping every border and start inset before the
  /// single nested level where remaining content width falls below this
  /// threshold activates horizontal scrolling. Shallow branches of one or two
  /// container levels keep their full end padding and do not scroll. Each item
  /// of an outermost list counts as a branch of its own, and scrolls without
  /// the items beside it. A bullet list of three or more levels inside a
  /// footnote flows as one inline box and scrolls sideways only when its text
  /// does not fit its line and the room left is less than its deepest text
  /// needs to preserve this width.
  final double minNestedContentEm;

  /// The space between a floated image (`<img align="left">` or
  /// `align="right"` under `MarkdownOptions.resolveHtml`) and the text
  /// beside it, added to the image on the side the text runs.
  ///
  /// Text, list markers and the blocks beside the float keep this far from
  /// the image; decorations behind them show in the gap.
  final double floatGap;

  /// Effective minimum readable content width (in logical pixels) inside
  /// deeply nested containers for body [fontSize] and [textScaler].
  double effectiveMinNestedContentWidth(
    double fontSize, {
    TextScaler textScaler = TextScaler.noScaling,
  }) => math.max(0.0, textScaler.scale(fontSize) * minNestedContentEm);

  /// Returns a copy with selected metrics replaced.
  MarkdownBlockMetrics copyWith({
    double? nestedBlockSpacingFactor,
    double? majorHeadingTopPadding,
    double? minorHeadingTopPadding,
    double? headingDividerSpacing,
    double? headingDividerThickness,
    double? thematicBreakVerticalPadding,
    double? thematicBreakThickness,
    double? blockquoteBorderWidth,
    double? blockquotePaddingStart,
    double? blockquotePaddingEnd,
    double? blockquotePaddingVertical,
    double? blockquoteFallbackAlpha,
    double? alertBorderWidth,
    double? alertBorderRadius,
    double? alertPaddingStart,
    double? alertPaddingEnd,
    double? alertPaddingTop,
    double? alertPaddingBottom,
    double? alertIconBadgeSize,
    double? alertIconBadgeFillAlpha,
    double? alertIconFontSize,
    double? alertHeaderGap,
    double? alertTitleFontScale,
    double? alertBodySpacing,
    double? definitionGroupSpacing,
    double? definitionIndent,
    double? definitionTopSpacing,
    double? definitionBarWidth,
    double? definitionContentPaddingStart,
    double? footnoteRuleTopPadding,
    double? footnoteRuleBottomPadding,
    double? footnoteRuleThickness,
    double? footnoteItemSpacing,
    double? footnoteFontScale,
    double? footnoteGutterWidth,
    double? footnoteGutterGap,
    double? footnoteTrailingWrapTopGap,
    double? minNestedContentEm,
    double? floatGap,
  }) {
    return MarkdownBlockMetrics(
      nestedBlockSpacingFactor:
          nestedBlockSpacingFactor ?? this.nestedBlockSpacingFactor,
      majorHeadingTopPadding:
          majorHeadingTopPadding ?? this.majorHeadingTopPadding,
      minorHeadingTopPadding:
          minorHeadingTopPadding ?? this.minorHeadingTopPadding,
      headingDividerSpacing:
          headingDividerSpacing ?? this.headingDividerSpacing,
      headingDividerThickness:
          headingDividerThickness ?? this.headingDividerThickness,
      thematicBreakVerticalPadding:
          thematicBreakVerticalPadding ?? this.thematicBreakVerticalPadding,
      thematicBreakThickness:
          thematicBreakThickness ?? this.thematicBreakThickness,
      blockquoteBorderWidth:
          blockquoteBorderWidth ?? this.blockquoteBorderWidth,
      blockquotePaddingStart:
          blockquotePaddingStart ?? this.blockquotePaddingStart,
      blockquotePaddingEnd: blockquotePaddingEnd ?? this.blockquotePaddingEnd,
      blockquotePaddingVertical:
          blockquotePaddingVertical ?? this.blockquotePaddingVertical,
      blockquoteFallbackAlpha:
          blockquoteFallbackAlpha ?? this.blockquoteFallbackAlpha,
      alertBorderWidth: alertBorderWidth ?? this.alertBorderWidth,
      alertBorderRadius: alertBorderRadius ?? this.alertBorderRadius,
      alertPaddingStart: alertPaddingStart ?? this.alertPaddingStart,
      alertPaddingEnd: alertPaddingEnd ?? this.alertPaddingEnd,
      alertPaddingTop: alertPaddingTop ?? this.alertPaddingTop,
      alertPaddingBottom: alertPaddingBottom ?? this.alertPaddingBottom,
      alertIconBadgeSize: alertIconBadgeSize ?? this.alertIconBadgeSize,
      alertIconBadgeFillAlpha:
          alertIconBadgeFillAlpha ?? this.alertIconBadgeFillAlpha,
      alertIconFontSize: alertIconFontSize ?? this.alertIconFontSize,
      alertHeaderGap: alertHeaderGap ?? this.alertHeaderGap,
      alertTitleFontScale: alertTitleFontScale ?? this.alertTitleFontScale,
      alertBodySpacing: alertBodySpacing ?? this.alertBodySpacing,
      definitionGroupSpacing:
          definitionGroupSpacing ?? this.definitionGroupSpacing,
      definitionIndent: definitionIndent ?? this.definitionIndent,
      definitionTopSpacing: definitionTopSpacing ?? this.definitionTopSpacing,
      definitionBarWidth: definitionBarWidth ?? this.definitionBarWidth,
      definitionContentPaddingStart:
          definitionContentPaddingStart ?? this.definitionContentPaddingStart,
      footnoteRuleTopPadding:
          footnoteRuleTopPadding ?? this.footnoteRuleTopPadding,
      footnoteRuleBottomPadding:
          footnoteRuleBottomPadding ?? this.footnoteRuleBottomPadding,
      footnoteRuleThickness:
          footnoteRuleThickness ?? this.footnoteRuleThickness,
      footnoteItemSpacing: footnoteItemSpacing ?? this.footnoteItemSpacing,
      footnoteFontScale: footnoteFontScale ?? this.footnoteFontScale,
      footnoteGutterWidth: footnoteGutterWidth ?? this.footnoteGutterWidth,
      footnoteGutterGap: footnoteGutterGap ?? this.footnoteGutterGap,
      footnoteTrailingWrapTopGap:
          footnoteTrailingWrapTopGap ?? this.footnoteTrailingWrapTopGap,
      minNestedContentEm: minNestedContentEm ?? this.minNestedContentEm,
      floatGap: floatGap ?? this.floatGap,
    );
  }

  /// Linearly interpolates between two [MarkdownBlockMetrics] instances.
  static MarkdownBlockMetrics lerp(
    MarkdownBlockMetrics a,
    MarkdownBlockMetrics b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownBlockMetrics(
      nestedBlockSpacingFactor: _lerpDouble(
        a.nestedBlockSpacingFactor,
        b.nestedBlockSpacingFactor,
        t,
      ),
      majorHeadingTopPadding: _lerpDouble(
        a.majorHeadingTopPadding,
        b.majorHeadingTopPadding,
        t,
      ),
      minorHeadingTopPadding: _lerpDouble(
        a.minorHeadingTopPadding,
        b.minorHeadingTopPadding,
        t,
      ),
      headingDividerSpacing: _lerpDouble(
        a.headingDividerSpacing,
        b.headingDividerSpacing,
        t,
      ),
      headingDividerThickness: _lerpDouble(
        a.headingDividerThickness,
        b.headingDividerThickness,
        t,
      ),
      thematicBreakVerticalPadding: _lerpDouble(
        a.thematicBreakVerticalPadding,
        b.thematicBreakVerticalPadding,
        t,
      ),
      thematicBreakThickness: _lerpDouble(
        a.thematicBreakThickness,
        b.thematicBreakThickness,
        t,
      ),
      blockquoteBorderWidth: _lerpDouble(
        a.blockquoteBorderWidth,
        b.blockquoteBorderWidth,
        t,
      ),
      blockquotePaddingStart: _lerpDouble(
        a.blockquotePaddingStart,
        b.blockquotePaddingStart,
        t,
      ),
      blockquotePaddingEnd: _lerpDouble(
        a.blockquotePaddingEnd,
        b.blockquotePaddingEnd,
        t,
      ),
      blockquotePaddingVertical: _lerpDouble(
        a.blockquotePaddingVertical,
        b.blockquotePaddingVertical,
        t,
      ),
      blockquoteFallbackAlpha: _lerpDouble(
        a.blockquoteFallbackAlpha,
        b.blockquoteFallbackAlpha,
        t,
      ),
      alertBorderWidth: _lerpDouble(a.alertBorderWidth, b.alertBorderWidth, t),
      alertBorderRadius: _lerpDouble(
        a.alertBorderRadius,
        b.alertBorderRadius,
        t,
      ),
      alertPaddingStart: _lerpDouble(
        a.alertPaddingStart,
        b.alertPaddingStart,
        t,
      ),
      alertPaddingEnd: _lerpDouble(a.alertPaddingEnd, b.alertPaddingEnd, t),
      alertPaddingTop: _lerpDouble(a.alertPaddingTop, b.alertPaddingTop, t),
      alertPaddingBottom: _lerpDouble(
        a.alertPaddingBottom,
        b.alertPaddingBottom,
        t,
      ),
      alertIconBadgeSize: _lerpDouble(
        a.alertIconBadgeSize,
        b.alertIconBadgeSize,
        t,
      ),
      alertIconBadgeFillAlpha: _lerpDouble(
        a.alertIconBadgeFillAlpha,
        b.alertIconBadgeFillAlpha,
        t,
      ),
      alertIconFontSize: _lerpDouble(
        a.alertIconFontSize,
        b.alertIconFontSize,
        t,
      ),
      alertHeaderGap: _lerpDouble(a.alertHeaderGap, b.alertHeaderGap, t),
      alertTitleFontScale: _lerpDouble(
        a.alertTitleFontScale,
        b.alertTitleFontScale,
        t,
      ),
      alertBodySpacing: _lerpDouble(a.alertBodySpacing, b.alertBodySpacing, t),
      definitionGroupSpacing: _lerpDouble(
        a.definitionGroupSpacing,
        b.definitionGroupSpacing,
        t,
      ),
      definitionIndent: _lerpDouble(a.definitionIndent, b.definitionIndent, t),
      definitionTopSpacing: _lerpDouble(
        a.definitionTopSpacing,
        b.definitionTopSpacing,
        t,
      ),
      definitionBarWidth: _lerpDouble(
        a.definitionBarWidth,
        b.definitionBarWidth,
        t,
      ),
      definitionContentPaddingStart: _lerpDouble(
        a.definitionContentPaddingStart,
        b.definitionContentPaddingStart,
        t,
      ),
      footnoteRuleTopPadding: _lerpDouble(
        a.footnoteRuleTopPadding,
        b.footnoteRuleTopPadding,
        t,
      ),
      footnoteRuleBottomPadding: _lerpDouble(
        a.footnoteRuleBottomPadding,
        b.footnoteRuleBottomPadding,
        t,
      ),
      footnoteRuleThickness: _lerpDouble(
        a.footnoteRuleThickness,
        b.footnoteRuleThickness,
        t,
      ),
      footnoteItemSpacing: _lerpDouble(
        a.footnoteItemSpacing,
        b.footnoteItemSpacing,
        t,
      ),
      footnoteFontScale: _lerpDouble(
        a.footnoteFontScale,
        b.footnoteFontScale,
        t,
      ),
      footnoteGutterWidth: _lerpDouble(
        a.footnoteGutterWidth,
        b.footnoteGutterWidth,
        t,
      ),
      footnoteGutterGap: _lerpDouble(
        a.footnoteGutterGap,
        b.footnoteGutterGap,
        t,
      ),
      footnoteTrailingWrapTopGap: _lerpDouble(
        a.footnoteTrailingWrapTopGap,
        b.footnoteTrailingWrapTopGap,
        t,
      ),
      minNestedContentEm: _lerpDouble(
        a.minNestedContentEm,
        b.minNestedContentEm,
        t,
      ),
      floatGap: _lerpDouble(a.floatGap, b.floatGap, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownBlockMetrics &&
          nestedBlockSpacingFactor == other.nestedBlockSpacingFactor &&
          majorHeadingTopPadding == other.majorHeadingTopPadding &&
          minorHeadingTopPadding == other.minorHeadingTopPadding &&
          headingDividerSpacing == other.headingDividerSpacing &&
          headingDividerThickness == other.headingDividerThickness &&
          thematicBreakVerticalPadding == other.thematicBreakVerticalPadding &&
          thematicBreakThickness == other.thematicBreakThickness &&
          blockquoteBorderWidth == other.blockquoteBorderWidth &&
          blockquotePaddingStart == other.blockquotePaddingStart &&
          blockquotePaddingEnd == other.blockquotePaddingEnd &&
          blockquotePaddingVertical == other.blockquotePaddingVertical &&
          blockquoteFallbackAlpha == other.blockquoteFallbackAlpha &&
          alertBorderWidth == other.alertBorderWidth &&
          alertBorderRadius == other.alertBorderRadius &&
          alertPaddingStart == other.alertPaddingStart &&
          alertPaddingEnd == other.alertPaddingEnd &&
          alertPaddingTop == other.alertPaddingTop &&
          alertPaddingBottom == other.alertPaddingBottom &&
          alertIconBadgeSize == other.alertIconBadgeSize &&
          alertIconBadgeFillAlpha == other.alertIconBadgeFillAlpha &&
          alertIconFontSize == other.alertIconFontSize &&
          alertHeaderGap == other.alertHeaderGap &&
          alertTitleFontScale == other.alertTitleFontScale &&
          alertBodySpacing == other.alertBodySpacing &&
          definitionGroupSpacing == other.definitionGroupSpacing &&
          definitionIndent == other.definitionIndent &&
          definitionTopSpacing == other.definitionTopSpacing &&
          definitionBarWidth == other.definitionBarWidth &&
          definitionContentPaddingStart ==
              other.definitionContentPaddingStart &&
          footnoteRuleTopPadding == other.footnoteRuleTopPadding &&
          footnoteRuleBottomPadding == other.footnoteRuleBottomPadding &&
          footnoteRuleThickness == other.footnoteRuleThickness &&
          footnoteItemSpacing == other.footnoteItemSpacing &&
          footnoteFontScale == other.footnoteFontScale &&
          footnoteGutterWidth == other.footnoteGutterWidth &&
          footnoteGutterGap == other.footnoteGutterGap &&
          footnoteTrailingWrapTopGap == other.footnoteTrailingWrapTopGap &&
          minNestedContentEm == other.minNestedContentEm &&
          floatGap == other.floatGap;

  @override
  int get hashCode => Object.hash(
    Object.hash(
      nestedBlockSpacingFactor,
      majorHeadingTopPadding,
      minorHeadingTopPadding,
      headingDividerSpacing,
      headingDividerThickness,
      thematicBreakVerticalPadding,
      thematicBreakThickness,
      blockquoteBorderWidth,
      blockquotePaddingStart,
      blockquotePaddingEnd,
      blockquotePaddingVertical,
      blockquoteFallbackAlpha,
      alertBorderWidth,
      alertBorderRadius,
      alertPaddingStart,
      alertPaddingEnd,
      alertPaddingTop,
      alertPaddingBottom,
      alertIconBadgeSize,
      alertIconBadgeFillAlpha,
    ),
    Object.hash(
      alertIconFontSize,
      alertHeaderGap,
      alertTitleFontScale,
      alertBodySpacing,
      definitionGroupSpacing,
      definitionIndent,
      definitionTopSpacing,
      definitionBarWidth,
      definitionContentPaddingStart,
      footnoteRuleTopPadding,
      footnoteRuleBottomPadding,
      footnoteRuleThickness,
      footnoteItemSpacing,
      footnoteFontScale,
      footnoteGutterWidth,
      footnoteGutterGap,
      footnoteTrailingWrapTopGap,
      minNestedContentEm,
      floatGap,
    ),
  );
}

/// Spacing, marker-width, and task-checkbox geometry for ordered,
/// unordered, and GFM task lists.
@immutable
final class MarkdownListMetrics {
  /// Creates a [MarkdownListMetrics] specification with built-in defaults.
  const MarkdownListMetrics({
    this.tightItemSpacing = 4.0,
    this.looseItemSpacing = 8.0,
    this.tightChildSpacing = 4.0,
    this.looseChildSpacingFactor = 0.65,
    this.markerGap = 8.0,
    this.unorderedMarkerWidth = 18.0,
    this.orderedMarkerMinWidth = 26.0,
    this.orderedMarkerCharWidthFactor = 0.65,
    this.checkboxSize = 16.0,
    this.checkboxBorderRadius = 3.5,
    this.checkboxBorderWidth = 1.5,
    this.checkboxGlyphFontSize = 11.0,
    this.checkboxStrokeWidth = 1.8,
    this.scaleWithFontSize = false,
  });

  /// Vertical spacing between adjacent items in a tight list.
  final double tightItemSpacing;

  /// Vertical spacing between adjacent items in a loose list.
  final double looseItemSpacing;

  /// Vertical spacing between child blocks inside a tight list item.
  final double tightChildSpacing;

  /// Multiplier applied to [MarkdownThemeData.blockSpacing] for child blocks
  /// inside a loose list item.
  final double looseChildSpacingFactor;

  /// Base horizontal gap between a list marker and item body.
  final double markerGap;

  /// Base box width reserved for unordered bullet markers.
  final double unorderedMarkerWidth;

  /// Minimum end-aligned gutter width reserved for ordered list markers.
  final double orderedMarkerMinWidth;

  /// Per-character width factor (relative to scaled font size) used to widen
  /// ordered list marker gutters for multi-digit numbers.
  final double orderedMarkerCharWidthFactor;

  /// Base side length of GFM task-list checkboxes.
  final double checkboxSize;

  /// Base corner radius of GFM task-list checkboxes.
  final double checkboxBorderRadius;

  /// Base border stroke width of GFM task-list checkboxes.
  ///
  /// A width of 0 draws no line.
  final double checkboxBorderWidth;

  /// Base font size of the checkmark glyph inside widget-rendered checkboxes.
  final double checkboxGlyphFontSize;

  /// Base stroke width of the checkmark path inside canvas-rendered checkboxes.
  ///
  /// A width of 0 draws no line.
  final double checkboxStrokeWidth;

  /// Whether task checkbox, unordered marker box, and marker gap dimensions
  /// scale proportionally with `fontSize / 16.0`.
  final bool scaleWithFontSize;

  /// Scale multiplier (`fontSize / 16.0` when [scaleWithFontSize] is `true`,
  /// or `1.0` when `false`).
  double scaleFactorFor(double fontSize) =>
      scaleWithFontSize ? fontSize / 16.0 : 1.0;

  /// Effective task checkbox side length for [fontSize].
  double effectiveCheckboxSize(double fontSize) =>
      checkboxSize * scaleFactorFor(fontSize);

  /// Effective unordered bullet box width for [fontSize].
  double effectiveUnorderedMarkerWidth(double fontSize) =>
      unorderedMarkerWidth * scaleFactorFor(fontSize);

  /// Effective horizontal gap between marker and item body for [fontSize].
  double effectiveMarkerGap(double fontSize) =>
      markerGap * scaleFactorFor(fontSize);

  /// Computes a shared end-aligned marker gutter width for an ordered list
  /// from [start], [itemCount], [delimiterLength], [fontSize], and
  /// [textScaler].
  double orderedMarkerWidth({
    required int start,
    required int itemCount,
    required int delimiterLength,
    required double fontSize,
    TextScaler textScaler = TextScaler.noScaling,
  }) {
    final int maxNumber = math.max(0, start) + math.max(0, itemCount - 1);
    int digits = 1;
    int value = maxNumber;
    while (value >= 10) {
      value ~/= 10;
      digits++;
    }
    final double scaledFont = textScaler.scale(fontSize);
    final double minWidth = orderedMarkerMinWidth * scaleFactorFor(scaledFont);
    final double charWidth =
        (digits + math.max(1, delimiterLength)) *
        scaledFont *
        orderedMarkerCharWidthFactor;
    return math.max(minWidth, charWidth);
  }

  /// Returns a copy with selected metrics replaced.
  MarkdownListMetrics copyWith({
    double? tightItemSpacing,
    double? looseItemSpacing,
    double? tightChildSpacing,
    double? looseChildSpacingFactor,
    double? markerGap,
    double? unorderedMarkerWidth,
    double? orderedMarkerMinWidth,
    double? orderedMarkerCharWidthFactor,
    double? checkboxSize,
    double? checkboxBorderRadius,
    double? checkboxBorderWidth,
    double? checkboxGlyphFontSize,
    double? checkboxStrokeWidth,
    bool? scaleWithFontSize,
  }) {
    return MarkdownListMetrics(
      tightItemSpacing: tightItemSpacing ?? this.tightItemSpacing,
      looseItemSpacing: looseItemSpacing ?? this.looseItemSpacing,
      tightChildSpacing: tightChildSpacing ?? this.tightChildSpacing,
      looseChildSpacingFactor:
          looseChildSpacingFactor ?? this.looseChildSpacingFactor,
      markerGap: markerGap ?? this.markerGap,
      unorderedMarkerWidth: unorderedMarkerWidth ?? this.unorderedMarkerWidth,
      orderedMarkerMinWidth:
          orderedMarkerMinWidth ?? this.orderedMarkerMinWidth,
      orderedMarkerCharWidthFactor:
          orderedMarkerCharWidthFactor ?? this.orderedMarkerCharWidthFactor,
      checkboxSize: checkboxSize ?? this.checkboxSize,
      checkboxBorderRadius: checkboxBorderRadius ?? this.checkboxBorderRadius,
      checkboxBorderWidth: checkboxBorderWidth ?? this.checkboxBorderWidth,
      checkboxGlyphFontSize:
          checkboxGlyphFontSize ?? this.checkboxGlyphFontSize,
      checkboxStrokeWidth: checkboxStrokeWidth ?? this.checkboxStrokeWidth,
      scaleWithFontSize: scaleWithFontSize ?? this.scaleWithFontSize,
    );
  }

  /// Linearly interpolates between two [MarkdownListMetrics] instances.
  static MarkdownListMetrics lerp(
    MarkdownListMetrics a,
    MarkdownListMetrics b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownListMetrics(
      tightItemSpacing: _lerpDouble(a.tightItemSpacing, b.tightItemSpacing, t),
      looseItemSpacing: _lerpDouble(a.looseItemSpacing, b.looseItemSpacing, t),
      tightChildSpacing: _lerpDouble(
        a.tightChildSpacing,
        b.tightChildSpacing,
        t,
      ),
      looseChildSpacingFactor: _lerpDouble(
        a.looseChildSpacingFactor,
        b.looseChildSpacingFactor,
        t,
      ),
      markerGap: _lerpDouble(a.markerGap, b.markerGap, t),
      unorderedMarkerWidth: _lerpDouble(
        a.unorderedMarkerWidth,
        b.unorderedMarkerWidth,
        t,
      ),
      orderedMarkerMinWidth: _lerpDouble(
        a.orderedMarkerMinWidth,
        b.orderedMarkerMinWidth,
        t,
      ),
      orderedMarkerCharWidthFactor: _lerpDouble(
        a.orderedMarkerCharWidthFactor,
        b.orderedMarkerCharWidthFactor,
        t,
      ),
      checkboxSize: _lerpDouble(a.checkboxSize, b.checkboxSize, t),
      checkboxBorderRadius: _lerpDouble(
        a.checkboxBorderRadius,
        b.checkboxBorderRadius,
        t,
      ),
      checkboxBorderWidth: _lerpDouble(
        a.checkboxBorderWidth,
        b.checkboxBorderWidth,
        t,
      ),
      checkboxGlyphFontSize: _lerpDouble(
        a.checkboxGlyphFontSize,
        b.checkboxGlyphFontSize,
        t,
      ),
      checkboxStrokeWidth: _lerpDouble(
        a.checkboxStrokeWidth,
        b.checkboxStrokeWidth,
        t,
      ),
      scaleWithFontSize: t < 0.5 ? a.scaleWithFontSize : b.scaleWithFontSize,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownListMetrics &&
          tightItemSpacing == other.tightItemSpacing &&
          looseItemSpacing == other.looseItemSpacing &&
          tightChildSpacing == other.tightChildSpacing &&
          looseChildSpacingFactor == other.looseChildSpacingFactor &&
          markerGap == other.markerGap &&
          unorderedMarkerWidth == other.unorderedMarkerWidth &&
          orderedMarkerMinWidth == other.orderedMarkerMinWidth &&
          orderedMarkerCharWidthFactor == other.orderedMarkerCharWidthFactor &&
          checkboxSize == other.checkboxSize &&
          checkboxBorderRadius == other.checkboxBorderRadius &&
          checkboxBorderWidth == other.checkboxBorderWidth &&
          checkboxGlyphFontSize == other.checkboxGlyphFontSize &&
          checkboxStrokeWidth == other.checkboxStrokeWidth &&
          scaleWithFontSize == other.scaleWithFontSize;

  @override
  int get hashCode => Object.hash(
    tightItemSpacing,
    looseItemSpacing,
    tightChildSpacing,
    looseChildSpacingFactor,
    markerGap,
    unorderedMarkerWidth,
    orderedMarkerMinWidth,
    orderedMarkerCharWidthFactor,
    checkboxSize,
    checkboxBorderRadius,
    checkboxBorderWidth,
    checkboxGlyphFontSize,
    checkboxStrokeWidth,
    scaleWithFontSize,
  );
}

/// Cell padding, minimum column width (columns otherwise size by automatic
/// table layout), grid border, radius, and caption metrics for Markdown and
/// HTML tables.
@immutable
final class MarkdownTableMetrics {
  /// Creates a [MarkdownTableMetrics] specification with built-in defaults.
  const MarkdownTableMetrics({
    this.cellPaddingHorizontal = 12.0,
    this.cellPaddingVertical = 8.0,
    this.minColumnWidth = 24.0,
    this.borderWidth = 1.0,
    this.borderRadius = 6.0,
    this.stripeFallbackAlpha = 0.35,
    this.captionBottomSpacing = 6.0,
    this.captionFontScale = 0.9,
  });

  /// Horizontal inner padding inside each table cell.
  final double cellPaddingHorizontal;

  /// Vertical inner padding inside each table cell.
  final double cellPaddingVertical;

  /// Minimum width reserved for each table column.
  final double minColumnWidth;

  /// Stroke width of outer and interior table grid borders.
  ///
  /// A width of 0 draws no line.
  final double borderWidth;

  /// Corner radius of widget-rendered tables.
  final double borderRadius;

  /// Fallback alpha applied to [MarkdownThemeData.codeBackground] when
  /// [MarkdownThemeData.tableStripeBackground] is `null`.
  final double stripeFallbackAlpha;

  /// Bottom spacing between an HTML `<caption>` and its table grid.
  final double captionBottomSpacing;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for table
  /// captions.
  final double captionFontScale;

  /// Returns a copy with selected metrics replaced.
  MarkdownTableMetrics copyWith({
    double? cellPaddingHorizontal,
    double? cellPaddingVertical,
    double? minColumnWidth,
    double? borderWidth,
    double? borderRadius,
    double? stripeFallbackAlpha,
    double? captionBottomSpacing,
    double? captionFontScale,
  }) {
    return MarkdownTableMetrics(
      cellPaddingHorizontal:
          cellPaddingHorizontal ?? this.cellPaddingHorizontal,
      cellPaddingVertical: cellPaddingVertical ?? this.cellPaddingVertical,
      minColumnWidth: minColumnWidth ?? this.minColumnWidth,
      borderWidth: borderWidth ?? this.borderWidth,
      borderRadius: borderRadius ?? this.borderRadius,
      stripeFallbackAlpha: stripeFallbackAlpha ?? this.stripeFallbackAlpha,
      captionBottomSpacing: captionBottomSpacing ?? this.captionBottomSpacing,
      captionFontScale: captionFontScale ?? this.captionFontScale,
    );
  }

  /// Linearly interpolates between two [MarkdownTableMetrics] instances.
  static MarkdownTableMetrics lerp(
    MarkdownTableMetrics a,
    MarkdownTableMetrics b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownTableMetrics(
      cellPaddingHorizontal: _lerpDouble(
        a.cellPaddingHorizontal,
        b.cellPaddingHorizontal,
        t,
      ),
      cellPaddingVertical: _lerpDouble(
        a.cellPaddingVertical,
        b.cellPaddingVertical,
        t,
      ),
      minColumnWidth: _lerpDouble(a.minColumnWidth, b.minColumnWidth, t),
      borderWidth: _lerpDouble(a.borderWidth, b.borderWidth, t),
      borderRadius: _lerpDouble(a.borderRadius, b.borderRadius, t),
      stripeFallbackAlpha: _lerpDouble(
        a.stripeFallbackAlpha,
        b.stripeFallbackAlpha,
        t,
      ),
      captionBottomSpacing: _lerpDouble(
        a.captionBottomSpacing,
        b.captionBottomSpacing,
        t,
      ),
      captionFontScale: _lerpDouble(a.captionFontScale, b.captionFontScale, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownTableMetrics &&
          cellPaddingHorizontal == other.cellPaddingHorizontal &&
          cellPaddingVertical == other.cellPaddingVertical &&
          minColumnWidth == other.minColumnWidth &&
          borderWidth == other.borderWidth &&
          borderRadius == other.borderRadius &&
          stripeFallbackAlpha == other.stripeFallbackAlpha &&
          captionBottomSpacing == other.captionBottomSpacing &&
          captionFontScale == other.captionFontScale;

  @override
  int get hashCode => Object.hash(
    cellPaddingHorizontal,
    cellPaddingVertical,
    minColumnWidth,
    borderWidth,
    borderRadius,
    stripeFallbackAlpha,
    captionBottomSpacing,
    captionFontScale,
  );
}

/// Card, badge, disclosure chevron, inline chip, keycap, image placeholder,
/// math block, Mermaid toolbar, and focus-ring geometry across Markdown chrome.
@immutable
final class MarkdownChromeMetrics {
  /// Creates a [MarkdownChromeMetrics] specification with built-in defaults.
  const MarkdownChromeMetrics({
    this.cardBorderRadius = 8.0,
    this.cardBorderWidth = 1.0,
    this.focusBorderWidth = 1.5,
    this.focusBorderRadius = 4.0,
    this.codeHeaderPaddingHorizontal = 12.0,
    this.codeHeaderPaddingVertical = 6.0,
    this.codeBodyPadding = 12.0,
    this.codeBadgeFontScale = 0.8,
    this.codeBadgeFillAlpha = 0.45,
    this.codeBadgeBorderRadius = 4.0,
    this.codeBadgePaddingHorizontal = 6.0,
    this.codeBadgePaddingVertical = 2.0,
    this.codeCopyFontScale = 0.78,
    this.codeCopyFeedbackDuration = const Duration(milliseconds: 1500),
    this.frontmatterPadding = 12.0,
    this.frontmatterBackgroundAlpha = 0.65,
    this.frontmatterBadgePaddingHorizontal = 6.0,
    this.frontmatterBadgePaddingVertical = 2.0,
    this.frontmatterBadgeFillAlpha = 0.14,
    this.frontmatterBadgeBorderRadius = 4.0,
    this.frontmatterBadgeFontScale = 0.72,
    this.frontmatterBadgeLetterSpacing = 0.5,
    this.frontmatterHeaderGap = 8.0,
    this.frontmatterTitleFontScale = 0.8,
    this.frontmatterBodyTopSpacing = 8.0,
    this.frontmatterEntryVerticalPadding = 2.5,
    this.frontmatterRawFontScale = 0.82,
    this.frontmatterValueFontScale = 0.85,
    this.frontmatterChipSpacing = 6.0,
    this.frontmatterChipRunSpacing = 4.0,
    this.frontmatterChipPaddingHorizontal = 7.0,
    this.frontmatterChipPaddingVertical = 2.0,
    this.frontmatterChipFillAlpha = 0.45,
    this.frontmatterChipBorderRadius = 999.0,
    this.detailsSummaryPaddingHorizontal = 12.0,
    this.detailsSummaryPaddingVertical = 10.0,
    this.detailsChevronWidth = 18.0,
    this.detailsChevronGap = 4.0,
    this.detailsBodyPadding = 12.0,
    this.figurePadding = 12.0,
    this.figureCaptionTopSpacing = 8.0,
    this.figureCaptionFontScale = 0.88,
    this.mathBlockPaddingHorizontal = 14.0,
    this.mathBlockPaddingVertical = 12.0,
    this.mathBlockBackgroundAlpha = 0.7,
    this.inlineCodeFontScale = 0.9,
    this.kbdFontScale = 0.82,
    this.kbdLineHeight = 1.15,
    this.kbdPaddingHorizontal = 5.0,
    this.kbdPaddingVertical = 1.5,
    this.kbdBorderRadius = 4.0,
    this.kbdBorderWidth = 1.0,
    this.kbdBottomBorderWidth = 2.0,
    this.inlineMathPaddingHorizontal = 4.0,
    this.inlineMathPaddingVertical = 1.0,
    this.inlineMathBorderRadius = 4.0,
    this.inlineMathFontScale = 0.92,
    this.scriptFontScale = 0.74,
    this.superscriptOffsetFactor = 0.3,
    this.subscriptOffsetFactor = 0.2,
    this.footnoteRefFontScale = 0.72,
    this.footnoteRefOffsetFactor = 0.28,
    this.smallTagFontScale = 0.85,
    this.imagePlaceholderPaddingHorizontal = 12.0,
    this.imagePlaceholderPaddingVertical = 10.0,
    this.imagePlaceholderWrapSpacing = 10.0,
    this.imagePlaceholderWrapRunSpacing = 6.0,
    this.imagePlaceholderTitleFontScale = 0.88,
    this.imagePlaceholderSubtitleFontScale = 0.78,
    this.imagePlaceholderActionPaddingHorizontal = 10.0,
    this.imagePlaceholderActionPaddingVertical = 5.0,
    this.imagePlaceholderActionBorderRadius = 6.0,
    this.imagePlaceholderActionFillAlpha = 0.14,
    this.imagePlaceholderActionBorderAlpha = 0.4,
    this.imagePlaceholderActionFontScale = 0.8,
    this.mermaidCardPadding = 14.0,
    this.mermaidLoadingVerticalPadding = 20.0,
    this.mermaidLoadingFontScale = 0.85,
    this.mermaidStreamingHintFontScale = 0.82,
    this.mermaidErrorBannerVerticalPadding = 8.0,
    this.mermaidToolbarOffset = 8.0,
    this.mermaidToolbarPaddingHorizontal = 4.0,
    this.mermaidToolbarPaddingVertical = 3.0,
    this.mermaidToolbarButtonPaddingHorizontal = 8.0,
    this.mermaidToolbarButtonPaddingVertical = 2.0,
    this.mermaidToolbarBackgroundAlpha = 0.94,
    this.mermaidToolbarDividerHeight = 12.0,
    this.mermaidControlSize = 28.0,
    this.mermaidZoomStep = 1.25,
    this.mermaidMaxZoom = 4.0,
    this.mermaidControlGap = 2.0,
    this.mermaidViewerInset = 24.0,
    this.mermaidViewerBarrierAlpha = 0.85,
    this.scrollbarThickness = 6.0,
    this.scrollbarRadius = 3.0,
    this.scrollbarMinThumbLength = 24.0,
    this.scrollbarMainAxisMargin = 4.0,
    this.scrollbarCrossAxisMargin = 4.0,
    this.scrollbarTopSpacing = 4.0,
    this.scrollbarThumbIdleAlpha = 0.35,
    this.scrollbarThumbHoverAlpha = 0.55,
    this.scrollbarThumbDragAlpha = 0.75,
    this.scrollbarTrackHoverAlpha = 0.20,
    this.scrollbarKeyboardStep = 48.0,
  });

  /// Corner radius shared by card containers (code blocks, frontmatter,
  /// disclosures, figures, display math, image placeholders, and Mermaid).
  final double cardBorderRadius;

  /// Border width shared by card containers and header dividers.
  ///
  /// A width of 0 draws no line.
  final double cardBorderWidth;

  /// Border width of the keyboard focus ring on interactive Markdown actions.
  ///
  /// A width of 0 draws no line.
  final double focusBorderWidth;

  /// Default corner radius of the keyboard focus ring on interactive actions.
  final double focusBorderRadius;

  /// Horizontal inner padding of fenced code block headers.
  final double codeHeaderPaddingHorizontal;

  /// Vertical inner padding of fenced code block headers.
  final double codeHeaderPaddingVertical;

  /// Uniform inner padding around fenced code block text.
  final double codeBodyPadding;

  /// Font-size scale relative to [MarkdownThemeData.codeFontSize] for language
  /// badges on code and Mermaid headers.
  final double codeBadgeFontScale;

  /// Fill alpha applied to [MarkdownThemeData.border] for language badge pills.
  final double codeBadgeFillAlpha;

  /// Corner radius of language badge pills.
  final double codeBadgeBorderRadius;

  /// Horizontal inner padding of language badges and copy action buttons.
  final double codeBadgePaddingHorizontal;

  /// Vertical inner padding of language badges and copy action buttons.
  final double codeBadgePaddingVertical;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for copy labels
  /// and auxiliary header labels.
  final double codeCopyFontScale;

  /// Duration that the `Copied` confirmation label remains visible after
  /// copying a code block or Mermaid source.
  final Duration codeCopyFeedbackDuration;

  /// Uniform inner padding of frontmatter cards.
  final double frontmatterPadding;

  /// Fill alpha applied to [MarkdownThemeData.codeBackground] for frontmatter
  /// card backgrounds.
  final double frontmatterBackgroundAlpha;

  /// Horizontal inner padding of the frontmatter format badge.
  final double frontmatterBadgePaddingHorizontal;

  /// Vertical inner padding of the frontmatter format badge.
  final double frontmatterBadgePaddingVertical;

  /// Fill alpha applied to [MarkdownThemeData.accent] for the frontmatter
  /// format badge.
  final double frontmatterBadgeFillAlpha;

  /// Corner radius of the frontmatter format badge.
  final double frontmatterBadgeBorderRadius;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for the
  /// frontmatter format badge.
  final double frontmatterBadgeFontScale;

  /// Letter spacing applied to the frontmatter format badge text.
  final double frontmatterBadgeLetterSpacing;

  /// Horizontal gap between the frontmatter format badge and header label.
  final double frontmatterHeaderGap;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for the
  /// frontmatter header label.
  final double frontmatterTitleFontScale;

  /// Vertical spacing between the frontmatter header row and body entries.
  final double frontmatterBodyTopSpacing;

  /// Vertical padding around each key/value row in a frontmatter card.
  final double frontmatterEntryVerticalPadding;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for raw
  /// frontmatter fallback text.
  final double frontmatterRawFontScale;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for frontmatter
  /// key and value labels.
  final double frontmatterValueFontScale;

  /// Horizontal spacing between frontmatter list-value chips.
  final double frontmatterChipSpacing;

  /// Vertical run spacing between wrapped frontmatter list-value chips.
  final double frontmatterChipRunSpacing;

  /// Horizontal inner padding of frontmatter list-value chips.
  final double frontmatterChipPaddingHorizontal;

  /// Vertical inner padding of frontmatter list-value chips.
  final double frontmatterChipPaddingVertical;

  /// Fill alpha applied to [MarkdownThemeData.border] for frontmatter chips.
  final double frontmatterChipFillAlpha;

  /// Corner radius of frontmatter list-value chips.
  final double frontmatterChipBorderRadius;

  /// Horizontal inner padding of `<details>` summary headers.
  final double detailsSummaryPaddingHorizontal;

  /// Vertical inner padding of `<details>` summary headers.
  final double detailsSummaryPaddingVertical;

  /// Fixed width reserved for the `<details>` disclosure chevron.
  final double detailsChevronWidth;

  /// Horizontal gap between the `<details>` chevron and summary label.
  final double detailsChevronGap;

  /// Uniform inner padding of an expanded `<details>` body container.
  final double detailsBodyPadding;

  /// Uniform inner padding of `<figure>` containers.
  final double figurePadding;

  /// Vertical spacing between `<figure>` content and `<figcaption>`.
  final double figureCaptionTopSpacing;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for
  /// `<figcaption>` text.
  final double figureCaptionFontScale;

  /// Horizontal inner padding of display math block cards.
  final double mathBlockPaddingHorizontal;

  /// Vertical inner padding of display math block cards.
  final double mathBlockPaddingVertical;

  /// Fill alpha applied to [MarkdownThemeData.codeBackground] for display math
  /// cards.
  final double mathBlockBackgroundAlpha;

  /// Font-size scale relative to the enclosing run size for inline code spans.
  final double inlineCodeFontScale;

  /// Font-size scale relative to the enclosing run size for `<kbd>` keycaps.
  final double kbdFontScale;

  /// Line-height multiplier for `<kbd>` keycap labels.
  final double kbdLineHeight;

  /// Horizontal inner padding of `<kbd>` keycaps.
  final double kbdPaddingHorizontal;

  /// Vertical inner padding of `<kbd>` keycaps.
  final double kbdPaddingVertical;

  /// Corner radius of `<kbd>` keycaps.
  final double kbdBorderRadius;

  /// Top, left, and right border width of `<kbd>` keycaps.
  ///
  /// A width of 0 draws no line.
  final double kbdBorderWidth;

  /// Bottom border width giving `<kbd>` keycaps depth.
  ///
  /// A width of 0 draws no line.
  final double kbdBottomBorderWidth;

  /// Horizontal inner padding of fallback inline math chips.
  final double inlineMathPaddingHorizontal;

  /// Vertical inner padding of fallback inline math chips.
  final double inlineMathPaddingVertical;

  /// Corner radius of fallback inline math chips.
  final double inlineMathBorderRadius;

  /// Font-size scale relative to the enclosing run size for fallback inline
  /// math chips.
  final double inlineMathFontScale;

  /// Font-size scale relative to the enclosing run size for `<sup>` and
  /// `<sub>` spans.
  final double scriptFontScale;

  /// Upward vertical translation factor (relative to enclosing font size) for
  /// superscript spans.
  final double superscriptOffsetFactor;

  /// Downward vertical translation factor (relative to enclosing font size) for
  /// subscript spans.
  final double subscriptOffsetFactor;

  /// Font-size scale relative to the enclosing run size for inline footnote
  /// reference badges.
  final double footnoteRefFontScale;

  /// Upward vertical translation factor (relative to enclosing font size) for
  /// inline footnote reference badges.
  final double footnoteRefOffsetFactor;

  /// Font-size scale relative to the enclosing run size for `<small>` spans.
  final double smallTagFontScale;

  /// Horizontal inner padding of image placeholder cards.
  final double imagePlaceholderPaddingHorizontal;

  /// Vertical inner padding of image placeholder cards.
  final double imagePlaceholderPaddingVertical;

  /// Horizontal spacing between image placeholder text and action button.
  final double imagePlaceholderWrapSpacing;

  /// Vertical run spacing when image placeholder contents wrap.
  final double imagePlaceholderWrapRunSpacing;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for image
  /// placeholder titles.
  final double imagePlaceholderTitleFontScale;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for image
  /// placeholder subtitles.
  final double imagePlaceholderSubtitleFontScale;

  /// Horizontal inner padding of the remote-image load action chip.
  final double imagePlaceholderActionPaddingHorizontal;

  /// Vertical inner padding of the remote-image load action chip.
  final double imagePlaceholderActionPaddingVertical;

  /// Corner radius of the remote-image load action chip.
  final double imagePlaceholderActionBorderRadius;

  /// Fill alpha applied to [MarkdownThemeData.accent] for the remote-image load
  /// action chip.
  final double imagePlaceholderActionFillAlpha;

  /// Border alpha applied to [MarkdownThemeData.accent] for the remote-image
  /// load action chip.
  final double imagePlaceholderActionBorderAlpha;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for the
  /// remote-image load action label.
  final double imagePlaceholderActionFontScale;

  /// Inner padding of rendered Mermaid diagram cards.
  final double mermaidCardPadding;

  /// Vertical inner padding of Mermaid loading placeholder cards.
  final double mermaidLoadingVerticalPadding;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for Mermaid
  /// loading placeholder text.
  final double mermaidLoadingFontScale;

  /// Font-size scale relative to [MarkdownThemeData.fontSize] for the empty
  /// streaming Mermaid placeholder hint.
  final double mermaidStreamingHintFontScale;

  /// Vertical inner padding of the Mermaid diagnostic error banner.
  final double mermaidErrorBannerVerticalPadding;

  /// Top and trailing inset of the Mermaid hover toolbar pill.
  final double mermaidToolbarOffset;

  /// Horizontal inner padding of the Mermaid hover toolbar pill.
  final double mermaidToolbarPaddingHorizontal;

  /// Vertical inner padding of the Mermaid hover toolbar pill.
  final double mermaidToolbarPaddingVertical;

  /// Horizontal inner padding of Mermaid hover toolbar action buttons.
  final double mermaidToolbarButtonPaddingHorizontal;

  /// Vertical inner padding of Mermaid hover toolbar action buttons.
  final double mermaidToolbarButtonPaddingVertical;

  /// Background alpha of the Mermaid hover toolbar pill.
  final double mermaidToolbarBackgroundAlpha;

  /// Vertical divider height between Mermaid hover toolbar actions.
  final double mermaidToolbarDividerHeight;

  /// The side of every diagram viewer control; the diagram card's minimum
  /// height with controls is one control row.
  final double mermaidControlSize;

  /// Factor of one zoom-in step in the diagram viewer; zoom out uses its
  /// inverse.
  final double mermaidZoomStep;

  /// Largest diagram viewer scale, in natural-size units.
  final double mermaidMaxZoom;

  /// Gap between adjacent controls in the diagram viewer toolbar and pad.
  final double mermaidControlGap;

  /// Inset of the expanded diagram viewer surface from the window safe area.
  final double mermaidViewerInset;

  /// Opacity of the expanded diagram viewer barrier over
  /// [MarkdownThemeData.effectivePageBackground].
  final double mermaidViewerBarrierAlpha;

  /// Cross-axis thickness of the horizontal overflow scrollbar thumb and track.
  final double scrollbarThickness;

  /// Corner radius of the horizontal overflow scrollbar thumb and track pill.
  final double scrollbarRadius;

  /// Minimum main-axis length of the horizontal overflow scrollbar thumb.
  final double scrollbarMinThumbLength;

  /// Leading and trailing inset along the horizontal overflow scrollbar track.
  final double scrollbarMainAxisMargin;

  /// Bottom margin below the horizontal overflow scrollbar thumb.
  final double scrollbarCrossAxisMargin;

  /// Spacing between overflowing block content and the top of the scrollbar.
  final double scrollbarTopSpacing;

  /// Resting opacity applied to the horizontal overflow scrollbar thumb.
  final double scrollbarThumbIdleAlpha;

  /// Active opacity applied to the scrollbar thumb on hover or active scroll.
  final double scrollbarThumbHoverAlpha;

  /// Opacity applied to the scrollbar thumb while dragging the thumb.
  final double scrollbarThumbDragAlpha;

  /// Opacity applied to the scrollbar track pill while hovering or dragging.
  final double scrollbarTrackHoverAlpha;

  /// Distance moved per unmodified arrow key or pan control in a block that
  /// scrolls or pans.
  final double scrollbarKeyboardStep;

  /// Returns a copy with selected metrics replaced.
  MarkdownChromeMetrics copyWith({
    double? cardBorderRadius,
    double? cardBorderWidth,
    double? focusBorderWidth,
    double? focusBorderRadius,
    double? codeHeaderPaddingHorizontal,
    double? codeHeaderPaddingVertical,
    double? codeBodyPadding,
    double? codeBadgeFontScale,
    double? codeBadgeFillAlpha,
    double? codeBadgeBorderRadius,
    double? codeBadgePaddingHorizontal,
    double? codeBadgePaddingVertical,
    double? codeCopyFontScale,
    Duration? codeCopyFeedbackDuration,
    double? frontmatterPadding,
    double? frontmatterBackgroundAlpha,
    double? frontmatterBadgePaddingHorizontal,
    double? frontmatterBadgePaddingVertical,
    double? frontmatterBadgeFillAlpha,
    double? frontmatterBadgeBorderRadius,
    double? frontmatterBadgeFontScale,
    double? frontmatterBadgeLetterSpacing,
    double? frontmatterHeaderGap,
    double? frontmatterTitleFontScale,
    double? frontmatterBodyTopSpacing,
    double? frontmatterEntryVerticalPadding,
    double? frontmatterRawFontScale,
    double? frontmatterValueFontScale,
    double? frontmatterChipSpacing,
    double? frontmatterChipRunSpacing,
    double? frontmatterChipPaddingHorizontal,
    double? frontmatterChipPaddingVertical,
    double? frontmatterChipFillAlpha,
    double? frontmatterChipBorderRadius,
    double? detailsSummaryPaddingHorizontal,
    double? detailsSummaryPaddingVertical,
    double? detailsChevronWidth,
    double? detailsChevronGap,
    double? detailsBodyPadding,
    double? figurePadding,
    double? figureCaptionTopSpacing,
    double? figureCaptionFontScale,
    double? mathBlockPaddingHorizontal,
    double? mathBlockPaddingVertical,
    double? mathBlockBackgroundAlpha,
    double? inlineCodeFontScale,
    double? kbdFontScale,
    double? kbdLineHeight,
    double? kbdPaddingHorizontal,
    double? kbdPaddingVertical,
    double? kbdBorderRadius,
    double? kbdBorderWidth,
    double? kbdBottomBorderWidth,
    double? inlineMathPaddingHorizontal,
    double? inlineMathPaddingVertical,
    double? inlineMathBorderRadius,
    double? inlineMathFontScale,
    double? scriptFontScale,
    double? superscriptOffsetFactor,
    double? subscriptOffsetFactor,
    double? footnoteRefFontScale,
    double? footnoteRefOffsetFactor,
    double? smallTagFontScale,
    double? imagePlaceholderPaddingHorizontal,
    double? imagePlaceholderPaddingVertical,
    double? imagePlaceholderWrapSpacing,
    double? imagePlaceholderWrapRunSpacing,
    double? imagePlaceholderTitleFontScale,
    double? imagePlaceholderSubtitleFontScale,
    double? imagePlaceholderActionPaddingHorizontal,
    double? imagePlaceholderActionPaddingVertical,
    double? imagePlaceholderActionBorderRadius,
    double? imagePlaceholderActionFillAlpha,
    double? imagePlaceholderActionBorderAlpha,
    double? imagePlaceholderActionFontScale,
    double? mermaidCardPadding,
    double? mermaidLoadingVerticalPadding,
    double? mermaidLoadingFontScale,
    double? mermaidStreamingHintFontScale,
    double? mermaidErrorBannerVerticalPadding,
    double? mermaidToolbarOffset,
    double? mermaidToolbarPaddingHorizontal,
    double? mermaidToolbarPaddingVertical,
    double? mermaidToolbarButtonPaddingHorizontal,
    double? mermaidToolbarButtonPaddingVertical,
    double? mermaidToolbarBackgroundAlpha,
    double? mermaidToolbarDividerHeight,
    double? mermaidControlSize,
    double? mermaidZoomStep,
    double? mermaidMaxZoom,
    double? mermaidControlGap,
    double? mermaidViewerInset,
    double? mermaidViewerBarrierAlpha,
    double? scrollbarThickness,
    double? scrollbarRadius,
    double? scrollbarMinThumbLength,
    double? scrollbarMainAxisMargin,
    double? scrollbarCrossAxisMargin,
    double? scrollbarTopSpacing,
    double? scrollbarThumbIdleAlpha,
    double? scrollbarThumbHoverAlpha,
    double? scrollbarThumbDragAlpha,
    double? scrollbarTrackHoverAlpha,
    double? scrollbarKeyboardStep,
  }) {
    return MarkdownChromeMetrics(
      cardBorderRadius: cardBorderRadius ?? this.cardBorderRadius,
      cardBorderWidth: cardBorderWidth ?? this.cardBorderWidth,
      focusBorderWidth: focusBorderWidth ?? this.focusBorderWidth,
      focusBorderRadius: focusBorderRadius ?? this.focusBorderRadius,
      codeHeaderPaddingHorizontal:
          codeHeaderPaddingHorizontal ?? this.codeHeaderPaddingHorizontal,
      codeHeaderPaddingVertical:
          codeHeaderPaddingVertical ?? this.codeHeaderPaddingVertical,
      codeBodyPadding: codeBodyPadding ?? this.codeBodyPadding,
      codeBadgeFontScale: codeBadgeFontScale ?? this.codeBadgeFontScale,
      codeBadgeFillAlpha: codeBadgeFillAlpha ?? this.codeBadgeFillAlpha,
      codeBadgeBorderRadius:
          codeBadgeBorderRadius ?? this.codeBadgeBorderRadius,
      codeBadgePaddingHorizontal:
          codeBadgePaddingHorizontal ?? this.codeBadgePaddingHorizontal,
      codeBadgePaddingVertical:
          codeBadgePaddingVertical ?? this.codeBadgePaddingVertical,
      codeCopyFontScale: codeCopyFontScale ?? this.codeCopyFontScale,
      codeCopyFeedbackDuration:
          codeCopyFeedbackDuration ?? this.codeCopyFeedbackDuration,
      frontmatterPadding: frontmatterPadding ?? this.frontmatterPadding,
      frontmatterBackgroundAlpha:
          frontmatterBackgroundAlpha ?? this.frontmatterBackgroundAlpha,
      frontmatterBadgePaddingHorizontal:
          frontmatterBadgePaddingHorizontal ??
          this.frontmatterBadgePaddingHorizontal,
      frontmatterBadgePaddingVertical:
          frontmatterBadgePaddingVertical ??
          this.frontmatterBadgePaddingVertical,
      frontmatterBadgeFillAlpha:
          frontmatterBadgeFillAlpha ?? this.frontmatterBadgeFillAlpha,
      frontmatterBadgeBorderRadius:
          frontmatterBadgeBorderRadius ?? this.frontmatterBadgeBorderRadius,
      frontmatterBadgeFontScale:
          frontmatterBadgeFontScale ?? this.frontmatterBadgeFontScale,
      frontmatterBadgeLetterSpacing:
          frontmatterBadgeLetterSpacing ?? this.frontmatterBadgeLetterSpacing,
      frontmatterHeaderGap: frontmatterHeaderGap ?? this.frontmatterHeaderGap,
      frontmatterTitleFontScale:
          frontmatterTitleFontScale ?? this.frontmatterTitleFontScale,
      frontmatterBodyTopSpacing:
          frontmatterBodyTopSpacing ?? this.frontmatterBodyTopSpacing,
      frontmatterEntryVerticalPadding:
          frontmatterEntryVerticalPadding ??
          this.frontmatterEntryVerticalPadding,
      frontmatterRawFontScale:
          frontmatterRawFontScale ?? this.frontmatterRawFontScale,
      frontmatterValueFontScale:
          frontmatterValueFontScale ?? this.frontmatterValueFontScale,
      frontmatterChipSpacing:
          frontmatterChipSpacing ?? this.frontmatterChipSpacing,
      frontmatterChipRunSpacing:
          frontmatterChipRunSpacing ?? this.frontmatterChipRunSpacing,
      frontmatterChipPaddingHorizontal:
          frontmatterChipPaddingHorizontal ??
          this.frontmatterChipPaddingHorizontal,
      frontmatterChipPaddingVertical:
          frontmatterChipPaddingVertical ?? this.frontmatterChipPaddingVertical,
      frontmatterChipFillAlpha:
          frontmatterChipFillAlpha ?? this.frontmatterChipFillAlpha,
      frontmatterChipBorderRadius:
          frontmatterChipBorderRadius ?? this.frontmatterChipBorderRadius,
      detailsSummaryPaddingHorizontal:
          detailsSummaryPaddingHorizontal ??
          this.detailsSummaryPaddingHorizontal,
      detailsSummaryPaddingVertical:
          detailsSummaryPaddingVertical ?? this.detailsSummaryPaddingVertical,
      detailsChevronWidth: detailsChevronWidth ?? this.detailsChevronWidth,
      detailsChevronGap: detailsChevronGap ?? this.detailsChevronGap,
      detailsBodyPadding: detailsBodyPadding ?? this.detailsBodyPadding,
      figurePadding: figurePadding ?? this.figurePadding,
      figureCaptionTopSpacing:
          figureCaptionTopSpacing ?? this.figureCaptionTopSpacing,
      figureCaptionFontScale:
          figureCaptionFontScale ?? this.figureCaptionFontScale,
      mathBlockPaddingHorizontal:
          mathBlockPaddingHorizontal ?? this.mathBlockPaddingHorizontal,
      mathBlockPaddingVertical:
          mathBlockPaddingVertical ?? this.mathBlockPaddingVertical,
      mathBlockBackgroundAlpha:
          mathBlockBackgroundAlpha ?? this.mathBlockBackgroundAlpha,
      inlineCodeFontScale: inlineCodeFontScale ?? this.inlineCodeFontScale,
      kbdFontScale: kbdFontScale ?? this.kbdFontScale,
      kbdLineHeight: kbdLineHeight ?? this.kbdLineHeight,
      kbdPaddingHorizontal: kbdPaddingHorizontal ?? this.kbdPaddingHorizontal,
      kbdPaddingVertical: kbdPaddingVertical ?? this.kbdPaddingVertical,
      kbdBorderRadius: kbdBorderRadius ?? this.kbdBorderRadius,
      kbdBorderWidth: kbdBorderWidth ?? this.kbdBorderWidth,
      kbdBottomBorderWidth: kbdBottomBorderWidth ?? this.kbdBottomBorderWidth,
      inlineMathPaddingHorizontal:
          inlineMathPaddingHorizontal ?? this.inlineMathPaddingHorizontal,
      inlineMathPaddingVertical:
          inlineMathPaddingVertical ?? this.inlineMathPaddingVertical,
      inlineMathBorderRadius:
          inlineMathBorderRadius ?? this.inlineMathBorderRadius,
      inlineMathFontScale: inlineMathFontScale ?? this.inlineMathFontScale,
      scriptFontScale: scriptFontScale ?? this.scriptFontScale,
      superscriptOffsetFactor:
          superscriptOffsetFactor ?? this.superscriptOffsetFactor,
      subscriptOffsetFactor:
          subscriptOffsetFactor ?? this.subscriptOffsetFactor,
      footnoteRefFontScale: footnoteRefFontScale ?? this.footnoteRefFontScale,
      footnoteRefOffsetFactor:
          footnoteRefOffsetFactor ?? this.footnoteRefOffsetFactor,
      smallTagFontScale: smallTagFontScale ?? this.smallTagFontScale,
      imagePlaceholderPaddingHorizontal:
          imagePlaceholderPaddingHorizontal ??
          this.imagePlaceholderPaddingHorizontal,
      imagePlaceholderPaddingVertical:
          imagePlaceholderPaddingVertical ??
          this.imagePlaceholderPaddingVertical,
      imagePlaceholderWrapSpacing:
          imagePlaceholderWrapSpacing ?? this.imagePlaceholderWrapSpacing,
      imagePlaceholderWrapRunSpacing:
          imagePlaceholderWrapRunSpacing ?? this.imagePlaceholderWrapRunSpacing,
      imagePlaceholderTitleFontScale:
          imagePlaceholderTitleFontScale ?? this.imagePlaceholderTitleFontScale,
      imagePlaceholderSubtitleFontScale:
          imagePlaceholderSubtitleFontScale ??
          this.imagePlaceholderSubtitleFontScale,
      imagePlaceholderActionPaddingHorizontal:
          imagePlaceholderActionPaddingHorizontal ??
          this.imagePlaceholderActionPaddingHorizontal,
      imagePlaceholderActionPaddingVertical:
          imagePlaceholderActionPaddingVertical ??
          this.imagePlaceholderActionPaddingVertical,
      imagePlaceholderActionBorderRadius:
          imagePlaceholderActionBorderRadius ??
          this.imagePlaceholderActionBorderRadius,
      imagePlaceholderActionFillAlpha:
          imagePlaceholderActionFillAlpha ??
          this.imagePlaceholderActionFillAlpha,
      imagePlaceholderActionBorderAlpha:
          imagePlaceholderActionBorderAlpha ??
          this.imagePlaceholderActionBorderAlpha,
      imagePlaceholderActionFontScale:
          imagePlaceholderActionFontScale ??
          this.imagePlaceholderActionFontScale,
      mermaidCardPadding: mermaidCardPadding ?? this.mermaidCardPadding,
      mermaidLoadingVerticalPadding:
          mermaidLoadingVerticalPadding ?? this.mermaidLoadingVerticalPadding,
      mermaidLoadingFontScale:
          mermaidLoadingFontScale ?? this.mermaidLoadingFontScale,
      mermaidStreamingHintFontScale:
          mermaidStreamingHintFontScale ?? this.mermaidStreamingHintFontScale,
      mermaidErrorBannerVerticalPadding:
          mermaidErrorBannerVerticalPadding ??
          this.mermaidErrorBannerVerticalPadding,
      mermaidToolbarOffset: mermaidToolbarOffset ?? this.mermaidToolbarOffset,
      mermaidToolbarPaddingHorizontal:
          mermaidToolbarPaddingHorizontal ??
          this.mermaidToolbarPaddingHorizontal,
      mermaidToolbarPaddingVertical:
          mermaidToolbarPaddingVertical ?? this.mermaidToolbarPaddingVertical,
      mermaidToolbarButtonPaddingHorizontal:
          mermaidToolbarButtonPaddingHorizontal ??
          this.mermaidToolbarButtonPaddingHorizontal,
      mermaidToolbarButtonPaddingVertical:
          mermaidToolbarButtonPaddingVertical ??
          this.mermaidToolbarButtonPaddingVertical,
      mermaidToolbarBackgroundAlpha:
          mermaidToolbarBackgroundAlpha ?? this.mermaidToolbarBackgroundAlpha,
      mermaidToolbarDividerHeight:
          mermaidToolbarDividerHeight ?? this.mermaidToolbarDividerHeight,
      mermaidControlSize: mermaidControlSize ?? this.mermaidControlSize,
      mermaidZoomStep: mermaidZoomStep ?? this.mermaidZoomStep,
      mermaidMaxZoom: mermaidMaxZoom ?? this.mermaidMaxZoom,
      mermaidControlGap: mermaidControlGap ?? this.mermaidControlGap,
      mermaidViewerInset: mermaidViewerInset ?? this.mermaidViewerInset,
      mermaidViewerBarrierAlpha:
          mermaidViewerBarrierAlpha ?? this.mermaidViewerBarrierAlpha,
      scrollbarThickness: scrollbarThickness ?? this.scrollbarThickness,
      scrollbarRadius: scrollbarRadius ?? this.scrollbarRadius,
      scrollbarMinThumbLength:
          scrollbarMinThumbLength ?? this.scrollbarMinThumbLength,
      scrollbarMainAxisMargin:
          scrollbarMainAxisMargin ?? this.scrollbarMainAxisMargin,
      scrollbarCrossAxisMargin:
          scrollbarCrossAxisMargin ?? this.scrollbarCrossAxisMargin,
      scrollbarTopSpacing: scrollbarTopSpacing ?? this.scrollbarTopSpacing,
      scrollbarThumbIdleAlpha:
          scrollbarThumbIdleAlpha ?? this.scrollbarThumbIdleAlpha,
      scrollbarThumbHoverAlpha:
          scrollbarThumbHoverAlpha ?? this.scrollbarThumbHoverAlpha,
      scrollbarThumbDragAlpha:
          scrollbarThumbDragAlpha ?? this.scrollbarThumbDragAlpha,
      scrollbarTrackHoverAlpha:
          scrollbarTrackHoverAlpha ?? this.scrollbarTrackHoverAlpha,
      scrollbarKeyboardStep:
          scrollbarKeyboardStep ?? this.scrollbarKeyboardStep,
    );
  }

  /// Linearly interpolates between two [MarkdownChromeMetrics] instances.
  static MarkdownChromeMetrics lerp(
    MarkdownChromeMetrics a,
    MarkdownChromeMetrics b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownChromeMetrics(
      cardBorderRadius: _lerpDouble(a.cardBorderRadius, b.cardBorderRadius, t),
      cardBorderWidth: _lerpDouble(a.cardBorderWidth, b.cardBorderWidth, t),
      focusBorderWidth: _lerpDouble(a.focusBorderWidth, b.focusBorderWidth, t),
      focusBorderRadius: _lerpDouble(
        a.focusBorderRadius,
        b.focusBorderRadius,
        t,
      ),
      codeHeaderPaddingHorizontal: _lerpDouble(
        a.codeHeaderPaddingHorizontal,
        b.codeHeaderPaddingHorizontal,
        t,
      ),
      codeHeaderPaddingVertical: _lerpDouble(
        a.codeHeaderPaddingVertical,
        b.codeHeaderPaddingVertical,
        t,
      ),
      codeBodyPadding: _lerpDouble(a.codeBodyPadding, b.codeBodyPadding, t),
      codeBadgeFontScale: _lerpDouble(
        a.codeBadgeFontScale,
        b.codeBadgeFontScale,
        t,
      ),
      codeBadgeFillAlpha: _lerpDouble(
        a.codeBadgeFillAlpha,
        b.codeBadgeFillAlpha,
        t,
      ),
      codeBadgeBorderRadius: _lerpDouble(
        a.codeBadgeBorderRadius,
        b.codeBadgeBorderRadius,
        t,
      ),
      codeBadgePaddingHorizontal: _lerpDouble(
        a.codeBadgePaddingHorizontal,
        b.codeBadgePaddingHorizontal,
        t,
      ),
      codeBadgePaddingVertical: _lerpDouble(
        a.codeBadgePaddingVertical,
        b.codeBadgePaddingVertical,
        t,
      ),
      codeCopyFontScale: _lerpDouble(
        a.codeCopyFontScale,
        b.codeCopyFontScale,
        t,
      ),
      codeCopyFeedbackDuration: _lerpDuration(
        a.codeCopyFeedbackDuration,
        b.codeCopyFeedbackDuration,
        t,
      ),
      frontmatterPadding: _lerpDouble(
        a.frontmatterPadding,
        b.frontmatterPadding,
        t,
      ),
      frontmatterBackgroundAlpha: _lerpDouble(
        a.frontmatterBackgroundAlpha,
        b.frontmatterBackgroundAlpha,
        t,
      ),
      frontmatterBadgePaddingHorizontal: _lerpDouble(
        a.frontmatterBadgePaddingHorizontal,
        b.frontmatterBadgePaddingHorizontal,
        t,
      ),
      frontmatterBadgePaddingVertical: _lerpDouble(
        a.frontmatterBadgePaddingVertical,
        b.frontmatterBadgePaddingVertical,
        t,
      ),
      frontmatterBadgeFillAlpha: _lerpDouble(
        a.frontmatterBadgeFillAlpha,
        b.frontmatterBadgeFillAlpha,
        t,
      ),
      frontmatterBadgeBorderRadius: _lerpDouble(
        a.frontmatterBadgeBorderRadius,
        b.frontmatterBadgeBorderRadius,
        t,
      ),
      frontmatterBadgeFontScale: _lerpDouble(
        a.frontmatterBadgeFontScale,
        b.frontmatterBadgeFontScale,
        t,
      ),
      frontmatterBadgeLetterSpacing: _lerpDouble(
        a.frontmatterBadgeLetterSpacing,
        b.frontmatterBadgeLetterSpacing,
        t,
      ),
      frontmatterHeaderGap: _lerpDouble(
        a.frontmatterHeaderGap,
        b.frontmatterHeaderGap,
        t,
      ),
      frontmatterTitleFontScale: _lerpDouble(
        a.frontmatterTitleFontScale,
        b.frontmatterTitleFontScale,
        t,
      ),
      frontmatterBodyTopSpacing: _lerpDouble(
        a.frontmatterBodyTopSpacing,
        b.frontmatterBodyTopSpacing,
        t,
      ),
      frontmatterEntryVerticalPadding: _lerpDouble(
        a.frontmatterEntryVerticalPadding,
        b.frontmatterEntryVerticalPadding,
        t,
      ),
      frontmatterRawFontScale: _lerpDouble(
        a.frontmatterRawFontScale,
        b.frontmatterRawFontScale,
        t,
      ),
      frontmatterValueFontScale: _lerpDouble(
        a.frontmatterValueFontScale,
        b.frontmatterValueFontScale,
        t,
      ),
      frontmatterChipSpacing: _lerpDouble(
        a.frontmatterChipSpacing,
        b.frontmatterChipSpacing,
        t,
      ),
      frontmatterChipRunSpacing: _lerpDouble(
        a.frontmatterChipRunSpacing,
        b.frontmatterChipRunSpacing,
        t,
      ),
      frontmatterChipPaddingHorizontal: _lerpDouble(
        a.frontmatterChipPaddingHorizontal,
        b.frontmatterChipPaddingHorizontal,
        t,
      ),
      frontmatterChipPaddingVertical: _lerpDouble(
        a.frontmatterChipPaddingVertical,
        b.frontmatterChipPaddingVertical,
        t,
      ),
      frontmatterChipFillAlpha: _lerpDouble(
        a.frontmatterChipFillAlpha,
        b.frontmatterChipFillAlpha,
        t,
      ),
      frontmatterChipBorderRadius: _lerpDouble(
        a.frontmatterChipBorderRadius,
        b.frontmatterChipBorderRadius,
        t,
      ),
      detailsSummaryPaddingHorizontal: _lerpDouble(
        a.detailsSummaryPaddingHorizontal,
        b.detailsSummaryPaddingHorizontal,
        t,
      ),
      detailsSummaryPaddingVertical: _lerpDouble(
        a.detailsSummaryPaddingVertical,
        b.detailsSummaryPaddingVertical,
        t,
      ),
      detailsChevronWidth: _lerpDouble(
        a.detailsChevronWidth,
        b.detailsChevronWidth,
        t,
      ),
      detailsChevronGap: _lerpDouble(
        a.detailsChevronGap,
        b.detailsChevronGap,
        t,
      ),
      detailsBodyPadding: _lerpDouble(
        a.detailsBodyPadding,
        b.detailsBodyPadding,
        t,
      ),
      figurePadding: _lerpDouble(a.figurePadding, b.figurePadding, t),
      figureCaptionTopSpacing: _lerpDouble(
        a.figureCaptionTopSpacing,
        b.figureCaptionTopSpacing,
        t,
      ),
      figureCaptionFontScale: _lerpDouble(
        a.figureCaptionFontScale,
        b.figureCaptionFontScale,
        t,
      ),
      mathBlockPaddingHorizontal: _lerpDouble(
        a.mathBlockPaddingHorizontal,
        b.mathBlockPaddingHorizontal,
        t,
      ),
      mathBlockPaddingVertical: _lerpDouble(
        a.mathBlockPaddingVertical,
        b.mathBlockPaddingVertical,
        t,
      ),
      mathBlockBackgroundAlpha: _lerpDouble(
        a.mathBlockBackgroundAlpha,
        b.mathBlockBackgroundAlpha,
        t,
      ),
      inlineCodeFontScale: _lerpDouble(
        a.inlineCodeFontScale,
        b.inlineCodeFontScale,
        t,
      ),
      kbdFontScale: _lerpDouble(a.kbdFontScale, b.kbdFontScale, t),
      kbdLineHeight: _lerpDouble(a.kbdLineHeight, b.kbdLineHeight, t),
      kbdPaddingHorizontal: _lerpDouble(
        a.kbdPaddingHorizontal,
        b.kbdPaddingHorizontal,
        t,
      ),
      kbdPaddingVertical: _lerpDouble(
        a.kbdPaddingVertical,
        b.kbdPaddingVertical,
        t,
      ),
      kbdBorderRadius: _lerpDouble(a.kbdBorderRadius, b.kbdBorderRadius, t),
      kbdBorderWidth: _lerpDouble(a.kbdBorderWidth, b.kbdBorderWidth, t),
      kbdBottomBorderWidth: _lerpDouble(
        a.kbdBottomBorderWidth,
        b.kbdBottomBorderWidth,
        t,
      ),
      inlineMathPaddingHorizontal: _lerpDouble(
        a.inlineMathPaddingHorizontal,
        b.inlineMathPaddingHorizontal,
        t,
      ),
      inlineMathPaddingVertical: _lerpDouble(
        a.inlineMathPaddingVertical,
        b.inlineMathPaddingVertical,
        t,
      ),
      inlineMathBorderRadius: _lerpDouble(
        a.inlineMathBorderRadius,
        b.inlineMathBorderRadius,
        t,
      ),
      inlineMathFontScale: _lerpDouble(
        a.inlineMathFontScale,
        b.inlineMathFontScale,
        t,
      ),
      scriptFontScale: _lerpDouble(a.scriptFontScale, b.scriptFontScale, t),
      superscriptOffsetFactor: _lerpDouble(
        a.superscriptOffsetFactor,
        b.superscriptOffsetFactor,
        t,
      ),
      subscriptOffsetFactor: _lerpDouble(
        a.subscriptOffsetFactor,
        b.subscriptOffsetFactor,
        t,
      ),
      footnoteRefFontScale: _lerpDouble(
        a.footnoteRefFontScale,
        b.footnoteRefFontScale,
        t,
      ),
      footnoteRefOffsetFactor: _lerpDouble(
        a.footnoteRefOffsetFactor,
        b.footnoteRefOffsetFactor,
        t,
      ),
      smallTagFontScale: _lerpDouble(
        a.smallTagFontScale,
        b.smallTagFontScale,
        t,
      ),
      imagePlaceholderPaddingHorizontal: _lerpDouble(
        a.imagePlaceholderPaddingHorizontal,
        b.imagePlaceholderPaddingHorizontal,
        t,
      ),
      imagePlaceholderPaddingVertical: _lerpDouble(
        a.imagePlaceholderPaddingVertical,
        b.imagePlaceholderPaddingVertical,
        t,
      ),
      imagePlaceholderWrapSpacing: _lerpDouble(
        a.imagePlaceholderWrapSpacing,
        b.imagePlaceholderWrapSpacing,
        t,
      ),
      imagePlaceholderWrapRunSpacing: _lerpDouble(
        a.imagePlaceholderWrapRunSpacing,
        b.imagePlaceholderWrapRunSpacing,
        t,
      ),
      imagePlaceholderTitleFontScale: _lerpDouble(
        a.imagePlaceholderTitleFontScale,
        b.imagePlaceholderTitleFontScale,
        t,
      ),
      imagePlaceholderSubtitleFontScale: _lerpDouble(
        a.imagePlaceholderSubtitleFontScale,
        b.imagePlaceholderSubtitleFontScale,
        t,
      ),
      imagePlaceholderActionPaddingHorizontal: _lerpDouble(
        a.imagePlaceholderActionPaddingHorizontal,
        b.imagePlaceholderActionPaddingHorizontal,
        t,
      ),
      imagePlaceholderActionPaddingVertical: _lerpDouble(
        a.imagePlaceholderActionPaddingVertical,
        b.imagePlaceholderActionPaddingVertical,
        t,
      ),
      imagePlaceholderActionBorderRadius: _lerpDouble(
        a.imagePlaceholderActionBorderRadius,
        b.imagePlaceholderActionBorderRadius,
        t,
      ),
      imagePlaceholderActionFillAlpha: _lerpDouble(
        a.imagePlaceholderActionFillAlpha,
        b.imagePlaceholderActionFillAlpha,
        t,
      ),
      imagePlaceholderActionBorderAlpha: _lerpDouble(
        a.imagePlaceholderActionBorderAlpha,
        b.imagePlaceholderActionBorderAlpha,
        t,
      ),
      imagePlaceholderActionFontScale: _lerpDouble(
        a.imagePlaceholderActionFontScale,
        b.imagePlaceholderActionFontScale,
        t,
      ),
      mermaidCardPadding: _lerpDouble(
        a.mermaidCardPadding,
        b.mermaidCardPadding,
        t,
      ),
      mermaidLoadingVerticalPadding: _lerpDouble(
        a.mermaidLoadingVerticalPadding,
        b.mermaidLoadingVerticalPadding,
        t,
      ),
      mermaidLoadingFontScale: _lerpDouble(
        a.mermaidLoadingFontScale,
        b.mermaidLoadingFontScale,
        t,
      ),
      mermaidStreamingHintFontScale: _lerpDouble(
        a.mermaidStreamingHintFontScale,
        b.mermaidStreamingHintFontScale,
        t,
      ),
      mermaidErrorBannerVerticalPadding: _lerpDouble(
        a.mermaidErrorBannerVerticalPadding,
        b.mermaidErrorBannerVerticalPadding,
        t,
      ),
      mermaidToolbarOffset: _lerpDouble(
        a.mermaidToolbarOffset,
        b.mermaidToolbarOffset,
        t,
      ),
      mermaidToolbarPaddingHorizontal: _lerpDouble(
        a.mermaidToolbarPaddingHorizontal,
        b.mermaidToolbarPaddingHorizontal,
        t,
      ),
      mermaidToolbarPaddingVertical: _lerpDouble(
        a.mermaidToolbarPaddingVertical,
        b.mermaidToolbarPaddingVertical,
        t,
      ),
      mermaidToolbarButtonPaddingHorizontal: _lerpDouble(
        a.mermaidToolbarButtonPaddingHorizontal,
        b.mermaidToolbarButtonPaddingHorizontal,
        t,
      ),
      mermaidToolbarButtonPaddingVertical: _lerpDouble(
        a.mermaidToolbarButtonPaddingVertical,
        b.mermaidToolbarButtonPaddingVertical,
        t,
      ),
      mermaidToolbarBackgroundAlpha: _lerpDouble(
        a.mermaidToolbarBackgroundAlpha,
        b.mermaidToolbarBackgroundAlpha,
        t,
      ),
      mermaidToolbarDividerHeight: _lerpDouble(
        a.mermaidToolbarDividerHeight,
        b.mermaidToolbarDividerHeight,
        t,
      ),
      mermaidControlSize: _lerpDouble(
        a.mermaidControlSize,
        b.mermaidControlSize,
        t,
      ),
      mermaidZoomStep: _lerpDouble(a.mermaidZoomStep, b.mermaidZoomStep, t),
      mermaidMaxZoom: _lerpDouble(a.mermaidMaxZoom, b.mermaidMaxZoom, t),
      mermaidControlGap: _lerpDouble(
        a.mermaidControlGap,
        b.mermaidControlGap,
        t,
      ),
      mermaidViewerInset: _lerpDouble(
        a.mermaidViewerInset,
        b.mermaidViewerInset,
        t,
      ),
      mermaidViewerBarrierAlpha: _lerpDouble(
        a.mermaidViewerBarrierAlpha,
        b.mermaidViewerBarrierAlpha,
        t,
      ),
      scrollbarThickness: _lerpDouble(
        a.scrollbarThickness,
        b.scrollbarThickness,
        t,
      ),
      scrollbarRadius: _lerpDouble(a.scrollbarRadius, b.scrollbarRadius, t),
      scrollbarMinThumbLength: _lerpDouble(
        a.scrollbarMinThumbLength,
        b.scrollbarMinThumbLength,
        t,
      ),
      scrollbarMainAxisMargin: _lerpDouble(
        a.scrollbarMainAxisMargin,
        b.scrollbarMainAxisMargin,
        t,
      ),
      scrollbarCrossAxisMargin: _lerpDouble(
        a.scrollbarCrossAxisMargin,
        b.scrollbarCrossAxisMargin,
        t,
      ),
      scrollbarTopSpacing: _lerpDouble(
        a.scrollbarTopSpacing,
        b.scrollbarTopSpacing,
        t,
      ),
      scrollbarThumbIdleAlpha: _lerpDouble(
        a.scrollbarThumbIdleAlpha,
        b.scrollbarThumbIdleAlpha,
        t,
      ),
      scrollbarThumbHoverAlpha: _lerpDouble(
        a.scrollbarThumbHoverAlpha,
        b.scrollbarThumbHoverAlpha,
        t,
      ),
      scrollbarThumbDragAlpha: _lerpDouble(
        a.scrollbarThumbDragAlpha,
        b.scrollbarThumbDragAlpha,
        t,
      ),
      scrollbarTrackHoverAlpha: _lerpDouble(
        a.scrollbarTrackHoverAlpha,
        b.scrollbarTrackHoverAlpha,
        t,
      ),
      scrollbarKeyboardStep: _lerpDouble(
        a.scrollbarKeyboardStep,
        b.scrollbarKeyboardStep,
        t,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownChromeMetrics &&
          cardBorderRadius == other.cardBorderRadius &&
          cardBorderWidth == other.cardBorderWidth &&
          focusBorderWidth == other.focusBorderWidth &&
          focusBorderRadius == other.focusBorderRadius &&
          codeHeaderPaddingHorizontal == other.codeHeaderPaddingHorizontal &&
          codeHeaderPaddingVertical == other.codeHeaderPaddingVertical &&
          codeBodyPadding == other.codeBodyPadding &&
          codeBadgeFontScale == other.codeBadgeFontScale &&
          codeBadgeFillAlpha == other.codeBadgeFillAlpha &&
          codeBadgeBorderRadius == other.codeBadgeBorderRadius &&
          codeBadgePaddingHorizontal == other.codeBadgePaddingHorizontal &&
          codeBadgePaddingVertical == other.codeBadgePaddingVertical &&
          codeCopyFontScale == other.codeCopyFontScale &&
          codeCopyFeedbackDuration == other.codeCopyFeedbackDuration &&
          frontmatterPadding == other.frontmatterPadding &&
          frontmatterBackgroundAlpha == other.frontmatterBackgroundAlpha &&
          frontmatterBadgePaddingHorizontal ==
              other.frontmatterBadgePaddingHorizontal &&
          frontmatterBadgePaddingVertical ==
              other.frontmatterBadgePaddingVertical &&
          frontmatterBadgeFillAlpha == other.frontmatterBadgeFillAlpha &&
          frontmatterBadgeBorderRadius == other.frontmatterBadgeBorderRadius &&
          frontmatterBadgeFontScale == other.frontmatterBadgeFontScale &&
          frontmatterBadgeLetterSpacing ==
              other.frontmatterBadgeLetterSpacing &&
          frontmatterHeaderGap == other.frontmatterHeaderGap &&
          frontmatterTitleFontScale == other.frontmatterTitleFontScale &&
          frontmatterBodyTopSpacing == other.frontmatterBodyTopSpacing &&
          frontmatterEntryVerticalPadding ==
              other.frontmatterEntryVerticalPadding &&
          frontmatterRawFontScale == other.frontmatterRawFontScale &&
          frontmatterValueFontScale == other.frontmatterValueFontScale &&
          frontmatterChipSpacing == other.frontmatterChipSpacing &&
          frontmatterChipRunSpacing == other.frontmatterChipRunSpacing &&
          frontmatterChipPaddingHorizontal ==
              other.frontmatterChipPaddingHorizontal &&
          frontmatterChipPaddingVertical ==
              other.frontmatterChipPaddingVertical &&
          frontmatterChipFillAlpha == other.frontmatterChipFillAlpha &&
          frontmatterChipBorderRadius == other.frontmatterChipBorderRadius &&
          detailsSummaryPaddingHorizontal ==
              other.detailsSummaryPaddingHorizontal &&
          detailsSummaryPaddingVertical ==
              other.detailsSummaryPaddingVertical &&
          detailsChevronWidth == other.detailsChevronWidth &&
          detailsChevronGap == other.detailsChevronGap &&
          detailsBodyPadding == other.detailsBodyPadding &&
          figurePadding == other.figurePadding &&
          figureCaptionTopSpacing == other.figureCaptionTopSpacing &&
          figureCaptionFontScale == other.figureCaptionFontScale &&
          mathBlockPaddingHorizontal == other.mathBlockPaddingHorizontal &&
          mathBlockPaddingVertical == other.mathBlockPaddingVertical &&
          mathBlockBackgroundAlpha == other.mathBlockBackgroundAlpha &&
          inlineCodeFontScale == other.inlineCodeFontScale &&
          kbdFontScale == other.kbdFontScale &&
          kbdLineHeight == other.kbdLineHeight &&
          kbdPaddingHorizontal == other.kbdPaddingHorizontal &&
          kbdPaddingVertical == other.kbdPaddingVertical &&
          kbdBorderRadius == other.kbdBorderRadius &&
          kbdBorderWidth == other.kbdBorderWidth &&
          kbdBottomBorderWidth == other.kbdBottomBorderWidth &&
          inlineMathPaddingHorizontal == other.inlineMathPaddingHorizontal &&
          inlineMathPaddingVertical == other.inlineMathPaddingVertical &&
          inlineMathBorderRadius == other.inlineMathBorderRadius &&
          inlineMathFontScale == other.inlineMathFontScale &&
          scriptFontScale == other.scriptFontScale &&
          superscriptOffsetFactor == other.superscriptOffsetFactor &&
          subscriptOffsetFactor == other.subscriptOffsetFactor &&
          footnoteRefFontScale == other.footnoteRefFontScale &&
          footnoteRefOffsetFactor == other.footnoteRefOffsetFactor &&
          smallTagFontScale == other.smallTagFontScale &&
          imagePlaceholderPaddingHorizontal ==
              other.imagePlaceholderPaddingHorizontal &&
          imagePlaceholderPaddingVertical ==
              other.imagePlaceholderPaddingVertical &&
          imagePlaceholderWrapSpacing == other.imagePlaceholderWrapSpacing &&
          imagePlaceholderWrapRunSpacing ==
              other.imagePlaceholderWrapRunSpacing &&
          imagePlaceholderTitleFontScale ==
              other.imagePlaceholderTitleFontScale &&
          imagePlaceholderSubtitleFontScale ==
              other.imagePlaceholderSubtitleFontScale &&
          imagePlaceholderActionPaddingHorizontal ==
              other.imagePlaceholderActionPaddingHorizontal &&
          imagePlaceholderActionPaddingVertical ==
              other.imagePlaceholderActionPaddingVertical &&
          imagePlaceholderActionBorderRadius ==
              other.imagePlaceholderActionBorderRadius &&
          imagePlaceholderActionFillAlpha ==
              other.imagePlaceholderActionFillAlpha &&
          imagePlaceholderActionBorderAlpha ==
              other.imagePlaceholderActionBorderAlpha &&
          imagePlaceholderActionFontScale ==
              other.imagePlaceholderActionFontScale &&
          mermaidCardPadding == other.mermaidCardPadding &&
          mermaidLoadingVerticalPadding ==
              other.mermaidLoadingVerticalPadding &&
          mermaidLoadingFontScale == other.mermaidLoadingFontScale &&
          mermaidStreamingHintFontScale ==
              other.mermaidStreamingHintFontScale &&
          mermaidErrorBannerVerticalPadding ==
              other.mermaidErrorBannerVerticalPadding &&
          mermaidToolbarOffset == other.mermaidToolbarOffset &&
          mermaidToolbarPaddingHorizontal ==
              other.mermaidToolbarPaddingHorizontal &&
          mermaidToolbarPaddingVertical ==
              other.mermaidToolbarPaddingVertical &&
          mermaidToolbarButtonPaddingHorizontal ==
              other.mermaidToolbarButtonPaddingHorizontal &&
          mermaidToolbarButtonPaddingVertical ==
              other.mermaidToolbarButtonPaddingVertical &&
          mermaidToolbarBackgroundAlpha ==
              other.mermaidToolbarBackgroundAlpha &&
          mermaidToolbarDividerHeight == other.mermaidToolbarDividerHeight &&
          mermaidControlSize == other.mermaidControlSize &&
          mermaidZoomStep == other.mermaidZoomStep &&
          mermaidMaxZoom == other.mermaidMaxZoom &&
          mermaidControlGap == other.mermaidControlGap &&
          mermaidViewerInset == other.mermaidViewerInset &&
          mermaidViewerBarrierAlpha == other.mermaidViewerBarrierAlpha &&
          scrollbarThickness == other.scrollbarThickness &&
          scrollbarRadius == other.scrollbarRadius &&
          scrollbarMinThumbLength == other.scrollbarMinThumbLength &&
          scrollbarMainAxisMargin == other.scrollbarMainAxisMargin &&
          scrollbarCrossAxisMargin == other.scrollbarCrossAxisMargin &&
          scrollbarTopSpacing == other.scrollbarTopSpacing &&
          scrollbarThumbIdleAlpha == other.scrollbarThumbIdleAlpha &&
          scrollbarThumbHoverAlpha == other.scrollbarThumbHoverAlpha &&
          scrollbarThumbDragAlpha == other.scrollbarThumbDragAlpha &&
          scrollbarTrackHoverAlpha == other.scrollbarTrackHoverAlpha &&
          scrollbarKeyboardStep == other.scrollbarKeyboardStep;

  @override
  int get hashCode => Object.hash(
    Object.hash(
      cardBorderRadius,
      cardBorderWidth,
      focusBorderWidth,
      focusBorderRadius,
      codeHeaderPaddingHorizontal,
      codeHeaderPaddingVertical,
      codeBodyPadding,
      codeBadgeFontScale,
      codeBadgeFillAlpha,
      codeBadgeBorderRadius,
      codeBadgePaddingHorizontal,
      codeBadgePaddingVertical,
      codeCopyFontScale,
      codeCopyFeedbackDuration,
      frontmatterPadding,
      frontmatterBackgroundAlpha,
      frontmatterBadgePaddingHorizontal,
      frontmatterBadgePaddingVertical,
      frontmatterBadgeFillAlpha,
      frontmatterBadgeBorderRadius,
    ),
    Object.hash(
      frontmatterBadgeFontScale,
      frontmatterBadgeLetterSpacing,
      frontmatterHeaderGap,
      frontmatterTitleFontScale,
      frontmatterBodyTopSpacing,
      frontmatterEntryVerticalPadding,
      frontmatterRawFontScale,
      frontmatterValueFontScale,
      frontmatterChipSpacing,
      frontmatterChipRunSpacing,
      frontmatterChipPaddingHorizontal,
      frontmatterChipPaddingVertical,
      frontmatterChipFillAlpha,
      frontmatterChipBorderRadius,
      detailsSummaryPaddingHorizontal,
      detailsSummaryPaddingVertical,
      detailsChevronWidth,
      detailsChevronGap,
      detailsBodyPadding,
      figurePadding,
    ),
    Object.hash(
      figureCaptionTopSpacing,
      figureCaptionFontScale,
      mathBlockPaddingHorizontal,
      mathBlockPaddingVertical,
      mathBlockBackgroundAlpha,
      inlineCodeFontScale,
      kbdFontScale,
      kbdLineHeight,
      kbdPaddingHorizontal,
      kbdPaddingVertical,
      kbdBorderRadius,
      kbdBorderWidth,
      kbdBottomBorderWidth,
      inlineMathPaddingHorizontal,
      inlineMathPaddingVertical,
      inlineMathBorderRadius,
      inlineMathFontScale,
      scriptFontScale,
      superscriptOffsetFactor,
      subscriptOffsetFactor,
    ),
    Object.hash(
      footnoteRefFontScale,
      footnoteRefOffsetFactor,
      smallTagFontScale,
      imagePlaceholderPaddingHorizontal,
      imagePlaceholderPaddingVertical,
      imagePlaceholderWrapSpacing,
      imagePlaceholderWrapRunSpacing,
      imagePlaceholderTitleFontScale,
      imagePlaceholderSubtitleFontScale,
      imagePlaceholderActionPaddingHorizontal,
      imagePlaceholderActionPaddingVertical,
      imagePlaceholderActionBorderRadius,
      imagePlaceholderActionFillAlpha,
      imagePlaceholderActionBorderAlpha,
      imagePlaceholderActionFontScale,
      mermaidCardPadding,
      mermaidLoadingVerticalPadding,
      mermaidLoadingFontScale,
      mermaidStreamingHintFontScale,
      mermaidErrorBannerVerticalPadding,
    ),
    Object.hash(
      mermaidToolbarOffset,
      mermaidToolbarPaddingHorizontal,
      mermaidToolbarPaddingVertical,
      mermaidToolbarButtonPaddingHorizontal,
      mermaidToolbarButtonPaddingVertical,
      mermaidToolbarBackgroundAlpha,
      mermaidToolbarDividerHeight,
      mermaidControlSize,
      scrollbarThickness,
      scrollbarRadius,
      scrollbarMinThumbLength,
      scrollbarMainAxisMargin,
      scrollbarCrossAxisMargin,
      scrollbarTopSpacing,
      scrollbarThumbIdleAlpha,
      scrollbarThumbHoverAlpha,
      scrollbarThumbDragAlpha,
      scrollbarTrackHoverAlpha,
      scrollbarKeyboardStep,
    ),
    Object.hash(
      mermaidZoomStep,
      mermaidMaxZoom,
      mermaidControlGap,
      mermaidViewerInset,
      mermaidViewerBarrierAlpha,
    ),
  );
}

// The non-colour defaults of the five public MarkdownThemeData
// constructors. Each is written once here and read by every constructor, so
// a theme built any way starts from the same sizes, scales and weight.
const double _defaultFontSize = 16.0;
const double _defaultLineHeight = 1.55;
const double _defaultCodeFontSize = 14.0;
const double _defaultCodeLineHeight = 1.45;
const double _defaultBlockSpacing = 12.0;
const double _defaultH1Scale = 2.0;
const double _defaultH2Scale = 1.6;
const double _defaultH3Scale = 1.35;
const double _defaultH4Scale = 1.15;
const double _defaultH5Scale = 1.0;
const double _defaultH6Scale = 0.9;
const double _defaultHeadingLineHeight = 1.25;
const FontWeight _defaultHeadingFontWeight = FontWeight.w700;
const bool _defaultInheritInlineCodeForeground = false;

/// Immutable theme values governing Markdown colors, surfaces, alert palettes,
/// typography scales, spacing, geometry metrics, and font families in Flutter
/// widgets.
@immutable
final class MarkdownThemeData {
  /// Creates a custom [MarkdownThemeData].
  const MarkdownThemeData({
    this.brightness = Brightness.light,
    required this.foreground,
    required this.muted,
    required this.accent,
    this.linkColor,
    required this.codeBackground,
    this.codeForeground,
    required this.border,
    this.blockquoteBorder,
    this.blockquoteBackground,
    this.tableBorder,
    this.tableHeaderBackground,
    this.tableStripeBackground,
    this.highlightFill = const Color(0x66FDE047),
    this.alertPalette = const MarkdownAlertPalette.light(),
    this.fontSize = _defaultFontSize,
    this.lineHeight = _defaultLineHeight,
    this.codeFontSize = _defaultCodeFontSize,
    this.codeLineHeight = _defaultCodeLineHeight,
    this.blockSpacing = _defaultBlockSpacing,
    this.h1Scale = _defaultH1Scale,
    this.h2Scale = _defaultH2Scale,
    this.h3Scale = _defaultH3Scale,
    this.h4Scale = _defaultH4Scale,
    this.h5Scale = _defaultH5Scale,
    this.h6Scale = _defaultH6Scale,
    this.headingLineHeight = _defaultHeadingLineHeight,
    this.fontFamily,
    this.codeFontFamily,
    this.headingFontWeight = _defaultHeadingFontWeight,
    this.highlightStyle,
    this.findMatchColor = const Color(0x66FACC15),
    this.currentFindMatchColor = const Color(0xB3F97316),
    this.taskCheckColor,
    this.pageBackground,
    this.inlineCodeForeground,
    this.inlineCodeBackground,
    this.imageBackground,
    this.inheritInlineCodeForeground = _defaultInheritInlineCodeForeground,
    this.blockquoteForeground,
    this.footnoteForeground,
    this.scrollbarThumbColor,
    this.scrollbarTrackColor,
    this.blockMetrics = const MarkdownBlockMetrics(),
    this.listMetrics = const MarkdownListMetrics(),
    this.tableMetrics = const MarkdownTableMetrics(),
    this.chromeMetrics = const MarkdownChromeMetrics(),
  }) : _markForeground = null;

  /// Built-in high-contrast light Markdown theme.
  ///
  /// Inline pills draw on a translucent neutral chip, [inlineCodeBackground]
  /// `Color(0x1F818B98)`, which stays visible over the page, table header
  /// cells and diagram cards.
  const MarkdownThemeData.light({
    this.fontSize = _defaultFontSize,
    this.lineHeight = _defaultLineHeight,
    this.codeFontSize = _defaultCodeFontSize,
    this.codeLineHeight = _defaultCodeLineHeight,
    this.blockSpacing = _defaultBlockSpacing,
    this.h1Scale = _defaultH1Scale,
    this.h2Scale = _defaultH2Scale,
    this.h3Scale = _defaultH3Scale,
    this.h4Scale = _defaultH4Scale,
    this.h5Scale = _defaultH5Scale,
    this.h6Scale = _defaultH6Scale,
    this.headingLineHeight = _defaultHeadingLineHeight,
    this.fontFamily,
    this.codeFontFamily,
    this.headingFontWeight = _defaultHeadingFontWeight,
    this.highlightStyle,
    this.findMatchColor = const Color(0x66FACC15),
    this.currentFindMatchColor = const Color(0xB3F97316),
    this.taskCheckColor,
    this.pageBackground,
    this.inlineCodeForeground,
    this.inlineCodeBackground = const Color(0x1F818B98),
    this.imageBackground,
    this.inheritInlineCodeForeground = _defaultInheritInlineCodeForeground,
    this.blockquoteForeground,
    this.footnoteForeground,
    this.scrollbarThumbColor,
    this.scrollbarTrackColor,
    this.blockMetrics = const MarkdownBlockMetrics(),
    this.listMetrics = const MarkdownListMetrics(),
    this.tableMetrics = const MarkdownTableMetrics(),
    this.chromeMetrics = const MarkdownChromeMetrics(),
  }) : brightness = Brightness.light,
       foreground = const Color(0xFF0F172A),
       muted = const Color(0xFF475569),
       accent = const Color(0xFF0284C7),
       linkColor = const Color(0xFF0284C7),
       codeBackground = const Color(0xFFF1F5F9),
       codeForeground = const Color(0xFF0F172A),
       border = const Color(0xFFE2E8F0),
       blockquoteBorder = const Color(0xFFCBD5E1),
       blockquoteBackground = const Color(0xFFF8FAFC),
       tableBorder = const Color(0xFFCBD5E1),
       tableHeaderBackground = const Color(0xFFF1F5F9),
       tableStripeBackground = const Color(0xFFF8FAFC),
       highlightFill = const Color(0x66FDE047),
       alertPalette = const MarkdownAlertPalette.light(),
       _markForeground = null;

  /// Built-in high-contrast dark Markdown theme.
  ///
  /// Inline pills draw on a translucent neutral chip, [inlineCodeBackground]
  /// `Color(0x33656C76)`, which stays visible over the page, table header
  /// cells and diagram cards.
  const MarkdownThemeData.dark({
    this.fontSize = _defaultFontSize,
    this.lineHeight = _defaultLineHeight,
    this.codeFontSize = _defaultCodeFontSize,
    this.codeLineHeight = _defaultCodeLineHeight,
    this.blockSpacing = _defaultBlockSpacing,
    this.h1Scale = _defaultH1Scale,
    this.h2Scale = _defaultH2Scale,
    this.h3Scale = _defaultH3Scale,
    this.h4Scale = _defaultH4Scale,
    this.h5Scale = _defaultH5Scale,
    this.h6Scale = _defaultH6Scale,
    this.headingLineHeight = _defaultHeadingLineHeight,
    this.fontFamily,
    this.codeFontFamily,
    this.headingFontWeight = _defaultHeadingFontWeight,
    this.highlightStyle,
    this.findMatchColor = const Color(0x66EAB308),
    this.currentFindMatchColor = const Color(0xB3FB923C),
    this.taskCheckColor,
    this.pageBackground,
    this.inlineCodeForeground,
    this.inlineCodeBackground = const Color(0x33656C76),
    this.imageBackground,
    this.inheritInlineCodeForeground = _defaultInheritInlineCodeForeground,
    this.blockquoteForeground,
    this.footnoteForeground,
    this.scrollbarThumbColor,
    this.scrollbarTrackColor,
    this.blockMetrics = const MarkdownBlockMetrics(),
    this.listMetrics = const MarkdownListMetrics(),
    this.tableMetrics = const MarkdownTableMetrics(),
    this.chromeMetrics = const MarkdownChromeMetrics(),
  }) : brightness = Brightness.dark,
       foreground = const Color(0xFFE2E8F0),
       muted = const Color(0xFF94A3B8),
       accent = const Color(0xFF38BDF8),
       linkColor = const Color(0xFF38BDF8),
       codeBackground = const Color(0xFF1E293B),
       codeForeground = const Color(0xFFE2E8F0),
       border = const Color(0xFF334155),
       blockquoteBorder = const Color(0xFF475569),
       blockquoteBackground = const Color(0xFF0F172A),
       tableBorder = const Color(0xFF334155),
       tableHeaderBackground = const Color(0xFF1E293B),
       tableStripeBackground = const Color(0xFF162032),
       highlightFill = const Color(0x55CA8A04),
       alertPalette = const MarkdownAlertPalette.dark(),
       _markForeground = null;

  /// Derives a [MarkdownThemeData] from a Material [ColorScheme].
  ///
  /// [pageBackground] defaults to the scheme's [ColorScheme.surface].
  factory MarkdownThemeData.fromColorScheme(
    ColorScheme scheme, {
    double fontSize = _defaultFontSize,
    String? fontFamily,
    String? codeFontFamily,
    FontWeight headingFontWeight = _defaultHeadingFontWeight,
    TextStyle? highlightStyle,
    Color? findMatchColor,
    Color? currentFindMatchColor,
    Color? taskCheckColor,
    Color? pageBackground,
    Color? inlineCodeForeground,
    Color? inlineCodeBackground,
    Color? imageBackground,
    bool inheritInlineCodeForeground = _defaultInheritInlineCodeForeground,
    Color? blockquoteForeground,
    Color? footnoteForeground,
    Color? scrollbarThumbColor,
    Color? scrollbarTrackColor,
    MarkdownBlockMetrics blockMetrics = const MarkdownBlockMetrics(),
    MarkdownListMetrics listMetrics = const MarkdownListMetrics(),
    MarkdownTableMetrics tableMetrics = const MarkdownTableMetrics(),
    MarkdownChromeMetrics chromeMetrics = const MarkdownChromeMetrics(),
  }) {
    final bool isDark = scheme.brightness == Brightness.dark;
    final Color codeBg = scheme.surfaceContainerHighest.withValues(
      alpha: isDark ? 0.6 : 0.55,
    );
    return MarkdownThemeData(
      brightness: scheme.brightness,
      foreground: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      accent: scheme.primary,
      linkColor: scheme.primary,
      codeBackground: codeBg,
      codeForeground: scheme.onSurface,
      border: scheme.outlineVariant,
      blockquoteBorder: scheme.outline,
      blockquoteBackground: scheme.surfaceContainerLow,
      tableBorder: scheme.outlineVariant,
      tableHeaderBackground: scheme.surfaceContainerHighest.withValues(
        alpha: isDark ? 0.65 : 0.7,
      ),
      tableStripeBackground: scheme.surfaceContainerLow.withValues(alpha: 0.65),
      highlightFill: isDark ? const Color(0x55CA8A04) : const Color(0x66FDE047),
      alertPalette: isDark
          ? const MarkdownAlertPalette.dark()
          : const MarkdownAlertPalette.light(),
      fontSize: fontSize,
      codeFontSize: (fontSize * (_defaultCodeFontSize / _defaultFontSize))
          .clamp(11.0, 28.0),
      fontFamily: fontFamily,
      codeFontFamily: codeFontFamily,
      headingFontWeight: headingFontWeight,
      highlightStyle: highlightStyle,
      findMatchColor:
          findMatchColor ??
          (isDark ? const Color(0x66EAB308) : const Color(0x66FACC15)),
      currentFindMatchColor:
          currentFindMatchColor ??
          (isDark ? const Color(0xB3FB923C) : const Color(0xB3F97316)),
      taskCheckColor: taskCheckColor,
      pageBackground: pageBackground ?? scheme.surface,
      inlineCodeForeground: inlineCodeForeground,
      inlineCodeBackground: inlineCodeBackground,
      imageBackground: imageBackground,
      inheritInlineCodeForeground: inheritInlineCodeForeground,
      blockquoteForeground: blockquoteForeground,
      footnoteForeground: footnoteForeground,
      scrollbarThumbColor: scrollbarThumbColor,
      scrollbarTrackColor: scrollbarTrackColor,
      blockMetrics: blockMetrics,
      listMetrics: listMetrics,
      tableMetrics: tableMetrics,
      chromeMetrics: chromeMetrics,
    );
  }

  /// Derives a [MarkdownThemeData] from the ambient Material [Theme] in
  /// [context].
  ///
  /// [pageBackground] defaults to the theme's
  /// [ThemeData.scaffoldBackgroundColor], the colour a Material `Scaffold`
  /// paints behind its body.
  factory MarkdownThemeData.fromTheme(
    BuildContext context, {
    double? fontSize,
    String? codeFontFamily,
    FontWeight headingFontWeight = _defaultHeadingFontWeight,
    TextStyle? highlightStyle,
    Color? findMatchColor,
    Color? currentFindMatchColor,
    Color? taskCheckColor,
    Color? pageBackground,
    Color? inlineCodeForeground,
    Color? inlineCodeBackground,
    Color? imageBackground,
    bool inheritInlineCodeForeground = _defaultInheritInlineCodeForeground,
    Color? blockquoteForeground,
    Color? footnoteForeground,
    Color? scrollbarThumbColor,
    Color? scrollbarTrackColor,
    MarkdownBlockMetrics blockMetrics = const MarkdownBlockMetrics(),
    MarkdownListMetrics listMetrics = const MarkdownListMetrics(),
    MarkdownTableMetrics tableMetrics = const MarkdownTableMetrics(),
    MarkdownChromeMetrics chromeMetrics = const MarkdownChromeMetrics(),
  }) {
    final ThemeData themeData = Theme.of(context);
    final double resolvedSize =
        fontSize ??
        themeData.textTheme.bodyLarge?.fontSize ??
        themeData.textTheme.bodyMedium?.fontSize ??
        _defaultFontSize;
    return MarkdownThemeData.fromColorScheme(
      themeData.colorScheme,
      fontSize: resolvedSize,
      fontFamily: themeData.textTheme.bodyMedium?.fontFamily,
      codeFontFamily: codeFontFamily,
      headingFontWeight: headingFontWeight,
      highlightStyle: highlightStyle,
      findMatchColor: findMatchColor,
      currentFindMatchColor: currentFindMatchColor,
      taskCheckColor: taskCheckColor,
      pageBackground: pageBackground ?? themeData.scaffoldBackgroundColor,
      inlineCodeForeground: inlineCodeForeground,
      inlineCodeBackground: inlineCodeBackground,
      imageBackground: imageBackground,
      inheritInlineCodeForeground: inheritInlineCodeForeground,
      blockquoteForeground: blockquoteForeground,
      footnoteForeground: footnoteForeground,
      scrollbarThumbColor: scrollbarThumbColor,
      scrollbarTrackColor: scrollbarTrackColor,
      blockMetrics: blockMetrics,
      listMetrics: listMetrics,
      tableMetrics: tableMetrics,
      chromeMetrics: chromeMetrics,
    );
  }

  /// Copies [source] with the given fields replaced and the text colour of
  /// marked text set to `markForeground`.
  ///
  /// [copyWith] and [markdownContainerTheme] build every derived theme
  /// through it, so the field list is written once.
  MarkdownThemeData._copy(
    MarkdownThemeData source, {
    Brightness? brightness,
    Color? foreground,
    Color? muted,
    Color? accent,
    Color? linkColor,
    Color? codeBackground,
    Color? codeForeground,
    Color? border,
    Color? blockquoteBorder,
    Color? blockquoteBackground,
    Color? tableBorder,
    Color? tableHeaderBackground,
    Color? tableStripeBackground,
    Color? highlightFill,
    MarkdownAlertPalette? alertPalette,
    double? fontSize,
    double? lineHeight,
    double? codeFontSize,
    double? codeLineHeight,
    double? blockSpacing,
    double? h1Scale,
    double? h2Scale,
    double? h3Scale,
    double? h4Scale,
    double? h5Scale,
    double? h6Scale,
    double? headingLineHeight,
    String? fontFamily,
    String? codeFontFamily,
    FontWeight? headingFontWeight,
    TextStyle? highlightStyle,
    Color? findMatchColor,
    Color? currentFindMatchColor,
    Color? taskCheckColor,
    Color? pageBackground,
    Color? inlineCodeForeground,
    Color? inlineCodeBackground,
    Color? imageBackground,
    bool? inheritInlineCodeForeground,
    Color? blockquoteForeground,
    Color? footnoteForeground,
    Color? scrollbarThumbColor,
    Color? scrollbarTrackColor,
    MarkdownBlockMetrics? blockMetrics,
    MarkdownListMetrics? listMetrics,
    MarkdownTableMetrics? tableMetrics,
    MarkdownChromeMetrics? chromeMetrics,
    required this._markForeground,
  }) : brightness = brightness ?? source.brightness,
       foreground = foreground ?? source.foreground,
       muted = muted ?? source.muted,
       accent = accent ?? source.accent,
       linkColor = linkColor ?? source.linkColor,
       codeBackground = codeBackground ?? source.codeBackground,
       codeForeground = codeForeground ?? source.codeForeground,
       border = border ?? source.border,
       blockquoteBorder = blockquoteBorder ?? source.blockquoteBorder,
       blockquoteBackground =
           blockquoteBackground ?? source.blockquoteBackground,
       tableBorder = tableBorder ?? source.tableBorder,
       tableHeaderBackground =
           tableHeaderBackground ?? source.tableHeaderBackground,
       tableStripeBackground =
           tableStripeBackground ?? source.tableStripeBackground,
       highlightFill = highlightFill ?? source.highlightFill,
       alertPalette = alertPalette ?? source.alertPalette,
       fontSize = fontSize ?? source.fontSize,
       lineHeight = lineHeight ?? source.lineHeight,
       codeFontSize = codeFontSize ?? source.codeFontSize,
       codeLineHeight = codeLineHeight ?? source.codeLineHeight,
       blockSpacing = blockSpacing ?? source.blockSpacing,
       h1Scale = h1Scale ?? source.h1Scale,
       h2Scale = h2Scale ?? source.h2Scale,
       h3Scale = h3Scale ?? source.h3Scale,
       h4Scale = h4Scale ?? source.h4Scale,
       h5Scale = h5Scale ?? source.h5Scale,
       h6Scale = h6Scale ?? source.h6Scale,
       headingLineHeight = headingLineHeight ?? source.headingLineHeight,
       fontFamily = fontFamily ?? source.fontFamily,
       codeFontFamily = codeFontFamily ?? source.codeFontFamily,
       headingFontWeight = headingFontWeight ?? source.headingFontWeight,
       highlightStyle = highlightStyle ?? source.highlightStyle,
       findMatchColor = findMatchColor ?? source.findMatchColor,
       currentFindMatchColor =
           currentFindMatchColor ?? source.currentFindMatchColor,
       taskCheckColor = taskCheckColor ?? source.taskCheckColor,
       pageBackground = pageBackground ?? source.pageBackground,
       inlineCodeForeground =
           inlineCodeForeground ?? source.inlineCodeForeground,
       inlineCodeBackground =
           inlineCodeBackground ?? source.inlineCodeBackground,
       imageBackground = imageBackground ?? source.imageBackground,
       inheritInlineCodeForeground =
           inheritInlineCodeForeground ?? source.inheritInlineCodeForeground,
       blockquoteForeground =
           blockquoteForeground ?? source.blockquoteForeground,
       footnoteForeground = footnoteForeground ?? source.footnoteForeground,
       scrollbarThumbColor = scrollbarThumbColor ?? source.scrollbarThumbColor,
       scrollbarTrackColor = scrollbarTrackColor ?? source.scrollbarTrackColor,
       blockMetrics = blockMetrics ?? source.blockMetrics,
       listMetrics = listMetrics ?? source.listMetrics,
       tableMetrics = tableMetrics ?? source.tableMetrics,
       chromeMetrics = chromeMetrics ?? source.chromeMetrics;

  /// Default fallback theme used when no ancestor theme is configured.
  static const MarkdownThemeData fallback = MarkdownThemeData.light();

  /// Platform monospace fallback chain used for code spans, code blocks and
  /// their badges, in the view, in the streaming canvas and in the `code` rule
  /// that [toCss] writes.
  ///
  /// The chain follows GitHub's code stack (`ui-monospace, SFMono-Regular,
  /// SF Mono, Menlo, Consolas, Liberation Mono, monospace`). On macOS and
  /// Windows no listed face has Arabic glyphs, so Arabic in code falls back to
  /// the platform's proportional Arabic face and its letters join, as they do
  /// in a browser. On Linux `monospace` resolves through fontconfig. A host
  /// whose only installed face from the chain would be Courier New draws
  /// Latin code in `monospace`.
  static const List<String> defaultCodeFontFallback = <String>[
    'SF Mono',
    'Menlo',
    'Consolas',
    'Roboto Mono',
    'monospace',
  ];

  /// Brightness mode used for theme-aware widgets such as `<picture>` sources.
  final Brightness brightness;

  /// Primary text foreground color.
  final Color foreground;

  /// Secondary color for blockquotes, footnotes, metadata, and captions.
  final Color muted;

  /// Primary accent color for links and interactive accents.
  final Color accent;

  /// Optional explicit link color overriding [accent].
  final Color? linkColor;

  /// Surface background color for code spans and fenced code blocks.
  final Color codeBackground;

  /// Optional explicit foreground color for code spans and fenced code blocks.
  final Color? codeForeground;

  /// General border and horizontal rule color.
  final Color border;

  /// Optional leading bar color for blockquotes overriding [border].
  final Color? blockquoteBorder;

  /// Optional container background tint for blockquotes.
  final Color? blockquoteBackground;

  /// Optional table grid border color overriding [border].
  final Color? tableBorder;

  /// Optional background color for table header rows.
  final Color? tableHeaderBackground;

  /// Optional alternating zebra stripe background color for table body rows.
  final Color? tableStripeBackground;

  /// Background fill color applied to highlighted inline spans (`==text==`
  /// and `<mark>`).
  ///
  /// Marked text draws in the [foreground] of the theme the view was given,
  /// also inside block quotes and footnotes, unless [highlightStyle] sets a
  /// colour; see [resolveHighlightStyle] for links and decorations.
  final Color highlightFill;

  /// Palette styling all five GitHub-style alert callouts.
  final MarkdownAlertPalette alertPalette;

  /// Base logical font size for body paragraphs.
  final double fontSize;

  /// Line-height multiplier for body paragraphs and lists.
  final double lineHeight;

  /// Base logical font size for fenced code blocks.
  final double codeFontSize;

  /// Line-height multiplier for fenced code blocks.
  final double codeLineHeight;

  /// Vertical spacing between adjacent top-level Markdown blocks.
  final double blockSpacing;

  /// Font-size scale multiplier for H1 headings relative to [fontSize].
  final double h1Scale;

  /// Font-size scale multiplier for H2 headings relative to [fontSize].
  final double h2Scale;

  /// Font-size scale multiplier for H3 headings relative to [fontSize].
  final double h3Scale;

  /// Font-size scale multiplier for H4 headings relative to [fontSize].
  final double h4Scale;

  /// Font-size scale multiplier for H5 headings relative to [fontSize].
  final double h5Scale;

  /// Font-size scale multiplier for H6 headings relative to [fontSize].
  final double h6Scale;

  /// Line-height multiplier applied to headings.
  final double headingLineHeight;

  /// Optional primary body/heading font family.
  final String? fontFamily;

  /// Optional monospace font family for inline code spans and code blocks.
  final String? codeFontFamily;

  /// Font weight applied to H1 through H6 headings.
  final FontWeight headingFontWeight;

  /// Optional text style merged onto highlighted spans (`==text==` and
  /// `<mark>`).
  ///
  /// Its colour takes precedence over the marked text colour, the [foreground]
  /// of the theme the view was given. When it sets a decoration without a
  /// colour, the run's decorations share one colour: the colour of a
  /// decoration inherited from outside the mark, else the marked text's
  /// colour. A style with `inherit: false` replaces the marked style, keeping
  /// [highlightFill] unless it sets its own background.
  final TextStyle? highlightStyle;

  /// Background fill color painted behind inactive find-in-preview matches.
  ///
  /// Matched text and its underline, strikethrough or dotted line draw in
  /// black or white, chosen by `markdownTextOnFill` for this fill composited
  /// over the fill of the span the text sits in (an inline code chip, a mark)
  /// and the page ([effectivePageBackground]). A fill with alpha 0 paints
  /// nothing and leaves the text colour alone.
  final Color findMatchColor;

  /// Background fill color painted behind the active find-in-preview match.
  ///
  /// Matched text and its underline, strikethrough or dotted line draw in
  /// black or white, chosen by `markdownTextOnFill` for this fill composited
  /// over the fill of the span the text sits in (an inline code chip, a mark)
  /// and the page ([effectivePageBackground]). A fill with alpha 0 paints
  /// nothing and leaves the text colour alone.
  final Color currentFindMatchColor;

  /// Optional foreground color for checked GFM task-list checkmarks.
  ///
  /// When `null`, the checkmark draws in [effectivePageBackground], so it reads
  /// as a cut-out of the accent-filled box.
  final Color? taskCheckColor;

  /// Optional colour of the page the view is drawn on.
  ///
  /// It must be the opaque colour drawn under the view: the scaffold or window
  /// colour, or, when the view sits on a `Card`, the card's colour. Find
  /// painting composites its fills over it, the built-in Mermaid palette
  /// derives its card and node colours over it, a checked task's checkmark
  /// draws in it when [taskCheckColor] is `null`, the diagram viewer's barrier
  /// reads it, and hosts read it through [effectivePageBackground] to
  /// composite translucent surfaces before choosing a text colour with
  /// `markdownTextOnFill`.
  ///
  /// [MarkdownThemeData.fromColorScheme] defaults it to the scheme's
  /// [ColorScheme.surface] and [MarkdownThemeData.fromTheme] to the theme's
  /// [ThemeData.scaffoldBackgroundColor]. The unnamed constructor,
  /// [MarkdownThemeData.light] and [MarkdownThemeData.dark] default it to
  /// `null`, which resolves by [brightness].
  final Color? pageBackground;

  /// Optional foreground color dedicated to inline code spans (`CodeSpanNode`
  /// and `<code>`/`<samp>`).
  final Color? inlineCodeForeground;

  /// Optional fill of every inline pill: code spans, the inline math source
  /// pill, and code in diagram labels, overriding [codeBackground].
  ///
  /// [MarkdownThemeData.light] defaults it to `Color(0x1F818B98)` and
  /// [MarkdownThemeData.dark] to `Color(0x33656C76)`, a translucent chip
  /// composited over whatever surface the pill sits on. The unnamed
  /// constructor, [MarkdownThemeData.fromColorScheme] and
  /// [MarkdownThemeData.fromTheme] default it to `null`, so their pills draw
  /// on [codeBackground].
  final Color? inlineCodeBackground;

  /// Optional background fill painted behind an external-host or
  /// user-attachment image that carries whole-number pixel `width` and
  /// `height` attributes, overriding [codeBackground].
  ///
  /// Defaults to `null`, falling back to [codeBackground] via
  /// [effectiveImageBackground].
  final Color? imageBackground;

  /// Whether inline code spans inherit their enclosing run color when
  /// [inlineCodeForeground] is `null`.
  final bool inheritInlineCodeForeground;

  /// Optional text foreground color for blockquote prose, overriding [muted].
  final Color? blockquoteForeground;

  /// Optional text foreground color for footnote definition prose, overriding
  /// [foreground].
  final Color? footnoteForeground;

  /// Optional base color for horizontal overflow scrollbar thumbs, overriding
  /// [muted].
  final Color? scrollbarThumbColor;

  /// Optional base color for horizontal overflow scrollbar tracks, overriding
  /// [border].
  final Color? scrollbarTrackColor;

  /// Block-level spacing, border, rule, alert, definition-list, and footnote
  /// geometry.
  final MarkdownBlockMetrics blockMetrics;

  /// Ordered, unordered, and task-list marker and spacing geometry.
  final MarkdownListMetrics listMetrics;

  /// Table cell padding, minimum column width, border, and caption geometry.
  final MarkdownTableMetrics tableMetrics;

  /// Code card, frontmatter, disclosure, figure, math, inline chip, image
  /// placeholder, and Mermaid geometry.
  final MarkdownChromeMetrics chromeMetrics;

  // The text colour of marked text in a container sub-theme: the foreground
  // of the theme the view was given. Only markdownContainerTheme sets it, and
  // null means marked text draws in [foreground].
  final Color? _markForeground;

  /// Resolved link foreground color (`linkColor ?? accent`).
  Color get effectiveLinkColor => linkColor ?? accent;

  /// Resolved code foreground color (`codeForeground ?? foreground`).
  Color get effectiveCodeForeground => codeForeground ?? foreground;

  /// Resolved blockquote border color (`blockquoteBorder ?? border`).
  Color get effectiveBlockquoteBorder => blockquoteBorder ?? border;

  /// Resolved blockquote background color.
  Color get effectiveBlockquoteBackground =>
      blockquoteBackground ??
      codeBackground.withValues(alpha: blockMetrics.blockquoteFallbackAlpha);

  /// Resolved table grid border color (`tableBorder ?? border`).
  Color get effectiveTableBorder => tableBorder ?? border;

  /// Resolved table header background color.
  Color get effectiveTableHeaderBackground =>
      tableHeaderBackground ?? codeBackground;

  /// Resolved table alternating row background color.
  Color get effectiveTableStripeBackground =>
      tableStripeBackground ??
      codeBackground.withValues(alpha: tableMetrics.stripeFallbackAlpha);

  /// Resolved monospace font family (`codeFontFamily ?? 'monospace'`).
  String get effectiveCodeFontFamily => codeFontFamily ?? 'monospace';

  /// Resolved page colour ([pageBackground], else `Color(0xFF0F172A)` for a
  /// dark [brightness] and `Color(0xFFFFFFFF)` for a light one).
  Color get effectivePageBackground =>
      pageBackground ??
      (brightness == Brightness.dark
          ? const Color(0xFF0F172A)
          : const Color(0xFFFFFFFF));

  /// Resolved checkmark foreground color for checked GFM task boxes
  /// ([taskCheckColor], else [effectivePageBackground]).
  Color get effectiveTaskCheckColor =>
      taskCheckColor ?? effectivePageBackground;

  /// Resolved fill of every inline pill: code spans, the inline math source
  /// pill, and code in diagram labels ([inlineCodeBackground], else
  /// [codeBackground]).
  Color get effectiveInlineCodeBackground =>
      inlineCodeBackground ?? codeBackground;

  /// Resolved background fill painted behind an external-host or
  /// user-attachment image that carries whole-number pixel `width` and
  /// `height` attributes ([imageBackground], else [codeBackground]).
  Color get effectiveImageBackground => imageBackground ?? codeBackground;

  /// Resolved text foreground color for blockquote prose.
  Color get effectiveBlockquoteForeground => blockquoteForeground ?? muted;

  /// Resolved text foreground color for footnote definition prose.
  Color get effectiveFootnoteForeground => footnoteForeground ?? foreground;

  /// Resolves the horizontal overflow scrollbar thumb color for its current
  /// interaction state ([active] on hover/scroll, [dragging] while dragging).
  Color resolveScrollbarThumbColor({
    bool active = false,
    bool dragging = false,
  }) {
    final Color base = scrollbarThumbColor ?? muted;
    final double alpha = dragging
        ? chromeMetrics.scrollbarThumbDragAlpha
        : (active
              ? chromeMetrics.scrollbarThumbHoverAlpha
              : chromeMetrics.scrollbarThumbIdleAlpha);
    return base.withValues(alpha: alpha.clamp(0.0, 1.0));
  }

  /// Resolves the horizontal overflow scrollbar track fill color when
  /// [visible] is `true`, or transparent when `false`.
  Color resolveScrollbarTrackColor({bool visible = false}) {
    final Color base = scrollbarTrackColor ?? border;
    final double alpha = visible ? chromeMetrics.scrollbarTrackHoverAlpha : 0.0;
    return base.withValues(alpha: alpha.clamp(0.0, 1.0));
  }

  /// Resolves inline code foreground color given [enclosingColor].
  Color? resolveInlineCodeForeground(Color? enclosingColor) {
    final Color? explicit = inlineCodeForeground;
    if (explicit != null) {
      return explicit;
    }
    return inheritInlineCodeForeground
        ? enclosingColor
        : effectiveCodeForeground;
  }

  /// Applies [highlightFill] and optional [highlightStyle] to [base].
  ///
  /// Marked text draws in the document's default text colour, the
  /// [foreground] of the theme the view was given, also inside block quotes
  /// and footnotes, as GitHub draws `mark`; a link inside a mark keeps the
  /// link colour because the link's own style is applied inside the mark. A
  /// text decoration inherited from outside the mark (a strikethrough or link
  /// underline that encloses it) keeps the colour it has outside. A
  /// [highlightStyle] colour takes precedence. When [highlightStyle] sets a
  /// decoration without a colour, the run's decorations share one colour: the
  /// colour of a decoration inherited from outside the mark, else the marked
  /// text's colour.
  TextStyle resolveHighlightStyle(TextStyle base) {
    final bool inheritsLine =
        base.decoration != null && base.decoration != TextDecoration.none;
    final TextStyle marked = base.copyWith(
      color: _markForeground ?? foreground,
      decorationColor: inheritsLine
          ? (base.decorationColor ?? base.color)
          : null,
    );
    final TextStyle? extra = highlightStyle;
    if (extra == null) {
      return marked.copyWith(backgroundColor: highlightFill);
    }
    return marked
        .merge(extra)
        .copyWith(backgroundColor: extra.backgroundColor ?? highlightFill);
  }

  /// Computes the logical font size for a heading [level] (`1` through `6`).
  double headingFontSize(int level) {
    switch (level) {
      case 1:
        return fontSize * h1Scale;
      case 2:
        return fontSize * h2Scale;
      case 3:
        return fontSize * h3Scale;
      case 4:
        return fontSize * h4Scale;
      case 5:
        return fontSize * h5Scale;
      default:
        return fontSize * h6Scale;
    }
  }

  /// Builds the base [TextStyle] for body prose.
  TextStyle bodyTextStyle({Color? color}) {
    return TextStyle(
      color: color ?? foreground,
      fontSize: fontSize,
      height: lineHeight,
      fontFamily: fontFamily,
    );
  }

  /// Builds the [TextStyle] for a heading of [level] (`1` through `6`).
  TextStyle headingTextStyle(int level) {
    return TextStyle(
      color: level == 6 ? muted : foreground,
      fontSize: headingFontSize(level),
      height: headingLineHeight,
      fontWeight: headingFontWeight,
      fontFamily: fontFamily,
    );
  }

  /// Builds the monospace [TextStyle] for fenced code blocks.
  TextStyle codeTextStyle({double? fontSizeOverride}) {
    return TextStyle(
      color: effectiveCodeForeground,
      fontSize: fontSizeOverride ?? codeFontSize,
      height: codeLineHeight,
      fontFamily: effectiveCodeFontFamily,
      fontFamilyFallback: defaultCodeFontFallback,
    );
  }

  /// Exports a deterministic, self-contained CSS stylesheet matching this theme
  /// and an optional [dark] palette under `@media (prefers-color-scheme: dark)`.
  ///
  /// A blockquote whose first or last child is a blockquote takes no padding
  /// at that edge, as [MarkdownBlockMetrics.blockquotePaddingVertical]
  /// describes. A selector cannot follow an edge through lists, wrappers or
  /// comments, so the stylesheet collapses only a blockquote that is the
  /// direct first or last child.
  String toCss({MarkdownThemeData? dark}) {
    final StringBuffer css = StringBuffer();
    final MarkdownBlockMetrics bm = blockMetrics;
    final MarkdownListMetrics lm = listMetrics;
    final MarkdownTableMetrics tm = tableMetrics;
    final MarkdownChromeMetrics cm = chromeMetrics;

    css.writeln(':root {');
    css.writeln(
      '  color-scheme: ${dark != null ? 'light dark' : (brightness == Brightness.dark ? 'dark' : 'light')};',
    );
    _writeCssColorVars(css, this, indent: '  ');
    css.writeln('}');

    if (dark != null) {
      css.writeln('@media (prefers-color-scheme: dark) {');
      css.writeln('  :root {');
      _writeCssColorVars(css, dark, indent: '    ');
      css.writeln('  }');
      css.writeln('}');
    }

    final String bodyFont = _formatCssFontFamily(
      fontFamily,
      fallbacks: const <String>[
        'system-ui',
        '-apple-system',
        'BlinkMacSystemFont',
        'Segoe UI',
        'Roboto',
        'sans-serif',
      ],
    );
    final String codeFont = _formatCssFontFamily(
      codeFontFamily,
      fallbacks: defaultCodeFontFallback,
    );
    final String backLinkFont = _formatCssFontFamily(
      codeFontFamily,
      fallbacks: withSymbolFallback(defaultCodeFontFallback),
    );

    css.writeln('body, .markdown-body {');
    css.writeln('  color: var(--md-fg);');
    css.writeln('  font-family: $bodyFont;');
    css.writeln('  font-size: ${_cssPx(fontSize)};');
    css.writeln('  line-height: ${_cssNum(lineHeight)};');
    css.writeln('}');
    css.writeln('body::after, .markdown-body::after {');
    css.writeln('  display: table;');
    css.writeln('  clear: both;');
    css.writeln('  content: "";');
    css.writeln('}');

    css.writeln('h1, h2, h3, h4, h5, h6 {');
    css.writeln('  color: var(--md-fg);');
    css.writeln('  font-weight: ${headingFontWeight.value};');
    css.writeln('  line-height: ${_cssNum(headingLineHeight)};');
    css.writeln(
      '  margin: ${_cssPx(bm.minorHeadingTopPadding)} 0 ${_cssPx(blockSpacing)};',
    );
    css.writeln('}');
    css.writeln('h1, h2 {');
    css.writeln('  margin-top: ${_cssPx(bm.majorHeadingTopPadding)};');
    css.writeln('  padding-bottom: ${_cssPx(bm.headingDividerSpacing)};');
    css.writeln(
      '  border-bottom: ${_cssPx(bm.headingDividerThickness)} solid var(--md-border);',
    );
    css.writeln('}');
    css.writeln('h1 { font-size: ${_cssPx(headingFontSize(1))}; }');
    css.writeln('h2 { font-size: ${_cssPx(headingFontSize(2))}; }');
    css.writeln('h3 { font-size: ${_cssPx(headingFontSize(3))}; }');
    css.writeln('h4 { font-size: ${_cssPx(headingFontSize(4))}; }');
    css.writeln('h5 { font-size: ${_cssPx(headingFontSize(5))}; }');
    css.writeln(
      'h6 { font-size: ${_cssPx(headingFontSize(6))}; color: var(--md-muted); }',
    );

    css.writeln('p { margin: 0 0 ${_cssPx(blockSpacing)}; }');
    css.writeln('a { color: var(--md-link); }');

    // The view draws `<tt>` and `<samp>` as inline code, and an inline code
    // run carries no padding there, because a run background cannot be padded.
    css.writeln('code, tt, samp {');
    css.writeln('  font-family: $codeFont;');
    css.writeln('  font-size: ${_cssNum(cm.inlineCodeFontScale)}em;');
    css.writeln('  color: var(--md-inline-code-fg);');
    css.writeln('  background-color: var(--md-inline-code-bg);');
    css.writeln('  border-radius: ${_cssPx(cm.codeBadgeBorderRadius)};');
    css.writeln('}');

    css.writeln('pre {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln('  padding: ${_cssPx(cm.codeBodyPadding)};');
    css.writeln('  background-color: var(--md-code-bg);');
    css.writeln(
      '  border: ${_cssPx(cm.cardBorderWidth)} solid var(--md-border);',
    );
    css.writeln('  border-radius: ${_cssPx(cm.cardBorderRadius)};');
    css.writeln('  overflow-x: auto;');
    css.writeln('}');

    css.writeln('pre code {');
    css.writeln('  color: var(--md-code-fg);');
    css.writeln('  background-color: transparent;');
    css.writeln('  font-size: ${_cssPx(codeFontSize)};');
    css.writeln('  line-height: ${_cssNum(codeLineHeight)};');
    css.writeln('  padding: 0;');
    css.writeln('}');

    css.writeln('blockquote {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln('  padding: ${_cssPx(bm.blockquotePaddingVertical)} 0;');
    css.writeln(
      '  padding-inline-start: ${_cssPx(bm.blockquotePaddingStart)};',
    );
    css.writeln('  padding-inline-end: ${_cssPx(bm.blockquotePaddingEnd)};');
    css.writeln('  color: var(--md-quote-fg);');
    css.writeln('  background-color: var(--md-quote-bg);');
    css.writeln(
      '  border-inline-start: ${_cssPx(bm.blockquoteBorderWidth)} solid var(--md-quote-border);',
    );
    css.writeln('}');
    css.writeln('blockquote:has(> blockquote:first-child) { padding-top: 0; }');
    css.writeln(
      'blockquote:has(> blockquote:last-child) { padding-bottom: 0; }',
    );

    css.writeln('.markdown-alert {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln('  padding-top: ${_cssPx(bm.alertPaddingTop)};');
    css.writeln('  padding-bottom: ${_cssPx(bm.alertPaddingBottom)};');
    css.writeln('  padding-inline-start: ${_cssPx(bm.alertPaddingStart)};');
    css.writeln('  padding-inline-end: ${_cssPx(bm.alertPaddingEnd)};');
    css.writeln('  border-start-end-radius: ${_cssPx(bm.alertBorderRadius)};');
    css.writeln('  border-end-end-radius: ${_cssPx(bm.alertBorderRadius)};');
    css.writeln(
      '  border-inline-start: ${_cssPx(bm.alertBorderWidth)} solid var(--md-border);',
    );
    css.writeln('}');
    for (final String kind in const <String>[
      'note',
      'tip',
      'important',
      'warning',
      'caution',
    ]) {
      css.writeln('.markdown-alert-$kind {');
      css.writeln('  border-inline-start-color: var(--md-alert-$kind-border);');
      css.writeln('  background-color: var(--md-alert-$kind-bg);');
      css.writeln('}');
      css.writeln(
        '.markdown-alert-$kind .markdown-alert-title { color: var(--md-alert-$kind-fg); }',
      );
    }
    css.writeln('.markdown-alert-title {');
    css.writeln('  font-size: ${_cssPx(fontSize * bm.alertTitleFontScale)};');
    css.writeln('  font-weight: ${alertTitleFontWeight.value};');
    css.writeln('  margin: 0 0 ${_cssPx(bm.alertBodySpacing)};');
    css.writeln('}');

    css.writeln('ul {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln(
      '  padding-inline-start: ${_cssPx(lm.effectiveUnorderedMarkerWidth(fontSize) + lm.effectiveMarkerGap(fontSize))};',
    );
    css.writeln('}');
    css.writeln('ol {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln(
      '  padding-inline-start: ${_cssPx(lm.orderedMarkerMinWidth * lm.scaleFactorFor(fontSize) + lm.effectiveMarkerGap(fontSize))};',
    );
    css.writeln('}');
    css.writeln('li { margin: ${_cssPx(lm.tightItemSpacing)} 0; }');
    css.writeln('input[type="checkbox"] {');
    css.writeln('  width: ${_cssPx(lm.effectiveCheckboxSize(fontSize))};');
    css.writeln('  height: ${_cssPx(lm.effectiveCheckboxSize(fontSize))};');
    css.writeln('  accent-color: var(--md-accent);');
    css.writeln('}');

    css.writeln('table {');
    css.writeln('  display: block;');
    css.writeln('  width: max-content;');
    css.writeln('  max-width: 100%;');
    css.writeln('  overflow-x: auto;');
    css.writeln('  border-collapse: collapse;');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln(
      '  border: ${_cssPx(tm.borderWidth)} solid var(--md-table-border);',
    );
    css.writeln('}');
    css.writeln('thead th {');
    css.writeln('  background-color: var(--md-table-header-bg);');
    css.writeln('  font-weight: ${tableHeaderFontWeight.value};');
    css.writeln(
      '  padding: ${_cssPx(tm.cellPaddingVertical)} ${_cssPx(tm.cellPaddingHorizontal)};',
    );
    css.writeln(
      '  border: ${_cssPx(tm.borderWidth)} solid var(--md-table-border);',
    );
    css.writeln('  min-width: ${_cssPx(tm.minColumnWidth)};');
    css.writeln('  text-align: start;');
    css.writeln('}');
    css.writeln('tbody td {');
    css.writeln('  font-weight: ${bodyRunFontWeight.value};');
    css.writeln(
      '  padding: ${_cssPx(tm.cellPaddingVertical)} ${_cssPx(tm.cellPaddingHorizontal)};',
    );
    css.writeln(
      '  border: ${_cssPx(tm.borderWidth)} solid var(--md-table-border);',
    );
    css.writeln('  min-width: ${_cssPx(tm.minColumnWidth)};');
    css.writeln('  text-align: start;');
    css.writeln('}');
    css.writeln(
      'tbody tr:nth-child(even) { background-color: var(--md-table-stripe-bg); }',
    );
    css.writeln('th[align="left"], td[align="left"] { text-align: left; }');
    css.writeln(
      'th[align="center"], td[align="center"] { text-align: center; }',
    );
    css.writeln('th[align="right"], td[align="right"] { text-align: right; }');
    css.writeln('[align="left"] { text-align: left; }');
    css.writeln('[align="center"] { text-align: center; }');
    css.writeln('[align="right"] { text-align: right; }');

    css.writeln('hr {');
    css.writeln('  border: 0;');
    css.writeln(
      '  border-top: ${_cssPx(bm.thematicBreakThickness)} solid var(--md-border);',
    );
    css.writeln('  margin: ${_cssPx(bm.thematicBreakVerticalPadding)} 0;');
    css.writeln('}');

    css.writeln('details {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln(
      '  border: ${_cssPx(cm.cardBorderWidth)} solid var(--md-border);',
    );
    css.writeln('  border-radius: ${_cssPx(cm.cardBorderRadius)};');
    css.writeln('  padding: ${_cssPx(cm.detailsBodyPadding)};');
    css.writeln('}');
    css.writeln('summary {');
    css.writeln('  cursor: pointer;');
    css.writeln('  font-weight: ${bodyRunFontWeight.value};');
    css.writeln(
      '  padding: ${_cssPx(cm.detailsSummaryPaddingVertical)} ${_cssPx(cm.detailsSummaryPaddingHorizontal)};',
    );
    css.writeln('}');

    css.writeln('figure {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln('  padding: ${_cssPx(cm.figurePadding)};');
    css.writeln(
      '  border: ${_cssPx(cm.cardBorderWidth)} solid var(--md-border);',
    );
    css.writeln('  border-radius: ${_cssPx(cm.cardBorderRadius)};');
    css.writeln('  text-align: center;');
    css.writeln('}');
    css.writeln('figcaption {');
    css.writeln('  color: var(--md-muted);');
    css.writeln(
      '  font-size: ${_cssPx(fontSize * cm.figureCaptionFontScale)};',
    );
    css.writeln('  font-style: italic;');
    css.writeln('}');
    // The caption gap sits on each side the caption meets content.
    final String captionGap = _cssPx(cm.figureCaptionTopSpacing);
    css.writeln('figcaption:not(:first-child) { margin-top: $captionGap; }');
    css.writeln('figcaption:not(:last-child) { margin-bottom: $captionGap; }');

    css.writeln('dl { margin: 0 0 ${_cssPx(blockSpacing)}; }');
    css.writeln('dt { font-weight: ${definitionTermFontWeight.value}; }');
    css.writeln('dd {');
    css.writeln('  margin-top: ${_cssPx(bm.definitionTopSpacing)};');
    css.writeln('  margin-bottom: ${_cssPx(bm.definitionGroupSpacing)};');
    css.writeln('  margin-inline-start: ${_cssPx(bm.definitionIndent)};');
    css.writeln(
      '  padding-inline-start: ${_cssPx(bm.definitionContentPaddingStart)};',
    );
    css.writeln(
      '  border-inline-start: ${_cssPx(bm.definitionBarWidth)} solid var(--md-border);',
    );
    css.writeln('}');

    css.writeln('section.footnotes {');
    css.writeln('  margin-top: ${_cssPx(bm.footnoteRuleTopPadding)};');
    css.writeln('  padding-top: ${_cssPx(bm.footnoteRuleBottomPadding)};');
    css.writeln(
      '  border-top: ${_cssPx(bm.footnoteRuleThickness)} solid var(--md-border);',
    );
    css.writeln('  color: var(--md-footnote-fg);');
    css.writeln('  font-size: ${_cssPx(fontSize * bm.footnoteFontScale)};');
    css.writeln('}');
    css.writeln('.footnote-ref {');
    css.writeln('  color: var(--md-link);');
    css.writeln('  font-size: ${_cssNum(cm.footnoteRefFontScale)}em;');
    css.writeln('  font-weight: ${footnoteRefFontWeight.value};');
    css.writeln('}');
    css.writeln('[data-footnote-ref]::before { content: "["; }');
    css.writeln('[data-footnote-ref]::after { content: "]"; }');
    css.writeln('.footnote-backref {');
    css.writeln('  color: var(--md-link);');
    css.writeln('  font-family: $backLinkFont;');
    css.writeln('}');
    css.writeln('.footnote-backref sup {');
    css.writeln('  font-family: $bodyFont;');
    css.writeln('}');
    css.writeln('.footnotes ol ul {');
    css.writeln('  display: inline-block;');
    css.writeln('}');

    css.writeln('mark {');
    css.writeln('  background-color: var(--md-highlight-bg);');
    css.writeln('  color: var(--md-highlight-fg);');
    if (highlightStyle?.fontWeight != null) {
      css.writeln('  font-weight: ${highlightStyle!.fontWeight!.value};');
    }
    if (highlightStyle?.fontStyle == FontStyle.italic) {
      css.writeln('  font-style: italic;');
    }
    css.writeln('}');

    css.writeln('kbd {');
    css.writeln('  font-family: $codeFont;');
    css.writeln('  font-size: ${_cssNum(cm.kbdFontScale)}em;');
    css.writeln('  line-height: ${_cssNum(cm.kbdLineHeight)};');
    css.writeln(
      '  padding: ${_cssPx(cm.kbdPaddingVertical)} ${_cssPx(cm.kbdPaddingHorizontal)};',
    );
    css.writeln('  background-color: var(--md-code-bg);');
    css.writeln('  border-radius: ${_cssPx(cm.kbdBorderRadius)};');
    css.writeln(
      '  border: ${_cssPx(cm.kbdBorderWidth)} solid var(--md-border);',
    );
    css.writeln('  border-bottom-width: ${_cssPx(cm.kbdBottomBorderWidth)};');
    css.writeln('}');

    css.writeln('abbr[title] {');
    css.writeln('  text-decoration: underline dotted;');
    css.writeln('  cursor: help;');
    css.writeln('}');
    css.writeln('sub, sup {');
    css.writeln('  font-size: ${_cssNum(cm.scriptFontScale)}em;');
    css.writeln('  line-height: 0;');
    css.writeln('}');
    css.writeln(
      'img { max-width: 100%; height: auto; box-sizing: content-box; }',
    );
    css.writeln('img[align="right"] { padding-left: ${_cssPx(bm.floatGap)}; }');
    css.writeln('img[align="left"] { padding-right: ${_cssPx(bm.floatGap)}; }');

    css.writeln('.math-inline {');
    css.writeln('  font-family: $codeFont;');
    css.writeln('  background-color: var(--md-inline-code-bg);');
    css.writeln('  font-size: ${_cssNum(cm.inlineMathFontScale)}em;');
    css.writeln(
      '  padding: ${_cssPx(cm.inlineMathPaddingVertical)} ${_cssPx(cm.inlineMathPaddingHorizontal)};',
    );
    css.writeln('  border-radius: ${_cssPx(cm.inlineMathBorderRadius)};');
    css.writeln('}');
    css.writeln('.math-display {');
    css.writeln('  margin: 0 0 ${_cssPx(blockSpacing)};');
    css.writeln(
      '  padding: ${_cssPx(cm.mathBlockPaddingVertical)} ${_cssPx(cm.mathBlockPaddingHorizontal)};',
    );
    css.writeln('  border-radius: ${_cssPx(cm.cardBorderRadius)};');
    css.writeln(
      '  border: ${_cssPx(cm.cardBorderWidth)} solid var(--md-border);',
    );
    css.writeln('  text-align: center;');
    css.writeln('  overflow-x: auto;');
    css.writeln('}');

    css.writeln(
      '.markdown-find-match { background-color: var(--md-find-match-bg); }',
    );
    css.writeln(
      '.markdown-find-match-current { background-color: var(--md-find-current-match-bg); }',
    );

    return css.toString();
  }

  static void _writeCssColorVars(
    StringBuffer css,
    MarkdownThemeData theme, {
    required String indent,
  }) {
    final String inlineCodeFg =
        theme.inlineCodeForeground == null && theme.inheritInlineCodeForeground
        ? 'inherit'
        : _formatCssColor(
            theme.inlineCodeForeground ?? theme.effectiveCodeForeground,
          );
    final Color highlightBg =
        theme.highlightStyle?.backgroundColor ?? theme.highlightFill;
    final String highlightFg = theme.highlightStyle?.color == null
        ? 'var(--md-fg)'
        : _formatCssColor(theme.highlightStyle!.color!);

    css.writeln('$indent--md-fg: ${_formatCssColor(theme.foreground)};');
    css.writeln('$indent--md-muted: ${_formatCssColor(theme.muted)};');
    css.writeln('$indent--md-accent: ${_formatCssColor(theme.accent)};');
    css.writeln(
      '$indent--md-link: ${_formatCssColor(theme.effectiveLinkColor)};',
    );
    css.writeln(
      '$indent--md-code-bg: ${_formatCssColor(theme.codeBackground)};',
    );
    css.writeln(
      '$indent--md-code-fg: ${_formatCssColor(theme.effectiveCodeForeground)};',
    );
    css.writeln(
      '$indent--md-inline-code-bg: ${_formatCssColor(theme.effectiveInlineCodeBackground)};',
    );
    css.writeln('$indent--md-inline-code-fg: $inlineCodeFg;');
    css.writeln(
      '$indent--md-image-bg: ${_formatCssColor(theme.effectiveImageBackground)};',
    );
    css.writeln('$indent--md-border: ${_formatCssColor(theme.border)};');
    css.writeln(
      '$indent--md-quote-border: ${_formatCssColor(theme.effectiveBlockquoteBorder)};',
    );
    css.writeln(
      '$indent--md-quote-bg: ${_formatCssColor(theme.effectiveBlockquoteBackground)};',
    );
    css.writeln(
      '$indent--md-quote-fg: ${_formatCssColor(theme.effectiveBlockquoteForeground)};',
    );
    css.writeln(
      '$indent--md-table-border: ${_formatCssColor(theme.effectiveTableBorder)};',
    );
    css.writeln(
      '$indent--md-table-header-bg: ${_formatCssColor(theme.effectiveTableHeaderBackground)};',
    );
    css.writeln(
      '$indent--md-table-stripe-bg: ${_formatCssColor(theme.effectiveTableStripeBackground)};',
    );
    css.writeln('$indent--md-highlight-bg: ${_formatCssColor(highlightBg)};');
    css.writeln('$indent--md-highlight-fg: $highlightFg;');
    css.writeln(
      '$indent--md-find-match-bg: ${_formatCssColor(theme.findMatchColor)};',
    );
    css.writeln(
      '$indent--md-find-current-match-bg: ${_formatCssColor(theme.currentFindMatchColor)};',
    );
    css.writeln(
      '$indent--md-footnote-fg: ${_formatCssColor(theme.effectiveFootnoteForeground)};',
    );
    css.writeln(
      '$indent--md-task-check-fg: ${_formatCssColor(theme.effectiveTaskCheckColor)};',
    );

    final MarkdownAlertPalette alerts = theme.alertPalette;
    void writeAlert(String name, MarkdownAlertColors colors) {
      css.writeln(
        '$indent--md-alert-$name-border: ${_formatCssColor(colors.border)};',
      );
      css.writeln(
        '$indent--md-alert-$name-bg: ${_formatCssColor(colors.background)};',
      );
      css.writeln(
        '$indent--md-alert-$name-fg: ${_formatCssColor(colors.foreground)};',
      );
    }

    writeAlert('note', alerts.note);
    writeAlert('tip', alerts.tip);
    writeAlert('important', alerts.important);
    writeAlert('warning', alerts.warning);
    writeAlert('caution', alerts.caution);
  }

  static String _formatCssColor(Color color) {
    final int r = (color.r * 255.0).round().clamp(0, 255);
    final int g = (color.g * 255.0).round().clamp(0, 255);
    final int b = (color.b * 255.0).round().clamp(0, 255);
    final int aByte = (color.a * 255.0).round().clamp(0, 255);
    if (aByte == 255) {
      final String rh = r.toRadixString(16).padLeft(2, '0');
      final String gh = g.toRadixString(16).padLeft(2, '0');
      final String bh = b.toRadixString(16).padLeft(2, '0');
      return '#$rh$gh$bh';
    }
    final String alpha = _cssNum(aByte / 255.0, maxDecimals: 3);
    return 'rgba($r, $g, $b, $alpha)';
  }

  static String _formatCssFontFamily(
    String? primary, {
    required List<String> fallbacks,
  }) {
    final List<String> parts = <String>[];
    if (primary != null && primary.isNotEmpty) {
      final String escaped = _escapeCssString(primary);
      if (escaped.isNotEmpty) {
        parts.add('"$escaped"');
      }
    }
    for (final String fallback in fallbacks) {
      if (fallback.contains(' ')) {
        parts.add('"${_escapeCssString(fallback)}"');
      } else {
        parts.add(fallback);
      }
    }
    return parts.join(', ');
  }

  static String _escapeCssString(String value) {
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < value.length; i++) {
      final int cu = value.codeUnitAt(i);
      if (cu < 0x20 || cu == 0x7F) {
        continue;
      }
      if (cu == 0x5C) {
        out.write(r'\\');
      } else if (cu == 0x22) {
        out.write(r'\"');
      } else if (cu == 0x3C) {
        out.write(r'\3c ');
      } else if (cu == 0x3E) {
        out.write(r'\3e ');
      } else {
        out.writeCharCode(cu);
      }
    }
    return out.toString();
  }

  static String _cssNum(double value, {int maxDecimals = 4}) {
    if (!value.isFinite) {
      return '0';
    }
    final String fixed = value.toStringAsFixed(maxDecimals);
    int end = fixed.length;
    while (end > 0 && fixed.codeUnitAt(end - 1) == 0x30) {
      end--;
    }
    if (end > 0 && fixed.codeUnitAt(end - 1) == 0x2E) {
      end--;
    }
    return end == 0 ? '0' : fixed.substring(0, end);
  }

  static String _cssPx(double value) => '${_cssNum(value)}px';

  /// Returns a copy of this theme with selected fields replaced.
  ///
  /// A theme given a new [foreground] marks text (`==text==` and `<mark>`) in
  /// that foreground; any other copy marks text in the colour this theme
  /// marks it in.
  MarkdownThemeData copyWith({
    Brightness? brightness,
    Color? foreground,
    Color? muted,
    Color? accent,
    Color? linkColor,
    Color? codeBackground,
    Color? codeForeground,
    Color? border,
    Color? blockquoteBorder,
    Color? blockquoteBackground,
    Color? tableBorder,
    Color? tableHeaderBackground,
    Color? tableStripeBackground,
    Color? highlightFill,
    MarkdownAlertPalette? alertPalette,
    double? fontSize,
    double? lineHeight,
    double? codeFontSize,
    double? codeLineHeight,
    double? blockSpacing,
    double? h1Scale,
    double? h2Scale,
    double? h3Scale,
    double? h4Scale,
    double? h5Scale,
    double? h6Scale,
    double? headingLineHeight,
    String? fontFamily,
    String? codeFontFamily,
    FontWeight? headingFontWeight,
    TextStyle? highlightStyle,
    Color? findMatchColor,
    Color? currentFindMatchColor,
    Color? taskCheckColor,
    Color? pageBackground,
    Color? inlineCodeForeground,
    Color? inlineCodeBackground,
    Color? imageBackground,
    bool? inheritInlineCodeForeground,
    Color? blockquoteForeground,
    Color? footnoteForeground,
    Color? scrollbarThumbColor,
    Color? scrollbarTrackColor,
    MarkdownBlockMetrics? blockMetrics,
    MarkdownListMetrics? listMetrics,
    MarkdownTableMetrics? tableMetrics,
    MarkdownChromeMetrics? chromeMetrics,
  }) {
    return MarkdownThemeData._copy(
      this,
      brightness: brightness,
      foreground: foreground,
      muted: muted,
      accent: accent,
      linkColor: linkColor,
      codeBackground: codeBackground,
      codeForeground: codeForeground,
      border: border,
      blockquoteBorder: blockquoteBorder,
      blockquoteBackground: blockquoteBackground,
      tableBorder: tableBorder,
      tableHeaderBackground: tableHeaderBackground,
      tableStripeBackground: tableStripeBackground,
      highlightFill: highlightFill,
      alertPalette: alertPalette,
      fontSize: fontSize,
      lineHeight: lineHeight,
      codeFontSize: codeFontSize,
      codeLineHeight: codeLineHeight,
      blockSpacing: blockSpacing,
      h1Scale: h1Scale,
      h2Scale: h2Scale,
      h3Scale: h3Scale,
      h4Scale: h4Scale,
      h5Scale: h5Scale,
      h6Scale: h6Scale,
      headingLineHeight: headingLineHeight,
      fontFamily: fontFamily,
      codeFontFamily: codeFontFamily,
      headingFontWeight: headingFontWeight,
      highlightStyle: highlightStyle,
      findMatchColor: findMatchColor,
      currentFindMatchColor: currentFindMatchColor,
      taskCheckColor: taskCheckColor,
      pageBackground: pageBackground,
      inlineCodeForeground: inlineCodeForeground,
      inlineCodeBackground: inlineCodeBackground,
      imageBackground: imageBackground,
      inheritInlineCodeForeground: inheritInlineCodeForeground,
      blockquoteForeground: blockquoteForeground,
      footnoteForeground: footnoteForeground,
      scrollbarThumbColor: scrollbarThumbColor,
      scrollbarTrackColor: scrollbarTrackColor,
      blockMetrics: blockMetrics,
      listMetrics: listMetrics,
      tableMetrics: tableMetrics,
      chromeMetrics: chromeMetrics,
      markForeground: foreground == null ? _markForeground : null,
    );
  }

  /// Linearly interpolates between two [MarkdownThemeData] instances.
  ///
  /// When [a] and [b] are identical, or [t] is `0.0` or `1.0`, the end theme
  /// is returned as given. Between the ends the result is built from the
  /// public fields, so a theme the engine derives for a block quote or
  /// footnote loses the document text colour it marks text in, and marks
  /// text in the interpolated [foreground].
  static MarkdownThemeData lerp(
    MarkdownThemeData a,
    MarkdownThemeData b,
    double t,
  ) {
    if (identical(a, b) || t == 0.0) {
      return a;
    }
    if (t == 1.0) {
      return b;
    }
    return MarkdownThemeData(
      brightness: t < 0.5 ? a.brightness : b.brightness,
      foreground: Color.lerp(a.foreground, b.foreground, t) ?? b.foreground,
      muted: Color.lerp(a.muted, b.muted, t) ?? b.muted,
      accent: Color.lerp(a.accent, b.accent, t) ?? b.accent,
      linkColor: Color.lerp(a.effectiveLinkColor, b.effectiveLinkColor, t),
      codeBackground:
          Color.lerp(a.codeBackground, b.codeBackground, t) ?? b.codeBackground,
      codeForeground: Color.lerp(
        a.effectiveCodeForeground,
        b.effectiveCodeForeground,
        t,
      ),
      border: Color.lerp(a.border, b.border, t) ?? b.border,
      blockquoteBorder: Color.lerp(
        a.effectiveBlockquoteBorder,
        b.effectiveBlockquoteBorder,
        t,
      ),
      blockquoteBackground: Color.lerp(
        a.effectiveBlockquoteBackground,
        b.effectiveBlockquoteBackground,
        t,
      ),
      tableBorder: Color.lerp(
        a.effectiveTableBorder,
        b.effectiveTableBorder,
        t,
      ),
      tableHeaderBackground: Color.lerp(
        a.effectiveTableHeaderBackground,
        b.effectiveTableHeaderBackground,
        t,
      ),
      tableStripeBackground: Color.lerp(
        a.effectiveTableStripeBackground,
        b.effectiveTableStripeBackground,
        t,
      ),
      highlightFill:
          Color.lerp(a.highlightFill, b.highlightFill, t) ?? b.highlightFill,
      alertPalette: MarkdownAlertPalette.lerp(
        a.alertPalette,
        b.alertPalette,
        t,
      ),
      fontSize: _lerpDouble(a.fontSize, b.fontSize, t),
      lineHeight: _lerpDouble(a.lineHeight, b.lineHeight, t),
      codeFontSize: _lerpDouble(a.codeFontSize, b.codeFontSize, t),
      codeLineHeight: _lerpDouble(a.codeLineHeight, b.codeLineHeight, t),
      blockSpacing: _lerpDouble(a.blockSpacing, b.blockSpacing, t),
      h1Scale: _lerpDouble(a.h1Scale, b.h1Scale, t),
      h2Scale: _lerpDouble(a.h2Scale, b.h2Scale, t),
      h3Scale: _lerpDouble(a.h3Scale, b.h3Scale, t),
      h4Scale: _lerpDouble(a.h4Scale, b.h4Scale, t),
      h5Scale: _lerpDouble(a.h5Scale, b.h5Scale, t),
      h6Scale: _lerpDouble(a.h6Scale, b.h6Scale, t),
      headingLineHeight: _lerpDouble(
        a.headingLineHeight,
        b.headingLineHeight,
        t,
      ),
      fontFamily: t < 0.5 ? a.fontFamily : b.fontFamily,
      codeFontFamily: t < 0.5 ? a.codeFontFamily : b.codeFontFamily,
      headingFontWeight:
          FontWeight.lerp(a.headingFontWeight, b.headingFontWeight, t) ??
          b.headingFontWeight,
      highlightStyle: TextStyle.lerp(a.highlightStyle, b.highlightStyle, t),
      findMatchColor:
          Color.lerp(a.findMatchColor, b.findMatchColor, t) ?? b.findMatchColor,
      currentFindMatchColor:
          Color.lerp(a.currentFindMatchColor, b.currentFindMatchColor, t) ??
          b.currentFindMatchColor,
      taskCheckColor: _lerpNullableColor(
        a.taskCheckColor,
        b.taskCheckColor,
        a.effectiveTaskCheckColor,
        b.effectiveTaskCheckColor,
        t,
      ),
      pageBackground: Color.lerp(
        a.effectivePageBackground,
        b.effectivePageBackground,
        t,
      ),
      inlineCodeForeground: _lerpNullableColor(
        a.inlineCodeForeground,
        b.inlineCodeForeground,
        a.resolveInlineCodeForeground(a.foreground) ??
            a.effectiveCodeForeground,
        b.resolveInlineCodeForeground(b.foreground) ??
            b.effectiveCodeForeground,
        t,
      ),
      inlineCodeBackground: _lerpNullableColor(
        a.inlineCodeBackground,
        b.inlineCodeBackground,
        a.effectiveInlineCodeBackground,
        b.effectiveInlineCodeBackground,
        t,
      ),
      imageBackground: _lerpNullableColor(
        a.imageBackground,
        b.imageBackground,
        a.effectiveImageBackground,
        b.effectiveImageBackground,
        t,
      ),
      inheritInlineCodeForeground: t < 0.5
          ? a.inheritInlineCodeForeground
          : b.inheritInlineCodeForeground,
      blockquoteForeground: _lerpNullableColor(
        a.blockquoteForeground,
        b.blockquoteForeground,
        a.effectiveBlockquoteForeground,
        b.effectiveBlockquoteForeground,
        t,
      ),
      footnoteForeground: _lerpNullableColor(
        a.footnoteForeground,
        b.footnoteForeground,
        a.effectiveFootnoteForeground,
        b.effectiveFootnoteForeground,
        t,
      ),
      scrollbarThumbColor: _lerpNullableColor(
        a.scrollbarThumbColor,
        b.scrollbarThumbColor,
        a.muted,
        b.muted,
        t,
      ),
      scrollbarTrackColor: _lerpNullableColor(
        a.scrollbarTrackColor,
        b.scrollbarTrackColor,
        a.border,
        b.border,
        t,
      ),
      blockMetrics: MarkdownBlockMetrics.lerp(
        a.blockMetrics,
        b.blockMetrics,
        t,
      ),
      listMetrics: MarkdownListMetrics.lerp(a.listMetrics, b.listMetrics, t),
      tableMetrics: MarkdownTableMetrics.lerp(
        a.tableMetrics,
        b.tableMetrics,
        t,
      ),
      chromeMetrics: MarkdownChromeMetrics.lerp(
        a.chromeMetrics,
        b.chromeMetrics,
        t,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownThemeData &&
          brightness == other.brightness &&
          foreground == other.foreground &&
          muted == other.muted &&
          accent == other.accent &&
          linkColor == other.linkColor &&
          codeBackground == other.codeBackground &&
          codeForeground == other.codeForeground &&
          border == other.border &&
          blockquoteBorder == other.blockquoteBorder &&
          blockquoteBackground == other.blockquoteBackground &&
          tableBorder == other.tableBorder &&
          tableHeaderBackground == other.tableHeaderBackground &&
          tableStripeBackground == other.tableStripeBackground &&
          highlightFill == other.highlightFill &&
          alertPalette == other.alertPalette &&
          fontSize == other.fontSize &&
          lineHeight == other.lineHeight &&
          codeFontSize == other.codeFontSize &&
          codeLineHeight == other.codeLineHeight &&
          blockSpacing == other.blockSpacing &&
          h1Scale == other.h1Scale &&
          h2Scale == other.h2Scale &&
          h3Scale == other.h3Scale &&
          h4Scale == other.h4Scale &&
          h5Scale == other.h5Scale &&
          h6Scale == other.h6Scale &&
          headingLineHeight == other.headingLineHeight &&
          fontFamily == other.fontFamily &&
          codeFontFamily == other.codeFontFamily &&
          headingFontWeight == other.headingFontWeight &&
          highlightStyle == other.highlightStyle &&
          findMatchColor == other.findMatchColor &&
          currentFindMatchColor == other.currentFindMatchColor &&
          taskCheckColor == other.taskCheckColor &&
          pageBackground == other.pageBackground &&
          inlineCodeForeground == other.inlineCodeForeground &&
          inlineCodeBackground == other.inlineCodeBackground &&
          imageBackground == other.imageBackground &&
          inheritInlineCodeForeground == other.inheritInlineCodeForeground &&
          blockquoteForeground == other.blockquoteForeground &&
          footnoteForeground == other.footnoteForeground &&
          scrollbarThumbColor == other.scrollbarThumbColor &&
          scrollbarTrackColor == other.scrollbarTrackColor &&
          blockMetrics == other.blockMetrics &&
          listMetrics == other.listMetrics &&
          tableMetrics == other.tableMetrics &&
          chromeMetrics == other.chromeMetrics &&
          _markForeground == other._markForeground;

  @override
  int get hashCode => Object.hash(
    Object.hash(
      brightness,
      foreground,
      muted,
      accent,
      linkColor,
      codeBackground,
      codeForeground,
      border,
      blockquoteBorder,
      blockquoteBackground,
      tableBorder,
      tableHeaderBackground,
      tableStripeBackground,
      highlightFill,
      alertPalette,
      fontSize,
      lineHeight,
      codeFontSize,
      codeLineHeight,
      blockSpacing,
    ),
    Object.hash(
      h1Scale,
      h2Scale,
      h3Scale,
      h4Scale,
      h5Scale,
      h6Scale,
      headingLineHeight,
      fontFamily,
      codeFontFamily,
      headingFontWeight,
      highlightStyle,
      findMatchColor,
      currentFindMatchColor,
      taskCheckColor,
      inlineCodeForeground,
      inlineCodeBackground,
      inheritInlineCodeForeground,
      blockquoteForeground,
      footnoteForeground,
      blockMetrics,
    ),
    scrollbarThumbColor,
    scrollbarTrackColor,
    listMetrics,
    tableMetrics,
    chromeMetrics,
    pageBackground,
    imageBackground,
    _markForeground,
  );
}

/// Inherited theme supplying [MarkdownThemeData] to descendant Markdown widgets.
final class MarkdownTheme extends InheritedTheme {
  /// Creates an inherited Markdown theme wrapping [child].
  const MarkdownTheme({super.key, required this.data, required super.child});

  /// Theme colors and typography settings propagated to descendants.
  final MarkdownThemeData data;

  /// Returns the closest [MarkdownThemeData] ancestor, falling back to the
  /// active Material [Theme] in [context].
  static MarkdownThemeData of(BuildContext context) {
    final MarkdownTheme? inherited = context
        .dependOnInheritedWidgetOfExactType<MarkdownTheme>();
    if (inherited != null) {
      return inherited.data;
    }
    return MarkdownThemeData.fromTheme(context);
  }

  /// Returns the closest [MarkdownThemeData] ancestor, or `null` if absent.
  static MarkdownThemeData? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<MarkdownTheme>()?.data;
  }

  @override
  Widget wrap(BuildContext context, Widget child) {
    return MarkdownTheme(data: data, child: child);
  }

  @override
  bool updateShouldNotify(MarkdownTheme oldWidget) => data != oldWidget.data;
}

/// Returns the theme a block quote or a footnote renders its blocks with:
/// [theme] with [foreground] as its text colour and, when given, [fontSize].
///
/// Code keeps the code colour of [theme] (`codeForeground ?? foreground`), and
/// marked text keeps the default text colour of the theme the view was given,
/// so a sub-theme of a sub-theme (a quote in a footnote) marks text in the
/// root theme's [MarkdownThemeData.foreground].
MarkdownThemeData markdownContainerTheme(
  MarkdownThemeData theme, {
  required Color foreground,
  double? fontSize,
}) => MarkdownThemeData._copy(
  theme,
  foreground: foreground,
  fontSize: fontSize,
  codeForeground: theme.codeForeground ?? theme.foreground,
  markForeground: theme._markForeground ?? theme.foreground,
);
