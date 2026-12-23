import 'dart:math' as math;
import 'dart:typed_data' show Int32List;
import 'dart:ui'
    as ui
    show BoxHeightStyle, BoxWidthStyle, GlyphInfo, LineMetrics, TextBox;

import 'package:flutter/foundation.dart'
    show
        clampDouble,
        immutable,
        listEquals,
        precisionErrorTolerance,
        visibleForTesting;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show CharacterBoundary;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode_bidi.dart'
    show
        bidiClassAL,
        bidiClassL,
        bidiClassOf,
        bidiClassR,
        firstStrongDirection,
        neutralContextDirection,
        neutralContextEuropeanNumber;

import 'code_tab_stops.dart'
    show
        codeTabStopsMinIntrinsicWidth,
        layoutCodeTabStopsText,
        layoutInlineCodeTabs;
import 'float_flow.dart'
    show
        FloatBand,
        FloatExclusion,
        FloatExclusions,
        floatFitsAt,
        floatMarginWidthOf,
        floatedCountOf,
        maxFloatsPerFlow,
        nextBandFor,
        placeFloat;
import 'inline_controls.dart' show InlineRunTables;

/// Package-internal text-layout seam exposing unshifted paragraph geometry
/// queries, a mirrored layout of a recoloured span that paints and reports
/// boxes, and shared placeholder coordinates across paragraph render objects.
abstract interface class MarkdownTextLayout {
  /// Returns the unshifted text boxes covering UTF-16 range `[start, end)`.
  List<ui.TextBox> boxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  });

  /// Returns the unshifted [TextPosition] closest to [offset].
  TextPosition positionForOffset(Offset offset);

  /// Returns the closest [ui.GlyphInfo] to unshifted [offset], or `null` when
  /// the paragraph holds no glyphs.
  ui.GlyphInfo? glyphAt(Offset offset);

  /// Returns the unshifted top-left caret offset for [position].
  Offset caretOffset(TextPosition position, [Rect caretPrototype = Rect.zero]);

  /// Returns the full caret height at [position].
  double caretHeight(TextPosition position);

  /// Per-line layout metrics for the laid-out paragraph.
  List<ui.LineMetrics> get lineMetrics;

  /// Logical-order placeholder boxes after RTL placeholder permutation.
  List<ui.TextBox> get placeholderBoxes;

  /// UTF-16 code-unit length of the laid-out paragraph text (including
  /// `U+FFFC` placeholders).
  int get textLength;

  /// Active [TextScaler] applied when laying out the paragraph.
  TextScaler get textScaler;

  /// Resolved paragraph [TextDirection].
  TextDirection get textDirection;

  /// Lays out [span] with the exact layout configuration of this paragraph
  /// and returns the laid-out copy, which paints and reports boxes.
  ///
  /// The caller builds [span] from the text this paragraph paints, so it has
  /// the same text and the same metric-affecting styles and differs only in
  /// its paint colours; its boxes are then this paragraph's unshifted boxes.
  /// The seam keeps one mirror: the copy is valid until the next [mirror] or
  /// [releaseMirror] call, and a repeated call with the identical [span] and
  /// an unchanged layout returns it without laying it out again.
  MarkdownMirroredText mirror(InlineSpan span);

  /// Disposes the painter of the last [mirror], if any; the next [mirror]
  /// allocates a new one.
  void releaseMirror();
}

/// A laid-out copy of a paragraph's text in other colours, returned by
/// [MarkdownTextLayout.mirror].
///
/// A paragraph laid out in one painter has one copy; a paragraph laid out in
/// bands ([BandedTextLayout]) has one copy per band, each drawn at its band's
/// place and cut at the bottom of the band's last line.
final class MarkdownMirroredText {
  MarkdownMirroredText._(TextPainter painter)
    : _bands = <_MirrorBand>[_MirrorBand(painter, Offset.zero, null)],
      _boxes = null;

  MarkdownMirroredText._banded(this._bands, this._boxes);

  final List<_MirrorBand> _bands;
  final List<ui.TextBox> Function(
    int start,
    int end,
    ui.BoxHeightStyle boxHeightStyle,
    ui.BoxWidthStyle boxWidthStyle,
  )?
  _boxes;

  /// Paints the copy onto [canvas] with its top-left corner at [offset].
  void paint(Canvas canvas, Offset offset) {
    for (final _MirrorBand band in _bands) {
      final double? bottom = band.clipBottom;
      if (bottom == null) {
        band.painter.paint(canvas, offset + band.origin);
        continue;
      }
      canvas
        ..save()
        ..clipRect(
          Rect.fromLTRB(
            -_unboundedClipExtent,
            -_unboundedClipExtent,
            _unboundedClipExtent,
            offset.dy + bottom,
          ),
        );
      band.painter.paint(canvas, offset + band.origin);
      canvas.restore();
    }
  }

  /// Whether every painter behind the copy has been disposed, which
  /// [MarkdownTextLayout.releaseMirror] does.
  @visibleForTesting
  bool get debugDisposed =>
      _bands.every((_MirrorBand band) => band.painter.debugDisposed);

  /// The number of painters behind the copy: one per band.
  @visibleForTesting
  int get debugBandCount => _bands.length;

  /// The copy of band [index] alone, drawn at its band's place with no cut:
  /// the paragraph that paints its bands one by one clips it to the band.
  MarkdownMirroredText band(int index) =>
      MarkdownMirroredText._banded(<_MirrorBand>[
        _MirrorBand(_bands[index].painter, _bands[index].origin, null),
      ], _boxes);

  /// The copy's boxes covering UTF-16 range `[start, end)`.
  List<ui.TextBox> boxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) =>
      _boxes?.call(start, end, boxHeightStyle, boxWidthStyle) ??
      _bands.single.painter.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      );
}

/// A clip extent past any painted text, for a clip that cuts one edge only.
const double _unboundedClipExtent = 1e9;

/// One painter of a [MarkdownMirroredText], drawn at [origin] and cut below
/// [clipBottom] when that is not `null`.
final class _MirrorBand {
  const _MirrorBand(this.painter, this.origin, this.clipBottom);

  final TextPainter painter;
  final Offset origin;
  final double? clipBottom;
}

/// The width [paragraph] lays its text out at under a box width of
/// [maxWidth]: [maxWidth] when the text wraps or ends in an ellipsis, and no
/// limit otherwise.
double paragraphLayoutMaxWidth(RenderParagraph paragraph, double maxWidth) =>
    paragraph.softWrap || paragraph.overflow == TextOverflow.ellipsis
    ? maxWidth
    : double.infinity;

/// The layout inputs a paragraph gives every painter that lays out a copy of
/// its text: its alignment, direction, text scaler, maximum lines, ellipsis,
/// locale, strut, width basis and height behaviour.
///
/// A [RenderParagraph] gives them through [ParagraphLayoutInputs.of]; a
/// paragraph render object that lays its text out in painters of its own
/// gives them directly.
@immutable
final class ParagraphLayoutInputs {
  /// Creates the layout inputs of a paragraph.
  const ParagraphLayoutInputs({
    required this.textDirection,
    this.textAlign = TextAlign.start,
    this.textScaler = TextScaler.noScaling,
    this.maxLines,
    this.ellipsis,
    this.locale,
    this.strutStyle,
    this.textWidthBasis = TextWidthBasis.parent,
    this.textHeightBehavior,
  });

  /// The layout inputs of [paragraph], whose ellipsis is `U+2026` when it
  /// ends an overflowing text with one.
  ParagraphLayoutInputs.of(RenderParagraph paragraph)
    : textAlign = paragraph.textAlign,
      textDirection = paragraph.textDirection,
      textScaler = paragraph.textScaler,
      maxLines = paragraph.maxLines,
      ellipsis = paragraph.overflow == TextOverflow.ellipsis ? '\u2026' : null,
      locale = paragraph.locale,
      strutStyle = paragraph.strutStyle,
      textWidthBasis = paragraph.textWidthBasis,
      textHeightBehavior = paragraph.textHeightBehavior;

  /// How the lines align.
  final TextAlign textAlign;

  /// The paragraph's direction.
  final TextDirection textDirection;

  /// The text scaler.
  final TextScaler textScaler;

  /// The most lines laid out, or `null` for no limit.
  final int? maxLines;

  /// The string that ends a text cut at [maxLines], or `null` for none.
  final String? ellipsis;

  /// The locale that selects region-specific glyphs.
  final Locale? locale;

  /// The strut, or `null` for none.
  final StrutStyle? strutStyle;

  /// How the paragraph's width is measured.
  final TextWidthBasis textWidthBasis;

  /// How the first line's ascent and the last line's descent are applied.
  final TextHeightBehavior? textHeightBehavior;

  @override
  bool operator ==(Object other) =>
      other is ParagraphLayoutInputs &&
      other.textAlign == textAlign &&
      other.textDirection == textDirection &&
      other.textScaler == textScaler &&
      other.maxLines == maxLines &&
      other.ellipsis == ellipsis &&
      other.locale == locale &&
      other.strutStyle == strutStyle &&
      other.textWidthBasis == textWidthBasis &&
      other.textHeightBehavior == textHeightBehavior;

  @override
  int get hashCode => Object.hash(
    textAlign,
    textDirection,
    textScaler,
    maxLines,
    ellipsis,
    locale,
    strutStyle,
    textWidthBasis,
    textHeightBehavior,
  );
}

/// Gives [painter] the layout [inputs] of a paragraph, and [dimensions] as
/// its placeholder dimensions when they are not `null`.
///
/// The one owner of a paragraph's layout inputs for every painter that lays
/// out a copy of its text. The caller sets [painter]'s text first, since the
/// placeholder dimensions are checked against it, and lays it out after; a
/// [RenderParagraph] passes [ParagraphLayoutInputs.of] itself and lays out
/// with [paragraphLayoutMaxWidth] as the width rule.
void configureParagraphPainter(
  TextPainter painter,
  ParagraphLayoutInputs inputs, {
  required List<PlaceholderDimensions>? dimensions,
}) {
  painter
    ..textAlign = inputs.textAlign
    ..textDirection = inputs.textDirection
    ..textScaler = inputs.textScaler
    ..maxLines = inputs.maxLines
    ..ellipsis = inputs.ellipsis
    ..locale = inputs.locale
    ..strutStyle = inputs.strutStyle
    ..textWidthBasis = inputs.textWidthBasis
    ..textHeightBehavior = inputs.textHeightBehavior;
  if (dimensions != null) {
    painter.setPlaceholderDimensions(dimensions);
  }
}

/// [MarkdownTextLayout] backed directly by a [TextPainter].
final class TextPainterLayout implements MarkdownTextLayout {
  /// Creates a [TextPainterLayout] backed by the given [TextPainter].
  TextPainterLayout({
    required this._textPainter,
    required this._minWidth,
    required this._maxWidth,
    required this._codeTabStops,
    required this._textLength,
    required this._layoutVersion,
    this._ensureLaidOut,
    this._placeholderDimensions,
  });

  final TextPainter _textPainter;
  final double Function() _minWidth;
  final double Function() _maxWidth;
  final bool Function() _codeTabStops;
  final int Function() _textLength;
  final int Function() _layoutVersion;
  final void Function()? _ensureLaidOut;
  final List<PlaceholderDimensions>? Function()? _placeholderDimensions;

  TextPainter? _mirrorSpanPainter;
  InlineSpan? _mirrorSpan;
  int _mirrorVersion = -1;

  void _prepare() {
    _ensureLaidOut?.call();
  }

  @override
  List<ui.TextBox> boxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    _prepare();
    return _textPainter.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
      boxHeightStyle: boxHeightStyle,
      boxWidthStyle: boxWidthStyle,
    );
  }

  @override
  TextPosition positionForOffset(Offset offset) {
    _prepare();
    return _textPainter.getPositionForOffset(offset);
  }

  @override
  ui.GlyphInfo? glyphAt(Offset offset) {
    _prepare();
    return _textPainter.getClosestGlyphForOffset(offset);
  }

  @override
  Offset caretOffset(TextPosition position, [Rect caretPrototype = Rect.zero]) {
    _prepare();
    return _textPainter.getOffsetForCaret(position, caretPrototype);
  }

  @override
  double caretHeight(TextPosition position) {
    _prepare();
    return _textPainter.getFullHeightForCaret(position, Rect.zero);
  }

  @override
  List<ui.LineMetrics> get lineMetrics {
    _prepare();
    return _textPainter.computeLineMetrics();
  }

  @override
  List<ui.TextBox> get placeholderBoxes {
    _prepare();
    return _textPainter.inlinePlaceholderBoxes ?? const <ui.TextBox>[];
  }

  @override
  int get textLength => _textLength();

  @override
  TextScaler get textScaler => _textPainter.textScaler;

  @override
  TextDirection get textDirection => _textPainter.textDirection!;

  /// Whether the painter of the last [mirror] is held.
  bool get hasMirrorPainter => _mirrorSpanPainter != null;

  @override
  MarkdownMirroredText mirror(InlineSpan span) {
    _prepare();
    final int version = _layoutVersion();
    TextPainter? painter = _mirrorSpanPainter;
    if (painter == null ||
        _mirrorVersion != version ||
        !identical(_mirrorSpan, span)) {
      painter ??= _mirrorSpanPainter = TextPainter();
      painter
        ..text = span
        ..textAlign = _textPainter.textAlign
        ..textDirection = _textPainter.textDirection
        ..textScaler = _textPainter.textScaler
        ..maxLines = _textPainter.maxLines
        ..ellipsis = _textPainter.ellipsis
        ..locale = _textPainter.locale
        ..strutStyle = _textPainter.strutStyle
        ..textWidthBasis = _textPainter.textWidthBasis
        ..textHeightBehavior = _textPainter.textHeightBehavior;
      final List<PlaceholderDimensions>? dims = _placeholderDimensions?.call();
      if (dims != null) {
        painter.setPlaceholderDimensions(dims);
      }
      final double minW = _minWidth();
      final double maxW = _maxWidth();
      if (_codeTabStops()) {
        layoutCodeTabStopsText(painter, minWidth: minW, maxWidth: maxW);
      } else {
        painter.layout(minWidth: minW, maxWidth: maxW);
      }
      _mirrorSpan = span;
      _mirrorVersion = version;
    }
    return MarkdownMirroredText._(painter);
  }

  @override
  void releaseMirror() {
    _mirrorSpanPainter?.dispose();
    _mirrorSpanPainter = null;
    _mirrorSpan = null;
    _mirrorVersion = -1;
  }

  /// Releases any lazily allocated mirror [TextPainter].
  void dispose() => releaseMirror();
}

