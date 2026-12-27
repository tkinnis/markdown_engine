import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import 'src/benchmark_gate.dart';
import 'src/benchmark_workloads.dart';
import 'src/cli_args.dart';
import 'src/github_corpus.dart' show defaultGithubManifestPath;

const String _baselinePath = 'tool/benchmark_baseline.json';
const String _docsPath = 'doc/BENCHMARKS.md';
const String _showcasePath = 'doc/SHOWCASE.md';

/// Single owner of the `resolveHtml` preset benchmark rows `(idPrefix, options)`.
const List<(String, MarkdownOptions)> _resolveHtmlBenchPresets =
    <(String, MarkdownOptions)>[
      ('github', MarkdownOptions.github()),
      ('github_comment', MarkdownOptions.githubComment()),
    ];

/// Per-row median (`p50`) latency ceilings in microseconds for each preset in
/// [_resolveHtmlBenchPresets], keyed by the row id after `<idPrefix>_`.
const Map<String, double> _resolveHtmlPresetRowCeilingsUs = <String, double>{
  // HTML-heavy README under resolveHtml: 1.5x html_heavy_readme_parse_and_html
  // (50 ms) for the same ~19 KB document with HTML5 resolution + sanitization.
  'html_heavy_readme_parse_and_html': 75000.0,
  // doc/SHOWCASE.md as it stands when the suite runs (every construct):
  // 1.0x html_heavy_readme_parse_and_html (50 ms).
  'showcase_parse_and_html': 50000.0,
  // Medium README (~25 KB) wrapped or prefixed with HTML under resolveHtml:
  // 2.0x medium_doc_parse_and_html (30 ms) for HTML container/open-tag passes.
  'div_wrapped_readme_parse_and_html': 60000.0,
  'unclosed_cell_list_parse_and_html': 60000.0,
  'stray_bold_block_parse_and_html': 60000.0,
  // 200-chunk stream + finish of stray-<b> README (~25 KB vs ~2.1 KB in
  // streaming_llm_50_chunks_per_chunk): 12x 5.0 ms = 60.0 ms per chunk.
  'stray_bold_block_stream_200_chunks': 60000.0,
  // Mid-document incremental edit in the 1,000-paragraph <div> (~104 KB,
  // ~0.62x the ~169 KB document incremental_single_paragraph_edit edits, with
  // the HTML container to track): 1.0x incremental_single_paragraph_edit
  // (25 ms).
  'div_paragraphs_mid_edit_incremental': 25000.0,
};

/// Generous per-workload median (p50) latency ceilings in microseconds designed
/// to catch catastrophic O(N^2) regressions without flaking on shared CI VMs.
final Map<String, double>
_sanityCeilingsUs = Map<String, double>.unmodifiable(<String, double>{
  'small_doc_parse_and_html': 2000.0, // 2.0 ms for ~1 KB parse + HTML
  'medium_doc_parse_and_html': 30000.0, // 30.0 ms for ~25 KB parse + HTML
  'html_heavy_readme_parse_and_html':
      50000.0, // 50.0 ms for ~19 KB HTML-heavy README
  'large_doc_5000_lines_parse': 200000.0, // 200.0 ms for ~5,000-line parse
  'k56_5000_lines_parse': 250000.0, // 250.0 ms for K56 ~5,000-line parse
  'guide_550kb_parse': 600000.0, // 600.0 ms for ~550 KB guide parse
  'incremental_plan_routing': 5000.0, // 5.0 ms zero-parse plan()
  'incremental_single_paragraph_edit': 25000.0, // 25.0 ms incremental edit
  'incremental_top_paragraph_edit': 25000.0, // 25.0 ms top edit & suffix shift
  'incremental_footnote_doc_edit': 25000.0, // 25.0 ms footnote incremental edit
  'incremental_metadata_edit': 25000.0, // 25.0 ms metadata incremental edit
  'suffix_identity_after_edit': 35000.0, // 35.0 ms top-of-doc edit on K56
  'streaming_llm_50_chunks_per_chunk': 5000.0, // 5.0 ms average per chunk
  for (final (String idPrefix, MarkdownOptions _) in _resolveHtmlBenchPresets)
    for (final String suffix in _resolveHtmlPresetRowCeilingsUs.keys)
      '${idPrefix}_$suffix': _resolveHtmlPresetRowCeilingsUs[suffix]!,
});

const double _minIncrementalReusedRatio = 0.90;
const double _minIncrementalSpeedup = 2.0;
const int _tinyWarmupSamples = 2;
const int _tinyMeasuredSamples = 3;

void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/benchmark_suite.dart '
      '[--update-docs] [--update-baseline] [--check-regressions] '
      '[--relative-tolerance=<0.15>] [--enforce-relative] '
      '[--relative-report-only] [--tolerance=<1.0>] '
      '[--min-incremental-speedup=<2.0>] [--tiny] [--no-aot] [--json]\n'
      '\n'
      '--tolerance multiplies every sanity ceiling, and '
      '--min-incremental-speedup sets the\n'
      'least speedup of an incremental edit over a full parse. A run whose '
      'timings are not\n'
      'comparable with the ceilings, such as --tiny --no-aot, sets both.',
    );
    return;
  }

  if (args.contains('--aot-worker') || args.contains('--no-aot')) {
    exitCode = _runBenchmarksEntry(args);
    return;
  }

  exitCode = _compileAndRunAot(args);
}

int _compileAndRunAot(List<String> args) {
  final Directory tempDir = Directory.systemTemp.createTempSync(
    'markdown_engine_bench_',
  );
  final String exePath = '${tempDir.path}/benchmark_suite.exe';
  try {
    final ProcessResult compileResult = Process.runSync('dart', <String>[
      'compile',
      'exe',
      'tool/benchmark_suite.dart',
      '-o',
      exePath,
    ]);
    if (compileResult.exitCode != 0) {
      stderr.writeln('ERROR: Failed to AOT-compile tool/benchmark_suite.dart.');
      if ((compileResult.stdout as String).isNotEmpty) {
        stderr.writeln(compileResult.stdout);
      }
      if ((compileResult.stderr as String).isNotEmpty) {
        stderr.writeln(compileResult.stderr);
      }
      return compileResult.exitCode == 0 ? 1 : compileResult.exitCode;
    }

    final ProcessResult runResult = Process.runSync(exePath, <String>[
      '--aot-worker',
      ...args,
    ]);
    if ((runResult.stdout as String).isNotEmpty) {
      stdout.write(runResult.stdout);
    }
    if ((runResult.stderr as String).isNotEmpty) {
      stderr.write(runResult.stderr);
    }
    return runResult.exitCode;
  } finally {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

int _runBenchmarksEntry(List<String> args) {
  final bool updateDocs = args.contains('--update-docs');
  final bool updateBaseline = args.contains('--update-baseline');
  final bool checkRegressions = args.contains('--check-regressions');
  final bool jsonOutput = args.contains('--json');
  final bool isAot = args.contains('--aot-worker');
  final bool tiny = args.contains('--tiny');
  final double? toleranceOverride = parseDoubleFlag(args, 'tolerance');
  final double minIncrementalSpeedup =
      parseDoubleFlag(args, 'min-incremental-speedup') ??
      _minIncrementalSpeedup;
  final double relativeTolerance =
      parseDoubleFlag(args, 'relative-tolerance') ??
      defaultRelativeBenchmarkTolerance;
  final bool enforceRelative = args.contains('--enforce-relative');
  final bool forceRelativeReportOnly = args.contains('--relative-report-only');
  final String baselinePath =
      parseStringFlag(args, 'baseline') ?? _baselinePath;

  final _HardwareInfo hardware = _collectHardwareInfo(isAot: isAot);
  final _SuiteRun suite = _executeSuite(tiny: tiny);

  if (updateBaseline) {
    final Map<String, Object?> payload = _buildJsonPayload(
      hardware: hardware,
      suite: suite,
      checks: null,
      relativeReport: null,
      passed: null,
    );
    File(baselinePath).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
    );
    if (!jsonOutput) {
      stdout.writeln('Updated $baselinePath.');
    }
  }

  if (updateDocs) {
    final String markdown = _renderBenchmarksMarkdown(
      hardware: hardware,
      suite: suite,
    );
    File(_docsPath).writeAsStringSync(markdown);
    if (!jsonOutput) {
      stdout.writeln('Updated $_docsPath.');
    }
  }

  bool passed = true;
  final List<_RegressionCheck> checks = <_RegressionCheck>[];
  RelativeBenchmarkGateReport? relativeReport;
  if (checkRegressions) {
    final double multiplier = toleranceOverride ?? 1.0;
    for (final BenchmarkResult result in suite.results) {
      final double ceilingUs =
          (_sanityCeilingsUs[result.id] ?? result.medianUs * 5.0) * multiplier;
      final bool ok = result.medianUs <= ceilingUs;
      if (!ok) {
        passed = false;
      }
      checks.add(
        _RegressionCheck(
          id: result.id,
          metric: 'medianUs',
          measured: result.medianUs,
          threshold: ceilingUs,
          comparator: '<=',
          unit: 'us',
          passed: ok,
        ),
      );
    }

    final bool reuseOk =
        suite.incremental.reusedRatio >= _minIncrementalReusedRatio;
    if (!reuseOk) {
      passed = false;
    }
    checks.add(
      _RegressionCheck(
        id: 'incremental_reused_block_ratio',
        metric: 'reusedRatio',
        measured: _round4(suite.incremental.reusedRatio),
        threshold: _minIncrementalReusedRatio,
        comparator: '>=',
        unit: 'ratio',
        passed: reuseOk,
      ),
    );

    final bool speedupOk =
        suite.incremental.speedupFactor >= minIncrementalSpeedup;
    if (!speedupOk) {
      passed = false;
    }
    checks.add(
      _RegressionCheck(
        id: 'incremental_vs_full_speedup',
        metric: 'speedupFactor',
        measured: _round2(suite.incremental.speedupFactor),
        threshold: minIncrementalSpeedup,
        comparator: '>=',
        unit: 'x',
        passed: speedupOk,
      ),
    );

    final bool settledOk = suite.streaming.settledBlocksBeforeFinish > 0;
    if (!settledOk) {
      passed = false;
    }
    checks.add(
      _RegressionCheck(
        id: 'streaming_settled_blocks',
        metric: 'settledBlocksBeforeFinish',
        measured: suite.streaming.settledBlocksBeforeFinish.toDouble(),
        threshold: 1.0,
        comparator: '>=',
        unit: 'blocks',
        passed: settledOk,
      ),
    );

    final bool suffixIdOk = suite.suffixIdentity.preservedIdRatio >= 0.95;
    if (!suffixIdOk) {
      passed = false;
    }
    checks.add(
      _RegressionCheck(
        id: 'suffix_identity_preserved_ids',
        metric: 'preservedIdRatio',
        measured: _round4(suite.suffixIdentity.preservedIdRatio),
        threshold: 0.95,
        comparator: '>=',
        unit: 'ratio',
        passed: suffixIdOk,
      ),
    );

    final File baselineFile = File(baselinePath);
    if (baselineFile.existsSync()) {
      final Object? rawBaseline = jsonDecode(baselineFile.readAsStringSync());
      if (rawBaseline is Map<String, Object?>) {
        relativeReport = evaluateRelativeBaselineChecks(
          measuredMediansUs: <String, double>{
            for (final BenchmarkResult r in suite.results) r.id: r.medianUs,
          },
          baselineJson: rawBaseline,
          currentCpuBrand: hardware.cpuBrand,
          currentArch: hardware.arch,
          currentOs: hardware.os,
          currentExecutionMode: hardware.executionMode,
          currentHostIsIdle: hardware.isIdle,
          currentLoadAvg1m: hardware.loadAvg1m,
          environment: Platform.environment,
          tolerance: relativeTolerance,
          enforceRelative: enforceRelative,
          forceReportOnly: forceRelativeReportOnly,
        );
        if (!relativeReport.passed) {
          passed = false;
        }
      }
    }
  }

  if (jsonOutput) {
    final Map<String, Object?> payload = _buildJsonPayload(
      hardware: hardware,
      suite: suite,
      checks: checkRegressions ? checks : null,
      relativeReport: relativeReport,
      passed: checkRegressions ? passed : null,
    );
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(payload));
  } else {
    stdout.writeln(
      'markdown_engine benchmarks (${hardware.executionMode}, '
      '${hardware.cpuBrand}, ${hardware.os} ${hardware.arch}, '
      'Dart ${hardware.dartVersion}):',
    );
    for (final BenchmarkResult r in suite.results) {
      stdout.writeln(
        '  ${r.id}: median=${_fmtUs(r.medianUs)}, mean=${_fmtUs(r.meanUs)}, '
        'p95=${_fmtUs(r.p95Us)}, throughput=${r.throughputMbPerSec.toStringAsFixed(2)} MB/s '
        '(${_fmtBytes(r.payloadBytes)}, ${r.samples}x${r.batchIterations})',
      );
    }
    stdout.writeln(
      '  incremental telemetry: '
      'speedup=${suite.incremental.speedupFactor.toStringAsFixed(2)}x vs full parse, '
      'reused=${suite.incremental.reusedBlocks}/${suite.incremental.totalBlocks} '
      '(${(suite.incremental.reusedRatio * 100.0).toStringAsFixed(1)}%), '
      'reparsed=${suite.incremental.reparsedBlocks}',
    );
    stdout.writeln(
      '  suffix identity telemetry: '
      'preservedIds=${suite.suffixIdentity.preservedBlockIds}/${suite.suffixIdentity.suffixBlocks} '
      '(${(suite.suffixIdentity.preservedIdRatio * 100.0).toStringAsFixed(1)}%), '
      'identicalInstances=${suite.suffixIdentity.identicalInstances}/${suite.suffixIdentity.suffixBlocks}',
    );
    stdout.writeln(
      '  streaming telemetry: ${suite.streaming.chunkCount} chunks, '
      'total=${_fmtUs(suite.streaming.totalSessionMedianUs)}, '
      'per-chunk median=${_fmtUs(suite.streaming.perChunkMedianUs)}, '
      'settled before finish=${suite.streaming.settledBlocksBeforeFinish}/${suite.streaming.finalBlockCount} blocks',
    );
    if (checkRegressions) {
      for (final _RegressionCheck c in checks) {
        final String status = c.passed ? 'PASS' : 'FAIL';
        final String measuredStr = c.unit == 'us'
            ? _fmtUs(c.measured)
            : '${c.measured} ${c.unit}';
        final String thresholdStr = c.unit == 'us'
            ? _fmtUs(c.threshold)
            : '${c.threshold} ${c.unit}';
        stdout.writeln(
          '  [$status] ${c.id}: $measuredStr ${c.comparator} $thresholdStr',
        );
      }
      if (relativeReport != null) {
        final String loadSuffix = relativeReport.loadAvg1m != null
            ? ', load1m=${relativeReport.loadAvg1m!.toStringAsFixed(2)}'
            : '';
        final String modeLabel = relativeReport.reportOnly
            ? 'report-only$loadSuffix'
            : 'enforced$loadSuffix';
        stdout.writeln(
          '  relative baseline checks (+${(relativeReport.tolerance * 100.0).toStringAsFixed(0)}%, $modeLabel):',
        );
        for (final RelativeBenchmarkCheck rc in relativeReport.checks) {
          final String status = rc.withinTolerance
              ? 'PASS'
              : (rc.reportOnly ? 'WARN' : 'FAIL');
          final String pct =
              '${rc.deltaRatio >= 0 ? '+' : ''}${(rc.deltaRatio * 100.0).toStringAsFixed(1)}%';
          stdout.writeln(
            '    [$status] ${rc.id}: ${_fmtUs(rc.measuredMedianUs)} vs '
            '${_fmtUs(rc.baselineMedianUs)} ($pct, limit ${_fmtUs(rc.maxAllowedMedianUs)})',
          );
        }
        if (relativeReport.unbaselinedIds.isNotEmpty) {
          final String unbStatus = relativeReport.reportOnly ? 'WARN' : 'FAIL';
          stdout.writeln(
            '    [$unbStatus] unbaselined workloads: '
            '${relativeReport.unbaselinedIds.join(', ')}',
          );
        }
      }
    }
  }

  return passed ? 0 : 1;
}

