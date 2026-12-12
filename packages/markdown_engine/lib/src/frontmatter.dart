import 'package:meta/meta.dart';

import 'ast.dart';
import 'unicode.dart';

/// Result of extracting a leading YAML or TOML frontmatter block.
final class ParsedFrontmatter {
  /// Creates a [ParsedFrontmatter].
  const ParsedFrontmatter({
    required this.node,
    required this.bodyStartOffset,
    required this.bodyStartLine,
  });

  /// Parsed frontmatter AST block.
  final FrontmatterNode node;

  /// UTF-16 offset where the document body begins after the closing fence.
  final int bodyStartOffset;

  /// 1-based line number where the document body begins.
  final int bodyStartLine;
}

/// The opener of the frontmatter that normalized [source] starts with:
/// 0x2D (`-`) for YAML, 0x2B (`+`) for TOML, or 0 when it starts none.
///
/// This function owns the whole opener rule. At most one leading `U+FEFF`
/// byte-order mark at offset `0` is skipped via [isByteOrderMark] before
/// inspecting the first line. The first line must be `---` or `+++` followed
/// only by whitespace that `String.trimRight` removes, and it must end in a
/// line feed. A TOML opener needs nothing more. A YAML opener also needs a
/// second line that is not blank: a terminated second line holding nothing, or
/// only spaces (U+0020) and tabs (U+0009), makes the `---` a thematic break
/// and the document one without frontmatter, as in CommonMark, where such a
/// line is blank. Any other second line, including one holding U+00A0 or
/// another Unicode space, keeps the opener.
///
/// While the second line is the unterminated last line of [source] and
/// holds only spaces and tabs, or nothing, the decision is still open: more
/// text can end the line (no opener) or add to it (an opener). The function
/// answers YAML in that state. A full parse of such text cannot find a
/// closer after its second line, so the answer never changes its output,
/// and a stream never treats a second line it has not yet seen end as
/// evidence that the document has no opener.
int frontmatterOpenerChar(String source) {
  final int len = source.length;
  if (len < 4) {
    return 0;
  }
  int start = 0;
  int c0 = source.codeUnitAt(0);
  if (isByteOrderMark(c0)) {
    if (len < 5) {
      return 0;
    }
    start = 1;
    c0 = source.codeUnitAt(1);
  }
  if (c0 != 0x2D && c0 != 0x2B) {
    return 0;
  }
  if (source.codeUnitAt(start + 1) != c0 ||
      source.codeUnitAt(start + 2) != c0) {
    return 0;
  }
  final int afterFence = start + 3;
  final int c3 = source.codeUnitAt(afterFence);
  final int firstNl;
  if (c3 == 0x0A) {
    firstNl = afterFence;
  } else {
    if (c3 < 0x80 && c3 != 0x20 && c3 != 0x09 && !(c3 >= 0x0B && c3 <= 0x0D)) {
      return 0;
    }
    firstNl = source.indexOf('\n', afterFence);
    if (firstNl == -1) {
      return 0;
    }
    for (int i = afterFence; i < firstNl; i++) {
      final int cu = source.codeUnitAt(i);
      if (cu != 0x20 && cu != 0x09) {
        if (source.substring(afterFence, firstNl).trimRight().isNotEmpty) {
          return 0;
        }
        break;
      }
    }
  }
  if (c0 == 0x2B) {
    return 0x2B;
  }
  for (int i = firstNl + 1; i < len; i++) {
    final int cu = source.codeUnitAt(i);
    if (cu == 0x0A) {
      return 0;
    }
    if (cu != 0x20 && cu != 0x09) {
      return 0x2D;
    }
  }
  return 0x2D;
}

/// Returns whether normalized [source] begins with a YAML (`---`) or TOML
/// (`+++`) frontmatter opener, by the rule [frontmatterOpenerChar] states:
/// an opening fence line followed by a newline and, for YAML, a second line
/// that is not blank.
bool hasFrontmatterOpenerLine(String source) =>
    frontmatterOpenerChar(source) != 0;

/// Whether the line of normalized [source] from [start] to [end], its line
/// ending excluded, closes frontmatter whose opener is made of
/// [openerChar]: `---` or `...` for a YAML (`-`) opener, `+++` for a TOML
/// (`+`) opener, each followed only by whitespace that `String.trimRight`
/// removes.
bool isFrontmatterCloserLine(
  String source,
  int start,
  int end,
  int openerChar,
) {
  if (end - start < 3) {
    return false;
  }
  final int c = source.codeUnitAt(start);
  if (openerChar == 0x2D) {
    if (c != 0x2D && c != 0x2E) {
      return false;
    }
    final String trimmed = source.substring(start, end).trimRight();
    return trimmed == '---' || trimmed == '...';
  }
  return c == 0x2B && source.substring(start, end).trimRight() == '+++';
}

/// Attempts to parse leading YAML (`---`) or TOML (`+++`) frontmatter at the
/// very beginning of normalized [source] (past at most one leading `U+FEFF`
/// byte-order mark at offset `0`).
///
/// The document must start with an opener by the rule
/// [frontmatterOpenerChar] states, so a `---` followed by a blank second
/// line is no opener. The first later line that [isFrontmatterCloserLine]
/// accepts closes the region, with no awareness of fenced code inside it,
/// and an unterminated last line counts. An opener that no line closes
/// gives null. When parsed, [FrontmatterNode.span] starts at
/// `leadingBomOffset(source)` (`1` when a leading BOM is skipped, `0`
/// otherwise) and [ParsedFrontmatter.bodyStartOffset] equals the closing
/// `endOffset` in normalized caller coordinates.
ParsedFrontmatter? tryParseFrontmatter(String source) {
  final int opener = frontmatterOpenerChar(source);
  if (opener == 0) {
    return null;
  }
  final int startOffset = leadingBomOffset(source);
  final String format = opener == 0x2D ? 'yaml' : 'toml';
  int cursor = source.indexOf('\n', startOffset + 3) + 1;
  int lineNumber = 2;
  final int rawStart = cursor;

  while (cursor <= source.length) {
    final int nextNl = source.indexOf('\n', cursor);
    final bool isCloser = isFrontmatterCloserLine(
      source,
      cursor,
      nextNl == -1 ? source.length : nextNl,
      opener,
    );

    if (isCloser) {
      final String raw = source.substring(rawStart, cursor);
      final int endOffset = nextNl == -1 ? source.length : nextNl + 1;
      final Map<String, Object?> entries = opener == 0x2D
          ? _parseYamlEntries(raw)
          : _parseTomlEntries(raw);
      final FrontmatterNode node = createFrozenFrontmatterNode(
        blockId: 'frontmatter-0',
        frontmatter: MarkdownFrontmatter(
          raw: raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw,
          format: format,
          entries: entries,
        ),
        span: SourceSpan(
          startOffset: startOffset,
          endOffset: endOffset,
          startLine: 1,
          endLine: lineNumber,
        ),
      );
      return ParsedFrontmatter(
        node: node,
        bodyStartOffset: endOffset,
        bodyStartLine: nextNl == -1 ? lineNumber : lineNumber + 1,
      );
    }

    if (nextNl == -1) {
      break;
    }
    cursor = nextNl + 1;
    lineNumber++;
  }
  return null;
}

