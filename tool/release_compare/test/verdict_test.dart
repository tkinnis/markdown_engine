import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

/// Standard normal deviate from [rng] (Box-Muller).
double _normal(math.Random rng) {
  final double u1 = 1.0 - rng.nextDouble();
  final double u2 = rng.nextDouble();
  return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
}

/// One round's paired log ratio around [logShift]: normal noise of [sigma],
/// and one round in ten a whole-process outlier five times wider, the shape
/// measured on the reference Mac.
double _roundLogRatio(math.Random rng, double logShift, double sigma) {
  final double scale = rng.nextDouble() < 0.1 ? 5.0 * sigma : sigma;
  return logShift + scale * _normal(rng);
}

/// Runs the driver's two-stage Flutter schedule for one synthetic workload
/// whose candidate runs [trueRatio] times the reference with per-round noise
/// [sigma], and returns its verdict.
Future<WorkloadVerdict> _simulateWorkload(
  math.Random rng, {
  required double trueRatio,
  required double sigma,
}) async {
  final double shift = math.log(trueRatio);
  WorkerRoundPayload payload(double medianUs) => WorkerRoundPayload(
    suite: 'flutter',
    maxRssBytes: 1,
    samples: <WorkloadRoundSample>[
      WorkloadRoundSample(id: 'w', label: 'w', medianUs: medianUs),
    ],
  );
  final ({
    Map<String, List<WorkerRoundPayload>> referenceByTarget,
    Map<String, List<WorkerRoundPayload>> candidateByTarget,
  })
  executed = await runTwoStageInterleavedSchedule<WorkerRoundPayload>(
    suite: 'flutter',
    targetIds: const <String>['w'],
    initialRounds: defaultReleaseCompareRounds,
    invokeSide:
        (
          String id,
          ComparisonSide side, {
          required bool isWarmup,
          required int roundNumber,
        }) async => payload(
          side == ComparisonSide.reference || isWarmup
              ? 100.0
              : 100.0 * math.exp(_roundLogRatio(rng, shift, sigma)),
        ),
    plannedRounds:
        (
          String id,
          List<WorkerRoundPayload> ref,
          List<WorkerRoundPayload> cand,
        ) => workloadTwoStageRounds(
          workloadId: id,
          referencePayloads: ref,
          candidatePayloads: cand,
        ),
  );
  return aggregateFlutterWorkloadRounds(
    workloads: const <FlutterWorkloadDescriptor>[
      FlutterWorkloadDescriptor(id: 'w', label: 'w'),
    ],
    referencePayloadsByWorkload: executed.referenceByTarget,
    candidatePayloadsByWorkload: executed.candidateByTarget,
  ).workloads.single.verdict;
}

