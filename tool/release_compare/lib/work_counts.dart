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

/// The rows whose count workers run with extra runtime flags, and those
/// flags; every other row's count worker runs with none. A listed row's
/// run figure is [steadyRunFigure].
///
/// `core_incremental_first_edit_only` keeps 8 prepared documents alive that
/// its timed edits do not own, so with the default young generation the
/// scavenges that copy them land inside counted samples on some builds and
/// not on others. With a 512 MB new space no scavenge lands in a counted
/// sample: the row's work excludes GC, and its allocation shows only
/// through the RSS bound. Every other row counts its own GC as work.
const Map<String, List<String>> countRuntimeFlags = <String, List<String>>{
  'core_incremental_first_edit_only': <String>['--new_gen_semi_max_size=512'],
};

/// For a row in [countRuntimeFlags], the trailing counted samples a run's
/// figure is taken from. The large new space leaves a first-touch step: the
/// samples before the run's last scavenge cost about 1.4 times those after
/// it, and the step falls at a sample that depends on the build (5 of 15
/// high on one build, 8 on another), so a median over all 15 samples lands
/// on either side of it. The last 7 of 15 lie after the step.
const int steadySampleCount = 7;

/// A listed row's run figure: the median of the last [steadySampleCount]
/// samples' instructions per op; their spread, the largest distance of one
/// of them from that median as a fraction of it; and whether the step was
/// seen, that is whether some sample before them lies more than
/// [steadySpreadLimit] above that median. Throws when the run has fewer
/// samples, so the run stops with an error.
({double perOp, double spread, bool stepSeen}) steadyRunFigure(TimedWork work) {
  final List<double> all = work.sampleInstructionsPerOp;
  if (all.length < steadySampleCount) {
    throw StateError(
      'A steady work figure needs $steadySampleCount counted samples '
      '(got ${all.length}).',
    );
  }
  final List<double> steady = all.sublist(all.length - steadySampleCount)
    ..sort();
  final int mid = steady.length >> 1;
  final double median = steady.length.isOdd
      ? steady[mid]
      : (steady[mid - 1] + steady[mid]) * 0.5;
  double spread = 0.0;
  for (final double v in steady) {
    spread = math.max(spread, (v - median).abs() / median);
  }
  bool stepSeen = false;
  for (int i = 0; i < all.length - steadySampleCount; i++) {
    if (all[i] > median * (1.0 + steadySpreadLimit)) {
      stepSeen = true;
    }
  }
  return (perOp: median, spread: spread, stepSeen: stepSeen);
}

/// The arguments of one count worker run: [countRuntimeFlags] of
/// [workload] (runtime flags, before the snapshot), then [aotPath],
/// `--workload`, `--out` and [extraArgs].
List<String> countWorkerArgs({
  required String aotPath,
  required String workload,
  required String outPath,
  List<String> extraArgs = const <String>[],
}) => <String>[
  ...?countRuntimeFlags[workload],
  aotPath,
  '--workload=$workload',
  '--out=$outPath',
  ...extraArgs,
];

/// The default [CountedWorkerRunner]: runs [aotRuntime] with
/// [countWorkerArgs] (the output in [tmpDir]) and reads the worker's JSON
/// back.
CountedWorkerRunner processCountedWorkerRunner({
  required String aotRuntime,
  required String tmpDir,
  List<String> extraArgs = const <String>[],
}) {
  int call = 0;
  return (String aotPath, String workload) async {
    final String out = '$tmpDir/count_${call++ % 4}.json';
    final ProcessResult res = await Process.run(
      aotRuntime,
      countWorkerArgs(
        aotPath: aotPath,
        workload: workload,
        outPath: out,
        extraArgs: extraArgs,
      ),
    );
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
/// [TimedWork.meanInstructionsPerOp] (over all samples) is reported beside
/// it. For a row in [countRuntimeFlags] a run's figure is
/// [steadyRunFigure] instead, and each pair carries the largest steady
/// spread of its two sides' runs and whether a run of either side did not
/// see the step. In a [tiny] run, a listed row's run with fewer than
/// [steadySampleCount] samples takes the full-sample median instead, and
/// the pair says so; outside a tiny run such a run stops with an error.
Future<Map<String, WorkDelta>> measureInstructionDelta({
  required String Function(String side, int slot) aotOf,
  required List<(String, String)> pairs,
  required String workload,
  required CountedWorkerRunner run,
  int slots = workCountSlots,
  int rounds = workCountRounds,
  bool tiny = false,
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
  final bool steady = countRuntimeFlags.containsKey(workload);
  final Map<String, double> spread = <String, double>{
    for (final String side in sides) side: 0.0,
  };
  final Set<String> stepMissing = <String>{};
  bool fullSample = false;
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
        if (steady &&
            tiny &&
            work.sampleInstructions.length < steadySampleCount) {
          fullSample = true;
          sum[side] = sum[side]! + work.instructionsPerOp;
        } else if (steady) {
          final ({double perOp, double spread, bool stepSeen}) f =
              steadyRunFigure(work);
          sum[side] = sum[side]! + f.perOp;
          spread[side] = math.max(spread[side]!, f.spread);
          if (!f.stepSeen) {
            stepMissing.add(side);
          }
        } else {
          sum[side] = sum[side]! + work.instructionsPerOp;
        }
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
          steadySpread: steady && !fullSample
              ? math.max(spread[p.$1]!, spread[p.$2]!)
              : null,
          stepMissing: stepMissing.contains(p.$1) || stepMissing.contains(p.$2),
          fullSampleFallback: steady && fullSample,
        );
      }(),
  };
}
