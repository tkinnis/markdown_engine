import 'dart:collection' show LinkedHashMap;
import 'dart:typed_data' show Int32List;
import 'dart:ui' as ui show LineMetrics;

import 'package:flutter/foundation.dart'
    show clampDouble, listEquals, visibleForTesting;
import 'package:flutter/painting.dart';

/// Draws each tab in the code text of [span] to the next tab stop, as a
/// browser draws `tab-size: 8`, and returns the span to lay out.
///
/// [span] is the span exactly as it will be laid out, under [textScaler] and
/// in a paragraph of [textDirection] whose lines align to [textAlign]: its
/// root carries the effective style,
/// and any text-spacing override (letter, word or line spacing) is already
/// merged into it. The root's style is the style of the outermost span that
/// holds text or more than one child, so a root that only wraps one styled
/// span takes that span's style.
///
/// A span with no tab character is returned itself (`identical`). Otherwise
/// the result has the same text, tab characters included, with each tab its
/// own leaf that keeps the recognizer, cursor and hover callbacks of the span
/// that held it and carries the letter spacing that ends its advance at its
/// stop. Tab stops are measured from the start edge of the paragraph on each
/// line, and a line starts where the paragraph layout starts one: after a
/// line feed, a vertical tab, a form feed, U+2028 or U+2029 (a carriage
/// return or U+0085 on its own does not end a line):
///
/// * the stop interval is eight space advances, the advance of U+0020
///   between two words in the root's style, with its letter spacing and word
///   spacing;
/// * a stop closer to the tab's start than half the advance of `0` in the
///   root's style (without letter or word spacing) is skipped, so a tab is at
///   least that wide; its letter spacing may be negative;
/// * a tab's start counts the text before it on its line, where the layout
///   of the span without tab stops places it, and the stops of earlier tabs.
///   It is computed when that text is printable ASCII, the root's face draws
///   ' ', 'i', 'W', '.' and 'm' at one advance, and no span in it changes the
///   root's family, fallback, size, weight, slant, letter spacing, word
///   spacing, locale, features or variations; otherwise it is read from one
///   layout of that line up to the character after its last tab, cached by
///   that text, its styles, [textScaler] and [textDirection]. An inline
///   widget counts as zero wide;
/// * the layout gives a space or tab word spacing only when a character that
///   is not white space comes before it in the paragraph and comes right after
///   it, so when any span sets word spacing the computed start counts it that
///   way, and the measured line starts at the last letter or symbol before it.
///
/// The paragraph layout draws a line aligned to the left half its first
/// character's letter spacing in from the left edge, and leaves that half out
/// of the line's width and of the paragraph's widths; a line aligned to the
/// right or the centre keeps that inset only while it fills the width it is
/// laid out at. Stops are measured from where each line starts as laid out
/// by a painter that keeps every line aligned to the right or the centre
/// short of that width (see below), so [textAlign] and [textDirection] choose
/// how a tab that starts a line is spaced:
///
/// * in a left-to-right paragraph whose lines align to the left (`start`,
///   `left` or `justify`), the inset is at the line's start edge, so such a
///   tab draws from a third of the way to its stop, less a third of its own
///   advance, and its boxes and the caret before it start there, while the
///   text after it meets the stop;
/// * in every other case the tab runs from the line's start to its stop, and
///   a right-to-left line aligned to the left (`left` or `end`) sits half the
///   tab's letter spacing in from its left edge, where the layout insets it.
///
/// Otherwise the selection, caret and highlight boxes of a tab cover the gap
/// to its stop. Tabs inside a span of a [TextSpan] subclass keep their
/// default advance, and the text after them still meets the stops of later
/// tabs.
///
/// Since the layout leaves the inset out of the widths it reports, a line
/// aligned to the left that starts with a tab reaches half the tab's letter
/// spacing past the reported width, and a line aligned otherwise that fills
/// the paragraph keeps the inset. A painter that lays the result out gives it
/// room: lines aligned to the left at the right edge of the farthest glyph,
/// and lines aligned otherwise at a finite width wider than the widest line,
/// which no line then fills. `MarkdownRichText.codeTabStops` lays its text
/// out that way, in its layout, its intrinsic widths and its dry layout, and
/// passes its own alignment and direction.
///
/// A widget that lays its text out through `MarkdownRichText` sets
/// `MarkdownRichText.codeTabStops` instead of calling this function, since
/// the widget merges its text-spacing overrides first and an override merged
/// after this function would replace each tab's letter spacing.
TextSpan applyMarkdownCodeTabStops(
  TextSpan span, {
  TextScaler textScaler = TextScaler.noScaling,
  TextDirection textDirection = TextDirection.ltr,
  TextAlign textAlign = TextAlign.start,
}) {
  if (!_holdsTab(span)) {
    return span;
  }
  final _FlatText flat = _FlatText.of(span);
  final List<int> tabs = flat.spacedTabs;
  if (tabs.isEmpty) {
    return span;
  }
  _ensureSystemFontsListener();
  final _StyleMetrics root = _metricsOf(flat.rootStyle, textScaler);
  final double unit = root.spaceAdvance;
  if (!unit.isFinite || unit <= 0) {
    return span;
  }
  final _LineSolver solver = _LineSolver(
    flat: flat,
    root: root,
    unit: unit,
    halfCh: root.zeroAdvance / 2,
    textScaler: textScaler,
    textDirection: textDirection,
    insetsLineStart: codeTabStopsInsetsLineStart(textAlign, textDirection),
  );
  final String text = flat.text;
  int lineStart = 0;
  int next = 0;
  for (int i = 0; i <= text.length && next < tabs.length; i++) {
    if (i < text.length && !_isLineBreak(text.codeUnitAt(i))) {
      continue;
    }
    final int first = next;
    while (next < tabs.length && tabs[next] < i) {
      next++;
    }
    if (next > first) {
      solver.solve(lineStart, tabs.sublist(first, next));
    }
    lineStart = i + 1;
  }
  return _SpacedSpanBuilder(solver.spacing).build(span) as TextSpan;
}

/// The one stop arithmetic for tabs in code text: the smallest multiple of
/// `8 * unit` that lies at least [halfCh] past [x].
///
/// [x] is a tab's start from its line's start edge, [unit] the space advance
/// a stop interval counts eight of, and [halfCh] the narrowest gap a tab
/// draws. Every placement of a code tab stop in the package reads its stop
/// here.
double nextCodeTabStop(double x, double unit, double halfCh) {
  final double interval = 8 * unit;
  // Layout positions are single precision, so a gap within a millionth of
  // the distance from the line's start counts as equal to half a `0`.
  final double slack = (x.abs() + interval) * 1e-6;
  double stop = ((x + halfCh) / interval).ceilToDouble() * interval;
  if (stop - x < halfCh - slack) {
    stop += interval;
  }
  final double previous = stop - interval;
  if (previous - x >= halfCh - slack) {
    stop = previous;
  }
  return stop;
}

