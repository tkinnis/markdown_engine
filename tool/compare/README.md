# `tool/compare` — Head-to-Head Comparison Benchmarks

`markdown_engine_compare` (`publish_to: none`) compares `markdown_engine` and `markdown_engine_flutter` with `package:markdown` 7.3.1, `flutter_md` 0.3.1 and `flutter_markdown_plus` 1.0.12 on the same fixtures (`lib/compare_fixtures.dart`). `doc/BENCHMARKS.md` holds the published figures.

## Suites

* `bin/compare_parsers_aot.dart`: interleaved Native AOT parser rows against `package:markdown`, plus adversarial inputs. `flutter_md` needs Flutter and cannot run in a pure-Dart AOT binary.
* `test/compare_flutter_bench_test.dart`: inside the `flutter test` JIT VM, the parser rows (small, medium and large parse, 50-chunk streaming) against `flutter_md` and `package:markdown`, the CommonMark parity spot checks, and the headless `800x600` widget rows B1-B4 against `flutter_md` and `flutter_markdown_plus`.
* `test/mermaid_worker_bench_test.dart`: the Mermaid worker isolate's persistent, burst-pool and one-shot measurements.

## Two regimes in the Flutter bench

`compare_flutter_bench_test.dart` measures every compared row twice and prints both. Each measurement interleaves the participants round-robin, rotating the order every round, so scheduling jitter and thermal drift reach every package alike, and runs the same operations on the same fixtures.

The **warmed (steady state)** figures, printed under the `Warmed (steady state)` headings at the end of the run, are the comparison bar. Each row first runs a long warm-up, the same number of interleaved rounds for every participant, so that every participant's code has reached its optimized JIT tier; steady-state JIT code stands in for a release AOT build, which has no warm-up. Each heading and parser row states its warm-up and timed rounds.

The **cold** figures, printed first under the plain headings, run a short warm-up (2 widget rounds, 5 to 8 parser rounds) and show JIT warm-up: how fast each package is in the first moments of a debug or JIT process, before the VM has optimized it. They are kept for information and are not the comparison bar; a package whose code takes longer to optimize reads slower here than at steady state.

The warm-up lengths come from a warm-up curve: each row run from a fresh isolate with every round timed, the median per bucket of rounds printed for every participant, and the count set where every participant's curve has flattened. A row measured later in the run starts warmer than the curve's fresh isolate, so the counts err on the long side. Re-derive them the same way when a fixture, an operation or a compared package version changes. The whole bench, both regimes, runs in under two minutes.

## Running

```sh
(cd tool/compare && flutter pub get)
(cd tool/compare && flutter test --no-pub test/compare_flutter_bench_test.dart --reporter expanded)
dart compile exe tool/compare/bin/compare_parsers_aot.dart -o /tmp/compare_parsers.exe && /tmp/compare_parsers.exe --json
```

Run a benchmark on an otherwise idle host, alone, never beside tests or builds, and compare medians across several runs.