/// A floated image of a paragraph laid out in bands: the layout offset of
/// its anchor (the U+FFFC its placeholder takes in the paragraph's text),
/// the side it floats to and the size of its image.
@immutable
final class FlowFloat {
  /// Creates a float anchored at [anchor].
  const FlowFloat({
    required this.anchor,
    required this.side,
    required this.imageSize,
  });

  /// The layout offset of the float's placeholder.
  final int anchor;

  /// The edge the float sits against, the same in either direction.
  final MarkdownFloatSide side;

  /// The size the image is drawn at.
  final Size imageSize;

  @override
  bool operator ==(Object other) =>
      other is FlowFloat &&
      other.anchor == anchor &&
      other.side == side &&
      other.imageSize == imageSize;

  @override
  int get hashCode => Object.hash(anchor, side, imageSize);
}

/// What a paragraph laid out in bands gives its [BandedTextLayout].
@immutable
final class BandedTextInput {
  /// Creates the input of one layout.
  const BandedTextInput({
    required this.text,
    required this.paragraph,
    required this.contentWidth,
    this.tables = InlineRunTables.empty,
    this.placeholderDimensions = const <PlaceholderDimensions>[],
    this.floats = const <FlowFloat>[],
    this.floatGap = 0,
    this.exclusions = FloatExclusions.none,
    this.minWidth = 0,
  });

  /// The paragraph's span tree. Its text is the paragraph's layout text, as
  /// [InlineRunTables] counts it: each placeholder, a float's included, is
  /// one U+FFFC.
  final InlineSpan text;

  /// The run's tables; [InlineRunTables.codeTabOffsets] are the tabs the
  /// code-tab pass spaces.
  final InlineRunTables tables;

  /// The dimensions of each placeholder of [text] that is not a float, in
  /// text order.
  final List<PlaceholderDimensions> placeholderDimensions;

  /// The floated images, by ascending anchor. The first [maxFloatsPerFlow]
  /// are placed as floats ([floatedCountOf]) and the rest are drawn as
  /// inline images on the baseline.
  final List<FlowFloat> floats;

  /// The gap a float's margin box adds on its text side
  /// (`MarkdownBlockMetrics.floatGap`).
  final double floatGap;

  /// The floats placed before the paragraph in its flow, in its content
  /// coordinates.
  final FloatExclusions exclusions;

  /// The width of the paragraph's content box.
  final double contentWidth;

  /// The least width a paragraph with no float and no exclusion crossing it
  /// is laid out at.
  final double minWidth;

  /// The paragraph's layout inputs, given to every painter.
  final ParagraphLayoutInputs paragraph;
}

/// One band of a paragraph laid out in bands: a painter holding the text
/// from [start] to the paragraph's end, of which the lines from [start] to
/// [end] are kept, drawn with its top-left corner at [origin].
final class TextBand {
  TextBand._({
    required this.painter,
    required this.start,
    required this.end,
    required this.origin,
    required this.keptRect,
    required this.lineCount,
    required this.painterText,
    required this.mark,
    required this.layoutMinWidth,
    required this.layoutWidth,
    required this.tabOrigin,
    required this.firstDrawnPlaceholder,
    required this._anchors,
    required this._firstAnchor,
  });

  /// The band's painter, laid out at [layoutWidth].
  final TextPainter painter;

  /// The layout offset where the band's text starts.
  final int start;

  /// The layout offset where the band's kept lines end.
  final int end;

  /// Where the painter's top-left corner is drawn in the paragraph.
  final Offset origin;

  /// The band's kept lines, in the paragraph's coordinates: the band's width
  /// between the floats, and its kept lines' height.
  final Rect keptRect;

  /// The number of kept lines.
  final int lineCount;

  /// The painter's text: the context mark, then the paragraph's text from
  /// [start] without the float anchors.
  final String painterText;

  /// The code unit before the band's text in [painterText]: a bidi context
  /// mark, or nothing in a band that starts the paragraph
  /// or opens with an inline box wider than the content box.
  final String mark;

  /// The least width the painter is laid out at.
  final double layoutMinWidth;

  /// The width the painter is laid out at.
  final double layoutWidth;

  /// How far the band's lines start from the paragraph's starting content
  /// edge, which the code-tab pass measures stops from.
  final double tabOrigin;

  /// The index, among the placeholders the paragraph draws in its text, of
  /// the band's first placeholder.
  final int firstDrawnPlaceholder;

  final List<int> _anchors;
  final int _firstAnchor;

  /// The offset in [painterText] of the layout offset [offset], which is
  /// not before [start]. A float anchor and the offset after it map to the
  /// same place.
  int painterOffsetOf(int offset) =>
      _painterOffsetOf(offset, start, mark.length, _anchors, _firstAnchor);

  /// The layout offset of [painterOffset], an offset in [painterText]: the
  /// one before any float anchors that stand there.
  int layoutOffsetOf(int painterOffset) => _layoutOffsetOf(
    painterOffset,
    start,
    mark.length,
    _anchors,
    _firstAnchor,
  );

  /// The layout offset of the code unit at [painterOffset] in
  /// [painterText], after any float anchors that stand before it.
  int layoutOffsetOfUnit(int painterOffset) =>
      layoutOffsetOf(painterOffset + 1) - 1;
}

/// The offset, in the painter of a band that starts at layout offset
/// [start] after [markLength] mark units, of the layout offset [offset];
/// [firstAnchor] is the index of the band's first anchor in [anchors].
int _painterOffsetOf(
  int offset,
  int start,
  int markLength,
  List<int> anchors,
  int firstAnchor,
) => markLength + offset - start - (_lowerBound(anchors, offset) - firstAnchor);

/// The layout offset of [painterOffset] in the painter of a band that
/// starts at layout offset [start] after [markLength] mark units: the one
/// before any float anchors that stand there.
int _layoutOffsetOf(
  int painterOffset,
  int start,
  int markLength,
  List<int> anchors,
  int firstAnchor,
) {
  int offset = start + math.max(0, painterOffset - markLength);
  for (int i = firstAnchor; i < anchors.length; i++) {
    if (anchors[i] >= offset) {
      break;
    }
    offset++;
  }
  return offset;
}

