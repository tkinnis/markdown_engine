# Benchmarks (Native AOT, Head-to-Head & macOS Profile)

This report presents the performance profile for `markdown_engine` (0.3.0) and `markdown_engine_flutter` (0.3.0) on Apple Silicon (Apple M4, macOS 15.6), measured on 2026-12-11 at `61925cc`.

It combines six suites:

* **Native Dart AOT**: Interleaved parser benchmarks (`tool/compare/bin/compare_parsers_aot.dart`) under `MarkdownOptions.gfm()`.
* **Flutter Test JIT & Widget Pumps**: Headless `800x600` benchmarks (`tool/compare/test/compare_flutter_bench_test.dart`) against `package:markdown` 7.3.1, `flutter_md` 0.3.1, and `flutter_markdown_plus` 1.0.12.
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
| Package Pins | `markdown_engine` 0.3.0 · `markdown_engine_flutter` 0.3.0 · `package:markdown` 7.3.1 · `flutter_md` 0.3.1 · `flutter_markdown_plus` 1.0.12 |
| Execution Modes | Native AOT (interleaved comparison & CI baseline) · Flutter Test JIT (interleaved VM parser & `800x600` widget pumps) · macOS `--profile` (Impeller MetalSDF) |
| Peak Process RSS (`benchmark_baseline.json`) | 69.05 MiB (`processMaxRssMb`) |

## Executive Scoreboard

The scoreboard separates matched baseline benchmarks from rich production capabilities so comparisons remain transparent:

* **Tier 1 (Apples-to-Apples Core Benchmarks)**: Aligns parser options, `selectable: false` widget settings, matched 31-pump streaming pacing, and disabled built-in math/Mermaid widgets (`B4a`) against raw-text packages.
* **Tier 2 (Rich Out-of-the-Box Capabilities)**: Measures production-default `SelectionArea` selection (`-Selectable`), native OpenType `TexMath`, `VectorGraphic` Mermaid diagrams, GitHub alerts, hybrid two-sliver streaming (`B4b`), live macOS `--profile` frames, and the Mermaid worker isolate.

### Tier 1 — Apples-to-Apples Core Benchmarks

