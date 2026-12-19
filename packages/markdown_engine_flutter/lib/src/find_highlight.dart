import 'dart:ui' as ui show ClipOp, TextBox;

import 'package:flutter/foundation.dart'
    show FlutterError, immutable, listEquals;
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart'
    show
        DecorationPosition,
        RenderBox,
        RenderDecoratedBox,
        RenderObject,
        RenderSliver;

import 'text_layout.dart' show MarkdownMirroredText, MarkdownTextLayout;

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

/// The find highlight a text leaf paints: the span it paints the highlight
/// over, the ranges and current index it was given in layout offsets, its
/// paint, and the parts [highlightInlineSpan] recorded for it.
typedef MarkdownFindHighlight = ({
  InlineSpan base,
  List<(int, int)> ranges,
  int currentIndex,
  MarkdownFindPaint paint,
  List<(int, int, Color)> parts,
});

/// What a text leaf draws for a selection over its find parts: `variant`,
/// its text laid out with the matched text coloured over the selection, and
/// `region`, the rectangles in the leaf's text coordinates whose union is
/// where it draws its own text layout instead. An empty `region` draws the
/// variant everywhere.
typedef MarkdownFindSelectionDraw = ({
  MarkdownMirroredText variant,
  List<Rect> region,
});

/// The selection over the find highlight of one text leaf, which each text
/// leaf owns one of.
///
/// A matched part whose text colour over the leaf's surface differs from its
/// text colour over the selection composited on that surface is a flip part.
/// The selected ranges cut each flip part into selected and unselected
/// pieces. Where a flip piece is selected, the leaf draws its text twice
/// around its own text draw, with hard-edged clips that partition the
/// pixels: its own text layout inside the region X, and the variant (the
/// same text laid out by [MarkdownTextLayout.mirror] with the highlight
/// coloured over the selection) outside it. X is the union of the unselected
/// pieces' boxes, each grown by half its line's height so an unselected
/// glyph's overhang keeps its colour, less the selected pieces' boxes. The
/// selection itself is drawn before the text, unclipped, under both draws.
///
/// The selection changes no span and no layout: the leaf lays out the
/// variant once while a selection covers a flip piece, and releases it on a
/// new or cleared highlight, a relayout, a change of selection colour, the
/// leaf's disposal and a paint with no selected flip piece. Offsets here are
/// layout offsets, the space the leaf's boxes are read in.
final class MarkdownFindSelection {
  /// Whether each part fill flips, for [_flipSelection] over the surface of
  /// [_flipPaint]: the flip memo.
  final Map<Color, bool> _flips = <Color, bool>{};
  Color? _flipSelection;
  MarkdownFindPaint? _flipPaint;

  /// The region of the last [regionFor], with the inputs it was computed
  /// for; a `null` region means no flip piece is selected.
  List<Rect>? _region;
  bool _hasRegion = false;
  List<(int, int, Color)>? _regionParts;
  List<(int, int)> _regionSelected = const <(int, int)>[];
  Color? _regionSelection;
  int _regionVersion = -1;

  MarkdownMirroredText? _variant;
  InlineSpan? _variantSpan;
  MarkdownTextLayout? _variantLayout;
  List<(int, int, Color)>? _variantParts;
  Color? _variantSelection;
  int _variantVersion = -1;

  int _debugFindVariantLayouts = 0;

  /// How many times this leaf has laid out a variant, read by the leaf's
  /// test accessor.
  int get debugFindVariantLayouts => _debugFindVariantLayouts;

  /// Whether a variant is held.
  bool get hasVariant => _variant != null;

  /// The variant held, read by the leaf's test accessor.
  MarkdownMirroredText? get debugVariant => _variant;

  /// Releases the variant, calling [MarkdownTextLayout.releaseMirror] on the
  /// layout that made it, and forgets the cached region.
  void discard() {
    _hasRegion = false;
    _region = null;
    _regionParts = null;
    _regionSelected = const <(int, int)>[];
    _releaseVariant();
  }

  void _releaseVariant() {
    final MarkdownTextLayout? layout = _variantLayout;
    _variant = null;
    _variantSpan = null;
    _variantLayout = null;
    _variantParts = null;
    _variantSelection = null;
    _variantVersion = -1;
    layout?.releaseMirror();
  }

