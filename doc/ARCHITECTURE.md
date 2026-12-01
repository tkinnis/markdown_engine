# Architecture & Design

**`markdown_engine`** is a pure-Dart CommonMark `0.31.2` and GitHub Flavored Markdown (`0.29.0.gfm.13`) parser, immutable syntax tree, HTML/text/JSON exporter, incremental streaming engine, and Flutter rendering suite ([`REFERENCE.md`](../REFERENCE.md)). Every stage of block structuring, inline delimiter resolution, sanitization, and serialization runs synchronously in memory without a WebView or JavaScript runtime.

---

## 1. Scope & Design Goals

* **Strict Pure-Dart Core Boundary**: Everything under `packages/markdown_engine/lib/` depends exclusively on `package:meta` (`^1.16.0`) and never imports `package:flutter`, `dart:ui`, `dart:io`, `dart:html`, or `dart:js*`. `MarkdownEngine` executes synchronously on caller strings with zero filesystem, network, or global mutable state.
* **Specification & GitHub Corpus Parity**: Core parsing targets exact HTML compliance with vendored CommonMark 0.31.2 (652 examples) and `github/cmark-gfm` 0.29.0.gfm.13 (672 spec + 30 extension examples) fixtures in `corpus/spec/` plus the 95-fixture GitHub `/markdown` corpus in `corpus/github/`, verified by `tool/verify_spec.dart` (`--strict` and `--github`) and summarized in [`doc/COVERAGE.md`](COVERAGE.md).
* **Dart 3 Sealed AST**: All 18 block node types extend `sealed class MarkdownBlockNode` and all 20 inline node types extend `sealed class MarkdownInlineNode`, providing exhaustive `switch` checks, structural value equality, and UTF-16 `SourceSpan` tracking.
* **Incremental & Streaming First**: `IncrementalMarkdownParser` and `StreamingMarkdownController` avoid quadratic reparses in live editors and token feeds while guaranteeing exact parity with full `MarkdownEngine.parse`.
* **Defense in Depth**: Configurable `MarkdownBudgets`, `MarkdownUrlPolicy` URI allowlisting, GFM `tagfilter`, and deep raw HTML sanitization (`sanitizeHtml: true`) bound untrusted Markdown deterministically.

---

## 2. Two-Phase CommonMark & GFM Pipeline

`MarkdownEngine.parse()` (`packages/markdown_engine/lib/src/engine.dart`) enforces `maxInputLength` upfront and runs the two-phase CommonMark parsing algorithm. Default `const MarkdownOptions()` enables all 23 GFM and optional extensions (individually opt-out), while `.commonMark()` and `.gfm()` remain strict specification presets.

```mermaid
flowchart LR
  Input["Markdown Input (UTF-16)"] --> Norm["Normalization & Frontmatter (frontmatter.dart)"]
  Norm --> P1["Phase 1: Block Structure (block_parser.dart)"]
  P1 -->|"RawBlock Tree + Link / Footnote / Abbr Tables"| P2["Phase 2: Inline Resolution (inline_parser.dart)"]
  P2 --> Doc["MarkdownDocument (Immutable AST + Outline + Footnotes)"]
  Doc --> Html["HtmlRenderer (html_renderer.dart + security.dart)"]
  Doc --> TextJson["toPlainText() & toJson()"]
  Doc --> Flutter["markdown_engine_flutter (Theme + Slivers)"]
```

