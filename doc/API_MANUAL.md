# API Manual

This manual documents the public API exported by **`package:markdown_engine/markdown_engine.dart`** (pure Dart) and **`package:markdown_engine_flutter/markdown_engine_flutter.dart`** (Flutter widgets and theming). Public symbols, parameter optionality, and the sealed `MarkdownBlockNode` (18 subtypes) and `MarkdownInlineNode` (20 subtypes) hierarchies are verified for backwards compatibility against `0.2.1` by `dart run tool/check_api_diff.dart`.

## Contents

* [Installation](#installation)
* [1. Core Engine, Document, and HTML Renderer](#1-core-engine-document-and-html-renderer)
* [2. Configuration](#2-configuration)
* [3. Security and Resource Budgets](#3-security-and-resource-budgets)
* [4. Incremental Editing and Streaming APIs](#4-incremental-editing-and-streaming-apis)
* [5. Sealed AST Reference and Supporting Types](#5-sealed-ast-reference-and-supporting-types)
* [6. Heading Anchor Slugs](#6-heading-anchor-slugs)
* [7. Flutter Package](#7-flutter-package)
  * [7.1 Views, Virtualized Slivers, and Layout-Safe Text](#71-views-virtualized-slivers-and-layout-safe-text)
  * [7.2 Theming](#72-theming)
  * [7.3 Navigation, Reading Position, and Background Isolate Reader](#73-navigation-reading-position-and-background-isolate-reader)
  * [7.4 Built-In Renderers, Pluggable Builders, and Security Delegates](#74-built-in-renderers-pluggable-builders-and-security-delegates)

## Installation

```bash
# Pure Dart (requires Dart ^3.8.0, package:meta only)
dart pub add markdown_engine

# Flutter (requires Dart ^3.13.0 and Flutter >=3.47.0)
flutter pub add markdown_engine_flutter
```

---

## 1. Core Engine, Document, and HTML Renderer

`MarkdownEngine` is a stateless, immutable entry point with zero global mutable state across parses. Parse Markdown strings synchronously into a `MarkdownDocument`, or invoke `renderToHtml` and `toPlainText` directly. Only spaces (`U+0020`) and tabs (`U+0009`) count as whitespace at paragraph tails, link-reference-definition tails, GFM table cells and row edges, and the blank lines of indented code, as in CommonMark `0.31.2`: a line holding only `U+00A0` is a paragraph, a trailing `U+00A0` is kept, `- [ ] ` followed by `U+00A0` is a task item, and `\v` and `\f` stay content.

| Symbol | Signature / Key Members | Behavior |
| :--- | :--- | :--- |
| `MarkdownEngine` | `const MarkdownEngine({MarkdownOptions defaultOptions = const MarkdownOptions()})` | Configures default `MarkdownOptions` applied when per-call options are omitted. |
| `MarkdownEngine.parse` | `MarkdownDocument parse(String source, {MarkdownOptions? options})` | Enforces `maxInputLength` (throws `RangeError` if exceeded), skips at most one leading `U+FEFF` byte-order mark at source offset `0` while keeping all offsets and `SourceSpan`s indexed into `source`, and returns an immutable `MarkdownDocument`. |
| `MarkdownEngine.renderToHtml` | `String renderToHtml(String source, {MarkdownOptions? options})` | Parses `source` and serializes directly to CommonMark/GFM HTML. |
| `MarkdownEngine.toPlainText` | `String toPlainText(String source, {MarkdownOptions? options, MarkdownTextStyle style = MarkdownTextStyle.source, bool showFrontmatter = true, MarkdownOmissionText? omissionText})` | Parses `source` and extracts plain text joined across blocks by `\n\n` using `style` (`source` or GitHub `innerText`-matching `rendered`) and `showFrontmatter`, with the omission notices of `MarkdownDocument.toPlainText`, worded by `omissionText` ([Omitted Content](#omitted-content)). |
| `MarkdownDocument` (content) | `source`, `options`, `blocks`, `isEmpty` | Immutable parsed document holding raw source text, active options, and frozen AST blocks. |
| `MarkdownDocument` (metadata) | `outline`, `frontmatter`, `footnotes`, `undefinedFootnoteReferences`, `linkDefinitions`, `abbreviations`, `remoteImageAddresses` | Lazy (`outline`, `remoteImageAddresses`) and parse-time metadata getters without penalizing simple parses; `undefinedFootnoteReferences` (`List<MarkdownFootnoteReference>`) holds unmatched `[^label]` citations in ascending source order and is omitted from `toJson()`. |
| `MarkdownDocument.resolveFacets` | `void resolveFacets(Set<MarkdownDocumentFacet> facets)` | Materializes the selected lazy facets in place, so a background-isolate loader can compute them before `Isolate.exit`. An empty set does no work. |
| `MarkdownDocument` (exporters) | `toHtml({bool? sanitizeHtml, MarkdownHtmlRenderOptions? render})`, `toPlainText({MarkdownTextStyle style = MarkdownTextStyle.source, bool showFrontmatter = true, MarkdownOmissionText? omissionText})`, `toJson()` | Serializes the parsed document to HTML (`sanitizeHtml` overrides `options.sanitizeHtml` for the call, `render` shapes ids, links and hooks), `source` or `rendered` plain text, or JSON metadata. The HTML and both plain-text styles carry a notice where a limit left content out of them ([Omitted Content](#omitted-content)); `omissionText` words the plain-text notices. |
| `MarkdownDocument.omittedRest` | `SourceSpan? get omittedRest` | The source `MarkdownBudgets.maxBlocks` left out, from the start of the first omitted line to the end of the source, in the normalized coordinates of every other span; `null` when the budget refused nothing. The document is the parse of the source before it. `toJson()` writes it as `omittedRest` when it is set. |
| `MarkdownRenderedText.blockPathAt` | `List<MarkdownBlockNode> blockPathAt(int renderedOffset)` | Block nodes whose rendered range contains `renderedOffset`, outermost first; empty for a separator or an out-of-range offset. A match in a `<details>` summary ends at the details node, a body match continues into the child block. Filters the block ranges recorded during `renderedTextOf`'s single walk. |
| `MarkdownDocument.renderedTextOf` | `MarkdownRenderedText renderedTextOf(MarkdownBlockNode block)` | Returns the `.rendered` plain text of `block` (HTML blocks and their captions included under every option set) and the sorted map from rendered offsets to the leaf inline nodes that produced them, built in one walk of the block's subtree (`O(nodes and text of the subtree)`, no read of `source`). A query of an `HtmlBlockNode` the parse left unresolved resolves it for the call and keeps nothing: each call returns a new `MarkdownRenderedText`, and the caller decides how long to keep it. A node built through a public constructor keeps the span it was given, `SourceSpan.zero` by default, which maps to no source position. `toPlainText(style: MarkdownTextStyle.rendered)` is the same walk without the map, so its text is the joined `text` of the top-level blocks. |
| `MarkdownDocument` (CRLF offsets) | `int sourceOffsetOf(int normalizedOffset)`, `int normalizedOffsetOf(int sourceOffset)` | Maps UTF-16 offsets between CR-normalized source text and raw `source` using a lazy `\r\n` position index (`O(1)` when `source` has no `\r\n`). |
| `MarkdownDocument` (line lookup) | `List<MarkdownBlockNode> blockPathAtLine(int line)`, `int lineOf(List<MarkdownBlockNode> blockPath, [double fraction = 0.0])` | Binary-searches the parse-time spans of top-level blocks, nested containers and definition groups, `O(log N)` per level with no parse and no state kept between calls, for the outer-to-inner path of the blocks containing 1-based `line`, and reverses `blockPath` plus a `[0.0, 1.0]` `fraction` back to a 1-based line in `O(depth)`. A line inside no block (a blank line between blocks, a line before the first block, or a line past the last) resolves to the first block ending at or after it, or else to the last block; a line of `0` or less resolves as line `1`. Only a document with no blocks gives an empty path. Two rules correct parse-time lines: an alert body carried on in the marker paragraph starts on the line after the marker, so the marker line resolves to the alert; and a line before a details or figure block's first child or after its last (the open and close tags, `<summary>` and `<figcaption>` lines) resolves to the container. A definition's blocks span their own lines, so a term line resolves to its group's first definition as any line before a block does. Two cases keep parse-time lines: an alert whose quote opens with blank `>` lines before the marker maps the marker line to the body; and the blank line after a definition ending in indented code belongs to that definition's group. A line that holds a footnote definition resolves to that definition even inside a container whose first line it is, so `lineOf` of such a container gives a line whose path is the footnote's. Footnote definitions, including those defined inside containers, are found by a linear pass over the document's footnote definitions per lookup (`O(F)`), taking the innermost definition holding the line (the later start line, then the earlier end line, then, of definitions sharing all their lines, the one holding something besides the chain of block quotes, lists and items, or nothing, the inner one was moved out of; an `O(depth)` walk of each candidate in such a full tie; when the innermost holds nothing, no children or only empty block quotes, lists and items, the later-cited one answers); a gap line resolves to the first footnote definition starting after it when that comes before the next block, or on the first line of a next block that holds blocks (a definition the parse moved out of it), choosing the innermost among definitions on one line as that line does; this does not apply before a details or figure block's first child or after its last. |
| `HtmlRenderer` | `const HtmlRenderer({MarkdownOptions options = const MarkdownOptions()})`, `String render(List<MarkdownBlockNode> blocks, {SourceSpan? omittedRest})`, `MarkdownHtmlResult renderWithResult(blocks, {MarkdownHtmlRenderOptions? render, SourceSpan? omittedRest})`, `String renderDocument(blocks, {String title = '', String? stylesheet, String lang = 'en', MarkdownHtmlRenderOptions? render, SourceSpan? omittedRest})`, `MarkdownHtmlResult renderDocumentWithResult(...)` | Renders `MarkdownBlockNode` lists to HTML while enforcing `gfmTagFilter`, `sanitizeHtml`, `sanitizeUrls`, and `maxHtmlBytes`. `renderDocument` wraps the body in a fixed standalone page (no script, no external resource, escaped title, `</style` neutralised in `stylesheet`). When `maxOutputBytes` cuts the output, every open element closes and the HTML ends with one `<p class="markdown-omitted">` marker; `omittedRest` (`MarkdownDocument.omittedRest`) ends it with the same marker, written once. A render of blocks alone carries no marker for the rest of its document unless the caller passes `omittedRest`, and an empty block list with no `omittedRest` renders `''`. |
| `MarkdownHtmlRenderOptions` | `headingIds`, `idPrefix`, `linkFilter`, `codeBlockHtml`, `mathHtml`, `omissionText` | Per-call export controls; every `null` keeps the `MarkdownOptions` behaviour and the output byte-identical. `idPrefix` namespaces every id the renderer writes (`null` is `user-content-` under `resolveHtml`, `''` otherwise; fragment hrefs and footnote ids are never rewritten). `omissionText` words the omission marker, which is escaped like any other text; empty words write no marker. |
| `MarkdownHtmlHeadingIds` | `none`, `explicit`, `all` | Which heading `id`s are written: none (including slugs injected on HTML-block headings), only an explicit `{#id}`, or an explicit id else the slug. Ids exist only when parsing produced them. |
| `MarkdownHtmlResult` | `html`, `truncated` | Rendered HTML and whether `maxOutputBytes` stopped rendering with nodes remaining; a cut `html` ends with the omission marker. |
| `MarkdownHtmlCodeBlockHook`, `MarkdownHtmlMathHook` | `String? Function(CodeBlockNode)`, `String? Function(String latex, {required bool display})` | Return replacement HTML written verbatim (unescaped, unsanitised) or `null` for the default. The code hook runs for every `CodeBlockNode` at any depth, not for `<pre>` inside HTML blocks. |
| `MarkdownLinkFilter` | `bool Function(String destination)` | Narrows emitted links on top of `MarkdownUrlPolicy`; a `false` result emits the `<a>` without `href`. Does not reach images, `cite`, `srcset` or verbatim raw HTML. |

```dart
import 'package:markdown_engine/markdown_engine.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  final MarkdownDocument doc = engine.parse('''---
title: Release Notes
---

# Overview

Pure-Dart **CommonMark** and *GFM* with `code`, ~~old~~, and ==highlight==.
''');

  final String html = doc.toHtml();
  final String text = doc.toPlainText();
  final String copyText = doc.toPlainText(
    style: MarkdownTextStyle.rendered,
    showFrontmatter: false,
  );
  final MarkdownRenderedText paraText = doc.renderedTextOf(doc.blocks.last);
  final List<MarkdownBlockNode> pathAt7 = doc.blockPathAtLine(7);
  final Map<String, Object?> summary = doc.toJson();
  assert(doc.frontmatter?['title'] == 'Release Notes');
  assert(doc.outline.first.slug == 'overview');
  assert(copyText.startsWith('Overview\n\nPure-Dart CommonMark'));
  assert(paraText.text.startsWith('Pure-Dart CommonMark and GFM'));
  assert(paraText.inlineAt(0) is TextNode);
  assert(doc.lineOf(pathAt7) == 7);
  assert(html.isNotEmpty && text.isNotEmpty && summary['blockCount'] == doc.blocks.length);
}
```

A Copy-as-HTML shape uses the defaults (GitHub's `user-content-` ids under `resolveHtml`). A standalone export uses bare ids so `#slug` links resolve, and hands Mermaid fences to the caller:

```dart
final String page = HtmlRenderer(
  options: doc.options,
).renderDocument(
  doc.blocks,
  title: 'Release Notes',
  render: MarkdownHtmlRenderOptions(
    headingIds: MarkdownHtmlHeadingIds.all,
    idPrefix: '',
    linkFilter: (String url) => !url.startsWith('file:'),
    codeBlockHtml: (CodeBlockNode node) =>
        node.language == 'mermaid' ? renderMermaidSvg(node.literal) : null,
  ),
);
```

---

## 2. Configuration

`MarkdownOptions` provides six constructors for standard presets (including the two GitHub presets below) plus `copyWith(...)` for per-field overrides:

| Preset Constructor | Enabled Feature Set |
| :--- | :--- |
| `const MarkdownOptions(...)` | Enables all 23 extensions by default (each individually opt-out), with `sanitizeUrls: true`, `sanitizeHtml: false`, and `urlPolicy: const MarkdownUrlPolicy.strict()`. |
| `const MarkdownOptions.commonMark(...)` | Strict CommonMark `0.31.2` compliance with all 23 extensions disabled (`false`), `sanitizeUrls: true`, and `urlPolicy: const MarkdownUrlPolicy()`. |
| `const MarkdownOptions.gfm(...)` | Standard GitHub Flavored Markdown (`0.29.0.gfm.13`): fixes the five core GFM flags `true`, defaults `footnotes` and `headingSlugs` to `true`, leaves the remaining 16 extensions opt-in (`false`), and uses `const MarkdownUrlPolicy()`. |
| `const MarkdownOptions.extended(...)` | Named preset matching `const MarkdownOptions()` with all 23 extensions enabled and `urlPolicy: const MarkdownUrlPolicy.strict()`. |

### GitHub Presets

`const MarkdownOptions.github({budgets, urlPolicy, imageUrlPolicy})` renders as GitHub renders a repository file, and `const MarkdownOptions.githubComment(...)` equals `github()` with `softBreakAsHardBreak: true`, `headingSlugs: false`, `frontmatter: false` and `githubSurface: MarkdownGithubSurface.comment`. `.github()` uses `MarkdownGithubSurface.fileView` and `.githubComment()` uses `MarkdownGithubSurface.comment`. `budgets`, `urlPolicy` (strict by default) and `imageUrlPolicy` come from the parameters.

| Field | `github()` value |
| :--- | :--- |
| `gfmTables`, `gfmStrikethrough`, `gfmTaskLists`, `gfmAutolinks`, `gfmTagFilter` | `true` |
| `footnotes`, `alerts`, `frontmatter`, `math`, `headingSlugs`, `emoji` | `true` |
| `detailsBlocks`, `figureBlocks`, `alignedBlocks`, `kbd`, `inlineBreaks` | `true` |
| `definitionLists`, `highlight`, `subscript`, `superscript`, `smartPunctuation`, `explicitHeadingIds`, `abbreviations` | `false` |
| `resolveHtml`, `sanitizeHtml`, `sanitizeUrls` | `true` |
| `collapseNestedStrong`, `softBreakAsHardBreak` | `false` |
| `headingSlugStyle` | `MarkdownSlugStyle.github` |
| `footnoteLabelMatching` | `MarkdownFootnoteLabelMatching.normalized` |
| `mathSyntax` | `MarkdownMathSyntax.github` |
| `alertPlacement` | `MarkdownAlertPlacement.topLevel` |
| `scriptRule` | `MarkdownScriptRule.tight` |
| `htmlTagSet` | `MarkdownHtmlTagSet.github` |
| `githubSurface` | `MarkdownGithubSurface.fileView` |
| `listNesting` | `MarkdownListNesting.github` |
| `emojiSet` | `MarkdownEmojiSet.gemoji` |

Under these presets `<figure>`, `<figcaption>` and `<center>` follow GitHub's tag set: the tags are dropped and their content kept, so no `FigureBlockNode` is built and nothing is centred.

`dart run tool/verify_spec.dart --github` compares both presets with GitHub's recorded output; `REFERENCE.md` lists the recorded exceptions.

### Complete Option Reference

See the [Markdown Showcase](SHOWCASE.md) for every supported construct, drawn, with the option each extension needs.

| Field | Type | Default (`MarkdownOptions()`) | Description |
| :--- | :--- | :--- | :--- |
| `gfmTables` | `bool` | `true` | Parses GFM pipe tables (`TableNode`). |
| `gfmStrikethrough` | `bool` | `true` | Parses GFM strikethrough (`~...~` / `~~...~~` -> `StrikethroughNode`). |
| `gfmTaskLists` | `bool` | `true` | Parses GFM task checkboxes (`- [ ]` / `- [x]` -> `ListItemNode.taskState`). |
| `gfmAutolinks` | `bool` | `true` | Parses GFM extended autolinks (`www.`, `http(s)://`, emails). |
| `gfmTagFilter` | `bool` | `true` | Escapes GFM disallowed raw HTML opening tags (`<script`, `<style`, `<iframe`, etc.); under `resolveHtml: true`, also escapes closing tagfilter tags (`</script`, `</iframe`, etc.) in HTML blocks and preserves them as literal text in resolved blocks. |
| `footnotes` | `bool` | `true` (`false` in `.commonMark()`) | Enables footnote definitions (`[^id]: ...`) and inline citations (`[^id]`). |
| `alerts` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Enables GitHub-style blockquote alerts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`), governed by `alertPlacement`. |
| `frontmatter` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Extracts leading YAML (`---`) or TOML (`+++`) frontmatter into `FrontmatterNode` and `MarkdownDocument.frontmatter`. Past at most one skipped leading `U+FEFF` at offset `0`, the opener is a first line of `---` or `+++`, trailing whitespace allowed; a YAML opener also needs a second line that is not blank, so `---` followed by an empty line or a line of only spaces and tabs is a thematic break and the rest parses as Markdown. The first later line that is `---` or `...` (YAML) or `+++` (TOML) closes the region, with no fenced-code awareness (a closer inside a fence still closes it), and an opener that never closes gives no frontmatter; `FrontmatterNode.span` counts a skipped leading `U+FEFF` in caller offsets (`startOffset` is `1` when a BOM is skipped). |
| `definitionLists` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses PHP Markdown Extra style definition lists (`DefinitionListNode`). |
| `math` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses inline and display LaTeX math into `MathInlineNode` and `MathBlockNode`, governed by `mathSyntax` (`engine`: `$...$`, `\(...\)`, `$$...$$`, `\[...\]`; `github`: `$...$`, inline `$$...$$`, `` $`...`$ ``, `$$...$$` and fenced `math` blocks; `both`: every `github` form plus `\(...\)` and `\[...\]`). |
| `headingSlugs` | `bool` | `true` (`false` in `.commonMark()`) | Populates deduplicated GitHub-style anchor slugs on `HeadingNode.slug` and `MarkdownDocument.outline`. |
| `highlight` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses `==text==` into `HighlightNode` (`<mark>`). |
| `subscript` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses `~text~` into `SubscriptNode` (`<sub>`) without breaking `~~strike~~`, governed by `scriptRule`. |
| `superscript` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses `^text^` into `SuperscriptNode` (`<sup>`), governed by `scriptRule`. |
| `emoji` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Expands `:shortcode:` emoji tokens (`:rocket:`, `:tada:`, etc.) from the table `emojiSet` selects. |
| `emojiSet` | `MarkdownEmojiSet` | `MarkdownEmojiSet.compact` (`gemoji` in `.github()` / `.githubComment()`) | Shortcode table used when `emoji` is enabled: `compact` is the 40-entry table; `gemoji` is GitHub's 1,913 Unicode aliases (gemoji `v4.1.0`); `gemojiPlusCompact` expands every gemoji alias plus the four codes only `compact` defines (`:check_mark:`, `:clock:`, `:info:`, `:pin:`). A code gemoji defines always takes gemoji's glyph, so `gemojiPlusCompact` renders every `gemoji` code exactly as `gemoji` does; no preset selects it, since GitHub leaves the four compact-only codes typed. Image-only codes such as `:octocat:` stay typed under every set. A heading that starts with a shortcode slugs from the expanded text, so under `MarkdownSlugStyle.github` `# :pin: Notes` gets `-notes` under `gemojiPlusCompact` and `pin-notes` under `gemoji`. |
| `smartPunctuation` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Converts `--`, `---`, `...`, and straight quotes into typographic punctuation. A quote reads the character a reader sees before it, across the inline elements of its block: it opens at the start of the block, after white space or a line break, and after `(` or `[`, and closes everywhere else, so `**Ada**'s` gives `Ada’s` and a quote after a code span, link, image, math, footnote reference or keycap closes. An element with no content, such as `[](u)`, leaves that reading unchanged. Code is never rewritten: code spans, the text inside a raw `<code>` (or `<tt>` under `resolveHtml`), and every element inside that raw code, such as `<code>*'a'*</code>`. A quote, apostrophe, hyphen or period written as a backslash escape or a character reference is kept as written and is never part of a dash or an ellipsis: `\"a\"` and `&quot;a&quot;` give `"a"`, `a\-\-b` gives `a--b`, and `\---` gives `-–`; it counts as a character that is not white space for the quote after it. |
| `explicitHeadingIds` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses trailing `{#custom-id}` heading attributes into `HeadingNode.explicitId` and emits `id="..."` in HTML. |
| `detailsBlocks` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Extracts `<details>` / `<summary>` blocks into structured `DetailsBlockNode`s. |
| `figureBlocks` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | With `resolveHtml` off, reads Markdown written between `<figure>` and `</figure>` lines into a `FigureBlockNode`; a `<figure>` element inside one HTML block is a figure either way. With `resolveHtml` on it has no effect: `<figure>` is a figure where `htmlTagSet` keeps it. |
| `alignedBlocks` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Extracts `<div align="...">` containers into structured `AlignedBlockNode`s. |
| `kbd` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses inline `<kbd>...</kbd>` tags into `KbdInlineNode`s. Under `resolveHtml: false`, any `<kbd>` start tag that is not self-closing opens a keycap when a `</kbd>` follows it, whatever its attributes, and the node keeps none of them. |
| `abbreviations` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Extracts `*[ABBR]: Expansion` definitions and wraps matching text in `AbbrInlineNode`, except inside an explicit `<abbr>` element in a paragraph or heading, whatever Markdown its text holds and under either `htmlTagSet`. |
| `inlineBreaks` | `bool` | `true` (`false` in `.commonMark()` / `.gfm()`) | Parses inline `<br>` / `<br />` HTML tags into `InlineBreakNode`s. |
| `resolveHtml` | `bool` | `false` | Enables parse-time `HtmlBlockNode.resolvedBlocks` resolution (with the exact non-zero child `SourceSpan`s, mapped through container source maps inside blockquotes and list items, that its lazy resolution gives under `false`) and `blockPathAtLine` descent, shared lazy Markdown and HTML heading outline/slug deduplication (with author `id` attributes on HTML headings setting `HeadingNode.slug` independent of `explicitHeadingIds` and heading groups deriving slugs from whole-element text), HTML `<img>`/`<picture>` URL inclusion in `remoteImageAddresses`, inline `<a href>`/`<kbd>`/`<picture>` pairing, `ImageNode`/`PictureInlineNode` attribute capture, `.rendered` plain-text HTML resolution, nested `<details>`/multi-attribute `<div align>` extraction, and attribute and URL sanitisation, with the tag set `htmlTagSet` selects. An HTML block is read by HTML5 tree construction (insertion modes, active formatting elements, the adoption agency, foster parenting); its elements and attributes are filtered by the tag set and GitHub's attribute rules once the tree is built, so a `class` names no code language while `<pre lang="…">` names the code block's language; it is read a second time where the first reading repaired the markup, as GitHub reads it; and an `<img>` left at its top level is its own paragraph. Every `<div>` in a resolved HTML block (outside direct `<dl>` group wrappers) maps to `AlignedBlockNode` regardless of `alignedBlocks`, while `<center>`, `<figure>`, and `<table>` `<caption>` elements are kept only where `htmlTagSet` keeps them; inline wrappers holding block descendants distribute pre-order with inherited context; explicit empty `<p></p>` elements become empty paragraphs while collapsible-whitespace-only runs between blocks emit nothing; and raw-HTML `$...$` / `$$...$$` dollar math runs before escaped-form raw-HTML autolinks (skipping `<a>`, `<code>`, `<pre>`, `<tt>`, `<kbd>`, `<samp>`, `<var>`, `<svg>`, and `<math>`). The default tag set is `github`, so `MarkdownOptions(resolveHtml: true)` draws `<figure>` and `<center>` as GitHub does. Every control character other than tab, line feed, form feed and carriage return left in text or in an attribute value, from a literal or a character reference, becomes U+FFFD, after a C1 reference inside raw HTML maps through HTML5's windows-1252 table, a carriage return from a character reference becomes a line feed, and an `<img>` whose `src` holds a tab keeps an empty `src`. Inline raw HTML in a paragraph, heading or GFM pipe-table cell pairs with the Markdown around it through the same tree construction: a raw block element splits a paragraph, or a tight list item's text, around it (the text after it an anonymous paragraph, an end tag with no open `<p>` an empty paragraph); a block element in a heading stays in the heading element, which groups the heading with the blocks after it under one slug from the element's whole text; and a GFM pipe-table cell holding a block element becomes a block cell (`TableCellNode.blocks`). The HTML export writes the sanitized tree the view draws, for HTML blocks and for these paragraphs, headings and cells: heading `id`s from the slug of the `HeadingNode` bound to each heading element, `<summary>Details</summary>` in a `<details>` with no `<summary>`, `<video>` as the surface table below gives it, and the tags of the elements past `maxHtmlInlineDepth` or `maxHtmlBlockDepth`, which the AST holds no tag text of. |
| `htmlTagSet` | `MarkdownHtmlTagSet` | `MarkdownHtmlTagSet.github` | Tag allowlist `resolveHtml` applies to the raw tags it re-emits and to the HTML export; ignored when `resolveHtml` is `false`. `github` is GitHub's `html-pipeline` allowlist: in paragraphs, headings, table cells and the export a tag outside it is dropped with its content kept, and in a resolved HTML block `<abbr>`, `<bdi>`, `<bdo>`, `<cite>`, `<dfn>`, `<mark>`, `<small>` and `<u>` keep their text with no element and no anchor for their `id`, `<center>` does not centre, `<figure>` and `<figcaption>` are dropped with their content kept, a bare `<img>` left at the fragment root is its own paragraph, and a table's `<caption>` (including captions inside unlisted wrapper elements inside `<table>`) becomes a paragraph before the table. `engine` adds `<abbr>`, `<bdi>`, `<bdo>`, `<cite>`, `<dfn>`, `<mark>`, `<small>`, `<u>`, a table's `<caption>`, `<center>`, `<figure>` and `<figcaption>`, so figure cards and centring are kept: in paragraphs, headings and table cells the phrasing tags stay tag pairs, as with `resolveHtml` off; in a resolved HTML block each resolves as with `resolveHtml` off, and a table's first `<caption>` (including captions inside unlisted wrapper elements inside `<table>`) becomes a centred paragraph directly before the table. When `alignedBlocks` is also enabled under `engine`, standalone `<center>` containers split across blank lines fold into `AlignedBlockNode` (keeping optional `id` and explicit `align`, defaulting to `TableAlignment.center`, and serializing as `<center>`). An `id` on a kept phrasing tag is an anchor target, which the HTML export of a paragraph, heading or table cell writes as an empty `<a id>` before the tag, or as an empty `<span id>` inside a link, where an `<a>` cannot nest. The export writes a `<caption>` without its `id`. Attribute, URL and dangerous-element rules are GitHub's under both sets. |
| `githubSurface` | `MarkdownGithubSurface` | `MarkdownGithubSurface.fileView` (`comment` in `.githubComment()`) | Which GitHub surface `resolveHtml` follows where GitHub's file view and its comments render raw HTML differently; read only when `resolveHtml` is `true` (`.github()` uses `fileView`; `.githubComment()` uses `comment`). Under `fileView`, GFM extended autolinks are linked in the text of raw HTML when `gfmAutolinks` is `true`, matched in its escaped form, the final newline of the rendered Markdown reaches the HTML stage, and `<video>` is removed with its content; under `comment`, the text of raw HTML is not autolinked, the final newline does not reach the HTML stage, and `<video>` is kept in the view with its fallback content drawn (see the surface table below). Soft breaks, heading slugs and frontmatter are their own options. |
| `listNesting` | `MarkdownListNesting` | `MarkdownListNesting.asWritten` (`github` in `.github()` and `.githubComment()`) | How a list nested inside lists is drawn. Under `asWritten` every list nests where it is written. Under `github` a bullet list inside ten bullet lists, or an ordered list inside ten ordered lists, is drawn as GitHub draws it: when its parent is a list item, its items join the list that holds that item, right after it, taking that list's kind and numbering while preserving their source tightness via `ListItemNode.tight`, and a later block of that item joins the last of them; an over-deep list whose parent is not an item (a block quote, an alert, a disclosure, the top level) stays in place and holds the items of the lists below it. Bullet and ordered lists count separately; block quotes, alerts and disclosures do not reset the count; a footnote definition counts as one ordered list. The rule applies to the AST and to the HTML export written from it. Lists from raw HTML under `resolveHtml` count with Markdown lists, in the parsed tree and in the HTML export. Nesting past `maxNestingDepth` reads as text under either rule. A change routes `IncrementalMarkdownParser` to a full reparse. |
| `sanitizeHtml` | `bool` | `false` | Strips dangerous raw HTML elements, `on*` event attributes, `srcdoc`, unsafe CSS styles, and disallowed URI attributes. |
| `sanitizeUrls` | `bool` | `true` | Validates link destinations against `urlPolicy` and image/`<picture>` destinations against `effectiveImageUrlPolicy`. |
| `collapseNestedStrong` | `bool` | `false` | Collapses nested `<strong>` tags during HTML rendering to match `cmark 0.29` output. |
| `maxInputLength` | `int` (getter) | `500000` | Optional override merged into `effectiveBudgets.maxInputLength`. |
| `maxNestingDepth` | `int` (getter) | `64` | Optional override merged into `effectiveBudgets.maxNestingDepth`. |
| `budgets` | `MarkdownBudgets` | `const MarkdownBudgets()` | Full resource and complexity limit bundle (`effectiveBudgets` merges top-level overrides). |
| `urlPolicy` | `MarkdownUrlPolicy` | `const MarkdownUrlPolicy.strict()` | Scheme and host validation policy applied to links (and images when `imageUrlPolicy` is `null`) when `sanitizeUrls` is `true` (`.commonMark()` and `.gfm()` default to `const MarkdownUrlPolicy()`). |
| `imageUrlPolicy` | `MarkdownUrlPolicy?` | `null` | Optional image-specific validation policy applied across inline/reference/HTML images, `<picture>` `<img src>` and per-candidate `<source srcset>` entries, `remoteImageAddresses`, and `HtmlRenderer`; falls back to `urlPolicy` via `effectiveImageUrlPolicy` when `null`. |
| `headingSlugStyle` | `MarkdownSlugStyle` | `MarkdownSlugStyle.engine` | Heading anchor slug normalization rule (`engine` default or `github` matching GitHub `TableOfContentsFilter`). |
| `footnoteLabelMatching` | `MarkdownFootnoteLabelMatching` | `MarkdownFootnoteLabelMatching.exact` | Footnote citation-to-definition label comparison rule (`exact` case-sensitive code-unit matching or `normalized` CommonMark link-label normalization). |
| `mathSyntax` | `MarkdownMathSyntax` | `MarkdownMathSyntax.engine` | Delimiter and fence syntax used when `math` is enabled (`engine`, `github` or `both`; see [Math Syntaxes](#math-syntaxes)). |
| `alertPlacement` | `MarkdownAlertPlacement` | `MarkdownAlertPlacement.anyDepth` | Container depth at which `alerts` are extracted (`anyDepth`, or `topLevel` for top-level blockquotes only). |
| `scriptRule` | `MarkdownScriptRule` | `MarkdownScriptRule.tight` (in every constructor) | Whitespace rule for single-tilde spans when `subscript` is enabled and caret spans when `superscript` is enabled: `tight`, so a span whose decoded content holds whitespace or a line break is not a script (a tilde span is strikethrough, or literal with `gfmStrikethrough` off; a caret span is literal), or `any`, chosen through the constructor or `copyWith`, so every matched span is a script. |
| `softBreakAsHardBreak` | `bool` | `false` | Renders soft line breaks as hard line breaks (`<br />` in HTML, `\n` in rendered text and Flutter views). |

Which HTML traits each `MarkdownGithubSurface` selects when `resolveHtml` is `true`:

| Trait | `fileView` (`.github()`, default) | `comment` (`.githubComment()`) |
| :--- | :--- | :--- |
| Autolinks in raw-HTML text (with `gfmAutolinks`) | Linked, matched in escaped form | Not linked |
| Final newline of rendered Markdown fed to the HTML stage | Fed | Not fed |
| `<video>` | Removed from the view with its content | Kept in the view with `src` and `controls` (`src` validated against the URL policy); its fallback content drawn as ordinary content |

The HTML export follows the `<video>` row: under `fileView` it writes no `<video>` and none of its content, and under `comment` it writes the element, `src` through the URL policy, with its fallback content inside it.

### Math Syntaxes

Which forms each `MarkdownMathSyntax` reads when `math` is enabled:

| Form | `engine` (default) | `github` | `both` |
| :--- | :--- | :--- | :--- |
| inline `$...$` | tight on both sides, no digit after the closer, decided during the scan | tight on the opening side, not after or before a word character, never across a link, code span or HTML tag | as `github` |
| inline `$$...$$` | literal | math | math |
| `` $`...`$ `` | math whose LaTeX keeps the backticks | math (the code span's text) | as `github` |
| inline `\(...\)` | math, content opaque | literal `(...)` | math, closing where `engine` closes it, literal when a math span, link, image, code span, raw HTML tag, `<kbd>`, `<picture>`, footnote reference or open `<a>` lies between or around |
| display `$$` lines | math block | math block | math block |
| display `\[` ... `\]` lines | math block | literal `[...]` paragraph | math block |
| ```` ```math ```` / `~~~math` fence | code block | math block | math block |

Under `both`, GitHub's reading wins where the forms overlap: `\(a $b\) c$` reads `(a ` and then math `b\) c`, as `github` does.

---

## 3. Security and Resource Budgets

### `MarkdownBudgets`

Configure deterministic limits on untrusted Markdown inputs via `MarkdownBudgets` (with `copyWith(...)`):

| Field | Default Constant | Default Value | Protected Resource |
| :--- | :--- | ---: | :--- |
| `maxInputLength` | `defaultMaxInputLength` | `500000` | Maximum input UTF-16 code units accepted per parse call. |
| `maxNestingDepth` | `defaultMaxNestingDepth` | `64` | Maximum nested container and inline depth. |
| `maxBlocks` | `defaultMaxBlocks` | `50000` | Maximum AST block nodes emitted per document. Past it the document is the parse of the source before the first line the parser refuses, and `MarkdownDocument.omittedRest` spans the rest. |
| `maxTableColumns` | `defaultMaxTableColumns` | `128` | Maximum columns per GFM pipe table. |
| `maxTableRows` | `defaultMaxTableRows` | `10000` | Maximum body rows per GFM pipe table. |
| `maxHtmlBytes` | `defaultMaxHtmlBytes` | `250000` | Cumulative raw HTML emission budget before escaping remaining HTML. |
| `maxTokens` | `defaultMaxTokens` | `500000` | Maximum inline scanner and delimiter-stack work units per document. |
| `maxOutputBytes` | `defaultMaxOutputBytes` | `4194304` | Maximum cumulative rendered HTML output and reference/abbreviation expansion budget. Past it the export closes every open element and ends with the omission marker. |
| `maxHtmlBlockDepth` | `defaultMaxHtmlBlockDepth` | `32` | Maximum nesting depth of the open HTML elements that are not phrasing content; the elements built for Markdown containers do not count, so 32 nested `<div>` elements nest under the default. Past it, or past `maxHtmlInlineDepth`, an element in an HTML block is not created: its text joins the deepest open element, no tag text is drawn, and the HTML export keeps its tags. |
| `maxHtmlTableRows` | `defaultMaxHtmlTableRows` | `1000` | Maximum total rows emitted for a single HTML `<table>`; the rows past it are left out and counted in `TableNode.omittedRowCount`. |
| `maxHtmlTableColumns` | `defaultMaxHtmlTableColumns` | `64` | Maximum grid columns emitted for a single HTML `<table>`; the columns past it are left out and counted in `TableNode.omittedColumnCount`. |
| `maxHtmlColspan` | `defaultMaxHtmlColspan` | `16` | Maximum `colspan` expansion permitted on a single HTML `<td>` or `<th>`. |
| `maxHtmlListItems` | `defaultMaxHtmlListItems` | `1000` | Maximum `<li>` items emitted when resolving an HTML block fragment; the items past it are left out and counted in `ListNode.omittedItemCount` on the list that holds them. |
| `maxHtmlBlocks` | `defaultMaxHtmlBlocks` | `1000` | Maximum block AST nodes emitted when resolving an HTML block fragment. The conversion stops at the first block it refuses, keeping every container already open and everything converted before it (`HtmlBlockNode.resolvedRestOmitted`). |
| `maxHtmlInlines` | `defaultMaxHtmlInlines` | `4000` | Maximum inline AST nodes emitted when resolving an HTML block fragment. The conversion stops at the first inline it refuses, as under `maxHtmlBlocks`. |
| `maxHtmlInlineDepth` | `defaultMaxHtmlInlineDepth` | `64` | Maximum nesting depth of the open phrasing elements (`<a>`, `<kbd>` and the phrasing elements `htmlTagSet` keeps, such as `<b>`, `<sub>`, `<span>` and, under `MarkdownHtmlTagSet.engine`, `<mark>`) that raw tags open in an HTML block, and in a paragraph, heading or table cell under `resolveHtml`; the elements built for Markdown inline nodes do not count. An opening tag past it creates no element: its text joins the deepest open element, no tag text is drawn, and the HTML export keeps its tags. |

A frontmatter block keeps its first 1,024 entries; `MarkdownFrontmatter.omittedEntryCount` counts the entries past them.

### Omitted Content

A limit that leaves content out records what it left out on the node it cut. `MarkdownBlockNode.omissions` lists those records, `MarkdownOmission` values, in drawing order, and `MarkdownDocument.omittedRest` holds the rest of a document `maxBlocks` cut. Omissions are facts on nodes, never AST nodes, so none has a span.

| `MarkdownOmissionKind` | Limit | Counted | Reported on | Default notice |
| :--- | :--- | :--- | :--- | :--- |
| `htmlTableRows` | `maxHtmlTableRows` | rows | `TableNode` (`omittedRowCount`) | `… 2 more rows omitted` |
| `htmlTableColumns` | `maxHtmlTableColumns` | grid columns | `TableNode` (`omittedColumnCount`) | `… 1 more column omitted` |
| `htmlListItems` | `maxHtmlListItems` | `<li>` elements | `ListNode` (`omittedItemCount`) | `… 1 more item omitted` |
| `htmlBlockRest` | `maxHtmlBlocks`, `maxHtmlInlines` | no | `HtmlBlockNode` (`resolvedRestOmitted`), and under `resolveHtml` the last block converted before the stop | `… the rest of this HTML block is omitted` |
| `frontmatterEntries` | the 1,024-entry frontmatter budget | entries | `FrontmatterNode` (`omittedEntryCount`) | `… 1 more frontmatter entry omitted` |
| `documentRest` | `maxBlocks`, and `maxOutputBytes` in the export | no | `MarkdownDocument.omittedRest` | `… the rest of the document is omitted` |

Each output carries a notice exactly where that output lacks content:

* `toPlainText(style: MarkdownTextStyle.rendered)` writes each notice as its own paragraph where the content is missing: a table's notices after its text (rows, then columns), a list's after its last item, an HTML block's rest after its kept blocks, written once, the entries notice after the frontmatter when `showFrontmatter` is `true`, and the document notice last. It reads an HTML block's notices from the fragment it draws, so it parses no fragment it would not draw and keeps none.
* `toPlainText(style: MarkdownTextStyle.source)` writes HTML blocks as written and leaves frontmatter out, so its one notice is the document notice, last.
* `toHtml()` and `HtmlRenderer` write one marker, `<p class="markdown-omitted">` holding the escaped notice, after the last block and the footnote section, when `maxBlocks` left the rest of the document out or `maxOutputBytes` cut the export; the empty source renders `''`. The export writes raw HTML in full, so the HTML budgets and the frontmatter budget leave nothing out of it and add no marker.
* `renderedTextOf`, and find and selection, which read it, hold no notice: a notice has no source position and no inline node.

The views (`MarkdownView`, `MarkdownView.streaming` and `SliverMarkdownDocument`) draw each block notice after the content that reports it: a table's notices below the table, rows then columns, outside its horizontal scroll; a list's after its last item, inset to where the items' content starts; the frontmatter's below the card or the `frontmatterBuilder` widget. The notice of the rest of an HTML block follows the kept blocks of the HTML block or run it belongs to, inside any container that holds it, and is drawn once whichever node carries it; a block that reports an omission is never visually empty, so its notice takes a block's place even when nothing else of the block draws. A notice is not selectable or findable, so a drag copies none and find matches none, while Select All under `copyTextStyle: MarkdownTextStyle.rendered` copies the notices that `toPlainText(style: MarkdownTextStyle.rendered)` writes. It is announced by `description`, without the ellipsis, holds no link, takes no focus, and is drawn left to right at the start edge of its block's direction, with the theme's `blockSpacing` above it unless its block draws nothing above it. `MarkdownBuilderDelegates.omissionBuilder` draws a host widget in place of each default notice, called once per notice in drawing order; the engine keeps that widget out of selection too.

`MarkdownOmissionText` (`String Function(MarkdownOmission omission)`) words the notices in place of `MarkdownOmission.notice`: pass it as `omissionText` to `MarkdownDocument.toPlainText`, `MarkdownEngine.toPlainText` and `MarkdownHtmlRenderOptions`. Words that are an empty string leave that notice out of every output: plain text writes no paragraph for it and the export writes no marker. A `switch` over `MarkdownOmissionKind` should keep a default arm, since a kind added later would break an exhaustive one.

```dart
final MarkdownDocument doc = const MarkdownEngine().parse(
  source,
  options: const MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: 100)),
);
final String text = doc.toPlainText(
  style: MarkdownTextStyle.rendered,
  omissionText: (MarkdownOmission o) => '[${o.description}]',
);
final String html = doc.toHtml(
  render: MarkdownHtmlRenderOptions(
    omissionText: (MarkdownOmission o) => o.description,
  ),
);
```

### `MarkdownUrlPolicy` & `isRemoteImageAddress`

`MarkdownUrlPolicy` and `isRemoteImageAddress` share one destination normaliser that strips ASCII/Unicode control, whitespace, and zero-width characters without unwrapping literal `<...>` angle brackets before evaluating schemes, backslashes (`/\`, `\/`, `\\`), and authority userinfo. Use `MarkdownOptions.imageUrlPolicy` when image sources (including per-candidate `<picture>` `<source srcset>` entries) require distinct scheme, `data:`, or local Windows drive-letter rules from hyperlinks, and use `isRemoteImageAddress` to classify whether an image destination targets a remote or external URI. The Flutter views gate rendered images with `MarkdownBuilderDelegates.resolveImageUrlPolicy`: `delegates.imageUrlPolicy`, then `delegates.urlPolicy`, then `MarkdownOptions.imageUrlPolicy`, then `MarkdownOptions.urlPolicy`.

| Member | Type / Signature | Default & Behavior |
| :--- | :--- | :--- |
| `MarkdownUrlPolicy(...)` | `const MarkdownUrlPolicy({...})` | Blocklist constructor rejecting `blockedSchemes`, protocol-relative `//`, and userinfo `@` by default. |
| `MarkdownUrlPolicy.strict(...)` | `const MarkdownUrlPolicy.strict({...})` | Strict allowlist constructor permitting `defaultStrictSchemes` (`http`, `https`, `mailto`), plus relative/fragment URLs when enabled. |
| `blockedSchemes` | `Set<String>` | `defaultBlockedSchemes` (`{'javascript', 'vbscript', 'data'}`). |
| `allowedSchemes` | `Set<String>?` | `null` (`defaultStrictSchemes` in `.strict()`, overriding `blockedSchemes` as a strict allowlist). |
| `allowedHosts` | `Set<String>?` | `null` (when non-null, restricts authority hosts case-insensitively after stripping ports and IPv6 brackets). |
| `allowRelative` | `bool` | `true` — permits scheme-less relative paths and empty destinations. |
| `allowFragments` | `bool` | `true` — permits `#section` fragment links. |
| `allowSafeImageDataUrls` | `bool` | `false` — allows base64 `data:image/(png|jpeg|jpg|gif|webp)` URIs while keeping SVG and HTML `data:` URIs blocked. |
| `allowProtocolRelative` | `bool` | `false` — controls whether protocol-relative and UNC authority URLs (`//host/path`, `\\server\share`) are accepted. |
| `allowUserInfo` | `bool` | `false` — controls whether authority userinfo (`user:pass@host`) is accepted. |
| `allowDriveLetterPaths` | `bool` | `false` — preserves standard scheme/backslash evaluation when `false`, and when `true` admits local Windows drive-letter paths (`[A-Za-z]:/` and `[A-Za-z]:\` with a single separator, excluding `x://host` and `c:/\host` authority URIs). |
| `isAllowed` | `bool isAllowed(String url)` | Returns `true` if `url` satisfies the policy after stripping control, whitespace, and zero-width characters. |
| `sanitize` | `String sanitize(String url, {String fallback = ''})` | Returns `url` if allowed, otherwise returns `fallback`. |
| `isRemoteImageAddress` | `bool isRemoteImageAddress(String address)` | Top-level predicate returning `true` for external non-`data:` URI schemes (`http:`, `https:`, `ftp:`, `smb:`, `file:`, single-letter authority URIs such as `x://host`, etc.) and authority prefixes (`//`, `\\`, `/\`, `\/`), and `false` for `data:`, `#fragment`, relative paths, and local Windows drive-letter paths (`[A-Za-z]:/` and `[A-Za-z]:\` with a single separator). |

```dart
import 'package:markdown_engine/markdown_engine.dart';

const MarkdownOptions strictUserContent = MarkdownOptions.gfm(
  sanitizeHtml: true,
  sanitizeUrls: true,
  urlPolicy: MarkdownUrlPolicy(
    allowedSchemes: <String>{'https', 'mailto'},
    allowRelative: false,
    allowFragments: true,
  ),
  budgets: MarkdownBudgets(
    maxInputLength: 100000,
    maxNestingDepth: 32,
  ),
);
```

---

## 4. Incremental Editing and Streaming APIs

### `IncrementalMarkdownParser`, `MarkdownReparsePlan`, `MarkdownTextEdit`, `IncrementalParseResult` & `reconcileBlockIds`

Route live editor edits between synchronous convergence-based updates and background full reparses while reusing unchanged top-level AST blocks and metadata (preserving stable `blockId` and `contentIdentity` values):

| Symbol | Signature / Members | Behavior |
| :--- | :--- | :--- |
| `IncrementalMarkdownParser` | `const IncrementalMarkdownParser({MarkdownEngine engine = const MarkdownEngine()})` | Stateless incremental parser wrapping a `MarkdownEngine`. |
| `plan` | `MarkdownReparsePlan plan(MarkdownDocument? previous, String newSource, {MarkdownTextEdit? edit, MarkdownOptions? options})` | Estimates in `O(log B)` from block-parser-recorded resumable boundaries whether an update is bounded (`MarkdownReparsePlan.incremental`) or warrants an isolate full parse (`MarkdownReparsePlan.full`) without running block or inline parsing. Answers `incremental` when `previous` has matching `options`, recorded resumable boundaries, and `previous.footnotes.isEmpty`, stays within `MarkdownBudgets`, and the edit lies between enclosing resumable boundaries (advancing past any boundary not preceded by a blank line in `newSource`, or reaching end-of-document from a non-zero prefix boundary) spanning at most `4096` normalized UTF-16 code units with at least one reusable block outside the window and no `[...]:` definition sequence in either window (keeping documents with link reference definitions or abbreviations `incremental` on prose edits); answers `full` otherwise. `parseIncremental` produces an exact full-parity `MarkdownDocument` for every `plan` answer. |
| `MarkdownReparsePlan` | `incremental`, `full` | Cost-estimate routing enum returned by `IncrementalMarkdownParser.plan` so callers can execute `incremental` updates synchronously or dispatch `full` parses to a background isolate. |
| `MarkdownTextEdit` | `const MarkdownTextEdit({required int startOffset, required int oldEndOffset, required int newEndOffset})`, `const MarkdownTextEdit.lengths({required int startOffset, int deletedLength = 0, int insertedLength = 0})`, `deletedLength`, `insertedLength`, `delta`, `isNoOp` | Immutable half-open UTF-16 edit descriptor accepted by `plan` and `parseIncremental` (mapped in `O(1)` on LF inputs and `O(log CRs)` on CRLF inputs). |
| `parseIncremental` | `IncrementalParseResult parseIncremental(String newSource, {MarkdownDocument? previousDocument, IncrementalParseResult? previousResult, MarkdownTextEdit? edit, int? editStartOffset, int? editOldEndOffset, int? editNewEndOffset, MarkdownOptions? options})` | Resumes at the last block-parser-recorded idle boundary at or before the edit, reparses forward until an idle boundary in the updated parse aligns (after the edit shift) with a recorded idle boundary of the prior document (or completes to end-of-document when unclosed constructs extend to EOF), resolves the dirty window against `previousDocument.linkDefinitions` and `previousDocument.abbreviations` while shifting suffix `MarkdownLinkDefinition.span` entries, reconciles multi-block and `ListNode` dirty windows, gives a single edited block of the same type its previous `blockId` with a new `contentIdentity`, splices unchanged prefix and suffix blocks and resumable boundary segments, maintains `outline`, heading `slug`s, `remoteImageAddresses`, and `undefinedFootnoteReferences` incrementally through the shared AST walkers and offset-shifted splicing while keeping unresolved metadata deferred, and falls back to a window-aware full parse that carries outside-window `blockId` and `contentIdentity` values at parse time and reconciles inside-window blocks and footnotes (or runs `MarkdownEngine.parse` + `reconcileBlockIds` when options change or recorded boundaries are absent) when footnotes are present, either dirty window touches or introduces a definition, or document-wide `MarkdownBudgets` limits are reached (judged in `O(1)` from exact per-document totals of blocks, inline tokens, and expanded reference/abbreviation bytes, kept exact across edits by per-boundary records of the totals before each boundary). |
| `IncrementalParseResult` | `document`, `reusedBlockCount`, `reparsedBlockCount` | Immutable result pairing the updated `MarkdownDocument` with block reuse counts. |
| `reconcileBlockIds` | `MarkdownDocument reconcileBlockIds(MarkdownDocument previous, MarkdownDocument next)` | Matches top-level `MarkdownBlockNode`s, `ListItemNode`s, item children, and `FootnoteDefinitionNode`s in linear time by prefix, suffix, and cursor-indexed `contentHash` buckets; pairs a changed block of the same type that fills a one-to-one gap between matched neighbours (or the window's edge) with its counterpart across top-level blocks, the children of block quotes, alerts, `<details>`, aligned blocks, figures, list items, and footnote definitions, the items of a list, and footnote definitions in the footnote section (a paired `DefinitionListNode` allocates fresh IDs for its definition-body blocks, and a paired `HtmlBlockNode` rewrites its pre-resolved child IDs by index), keeping its `blockId` with its new `contentIdentity` (the same rule `parseIncremental` applies to an edited block); pairs modified lists on shared items before any list or item pairs by position, so an unchanged item moved to another list keeps its ids and a list sharing no item keeps the id of its positional counterpart; pairs other modified items or footnotes only when at least half of their child blocks match by `contentHash`, reserves all preserved IDs (including uncited `footnotes`) before allocating fresh `inc<gen>-<n>` IDs for unmatched nodes, and keeps unresolved `outline` and `remoteImageAddresses` deferred. |

```dart
import 'package:markdown_engine/markdown_engine.dart';

void editDocument() {
  const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
    engine: MarkdownEngine(defaultOptions: MarkdownOptions.gfm()),
  );

  final IncrementalParseResult v1 = parser.parseIncremental(
    '# Guide\n\nFirst paragraph.\n\nSecond paragraph.\n',
  );
  const String nextSource =
      '# Guide\n\nUpdated paragraph.\n\nSecond paragraph.\n';
  const MarkdownTextEdit edit = MarkdownTextEdit(
    startOffset: 9,
    oldEndOffset: 25,
    newEndOffset: 27,
  );
  assert(
    parser.plan(v1.document, nextSource, edit: edit) ==
        MarkdownReparsePlan.incremental,
  );
  final IncrementalParseResult v2 = parser.parseIncremental(
    nextSource,
    previousResult: v1,
    edit: edit,
  );
  assert(v2.reusedBlockCount == 2 && v2.reparsedBlockCount == 1);
}
```

### `StreamingMarkdownController`

Accumulate chunked token streams while freezing settled prefix blocks and reparsing only the active trailing slice:

| Member | Type / Signature | Behavior |
| :--- | :--- | :--- |
| Constructor | `StreamingMarkdownController({MarkdownEngine engine = const MarkdownEngine(), MarkdownOptions? options})` | Initializes an empty streaming session. |
| `append` | `MarkdownDocument append(String chunk)` | Enforces `maxInputLength`, updates active tail blocks via fast paths where eligible, advances settled prefix blocks across closed non-blank boundaries and group blank lines while freezing completed leading items of an active top-level list, notifies listeners, and returns the updated `MarkdownDocument`. A stream holding link, footnote or abbreviation definitions settles blocks as any other stream does and parses only its tail and the settled blocks a definition change reaches; each document it publishes equals `MarkdownEngine.parse` of the buffer. Frozen leading `ListItemNode`s of an active top-level `ListNode` keep their object identity across appends while that list stays active, are not part of `settledPrefixBlockCount` (their parent list remains in `activeBlocks` until it settles), and may be replaced without a separate `0`-count signal on any discard route — including a link, footnote, or abbreviation definition that arrives in a later append — so consumers detect replaced items by object identity (`identical`). Budgets count across the whole document as in a full parse: once the buffer reaches `maxBlocks` at a terminated line the blocks stop growing while `source` follows the buffer and every append still publishes and notifies, and inline markup past `maxTokens` is literal text. A frontmatter opener that closes after blocks settled, after leading list items froze, or after such a stop restarts the stream at the document start when the closer's line ends. While the buffer ends on an unterminated line that closes the opener, as a full parse reads it, the published document is `MarkdownEngine.parse(buffer)`, run when the document is first read, with a `settledPrefixBlockCount` of `0`; the stream keeps parsing the line as text, so the text that makes it no closer publishes the kept blocks as settled again without a parse of the buffer. A restart that discards published settled blocks, like the first `append` after `finish()` when it drops blocks `finish()` settled, notifies twice when blocks settle again in the same call, first with a count of `0` (see `settledPrefixBlockCount`); a restart that discards no published settled block, as after a stop or frozen list items with nothing settled, or that leaves nothing settled notifies once. |
| `replaceText` | `MarkdownDocument replaceText(String fullText)` | Replaces buffered text while preserving unchanged settled prefix blocks and reparsing any trailing settled list, indented code block, or open-ended block settled without a blank line after it (along with any preceding blocks settled with it as an atomic group), then notifies listeners; when it drops published settled blocks (a trailing reopenable block it parses again included) it notifies twice (see `settledPrefixBlockCount`). |
| `finish` | `MarkdownDocument finish()` | Finalizes the stream with exact parity against `MarkdownEngine.parse(buffer)` (HTML, plain text, outline, `undefinedFootnoteReferences`, top-level spans, frontmatter, `source`, and definition counts, for every lifecycle, line-ending style and budget) and notifies listeners. A closer-looking unterminated last line closes a frontmatter opener as in a full parse. Definitions do not change its route: a stream that settled blocks or froze list items parses only its final tail. A repeated `finish()` discards and reissues the settled blocks and notifies twice (see `settledPrefixBlockCount`). |
| `reset` | `void reset()` | Clears buffered text, settled blocks, and active blocks back to an empty state and notifies listeners. |
| `addListener` / `removeListener` / `dispose` | `void addListener(void Function() listener)` | Synchronous pure-Dart push listener registration invoked on `append`, `replaceText`, `finish`, and `reset`. |
| `settledPrefixBlockCount` | `int get` | Exact prefix length of `currentDocument.blocks` whose frozen objects stay identical across active tail chunks until the controller discards them (equals `currentDocument.blocks.length` after `finish()`). Discards happen only on `reset()`, `replaceText()`, the first `append()` after `finish()`, a repeated `finish()`, a link, footnote or abbreviation definition that arrives later and changes what a settled block read (see below), and a frontmatter opener that closes after blocks settled, after leading list items froze, or after a block-budget stop, as a terminated closer line or as the unterminated last line, while the buffer ends on it. Every discard of published settled blocks, a truncation at the end that the same call parses again included, is first published as its own notification with a count of `0`, during which `settledBlockCount` is `0`, `settledBlocks` is empty and `activeBlocks` holds every block; listeners are then notified again with the real count, and block IDs are reissued. A call whose one notification already carries a count of `0` (`reset()`, and a discard that leaves nothing settled) notifies once, and so does a call that discards no published settled block. A consumer with per-index caches of settled blocks resets them on every notification whose count is `0` or smaller than its cached count, before any other early exit. A definition that changes what a settled block read resolves the settled run holding it again, and so does a footnote citation whose number or occurrence such a change moved, or a heading whose slug such a change moved: a run whose output is unchanged keeps its blocks and announces nothing; a run whose blocks keep their kinds and spans is replaced in place, its blocks keeping their IDs, nested ones included, and that replacement of a published block is announced through the same pair of notifications; any other run is parsed again, and so are the blocks from the first one a change of a run's budget use can change on: after a rise, the first whose total reaches a limit; after a fall, the first that refused an expansion or stopped on tokens. Frozen leading `ListItemNode`s inside an active top-level `ListNode` keep their identity across appends while that list stays active, are not part of `settledPrefixBlockCount`, and may be replaced without a separate signal on any discard route (including a definition that arrives later); consumers detect replaced items by identity (`identical`). |
| State getters | `effectiveOptions`, `buffer`, `currentDocument`, `document`, `settledBlocks`, `activeBlocks`, `settledBlockCount`, `isFinished`, `html` | Inspect current stream state, blocks, and rendered HTML without triggering redundant parses. |

```dart
import 'package:markdown_engine/markdown_engine.dart';

MarkdownDocument consumeStream(Iterable<String> chunks) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: const MarkdownOptions.gfm(),
  );
  for (final String chunk in chunks) {
    final MarkdownDocument partial = controller.append(chunk);
    assert(partial.blocks.length >= controller.settledBlockCount);
  }
  return controller.finish();
}
```

---

## 5. Sealed AST Reference and Supporting Types

### Supporting Metadata & Value Types

| Type | Key Members | Role |
| :--- | :--- | :--- |
| `MarkdownDocumentFacet` | `outline`, `remoteImageAddresses`, `headingSlugs`, `undefinedFootnoteReferences` | Names a lazy or derived `MarkdownDocument` facet for `MarkdownDocument.resolveFacets` and `MarkdownDocumentReader.resolveInBackground`. |
| `SourceSpan` | `startOffset`, `endOffset`, `startLine`, `endLine`, `length`, `shift(offsetDelta, lineDelta)`, `SourceSpan.zero` | UTF-16 offset range and 1-based line numbers attached to every block and inline node. `span` values, `==`, and `hashCode` match `0.2.1` except when a leading `U+FEFF` byte-order mark at offset `0` is skipped, where all offsets count that mark and a first block on line `1` starts at offset `1`: a block's span covers its source lines (the sub-blocks of an alert can carry its span; a table cell spans its own source on its row's line, and its inlines follow the exact-source rule and take that line), and any other inline node's span is its block's start offset plus the node's position in the block's parsed inline text, over the block's lines, so it is exact only where that text is the unmodified source run from the block's start (no indentation, container prefixes, consumed definitions, or escapes removed before it). `blockPathAtLine` and `lineOf` answer from these spans at line level. `shift` returns `SourceSpan.zero`, the span of a synthetic node such as a GFM extended autolink's text, and any span equal to it, unchanged, so a synthetic inline in a block an incremental edit shifts keeps the span a fresh parse gives it. A node in `HtmlBlockNode.resolvedBlocks` spans the source of its element or text under either `resolveHtml` value, an inline node on the lines of the converted block that holds it (a `<summary>`'s on its details block's, a `<figcaption>`'s on its figure's, a `<dt>`'s on its definition group's) and a table cell's inline node on its cell's lines, resolved at parse time or lazily on first read, and rendered text, which resolves a block the parse left unresolved for its own call, gives it the same span; rendered text maps a leaf whose span is `SourceSpan.zero` to no source position. |
| `AlertKind` | `note`, `tip`, `important`, `warning`, `caution` | Severity category for GitHub-style `AlertNode` blocks. |
| `TableAlignment` | `none`, `left`, `center`, `right` | Column and container horizontal alignment for `TableNode`, `TableCellNode`, and `AlignedBlockNode`. |
| `TableCellNode` | `children`, `blocks`, `alignment`, `colspan`, `rowspan`, `span`, `toPlainText()`, `shiftSpan(...)` | Single header or body cell inside a `TableNode`, carrying its column span (`colspan`, defaulting to `1`), row span (`rowspan`, defaulting to `1`, with HTML `rowspan="0"` resolved to the end of its row group), and optional block children (`blocks`, `const []` for inline cells; populated on HTML block cells, and under `resolveHtml` on GFM pipe-table cells whose raw HTML holds a block element, alongside the inline projection in `children`; the text beside the block in such a GFM cell is an anonymous paragraph), parsed after stripping leading and trailing spaces (`U+0020`) and tabs (`U+0009`) on piped and pipeless cell slices (unescaped and `\|`-escaped). Parser-produced `TableNode` rows are rectangular and pad covered `colspan`/`rowspan` slots with empty filler `TableCellNode()` slots; `HtmlRenderer`, `toPlainText`, `renderedTextOf`, and Flutter views share one walker that skips covered empty filler slots while still visiting non-empty, aligned, or spanning sibling cells in manually constructed unpadded rows. |
| `DefinitionGroup` | `term`, `definitions`, `span`, `toPlainText()`, `shiftSpan(...)` | Term (`<dt>`) and block definition list (`<dd>`) entry inside a `DefinitionListNode`. |
| `MarkdownTextStyle` | `source`, `rendered` | Selects default source-oriented plain text or the text the view draws (runs of spaces, tabs, line feeds, and carriage returns collapsed to one space across inline elements and removed inline HTML; spaces dropped at a line's start and before a break; `U+000C` form feeds and non-breaking spaces kept; code spans, raw `<code>`, and raw `<tt>` under `resolveHtml` kept with everything inside them, inherited into nested containers; `<kbd>` below nesting depth `2` trimming its own leading and trailing collapsible spaces; a block-final `<br>` adding no line feed; alert titles, the `“`/`”` marks a raw `<q>` draws, and the fallback `Details` summary label included; list/task/footnote-ordinal/`<hr>` markers omitted; frontmatter controlled by `showFrontmatter`; footnote back-link arrows kept) on `MarkdownEngine.toPlainText` and `MarkdownDocument.toPlainText`. Under every option set, `.rendered` walks `HtmlBlockNode`'s resolved fragment and table captions (reusing an attached or memoized fragment or resolving an unresolved block for the call and keeping nothing, falling back to entity-decoded plain text when the fragment has no blocks); `AnchorInlineNode` walks `children` under `resolveHtml: true` and is empty under `resolveHtml: false`. A raw style, quote or code tag is scoped to its sibling list, which is the inline children of one emphasis, link or block, or the content of one raw `<sub>`, `<sup>` or `<abbr>` pair: a closing tag closes only a tag opened in the same list, and under `resolveHtml: false` a raw tag left open closes at the end of its list, the latest opened first, where a `<q>` draws its closing mark, so `*<q>hello*</q>` gives `“hello”`, `a <q>b` gives `a “b”` and `<sub>a<q>x</sub>y</q>z` gives `a“x”yz`, as the views draw them; under `resolveHtml` the parser balances the raw tags of each list. |
| `MarkdownRenderedText` | `text`, `blockSpan`, `spans`, `length`, `isEmpty`, `spanAt(offset)`, `inlineAt(offset)`, `inlinesInRange(start, end)` | AST-derived `.rendered` block text (matching the drawn-text collapsing, inherited raw `<code>`/`<tt>` preservation, block-final `<br>`, and `<details>` summary rules of `MarkdownTextStyle.rendered`) paired with non-overlapping UTF-16 spans that partition it, each naming the leaf inline node that produced it, or none for block literals, alert titles, footnote back-link arrows, the marks a raw `<q>` draws, HTML-block fallback plain text, the fallback `<details>` summary label, and separators; under every option set, `HtmlBlockNode` walks its resolved inner blocks and captions (resolving an unresolved block for the call and keeping nothing), and `AnchorInlineNode` walks `children` under `resolveHtml: true`. `spanAt` and `inlineAt` binary-search the spans, and `inlinesInRange` returns the distinct inline nodes overlapping a range. |
| `MarkdownRenderedSpan` | `renderedStart`, `renderedEnd`, `renderedLength`, `inline` | Contiguous slice of `MarkdownRenderedText.text` and the leaf `MarkdownInlineNode` that produced it (when one did), whose `span` is its parse-time span in document coordinates, or the span given to a node built through a public constructor (`SourceSpan.zero` by default, which maps to no source position). |
| `MarkdownFrontmatter` | `format` (`'yaml'` / `'toml'`), `raw`, `entries`, `operator [](String key)`, `maxStructuredDepth` (`16`) | Parsed structured document frontmatter exposed on `MarkdownDocument.frontmatter` and `FrontmatterNode`. Every YAML frontmatter block parses through one validated structured parser supporting flat and nested unmodifiable `Map<String, Object?>` mappings, block and compact nested sequences, validated single-line flow sequences, inline `#` comment stripping, quoted key/scalar unescaping, and literal (`|`, `|-`, `|+`) or folded (`>`, `>-`, `>+`) block scalars up to `maxStructuredDepth` (`16`) levels and `1024` total entries; malformed or unsupported YAML constructs (anchors/aliases, explicit tags, complex keys, flow mappings, unclosed multi-line flow sequences, unsupported escapes, reserved `@`/`` ` ``/`%` indicators, tab indentation, inconsistent dedent) or deeper nesting return empty `entries` so Flutter frontmatter cards display `raw.trim()` in monospace. Plain YAML scalars follow the YAML 1.2 core schema (`null`/`Null`/`NULL`/`~`, `true`/`True`/`TRUE`/`false`/`False`/`FALSE`, signed decimal, unsigned `0o` octal and `0x` hexadecimal integers, and core floats), keeping only finite floats as `double` and integers within ±(2^53−1) as `int` while preserving non-finite floats and larger integers as source text on every platform. Every TOML (`+++`) frontmatter block parses under the TOML v1.0.0 grammar into unmodifiable nested `Map<String, Object?>` tables and `List<Object?>` arrays in source order: bare, quoted, and dotted keys, `[table]` headers, `[[array]]` arrays of tables, `{ ... }` inline tables, multi-line arrays, basic/literal and `"""`/`'''` multi-line strings with TOML escapes, `#` comments, `true`/`false`, signed 64-bit decimal and unsigned `0x`/`0o`/`0b` integers, floats (`inf` and `nan` kept as source text alongside overflowing floats and integers outside ±(2^53−1)), and RFC 3339 date-times kept as source text; invalid TOML (syntax errors, duplicate keys or tables, extending an inline table or static array, unterminated strings, bad escapes, integers outside signed 64 bits, or nesting beyond `maxStructuredDepth`) produces empty `entries` with `raw` kept. Every stored entry across all levels (each new key, sequence or TOML array element, and `[[table]]` element) counts toward the shared 1,024-entry budget, keeping the first 1,024 entries and skipping entries past the limit while continuing to parse and counting them in `omittedEntryCount`. Every preset with frontmatter on reads `+++` TOML, `.github()` included; GitHub renders only YAML frontmatter as a table. |
| `MarkdownOutlineItem` | `text`, `level`, `line`, `slug`, `span` | Source-order heading entry exposed via `MarkdownDocument.outline`. |
| `MarkdownFootnoteReference` | `label`, `span` | Unmatched `[^label]` footnote citation with its exact normalized-source `SourceSpan`, exposed in ascending source order via `MarkdownDocument.undefinedFootnoteReferences`. |
| `MarkdownSlugStyle` | `engine`, `github` | Selects default `markdown_engine` vs GitHub `TableOfContentsFilter` heading anchor slug normalization. |
| `MarkdownFootnoteLabelMatching` | `exact`, `normalized` | Selects exact code-unit vs CommonMark link-label normalized footnote citation-to-definition matching. |
| `MarkdownMathSyntax` | `engine`, `github`, `both` | Selects the default `markdown_engine` math delimiters, GitHub math (inline `$$...$$`, `` $`...`$ ``, fenced `math` blocks, math suppressed inside links, images and HTML `<a>`, `\(...\)` and `\[...\]` literal), or both (every GitHub form read as GitHub reads it, plus `\(...\)` and `\[...\]` around them). |
| `MarkdownAlertPlacement` | `anyDepth`, `topLevel` | Selects alert extraction at any blockquote depth vs top-level blockquotes only. |
| `MarkdownScriptRule` | `any`, `tight` | Selects every single-tilde span as subscript and every caret span as superscript vs only spans whose decoded content holds no whitespace or line break (`tight`, the default in every constructor). |
| `MarkdownHtmlTagSet` | `github`, `engine` | Selects the tag allowlist `resolveHtml` applies: GitHub's `html-pipeline` tags, or those plus `<abbr>`, `<cite>`, `<dfn>`, `<mark>`, `<small>`, `<u>`, a table's `<caption>`, `<center>`, `<figure>` and `<figcaption>`, each resolved as with `resolveHtml` off. |
| `MarkdownLinkDefinition` | `label`, `normalizedLabel`, `destination`, `title`, `span` | Resolved CommonMark link reference definition exposed via `MarkdownDocument.linkDefinitions`. |
| `MarkdownOmission` | `kind`, `count`, `description`, `notice` | What a content-dropping limit left out of a node: its kind, the rows, columns, items or entries left out (`0` for the rest kinds), the singular-aware English words (`2 more rows omitted`) and the notice the outputs write (`…` and a space before `description`). Value-equal on `kind` and `count`. See [Omitted Content](#omitted-content). |
| `MarkdownOmissionKind` | `htmlTableRows`, `htmlTableColumns`, `htmlListItems`, `htmlBlockRest`, `frontmatterEntries`, `documentRest` | The limit behind a `MarkdownOmission`. |
| `MarkdownOmissionText` | `String Function(MarkdownOmission omission)` | A host's words for a notice, passed as `omissionText` to `toPlainText` and `MarkdownHtmlRenderOptions`. |

### Block AST Nodes (`sealed class MarkdownBlockNode`)

Every `MarkdownBlockNode` exposes `blockId`, `span`, `contentIdentity` (`Object` content token: a fresh node is its own identity, shifted and rebound copies from `shiftSpan` and exact-matched `reconcileBlockIds` blocks carry their source's identity, and a block whose content changed but that was paired with its previous version keeps its `blockId` while taking a fresh identity, its own or that of the parsed block it was made from; key caches on `blockId` and `contentIdentity` together), `contentHash` (lazy structural hash across all 18 subtypes excluding spans, source offsets, and `blockId`s, memoized in an `Expando` cache keyed by `contentIdentity`), `omissions` (the `MarkdownOmission`s a limit left out of the node, in drawing order; see [Omitted Content](#omitted-content)), `toPlainText()`, and `shiftSpan(offsetDelta, lineDelta)`:

| Subtype | Specific Members | Markdown Construct |
| :--- | :--- | :--- |
| `FrontmatterNode` | `frontmatter`, `format`, `raw`, `entries`, `omittedEntryCount` | Leading YAML (`---`) or TOML (`+++`) metadata block; `omittedEntryCount` counts the entries past the 1,024-entry budget. |
| `HeadingNode` | `level` (`1..6`), `text`, `slug`, `explicitId`, `children`, `isSetext` | ATX (`#`) or setext (`===` / `---`) heading. |
| `ParagraphNode` | `children` | Paragraph (`<p>`), stripping only initial and final spaces (`U+0020`) and tabs (`U+0009`) per CommonMark `0.31.2`. |
| `CodeBlockNode` | `literal`, `info`, `language`, `isFenced`, `isFenceClosed`, `codeUnitOffset` | Fenced (```` ``` ```` / `~~~`) or 4-space indented code block, recording whether an opening fence was closed by a matching closing fence line (`isFenceClosed`, `true` for indented code blocks) and excluding only leading and trailing blank lines of spaces (`U+0020`) and tabs (`U+0009`) on indented code per CommonMark `0.31.2`. |
| `BlockQuoteNode` | `children` | Blockquote container (`>`). |
| `AlertNode` | `kind` (`AlertKind`), `title`, `children` | GitHub callout (`> [!NOTE]`, `> [!WARNING]`, etc.), at any depth or only at the top level per `alertPlacement`. |
| `ListNode` | `ordered`, `start`, `tight`, `delimiter`, `items`, `isItemTight(int)`, `omittedItemCount` | Bullet (`<ul>`) or ordered (`<ol>`) list; `isItemTight(index)` returns `items[index].tight ?? tight`. A raw HTML list counts its `<li>` elements past `MarkdownBudgets.maxHtmlListItems` in `omittedItemCount`, and one whose items all lie past it has no items and keeps the count. |
| `ListItemNode` | `taskState`, `isChecked`, `isTaskItem`, `tight`, `children` | List item (`<li>`), optionally carrying a GFM task checkbox state and a per-item `tight` override (`null` defers to the enclosing `ListNode.tight`). |
| `TableNode` | `alignments`, `headers`, `rows`, `captions`, `omittedRowCount`, `omittedColumnCount` | GFM pipe table or resolved HTML `<table>`, stripping only leading and trailing spaces (`U+0020`) and tabs (`U+0009`) on outer row spans (ahead of outer pipe removal), delimiter rows, and cell edges, exposing kept HTML `<caption>` elements as block lists in DOM order via `captions`, and reporting trailing rows omitted past `MarkdownBudgets.maxHtmlTableRows` via `omittedRowCount` and grid columns past `MarkdownBudgets.maxHtmlTableColumns` via `omittedColumnCount` (`0` when untruncated); a raw HTML table whose caps leave no cell has no cells and keeps its counts. |
| `ThematicBreakNode` | *(inherits `blockId`, `span`)* | Horizontal rule (`---`, `***`, `___`). |
| `HtmlBlockNode` | `literal`, `html`, `blockType` (`1..7`), `resolvedBlocks`, `resolvedRestOmitted` | CommonMark raw HTML block (types 1–7); `resolvedBlocks` resolves once at parse time under `resolveHtml: true`, or lazily at most once per content identity under `resolveHtml: false`, with 1-based child `SourceSpan`s under either value (a copy an incremental edit shifts reads them shifted with it, and a node whose own span is `SourceSpan.zero` has `SourceSpan.zero` children), governed by `MarkdownBudgets` and `MarkdownUrlPolicy`. `resolvedRestOmitted` is `true` when `maxHtmlBlocks` or `maxHtmlInlines` stopped the conversion, and `omissions` then holds `htmlBlockRest`, resolving the fragment as `resolvedBlocks` does; under `resolveHtml` the last of `resolvedBlocks` carries the same rest, so a consumer that draws `resolvedBlocks` reads it there and one that draws the block whole reads it here. |
| `DetailsBlockNode` | `summary`, `summaryInlines`, `initiallyOpen`, `children` | Collapsible `<details>` / `<summary>` disclosure block. |
| `AlignedBlockNode` | `alignment` (`TableAlignment`), `children` | An HTML container kept as a block: a `<div>`, a `<center>` under the engine tag set, or the `align` and `dir` of an HTML block element; `alignment` is `none` when it has no `align`. |
| `FigureBlockNode` | `children`, `caption`, `captionInlines`, `captionIndex`, `captionPosition`, `hasCaption` | `<figure>` container with optional `<figcaption>`. The figure's first `<figcaption>` element is its caption; a later one stays content at its place. `captionIndex` records where the caption sits among `children` in source order (before `children[captionIndex]`; `null`, or an index at or past the end, after the last child), `captionPosition` reads it as an index from `0` to `children.length` (`children.length` when `hasCaption` is `false`), and `hasCaption` is `true` when `caption` or `captionInlines` is set. Two figures whose captions sit at the same position compare equal. |
| `MathBlockNode` | `latex` | Display LaTeX math block (`$$...$$` or `\[...\]`; `$$...$$` and fenced `math` under `mathSyntax: github`; all three under `mathSyntax: both`). |
| `DefinitionListNode` | `groups` (`List<DefinitionGroup>`) | PHP Markdown Extra definition list (`<dl>`). |
| `FootnoteDefinitionNode` | `label`, `index`, `referenceCount`, `children` | Individual footnote definition (`[^label]: ...`). |
| `FootnoteSectionNode` | `definitions` (`List<FootnoteDefinitionNode>`) | Appended footnotes footer (`<section class="footnotes">`). |

Under `resolveHtml` an HTML element's `dir` (`ltr`, `rtl` or `auto`, in any ASCII case) is recorded, inside the package, on the node that draws it: the `AlignedBlockNode` that wraps a `<p>`, heading, list, quote, table, `<pre>`, `<details>`, `<figure>`, `<dl>` or `<hr>` carrying `dir` (one wrapper with its `align`), the `AlignedBlockNode` of a `<div>`, list items, table cells, rows and row groups, summaries, terms, definitions, each `<div>` that groups terms in a `<dl>`, figure captions, and the `AlignedBlockNode` a `<center>` or a table `<caption>` with `dir` is under `MarkdownHtmlTagSet.engine`; `resolveHtml: false` records none. An inline element's direction is a pair of `RawHtmlInlineNode` scope tokens around its converted content, in both `resolveHtml` modes: `<span dir="…">` and `</span>` around the node an element with a valid `dir` converts to (a `LinkNode`, `KbdInlineNode`, `StrongNode`, raw tag pair, or content that stands alone), which is unchanged, and a kept `<bdi>` or `<bdo>`'s own start and end tags around its content; the open token spans the start tag and the close token the end tag, or the empty span at the element's end when it has none. With `resolveHtml` off, a `<kbd>` with `dir` and an end tag in a paragraph, heading or table cell becomes a `KbdInlineNode` without its direction. The `dir` of an inline element that holds blocks, such as `<span dir="rtl">` around a `<p>`, is kept with the blocks it is distributed over, not as tokens inside them.

### Inline AST Nodes (`sealed class MarkdownInlineNode`)

Every `MarkdownInlineNode` exposes `span` (see `SourceSpan` for where it is exact), `toPlainText()`, and `shiftSpan(offsetDelta, lineDelta)`:

| Subtype | Specific Members | Markdown Construct |
| :--- | :--- | :--- |
| `TextNode` | `text` | Decoded literal text run. |
| `SoftBreakNode` | *(inherits `span`)* | Soft line break (`\n` inside a paragraph), rendered as `<br />` and `\n` when `softBreakAsHardBreak` is `true`. |
| `HardBreakNode` | *(inherits `span`)* | Hard line break (`  \n` or `\\\n`). |
| `CodeSpanNode` | `literal`, `code` | Backtick-delimited inline code span (`<code>`). |
| `EmphasisNode` | `children`, `delimiter` (`'*'` / `'_'`) | Italic emphasis (`<em>`). |
| `StrongNode` | `children`, `delimiter` (`'**'` / `'__'`) | Bold strong emphasis (`<strong>`). |
| `StrikethroughNode` | `children` | GFM strikethrough (`<del>`). |
| `HighlightNode` | `children` | Highlighted text (`==text==` -> `<mark>`). |
| `SubscriptNode` | `children` | Subscript span (`~text~` -> `<sub>`), only when its decoded content holds no whitespace or line break under `scriptRule: tight`, the default. |
| `SuperscriptNode` | `children` | Superscript span (`^text^` -> `<sup>`), only when its decoded content holds no whitespace or line break under `scriptRule: tight`, the default. |
| `LinkNode` | `destination`, `title`, `children`, `isAutolink` | Inline, reference, or autolink hyperlink (`<a>`). |
| `ImageNode` | `destination`, `alt`, `title`, `width`, `height`, `widthText`, `heightText`, `align`, `children` | Markdown or HTML image (`<img>`), capturing percentage/raw `widthText`/`heightText` and `align` when `resolveHtml` is `true`. `align` is the attribute exactly as written, from HTML blocks and paragraphs alike, with its character references decoded, each control character GitHub writes as U+FFFD replaced with it, and no trimming or case change (`null` with no attribute, `''` for `align=""`), and the HTML export writes it back unchanged; the image's placement reads it as one of the eleven HTML values `baseline`, `bottom`, `top`, `texttop`, `absbottom`, `middle`, `center`, `absmiddle`, `abscenter`, `left` and `right`, matched without regard to ASCII case, and any other value places the image as no value does. The Flutter renderer draws a percentage `widthText` as that share of the container width (with `height` as a maximum height) and places a standalone image whose `align` reads as `left` or `right` at that physical edge; `center` is not a placement. |
| `MathInlineNode` | `latex` | Inline LaTeX math (`$...$` or `\(...\)`; `$...$`, `$$...$$` and `` $`...`$ `` under `mathSyntax: github`; those and `\(...\)` under `mathSyntax: both`). |
| `FootnoteRefNode` | `label`, `index`, `occurrenceIndex` | Inline footnote citation (`[^label]`). |
| `KbdInlineNode` | `children` | Keyboard key tag (`<kbd>`). |
| `AbbrInlineNode` | `title`, `children` | Expanded abbreviation (`<abbr title="...">`). |
| `AnchorInlineNode` | `id`, `name`, `children` | Explicit inline anchor (`<a id="...">...</a>` or `<a name="...">...</a>`). |
| `PictureInlineNode` | `lightSource`, `darkSource`, `alt`, `lightSourceSet`, `title`, `width`, `height`, `widthText`, `heightText`, `align` | Light/dark theme-aware `<picture>` element carrying `<source media>` `srcset` strings and fallback `<img>` metadata when `resolveHtml` is `true`. `align` is the fallback `<img>`'s attribute exactly as written, read for placement as `ImageNode.align` is, through the eleven HTML values. |
| `InlineBreakNode` | *(inherits `span`)* | Parsed inline `<br>` / `<br />` element. |
| `RawHtmlInlineNode` | `html`, `literal` | Raw inline HTML tag, comment, or declaration. |

Script spans under `scriptRule: tight` differ from other readers of `~...~` and `^...^` in two ways:

- The rule tests decoded content, so `^a\ b^` stays literal: a backslash before a space is not a CommonMark escape, and the span holds a space. Pandoc and markdown-it-sup accept it as a superscript.
- `~**marked**~` is a `SubscriptNode` whenever `subscript` is on, because its content holds no whitespace. GitHub, which has no subscript, draws it as strikethrough.

### Exhaustive Pattern Matching Example

```dart
import 'package:markdown_engine/markdown_engine.dart';

String describeBlock(MarkdownBlockNode block) {
  return switch (block) {
    FrontmatterNode(:final String format) => 'frontmatter ($format)',
    HeadingNode(:final int level, :final String text) => 'H$level: $text',
    ParagraphNode() => 'paragraph',
    CodeBlockNode(:final String? language) => 'code (${language ?? 'plain'})',
    BlockQuoteNode() => 'blockquote',
    AlertNode(:final AlertKind kind) => 'alert (${kind.name})',
    ListNode(:final bool ordered, :final List<ListItemNode> items) =>
      '${ordered ? 'ordered' : 'bullet'} list (${items.length} items)',
    ListItemNode() => 'list item',
    TableNode(:final List<List<TableCellNode>> rows) =>
      'table (${rows.length} rows)',
    ThematicBreakNode() => 'hr',
    HtmlBlockNode(:final int blockType) => 'html block (type $blockType)',
    DetailsBlockNode(:final String summary) => 'details ($summary)',
    AlignedBlockNode(:final TableAlignment alignment) =>
      'aligned (${alignment.name})',
    FigureBlockNode() => 'figure',
    MathBlockNode() => 'math block',
    DefinitionListNode() => 'definition list',
    FootnoteDefinitionNode(:final String label) => 'footnote ($label)',
    FootnoteSectionNode() => 'footnotes section',
  };
}
```

---

## 6. Heading Anchor Slugs

Generate deterministic GitHub-style heading anchor slugs via `HeadingSlugGenerator` and `slugifyHeadingText` directly outside a full parse:

| Symbol | Signature / Members | Behavior |
| :--- | :--- | :--- |
| `slugifyHeadingText` | `String slugifyHeadingText(String text, {MarkdownSlugStyle style = MarkdownSlugStyle.engine})` | Normalizes heading text into an anchor slug: `MarkdownSlugStyle.engine` trims whitespace, case-folds Unicode text, converts spaces and tabs to `-`, preserves ASCII alphanumerics, `-`, `_`, and non-ASCII letters/digits, strips punctuation, and returns `'section'` when empty; `MarkdownSlugStyle.github` lowercases without full case folding, removes characters outside `\p{Word}`, `-`, and ASCII space (including tabs and newlines), converts each ASCII space to `-`, and returns `''` when empty. |
| `HeadingSlugGenerator` | `HeadingSlugGenerator({MarkdownSlugStyle style = MarkdownSlugStyle.engine})`, `style`, `generate(text)`, `clone()`, `reset()`, `isNotEmpty` | Tracks emitted slugs using `style` and appends `-1`, `-2`, ... on collisions (`overview`, `overview-1`, `overview-2`; empty GitHub bases produce `''`, `'-1'`, `'-2'`). |

Author ids follow the slug style. When raw HTML is resolved (`resolveHtml: true`) and `headingSlugStyle` is `MarkdownSlugStyle.github`, which `MarkdownOptions.github()` and `MarkdownOptions.githubComment()` both set, an author `id` or `name` value is lowercased as GitHub writes it, with full Unicode lowercasing that gives the same result on the VM and the web (`Setup` gives `setup`, `ÉTÉ` gives `été`, `İ` gives `i` followed by U+0307, `ΣΑΣ` gives `σασ` with no final sigma, `ß` stays), after control characters become U+FFFD and ASCII whitespace is trimmed. Every reader of an author id takes that value: the anchors the AST records for raw `<a id>`, `<a name>` and element ids, aligned-block anchors from `<div align id>` and `<center id>`, and the export's `id` (on every element) and `name` (on `<a>`), before the `user-content-` or `MarkdownHtmlRenderOptions` id prefix is added. A Markdown link keeps the author's case (`[x](#Setup)` exports `href="#Setup"`), and the Flutter anchor lookup tries a fragment as given and then lowercased the same way, so it reaches the first matching anchor. Any other option set, including `MarkdownOptions(resolveHtml: true)`, `.gfm(resolveHtml: true)` and `.extended(resolveHtml: true)`, keeps an author id's case and looks anchors up exactly; a hand-built `MarkdownOptions(resolveHtml: true, headingSlugStyle: MarkdownSlugStyle.github)` lowercases as the GitHub presets do.

---

## 7. Flutter Package

`package:markdown_engine_flutter/markdown_engine_flutter.dart` wraps `markdown_engine` in virtualized Flutter widgets, built-in OpenType TeX math (`tex_math_flutter`) and Mermaid diagram (`pele_dart` + `vector_graphics`) renderers, Material and widgets-first theming, background isolate document reading, and native text selection (requiring Dart `^3.13.0` and Flutter `>=3.47.0`).

Importing `markdown_engine_flutter` also re-exports 41 core symbols from `markdown_engine`:

| Re-Export Category | Symbols |
| :--- | :--- |
| **Engine, Options & Document** | `MarkdownEngine`, `MarkdownOptions`, `MarkdownSlugStyle`, `MarkdownEmojiSet`, `MarkdownHtmlTagSet`, `MarkdownFootnoteLabelMatching`, `MarkdownMathSyntax`, `MarkdownAlertPlacement`, `MarkdownScriptRule`, `MarkdownDocument`, `MarkdownDocumentFacet`, `MarkdownOutlineItem`, `MarkdownFootnoteReference`, `MarkdownFrontmatter`, `MarkdownTextStyle` |
| **Security & Budgets** | `MarkdownBudgets`, `MarkdownUrlPolicy`, `isRemoteImageAddress` |
| **Incremental & Streaming** | `IncrementalMarkdownParser`, `IncrementalParseResult`, `MarkdownReparsePlan`, `MarkdownTextEdit`, `reconcileBlockIds`, `StreamingMarkdownController` |
| **AST Nodes & Value Types** | `MarkdownBlockNode`, `MarkdownInlineNode`, `CodeBlockNode`, `ImageNode`, `MathBlockNode`, `MathInlineNode`, `AlertKind`, `AlertNode`, `AbbrInlineNode`, `DefinitionGroup`, `DefinitionListNode`, `FootnoteDefinitionNode`, `FootnoteSectionNode`, `FrontmatterNode`, `HtmlBlockNode`, `TableAlignment`, `SourceSpan` |

### 7.1 Views, Virtualized Slivers, and Layout-Safe Text

#### `MarkdownView` Constructors

| Constructor | Key Parameters | Behavior |
| :--- | :--- | :--- |
| `MarkdownView` | `String data`, plus optional `options`, `engine` | Parses `data` once in widget state, applies `IncrementalMarkdownParser` on subsequent edits, and skips re-parses across Light/Dark theme toggles. |
| `MarkdownView.document` | `required MarkdownDocument document` | Renders a pre-parsed `MarkdownDocument` (for example from `MarkdownDocumentReader`) with zero parsing work inside the widget. |
| `MarkdownView.streaming` | `required StreamingMarkdownController controller`, optional `markdownController`, `listenable`, `pollInterval` *(deprecated no-op)* | Subscribes to `StreamingMarkdownController` push listeners without polling timers, freezing settled rich blocks while streaming trailing content. |

A scrolling `MarkdownView` in reading mode gives each row of its sliver (a top-level block, or an item of a list built item by item) its own repaint boundary once the view has repainted the row unchanged twice, so after the first frames of a scroll only the rows entering the viewport paint and an edit repaints only the rows it changes, while a first build and a theme change add no layer; a streaming view gives every row a boundary from the start, and the non-scrolling view (`scrollable: false`) keeps its rows in one layer. When `blockDecorations` is non-null, each row's decoration anchor is a repaint boundary from the first frame in both scrolling and non-scrolling reading views, so a decoration change repaints only the rows whose decoration changed.

`MarkdownView(source, options: MarkdownOptions.github())` renders a GitHub file; the options object also selects the gemoji table for streamed and incrementally edited text.

All three `MarkdownView` constructors accept the shared configuration parameters below:

| Parameter | Type & Default | Purpose |
| :--- | :--- | :--- |
| `controller` (`markdownController` on `.streaming`) | `MarkdownController?` (`null`) | Coordinates outline state, reading position, parse counts, and anchor scrolling. |
| `initialPlace` | `MarkdownReadingPlace?` (`null`) | Restores the reading place once, after the first content is laid out and the target block exists (a streamed view waits for it); replaces a place set on `controller`. |
| `theme` | `MarkdownThemeData?` (`null`) | Overrides the ambient `MarkdownTheme`. |
| `delegates` | `MarkdownBuilderDelegates` (`const MarkdownBuilderDelegates()`) | Configures image privacy policies, link callbacks, built-in opt-outs, and custom block/inline builders. |
| `renderOptions` | `MarkdownRenderOptions` (`const MarkdownRenderOptions()`) | Configures render-only view options (`headingSemantics`, `copyTextStyle`, `virtualizeContainerItems`, `followStreamEnd`, `alignNestedBlocks`, `horizontalScrollbar`, `diagramViewer`) without re-parsing the document; see `MarkdownRenderOptions` below for each field's full contract. `copyTextStyle` defaults to `source`; `rendered` copies browser `innerText` (making a `MarkdownView` drag over the document equal Select All, copying a shown frontmatter card whole from any selection inside it, and copying a block drawn by `alertBuilder`, `definitionListBuilder` or `footnoteSectionBuilder` whole when its leaves cannot be placed). `virtualizeContainerItems` (on by default) builds each item of a top-level list of at least `MarkdownRenderOptions.virtualizedListMinItems` (16) items on demand in scrollable reading views; non-scrolling and streaming views ignore it. `alignNestedBlocks` puts a nested block at the viewport top on jumps by line or place (ignored by the single-canvas streaming path). `horizontalScrollbar` (on by default) reserves bottom clearance and draws an always-visible horizontal scrollbar on overflowing tables, code blocks, and deeply nested containers; pass `false` to hide the bar while keeping horizontal scrolling active. `diagramViewer` (`bool`, default `true`) enables interactive zoom, pan, reset, copy, keyboard shortcuts, and the built-in modal expanded view (inset by `mermaidViewerInset` from `MediaQuery.paddingOf` over an `effectivePageBackground` barrier at `mermaidViewerBarrierAlpha`, with Copy and Close header buttons, `fitHeight` viewport, drag/wheel/pinch zoom, `Escape` dismissal, and focus return to the opener; delegating Expand and diagram tap to `MarkdownBuilderDelegates.onTapMermaid` when set); with `diagramViewer: false`, diagrams stay static when `onTapMermaid` is `null`, or keep tap-to-expand, Expand and Copy toolbar actions, and keyboard activation without inline zoom or pan when `onTapMermaid` is set. |
| `selectable` | `bool` (`true`) | Wraps content in `SelectionArea` (`MaterialApp`) or `SelectableRegion` (`WidgetsApp`) with full-document `Cmd+A` / Copy, excluded UI chrome, and one selection container per block that holds several selectables so an edit re-sorts only that block. |
| `focusNode` | `FocusNode?` (`null`) | Optional focus node forwarded to the enclosing selection scope for keyboard shortcuts. |
| `scrollable` | `bool` (`true`) | Uses a virtualized `CustomScrollView` when `true`, or a compact `Column` when `false`. |
| `showFrontmatter` | `bool` (`true`) | Renders leading YAML/TOML `FrontmatterNode` metadata cards when present. |
| `remoteImagesApproved` | `bool` (`false`) | Marks remote images as approved in `MarkdownImagePolicy.ask` mode. |
| `padding` | `EdgeInsetsGeometry` (`EdgeInsets.zero`) | Outer viewport padding around rendered Markdown blocks. |
| `scrollController` / `physics` / `shrinkWrap` / `cacheExtent` | Scroll view options | Forwarded directly to the internal `CustomScrollView` when `scrollable` is `true`. |
| `blockDecorations` | `MarkdownBlockDecorations?` (`null`) | Marks the blocks a host names by `blockId` with a decoration the host paints (see Block decorations below). With `null` the view builds, lays out and paints exactly as without the parameter. A streamed view keeps to its widget-built paths while it is set. |

#### `SliverMarkdownDocument`, `MarkdownBlockScope`, `MarkdownRenderOptions` & `MarkdownRichText`

| Symbol | Signature / Key Members | Behavior |
| :--- | :--- | :--- |
| `SliverMarkdownDocument` | `const SliverMarkdownDocument({required document, theme, delegates, renderOptions, controller, showFrontmatter = true, padding, addAutomaticKeepAlives = true, addRepaintBoundaries = true, remoteImagesApproved = false, onRequestLoadRemoteImages, startBlockIndex = 0, endBlockIndex, trailingBlockSpacing = false, streamingNormalizedSource, blockDecorations})` | Virtualized sliver materializing visible blocks keyed by `blockId`, preserving active off-screen selections via keep-alives on selected paragraphs and per-block selection containers (at most one selectable per mounted block in the enclosing `SelectionArea`), caching block extents for smooth flings, and treating a non-null `streamingNormalizedSource` as an active-stream indicator keeping unclosed fenced Mermaid blocks (`!node.isFenceClosed`) on their preview card until their fence closes or `streamingNormalizedSource` becomes `null`. |
| `MarkdownBlockScope` | `const MarkdownBlockScope({Key? key, required ValueListenable<SourceSpan> span, required Widget child})`, `span`, `MarkdownBlockScope.spanOf(context)`, `MarkdownBlockScope.maybeSpanOf(context)` | Exposes the enclosing block's live `SourceSpan` as a `ValueListenable<SourceSpan>` updated across preceding edits without registering a rebuild dependency (a nested span nothing has listened to yet is resolved when first read, so an edit reads no children of a moved block without nested listeners); inside `HtmlBlockNode` fragments, child AST nodes track live 1-based document `SourceSpan`s when `resolveHtml` is `true` and carry `SourceSpan.zero` with enclosing `HtmlBlockNode` fallback when `resolveHtml` is `false`. |
| `MarkdownBlockDecorations` | `const MarkdownBlockDecorations({required ValueListenable<Set<String>> blockIds, required MarkdownBlockDecorationPainter painter, bool paintAboveContent = false})`, `==`, `hashCode` | Decoration hook for `MarkdownView.blockDecorations` and `SliverMarkdownDocument.blockDecorations`. `blockIds` names the decorated blocks by `MarkdownBlockNode.blockId`, top-level or nested; publishing a new set repaints only the blocks whose state changed and rebuilds and lays out nothing. Ids that match no built block are ignored; a block that is not built (virtualised off screen, inside a closed `<details>`, hidden frontmatter, a fragment child under `resolveHtml: false`) paints nothing until it is built, and a footnote definition is marked where it is drawn, in the footnote section. Two hooks are equal when they share the `blockIds` object and have equal `painter` and `paintAboveContent`; an equal replacement does nothing, an unequal one repaints the decorated blocks, and switching the parameter between `null` and non-`null` rebuilds every mounted block. Decorations take no space, receive no pointer events, add no semantics and take no part in selection or copy. Each built block sits in a layout-transparent render box while a hook is set, so a builder result that must be the direct child of a particular parent (`Expanded`) does not apply there. |
| `MarkdownBlockDecorationPainter` | `typedef void Function(Canvas canvas, MarkdownBlockDecorationDetails details)` | Paints one decorated block from that block's own paint, before its content or, with `paintAboveContent`, after it; every rectangle is in the canvas's coordinates. Runs on every repaint of the block, so it must be cheap, must not throw and must not read layout; a static or `State`-held function keeps the hook equal across builds. A mark may be drawn outside the block, for example in the view's `padding`; the viewport clips at its own edge, and a block inside a horizontally scrolling table or code box is clipped by that box. |
| `MarkdownBlockDecorationDetails` | `blockId`, `rect`, `rowRect`, `depth`, `textDirection`, `continuesBefore`, `continuesAfter`, `rowStart` | `rect` is the block's box without the spacing after it; `rowRect` is the box of its top-level block (or of its row in a list built item by item), equal to `rect` for a top-level block, and `rowStart` is that row's start edge in `textDirection`; `depth` is `0` for a top-level block and grows by one per block level. For a list built item by item and decorated as a whole, each mounted row paints a segment: `continuesBefore` and `continuesAfter` say whether rows of the list come before and after it, and the segments' `rect`s, each covering the gap to the next row, tile the list's box. |
| `MarkdownRenderOptions` | `const MarkdownRenderOptions({MarkdownHeadingSemantics headingSemantics = MarkdownHeadingSemantics.all, MarkdownTextStyle copyTextStyle = MarkdownTextStyle.source, bool virtualizeContainerItems = true, bool followStreamEnd = false, bool alignNestedBlocks = false, bool horizontalScrollbar = true, bool diagramViewer = true})`, `copyWith(...)` | Immutable render-only configuration controlling heading accessibility annotations, copy text style, container virtualization, stream-end following, nested jump alignment, horizontal overflow scrollbars, and built-in Mermaid diagram viewer controls without re-parsing the document. `MarkdownRenderOptions.virtualizedListMinItems` (16) is the smallest list `virtualizeContainerItems` builds item by item; the flag defaults to `true`, and `false` builds every list whole. `alignNestedBlocks` (default `false`) wraps each block built inside another block in one layout-transparent render box that records its position, so a jump puts that block at the viewport top; unset, nothing is wrapped. `horizontalScrollbar` (default `true`) reserves bottom clearance and draws an always-visible horizontal scrollbar on overflowing tables, code blocks, and deeply nested containers (blockquotes, alerts, lists, and definition lists whose content width would fall below `MarkdownBlockMetrics.minNestedContentEm`) across all platforms (brightening on hover and while scrolling, with draggable thumb and 0.8-width track page-stepping), while keeping trackpad pan, touch drag, horizontal/Shift+wheel, and selection-handle edge scrolling active under both values; keyboard `Tab` focus (`ArrowLeft`/`ArrowRight` with `Home`/`End` pass-through) and per-block screen-reader scroll actions apply to widget-built overflowing blocks while the single-canvas streaming path keeps one flat semantics node. `diagramViewer` (`bool`, default `true`) controls built-in Mermaid diagram interaction alongside `MarkdownBuilderDelegates.onTapMermaid`: (`true`, `null`) fits the diagram, enables inline zoom/pan/reset/copy controls, keyboard shortcuts, zoom/pan semantics, and the built-in modal expanded view under a root `Navigator` (over an `effectivePageBackground` barrier at `mermaidViewerBarrierAlpha`, inset by `mermaidViewerInset` from `MediaQuery.paddingOf`, with Copy and Close header actions, a `fitHeight` viewport supporting drag pan, pointer-anchored wheel zoom, and focal-point pinch/trackpad zoom, `Escape`/barrier/Close dismissal, activation snapshot invariance, and focus return to the opener; tapping the inline diagram body does nothing); (`true`, set) keeps the inline viewer while routing diagram taps and Expand to `onTapMermaid` in place of the built-in expanded view; (`false`, `null`) draws a static fitted card with no controls, focus stop, or minimum control-row height; (`false`, set) keeps tap-to-expand, Expand and Copy toolbar controls, and keyboard activation without inline zoom or pan. |
| `MarkdownHeadingSemantics` | `enum MarkdownHeadingSemantics { none, topLevel, all }` | Controls whether `Semantics(header: true)` is emitted for no headings (`none`), top-level headings only (`topLevel`), or all headings (`all`). |
| `SliverMarkdownDocument.visibleBlocksFor` | `static List<MarkdownBlockNode> visibleBlocksFor(MarkdownDocument document, {required bool showFrontmatter, int startBlockIndex = 0, int? endBlockIndex})` | Returns visible top-level blocks honoring `showFrontmatter` and optional `[startBlockIndex, endBlockIndex)` slice bounds. |
| `MarkdownRichText` | `const MarkdownRichText(String data, {Key? key, style, strutStyle, textAlign, textDirection, locale, softWrap, overflow, textScaleFactor, textScaler, maxLines, semanticsLabel, semanticsIdentifier, textWidthBasis, textHeightBehavior, selectionColor, bool codeTabStops = false})` | Drop-in `Text` subclass (`textScaleFactor` deprecated in favor of `textScaler`) ensuring selection hit testing and screen-order sorting wait until layout is clean in debug, profile, and release builds. |
| `MarkdownRichText.rich` | `const MarkdownRichText.rich(InlineSpan textSpan, {...})` | `Text.rich`-compatible `MarkdownRichText` constructor supporting nested `TextSpan` and `WidgetSpan` children with identical release-safe selection guards. |

#### Block decorations

A host that marks the block holding an editor caret keeps one hook and a static painter for the life of the view and publishes the innermost block of the caret's line:

```dart
class _PreviewState extends State<Preview> {
  final ValueNotifier<Set<String>> _caretBlock =
      ValueNotifier<Set<String>>(const <String>{});
  late final MarkdownBlockDecorations _decorations =
      MarkdownBlockDecorations(blockIds: _caretBlock, painter: _paintCaretBar);

  // Static, so the painter is the same object on every build.
  static void _paintCaretBar(Canvas canvas, MarkdownBlockDecorationDetails d) {
    final double x = d.textDirection == TextDirection.ltr
        ? d.rowStart - 8
        : d.rowStart + 5;
    canvas.drawRect(
      Rect.fromLTRB(x, d.rect.top, x + 3, d.rect.bottom),
      Paint()..color = const Color(0xFF3B82F6),
    );
  }

  void onCaretLine(MarkdownDocument document, int line) {
    final List<MarkdownBlockNode> path = document.blockPathAtLine(line);
    _caretBlock.value =
        path.isEmpty ? const <String>{} : <String>{path.last.blockId};
  }

  @override
  void dispose() {
    _caretBlock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MarkdownView.document(
    document: widget.document,
    padding: const EdgeInsetsDirectional.only(start: 12),
    blockDecorations: _decorations,
  );
}
```

Ids stay with their blocks across incremental edits and `reconcileBlockIds`; after a fresh parse with no reconciliation, recompute them from the new document.

#### Text direction

An inline direction scope isolates its text, as a browser's user-agent stylesheet does: a `<bdi>` isolates its content in its `dir`, or by its first strong character when it has none; a `<bdo>` isolates its content and overrides every character in it to its `dir`, or to the direction around it when it has none, and with `dir="auto"` to its content's first strong character; any other inline element with a valid `dir` (`ltr`, `rtl` or `auto`, in any ASCII case, nothing around it) isolates its content in that direction. An `auto` scope with no strong character takes the view's direction. The view draws each scope with the Unicode isolate controls (and the override controls for a `<bdo>`), which copy, find, semantics and rendered text leave out.

An inline end tag, a scope's own or any other inline element's, closes the innermost open element of its tag and every element opened after it, at its own position, read in document order across the paragraph's emphasis, links and other inline elements, so `<b><span dir="rtl">p</b> q</span>` ends the isolate at `</b>`; a scope with no end tag closes at the paragraph's end. Text inside a scope does not decide the paragraph's own first-strong direction, and a scope counts as one neutral character to the text around it.

An inline widget inside a scope (an image, an `imageBuilder` or `imageRequestBuilder` widget, an `abbrBuilder` widget, a keycap, inline math) is built under a `Directionality` of the innermost scope's direction, so the widget it returns reads that direction; a builder that reads `Directionality.of` from the paragraph's own `context` reads the block's.

With `resolveHtml: false` the views honour inline scopes in paragraphs, headings, table cells and HTML blocks whatever `htmlTagSet` says (the tag set is ignored in that mode), so `<bdi>` isolates under the default GitHub tag set; a block element's `dir` is not read in that mode, and neither is a `<kbd>`'s, since that mode turns a `<kbd>` start tag into a keycap that keeps none of its attributes (a keycap inside another scope still follows that scope). Under `resolveHtml` an element is a scope wherever the active tag set keeps it: `MarkdownHtmlTagSet.engine` keeps `<bdi>` and `<bdo>`, and the GitHub set removes them with their text kept.

### 7.2 Theming

| Symbol | Constructors / Key Members | Behavior |
| :--- | :--- | :--- |
| `MarkdownTheme` | `const MarkdownTheme({required data, required child})`, `MarkdownTheme.of(context)`, `MarkdownTheme.maybeOf(context)` | `InheritedTheme` propagating `MarkdownThemeData`; `of(context)` falls back to `MarkdownThemeData.fromTheme(context)` when absent. |
| `MarkdownThemeData` (constructors) | `const MarkdownThemeData(...)`, `.light(...)`, `.dark(...)`, `.fallback`, `.fromColorScheme(...)`, `.fromTheme(...)`, `.copyWith(...)`, `.lerp(a, b, t)` | Immutable theme token factories, preset constructors, and animated theme interpolation. |
| `MarkdownThemeData` (tokens & styles) | `highlightFill`, `highlightStyle`, `headingFontWeight`, `findMatchColor`, `currentFindMatchColor`, `taskCheckColor`, `pageBackground`, `effectivePageBackground`, `inlineCodeForeground`, `inlineCodeBackground`, `imageBackground`, `effectiveImageBackground`, `inheritInlineCodeForeground`, `blockquoteForeground`, `footnoteForeground`, `scrollbarThumbColor`, `scrollbarTrackColor`, `alertPalette`, `blockMetrics`, `listMetrics`, `tableMetrics`, `chromeMetrics`, `defaultCodeFontFallback`, `effective*` getters, `resolveInlineCodeForeground`, `resolveHighlightStyle`, `resolveScrollbarThumbColor`, `resolveScrollbarTrackColor`, `headingFontSize`, `bodyTextStyle`, `headingTextStyle`, `codeTextStyle`, `toCss({MarkdownThemeData? dark})` | Brightness, color tokens, alert palette, geometry metrics, font fallback list, typography helpers, horizontal scrollbar color resolvers, and deterministic standalone CSS export (with horizontal overflow scrolling on `pre` and `table`) and optional dark-mode `@media (prefers-color-scheme: dark)` overrides. `MarkdownThemeData.defaultCodeFontFallback` is the code font list (`SF Mono`, `Menlo`, `Consolas`, `Roboto Mono`, `monospace`) behind `codeTextStyle`, code spans and the `code` rule of `toCss`: on macOS and Windows no listed face has Arabic, so Arabic in code joins through the platform's proportional Arabic face, and on Linux `monospace` resolves through fontconfig. `inlineCodeBackground` is the fill of every inline pill (code spans, the inline math source pill and code in diagram labels), read through `effectiveInlineCodeBackground`, which falls back to `codeBackground`; `MarkdownThemeData.light()` defaults it to GitHub's translucent chip `Color(0x1F818B98)` and `dark()` to `Color(0x33656C76)`, and the `toCss` `--md-inline-code-bg` property and the `.math-inline` rule carry it. `imageBackground` is the optional fill painted behind external-host and user-attachment images carrying two whole-number pixel sizes, read through `effectiveImageBackground`, which falls back to `codeBackground` and is exported as `--md-image-bg` by `toCss`. `pageBackground` is the page colour, read through `effectivePageBackground`, which falls back to `Color(0xFFFFFFFF)` for a light `brightness` and `Color(0xFF0F172A)` for a dark one; it must be the opaque colour drawn under the view (the card's colour when the view sits on a `Card`). `fromColorScheme` defaults it to the scheme's `surface` and `fromTheme` to the theme's `scaffoldBackgroundColor`, and `lerp` interpolates the resolved values. Find, the built-in Mermaid palette (its card and node colours are derived over the page), the task checkmark (drawn in `effectivePageBackground` when `taskCheckColor` is unset), the diagram viewer's barrier and hosts read it. `highlightFill` fills marked text (`==text==` and `<mark>`) and `highlightStyle` is merged onto it through `resolveHighlightStyle`: marked text draws in the `foreground` of the theme the view was given, also inside block quotes and footnotes, as GitHub draws `mark`, and a link inside a mark keeps the link colour; a strikethrough or underline that encloses the mark keeps the colour it has outside; a `highlightStyle` colour takes precedence, and when `highlightStyle` sets a decoration without a colour, the run's decorations share one colour (that of a decoration inherited from outside the mark, else the marked text's colour). `toCss` writes `--md-highlight-fg` as `var(--md-fg)`, or as the `highlightStyle` colour when it sets one. |
| `MarkdownBlockMetrics` | `const MarkdownBlockMetrics(...)`, `minNestedContentEm` (`12.0`), `effectiveMinNestedContentWidth(fontSize, {textScaler})`, `copyWith(...)`, `lerp(a, b, t)` | Spacing, border width, rule thickness, callout geometry, and minimum nested content width (`minNestedContentEm`, expressed in em multiples of the scaled body font size so deeply nested blockquotes, alerts, lists, and definition lists keep full per-level indentation and scroll sideways only at the level where remaining content width falls below the threshold) for headings, thematic breaks, blockquotes, alerts, lists, definition lists, and footnotes (`footnoteTrailingWrapTopGap`, `2.0`, is the gap above a footnote's back-link line when its last block is not a paragraph). A blockquote whose first or last visible content is a blockquote leaves its `blockquotePaddingVertical` at that edge to the inner blockquote, directly or through lists, aligned blocks, HTML blocks, the top of a footnote definition and the end of a definition list, and past visually empty blocks such as comments, so nested quote bars start and end together. A width of 0 draws no line. |
| `MarkdownListMetrics` | `const MarkdownListMetrics(...)`, `scaleFactorFor`, `effectiveCheckboxSize`, `effectiveUnorderedMarkerWidth`, `effectiveMarkerGap`, `orderedMarkerWidth(...)`, `copyWith(...)`, `lerp(a, b, t)` | Ordered, unordered, and task-list marker alignment, spacing, bullet geometry, and optional font-size scaling. An unordered marker is a painted disc, circle or square (disc at the top level, circle one list deep, square deeper, every ancestor list and a footnote definition counting as a level) in a column `effectiveUnorderedMarkerWidth` wide; the shape's size comes from the marker text's ascent, not from these metrics: about a third of the ascent across, centred a third of the ascent above the item's first baseline. A checkbox border or checkmark width of 0 draws no line. |
| `MarkdownTableMetrics` | `const MarkdownTableMetrics(...)`, `copyWith(...)`, `lerp(a, b, t)` | Cell padding, minimum column width (columns otherwise size by automatic table layout), grid border width, corner radius, zebra stripe alpha, and caption metrics. A width of 0 draws no line. |
| `MarkdownChromeMetrics` | `const MarkdownChromeMetrics(...)`, `copyWith(...)`, `lerp(a, b, t)` | Card, focus ring, code header, frontmatter card, `<details>` disclosure chevron, `<figure>`, display math, inline code, `<kbd>`, inline math, script offset, footnote reference, image placeholder, Mermaid card/toolbar/viewer (`mermaidZoomStep` `1.25`, `mermaidMaxZoom` `4.0`, `mermaidControlSize` `28.0`, `mermaidControlGap` `2.0`, `mermaidViewerInset` `24.0`, and `mermaidViewerBarrierAlpha` `0.85`; a diagram card that can show controls is at least one control row tall, and there is no Mermaid scale floor, so a diagram always scales down to fit its column), and horizontal scrollbar (`scrollbarThickness`, `scrollbarRadius`, `scrollbarMinThumbLength`, `scrollbarMainAxisMargin`, `scrollbarCrossAxisMargin`, `scrollbarTopSpacing`, `scrollbarThumbIdleAlpha`, `scrollbarThumbHoverAlpha`, `scrollbarThumbDragAlpha`, `scrollbarTrackHoverAlpha`, and `scrollbarKeyboardStep`, which sets both the horizontal keyboard scroll step and the diagram viewer pan step) geometry and opacity metrics. A width of 0 draws no line. |
| `MarkdownAlertPalette` | `const MarkdownAlertPalette({required note, required tip, required important, required warning, required caution})`, `.light()`, `.dark()`, `forKind(AlertKind)`, `copyWith(...)`, `lerp(a, b, t)` | Color palette mapping all five GitHub `AlertKind` severities (`note`, `tip`, `important`, `warning`, `caution`). |
| `MarkdownAlertColors` | `const MarkdownAlertColors({required border, required background, required foreground})`, `copyWith(...)`, `lerp(a, b, t)` | Border, background tint, and icon/title foreground triple for a single GitHub alert level. |

| Light Theme (`MarkdownThemeData.light()`) | Dark Theme (`MarkdownThemeData.dark()`) |
| :---: | :---: |
| ![Light-theme MarkdownView showcase rendered with MarkdownThemeData.light()](../packages/markdown_engine_flutter/screenshots/showcase_light.png) | ![Dark-theme MarkdownView showcase rendered with MarkdownThemeData.dark()](../packages/markdown_engine_flutter/screenshots/showcase_dark.png) |

#### Differences From GitHub

The standard is what GitHub draws: `MarkdownOptions.github()` follows GitHub's file view and `MarkdownOptions.githubComment()` follows comments, and both read raw HTML as GitHub does. The default theme is the engine's own design; each look row names its recipe, and there is no GitHub theme preset. Every other row is a deliberate difference or a known limitation, each pinned by a test.

##### Look

| Id | Construct | GitHub's stylesheet | Default theme | To draw GitHub's look |
| :--- | :--- | :--- | :--- | :--- |
| `footnote-section` | Footnote section size and colour | `.footnotes { font-size: 12px; color: var(--fgColor-muted); border-top: 1px solid var(--borderColor-default); }` | `blockMetrics.footnoteFontScale` (`0.9`), `footnoteForeground` (`null`) (`foreground` `#0F172A` in `MarkdownThemeData.light()`), `blockMetrics.footnoteRuleThickness` (`1.0`), `blockMetrics.footnoteRuleTopPadding` (`8.0`), `blockMetrics.footnoteRuleBottomPadding` (`10.0`) | `blockMetrics: MarkdownBlockMetrics(footnoteFontScale: 0.75)`, `footnoteForeground: theme.muted` |
| `details` | `<details>` card, chevron, summary padding, and body inset | `details summary { cursor: pointer; }`, `summary { display: list-item; }` (disclosure triangle, weight `400`, flush body, no border) | `chromeMetrics.cardBorderWidth` (`1.0`), `chromeMetrics.cardBorderRadius` (`8.0`), `chromeMetrics.detailsSummaryPaddingHorizontal` (`12.0`), `chromeMetrics.detailsSummaryPaddingVertical` (`10.0`), `chromeMetrics.detailsChevronWidth` (`18.0`), `chromeMetrics.detailsChevronGap` (`4.0`), `chromeMetrics.detailsBodyPadding` (`12.0`) | Partial: `chromeMetrics: MarkdownChromeMetrics(cardBorderWidth: 0, cardBorderRadius: 0, detailsSummaryPaddingHorizontal: 0, detailsSummaryPaddingVertical: 0, detailsBodyPadding: 0)` (`cardBorderWidth` is shared by every card; the `▸`/`▾` chevron box is fixed) |
| `ordered-markers` | Nested ordered list markers and `)` delimiter | `ol ol, ul ol { list-style-type: lower-roman; }`, `ol ol ol, ol ul ol, ul ol ol, ul ul ol { list-style-type: lower-alpha; }` | `listMetrics.orderedMarkerMinWidth` (`26.0`), `listMetrics.orderedMarkerCharWidthFactor` (`0.65`) (decimal numerals at every depth, `.` and `)` kept) | Not adjustable |
| `display-math` | Display math block container | `math-renderer.js-display-math { display: block; text-align: center; }` (centred formula, no card) | `chromeMetrics.mathBlockBackgroundAlpha` (`0.7`), `chromeMetrics.mathBlockPaddingHorizontal` (`14.0`), `chromeMetrics.mathBlockPaddingVertical` (`12.0`), `chromeMetrics.cardBorderWidth` (`1.0`), `chromeMetrics.cardBorderRadius` (`8.0`) | `chromeMetrics: MarkdownChromeMetrics(mathBlockBackgroundAlpha: 0, mathBlockPaddingHorizontal: 0, mathBlockPaddingVertical: 0, cardBorderWidth: 0)` (`cardBorderWidth` is shared by every card), or builder: `mathBlockBuilder` |
| `alerts` | GitHub alert callout tint, radius, padding, and icon badge | `.markdown-alert { padding: 8px 16px; border-left: .25em solid var(--borderColor-default); }`, `.markdown-alert .markdown-alert-title { font-weight: 500; }` | `blockMetrics.alertBorderWidth` (`4.0`), `blockMetrics.alertBorderRadius` (`8.0`), `blockMetrics.alertPaddingStart` (`14.0`), `blockMetrics.alertPaddingEnd` (`14.0`), `blockMetrics.alertPaddingTop` (`10.0`), `blockMetrics.alertPaddingBottom` (`12.0`), `blockMetrics.alertIconBadgeSize` (`20.0`), `blockMetrics.alertIconBadgeFillAlpha` (`0.18`), `blockMetrics.alertHeaderGap` (`8.0`), `blockMetrics.alertTitleFontScale` (`0.94`), `blockMetrics.alertBodySpacing` (`8.0`) | Partial: transparent `MarkdownAlertColors.background`, `blockMetrics: MarkdownBlockMetrics(alertBorderRadius: 0, alertPaddingTop: 8, alertPaddingBottom: 8, alertPaddingStart: 16, alertPaddingEnd: 16, alertIconBadgeFillAlpha: 0)` (title weight `700` and badge glyph are fixed; Octicons use builder: `alertBuilder`) |
| `html-dl` | HTML `<dl>` term style and `<dd>` leading bar | `dl dt { font-style: italic; font-weight: 600; }`, `dl dd { padding: 0 16px; margin-bottom: 16px; }` | `blockMetrics.definitionIndent` (`16.0`), `blockMetrics.definitionTopSpacing` (`4.0`), `blockMetrics.definitionBarWidth` (`2.0`), `blockMetrics.definitionContentPaddingStart` (`10.0`), `blockMetrics.definitionGroupSpacing` (`10.0`) | Partial: `blockMetrics: MarkdownBlockMetrics(definitionBarWidth: 0, definitionContentPaddingStart: 0, definitionIndent: 16, definitionGroupSpacing: 16)` (term italic/weight `600` uses builder: `definitionListBuilder`) |
| `image-fallback` | Refused, local, or broken image fallback | Browser alt text inline in the surrounding text style | `chromeMetrics.imagePlaceholderPaddingHorizontal` (`12.0`), `chromeMetrics.imagePlaceholderPaddingVertical` (`10.0`), `chromeMetrics.imagePlaceholderTitleFontScale` (`0.88`), `chromeMetrics.imagePlaceholderSubtitleFontScale` (`0.78`), `chromeMetrics.cardBorderRadius` (`8.0`), `chromeMetrics.cardBorderWidth` (`1.0`) | Builder: `imageRequestBuilder` (reads `request.refusal` and `request.textStyle`) |
| `multline` | `\begin{multline}` width and indentation | MathJax `multlineWidth: '100%'`, `multlineIndent: '1em'` | `chromeMetrics.mathBlockPaddingHorizontal` (`14.0`) (intrinsic `TexMath` `multline` width centred in card) | Not adjustable |
| `list-indent` | List marker gutter and task checkbox sizing | `ul, ol { padding-left: 2em; }`, `.task-list-item-checkbox { margin: 0 .2em .25em -1.4em; }` (~13 px checkbox in 2em gutter) | `listMetrics.unorderedMarkerWidth` (`18.0`), `listMetrics.orderedMarkerMinWidth` (`26.0`), `listMetrics.markerGap` (`8.0`), `listMetrics.checkboxSize` (`16.0`) | Partial: `listMetrics: MarkdownListMetrics(unorderedMarkerWidth: 24, orderedMarkerMinWidth: 24, markerGap: 8, checkboxSize: 13)` gives 32 px (`2em` at 16 px) for bullets and `1.`–`9.` (`10.` widens the column), with a task item's text fixed at `checkboxSize + markerGap` (21 px) |
| `inline-code` | Inline code scale, padding, and corners | `code, tt { padding: .2em .4em; font-size: 85%; background-color: var(--bgColor-neutral-muted); border-radius: 6px; }` | `chromeMetrics.inlineCodeFontScale` (`0.9`), `inlineCodeBackground` (`Color(0x1F818B98)`) in `MarkdownThemeData.light()` (`Color(0x33656C76)` in `MarkdownThemeData.dark()`), `chromeMetrics.codeBadgeBorderRadius` (`4.0`) (the default chip fill matches GitHub; text runs carry no inline padding or rounded corners) | Partial: `chromeMetrics: MarkdownChromeMetrics(inlineCodeFontScale: 0.85)` (run padding and corners are not adjustable) |
| `samp` | `<samp>` inline sample output | `samp { font-size: 85%; }` (monospace, no background) | `chromeMetrics.inlineCodeFontScale` (`0.9`), `inlineCodeBackground` (`Color(0x1F818B98)`) in `MarkdownThemeData.light()` (shares the inline-code style and chip fill) | Partial: `chromeMetrics: MarkdownChromeMetrics(inlineCodeFontScale: 0.85)` (background is shared with inline code) |
| `thematic-break` | Thematic break (`---`, `<hr>`) rule height and margin | `hr { height: .25em; margin: 24px 0; border: 0; }` | `blockMetrics.thematicBreakThickness` (`1.0`), `blockMetrics.thematicBreakVerticalPadding` (`8.0`) | `blockMetrics: MarkdownBlockMetrics(thematicBreakThickness: 4, thematicBreakVerticalPadding: 24)` |
| `figure-card` | `<figure>` and `<figcaption>` card | GitHub strips `<figure>` and `<figcaption>`, rendering a root `<img>` as `<p><img …></p>` and caption text bare | `chromeMetrics.figurePadding` (`12.0`), `chromeMetrics.figureCaptionTopSpacing` (`8.0`), `chromeMetrics.figureCaptionFontScale` (`0.88`), `chromeMetrics.cardBorderWidth` (`1.0`), `chromeMetrics.cardBorderRadius` (`8.0`) (drawn when `resolveHtml` is `false` or `htmlTagSet` is `MarkdownHtmlTagSet.engine`) | `MarkdownOptions.github()` (or `MarkdownOptions(resolveHtml: true)` with the default `MarkdownHtmlTagSet.github`) |
| `headings` | Heading font scales (`h1`–`h6`) and weight | `h1..h6 { font-weight: 600; line-height: 1.25; }`, scales `2` / `1.5` / `1.25` / `1` / `0.875` / `0.85` em (`h6` muted) | `h1Scale` (`2.0`), `h2Scale` (`1.6`), `h3Scale` (`1.35`), `h4Scale` (`1.15`), `h5Scale` (`1.0`), `h6Scale` (`0.9`), `headingFontWeight` (`FontWeight.w700`), `headingLineHeight` (`1.25`), `blockMetrics.headingDividerSpacing` (`6.0`), `blockMetrics.headingDividerThickness` (`1.0`) | `h1Scale: 2.0, h2Scale: 1.5, h3Scale: 1.25, h4Scale: 1.0, h5Scale: 0.875, h6Scale: 0.85, headingFontWeight: FontWeight.w600` (`h6` muted colour is fixed) |
| `code-blocks` | Fenced and indented code block card and header | `pre { padding: 16px; font-size: 85%; line-height: 1.45; background-color: var(--bgColor-muted); border-radius: 6px; }` (hover copy button, no header bar) | `codeFontSize` (`14.0`), `codeLineHeight` (`1.45`), `chromeMetrics.codeBodyPadding` (`12.0`), `chromeMetrics.codeHeaderPaddingHorizontal` (`12.0`), `chromeMetrics.codeHeaderPaddingVertical` (`6.0`), `chromeMetrics.cardBorderRadius` (`8.0`), `chromeMetrics.cardBorderWidth` (`1.0`) | Partial: `codeFontSize: 13.6`, `chromeMetrics: MarkdownChromeMetrics(codeBodyPadding: 16, cardBorderRadius: 6, cardBorderWidth: 0)` (`cardBorderWidth` is shared across cards; header removal uses builder: `codeBlockBuilder`) |
| `tables` | Table corner radius and cell padding | `table th, table td { padding: 6px 13px; border: 1px solid var(--borderColor-default); }` (square corners) | `tableMetrics.borderRadius` (`6.0`), `tableMetrics.cellPaddingVertical` (`8.0`), `tableMetrics.cellPaddingHorizontal` (`12.0`), `tableMetrics.borderWidth` (`1.0`) | `tableMetrics: MarkdownTableMetrics(borderRadius: 0, cellPaddingVertical: 6, cellPaddingHorizontal: 13)` |
| `frontmatter-card` | YAML and TOML frontmatter block | Repository file view renders YAML frontmatter as a `<table>` of keys and values | `chromeMetrics.frontmatterPadding` (`12.0`), `chromeMetrics.frontmatterBackgroundAlpha` (`0.65`), `chromeMetrics.frontmatterValueFontScale` (`0.85`), `chromeMetrics.cardBorderRadius` (`8.0`), `chromeMetrics.cardBorderWidth` (`1.0`) | Builder: `frontmatterBuilder` |
| `block-spacing` | Inter-block spacing and heading top margin | `p, blockquote, ul, ol, dl, table, pre, details { margin-bottom: 16px; }`, `h1..h6 { margin-top: 24px; margin-bottom: 16px; }` | `blockSpacing` (`12.0`), `blockMetrics.majorHeadingTopPadding` (`8.0`), `blockMetrics.minorHeadingTopPadding` (`4.0`) | Partial: `blockSpacing: 16` gives 16 px below blocks; headings take `blockSpacing` plus `majorHeadingTopPadding` / `minorHeadingTopPadding` rather than a standalone 24 px margin |
| `mark` | Marked text (`==text==`, `<mark>`) background fill | `mark { background-color: var(--bgColor-attention-muted); color: var(--fgColor-default); }` (`#fff8c5` light, `#bb800926` dark) | `highlightFill` (`Color(0x66FDE047)`) in `MarkdownThemeData.light()` (`Color(0x55CA8A04)` in `MarkdownThemeData.dark()`); marked text draws in the default `foreground` | `highlightFill: Color(0xFFFFF8C5)` in `MarkdownThemeData.light()` and `Color(0x26BB8009)` in `MarkdownThemeData.dark()` |

##### Reading

| Id | Input | GitHub | Engine | Pinned by |
| :--- | :--- | :--- | :--- | :--- |
| `toml-frontmatter` | Leading `+++` TOML block | The file view reads YAML frontmatter only and renders `+++` lines as a paragraph; comments read no frontmatter | `MarkdownOptions.github()` parses `+++` into a `FrontmatterNode` via the structured TOML parser and draws the frontmatter card; `MarkdownOptions.githubComment()` reads no frontmatter | Frontmatter test `[difference: toml-frontmatter]` |
| `image-only-gemoji` | `:octocat:` and other image-only gemoji shortcodes | Emits a remote `<img>` asset | Kept as literal `:octocat:` text so no network fetch occurs | Corpus fixture `emoji-image-only-octocat` |
| `empty-slug-heading` | A third heading whose GitHub slug is empty | Emits no permalink anchor | Generates deduplicated `-2` slug anchor | Corpus fixture `heading-slug-empty` |
| `list-flattening-edges` | Lists nested past ten levels of one kind (`MarkdownListNesting.github`), in three edge shapes | A parent item's trailing Markdown stays a bare sibling block; an 11th-level list inside a blockquote unwraps to bare `<li>` items; a raw HTML list at the top of an HTML block in an item is hoisted | Trailing Markdown joins the last hoisted item; a blockquote-hosted list stays a list; a raw HTML list inside an HTML block stays a list in place | Corpus fixtures `list-nesting-parent-tail`, `list-nesting-quote-host`, `list-nesting-html-top-in-item` (and `-comment` twins) |

##### Drawing

| Id | Construct | GitHub | Engine | Pinned by |
| :--- | :--- | :--- | :--- | :--- |
| `image-sources` | Remote, relative, and SVG images | Remote images proxy through Camo; relative paths resolve against the repository; SVG images render natively | `imagePolicy` defaults to `MarkdownImagePolicy.block` (showing the refusal card or delegating to `imageRequestBuilder`); relative paths and SVG render through the host's `imageBuilder` (showing the `"Local image"` card or decode-error card when unset, because the engine holds no base URI and Flutter's raster codecs do not decode SVG) | Widget test `[difference: image-sources]` |
| `image-link` | Standalone unlinked `<img>` outside `<picture>` | Wrapped in `<a target="_blank" rel="noopener noreferrer" href="…">` so clicking opens the image | Not wrapped in a link in the view or `toHtml()`; tap handling is opt-in through `imageBuilder` or `imageRequestBuilder`, and the corpus normaliser unwraps GitHub's lightbox link | Normaliser test `[difference: image-link]` |
| `kbd-box-cap` | `<kbd>` nested past two levels | Draws a bordered keycap box at every level | Draws up to two nested keycap boxes and renders deeper `<kbd>` content as inline text at non-compounding `kbdFontScale` | Widget test `[difference: kbd-box-cap]` |
| `image-x-height` | `<img align="absmiddle">` and `<img align="abscenter">` | Centres on half the font's x-height (~0.52 em in the system UI font) | Centres on `0.5 em` (`0.25 em` above the alphabetic baseline), CSS's fallback when font x-height is unavailable (~0.1 px at 16 px) | Widget test `[difference: image-x-height]` |
| `superscript-hit-row` | Shifted inline run (`<sup>`, `^…^`, `<sub>`, `~…~`, footnote reference) reaching outside its paragraph box | Hit-testable wherever the shifted inline box paints, including across adjacent block margins | Hit-testable outside the paragraph box only inside its block's row where every ancestor box between the row and the paragraph contains the point | Widget test `[difference: superscript-hit-row]` |
| `footnote-arrow-font` | Footnote back-link arrow (`↩`, `U+21A9`) | `font-family: monospace` on `.footnote-backref` | Code font family with `defaultCodeFontFallback` and platform symbol faces (`Apple Symbols`, `Segoe UI Symbol`, `DejaVu Sans`, `Noto Sans Symbols 2`) inserted before `monospace`, so a host whose monospace font lacks `U+21A9` draws a monochrome arrow instead of a colour emoji or a missing-glyph box; a host with none of these faces draws the arrow its per-character fallback picks, as GitHub's `monospace` rule depends on the host too | Widget test `[difference: footnote-arrow-font]` |

##### Export

| Id | Construct | GitHub | Engine | Pinned by |
| :--- | :--- | :--- | :--- | :--- |
| `export-frontmatter` | Leading YAML frontmatter | File view renders a `<table>` of keys and values above the body; comments render `<hr>` and a setext heading | Extracted into `FrontmatterNode` (drawn as a card in the view) and omitted from `toHtml()` | Corpus fixtures `copy-frontmatter-and-footnote-backlinks`, `frontmatter-nested-yaml` |
| `export-footnote-ids` | Footnote element `id`s and `href`s | `user-content-fn-<label>-<32-hex>` with a per-render suffix, so a hand-written `#fn-<label>` link reaches nothing | Deterministic `fn-<label>` and `fnref-<label>` ids; a hand-written `#fn-<label>` link scrolls to the definition in the view | Normaliser and navigation tests `[difference: export-footnote-ids]` |
| `export-page-chrome` | Page and filter chrome added by github.com | Outer file-view `<div id="file"><article class="markdown-body">`, heading `<div class="markdown-heading">` and permalink Octicons, `<markdown-accessiblity-table>` and `role="table"`, alert title Octicons, `<math-renderer>`, PrettyLights `div.highlight` grammar-scope wrappers (`highlight-source-…` and diagram enrichment placeholders) and `snippet-clipboard-content` fence wrappers, Camo image rewrites and sized-image fallback styles, and footnote `sr-only` headings and `aria-*` attributes | Clean semantic HTML (`<h1>`, `<table>`, `<div class="markdown-alert">`, `<div class="math math-display">`, `<pre><code class="language-…">` keeping the fence info string, `<img src="…">`, `<section>`); the corpus verification normaliser strips GitHub's presentation chrome rule by rule | Normaliser tests `[difference: export-page-chrome]`; corpus fixture `fence-languages` |

##### Diagram limitations, as of pele_dart 1.13.0+1

| Id | Diagram | What may be seen |
| :--- | :--- | :--- |
| `diagram-c4-labels` | C4 | A relation label's backing hides part of its own arrowhead, another relation's line, or a boundary border. |
| `diagram-git-labels` | gitGraph | A commit label's backing hides part of a merge, branch, or cherry-pick connector. |
| `diagram-packet-labels` | packet | Field labels in one diagram are drawn at different sizes, narrow fields at smaller sizes. |
| `diagram-state-composite` | state | Transitions into and out of the same side of a composite state meet its border at one point. |
| `diagram-sequence-dividers` | sequence | The dividers of a nested `alt`/`par` frame are drawn solid, not dashed. |

`MarkdownThemeData.toCss()` writes every look default from the same token or design constant the Flutter views read, so an exported standalone page shows the same design.

### 7.3 Navigation, Reading Position, and Background Isolate Reader

| Symbol | Constructors / Key Members | Behavior |
| :--- | :--- | :--- |
| `MarkdownController` (state) | `MarkdownController({MarkdownDocument? initialDocument, MarkdownReadingPlace? initialPlace})`, `document`, `outline`, `parseCount`, `readingPlace`, `readingPlaceNotifier`, `showFrontmatter`, `scrollController` | `ChangeNotifier` tracking parsed document state, heading outline, parse telemetry, and isolated `readingPlaceNotifier` scroll updates. |
| `MarkdownController` (navigation) | `scrollToAnchor(slug, {duration, curve, revealCollapsed = false})`, `scrollToLine(line, {duration, curve, revealCollapsed = false})`, `jumpToPlace(place, {duration, curve})`, `lineOfPlace(place)` | Jumps to headings (honoring `document.options.headingSlugStyle`), `<a id>`/`<a name>`/`<a id href>`, container `id`, or footnote anchors, or source lines. Anchor keys keep their case once a leading `#` is removed and, when the document was parsed with `resolveHtml: true`, a lowercase `user-content-` prefix (with the default `false`, `user-content-` is an ordinary part of the slug); with `resolveHtml: true` the search also walks pre-resolved `HtmlBlockNode.resolvedBlocks`, and the first match in document order wins. Where author ids are lowercased (`resolveHtml: true` with `MarkdownSlugStyle.github`, as `.github()` and `.githubComment()` set; see section 6), a slug no anchor answers to is tried again lowercased, so `scrollToAnchor('Setup')` and a tap on `[x](#Setup)` reach the first `<a id="Setup">` or `<a id="setup">`. A target inside a closed `<details>` returns `false` unless `revealCollapsed` is `true`, which opens every closed enclosing disclosure first (a summary anchor leaves its own disclosure closed). `scrollToLine` resolves nested blocks and footnote definitions through `MarkdownDocument.blockPathAtLine`; `lineOfPlace` is its inverse. `jumpToPlace` puts a mounted block at `blockTop + offsetFraction * blockHeight` and reaches an unmounted block over several frames. A line inside a nested block lands at the line's fraction of its top-level block's lines, unless the view sets `MarkdownRenderOptions.alignNestedBlocks`: then the innermost built block that holds the line goes to the viewport top at the line's fraction of its own lines (a closed `<details>` standing in at its top), `readingPlace` names it through `MarkdownReadingPlace.nestedBlockId`, and `lineOfPlace(readingPlace)` is the jumped line. A slug jump scrolls the anchor's own box, so a nested heading's slug and its outline line land on the same pixel; with the option the slug jump also reports the nested place. A document that changes while a jump waits for a frame or animates resolves the target again: the anchor in the new document for `scrollToAnchor`, which scrolls on to wherever the anchor is in it, and the block's `blockId` for `jumpToPlace` and `scrollToLine`; a target that has left the document, or an anchor a closed `<details>` in the new document hides, stops the jump where it is with `false`, as does a document that changes during every one of four consecutive final `scrollToAnchor` scrolls. Interactive `#fragment`, footnote reference, and footnote back-reference taps pass `revealCollapsed: true`. |
| `MarkdownController` (virtualised lists) | `jumpToPlace`, `scrollToLine`, `lineOfPlace`, `scrollToAnchor` | With `virtualizeContainerItems`, a place inside a top-level list of at least 16 items names an item (`MarkdownReadingPlace.itemId`, `itemIndex`) and its `offsetFraction` is measured inside that item; with `alignNestedBlocks` it may also name a block nested in that item (`nestedBlockId`). `jumpToPlace` resolves `itemId`, then `itemIndex`, then bins a block-only fraction by item count (`floor(fraction * itemCount)`); `scrollToLine` and `lineOfPlace` map lines to and from items; `scrollToAnchor` mounts the item that holds the anchor. A controller whose view does not virtualise reads an item place as the fraction `(itemIndex + offsetFraction) / itemCount` of the list and reports no item fields. |
| `MarkdownController` (details) | `isDetailsOpen(blockId)`, `setDetailsOpen(blockId, isOpen)` | Owns the open state of Markdown and HTML `<details>` disclosures: the explicit state, else `DetailsBlockNode.initiallyOpen`. State follows a disclosure across incremental edits and streamed block-id changes and is dropped once the disclosure leaves `document`. |
| `MarkdownController` (find) | `find(pattern)`, `findTextOf(blockId)`, `findTextRevision` (`ValueListenable<int>`), `highlights` (`ValueListenable<MarkdownHighlights>`), `setHighlights(matches, {current})`, `clearHighlights()`, `revealMatch(match, {duration, curve})` | `find` searches each top-level block's find text (`findTextOf`, built or not, closed `<details>` included, frontmatter only while shown, zero-length matches skipped, no match across blocks; a `String` is literal and case-sensitive) and sets nothing. A block's find text starts from `renderedTextOf(block).text`, omits image and `<picture>` alt text regardless of image builders, omits raw `<q>` quotation marks with no edge, omits source text for built-in inline math, display math, and Mermaid diagrams (falling back to rendered source text when the built-in renderer is disabled or a custom math or diagram builder is configured), and blocks matches that strictly cross `<kbd>`, image, formula, or diagram edges. `findTextOf(blockId)` returns that searched string (or `null` for an unknown id), and `findTextRevision` increments when an attached view's drawing configuration changes independently of `document` (dropping stale highlights so callers re-run `find`; when multiple views share one controller, `find` follows the last recorded drawing choice). `setHighlights` paints the matches on mounted and later-mounted blocks with `MarkdownThemeData.findMatchColor` and `currentFindMatchColor`; matched glyphs and their underline, strikethrough or dotted line draw in black or white by `markdownTextOnFill`, against the find fill composited over what lies behind the text: the span's own fill (inline code, mark), the fills painted between the text and its block's host (code cards, quotes, alerts, table header and stripe rows, and a consumer builder's `DecoratedBox` or `Container(decoration:)` colour) and `effectivePageBackground`, and a find fill with alpha 0 leaves the text colour alone. A `ColoredBox` or `Container(color:)`, a consumer `Table`'s row decorations, `MarkdownBlockDecorations` and anything above the block's host are not read; the page colour comes from the theme. In light themes all matched text draws in black. Under a selection the match fill stays visible, drawn over the selection, and a selected matched glyph takes the rule's colour against the find fill over the selection composited on what lies behind the text, so matched text keeps its contrast where a selection covers it; a selection changes no span and no layout. `setHighlights` repaints a block when its matches, the current match or its theme change: a block whose matches are unchanged and that holds neither the old nor the new current match is not painted again, and a theme change repaints the block's fills and matched text colours on the next frame. The highlights are dropped when a block's content identity or `findTextRevision` changes, and ranges outside a block's find text are ignored. `revealMatch` maps find offsets to rendered offsets, returns a `MarkdownRevealResult` (`notFound`, `cancelled`, `blockReached`, `matchShown`), and scrolls overflowing tables, code blocks, and deeply nested containers horizontally in either direction (including back toward the start edge) to bring the match rectangle into view; a document change while it waits for a frame finds the block again by id, and a block that has left the document or whose content or find revision changed ends the reveal with `notFound`. A navigation started during the reveal, its first frame included, ends it with `cancelled`. |
| `MarkdownTextMatch` | `const MarkdownTextMatch({required blockId, required start, required end})` | A range of `controller.findTextOf(blockId)` for the top-level block `blockId`, in UTF-16 code units (equal to `renderedTextOf(block).text` on plain prose blocks). |
| `MarkdownHighlights` | `const MarkdownHighlights({matches, current})`, `MarkdownHighlights.none` | The painted matches in document order and the current one. |
| `markdownTextOnFill` | `Color markdownTextOnFill({required Color fill, required Color surface})` | Returns opaque black or opaque white, whichever has the higher WCAG 2 contrast ratio with `fill` composited over `surface`; the result contrasts at least √21 ≈ 4.58:1 with the composite, which meets WCAG AA for body text. `surface` must be opaque (a translucent one fails an assertion in debug builds and is treated as opaque in release builds), so composite translucent layers first: text on a code view takes `markdownTextOnFill(fill: highlight, surface: Color.alphaBlend(theme.codeBackground, theme.effectivePageBackground))`. Where a translucent selection lies under the fill, pass the selection composited over the surface. |
| `MarkdownController` (visibility) | `visibleBlocks` (`ValueListenable<MarkdownBlockRange>`) | Half-open range of top-level blocks intersecting the viewport, notifying only when a block enters or leaves view. Reading it starts the tracking. |
| `MarkdownBlockRange` | `const MarkdownBlockRange({required startBlockIndex, required endBlockIndex})`, `MarkdownBlockRange.empty`, `isEmpty`, `isNotEmpty`, `length`, `contains(blockIndex)` | Immutable half-open index range `[startBlockIndex, endBlockIndex)` into `MarkdownDocument.blocks`. |
| `MarkdownBlockVisibility` | `const MarkdownBlockVisibility({required visibleBlocks, required child})`, `MarkdownBlockVisibility.of(context)`, `MarkdownBlockVisibility.maybeOf(context)` | Gives a builder the live `ValueListenable<MarkdownBlockRange>` of the enclosing `MarkdownView` or `SliverMarkdownDocument` without a `MarkdownController`; the lookup registers no rebuild dependency. Without a controller on the host, the first read starts the tracking, so the range is `MarkdownBlockRange.empty` until the frame after that read has registered the mounted blocks. |
| `MarkdownController` (lifecycle) | `attachScrollController(..., {owner, showFrontmatter})`, `detachScrollController(..., {owner})`, `updateDocument(...)`, `registerAnchor`/`unregisterAnchor`, `registerBlock`/`unregisterBlock` | Coordinates owner-scoped scroll listeners and mounted anchor/block tracking. |
| `MarkdownReadingPlace` | `const MarkdownReadingPlace({required int blockIndex, String? blockId, double offsetFraction = 0.0, String? itemId, int? itemIndex, String? nestedBlockId})`, `MarkdownReadingPlace.start`, `copyWith(...)` | Immutable reading position recording active top-level block index, stable `blockId`, and normalized `0.0..1.0` scroll progress. `itemId` and `itemIndex` name the item of a list virtualized by `MarkdownRenderOptions.virtualizeContainerItems`; `offsetFraction` is then measured inside that item, and both fields are `null` for any other block. `nestedBlockId` names a block nested in the place's block (or item), set by jumps on a view with `MarkdownRenderOptions.alignNestedBlocks`; `offsetFraction` is then measured inside it, a view without the option reads the place as its line, and a nested block that is not inside its block, or a place whose `blockId` names no block, reads as the start of the block it is read against. `copyWith` to another block drops the item and nested fields, and to another item drops `nestedBlockId`. A controller waiting to restore an `initialPlace` reports it with its item and nested fields. |
| `MarkdownDocumentReader` (lifecycle) | `MarkdownDocumentReader({engine, syncThreshold = defaultSyncThreshold, resolveInBackground = const {}, initialDocument})`, `defaultSyncThreshold` (4096), `update(source, {options, edit})`, `clear()`, `dispose()` | `ValueListenable<MarkdownDocument>` parsing short strings synchronously and offloading larger documents to `Isolate.run` with latest-wins coalescing. With an `edit` and a settled document, a short source, or a long source that `IncrementalMarkdownParser.plan` classifies as `MarkdownReparsePlan.incremental`, is parsed synchronously with `IncrementalMarkdownParser.parseIncremental`. Background parses and updates after an edit session are reconciled with `reconcileBlockIds`, so unchanged blocks keep their `blockId` and `contentIdentity`. Without an edit session a short update equals `MarkdownEngine.parse`. |
| `MarkdownDocumentReader` (state & telemetry) | `document`, `value`, `hasRead`, `isParsing`, `lastError`, `lastStackTrace`, `parseCount`, `backgroundParseCount`, `resolveInBackground` | Inspect current document, async parsing status, fallback errors, and parse telemetry. |

### 7.4 Built-In Renderers, Pluggable Builders, and Security Delegates

#### `MarkdownBuiltInRenderers` Lifecycle & Worker Pool Controls

When `usePersistentMermaidIsolate` is true (default), cold Mermaid compiles reuse 1 persistent pre-warmed primary isolate for sequential renders and lazily spawn auxiliary burst isolates up to `maxMermaidConcurrentWorkers` on concurrent load, tearing down idle burst isolates after 15 seconds (web targets fall back safely to `compute()`). Built-in Mermaid matches exact lowercase `mermaid` on raw `<pre lang="mermaid">` blocks and on fenced blocks under `MarkdownOptions.github()` and `MarkdownOptions.githubComment()`, while keeping case-insensitive fenced `mermaid` matching under other presets. See [diagram layout limitations](#differences-from-github) for known layout differences in `pele_dart 1.13.0+1`.

| Member | Signature / Type | Default & Behavior |
| :--- | :--- | :--- |
| `usePersistentMermaidIsolate` | `static bool` | `true` default. Setting `false` shuts down all active workers immediately and routes subsequent cold compiles to one-shot `compute()`. |
| `defaultMaxMermaidConcurrentWorkers` | `static int get` | Platform cap: `min(4, max(1, Platform.numberOfProcessors - 1))` on IO (1 primary + up to 3 burst) and 1 on web. |
| `maxMermaidConcurrentWorkers` | `static int` | Defaults to `defaultMaxMermaidConcurrentWorkers`. Throws `RangeError` if `< 1`; `1` disables burst workers; changing dynamically adjusts active/queued burst capacity. |
| `activeMermaidWorkerCount` | `static int get` | Current count of active or starting persistent primary and auxiliary burst isolates (`0` when stopped or on web). |
| `isMermaidWorkerActive` | `static bool get` | `true` when `activeMermaidWorkerCount > 0` (`false` on web). |
| `mermaidRenderTimeout` | `static Duration?` | `null` default (no timeout). Throws `RangeError` if `<= Duration.zero`; when exceeded on a dispatched diagram, kills the hung isolate, replaces a terminated persistent primary worker, and returns a non-cached fallback failure. |
| `warmUp()` | `static Future<void>` | Pre-loads `NewCMMath-Regular.otf` and primes `pele_dart` off the UI thread (spawning only the persistent primary isolate when enabled). |
| `configureCaches(...)` | `static void configureCaches({int? mathMaxEntries, int? mathMaxBytes, int? mermaidMaxEntries, int? mermaidMaxBytes})` | Tunes dual entry+byte LRU budgets (defaults: 1,024 entries / 8 MiB math; 128 entries / 16 MiB Mermaid), throwing `RangeError` if `<= 0` and evicting excess entries. |
| `resetCacheDefaults()` | `static void` | Restores default entry and byte budgets for both math and Mermaid caches, evicting excess entries. |
| `clearCaches()` | `static void` | Clears cached math display lists and compiled Mermaid payloads, resetting hit/miss counters. |
| `dispose()` | `static Future<void>` | Shuts down all active workers, cancels idle timers and pending one-shot compiles, and clears pending compile state without altering cache budgets, `maxMermaidConcurrentWorkers`, `usePersistentMermaidIsolate`, or `mermaidRenderTimeout`. |
| Math telemetry (`static int get`) | `mathLayoutCount`, `mathCacheHitCount`, `mathCacheLength`, `mathCacheBytes`, `mathMaxEntries`, `mathMaxBytes` | Live entry count, retained bytes, cache hit, and layout counters for built-in TeX math. |
| Mermaid telemetry (`static int get`) | `mermaidRenderCount`, `mermaidCacheHitCount`, `mermaidCacheLength`, `mermaidCacheBytes`, `mermaidMaxEntries`, `mermaidMaxBytes` | Live entry count, retained bytes, cache hit, and render counters for built-in Mermaid diagrams. |
| `debugForceAsyncMermaidInTests` | `static bool` (`@visibleForTesting`) | Forces background worker / `compute` compilation even under `TestWidgetsFlutterBinding`. |

#### Security Policies, Delegates & Callback Typedefs

| Symbol | Signature / Values | Behavior |
| :--- | :--- | :--- |
| `MarkdownImagePolicy` | `block`, `ask`, `load` | Controls whether remote/external images render a non-network placeholder (`block`, default), prompt for consent (`ask`), or load automatically (`load`). |
| `MarkdownBuilderDelegates` (policies) | `imagePolicy`, `remoteImagesApproved`, `onLoadRemoteImages`, `autoScrollToAnchors`, `urlPolicy` | Configures remote image consent (`MarkdownImagePolicy.block` default), automatic `#fragment` scrolling (`true`), and URI validation (`MarkdownUrlPolicy`). |
| `MarkdownBuilderDelegates` (builders) | `enableBuiltInMath`, `enableBuiltInMermaid`, `buildersReadPositionsLate`, `mathInlineBuilder`, `mathBlockBuilder`, `diagramBuilder`, `codeBlockBuilder`, `imageBuilder`, `alertBuilder`, `footnoteSectionBuilder`, `definitionListBuilder`, `frontmatterBuilder`, `abbrBuilder` | Controls built-in math/Mermaid opt-outs (`true` by default), opt-in custom-builder subtree reuse across span shifts (`buildersReadPositionsLate: false` by default), and custom block/inline widget overrides; hold `MarkdownBuilderDelegates` in `State` (or use `State` instance-method tear-offs, which compare equal with `==`) so block caches stay intact across parent rebuilds. Because an edited block between unchanged neighbours keeps its `blockId` (and list items and nested block-column children are keyed by `blockId`), the element and `State` of a widget returned by a node builder survive in-place edits to its block and move with its `blockId`-keyed item or nested child across sibling insertions or removals; a stateful builder widget must take the updated node in `State.didUpdateWidget` rather than reading it only in `State.initState`. |
| `MarkdownBuilderDelegates` (block decorators) | `alertBuilder`, `footnoteSectionBuilder`, `definitionListBuilder`, `frontmatterBuilder`, `abbrBuilder` | All default to `null`. Each replaces only the chrome of its node: the alert builder returns the whole alert around the engine-built body, the footnote-section and definition-list builders arrange engine-built notes and groups (anchor targets, back-links and nested scopes stay inside them), the frontmatter builder replaces the card (never called when `showFrontmatter` is `false`), and the abbreviation builder wraps the engine-built label, and its widget is drawn as one atomic inline placeholder in place of the in-run dotted text and its tooltip (a raw HTML `<abbr title>` pair reaches it as a synthetic `AbbrInlineNode`). The engine adds no `Semantics` around the result of the alert, footnote-section, definition-list or frontmatter builder, so such a builder supplies its own label; around the abbreviation builder's result it puts one node with the abbreviation's text as the label and its title as the tooltip, excluding the builder's own semantics. They run at build time and count as consumer builders for `buildersReadPositionsLate`. |
| `MarkdownBuilderDelegates` (omitted content) | `omissionBuilder` | Defaults to `null`. When set, the views draw its widget in place of each default omitted-content notice, calling it once per notice in drawing order ([Omitted Content](#omitted-content)); the engine wraps the result so it registers no selectable. It receives an omission, never a node, so it is not a consumer builder for `buildersReadPositionsLate`. |
| `MarkdownBuilderDelegates` (link and image policy) | `linkFilter`, `imageUrlPolicy`, `imageRequestBuilder`, `resolveImageUrlPolicy(options)`, `hasImageBuilder` | `linkFilter` (`MarkdownLinkFilter`) narrows which links are live on top of the effective `MarkdownUrlPolicy` (never widens it; applies to Markdown links, autolinks, HTML `<a href>` and math `\href`, at build and at tap; re-evaluated only when the delegates compare unequal). `resolveImageUrlPolicy` is the one owner of image-policy layering: `delegates.imageUrlPolicy`, then `delegates.urlPolicy`, then `MarkdownOptions.imageUrlPolicy`, then `MarkdownOptions.urlPolicy`; render-time policies outrank the document's, so the document's `imageUrlPolicy` cannot widen what `delegates.urlPolicy` refuses. `hasImageBuilder` is `true` when `imageBuilder` or `imageRequestBuilder` is set. |
| `MarkdownBuilderDelegates` (links & helpers) | `onTapLink`, `onOpenWebLink`, `onTapMermaid`, `copyWith(...)`, `resolveUrlPolicy(fallback)`, `normalizeUrlDestination(destination)`, `isRemoteImageUrl(destination)` | Link tap callbacks, interactive Mermaid expand hook, URL normalization, and `isRemoteImageUrl` forwarding to `isRemoteImageAddress`. When `onTapMermaid` is set, tapping a compiled Mermaid diagram at fit and activating `"Expand diagram"` invoke it in place of the built-in modal expanded view (which otherwise pushes a `fitHeight` modal viewer over the themed page-background barrier with Copy and Close controls, drag/wheel/pinch zoom, `Escape` dismissal, and focus return); inline viewer controls stay active unless `MarkdownRenderOptions.diagramViewer` is `false`, and a diagram card is a keyboard Tab stop whenever it offers an action. A live link around an inline widget (an image, `<picture>`, math, `<kbd>`, `<sub>`/`<sup>` or `<abbr>`) is one node a screen reader activates with the link's action (`onTapLink`, `onOpenWebLink` or anchor scrolling), named by its content; a linked `<sub>` or `<sup>` is part of its link's text, a footnote reference inside a link is its own link node between the link's pieces, and the engine's own card for an image held back for approval inside a link is its own Tab stop between them. |
| `MarkdownMermaidDiagram` | `code`, `compiledBytes`, `svg`, `logicalSize`, `semanticsLabel`, `brightness` | Immutable compiled Mermaid payload handed to `onTapMermaid` carrying trimmed source, `vector_graphics` bytes, flattened SVG 1.1 markup, intrinsic viewBox size, accessible label, and theme brightness. |
| `MarkdownMathInlineBuilder` | `InlineSpan Function(BuildContext context, MathInlineNode node, TextStyle style, GestureRecognizer? linkRecognizer)` | Custom override for inline `$...$` / `\(...\)` math nodes (takes precedence over built-in `tex_math_flutter`), receiving `linkRecognizer` inside links. When configured, `MarkdownController.find` searches inline math rendered source text (`node.latex`) with atom edges at its ends. |
| `MarkdownMathBlockBuilder` | `Widget Function(BuildContext context, MathBlockNode node)` | Custom override for display `$$...$$` / `\[...\]` math blocks (takes precedence over built-in `tex_math_flutter`). When configured, `MarkdownController.find` searches display math rendered source text (`node.latex`) with atom edges at its ends. Under `resolveHtml`, when a display math block sits inside HTML inline formatting wrappers or an `<a href>`, the engine installs `DefaultTextStyle` carrying the inherited weight, slant, and text decoration (without overriding colour) and wraps the builder's output in the enclosing link target. |
| `MarkdownDiagramBuilder` | `Widget? Function(BuildContext context, CodeBlockNode node)` | Custom diagram builder checked before built-in Mermaid and `codeBlockBuilder`; returning `null` falls back to built-in Mermaid or code blocks. Because per-node `null` fallbacks cannot be known for unmounted blocks without a `BuildContext`, configuring `diagramBuilder` causes `MarkdownController.find` to search Mermaid fences by their rendered source text (even for fences where the builder returns `null`). Under `resolveHtml`, when a diagram block sits inside HTML inline formatting wrappers or an `<a href>`, the engine installs `DefaultTextStyle` carrying the inherited weight, slant, and text decoration (without overriding colour) and wraps the builder's output in the enclosing link target. |
| `MarkdownCodeBlockBuilder` | `Widget Function(BuildContext context, CodeBlockNode node)` | Custom renderer overriding the default fenced/indented code block widget. To draw code as the engine does, wrap a body wider than the column in `MarkdownHorizontalOverflowBox` with the view's theme and `renderOptions.horizontalScrollbar`; draw code text with `MarkdownRichText` with `codeTabStops: true` under the view's selection, so the engine finds, paints and reveals its matches. Under `resolveHtml`, when a code block sits inside HTML inline formatting wrappers or an `<a href>`, the engine installs `DefaultTextStyle` carrying the inherited weight, slant, and text decoration (without overriding colour) and wraps the builder's output in the enclosing link target. |
| `MarkdownHorizontalOverflowBox` | `const MarkdownHorizontalOverflowBox({Key? key, EdgeInsetsGeometry? padding, TextDirection? textDirection, required MarkdownThemeData theme, required bool showScrollbar, double? focusBorderRadius, required Widget child})` | The box the engine draws its code blocks in. It lays out `child` with unbounded width, so a line keeps its full width and the box scrolls sideways instead of wrapping. Under a bounded parent width, `child` receives the box's padded inner width as `minWidth` (and `0` under an unbounded parent), so content aligned to the end edge meets that edge without widening intrinsic-width queries; both `minIntrinsicWidth` and `maxIntrinsicWidth` equal `child`'s unwrapped max-content width plus horizontal padding, so a box in a table cell widens its column rather than wrapping. While `child` fits, the box adds no clip layer, scrollbar, focus node or gesture recognizer. While it overflows, the box clips `child` to its padded width, draws a scrollbar in the colours and geometry of `theme` in clearance reserved below `child` (when `showScrollbar` is `true`), scrolls on trackpad pans, touch drags, horizontal and Shift-held wheel events and scrollbar drags, takes `Tab` focus and scrolls one keyboard step on ArrowLeft and ArrowRight, exposes horizontal scroll semantics, scrolls a selection endpoint dragged past either edge into view, and scrolls a descendant's rectangle into view on `showOnScreen`, as `MarkdownController.revealMatch` does; when `child` narrows, the offset clamps to the new extent. `theme` and `showScrollbar` are required because a `MarkdownView` installs no `MarkdownTheme` for its builders: pass the view's theme and its `renderOptions.horizontalScrollbar`, so the box matches the view that holds it. `textDirection` takes the text direction `child` lays out in, defaulting to the ambient `Directionality`, then `TextDirection.ltr`; `focusBorderRadius` rounds the focus ring. |
| `applyMarkdownCodeTabStops` | `TextSpan applyMarkdownCodeTabStops(TextSpan span, {TextScaler textScaler = TextScaler.noScaling, TextDirection textDirection = TextDirection.ltr, TextAlign textAlign = TextAlign.start})` | Draws each tab in code text to the next multiple of eight space advances, as `tab-size: 8` does in a browser. `span` is the span exactly as it will be laid out, with its root carrying the effective style and any text-spacing override already merged; the space advance counts the root's letter and word spacing, and a stop closer than half a `0` advance is skipped. A span with no tab is returned itself; otherwise the result keeps the same text, tabs included, with each tab its own leaf whose letter spacing (negative when the stop is near) ends it at its stop, so selection, caret and highlight boxes cover the gap. Stops are measured from where each line starts. The layout draws a line aligned to the left half its first character's letter spacing in from the left edge, and a line aligned to the right or the centre keeps that inset only while it fills the width it is laid out at, so `textAlign` and `textDirection` choose how a tab that starts a line is spaced: in a left-to-right paragraph aligned to the left (`start`, `left`, `justify`) it draws from about a third of the way to its stop while the text after it meets the stop; otherwise it runs from the line's start to its stop, and a right-to-left line aligned to the left (`left`, `end`) sits half the tab's letter spacing in from its left edge. The layout leaves the inset out of the paragraph's widths, so a line aligned to the left that starts with a tab reaches that far past the reported width, and a line aligned otherwise that fills the paragraph keeps the inset; a painter that lays the result out gives it room, lines aligned to the left at the right edge of the farthest glyph and lines aligned otherwise at a finite width wider than the widest line, as `MarkdownRichText.codeTabStops` does with its own alignment and direction. A tab's start is computed for printable ASCII in a monospace face and otherwise measured from one cached layout of its line, as the function's documentation sets out; caches clear when the system fonts change. Call it for text a builder lays out in its own painter; text laid out through `MarkdownRichText` sets `codeTabStops` instead. Inline code, and `<code>` and `<tt>` text, take the same stops in prose, measured from the start of the line. |
| `MarkdownRichText.codeTabStops` | `bool codeTabStops = false` on `MarkdownRichText` and `MarkdownRichText.rich` | When `true`, the widget applies `applyMarkdownCodeTabStops` to its span after merging the `MediaQuery` text-spacing overrides, with its resolved text scaler, direction (`textDirection`, else the ambient `Directionality`, else left-to-right) and alignment. This is the one place the two meet in that order, since an override merged after the tab stops would replace each tab's letter spacing, so a builder that lays code text out through `MarkdownRichText` sets the flag and does not call the function. The paragraph's layout, intrinsic widths and dry layout hold each line the layout insets by half its first character's letter spacing, such as a line that starts with a tab. |
| `MarkdownAlertBuilder` | `Widget Function(BuildContext context, AlertNode node, Widget body)` | Draws a whole alert; `body` is the engine-built column of its children. Called only for an `AlertNode`. |
| `MarkdownFootnoteSectionBuilder` | `Widget Function(BuildContext context, FootnoteSectionNode node, List<Widget> notes)` | Draws the footnote section around one engine-built note per definition; not called without definitions. |
| `MarkdownDefinitionListBuilder` | `Widget Function(BuildContext context, DefinitionListNode node, List<Widget> items)` | Draws a definition list around one engine-built widget per group; not called without groups. |
| `MarkdownFrontmatterBuilder` | `Widget Function(BuildContext context, FrontmatterNode node)` | Draws a shown frontmatter card. |
| `MarkdownAbbrBuilder` | `Widget Function(BuildContext context, AbbrInlineNode node, Widget child)` | Wraps the engine-built abbreviation label; the result is one atomic inline placeholder in place of the dotted in-run text and its tooltip. |
| `MarkdownOmissionBuilder` | `Widget Function(BuildContext context, MarkdownOmission omission)` | Draws the notice for content a limit left out of a block, in place of the default notice. |
| `MarkdownImageBuilder` | `Widget Function(BuildContext context, ImageNode node)` | Custom renderer invoked for images allowed by `imagePolicy` and `MarkdownUrlPolicy`; runs after `imageRequestBuilder` returns `null`. The engine places its output by `align` but does not size it; the builder sizes its child with `sizeMarkdownImage`. Inside a live link its output takes part in the link's semantics node as the `MarkdownImageRequestBuilder` row describes; this builder is not told whether the image is linked. Images contribute no characters to `MarkdownController.find` regardless of whether an image builder is configured. |
| `MarkdownImageRequestBuilder` | `Widget? Function(BuildContext context, MarkdownImageRequest request)` | Called for every image, refused ones included; `null` continues with `imageBuilder` (drawn images) or the engine placeholder (refused images). The engine places its output by `align` but does not size it; the builder sizes its child with `sizeMarkdownImage`. Inside a live link its output is part of the link's one semantics node: its labels name the link; its flags join the link's, so an `Image` with a `semanticLabel` brings the image flag, which some platforms announce instead of the link; and a control inside it gets no node of its own, so activating it follows the link. The one exception is a `<sub>` or `<sup>` in a link that also holds a footnote reference or an image held back for approval that the engine draws its own card for: that link's node does not merge, so those controls keep their nodes, the output's plain labels still name the link, and a node the output forms itself (a `Semantics(container: true)`, a control) stays a node of its own inside the link's node. A builder that draws a linked image names it with a plain label, such as `Semantics(label: ...)` over an `Image` with `excludeFromSemantics: true`, and reads `linkDestination` to know it is linked. Images contribute no characters to `MarkdownController.find` regardless of image policy or builder output. |
| `MarkdownImageRequest` | `node`, `destination`, `linkDestination`, `refusal`, `widthFraction`, `textStyle` | The synthetic `ImageNode` (for `<picture>`), the policy-judged destination, the enclosing live link's destination (set inside a `<sub>` or `<sup>` in a link too; the builder's output then takes part in the link's semantics node as the `MarkdownImageRequestBuilder` row describes), why the engine would not draw it, and the percentage width as a fraction (`50%` is `0.5`, clamped to `1.0`; `0%`, `+50%` and plain numbers are `null`), which `sizeMarkdownImage` applies. `textStyle` is the resolved `TextStyle` of the text run or paragraph the image sits in (including heading scale, link colour, or container foreground and scale when the image stands alone in a block quote or footnote), set on every path that draws an image. |
| `sizeMarkdownImage` | `Widget sizeMarkdownImage(ImageNode node, Widget child, {MarkdownThemeData? theme})` | Sizes a builder's child in the whole GitHub file-view image box through the engine's render box: percentage widths take that share of the available width (keeping the natural width under an unbounded parent), and pixel widths or heights above 2000 scale down to at most 2000 (two bare integers scale proportionally, rounded; single or unit sides clamp independently). For an `http:` or `https:` address whose literal, non-case-folded host is neither `github.com` nor `gist.github.com`, or a `github.com` URL whose literal path starts with `/user-attachments/assets/` followed by a further segment, with two bare whole-number pixel sides after the clamp, the box keeps the attribute aspect ratio before and after decode and, when `theme` is supplied, paints `theme.effectiveImageBackground` under `theme.chromeMetrics.cardBorderRadius` rounded corners and clips `child` to the same rounded rectangle (without `theme`, no fill is drawn). For any other image, the box takes the attribute ratio before decode when both pixel sizes are set and the image's natural aspect ratio once decoded, with `height` acting as a maximum height rather than a fixed height (shrinking width to keep the aspect ratio when `height` alone binds). Every image box caps its width at the available width (`max-width: 100%`) and reports a min-content width of `0` so table columns shrink it; max-content width is the clamped pixel width when set, else the unbounded box width. Pass `child` with no pixel `width` or `height` of its own and with `fit: markdownImageFit(request.node)`, sizing under incoming constraints like `RenderImage`. It sizes only: a standalone image paragraph places builder output by `align`. Wrap a child once, and only the image the builder draws (`refusal` is `null`) to match the engine's refusal placeholder handling. |
| `markdownImageFit` | `BoxFit markdownImageFit(ImageNode node)` | Returns the `BoxFit` (`BoxFit.contain`) the engine draws an image with inside its resolved image box, for image builders pairing with `sizeMarkdownImage`. |
| `MarkdownImageRefusal` | `disallowedUrl`, `remoteBlocked`, `remoteNeedsApproval` | Reasons reported on `MarkdownImageRequest.refusal`. |
| `MarkdownLinkFilter` | `bool Function(String destination)` | Pure, cheap predicate returning `false` to refuse a link destination. |
| `MarkdownLinkTapCallback` | `void Function(String destination, String? title)` | Callback fired when a user taps any policy-allowed link destination. |
| `MarkdownWebLinkCallback` | `void Function(Uri uri)` | Callback fired when a user taps a policy-allowed `http` or `https` web URI. |
| `MarkdownMermaidTapCallback` | `void Function(BuildContext context, MarkdownMermaidDiagram diagram)` | Callback fired when a user taps a compiled built-in Mermaid diagram at fit or activates its `"Expand diagram"` action in place of the built-in modal expanded view (with barrier, Copy and Close header, drag/wheel/pinch gestures, `Escape` dismissal, and focus return); inline viewer controls stay active unless `MarkdownRenderOptions.diagramViewer` is `false`, and the diagram card stays a keyboard Tab stop with `"Expand diagram"` and `"Copy Mermaid source"` controls whenever `onTapMermaid` is set. |

```dart
import 'dart:async' show unawaited;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

Widget buildIntegratedMarkdownView(
  BuildContext context,
  MarkdownController controller,
  String source,
) {
  // Optional warm-up pre-loads NewCMMath-Regular.otf and primes pele_dart.
  unawaited(MarkdownBuiltInRenderers.warmUp());

  return MarkdownTheme(
    data: MarkdownThemeData.fromTheme(context),
    child: MarkdownView(
      source, // Renders all 23 extensions, TeX math & Mermaid out of the box.
      controller: controller,
      delegates: MarkdownBuilderDelegates(
        imagePolicy: MarkdownImagePolicy.ask,
        onTapLink: (String destination, String? title) {
          // `#anchor` fragments auto-scroll automatically (`autoScrollToAnchors: true`);
          // handle relative documents or custom destinations here.
        },
        onOpenWebLink: (Uri uri) {
          // Open validated http/https links externally.
        },
        onTapMermaid: (BuildContext ctx, MarkdownMermaidDiagram diagram) {
          // Present an interactive zoom/export dialog using diagram.compiledBytes or diagram.svg.
        },
        // Optional override for custom non-Mermaid fences; returning null preserves
        // built-in pele_dart rendering for `mermaid` blocks.
        diagramBuilder: (BuildContext ctx, CodeBlockNode node) {
          if (node.language == 'graphviz') {
            return Text('Custom diagram (${node.literal.length} chars)');
          }
          return null;
        },
      ),
    ),
  );
}
```

An image builder that matches the engine's GitHub file-view image box wraps the image it draws in `sizeMarkdownImage` with `markdownImageFit` and no pixel `width` or `height` on the child:

```dart
MarkdownBuilderDelegates(
  imageRequestBuilder: (BuildContext context, MarkdownImageRequest request) =>
      request.refusal != null
          ? null // The engine draws its placeholder.
          : sizeMarkdownImage(
              request.node,
              Image.network(
                request.destination,
                fit: markdownImageFit(request.node),
              ),
              theme: MarkdownTheme.of(context),
            ),
)
```

#### Inline Text Run, Footnote Back-Links & Abbreviations

**Line breaking around inline elements.** `<kbd>`, inline images, `<picture>`, inline math and an `abbrBuilder` widget are atomic inline boxes: a line may break before and after one, never inside it. Subscripts, superscripts (`<sub>`, `<sup>`, `~x~`, `^x^`), footnote references, footnote back-links, abbreviations and inline HTML anchors are text in the paragraph's run, so a line breaks around them only where the text allows (a reference stays on the line of the word before it), and their characters are selected, copied and found as text. A raised or lowered run keeps the line height of the line it is on, scales with the `TextScaler`, and is hit-tested where it is drawn inside its block's row.

**Footnote back-links.** A footnote's back-links (`↩`, then `↩2`, `↩3` for repeat references) follow its last paragraph after a space that collapses at a line break when that paragraph draws a line, an image-only paragraph included, and follow it with no space when it draws nothing; after a last block that is not a paragraph they are one line of their own, `MarkdownBlockMetrics.footnoteTrailingWrapTopGap` below it. The arrow is drawn at normal weight in the code font stack with the platform symbol faces `Apple Symbols`, `Segoe UI Symbol`, `DejaVu Sans` and `Noto Sans Symbols 2` before `monospace`; a host with none of them draws the arrow its per-character font fallback picks. The occurrence number is drawn raised in the note's body font at `MarkdownChromeMetrics.scriptFontScale`. `MarkdownThemeData.toCss()` writes the same fonts on `.footnote-backref` and `.footnotes ol ul { display: inline-block; }`.

**Abbreviations.** Without an `abbrBuilder`, an abbreviation is its text under a dotted underline in `MarkdownThemeData.muted`. Its title is the `tooltip` of the abbreviation's semantics node, and it shows under the abbreviation's range while a mouse hovers its text or after a touch or stylus long press on it, in an overlay styled from the ambient `TooltipTheme` (`decoration`, `textStyle`, `padding`, `margin`, `constraints`, `verticalOffset`, `preferBelow`, `textAlign`), falling back to a rounded pill in the theme's text colour; the next pointer down, a scroll, or the pointer leaving the abbreviation hides it. Inside a live link an abbreviation follows the link on a tap or a mouse click of any length and shows the link's click cursor; elsewhere the text cursor stays. The title shows only where an `Overlay` is present, and a paragraph without an abbreviation mounts no hover region or long-press recognizer for it.

**Accessibility.** Footnote references, back-links and text links with an action are link nodes that take keyboard Tab focus in reading order, one stop per link: Enter and Space follow them, a focus ring in `MarkdownThemeData.accent` is drawn around each line box of the focused range, and the range is revealed on focus. An HTML link around blocks (`<a href>` wrapping paragraphs, lists or other blocks) is one Tab stop and one link node holding the blocks' nodes, with its ring drawn around the blocks; a text link inside it takes no stop of its own. A formula inside a link takes no Tab stop of its own. A footnote reference is announced as `Footnote N`, a back-link as `Back to footnote reference N` (`N-M` for a repeat).

**Hostile-input bounds.** A paragraph gives shift geometry to at most `1,024` raised or lowered runs; later runs stay on the baseline as text. A paragraph gives focus nodes and semantics nodes to at most `1,024` inline controls; later controls keep their text, taps and cursors, and their text joins the plain semantics pieces. Past `32` nested `<sub>`, `<sup>` or titled `<abbr>` elements, the deeper ones are drawn in the run with no further script scale or shift and no title.

#### Inline Image Vertical Alignment & HTML `align`

`ImageNode.align` and `PictureInlineNode.align` keep the author's `align` attribute value as written (including case, unknown values, surrounding spaces, and `""`). By default, an inline raster image or `<picture>` sits with its bottom edge on the text line's alphabetic baseline, while an alt-text placeholder card forwards its text baseline so its label aligns with the surrounding line. Under `MarkdownOptions.resolveHtml`, the Flutter views match the eleven HTML `<img>` `align` keywords without regard to ASCII case (with no trimming):

| `align` Keyword | Placement |
| :--- | :--- |
| Unset, unknown, `baseline`, `bottom` | Bottom edge on the alphabetic baseline (alt-text cards keep their text baseline). |
| `texttop` | Top edge at the run font's ascent (`baseline - ascent`). |
| `middle`, `center` | Vertical midpoint on the alphabetic baseline. |
| `absmiddle`, `abscenter` | Vertical midpoint half an x-height (`0.25em`, taking `1ex = 0.5em`) above the alphabetic baseline. |
| `top` | Top edge at the line box's top. |
| `absbottom` | Bottom edge at the line box's bottom. |
| `left`, `right` | Standalone image paragraphs place the image physically at that edge; non-standalone inline occurrences fall back to baseline placement. |

When a line holds `top` or `absbottom` images, the paragraph runs a two-pass line-box probe and grows each line's baseline-relative ascent `A` and descent `D` to its aligned boxes, with the tallest box claiming the line first and boxes of equal height claiming it in document order: a `top` box of height `h` sets `D = h - A` when `A + D < h`, and an `absbottom` box sets `A = h - D` when `A + D < h`, before placing each `top` box at `baseline - A` and each `absbottom` box at `baseline + D - h`. Paragraphs without `top` or `absbottom` images skip the probe.

See [`packages/markdown_engine_flutter/README.md`](../packages/markdown_engine_flutter/README.md) and the [Flutter example app](https://github.com/tkinnis/markdown_engine/blob/main/packages/markdown_engine_flutter/example/lib/main.dart) for complete interactive Flutter examples.
