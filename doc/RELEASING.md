# Release Guide

`markdown_engine` and `markdown_engine_flutter` share strict **lockstep semantic versioning** (X.Y.Z or X.Y.Z-pre). Every release updates both packages together, passes every workspace quality gate, creates a matching `vX.Y.Z` tag, and publishes `markdown_engine` to pub.dev before `markdown_engine_flutter`.

---

## 1. Lockstep Versioning Contract

`tool/check_versions.dart` enforces synchronization across five publishable metadata locations and checks internal workspace constraints on every CI run and release tag:

* `packages/markdown_engine/pubspec.yaml`: `version: X.Y.Z`
* `packages/markdown_engine_flutter/pubspec.yaml`: `version: X.Y.Z`
* `packages/markdown_engine_flutter/pubspec.yaml`: `dependencies.markdown_engine: ^X.Y.Z`
* `packages/markdown_engine/CHANGELOG.md`: top heading `## X.Y.Z`
* `packages/markdown_engine_flutter/CHANGELOG.md`: top heading `## X.Y.Z`
* Root, Studio, and example pubspecs: internal `markdown_engine` and `markdown_engine_flutter` dependencies pinned to `any`

This keeps every `markdown_engine_flutter` release bound to the matching `^X.Y.Z` release of `markdown_engine` without skew. [`REFERENCE.md`](../REFERENCE.md), package READMEs, and `publish_to: none` workspace pubspecs avoid duplicating release version numbers.

---

## 2. Pre-Release Checklist

### Step 1: Bump Lockstep Version Metadata

1. Update the lockstep `version:` field in both package pubspecs to `X.Y.Z`.
2. Update `markdown_engine: ^X.Y.Z` in `packages/markdown_engine_flutter/pubspec.yaml` (keeping `any` in the root, Studio, and example pubspecs).
3. Prepend a matching release section to [`packages/markdown_engine/CHANGELOG.md`](../packages/markdown_engine/CHANGELOG.md) and [`packages/markdown_engine_flutter/CHANGELOG.md`](../packages/markdown_engine_flutter/CHANGELOG.md) summarizing user-visible changes.
4. Run `flutter pub get` at the repository root to refresh workspace resolution.

### Step 2: Run All Verification Gates

Execute the full workspace verification suite from the repository root and confirm zero errors, warnings, or info diagnostics. The first line resolves `tool/release_compare`, a package of its own, so that format and analyze can read it:

```bash
(cd tool/release_compare && flutter pub get)
dart format --output=none --set-exit-if-changed packages tool studio
dart analyze --fatal-infos
(cd packages/markdown_engine && dart test && dart run example/main.dart && dart doc --dry-run)
(cd packages/markdown_engine && MARKDOWN_ENGINE_RELEASE_GATE=1 dart test test/differences_registry_test.dart)
(cd packages/markdown_engine_flutter && flutter test && dart doc --dry-run)
(cd packages/markdown_engine_flutter/example && flutter test)
(cd studio && flutter test)
dart run tool/check_versions.dart
dart run tool/check_versions.dart --tag "vX.Y.Z"
dart run tool/check_api_diff.dart
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --strict
dart run tool/verify_spec.dart --github
dart run tool/benchmark_suite.dart --check-regressions
(cd tool/release_compare && flutter pub get && flutter test)
dart run tool/release_compare.dart --purpose release --build-only
dart run tool/release_compare.dart --purpose release --wait-for-idle=30m
```

`MARKDOWN_ENGINE_RELEASE_GATE=1` makes the differences test fail while any GitHub corpus fixture still names a step that is to fix it (`fixedBy`) instead of a row of the manual's differences table.

The query-API gates run on an idle host with nothing else running, not in CI: `tool/benchmark_new_api.dart` (AOT) holds `blockPathAtLine` and `lineOf` to 50 µs per call at p99, the first call on a fresh document version included; shuffled footnotes at F=5,000 to a median of 100 µs and a p99 of 150 µs per line class, and F=20,000 to at most 4.5x F=5,000; `renderedTextOf` over every top-level block to 0.8x a full parse, fresh and after an edit; find over rendered text to 1x a parse; and rendered `toPlainText` to 0.65x a parse. `tool/check_query_retention.dart` checks through the VM service that querying documents retains no heap beyond 1% (plus 4 bytes per CR on a CRLF source). Both exit 1 when a budget is missed.

