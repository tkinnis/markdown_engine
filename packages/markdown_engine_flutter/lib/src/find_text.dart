import 'dart:typed_data' show Int32List;

import 'package:flutter/foundation.dart' show immutable;
import 'package:markdown_engine/markdown_engine.dart' show MarkdownRenderedText;
// The find text reads the core atom kind enum and rendered-atom triples
// without adding public core API.
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
// ignore: implementation_imports
import 'package:markdown_engine/src/rendered_text.dart' show renderedAtomsOf;

import 'delegates.dart' show MarkdownBuilderDelegates;

final Int32List _emptyEdges = Int32List(0);

/// GitHub find-in-page rules per [AtomKind].
///
/// Each entry specifies whether find reaches drawn text inside the atom and
/// whether the atom's boundaries act as find edges that no match may cross.
const Map<AtomKind, ({bool reachesDrawnText, bool endsAreEdges})> kGitHubFind =
    <AtomKind, ({bool reachesDrawnText, bool endsAreEdges})>{
      AtomKind.none: (reachesDrawnText: true, endsAreEdges: false),
      AtomKind.kbd: (reachesDrawnText: true, endsAreEdges: true),
      AtomKind.quoteMark: (reachesDrawnText: false, endsAreEdges: false),
      AtomKind.inlineMath: (reachesDrawnText: true, endsAreEdges: true),
      AtomKind.displayMath: (reachesDrawnText: true, endsAreEdges: true),
      AtomKind.mermaidFence: (reachesDrawnText: true, endsAreEdges: true),
      AtomKind.unclosedMermaidFence: (
        reachesDrawnText: true,
        endsAreEdges: true,
      ),
      AtomKind.image: (reachesDrawnText: false, endsAreEdges: true),
      AtomKind.picture: (reachesDrawnText: false, endsAreEdges: true),
      AtomKind.floatedImage: (reachesDrawnText: false, endsAreEdges: true),
    };

/// Immutable view drawing choices deciding which graphics replace their
/// rendered source text in [MarkdownFindText].
///
/// Images contribute no find characters regardless of builder configuration,
/// so this type carries no image flag.
@immutable
final class MarkdownFindDrawing {
  /// Creates a [MarkdownFindDrawing].
  const MarkdownFindDrawing({
    required this.inlineMath,
    required this.displayMath,
    required this.diagrams,
  });

  /// Drawing choices matching `const MarkdownBuilderDelegates()`.
  static const MarkdownFindDrawing defaultDrawing = MarkdownFindDrawing(
    inlineMath: true,
    displayMath: true,
    diagrams: true,
  );

  /// Whether inline math is drawn by the built-in formula renderer.
  final bool inlineMath;

  /// Whether display math is drawn by the built-in formula renderer.
  final bool displayMath;

  /// Whether Mermaid fences are drawn by the built-in diagram renderer.
  final bool diagrams;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownFindDrawing &&
          inlineMath == other.inlineMath &&
          displayMath == other.displayMath &&
          diagrams == other.diagrams;

  @override
  int get hashCode => Object.hash(inlineMath, displayMath, diagrams);

  @override
  String toString() =>
      'MarkdownFindDrawing(inlineMath: $inlineMath, '
      'displayMath: $displayMath, diagrams: $diagrams)';
}

/// Returns the [MarkdownFindDrawing] implied by [delegates].
MarkdownFindDrawing findDrawingOf(MarkdownBuilderDelegates delegates) =>
    MarkdownFindDrawing(
      inlineMath:
          delegates.enableBuiltInMath && delegates.mathInlineBuilder == null,
      displayMath:
          delegates.enableBuiltInMath && delegates.mathBlockBuilder == null,
      diagrams:
          delegates.enableBuiltInMermaid && delegates.diagramBuilder == null,
    );

/// Package-internal carrier supplying optional drawn text and internal edge
/// offsets for formulas and diagrams during [buildFindText].
@immutable
final class MarkdownGraphicTexts {
  /// Creates a [MarkdownGraphicTexts] carrier.
  const MarkdownGraphicTexts({this.formula, this.diagramLabels});

