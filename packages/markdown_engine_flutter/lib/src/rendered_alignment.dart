import 'dart:math' as math;
import 'dart:typed_data' show Int32List;

import 'package:flutter/widgets.dart'
    show Element, LocalKey, PlaceholderSpan, RenderObjectElement;
// The aligner tags and pairs inline placeholder slots using core's AtomKind
// without expanding the public core API.
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;

import 'fast_text.dart' show MarkdownTextLeaf;

/// The U+FFFC code unit a paragraph's text carries for each inline widget.
const String markdownPlaceholderCharacter = '￼';

final Int32List _noAtoms = Int32List(0);

/// Package-internal key attached to the root widget of an inline placeholder
/// child whose inline step carries a non-[AtomKind.none] atom kind.
///
/// Equality compares [kind] so stateful placeholder roots (such as inline
/// links, math widgets, and images) retain their element state across
/// rebuilds. Flutter's `RichText` wraps each `WidgetSpan` child in its own
/// per-placeholder `Semantics` element, so sibling placeholders of the same
/// [AtomKind] within one paragraph do not share a parent element.
final class MarkdownAtomKey extends LocalKey {
  /// Creates a [MarkdownAtomKey] tagging an inline placeholder with [kind].
  const MarkdownAtomKey(this.kind);

  /// The [AtomKind] of the inline step that produced this placeholder.
  final AtomKind kind;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is MarkdownAtomKey && other.kind == kind;

  @override
  int get hashCode => Object.hash(MarkdownAtomKey, kind);

  @override
  String toString() => '[MarkdownAtomKey($kind)]';
}

/// Returns the [AtomKind] of the inline placeholder rooted at
/// [placeholderChild].
///
/// Walks the single-child element chain starting at [placeholderChild]
/// (stepping through Flutter's `WidgetSpan` wrapper elements) and returns the
/// [MarkdownAtomKey.kind] of the first keyed widget met. Stops and returns
/// [AtomKind.none] when reaching a [MarkdownTextLeaf] render object or an
/// element with zero or multiple children.
AtomKind atomKindOfPlaceholder(Element placeholderChild) {
  Element? current = placeholderChild;
  while (current != null) {
    if (current.widget.key case final MarkdownAtomKey key) {
      return key.kind;
    }
    if (current is RenderObjectElement &&
        current.renderObject is MarkdownTextLeaf) {
      return AtomKind.none;
    }
    Element? onlyChild;
    int childCount = 0;
    current.visitChildren((Element child) {
      childCount++;
      if (childCount == 1) {
        onlyChild = child;
      }
    });
    if (childCount != 1) {
      return AtomKind.none;
    }
    current = onlyChild;
  }
  return AtomKind.none;
}

/// One text leaf or formula stand-in submitted to [placeNestedPieces].
final class LeafPiece {
  /// Creates a [LeafPiece] from its content text and placeholder [slots].
  const LeafPiece(
    this.contentText,
    this.slots, {
    this.isFormula = false,
    this.placeholderOffsets,
  });

  /// Content text of the leaf (with `U+FFFC` for each inline placeholder), or
  /// `''` for a formula stand-in.
  final String contentText;

  /// Placeholder slots corresponding one-to-one with the placeholders of
  /// [contentText], in document order.
  final List<PlaceholderSlot> slots;

  /// The offsets in [contentText] of the leaf's placeholders, strictly
  /// ascending (`MarkdownTextLeaf.leafPlaceholders`), or `null` to take every
  /// `U+FFFC` of [contentText] as one. A `U+FFFC` at no listed offset is
  /// text and places as text.
  final List<int>? placeholderOffsets;

  /// Whether this piece is an inline formula anchored directly at its
  /// enclosing [AtomKind.inlineMath] atom rather than matched by text search.
  final bool isFormula;
}

/// One inline placeholder slot inside a [LeafPiece].
final class PlaceholderSlot {
  /// Creates a [PlaceholderSlot] tagged with [kind] and holding [pieces].
  const PlaceholderSlot(this.kind, this.pieces);

  /// Atom kind read via [atomKindOfPlaceholder] from the placeholder's child.
  final AtomKind kind;

  /// Nested pieces drawn inside this placeholder, in document order.
  final List<LeafPiece> pieces;
}

/// Top-level graphic block (display math or Mermaid diagram) anchored at an
/// exact rendered range `[start, end)`.
final class GraphicAnchor {
  /// Creates a [GraphicAnchor].
  const GraphicAnchor(this.blockId, this.start, this.end, this.target);

  /// Block identifier of the graphic block.
  final String blockId;

  /// Inclusive UTF-16 start offset in the block's rendered text.
  final int start;

  /// Exclusive UTF-16 end offset in the block's rendered text.
  final int end;

  /// Caller-owned target associated with this graphic block.
  final Object target;
}

final class _LeafSubPiece {
  const _LeafSubPiece(this.leafStart, this.leafEnd, this.renderedStart);

  final int leafStart;
  final int leafEnd;
  final int renderedStart;

  int get renderedEnd => renderedStart + (leafEnd - leafStart);
}

/// Placement of one [LeafPiece] inside a block's rendered text, produced by
/// [placeNestedPieces].
final class PlacedPiece {
  const PlacedPiece._(
    this.renderedStart,
    this.renderedEnd,
    this.perPlaceholder,
    this._subPieces,
  );