void main() {
  group('Paired per-round statistic and exact Wilcoxon interval', () {
    test('pairedRoundLogRatio pairs timed samples by index, so a pause that lands on another index does not move the round '
        '(Mutation: compare the two process medians even when both sides recorded their samples)', () {
      // Mutation: compare the two process medians even when both sides
      // recorded their samples.
      // Identical work, but one candidate sample (index 2) hit a pause: the
      // candidate median jumps to the next order statistic (20 vs 10).
      const List<double> ref = <double>[10.0, 20.0, 10.0, 20.0, 10.0];
      const List<double> cand = <double>[10.0, 20.0, 20.0, 20.0, 10.0];
      expect(
        pairedRoundLogRatio(
          referenceMedianUs: 10.0,
          candidateMedianUs: 20.0,
          referenceSamplesUs: ref,
          candidateSamplesUs: cand,
        ),
        closeTo(0.0, 1e-12),
      );
      // A uniform +3% shift is measured exactly, over the common indices.
      expect(
        pairedRoundLogRatio(
          referenceMedianUs: 10.0,
          candidateMedianUs: 10.3,
          referenceSamplesUs: const <double>[10.0, 20.0, 10.0, 99.0],
          candidateSamplesUs: const <double>[10.3, 20.6, 10.3],
        ),
        closeTo(math.log(1.03), 1e-12),
      );
      // Without samples the round falls back to the ratio of medians.
      expect(
        pairedRoundLogRatio(referenceMedianUs: 10.0, candidateMedianUs: 20.0),
        closeTo(math.log(2.0), 1e-12),
      );
    });

    test('wilcoxonLowerRank matches the published two-sided 5% critical values (n=6: 0, n=10: 8, n=20: 52, n=30: 137) '
        '(Mutation: use alpha instead of alpha / 2, or P(T+ <= k) instead of P(T+ <= k - 1))', () {
      // Mutation: use alpha instead of alpha / 2, or P(T+ <= k) instead of
      // P(T+ <= k - 1).
      final List<double> cdf3 = wilcoxonSignedRankCdf(3);
      expect(cdf3.length, 7);
      expect(cdf3[0], closeTo(1.0 / 8.0, 1e-12));
      expect(cdf3[6], closeTo(1.0, 1e-12));
      expect(wilcoxonLowerRank(5, 0.95), 0);
      expect(wilcoxonLowerRank(6, 0.95), 1);
      expect(wilcoxonLowerRank(10, 0.95), 9);
      expect(wilcoxonLowerRank(20, 0.95), 53);
      expect(wilcoxonLowerRank(30, 0.95), 138);
    });

    test('hodgesLehmannInterval gives the median Walsh average, exact rank bounds, and unbounded intervals below six rounds '
        '(Mutation: estimate with the mean of the values, or return finite bounds when no rank reaches the confidence level)', () {
      // Mutation: estimate with the mean of the values, or return finite
      // bounds when no rank reaches the confidence level.
      final ({double estimate, double low, double high}) six =
          hodgesLehmannInterval(const <double>[1, 2, 3, 4, 5, 6]);
      expect(six.estimate, closeTo(3.5, 1e-12));
      expect(six.low, closeTo(1.0, 1e-12));
      expect(six.high, closeTo(6.0, 1e-12));

      // One slow round among ten leaves the estimate where the other nine are
      // (a mean would move to 0.03) and widens the interval by one rank.
      final ({double estimate, double low, double high}) outlier =
          hodgesLehmannInterval(<double>[...List<double>.filled(9, 0.0), 0.3]);
      expect(outlier.estimate, closeTo(0.0, 1e-12));
      expect(outlier.low, closeTo(0.0, 1e-12));
      expect(outlier.high, closeTo(0.15, 1e-12));

      final ({double estimate, double low, double high}) five =
          hodgesLehmannInterval(const <double>[0, 0, 0, 0, 0]);
      expect(five.low, double.negativeInfinity);
      expect(five.high, double.infinity);
      final RatioInterval unbounded = computePairedRatioInterval(
        roundLogRatios: const <double>[0, 0, 0, 0, 0],
      );
      expect(unbounded.ciLow, 0.0);
      expect(unbounded.ciHigh, double.infinity);
    });

    test('the 95% interval covers the true ratio in at least 94% of simulated 10-round runs with whole-round outliers '
        '(Mutation: build the interval from alpha instead of alpha / 2, i.e. a 90% interval)', () {
      // Mutation: build the interval from alpha instead of alpha / 2, i.e. a
      // 90% interval.
      final math.Random rng = math.Random(20261129);
      const int runs = 2000;
      int covered = 0;
      for (int run = 0; run < runs; run++) {
        final List<double> rounds = <double>[
          for (int i = 0; i < 10; i++) _roundLogRatio(rng, 0.0, 0.015),
        ];
        final RatioInterval interval = computePairedRatioInterval(
          roundLogRatios: rounds,
        );
        if (interval.ciLow <= 1.0 && interval.ciHigh >= 1.0) {
          covered++;
        }
      }
      expect(covered / runs, greaterThanOrEqualTo(0.94));
    });

    test('the Flutter rule keeps null BLOCK at or below 0.1% at per-round SD 1.5-3% with whole-round outliers, and blocks a real +4% slowdown at least 90% of the time '
        '(Mutation: put the Flutter block line at 1.010)', () async {
      // Mutation: put the Flutter block line at 1.010.
      final math.Random rng = math.Random(0x5eed);
      const int runs = 600;
      for (final double sigma in const <double>[0.015, 0.03]) {
        int nullBlocks = 0;
        int slowBlocked = 0;
        for (int run = 0; run < runs; run++) {
          if (await _simulateWorkload(rng, trueRatio: 1.0, sigma: sigma) ==
              WorkloadVerdict.block) {
            nullBlocks++;
          }
          if (await _simulateWorkload(rng, trueRatio: 1.04, sigma: sigma) ==
              WorkloadVerdict.block) {
            slowBlocked++;
          }
        }
        expect(nullBlocks / runs, lessThanOrEqualTo(0.001), reason: '$sigma');
        expect(
          slowBlocked / runs,
          greaterThanOrEqualTo(0.90),
          reason: '$sigma',
        );
      }
    });

    test('twoStageRounds squares the initial half-width ratio, rounds up to even, and clamps to [10, 30] '
        '(Mutation: leave the ratio unsquared, or round to odd counts)', () {
      // Mutation: leave the ratio unsquared, or round to odd counts.
      expect(twoStageRounds(0.005), 10);
      expect(twoStageRounds(0.0075), 10);
      expect(twoStageRounds(0.01), 18);
      expect(twoStageRounds(0.0095), 18);
      expect(twoStageRounds(0.02), 30);
      expect(twoStageRounds(double.infinity), 30);
    });
  });

  group('Verdict classification', () {
    test('T-h: a Flutter estimate of 1.031 blocks and 1.029 is listed, whatever the interval; 1.010 passes '
        '(Mutation: classify on ciHigh)', () {
      // Mutation: classify on ciHigh.
      expect(classifyFlutterVerdict(estimate: 1.031), WorkloadVerdict.block);
      expect(classifyFlutterVerdict(estimate: 1.029), WorkloadVerdict.listed);
      expect(classifyFlutterVerdict(estimate: 1.0101), WorkloadVerdict.listed);
      expect(classifyFlutterVerdict(estimate: 1.010), WorkloadVerdict.pass);
      expect(classifyFlutterVerdict(estimate: 0.95), WorkloadVerdict.pass);

      // An estimate of 1.029 whose interval reaches past 1.03 stays LISTED.
      final WorkloadComparisonResult wide = evaluateWorkloadVerdict(
        suite: 'flutter',
        id: 'wide',
        label: 'Wide',
        referenceRoundMedians: List<double>.filled(10, 100.0),
        // Symmetric about 1.029, so the Hodges-Lehmann estimate is 1.029.
        candidateRoundMedians: <double>[
          ...List<double>.filled(6, 102.9),
          for (final double d in const <double>[0.03, 0.035, -0.03, -0.035])
            102.9 * math.exp(d),
        ],
      );
      expect(wide.ratio, closeTo(1.029, 1e-9));
      expect(wide.ciHigh, greaterThan(1.03));
      expect(wide.verdict, WorkloadVerdict.listed);
      final ReleaseGateReport report = ReleaseGateReport(
        rounds: 10,
        workloads: <WorkloadComparisonResult>[wide],
        rssChecks: const <RssComparisonResult>[],
      );
      expect(report.overallVerdict, WorkloadVerdict.listed);
      expect(report.listedWorkloads.single.id, 'wide');
      expect(
        report.formatStdoutTable(
          referenceSummary: '0.2.1',
          candidateSummary: 'candidate',
          hostSummary: 'Test Host',
        ),
        contains('LISTED (accepted; the owner sees them): wide 1.0290x'),
      );
      // Every round at 1.031: the estimate blocks.
      final WorkloadComparisonResult slow = evaluateWorkloadVerdict(
        suite: 'flutter',
        id: 'slow',
        label: 'Slow',
        referenceRoundMedians: List<double>.filled(10, 100.0),
        candidateRoundMedians: List<double>.filled(10, 103.1),
      );
      expect(slow.verdict, WorkloadVerdict.block);
    });

    test('evaluateWorkloadVerdict estimates from per-round paired samples: equal builds pass, +5% fails, -5% passes '
        '(Mutation: invert the candidate/reference ratio, or drop the per-round samples and pair process medians)', () {
      // Mutation: invert the candidate/reference ratio, or drop the per-round
      // samples and pair process medians.
      List<double> samples(double scale, int round) => <double>[
        for (int i = 0; i < 9; i++)
          scale * (100.0 + (i.isEven ? 0 : 40)) * (1 + 0.001 * round),
      ];
      WorkloadComparisonResult evaluate(
        double scale, {
        bool shiftMedian = false,
      }) {
        return evaluateWorkloadVerdict(
          suite: 'flutter',
          id: 'w$scale',
          label: 'Scaled $scale',
          // Process medians that disagree with the samples: only index
          // pairing yields the true ratio.
          referenceRoundMedians: List<double>.filled(10, 100.0),
          candidateRoundMedians: List<double>.filled(
            10,
            shiftMedian ? 140.0 : 100.0 * scale,
          ),
          referenceRoundSamples: <List<double>>[
            for (int r = 0; r < 10; r++) samples(1.0, r),
          ],
          candidateRoundSamples: <List<double>>[
            for (int r = 0; r < 10; r++) samples(scale, r),
          ],
        );
      }

      final WorkloadComparisonResult equal = evaluate(1.0, shiftMedian: true);
      expect(equal.ratio, closeTo(1.0, 1e-9));
      expect(equal.verdict, WorkloadVerdict.pass);
      expect(equal.roundLogRatios, everyElement(closeTo(0.0, 1e-9)));
      final WorkloadComparisonResult slower = evaluate(1.05);
      expect(slower.ratio, closeTo(1.05, 1e-9));
      expect(slower.verdict, WorkloadVerdict.block);
      final WorkloadComparisonResult faster = evaluate(0.95);
      expect(faster.ratio, closeTo(0.95, 1e-9));
      expect(faster.verdict, WorkloadVerdict.pass);
      final Map<String, Object?> json = slower.toJson();
      expect((json['roundLogRatios']! as List<Object?>).length, 10);
    });

    test('self-check equivalence band fails only a CI lying wholly outside [0.99x, 1.01x] '
        '(Mutation: require the whole CI inside the band, or pass CIs wholly outside it)', () {
      // Mutation: require the whole CI inside the band, or pass CIs wholly
      // outside it.
      expect(satisfiesEquivalenceBand(ciLow: 0.995, ciHigh: 1.005), isTrue);
      expect(satisfiesEquivalenceBand(ciLow: 0.985, ciHigh: 1.015), isTrue);
      expect(satisfiesEquivalenceBand(ciLow: 1.005, ciHigh: 1.018), isTrue);
      expect(satisfiesEquivalenceBand(ciLow: 1.011, ciHigh: 1.018), isFalse);
      expect(satisfiesEquivalenceBand(ciLow: 0.975, ciHigh: 0.989), isFalse);

      WorkloadComparisonResult shifted(String id, double ratio) =>
          evaluateWorkloadVerdict(
            suite: 'flutter',
            id: id,
            label: id,
            referenceRoundMedians: List<double>.filled(10, 100.0),
            candidateRoundMedians: <double>[
              for (int r = 0; r < 10; r++)
                100.0 * ratio * (1 + 0.0005 * (r.isEven ? 1 : -1)),
            ],
          );
      final WorkloadComparisonResult inBand = shifted('in_band', 1.004);
      final WorkloadComparisonResult outOfBand = shifted('out_of_band', 0.985);
      expect(inBand.passedSelfCheck, isTrue);
      expect(outOfBand.verdict, isNot(WorkloadVerdict.block));
      expect(outOfBand.ciSatisfiesEquivalenceBand, isFalse);
      expect(outOfBand.passedSelfCheck, isFalse);
      final ReleaseGateReport selfCheck = ReleaseGateReport(
        rounds: 10,
        selfCheck: true,
        workloads: <WorkloadComparisonResult>[inBand, outOfBand],
        rssChecks: const <RssComparisonResult>[],
      );
      expect(selfCheck.selfCheckBandFailures.single.id, 'out_of_band');
      expect(selfCheck.passed, isFalse);
      expect(
        selfCheck.formatStdoutTable(
          referenceSummary: '0.2.1',
          candidateSummary: '0.2.1 [self-check]',
          hostSummary: 'Test Host',
        ),
        contains('BLOCK (CI outside [0.99x, 1.01x])'),
      );
    });

    test(
      'peak RSS check passes at +10.0% growth and blocks above +10.0% growth '
      '(Mutation: omit rssChecks from ReleaseGateReport.passed or raise maxRssRatio)',
      () {
        // Mutation: omit rssChecks from ReleaseGateReport.passed or raise maxRssRatio.
        const int baseBytes = 100 * 1024 * 1024;
        const int exactLimitBytes = 110 * 1024 * 1024;
        const int overLimitBytes = 111 * 1024 * 1024;

        final RssComparisonResult okRss = evaluateRssVerdict(
          suite: 'core',
          referencePeakRssBytes: baseBytes,
          candidatePeakRssBytes: exactLimitBytes,
        );
        expect(okRss.passed, isTrue);
        expect(okRss.verdict, WorkloadVerdict.pass);
        expect(okRss.deltaPercent, closeTo(10.0, 1e-6));

        final RssComparisonResult failRss = evaluateRssVerdict(
          suite: 'core',
          referencePeakRssBytes: baseBytes,
          candidatePeakRssBytes: overLimitBytes,
        );
        expect(failRss.passed, isFalse);
        expect(failRss.verdict, WorkloadVerdict.block);
        expect(failRss.deltaPercent, closeTo(11.0, 1e-6));

        final ReleaseGateReport report = ReleaseGateReport(
          rounds: 10,
          workloads: const <WorkloadComparisonResult>[],
          rssChecks: <RssComparisonResult>[failRss],
        );
        expect(report.passed, isFalse);
        expect(report.overallVerdict, WorkloadVerdict.block);
      },
    );

    test('self-check computes per-suite geometric-mean order effect without Jensen bias or cross-suite dilution and prints per-workload 1st/2nd column '
        '(Mutation: use arithmetic mean of first/second ratios, pool core and flutter suites into one grand mean, or omit per-workload 1st/2nd column)', () {
      // Mutation: use arithmetic mean of first/second ratios, pool core and flutter suites into one grand mean, or omit per-workload 1st/2nd column.

      // 1. Symmetric zero-bias noise: 4 rounds first=110/second=95 and 4 rounds
      // first=95/second=110. Arithmetic mean is 0.5*(110/95 + 95/110) = 1.0108x
      // (> 1.01x false failure), whereas geometric mean is exactly 1.000x PASS.
      const List<double> symNoiseRef = <double>[
        110.0,
        95.0,
        95.0,
        110.0,
        110.0,
        95.0,
        95.0,
        110.0,
      ];
      const List<double> symNoiseCand = <double>[
        95.0,
        110.0,
        110.0,
        95.0,
        95.0,
        110.0,
        110.0,
        95.0,
      ];
      final WorkloadComparisonResult symNoiseWorkload = evaluateWorkloadVerdict(
        suite: 'core',
        id: 'symmetric_zero_bias_noise',
        label: 'Symmetric zero-bias first/second noise',
        referenceRoundMedians: symNoiseRef,
        candidateRoundMedians: symNoiseCand,
      );
      expect(symNoiseWorkload.ratio, closeTo(1.0, 1e-9));
      expect(symNoiseWorkload.ciStraddlesUnity, isTrue);
      expect(
        symNoiseWorkload.resolvedFirstToSecondMeanRatio,
        closeTo(1.0, 1e-9),
      );

      final ReleaseGateReport symSelfCheck = ReleaseGateReport(
        rounds: 8,
        selfCheck: true,
        workloads: <WorkloadComparisonResult>[symNoiseWorkload],
        rssChecks: const <RssComparisonResult>[],
      );
      expect(symSelfCheck.firstToSecondMeanRatio, closeTo(1.0, 1e-9));
      expect(symSelfCheck.hasOrderEffectFailure, isFalse);
      expect(symSelfCheck.orderEffectFailureMessage, isNull);

      final String symTable = symSelfCheck.formatStdoutTable(
        referenceSummary: '0.2.1',
        candidateSummary: '0.2.1 [self-check]',
        hostSummary: 'Test Host',
      );
      expect(symTable, contains('1st/2nd'));
      expect(symTable, contains('1.000x'));
      expect(symTable, contains('core=1.000x'));

      // 2. Cross-suite dilution guard: 20 core workloads at 1.000x and 11
      // flutter workloads at +2.8% (1.028x). Pooled grand mean is ~1.0098x
      // (<= 1.01x), yet flutter suite order effect is 1.028x > 1.01x -> FAIL.
      const List<double> neutralTen = <double>[
        100.0,
        100.0,
        100.0,
        100.0,
        100.0,
        100.0,
        100.0,
        100.0,
        100.0,
        100.0,
      ];
      const List<double> flutterFirstSlowRef = <double>[
        102.8,
        100.0,
        102.8,
        100.0,
        102.8,
        100.0,
        102.8,
        100.0,
        102.8,
        100.0,
      ];
      const List<double> flutterFirstSlowCand = <double>[
        100.0,
        102.8,
        100.0,
        102.8,
        100.0,
        102.8,
        100.0,
        102.8,
        100.0,
        102.8,
      ];

      final List<WorkloadComparisonResult> mixedSuiteWorkloads =
          <WorkloadComparisonResult>[
            for (int i = 0; i < 20; i++)
              evaluateWorkloadVerdict(
                suite: 'core',
                id: 'core_neutral_$i',
                label: 'Core neutral $i',
                referenceRoundMedians: neutralTen,
                candidateRoundMedians: neutralTen,
              ),
            for (int j = 0; j < 11; j++)
              evaluateWorkloadVerdict(
                suite: 'flutter',
                id: 'flutter_biased_$j',
                label: 'Flutter +2.8% order bias $j',
                referenceRoundMedians: flutterFirstSlowRef,
                candidateRoundMedians: flutterFirstSlowCand,
              ),
          ];

      final ReleaseGateReport dilutedReport = ReleaseGateReport(
        rounds: 10,
        selfCheck: true,
        workloads: mixedSuiteWorkloads,
        rssChecks: const <RssComparisonResult>[],
      );
      expect(dilutedReport.firstToSecondMeanRatio, lessThan(1.01));
      expect(dilutedReport.suiteOrderEffectRatios['core'], closeTo(1.0, 1e-6));
      expect(
        dilutedReport.suiteOrderEffectRatios['flutter'],
        closeTo(1.028, 1e-6),
      );
      expect(dilutedReport.hasOrderEffectFailure, isTrue);
      expect(
        dilutedReport.orderEffectFailureMessage,
        allOf(contains('flutter'), contains('1.028x'), contains('1.01x')),
      );
      expect(dilutedReport.passed, isFalse);

      // 3. Second-run penalty (second/first = 1.030x > 1.01x) also fails.
      const List<double> secondSlowRef = <double>[
        100.0,
        103.0,
        100.0,
        103.0,
        100.0,
        103.0,
        100.0,
        103.0,
        100.0,
        103.0,
      ];
      const List<double> secondSlowCand = <double>[
        103.0,
        100.0,
        103.0,
        100.0,
        103.0,
        100.0,
        103.0,
        100.0,
        103.0,
        100.0,
      ];
      final WorkloadComparisonResult secondSlowWorkload =
          evaluateWorkloadVerdict(
            suite: 'flutter',
            id: 'order_second_slow',
            label: 'Second-run 3% slower',
            referenceRoundMedians: secondSlowRef,
            candidateRoundMedians: secondSlowCand,
          );
      final ReleaseGateReport secondSlowSelfCheck = ReleaseGateReport(
        rounds: 10,
        selfCheck: true,
        workloads: <WorkloadComparisonResult>[secondSlowWorkload],
        rssChecks: const <RssComparisonResult>[],
      );
      expect(secondSlowSelfCheck.hasOrderEffectFailure, isTrue);
      expect(secondSlowSelfCheck.passed, isFalse);
      expect(
        secondSlowSelfCheck.orderEffectFailureMessage,
        allOf(contains('0.971x'), contains('1.030x'), contains('1.01x')),
      );
    });
  });
}