/// The index of the first value of the ascending [values] that is not less
/// than [value].
int _lowerBound(List<int> values, int value) {
  int low = 0;
  int high = values.length;
  while (low < high) {
    final int mid = (low + high) >> 1;
    if (values[mid] < value) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
}

/// The facts of an input that its layouts share: the text, its
/// placeholders, which of them float and the dimensions of the others.
final class _BandedText {
  _BandedText(BandedTextInput input)
    : root = input.text is TextSpan
          ? input.text as TextSpan
          : TextSpan(children: <InlineSpan>[input.text]),
      text = input.text.toPlainText(includeSemanticsLabels: false) {
    final List<int> placeholders = <int>[];
    int offset = 0;
    input.text.visitChildren((InlineSpan span) {
      if (span is PlaceholderSpan) {
        placeholders.add(offset);
        offset++;
      } else if (span is TextSpan) {
        offset += span.text?.length ?? 0;
      }
      return true;
    });
    final List<FlowFloat> all = input.floats;
    final int floatedCount = floatedCountOf(all.length);
    floated = all.sublist(0, floatedCount);
    anchors = <int>[for (final FlowFloat float in floated) float.anchor];
    int nextFloat = 0;
    int nextAtom = 0;
    for (final int at in placeholders) {
      while (nextFloat < all.length && all[nextFloat].anchor < at) {
        nextFloat++;
      }
      if (nextFloat < all.length && all[nextFloat].anchor == at) {
        if (nextFloat >= floatedCount) {
          // A float past the cap is an inline image on the baseline.
          final Size size = all[nextFloat].imageSize;
          drawn.add(at);
          drawnDimensions.add(
            PlaceholderDimensions(
              size: size,
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              baselineOffset: size.height,
            ),
          );
        }
        continue;
      }
      drawn.add(at);
      drawnDimensions.add(input.placeholderDimensions[nextAtom++]);
    }
    final Int32List? tabs = input.tables.codeTabOffsets;
    codeTabs = tabs == null || tabs.isEmpty ? null : tabs;
  }

  /// The paragraph's span tree as a [TextSpan].
  final TextSpan root;

  /// The paragraph's layout text.
  final String text;

  /// The floats placed as floats.
  late final List<FlowFloat> floated;

  /// The anchors of [floated], ascending; the painters leave them out.
  late final List<int> anchors;

  /// The layout offsets of the placeholders the painters draw.
  final List<int> drawn = <int>[];

  /// The dimensions of the placeholders at [drawn].
  final List<PlaceholderDimensions> drawnDimensions = <PlaceholderDimensions>[];

  /// The tabs the code-tab pass spaces, or `null` for none.
  late final Int32List? codeTabs;

  /// Whether the painters draw some unit of the text from [start] on.
  bool drawsFrom(int start) =>
      text.length - start > anchors.length - _lowerBound(anchors, start);

  /// Whether the layout offset [offset] is a float anchor.
  bool isAnchor(int offset) {
    final int i = _lowerBound(anchors, offset);
    return i < anchors.length && anchors[i] == offset;
  }
}

/// Builds a painter's span: the units of a span tree from [start] to [end]
/// without the placeholders at the ascending [omitted] offsets, preceded by
/// [mark] in the style of the first unit kept. Spans wholly kept are reused.
final class _SpanSlicer {
  _SpanSlicer(this.start, this.end, this.omitted, this.mark);

  final int start;
  final int end;
  final List<int> omitted;
  String? mark;
  int _offset = 0;
  int _omittedIndex = 0;

  static const TextStyle _markStyle = TextStyle(
    letterSpacing: 0,
    wordSpacing: 0,
  );

  static TextSpan slice(
    TextSpan root,
    int start,
    int end,
    List<int> omitted, {
    String? mark,
  }) {
    final InlineSpan? sliced = _SpanSlicer(
      start,
      end,
      omitted,
      mark,
    )._visit(root);
    return switch (sliced) {
      final TextSpan span => span,
      null => const TextSpan(text: ''),
      final InlineSpan span => TextSpan(children: <InlineSpan>[span]),
    };
  }

  bool _isOmitted(int at) {
    while (_omittedIndex < omitted.length && omitted[_omittedIndex] < at) {
      _omittedIndex++;
    }
    return _omittedIndex < omitted.length && omitted[_omittedIndex] == at;
  }

  InlineSpan? _visit(InlineSpan span) {
    if (span is PlaceholderSpan) {
      final int at = _offset++;
      if (at < start || at >= end || _isOmitted(at)) {
        return null;
      }
      final String? m = mark;
      if (m == null) {
        return span;
      }
      mark = null;
      return TextSpan(
        children: <InlineSpan>[
          TextSpan(text: m, style: _markStyle),
          span,
        ],
      );
    }
    if (span is! TextSpan) {
      return null;
    }
    bool changed = false;
    String? kept;
    final String? text = span.text;
    if (text != null) {
      final int spanStart = _offset;
      _offset += text.length;
      final int from = math.max(start, spanStart) - spanStart;
      final int to = math.min(end, spanStart + text.length) - spanStart;
      if (text.isEmpty) {
        kept = text;
      } else if (from < to) {
        kept = from == 0 && to == text.length ? text : text.substring(from, to);
      }
      changed = !identical(kept, text);
    }
    String? markHere;
    if (kept != null && kept.isNotEmpty && mark != null) {
      markHere = mark;
      mark = null;
      changed = true;
    }
    List<InlineSpan>? children;
    final List<InlineSpan>? original = span.children;
    if (original != null) {
      children = <InlineSpan>[];
      for (final InlineSpan child in original) {
        final InlineSpan? result = _visit(child);
        if (!identical(result, child)) {
          changed = true;
        }
        if (result != null) {
          children.add(result);
        }
      }
    }
    if (!changed) {
      return span;
    }
    if ((kept == null || kept.isEmpty) && (children?.isEmpty ?? true)) {
      return null;
    }
    if (markHere != null) {
      return TextSpan(
        style: span.style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        onEnter: span.onEnter,
        onExit: span.onExit,
        locale: span.locale,
        spellOut: span.spellOut,
        children: <InlineSpan>[
          TextSpan(text: markHere, style: _markStyle),
          TextSpan(
            text: kept,
            recognizer: span.recognizer,
            mouseCursor: span.mouseCursor,
            onEnter: span.onEnter,
            onExit: span.onExit,
            locale: span.locale,
            spellOut: span.spellOut,
          ),
          ...?children,
        ],
      );
    }
    return TextSpan(
      text: kept,
      style: span.style,
      recognizer: span.recognizer,
      mouseCursor: span.mouseCursor,
      onEnter: span.onEnter,
      onExit: span.onExit,
      semanticsLabel: identical(kept, text) ? span.semanticsLabel : null,
      locale: span.locale,
      spellOut: span.spellOut,
      children: children,
    );
  }
}

/// Whether the first unit [text] draws from layout offset [start] is an
/// inline box wider than [width].
bool _opensWithBoxWiderThan(_BandedText text, int start, double width) {
  int first = start;
  while (first < text.text.length && text.isAnchor(first)) {
    first++;
  }
  final int k = _lowerBound(text.drawn, first);
  return k < text.drawn.length &&
      text.drawn[k] == first &&
      text.drawnDimensions[k].size.width > width + 0.5;
}

/// The zero-width mark that gives a band starting at [start] the bidi
/// context of the text before it: LRM, RLM or ALM for the class of the
/// nearest strong character before [start], or the paragraph's own
/// direction when none comes before it.
String _contextMarkAt(String text, int start, TextDirection direction) {
  for (int i = start - 1; i >= 0; i--) {
    int codePoint = text.codeUnitAt(i);
    if (codePoint >= 0xDC00 && codePoint <= 0xDFFF && i > 0) {
      final int high = text.codeUnitAt(i - 1);
      if (high >= 0xD800 && high <= 0xDBFF) {
        codePoint = 0x10000 + ((high - 0xD800) << 10) + (codePoint - 0xDC00);
        i--;
      }
    }
    final int bidiClass = bidiClassOf(codePoint);
    if (bidiClass == bidiClassL) {
      return '\u200E';
    }
    if (bidiClass == bidiClassR) {
      return '\u200F';
    }
    if (bidiClass == bidiClassAL) {
      return '\u061C';
    }
  }
  return direction == TextDirection.ltr ? '\u200E' : '\u200F';
}

bool _isHardLineBreak(int codeUnit) =>
    (codeUnit >= 0x0A && codeUnit <= 0x0D) ||
    codeUnit == 0x85 ||
    codeUnit == 0x2028 ||
    codeUnit == 0x2029;

/// Whether a line that ends with [codeUnit] ends at white space, a break
/// the text allows.
bool _isBreakSpace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x1680 ||
    (codeUnit >= 0x2000 && codeUnit <= 0x200B && codeUnit != 0x2007) ||
    codeUnit == 0x205F ||
    codeUnit == 0x3000 ||
    _isHardLineBreak(codeUnit);

/// The offset in [text] where each of [painter]'s [lineCount] lines starts.
List<int> _lineStartsOf(TextPainter painter, String text, int lineCount) {
  final List<int> starts = List<int>.filled(lineCount, 0);
  int start = 0;
  for (int i = 0; i < lineCount; i++) {
    starts[i] = start;
    if (i == lineCount - 1) {
      break;
    }
    // A line's range ends before the line break that ends it.
    int next = painter.getLineBoundary(TextPosition(offset: start)).end;
    if (next < text.length) {
      final int unit = text.codeUnitAt(next);
      if (unit == 0x0D &&
          next + 1 < text.length &&
          text.codeUnitAt(next + 1) == 0x0A) {
        next += 2;
      } else if (_isHardLineBreak(unit)) {
        next++;
      }
    }
    start = math.min(text.length, math.max(next, start + 1));
  }
  return starts;
}

ui.TextBox _shiftBox(ui.TextBox box, Offset offset) => ui.TextBox.fromLTRBD(
  box.left + offset.dx,
  box.top + offset.dy,
  box.right + offset.dx,
  box.bottom + offset.dy,
  box.direction,
);

/// One layout of a paragraph in bands.
final class _BandRun {
  _BandRun(this.bands, this.floats, this.size);

  final List<TextBand> bands;
  final List<FloatExclusion> floats;
  final Size size;
  int bandLayouts = 0;
  int probes = 0;
  int floatPlacements = 0;

  void dispose() {
    for (final TextBand band in bands) {
      band.painter.dispose();
    }
  }
}

/// [MarkdownTextLayout] of a paragraph laid out in bands beside floats: the
/// layout of a paragraph that holds a floated image or that floats placed
/// before it reach, and of a run whose inline-code tabs take stops.
///
/// **Text.** The layout text is the span tree's text, each float's U+FFFC
/// kept, and every answer of the seam is in its offsets. A band's painter
/// leaves the float anchors out, so a float adds no break opportunity, and a
/// band that does not start the paragraph starts with a zero-width bidi
/// context mark (LRM, RLM or ALM, by the class of the nearest strong
/// character before the band). A band that opens with an inline box wider
/// than the content box takes no mark: the paragraph layout breaks before
/// an inline box, so the box stands alone on the band's first line and a
/// mark would hold a line of its own. The mark gives the band's
/// first characters the strong context the text before them gave, so rules
/// W2, W7 and N1/N2 of the bidi algorithm resolve them as in the unsplit
/// paragraph. It carries one character's class only: European-number
/// separator context (rules W4 and W6, a separator between two numbers) does
/// not cross a band cut. The marks and the omitted anchors are internal to
/// the bands and never reach the layout offsets [InlineRunTables] counts.
///
/// **Layout.** With no float and no exclusion reaching the paragraph, the
/// text is one painter at the content width. Otherwise each band's painter
/// holds the text from the band's start to the end, so the lines a band
/// keeps break, justify and resolve their bidi as in the unsplit text, and is
/// laid out in the room the floats leave at the band's top; the band keeps
/// lines while each crosses the same floats, places a float anchored in a
/// kept line at that line's top when it fits beside the content before its
/// anchor (laying the line out again beside it) and at the line's bottom
/// otherwise, and moves down to the next float bottom when a line does not
/// fit its band.
///
/// **Code tabs.** When [InlineRunTables.codeTabOffsets] holds tabs, every
/// painter the layout lays out runs the inline-code tab pass
/// ([layoutInlineCodeTabs]) at its width, measuring stops from the
/// paragraph's starting content edge.
final class BandedTextLayout implements MarkdownTextLayout {
  /// Creates a layout with no text laid out.
  BandedTextLayout();

  BandedTextInput? _input;
  _BandedText? _text;
  BandedTextInput? _preparedFor;
  _BandedText? _prepared;
  _BandRun? _run;
  int _layoutVersion = 0;

  Map<ParagraphLayoutInputs, ({double min, double max})> _unsplitWidths =
      <ParagraphLayoutInputs, ({double min, double max})>{};
  _BandedText? _unsplitWidthsText;

  List<TextBand>? _mirrorBands;
  InlineSpan? _mirrorSpan;
  int _mirrorVersion = -1;
  MarkdownMirroredText? _mirror;

  /// The input of the last [layout].
  BandedTextInput get input => _input!;

  /// The number of band painter layouts the last [layout] made, the
  /// code-tab pass counted once per band layout.
  int get debugBandLayouts => _run?.bandLayouts ?? 0;

  /// The number of break probes the last [layout] made.
  int get debugProbes => _run?.probes ?? 0;

  /// The number of floats the last [layout] placed with `placeFloat`, one
  /// call each.
  int get debugFloatPlacements => _run?.floatPlacements ?? 0;

  /// The bands of the last [layout], top to bottom.
  List<TextBand> get bands => _run?.bands ?? const <TextBand>[];

  /// The floats the last [layout] placed, by anchor, in the paragraph's
  /// content coordinates.
  List<FloatExclusion> get floats => _run?.floats ?? const <FloatExclusion>[];

  /// The floats the last [layout] placed, as the flow reads them.
  FloatExclusions get placedFloats => FloatExclusions(floats);

  /// The size of the last [layout]: the content width and the height of the
  /// kept lines, or the single painter's size for a paragraph laid out in
  /// one painter.
  Size get size => _run?.size ?? Size.zero;

  /// How far a float moves the start of the first line in from the start
  /// edge of the content box.
  double get firstLineStartInset {
    final _BandRun? run = _run;
    if (run == null || run.bands.isEmpty) {
      return 0;
    }
    final Rect kept = run.bands.first.keptRect;
    return input.paragraph.textDirection == TextDirection.ltr
        ? kept.left
        : run.size.width - kept.right;
  }

  _BandedText _prepare(BandedTextInput input) {
    final BandedTextInput? previous = _preparedFor;
    final _BandedText? prepared = _prepared;
    if (prepared != null &&
        previous != null &&
        identical(previous.text, input.text) &&
        identical(previous.tables, input.tables) &&
        listEquals(previous.floats, input.floats) &&
        listEquals(
          previous.placeholderDimensions,
          input.placeholderDimensions,
        )) {
      return prepared;
    }
    _preparedFor = input;
    return _prepared = _BandedText(input);
  }

  /// Lays [input] out, replacing the bands of the last layout.
  void layout(BandedTextInput input) {
    final _BandedText text = _prepare(input);
    final _BandRun run = _layOut(input, text);
    _run?.dispose();
    releaseMirror();
    _run = run;
    _input = input;
    _text = text;
    _layoutVersion++;
  }

  /// The size [layout] would give [input] and the floats it would place,
  /// from scratch painters; the last layout is left as it is.
  ({Size size, FloatExclusions placed}) dryLayout(BandedTextInput input) {
    final _BandRun run = _layOut(input, _prepare(input));
    run.dispose();
    return (size: run.size, placed: FloatExclusions(run.floats));
  }

  /// The min-content width of [input]: the larger of the text's own
  /// min-content width, its floats left out, and the widest float margin
  /// box.
  double minIntrinsicWidth(BandedTextInput input) {
    final _BandedText text = _prepare(input);
    double width = _unsplitWidthsOf(input, text).min;
    for (final FlowFloat float in text.floated) {
      width = math.max(
        width,
        floatMarginWidthOf(float.imageSize.width, input.floatGap),
      );
    }
    return width;
  }

  /// The max-content width of [input]: the text's own max-content width, its
  /// floats left out, plus every float's margin width, since floats share a
  /// line with the text.
  double maxIntrinsicWidth(BandedTextInput input) {
    final _BandedText text = _prepare(input);
    double width = _unsplitWidthsOf(input, text).max;
    for (final FlowFloat float in text.floated) {
      width += floatMarginWidthOf(float.imageSize.width, input.floatGap);
    }
    return width;
  }

  /// The least width of [input] so each text line beside its floats has up to
  /// [leastTextWidth] (with every float's margin width from
  /// [floatMarginWidthOf] added) and every drawn inline block in
  /// [drawnDimensions] stands on a line of its own at least [blocksLeastWidth]
  /// wide.
  double leastWidth(
    BandedTextInput input, {
    required List<PlaceholderDimensions> drawnDimensions,
    required double blockLine,
    required double blocksLeastWidth,
    required bool holdsBlocks,
    required double leastTextWidth,
  }) {
    final _BandedText text = _prepare(input);
    double floatMargins = 0.0;
    for (final FlowFloat float in text.floated) {
      floatMargins += floatMarginWidthOf(float.imageSize.width, input.floatGap);
    }
    if (!holdsBlocks) {
      return floatMargins +
          math.min(_unsplitWidthsOf(input, text).max, leastTextWidth);
    }
    final TextSpan span = _SpanSlicer.slice(
      text.root,
      0,
      text.text.length,
      text.anchors,
    );
    final TextPainter painter = TextPainter(text: span);
    double longestLine = 0.0;
    try {
      configureParagraphPainter(
        painter,
        input.paragraph,
        dimensions: drawnDimensions,
      );
      _layOutPainter(
        painter,
        span,
        _bandTabs(text, 0, text.anchors, 0),
        minWidth: 0.0,
        maxWidth: blockLine,
        origin: 0.0,
      );
      for (final ui.LineMetrics line in painter.computeLineMetrics()) {
        if (line.width < blockLine - precisionErrorTolerance) {
          longestLine = math.max(longestLine, line.width);
        }
      }
    } finally {
      painter.dispose();
    }
    return math.max(
      blocksLeastWidth,
      floatMargins + math.min(longestLine, leastTextWidth),
    );
  }

  /// The min- and max-content widths of the text with its floats left out,
  /// from one painter that runs the code-tab pass at no width and at no
  /// width limit; kept per layout inputs while the text is the same.
  ({double min, double max}) _unsplitWidthsOf(
    BandedTextInput input,
    _BandedText text,
  ) {
    if (!identical(_unsplitWidthsText, text)) {
      _unsplitWidths = <ParagraphLayoutInputs, ({double min, double max})>{};
      _unsplitWidthsText = text;
    }
    return _unsplitWidths[input.paragraph] ??= () {
      final TextSpan span = _SpanSlicer.slice(
        text.root,
        0,
        text.text.length,
        text.anchors,
      );
      final TextPainter painter = TextPainter(text: span);
      try {
        configureParagraphPainter(
          painter,
          input.paragraph,
          dimensions: text.drawnDimensions,
        );
        final Int32List? tabs = _bandTabs(text, 0, text.anchors, 0);
        if (tabs == null) {
          painter.layout();
          return (
            min: painter.minIntrinsicWidth,
            max: painter.maxIntrinsicWidth,
          );
        }
        layoutInlineCodeTabs(
          painter,
          content: span,
          tabOffsets: tabs,
          minWidth: 0,
          maxWidth: double.infinity,
        );
        final double max = math.max(painter.maxIntrinsicWidth, painter.width);
        layoutInlineCodeTabs(
          painter,
          content: span,
          tabOffsets: tabs,
          minWidth: 0,
          maxWidth: 0,
        );
        return (
          min: codeTabStopsMinIntrinsicWidth(
            painter,
            painter.minIntrinsicWidth,
          ),
          max: max,
        );
      } finally {
        painter.dispose();
      }
    }();
  }

  /// The tabs of [text] from [start] on, as offsets in a band's painter
  /// whose text starts with [markLength] mark units, or `null` for none.
  static Int32List? _bandTabs(
    _BandedText text,
    int start,
    List<int> anchors,
    int markLength,
  ) {
    final Int32List? tabs = text.codeTabs;
    if (tabs == null) {
      return null;
    }
    final int first = _lowerBound(tabs, start);
    if (first == tabs.length) {
      return null;
    }
    final int firstAnchor = _lowerBound(anchors, start);
    return Int32List.fromList(<int>[
      for (int i = first; i < tabs.length; i++)
        markLength +
            tabs[i] -
            start -
            (_lowerBound(anchors, tabs[i]) - firstAnchor),
    ]);
  }

  /// Lays [painter] out between [minWidth] and [maxWidth] for a band whose
  /// lines start [origin] in from the starting content edge, through the
  /// code-tab pass when [tabs] is not `null`.
  static void _layOutPainter(
    TextPainter painter,
    TextSpan content,
    Int32List? tabs, {
    required double minWidth,
    required double maxWidth,
    required double origin,
  }) {
    if (tabs == null) {
      painter.layout(minWidth: minWidth, maxWidth: maxWidth);
      return;
    }
    layoutInlineCodeTabs(
      painter,
      content: content,
      tabOffsets: tabs,
      minWidth: minWidth,
      maxWidth: maxWidth,
      origin: origin,
    );
  }

  /// The height of a line in the paragraph's own style.
  static double _styleLineHeight(BandedTextInput input, _BandedText text) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: '', style: text.root.style),
    );
    try {
      configureParagraphPainter(painter, input.paragraph, dimensions: null);
      return painter.preferredLineHeight;
    } finally {
      painter.dispose();
    }
  }

  _BandRun _layOut(BandedTextInput input, _BandedText text) {
    final ParagraphLayoutInputs paragraph = input.paragraph;
    final int length = text.text.length;
    if (text.anchors.isEmpty && !(input.exclusions.bottom > 0)) {
      // One band at the content width: the layout a RenderParagraph does.
      final TextPainter painter = TextPainter(text: text.root);
      configureParagraphPainter(
        painter,
        paragraph,
        dimensions: text.drawnDimensions,
      );
      final double maxWidth = input.contentWidth;
      _layOutPainter(
        painter,
        text.root,
        text.codeTabs,
        minWidth: math.min(input.minWidth, maxWidth),
        maxWidth: maxWidth,
        origin: 0,
      );
      final TextBand band = TextBand._(
        painter: painter,
        start: 0,
        end: length,
        origin: Offset.zero,
        keptRect: Offset.zero & painter.size,
        lineCount: painter.computeLineMetrics().length,
        painterText: text.text,
        mark: '',
        layoutMinWidth: math.min(input.minWidth, maxWidth),
        layoutWidth: maxWidth,
        tabOrigin: 0,
        anchors: const <int>[],
        firstAnchor: 0,
        firstDrawnPlaceholder: 0,
      );
      return _BandRun(<TextBand>[band], const <FloatExclusion>[], painter.size)
        ..bandLayouts = 1;
    }
    final double width = input.contentWidth.isFinite
        ? input.contentWidth
        : maxIntrinsicWidth(input);
    final bool ltr = paragraph.textDirection == TextDirection.ltr;
    final List<int> anchors = text.anchors;
    final List<FlowFloat> floated = text.floated;
    final List<TextBand> bands = <TextBand>[];
    final List<FloatExclusion> own = <FloatExclusion>[];
    int bandLayouts = 0;
    int probes = 0;
    FloatExclusions placed = input.exclusions;
    int nextFloat = 0;

    void place(double top) {
      final FlowFloat float = floated[nextFloat++];
      final FloatExclusion exclusion = placeFloat(
        placed: placed,
        side: float.side,
        imageSize: float.imageSize,
        gap: input.floatGap,
        top: top,
        width: width,
      );
      own.add(exclusion);
      placed = placed.adding(exclusion);
    }

    // Floats with nothing drawn before them are placed first, at the top.
    while (nextFloat < anchors.length && anchors[nextFloat] - nextFloat == 0) {
      place(0);
    }
    double y = 0;
    int start = 0;
    double? lineHeight;
    while (start < length && text.drawsFrom(start)) {
      lineHeight ??= _styleLineHeight(input, text);
      // The paragraph layout breaks before an inline box whatever text
      // comes before it, so a box wider than the content box takes no mark:
      // the box stands alone on the band's first line, with nothing there
      // for a mark to order, and a mark would hold a line of its own.
      final String mark =
          start == 0 || _opensWithBoxWiderThan(text, start, width)
          ? ''
          : _contextMarkAt(text.text, start, paragraph.textDirection);
      final TextSpan span = _SpanSlicer.slice(
        text.root,
        start,
        length,
        anchors,
        mark: mark.isEmpty ? null : mark,
      );
      final int firstDrawn = _lowerBound(text.drawn, start);
      final TextPainter painter = TextPainter(text: span);
      configureParagraphPainter(
        painter,
        paragraph,
        dimensions: text.drawnDimensions.sublist(firstDrawn),
      );
      final Int32List? tabs = _bandTabs(text, start, anchors, mark.length);
      final String painterText = span.toPlainText(
        includeSemanticsLabels: false,
      );
      final int firstAnchor = _lowerBound(anchors, start);
      int painterOffsetOf(int offset) =>
          _painterOffsetOf(offset, start, mark.length, anchors, firstAnchor);
      final int floatsBefore = nextFloat;

      double height = lineHeight;
      int tries = 0;
      FloatBand band;
      List<ui.LineMetrics> lines;
      while (true) {
        band = nextBandFor(placed, top: y, height: height, width: width);
        // A band too narrow for anything starts lower down, at the next
        // float bottom with room beside it.
        y = band.top;
        final double bandWidth = band.right - band.left;
        _layOutPainter(
          painter,
          span,
          tabs,
          minWidth: bandWidth,
          maxWidth: bandWidth,
          origin: ltr ? band.left : width - band.right,
        );
        bandLayouts++;
        lines = painter.computeLineMetrics();
        if (lines.isEmpty || tries > placed.length) {
          break;
        }
        // A first line taller than the band crosses other floats: lay the
        // band out again at that line's height.
        final double first = lines.first.height;
        if (first == height ||
            listEquals(
              placed.crossing(y, y + height),
              placed.crossing(y, y + first),
            )) {
          break;
        }
        height = first;
        tries++;
      }
      final int lineCount = lines.length;
      if (lineCount == 0) {
        painter.dispose();
        break;
      }
      final double bandWidth = band.right - band.left;
      final bool narrowed = bandWidth < width - 0.5;
      final List<int> starts = _lineStartsOf(painter, painterText, lineCount);
      double lineTop(int i) => lines[i].baseline - lines[i].ascent;
      double lineBottom(int i) => lineTop(i) + lines[i].height;
      int lineEnd(int i) =>
          i + 1 < lineCount ? starts[i + 1] : painterText.length;
      int cut = lineCount;
      double? moveTo;
      final List<int> firstSet = placed.crossing(
        y + lineTop(0),
        y + lineBottom(0),
      );
      for (int i = 0; i < lineCount; i++) {
        final double top = y + lineTop(i);
        final double bottom = y + lineBottom(i);
        if (i > 0 && !listEquals(placed.crossing(top, bottom), firstSet)) {
          cut = i;
          break;
        }
        if (narrowed) {
          bool fits = lines[i].width <= bandWidth + 0.5;
          if (fits &&
              !lines[i].hardBreak &&
              lineEnd(i) > starts[i] &&
              !_isBreakSpace(painterText.codeUnitAt(lineEnd(i) - 1))) {
            probes++;
            fits = !_isUnbreakable(
              input,
              text,
              band: (start: start, mark: mark.length, firstAnchor: firstAnchor),
              from: math.max(starts[i], mark.length),
              to: lineEnd(i),
            );
          }
          // Below the band's top too: a first line's box may start a
          // fraction above the band, at a float bottom the band already
          // starts at.
          final double next = placed.nextEdgeBelow(math.max(top, y));
          if (!fits && next.isFinite) {
            cut = i;
            moveTo = next;
            break;
          }
        }
        // The floats anchored in this line.
        bool restart = false;
        bool atBottom = false;
        while (nextFloat < anchors.length) {
          final int at = painterOffsetOf(anchors[nextFloat]);
          final bool inLine =
              at >= starts[i] &&
              (at < lineEnd(i) || (i == lineCount - 1 && at <= lineEnd(i)));
          if (!inLine) {
            break;
          }
          if (!atBottom) {
            final FlowFloat float = floated[nextFloat];
            double before = 0;
            final int from = math.max(starts[i], mark.length);
            if (at > from) {
              for (final ui.TextBox box in painter.getBoxesForSelection(
                TextSelection(baseOffset: from, extentOffset: at),
              )) {
                before += box.right - box.left;
              }
            }
            if (floatFitsAt(
              placed,
              imageSize: float.imageSize,
              gap: input.floatGap,
              top: top,
              width: width,
              reserve: before,
            )) {
              place(top);
              restart = true;
              break;
            }
          }
          place(bottom);
          atBottom = true;
        }
        if (restart) {
          cut = i;
          break;
        }
        if (atBottom) {
          cut = i + 1;
          break;
        }
      }
      if (cut == 0) {
        // Nothing kept: lay the band out again beside the float placed at
        // its first line, or lower down where its first line fits.
        painter.dispose();
        final double bandTop = y;
        if (moveTo != null) {
          y = moveTo;
        }
        // A band that keeps no line moves down or places a float, so the
        // layout ends; a debug build stops on a band that would repeat.
        assert(
          y > bandTop || nextFloat > floatsBefore,
          'A band at $y kept no line, moved no lower and placed no float.',
        );
        continue;
      }
      int end = cut < lineCount
          ? _layoutOffsetOf(
              starts[cut],
              start,
              mark.length,
              anchors,
              firstAnchor,
            )
          : length;
      if (end <= start) {
        cut = lineCount;
        end = length;
      }
      final double keptBottom = lineBottom(cut - 1);
      bands.add(
        TextBand._(
          painter: painter,
          start: start,
          end: end,
          origin: Offset(band.left, y),
          keptRect: Rect.fromLTRB(band.left, y, band.right, y + keptBottom),
          lineCount: cut,
          painterText: painterText,
          mark: mark,
          layoutMinWidth: bandWidth,
          layoutWidth: bandWidth,
          tabOrigin: ltr ? band.left : width - band.right,
          anchors: anchors,
          firstAnchor: firstAnchor,
          firstDrawnPlaceholder: firstDrawn,
        ),
      );
      if (cut == lineCount) {
        y += keptBottom;
        break;
      }
      start = end;
      y = moveTo ?? y + lineTop(cut);
    }
    // Floats anchored after the last drawn unit go below the text.
    while (nextFloat < anchors.length) {
      place(y);
    }
    final double height = bands.isEmpty ? 0 : bands.last.keptRect.bottom;
    return _BandRun(bands, own, Size(width, height))
      ..bandLayouts = bandLayouts
      ..probes = probes
      ..floatPlacements = own.length;
  }

  /// Whether the line of a band from painter offset [from] to [to] is one
  /// unit the text cannot break, which the paragraph layout broke only
  /// because it does not fit.
  ///
  /// The line's text and the grapheme cluster after it are laid out after a
  /// short word and a zero-width space, just narrower than all of them: a
  /// line may break after a zero-width space whatever follows it (UAX #14
  /// LB8, before LB13 forbids a break before closing punctuation), so the
  /// slice moves to the next line whole when no break opportunity lies
  /// inside it. The paragraph layout's min-content width cannot decide
  /// this, because it counts only the breaks at spaces, not those between
  /// ideographs or after a hyphen.
  bool _isUnbreakable(
    BandedTextInput input,
    _BandedText text, {
    required ({int start, int mark, int firstAnchor}) band,
    required int from,
    required int to,
  }) {
    final int logicalFrom = _layoutOffsetOf(
      from,
      band.start,
      band.mark,
      text.anchors,
      band.firstAnchor,
    );
    int next = _layoutOffsetOf(
      to,
      band.start,
      band.mark,
      text.anchors,
      band.firstAnchor,
    );
    while (next < text.text.length && text.isAnchor(next)) {
      next++;
    }
    if (next >= text.text.length) {
      return false;
    }
    final int clusterEnd =
        CharacterBoundary(text.text).getTrailingTextBoundaryAt(next) ??
        next + 1;
    final TextSpan slice = _SpanSlicer.slice(
      text.root,
      logicalFrom,
      clusterEnd,
      text.anchors,
    );
    const String prefix = '0\u200B';
    final TextPainter probe = TextPainter(
      text: TextSpan(
        style: text.root.style,
        children: <InlineSpan>[
          const TextSpan(text: prefix),
          slice,
        ],
      ),
      textDirection: input.paragraph.textDirection,
      textScaler: input.paragraph.textScaler,
      locale: input.paragraph.locale,
    );
    try {
      probe.setPlaceholderDimensions(<PlaceholderDimensions>[
        for (
          int k = _lowerBound(text.drawn, logicalFrom);
          k < text.drawn.length && text.drawn[k] < clusterEnd;
          k++
        )
          text.drawnDimensions[k],
      ]);
      probe.layout();
      probe.layout(maxWidth: math.max(0.0, probe.width - 0.5));
      return probe.getLineBoundary(const TextPosition(offset: 0)).end <=
          prefix.length;
    } finally {
      probe.dispose();
    }
  }

  /// The band whose kept lines hold the vertical position [dy], or the
  /// nearest band.
  TextBand? _bandAtY(double dy) {
    final List<TextBand> all = bands;
    if (all.isEmpty) {
      return null;
    }
    for (final TextBand band in all) {
      if (dy < band.keptRect.bottom) {
        return band;
      }
    }
    return all.last;
  }

  /// The band that draws the caret at [position].
  TextBand? _bandOf(TextPosition position) {
    final List<TextBand> all = bands;
    for (int i = 0; i < all.length; i++) {
      final TextBand band = all[i];
      if (position.offset < band.end ||
          (position.offset == band.end &&
              (position.affinity == TextAffinity.upstream ||
                  i == all.length - 1))) {
        return band;
      }
    }
    return all.isEmpty ? null : all.last;
  }

  /// [offset] in [band]'s painter, its vertical position held to the band's
  /// kept lines.
  static Offset _localOffset(TextBand band, Offset offset) {
    final Offset local = offset - band.origin;
    final double keptHeight = band.keptRect.height;
    return Offset(
      local.dx,
      clampDouble(local.dy, 0, math.max(0.0, keptHeight - 0.01)),
    );
  }

  List<ui.TextBox> _boxesIn(
    List<TextBand> painted,
    int start,
    int end,
    ui.BoxHeightStyle boxHeightStyle,
    ui.BoxWidthStyle boxWidthStyle,
  ) {
    final List<ui.TextBox> boxes = <ui.TextBox>[];
    for (final TextBand band in painted) {
      final int from = math.max(start, band.start);
      final int to = math.min(end, band.end);
      if (from >= to) {
        continue;
      }
      for (final ui.TextBox box in band.painter.getBoxesForSelection(
        TextSelection(
          baseOffset: band.painterOffsetOf(from),
          extentOffset: band.painterOffsetOf(to),
        ),
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      )) {
        boxes.add(_shiftBox(box, band.origin));
      }
    }
    return boxes;
  }

  @override
  List<ui.TextBox> boxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) => _boxesIn(bands, start, end, boxHeightStyle, boxWidthStyle);

  @override
  TextPosition positionForOffset(Offset offset) {
    final TextBand? band = _bandAtY(offset.dy);
    if (band == null) {
      return const TextPosition(offset: 0);
    }
    final TextPosition position = band.painter.getPositionForOffset(
      _localOffset(band, offset),
    );
    return TextPosition(
      offset: _clampInt(
        band.layoutOffsetOf(position.offset),
        band.start,
        band.end,
      ),
      affinity: position.affinity,
    );
  }

  @override
  ui.GlyphInfo? glyphAt(Offset offset) {
    final TextBand? band = _bandAtY(offset.dy);
    if (band == null) {
      return null;
    }
    final ui.GlyphInfo? glyph = band.painter.getClosestGlyphForOffset(
      _localOffset(band, offset),
    );
    if (glyph == null) {
      return null;
    }
    final TextRange range = glyph.graphemeClusterCodeUnitRange;
    final int start = band.layoutOffsetOfUnit(
      math.max(range.start, band.mark.length),
    );
    final int end = math.max(start, band.layoutOffsetOf(range.end));
    return ui.GlyphInfo(
      glyph.graphemeClusterLayoutBounds.shift(band.origin),
      TextRange(start: start, end: end),
      glyph.writingDirection,
    );
  }

  @override
  Offset caretOffset(TextPosition position, [Rect caretPrototype = Rect.zero]) {
    final TextBand? band = _bandOf(position);
    if (band == null) {
      return Offset.zero;
    }
    final int offset = _clampInt(position.offset, band.start, band.end);
    return band.painter.getOffsetForCaret(
          TextPosition(
            offset: band.painterOffsetOf(offset),
            affinity: position.affinity,
          ),
          caretPrototype,
        ) +
        band.origin;
  }

  @override
  double caretHeight(TextPosition position) {
    final TextBand? band = _bandOf(position);
    if (band == null) {
      return 0;
    }
    final int offset = _clampInt(position.offset, band.start, band.end);
    return band.painter.getFullHeightForCaret(
      TextPosition(
        offset: band.painterOffsetOf(offset),
        affinity: position.affinity,
      ),
      Rect.zero,
    );
  }

  @override
  List<ui.LineMetrics> get lineMetrics {
    final List<ui.LineMetrics> out = <ui.LineMetrics>[];
    for (final TextBand band in bands) {
      final List<ui.LineMetrics> lines = band.painter.computeLineMetrics();
      for (int i = 0; i < band.lineCount && i < lines.length; i++) {
        final ui.LineMetrics line = lines[i];
        out.add(
          ui.LineMetrics(
            hardBreak: line.hardBreak,
            ascent: line.ascent,
            descent: line.descent,
            unscaledAscent: line.unscaledAscent,
            height: line.height,
            width: line.width,
            left: line.left + band.origin.dx,
            baseline: line.baseline + band.origin.dy,
            lineNumber: out.length,
          ),
        );
      }
    }
    return out;
  }

  /// One box for each placeholder of the text, in text order: a drawn
  /// placeholder's box in the band that keeps it, in that band's painter
  /// order, and a float's image rectangle.
  @override
  List<ui.TextBox> get placeholderBoxes {
    final _BandedText? text = _text;
    if (text == null) {
      return const <ui.TextBox>[];
    }
    final List<ui.TextBox> out = <ui.TextBox>[];
    int drawnIndex = 0;
    int floatIndex = 0;
    final List<FloatExclusion> placedFloats = floats;
    final List<int> anchors = text.anchors;
    while (drawnIndex < text.drawn.length || floatIndex < anchors.length) {
      final bool floatNext =
          floatIndex < anchors.length &&
          (drawnIndex >= text.drawn.length ||
              anchors[floatIndex] < text.drawn[drawnIndex]);
      if (floatNext) {
        final Rect image = placedFloats[floatIndex++].imageRect;
        out.add(
          ui.TextBox.fromLTRBD(
            image.left,
            image.top,
            image.right,
            image.bottom,
            TextDirection.ltr,
          ),
        );
        continue;
      }
      final int at = text.drawn[drawnIndex];
      for (final TextBand band in bands) {
        if (at < band.start || at >= band.end) {
          continue;
        }
        final List<ui.TextBox>? boxes = band.painter.inlinePlaceholderBoxes;
        final int index = drawnIndex - band.firstDrawnPlaceholder;
        if (boxes != null && index < boxes.length) {
          out.add(_shiftBox(boxes[index], band.origin));
        }
        break;
      }
      drawnIndex++;
    }
    return out;
  }

  @override
  int get textLength => _text?.text.length ?? 0;

  @override
  TextScaler get textScaler => input.paragraph.textScaler;

  @override
  TextDirection get textDirection => input.paragraph.textDirection;

  /// Lays [span] out in one painter per band, each at its band's width and
  /// with its band's context mark, through the code-tab pass when the text
  /// holds tabs; each copy is drawn at its band's place and cut below the
  /// band's kept lines.
  @override
  MarkdownMirroredText mirror(InlineSpan span) {
    final MarkdownMirroredText? cached = _mirror;
    if (cached != null &&
        identical(_mirrorSpan, span) &&
        _mirrorVersion == _layoutVersion) {
      return cached;
    }
    releaseMirror();
    final _BandedText text = _text!;
    final TextSpan root = span is TextSpan
        ? span
        : TextSpan(children: <InlineSpan>[span]);
    final List<TextBand> copies = <TextBand>[];
    final List<_MirrorBand> painted = <_MirrorBand>[];
    final List<TextBand> laidOut = bands;
    for (int i = 0; i < laidOut.length; i++) {
      final TextBand band = laidOut[i];
      final TextSpan bandSpan = _SpanSlicer.slice(
        root,
        band.start,
        text.text.length,
        text.anchors,
        mark: band.mark.isEmpty ? null : band.mark,
      );
      final TextPainter painter = TextPainter(text: bandSpan);
      configureParagraphPainter(
        painter,
        input.paragraph,
        dimensions: text.drawnDimensions.sublist(band.firstDrawnPlaceholder),
      );
      _layOutPainter(
        painter,
        bandSpan,
        _bandTabs(text, band.start, text.anchors, band.mark.length),
        minWidth: band.layoutMinWidth,
        maxWidth: band.layoutWidth,
        origin: band.tabOrigin,
      );
      copies.add(
        TextBand._(
          painter: painter,
          start: band.start,
          end: band.end,
          origin: band.origin,
          keptRect: band.keptRect,
          lineCount: band.lineCount,
          painterText: band.painterText,
          mark: band.mark,
          layoutMinWidth: band.layoutMinWidth,
          layoutWidth: band.layoutWidth,
          tabOrigin: band.tabOrigin,
          anchors: text.anchors,
          firstAnchor: _lowerBound(text.anchors, band.start),
          firstDrawnPlaceholder: band.firstDrawnPlaceholder,
        ),
      );
      painted.add(
        _MirrorBand(
          painter,
          band.origin,
          i == laidOut.length - 1 ? null : band.keptRect.bottom,
        ),
      );
    }
    final MarkdownMirroredText mirror = MarkdownMirroredText._banded(
      painted,
      (
        int start,
        int end,
        ui.BoxHeightStyle boxHeightStyle,
        ui.BoxWidthStyle boxWidthStyle,
      ) => _boxesIn(copies, start, end, boxHeightStyle, boxWidthStyle),
    );
    _mirrorBands = copies;
    _mirrorSpan = span;
    _mirrorVersion = _layoutVersion;
    _mirror = mirror;
    return mirror;
  }

  @override
  void releaseMirror() {
    final List<TextBand>? copies = _mirrorBands;
    if (copies != null) {
      for (final TextBand band in copies) {
        band.painter.dispose();
      }
    }
    _mirrorBands = null;
    _mirrorSpan = null;
    _mirror = null;
    _mirrorVersion = -1;
  }

  /// Releases every painter the layout holds.
  void dispose() {
    releaseMirror();
    _run?.dispose();
    _run = null;
  }
}