  /// Inclusive UTF-16 start offset of this piece in the block's rendered text.
  final int renderedStart;

  /// Exclusive UTF-16 end offset of this piece in the block's rendered text.
  final int renderedEnd;

  /// Placement for each placeholder slot of this piece, in slot order.
  ///
  /// An entry is `null` when that slot did not place; an empty list represents
  /// a slot that placed with no nested pieces (such as an image or an error
  /// formula).
  final List<List<PlacedPiece>?> perPlaceholder;

  final List<_LeafSubPiece> _subPieces;

  /// Maps content [offset] in this leaf to its UTF-16 rendered offset.
  ///
  /// An offset inside a placeholder run maps to the start of that run when
  /// [isEnd] is `false`, and to its end when [isEnd] is `true`.
  int toRendered(int offset, {required bool isEnd}) {
    int flat = 0;
    for (int i = 0; i < _subPieces.length; i++) {
      final _LeafSubPiece piece = _subPieces[i];
      if (offset < piece.leafStart) {
        break;
      }
      if (offset <= piece.leafEnd) {
        return piece.renderedStart + (offset - piece.leafStart);
      }
      flat = i + 1;
    }
    if (isEnd) {
      return flat < _subPieces.length
          ? _subPieces[flat].renderedStart
          : renderedEnd;
    }
    return flat > 0 ? _subPieces[flat - 1].renderedEnd : renderedStart;
  }

  /// Maps the rendered range `[renderedStart, renderedEnd)` to the literal
  /// content ranges `(start, end)` of this leaf that it covers.
  List<(int, int)> toLeafRanges(int renderedStart, int renderedEnd) {
    final List<(int, int)> out = <(int, int)>[];
    for (int i = 0; i < _subPieces.length; i++) {
      final _LeafSubPiece piece = _subPieces[i];
      final int lo = math.max(renderedStart, piece.renderedStart);
      final int hi = math.min(renderedEnd, piece.renderedEnd);
      if (lo < hi) {
        out.add((
          piece.leafStart + (lo - piece.renderedStart),
          piece.leafStart + (hi - piece.renderedStart),
        ));
      }
    }
    return out;
  }
}

/// One run of leaf text that equals a run of the block's rendered text.
final class _Piece {
  const _Piece(this.leaf, this.leafStart, this.leafEnd, this.renderedStart);

  final int leaf;
  final int leafStart;
  final int leafEnd;
  final int renderedStart;

  int get renderedEnd => renderedStart + (leafEnd - leafStart);
}

/// The unique placement of a block's text leaves inside the block's rendered
/// text, created by [alignLeavesToRenderedText].
///
/// A leaf's text is split at each inline-widget placeholder into pieces; the
/// text between pieces is a wildcard that is mapped to the whole of its run
/// and never painted.
final class RenderedAlignment {
  RenderedAlignment._(this._renderedLength, this._pieces, this._firstPiece);

  final int _renderedLength;
  final List<_Piece> _pieces;

  /// For each leaf, the index in [_pieces] of its first piece, or of the next
  /// piece after it when it has none.
  final List<int> _firstPiece;

  /// Number of leaves this alignment was created for.
  int get leafCount => _firstPiece.length;

  int _pieceEnd(int leaf) =>
      leaf + 1 < _firstPiece.length ? _firstPiece[leaf + 1] : _pieces.length;

  /// Maps [offset] in the text of [leaf] to an offset in the rendered text.
  ///
  /// An offset inside a wildcard run maps to the start of the run for a start
  /// edge, and to the end of the run when [isEnd] is `true`.
  int toRendered(int leaf, int offset, {required bool isEnd}) {
    final int first = _firstPiece[leaf];
    final int end = _pieceEnd(leaf);
    int flat = first;
    for (int i = first; i < end; i++) {
      final _Piece piece = _pieces[i];
      if (offset < piece.leafStart) {
        break;
      }
      if (offset <= piece.leafEnd) {
        return piece.renderedStart + (offset - piece.leafStart);
      }
      flat = i + 1;
    }
    if (isEnd) {
      return flat < _pieces.length
          ? _pieces[flat].renderedStart
          : _renderedLength;
    }
    return flat > 0 ? _pieces[flat - 1].renderedEnd : 0;
  }

  /// Maps the rendered range `[renderedStart, renderedEnd)` to the ranges of
  /// [leaf]'s text it covers, as `(start, end)` pairs in leaf offsets. Wildcard
  /// runs are never part of a result.
  List<(int, int)> toLeafRanges(int leaf, int renderedStart, int renderedEnd) {
    final List<(int, int)> out = <(int, int)>[];
    final int end = _pieceEnd(leaf);
    for (int i = _firstPiece[leaf]; i < end; i++) {
      final _Piece piece = _pieces[i];
      final int lo = math.max(renderedStart, piece.renderedStart);
      final int hi = math.min(renderedEnd, piece.renderedEnd);
      if (lo < hi) {
        out.add((
          piece.leafStart + (lo - piece.renderedStart),
          piece.leafStart + (hi - piece.renderedStart),
        ));
      }
    }
    return out;
  }
}

bool _isInlineAtomKind(AtomKind kind) => switch (kind) {
  AtomKind.kbd ||
  AtomKind.inlineMath ||
  AtomKind.image ||
  AtomKind.picture ||
  AtomKind.floatedImage => true,
  AtomKind.none ||
  AtomKind.displayMath ||
  AtomKind.mermaidFence ||
  AtomKind.unclosedMermaidFence ||
  AtomKind.quoteMark => false,
};

