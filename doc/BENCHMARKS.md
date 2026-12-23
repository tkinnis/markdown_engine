# Benchmarks (Native AOT, Head-to-Head & macOS Profile)

This report presents the performance profile for `markdown_engine` (0.3.0) and `markdown_engine_flutter` (0.3.0) on Apple Silicon (Apple M4, macOS 15.6), measured on 2026-12-23. A section whose figures come from another day states its date.

It combines six suites:

* **Native Dart AOT**: Interleaved parser benchmarks (`tool/compare/bin/compare_parsers_aot.dart`) under `MarkdownOptions.gfm()`.
* **Flutter Test JIT & Widget Pumps**: Headless `800x600` benchmarks (`tool/compare/test/compare_flutter_bench_test.dart`) against `package:markdown` 7.4.0, `flutter_md` 0.3.1, and `flutter_markdown_plus` 1.1.0.
* **Mermaid Worker Isolate**: Persistent-worker, burst-pool and one-shot `compute()` measurements (`tool/compare/test/mermaid_worker_bench_test.dart`).
* **macOS `--profile` Impeller**: Live MetalSDF frame-timing telemetry (`studio/lib/profile_benchmark_main.dart`).
* **CI Regression Gate**: Standalone AOT bounds verified by `tool/benchmark_suite.dart` and `tool/benchmark_baseline.json`.
* **Release Regression Gate Against Published 0.2.1**: Head-to-head Native AOT and headless Flutter widget gate (`tool/release_compare.dart` and `tool/release_compare/`) comparing candidate builds against `v0.2.1`.

## Host Environment & Dependency Pins

