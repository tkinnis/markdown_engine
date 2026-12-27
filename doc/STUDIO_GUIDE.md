# Markdown Studio Guide

**`markdown_engine Studio`** (`studio/`) is a macOS Flutter inspection and streaming workbench for **`markdown_engine`** and **`markdown_engine_flutter`**. Test built-in presets, Light/Dark theme switching, live LLM chunk streaming, outline jumps, link auditing, and AST/HTML/plain-text inspection in one desktop app.

---

## 1. Workbench Architecture & Layout

`MarkdownStudioApp` (`studio/lib/main.dart`) coordinates a multi-pane workspace across six modules alongside a macOS `--profile` benchmark entry point:

```mermaid
flowchart LR
  Toolbar["Top Toolbar (Presets / Light-Dark Theme + Parses Counter / Streaming / Outline / Inspector)"] --> App["MarkdownStudioApp (main.dart)"]
  App --> Left["Left Pane: Live Markdown Editor OR StudioStreamingPane (Play / Pause / Step / Finish / Reset)"]
  App --> Outline["StudioOutlinePanel (controller.outline -> scrollToAnchor)"]
  App --> Preview["Center Pane: MarkdownView / MarkdownView.streaming + StudioBuilders + Link Audit"]
  App --> Inspector["Right Pane: StudioInspectorPane (AST & SourceSpans / HTML / Plain Text)"]
```

| Module | Role |
| :--- | :--- |
| `studio/lib/main.dart` | Root `MarkdownStudioApp` coordinating presets, `MarkdownBuiltInRenderers.warmUp()`, Light/Dark themes, `MarkdownController` telemetry, streaming playback, CLI launch flags, and link banners. |
| `studio/lib/studio_presets.dart` | Defines `StudioPresetId` and the ten `studioPresets` entries. |
| `studio/lib/background_preview.dart` | `BackgroundPreview`: the preview of a preset with `readsInBackground`, read through a `MarkdownDocumentReader`. |
| `studio/lib/studio_streaming_pane.dart` | Implements `StudioStreamingPane` with Play, Pause, Step, Finish, and Reset controls, chunk speed slider (`20..400 ms`), `settledBlockCount`, and parse microsecond telemetry. |
| `studio/lib/studio_outline_panel.dart` | Implements `StudioOutlinePanel`, following `MarkdownController.readingPlaceNotifier` without scroll-frame rebuilds and jumping to headings via `controller.scrollToAnchor`. |
| `studio/lib/studio_builders.dart` | Supplies `buildStudioDelegates` (built-in math and Mermaid rendering plus syntax-highlighted code blocks) and memoized `auditDocumentLinks` metrics. |
| `studio/lib/studio_inspector.dart` | Implements `StudioInspectorPane` with tabs for an expandable AST and `SourceSpan` tree, memoized `toHtml()`, and memoized `toPlainText()` with copy actions. |
| `studio/lib/profile_benchmark_main.dart` | Headless macOS `--profile` `FrameTiming` benchmark measuring 500-section scrolling, 60Hz streaming, and 30-edit top-of-document keystroke rebuilds via `tool/run_macos_profile_benchmark.dart`. |

![markdown_engine Studio multi-pane workbench in Light mode](images/studio_workbench_light.png)

### CLI Launch Flags

`MarkdownStudioApp.fromArgs` accepts optional command-line launch flags when running `studio`:

* `--preset=<id>`: Select an initial preset (`showcase`, `comprehensiveGuide`, `kitchenSink`, `alertsAndHtml`, `security`, `stress500`, `githubFile`, `githubComment`, `htmlRoundBlocks`, or `longTightList`, matched case-insensitively).
* `--dark`: Start the workbench in dark mode.
* `--streaming`: Start in LLM Streaming Simulator mode.
* `--stream-finish`: Apply all streaming chunks immediately on startup.
* `--stream-steps=<n>`: Apply `n` initial streaming chunks on startup.
* `--scroll=<px>`: Set an initial vertical scroll offset in logical pixels.
* `--anchor=<slug>`: Scroll to a matching heading or anchor slug on startup.

---

## 2. Key Interactive Workflows

