import 'package:meta/meta.dart';

import 'ast.dart';

/// Which blocks of a stream stand in for others that a reset or a replaced
/// text took away, by the source offset they start at. Package-internal.
///
/// Appended text leaves every block where it is, so a stream that only grows
/// has one revision throughout. A block that starts where the text of an
/// earlier one was replaced has another revision than that block, although
/// both start at the same offset.
@immutable
final class StreamTextRevisions {
  const StreamTextRevisions._(this._starts, this._revisions);

  /// The revisions of a stream whose text was only appended to.
  static const StreamTextRevisions initial = StreamTextRevisions._(
    <int>[],
    <int>[],
  );

  /// The offsets revisions start at, rising.
  final List<int> _starts;

  /// The revision from each of [_starts] on, rising.
  final List<int> _revisions;

  /// The latest revision, which the end of the text has.
  int get latest => _revisions.isEmpty ? 0 : _revisions.last;

  /// The revision of a block that starts at [offset].
  int revisionAt(int offset) {
    int low = 0;
    int high = _starts.length;
    while (low < high) {
      final int middle = (low + high) >> 1;
      if (_starts[middle] <= offset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low == 0 ? 0 : _revisions[low - 1];
  }

  /// These revisions with a new one for every block that starts at [offset]
  /// or after it.
  StreamTextRevisions replacedFrom(int offset) {
    int kept = _starts.length;
    while (kept > 0 && _starts[kept - 1] >= offset) {
      kept--;
    }
    return StreamTextRevisions._(
      List<int>.unmodifiable(<int>[..._starts.take(kept), offset]),
      List<int>.unmodifiable(<int>[..._revisions.take(kept), latest + 1]),
    );
  }

  /// These revisions once [replacement] took the place of [text], both
  /// normalized, with [blocks] the blocks parsed from [replacement].
  ///
  /// Text that grows, and a last line that ends in another way, are the
  /// stream being written, and every block stays. Any other change replaces
  /// the top-level block it falls in, or the item of a top-level list, and
  /// all that follows it. A change at the start of the last line replaces the
  /// blocks that start there, as that line opens another block then.
  StreamTextRevisions afterReplacing(
    String text,
    String replacement,
    List<MarkdownBlockNode> blocks,
  ) {
    final int shorter = text.length < replacement.length
        ? text.length
        : replacement.length;
    int shared = 0;
    while (shared < shorter &&
        text.codeUnitAt(shared) == replacement.codeUnitAt(shared)) {
      shared++;
    }
    if (shared == text.length) {
      return this;
    }
    final int lastLine = text.lastIndexOf('\n') + 1;
    if (shared > lastLine) {
      return this;
    }
    return replacedFrom(
      shared == lastLine ? shared : _startOfBlockAt(shared, blocks),
    );
  }

  /// The start of the block of [blocks] that [offset] lies in, of the item it
  /// lies in when that is a list, and [offset] itself between two blocks.
  static int _startOfBlockAt(int offset, List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      if (block.span.startOffset <= offset && offset < block.span.endOffset) {
        return block is ListNode
            ? _startOfBlockAt(offset, block.items)
            : block.span.startOffset;
      }
    }
    return offset;
  }
}
