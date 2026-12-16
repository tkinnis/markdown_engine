import 'package:flutter/painting.dart';

/// Returns opaque black or opaque white, whichever has the higher WCAG 2
/// contrast ratio with [fill] composited over [surface].
///
/// [surface] is the opaque colour the fill is painted on; a translucent
/// surface fails an assertion in debug builds and is treated as opaque in
/// release builds. Composite translucent layers onto the page first, for
/// example `Color.alphaBlend(theme.codeBackground,
/// theme.effectivePageBackground)` for text on a code background. The result
/// contrasts at least √21 ≈ 4.58:1 with the composite, which meets WCAG AA
/// for body text (4.5:1) and every larger size. Where a translucent selection
/// lies under the fill, pass the selection composited over the surface.
Color markdownTextOnFill({required Color fill, required Color surface}) {
  assert(
    surface.a == 1.0,
    'markdownTextOnFill needs an opaque surface. A translucent surface '
    'usually comes from MarkdownThemeData.pageBackground, which must be the '
    'opaque colour drawn under the view; composite translucent layers over '
    'that page colour first.',
  );
  final Color composite = Color.alphaBlend(fill, surface.withAlpha(0xFF));
  final double l = composite.computeLuminance();
  return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05)
      ? const Color(0xFF000000)
      : const Color(0xFFFFFFFF);
}

/// Resolves the background fill painted behind a cell in a table row.
///
/// Header rows ([isHeader]) take [header]; 0-based [bodyRow] indices take
/// [stripe] on odd rows (the second, fourth, ... body row, matching CSS
/// `tbody tr:nth-child(2n)`) and `null` on even rows.
Color? markdownTableRowFill({
  required Color? header,
  required Color? stripe,
  required bool isHeader,
  required int bodyRow,
}) {
  if (isHeader) {
    return header;
  }
  if (bodyRow >= 0 && bodyRow.isOdd) {
    return stripe;
  }
  return null;
}

/// Returns [base] with `backgroundColor` painted behind [ranges], where each
/// range is a `[start, end)` pair of offsets in the text of [base] (an inline
/// widget counts as one unit). A span that carries a `semanticsLabel` is kept
/// whole and unpainted, because splitting it would change what it announces.
///
/// The ranges from [currentIndex] on use [currentColor], the ones before it
/// [matchColor].
/// Subtrees no range touches are shared with [base]; a split span keeps its
/// recognizer, mouse cursor and hover callbacks on every part.
InlineSpan highlightInlineSpan(
  InlineSpan base,
  List<(int, int)> ranges,
  int currentIndex,
  Color matchColor,
  Color currentColor,
) {
  if (ranges.isEmpty) {
    return base;
  }
  final _Highlighter highlighter = _Highlighter(
    ranges,
    currentIndex,
    matchColor,
    currentColor,
  );
  return highlighter.visit(base);
}

final class _Highlighter {
  _Highlighter(this.ranges, this.currentIndex, this.match, this.current);

  final List<(int, int)> ranges;
  final int currentIndex;
  final Color match;
  final Color current;
  int _offset = 0;

  bool _touches(int start, int end) {
    for (final (int, int) r in ranges) {
      if (r.$1 < end && r.$2 > start) {
        return true;
      }
    }
    return false;
  }

  static int _length(InlineSpan span) =>
      span.toPlainText(includeSemanticsLabels: false).length;

  InlineSpan visit(InlineSpan span) {
    final int start = _offset;
    if (span is! TextSpan) {
      _offset += span is PlaceholderSpan ? 1 : _length(span);
      return span;
    }
    final String? text = span.text;
    final int textEnd = start + (text?.length ?? 0);
    final int spanEnd = start + _length(span);
    if (!_touches(start, spanEnd) || span.semanticsLabel != null) {
      _offset = spanEnd;
      return span;
    }
    final List<InlineSpan> parts = <InlineSpan>[];
    if (text != null && text.isNotEmpty) {
      int at = start;
      void emit(int from, int to, Color? color) {
        parts.add(
          TextSpan(
            text: text.substring(from - start, to - start),
            style: color == null ? null : TextStyle(backgroundColor: color),
            recognizer: span.recognizer,
            mouseCursor: span.mouseCursor,
            onEnter: span.onEnter,
            onExit: span.onExit,
          ),
        );
      }

      final List<(int, int, Color)> cuts = <(int, int, Color)>[];
      for (int i = 0; i < ranges.length; i++) {
        final int lo = ranges[i].$1 < start ? start : ranges[i].$1;
        final int hi = ranges[i].$2 > textEnd ? textEnd : ranges[i].$2;
        if (lo < hi) {
          cuts.add((lo, hi, i >= currentIndex ? current : match));
        }
      }
      cuts.sort(((int, int, Color) a, (int, int, Color) b) => a.$1 - b.$1);
      for (final (int, int, Color) cut in cuts) {
        if (cut.$1 < at) {
          continue;
        }
        if (cut.$1 > at) {
          emit(at, cut.$1, null);
        }
        emit(cut.$1, cut.$2, cut.$3);
        at = cut.$2;
      }
      if (at < textEnd) {
        emit(at, textEnd, null);
      }
    }
    _offset = textEnd;
    final List<InlineSpan>? children = span.children;
    if (children != null) {
      for (final InlineSpan child in children) {
        parts.add(visit(child));
      }
    }
    _offset = spanEnd;
    return TextSpan(
      style: span.style,
      children: parts,
      locale: span.locale,
      spellOut: span.spellOut,
    );
  }
}