/// Maximum number of frontmatter entries parsed per document across all levels.
const int maxFrontmatterEntries = 1024;

final class _FrontmatterBudget {
  int _entryCount = 0;

  /// Charges one stored entry against [maxFrontmatterEntries] and returns
  /// whether the entry is kept.
  bool tryAdmitEntry() {
    if (_entryCount < maxFrontmatterEntries) {
      _entryCount++;
      return true;
    }
    return false;
  }

  /// Returns whether [depth] fits within
  /// [MarkdownFrontmatter.maxStructuredDepth].
  bool allowsDepth(int depth) =>
      depth <= MarkdownFrontmatter.maxStructuredDepth;

  /// Charges each element of [items] through [tryAdmitEntry] and returns an
  /// unmodifiable list of the kept prefix.
  List<Object?> admitFlowItems(List<Object?> items) {
    int kept = 0;
    for (int i = 0; i < items.length; i++) {
      if (tryAdmitEntry()) {
        kept++;
      }
    }
    if (kept == 0) {
      return const <Object?>[];
    }
    final List<Object?> slice = kept == items.length
        ? items
        : items.sublist(0, kept);
    return List<Object?>.unmodifiable(slice);
  }
}

Map<String, Object?> _parseYamlEntries(String raw) {
  if (raw.isEmpty) {
    return const <String, Object?>{};
  }
  final String trimmedRaw = raw.endsWith('\n')
      ? raw.substring(0, raw.length - 1)
      : raw;
  return _StructuredYamlParser(trimmedRaw.split('\n')).parse();
}

bool _isBlockScalarIndicator(int cu) => cu == 0x7C || cu == 0x3E;

int _findYamlMappingColonSlice(String s, int start, int end) {
  int quote = 0;
  for (int i = start; i < end; i++) {
    final int cu = s.codeUnitAt(i);
    if (quote != 0) {
      if (quote == 0x22 && cu == 0x5C && i + 1 < end) {
        i++;
        continue;
      }
      if (quote == 0x27 &&
          cu == 0x27 &&
          i + 1 < end &&
          s.codeUnitAt(i + 1) == 0x27) {
        i++;
        continue;
      }
      if (cu == quote) {
        quote = 0;
      }
      continue;
    }
    if (cu == 0x22 || cu == 0x27) {
      quote = cu;
      continue;
    }
    if (cu == 0x3A && i > start) {
      if (i + 1 == end ||
          s.codeUnitAt(i + 1) == 0x20 ||
          s.codeUnitAt(i + 1) == 0x09) {
        return i;
      }
    }
  }
  return -1;
}

String _stripYamlInlineComment(String s) {
  int quote = 0;
  for (int i = 0; i < s.length; i++) {
    final int cu = s.codeUnitAt(i);
    if (quote != 0) {
      if (quote == 0x22 && cu == 0x5C && i + 1 < s.length) {
        i++;
        continue;
      }
      if (quote == 0x27 &&
          cu == 0x27 &&
          i + 1 < s.length &&
          s.codeUnitAt(i + 1) == 0x27) {
        i++;
        continue;
      }
      if (cu == quote) {
        quote = 0;
      }
      continue;
    }
    if (cu == 0x22 || cu == 0x27) {
      quote = cu;
      continue;
    }
    if (cu == 0x23 &&
        (i == 0 ||
            s.codeUnitAt(i - 1) == 0x20 ||
            s.codeUnitAt(i - 1) == 0x09)) {
      return s.substring(0, i).trimRight();
    }
  }
  return s.trimRight();
}

int _hexDigitValue(int cu) {
  if (cu >= 0x30 && cu <= 0x39) {
    return cu - 0x30;
  }
  if (cu >= 0x41 && cu <= 0x46) {
    return cu - 0x41 + 10;
  }
  if (cu >= 0x61 && cu <= 0x66) {
    return cu - 0x61 + 10;
  }
  return -1;
}