Map<String, Object?> _buildJsonPayload({
  required _HardwareInfo hardware,
  required _SuiteRun suite,
  required List<_RegressionCheck>? checks,
  required RelativeBenchmarkGateReport? relativeReport,
  required bool? passed,
}) {
  return <String, Object?>{
    'schemaVersion': 2,
    'processMaxRssMb': _round2(ProcessInfo.maxRss / (1024.0 * 1024.0)),
    'hardware': hardware.toJson(),
    'benchmarks': suite.results.map((BenchmarkResult r) => r.toJson()).toList(),
    'incremental': suite.incremental.toJson(),
    'suffixIdentity': suite.suffixIdentity.toJson(),
    'streaming': suite.streaming.toJson(),
    if (checks != null)
      'regressionChecks': checks
          .map((_RegressionCheck c) => c.toJson())
          .toList(),
    if (relativeReport != null) 'relativeBaseline': relativeReport.toJson(),
    'passed': ?passed,
  };
}

/// Prepared metadata and single-iteration operation produced by a
/// [BenchmarkWorkload.buildFixture] callback immediately before execution.
final class PreparedBenchmarkWorkload {
  /// Creates a [PreparedBenchmarkWorkload].
  const PreparedBenchmarkWorkload({
    required this.description,
    required this.payloadBytes,
    required this.lineCount,
    required this.operation,
    this.unitDivisor = 1,
    this.throughputBytesPerUnit,
  });

  /// Human-readable workload description recorded in JSON output.
  final String description;

  /// UTF-8 byte length of the benchmarked input payload.
  final int payloadBytes;

  /// 1-based line count of the benchmarked input payload.
  final int lineCount;

  /// Single timed iteration body; returns an integer folded into the dead-code
  /// elimination sink.
  final int Function() operation;

  /// Per-operation sub-unit divisor (for example `50` chunks per stream pass).
  final int unitDivisor;

  /// Optional effective byte count per sub-unit used for throughput math.
  final double? throughputBytesPerUnit;
}

/// Isolated benchmark workload whose [buildFixture] constructs the workload's
/// fixture immediately before warmup and timed sampling and lets it go out of
/// scope as soon as the workload completes.
final class BenchmarkWorkload {
  /// Creates a [BenchmarkWorkload].
  const BenchmarkWorkload({
    required this.id,
    required this.label,
    required this.warmupSamples,
    required this.samples,
    required this.batchIterations,
    required this.buildFixture,
  });

  /// Stable workload identifier matched against `tool/benchmark_baseline.json`.
  final String id;

  /// Short human-readable chart label.
  final String label;

  /// Unmeasured warmup sample batches executed before timed sampling.
  final int warmupSamples;

  /// Number of timed samples collected to compute `p50`, `p95`, and `mean`.
  final int samples;

  /// Consecutive calls to [PreparedBenchmarkWorkload.operation] per sample.
  final int batchIterations;

  /// Builds this workload's fixture and returns its prepared timed operation
  /// immediately before execution.
  final PreparedBenchmarkWorkload Function() buildFixture;
}

/// Executes [workloads] sequentially in isolated per-workload scopes so that
/// each workload's fixture is built immediately before it runs and goes out of
/// scope before the next workload begins.
List<BenchmarkResult> runBenchmarkWorkloads(List<BenchmarkWorkload> workloads) {
  final List<BenchmarkResult> results = <BenchmarkResult>[];
  int sink = 0;
  for (final BenchmarkWorkload workload in workloads) {
    final (BenchmarkResult result, int workloadSink) = _runIsolatedWorkload(
      workload,
    );
    sink ^= workloadSink;
    results.add(result);
  }
  // Prevent compiler dead-code elimination of the sink accumulator.
  if (sink == -1) {
    stderr.writeln('unreachable sink guard: $sink');
  }
  return results;
}

@pragma('vm:never-inline')
(BenchmarkResult, int) _runIsolatedWorkload(BenchmarkWorkload workload) {
  final PreparedBenchmarkWorkload prepared = workload.buildFixture();
  return _measurePrepared(workload: workload, prepared: prepared);
}

/// Per-workload median (`p50`) sanity ceilings in microseconds checked by
/// `--check-regressions`.
Map<String, double> get benchmarkSanityCeilingsUs => _sanityCeilingsUs;

/// Builds the suite's isolated [BenchmarkWorkload] descriptors without
/// constructing any workload fixtures upfront.
List<BenchmarkWorkload> buildSuiteWorkloads({bool tiny = false}) {
  return _buildSuiteWorkloads(tiny: tiny);
}

_SuiteRun _executeSuite({bool tiny = false}) {
  _IncrementalFixtureStats? incrementalStats;
  SuffixIdentityTelemetry? suffixTelemetry;
  _StreamingFixtureStats? streamingStats;

  final List<BenchmarkWorkload> workloads = _buildSuiteWorkloads(
    tiny: tiny,
    onIncrementalStats: (_IncrementalFixtureStats stats) {
      incrementalStats = stats;
    },
    onSuffixTelemetry: (SuffixIdentityTelemetry telemetry) {
      suffixTelemetry = telemetry;
    },
    onStreamingStats: (_StreamingFixtureStats stats) {
      streamingStats = stats;
    },
  );

  final List<BenchmarkResult> results = runBenchmarkWorkloads(workloads);
  final BenchmarkResult largeResult = _resultById(
    results,
    'large_doc_5000_lines_parse',
  );
  final BenchmarkResult incrementalResult = _resultById(
    results,
    'incremental_single_paragraph_edit',
  );
  final BenchmarkResult streamingResult = _resultById(
    results,
    'streaming_llm_50_chunks_per_chunk',
  );

  final _IncrementalFixtureStats incStats = incrementalStats!;
  final SuffixIdentityTelemetry verifiedSuffixTelemetry = suffixTelemetry!;
  final _StreamingFixtureStats streamStats = streamingStats!;

  final double speedupFactor = incrementalResult.medianUs > 0
      ? largeResult.medianUs / incrementalResult.medianUs
      : 0.0;
  final double reusedRatio = incStats.totalBlocks > 0
      ? incStats.reusedBlocks / incStats.totalBlocks
      : 0.0;

  final _IncrementalTelemetry incrementalTelemetry = _IncrementalTelemetry(
    fullParseMedianUs: largeResult.medianUs,
    incrementalMedianUs: incrementalResult.medianUs,
    speedupFactor: _round2(speedupFactor),
    totalBlocks: incStats.totalBlocks,
    reusedBlocks: incStats.reusedBlocks,
    reparsedBlocks: incStats.reparsedBlocks,
    reusedRatio: reusedRatio,
    editedLineNumber: incStats.editedLineNumber,
  );

  final _StreamingTelemetry streamingTelemetry = _StreamingTelemetry(
    chunkCount: streamStats.chunkCount,
    totalPayloadBytes: streamStats.totalPayloadBytes,
    perChunkMedianUs: streamingResult.medianUs,
    perChunkMeanUs: streamingResult.meanUs,
    totalSessionMedianUs: _round2(
      streamingResult.medianUs * streamStats.chunkCount,
    ),
    totalSessionMeanUs: _round2(
      streamingResult.meanUs * streamStats.chunkCount,
    ),
    settledBlocksBeforeFinish: streamStats.settledBlocksBeforeFinish,
    finalBlockCount: streamStats.finalBlockCount,
  );

  return _SuiteRun(
    results: results,
    incremental: incrementalTelemetry,
    suffixIdentity: verifiedSuffixTelemetry,
    streaming: streamingTelemetry,
  );
}

