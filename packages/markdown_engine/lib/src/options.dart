import 'package:meta/meta.dart';

import 'budgets.dart';
import 'security.dart';
import 'slugs.dart' show MarkdownSlugStyle;

/// Label comparison rule applied when matching `[^label]` footnote citations
/// against `[^label]:` footnote definitions.
enum MarkdownFootnoteLabelMatching {
  /// Exact case-sensitive code-unit matching (`[^Note]` does not match
  /// `[^note]:`).
  exact,

  /// CommonMark link-label normalization (`normalizeLinkLabel`: ASCII
  /// whitespace trim/collapse plus full Unicode case folding, matching
  /// `[^Note]` and `[^NOTE]` against `[^note]:`).
  normalized,
}

/// Delimiter and block syntax rule applied when [MarkdownOptions.math] is
/// `true`.
enum MarkdownMathSyntax {
  /// Default `markdown_engine` LaTeX math syntax: inline `$...$` (tight on
  /// both sides, non-digit after closing `$`, no `$$`) and `\(...\)`, plus
  /// display `$$...$$` and `\[...\]`.
  engine,

  /// GitHub math syntax: inline `$...$`, inline `$$...$$` and backtick
  /// `` $`...`$ `` (with math suppressed inside links, images and HTML `<a>`
  /// elements), plus display `$$...$$` and fenced ```` ```math ```` blocks;
  /// `\(...\)` and `\[...\]` stay literal backslash escapes.
  github,

  /// Both syntaxes: every [github] form, read exactly as [github] reads it,
  /// plus the [engine] backslash forms on the text that leaves: inline
  /// `\(...\)` and display `\[...\]`.
  ///
  /// Dollar and backtick spans and fenced ```` ```math ```` blocks are read
  /// first, so every formula [github] reads is read the same way. A `\(`
  /// then pairs with the `\)` that [engine] closes it at (the first
  /// unescaped `\)` with no unescaped `\(` before it, around LaTeX that is
  /// not blank), unless a dollar or backtick math span, link, image, code
  /// span, raw HTML tag, `<kbd>`, `<picture>`, footnote reference or open
  /// HTML `<a>` element lies between them or around them; then both stay
  /// literal parentheses. Line breaks may fall inside the pair. A `\[` line
  /// opens display math as under [engine].
  both,
}

/// Which delimiter families a [MarkdownMathSyntax] reads. Read by the block
/// and inline parsers; not exported.
extension MarkdownMathSyntaxForms on MarkdownMathSyntax {
  /// Whether inline `\(...\)` and display `\[...\]` are math.
  @pragma('vm:prefer-inline')
  bool get readsBackslashForms => this != MarkdownMathSyntax.github;

  /// Whether `$` runs follow GitHub's rule (read by the walk after the scan)
  /// and a fenced `math` code block is display math.
  @pragma('vm:prefer-inline')
  bool get readsGithubForms => this != MarkdownMathSyntax.engine;
}

/// Container nesting rule applied when [MarkdownOptions.alerts] is `true`.
enum MarkdownAlertPlacement {
  /// Default `markdown_engine` rule: extracts `[!NOTE]`, `[!TIP]`,
  /// `[!IMPORTANT]`, `[!WARNING]` and `[!CAUTION]` callouts from blockquotes
  /// at any container depth.
  anyDepth,

  /// GitHub rule: extracts alerts only from top-level document blockquotes,
  /// keeping blockquotes nested inside lists, outer blockquotes, footnotes
  /// or definition lists as `BlockQuoteNode`s. With
  /// [MarkdownOptions.resolveHtml] off, a blockquote inside a `<details>`,
  /// `<figure>` or `<div align>` container the block parser folds stays a
  /// `BlockQuoteNode` too. With it on, a top-level blockquote stays an
  /// alert only where the raw HTML around it leaves it at the top level, as
  /// GitHub draws it: between `<details>` or `<div>` tags it is a
  /// `BlockQuoteNode` whose first paragraph starts with the marker line as
  /// written, and between `<figure>` tags the tag set removes it stays an
  /// alert.
  topLevel,
}

/// Whitespace rule for single-tilde `~...~` subscript spans, read when
/// [MarkdownOptions.subscript] is `true`, and caret `^...^` superscript spans,
/// read when [MarkdownOptions.superscript] is `true`.
enum MarkdownScriptRule {
  /// Every matched single-tilde `~...~` span resolves to `SubscriptNode` and
  /// every matched caret `^...^` span to `SuperscriptNode`.
  any,

  /// A matched single-tilde `~...~` or caret `^...^` span whose decoded inline
  /// content holds whitespace or a line break is not a script. Such a tilde
  /// span resolves to `StrikethroughNode` when
  /// [MarkdownOptions.gfmStrikethrough] is `true` and stays literal text when
  /// it is `false`; such a caret span stays literal text.
  tight,
}

/// Shortcode table used when [MarkdownOptions.emoji] is `true`.
enum MarkdownEmojiSet {
  /// The 40-entry table.
  compact,

  /// GitHub's gemoji Unicode aliases (gemoji v4.1.0, 1,913 aliases).
  /// Image-only codes such as `:octocat:` and aliases gemoji does not define
  /// stay typed text.
  gemoji,

