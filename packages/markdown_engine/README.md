# markdown_engine

[![CI](https://img.shields.io/github/actions/workflow/status/tkinnis/markdown_engine/ci.yml?branch=main&label=CI&logo=github)](https://github.com/tkinnis/markdown_engine/actions/workflows/ci.yml) [![Documentation](https://img.shields.io/badge/docs-GitHub%20Pages-0ea5e9)](https://tkinnis.github.io/markdown_engine/) [![CommonMark 0.31.2](https://img.shields.io/badge/CommonMark%200.31.2-652%2F652-0284c7)](https://github.com/tkinnis/markdown_engine/blob/main/doc/COVERAGE.md) [![GFM 0.29.0](https://img.shields.io/badge/GFM%200.29.0.gfm.13-670%2F670%20%2B%2030%2F30-7c3aed)](https://github.com/tkinnis/markdown_engine/blob/main/doc/COVERAGE.md) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](https://github.com/tkinnis/markdown_engine/blob/main/packages/markdown_engine/LICENSE)

Pure-Dart CommonMark `0.31.2` and GitHub Flavored Markdown (`0.29.0.gfm.13`) parser, immutable sealed AST, HTML/plain-text/JSON exporters, and incremental streaming engine. Every stage runs synchronously in memory with `package:meta` as its sole runtime dependency and zero Flutter, DOM, JavaScript, or filesystem imports.

## Installation

Add `markdown_engine` to any Dart or Flutter project (requires Dart `^3.8.0`):

```bash
dart pub add markdown_engine
```

If you are building a Flutter application and want ready-made Markdown widgets, theming, built-in math/Mermaid rendering, and selection support, use [`markdown_engine_flutter`](https://pub.dev/packages/markdown_engine_flutter).

## Quick Start

Configure `MarkdownEngine` with `MarkdownOptions()` (all 23 extensions enabled out of the box), or pass `.commonMark()` or `.gfm()` for strict specification defaults, then parse synchronously into an immutable `MarkdownDocument`:

```dart
import 'package:markdown_engine/markdown_engine.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  final MarkdownDocument document = engine.parse(r'''---
title: Architecture Notes
---

# Overview

Pure-Dart **CommonMark 0.31.2** and **GFM** with ==highlight==, H~2~O, x^2^, and $E = mc^2$.

> [!NOTE]
> Supports footnotes[^1], tables, alerts, and definition lists.

[^1]: Verified against all official vendored fixtures.
''');

  print(document.frontmatter?['title']); // Architecture Notes
  print(document.outline.first.slug); // overview
  print(document.toHtml());
  print(document.toPlainText());
}
```

## Key Features

* **Two-Phase Spec Parity**: Achieves 100.0% compliance against vendored CommonMark 0.31.2 (652/652) and GFM 0.29.0.gfm.13 (670/670 spec + 30/30 extension) test suites.
* **23 Opt-Out Extensions & Strict Presets**: Enables tables, alerts, frontmatter, math, definition lists, footnotes, and extended inline syntax by default on `MarkdownOptions()`, with strict `.commonMark()` and `.gfm()` presets plus opt-in `MarkdownOptions(resolveHtml: true)` for parse-time HTML block resolution, shared HTML/Markdown heading outlines, HTML remote-image discovery, inline `<a href>`/`<picture>` pairing, and attribute and URL sanitisation with GitHub's tag allowlist or the engine's (`htmlTagSet`).
* **Immutable Dart 3 Sealed AST & Source Mapping**: Produces 18 `MarkdownBlockNode` and 20 `MarkdownInlineNode` subtypes with `SourceSpan` ranges, structural equality, lazy document metadata, `.source` and GitHub-style `.rendered` plain-text modes, per-block `renderedTextOf` text with inline maps, lazy CRLF offset translation (`sourceOffsetOf` / `normalizedOffsetOf`), and logarithmic `blockPathAtLine` / `lineOf` navigation. A leading `U+FEFF` byte-order mark is skipped before parsing while every offset and line still counts it.
* **Incremental & Streaming Engines**: `IncrementalMarkdownParser` reuses unchanged blocks in live editors, while `StreamingMarkdownController` freezes settled prefix blocks across token feeds.
* **Defense-in-Depth Hardening**: Guards untrusted inputs with `MarkdownUrlPolicy.strict()`, GFM `tagfilter`, a linear-time HTML5 sanitizer, and deterministic `MarkdownBudgets` limits.

## Pipeline Overview

The pure-Dart engine parses Markdown source through two synchronous phases into an immutable `MarkdownDocument` before exporting HTML, plain text, or JSON:

| Light Overview | Dark Overview |
| :---: | :---: |
| ![Light-mode pure-Dart parsing pipeline from Markdown source to sealed AST and HTML output](screenshots/showcase_light.png) | ![Dark-mode pure-Dart parsing pipeline from Markdown source to sealed AST and HTML output](screenshots/showcase_dark.png) |

## Incremental Editing & Streaming

### Incremental Routing & Block Reuse (`IncrementalMarkdownParser`, `MarkdownTextEdit` & `reconcileBlockIds`)

In live editors, `IncrementalMarkdownParser.plan(previous, newSource, {edit})` estimates in `O(log B)` from block-parser-recorded resumable boundaries whether an edit lies within a bounded window (`MarkdownReparsePlan.incremental`) or warrants an isolate full parse (`MarkdownReparsePlan.full`) without running block or inline parsing. `parseIncremental` produces an exact full-parity `MarkdownDocument` for every `plan` answer: it resumes at the last recorded idle boundary at or before the edit, reparses forward until an idle boundary in the updated parse converges with a shifted boundary of the prior document, resolves prose edits against existing link reference definitions and abbreviations, splices unchanged prefix and suffix blocks with preserved `blockId` and `contentIdentity` tokens, keeps the existing `blockId` with a new `contentIdentity` on an edited block of the same type between unchanged neighbours (so caches built from block content key on `blockId` and `contentIdentity` together), updates `outline`, heading `slug`s, `remoteImageAddresses`, and `undefinedFootnoteReferences` incrementally while keeping unresolved lazy metadata deferred, and reconciles `ListNode` items and footnote or definition-edit full-parse fallbacks through `reconcileBlockIds(previous, next)`:

```dart
import 'package:markdown_engine/markdown_engine.dart';

void editInPlace() {
  const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
    engine: MarkdownEngine(defaultOptions: MarkdownOptions.gfm()),
  );

  final IncrementalParseResult v1 = parser.parseIncremental(
    '# Guide\n\nParagraph one.\n\nParagraph two.\n',
  );
  const String nextSource = '# Guide\n\nParagraph one (updated).\n\nParagraph two.\n';
  const MarkdownTextEdit edit = MarkdownTextEdit(
    startOffset: 9,
    oldEndOffset: 23,
    newEndOffset: 33,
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

  assert(v2.reusedBlockCount == 2);
  assert(v2.reparsedBlockCount == 1);
}
```

### Streaming Token Feeds (`StreamingMarkdownController`)

For token-by-token SSE or LLM streams, `StreamingMarkdownController` freezes completed leading blocks in `settledBlocks` and reparses only the active trailing slice. Settled blocks stay frozen until the controller discards them (on `reset()`, `replaceText()`, the first `append()` after `finish()`, a repeated `finish()`, a link, footnote or abbreviation definition that changes what a settled block read, or a frontmatter opener that closes after blocks settled), and every discard of published settled blocks is first published as a notification with `settledPrefixBlockCount == 0`, after which block IDs are reissued, except that a settled block a definition writes in place keeps its ID; a consumer that caches per-index state for settled blocks resets it on a count of 0 or a shrink. Budgets count across the whole document as in a full parse: past `maxBlocks` the streamed blocks stop growing while `source` follows the buffer. Listeners receive synchronous push notifications on every update without polling timers, and `finish()` reconciles exact parity with a full `MarkdownEngine.parse`.

```dart
import 'package:markdown_engine/markdown_engine.dart';

MarkdownDocument streamReply(Iterable<String> chunks) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: const MarkdownOptions.gfm(),
  );

  for (final String chunk in chunks) {
    controller.append(chunk);
  }
  return controller.finish();
}
```

## Security & Resource Budgets

Process untrusted Markdown safely using built-in URL validation, HTML sanitization, and deterministic complexity limits:

```dart
import 'package:markdown_engine/markdown_engine.dart';

const MarkdownOptions hardenedOptions = MarkdownOptions.gfm(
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
    maxTableColumns: 32,
    maxTableRows: 500,
  ),
);
```

* **`MarkdownUrlPolicy` & `imageUrlPolicy`**: Defaults to `MarkdownUrlPolicy.strict()` on `MarkdownOptions()`, enforcing allowlist and obfuscation checks across link, image, and HTML URI attributes, with optional `MarkdownOptions.imageUrlPolicy` for separate image source rules, `allowDriveLetterPaths` for Windows `C:/` and `C:\` paths, and `isRemoteImageAddress` for external image classification:

| Policy Rule | Default Behavior (`MarkdownUrlPolicy.strict()`) |
| :--- | :--- |
| **Allowed** | Explicit `http`, `https`, and `mailto` schemes, scheme-less relative paths, `#fragment` links, and optional local Windows `[A-Za-z]:/` / `[A-Za-z]:\` paths (single separator) when `allowDriveLetterPaths` is `true`. |
| **Blocked** | Executable or unsafe schemes (`javascript:`, `vbscript:`, `data:`), protocol-relative (`//`), UNC (`\\`), single-letter authority URIs (`x://host`) outside `allowedSchemes`, userinfo (`@`), and control-character or zero-width obfuscation. |

* **GFM `tagfilter` & HTML Sanitizer**: Escapes disallowed GFM tags by default (`gfmTagFilter: true`), and when `sanitizeHtml: true` strips active HTML elements, inline event handlers, `srcdoc`, and unsafe URI attributes using a linear-time state machine. `MarkdownOptions.github()` and `MarkdownOptions.githubComment()` set `sanitizeHtml: true`, so raw HTML is sanitised on export as GitHub does.
* **`MarkdownBudgets`**: Caps document size, nesting depth, AST block count, table dimensions, raw HTML size, token count, and output bytes:

| Budget Field | Default Limit | Protected Resource |
| :--- | ---: | :--- |
| `maxInputLength` | `500,000` | Input UTF-16 code units per parse. |
| `maxNestingDepth` | `64` | Nested block containers and inline delimiters. |
| `maxBlocks` | `50,000` | Total emitted block AST nodes. |
| `maxTableColumns` | `128` | Columns per GFM pipe table. |
| `maxTableRows` | `10,000` | Body rows per GFM pipe table. |
| `maxHtmlBytes` | `250,000` | Cumulative raw HTML code units before escaping. |
| `maxTokens` | `500,000` | Inline scanner and delimiter work units. |
| `maxOutputBytes` | `4,194,304` | Rendered HTML and reference expansion size. |
| `maxHtmlBlockDepth` | `32` | Nesting depth of the open HTML elements that are not phrasing content. Past it a tag creates no element: nothing of it is drawn, its text joins the deepest open element, and the HTML export writes the tag. A paragraph, heading or `<pre>` opens one level past the bound, and an element the sanitizer removes with its content takes its content with it. |
| `maxHtmlTableRows` | `1,000` | Total rows per HTML `<table>`. |
| `maxHtmlTableColumns` | `64` | Columns per HTML `<table>` row. |
| `maxHtmlColspan` | `16` | `colspan` expansion on a single `<td>` or `<th>`. |
| `maxHtmlListItems` | `1,000` | `<li>` items per HTML block fragment. |
| `maxHtmlBlocks` | `1,000` | Block AST nodes per HTML block fragment. |
| `maxHtmlInlines` | `4,000` | Inline AST nodes per HTML block fragment. |
| `maxHtmlInlineDepth` | `64` | Nesting depth of the open phrasing HTML elements (`<a>`, `<kbd>`, `<b>`, `<span>` and the rest) in an HTML block, and in a paragraph, heading or table cell under `resolveHtml`. Past it a tag creates no element: nothing of it is drawn, its text joins the deepest open element, and the HTML export writes the tag. |

## Core API Summary

| Symbol | Role |
| :--- | :--- |
| `MarkdownEngine` | Stateless entry point exposing `parse`, `renderToHtml`, and `toPlainText` (with `MarkdownTextStyle` and `showFrontmatter` options). |
| `MarkdownOptions` | Configures presets (`.commonMark()`, `.gfm()`, `.extended()`, `.github()`, `.githubComment()`), `emojiSet` (`MarkdownEmojiSet`), 23 individually toggleable extensions, `headingSlugStyle` (`MarkdownSlugStyle`), `footnoteLabelMatching` (`MarkdownFootnoteLabelMatching`), `mathSyntax` (`MarkdownMathSyntax`), `alertPlacement` (`MarkdownAlertPlacement`), `scriptRule` (`MarkdownScriptRule`), `htmlTagSet` (`MarkdownHtmlTagSet`), `softBreakAsHardBreak`, sanitization flags, `budgets`, `urlPolicy`, and optional `imageUrlPolicy`. |
| `MarkdownUrlPolicy` / `isRemoteImageAddress` | Validates allowed/blocked URI schemes, hosts, relative/fragment links, safe `data:` images, and Windows drive-letter paths, and classifies remote/external image addresses. |
| `MarkdownDocument` | Immutable parsed output exposing `blocks`, lazy and parse-time document metadata (frontmatter, outline, footnotes, `undefinedFootnoteReferences`, links, abbreviations, remote images), HTML/plain-text/JSON exporters, `renderedTextOf(block)` (resolving an unresolved HTML block for the call and keeping nothing), lazy CRLF `sourceOffsetOf`/`normalizedOffsetOf` mappings, and `blockPathAtLine`/`lineOf` lookups. |
| `MarkdownTextStyle` / `MarkdownRenderedText` / `MarkdownRenderedSpan` | Selects `.source` vs GitHub-style `.rendered` plain text and maps rendered UTF-16 character slices to the leaf `MarkdownInlineNode`s that produced them; `blockPathAt(offset)` names the block nodes around an offset. |
| `HtmlRenderer` | Renders `List<MarkdownBlockNode>` to CommonMark/GFM HTML while enforcing sanitization and output budgets; `renderWithResult` reports truncation, `renderDocument` writes a standalone page. |
| `MarkdownHtmlRenderOptions`, `MarkdownHtmlHeadingIds`, `MarkdownHtmlResult` | Per-call HTML export controls (heading ids, id namespace, link filter, code and math hooks) and the result with its `truncated` flag. |
| `MarkdownHtmlCodeBlockHook`, `MarkdownHtmlMathHook`, `MarkdownLinkFilter` | Callback types for verbatim code and math HTML and for narrowing emitted links. |
| `IncrementalMarkdownParser` | Classifies edits via zero-parse `plan(...) -> MarkdownReparsePlan` and reuses unchanged prefix/suffix AST blocks, reference definitions, and metadata via `parseIncremental(..., {edit})`. |
| `MarkdownTextEdit` / `MarkdownReparsePlan` | Half-open UTF-16 edit descriptor (`startOffset`, `oldEndOffset`, `newEndOffset`) and routing enum (`incremental`, `full`) for `IncrementalMarkdownParser`. |
| `MarkdownDocument.resolveFacets` | Materializes the `MarkdownDocumentFacet`s named in its argument in place, for background-isolate loaders. |
| `reconcileBlockIds` | Reconciles `previous` and `next` `MarkdownDocument`s across full reparses by prefix, suffix, `contentHash`, and one-to-one positional gap pairing for top-level blocks, container children, `ListItemNode`s, and footnotes, keeping an edited block's `blockId` with a new `contentIdentity` (key content caches on both). |
| `StreamingMarkdownController` | Accumulates streamed chunks with frozen `settledBlocks` (frozen until a discard, which is published first with `settledPrefixBlockCount == 0`), `settledPrefixBlockCount` alignment, push listeners, per-document budgets, `replaceText()`, and full-parity `finish()`. |
| `MarkdownBlockNode` / `MarkdownInlineNode` | Sealed Dart 3 AST hierarchies (18 block subtypes including `HtmlBlockNode.resolvedBlocks`, and 20 inline subtypes) with `SourceSpan`, `blockId`, `contentIdentity`, `contentHash`, `toPlainText()`, and `shiftSpan()`. |
| `HeadingSlugGenerator` / `slugifyHeadingText` / `MarkdownSlugStyle` | Generates deterministic heading anchor slugs (`engine` or `github` style) with collision deduplication. |

## Companion Packages

* **Flutter Rendering ([`markdown_engine_flutter`](https://pub.dev/packages/markdown_engine_flutter))**: Renders `MarkdownDocument` ASTs in virtualized Flutter slivers with built-in OpenType math, Mermaid diagrams, theming, and text selection.
* **LaTeX Math ([`tex_math`](https://pub.dev/packages/tex_math))**: Typesets parsed `MathInlineNode` and `MathBlockNode` formulas using OpenType `MATH` font tables.
* **Mermaid Diagrams ([`pele_dart`](https://pub.dev/packages/pele_dart))**: Renders fenced `mermaid` `CodeBlockNode` payloads to pure-Dart SVG diagrams.

## Specification Parity & Native AOT Performance

Verified against the vendored CommonMark 0.31.2 and `github/cmark-gfm` 0.29.0.gfm.13 test suites (with additional GitHub renderer fixtures and a public API compatibility check against `0.2.1`, both run in the [repository](https://github.com/tkinnis/markdown_engine)):

| Suite | Passed | Failed | Disabled | Total | Pass Rate |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `commonmark` (`0.31.2`) | 652 | 0 | 0 | 652 | **100.0%** |
| `gfm_spec` (`0.29.0.gfm.13`) | 670 | 0 | 2 | 672 | **100.0%** |
| `gfm_extensions` (`0.29.0.gfm.13`) | 30 | 0 | 0 | 30 | **100.0%** |

The repository's native AOT benchmark suite (`tool/benchmark_suite.dart`) times these workloads under `MarkdownOptions.gfm()` and fails CI when a median passes its ceiling. Measured figures, hardware, methodology and head-to-head comparisons are in the [Benchmarks report](https://github.com/tkinnis/markdown_engine/blob/main/doc/BENCHMARKS.md).

The GitHub presets (`MarkdownOptions.github()` and `MarkdownOptions.githubComment()`) resolve raw HTML across blocks, which costs more than `MarkdownOptions.gfm()` on documents that hold raw HTML. While a stream sits under an inline tag that never closes, such as a stray `<b>`, each chunk costs more as the stream grows; the report's section "What the GitHub Presets Cost" has the figures and the option that turns it off.

| Workload | Payload | Measures | CI ceiling (median) |
| :--- | ---: | :--- | ---: |
| `small_doc_parse_and_html` | 937 B (18 lines) | Full GFM parse + `toHtml()` | 2 ms |
| `medium_doc_parse_and_html` | 24.7 KB (479 lines) | README parse + `toHtml()` | 30 ms |
| `large_doc_5000_lines_parse` | 168.9 KB (4,996 lines) | Full AST parse | 200 ms |
| `incremental_single_paragraph_edit` | 168.9 KB (4,996 lines) | One paragraph edit through `IncrementalMarkdownParser` | 25 ms |
| `streaming_llm_50_chunks_per_chunk` | 2.1 KB / 50 chunks | `StreamingMarkdownController.append` per chunk | 5 ms |

## License & Additional Resources

* **`markdown_engine`**: Copyright (c) 2026 Tony Kinnis — [MIT License](https://github.com/tkinnis/markdown_engine/blob/main/packages/markdown_engine/LICENSE).
* [Repository README](https://github.com/tkinnis/markdown_engine/blob/main/README.md) · [API Manual](https://github.com/tkinnis/markdown_engine/blob/main/doc/API_MANUAL.md) · [Differences From GitHub](https://github.com/tkinnis/markdown_engine/blob/main/doc/API_MANUAL.md#differences-from-github) · [Markdown Showcase](https://github.com/tkinnis/markdown_engine/blob/main/doc/SHOWCASE.md) · [Architecture](https://github.com/tkinnis/markdown_engine/blob/main/doc/ARCHITECTURE.md) · [Coverage Matrix](https://github.com/tkinnis/markdown_engine/blob/main/doc/COVERAGE.md) · [Benchmarks](https://github.com/tkinnis/markdown_engine/blob/main/doc/BENCHMARKS.md) · [Reference Pins](https://github.com/tkinnis/markdown_engine/blob/main/REFERENCE.md) · [Security Policy](https://github.com/tkinnis/markdown_engine/blob/main/SECURITY.md)