BenchmarkResult _resultById(List<BenchmarkResult> results, String id) {
  return results.firstWhere((BenchmarkResult r) => r.id == id);
}

List<BenchmarkWorkload> _buildSuiteWorkloads({
  required bool tiny,
  void Function(_IncrementalFixtureStats stats)? onIncrementalStats,
  void Function(SuffixIdentityTelemetry telemetry)? onSuffixTelemetry,
  void Function(_StreamingFixtureStats stats)? onStreamingStats,
}) {
  const MarkdownOptions gfmOptions = MarkdownOptions.gfm();
  const MarkdownEngine engine = MarkdownEngine(defaultOptions: gfmOptions);
  const IncrementalMarkdownParser incrementalParser = IncrementalMarkdownParser(
    engine: engine,
  );

  const MarkdownEngine extendedEngine = MarkdownEngine();
  const IncrementalMarkdownParser extendedIncremental =
      IncrementalMarkdownParser(engine: extendedEngine);
  const MarkdownOptions guideOptions = MarkdownOptions(
    budgets: guide550KbBudgets,
  );

  return <BenchmarkWorkload>[
    // 1. Small document (~1 KB) full parse + toHtml().
    BenchmarkWorkload(
      id: 'small_doc_parse_and_html',
      label: 'Small doc (~1 KB) parse + toHtml',
      warmupSamples: tiny ? _tinyWarmupSamples : 5,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 400,
      buildFixture: () => _prepareSmallWorkload(engine),
    ),
    // 2. Medium document (~25 KB README) full parse + toHtml().
    BenchmarkWorkload(
      id: 'medium_doc_parse_and_html',
      label: 'Medium README (~25 KB) parse + toHtml',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 25,
      buildFixture: () => _prepareMediumWorkload(engine),
    ),
    // 3. HTML-heavy README (~19 KB) full parse + toHtml().
    BenchmarkWorkload(
      id: 'html_heavy_readme_parse_and_html',
      label: 'HTML-heavy README parse + toHtml',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 20,
      buildFixture: () => _prepareHtmlHeavyWorkload(extendedEngine),
    ),
    // 4. Large document (~5,000 lines / ~200 KB) full parse.
    BenchmarkWorkload(
      id: 'large_doc_5000_lines_parse',
      label: 'Large doc (5k lines) full parse',
      warmupSamples: tiny ? _tinyWarmupSamples : 3,
      samples: tiny ? _tinyMeasuredSamples : 21,
      batchIterations: tiny ? 1 : 4,
      buildFixture: () => _prepareLargeParseWorkload(engine),
    ),
    // 5. K56 5,000-line multi-feature document full parse.
    BenchmarkWorkload(
      id: 'k56_5000_lines_parse',
      label: 'K56 (5k lines) full parse',
      warmupSamples: tiny ? _tinyWarmupSamples : 3,
      samples: tiny ? _tinyMeasuredSamples : 21,
      batchIterations: tiny ? 1 : 4,
      buildFixture: () => _prepareK56ParseWorkload(extendedEngine),
    ),
    // 6. Guide-sized (~550 KB) document full parse.
    BenchmarkWorkload(
      id: 'guide_550kb_parse',
      label: 'Guide (~550 KB) full parse',
      warmupSamples: tiny ? _tinyWarmupSamples : 2,
      samples: tiny ? _tinyMeasuredSamples : 15,
      batchIterations: tiny ? 1 : 2,
      buildFixture: () =>
          _prepareGuide550KbWorkload(extendedEngine, guideOptions),
    ),
    // 7. Zero-parse plan() routing check on the 5,000-line document.
    BenchmarkWorkload(
      id: 'incremental_plan_routing',
      label: 'Incremental plan() routing',
      warmupSamples: tiny ? _tinyWarmupSamples : 5,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 400,
      buildFixture: () => _prepareIncrementalPlanWorkload(
        engine: engine,
        incrementalParser: incrementalParser,
      ),
    ),
    // 8. Incremental single-paragraph edit in the 5,000-line document.
    BenchmarkWorkload(
      id: 'incremental_single_paragraph_edit',
      label: 'Incremental 1-paragraph edit',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 25,
      buildFixture: () => _prepareIncrementalMidEditWorkload(
        engine: engine,
        incrementalParser: incrementalParser,
        onStats: onIncrementalStats,
      ),
    ),
    // 9. Incremental edit-at-top in the 5,000-line document (suffix shift + identity carry-over).
    BenchmarkWorkload(
      id: 'incremental_top_paragraph_edit',
      label: 'Incremental top-of-doc edit',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 25,
      buildFixture: () => _prepareIncrementalTopEditWorkload(
        engine: engine,
        incrementalParser: incrementalParser,
      ),
    ),
    // 10. Incremental edit in a 5,000-line document with footnotes (full
    // reparse with block IDs carried over).
    BenchmarkWorkload(
      id: 'incremental_footnote_doc_edit',
      label: 'Incremental footnote doc edit',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 25,
      buildFixture: () => _prepareIncrementalFootnoteWorkload(
        engine: engine,
        incrementalParser: incrementalParser,
      ),
    ),
    // 11. Incremental heading and remote-image metadata maintenance in a
    // 5,000-line document.
    BenchmarkWorkload(
      id: 'incremental_metadata_edit',
      label: 'Incremental metadata edit',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 25,
      buildFixture: () => _prepareIncrementalMetadataWorkload(
        engine: engine,
        incrementalParser: incrementalParser,
      ),
    ),
    // 12. Suffix identity after a top-of-document 1-character edit on K56.
    BenchmarkWorkload(
      id: 'suffix_identity_after_edit',
      label: 'Suffix identity edit (K56)',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 25,
      buildFixture: () => _prepareSuffixIdentityWorkload(
        extendedEngine: extendedEngine,
        extendedIncremental: extendedIncremental,
        onTelemetry: onSuffixTelemetry,
      ),
    ),
    // 13. Streaming LLM chunked append over 50 chunks (per-chunk tail latency).
    BenchmarkWorkload(
      id: 'streaming_llm_50_chunks_per_chunk',
      label: 'Streaming LLM (avg / 50 chunks)',
      warmupSamples: tiny ? _tinyWarmupSamples : 4,
      samples: tiny ? _tinyMeasuredSamples : 25,
      batchIterations: tiny ? 1 : 100,
      buildFixture: () => _prepareStreamingWorkload(
        engine: engine,
        gfmOptions: gfmOptions,
        onStats: onStreamingStats,
      ),
    ),
    // 14-27. resolveHtml preset rows (.github() and .githubComment()).
    ..._buildResolveHtmlPresetWorkloads(tiny: tiny),
  ];
}

List<BenchmarkWorkload> _buildResolveHtmlPresetWorkloads({required bool tiny}) {
  final List<BenchmarkWorkload> workloads = <BenchmarkWorkload>[];
  for (final (String idPrefix, MarkdownOptions presetOptions)
      in _resolveHtmlBenchPresets) {
    workloads.addAll(<BenchmarkWorkload>[
      BenchmarkWorkload(
        id: '${idPrefix}_html_heavy_readme_parse_and_html',
        label: '$idPrefix HTML-heavy README parse + toHtml',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 20,
        buildFixture: () => _preparePresetParseAndHtmlWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
          documentLabel: 'HTML-heavy README',
          buildDocument: buildHtmlHeavyReadmeDocument,
        ),
      ),
      BenchmarkWorkload(
        id: '${idPrefix}_showcase_parse_and_html',
        label: '$idPrefix SHOWCASE parse + toHtml',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 25,
        buildFixture: () => _preparePresetParseAndHtmlWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
          documentLabel: 'doc/SHOWCASE.md',
          buildDocument: _readShowcaseDocument,
        ),
      ),
      BenchmarkWorkload(
        id: '${idPrefix}_div_wrapped_readme_parse_and_html',
        label: '$idPrefix div-wrapped README parse + toHtml',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 25,
        buildFixture: () => _preparePresetParseAndHtmlWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
          documentLabel: '<div>-wrapped medium README',
          buildDocument: buildDivWrappedReadmeDocument,
        ),
      ),
      BenchmarkWorkload(
        id: '${idPrefix}_unclosed_cell_list_parse_and_html',
        label: '$idPrefix unclosed-td list README parse + toHtml',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 25,
        buildFixture: () => _preparePresetParseAndHtmlWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
          documentLabel: 'unclosed-<td> list item + medium README',
          buildDocument: buildUnclosedCellListDocument,
        ),
      ),
      BenchmarkWorkload(
        id: '${idPrefix}_stray_bold_block_parse_and_html',
        label: '$idPrefix stray-<b> README parse + toHtml',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 25,
        buildFixture: () => _preparePresetParseAndHtmlWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
          documentLabel: 'stray <b> HTML block + medium README',
          buildDocument: buildStrayBoldBlockDocument,
        ),
      ),
      BenchmarkWorkload(
        id: '${idPrefix}_stray_bold_block_stream_200_chunks',
        label: '$idPrefix stray-<b> stream (avg / 200 chunks)',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 2,
        buildFixture: () => _preparePresetStrayBoldStreamingWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
        ),
      ),
      BenchmarkWorkload(
        id: '${idPrefix}_div_paragraphs_mid_edit_incremental',
        label: '$idPrefix 1k-paragraph <div> mid edit',
        warmupSamples: tiny ? _tinyWarmupSamples : 4,
        samples: tiny ? _tinyMeasuredSamples : 25,
        batchIterations: tiny ? 1 : 25,
        buildFixture: () => _preparePresetDivParagraphsIncrementalWorkload(
          presetLabel: idPrefix,
          options: presetOptions,
        ),
      ),
    ]);
  }
  return workloads;
}

PreparedBenchmarkWorkload _prepareSmallWorkload(MarkdownEngine engine) {
  final String smallDoc = _buildSmallDocument();
  final int smallBytes = utf8.encode(smallDoc).length;
  final int lineCount = _countLines(smallDoc);
  return PreparedBenchmarkWorkload(
    description:
        'Full GFM parse and HTML serialization of a ${_fmtBytes(smallBytes)} '
        '($lineCount lines) technical Markdown snippet',
    payloadBytes: smallBytes,
    lineCount: lineCount,
    operation: () => engine.parse(smallDoc).toHtml().length,
  );
}

PreparedBenchmarkWorkload _prepareMediumWorkload(MarkdownEngine engine) {
  final String mediumDoc = buildMediumReadmeDocument();
  final int mediumBytes = utf8.encode(mediumDoc).length;
  final int lineCount = _countLines(mediumDoc);
  return PreparedBenchmarkWorkload(
    description:
        'Full GFM parse and HTML serialization of a ${_fmtBytes(mediumBytes)} '
        '($lineCount lines) README with tables, code, lists, and links',
    payloadBytes: mediumBytes,
    lineCount: lineCount,
    operation: () => engine.parse(mediumDoc).toHtml().length,
  );
}

PreparedBenchmarkWorkload _prepareHtmlHeavyWorkload(
  MarkdownEngine extendedEngine,
) {
  final String htmlHeavyDoc = buildHtmlHeavyReadmeDocument();
  final int htmlHeavyBytes = utf8.encode(htmlHeavyDoc).length;
  final int lineCount = _countLines(htmlHeavyDoc);
  return PreparedBenchmarkWorkload(
    description:
        'Extended parse and HTML serialization of a ${_fmtBytes(htmlHeavyBytes)} '
        '($lineCount lines) HTML-rich README (<picture>, <table>, <details>, <figure>)',
    payloadBytes: htmlHeavyBytes,
    lineCount: lineCount,
    operation: () => extendedEngine.parse(htmlHeavyDoc).toHtml().length,
  );
}

