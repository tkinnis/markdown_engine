import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

const String _coreId = 'core_guide_550kb_parse_html_gfm';
const String _coreTimeId = 'core_html_heavy_parse_html_default';
const String _flutterId = 'flutter_html_heavy_view_first_build';
const String _card = 'w2';
const AcceptedRun _releaseRun = AcceptedRun(LayoutPurpose.release);
const AcceptedRun _cardRun = AcceptedRun(LayoutPurpose.card, card: _card);

final class _SteadyFlutterClock implements CpuClock {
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

PooledStats _time(double ratio, [double d = 0.002]) =>
    poolLayoutValues(<double>[
      for (int i = 0; i < 25; i++)
        math.log(ratio) + (i == 24 ? 0.0 : (i.isOdd ? d : -d)),
    ]);

WorkDelta _work(double fraction) {
  final double log = math.log(1.0 + fraction);
  return WorkDelta(
    logDelta: log,
    perLayout: List<double>.filled(workCountSlots, log),
  );
}

CoreWorkRuleDecision _releaseWorkDecision(
  double hrWork, {
  double hrTime = 1.0,
  AcceptedAllowance? acceptedWork,
  AcceptedAllowance? acceptedTime,
}) => decideWorkRule(
  time: <String, PooledStats>{'H/R': _time(hrTime), "R'/R": _time(1.0)},
  work: <String, WorkDelta>{'H/R': _work(hrWork), "R'/R": _work(0.0)},
  acceptedWork: acceptedWork,
  acceptedTime: acceptedTime,
);

CoreWorkRuleDecision _cardWorkDecision({
  required double brWork,
  required double hbWork,
  double? hrWork,
  double hrTime = 1.0,
  double hbTime = 1.0,
  double brTime = 1.0,
  AcceptedAllowance? acceptedWork,
  AcceptedAllowance? acceptedTime,
}) => decideWorkRule(
  time: <String, PooledStats>{
    'H/R': _time(hrTime),
    'H/B': _time(hbTime),
    'B/R': _time(brTime),
    "R'/R": _time(1.0),
  },
  work: <String, WorkDelta>{
    'H/R': _work(hrWork ?? (brWork + hbWork)),
    'H/B': _work(hbWork),
    'B/R': _work(brWork),
    "R'/R": _work(0.0),
  },
  acceptedWork: acceptedWork,
  acceptedTime: acceptedTime,
);

CoreLayoutResult _coreRow(String id, CoreWorkRuleDecision decision) =>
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

GateRunReport _coreReport(
  LayoutPurpose purpose,
  CoreWorkRuleDecision decision, {
  String id = _coreId,
}) => GateRunReport(
  purpose: purpose,
  hostSummary: 'Test Host',
  core: <CoreLayoutResult>[_coreRow(id, decision)],
);

WorkloadComparisonResult _evaluateFlutter(
  double ratio, {
  String id = _flutterId,
  AcceptedAllowance? acceptedTime,
}) => evaluateWorkloadVerdict(
  suite: 'flutter',
  id: id,
  label: id,
  referenceRoundMedians: List<double>.filled(10, 100.0),
  candidateRoundMedians: List<double>.filled(10, 100.0 * ratio),
  acceptedTime: acceptedTime,
);

GateRunReport _flutterReport(
  LayoutPurpose purpose,
  WorkloadComparisonResult workload,
) => GateRunReport(
  purpose: purpose,
  hostSummary: 'Test Host',
  flutter: ReleaseGateReport(
    rounds: 10,
    workloads: <WorkloadComparisonResult>[workload],
    rssChecks: const <RssComparisonResult>[],
  ),
);

WorkerRoundPayload _flutterPayload(String id, double medianUs) =>
    WorkerRoundPayload(
      suite: 'flutter',
      maxRssBytes: 100 * 1024 * 1024,
      samples: <WorkloadRoundSample>[
        WorkloadRoundSample(
          id: id,
          label: id,
          medianUs: medianUs,
          samplesUs: <double>[medianUs],
          peakRssBytes: 100 * 1024 * 1024,
        ),
      ],
    );

void main() {
  group('Accepted rows in the release gate', () {
    const List<AcceptedRow> singleWorkTable = <AcceptedRow>[
      AcceptedRow(
        workload: _coreId,
        scope: AcceptedScope.release(),
        measure: AcceptedMeasure.work,
        allowance: 0.0008,
        decision: 'test decision',
        cause: 'test cause',
      ),
      AcceptedRow(
        workload: _coreId,
        scope: AcceptedScope.card(_card),
        measure: AcceptedMeasure.work,
        allowance: 0.0008,
        decision: 'test decision',
        cause: 'test cause',
      ),
    ];

    test('1. release run with a work entry: H/R +0.12% is LISTED with '
        '"listed: accepted (test decision)" and exit 4, +0.19% is BLOCK with '
        'exit 1, and +0.05% is PASS with exit 0 '
        '(Mutation: list every row that has an entry)', () {
      final AcceptedAllowance allowance = acceptedAllowanceOf(
        _coreId,
        AcceptedMeasure.work,
        run: _releaseRun,
        table: singleWorkTable,
      )!;

      final CoreWorkRuleDecision listed = _releaseWorkDecision(
        0.0012,
        acceptedWork: allowance,
      );
      expect(listed.verdict, WorkloadVerdict.listed);
      expect(listed.acceptedLabel, 'listed: accepted (test decision)');
      expect(listed.acceptedCauses, <String>['test cause']);
      expect(listed.labels, <String>['listed: accepted (test decision)']);
      final GateRunReport listedReport = _coreReport(
        LayoutPurpose.release,
        listed,
      );
      expect(listedReport.exitCode, 4);
      final String text = listedReport.formatText(
        referenceSummary: 'r',
        candidateSummary: 'c',
      );
      expect(text, contains('LISTED: listed: accepted (test decision)'));
      expect(
        text,
        contains(
          'listed: accepted (test decision): work H/R +0.120% (test cause)',
        ),
      );
      final Map<String, Object?> rowJson =
          (listedReport.toJson()['core']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(rowJson['acceptedLabel'], 'listed: accepted (test decision)');
      expect(rowJson['acceptedCauses'], <String>['test cause']);

      final CoreWorkRuleDecision blocked = _releaseWorkDecision(
        0.0019,
        acceptedWork: allowance,
      );
      expect(blocked.verdict, WorkloadVerdict.block);
      expect(blocked.acceptedLabel, isNull);
      expect(blocked.labels, <String>['work']);
      expect(_coreReport(LayoutPurpose.release, blocked).exitCode, 1);

      final CoreWorkRuleDecision passed = _releaseWorkDecision(
        0.0005,
        acceptedWork: allowance,
      );
      expect(passed.verdict, WorkloadVerdict.pass);
      expect(passed.acceptedLabel, isNull);
      expect(passed.labels, isEmpty);
      expect(_coreReport(LayoutPurpose.release, passed).exitCode, 0);
    });

    test("2. card run judges the card's own H/B work against workLine + "
        'allowance whatever B/R is: B/R 0.0% or +0.08% with H/B +0.12% is '
        'LISTED, H/B +0.18% is BLOCK, and H/B +0.03% is PASS without base debt '
        '(Mutation: deduct a positive B/R from the allowance)', () {
      final AcceptedAllowance allowance = acceptedAllowanceOf(
        _coreId,
        AcceptedMeasure.work,
        run: _cardRun,
        table: singleWorkTable,
      )!;

      final CoreWorkRuleDecision addsCost = _cardWorkDecision(
        brWork: 0.0,
        hbWork: 0.0012,
        acceptedWork: allowance,
      );
      expect(addsCost.verdict, WorkloadVerdict.listed);
      expect(addsCost.acceptedLabel, 'listed: accepted (test decision)');
      expect(addsCost.labels, <String>['listed: accepted (test decision)']);
      expect(addsCost.baseDebt, isEmpty);
      final GateRunReport addsReport = _coreReport(
        LayoutPurpose.card,
        addsCost,
      );
      expect(addsReport.exitCode, 4);
      expect(
        addsReport.formatText(referenceSummary: 'r', candidateSummary: 'c'),
        contains(
          'listed: accepted (test decision): work H/B +0.120% (test cause)',
        ),
      );

      final CoreWorkRuleDecision baseOverRef = _cardWorkDecision(
        brWork: 0.0008,
        hbWork: 0.0012,
        acceptedWork: allowance,
      );
      expect(baseOverRef.verdict, WorkloadVerdict.listed);
      expect(baseOverRef.acceptedLabel, 'listed: accepted (test decision)');
      expect(_coreReport(LayoutPurpose.card, baseOverRef).exitCode, 4);

      final CoreWorkRuleDecision overAllowance = _cardWorkDecision(
        brWork: 0.0,
        hbWork: 0.0018,
        acceptedWork: allowance,
      );
      expect(overAllowance.verdict, WorkloadVerdict.block);
      expect(overAllowance.workCause, 'card');
      expect(overAllowance.acceptedLabel, isNull);
      expect(overAllowance.labels, <String>['work (card)']);
      expect(_coreReport(LayoutPurpose.card, overAllowance).exitCode, 1);

      final CoreWorkRuleDecision underLine = _cardWorkDecision(
        brWork: 0.0008,
        hbWork: 0.0003,
        acceptedWork: allowance,
      );
      expect(underLine.verdict, WorkloadVerdict.pass);
      expect(underLine.acceptedLabel, isNull);
      expect(underLine.labels, isEmpty);
      expect(underLine.baseDebt, isEmpty);
      expect(_coreReport(LayoutPurpose.card, underLine).exitCode, 0);
    });

    test(
      '3. two work entries on one row sum their allowances (0.0005 + 0.0003): '
      'release line is workLine + 0.0008, and card run with B/R +0.05% lists '
      'H/B +0.17% and blocks H/B +0.18% '
      '(Mutation: use only the newest entry\'s allowance in the release run)',
      () {
        const List<AcceptedRow> twoEntries = <AcceptedRow>[
          AcceptedRow(
            workload: _coreId,
            scope: AcceptedScope.release(),
            measure: AcceptedMeasure.work,
            allowance: 0.0005,
            decision: 'test decision 1',
            cause: 'test cause 1',
          ),
          AcceptedRow(
            workload: _coreId,
            scope: AcceptedScope.release(),
            measure: AcceptedMeasure.work,
            allowance: 0.0003,
            decision: 'test decision 2',
            cause: 'test cause 2',
          ),
        ];
        final AcceptedAllowance sum = acceptedAllowanceOf(
          _coreId,
          AcceptedMeasure.work,
          run: _releaseRun,
          table: twoEntries,
        )!;
        expect(sum.allowance, closeTo(0.0008, 1e-12));
        expect(
          sum.label,
          'listed: accepted (test decision 1, test decision 2)',
        );

        final CoreWorkRuleDecision releaseWithinSum = _releaseWorkDecision(
          0.0015,
          acceptedWork: sum,
        );
        expect(releaseWithinSum.verdict, WorkloadVerdict.listed);
        expect(releaseWithinSum.labels, <String>[
          'listed: accepted (test decision 1, test decision 2)',
        ]);
        expect(
          _coreReport(LayoutPurpose.release, releaseWithinSum).exitCode,
          4,
        );

        final CoreWorkRuleDecision releaseAtSum = _releaseWorkDecision(
          0.0018,
          acceptedWork: sum,
        );
        expect(releaseAtSum.verdict, WorkloadVerdict.block);
        expect(_coreReport(LayoutPurpose.release, releaseAtSum).exitCode, 1);

        final CoreWorkRuleDecision cardListed = _cardWorkDecision(
          brWork: 0.0005,
          hbWork: 0.0017,
          acceptedWork: sum,
        );
        expect(cardListed.verdict, WorkloadVerdict.listed);
        expect(cardListed.labels, <String>[
          'listed: accepted (test decision 1, test decision 2)',
        ]);
        expect(_coreReport(LayoutPurpose.card, cardListed).exitCode, 4);

        final CoreWorkRuleDecision cardBlocked = _cardWorkDecision(
          brWork: 0.0005,
          hbWork: 0.0018,
          acceptedWork: sum,
        );
        expect(cardBlocked.verdict, WorkloadVerdict.block);
        expect(cardBlocked.labels, <String>['work (card)']);
        expect(_coreReport(LayoutPurpose.card, cardBlocked).exitCode, 1);
      },
    );

    test(
      '4. time entry on a Flutter row at 1.043: release H/R 1.035 is LISTED as '
      'accepted and 1.05 is BLOCK, while card H/B 1.035 stays BLOCK '
      '(Mutation: apply the accepted ratio on H/B)',
      () {
        const List<AcceptedRow> flutterTable = <AcceptedRow>[
          AcceptedRow(
            workload: _flutterId,
            scope: AcceptedScope.release(),
            measure: AcceptedMeasure.time,
            allowance: 1.043,
            decision: 'test decision',
            cause: 'test cause',
          ),
        ];
        final AcceptedAllowance accepted = acceptedAllowanceOf(
          _flutterId,
          AcceptedMeasure.time,
          run: _releaseRun,
          table: flutterTable,
        )!;

        expect(
          classifyFlutterVerdict(
            estimate: 1.035,
            acceptedRatio: accepted.allowance,
          ),
          WorkloadVerdict.listed,
        );
        expect(
          classifyFlutterVerdict(
            estimate: 1.05,
            acceptedRatio: accepted.allowance,
          ),
          WorkloadVerdict.block,
        );

        final WorkloadComparisonResult releaseListed = _evaluateFlutter(
          1.035,
          acceptedTime: accepted,
        );
        expect(releaseListed.verdict, WorkloadVerdict.listed);
        expect(releaseListed.acceptedLabel, 'listed: accepted (test decision)');
        final GateRunReport releaseListedReport = _flutterReport(
          LayoutPurpose.release,
          releaseListed,
        );
        expect(releaseListedReport.exitCode, 4);
        final String tableText = releaseListedReport.formatText(
          referenceSummary: 'r',
          candidateSummary: 'c',
        );
        expect(
          tableText,
          contains('LISTED (listed: accepted (test decision))'),
        );
        expect(
          tableText,
          contains('listed: accepted (test decision): test cause'),
        );
        final Map<String, Object?> flutterJson =
            releaseListedReport.toJson()['flutter']! as Map<String, Object?>;
        final Map<String, Object?> workloadJson =
            (flutterJson['workloads']! as List<Object?>).single!
                as Map<String, Object?>;
        expect(
          workloadJson['acceptedLabel'],
          'listed: accepted (test decision)',
        );
        expect(workloadJson['acceptedCauses'], <String>['test cause']);

        final WorkloadComparisonResult releaseBlocked = _evaluateFlutter(
          1.05,
          acceptedTime: accepted,
        );
        expect(releaseBlocked.verdict, WorkloadVerdict.block);
        expect(releaseBlocked.acceptedLabel, isNull);
        expect(
          _flutterReport(LayoutPurpose.release, releaseBlocked).exitCode,
          1,
        );

        final WorkloadComparisonResult cardBlocked = _evaluateFlutter(
          1.035,
          acceptedTime: acceptedAllowanceOf(
            _flutterId,
            AcceptedMeasure.time,
            run: _cardRun,
            table: flutterTable,
          ),
        );
        expect(cardBlocked.verdict, WorkloadVerdict.block);
        expect(cardBlocked.acceptedLabel, isNull);
        expect(_flutterReport(LayoutPurpose.card, cardBlocked).exitCode, 1);
      },
    );

    test('5. a row without an entry keeps the standard verdict across every '
        'release and card input above '
        '(Mutation: default the allowance to a non-zero value)', () {
      expect(
        acceptedAllowanceOf(
          _coreId,
          AcceptedMeasure.work,
          run: _releaseRun,
          table: const <AcceptedRow>[],
        ),
        isNull,
      );
      expect(
        acceptedAllowanceOf(
          _flutterId,
          AcceptedMeasure.time,
          run: _releaseRun,
          table: const <AcceptedRow>[],
        ),
        isNull,
      );

      for (final (double hrWork, WorkloadVerdict expected, int exitCode)
          in <(double, WorkloadVerdict, int)>[
            (0.0012, WorkloadVerdict.block, 1),
            (0.0019, WorkloadVerdict.block, 1),
            (0.0005, WorkloadVerdict.pass, 0),
            (0.0015, WorkloadVerdict.block, 1),
          ]) {
        final CoreWorkRuleDecision d = _releaseWorkDecision(hrWork);
        expect(d.verdict, expected, reason: 'release hrWork=$hrWork');
        expect(d.acceptedLabel, isNull, reason: 'release hrWork=$hrWork');
        expect(
          _coreReport(LayoutPurpose.release, d).exitCode,
          exitCode,
          reason: 'release hrWork=$hrWork',
        );
      }

      for (final (
            double brWork,
            double hbWork,
            WorkloadVerdict expected,
            int exitCode,
          )
          in <(double, double, WorkloadVerdict, int)>[
            (0.0, 0.0012, WorkloadVerdict.block, 1),
            (0.0008, 0.0012, WorkloadVerdict.block, 1),
            (0.0, 0.0018, WorkloadVerdict.block, 1),
            (0.0008, 0.0003, WorkloadVerdict.pass, 0),
            (0.0005, 0.0017, WorkloadVerdict.block, 1),
            (0.0005, 0.0018, WorkloadVerdict.block, 1),
          ]) {
        final CoreWorkRuleDecision d = _cardWorkDecision(
          brWork: brWork,
          hbWork: hbWork,
        );
        expect(
          d.verdict,
          expected,
          reason: 'card brWork=$brWork hbWork=$hbWork',
        );
        expect(
          d.acceptedLabel,
          isNull,
          reason: 'card brWork=$brWork hbWork=$hbWork',
        );
        expect(
          _coreReport(LayoutPurpose.card, d).exitCode,
          exitCode,
          reason: 'card brWork=$brWork hbWork=$hbWork',
        );
      }

      for (final double ratio in const <double>[1.035, 1.05]) {
        final WorkloadComparisonResult w = _evaluateFlutter(ratio);
        expect(w.verdict, WorkloadVerdict.block, reason: 'ratio=$ratio');
        expect(w.acceptedLabel, isNull, reason: 'ratio=$ratio');
        expect(
          _flutterReport(LayoutPurpose.release, w).exitCode,
          1,
          reason: 'ratio=$ratio',
        );
      }
    });

    test(
      'the shipped table holds the card w1 mid-edit entries, one card w2 work '
      'entry per row the wave-2 card run blocked on, one card w4 work entry '
      'per row the wave-4 card run blocked on and five release work '
      'entries, each applying to its own scope only '
      '(Mutation: drop an entry, or change its scope, allowance, measure or '
      'decision)',
      () {
        const List<(String, String, double, String)> expected =
            <(String, String, double, String)>[
              (
                'card w1',
                'core_div_paragraphs_mid_edit_github',
                0.0029,
                'owner: mid-edit median on a collection sample',
              ),
              (
                'card w1',
                'core_div_paragraphs_mid_edit_github_comment',
                0.0029,
                'owner: mid-edit median on a collection sample',
              ),
              (
                'card w2',
                'core_small_parse_html_default',
                0.0062,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_small_parse_html_gfm',
                0.0027,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_small_parse_html_extended',
                0.0058,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_medium_parse_html_default',
                0.0117,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_medium_parse_html_commonmark',
                0.0024,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_medium_parse_html_gfm',
                0.0124,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_medium_parse_html_extended',
                0.0118,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_html_heavy_parse_html_default',
                0.0111,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_html_heavy_parse_html_gfm',
                0.0048,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_html_heavy_parse_html_extended',
                0.0078,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_5000_lines_parse_html_default',
                0.0124,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_5000_lines_parse_html_gfm',
                0.0116,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_5000_lines_parse_html_extended',
                0.0123,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_guide_550kb_parse_html_default',
                0.0129,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_guide_550kb_parse_html_gfm',
                0.0331,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_guide_550kb_parse_html_extended',
                0.0022,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_incremental_edit_middle',
                0.0011,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_incremental_edit_end',
                0.0011,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_incremental_linkdefs_prefix',
                0.0011,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_incremental_footnote_reparse_edit',
                0.0175,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_streaming_50_chunks',
                0.0160,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_incremental_first_edit_only',
                0.0030,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_streamed_then_edited',
                0.0137,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_html_heavy_parse_html_github',
                0.0839,
                'owner: HTML5 tree builder cost',
              ),
              (
                'card w2',
                'core_html_heavy_parse_html_github_comment',
                0.0875,
                'owner: HTML5 tree builder cost',
              ),
              (
                'card w2',
                'core_showcase_parse_html_github',
                0.0778,
                'owner: HTML5 tree builder cost',
              ),
              (
                'card w2',
                'core_showcase_parse_html_github_comment',
                0.0838,
                'owner: HTML5 tree builder cost',
              ),
              (
                'card w2',
                'core_5000_lines_parse_html_github',
                0.0121,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_5000_lines_parse_html_github_comment',
                0.0125,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_stray_bold_stream_200_chunks_github',
                0.0197,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w2',
                'core_stray_bold_stream_200_chunks_github_comment',
                0.0199,
                'owner: exact source positions and recorded runs',
              ),
              (
                'card w4',
                'core_html_heavy_parse_html_default',
                0.0017,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_html_heavy_parse_html_extended',
                0.0012,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_5000_lines_parse_html_default',
                0.0013,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_5000_lines_parse_html_gfm',
                0.0017,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_5000_lines_parse_html_extended',
                0.0018,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_guide_550kb_parse_html_default',
                0.0208,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_guide_550kb_parse_html_extended',
                0.0040,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_incremental_edit_top',
                0.0021,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_incremental_edit_middle',
                0.0013,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_incremental_linkdefs_suffix_paragraph',
                0.0015,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_incremental_linkdefs_suffix_blocks',
                0.0018,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_streaming_50_chunks',
                0.0030,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_incremental_first_edit_only',
                0.0027,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_streamed_then_edited',
                0.0069,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_showcase_parse_html_github',
                0.0018,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_showcase_parse_html_github_comment',
                0.0016,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_5000_lines_parse_html_github',
                0.0012,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_5000_lines_parse_html_github_comment',
                0.0014,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_stray_bold_stream_200_chunks_github',
                0.0021,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_stray_bold_stream_200_chunks_github_comment',
                0.0014,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_div_paragraphs_mid_edit_github',
                0.0052,
                'owner: residual cost after the fix round',
              ),
              (
                'card w4',
                'core_div_paragraphs_mid_edit_github_comment',
                0.0051,
                'owner: residual cost after the fix round',
              ),
              (
                'release',
                'core_5000_lines_parse_html_default',
                0.0151,
                'owner: wave-2 cost over 0.2.1 accepted',
              ),
              (
                'release',
                'core_5000_lines_parse_html_gfm',
                0.0164,
                'owner: wave-2 cost over 0.2.1 accepted',
              ),
              (
                'release',
                'core_5000_lines_parse_html_extended',
                0.0193,
                'owner: wave-2 cost over 0.2.1 accepted',
              ),
              (
                'release',
                'core_medium_parse_html_commonmark',
                0.0057,
                'owner: wave-2 cost over 0.2.1 accepted',
              ),
              (
                'release',
                'core_guide_550kb_parse_html_gfm',
                0.0118,
                'owner: wave-2 cost over 0.2.1 accepted',
              ),
            ];
        expect(<(String, String, double, String)>[
          for (final AcceptedRow row in acceptedRows)
            (row.scope.toString(), row.workload, row.allowance, row.decision),
        ], expected);
        expect(
          acceptedRows.every(
            (AcceptedRow row) => row.measure == AcceptedMeasure.work,
          ),
          isTrue,
        );

        const Map<String, AcceptedRun> runs = <String, AcceptedRun>{
          'card w1': AcceptedRun(LayoutPurpose.card, card: 'w1'),
          'card w2': AcceptedRun(LayoutPurpose.card, card: 'w2'),
          'release': AcceptedRun(LayoutPurpose.release),
        };
        const List<AcceptedRun> otherRuns = <AcceptedRun>[
          AcceptedRun(LayoutPurpose.card, card: 'w3'),
          AcceptedRun(LayoutPurpose.calibration),
        ];
        for (final (String scope, String id, double allowance, String _)
            in expected) {
          for (final MapEntry<String, AcceptedRun> run in runs.entries) {
            final AcceptedAllowance? work = acceptedAllowanceOf(
              id,
              AcceptedMeasure.work,
              run: run.value,
            );
            if (run.key == scope) {
              expect(work?.allowance, allowance, reason: '$scope $id');
            } else {
              expect(
                expected.any(
                  ((String, String, double, String) e) =>
                      e.$1 == run.key && e.$2 == id,
                ),
                work != null,
                reason: '${run.key} $id',
              );
            }
            expect(
              acceptedAllowanceOf(id, AcceptedMeasure.time, run: run.value),
              isNull,
              reason: '${run.key} $id',
            );
          }
          for (final AcceptedRun run in otherRuns) {
            expect(
              acceptedAllowanceOf(id, AcceptedMeasure.work, run: run),
              isNull,
              reason: '${run.purpose.name} ${run.card} $id',
            );
          }
        }
      },
    );

    test(
      '6. checkAcceptedRows reports one message per broken entry and accepts '
      'the shipped acceptedRows table, a work entry on a GitHub-preset row '
      'and no time entry on one '
      '(Mutation: skip a validation rule in checkAcceptedRows, or check the '
      'table against the core rows alone)',
      () {
        final Set<String> coreIds = <String>{
          for (final CoreWorkloadSpec s in buildCoreWorkloadSpecs(tiny: true))
            s.id,
        };
        final Set<String> flutterIds = <String>{
          for (final FlutterWorkloadDescriptor d in flutterWorkloadDescriptors)
            d.id,
        };
        final Set<String> countedIds = <String>{
          for (final CoreWorkloadSpec s in buildGithubPresetWorkloadSpecs(
            tiny: true,
          ))
            s.id,
        };

        List<String> check(List<AcceptedRow> table) => checkAcceptedRows(
          table,
          coreWorkloadIds: coreIds,
          flutterWorkloadIds: flutterIds,
          countedWorkloadIds: countedIds,
        );

        expect(check(acceptedRows), isEmpty);
        // A GitHub-preset row takes a work entry and refuses a time entry:
        // it is counted, with no time measure to accept.
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: 'core_showcase_parse_html_github',
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.05,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          isEmpty,
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: 'core_showcase_parse_html_github',
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: 1.05,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          <String>[
            'acceptedRows[0] (core_showcase_parse_html_github, time): '
                'counted row "core_showcase_parse_html_github" has no time '
                'measure',
          ],
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0005,
              decision: 'test decision 1',
              cause: 'test cause 1',
            ),
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0003,
              decision: 'test decision 2',
              cause: 'test cause 2',
            ),
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: 1.043,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          isEmpty,
        );

        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.card(' '),
              measure: AcceptedMeasure.work,
              allowance: 0.0008,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          <String>['acceptedRows[0] ($_coreId, work): empty card scope'],
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.card('w2'),
              measure: AcceptedMeasure.time,
              allowance: 1.043,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          <String>[
            'acceptedRows[0] ($_flutterId, time): time entry scoped to card '
                '"w2" (time entries apply to release runs only)',
          ],
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0008,
              decision: '   ',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0008,
              decision: 'test decision',
              cause: '',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: -1.0,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _coreTimeId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: timeBlockRatio,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: flutterBlockRatio,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: 'unknown_workload_id',
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0008,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: 0.0008,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ]),
          hasLength(1),
        );
        expect(
          check(const <AcceptedRow>[
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: 1.043,
              decision: 'test decision 1',
              cause: 'test cause 1',
            ),
            AcceptedRow(
              workload: _flutterId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.time,
              allowance: 1.050,
              decision: 'test decision 2',
              cause: 'test cause 2',
            ),
          ]),
          hasLength(1),
        );
      },
    );

    test('7. suite wiring applies injected accepted rows on release Flutter '
        'aggregations and core card/release runs of their scope, while keeping '
        'card Flutter, another card and calibration unadjusted '
        '(Mutation: runLayoutSuite matches entries without its card, or applies '
        'time entries on card runs)', () async {
      const List<AcceptedRow> injected = <AcceptedRow>[
        AcceptedRow(
          workload: _flutterId,
          scope: AcceptedScope.release(),
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decision: 'test decision',
          cause: 'test cause',
        ),
        AcceptedRow(
          workload: _coreId,
          scope: AcceptedScope.release(),
          measure: AcceptedMeasure.work,
          allowance: 0.0008,
          decision: 'test decision',
          cause: 'test cause',
        ),
        AcceptedRow(
          workload: _coreId,
          scope: AcceptedScope.card(_card),
          measure: AcceptedMeasure.work,
          allowance: 0.0008,
          decision: 'test decision',
          cause: 'test cause',
        ),
        AcceptedRow(
          workload: _coreTimeId,
          scope: AcceptedScope.release(),
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decision: 'test decision',
          cause: 'test cause',
        ),
      ];

      const List<FlutterWorkloadDescriptor> descriptors =
          <FlutterWorkloadDescriptor>[
            FlutterWorkloadDescriptor(id: _flutterId, label: _flutterId),
          ];
      final List<WorkerRoundPayload> refRounds =
          List<WorkerRoundPayload>.filled(
            10,
            _flutterPayload(_flutterId, 100.0),
          );
      final List<WorkerRoundPayload> candRounds =
          List<WorkerRoundPayload>.filled(
            10,
            _flutterPayload(_flutterId, 103.5),
          );

      final WorkloadComparisonResult releaseFlutter =
          aggregateFlutterWorkloadRounds(
            workloads: descriptors,
            referencePayloadsByWorkload: <String, List<WorkerRoundPayload>>{
              _flutterId: refRounds,
            },
            candidatePayloadsByWorkload: <String, List<WorkerRoundPayload>>{
              _flutterId: candRounds,
            },
            acceptedRun: _releaseRun,
            acceptedRowTable: injected,
          ).workloads.single;
      expect(releaseFlutter.verdict, WorkloadVerdict.listed);
      expect(releaseFlutter.acceptedLabel, 'listed: accepted (test decision)');
      expect(_flutterReport(LayoutPurpose.release, releaseFlutter).exitCode, 4);

      final WorkloadComparisonResult releaseSuiteFlutter =
          aggregateFlutterSuiteRounds(
            workloads: descriptors,
            refRounds: refRounds,
            candRounds: candRounds,
            acceptedRun: _releaseRun,
            acceptedRowTable: injected,
          ).workloads.single;
      expect(releaseSuiteFlutter.verdict, WorkloadVerdict.listed);
      expect(
        releaseSuiteFlutter.acceptedLabel,
        'listed: accepted (test decision)',
      );

      final WorkloadComparisonResult cardSuiteFlutter =
          aggregateFlutterSuiteRounds(
            workloads: descriptors,
            refRounds: refRounds,
            candRounds: candRounds,
            acceptedRun: _cardRun,
            acceptedRowTable: injected,
          ).workloads.single;
      expect(cardSuiteFlutter.verdict, WorkloadVerdict.block);
      expect(cardSuiteFlutter.acceptedLabel, isNull);

      final WorkloadComparisonResult cardFlutter =
          aggregateFlutterWorkloadRounds(
            workloads: descriptors,
            referencePayloadsByWorkload: <String, List<WorkerRoundPayload>>{
              _flutterId: refRounds,
            },
            candidatePayloadsByWorkload: <String, List<WorkerRoundPayload>>{
              _flutterId: candRounds,
            },
            acceptedRun: _cardRun,
            acceptedRowTable: injected,
          ).workloads.single;
      expect(cardFlutter.verdict, WorkloadVerdict.block);
      expect(cardFlutter.acceptedLabel, isNull);
      expect(_flutterReport(LayoutPurpose.card, cardFlutter).exitCode, 1);

      expect(
        acceptedMeasureApplies(AcceptedMeasure.time, LayoutPurpose.calibration),
        isFalse,
      );

      Future<List<CoreLayoutResult>> runCore(
        LayoutPurpose purpose, {
        String? card,
      }) => runLayoutSuite(
        purpose: purpose,
        card: card,
        workloads: const <String>[_coreId, _coreTimeId],
        gated: const <String>{_coreId, _coreTimeId},
        aotRuntime: 'dartaotruntime',
        aotPathOf: (String side, int slot) => '/run/$side/L$slot.aot',
        acceptedRowTable: injected,
        invoke:
            ({
              required String side,
              required int slot,
              String? workload,
            }) async {
              final bool slowSide = side == 'H' || side == 'B';
              final bool slow = workload == _coreTimeId && slowSide;
              final double us = slow ? 103.5 : 100.0;
              return WorkerRoundPayload(
                suite: 'core',
                maxRssBytes: 1000,
                samples: <WorkloadRoundSample>[
                  if (workload != null)
                    WorkloadRoundSample(
                      id: workload,
                      label: workload,
                      medianUs: us,
                      samplesUs: <double>[us],
                      peakRssBytes: 1000,
                    ),
                ],
              );
            },
        countWork: (String w) async => <String, WorkDelta>{
          for (final (String, String) p in layoutPairs(purpose))
            '${p.$1}/${p.$2}': _work(
              w == _coreId && (p == ('H', 'R') || p == ('H', 'B'))
                  ? 0.0012
                  : 0.0,
            ),
        },
      );

      final List<CoreLayoutResult> releaseCore = await runCore(
        LayoutPurpose.release,
      );
      expect(releaseCore[0].verdict, WorkloadVerdict.listed);
      expect(
        releaseCore[0].decision.acceptedLabel,
        'listed: accepted (test decision)',
      );
      expect(releaseCore[1].verdict, WorkloadVerdict.listed);
      expect(
        releaseCore[1].decision.acceptedLabel,
        'listed: accepted (test decision)',
      );
      expect(releaseCore[1].decision.labels, <String>[
        'listed: accepted (test decision)',
      ]);

      final List<CoreLayoutResult> cardCore = await runCore(
        LayoutPurpose.card,
        card: _card,
      );
      expect(cardCore[0].verdict, WorkloadVerdict.listed);
      expect(
        cardCore[0].decision.acceptedLabel,
        'listed: accepted (test decision)',
      );
      expect(cardCore[1].verdict, WorkloadVerdict.listed);
      expect(cardCore[1].decision.acceptedLabel, isNull);
      expect(cardCore[1].decision.labels, <String>[cardOverReferenceLabel]);

      final List<CoreLayoutResult> otherCardCore = await runCore(
        LayoutPurpose.card,
        card: 'w3',
      );
      expect(otherCardCore[0].verdict, WorkloadVerdict.block);
      expect(otherCardCore[0].decision.workCause, 'card');
      expect(otherCardCore[0].decision.acceptedLabel, isNull);

      final List<CoreLayoutResult> calibrationCore = await runCore(
        LayoutPurpose.calibration,
      );
      expect(calibrationCore[0].verdict, WorkloadVerdict.block);
      expect(calibrationCore[0].decision.acceptedLabel, isNull);
      final CoreWorkRuleDecision calTime = calibrationCore[1].decision;
      expect(calTime.verdict, WorkloadVerdict.listed);
      expect(calTime.acceptedLabel, isNull);
      expect(calTime.labels, <String>[overReferenceLabel]);
    });

    test(
      '8. acceptedMeasureApplies owns purpose routing across calibration, card '
      'and release, and decideWorkRule rejects acceptedTime on a card run '
      '(Mutation: apply time entries on card or calibration runs, or silently '
      'mask acceptedTime in decideWorkRule)',
      () {
        expect(
          acceptedMeasureApplies(
            AcceptedMeasure.work,
            LayoutPurpose.calibration,
          ),
          isFalse,
        );
        expect(
          acceptedMeasureApplies(
            AcceptedMeasure.time,
            LayoutPurpose.calibration,
          ),
          isFalse,
        );
        expect(
          acceptedMeasureApplies(AcceptedMeasure.work, LayoutPurpose.card),
          isTrue,
        );
        expect(
          acceptedMeasureApplies(AcceptedMeasure.time, LayoutPurpose.card),
          isFalse,
        );
        expect(
          acceptedMeasureApplies(AcceptedMeasure.work, LayoutPurpose.release),
          isTrue,
        );
        expect(
          acceptedMeasureApplies(AcceptedMeasure.time, LayoutPurpose.release),
          isTrue,
        );

        const AcceptedAllowance timeAllowance = AcceptedAllowance(
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decisions: <String>['test decision'],
          causes: <String>['test cause'],
        );
        expect(
          () => _cardWorkDecision(
            brWork: 0.0,
            hbWork: 0.0,
            hrTime: 1.035,
            acceptedTime: timeAllowance,
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      '9. runReleaseCompareCli and defaultGateSuitesExecutor apply an injected '
      'Flutter time entry on release runs (exit 4, LISTED, ledger '
      'acceptedLabel) and keep card runs unadjusted (exit 1, BLOCK, no ledger '
      'acceptedLabel) '
      '(Mutation: _executeGateSuites hands the Flutter suite a release run on '
      'card runs)',
      () async {
        final Directory tmp = Directory.systemTemp.createTempSync(
          'rc_accepted_cli_',
        );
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
        void writeCheckout(Directory root, String version) {
          final String corePath = '${root.path}/packages/markdown_engine';
          final String flPath = '${root.path}/packages/markdown_engine_flutter';
          Directory('$corePath/lib').createSync(recursive: true);
          Directory(flPath).createSync(recursive: true);
          File('$corePath/pubspec.yaml')
              .writeAsStringSync('name: markdown_engine\nversion: $version\n');
          File('$corePath/lib/markdown_engine.dart').writeAsStringSync(
            "export 'src/engine.dart' show MarkdownEngine;\n",
          );
          File('$flPath/pubspec.yaml').writeAsStringSync(
            'name: markdown_engine_flutter\nversion: $version\n',
          );
        }

        final Directory ref = Directory('${tmp.path}/ref_021');
        final Directory cand = Directory('${tmp.path}/cand_030');
        final Directory base = Directory('${tmp.path}/base_030');
        writeCheckout(ref, '0.2.1');
        writeCheckout(cand, '0.3.0');
        writeCheckout(base, '0.3.0');

        const List<AcceptedRow> flutterInjected = <AcceptedRow>[
          AcceptedRow(
            workload: _flutterId,
            scope: AcceptedScope.release(),
            measure: AcceptedMeasure.time,
            allowance: 1.043,
            decision: 'test decision',
            cause: 'test cause',
          ),
        ];

        Future<WorkerRoundPayload> fakeFlutterBench({
          required String workingDirectory,
          required String outJsonPath,
          required bool tiny,
          String? workloadFilter,
        }) async {
          final String id = workloadFilter ?? _flutterId;
          final bool isReference =
              workingDirectory.endsWith('/reference') ||
              workingDirectory.endsWith(r'\reference');
          final bool isCandidate =
              workingDirectory.endsWith('/candidate') ||
              workingDirectory.endsWith(r'\candidate');
          if (!isReference && !isCandidate) {
            throw StateError(
              'Unexpected Flutter staged directory: $workingDirectory',
            );
          }
          return _flutterPayload(id, isReference ? 100.0 : 103.5);
        }

        const ApiSubsetCheckResult checkOk = ApiSubsetCheckResult(
          passed: true,
          exitCode: 0,
          stdout: '',
          stderr: '',
        );
        final GateStager stager = defaultGateStager(
          pubGet: (String _) async => ProcessResult(0, 0, '', ''),
          compileCheck: (String _) async => checkOk,
          flutterLoad: (String _) async => checkOk,
        );
        final GateSuitesExecutor executor = defaultGateSuitesExecutor(
          invokeFlutterBench: fakeFlutterBench,
          acceptedRowTable: flutterInjected,
        );

        final PackagePairPaths refPaths = resolvePackagePairPaths(
          ref.path,
          roleLabel: 'reference',
        );
        final PackagePairPaths candPaths = resolvePackagePairPaths(
          cand.path,
          roleLabel: 'candidate',
        );
        final PackagePairPaths basePaths = resolvePackagePairPaths(
          base.path,
          roleLabel: 'base',
        );

        Future<WorkloadComparisonResult> runExecutorForPurpose(
          LayoutPurpose purpose,
        ) async {
          final ReleaseCompareCliOptions opts = ReleaseCompareCliOptions(
            purpose: purpose,
            card: purpose == LayoutPurpose.card ? 'cs0-card' : null,
            basePath: purpose == LayoutPurpose.card ? base.path : null,
            flutterOnly: true,
            jsonOutput: true,
            workloadIds: const <String>[_flutterId],
          );
          final GateRunPlan plan = GateRunPlan(
            options: opts,
            selected: selectGateWorkloads(options: opts),
            referencePaths: refPaths,
            candidatePaths: candPaths,
            basePaths: purpose == LayoutPurpose.card ? basePaths : null,
            runDir: '${tmp.path}/exec_${purpose.name}',
            templatePackageDir: tmpl,
            runner: CpuUnitRunner(
              clock: _SteadyFlutterClock(),
              log: (String _) {},
            ),
            rssLog: RssSampleLog.memory(),
          );
          final GateStaging staging = await stager(plan);
          try {
            return (await executor(plan, staging)).flutter.single;
          } finally {
            staging.dispose();
          }
        }

        final WorkloadComparisonResult execRelease =
            await runExecutorForPurpose(LayoutPurpose.release);
        expect(execRelease.verdict, WorkloadVerdict.listed);
        expect(execRelease.acceptedLabel, 'listed: accepted (test decision)');
        expect(_flutterReport(LayoutPurpose.release, execRelease).exitCode, 4);

        final WorkloadComparisonResult execCard = await runExecutorForPurpose(
          LayoutPurpose.card,
        );
        expect(execCard.verdict, WorkloadVerdict.block);
        expect(execCard.acceptedLabel, isNull);
        expect(_flutterReport(LayoutPurpose.card, execCard).exitCode, 1);

        const TreeState clean = (tree: 'clean', headSha: 'sha', clean: true);
        final String ledgerPath = '${tmp.path}/ledger.jsonl';
        final Map<String, String> env = <String, String>{
          'HOME': tmp.path,
          releaseCompareLedgerEnv: ledgerPath,
        };

        final int releaseCliExit = await runReleaseCompareCli(
          <String>[
            '--purpose=release',
            '--repo-root=$repoRoot',
            '--invocation-cwd=${tmp.path}',
            '--reference=${ref.path}',
            '--candidate=${cand.path}',
            '--guard=R=${tmp.path}/refs/R',
            '--flutter-only',
            '--workload=$_flutterId',
            '--json',
            '--run-dir=${tmp.path}/cli_release',
          ],
          cpuClock: _SteadyFlutterClock(),
          idlePreflightWindow: Duration.zero,
          environment: env,
          treeStateOf: (String _) => clean,
          hostIsMacOS: true,
          stageSuites: stager,
          executeSuites: executor,
        );
        // --flutter-only and --workload mark the CLI run DIAGNOSTIC (exit 1);
        // the ledger entry still records the measured Flutter verdict & label.
        expect(releaseCliExit, 1);

        final int cardCliExit = await runReleaseCompareCli(
          <String>[
            '--purpose=card',
            '--card=cs0-card',
            '--repo-root=$repoRoot',
            '--invocation-cwd=${tmp.path}',
            '--reference=${ref.path}',
            '--candidate=${cand.path}',
            '--base=${base.path}',
            '--flutter-only',
            '--workload=$_flutterId',
            '--json',
            '--run-dir=${tmp.path}/cli_card',
          ],
          cpuClock: _SteadyFlutterClock(),
          idlePreflightWindow: Duration.zero,
          environment: env,
          treeStateOf: (String _) => clean,
          hostIsMacOS: true,
          stageSuites: stager,
          executeSuites: executor,
        );
        expect(cardCliExit, 1);

        final List<Map<String, Object?>> lines = File(ledgerPath)
            .readAsLinesSync()
            .map((String l) => jsonDecode(l) as Map<String, Object?>)
            .toList(growable: false);
        expect(lines, hasLength(2));

        final Map<String, Object?> releaseLedgerRow =
            (lines[0]['workloads']! as Map<String, Object?>)[_flutterId]!
                as Map<String, Object?>;
        expect(lines[0]['purpose'], 'release');
        expect(releaseLedgerRow['verdict'], 'LISTED');
        expect(
          releaseLedgerRow['acceptedLabel'],
          'listed: accepted (test decision)',
        );

        final Map<String, Object?> cardLedgerRow =
            (lines[1]['workloads']! as Map<String, Object?>)[_flutterId]!
                as Map<String, Object?>;
        expect(lines[1]['purpose'], 'card');
        expect(cardLedgerRow['verdict'], 'BLOCK');
        expect(cardLedgerRow.containsKey('acceptedLabel'), isFalse);
      },
    );

    test(
      '10. a card row with a work entry is judged on H/B alone: a non-finite '
      'B/R neither voids it nor a row without an entry, and a negative or '
      'positive B/R leaves the line at workLine + allowance '
      '(Mutation: void a card row with a work entry on a non-finite B/R, or '
      'move its line by B/R)',
      () {
        final AcceptedAllowance allowance = acceptedAllowanceOf(
          _coreId,
          AcceptedMeasure.work,
          run: _cardRun,
          table: singleWorkTable,
        )!;
        final WorkDelta nanWork = WorkDelta(
          logDelta: double.nan,
          perLayout: List<double>.filled(workCountSlots, double.nan),
        );

        CoreWorkRuleDecision cardWithCustomBr({
          required WorkDelta br,
          required double hbWork,
          AcceptedAllowance? acceptedWork,
        }) => decideWorkRule(
          time: <String, PooledStats>{
            'H/R': _time(1.0),
            'H/B': _time(1.0),
            'B/R': _time(1.0),
            "R'/R": _time(1.0),
          },
          work: <String, WorkDelta>{
            'H/R': _work(hbWork),
            'H/B': _work(hbWork),
            'B/R': br,
            "R'/R": _work(0.0),
          },
          acceptedWork: acceptedWork,
        );

        final CoreWorkRuleDecision entryNan = cardWithCustomBr(
          br: nanWork,
          hbWork: 0.0012,
          acceptedWork: allowance,
        );
        expect(entryNan.verdict, WorkloadVerdict.listed);
        expect(entryNan.workVoid, isFalse);
        expect(entryNan.workCountsFinite, isTrue);
        expect(entryNan.acceptedLabel, 'listed: accepted (test decision)');
        expect(_coreReport(LayoutPurpose.card, entryNan).exitCode, 4);

        final CoreWorkRuleDecision withoutEntryBlock = cardWithCustomBr(
          br: nanWork,
          hbWork: 0.0012,
        );
        expect(withoutEntryBlock.verdict, WorkloadVerdict.block);
        expect(withoutEntryBlock.workVoid, isFalse);
        expect(withoutEntryBlock.workCause, 'card');
        expect(withoutEntryBlock.acceptedLabel, isNull);

        final CoreWorkRuleDecision withoutEntryPass = cardWithCustomBr(
          br: nanWork,
          hbWork: 0.0005,
        );
        expect(withoutEntryPass.verdict, WorkloadVerdict.pass);
        expect(withoutEntryPass.workVoid, isFalse);
        expect(withoutEntryPass.acceptedLabel, isNull);

        final CoreWorkRuleDecision negBrListed = _cardWorkDecision(
          brWork: -0.0005,
          hbWork: 0.0017,
          acceptedWork: allowance,
        );
        expect(negBrListed.verdict, WorkloadVerdict.listed);
        expect(negBrListed.acceptedLabel, 'listed: accepted (test decision)');
        expect(_coreReport(LayoutPurpose.card, negBrListed).exitCode, 4);

        final CoreWorkRuleDecision negBrBlocked = _cardWorkDecision(
          brWork: -0.0005,
          hbWork: 0.0019,
          acceptedWork: allowance,
        );
        expect(negBrBlocked.verdict, WorkloadVerdict.block);
        expect(negBrBlocked.workCause, 'card');
        expect(negBrBlocked.acceptedLabel, isNull);
        expect(_coreReport(LayoutPurpose.card, negBrBlocked).exitCode, 1);

        final CoreWorkRuleDecision posBrListed = _cardWorkDecision(
          brWork: 0.0008,
          hbWork: 0.0017,
          acceptedWork: allowance,
        );
        expect(posBrListed.verdict, WorkloadVerdict.listed);
        expect(posBrListed.acceptedLabel, 'listed: accepted (test decision)');
      },
    );

    test(
      '11. card base debt with a work entry judges H/R and H/B against '
      'workLine + allowance and B/R against workLine, since the entry '
      "accepts the card's cost and none of the base's "
      '(Mutation: judge B/R at workLine + allowance, or H/R at workLine)',
      () {
        final AcceptedAllowance allowance = acceptedAllowanceOf(
          _coreId,
          AcceptedMeasure.work,
          run: _cardRun,
          table: singleWorkTable,
        )!;

        final CoreWorkRuleDecision baseOverRef = _cardWorkDecision(
          brWork: 0.0012,
          hbWork: 0.0,
          hrWork: 0.0012,
          acceptedWork: allowance,
        );
        expect(baseOverRef.verdict, WorkloadVerdict.pass);
        expect(baseOverRef.baseDebt.single.measure, 'work');
        expect(baseOverRef.baseDebt.single.cause, 'base');

        final CoreWorkRuleDecision withoutAllowance = _cardWorkDecision(
          brWork: 0.0012,
          hbWork: 0.0,
          hrWork: 0.0012,
        );
        expect(withoutAllowance.baseDebt.single.measure, 'work');
        expect(withoutAllowance.baseDebt.single.cause, 'base');

        final CoreWorkRuleDecision acceptedCardCost = _cardWorkDecision(
          brWork: 0.0,
          hbWork: 0.0012,
          hrWork: 0.0012,
          acceptedWork: allowance,
        );
        expect(acceptedCardCost.verdict, WorkloadVerdict.listed);
        expect(acceptedCardCost.baseDebt, isEmpty);

        final CoreWorkRuleDecision cardPlusBase = _cardWorkDecision(
          brWork: 0.0005,
          hbWork: 0.0012,
          hrWork: 0.0019,
          acceptedWork: allowance,
        );
        expect(cardPlusBase.verdict, WorkloadVerdict.listed);
        expect(cardPlusBase.acceptedLabel, 'listed: accepted (test decision)');
        expect(cardPlusBase.baseDebt.single.measure, 'work');
        expect(cardPlusBase.baseDebt.single.cause, 'card + base');
      },
    );

    test(
      '12. time entries below or at the standard line change nothing on '
      'Flutter and core release rows, the accepted ceiling is inclusive, and a '
      'combined work+time row prints both figures '
      '(Mutation: drop pointEstimate > flutterBlockRatio from '
      'isAcceptedListing, or drop timeOverReference from timeWithinAccepted)',
      () {
        const AcceptedAllowance flutterTime = AcceptedAllowance(
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decisions: <String>['test decision'],
          causes: <String>['test cause'],
        );

        final WorkloadComparisonResult fl1005 = _evaluateFlutter(
          1.005,
          acceptedTime: flutterTime,
        );
        expect(fl1005.verdict, WorkloadVerdict.pass);
        expect(fl1005.acceptedLabel, isNull);
        expect(fl1005.acceptedCauses, isEmpty);

        for (final double ratio in const <double>[1.020, 1.030]) {
          final WorkloadComparisonResult flOrd = _evaluateFlutter(
            ratio,
            acceptedTime: flutterTime,
          );
          expect(flOrd.verdict, WorkloadVerdict.listed, reason: 'ratio=$ratio');
          expect(flOrd.acceptedLabel, isNull, reason: 'ratio=$ratio');
          expect(flOrd.acceptedCauses, isEmpty, reason: 'ratio=$ratio');
        }

        final WorkloadComparisonResult fl1043 = _evaluateFlutter(
          1.043,
          acceptedTime: flutterTime,
        );
        expect(fl1043.verdict, WorkloadVerdict.listed);
        expect(fl1043.acceptedLabel, 'listed: accepted (test decision)');
        expect(fl1043.acceptedCauses, <String>['test cause']);

        const AcceptedAllowance coreTime = AcceptedAllowance(
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decisions: <String>['test decision'],
          causes: <String>['test cause'],
        );

        final CoreWorkRuleDecision core1005 = _releaseWorkDecision(
          0.0,
          hrTime: 1.005,
          acceptedTime: coreTime,
        );
        expect(core1005.verdict, WorkloadVerdict.pass);
        expect(core1005.acceptedLabel, isNull);
        expect(core1005.labels, isEmpty);

        final CoreWorkRuleDecision core1020 = _releaseWorkDecision(
          0.0,
          hrTime: 1.020,
          acceptedTime: coreTime,
        );
        expect(core1020.verdict, WorkloadVerdict.listed);
        expect(core1020.acceptedLabel, isNull);
        expect(core1020.acceptedCauses, isEmpty);
        expect(core1020.labels, <String>['listed: time']);

        final CoreWorkRuleDecision core1035 = _releaseWorkDecision(
          0.0,
          hrTime: 1.035,
          acceptedTime: coreTime,
        );
        expect(core1035.verdict, WorkloadVerdict.listed);
        expect(core1035.acceptedLabel, 'listed: accepted (test decision)');
        expect(core1035.labels, <String>['listed: accepted (test decision)']);
        final String core1035Text = _coreReport(
          LayoutPurpose.release,
          core1035,
          id: _coreTimeId,
        ).formatText(referenceSummary: 'r', candidateSummary: 'c');
        expect(
          core1035Text,
          contains(
            'listed: accepted (test decision): time H/R 1.0350x (test cause)',
          ),
        );

        final CoreWorkRuleDecision core1050SameWork = _releaseWorkDecision(
          0.0,
          hrTime: 1.05,
          acceptedTime: coreTime,
        );
        expect(core1050SameWork.verdict, WorkloadVerdict.listed);
        expect(core1050SameWork.acceptedLabel, isNull);
        expect(core1050SameWork.labels, <String>[overReferenceLabel]);

        final CoreWorkRuleDecision core1050MoreWork = _releaseWorkDecision(
          0.0020,
          hrTime: 1.05,
          acceptedTime: coreTime,
        );
        expect(core1050MoreWork.verdict, WorkloadVerdict.block);
        expect(core1050MoreWork.acceptedLabel, isNull);
        expect(core1050MoreWork.labels, <String>['work', 'time']);

        const AcceptedAllowance workEntry = AcceptedAllowance(
          measure: AcceptedMeasure.work,
          allowance: 0.0008,
          decisions: <String>['work decision'],
          causes: <String>['work cause'],
        );
        const AcceptedAllowance timeEntry = AcceptedAllowance(
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decisions: <String>['time decision'],
          causes: <String>['time cause'],
        );
        final CoreWorkRuleDecision combined = _releaseWorkDecision(
          0.0012,
          hrTime: 1.035,
          acceptedWork: workEntry,
          acceptedTime: timeEntry,
        );
        expect(combined.verdict, WorkloadVerdict.listed);
        expect(
          combined.acceptedLabel,
          'listed: accepted (work decision, time decision)',
        );
        expect(combined.acceptedCauses, <String>['work cause', 'time cause']);
        final String combinedText = _coreReport(
          LayoutPurpose.release,
          combined,
        ).formatText(referenceSummary: 'r', candidateSummary: 'c');
        expect(
          combinedText,
          contains(
            'listed: accepted (work decision, time decision): '
            'work H/R +0.120%, time H/R 1.0350x (work cause; time cause)',
          ),
        );
      },
    );

    test('13. accepted entries never label a REVIEW or BLOCK row '
        '(Mutation: drop isListed && from workAccepted and timeAccepted)', () {
      const AcceptedAllowance workEntry = AcceptedAllowance(
        measure: AcceptedMeasure.work,
        allowance: 0.0008,
        decisions: <String>['work decision'],
        causes: <String>['work cause'],
      );
      const AcceptedAllowance timeEntry = AcceptedAllowance(
        measure: AcceptedMeasure.time,
        allowance: 1.043,
        decisions: <String>['time decision'],
        causes: <String>['time cause'],
      );

      final CoreWorkRuleDecision voidRow = decideWorkRule(
        time: <String, PooledStats>{'H/R': _time(1.035), "R'/R": _time(1.0)},
        work: <String, WorkDelta>{'H/R': _work(0.0012), "R'/R": _work(0.0015)},
        acceptedWork: workEntry,
        acceptedTime: timeEntry,
      );
      expect(voidRow.verdict, WorkloadVerdict.review);
      expect(voidRow.workVoid, isTrue);
      expect(voidRow.workAccepted, isFalse);
      expect(voidRow.timeAccepted, isFalse);
      expect(voidRow.acceptedLabel, isNull);
      expect(voidRow.acceptedCauses, isEmpty);

      final CoreWorkRuleDecision workBlockedWithTime = _releaseWorkDecision(
        0.0020,
        hrTime: 1.035,
        acceptedTime: timeEntry,
      );
      expect(workBlockedWithTime.verdict, WorkloadVerdict.block);
      expect(workBlockedWithTime.workBlocks, isTrue);
      expect(workBlockedWithTime.timeBlocks, isFalse);
      expect(workBlockedWithTime.timeAccepted, isFalse);
      expect(workBlockedWithTime.acceptedLabel, isNull);
      expect(workBlockedWithTime.acceptedCauses, isEmpty);
      expect(workBlockedWithTime.labels, isNot(contains('time')));

      final CoreWorkRuleDecision rssBlockedWithWork = decideWorkRule(
        time: <String, PooledStats>{'H/R': _time(1.0), "R'/R": _time(1.0)},
        work: <String, WorkDelta>{'H/R': _work(0.0012), "R'/R": _work(0.0)},
        rssRatio: 1.15,
        acceptedWork: workEntry,
      );
      expect(rssBlockedWithWork.verdict, WorkloadVerdict.block);
      expect(rssBlockedWithWork.workAccepted, isFalse);
      expect(rssBlockedWithWork.acceptedLabel, isNull);
      expect(rssBlockedWithWork.acceptedCauses, isEmpty);
    });

    test('14. checkAcceptedRows rejects NaN, +Infinity, -Infinity and '
        'overlapping core/Flutter workload ids, and acceptedAllowanceOf throws '
        'StateError on duplicate time rows '
        '(Mutation: drop !row.allowance.isFinite, allow an id in both id sets, '
        'or take matched.first on duplicate time entries)', () {
      final Set<String> coreIds = <String>{
        for (final CoreWorkloadSpec s in buildCoreWorkloadSpecs(tiny: true))
          s.id,
      };
      final Set<String> flutterIds = <String>{
        for (final FlutterWorkloadDescriptor d in flutterWorkloadDescriptors)
          d.id,
      };

      for (final double nonFinite in const <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        final List<String> problems = checkAcceptedRows(
          <AcceptedRow>[
            AcceptedRow(
              workload: _coreId,
              scope: AcceptedScope.release(),
              measure: AcceptedMeasure.work,
              allowance: nonFinite,
              decision: 'test decision',
              cause: 'test cause',
            ),
          ],
          coreWorkloadIds: coreIds,
          flutterWorkloadIds: flutterIds,
        );
        expect(problems, hasLength(1), reason: 'allowance=$nonFinite');
        expect(
          problems.single,
          contains('non-finite'),
          reason: 'allowance=$nonFinite',
        );
      }

      const String sharedId = 'shared_core_and_flutter_id';
      final List<String> overlapProblems = checkAcceptedRows(
        const <AcceptedRow>[
          AcceptedRow(
            workload: sharedId,
            scope: AcceptedScope.release(),
            measure: AcceptedMeasure.time,
            allowance: 1.043,
            decision: 'test decision',
            cause: 'test cause',
          ),
        ],
        coreWorkloadIds: <String>{...coreIds, sharedId},
        flutterWorkloadIds: <String>{...flutterIds, sharedId},
      );
      expect(overlapProblems, hasLength(1));
      expect(
        overlapProblems.single,
        contains('both coreWorkloadIds and flutterWorkloadIds'),
      );

      const List<AcceptedRow> twoTimeEntries = <AcceptedRow>[
        AcceptedRow(
          workload: _flutterId,
          scope: AcceptedScope.release(),
          measure: AcceptedMeasure.time,
          allowance: 1.043,
          decision: 'test decision 1',
          cause: 'test cause 1',
        ),
        AcceptedRow(
          workload: _flutterId,
          scope: AcceptedScope.release(),
          measure: AcceptedMeasure.time,
          allowance: 1.050,
          decision: 'test decision 2',
          cause: 'test cause 2',
        ),
      ];
      expect(
        () => acceptedAllowanceOf(
          _flutterId,
          AcceptedMeasure.time,
          run: _releaseRun,
          table: twoTimeEntries,
        ),
        throwsStateError,
      );
      expect(
        formatAcceptedLabel(const <String>['d1', 'd2']),
        'listed: accepted (d1, d2)',
      );
    });

    test(
      '15. a card entry applies to a card run given its card and to no other '
      'card, release or calibration run; a release entry applies to release '
      'runs and to no card run '
      '(Mutation: match a card entry on purpose alone, apply a card entry on '
      'release runs, or apply a release entry on card runs)',
      () {
        const AcceptedRow cardEntry = AcceptedRow(
          workload: _coreId,
          scope: AcceptedScope.card('w2'),
          measure: AcceptedMeasure.work,
          allowance: 0.0008,
          decision: 'card decision',
          cause: 'card cause',
        );
        const AcceptedRow releaseEntry = AcceptedRow(
          workload: _coreId,
          scope: AcceptedScope.release(),
          measure: AcceptedMeasure.work,
          allowance: 0.0005,
          decision: 'release decision',
          cause: 'release cause',
        );
        const AcceptedRun w2 = AcceptedRun(LayoutPurpose.card, card: 'w2');
        const AcceptedRun w3 = AcceptedRun(LayoutPurpose.card, card: 'w3');
        const AcceptedRun release = AcceptedRun(LayoutPurpose.release);
        const AcceptedRun calibration = AcceptedRun(LayoutPurpose.calibration);

        expect(w2.applies(cardEntry), isTrue);
        expect(w3.applies(cardEntry), isFalse);
        expect(release.applies(cardEntry), isFalse);
        expect(calibration.applies(cardEntry), isFalse);

        expect(release.applies(releaseEntry), isTrue);
        expect(w2.applies(releaseEntry), isFalse);
        expect(w3.applies(releaseEntry), isFalse);
        expect(calibration.applies(releaseEntry), isFalse);

        const List<AcceptedRow> table = <AcceptedRow>[cardEntry, releaseEntry];
        AcceptedAllowance? workOf(AcceptedRun run) => acceptedAllowanceOf(
          _coreId,
          AcceptedMeasure.work,
          run: run,
          table: table,
        );
        expect(workOf(w2)?.decisions, <String>['card decision']);
        expect(workOf(w2)?.allowance, 0.0008);
        expect(workOf(w3), isNull);
        expect(workOf(release)?.decisions, <String>['release decision']);
        expect(workOf(release)?.allowance, 0.0005);
        expect(workOf(calibration), isNull);

        final CoreWorkRuleDecision w3Card = _cardWorkDecision(
          brWork: 0.0,
          hbWork: 0.0012,
          acceptedWork: workOf(w3),
        );
        expect(w3Card.verdict, WorkloadVerdict.block);
        expect(w3Card.acceptedLabel, isNull);
        final CoreWorkRuleDecision w2Card = _cardWorkDecision(
          brWork: 0.0,
          hbWork: 0.0012,
          acceptedWork: workOf(w2),
        );
        expect(w2Card.verdict, WorkloadVerdict.listed);
        expect(w2Card.acceptedLabel, 'listed: accepted (card decision)');
        final CoreWorkRuleDecision releaseRow = _releaseWorkDecision(
          0.0014,
          acceptedWork: workOf(release),
        );
        expect(releaseRow.verdict, WorkloadVerdict.listed);
        expect(releaseRow.acceptedLabel, 'listed: accepted (release decision)');
      },
    );
  });
}