/// Validates and unescapes a closed YAML single-quoted or double-quoted scalar.
///
/// Returns `null` when [s] is unclosed, has trailing characters after the
/// closing quote, or uses an unsupported double-quote escape sequence.
String? _tryUnescapeYamlQuoted(String s) {
  final int len = s.length;
  if (len < 2) {
    return null;
  }
  final int quote = s.codeUnitAt(0);
  if (quote == 0x27) {
    StringBuffer? buf;
    int i = 1;
    while (i < len) {
      final int cu = s.codeUnitAt(i);
      if (cu == 0x27) {
        if (i + 1 < len && s.codeUnitAt(i + 1) == 0x27) {
          buf ??= StringBuffer(s.substring(1, i));
          buf.writeCharCode(0x27);
          i += 2;
          continue;
        }
        if (i != len - 1) {
          return null;
        }
        return buf == null ? s.substring(1, len - 1) : buf.toString();
      }
      buf?.writeCharCode(cu);
      i++;
    }
    return null;
  }
  if (quote == 0x22) {
    StringBuffer? buf;
    int i = 1;
    while (i < len) {
      final int cu = s.codeUnitAt(i);
      if (cu == 0x22) {
        if (i != len - 1) {
          return null;
        }
        return buf == null ? s.substring(1, len - 1) : buf.toString();
      }
      if (cu == 0x5C) {
        if (i + 1 >= len) {
          return null;
        }
        buf ??= StringBuffer(s.substring(1, i));
        final int esc = s.codeUnitAt(i + 1);
        switch (esc) {
          case 0x22: // \"
            buf.writeCharCode(0x22);
            i += 2;
          case 0x5C: // \\
            buf.writeCharCode(0x5C);
            i += 2;
          case 0x2F: // \/
            buf.writeCharCode(0x2F);
            i += 2;
          case 0x6E: // \n
            buf.writeCharCode(0x0A);
            i += 2;
          case 0x74: // \t
            buf.writeCharCode(0x09);
            i += 2;
          case 0x72: // \r
            buf.writeCharCode(0x0D);
            i += 2;
          case 0x75: // \uXXXX
            if (i + 6 >= len) {
              return null;
            }
            final int d0 = _hexDigitValue(s.codeUnitAt(i + 2));
            final int d1 = _hexDigitValue(s.codeUnitAt(i + 3));
            final int d2 = _hexDigitValue(s.codeUnitAt(i + 4));
            final int d3 = _hexDigitValue(s.codeUnitAt(i + 5));
            if (d0 < 0 || d1 < 0 || d2 < 0 || d3 < 0) {
              return null;
            }
            final int codeUnit = (d0 << 12) | (d1 << 8) | (d2 << 4) | d3;
            if (codeUnit >= 0xD800 && codeUnit <= 0xDFFF) {
              return null;
            }
            buf.writeCharCode(codeUnit);
            i += 6;
          default:
            return null;
        }
        continue;
      }
      buf?.writeCharCode(cu);
      i++;
    }
    return null;
  }
  return null;
}

bool _isUnsupportedPlainScalar(String s, {bool rejectBlockScalars = false}) {
  if (s.isEmpty) {
    return false;
  }
  final int cu = s.codeUnitAt(0);
  if (cu == 0x26 || // &
      cu == 0x2A || // *
      cu == 0x21 || // !
      cu == 0x7B || // {
      cu == 0x7D || // }
      cu == 0x5B || // [
      cu == 0x5D || // ]
      cu == 0x2C || // ,
      cu == 0x25 || // %
      cu == 0x40 || // @
      cu == 0x60 || // `
      cu == 0x23 || // #
      cu == 0x22 || // "
      cu == 0x27) {
    return true;
  }
  if (rejectBlockScalars && (cu == 0x7C || cu == 0x3E)) {
    return true;
  }
  if ((cu == 0x3F || cu == 0x3A || cu == 0x2D) &&
      (s.length == 1 || s.codeUnitAt(1) == 0x20 || s.codeUnitAt(1) == 0x09)) {
    return true;
  }
  return false;
}

/// Validates and parses a single-line YAML flow sequence `[...]`.
///
/// Returns `null` when [raw] contains unsupported or malformed constructs
/// (nested collections, flow mappings, unclosed quotes, unsupported escapes,
/// post-quote trailing tokens, empty comma slots, or unsupported indicators).
List<Object?>? _tryParseYamlFlowArray(String raw) {
  final int len = raw.length;
  if (len < 2 || raw.codeUnitAt(0) != 0x5B || raw.codeUnitAt(len - 1) != 0x5D) {
    return null;
  }
  final List<Object?> items = <Object?>[];
  final int end = len - 1;
  int i = 1;
  while (true) {
    while (i < end &&
        (raw.codeUnitAt(i) == 0x20 || raw.codeUnitAt(i) == 0x09)) {
      i++;
    }
    if (i >= end) {
      break;
    }
    final int cu = raw.codeUnitAt(i);
    if (cu == 0x2C || cu == 0x5B || cu == 0x5D || cu == 0x7B || cu == 0x7D) {
      return null;
    }
    if (cu == 0x22 || cu == 0x27) {
      final int quote = cu;
      int j = i + 1;
      int closeIdx = -1;
      while (j < end) {
        final int c = raw.codeUnitAt(j);
        if (quote == 0x22 && c == 0x5C && j + 1 < end) {
          j += 2;
          continue;
        }
        if (quote == 0x27 &&
            c == 0x27 &&
            j + 1 < end &&
            raw.codeUnitAt(j + 1) == 0x27) {
          j += 2;
          continue;
        }
        if (c == quote) {
          closeIdx = j;
          break;
        }
        j++;
      }
      if (closeIdx < 0) {
        return null;
      }
      final String? unescaped = _tryUnescapeYamlQuoted(
        raw.substring(i, closeIdx + 1),
      );
      if (unescaped == null) {
        return null;
      }
      items.add(unescaped);
      i = closeIdx + 1;
      while (i < end &&
          (raw.codeUnitAt(i) == 0x20 || raw.codeUnitAt(i) == 0x09)) {
        i++;
      }
      if (i < end) {
        if (raw.codeUnitAt(i) != 0x2C) {
          return null;
        }
        i++;
      }
      continue;
    }

    final int elemStart = i;
    while (i < end) {
      final int c = raw.codeUnitAt(i);
      if (c == 0x2C) {
        break;
      }
      if (c == 0x5B || c == 0x5D || c == 0x7B || c == 0x7D) {
        return null;
      }
      if (c == 0x3A) {
        final bool isMapColon =
            i + 1 == end ||
            raw.codeUnitAt(i + 1) == 0x20 ||
            raw.codeUnitAt(i + 1) == 0x09 ||
            raw.codeUnitAt(i + 1) == 0x2C;
        if (isMapColon) {
          return null;
        }
      }
      if (c == 0x23 &&
          (i == elemStart ||
              raw.codeUnitAt(i - 1) == 0x20 ||
              raw.codeUnitAt(i - 1) == 0x09)) {
        return null;
      }
      i++;
    }
    int elemEnd = i;
    while (elemEnd > elemStart &&
        (raw.codeUnitAt(elemEnd - 1) == 0x20 ||
            raw.codeUnitAt(elemEnd - 1) == 0x09)) {
      elemEnd--;
    }
    if (elemEnd <= elemStart) {
      return null;
    }
    final String token = raw.substring(elemStart, elemEnd);
    if (_isUnsupportedPlainScalar(token, rejectBlockScalars: true)) {
      return null;
    }
    items.add(_resolveYamlScalar(token));
    if (i < end && raw.codeUnitAt(i) == 0x2C) {
      i++;
    }
  }
  return items;
}

