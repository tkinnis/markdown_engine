import 'dart:math' as math;

import 'accepted_rows.dart';

/// Lower bound of the equivalence band (`0.99` = `-1%`).
///
/// Comparing two staged copies of the same source, the band tests
/// process-level exchangeability: that neither copy runs systematically
/// faster as a process (path, cache, staging order). It does not test layout
/// variance; the core suite measures that across pad layouts.
const double defaultEquivalenceBandLow = 0.99;

/// Upper bound of the equivalence band (`1.01` = `+1%`); see
/// [defaultEquivalenceBandLow].
const double defaultEquivalenceBandHigh = 1.01;

/// Flutter time line: an estimate above `1.03` blocks.
const double flutterBlockRatio = 1.03;

/// A Flutter estimate above `1.010` (and at most [flutterBlockRatio]) is
/// listed.
const double flutterListRatio = 1.010;

/// Default confidence level (`0.95` = `95%`) of each workload's exact
/// Wilcoxon signed-rank interval.
const double defaultConfidenceLevel = 0.95;

/// Half-width (`±0.75%`) the two-stage rule sizes each Flutter workload's
/// rounds for.
const double defaultTargetCiHalfWidth = 0.0075;

/// Cap (`30`) on the two-stage round count of a Flutter workload.
const int defaultMaxAdaptiveRounds = 30;

/// Two-stage round count for a workload whose interval after the
/// [initialRounds] initial rounds has half-width [initialHalfWidth]:
/// `clamp(even(ceil(r0 · (h / 0.0075)²)), r0, max(r0, 30))`.
///
/// It is computed once, and never re-evaluated as rounds accrue.
int twoStageRounds(
  double initialHalfWidth, {
  int initialRounds = 10,
  double target = defaultTargetCiHalfWidth,
  int maxRounds = defaultMaxAdaptiveRounds,
}) {
  final int cap = math.max(initialRounds, maxRounds);
  if (!initialHalfWidth.isFinite) {
    return cap;
  }
  final double scaled =
      initialRounds * (initialHalfWidth / target) * (initialHalfWidth / target);
  int n = scaled.ceil();
  if (n.isOdd) {
    n++;
  }
  return n.clamp(initialRounds, cap);
}

/// Default maximum allowed candidate/reference peak RSS ratio (`1.10` = `+10%`).
const double defaultMaxRssRatio = 1.10;

/// Default maximum allowed first-run against second-run order-effect geometric
/// mean ratio per suite in `--self-check` (`1.01` = `1%`).
const double defaultMaxOrderEffectRatio = 1.01;

const double _thresholdEpsilon = 1e-9;

/// Side of a head-to-head release comparison (`reference` or `candidate`).
enum ComparisonSide {
  /// Published `v0.2.1` reference checkout.
  reference,

  /// Candidate workspace checkout (or second staged copy in `--self-check`).
  candidate;

  /// Short label (`ref` or `cand`) used in progress logs and schedule summaries.
  String get shortLabel => this == ComparisonSide.reference ? 'ref' : 'cand';
}

/// Execution order for a single 1-based round in an alternating schedule.
final class RoundExecutionOrder {
  /// Creates a [RoundExecutionOrder].
  const RoundExecutionOrder({
    required this.roundNumber,
    required this.first,
    required this.second,
  });

  /// 1-based round number (`1..rounds`).
  final int roundNumber;

  /// Side executed first in this round.
  final ComparisonSide first;

  /// Side executed second in this round.
  final ComparisonSide second;

  /// Human-readable order summary (`ref -> cand` or `cand -> ref`).
  String get summary => '${first.shortLabel} -> ${second.shortLabel}';
}

/// Builds the alternating [RoundExecutionOrder] for a 1-based [roundNumber]:
/// odd rounds execute `reference` then `candidate`, and even rounds execute
/// `candidate` then `reference`.
RoundExecutionOrder buildRoundOrderForNumber(int roundNumber) {
  if (roundNumber < 1) {
    throw ArgumentError.value(roundNumber, 'roundNumber', 'Must be >= 1.');
  }
  if (roundNumber.isOdd) {
    return RoundExecutionOrder(
      roundNumber: roundNumber,
      first: ComparisonSide.reference,
      second: ComparisonSide.candidate,
    );
  }
  return RoundExecutionOrder(
    roundNumber: roundNumber,
    first: ComparisonSide.candidate,
    second: ComparisonSide.reference,
  );
}

/// Builds the 1-based alternating execution schedule for [rounds] rounds:
/// odd rounds (`1, 3, 5, ...`) execute `reference` then `candidate`, and even
/// rounds (`2, 4, 6, ...`) execute `candidate` then `reference`.
List<RoundExecutionOrder> buildRoundOrderSchedule(int rounds) {
  if (rounds < 1) {
    throw ArgumentError.value(rounds, 'rounds', 'Must be >= 1.');
  }
  return List<RoundExecutionOrder>.generate(
    rounds,
    (int index) => buildRoundOrderForNumber(index + 1),
    growable: false,
  );
}

/// Maps paired [referenceRoundMedians] and [candidateRoundMedians] onto
/// `(firstRunSamples, secondRunSamples)` using [schedule] (defaulting to
/// [buildRoundOrderSchedule]) and computes the geometric mean of
/// `firstRunSamples[r] / secondRunSamples[r]`.
({
  List<double> firstRunSamples,
  List<double> secondRunSamples,
  double meanFirstToSecondRatio,
})
computeOrderEffectSamples({
  required List<double> referenceRoundMedians,
  required List<double> candidateRoundMedians,
  List<RoundExecutionOrder>? schedule,
}) {
  final int pairCount = math.min(
    referenceRoundMedians.length,
    candidateRoundMedians.length,
  );
  if (pairCount == 0) {
    return (
      firstRunSamples: const <double>[],
      secondRunSamples: const <double>[],
      meanFirstToSecondRatio: 1.0,
    );
  }
  final List<RoundExecutionOrder> effectiveSchedule =
      schedule ?? buildRoundOrderSchedule(pairCount);
  if (effectiveSchedule.length < pairCount) {
    throw ArgumentError.value(
      effectiveSchedule.length,
      'schedule',
      'Must contain at least $pairCount round entries.',
    );
  }

  final List<double> firstSamples = List<double>.filled(pairCount, 0.0);
  final List<double> secondSamples = List<double>.filled(pairCount, 0.0);
  double logRatioSum = 0.0;

  for (int r = 0; r < pairCount; r++) {
    final double refSample = referenceRoundMedians[r];
    final double candSample = candidateRoundMedians[r];
    final bool refFirst =
        effectiveSchedule[r].first == ComparisonSide.reference;
    final double first = refFirst ? refSample : candSample;
    final double second = refFirst ? candSample : refSample;
    firstSamples[r] = first;
    secondSamples[r] = second;
    logRatioSum += math.log(first / second);
  }

  return (
    firstRunSamples: List<double>.unmodifiable(firstSamples),
    secondRunSamples: List<double>.unmodifiable(secondSamples),
    meanFirstToSecondRatio: math.exp(logRatioSum / pairCount),
  );
}