| Category | Workload | `markdown_engine` / `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.3.1` | `flutter_markdown_plus 1.0.12` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Native AOT** | Small (937 B) parse + HTML | **8.42 us** (106.13 MiB/s) | N/A | 199.12 us (4.49 MiB/s, 23.65x slower) | N/A |
| **Native AOT** | Medium (24.7 KB) parse + HTML | **270.28 us** (89.07 MiB/s) | N/A | 5.304 ms (4.54 MiB/s, 19.62x slower) | N/A |
| **Native AOT** | Large (4,996 lines) AST parse | **1.398 ms** (118.02 MiB/s) | N/A | 37.938 ms (4.35 MiB/s, 27.14x slower) | N/A |
| **Native AOT** | Large (4,996 lines) parse + HTML | **2.312 ms** (71.37 MiB/s) | N/A | 46.182 ms (3.57 MiB/s, 19.98x slower) | N/A |
| **Native AOT** | Incremental 1-para edit (4,996 lines) | **13.96 us** (1,457/1,458 reused, 100.13x vs own full) | N/A | 37.938 ms *(full re-parse, 2,717.64x slower)* | N/A |
| **Native AOT** | 50-chunk LLM stream (2.1 KB) | **0.90 us/chunk** (45.00 us total) | N/A | 225.99 us/chunk (11.300 ms total, 251.10x slower) | N/A |
| **Native AOT** | Adversarial (`<a ` * 5000 / `*a ` * 5000 / `$a ` * 5000 / 10 KB nested) | **574 / 468 / 426 / 334 us** (ok) | N/A | 8.244 / 6.657 / 5.879 / 25.256 ms (ok) | N/A |
| **Spec Parity** | CommonMark 0.31.2 / GFM 0.29.0 Spec / Ext | **652/652 · 670/670 · 30/30 (100.0%)** | N/A *(no HTML serializer)* | 641/652 · 644/670 · 22/30 | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Small (937 B) AST parse | 9.65 us (p95 11.58 us; AST+HTML 13.22 us) | **8.02 us** (p95 9.21 us) | 217.89 us (p95 224.64 us) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Medium (24.7 KB) AST parse | **170.30 us** (p95 189.08 us; AST+HTML 279.50 us) | 232.20 us (p95 252.51 us) | 5.321 ms (p95 5.364 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Large (4,996 lines) AST parse | **1.502 ms** (p95 2.171 ms; AST+HTML 2.563 ms) | 1.826 ms (p95 2.392 ms) | 46.302 ms (p95 47.478 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | 50-chunk LLM stream (2.1 KB) | 3.98 us/chunk (p95 5.91 us, 199.00 us total; **0.90 us/chunk AOT**) | **2.01 us/chunk** (**p95 2.46 us**, 100.50 us total; AOT N/A) | 270.27 us/chunk (p95 274.52 us, 13.514 ms total) | N/A *(wraps `package:markdown`)* |
| **Widget Core** | `B1`: 403-block build & pump (`selectable: false`) | **9.22 ms** (p95 11.64 ms; **8.77 ms** / p95 13.47 ms `.document`) | 20.98 ms (p95 24.44 ms; 19.64 ms pre-parsed) | N/A | 27.12 ms (p95 31.69 ms) |
| **Widget Core** | `B2`: Light <-> Dark toggle (`selectable: false`) | **1.65 ms/toggle** (p95 2.68 ms, 0 re-parses) | 16.11 ms/toggle (p95 16.86 ms, 0 re-parses) | N/A | 16.99 ms/toggle (p95 19.00 ms, 42 re-parses) |
| **Widget Core** | `B3`: 30-chunk prose stream (`selectable: false`, 31 pumps) | **9.07 ms** (p95 10.40 ms, 0.30 ms/chunk; + `finish()` 0.23 ms) | 9.12 ms (p95 11.08 ms, 0.30 ms/chunk) | N/A | 56.31 ms (p95 64.00 ms, 1.88 ms/chunk) |
| **Widget Core** | `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off, `selectable: false`) | 6.95 ms (p95 7.09 ms, 0.23 ms/chunk; + `finish()` 0.16 ms) / `B4a-Hybrid` 11.29 ms (p95 13.88 ms, + `finish()` 0.47 ms) | **6.00 ms** (p95 6.47 ms, 0.20 ms/chunk; raw text/code only) | N/A | 32.71 ms (p95 35.39 ms, 1.09 ms/chunk; raw blocks + full rebuild) |

> [!NOTE]
> `B4a` disables `enableBuiltInMath` and `enableBuiltInMermaid` so it renders only core text and code blocks like `flutter_md` and `flutter_markdown_plus`. `B4a-Hybrid` turns on `MarkdownOptions.extended()` alert callouts alongside raw math fallbacks, while Tier 2 `B4b` tests native `TexMath`, `VectorGraphic` Mermaid, and GitHub alerts end to end.

### Tier 2 — Rich Out-of-the-Box Capabilities

| Category | Workload | `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.3.1` | `flutter_markdown_plus 1.0.12` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Widget Default** | `B1-Selectable`: 403-block build & pump (`selectable: true`) | **9.43 ms** (p95 11.95 ms; **8.49 ms** / p95 9.79 ms `.document`) | N/A *(see Tier 1 `B1` non-selectable)* | N/A | N/A *(see Tier 1 `B1` non-selectable)* |
| **Widget Default** | `B2-Selectable`: Light <-> Dark toggle (`selectable: true`) | **1.65 ms/toggle** (p95 2.66 ms, 0 re-parses) | N/A *(see Tier 1 `B2` non-selectable)* | N/A | N/A *(see Tier 1 `B2` non-selectable)* |
| **Widget Default** | `B3-Selectable`: 30-chunk prose stream (`selectable: true`, 31 pumps) | **9.96 ms** (p95 10.72 ms, 0.33 ms/chunk; + `finish()` 0.21 ms) | N/A *(see Tier 1 `B3` non-selectable)* | N/A | N/A *(see Tier 1 `B3` non-selectable)* |
| **Rich Mixed Stream** | `B4b-Cold`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (cold LRU) | **15.87 ms** (p95 22.77 ms, 0.53 ms/chunk; + `finish()` 0.51 ms; `mathLayouts=2`, `mermaidRenders=1`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **Rich Mixed Stream** | `B4b-Warm`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (warm LRU) | **15.11 ms** (p95 17.66 ms, 0.50 ms/chunk; + `finish()` 0.53 ms; `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **macOS Profile** | 500-section scroll (154 frames, Impeller MetalSDF) | **2.80 ms** build p50 (p95 3.41 ms) / **1.24 ms** raster p50 (p95 1.97 ms, 0 jank) | N/A | N/A | N/A |
| **macOS Profile** | 60Hz live streaming (48 chunks, 49 frames, Impeller MetalSDF) | **0.99 ms** build p50 (p95 2.14 ms) / **0.98 ms** raster p50 (p95 1.97 ms, 0 jank) | N/A | N/A | N/A |
| **Mermaid Isolate** | 10 distinct cold diagrams (`defaultMaxMermaidConcurrentWorkers=4`, `debugForceAsyncMermaidInTests=true`) | **14.29 ms** unwarmed seq / **9.72 ms** warmed seq (persistent) · 4.36 ms lazy burst / **3.64 ms** warm burst / 9.30 ms `cap=1` concurrent vs 4.12 ms one-shot `compute()` | N/A | N/A | N/A |

Key Tier 2 takeaways:

* **Full-Document Selection (`B3-Selectable`)**: With `selectable: true` enabled, `B3-Selectable` (9.96 ms p50, 10.72 ms p95) stays within 0.84 ms (1.09x) of non-selectable `flutter_md` at p50 (9.12 ms p50) while posting a 0.36 ms lower p95 (10.72 ms vs 11.08 ms).
* **Rich Native Rendering Speed (`B4b-Warm`)**: `B4b-Warm` (15.11 ms) renders OpenType math, vector Mermaid diagrams, GitHub alerts, and text selection in under half the time `flutter_markdown_plus` takes for raw blocks (32.71 ms in Tier 1 `B4a`).

## Canonical Native AOT Benchmarks (`tool/compare/bin/compare_parsers_aot.dart`)

All Native AOT figures below come from the interleaved `compare_parsers_aot.dart --json` run comparing `markdown_engine` (`MarkdownOptions.gfm()`) against `package:markdown` 7.3.1 (`ExtensionSet.gitHubFlavored`, `enableTagfilter: true`).

| Workload | Payload | Samples x Batch | `markdown_engine` Mean | `markdown_engine` p50 | `markdown_engine` p95 | `markdown_engine` Throughput (p50) | `package:markdown 7.3.1` p50 (p95) | Speedup (p50) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small doc parse + HTML | 937 B (18 lines) | 25 x 400 | 8.43 us | **8.42 us** | 8.67 us | 106.13 MiB/s | 199.12 us (199.77 us, 4.49 MiB/s) | **23.65x** |
| Medium README parse + HTML | 24.7 KB (479 lines) | 25 x 25 | 269.95 us | **270.28 us** | 273.18 us | 89.07 MiB/s | 5.304 ms (5.324 ms, 4.54 MiB/s) | **19.62x** |
| Large 5,000-line AST parse | 168.9 KB (4,996 lines, 1,458 blocks) | 21 x 4 | 1.378 ms | **1.398 ms** | 1.422 ms | 118.02 MiB/s | 37.938 ms (38.039 ms, 4.35 MiB/s) | **27.14x** |
| Large 5,000-line parse + HTML | 168.9 KB (4,996 lines) | 21 x 4 | 2.340 ms | **2.312 ms** | 2.547 ms | 71.37 MiB/s | 46.182 ms (46.451 ms, 3.57 MiB/s) | **19.98x** |
| Incremental 1-paragraph edit | 168.9 KB (1,457/1,458 reused) | 25 x 25 | 14.09 us | **13.96 us** | 15.30 us | 11817.02 MiB/s | 37.938 ms *(full re-parse)* | **2,717.64x** (100.13x vs own full) |
| 50-chunk LLM stream (per chunk) | 2.1 KB / 50 chunks (45.00 us total) | 25 x 15 (5 for pkg) | 0.91 us/chunk | **0.90 us/chunk** | 0.96 us/chunk | 45.58 MiB/s | 225.99 us/chunk (226.52 us, 11.300 ms total) | **251.10x** |

```mermaid
xychart-beta horizontal
    title "Canonical Native AOT Median Latency (Sub-Millisecond & Interactive Workloads)"
    x-axis ["Small doc (~1 KB) parse + HTML", "Medium README (~25 KB) parse + HTML", "Incremental 1-paragraph edit", "Streaming LLM (avg / 50 chunks)"]
    y-axis "Median Microseconds (p50)" 0 --> 350
    bar [8.42, 270.28, 13.96, 0.90]
```

```mermaid
xychart-beta horizontal
    title "5,000-Line Document: Full AST Parse vs Incremental Single-Paragraph Edit"
    x-axis ["Large doc (5k lines) full AST parse", "Incremental 1-paragraph edit"]
    y-axis "Median Microseconds (p50)" 0 --> 1600
    bar [1397.75, 13.96]
```

### Adversarial Resilience (`compare_parsers_aot.dart`)

| Adversarial Input | Payload | `markdown_engine` | `package:markdown 7.3.1` | Speedup & Defense Mechanism |
| :--- | ---: | ---: | ---: | :--- |
| 5,000 unmatched `<` (`<a ` * 5000) | 15,000 B (14.6 KB) | **574.00 us** (ok, 30,007 chars) | 8.244 ms (ok, 30,007 chars) | **14.36x** faster; bounded linear raw-HTML / angle scan |
| 5,000 unmatched `*` (`*a ` * 5000) | 15,000 B (14.6 KB) | **468.00 us** (ok, 15,007 chars) | 6.657 ms (ok, 15,007 chars) | **14.22x** faster; linear `_coalesceTextNodes` and bounded delimiter stack |
| 5,000 unmatched `$` (`$a ` * 5000, `math: true`) | 15,000 B (14.6 KB) | **426.00 us** (ok, 15,007 chars) | 5.879 ms (ok, 15,007 chars) | **13.80x** faster; early unmatched-`$` fast-path bailout |
| 10 KB nested emphasis (`*a ` * 1706 + core + ` a*` * 1706) | 10,240 B (10.0 KB) | **334.00 us** (ok, 10,696 chars) | 25.256 ms (ok, 22,190 chars) | **75.62x** faster; bounded depth (`maxNestingDepth`) |

### Specification Parity (CommonMark 0.31.2 & GFM 0.29.0)

| Suite | Active Cases | `markdown_engine` | `package:markdown 7.3.1` | `flutter_md 0.3.1` |
| :--- | ---: | ---: | ---: | :--- |
| CommonMark 0.31.2 | 652 | **652 / 652 (100.0%)** | 641 / 652 (98.3%, 0 errors) | N/A *(no HTML serializer; diverges on `__bold__` -> underline, Setext headings, reference links, `<url>` autolinks, HTML entities, 4-space indented code, raw HTML)* |
| GFM 0.29.0 Spec | 670 (2 disabled) | **670 / 670 (100.0%)** | 644 / 670 (96.1%, 0 errors) | N/A *(no HTML serializer)* |
| GFM 0.29.0 Extensions | 30 (1 ignored) | **30 / 30 (100.0%)** | 22 / 30 (73.3%, 0 errors) | N/A *(no HTML serializer)* |

## Flutter Test JIT Parser Throughput & Spec Trade-Offs (`compare_flutter_bench_test.dart`)

Because `flutter_md` 0.3.1 depends on Flutter widgets and cannot run in a pure-Dart AOT CLI binary, parser benchmarks across `markdown_engine`, `flutter_md`, and `package:markdown` execute interleaved inside the `flutter test` JIT VM.

The suite prints every parser and widget row in two regimes: a cold figure after a short warm-up, which shows JIT warm-up, and a warmed (steady state) figure after a warm-up long enough for every package to reach its optimized JIT code, which stands in for a release AOT build and is the comparison bar. The tables in this section and the next hold the cold figures. [`tool/compare/README.md`](https://github.com/tkinnis/markdown_engine/blob/main/tool/compare/README.md) describes both regimes and how the warm-up lengths are chosen.

| Workload | Payload | `markdown_engine` p50 (p95) | `flutter_md 0.3.1` p50 (p95) | `package:markdown 7.3.1` p50 (p95) |
| :--- | ---: | ---: | ---: | ---: |
| Small doc AST | 937 B | 9.65 us (p95 11.58 us, 92.63 MiB/s; AST+HTML 13.22 us, p95 14.10 us) | **8.02 us** (p95 9.21 us, 111.42 MiB/s) | 217.89 us (p95 224.64 us, 4.10 MiB/s) |
| Medium README AST | 24.7 KB | **170.30 us** (p95 189.08 us, 141.37 MiB/s; AST+HTML 279.50 us, p95 303.69 us) | 232.20 us (p95 252.51 us, 103.68 MiB/s) | 5.321 ms (p95 5.364 ms, 4.52 MiB/s) |
| Large 5,000-line AST | 168.9 KB (4,996 lines) | **1.502 ms** (p95 2.171 ms, 109.79 MiB/s; AST+HTML 2.563 ms, p95 2.955 ms) | 1.826 ms (p95 2.392 ms, 90.34 MiB/s) | 46.302 ms (p95 47.478 ms, 3.56 MiB/s) |
| 50-chunk LLM stream | 2.1 KB / 50 chunks | 3.98 us/chunk (p95 5.91 us, 199.00 us total; **0.90 us/chunk AOT**) | **2.01 us/chunk** (**p95 2.46 us**, 100.50 us total; AOT N/A) | 270.27 us/chunk (p95 274.52 us, 13.514 ms total) |

Key JIT trade-offs observed in this suite:

* **Specification & Security Scope**: `flutter_md` 0.3.1 omits CommonMark/GFM compliance (for example Setext headings, reference links, `<url>` autolinks, HTML entities, indented code, and raw HTML), HTML serialization, `MarkdownUrlPolicy`, and `MarkdownBudgets`.
* **Micro-Benchmark JIT Trade-Off**: Skipping those parser and security stages yields a tighter JIT loop on the 937 B AST parse (8.02 us vs 9.65 us) and the 50-chunk JIT stream (2.01 us/chunk vs 3.98 us/chunk, with p95 2.46 us vs 5.91 us).
* **Scaling & AOT**: Even under JIT, `markdown_engine` leads `flutter_md` on Medium AST (1.36x) and Large AST (1.22x median, 1.10x p95), and compiles to 0.90 us/chunk (45.00 us total) on the 50-chunk stream in Native AOT (`flutter_md` AOT = N/A).

## Headless Flutter Widget Benchmarks (`800x600` Viewport)

Each widget benchmark runs 2 warmup rounds followed by 7 timed interleaved round-robin rounds (ABC/BCA/CAB) in an `800x600` `MaterialApp` viewport. Tier 1 matches `selectable: false` and 31 streaming pumps across all packages, while Tier 2 measures `markdown_engine_flutter`'s production-default `selectable: true` and built-in math, Mermaid, and alert rendering (`B4b`).

### Tier 1 Core Widget Benchmarks (`selectable: false`, Matched 31 Pumps)

| Benchmark | `markdown_engine_flutter` (`selectable: false`) | `flutter_md 0.3.1` (`selectable: false`) | `flutter_markdown_plus 1.0.12` (`selectable: false`) | Observations |
| :--- | ---: | ---: | ---: | :--- |
| `B1`: 403-block build & pump (`data`) | **9.22 ms** (p95 11.64 ms, iqr 2.33 ms) | 20.98 ms (p95 24.44 ms) | 27.12 ms (p95 31.69 ms, iqr 3.10 ms) | Lazy `SliverMarkdownDocument` + fast leaf render boxes (2.28x faster than `flutter_md`, 2.94x faster than `flutter_markdown_plus`) |
| `B1`: 403-block pre-parsed (`.document`) | **8.77 ms** (p95 13.47 ms, iqr 1.18 ms) | 19.64 ms (p95 21.81 ms) | N/A *(parses inside widget)* | 2.24x faster than pre-parsed `flutter_md` |
| `B2`: Light <-> Dark toggle (4 timed toggles/round) | **1.65 ms/toggle** (p95 2.68 ms, iqr 0.33 ms, 0 re-parses) | 16.11 ms/toggle (p95 16.86 ms, iqr 0.71 ms, 0 re-parses) | 16.99 ms/toggle (p95 19.00 ms, iqr 1.12 ms, 42 re-parses) | 9.76x faster than `flutter_md`, 10.30x faster than `flutter_markdown_plus` (zero AST re-parses) |
| `B3`: 30-chunk prose LLM stream (31 pumps) | **9.07 ms** (p95 10.40 ms, 0.30 ms/chunk) \| + `finish()` 0.23 ms (p95 0.25 ms) | 9.12 ms (p95 11.08 ms, 0.30 ms/chunk) | 56.31 ms (p95 64.00 ms, 1.88 ms/chunk) | Push listeners (0 polling timers), streaming fast paths, and tail canvas edge out `flutter_md` by 0.05 ms at p50 (0.68 ms lower at p95) and run 6.21x faster than `flutter_markdown_plus` |
| `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off) | 6.95 ms (p95 7.09 ms, 0.23 ms/chunk) \| + `finish()` 0.16 ms (p95 0.18 ms) | **6.00 ms** (p95 6.47 ms, 0.20 ms/chunk) | 32.71 ms (p95 35.39 ms, 1.09 ms/chunk) | 4.71x faster than `flutter_markdown_plus` on matched raw-block streaming while enforcing GFM parity and security guards |
| `B4a-Hybrid`: 30-chunk mixed stream (alerts + raw math fallback, math/Mermaid off) | 11.29 ms (p95 13.88 ms, 0.38 ms/chunk) \| + `finish()` 0.47 ms (p95 0.99 ms) | N/A *(no alert blocks)* | N/A *(no alert blocks)* | 2.90x faster than `flutter_markdown_plus`'s raw-block 32.71 ms while rendering GitHub alerts in the settled prefix sliver |

### Tier 2 Rich Out-of-the-Box Widget Benchmarks (`selectable: true` Default & Native Math/Mermaid)

| Benchmark | `markdown_engine_flutter` (`selectable: true`) | `+ finish()` Delta | Cache / Structural Telemetry & Comparison |
| :--- | ---: | ---: | :--- |
| `B1-Selectable`: 403-block build & pump (`data`) | **9.43 ms** (p95 11.95 ms, iqr 1.10 ms) | N/A | Still 2.22x faster than non-selectable `flutter_md` (20.98 ms) and 2.88x faster than non-selectable `flutter_markdown_plus` (27.12 ms) |
| `B1-Selectable`: 403-block pre-parsed (`.document`) | **8.49 ms** (p95 9.79 ms, iqr 1.56 ms) | N/A | Full `SelectionArea` + `MarkdownRichText` safety active across virtualized slivers |
| `B2-Selectable`: Light <-> Dark toggle (4 timed toggles/round) | **1.65 ms/toggle** (p95 2.66 ms, iqr 0.21 ms) | N/A | 0 re-parses; 9.76x faster than non-selectable `flutter_md` (16.11 ms) and 10.30x faster than non-selectable `flutter_markdown_plus` (16.99 ms) |
| `B3-Selectable`: 30-chunk prose LLM stream (31 pumps) | **9.96 ms** (p95 10.72 ms, 0.33 ms/chunk) | 0.21 ms (p95 0.23 ms) | Within 0.84 ms (1.09x) of non-selectable `flutter_md` at p50 (9.12 ms p50) and 0.36 ms lower at p95 (10.72 ms vs 11.08 ms) with full selection enabled |
| `B4b-Cold`: 30-chunk mixed stream (cold LRU cache) | **15.87 ms** (p95 22.77 ms, 0.53 ms/chunk) | 0.51 ms (p95 0.74 ms) | `mathLayouts=2`, `mermaidRenders=1`; renders native `TexMath`, `VectorGraphic` Mermaid, and alerts 2.06x faster than `flutter_markdown_plus` (32.71 ms raw blocks) |
| `B4b-Warm`: 30-chunk mixed stream (warm LRU cache) | **15.11 ms** (p95 17.66 ms, 0.50 ms/chunk) | 0.53 ms (p95 0.98 ms) | `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`; 2.16x faster than `flutter_markdown_plus` (32.71 ms raw blocks) |

## Real macOS `--profile` Impeller Frame Timings (`studio/lib/profile_benchmark_main.dart`)

Measured on 2026-12-11 via `dart run tool/run_macos_profile_benchmark.dart --no-pub --timeout=300` under Impeller MetalSDF after `MarkdownBuiltInRenderers.warmUp()`. Frame timings come from live `SchedulerBinding.instance.addTimingsCallback` across 500-section scrolling, 60Hz streaming and top-of-document keystroke edits with native math, Mermaid, and hybrid canvas rendering.

| Workload | Frames | Build (p50 / p95 / p99 / max) | Raster (p50 / p95 / p99 / max) | Jank (> 16.67 ms) |
| :--- | ---: | ---: | ---: | ---: |
| 500-section scroll (`TexMath` + Mermaid + tables + alerts) | 154 | **2.80 ms** / 3.41 ms / 3.68 ms / 5.30 ms | **1.24 ms** / 1.97 ms / 2.06 ms / 2.15 ms | **0** build, **0** raster, **0** total |
| 60Hz live streaming (48 chunks with math & Mermaid) | 49 | **0.99 ms** / 2.14 ms / 6.57 ms / 10.56 ms | **0.98 ms** / 1.97 ms / 2.69 ms / 3.09 ms | **0** build, **0** raster, **0** total |
| Keystroke (30 top-of-document edits, 500 sections) | 34 | **2.37 ms** / 2.93 ms / 3.55 ms / 3.85 ms | **1.62 ms** / 2.16 ms / 2.73 ms / 2.92 ms | **0** build, **0** raster, **0** total |

Across the three `--profile` phases (154 scroll frames, 49 streaming frames and 34 keystroke frames), `MarkdownBuiltInRenderers` (with 1,024-entry / 8 MiB math and 128-entry / 16 MiB Mermaid LRU caches) recorded 312 math layouts (31 cache hits) and 12 Mermaid renders (1 cache hit) with zero jank frames against the 60 Hz (16.67 ms) budget. The keystroke phase tracks `codeBlockBuilder` and `imageBuilder` rebuild counts alongside `FrameTiming` percentiles and recorded 0 code-block and 0 image rebuilds.

## Mermaid Worker Isolate (`tool/compare/test/mermaid_worker_bench_test.dart`)

The measurements below were recorded on an idle host across 10 distinct cold Mermaid diagrams (2 warmup + 10 interleaved rounds under `debugForceAsyncMermaidInTests = true`, `defaultMaxMermaidConcurrentWorkers = 4`), comparing `usePersistentMermaidIsolate = true` (one pre-warmed primary isolate that scales lazily to the bounded burst pool under concurrency) against `usePersistentMermaidIsolate = false` (one-shot `compute()`).

| Dispatch Pattern (10 Distinct Cold Diagrams) | Persistent Isolate (`usePersistentMermaidIsolate = true`) | One-Shot `compute()` (`usePersistentMermaidIsolate = false`) | Notes |
| :--- | ---: | ---: | :--- |
| Unwarmed sequential | **14.29 ms** (p95 15.89 ms) | 18.25 ms (p95 31.76 ms) | Persistent primary worker avoids 9 extra isolate spawns and repeated `pele_dart` + compiler setup (**1.28x** faster persistent) |
| Post-`warmUp()` sequential | **9.72 ms** (p95 10.81 ms) | 13.32 ms (p95 23.89 ms) | Pre-warmed primary worker serves sequential diagrams with zero spawn or warm-up cost (**1.37x** faster persistent) |

Post-`warmUp()` concurrent dispatch (`Future.wait`) over the same 10 diagrams:

| Concurrent Mode | Total (p95) | Notes |
| :--- | ---: | :--- |
| Persistent + lazy burst | 4.36 ms (p95 12.59 ms) | 0.94x vs `compute()` (the burst workers spawn during the dispatch) |
| Persistent + warm burst | **3.64 ms** (p95 5.06 ms) | 1.13x vs `compute()` |
| Single persistent worker (`cap=1`) | 9.30 ms (p95 11.23 ms) | Serializes on 1 isolate; the lazy burst pool is 2.13x faster |
| One-shot `compute()` | 4.12 ms (p95 4.91 ms) | Fans across 10 isolates |

`usePersistentMermaidIsolate = true` keeps one pre-warmed primary isolate for sequential renders and scales lazily to `defaultMaxMermaidConcurrentWorkers` under concurrency. On the 10-core Apple M4, this defaults to 4 workers with 15s idle burst teardown.

* **Concurrent burst suite**: Re-run `mermaid_worker_bench_test.dart` on an idle host to compare lazy burst, warm burst, single-worker (`cap=1`), and one-shot `compute()` concurrency.

## CI Regression Ceilings, Relative Baseline Checks & Structural Telemetry (`tool/benchmark_suite.dart`)

`dart run tool/benchmark_suite.dart --check-regressions` runs a standalone Native AOT regression gate (updating [`tool/benchmark_baseline.json`](https://github.com/tkinnis/markdown_engine/blob/main/tool/benchmark_baseline.json) when `--update-baseline` is passed) to verify memory bounds, block reuse, suffix identity, prefix settling, generous `O(N^2)` sanity ceilings, and relative median bounds (`<= +15%` default via `--relative-tolerance`, configurable to `0.10`–`0.15`, enforced automatically on the matching idle reference host and report-only on shared CI runners). In addition to the five core GFM workloads (`small_doc_parse_and_html`, `medium_doc_parse_and_html`, `large_doc_5000_lines_parse`, `incremental_single_paragraph_edit`, `streaming_llm_50_chunks_per_chunk`), `tool/benchmark_suite.dart` runs eight additional workloads (`html_heavy_readme_parse_and_html`, `k56_5000_lines_parse`, `guide_550kb_parse`, `incremental_plan_routing`, `incremental_top_paragraph_edit`, `incremental_footnote_doc_edit`, `incremental_metadata_edit`, and `suffix_identity_after_edit`), building each workload's fixture immediately before warmup and timed sampling via `runBenchmarkWorkloads` and letting it go out of scope afterwards so earlier fixtures do not remain live on the heap during subsequent workloads. Canonical parser comparisons live in the interleaved `compare_parsers_aot.dart` section above.

| CI Check / Telemetry Metric | Measured Value | CI Gate / Threshold | Status / Notes |
| :--- | ---: | ---: | :--- |
| Peak Process RSS (`processMaxRssMb`) | **69.05 MiB** | Telemetry | Peak resident set across the full 13-benchmark AOT run |
| `small_doc_parse_and_html` (standalone CI p50) | 8.07 us (mean 8.38 us, p95 9.87 us, 110.70 MiB/s) | <= 2.000 ms (2,000 us) | **PASS** |
| `medium_doc_parse_and_html` (standalone CI p50) | 258.48 us (mean 258.93 us, p95 261.42 us, 93.14 MiB/s) | <= 30.000 ms (30,000 us) | **PASS** |
| `html_heavy_readme_parse_and_html` (standalone CI p50) | 382.25 us (mean 381.78 us, p95 384.14 us, 48.18 MiB/s) | <= 50.000 ms (50,000 us) | **PASS** |
| `large_doc_5000_lines_parse` (standalone CI p50) | 1.284 ms (mean 1.264 ms, p95 1.317 ms, 128.48 MiB/s) | <= 200.000 ms (200,000 us) | **PASS** |
| `k56_5000_lines_parse` (standalone CI p50) | 1.188 ms (mean 1.210 ms, p95 1.307 ms, 120.92 MiB/s) | <= 250.000 ms (250,000 us) | **PASS** |
| `guide_550kb_parse` (standalone CI p50) | 3.545 ms (mean 3.396 ms, p95 3.642 ms, 152.31 MiB/s) | <= 600.000 ms (600,000 us) | **PASS** |
| `incremental_plan_routing` (standalone CI p50) | 0.46 us (mean 0.45 us, p95 0.47 us) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_single_paragraph_edit` (standalone CI p50) | 14.36 us (mean 15.15 us, p95 15.64 us, 11487.86 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** (edited line 2480 of 4996) |
| `incremental_top_paragraph_edit` (standalone CI p50) | 20.76 us (mean 21.54 us, p95 23.43 us, 7946.32 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_footnote_doc_edit` (standalone CI p50) | 1.299 ms (mean 1.303 ms, p95 1.322 ms, 127.52 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_metadata_edit` (standalone CI p50) | 213.36 us (mean 212.98 us, p95 218.07 us, 773.33 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `suffix_identity_after_edit` (standalone CI p50) | 21.60 us (mean 22.55 us, p95 26.58 us, 6648.96 MiB/s) | <= 35.000 ms (35,000 us) | **PASS** |
| `streaming_llm_50_chunks_per_chunk` (standalone CI p50) | 0.89 us (mean 0.89 us, p95 0.90 us, 46.19 MiB/s, 44.47 us session) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_reused_block_ratio` | **1,457 / 1,458 (99.93%)** (`reusedRatio: 0.9993`) | >= 0.90 (90%) | **PASS** (`reparsedBlocks: 1`) |
| `incremental_vs_full_speedup` | **89.42x** standalone CI (100.13x canonical interleaved) | >= 2.00x | **PASS** |
| `streaming_settled_blocks` | **14 / 15** frozen before `finish()` | >= 1 block | **PASS** (`finalBlockCount: 15`) |
| `suffix_identity_preserved_ids` | **1,582 / 1,582 (100.0%)** (`preservedIdRatio: 1.0`) | >= 0.95 (95%) | **PASS** |

`tool/benchmark_suite.dart` also registers stable incremental regression IDs for `incremental_plan_routing` (`<= 5.000 ms`), `incremental_top_paragraph_edit` (`<= 25.000 ms`), `incremental_footnote_doc_edit` (`<= 25.000 ms`), and `incremental_metadata_edit` (`<= 25.000 ms`), refreshed on an idle reference host via `--update-baseline`.

## What the GitHub Presets Cost

`MarkdownOptions.github()` and `MarkdownOptions.githubComment()` turn on `resolveHtml`: the whole document goes through one HTML tree builder, so a tag opened in one block holds the blocks after it, as on GitHub. That work comes on top of the Markdown parse, and only documents that hold raw HTML pay it. Native AOT medians on an Apple M4, on the workloads `tool/release_compare.dart` counts:

| Workload | `MarkdownOptions.gfm()` | `MarkdownOptions.github()` | `MarkdownOptions.githubComment()` |
| :--- | ---: | ---: | ---: |
| HTML-heavy README (20 KB), parse + `toHtml()` | 0.19 ms | 1.10 ms (5.9x) | 1.07 ms (5.7x) |
| `doc/SHOWCASE.md`, parse + `toHtml()` | 0.37 ms | 0.83 ms (2.2x) | 0.77 ms (2.1x) |
| 5,000-line document, parse + `toHtml()` | 2.14 ms | 2.72 ms (1.3x) | 2.54 ms (1.2x) |
| One edit inside a `<div>` around 1,000 paragraphs | 10.0 us | 38.0 us (3.8x) | 37.9 us (3.8x) |
| README after a `<b>` that never closes, streamed in 200 chunks, per chunk | 6.3 us | 73.0 us (12x) | 71.2 us (11x) |

* **Streaming under an unclosed inline tag**: while a tag such as `<b>` stays open, everything after it belongs to one HTML tree, and each chunk turns that whole tree into document blocks again. A chunk therefore costs more as the stream grows: with chunks of the same size, 0.07 ms per chunk over 200 chunks, 0.12 ms over 400 and 0.19 ms over 800 under `MarkdownOptions.github()`, against 6 to 8 us at every length under `MarkdownOptions.gfm()`. Once the tree holds more than `MarkdownBudgets.maxHtmlInlines` inlines (4,000 by default, reached after about 220 KB of this text), each chunk also reads the tree again from the tag that opened it: over 1,600 chunks (250 KB) the average is 1.2 ms per chunk. An unclosed `<code>` or `<tt>` costs more, since the white space between blocks is text under it and takes inlines of its own: 0.28 ms per chunk over 200 chunks, 0.50 ms over 400, 2.7 ms over 800 and 8.7 ms over 1,600. Closing the tag takes the blocks after it out of the tree: with the tag closed after one paragraph, the same streams cost 0.02 to 0.04 ms per chunk.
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

### Release Run Against 0.2.1 (2026-12-11)

The release run of 2026-12-11 at head `61925cc` is a **DIAGNOSTIC** run, not a gating attempt, because it has no identity guard for R, so R's timed builds are checked only by the layout invariant (pre-flight foreign CPU 0.63 cores; 972 core CPU units, 0 repeated and 0 marked; 256 Flutter CPU units, 1 repeated and 0 marked). Both suites report **BLOCK**: 19 of the 28 core rows pass, 8 block, and 1 needs review; 7 of the 17 Flutter rows pass, 1 is listed, and 9 block, and no Flutter row's peak RSS exceeds `1.10`. The rows over the line are accepted for 0.3.0 and listed here.

| Core row | Verdict | Work H/R | Time H/R [upper bound] | Peak RSS H/R |
| :--- | :--- | ---: | ---: | ---: |
| `core_small_parse_html_gfm` | BLOCK: work | +1.366% | 1.0044x [1.0088x] | 1.009x |
| `core_medium_parse_html_commonmark` | BLOCK: work | +1.100% | 1.0046x [1.0089x] | 0.998x |
| `core_medium_parse_html_gfm` | BLOCK: work; listed: time | +1.412% | 1.0149x [1.0199x] | 1.008x |
| `core_5000_lines_parse_html_default` | BLOCK: work; listed: time | +2.080% | 1.0228x [1.0261x] | 1.024x |
| `core_5000_lines_parse_html_gfm` | BLOCK: work; listed: time | +1.942% | 1.0127x [1.0168x] | 1.008x |
| `core_5000_lines_parse_html_extended` | BLOCK: work; listed: time | +2.079% | 1.0236x [1.0265x] | 1.031x |
| `core_guide_550kb_parse_html_gfm` | BLOCK: work; listed: time | +1.902% | 1.0192x [1.0234x] | 0.972x |
| `core_streaming_50_chunks` | BLOCK: work; time | +2.136% | 1.0376x [1.0398x] | 1.010x |
| `core_incremental_first_edit_only` | REVIEW: work void: no step before the steady samples | -5.089% | 0.9705x [0.9793x] | 0.997x |

| Flutter row | Verdict | Estimate [95% Wilcoxon CI] | Rounds |
| :--- | :--- | ---: | ---: |
| `flutter_html_heavy_view_first_build` | BLOCK | 1.065x [1.059x, 1.070x] | 10 |
| `flutter_streaming_mixed_30_chunks` | BLOCK | 1.059x [1.055x, 1.061x] | 10 |
| `flutter_theme_toggle_light_dark` | BLOCK | 1.054x [1.049x, 1.061x] | 10 |
| `flutter_small_non_scrollable_first_build` | BLOCK | 1.043x [1.036x, 1.049x] | 26 |
| `flutter_5000_lines_view_first_build` | BLOCK | 1.043x [1.036x, 1.050x] | 10 |
| `flutter_5000_lines_sliver_first_build` | BLOCK | 1.043x [1.039x, 1.047x] | 30 |
| `flutter_5000_lines_scroll` | BLOCK | 1.042x [1.035x, 1.049x] | 10 |
| `flutter_math_mermaid_warm_first_build` | BLOCK | 1.036x [1.028x, 1.041x] | 20 |
| `flutter_math_mermaid_cold_first_build` | BLOCK | 1.032x [1.024x, 1.037x] | 18 |
| `flutter_guide_550kb_sliver_first_build` | LISTED | 1.022x [1.018x, 1.026x] | 10 |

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
