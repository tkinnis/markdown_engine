import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'counted_workloads.dart';
import 'pooled_verdict.dart';

/// Runs the counted worker [aotPath] on [workload] once and returns its
/// [TimedWork]; injectable in tests.
typedef CountedWorkerRunner = Future<TimedWork> Function(
  String aotPath,
  String workload,
);

/// The default [CountedWorkerRunner]: runs [aotRuntime] on the build with
/// `--workload` and `--out` (in [tmpDir]) plus [extraArgs], and reads the
/// worker's JSON back.
CountedWorkerRunner processCountedWorkerRunner({
  required String aotRuntime,
  required String tmpDir,
  List<String> extraArgs = const <String>[],
}) {
  int call = 0;
  return (String aotPath, String workload) async {
    final String out = '$tmpDir/count_${call++ % 4}.json';
    final ProcessResult res = await Process.run(aotRuntime, <String>[
      aotPath,
      '--workload=$workload',
      '--out=$out',
      ...extraArgs,
    ]);
    if (res.exitCode != 0) {
      throw StateError(
        'Count worker exited with ${res.exitCode} ($aotPath '
        '--workload=$workload):\n${res.stdout}\n${res.stderr}',
      );
    }
    final File f = File(out);
    final Map<String, Object?> json =
        jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    f.deleteSync();
    final Map<String, Object?> sample =
        (json['samples']! as List<Object?>).single! as Map<String, Object?>;
    return checkedTimedWork(
      TimedWork.fromSampleJson(sample),
      aotPath: aotPath,
      workload: workload,
    );
  };
}

/// [work] when it holds at least one timed sample, a positive op count per
/// sample and a positive instruction count in every sample; otherwise
/// throws, so a counter that read nothing (no counts in the JSON, or a zero
/// read where the performance counters are unavailable) stops the run with
/// an error instead of passing as the same work.
TimedWork checkedTimedWork(
  TimedWork? work, {
  required String aotPath,
  required String workload,
}) {
  if (work == null ||
      work.opsPerSample <= 0 ||
      work.sampleInstructions.isEmpty) {
    throw StateError(
      'Count worker $aotPath recorded no timed counts for $workload '
      '(built without -D$countDefineName=true?).',
    );
  }
  for (int s = 0; s < work.sampleInstructions.length; s++) {
    if (work.sampleInstructions[s] <= 0) {
      throw StateError(
        'Count worker $aotPath read ${work.sampleInstructions[s]} retired '
        'instructions in timed sample $s (${work.opsPerSample} ops) for '
        '$workload: the instruction counter is not available on this host.',
      );
    }
  }
  return work;
}

/// The define that turns the counter on.
const String countDefineName = 'release_compare.timed_rusage';

/// The pooled log delta of timed instructions per op for each of [pairs]
/// (numerator, denominator) on [workload]: each side's count build of
/// slots `0` to [slots] `- 1` ([aotOf]) runs [rounds] times through [run],
/// round by round across the sides (every side's round `r` before any
/// side's round `r + 1`), so a burst of foreign load reaches every side.
/// One run's figure is [TimedWork.instructionsPerOp], the median over its
/// timed samples; a side's per-op count at a layout is the mean over the
/// rounds, a layout's delta is the log ratio of the pair's per-op counts,
/// and the pool is the mean over the layouts. The same pool of each run's
/// [TimedWork.meanInstructionsPerOp] is reported beside it.
Future<Map<String, WorkDelta>> measureInstructionDelta({
  required String Function(String side, int slot) aotOf,
  required List<(String, String)> pairs,
  required String workload,
  required CountedWorkerRunner run,
  int slots = workCountSlots,
  int rounds = workCountRounds,
}) async {
  final List<String> sides = <String>{
    for (final (String, String) p in pairs) ...<String>[p.$1, p.$2],
  }.toList(growable: false);
  final Map<String, List<double>> perOp = <String, List<double>>{
    for (final String side in sides) side: <double>[],
  };
  final Map<String, List<double>> meanPerOp = <String, List<double>>{
    for (final String side in sides) side: <double>[],
  };
  for (int slot = 0; slot < slots; slot++) {
    final Map<String, double> sum = <String, double>{
      for (final String side in sides) side: 0.0,
    };
    final Map<String, double> meanSum = <String, double>{
      for (final String side in sides) side: 0.0,
    };
    for (int r = 0; r < rounds; r++) {
      for (final String side in sides) {
        final TimedWork work = await run(aotOf(side, slot), workload);
        sum[side] = sum[side]! + work.instructionsPerOp;
        meanSum[side] = meanSum[side]! + work.meanInstructionsPerOp;
      }
    }
    for (final String side in sides) {
      perOp[side]!.add(sum[side]! / rounds);
      meanPerOp[side]!.add(meanSum[side]! / rounds);
    }
  }
  List<double> logRatios(Map<String, List<double>> of, (String, String) p) =>
      <double>[
        for (int slot = 0; slot < slots; slot++)
          math.log(of[p.$1]![slot]) - math.log(of[p.$2]![slot]),
      ];
  double mean(List<double> v) =>
      v.reduce((double a, double b) => a + b) / v.length;
  return <String, WorkDelta>{
    for (final (String, String) p in pairs)
      '${p.$1}/${p.$2}': () {
        final List<double> per = logRatios(perOp, p);
        final List<double> meanPer = logRatios(meanPerOp, p);
        return WorkDelta(
          logDelta: mean(per),
          perLayout: per,
          meanLogDelta: mean(meanPer),
          meanPerLayout: meanPer,
        );
      }(),
  };
}