/// Per-workload or overall release regression gate classification, in
/// increasing severity: a run's verdict is its most severe row's.
enum WorkloadVerdict {
  /// Nothing blocks and nothing is listed.
  pass,

  /// A time difference listed for the owner and accepted: within the line,
  /// or over 3% against `0.2.1` with the same work; a card with a listed row
  /// does not land unattended.
  listed,

  /// A row the owner decides: its work A/A (R′/R) lies outside `±0.10%`, so
  /// its work result is void.
  review,

  /// More work than the line, RSS above `1.10`, or more than 3% slower
  /// without the same work (a Flutter row, which has no work count, or a
  /// core row in a release run).
  block;

  /// Uppercase status token emitted in tables and JSON payloads.
  String get label {
    switch (this) {
      case WorkloadVerdict.pass:
        return 'PASS';
      case WorkloadVerdict.listed:
        return 'LISTED';
      case WorkloadVerdict.review:
        return 'REVIEW';
      case WorkloadVerdict.block:
        return 'BLOCK';
    }
  }
}

/// Confidence interval around the candidate-to-reference latency ratio.
final class RatioInterval {
  /// Creates a [RatioInterval].
  const RatioInterval({
    required this.pointEstimate,
    required this.ciLow,
    required this.ciHigh,
  });

  /// Point estimate of `candidate / reference`.
  final double pointEstimate;

  /// Lower bound of the confidence interval (`0` when unbounded).
  final double ciLow;

  /// Upper bound of the confidence interval (infinite when unbounded).
  final double ciHigh;

  /// Full width `ciHigh - ciLow` of the confidence interval.
  double get width => ciHigh - ciLow;

  /// Half-width `(ciHigh - ciLow) * 0.5` (`±` margin around interval midpoint).
  double get halfWidth => (ciHigh - ciLow) * 0.5;
}

/// Evaluated head-to-head comparison for a single workload across `N` rounds.
final class WorkloadComparisonResult {
  /// Creates a [WorkloadComparisonResult].
  const WorkloadComparisonResult({
    required this.suite,
    required this.id,
    required this.label,
    required this.unit,
    required this.referenceMedian,
    required this.candidateMedian,
    required this.referenceRoundMedians,
    required this.candidateRoundMedians,
    required this.ratio,
    required this.ciLow,
    required this.ciHigh,
    required this.verdict,
    this.roundLogRatios = const <double>[],
    this.firstRunRoundMedians = const <double>[],
    this.secondRunRoundMedians = const <double>[],
    this.firstToSecondMeanRatio,
    this.equivalenceBandLow = defaultEquivalenceBandLow,
    this.equivalenceBandHigh = defaultEquivalenceBandHigh,
    this.acceptedLabel,
    this.acceptedCauses = const <String>[],
  });

  /// Suite identifier (`core` or `flutter`).
  final String suite;

  /// Stable workload identifier.
  final String id;

  /// Human-readable workload description.
  final String label;

  /// Measurement unit (`us`).
  final String unit;

  /// Across-round median latency of the `0.2.1` reference build.
  final double referenceMedian;

  /// Across-round median latency of the candidate build.
  final double candidateMedian;

  /// Per-round medians recorded on the `0.2.1` reference build.
  final List<double> referenceRoundMedians;

  /// Per-round medians recorded on the candidate build.
  final List<double> candidateRoundMedians;

  /// Per-round paired log ratios `log(candidate / reference)` the interval is
  /// computed from (see [pairedRoundLogRatio]).
  final List<double> roundLogRatios;

  /// Per-round medians of whichever side executed first in each round.
  final List<double> firstRunRoundMedians;

  /// Per-round medians of whichever side executed second in each round.
  final List<double> secondRunRoundMedians;

  /// Geometric mean ratio of first-run against second-run samples across rounds,
  /// when precomputed.
  final double? firstToSecondMeanRatio;

  /// Candidate-to-reference ratio estimate (`exp` of the Hodges-Lehmann
  /// estimate of [roundLogRatios]).
  final double ratio;

  /// Lower bound of the 95% Wilcoxon signed-rank confidence interval.
  final double ciLow;

  /// Upper bound of the 95% Wilcoxon signed-rank confidence interval.
  final double ciHigh;

  /// Lower bound of the equivalence band (`0.99`).
  final double equivalenceBandLow;

  /// Upper bound of the equivalence band (`1.01`).
  final double equivalenceBandHigh;

  /// Evaluated gate verdict (`PASS`, `LISTED` or `BLOCK`).
  final WorkloadVerdict verdict;

  /// The `listed: accepted (<decisions>)` label when [ratio] exceeds
  /// [flutterBlockRatio] within an owner-accepted ratio, or `null` otherwise.
  final String? acceptedLabel;

  /// Causes from the accepted entry that decided [acceptedLabel].
  final List<String> acceptedCauses;

  /// Paired alternating rounds executed for this workload.
  int get roundsExecuted =>
      math.min(referenceRoundMedians.length, candidateRoundMedians.length);

  /// Full width `ciHigh - ciLow` of the 95% confidence interval.
  double get ciWidth => ciHigh - ciLow;

  /// Half-width `(ciHigh - ciLow) * 0.5` (`±` ratio margin).
  double get ciHalfWidth => (ciHigh - ciLow) * 0.5;

  /// Formatted `±X.X%` CI half-width summary string.
  String get formattedCiWidth => ciHalfWidth.isFinite
      ? '±${(ciHalfWidth * 100.0).toStringAsFixed(1)}%'
      : '±inf';

  /// Whether this workload passes a standard gate check.
  bool get passed => verdict == WorkloadVerdict.pass;

  /// Whether `[ciLow, ciHigh]` straddles `1.0` (`ciLow <= 1.0 && ciHigh >= 1.0`).
  bool get ciStraddlesUnity => ciLow <= 1.0 && ciHigh >= 1.0;

  /// Whether `[ciLow, ciHigh]` lies wholly outside
  /// `[equivalenceBandLow, equivalenceBandHigh]`.
  bool get ciWhollyOutsideBand =>
      ciHigh < equivalenceBandLow - _thresholdEpsilon ||
      ciLow > equivalenceBandHigh + _thresholdEpsilon;

  /// Whether `[ciLow, ciHigh]` is consistent with the
  /// `[equivalenceBandLow, equivalenceBandHigh]` equivalence band via
  /// [satisfiesEquivalenceBand].
  bool get ciSatisfiesEquivalenceBand => satisfiesEquivalenceBand(
    ciLow: ciLow,
    ciHigh: ciHigh,
    bandLow: equivalenceBandLow,
    bandHigh: equivalenceBandHigh,
  );

  /// Whether this workload passes a `--self-check` run (`passed` is `true` and
  /// [ciSatisfiesEquivalenceBand] holds).
  bool get passedSelfCheck => passed && ciSatisfiesEquivalenceBand;

  /// First-run medians resolved from [firstRunRoundMedians] or derived from
  /// [referenceRoundMedians] and [candidateRoundMedians] via
  /// [buildRoundOrderSchedule].
  List<double> get resolvedFirstRunMedians {
    if (firstRunRoundMedians.isNotEmpty) {
      return firstRunRoundMedians;
    }
    return computeOrderEffectSamples(
      referenceRoundMedians: referenceRoundMedians,
      candidateRoundMedians: candidateRoundMedians,
    ).firstRunSamples;
  }

