import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart'
    show
        DecorationPosition,
        RenderBox,
        RenderDecoratedBox,
        RenderObject,
        RenderSliver;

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

/// A render object that paints a fill behind some of its descendants, read
/// by [resolveMarkdownSurface].
abstract interface class MarkdownFillSource {
  /// The fill this render object paints behind [child], or `null` when it
  /// paints none there.
  ///
  /// [child] is this render object itself when the walk starts at it, and
  /// otherwise the child of this render object the walk came up through.
  Color? fillBehind(RenderObject child);
}

/// Scratch state of one application of highlights to a block.
final class MarkdownFindPass {
  /// The number of times [resolveMarkdownSurface] ran in this pass.
  int resolutions = 0;
}

/// Returns the opaque colour [leaf]'s text is drawn over: the fills painted
/// behind it, from [leaf] up to and including [stopAt], composited outermost
/// first over [page].
///
/// [stopAt] is the render object of the row host the leaf was found under,
/// an ancestor of [leaf]. Each render object on the way contributes the fill
/// it paints behind the child the walk came up through: a
/// [MarkdownFillSource] through [MarkdownFillSource.fillBehind], and a
/// [RenderDecoratedBox] that paints a [BoxDecoration] behind its child
/// through the decoration's [BoxDecoration.color]. The walk stops at the
/// first opaque fill, since nothing behind it shows through.
///
/// Gradients, images and foreground decorations are not read. A consumer
/// fill is read when it is drawn with `DecoratedBox` or
/// `Container(decoration:)`; a `ColoredBox` or `Container(color:)`, a
/// consumer `Table`'s row decorations, the canvas callbacks of
/// `MarkdownBlockDecorations` and anything above [stopAt] are not read, and
/// the page colour is [page], which the views take from the theme's
/// `effectivePageBackground`.
///
/// A walk that meets a [RenderSliver] or the root before [stopAt] fails an
/// assertion naming [leaf] and [stopAt] in debug builds; release builds
/// composite the fills collected below that point. Each call counts one
/// resolution on [pass].
Color resolveMarkdownSurface(
  RenderBox leaf, {
  required RenderObject stopAt,
  required Color page,
  required MarkdownFindPass pass,
}) {
  pass.resolutions++;
  final List<Color> fills = <Color>[];
  RenderObject child = leaf;
  RenderObject? node = leaf;
  while (true) {
    if (node == null || (node is RenderSliver && !identical(node, stopAt))) {
      assert(
        false,
        'resolveMarkdownSurface walked up from ${leaf.toStringShort()} to '
        '${node == null ? 'the root' : node.toStringShort()} without meeting '
        'its row host ${stopAt.toStringShort()}.',
      );
      break;
    }
    final Color? fill = switch (node) {
      final MarkdownFillSource source => source.fillBehind(child),
      RenderDecoratedBox(
        position: DecorationPosition.background,
        decoration: final BoxDecoration decoration,
      ) =>
        decoration.color,
      _ => null,
    };
    if (fill != null && fill.a > 0) {
      fills.add(fill);
      if (fill.a == 1.0) {
        break;
      }
    }
    if (identical(node, stopAt)) {
      break;
    }
    child = node;
    node = node.parent;
  }
  Color surface = page;
  for (int i = fills.length - 1; i >= 0; i--) {
    surface = Color.alphaBlend(fills[i], surface);
  }
  return surface;
}

/// The colours a text leaf paints its find matches with: [match] behind the
/// matches before the current one, [current] behind the current match and
/// the ones after it, and [surface], the opaque colour the leaf's text is
/// drawn over.
@immutable
final class MarkdownFindPaint {
  /// Creates the colours a leaf paints its find matches with.
  const MarkdownFindPaint({
    required this.match,
    required this.current,
    required this.surface,
  });

  /// The find fill behind a match that is not the current one.
  final Color match;

  /// The find fill behind the current match.
  final Color current;

  /// The opaque colour the leaf's text is drawn over.
  final Color surface;

  @override
  bool operator ==(Object other) =>
      other is MarkdownFindPaint &&
      other.match == match &&
      other.current == current &&
      other.surface == surface;

  @override
  int get hashCode => Object.hash(match, current, surface);
}