int _clampInt(int value, int min, int max) =>
    value < min ? min : (value > max ? max : value);

/// [MarkdownTextLayout] backed by a [RenderParagraph] subclass that exposes
/// unshifted (`σ`-routed) geometry queries and captures post-`σ` logical
/// placeholder boxes and dimensions.
///
/// Allocates a lazy mirror [TextPainter] only when [lineMetrics], [glyphAt], or
/// [mirror] is invoked, avoiding any extra layout work on unshifted paragraphs.
final class RenderParagraphLayout implements MarkdownTextLayout {
  /// Creates a [RenderParagraphLayout] bound to the given [RenderParagraph].
  RenderParagraphLayout({
    required this._paragraph,
    required this._rawBoxesForSelection,
    required this._rawPositionForOffset,
    required this._rawCaretOffset,
    required this._rawCaretHeight,
    required this._placeholderBoxes,
    required this._placeholderDimensions,
    required this._layoutVersion,
  });

  final RenderParagraph _paragraph;
  final List<ui.TextBox> Function(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle,
    ui.BoxWidthStyle boxWidthStyle,
  })
  _rawBoxesForSelection;
  final TextPosition Function(Offset offset) _rawPositionForOffset;
  final Offset Function(TextPosition position, Rect caretPrototype)
  _rawCaretOffset;
  final double Function(TextPosition position) _rawCaretHeight;
  final List<ui.TextBox> Function() _placeholderBoxes;
  final List<PlaceholderDimensions>? Function() _placeholderDimensions;
  final int Function() _layoutVersion;

  TextPainter? _mirrorPainter;
  int _mirrorPainterVersion = -1;
  TextPainter? _mirrorSpanPainter;
  InlineSpan? _mirrorSpan;
  int _mirrorSpanVersion = -1;

  /// Whether any lazy mirror [TextPainter] has been allocated for this layout.
  bool get hasMirrorPainter =>
      _mirrorPainter != null || _mirrorSpanPainter != null;

  TextPainter _syncMirrorPainter() {
    final int version = _layoutVersion();
    TextPainter? painter = _mirrorPainter;
    if (painter == null || _mirrorPainterVersion != version) {
      painter ??= _mirrorPainter = TextPainter();
      _configureAndLayout(painter, _paragraph.text);
      _mirrorPainterVersion = version;
    }
    return painter;
  }

  void _configureAndLayout(TextPainter painter, InlineSpan span) {
    final BoxConstraints constraints = _paragraph.constraints;
    painter.text = span;
    configureParagraphPainter(
      painter,
      ParagraphLayoutInputs.of(_paragraph),
      dimensions: _placeholderDimensions(),
    );
    painter.layout(
      minWidth: constraints.minWidth,
      maxWidth: paragraphLayoutMaxWidth(_paragraph, constraints.maxWidth),
    );
  }

  @override
  List<ui.TextBox> boxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) => _rawBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
    boxHeightStyle: boxHeightStyle,
    boxWidthStyle: boxWidthStyle,
  );

  @override
  TextPosition positionForOffset(Offset offset) =>
      _rawPositionForOffset(offset);

  @override
  ui.GlyphInfo? glyphAt(Offset offset) =>
      _syncMirrorPainter().getClosestGlyphForOffset(offset);

  @override
  Offset caretOffset(TextPosition position, [Rect caretPrototype = Rect.zero]) {
    return _rawCaretOffset(position, caretPrototype);
  }

  @override
  double caretHeight(TextPosition position) => _rawCaretHeight(position);

  @override
  List<ui.LineMetrics> get lineMetrics =>
      _syncMirrorPainter().computeLineMetrics();

  @override
  List<ui.TextBox> get placeholderBoxes => _placeholderBoxes();

  @override
  int get textLength =>
      _paragraph.text.toPlainText(includeSemanticsLabels: false).length;

  @override
  TextScaler get textScaler => _paragraph.textScaler;

  @override
  TextDirection get textDirection => _paragraph.textDirection;

  @override
  MarkdownMirroredText mirror(InlineSpan span) {
    final int version = _layoutVersion();
    TextPainter? painter = _mirrorSpanPainter;
    if (painter == null ||
        _mirrorSpanVersion != version ||
        !identical(_mirrorSpan, span)) {
      painter ??= _mirrorSpanPainter = TextPainter();
      _configureAndLayout(painter, span);
      _mirrorSpan = span;
      _mirrorSpanVersion = version;
    }
    return MarkdownMirroredText._(painter);
  }

  @override
  void releaseMirror() {
    _mirrorSpanPainter?.dispose();
    _mirrorSpanPainter = null;
    _mirrorSpan = null;
    _mirrorSpanVersion = -1;
  }

  /// Releases any lazily allocated mirror [TextPainter] instances.
  void dispose() {
    _mirrorPainter?.dispose();
    _mirrorPainter = null;
    _mirrorPainterVersion = -1;
    releaseMirror();
  }
}