final class _StructuredYamlParser {
  _StructuredYamlParser(this.lines);

  final List<String> lines;
  final _FrontmatterBudget _budget = _FrontmatterBudget();
  bool _failed = false;

  Map<String, Object?> parse() {
    final int first = _skipBlankAndComments(0);
    if (_failed || first >= lines.length) {
      return const <String, Object?>{};
    }
    final int rootIndent = _measureIndent(lines[first]);
    if (_failed || rootIndent != 0) {
      return const <String, Object?>{};
    }
    final ({Map<String, Object?> map, int nextIndex})? root = _parseMapping(
      first,
      0,
      1,
    );
    if (_failed || root == null) {
      return const <String, Object?>{};
    }
    final int trailing = _skipBlankAndComments(root.nextIndex);
    if (_failed || trailing < lines.length) {
      return const <String, Object?>{};
    }
    return root.map;
  }

  int _measureIndent(String line) {
    int i = 0;
    while (i < line.length && line.codeUnitAt(i) == 0x20) {
      i++;
    }
    if (i < line.length && line.codeUnitAt(i) == 0x09) {
      _failed = true;
      return -1;
    }
    return i;
  }

  int _skipBlankAndComments(int index) {
    int i = index;
    while (i < lines.length) {
      final String line = lines[i];
      int p = 0;
      while (p < line.length && line.codeUnitAt(p) == 0x20) {
        p++;
      }
      if (p == line.length) {
        i++;
        continue;
      }
      if (line.codeUnitAt(p) == 0x09) {
        int q = p;
        while (q < line.length &&
            (line.codeUnitAt(q) == 0x20 || line.codeUnitAt(q) == 0x09)) {
          q++;
        }
        if (q == line.length) {
          i++;
          continue;
        }
        _failed = true;
        return i;
      }
      if (line.codeUnitAt(p) == 0x23) {
        i++;
        continue;
      }
      return i;
    }
    return i;
  }

  String? _parseYamlKey(String rawKey) {
    if (rawKey.isEmpty) {
      return null;
    }
    final int cu = rawKey.codeUnitAt(0);
    if (cu == 0x22 || cu == 0x27) {
      return _tryUnescapeYamlQuoted(rawKey);
    }
    if (_isUnsupportedPlainScalar(rawKey, rejectBlockScalars: true)) {
      return null;
    }
    return rawKey;
  }

  ({Object? value})? _parseValidatedScalar(String raw) {
    final int cu = raw.codeUnitAt(0);
    if (cu == 0x22 || cu == 0x27) {
      final String? unescaped = _tryUnescapeYamlQuoted(raw);
      if (unescaped == null) {
        _failed = true;
        return null;
      }
      return (value: unescaped);
    }
    if (_isUnsupportedPlainScalar(raw, rejectBlockScalars: true)) {
      _failed = true;
      return null;
    }
    return (value: _resolveYamlScalar(raw));
  }

  ({Map<String, Object?> map, int nextIndex})? _parseMapping(
    int startIndex,
    int expectedIndent,
    int depth,
  ) {
    if (!_budget.allowsDepth(depth)) {
      _failed = true;
      return null;
    }
    final Map<String, Object?> map = <String, Object?>{};
    final int nextIndex = _parseMappingEntriesInto(
      map,
      startIndex,
      expectedIndent,
      depth,
    );
    if (_failed) {
      return null;
    }
    return (map: Map<String, Object?>.unmodifiable(map), nextIndex: nextIndex);
  }

  int _parseMappingEntriesInto(
    Map<String, Object?> map,
    int startIndex,
    int expectedIndent,
    int depth,
  ) {
    int i = startIndex;
    while (true) {
      i = _skipBlankAndComments(i);
      if (_failed || i >= lines.length) {
        return i;
      }
      final int indent = _measureIndent(lines[i]);
      if (_failed) {
        return i;
      }
      if (indent < expectedIndent) {
        return i;
      }
      if (indent > expectedIndent) {
        _failed = true;
        return i;
      }
      final String content = lines[i].substring(indent);
      if (content == '-' ||
          content.startsWith('- ') ||
          content.startsWith('-\t') ||
          content == '?' ||
          content.startsWith('? ') ||
          content.startsWith('?\t') ||
          content.startsWith('%')) {
        _failed = true;
        return i;
      }
      final int colon = _findYamlMappingColonSlice(content, 0, content.length);
      if (colon <= 0) {
        _failed = true;
        return i;
      }
      final String? key = _parseYamlKey(content.substring(0, colon).trim());
      if (key == null) {
        _failed = true;
        return i;
      }
      final String rest = _stripYamlInlineComment(
        content.substring(colon + 1).trim(),
      );
      final bool isNewKey = !map.containsKey(key);
      final bool acceptKey = !isNewKey || _budget.tryAdmitEntry();
      final ({Object? value, int nextIndex})? parsed = _parseValueAfterColon(
        i,
        indent,
        rest,
        depth,
      );
      if (_failed || parsed == null) {
        return i;
      }
      if (acceptKey) {
        map[key] = parsed.value;
      }
      i = parsed.nextIndex;
    }
  }

