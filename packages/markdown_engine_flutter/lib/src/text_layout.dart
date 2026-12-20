import 'dart:math' as math;
import 'dart:typed_data' show Int32List;
import 'dart:ui'
    as ui
    show BoxHeightStyle, BoxWidthStyle, GlyphInfo, LineMetrics, TextBox;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/rendering.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode_bidi.dart'
    show
        firstStrongDirection,
        neutralContextDirection,
        neutralContextEuropeanNumber;

import 'code_tab_stops.dart' show layoutCodeTabStopsText;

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
final class MarkdownMirroredText {
  MarkdownMirroredText._(this._painter);

  final TextPainter _painter;

  /// Paints the copy onto [canvas] with its top-left corner at [offset].
  void paint(Canvas canvas, Offset offset) => _painter.paint(canvas, offset);

  /// Whether the painter behind the copy has been disposed, which
  /// [MarkdownTextLayout.releaseMirror] does.
  @visibleForTesting
  bool get debugDisposed => _painter.debugDisposed;

  /// The copy's boxes covering UTF-16 range `[start, end)`.
  List<ui.TextBox> boxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) => _painter.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
    boxHeightStyle: boxHeightStyle,
    boxWidthStyle: boxWidthStyle,
  );
}

/// The width [paragraph] lays its text out at under a box width of
/// [maxWidth]: [maxWidth] when the text wraps or ends in an ellipsis, and no
/// limit otherwise.
double paragraphLayoutMaxWidth(RenderParagraph paragraph, double maxWidth) =>
    paragraph.softWrap || paragraph.overflow == TextOverflow.ellipsis
    ? maxWidth
    : double.infinity;

/// Gives [painter] the layout inputs of [paragraph]: its alignment,
/// direction, text scaler, maximum lines, ellipsis, locale, strut, width
/// basis and height behaviour, and [dimensions] as its placeholder
/// dimensions when they are not `null`.
///
/// The one owner of a paragraph's layout inputs for every painter that lays
/// out a copy of its text. The caller sets [painter]'s text first, since the
/// placeholder dimensions are checked against it, and lays it out after,
/// with [paragraphLayoutMaxWidth] as the width rule.
void configureParagraphPainter(
  TextPainter painter,
  RenderParagraph paragraph, {
  required List<PlaceholderDimensions>? dimensions,
}) {
  painter
    ..textAlign = paragraph.textAlign
    ..textDirection = paragraph.textDirection
    ..textScaler = paragraph.textScaler
    ..maxLines = paragraph.maxLines
    ..ellipsis = paragraph.overflow == TextOverflow.ellipsis ? '\u2026' : null
    ..locale = paragraph.locale
    ..strutStyle = paragraph.strutStyle
    ..textWidthBasis = paragraph.textWidthBasis
    ..textHeightBehavior = paragraph.textHeightBehavior;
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
      _paragraph,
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
    configureParagraphPainter(probe, paragraph, dimensions: probeDims);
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