  /// GitHub's gemoji Unicode aliases plus the codes only the [compact] table
  /// defines (`:check_mark:`, `:clock:`, `:info:`, `:pin:`).
  ///
  /// A code gemoji defines always expands to gemoji's glyph, so this set
  /// renders every code [gemoji] expands exactly as [gemoji] does. Image-only
  /// codes such as `:octocat:` stay typed text, as under [gemoji]. No preset
  /// selects this set; GitHub leaves the four compact-only codes typed.
  gemojiPlusCompact,
}

/// Shortcode text rule used when [MarkdownOptions.emoji] is `true`.
enum MarkdownEmojiRule {
  /// Expands every known `:shortcode:` in text regardless of what stands
  /// before it.
  any,

  /// GitHub's first-shortcode rule on each DOM text.
  ///
  /// In one DOM text, the leftmost `:[A-Za-z0-9_+-]+:` token (either case,
  /// known or unknown) decides for the whole text: it must follow `U+0020`, or
  /// have nothing other than HTML ASCII white space before it in that text.
  /// When it does, every known lowercase shortcode in that text converts; when
  /// it does not, none does.
  github,
}

/// Which raw HTML tags [MarkdownOptions.resolveHtml] keeps when it re-emits
/// a tag in a paragraph, heading or table cell, and when it exports an HTML
/// block. Ignored when `resolveHtml` is `false`.
enum MarkdownHtmlTagSet {
  /// GitHub's tag allowlist: the `html-pipeline` tags and `<mark>`, which
  /// GitHub's file view and comments keep. In paragraphs, headings, table
  /// cells and the HTML export, a tag outside it is dropped and its content
  /// kept. When an HTML block is resolved into blocks, `<abbr>` keeps its
  /// text without its title, `<cite>`, `<dfn>` and `<u>` keep their text
  /// unstyled, `<center>` does not centre, and a table's `<caption>` text
  /// becomes a paragraph before the table; `<small>` there resolves as it
  /// does with `resolveHtml` off. `<figure>` and
  /// `<figcaption>` are dropped with their content kept, and an `<img>` left
  /// at the fragment root is its own paragraph.
  github,

  /// [github]'s allowlist plus the phrasing tags `<abbr>`, `<bdi>`, `<bdo>`,
  /// `<cite>`, `<dfn>`, `<small>` and `<u>`, a table's `<caption>`,
  /// `<center>`, `<figure>` and `<figcaption>`. In paragraphs, headings and
  /// table cells the phrasing tags stay tag pairs, as with `resolveHtml` off.
  /// When an HTML block is resolved into blocks, each of them resolves as it
  /// does with `resolveHtml` off, and a table's first `<caption>` becomes a
  /// centred paragraph directly before the table. Attribute, URL and
  /// dangerous-element rules are those of [github]. An `id` on a kept phrasing
  /// tag is an anchor target, under both sets; in a paragraph, heading or
  /// table cell the HTML export writes it on a tag [github] keeps, as GitHub
  /// does, and for a tag only this set adds as an empty `<a id>` before the
  /// tag, or as an empty `<span id>` inside a link, where an `<a>` cannot
  /// nest. An `id` on a `<caption>` is not written.
  engine,
}

/// How lists nested inside lists are drawn.
enum MarkdownListNesting {
  /// Every list nests where it is written.
  asWritten,

  /// Lists nest as GitHub draws them: a bullet list inside ten bullet lists,
  /// or an ordered list inside ten ordered lists, does not nest any deeper.
  /// When its parent is a list item, its items join the list that holds that
  /// item, right after it, taking that list's kind and numbering, and the
  /// item's later blocks join the last of them; elsewhere it stays in place
  /// and holds the items of the lists below it. Bullet and ordered lists are
  /// counted separately; block quotes, alerts and disclosures do not reset
  /// the count, and a footnote definition counts as one ordered list. The
  /// limit is ten lists of one kind.
  github,
}

/// Which GitHub rendering surface [MarkdownOptions.resolveHtml] follows where
/// GitHub's repository file view and its comments render raw HTML differently.
///
/// Ignored when [MarkdownOptions.resolveHtml] is `false`.
enum MarkdownGithubSurface {
  /// GitHub's repository file view: links GFM extended autolinks in the text
  /// of raw HTML when [MarkdownOptions.gfmAutolinks] is `true`, matched in its
  /// escaped form; feeds the final newline of the rendered Markdown to the
  /// HTML stage; and removes `<video>` with its content.
  fileView,

  /// GitHub's comment pipeline: leaves the text of raw HTML unlinked, does not
  /// feed the final newline of the rendered Markdown to the HTML stage, and
  /// keeps `<video>` (with its fallback content drawn in the view).
  comment,
}

