# Benchmarks (Native AOT, Head-to-Head & macOS Profile)

This report presents the performance profile for `markdown_engine` (0.3.0) and `markdown_engine_flutter` (0.3.0) on Apple Silicon (Apple M4, macOS 15.6), measured on 2026-12-07.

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
| Peak Process RSS (`benchmark_baseline.json`) | 67.98 MiB (`processMaxRssMb`) |

## Executive Scoreboard

The scoreboard separates matched baseline benchmarks from rich production capabilities so comparisons remain transparent:

* **Tier 1 (Apples-to-Apples Core Benchmarks)**: Aligns parser options, `selectable: false` widget settings, matched 31-pump streaming pacing, and disabled built-in math/Mermaid widgets (`B4a`) against raw-text packages.
* **Tier 2 (Rich Out-of-the-Box Capabilities)**: Measures production-default `SelectionArea` selection (`-Selectable`), native OpenType `TexMath`, `VectorGraphic` Mermaid diagrams, GitHub alerts, hybrid two-sliver streaming (`B4b`), live macOS `--profile` frames, and the Mermaid worker isolate.

### Tier 1 — Apples-to-Apples Core Benchmarks

| Category | Workload | `markdown_engine` / `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.3.1` | `flutter_markdown_plus 1.0.12` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Native AOT** | Small (937 B) parse + HTML | **8.23 us** (108.54 MiB/s) | N/A | 196.81 us (4.54 MiB/s, 23.91x slower) | N/A |
| **Native AOT** | Medium (24.7 KB) parse + HTML | **256.28 us** (93.94 MiB/s) | N/A | 5.266 ms (4.57 MiB/s, 20.55x slower) | N/A |
| **Native AOT** | Large (4,996 lines) AST parse | **1.328 ms** (124.22 MiB/s) | N/A | 37.588 ms (4.39 MiB/s, 28.30x slower) | N/A |
| **Native AOT** | Large (4,996 lines) parse + HTML | **2.261 ms** (72.97 MiB/s) | N/A | 45.666 ms (3.61 MiB/s, 20.20x slower) | N/A |
| **Native AOT** | Incremental 1-para edit (4,996 lines) | **13.80 us** (1,457/1,458 reused, 96.23x vs own full) | N/A | 37.588 ms *(full re-parse, 2,723.73x slower)* | N/A |
| **Native AOT** | 50-chunk LLM stream (2.1 KB) | **0.91 us/chunk** (45.50 us total) | N/A | 224.16 us/chunk (11.208 ms total, 246.33x slower) | N/A |
| **Native AOT** | Adversarial (`<a ` * 5000 / `*a ` * 5000 / `$a ` * 5000 / 10 KB nested) | **576 / 472 / 423 / 336 us** (ok) | N/A | 8.209 / 6.619 / 5.817 / 25.820 ms (ok) | N/A |
| **Spec Parity** | CommonMark 0.31.2 / GFM 0.29.0 Spec / Ext | **652/652 · 670/670 · 30/30 (100.0%)** | N/A *(no HTML serializer)* | 641/652 · 644/670 · 22/30 | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Small (937 B) AST parse | 9.33 us (p95 12.62 us; AST+HTML 12.87 us) | **7.79 us** (p95 9.02 us) | 212.94 us (p95 220.38 us) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Medium (24.7 KB) AST parse | **168.60 us** (p95 180.42 us; AST+HTML 269.10 us) | 220.80 us (p95 237.56 us) | 5.176 ms (p95 5.202 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | Large (4,996 lines) AST parse | **1.399 ms** (p95 1.469 ms; AST+HTML 2.310 ms) | 1.659 ms (p95 2.111 ms) | 45.378 ms (p95 45.809 ms) | N/A *(wraps `package:markdown`)* |
| **Flutter JIT** | 50-chunk LLM stream (2.1 KB) | 4.29 us/chunk (p95 5.94 us, 214.50 us total; **0.91 us/chunk AOT**) | **1.93 us/chunk** (**p95 2.63 us**, 96.50 us total; AOT N/A) | 265.23 us/chunk (p95 269.51 us, 13.261 ms total) | N/A *(wraps `package:markdown`)* |
| **Widget Core** | `B1`: 403-block build & pump (`selectable: false`) | **8.63 ms** (p95 10.41 ms; **6.41 ms** / p95 7.76 ms `.document`) | 19.94 ms (p95 22.40 ms; 20.60 ms pre-parsed) | N/A | 26.58 ms (p95 31.64 ms) |
| **Widget Core** | `B2`: Light <-> Dark toggle (`selectable: false`) | **1.51 ms/toggle** (p95 1.93 ms, 0 re-parses) | 15.31 ms/toggle (p95 16.31 ms, 0 re-parses) | N/A | 16.74 ms/toggle (p95 20.02 ms, 42 re-parses) |
| **Widget Core** | `B3`: 30-chunk prose stream (`selectable: false`, 31 pumps) | 8.99 ms (p95 9.65 ms, 0.30 ms/chunk; + `finish()` 0.19 ms) | **8.55 ms** (p95 9.34 ms, 0.28 ms/chunk) | N/A | 54.69 ms (p95 63.36 ms, 1.82 ms/chunk) |
| **Widget Core** | `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off, `selectable: false`) | 5.99 ms (p95 7.08 ms, 0.20 ms/chunk; + `finish()` 0.14 ms) / `B4a-Hybrid` 10.63 ms (p95 13.87 ms, + `finish()` 0.40 ms) | **5.47 ms** (p95 6.24 ms, 0.18 ms/chunk; raw text/code only) | N/A | 30.27 ms (p95 41.74 ms, 1.01 ms/chunk; raw blocks + full rebuild) |

> [!NOTE]
> `B4a` disables `enableBuiltInMath` and `enableBuiltInMermaid` so it renders only core text and code blocks like `flutter_md` and `flutter_markdown_plus`. `B4a-Hybrid` turns on `MarkdownOptions.extended()` alert callouts alongside raw math fallbacks, while Tier 2 `B4b` tests native `TexMath`, `VectorGraphic` Mermaid, and GitHub alerts end to end.

### Tier 2 — Rich Out-of-the-Box Capabilities

| Category | Workload | `markdown_engine_flutter` | `flutter_md 0.3.1` | `package:markdown 7.3.1` | `flutter_markdown_plus 1.0.12` |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **Widget Default** | `B1-Selectable`: 403-block build & pump (`selectable: true`) | **8.78 ms** (p95 10.85 ms; **7.69 ms** / p95 10.70 ms `.document`) | N/A *(see Tier 1 `B1` non-selectable)* | N/A | N/A *(see Tier 1 `B1` non-selectable)* |
| **Widget Default** | `B2-Selectable`: Light <-> Dark toggle (`selectable: true`) | **1.52 ms/toggle** (p95 1.80 ms, 0 re-parses) | N/A *(see Tier 1 `B2` non-selectable)* | N/A | N/A *(see Tier 1 `B2` non-selectable)* |
| **Widget Default** | `B3-Selectable`: 30-chunk prose stream (`selectable: true`, 31 pumps) | **8.87 ms** (p95 9.82 ms, 0.30 ms/chunk; + `finish()` 0.21 ms) | N/A *(see Tier 1 `B3` non-selectable)* | N/A | N/A *(see Tier 1 `B3` non-selectable)* |
| **Rich Mixed Stream** | `B4b-Cold`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (cold LRU) | **14.85 ms** (p95 21.61 ms, 0.49 ms/chunk; + `finish()` 0.52 ms; `mathLayouts=2`, `mermaidRenders=1`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **Rich Mixed Stream** | `B4b-Warm`: 30-chunk `TexMath` + `VectorGraphic` Mermaid + alerts + hybrid tail (warm LRU) | **13.68 ms** (p95 16.18 ms, 0.46 ms/chunk; + `finish()` 0.47 ms; `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`) | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* | N/A | N/A *(no native math/Mermaid/alerts; see Tier 1 `B4a`)* |
| **macOS Profile** | 500-section scroll (152 frames, Impeller MetalSDF) | **0.66 ms** build p50 (p95 1.13 ms) / **0.60 ms** raster p50 (p95 0.90 ms, 0 jank) | N/A | N/A | N/A |
| **macOS Profile** | 60Hz live streaming (48 chunks, 55 frames, Impeller MetalSDF) | **0.85 ms** build p50 (p95 1.75 ms) / **0.84 ms** raster p50 (p95 1.68 ms, 0 jank) | N/A | N/A | N/A |
| **Mermaid Isolate** | 10 distinct cold diagrams (`defaultMaxMermaidConcurrentWorkers=4`, `debugForceAsyncMermaidInTests=true`) | **13.09 ms** unwarmed seq / **8.50 ms** warmed seq (persistent) · **4.03 ms** lazy burst / **3.12 ms** warm burst / 9.20 ms `cap=1` concurrent vs 4.41 ms one-shot `compute()` | N/A | N/A | N/A |

Key Tier 2 takeaways:

* **Full-Document Selection (`B3-Selectable`)**: With `selectable: true` enabled, `B3-Selectable` (8.87 ms p50, 9.82 ms p95) stays within 0.32 ms (1.04x) of non-selectable `flutter_md` (8.55 ms p50, 9.34 ms p95).
* **Rich Native Rendering Speed (`B4b-Warm`)**: `B4b-Warm` (13.68 ms) renders OpenType math, vector Mermaid diagrams, GitHub alerts, and text selection in under half the time `flutter_markdown_plus` takes for raw blocks (30.27 ms in Tier 1 `B4a`).

## Canonical Native AOT Benchmarks (`tool/compare/bin/compare_parsers_aot.dart`)

All Native AOT figures below come from the interleaved `compare_parsers_aot.dart --json` run comparing `markdown_engine` (`MarkdownOptions.gfm()`) against `package:markdown` 7.3.1 (`ExtensionSet.gitHubFlavored`, `enableTagfilter: true`).

| Workload | Payload | Samples x Batch | `markdown_engine` Mean | `markdown_engine` p50 | `markdown_engine` p95 | `markdown_engine` Throughput (p50) | `package:markdown 7.3.1` p50 (p95) | Speedup (p50) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small doc parse + HTML | 937 B (18 lines) | 25 x 400 | 8.17 us | **8.23 us** | 8.39 us | 108.54 MiB/s | 196.81 us (198.54 us, 4.54 MiB/s) | **23.91x** |
| Medium README parse + HTML | 24.7 KB (479 lines) | 25 x 25 | 256.42 us | **256.28 us** | 264.51 us | 93.94 MiB/s | 5.266 ms (5.295 ms, 4.57 MiB/s) | **20.55x** |
| Large 5,000-line AST parse | 168.9 KB (4,996 lines, 1,458 blocks) | 21 x 4 | 1.264 ms | **1.328 ms** | 1.355 ms | 124.22 MiB/s | 37.588 ms (37.784 ms, 4.39 MiB/s) | **28.30x** |
| Large 5,000-line parse + HTML | 168.9 KB (4,996 lines) | 21 x 4 | 2.268 ms | **2.261 ms** | 2.493 ms | 72.97 MiB/s | 45.666 ms (45.875 ms, 3.61 MiB/s) | **20.20x** |
| Incremental 1-paragraph edit | 168.9 KB (1,457/1,458 reused) | 25 x 25 | 13.88 us | **13.80 us** | 15.32 us | 11954.03 MiB/s | 37.588 ms *(full re-parse)* | **2,723.73x** (96.23x vs own full) |
| 50-chunk LLM stream (per chunk) | 2.1 KB / 50 chunks (45.50 us total) | 25 x 15 (5 for pkg) | 0.92 us/chunk | **0.91 us/chunk** | 0.98 us/chunk | 45.18 MiB/s | 224.16 us/chunk (224.98 us, 11.208 ms total) | **246.33x** |

```mermaid
xychart-beta horizontal
    title "Canonical Native AOT Median Latency (Sub-Millisecond & Interactive Workloads)"
    x-axis ["Small doc (~1 KB) parse + HTML", "Medium README (~25 KB) parse + HTML", "Incremental 1-paragraph edit", "Streaming LLM (avg / 50 chunks)"]
    y-axis "Median Microseconds (p50)" 0 --> 350
    bar [8.23, 256.28, 13.80, 0.91]
```

```mermaid
xychart-beta horizontal
    title "5,000-Line Document: Full AST Parse vs Incremental Single-Paragraph Edit"
    x-axis ["Large doc (5k lines) full AST parse", "Incremental 1-paragraph edit"]
    y-axis "Median Microseconds (p50)" 0 --> 1600
    bar [1328.00, 13.80]
```

### Adversarial Resilience (`compare_parsers_aot.dart`)

| Adversarial Input | Payload | `markdown_engine` | `package:markdown 7.3.1` | Speedup & Defense Mechanism |
| :--- | ---: | ---: | ---: | :--- |
| 5,000 unmatched `<` (`<a ` * 5000) | 15,000 B (14.6 KB) | **576.00 us** (ok, 30,007 chars) | 8.209 ms (ok, 30,007 chars) | **14.25x** faster; bounded linear raw-HTML / angle scan |
| 5,000 unmatched `*` (`*a ` * 5000) | 15,000 B (14.6 KB) | **472.00 us** (ok, 15,007 chars) | 6.619 ms (ok, 15,007 chars) | **14.02x** faster; linear `_coalesceTextNodes` and bounded delimiter stack |
| 5,000 unmatched `$` (`$a ` * 5000, `math: true`) | 15,000 B (14.6 KB) | **423.00 us** (ok, 15,007 chars) | 5.817 ms (ok, 15,007 chars) | **13.75x** faster; early unmatched-`$` fast-path bailout |
| 10 KB nested emphasis (`*a ` * 1706 + core + ` a*` * 1706) | 10,240 B (10.0 KB) | **336.00 us** (ok, 10,696 chars) | 25.820 ms (ok, 22,190 chars) | **76.85x** faster; bounded depth (`maxNestingDepth`) |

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
| Small doc AST | 937 B | 9.33 us (p95 12.62 us, 95.74 MiB/s; AST+HTML 12.87 us, p95 17.22 us) | **7.79 us** (p95 9.02 us, 114.76 MiB/s) | 212.94 us (p95 220.38 us, 4.20 MiB/s) |
| Medium README AST | 24.7 KB | **168.60 us** (p95 180.42 us, 142.79 MiB/s; AST+HTML 269.10 us, p95 296.86 us) | 220.80 us (p95 237.56 us, 109.03 MiB/s) | 5.176 ms (p95 5.202 ms, 4.65 MiB/s) |
| Large 5,000-line AST | 168.9 KB (4,996 lines) | **1.399 ms** (p95 1.469 ms, 117.87 MiB/s; AST+HTML 2.310 ms, p95 2.768 ms) | 1.659 ms (p95 2.111 ms, 99.41 MiB/s) | 45.378 ms (p95 45.809 ms, 3.64 MiB/s) |
| 50-chunk LLM stream | 2.1 KB / 50 chunks | 4.29 us/chunk (p95 5.94 us, 214.50 us total; **0.91 us/chunk AOT**) | **1.93 us/chunk** (**p95 2.63 us**, 96.50 us total; AOT N/A) | 265.23 us/chunk (p95 269.51 us, 13.261 ms total) |

Key JIT trade-offs observed in this suite:

* **Specification & Security Scope**: `flutter_md` 0.3.1 omits CommonMark/GFM compliance (for example Setext headings, reference links, `<url>` autolinks, HTML entities, indented code, and raw HTML), HTML serialization, `MarkdownUrlPolicy`, and `MarkdownBudgets`.
* **Micro-Benchmark JIT Trade-Off**: Skipping those parser and security stages yields a tighter JIT loop on the 937 B AST parse (7.79 us vs 9.33 us) and the 50-chunk JIT stream (1.93 us/chunk vs 4.29 us/chunk, with p95 2.63 us vs 5.94 us).
* **Scaling & AOT**: Even under JIT, `markdown_engine` leads `flutter_md` on Medium AST (1.31x) and Large AST (1.19x median, 1.44x p95), and compiles to 0.91 us/chunk (45.50 us total) on the 50-chunk stream in Native AOT (`flutter_md` AOT = N/A).

## Headless Flutter Widget Benchmarks (`800x600` Viewport)

Each widget benchmark runs 2 warmup rounds followed by 7 timed interleaved round-robin rounds (ABC/BCA/CAB) in an `800x600` `MaterialApp` viewport. Tier 1 matches `selectable: false` and 31 streaming pumps across all packages, while Tier 2 measures `markdown_engine_flutter`'s production-default `selectable: true` and built-in math, Mermaid, and alert rendering (`B4b`).

### Tier 1 Core Widget Benchmarks (`selectable: false`, Matched 31 Pumps)

| Benchmark | `markdown_engine_flutter` (`selectable: false`) | `flutter_md 0.3.1` (`selectable: false`) | `flutter_markdown_plus 1.0.12` (`selectable: false`) | Observations |
| :--- | ---: | ---: | ---: | :--- |
| `B1`: 403-block build & pump (`data`) | **8.63 ms** (p95 10.41 ms, iqr 2.02 ms) | 19.94 ms (p95 22.40 ms) | 26.58 ms (p95 31.64 ms, iqr 5.32 ms) | Lazy `SliverMarkdownDocument` + fast leaf render boxes (2.31x faster than `flutter_md`, 3.08x faster than `flutter_markdown_plus`) |
| `B1`: 403-block pre-parsed (`.document`) | **6.41 ms** (p95 7.76 ms, iqr 0.67 ms) | 20.60 ms (p95 22.42 ms) | N/A *(parses inside widget)* | 3.21x faster than pre-parsed `flutter_md` |
| `B2`: Light <-> Dark toggle (4 timed toggles/round) | **1.51 ms/toggle** (p95 1.93 ms, iqr 0.37 ms, 0 re-parses) | 15.31 ms/toggle (p95 16.31 ms, iqr 0.55 ms, 0 re-parses) | 16.74 ms/toggle (p95 20.02 ms, iqr 1.49 ms, 42 re-parses) | 10.14x faster than `flutter_md`, 11.09x faster than `flutter_markdown_plus` (zero AST re-parses) |
| `B3`: 30-chunk prose LLM stream (31 pumps) | 8.99 ms (p95 9.65 ms, 0.30 ms/chunk) \| + `finish()` 0.19 ms (p95 0.24 ms) | **8.55 ms** (p95 9.34 ms, 0.28 ms/chunk) | 54.69 ms (p95 63.36 ms, 1.82 ms/chunk) | Push listeners (0 polling timers), streaming fast paths, and tail canvas land within 0.44 ms of `flutter_md` and 6.08x faster than `flutter_markdown_plus` |
| `B4a`: 30-chunk mixed stream (GFM, math/Mermaid off) | 5.99 ms (p95 7.08 ms, 0.20 ms/chunk) \| + `finish()` 0.14 ms (p95 0.20 ms) | **5.47 ms** (p95 6.24 ms, 0.18 ms/chunk) | 30.27 ms (p95 41.74 ms, 1.01 ms/chunk) | 5.05x faster than `flutter_markdown_plus` on matched raw-block streaming while enforcing GFM parity and security guards |
| `B4a-Hybrid`: 30-chunk mixed stream (alerts + raw math fallback, math/Mermaid off) | 10.63 ms (p95 13.87 ms, 0.35 ms/chunk) \| + `finish()` 0.40 ms (p95 0.51 ms) | N/A *(no alert blocks)* | N/A *(no alert blocks)* | 2.85x faster than `flutter_markdown_plus`'s raw-block 30.27 ms while rendering GitHub alerts in the settled prefix sliver |

### Tier 2 Rich Out-of-the-Box Widget Benchmarks (`selectable: true` Default & Native Math/Mermaid)

| Benchmark | `markdown_engine_flutter` (`selectable: true`) | `+ finish()` Delta | Cache / Structural Telemetry & Comparison |
| :--- | ---: | ---: | :--- |
| `B1-Selectable`: 403-block build & pump (`data`) | **8.78 ms** (p95 10.85 ms, iqr 1.13 ms) | N/A | Still 2.27x faster than non-selectable `flutter_md` (19.94 ms) and 3.03x faster than non-selectable `flutter_markdown_plus` (26.58 ms) |
| `B1-Selectable`: 403-block pre-parsed (`.document`) | **7.69 ms** (p95 10.70 ms, iqr 2.49 ms) | N/A | Full `SelectionArea` + `MarkdownRichText` safety active across virtualized slivers |
| `B2-Selectable`: Light <-> Dark toggle (4 timed toggles/round) | **1.52 ms/toggle** (p95 1.80 ms, iqr 0.25 ms) | N/A | 0 re-parses; 10.07x faster than non-selectable `flutter_md` (15.31 ms) and 11.01x faster than non-selectable `flutter_markdown_plus` (16.74 ms) |
| `B3-Selectable`: 30-chunk prose LLM stream (31 pumps) | **8.87 ms** (p95 9.82 ms, 0.30 ms/chunk) | 0.21 ms (p95 0.24 ms) | Within 0.32 ms of non-selectable `flutter_md` (8.55 ms p50, 9.34 ms p95) with full selection enabled |
| `B4b-Cold`: 30-chunk mixed stream (cold LRU cache) | **14.85 ms** (p95 21.61 ms, 0.49 ms/chunk) | 0.52 ms (p95 0.71 ms) | `mathLayouts=2`, `mermaidRenders=1`; renders native `TexMath`, `VectorGraphic` Mermaid, and alerts 2.04x faster than `flutter_markdown_plus` (30.27 ms raw blocks) |
| `B4b-Warm`: 30-chunk mixed stream (warm LRU cache) | **13.68 ms** (p95 16.18 ms, 0.46 ms/chunk) | 0.47 ms (p95 0.64 ms) | `mathHits=3`, `mermaidHits=2`, `newLayouts=0`, `newRenders=0`; 2.21x faster than `flutter_markdown_plus` (30.27 ms raw blocks) |

## Real macOS `--profile` Impeller Frame Timings (`studio/lib/profile_benchmark_main.dart`)

Measured on 2026-12-07 via `dart run tool/run_macos_profile_benchmark.dart --no-pub --timeout=300` under Impeller MetalSDF after `MarkdownBuiltInRenderers.warmUp()`. Frame timings come from live `SchedulerBinding.instance.addTimingsCallback` across 500-section scrolling, 60Hz streaming and top-of-document keystroke edits with native math, Mermaid, and hybrid canvas rendering.

| Workload | Frames | Build (p50 / p95 / p99 / max) | Raster (p50 / p95 / p99 / max) | Jank (> 16.67 ms) |
| :--- | ---: | ---: | ---: | ---: |
| 500-section scroll (`TexMath` + Mermaid + tables + alerts) | 152 | **0.66 ms** / 1.13 ms / 1.65 ms / 3.23 ms | **0.60 ms** / 0.90 ms / 1.35 ms / 1.50 ms | **0** build, **0** raster, **0** total |
| 60Hz live streaming (48 chunks with math & Mermaid) | 55 | **0.85 ms** / 1.75 ms / 4.50 ms / 7.23 ms | **0.84 ms** / 1.68 ms / 2.55 ms / 3.18 ms | **0** build, **0** raster, **0** total |
| Keystroke (30 top-of-document edits, 500 sections) | 34 | **0.95 ms** / 2.90 ms / 4.24 ms / 4.27 ms | **0.73 ms** / 1.61 ms / 2.02 ms / 2.17 ms | **0** build, **0** raster, **0** total |

Across the three `--profile` phases (152 scroll frames, 55 streaming frames and 34 keystroke frames), `MarkdownBuiltInRenderers` (with 1,024-entry / 8 MiB math and 128-entry / 16 MiB Mermaid LRU caches) recorded 312 math layouts (32 cache hits) and 12 Mermaid renders (1 cache hit) with zero jank frames against the 60 Hz (16.67 ms) budget. The keystroke phase tracks `codeBlockBuilder` and `imageBuilder` rebuild counts alongside `FrameTiming` percentiles and recorded 0 code-block and 0 image rebuilds.

## Mermaid Worker Isolate (`tool/compare/test/mermaid_worker_bench_test.dart`)

The measurements below were recorded on an idle host across 10 distinct cold Mermaid diagrams (2 warmup + 10 interleaved rounds under `debugForceAsyncMermaidInTests = true`, `defaultMaxMermaidConcurrentWorkers = 4`), comparing `usePersistentMermaidIsolate = true` (one pre-warmed primary isolate that scales lazily to the bounded burst pool under concurrency) against `usePersistentMermaidIsolate = false` (one-shot `compute()`).

| Dispatch Pattern (10 Distinct Cold Diagrams) | Persistent Isolate (`usePersistentMermaidIsolate = true`) | One-Shot `compute()` (`usePersistentMermaidIsolate = false`) | Notes |
| :--- | ---: | ---: | :--- |
| Unwarmed sequential | **13.09 ms** (p95 16.46 ms) | 17.62 ms (p95 27.13 ms) | Persistent primary worker avoids 9 extra isolate spawns and repeated `pele_dart` + compiler setup (**1.35x** faster persistent) |
| Post-`warmUp()` sequential | **8.50 ms** (p95 18.61 ms) | 12.86 ms (p95 23.64 ms) | Pre-warmed primary worker serves sequential diagrams with zero spawn or warm-up cost (**1.51x** faster persistent) |

Post-`warmUp()` concurrent dispatch (`Future.wait`) over the same 10 diagrams:

| Concurrent Mode | Total (p95) | Notes |
| :--- | ---: | :--- |
| Persistent + lazy burst | 4.03 ms (p95 5.14 ms) | 1.09x vs `compute()` |
| Persistent + warm burst | **3.12 ms** (p95 5.66 ms) | 1.41x vs `compute()` |
| Single persistent worker (`cap=1`) | 9.20 ms (p95 12.31 ms) | Serializes on 1 isolate; the lazy burst pool is 2.28x faster |
| One-shot `compute()` | 4.41 ms (p95 7.53 ms) | Fans across 10 isolates |

`usePersistentMermaidIsolate = true` keeps one pre-warmed primary isolate for sequential renders and scales lazily to `defaultMaxMermaidConcurrentWorkers` under concurrency. On the 10-core Apple M4, this defaults to 4 workers with 15s idle burst teardown.

* **Concurrent burst suite**: Re-run `mermaid_worker_bench_test.dart` on an idle host to compare lazy burst, warm burst, single-worker (`cap=1`), and one-shot `compute()` concurrency.

## CI Regression Ceilings, Relative Baseline Checks & Structural Telemetry (`tool/benchmark_suite.dart`)

`dart run tool/benchmark_suite.dart --check-regressions` runs a standalone Native AOT regression gate (updating [`tool/benchmark_baseline.json`](https://github.com/tkinnis/markdown_engine/blob/main/tool/benchmark_baseline.json) when `--update-baseline` is passed) to verify memory bounds, block reuse, suffix identity, prefix settling, generous `O(N^2)` sanity ceilings, and relative median bounds (`<= +15%` default via `--relative-tolerance`, configurable to `0.10`–`0.15`, enforced automatically on the matching idle reference host and report-only on shared CI runners). In addition to the five core GFM workloads (`small_doc_parse_and_html`, `medium_doc_parse_and_html`, `large_doc_5000_lines_parse`, `incremental_single_paragraph_edit`, `streaming_llm_50_chunks_per_chunk`), `tool/benchmark_suite.dart` runs eight additional workloads (`html_heavy_readme_parse_and_html`, `k56_5000_lines_parse`, `guide_550kb_parse`, `incremental_plan_routing`, `incremental_top_paragraph_edit`, `incremental_footnote_doc_edit`, `incremental_metadata_edit`, and `suffix_identity_after_edit`), building each workload's fixture immediately before warmup and timed sampling via `runBenchmarkWorkloads` and letting it go out of scope afterwards so earlier fixtures do not remain live on the heap during subsequent workloads. Canonical parser comparisons live in the interleaved `compare_parsers_aot.dart` section above.

| CI Check / Telemetry Metric | Measured Value | CI Gate / Threshold | Status / Notes |
| :--- | ---: | ---: | :--- |
| Peak Process RSS (`processMaxRssMb`) | **67.98 MiB** | Telemetry | Peak resident set across the full 13-benchmark AOT run |
| `small_doc_parse_and_html` (standalone CI p50) | 8.10 us (mean 8.42 us, p95 9.61 us, 110.35 MiB/s) | <= 2.000 ms (2,000 us) | **PASS** |
| `medium_doc_parse_and_html` (standalone CI p50) | 255.76 us (mean 256.37 us, p95 259.74 us, 94.13 MiB/s) | <= 30.000 ms (30,000 us) | **PASS** |
| `html_heavy_readme_parse_and_html` (standalone CI p50) | 373.00 us (mean 373.40 us, p95 377.26 us, 49.38 MiB/s) | <= 50.000 ms (50,000 us) | **PASS** |
| `large_doc_5000_lines_parse` (standalone CI p50) | 1.286 ms (mean 1.258 ms, p95 1.303 ms, 128.33 MiB/s) | <= 200.000 ms (200,000 us) | **PASS** |
| `k56_5000_lines_parse` (standalone CI p50) | 1.185 ms (mean 1.197 ms, p95 1.283 ms, 121.22 MiB/s) | <= 250.000 ms (250,000 us) | **PASS** |
| `guide_550kb_parse` (standalone CI p50) | 3.487 ms (mean 3.328 ms, p95 3.530 ms, 154.84 MiB/s) | <= 600.000 ms (600,000 us) | **PASS** |
| `incremental_plan_routing` (standalone CI p50) | 0.46 us (mean 0.46 us, p95 0.47 us) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_single_paragraph_edit` (standalone CI p50) | 13.72 us (mean 14.53 us, p95 15.74 us, 12023.73 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** (edited line 2480 of 4996) |
| `incremental_top_paragraph_edit` (standalone CI p50) | 19.92 us (mean 20.80 us, p95 23.27 us, 8281.41 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_footnote_doc_edit` (standalone CI p50) | 1.304 ms (mean 1.304 ms, p95 1.317 ms, 127.01 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `incremental_metadata_edit` (standalone CI p50) | 222.80 us (mean 221.57 us, p95 238.14 us, 740.56 MiB/s) | <= 25.000 ms (25,000 us) | **PASS** |
| `suffix_identity_after_edit` (standalone CI p50) | 20.96 us (mean 22.38 us, p95 29.18 us, 6851.99 MiB/s) | <= 35.000 ms (35,000 us) | **PASS** |
| `streaming_llm_50_chunks_per_chunk` (standalone CI p50) | 0.89 us (mean 0.89 us, p95 0.90 us, 46.36 MiB/s, 44.31 us session) | <= 5.000 ms (5,000 us) | **PASS** |
| `incremental_reused_block_ratio` | **1,457 / 1,458 (99.93%)** (`reusedRatio: 0.9993`) | >= 0.90 (90%) | **PASS** (`reparsedBlocks: 1`) |
| `incremental_vs_full_speedup` | **93.70x** standalone CI (96.23x canonical interleaved) | >= 2.00x | **PASS** |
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

### Release Run Against 0.2.1 (2026-12-07)

The release run of 2026-12-07 at head `03b1a3f` is a gating attempt with R under the identity guard (pre-flight foreign CPU 0.10 cores; 900 core and 258 Flutter CPU units, none repeated or marked). Its verdict is **BLOCK** (exit `1`): 19 of the 28 core rows pass and 9 block; 10 of the 17 Flutter rows pass, 4 are listed and 3 block, and no Flutter row's peak RSS exceeds `1.10`.

| Core row | Verdict | Work H/R | Time H/R [upper bound] | Peak RSS H/R |
| :--- | :--- | ---: | ---: | ---: |
| `core_small_parse_html_gfm` | BLOCK: work | +1.216% | 1.0011x [1.0051x] | 1.008x |
| `core_medium_parse_html_commonmark` | BLOCK: work | +1.071% | 1.0052x [1.0084x] | 1.008x |
| `core_medium_parse_html_gfm` | BLOCK: work | +0.614% | 1.0003x [1.0035x] | 0.999x |
| `core_5000_lines_parse_html_default` | BLOCK: work | +1.161% | 1.0071x [1.0103x] | 1.020x |
| `core_5000_lines_parse_html_gfm` | BLOCK: work | +1.040% | 1.0000x [1.0029x] | 1.028x |
| `core_5000_lines_parse_html_extended` | BLOCK: work | +1.171% | 1.0071x [1.0110x] | 1.009x |
| `core_guide_550kb_parse_html_gfm` | BLOCK: work | +1.030% | 1.0001x [1.0026x] | 0.997x |
| `core_streaming_50_chunks` | BLOCK: work; time | +2.054% | 1.0382x [1.0410x] | 1.010x |
| `core_incremental_first_edit_only` | BLOCK: RSS > 1.10 | -5.419% | 0.9315x [0.9521x] | 1.361x (median H 125.8 MiB, R 92.4 MiB) |

| Flutter row | Verdict | Estimate [95% Wilcoxon CI] | Rounds |
| :--- | :--- | ---: | ---: |
| `flutter_streaming_mixed_30_chunks` | BLOCK | 1.038x [1.033x, 1.042x] | 10 |
| `flutter_theme_toggle_light_dark` | BLOCK | 1.035x [1.032x, 1.038x] | 10 |
| `flutter_html_heavy_view_first_build` | BLOCK | 1.043x [1.041x, 1.046x] | 30 |
| `flutter_small_non_scrollable_first_build` | LISTED | 1.026x [1.021x, 1.031x] | 10 |
| `flutter_math_mermaid_warm_first_build` | LISTED | 1.021x [1.015x, 1.027x] | 10 |
| `flutter_5000_lines_view_first_build` | LISTED | 1.012x [1.008x, 1.017x] | 10 |
| `flutter_document_reader_5000_lines_update` | LISTED | 1.015x [1.006x, 1.025x] | 12 |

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
