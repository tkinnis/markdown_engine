# ![markdown_engine](doc/images/markdown_engine_logo.svg)

[![CI](https://img.shields.io/github/actions/workflow/status/tkinnis/markdown_engine/ci.yml?branch=main&label=CI&logo=github)](https://github.com/tkinnis/markdown_engine/actions/workflows/ci.yml) [![Documentation](https://img.shields.io/badge/docs-GitHub%20Pages-0ea5e9)](https://tkinnis.github.io/markdown_engine/) [![CommonMark 0.31.2](https://img.shields.io/badge/CommonMark%200.31.2-652%2F652-0284c7)](doc/COVERAGE.md) [![GFM 0.29.0](https://img.shields.io/badge/GFM%200.29.0.gfm.13-670%2F670%20%2B%2030%2F30-7c3aed)](doc/COVERAGE.md) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](https://github.com/tkinnis/markdown_engine/blob/main/LICENSE)

**`markdown_engine`** is a pure-Dart CommonMark `0.31.2` and GitHub Flavored Markdown (`0.29.0.gfm.13`) parser, immutable syntax tree, exporter, incremental streaming engine, and Flutter rendering suite built without a WebView or JavaScript runtime.

## Quick Start

### Pure Dart ([`markdown_engine`](packages/markdown_engine/README.md))

Install `markdown_engine` (requires Dart `^3.8.0`, with `package:meta` as its sole runtime dependency):

```bash
dart pub add markdown_engine
```

Parse Markdown synchronously into an immutable `MarkdownDocument`, then export HTML, plain text, or JSON metadata. Default `const MarkdownOptions()` enables all 23 extensions out of the box, while `.commonMark()` and `.gfm()` enforce strict specification defaults.

```dart
import 'package:markdown_engine/markdown_engine.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  final MarkdownDocument document = engine.parse(r'''
# Hello, Markdown

Supports **GFM tables**, ~~strikethrough~~, task lists, ==highlights==, math $E = mc^2$, and `code`.

- [x] CommonMark 0.31.2 parity
- [x] Incremental diff reuse & streaming
''');

  print(document.toHtml());
  print(document.outline.first.slug); // hello-markdown
}
```

### Flutter ([`markdown_engine_flutter`](packages/markdown_engine_flutter/README.md))

Install `markdown_engine_flutter` (requires Dart `^3.13.0` and Flutter `>=3.47.0`):

```bash
flutter pub add markdown_engine_flutter
```

Render Markdown with native OpenType TeX math, offline vector Mermaid diagrams, zero-reparse Light/Dark themes, lazy sliver virtualization, outline navigation, and privacy-first image controls:

```dart
import 'package:flutter/material.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

Widget buildMarkdownSample(BuildContext context, MarkdownController controller) {
  return MarkdownTheme(
    data: MarkdownThemeData.fromTheme(context),
    child: MarkdownView(
      '# Hello, Flutter Markdown\n\n> [!TIP]\n> Built natively with virtualized slivers.',
      controller: controller,
      delegates: MarkdownBuilderDelegates(
        imagePolicy: MarkdownImagePolicy.ask,
        onTapLink: (String destination, String? title) {
          // `#anchor` fragments auto-scroll when controller is attached;
          // handle relative documents or custom destinations here.
        },
        onOpenWebLink: (Uri uri) {
          // Open validated http/https URIs externally.
        },
      ),
    ),
  );
}
```

Choose the right entry point for your workload:

* **Inline source**: `MarkdownView(source)` parses once in widget state and applies incremental block diffing automatically on subsequent edits.
* **Pre-parsed or large files**: Pair `MarkdownView.document` with `MarkdownDocumentReader` to parse inputs of `4096` or more UTF-16 code units in a background isolate. `update(source, edit: edit)` parses bounded edits incrementally and `resolveInBackground` materializes chosen `MarkdownDocumentFacet`s before the document reaches the UI isolate.
* **Live streams**: Bind `MarkdownView.streaming` to a `StreamingMarkdownController` for zero-poll push updates, pass `renderOptions: const MarkdownRenderOptions(followStreamEnd: true)` to keep the viewport pinned to the bottom until the user scrolls upward, and pass an optional `focusNode` for keyboard Select-All (`Cmd+A`) and Copy across slivers.

## Visual Showcase

`markdown_engine_flutter` renders GitHub alerts, OpenType TeX math, vector Mermaid diagrams, task lists, tables, and HTML blocks directly into virtualized slivers across Light and Dark themes:

| Light Theme (`MarkdownThemeData.light()`) | Dark Theme (`MarkdownThemeData.dark()`) |
| :---: | :---: |
| ![Light-theme MarkdownView showcase with OpenType TeX math, vector Mermaid diagram, GitHub alerts, task list, and tables](packages/markdown_engine_flutter/screenshots/showcase_light.png) | ![Dark-theme MarkdownView showcase with OpenType TeX math, vector Mermaid diagram, GitHub alerts, task list, and tables](packages/markdown_engine_flutter/screenshots/showcase_dark.png) |

Native HTML tables with captions and `<kbd>` badges, description lists (`<dl>`), and interactive `<details>` disclosures render directly as Flutter widgets:

![Native HTML table, description list, inline typography, and collapsible details disclosures](packages/markdown_engine_flutter/screenshots/html_and_disclosures.png)

## Incremental Editing & Streaming Feeds

### Incremental Document Diffing (`IncrementalMarkdownParser`)

Avoid full-document reparses in live editors. `IncrementalMarkdownParser.plan(previous, newSource, {edit})` estimates in `O(log B)` from block-parser-recorded resumable boundaries whether an edit is bounded (`MarkdownReparsePlan.incremental`) or better routed to an isolate full parse (`MarkdownReparsePlan.full`), while `parseIncremental` resumes at the last idle boundary at or before the edit, reparses forward until idle boundaries converge, splices unchanged prefix and suffix AST blocks with stable `blockId` and `contentIdentity` tokens, keeps the existing `blockId` with a new `contentIdentity` on an edited block of the same type between unchanged neighbours (so caches built from block content key on `blockId` and `contentIdentity` together), maintains `outline`, heading `slug`s, `remoteImageAddresses`, and `undefinedFootnoteReferences` incrementally, and reconciles `ListItemNode` and definition/footnote fallback block identities through `reconcileBlockIds(previous, next)`:

```dart
import 'package:markdown_engine/markdown_engine.dart';