/// Configuration options controlling Markdown parsing, extension support,
/// sanitization, and complexity budgets.
@immutable
final class MarkdownOptions {
  /// Creates Markdown parsing and rendering options.
  const MarkdownOptions({
    this.gfmTables = true,
    this.gfmStrikethrough = true,
    this.gfmTaskLists = true,
    this.gfmAutolinks = true,
    this.gfmTagFilter = true,
    this.footnotes = true,
    this.alerts = true,
    this.frontmatter = true,
    this.definitionLists = true,
    this.math = true,
    this.headingSlugs = true,
    this.highlight = true,
    this.subscript = true,
    this.superscript = true,
    this.emoji = true,
    this.smartPunctuation = true,
    this.explicitHeadingIds = true,
    this.detailsBlocks = true,
    this.figureBlocks = true,
    this.alignedBlocks = true,
    this.kbd = true,
    this.abbreviations = true,
    this.inlineBreaks = true,
    this.resolveHtml = false,
    this.htmlTagSet = MarkdownHtmlTagSet.github,
    this.githubSurface = MarkdownGithubSurface.fileView,
    this.listNesting = MarkdownListNesting.asWritten,
    this.sanitizeHtml = false,
    this.sanitizeUrls = true,
    this.collapseNestedStrong = false,
    int? maxInputLength,
    int? maxNestingDepth,
    this.budgets = const MarkdownBudgets(),
    this.urlPolicy = const MarkdownUrlPolicy.strict(),
    this.imageUrlPolicy,
    this.headingSlugStyle = MarkdownSlugStyle.engine,
    this.footnoteLabelMatching = MarkdownFootnoteLabelMatching.exact,
    this.mathSyntax = MarkdownMathSyntax.engine,
    this.alertPlacement = MarkdownAlertPlacement.anyDepth,
    this.scriptRule = MarkdownScriptRule.tight,
    this.emojiSet = MarkdownEmojiSet.compact,
    this.emojiRule = MarkdownEmojiRule.any,
    this.softBreakAsHardBreak = false,
  }) : _maxInputLength = maxInputLength,
       _maxNestingDepth = maxNestingDepth,
       assert(
         maxInputLength == null || maxInputLength >= 0,
         'maxInputLength must be non-negative',
       ),
       assert(
         maxNestingDepth == null || maxNestingDepth >= 0,
         'maxNestingDepth must be non-negative',
       );

  /// Strict CommonMark `0.31.2` configuration with extensions disabled.
  const MarkdownOptions.commonMark({
    this.resolveHtml = false,
    this.htmlTagSet = MarkdownHtmlTagSet.github,
    this.githubSurface = MarkdownGithubSurface.fileView,
    this.listNesting = MarkdownListNesting.asWritten,
    this.sanitizeHtml = false,
    this.sanitizeUrls = true,
    this.collapseNestedStrong = false,
    int? maxInputLength,
    int? maxNestingDepth,
    this.budgets = const MarkdownBudgets(),
    this.urlPolicy = const MarkdownUrlPolicy(),
    this.imageUrlPolicy,
    this.softBreakAsHardBreak = false,
  }) : gfmTables = false,
       gfmStrikethrough = false,
       gfmTaskLists = false,
       gfmAutolinks = false,
       gfmTagFilter = false,
       footnotes = false,
       alerts = false,
       frontmatter = false,
       definitionLists = false,
       math = false,
       headingSlugs = false,
       highlight = false,
       subscript = false,
       superscript = false,
       emoji = false,
       smartPunctuation = false,
       explicitHeadingIds = false,
       detailsBlocks = false,
       figureBlocks = false,
       alignedBlocks = false,
       kbd = false,
       abbreviations = false,
       inlineBreaks = false,
       headingSlugStyle = MarkdownSlugStyle.engine,
       footnoteLabelMatching = MarkdownFootnoteLabelMatching.exact,
       mathSyntax = MarkdownMathSyntax.engine,
       alertPlacement = MarkdownAlertPlacement.anyDepth,
       scriptRule = MarkdownScriptRule.tight,
       emojiSet = MarkdownEmojiSet.compact,
       emojiRule = MarkdownEmojiRule.any,
       _maxInputLength = maxInputLength,
       _maxNestingDepth = maxNestingDepth,
       assert(
         maxInputLength == null || maxInputLength >= 0,
         'maxInputLength must be non-negative',
       ),
       assert(
         maxNestingDepth == null || maxNestingDepth >= 0,
         'maxNestingDepth must be non-negative',
       );

  /// Standard GitHub Flavored Markdown (`0.29.0.gfm.13`) configuration.
  const MarkdownOptions.gfm({
    this.footnotes = true,
    this.alerts = false,
    this.frontmatter = false,
    this.definitionLists = false,
    this.math = false,
    this.headingSlugs = true,
    this.highlight = false,
    this.subscript = false,
    this.superscript = false,
    this.emoji = false,
    this.smartPunctuation = false,
    this.explicitHeadingIds = false,
    this.detailsBlocks = false,
    this.figureBlocks = false,
    this.alignedBlocks = false,
    this.kbd = false,
    this.abbreviations = false,
    this.inlineBreaks = false,
    this.resolveHtml = false,
    this.htmlTagSet = MarkdownHtmlTagSet.github,
    this.githubSurface = MarkdownGithubSurface.fileView,
    this.listNesting = MarkdownListNesting.asWritten,
    this.sanitizeHtml = false,
    this.sanitizeUrls = true,
    this.collapseNestedStrong = false,
    int? maxInputLength,
    int? maxNestingDepth,
    this.budgets = const MarkdownBudgets(),
    this.urlPolicy = const MarkdownUrlPolicy(),
    this.imageUrlPolicy,
    this.headingSlugStyle = MarkdownSlugStyle.engine,
    this.footnoteLabelMatching = MarkdownFootnoteLabelMatching.exact,
    this.mathSyntax = MarkdownMathSyntax.engine,
    this.alertPlacement = MarkdownAlertPlacement.anyDepth,
    this.scriptRule = MarkdownScriptRule.tight,
    this.emojiSet = MarkdownEmojiSet.compact,
    this.emojiRule = MarkdownEmojiRule.any,
    this.softBreakAsHardBreak = false,
  }) : gfmTables = true,
       gfmStrikethrough = true,
       gfmTaskLists = true,
       gfmAutolinks = true,
       gfmTagFilter = true,
       _maxInputLength = maxInputLength,
       _maxNestingDepth = maxNestingDepth,
       assert(
         maxInputLength == null || maxInputLength >= 0,
         'maxInputLength must be non-negative',
       ),
       assert(
         maxNestingDepth == null || maxNestingDepth >= 0,
         'maxNestingDepth must be non-negative',
       );