AtomKind? _inlineAtomKindInRange(Int32List atoms, int offset, int lo, int hi) {
  final int aStart = atoms[offset];
  final int aEnd = atoms[offset + 1];
  if (aStart < lo || aEnd > hi) {
    return null;
  }
  final int kindIdx = atoms[offset + 2];
  if (kindIdx < 0 || kindIdx >= AtomKind.values.length) {
    return null;
  }
  final AtomKind kind = AtomKind.values[kindIdx];
  return _isInlineAtomKind(kind) ? kind : null;
}

bool _hasInlineAtomInRange(
  Int32List atoms,
  int atomStart,
  int atomEnd,
  int lo,
  int hi,
) {
  for (int i = atomStart; i < atomEnd; i += 3) {
    if (atoms[i] > hi) {
      break;
    }
    if (_inlineAtomKindInRange(atoms, i, lo, hi) != null) {
      return true;
    }
  }
  return false;
}

int _countDescendantInlineAtomSlots(PlaceholderSlot slot) {
  int count = 0;
  for (final LeafPiece piece in slot.pieces) {
    for (final PlaceholderSlot child in piece.slots) {
      if (_isInlineAtomKind(child.kind)) {
        count++;
      }
      count += _countDescendantInlineAtomSlots(child);
    }
  }
  return count;
}

final class _ParsedLeaf {
  const _ParsedLeaf(this.items, this.placeholderCount);

  /// Sequence of literal slices `(leafStart, leafEnd)` with `leafStart >= 0`
  /// and placeholder markers `(-1, slotIndex)`.
  final List<(int, int)> items;
  final int placeholderCount;
}

/// [text] split at its placeholders: the code units at [placeholders] when
/// the leaf names them (each must be a `U+FFFC` of [text], strictly
/// ascending, or the leaf does not place), else every `U+FFFC` of [text].
_ParsedLeaf _parseLeafContent(String text, List<int>? placeholders) {
  final List<(int, int)> items = <(int, int)>[];
  if (placeholders != null) {
    int start = 0;
    for (int i = 0; i < placeholders.length; i++) {
      final int at = placeholders[i];
      if (at < start ||
          at >= text.length ||
          text.codeUnitAt(at) != PlaceholderSpan.placeholderCodeUnit) {
        return const _ParsedLeaf(<(int, int)>[], -1);
      }
      if (at > start) {
        items.add((start, at));
      }
      items.add((-1, i));
      start = at + 1;
    }
    if (text.length > start) {
      items.add((start, text.length));
    }
    return _ParsedLeaf(items, placeholders.length);
  }
  int placeholderCount = 0;
  int start = 0;
  while (start <= text.length) {
    final int ph = text.indexOf(markdownPlaceholderCharacter, start);
    if (ph < 0) {
      if (text.length > start) {
        items.add((start, text.length));
      }
      break;
    }
    if (ph > start) {
      items.add((start, ph));
    }
    items.add((-1, placeholderCount));
    placeholderCount++;
    start = ph + 1;
  }
  return _ParsedLeaf(items, placeholderCount);
}

({List<int> offsets, List<int> intervalIndices})? _placeLiteralsInIntervals(
  String rendered,
  List<(int, int)> intervals,
  List<String> texts,
) {
  final int count = texts.length;
  if (count == 0) {
    return (offsets: const <int>[], intervalIndices: const <int>[]);
  }
  if (intervals.isEmpty) {
    return null;
  }
  final List<int> left = List<int>.filled(count, 0);
  final List<int> leftIv = List<int>.filled(count, 0);
  int iv = 0;
  int cursor = intervals[0].$1;
  for (int i = 0; i < count; i++) {
    final String piece = texts[i];
    final int len = piece.length;
    bool found = false;
    while (iv < intervals.length) {
      final int ivEnd = intervals[iv].$2;
      if (cursor + len <= ivEnd) {
        final int at = rendered.indexOf(piece, cursor);
        if (at >= 0 && at + len <= ivEnd) {
          left[i] = at;
          leftIv[i] = iv;
          cursor = at + len;
          found = true;
          break;
        }
      }
      iv++;
      if (iv < intervals.length) {
        cursor = intervals[iv].$1;
      }
    }
    if (!found) {
      return null;
    }
  }

  iv = intervals.length - 1;
  int limit = intervals[iv].$2;
  for (int i = count - 1; i >= 0; i--) {
    final String piece = texts[i];
    final int len = piece.length;
    bool found = false;
    while (iv >= 0) {
      final int ivStart = intervals[iv].$1;
      final int maxStart = limit - len;
      if (maxStart >= ivStart) {
        final int at = rendered.lastIndexOf(piece, maxStart);
        if (at >= ivStart) {
          if (at != left[i]) {
            return null;
          }
          limit = at;
          found = true;
          break;
        }
      }
      iv--;
      if (iv >= 0) {
        limit = intervals[iv].$2;
      }
    }
    if (!found) {
      return null;
    }
  }
  return (offsets: left, intervalIndices: leftIv);
}

final class _AtomSpan {
  _AtomSpan({
    required this.start,
    required this.end,
    required this.kind,
    required this.childAtomStart,
    required this.childAtomEnd,
  });

