import 'dart:math' as math;

import 'accepted_rows.dart';
import 'verdict.dart';

/// Pooled standard error (`0.25%`) above which a workload gets the 24-layout
/// extension.
const double extensionSeThreshold = 0.0025;

/// Base layouts of a run (plain plus 24 pads).
const int baseLayoutCount = 25;

/// Layouts after the extension (plain plus 48 pads).
const int extendedLayoutCount = 49;

/// Work line: a pooled timed-instructions-per-op delta of `+0.10%` or more
/// blocks, on H/B in card runs and on H/R otherwise.
const double workLine = 0.001;

/// Work A/A band: an R′/R instructions-per-op delta outside `±0.10%` voids
/// the row's work result, and the row is REVIEW.
const double workVoidBand = 0.001;

/// For a row in `countRuntimeFlags`, a steady sample more than this fraction
/// from the steady samples' median voids the row's work (REVIEW).
const double steadySpreadLimit = 0.10;

/// Layouts (`L0`-`L7`) the work count measures per side.
const int workCountSlots = 8;

/// Rounds per side and layout of the work count.
const int workCountRounds = 3;

/// Time line against `0.2.1`: a pooled H/R estimate above `1.03` lists the
/// row ([overReferenceLabel] in a release run, [cardOverReferenceLabel] in a
/// card run) when the work is the same, and in a release run blocks it
/// otherwise.
const double timeBlockRatio = 1.03;

/// A pooled estimate above `1.010` lists the row (H/B in card runs, H/R
/// otherwise), and puts H/R or B/R time in a card run's base debt.
const double timeListEstimate = 1.010;

/// A pooled upper bound (`estimate·exp(t·SE)`) above `1.020` lists the row
/// (H/B in card runs, H/R otherwise).
const double timeListUpper = 1.020;

