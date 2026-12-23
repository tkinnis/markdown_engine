import 'unicode.dart';

/// Anchor slug normalization rule applied to Markdown headings.
enum MarkdownSlugStyle {
  /// Default `markdown_engine` slug normalization: trims whitespace,
  /// case-folds Unicode text, converts spaces and tabs to `-`, preserves
  /// ASCII alphanumerics, `-`, `_`, and non-ASCII letters and digits, and
  /// returns `'section'` when empty.
  ///
  /// Under `MarkdownOptions.resolveHtml`, a heading written as a raw HTML
  /// element slugs the drawn text of every block the element holds, and a
  /// heading inside another heading takes no generated slug.
  engine,

  /// GitHub (`html-pipeline` `TableOfContentsFilter`) slug normalization:
  /// lowercases without full Unicode case folding (`Straße` -> `'straße'`),
  /// removes tabs, newlines, and any character outside Unicode word
  /// characters (`\p{Word}`), `-`, and ASCII space (`' '`), converts each
  /// ASCII space to `-`, and returns `''` (no anchor) when empty.
  ///
  /// A heading's slug reads the text GitHub reads: an image contributes no
  /// alt text, and an emoji written as a shortcode contributes the shortcode
  /// (`:rocket:` slugs as `rocket`), while an emoji written as the character
  /// is removed with the other non-word characters. Text that
  /// `MarkdownOptions.smartPunctuation` rewrites is read as written
  /// (`a -- b` slugs as `a----b`), as GitHub has no smart punctuation.
  ///
  /// Under `MarkdownOptions.resolveHtml`, a heading written as a raw HTML
  /// element reads the text of every block the element holds, untrimmed and
  /// with nothing between two blocks: a task item reads its `[x]` or `[ ]`
  /// marker, an alert its title and then its body, a footnote reference its
  /// number, and code and math their source. A heading inside another
  /// heading takes no generated slug and uses no duplicate number.
  ///
  /// Under `MarkdownOptions.resolveHtml`, author `id` and `name` values
  /// follow this style too and are lowercased, as GitHub writes them.
  github,
}

/// Generates deterministic heading anchor slugs with collision deduplication
/// (`overview`, `overview-1`, `overview-2`, ...).
final class HeadingSlugGenerator {
  /// Creates a fresh [HeadingSlugGenerator] configured with [style].
  HeadingSlugGenerator({this.style = MarkdownSlugStyle.engine});

  HeadingSlugGenerator._clone(Map<String, int> counts, this.style) {
    _counts.addAll(counts);
  }

  /// Active heading slug normalization style.
  final MarkdownSlugStyle style;

  final Map<String, int> _counts = <String, int>{};

  /// Returns an independent copy of this generator preserving recorded slug
  /// counts and [style] so incremental or streaming slices continue
  /// deduplication cleanly.
  HeadingSlugGenerator clone() => HeadingSlugGenerator._clone(_counts, style);

  /// Clears all recorded heading slug counts.
  void reset() => _counts.clear();

  /// Whether any heading slugs have been recorded.
  bool get isNotEmpty => _counts.isNotEmpty;

  /// Computes a unique slug for heading [text] using [style].
  String generate(String text) =>
      _generateFromBase(slugifyHeadingText(text, style: style));

  String _generateFromBase(String base) {
    final int? seen = _counts[base];
    if (seen == null) {
      _counts[base] = 1;
      return base;
    }
    _counts[base] = seen + 1;
    String candidate = '$base-$seen';
    while (_counts.containsKey(candidate)) {
      final int next = _counts[base]!;
      _counts[base] = next + 1;
      candidate = '$base-$next';
    }
    _counts[candidate] = 1;
    return candidate;
  }
}

final RegExp _githubNonWordSlugPattern = RegExp(
  r'[^\p{Alphabetic}\p{Mark}\p{Decimal_Number}\p{Connector_Punctuation}\u200c\u200d\- ]',
  unicode: true,
);