* **Preset Sample Selector**: Switch between ten built-in sample documents targeting parser features, security rules, and sliver virtualization:

| Preset Label | `--preset` ID | Scope |
| :--- | :--- | :--- |
| **CommonMark & GFM Showcase** | `showcase` | Tables, task lists, footnotes, OpenType TeX math, and vector Mermaid diagrams. |
| **Comprehensive Markdown Guide** | `comprehensiveGuide` | Full Markdown syntax guide, all 33 Mermaid diagram families, and LaTeX math gallery. |
| **Kitchen Sink (Visual Parity)** | `kitchenSink` | Every AST block and inline node alongside CJK/RTL text and security checks. |
| **Alerts, Frontmatter & HTML** | `alertsAndHtml` | YAML frontmatter, all five GitHub alerts, `<details>`, `<figure>`, `<kbd>`, and `<abbr>`. |
| **Security & Sanitization** | `security` | `MarkdownUrlPolicy` scheme filtering, HTML sanitization, and remote image gating. |
| **500-Section Virtualization Stress** | `stress500` | 1,500+ top-level blocks rendered lazily via `SliverMarkdownDocument`. |
| **GitHub File Rendering** | `githubFile` | `MarkdownOptions.github()`: gemoji, alerts, footnotes, math, `<details>`, and literal highlight and smart punctuation. |
| **GitHub Comment Rendering** | `githubComment` | `MarkdownOptions.githubComment()`: hard line breaks, no heading anchors, and literal leading frontmatter. |
| **HTML Round Blocks (Background Parse)** | `htmlRoundBlocks` | HTML link, heading and bold elements that each hold several blocks, in a document `MarkdownDocumentReader` parses in a background isolate. |
| **Long Tight List** | `longTightList` | 20,000 list items with no blank line between them. |

* **Zero-Reparse Theme Toggle**: Flip Light and Dark modes while watching the `Parses: <controller.parseCount>` chip stay constant to confirm zero redundant AST reparses.
* **LLM Streaming Simulator**: Toggle **Streaming Mode** to step or play chunks (`20..400 ms/chunk`) through `MarkdownView.streaming`, observing `settledBlockCount` grow while per-chunk latency stays low.
* **Math, Mermaid, Images & Link Audit**: Preview native OpenType math and Mermaid diagrams alongside `MarkdownImagePolicy.ask` consent controls, live allowed/blocked link counts, and link-tap snackbars.
* **AST, HTML & Plain-Text Inspector**: Inspect the expandable AST with exact `blockId` and `SourceSpan` line/offset ranges, raw `document.toHtml()` output, and `document.toPlainText()` previews.

![markdown_engine Studio in Dark mode with LLM Streaming Simulator active](images/studio_streaming_dark.png)

---

## 3. Prerequisites, Headless Tests & Launch

`studio/` is an internal `publish_to: none` workspace application targeting Flutter `>=3.47.0` and Dart `^3.13.0`, with workspace `any` constraints verified by `tool/check_versions.dart`.

Resolve workspace dependencies from the repository root, run `studio/test/widget_test.dart`, or launch the macOS desktop workbench:

```bash
flutter pub get
(cd studio && flutter test)
(cd studio && flutter run -d macos)
```

---

## 4. Accompanying CLI Verification Tools

Use the CLI scripts under `tool/` to check CommonMark/GFM parity, `REFERENCE.md` hashes, lockstep versions, and native AOT performance:

```bash
# Verify CommonMark 0.31.2, GFM 0.29.0.gfm.13, and GitHub corpus parity
dart run tool/verify_spec.dart --strict
dart run tool/verify_spec.dart --github

# Verify vendored corpus/spec/ and corpus/github/ SHA-256 hashes against REFERENCE.md
dart run tool/sync_reference.dart --verify

# Verify lockstep package versions and non-breaking public API compatibility
dart run tool/check_versions.dart
dart run tool/check_api_diff.dart

# Run native AOT benchmarks (add --json for machine-readable output)
dart run tool/benchmark_suite.dart --check-regressions

# Run real macOS --profile Impeller frame-time benchmark (500-section scroll + 60Hz streaming)
dart run tool/run_macos_profile_benchmark.dart
```