  final int start;
  final int end;
  final AtomKind kind;
  final int childAtomStart;
  int childAtomEnd;
}

sealed class _SlotHandle {
  int resolvedStart = 0;
  int resolvedEnd = 0;
}

final class _AnchoredSlot extends _SlotHandle {
  _AnchoredSlot(this.slot, this.atomIndex);

  final PlaceholderSlot slot;
  final int atomIndex;
  List<PlacedPiece>? placed;
}

final class _GapLiteral {
  _GapLiteral(this.owner, this.leafStart, this.leafEnd, this.text);

  final _NoneSlotNode owner;
  final int leafStart;
  final int leafEnd;
  final String text;
  int placedStart = -1;
}

final class _NoneSlotNode extends _SlotHandle {
  _NoneSlotNode(this.slot, this.firstGapIndex);

  final PlaceholderSlot slot;
  final int firstGapIndex;
  int lastGapIndex = 0;
  bool invalid = false;
  final List<_ParsedLeaf> parsedLeaves = <_ParsedLeaf>[];
  final List<List<_SlotHandle>> leafChildren = <List<_SlotHandle>>[];
  final List<List<_GapLiteral>> leafLiterals = <List<_GapLiteral>>[];
}

typedef _RunSlotResult = ({List<PlacedPiece>? placed, int start, int end});

