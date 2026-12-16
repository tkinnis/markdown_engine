import 'unicode.dart';

/// A single `$...$` or `$$...$$` math match inside raw-HTML text.
typedef GithubDollarMathMatch = ({
  int start,
  int end,
  int latexStart,
  int latexEnd,
  bool isDoubleDollar,
});

/// Counts contiguous `\` code units directly before [idx] in [text].
int countPrecedingBackslashes(String text, int idx) {
  int backslashes = 0;
  int k = idx - 1;
  while (k >= 0 && text.codeUnitAt(k) == 0x5C) {
    backslashes++;
    k--;
  }
  return backslashes;
}

/// Whether [text] has an unescaped `$` code unit at [idx].
bool isGithubUnescapedDollarAt(String text, int idx) {
  if (idx < 0 || idx >= text.length || text.codeUnitAt(idx) != 0x24) {
    return false;
  }
  return (countPrecedingBackslashes(text, idx) & 1) == 0;
}

/// Whether a single `$` run `[dollarStart, dollarEnd)` satisfies GitHub's
/// opening boundary rules: tight on the opening side (not followed by Unicode
/// whitespace) and preceded by start-of-text or a non-word character (neither
/// Unicode alphanumeric nor `_`).
bool isGithubSingleDollarOpenerValid(
  String text,
  int dollarStart,
  int dollarEnd,
) {
  if (dollarEnd >= text.length) {
    return false;
  }
  if (isUnicodeWhitespace(codePointAt(text, dollarEnd))) {
    return false;
  }
  if (dollarStart > 0) {
    final int prevCp = codePointBefore(text, dollarStart);
    if (isUnicodeAlnum(prevCp) || prevCp == 0x5F) {
      return false;
    }
  }
  return true;
}

/// Whether a single-dollar closer at [closerStart] satisfies GitHub's closing
/// boundary rule: followed by end-of-text or a non-word character (neither
/// Unicode alphanumeric nor `_`).
bool isGithubSingleDollarCloserAfterValid(String text, int closerStart) {
  if (closerStart + 1 >= text.length) {
    return true;
  }
  final int afterCp = codePointAt(text, closerStart + 1);
  return !isUnicodeAlnum(afterCp) && afterCp != 0x5F;
}

/// Scans decoded raw-HTML [text] for GitHub `$...$` and `$$...$$` math spans
/// in linear time using the same boundary rules as the Markdown inline parser.
List<GithubDollarMathMatch> findGithubRawHtmlDollarMath(String text) {
  final int len = text.length;
  if (len < 3 || !text.contains(r'$')) {
    return const <GithubDollarMathMatch>[];
  }

  final List<({int start, int end, int count, int lineIndex})> runs =
      <({int start, int end, int count, int lineIndex})>[];
  int lineIndex = 0;
  int i = 0;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x5C && i + 1 < len) {
      final int next = text.codeUnitAt(i + 1);
      if (next == 0x0A || next == 0x0D) {
        lineIndex++;
      }
      i += 2;
      continue;
    }
    if (cu == 0x0A || cu == 0x0D) {
      lineIndex++;
      i++;
      continue;
    }
    if (cu == 0x24) {
      int end = i + 1;
      while (end < len && text.codeUnitAt(end) == 0x24) {
        end++;
      }
      runs.add((start: i, end: end, count: end - i, lineIndex: lineIndex));
      i = end;
      continue;
    }
    i++;
  }

  if (runs.length < 2) {
    return const <GithubDollarMathMatch>[];
  }

  final List<GithubDollarMathMatch> matches = <GithubDollarMathMatch>[];
  bool noMoreDouble = false;
  int idx = 0;
  while (idx < runs.length) {
    final ({int start, int end, int count, int lineIndex}) r = runs[idx];
    if (r.count >= 3 || isGithubUnescapedDollarAt(text, r.start - 1)) {
      idx++;
      continue;
    }
    if (r.count == 2) {
      if (!noMoreDouble) {
        bool sawDouble = false;
        bool matched = false;
        for (int j = idx + 1; j < runs.length; j++) {
          final ({int start, int end, int count, int lineIndex}) s = runs[j];
          if (s.count == 2) {
            sawDouble = true;
            if (text.substring(r.end, s.start).trim().isNotEmpty) {
              matches.add((
                start: r.start,
                end: s.end,
                latexStart: r.end,
                latexEnd: s.start,
                isDoubleDollar: true,
              ));
              idx = j + 1;
              matched = true;
            }
            break;
          }
        }
        if (!sawDouble) {
          noMoreDouble = true;
        }
        if (matched) {
          continue;
        }
      }
      idx++;
      continue;
    }

    // Single `$`: tight on the opening side, non-word before opener and after
    // closer, and bounded to the same line.
    if (isGithubSingleDollarOpenerValid(text, r.start, r.end) &&
        idx + 1 < runs.length) {
      final ({int start, int end, int count, int lineIndex}) next =
          runs[idx + 1];
      if (next.lineIndex == r.lineIndex &&
          next.start > r.end &&
          isGithubSingleDollarCloserAfterValid(text, next.start)) {
        matches.add((
          start: r.start,
          end: next.start + 1,
          latexStart: r.end,
          latexEnd: next.start,
          isDoubleDollar: false,
        ));
        if (next.count == 1) {
          idx += 2;
        } else {
          runs[idx + 1] = (
            start: next.start + 1,
            end: next.end,
            count: next.count - 1,
            lineIndex: next.lineIndex,
          );
          idx++;
        }
        continue;
      }
    }
    idx++;
  }

  return matches;
}