/// Returns the zero-based index in [lines] that best contains [box],
/// preferring a line whose `[top - 0.5, bottom + 0.5]` band holds [box]'s
/// vertical midpoint (breaking ties by closest baseline) and falling back to
/// the nearest vertical band.
///
/// Callers that already computed per-line tops and bottoms may pass [lineTops]
/// and [lineBottoms] to avoid recomputing them per box.
int lineIndexForBox(
  List<ui.LineMetrics> lines,
  ui.TextBox box, {
  List<double>? lineTops,
  List<double>? lineBottoms,
}) {
  final int lineCount = lines.length;
  if (lineCount <= 1) {
    return 0;
  }
  final double midY = (box.top + box.bottom) * 0.5;
  int bestLine = 0;
  double bestScore = double.infinity;
  bool foundContaining = false;
  for (int l = 0; l < lineCount; l++) {
    final ui.LineMetrics lm = lines[l];
    final double top = lineTops != null ? lineTops[l] : lm.baseline - lm.ascent;
    final double bottom = lineBottoms != null
        ? lineBottoms[l]
        : top + lm.height;
    final bool contains = midY >= top - 0.5 && midY <= bottom + 0.5;
    final double distToBaseline = (midY - lm.baseline).abs();
    if (contains) {
      if (!foundContaining || distToBaseline < bestScore) {
        foundContaining = true;
        bestScore = distToBaseline;
        bestLine = l;
      }
    } else if (!foundContaining) {
      final double distToBand = midY < top ? top - midY : midY - bottom;
      if (distToBand < bestScore) {
        bestScore = distToBand;
        bestLine = l;
      }
    }
  }
  return bestLine;
}

