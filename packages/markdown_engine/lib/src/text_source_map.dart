/// Maps positions in a text handed to inline resolution or a block literal to
/// normalized-source offsets.
library;

import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'debug_counters.dart';

/// The counter [countMappedSpanSteps] installs; each binary-search iteration
/// of a [TextSourceMap] lookup, and each segment a
/// [TextSourceMap.segmentFrom] walk passes, adds one step to it.
final DebugCounterSlot<DebugStepCount> _mappedSpanSteps =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of
/// binary-search iterations the [TextSourceMap] lookups took inside
/// [action], and of segments the [TextSourceMap.segmentFrom] walks passed.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countMappedSpanSteps<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _mappedSpanSteps.run(counter, action);
  return (result, counter.count);
}

/// Adds one step to the installed [_mappedSpanSteps] counter, in debug builds
/// only.
@pragma('vm:prefer-inline')
void _countMappedSpanStep() {
  assert(() {
    _mappedSpanSteps.current?.count++;
    return true;
  }());
}

/// The map base a text without a map from its positions to the source is
/// given in place of a [TextSourceMap.base]: such a text maps position 0 to
/// its block's start and every later position one to one.
const int noTextSourceMap = -1;

/// Maximum non-negative copy source offset or buffered text start position
/// storable in a signed 32-bit [Int32List] entry.
const int _maxCopyOffset = 0x7fffffff;

/// Maximum source offset encodable in a negative 32-bit segment code
/// `-1 - (src * 2 + k)`.
const int _maxEncodableOffset = 0x3fffffff;

/// Encodes a synthesised segment at source offset [src] of kind [k] (`0` a
/// tab pad, `1` an unescaped pipe) as the negative code
/// `-1 - (src * 2 + k)`.
@pragma('vm:prefer-inline')
int _encodeSynthesised(int src, int k) {
  assert(src >= 0 && src <= _maxEncodableOffset);
  assert(k == 0 || k == 1);
  return -1 - (src * 2 + k);
}

/// Decodes the source offset stored in negative synthesised segment [code].
@pragma('vm:prefer-inline')
int _synthesisedSrc(int code) {
  assert(code < 0);
  return (-1 - code) >> 1;
}

/// Returns whether negative synthesised segment [code] encodes an unescaped
/// pipe (`true`, spanning two source units) rather than a tab pad (`false`,
/// spanning one source unit).
@pragma('vm:prefer-inline')
bool _synthesisedIsPipe(int code) {
  assert(code < 0);
  return ((-1 - code) & 1) != 0;
}

/// Returns the offset (`2 * index`) in [pairs] of the segment holding text
/// position [pos]: among the first [pairCount] `(textStart, code)` pairs, the
/// last one whose `textStart` is at most [pos], or the first pair when none
/// is.
///
/// With [counted], each iteration adds one step to the counter that
/// [countMappedSpanSteps] installs; the builder's searches pass false so the
/// counter measures lookups on built maps only.
int _findPairOffset(
  Int32List pairs,
  int pairCount,
  int pos, {
  required bool counted,
}) => _findPairOffsetIn(pairs, 0, pairCount, pos, counted);

