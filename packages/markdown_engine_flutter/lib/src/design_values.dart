import 'package:flutter/widgets.dart';

import 'theme.dart';

// The fixed design values that the view, the streaming canvas and
// `MarkdownThemeData.toCss` each write in more than one place. Every site
// reads its value from here, so the three surfaces draw the same weight for
// the same construct.

/// Weight of a definition list term (`<dt>`), as GitHub draws it.
const FontWeight definitionTermFontWeight = FontWeight.w700;

/// Weight of an alert's title (`Note`, `Tip`, ...), as GitHub draws it.
const FontWeight alertTitleFontWeight = FontWeight.w700;

/// Weight of a table header cell (`<th>`), as GitHub draws it.
const FontWeight tableHeaderFontWeight = FontWeight.w700;

/// GitHub's normal weight for body text inside chrome that sets its own
/// weight.
///
/// Its readers are the `<details>` summary (the view and
/// `MarkdownThemeData.toCss`) and the table body cell (the view, the streaming
/// canvas and `MarkdownThemeData.toCss`). Each sets the weight explicitly, so
/// the host's ambient text weight reaches neither.
const FontWeight bodyRunFontWeight = FontWeight.w400;

/// Weight of a footnote reference's bracketed number.
const FontWeight footnoteRefFontWeight = FontWeight.w600;

/// Weight of the language badge on a code block and a diagram card.
const FontWeight codeBadgeFontWeight = FontWeight.w600;

/// Weight of the Copy action on a code block and a diagram card, and of the
/// diagram card's other text actions.
const FontWeight codeCopyFontWeight = FontWeight.w600;

/// Horizontal gap in logical pixels between a floated image and wrapping
/// content, matching GitHub's 20 px float padding.
const double defaultFloatGap = 20.0;

/// Platform symbol faces that hold the footnote back-link arrow (`↩`,
/// U+21A9), in the order a host is likely to have them: macOS and iOS,
/// Windows, then the two common Linux faces.
///
/// No face is bundled. A host with none of these and no code face holding the
/// arrow draws it with the platform's per-character fallback.
const List<String> kMarkdownSymbolFontFallback = <String>[
  'Apple Symbols',
  'Segoe UI Symbol',
  'DejaVu Sans',
  'Noto Sans Symbols 2',
];

/// Returns [base] with every face of [kMarkdownSymbolFontFallback] that [base]
/// does not already list, inserted before [base]'s trailing generic
/// `monospace`, or appended when [base] does not end in it.
///
/// The footnote back-link arrow reads its fallback list through this helper,
/// in the view and in `MarkdownThemeData.toCss`, so a code face without the
/// arrow falls back to a monochrome symbol face before the generic family.
List<String> withSymbolFallback(List<String> base) {
  final List<String> symbols = <String>[
    for (final String face in kMarkdownSymbolFontFallback)
      if (!base.contains(face)) face,
  ];
  if (symbols.isEmpty) {
    return base;
  }
  final int insertAt = base.isNotEmpty && base.last == 'monospace'
      ? base.length - 1
      : base.length;
  return List<String>.unmodifiable(<String>[
    ...base.sublist(0, insertAt),
    ...symbols,
    ...base.sublist(insertAt),
  ]);
}

/// The style of an inline code run drawn over [base].
///
/// The run takes the theme's code family with
/// [MarkdownThemeData.defaultCodeFontFallback], the run size scaled by
/// [MarkdownChromeMetrics.inlineCodeFontScale], the foreground from
/// [MarkdownThemeData.resolveInlineCodeForeground] and the fill from
/// [MarkdownThemeData.effectiveInlineCodeBackground]. When [keepForeground] is
/// true the run keeps [base]'s colour, as code inside a link does. The style
/// carries no padding, because a run background cannot be padded.
TextStyle inlineCodeRunStyle(
  TextStyle base,
  MarkdownThemeData theme, {
  required bool keepForeground,
}) {
  final double baseSize = base.fontSize ?? theme.fontSize;
  return base.copyWith(
    fontFamily: theme.effectiveCodeFontFamily,
    fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
    fontSize: baseSize * theme.chromeMetrics.inlineCodeFontScale,
    color: keepForeground
        ? base.color
        : theme.resolveInlineCodeForeground(base.color),
    backgroundColor: theme.effectiveInlineCodeBackground,
  );
}