  ({Object? value, int nextIndex})? _parseValueAfterColon(
    int lineIndex,
    int keyIndent,
    String rest,
    int depth,
  ) {
    if (rest.isEmpty) {
      final int next = _skipBlankAndComments(lineIndex + 1);
      if (_failed) {
        return null;
      }
      if (next >= lines.length) {
        return (value: null, nextIndex: next);
      }
      final int nextIndent = _measureIndent(lines[next]);
      if (_failed) {
        return null;
      }
      final String nextContent = lines[next].substring(nextIndent);
      final bool isSeq =
          nextContent == '-' ||
          nextContent.startsWith('- ') ||
          nextContent.startsWith('-\t');
      if (isSeq && nextIndent >= keyIndent) {
        final ({List<Object?> list, int nextIndex})? seq = _parseSequence(
          next,
          nextIndent,
          depth + 1,
        );
        if (_failed || seq == null) {
          return null;
        }
        return (value: seq.list, nextIndex: seq.nextIndex);
      }
      if (nextIndent > keyIndent) {
        final ({Map<String, Object?> map, int nextIndex})? child =
            _parseMapping(next, nextIndent, depth + 1);
        if (_failed || child == null) {
          return null;
        }
        return (value: child.map, nextIndex: child.nextIndex);
      }
      return (value: null, nextIndex: next);
    }

    final int first = rest.codeUnitAt(0);
    if (_isBlockScalarIndicator(first)) {
      return _parseBlockScalar(lineIndex + 1, keyIndent, rest);
    }
    if (first == 0x5B) {
      if (!_budget.allowsDepth(depth + 1)) {
        _failed = true;
        return null;
      }
      final List<Object?>? items = _tryParseYamlFlowArray(rest);
      if (items == null) {
        _failed = true;
        return null;
      }
      final List<Object?> bounded = _budget.admitFlowItems(items);
      return (value: bounded, nextIndex: lineIndex + 1);
    }
    final ({Object? value})? scalar = _parseValidatedScalar(rest);
    if (_failed || scalar == null) {
      return null;
    }
    return (value: scalar.value, nextIndex: lineIndex + 1);
  }

  ({List<Object?> list, int nextIndex})? _parseSequence(
    int startIndex,
    int expectedIndent,
    int depth,
  ) {
    if (!_budget.allowsDepth(depth)) {
      _failed = true;
      return null;
    }
    final List<Object?> items = <Object?>[];
    final int nextIndex = _parseSequenceItemsInto(
      items,
      startIndex,
      expectedIndent,
      depth,
    );
    if (_failed) {
      return null;
    }
    return (list: List<Object?>.unmodifiable(items), nextIndex: nextIndex);
  }

  ({List<Object?> list, int nextIndex})? _parseCompactSequence(
    int lineIndex,
    int dashIndent,
    String firstContentFromDash,
    int depth,
  ) {
    if (!_budget.allowsDepth(depth)) {
      _failed = true;
      return null;
    }
    final List<Object?> items = <Object?>[];
    final bool acceptFirst = _budget.tryAdmitEntry();
    final ({Object? value, int nextIndex})? firstItem = _parseSequenceItem(
      lineIndex,
      dashIndent,
      firstContentFromDash,
      depth,
    );
    if (_failed || firstItem == null) {
      return null;
    }
    if (acceptFirst) {
      items.add(firstItem.value);
    }
    final int nextIndex = _parseSequenceItemsInto(
      items,
      firstItem.nextIndex,
      dashIndent,
      depth,
    );
    if (_failed) {
      return null;
    }
    return (list: List<Object?>.unmodifiable(items), nextIndex: nextIndex);
  }

  int _parseSequenceItemsInto(
    List<Object?> items,
    int startIndex,
    int expectedIndent,
    int depth,
  ) {
    int i = startIndex;
    while (true) {
      i = _skipBlankAndComments(i);
      if (_failed || i >= lines.length) {
        return i;
      }
      final int indent = _measureIndent(lines[i]);
      if (_failed) {
        return i;
      }
      if (indent < expectedIndent) {
        return i;
      }
      if (indent > expectedIndent) {
        _failed = true;
        return i;
      }
      final String content = lines[i].substring(indent);
      final bool isSeqItem =
          content == '-' ||
          content.startsWith('- ') ||
          content.startsWith('-\t');
      if (!isSeqItem) {
        return i;
      }
      final bool acceptItem = _budget.tryAdmitEntry();
      final ({Object? value, int nextIndex})? parsed = _parseSequenceItem(
        i,
        indent,
        content,
        depth,
      );
      if (_failed || parsed == null) {
        return i;
      }
      if (acceptItem) {
        items.add(parsed.value);
      }
      i = parsed.nextIndex;
    }
  }