All six suites target an idle Apple M4 host with zero concurrent Dart or Flutter workloads (suites 1–5 record the baseline tables below; suite 6 runs live head-to-head checks against `v0.2.1` and records its release run's result).

| Property | Value |
| :--- | :--- |
| CPU | Apple M4 |
| Architecture | arm64 |
| OS | macOS Version 15.6 (Build 24G84) |
| Logical Cores | 10 |
| Memory | 32 GiB |
| Dart SDK | 3.13.5 |
| Package Pins | `markdown_engine` 0.3.0 · `markdown_engine_flutter` 0.3.0 · `package:markdown` 7.4.0 · `flutter_md` 0.3.1 · `flutter_markdown_plus` 1.1.0 |
| Execution Modes | Native AOT (interleaved comparison & CI baseline) · Flutter Test JIT (interleaved VM parser & `800x600` widget pumps) · macOS `--profile` (Impeller MetalSDF) |
| Peak Process RSS (`benchmark_baseline.json`) | 80.05 MiB (`processMaxRssMb`) |

## Executive Scoreboard

The scoreboard separates matched baseline benchmarks from rich production capabilities so comparisons remain transparent:

* **Tier 1 (Apples-to-Apples Core Benchmarks)**: Aligns parser options, `selectable: false` widget settings, matched 31-pump streaming pacing, and disabled built-in math/Mermaid widgets (`B4a`) against raw-text packages.
* **Tier 2 (Rich Out-of-the-Box Capabilities)**: Measures production-default `SelectionArea` selection (`-Selectable`), native OpenType `TexMath`, `VectorGraphic` Mermaid diagrams, GitHub alerts, hybrid two-sliver streaming (`B4b`), live macOS `--profile` frames, and the Mermaid worker isolate.

### Tier 1 — Apples-to-Apples Core Benchmarks

The Flutter JIT and widget rows are the warmed (steady state) figures.

| Category | Workload | `markdown_engine` / `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.4.0` | `flutter_markdown_plus 1.1.0` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Native AOT** | Small (937 B) parse + HTML | **7.71 us** (115.90 MiB/s) | N/A | 162.25 us (5.51 MiB/s, 21.04x slower) | N/A |
| **Native AOT** | Medium (24.7 KB) parse + HTML | **246.68 us** (97.59 MiB/s) | N/A | 4.557 ms (5.28 MiB/s, 18.47x slower) | N/A |
| **Native AOT** | Large (4,996 lines) AST parse | **1.219 ms** (135.33 MiB/s) | N/A | 33.119 ms (4.98 MiB/s, 27.17x slower) | N/A |
| **Native AOT** | Large (4,996 lines) parse + HTML | **2.215 ms** (74.47 MiB/s) | N/A | 38.819 ms (4.25 MiB/s, 17.52x slower) | N/A |
| **Native AOT** | Incremental 1-para edit (4,996 lines) | **14.28 us** (1,457/1,458 reused, 85.36x vs own full) | N/A | 33.119 ms *(full re-parse, 2,319x slower)* | N/A |
| **Native AOT** | 50-chunk LLM stream (2.1 KB) | **0.94 us/chunk** (47.00 us total) | N/A | 175.56 us/chunk (8.778 ms total, 186.77x slower) | N/A |
| **Native AOT** | Adversarial (`<a ` * 5000 / `*a ` * 5000 / `$a ` * 5000 / 10 KB nested) | **573 / 472 / 431 / 338 us** (ok) | N/A | 6.342 / 6.261 / 4.868 / 4.657 ms (ok) | N/A |
| **Spec Parity** | CommonMark 0.31.2 / GFM 0.29.0 Spec / Ext | **652/652 · 670/670 · 30/30 (100.0%)** | N/A *(no HTML serializer)* | 641/652 · 641/670 · 22/30 | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Small (937 B) AST parse | **5.69 us** (p95 6.25 us; AST+HTML 8.67 us) | 6.73 us (p95 7.14 us) | 158.16 us (p95 159.03 us) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Medium (24.7 KB) AST parse | **157.10 us** (p95 173.06 us; AST+HTML 261.70 us) | 224.60 us (p95 237.48 us) | 4.157 ms (p95 4.179 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Large (4,996 lines) AST parse | **1.475 ms** (p95 1.989 ms; AST+HTML 2.473 ms) | 1.738 ms (p95 1.938 ms) | 35.640 ms (p95 42.803 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | 50-chunk LLM stream (2.1 KB) | **1.09 us/chunk** (p95 1.23 us, 54.50 us total) | 1.81 us/chunk (p95 1.94 us, 90.50 us total) | 190.73 us/chunk (p95 192.04 us, 9.537 ms total) | N/A *(wraps `package:markdown`)* |
| **Widget Core** | `B1`: 403-block build & pump (`selectable: false`) | **4.55 ms** (p95 6.70 ms; **3.52 ms** / p95 5.19 ms `.document`) | 18.33 ms (p95 19.92 ms; 17.69 ms pre-parsed) | N/A | 16.43 ms (p95 17.20 ms) |
| **Widget Core** | `B2`: Light <-> Dark toggle (`selectable: false`) | **0.84 ms/toggle** (p95 3.00 ms, 0 re-parses) | 15.88 ms/toggle (p95 18.64 ms, 0 re-parses) | N/A | 13.76 ms/toggle (p95 14.68 ms, 60 re-parses) |
| **Widget Core** | `B3`: 30-chunk prose stream (`selectable: false`, 31 pumps) | **5.17 ms** (p95 7.14 ms, 0.17 ms/chunk; + `finish()` 0.10 ms) | 5.62 ms (p95 7.46 ms, 0.19 ms/chunk) | N/A | 42.04 ms (p95 42.72 ms, 1.40 ms/chunk) |
| **Widget Core** | `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off, `selectable: false`) | 3.42 ms (p95 4.81 ms, 0.11 ms/chunk; + `finish()` 0.08 ms) / `B4a-Hybrid` 6.55 ms (p95 7.92 ms, + `finish()` 0.28 ms) | **3.30 ms** (p95 4.70 ms, 0.11 ms/chunk; raw text/code only) | N/A | 22.24 ms (p95 23.34 ms, 0.74 ms/chunk; raw blocks + full rebuild) |

> [!NOTE]
> `B4a` disables `enableBuiltInMath` and `enableBuiltInMermaid` so it renders only core text and code blocks like `flutter_md` and `flutter_markdown_plus`. `B4a-Hybrid` turns on `MarkdownOptions.extended()` alert callouts alongside raw math fallbacks, while Tier 2 `B4b` tests native `TexMath`, `VectorGraphic` Mermaid, and GitHub alerts end to end.

### Tier 2 — Rich Out-of-the-Box Capabilities

The widget rows are the warmed (steady state) figures. The macOS profile rows were measured on 2026-12-11.

| Category | Workload | `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.4.0` | `flutter_markdown_plus 1.1.0` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Widget Default** | `B1-Selectable`: 403-block build & pump (`selectable: true`) | **5.20 ms** (p95 6.39 ms; **4.15 ms** / p95 5.77 ms `.document`) | N/A *(see Tier 1 `B1` non-selectable)* | N/A | N/A *(see Tier 1 `B1` non-selectable)* |
| **Widget Default** | `B2-Selectable`: Light <-> Dark toggle (`selectable: true`) | **0.87 ms/toggle** (p95 1.20 ms, 0 re-parses) | N/A *(see Tier 1 `B2` non-selectable)* | N/A | N/A *(see Tier 1 `B2` non-selectable)* |
| **Widget Default** | `B3-Selectable`: 30-chunk prose stream (`selectable: true`, 31 pumps) | **4.87 ms** (p95 5.99 ms, 0.16 ms/chunk; + `finish()` 0.09 ms) | N/A *(see Tier 1 `B3` non-selectable)* | N/A | N/A *(see Tier 1 `B3` non-selectable)* |
| **Rich Mixed Stream** | `B4b-Cold`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (cold LRU) | **8.83 ms** (p95 9.47 ms, 0.29 ms/chunk; + `finish()` 0.31 ms; `mathLayouts=2`, `mermaidRenders=1`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **Rich Mixed Stream** | `B4b-Warm`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (warm LRU) | **7.63 ms** (p95 8.21 ms, 0.25 ms/chunk; + `finish()` 0.31 ms; `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **macOS Profile** | 500-section scroll (154 frames, Impeller MetalSDF) | **2.80 ms** build p50 (p95 3.41 ms) / **1.24 ms** raster p50 (p95 1.97 ms, 0 jank) | N/A | N/A | N/A |
| **macOS Profile** | 60Hz live streaming (48 chunks, 49 frames, Impeller MetalSDF) | **0.99 ms** build p50 (p95 2.14 ms) / **0.98 ms** raster p50 (p95 1.97 ms, 0 jank) | N/A | N/A | N/A |
| **Mermaid Isolate** | 10 distinct cold diagrams (`defaultMaxMermaidConcurrentWorkers=4`, `debugForceAsyncMermaidInTests=true`) | **13.72 ms** unwarmed seq / **9.49 ms** warmed seq (persistent) · 4.40 ms lazy burst / **3.76 ms** warm burst / 8.78 ms `cap=1` concurrent vs 4.18 ms one-shot `compute()` | N/A | N/A | N/A |

Key Tier 2 takeaways:

* **Full-Document Selection (`B3-Selectable`)**: With `selectable: true` enabled, `B3-Selectable` (4.87 ms p50, 5.99 ms p95) streams faster than non-selectable `flutter_md` (5.62 ms p50, 7.46 ms p95).
* **Rich Native Rendering Speed (`B4b-Warm`)**: `B4b-Warm` (7.63 ms) renders OpenType math, vector Mermaid diagrams, GitHub alerts, and text selection in about a third of the time `flutter_markdown_plus` takes for raw blocks (22.24 ms in Tier 1 `B4a`).

## Canonical Native AOT Benchmarks (`tool/compare/bin/compare_parsers_aot.dart`)

All Native AOT figures below come from the interleaved `compare_parsers_aot.dart --json` run comparing `markdown_engine` (`MarkdownOptions.gfm()`) against `package:markdown` 7.4.0 (`ExtensionSet.gitHubFlavored`, `enableTagfilter: true`). Each figure is the median of three runs.

| Workload | Payload | Samples x Batch | `markdown_engine` Mean | `markdown_engine` p50 | `markdown_engine` p95 | `markdown_engine` Throughput (p50) | `package:markdown 7.4.0` p50 (p95) | Speedup (p50) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small doc parse + HTML | 937 B (18 lines) | 25 x 400 | 7.75 us | **7.71 us** | 7.87 us | 115.90 MiB/s | 162.25 us (163.57 us, 5.51 MiB/s) | **21.04x** |
| Medium README parse + HTML | 24.7 KB (479 lines) | 25 x 25 | 247.12 us | **246.68 us** | 252.34 us | 97.59 MiB/s | 4.557 ms (4.652 ms, 5.28 MiB/s) | **18.47x** |
| Large 5,000-line AST parse | 168.9 KB (4,996 lines, 1,458 blocks) | 21 x 4 | 1.215 ms | **1.219 ms** | 1.283 ms | 135.33 MiB/s | 33.119 ms (33.367 ms, 4.98 MiB/s) | **27.17x** |
| Large 5,000-line parse + HTML | 168.9 KB (4,996 lines) | 21 x 4 | 2.225 ms | **2.215 ms** | 2.405 ms | 74.47 MiB/s | 38.819 ms (39.104 ms, 4.25 MiB/s) | **17.52x** |
| Incremental 1-paragraph edit | 168.9 KB (1,457/1,458 reused) | 25 x 25 | 14.59 us | **14.28 us** | 17.33 us | 11552.21 MiB/s | 33.119 ms *(full re-parse)* | **2,319x** (85.36x vs own full) |
| 50-chunk LLM stream (per chunk) | 2.1 KB / 50 chunks (47.00 us total) | 25 x 15 (5 for pkg) | 0.95 us/chunk | **0.94 us/chunk** | 1.01 us/chunk | 43.71 MiB/s | 175.56 us/chunk (177.17 us, 8.778 ms total) | **186.77x** |

```mermaid
xychart-beta horizontal
    title "Canonical Native AOT Median Latency (Sub-Millisecond & Interactive Workloads)"
    x-axis ["Small doc (~1 KB) parse + HTML", "Medium README (~25 KB) parse + HTML", "Incremental 1-paragraph edit", "Streaming LLM (avg / 50 chunks)"]
    y-axis "Median Microseconds (p50)" 0 --> 350
    bar [7.71, 246.68, 14.28, 0.94]
```

```mermaid
xychart-beta horizontal
    title "5,000-Line Document: Full AST Parse vs Incremental Single-Paragraph Edit"
    x-axis ["Large doc (5k lines) full AST parse", "Incremental 1-paragraph edit"]
    y-axis "Median Microseconds (p50)" 0 --> 1600
    bar [1219.00, 14.28]
```

### Adversarial Resilience (`compare_parsers_aot.dart`)

Each run takes the median of up to five interleaved passes per input; each figure is the median of three runs.

| Adversarial Input | Payload | `markdown_engine` | `package:markdown 7.4.0` | Speedup & Defense Mechanism |
| :--- | ---: | ---: | ---: | :--- |
| 5,000 unmatched `<` (`<a ` * 5000) | 15,000 B (14.6 KB) | **573.00 us** (ok, 30,007 chars) | 6.342 ms (ok, 30,007 chars) | **11.07x** faster; bounded linear raw-HTML / angle scan |
| 5,000 unmatched `*` (`*a ` * 5000) | 15,000 B (14.6 KB) | **472.00 us** (ok, 15,007 chars) | 6.261 ms (ok, 15,007 chars) | **13.26x** faster; linear `_coalesceTextNodes` and bounded delimiter stack |
| 5,000 unmatched `$` (`$a ` * 5000, `math: true`) | 15,000 B (14.6 KB) | **431.00 us** (ok, 15,007 chars) | 4.868 ms (ok, 15,007 chars) | **11.29x** faster; early unmatched-`$` fast-path bailout |
| 10 KB nested emphasis (`*a ` * 1706 + core + ` a*` * 1706) | 10,240 B (10.0 KB) | **338.00 us** (ok, 10,696 chars) | 4.657 ms (ok, 11,144 chars) | **13.78x** faster; bounded depth (`maxNestingDepth`) |

### Specification Parity (CommonMark 0.31.2 & GFM 0.29.0)

| Suite | Active Cases | `markdown_engine` | `package:markdown 7.4.0` | `flutter_md 0.3.1` |
| :--- | ---: | ---: | ---: | :--- |
| CommonMark 0.31.2 | 652 | **652 / 652 (100.0%)** | 641 / 652 (98.3%, 0 errors) | N/A *(no HTML serializer; diverges on `__bold__` -> underline, Setext headings, reference links, `<url>` autolinks, HTML entities, 4-space indented code, raw HTML)* |
| GFM 0.29.0 Spec | 670 (2 disabled) | **670 / 670 (100.0%)** | 641 / 670 (95.7%, 0 errors) | N/A *(no HTML serializer)* |
| GFM 0.29.0 Extensions | 30 (1 ignored) | **30 / 30 (100.0%)** | 22 / 30 (73.3%, 0 errors) | N/A *(no HTML serializer)* |

## Flutter Test JIT Parser Throughput & Spec Trade-Offs (`compare_flutter_bench_test.dart`)

Because `flutter_md` 0.3.1 depends on Flutter widgets and cannot run in a pure-Dart AOT CLI binary, parser benchmarks across `markdown_engine`, `flutter_md`, and `package:markdown` execute interleaved inside the `flutter test` JIT VM.

The suite prints every parser and widget row in two regimes. The warmed (steady state) figures follow a warm-up long enough for every package to reach its optimized JIT code, which stands in for a release AOT build; they are the comparison bar, and the tables in this section and the next hold them. The cold figures follow a short warm-up and show how fast each package is in the first moments of a debug or JIT process; [Cold JIT Figures](#cold-jit-figures) holds them for information. Every figure is the median of five runs of the suite. [`tool/compare/README.md`](https://github.com/tkinnis/markdown_engine/blob/main/tool/compare/README.md) describes both regimes and how the warm-up lengths are chosen.

| Workload | Payload | `markdown_engine` p50 (p95) | `flutter_md 0.3.1` p50 (p95) | `package:markdown 7.4.0` p50 (p95) |
| :--- | ---: | ---: | ---: | ---: |
| Small doc AST | 937 B | **5.69 us** (p95 6.25 us, 157.05 MiB/s; AST+HTML 8.67 us, p95 9.16 us) | 6.73 us (p95 7.14 us, 132.78 MiB/s) | 158.16 us (p95 159.03 us, 5.65 MiB/s) |
| Medium README AST | 24.7 KB | **157.10 us** (p95 173.06 us, 153.24 MiB/s; AST+HTML 261.70 us, p95 275.85 us) | 224.60 us (p95 237.48 us, 107.19 MiB/s) | 4.157 ms (p95 4.179 ms, 5.79 MiB/s) |
| Large 5,000-line AST | 168.9 KB (4,996 lines) | **1.475 ms** (p95 1.989 ms, 111.84 MiB/s; AST+HTML 2.473 ms, p95 2.630 ms) | 1.738 ms (p95 1.938 ms, 94.92 MiB/s) | 35.640 ms (p95 42.803 ms, 4.63 MiB/s) |
| 50-chunk LLM stream | 2.1 KB / 50 chunks | **1.09 us/chunk** (p95 1.23 us, 54.50 us total) | 1.81 us/chunk (p95 1.94 us, 90.50 us total) | 190.73 us/chunk (p95 192.04 us, 9.537 ms total) |

Key trade-offs observed in this suite:

* **Specification & Security Scope**: `flutter_md` 0.3.1 omits CommonMark/GFM compliance (for example Setext headings, reference links, `<url>` autolinks, HTML entities, indented code, and raw HTML), HTML serialization, `MarkdownUrlPolicy`, and `MarkdownBudgets`.
* **Steady state**: `markdown_engine` parses faster than `flutter_md` on every row, 1.18x on the 937 B document, 1.43x on Medium, 1.18x on Large and 1.66x per streamed chunk, while doing that extra work. On Large its p95 (1.989 ms) is slightly above `flutter_md`'s (1.938 ms).
* **Cold start**: Before the VM has optimized the code, `flutter_md` leads on the 937 B document and on the 50-chunk stream.

## Headless Flutter Widget Benchmarks (`800x600` Viewport)

Each widget benchmark runs a long warm-up (60 to 200 rounds, printed in its heading) followed by 10 timed interleaved round-robin rounds (ABC/BCA/CAB) in an `800x600` `MaterialApp` viewport. Tier 1 matches `selectable: false` and 31 streaming pumps across all packages, while Tier 2 measures `markdown_engine_flutter`'s production-default `selectable: true` and built-in math, Mermaid, and alert rendering (`B4b`).

### Tier 1 Core Widget Benchmarks (`selectable: false`, Matched 31 Pumps)

| Benchmark | `markdown_engine_flutter` (`selectable: false`) | `flutter_md 0.3.1` (`selectable: false`) | `flutter_markdown_plus 1.1.0` (`selectable: false`) | Observations |
| :--- | ---: | ---: | ---: | :--- |
| `B1`: 403-block build & pump (`data`) | **4.55 ms** (p95 6.70 ms, iqr 1.32 ms) | 18.33 ms (p95 19.92 ms) | 16.43 ms (p95 17.20 ms, iqr 0.35 ms) | Lazy `SliverMarkdownDocument` + fast leaf render boxes (4.03x faster than `flutter_md`, 3.61x faster than `flutter_markdown_plus`) |
| `B1`: 403-block pre-parsed (`.document`) | **3.52 ms** (p95 5.19 ms, iqr 1.21 ms) | 17.69 ms (p95 19.42 ms) | N/A *(parses inside widget)* | 5.03x faster than pre-parsed `flutter_md` |
| `B2`: Light <-> Dark toggle (4 timed toggles/round) | **0.84 ms/toggle** (p95 3.00 ms, iqr 0.11 ms, 0 re-parses) | 15.88 ms/toggle (p95 18.64 ms, iqr 1.22 ms, 0 re-parses) | 13.76 ms/toggle (p95 14.68 ms, iqr 0.44 ms, 60 re-parses) | 18.90x faster than `flutter_md`, 16.38x faster than `flutter_markdown_plus` (zero AST re-parses) |
| `B3`: 30-chunk prose LLM stream (31 pumps) | **5.17 ms** (p95 7.14 ms, 0.17 ms/chunk) \| + `finish()` 0.10 ms (p95 0.12 ms) | 5.62 ms (p95 7.46 ms, 0.19 ms/chunk) | 42.04 ms (p95 42.72 ms, 1.40 ms/chunk) | Push listeners (0 polling timers), streaming fast paths, and tail canvas: 1.09x faster than `flutter_md` and 8.13x faster than `flutter_markdown_plus` |
| `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off) | 3.42 ms (p95 4.81 ms, 0.11 ms/chunk) \| + `finish()` 0.08 ms (p95 0.09 ms) | **3.30 ms** (p95 4.70 ms, 0.11 ms/chunk) | 22.24 ms (p95 23.34 ms, 0.74 ms/chunk) | 0.12 ms (4%) behind `flutter_md` over the whole stream while enforcing GFM parity and security guards, and 6.50x faster than `flutter_markdown_plus` on matched raw-block streaming |
| `B4a-Hybrid`: 30-chunk mixed stream (alerts + raw math fallback, math/Mermaid off) | 6.55 ms (p95 7.92 ms, 0.22 ms/chunk) \| + `finish()` 0.28 ms (p95 0.31 ms) | N/A *(no alert blocks)* | N/A *(no alert blocks)* | 3.40x faster than `flutter_markdown_plus`'s raw-block 22.24 ms while rendering GitHub alerts in the settled prefix sliver |

### Tier 2 Rich Out-of-the-Box Widget Benchmarks (`selectable: true` Default & Native Math/Mermaid)

| Benchmark | `markdown_engine_flutter` (`selectable: true`) | `+ finish()` Delta | Cache / Structural Telemetry & Comparison |
| :--- | ---: | ---: | :--- |
| `B1-Selectable`: 403-block build & pump (`data`) | **5.20 ms** (p95 6.39 ms, iqr 1.54 ms) | N/A | 3.52x faster than non-selectable `flutter_md` (18.33 ms) and 3.16x faster than non-selectable `flutter_markdown_plus` (16.43 ms) |
| `B1-Selectable`: 403-block pre-parsed (`.document`) | **4.15 ms** (p95 5.77 ms, iqr 1.04 ms) | N/A | Full `SelectionArea` + `MarkdownRichText` safety active across virtualized slivers |
| `B2-Selectable`: Light <-> Dark toggle (4 timed toggles/round) | **0.87 ms/toggle** (p95 1.20 ms, iqr 0.11 ms) | N/A | 0 re-parses; 18.25x faster than non-selectable `flutter_md` (15.88 ms) and 15.82x faster than non-selectable `flutter_markdown_plus` (13.76 ms) |
| `B3-Selectable`: 30-chunk prose LLM stream (31 pumps) | **4.87 ms** (p95 5.99 ms, 0.16 ms/chunk) | 0.09 ms (p95 0.12 ms) | 1.15x faster than non-selectable `flutter_md` (5.62 ms) with full selection enabled |
| `B4b-Cold`: 30-chunk mixed stream (cold LRU cache) | **8.83 ms** (p95 9.47 ms, 0.29 ms/chunk) | 0.31 ms (p95 0.35 ms) | `mathLayouts=2`, `mermaidRenders=1`; renders native `TexMath`, `VectorGraphic` Mermaid, and alerts 2.52x faster than `flutter_markdown_plus` (22.24 ms raw blocks) |
| `B4b-Warm`: 30-chunk mixed stream (warm LRU cache) | **7.63 ms** (p95 8.21 ms, 0.25 ms/chunk) | 0.31 ms (p95 0.35 ms) | `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`; 2.91x faster than `flutter_markdown_plus` (22.24 ms raw blocks) |

### Cold JIT Figures

These rows follow a short warm-up (5 to 8 parser rounds, 2 widget rounds), so they show JIT warm-up and not the speed of a release build. They are informational.

| Workload | `markdown_engine` / `markdown_engine_flutter` p50 (p95) | `flutter_md 0.3.1` p50 (p95) | `package:markdown 7.4.0` / `flutter_markdown_plus 1.1.0` p50 (p95) |
| :--- | ---: | ---: | ---: |
| Small doc AST | 10.19 us (p95 12.93 us) | **7.57 us** (p95 9.34 us) | 160.65 us (p95 168.73 us) |
| Medium README AST | **171.70 us** (p95 195.00 us) | 223.10 us (p95 228.79 us) | 4.067 ms (p95 4.077 ms) |
| Large 5,000-line AST | **1.419 ms** (p95 1.776 ms) | 1.719 ms (p95 1.954 ms) | 35.020 ms (p95 36.303 ms) |
| 50-chunk LLM stream | 5.83 us/chunk (p95 8.96 us, 291.50 us total) | **1.98 us/chunk** (p95 2.60 us, 99.00 us total) | 188.74 us/chunk (p95 198.51 us, 9.437 ms total) |
| `B1`: build & pump (`data`) | **10.24 ms** (p95 12.56 ms) | 19.85 ms (p95 24.27 ms) | 24.83 ms (p95 36.25 ms) |
| `B1`: pre-parsed (`.document`) | **7.63 ms** (p95 8.57 ms) | 20.43 ms (p95 22.03 ms) | N/A |
| `B2`: Light <-> Dark toggle | **1.53 ms** (p95 1.91 ms) | 15.91 ms (p95 16.98 ms) | 14.58 ms (p95 16.29 ms) |
| `B3`: 30-chunk prose stream | 10.43 ms (p95 11.43 ms) | **9.43 ms** (p95 11.00 ms) | 53.97 ms (p95 67.22 ms) |
| `B4a`: 30-chunk mixed stream | 7.73 ms (p95 8.31 ms) | **5.96 ms** (p95 7.67 ms) | 32.09 ms (p95 36.99 ms) |
| `B4a-Hybrid` | 13.19 ms (p95 15.22 ms) | N/A | N/A |
| `B1-Selectable` (`data` / `.document`) | 9.88 ms (p95 12.02 ms) / 8.32 ms (p95 9.83 ms) | N/A | N/A |
| `B2-Selectable` | 1.58 ms (p95 2.00 ms) | N/A | N/A |
| `B3-Selectable` | 10.03 ms (p95 11.34 ms) | N/A | N/A |
| `B4b-Cold` / `B4b-Warm` | 18.29 ms (p95 23.13 ms) / 15.35 ms (p95 18.33 ms) | N/A | N/A |

## Real macOS `--profile` Impeller Frame Timings (`studio/lib/profile_benchmark_main.dart`)

Measured on 2026-12-11 via `dart run tool/run_macos_profile_benchmark.dart --no-pub --timeout=300` under Impeller MetalSDF after `MarkdownBuiltInRenderers.warmUp()`. Frame timings come from live `SchedulerBinding.instance.addTimingsCallback` across 500-section scrolling, 60Hz streaming and top-of-document keystroke edits with native math, Mermaid, and hybrid canvas rendering.

| Workload | Frames | Build (p50 / p95 / p99 / max) | Raster (p50 / p95 / p99 / max) | Jank (> 16.67 ms) |
| :--- | ---: | ---: | ---: | ---: |
| 500-section scroll (`TexMath` + Mermaid + tables + alerts) | 154 | **2.80 ms** / 3.41 ms / 3.68 ms / 5.30 ms | **1.24 ms** / 1.97 ms / 2.06 ms / 2.15 ms | **0** build, **0** raster, **0** total |
| 60Hz live streaming (48 chunks with math & Mermaid) | 49 | **0.99 ms** / 2.14 ms / 6.57 ms / 10.56 ms | **0.98 ms** / 1.97 ms / 2.69 ms / 3.09 ms | **0** build, **0** raster, **0** total |
| Keystroke (30 top-of-document edits, 500 sections) | 34 | **2.37 ms** / 2.93 ms / 3.55 ms / 3.85 ms | **1.62 ms** / 2.16 ms / 2.73 ms / 2.92 ms | **0** build, **0** raster, **0** total |

Across the three `--profile` phases (154 scroll frames, 49 streaming frames and 34 keystroke frames), `MarkdownBuiltInRenderers` (with 1,024-entry / 8 MiB math and 128-entry / 16 MiB Mermaid LRU caches) recorded 312 math layouts (31 cache hits) and 12 Mermaid renders (1 cache hit) with zero jank frames against the 60 Hz (16.67 ms) budget. The keystroke phase tracks `codeBlockBuilder` and `imageBuilder` rebuild counts alongside `FrameTiming` percentiles and recorded 0 code-block and 0 image rebuilds.

## Mermaid Worker Isolate (`tool/compare/test/mermaid_worker_bench_test.dart`)

The measurements below were recorded on an idle host across 10 distinct cold Mermaid diagrams (2 warmup + 10 interleaved rounds under `debugForceAsyncMermaidInTests = true`, `defaultMaxMermaidConcurrentWorkers = 4`), comparing `usePersistentMermaidIsolate = true` (one pre-warmed primary isolate that scales lazily to the bounded burst pool under concurrency) against `usePersistentMermaidIsolate = false` (one-shot `compute()`). Each figure is the median of three runs.

| Dispatch Pattern (10 Distinct Cold Diagrams) | Persistent Isolate (`usePersistentMermaidIsolate = true`) | One-Shot `compute()` (`usePersistentMermaidIsolate = false`) | Notes |
| :--- | ---: | ---: | :--- |
| Unwarmed sequential | **13.72 ms** (p95 16.17 ms) | 18.17 ms (p95 30.39 ms) | Persistent primary worker avoids 9 extra isolate spawns and repeated `pele_dart` + compiler setup (**1.32x** faster persistent) |
| Post-`warmUp()` sequential | **9.49 ms** (p95 12.55 ms) | 13.56 ms (p95 25.28 ms) | Pre-warmed primary worker serves sequential diagrams with zero spawn or warm-up cost (**1.43x** faster persistent) |

Post-`warmUp()` concurrent dispatch (`Future.wait`) over the same 10 diagrams:

| Concurrent Mode | Total (p95) | Notes |
| :--- | ---: | :--- |
| Persistent + lazy burst | 4.40 ms (p95 7.18 ms) | 0.95x vs `compute()` (the burst workers spawn during the dispatch) |
| Persistent + warm burst | **3.76 ms** (p95 7.47 ms) | 1.11x vs `compute()` |
| Single persistent worker (`cap=1`) | 8.78 ms (p95 11.36 ms) | Serializes on 1 isolate; the lazy burst pool is 2.00x faster |
| One-shot `compute()` | 4.18 ms (p95 7.86 ms) | Fans across 10 isolates |

`usePersistentMermaidIsolate = true` keeps one pre-warmed primary isolate for sequential renders and scales lazily to `defaultMaxMermaidConcurrentWorkers` under concurrency. On the 10-core Apple M4, this defaults to 4 workers with 15s idle burst teardown.

* **Concurrent burst suite**: Re-run `mermaid_worker_bench_test.dart` on an idle host to compare lazy burst, warm burst, single-worker (`cap=1`), and one-shot `compute()` concurrency.

## CI Regression Ceilings, Relative Baseline Checks & Structural Telemetry (`tool/benchmark_suite.dart`)

`dart run tool/benchmark_suite.dart --check-regressions` runs a standalone Native AOT regression gate (updating [`tool/benchmark_baseline.json`](https://github.com/tkinnis/markdown_engine/blob/main/tool/benchmark_baseline.json) when `--update-baseline` is passed) to verify memory bounds, block reuse, suffix identity, prefix settling, generous `O(N^2)` sanity ceilings, and relative median bounds (`<= +15%` default via `--relative-tolerance`, configurable to `0.10`–`0.15`, enforced automatically on the matching idle reference host and report-only on shared CI runners). In addition to the five core GFM workloads (`small_doc_parse_and_html`, `medium_doc_parse_and_html`, `large_doc_5000_lines_parse`, `incremental_single_paragraph_edit`, `streaming_llm_50_chunks_per_chunk`), `tool/benchmark_suite.dart` runs eight additional workloads (`html_heavy_readme_parse_and_html`, `k56_5000_lines_parse`, `guide_550kb_parse`, `incremental_plan_routing`, `incremental_top_paragraph_edit`, `incremental_footnote_doc_edit`, `incremental_metadata_edit`, and `suffix_identity_after_edit`), building each workload's fixture immediately before warmup and timed sampling via `runBenchmarkWorkloads` and letting it go out of scope afterwards so earlier fixtures do not remain live on the heap during subsequent workloads. It also times seven raw HTML workloads under each of the two GitHub presets. Canonical parser comparisons live in the interleaved `compare_parsers_aot.dart` section above.

| CI Check / Telemetry Metric | Measured Value | CI Gate / Threshold | Status / Notes |
| :--- | ---: | ---: | :--- |
| Peak Process RSS (`processMaxRssMb`) | **80.05 MiB** | Telemetry | Peak resident set across the full 27-benchmark AOT run |
| `small_doc_parse_and_html` (standalone CI p50) | 8.06 us (mean 8.23 us, p95 9.31 us, 110.80 MiB/s) | <= 2.000 ms (2,000 us) | **PASS** |
| `medium_doc_parse_and_html` (standalone CI p50) | 251.96 us (mean 252.23 us, p95 254.41 us, 95.55 MiB/s) | <= 30.000 ms (30,000 us) | **PASS** |
| `html_heavy_readme_parse_and_html` (standalone CI p50) | 192.45 us (mean 192.77 us, p95 197.28 us, 95.70 MiB/s) | <= 50.000 ms (50,000 us) | **PASS** |
| `large_doc_5000_lines_parse` (standalone CI p50) | 1.199 ms (mean 1.193 ms, p95 1.209 ms, 137.59 MiB/s) | <= 200.000 ms (200,000 us) | **PASS** |
| `k56_5000_lines_parse` (standalone CI p50) | 1.216 ms (mean 1.204 ms, p95 1.304 ms, 118.11 MiB/s) | <= 250.000 ms (250,000 us) | **PASS** |
| `guide_550kb_parse` (standalone CI p50) | 3.151 ms (mean 3.090 ms, p95 3.328 ms, 171.38 MiB/s) | <= 600.000 ms (600,000 us) | **PASS** |
| `incremental_plan_routing` (standalone CI p50) | 0.47 us (mean 0.47 us, p95 0.48 us) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_single_paragraph_edit` (standalone CI p50) | 14.64 us (mean 16.74 us, p95 30.34 us, 11268.14 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** (edited line 2480 of 4996) |
| `incremental_top_paragraph_edit` (standalone CI p50) | 21.36 us (mean 22.46 us, p95 25.07 us, 7723.11 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_footnote_doc_edit` (standalone CI p50) | 1.283 ms (mean 1.287 ms, p95 1.310 ms, 129.12 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_metadata_edit` (standalone CI p50) | 246.32 us (mean 249.23 us, p95 269.64 us, 669.85 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `suffix_identity_after_edit` (standalone CI p50) | 22.68 us (mean 23.90 us, p95 28.51 us, 6332.35 MiB/s) | <= 35.000 ms (35,000 us) | **PASS** |
| `streaming_llm_50_chunks_per_chunk` (standalone CI p50) | 0.94 us (mean 0.94 us, p95 0.96 us, 43.80 MiB/s, 46.90 us session) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_reused_block_ratio` | **1,457 / 1,458 (99.93%)** (`reusedRatio: 0.9993`) | >= 0.90 (90%) | **PASS** (`reparsedBlocks: 1`) |
| `incremental_vs_full_speedup` | **81.90x** standalone CI (85.36x canonical interleaved) | >= 2.00x | **PASS** |
| `streaming_settled_blocks` | **14 / 15** frozen before `finish()` | >= 1 block | **PASS** (`finalBlockCount: 15`) |
| `suffix_identity_preserved_ids` | **1,582 / 1,582 (100.0%)** (`preservedIdRatio: 1.0`) | >= 0.95 (95%) | **PASS** |

`tool/benchmark_suite.dart` also registers stable incremental regression IDs for `incremental_plan_routing` (`<= 5.000 ms`), `incremental_top_paragraph_edit` (`<= 25.000 ms`), `incremental_footnote_doc_edit` (`<= 25.000 ms`), and `incremental_metadata_edit` (`<= 25.000 ms`), refreshed on an idle reference host via `--update-baseline`.

## What the GitHub Presets Cost

`MarkdownOptions.github()` and `MarkdownOptions.githubComment()` turn on `resolveHtml`: the whole document goes through one HTML tree builder, so a tag opened in one block holds the blocks after it, as on GitHub. That work comes on top of the Markdown parse, and only documents that hold raw HTML pay it. Native AOT figures on an Apple M4, each the median of three runs, on the workloads `tool/release_compare.dart` counts:

| Workload | `MarkdownOptions.gfm()` | `MarkdownOptions.github()` | `MarkdownOptions.githubComment()` |
| :--- | ---: | ---: | ---: |
| HTML-heavy README (20 KB), parse + `toHtml()` | 0.18 ms | 1.15 ms (6.4x) | 1.11 ms (6.2x) |
| `doc/SHOWCASE.md`, parse + `toHtml()` | 0.37 ms | 0.84 ms (2.3x) | 0.78 ms (2.1x) |
| 5,000-line document, parse + `toHtml()` | 2.08 ms | 2.57 ms (1.2x) | 2.42 ms (1.2x) |
| One edit inside a `<div>` around 1,000 paragraphs | 10.1 us | 37.6 us (3.7x) | 37.6 us (3.7x) |
| README after a `<b>` that never closes, streamed in 200 chunks, per chunk | 6.7 us | 85.9 us (13x) | 85.6 us (13x) |

* **Streaming under an unclosed inline tag**: while a tag such as `<b>` stays open, everything after it belongs to one HTML tree, and each chunk turns that whole tree into document blocks again. A chunk therefore costs more as the stream grows: with chunks of the same size, 0.08 ms per chunk over 200 chunks, 0.13 ms over 400 and 0.20 ms over 800 under `MarkdownOptions.github()`, against 7 to 10 us at every length under `MarkdownOptions.gfm()`. Once the tree holds more than `MarkdownBudgets.maxHtmlInlines` inlines (4,000 by default, reached after about 220 KB of this text), each chunk also reads the tree again from the tag that opened it: over 1,600 chunks (250 KB) the average is 1.2 ms per chunk. An unclosed `<code>` or `<tt>` costs more, since the white space between blocks is text under it and takes inlines of its own: 0.30 ms per chunk over 200 chunks, 0.53 ms over 400, 2.9 ms over 800 and 9.4 ms over 1,600. Closing the tag takes the blocks after it out of the tree: with the tag closed after one paragraph, the same streams cost 0.02 to 0.04 ms per chunk.
* **The other rows**: a full parse, and an edit inside a long HTML container, also cost more than under `MarkdownOptions.gfm()` or `MarkdownOptions()`. The more raw HTML a document holds, the larger the difference.
* **Turning it off**: `const MarkdownOptions.github().copyWith(resolveHtml: false)` keeps the preset's other choices and streams and edits at the `MarkdownOptions.gfm()` figures. Each raw HTML block is then read on its own, so a tag does not reach past its block.

## Release Regression Gate Against Published 0.2.1 (`tool/release_compare.dart`)

`dart run tool/release_compare.dart` enforces head-to-head non-regression against the published `v0.2.1` release on the same host, complementing the relative baseline checks in `tool/benchmark_suite.dart`. `tool/release_compare/README.md` holds the full protocol; in short:

* **Purposes**: `release` (head against `0.2.1`), `card` (a card's head against its base and against `0.2.1`) and `calibration` (`0.2.1` against itself on three disjoint seed sets). Every purpose shares the gate layout set, so calibration measures the R layouts every card and release run uses.
* **Core layouts**: 29 pure-Dart workloads (three of them type into the 5,000-line fixture carrying 500 link definitions) timed in `<runDir>` as `dartaotruntime --new_gen_semi_initial_size=32 --new_gen_semi_max_size=32` on AOT snapshots of the worker built in 49 pad layouts per side. Three guarded, SDK-free pad sites (a `noSuchMethod` override the precompiler places before all other code, a `toString` override, a function after `main`) shift code in 4-byte steps; every build must keep its side's plain (name, size) sequence outside the pad bodies, and every hot function must take at least 8 of 16 mod-64 classes. Rotating palindromes of the sides balance position and self-precedence; time pools over 25 layouts (49 when the H/R or H/B SE exceeds `0.25%`). `--guard <side>=<dir>` requires every timed `.nm` of a side to equal a reference run's; a card or release run without a reference for R (and in card runs for R′ and B) is DIAGNOSTIC.
* **Core verdict (the work rule)**: work is timed-region retired instructions per op from counted builds of `L0`-`L7` run in `<runDir>` with `--new_gen_semi_initial_size=32 --new_gen_semi_max_size=32`, 3 rounds per side, each run's figure the median over its timed samples (so the work of a rare GC pause does not count; a change that allocates more still shows in its own instructions and in peak RSS above the 32 MB semi-space floor). `core_incremental_first_edit_only`, whose setup keeps 8 documents alive that its edits do not own, counts in `<runDir>` with `--new_gen_semi_initial_size=512 --new_gen_semi_max_size=512` on its count workers, so its work excludes GC and its allocation is bounded only by peak RSS on the timed runs (at 32 MB). The pinned 512 MB semi-space faults fresh pages in samples 0-1 (about 6 M instructions against 4.2 M after) and completes 2 scavenges at 512.0 MB before sample 8, so its run figure is the median of the last 7 of 15 counted samples (samples 8..14), the steady regime free of GC; a steady sample more than `10%` from their median, or a run in which no sample before the 7 lies more than `10%` above it (the step was not seen), voids its work (REVIEW). An R′/R delta outside `±0.10%` or a non-finite delta voids the row's work (REVIEW); a counter that reads no instructions stops the run (exit `2`); RSS above `1.10` blocks. A card run judges the card on its own cost: a pooled H/B work delta of `+0.10%` or more blocks (cause `card`), time never blocks, an H/B estimate above `1.010` or upper bound above `1.020` lists the row, and an H/R estimate above `1.03` lists it as "over 3% vs 0.2.1, same card work"; B/R and H/R work at the line and H/R or B/R time above `1.010` go to a base-debt section (`base` or `card + base`), held for `0.3.0`, that never changes the verdict. A release run blocks on H/R work of `+0.10%` or more, lists an H/R estimate above `1.03` with the same work and blocks it otherwise, and lists a row above `1.010` or with an upper bound above `1.020`. Owner-accepted work and release-time allowances live in `tool/release_compare/lib/accepted_rows.dart` (`acceptedRows`), each scoped to one card's runs or to release runs; see `## Ledger and verdicts` in `tool/release_compare/README.md` for the scopes and the release, card and base-debt rules. Ten counted GitHub-preset rows (five documents under `MarkdownOptions.github()` and `MarkdownOptions.githubComment()`) gate a card run on their H/B work at the same `+0.10%` line and accepted-rows table when the base has the presets, with no time, RSS or A/A measure; a release run against `0.2.1` lists them as candidate-only, not compared.
* **Flutter**: index-paired Hodges-Lehmann estimate with a two-stage round count; an estimate above `1.03` blocks, above `1.010` is listed.
* **Run verdict**: BLOCK > REVIEW > LISTED > PASS, exiting `1`, `3`, `4` and `0`; errors exit `2`. Only PASS is clean.
* **Host**: foreign CPU from host-wide ticks minus the gate's own rusage, a `2.5`-core bound, per-unit repeats, and VOID (statistics withheld, exit `3`) when more than 10% of a suite's units stay over the bound.
* **Ledger**: every run, DIAGNOSTIC ones included, appends a line keyed by the head, base and harness git trees; a second gating run on content with a PASS, LISTED, BLOCK or FAIL is refused.
* **Limitations**: allocations are not counted directly (work counts instructions under `--new_gen_semi_initial_size=32 --new_gen_semi_max_size=32`, and memory is bounded by peak RSS `<= 1.10` above the pinned 32 MB semi-space floor, about 46 MiB on light rows); a side without an identity reference is unguarded; Flutter card runs compare H with B only, and Flutter rows have no work count.

The tests pin the rule's simulated rates: a core family-wise null rate of crossing the `1.03` line `<= 2%` over the 29 workloads at per-layout SD `0.8`-`2.11%`, Gaussian and with one-sided `+10%` and `+26%` tails, and `+4%` at SD `2.11%` crosses it at least `95%` of the time; Flutter null BLOCK `<= 0.1%` at per-round SD `1.5`-`3%`, and `+4%` blocks at least `90%` of the time.

```bash
(cd tool/release_compare && flutter pub get && flutter test)
dart run tool/release_compare.dart --purpose calibration --wait-for-idle=30m
dart run tool/release_compare.dart --purpose card --card <id> --base <base checkout> --wait-for-idle=30m
dart run tool/release_compare.dart --purpose release --wait-for-idle=30m
```

### Release Run Against 0.2.1 (2026-12-23)

The release run of 2026-12-23 at head `fc82c54` is a **DIAGNOSTIC** run, not a gating attempt, because it has no identity guard for R, so the timed builds are checked only by the layout invariant (pre-flight foreign CPU 0.45 cores; 1,167 core CPU units, 8 repeated and 3 marked; 396 Flutter CPU units, 1 repeated and 0 marked). Both suites report **BLOCK**: 26 of the 29 core rows pass, 1 is listed, 1 blocks, and 1 needs review; 4 of the 17 Flutter rows pass, 2 are listed, and 11 block, and the peak RSS of 7 Flutter rows exceeds `1.10`. Parsing takes less time than `0.2.1` on every full-parse row, and a keystroke rebuild about half; the first build of every document but the medium one, a scroll, a reader update and a mixed stream take longer. The tables hold every core row that does not pass and every Flutter row.

| Core row | Verdict | Work H/R | Time H/R [upper bound] | Peak RSS H/R |
| :--- | :--- | ---: | ---: | ---: |
| `core_incremental_edit_top` | LISTED: listed: time | -3.629% | 1.0133x [1.0185x] | 1.039x |
| `core_streaming_50_chunks` | BLOCK: work; time | +1.367% | 1.0670x [1.0703x] | 1.037x |
| `core_incremental_first_edit_only` | REVIEW: work void: no step before the steady samples | -4.427% | 0.9759x [0.9855x] | 0.994x |

| Flutter row | Verdict | Estimate [95% Wilcoxon CI] | Rounds | Peak RSS H/R |
| :--- | :--- | ---: | ---: | ---: |
| `flutter_html_heavy_view_first_build` | BLOCK | 1.224x [1.217x, 1.232x] | 30 | 1.077x |
| `flutter_streaming_mixed_30_chunks` | BLOCK | 1.154x [1.146x, 1.160x] | 20 | 1.187x (over `1.10`) |
| `flutter_html_heavy_sliver_first_build` | BLOCK | 1.114x [1.106x, 1.122x] | 18 | 1.136x (over `1.10`) |
| `flutter_math_mermaid_warm_first_build` | BLOCK | 1.103x [1.099x, 1.114x] | 30 | 1.089x |
| `flutter_5000_lines_sliver_first_build` | BLOCK | 1.096x [1.090x, 1.102x] | 26 | 1.051x |
| `flutter_5000_lines_view_first_build` | BLOCK | 1.092x [1.083x, 1.101x] | 18 | 1.097x |
| `flutter_5000_lines_scroll` | BLOCK | 1.087x [1.081x, 1.094x] | 10 | 1.087x |
| `flutter_math_mermaid_cold_first_build` | BLOCK | 1.080x [1.073x, 1.087x] | 30 | 1.123x (over `1.10`) |
| `flutter_guide_550kb_sliver_first_build` | BLOCK | 1.063x [1.058x, 1.071x] | 26 | 1.125x (over `1.10`) |
| `flutter_small_non_scrollable_first_build` | BLOCK | 1.062x [1.054x, 1.069x] | 30 | 1.068x |
| `flutter_document_reader_5000_lines_update` | BLOCK | 1.043x [1.034x, 1.052x] | 18 | 1.052x |
| `flutter_small_view_first_build` | LISTED | 1.024x [1.019x, 1.030x] | 30 | 1.105x (over `1.10`) |
| `flutter_guide_550kb_view_first_build` | LISTED | 1.014x [1.008x, 1.020x] | 30 | 1.135x (over `1.10`) |
| `flutter_medium_view_first_build` | PASS | 1.002x [0.996x, 1.008x] | 30 | 1.128x (over `1.10`) |
| `flutter_theme_toggle_light_dark` | PASS | 0.916x [0.912x, 0.919x] | 30 | 1.091x |
| `flutter_keystroke_data_rebuild_30_edits` | PASS | 0.536x [0.532x, 0.540x] | 10 | 1.066x |
| `flutter_keystroke_rebuild_30_edits` | PASS | 0.501x [0.497x, 0.505x] | 10 | 1.087x |

`flutter_container_items_open` and `flutter_container_items_open_virtual` exercise `MarkdownRenderOptions.virtualizeContainerItems`, which `0.2.1` lacks: they are candidate-only, so the run neither builds nor times them and no verdict covers them. `virtualizeContainerItems` is on by default in 0.3.0, but no document a Flutter row renders has a top-level list of 16 or more items (the longest top-level lists hold 4 items in the small document, 3 in the medium and guide documents and 2 in the K56, keystroke and streaming documents; the HTML-heavy and math and Mermaid documents have none), so every Flutter row builds its lists whole under either setting; what the default adds to those rows is the scan of a sliver's top-level blocks for a long list when it first builds a document.

## Methodology & Fairness Invariants

Every parser and widget benchmark runs deterministic in-memory fixtures with zero filesystem or network I/O inside timed windows, checking HTML/AST parity outside timed sampling.

* **Interleaved Round-Robin Ordering**: `compare_parsers_aot.dart`, `compare_flutter_bench_test.dart`, and `mermaid_worker_bench_test.dart` rotate participant order (ABC/BCA/CAB) each round so jitter and thermal drift affect every package equally.
* **Matched `selectable: false` vs `-Selectable`**: Tier 1 widget benchmarks (`B1`–`B4a`) pass `selectable: false` to match `flutter_md` and `flutter_markdown_plus`; Tier 2 enables production-default `selectable: true` (`SelectionArea` + `MarkdownRichText`).
* **Matched 31-Pump Streaming & `+ finish()` Delta**: `B3`, `B4a`, and `B4b` run 1 reset pump plus 30 active chunk pumps (31 total) identically across all engines, reporting `controller.finish()` separately as `+ finish()`.
* **Per-Workload Fixture Isolation (`tool/benchmark_suite.dart`)**: `runBenchmarkWorkloads` constructs each workload's fixture and verifies parity immediately before its warmup and timed batches, then lets the fixture and any baseline AST go out of scope before the next workload begins so no fixture outlives its own workload.
* **Batching, Percentiles & Throughput**: Microsecond runs time `batchIterations` consecutive calls in one `Stopwatch` window with dead-code sinks, reporting `p50` and `p95` latencies alongside MiB/s (`(bytes / (1024 * 1024)) / (medianUs / 1e6)`).

## Exact Reproducible Commands

```bash
# 1. Run standalone Native AOT CI regression checks (with JSON & baseline update)
dart run tool/benchmark_suite.dart --update-baseline --check-regressions --json

# 2. Run canonical interleaved Native AOT parser, adversarial & spec parity comparison
(cd tool/compare && flutter pub get)
dart compile exe tool/compare/bin/compare_parsers_aot.dart -o /tmp/compare_parsers.exe
/tmp/compare_parsers.exe --json
rm -f /tmp/compare_parsers.exe

# 3. Run Flutter Test JIT parser throughput, CommonMark spot checks & 800x600 widget benchmarks
(cd tool/compare && flutter test --no-pub test/compare_flutter_bench_test.dart)

# 4. Run Mermaid worker isolate benchmark (10 distinct cold diagrams, 4 concurrent modes + sequential)
(cd tool/compare && flutter test --no-pub test/mermaid_worker_bench_test.dart)

# 5. Run real macOS --profile Impeller frame-time benchmark (500-section scroll + 60Hz streaming)
dart run tool/run_macos_profile_benchmark.dart --no-pub --timeout=300

# 6. Run head-to-head release regression gate against published v0.2.1 on an idle host
(cd tool/release_compare && flutter pub get && flutter test)
dart run tool/release_compare.dart
```