  /// Carrier supplying no drawn text for formulas or diagrams.
  const MarkdownGraphicTexts.empty() : formula = null, diagramLabels = null;

  /// Optional lookup returning the drawn token text and internal edge offsets
  /// (relative to the returned text) for a formula rendered `slice`.
  final ({String text, Int32List internalEdges}) Function(
    String slice, {
    required bool display,
  })?
  formula;

  /// Optional lookup returning the drawn label strings for a Mermaid diagram
  /// rendered `slice`, or `null` when unknown.
  final List<String>? Function(String slice, {required bool unclosed})?
  diagramLabels;
}

/// One contiguous correspondence between a rendered-text slice and a find-text
/// slice inside a [MarkdownFindText].
///
/// Segments with [AtomKind.none] represent 1:1 literal text slices where
/// `renderedEnd - renderedStart == findEnd - findStart`. Any other [kind]
/// represents an atom whose rendered slice was replaced in [MarkdownFindText].
@immutable
final class MarkdownFindSegment {
  /// Creates a [MarkdownFindSegment].
  const MarkdownFindSegment({
    required this.renderedStart,
    required this.renderedEnd,
    required this.findStart,
    required this.findEnd,
    required this.kind,
  });

  /// Inclusive UTF-16 start offset in the block's rendered text.
  final int renderedStart;

  /// Exclusive UTF-16 end offset in the block's rendered text.
  final int renderedEnd;

  /// Inclusive UTF-16 start offset in [MarkdownFindText.text].
  final int findStart;

  /// Exclusive UTF-16 end offset in [MarkdownFindText.text].
  final int findEnd;

  /// [AtomKind.none] for a 1:1 literal text slice, or the replaced atom's kind.
  final AtomKind kind;
}

/// Find text of one top-level block, paired with its rendered-offset mapping
/// and sorted edge offsets.
@immutable
final class MarkdownFindText {
  /// Creates a [MarkdownFindText].
  const MarkdownFindText({
    required this.text,
    required this.renderedLength,
    required this.segments,
    required this.edges,
  });

  /// UTF-16 string searched by `MarkdownController.find`.
  final String text;

  /// Length of the source [MarkdownRenderedText.text] in UTF-16 code units.
  final int renderedLength;

  /// Contiguous rendered-to-find segments covering `[0, renderedLength)` and
  /// `[0, text.length)`, or empty on the identity fast path when no atom slice
  /// was replaced.
  final List<MarkdownFindSegment> segments;

  /// Sorted, unique find-text offsets in `[0, text.length]` that no match may
  /// strictly cross.
  final Int32List edges;