/// [_findPairOffset] among the pairs from index [firstPair] to [pairCount]
/// (exclusive): the last one whose `textStart` is at most [pos], or the pair
/// at [firstPair] when none is.
int _findPairOffsetIn(
  Int32List pairs,
  int firstPair,
  int pairCount,
  int pos,
  bool counted,
) {
  int lo = firstPair;
  int hi = pairCount - 1;
  while (lo < hi) {
    if (counted) {
      _countMappedSpanStep();
    }
    final int mid = (lo + hi + 1) >> 1;
    if (pairs[mid << 1] <= pos) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo << 1;
}

/// Maps positions in a text handed to inline resolution (or a literal) to
/// normalized-source offsets.
final class TextSourceMap {
  /// Creates a source map with [base] and optional relative segment table
  /// [segs].
  const TextSourceMap(this.base, this.segs);

  /// With [segs] null: the absolute source offset of text position 0, and the
  /// text is one contiguous source run. With [segs]: the owning block's
  /// `span.startOffset`, to which every stored code is relative.
  final int base;

  /// Null (identity), or pairs `(textStart, code)` sorted by `textStart`.
  /// `code >= 0`: a copy segment starting at source offset `base + code`.
  /// `code < 0`: a synthesised segment `-1 - (src * 2 + k)`, `src` relative to
  /// [base]; `k == 0` a tab pad (every text unit maps to the one tab at
  /// `src`), `k == 1` an unescaped pipe (one text unit from the two units
  /// `\|` at `src`).
  final Int32List? segs;

  /// Returns the normalized-source start offset of text position [p].
  int sourceStartOf(int p) {
    assert(p >= 0);
    final Int32List? segs = this.segs;
    if (segs == null || segs.isEmpty) {
      return base + p;
    }
    return sourceStartIn(segmentOf(p), p);
  }

  /// Returns the normalized-source exclusive end offset of exclusive text end
  /// [e].
  ///
  /// When [e] is `0`, returns `sourceStartOf(0)`.
  int sourceEndOf(int e) {
    assert(e >= 0);
    if (e == 0) {
      return sourceStartOf(0);
    }
    final Int32List? segs = this.segs;
    if (segs == null || segs.isEmpty) {
      return base + e;
    }
    return sourceEndIn(segmentOf(e - 1), e);
  }

  /// Returns the offset in [segs] of the segment holding text position [p],
  /// the `seg` that [sourceStartIn] and [sourceEndIn] take. [segs] must hold
  /// at least one segment.
  ///
  /// A caller mapping both ends of a range searches once for its start and
  /// passes the result to [sourceEndIn], which answers without a search when
  /// the same segment holds the range's last unit.
  int segmentOf(int p) {
    assert(p >= 0);
    final Int32List segs = this.segs!;
    return _findPairOffset(segs, segs.length >> 1, p, counted: true);
  }

  /// Returns [sourceStartOf] of text position [p], which the segment at
  /// offset [seg] of [segs] holds.
  int sourceStartIn(int seg, int p) => sourceStartInTable(base, segs!, seg, p);

  /// Returns [sourceEndOf] of exclusive text end [e] (`e > 0`) when the
  /// segment at offset [seg] of [segs] holds the text unit `e - 1`, and `-1`
  /// when it does not.
  int sourceEndIn(int seg, int e) => sourceEndInTable(base, segs!, seg, e);

  /// [segmentOf] text position [p] in the map whose [segs] is [table], looked
  /// up from the segment at offset [from] of [table]: when that segment
  /// starts after [p], by a search of the segments before it; otherwise by
  /// walking forward from it, past at most [_segmentWalkLimit] segments, and
  /// by a search of the segments after the last one passed when [p] is
  /// further on. Each segment the walk passes, and each search iteration,
  /// adds one step to the counter [countMappedSpanSteps] installs, so
  /// lookups of positions in increasing order, each from the segment the one
  /// before it found, take as many steps in all as the segments they pass.
  @pragma('vm:prefer-inline')
  static int segmentFrom(Int32List table, int from, int p) {
    assert(p >= 0);
    assert(from >= 0 && from < table.length && from.isEven);
    if (table[from] > p) {
      return _findPairOffsetIn(table, 0, from >> 1, p, true);
    }
    int seg = from;
    final int last = table.length - 2;
    for (int k = 0; k < _segmentWalkLimit; k++) {
      if (seg >= last || table[seg + 2] > p) {
        return seg;
      }
      _countMappedSpanStep();
      seg += 2;
    }
    return _findPairOffsetIn(table, seg >> 1, table.length >> 1, p, true);
  }

  /// The most segments [segmentFrom] walks past before it searches.
  static const int _segmentWalkLimit = 4;

  /// [sourceStartIn] of the map whose [base] is [mapBase] and whose [segs] is
  /// [table], read as that map without making it.
  @pragma('vm:prefer-inline')
  static int sourceStartInTable(int mapBase, Int32List table, int seg, int p) {
    final int code = table[seg + 1];
    if (code >= 0) {
      return p + copyShiftInTable(mapBase, table, seg);
    }
    return mapBase + _synthesisedSrc(code);
  }

  /// The text position the segment at offset [seg] of [table] starts at.
  @pragma('vm:prefer-inline')
  static int segmentStartInTable(Int32List table, int seg) => table[seg];

  /// The text position the segment at offset [seg] of [table] ends at,
  /// exclusive: the next segment's start, or for the last segment a position
  /// after every position a text can hold.
  @pragma('vm:prefer-inline')
  static int segmentEndInTable(Int32List table, int seg) {
    final int next = seg + 2;
    return next < table.length ? table[next] : _maxCopyOffset + 1;
  }

  /// Whether the segment at offset [seg] of [table] is a copy segment, whose
  /// text positions map to source offsets by [copyShiftInTable].
  @pragma('vm:prefer-inline')
  static bool isCopyInTable(Int32List table, int seg) => table[seg + 1] >= 0;

  /// For the copy segment at offset [seg] of [table], in the map whose
  /// [base] is [mapBase]: the shift that, added to a text position the
  /// segment holds, gives [sourceStartInTable], and added to an exclusive
  /// end whose last unit it holds, gives [sourceEndInTable].
  @pragma('vm:prefer-inline')
  static int copyShiftInTable(int mapBase, Int32List table, int seg) {
    assert(isCopyInTable(table, seg));
    return mapBase + table[seg + 1] - table[seg];
  }

  /// [sourceEndIn] of the map whose [base] is [mapBase] and whose [segs] is
  /// [table], read as that map without making it.
  static int sourceEndInTable(int mapBase, Int32List table, int seg, int e) {
    assert(e > 0);
    final int last = e - 1;
    final int next = seg + 2;
    if (last < table[seg] || (next < table.length && last >= table[next])) {
      return -1;
    }
    return sourceEndThroughInTable(mapBase, table, seg, e);
  }

  /// [sourceEndInTable] of exclusive text end [e] (`e > 0`) through the
  /// segment at offset [seg] of [table], which holds the text unit `e - 1`
  /// (as [segmentFrom] of `e - 1` finds it), with no test that it does.
  @pragma('vm:prefer-inline')
  static int sourceEndThroughInTable(
    int mapBase,
    Int32List table,
    int seg,
    int e,
  ) {
    assert(e > 0);
    assert(
      e - 1 >= table[seg] &&
          (seg + 2 >= table.length || e - 1 < table[seg + 2]),
    );
    final int code = table[seg + 1];
    if (code >= 0) {
      return e + copyShiftInTable(mapBase, table, seg);
    }
    return mapBase + _synthesisedSrc(code) + (_synthesisedIsPipe(code) ? 2 : 1);
  }

  /// [sourceEndOf] of exclusive text end [e] (`e > 0`) in the map whose
  /// [base] is [mapBase] and whose [segs] is [table], read as that map
  /// without making it: through the segment holding the text unit `e - 1`,
  /// looked up from the last segment, which holds it whenever no segment
  /// starts at or after [e], and otherwise by a search of the segments before
  /// it. The end of a whole text of [e] units, found with no cursor.
  static int sourceEndFromLastInTable(int mapBase, Int32List table, int e) {
    assert(e > 0);
    return sourceEndInTable(
      mapBase,
      table,
      segmentFrom(table, table.length - 2, e - 1),
      e,
    );
  }
}

/// Whether the segment tables [a] and [b] of two block literals' maps, each
/// relative to its own block's span start ([TextSourceMap.segs]), are the
/// same map: both null (the literal is the source run from the span start),
/// or equal in length and in every element.
bool literalMapsEqual(Int32List? a, Int32List? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null || a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// Builds a [TextSourceMap] from absolute normalized-source pieces.
///
/// Because pending segments are buffered in a signed 32-bit [Int32List] before
/// [build] rebases them, each [copy] source offset and buffered text start
/// position must be at most `0x7fffffff` ([_maxCopyOffset]). Each [pad] or
/// [pipe] source offset must be at most `0x3fffffff` ([_maxEncodableOffset]) so
/// `-1 - (src * 2 + k)` fits in a negative 32-bit integer.
final class TextSourceMapBuilder {
  /// Creates an empty [TextSourceMapBuilder].
  TextSourceMapBuilder();

  /// The number of `int` elements [_buf] holds when first allocated.
  static const int _initialCapacity = 8;

  /// Growable flat array of `(textStart, absoluteCode)` pairs when the builder
  /// holds more than one contiguous copy or holds a synthesised segment.
  Int32List? _buf;

  /// Number of `int` elements active in [_buf] (`2 * segmentCount`), or `0`
  /// when the builder is empty or holds a single contiguous copy run.
  int _len = 0;

  /// Absolute normalized-source start offset when the builder holds a single
  /// contiguous copy run (`_textLen > 0 && _len == 0`).
  int _singleSrcStart = 0;

  /// Total number of text code units represented by this builder.
  int _textLen = 0;

  /// Appends a contiguous source copy of [length] code units starting at
  /// absolute normalized-source offset [srcStart].
  void copy(int srcStart, int length) {
    assert(srcStart >= 0 && srcStart <= _maxCopyOffset);
    assert(length >= 0);
    if (length == 0) {
      return;
    }
    if (_textLen == 0) {
      _singleSrcStart = srcStart;
      _textLen = length;
      return;
    }
    if (_len == 0) {
      if (_singleSrcStart + _textLen == srcStart) {
        _textLen += length;
        return;
      }
      _appendPair(0, _singleSrcStart);
      _appendPair(_textLen, srcStart);
      _textLen += length;
      return;
    }
    final Int32List buf = _buf!;
    final int lastTextStart = buf[_len - 2];
    final int lastCode = buf[_len - 1];
    if (lastCode >= 0 && lastCode + (_textLen - lastTextStart) == srcStart) {
      _textLen += length;
      return;
    }
    _appendPair(_textLen, srcStart);
    _textLen += length;
  }

  /// Appends [width] synthesised space code units produced from a partially
  /// consumed tab at absolute normalized-source offset [tabOffset].
  void pad(int tabOffset, int width) {
    assert(tabOffset >= 0);
    assert(width >= 0);
    if (width == 0) {
      return;
    }
    final int code = _encodeSynthesised(tabOffset, 0);
    if (_textLen == 0) {
      _appendPair(0, code);
      _textLen = width;
      return;
    }
    if (_len == 0) {
      _appendPair(0, _singleSrcStart);
      _appendPair(_textLen, code);
      _textLen += width;
      return;
    }
    if (_buf![_len - 1] == code) {
      _textLen += width;
      return;
    }
    _appendPair(_textLen, code);
    _textLen += width;
  }

  /// Appends one unescaped `|` code unit produced from the two-unit `\|`
  /// escape at absolute normalized-source offset [src].
  void pipe(int src) {
    assert(src >= 0);
    final int code = _encodeSynthesised(src, 1);
    if (_textLen == 0) {
      _appendPair(0, code);
      _textLen = 1;
      return;
    }
    if (_len == 0) {
      _appendPair(0, _singleSrcStart);
      _appendPair(_textLen, code);
      _textLen += 1;
      return;
    }
    _appendPair(_textLen, code);
    _textLen += 1;
  }

  /// Appends the mapping of the text range from [textStart] (inclusive) to
  /// [textEnd] (exclusive) in [map].
  void slice(TextSourceMap map, int textStart, int textEnd) {
    sliceRecorded(map.base, map.segs, textStart, textEnd);
  }

  /// [slice] of the map whose [TextSourceMap.base] is [base] and whose
  /// [TextSourceMap.segs] is [segs], read as that map without making it.
  void sliceRecorded(int base, Int32List? segs, int textStart, int textEnd) {
    assert(textStart >= 0);
    assert(textEnd >= textStart);
    if (textStart == textEnd) {
      return;
    }
    if (segs == null || segs.isEmpty) {
      copy(base + textStart, textEnd - textStart);
      return;
    }
    final int pairCount = segs.length >> 1;
    int idx = _findPairOffset(segs, pairCount, textStart, counted: false);
    final int endIdx = segs.length;
    while (idx < endIdx) {
      final int segStart = segs[idx];
      if (segStart >= textEnd) {
        break;
      }
      final int code = segs[idx + 1];
      final int nextIdx = idx + 2;
      final int from = segStart < textStart ? textStart : segStart;
      final int to = (nextIdx < endIdx && segs[nextIdx] < textEnd)
          ? segs[nextIdx]
          : textEnd;
      final int chunkLen = to - from;
      if (code >= 0) {
        copy(base + code + (from - segStart), chunkLen);
      } else {
        final int absSrc = base + _synthesisedSrc(code);
        if (_synthesisedIsPipe(code)) {
          for (int i = 0; i < chunkLen; i++) {
            pipe(absSrc);
          }
        } else {
          pad(absSrc, chunkLen);
        }
      }
      idx = nextIdx;
    }
  }

  /// Drops the first [n] text code units from this builder and shifts
  /// remaining text positions down by [n].
  void dropPrefix(int n) {
    assert(n >= 0);
    if (n == 0) {
      return;
    }
    if (n >= _textLen) {
      _textLen = 0;
      _len = 0;
      return;
    }
    if (_len == 0) {
      _singleSrcStart += n;
      _textLen -= n;
      return;
    }
    final Int32List buf = _buf!;
    final int pairCount = _len >> 1;
    final int firstIdx = _findPairOffset(buf, pairCount, n, counted: false);
    final int oldStart = buf[firstIdx];
    final int oldCode = buf[firstIdx + 1];
    final int newFirstCode = oldCode >= 0 ? oldCode + (n - oldStart) : oldCode;
    final int remainingLen = _len - firstIdx;
    if (remainingLen == 2 && newFirstCode >= 0) {
      _singleSrcStart = newFirstCode;
      _len = 0;
      _textLen -= n;
      return;
    }
    buf[0] = 0;
    buf[1] = newFirstCode;
    int dst = 2;
    for (int src = firstIdx + 2; src < _len; src += 2) {
      buf[dst] = buf[src] - n;
      buf[dst + 1] = buf[src + 1];
      dst += 2;
    }
    _len = remainingLen;
    _textLen -= n;
  }

  /// Builds an immutable [TextSourceMap] whose stored segment codes are
  /// relative to [relativeTo].
  ///
  /// Returns the identity form (`segs == null`) when every piece is a copy
  /// contiguous in the source and, if [identityBase] is provided, the run
  /// starts at [identityBase]. When empty, returns identity at [relativeTo].
  TextSourceMap build({required int relativeTo, int? identityBase}) {
    final Int32List? segs = buildSegs(
      relativeTo: relativeTo,
      identityBase: identityBase,
    );
    if (segs != null) {
      return TextSourceMap(relativeTo, segs);
    }
    return TextSourceMap(_textLen == 0 ? relativeTo : _singleSrcStart, null);
  }

  /// The [TextSourceMap.sourceStartOf] text position 0 of the map [build]
  /// returns for [relativeTo], less [relativeTo]: the source of this
  /// builder's text as a block that starts at [relativeTo] records it, with
  /// [buildSegs] for its segments.
  int startRelativeTo(int relativeTo) {
    if (_textLen == 0) {
      return 0;
    }
    if (_len == 0) {
      return _singleSrcStart - relativeTo;
    }
    final int code = _buf![1];
    return (code >= 0 ? code : _synthesisedSrc(code)) - relativeTo;
  }

  /// The [TextSourceMap.segs] of the map [build] returns for [relativeTo]
  /// and [identityBase], or null for its identity form, without making the
  /// map.
  Int32List? buildSegs({required int relativeTo, int? identityBase}) {
    if (_textLen == 0) {
      return null;
    }
    if (_len == 0) {
      if (identityBase == null || _singleSrcStart == identityBase) {
        return null;
      }
      final int rel = _rebaseOffset(_singleSrcStart, relativeTo);
      final Int32List out = Int32List(2);
      out[0] = 0;
      out[1] = rel;
      return out;
    }
    final Int32List buf = _buf!;
    final Int32List out = Int32List(_len);
    for (int i = 0; i < _len; i += 2) {
      out[i] = buf[i];
      final int absCode = buf[i + 1];
      if (absCode >= 0) {
        out[i + 1] = _rebaseOffset(absCode, relativeTo);
      } else {
        final int rel = _rebaseOffset(_synthesisedSrc(absCode), relativeTo);
        final int k = _synthesisedIsPipe(absCode) ? 1 : 0;
        out[i + 1] = _encodeSynthesised(rel, k);
      }
    }
    return out;
  }

  /// Empties this builder so it builds a new map, keeping its buffer.
  void reset() {
    _len = 0;
    _singleSrcStart = 0;
    _textLen = 0;
  }

  /// The [buildSegs] of a builder that was given `copy(firstStart,
  /// firstLength)` then `copy(secondStart, secondLength)` and nothing else,
  /// for [relativeTo], made without a builder; [firstLength] is positive.
  ///
  /// The text is one source run, and the result null, when the second copy
  /// is empty or continues the first in the source.
  static Int32List? twoCopySegs(
    int firstStart,
    int firstLength,
    int secondStart,
    int secondLength,
    int relativeTo,
  ) {
    assert(firstLength > 0);
    assert(secondLength >= 0);
    assert(firstStart >= 0 && firstStart <= _maxCopyOffset);
    assert(secondStart >= 0 && secondStart <= _maxCopyOffset);
    if (secondLength == 0 || secondStart == firstStart + firstLength) {
      return null;
    }
    final Int32List out = Int32List(4);
    out[1] = _rebaseOffset(firstStart, relativeTo);
    out[2] = firstLength;
    out[3] = _rebaseOffset(secondStart, relativeTo);
    return out;
  }

  /// Converts absolute normalized-source offset [absOffset] to an offset
  /// relative to [relativeTo].
  @pragma('vm:prefer-inline')
  static int _rebaseOffset(int absOffset, int relativeTo) {
    final int rel = absOffset - relativeTo;
    assert(
      rel >= 0,
      'Segment source offset $absOffset precedes relativeTo $relativeTo.',
    );
    return rel;
  }

  /// Appends the pair `(textStart, absCode)` to [_buf], allocating it or
  /// doubling its capacity as needed.
  void _appendPair(int textStart, int absCode) {
    assert(textStart >= 0 && textStart <= _maxCopyOffset);
    Int32List? buf = _buf;
    if (buf == null) {
      buf = Int32List(_initialCapacity);
      _buf = buf;
    } else if (_len + 2 > buf.length) {
      final Int32List grown = Int32List(buf.length << 1);
      grown.setRange(0, _len, buf);
      buf = grown;
      _buf = grown;
    }
    buf[_len] = textStart;
    buf[_len + 1] = absCode;
    _len += 2;
  }
}