/// Where a tab ends and the letter spacing that ends it there.
///
/// [x] is the tab's start from the edge its stops are measured from,
/// counting how far earlier tabs on the line moved it, [bare] its advance
/// with no letter spacing, and [unit] and [halfCh] as [nextCodeTabStop] takes
/// them. [origin] is where the tab's line starts from that same edge: 0 when
/// stops are measured from the line's start edge, and the distance between
/// the two edges when a line starts further in. [lineStartInset] says the tab
/// starts a line that the layout insets at its start edge
/// ([codeTabStopsInsetsLineStart]): that line starts half the tab's letter
/// spacing in, so a spacing `s` ends the tab at `s / 2 + bare + s` from the
/// line's start, and the stop is the first one past [origin]. Otherwise the
/// spacing ends the tab at the first stop past [x]. The stop is measured
/// from the same edge as [x], and the spacing may be negative.
({double stop, double spacing}) codeTabLetterSpacing({
  required double x,
  required double bare,
  required double unit,
  required double halfCh,
  required bool lineStartInset,
  double origin = 0,
}) {
  if (lineStartInset) {
    final double stop = nextCodeTabStop(origin, unit, halfCh);
    return (stop: stop, spacing: (stop - origin - bare) * 2 / 3);
  }
  final double stop = nextCodeTabStop(x, unit, halfCh);
  return (stop: stop, spacing: stop - x - bare);
}

/// The space advance a stop interval counts eight of ([nextCodeTabStop]'s
/// `unit`), half the advance of `0` (its `halfCh`) and the tab glyph's own
/// advance, for code text in [style] under [textScaler].
///
/// The unit carries the style's letter and word spacing; the other two carry
/// neither. The advances are measured once per style and scaler and kept
/// until the system fonts change.
({double unit, double halfCh, double tabAdvance}) codeTabMetricsOf(
  TextStyle style,
  TextScaler textScaler,
) {
  _ensureSystemFontsListener();
  final _StyleMetrics metrics = _metricsOf(style, textScaler);
  return (
    unit: metrics.spaceAdvance,
    halfCh: metrics.zeroAdvance / 2,
    tabAdvance: metrics.tabAdvance,
  );
}

/// The number of painter layouts [layoutInlineCodeTabs] has made, for
/// package tests.
@visibleForTesting
int debugCodeTabLayouts = 0;

/// Lays [painter] out between [minWidth] and [maxWidth] with each tab of
/// [content] at [tabOffsets] drawn to the next tab stop of its line, as a
/// browser draws a preserved tab in inline code at `tab-size: 8`, and
/// returns the span [painter] then holds.
///
/// [content] is the run's span as built and [tabOffsets] the layout offsets
/// of the tabs that take a stop, ascending; every other tab keeps its own
/// advance. [painter] belongs to the caller, which has set its alignment,
/// direction, scaler and locale; its text becomes the returned span,
/// which has the text of [content], each spaced tab its own leaf that keeps
/// the style of the span that held it and carries the letter spacing that
/// ends it at its stop.
///
/// Each tab's cluster ends at [nextCodeTabStop] of its start: [origin] plus
/// the distance from the start edge of its line (the line's left edge in a
/// left-to-right paragraph, its right edge in a right-to-left one, so the
/// alignment moves no stop) to the tab's leading edge, read from the tab's
/// own box, plus how far the earlier tabs on the line moved it. [origin] is
/// how far the lines of [painter] start from the paragraph's starting content
/// edge, which a float beside them moves them in by, so the stops stay
/// multiples of the stop interval from that edge (CSS Text 3 §4.2); it is 0
/// for a painter whose lines start at that edge, and applies to every line
/// of [painter]. The unit and the least gap come
/// from the tab's own style ([codeTabMetricsOf]) and the spacing from
/// [codeTabLetterSpacing], with a tab that starts a line the layout insets
/// ([codeTabStopsInsetsLineStart]) spaced from the line's start.
///
/// The text is laid out first with every tab at no letter spacing, which
/// places each tab and gives its bare advance, and then with each tab's
/// spacing, through [layoutCodeTabStopsText]. When the spacing moves a line
/// break so that a tab sits on another line, the spacings are computed again
/// from that layout and the text is laid out once more: at most three
/// layouts, the last of which is kept.
TextSpan layoutInlineCodeTabs(
  TextPainter painter, {
  required TextSpan content,
  required Int32List tabOffsets,
  required double minWidth,
  required double maxWidth,
  double origin = 0,
}) {
  final _FlatText flat = _inlineFlatTexts[content] ??= _FlatText.of(content);
  final TextDirection direction = painter.textDirection!;
  final _InlineTabSolver solver = _InlineTabSolver(
    flat: flat,
    tabs: tabOffsets,
    textScaler: painter.textScaler,
    ltr: direction == TextDirection.ltr,
    insetsLineStart: codeTabStopsInsetsLineStart(painter.textAlign, direction),
    origin: origin,
  );
  TextSpan spaced = _SpacedSpanBuilder(<int, double>{
    for (final int tab in tabOffsets) tab: 0.0,
  }).build(content) as TextSpan;
  painter
    ..text = spaced
    ..layout(minWidth: minWidth, maxWidth: maxWidth);
  debugCodeTabLayouts++;
  List<int> lines = solver.solve(painter, measureBare: true);
  for (int pass = 0; pass < 2; pass++) {
    spaced = _SpacedSpanBuilder(solver.spacing).build(content) as TextSpan;
    painter.text = spaced;
    layoutCodeTabStopsText(painter, minWidth: minWidth, maxWidth: maxWidth);
    debugCodeTabLayouts++;
    if (pass == 1 || listEquals(solver.linesOf(painter), lines)) {
      break;
    }
    lines = solver.solve(painter, measureBare: false);
  }
  return spaced;
}

/// The flattened text of each content span [layoutInlineCodeTabs] lays out,
/// kept for as long as the span lives.
final Expando<_FlatText> _inlineFlatTexts = Expando<_FlatText>(
  'inline code tab text',
);

/// Places the tabs of one inline run from a layout of it.
final class _InlineTabSolver {
  _InlineTabSolver({
    required this.flat,
    required this.tabs,
    required this.textScaler,
    required this.ltr,
    required this.insetsLineStart,
    required this.origin,
  }) : bare = List<double>.filled(tabs.length, 0);

  final _FlatText flat;
  final Int32List tabs;
  final TextScaler textScaler;
  final bool ltr;

  /// How far each line starts from the paragraph's starting content edge,
  /// which the stops are measured from.
  final double origin;

  /// Whether the layout insets each line at its start edge
  /// ([codeTabStopsInsetsLineStart]).
  final bool insetsLineStart;

  /// Each tab's advance with no letter spacing, from the first layout.
  final List<double> bare;

  /// The letter spacing of each tab, by its offset, from the last [solve].
  final Map<int, double> spacing = <int, double>{};