  /// Extended Markdown preset enabling GFM and all optional extensions.
  const MarkdownOptions.extended({
    this.resolveHtml = false,
    this.htmlTagSet = MarkdownHtmlTagSet.github,
    this.githubSurface = MarkdownGithubSurface.fileView,
    this.listNesting = MarkdownListNesting.asWritten,
    this.sanitizeHtml = false,
    this.sanitizeUrls = true,
    this.collapseNestedStrong = false,
    int? maxInputLength,
    int? maxNestingDepth,
    this.budgets = const MarkdownBudgets(),
    this.urlPolicy = const MarkdownUrlPolicy.strict(),
    this.imageUrlPolicy,
    this.headingSlugStyle = MarkdownSlugStyle.engine,
    this.footnoteLabelMatching = MarkdownFootnoteLabelMatching.exact,
    this.mathSyntax = MarkdownMathSyntax.engine,
    this.alertPlacement = MarkdownAlertPlacement.anyDepth,
    this.scriptRule = MarkdownScriptRule.tight,
    this.emojiSet = MarkdownEmojiSet.compact,
    this.emojiRule = MarkdownEmojiRule.any,
    this.softBreakAsHardBreak = false,
  }) : gfmTables = true,
       gfmStrikethrough = true,
       gfmTaskLists = true,
       gfmAutolinks = true,
       gfmTagFilter = true,
       footnotes = true,
       alerts = true,
       frontmatter = true,
       definitionLists = true,
       math = true,
       headingSlugs = true,
       highlight = true,
       subscript = true,
       superscript = true,
       emoji = true,
       smartPunctuation = true,
       explicitHeadingIds = true,
       detailsBlocks = true,
       figureBlocks = true,
       alignedBlocks = true,
       kbd = true,
       abbreviations = true,
       inlineBreaks = true,
       _maxInputLength = maxInputLength,
       _maxNestingDepth = maxNestingDepth,
       assert(
         maxInputLength == null || maxInputLength >= 0,
         'maxInputLength must be non-negative',
       ),
       assert(
         maxNestingDepth == null || maxNestingDepth >= 0,
         'maxNestingDepth must be non-negative',
       );

  /// GitHub file rendering.
  ///
  /// Enables GFM, footnotes, alerts, frontmatter, math, heading slugs, gemoji
  /// shortcodes, `<details>`, aligned blocks, `<kbd>` and resolved raw HTML,
  /// with GitHub's slug, footnote-label, math and alert rules and the strict
  /// URL policy. Highlight, definition lists, superscript, subscript, smart
  /// punctuation, explicit heading ids and abbreviations stay literal text.
  /// Raw HTML keeps GitHub's tag set ([htmlTagSet] is fixed to
  /// [MarkdownHtmlTagSet.github]) and [sanitizeHtml] is `true`, so the HTML
  /// export sanitises it as GitHub does: `<figure>`, `<figcaption>` and
  /// `<center>` follow GitHub's tag set, the tags dropped and their content
  /// kept. Budgets and URL policies come from the parameters.
  const MarkdownOptions.github({
    this.budgets = const MarkdownBudgets(),
    this.urlPolicy = const MarkdownUrlPolicy.strict(),
    this.imageUrlPolicy,
  }) : gfmTables = true,
       gfmStrikethrough = true,
       gfmTaskLists = true,
       gfmAutolinks = true,
       gfmTagFilter = true,
       footnotes = true,
       alerts = true,
       frontmatter = true,
       definitionLists = false,
       math = true,
       headingSlugs = true,
       highlight = false,
       subscript = false,
       superscript = false,
       emoji = true,
       smartPunctuation = false,
       explicitHeadingIds = false,
       detailsBlocks = true,
       figureBlocks = true,
       alignedBlocks = true,
       kbd = true,
       abbreviations = false,
       inlineBreaks = true,
       resolveHtml = true,
       htmlTagSet = MarkdownHtmlTagSet.github,
       githubSurface = MarkdownGithubSurface.fileView,
       listNesting = MarkdownListNesting.github,
       sanitizeHtml = true,
       sanitizeUrls = true,
       collapseNestedStrong = false,
       _maxInputLength = null,
       _maxNestingDepth = null,
       headingSlugStyle = MarkdownSlugStyle.github,
       footnoteLabelMatching = MarkdownFootnoteLabelMatching.normalized,
       mathSyntax = MarkdownMathSyntax.github,
       alertPlacement = MarkdownAlertPlacement.topLevel,
       scriptRule = MarkdownScriptRule.tight,
       emojiSet = MarkdownEmojiSet.gemoji,
       emojiRule = MarkdownEmojiRule.github,
       softBreakAsHardBreak = false;