  /// The region X for [highlight] under a selection of [selectionColor] over
  /// [selected] (sorted layout ranges), or `null` when no flip piece is
  /// selected. [boxes] returns the leaf's display boxes of a layout range
  /// with `BoxHeightStyle.max`, shifted runs included; the result is kept
  /// until the selection, the selection colour, the highlight or
  /// [layoutVersion] changes.
  List<Rect>? regionFor({
    required MarkdownFindHighlight highlight,
    required Color? selectionColor,
    required List<(int, int)> selected,
    required int layoutVersion,
    required List<ui.TextBox> Function(int start, int end) boxes,
  }) {
    if (selectionColor == null || selectionColor.a == 0 || selected.isEmpty) {
      return null;
    }
    if (_hasRegion &&
        identical(_regionParts, highlight.parts) &&
        _regionSelection == selectionColor &&
        _regionVersion == layoutVersion &&
        listEquals(_regionSelected, selected)) {
      return _region;
    }
    final List<(int, int)> selectedPieces = <(int, int)>[];
    final List<(int, int)> unselectedPieces = <(int, int)>[];
    for (final (int start, int end, Color fill) in highlight.parts) {
      if (!_isFlip(fill, highlight.paint, selectionColor)) {
        continue;
      }
      int at = start;
      for (final (int from, int to) in selected) {
        final int lo = from < at ? at : from;
        final int hi = to > end ? end : to;
        if (lo >= hi) {
          continue;
        }
        if (lo > at) {
          unselectedPieces.add((at, lo));
        }
        selectedPieces.add((lo, hi));
        at = hi;
      }
      if (at < end) {
        unselectedPieces.add((at, end));
      }
    }
    List<Rect>? region;
    if (selectedPieces.isNotEmpty) {
      region = <Rect>[];
      if (unselectedPieces.isNotEmpty) {
        final List<Rect> cuts = <Rect>[
          for (final (int start, int end) in selectedPieces)
            for (final ui.TextBox box in boxes(start, end)) box.toRect(),
        ];
        for (final (int start, int end) in unselectedPieces) {
          for (final ui.TextBox box in boxes(start, end)) {
            final Rect rect = box.toRect();
            List<Rect> pieces = <Rect>[rect.inflate(rect.height * 0.5)];
            for (final Rect cut in cuts) {
              pieces = <Rect>[
                for (final Rect piece in pieces) ..._subtract(piece, cut),
              ];
            }
            region.addAll(pieces);
          }
        }
      }
    }
    _hasRegion = true;
    _region = region;
    _regionParts = highlight.parts;
    _regionSelection = selectionColor;
    _regionVersion = layoutVersion;
    _regionSelected = selected;
    return region;
  }

  /// Whether the text colour of a part with [fill] differs between the
  /// surface of [paint] and [selection] composited over it.
  bool _isFlip(Color fill, MarkdownFindPaint paint, Color selection) {
    if (_flipSelection != selection || _flipPaint != paint) {
      _flips.clear();
      _flipSelection = selection;
      _flipPaint = paint;
    }
    return _flips.putIfAbsent(
      fill,
      () =>
          markdownTextOnFill(
            fill: fill,
            surface: Color.alphaBlend(selection, paint.surface),
          ) !=
          markdownTextOnFill(fill: fill, surface: paint.surface),
    );
  }

  /// The span the variant paints: [highlight] painted over its base with the
  /// selection of [selectionColor] composited on its surface.
  InlineSpan variantSpanFor(
    MarkdownFindHighlight highlight,
    Color selectionColor,
  ) {
    final InlineSpan? held = _variantSpan;
    if (held != null &&
        identical(_variantParts, highlight.parts) &&
        _variantSelection == selectionColor) {
      return held;
    }
    final MarkdownFindPaint paint = highlight.paint;
    return highlightInlineSpan(
      highlight.base,
      highlight.ranges,
      highlight.currentIndex,
      MarkdownFindPaint(
        match: paint.match,
        current: paint.current,
        surface: Color.alphaBlend(selectionColor, paint.surface),
      ),
    ).span;
  }