void main() {
  const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
    engine: MarkdownEngine(defaultOptions: MarkdownOptions.gfm()),
  );

  final IncrementalParseResult first = incremental.parseIncremental(
    '# Architecture\n\nFirst paragraph.\n\nSecond paragraph.\n',
  );
  final IncrementalParseResult updated = incremental.parseIncremental(
    '# Architecture\n\nEdited paragraph.\n\nSecond paragraph.\n',
    previousResult: first,
    editStartOffset: 16,
    editOldEndOffset: 32,
    editNewEndOffset: 33,
  );

  print('Reused ${updated.reusedBlockCount} blocks, reparsed ${updated.reparsedBlockCount}.');
}
```

### Streaming Chunked Accumulation (`StreamingMarkdownController`)

Accumulate chunked SSE or LLM responses while freezing settled prefix blocks in place until the controller discards them (a discard is published first with `settledPrefixBlockCount == 0`). Listeners receive synchronous push notifications on every chunk while only the active trailing slice reparses:

```dart
import 'package:markdown_engine/markdown_engine.dart';

void main() {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: const MarkdownOptions.gfm(),
  );

  for (final String chunk in const <String>[
    '# Streaming ',
    'Guide\n\n',
    'Completed paragraph.\n\n',
    'Trailing *active* chunk.',
  ]) {
    final MarkdownDocument snapshot = controller.append(chunk);
    print('Settled: ${controller.settledBlockCount}, total: ${snapshot.blocks.length}');
  }

  final MarkdownDocument finalDoc = controller.finish();
  print(finalDoc.toHtml());
}
```

## Highlights & Security

* **Two-Phase CommonMark & GFM Engine**: Implements strict CommonMark `0.31.2` and `github/cmark-gfm 0.29.0.gfm.13` block structuring, flanking emphasis rules, Unicode punctuation, HTML5 entities, tables, strikethrough, task lists, autolinks, and `tagfilter`.
* **Complete Defaults & Strict Presets**: Default `MarkdownOptions()` enables all 23 extensions out of the box (each individually opt-out), while `.commonMark()` and `.gfm()` remain strictly specification-scoped, `.github()` and `.githubComment()` render as GitHub does (with `emojiSet: MarkdownEmojiSet.gemoji`; see [Differences From GitHub](doc/API_MANUAL.md#differences-from-github)), and `MarkdownOptions(resolveHtml: true)` enables parse-time HTML block resolution, shared HTML/Markdown heading outlines, HTML remote-image discovery, inline `<a href>`/`<picture>` pairing, and GitHub HTML semantics with GitHub's tag allowlist or the engine's (`htmlTagSet`).
* **Dart 3 Sealed AST**: Exposes 18 block and 20 inline immutable node subtypes with `SourceSpan` tracking, exhaustive `switch` matching, and lazy document metadata.
* **Defense-in-Depth Security**: Enforces `MarkdownUrlPolicy.strict()` by default, GFM `tagfilter`, linear-time HTML sanitization, bounded nesting, and configurable `MarkdownBudgets` caps. See [Security Policy](SECURITY.md).
* **Virtualized Flutter Rendering**: Materializes only visible blocks in `SliverMarkdownDocument`, switches Light/Dark themes with zero re-parses, and gates remote images via `MarkdownImagePolicy`.
* **Navigation State**: Restores fractional reading places (`initialPlace`, `jumpToPlace`, with item places inside virtualised long lists, on by default in scrolling reading views at `MarkdownRenderOptions.virtualizedListMinItems` items via `virtualizeContainerItems`), maps source lines both ways (`scrollToLine`, `lineOfPlace`), keeps `<details>` open state in `MarkdownController` with `revealCollapsed` anchor jumps, and reports in-view blocks through `visibleBlocks` and `MarkdownBlockVisibility`.
* **Find, Highlights & Rendered Copy**: `MarkdownController.find` searches the text a reader sees in every block (not image alt text, nor the source of drawn formulas and diagrams), `setHighlights` paints the matches, `revealMatch` opens the disclosures that hide a match and scrolls to it, and `copyTextStyle: MarkdownTextStyle.rendered` copies browser `innerText`.
* **Configurable HTML Export & Block Decorators**: `MarkdownHtmlRenderOptions` controls heading ids, id namespace, link filtering and code and math hooks per export, `HtmlRenderer.renderDocument` writes a standalone page, and `MarkdownBuilderDelegates` takes `alertBuilder`, `footnoteSectionBuilder`, `definitionListBuilder`, `frontmatterBuilder` and `abbrBuilder`.
* **Native Math, Mermaid & Selection**: Includes built-in `tex_math_flutter` OpenType math, background-isolate `pele_dart` Mermaid rendering, cross-sliver `SelectionArea` support, and screen-reader `Semantics`.

## Built-In Ecosystem Integration & Custom Overrides

`markdown_engine_flutter` renders math formulas and Mermaid diagrams out of the box with no WebView or boilerplate builders, while keeping `MarkdownBuilderDelegates` open for overrides:

* **Built-In LaTeX Math ([`tex_math`](https://github.com/tkinnis/tex_math) / `tex_math_flutter`)**: Renders inline and display TeX formulas natively using the bundled OpenType math font and a dual-budget LRU cache. Set `enableBuiltInMath: false` or provide custom builders in `MarkdownBuilderDelegates`; see the [API Manual](doc/API_MANUAL.md).
* **Built-In Mermaid Diagrams ([`pele_dart`](https://github.com/tkinnis/pele_dart))**: Compiles fenced Mermaid code blocks offline on a bounded worker isolate pool with theme-reactive palettes, optional per-diagram `mermaidRenderTimeout` worker termination and replacement, and LRU caching. Pre-warm with `MarkdownBuiltInRenderers.warmUp()`, set `enableBuiltInMermaid: false`, or supply `diagramBuilder`; see the [API Manual](doc/API_MANUAL.md) for cache and worker controls.

## Specification Parity & Native AOT Benchmarks

Verified offline against vendored upstream specifications tracked in [`REFERENCE.md`](REFERENCE.md) via `dart run tool/verify_spec.dart --strict` (full report in [`doc/COVERAGE.md`](doc/COVERAGE.md)):

| Suite | Specification Fixture | Passed | Failed | Disabled | Total | Pass Rate |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| `commonmark` | CommonMark `0.31.2` (`spec.json`) | 652 | 0 | 0 | 652 | **100.0%** |
| `gfm_spec` | `cmark-gfm 0.29.0.gfm.13` (`test/spec.txt`) | 670 | 0 | 2 | 672 | **100.0%** |
| `gfm_extensions` | `cmark-gfm 0.29.0.gfm.13` (`test/extensions.txt`) | 30 | 0 | 0 | 30 | **100.0%** |

`tool/benchmark_suite.dart` times these native AOT workloads under `MarkdownOptions.gfm()` and fails CI when a median passes its ceiling. See [`doc/BENCHMARKS.md`](doc/BENCHMARKS.md) for the measured figures, the two-tier Flutter scoreboard against package:markdown, flutter_md and flutter_markdown_plus, adversarial resilience, Mermaid isolate measurements and macOS profile Impeller frame timings:

| Workload | Payload | Measures | CI ceiling (median) |
| :--- | ---: | :--- | ---: |
| `small_doc_parse_and_html` | 937 B (18 lines) | Full GFM parse + `toHtml()` | 2 ms |
| `medium_doc_parse_and_html` | 24.7 KB (479 lines) | README parse + `toHtml()` | 30 ms |
| `large_doc_5000_lines_parse` | 168.9 KB (4,996 lines) | Full AST parse | 200 ms |
| `incremental_single_paragraph_edit` | 168.9 KB (4,996 lines) | One paragraph edit through `IncrementalMarkdownParser` | 25 ms |
| `streaming_llm_50_chunks_per_chunk` | 2.1 KB / 50 chunks | `StreamingMarkdownController.append` per chunk | 5 ms |

## Workspace Packages

| Component | Path | Role |
| :--- | :--- | :--- |
| **`markdown_engine`** | [`packages/markdown_engine/`](packages/markdown_engine/README.md) | Pure-Dart CommonMark/GFM parser, sealed AST, HTML/text/JSON exporters, incremental/streaming parsers, and security budgets (`meta` only, Dart `^3.8.0`). |
| **`markdown_engine_flutter`** | [`packages/markdown_engine_flutter/`](packages/markdown_engine_flutter/README.md) | Flutter `MarkdownView`, `SliverMarkdownDocument`, built-in math and Mermaid renderers, theming, `MarkdownController`, `MarkdownDocumentReader`, and selection (`>=3.47.0`, Dart `^3.13.0`). |
| **Flutter Example** | [`packages/markdown_engine_flutter/example/`](https://github.com/tkinnis/markdown_engine/blob/main/packages/markdown_engine_flutter/example/lib/main.dart) | Standalone Flutter application demonstrating `MarkdownView` and `MarkdownTheme`. |
| **Markdown Studio** | [`studio/`](studio/README.md) | `markdown_engine Studio` macOS desktop inspection and streaming workbench (`>=3.47.0`, Dart `^3.13.0`). |
| **Verification Corpus** | [`corpus/`](corpus/README.md) | Vendored CommonMark `0.31.2` (`652` examples), GFM `0.29.0.gfm.13` (`672` + `30` examples), and recorded GitHub renderer (fixture count in [`REFERENCE.md`](REFERENCE.md)) suites plus extension, security, and streaming fixtures. |
| **Reference & Coverage** | [`REFERENCE.md`](REFERENCE.md) · [`doc/COVERAGE.md`](doc/COVERAGE.md) | Pinned upstream specifications, SHA-256 integrity hashes, and live spec compliance reports. |

## Markdown Studio

`markdown_engine Studio` (`studio/`) is a multi-pane macOS desktop workbench combining a live editor, streaming simulator, interactive heading outline, virtualized preview, link policy auditor, and AST/HTML/plain-text inspector; see the [Studio Guide](doc/STUDIO_GUIDE.md) for setup and workflows.

![markdown_engine Studio multi-pane desktop workbench in Light mode](doc/images/studio_workbench_light.png)

## Documentation

| Guide | Description |
| :--- | :--- |
| **[Architecture & Design](doc/ARCHITECTURE.md)** | Two-phase CommonMark/GFM pipeline, sealed AST, HTML sanitizer, URL policy, incremental/streaming design, and Flutter rendering layers. |
| **[API Manual](doc/API_MANUAL.md)** | Complete public API reference across `markdown_engine` and `markdown_engine_flutter`. |
| **[Markdown Showcase](doc/SHOWCASE.md)** | Every supported construct, drawn, with the option each extension needs. |
| **[Studio Guide](doc/STUDIO_GUIDE.md)** | `markdown_engine Studio` workbench layout, CLI launch flags, headless widget tests, and verification tools. |
| **[Reference Pins](REFERENCE.md)** | Pinned CommonMark `0.31.2` and `cmark-gfm` `0.29.0.gfm.13` specs and SHA-256 digests. |
| **[Coverage Matrix](doc/COVERAGE.md)** | Live CommonMark and GFM specification parity breakdown. |
| **[Benchmarks](doc/BENCHMARKS.md)** | Native Dart AOT measurements, incremental/streaming telemetry, charts, and regression ceilings. |
| **[Reference Sync](doc/REFERENCE_SYNC.md)** | Procedure for checking upstream releases and refreshing vendored specification fixtures. |
| **[Releasing](doc/RELEASING.md)** | Lockstep versioning checks, release tagging, and pub.dev publishing order. |
| **[Security Policy](SECURITY.md)** | Input budgets, URL scheme allowlisting, HTML sanitization, and vulnerability reporting. |

## License

* **`markdown_engine` & `markdown_engine_flutter`**: Copyright (c) 2026 Tony Kinnis — [MIT License](https://github.com/tkinnis/markdown_engine/blob/main/LICENSE).
