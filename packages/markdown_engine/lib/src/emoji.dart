import 'emoji_gemoji.dart';
import 'options.dart' show MarkdownEmojiSet;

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