@pragma('vm:never-inline')
String _slugifyGithubHeadingText(String text) {
  final int len = text.length;
  if (len == 0) {
    return '';
  }
  bool isAscii = true;
  for (int i = 0; i < len; i++) {
    if (text.codeUnitAt(i) >= 0x80) {
      isAscii = false;
      break;
    }
  }
  if (isAscii) {
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < len; i++) {
      final int cu = text.codeUnitAt(i);
      if (cu == 0x20) {
        out.writeCharCode(0x2D);
      } else if (cu == 0x2D ||
          cu == 0x5F ||
          (cu >= 0x30 && cu <= 0x39) ||
          (cu >= 0x61 && cu <= 0x7A)) {
        out.writeCharCode(cu);
      } else if (cu >= 0x41 && cu <= 0x5A) {
        out.writeCharCode(cu + 0x20);
      }
    }
    return out.toString();
  }
  final String lowered = text.toLowerCase();
  final String stripped = lowered.replaceAll(_githubNonWordSlugPattern, '');
  return stripped.contains(' ') ? stripped.replaceAll(' ', '-') : stripped;
}

/// Converts raw heading [text] to a normalized anchor slug using [style].
///
/// With [MarkdownSlugStyle.engine] (the default), spaces and tabs become
/// hyphens (`-`), ASCII letters are lowercased, punctuation and symbols other
/// than `-` and `_` are stripped, non-ASCII letters and digits are case-folded
/// and preserved, and empty output falls back to `'section'`. With
/// [MarkdownSlugStyle.github], text is lowercased without full case folding,
/// characters outside Unicode word characters (`\p{Word}`), `-`, and ASCII
/// space are removed, each ASCII space becomes `-`, and empty output returns
/// `''`.
String slugifyHeadingText(
  String text, {
  MarkdownSlugStyle style = MarkdownSlugStyle.engine,
}) {
  if (style == MarkdownSlugStyle.github) {
    return _slugifyGithubHeadingText(text);
  }
  final String trimmed = text.trim();
  if (trimmed.isEmpty) {
    return 'section';
  }
  bool isAscii = true;
  final int len = trimmed.length;
  for (int i = 0; i < len; i++) {
    if (trimmed.codeUnitAt(i) >= 0x80) {
      isAscii = false;
      break;
    }
  }
  if (isAscii) {
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < len; i++) {
      final int cu = trimmed.codeUnitAt(i);
      if (cu == 0x20 || cu == 0x09) {
        out.writeCharCode(0x2D);
      } else if (cu == 0x2D || cu == 0x5F) {
        out.writeCharCode(cu);
      } else if ((cu >= 0x30 && cu <= 0x39) || (cu >= 0x61 && cu <= 0x7A)) {
        out.writeCharCode(cu);
      } else if (cu >= 0x41 && cu <= 0x5A) {
        out.writeCharCode(cu + 0x20);
      }
    }
    final String result = out.toString();
    return result.isEmpty ? 'section' : result;
  }

  final String folded = caseFold(trimmed);
  final StringBuffer out = StringBuffer();
  for (final int cp in folded.runes) {
    if (cp == 0x20 || cp == 0x09) {
      out.writeCharCode(0x2D);
    } else if (cp == 0x2D || cp == 0x5F) {
      out.writeCharCode(cp);
    } else if ((cp >= 0x30 && cp <= 0x39) || (cp >= 0x61 && cp <= 0x7A)) {
      out.writeCharCode(cp);
    } else if (cp >= 0x80 &&
        !isUnicodeWhitespace(cp) &&
        !isUnicodePunctuation(cp)) {
      out.writeCharCode(cp);
    }
  }
  final String result = out.toString();
  return result.isEmpty ? 'section' : result;
}

/// Package-internal: [HeadingSlugGenerator.generate] for a heading whose
/// slug base `slugifyHeadingText(text)` is already known.
String generateSlugFromBase(HeadingSlugGenerator g, String base) =>
    g._generateFromBase(base);
