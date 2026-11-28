## Unreleased

### Added

- **Block Identity & Memoized Structural Content Hashing**: Added `MarkdownBlockNode.contentIdentity` (`Object` token allocated per fresh parse and carried across `shiftSpan`) and `MarkdownBlockNode.contentHash` (lazy memoized structural hash across all 18 block subtypes excluding `SourceSpan`s, source offsets, and `blockId`s).
- **Linear-Time Block, List-Item & Footnote Reconciliation (`reconcileBlockIds`)**: Added `reconcileBlockIds(previous, next)` to match top-level blocks, `ListItemNode`s, item children, and footnotes in linear time by prefix, suffix, and cursor-indexed `contentHash` buckets, pairing modified lists on shared items and modified items or footnotes when at least half of their child blocks match while reserving all preserved IDs (including uncited footnotes) before allocating fresh `inc<gen>-<n>` IDs for unmatched nodes.
- **Dedicated Image URL Policy (`MarkdownOptions.imageUrlPolicy`)**: Added optional `imageUrlPolicy` (with `effectiveImageUrlPolicy` falling back to `urlPolicy` when `null`) honoured across inline Markdown/reference/HTML images, `<picture>` sources, `MarkdownDocument.remoteImageAddresses`, and `HtmlRenderer` (including sanitized raw HTML `<img>` and `<source>` attributes).
- **Windows Drive-Letter Path Option (`MarkdownUrlPolicy.allowDriveLetterPaths`)**: Added `allowDriveLetterPaths` (default `false`) admitting `C:/...` and `C:\...` drive-letter paths across forward and backslash forms.
- **Public Remote-Image Predicate (`isRemoteImageAddress`)**: Exported `isRemoteImageAddress(String)` as the single canonical remote/external image URI classifier across `markdown_engine` and `markdown_engine_flutter`.

### Fixed

- **Unified Remote-Image Collector (`MarkdownDocument.remoteImageAddresses`)**: Routed `MarkdownDocument.remoteImageAddresses` through `isRemoteImageAddress` and `MarkdownOptions.effectiveImageUrlPolicy`, widening collected addresses beyond `http://`, `https://`, and `//` to include `ftp:`, `smb:`, `file:`, other non-`data:` URI schemes, and UNC authority prefixes (`\\`, `/\`, `\/`) permitted by the effective image policy while excluding local Windows drive-letter paths (`C:/...` and `C:\...`).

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