  /// GitHub comment rendering.
  ///
  /// Equals [MarkdownOptions.github] with `softBreakAsHardBreak: true`,
  /// `headingSlugs: false`, `frontmatter: false` and
  /// `githubSurface: MarkdownGithubSurface.comment`; [htmlTagSet] is fixed
  /// to [MarkdownHtmlTagSet.github].
  const MarkdownOptions.githubComment({
    this.budgets = const MarkdownBudgets(),
    this.urlPolicy = const MarkdownUrlPolicy.strict(),
    this.imageUrlPolicy,
  }) : gfmTables = true,
       gfmStrikethrough = true,
       gfmTaskLists = true,
       gfmAutolinks = true,
       gfmTagFilter = true,
       footnotes = true,
       alerts = true,
       frontmatter = false,
       definitionLists = false,
       math = true,
       headingSlugs = false,
       highlight = false,
       subscript = false,
       superscript = false,
       emoji = true,
       smartPunctuation = false,
       explicitHeadingIds = false,
       detailsBlocks = true,
       figureBlocks = true,
       alignedBlocks = true,
       kbd = true,
       abbreviations = false,
       inlineBreaks = true,
       resolveHtml = true,
       htmlTagSet = MarkdownHtmlTagSet.github,
       githubSurface = MarkdownGithubSurface.comment,
       listNesting = MarkdownListNesting.github,
       sanitizeHtml = true,
       sanitizeUrls = true,
       collapseNestedStrong = false,
       _maxInputLength = null,
       _maxNestingDepth = null,
       headingSlugStyle = MarkdownSlugStyle.github,
       footnoteLabelMatching = MarkdownFootnoteLabelMatching.normalized,
       mathSyntax = MarkdownMathSyntax.github,
       alertPlacement = MarkdownAlertPlacement.topLevel,
       scriptRule = MarkdownScriptRule.tight,
       emojiSet = MarkdownEmojiSet.gemoji,
       emojiRule = MarkdownEmojiRule.github,
       softBreakAsHardBreak = true;

  /// Default maximum input document length in UTF-16 code units (`500000`).
  static const int defaultMaxInputLength =
      MarkdownBudgets.defaultMaxInputLength;

  /// Default maximum block or inline nesting depth (`64`).
  static const int defaultMaxNestingDepth =
      MarkdownBudgets.defaultMaxNestingDepth;

  /// Enables GFM pipe tables.
  final bool gfmTables;

  /// Enables GFM strikethrough (`~...~` / `~~...~~`).
  final bool gfmStrikethrough;

  /// Enables GFM task list checkboxes (`- [ ]` / `- [x]`).
  final bool gfmTaskLists;

  /// Enables GFM extended autolinks (`www.`, `http(s)://`, emails).
  final bool gfmAutolinks;

  /// Enables GFM disallowed raw HTML tag filtering.
  final bool gfmTagFilter;

  /// Enables footnote definitions and inline footnote references.
  final bool footnotes;

  /// Enables GitHub-style blockquote alerts (`[!NOTE]`, `[!WARNING]`, etc.),
  /// governed by [alertPlacement].
  final bool alerts;

  /// Enables leading YAML or TOML document frontmatter extraction.
  ///
  /// Past at most one skipped leading `U+FEFF` at offset `0`, a document
  /// opens frontmatter when its first line is `---` or `+++` (trailing
  /// whitespace allowed) and, for YAML, its second line is not blank, so
  /// `---` followed by an empty line or one of only spaces and tabs is a
  /// thematic break; the first later `---` or `...` line (YAML) or `+++`
  /// line (TOML) closes it, even inside a fenced block, and an opener that
  /// never closes gives no frontmatter. Offsets on `FrontmatterNode.span`
  /// count a skipped leading `U+FEFF` (`startOffset` is `1` when present).
  final bool frontmatter;

  /// Enables PHP Markdown Extra style definition lists.
  final bool definitionLists;

  /// Enables inline and display math spans and blocks, governed by
  /// [mathSyntax].
  final bool math;

  /// Enables deterministic GitHub-style heading anchor slug generation.
  final bool headingSlugs;

  /// Enables inline highlight syntax (`==text==`).
  final bool highlight;

  /// Enables inline subscript syntax (`~text~`) without breaking `~~strike~~`,
  /// governed by [scriptRule].
  final bool subscript;

  /// Enables inline superscript syntax (`^text^`), governed by [scriptRule].
  final bool superscript;

  /// Enables standard emoji shortcode expansion (`:rocket:`, etc.).
  final bool emoji;

  /// Enables smart punctuation (`--`, `---`, `...`, and curly quotes).
  final bool smartPunctuation;

  /// Enables explicit heading anchor IDs (`# Heading {#custom-id}`).
  final bool explicitHeadingIds;

  /// Enables structured `DetailsBlockNode` extraction for `<details>` blocks.
  final bool detailsBlocks;

  /// With [resolveHtml] `false`, reads Markdown written between `<figure>`
  /// and `</figure>` lines into a `FigureBlockNode`. A `<figure>` element
  /// inside one HTML block is a figure either way.
  ///
  /// With [resolveHtml] `true` it has no effect: raw HTML is read as one
  /// stream, and `<figure>` is a figure where [htmlTagSet] keeps it.
  final bool figureBlocks;

  /// Enables structured `AlignedBlockNode` extraction for `<div align="...">`.
  final bool alignedBlocks;