  /// Second-run medians resolved from [secondRunRoundMedians] or derived from
  /// [referenceRoundMedians] and [candidateRoundMedians] via
  /// [buildRoundOrderSchedule].
  List<double> get resolvedSecondRunMedians {
    if (secondRunRoundMedians.isNotEmpty) {
      return secondRunRoundMedians;
    }
    return computeOrderEffectSamples(
      referenceRoundMedians: referenceRoundMedians,
      candidateRoundMedians: candidateRoundMedians,
    ).secondRunSamples;
  }

  /// Geometric mean ratio of first-run against second-run samples across rounds.
  double get resolvedFirstToSecondMeanRatio {
    final double? precomputed = firstToSecondMeanRatio;
    if (precomputed != null) {
      return precomputed;
    }
    final List<double> first = resolvedFirstRunMedians;
    final List<double> second = resolvedSecondRunMedians;
    final int count = math.min(first.length, second.length);
    if (count == 0) {
      return 1.0;
    }
    double logSum = 0.0;
    for (int i = 0; i < count; i++) {
      logSum += math.log(first[i] / second[i]);
    }
    return math.exp(logSum / count);
  }

  /// Serializes this workload comparison to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'suite': suite,
    'id': id,
    'label': label,
    'unit': unit,
    'rounds': roundsExecuted,
    'referenceMedian': _round4(referenceMedian),
    'candidateMedian': _round4(candidateMedian),
    'referenceRoundMedians': referenceRoundMedians
        .map(_round4)
        .toList(growable: false),
    'candidateRoundMedians': candidateRoundMedians
        .map(_round4)
        .toList(growable: false),
    'roundLogRatios': roundLogRatios.map(_round6).toList(growable: false),
    'firstToSecondMeanRatio': _round4(resolvedFirstToSecondMeanRatio),
    'ratio': _round4(ratio),
    'ciLow': _finiteOrNull(ciLow),
    'ciHigh': _finiteOrNull(ciHigh),
    'ciWidth': _finiteOrNull(ciWidth),
    'ciHalfWidth': _finiteOrNull(ciHalfWidth),
    'satisfiesEquivalenceBand': ciSatisfiesEquivalenceBand,
    'verdict': verdict.label,
    'acceptedLabel': ?acceptedLabel,
    if (acceptedCauses.isNotEmpty) 'acceptedCauses': acceptedCauses,
  };
}

/// Peak resident set size comparison for a per-workload worker process (or a
/// shared suite harness when [workloadId] is omitted).
final class RssComparisonResult {
  /// Creates an [RssComparisonResult].
  const RssComparisonResult({
    required this.suite,
    required this.referencePeakRssBytes,
    required this.candidatePeakRssBytes,
    required this.ratio,
    required this.deltaPercent,
    required this.thresholdRatio,
    required this.verdict,
    this.workloadId,
    this.label,
  });

  /// Target suite identifier (`core` or `flutter`).
  final String suite;

  /// Per-workload identifier when measured per workload, or `null` for a shared
  /// suite target.
  final String? workloadId;

  /// Optional human-readable workload or suite description.
  final String? label;

  /// Peak resident set size in bytes observed for the reference build.
  final int referencePeakRssBytes;

  /// Peak resident set size in bytes observed for the candidate build.
  final int candidatePeakRssBytes;

  /// Ratio `candidatePeakRssBytes / referencePeakRssBytes`.
  final double ratio;

  /// Signed percentage growth `(ratio - 1.0) * 100`.
  final double deltaPercent;

  /// Maximum allowed RSS ratio (`1.10` for `+10%` growth).
  final double thresholdRatio;

  /// RSS gate verdict (`PASS` or `BLOCK`).
  final WorkloadVerdict verdict;

  /// Identifier displayed in tabular output (`workloadId` or `<suite>_suite`).
  String get targetId => workloadId ?? '${suite}_suite';

  /// Whether RSS growth stayed at or below the threshold.
  bool get passed => verdict != WorkloadVerdict.block;

  /// Reference peak RSS in MiB.
  double get referencePeakRssMb => referencePeakRssBytes / (1024.0 * 1024.0);

  /// Candidate peak RSS in MiB.
  double get candidatePeakRssMb => candidatePeakRssBytes / (1024.0 * 1024.0);

  /// Serializes this RSS comparison to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'suite': suite,
    'workloadId': ?workloadId,
    'label': ?label,
    'referencePeakRssBytes': referencePeakRssBytes,
    'candidatePeakRssBytes': candidatePeakRssBytes,
    'referencePeakRssMb': _round2(referencePeakRssMb),
    'candidatePeakRssMb': _round2(candidatePeakRssMb),
    'ratio': _round4(ratio),
    'deltaPercent': _round2(deltaPercent),
    'thresholdRatio': thresholdRatio,
    'verdict': verdict.label,
  };
}

/// Aggregated head-to-head regression gate report across all suites and RSS checks.
final class ReleaseGateReport {
  /// Creates a [ReleaseGateReport].
  const ReleaseGateReport({
    required this.rounds,
    required this.workloads,
    required this.rssChecks,
    this.maxRounds = defaultMaxAdaptiveRounds,
    this.selfCheck = false,
    this.confidenceLevel = defaultConfidenceLevel,
    this.equivalenceBandLow = defaultEquivalenceBandLow,
    this.equivalenceBandHigh = defaultEquivalenceBandHigh,
    this.targetCiHalfWidth = defaultTargetCiHalfWidth,
    this.rssRatioThreshold = defaultMaxRssRatio,
    this.maxOrderEffectRatio = defaultMaxOrderEffectRatio,
  });

  /// Initial number of alternating rounds scheduled per workload/suite.
  final int rounds;

  /// Maximum number of alternating rounds permitted per workload under adaptive
  /// CI narrowing (`30` by default).
  final int maxRounds;

  /// Evaluated workload comparisons.
  final List<WorkloadComparisonResult> workloads;

  /// Evaluated peak RSS checks.
  final List<RssComparisonResult> rssChecks;

  /// Whether this report ran `--self-check` (reference compared against itself,
  /// checking per-suite first-run vs second-run order bias and verifying every
  /// workload's interval reaches the `[0.99x, 1.01x]` equivalence band).
  final bool selfCheck;

  /// Confidence level of each workload's Wilcoxon signed-rank interval (`0.95`).
  final double confidenceLevel;

  /// Lower bound of the equivalence band (`0.99`).
  final double equivalenceBandLow;

  /// Upper bound of the equivalence band (`1.01`).
  final double equivalenceBandHigh;

  /// Half-width (`0.0075` = `±0.75%`) the two-stage rule sizes rounds for.
  final double targetCiHalfWidth;

  /// Peak RSS ratio failure threshold (`1.10`).
  final double rssRatioThreshold;

  /// Maximum allowed per-suite first-run vs second-run geometric mean ratio in
  /// `--self-check` (`1.01`).
  final double maxOrderEffectRatio;

  /// Effective cap `max(rounds, maxRounds)` on adaptive rounds.
  int get effectiveMaxRounds => math.max(rounds, maxRounds);

