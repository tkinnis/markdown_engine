# Benchmarks (Native AOT, Head-to-Head & macOS Profile)

This report presents the performance profile for `markdown_engine` (0.3.0) and `markdown_engine_flutter` (0.3.0) on Apple Silicon (Apple M4, macOS 15.6), measured on 2026-12-08.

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
| Peak Process RSS (`benchmark_baseline.json`) | 68.83 MiB (`processMaxRssMb`) |

## Executive Scoreboard

The scoreboard separates matched baseline benchmarks from rich production capabilities so comparisons remain transparent:

* **Tier 1 (Apples-to-Apples Core Benchmarks)**: Aligns parser options, `selectable: false` widget settings, matched 31-pump streaming pacing, and disabled built-in math/Mermaid widgets (`B4a`) against raw-text packages.
* **Tier 2 (Rich Out-of-the-Box Capabilities)**: Measures production-default `SelectionArea` selection (`-Selectable`), native OpenType `TexMath`, `VectorGraphic` Mermaid diagrams, GitHub alerts, hybrid two-sliver streaming (`B4b`), live macOS `--profile` frames, and the Mermaid worker isolate.

### Tier 1 — Apples-to-Apples Core Benchmarks

| Category | Workload | `markdown_engine` / `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.3.1` | `flutter_markdown_plus 1.0.12` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Native AOT** | Small (937 B) parse + HTML | **8.35 us** (106.99 MiB/s) | N/A | 199.00 us (4.49 MiB/s, 23.83x slower) | N/A |
| **Native AOT** | Medium (24.7 KB) parse + HTML | **264.56 us** (91.00 MiB/s) | N/A | 5.338 ms (4.51 MiB/s, 20.18x slower) | N/A |
| **Native AOT** | Large (4,996 lines) AST parse | **1.355 ms** (121.77 MiB/s) | N/A | 38.060 ms (4.33 MiB/s, 28.09x slower) | N/A |
| **Native AOT** | Large (4,996 lines) parse + HTML | **2.352 ms** (70.13 MiB/s) | N/A | 46.332 ms (3.56 MiB/s, 19.70x slower) | N/A |
| **Native AOT** | Incremental 1-para edit (4,996 lines) | **14.12 us** (1,457/1,458 reused, 95.95x vs own full) | N/A | 38.060 ms *(full re-parse, 2,695.45x slower)* | N/A |
| **Native AOT** | 50-chunk LLM stream (2.1 KB) | **0.91 us/chunk** (45.50 us total) | N/A | 225.57 us/chunk (11.278 ms total, 247.88x slower) | N/A |
| **Native AOT** | Adversarial (`<a ` * 5000 / `*a ` * 5000 / `$a ` * 5000 / 10 KB nested) | **570 / 471 / 427 / 340 us** (ok) | N/A | 8.251 / 6.656 / 5.938 / 25.954 ms (ok) | N/A |
| **Spec Parity** | CommonMark 0.31.2 / GFM 0.29.0 Spec / Ext | **652/652 · 670/670 · 30/30 (100.0%)** | N/A *(no HTML serializer)* | 641/652 · 644/670 · 22/30 | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Small (937 B) AST parse | 9.78 us (p95 11.86 us; AST+HTML 13.53 us) | **8.05 us** (p95 9.00 us) | 217.29 us (p95 227.75 us) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Medium (24.7 KB) AST parse | **171.90 us** (p95 192.31 us; AST+HTML 275.60 us) | 227.50 us (p95 247.71 us) | 5.261 ms (p95 5.317 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Large (4,996 lines) AST parse | **1.421 ms** (p95 1.545 ms; AST+HTML 2.345 ms) | 1.690 ms (p95 2.438 ms) | 45.906 ms (p95 46.900 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | 50-chunk LLM stream (2.1 KB) | 4.51 us/chunk (p95 6.42 us, 225.50 us total; **0.91 us/chunk AOT**) | **1.97 us/chunk** (**p95 2.59 us**, 98.50 us total; AOT N/A) | 269.07 us/chunk (p95 272.99 us, 13.454 ms total) | N/A *(wraps `package:markdown`)* |
| **Widget Core** | `B1`: 403-block build & pump (`selectable: false`) | **9.20 ms** (p95 15.00 ms; **7.31 ms** / p95 7.95 ms `.document`) | 21.01 ms (p95 29.60 ms; 21.24 ms pre-parsed) | N/A | 25.49 ms (p95 32.95 ms) |
| **Widget Core** | `B2`: Light <-> Dark toggle (`selectable: false`) | **1.66 ms/toggle** (p95 2.62 ms, 0 re-parses) | 15.90 ms/toggle (p95 17.69 ms, 0 re-parses) | N/A | 16.88 ms/toggle (p95 19.13 ms, 42 re-parses) |
| **Widget Core** | `B3`: 30-chunk prose stream (`selectable: false`, 31 pumps) | 8.75 ms (p95 9.93 ms, 0.29 ms/chunk; + `finish()` 0.21 ms) | **8.74 ms** (p95 10.15 ms, 0.29 ms/chunk) | N/A | 55.65 ms (p95 63.50 ms, 1.85 ms/chunk) |
| **Widget Core** | `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off, `selectable: false`) | 6.67 ms (p95 6.88 ms, 0.22 ms/chunk; + `finish()` 0.17 ms) / `B4a-Hybrid` 11.20 ms (p95 12.57 ms, + `finish()` 0.39 ms) | **5.62 ms** (p95 6.84 ms, 0.19 ms/chunk; raw text/code only) | N/A | 30.09 ms (p95 31.73 ms, 1.00 ms/chunk; raw blocks + full rebuild) |

> [!NOTE]
> `B4a` disables `enableBuiltInMath` and `enableBuiltInMermaid` so it renders only core text and code blocks like `flutter_md` and `flutter_markdown_plus`. `B4a-Hybrid` turns on `MarkdownOptions.extended()` alert callouts alongside raw math fallbacks, while Tier 2 `B4b` tests native `TexMath`, `VectorGraphic` Mermaid, and GitHub alerts end to end.

### Tier 2 — Rich Out-of-the-Box Capabilities

| Category | Workload | `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.3.1` | `flutter_markdown_plus 1.0.12` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Widget Default** | `B1-Selectable`: 403-block build & pump (`selectable: true`) | **9.79 ms** (p95 11.10 ms; **7.89 ms** / p95 10.87 ms `.document`) | N/A *(see Tier 1 `B1` non-selectable)* | N/A | N/A *(see Tier 1 `B1` non-selectable)* |
| **Widget Default** | `B2-Selectable`: Light <-> Dark toggle (`selectable: true`) | **1.62 ms/toggle** (p95 2.60 ms, 0 re-parses) | N/A *(see Tier 1 `B2` non-selectable)* | N/A | N/A *(see Tier 1 `B2` non-selectable)* |
| **Widget Default** | `B3-Selectable`: 30-chunk prose stream (`selectable: true`, 31 pumps) | **8.75 ms** (p95 10.31 ms, 0.29 ms/chunk; + `finish()` 0.20 ms) | N/A *(see Tier 1 `B3` non-selectable)* | N/A | N/A *(see Tier 1 `B3` non-selectable)* |
| **Rich Mixed Stream** | `B4b-Cold`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (cold LRU) | **16.38 ms** (p95 21.54 ms, 0.55 ms/chunk; + `finish()` 0.56 ms; `mathLayouts=2`, `mermaidRenders=1`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **Rich Mixed Stream** | `B4b-Warm`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (warm LRU) | **14.37 ms** (p95 17.42 ms, 0.48 ms/chunk; + `finish()` 0.55 ms; `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **macOS Profile** | 500-section scroll (154 frames, Impeller MetalSDF) | **0.70 ms** build p50 (p95 1.08 ms) / **0.63 ms** raster p50 (p95 0.90 ms, 0 jank) | N/A | N/A | N/A |
| **macOS Profile** | 60Hz live streaming (48 chunks, 55 frames, Impeller MetalSDF) | **1.13 ms** build p50 (p95 2.04 ms) / **1.16 ms** raster p50 (p95 2.04 ms, 0 jank) | N/A | N/A | N/A |
| **Mermaid Isolate** | 10 distinct cold diagrams (`defaultMaxMermaidConcurrentWorkers=4`, `debugForceAsyncMermaidInTests=true`) | **14.00 ms** unwarmed seq / **8.63 ms** warmed seq (persistent) · 4.40 ms lazy burst / **2.86 ms** warm burst / 8.99 ms `cap=1` concurrent vs 4.08 ms one-shot `compute()` | N/A | N/A | N/A |

Key Tier 2 takeaways:

* **Full-Document Selection (`B3-Selectable`)**: With `selectable: true` enabled, `B3-Selectable` (8.75 ms p50, 10.31 ms p95) stays within 0.01 ms (1.00x) of non-selectable `flutter_md` at p50 (8.74 ms p50, 10.15 ms p95).
* **Rich Native Rendering Speed (`B4b-Warm`)**: `B4b-Warm` (14.37 ms) renders OpenType math, vector Mermaid diagrams, GitHub alerts, and text selection in under half the time `flutter_markdown_plus` takes for raw blocks (30.09 ms in Tier 1 `B4a`).

## Canonical Native AOT Benchmarks (`tool/compare/bin/compare_parsers_aot.dart`)

All Native AOT figures below come from the interleaved `compare_parsers_aot.dart --json` run comparing `markdown_engine` (`MarkdownOptions.gfm()`) against `package:markdown` 7.3.1 (`ExtensionSet.gitHubFlavored`, `enableTagfilter: true`).

| Workload | Payload | Samples x Batch | `markdown_engine` Mean | `markdown_engine` p50 | `markdown_engine` p95 | `markdown_engine` Throughput (p50) | `package:markdown 7.3.1` p50 (p95) | Speedup (p50) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small doc parse + HTML | 937 B (18 lines) | 25 x 400 | 8.30 us | **8.35 us** | 8.45 us | 106.99 MiB/s | 199.00 us (200.55 us, 4.49 MiB/s) | **23.83x** |
| Medium README parse + HTML | 24.7 KB (479 lines) | 25 x 25 | 265.65 us | **264.56 us** | 270.91 us | 91.00 MiB/s | 5.338 ms (5.381 ms, 4.51 MiB/s) | **20.18x** |
| Large 5,000-line AST parse | 168.9 KB (4,996 lines, 1,458 blocks) | 21 x 4 | 1.288 ms | **1.355 ms** | 1.375 ms | 121.77 MiB/s | 38.060 ms (40.048 ms, 4.33 MiB/s) | **28.09x** |
| Large 5,000-line parse + HTML | 168.9 KB (4,996 lines) | 21 x 4 | 2.337 ms | **2.352 ms** | 2.561 ms | 70.13 MiB/s | 46.332 ms (46.702 ms, 3.56 MiB/s) | **19.70x** |
| Incremental 1-paragraph edit | 168.9 KB (1,457/1,458 reused) | 25 x 25 | 14.28 us | **14.12 us** | 15.75 us | 11683.12 MiB/s | 38.060 ms *(full re-parse)* | **2,695.45x** (95.95x vs own full) |
| 50-chunk LLM stream (per chunk) | 2.1 KB / 50 chunks (45.50 us total) | 25 x 15 (5 for pkg) | 0.91 us/chunk | **0.91 us/chunk** | 0.96 us/chunk | 45.25 MiB/s | 225.57 us/chunk (225.99 us, 11.278 ms total) | **247.88x** |

```mermaid
xychart-beta horizontal
    title "Canonical Native AOT Median Latency (Sub-Millisecond & Interactive Workloads)"
    x-axis ["Small doc (~1 KB) parse + HTML", "Medium README (~25 KB) parse + HTML", "Incremental 1-paragraph edit", "Streaming LLM (avg / 50 chunks)"]
    y-axis "Median Microseconds (p50)" 0 --> 350
    bar [8.35, 264.56, 14.12, 0.91]
```

```mermaid
xychart-beta horizontal
    title "5,000-Line Document: Full AST Parse vs Incremental Single-Paragraph Edit"
    x-axis ["Large doc (5k lines) full AST parse", "Incremental 1-paragraph edit"]
    y-axis "Median Microseconds (p50)" 0 --> 1600
    bar [1354.75, 14.12]
```

### Adversarial Resilience (`compare_parsers_aot.dart`)

| Adversarial Input | Payload | `markdown_engine` | `package:markdown 7.3.1` | Speedup & Defense Mechanism |
| :--- | ---: | ---: | ---: | :--- |
| 5,000 unmatched `<` (`<a ` * 5000) | 15,000 B (14.6 KB) | **570.00 us** (ok, 30,007 chars) | 8.251 ms (ok, 30,007 chars) | **14.48x** faster; bounded linear raw-HTML / angle scan |
| 5,000 unmatched `*` (`*a ` * 5000) | 15,000 B (14.6 KB) | **471.00 us** (ok, 15,007 chars) | 6.656 ms (ok, 15,007 chars) | **14.13x** faster; linear `_coalesceTextNodes` and bounded delimiter stack |
| 5,000 unmatched `$` (`$a ` * 5000, `math: true`) | 15,000 B (14.6 KB) | **427.00 us** (ok, 15,007 chars) | 5.938 ms (ok, 15,007 chars) | **13.91x** faster; early unmatched-`$` fast-path bailout |
| 10 KB nested emphasis (`*a ` * 1706 + core + ` a*` * 1706) | 10,240 B (10.0 KB) | **340.00 us** (ok, 10,696 chars) | 25.954 ms (ok, 22,190 chars) | **76.34x** faster; bounded depth (`maxNestingDepth`) |

### Specification Parity (CommonMark 0.31.2 & GFM 0.29.0)

| Suite | Active Cases | `markdown_engine` | `package:markdown 7.3.1` | `flutter_md 0.3.1` |
| :--- | ---: | ---: | ---: | :--- |
| CommonMark 0.31.2 | 652 | **652 / 652 (100.0%)** | 641 / 652 (98.3%, 0 errors) | N/A *(no HTML serializer; diverges on `__bold__` -> underline, Setext headings, reference links, `<url>` autolinks, HTML entities, 4-space indented code, raw HTML)* |
| GFM 0.29.0 Spec | 670 (2 disabled) | **670 / 670 (100.0%)** | 644 / 670 (96.1%, 0 errors) | N/A *(no HTML serializer)* |
| GFM 0.29.0 Extensions | 30 (1 ignored) | **30 / 30 (100.0%)** | 22 / 30 (73.3%, 0 errors) | N/A *(no HTML serializer)* |

## Flutter Test JIT Parser Throughput & Spec Trade-Offs (`compare_flutter_bench_test.dart`)

Because `flutter_md` 0.3.1 depends on Flutter widgets and cannot run in a pure-Dart AOT CLI binary, parser benchmarks across `markdown_engine`, `flutter_md`, and `package:markdown` execute interleaved inside the `flutter test` JIT VM.

| Workload | Payload | `markdown_engine` p50 (p95) | `flutter_md 0.3.1` p50 (p95) | `package:markdown 7.3.1` p50 (p95) |
| :--- | ---: | ---: | ---: | ---: |
| Small doc AST | 937 B | 9.78 us (p95 11.86 us, 91.37 MiB/s; AST+HTML 13.53 us, p95 14.43 us) | **8.05 us** (p95 9.00 us, 110.96 MiB/s) | 217.29 us (p95 227.75 us, 4.11 MiB/s) |
| Medium README AST | 24.7 KB | **171.90 us** (p95 192.31 us, 140.05 MiB/s; AST+HTML 275.60 us, p95 301.84 us) | 227.50 us (p95 247.71 us, 105.82 MiB/s) | 5.261 ms (p95 5.317 ms, 4.58 MiB/s) |
| Large 5,000-line AST | 168.9 KB (4,996 lines) | **1.421 ms** (p95 1.545 ms, 116.13 MiB/s; AST+HTML 2.345 ms, p95 2.525 ms) | 1.690 ms (p95 2.438 ms, 97.64 MiB/s) | 45.906 ms (p95 46.900 ms, 3.59 MiB/s) |
| 50-chunk LLM stream | 2.1 KB / 50 chunks | 4.51 us/chunk (p95 6.42 us, 225.50 us total; **0.91 us/chunk AOT**) | **1.97 us/chunk** (**p95 2.59 us**, 98.50 us total; AOT N/A) | 269.07 us/chunk (p95 272.99 us, 13.454 ms total) |

Key JIT trade-offs observed in this suite:

* **Specification & Security Scope**: `flutter_md` 0.3.1 omits CommonMark/GFM compliance (for example Setext headings, reference links, `<url>` autolinks, HTML entities, indented code, and raw HTML), HTML serialization, `MarkdownUrlPolicy`, and `MarkdownBudgets`.
* **Micro-Benchmark JIT Trade-Off**: Skipping those parser and security stages yields a tighter JIT loop on the 937 B AST parse (8.05 us vs 9.78 us) and the 50-chunk JIT stream (1.97 us/chunk vs 4.51 us/chunk, with p95 2.59 us vs 6.42 us).
* **Scaling & AOT**: Even under JIT, `markdown_engine` leads `flutter_md` on Medium AST (1.32x) and Large AST (1.19x median, 1.58x p95), and compiles to 0.91 us/chunk (45.50 us total) on the 50-chunk stream in Native AOT (`flutter_md` AOT = N/A).

## Headless Flutter Widget Benchmarks (`800x600` Viewport)

Each widget benchmark runs 2 warmup rounds followed by 7 timed interleaved round-robin rounds (ABC/BCA/CAB) in an `800x600` `MaterialApp` viewport. Tier 1 matches `selectable: false` and 31 streaming pumps across all packages, while Tier 2 measures `markdown_engine_flutter`'s production-default `selectable: true` and built-in math, Mermaid, and alert rendering (`B4b`).

### Tier 1 Core Widget Benchmarks (`selectable: false`, Matched 31 Pumps)

| Benchmark | `markdown_engine_flutter` (`selectable: false`) | `flutter_md 0.3.1` (`selectable: false`) | `flutter_markdown_plus 1.0.12` (`selectable: false`) | Observations |
| :--- | ---: | ---: | ---: | :--- |
| `B1`: 403-block build & pump (`data`) | **9.20 ms** (p95 15.00 ms, iqr 2.26 ms) | 21.01 ms (p95 29.60 ms) | 25.49 ms (p95 32.95 ms, iqr 4.68 ms) | Lazy `SliverMarkdownDocument` + fast leaf render boxes (2.28x faster than `flutter_md`, 2.77x faster than `flutter_markdown_plus`) |
| `B1`: 403-block pre-parsed (`.document`) | **7.31 ms** (p95 7.95 ms, iqr 1.20 ms) | 21.24 ms (p95 26.85 ms) | N/A *(parses inside widget)* | 2.91x faster than pre-parsed `flutter_md` |
| `B2`: Light <-> Dark toggle (4 timed toggles/round) | **1.66 ms/toggle** (p95 2.62 ms, iqr 0.29 ms, 0 re-parses) | 15.90 ms/toggle (p95 17.69 ms, iqr 0.65 ms, 0 re-parses) | 16.88 ms/toggle (p95 19.13 ms, iqr 1.23 ms, 42 re-parses) | 9.58x faster than `flutter_md`, 10.17x faster than `flutter_markdown_plus` (zero AST re-parses) |
| `B3`: 30-chunk prose LLM stream (31 pumps) | 8.75 ms (p95 9.93 ms, 0.29 ms/chunk) \| + `finish()` 0.21 ms (p95 0.24 ms) | **8.74 ms** (p95 10.15 ms, 0.29 ms/chunk) | 55.65 ms (p95 63.50 ms, 1.85 ms/chunk) | Push listeners (0 polling timers), streaming fast paths, and tail canvas land within 0.01 ms of `flutter_md` at p50 (0.22 ms lower at p95) and 6.36x faster than `flutter_markdown_plus` |
| `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off) | 6.67 ms (p95 6.88 ms, 0.22 ms/chunk) \| + `finish()` 0.17 ms (p95 0.23 ms) | **5.62 ms** (p95 6.84 ms, 0.19 ms/chunk) | 30.09 ms (p95 31.73 ms, 1.00 ms/chunk) | 4.51x faster than `flutter_markdown_plus` on matched raw-block streaming while enforcing GFM parity and security guards |
| `B4a-Hybrid`: 30-chunk mixed stream (alerts + raw math fallback, math/Mermaid off) | 11.20 ms (p95 12.57 ms, 0.37 ms/chunk) \| + `finish()` 0.39 ms (p95 0.52 ms) | N/A *(no alert blocks)* | N/A *(no alert blocks)* | 2.69x faster than `flutter_markdown_plus`'s raw-block 30.09 ms while rendering GitHub alerts in the settled prefix sliver |

### Tier 2 Rich Out-of-the-Box Widget Benchmarks (`selectable: true` Default & Native Math/Mermaid)

| Benchmark | `markdown_engine_flutter` (`selectable: true`) | `+ finish()` Delta | Cache / Structural Telemetry & Comparison |
| :--- | ---: | ---: | :--- |
| `B1-Selectable`: 403-block build & pump (`data`) | **9.79 ms** (p95 11.10 ms, iqr 1.02 ms) | N/A | Still 2.15x faster than non-selectable `flutter_md` (21.01 ms) and 2.60x faster than non-selectable `flutter_markdown_plus` (25.49 ms) |
| `B1-Selectable`: 403-block pre-parsed (`.document`) | **7.89 ms** (p95 10.87 ms, iqr 2.28 ms) | N/A | Full `SelectionArea` + `MarkdownRichText` safety active across virtualized slivers |
| `B2-Selectable`: Light <-> Dark toggle (4 timed toggles/round) | **1.62 ms/toggle** (p95 2.60 ms, iqr 0.23 ms) | N/A | 0 re-parses; 9.81x faster than non-selectable `flutter_md` (15.90 ms) and 10.42x faster than non-selectable `flutter_markdown_plus` (16.88 ms) |
| `B3-Selectable`: 30-chunk prose LLM stream (31 pumps) | **8.75 ms** (p95 10.31 ms, 0.29 ms/chunk) | 0.20 ms (p95 0.24 ms) | Within 0.01 ms of non-selectable `flutter_md` at p50 (8.74 ms p50, 10.15 ms p95) with full selection enabled |
| `B4b-Cold`: 30-chunk mixed stream (cold LRU cache) | **16.38 ms** (p95 21.54 ms, 0.55 ms/chunk) | 0.56 ms (p95 0.64 ms) | `mathLayouts=2`, `mermaidRenders=1`; renders native `TexMath`, `VectorGraphic` Mermaid, and alerts 1.84x faster than `flutter_markdown_plus` (30.09 ms raw blocks) |
| `B4b-Warm`: 30-chunk mixed stream (warm LRU cache) | **14.37 ms** (p95 17.42 ms, 0.48 ms/chunk) | 0.55 ms (p95 0.61 ms) | `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`; 2.09x faster than `flutter_markdown_plus` (30.09 ms raw blocks) |

## Real macOS `--profile` Impeller Frame Timings (`studio/lib/profile_benchmark_main.dart`)

Measured on 2026-12-08 via `dart run tool/run_macos_profile_benchmark.dart --no-pub --timeout=300` under Impeller MetalSDF after `MarkdownBuiltInRenderers.warmUp()`. Frame timings come from live `SchedulerBinding.instance.addTimingsCallback` across 500-section scrolling, 60Hz streaming and top-of-document keystroke edits with native math, Mermaid, and hybrid canvas rendering.

| Workload | Frames | Build (p50 / p95 / p99 / max) | Raster (p50 / p95 / p99 / max) | Jank (> 16.67 ms) |
| :--- | ---: | ---: | ---: | ---: |
| 500-section scroll (`TexMath` + Mermaid + tables + alerts) | 154 | **0.70 ms** / 1.08 ms / 1.77 ms / 2.57 ms | **0.63 ms** / 0.90 ms / 1.36 ms / 1.48 ms | **0** build, **0** raster, **0** total |
| 60Hz live streaming (48 chunks with math & Mermaid) | 55 | **1.13 ms** / 2.04 ms / 7.05 ms / 9.65 ms | **1.16 ms** / 2.04 ms / 2.82 ms / 2.94 ms | **0** build, **0** raster, **0** total |
| Keystroke (30 top-of-document edits, 500 sections) | 34 | **0.72 ms** / 2.34 ms / 3.67 ms / 4.07 ms | **0.62 ms** / 1.80 ms / 2.22 ms / 2.42 ms | **0** build, **0** raster, **0** total |

Across the three `--profile` phases (154 scroll frames, 55 streaming frames and 34 keystroke frames), `MarkdownBuiltInRenderers` (with 1,024-entry / 8 MiB math and 128-entry / 16 MiB Mermaid LRU caches) recorded 312 math layouts (32 cache hits) and 12 Mermaid renders (1 cache hit) with zero jank frames against the 60 Hz (16.67 ms) budget. The keystroke phase tracks `codeBlockBuilder` and `imageBuilder` rebuild counts alongside `FrameTiming` percentiles and recorded 0 code-block and 0 image rebuilds.

## Mermaid Worker Isolate (`tool/compare/test/mermaid_worker_bench_test.dart`)

The measurements below were recorded on an idle host across 10 distinct cold Mermaid diagrams (2 warmup + 10 interleaved rounds under `debugForceAsyncMermaidInTests = true`, `defaultMaxMermaidConcurrentWorkers = 4`), comparing `usePersistentMermaidIsolate = true` (one pre-warmed primary isolate that scales lazily to the bounded burst pool under concurrency) against `usePersistentMermaidIsolate = false` (one-shot `compute()`).

| Dispatch Pattern (10 Distinct Cold Diagrams) | Persistent Isolate (`usePersistentMermaidIsolate = true`) | One-Shot `compute()` (`usePersistentMermaidIsolate = false`) | Notes |
| :--- | ---: | ---: | :--- |
| Unwarmed sequential | **14.00 ms** (p95 16.91 ms) | 18.09 ms (p95 29.19 ms) | Persistent primary worker avoids 9 extra isolate spawns and repeated `pele_dart` + compiler setup (**1.29x** faster persistent) |
| Post-`warmUp()` sequential | **8.63 ms** (p95 12.87 ms) | 14.54 ms (p95 26.89 ms) | Pre-warmed primary worker serves sequential diagrams with zero spawn or warm-up cost (**1.69x** faster persistent) |

Post-`warmUp()` concurrent dispatch (`Future.wait`) over the same 10 diagrams:

| Concurrent Mode | Total (p95) | Notes |
| :--- | ---: | :--- |
| Persistent + lazy burst | 4.40 ms (p95 8.48 ms) | 0.93x vs `compute()` (the burst workers spawn during the dispatch) |
| Persistent + warm burst | **2.86 ms** (p95 5.41 ms) | 1.43x vs `compute()` |
| Single persistent worker (`cap=1`) | 8.99 ms (p95 11.08 ms) | Serializes on 1 isolate; the lazy burst pool is 2.04x faster |
| One-shot `compute()` | 4.08 ms (p95 5.12 ms) | Fans across 10 isolates |

`usePersistentMermaidIsolate = true` keeps one pre-warmed primary isolate for sequential renders and scales lazily to `defaultMaxMermaidConcurrentWorkers` under concurrency. On the 10-core Apple M4, this defaults to 4 workers with 15s idle burst teardown.

* **Concurrent burst suite**: Re-run `mermaid_worker_bench_test.dart` on an idle host to compare lazy burst, warm burst, single-worker (`cap=1`), and one-shot `compute()` concurrency.

## CI Regression Ceilings, Relative Baseline Checks & Structural Telemetry (`tool/benchmark_suite.dart`)

`dart run tool/benchmark_suite.dart --check-regressions` runs a standalone Native AOT regression gate (updating [`tool/benchmark_baseline.json`](https://github.com/tkinnis/markdown_engine/blob/main/tool/benchmark_baseline.json) when `--update-baseline` is passed) to verify memory bounds, block reuse, suffix identity, prefix settling, generous `O(N^2)` sanity ceilings, and relative median bounds (`<= +15%` default via `--relative-tolerance`, configurable to `0.10`–`0.15`, enforced automatically on the matching idle reference host and report-only on shared CI runners). In addition to the five core GFM workloads (`small_doc_parse_and_html`, `medium_doc_parse_and_html`, `large_doc_5000_lines_parse`, `incremental_single_paragraph_edit`, `streaming_llm_50_chunks_per_chunk`), `tool/benchmark_suite.dart` runs eight additional workloads (`html_heavy_readme_parse_and_html`, `k56_5000_lines_parse`, `guide_550kb_parse`, `incremental_plan_routing`, `incremental_top_paragraph_edit`, `incremental_footnote_doc_edit`, `incremental_metadata_edit`, and `suffix_identity_after_edit`), building each workload's fixture immediately before warmup and timed sampling via `runBenchmarkWorkloads` and letting it go out of scope afterwards so earlier fixtures do not remain live on the heap during subsequent workloads. Canonical parser comparisons live in the interleaved `compare_parsers_aot.dart` section above.

| CI Check / Telemetry Metric | Measured Value | CI Gate / Threshold | Status / Notes |
| :--- | ---: | ---: | :--- |
| Peak Process RSS (`processMaxRssMb`) | **68.83 MiB** | Telemetry | Peak resident set across the full 13-benchmark AOT run |
| `small_doc_parse_and_html` (standalone CI p50) | 7.96 us (mean 8.35 us, p95 10.31 us, 112.33 MiB/s) | <= 2.000 ms (2,000 us) | **PASS** |
| `medium_doc_parse_and_html` (standalone CI p50) | 255.80 us (mean 256.61 us, p95 263.34 us, 94.11 MiB/s) | <= 30.000 ms (30,000 us) | **PASS** |
| `html_heavy_readme_parse_and_html` (standalone CI p50) | 379.85 us (mean 380.13 us, p95 384.91 us, 48.49 MiB/s) | <= 50.000 ms (50,000 us) | **PASS** |
| `large_doc_5000_lines_parse` (standalone CI p50) | 1.308 ms (mean 1.277 ms, p95 1.332 ms, 126.14 MiB/s) | <= 200.000 ms (200,000 us) | **PASS** |
| `k56_5000_lines_parse` (standalone CI p50) | 1.208 ms (mean 1.215 ms, p95 1.311 ms, 118.91 MiB/s) | <= 250.000 ms (250,000 us) | **PASS** |
| `guide_550kb_parse` (standalone CI p50) | 3.579 ms (mean 3.434 ms, p95 3.745 ms, 150.88 MiB/s) | <= 600.000 ms (600,000 us) | **PASS** |
| `incremental_plan_routing` (standalone CI p50) | 0.46 us (mean 0.46 us, p95 0.47 us) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_single_paragraph_edit` (standalone CI p50) | 14.28 us (mean 15.00 us, p95 15.80 us, 11552.21 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** (edited line 2480 of 4996) |
| `incremental_top_paragraph_edit` (standalone CI p50) | 20.44 us (mean 21.39 us, p95 24.06 us, 8070.73 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_footnote_doc_edit` (standalone CI p50) | 1.304 ms (mean 1.308 ms, p95 1.321 ms, 126.96 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_metadata_edit` (standalone CI p50) | 219.88 us (mean 220.90 us, p95 223.82 us, 750.40 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `suffix_identity_after_edit` (standalone CI p50) | 21.52 us (mean 23.39 us, p95 32.66 us, 6673.68 MiB/s) | <= 35.000 ms (35,000 us) | **PASS** |
| `streaming_llm_50_chunks_per_chunk` (standalone CI p50) | 0.90 us (mean 0.90 us, p95 0.92 us, 45.60 MiB/s, 45.05 us session) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_reused_block_ratio` | **1,457 / 1,458 (99.93%)** (`reusedRatio: 0.9993`) | >= 0.90 (90%) | **PASS** (`reparsedBlocks: 1`) |
| `incremental_vs_full_speedup` | **91.58x** standalone CI (95.95x canonical interleaved) | >= 2.00x | **PASS** |
| `streaming_settled_blocks` | **14 / 15** frozen before `finish()` | >= 1 block | **PASS** (`finalBlockCount: 15`) |
| `suffix_identity_preserved_ids` | **1,582 / 1,582 (100.0%)** (`preservedIdRatio: 1.0`) | >= 0.95 (95%) | **PASS** |

`tool/benchmark_suite.dart` also registers stable incremental regression IDs for `incremental_plan_routing` (`<= 5.000 ms`), `incremental_top_paragraph_edit` (`<= 25.000 ms`), `incremental_footnote_doc_edit` (`<= 25.000 ms`), and `incremental_metadata_edit` (`<= 25.000 ms`), refreshed on an idle reference host via `--update-baseline` and `--update-docs`.

## Release Regression Gate Against Published 0.2.1 (`tool/release_compare.dart`)

`dart run tool/release_compare.dart` enforces head-to-head non-regression against the published `v0.2.1` release on the same host, complementing the relative baseline checks in `tool/benchmark_suite.dart`. `tool/release_compare/README.md` holds the full protocol; in short:

* **Purposes**: `release` (head against `0.2.1`), `card` (a card's head against its base and against `0.2.1`) and `calibration` (`0.2.1` against itself on three disjoint seed sets). Every purpose shares the gate layout set, so calibration measures the R layouts every card and release run uses.
* **Core layouts**: 28 pure-Dart workloads (three of them type into the 5,000-line fixture carrying 500 link definitions) timed in `<runDir>` as `dartaotruntime --new_gen_semi_initial_size=32 --new_gen_semi_max_size=32` on AOT snapshots of the worker built in 49 pad layouts per side. Three guarded, SDK-free pad sites (a `noSuchMethod` override the precompiler places before all other code, a `toString` override, a function after `main`) shift code in 4-byte steps; every build must keep its side's plain (name, size) sequence outside the pad bodies, and every hot function must take at least 8 of 16 mod-64 classes. Rotating palindromes of the sides balance position and self-precedence; time pools over 25 layouts (49 when the H/R or H/B SE exceeds `0.25%`). `--guard <side>=<dir>` requires every timed `.nm` of a side to equal a reference run's; a card or release run without a reference for R (and in card runs for R′ and B) is DIAGNOSTIC.
* **Core verdict (the work rule)**: work is timed-region retired instructions per op from counted builds of `L0`-`L7` run in `<runDir>` with `--new_gen_semi_initial_size=32 --new_gen_semi_max_size=32`, 3 rounds per side, each run's figure the median over its timed samples (so the work of a rare GC pause does not count; a change that allocates more still shows in its own instructions and in peak RSS above the 32 MB semi-space floor). `core_incremental_first_edit_only`, whose setup keeps 8 documents alive that its edits do not own, counts in `<runDir>` with `--new_gen_semi_initial_size=512 --new_gen_semi_max_size=512` on its count workers, so its work excludes GC and its allocation is bounded only by peak RSS on the timed runs (at 32 MB). The pinned 512 MB semi-space faults fresh pages in samples 0-1 (about 6 M instructions against 4.2 M after) and completes 2 scavenges at 512.0 MB before sample 8, so its run figure is the median of the last 7 of 15 counted samples (samples 8..14), the steady regime free of GC; a steady sample more than `10%` from their median, or a run in which no sample before the 7 lies more than `10%` above it (the step was not seen), voids its work (REVIEW). An R′/R delta outside `±0.10%` or a non-finite delta voids the row's work (REVIEW); a counter that reads no instructions stops the run (exit `2`); RSS above `1.10` blocks. A card run judges the card on its own cost: a pooled H/B work delta of `+0.10%` or more blocks (cause `card`), time never blocks, an H/B estimate above `1.010` or upper bound above `1.020` lists the row, and an H/R estimate above `1.03` lists it as "over 3% vs 0.2.1, same card work"; B/R and H/R work at the line and H/R or B/R time above `1.010` go to a base-debt section (`base` or `card + base`), held for `0.3.0`, that never changes the verdict. A release run blocks on H/R work of `+0.10%` or more, lists an H/R estimate above `1.03` with the same work and blocks it otherwise, and lists a row above `1.010` or with an upper bound above `1.020`.
* **Flutter**: index-paired Hodges-Lehmann estimate with a two-stage round count; an estimate above `1.03` blocks, above `1.010` is listed.
* **Run verdict**: BLOCK > REVIEW > LISTED > PASS, exiting `1`, `3`, `4` and `0`; errors exit `2`. Only PASS is clean.
* **Host**: foreign CPU from host-wide ticks minus the gate's own rusage, a `2.5`-core bound, per-unit repeats, and VOID (statistics withheld, exit `3`) when more than 10% of a suite's units stay over the bound.
* **Ledger**: every run, DIAGNOSTIC ones included, appends a line keyed by the head, base and harness git trees; a second gating run on content with a PASS, LISTED, BLOCK or FAIL is refused.
* **Limitations**: allocations are not counted directly (work counts instructions under `--new_gen_semi_initial_size=32 --new_gen_semi_max_size=32`, and memory is bounded by peak RSS `<= 1.10` above the pinned 32 MB semi-space floor, about 46 MiB on light rows); a side without an identity reference is unguarded; Flutter card runs compare H with B only, and Flutter rows have no work count.

The tests pin the rule's simulated rates: a core family-wise null rate of crossing the `1.03` line `<= 2%` over the 28 workloads at per-layout SD `0.8`-`2.11%`, Gaussian and with one-sided `+10%` and `+26%` tails, and `+4%` at SD `2.11%` crosses it at least `95%` of the time; Flutter null BLOCK `<= 0.1%` at per-round SD `1.5`-`3%`, and `+4%` blocks at least `90%` of the time.

```bash
(cd tool/release_compare && flutter pub get && flutter test)
dart run tool/release_compare.dart --purpose calibration --wait-for-idle=30m
dart run tool/release_compare.dart --purpose card --card <id> --base <base checkout> --wait-for-idle=30m
dart run tool/release_compare.dart --purpose release --wait-for-idle=30m
```

### Release Run Against 0.2.1 (2026-12-08)

The release run of 2026-12-08 at head `77dfbc6` is a gating attempt with R under the identity guard (pre-flight foreign CPU 0.56 cores; 972 core CPU units, 12 of them repeated and 8 marked, under the 10% limit that voids a suite; 360 Flutter CPU units, none repeated or marked). Its verdict is **BLOCK** (exit `1`): 19 of the 28 core rows pass and 9 block; 9 of the 17 Flutter rows pass, 3 are listed and 5 block, and no Flutter row's peak RSS exceeds `1.10`. `flutter_5000_lines_scroll` passes at 1.005x [1.001x, 1.010x].

| Core row | Verdict | Work H/R | Time H/R [upper bound] | Peak RSS H/R |
| :--- | :--- | ---: | ---: | ---: |
| `core_small_parse_html_gfm` | BLOCK: work | +1.220% | 0.9997x [1.0031x] | 1.009x |
| `core_medium_parse_html_commonmark` | BLOCK: work | +1.064% | 1.0039x [1.0067x] | 1.009x |
| `core_medium_parse_html_gfm` | BLOCK: work | +0.613% | 0.9980x [1.0019x] | 1.001x |
| `core_5000_lines_parse_html_default` | BLOCK: work | +1.136% | 1.0035x [1.0072x] | 1.021x |
| `core_5000_lines_parse_html_gfm` | BLOCK: work | +1.018% | 0.9934x [0.9958x] | 1.028x |
| `core_5000_lines_parse_html_extended` | BLOCK: work | +1.135% | 1.0064x [1.0092x] | 1.009x |
| `core_guide_550kb_parse_html_gfm` | BLOCK: work | +1.061% | 0.9923x [0.9964x] | 0.997x |
| `core_streaming_50_chunks` | BLOCK: work; time | +2.098% | 1.0376x [1.0407x] | 1.010x |
| `core_incremental_first_edit_only` | BLOCK: RSS > 1.10 | -5.301% | 0.9486x [0.9675x] | 1.362x (median H 125.9 MiB, R 92.4 MiB) |

| Flutter row | Verdict | Estimate [95% Wilcoxon CI] | Rounds |
| :--- | :--- | ---: | ---: |
| `flutter_streaming_mixed_30_chunks` | BLOCK | 1.046x [1.041x, 1.050x] | 30 |
| `flutter_theme_toggle_light_dark` | BLOCK | 1.042x [1.033x, 1.045x] | 10 |
| `flutter_small_non_scrollable_first_build` | BLOCK | 1.038x [1.030x, 1.045x] | 14 |
| `flutter_5000_lines_view_first_build` | BLOCK | 1.036x [1.027x, 1.045x] | 30 |
| `flutter_html_heavy_view_first_build` | BLOCK | 1.032x [1.026x, 1.045x] | 12 |
| `flutter_math_mermaid_warm_first_build` | LISTED | 1.029x [1.024x, 1.034x] | 30 |
| `flutter_5000_lines_sliver_first_build` | LISTED | 1.018x [1.013x, 1.023x] | 30 |
| `flutter_guide_550kb_sliver_first_build` | LISTED | 1.013x [1.008x, 1.018x] | 30 |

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