  ({Object? value, int nextIndex})? _parseSequenceItem(
    int lineIndex,
    int dashIndent,
    String content,
    int depth,
  ) {
    if (content.length > 1 && content.codeUnitAt(1) == 0x09) {
      _failed = true;
      return null;
    }
    int afterSpaces = 1;
    while (afterSpaces < content.length &&
        content.codeUnitAt(afterSpaces) == 0x20) {
      afterSpaces++;
    }
    if (afterSpaces < content.length &&
        content.codeUnitAt(afterSpaces) == 0x09) {
      _failed = true;
      return null;
    }
    final int itemContentIndent = dashIndent + afterSpaces;
    final String rawAfterSpaces = afterSpaces < content.length
        ? content.substring(afterSpaces)
        : '';

    // Compact nested block sequence (`- - item`, `- - name: Ada`).
    if (rawAfterSpaces == '-' ||
        rawAfterSpaces.startsWith('- ') ||
        rawAfterSpaces.startsWith('-\t')) {
      final ({List<Object?> list, int nextIndex})? nested =
          _parseCompactSequence(
            lineIndex,
            itemContentIndent,
            rawAfterSpaces,
            depth + 1,
          );
      if (_failed || nested == null) {
        return null;
      }
      return (value: nested.list, nextIndex: nested.nextIndex);
    }

    final String itemRaw = rawAfterSpaces.isEmpty
        ? ''
        : _stripYamlInlineComment(rawAfterSpaces);
    if (itemRaw.isEmpty) {
      final int next = _skipBlankAndComments(lineIndex + 1);
      if (_failed) {
        return null;
      }
      if (next < lines.length) {
        final int nextIndent = _measureIndent(lines[next]);
        if (_failed) {
          return null;
        }
        if (nextIndent > dashIndent) {
          final String nextContent = lines[next].substring(nextIndent);
          final bool nestedSeq =
              nextContent == '-' ||
              nextContent.startsWith('- ') ||
              nextContent.startsWith('-\t');
          if (nestedSeq) {
            final ({List<Object?> list, int nextIndex})? seq = _parseSequence(
              next,
              nextIndent,
              depth + 1,
            );
            if (_failed || seq == null) {
              return null;
            }
            return (value: seq.list, nextIndex: seq.nextIndex);
          }
          final ({Map<String, Object?> map, int nextIndex})? child =
              _parseMapping(next, nextIndent, depth + 1);
          if (_failed || child == null) {
            return null;
          }
          return (value: child.map, nextIndex: child.nextIndex);
        }
      }
      return (value: null, nextIndex: next);
    }
    if (itemRaw == '?' ||
        itemRaw.startsWith('? ') ||
        itemRaw.startsWith('?\t')) {
      _failed = true;
      return null;
    }
    if (_isBlockScalarIndicator(itemRaw.codeUnitAt(0))) {
      final ({String value, int nextIndex})? scalar = _parseBlockScalar(
        lineIndex + 1,
        dashIndent,
        itemRaw,
      );
      if (_failed || scalar == null) {
        return null;
      }
      return (value: scalar.value, nextIndex: scalar.nextIndex);
    }
    if (itemRaw.codeUnitAt(0) == 0x5B) {
      if (!_budget.allowsDepth(depth + 1)) {
        _failed = true;
        return null;
      }
      final List<Object?>? parsed = _tryParseYamlFlowArray(itemRaw);
      if (parsed == null) {
        _failed = true;
        return null;
      }
      final List<Object?> bounded = _budget.admitFlowItems(parsed);
      return (value: bounded, nextIndex: lineIndex + 1);
    }
    final int colon = _findYamlMappingColonSlice(itemRaw, 0, itemRaw.length);
    if (colon > 0) {
      if (!_budget.allowsDepth(depth + 1)) {
        _failed = true;
        return null;
      }
      final String? key = _parseYamlKey(itemRaw.substring(0, colon).trim());
      if (key == null) {
        _failed = true;
        return null;
      }
      final String rest = _stripYamlInlineComment(
        itemRaw.substring(colon + 1).trim(),
      );
      final Map<String, Object?> itemMap = <String, Object?>{};
      final bool acceptFirstKey = _budget.tryAdmitEntry();
      final ({Object? value, int nextIndex})? firstVal = _parseValueAfterColon(
        lineIndex,
        itemContentIndent,
        rest,
        depth + 1,
      );
      if (_failed || firstVal == null) {
        return null;
      }
      if (acceptFirstKey) {
        itemMap[key] = firstVal.value;
      }
      final int nextIdx = _parseMappingEntriesInto(
        itemMap,
        firstVal.nextIndex,
        itemContentIndent,
        depth + 1,
      );
      if (_failed) {
        return null;
      }
      return (
        value: Map<String, Object?>.unmodifiable(itemMap),
        nextIndex: nextIdx,
      );
    }
    final ({Object? value})? scalar = _parseValidatedScalar(itemRaw);
    if (_failed || scalar == null) {
      return null;
    }
    return (value: scalar.value, nextIndex: lineIndex + 1);
  }