```bash
mkdir -p build
dart compile exe tool/benchmark_new_api.dart -o build/benchmark_new_api
build/benchmark_new_api
dart run --enable-vm-service=0 --enable-asserts tool/check_query_retention.dart
```

Run `dart run tool/release_compare.dart --purpose release --build-only` first: it stages the `v0.2.1` reference and the head, checks that each compiles the shared workload sources against its own packages and loads the Flutter test entry, and exits `0` with nothing timed, or `2` naming the side and the compiler's errors. A timed run makes the same check before it is admitted, after the ledger check and before the idle pre-flight: a side that does not build exits `2` without waiting for an idle host and without a ledger line, so it does not count as an attempt. Then run `dart run tool/release_compare.dart --purpose release --wait-for-idle=30m` on an idle local host against the `v0.2.1` reference checkout. Tag only on a PASS, or on LISTED rows the owner has accepted; BLOCK and REVIEW stop the release. The verdict covers only workloads both sides compile: workloads that exercise API `0.2.1` lacks (the container-item virtualisation rows and the counted GitHub-preset rows) are candidate-only, and the report lists them as not compared. Card runs against a wave base that has the GitHub presets gate those rows on H/B work.

### Step 3: Validate `pub publish --dry-run`

Run dry-run publishing validation for both publishable packages:

```bash
(cd packages/markdown_engine && dart pub publish --dry-run)
(cd packages/markdown_engine_flutter && flutter pub publish --dry-run)
```

Confirm both packages pass with zero errors or warnings across package metadata, `.pubignore` exclusions, examples, and license files. On package PRs and release tags, `.github/workflows/ci.yml` enforces the matching dry-run publish and `dart doc --dry-run` checks.

---

## 3. Tagging & Publishing Order

Because `markdown_engine_flutter` depends on `markdown_engine: ^X.Y.Z`, **`markdown_engine` MUST be published to pub.dev before `markdown_engine_flutter`**.

### Step 1: Commit & Tag `vX.Y.Z`

1. Commit release metadata changes using Conventional Commits (for example `chore(release): prepare vX.Y.Z`), push `main` and wait for CI to pass on it. A push runs only the checks its files call for, so when the last push left some out, start a full run with `gh workflow run ci.yml --ref main` and wait for that one. A tag is pushed once.
2. Create an annotated git tag matching the lockstep version and verify it locally:

```bash
git tag -a "vX.Y.Z" -m "Release vX.Y.Z"
dart run tool/check_versions.dart --tag "vX.Y.Z"
```

3. Push the tag `vX.Y.Z` by name so `.github/workflows/ci.yml` runs the full CI suite against `--tag vX.Y.Z`.

### Step 2: Publish `packages/markdown_engine` First

Once CI passes on the tagged commit, publish the pure-Dart core package first:

```bash
(cd packages/markdown_engine && dart pub publish)
```

Confirm `markdown_engine` version `X.Y.Z` is resolved and listed on pub.dev before continuing to Step 3.

### Step 3: Publish `packages/markdown_engine_flutter` Second

After `markdown_engine` `X.Y.Z` is live on pub.dev, re-run `flutter pub publish --dry-run` inside `packages/markdown_engine_flutter` and publish:

```bash
(cd packages/markdown_engine_flutter && flutter pub publish --dry-run)
(cd packages/markdown_engine_flutter && flutter pub publish)
```

---

## 4. Post-Release Verification

* Confirm both package pages on pub.dev display matching `X.Y.Z` versions, complete READMEs, generated API documentation, and MIT license metadata.
* Verify the Docsify portal built by `.github/workflows/pages.yml` renders updated changelogs, [`doc/COVERAGE.md`](COVERAGE.md), and [`doc/BENCHMARKS.md`](BENCHMARKS.md).