  /// Enables structured `KbdInlineNode` parsing for `<kbd>...</kbd>`.
  final bool kbd;

  /// Enables abbreviation definitions (`*[ABBR]: Expansion`) and `AbbrInlineNode`.
  final bool abbreviations;

  /// Parses inline `<br>` / `<br />` tags into `InlineBreakNode`s.
  final bool inlineBreaks;

  /// Whether HTML blocks and inline HTML tags resolve into document structure
  /// at parse time (computing `HtmlBlockNode.resolvedBlocks` once per block,
  /// adding HTML headings to `MarkdownDocument.outline` and the shared lazy
  /// heading-slug sequence, descending into HTML blocks in
  /// `MarkdownDocument.blockPathAtLine`, collecting HTML `<img>` and
  /// `<picture>` URLs into `MarkdownDocument.remoteImageAddresses`, pairing
  /// inline `<a href>` tags into `LinkNode`s, preserving inline anchors and
  /// `<picture>`/`<img>` attributes, and re-emitting raw tags through the
  /// attribute allowlist and URL policy, with the tag set [htmlTagSet]
  /// selects).
  final bool resolveHtml;

  /// Tag allowlist applied to raw HTML when [resolveHtml] is `true`; ignored
  /// when it is `false`.
  ///
  /// The default tag set is [MarkdownHtmlTagSet.github], so
  /// `MarkdownOptions(resolveHtml: true)` draws `<figure>` and `<center>` as
  /// GitHub does; choose [MarkdownHtmlTagSet.engine] to keep figure cards and
  /// centring.
  ///
  /// [MarkdownOptions.github] and [MarkdownOptions.githubComment] fix it to
  /// [MarkdownHtmlTagSet.github].
  final MarkdownHtmlTagSet htmlTagSet;

  /// Which GitHub surface [resolveHtml] follows where GitHub's file view and
  /// its comments render raw HTML differently: whether the text of raw HTML is
  /// autolinked, whether the HTML stage sees the final newline of the rendered
  /// Markdown, and whether `<video>` is removed or kept.
  ///
  /// Read only when [resolveHtml] is on. Soft breaks, heading slugs and
  /// frontmatter, which also differ between the two, are their own options.
  final MarkdownGithubSurface githubSurface;

  /// How a list nested inside lists is drawn: as written, or as GitHub draws
  /// a list inside ten lists of its own kind ([MarkdownListNesting.github]).
  ///
  /// [MarkdownOptions.github] and [MarkdownOptions.githubComment] select
  /// [MarkdownListNesting.github]; every other preset keeps
  /// [MarkdownListNesting.asWritten]. The rule applies to the AST and to the
  /// HTML export written from it. Nesting past [maxNestingDepth] reads as
  /// text under either rule.
  final MarkdownListNesting listNesting;

  /// Strips or escapes unsafe raw HTML elements and event-handler attributes.
  final bool sanitizeHtml;

  /// Filters unsafe URI schemes such as `javascript:` and `vbscript:`.
  final bool sanitizeUrls;

  /// Collapses nested `<strong>` tags during HTML rendering to match `cmark 0.29`.
  final bool collapseNestedStrong;

  final int? _maxInputLength;
  final int? _maxNestingDepth;

  /// Complexity and resource limits applied during parsing.
  final MarkdownBudgets budgets;

  /// URL scheme and host validation policy used when [sanitizeUrls] is true.
  final MarkdownUrlPolicy urlPolicy;

  /// Optional URL scheme and host validation policy applied to image sources
  /// when [sanitizeUrls] is true.
  ///
  /// When `null`, image validation falls back to [urlPolicy].
  final MarkdownUrlPolicy? imageUrlPolicy;

  /// Normalization style applied when generating heading anchor slugs.
  final MarkdownSlugStyle headingSlugStyle;

  /// Matching rule applied between footnote citations and definitions.
  final MarkdownFootnoteLabelMatching footnoteLabelMatching;

  /// Delimiter and fence syntax used when [math] is enabled.
  final MarkdownMathSyntax mathSyntax;

  /// Nesting depth rule used when [alerts] is enabled.
  final MarkdownAlertPlacement alertPlacement;

  /// Whitespace rule for single-tilde subscript spans when [subscript] is
  /// enabled and caret superscript spans when [superscript] is enabled.
  /// Every constructor defaults it to [MarkdownScriptRule.tight];
  /// [MarkdownScriptRule.any] is chosen through the constructor or
  /// [copyWith].
  final MarkdownScriptRule scriptRule;

  /// Shortcode table used when [emoji] is enabled.
  final MarkdownEmojiSet emojiSet;

  /// Shortcode text rule used when [emoji] is enabled.
  ///
  /// [MarkdownOptions.github] and [MarkdownOptions.githubComment] select
  /// [MarkdownEmojiRule.github]; every other constructor defaults it to
  /// [MarkdownEmojiRule.any].
  final MarkdownEmojiRule emojiRule;

  /// Whether soft line breaks render as hard line breaks (`<br />` in HTML
  /// and `\n` in rendered text and Flutter views).
  final bool softBreakAsHardBreak;

  /// Effective [MarkdownUrlPolicy] applied to image sources ([imageUrlPolicy]
  /// when non-null, otherwise [urlPolicy]).
  MarkdownUrlPolicy get effectiveImageUrlPolicy => imageUrlPolicy ?? urlPolicy;