PreparedBenchmarkWorkload _prepareLargeParseWorkload(MarkdownEngine engine) {
  final _LargeFixture largeFixture = _buildLargeDocumentFixture();
  final String baseSource = largeFixture.baseSource;
  final int lineCount = largeFixture.lineCount;
  final int largeBytes = utf8.encode(baseSource).length;
  final int blockCount = engine.parse(baseSource).blocks.length;
  return PreparedBenchmarkWorkload(
    description:
        'Full GFM AST parse of a ${_fmtBytes(largeBytes)} '
        '($lineCount lines, $blockCount blocks) document',
    payloadBytes: largeBytes,
    lineCount: lineCount,
    operation: () => engine.parse(baseSource).blocks.length,
  );
}

PreparedBenchmarkWorkload _prepareK56ParseWorkload(
  MarkdownEngine extendedEngine,
) {
  final K56EditFixture k56Fixture = buildK56DocumentFixture();
  final String baseSource = k56Fixture.baseSource;
  final int lineCount = k56Fixture.lineCount;
  final int k56Bytes = utf8.encode(baseSource).length;
  final int blockCount = extendedEngine.parse(baseSource).blocks.length;
  return PreparedBenchmarkWorkload(
    description:
        'Extended AST parse of the K56 ${_fmtBytes(k56Bytes)} '
        '($lineCount lines, $blockCount blocks) document',
    payloadBytes: k56Bytes,
    lineCount: lineCount,
    operation: () => extendedEngine.parse(baseSource).blocks.length,
  );
}

PreparedBenchmarkWorkload _prepareGuide550KbWorkload(
  MarkdownEngine extendedEngine,
  MarkdownOptions guideOptions,
) {
  final String guide550KbDoc = buildGuide550KbDocument();
  final int guide550KbBytes = utf8.encode(guide550KbDoc).length;
  final int lineCount = _countLines(guide550KbDoc);
  return PreparedBenchmarkWorkload(
    description:
        'Extended AST parse of a ${_fmtBytes(guide550KbBytes)} '
        '($lineCount lines) user-guide document',
    payloadBytes: guide550KbBytes,
    lineCount: lineCount,
    operation: () => extendedEngine
        .parse(guide550KbDoc, options: guideOptions)
        .blocks
        .length,
  );
}

_IncrementalFixtureStats _verifyIncrementalMidEdit({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  required _LargeFixture fixture,
  required MarkdownDocument baseDoc,
}) {
  // Validate correctness outside timed loops and return scalar counts so
  // temporary verification ASTs do not stay live during timed iterations.
  final MarkdownTextEdit edit = fixture.edit;
  if (incrementalParser.plan(baseDoc, fixture.editedSource, edit: edit) !=
      MarkdownReparsePlan.incremental) {
    throw StateError(
      'Incremental plan() did not return incremental on large fixture.',
    );
  }
  final MarkdownDocument expectedEditedDoc = engine.parse(fixture.editedSource);
  final IncrementalParseResult verifiedInc = incrementalParser.parseIncremental(
    fixture.editedSource,
    previousDocument: baseDoc,
    edit: edit,
  );
  if (verifiedInc.document.toHtml() != expectedEditedDoc.toHtml()) {
    throw StateError(
      'Incremental parse HTML diverged from full parse HTML on large fixture.',
    );
  }
  if (verifiedInc.reusedBlockCount <= 0) {
    throw StateError('Incremental parse reused zero blocks on large fixture.');
  }
  return _IncrementalFixtureStats(
    totalBlocks: verifiedInc.document.blocks.length,
    reusedBlocks: verifiedInc.reusedBlockCount,
    reparsedBlocks: verifiedInc.reparsedBlockCount,
    editedLineNumber: fixture.editedLineNumber,
  );
}

PreparedBenchmarkWorkload _prepareIncrementalMidEditWorkload({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  void Function(_IncrementalFixtureStats stats)? onStats,
}) {
  final _LargeFixture largeFixture = _buildLargeDocumentFixture();
  final int largeBytes = utf8.encode(largeFixture.baseSource).length;
  final MarkdownDocument baseLargeDoc = engine.parse(largeFixture.baseSource);
  final _IncrementalFixtureStats stats = _verifyIncrementalMidEdit(
    engine: engine,
    incrementalParser: incrementalParser,
    fixture: largeFixture,
    baseDoc: baseLargeDoc,
  );
  onStats?.call(stats);
  final String editedSource = largeFixture.editedSource;
  final MarkdownTextEdit edit = largeFixture.edit;
  final int lineCount = largeFixture.lineCount;
  return PreparedBenchmarkWorkload(
    description:
        'Single-paragraph mid-document edit in the $lineCount-line '
        'document via IncrementalMarkdownParser '
        '(${stats.reusedBlocks}/${stats.totalBlocks} blocks reused)',
    payloadBytes: largeBytes,
    lineCount: lineCount,
    operation: () => incrementalParser
        .parseIncremental(
          editedSource,
          previousDocument: baseLargeDoc,
          edit: edit,
        )
        .reusedBlockCount,
  );
}

