/// Default relative median latency tolerance (`0.15` = `+15%`) enforced against
/// `tool/benchmark_baseline.json` when running on the idle reference host.
const double defaultRelativeBenchmarkTolerance = 0.15;

/// Single workload's relative comparison against `tool/benchmark_baseline.json`.
final class RelativeBenchmarkCheck {
  /// Creates a [RelativeBenchmarkCheck].
  const RelativeBenchmarkCheck({
    required this.id,
    required this.measuredMedianUs,
    required this.baselineMedianUs,
    required this.maxAllowedMedianUs,
    required this.deltaRatio,
    required this.withinTolerance,
    required this.reportOnly,
  });

  /// Benchmark workload identifier.
  final String id;

  /// Measured median (`p50`) latency in microseconds.
  final double measuredMedianUs;

  /// Recorded baseline median (`p50`) latency in microseconds.
  final double baselineMedianUs;

  /// Exact relative ceiling (`baselineMedianUs * (1 + tolerance)`), never
  /// rounded to a fixed microsecond step before comparison.
  final double maxAllowedMedianUs;

  /// Signed relative change `(measured - baseline) / baseline`.
  final double deltaRatio;

  /// Whether [deltaRatio] stayed at or below the relative tolerance.
  final bool withinTolerance;

  /// Whether a breach is informational (`true` on CI, mismatched hardware, or
  /// non-idle hosts) rather than failing the gate (`false` on the idle
  /// reference host).
  final bool reportOnly;

  /// Whether this check passes the regression gate.
  bool get passed => withinTolerance || reportOnly;

  /// Serializes this relative check to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'measuredMedianUs': measuredMedianUs,
    'baselineMedianUs': baselineMedianUs,
    'maxAllowedMedianUs': _round4(maxAllowedMedianUs),
    'deltaPercent': _round2(deltaRatio * 100.0),
    'withinTolerance': withinTolerance,
    'reportOnly': reportOnly,
    'passed': passed,
  };
}

/// Summary of relative benchmark checks against `tool/benchmark_baseline.json`.
final class RelativeBenchmarkGateReport {
  /// Creates a [RelativeBenchmarkGateReport].
  const RelativeBenchmarkGateReport({
    required this.tolerance,
    required this.hostMatchesBaseline,
    required this.hostIsIdle,
    required this.isCiEnvironment,
    required this.reportOnly,
    required this.checks,
    required this.unbaselinedIds,
    this.loadAvg1m,
  });

  /// Configured relative tolerance fraction (for example `0.15` for `+15%`).
  final double tolerance;

  /// Whether CPU brand, architecture, OS, and execution mode match baseline.
  final bool hostMatchesBaseline;

  /// Whether the host 1-minute load average indicates an idle machine.
  final bool hostIsIdle;

  /// Measured 1-minute OS load average when available.
  final double? loadAvg1m;

  /// Whether `CI` or `GITHUB_ACTIONS` environment variables indicate a shared runner.
  final bool isCiEnvironment;

  /// Whether relative breaches are report-only on this run.
  final bool reportOnly;

  /// Evaluated per-workload relative checks.
  final List<RelativeBenchmarkCheck> checks;

  /// Workload IDs present in the current suite that have not yet been recorded
  /// in `tool/benchmark_baseline.json`.
  final List<String> unbaselinedIds;

  /// Whether all enforced relative checks passed and (when enforced) every
  /// measured workload has a recorded baseline entry.
  bool get passed =>
      checks.every((RelativeBenchmarkCheck c) => c.passed) &&
      (reportOnly || unbaselinedIds.isEmpty);

  /// Serializes this report to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'tolerance': tolerance,
    'hostMatchesBaseline': hostMatchesBaseline,
    'hostIsIdle': hostIsIdle,
    if (loadAvg1m != null) 'loadAvg1m': _round2(loadAvg1m!),
    'isCiEnvironment': isCiEnvironment,
    'reportOnly': reportOnly,
    'passed': passed,
    'unbaselinedIds': unbaselinedIds,
    'checks': checks.map((RelativeBenchmarkCheck c) => c.toJson()).toList(),
  };
}

/// Evaluates measured benchmark medians (`id -> medianUs`) against a decoded
/// `tool/benchmark_baseline.json` payload using strictly relative ratios.
RelativeBenchmarkGateReport evaluateRelativeBaselineChecks({
  required Map<String, double> measuredMediansUs,
  required Map<String, Object?> baselineJson,
  required String currentCpuBrand,
  required String currentArch,
  required String currentOs,
  required String currentExecutionMode,
  bool currentHostIsIdle = true,
  double? currentLoadAvg1m,
  Map<String, String> environment = const <String, String>{},
  double tolerance = defaultRelativeBenchmarkTolerance,
  bool enforceRelative = false,
  bool forceReportOnly = false,
}) {
  final Map<String, Object?> baselineHw =
      (baselineJson['hardware'] as Map<String, Object?>?) ??
      const <String, Object?>{};
  final bool hostMatches =
      baselineHw['cpuBrand'] == currentCpuBrand &&
      baselineHw['arch'] == currentArch &&
      baselineHw['os'] == currentOs &&
      baselineHw['executionMode'] == currentExecutionMode;

  final bool isCi =
      _isTruthyEnv(environment['CI']) ||
      _isTruthyEnv(environment['GITHUB_ACTIONS']);

  final bool reportOnly =
      forceReportOnly ||
      (!enforceRelative && (isCi || !hostMatches || !currentHostIsIdle));

  final Map<String, double> baselineMedians = <String, double>{};
  final List<Object?> rawBenchmarks =
      (baselineJson['benchmarks'] as List<Object?>?) ?? const <Object?>[];
  for (final Object? entry in rawBenchmarks) {
    if (entry is! Map<String, Object?>) {
      continue;
    }
    final String? id = entry['id'] as String?;
    final num? median = entry['medianUs'] as num?;
    if (id != null && median != null && median > 0) {
      baselineMedians[id] = median.toDouble();
    }
  }

  final List<RelativeBenchmarkCheck> checks = <RelativeBenchmarkCheck>[];
  final List<String> unbaselined = <String>[];

  for (final MapEntry<String, double> entry in measuredMediansUs.entries) {
    final double? baseMedian = baselineMedians[entry.key];
    if (baseMedian == null) {
      unbaselined.add(entry.key);
      continue;
    }
    final double maxAllowed = baseMedian * (1.0 + tolerance);
    final double deltaRatio = (entry.value - baseMedian) / baseMedian;
    final bool withinTolerance = deltaRatio <= tolerance + 1e-9;
    checks.add(
      RelativeBenchmarkCheck(
        id: entry.key,
        measuredMedianUs: entry.value,
        baselineMedianUs: baseMedian,
        maxAllowedMedianUs: maxAllowed,
        deltaRatio: deltaRatio,
        withinTolerance: withinTolerance,
        reportOnly: reportOnly,
      ),
    );
  }

  return RelativeBenchmarkGateReport(
    tolerance: tolerance,
    hostMatchesBaseline: hostMatches,
    hostIsIdle: currentHostIsIdle,
    loadAvg1m: currentLoadAvg1m,
    isCiEnvironment: isCi,
    reportOnly: reportOnly,
    checks: checks,
    unbaselinedIds: unbaselined,
  );
}

bool _isTruthyEnv(String? value) {
  if (value == null) {
    return false;
  }
  final String lower = value.trim().toLowerCase();
  return lower == 'true' || lower == '1' || lower == 'yes';
}

double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;

double _round4(double value) => (value * 10000.0).roundToDouble() / 10000.0;