/// The `p` quantile of Student's t with [df] degrees of freedom.
double tQuantile(double p, int df) {
  if (df < 1 || p <= 0.0 || p >= 1.0) {
    throw ArgumentError('tQuantile needs df >= 1 and 0 < p < 1.');
  }
  if (p < 0.5) {
    return -tQuantile(1.0 - p, df);
  }
  double lo = 0.0;
  double hi = 1.0;
  while (tCdf(hi, df) < p) {
    hi *= 2.0;
  }
  for (int i = 0; i < 200; i++) {
    final double mid = (lo + hi) * 0.5;
    if (tCdf(mid, df) < p) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return (lo + hi) * 0.5;
}

/// `P(T <= t)` for Student's t with [df] degrees of freedom.
double tCdf(double t, int df) {
  final double x = df / (df + t * t);
  final double tail = 0.5 * _regularizedBeta(x, df / 2.0, 0.5);
  return t >= 0 ? 1.0 - tail : tail;
}

double _regularizedBeta(double x, double a, double b) {
  if (x <= 0.0) {
    return 0.0;
  }
  if (x >= 1.0) {
    return 1.0;
  }
  final double lnFront =
      _lnGamma(a + b) -
      _lnGamma(a) -
      _lnGamma(b) +
      a * math.log(x) +
      b * math.log(1.0 - x);
  final double front = math.exp(lnFront);
  if (x < (a + 1.0) / (a + b + 2.0)) {
    return front * _betaContinuedFraction(x, a, b) / a;
  }
  return 1.0 - front * _betaContinuedFraction(1.0 - x, b, a) / b;
}

double _betaContinuedFraction(double x, double a, double b) {
  const double tiny = 1e-300;
  double c = 1.0;
  double d = 1.0 - (a + b) * x / (a + 1.0);
  if (d.abs() < tiny) {
    d = tiny;
  }
  d = 1.0 / d;
  double h = d;
  for (int m = 1; m <= 300; m++) {
    final int m2 = 2 * m;
    double aa = m * (b - m) * x / ((a - 1.0 + m2) * (a + m2));
    d = 1.0 + aa * d;
    if (d.abs() < tiny) {
      d = tiny;
    }
    c = 1.0 + aa / c;
    if (c.abs() < tiny) {
      c = tiny;
    }
    d = 1.0 / d;
    h *= d * c;
    aa = -(a + m) * (a + b + m) * x / ((a + m2) * (a + 1.0 + m2));
    d = 1.0 + aa * d;
    if (d.abs() < tiny) {
      d = tiny;
    }
    c = 1.0 + aa / c;
    if (c.abs() < tiny) {
      c = tiny;
    }
    d = 1.0 / d;
    final double del = d * c;
    h *= del;
    if ((del - 1.0).abs() < 1e-15) {
      break;
    }
  }
  return h;
}

double _lnGamma(double x) {
  const List<double> coef = <double>[
    76.18009172947146,
    -86.50532032941677,
    24.01409824083091,
    -1.231739572450155,
    0.1208650973866179e-2,
    -0.5395239384953e-5,
  ];
  double y = x;
  final double tmp = x + 5.5 - (x + 0.5) * math.log(x + 5.5);
  double ser = 1.000000000190015;
  for (final double c in coef) {
    y += 1.0;
    ser += c / y;
  }
  return -tmp + math.log(2.5066282746310005 * ser / x);
}

/// Pooled statistics of one workload's per-layout log ratios for one pair.
final class PooledStats {
  /// Creates a [PooledStats].
  const PooledStats({
    required this.n,
    required this.mean,
    required this.sd,
    required this.median,
    required this.t,
  });

  /// Layouts pooled.
  final int n;

  /// Mean of the per-layout log ratios (the log of their geometric mean, the
  /// pooled estimate).
  final double mean;

  /// Sample standard deviation of the per-layout log ratios.
  final double sd;

  /// Median of the per-layout log ratios.
  final double median;

  /// The 97.5% t quantile at `n − 1` degrees of freedom.
  final double t;

  /// Standard error of [mean].
  double get se => n > 0 ? sd / math.sqrt(n) : double.infinity;

  /// `mean + t·SE`.
  double get upper => mean + t * se;

  /// The pooled estimate as a ratio, `exp(mean)`.
  double get estimate => math.exp(mean);

  /// Serializes these statistics to JSON (ratios, not logs).
  Map<String, Object?> toJson() => <String, Object?>{
    'n': n,
    'geomean': _r6(math.exp(mean)),
    'upper': _r6(math.exp(upper)),
    'median': _r6(math.exp(median)),
    'sd': _r6(sd),
    'se': _r6(se),
    't': _r6(t),
  };
}

/// Pools [logValues] (one per layout): mean, t interval and median.
///
/// [requireGateDf] asserts the gate's layout counts (df 24 or 48).
PooledStats poolLayoutValues(
  List<double> logValues, {
  bool requireGateDf = true,
}) {
  final int n = logValues.length;
  if (requireGateDf && n != baseLayoutCount && n != extendedLayoutCount) {
    throw ArgumentError(
      'A gate pool has $baseLayoutCount or $extendedLayoutCount layouts '
      '(got $n).',
    );
  }
  if (n < 2) {
    return PooledStats(
      n: n,
      mean: n == 1 ? logValues.first : 0.0,
      sd: double.infinity,
      median: n == 1 ? logValues.first : 0.0,
      t: double.infinity,
    );
  }
  double mean = 0.0;
  for (final double v in logValues) {
    mean += v;
  }
  mean /= n;
  double ss = 0.0;
  for (final double v in logValues) {
    ss += (v - mean) * (v - mean);
  }
  return PooledStats(
    n: n,
    mean: mean,
    sd: math.sqrt(ss / (n - 1)),
    median: computeMedian(logValues),
    t: tQuantile(0.975, n - 1),
  );
}

/// Whether a workload gets the extension: the pooled H/R SE (and, in card
/// runs, the H/B SE) above [extensionSeThreshold].
bool needsLayoutExtension({
  required PooledStats headVsRef,
  PooledStats? headVsBase,
}) =>
    headVsRef.se > extensionSeThreshold ||
    (headVsBase != null && headVsBase.se > extensionSeThreshold);

/// One pair's work: the pooled log delta of timed instructions per op over
/// the work-count layouts, and each layout's log delta.
final class WorkDelta {
  /// Creates a [WorkDelta].
  const WorkDelta({
    required this.logDelta,
    required this.perLayout,
    this.meanLogDelta,
    this.meanPerLayout,
    this.steadySpread,
    this.stepMissing = false,
    this.fullSampleFallback = false,
  });

  /// Mean over the layouts of `log(numerator / denominator)` instructions
  /// per op, each run's figure the median over its timed samples.
  final double logDelta;

  /// Per-layout log deltas, by slot.
  final List<double> perLayout;

  /// The same pool with each run's figure the mean over its timed samples;
  /// reported beside [logDelta] and never judged.
  final double? meanLogDelta;

  /// Per-layout log deltas of [meanLogDelta], by slot.
  final List<double>? meanPerLayout;

  /// For a row in `countRuntimeFlags`, the largest steady spread
  /// (`steadyRunFigure`) of both sides' runs; `null` for other rows.
  final double? steadySpread;

  /// Whether a steady sample lies more than [steadySpreadLimit] from its
  /// run's steady median, which voids the row's work.
  bool get spreadVoid =>
      steadySpread != null && !(steadySpread! <= steadySpreadLimit + 1e-12);

  /// For a row in `countRuntimeFlags`, whether a run of either side had no
  /// sample before its steady samples more than [steadySpreadLimit] above
  /// their median: the step was not seen before the window, so the window
  /// may lie on the high side of it. It voids the row's work.
  final bool stepMissing;

  /// For a row in `countRuntimeFlags` in a tiny run with fewer than
  /// `steadySampleCount` samples: the run figures are full-sample medians,
  /// with no steady spread and no step check.
  final bool fullSampleFallback;

  /// The pooled delta as a fraction (`0.001` is `+0.10%`).
  double get delta => math.exp(logDelta) - 1.0;

  /// [meanLogDelta] as a fraction, when present.
  double? get meanDelta =>
      meanLogDelta == null ? null : math.exp(meanLogDelta!) - 1.0;

  /// Serializes this delta.
  Map<String, Object?> toJson() => <String, Object?>{
    'delta': _r6(delta),
    'perLayout': <double?>[
      for (final double v in perLayout) _r6(math.exp(v) - 1.0),
    ],
    if (meanDelta != null) 'meanDelta': _r6(meanDelta!),
    if (meanPerLayout != null)
      'meanPerLayout': <double?>[
        for (final double v in meanPerLayout!) _r6(math.exp(v) - 1.0),
      ],
    if (steadySpread != null) 'steadySpread': _r6(steadySpread!),
    if (stepMissing) 'stepMissing': true,
    if (fullSampleFallback) 'fullSampleFallback': true,
  };
}

/// One entry of a card run's base debt: work or time against `0.2.1` that
/// the card's own H/B does not account for. It is held for `0.3.0` and never
/// changes the card's verdict.
final class BaseDebt {
  /// Creates a [BaseDebt].
  const BaseDebt({
    required this.measure,
    required this.cause,
    required this.headVsRef,
    required this.baseVsRef,
  });

  /// `work` (pooled instructions-per-op deltas, as fractions) or `time`
  /// (pooled estimates, as ratios).
  final String measure;

  /// `base` when B/R crosses on its own; `card + base` when H/R crosses and
  /// neither H/B nor B/R does.
  final String cause;

  /// The H/R value.
  final double headVsRef;

  /// The B/R value.
  final double baseVsRef;

  /// One line for the report's base-debt section.
  String get label {
    String value(double v) => measure == 'work'
        ? '${v >= 0 ? '+' : ''}${(v * 100).toStringAsFixed(3)}%'
        : '${v.toStringAsFixed(4)}x';
    return '$measure H/R ${value(headVsRef)} B/R ${value(baseVsRef)} '
        '($cause)';
  }

  /// Serializes this entry.
  Map<String, Object?> toJson() => <String, Object?>{
    'measure': measure,
    'cause': cause,
    'H/R': _r6(headVsRef),
    'B/R': _r6(baseVsRef),
  };
}

/// The base-debt cause of a measure in a card run: `base` when B/R crosses
/// its line, `card + base` when H/R does and neither H/B nor B/R does, and
/// `null` otherwise (nothing crosses, or H/R crosses because the card's H/B
/// does, which the card's own verdict covers).
String? baseDebtCause({
  required bool headVsRef,
  required bool headVsBase,
  required bool baseVsRef,
}) => baseVsRef
    ? 'base'
    : headVsRef && !headVsBase
    ? 'card + base'
    : null;

/// The label of a release row listed for an H/R estimate above
/// [timeBlockRatio] with the H/R work under the line.
const String overReferenceLabel = 'over 3% vs 0.2.1, same work';

/// The label of a card row listed for an H/R estimate above
/// [timeBlockRatio] with the card's own (H/B) work under the line.
const String cardOverReferenceLabel = 'over 3% vs 0.2.1, same card work';

/// The verdict of one core workload under the work rule, and the evidence.
final class CoreWorkRuleDecision {
  /// Creates a [CoreWorkRuleDecision].
  const CoreWorkRuleDecision({
    required this.work,
    required this.time,
    required this.rssRatio,
    required this.workBlocks,
    required this.workVoid,
    required this.workCause,
    required this.timeBlocks,
    required this.timeListed,
    required this.verdict,
    this.timeOverReference = false,
    this.workAccepted = false,
    this.timeAccepted = false,
    this.acceptedLabel,
    this.acceptedCauses = const <String>[],
    this.baseDebt = const <BaseDebt>[],
    bool? workCountsFinite,
  }) : _workCountsFiniteOverride = workCountsFinite;

  /// Work deltas per pair (`H/R`, `H/B`, `B/R`, `R'/R`).
  final Map<String, WorkDelta> work;

  /// Pooled time statistics per pair.
  final Map<String, PooledStats> time;

  /// Peak RSS ratio of the RSS pair (H/B in card runs, H/R otherwise).
  final double rssRatio;

  /// Whether the gated work delta (H/B in card runs, H/R otherwise) is at or
  /// above [workLine] (never with [workVoid]).
  final bool workBlocks;

  /// Whether the work result is void: R′/R work lies outside
  /// `±`[workVoidBand], the H/R, H/B or R′/R delta (or B/R on a card row with
  /// an owner-accepted work entry) is not finite (a count that read nothing),
  /// or a steady sample of a row in `countRuntimeFlags` lies more than
  /// [steadySpreadLimit] from its run's steady median ([WorkDelta.spreadVoid])
  /// or a run did not see the step before its steady samples
  /// ([WorkDelta.stepMissing]).
  final bool workVoid;

  /// `card` for a work block in a card run.
  final String? workCause;

  /// Whether time blocks: in a release run, an H/R estimate above
  /// [timeBlockRatio] without the same work. A card run never blocks on
  /// time.
  final bool timeBlocks;

  /// Whether the H/R time estimate exceeds [timeBlockRatio].
  final bool timeOverReference;

  /// Whether the listing pair's time (H/B in card runs, H/R otherwise) has
  /// an estimate above [timeListEstimate] or an upper bound above
  /// [timeListUpper].
  final bool timeListed;

  /// Whether an owner-accepted work entry decided this row's listing.
  final bool workAccepted;

  /// Whether an owner-accepted time entry decided this row's listing.
  final bool timeAccepted;

  /// The `listed: accepted (<decisions>)` label when an accepted entry
  /// decided this row's listing, or `null` otherwise.
  final String? acceptedLabel;

  /// Causes from the accepted entries that decided this row's listing.
  final List<String> acceptedCauses;

  /// A card run's base debt for this row, held for `0.3.0`; it never
  /// changes [verdict].
  final List<BaseDebt> baseDebt;

  /// The row's verdict.
  final WorkloadVerdict verdict;

  final bool? _workCountsFiniteOverride;

  /// Whether the RSS ratio exceeds `1.10`.
  bool get rssBlocks => rssRatio > defaultMaxRssRatio + 1e-12;

  /// Whether the H/R, H/B and R′/R work deltas present (and B/R on a card row
  /// with an owner-accepted work entry) are all finite.
  bool get workCountsFinite =>
      _workCountsFiniteOverride ?? _workCountsFinite(work);

  /// Whether a pair's steady samples spread more than [steadySpreadLimit].
  bool get workSpreadVoid => _workSpreadVoid(work);

  /// Whether a run of a listed row did not see the step before its steady
  /// samples.
  bool get workStepMissing => work.values.any((WorkDelta d) => d.stepMissing);

  /// Whether the work is under the line and its A/A holds.
  bool get sameWork => !workBlocks && !workVoid;

  bool get _card => work.containsKey('H/B');

  /// The row's labels: what blocks it, why it is REVIEW, why it is listed.
  /// Base debt is not among them.
  List<String> get labels => <String>[
    if (workBlocks) 'work${workCause != null ? ' ($workCause)' : ''}',
    if (timeBlocks) 'time',
    if (rssBlocks) 'RSS > 1.10',
    if (workVoid)
      !workCountsFinite
          ? 'work void: a work count is not finite'
          : workSpreadVoid
          ? 'work void: steady samples spread over '
                '${(steadySpreadLimit * 100).toStringAsFixed(0)}%'
          : workStepMissing
          ? 'work void: no step before the steady samples'
          : "work void: R'/R outside ±0.10%",
    ?acceptedLabel,
    if (timeOverReference && !timeBlocks && !timeAccepted)
      sameWork
          ? (_card ? cardOverReferenceLabel : overReferenceLabel)
          : 'over 3% vs 0.2.1',
    if (timeListed && _card) 'listed: time (card)',
    if (timeListed && !_card && !timeOverReference) 'listed: time',
  ];

  /// Serializes this decision.
  Map<String, Object?> toJson() => <String, Object?>{
    'verdict': verdict.label,
    'labels': labels,
    'acceptedLabel': ?acceptedLabel,
    if (acceptedCauses.isNotEmpty) 'acceptedCauses': acceptedCauses,
    'workBlocks': workBlocks,
    'workVoid': workVoid,
    'workCause': ?workCause,
    'timeBlocks': timeBlocks,
    'timeOverReference': timeOverReference,
    'timeListed': timeListed,
    if (_card)
      'baseDebt': baseDebt
          .map((BaseDebt d) => d.toJson())
          .toList(growable: false),
    'rssRatio': _r6(rssRatio),
    'rssBlocks': rssBlocks,
    'work': <String, Object?>{
      for (final MapEntry<String, WorkDelta> e in work.entries)
        e.key: e.value.toJson(),
    },
  };
}

/// Decides one core workload under the work rule from its pooled [time]
/// statistics and [work] deltas per pair (`H/R`, `R'/R`, and in card runs
/// `H/B` and `B/R`) and its [rssRatio].
///
/// A card run (with `H/B`) judges the card on its own extra work and time:
/// - Work blocks, with cause `card`, when the pooled H/B delta is at or
///   above [workLine].
/// - Time never blocks. An H/B estimate above [timeListEstimate] or an
///   upper bound above [timeListUpper] lists the row, and so does an H/R
///   estimate above [timeBlockRatio] ([cardOverReferenceLabel]).
/// - B/R and H/R work at the line, and H/R or B/R time estimates above
///   [timeListEstimate], go into [CoreWorkRuleDecision.baseDebt] with
///   [baseDebtCause]; base debt never changes the verdict.
///
/// A release or calibration run judges H against `0.2.1`:
/// - Work blocks when the pooled H/R delta is at or above [workLine].
/// - An H/R estimate above [timeBlockRatio] lists the row with the same
///   work ([overReferenceLabel]) and blocks it otherwise.
/// - An H/R estimate above [timeListEstimate] or an upper bound above
///   [timeListUpper] lists the row.
///
/// In both, an R′/R work delta outside `±`[workVoidBand], or a non-finite
/// H/R, H/B or R′/R delta, voids the work result and makes the row REVIEW
/// (a void row never has the same work); RSS above `1.10` blocks; and the
/// verdict is BLOCK, then REVIEW, then LISTED, then PASS.
///
/// When [acceptedWork] is provided, a release run blocks at
/// `[workLine] + acceptedWork.allowance` and a card run blocks at
/// `[workLine] + remaining` (where
/// `remaining = max(0, acceptedWork.allowance - max(0, B/R))`), listing a
/// gated work delta in `[[workLine], ceiling)` with `acceptedWork.label`;
/// because B/R sets the card ceiling, a non-finite B/R delta on a card row
/// with [acceptedWork] voids the row's work (`REVIEW`), and card-run base debt
/// counts B/R and H/R work at the line at or above
/// `[workLine] + acceptedWork.allowance` and H/B work at the line it is judged
/// against (`[workLine] + remaining`). When [acceptedTime] is provided on a
/// release run, `timeBlocks` uses `acceptedTime.allowance` in place of
/// [timeBlockRatio], and an H/R estimate in
/// `([timeBlockRatio], acceptedTime.allowance]` carries `acceptedTime.label`
/// in place of [overReferenceLabel]. Passing a non-null [acceptedTime] on a
/// card run throws an [ArgumentError].
///
/// With [countedOnly] the row is a counted row (a GitHub-preset row): [work]
/// holds its gated pair alone (`H/B` in a card run, `H/R` otherwise) and
/// [time] is empty, so the work line, the non-finite void and [acceptedWork]
/// decide it, with no A/A, time, base-debt or RSS measure; with no `0.2.1`
/// figure a card's base has spent none of [acceptedWork]. Any other shape
/// throws an [ArgumentError].
CoreWorkRuleDecision decideWorkRule({
  required Map<String, PooledStats> time,
  required Map<String, WorkDelta> work,
  double rssRatio = 1.0,
  AcceptedAllowance? acceptedWork,
  AcceptedAllowance? acceptedTime,
  bool countedOnly = false,
}) {
  final bool card = work.containsKey('H/B');
  if (countedOnly &&
      (time.isNotEmpty ||
          work.length != 1 ||
          !(card || work.containsKey('H/R')) ||
          acceptedTime != null)) {
    throw ArgumentError.value(
      work.keys.toList(),
      'work',
      'A counted row has one work pair (H/B or H/R), no time and no time '
          'allowance.',
    );
  }
  if (card && acceptedTime != null) {
    throw ArgumentError.value(
      acceptedTime,
      'acceptedTime',
      'Time allowances apply to release runs only, not card runs (with H/B).',
    );
  }
  bool atLine(String pair, [double line = workLine]) =>
      work[pair]!.delta >= line - 1e-12;
  final bool countsFinite = _workCountsFinite(
    work,
    includeBaseVsRef: card && acceptedWork != null && !countedOnly,
  );
  final bool workVoid =
      !countsFinite ||
      _workSpreadVoid(work) ||
      work.values.any((WorkDelta d) => d.stepMissing) ||
      (!countedOnly && work["R'/R"]!.delta.abs() > workVoidBand + 1e-12);
  final double workAllowance = acceptedWork?.allowance ?? 0.0;
  final double refWorkLine = workLine + workAllowance;
  final double gatedWorkLine;
  if (card && acceptedWork != null) {
    final double spent = countedOnly ? 0.0 : math.max(0.0, work['B/R']!.delta);
    final double remaining = math.max(0.0, workAllowance - spent);
    gatedWorkLine = workLine + remaining;
  } else {
    gatedWorkLine = refWorkLine;
  }
  final String gatedPair = card ? 'H/B' : 'H/R';
  final bool workBlocks = !workVoid && atLine(gatedPair, gatedWorkLine);
  final bool workWithinAccepted =
      !workVoid &&
      !workBlocks &&
      acceptedWork != null &&
      atLine(gatedPair, workLine);
  final bool sameWork = !workBlocks && !workVoid;
  bool estimateOver(String pair, double ratio) =>
      !countedOnly && time[pair]!.mean > math.log(ratio) + 1e-12;
  final bool timeOverReference = estimateOver('H/R', timeBlockRatio);
  final bool timeOverBlockLine = estimateOver(
    'H/R',
    acceptedTime?.allowance ?? timeBlockRatio,
  );
  final bool timeBlocks = !card && timeOverBlockLine && !sameWork;
  final bool timeWithinAccepted =
      acceptedTime != null && timeOverReference && !timeOverBlockLine;
  final PooledStats? listing = time[gatedPair];
  final bool timeListed =
      !countedOnly &&
      (listing!.mean > math.log(timeListEstimate) + 1e-12 ||
          listing.upper > math.log(timeListUpper) + 1e-12);
  final List<BaseDebt> baseDebt = <BaseDebt>[];
  if (card && !countedOnly) {
    final String? workDebt = workVoid
        ? null
        : baseDebtCause(
            headVsRef: atLine('H/R', refWorkLine),
            headVsBase: atLine('H/B', gatedWorkLine),
            baseVsRef: atLine('B/R', refWorkLine),
          );
    if (workDebt != null) {
      baseDebt.add(
        BaseDebt(
          measure: 'work',
          cause: workDebt,
          headVsRef: work['H/R']!.delta,
          baseVsRef: work['B/R']!.delta,
        ),
      );
    }
    final String? timeDebt = baseDebtCause(
      headVsRef: estimateOver('H/R', timeListEstimate),
      headVsBase: estimateOver('H/B', timeListEstimate),
      baseVsRef: estimateOver('B/R', timeListEstimate),
    );
    if (timeDebt != null) {
      baseDebt.add(
        BaseDebt(
          measure: 'time',
          cause: timeDebt,
          headVsRef: time['H/R']!.estimate,
          baseVsRef: time['B/R']!.estimate,
        ),
      );
    }
  }
  final bool rssBlocks = rssRatio > defaultMaxRssRatio + 1e-12;
  final WorkloadVerdict verdict = workBlocks || timeBlocks || rssBlocks
      ? WorkloadVerdict.block
      : workVoid
      ? WorkloadVerdict.review
      : workWithinAccepted || timeListed || timeOverReference
      ? WorkloadVerdict.listed
      : WorkloadVerdict.pass;
  final bool isListed = verdict == WorkloadVerdict.listed;
  final bool workAccepted = isListed && workWithinAccepted;
  final bool timeAccepted = isListed && timeWithinAccepted;
  final List<String> acceptedDecisions = <String>[
    if (workAccepted) ...acceptedWork.decisions,
    if (timeAccepted) ...acceptedTime.decisions,
  ];
  final List<String> acceptedCauses = <String>[
    if (workAccepted) ...acceptedWork.causes,
    if (timeAccepted) ...acceptedTime.causes,
  ];
  final String? acceptedLabel = acceptedDecisions.isEmpty
      ? null
      : formatAcceptedLabel(acceptedDecisions);
  return CoreWorkRuleDecision(
    work: work,
    time: time,
    rssRatio: rssRatio,
    workBlocks: workBlocks,
    workVoid: workVoid,
    workCountsFinite: countsFinite,
    workCause: workBlocks && card ? 'card' : null,
    timeBlocks: timeBlocks,
    timeOverReference: timeOverReference,
    timeListed: timeListed,
    workAccepted: workAccepted,
    timeAccepted: timeAccepted,
    acceptedLabel: acceptedLabel,
    acceptedCauses: List<String>.unmodifiable(acceptedCauses),
    baseDebt: List<BaseDebt>.unmodifiable(baseDebt),
    verdict: verdict,
  );
}

bool _workSpreadVoid(Map<String, WorkDelta> work) =>
    work.values.any((WorkDelta d) => d.spreadVoid);

bool _workCountsFinite(
  Map<String, WorkDelta> work, {
  bool includeBaseVsRef = false,
}) => <String>[
  'H/R',
  'H/B',
  "R'/R",
  if (includeBaseVsRef) 'B/R',
].every((String p) => work[p]?.logDelta.isFinite ?? true);

double? _r6(double v) =>
    v.isFinite ? (v * 1000000.0).roundToDouble() / 1000000.0 : null;

/// Overall verdict over [verdicts] of gated rows, in the order BLOCK >
/// REVIEW > LISTED > PASS. Reported workloads are left out by the caller.
WorkloadVerdict overallLayoutVerdict(Iterable<WorkloadVerdict> verdicts) {
  WorkloadVerdict worst = WorkloadVerdict.pass;
  for (final WorkloadVerdict v in verdicts) {
    if (v.index > worst.index) {
      worst = v;
    }
  }
  return worst;
}
