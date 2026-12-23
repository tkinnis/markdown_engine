# markdown_engine_flutter

[![CI](https://img.shields.io/github/actions/workflow/status/tkinnis/markdown_engine/ci.yml?branch=main&label=CI&logo=github)](https://github.com/tkinnis/markdown_engine/actions/workflows/ci.yml) [![Documentation](https://img.shields.io/badge/docs-GitHub%20Pages-0ea5e9)](https://tkinnis.github.io/markdown_engine/) [![CommonMark 0.31.2](https://img.shields.io/badge/spec-CommonMark%200.31.2-0284c7)](https://github.com/tkinnis/markdown_engine/blob/main/REFERENCE.md) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](https://github.com/tkinnis/markdown_engine/blob/main/packages/markdown_engine_flutter/LICENSE)

Flutter rendering widgets, built-in OpenType TeX math (`tex_math_flutter`) and vector Mermaid diagrams (`pele_dart`), Material and widgets-first theming, background isolate loading, native text selection, and live streaming support built on [`markdown_engine`](https://pub.dev/packages/markdown_engine).

## Installation

Add `markdown_engine_flutter` with the Flutter CLI (requires Dart `^3.13.0` and Flutter `>=3.47.0`):

```bash
flutter pub add markdown_engine_flutter
```

Importing `package:markdown_engine_flutter/markdown_engine_flutter.dart` also re-exports core parser, options, streaming, security, and AST types from `markdown_engine` (checked for non-breaking API compatibility against `0.2.1` in the [repository](https://github.com/tkinnis/markdown_engine)); `MarkdownOptions.github()` and `MarkdownOptions.githubComment()` render GitHub files and comments through every view; see the [API Manual](https://github.com/tkinnis/markdown_engine/blob/main/doc/API_MANUAL.md) for the complete symbol list and [Differences From GitHub](https://github.com/tkinnis/markdown_engine/blob/main/doc/API_MANUAL.md#differences-from-github) for theme recipes and documented differences.

## Quick Start

Wrap your subtree with `MarkdownTheme` (or inherit from Material `Theme`) and render documents with `MarkdownView`:

```dart
import 'package:flutter/material.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

Widget buildReader(BuildContext context, MarkdownController controller) {
  return MarkdownTheme(
    data: MarkdownThemeData.fromTheme(context),
    child: MarkdownView(
      '# Hello, Flutter Markdown\n\n> [!TIP]\n> Built natively with slivers.',
      controller: controller,
      padding: const EdgeInsets.all(20.0),
      delegates: MarkdownBuilderDelegates(
        imagePolicy: MarkdownImagePolicy.ask,
        onTapLink: (String destination, String? title) {
          // Handle relative documents or internal anchors.
        },
        onOpenWebLink: (Uri uri) {
          // Open validated http/https URIs in an external browser.
        },
      ),
    ),
  );
}
```

Use `MarkdownView.document(document: preParsed)` to display a pre-parsed `MarkdownDocument` with zero parsing work inside the widget, or compose `SliverMarkdownDocument` inside your own `CustomScrollView`. For bounded cards, chat bubbles, or popovers, pass `scrollable: false`.

## Key Features

* **Built-In Math & Mermaid**: Renders LaTeX math via `tex_math_flutter` and fenced Mermaid diagrams via `pele_dart` out of the box with dual-budget LRU caching.
* **Soft Breaks as Hard Breaks**: `MarkdownOptions.softBreakAsHardBreak` renders soft line breaks as hard breaks across `MarkdownView`, `SliverMarkdownDocument`, fast text, rich inline text, and the streaming canvas.
* **Zero-Reparse Theme & Render Options**: Caches parsed AST blocks across widget updates and re-derives colors, geometry metrics (`MarkdownBlockMetrics`, `MarkdownListMetrics`, `MarkdownTableMetrics`, `MarkdownChromeMetrics`), `MarkdownRenderOptions` (`headingSemantics`, `followStreamEnd`), and Mermaid palettes without re-parsing source text, with `MarkdownThemeData.toCss({dark})` exporting matching standalone CSS.
* **Directional RTL Support**: Mirrors blockquotes, alerts, ordered/unordered/task lists, definition lists, footnotes, `<details>` chevrons, Mermaid hover toolbars, horizontal overflow boxes, and unaligned table cells under `Directionality(textDirection: TextDirection.rtl)`, while explicitly aligned table columns (right-aligned included) stay on the side GitHub draws them.
* **Lazy Sliver Virtualization**: `SliverMarkdownDocument` materializes only visible blocks keyed by `blockId` (a streamed block by its type and start offset) while preserving off-screen disclosures, selections, and cached extents, and scrolling reading views virtualize top-level lists of `MarkdownRenderOptions.virtualizedListMinItems` (16) or more items item by item by default (`MarkdownRenderOptions.virtualizeContainerItems: true`; pass `false` to build every list whole).
* **Push-Based Streaming Views**: `MarkdownView.streaming` binds directly to `StreamingMarkdownController` without polling timers while freezing settled rich blocks.
* **Reading Position, Anchors & Block Visibility**: Restores a saved `MarkdownReadingPlace` with `initialPlace`, jumps by offset fraction, list item (`itemId`, `itemIndex` inside lists virtualised by `virtualizeContainerItems`) or source line (`jumpToPlace`, `scrollToLine`, `lineOfPlace`), puts a block nested in a quote, list item or other container at the viewport top when `alignNestedBlocks` is set (`MarkdownReadingPlace.nestedBlockId`), opens closed `<details>` disclosures on request (`revealCollapsed`, `isDetailsOpen`, `setDetailsOpen`), and reports the blocks in view through `MarkdownController.visibleBlocks` and `MarkdownBlockVisibility`.
* **Background Isolate Reader**: `MarkdownDocumentReader` parses short edits synchronously and offloads inputs of 4096 or more code units to an isolate with latest-wins coalescing. `update(source, edit: edit)` parses bounded edits incrementally, `reconcileBlockIds` keeps block identity across background parses, and `resolveInBackground` materializes chosen `MarkdownDocumentFacet`s inside the isolate.
* **Selection & Accessibility**: Integrates with `SelectionArea` and `SelectableRegion` with one selection container per multi-leaf block, keeps selected paragraphs mounted while a drag scrolls past them, supports full-document Cmd+A across off-screen slivers, and exposes screen-reader `Semantics`.
* **Block Decorations**: `blockDecorations` marks the blocks a host names by `blockId`, top-level or nested, with a decoration the host paints, such as a gutter bar beside the block that holds an editor caret; a change of the named blocks repaints them without a rebuild or a layout.
* **Find, Highlights & Rendered Copy**: `MarkdownController.find` searches the text a reader sees in every block (built or not, closed `<details>` included; image alt text and the source of drawn formulas and diagrams are left out), `setHighlights` paints the matches behind the text of mounted blocks, and `revealMatch` opens the disclosures that hide a match and scrolls it into view. `MarkdownRenderOptions(copyTextStyle: MarkdownTextStyle.rendered)` copies browser `innerText` for Select All and for a drag across blocks.
* **Block Decorator Builders**: `MarkdownBuilderDelegates` takes optional `alertBuilder`, `footnoteSectionBuilder`, `definitionListBuilder`, `frontmatterBuilder` and `abbrBuilder` that replace the chrome of an alert, footnote section, definition list, frontmatter card or abbreviation while the engine builds the content.
* **Defense-in-Depth Security**: Enforces `MarkdownUrlPolicy` (`delegates.urlPolicy ?? document.options.urlPolicy`) on interactive links, narrowed by an optional `linkFilter`, and gates rendered images with `resolveImageUrlPolicy` (the document's `imageUrlPolicy` included), exposing refusals to `imageRequestBuilder`, gates external images via `MarkdownImagePolicy`, and shares `isRemoteImageAddress` (`MarkdownBuilderDelegates.isRemoteImageUrl`) with the core AST collector.
* **Rich Native Widgets**: Renders headings with anchor navigation (including off-screen HTML anchors and `user-content-` prefix canonicalization under `MarkdownOptions(resolveHtml: true)`), GFM tables, task lists, GitHub alerts, frontmatter cards, disclosures, figures, definition lists, footnotes, `<picture>` light/dark sources with fallback metadata, and HTML blocks natively from core `HtmlBlockNode.resolvedBlocks` with zero build-time reparsing.

## Rendered Showcase

All rendered blocks adapt automatically across `MarkdownThemeData.light()` and `MarkdownThemeData.dark()` without re-parsing the source document:

| Light Theme (`MarkdownThemeData.light()`) | Dark Theme (`MarkdownThemeData.dark()`) |
| :---: | :---: |
| ![Light-theme MarkdownView rendering headings, alerts, task lists, tables, TeX math, Mermaid diagrams, and HTML keycaps](screenshots/showcase_light.png) | ![Dark-theme MarkdownView rendering headings, alerts, task lists, tables, TeX math, Mermaid diagrams, and HTML keycaps](screenshots/showcase_dark.png) |

HTML tables, aligned columns, `<kbd>` badges, description lists (`<dl>`), and interactive `<details>` disclosures map to native Flutter widgets:

![Native HTML table with keycaps, description lists, expanded details disclosures, and inline HTML typography](screenshots/html_and_disclosures.png)

## Built-In Math & Mermaid

`markdown_engine_flutter` renders inline and display LaTeX formulas alongside fenced Mermaid code blocks automatically. Pre-warm the font and diagram registry with `MarkdownBuiltInRenderers.warmUp()`, toggle `enableBuiltInMath` or `enableBuiltInMermaid`, or supply a custom `diagramBuilder`:

```dart
import 'dart:async' show unawaited;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

void initMarkdownRenderers() {
  // Optional: pre-loads the math font and primes Mermaid off the UI thread.
  unawaited(MarkdownBuiltInRenderers.warmUp());
}

MarkdownBuilderDelegates buildDiagramDelegates() {
  return MarkdownBuilderDelegates(
    enableBuiltInMath: true,
    enableBuiltInMermaid: true,
    diagramBuilder: (BuildContext context, CodeBlockNode node) {
      if (node.language == 'graphviz') {
        return Text('Custom diagram (${node.literal.length} chars)');
      }
      // Returning null keeps built-in Mermaid rendering for `mermaid` fences.
      return null;
    },
  );
}
```

See the [API Manual](https://github.com/tkinnis/markdown_engine/blob/main/doc/API_MANUAL.md) for custom math, code, and image builder overrides, cache budget tuning (`configureCaches`), and Mermaid worker pool controls including `MarkdownBuiltInRenderers.mermaidRenderTimeout`, and see the [Architecture Guide](https://github.com/tkinnis/markdown_engine/blob/main/doc/ARCHITECTURE.md) for internal isolate pool and LRU cache details.

### Late Position Reads & Block Reuse

Hold `MarkdownBuilderDelegates` in `State` (or construct them from `State` instance-method tear-offs, which compare equal under `==`) and opt into `buildersReadPositionsLate: true` when custom builders read live source positions through `MarkdownBlockScope.spanOf(context)` so unchanged blocks stay cached across preceding edits. Because an edited block between unchanged neighbours keeps its `blockId` with a new `contentIdentity`, key content caches on `blockId` and `contentIdentity` together, and note that a stateful custom builder widget's `State` survives edits to its block and must take the updated node in `State.didUpdateWidget`:

```dart
final class LivePreview extends StatefulWidget {
  const LivePreview({super.key, required this.source});
  final String source;

  @override
  State<LivePreview> createState() => _LivePreviewState();
}

final class _LivePreviewState extends State<LivePreview> {
  late final MarkdownBuilderDelegates _delegates = MarkdownBuilderDelegates(
    buildersReadPositionsLate: true,
    codeBlockBuilder: _buildCodeBlock,
  );

  Widget _buildCodeBlock(BuildContext context, CodeBlockNode node) {
    return ValueListenableBuilder<SourceSpan>(
      valueListenable: MarkdownBlockScope.spanOf(context),
      builder: (BuildContext ctx, SourceSpan span, Widget? _) {
        return Text('L${span.startLine}: ${node.literal}');
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return MarkdownView(widget.source, delegates: _delegates);
  }
}
```

## Streaming & Large Documents

### Streaming LLM Responses

Bind `MarkdownView.streaming` directly to a `StreamingMarkdownController` for zero-poll push-driven UI updates as chunks arrive:

```dart
final StreamingMarkdownController stream = StreamingMarkdownController();

Widget buildStreamingBubble() {
  return MarkdownView.streaming(
    controller: stream,
    renderOptions: const MarkdownRenderOptions(followStreamEnd: true),
    padding: const EdgeInsets.all(16.0),
  );
}

void onToken(String chunk) {
  stream.append(chunk);
}

void onComplete() {
  stream.finish();
}
```

### Background Isolate Reading

Offload large Markdown files (4096 or more UTF-16 code units by default) onto a background isolate with `MarkdownDocumentReader` and automatic latest-wins coalescing while keeping short edits synchronous:

```dart
final MarkdownDocumentReader reader = MarkdownDocumentReader(
  resolveInBackground: <MarkdownDocumentFacet>{MarkdownDocumentFacet.outline},
);

Future<void> loadMarkdown(String largeMarkdownText) async {
  await reader.update(largeMarkdownText);
}

Future<void> applyEdit(String editedText, MarkdownTextEdit edit) async {
  await reader.update(editedText, edit: edit);
}

Widget buildLoadedDocument() {
  return ListenableBuilder(
    listenable: reader,
    builder: (BuildContext context, Widget? child) {
      return MarkdownView.document(document: reader.document);
    },
  );
}
```

## Documentation & License

* **`markdown_engine_flutter`**: Copyright (c) 2026 Tony Kinnis — [MIT License](https://github.com/tkinnis/markdown_engine/blob/main/packages/markdown_engine_flutter/LICENSE).
* [Repository README](https://github.com/tkinnis/markdown_engine/blob/main/README.md) · [API Manual](https://github.com/tkinnis/markdown_engine/blob/main/doc/API_MANUAL.md) · [Markdown Showcase](https://github.com/tkinnis/markdown_engine/blob/main/doc/SHOWCASE.md) · [Architecture](https://github.com/tkinnis/markdown_engine/blob/main/doc/ARCHITECTURE.md) · [Coverage Matrix](https://github.com/tkinnis/markdown_engine/blob/main/doc/COVERAGE.md) · [Benchmarks](https://github.com/tkinnis/markdown_engine/blob/main/doc/BENCHMARKS.md) · [Security Policy](https://github.com/tkinnis/markdown_engine/blob/main/SECURITY.md)