  /// Workloads listed: estimate above `1.010`, at most `1.03`.
  List<WorkloadComparisonResult> get listedWorkloads => workloads
      .where(
        (WorkloadComparisonResult w) => w.verdict == WorkloadVerdict.listed,
      )
      .toList(growable: false);

  /// Whether any workload or any RSS check blocks.
  bool get hasBlocks =>
      workloads.any(
        (WorkloadComparisonResult w) => w.verdict == WorkloadVerdict.block,
      ) ||
      rssChecks.any((RssComparisonResult r) => !r.passed);

  /// Workloads that fail a [selfCheck] run because their CI lies wholly outside
  /// `[equivalenceBandLow, equivalenceBandHigh]`.
  List<WorkloadComparisonResult> get selfCheckBandFailures {
    if (!selfCheck) {
      return const <WorkloadComparisonResult>[];
    }
    return workloads
        .where((WorkloadComparisonResult w) => !w.ciSatisfiesEquivalenceBand)
        .toList(growable: false);
  }

  int get _orderEffectPairCount {
    int count = 0;
    for (final WorkloadComparisonResult w in workloads) {
      count += math.min(
        w.resolvedFirstRunMedians.length,
        w.resolvedSecondRunMedians.length,
      );
    }
    return count;
  }

  /// Geometric mean ratio of first-run against second-run samples computed
  /// independently for each present suite (`core`, `flutter`, etc.) so
  /// unbiased suites cannot dilute suite-specific order bias.
  Map<String, double> get suiteOrderEffectRatios {
    final Map<String, ({double logSum, int count})> accum =
        <String, ({double logSum, int count})>{};
    for (final WorkloadComparisonResult w in workloads) {
      final List<double> first = w.resolvedFirstRunMedians;
      final List<double> second = w.resolvedSecondRunMedians;
      final int n = math.min(first.length, second.length);
      if (n == 0) {
        continue;
      }
      double wLogSum = 0.0;
      for (int i = 0; i < n; i++) {
        wLogSum += math.log(first[i] / second[i]);
      }
      final ({double logSum, int count})? prev = accum[w.suite];
      accum[w.suite] = (
        logSum: (prev?.logSum ?? 0.0) + wLogSum,
        count: (prev?.count ?? 0) + n,
      );
    }
    return Map<String, double>.unmodifiable(<String, double>{
      for (final MapEntry<String, ({double logSum, int count})> entry
          in accum.entries)
        entry.key: math.exp(entry.value.logSum / entry.value.count),
    });
  }

  /// Overall geometric mean ratio of first-run against second-run samples
  /// across all workloads and rounds (`1.0` when no paired samples exist).
  double get firstToSecondMeanRatio {
    double logSum = 0.0;
    int totalPairs = 0;
    for (final WorkloadComparisonResult w in workloads) {
      final List<double> first = w.resolvedFirstRunMedians;
      final List<double> second = w.resolvedSecondRunMedians;
      final int n = math.min(first.length, second.length);
      for (int i = 0; i < n; i++) {
        logSum += math.log(first[i] / second[i]);
        totalPairs++;
      }
    }
    if (totalPairs == 0) {
      return 1.0;
    }
    return math.exp(logSum / totalPairs);
  }

  static double _ratioMagnitude(double ratio) {
    if (ratio <= 0.0 || !ratio.isFinite) {
      return 1.0;
    }
    return math.max(ratio, 1.0 / ratio);
  }

  /// Worst-case symmetric magnitude `max(r, 1 / r)` across all present suites
  /// (and overall).
  double get orderEffectMagnitude {
    if (_orderEffectPairCount == 0) {
      return 1.0;
    }
    double worst = _ratioMagnitude(firstToSecondMeanRatio);
    for (final double suiteRatio in suiteOrderEffectRatios.values) {
      final double mag = _ratioMagnitude(suiteRatio);
      if (mag > worst) {
        worst = mag;
      }
    }
    return worst;
  }

  /// Whether [selfCheck] detected a per-suite or overall first-run vs
  /// second-run order effect exceeding [maxOrderEffectRatio] (`1.01x`).
  bool get hasOrderEffectFailure =>
      selfCheck &&
      _orderEffectPairCount > 0 &&
      orderEffectMagnitude > maxOrderEffectRatio + _thresholdEpsilon;

  /// Diagnostic failure message when [hasOrderEffectFailure] is `true`, or
  /// `null` when every suite's order effect is within [maxOrderEffectRatio].
  String? get orderEffectFailureMessage {
    if (!hasOrderEffectFailure) {
      return null;
    }
    final Map<String, double> bySuite = suiteOrderEffectRatios;
    for (final MapEntry<String, double> entry in bySuite.entries) {
      final double ratio = entry.value;
      final double mag = _ratioMagnitude(ratio);
      if (mag > maxOrderEffectRatio + _thresholdEpsilon) {
        if (ratio > maxOrderEffectRatio + _thresholdEpsilon) {
          return 'Self-check failed (${entry.key} suite): geometric mean '
              'first-run/second-run ratio ${ratio.toStringAsFixed(3)}x exceeds '
              '${maxOrderEffectRatio.toStringAsFixed(2)}x order-effect limit.';
        }
        final double inverse = 1.0 / ratio;
        return 'Self-check failed (${entry.key} suite): geometric mean '
            'first-run/second-run ratio ${ratio.toStringAsFixed(3)}x '
            '(second-run/first-run ${inverse.toStringAsFixed(3)}x) exceeds '
            '${maxOrderEffectRatio.toStringAsFixed(2)}x order-effect limit.';
      }
    }
    final double ratio = firstToSecondMeanRatio;
    if (ratio > maxOrderEffectRatio + _thresholdEpsilon) {
      return 'Self-check failed: geometric mean first-run/second-run ratio '
          '${ratio.toStringAsFixed(3)}x exceeds '
          '${maxOrderEffectRatio.toStringAsFixed(2)}x order-effect limit.';
    }
    final double inverse = 1.0 / ratio;
    return 'Self-check failed: geometric mean first-run/second-run ratio '
        '${ratio.toStringAsFixed(3)}x (second-run/first-run '
        '${inverse.toStringAsFixed(3)}x) exceeds '
        '${maxOrderEffectRatio.toStringAsFixed(2)}x order-effect limit.';
  }

  /// Whether the Flutter suite passes: no workload blocks or is listed, every
  /// RSS check passes, and in [selfCheck] runs every workload's interval
  /// reaches `[equivalenceBandLow, equivalenceBandHigh]` (`[0.99x, 1.01x]`)
  /// and every suite's order effect stays within [maxOrderEffectRatio].
  bool get passed => overallVerdict == WorkloadVerdict.pass;

  /// Verdict of the Flutter suite: BLOCK when any workload or RSS check
  /// blocks, or (in [selfCheck] runs) a band or order-effect check fails;
  /// otherwise LISTED when any workload is listed; otherwise PASS.
  WorkloadVerdict get overallVerdict {
    if (hasBlocks ||
        selfCheckBandFailures.isNotEmpty ||
        hasOrderEffectFailure) {
      return WorkloadVerdict.block;
    }
    if (listedWorkloads.isNotEmpty) {
      return WorkloadVerdict.listed;
    }
    return WorkloadVerdict.pass;
  }