  /// What the leaf draws for [highlight] under a selection of
  /// [selectionColor] over [selected], or `null` when no flip piece is
  /// selected, which releases the variant. The variant is laid out by
  /// [layout] at the first call that needs it and kept while the highlight,
  /// the selection colour and [layoutVersion] stay the same.
  MarkdownFindSelectionDraw? resolve({
    required MarkdownFindHighlight highlight,
    required Color? selectionColor,
    required List<(int, int)> selected,
    required int layoutVersion,
    required MarkdownTextLayout layout,
    required List<ui.TextBox> Function(int start, int end) boxes,
  }) {
    final List<Rect>? region = regionFor(
      highlight: highlight,
      selectionColor: selectionColor,
      selected: selected,
      layoutVersion: layoutVersion,
      boxes: boxes,
    );
    if (region == null) {
      if (_variant != null) {
        _releaseVariant();
      }
      return null;
    }
    final Color selection = selectionColor!;
    MarkdownMirroredText? variant = _variant;
    if (variant == null ||
        !identical(_variantLayout, layout) ||
        !identical(_variantParts, highlight.parts) ||
        _variantSelection != selection ||
        _variantVersion != layoutVersion) {
      if (variant != null) {
        _releaseVariant();
      }
      final InlineSpan span = variantSpanFor(highlight, selection);
      variant = layout.mirror(span);
      _debugFindVariantLayouts++;
      _variant = variant;
      _variantSpan = span;
      _variantLayout = layout;
      _variantParts = highlight.parts;
      _variantSelection = selection;
      _variantVersion = layoutVersion;
      assert(_debugVariantBoxesMatch(variant, layout, highlight.parts));
    }
    return (variant: variant, region: region);
  }

  /// Draws a leaf's text for [draw] at [offset]: [paintText] runs the leaf's
  /// text draw with the given draw function, [normal] draws the leaf's own
  /// text layout. With an empty region the variant draws alone; otherwise
  /// [normal] draws inside the region and the variant outside it, each
  /// through a hard-edged clip and with no bounds clip, so ink outside the
  /// leaf's box is drawn as when nothing is selected.
  static void paintPasses(
    Canvas canvas,
    Offset offset,
    MarkdownFindSelectionDraw draw, {
    required void Function(void Function(Canvas canvas, Offset offset) draw)
    paintText,
    required void Function(Canvas canvas, Offset offset) normal,
  }) {
    final List<Rect> region = draw.region;
    if (region.isEmpty) {
      paintText(draw.variant.paint);
      return;
    }
    canvas.save();
    if (region.length == 1) {
      canvas.clipRect(region.single.shift(offset), doAntiAlias: false);
    } else {
      final Path path = Path();
      for (final Rect rect in region) {
        path.addRect(rect.shift(offset));
      }
      canvas.clipPath(path, doAntiAlias: false);
    }
    paintText(normal);
    canvas.restore();
    canvas.save();
    for (final Rect rect in region) {
      canvas.clipRect(
        rect.shift(offset),
        clipOp: ui.ClipOp.difference,
        doAntiAlias: false,
      );
    }
    paintText(draw.variant.paint);
    canvas.restore();
  }

  /// Whether [variant] reports, for every part of [parts], the boxes
  /// [layout] reports, so the variant draws over the leaf's own glyphs.
  static bool _debugVariantBoxesMatch(
    MarkdownMirroredText variant,
    MarkdownTextLayout layout,
    List<(int, int, Color)> parts,
  ) {
    for (final (int start, int end, Color _) in parts) {
      final List<ui.TextBox> mirrored = variant.boxesForRange(start, end);
      final List<ui.TextBox> own = layout.boxesForRange(start, end);
      if (!listEquals(mirrored, own)) {
        throw FlutterError(
          'The selected find variant of [$start, $end) reports $mirrored '
          'where the leaf reports $own: the variant was built from a span '
          'other than the one the leaf paints.',
        );
      }
    }
    return true;
  }
}

/// [rect] less [cut], as at most four disjoint rectangles.
List<Rect> _subtract(Rect rect, Rect cut) {
  if (rect.isEmpty) {
    return const <Rect>[];
  }
  if (!rect.overlaps(cut)) {
    return <Rect>[rect];
  }
  final double top = cut.top > rect.top ? cut.top : rect.top;
  final double bottom = cut.bottom < rect.bottom ? cut.bottom : rect.bottom;
  return <Rect>[
    if (cut.top > rect.top) Rect.fromLTRB(rect.left, rect.top, rect.right, top),
    if (cut.bottom < rect.bottom)
      Rect.fromLTRB(rect.left, bottom, rect.right, rect.bottom),
    if (cut.left > rect.left) Rect.fromLTRB(rect.left, top, cut.left, bottom),
    if (cut.right < rect.right)
      Rect.fromLTRB(cut.right, top, rect.right, bottom),
  ];
}
