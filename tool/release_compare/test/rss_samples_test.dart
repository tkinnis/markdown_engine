import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

/// A [CpuClock] where attempt `k` (0-based) of a [launches]-launch unit reads
/// [foreignCoresOf]`(k)` foreign cores over a 1-second wall window.
final class _AttemptScriptedClock implements CpuClock {
  _AttemptScriptedClock({required this.launches, required this.foreignCoresOf});

  final int launches;
  final double Function(int attemptIndex) foreignCoresOf;
  int _reads = 0;
  int _ticks = 0;
  int _wallMicros = 0;

  @override
  CpuSnapshot? read() {
    final int r = _reads++;
    if (r.isOdd) {
      final int attemptIndex = r ~/ 2;
      final double busySeconds =
          foreignCoresOf(attemptIndex) + launches * perLaunchDaemonCoreSeconds;
      _ticks += (busySeconds * 100.0).round();
      _wallMicros += 1000000;
    }
    return CpuSnapshot(
      cpuTicks: <List<int>>[
        <int>[_ticks & 0xffffffff, 0, 0, 0],
      ],
      ticksPerSecond: 100,
      ownSeconds: 0.0,
      wallMicros: _wallMicros,
    );
  }
}

WorkCounter _zeroWork(LayoutPurpose purpose) {
  return (String workload) async {
    return <String, WorkDelta>{
      for (final (String, String) p in layoutPairs(purpose))
        '${p.$1}/${p.$2}': WorkDelta(
          logDelta: 0.0,
          perLayout: List<double>.filled(workCountSlots, 0.0),
        ),
    };
  };
}