/// Returns [base] with the find fills of [paint] painted behind [ranges],
/// and the painted parts as `(start, end, fill)` sorted by `start`.
///
/// Each range is a `[start, end)` pair of offsets in the text of [base] (an
/// inline widget counts as one unit). The ranges from [currentIndex] on use
/// [MarkdownFindPaint.current], the ones before it [MarkdownFindPaint.match].
/// The span is cut at the range boundaries and only there.
///
/// A part whose find fill is painted takes as its fill the find fill
/// composited over the fill of the span it sits in (an inline code chip, a
/// mark), or the find fill itself where that span has none. Its text and its
/// underline, strikethrough or dotted line draw in the colour
/// [markdownTextOnFill] gives for that fill over [MarkdownFindPaint.surface],
/// through a `foreground` paint where the span it sits in draws its text with
/// one. A part whose find fill has alpha 0 is painted nothing and keeps its
/// own text and decoration colours.
///
/// A span that carries a `semanticsLabel` is kept whole and unpainted,
/// because splitting it would change what it announces, and an inline widget
/// is one unpainted unit returned as the same instance. Subtrees no range
/// touches are shared with [base]; a split span keeps its recognizer, mouse
/// cursor and hover callbacks on every part.
({InlineSpan span, List<(int start, int end, Color fill)> parts})
highlightInlineSpan(
  InlineSpan base,
  List<(int, int)> ranges,
  int currentIndex,
  MarkdownFindPaint paint,
) {
  if (ranges.isEmpty) {
    return (span: base, parts: const <(int, int, Color)>[]);
  }
  final _Highlighter highlighter = _Highlighter(ranges, currentIndex, paint);
  final InlineSpan span = highlighter.visit(base);
  return (span: span, parts: highlighter.parts);
}

final class _Highlighter {
  _Highlighter(this.ranges, this.currentIndex, this.paint);

  final List<(int, int)> ranges;
  final int currentIndex;
  final MarkdownFindPaint paint;
  final List<(int, int, Color)> parts = <(int, int, Color)>[];
  int _offset = 0;

  /// The fill of the span being visited, inherited from the nearest span
  /// that sets one; `null` where none does.
  Color? _spanFill;

  /// Whether the span being visited draws its text with a `foreground`
  /// paint, set by it or inherited.
  bool _foregroundPaint = false;

  /// The text colour for each part fill, for this leaf and surface.
  final Map<Color, Color> _textOnFill = <Color, Color>{};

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

  /// The fill a part with find fill [findFill] paints: [findFill] over the
  /// inherited span fill, or `null` when [findFill] paints nothing.
  Color? _partFill(Color findFill) {
    if (findFill.a == 0) {
      return null;
    }
    final Color? spanFill = _spanFill;
    return spanFill == null ? findFill : Color.alphaBlend(findFill, spanFill);
  }

  /// The style of a part painted with [fill]: the fill, and the rule's text
  /// colour for it over the surface on the glyphs and their lines.
  TextStyle _partStyle(Color fill) {
    final Color text = _textOnFill.putIfAbsent(
      fill,
      () => markdownTextOnFill(fill: fill, surface: paint.surface),
    );
    return _foregroundPaint
        ? TextStyle(
            backgroundColor: fill,
            foreground: Paint()..color = text,
            decorationColor: text,
          )
        : TextStyle(backgroundColor: fill, color: text, decorationColor: text);
  }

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
    final Color? outerFill = _spanFill;
    final bool outerForeground = _foregroundPaint;
    final TextStyle? style = span.style;
    if (style != null) {
      _spanFill = style.backgroundColor ?? style.background?.color ?? outerFill;
      _foregroundPaint = outerForeground || style.foreground != null;
    }
    final List<InlineSpan> children = <InlineSpan>[];
    if (text != null && text.isNotEmpty) {
      int at = start;
      void emit(int from, int to, Color? fill) {
        if (fill != null) {
          parts.add((from, to, fill));
        }
        children.add(
          TextSpan(
            text: text.substring(from - start, to - start),
            style: fill == null ? null : _partStyle(fill),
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
          cuts.add((lo, hi, i >= currentIndex ? paint.current : paint.match));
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
        emit(cut.$1, cut.$2, _partFill(cut.$3));
        at = cut.$2;
      }
      if (at < textEnd) {
        emit(at, textEnd, null);
      }
    }
    _offset = textEnd;
    final List<InlineSpan>? spanChildren = span.children;
    if (spanChildren != null) {
      for (final InlineSpan child in spanChildren) {
        children.add(visit(child));
      }
    }
    _spanFill = outerFill;
    _foregroundPaint = outerForeground;
    _offset = spanEnd;
    return TextSpan(
      style: style,
      children: children,
      locale: span.locale,
      spellOut: span.spellOut,
    );
  }
}
