## Unreleased

### Added

- **Block Identity & Memoized Structural Content Hashing**: Added `MarkdownBlockNode.contentIdentity` (`Object` content token where a fresh node is its own identity, shifted and rebound copies carry their source's identity, and a reconciled block whose content changed keeps its `blockId` while taking itself as a fresh identity) and `MarkdownBlockNode.contentHash` (lazy structural hash across all 18 block subtypes excluding `SourceSpan`s, source offsets, and `blockId`s, cached in an `Expando` keyed by `contentIdentity`).
- **Linear-Time Block, List-Item & Footnote Reconciliation (`reconcileBlockIds`)**: Added `reconcileBlockIds(previous, next)` to match top-level blocks, `ListItemNode`s, item children, and footnotes in linear time by prefix, suffix, and cursor-indexed `contentHash` buckets, pairing modified lists on shared items and modified items or footnotes when at least half of their child blocks match while reserving all preserved IDs (including uncited footnotes) before allocating fresh `inc<gen>-<n>` IDs for unmatched nodes.
- **Dedicated Image URL Policy (`MarkdownOptions.imageUrlPolicy`)**: Added optional `imageUrlPolicy` (with `effectiveImageUrlPolicy` falling back to `urlPolicy` when `null`) honoured across inline Markdown/reference/HTML images, `<picture>` `<img src>` and per-candidate `<source srcset>` validation, `MarkdownDocument.remoteImageAddresses`, and `HtmlRenderer` (including sanitized raw HTML `<img>` and `<source>` attributes).
- **Windows Drive-Letter Path Option (`MarkdownUrlPolicy.allowDriveLetterPaths`)**: Added `allowDriveLetterPaths` (default `false`, preserving `0.2.1` evaluation when disabled) to admit local `[A-Za-z]:/` and `[A-Za-z]:\` paths (with a single path separator after `:`, excluding `[A-Za-z]://` and mixed-slash authority URIs) even under strict scheme allowlists.
- **Public Remote-Image Predicate (`isRemoteImageAddress`)**: Exported `isRemoteImageAddress(String)` as the single canonical remote/external image URI classifier across `markdown_engine` and `markdown_engine_flutter`.
- **Rendered Plain-Text Style (`MarkdownTextStyle`)**: Added `MarkdownTextStyle` (`source` default, `rendered` matching GitHub browser `innerText` copy semantics: soft breaks collapsed to single spaces, alert titles included, list markers, task checkboxes, footnote `'1. '` prefixes, and `<hr>` `'---'` rules omitted, frontmatter included when `showFrontmatter` is `true`, and `'↩'` / `'↩ ↩2'` footnote back-links preserved) on `MarkdownEngine.toPlainText` and `MarkdownDocument.toPlainText`, keeping AST node `toPlainText()` zero-argument on the `source` fast path and dispatching `rendered` to a dedicated walker.
- **Per-Block Rendered Text & Inline Map (`MarkdownDocument.renderedTextOf`)**: Added `MarkdownDocument.renderedTextOf(block)` returning `MarkdownRenderedText` (`text`, `blockSpan`, sorted `MarkdownRenderedSpan` slices naming the leaf inline node behind each, `spanAt`, `inlineAt`, and `inlinesInRange`), built in one walk of the block's subtree with no parse and nothing cached. `toPlainText(style: MarkdownTextStyle.rendered)` is the same walk without the map.
- **Lazy CRLF Source Offset Mapping (`sourceOffsetOf` & `normalizedOffsetOf`)**: Added `MarkdownDocument.sourceOffsetOf(int normalizedOffset)` and `MarkdownDocument.normalizedOffsetOf(int sourceOffset)` backed by a lazy `Int32List` `\r\n` position index (`O(1)` identity fast path on LF-only and bare-CR inputs, `O(log K)` binary search when `\r\n` pairs exist).
- **Logarithmic Nested Block Line Lookup (`blockPathAtLine` & `lineOf`)**: Added `MarkdownDocument.blockPathAtLine(int line)` (binary search over parse-time spans, `O(log N)` per level, across top-level blocks, nested containers including `AlertNode`, `DetailsBlockNode`, `FigureBlockNode`, and `AlignedBlockNode`, definition groups, and footnote definitions found by a linear pass per lookup, with no state kept between calls) and `MarkdownDocument.lineOf(blockPath, [fraction])` (reverse fractional 1-based line resolution in `O(depth)`). An alert body carried on in the marker paragraph starts on the line after the marker, the definitions carved from one paragraph get one line each aligned to the paragraph's last lines with the first also taking the term lines, and a line before a details or figure block's first child or after its last resolves to the container. A line inside no block resolves to the first block ending at or after it, or else to the last block; a line of `0` or less resolves as line `1`; a definition term line resolves to its first definition.

### Fixed

- **Unified Remote-Image Collector (`MarkdownDocument.remoteImageAddresses`)**: Routed `MarkdownDocument.remoteImageAddresses` through `isRemoteImageAddress`, `MarkdownOptions.effectiveImageUrlPolicy`, and per-candidate `<picture>` `<source srcset>` parsing, widening collected addresses beyond `http://`, `https://`, and `//` prefixes to include all policy-allowed external non-`data:` URI schemes (`ftp:`, `smb:`, `file:`, `mailto:`, single-letter authority URIs such as `x://host`, and custom RFC 3986 schemes), backslash and mixed-slash authority prefixes (`\\`, `/\`, `\/`), and individual remote candidate URLs inside multi-entry `<picture>` `srcset` attributes, while excluding `data:` URIs, `#fragment`s, relative paths (including literal `<...>`-prefixed destinations), and local Windows drive-letter paths (`[A-Za-z]:/` and `[A-Za-z]:\` with a single separator).
- **Shared `0.2.1` URL Normaliser & Per-Candidate `<picture>` `srcset` Validation**: Shared `stripControlAndWhitespaceForUrl` normalisation across `MarkdownUrlPolicy`, `isRemoteImageAddress`, and `MarkdownDocument.remoteImageAddresses` without unwrapping literal `<...>` destinations so every validated destination matches the emitted URL, and validated inline `<picture>` `<source srcset>` candidates (`url` plus optional descriptor) individually against `effectiveImageUrlPolicy` across parsing, `remoteImageAddresses`, and `HtmlRenderer`.

### Verification Corpus, Compatibility & Benchmark Gates

- **GitHub `/markdown` Oracle Corpus (`corpus/github/`)**: Added 95 Markdown input fixtures and `corpus/github/manifest.json` spanning `mode=markdown` and `mode=gfm` rendering probes, paired with `tool/capture_github_corpus.dart`, SHA-256 digest tracking in `REFERENCE.md`, and `tool/verify_spec.dart --github`.
- **Non-Breaking `0.2.1` Public API Gate (`tool/check_api_diff.dart`)**: Added `tool/api_baseline_0.2.1.json` and `tool/check_api_diff.dart` verifying zero removed exports, narrowed parameter signatures, or new subtypes on `sealed class MarkdownBlockNode` and `sealed class MarkdownInlineNode`.
- **Relative Benchmark Gate & Extended Workloads**: Added relative median checks against `tool/benchmark_baseline.json` on the matching idle reference host (report-only on shared CI runners) plus HTML-heavy README, K56 5,000-line, 550 KB user-guide, and top-of-document suffix-identity benchmark workloads.

## 0.2.1

Lockstep patch release aligned with `markdown_engine_flutter` 0.2.1.

- Maintained full CommonMark 0.31.2 and GFM 0.29.0.gfm.13 parser, AST, exporter, incremental editing, streaming, and security parity with `0.2.0`.

## 0.2.0

Lockstep minor release aligned with `markdown_engine_flutter` 0.2.0.

- Maintained full CommonMark 0.31.2 and GFM 0.29.0.gfm.13 parser, AST, exporter, incremental editing, streaming, and security parity with `0.1.0`.

## 0.1.0

Initial public release of `markdown_engine`, a pure-Dart CommonMark `0.31.2` and GitHub Flavored Markdown (`0.29.0.gfm.13`) parser, immutable AST, exporter, and incremental streaming engine with `package:meta` as its sole runtime dependency.

### Parsing, Specification Parity & AST

- **Two-Phase CommonMark & GFM Parser**: Implemented `MarkdownEngine` and `MarkdownOptions` with full CommonMark 0.31.2 (652/652) and `cmark-gfm` 0.29.0.gfm.13 (670/670 spec + 30/30 extension) HTML parity.
- **Presets & 23 Opt-Out Extensions**: Enabled all 23 extensions by default on `const MarkdownOptions()` (matching `.extended()`), alongside strict `MarkdownOptions.commonMark()` and `MarkdownOptions.gfm()` specification presets.
- **GFM Extensions**: Added pipe tables, strikethrough, task lists, extended autolinks, and HTML `tagfilter`.
- **Extended Markdown Syntax**: Added footnotes, GitHub alert callouts, YAML/TOML frontmatter, definition lists, inline and display LaTeX math, heading slugs, explicit `{#id}` anchors, `==highlight==`, `~subscript~`/`^superscript^`, emoji shortcodes, smart punctuation, disclosure/figure/aligned containers, `<kbd>`, abbreviations, and inline breaks.
- **Immutable Sealed AST**: Introduced 18 `MarkdownBlockNode` and 20 `MarkdownInlineNode` sealed subtypes carrying pooled `blockId` identity, UTF-16 `SourceSpan` ranges, plain-text extraction, and span shifting.
- **Exporters & Slug Utilities**: Added `MarkdownDocument` (HTML, plain-text, and JSON exporters plus lazy metadata getters), `HtmlRenderer`, `HeadingSlugGenerator`, and `slugifyHeadingText`.

### Incremental Editing & Streaming

- **Incremental Editor Diffing**: Added `IncrementalMarkdownParser` and `IncrementalParseResult` to reuse blank-line-isolated prefix and suffix AST blocks with preserved `blockId` values, constant-time edit-offset windowing, and lazy span shifting.
- **Chunked Streaming Controller**: Added `StreamingMarkdownController` with frozen `settledBlocks`, prefix alignment telemetry, pure-Dart push listeners, active-tail fast paths, prefix-preserving `replaceText()`, and full-parity `finish()`.

### Security & Resource Budgets

- **URL Allowlisting & Obfuscation Defense**: Added `MarkdownUrlPolicy` (with `MarkdownUrlPolicy.strict()` default on `MarkdownOptions()`), stripping control, whitespace, and zero-width characters while blocking protocol-relative authority URLs, userinfo, and `javascript:` / `vbscript:` / unsafe `data:` schemes.
- **HTML Filtering & Sanitization**: Added GFM `tagfilter` escaping (`gfmTagFilter`) and a linear-time state-machine HTML5 allowlist sanitizer (`sanitizeHtml`) stripping active elements, `on*` event attributes, `srcdoc`, and unsafe CSS URLs.
- **Complexity Caps (`MarkdownBudgets`)**: Added deterministic limits via `MarkdownBudgets` covering input length (`maxInputLength`), nesting depth (`maxNestingDepth`), block count, table dimensions, raw HTML size, token count, and `maxOutputBytes`.