  /// Returns whether any edge lies strictly inside `(start, end)` in `O(log e)`.
  bool hasEdgeStrictlyInside(int start, int end) {
    if (edges.isEmpty || end - start <= 1) {
      return false;
    }
    int low = 0;
    int high = edges.length;
    while (low < high) {
      final int mid = (low + high) >>> 1;
      if (edges[mid] <= start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low < edges.length && edges[low] < end;
  }

  /// Maps a UTF-16 [findOffset] in [text] to its rendered-text offset.
  ///
  /// Offsets inside a 1:1 literal text segment map linearly; offsets inside a
  /// non-empty replaced graphic segment map to that segment's rendered start.
  int toRendered(int findOffset) {
    final int clamped = findOffset < 0
        ? 0
        : (findOffset > text.length ? text.length : findOffset);
    if (segments.isEmpty) {
      return clamped;
    }
    if (text.isEmpty) {
      return 0;
    }
    if (clamped == text.length) {
      return renderedLength;
    }
    int low = 0;
    int high = segments.length;
    while (low < high) {
      final int mid = (low + high) >>> 1;
      if (segments[mid].findEnd <= clamped) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low >= segments.length) {
      return renderedLength;
    }
    final MarkdownFindSegment seg = segments[low];
    if (seg.kind == AtomKind.none) {
      return seg.renderedStart + (clamped - seg.findStart);
    }
    return seg.renderedStart;
  }

  /// Invokes [onRange] for every contiguous 1:1 literal rendered-text range
  /// covered by `[findStart, findEnd)` in [text].
  void forEachTextRenderedRange(
    int findStart,
    int findEnd,
    void Function(int renderedStart, int renderedEnd) onRange,
  ) {
    final int start = findStart < 0
        ? 0
        : (findStart > text.length ? text.length : findStart);
    final int end = findEnd < start
        ? start
        : (findEnd > text.length ? text.length : findEnd);
    if (start >= end) {
      return;
    }
    if (segments.isEmpty) {
      onRange(start, end);
      return;
    }
    int low = 0;
    int high = segments.length;
    while (low < high) {
      final int mid = (low + high) >>> 1;
      if (segments[mid].findEnd <= start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    for (int i = low; i < segments.length; i++) {
      final MarkdownFindSegment seg = segments[i];
      if (seg.findStart >= end) {
        break;
      }
      if (seg.kind != AtomKind.none || seg.findStart == seg.findEnd) {
        continue;
      }
      final int lo = start > seg.findStart ? start : seg.findStart;
      final int hi = end < seg.findEnd ? end : seg.findEnd;
      if (lo < hi) {
        onRange(
          seg.renderedStart + (lo - seg.findStart),
          seg.renderedStart + (hi - seg.findStart),
        );
      }
    }
  }
}

final class _Replacement {
  const _Replacement({
    required this.renderedStart,
    required this.renderedEnd,
    required this.text,
    required this.internalEdges,
    required this.kind,
  });

  final int renderedStart;
  final int renderedEnd;
  final String text;
  final Int32List internalEdges;
  final AtomKind kind;
}

bool _replacesAtom(AtomKind kind, MarkdownFindDrawing drawing) {
  if (!kGitHubFind[kind]!.reachesDrawnText) {
    return true;
  }
  return switch (kind) {
    AtomKind.inlineMath => drawing.inlineMath,
    AtomKind.displayMath => drawing.displayMath,
    AtomKind.mermaidFence || AtomKind.unclosedMermaidFence => drawing.diagrams,
    AtomKind.none ||
    AtomKind.kbd ||
    AtomKind.quoteMark ||
    AtomKind.image ||
    AtomKind.picture ||
    AtomKind.floatedImage => false,
  };
}

({String text, Int32List internalEdges}) _replacementFor(
  String renderedText,
  int start,
  int end,
  AtomKind kind,
  MarkdownGraphicTexts texts,
) {
  if (!kGitHubFind[kind]!.reachesDrawnText) {
    return (text: '', internalEdges: _emptyEdges);
  }
  switch (kind) {
    case AtomKind.inlineMath:
    case AtomKind.displayMath:
      final ({String text, Int32List internalEdges}) Function(
        String slice, {
        required bool display,
      })?
      formula = texts.formula;
      if (formula == null) {
        return (text: '', internalEdges: _emptyEdges);
      }
      return formula(
        renderedText.substring(start, end),
        display: kind == AtomKind.displayMath,
      );
    case AtomKind.mermaidFence:
    case AtomKind.unclosedMermaidFence:
      final List<String>? Function(String slice, {required bool unclosed})?
      diagramLabels = texts.diagramLabels;
      if (diagramLabels == null) {
        return (text: '', internalEdges: _emptyEdges);
      }
      final List<String>? labels = diagramLabels(
        renderedText.substring(start, end),
        unclosed: kind == AtomKind.unclosedMermaidFence,
      );
      if (labels == null || labels.isEmpty) {
        return (text: '', internalEdges: _emptyEdges);
      }
      if (labels.length == 1) {
        return (text: labels.first, internalEdges: _emptyEdges);
      }
      final StringBuffer buf = StringBuffer();
      final Int32List internal = Int32List((labels.length - 1) * 2);
      int edgeIndex = 0;
      for (int i = 0; i < labels.length; i++) {
        if (i > 0) {
          internal[edgeIndex++] = buf.length;
          buf.writeCharCode(0x0A);
          internal[edgeIndex++] = buf.length;
        }
        buf.write(labels[i]);
      }
      return (text: buf.toString(), internalEdges: internal);
    case AtomKind.none:
    case AtomKind.kbd:
    case AtomKind.quoteMark:
    case AtomKind.image:
    case AtomKind.picture:
    case AtomKind.floatedImage:
      return (text: '', internalEdges: _emptyEdges);
  }
}

/// Builds the [MarkdownFindText] for [rendered] under [drawing] and optional
/// [texts].
///
/// Plain prose blocks with no recorded atoms take the zero-copy identity path.
MarkdownFindText buildFindText(
  MarkdownRenderedText rendered,
  MarkdownFindDrawing drawing, [
  MarkdownGraphicTexts texts = const MarkdownGraphicTexts.empty(),
]) {
  final Int32List atoms = renderedAtomsOf(rendered);
  if (atoms.isEmpty) {
    return MarkdownFindText(
      text: rendered.text,
      renderedLength: rendered.length,
      segments: const <MarkdownFindSegment>[],
      edges: _emptyEdges,
    );
  }

  final String renderedText = rendered.text;
  final int renderedLen = rendered.length;
  List<_Replacement>? replacements;
  List<int>? keptEdgeStarts;
  List<int>? keptEdgeEnds;
  int activeReplacedEnd = -1;

  for (int i = 0; i < atoms.length; i += 3) {
    final int aStart = atoms[i];
    final int aEnd = atoms[i + 1];
    final AtomKind kind = AtomKind.values[atoms[i + 2]];
    if (aStart < activeReplacedEnd) {
      continue;
    }
    if (_replacesAtom(kind, drawing)) {
      final ({String text, Int32List internalEdges}) rep = _replacementFor(
        renderedText,
        aStart,
        aEnd,
        kind,
        texts,
      );
      (replacements ??= <_Replacement>[]).add(
        _Replacement(
          renderedStart: aStart,
          renderedEnd: aEnd,
          text: rep.text,
          internalEdges: rep.internalEdges,
          kind: kind,
        ),
      );
      if (aEnd > activeReplacedEnd) {
        activeReplacedEnd = aEnd;
      }
    } else if (kGitHubFind[kind]!.endsAreEdges) {
      (keptEdgeStarts ??= <int>[]).add(aStart);
      (keptEdgeEnds ??= <int>[]).add(aEnd);
    }
  }

  if (replacements == null) {
    final List<int> rawEdges = <int>[...?keptEdgeStarts, ...?keptEdgeEnds];
    return MarkdownFindText(
      text: renderedText,
      renderedLength: renderedLen,
      segments: const <MarkdownFindSegment>[],
      edges: _packUniqueSortedEdges(rawEdges, renderedLen),
    );
  }

  final StringBuffer out = StringBuffer();
  final List<MarkdownFindSegment> segments = <MarkdownFindSegment>[];
  final List<int> rawEdges = <int>[];
  int cursor = 0;

  for (int i = 0; i < replacements.length; i++) {
    final _Replacement rep = replacements[i];
    if (rep.renderedStart > cursor) {
      final int segFindStart = out.length;
      out.write(renderedText.substring(cursor, rep.renderedStart));
      segments.add(
        MarkdownFindSegment(
          renderedStart: cursor,
          renderedEnd: rep.renderedStart,
          findStart: segFindStart,
          findEnd: out.length,
          kind: AtomKind.none,
        ),
      );
    }
    final int repFindStart = out.length;
    if (rep.text.isNotEmpty) {
      out.write(rep.text);
    }
    final int repFindEnd = out.length;
    segments.add(
      MarkdownFindSegment(
        renderedStart: rep.renderedStart,
        renderedEnd: rep.renderedEnd,
        findStart: repFindStart,
        findEnd: repFindEnd,
        kind: rep.kind,
      ),
    );
    if (kGitHubFind[rep.kind]!.endsAreEdges) {
      rawEdges.add(repFindStart);
      if (repFindEnd != repFindStart) {
        rawEdges.add(repFindEnd);
      }
      final Int32List internal = rep.internalEdges;
      for (int e = 0; e < internal.length; e++) {
        final int edge = repFindStart + internal[e];
        rawEdges.add(
          edge < repFindStart
              ? repFindStart
              : (edge > repFindEnd ? repFindEnd : edge),
        );
      }
    }
    cursor = rep.renderedEnd;
  }

  if (cursor < renderedLen) {
    final int segFindStart = out.length;
    out.write(renderedText.substring(cursor, renderedLen));
    segments.add(
      MarkdownFindSegment(
        renderedStart: cursor,
        renderedEnd: renderedLen,
        findStart: segFindStart,
        findEnd: out.length,
        kind: AtomKind.none,
      ),
    );
  }

  final String findString = out.toString();
  final int findLen = findString.length;

  if (keptEdgeStarts != null) {
    for (int i = 0; i < keptEdgeStarts.length; i++) {
      rawEdges.add(
        _mapRenderedOffsetToFind(
          segments,
          renderedLen,
          findLen,
          keptEdgeStarts[i],
          isEnd: false,
        ),
      );
    }
  }
  if (keptEdgeEnds != null) {
    for (int i = 0; i < keptEdgeEnds.length; i++) {
      rawEdges.add(
        _mapRenderedOffsetToFind(
          segments,
          renderedLen,
          findLen,
          keptEdgeEnds[i],
          isEnd: true,
        ),
      );
    }
  }

  return MarkdownFindText(
    text: findString,
    renderedLength: renderedLen,
    segments: List<MarkdownFindSegment>.unmodifiable(segments),
    edges: _packUniqueSortedEdges(rawEdges, findLen),
  );
}

int _mapRenderedOffsetToFind(
  List<MarkdownFindSegment> segments,
  int renderedLength,
  int findLength,
  int renderedOffset, {
  required bool isEnd,
}) {
  if (renderedOffset <= 0) {
    return 0;
  }
  if (renderedOffset >= renderedLength) {
    return findLength;
  }
  if (!isEnd) {
    int low = 0;
    int high = segments.length;
    while (low < high) {
      final int mid = (low + high) >>> 1;
      if (segments[mid].renderedEnd <= renderedOffset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low >= segments.length) {
      return findLength;
    }
    final MarkdownFindSegment seg = segments[low];
    if (seg.kind == AtomKind.none) {
      return seg.findStart + (renderedOffset - seg.renderedStart);
    }
    return seg.findStart;
  }
  int low = 0;
  int high = segments.length;
  while (low < high) {
    final int mid = (low + high) >>> 1;
    if (segments[mid].renderedStart < renderedOffset) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  final int idx = low - 1;
  if (idx < 0) {
    return 0;
  }
  final MarkdownFindSegment seg = segments[idx];
  if (seg.kind == AtomKind.none) {
    return seg.findStart + (renderedOffset - seg.renderedStart);
  }
  return seg.findEnd;
}

Int32List _packUniqueSortedEdges(List<int> raw, int maxOffset) {
  if (raw.isEmpty) {
    return _emptyEdges;
  }
  raw.sort();
  int unique = 0;
  int prev = -1;
  for (int i = 0; i < raw.length; i++) {
    final int v = raw[i] < 0 ? 0 : (raw[i] > maxOffset ? maxOffset : raw[i]);
    if (v != prev) {
      raw[unique++] = v;
      prev = v;
    }
  }
  final Int32List out = Int32List(unique);
  for (int i = 0; i < unique; i++) {
    out[i] = raw[i];
  }
  return out;
}
