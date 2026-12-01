import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Maximum number of slice segments retained in a [ResumableBoundaryTable]
/// before compacting into a single flat [Int32List].
const int maxResumableBoundarySegments = 8;

/// Integers stored per resumable boundary record: `offset`, `line`,
/// `blockIndex`, then the blocks opened, inline tokens consumed, and
/// reference/abbreviation bytes expanded before the boundary.
const int boundaryRecordStride = 6;

/// Record slot holding the blocks `MarkdownBudgets.maxBlocks` counts before
/// the boundary.
const int boundaryBlocksBeforeSlot = 3;

/// Record slot holding the inline tokens consumed before the boundary.
const int boundaryTokensBeforeSlot = 4;

/// Record slot holding the expanded reference/abbreviation bytes before the
/// boundary.
const int boundaryBytesBeforeSlot = 5;

@immutable
final class _BoundarySegment {
  const _BoundarySegment({
    required this.data,
    required this.dataStart,
    required this.count,
    required this.startIndex,
    required this.offsetDelta,
    required this.lineDelta,
    required this.blockDelta,
    required this.blocksBeforeDelta,
    required this.tokensBeforeDelta,
    required this.bytesBeforeDelta,
  });

  final Int32List data;
  final int dataStart;
  final int count;
  final int startIndex;
  final int offsetDelta;
  final int lineDelta;
  final int blockDelta;
  final int blocksBeforeDelta;
  final int tokensBeforeDelta;
  final int bytesBeforeDelta;

  @pragma('vm:prefer-inline')
  int get firstOffset => data[dataStart * boundaryRecordStride] + offsetDelta;

  @pragma('vm:prefer-inline')
  int get lastOffset =>
      data[(dataStart + count - 1) * boundaryRecordStride] + offsetDelta;

  @pragma('vm:prefer-inline')
  bool get hasZeroDeltas =>
      offsetDelta == 0 &&
      lineDelta == 0 &&
      blockDelta == 0 &&
      blocksBeforeDelta == 0 &&
      tokensBeforeDelta == 0 &&
      bytesBeforeDelta == 0;

  @pragma('vm:prefer-inline')
  int deltaForSlot(int slot) => switch (slot) {
    0 => offsetDelta,
    1 => lineDelta,
    2 => blockDelta,
    boundaryBlocksBeforeSlot => blocksBeforeDelta,
    boundaryTokensBeforeSlot => tokensBeforeDelta,
    _ => bytesBeforeDelta,
  };
}

/// Resumable boundary table owned by the block parser, holding one
/// [boundaryRecordStride]-integer record per boundary, stored as a flat
/// [Int32List] after full parses or compactions and as at most
/// [maxResumableBoundarySegments] delta-shifted slice segments across
/// incremental edits.
///
/// Besides where a parse may resume, each record holds how much of each
/// document-wide budget the blocks before it used, so an incremental edit
/// computes the budget use of the blocks it replaces by subtraction.
@immutable
final class ResumableBoundaryTable {
  /// Creates a flat [ResumableBoundaryTable] backed by the first [length]
  /// records (`length * boundaryRecordStride` integers) of [flat].
  const ResumableBoundaryTable.flat(Int32List flat, this.length)
    : _flat = flat,
      _segments = null;

  ResumableBoundaryTable._segmented(
    List<_BoundarySegment> segments,
    this.length,
  ) : _flat = _emptyRecords,
      _segments = segments;

  final Int32List _flat;
  final List<_BoundarySegment>? _segments;

  /// Number of boundary records in this table.
  final int length;

  /// Whether this table holds zero boundary records.
  bool get isEmpty => length == 0;

  /// Number of active slice segments (`0` when empty, `1` when flat, and at
  /// most [maxResumableBoundarySegments] when segmented).
  int get segmentCount {
    if (length == 0) {
      return 0;
    }
    final List<_BoundarySegment>? segs = _segments;
    return segs == null ? 1 : segs.length;
  }

  @pragma('vm:prefer-inline')
  int _valueAt(int index, int slot) {
    final List<_BoundarySegment>? segs = _segments;
    if (segs == null) {
      return _flat[index * boundaryRecordStride + slot];
    }
    final _BoundarySegment seg = _segmentForIndex(segs, index);
    final int src =
        (seg.dataStart + (index - seg.startIndex)) * boundaryRecordStride;
    return seg.data[src + slot] + seg.deltaForSlot(slot);
  }

  /// Normalized UTF-16 offset at boundary [index].
  @pragma('vm:prefer-inline')
  int offsetAt(int index) => _valueAt(index, 0);