  /// The box of the tab at [tab] in [painter]'s layout, or null when the
  /// layout draws none.
  static TextBox? _boxOf(TextPainter painter, int tab) {
    final List<TextBox> boxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: tab, extentOffset: tab + 1),
    );
    return boxes.isEmpty ? null : boxes.first;
  }

  /// The index of the line of [lines] that holds [box].
  static int _lineOf(List<ui.LineMetrics> lines, TextBox box) {
    final double middle = (box.top + box.bottom) / 2;
    for (int i = 0; i < lines.length - 1; i++) {
      if (middle <= lines[i].baseline + lines[i].descent) {
        return i;
      }
    }
    return lines.length - 1;
  }

  /// The line of each tab in [painter]'s layout, -1 for a tab it draws no
  /// box for.
  List<int> linesOf(TextPainter painter) {
    final List<ui.LineMetrics> lines = painter.computeLineMetrics();
    return <int>[
      for (final int tab in tabs)
        switch (_boxOf(painter, tab)) {
          final TextBox box => _lineOf(lines, box),
          null => -1,
        },
    ];
  }

  /// Computes [spacing] from [painter]'s layout, which has the tabs at the
  /// current [spacing] (none on the first call, which reads [bare] when
  /// [measureBare]), and returns the line of each tab in that layout.
  List<int> solve(TextPainter painter, {required bool measureBare}) {
    final List<ui.LineMetrics> lines = painter.computeLineMetrics();
    final List<int> lineOfTab = List<int>.filled(tabs.length, -1);
    final Map<int, double> next = <int, double>{};
    int line = -1;
    // How far the text after the previous tab on the line moves once it is
    // spaced, and how far the tabs before on the line moved it in the layout
    // read.
    double shift = 0;
    double laidOutShift = 0;
    for (int i = 0; i < tabs.length; i++) {
      final int tab = tabs[i];
      final double laidOut = spacing[tab] ?? 0;
      final TextBox? box = _boxOf(painter, tab);
      if (box == null || lines.isEmpty) {
        next[tab] = 0;
        continue;
      }
      if (measureBare) {
        bare[i] = box.right - box.left;
      }
      final int at = _lineOf(lines, box);
      lineOfTab[i] = at;
      if (at != line) {
        line = at;
        shift = 0;
        laidOutShift = 0;
      }
      final ui.LineMetrics metrics = lines[at];
      final double leading = box.direction == TextDirection.ltr
          ? box.left
          : box.right;
      // The tab's start from the paragraph's starting content edge, with no
      // tab before it on the line spaced.
      final double start =
          origin +
          (ltr
              ? leading - metrics.left
              : metrics.left + metrics.width - leading) -
          laidOutShift;
      final bool inset =
          insetsLineStart &&
          painter.getLineBoundary(TextPosition(offset: tab)).start == tab;
      // A spaced tab that starts a line the layout insets moves the text
      // after it by half its spacing more than its spacing.
      laidOutShift += inset ? laidOut * 1.5 : laidOut;
      final ({double unit, double halfCh, double tabAdvance}) metricsOfTab =
          codeTabMetricsOf(flat.runs[flat.runIndexAt(tab)].style, textScaler);
      if (!metricsOfTab.unit.isFinite || metricsOfTab.unit <= 0) {
        next[tab] = 0;
        continue;
      }
      final ({double stop, double spacing}) placed = codeTabLetterSpacing(
        x: start + shift,
        bare: bare[i],
        unit: metricsOfTab.unit,
        halfCh: metricsOfTab.halfCh,
        lineStartInset: inset,
        origin: origin,
      );
      next[tab] = placed.spacing;
      shift = placed.stop - (start + bare[i]);
    }
    spacing
      ..clear()
      ..addAll(next);
    return lineOfTab;
  }
}

/// Whether a line of [text] starts with a character whose letter spacing is
/// not zero, which the paragraph layout insets.
///
/// The paragraph layout draws a line half its first character's letter
/// spacing in from the line's left edge and leaves that half out of the
/// line's width, of the paragraph's width and of its intrinsic widths. Lines
/// aligned to the left keep that inset at every width. Lines aligned to the
/// right or the centre keep it only while they fill the width the paragraph
/// is laid out at, which a paragraph laid out at its widest line's width (as
/// one that does not wrap is) does for that line. A tab that starts a line
/// carries the letter spacing [applyMarkdownCodeTabStops] gives it, so its
/// line reaches past the paragraph's reported width (aligned to the left) or
/// past its start edge (a right-to-left line that fills the paragraph).
///
/// A layout owner keeps every line inside the paragraph with
/// [codeTabStopsReachWidth] (lines aligned to the left) or
/// [codeTabStopsClearWidth] (lines aligned otherwise), or through
/// [layoutCodeTabStopsText] for a [TextPainter]. A line starts the text or
/// follows a line feed, a vertical tab, a form feed, U+2028 or U+2029. The
/// answer is cached for each span.
bool codeTabStopsInsetsLines(InlineSpan text) =>
    _insetLines[text] ??= _startsSpacedLine(text);

final Expando<bool> _insetLines = Expando<bool>('code tab stop line insets');

bool _startsSpacedLine(InlineSpan root) {
  bool atLineStart = true;
  bool found = false;
  void walk(InlineSpan span, double letterSpacing) {
    if (found) {
      return;
    }
    if (span is! TextSpan) {
      atLineStart = false;
      return;
    }
    final TextStyle? style = span.style;
    final double spacing = style == null
        ? letterSpacing
        : style.letterSpacing ?? (style.inherit ? letterSpacing : 0);
    final String? text = span.text;
    if (text != null) {
      for (int i = 0; i < text.length; i++) {
        final bool lineBreak = _isLineBreak(text.codeUnitAt(i));
        if (atLineStart && !lineBreak && spacing != 0) {
          found = true;
          return;
        }
        atLineStart = lineBreak;
      }
    }
    for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
      walk(child, spacing);
    }
  }

  walk(root, 0);
  return found;
}

/// The right edge of the farthest box of [text] in a layout of it, which
/// [boxes] reads in the paragraph's coordinates, once, for the whole text.
double codeTabStopsReach(
  InlineSpan text,
  List<TextBox> Function(TextSelection selection) boxes,
) {
  double reach = double.negativeInfinity;
  for (final TextBox box in boxes(
    TextSelection(
      baseOffset: 0,
      extentOffset: text.toPlainText(includeSemanticsLabels: false).length,
    ),
  )) {
    if (box.right > reach) {
      reach = box.right;
    }
  }
  return reach;
}

/// Whether a box of a layout [width] wide ends at [reach], past its width.
bool codeTabStopsReachesPast(double reach, double width) =>
    reach > width + _reachTolerance;

/// For lines of [text] aligned to the left, the width that reaches the right
/// edge of the farthest box of the layout just made, or null when the layout
/// already holds every box or [text] holds no line that
/// [codeTabStopsInsetsLines] finds.
///
/// The paragraph was laid out [width] wide between [minWidth] and [maxWidth],
/// and [boxes] reads that layout as [codeTabStopsReach] does. Lines aligned
/// to the left keep their places as the width changes, so the layout owner
/// lays the text out again at the result, within the constraints, and no
/// line moves or wraps.
double? codeTabStopsReachWidth(
  InlineSpan text, {
  required List<TextBox> Function(TextSelection selection) boxes,
  required double width,
  required double minWidth,
  required double maxWidth,
}) {
  if (!codeTabStopsInsetsLines(text)) {
    return null;
  }
  final double reach = codeTabStopsReach(text, boxes);
  if (!codeTabStopsReachesPast(reach, width)) {
    return null;
  }
  final double target = clampDouble(reach, minWidth, maxWidth);
  return target > width ? target : null;
}