List<_RunSlotResult> _placeSlotRun(
  String rendered,
  int runStart,
  int runEnd,
  List<PlaceholderSlot> runSlots,
  Int32List atoms,
  int atomStart,
  int atomEnd,
) {
  final List<_AnchoredSlot> anchoredSlots = <_AnchoredSlot>[];
  final List<List<_GapLiteral>> gapLiterals = <List<_GapLiteral>>[
    <_GapLiteral>[],
  ];

  _SlotHandle collect(PlaceholderSlot slot) {
    if (slot.kind != AtomKind.none) {
      final _AnchoredSlot entry = _AnchoredSlot(slot, anchoredSlots.length);
      anchoredSlots.add(entry);
      gapLiterals.add(<_GapLiteral>[]);
      return entry;
    }
    final _NoneSlotNode node = _NoneSlotNode(slot, gapLiterals.length - 1);
    final List<_ParsedLeaf> parsedList = <_ParsedLeaf>[];
    for (final LeafPiece leaf in slot.pieces) {
      if (leaf.isFormula) {
        node.invalid = true;
        break;
      }
      final _ParsedLeaf parsed = _parseLeafContent(
        leaf.contentText,
        leaf.placeholderOffsets,
      );
      if (parsed.placeholderCount != leaf.slots.length) {
        node.invalid = true;
        break;
      }
      parsedList.add(parsed);
    }
    if (node.invalid) {
      node.lastGapIndex = gapLiterals.length - 1;
      return node;
    }
    for (int li = 0; li < slot.pieces.length; li++) {
      final LeafPiece leaf = slot.pieces[li];
      final _ParsedLeaf parsed = parsedList[li];
      node.parsedLeaves.add(parsed);
      final List<_SlotHandle> children = <_SlotHandle>[];
      final List<_GapLiteral> literals = <_GapLiteral>[];
      for (final (int a, int b) in parsed.items) {
        if (a == -1) {
          children.add(collect(leaf.slots[b]));
        } else {
          final _GapLiteral lit = _GapLiteral(
            node,
            a,
            b,
            leaf.contentText.substring(a, b),
          );
          literals.add(lit);
          gapLiterals.last.add(lit);
        }
      }
      node.leafChildren.add(children);
      node.leafLiterals.add(literals);
    }
    node.lastGapIndex = gapLiterals.length - 1;
    return node;
  }

  final List<_SlotHandle> topHandles = <_SlotHandle>[
    for (final PlaceholderSlot slot in runSlots) collect(slot),
  ];

  final List<_AtomSpan> outerAtoms = <_AtomSpan>[];
  int activeKbdEnd = -1;
  int activeKbdAbsorbed = 0;
  int activeKbdBudget = 0;
  for (int i = atomStart; i < atomEnd; i += 3) {
    final int aStart = atoms[i];
    if (aStart > runEnd) {
      break;
    }
    final AtomKind? kind = _inlineAtomKindInRange(atoms, i, runStart, runEnd);
    if (kind == null) {
      continue;
    }
    final int aEnd = atoms[i + 1];
    if (activeKbdEnd >= 0 &&
        (aStart < activeKbdEnd ||
            (aStart == activeKbdEnd &&
                aEnd == activeKbdEnd &&
                activeKbdAbsorbed < activeKbdBudget))) {
      outerAtoms.last.childAtomEnd = i + 3;
      activeKbdAbsorbed++;
      continue;
    }
    outerAtoms.add(
      _AtomSpan(
        start: aStart,
        end: aEnd,
        kind: kind,
        childAtomStart: i + 3,
        childAtomEnd: i + 3,
      ),
    );
    activeKbdAbsorbed = 0;
    if (kind == AtomKind.kbd) {
      activeKbdEnd = aEnd;
      final int slotIndex = outerAtoms.length - 1;
      activeKbdBudget = slotIndex < anchoredSlots.length
          ? _countDescendantInlineAtomSlots(anchoredSlots[slotIndex].slot)
          : 0;
    } else {
      activeKbdEnd = -1;
      activeKbdBudget = 0;
    }
  }

  if (outerAtoms.length != anchoredSlots.length) {
    return List<_RunSlotResult>.filled(runSlots.length, (
      placed: null,
      start: runStart,
      end: runEnd,
    ));
  }
  for (int i = 0; i < outerAtoms.length; i++) {
    if (outerAtoms[i].kind != anchoredSlots[i].slot.kind) {
      return List<_RunSlotResult>.filled(runSlots.length, (
        placed: null,
        start: runStart,
        end: runEnd,
      ));
    }
  }

  for (int i = 0; i < anchoredSlots.length; i++) {
    final _AnchoredSlot entry = anchoredSlots[i];
    final _AtomSpan atom = outerAtoms[i];
    final PlaceholderSlot slot = entry.slot;
    entry.resolvedStart = atom.start;
    entry.resolvedEnd = atom.end;
    switch (atom.kind) {
      case AtomKind.kbd:
        entry.placed = _placeLevelNonNull(
          rendered,
          atom.start,
          atom.end,
          slot.pieces,
          atoms,
          atom.childAtomStart,
          atom.childAtomEnd,
        );
      case AtomKind.inlineMath:
        if (slot.pieces.isEmpty) {
          entry.placed = const <PlacedPiece>[];
        } else if (slot.pieces.length == 1 && slot.pieces[0].isFormula) {
          entry.placed = slot.pieces[0].slots.isEmpty
              ? <PlacedPiece>[
                  PlacedPiece._(
                    atom.start,
                    atom.end,
                    const <List<PlacedPiece>?>[],
                    const <_LeafSubPiece>[],
                  ),
                ]
              : null;
        } else {
          entry.placed = _placeLevelNonNull(
            rendered,
            atom.start,
            atom.end,
            slot.pieces,
            atoms,
            atom.childAtomStart,
            atom.childAtomEnd,
          );
        }
      case AtomKind.image:
      case AtomKind.picture:
      case AtomKind.floatedImage:
        entry.placed = slot.pieces.isEmpty ? const <PlacedPiece>[] : null;
      case AtomKind.none:
      case AtomKind.displayMath:
      case AtomKind.mermaidFence:
      case AtomKind.unclosedMermaidFence:
      case AtomKind.quoteMark:
        entry.placed = null;
    }
  }

  final int gapCount = outerAtoms.length + 1;
  final List<int> gapStarts = List<int>.filled(gapCount, runStart);
  final List<int> gapEnds = List<int>.filled(gapCount, runEnd);
  for (int g = 0; g < gapCount; g++) {
    final int gStart = g == 0 ? runStart : outerAtoms[g - 1].end;
    final int gEnd = g < outerAtoms.length ? outerAtoms[g].start : runEnd;
    gapStarts[g] = gStart;
    gapEnds[g] = gEnd;
    final List<_GapLiteral> lits = gapLiterals[g];
    if (lits.isEmpty) {
      continue;
    }
    final ({List<int> offsets, List<int> intervalIndices})? placedGap =
        _placeLiteralsInIntervals(
          rendered,
          <(int, int)>[(gStart, gEnd)],
          <String>[for (final _GapLiteral l in lits) l.text],
        );
    if (placedGap == null) {
      for (final _GapLiteral l in lits) {
        l.owner.invalid = true;
      }
    } else {
      for (int j = 0; j < lits.length; j++) {
        lits[j].placedStart = placedGap.offsets[j];
      }
    }
  }

  List<PlacedPiece>? buildHandle(_SlotHandle handle) {
    switch (handle) {
      case _AnchoredSlot():
        return handle.placed;
      case _NoneSlotNode():
        if (handle.invalid) {
          handle.resolvedStart = gapStarts[handle.firstGapIndex];
          handle.resolvedEnd = gapEnds[handle.lastGapIndex];
          return null;
        }
        final List<PlacedPiece> placedLeaves = <PlacedPiece>[];
        for (int li = 0; li < handle.parsedLeaves.length; li++) {
          final _ParsedLeaf parsed = handle.parsedLeaves[li];
          final List<_SlotHandle> children = handle.leafChildren[li];
          final List<_GapLiteral> lits = handle.leafLiterals[li];
          final List<List<PlacedPiece>?> perPh =
              List<List<PlacedPiece>?>.filled(children.length, null);
          for (int ci = 0; ci < children.length; ci++) {
            perPh[ci] = buildHandle(children[ci]);
          }
          final List<_LeafSubPiece> subPieces = <_LeafSubPiece>[
            for (final _GapLiteral l in lits)
              _LeafSubPiece(l.leafStart, l.leafEnd, l.placedStart),
          ];
          int? firstStart;
          int? lastEnd;
          int litCursor = 0;
          int childCursor = 0;
          for (final (int a, int _) in parsed.items) {
            final int itemStart;
            final int itemEnd;
            if (a == -1) {
              final _SlotHandle child = children[childCursor++];
              itemStart = child.resolvedStart;
              itemEnd = child.resolvedEnd;
            } else {
              final _GapLiteral lit = lits[litCursor++];
              itemStart = lit.placedStart;
              itemEnd = lit.placedStart + (lit.leafEnd - lit.leafStart);
            }
            firstStart ??= itemStart;
            lastEnd = itemEnd;
          }
          final int rStart = firstStart ?? gapStarts[handle.firstGapIndex];
          final int rEnd = lastEnd ?? gapEnds[handle.lastGapIndex];
          placedLeaves.add(
            PlacedPiece._(
              rStart,
              rEnd < rStart ? rStart : rEnd,
              perPh,
              subPieces,
            ),
          );
        }
        if (placedLeaves.isNotEmpty) {
          handle.resolvedStart = placedLeaves.first.renderedStart;
          handle.resolvedEnd = placedLeaves.last.renderedEnd;
        } else {
          handle.resolvedStart = gapStarts[handle.firstGapIndex];
          handle.resolvedEnd = gapEnds[handle.lastGapIndex];
        }
        return placedLeaves;
    }
  }

  return <_RunSlotResult>[
    for (final _SlotHandle handle in topHandles)
      (
        placed: buildHandle(handle),
        start: handle.resolvedStart,
        end: handle.resolvedEnd,
      ),
  ];
}