  /// Serializes this report to JSON.
  Map<String, Object?> toJson({
    Map<String, Object?>? host,
    Map<String, Object?>? reference,
    Map<String, Object?>? candidate,
  }) {
    final String? orderMsg = orderEffectFailureMessage;
    final List<WorkloadComparisonResult> bandFails = selfCheckBandFailures;
    final List<WorkloadComparisonResult> listed = listedWorkloads;
    final Map<String, double> bySuite = suiteOrderEffectRatios;
    return <String, Object?>{
      'selfCheck': selfCheck,
      'verdict': overallVerdict.label,
      'rounds': rounds,
      'maxRounds': effectiveMaxRounds,
      'statistic': <String, Object?>{
        'roundStatistic': 'index-paired median log ratio',
        'interval': 'Hodges-Lehmann with exact Wilcoxon signed-rank bounds',
        'confidenceLevel': confidenceLevel,
        'blockRatio': flutterBlockRatio,
        'listRatio': flutterListRatio,
        'equivalenceBandLow': equivalenceBandLow,
        'equivalenceBandHigh': equivalenceBandHigh,
        'targetCiHalfWidth': targetCiHalfWidth,
        'maxAdaptiveRounds': effectiveMaxRounds,
        'rssRatioThreshold': rssRatioThreshold,
        'maxOrderEffectRatio': maxOrderEffectRatio,
      },
      if (selfCheck)
        'orderEffect': <String, Object?>{
          'firstToSecondMeanRatio': _round4(firstToSecondMeanRatio),
          'secondToFirstMeanRatio': _round4(1.0 / firstToSecondMeanRatio),
          'bySuite': <String, Object?>{
            for (final MapEntry<String, double> e in bySuite.entries)
              e.key: _round4(e.value),
          },
          'magnitude': _round4(orderEffectMagnitude),
          'thresholdRatio': maxOrderEffectRatio,
          'passed': !hasOrderEffectFailure,
          'failureMessage': ?orderMsg,
        },
      if (listed.isNotEmpty)
        'listedWorkloads': listed
            .map((WorkloadComparisonResult w) => w.id)
            .toList(growable: false),
      if (bandFails.isNotEmpty) ...<String, Object?>{
        'selfCheckBandFailures': bandFails
            .map((WorkloadComparisonResult w) => w.id)
            .toList(growable: false),
      },
      'host': ?host,
      'reference': ?reference,
      'candidate': ?candidate,
      'workloads': workloads
          .map((WorkloadComparisonResult w) => w.toJson())
          .toList(growable: false),
      'rss': rssChecks
          .map((RssComparisonResult r) => r.toJson())
          .toList(growable: false),
    };
  }

