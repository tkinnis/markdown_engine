import 'emoji_gemoji.dart';
import 'options.dart' show MarkdownEmojiRule, MarkdownEmojiSet;
import 'unicode.dart' show isHtmlAsciiWhitespace;

/// Common emoji shortcode replacements for extended Markdown formatting.
const Map<String, String> emojiShortcodes = <String, String>{
  'rocket': '\u{1F680}',
  'check_mark': '\u2714\uFE0F',
  'white_check_mark': '\u2705',
  'heavy_check_mark': '\u2714\uFE0F',
  'x': '\u274C',
  'warning': '\u26A0\uFE0F',
  'bulb': '\u{1F4A1}',
  'sparkles': '\u2728',
  'fire': '\u{1F525}',
  'star': '\u2B50',
  'heart': '\u2764\uFE0F',
  'thumbsup': '\u{1F44D}',
  '+1': '\u{1F44D}',
  'thumbsdown': '\u{1F44E}',
  '-1': '\u{1F44E}',
  'tada': '\u{1F389}',
  'memo': '\u{1F4DD}',
  'book': '\u{1F4D6}',
  'bug': '\u{1F41B}',
  'wrench': '\u{1F527}',
  'lock': '\u{1F512}',
  'key': '\u{1F511}',
  'zap': '\u26A1',
  'gear': '\u2699\uFE0F',
  'mag': '\u{1F50D}',
  'link': '\u{1F517}',
  'pin': '\u{1F4CC}',
  'bell': '\u{1F514}',
  'clock': '\u{1F550}',
  'package': '\u{1F4E6}',
  'smile': '\u{1F604}',
  'grinning': '\u{1F600}',
  'thinking': '\u{1F914}',
  'eyes': '\u{1F440}',
  'wave': '\u{1F44B}',
  'clap': '\u{1F44F}',
  '100': '\u{1F4AF}',
  'info': '\u2139\uFE0F',
  'information_source': '\u2139\uFE0F',
  'stop_sign': '\u{1F6D1}',
};

/// Verdict of [evalEmojiGatePiece] when the leftmost shortcode-shaped token
/// closes GitHub's shortcode gate for its DOM text.
const int emojiGateClosed = -1;

/// Verdict of [evalEmojiGatePiece] when the text holds no shortcode-shaped
/// token.
const int emojiGateUndecided = 0;

/// Verdict of [evalEmojiGatePiece] when the leftmost shortcode-shaped token
/// opens GitHub's shortcode gate for its DOM text.
const int emojiGateOpen = 1;

final RegExp _emojiShortcodePattern = RegExp(r':([a-z0-9_+-]+):');

/// Whether raw HTML element [lowerTag] keeps emoji shortcodes as typed.
@pragma('vm:prefer-inline')
bool isEmojiSkipHtmlTag(String lowerTag) =>
    lowerTag == 'code' || lowerTag == 'tt' || lowerTag == 'pre';

@pragma('vm:prefer-inline')
bool _isEmojiGateChar(int cu) =>
    (cu >= 0x61 && cu <= 0x7A) ||
    (cu >= 0x41 && cu <= 0x5A) ||
    (cu >= 0x30 && cu <= 0x39) ||
    cu == 0x5F ||
    cu == 0x2B ||
    cu == 0x2D;

bool _isAllHtmlAsciiWsRange(String text, int end) {
  for (int k = 0; k < end; k++) {
    if (!isHtmlAsciiWhitespace(text.codeUnitAt(k))) {
      return false;
    }
  }
  return true;
}

/// Evaluates GitHub's first-shortcode rule on [piece], one slice of a DOM text.
///
/// [prevCodeUnit] is `-1` when nothing other than HTML ASCII white space has
/// appeared earlier in the same DOM text, or the immediately preceding UTF-16
/// code unit otherwise. Performs no table lookup and allocates nothing.
int evalEmojiGatePiece(String piece, {int prevCodeUnit = -1}) {
  int i = piece.indexOf(':');
  if (i < 0) {
    return emojiGateUndecided;
  }
  final int len = piece.length;
  while (i >= 0 && i + 2 < len) {
    int j = i + 1;
    while (j < len && _isEmojiGateChar(piece.codeUnitAt(j))) {
      j++;
    }
    if (j > i + 1 && j < len && piece.codeUnitAt(j) == 0x3A) {
      if (i == 0) {
        return (prevCodeUnit == -1 || prevCodeUnit == 0x20)
            ? emojiGateOpen
            : emojiGateClosed;
      }
      if (piece.codeUnitAt(i - 1) == 0x20) {
        return emojiGateOpen;
      }
      if (prevCodeUnit == -1 && _isAllHtmlAsciiWsRange(piece, i)) {
        return emojiGateOpen;
      }
      return emojiGateClosed;
    }
    if (j < len && piece.codeUnitAt(j) == 0x3A) {
      i = j;
    } else {
      i = piece.indexOf(':', j);
    }
  }
  return emojiGateUndecided;
}