  /// Maximum accepted Markdown input length in UTF-16 code units.
  int get maxInputLength => _maxInputLength ?? budgets.maxInputLength;

  /// Maximum allowed block and inline container nesting depth.
  int get maxNestingDepth => _maxNestingDepth ?? budgets.maxNestingDepth;

  /// Effective [MarkdownBudgets] merging legacy [maxInputLength] and
  /// [maxNestingDepth] overrides when provided.
  MarkdownBudgets get effectiveBudgets {
    if (_maxInputLength == null && _maxNestingDepth == null) {
      return budgets;
    }
    return budgets.copyWith(
      maxInputLength: _maxInputLength,
      maxNestingDepth: _maxNestingDepth,
    );
  }

  /// Returns a copy of these options with the specified fields replaced.
  MarkdownOptions copyWith({
    bool? gfmTables,
    bool? gfmStrikethrough,
    bool? gfmTaskLists,
    bool? gfmAutolinks,
    bool? gfmTagFilter,
    bool? footnotes,
    bool? alerts,
    bool? frontmatter,
    bool? definitionLists,
    bool? math,
    bool? headingSlugs,
    bool? highlight,
    bool? subscript,
    bool? superscript,
    bool? emoji,
    bool? smartPunctuation,
    bool? explicitHeadingIds,
    bool? detailsBlocks,
    bool? figureBlocks,
    bool? alignedBlocks,
    bool? kbd,
    bool? abbreviations,
    bool? inlineBreaks,
    bool? resolveHtml,
    MarkdownHtmlTagSet? htmlTagSet,
    MarkdownGithubSurface? githubSurface,
    MarkdownListNesting? listNesting,
    bool? sanitizeHtml,
    bool? sanitizeUrls,
    bool? collapseNestedStrong,
    int? maxInputLength,
    int? maxNestingDepth,
    MarkdownBudgets? budgets,
    MarkdownUrlPolicy? urlPolicy,
    MarkdownUrlPolicy? imageUrlPolicy,
    MarkdownSlugStyle? headingSlugStyle,
    MarkdownFootnoteLabelMatching? footnoteLabelMatching,
    MarkdownMathSyntax? mathSyntax,
    MarkdownAlertPlacement? alertPlacement,
    MarkdownScriptRule? scriptRule,
    MarkdownEmojiSet? emojiSet,
    MarkdownEmojiRule? emojiRule,
    bool? softBreakAsHardBreak,
  }) {
    return MarkdownOptions(
      gfmTables: gfmTables ?? this.gfmTables,
      gfmStrikethrough: gfmStrikethrough ?? this.gfmStrikethrough,
      gfmTaskLists: gfmTaskLists ?? this.gfmTaskLists,
      gfmAutolinks: gfmAutolinks ?? this.gfmAutolinks,
      gfmTagFilter: gfmTagFilter ?? this.gfmTagFilter,
      footnotes: footnotes ?? this.footnotes,
      alerts: alerts ?? this.alerts,
      frontmatter: frontmatter ?? this.frontmatter,
      definitionLists: definitionLists ?? this.definitionLists,
      math: math ?? this.math,
      headingSlugs: headingSlugs ?? this.headingSlugs,
      highlight: highlight ?? this.highlight,
      subscript: subscript ?? this.subscript,
      superscript: superscript ?? this.superscript,
      emoji: emoji ?? this.emoji,
      smartPunctuation: smartPunctuation ?? this.smartPunctuation,
      explicitHeadingIds: explicitHeadingIds ?? this.explicitHeadingIds,
      detailsBlocks: detailsBlocks ?? this.detailsBlocks,
      figureBlocks: figureBlocks ?? this.figureBlocks,
      alignedBlocks: alignedBlocks ?? this.alignedBlocks,
      kbd: kbd ?? this.kbd,
      abbreviations: abbreviations ?? this.abbreviations,
      inlineBreaks: inlineBreaks ?? this.inlineBreaks,
      resolveHtml: resolveHtml ?? this.resolveHtml,
      htmlTagSet: htmlTagSet ?? this.htmlTagSet,
      githubSurface: githubSurface ?? this.githubSurface,
      listNesting: listNesting ?? this.listNesting,
      sanitizeHtml: sanitizeHtml ?? this.sanitizeHtml,
      sanitizeUrls: sanitizeUrls ?? this.sanitizeUrls,
      collapseNestedStrong: collapseNestedStrong ?? this.collapseNestedStrong,
      maxInputLength: maxInputLength ?? _maxInputLength,
      maxNestingDepth: maxNestingDepth ?? _maxNestingDepth,
      budgets: budgets ?? this.budgets,
      urlPolicy: urlPolicy ?? this.urlPolicy,
      imageUrlPolicy: imageUrlPolicy ?? this.imageUrlPolicy,
      headingSlugStyle: headingSlugStyle ?? this.headingSlugStyle,
      footnoteLabelMatching:
          footnoteLabelMatching ?? this.footnoteLabelMatching,
      mathSyntax: mathSyntax ?? this.mathSyntax,
      alertPlacement: alertPlacement ?? this.alertPlacement,
      scriptRule: scriptRule ?? this.scriptRule,
      emojiSet: emojiSet ?? this.emojiSet,
      emojiRule: emojiRule ?? this.emojiRule,
      softBreakAsHardBreak: softBreakAsHardBreak ?? this.softBreakAsHardBreak,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownOptions &&
          gfmTables == other.gfmTables &&
          gfmStrikethrough == other.gfmStrikethrough &&
          gfmTaskLists == other.gfmTaskLists &&
          gfmAutolinks == other.gfmAutolinks &&
          gfmTagFilter == other.gfmTagFilter &&
          footnotes == other.footnotes &&
          alerts == other.alerts &&
          frontmatter == other.frontmatter &&
          definitionLists == other.definitionLists &&
          math == other.math &&
          headingSlugs == other.headingSlugs &&
          highlight == other.highlight &&
          subscript == other.subscript &&
          superscript == other.superscript &&
          emoji == other.emoji &&
          smartPunctuation == other.smartPunctuation &&
          explicitHeadingIds == other.explicitHeadingIds &&
          detailsBlocks == other.detailsBlocks &&
          figureBlocks == other.figureBlocks &&
          alignedBlocks == other.alignedBlocks &&
          kbd == other.kbd &&
          abbreviations == other.abbreviations &&
          inlineBreaks == other.inlineBreaks &&
          resolveHtml == other.resolveHtml &&
          htmlTagSet == other.htmlTagSet &&
          githubSurface == other.githubSurface &&
          listNesting == other.listNesting &&
          sanitizeHtml == other.sanitizeHtml &&
          sanitizeUrls == other.sanitizeUrls &&
          collapseNestedStrong == other.collapseNestedStrong &&
          maxInputLength == other.maxInputLength &&
          maxNestingDepth == other.maxNestingDepth &&
          budgets == other.budgets &&
          urlPolicy == other.urlPolicy &&
          imageUrlPolicy == other.imageUrlPolicy &&
          headingSlugStyle == other.headingSlugStyle &&
          footnoteLabelMatching == other.footnoteLabelMatching &&
          mathSyntax == other.mathSyntax &&
          alertPlacement == other.alertPlacement &&
          scriptRule == other.scriptRule &&
          softBreakAsHardBreak == other.softBreakAsHardBreak &&
          emojiSet == other.emojiSet &&
          emojiRule == other.emojiRule;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    gfmTables,
    gfmStrikethrough,
    gfmTaskLists,
    gfmAutolinks,
    gfmTagFilter,
    footnotes,
    alerts,
    frontmatter,
    definitionLists,
    math,
    headingSlugs,
    highlight,
    subscript,
    superscript,
    emoji,
    smartPunctuation,
    explicitHeadingIds,
    detailsBlocks,
    figureBlocks,
    alignedBlocks,
    kbd,
    abbreviations,
    inlineBreaks,
    resolveHtml,
    htmlTagSet,
    githubSurface,
    listNesting,
    sanitizeHtml,
    sanitizeUrls,
    collapseNestedStrong,
    maxInputLength,
    maxNestingDepth,
    budgets,
    urlPolicy,
    imageUrlPolicy,
    headingSlugStyle,
    footnoteLabelMatching,
    mathSyntax,
    alertPlacement,
    scriptRule,
    softBreakAsHardBreak,
    emojiSet,
    emojiRule,
  ]);