  /// Formats a human-readable comparison table for `stdout`.
  String formatStdoutTable({
    required String referenceSummary,
    required String candidateSummary,
    required String hostSummary,
  }) {
    final String heading = selfCheck
        ? '=== Release Regression Gate (Self-Check: Reference vs Reference) ==='
        : '=== Release Regression Gate (Candidate vs Published 0.2.1) ===';
    final String targetCiPct = (targetCiHalfWidth * 100.0).toStringAsFixed(2);
    final String bandText =
        '[${equivalenceBandLow.toStringAsFixed(2)}x, '
        '${equivalenceBandHigh.toStringAsFixed(2)}x]';
    final String selfCheckNote = selfCheck
        ? ' (self-check: CI must reach equivalence band $bandText; suite order effect <= '
              '${maxOrderEffectRatio.toStringAsFixed(2)}x)'
        : '';

    final StringBuffer out = StringBuffer()
      ..writeln(heading)
      ..writeln('Host:      $hostSummary')
      ..writeln('Reference: $referenceSummary')
      ..writeln('Candidate: $candidateSummary')
      ..writeln(
        'Protocol:  $rounds initial alternating rounds '
        '(two-stage n up to $effectiveMaxRounds rounds for CI ±$targetCiPct%; '
        'odd: ref -> cand, even: cand -> ref), '
        'index-paired per-round log ratios, Hodges-Lehmann estimate with exact '
        '${(confidenceLevel * 100.0).toStringAsFixed(0)}% Wilcoxon signed-rank CI, '
        'BLOCK if the estimate > ${flutterBlockRatio.toStringAsFixed(2)}x, '
        'LISTED if > ${flutterListRatio.toStringAsFixed(3)}x, '
        'RSS <= +${((rssRatioThreshold - 1.0) * 100.0).toStringAsFixed(0)}%$selfCheckNote',
      )
      ..writeln();

    int idWidth = 'Workload'.length;
    for (final WorkloadComparisonResult w in workloads) {
      if (w.id.length > idWidth) {
        idWidth = w.id.length;
      }
    }

    String padRight(String s, int width) => s.padRight(width);
    String padLeft(String s, int width) => s.padLeft(width);

    final String orderHeader = selfCheck ? '${padLeft('1st/2nd', 7)}  ' : '';
    final String orderRule = selfCheck ? '${'-' * 7}  ' : '';

    out.writeln(
      '${padRight('Suite', 7)}  '
      '${padRight('Workload', idWidth)}  '
      '${padLeft('Rounds', 6)}  '
      '${padLeft('Ref p50', 11)}  '
      '${padLeft('Cand p50', 11)}  '
      '${padLeft('Ratio', 7)}  '
      '$orderHeader'
      '${padRight('95% Wilcoxon CI', 19)}  '
      '${padLeft('CI Width', 8)}  '
      'Verdict',
    );
    out.writeln(
      '${'-' * 7}  '
      '${'-' * idWidth}  '
      '${'-' * 6}  '
      '${'-' * 11}  '
      '${'-' * 11}  '
      '${'-' * 7}  '
      '$orderRule'
      '${'-' * 19}  '
      '${'-' * 8}  '
      '${'-' * 7}',
    );

    for (final WorkloadComparisonResult w in workloads) {
      final String ciText = _formatCi(w.ciLow, w.ciHigh);
      final String orderCol = selfCheck
          ? '${padLeft('${w.resolvedFirstToSecondMeanRatio.toStringAsFixed(3)}x', 7)}  '
          : '';
      final String wBandText =
          '[${w.equivalenceBandLow.toStringAsFixed(2)}x, '
          '${w.equivalenceBandHigh.toStringAsFixed(2)}x]';
      final String verdictText;
      if (selfCheck && !w.ciSatisfiesEquivalenceBand) {
        verdictText = 'BLOCK (CI outside $wBandText)';
      } else if (w.acceptedLabel != null) {
        verdictText = '${w.verdict.label} (${w.acceptedLabel})';
      } else {
        verdictText = w.verdict.label;
      }
      out.writeln(
        '${padRight(w.suite, 7)}  '
        '${padRight(w.id, idWidth)}  '
        '${padLeft('${w.roundsExecuted}', 6)}  '
        '${padLeft(formatLatencyUs(w.referenceMedian), 11)}  '
        '${padLeft(formatLatencyUs(w.candidateMedian), 11)}  '
        '${padLeft('${w.ratio.toStringAsFixed(3)}x', 7)}  '
        '$orderCol'
        '${padRight(ciText, 19)}  '
        '${padLeft(w.formattedCiWidth, 8)}  '
        '$verdictText',
      );
    }

    if (rssChecks.isNotEmpty) {
      int rssTargetWidth = idWidth;
      for (final RssComparisonResult r in rssChecks) {
        if (r.targetId.length > rssTargetWidth) {
          rssTargetWidth = r.targetId.length;
        }
      }

      out
        ..writeln()
        ..writeln(
          '${padRight('Suite', 7)}  '
          '${padRight('Peak RSS Target', rssTargetWidth)}  '
          '${padLeft('Ref RSS', 11)}  '
          '${padLeft('Cand RSS', 11)}  '
          '${padLeft('Ratio', 7)}  '
          '${padLeft('Delta', 8)}  '
          '${padLeft('Limit', 8)}  '
          'Verdict',
        )
        ..writeln(
          '${'-' * 7}  '
          '${'-' * rssTargetWidth}  '
          '${'-' * 11}  '
          '${'-' * 11}  '
          '${'-' * 7}  '
          '${'-' * 8}  '
          '${'-' * 8}  '
          '${'-' * 7}',
        );
      for (final RssComparisonResult r in rssChecks) {
        final String sign = r.deltaPercent >= 0 ? '+' : '';
        out.writeln(
          '${padRight(r.suite, 7)}  '
          '${padRight(r.targetId, rssTargetWidth)}  '
          '${padLeft('${r.referencePeakRssMb.toStringAsFixed(2)} MiB', 11)}  '
          '${padLeft('${r.candidatePeakRssMb.toStringAsFixed(2)} MiB', 11)}  '
          '${padLeft('${r.ratio.toStringAsFixed(3)}x', 7)}  '
          '${padLeft('$sign${r.deltaPercent.toStringAsFixed(1)}%', 8)}  '
          '${padLeft('<=${r.thresholdRatio.toStringAsFixed(2)}x', 8)}  '
          '${r.verdict.label}',
        );
      }
    }

    final List<WorkloadComparisonResult> listedList = listedWorkloads;
    if (listedList.isNotEmpty) {
      final String details = listedList
          .map((WorkloadComparisonResult w) {
            final String causes = w.acceptedCauses.join('; ');
            final String accepted = w.acceptedLabel == null
                ? ''
                : '; ${w.acceptedLabel}'
                      '${causes.isEmpty ? '' : ': $causes'}';
            return '${w.id} ${w.ratio.toStringAsFixed(4)}x '
                '(${w.roundsExecuted} rounds, ${_formatCi(w.ciLow, w.ciHigh)}'
                '$accepted)';
          })
          .join(', ');
      out
        ..writeln()
        ..writeln('LISTED (accepted; the owner sees them): $details.');
    }

    if (selfCheck && _orderEffectPairCount > 0) {
      final Map<String, double> bySuite = suiteOrderEffectRatios;
      final String suiteSummary = bySuite.entries
          .map(
            (MapEntry<String, double> e) =>
                '${e.key}=${e.value.toStringAsFixed(3)}x',
          )
          .join(', ');
      out.writeln();
      if (hasOrderEffectFailure) {
        out.writeln(
          'Order effect ($suiteSummary): ${orderEffectFailureMessage!}',
        );
      } else {
        out.writeln(
          'Order effect: geometric mean first-run/second-run ratio '
          '${firstToSecondMeanRatio.toStringAsFixed(3)}x '
          '($suiteSummary; limit <=${maxOrderEffectRatio.toStringAsFixed(2)}x) PASS',
        );
      }
    }

    final List<WorkloadComparisonResult> bandFails = selfCheckBandFailures;
    if (bandFails.isNotEmpty) {
      final String details = bandFails
          .map(
            (WorkloadComparisonResult w) =>
                '${w.id} ${w.ratio.toStringAsFixed(3)}x '
                '${_formatCi(w.ciLow, w.ciHigh)}',
          )
          .join(', ');
      out.writeln(
        'Self-check failed: workload outside $bandText equivalence band ($details).',
      );
    }

    final int passCount = workloads
        .where(
          (WorkloadComparisonResult w) =>
              selfCheck ? w.passedSelfCheck : w.passed,
        )
        .length;
    final int listedCount = listedList.length;
    final int blockCount = workloads.length - passCount - listedCount;
    final int rssFailCount = rssChecks
        .where((RssComparisonResult r) => !r.passed)
        .length;

    out
      ..writeln()
      ..writeln(
        'Flutter verdict: ${overallVerdict.label} '
        '($passCount PASS, $listedCount LISTED, $blockCount workload BLOCK, '
        '$rssFailCount RSS BLOCK)',
      );
    return out.toString();
  }
}