/// Returns the updated `prevCodeUnit` state after [piece] when
/// [evalEmojiGatePiece] returned [emojiGateUndecided].
int nextEmojiGatePrevCodeUnit(String piece, int prevCodeUnit) {
  if (piece.isEmpty) {
    return prevCodeUnit;
  }
  if (prevCodeUnit == -1 && _isAllHtmlAsciiWsRange(piece, piece.length)) {
    return -1;
  }
  return piece.codeUnitAt(piece.length - 1);
}

/// Expands known lowercase `:shortcode:` tokens in [text] under [set] and
/// [rule], returning `null` when nothing converts.
///
/// Under [MarkdownEmojiRule.github], evaluates [evalEmojiGatePiece] first
/// unless [gateAlreadyOpen] is `true`, reading no shortcode table and
/// allocating nothing when the gate stays closed or undecided. When
/// [recordEdits] is `true`, records `(start, end, length)` triples for
/// `_DecodedRuns.rewrite`.
({String text, List<int>? edits})? expandEmojiShortcodes(
  String text,
  MarkdownEmojiSet set, {
  MarkdownEmojiRule rule = MarkdownEmojiRule.any,
  bool gateAlreadyOpen = false,
  int prevCodeUnit = -1,
  bool recordEdits = false,
}) {
  if (!text.contains(':')) {
    return null;
  }
  if (rule == MarkdownEmojiRule.github &&
      !gateAlreadyOpen &&
      evalEmojiGatePiece(text, prevCodeUnit: prevCodeUnit) != emojiGateOpen) {
    return null;
  }
  final String Function(Match) replace = emojiReplacement(set);
  StringBuffer? out;
  List<int>? edits;
  int last = 0;
  for (final Match m in _emojiShortcodePattern.allMatches(text)) {
    final String emoji = replace(m);
    if (emoji == m[0]) {
      continue;
    }
    (out ??= StringBuffer())
      ..write(text.substring(last, m.start))
      ..write(emoji);
    if (recordEdits) {
      (edits ??= <int>[])
        ..add(m.start)
        ..add(m.end)
        ..add(emoji.length);
    }
    last = m.end;
  }
  if (out == null) {
    return null;
  }
  out.write(text.substring(last));
  return (text: out.toString(), edits: edits);
}

/// The `replaceAllMapped` callback that expands one `:code:` match under
/// [set], leaving the match as typed when the set does not define the code.
///
/// This is the one place that decides which table a set reads and in which
/// order. It returns a top-level function, so selecting a set reads no table
/// and allocates nothing; the gemoji table is built only when a gemoji-backed
/// callback first runs, which is on its first shortcode match.
String Function(Match) emojiReplacement(MarkdownEmojiSet set) => switch (set) {
  MarkdownEmojiSet.compact => _compactReplacement,
  MarkdownEmojiSet.gemoji => _gemojiReplacement,
  MarkdownEmojiSet.gemojiPlusCompact => _gemojiPlusCompactReplacement,
};

String _compactReplacement(Match m) =>
    emojiShortcodes[m.group(1)!] ?? m.group(0)!;

String _gemojiReplacement(Match m) =>
    gemojiShortcodes[m.group(1)!] ?? m.group(0)!;

/// Gemoji first, so every code gemoji defines renders as under
/// [MarkdownEmojiSet.gemoji]; the compact table answers only for codes
/// gemoji lacks.
String _gemojiPlusCompactReplacement(Match m) {
  final String code = m.group(1)!;
  return gemojiShortcodes[code] ?? emojiShortcodes[code] ?? m.group(0)!;
}