final class _TopLiteral {
  _TopLiteral(this.leafIndex, this.leafStart, this.leafEnd, this.text);

  final int leafIndex;
  final int leafStart;
  final int leafEnd;
  final String text;
  int placedStart = 0;
  int intervalIndex = 0;

  int get placedEnd => placedStart + (leafEnd - leafStart);
}

final class _TopSlotRef {
  const _TopSlotRef(this.leafIndex, this.slotIndex, this.slot);

  final int leafIndex;
  final int slotIndex;
  final PlaceholderSlot slot;
}

List<PlacedPiece>? _placeLevelNonNull(
  String rendered,
  int from,
  int to,
  List<LeafPiece> pieces,
  Int32List atoms,
  int atomStart,
  int atomEnd,
) {
  final List<PlacedPiece?>? raw = _placeLevel(
    rendered,
    from,
    to,
    pieces,
    <(int, int)>[(from, to)],
    atoms,
    atomStart,
    atomEnd,
  );
  if (raw == null) {
    return null;
  }
  final List<PlacedPiece> out = <PlacedPiece>[];
  for (final PlacedPiece? p in raw) {
    if (p == null) {
      return null;
    }
    out.add(p);
  }
  return out;
}

List<PlacedPiece?>? _placeLevel(
  String rendered,
  int from,
  int to,
  List<LeafPiece> pieces,
  List<(int, int)> intervals,
  Int32List atoms,
  int atomStart,
  int atomEnd,
) {
  if (pieces.isEmpty) {
    return const <PlacedPiece?>[];
  }
  final List<_ParsedLeaf> parsedLeaves = <_ParsedLeaf>[];
  final List<_TopLiteral> allLiterals = <_TopLiteral>[];
  final List<List<_TopLiteral>> leafLiterals = <List<_TopLiteral>>[];
  for (int li = 0; li < pieces.length; li++) {
    final LeafPiece leaf = pieces[li];
    if (leaf.isFormula) {
      return null;
    }
    final _ParsedLeaf parsed = _parseLeafContent(
      leaf.contentText,
      leaf.placeholderOffsets,
    );
    if (parsed.placeholderCount != leaf.slots.length) {
      return null;
    }
    parsedLeaves.add(parsed);
    final List<_TopLiteral> lits = <_TopLiteral>[];
    for (final (int a, int b) in parsed.items) {
      if (a >= 0) {
        final _TopLiteral lit = _TopLiteral(
          li,
          a,
          b,
          leaf.contentText.substring(a, b),
        );
        lits.add(lit);
        allLiterals.add(lit);
      }
    }
    leafLiterals.add(lits);
  }

  final ({List<int> offsets, List<int> intervalIndices})? placedLits =
      _placeLiteralsInIntervals(rendered, intervals, <String>[
        for (final _TopLiteral l in allLiterals) l.text,
      ]);
  if (placedLits == null) {
    return null;
  }
  for (int i = 0; i < allLiterals.length; i++) {
    allLiterals[i]
      ..placedStart = placedLits.offsets[i]
      ..intervalIndex = placedLits.intervalIndices[i];
  }

  final List<List<List<PlacedPiece>?>> perLeafPerSlot =
      <List<List<PlacedPiece>?>>[
        for (int li = 0; li < pieces.length; li++)
          List<List<PlacedPiece>?>.filled(pieces[li].slots.length, null),
      ];
  final List<List<(int, int)>> perLeafSlotSpans = <List<(int, int)>>[
    for (int li = 0; li < pieces.length; li++)
      List<(int, int)>.filled(pieces[li].slots.length, (from, to)),
  ];

  void applyRun(List<_TopSlotRef> runRefs, int runStart, int runEnd) {
    if (runRefs.isEmpty) {
      return;
    }
    final List<_RunSlotResult> results = _placeSlotRun(
      rendered,
      runStart,
      runEnd,
      <PlaceholderSlot>[for (final _TopSlotRef r in runRefs) r.slot],
      atoms,
      atomStart,
      atomEnd,
    );
    for (int i = 0; i < runRefs.length; i++) {
      final _TopSlotRef ref = runRefs[i];
      final _RunSlotResult res = results[i];
      perLeafPerSlot[ref.leafIndex][ref.slotIndex] = res.placed;
      perLeafSlotSpans[ref.leafIndex][ref.slotIndex] = (res.start, res.end);
    }
  }

  void flushRun(
    List<_TopSlotRef> runRefs,
    _TopLiteral? prevLit,
    _TopLiteral? nextLit,
  ) {
    if (runRefs.isEmpty) {
      return;
    }
    final bool sameInterval =
        intervals.length == 1 ||
        (prevLit != null &&
            nextLit != null &&
            prevLit.intervalIndex == nextLit.intervalIndex);
    if (sameInterval) {
      final int runStart = prevLit != null
          ? prevLit.placedEnd
          : intervals[0].$1;
      final int runEnd = nextLit != null
          ? nextLit.placedStart
          : intervals[intervals.length - 1].$2;
      applyRun(runRefs, runStart, runEnd);
      return;
    }

    final List<_TopSlotRef> leading = <_TopSlotRef>[];
    final List<_TopSlotRef> middle = <_TopSlotRef>[];
    final List<_TopSlotRef> trailing = <_TopSlotRef>[];
    for (final _TopSlotRef ref in runRefs) {
      if (prevLit != null && ref.leafIndex == prevLit.leafIndex) {
        leading.add(ref);
      } else if (nextLit != null && ref.leafIndex == nextLit.leafIndex) {
        trailing.add(ref);
      } else {
        middle.add(ref);
      }
    }
    if (leading.isNotEmpty) {
      applyRun(
        leading,
        prevLit!.placedEnd,
        intervals[prevLit.intervalIndex].$2,
      );
    }
    if (trailing.isNotEmpty) {
      applyRun(
        trailing,
        intervals[nextLit!.intervalIndex].$1,
        nextLit.placedStart,
      );
    }
    if (middle.isNotEmpty) {
      final int startBound = prevLit != null ? prevLit.placedEnd : from;
      final int endBound = nextLit != null ? nextLit.placedStart : to;
      final List<(int, int)> nonEmpty = <(int, int)>[];
      for (final (int ivStart, int ivEnd) in intervals) {
        final int lo = math.max(ivStart, startBound);
        final int hi = math.min(ivEnd, endBound);
        if (lo < hi) {
          nonEmpty.add((lo, hi));
        }
      }
      (int, int)? targetInterval;
      if (nonEmpty.length == 1) {
        targetInterval = nonEmpty[0];
      } else if (nonEmpty.length > 1) {
        (int, int)? candidate;
        int candidateCount = 0;
        for (final (int lo, int hi) in nonEmpty) {
          if (rendered.substring(lo, hi).trim().isNotEmpty ||
              _hasInlineAtomInRange(atoms, atomStart, atomEnd, lo, hi)) {
            candidateCount++;
            candidate = (lo, hi);
          }
        }
        if (candidateCount == 1) {
          targetInterval = candidate;
        }
      }
      if (targetInterval != null) {
        applyRun(middle, targetInterval.$1, targetInterval.$2);
      } else {
        for (final _TopSlotRef ref in middle) {
          perLeafPerSlot[ref.leafIndex][ref.slotIndex] = null;
          perLeafSlotSpans[ref.leafIndex][ref.slotIndex] = (
            startBound,
            endBound,
          );
        }
      }
    }
  }

  _TopLiteral? prevLit;
  int litFlatIdx = 0;
  final List<_TopSlotRef> pendingRun = <_TopSlotRef>[];
  for (int li = 0; li < pieces.length; li++) {
    final LeafPiece leaf = pieces[li];
    final _ParsedLeaf parsed = parsedLeaves[li];
    for (final (int a, int b) in parsed.items) {
      if (a == -1) {
        pendingRun.add(_TopSlotRef(li, b, leaf.slots[b]));
      } else {
        final _TopLiteral nextLit = allLiterals[litFlatIdx++];
        if (pendingRun.isNotEmpty) {
          flushRun(pendingRun, prevLit, nextLit);
          pendingRun.clear();
        }
        prevLit = nextLit;
      }
    }
  }
  if (pendingRun.isNotEmpty) {
    flushRun(pendingRun, prevLit, null);
    pendingRun.clear();
  }

  final List<PlacedPiece?> out = List<PlacedPiece?>.filled(pieces.length, null);
  int leafPrevEnd = from;
  for (int li = 0; li < pieces.length; li++) {
    final _ParsedLeaf parsed = parsedLeaves[li];
    final List<_TopLiteral> lits = leafLiterals[li];
    final List<_LeafSubPiece> subPieces = <_LeafSubPiece>[
      for (final _TopLiteral l in lits)
        _LeafSubPiece(l.leafStart, l.leafEnd, l.placedStart),
    ];
    int? firstStart;
    int? lastEnd;
    int litCursor = 0;
    for (final (int a, int b) in parsed.items) {
      final int itemStart;
      final int itemEnd;
      if (a == -1) {
        final (int s, int e) = perLeafSlotSpans[li][b];
        itemStart = s;
        itemEnd = e;
      } else {
        final _TopLiteral lit = lits[litCursor++];
        itemStart = lit.placedStart;
        itemEnd = lit.placedEnd;
      }
      firstStart ??= itemStart;
      lastEnd = itemEnd;
    }
    int rStart;
    int rEnd;
    if (firstStart != null && lastEnd != null) {
      rStart = firstStart;
      rEnd = lastEnd < firstStart ? firstStart : lastEnd;
    } else {
      rStart = leafPrevEnd;
      int nextStart = to;
      for (int nextLi = li + 1; nextLi < pieces.length; nextLi++) {
        if (leafLiterals[nextLi].isNotEmpty) {
          nextStart = leafLiterals[nextLi].first.placedStart;
          break;
        }
      }
      rEnd = nextStart < rStart ? rStart : nextStart;
    }
    leafPrevEnd = rEnd;
    out[li] = PlacedPiece._(rStart, rEnd, perLeafPerSlot[li], subPieces);
  }
  return out;
}