/// Computes the exact median (`p50`) of a non-empty list of finite positive
/// numbers.
double computeMedian(List<double> values) {
  if (values.isEmpty) {
    throw ArgumentError.value(
      values,
      'values',
      'Cannot compute median of empty list.',
    );
  }
  final List<double> sorted = List<double>.of(values)..sort();
  final int mid = sorted.length >> 1;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

/// Returns the paired log ratio `log(candidate / reference)` for one round.
///
/// When both sides recorded their timed samples in execution order
/// ([referenceSamplesUs] and [candidateSamplesUs]), sample `i` on one side ran
/// the same work at the same point of its process's life as sample `i` on the
/// other, so the statistic is the median over the common indices of
/// `log(candidate[i] / reference[i])`. A process's allocation pattern is
/// deterministic, so garbage collections and JIT tier-ups land on the same
/// sample indices in every process of a build; pairing by index cancels that
/// schedule, which otherwise moves the median of one process's samples by the
/// gap between neighbouring order statistics. Without per-sample data it
/// falls back to `log(candidateMedianUs / referenceMedianUs)`.
double pairedRoundLogRatio({
  required double referenceMedianUs,
  required double candidateMedianUs,
  List<double>? referenceSamplesUs,
  List<double>? candidateSamplesUs,
}) {
  if (referenceSamplesUs != null &&
      candidateSamplesUs != null &&
      referenceSamplesUs.isNotEmpty &&
      candidateSamplesUs.isNotEmpty) {
    final int n = math.min(
      referenceSamplesUs.length,
      candidateSamplesUs.length,
    );
    final List<double> logRatios = <double>[];
    for (int i = 0; i < n; i++) {
      final double r = referenceSamplesUs[i];
      final double c = candidateSamplesUs[i];
      if (r > 0.0 && c > 0.0 && r.isFinite && c.isFinite) {
        logRatios.add(math.log(c / r));
      }
    }
    if (logRatios.isNotEmpty) {
      return computeMedian(logRatios);
    }
  }
  if (!(referenceMedianUs > 0.0) || !(candidateMedianUs > 0.0)) {
    throw ArgumentError('Round medians must be finite and > 0.');
  }
  return math.log(candidateMedianUs / referenceMedianUs);
}

/// [pairedRoundLogRatio] with the mean in place of the median over the
/// index-paired samples: the report prints it beside the median, since the
/// median of paired ratios does not compose across pairs. Without per-sample
/// data it falls back to `log(candidateMedianUs / referenceMedianUs)`.
double pairedRoundMeanLogRatio({
  required double referenceMedianUs,
  required double candidateMedianUs,
  List<double>? referenceSamplesUs,
  List<double>? candidateSamplesUs,
}) {
  if (referenceSamplesUs != null && candidateSamplesUs != null) {
    final int n = math.min(
      referenceSamplesUs.length,
      candidateSamplesUs.length,
    );
    double sum = 0.0;
    int count = 0;
    for (int i = 0; i < n; i++) {
      final double r = referenceSamplesUs[i];
      final double c = candidateSamplesUs[i];
      if (r > 0.0 && c > 0.0 && r.isFinite && c.isFinite) {
        sum += math.log(c / r);
        count++;
      }
    }
    if (count > 0) {
      return sum / count;
    }
  }
  if (!(referenceMedianUs > 0.0) || !(candidateMedianUs > 0.0)) {
    throw ArgumentError('Round medians must be finite and > 0.');
  }
  return math.log(candidateMedianUs / referenceMedianUs);
}

/// Returns the exact null distribution of the Wilcoxon signed-rank statistic
/// `T+` for [n] observations as a cumulative table: entry `k` is
/// `P(T+ <= k)` for `k` in `0..n(n+1)/2`.
List<double> wilcoxonSignedRankCdf(int n) {
  if (n < 0) {
    throw ArgumentError.value(n, 'n', 'Must be >= 0.');
  }
  final int maxSum = n * (n + 1) ~/ 2;
  List<double> mass = List<double>.filled(maxSum + 1, 0.0)..[0] = 1.0;
  for (int rank = 1; rank <= n; rank++) {
    final List<double> next = List<double>.filled(maxSum + 1, 0.0);
    for (int k = 0; k <= maxSum; k++) {
      final double p = mass[k];
      if (p == 0.0) {
        continue;
      }
      next[k] += p * 0.5;
      next[k + rank] += p * 0.5;
    }
    mass = next;
  }
  final List<double> cdf = List<double>.filled(maxSum + 1, 0.0);
  double running = 0.0;
  for (int k = 0; k <= maxSum; k++) {
    running += mass[k];
    cdf[k] = running;
  }
  return cdf;
}

/// Returns the 1-based rank `k` of the lower Walsh-average bound of the exact
/// [confidenceLevel] Wilcoxon signed-rank interval for [n] observations, or
/// `0` when [n] is too small for any interval to reach [confidenceLevel].
///
/// The interval `[W(k), W(M + 1 - k)]` over the `M = n(n+1)/2` sorted Walsh
/// averages has coverage `1 - 2 * P(T+ <= k - 1)`; `k` is the largest rank
/// whose coverage is at least [confidenceLevel].
int wilcoxonLowerRank(int n, double confidenceLevel) {
  if (n < 1) {
    return 0;
  }
  return _wilcoxonLowerRankCache.putIfAbsent((n, confidenceLevel), () {
    final double alphaHalf = (1.0 - confidenceLevel) * 0.5;
    final List<double> cdf = wilcoxonSignedRankCdf(n);
    int k = 0;
    while (k < cdf.length && cdf[k] <= alphaHalf + 1e-12) {
      k++;
    }
    return k;
  });
}

final Map<(int, double), int> _wilcoxonLowerRankCache = <(int, double), int>{};

/// Hodges-Lehmann estimate of the location of [values] with its exact
/// [confidenceLevel] Wilcoxon signed-rank confidence interval, all on the
/// scale of [values].
///
/// The interval is distribution-free: its coverage is exact whenever the
/// values are independent and symmetric about their centre, whatever their
/// spread or tails, so a round that ran slowly as a whole widens the interval
/// by one rank instead of dragging a mean. Under a self-check, reference and
/// candidate are exchangeable within each round and the alternating order
/// makes any order effect symmetric, so the per-round log ratios are
/// symmetric about zero. When [values] has too few entries to reach
/// [confidenceLevel], the bounds are infinite.
({double estimate, double low, double high}) hodgesLehmannInterval(
  List<double> values, {
  double confidenceLevel = defaultConfidenceLevel,
}) {
  if (values.isEmpty) {
    throw ArgumentError('values must be non-empty.');
  }
  if (confidenceLevel <= 0.0 || confidenceLevel >= 1.0) {
    throw ArgumentError.value(
      confidenceLevel,
      'confidenceLevel',
      'Must lie strictly between 0.0 and 1.0.',
    );
  }
  final int n = values.length;
  final List<double> walsh = <double>[];
  for (int i = 0; i < n; i++) {
    for (int j = i; j < n; j++) {
      walsh.add((values[i] + values[j]) * 0.5);
    }
  }
  walsh.sort();
  final double estimate = _medianSortedUnchecked(walsh);
  final int k = wilcoxonLowerRank(n, confidenceLevel);
  if (k < 1) {
    return (
      estimate: estimate,
      low: double.negativeInfinity,
      high: double.infinity,
    );
  }
  return (estimate: estimate, low: walsh[k - 1], high: walsh[walsh.length - k]);
}

/// Computes the candidate-to-reference ratio estimate and its exact
/// [confidenceLevel] interval from per-round paired log ratios
/// ([roundLogRatios], see [pairedRoundLogRatio]).
///
/// The estimate is `exp` of the Hodges-Lehmann estimate of the rounds' log
/// ratios and the bounds are `exp` of its Wilcoxon signed-rank interval
/// ([hodgesLehmannInterval]). Each round pairs a reference and a candidate
/// process run back to back, so host drift between rounds cancels.
RatioInterval computePairedRatioInterval({
  required List<double> roundLogRatios,
  double confidenceLevel = defaultConfidenceLevel,
}) {
  for (final double v in roundLogRatios) {
    if (!v.isFinite) {
      throw ArgumentError.value(v, 'roundLogRatios', 'Must be finite.');
    }
  }
  final ({double estimate, double low, double high}) hl = hodgesLehmannInterval(
    roundLogRatios,
    confidenceLevel: confidenceLevel,
  );
  return RatioInterval(
    pointEstimate: math.exp(hl.estimate),
    ciLow: math.exp(hl.low),
    ciHigh: math.exp(hl.high),
  );
}

/// Evaluates whether `[ciLow, ciHigh]` is consistent with the equivalence band
/// `[bandLow, bandHigh]` (`[0.99x, 1.01x]` by default).
///
/// Fails only when the confidence interval lies wholly outside the band, so a
/// self-check fails on a demonstrated asymmetry larger than the `±1%` that
/// separate builds of identical source can show, and never on where a point
/// estimate happens to fall inside an interval that reaches the band.
bool satisfiesEquivalenceBand({
  required double ciLow,
  required double ciHigh,
  double bandLow = defaultEquivalenceBandLow,
  double bandHigh = defaultEquivalenceBandHigh,
}) {
  return ciHigh >= bandLow - _thresholdEpsilon &&
      ciLow <= bandHigh + _thresholdEpsilon;
}

/// Classifies a Flutter workload on its point [estimate] alone: BLOCK above
/// [acceptedRatio] (or [flutterBlockRatio] when omitted), LISTED above
/// [flutterListRatio], PASS otherwise. The interval is reported, never judged.
WorkloadVerdict classifyFlutterVerdict({
  required double estimate,
  double? acceptedRatio,
}) {
  final double blockRatio = acceptedRatio ?? flutterBlockRatio;
  if (estimate > blockRatio + _thresholdEpsilon) {
    return WorkloadVerdict.block;
  }
  if (estimate > flutterListRatio + _thresholdEpsilon) {
    return WorkloadVerdict.listed;
  }
  return WorkloadVerdict.pass;
}

/// Computes the per-round paired log ratios for a workload (see
/// [pairedRoundLogRatio]), using the per-round timed samples when both sides
/// recorded them.
List<double> computeRoundLogRatios({
  required List<double> referenceRoundMedians,
  required List<double> candidateRoundMedians,
  List<List<double>?>? referenceRoundSamples,
  List<List<double>?>? candidateRoundSamples,
}) {
  final int rounds = math.min(
    referenceRoundMedians.length,
    candidateRoundMedians.length,
  );
  return List<double>.generate(
    rounds,
    (int r) => pairedRoundLogRatio(
      referenceMedianUs: referenceRoundMedians[r],
      candidateMedianUs: candidateRoundMedians[r],
      referenceSamplesUs:
          referenceRoundSamples != null && r < referenceRoundSamples.length
          ? referenceRoundSamples[r]
          : null,
      candidateSamplesUs:
          candidateRoundSamples != null && r < candidateRoundSamples.length
          ? candidateRoundSamples[r]
          : null,
    ),
    growable: false,
  );
}

/// Evaluates a single workload's paired ratio estimate, 95% Wilcoxon
/// signed-rank confidence interval, first-run vs second-run geometric mean
/// order effect, CI width, equivalence band status, and verdict
/// ([classifyFlutterVerdict]).
///
/// [referenceRoundSamples] and [candidateRoundSamples] hold each round's
/// timed samples in execution order when the workers recorded them.
WorkloadComparisonResult evaluateWorkloadVerdict({
  required String suite,
  required String id,
  required String label,
  required List<double> referenceRoundMedians,
  required List<double> candidateRoundMedians,
  List<List<double>?>? referenceRoundSamples,
  List<List<double>?>? candidateRoundSamples,
  List<RoundExecutionOrder>? schedule,
  String unit = 'us',
  double confidenceLevel = defaultConfidenceLevel,
  double equivalenceBandLow = defaultEquivalenceBandLow,
  double equivalenceBandHigh = defaultEquivalenceBandHigh,
  AcceptedAllowance? acceptedTime,
}) {
  if (referenceRoundMedians.isEmpty || candidateRoundMedians.isEmpty) {
    throw ArgumentError(
      'Reference and candidate round median lists must be non-empty.',
    );
  }
  final double refMedian = computeMedian(referenceRoundMedians);
  final double candMedian = computeMedian(candidateRoundMedians);
  final List<double> logRatios = computeRoundLogRatios(
    referenceRoundMedians: referenceRoundMedians,
    candidateRoundMedians: candidateRoundMedians,
    referenceRoundSamples: referenceRoundSamples,
    candidateRoundSamples: candidateRoundSamples,
  );
  final RatioInterval interval = computePairedRatioInterval(
    roundLogRatios: logRatios,
    confidenceLevel: confidenceLevel,
  );
  final ({
    List<double> firstRunSamples,
    List<double> secondRunSamples,
    double meanFirstToSecondRatio,
  })
  orderEffect = computeOrderEffectSamples(
    referenceRoundMedians: referenceRoundMedians,
    candidateRoundMedians: candidateRoundMedians,
    schedule: schedule,
  );
  final WorkloadVerdict verdict = classifyFlutterVerdict(
    estimate: interval.pointEstimate,
    acceptedRatio: acceptedTime?.allowance,
  );
  final bool isAcceptedListing =
      acceptedTime != null &&
      verdict == WorkloadVerdict.listed &&
      interval.pointEstimate > flutterBlockRatio + _thresholdEpsilon;
  final String? acceptedLabel = isAcceptedListing ? acceptedTime.label : null;
  final List<String> acceptedCauses = isAcceptedListing
      ? acceptedTime.causes
      : const <String>[];
  return WorkloadComparisonResult(
    suite: suite,
    id: id,
    label: label,
    unit: unit,
    referenceMedian: refMedian,
    candidateMedian: candMedian,
    referenceRoundMedians: List<double>.unmodifiable(referenceRoundMedians),
    candidateRoundMedians: List<double>.unmodifiable(candidateRoundMedians),
    roundLogRatios: List<double>.unmodifiable(logRatios),
    firstRunRoundMedians: orderEffect.firstRunSamples,
    secondRunRoundMedians: orderEffect.secondRunSamples,
    firstToSecondMeanRatio: orderEffect.meanFirstToSecondRatio,
    ratio: interval.pointEstimate,
    ciLow: interval.ciLow,
    ciHigh: interval.ciHigh,
    equivalenceBandLow: equivalenceBandLow,
    equivalenceBandHigh: equivalenceBandHigh,
    verdict: verdict,
    acceptedLabel: acceptedLabel,
    acceptedCauses: acceptedCauses,
  );
}

/// Evaluates candidate peak RSS against reference peak RSS, failing when growth
/// exceeds `(maxRssRatio - 1.0)` (`10%` by default).
RssComparisonResult evaluateRssVerdict({
  required String suite,
  required int referencePeakRssBytes,
  required int candidatePeakRssBytes,
  String? workloadId,
  String? label,
  double maxRssRatio = defaultMaxRssRatio,
}) {
  if (referencePeakRssBytes <= 0 || candidatePeakRssBytes < 0) {
    throw ArgumentError('Peak RSS byte counts must be positive.');
  }
  final double ratio = candidatePeakRssBytes / referencePeakRssBytes;
  final double deltaPercent = (ratio - 1.0) * 100.0;
  final bool exceeded = ratio > maxRssRatio + _thresholdEpsilon;
  return RssComparisonResult(
    suite: suite,
    workloadId: workloadId,
    label: label,
    referencePeakRssBytes: referencePeakRssBytes,
    candidatePeakRssBytes: candidatePeakRssBytes,
    ratio: ratio,
    deltaPercent: deltaPercent,
    thresholdRatio: maxRssRatio,
    verdict: exceeded ? WorkloadVerdict.block : WorkloadVerdict.pass,
  );
}

/// Formats microsecond latencies as `us` (`< 1000`) or `ms` (`>= 1000`).
String formatLatencyUs(double us) {
  if (us >= 1000.0) {
    return '${(us / 1000.0).toStringAsFixed(3)} ms';
  }
  return '${us.toStringAsFixed(2)} us';
}

double _medianSortedUnchecked(List<double> sorted) {
  final int mid = sorted.length >> 1;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

String _formatCi(double low, double high) {
  final String lowText = low.isFinite && low > 0.0
      ? '${low.toStringAsFixed(3)}x'
      : '0';
  final String highText = high.isFinite ? '${high.toStringAsFixed(3)}x' : 'inf';
  return '[$lowText, $highText]';
}

double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;

double _round4(double value) => (value * 10000.0).roundToDouble() / 10000.0;

double _round6(double value) => (value * 1000000.0).roundToDouble() / 1000000.0;

double? _finiteOrNull(double value) => value.isFinite ? _round4(value) : null;