  /// Names every field [operator ==] compares, in the order it compares them.
  @override
  String toString() =>
      'MarkdownOptions('
      'gfmTables: $gfmTables, '
      'gfmStrikethrough: $gfmStrikethrough, '
      'gfmTaskLists: $gfmTaskLists, '
      'gfmAutolinks: $gfmAutolinks, '
      'gfmTagFilter: $gfmTagFilter, '
      'footnotes: $footnotes, '
      'alerts: $alerts, '
      'frontmatter: $frontmatter, '
      'definitionLists: $definitionLists, '
      'math: $math, '
      'headingSlugs: $headingSlugs, '
      'highlight: $highlight, '
      'subscript: $subscript, '
      'superscript: $superscript, '
      'emoji: $emoji, '
      'smartPunctuation: $smartPunctuation, '
      'explicitHeadingIds: $explicitHeadingIds, '
      'detailsBlocks: $detailsBlocks, '
      'figureBlocks: $figureBlocks, '
      'alignedBlocks: $alignedBlocks, '
      'kbd: $kbd, '
      'abbreviations: $abbreviations, '
      'inlineBreaks: $inlineBreaks, '
      'resolveHtml: $resolveHtml, '
      'htmlTagSet: $htmlTagSet, '
      'githubSurface: $githubSurface, '
      'listNesting: $listNesting, '
      'sanitizeHtml: $sanitizeHtml, '
      'sanitizeUrls: $sanitizeUrls, '
      'collapseNestedStrong: $collapseNestedStrong, '
      'maxInputLength: $maxInputLength, '
      'maxNestingDepth: $maxNestingDepth, '
      'budgets: $budgets, '
      'urlPolicy: $urlPolicy, '
      'imageUrlPolicy: $imageUrlPolicy, '
      'headingSlugStyle: $headingSlugStyle, '
      'footnoteLabelMatching: $footnoteLabelMatching, '
      'mathSyntax: $mathSyntax, '
      'alertPlacement: $alertPlacement, '
      'scriptRule: $scriptRule, '
      'softBreakAsHardBreak: $softBreakAsHardBreak, '
      'emojiSet: $emojiSet, '
      'emojiRule: $emojiRule)';
}