| Stage | Primary Module | Responsibility |
| :--- | :--- | :--- |
| **Entry & Guard** | `engine.dart`, `budgets.dart` | Validates `source.length <= effective.maxInputLength` and dispatches Phase 1 and Phase 2 synchronously. |
| **Normalization & Frontmatter** | `block_parser.dart`, `frontmatter.dart` | Normalizes `\r\n` / `\r` endings to `\n`, replaces NUL (`U+0000`) with `U+FFFD`, and extracts leading YAML (`---`) or TOML (`+++`) frontmatter. |
| **Phase 1 — Block Structure** | `block_parser.dart` | Builds the open container tree, collects first-wins link/footnote/abbreviation definitions, assigns pooled `blockId`s, and transforms structured extension blocks. |
| **Phase 2 — Inline Resolution** | `inline_parser.dart`, `entities.dart`, `unicode.dart`, `emoji.dart`, `slugs.dart` | Resolves code spans, entities, emphasis/strikethrough delimiters, links, images, autolinks, inline math, footnotes, shortcodes, and heading slugs. |
| **Exporters, Offsets & Sanitization** | `document.dart`, `rendered_text.dart`, `html_renderer.dart`, `security.dart`, `url_utils.dart` | Builds immutable `MarkdownDocument` snapshots with lazy metadata, lazy `\r\n` offset tables (`sourceOffsetOf` / `normalizedOffsetOf`), logarithmic line-to-block paths (`blockPathAtLine` / `lineOf`), per-call `MarkdownRenderedText` maps, sanitized HTML, `.source`/`.rendered` plain text, and JSON. |

### Phase 1: Line-by-Line Container Stack & Post-Processing

* **Zero-Allocation Line Indexing**: `_splitLineRanges` indexes normalized line slices into a flat `Int32List` without allocating per-line `String` objects, scanning lines via a reusable `_LineCursor`.
* **Container Stack & Cold Openers**: Maintains an open-container stack across blockquotes, lists, footnote definitions, code fences, HTML blocks 1–7, display math, GFM pipe tables, headings, thematic breaks, and paragraphs while isolating cold openers (such as `_tryOpenFencedCode` and `_buildRareBlock`) off hot loops.
* **Definitions & Structured Post-Processing**: Extracts leading link reference definitions into a normalized first-wins table (`Unicode` case-folded, whitespace-collapsed) when paragraphs finalize, then transforms `alerts`, `definitionLists`, `detailsBlocks`, `figureBlocks`, and `alignedBlocks` during Phase 1 finalization so Phase 2 resolves their inlines uniformly.

### Phase 2: Delimiter Stack & Cross-Reference Resolution

* **Fast-Path Inline Scanning**: Uses a cached 128-byte structural ASCII lookup table (`_getStructuralLut`), single-backtick `indexOf` code-span fast paths, reusable resolvers (`ReusableBlockInlineResolver`), and single-pass linear text coalescing (`_coalesceTextNodes`).
* **Delimiter Stack & Entities**: Resolves emphasis, strikethrough, highlight, subscript, and superscript delimiters via CommonMark flanking rules backed by `unicode.dart`, alongside HTML5 named/numeric entities (`entities.dart`), links, images, CommonMark/GFM autolinks, inline math, inline HTML elements, emoji shortcodes, and smart punctuation.
* **Footnotes, Slugs & Lazy Document State**: Queues footnote citations (`[^label]`) iteratively in first-reference order (preventing cyclic recursion) to append `FootnoteSectionNode`, computes deduplicated slugs via `HeadingSlugGenerator` (`slugs.dart`), and defers `source`, `outline`, and `remoteImageAddresses` on `MarkdownDocument` via `_DocumentLazyState` until accessed, while the CRLF `\r\n` offset table lives in a document-keyed `Expando` built on first use.

![Pure-Dart two-phase pipeline from Markdown source to sealed AST and HTML output](../packages/markdown_engine/screenshots/showcase_light.png)

---

## 3. Immutable Sealed AST Hierarchy

Every AST node in `packages/markdown_engine/lib/src/ast.dart` is `@immutable`, freezes child lists and frontmatter entries once at construction for `O(1)` getter access, implements structural `==` and `hashCode`, extracts source-style plain text via zero-argument `toPlainText()` (while `MarkdownDocument.toPlainText` and `MarkdownEngine.toPlainText` dispatch `MarkdownTextStyle.rendered` once at the top to `rendered_text.dart`), and supports `O(1)` lazy span relocation via `shiftSpan(offsetDelta, lineDelta)`.

