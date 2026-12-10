import 'dart:math' as math;

/// The U+FFFC code unit a paragraph's text carries for each inline widget.
const String markdownPlaceholderCharacter = '￼';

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

/// Places [leafTexts], in order, inside [rendered], returning the placement
/// only when it is the only valid one.
///
/// Both a leftmost and a rightmost greedy placement are computed; they agree
/// exactly when no other placement exists, so a leaf is never mapped to text
/// that merely equals its own. A placeholder flanked symmetrically by matching
/// directional marks (`U+200E` or `U+200F`) absorbs that flanking pair as part
/// of its wildcard run, while unpaired marks remain literal leaf text. Returns
/// `null` when a piece is missing or the placement is ambiguous.
RenderedAlignment? alignLeavesToRenderedText(
  String rendered,
  List<String> leafTexts,
) {
  final List<(int, int, int)> raw = <(int, int, int)>[];
  final List<int> firstPiece = <int>[];
  for (int leaf = 0; leaf < leafTexts.length; leaf++) {
    firstPiece.add(raw.length);
    final String text = leafTexts[leaf];
    int start = 0;
    while (start <= text.length) {
      final int ph = text.indexOf(markdownPlaceholderCharacter, start);
      if (ph < 0) {
        if (text.length > start) {
          raw.add((leaf, start, text.length));
        }
        break;
      }
      final bool hasFlank =
          ph > start &&
          ph + 1 < text.length &&
          (text.codeUnitAt(ph - 1) == 0x200F ||
              text.codeUnitAt(ph - 1) == 0x200E) &&
          text.codeUnitAt(ph - 1) == text.codeUnitAt(ph + 1);
      final int pieceEnd = hasFlank ? ph - 1 : ph;
      if (pieceEnd > start) {
        raw.add((leaf, start, pieceEnd));
      }
      start = hasFlank ? ph + 2 : ph + 1;
    }
  }
  final List<int> left = List<int>.filled(raw.length, 0);
  int cursor = 0;
  for (int i = 0; i < raw.length; i++) {
    final String piece = leafTexts[raw[i].$1].substring(raw[i].$2, raw[i].$3);
    final int at = rendered.indexOf(piece, cursor);
    if (at < 0) {
      return null;
    }
    left[i] = at;
    cursor = at + piece.length;
  }
  int limit = rendered.length;
  for (int i = raw.length - 1; i >= 0; i--) {
    final String piece = leafTexts[raw[i].$1].substring(raw[i].$2, raw[i].$3);
    if (limit - piece.length < 0) {
      return null;
    }
    final int at = rendered.lastIndexOf(piece, limit - piece.length);
    if (at < 0 || at != left[i]) {
      return null;
    }
    limit = at;
  }
  return RenderedAlignment._(rendered.length, <_Piece>[
    for (int i = 0; i < raw.length; i++)
      _Piece(raw[i].$1, raw[i].$2, raw[i].$3, left[i]),
  ], firstPiece);
}