  /// 1-based line number at boundary [index].
  @pragma('vm:prefer-inline')
  int lineAt(int index) => _valueAt(index, 1);

  /// Top-level AST block index starting at or after boundary [index].
  @pragma('vm:prefer-inline')
  int blockIndexAt(int index) => _valueAt(index, 2);

  /// Blocks `MarkdownBudgets.maxBlocks` counts that open before boundary
  /// [index].
  int blocksBeforeAt(int index) => _valueAt(index, boundaryBlocksBeforeSlot);

  /// Inline tokens the blocks before boundary [index] consume.
  int tokensBeforeAt(int index) => _valueAt(index, boundaryTokensBeforeSlot);

  /// Reference/abbreviation bytes the blocks before boundary [index] expand.
  int expandedBytesBeforeAt(int index) =>
      _valueAt(index, boundaryBytesBeforeSlot);

  static _BoundarySegment _segmentForIndex(
    List<_BoundarySegment> segs,
    int index,
  ) {
    for (int i = segs.length - 1; i >= 0; i--) {
      final _BoundarySegment seg = segs[i];
      if (index >= seg.startIndex) {
        return seg;
      }
    }
    return segs[0];
  }

  /// Returns the greatest boundary index whose offset is `<= targetOffset`
  /// (or `0` when [length] is at most `1` or every offset exceeds
  /// [targetOffset]).
  int lastAtOrBefore(int targetOffset) {
    if (length <= 1) {
      return 0;
    }
    final List<_BoundarySegment>? segs = _segments;
    if (segs == null) {
      final Int32List flat = _flat;
      int lo = 0;
      int hi = length - 1;
      int best = 0;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        if (flat[mid * boundaryRecordStride] <= targetOffset) {
          best = mid;
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      return best;
    }

    int segIdx = -1;
    for (int i = segs.length - 1; i >= 0; i--) {
      if (segs[i].firstOffset <= targetOffset) {
        segIdx = i;
        break;
      }
    }
    if (segIdx < 0) {
      return 0;
    }
    final _BoundarySegment seg = segs[segIdx];
    final int rawTarget = targetOffset - seg.offsetDelta;
    final Int32List data = seg.data;
    final int base = seg.dataStart;
    int lo = 0;
    int hi = seg.count - 1;
    int bestLocal = 0;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      if (data[(base + mid) * boundaryRecordStride] <= rawTarget) {
        bestLocal = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return seg.startIndex + bestLocal;
  }

  /// Returns the least boundary index `>= startIdx` whose offset is
  /// `>= targetOffset`, or [length] when none exists.
  int firstAtOrAfter(int startIdx, int targetOffset) {
    if (startIdx >= length) {
      return length;
    }
    final List<_BoundarySegment>? segs = _segments;
    if (segs == null) {
      final Int32List flat = _flat;
      int lo = startIdx;
      int hi = length;
      while (lo < hi) {
        final int mid = (lo + hi) >> 1;
        if (flat[mid * boundaryRecordStride] < targetOffset) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    for (int s = 0; s < segs.length; s++) {
      final _BoundarySegment seg = segs[s];
      if (seg.startIndex + seg.count <= startIdx ||
          seg.lastOffset < targetOffset) {
        continue;
      }
      final int rawTarget = targetOffset - seg.offsetDelta;
      final Int32List data = seg.data;
      final int base = seg.dataStart;
      int lo = startIdx > seg.startIndex ? startIdx - seg.startIndex : 0;
      int hi = seg.count;
      while (lo < hi) {
        final int mid = (lo + hi) >> 1;
        if (data[(base + mid) * boundaryRecordStride] < rawTarget) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return seg.startIndex + lo;
    }
    return length;
  }

  /// Splices the prefix `[0, prefixBoundaryCount)`, the dirty boundaries
  /// recorded on [conv], and the delta-shifted suffix boundaries starting at
  /// [BoundaryConvergence.convergedOldBoundaryIndex] without
  /// copying unchanged prefix or suffix arrays unless compaction is triggered.
  ///
  /// [dirtyBlocks], [dirtyTokens], and [dirtyBytes] are the budget use of the
  /// reparsed blocks; dirty records count from the resume boundary at
  /// [prefixBoundaryCount], and suffix records shift by the difference
  /// between the reparsed blocks' use and the replaced blocks' use.
  ResumableBoundaryTable splice({
    required int prefixBoundaryCount,
    required int prefixBlockCount,
    required int dirtyBlockCount,
    required BoundaryConvergence conv,
    required int offsetDelta,
    required int lineDelta,
    required int dirtyBlocks,
    required int dirtyTokens,
    required int dirtyBytes,
  }) {
    final int dirtyRecorded = conv.dirtyBoundaryCount;
    int dirtyKept = 0;
    if (dirtyRecorded > 0) {
      if (!conv.converged || conv.dirtyFirstOffset < conv.convergedNewOffset) {
        dirtyKept = 1;
        if (dirtyRecorded > 1) {
          final Int32List dirtyBuf = conv.dirtyBoundaries!;
          for (int i = 1; i < dirtyRecorded; i++) {
            if (!conv.converged ||
                dirtyBuf[i * boundaryRecordStride] < conv.convergedNewOffset) {
              dirtyKept++;
            } else {
              break;
            }
          }
        }
      }
    }

    final int baseBlocks = blocksBeforeAt(prefixBoundaryCount);
    final int baseTokens = tokensBeforeAt(prefixBoundaryCount);
    final int baseBytes = expandedBytesBeforeAt(prefixBoundaryCount);

    int keepPrefixCount = prefixBoundaryCount;
    bool emitDirty = dirtyKept > 0;
    final int dOff = conv.dirtyFirstOffset;
    final int dLine = conv.dirtyFirstLine;
    final int dBlock = prefixBlockCount + conv.dirtyFirstBlockIndex;
    if (dirtyKept == 1 &&
        keepPrefixCount < length &&
        dOff == offsetAt(keepPrefixCount) &&
        dLine == lineAt(keepPrefixCount) &&
        dBlock == blockIndexAt(keepPrefixCount)) {
      keepPrefixCount++;
      emitDirty = false;
    }

    final int suffixStartBoundary = conv.converged
        ? conv.convergedOldBoundaryIndex
        : length;
    final int suffixBoundaryCount = conv.converged
        ? (length - suffixStartBoundary)
        : 0;
    final int blockDelta = conv.converged
        ? (prefixBlockCount + dirtyBlockCount - conv.convergedOldBlockIndex)
        : 0;
    final int blocksBeforeDelta = conv.converged
        ? baseBlocks + dirtyBlocks - blocksBeforeAt(suffixStartBoundary)
        : 0;
    final int tokensBeforeDelta = conv.converged
        ? baseTokens + dirtyTokens - tokensBeforeAt(suffixStartBoundary)
        : 0;
    final int bytesBeforeDelta = conv.converged
        ? baseBytes + dirtyBytes - expandedBytesBeforeAt(suffixStartBoundary)
        : 0;

    final int insertedCount = emitDirty ? dirtyKept : 0;
    final int totalCount =
        keepPrefixCount + insertedCount + suffixBoundaryCount;
    if (totalCount == 0) {
      return emptyDocResumableBoundaries;
    }

    if (!emitDirty &&
        keepPrefixCount == suffixStartBoundary &&
        totalCount == length &&
        (suffixBoundaryCount == 0 ||
            (offsetDelta == 0 &&
                lineDelta == 0 &&
                blockDelta == 0 &&
                blocksBeforeDelta == 0 &&
                tokensBeforeDelta == 0 &&
                bytesBeforeDelta == 0))) {
      return this;
    }

    final List<_BoundarySegment> nextSegs = <_BoundarySegment>[];
    int runningIndex = 0;
    bool oversizedBacking = false;
    final int maxAllowedBackingLen =
        (totalCount * boundaryRecordStride + 16 * boundaryRecordStride) * 4;

    void appendSegment(_BoundarySegment template, int dataStart, int count) {
      if (count <= 0) {
        return;
      }
      final Int32List data = template.data;
      if (data.length > maxAllowedBackingLen) {
        oversizedBacking = true;
      }
      if (nextSegs.isNotEmpty) {
        final int lastIdx = nextSegs.length - 1;
        final _BoundarySegment prev = nextSegs[lastIdx];
        if (identical(prev.data, data) &&
            prev.dataStart + prev.count == dataStart &&
            prev.offsetDelta == template.offsetDelta &&
            prev.lineDelta == template.lineDelta &&
            prev.blockDelta == template.blockDelta &&
            prev.blocksBeforeDelta == template.blocksBeforeDelta &&
            prev.tokensBeforeDelta == template.tokensBeforeDelta &&
            prev.bytesBeforeDelta == template.bytesBeforeDelta) {
          nextSegs[lastIdx] = _BoundarySegment(
            data: data,
            dataStart: prev.dataStart,
            count: prev.count + count,
            startIndex: prev.startIndex,
            offsetDelta: prev.offsetDelta,
            lineDelta: prev.lineDelta,
            blockDelta: prev.blockDelta,
            blocksBeforeDelta: prev.blocksBeforeDelta,
            tokensBeforeDelta: prev.tokensBeforeDelta,
            bytesBeforeDelta: prev.bytesBeforeDelta,
          );
          runningIndex += count;
          return;
        }
      }
      nextSegs.add(
        _BoundarySegment(
          data: data,
          dataStart: dataStart,
          count: count,
          startIndex: runningIndex,
          offsetDelta: template.offsetDelta,
          lineDelta: template.lineDelta,
          blockDelta: template.blockDelta,
          blocksBeforeDelta: template.blocksBeforeDelta,
          tokensBeforeDelta: template.tokensBeforeDelta,
          bytesBeforeDelta: template.bytesBeforeDelta,
        ),
      );
      runningIndex += count;
    }

    final List<_BoundarySegment> prevSegs =
        _segments ??
        <_BoundarySegment>[
          _BoundarySegment(
            data: _flat,
            dataStart: 0,
            count: length,
            startIndex: 0,
            offsetDelta: 0,
            lineDelta: 0,
            blockDelta: 0,
            blocksBeforeDelta: 0,
            tokensBeforeDelta: 0,
            bytesBeforeDelta: 0,
          ),
        ];
    if (keepPrefixCount > 0) {
      for (int s = 0; s < prevSegs.length; s++) {
        final _BoundarySegment seg = prevSegs[s];
        if (seg.startIndex >= keepPrefixCount) {
          break;
        }
        final int segEnd = seg.startIndex + seg.count;
        final int take = segEnd <= keepPrefixCount
            ? seg.count
            : (keepPrefixCount - seg.startIndex);
        appendSegment(seg, seg.dataStart, take);
      }
    }

    if (emitDirty) {
      final Int32List dirtyCompact = Int32List(
        dirtyKept * boundaryRecordStride,
      );
      dirtyCompact[0] = dOff;
      dirtyCompact[1] = dLine;
      dirtyCompact[2] = dBlock;
      dirtyCompact[boundaryBlocksBeforeSlot] = baseBlocks;
      dirtyCompact[boundaryTokensBeforeSlot] = baseTokens;
      dirtyCompact[boundaryBytesBeforeSlot] = baseBytes;
      if (dirtyKept > 1) {
        final Int32List dirtyBuf = conv.dirtyBoundaries!;
        for (int i = 1; i < dirtyKept; i++) {
          final int src = i * boundaryRecordStride;
          dirtyCompact[src] = dirtyBuf[src];
          dirtyCompact[src + 1] = dirtyBuf[src + 1];
          dirtyCompact[src + 2] = prefixBlockCount + dirtyBuf[src + 2];
          dirtyCompact[src + boundaryBlocksBeforeSlot] =
              baseBlocks + dirtyBuf[src + boundaryBlocksBeforeSlot];
          dirtyCompact[src + boundaryTokensBeforeSlot] =
              baseTokens + dirtyBuf[src + boundaryTokensBeforeSlot];
          dirtyCompact[src + boundaryBytesBeforeSlot] =
              baseBytes + dirtyBuf[src + boundaryBytesBeforeSlot];
        }
      }
      appendSegment(
        _BoundarySegment(
          data: dirtyCompact,
          dataStart: 0,
          count: dirtyKept,
          startIndex: 0,
          offsetDelta: 0,
          lineDelta: 0,
          blockDelta: 0,
          blocksBeforeDelta: 0,
          tokensBeforeDelta: 0,
          bytesBeforeDelta: 0,
        ),
        0,
        dirtyKept,
      );
    }

    if (suffixBoundaryCount > 0) {
      for (int s = 0; s < prevSegs.length; s++) {
        final _BoundarySegment seg = prevSegs[s];
        final int segEnd = seg.startIndex + seg.count;
        if (segEnd <= suffixStartBoundary) {
          continue;
        }
        final int skip = suffixStartBoundary > seg.startIndex
            ? (suffixStartBoundary - seg.startIndex)
            : 0;
        appendSegment(
          _BoundarySegment(
            data: seg.data,
            dataStart: seg.dataStart + skip,
            count: seg.count - skip,
            startIndex: 0,
            offsetDelta: seg.offsetDelta + offsetDelta,
            lineDelta: seg.lineDelta + lineDelta,
            blockDelta: seg.blockDelta + blockDelta,
            blocksBeforeDelta: seg.blocksBeforeDelta + blocksBeforeDelta,
            tokensBeforeDelta: seg.tokensBeforeDelta + tokensBeforeDelta,
            bytesBeforeDelta: seg.bytesBeforeDelta + bytesBeforeDelta,
          ),
          seg.dataStart + skip,
          seg.count - skip,
        );
      }
    }

    if (!oversizedBacking && nextSegs.length == 1) {
      final _BoundarySegment only = nextSegs[0];
      if (only.dataStart == 0 && only.hasZeroDeltas) {
        return ResumableBoundaryTable.flat(only.data, totalCount);
      }
    }

    if (oversizedBacking || nextSegs.length > maxResumableBoundarySegments) {
      final Int32List compacted = Int32List(totalCount * boundaryRecordStride);
      int dst = 0;
      for (int s = 0; s < nextSegs.length; s++) {
        final _BoundarySegment seg = nextSegs[s];
        final Int32List srcData = seg.data;
        int src = seg.dataStart * boundaryRecordStride;
        final int ints = seg.count * boundaryRecordStride;
        if (seg.hasZeroDeltas) {
          compacted.setRange(dst, dst + ints, srcData, src);
          dst += ints;
        } else {
          for (int k = 0; k < seg.count; k++) {
            compacted[dst++] = srcData[src++] + seg.offsetDelta;
            compacted[dst++] = srcData[src++] + seg.lineDelta;
            compacted[dst++] = srcData[src++] + seg.blockDelta;
            compacted[dst++] = srcData[src++] + seg.blocksBeforeDelta;
            compacted[dst++] = srcData[src++] + seg.tokensBeforeDelta;
            compacted[dst++] = srcData[src++] + seg.bytesBeforeDelta;
          }
        }
      }
      return ResumableBoundaryTable.flat(compacted, totalCount);
    }

    return ResumableBoundaryTable._segmented(nextSegs, totalCount);
  }
}

/// Canonical resumable boundary table for an empty document: one record at
/// offset `0`, line `1`, with nothing before it.
final ResumableBoundaryTable emptyDocResumableBoundaries =
    ResumableBoundaryTable.flat(Int32List(boundaryRecordStride)..[1] = 1, 1);

/// Canonical empty resumable boundary table (`0` boundaries).
final ResumableBoundaryTable emptyResumableBoundaryTable =
    ResumableBoundaryTable.flat(_emptyRecords, 0);

/// Where a reparsed slice met the previous parse, and the idle boundaries it
/// recorded, as [ResumableBoundaryTable.splice] reads them.
abstract base class BoundaryConvergence {
  /// Creates a [BoundaryConvergence].
  const BoundaryConvergence({
    required this.converged,
    required this.convergedNewOffset,
    required this.convergedNewLine,
    required this.convergedOldOffset,
    required this.convergedOldLine,
    required this.convergedOldBlockIndex,
    required this.convergedOldBoundaryIndex,
    required this.dirtyBoundaryCount,
    required this.dirtyFirstOffset,
    required this.dirtyFirstLine,
    required this.dirtyFirstBlockIndex,
    required this.dirtyBoundaries,
  });

  /// Whether an idle boundary in the new parse aligned with a resumable
  /// boundary of the previous document at or after the edited region.
  final bool converged;

  /// Normalized UTF-16 offset in the new source where parsing stopped.
  final int convergedNewOffset;

  /// 1-based line number in the new source at [convergedNewOffset].
  final int convergedNewLine;

  /// Normalized UTF-16 offset in the previous source aligned with
  /// [convergedNewOffset].
  final int convergedOldOffset;

  /// 1-based line number in the previous source at [convergedOldOffset].
  final int convergedOldLine;

  /// Top-level block index in the previous document starting at or after
  /// [convergedOldOffset].
  final int convergedOldBlockIndex;

  /// Boundary index in the previous [ResumableBoundaryTable] aligned with
  /// [convergedOldOffset] when [converged] is `true`.
  final int convergedOldBoundaryIndex;

  /// Number of idle boundaries recorded within the reparsed dirty window.
  final int dirtyBoundaryCount;

  /// Normalized UTF-16 offset of the first recorded dirty boundary.
  final int dirtyFirstOffset;

  /// 1-based line number of the first recorded dirty boundary.
  final int dirtyFirstLine;

  /// Dirty-slice-local block index of the first recorded dirty boundary.
  final int dirtyFirstBlockIndex;

  /// Packed boundary records ([boundaryRecordStride] integers each, counted
  /// from the start of the reparsed slice) when [dirtyBoundaryCount] > 1.
  final Int32List? dirtyBoundaries;
}

final Int32List _emptyRecords = Int32List(0);