```mermaid
flowchart TD
  Block["sealed class MarkdownBlockNode (blockId, span)"] --> CoreB["Core Blocks: Heading, Paragraph, CodeBlock, BlockQuote, List, ListItem, ThematicBreak, HtmlBlock"]
  Block --> GfmB["GFM & Extended Blocks: Table, Alert, Frontmatter, MathBlock, DefinitionList, DetailsBlock, AlignedBlock, FigureBlock, FootnoteDefinition, FootnoteSection"]
  Inline["sealed class MarkdownInlineNode (span)"] --> CoreI["Core Inlines: Text, SoftBreak, HardBreak, CodeSpan, Emphasis, Strong, Link, Image, RawHtmlInline"]
  Inline --> ExtI["GFM & Extended Inlines: Strikethrough, Highlight, Subscript, Superscript, MathInline, FootnoteRef, KbdInline, AbbrInline, AnchorInline, PictureInline, InlineBreak"]
```

* **18 `MarkdownBlockNode` Subtypes**: Covers core CommonMark blocks (headings, paragraphs, code blocks, blockquotes, lists, list items, thematic breaks, raw HTML blocks) plus GFM pipe tables, GitHub alerts, frontmatter, display math, definition lists, `<details>`, aligned containers, `<figure>`, and footnotes; see the [API Manual](API_MANUAL.md#5-sealed-ast-reference-and-supporting-types) for the full subtype table.
* **20 `MarkdownInlineNode` Subtypes**: Covers core CommonMark inlines (text, soft/hard breaks, code spans, emphasis, strong, links, images, raw HTML) plus GFM strikethrough, highlight, subscript/superscript, inline math, footnote refs, `<kbd>`, `<abbr>`, anchors, `<picture>`, and inline `<br>` breaks; see the [API Manual](API_MANUAL.md#5-sealed-ast-reference-and-supporting-types) for the full subtype table.
* **Logical `blockId`, Content-Scoped `contentIdentity` & Identity-Keyed `contentHash` Cache**: Every `MarkdownBlockNode` separates logical block identity from content identity: `blockId` (drawn from precomputed `_precomputedBlockIds` `b-0`..`b-4095` on fresh parses) identifies the same logical block across edits and on both exact and partially matched containers, list items, and footnote definitions, whereas `contentIdentity` (`Object`) identifies the same structural content — defaulting to the block node itself (`_identity ?? this`, allocating nothing during parsing) on a fresh parse and on partially matched blocks whose content changed, and forwarded unchanged as `_identity` across `shiftSpan`, `rebindBlockIdsWithAllocator`, and exact-matched `reconcileBlockIds` nodes so any two nodes with `identical` `contentIdentity` have equal content. The lazy structural `contentHash` across all 18 block subtypes (excluding `SourceSpan`s, source offsets, and `blockId`s) is cached on demand in a private top-level `Expando`-backed `_contentHashCache` keyed by `contentIdentity`, so `shiftSpan` and `rebind*` perform zero cache reads or writes while shifted and rebound copies reuse their source's cached hash without retaining dead nodes.
* **Rendered Text Maps, Lazy CRLF Indexing & Logarithmic Line Paths**: `MarkdownDocument.renderedTextOf(block)` (`rendered_text.dart`) walks the block's subtree once and returns its `.rendered` text with a map from rendered offsets to the leaf inline nodes that produced them, in `O(nodes and text of the subtree)`, with no parse and no read of the source. It caches nothing: each call returns a new `MarkdownRenderedText` whose lifetime the caller owns, and `toPlainText(style: MarkdownTextStyle.rendered)` is the same walk without the map, so copy and find read one text from one path; the `.source` style keeps its own walk. `MarkdownDocument.sourceOffsetOf` and `normalizedOffsetOf` index `\r\n` positions lazily into a compact `Int32List` kept in an `Expando` on the document (`O(1)` identity fast path when `raw.length == normalizedSource.length`; a `const` document, which cannot host it, recomputes it in `O(n)` per call), the only per-document cache of the query APIs. `blockPathAtLine` and `lineOf` binary-search the parse-time spans of unshifted child and definition lists with accumulated deltas, `O(log N)` per level, and keep nothing between calls. One function in `ast.dart`, `_effectiveLines`, corrects parse-time lines, with three rules that read only span integers: an alert body carried on in the marker paragraph starts on the line after the marker; the definitions carved from one paragraph, which share its span, get one line each aligned to the paragraph's last lines, the first also taking the term lines; and a line before a details or figure block's first child or after its last (its tags, `<summary>` and `<figcaption>` lines) resolves to the container. Footnote lookups are linear passes over the section's definitions (`O(F)` each, skipped when the line is outside the section's lines): a call makes one for the line itself and one for each gap it crosses that a definition could start in, which includes the first line of a next block that holds blocks, even a definition list, details, figure or aligned block, whose first line is a term or tag and never holds one; taking the innermost definition that holds the line; a line holding a footnote definition resolves to it even inside a container whose first line it is, and a gap before a block that holds blocks also takes a definition starting on that block's first line, the innermost when several start there. Innermost means the later start line, then the earlier end line; of definitions sharing all their lines (nested on one line), the one holding something besides the chain of block quotes, lists and items the inner one was moved out of, decided in the same pass by an `O(depth)` walk of the raw child lists of each full-tie candidate. When none holds anything, the later-cited one answers, a documented carve-out. Innermost is the contract, not outermost: a line inside a definition nested in another belongs to the inner one, whose lines the outer one's children do not cover once the parse moves it out, so an outermost answer would resolve that line to a block that does not hold it.

---

## 4. HTML Sanitizer, URL Security Gate & Resource Budgets

Untrusted Markdown introduces three threat classes: executable URI schemes, raw HTML/XSS injection, and algorithmic complexity attacks. `markdown_engine` enforces layered controls across `security.dart`, `budgets.dart`, and `html_renderer.dart`:

### URL Security Gate (`MarkdownUrlPolicy` & `isRemoteImageAddress`)

When `MarkdownOptions.sanitizeUrls` is enabled (the default across all presets), hyperlinks and non-image HTML URI attributes pass through `MarkdownOptions.urlPolicy`, while Markdown/reference/inline-HTML images, `<picture>` `<img src>` and per-candidate `<source srcset>` entries, `MarkdownDocument.remoteImageAddresses`, and sanitized HTML `<img>`/`<source>` attributes pass through `MarkdownOptions.effectiveImageUrlPolicy` (`imageUrlPolicy ?? urlPolicy`):

* **Shared Normaliser & ASCII Fast Path**: Both `MarkdownUrlPolicy` and `isRemoteImageAddress` normalise destinations through `stripControlAndWhitespaceForUrl` (stripping ASCII control characters `<= 0x20` and `0x7F`, Unicode whitespace, and zero-width characters without unwrapping literal `<...>` brackets, so the value validated equals the value emitted), while `MarkdownUrlPolicy.isAllowed` fast-paths clean HTTP/HTTPS, `#fragment`, and relative ASCII URIs.
* **Strict vs. Blocklist Constructors**: `MarkdownUrlPolicy.strict()` (default on `MarkdownOptions()`) allows explicit HTTP, HTTPS, and mailto schemes plus relative and fragment URLs while rejecting protocol-relative and userinfo authority forms; `MarkdownUrlPolicy()` enforces `defaultBlockedSchemes` (`javascript`, `vbscript`, `data`).
* **Custom Policy Controls, `srcset` Candidates & Windows Paths**: Supports custom `allowedSchemes` and case-insensitive `allowedHosts` (stripping ports and IPv6 brackets), relative/fragment toggles, `allowSafeImageDataUrls` for base64 raster images while keeping SVG and HTML data URIs blocked, per-candidate `(url, descriptor)` validation (`parseSrcsetCandidates` / `isAllowedSrcset`) on `<picture>` and `<img>` `srcset` attributes, and `allowDriveLetterPaths` (default `false`, preserving standard scheme/backslash evaluation when disabled and admitting `[A-Za-z]:/` or `[A-Za-z]:\` paths with a single separator when enabled while keeping 1-letter authority URIs such as `x://host` and `c:/\host` on normal scheme and authority checks).
* **Single Remote-Image Predicate (`isRemoteImageAddress`)**: Both `MarkdownDocument.remoteImageAddresses` in core (including individual `<picture>` `srcset` candidate URLs) and `MarkdownBuilderDelegates.isRemoteImageUrl` in `markdown_engine_flutter` delegate to `isRemoteImageAddress`, classifying external non-`data:` schemes (`http:`, `https:`, `ftp:`, `smb:`, `file:`, `x://host`, custom schemes) and authority/UNC prefixes (`//`, `\\`, `/\`, `\/`) as remote while treating `data:`, `#fragment`, relative paths, and single-separator Windows drive-letter paths as local/inline.

### GFM Tagfilter & Linear HTML5 Sanitizer

* **GFM `tagfilter` (`gfmTagFilter: true`)**: Escapes the opening `<` of disallowed GFM raw HTML tags (such as script, style, iframe, title, and textarea) to `&lt;` per the GFM 0.29 specification.
* **Linear-Time HTML5 Sanitizer (`sanitizeHtml: true`)**: `sanitizeRawHtml()` runs a zero-backtracking state-machine allowlist tokenizer handling slash-separated attributes, unescaped `<` inside quotes, and HTML5 entity decoding before URL and CSS checks:

| Sanitization Category | Targets Neutralized or Validated (`sanitizeHtml: true`) |
| :--- | :--- |
| **Stripped Elements** | Raw-text and container subtrees (script, style, iframe, svg, math, object, applet, template, form, noscript, title, textarea, xmp, noembed, noframes, frameset, plaintext) plus non-allowlisted tags (embed, base, link, meta, frame). |
| **Stripped Attributes** | Inline `on*` event handlers, `srcdoc`, `http-equiv`, `formaction`, `dynsrc`, `lowsrc`, `xmlns`, and unsafe CSS `style` values (`url(...)`, `expression(...)`). |
| **Validated URI Attributes** | Checks `src`, `srcset`, and `longdesc` on `<img>` and `<source>` against `effectiveImageUrlPolicy.isAllowed`, and checks `href`, `ping`, CSS `url(...)`, and remaining media/form URI attributes against `urlPolicy.isAllowed`. |

### Resource & Complexity Budgets (`MarkdownBudgets`)

| Budget Field | Default Limit | Protected Resource |
| :--- | ---: | :--- |
| `maxInputLength` | `500,000` UTF-16 code units | Maximum document length accepted per parse pass (throws `RangeError` if exceeded). |
| `maxNestingDepth` | `64` levels | Maximum nested container depth across blockquotes, lists, brackets, and inline emphasis delimiters. |
| `maxBlocks` | `50,000` blocks | Upper bound on top-level and nested block AST nodes produced per document. |
| `maxTableColumns` | `128` columns | Maximum column count accepted in a GFM pipe table (clamped on header and body rows). |
| `maxTableRows` | `10,000` body rows | Maximum body row count parsed in a single GFM pipe table. |
| `maxHtmlBytes` | `250,000` code units | Cumulative raw HTML emission budget before remaining raw HTML is escaped as text. |
| `maxTokens` | `500,000` tokens | Document-wide inline scanner and delimiter-stack work budget. |
| `maxOutputBytes` | `4,194,304` code units | Cumulative rendered output and reference/abbreviation expansion budget. |

---

## 5. Incremental & Streaming Architecture

### Incremental Editor Diffing (`IncrementalMarkdownParser`)

`IncrementalMarkdownParser` (`packages/markdown_engine/lib/src/incremental.dart`) minimizes reparsing cost when a document changes:

```mermaid
flowchart LR
  Diff["O(1) Edit-Offset Windowing / Prefix-Suffix Diff"] --> Prefix["O(log B) Binary-Search Reusable Prefix Blocks (Same blockId)"]
  Diff --> Dirty["Phase 1 + Phase 2 Parse Dirty Slice Only (Inject Definitions & Abbrs)"]
  Diff --> Suffix["O(log B) Binary-Search Reusable Suffix Blocks + O(1) Lazy shiftSpan"]
  Prefix --> Merge["Merge Blocks + Incremental Outline, Remote Images & Slug Reconcile"]
  Dirty --> Merge
  Suffix --> Merge
```

1. **Cached Normalization & `O(1)` Dirty Windowing**: Reuses `normalizedSource` cached on the previous `MarkdownDocument`, skips full re-normalization when the edited span has no `\r` or `\x00`, and isolates the dirty slice in `O(1)` when edit offsets are provided.
2. **Binary-Search Isolation & Container Guards**: Binary-searches leading and trailing reusable blocks in `O(log B)` and guards blank-line boundaries around `ListNode`, `DefinitionListNode`, `DetailsBlockNode`, `FigureBlockNode`, `AlignedBlockNode`, and `HtmlBlockNode` so edits cannot split or miss adjacent merges.
3. **Dirty Slice Parsing & `O(1)` Lazy Span Shifting**: Runs Phase 1 and Phase 2 only on the dirty slice (propagating `previousDocument.linkDefinitions` and `abbreviations`), shifts suffix blocks lazily while keeping every `blockId`, and updates `outline` and `remoteImageAddresses` incrementally.
4. **Safe Full-Reparse Fallbacks**: Falls back to `MarkdownEngine.parse` if `options` changed, frontmatter was touched or added, footnotes are active, or the dirty slice introduces or modifies definitions (`]:`).
5. **Post-Reparse Identity Reconciliation (`reconcileBlockIds`)**: After an asynchronous or fallback full reparse (`reconcile.dart`), `reconcileBlockIds(previous, next)` matches top-level blocks, `ListItemNode`s, item children, and `FootnoteDefinitionNode`s in linear time via prefix, suffix, and cursor-indexed `contentHash` buckets (preserving both `blockId` and `contentIdentity` on exact matches), pairs modified lists only on shared items and modified items or footnotes only when at least half of their child blocks match by `contentHash` (keeping the previous logical `blockId` while assigning the materialized node itself as a fresh `contentIdentity`), reserves every preserved `blockId` upfront (cited and uncited `footnotes` included), and allocates fresh `inc<gen>-<n>` IDs for unmatched nodes while keeping `outline` and `remoteImageAddresses` deferred.

### Streaming Token Accumulation (`StreamingMarkdownController`)

`StreamingMarkdownController` (`packages/markdown_engine/lib/src/streaming.dart`) accelerates chunked network or LLM token feeds without polling timers:

* **Frozen Settled Prefix & Push Listeners**: Maintains `_settledBlocks` and `_activeBlocks`, exposing `settledPrefixBlockCount` (`0` while active definitions force full reparses; equal to `currentDocument.blocks.length` on `finish()`) alongside pure-Dart `addListener`, `removeListener`, and `dispose` callbacks.
* **Blank-Line Settling**: Freezes completed active blocks into `_settledBlocks` (advancing `_settledOffset` and `_settledLine`) once followed by a blank line and a subsequent block outside mergeable lists, definition lists, or open HTML containers.
* **`O(chunk)` Tail Fast Paths**: Scans chunks linearly for `\n`, `\r`, and `\x00`, fast-paths mid-paragraph (`_appendFastPara` via `ReusableBlockInlineResolver.parseParagraph`), open fenced code (`_tryFastOpenCodeAppend`), single-line blockquotes, trailing list-item paragraphs, and open GFM pipe tables without full Phase 1 reparses, and emits `createStreamingDocument` snapshots with lazy metadata.
* **Prefix-Preserving `replaceText` & Exact `finish()`**: `replaceText` preserves matching settled prefix blocks, enforces `maxInputLength` before mutating state, and `finish()` reconciles exact `MarkdownEngine.parse` parity while keeping `_safeSettledCount` intact for post-finish `append()` or `reset()` reuse.

---

## 6. Flutter Rendering Separation (`Parse <-> Theme <-> Sliver`)

`packages/markdown_engine_flutter` decouples parsing, visual styling, and viewport layout into independent layers so theme switches never re-parse Markdown and large documents virtualize lazily:

```mermaid
flowchart LR
  Parse["Layer 1: Parse (IncrementalMarkdownParser / MarkdownDocumentReader / StreamingMarkdownController)"] --> AST["Immutable MarkdownDocument & Sealed Blocks (blockId)"]
  Theme["Layer 2: Theme (MarkdownTheme / MarkdownThemeData / MarkdownAlertPalette)"] --> Sliver["Layer 3: Slivers (SliverMarkdownDocument & MarkdownView)"]
  AST --> Sliver
  Ctrl["MarkdownController (readingPlaceNotifier)"] <--> Sliver
  Del["MarkdownBuilderDelegates & MarkdownImagePolicy"] --> Sliver
  Sliver --> Select["SelectionArea / SelectableRegion & Companion Adapters"]
```

### 6.1 Layer 1 — Parse, Streaming Modes & Isolate Offload

* **Cached Widget Parsing (`MarkdownView`)**: Parses `data` once in widget state, applies `IncrementalMarkdownParser` automatically inside `didUpdateWidget` on compatible edits (preserving stateful `<details>` and copy widgets), and performs zero re-parses on Light/Dark theme toggles. `MarkdownView.document` skips parsing entirely.
* **Push-Based Streaming Dispatch (`MarkdownView.streaming`)**: Subscribes to `StreamingMarkdownController` push listeners without `Timer.periodic` polling and selects dynamically among four layout modes:

| Stream Mode | Layout Strategy |
| :--- | :--- |
| `canvasFull` | Renders eligible simple-prose streams directly on `MarkdownStreamingCanvasLeaf`. |
| `hybridCanvasTail` | Splits a frozen settled-prefix `SliverMarkdownDocument` (at `settledPrefixBlockCount`) above a trailing `MarkdownStreamingSliverAdapter` + `MarkdownStreamingCanvasLeaf`. |
| `hybridWidgetTail` | Pairs a settled prefix sliver with a slot-isolated trailing `SliverMarkdownDocument` while active blocks invoke rich or custom builders. |
| `widgetFull` | Renders the full document inside `SliverMarkdownDocument` (or a non-scrolling `Column`) on fallback or post-`finish()` handoff. |

* **Background Reader (`MarkdownDocumentReader`)**: Implements `ValueListenable<MarkdownDocument>`, parses short strings synchronously, offloads inputs `>= syncThreshold` (`4096`) to `Isolate.run` with in-flight deduplication and latest-wins coalescing, and falls back synchronously on `IsolateSpawnException`.

### 6.2 Layer 2 — Theme Tokens & Reactive Adapter Derivation

* **Widgets-First Footprint**: Built on `package:flutter/widgets.dart` with scoped `package:flutter/material.dart` `show` imports (`ColorScheme`, `MaterialLocalizations`, `SelectionArea`, `Theme`, `ThemeData`, `Tooltip`) targeting Flutter `>=3.47.0` and Dart `^3.13.0`.
* **Hoisted Render Environment**: `MarkdownRenderEnvironment` resolves ambient text scale, directionality, selection registrar, selection color, locale, `boldText`, and overlay presence once per view/sliver instead of per block.
* **Reactive Math & Mermaid Derivation**: `deriveTexMathThemeData` and `deriveMermaidTheme` (`pele.PelePalette`) map `MarkdownThemeData` colors dynamically so Light/Dark theme switches repaint math and re-palette Mermaid without re-parsing source text or re-running TeX layout.

### 6.3 Layer 3 — Virtualized Slivers, Fast Prose & Selection

* **Virtualized Sliver Layout (`SliverMarkdownDocument`)**: Stateful sliver backed by `RenderSliverList` keyed by `blockId` with `Float64List` extent estimation, batched leading-child scroll-offset corrections (capped after 3 cycles), keep-alives, and top-level block memoization.
* **Fast Leaf RenderBoxes & Streaming Canvas**: Eligible prose, code blocks, and table cells bypass heavy wrapper trees via `FastMarkdownText`, `MarkdownParagraphLeaf`, and `MarkdownHorizontalOverflowBox`. `RenderMarkdownStreamingCanvas` maintains `O(tail)` incremental sync, visible-viewport prefix `ui.Picture` reuse, and cross-sliver selection.
* **Release-Safe Selection (`MarkdownRichText`)**: Guards `SelectionArea` behind `MaterialLocalizations` (falling back to `SelectableRegion` in widgets-only apps), tracks explicit layout readiness in `_SafeRenderParagraph` across debug/profile/release builds, excludes UI chrome, and exports full plain text on Cmd+A.
* **Navigation & Accessibility (`MarkdownController`)**: Tracks owner-scoped `ScrollController` attachments, isolates `readingPlaceNotifier` from document rebuilds via `RenderAbstractViewport` metrics, performs frame-synchronized `scrollToAnchor` convergence, and wires `Semantics` alongside keyboard `FocusableActionDetector` controls.

### 6.4 Built-In Math, Mermaid Worker Pool & Native HTML Rendering

| Subsystem | Module(s) | Architecture & Caching Behavior |
| :--- | :--- | :--- |
| **Built-In TeX Math** | `built_in_math.dart` (`tex_math_flutter`) | `BuiltInMathCache` stores `(font.signature, displayMode, latex)` `DisplayList`, spoken text, and error entries under a 1,024-entry / 8 MiB LRU budget, serving synchronous `TexMath.displayList` once the bundled font is warm. |
| **Built-In Mermaid & Worker Pool** | `built_in_mermaid.dart`, `built_in_mermaid_worker.dart` (`_io` / `_stub`) | `BuiltInMermaidCache` caches compiled `vector_graphics` payloads under a 128-entry / 16 MiB LRU budget; `PersistentMermaidWorker` keeps 1 pre-warmed primary `Isolate` and lazily scales up to `maxMermaidConcurrentWorkers` burst isolates (15s idle teardown, web `compute()` fallback). |
| **Native HTML Block & Table Renderer** | `html_block_renderer.dart`, `inline_renderer.dart`, `block_renderer.dart` | `parseHtmlBlockFragment` tokenizes HTML fragments in linear time into native AST blocks (tables with captions/headers/footers/colspan, description lists, `<details>`, `<figure>`, aligned blocks, headings, lists, and block-wrapping anchors) within bounds, while `inline_renderer.dart` renders inline HTML formatting, `<picture>`, and `<img>`. |
| **Image & Link Security** | `delegates.dart`, `inline_renderer.dart`, `block_renderer.dart` | Enforces `MarkdownUrlPolicy` on interactive taps and `<picture>`/`<img>` sources, gates remote images via `MarkdownImagePolicy`, caches decoded data-URI images, and disposes gesture recognizers post-frame. |

![Native Flutter rendering of HTML tables, description lists, inline typography, and collapsible disclosures](../packages/markdown_engine_flutter/screenshots/html_and_disclosures.png)

---

## 7. Verification & Monorepo Boundaries

| Workspace Area | Responsibility | Quality Gate |
| :--- | :--- | :--- |
| `packages/markdown_engine/` | Pure-Dart parser, AST, exporters, incremental/streaming (`meta` only, Dart `^3.8.0`). | `dart test`, `dart run example/main.dart`, `dart doc --dry-run`, `dart pub publish --dry-run` |
| `packages/markdown_engine_flutter/` | Flutter widgets, built-in `tex_math_flutter` + `pele_dart` renderers, theming, selection, and streaming helpers (`>=3.47.0`, Dart `^3.13.0`). | `flutter test`, `dart doc --dry-run`, `flutter pub publish --dry-run` |
| `packages/markdown_engine_flutter/example/` | Standalone Flutter example app exercising widgets and theming. | `flutter test` |
| `studio/` | macOS inspection workbench (`>=3.47.0`, Dart `^3.13.0`). | `flutter test` |
| `tool/` & `corpus/` | Spec and GitHub corpus verification (`verify_spec.dart`, `capture_github_corpus.dart`), SHA-256 reference integrity (`sync_reference.dart`), lockstep versions (`check_versions.dart`), `0.2.1` public API compatibility (`check_api_diff.dart`), and native AOT benchmarks (`benchmark_suite.dart`). | `dart analyze --fatal-infos`, `dart format --output=none --set-exit-if-changed`, `dart run tool/check_api_diff.dart` |