/// Places nested [pieces] and top-level [anchors] inside `rendered[from..to)` using optional packed rendered [atoms] triples `(start, end, kind.index)`.
///
/// Anchors partition `[from, to)` into free intervals that literal text pieces cannot cross; out-of-order, overlapping, empty, or out-of-bounds anchors make the group unplaced and return `null`. Each leaf's placeholders are the offsets [LeafPiece.placeholderOffsets] names, else every `U+FFFC` of its text. Within each maximal run of adjacent placeholders, outermost inline atoms (`kbd`, `inlineMath`, `image`, `picture`, `floatedImage`) pair one-to-one in order and kind with anchored slots found by descending transparently through [AtomKind.none] slots; an active `kbd` absorbs strictly interior inline atoms as well as trailing zero-length inline atoms up to the descendant inline-atom slot count of its paired `kbd` slot. Literal text pieces of [AtomKind.none] slots place inside the gaps bounded by adjacent anchored atoms, and any failure inside a slot or nested level stays local as `null` in its parent's [PlacedPiece.perPlaceholder].
List<PlacedPiece?>? placeNestedPieces(
  String rendered,
  int from,
  int to,
  List<LeafPiece> pieces,
  List<GraphicAnchor> anchors, {
  Int32List? atoms,
}) {
  if (from < 0 || to < from || to > rendered.length) {
    return null;
  }
  final Int32List effectiveAtoms = atoms ?? _noAtoms;
  if (effectiveAtoms.length % 3 != 0) {
    return null;
  }
  final List<(int, int)> intervals = <(int, int)>[];
  int cursor = from;
  for (final GraphicAnchor anchor in anchors) {
    if (anchor.start >= anchor.end ||
        anchor.start < cursor ||
        anchor.end > to) {
      return null;
    }
    intervals.add((cursor, anchor.start));
    cursor = anchor.end;
  }
  intervals.add((cursor, to));
  return _placeLevel(
    rendered,
    from,
    to,
    pieces,
    intervals,
    effectiveAtoms,
    0,
    effectiveAtoms.length,
  );
}