  ({String value, int nextIndex})? _parseBlockScalar(
    int startIndex,
    int parentIndent,
    String header,
  ) {
    final bool isFolded = header.codeUnitAt(0) == 0x3E;
    int chomp = 0; // -1 = strip, 0 = clip, 1 = keep
    int explicitIndent = 0;
    int p = 1;
    while (p < header.length) {
      final int cu = header.codeUnitAt(p);
      if (cu == 0x2D && chomp == 0) {
        chomp = -1;
        p++;
      } else if (cu == 0x2B && chomp == 0) {
        chomp = 1;
        p++;
      } else if (cu >= 0x31 && cu <= 0x39 && explicitIndent == 0) {
        explicitIndent = cu - 0x30;
        p++;
      } else {
        break;
      }
    }
    if (p < header.length) {
      final int cu = header.codeUnitAt(p);
      if (cu != 0x20 && cu != 0x09) {
        _failed = true;
        return null;
      }
      while (p < header.length &&
          (header.codeUnitAt(p) == 0x20 || header.codeUnitAt(p) == 0x09)) {
        p++;
      }
      if (p < header.length && header.codeUnitAt(p) != 0x23) {
        _failed = true;
        return null;
      }
    }

    int blockIndent = explicitIndent > 0 ? parentIndent + explicitIndent : -1;
    if (blockIndent < 0) {
      int maxLeadingSpaces = 0;
      int scan = startIndex;
      while (scan < lines.length) {
        final String line = lines[scan];
        int s = 0;
        while (s < line.length && line.codeUnitAt(s) == 0x20) {
          s++;
        }
        if (s < line.length && line.codeUnitAt(s) == 0x09) {
          _failed = true;
          return null;
        }
        if (s == line.length) {
          if (s > maxLeadingSpaces) {
            maxLeadingSpaces = s;
          }
          scan++;
          continue;
        }
        if (s > parentIndent) {
          if (maxLeadingSpaces > s) {
            _failed = true;
            return null;
          }
          blockIndent = s;
        }
        break;
      }
      if (blockIndent < 0) {
        // No content lines at all; count only blank lines before the next line.
        final int blankCount = scan - startIndex;
        final String emptyResult = chomp == 1 ? '\n' * blankCount : '';
        return (value: emptyResult, nextIndex: scan);
      }
    }

    final List<String?> contentLines = <String?>[];
    int pendingEmpty = 0;
    int i = startIndex;
    while (i < lines.length) {
      final String line = lines[i];
      int s = 0;
      final int prefixLimit = line.length < blockIndent
          ? line.length
          : blockIndent;
      while (s < prefixLimit) {
        final int cu = line.codeUnitAt(s);
        if (cu == 0x09) {
          _failed = true;
          return null;
        }
        if (cu != 0x20) {
          break;
        }
        s++;
      }
      if (s < blockIndent) {
        // Check if this line is blank (all spaces).
        if (s == line.length) {
          pendingEmpty++;
          i++;
          continue;
        }
        // Non-blank line indented less than `blockIndent`: block scalar ends.
        break;
      }
      // Line has at least `blockIndent` leading spaces.
      final String body = line.substring(blockIndent);
      if (body.isEmpty) {
        pendingEmpty++;
        i++;
        continue;
      }
      for (int e = 0; e < pendingEmpty; e++) {
        contentLines.add(null);
      }
      pendingEmpty = 0;
      contentLines.add(body);
      i++;
    }

    final StringBuffer out = StringBuffer();
    if (contentLines.isEmpty) {
      if (chomp == 1) {
        for (int e = 0; e < pendingEmpty; e++) {
          out.write('\n');
        }
      }
      return (value: out.toString(), nextIndex: i);
    }

    if (!isFolded) {
      for (int k = 0; k < contentLines.length; k++) {
        if (k > 0) {
          out.write('\n');
        }
        final String? line = contentLines[k];
        if (line != null) {
          out.write(line);
        }
      }
    } else {
      bool hasPrev = false;
      bool prevMoreIndented = false;
      int emptyRun = 0;
      for (int k = 0; k < contentLines.length; k++) {
        final String? line = contentLines[k];
        if (line == null) {
          emptyRun++;
          continue;
        }
        final bool moreIndented =
            line.isNotEmpty &&
            (line.codeUnitAt(0) == 0x20 || line.codeUnitAt(0) == 0x09);
        if (!hasPrev) {
          for (int e = 0; e < emptyRun; e++) {
            out.write('\n');
          }
        } else if (prevMoreIndented || moreIndented) {
          for (int e = 0; e < emptyRun + 1; e++) {
            out.write('\n');
          }
        } else if (emptyRun > 0) {
          for (int e = 0; e < emptyRun; e++) {
            out.write('\n');
          }
        } else {
          out.write(' ');
        }
        out.write(line);
        hasPrev = true;
        prevMoreIndented = moreIndented;
        emptyRun = 0;
      }
    }

    if (chomp == 0) {
      out.write('\n');
    } else if (chomp == 1) {
      out.write('\n');
      for (int e = 0; e < pendingEmpty; e++) {
        out.write('\n');
      }
    }
    return (value: out.toString(), nextIndex: i);
  }
}

/// Package-internal test hook for `_FrontmatterNumber.withinSigned64`.
@visibleForTesting
bool debugFrontmatterWithinSigned64(int sign, int radix, String digits) =>
    _FrontmatterNumber.withinSigned64(sign, radix, digits);

abstract final class _FrontmatterNumber {
  static const String _maxSafeBin =
      '11111111111111111111111111111111111111111111111111111';
  static const String _maxSafeOct = '377777777777777777';
  static const String _maxSafeDec = '9007199254740991';
  static const String _maxSafeHex = '1FFFFFFFFFFFFF';

  static const String _maxPos64Bin =
      '111111111111111111111111111111111111111111111111111111111111111';
  static const String _maxPos64Oct = '777777777777777777777';
  static const String _maxPos64Dec = '9223372036854775807';
  static const String _maxPos64Hex = '7FFFFFFFFFFFFFFF';

  static const String _maxNeg64Bin =
      '1000000000000000000000000000000000000000000000000000000000000000';
  static const String _maxNeg64Oct = '1000000000000000000000';
  static const String _maxNeg64Dec = '9223372036854775808';
  static const String _maxNeg64Hex = '8000000000000000';

  static Object resolveInteger({
    required String source,
    required int sign,
    required int radix,
    required String digits,
  }) {
    if (!withinSafeInteger(radix, digits)) {
      return source;
    }
    final int magnitude = int.parse(digits, radix: radix);
    if (magnitude == 0) {
      return 0;
    }
    return sign < 0 ? -magnitude : magnitude;
  }

  static Object resolveFloat(String source) {
    final double? value = double.tryParse(source);
    if (value == null || !value.isFinite) {
      return source;
    }
    return value;
  }

  static bool withinSafeInteger(int radix, String digits) {
    final String bound = switch (radix) {
      10 => _maxSafeDec,
      16 => _maxSafeHex,
      8 => _maxSafeOct,
      2 => _maxSafeBin,
      _ => throw ArgumentError.value(radix, 'radix'),
    };
    return _magnitudeAtMost(digits, bound);
  }

  static bool withinSigned64(int sign, int radix, String digits) {
    if (sign < 0) {
      final String bound = switch (radix) {
        10 => _maxNeg64Dec,
        16 => _maxNeg64Hex,
        8 => _maxNeg64Oct,
        2 => _maxNeg64Bin,
        _ => throw ArgumentError.value(radix, 'radix'),
      };
      return _magnitudeAtMost(digits, bound);
    }
    final String bound = switch (radix) {
      10 => _maxPos64Dec,
      16 => _maxPos64Hex,
      8 => _maxPos64Oct,
      2 => _maxPos64Bin,
      _ => throw ArgumentError.value(radix, 'radix'),
    };
    return _magnitudeAtMost(digits, bound);
  }

  static bool _magnitudeAtMost(String digits, String upperBound) {
    int start = 0;
    final int len = digits.length;
    while (start < len && digits.codeUnitAt(start) == 0x30) {
      start++;
    }
    final int sigLen = len - start;
    if (sigLen != upperBound.length) {
      return sigLen < upperBound.length;
    }
    for (int i = 0; i < sigLen; i++) {
      int cu = digits.codeUnitAt(start + i);
      if (cu >= 0x61 && cu <= 0x66) {
        cu -= 0x20;
      }
      final int b = upperBound.codeUnitAt(i);
      if (cu != b) {
        return cu < b;
      }
    }
    return true;
  }
}