int _debugRtlScopeTreeBuildCount = 0;

/// Number of bidi scope trees [computeRtlPlaceholderPermutation] built in
/// assert-enabled builds since the last [debugResetRtlScopeTreeBuildCount]
/// call.
@visibleForTesting
int get debugRtlScopeTreeBuildCount => _debugRtlScopeTreeBuildCount;

/// Resets [debugRtlScopeTreeBuildCount] to `0`.
@visibleForTesting
void debugResetRtlScopeTreeBuildCount() {
  _debugRtlScopeTreeBuildCount = 0;
}

/// Output of [computeRtlPlaceholderPermutation]: maps each logical placeholder
/// index `i` to the SkParagraph slot index `permutation[i]` (or `null` when
/// the assignment is the identity permutation).
final class RtlPlaceholderPermutationResult {
  /// Creates an [RtlPlaceholderPermutationResult].
  const RtlPlaceholderPermutationResult({
    required this.permutation,
    required this.slotLines,
    required this.lineTops,
    required this.lineBottoms,
  });

  /// Creates an identity permutation result with no remapping.
  const RtlPlaceholderPermutationResult.identity()
    : permutation = null,
      slotLines = null,
      lineTops = null,
      lineBottoms = null;

  /// Non-identity mapping `σ[logicalIndex] = slotIndex`, or `null` when
  /// SkParagraph's order is already logical.
  final List<int>? permutation;

  /// Line index of each visual placeholder slot from the probe layout.
  final List<int>? slotLines;

  /// Top y-coordinate of each line from the probe layout.
  final List<double>? lineTops;

  /// Bottom y-coordinate of each line from the probe layout.
  final List<double>? lineBottoms;
}

/// Computes the neighbour-derived permutation `σ` mapping each logical inline
/// placeholder index `i` to the SkParagraph placeholder slot index `σ[i]`
/// adjacent to its logical neighbour.
///
/// Runs a single temporary [TextPainter] probe over [paragraph]'s text,
/// configured through [configureParagraphPainter] with [probeDims] and laid
/// out between [minWidth] and [maxWidth], and disposes it immediately in
/// `finally`. Returns `permutation: null` when SkParagraph's assignment is
/// already the identity permutation.
///
/// [insertedOffsets] are the layout offsets of the code units the engine
/// inserted into [plainText] (`InlineRunTables.insertedOffsets`). The
/// isolate and override controls among them open and close the bidi scopes
/// the permutation runs over: each placeholder resolves its direction inside
/// its innermost scope (an override scope gives its own direction), its
/// neighbour walks stay inside that scope and stop at a nested one, and
/// runs of unanchored placeholders break where their isolates differ. The
/// scope tree is built once per call, and only when a right-to-left line
/// holding two or more placeholders is permuted in a paragraph that holds an
/// inserted control; a control an author typed is ordinary text to it.
///
/// This is the one placeholder permutation: the paragraph lays its text out
/// with the dimensions it gives, and [MarkdownTextLayout.mirror] reads
/// those same dimensions.
RtlPlaceholderPermutationResult computeRtlPlaceholderPermutation({
  required RenderParagraph paragraph,
  required String plainText,
  required List<int> placeholderOffsets,
  required Int32List? insertedOffsets,
  required List<PlaceholderDimensions> probeDims,
  required double minWidth,
  required double maxWidth,
}) {
  final TextDirection textDirection = paragraph.textDirection;
  final TextPainter probe = TextPainter(text: paragraph.text);
  _BidiScopeTree? scopes;
  bool scopesResolved = false;
  try {
    configureParagraphPainter(
      probe,
      ParagraphLayoutInputs.of(paragraph),
      dimensions: probeDims,
    );
    probe.layout(minWidth: minWidth, maxWidth: maxWidth);

    final List<ui.TextBox>? rawInlineBoxes = probe.inlinePlaceholderBoxes;
    if (rawInlineBoxes == null || rawInlineBoxes.length < 2) {
      return const RtlPlaceholderPermutationResult.identity();
    }
    final int visibleCount = math.min(
      rawInlineBoxes.length,
      placeholderOffsets.length,
    );
    if (visibleCount < 2) {
      return const RtlPlaceholderPermutationResult.identity();
    }
    final List<ui.LineMetrics> lineMetrics = probe.computeLineMetrics();
    if (lineMetrics.isEmpty) {
      return const RtlPlaceholderPermutationResult.identity();
    }

    final int lineCount = lineMetrics.length;
    final List<double> lineTops = List<double>.filled(lineCount, 0.0);
    final List<double> lineBottoms = List<double>.filled(lineCount, 0.0);
    for (int l = 0; l < lineCount; l++) {
      final ui.LineMetrics lm = lineMetrics[l];
      final double top = lm.baseline - lm.ascent;
      lineTops[l] = top;
      lineBottoms[l] = top + lm.height;
    }

    final List<int> slotLines = List<int>.filled(visibleCount, 0);
    if (lineCount > 1) {
      for (int i = 0; i < visibleCount; i++) {
        slotLines[i] = lineIndexForBox(
          lineMetrics,
          rawInlineBoxes[i],
          lineTops: lineTops,
          lineBottoms: lineBottoms,
        );
      }
    }

    final List<int> sigma = List<int>.generate(
      visibleCount,
      (int i) => i,
      growable: false,
    );
    bool anyNonIdentity = false;

    int groupStart = 0;
    while (groupStart < visibleCount) {
      final int lineIndex = slotLines[groupStart];
      int groupEnd = groupStart + 1;
      while (groupEnd < visibleCount && slotLines[groupEnd] == lineIndex) {
        groupEnd++;
      }
      final int m = groupEnd - groupStart;
      if (m >= 2) {
        final double lineTop = lineTops[lineIndex];
        final double lineBottom = lineBottoms[lineIndex];
        bool lineHasRtl = textDirection == TextDirection.rtl;
        if (!lineHasRtl) {
          for (int i = groupStart; i < groupEnd; i++) {
            if (rawInlineBoxes[i].direction == TextDirection.rtl) {
              lineHasRtl = true;
              break;
            }
          }
        }
        if (!lineHasRtl) {
          final int scanStart = groupStart == 0
              ? 0
              : placeholderOffsets[groupStart - 1] + 1;
          final int scanEnd = groupEnd == placeholderOffsets.length
              ? plainText.length
              : placeholderOffsets[groupEnd];
          lineHasRtl = hasRtlCodeUnitInRange(plainText, scanStart, scanEnd);
        }
        if (lineHasRtl) {
          if (!scopesResolved) {
            scopesResolved = true;
            scopes = _BidiScopeTree.build(
              plainText,
              insertedOffsets,
              textDirection,
            );
          }
          if (_computeLinePermutation(
            probe: probe,
            plainText: plainText,
            placeholderOffsets: placeholderOffsets,
            rawInlineBoxes: rawInlineBoxes,
            textDirection: textDirection,
            scopes: scopes,
            groupStart: groupStart,
            countOnLine: m,
            lineTop: lineTop,
            lineBottom: lineBottom,
            sigmaOut: sigma,
          )) {
            anyNonIdentity = true;
          }
        }
      }
      groupStart = groupEnd;
    }

    if (!anyNonIdentity) {
      return RtlPlaceholderPermutationResult(
        permutation: null,
        slotLines: slotLines,
        lineTops: lineTops,
        lineBottoms: lineBottoms,
      );
    }
    return RtlPlaceholderPermutationResult(
      permutation: sigma,
      slotLines: slotLines,
      lineTops: lineTops,
      lineBottoms: lineBottoms,
    );
  } finally {
    probe.dispose();
  }
}