/// For lines aligned to the right or the centre that do not wrap, the finite
/// width to lay them out at so that no line fills it, or null when the
/// constraints do not allow one.
///
/// The width is the larger of [minWidth] and a thousandth of a pixel (plus
/// four millionths of the line's width, as the layout keeps positions in
/// single precision) past [lineExtent], the width of the widest line laid out
/// without wrapping, within [maxWidth]. A layout at that width wraps no line
/// and keeps no inset. A [TextPainter] keeps a layout made at the widest
/// line's width for any wider width, inset included, so a layout owner lays
/// the text out at the result from the start and, when a box still reaches
/// past it ([codeTabStopsReachesPast]), lays it out once at half
/// [lineExtent], which breaks its lines again, and then at the result. When
/// [maxWidth] is too narrow, the result is null and the text overflows its
/// box as any text wider than its box does.
double? codeTabStopsClearWidth({
  required double lineExtent,
  required double minWidth,
  required double maxWidth,
}) {
  final double clear = lineExtent + _layoutSlack(lineExtent);
  final double target = clampDouble(
    minWidth > clear ? minWidth : clear,
    minWidth,
    maxWidth,
  );
  return target >= clear ? target : null;
}

/// Lays [painter] out between [minWidth] and [maxWidth], as
/// [TextPainter.layout] does, at a width that holds each line of its text
/// that [codeTabStopsInsetsLines] finds.
///
/// [maxWidth] is the width the text wraps at; a layout owner whose code text
/// does not wrap passes infinity. Lines aligned to the left are laid out
/// again at [codeTabStopsReachWidth]. Lines aligned to the right or the centre
/// that do not wrap are laid out at [codeTabStopsClearWidth] of
/// [lineExtent], or, when that is null, of the painter's own max intrinsic
/// width, read from a first layout. A painter whose text holds no such line
/// is laid out once.
void layoutCodeTabStopsText(
  TextPainter painter, {
  double minWidth = 0,
  double maxWidth = double.infinity,
  double Function()? lineExtent,
}) {
  final InlineSpan? text = painter.text;
  final TextDirection? textDirection = painter.textDirection;
  if (text == null || textDirection == null || !codeTabStopsInsetsLines(text)) {
    painter.layout(minWidth: minWidth, maxWidth: maxWidth);
    return;
  }
  if (codeTabStopsAlignsLeft(painter.textAlign, textDirection)) {
    painter.layout(minWidth: minWidth, maxWidth: maxWidth);
    final double? width = codeTabStopsReachWidth(
      text,
      boxes: painter.getBoxesForSelection,
      width: painter.width,
      minWidth: minWidth,
      maxWidth: maxWidth,
    );
    if (width != null) {
      painter.layout(minWidth: width, maxWidth: width);
    }
    return;
  }
  if (maxWidth.isFinite) {
    painter.layout(minWidth: minWidth, maxWidth: maxWidth);
    return;
  }
  final double extent;
  if (lineExtent == null) {
    painter.layout(minWidth: minWidth, maxWidth: maxWidth);
    extent = painter.maxIntrinsicWidth;
  } else {
    extent = lineExtent();
  }
  final double? width = codeTabStopsClearWidth(
    lineExtent: extent,
    minWidth: minWidth,
    maxWidth: maxWidth,
  );
  if (width == null) {
    painter.layout(minWidth: minWidth, maxWidth: maxWidth);
    return;
  }
  painter.layout(minWidth: width, maxWidth: width);
  if (codeTabStopsReachesPast(
    codeTabStopsReach(text, painter.getBoxesForSelection),
    painter.width,
  )) {
    painter
      ..layout(minWidth: extent / 2, maxWidth: extent / 2)
      ..layout(minWidth: width, maxWidth: width);
  }
}

/// The narrowest width at which [painter]'s text wraps with each of its lines
/// inside that width, from the text's [minIntrinsicWidth].
///
/// It lays [painter] out wrapping at [minIntrinsicWidth]. When a line reaches
/// past that width, lines aligned to the left widen it to the farthest line's
/// right edge and lay it out again, until no line reaches past it, at most
/// four times; lines aligned to the right or the centre, which keep an inset
/// only while they fill the width, take [codeTabStopsClearWidth]'s slack past
/// it. A line's extent is read from [TextPainter.computeLineMetrics], so the
/// white space that ends a wrapped line counts no more than it does for
/// [minIntrinsicWidth].
double codeTabStopsMinIntrinsicWidth(
  TextPainter painter,
  double minIntrinsicWidth,
) {
  final InlineSpan? text = painter.text;
  final TextDirection? textDirection = painter.textDirection;
  if (text == null || textDirection == null || !codeTabStopsInsetsLines(text)) {
    return minIntrinsicWidth;
  }
  final bool alignsLeft = codeTabStopsAlignsLeft(
    painter.textAlign,
    textDirection,
  );
  double width = minIntrinsicWidth;
  for (int pass = 0; pass < 4; pass++) {
    painter.layout(minWidth: width, maxWidth: width);
    double reach = double.negativeInfinity;
    for (final ui.LineMetrics line in painter.computeLineMetrics()) {
      if (line.left + line.width > reach) {
        reach = line.left + line.width;
      }
    }
    if (!codeTabStopsReachesPast(reach, width)) {
      break;
    }
    if (!alignsLeft) {
      return width + _layoutSlack(width);
    }
    width = reach;
  }
  return width;
}

/// How far past a paragraph's width a box may end, from the single precision
/// of layout positions, and still count as inside it.
const double _reachTolerance = 1e-3;

/// How far past a line's width a paragraph is laid out so that the line does
/// not fill it.
double _layoutSlack(double extent) => 1e-3 + extent.abs() * 4e-6;

/// Whether the paragraph layout aligns lines of [textAlign] in
/// [textDirection] to the left, where a line keeps its place and its inset
/// at every width.
///
/// This is the one rule for which lines keep the inset: a layout owner lays
/// lines aligned otherwise out so that none keeps it, and
/// [codeTabStopsInsetsLineStart] reads the rule for
/// [applyMarkdownCodeTabStops].
bool codeTabStopsAlignsLeft(TextAlign textAlign, TextDirection textDirection) =>
    switch (textAlign) {
      TextAlign.left => true,
      TextAlign.right || TextAlign.center => false,
      TextAlign.start ||
      TextAlign.justify => textDirection == TextDirection.ltr,
      TextAlign.end => textDirection == TextDirection.rtl,
    };

/// Whether the layout insets each line of [textAlign] in [textDirection] at
/// its start edge: lines aligned to the left ([codeTabStopsAlignsLeft]) of a
/// left-to-right paragraph. A right-to-left line aligned to the left keeps
/// its inset at its end edge, which moves no stop.
bool codeTabStopsInsetsLineStart(
  TextAlign textAlign,
  TextDirection textDirection,
) =>
    textDirection == TextDirection.ltr &&
    codeTabStopsAlignsLeft(textAlign, textDirection);

/// The number of line layouts [applyMarkdownCodeTabStops] has measured, for
/// package tests.
@visibleForTesting
int debugCodeTabStopLineLayoutCount = 0;

/// The number of code units the line layouts of [applyMarkdownCodeTabStops]
/// have measured, for package tests.
@visibleForTesting
int debugCodeTabStopMeasuredCodeUnits = 0;