/// One empty [AtomKind.none] slot for each placeholder of a flat leaf: one per
/// entry of [placeholders] when the leaf names them, else one per `U+FFFC` of
/// [text].
List<PlaceholderSlot> _placeholderSlotsForFlatLeaf(
  String text,
  List<int>? placeholders,
) {
  int count = 0;
  if (placeholders != null) {
    count = placeholders.length;
  } else {
    for (
      int ph = text.indexOf(markdownPlaceholderCharacter);
      ph >= 0;
      ph = text.indexOf(markdownPlaceholderCharacter, ph + 1)
    ) {
      count++;
    }
  }
  if (count == 0) {
    return const <PlaceholderSlot>[];
  }
  return List<PlaceholderSlot>.filled(
    count,
    const PlaceholderSlot(AtomKind.none, <LeafPiece>[]),
  );
}

/// Places [leafTexts], in order, inside [rendered], returning the placement
/// only when it is the only valid one.
///
/// Both a leftmost and a rightmost greedy placement are computed; they agree
/// exactly when no other placement exists, so a leaf is never mapped to text
/// that merely equals its own. Each of [leafTexts] is a leaf's content text,
/// which holds no code unit the engine inserted, so a directional mark in it
/// is one the author typed and places as literal text. [placeholderOffsets],
/// beside [leafTexts], names each leaf's placeholders
/// (`MarkdownTextLeaf.leafPlaceholders`), so a `U+FFFC` the author typed
/// places as literal text too; a missing list, or a `null` entry, takes
/// every `U+FFFC` of that leaf as a placeholder. Returns `null` when a piece
/// is missing or the placement is ambiguous.
RenderedAlignment? alignLeavesToRenderedText(
  String rendered,
  List<String> leafTexts, {
  List<List<int>?>? placeholderOffsets,
}) {
  assert(
    placeholderOffsets == null || placeholderOffsets.length == leafTexts.length,
    'One placeholder list for each leaf.',
  );
  final List<LeafPiece> pieces = <LeafPiece>[
    for (int i = 0; i < leafTexts.length; i++)
      LeafPiece(
        leafTexts[i],
        _placeholderSlotsForFlatLeaf(leafTexts[i], placeholderOffsets?[i]),
        placeholderOffsets: placeholderOffsets?[i],
      ),
  ];
  final List<PlacedPiece?>? placed = placeNestedPieces(
    rendered,
    0,
    rendered.length,
    pieces,
    const <GraphicAnchor>[],
  );
  if (placed == null) {
    return null;
  }
  final List<_Piece> flatPieces = <_Piece>[];
  final List<int> firstPiece = <int>[];
  for (int leaf = 0; leaf < placed.length; leaf++) {
    final PlacedPiece? entry = placed[leaf];
    if (entry == null) {
      return null;
    }
    firstPiece.add(flatPieces.length);
    for (final _LeafSubPiece sub in entry._subPieces) {
      flatPieces.add(
        _Piece(leaf, sub.leafStart, sub.leafEnd, sub.renderedStart),
      );
    }
  }
  return RenderedAlignment._(rendered.length, flatPieces, firstPiece);
}