bool _computeLinePermutation({
  required TextPainter probe,
  required String plainText,
  required List<int> placeholderOffsets,
  required List<ui.TextBox> rawInlineBoxes,
  required TextDirection textDirection,
  required _BidiScopeTree? scopes,
  required int groupStart,
  required int countOnLine,
  required double lineTop,
  required double lineBottom,
  required List<int> sigmaOut,
}) {
  final int m = countOnLine;
  final int totalCount = placeholderOffsets.length;
  final List<_IndexedPlaceholderBox> visualSlots = <_IndexedPlaceholderBox>[
    for (int i = 0; i < m; i++)
      _IndexedPlaceholderBox(
        box: rawInlineBoxes[groupStart + i],
        globalSlotIndex: groupStart + i,
      ),
  ];
  visualSlots.sort((_IndexedPlaceholderBox a, _IndexedPlaceholderBox b) {
    final int byLeft = a.box.left.compareTo(b.box.left);
    if (byLeft != 0) {
      return byLeft;
    }
    final int byRight = a.box.right.compareTo(b.box.right);
    return byRight != 0
        ? byRight
        : a.globalSlotIndex.compareTo(b.globalSlotIndex);
  });

  // The innermost scope of each placeholder, and the isolate that holds it
  // (the scope itself, or the isolate an override scope sits in); index 0,
  // the paragraph, when no scope tree was built.
  final List<int> phScopes = List<int>.generate(
    m,
    (int i) => scopes == null
        ? 0
        : scopes.innermostAt(placeholderOffsets[groupStart + i]),
    growable: false,
  );
  final List<int> phIsolates = List<int>.generate(
    m,
    (int i) => scopes == null ? 0 : scopes.isolateOf(phScopes[i]),
    growable: false,
  );
  final List<TextDirection> phDirs = List<TextDirection>.generate(m, (int i) {
    final int ph = placeholderOffsets[groupStart + i];
    if (scopes == null) {
      return _resolvePlaceholderDirection(
        plainText,
        ph,
        0,
        plainText.length,
        textDirection,
        null,
      );
    }
    final int scope = phScopes[i];
    if (scopes.isOverride(scope)) {
      return scopes.directionOf(scope);
    }
    return _resolvePlaceholderDirection(
      plainText,
      ph,
      scopes.startOf(scope),
      scopes.endOf(scope),
      scopes.directionOf(scope),
      scopes,
    );
  }, growable: false);
  final List<_NeighborBox?> prevBoxes = List<_NeighborBox?>.filled(m, null);
  final List<_NeighborBox?> nextBoxes = List<_NeighborBox?>.filled(m, null);
  for (int i = 0; i < m; i++) {
    final int globalIdx = groupStart + i;
    final int ph = placeholderOffsets[globalIdx];
    int prevStop = globalIdx == 0 ? 0 : placeholderOffsets[globalIdx - 1] + 1;
    int nextStop = globalIdx + 1 == totalCount
        ? plainText.length
        : placeholderOffsets[globalIdx + 1];
    if (scopes != null) {
      prevStop = math.max(prevStop, scopes.startOf(phScopes[i]));
      nextStop = math.min(nextStop, scopes.endOf(phScopes[i]));
    }
    prevBoxes[i] = _findPrevVisibleBox(
      probe,
      plainText,
      prevStop,
      ph,
      lineTop,
      lineBottom,
      scopes,
    );
    nextBoxes[i] = _findNextVisibleBox(
      probe,
      plainText,
      ph + 1,
      nextStop,
      lineTop,
      lineBottom,
      scopes,
    );
  }

  final List<int> assignedSlot = List<int>.filled(m, -1);
  final List<bool> slotTaken = List<bool>.filled(m, false);
  final List<_SlotAnchorCandidate> candidates = <_SlotAnchorCandidate>[];

  for (int i = 0; i < m; i++) {
    final TextDirection dir = phDirs[i];
    final _NeighborBox? prev = prevBoxes[i];
    final _NeighborBox? next = nextBoxes[i];
    for (int s = 0; s < m; s++) {
      final ui.TextBox slot = visualSlots[s].box;
      int hits = 0;
      double edgeErr = 0.0;
      bool preferRightSlot = false;
      if (prev != null && _isSameRunNeighbor(prev, dir)) {
        final double err = dir == TextDirection.rtl
            ? (slot.right - prev.box.left).abs()
            : (slot.left - prev.box.right).abs();
        if (err <= _kPlaceholderEdgeTolerance) {
          hits++;
          edgeErr += err;
          if (dir == TextDirection.rtl) {
            preferRightSlot = true;
          }
        }
      }
      if (next != null && _isSameRunNeighbor(next, dir)) {
        final double err = dir == TextDirection.rtl
            ? (slot.left - next.box.right).abs()
            : (slot.right - next.box.left).abs();
        if (err <= _kPlaceholderEdgeTolerance) {
          hits++;
          edgeErr += err;
          if (dir == TextDirection.ltr) {
            preferRightSlot = true;
          }
        }
      }
      if (hits > 0) {
        candidates.add(
          _SlotAnchorCandidate(
            logicalIndex: i,
            slotIndex: s,
            hits: hits,
            edgeErr: edgeErr,
            preferRightSlot: preferRightSlot,
          ),
        );
      }
    }
  }

  candidates.sort((_SlotAnchorCandidate a, _SlotAnchorCandidate b) {
    final int byHits = b.hits.compareTo(a.hits);
    if (byHits != 0) {
      return byHits;
    }
    if ((a.edgeErr - b.edgeErr).abs() > 0.05) {
      return a.edgeErr.compareTo(b.edgeErr);
    }
    if (a.logicalIndex == b.logicalIndex && a.preferRightSlot) {
      return b.slotIndex.compareTo(a.slotIndex);
    }
    final int byLogical = a.logicalIndex.compareTo(b.logicalIndex);
    return byLogical != 0 ? byLogical : a.slotIndex.compareTo(b.slotIndex);
  });

  for (final _SlotAnchorCandidate c in candidates) {
    if (assignedSlot[c.logicalIndex] != -1 || slotTaken[c.slotIndex]) {
      continue;
    }
    assignedSlot[c.logicalIndex] = c.slotIndex;
    slotTaken[c.slotIndex] = true;
  }

  // Forward propagation through adjacent same-direction placeholders.
  for (int i = 0; i < m - 1; i++) {
    final int s = assignedSlot[i];
    if (s == -1 ||
        assignedSlot[i + 1] != -1 ||
        nextBoxes[i] != null ||
        prevBoxes[i + 1] != null ||
        phDirs[i] != phDirs[i + 1]) {
      continue;
    }
    final int nextS = phDirs[i] == TextDirection.rtl ? s - 1 : s + 1;
    if (nextS < 0 || nextS >= m || slotTaken[nextS]) {
      continue;
    }
    final double gap = phDirs[i] == TextDirection.rtl
        ? (visualSlots[s].box.left - visualSlots[nextS].box.right).abs()
        : (visualSlots[nextS].box.left - visualSlots[s].box.right).abs();
    if (gap <= _kPlaceholderEdgeTolerance) {
      assignedSlot[i + 1] = nextS;
      slotTaken[nextS] = true;
    }
  }

  // Backward propagation through adjacent same-direction placeholders.
  for (int i = m - 1; i > 0; i--) {
    final int s = assignedSlot[i];
    if (s == -1 ||
        assignedSlot[i - 1] != -1 ||
        prevBoxes[i] != null ||
        nextBoxes[i - 1] != null ||
        phDirs[i] != phDirs[i - 1]) {
      continue;
    }
    final int prevS = phDirs[i] == TextDirection.rtl ? s + 1 : s - 1;
    if (prevS < 0 || prevS >= m || slotTaken[prevS]) {
      continue;
    }
    final double gap = phDirs[i] == TextDirection.rtl
        ? (visualSlots[prevS].box.left - visualSlots[s].box.right).abs()
        : (visualSlots[s].box.left - visualSlots[prevS].box.right).abs();
    if (gap <= _kPlaceholderEdgeTolerance) {
      assignedSlot[i - 1] = prevS;
      slotTaken[prevS] = true;
    }
  }

  // Resolve any remaining placeholders without same-direction neighbours,
  // splitting opposing-direction runs wherever their isolates differ or
  // intervening paragraph-direction strong text separates distinct runs.
  final List<int> remLogical = <int>[];
  final List<int> remSlots = <int>[];
  for (int i = 0; i < m; i++) {
    if (assignedSlot[i] == -1) {
      remLogical.add(i);
    }
    if (!slotTaken[i]) {
      remSlots.add(i);
    }
  }
  if (remLogical.isNotEmpty) {
    final List<int> visualOrder = List<int>.of(remLogical);
    if (textDirection == TextDirection.rtl) {
      _reverseIntRange(visualOrder, 0, visualOrder.length);
    }
    int runStart = 0;
    while (runStart < visualOrder.length) {
      final TextDirection runDir = phDirs[visualOrder[runStart]];
      int runEnd = runStart + 1;
      while (runEnd < visualOrder.length &&
          phDirs[visualOrder[runEnd]] == runDir) {
        if (phIsolates[visualOrder[runEnd - 1]] !=
            phIsolates[visualOrder[runEnd]]) {
          break;
        }
        if (runDir != textDirection) {
          final int prevLogical = visualOrder[runEnd - 1];
          final int currLogical = visualOrder[runEnd];
          final int lo = math.min(prevLogical, currLogical);
          final int hi = math.max(prevLogical, currLogical);
          if (hasStrongDirInRange(
            plainText,
            placeholderOffsets[groupStart + lo] + 1,
            placeholderOffsets[groupStart + hi],
            textDirection,
          )) {
            break;
          }
        }
        runEnd++;
      }
      if (runDir != textDirection && runEnd - runStart > 1) {
        _reverseIntRange(visualOrder, runStart, runEnd);
      }
      runStart = runEnd;
    }
    for (int k = 0; k < visualOrder.length; k++) {
      assignedSlot[visualOrder[k]] = remSlots[k];
    }
  }

  bool nonIdentity = false;
  for (int i = 0; i < m; i++) {
    final int targetGlobalSlot = visualSlots[assignedSlot[i]].globalSlotIndex;
    sigmaOut[groupStart + i] = targetGlobalSlot;
    if (targetGlobalSlot != groupStart + i) {
      nonIdentity = true;
    }
  }
  return nonIdentity;
}

final class _NeighborBox {
  const _NeighborBox({required this.box, required this.isNumericCluster});

  final ui.TextBox box;
  final bool isNumericCluster;
}

bool _isSameRunNeighbor(_NeighborBox neighbor, TextDirection placeholderDir) =>
    neighbor.box.direction == placeholderDir ||
    (placeholderDir == TextDirection.rtl && neighbor.isNumericCluster);