/// The number of lines [applyMarkdownCodeTabStops] has computed without a
/// layout, for package tests.
@visibleForTesting
int debugCodeTabStopArithmeticLineCount = 0;

/// When true, [applyMarkdownCodeTabStops] measures every line, for package
/// tests that compare the two ways of finding a tab's start.
@visibleForTesting
bool debugForceMeasuredCodeTabStops = false;

/// The number of styles whose advances are cached, for package tests.
@visibleForTesting
int get debugCodeTabStopStyleCacheLength => _styleMetrics.length;

/// The number of measured lines that are cached, for package tests.
@visibleForTesting
int get debugCodeTabStopLineCacheLength => _lineMeasures.length;

const int _maxStyleMetrics = 64;
const int _maxLineMeasures = 512;

final LinkedHashMap<_MetricsKey, _StyleMetrics> _styleMetrics =
    LinkedHashMap<_MetricsKey, _StyleMetrics>();
final LinkedHashMap<_LineKey, List<double>> _lineMeasures =
    LinkedHashMap<_LineKey, List<double>>();
bool _systemFontsListenerRegistered = false;

void _clearCaches() {
  _styleMetrics.clear();
  _lineMeasures.clear();
}

void _ensureSystemFontsListener() {
  if (_systemFontsListenerRegistered) {
    return;
  }
  try {
    PaintingBinding.instance.systemFonts.addListener(_clearCaches);
    _systemFontsListenerRegistered = true;
  } on Object {
    // Pure unit tests may run before a Flutter binding is initialized.
  }
}

/// Whether the paragraph layout ends a line after [unit].
bool _isLineBreak(int unit) =>
    unit == 0x0A ||
    unit == 0x0B ||
    unit == 0x0C ||
    unit == 0x2028 ||
    unit == 0x2029;

/// Whether [unit] is a letter, digit or mark of punctuation the paragraph
/// layout treats as not white space, from the scripts code text is mostly
/// written in.
bool _isVisibleLetter(int unit) =>
    (unit >= 0x21 && unit <= 0x7E) ||
    (unit >= 0xC0 && unit <= 0x24F) ||
    (unit >= 0x370 && unit <= 0x3FF) ||
    (unit >= 0x400 && unit <= 0x482) ||
    (unit >= 0x48A && unit <= 0x52F) ||
    (unit >= 0x3041 && unit <= 0x3096) ||
    (unit >= 0x30A1 && unit <= 0x30FA) ||
    (unit >= 0x3400 && unit <= 0x4DBF) ||
    (unit >= 0x4E00 && unit <= 0x9FFF) ||
    (unit >= 0xAC00 && unit <= 0xD7A3) ||
    (unit >= 0xFF01 && unit <= 0xFF5E);

/// Where the character whose last code unit is at [i] starts, when the
/// paragraph layout counts it as not white space wherever it stands, or -1.
///
/// Such a character is a letter of [_isVisibleLetter]; a symbol of the
/// arrow, mathematical, technical, control-picture, enclosed, box-drawing,
/// block, shape, symbol or dingbat blocks (U+2190 to U+27BF); or an emoji or
/// other symbol from U+1F000 to U+1FBFF. [from] is the first code unit the
/// character may start at.
int _contextCharacterStart(String text, int i, int from) {
  final int unit = text.codeUnitAt(i);
  if (_isVisibleLetter(unit) || (unit >= 0x2190 && unit <= 0x27BF)) {
    return i;
  }
  if (unit >= 0xDC00 && unit <= 0xDFFF && i > from) {
    final int high = text.codeUnitAt(i - 1);
    if (high >= 0xD83C && high <= 0xD83E) {
      return i - 1;
    }
  }
  return -1;
}