PreparedBenchmarkWorkload _prepareIncrementalPlanWorkload({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final _LargeFixture largeFixture = _buildLargeDocumentFixture();
  final int largeBytes = utf8.encode(largeFixture.baseSource).length;
  final MarkdownDocument baseLargeDoc = engine.parse(largeFixture.baseSource);
  final String editedSource = largeFixture.editedSource;
  final MarkdownTextEdit edit = largeFixture.edit;
  if (incrementalParser.plan(baseLargeDoc, editedSource, edit: edit) !=
      MarkdownReparsePlan.incremental) {
    throw StateError(
      'Incremental plan() did not return incremental on large fixture.',
    );
  }
  final int lineCount = largeFixture.lineCount;
  return PreparedBenchmarkWorkload(
    description:
        'Zero-parse IncrementalMarkdownParser.plan routing check on the '
        '$lineCount-line document with MarkdownTextEdit',
    payloadBytes: largeBytes,
    lineCount: lineCount,
    operation: () =>
        incrementalParser.plan(baseLargeDoc, editedSource, edit: edit).index,
  );
}

PreparedBenchmarkWorkload _prepareIncrementalFootnoteWorkload({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final _LargeFixture footnoteFixture = _buildLargeFootnoteDocumentFixture();
  final int footnoteBytes = utf8.encode(footnoteFixture.baseSource).length;
  final MarkdownDocument baseFootnoteDoc = engine.parse(
    footnoteFixture.baseSource,
  );
  final String editedSource = footnoteFixture.editedSource;
  final MarkdownTextEdit edit = footnoteFixture.edit;
  // Validate correctness outside timed loops; only the block count stays live.
  final int verifiedBlocks = () {
    final IncrementalParseResult verified = incrementalParser.parseIncremental(
      editedSource,
      previousDocument: baseFootnoteDoc,
      edit: edit,
    );
    if (verified.document.toHtml() != engine.parse(editedSource).toHtml()) {
      throw StateError(
        'Footnote incremental parse diverged from full parse HTML.',
      );
    }
    return verified.document.blocks.length;
  }();
  final int lineCount = footnoteFixture.lineCount;
  return PreparedBenchmarkWorkload(
    description:
        'Mid-document edit in a $lineCount-line footnote-bearing document '
        'via IncrementalMarkdownParser ($verifiedBlocks blocks)',
    payloadBytes: footnoteBytes,
    lineCount: lineCount,
    operation: () => incrementalParser
        .parseIncremental(
          editedSource,
          previousDocument: baseFootnoteDoc,
          edit: edit,
        )
        .document
        .blocks
        .length,
  );
}

PreparedBenchmarkWorkload _prepareIncrementalMetadataWorkload({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final _LargeFixture metadataFixture = _buildLargeMetadataDocumentFixture();
  final int metadataBytes = utf8.encode(metadataFixture.baseSource).length;
  final MarkdownDocument baseMetadataDoc = engine.parse(
    metadataFixture.baseSource,
  );
  baseMetadataDoc.outline;
  baseMetadataDoc.remoteImageAddresses;
  final String editedSource = metadataFixture.editedSource;
  final MarkdownTextEdit edit = metadataFixture.edit;
  if (incrementalParser.plan(baseMetadataDoc, editedSource, edit: edit) !=
      MarkdownReparsePlan.incremental) {
    throw StateError(
      'Incremental plan() did not return incremental on metadata fixture.',
    );
  }
  // Validate correctness outside timed loops; no verification AST stays live.
  () {
    final MarkdownDocument expected = engine.parse(editedSource);
    final IncrementalParseResult verified = incrementalParser.parseIncremental(
      editedSource,
      previousDocument: baseMetadataDoc,
      edit: edit,
    );
    if (verified.document.toHtml() != expected.toHtml() ||
        verified.document.outline.length != expected.outline.length ||
        verified.document.remoteImageAddresses.length !=
            expected.remoteImageAddresses.length) {
      throw StateError(
        'Metadata incremental parse diverged from full parse metadata.',
      );
    }
  }();
  final int lineCount = metadataFixture.lineCount;
  return PreparedBenchmarkWorkload(
    description:
        'Heading slug deduplication, outline, and remoteImageAddresses '
        'incremental maintenance in a $lineCount-line document',
    payloadBytes: metadataBytes,
    lineCount: lineCount,
    operation: () {
      final MarkdownDocument doc = incrementalParser
          .parseIncremental(
            editedSource,
            previousDocument: baseMetadataDoc,
            edit: edit,
          )
          .document;
      return doc.outline.length ^ doc.remoteImageAddresses.length;
    },
  );
}

(int, int) _verifyIncrementalTopEdit({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  required _LargeFixture fixture,
  required MarkdownDocument baseDoc,
}) {
  final MarkdownDocument expectedTopEditedDoc = engine.parse(
    fixture.editedSource,
  );
  final IncrementalParseResult verifiedTopInc = incrementalParser
      .parseIncremental(
        fixture.editedSource,
        previousDocument: baseDoc,
        editStartOffset: fixture.editStartOffset,
        editOldEndOffset: fixture.editOldEndOffset,
        editNewEndOffset: fixture.editNewEndOffset,
      );
  if (verifiedTopInc.document.toHtml() != expectedTopEditedDoc.toHtml()) {
    throw StateError(
      'Top-edit incremental parse HTML diverged from full parse HTML.',
    );
  }
  for (int i = 5; i < baseDoc.blocks.length; i++) {
    if (!identical(
      baseDoc.blocks[i].contentIdentity,
      verifiedTopInc.document.blocks[i].contentIdentity,
    )) {
      throw StateError(
        'Top-edit incremental suffix block $i lost contentIdentity.',
      );
    }
  }
  return (
    verifiedTopInc.reusedBlockCount,
    verifiedTopInc.document.blocks.length,
  );
}

PreparedBenchmarkWorkload _prepareIncrementalTopEditWorkload({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final _LargeFixture topEditFixture = _buildLargeDocumentFixture(
    targetSection: 1,
  );
  final int largeBytes = utf8.encode(topEditFixture.baseSource).length;
  final MarkdownDocument baseLargeDoc = engine.parse(topEditFixture.baseSource);
  final (int reusedBlocks, int totalBlocks) = _verifyIncrementalTopEdit(
    engine: engine,
    incrementalParser: incrementalParser,
    fixture: topEditFixture,
    baseDoc: baseLargeDoc,
  );
  final String editedSource = topEditFixture.editedSource;
  final int editStartOffset = topEditFixture.editStartOffset;
  final int editOldEndOffset = topEditFixture.editOldEndOffset;
  final int editNewEndOffset = topEditFixture.editNewEndOffset;
  final int lineCount = topEditFixture.lineCount;
  return PreparedBenchmarkWorkload(
    description:
        'Single-paragraph top-of-document edit in the $lineCount-line '
        'document shifting trailing blocks via shiftSpan with preserved contentIdentity '
        '($reusedBlocks/$totalBlocks blocks reused)',
    payloadBytes: largeBytes,
    lineCount: lineCount,
    operation: () => incrementalParser
        .parseIncremental(
          editedSource,
          previousDocument: baseLargeDoc,
          editStartOffset: editStartOffset,
          editOldEndOffset: editOldEndOffset,
          editNewEndOffset: editNewEndOffset,
        )
        .reusedBlockCount,
  );
}

SuffixIdentityTelemetry _verifySuffixIdentityEdit(
  MarkdownEngine extendedEngine,
  K56EditFixture k56Fixture,
) {
  final ({IncrementalParseResult result, SuffixIdentityTelemetry telemetry})
  verifiedSuffixEdit = measureSuffixIdentityEdit(k56Fixture);
  if (verifiedSuffixEdit.result.document.toHtml() !=
      extendedEngine.parse(k56Fixture.editedSource).toHtml()) {
    throw StateError(
      'Incremental K56 edit HTML diverged from full parse HTML.',
    );
  }
  return verifiedSuffixEdit.telemetry;
}

PreparedBenchmarkWorkload _prepareSuffixIdentityWorkload({
  required MarkdownEngine extendedEngine,
  required IncrementalMarkdownParser extendedIncremental,
  void Function(SuffixIdentityTelemetry telemetry)? onTelemetry,
}) {
  final K56EditFixture k56Fixture = buildK56DocumentFixture();
  final int k56Bytes = utf8.encode(k56Fixture.baseSource).length;
  final SuffixIdentityTelemetry telemetry = _verifySuffixIdentityEdit(
    extendedEngine,
    k56Fixture,
  );
  onTelemetry?.call(telemetry);
  final MarkdownDocument baseK56Doc = extendedEngine.parse(
    k56Fixture.baseSource,
  );
  final String editedSource = k56Fixture.editedSource;
  final int editStartOffset = k56Fixture.editStartOffset;
  final int editOldEndOffset = k56Fixture.editOldEndOffset;
  final int editNewEndOffset = k56Fixture.editNewEndOffset;
  final int lineCount = k56Fixture.lineCount;
  return PreparedBenchmarkWorkload(
    description:
        'Top-of-document 1-char edit in K56 ($lineCount lines) '
        'preserving ${telemetry.preservedBlockIds}/${telemetry.suffixBlocks} suffix blockIds',
    payloadBytes: k56Bytes,
    lineCount: lineCount,
    operation: () => extendedIncremental
        .parseIncremental(
          editedSource,
          previousDocument: baseK56Doc,
          editStartOffset: editStartOffset,
          editOldEndOffset: editOldEndOffset,
          editNewEndOffset: editNewEndOffset,
        )
        .reusedBlockCount,
  );
}

(int, int) _verifyStreamingFixture({
  required MarkdownEngine engine,
  required MarkdownOptions options,
  required _StreamingFixture streamingFixture,
}) {
  final StreamingMarkdownController verifyStream = StreamingMarkdownController(
    engine: engine,
    options: options,
  );
  for (final String chunk in streamingFixture.chunks) {
    verifyStream.append(chunk);
  }
  final int settledBeforeFinish = verifyStream.settledBlockCount;
  final MarkdownDocument finalStreamDoc = verifyStream.finish();
  final MarkdownDocument expectedStreamDoc = engine.parse(
    streamingFixture.fullSource,
  );
  if (finalStreamDoc.toHtml() != expectedStreamDoc.toHtml()) {
    throw StateError(
      'Streaming finish() HTML diverged from full parse HTML on '
      '${streamingFixture.chunks.length}-chunk fixture.',
    );
  }
  return (settledBeforeFinish, finalStreamDoc.blocks.length);
}

PreparedBenchmarkWorkload _prepareStreamingWorkload({
  required MarkdownEngine engine,
  required MarkdownOptions gfmOptions,
  void Function(_StreamingFixtureStats stats)? onStats,
}) {
  final _StreamingFixture streamingFixture = _buildStreamingFixture();
  final int streamBytes = utf8.encode(streamingFixture.fullSource).length;
  final int lineCount = _countLines(streamingFixture.fullSource);
  final (int settled, int finalBlocks) = _verifyStreamingFixture(
    engine: engine,
    options: gfmOptions,
    streamingFixture: streamingFixture,
  );
  final List<String> chunks = streamingFixture.chunks;
  final int chunkCount = chunks.length;
  onStats?.call(
    _StreamingFixtureStats(
      chunkCount: chunkCount,
      totalPayloadBytes: streamBytes,
      settledBlocksBeforeFinish: settled,
      finalBlockCount: finalBlocks,
    ),
  );
  final StreamingMarkdownController benchStream = StreamingMarkdownController(
    engine: engine,
    options: gfmOptions,
  );
  return PreparedBenchmarkWorkload(
    description:
        'Average per-chunk tail latency across $chunkCount streamed chunks '
        '(${_fmtBytes(streamBytes)} total, $settled settled blocks before finish)',
    payloadBytes: streamBytes,
    lineCount: lineCount,
    unitDivisor: chunkCount,
    throughputBytesPerUnit: streamBytes / chunkCount,
    operation: () {
      int acc = 0;
      benchStream.reset();
      for (final String chunk in chunks) {
        final MarkdownDocument doc = benchStream.append(chunk);
        acc ^= doc.blocks.length;
      }
      return acc;
    },
  );
}

/// The text of `doc/SHOWCASE.md` in the nearest directory, from the current
/// one upward, that holds it beside [defaultGithubManifestPath]: the
/// repository root whether the suite runs from there or from a package.
String _readShowcaseDocument() {
  Directory dir = Directory.current.absolute;
  while (true) {
    final File candidate = File('${dir.path}/$_showcasePath');
    if (candidate.existsSync() &&
        File('${dir.path}/$defaultGithubManifestPath').existsSync()) {
      return candidate.readAsStringSync();
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      break;
    }
    dir = parent;
  }
  throw StateError(
    'Unable to locate $_showcasePath from ${Directory.current.path}.',
  );
}

PreparedBenchmarkWorkload _preparePresetParseAndHtmlWorkload({
  required String presetLabel,
  required MarkdownOptions options,
  required String documentLabel,
  required String Function() buildDocument,
}) {
  final MarkdownEngine presetEngine = MarkdownEngine(defaultOptions: options);
  final String doc = buildDocument();
  final int docBytes = utf8.encode(doc).length;
  final int lineCount = _countLines(doc);
  return PreparedBenchmarkWorkload(
    description:
        '$presetLabel resolveHtml parse and HTML serialization of '
        '$documentLabel (${_fmtBytes(docBytes)}, $lineCount lines)',
    payloadBytes: docBytes,
    lineCount: lineCount,
    operation: () => presetEngine.parse(doc).toHtml().length,
  );
}

PreparedBenchmarkWorkload _preparePresetStrayBoldStreamingWorkload({
  required String presetLabel,
  required MarkdownOptions options,
}) {
  const int chunkCount = 200;
  final MarkdownEngine presetEngine = MarkdownEngine(defaultOptions: options);
  final String fullSource = buildStrayBoldBlockDocument();
  final int streamBytes = utf8.encode(fullSource).length;
  final int lineCount = _countLines(fullSource);
  final List<String> chunks = <String>[];
  final int totalLen = fullSource.length;
  for (int i = 0; i < chunkCount; i++) {
    final int start = (i * totalLen) ~/ chunkCount;
    final int end = ((i + 1) * totalLen) ~/ chunkCount;
    chunks.add(fullSource.substring(start, end));
  }
  final _StreamingFixture streamingFixture = _StreamingFixture(
    fullSource: fullSource,
    chunks: chunks,
  );
  final (int settled, int finalBlocks) = _verifyStreamingFixture(
    engine: presetEngine,
    options: options,
    streamingFixture: streamingFixture,
  );
  final StreamingMarkdownController benchStream = StreamingMarkdownController(
    engine: presetEngine,
    options: options,
  );
  return PreparedBenchmarkWorkload(
    description:
        '$presetLabel average per-chunk streaming + finish latency across '
        '$chunkCount equal chunks of stray-<b> README '
        '(${_fmtBytes(streamBytes)} total, '
        '$settled/$finalBlocks settled blocks before finish)',
    payloadBytes: streamBytes,
    lineCount: lineCount,
    unitDivisor: chunkCount,
    throughputBytesPerUnit: streamBytes / chunkCount,
    operation: () {
      int acc = 0;
      benchStream.reset();
      for (final String chunk in chunks) {
        final MarkdownDocument doc = benchStream.append(chunk);
        acc ^= doc.blocks.length;
      }
      acc ^= benchStream.finish().blocks.length;
      return acc;
    },
  );
}

PreparedBenchmarkWorkload _preparePresetDivParagraphsIncrementalWorkload({
  required String presetLabel,
  required MarkdownOptions options,
}) {
  final MarkdownEngine presetEngine = MarkdownEngine(defaultOptions: options);
  final IncrementalMarkdownParser incrementalParser = IncrementalMarkdownParser(
    engine: presetEngine,
  );
  final String baseSource = buildDivParagraphsDocument();
  const String needle = 'Paragraph 500 exercises';
  const String replacement = 'Paragraph 500 verifies updated';
  final int editStart = baseSource.indexOf(needle);
  if (editStart < 0) {
    throw StateError('Target paragraph 500 missing in div-paragraphs fixture.');
  }
  final String editedSource =
      '${baseSource.substring(0, editStart)}'
      '$replacement'
      '${baseSource.substring(editStart + needle.length)}';
  final MarkdownTextEdit edit = MarkdownTextEdit(
    startOffset: editStart,
    oldEndOffset: editStart + needle.length,
    newEndOffset: editStart + replacement.length,
  );
  final int payloadBytes = utf8.encode(baseSource).length;
  final int lineCount = _countLines(baseSource);
  final MarkdownDocument baseDoc = presetEngine.parse(baseSource);
  final int verifiedBlocks = () {
    final IncrementalParseResult verified = incrementalParser.parseIncremental(
      editedSource,
      previousDocument: baseDoc,
      edit: edit,
    );
    if (verified.document.toHtml() !=
        presetEngine.parse(editedSource).toHtml()) {
      throw StateError(
        '$presetLabel div-paragraphs incremental parse diverged from full parse HTML.',
      );
    }
    return verified.document.blocks.length;
  }();
  return PreparedBenchmarkWorkload(
    description:
        '$presetLabel incremental edit inside paragraph 500 of the '
        '1,000-paragraph <div> document ($lineCount lines, $verifiedBlocks blocks)',
    payloadBytes: payloadBytes,
    lineCount: lineCount,
    operation: () {
      final IncrementalParseResult res = incrementalParser.parseIncremental(
        editedSource,
        previousDocument: baseDoc,
        edit: edit,
      );
      return res.document.blocks.length ^ res.reusedBlockCount;
    },
  );
}

(BenchmarkResult, int) _measurePrepared({
  required BenchmarkWorkload workload,
  required PreparedBenchmarkWorkload prepared,
}) {
  final int warmupSamples = workload.warmupSamples;
  final int samples = workload.samples;
  final int batchIterations = workload.batchIterations;
  final int unitDivisor = prepared.unitDivisor;
  if (samples <= 0) {
    throw ArgumentError.value(samples, 'samples', 'Must be positive.');
  }
  if (batchIterations <= 0) {
    throw ArgumentError.value(
      batchIterations,
      'batchIterations',
      'Must be positive.',
    );
  }
  final int Function() operation = prepared.operation;
  int sink = 0;

  for (int w = 0; w < warmupSamples; w++) {
    for (int i = 0; i < batchIterations; i++) {
      sink ^= operation();
    }
  }

  final int rssBefore = ProcessInfo.currentRss;
  final Stopwatch sw = Stopwatch();
  final List<double> perUnitUs = <double>[];

  for (int s = 0; s < samples; s++) {
    sw
      ..reset()
      ..start();
    for (int i = 0; i < batchIterations; i++) {
      sink ^= operation();
    }
    sw.stop();
    perUnitUs.add(sw.elapsedMicroseconds / (batchIterations * unitDivisor));
  }

  final int rssAfter = ProcessInfo.currentRss;
  final int maxRss = ProcessInfo.maxRss;

  perUnitUs.sort();
  final double meanUs =
      perUnitUs.reduce((double a, double b) => a + b) / perUnitUs.length;
  final double medianUs = _percentile(perUnitUs, 0.50);
  final double p95Us = _percentile(perUnitUs, 0.95);
  final double minUs = perUnitUs.first;
  final double maxUs = perUnitUs.last;

  final double effectiveBytes =
      prepared.throughputBytesPerUnit ?? prepared.payloadBytes.toDouble();
  final double throughputMbPerSec = medianUs > 0
      ? (effectiveBytes / (1024.0 * 1024.0)) / (medianUs / 1000000.0)
      : 0.0;

  return (
    BenchmarkResult(
      id: workload.id,
      label: workload.label,
      description: prepared.description,
      payloadBytes: prepared.payloadBytes,
      lineCount: prepared.lineCount,
      warmupSamples: warmupSamples,
      samples: samples,
      batchIterations: batchIterations,
      unitDivisor: unitDivisor,
      meanUs: _roundTimingUs(meanUs),
      medianUs: _roundTimingUs(medianUs),
      p95Us: _roundTimingUs(p95Us),
      minUs: _roundTimingUs(minUs),
      maxUs: _roundTimingUs(maxUs),
      throughputMbPerSec: _round2(throughputMbPerSec),
      rssMb: _round2(rssAfter / (1024.0 * 1024.0)),
      rssDeltaKb: _round2((rssAfter - rssBefore) / 1024.0),
      maxRssMb: _round2(maxRss / (1024.0 * 1024.0)),
    ),
    sink,
  );
}

double _percentile(List<double> sorted, double p) {
  if (sorted.isEmpty) {
    return 0.0;
  }
  if (sorted.length == 1) {
    return sorted.first;
  }
  final double index = p * (sorted.length - 1);
  final int lower = index.floor();
  final int upper = index.ceil();
  if (lower == upper) {
    return sorted[lower];
  }
  final double fraction = index - lower;
  return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction;
}

String _buildSmallDocument() {
  return '''# Cache Eviction Policy

The **bounded LRU cache** stores parsed `MarkdownDocument` instances keyed by source text and `MarkdownOptions`. Entries with ~~expired TTL~~ stale signatures are evicted in *O(1)* time via a linked hash map; see the [architecture overview](https://example.com/docs/cache) for details.

```dart
final MarkdownEngine engine = const MarkdownEngine(
  defaultOptions: MarkdownOptions.gfm(),
);
final MarkdownDocument doc = engine.parse(source);
final String html = doc.toHtml();
```

- [x] Deterministic UTF-16 `SourceSpan` tracking across all AST nodes
- [x] URL allowlist filtering for `javascript:` and `vbscript:` links
- [x] Bounded table column, row, and container nesting budgets
- [ ] Optional telemetry hook for custom slab allocators

> Keeping parsing and rendering strictly pure-Dart avoids WebView cold-start latency and guarantees identical HTML output across CLI, server, mobile, and desktop builds.
''';
}

_LargeFixture _buildLargeDocumentFixture({int targetSection = 104}) {
  const int totalSections = 208;

  final StringBuffer base = StringBuffer()
    ..writeln('# Enterprise Architecture & Specification Corpus')
    ..writeln()
    ..writeln(
      'This synthetic **5,000-line** technical manual exercises full-document parsing '
      'and mid-document incremental edits with isolated blank-line block boundaries.',
    )
    ..writeln();

  final StringBuffer edited = StringBuffer()..write(base.toString());
  int editStartOffset = 0;
  int editOldEndOffset = 0;
  int editNewEndOffset = 0;
  int editedLineNumber = 0;

  for (int i = 1; i <= totalSections; i++) {
    final String heading = '## Section $i: Pipeline Stage & Storage\n\n';
    final String introParagraph =
        'Section **$i** explains how containers close across blank lines so '
        '`IncrementalMarkdownParser` reuses untouched prefix and suffix blocks. '
        'See [stage $i](https://example.com/s/$i) for span offsets.\n\n';

    final String editableOriginal =
        'Invariant $i states every `ParagraphNode` keeps a stable `blockId` '
        'and *monotonic* UTF-16 `SourceSpan` offsets across edits.\n\n';
    final String editableModified =
        'Invariant $i confirms every `ParagraphNode` keeps a stable `blockId`, '
        '*monotonic* UTF-16 `SourceSpan` offsets, and exact HTML parity across edits.\n\n';

    final String table =
        '| Metric | Stage $i | Budget |\n'
        '| :--- | :---: | ---: |\n'
        '| `tokens` | `${i * 12}` | `500000` |\n'
        '| `blocks` | `${i * 5}` | `50000` |\n'
        '| `depth` | `${(i % 6) + 1}` | `64` |\n\n';

    final String list =
        '- Normalize line endings for stage $i\n'
        '- Apply `MarkdownUrlPolicy` on external links\n'
        '- Escape entities inside `<pre><code>` blocks\n'
        '- Preserve ~~legacy~~ compatibility options\n\n';

    final String code =
        '```dart\n'
        'final int sum$i = ${i * 31} ^ 0x5A5A;\n'
        'final String id$i = \'stage-$i\';\n'
        '```\n\n';

    final String quote =
        '> Note $i: Pure-Dart execution keeps frame times predictable.\n\n';

    base.write(heading);
    edited.write(heading);

    base.write(introParagraph);
    edited.write(introParagraph);

    if (i == targetSection) {
      editStartOffset = base.length;
      editedLineNumber = _countLines(base.toString());
      base.write(editableOriginal);
      edited.write(editableModified);
      // Exclude trailing `\n\n` so the edit window stays inside the paragraph.
      editOldEndOffset = base.length - 2;
      editNewEndOffset = edited.length - 2;
    } else {
      base.write(editableOriginal);
      edited.write(editableOriginal);
    }

    base
      ..write(table)
      ..write(list)
      ..write(code)
      ..write(quote);
    edited
      ..write(table)
      ..write(list)
      ..write(code)
      ..write(quote);
  }

  final String baseSource = base.toString();
  final String editedSource = edited.toString();
  return _LargeFixture(
    baseSource: baseSource,
    editedSource: editedSource,
    editStartOffset: editStartOffset,
    editOldEndOffset: editOldEndOffset,
    editNewEndOffset: editNewEndOffset,
    editedLineNumber: editedLineNumber,
    lineCount: _countLines(baseSource),
  );
}

_LargeFixture _buildLargeFootnoteDocumentFixture() {
  final _LargeFixture core = _buildLargeDocumentFixture();
  final StringBuffer defs = StringBuffer();
  for (int k = 1; k <= 12; k++) {
    defs.writeln('[^fn$k]: Footnote $k reference details and verification.');
  }
  final String suffixDefs = defs.toString();
  const String needle = 'Invariant 104 states';
  final int start = core.baseSource.indexOf(needle);
  const String insert = 'Invariant 104 cites [^fn3] and states';
  final String baseWithFootnotes =
      '${core.baseSource.replaceFirst('Invariant 10 states', 'Invariant 10 cites [^fn1] and states')}'
      '$suffixDefs';
  final int adjustedStart = baseWithFootnotes.indexOf(needle);
  if (start < 0 || adjustedStart < 0) {
    throw StateError('Target paragraph missing in footnote benchmark fixture.');
  }
  final String editedWithFootnotes =
      '${baseWithFootnotes.substring(0, adjustedStart)}'
      '$insert'
      '${baseWithFootnotes.substring(adjustedStart + needle.length)}';
  return _LargeFixture(
    baseSource: baseWithFootnotes,
    editedSource: editedWithFootnotes,
    editStartOffset: adjustedStart,
    editOldEndOffset: adjustedStart + needle.length,
    editNewEndOffset: adjustedStart + insert.length,
    editedLineNumber: core.editedLineNumber,
    lineCount: _countLines(baseWithFootnotes),
  );
}

_LargeFixture _buildLargeMetadataDocumentFixture() {
  final _LargeFixture core = _buildLargeDocumentFixture();
  final String baseWithImages = core.baseSource.replaceFirst(
    'Invariant 20 states',
    'Invariant 20 ![d](https://example.com/20.png) states',
  );
  const String oldHeading = '## Section 104: Pipeline Stage & Storage';
  const String newHeading =
      '## Section 1: Pipeline Stage & Storage\n\n'
      '![added](https://example.com/104.png)';
  final int start = baseWithImages.indexOf(oldHeading);
  if (start < 0) {
    throw StateError('Target heading missing in metadata benchmark fixture.');
  }
  final String edited =
      '${baseWithImages.substring(0, start)}'
      '$newHeading'
      '${baseWithImages.substring(start + oldHeading.length)}';
  return _LargeFixture(
    baseSource: baseWithImages,
    editedSource: edited,
    editStartOffset: start,
    editOldEndOffset: start + oldHeading.length,
    editNewEndOffset: start + newHeading.length,
    editedLineNumber: core.editedLineNumber,
    lineCount: _countLines(baseWithImages),
  );
}

_StreamingFixture _buildStreamingFixture() {
  const String full = '''# Streaming Response Walkthrough

When rendering token-by-token responses from an **HTTP SSE stream**, re-parsing the entire transcript from scratch on every token scales quadratically as the answer grows.

## 1. Settled Prefix Freezing

`StreamingMarkdownController` keeps a frozen list of completed top-level blocks (`settledBlocks`) separated by blank-line boundaries. Only the active trailing block slice is re-parsed on each incoming chunk.

- Completed headings and paragraphs never re-run inline resolution.
- Stable `blockId` values let Flutter `CustomScrollView` slivers preserve selection and scroll offsets.
- Calling `finish()` reconciles the buffer for exact parity with `MarkdownEngine.parse`.

## 2. Example Streaming Loop

```dart
final StreamingMarkdownController controller = StreamingMarkdownController(
  options: const MarkdownOptions.gfm(),
);

for (final String chunk in tokenStream) {
  final MarkdownDocument snapshot = controller.append(chunk);
  renderBlocks(snapshot.blocks);
}

final MarkdownDocument finalDoc = controller.finish();
```

## 3. Observed Properties

| Phase | Scope | Allocation Profile |
| :--- | :--- | :--- |
| Settled prefix | Frozen `MarkdownBlockNode` list | Zero re-parse per chunk |
| Active tail | Unsettled trailing blocks only | Bounded by tail block size |
| Finalization | Full parity reconciliation | Single pass at stream end |

> Because settled prefix blocks stay immutable across `append()` calls, tail latency remains bounded even as long technical explanations accumulate multiple code blocks, lists, and GFM tables.

## 4. Security During Streaming

Even partial chunks enforce `MarkdownUrlPolicy`, GFM `tagfilter`, and `MarkdownBudgets` so untrusted model outputs cannot inject `javascript:` links or exceed nesting caps mid-stream.

- [x] Reject unsafe URL schemes incrementally
- [x] Escape disallowed raw HTML tags (`<script>`, `<iframe>`, `<style>`)
- [x] Bound input length and container nesting depth

## 5. Summary

Pairing `StreamingMarkdownController` with sliver-based widgets yields smooth 60/120 fps scrolling across long streaming replies without embedding a browser engine.
''';

  const int chunkCount = 50;
  final List<String> chunks = <String>[];
  final int totalLen = full.length;
  for (int i = 0; i < chunkCount; i++) {
    final int start = (i * totalLen) ~/ chunkCount;
    final int end = ((i + 1) * totalLen) ~/ chunkCount;
    chunks.add(full.substring(start, end));
  }

  return _StreamingFixture(fullSource: full, chunks: chunks);
}

String _renderBenchmarksMarkdown({
  required _HardwareInfo hardware,
  required _SuiteRun suite,
}) {
  final BenchmarkResult small = suite.byId('small_doc_parse_and_html');
  final BenchmarkResult medium = suite.byId('medium_doc_parse_and_html');
  final BenchmarkResult large = suite.byId('large_doc_5000_lines_parse');
  final BenchmarkResult incPlan = suite.byId('incremental_plan_routing');
  final BenchmarkResult inc = suite.byId('incremental_single_paragraph_edit');
  final BenchmarkResult incTop = suite.byId('incremental_top_paragraph_edit');
  final BenchmarkResult incFn = suite.byId('incremental_footnote_doc_edit');
  final BenchmarkResult incMeta = suite.byId('incremental_metadata_edit');
  final BenchmarkResult stream = suite.byId(
    'streaming_llm_50_chunks_per_chunk',
  );

  final StringBuffer out = StringBuffer()
    ..writeln('# Benchmarks (Native AOT)')
    ..writeln()
    ..writeln(
      'These timings are measured from a self-compiled native AOT binary built with `dart compile exe tool/benchmark_suite.dart` and executed directly against the pure-Dart `markdown_engine` package (`MarkdownOptions.gfm()` for core GFM and streaming workloads; `MarkdownOptions()` and `guide550KbBudgets` for the HTML-heavy README, K56, 550 KB guide, and suffix-identity workloads).',
    )
    ..writeln()
    ..writeln(
      'Every workload runs warmup batches before recording repeated multi-iteration samples to report median (`p50`), mean, `p95`, min/max latencies, and UTF-8 throughput (`MB/s`), alongside incremental block-reuse and streaming tail-latency telemetry.',
    )
    ..writeln()
    ..writeln('## Host Environment')
    ..writeln()
    ..writeln('| Property | Value |')
    ..writeln('| :--- | :--- |')
    ..writeln('| CPU | `${hardware.cpuBrand}` |')
    ..writeln('| Architecture | `${hardware.arch}` |')
    ..writeln('| OS | `${hardware.os}` (`${hardware.osVersion}`) |')
    ..writeln('| Logical Cores | `${hardware.cores}` |')
    ..writeln('| Memory | `${hardware.memory}` |')
    ..writeln('| Dart SDK | `${hardware.dartVersion}` |')
    ..writeln('| Execution Mode | `${hardware.executionMode}` |')
    ..writeln(
      '| Peak Process RSS | `${(ProcessInfo.maxRss / (1024.0 * 1024.0)).toStringAsFixed(2)} MiB` |',
    )
    ..writeln()
    ..writeln('## Measured Native AOT Timings')
    ..writeln()
    ..writeln(
      '| Benchmark | Payload | Samples x Batch | Mean | Median (p50) | p95 | Throughput (p50) | CI Ceiling (p50) |',
    )
    ..writeln('| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |');

  for (final BenchmarkResult r in suite.results) {
    final double ceilingUs = _sanityCeilingsUs[r.id] ?? 0.0;
    final String payloadSummary = r.unitDivisor > 1
        ? '${_fmtBytes(r.payloadBytes)} / ${r.unitDivisor} chunks'
        : '${_fmtBytes(r.payloadBytes)} (${r.lineCount} lines)';
    out.writeln(
      '| `${r.id}` | $payloadSummary | `${r.samples} x ${r.batchIterations}` | '
      '${_fmtUs(r.meanUs)} | **${_fmtUs(r.medianUs)}** | ${_fmtUs(r.p95Us)} | '
      '${r.throughputMbPerSec.toStringAsFixed(2)} MB/s | <= ${_fmtUs(ceilingUs)} |',
    );
  }

  _writeHorizontalMedianChart(
    out,
    <BenchmarkResult>[
      small,
      medium,
      incPlan,
      inc,
      incTop,
      incFn,
      incMeta,
      stream,
    ],
    title:
        'Native AOT Median Latency (Sub-Millisecond & Interactive Workloads)',
    stepUs: 100.0,
  );

  _writeHorizontalMedianChart(
    out,
    <BenchmarkResult>[large, inc, incTop, incFn, incMeta],
    title:
        '5,000-Line Document: Full Parse vs Incremental Single-Paragraph Edit',
    stepUs: 500.0,
  );

  out
    ..writeln()
    ..writeln('## Incremental Editing & Streaming Telemetry')
    ..writeln()
    ..writeln(
      'Both `IncrementalMarkdownParser` and `StreamingMarkdownController` verify exact HTML equivalence against `MarkdownEngine.parse` before timed sampling begins.',
    )
    ..writeln()
    ..writeln('### Incremental Single-Paragraph Edit (5,000-Line Document)')
    ..writeln()
    ..writeln('| Metric | Measured Value |')
    ..writeln('| :--- | ---: |')
    ..writeln(
      '| Full 5,000-line parse (`large_doc_5000_lines_parse` p50) | `${_fmtUs(suite.incremental.fullParseMedianUs)}` |',
    )
    ..writeln(
      '| Incremental single-paragraph edit (`incremental_single_paragraph_edit` p50) | `${_fmtUs(suite.incremental.incrementalMedianUs)}` |',
    )
    ..writeln(
      '| **Speedup Factor vs Full Parse** | **`${suite.incremental.speedupFactor.toStringAsFixed(2)}x`** |',
    )
    ..writeln(
      '| Edited Location | Line `${suite.incremental.editedLineNumber}` of `${large.lineCount}` |',
    )
    ..writeln(
      '| Reused Top-Level Blocks | `${suite.incremental.reusedBlocks} / ${suite.incremental.totalBlocks}` (**${(suite.incremental.reusedRatio * 100.0).toStringAsFixed(2)}%**) |',
    )
    ..writeln(
      '| Reparsed Top-Level Blocks | `${suite.incremental.reparsedBlocks}` |',
    )
    ..writeln()
    ..writeln('### Streaming LLM Chunked Append (50 Chunks)')
    ..writeln()
    ..writeln('| Metric | Measured Value |')
    ..writeln('| :--- | ---: |')
    ..writeln('| Total Chunks Appended | `${suite.streaming.chunkCount}` |')
    ..writeln(
      '| Total Streamed Payload | `${_fmtBytes(suite.streaming.totalPayloadBytes)}` |',
    )
    ..writeln(
      '| **Average Per-Chunk Tail Latency (p50 / Mean)** | **`${_fmtUs(suite.streaming.perChunkMedianUs)}`** / `${_fmtUs(suite.streaming.perChunkMeanUs)}` |',
    )
    ..writeln(
      '| Full 50-Chunk Session Time (p50 / Mean) | `${_fmtUs(suite.streaming.totalSessionMedianUs)}` / `${_fmtUs(suite.streaming.totalSessionMeanUs)}` |',
    )
    ..writeln(
      '| Settled Prefix Blocks Frozen Before `finish()` | `${suite.streaming.settledBlocksBeforeFinish} / ${suite.streaming.finalBlockCount}` |',
    )
    ..writeln()
    ..writeln('### Suffix Identity After Top-of-Document Edit (K56)')
    ..writeln()
    ..writeln('| Metric | Measured Value |')
    ..writeln('| :--- | ---: |')
    ..writeln(
      '| Untouched Suffix Blocks | `${suite.suffixIdentity.suffixBlocks}` |',
    )
    ..writeln(
      '| Preserved `blockId` Count | `${suite.suffixIdentity.preservedBlockIds} / ${suite.suffixIdentity.suffixBlocks}` (**${(suite.suffixIdentity.preservedIdRatio * 100.0).toStringAsFixed(2)}%**) |',
    )
    ..writeln(
      '| Identical Node Instances | `${suite.suffixIdentity.identicalInstances} / ${suite.suffixIdentity.suffixBlocks}` |',
    )
    ..writeln()
    ..writeln('## Methodology & Regression Ceilings')
    ..writeln()
    ..writeln(
      'Each benchmark executes deterministic in-memory fixtures (`MarkdownOptions.gfm()` for core GFM and streaming workloads; `MarkdownOptions()` and `guide550KbBudgets` for extended HTML, K56, 550 KB guide, and suffix-identity workloads) with zero filesystem or network I/O during timed loops. `runBenchmarkWorkloads` builds each workload\'s fixture immediately before warmup and timed sampling and releases it before the next workload begins so no fixture outlives its own workload. Each timed sample wraps `batchIterations` consecutive calls in a single `Stopwatch` window and divides elapsed microseconds by `batchIterations` (and by `50` chunks for `streaming_llm_50_chunks_per_chunk`) to eliminate clock-quantization jitter. Throughput (`MB/s`) divides the UTF-8 payload byte count (in MiB, `1024 * 1024` bytes) by median latency in seconds.',
    )
    ..writeln()
    ..writeln(
      '`dart run tool/benchmark_suite.dart --check-regressions` enforces generous CI latency ceilings (plus minimum `>= 90%` block reuse, `>= 2.0x` incremental speedup, `>= 95%` suffix `blockId` preservation, and `>= 1` settled streaming block) alongside relative `+15%` median checks against `tool/benchmark_baseline.json` on the idle reference host (report-only on CI or busy hosts).',
    )
    ..writeln()
    ..writeln('## Running Locally')
    ..writeln()
    ..writeln('```bash')
    ..writeln('# Run native AOT benchmarks and enforce CI regression ceilings')
    ..writeln('dart run tool/benchmark_suite.dart --check-regressions')
    ..writeln()
    ..writeln('# Regenerate doc/BENCHMARKS.md with fresh local measurements')
    ..writeln('dart run tool/benchmark_suite.dart --update-docs')
    ..writeln()
    ..writeln('# Emit structured JSON telemetry')
    ..writeln('dart run tool/benchmark_suite.dart --json')
    ..writeln('```');

  return out.toString();
}

void _writeHorizontalMedianChart(
  StringBuffer out,
  List<BenchmarkResult> subset, {
  required String title,
  required double stepUs,
}) {
  double maxUs = stepUs;
  for (final BenchmarkResult r in subset) {
    if (r.medianUs > maxUs) {
      maxUs = r.medianUs;
    }
  }
  final int yAxisMax = (((maxUs * 1.2) / stepUs).ceil() * stepUs).toInt();
  final String xLabels = subset
      .map((BenchmarkResult r) => '"${r.label}"')
      .join(', ');
  final String values = subset
      .map((BenchmarkResult r) => r.medianUs.toStringAsFixed(2))
      .join(', ');

  out
    ..writeln()
    ..writeln('```mermaid')
    ..writeln('xychart-beta horizontal')
    ..writeln('    title "$title"')
    ..writeln('    x-axis [$xLabels]')
    ..writeln('    y-axis "Median Microseconds (p50)" 0 --> $yAxisMax')
    ..writeln('    bar [$values]')
    ..writeln('```');
}

_HardwareInfo _collectHardwareInfo({required bool isAot}) {
  String cpuBrand = '${Platform.operatingSystem} CPU';
  String arch = 'unknown';
  String memorySummary = 'unknown';
  double? loadAvg1m;

  try {
    final ProcessResult unameResult = Process.runSync('uname', <String>['-m']);
    if (unameResult.exitCode == 0) {
      arch = (unameResult.stdout as String).trim();
    }
  } on ProcessException {
    arch = 'unknown';
  }

  if (Platform.isMacOS) {
    try {
      final ProcessResult cpuRes = Process.runSync('sysctl', <String>[
        '-n',
        'machdep.cpu.brand_string',
      ]);
      if (cpuRes.exitCode == 0 && (cpuRes.stdout as String).trim().isNotEmpty) {
        cpuBrand = (cpuRes.stdout as String).trim();
      }
      final ProcessResult memRes = Process.runSync('sysctl', <String>[
        '-n',
        'hw.memsize',
      ]);
      if (memRes.exitCode == 0) {
        final int? bytes = int.tryParse((memRes.stdout as String).trim());
        if (bytes != null && bytes > 0) {
          final double gib = bytes / (1024 * 1024 * 1024);
          memorySummary = '${gib.toStringAsFixed(0)} GiB';
        }
      }
      final ProcessResult loadRes = Process.runSync('sysctl', <String>[
        '-n',
        'vm.loadavg',
      ]);
      if (loadRes.exitCode == 0) {
        final RegExpMatch? m = RegExp(
          r'\{\s*([0-9]+(?:\.[0-9]+)?)',
        ).firstMatch(loadRes.stdout as String);
        if (m != null) {
          loadAvg1m = double.tryParse(m.group(1)!);
        }
      }
    } on ProcessException {
      // Retain default fallback metadata.
    }
  } else if (Platform.isLinux) {
    final File cpuInfo = File('/proc/cpuinfo');
    if (cpuInfo.existsSync()) {
      for (final String line in cpuInfo.readAsLinesSync()) {
        if (line.startsWith('model name')) {
          final int colon = line.indexOf(':');
          if (colon != -1) {
            cpuBrand = line.substring(colon + 1).trim();
            break;
          }
        }
      }
    }
    final File memInfo = File('/proc/meminfo');
    if (memInfo.existsSync()) {
      for (final String line in memInfo.readAsLinesSync()) {
        if (line.startsWith('MemTotal:')) {
          final RegExpMatch? m = RegExp(r'(\d+)').firstMatch(line);
          if (m != null) {
            final int kib = int.parse(m.group(1)!);
            final double gib = kib / (1024 * 1024);
            memorySummary = '${gib.toStringAsFixed(0)} GiB';
            break;
          }
        }
      }
    }
    final File loadInfo = File('/proc/loadavg');
    if (loadInfo.existsSync()) {
      final String firstToken = loadInfo
          .readAsStringSync()
          .trim()
          .split(RegExp(r'\s+'))
          .first;
      loadAvg1m = double.tryParse(firstToken);
    }
  }

  final int cores = Platform.numberOfProcessors;
  final bool isIdle = loadAvg1m == null || loadAvg1m <= cores * 0.25;
  final String dartVersion = Platform.version.split(' ').first;
  return _HardwareInfo(
    cpuBrand: cpuBrand,
    arch: arch,
    os: Platform.operatingSystem,
    osVersion: Platform.operatingSystemVersion.trim(),
    cores: cores,
    memory: memorySummary,
    dartVersion: dartVersion,
    executionMode: isAot ? 'Native AOT' : 'Dart JIT VM',
    loadAvg1m: loadAvg1m,
    isIdle: isIdle,
  );
}

int _countLines(String text) {
  if (text.isEmpty) {
    return 0;
  }
  int count = 0;
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      count++;
    }
  }
  return text.endsWith('\n') ? count : count + 1;
}

double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;

double _round4(double value) => (value * 10000.0).roundToDouble() / 10000.0;

double _roundTimingUs(double us) => us < 10.0 ? _round4(us) : _round2(us);

String _fmtUs(double us) {
  if (us >= 1000.0) {
    return '${(us / 1000.0).toStringAsFixed(3)} ms';
  }
  return '${us.toStringAsFixed(2)} us';
}

String _fmtBytes(int bytes) {
  if (bytes >= 1024) {
    return '${(bytes / 1024.0).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

final class _LargeFixture {
  const _LargeFixture({
    required this.baseSource,
    required this.editedSource,
    required this.editStartOffset,
    required this.editOldEndOffset,
    required this.editNewEndOffset,
    required this.editedLineNumber,
    required this.lineCount,
  });

  final String baseSource;
  final String editedSource;
  final int editStartOffset;
  final int editOldEndOffset;
  final int editNewEndOffset;
  final int editedLineNumber;
  final int lineCount;

  /// The fixture's edit as a [MarkdownTextEdit].
  MarkdownTextEdit get edit => MarkdownTextEdit(
    startOffset: editStartOffset,
    oldEndOffset: editOldEndOffset,
    newEndOffset: editNewEndOffset,
  );
}

final class _StreamingFixture {
  const _StreamingFixture({required this.fullSource, required this.chunks});

  final String fullSource;
  final List<String> chunks;
}

final class _IncrementalFixtureStats {
  const _IncrementalFixtureStats({
    required this.totalBlocks,
    required this.reusedBlocks,
    required this.reparsedBlocks,
    required this.editedLineNumber,
  });

  final int totalBlocks;
  final int reusedBlocks;
  final int reparsedBlocks;
  final int editedLineNumber;
}

final class _StreamingFixtureStats {
  const _StreamingFixtureStats({
    required this.chunkCount,
    required this.totalPayloadBytes,
    required this.settledBlocksBeforeFinish,
    required this.finalBlockCount,
  });

  final int chunkCount;
  final int totalPayloadBytes;
  final int settledBlocksBeforeFinish;
  final int finalBlockCount;
}

final class _SuiteRun {
  const _SuiteRun({
    required this.results,
    required this.incremental,
    required this.suffixIdentity,
    required this.streaming,
  });

  final List<BenchmarkResult> results;
  final _IncrementalTelemetry incremental;
  final SuffixIdentityTelemetry suffixIdentity;
  final _StreamingTelemetry streaming;

  BenchmarkResult byId(String id) {
    return results.firstWhere((BenchmarkResult r) => r.id == id);
  }
}

final class _HardwareInfo {
  const _HardwareInfo({
    required this.cpuBrand,
    required this.arch,
    required this.os,
    required this.osVersion,
    required this.cores,
    required this.memory,
    required this.dartVersion,
    required this.executionMode,
    this.loadAvg1m,
    this.isIdle = true,
  });

  final String cpuBrand;
  final String arch;
  final String os;
  final String osVersion;
  final int cores;
  final String memory;
  final String dartVersion;
  final String executionMode;
  final double? loadAvg1m;
  final bool isIdle;

  Map<String, Object?> toJson() => <String, Object?>{
    'cpuBrand': cpuBrand,
    'arch': arch,
    'os': os,
    'osVersion': osVersion,
    'cores': cores,
    'memory': memory,
    'dartVersion': dartVersion,
    'executionMode': executionMode,
    if (loadAvg1m != null) 'loadAvg1m': _round2(loadAvg1m!),
  };
}

/// Timing, throughput, and RSS summary for a single benchmark workload.
final class BenchmarkResult {
  /// Creates a [BenchmarkResult].
  const BenchmarkResult({
    required this.id,
    required this.label,
    required this.description,
    required this.payloadBytes,
    required this.lineCount,
    required this.warmupSamples,
    required this.samples,
    required this.batchIterations,
    required this.unitDivisor,
    required this.meanUs,
    required this.medianUs,
    required this.p95Us,
    required this.minUs,
    required this.maxUs,
    required this.throughputMbPerSec,
    required this.rssMb,
    required this.rssDeltaKb,
    required this.maxRssMb,
  });

  /// Stable workload identifier matched against `tool/benchmark_baseline.json`.
  final String id;

  /// Short human-readable chart label.
  final String label;

  /// Human-readable workload description emitted in JSON output.
  final String description;

  /// UTF-8 byte length of the benchmarked input payload.
  final int payloadBytes;

  /// 1-based line count of the benchmarked input payload.
  final int lineCount;

  /// Unmeasured warmup sample batches executed before timed sampling.
  final int warmupSamples;

  /// Number of timed samples collected.
  final int samples;

  /// Consecutive operations executed per sample batch.
  final int batchIterations;

  /// Per-operation sub-unit divisor (for example `50` chunks per stream pass).
  final int unitDivisor;

  /// Mean latency in microseconds.
  final double meanUs;

  /// Median (`p50`) latency in microseconds.
  final double medianUs;

  /// `p95` latency in microseconds.
  final double p95Us;

  /// Minimum sample latency in microseconds.
  final double minUs;

  /// Maximum sample latency in microseconds.
  final double maxUs;

  /// Median UTF-8 throughput in MiB/s (`MB/s` key preserved for schema compatibility).
  final double throughputMbPerSec;

  /// Process resident set size after the workload in MiB.
  final double rssMb;

  /// Resident set delta across timed sampling in KiB.
  final double rssDeltaKb;

  /// Process peak resident set size observed up to workload completion in MiB.
  final double maxRssMb;

  /// Serializes this result to the `benchmark_baseline.json` entry format.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'description': description,
    'unit': 'us',
    'payloadBytes': payloadBytes,
    'lineCount': lineCount,
    'warmupSamples': warmupSamples,
    'samples': samples,
    'batchIterations': batchIterations,
    'unitDivisor': unitDivisor,
    'meanUs': meanUs,
    'medianUs': medianUs,
    'p95Us': p95Us,
    'minUs': minUs,
    'maxUs': maxUs,
    'throughputMbPerSec': throughputMbPerSec,
    'rssMb': rssMb,
    'rssDeltaKb': rssDeltaKb,
    'maxRssMb': maxRssMb,
  };
}

final class _IncrementalTelemetry {
  const _IncrementalTelemetry({
    required this.fullParseMedianUs,
    required this.incrementalMedianUs,
    required this.speedupFactor,
    required this.totalBlocks,
    required this.reusedBlocks,
    required this.reparsedBlocks,
    required this.reusedRatio,
    required this.editedLineNumber,
  });

  final double fullParseMedianUs;
  final double incrementalMedianUs;
  final double speedupFactor;
  final int totalBlocks;
  final int reusedBlocks;
  final int reparsedBlocks;
  final double reusedRatio;
  final int editedLineNumber;

  Map<String, Object?> toJson() => <String, Object?>{
    'fullParseMedianUs': fullParseMedianUs,
    'incrementalMedianUs': incrementalMedianUs,
    'speedupFactor': speedupFactor,
    'totalBlocks': totalBlocks,
    'reusedBlocks': reusedBlocks,
    'reparsedBlocks': reparsedBlocks,
    'reusedRatio': _round4(reusedRatio),
    'editedLineNumber': editedLineNumber,
  };
}

final class _StreamingTelemetry {
  const _StreamingTelemetry({
    required this.chunkCount,
    required this.totalPayloadBytes,
    required this.perChunkMedianUs,
    required this.perChunkMeanUs,
    required this.totalSessionMedianUs,
    required this.totalSessionMeanUs,
    required this.settledBlocksBeforeFinish,
    required this.finalBlockCount,
  });

  final int chunkCount;
  final int totalPayloadBytes;
  final double perChunkMedianUs;
  final double perChunkMeanUs;
  final double totalSessionMedianUs;
  final double totalSessionMeanUs;
  final int settledBlocksBeforeFinish;
  final int finalBlockCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'chunkCount': chunkCount,
    'totalPayloadBytes': totalPayloadBytes,
    'perChunkMedianUs': perChunkMedianUs,
    'perChunkMeanUs': perChunkMeanUs,
    'totalSessionMedianUs': totalSessionMedianUs,
    'totalSessionMeanUs': totalSessionMeanUs,
    'settledBlocksBeforeFinish': settledBlocksBeforeFinish,
    'finalBlockCount': finalBlockCount,
  };
}

final class _RegressionCheck {
  const _RegressionCheck({
    required this.id,
    required this.metric,
    required this.measured,
    required this.threshold,
    required this.comparator,
    required this.unit,
    required this.passed,
  });

  final String id;
  final String metric;
  final double measured;
  final double threshold;
  final String comparator;
  final String unit;
  final bool passed;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'metric': metric,
    'measured': measured,
    'threshold': threshold,
    'comparator': comparator,
    'unit': unit,
    'passed': passed,
  };
}