/// Returns whether two [PlaceholderDimensions] lists have equal elements.
bool placeholderDimensionsEqual(
  List<PlaceholderDimensions>? a,
  List<PlaceholderDimensions> b,
) {
  if (a == null || a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// Reorders [logicalDims] by `σ` so slot `σ[i]` receives logical child `i`'s
/// dimensions.
List<PlaceholderDimensions> permutePlaceholderDimensions(
  List<PlaceholderDimensions> logicalDims,
  List<int> sigma,
) {
  final List<PlaceholderDimensions> permuted = List<PlaceholderDimensions>.of(
    logicalDims,
    growable: false,
  );
  final int count = math.min(logicalDims.length, sigma.length);
  for (int i = 0; i < count; i++) {
    final int slotIndex = sigma[i];
    if (slotIndex >= 0 && slotIndex < permuted.length) {
      permuted[slotIndex] = logicalDims[i];
    }
  }
  return permuted;
}

/// Returns whether SkParagraph's laid-out placeholder [boxes] still match the
/// widths and line assignments expected by [sigma].
bool rtlBoxesMatchPermutation({
  required List<ui.TextBox> boxes,
  required List<int> sigma,
  required List<PlaceholderDimensions> logicalDims,
  required List<int>? slotLines,
  required List<double>? lineTops,
  required List<double>? lineBottoms,
}) {
  if (boxes.length != sigma.length) {
    return false;
  }
  for (int i = 0; i < sigma.length; i++) {
    final int slotIndex = sigma[i];
    if (slotIndex < 0 || slotIndex >= boxes.length) {
      return false;
    }
    final ui.TextBox slot = boxes[slotIndex];
    final double expectedWidth = logicalDims[i].size.width;
    if (((slot.right - slot.left) - expectedWidth).abs() > 0.5) {
      return false;
    }
  }
  if (slotLines != null &&
      lineTops != null &&
      lineBottoms != null &&
      slotLines.length == boxes.length) {
    for (int k = 0; k < boxes.length; k++) {
      final int line = slotLines[k];
      if (line < 0 || line >= lineTops.length || line >= lineBottoms.length) {
        return false;
      }
      final double midY = (boxes[k].top + boxes[k].bottom) * 0.5;
      if (midY < lineTops[line] - 0.5 || midY > lineBottoms[line] + 0.5) {
        return false;
      }
    }
  }
  return true;
}

/// Returns whether any hard-break line in [plainText] contains two or more
/// of the placeholders at [placeholderOffsets], ascending offsets in
/// [plainText].
bool hasHardLineWithMultiplePlaceholders(
  String plainText,
  List<int> placeholderOffsets,
) {
  for (int k = 1; k < placeholderOffsets.length; k++) {
    final int from = placeholderOffsets[k - 1];
    final int to = placeholderOffsets[k];
    final int newline = plainText.indexOf('\n', from);
    if (newline < 0 || newline > to) {
      return true;
    }
  }
  return false;
}

/// Returns the ascending UTF-16 offsets of every `U+FFFC` placeholder in
/// [plainText].
List<int> collectPlaceholderOffsets(String plainText) {
  final List<int> offsets = <int>[];
  for (int i = 0; i < plainText.length; i++) {
    if (plainText.codeUnitAt(i) == PlaceholderSpan.placeholderCodeUnit) {
      offsets.add(i);
    }
  }
  return offsets;
}

const double _kPlaceholderEdgeTolerance = 2.0;

final class _IndexedPlaceholderBox {
  const _IndexedPlaceholderBox({
    required this.box,
    required this.globalSlotIndex,
  });

  final ui.TextBox box;
  final int globalSlotIndex;
}

final class _SlotAnchorCandidate {
  const _SlotAnchorCandidate({
    required this.logicalIndex,
    required this.slotIndex,
    required this.hits,
    required this.edgeErr,
    required this.preferRightSlot,
  });

  final int logicalIndex;
  final int slotIndex;
  final int hits;
  final double edgeErr;
  final bool preferRightSlot;
}

void _reverseIntRange(List<int> list, int start, int end) {
  int left = start;
  int right = end - 1;
  while (left < right) {
    final int tmp = list[left];
    list[left] = list[right];
    list[right] = tmp;
    left++;
    right--;
  }
}

/// Prefilter admitting every UTF-16 code unit that can belong to an R, AL, or
/// AN bidirectional code point.
bool isPotentialRtlCodeUnit(int cu) {
  if (cu < 0x0590) {
    return false;
  }
  return cu <= 0x08FF ||
      cu == 0x200F ||
      cu == 0x202B ||
      cu == 0x202E ||
      cu == 0x2067 ||
      (cu >= 0xFB1D && cu <= 0xFDFF) ||
      (cu >= 0xFE70 && cu <= 0xFEFF) ||
      cu == 0xD802 ||
      cu == 0xD803 ||
      cu == 0xD83A ||
      cu == 0xD83B;
}

/// Returns whether [text] contains any code unit matching
/// [isPotentialRtlCodeUnit].
bool hasRtlCodeUnit(String text) => hasRtlCodeUnitInRange(text, 0, text.length);

/// Returns whether `text[start..end)` contains any code unit matching
/// [isPotentialRtlCodeUnit].
bool hasRtlCodeUnitInRange(String text, int start, int end) {
  for (int i = start; i < end; i++) {
    if (isPotentialRtlCodeUnit(text.codeUnitAt(i))) {
      return true;
    }
  }
  return false;
}

/// The bidi scopes the engine's inserted isolate and override controls open
/// over a paragraph's layout text, for the placeholder permutation.
///
/// Scope 0 is the paragraph: `[0, length)` in the paragraph's direction. An
/// inserted LRI, RLI, LRO or RLO opens a scope at the code unit after it; an
/// inserted PDI closes the innermost open isolate and every scope opened
/// inside it, an inserted PDF the innermost open override, and a scope left
/// open closes at the text's end. A control the engine did not insert, and
/// an inserted pop with nothing to close, is ordinary text to the tree.
/// Scopes are listed in opening order, so they nest by index.
final class _BidiScopeTree {
  _BidiScopeTree._(
    this._starts,
    this._ends,
    this._directions,
    this._overrides,
    this._isolates,
    this._controls,
  );

  /// The first offset inside each scope.
  final List<int> _starts;

  /// The offset of each scope's closing control, or the text's length.
  final List<int> _ends;

  final List<TextDirection> _directions;
  final List<bool> _overrides;

  /// The isolate holding each scope: the scope itself for an isolate, the
  /// isolate an override sits in, and 0 for the paragraph.
  final List<int> _isolates;

  /// The scope each inserted control in the tree opens or closes, by the
  /// control's layout offset.
  final Map<int, int> _controls;

  /// Builds the tree for [text] from the controls at [insertedOffsets], or
  /// returns `null` when no inserted code unit is an isolate, override or
  /// pop control.
  static _BidiScopeTree? build(
    String text,
    Int32List? insertedOffsets,
    TextDirection paragraphDirection,
  ) {
    if (insertedOffsets == null) {
      return null;
    }
    final int length = text.length;
    bool any = false;
    for (final int offset in insertedOffsets) {
      if (offset >= 0 &&
          offset < length &&
          _isScopeControlCodeUnit(text.codeUnitAt(offset))) {
        any = true;
        break;
      }
    }
    if (!any) {
      return null;
    }
    assert(() {
      _debugRtlScopeTreeBuildCount++;
      return true;
    }());
    final List<int> starts = <int>[0];
    final List<int> ends = <int>[length];
    final List<TextDirection> directions = <TextDirection>[paragraphDirection];
    final List<bool> overrides = <bool>[false];
    final List<int> isolates = <int>[0];
    final Map<int, int> controls = <int, int>{};
    final List<int> open = <int>[];
    for (final int offset in insertedOffsets) {
      if (offset < 0 || offset >= length) {
        continue;
      }
      final int cu = text.codeUnitAt(offset);
      switch (cu) {
        case 0x2066 || 0x2067 || 0x202D || 0x202E:
          final int scope = starts.length;
          final bool isolate = cu == 0x2066 || cu == 0x2067;
          starts.add(offset + 1);
          ends.add(length);
          directions.add(
            cu == 0x2067 || cu == 0x202E
                ? TextDirection.rtl
                : TextDirection.ltr,
          );
          overrides.add(!isolate);
          isolates.add(
            isolate ? scope : (open.isEmpty ? 0 : isolates[open.last]),
          );
          controls[offset] = scope;
          open.add(scope);
        case 0x2069:
          int k = open.length - 1;
          while (k >= 0 && overrides[open[k]]) {
            k--;
          }
          if (k < 0) {
            continue;
          }
          for (int j = k; j < open.length; j++) {
            ends[open[j]] = offset;
          }
          controls[offset] = open[k];
          open.length = k;
        case 0x202C:
          if (open.isEmpty || !overrides[open.last]) {
            continue;
          }
          final int scope = open.removeLast();
          ends[scope] = offset;
          controls[offset] = scope;
      }
    }
    return _BidiScopeTree._(
      starts,
      ends,
      directions,
      overrides,
      isolates,
      controls,
    );
  }

  /// The deepest scope holding [offset].
  int innermostAt(int offset) {
    for (int k = _starts.length - 1; k > 0; k--) {
      if (_starts[k] <= offset && offset < _ends[k]) {
        return k;
      }
    }
    return 0;
  }

  /// The first offset inside [scope].
  int startOf(int scope) => _starts[scope];

  /// The offset where [scope]'s content ends.
  int endOf(int scope) => _ends[scope];

  TextDirection directionOf(int scope) => _directions[scope];

  /// Whether [scope] forces its direction on everything in it.
  bool isOverride(int scope) => _overrides[scope];

  /// The isolate holding [scope].
  int isolateOf(int scope) => _isolates[scope];

  /// Whether [offset] holds an inserted control that opens or closes a
  /// scope of the tree.
  bool isControl(int offset) => _controls.containsKey(offset);

  /// The offset of the control opening the scope that the control at
  /// [offset] closes, or [offset] when it closes none.
  int openerBefore(int offset) {
    final int? scope = _controls[offset];
    if (scope == null || _starts[scope] - 1 == offset) {
      return offset;
    }
    return _starts[scope] - 1;
  }

  /// The offset of the control closing the scope that the control at
  /// [offset] opens (the text's length when it closes there), or [offset]
  /// when it opens none.
  int closerAfter(int offset) {
    final int? scope = _controls[offset];
    if (scope == null || _starts[scope] - 1 != offset) {
      return offset;
    }
    return _ends[scope];
  }
}

/// Whether [cu] is LRI, RLI, LRO, RLO, PDF or PDI.
bool _isScopeControlCodeUnit(int cu) =>
    cu == 0x2066 ||
    cu == 0x2067 ||
    cu == 0x2069 ||
    cu == 0x202C ||
    cu == 0x202D ||
    cu == 0x202E;

bool _isBidiControlCodeUnit(int cu) =>
    cu == 0x200E ||
    cu == 0x200F ||
    cu == 0x061C ||
    (cu >= 0x202A && cu <= 0x202E) ||
    (cu >= 0x2066 && cu <= 0x2069);

/// The direction the placeholder at [phOffset] takes inside its innermost
/// scope `[scopeStart, scopeEnd)`, whose direction is [scopeDirection]: the
/// direction of the strong context on both sides when they agree, and
/// [scopeDirection] otherwise.
///
/// The scans stay inside the scope, and each scope of [scopes] nested in it
/// is one neutral object they step over.
TextDirection _resolvePlaceholderDirection(
  String plainText,
  int phOffset,
  int scopeStart,
  int scopeEnd,
  TextDirection scopeDirection,
  _BidiScopeTree? scopes,
) {
  final int paragraph = scopeDirection == TextDirection.rtl ? -1 : 1;
  int prevContext = 0;
  int strongBefore = 0;
  for (int i = phOffset - 1; i >= scopeStart; i--) {
    if (scopes != null) {
      final int opener = scopes.openerBefore(i);
      if (opener != i) {
        i = opener;
        continue;
      }
    }
    final int cu = plainText.codeUnitAt(i);
    if (cu == 0x0A) {
      break;
    }
    int cp = cu;
    if (cu >= 0xDC00 && cu <= 0xDFFF && i > 0) {
      final int high = plainText.codeUnitAt(i - 1);
      if (high >= 0xD800 && high <= 0xDBFF) {
        cp = 0x10000 + ((high - 0xD800) << 10) + (cu - 0xDC00);
        i--;
      }
    }
    if (prevContext == 0) {
      prevContext = neutralContextDirection(cp);
      if (prevContext == 0) {
        continue;
      }
    }
    strongBefore = firstStrongDirection(cp);
    if (strongBefore != 0) {
      break;
    }
  }
  final int europeanNumber = strongBefore != 0 ? strongBefore : paragraph;
  final int prevStrong = prevContext == neutralContextEuropeanNumber
      ? europeanNumber
      : prevContext;

  int nextStrong = 0;
  for (int i = phOffset + 1; i < scopeEnd; i++) {
    if (scopes != null) {
      final int closer = scopes.closerAfter(i);
      if (closer != i) {
        i = closer;
        continue;
      }
    }
    final int cu = plainText.codeUnitAt(i);
    if (cu == 0x0A) {
      break;
    }
    int cp = cu;
    if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < scopeEnd) {
      final int low = plainText.codeUnitAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        cp = 0x10000 + ((cu - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    final int context = neutralContextDirection(cp);
    if (context != 0) {
      nextStrong = context == neutralContextEuropeanNumber
          ? europeanNumber
          : context;
      break;
    }
  }

  if (prevStrong != 0 && prevStrong == nextStrong) {
    return prevStrong < 0 ? TextDirection.rtl : TextDirection.ltr;
  }
  return scopeDirection;
}

/// Returns whether [plainText] between [start] and [end] holds a line break or
/// a code point whose `neutralContextDirection` matches [targetDir]; European
/// numbers match neither direction.
bool hasStrongDirInRange(
  String plainText,
  int start,
  int end,
  TextDirection targetDir,
) {
  final int want = targetDir == TextDirection.rtl ? -1 : 1;
  for (int i = start; i < end; i++) {
    final int cu = plainText.codeUnitAt(i);
    if (cu == 0x0A) {
      return true;
    }
    int cp = cu;
    if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < end) {
      final int low = plainText.codeUnitAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        cp = 0x10000 + ((cu - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    if (neutralContextDirection(cp) == want) {
      return true;
    }
  }
  return false;
}

bool _isDigitCodeUnit(int cu) =>
    (cu >= 0x30 && cu <= 0x39) ||
    (cu >= 0x0660 && cu <= 0x0669) ||
    (cu >= 0x06F0 && cu <= 0x06F9);

bool _isNumericSeparatorCodeUnit(int cu) =>
    cu == 0x2E || cu == 0x2C || cu == 0x3A || cu == 0x066B || cu == 0x066C;

ui.TextBox? _unionLineBoxes(
  List<ui.TextBox> boxes,
  double lineTop,
  double lineBottom,
) {
  double? minLeft;
  double? minTop;
  double? maxRight;
  double? maxBottom;
  TextDirection? dir;
  for (final ui.TextBox box in boxes) {
    final double midY = (box.top + box.bottom) * 0.5;
    if (midY < lineTop - 0.5 || midY > lineBottom + 0.5) {
      continue;
    }
    if ((box.right - box.left).abs() <= 0.01) {
      continue;
    }
    minLeft = minLeft == null ? box.left : math.min(minLeft, box.left);
    minTop = minTop == null ? box.top : math.min(minTop, box.top);
    maxRight = maxRight == null ? box.right : math.max(maxRight, box.right);
    maxBottom = maxBottom == null
        ? box.bottom
        : math.max(maxBottom, box.bottom);
    dir ??= box.direction;
  }
  if (minLeft == null || dir == null) {
    return null;
  }
  return ui.TextBox.fromLTRBD(minLeft, minTop!, maxRight!, maxBottom!, dir);
}

/// The nearest visible box on the placeholder's line before [endExclusive]
/// and at or after [prevStop], skipping bidi controls; `null` at a line
/// break, off the line, or at a control of [scopes], which bounds a scope
/// nested in the placeholder's own and is never a glyph neighbour.
_NeighborBox? _findPrevVisibleBox(
  TextPainter probe,
  String plainText,
  int prevStop,
  int endExclusive,
  double lineTop,
  double lineBottom,
  _BidiScopeTree? scopes,
) {
  int end = endExclusive;
  while (end > prevStop &&
      _isBidiControlCodeUnit(plainText.codeUnitAt(end - 1))) {
    if (scopes != null && scopes.isControl(end - 1)) {
      return null;
    }
    end--;
  }
  if (end <= prevStop || plainText.codeUnitAt(end - 1) == 0x0A) {
    return null;
  }
  if (_isDigitCodeUnit(plainText.codeUnitAt(end - 1))) {
    int clusterStart = end - 1;
    while (clusterStart > prevStop) {
      final int cu = plainText.codeUnitAt(clusterStart - 1);
      if (_isDigitCodeUnit(cu)) {
        clusterStart--;
      } else if (_isNumericSeparatorCodeUnit(cu) &&
          clusterStart - 2 >= prevStop &&
          _isDigitCodeUnit(plainText.codeUnitAt(clusterStart - 2))) {
        clusterStart -= 2;
      } else {
        break;
      }
    }
    final List<ui.TextBox> clusterBoxes = probe.getBoxesForSelection(
      TextSelection(baseOffset: clusterStart, extentOffset: end),
      boxHeightStyle: ui.BoxHeightStyle.max,
    );
    final ui.TextBox? union = _unionLineBoxes(
      clusterBoxes,
      lineTop,
      lineBottom,
    );
    if (union != null) {
      return _NeighborBox(box: union, isNumericCluster: true);
    }
  }
  int start = end - 1;
  int steps = 0;
  while (start >= prevStop && steps < 32) {
    steps++;
    if (plainText.codeUnitAt(start) == 0x0A ||
        (scopes != null && scopes.isControl(start))) {
      return null;
    }
    final List<ui.TextBox> boxes = probe.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
      boxHeightStyle: ui.BoxHeightStyle.max,
    );
    if (boxes.isNotEmpty) {
      final ui.TextBox box = boxes.first;
      final double midY = (box.top + box.bottom) * 0.5;
      if (midY < lineTop - 0.5 || midY > lineBottom + 0.5) {
        return null;
      }
      if ((box.right - box.left).abs() > 0.01) {
        return _NeighborBox(box: box, isNumericCluster: false);
      }
      end = start;
      while (end > prevStop &&
          _isBidiControlCodeUnit(plainText.codeUnitAt(end - 1))) {
        if (scopes != null && scopes.isControl(end - 1)) {
          return null;
        }
        end--;
      }
      if (end <= prevStop || plainText.codeUnitAt(end - 1) == 0x0A) {
        return null;
      }
      start = end - 1;
      continue;
    }
    start--;
  }
  return null;
}

/// The nearest visible box on the placeholder's line at or after
/// [startInclusive] and before [nextStop], skipping bidi controls; `null` at
/// a line break, off the line, or at a control of [scopes], which bounds a
/// scope nested in the placeholder's own and is never a glyph neighbour.
_NeighborBox? _findNextVisibleBox(
  TextPainter probe,
  String plainText,
  int startInclusive,
  int nextStop,
  double lineTop,
  double lineBottom,
  _BidiScopeTree? scopes,
) {
  int start = startInclusive;
  while (start < nextStop &&
      _isBidiControlCodeUnit(plainText.codeUnitAt(start))) {
    if (scopes != null && scopes.isControl(start)) {
      return null;
    }
    start++;
  }
  if (start >= nextStop || plainText.codeUnitAt(start) == 0x0A) {
    return null;
  }
  if (_isDigitCodeUnit(plainText.codeUnitAt(start))) {
    int clusterEnd = start + 1;
    while (clusterEnd < nextStop) {
      final int cu = plainText.codeUnitAt(clusterEnd);
      if (_isDigitCodeUnit(cu)) {
        clusterEnd++;
      } else if (_isNumericSeparatorCodeUnit(cu) &&
          clusterEnd + 1 < nextStop &&
          _isDigitCodeUnit(plainText.codeUnitAt(clusterEnd + 1))) {
        clusterEnd += 2;
      } else {
        break;
      }
    }
    final List<ui.TextBox> clusterBoxes = probe.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: clusterEnd),
      boxHeightStyle: ui.BoxHeightStyle.max,
    );
    final ui.TextBox? union = _unionLineBoxes(
      clusterBoxes,
      lineTop,
      lineBottom,
    );
    if (union != null) {
      return _NeighborBox(box: union, isNumericCluster: true);
    }
  }
  int end = start + 1;
  int steps = 0;
  while (end <= nextStop && steps < 32) {
    steps++;
    if (plainText.codeUnitAt(end - 1) == 0x0A ||
        (scopes != null && scopes.isControl(end - 1))) {
      return null;
    }
    final List<ui.TextBox> boxes = probe.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
      boxHeightStyle: ui.BoxHeightStyle.max,
    );
    if (boxes.isNotEmpty) {
      final ui.TextBox box = boxes.first;
      final double midY = (box.top + box.bottom) * 0.5;
      if (midY < lineTop - 0.5 || midY > lineBottom + 0.5) {
        return null;
      }
      if ((box.right - box.left).abs() > 0.01) {
        return _NeighborBox(box: box, isNumericCluster: false);
      }
      start = end;
      while (start < nextStop &&
          _isBidiControlCodeUnit(plainText.codeUnitAt(start))) {
        if (scopes != null && scopes.isControl(start)) {
          return null;
        }
        start++;
      }
      if (start >= nextStop || plainText.codeUnitAt(start) == 0x0A) {
        return null;
      }
      end = start + 1;
      continue;
    }
    end++;
  }
  return null;
}
