## Unreleased

### Added

- **HTML Anchor Navigation & `<picture>` Metadata Forwarding (`MarkdownController.scrollToAnchor`, `MarkdownView`)**: Extended `MarkdownController.scrollToAnchor` across `MarkdownView`, `SliverMarkdownDocument`, and `MarkdownView.streaming` to canonicalize `user-content-` anchor prefixes through a single key normalizer (only when `MarkdownOptions.resolveHtml` is `true`; with the default, `user-content-` stays part of the slug), resolve outer-to-inner AST block paths across `HtmlBlockNode.resolvedBlocks` and nested `<details>` disclosures when `MarkdownOptions.resolveHtml` is `true`, scroll off-screen HTML headings, `<a id>` / `<a name>` / `<a id href>` anchors, and container `id`s into view, update nested `MarkdownBlockScope` child spans inside pre-resolved HTML blocks, and forward `<picture>` `lightSourceSet` / `darkSource` / `lightSource` candidates alongside fallback `<img>` `title`, `width`, `height`, `widthText`, `heightText`, and `align` attributes to `MarkdownImageBuilder` and built-in image widgets.
- **Soft-Break-As-Hard-Break Rendering & Re-Exported GitHub Rule Enums**: Honoured `MarkdownOptions.softBreakAsHardBreak` across `MarkdownView` (scrolling and `scrollable: false`), `SliverMarkdownDocument`, `MarkdownView.streaming` (canvas, hybrid and widget tails), fast text and `MarkdownInlineText`, re-laying out and rebuilding cached blocks when only the option changes, and re-exported `MarkdownMathSyntax`, `MarkdownAlertPlacement` and `MarkdownSubscriptRule` from `package:markdown_engine_flutter/markdown_engine_flutter.dart`.
- **View-Layer Render Options (`MarkdownRenderOptions` & `MarkdownHeadingSemantics`)**: Extended `MarkdownRenderOptions` (`headingSemantics`, `copyTextStyle`, `virtualizeContainerItems`, `followStreamEnd`) and added `MarkdownHeadingSemantics` (`none`, `topLevel`, `all`) across `MarkdownView` (`.new`, `.document`, and `.streaming`), `SliverMarkdownDocument`, and `MarkdownBlockRenderContext`, re-exported `MarkdownTextStyle` from `markdown_engine_flutter`, and wired `headingSemantics` across widget-built headings (`MarkdownView`, `SliverMarkdownDocument`, settled hybrid-streaming prefixes, and hybrid streaming views after `finish()`), while text drawn on the single streaming canvas keeps one semantics label so toggling render-only flags updates presentation without re-parsing source.
- **Theme Metrics Objects, Typography & Colour Tokens (`MarkdownThemeData`)**: Added `const` `MarkdownBlockMetrics`, `MarkdownListMetrics`, `MarkdownTableMetrics`, and `MarkdownChromeMetrics` (each with `copyWith`, `lerp`, and value equality) covering renderer spacing, radii, borders, list marker widths, task-checkbox scaling, footnote gutters, `<kbd>`, `<details>` chevrons, image placeholders, frontmatter cards, and Mermaid chrome, alongside `headingFontWeight`, `highlightStyle`, `findMatchColor`, `currentFindMatchColor`, `taskCheckColor`, `inlineCodeForeground`, `inlineCodeBackground`, `inheritInlineCodeForeground`, `blockquoteForeground`, and `footnoteForeground` on `MarkdownThemeData`.
- **Standalone CSS Stylesheet Export (`MarkdownThemeData.toCss`)**: Added `MarkdownThemeData.toCss({MarkdownThemeData? dark})` to generate deterministic, CSS-escaped stylesheets with custom properties, logical directional layout rules, and optional `@media (prefers-color-scheme: dark)` palette blocks matching HTML emitted by `markdown_engine`.
- **Late Block Position Scope (`MarkdownBlockScope`)**: Added `MarkdownBlockScope` (`span`, `spanOf`, `maybeSpanOf`) exposing each rendered block's live `SourceSpan` as a `ValueListenable<SourceSpan>` updated across preceding edits without rebuilding the block subtree for custom builders and default-path block lookups, while built-in streaming Mermaid reads `CodeBlockNode.isFenceClosed` and a per-host active-stream listenable directly.
- **Opt-In Custom Builder Reuse Across Span Shifts (`MarkdownBuilderDelegates.buildersReadPositionsLate`)**: Added `buildersReadPositionsLate` (default `false`) to `MarkdownBuilderDelegates` (`copyWith`, `==`, `hashCode`) so consumers whose custom code, diagram, image, and math builders read positions via `MarkdownBlockScope.spanOf` reuse cached builder subtrees across line and offset shifts whenever `MarkdownBlockNode.contentIdentity` matches, and documented holding `MarkdownBuilderDelegates` in `State`.
- **Stream-End Auto-Scrolling (`MarkdownRenderOptions.followStreamEnd`)**: Added `MarkdownRenderOptions` (`followStreamEnd`, default `false`) on `MarkdownView` (`.new`, `.document`, and `.streaming`), `SliverMarkdownDocument`, and `MarkdownBlockRenderContext` to keep scrollable views pinned to `maxScrollExtent` across incoming chunks, document appends, and async trailing diagram or math layout updates, automatically disengaging when the user scrolls away from the bottom and re-engaging when scrolled back to the end or reset.
- **Per-Diagram Mermaid Worker Timeout (`MarkdownBuiltInRenderers.mermaidRenderTimeout`)**: Added `MarkdownBuiltInRenderers.mermaidRenderTimeout` (`Duration?`, default `null`) to bound per-diagram compilation time across persistent, auxiliary burst, and one-shot Mermaid worker isolates, immediately killing hung worker isolates, spawning a replacement persistent primary worker when the primary isolate is terminated, and rendering a non-cached diagnostic fallback card.
- **Re-Exported `isRemoteImageAddress`**: Re-exported `isRemoteImageAddress` from `package:markdown_engine_flutter/markdown_engine_flutter.dart`, alongside `MarkdownOptions.imageUrlPolicy` and `MarkdownUrlPolicy.allowDriveLetterPaths` on re-exported core configuration types.
- **Re-Exported Slug & Footnote Types**: Re-exported `MarkdownSlugStyle`, `MarkdownFootnoteLabelMatching`, and `MarkdownFootnoteReference` from `package:markdown_engine_flutter/markdown_engine_flutter.dart`.

