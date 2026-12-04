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

/// Maximum number of top-level frontmatter entries parsed per document.
const int maxFrontmatterEntries = 1024;

Map<String, Object?> _parseYamlEntries(String raw) {
  final Map<String, Object?> entries = <String, Object?>{};
  final List<String> lines = raw.split('\n');
  String? currentListKey;

  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    final String trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      continue;
    }

    // YAML list item under the preceding key.
    if (currentListKey != null &&
        (line.startsWith(' ') ||
            line.startsWith('\t') ||
            line.startsWith('-')) &&
        trimmed.startsWith('-')) {
      final String itemRaw = trimmed.length > 1
          ? trimmed.substring(1).trim()
          : '';
      final Object? existing = entries[currentListKey];
      if (existing is List<Object?>) {
        existing.add(_parseYamlScalar(itemRaw));
      }
      continue;
    }

    final int colon = line.indexOf(':');
    if (colon <= 0) {
      currentListKey = null;
      continue;
    }

    final String key = line.substring(0, colon).trim();
    if (key.isEmpty) {
      currentListKey = null;
      continue;
    }
    if (!entries.containsKey(key) && entries.length >= maxFrontmatterEntries) {
      currentListKey = null;
      continue;
    }
    final String rest = line.substring(colon + 1).trim();
    if (rest.isEmpty) {
      entries[key] = <Object?>[];
      currentListKey = key;
    } else if (rest.startsWith('[') && rest.endsWith(']')) {
      entries[key] = List<Object?>.unmodifiable(
        _parseInlineArray(rest.substring(1, rest.length - 1)),
      );
      currentListKey = null;
    } else {
      entries[key] = _parseYamlScalar(rest);
      currentListKey = null;
    }
  }
  for (final String key in entries.keys.toList(growable: false)) {
    final Object? value = entries[key];
    if (value is List<Object?>) {
      entries[key] = List<Object?>.unmodifiable(value);
    }
  }
  return Map<String, Object?>.unmodifiable(entries);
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
    final String key = _unquote(trimmed.substring(0, eq).trim());
    if (key.isEmpty) {
      continue;
    }
    if (!entries.containsKey(key) && entries.length >= maxFrontmatterEntries) {
      continue;
    }
    final String val = trimmed.substring(eq + 1).trim();
    if (val.startsWith('[') && val.endsWith(']')) {
      entries[key] = List<Object?>.unmodifiable(
        _parseInlineArray(val.substring(1, val.length - 1)),
      );
    } else {
      entries[key] = _parseYamlScalar(val);
    }
  }
  return Map<String, Object?>.unmodifiable(entries);
}

List<Object?> _parseInlineArray(String inner) {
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
        items.add(_parseYamlScalar(token));
      }
      current.clear();
    } else {
      current.write(ch);
    }
  }
  final String tail = current.toString().trim();
  if (tail.isNotEmpty) {
    items.add(_parseYamlScalar(tail));
  }
  return items;
}

Object? _parseYamlScalar(String value) {
  if (value.isEmpty || value == 'null' || value == '~') {
    return null;
  }
  if ((value.startsWith('"') && value.endsWith('"') && value.length >= 2) ||
      (value.startsWith("'") && value.endsWith("'") && value.length >= 2)) {
    return _unquote(value);
  }
  if (value == 'true') {
    return true;
  }
  if (value == 'false') {
    return false;
  }
  final int? asInt = int.tryParse(value);
  if (asInt != null) {
    return asInt;
  }
  final double? asDouble = double.tryParse(value);
  if (asDouble != null && !value.contains(' ')) {
    return asDouble;
  }
  return value;
}

String _unquote(String raw) {
  if (raw.length >= 2 &&
      ((raw.startsWith('"') && raw.endsWith('"')) ||
          (raw.startsWith("'") && raw.endsWith("'")))) {
    return raw.substring(1, raw.length - 1);
  }
  return raw;
}
