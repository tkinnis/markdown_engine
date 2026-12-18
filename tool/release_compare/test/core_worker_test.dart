import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  group('Core worker: --repeat, untimed prepare, tick timing, new workloads', () {
    test(
      '--repeat=N runs the selected workloads N times on the same path and writes the last payload '
      '(Mutation: ignore --repeat, or run the round once more than requested)',
      () {
        // Mutation: ignore --repeat, or run the round once more than requested.
        expect(parseCoreWorkerArgs(const <String>[]).repeat, 1);
        expect(parseCoreWorkerArgs(const <String>['--repeat=4']).repeat, 4);
        expect(parseCoreWorkerArgs(const <String>['--repeat', '3']).repeat, 3);
        expect(
          () => parseCoreWorkerArgs(const <String>['--repeat=0']),
          throwsFormatException,
        );

        final Directory tmp = Directory.systemTemp.createTempSync('rc_repeat_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final List<List<String>> calls = <List<String>>[];
        int round = 0;
        final int code = runCoreWorkloadsWorkerMain(
          <String>[
            '--workload=core_streaming_50_chunks',
            '--tiny',
            '--repeat=3',
            '--out=${tmp.path}/o.json',
          ],
          executeRound:
              (
                List<CoreWorkloadSpec> workloads, {
                required bool enforceHeavySampleFloor,
              }) {
                calls.add(<String>[
                  for (final CoreWorkloadSpec w in workloads) w.id,
                ]);
                round++;
                return WorkerRoundPayload(
                  suite: 'core',
                  maxRssBytes: round,
                  samples: const <WorkloadRoundSample>[],
                );
              },
        );
        expect(code, 0);
        expect(calls, hasLength(3));
        expect(
          calls.every(
            (List<String> c) => c.length == 1 && c.single == calls.first.single,
          ),
          isTrue,
        );
        final Map<String, Object?> written = jsonDecode(
          File('${tmp.path}/o.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect(written['maxRssBytes'], 3);
      },
    );

    test('prepareSample runs before every warmup and timed sample, outside the stopwatch '
        '(Mutation: run prepareSample inside the timed region, or skip it before warmups)', () {
      // Mutation: run prepareSample inside the timed region, or skip it
      // before warmups.
      int prepares = 0;
      int opsSincePrepare = -1;
      final List<int> batchSizes = <int>[];
      final CoreWorkloadSpec spec = CoreWorkloadSpec(
        id: 'prepare_probe',
        label: 'Prepare probe',
        warmupSamples: 2,
        samples: 5,
        batchIterations: 3,
        prepareSample: () {
          if (opsSincePrepare >= 0) {
            batchSizes.add(opsSincePrepare);
          }
          prepares++;
          opsSincePrepare = 0;
          final Stopwatch spin = Stopwatch()..start();
          while (spin.elapsedMicroseconds < 20000) {}
        },
        buildOperation: () => () {
          opsSincePrepare++;
          return opsSincePrepare;
        },
      );
      final WorkloadRoundSample sample = runCoreWorkloadSpec(
        spec,
        enforceHeavySampleFloor: false,
      );
      expect(prepares, 2 + 5);
      expect(batchSizes, everyElement(3));
      // Each 20 ms prepare is untimed: every per-unit sample stays far below it.
      expect(sample.samplesUs, hasLength(5));
      expect(sample.samplesUs!.every((double us) => us < 2000.0), isTrue);
    });

    test('a core round records the Stopwatch frequency it timed with '
        '(Mutation: drop timerFrequency from the payload)', () {
      // Mutation: drop timerFrequency from the payload.
      final WorkerRoundPayload payload = executeCoreWorkloadsRound(
        selectCoreWorkloads(
          buildCoreWorkloadSpecs(tiny: true),
          workloadIds: const <String>['core_small_parse_html_gfm'],
        ),
        enforceHeavySampleFloor: false,
      );
      expect(payload.timerFrequency, Stopwatch().frequency);
      expect(
        WorkerRoundPayload.fromJson(payload.toJson()).timerFrequency,
        Stopwatch().frequency,
      );
    });

    test('the undiluted first-edit and streamed-then-edited workloads run, and only the streamed one is reported in card runs '
        '(Mutation: move streamed_then_edited streaming into prepareSample, or gate it in card runs)', () {
      // Mutation: move streamed_then_edited streaming into prepareSample, or
      // gate it in card runs.
      final List<CoreWorkloadSpec> specs = buildCoreWorkloadSpecs(tiny: true);
      final CoreWorkloadSpec firstEdit = specs.firstWhere(
        (CoreWorkloadSpec s) => s.id == 'core_incremental_first_edit_only',
      );
      final CoreWorkloadSpec streamed = specs.firstWhere(
        (CoreWorkloadSpec s) => s.id == 'core_streamed_then_edited',
      );
      expect(firstEdit.prepareSample, isNotNull);
      expect(streamed.prepareSample, isNull);
      expect(streamed.batchIterations, 1);
      expect(reportedInCard, <String>{'core_streamed_then_edited'});

      final WorkerRoundPayload payload = executeCoreWorkloadsRound(
        <CoreWorkloadSpec>[firstEdit, streamed],
        enforceHeavySampleFloor: false,
      );
      expect(payload.samples.map((WorkloadRoundSample s) => s.id), <String>[
        'core_incremental_first_edit_only',
        'core_streamed_then_edited',
      ]);
      for (final WorkloadRoundSample s in payload.samples) {
        expect(s.medianUs, greaterThan(0.0), reason: s.id);
      }
    });
    test('the three link-definition typing workloads run with their parity check, prepare each sample untimed, time one keystroke per op, and gate in card and release runs '
        '(Mutation: drop a link-definition workload, report one in card runs, or skip the per-sample prepare)', () {
      // Mutation: drop a link-definition workload, report one in card runs,
      // or skip the per-sample prepare.
      const List<String> ids = <String>[
        'core_incremental_linkdefs_suffix_paragraph',
        'core_incremental_linkdefs_suffix_blocks',
        'core_incremental_linkdefs_prefix',
      ];
      final List<CoreWorkloadSpec> specs = selectCoreWorkloads(
        buildCoreWorkloadSpecs(tiny: true),
        workloadIds: ids,
      );
      expect(specs.map((CoreWorkloadSpec s) => s.id), ids);
      for (final CoreWorkloadSpec s in specs) {
        expect(s.prepareSample, isNotNull, reason: s.id);
        expect(s.unitDivisor, 1, reason: s.id);
        expect(reportedInCard.contains(s.id), isFalse, reason: s.id);
      }
      final WorkerRoundPayload payload = executeCoreWorkloadsRound(
        specs,
        enforceHeavySampleFloor: false,
      );
      expect(payload.samples.map((WorkloadRoundSample s) => s.id), ids);
      for (final WorkloadRoundSample s in payload.samples) {
        expect(s.medianUs, greaterThan(0.0), reason: s.id);
      }
    });

    test('the streamed medium-document workload streams the medium document in 200 equal chunks per op, gates in card and release runs, and runs '
        '(Mutation: drop the workload, report it in card runs, or split the document into other chunks)', () {
      // Mutation: drop the workload, report it in card runs, or split the
      // document into other chunks.
      final List<CoreWorkloadSpec> specs = selectCoreWorkloads(
        buildCoreWorkloadSpecs(tiny: true),
        workloadIds: const <String>['core_medium_stream_200_chunks_gfm'],
      );
      expect(specs, hasLength(1));
      final CoreWorkloadSpec spec = specs.single;
      expect(spec.unitDivisor, 200);
      expect(spec.prepareSample, isNull);
      expect(reportedInCard.contains(spec.id), isFalse);
      final String source = buildMediumBenchmarkDocument();
      final List<String> chunks = equalStreamChunks(
        source,
        mediumStreamChunkCount,
      );
      expect(chunks, hasLength(200));
      expect(chunks.join(), source);
      expect(chunks.map((String c) => c.length).toSet(), <int>{
        source.length ~/ 200,
        source.length ~/ 200 + 1,
      });
      final WorkerRoundPayload payload = executeCoreWorkloadsRound(
        specs,
        enforceHeavySampleFloor: false,
      );
      expect(payload.samples.single.id, spec.id);
      expect(payload.samples.single.medianUs, greaterThan(0.0));
    });
  });
}