Object? _resolveYamlScalar(String value) {
  final int len = value.length;
  if (len == 0) {
    return null;
  }
  final int c0 = value.codeUnitAt(0);
  if (c0 > 0x39) {
    switch (c0) {
      case 0x7E: // ~
        return len == 1 ? null : value;
      case 0x6E: // n
        return value == 'null' ? null : value;
      case 0x4E: // N
        return (value == 'Null' || value == 'NULL') ? null : value;
      case 0x74: // t
        return value == 'true' ? true : value;
      case 0x54: // T
        return (value == 'True' || value == 'TRUE') ? true : value;
      case 0x66: // f
        return value == 'false' ? false : value;
      case 0x46: // F
        return (value == 'False' || value == 'FALSE') ? false : value;
      default:
        return value;
    }
  }
  if (c0 >= 0x30 || c0 == 0x2D || c0 == 0x2B || c0 == 0x2E) {
    return _resolveYamlNumber(value, c0);
  }
  return value;
}

Object _resolveYamlNumber(String value, int c0) {
  final int len = value.length;
  if (c0 == 0x30 && len >= 2) {
    final int c1 = value.codeUnitAt(1);
    if (c1 == 0x6F) {
      if (len < 3) {
        return value;
      }
      for (int i = 2; i < len; i++) {
        final int cu = value.codeUnitAt(i);
        if (cu < 0x30 || cu > 0x37) {
          return value;
        }
      }
      return _FrontmatterNumber.resolveInteger(
        source: value,
        sign: 1,
        radix: 8,
        digits: value.substring(2),
      );
    }
    if (c1 == 0x78) {
      if (len < 3) {
        return value;
      }
      for (int i = 2; i < len; i++) {
        if (_hexDigitValue(value.codeUnitAt(i)) < 0) {
          return value;
        }
      }
      return _FrontmatterNumber.resolveInteger(
        source: value,
        sign: 1,
        radix: 16,
        digits: value.substring(2),
      );
    }
  }

  int sign = 1;
  int pos = 0;
  if (c0 == 0x2D) {
    sign = -1;
    pos = 1;
  } else if (c0 == 0x2B) {
    pos = 1;
  }
  if (pos == len) {
    return value;
  }

  final int intStart = pos;
  while (pos < len && isAsciiDigit(value.codeUnitAt(pos))) {
    pos++;
  }
  final int intDigits = pos - intStart;
  if (pos == len) {
    return _FrontmatterNumber.resolveInteger(
      source: value,
      sign: sign,
      radix: 10,
      digits: intStart == 0 ? value : value.substring(intStart),
    );
  }

  if (value.codeUnitAt(pos) == 0x2E) {
    pos++;
    final int fracStart = pos;
    while (pos < len && isAsciiDigit(value.codeUnitAt(pos))) {
      pos++;
    }
    if (intDigits == 0 && pos == fracStart) {
      return value;
    }
  } else if (intDigits == 0) {
    return value;
  }

  if (pos < len) {
    final int expChar = value.codeUnitAt(pos);
    if (expChar == 0x65 || expChar == 0x45) {
      pos++;
      if (pos < len) {
        final int expSign = value.codeUnitAt(pos);
        if (expSign == 0x2B || expSign == 0x2D) {
          pos++;
        }
      }
      final int expStart = pos;
      while (pos < len && isAsciiDigit(value.codeUnitAt(pos))) {
        pos++;
      }
      if (pos == expStart) {
        return value;
      }
    }
  }

  if (pos != len) {
    return value;
  }
  return _FrontmatterNumber.resolveFloat(value);
}

Map<String, Object?> _parseTomlEntries(String raw) {
  final Map<String, Object?> entries = <String, Object?>{};
  final List<String> lines = raw.split('\n');
  for (final String line in lines) {
    final String trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      continue;
    }
    final int eq = trimmed.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final String key = _unquoteToml(trimmed.substring(0, eq).trim());
    if (key.isEmpty) {
      continue;
    }
    if (!entries.containsKey(key) && entries.length >= maxFrontmatterEntries) {
      continue;
    }
    final String val = trimmed.substring(eq + 1).trim();
    if (val.startsWith('[') && val.endsWith(']')) {
      entries[key] = List<Object?>.unmodifiable(
        _parseTomlInlineArray(val.substring(1, val.length - 1)),
      );
    } else {
      entries[key] = _parseTomlScalar(val);
    }
  }
  return Map<String, Object?>.unmodifiable(entries);
}

List<Object?> _parseTomlInlineArray(String inner) {
  final List<Object?> items = <Object?>[];
  if (inner.trim().isEmpty) {
    return items;
  }
  final StringBuffer current = StringBuffer();
  String? quote;
  for (int i = 0; i < inner.length; i++) {
    final String ch = inner[i];
    if (quote != null) {
      if (ch == '\\' && i + 1 < inner.length) {
        current
          ..write(ch)
          ..write(inner[i + 1]);
        i++;
        continue;
      }
      current.write(ch);
      if (ch == quote) {
        quote = null;
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
      current.write(ch);
    } else if (ch == ',') {
      final String token = current.toString().trim();
      if (token.isNotEmpty) {
        items.add(_parseTomlScalar(token));
      }
      current.clear();
    } else {
      current.write(ch);
    }
  }
  final String tail = current.toString().trim();
  if (tail.isNotEmpty) {
    items.add(_parseTomlScalar(tail));
  }
  return items;
}

Object? _parseTomlScalar(String value) {
  if ((value.startsWith('"') && value.endsWith('"') && value.length >= 2) ||
      (value.startsWith("'") && value.endsWith("'") && value.length >= 2)) {
    return _unquoteToml(value);
  }
  return _resolveYamlScalar(value);
}

String _unquoteToml(String raw) {
  if (raw.length >= 2 &&
      ((raw.startsWith('"') && raw.endsWith('"')) ||
          (raw.startsWith("'") && raw.endsWith("'")))) {
    return raw.substring(1, raw.length - 1);
  }
  return raw;
}
