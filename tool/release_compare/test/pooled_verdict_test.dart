import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

double _normal(math.Random rng) {
  final double u1 = 1.0 - rng.nextDouble();
  final double u2 = rng.nextDouble();
  return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
}

/// A clock that advances one second of wall time and of the gate's own CPU
/// per read, with 0.3 s of host-wide CPU beyond it (the launch credit of a
/// six-launch palindrome).
final class _SteadyUnitClock implements CpuClock {
  int _reads = 0;

  @override
  CpuSnapshot? read() {
    final int r = _reads++;
    return CpuSnapshot(
      cpuTicks: <List<int>>[
        <int>[r * 130, 0, 0, 0],
      ],
      ticksPerSecond: 100,
      ownSeconds: r.toDouble(),
      wallMicros: r * 1000000,
    );
  }
}

/// A pool of 25 layouts whose geometric mean is exactly [ratio]: 24
/// alternating `ratio·e^-d`, `ratio·e^d`, and one at [ratio].
PooledStats _time(double ratio, [double d = 0.002]) =>
    poolLayoutValues(<double>[
      for (int i = 0; i < 25; i++)
        math.log(ratio) + (i == 24 ? 0.0 : (i.isOdd ? d : -d)),
    ]);

/// A [WorkDelta] of [fraction] (`0.001` is `+0.10%`) on every layout.
WorkDelta _work(double fraction) {
  final double log = math.log(1.0 + fraction);
  return WorkDelta(
    logDelta: log,
    perLayout: List<double>.filled(workCountSlots, log),
  );
}

/// A card row's decision: time ratios and work fractions per pair.
CoreWorkRuleDecision _card({
  double hrTime = 1.0,
  double hbTime = 1.0,
  double brTime = 1.0,
  double hr = 0.0,
  double hb = 0.0,
  double br = 0.0,
  double aa = 0.0,
  double rss = 1.0,
}) => decideWorkRule(
  time: <String, PooledStats>{
    'H/R': _time(hrTime),
    'H/B': _time(hbTime),
    'B/R': _time(brTime),
    "R'/R": _time(1.0),
  },
  work: <String, WorkDelta>{
    'H/R': _work(hr),
    'H/B': _work(hb),
    'B/R': _work(br),
    "R'/R": _work(aa),
  },
  rssRatio: rss,
);

/// A release row's decision: H/R time ratio and work fractions.
CoreWorkRuleDecision _release({
  double hrTime = 1.0,
  double hr = 0.0,
  double aa = 0.0,
}) => decideWorkRule(
  time: <String, PooledStats>{'H/R': _time(hrTime), "R'/R": _time(1.0)},
  work: <String, WorkDelta>{'H/R': _work(hr), "R'/R": _work(aa)},
);

/// A gated core row carrying [decision].
CoreLayoutResult _row(String id, CoreWorkRuleDecision decision) =>
    CoreLayoutResult(
      id: id,
      gated: true,
      pools: decision.time,
      meanLogPools: decision.time,
      perLayout: <String, List<double>>{
        for (final String p in decision.time.keys)
          p: List<double>.filled(baseLayoutCount, decision.time[p]!.mean),
      },
      extended: false,
      decision: decision,
    );

/// A counted run whose timed samples read [perOp] instructions per op each.
TimedWork _samples(List<double> perOp, {int ops = 100}) => TimedWork(
  opsPerSample: ops,
  sampleInstructions: <int>[for (final double v in perOp) (v * ops).round()],
  sampleCycles: List<int>.filled(perOp.length, 1),
);

/// A work counter that reports [fraction] (default flat) for every pair.
WorkCounter _flatWork(
  LayoutPurpose purpose, [
  double Function(String workload, String pair)? fraction,
]) =>
    (String w) async => <String, WorkDelta>{
      for (final (String, String) p in layoutPairs(purpose))
        '${p.$1}/${p.$2}': _work(fraction?.call(w, '${p.$1}/${p.$2}') ?? 0.0),
    };

/// Payloads for a fake layouts run: `value(side, slot, rotation, workload)`
/// is the log of the process's single sample, in microseconds around 100.
LayoutWorkerInvoker _fakeInvoker(
  double Function(String side, int slot, String workload, int call) logOf,
  List<String> calls, {
  int Function(String side, String workload)? rssOf,
}) {
  int n = 0;
  return ({required String side, required int slot, String? workload}) async {
    calls.add('$side:$slot:${workload ?? 'warm'}');
    final double us = workload == null
        ? 1.0
        : 100.0 * math.exp(logOf(side, slot, workload, n++));
    final int rss = workload == null
        ? 1000
        : rssOf?.call(side, workload) ?? 1000;
    return WorkerRoundPayload(
      suite: 'core',
      maxRssBytes: rss,
      samples: <WorkloadRoundSample>[
        if (workload != null)
          WorkloadRoundSample(
            id: workload,
            label: workload,
            medianUs: us,
            samplesUs: <double>[us],
            peakRssBytes: rss,
          ),
      ],
    );
  };
}

/// Runs [runLayoutSuite] on fakes.
Future<List<CoreLayoutResult>> _suite(
  LayoutPurpose purpose,
  List<String> workloads,
  double Function(String side, int slot, String workload, int call) logOf, {
  Set<String>? gated,
  List<String>? calls,
  int Function(String side, String workload)? rssOf,
  WorkCounter? countWork,
  CpuUnitRunner? cpu,
}) => runLayoutSuite(
  purpose: purpose,
  workloads: workloads,
  gated: gated ?? workloads.toSet(),
  aotRuntime: 'dartaotruntime',
  aotPathOf: (String side, int slot) => '/run/$side/L$slot.aot',
  invoke: _fakeInvoker(logOf, calls ?? <String>[], rssOf: rssOf),
  countWork: countWork ?? _flatWork(purpose),
  cpu: cpu,
);

/// Writes `L0.nm`-`L<n-1>.nm` into [dir], each `text-<tag>-<slot>`.
void _writeNm(String dir, String tag, [int n = extendedLayoutCount]) {
  Directory(dir).createSync(recursive: true);
  for (int i = 0; i < n; i++) {
    File('$dir/L$i.nm').writeAsStringSync('text-$tag-$i\n');
  }
}

/// The body of the top-level function [name] in [source]: from its opening
/// brace to the closing brace at column 0.
String _functionBody(String source, String name) {
  final int start = source.indexOf(
    RegExp('^(?:\\S.*\\s)?$name\\(', multiLine: true),
  );
  expect(start, isNonNegative, reason: name);
  final RegExp headerPattern = RegExp(r'\)(?: async)? \{\n');
  final RegExpMatch? headerEnd = headerPattern.firstMatch(
    source.substring(start),
  );
  expect(headerEnd, isNotNull, reason: name);
  final int open = start + headerEnd!.end;
  return source.substring(open, source.indexOf('\n}\n', open));
}

