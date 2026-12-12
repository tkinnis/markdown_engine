# Reference Synchronization Guide

`markdown_engine` targets exact HTML and structural parity with the pinned **CommonMark `0.31.2`** and **GitHub Flavored Markdown (`github/cmark-gfm 0.29.0.gfm.13`)** fixtures recorded in [`REFERENCE.md`](../REFERENCE.md). Every upstream version pin, example count, and lowercase SHA-256 hash lives in `REFERENCE.md` as the single source of truth across CI, documentation, and verification tools.

---

## 1. Tracked Upstream Fixtures & GitHub Renderer Corpus

`tool/sync_reference.dart`, `tool/capture_github_corpus.dart`, and `tool/verify_spec.dart` validate the three vendored specification files under `corpus/spec/` alongside the recorded GitHub renderer corpus under `corpus/github/`:

| Fixture Path | Upstream Source | Example Count | Verification Role |
| :--- | :--- | ---: | :--- |
| `corpus/spec/commonmark_0.31.2.json` | `https://spec.commonmark.org/0.31.2/spec.json` | 652 | Official CommonMark 0.31.2 compliance suite evaluated under `MarkdownOptions.commonMark()`. |
| `corpus/spec/gfm_0.29.0_spec.txt` | `github/cmark-gfm` (`0.29.0.gfm.13`) `test/spec.txt` | 672 (670 active, 2 disabled) | Full GFM specification covering core CommonMark 0.29 examples and tagged `table`, `strikethrough`, `autolink`, and `tagfilter` cases. |
| `corpus/spec/gfm_0.29.0_extensions.txt` | `github/cmark-gfm` (`0.29.0.gfm.13`) `test/extensions.txt` | 30 (29 exact + 1 `<IGNORE>`) | Dedicated GFM extension interoperability and crash-regression suite evaluated under `MarkdownOptions.gfm(headingSlugs: false)`. |
| `corpus/github/manifest.json` | GitHub contents API (`Accept: application/vnd.github.html`) & `gh api markdown` (`X-GitHub-Api-Version: 2022-11-28`) | 95 (`markdown` & `gfm` modes) | Recorded GitHub renderer oracle corpus captured via `tool/capture_github_corpus.dart` and verified via `tool/verify_spec.dart --github`. |
| `packages/markdown_engine/lib/src/emoji_gemoji.dart` | `github/gemoji` `v4.1.0` (MIT) `db/emoji.json` | 1,913 aliases | Generated gemoji alias table behind `MarkdownEmojiSet.gemoji` and `MarkdownEmojiSet.gemojiPlusCompact`, pinned by commit and SHA-256 in `REFERENCE.md`. |
| `packages/markdown_engine/lib/src/unicode_bidi.dart` | Unicode Character Database `16.0.0` (Unicode License v3) `ucd/extracted/DerivedBidiClass.txt` | 1,157 runs | Generated seven-class bidi run table behind `bidiClassOf`, `firstStrongDirection` and `neutralContextDirection`, pinned by Unicode version and SHA-256 in `REFERENCE.md`. |

Refresh the gemoji table by bumping the four pins (`gemojiTag`, `gemojiCommit`, `gemojiDbSha256`, `gemojiLicenseSha256`) in `tool/generate_emoji.dart`, running `dart run tool/generate_emoji.dart`, updating the gemoji section of `REFERENCE.md` (pins, alias count, table digest), and running `dart run tool/generate_emoji.dart --check`. Then run `packages/markdown_engine/test/emoji_gemoji_test.dart`: a new gemoji alias can shrink the set of codes only the compact table defines, which the `MarkdownEmojiSet.gemojiPlusCompact` dartdoc lists, or give a shared code a different glyph, which changes what `gemojiPlusCompact` renders where `compact` differs.

Refresh the bidi class table by bumping the five pins (`bidiUnicodeVersion`, `bidiUcdUrl`, `bidiUcdSha256`, `bidiLicenseUrl`, `bidiLicenseSha256`) in `tool/generate_bidi_classes.dart`, running `dart run tool/generate_bidi_classes.dart`, updating the Unicode bidi section of `REFERENCE.md` (pins, run count, table bytes, table digest), and running `dart run tool/generate_bidi_classes.dart --check` and `packages/markdown_engine/test/unicode_bidi_generator_test.dart`.

CI runs `dart run tool/verify_spec.dart --github`, which must stay green with the recorded exceptions listed in `REFERENCE.md`.

---

## 2. Automated Integrity Verification & Release Monitoring

### Integrity Verification (`--verify`)

`tool/sync_reference.dart --verify` reads [`REFERENCE.md`](../REFERENCE.md), confirms `commonmark` and `cmark-gfm` pins exist, checks example counts, verifies the live SHA-256 digest of each file in `corpus/spec/`, and validates `corpus/github/manifest.json` capture dates and expected HTML SHA-256 digests:

```bash
dart run tool/sync_reference.dart --verify
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/sync_reference.dart --verify --json
```

### Capturing & Verifying the GitHub Renderer Corpus (`corpus/github/`)