### Changed

- **Directional RTL Layout & Ordered List Marker Sizing**: Switched blockquotes, GitHub alerts, ordered/unordered/task lists, definition lists, footnotes, `<details>` disclosure chevrons, Mermaid hover toolbars, horizontal overflow containers, standalone media alignment, and unaligned table cells (`TextAlign.start`) to directional `TextDirection`-aware geometry across widget, fast-leaf, and streaming-canvas renderers (changing right-to-left rendering output while keeping left-to-right output identical), and derived ordered list marker widths from `start + itemCount` with `TextAlign.end` alignment.
- **Single-Parse HTML Block Rendering (`MarkdownView` & `SliverMarkdownDocument`)**: Rendered `HtmlBlockNode` widgets from core's memoized HTML fragment resolution (preserving top-level `<table>` caption styling and single-pass plain-text fallback) and unified inline HTML attribute entity decoding onto core `entities.dart`, eliminating widget-build HTML fragment reparses across theme switches, parent rebuilds, and incremental `shiftSpan` edits.
- **Content-Identity Block Cache (`SliverMarkdownDocument`, `MarkdownView`)**: Keyed per-block widget caches by `blockId` for materialized blocks only and reused cached block subtrees whenever `MarkdownBlockNode.contentIdentity` matches, avoiding widget rebuilds across span-shifted suffix blocks and reconciled blocks in scrolling, non-scrolling, and multi-sliver `CustomScrollView` layouts.
- **Streaming View Resets Its Settled Canvas Check on Every Discard (`MarkdownView.streaming`)**: `MarkdownView.streaming` resets its settled-block canvas check on every notification whose settled prefix is 0 or shrinks, before any shortcut for empty or one-block documents. Together with the engine's count of 0 on every discard, a document whose settled blocks were discarded, including blocks that the same call parsed again, is never drawn on the canvas with a block it does not support.
- **Incremental Open-List Layout & Single-List Canvas Streaming (`MarkdownView.streaming`)**: `MarkdownView.streaming` renders multi-item single-list streams on `RenderMarkdownStreamingCanvas`, checks canvas eligibility only across unverified trailing list items both during active streaming and on settle transitions, and shares frozen prefix item layouts and painters in `O(1)` amortized work per chunk with binary-searched viewport painting.