void main() {
  group('RSS sample log and spread', () {
    test(
      'RssSample.fromJson(toJson()) equals the original with null peakRssBytes '
      '(Mutation: drop a field in toJson or fromJson)',
      () {
        // Mutation: drop peakRssBytes, round, slot, rotation, kept, position or
        // launch in toJson/fromJson.
        const List<RssSample> cases = <RssSample>[
          RssSample(
            suite: 'core',
            workload: 'core_streaming_50_chunks',
            side: 'H',
            slot: 7,
            rotation: 1,
            unit: 'L7 rot1 core_streaming_50_chunks',
            attempt: 1,
            kept: false,
            position: 4,
            launch: 22,
            peakRssBytes: 41943040,
            processMaxRssBytes: 42991616,
          ),
          RssSample(
            suite: 'core',
            workload: 'core_streaming_50_chunks',
            side: "R'",
            slot: 0,
            rotation: 2,
            unit: 'L0 rot2 core_streaming_50_chunks',
            attempt: 2,
            kept: true,
            position: 3,
            launch: 27,
            peakRssBytes: null,
            processMaxRssBytes: 39845888,
          ),
          RssSample(
            suite: 'flutter',
            workload: 'flutter_small_view_first_build',
            side: 'cand',
            round: 4,
            unit: 'flutter_small_view_first_build r4',
            attempt: 2,
            kept: true,
            position: 0,
            launch: 108,
            peakRssBytes: 167772160,
            processMaxRssBytes: 171966464,
          ),
          RssSample(
            suite: 'flutter',
            workload: 'flutter_small_view_first_build',
            side: 'ref',
            round: 4,
            unit: 'flutter_small_view_first_build r4',
            attempt: 1,
            kept: false,
            position: 1,
            launch: 107,
            peakRssBytes: null,
            processMaxRssBytes: 157286400,
          ),
        ];

        for (final RssSample sample in cases) {
          final RssSample direct = RssSample.fromJson(sample.toJson());
          expect(direct, equals(sample));
          expect(direct.hashCode, equals(sample.hashCode));

          final RssSample encoded = RssSample.fromJson(
            jsonDecode(jsonEncode(sample.toJson())) as Map<String, Object?>,
          );
          expect(encoded, equals(sample));
          expect(encoded.peakRssBytes, equals(sample.peakRssBytes));
          expect(
            encoded.effectiveRssBytes,
            equals(sample.peakRssBytes ?? sample.processMaxRssBytes),
          );
        }

        expect(cases[0], isNot(equals(cases[1])));
        expect(cases[2], isNot(equals(cases[3])));
      },
    );

    test('core rssRatio reads kept samples only when a busy CPU unit repeats '
        '(Mutation: append RSS for every attempt via a side-channel rss map)', () async {
      // Mutation: append RSS for every attempt (the removed rss map), so the
      // discarded first attempt's two 50000-byte H launches shift the sorted
      // middle from 1000 (index 27 of 54) to 1200 (index 28 of 56).
      final CpuUnitRunner runner = CpuUnitRunner(
        clock: _AttemptScriptedClock(
          launches: 6,
          foreignCoresOf: (int k) => k == 0 ? 4.0 : 0.5,
        ),
        topProcesses: () => const <String>['99 98.0 compiler'],
      );
      int hMeasured = 0;
      int rMeasured = 0;
      Future<WorkerRoundPayload> invoke({
        required String side,
        required int slot,
        String? workload,
      }) async {
        if (workload == null) {
          return const WorkerRoundPayload(
            suite: 'core',
            maxRssBytes: 900,
            samples: <WorkloadRoundSample>[],
          );
        }
        int? peak = 1000;
        int maxRss = 1000;
        if (side == 'H') {
          final int idx = hMeasured++;
          // Indices 0..1: discarded first attempt of unit 0 -> 50000.
          // Indices 2..29 (28 kept H launches) -> 1000.
          // Indices 30..55 (26 kept H launches) -> 1200.
          int rss = 1200;
          if (idx < 2) {
            rss = 50000;
          } else if (idx < 30) {
            rss = 1000;
          }
          peak = rss;
          maxRss = rss;
        } else if (side == 'R' && (rMeasured++).isOdd) {
          // Exercise fallback to processMaxRssBytes when peakRssBytes is null.
          peak = null;
          maxRss = 1000;
        }
        return WorkerRoundPayload(
          suite: 'core',
          maxRssBytes: maxRss,
          samples: <WorkloadRoundSample>[
            WorkloadRoundSample(
              id: workload,
              label: workload,
              medianUs: 100.0,
              samplesUs: const <double>[100.0],
              peakRssBytes: peak,
            ),
          ],
        );
      }

      final List<CoreLayoutResult> results = await runLayoutSuite(
        purpose: LayoutPurpose.release,
        workloads: const <String>['w'],
        gated: const <String>{'w'},
        aotRuntime: 'dartaotruntime',
        aotPathOf: (String side, int slot) => '/run/$side/L$slot.aot',
        countWork: _zeroWork(LayoutPurpose.release),
        cpu: runner,
        invoke: invoke,
      );

      expect(runner.records, hasLength(27));
      expect(runner.records.first.repeated, isTrue);
      expect(
        runner.records.skip(1).every((CpuUnitRecord r) => !r.repeated),
        isTrue,
      );

      final CoreLayoutResult row = results.single;
      expect(row.rssRatio, closeTo(1.0, 1e-12));
      expect(row.verdict, WorkloadVerdict.pass);
      expect(row.rssSpread['H']!.n, 54);
      expect(row.rssSpread['H']!.minBytes, 1000);
      expect(row.rssSpread['H']!.medianBytes, 1000);
      expect(row.rssSpread['H']!.maxBytes, 1200);
      expect(row.rssSpread['R']!.n, 54);
      expect(row.rssSpread['R']!.medianBytes, 1000);
    });

    test('core suite writes rss_samples.jsonl with both attempts and no tiny runs '
        '(Mutation: mark every line kept, or log --tiny block runs)', () async {
      // Mutation: mark every line kept; log the --tiny block runs.
      final Directory tmp = Directory.systemTemp.createTempSync(
        'rc_rss_core_log_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final CpuUnitRunner runner = CpuUnitRunner(
        clock: _AttemptScriptedClock(
          launches: 6,
          foreignCoresOf: (int k) => k == 0 ? 4.0 : 0.5,
        ),
        topProcesses: () => const <String>[],
      );
      int tinyRuns = 0;
      int hMeasured = 0;
      Future<WorkerRoundPayload> invoke({
        required String side,
        required int slot,
        String? workload,
      }) async {
        if (workload == null) {
          tinyRuns++;
          return const WorkerRoundPayload(
            suite: 'core',
            maxRssBytes: 77777,
            samples: <WorkloadRoundSample>[
              WorkloadRoundSample(
                id: 'w',
                label: 'w',
                medianUs: 50.0,
                peakRssBytes: 77777,
              ),
            ],
          );
        }
        final int rss = side == 'H' && hMeasured++ < 2 ? 50000 : 1000;
        return WorkerRoundPayload(
          suite: 'core',
          maxRssBytes: rss + 10,
          samples: <WorkloadRoundSample>[
            WorkloadRoundSample(
              id: workload,
              label: workload,
              medianUs: 100.0,
              samplesUs: const <double>[100.0],
              peakRssBytes: rss,
            ),
          ],
        );
      }

      await runLayoutSuite(
        purpose: LayoutPurpose.release,
        workloads: const <String>['w'],
        gated: const <String>{'w'},
        aotRuntime: 'dartaotruntime',
        aotPathOf: (String side, int slot) => '/run/$side/L$slot.aot',
        countWork: _zeroWork(LayoutPurpose.release),
        cpu: runner,
        rssLog: RssSampleLog.inRunDir(tmp.path),
        invoke: invoke,
      );

      expect(tinyRuns, 27 * 3);
      final String logPath = '${tmp.path}/$rssSamplesFileName';
      final List<RssSample> samples = readRssSampleLog(logPath);
      // 27 palindromes + 1 repeated palindrome = 28 * 6 = 168 judged launches.
      expect(samples, hasLength(168));
      for (int i = 0; i < samples.length; i++) {
        expect(samples[i].launch, i);
        expect(samples[i].suite, 'core');
        expect(samples[i].workload, 'w');
        expect(samples[i].slot, isNotNull);
        expect(samples[i].rotation, isNotNull);
        expect(samples[i].round, isNull);
        expect(samples[i].peakRssBytes, isNot(77777));
      }

      final List<RssSample> discarded = samples.sublist(0, 6);
      final List<RssSample> keptRepeat = samples.sublist(6, 12);
      final List<RssSample> rest = samples.sublist(12);
      expect(
        discarded.map((RssSample s) => s.side).toList(),
        layoutPalindrome(layoutSides(LayoutPurpose.release), 0),
      );
      for (int p = 0; p < 6; p++) {
        expect(discarded[p].unit, 'L0 rot0 w');
        expect(discarded[p].slot, 0);
        expect(discarded[p].rotation, 0);
        expect(discarded[p].attempt, 1);
        expect(discarded[p].kept, isFalse);
        expect(discarded[p].position, p);

        expect(keptRepeat[p].unit, 'L0 rot0 w');
        expect(keptRepeat[p].slot, 0);
        expect(keptRepeat[p].rotation, 0);
        expect(keptRepeat[p].attempt, 2);
        expect(keptRepeat[p].kept, isTrue);
        expect(keptRepeat[p].position, p);
      }
      expect(
        discarded
            .where((RssSample s) => s.side == 'H')
            .every((RssSample s) => s.peakRssBytes == 50000),
        isTrue,
      );
      expect(
        keptRepeat
            .where((RssSample s) => s.side == 'H')
            .every((RssSample s) => s.peakRssBytes == 1000),
        isTrue,
      );
      expect(rest.every((RssSample s) => s.kept && s.attempt == 1), isTrue);
    });

    test(
      'rss_samples.jsonl is written only between CPU units, never inside one '
      '(Mutation: write each sample as its launch returns)',
      () async {
        // Mutation: write each sample as its launch returns.
        final Directory tmp = Directory.systemTemp.createTempSync(
          'rc_rss_between_units_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));
        final File logFile = File('${tmp.path}/$rssSamplesFileName');
        int fileLength() => logFile.existsSync() ? logFile.lengthSync() : 0;

        final CpuUnitRunner runner = CpuUnitRunner(
          clock: _AttemptScriptedClock(
            launches: 6,
            foreignCoresOf: (int k) => k == 0 ? 4.0 : 0.5,
          ),
          topProcesses: () => const <String>[],
        );
        int? lengthAtUnitFirstLaunch;
        final List<int> lengthsAtUnitStarts = <int>[];

        Future<WorkerRoundPayload> invoke({
          required String side,
          required int slot,
          String? workload,
        }) async {
          if (workload == null) {
            lengthAtUnitFirstLaunch = null;
            return const WorkerRoundPayload(
              suite: 'core',
              maxRssBytes: 1000,
              samples: <WorkloadRoundSample>[],
            );
          }
          final int currentLength = fileLength();
          if (lengthAtUnitFirstLaunch == null) {
            lengthAtUnitFirstLaunch = currentLength;
            lengthsAtUnitStarts.add(currentLength);
          } else {
            expect(
              currentLength,
              equals(lengthAtUnitFirstLaunch),
              reason: 'rss_samples.jsonl changed inside unit L$slot ($side)',
            );
          }
          return WorkerRoundPayload(
            suite: 'core',
            maxRssBytes: 1000,
            samples: <WorkloadRoundSample>[
              WorkloadRoundSample(
                id: workload,
                label: workload,
                medianUs: 100.0,
                samplesUs: const <double>[100.0],
                peakRssBytes: 1000,
              ),
            ],
          );
        }

        await runLayoutSuite(
          purpose: LayoutPurpose.release,
          workloads: const <String>['w'],
          gated: const <String>{'w'},
          aotRuntime: 'dartaotruntime',
          aotPathOf: (String side, int slot) => '/run/$side/L$slot.aot',
          countWork: _zeroWork(LayoutPurpose.release),
          cpu: runner,
          rssLog: RssSampleLog.inRunDir(tmp.path),
          invoke: invoke,
        );

        expect(lengthsAtUnitStarts, hasLength(27));
        expect(lengthsAtUnitStarts.first, 0);
        for (int i = 1; i < lengthsAtUnitStarts.length; i++) {
          expect(
            lengthsAtUnitStarts[i],
            greaterThan(lengthsAtUnitStarts[i - 1]),
          );
        }
        expect(fileLength(), greaterThan(lengthsAtUnitStarts.last));
      },
    );

    test(
      'Flutter schedule logs both attempts of a repeated pair with kept flags '
      '(Mutation: log only the returned pair)',
      () async {
        // Mutation: log only the returned pair.
        final Directory tmp = Directory.systemTemp.createTempSync(
          'rc_rss_flutter_log_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));

        const int mib = 1024 * 1024;
        const String id = 'flutter_small_view_first_build';
        // Attempt index 1 is round 2's first attempt (busy -> repeated).
        final CpuUnitRunner runner = CpuUnitRunner(
          clock: _AttemptScriptedClock(
            launches: 2,
            foreignCoresOf: (int k) => k == 1 ? 4.0 : 0.5,
          ),
          topProcesses: () => const <String>[],
        );

        int round2Calls = 0;
        int planFour(
          String targetId,
          List<WorkerRoundPayload> ref,
          List<WorkerRoundPayload> cand,
        ) => 4;

        Future<WorkerRoundPayload> invokeSide(
          String targetId,
          ComparisonSide side, {
          required bool isWarmup,
          required int roundNumber,
        }) async {
          final int rss;
          if (isWarmup) {
            rss = 999 * mib;
          } else if (roundNumber == 2 && round2Calls++ < 2) {
            // Discarded first attempt of round 2 (cand -> ref).
            rss = side == ComparisonSide.candidate ? 500 * mib : 150 * mib;
          } else {
            rss = side == ComparisonSide.candidate ? 162 * mib : 150 * mib;
          }
          return WorkerRoundPayload(
            suite: 'flutter',
            maxRssBytes: rss + 4096,
            samples: <WorkloadRoundSample>[
              WorkloadRoundSample(
                id: targetId,
                label: targetId,
                medianUs: 1000.0,
                samplesUs: const <double>[1000.0],
                peakRssBytes: rss,
              ),
            ],
          );
        }

        final ({
          Map<String, List<WorkerRoundPayload>> referenceByTarget,
          Map<String, List<WorkerRoundPayload>> candidateByTarget,
        })
        executed = await runTwoStageInterleavedSchedule<WorkerRoundPayload>(
          suite: 'flutter',
          targetIds: const <String>[id],
          initialRounds: 4,
          cpu: runner,
          rssLog: RssSampleLog.inRunDir(tmp.path),
          plannedRounds: planFour,
          invokeSide: invokeSide,
        );

        final List<RssSample> samples = readRssSampleLog(
          '${tmp.path}/$rssSamplesFileName',
        );
        // 4 rounds * 2 sides + 2 launches from repeated round 2 = 10 lines.
        expect(samples, hasLength(10));
        for (int i = 0; i < samples.length; i++) {
          expect(samples[i].launch, i);
          expect(samples[i].suite, 'flutter');
          expect(samples[i].workload, id);
          expect(samples[i].slot, isNull);
          expect(samples[i].rotation, isNull);
          expect(samples[i].peakRssBytes, isNot(999 * mib));
        }

        final List<(int?, int, bool, String, int)> summary =
            <(int?, int, bool, String, int)>[
              for (final RssSample s in samples)
                (s.round, s.attempt, s.kept, s.side, s.position),
            ];
        expect(summary, <(int?, int, bool, String, int)>[
          (1, 1, true, 'ref', 0),
          (1, 1, true, 'cand', 1),
          (2, 1, false, 'cand', 0),
          (2, 1, false, 'ref', 1),
          (2, 2, true, 'cand', 0),
          (2, 2, true, 'ref', 1),
          (3, 1, true, 'ref', 0),
          (3, 1, true, 'cand', 1),
          (4, 1, true, 'cand', 0),
          (4, 1, true, 'ref', 1),
        ]);
        expect(samples[2].unit, '$id r2');
        expect(samples[2].peakRssBytes, 500 * mib);
        expect(samples[4].unit, '$id r2');
        expect(samples[4].peakRssBytes, 162 * mib);

        final ({
          List<WorkloadComparisonResult> workloads,
          List<RssComparisonResult> rssChecks,
        })
        aggregated = aggregateFlutterWorkloadRounds(
          workloads: const <FlutterWorkloadDescriptor>[
            FlutterWorkloadDescriptor(id: id, label: 'Small view'),
          ],
          referencePayloadsByWorkload: executed.referenceByTarget,
          candidatePayloadsByWorkload: executed.candidateByTarget,
        );
        expect(aggregated.rssChecks.single.verdict, WorkloadVerdict.pass);
        expect(aggregated.rssChecks.single.referencePeakRssBytes, 150 * mib);
        expect(aggregated.rssChecks.single.candidatePeakRssBytes, 162 * mib);
        expect(aggregated.rssChecks.single.ratio, closeTo(1.08, 1e-6));
      },
    );

    test(
      'blocking core RSS prints per-side spread while passing rows match '
      '(Mutation: drop spread lines, or print them for passing rows)',
      () async {
        // Mutation: drop the spread lines; print them for passing rows.
        final Directory tmp = Directory.systemTemp.createTempSync(
          'rc_rss_spread_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));

        const int mib = 1024 * 1024;
        const int halfMib = 512 * 1024;
        int hBlocksSeen = 0;
        int bBlocksSeen = 0;

        Future<WorkerRoundPayload> invoke({
          required String side,
          required int slot,
          String? workload,
        }) async {
          if (workload == null) {
            return const WorkerRoundPayload(
              suite: 'core',
              maxRssBytes: 32 * mib,
              samples: <WorkloadRoundSample>[],
            );
          }
          int rss = 40 * mib;
          if (workload == 'rss_blocks') {
            if (side == 'H') {
              final int idx = hBlocksSeen++;
              if (idx == 0) {
                rss = 40 * mib;
              } else if (idx == 7) {
                rss = 62 * mib + halfMib;
              } else {
                rss = 45 * mib;
              }
            } else if (side == 'B') {
              final int idx = bBlocksSeen++;
              if (idx == 0) {
                rss = 30 * mib;
              } else if (idx == 11) {
                rss = 35 * mib + halfMib;
              } else {
                rss = 32 * mib;
              }
            } else {
              rss = 32 * mib;
            }
          }
          return WorkerRoundPayload(
            suite: 'core',
            maxRssBytes: rss,
            samples: <WorkloadRoundSample>[
              WorkloadRoundSample(
                id: workload,
                label: workload,
                medianUs: 100.0,
                samplesUs: const <double>[100.0],
                peakRssBytes: rss,
              ),
            ],
          );
        }

        final List<CoreLayoutResult> results = await runLayoutSuite(
          purpose: LayoutPurpose.card,
          workloads: const <String>['rss_blocks', 'rss_passes'],
          gated: const <String>{'rss_blocks', 'rss_passes'},
          aotRuntime: 'dartaotruntime',
          aotPathOf: (String side, int slot) => '/run/$side/L$slot.aot',
          countWork: _zeroWork(LayoutPurpose.card),
          rssLog: RssSampleLog.inRunDir(tmp.path),
          invoke: invoke,
        );

        final List<RssSample> logged = readRssSampleLog(
          '${tmp.path}/$rssSamplesFileName',
        );
        int launchAt(String side, int index) {
          return logged
              .where(
                (RssSample s) => s.workload == 'rss_blocks' && s.side == side,
              )
              .elementAt(index)
              .launch;
        }

        final int expectedHLaunch = launchAt('H', 7);
        final int expectedBLaunch = launchAt('B', 11);

        final CoreLayoutResult blocked = results.firstWhere(
          (CoreLayoutResult r) => r.id == 'rss_blocks',
        );
        final CoreLayoutResult passed = results.firstWhere(
          (CoreLayoutResult r) => r.id == 'rss_passes',
        );
        expect(blocked.decision.rssBlocks, isTrue);
        expect(passed.decision.rssBlocks, isFalse);

        final Map<String, Object?> blockedJson = blocked.toJson();
        final Map<String, Object?> spreadJson =
            blockedJson['rssSpread']! as Map<String, Object?>;
        expect(spreadJson['H'], <String, Object?>{
          'n': 56,
          'minBytes': 40 * mib,
          'medianBytes': 45 * mib,
          'maxBytes': 62 * mib + halfMib,
          'maxLaunch': expectedHLaunch,
        });
        expect(spreadJson['B'], <String, Object?>{
          'n': 56,
          'minBytes': 30 * mib,
          'medianBytes': 32 * mib,
          'maxBytes': 35 * mib + halfMib,
          'maxLaunch': expectedBLaunch,
        });

        final String text = GateRunReport(
          purpose: LayoutPurpose.card,
          hostSummary: 'Test Host',
          runDir: tmp.path,
          core: results,
        ).formatText(referenceSummary: 'r', candidateSummary: 'c');

        expect(
          text,
          contains(
            '    RSS H/B 1.406x (> 1.10)\n'
            '      H: n=56 min 40.0 MiB median 45.0 MiB max 62.5 MiB '
            '(launch $expectedHLaunch)\n'
            '      B: n=56 min 30.0 MiB median 32.0 MiB max 35.5 MiB '
            '(launch $expectedBLaunch)\n',
          ),
        );
        expect(
          text,
          contains(
            'rss_passes                                   gated    n=25  PASS\n'
            '    time  H/R 1.0000x [1.0000x] mean-of-logs 1.0000x  '
            'H/B 1.0000x [1.0000x] mean-of-logs 1.0000x  '
            'B/R 1.0000x [1.0000x] mean-of-logs 1.0000x  '
            "R'/R 1.0000x [1.0000x] mean-of-logs 1.0000x\n"
            "    work  H/R +0.000%  H/B +0.000%  B/R +0.000%  R'/R +0.000%\n"
            '    RSS H/B 1.000x\n'
            'Core verdict: BLOCK\n',
          ),
        );
        expect(text, contains('RSS log:   ${tmp.path}/$rssSamplesFileName'));
        expect(text, contains('${tmp.path}/$rssSamplesFileName'));
        expect(
          GateRunReport(
            purpose: LayoutPurpose.card,
            hostSummary: 'Test Host',
            core: results,
          ).limitations.first,
          contains('$rssSamplesFileName in the run directory'),
        );
      },
    );
  });
}