Populate missing or stale `corpus/github/expected/<id>.html` fixtures (whenever a fixture's live `inputSha256` or `mode` differs from `capturedMode` / `inputSha256` in `manifest.json`, or pass `--all` to refresh every fixture) using an authenticated `gh` CLI session, passing `--capture-repo=<owner/name>` (or setting `MARKDOWN_ENGINE_CAPTURE_REPO`) when capturing `file` fixtures, then run the GitHub parity gate:

```bash
dart run tool/capture_github_corpus.dart --capture-repo=<owner/name>
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --github
```

`file` fixtures write inputs to the capture repository and read back GitHub's repository file view through the contents API (`Accept: application/vnd.github.html`, compared with `MarkdownOptions.github()`), while `gfm` fixtures call `POST /markdown` with `mode=gfm` (compared with `MarkdownOptions.githubComment()`), and `markdown` fixtures call `POST /markdown` with `mode=markdown` (where alert, math, and GFM task-checkbox filters are inactive, compared with `MarkdownOptions.github()`).

GitHub's file view parses leading YAML frontmatter above the body, whereas `POST /markdown` in `mode="markdown"` and `mode="gfm"` does not strip YAML frontmatter and renders leading `---` fences as `<hr>` and Setext `<h2>`.

CI executes `dart run tool/check_api_diff.dart`, `dart run tool/sync_reference.dart --verify --require-github-captured`, and `dart run tool/verify_spec.dart --strict` on every push and pull request in `.github/workflows/ci.yml`, while `tool/default_options_golden_0.2.1.json` (what `v0.2.1`, commit `3ab36c9`, renders) locks `const MarkdownOptions()` HTML output across every corpus input; the golden's `entryCount` holds the count. Its `outputs` hold what 0.2.1 renders and are never edited: a corpus key whose default output changes on purpose is listed in the golden's `intendedDifferences` with its live output and the exact sub-bullet of the CHANGELOG's **Output Differs From 0.2.1** entry that names the change, and the gate checks that the live output matches the listed output, that the 0.2.1 entry differs from it, and that the sub-bullet is in the first release section. A new corpus input gets its 0.2.1 entry in three commands, and no existing entry is ever rewritten: `dart run tool/generate_default_options_golden.dart --collect-missing=<missing.json>` writes the inputs the golden lacks and the first committed key of each corpus source to check, `dart run bin/render_reference_default_options.dart --input=<missing.json> --output=<rendered.json>` (from `tool/release_compare`) renders them with the `v0.2.1` checkout after checking its version, its exports and its commit, and `dart run tool/generate_default_options_golden.dart --merge=<rendered.json>` adds the new keys, refusing when a check key renders differently from its committed entry.

### Upstream Release Checks (`--check`)

Query the GitHub REST API (`commonmark/commonmark-spec` and `github/cmark-gfm`, using `GH_TOKEN` or `GITHUB_TOKEN` Bearer auth when set) for newer releases relative to [`REFERENCE.md`](../REFERENCE.md):

```bash
dart run tool/sync_reference.dart --check
dart run tool/sync_reference.dart --check --json
```

With `--json`, `--check` emits a structured status object:

```json
{
  "hasUpdate": false,
  "pinnedCommonmark": "0.31.2",
  "latestCommonmark": "0.31.2",
  "pinnedGfm": "0.29.0.gfm.13",
  "latestGfm": "0.29.0.gfm.13",
  "commonmark": {
    "repository": "commonmark/commonmark-spec",
    "pinned": "0.31.2",
    "latest": "0.31.2",
    "upToDate": true
  },
  "cmarkGfm": {
    "repository": "github/cmark-gfm",
    "pinned": "0.29.0.gfm.13",
    "latest": "0.29.0.gfm.13",
    "upToDate": true
  }
}
```

### Scheduled Reference Monitor Workflow

`.github/workflows/reference-monitor.yml` runs `dart run tool/sync_reference.dart --check --json` weekly on Mondays (0 13 * * 1 UTC) and via manual workflow dispatch. When `hasUpdate` is true, it opens a deduplicated tracking issue titled `chore(reference): sync commonmark <latestCommonmark> / cmark-gfm <latestGfm>` if no open issue with that title already exists.

---

## 3. Refreshing Upstream Specification Fixtures

When adopting a newer CommonMark or `cmark-gfm` release, follow the deterministic workflow below (also documented in [`.agents/skills/sync-reference-commonmark/SKILL.md`](https://github.com/tkinnis/markdown_engine/blob/main/.agents/skills/sync-reference-commonmark/SKILL.md)):

```mermaid
flowchart LR
  Check["reference-monitor.yml / sync_reference.dart --check"] -->|"New Release"| Download["1. Download Spec Fixtures into corpus/spec/"]
  Download --> Hash["2. Compute SHA-256 Digests & Update REFERENCE.md"]
  Hash --> Regen["3. Refresh doc/COVERAGE.md, Baseline & Benchmarks"]
  Regen --> Gates["4. Run Full Workspace Quality Gates"]
```

### Step 1: Download Updated Fixtures & Compute Digests

Download the target release artifacts into `corpus/spec/` and compute their SHA-256 digests:

```bash
curl -fsSL https://spec.commonmark.org/<VERSION>/spec.json -o corpus/spec/commonmark_<VERSION>.json
curl -fsSL https://raw.githubusercontent.com/github/cmark-gfm/<TAG>/test/spec.txt -o corpus/spec/gfm_<VERSION>_spec.txt
curl -fsSL https://raw.githubusercontent.com/github/cmark-gfm/<TAG>/test/extensions.txt -o corpus/spec/gfm_<VERSION>_extensions.txt
shasum -a 256 corpus/spec/*
```

If fixture filenames or expected example counts changed, update the fixture list in `tool/sync_reference.dart` and loader paths in `tool/verify_spec.dart` accordingly.

### Step 2: Update `REFERENCE.md`

Record the new `commonmark` and `cmark-gfm` version pins, upstream URLs or tags, exact example counts, and lowercase 64-character SHA-256 digests in [`REFERENCE.md`](../REFERENCE.md).

### Step 3: Regenerate Coverage, Baseline & Multi-Suite Benchmarks

Regenerate [`doc/COVERAGE.md`](COVERAGE.md) and [`tool/benchmark_baseline.json`](https://github.com/tkinnis/markdown_engine/blob/main/tool/benchmark_baseline.json), then run the four head-to-head and profile benchmark suites on an idle host to update [`doc/BENCHMARKS.md`](BENCHMARKS.md):

> [!WARNING]
> Do **not** run `dart run tool/benchmark_suite.dart --update-docs`. That flag overwrites the entire multi-suite [`doc/BENCHMARKS.md`](BENCHMARKS.md) with standalone AOT-only output, erasing the Tier 1/Tier 2 scoreboards, `compare_parsers_aot.dart`, Flutter JIT and widget pumps, macOS `--profile` Impeller timings, and Mermaid isolate sections.

```bash
# 1. Regenerate doc/COVERAGE.md strictly
dart run tool/verify_spec.dart --strict --update-coverage

# 2. Refresh tool/benchmark_baseline.json and enforce CI regression checks
dart run tool/benchmark_suite.dart --update-baseline --check-regressions --json

# 3. Run canonical interleaved Native AOT comparison (compare_parsers_aot.dart)
(cd tool/compare && flutter pub get)
dart compile exe tool/compare/bin/compare_parsers_aot.dart -o /tmp/compare_parsers.exe
/tmp/compare_parsers.exe --json
rm -f /tmp/compare_parsers.exe

# 4. Run Flutter Test JIT parser and 800x600 widget benchmarks
(cd tool/compare && flutter test --no-pub test/compare_flutter_bench_test.dart)

# 5. Run Mermaid worker isolate benchmark (4 concurrent modes + sequential baselines)
(cd tool/compare && flutter test --no-pub test/mermaid_worker_bench_test.dart)

# 6. Run real macOS --profile Impeller frame-time benchmark
dart run tool/run_macos_profile_benchmark.dart --no-pub --timeout=180
```

Update [`doc/BENCHMARKS.md`](BENCHMARKS.md) with the verified outputs from those five runs, and if specification counts or benchmark numbers changed, update the summary tables in [`README.md`](../README.md) and [`packages/markdown_engine/README.md`](../packages/markdown_engine/README.md) so every document matches verbatim. Also preserve the `<IGNORE>` crash-regression note at the bottom of [`doc/COVERAGE.md`](COVERAGE.md) after `--update-coverage`.

### Step 4: Verify All Workspace Quality Gates

Run the complete workspace checklist before committing:

```bash
dart format --output=none --set-exit-if-changed packages tool studio
dart analyze --fatal-infos
(cd packages/markdown_engine && dart test && dart run example/main.dart && dart doc --dry-run)
(cd packages/markdown_engine_flutter && flutter test && dart doc --dry-run)
(cd packages/markdown_engine_flutter/example && flutter test)
(cd studio && flutter test)
dart run tool/check_versions.dart
dart run tool/check_api_diff.dart
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --strict
dart run tool/verify_spec.dart --github
dart run tool/benchmark_suite.dart --check-regressions
```

The query-API gates run on an idle host with nothing else running, not in CI: `tool/benchmark_new_api.dart` (AOT) holds `blockPathAtLine` and `lineOf` to 50 µs per call at p99, the first call on a fresh document version included; shuffled footnotes at F=5,000 to a median of 100 µs and a p99 of 150 µs per line class, and F=20,000 to at most 4.5x F=5,000; `renderedTextOf` over every top-level block to 0.6x a full parse, fresh and after an edit; find over rendered text to 1x a parse; and rendered `toPlainText` to 0.5x a parse. `tool/check_query_retention.dart` checks through the VM service that querying documents retains no heap beyond 1% (plus 4 bytes per CR on a CRLF source). Both exit 1 when a budget is missed.

```bash
dart compile exe tool/benchmark_new_api.dart -o build/benchmark_new_api
build/benchmark_new_api
dart run --enable-vm-service=0 --enable-asserts tool/check_query_retention.dart
```
