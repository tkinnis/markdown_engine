// How a streaming test cuts a text into the random chunks it appends.
import 'dart:math';

/// Cuts [text] into consecutive chunks of random length drawn from [rng],
/// whose concatenation is [text]; empty when [text] is empty.
///
/// [splitIndex] 0, 1 and 2 cap a chunk at 4, 16 and 64 code units. From
/// [splitIndex] 1 on, a chunk may also end on an unterminated table delimiter
/// row (before its line ending, or before a trailing ` x`) so the row's
/// confirmation arrives in the next chunk, or just before a table delimiter
/// row so the row itself arrives in a later chunk.
List<String> splitRandomChunks(String text, Random rng, int splitIndex) {
  if (text.isEmpty) {
    return const <String>[];
  }
  final List<String> out = <String>[];
  int cursor = 0;
  while (cursor < text.length) {
    final int maxStep = splitIndex == 0 ? 4 : (splitIndex == 1 ? 16 : 64);
    final int step = 1 + rng.nextInt(maxStep);
    int next = cursor + step < text.length ? cursor + step : text.length;
    if (splitIndex >= 1 && rng.nextBool()) {
      if (_looksLikeTableDelimiterLineStart(text, cursor)) {
        // Sometimes end the chunk on the unterminated delimiter row before its
        // line ending or trailing suffix so confirmation/reversion arrives in
        // the next chunk.
        int eol = cursor;
        while (eol < next) {
          final int cu = text.codeUnitAt(eol);
          if (cu == 0x0A || cu == 0x0D) {
            break;
          }
          eol++;
        }
        if (eol > cursor && eol < next) {
          int cut = eol;
          if (cut >= cursor + 2 &&
              text.codeUnitAt(cut - 1) == 0x78 &&
              text.codeUnitAt(cut - 2) == 0x20) {
            cut -= 2;
          }
          if (cut > cursor) {
            next = cut;
          }
        }
      } else {
        // Cut immediately before a table delimiter row so the delimiter row
        // arrives in a later chunk.
        for (int p = cursor; p + 1 < next; p++) {
          if (text.codeUnitAt(p) == 0x0A &&
              _looksLikeTableDelimiterLineStart(text, p + 1)) {
            next = p + 1;
            break;
          }
        }
      }
    }
    out.add(text.substring(cursor, next));
    cursor = next;
  }
  return out;
}

/// Whether the line starting at [lineStart] of [text], after spaces, tabs and
/// `>` markers, starts with `|`, `-` or `:` and holds a `-`: the shape of a
/// table delimiter row.
bool _looksLikeTableDelimiterLineStart(String text, int lineStart) {
  int i = lineStart;
  final int len = text.length;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09 || cu == 0x3E) {
      i++;
    } else {
      break;
    }
  }
  if (i >= len) {
    return false;
  }
  final int first = text.codeUnitAt(i);
  if (first != 0x7C && first != 0x2D && first != 0x3A) {
    return false;
  }
  int lineEnd = i;
  bool sawDash = false;
  while (lineEnd < len) {
    final int cu = text.codeUnitAt(lineEnd);
    if (cu == 0x0A || cu == 0x0D) {
      break;
    }
    if (cu == 0x2D) {
      sawDash = true;
    }
    lineEnd++;
  }
  return sawDash;
}