bool _holdsTab(InlineSpan span) {
  bool found = false;
  span.visitChildren((InlineSpan child) {
    if (child is TextSpan && (child.text?.contains('\t') ?? false)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

/// The style fields that change a glyph's advance.
final class _AdvanceStyle {
  _AdvanceStyle(TextStyle style)
    : fontFamily = style.fontFamily,
      fontFamilyFallback = style.fontFamilyFallback,
      fontSize = style.fontSize,
      fontWeight = style.fontWeight,
      fontStyle = style.fontStyle,
      letterSpacing = style.letterSpacing,
      wordSpacing = style.wordSpacing,
      locale = style.locale,
      fontFeatures = style.fontFeatures,
      fontVariations = style.fontVariations;

  final String? fontFamily;
  final List<String>? fontFamilyFallback;
  final double? fontSize;
  final FontWeight? fontWeight;
  final FontStyle? fontStyle;
  final double? letterSpacing;
  final double? wordSpacing;
  final Locale? locale;
  final List<FontFeature>? fontFeatures;
  final List<FontVariation>? fontVariations;

  @override
  bool operator ==(Object other) =>
      other is _AdvanceStyle &&
      other.fontFamily == fontFamily &&
      listEquals(other.fontFamilyFallback, fontFamilyFallback) &&
      other.fontSize == fontSize &&
      other.fontWeight == fontWeight &&
      other.fontStyle == fontStyle &&
      other.letterSpacing == letterSpacing &&
      other.wordSpacing == wordSpacing &&
      other.locale == locale &&
      listEquals(other.fontFeatures, fontFeatures) &&
      listEquals(other.fontVariations, fontVariations);

  @override
  int get hashCode => Object.hash(
    fontFamily,
    fontFamilyFallback == null ? null : Object.hashAll(fontFamilyFallback!),
    fontSize,
    fontWeight,
    fontStyle,
    letterSpacing,
    wordSpacing,
    locale,
    fontFeatures == null ? null : Object.hashAll(fontFeatures!),
    fontVariations == null ? null : Object.hashAll(fontVariations!),
  );
}

final class _MetricsKey {
  const _MetricsKey(this.style, this.textScaler);

  final _AdvanceStyle style;
  final TextScaler textScaler;

  @override
  bool operator ==(Object other) =>
      other is _MetricsKey &&
      other.style == style &&
      other.textScaler == textScaler;

  @override
  int get hashCode => Object.hash(style, textScaler);
}

/// The advances of one style under one scaler.
final class _StyleMetrics {
  const _StyleMetrics({
    required this.spaceAdvance,
    required this.zeroAdvance,
    required this.tabAdvance,
    required this.monoAdvance,
  });

  /// U+0020 between two words, with the style's letter and word spacing.
  final double spaceAdvance;

  /// `0` without letter or word spacing.
  final double zeroAdvance;

  /// The tab glyph without letter or word spacing.
  final double tabAdvance;

  /// The one advance of ' ', 'i', 'W', '.' and 'm' without letter or word
  /// spacing, or null when the face draws them at different advances.
  final double? monoAdvance;
}

_StyleMetrics _metricsOf(TextStyle style, TextScaler textScaler) {
  final _MetricsKey key = _MetricsKey(_AdvanceStyle(style), textScaler);
  final _StyleMetrics? cached = _styleMetrics[key];
  if (cached != null) {
    return cached;
  }
  final TextStyle bare = style.copyWith(letterSpacing: 0, wordSpacing: 0);
  // Offsets 0-2 hold '0 0' in the full style, so the space falls between two
  // words and takes its word spacing; offsets 3-9 hold the bare glyphs.
  final TextPainter painter = TextPainter(
    text: TextSpan(
      children: <InlineSpan>[
        TextSpan(text: '0 0', style: style),
        TextSpan(text: '0\t iW.m', style: bare),
      ],
    ),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout();
  double advance(int offset) {
    final List<TextBox> boxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: offset, extentOffset: offset + 1),
    );
    return boxes.isEmpty ? 0 : boxes.first.right - boxes.first.left;
  }

  final double space = advance(5);
  final List<double> mono = <double>[
    advance(6),
    advance(7),
    advance(8),
    advance(9),
  ];
  final bool monospace = mono.every(
    (double value) => (value - space).abs() <= 1e-3,
  );
  final _StyleMetrics metrics = _StyleMetrics(
    spaceAdvance: advance(1),
    zeroAdvance: advance(3),
    tabAdvance: advance(4),
    monoAdvance: monospace ? space : null,
  );
  painter.dispose();
  if (_styleMetrics.length >= _maxStyleMetrics) {
    _styleMetrics.remove(_styleMetrics.keys.first);
  }
  _styleMetrics[key] = metrics;
  return metrics;
}

/// One run of text that shares a style.
final class _Run {
  _Run({
    required this.start,
    required this.end,
    required this.style,
    required this.opaque,
    required this.placeholder,
  });

  final int start;
  final int end;
  final TextStyle style;

  /// The run is inside a span of a [TextSpan] subclass, which is laid out as
  /// it is.
  final bool opaque;

  /// The run is one inline widget.
  final bool placeholder;

  late final _AdvanceStyle advanceStyle = _AdvanceStyle(style);
}

/// The text of a span with the effective style of each run.
final class _FlatText {
  _FlatText._(this.text, this.runs, this.rootStyle, this.spacedTabs)
    : wordSpaced = runs.any(
        (_Run run) => !run.placeholder && (run.style.wordSpacing ?? 0) != 0,
      );

  factory _FlatText.of(TextSpan span) {
    final StringBuffer buffer = StringBuffer();
    final List<_Run> runs = <_Run>[];
    final List<int> spacedTabs = <int>[];
    int offset = 0;
    void walk(InlineSpan node, TextStyle parent, bool opaque) {
      if (node is TextSpan) {
        final TextStyle style = node.style == null
            ? parent
            : parent.merge(node.style);
        final bool nodeOpaque = opaque || node.runtimeType != TextSpan;
        final String? text = node.text;
        if (text != null && text.isNotEmpty) {
          buffer.write(text);
          runs.add(
            _Run(
              start: offset,
              end: offset + text.length,
              style: style,
              opaque: nodeOpaque,
              placeholder: false,
            ),
          );
          if (!nodeOpaque) {
            for (
              int i = text.indexOf('\t');
              i >= 0;
              i = text.indexOf('\t', i + 1)
            ) {
              spacedTabs.add(offset + i);
            }
          }
          offset += text.length;
        }
        final List<InlineSpan>? children = node.children;
        if (children != null) {
          for (final InlineSpan child in children) {
            walk(child, style, nodeOpaque);
          }
        }
      } else {
        buffer.writeCharCode(PlaceholderSpan.placeholderCodeUnit);
        runs.add(
          _Run(
            start: offset,
            end: offset + 1,
            style: parent,
            opaque: opaque,
            placeholder: true,
          ),
        );
        offset += 1;
      }
    }

    final TextStyle rootSpanStyle = span.style ?? const TextStyle();
    walk(span, rootSpanStyle, false);
    TextStyle rootStyle = rootSpanStyle;
    TextSpan node = span;
    while ((node.text == null || node.text!.isEmpty) &&
        node.children != null &&
        node.children!.length == 1 &&
        node.children!.single is TextSpan) {
      node = node.children!.single as TextSpan;
      if (node.style != null) {
        rootStyle = rootStyle.merge(node.style);
      }
    }
    return _FlatText._(buffer.toString(), runs, rootStyle, spacedTabs);
  }

  final String text;
  final List<_Run> runs;
  final TextStyle rootStyle;

  /// The offsets of the tabs that take a stop, in text order.
  final List<int> spacedTabs;

  /// Whether a run of text sets a word spacing other than zero.
  final bool wordSpaced;

  int _runCursor = 0;

  /// The index of the run holding [offset]; offsets are asked in
  /// nondecreasing order within a line.
  int runIndexAt(int offset) {
    if (_runCursor >= runs.length || runs[_runCursor].start > offset) {
      _runCursor = 0;
    }
    while (runs[_runCursor].end <= offset) {
      _runCursor++;
    }
    return _runCursor;
  }

  /// The first printable ASCII character other than a space in a word-spaced
  /// run of text, or -1.
  late final int firstLetter = () {
    for (final _Run run in runs) {
      if (run.placeholder || (run.style.wordSpacing ?? 0) == 0) {
        continue;
      }
      for (int i = run.start; i < run.end; i++) {
        final int unit = text.codeUnitAt(i);
        if (unit >= 0x21 && unit <= 0x7E) {
          return i;
        }
      }
    }
    return -1;
  }();

  /// The first character other than a space, a tab or a line feed, or -1.
  late final int firstOther = () {
    for (int i = 0; i < text.length; i++) {
      final int unit = text.codeUnitAt(i);
      if (unit != 0x20 && unit != 0x09 && unit != 0x0A) {
        return i;
      }
    }
    return -1;
  }();

  /// Whether the paragraph layout has met a character that is not white space
  /// before [offset], or null when that is not known without a layout.
  bool? visibleBefore(int offset) {
    if (firstLetter >= 0 && firstLetter < offset) {
      return true;
    }
    if (firstOther < 0 || firstOther >= offset) {
      return false;
    }
    return null;
  }
}

final class _LineKey {
  _LineKey(
    this.text,
    this.styles,
    this.textScaler,
    this.textDirection,
    this.insetsLineStart,
  ) : _hash = Object.hash(
        text,
        Object.hashAll(styles),
        textScaler,
        textDirection,
        insetsLineStart,
      );

  /// The measured text: the line up to the character after its last tab,
  /// after any text before the line that its word spacing depends on.
  final String text;

  /// Each run's length, advance style and kind, in order.
  final List<Object?> styles;
  final TextScaler textScaler;
  final TextDirection textDirection;

  /// Whether positions count from the paragraph's start edge, inset
  /// included, or from where the line starts.
  final bool insetsLineStart;
  final int _hash;

  @override
  bool operator ==(Object other) =>
      other is _LineKey &&
      other._hash == _hash &&
      other.text == text &&
      other.textScaler == textScaler &&
      other.textDirection == textDirection &&
      other.insetsLineStart == insetsLineStart &&
      listEquals(other.styles, styles);

  @override
  int get hashCode => _hash;
}

/// Places the tabs of one line at a time, in text order.
final class _LineSolver {
  _LineSolver({
    required this.flat,
    required this.root,
    required this.unit,
    required this.halfCh,
    required this.textScaler,
    required this.textDirection,
    required this.insetsLineStart,
  }) : rootAdvanceStyle = _AdvanceStyle(flat.rootStyle);

  final _FlatText flat;
  final _StyleMetrics root;
  final double unit;
  final double halfCh;
  final TextScaler textScaler;
  final TextDirection textDirection;

  /// Whether the layout insets each line at its start edge
  /// ([codeTabStopsInsetsLineStart]), so a tab's start counts that inset.
  final bool insetsLineStart;
  final _AdvanceStyle rootAdvanceStyle;

  /// The letter spacing of each spaced tab, by its offset.
  final Map<int, double> spacing = <int, double>{};

  /// How far the scan for the last letter or symbol before a line has read,
  /// and where the one it found starts (-1 for none).
  int _letterScan = 0;
  int _lastLetter = -1;

  bool get _ltr => textDirection == TextDirection.ltr;

  /// Places the [tabs] of the line that starts at [lineStart].
  void solve(int lineStart, List<int> tabs) {
    // For each tab, its start from the paragraph's start edge (inset
    // included) or from the line's start, as [insetsLineStart] says, and its
    // advance in the layout without tab stops, as consecutive pairs.
    final List<double> unspaced =
        _arithmeticLine(lineStart, tabs) ?? _measuredLine(lineStart, tabs);
    // How far the text after the previous tab moves once it is spaced.
    double shift = 0;
    for (int i = 0; i < tabs.length; i++) {
      final int tab = tabs[i];
      final double start = unspaced[2 * i];
      final double advance = unspaced[2 * i + 1];
      // The tab's advance without its letter spacing, including any word
      // spacing the text after it gives it.
      final double bare =
          advance - (flat.runs[flat.runIndexAt(tab)].style.letterSpacing ?? 0);
      final ({double stop, double spacing}) placed = codeTabLetterSpacing(
        x: start + shift,
        bare: bare,
        unit: unit,
        halfCh: halfCh,
        lineStartInset: insetsLineStart && tab == lineStart,
      );
      spacing[tab] = placed.spacing;
      shift = placed.stop - (start + advance);
    }
  }

  List<double>? _arithmeticLine(int lineStart, List<int> tabs) {
    if (debugForceMeasuredCodeTabStops) {
      return null;
    }
    final double? glyph = root.monoAdvance;
    if (glyph == null) {
      return null;
    }
    final int last = tabs.last;
    final String text = flat.text;
    for (int i = lineStart; i <= last; i++) {
      final int unit = text.codeUnitAt(i);
      if (unit != 0x09 && (unit < 0x20 || unit > 0x7E)) {
        return null;
      }
    }
    for (int r = flat.runIndexAt(lineStart); r < flat.runs.length; r++) {
      final _Run run = flat.runs[r];
      if (run.start > last) {
        break;
      }
      if (run.opaque ||
          run.placeholder ||
          run.advanceStyle != rootAdvanceStyle) {
        return null;
      }
    }
    final double letterSpacing = flat.rootStyle.letterSpacing ?? 0;
    final double wordSpacing = flat.rootStyle.wordSpacing ?? 0;
    // Whether a character that is not white space came earlier, which a
    // space or tab needs to take word spacing.
    bool visible = false;
    double lastTabWordSpacing = 0;
    if (wordSpacing != 0) {
      // In a right-to-left paragraph a tab is a run of its own at the
      // paragraph's level, and the layout gives word spacing only within a
      // run, which the arithmetic does not follow.
      if (!_ltr) {
        return null;
      }
      final bool? before = flat.visibleBefore(lineStart);
      final double? after = _wordSpacingAfter(last);
      if (before == null || after == null) {
        return null;
      }
      visible = before;
      lastTabWordSpacing = after;
    }
    final List<double> unspaced = <double>[];
    // A line the layout insets starts half its first character's letter
    // spacing in.
    double x = insetsLineStart ? letterSpacing / 2 : 0;
    int next = 0;
    for (int i = lineStart; i <= last; i++) {
      final int unit = text.codeUnitAt(i);
      final bool space = unit == 0x20 || unit == 0x09;
      double advance = (unit == 0x09 ? root.tabAdvance : glyph) + letterSpacing;
      if (space && visible) {
        if (i == last) {
          advance += lastTabWordSpacing;
        } else {
          final int after = text.codeUnitAt(i + 1);
          if (after != 0x20 && after != 0x09) {
            advance += wordSpacing;
          }
        }
      }
      visible = visible || !space;
      if (next < tabs.length && tabs[next] == i) {
        unspaced
          ..add(x)
          ..add(advance);
        next++;
      }
      x += advance;
    }
    debugCodeTabStopArithmeticLineCount++;
    return unspaced;
  }

  /// The word spacing the character after the tab at [tab] gives it, or null
  /// when that is not known without a layout.
  double? _wordSpacingAfter(int tab) {
    final String text = flat.text;
    final int after = tab + 1;
    if (after >= text.length) {
      return 0;
    }
    final _Run run = flat.runs[flat.runIndexAt(after)];
    if (run.placeholder) {
      return null;
    }
    final double wordSpacing = run.style.wordSpacing ?? 0;
    final int unit = text.codeUnitAt(after);
    if (wordSpacing == 0 || unit == 0x20 || unit == 0x09 || unit == 0x0A) {
      return 0;
    }
    return unit >= 0x21 && unit <= 0x7E ? wordSpacing : null;
  }

  /// Where the measured text for the line at [lineStart] starts: at the last
  /// character of [_contextCharacterStart] in a word-spaced run before the
  /// line, after which the word
  /// spacing of the line depends only on its own text; at the line when no
  /// character but a space, a tab or a line feed comes before it; and at the
  /// paragraph's start otherwise.
  int _contextStart(int lineStart) {
    if (!flat.wordSpaced || lineStart == 0) {
      return lineStart;
    }
    final String text = flat.text;
    if (_letterScan < lineStart) {
      for (int r = flat.runIndexAt(_letterScan); r < flat.runs.length; r++) {
        final _Run run = flat.runs[r];
        if (run.start >= lineStart) {
          break;
        }
        if (run.placeholder || (run.style.wordSpacing ?? 0) == 0) {
          continue;
        }
        final int from = run.start > _letterScan ? run.start : _letterScan;
        final int to = run.end < lineStart ? run.end : lineStart;
        for (int i = to - 1; i >= from; i--) {
          final int letter = _contextCharacterStart(text, i, from);
          if (letter >= 0) {
            _lastLetter = letter;
            break;
          }
        }
      }
      _letterScan = lineStart;
    }
    if (_lastLetter >= 0) {
      return _lastLetter;
    }
    final int other = flat.firstOther;
    return other < 0 || other >= lineStart ? lineStart : 0;
  }

  List<double> _measuredLine(int lineStart, List<int> tabs) {
    final String text = flat.text;
    final int last = tabs.last;
    // The character after the last tab decides the word spacing and any
    // kerning the tab takes.
    int end = last + 1;
    if (end < text.length) {
      end += _isHighSurrogate(text.codeUnitAt(end)) && end + 1 < text.length
          ? 2
          : 1;
    }
    final int start = _contextStart(lineStart);
    final _Measure measure = _Measure(flat, start, end)..addRuns();
    final _LineKey key = _LineKey(
      text.substring(start, end),
      measure.styles,
      textScaler,
      textDirection,
      insetsLineStart,
    );
    final List<double>? cached = _lineMeasures.remove(key);
    if (cached != null) {
      _lineMeasures[key] = cached;
      return cached;
    }
    final TextPainter painter = measure.layout(textScaler, textDirection);
    // The measured text lays out aligned to the left, which insets each
    // line. A line the layout insets counts from 0, inset included; any
    // other left-to-right line from the left of its leftmost box, and a
    // right-to-left one from the right of its rightmost box.
    double edge = 0;
    if (!insetsLineStart) {
      final int lineEnd =
          last + 1 < end && _isLineBreak(text.codeUnitAt(last + 1))
          ? last + 1
          : end;
      edge = _ltr ? double.infinity : 0;
      for (final TextBox box in painter.getBoxesForSelection(
        TextSelection(
          baseOffset: lineStart - start,
          extentOffset: lineEnd - start,
        ),
      )) {
        edge = _ltr
            ? (box.left < edge ? box.left : edge)
            : (box.right > edge ? box.right : edge);
      }
      if (!edge.isFinite) {
        edge = 0;
      }
    }
    final List<double> unspaced = <double>[];
    for (final int tab in tabs) {
      final List<TextBox> boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: tab - start, extentOffset: tab - start + 1),
      );
      final TextBox box = boxes.isEmpty
          ? TextBox.fromLTRBD(0, 0, 0, 0, textDirection)
          : boxes.first;
      unspaced
        ..add(_ltr ? box.left - edge : edge - box.right)
        ..add(box.right - box.left);
    }
    painter.dispose();
    debugCodeTabStopLineLayoutCount++;
    debugCodeTabStopMeasuredCodeUnits += end - start;
    if (_lineMeasures.length >= _maxLineMeasures) {
      _lineMeasures.remove(_lineMeasures.keys.first);
    }
    _lineMeasures[key] = unspaced;
    return unspaced;
  }
}

/// The unspaced span of a slice of the text, built for one measuring layout,
/// with each tab its own leaf as it is once spaced.
final class _Measure {
  _Measure(this.flat, this.start, this.end);

  final _FlatText flat;
  final int start;
  final int end;
  final List<InlineSpan> children = <InlineSpan>[];

  /// Each run's length, advance style and kind, in order.
  final List<Object?> styles = <Object?>[];

  void addRuns() {
    final String text = flat.text;
    for (int r = flat.runIndexAt(start); r < flat.runs.length; r++) {
      final _Run run = flat.runs[r];
      if (run.start >= end) {
        break;
      }
      final int from = run.start < start ? start : run.start;
      final int to = run.end > end ? end : run.end;
      styles
        ..add(to - from)
        ..add(run.advanceStyle)
        ..add(
          run.placeholder
              ? 2
              : run.opaque
              ? 1
              : 0,
        );
      if (run.placeholder) {
        // An inline widget's width is not known before layout, so it stands
        // as a character with no advance that takes no word spacing.
        children.add(
          TextSpan(
            text: '​',
            style: run.style.copyWith(letterSpacing: 0, wordSpacing: 0),
          ),
        );
        continue;
      }
      if (run.opaque) {
        children.add(
          TextSpan(text: text.substring(from, to), style: run.style),
        );
        continue;
      }
      final TextSpan node = TextSpan(
        style: run.style,
        children: <InlineSpan>[],
      );
      int piece = from;
      for (int i = from; i < to; i++) {
        if (text.codeUnitAt(i) == 0x09) {
          if (i > piece) {
            node.children!.add(TextSpan(text: text.substring(piece, i)));
          }
          node.children!.add(const TextSpan(text: '\t'));
          piece = i + 1;
        }
      }
      if (to > piece) {
        node.children!.add(TextSpan(text: text.substring(piece, to)));
      }
      children.add(node);
    }
  }

  TextPainter layout(TextScaler textScaler, TextDirection textDirection) =>
      TextPainter(
        text: TextSpan(style: flat.rootStyle, children: children),
        textDirection: textDirection,
        textAlign: TextAlign.left,
        textScaler: textScaler,
      )..layout();
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

/// Rebuilds a span with each spaced tab as its own leaf.
final class _SpacedSpanBuilder {
  _SpacedSpanBuilder(this.spacing);

  final Map<int, double> spacing;
  int _offset = 0;

  InlineSpan build(InlineSpan span) {
    if (span is! TextSpan || span.runtimeType != TextSpan) {
      _offset += _plainLength(span);
      return span;
    }
    final String? text = span.text;
    final int start = _offset;
    _offset += text?.length ?? 0;
    final List<InlineSpan>? children = span.children;
    List<InlineSpan>? builtChildren;
    if (children != null) {
      bool changed = false;
      final List<InlineSpan> built = <InlineSpan>[];
      for (final InlineSpan child in children) {
        final InlineSpan next = build(child);
        changed = changed || !identical(next, child);
        built.add(next);
      }
      builtChildren = changed ? built : children;
    }
    final bool splits = text != null && text.contains('\t');
    if (!splits) {
      if (identical(builtChildren, children)) {
        return span;
      }
      return _copy(span, text: text, children: builtChildren);
    }
    final List<InlineSpan> pieces = <InlineSpan>[];
    int pieceStart = 0;
    void addPiece(String piece, {TextStyle? style}) {
      final bool first = pieces.isEmpty;
      pieces.add(
        TextSpan(
          text: piece,
          style: style,
          recognizer: span.recognizer,
          mouseCursor: span.mouseCursor,
          onEnter: span.onEnter,
          onExit: span.onExit,
          semanticsLabel: span.semanticsLabel == null
              ? null
              : first
              ? span.semanticsLabel
              : '',
          semanticsIdentifier: first ? span.semanticsIdentifier : null,
          locale: span.locale,
          spellOut: span.spellOut,
        ),
      );
    }

    for (int i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) != 0x09) {
        continue;
      }
      if (i > pieceStart) {
        addPiece(text.substring(pieceStart, i));
      }
      addPiece('\t', style: TextStyle(letterSpacing: spacing[start + i]));
      pieceStart = i + 1;
    }
    if (pieceStart < text.length) {
      addPiece(text.substring(pieceStart));
    }
    return _copy(
      span,
      text: null,
      children: <InlineSpan>[...pieces, ...?builtChildren],
    );
  }

  static TextSpan _copy(
    TextSpan span, {
    required String? text,
    required List<InlineSpan>? children,
  }) => TextSpan(
    text: text,
    children: children,
    style: span.style,
    recognizer: span.recognizer,
    mouseCursor: span.mouseCursor,
    onEnter: span.onEnter,
    onExit: span.onExit,
    semanticsLabel: text == null ? null : span.semanticsLabel,
    semanticsIdentifier: text == null ? null : span.semanticsIdentifier,
    locale: span.locale,
    spellOut: span.spellOut,
  );

  static int _plainLength(InlineSpan span) {
    if (span is! TextSpan) {
      return 1;
    }
    int length = span.text?.length ?? 0;
    final List<InlineSpan>? children = span.children;
    if (children != null) {
      for (final InlineSpan child in children) {
        length += _plainLength(child);
      }
    }
    return length;
  }
}