void main() {
  group('Work rule: pooled statistics, decisions and the core suite', () {
    test(
      't quantiles match the tables at df 24 and 48, the listed upper bound uses t, and the pool rejects other gate sizes '
      '(Mutation: use z = 1.96 in the upper bound, or drop the df assert)',
      () {
        // Mutation: use z = 1.96 in the upper bound, or drop the df assert.
        expect(tQuantile(0.975, 24), closeTo(2.0639, 1e-4));
        expect(tQuantile(0.975, 48), closeTo(2.0106, 1e-4));
        expect(tQuantile(0.025, 24), closeTo(-2.0639, 1e-4));
        expect(tCdf(0.0, 10), closeTo(0.5, 1e-12));
        expect(
          () => poolLayoutValues(List<double>.filled(24, 0.0)),
          throwsArgumentError,
        );
        // Mean 1.008 with an SD that puts mean + 1.96·SE under 1.020 but
        // mean + 2.0639·SE over it: listed only through t.
        final double mean = math.log(1.008);
        final double d = 5 * (math.log(1.020) - mean) / 2.01;
        final List<double> v = <double>[
          for (int i = 0; i < 25; i++)
            mean + (i == 24 ? 0 : (i.isEven ? d : -d)),
        ];
        final PooledStats p = poolLayoutValues(v);
        expect(p.t, closeTo(2.0639, 1e-4));
        expect(p.mean + 1.96 * p.se, lessThan(math.log(1.020)));
        expect(p.upper, greaterThan(math.log(timeListUpper)));
        final CoreWorkRuleDecision listed = decideWorkRule(
          time: <String, PooledStats>{'H/R': p, "R'/R": _time(1.0)},
          work: <String, WorkDelta>{'H/R': _work(0), "R'/R": _work(0)},
        );
        expect(listed.verdict, WorkloadVerdict.listed);
      },
    );

    test(
      'the extension triggers on an H/R or H/B SE above 0.25%, not on the SD and not on the A/A '
      '(Mutation: trigger the extension on the SD, or extend on the A/A)',
      () {
        // Mutation: trigger the extension on the SD, or extend on the A/A.
        List<double> spread(double sd) => <double>[
          for (int i = 0; i < 25; i++) i == 24 ? 0.0 : (i.isEven ? sd : -sd),
        ];
        final PooledStats ok = poolLayoutValues(List<double>.filled(25, 0.0));
        final PooledStats narrow = poolLayoutValues(spread(0.011));
        final PooledStats wide = poolLayoutValues(spread(0.0135));
        expect(narrow.sd, greaterThan(extensionSeThreshold));
        expect(narrow.se, lessThan(extensionSeThreshold));
        expect(needsLayoutExtension(headVsRef: narrow), isFalse);
        expect(wide.se, greaterThan(extensionSeThreshold));
        expect(needsLayoutExtension(headVsRef: wide), isTrue);
        expect(needsLayoutExtension(headVsRef: ok, headVsBase: wide), isTrue);
      },
    );

    test('palindromes balance positions and self-precedence over every rotation, plain runs all rotations, and pad rotations spread evenly '
        '(Mutation: reduce the rotation set to one, or give plain a single rotation)', () {
      // Mutation: reduce the rotation set to one, or give plain a single
      // rotation.
      for (final LayoutPurpose purpose in <LayoutPurpose>[
        LayoutPurpose.release,
        LayoutPurpose.card,
      ]) {
        final List<String> sides = layoutSides(purpose);
        final int k = sides.length;
        final Map<(String, int), int> positions = <(String, int), int>{};
        final Map<String, int> selfPreceded = <String, int>{};
        for (int r = 0; r < k; r++) {
          final List<String> p = layoutPalindrome(sides, r);
          expect(p, hasLength(2 * k));
          expect(p.reversed.toList(), p);
          for (int i = 0; i < p.length; i++) {
            positions[(p[i], i)] = (positions[(p[i], i)] ?? 0) + 1;
            if (i > 0 && p[i - 1] == p[i]) {
              selfPreceded[p[i]] = (selfPreceded[p[i]] ?? 0) + 1;
            }
          }
        }
        for (final String side in sides) {
          for (int i = 0; i < 2 * k; i++) {
            expect(positions[(side, i)], 1, reason: '$purpose $side @$i');
          }
          expect(selfPreceded[side], 1, reason: '$purpose $side');
        }
        final List<(int, int)> blocks = layoutBlocks(<int>[
          for (int i = 0; i < 25; i++) i,
        ], k);
        expect(blocks.where(((int, int) b) => b.$1 == 0), hasLength(k));
        for (int r = 0; r < k; r++) {
          expect(
            blocks.where(((int, int) b) => b.$1 > 0 && b.$2 == r),
            hasLength(24 ~/ k),
          );
        }
      }
      expect(
        layoutPalindrome(<String>['R', 'H', sideAa], 0).join(),
        "RHR'R'HR",
      );
      expect(
        layoutPalindrome(<String>['R', 'H', sideAa], 1).join(),
        "HR'RRR'H",
      );
    });

    test('the A/A side pairs layout i with an A/A-set pad and is never plain; calibration H is never plain '
        '(Mutation: pair the A/A side with plain at slot 0)', () {
      // Mutation: pair the A/A side with plain at slot 0.
      for (int slot = 0; slot < 49; slot++) {
        final ({LayoutRole role, int index}) aa = layoutSlotPad(
          LayoutPurpose.card,
          sideAa,
          slot,
        );
        expect(aa.role, LayoutRole.aa);
        expect(aa.index, slot + 1);
        expect(
          layoutSlotPad(LayoutPurpose.calibration, 'H', slot).index,
          slot + 1,
        );
        expect(layoutSlotPad(LayoutPurpose.card, 'H', slot).index, slot);
      }
    });

    test('a layouts run pools per-layout means (plain over its rotations), extends on SE, keeps an outlying layout\'s only measurement, and counts work once per workload '
        '(Mutation: use the median of a plain layout\'s rotations, or re-measure an outlying layout)', () async {
      // Mutation: use the median of a plain layout's rotations, or re-measure
      // an outlying layout.
      final List<String> calls = <String>[];
      final List<String> counted = <String>[];
      // Head on release: +0.3% everywhere, plain rotations of H run
      // 0, 0, +9%; slot 7 runs +8%.
      int hCallsAtSlot0 = 0;
      final List<CoreLayoutResult> results = await _suite(
        LayoutPurpose.release,
        const <String>['w'],
        (String side, int slot, String w, int call) {
          if (side != 'H') {
            return 0.0;
          }
          if (slot == 0) {
            final int rotation = hCallsAtSlot0++ ~/ 2;
            return rotation == 2 ? math.log(1.09) : math.log(1.003);
          }
          return slot == 7 ? math.log(1.08) : math.log(1.003);
        },
        calls: calls,
        countWork: (String w) {
          counted.add(w);
          return _flatWork(LayoutPurpose.release)(w);
        },
      );
      final CoreLayoutResult r = results.single;
      final List<double> hr = r.perLayout['H/R']!;
      // Two outlying layouts push the SE over 0.25%: 24 more layouts run.
      expect(r.extended, isTrue);
      expect(hr, hasLength(49));
      expect(
        math.exp(hr[0]),
        closeTo(math.exp((2 * math.log(1.003) + math.log(1.09)) / 3), 1e-9),
      );
      expect(math.exp(hr[7]), closeTo(1.08, 1e-9));
      expect(
        calls.where((String c) => c == 'H:7:w'),
        hasLength(2),
        reason: 'slot 7 runs one palindrome, with no re-measure',
      );
      expect(
        r.pools['H/R']!.mean,
        closeTo(hr.reduce((double a, double b) => a + b) / 49, 1e-12),
      );
      expect(r.verdict, WorkloadVerdict.pass);
      expect(counted, <String>['w']);
      expect(calls.where((String c) => c.endsWith(':warm')), isNotEmpty);
    });

    test('the mean of logs averages the index-paired sample log ratios where the time statistic takes their median '
        '(Mutation: take the median in the mean of logs)', () {
      // Mutation: take the median in the mean of logs.
      const List<double> ref = <double>[10, 10, 10];
      const List<double> cand = <double>[10, 10, 13];
      expect(
        pairedRoundLogRatio(
          referenceMedianUs: 10,
          candidateMedianUs: 10,
          referenceSamplesUs: ref,
          candidateSamplesUs: cand,
        ),
        closeTo(0.0, 1e-12),
      );
      expect(
        pairedRoundMeanLogRatio(
          referenceMedianUs: 10,
          candidateMedianUs: 10,
          referenceSamplesUs: ref,
          candidateSamplesUs: cand,
        ),
        closeTo(math.log(1.3) / 3, 1e-12),
      );
      expect(
        pairedRoundMeanLogRatio(referenceMedianUs: 10, candidateMedianUs: 20),
        closeTo(math.log(2.0), 1e-12),
      );
    });

    test(
      'the run verdict ranks BLOCK > REVIEW > LISTED > PASS, and reported workloads never change it '
      '(Mutation: rank LISTED above REVIEW, or count a reported workload)',
      () async {
        // Mutation: rank LISTED above REVIEW, or count a reported workload.
        const WorkloadVerdict p = WorkloadVerdict.pass;
        const WorkloadVerdict l = WorkloadVerdict.listed;
        const WorkloadVerdict v = WorkloadVerdict.review;
        const WorkloadVerdict b = WorkloadVerdict.block;
        expect(overallLayoutVerdict(<WorkloadVerdict>[p, l, v, b]), b);
        expect(overallLayoutVerdict(<WorkloadVerdict>[l, v, p]), v);
        expect(overallLayoutVerdict(<WorkloadVerdict>[v, l]), v);
        expect(overallLayoutVerdict(<WorkloadVerdict>[p, l]), l);
        expect(overallLayoutVerdict(<WorkloadVerdict>[p]), p);
        final List<CoreLayoutResult> results = await _suite(
          LayoutPurpose.card,
          const <String>['ok', 'reported_bad'],
          (String side, int slot, String w, int call) =>
              w == 'reported_bad' && side == 'H' ? math.log(1.04) : 0.0,
          gated: const <String>{'ok'},
          rssOf: (String side, String w) =>
              w == 'reported_bad' && side == 'H' ? 1200 : 1000,
        );
        final Map<String, CoreLayoutResult> byId = <String, CoreLayoutResult>{
          for (final CoreLayoutResult r in results) r.id: r,
        };
        expect(byId['ok']!.verdict, WorkloadVerdict.pass);
        expect(byId['reported_bad']!.verdict, WorkloadVerdict.block);
        expect(
          GateRunReport(
            purpose: LayoutPurpose.card,
            hostSummary: 'h',
            core: results,
          ).verdictLabel,
          'PASS',
        );
      },
    );

    test('each core CPU unit is one palindrome, and its launches equal the palindrome length '
        '(Mutation: credit one launch per unit, or per side)', () async {
      // Mutation: credit one launch per unit, or per side.
      for (final LayoutPurpose purpose in <LayoutPurpose>[
        LayoutPurpose.release,
        LayoutPurpose.card,
      ]) {
        final CpuUnitRunner runner = CpuUnitRunner(
          clock: _SteadyUnitClock(),
          topProcesses: () => const <String>[],
        );
        await _suite(
          purpose,
          const <String>['w'],
          (String side, int slot, String w, int call) => 0.0,
          cpu: runner,
        );
        final int palindrome = 2 * layoutSides(purpose).length;
        expect(runner.records, isNotEmpty);
        for (final CpuUnitRecord r in runner.records) {
          expect(r.cpu.launches, palindrome, reason: '$purpose ${r.label}');
        }
      }
    });

    test('the core RSS ratio is the median head RSS over the median RSS-pair denominator, and above 1.10 blocks '
        '(Mutation: delete the core RSS check, or read the reference side as the numerator)', () async {
      // Mutation: delete the core RSS check, or read the reference side as
      // the numerator.
      final List<CoreLayoutResult> results = await _suite(
        LayoutPurpose.release,
        const <String>['grows', 'flat'],
        (String side, int slot, String w, int call) => 0.0,
        rssOf: (String side, String w) =>
            w == 'grows' && side == 'H' ? 1200 : 1000,
      );
      final Map<String, CoreLayoutResult> byId = <String, CoreLayoutResult>{
        for (final CoreLayoutResult r in results) r.id: r,
      };
      expect(byId['grows']!.rssRatio, closeTo(1.2, 1e-12));
      expect(byId['grows']!.verdict, WorkloadVerdict.block);
      expect(byId['grows']!.decision.labels, contains('RSS > 1.10'));
      expect(byId['flat']!.rssRatio, closeTo(1.0, 1e-12));
      expect(byId['flat']!.verdict, WorkloadVerdict.pass);
      expect(_card(rss: 1.10).verdict, WorkloadVerdict.pass);
      expect(_card(rss: 1.101).verdict, WorkloadVerdict.block);
    });

    test('each block shuffles its workload order from a fixed seed: every order is a permutation, the same block gives the same order, and blocks differ '
        '(Mutation: never shuffle the block order)', () {
      // Mutation: never shuffle the block order.
      final List<String> workloads = <String>[
        for (int i = 0; i < 8; i++) 'w$i',
      ];
      final Set<String> orders = <String>{};
      for (final (int slot, int rotation) in layoutBlocks(<int>[
        for (int i = 0; i < 25; i++) i,
      ], 3)) {
        final List<String> order = layoutBlockOrder(
          workloads,
          sharedGateSeedBase,
          slot,
          rotation,
        );
        expect(order.toSet(), workloads.toSet());
        expect(order, hasLength(workloads.length));
        expect(
          layoutBlockOrder(workloads, sharedGateSeedBase, slot, rotation),
          order,
        );
        orders.add(order.join(','));
      }
      expect(orders.length, greaterThan(20));
      expect(orders, isNot(contains(workloads.join(','))));
    });

    test('T-a: in a release run an H/R estimate of 1.0300 is listed on time and 1.0301 is listed as over 3% with the same work, and blocks with more work; a mean of 1.025 with an upper bound of 1.035 is listed, not blocked '
        '(Mutation: compare the upper bound)', () {
      // Mutation: compare the upper bound.
      final CoreWorkRuleDecision at = _release(hrTime: 1.0300);
      expect(at.timeOverReference, isFalse);
      expect(at.verdict, WorkloadVerdict.listed);
      expect(at.labels, <String>['listed: time']);
      final CoreWorkRuleDecision over = _release(hrTime: 1.0301);
      expect(over.timeOverReference, isTrue);
      expect(over.timeBlocks, isFalse);
      expect(over.verdict, WorkloadVerdict.listed);
      expect(over.labels, <String>[overReferenceLabel]);
      final CoreWorkRuleDecision overWithWork = _release(
        hrTime: 1.0301,
        hr: 0.002,
      );
      expect(overWithWork.verdict, WorkloadVerdict.block);
      expect(overWithWork.labels, <String>['work', 'time']);
      // Mean 1.025, SD so wide that mean + t·SE reaches 1.035.
      final double d = (math.log(1.035) - math.log(1.025)) / 2.0639 * 5;
      final List<double> v = <double>[
        for (int i = 0; i < 25; i++)
          math.log(1.025) + (i == 24 ? 0 : (i.isEven ? d : -d)),
      ];
      final PooledStats wide = poolLayoutValues(v);
      expect(math.exp(wide.upper), greaterThan(1.034));
      final CoreWorkRuleDecision upper = decideWorkRule(
        time: <String, PooledStats>{'H/R': wide, "R'/R": _time(1.0)},
        work: <String, WorkDelta>{'H/R': _work(0), "R'/R": _work(0)},
      );
      expect(upper.timeOverReference, isFalse);
      expect(upper.verdict, WorkloadVerdict.listed);
      // At or under 1.010 with a tight upper bound: PASS.
      expect(_release(hrTime: 1.010).verdict, WorkloadVerdict.pass);
      expect(_release(hrTime: 1.0101).verdict, WorkloadVerdict.listed);
    });

    test('a card run lists the card\'s own time on H/B: an estimate above 1.010 or an upper bound above 1.020, and never blocks on it '
        '(Mutation: list a card row on its H/R time)', () {
      // Mutation: list a card row on its H/R time.
      expect(_card(hbTime: 1.010).verdict, WorkloadVerdict.pass);
      final CoreWorkRuleDecision listed = _card(hbTime: 1.0101);
      expect(listed.verdict, WorkloadVerdict.listed);
      expect(listed.labels, <String>['listed: time (card)']);
      final CoreWorkRuleDecision slow = _card(hbTime: 1.05, hrTime: 1.02);
      expect(slow.timeBlocks, isFalse);
      expect(slow.verdict, WorkloadVerdict.listed);
      final double d = (math.log(1.035) - math.log(1.005)) / 2.0639 * 5;
      final CoreWorkRuleDecision upper = decideWorkRule(
        time: <String, PooledStats>{
          'H/R': _time(1.0),
          'H/B': poolLayoutValues(<double>[
            for (int i = 0; i < 25; i++)
              math.log(1.005) + (i == 24 ? 0 : (i.isEven ? d : -d)),
          ]),
          'B/R': _time(1.0),
          "R'/R": _time(1.0),
        },
        work: <String, WorkDelta>{
          'H/R': _work(0),
          'H/B': _work(0),
          'B/R': _work(0),
          "R'/R": _work(0),
        },
      );
      expect(upper.verdict, WorkloadVerdict.listed);
    });

    test('T-b: card work of +0.10% on H/B at time 0.99 blocks with cause "card" and +0.09% passes; a release run blocks on H/R work of +0.10% without a cause '
        '(Mutation: gate card work on H/R, or drop the release work line)', () {
      // Mutation: gate card work on H/R, or drop the release work line.
      final CoreWorkRuleDecision line = _card(hrTime: 0.99, hb: 0.0010);
      expect(line.workBlocks, isTrue);
      expect(line.verdict, WorkloadVerdict.block);
      expect(line.labels, <String>['work (card)']);
      final CoreWorkRuleDecision under = _card(hrTime: 0.99, hb: 0.0009);
      expect(under.workBlocks, isFalse);
      expect(under.verdict, WorkloadVerdict.pass);
      final CoreWorkRuleDecision release = _release(hrTime: 0.99, hr: 0.001);
      expect(release.verdict, WorkloadVerdict.block);
      expect(release.workCause, isNull);
      expect(release.labels, <String>['work']);
      expect(_release(hrTime: 0.99, hr: 0.0009).verdict, WorkloadVerdict.pass);
    });

    test('card mode, base-only work: H/B 0 with B/R and H/R +2% does not block the card, and the base-debt section names the row with cause "base" '
        '(Mutation: gate card work on H/B or H/R)', () {
      // Mutation: gate card work on H/B or H/R.
      final CoreWorkRuleDecision d = _card(hb: 0.0, br: 0.02, hr: 0.02);
      expect(d.workBlocks, isFalse);
      expect(d.verdict, isNot(WorkloadVerdict.block));
      expect(d.verdict, WorkloadVerdict.pass);
      expect(d.labels, isEmpty);
      expect(d.baseDebt.map((BaseDebt b) => b.label), <String>[
        'work H/R +2.000% B/R +2.000% (base)',
      ]);
      final String text = GateRunReport(
        purpose: LayoutPurpose.card,
        hostSummary: 'h',
        core: <CoreLayoutResult>[_row('base_only', d)],
      ).formatText(referenceSummary: 'r', candidateSummary: 'c');
      expect(
        text,
        contains(
          RegExp(
            r'Base debt \(held for 0\.3\.0[^\n]*\): 1 row\n'
            r'  base_only +work H/R \+2\.000% B/R \+2\.000% \(base\)\n',
          ),
        ),
      );
      // H/R over the line with neither H/B nor B/R over it alone is base
      // debt "card + base"; H/R over it because H/B is, is the card's own.
      expect(
        _card(hr: 0.0012, hb: 0.0006, br: 0.0006).baseDebt.single.cause,
        'card + base',
      );
      expect(_card(hr: 0.004, hb: 0.004).baseDebt, isEmpty);
    });

    test('H/B +0.4% with B/R -0.4% and H/R 0 blocks with cause "card" '
        '(Mutation: gate work on H/R only)', () {
      // Mutation: gate work on H/R only.
      final CoreWorkRuleDecision d = _card(hr: 0.0, hb: 0.004, br: -0.004);
      expect(d.workBlocks, isTrue);
      expect(d.verdict, WorkloadVerdict.block);
      expect(d.workCause, 'card');
      expect(d.labels, <String>['work (card)']);
    });

    test('base-debt time: B/R 1.02 with H/B 1.000 is not listed on the card and appears in the base-debt section with cause "base"; H/R over 1.010 with neither H/B nor B/R over it is "card + base" '
        '(Mutation: list a card row on its H/R time)', () {
      // Mutation: list a card row on its H/R time.
      final CoreWorkRuleDecision d = _card(
        hrTime: 1.02,
        brTime: 1.02,
        hbTime: 1.000,
      );
      expect(d.timeListed, isFalse);
      expect(d.verdict, WorkloadVerdict.pass);
      expect(d.labels, isEmpty);
      expect(d.baseDebt.map((BaseDebt b) => b.label), <String>[
        'time H/R 1.0200x B/R 1.0200x (base)',
      ]);
      final String text = GateRunReport(
        purpose: LayoutPurpose.card,
        hostSummary: 'h',
        core: <CoreLayoutResult>[_row('slow_base', d)],
      ).formatText(referenceSummary: 'r', candidateSummary: 'c');
      expect(
        text,
        contains('  slow_base'.padRight(46) + ' time H/R 1.0200x B/R 1.0200x'),
      );
      expect(
        _card(
          hrTime: 1.012,
          hbTime: 1.006,
          brTime: 1.006,
        ).baseDebt.single.cause,
        'card + base',
      );
      expect(_card(hrTime: 1.02, hbTime: 1.02).baseDebt, isEmpty);
    });

    test('card mode, time over 3% with the same work: an H/R time of 1.035 with equal work is LISTED "over 3% vs 0.2.1, same card work", not BLOCK; with card work up it blocks on work '
        '(Mutation: block a card row on an H/R estimate above 1.03)', () {
      // Mutation: block a card row on an H/R estimate above 1.03.
      final CoreWorkRuleDecision same = _card(hrTime: 1.035, brTime: 1.035);
      expect(same.sameWork, isTrue);
      expect(same.timeBlocks, isFalse);
      expect(same.verdict, WorkloadVerdict.listed);
      expect(same.labels, <String>[cardOverReferenceLabel]);
      expect(cardOverReferenceLabel, 'over 3% vs 0.2.1, same card work');
      final CoreWorkRuleDecision both = _card(
        hrTime: 1.035,
        hbTime: 1.035,
        hr: 0.002,
        hb: 0.002,
      );
      expect(both.verdict, WorkloadVerdict.block);
      expect(both.labels, <String>[
        'work (card)',
        'over 3% vs 0.2.1',
        'listed: time (card)',
      ]);
    });

    test('release mode: an H/R time of 1.035 with equal work is LISTED "over 3% vs 0.2.1, same work"; with H/R work +0.2% it is BLOCK '
        '(Mutation: block a release row over 3% with the same work)', () {
      // Mutation: block a release row over 3% with the same work.
      final CoreWorkRuleDecision same = _release(hrTime: 1.035);
      expect(same.timeBlocks, isFalse);
      expect(same.verdict, WorkloadVerdict.listed);
      expect(same.labels, <String>[overReferenceLabel]);
      expect(overReferenceLabel, 'over 3% vs 0.2.1, same work');
      final CoreWorkRuleDecision more = _release(hrTime: 1.035, hr: 0.002);
      expect(more.verdict, WorkloadVerdict.block);
      expect(more.labels, <String>['work', 'time']);
    });

    test('T-e: an R\'/R work delta of +0.15% or -0.15% voids the row\'s work and makes it REVIEW, even over a work block; +0.10% does not '
        '(Mutation: ignore the work A/A)', () {
      // Mutation: ignore the work A/A.
      final CoreWorkRuleDecision up = _card(aa: 0.0015);
      expect(up.workVoid, isTrue);
      expect(up.verdict, WorkloadVerdict.review);
      expect(up.labels, <String>["work void: R'/R outside ±0.10%"]);
      expect(_card(aa: -0.0015).verdict, WorkloadVerdict.review);
      final CoreWorkRuleDecision voidOverWork = _card(hb: 0.004, aa: 0.0015);
      expect(voidOverWork.workBlocks, isFalse);
      expect(voidOverWork.verdict, WorkloadVerdict.review);
      expect(_card(aa: 0.0009).verdict, WorkloadVerdict.pass);
      // A void row never has the same work: over 3% it blocks in a release
      // run and stays REVIEW, without "same work", in a card run.
      final CoreWorkRuleDecision timeOnVoid = _release(hrTime: 1.04, aa: 0.002);
      expect(timeOnVoid.verdict, WorkloadVerdict.block);
      expect(timeOnVoid.labels.first, 'time');
      final CoreWorkRuleDecision cardOnVoid = _card(hrTime: 1.04, aa: 0.002);
      expect(cardOnVoid.verdict, WorkloadVerdict.review);
      expect(cardOnVoid.labels, contains('over 3% vs 0.2.1'));
    });

    test('the report prints every row\'s H/R, H/B and B/R time with the mean of logs beside it, the work deltas with their sample means, the labels, the base debt, the median disclosure and the limitations '
        '(Mutation: drop B/R time or the mean of logs from the row, drop the work mean or the median disclosure, or drop a limitation)', () async {
      // Mutation: drop B/R time or the mean of logs from the row, drop the
      // work mean or the median disclosure, or drop a limitation.
      final List<CoreLayoutResult> results = await _suite(
        LayoutPurpose.card,
        const <String>['debt', 'own_work'],
        (String side, int slot, String w, int call) {
          // B carries +3.5% time debt over 0.2.1; H adds nothing.
          return side == 'B' || side == 'H' ? math.log(1.035) : 0.0;
        },
        countWork: _flatWork(
          LayoutPurpose.card,
          (String w, String pair) =>
              w == 'own_work' && (pair == 'H/B' || pair == 'H/R') ? 0.002 : 0,
        ),
      );
      final GateRunReport cardReport = GateRunReport(
        purpose: LayoutPurpose.card,
        hostSummary: 'Test Host',
        runDir: '/abs/run',
        core: results,
        layouts: const LayoutBuildSummary(
          sides: <SideLayoutBuild>[],
          identityGuard: <String, String?>{
            'R': '/ref/R',
            'H': null,
            'B': '/ref/B',
            "R'": "/ref/R'",
          },
        ),
      );
      final String text = cardReport.formatText(
        referenceSummary: 'r',
        candidateSummary: 'c',
      );
      expect(
        text,
        contains(
          'Run dir:   /abs/run\n'
          'Work dir:  /abs/run\n'
          'RSS log:   /abs/run/rss_samples.jsonl\n'
          'Core heap: --new_gen_semi_initial_size=32 '
          '--new_gen_semi_max_size=32 '
          '(core_incremental_first_edit_only count: '
          '--new_gen_semi_initial_size=512 --new_gen_semi_max_size=512)\n',
        ),
      );
      expect(
        text,
        matches(
          RegExp(
            r'time  H/R 1\.0350x \[\S+\] mean-of-logs 1\.0350x  '
            r'H/B 1\.0000x \[\S+\] mean-of-logs 1\.0000x  '
            r'B/R 1\.0350x \[\S+\] mean-of-logs 1\.0350x  '
            r"R'/R 1\.0000x \[\S+\] mean-of-logs 1\.0000x",
          ),
        ),
      );
      expect(
        text,
        contains("work  H/R +0.000%  H/B +0.000%  B/R +0.000%  R'/R +0.000%"),
      );
      expect(
        text,
        contains("work  H/R +0.200%  H/B +0.200%  B/R +0.000%  R'/R +0.000%"),
      );
      expect(text, contains('LISTED: $cardOverReferenceLabel'));
      expect(text, contains('lists it as "$cardOverReferenceLabel"'));
      expect(text, contains('BLOCK: work (card); over 3% vs 0.2.1'));
      expect(
        text,
        contains(
          'the work of a rare GC pause no longer counts; a change that '
          'allocates more still shows in its own instructions and in the RSS '
          'bound',
        ),
      );
      expect(text, contains('to the base-debt section'));
      expect(
        text,
        contains(
          'core_incremental_first_edit_only counts its work with '
          '--new_gen_semi_initial_size=512 --new_gen_semi_max_size=512: its '
          'work excludes GC, and its allocation is bounded only by peak RSS '
          'on the timed runs. The 512 MB semi-space completes its first-touch '
          'faults (samples 0-1 at ~6 M instructions against ~4.2 M after) and '
          '2 scavenges before sample 8, so a run\'s figure is the median of '
          'its last 7 counted samples',
        ),
      );
      expect(text, contains('2 rows'));
      expect(text, contains('time H/R 1.0350x B/R 1.0350x (base)'));
      final String withMean = GateRunReport(
        purpose: LayoutPurpose.release,
        hostSummary: 'h',
        core: <CoreLayoutResult>[
          _row(
            'w',
            decideWorkRule(
              time: <String, PooledStats>{
                'H/R': _time(1.0),
                "R'/R": _time(1.0),
              },
              work: <String, WorkDelta>{
                'H/R': WorkDelta(
                  logDelta: math.log(1.0005),
                  perLayout: const <double>[],
                  meanLogDelta: math.log(1.04),
                  meanPerLayout: const <double>[],
                ),
                "R'/R": _work(0),
              },
            ),
          ),
        ],
      ).formatText(referenceSummary: 'r', candidateSummary: 'c');
      expect(withMean, contains('work  H/R +0.050% mean +4.000%'));
      expect(withMean, isNot(contains('Base debt')));
      expect(text, contains('H/R layouts over 1.03: 25, largest L'));
      expect(
        text,
        contains(
          '# pid of: dartaotruntime --new_gen_semi_initial_size=32 '
          '--new_gen_semi_max_size=32 /run/H/L0.aot --workload=debt '
          '--repeat=200',
        ),
      );
      expect(text, contains('Identity guard H: unguarded (no reference)'));
      expect(text, contains('Identity guard R: every timed .nm equals /ref/R'));
      expect(text, contains('Allocations are not counted directly'));
      expect(text, contains('above the pinned 32 MB semi-space floor'));
      const String gcLimitation =
          'core_incremental_first_edit_only counts its work with '
          '--new_gen_semi_initial_size=512 --new_gen_semi_max_size=512: its '
          'work excludes GC, its allocation is bounded only by peak RSS on '
          'the timed runs, and it is judged on the median of its last 7 '
          'counted samples, the steady regime after the 512 MB semi-space\'s '
          'first-touch faults and 2 scavenges before sample 8.';
      expect(text, contains(gcLimitation));
      final Map<String, Object?> cardJson = cardReport.toJson();
      expect(cardJson['schemaVersion'], 10);
      expect(cardJson['runDir'], '/abs/run');
      expect(cardJson['workerWorkingDirectory'], '/abs/run');
      const List<String> expectedCoreFlags = <String>[
        '--new_gen_semi_initial_size=32',
        '--new_gen_semi_max_size=32',
      ];
      const Map<String, List<String>> countFlags = <String, List<String>>{
        'core_incremental_first_edit_only': <String>[
          '--new_gen_semi_initial_size=512',
          '--new_gen_semi_max_size=512',
        ],
      };
      expect(cardJson['coreRuntimeFlags'], expectedCoreFlags);
      expect(cardJson['countRuntimeFlags'], countFlags);
      final List<Object?> limits = cardJson['limitations']! as List<Object?>;
      expect(
        limits.whereType<String>().where((String l) => l == gcLimitation),
        hasLength(1),
      );
      expect(text, contains('H has no identity reference'));
      expect(text, contains('Flutter in a card run compares H with B only'));
      expect(text, contains('Overall verdict: BLOCK (exit 1)'));
    });

    test('measureInstructionDelta runs the sides round by round, averages each side\'s per-op count over the rounds of each layout and pools the mean of the per-layout log deltas for every pair '
        '(Mutation: run each side\'s rounds back to back, count the first round only, or pool the median of the layouts)', () async {
      // Mutation: run each side's rounds back to back, count the first round
      // only, or pool the median of the layouts.
      final Map<String, int> runs = <String, int>{};
      final Map<String, int> calls = <String, int>{};
      final List<String> order = <String>[];
      final Map<String, WorkDelta> d = await measureInstructionDelta(
        aotOf: (String side, int slot) => '$side/L$slot',
        pairs: layoutPairs(LayoutPurpose.card),
        workload: 'w',
        run: (String aot, String workload) async {
          order.add(aot);
          runs[aot] = (runs[aot] ?? 0) + 1;
          final int call = calls[aot] = (calls[aot] ?? 0) + 1;
          final String side = aot.split('/').first;
          final int slot = int.parse(aot.split('/L').last);
          // H: +0.6% at L0-L1 only, and its first round reads 3% high.
          double perOp = 1000.0;
          if (side == 'H' && slot < 2) {
            perOp *= 1.006;
          }
          if (side == 'H' && call == 1) {
            perOp *= 1.03;
          }
          return _samples(<double>[perOp, perOp, perOp], ops: 1000000);
        },
      );
      expect(runs, hasLength(4 * workCountSlots));
      // Round by round across the sides: every side's round before any
      // side's next one.
      expect(order.take(8).toList(), <String>[
        'H/L0',
        'R/L0',
        'B/L0',
        "R'/L0",
        'H/L0',
        'R/L0',
        'B/L0',
        "R'/L0",
      ]);
      expect(runs.values.toSet(), <int>{workCountRounds});
      final double l0 = math.log((1.006 * 1.03 + 1.006 * 2) / 3);
      final double l2 = math.log((1.03 + 2) / 3);
      expect(d['H/B']!.perLayout[0], closeTo(l0, 1e-9));
      expect(d['H/B']!.perLayout[2], closeTo(l2, 1e-9));
      expect(
        d['H/B']!.logDelta,
        closeTo((2 * l0 + 6 * l2) / workCountSlots, 1e-9),
      );
      expect(d['H/R']!.logDelta, closeTo(d['H/B']!.logDelta, 1e-12));
      expect(d['B/R']!.logDelta, closeTo(0.0, 1e-12));
      expect(d["R'/R"]!.logDelta, closeTo(0.0, 1e-12));
    });

    test('a run\'s work is the median of its per-sample instructions per op: one sample inflated 15x (a GC pause inside a timed batch) leaves the per-layout figure unchanged, the median is the sorted middle (the mean of the two middles on an even count), and the sample mean beside it moves '
        '(Mutation: take the sum over the timed samples or their mean as the run\'s figure, drop the sort, take the minimum, take the lower middle, or skip the even-count average)', () async {
      // Mutation: take the sum over the timed samples or their mean as the
      // run's figure, drop the sort, take the minimum, take the lower
      // middle, or skip the even-count average.
      const List<double> clean = <double>[
        45000,
        45100,
        44900,
        45050,
        44950,
        45000,
        45020,
        44980,
        45010,
        44990,
        45000,
        45030,
        44970,
        45000,
        45000,
      ];
      final List<double> paused = List<double>.of(clean);
      paused[6] = clean[6] * 15;
      final TimedWork plain = _samples(clean);
      final TimedWork gc = _samples(paused);
      expect(gc.instructionsPerOp, plain.instructionsPerOp);
      // The sorted middle is 45000; unsorted index 7 reads 44980 and the
      // minimum 44900.
      expect(plain.instructionsPerOp, 45000);
      expect(gc.instructionsPerOp, 45000);
      // Even count: the mean of the two sorted middles (20 and 30).
      expect(_samples(<double>[10, 1000, 20, 30]).instructionsPerOp, 25);
      // Unsorted, the middle index holds 40, the lower middle is 20 and the
      // minimum 10; the median is 30.
      expect(_samples(<double>[50, 10, 40, 20, 30]).instructionsPerOp, 30);
      // The sum over the batch, and the mean, would read the pause.
      double sumPerOp(TimedWork w) =>
          w.sampleInstructions.reduce((int a, int b) => a + b) /
          (w.sampleInstructions.length * w.opsPerSample);
      expect(sumPerOp(gc) / sumPerOp(plain), greaterThan(1.5));
      expect(gc.meanInstructionsPerOp, closeTo(sumPerOp(gc), 1e-6));
      // Pooled: R pauses in one round at L3 only; R' never does.
      final Map<String, WorkDelta> d = await measureInstructionDelta(
        aotOf: (String side, int slot) => '$side/L$slot',
        pairs: layoutPairs(LayoutPurpose.release),
        workload: 'w',
        run: (() {
          int rAtL3 = 0;
          return (String aot, String workload) async =>
              aot == 'R/L3' && rAtL3++ == 1 ? gc : plain;
        })(),
      );
      expect(d["R'/R"]!.perLayout[3], closeTo(0.0, 1e-12));
      expect(d["R'/R"]!.delta, closeTo(0.0, 1e-12));
      expect(d["R'/R"]!.meanPerLayout![3], lessThan(-0.1));
      expect(d["R'/R"]!.meanDelta, lessThan(-0.01));
      final CoreWorkRuleDecision row = decideWorkRule(
        time: <String, PooledStats>{'H/R': _time(1.0), "R'/R": _time(1.0)},
        work: d,
      );
      expect(row.verdict, WorkloadVerdict.pass);
    });

    test('the worker\'s sample JSON reads back as the same counts: ops per sample, each sample\'s instructions and each sample\'s cycles under their own keys '
        '(Mutation: read the cycles key into the instructions)', () {
      // Mutation: read the cycles key into the instructions.
      const TimedWork w = TimedWork(
        opsPerSample: 7,
        sampleInstructions: <int>[700, 1400, 2100],
        sampleCycles: <int>[11, 22, 33],
      );
      final TimedWork? back = TimedWork.fromSampleJson(
        jsonDecode(jsonEncode(w.toJson())) as Map<String, Object?>,
      );
      expect(back, isNotNull);
      expect(back!.opsPerSample, w.opsPerSample);
      expect(back.sampleInstructions, w.sampleInstructions);
      expect(back.sampleCycles, w.sampleCycles);
      expect(back.instructionsPerOp, 200);
    });

    test('a void row has no work-debt entry: R\'/R work outside the band leaves B/R and H/R work of +2% out of the base debt '
        '(Mutation: drop the void guard on the work debt)', () {
      // Mutation: drop the void guard on the work debt.
      final CoreWorkRuleDecision d = _card(aa: 0.002, br: 0.02, hr: 0.02);
      expect(d.workVoid, isTrue);
      expect(d.verdict, WorkloadVerdict.review);
      expect(d.baseDebt.where((BaseDebt b) => b.measure == 'work'), isEmpty);
      // The time debt of the same row still shows.
      expect(
        _card(
          aa: 0.002,
          br: 0.02,
          hr: 0.02,
          brTime: 1.02,
          hrTime: 1.02,
        ).baseDebt.map((BaseDebt b) => b.measure),
        <String>['time'],
      );
    });

    test('H/B and B/R crossing together give base-debt cause "base", on work and on time, beside the card\'s own verdict '
        '(Mutation: let a crossing H/B hide the base debt, as the old block-cause order did)', () {
      // Mutation: let a crossing H/B hide the base debt, as the old
      // block-cause order did.
      final CoreWorkRuleDecision work = _card(hb: 0.004, br: 0.004, hr: 0.008);
      expect(work.verdict, WorkloadVerdict.block);
      expect(work.labels, <String>['work (card)']);
      expect(work.baseDebt.single.measure, 'work');
      expect(work.baseDebt.single.cause, 'base');
      final CoreWorkRuleDecision time = _card(
        hbTime: 1.02,
        brTime: 1.02,
        hrTime: 1.04,
      );
      expect(time.verdict, WorkloadVerdict.listed);
      expect(time.baseDebt.single.measure, 'time');
      expect(time.baseDebt.single.cause, 'base');
    });

    test('defaultGateSuitesExecutor and runReleaseCompareCli launch timed '
        'warmups, timed palindromes, --tiny runs and count runs in the '
        'normalized runDir with pinned young-generation flags before the '
        'snapshot path '
        '(Mutation: bypass processLayoutWorkerInvoker or '
        'processCountedWorkerRunner in _executeGateSuites, omit '
        'coreRuntimeFlags, put flags after aotPath, use 512 MB on timed runs, '
        'omit initial_size=512 on first_edit_only count runs, or fail to '
        'normalize a relative runDir)', () async {
      // Mutation: bypass processLayoutWorkerInvoker or
      // processCountedWorkerRunner in _executeGateSuites, omit
      // coreRuntimeFlags, put flags after aotPath, use 512 MB on timed runs,
      // omit initial_size=512 on first_edit_only count runs, or fail to
      // normalize a relative runDir.
      final Directory tmp = Directory.systemTemp.createTempSync('rc_wiring_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      String templateDir() {
        for (final String p in <String>[
          Directory.current.absolute.path,
          '${Directory.current.absolute.path}/tool/release_compare',
        ]) {
          if (File('$p/lib/work_counts.dart').existsSync()) {
            return p;
          }
        }
        throw StateError('tool/release_compare not found');
      }

      final String tmpl = templateDir();
      final String repoRoot = Directory(tmpl).parent.parent.path;
      final File log = File('${tmp.path}/launches.log');
      final File runtime = File('${tmp.path}/fake_aot_runtime.sh')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'set -eu\n'
          'printf \'%s\\t%s\\n\' "\$PWD" "\$*" >> "${log.path}"\n'
          'wl="warm"\n'
          'out=""\n'
          'for a in "\$@"; do\n'
          '  case "\$a" in\n'
          '    --workload=*) wl="\${a#--workload=}" ;;\n'
          '    --out=*) out="\${a#--out=}" ;;\n'
          '  esac\n'
          'done\n'
          'printf \'{"suite":"core","maxRssBytes":48234496,"samples":[{'
          '"id":"%s","label":"%s","medianUs":50.0,"samplesUs":[50.0],'
          '"peakRssBytes":48234496,"timedOpsPerSample":1,'
          '"timedSampleInstructions":[600,600,420,420,420,420,420,420,420,'
          '420,420,420,420,420,420],'
          '"timedSampleCycles":[1,1,1,1,1,1,1,1,1,1,1,1,1,1,1]}]}\' '
          '"\$wl" "\$wl" > "\$out"\n',
        );
      Process.runSync('chmod', <String>['+x', runtime.path]);

      Future<List<LayoutSymbol>> fakeSnapshots({
        required String stagedDir,
        required String outDir,
        required LayoutPadSpec pad,
        String? fileStem,
        List<String> defines = const <String>[],
        bool counted = false,
        bool githubPresets = false,
      }) async {
        final List<(String, int)> funcs = <(String, int)>[
          ('_kDartSnapshotText', 128),
          ('LayoutHead.noSuchMethod', 96),
          ('layoutHeadBody', 32 + 4 * pad.head.length),
          ('main', 64),
          ('StringBuffer._addPart', 96),
          ('LayoutPad.toString', 92),
          ('layoutMidBody', 32 + 4 * pad.mid.length),
          ('layoutPad', 144),
          ('layoutTail', 32 + 4 * pad.tail.length),
          ('new LayoutPad', 12),
        ];
        final List<LayoutSymbol> out = <LayoutSymbol>[];
        int addr = 0x4000;
        for (final (String name, int size) in funcs) {
          out.add(LayoutSymbol(addr, name, size));
          addr += size;
        }
        return out;
      }

      final GateSuitesExecutor executor = defaultGateSuitesExecutor(
        aotRuntime: runtime.path,
        nmPath: runtime.path,
        buildSnapshot: fakeSnapshots,
      );
      final GateStager stager = defaultGateStager(
        pubGet: (String _) async => ProcessResult(0, 0, '', ''),
        compileCheck: (String _) async => const ApiSubsetCheckResult(
          passed: true,
          exitCode: 0,
          stdout: '',
          stderr: '',
        ),
      );

      final List<String> allIds = <String>[
        for (final CoreWorkloadSpec w in buildCoreWorkloadSpecs(tiny: true))
          w.id,
      ];
      expect(allIds.toSet(), containsAll(countRuntimeFlags.keys));
      const List<String> expectedListed = <String>[
        'core_incremental_first_edit_only',
      ];
      expect(countRuntimeFlags.keys, expectedListed);

      // 1. Relative GateRunPlan.runDir through _executeGateSuites (non-tiny).
      final String rawTarget = '${tmp.absolute.path}/rel_run';
      final String targetRunDir = Uri.file(rawTarget).toFilePath();
      final Uri cwdUri = Directory.current.absolute.uri;
      final List<String> segs = cwdUri.pathSegments;
      final int depth = segs.where((String s) => s.isNotEmpty).length;
      final String relPrefix = depth == 0
          ? '.'
          : List<String>.filled(depth, '..').join('/');
      final String relRunDir = '$relPrefix$targetRunDir';
      expect(File(relRunDir).isAbsolute, isFalse);

      const ReleaseCompareCliOptions opts = ReleaseCompareCliOptions(
        purpose: LayoutPurpose.release,
        coreOnly: true,
        workloadIds: <String>[
          'core_streaming_50_chunks',
          'core_incremental_first_edit_only',
        ],
      );
      final GateRunPlan plan = GateRunPlan(
        options: opts,
        selected: selectGateWorkloads(options: opts),
        referencePaths: const PackagePairPaths(
          rootOrPackagesDir: '/ref',
          corePackagePath: '/ref/core',
          flutterPackagePath: '/ref/flutter',
        ),
        candidatePaths: const PackagePairPaths(
          rootOrPackagesDir: '/cand',
          corePackagePath: '/cand/core',
          flutterPackagePath: '/cand/flutter',
        ),
        runDir: relRunDir,
        templatePackageDir: tmpl,
        runner: CpuUnitRunner(clock: _SteadyUnitClock(), log: (String _) {}),
        rssLog: RssSampleLog.memory(),
      );
      await executor(plan, await stager(plan));

      final Directory targetDir = Directory(targetRunDir);
      final String canonicalRunDir = targetDir.resolveSymbolicLinksSync();
      expect(
        Directory.current.resolveSymbolicLinksSync(),
        isNot(canonicalRunDir),
      );
      const String heap32 =
          '--new_gen_semi_initial_size=32 --new_gen_semi_max_size=32';
      const String heap512 =
          '--new_gen_semi_initial_size=512 --new_gen_semi_max_size=512';
      final List<String> lines = log.readAsLinesSync();
      expect(lines, hasLength(81 + 324 + 144));
      int warmups = 0;
      int timedStream = 0;
      int timedFirstEdit = 0;
      int countStream = 0;
      int countFirstEdit = 0;
      for (final String line in lines) {
        final List<String> parts = line.split('\t');
        expect(Directory(parts[0]).resolveSymbolicLinksSync(), canonicalRunDir);
        final String args = parts[1];
        if (args.contains('/count/')) {
          if (args.contains('--workload=core_incremental_first_edit_only')) {
            countFirstEdit++;
            expect(
              args,
              matches(
                RegExp(
                  '^${RegExp.escape(heap512)} '
                  '${RegExp.escape(relRunDir)}/[^/]+/count/L\\d+\\.aot '
                  '--workload=core_incremental_first_edit_only '
                  '--out=${RegExp.escape(targetRunDir)}/count_[0-3]\\.json\$',
                ),
              ),
            );
          } else {
            countStream++;
            expect(
              args,
              matches(
                RegExp(
                  '^${RegExp.escape(heap32)} '
                  '${RegExp.escape(relRunDir)}/[^/]+/count/L\\d+\\.aot '
                  '--workload=core_streaming_50_chunks '
                  '--out=${RegExp.escape(targetRunDir)}/count_[0-3]\\.json\$',
                ),
              ),
            );
          }
        } else if (!args.contains('--workload=')) {
          warmups++;
          expect(
            args,
            matches(
              RegExp(
                '^${RegExp.escape(heap32)} '
                '${RegExp.escape(relRunDir)}/[^/]+/L\\d+\\.aot '
                '--tiny '
                '--out=${RegExp.escape(targetRunDir)}/out_[0-3]\\.json\$',
              ),
            ),
          );
        } else if (args.contains(
          '--workload=core_incremental_first_edit_only',
        )) {
          timedFirstEdit++;
          expect(
            args,
            matches(
              RegExp(
                '^${RegExp.escape(heap32)} '
                '${RegExp.escape(relRunDir)}/[^/]+/L\\d+\\.aot '
                '--workload=core_incremental_first_edit_only '
                '--out=${RegExp.escape(targetRunDir)}/out_[0-3]\\.json\$',
              ),
            ),
          );
        } else {
          timedStream++;
          expect(
            args,
            matches(
              RegExp(
                '^${RegExp.escape(heap32)} '
                '${RegExp.escape(relRunDir)}/[^/]+/L\\d+\\.aot '
                '--workload=core_streaming_50_chunks '
                '--out=${RegExp.escape(targetRunDir)}/out_[0-3]\\.json\$',
              ),
            ),
          );
        }
      }
      expect(warmups, 81);
      expect(timedStream, 162);
      expect(timedFirstEdit, 162);
      expect(countStream, 72);
      expect(countFirstEdit, 72);

      // 2. End-to-end CLI -> resolveRunDir -> _executeGateSuites with --tiny
      // and relative --run-dir resolved against --invocation-cwd.
      log.writeAsStringSync('');
      final Directory caller = Directory('${tmp.path}/caller');
      caller.createSync();
      void writeText(String path, String content) {
        File(path).writeAsStringSync(content);
      }

      void writeCheckout(Directory root, String version) {
        final String corePath = '${root.path}/packages/markdown_engine';
        final String flPath = '${root.path}/packages/markdown_engine_flutter';
        Directory('$corePath/lib').createSync(recursive: true);
        Directory(flPath).createSync(recursive: true);
        writeText(
          '$corePath/pubspec.yaml',
          'name: markdown_engine\nversion: $version\n',
        );
        writeText(
          '$corePath/lib/markdown_engine.dart',
          "export 'src/engine.dart' show MarkdownEngine;\n",
        );
        writeText(
          '$flPath/pubspec.yaml',
          'name: markdown_engine_flutter\nversion: $version\n',
        );
      }

      final Directory ref = Directory('${tmp.path}/ref_021');
      final Directory cand = Directory('${tmp.path}/cand_030');
      writeCheckout(ref, '0.2.1');
      writeCheckout(cand, '0.3.0');
      const TreeState clean = (tree: 'clean', headSha: 'sha', clean: true);
      final int exitCode = await runReleaseCompareCli(
        <String>[
          '--repo-root=$repoRoot',
          '--invocation-cwd=${caller.path}',
          '--reference=${ref.path}',
          '--candidate=${cand.path}',
          '--ledger=${tmp.path}/ledger.jsonl',
          '--core-only',
          '--tiny',
          '--workload=core_streaming_50_chunks',
          '--run-dir=rel/tiny_run',
        ],
        cpuClock: _SteadyUnitClock(),
        idlePreflightWindow: Duration.zero,
        environment: <String, String>{'HOME': tmp.path},
        treeStateOf: (String _) => clean,
        hostIsMacOS: true,
        stageSuites: stager,
        executeSuites: executor,
      );
      expect(exitCode, 1); // DIAGNOSTIC (--tiny, --core-only, --workload)
      final String rawCliDir = '${caller.path}/rel/tiny_run';
      final String expectedCliRunDir = Uri.file(rawCliDir).toFilePath();
      final Directory cliDir = Directory(expectedCliRunDir);
      final String canonicalCliRunDir = cliDir.resolveSymbolicLinksSync();
      final List<String> cliLines = log.readAsLinesSync();
      expect(cliLines, hasLength(81 + 162 + 72));
      for (final String line in cliLines) {
        final List<String> parts = line.split('\t');
        expect(
          Directory(parts[0]).resolveSymbolicLinksSync(),
          canonicalCliRunDir,
        );
        expect(parts[1], startsWith('$heap32 $expectedCliRunDir/'));
        expect(parts[1], contains('--tiny'));
      }
    });

    group('steady statistic of the rows countRuntimeFlags lists', () {
      const String listed = 'core_incremental_first_edit_only';
      const String unlisted = 'core_incremental_edit_middle';

      /// 15 samples per run: [high] samples at 1.4x [level], then the rest
      /// at [level], with sample [outlierAt] scaled by [outlier].
      List<double> run(
        int high,
        double level, {
        int outlierAt = -1,
        double outlier = 1.0,
      }) => <double>[
        for (int i = 0; i < 15; i++)
          (i < high ? level * 1.4 : level) * (i == outlierAt ? outlier : 1.0),
      ];

      /// H steps after 8 samples and B after 5, both to 600k per op; H's
      /// sample [outlierAt] is scaled by [outlier].
      Future<Map<String, WorkDelta>> count(
        String workload, {
        int outlierAt = -1,
        double outlier = 1.0,
      }) => measureInstructionDelta(
        aotOf: (String side, int slot) => '$side/L$slot',
        pairs: layoutPairs(LayoutPurpose.card),
        workload: workload,
        run: (String aot, String w) async => _samples(
          aot.startsWith('H/')
              ? run(8, 600000, outlierAt: outlierAt, outlier: outlier)
              : run(5, 600000),
        ),
      );

      CoreWorkRuleDecision decide(Map<String, WorkDelta> work) =>
          decideWorkRule(
            time: <String, PooledStats>{
              'H/R': _time(1.0),
              'H/B': _time(1.0),
              'B/R': _time(1.0),
              "R'/R": _time(1.0),
            },
            work: work,
          );

      test(
        'a run with 8 high and 7 low samples is judged on the 7 low, so a head that steps later than its base reads the same work '
        '(Mutation: take the listed row\'s median over all samples)',
        () async {
          // Mutation: take the listed row's median over all samples.
          expect(steadySampleCount, 7);
          final ({double perOp, double spread, bool stepSeen}) f =
              steadyRunFigure(_samples(run(8, 600000)));
          expect(f.perOp, 600000);
          expect(f.spread, 0.0);
          // The full-sample median would land on the high side of the step.
          expect(_samples(run(8, 600000)).instructionsPerOp, 840000);
          final Map<String, WorkDelta> work = await count(listed);
          expect(work['H/B']!.delta, closeTo(0.0, 1e-12));
          expect(work['H/B']!.steadySpread, 0.0);
          expect(decide(work).verdict, WorkloadVerdict.pass);
          // The all-sample mean beside it still carries the step.
          expect(work['H/B']!.meanDelta, greaterThan(0.05));
        },
      );

      test(
        'an 11% outlier among the last 7 samples voids the row (REVIEW, "work void: steady samples spread over 10%"); 9% does not '
        '(Mutation: drop the steady spread check from the work void)',
        () async {
          // Mutation: drop the steady spread check from the work void.
          final Map<String, WorkDelta> out = await count(
            listed,
            outlierAt: 12,
            outlier: 1.11,
          );
          expect(out['H/B']!.delta, closeTo(0.0, 1e-12));
          expect(out['H/B']!.steadySpread, closeTo(0.11, 1e-9));
          final CoreWorkRuleDecision voided = decide(out);
          expect(voided.workVoid, isTrue);
          expect(voided.verdict, WorkloadVerdict.review);
          expect(voided.labels, <String>[
            'work void: steady samples spread over 10%',
          ]);
          expect(
            decide(await count(listed, outlierAt: 12, outlier: 1.09)).verdict,
            WorkloadVerdict.pass,
          );
        },
      );

      test('the steady figure is the sorted middle of the last 7 distinct, unsorted samples, not their unsorted index 3, minimum or lower neighbour '
          '(Mutation: drop the sort, take the minimum, or take index 2)', () {
        // Mutation: drop the sort, take the minimum, or take index 2.
        const List<double> window = <double>[
          1.05,
          0.97,
          1.02,
          0.95,
          1.00,
          1.03,
          0.98,
        ];
        final ({double perOp, double spread, bool stepSeen}) f =
            steadyRunFigure(
              _samples(<double>[
                for (int i = 0; i < 8; i++) 840000,
                for (final double w in window) 600000 * w,
              ]),
            );
        expect(f.perOp, closeTo(600000, 1e-6));
        expect(f.spread, closeTo(0.05, 1e-9));
        expect(f.stepSeen, isTrue);
      });

      test('a run whose step falls inside the window (4 high and 3 low steady samples) has a steady spread over 10% and voids, and so does a single -11% outlier '
          '(Mutation: drop the abs from the steady spread)', () async {
        // Mutation: drop the abs from the steady spread.
        final ({double perOp, double spread, bool stepSeen}) late =
            steadyRunFigure(_samples(run(12, 600000)));
        expect(late.perOp, closeTo(840000, 1e-6));
        expect(late.spread, closeTo(0.4 / 1.4, 1e-9));
        final Map<String, WorkDelta> low = await count(
          listed,
          outlierAt: 12,
          outlier: 0.89,
        );
        expect(low['H/B']!.steadySpread, closeTo(0.11, 1e-9));
        final CoreWorkRuleDecision d = decide(low);
        expect(d.verdict, WorkloadVerdict.review);
        expect(d.labels, <String>['work void: steady samples spread over 10%']);
      });

      test(
        'a steady outlier on R only, with H flat, voids H/R in a release run '
        '(Mutation: take each pair\'s steady spread from its numerator only)',
        () async {
          // Mutation: take each pair's steady spread from its numerator only.
          final Map<String, WorkDelta> work = await measureInstructionDelta(
            aotOf: (String side, int slot) => '$side/L$slot',
            pairs: layoutPairs(LayoutPurpose.release),
            workload: listed,
            run: (String aot, String w) async => _samples(
              aot.startsWith('R/')
                  ? run(5, 600000, outlierAt: 12, outlier: 1.11)
                  : run(5, 600000),
            ),
          );
          expect(work['H/R']!.steadySpread, closeTo(0.11, 1e-9));
          final CoreWorkRuleDecision d = decideWorkRule(
            time: <String, PooledStats>{'H/R': _time(1.0), "R'/R": _time(1.0)},
            work: work,
          );
          expect(d.verdict, WorkloadVerdict.review);
          expect(d.labels, <String>[
            'work void: steady samples spread over 10%',
          ]);
        },
      );

      test('a run that never steps (all 15 samples high) voids the row: the step was not seen before the window '
          '(Mutation: drop the step guard from the work void)', () async {
        // Mutation: drop the step guard from the work void.
        expect(steadyRunFigure(_samples(run(15, 600000))).stepSeen, isFalse);
        expect(steadyRunFigure(_samples(run(8, 600000))).stepSeen, isTrue);
        final Map<String, WorkDelta> work = await measureInstructionDelta(
          aotOf: (String side, int slot) => '$side/L$slot',
          pairs: layoutPairs(LayoutPurpose.card),
          workload: listed,
          run: (String aot, String w) async =>
              _samples(aot.startsWith('B/') ? run(15, 600000) : run(5, 600000)),
        );
        expect(work['H/B']!.steadySpread, 0.0);
        expect(work['H/B']!.stepMissing, isTrue);
        expect(work["R'/R"]!.stepMissing, isFalse);
        final CoreWorkRuleDecision d = decide(work);
        expect(d.verdict, WorkloadVerdict.review);
        expect(d.labels, <String>[
          'work void: no step before the steady samples',
        ]);
      });

      test('a listed row\'s run with fewer than 7 samples stops a non-tiny run with an error '
          '(Mutation: take the window as sublist(max(0, n - 7)) without the guard)', () async {
        // Mutation: take the window as sublist(max(0, n - 7)) without the
        // guard.
        expect(
          () => steadyRunFigure(_samples(<double>[1, 1, 1, 1, 1, 1])),
          throwsStateError,
        );
        await expectLater(
          measureInstructionDelta(
            aotOf: (String side, int slot) => '$side/L$slot',
            pairs: layoutPairs(LayoutPurpose.release),
            workload: listed,
            run: (String aot, String w) async =>
                _samples(<double>[600000, 600000, 600000]),
          ),
          throwsStateError,
        );
      });

      test(
        'in a tiny run a listed row with fewer than 7 samples takes the full-sample median, and the report says so '
        '(Mutation: ignore the tiny run and take the steady figure)',
        () async {
          // Mutation: ignore the tiny run and take the steady figure.
          final Map<String, WorkDelta> work = await measureInstructionDelta(
            aotOf: (String side, int slot) => '$side/L$slot',
            pairs: layoutPairs(LayoutPurpose.release),
            workload: listed,
            tiny: true,
            run: (String aot, String w) async => _samples(
              aot.startsWith('H/')
                  ? <double>[606000, 606000, 900000]
                  : <double>[600000, 600000, 600000],
            ),
          );
          expect(work['H/R']!.fullSampleFallback, isTrue);
          expect(work['H/R']!.steadySpread, isNull);
          expect(work['H/R']!.delta, closeTo(0.01, 1e-9));
          final CoreWorkRuleDecision d = decideWorkRule(
            time: <String, PooledStats>{'H/R': _time(1.0), "R'/R": _time(1.0)},
            work: work,
          );
          expect(d.workVoid, isFalse);
          final String text = GateRunReport(
            purpose: LayoutPurpose.release,
            hostSummary: 'h',
            core: <CoreLayoutResult>[_row(listed, d)],
          ).formatText(referenceSummary: 'r', candidateSummary: 'c');
          expect(
            text,
            contains(
              'full-sample median (tiny run: fewer than 7 samples, no steady '
              'check)',
            ),
          );
        },
      );

      test('unlisted rows are unaffected: the full-sample median, no steady spread and no spread void '
          '(Mutation: judge every row on its steady samples)', () async {
        // Mutation: judge every row on its steady samples.
        final Map<String, WorkDelta> work = await count(
          unlisted,
          outlierAt: 12,
          outlier: 1.5,
        );
        // H's median of 15 sits on its 8 high samples; B's on its 10 low.
        expect(work['H/B']!.delta, closeTo(0.4, 1e-9));
        expect(work['H/B']!.steadySpread, isNull);
        final CoreWorkRuleDecision d = decide(work);
        expect(d.workVoid, isFalse);
        expect(d.labels, <String>['work (card)']);
      });
    });

    test('a card run whose only signals are base-debt rows is PASS and exits 0; a card BLOCK beside them still exits 1 '
        '(Mutation: count base debt in the row verdict)', () {
      // Mutation: count base debt in the row verdict.
      final List<CoreLayoutResult> debtOnly = <CoreLayoutResult>[
        _row('work_debt', _card(hr: 0.02, br: 0.02)),
        _row('time_debt', _card(hrTime: 1.02, brTime: 1.02)),
        _row('both_debt', _card(hrTime: 1.015, hr: 0.0012, hb: 0.0006)),
        _row('clean', _card()),
      ];
      for (final CoreLayoutResult r in debtOnly.take(3)) {
        expect(r.decision.baseDebt, isNotEmpty, reason: r.id);
      }
      final GateRunReport report = GateRunReport(
        purpose: LayoutPurpose.card,
        hostSummary: 'h',
        core: debtOnly,
      );
      expect(report.verdictLabel, 'PASS');
      expect(report.exitCode, 0);
      expect(report.clean, isTrue);
      final String text = report.formatText(
        referenceSummary: 'r',
        candidateSummary: 'c',
      );
      expect(text, contains('3 rows'));
      expect(text, contains('Overall verdict: PASS (exit 0)'));
      final List<Object?> rows = report.toJson()['core']! as List<Object?>;
      expect((rows.first! as Map<String, Object?>)['baseDebt'], <Object?>[
        <String, Object?>{
          'measure': 'work',
          'cause': 'base',
          'H/R': 0.02,
          'B/R': 0.02,
        },
      ]);
      expect(
        GateRunReport(
          purpose: LayoutPurpose.card,
          hostSummary: 'h',
          core: <CoreLayoutResult>[...debtOnly, _row('own', _card(hb: 0.002))],
        ).exitCode,
        1,
      );
    });

    test('a counter that reads zero instructions never passes: the worker check stops the run, and a non-finite work delta voids the row '
        '(Mutation: accept a zero instruction count, or let a non-finite delta through as same work)', () async {
      // Mutation: accept a zero instruction count, or let a non-finite delta
      // through as same work.
      TimedWork check(TimedWork? w) =>
          checkedTimedWork(w, aotPath: 'R/count/L0.aot', workload: 'w');
      expect(
        () => check(
          const TimedWork(
            opsPerSample: 3000,
            sampleInstructions: <int>[0, 0, 0],
            sampleCycles: <int>[0, 0, 0],
          ),
        ),
        throwsStateError,
      );
      // One sample that read zero stops the run although the median would
      // hide it.
      expect(
        () => check(
          const TimedWork(
            opsPerSample: 3000,
            sampleInstructions: <int>[9000, 0, 9000],
            sampleCycles: <int>[1, 1, 1],
          ),
        ),
        throwsStateError,
      );
      expect(
        () => check(
          const TimedWork(
            opsPerSample: 3000,
            sampleInstructions: <int>[],
            sampleCycles: <int>[],
          ),
        ),
        throwsStateError,
      );
      expect(() => check(null), throwsStateError);
      expect(
        check(
          const TimedWork(
            opsPerSample: 3000,
            sampleInstructions: <int>[9000, 9000, 9000],
            sampleCycles: <int>[1, 1, 1],
          ),
        ).instructionsPerOp,
        3.0,
      );
      // Zero on every side, then zero on H only: the deltas are NaN and
      // -inf, and neither row may pass.
      for (final bool headOnly in <bool>[false, true]) {
        final Map<String, WorkDelta> work = await measureInstructionDelta(
          aotOf: (String side, int slot) => side,
          pairs: layoutPairs(LayoutPurpose.card),
          workload: 'w',
          run: (String aot, String workload) async =>
              _samples(<double>[if (!headOnly || aot == 'H') 0 else 10]),
        );
        expect(work['H/R']!.logDelta.isFinite, isFalse);
        final CoreWorkRuleDecision d = decideWorkRule(
          time: <String, PooledStats>{
            'H/R': _time(1.0),
            'H/B': _time(1.0),
            'B/R': _time(1.0),
            "R'/R": _time(1.0),
          },
          work: work,
        );
        expect(d.verdict, WorkloadVerdict.review, reason: 'headOnly $headOnly');
        expect(d.labels, <String>['work void: a work count is not finite']);
      }
    });

    test('the counted loop is the timed loop with the counter reads around each timed sample and nothing else: the first read right after prepare and right before the stopwatch starts, the second right after it stops '
        '(Mutation: drop prepare?.call() from the counted loop\'s timed samples, move the first read above prepare, or add an op() inside a read)', () {
      // Mutation: drop prepare?.call() from the counted loop's timed
      // samples, move the first read above prepare, or add an op() inside
      // a read.
      String lib(String name) {
        for (final String dir in <String>[
          '${Directory.current.path}/lib',
          '${Directory.current.path}/tool/release_compare/lib',
        ]) {
          final File f = File('$dir/$name');
          if (f.existsSync()) {
            return f.readAsStringSync();
          }
        }
        throw StateError('lib/$name not found');
      }

      final String timed = _functionBody(
        lib('core_workloads.dart'),
        '_runIsolatedCoreSpec',
      );
      String counted = _functionBody(
        lib('counted_workloads.dart'),
        '_runCountedCoreSpec',
      );
      final RegExp read = RegExp(
        r'    if \(kTimedRusage\) \{\n((?:      .*\n)*?)    \}\n',
      );
      expect(
        read.allMatches(counted).map((RegExpMatch m) => m.group(1)).toList(),
        <String>[
          '      _TimedRusage.read();\n'
              '      startInstructions = _TimedRusage.instructions;\n'
              '      startCycles = _TimedRusage.cycles;\n',
          '      _TimedRusage.read();\n'
              '      sampleInstructions.add(_TimedRusage.instructions - '
              'startInstructions);\n'
              '      sampleCycles.add(_TimedRusage.cycles - startCycles);\n',
        ],
      );
      counted = counted.replaceAll(read, '    <READ>\n');
      expect(
        counted,
        contains(
          '    prepare?.call();\n'
          '    <READ>\n'
          '    sw\n'
          '      ..reset()\n'
          '      ..start();\n',
        ),
      );
      expect(counted, contains('    sw.stop();\n    <READ>\n'));
      counted = counted
          .replaceAll('    <READ>\n', '')
          .replaceAll('  int startInstructions = 0;\n', '')
          .replaceAll('  int startCycles = 0;\n', '')
          .replaceAll('  final List<int> sampleInstructions = <int>[];\n', '')
          .replaceAll('  final List<int> sampleCycles = <int>[];\n', '')
          .replaceAll(
            RegExp(
              r'    kTimedRusage\n        \? TimedWork\((?:.|\n)*?: null,\n',
            ),
            '',
          );
      expect(counted, timed);
      expect(
        _functionBody(lib('counted_workloads.dart'), '_roundTiming'),
        _functionBody(lib('core_workloads.dart'), '_roundTiming'),
      );
      expect(
        _functionBody(lib('counted_workloads.dart'), '_medianOfSorted'),
        _functionBody(lib('core_workloads.dart'), '_medianOfSorted'),
      );
    });

    test('work_counts.dart is the sole owner of dartaotruntime launches and '
        '--new_gen_semi_ flags in lib/, and _executeGateSuites wires plan.runDir '
        'to both runners '
        '(Mutation: call Process.run/start/runSync on aotRuntime outside '
        'runCoreWorkerProcess, write --new_gen_semi_ outside pinnedNewGenFlags, '
        'or pass a non-plan.runDir path in _executeGateSuites)', () {
      Directory libDir() {
        for (final String path in <String>[
          '${Directory.current.path}/lib',
          '${Directory.current.path}/tool/release_compare/lib',
        ]) {
          final Directory d = Directory(path);
          if (d.existsSync()) {
            return d;
          }
        }
        throw StateError('tool/release_compare/lib not found');
      }

      final Directory lib = libDir();
      final Iterable<File> entries = lib
          .listSync(recursive: true)
          .whereType<File>();
      final Map<String, String> libs = <String, String>{
        for (final File f in entries)
          if (f.path.endsWith('.dart'))
            f.path.substring(lib.path.length + 1): f.readAsStringSync(),
      };

      // 1. Catches mutation: spawning Process.run/start/runSync on aotRuntime
      // (or 'dartaotruntime') anywhere in lib/ outside runCoreWorkerProcess,
      // or dropping workingDirectory: dir from runCoreWorkerProcess.
      const Set<String> nonAotExecutables = <String>{
        "'dart'",
        "'flutter'",
        "'git'",
        "'ps'",
        "'sysctl'",
        "'uname'",
        'nm',
      };
      final RegExp procCall = RegExp(
        r'Process\.(?:run|start|runSync)\(\s*([^\s,]+)',
      );
      final List<String> aotLaunches = <String>[
        for (final MapEntry<String, String> e in libs.entries)
          for (final RegExpMatch m in procCall.allMatches(e.value))
            if (!nonAotExecutables.contains(m.group(1)))
              '${e.key}:${m.group(1)}',
      ];
      expect(aotLaunches, const <String>['work_counts.dart:aotRuntime']);
      final String workCountsSource = libs['work_counts.dart']!;
      final String launcherBody = _functionBody(
        workCountsSource,
        'runCoreWorkerProcess',
      );
      expect(
        launcherBody,
        contains(
          'Process.run(\n'
          '    aotRuntime,\n'
          '    args,\n'
          '    workingDirectory: dir,\n'
          '  )',
        ),
      );
      final String withoutLauncher = workCountsSource.replaceFirst(
        launcherBody,
        '',
      );
      expect(procCall.allMatches(withoutLauncher), isEmpty);

      // 2. Catches mutation: writing a --new_gen_semi_* flag literal anywhere
      // in lib/ outside pinnedNewGenFlags in work_counts.dart.
      final List<String> flagFiles = <String>[
        for (final MapEntry<String, String> e in libs.entries)
          if (e.value.contains('--new_gen_semi_')) e.key,
      ];
      expect(flagFiles, const <String>['work_counts.dart']);
      final String flagBuilderBody = _functionBody(
        workCountsSource,
        'pinnedNewGenFlags',
      );
      final String withoutFlags = workCountsSource.replaceFirst(
        flagBuilderBody,
        '',
      );
      expect(withoutFlags.contains('--new_gen_semi_'), isFalse);

      // 3. Catches mutation: bypassing processCountedWorkerRunner or
      // processLayoutWorkerInvoker in _executeGateSuites, or passing a
      // directory other than plan.runDir to either runner.
      String oneLine(String source) => source.replaceAll(RegExp(r'\s+'), ' ');
      final String suitesBody = oneLine(
        _functionBody(libs['driver.dart']!, '_executeGateSuites'),
      );
      expect(
        suitesBody,
        contains(
          oneLine(
            'processCountedWorkerRunner(\n'
            '      aotRuntime: aotRuntime!,\n'
            '      runDir: plan.runDir,\n'
            '      extraArgs: <String>[if (options.tiny) \'--tiny\'],\n'
            '    )',
          ),
        ),
      );
      expect(
        suitesBody,
        contains(
          oneLine(
            'invoke: processLayoutWorkerInvoker(\n'
            '        aotRuntime: aotRuntime,\n'
            '        runDir: plan.runDir,\n'
            '        aotPathOf: (String side, int slot) => '
            'summary.side(side).aotPath(slot),\n'
            '        tiny: options.tiny,\n'
            '      ),',
          ),
        ),
      );
    });
  });

  group('Identity guard', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('rc_guard_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('T-g: the identity guard refuses a timed .nm that differs from its reference '
        '(Mutation: skip the .nm comparison)', () {
      // Mutation: skip the .nm comparison.
      final String run = '${tmp.path}/run';
      _writeNm('$run/R', 'r');
      _writeNm('${tmp.path}/calibration/R', 'r');
      File('$run/R/L17.nm').writeAsStringSync('text-r-17 moved\n');
      expect(
        () => checkIdentityGuard(
          purpose: LayoutPurpose.release,
          runDir: run,
          references: <String, String>{'R': '${tmp.path}/calibration/R'},
        ),
        throwsA(
          isA<LayoutBuildError>().having(
            (LayoutBuildError e) => e.message,
            'message',
            contains('R L17'),
          ),
        ),
      );
      File('$run/R/L17.nm').writeAsStringSync('text-r-17\n');
      expect(
        checkIdentityGuard(
          purpose: LayoutPurpose.release,
          runDir: run,
          references: <String, String>{'R': '${tmp.path}/calibration/R'},
        ),
        <String, String?>{
          'R': '${tmp.path}/calibration/R',
          'H': null,
          "R'": null,
        },
      );
    });

    test('a card R\' that differs from calibration\'s R\' is accepted when it matches its card-run reference '
        '(Mutation: check every side against R\'s reference)', () {
      // Mutation: check every side against R's reference.
      final String run = '${tmp.path}/run';
      final String calibration = '${tmp.path}/calibration-e';
      final String cardRun = '${tmp.path}/card-run';
      _writeNm('$run/R', 'r');
      _writeNm("$run/R'", 'card-aa');
      _writeNm('$run/B', 'base');
      _writeNm('$run/H', 'head');
      _writeNm('$calibration/R', 'r');
      _writeNm("$calibration/R'", 'calibration-aa');
      _writeNm("$cardRun/R'", 'card-aa');
      _writeNm('$cardRun/B', 'base');
      final Map<String, String?> guard = checkIdentityGuard(
        purpose: LayoutPurpose.card,
        runDir: run,
        references: <String, String>{
          'R': '$calibration/R',
          "R'": "$cardRun/R'",
          'B': '$cardRun/B',
        },
      );
      expect(guard['R'], '$calibration/R');
      expect(guard["R'"], "$cardRun/R'");
      expect(guard['B'], '$cardRun/B');
      expect(guard['H'], isNull);
      // Against calibration's R′ the same build is refused.
      expect(
        () => checkIdentityGuard(
          purpose: LayoutPurpose.card,
          runDir: run,
          references: <String, String>{"R'": "$calibration/R'"},
        ),
        throwsA(isA<LayoutBuildError>()),
      );
    });

    test('the guard refuses a missing reference file and a side the purpose does not have '
        '(Mutation: treat a missing reference as a match, or ignore an unknown side)', () {
      // Mutation: treat a missing reference as a match, or ignore an unknown
      // side.
      final String run = '${tmp.path}/run';
      _writeNm('$run/R', 'r');
      _writeNm('${tmp.path}/short', 'r', 10);
      expect(
        () => checkIdentityGuard(
          purpose: LayoutPurpose.release,
          runDir: run,
          references: <String, String>{'R': '${tmp.path}/short'},
        ),
        throwsA(isA<LayoutBuildError>()),
      );
      expect(
        () => checkIdentityGuard(
          purpose: LayoutPurpose.release,
          runDir: run,
          references: <String, String>{'B': '${tmp.path}/short'},
        ),
        throwsA(isA<LayoutBuildError>()),
      );
    });
  });

  group('Work rule simulation', () {
    test('the 1.03 time line keeps the family-wise null rate of a release run crossing it at or below 2% for Gaussian and tailed layouts at SD 0.8-2.11%, and catches +4% at SD 2.11% at least 95% of the time '
        '(Mutation: put the time line at 1.010)', () {
      // Mutation: put the time line at 1.010.
      const int runs = 20000;
      final int family = buildCoreWorkloadSpecs(tiny: true).length;
      final math.Random rng = math.Random(20261130);
      double blockRate(
        double sd, {
        double shift = 0.0,
        double tailRate = 0.0,
        double tailLog = 0.0,
      }) {
        int blocks = 0;
        for (int run = 0; run < runs; run++) {
          final List<double> hr = <double>[];
          void layout() => hr.add(
            shift +
                sd * _normal(rng) +
                (rng.nextDouble() < tailRate ? tailLog : 0.0),
          );
          for (int i = 0; i < baseLayoutCount; i++) {
            layout();
          }
          if (needsLayoutExtension(headVsRef: poolLayoutValues(hr))) {
            for (int i = baseLayoutCount; i < extendedLayoutCount; i++) {
              layout();
            }
          }
          final CoreWorkRuleDecision d = decideWorkRule(
            time: <String, PooledStats>{
              'H/R': poolLayoutValues(hr),
              "R'/R": poolLayoutValues(List<double>.filled(hr.length, 0.0)),
            },
            work: <String, WorkDelta>{'H/R': _work(0), "R'/R": _work(0)},
          );
          if (d.timeOverReference) {
            blocks++;
          }
        }
        return blocks / runs;
      }

      final List<String> breaches = <String>[];
      for (final double sd in const <double>[0.008, 0.014, 0.0175, 0.0211]) {
        for (final (String, double, double) tail in <(String, double, double)>[
          ('Gaussian', 0.0, 0.0),
          ('one-sided +10% at 2%', 0.02, math.log(1.10)),
          ('one-sided +26% at 1.4%', 0.014, math.log(1.26)),
        ]) {
          final double rate = blockRate(
            sd,
            tailRate: tail.$2,
            tailLog: tail.$3,
          );
          final double familyWise = 1 - math.pow(1 - rate, family).toDouble();
          if (familyWise > 0.02) {
            breaches.add('${tail.$1} at SD $sd: $familyWise');
          }
        }
      }
      expect(breaches, isEmpty);
      expect(
        blockRate(0.0211, shift: math.log(1.04)),
        greaterThanOrEqualTo(0.95),
      );
    });
  });
}