### Fixed

- **Single Remote-Image Rule (`MarkdownBuilderDelegates.isRemoteImageUrl`)**: Forwarded `MarkdownBuilderDelegates.isRemoteImageUrl` directly to core `isRemoteImageAddress` and aligned rendered image validation on control/whitespace stripping without `<...>` unwrapping, removing duplicate scheme/authority parsing and classifying local Windows drive-letter paths (`[A-Za-z]:/` and `[A-Za-z]:\` with a single separator) and literal `<...>`-prefixed relative destinations as local while keeping single-letter authority URIs (`x://host`) remote in agreement with `MarkdownDocument.remoteImageAddresses`.
- **Slug-Style-Aware Heading Anchor Matching (`MarkdownController.scrollToAnchor`)**: Forwarded `MarkdownDocument.options.headingSlugStyle` through `MarkdownController` anchor matching and mounted heading anchor registration across `MarkdownView`, `SliverMarkdownDocument`, and `MarkdownView.streaming` (nested container headings included), omitting fallback `'section'` anchors on empty GitHub slugs.
### Verification Gates & Keystroke Profile Telemetry

- **Non-Breaking `0.2.1` Public API Gate (`tool/check_api_diff.dart`)**: Added automated public API and re-export verification against `0.2.1` in `tool/api_baseline_0.2.1.json`.
- **Keystroke Rebuild Profile Phase (`studio/lib/profile_benchmark_main.dart`)**: Added a 30-edit top-of-document keystroke `FrameTiming` and custom `codeBlockBuilder` / `imageBuilder` rebuild phase to `tool/run_macos_profile_benchmark.dart`.

## 0.2.1

Improved footnote back-link placement/rendering and fixed underline decoration painting across linked images.

### Rendering Fixes

- **Inline Footnote Back-Links (`↩︎`)**: Appended footnote back-reference links inline at the end of trailing paragraph blocks (falling back below non-paragraph blocks such as code blocks) using text variation selector `U+FE0E` (`↩︎`) so monochrome link styling renders cleanly on macOS without triggering emoji rendering or polluting copied text.
- **Linked Image Underline Exclusion**: Stopped applying link `TextDecoration.underline` across child `ImageNode`, `PictureInlineNode`, and inline `<img>` `WidgetSpan`s while preserving underlines on adjacent linked text and nested formatting spans.

## 0.2.0

Added interactive Mermaid diagram tap hooks, flattened SVG payload propagation, and hover overlay controls.

### Interactive Mermaid Diagrams

- **Tap-to-Zoom Hook (`onTapMermaid`)**: Added `MarkdownMermaidTapCallback` and `MarkdownMermaidDiagram` (`code`, `compiledBytes`, `svg`, `logicalSize`, `semanticsLabel`, `brightness`) to `MarkdownBuilderDelegates` and `BuiltInMermaidDiagram`.
- **Hover Overlay Controls**: Added a widgets-only top-right floating pill toolbar (`Zoom` and `Copy` / `Copied`) and `zoomIn` cursor on interactive Mermaid diagram cards while keeping non-interactive diagrams identical.
- **Worker & Cache SVG Propagation**: Propagated flattened SVG 1.1 markup across Mermaid worker isolates into `BuiltInMermaidSuccess` and `BuiltInMermaidCache` byte-budget accounting.

## 0.1.0

Initial public release of `markdown_engine_flutter`, delivering virtualized Flutter Markdown widgets, built-in OpenType TeX math and vector Mermaid rendering, native HTML block and inline conversion, theming, and selection support built atop `markdown_engine`.

### Views, Virtualization & Streaming

- **Core View Constructors (`MarkdownView`)**: Added default `MarkdownView(data)` (with automatic `IncrementalMarkdownParser` reuse on edits), `MarkdownView.document` for pre-parsed ASTs, and `MarkdownView.streaming` for push-driven token feeds.
- **Virtualized Sliver Layout (`SliverMarkdownDocument`)**: Implemented lazy block materialization keyed by `blockId`, `addAutomaticKeepAlives` selection preservation, `Float64List` extent estimation, and single-frame batched scroll-offset corrections.
- **Hybrid Streaming Pipeline**: Combined frozen settled-prefix slivers (`settledPrefixBlockCount`) with an isolated trailing streaming canvas and widget tail fallback for rich blocks, zero polling timers, and seamless post-`finish()` reuse.
- **Background Document Reader (`MarkdownDocumentReader`)**: Added a `ValueListenable<MarkdownDocument>` loader that parses short strings synchronously and offloads larger documents (4096 or more UTF-16 code units) to `Isolate.run` with latest-wins coalescing.

### Built-In Math, Mermaid & Native HTML Rendering

- **OpenType TeX Math (`tex_math_flutter`)**: Enabled native inline and display LaTeX math out of the box with `NewCMMath-Regular.otf`, alphabetic baseline alignment, spoken accessibility labels, and dual entry+byte LRU caching (1,024 entries / 8 MiB).
- **Vector Mermaid Diagrams (`pele_dart` + `vector_graphics`)**: Enabled offline Mermaid diagram compilation with theme-reactive `PelePalette` colors, calm unclosed streaming preview cards, error fallback cards, and dual entry+byte LRU caching (128 entries / 16 MiB).
- **Bounded Lazy Burst Mermaid Worker Pool**: Added `MarkdownBuiltInRenderers` lifecycle and cache controls (`warmUp()`, `configureCaches()`), persistent primary isolate reuse (`usePersistentMermaidIsolate`), bounded auxiliary burst workers (`maxMermaidConcurrentWorkers` with 15s idle teardown), and web `compute()` fallback.
- **Native HTML Block & Table Rendering**: Converted raw HTML fragments into native Flutter widgets for tables (`<table>` with captions, headers, footers, `colspan`, and alignment), description lists (`<dl>`), collapsible disclosures (`<details>`), figures (`<figure>`), aligned containers, headings, lists, blockquotes, and anchor targets.
- **Inline HTML Formatting**: Added native rendering across Markdown paragraphs and HTML blocks for highlights (`<mark>`), keycaps (`<kbd>`), abbreviation tooltips (`<abbr>`), theme-aware `<picture>` elements, subscripts/superscripts, underlines, quotes, inline code, breaks, and sized images.

### Theming, Selection, Navigation & Security

- **Theming (`MarkdownTheme` & `MarkdownThemeData`)**: Added `MarkdownTheme` and `MarkdownThemeData` with Material `ColorScheme` derivation, light/dark presets, `MarkdownAlertPalette` alert colors, smooth interpolation, and zero-reparse Light/Dark switching.
- **Release-Safe Selection (`SelectionArea` & `MarkdownRichText`)**: Integrated `SelectionArea` and `SelectableRegion` with `MarkdownRichText` layout readiness guards across debug, profile, and release builds, excluded UI chrome, and full-document Cmd+A / Copy across off-screen slivers.
- **Outline Navigation & Reading Tracking (`MarkdownController`)**: Added owner-scoped scroll controller attachment, `readingPlaceNotifier`, `scrollToAnchor()`, `scrollToLine()`, and `parseCount` telemetry.
- **Delegates, Policies & Accessibility (`MarkdownBuilderDelegates`)**: Added `MarkdownImagePolicy` remote image consent gating, `MarkdownUrlPolicy` link validation, custom builder overrides (`diagramBuilder`, math, code, and image builders), screen-reader `Semantics`, and keyboard focus controls.
