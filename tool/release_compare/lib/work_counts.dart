import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'core_workloads.dart';
import 'counted_workloads.dart';
import 'pooled_verdict.dart';

/// Runs the counted worker [aotPath] on [workload] once and returns its
/// [TimedWork]; injectable in tests.
typedef CountedWorkerRunner = Future<TimedWork> Function(
  String aotPath,
  String workload,
);

/// Runs one worker process of side [side]'s layout [slot]: one workload, or
/// with [workload] `null` a `--tiny` all-workload warm run.
typedef LayoutWorkerInvoker = Future<WorkerRoundPayload> Function({
  required String side,
  required int slot,
  String? workload,
});

/// Semi-space capacity in MiB (`32`) to which core workers pin the Dart VM
/// young generation from isolate startup.
const int corePinnedNewGenSemiSizeMb = 32;

/// Semi-space capacity in MiB (`512`) to which count workers pin the Dart VM
/// young generation on `core_incremental_first_edit_only`.
const int firstEditCountNewGenSemiSizeMb = 512;

/// Builds the Dart VM runtime flags pinning both young-generation semi-space
/// bounds to [semiSizeMb] MiB before the snapshot path.
List<String> pinnedNewGenFlags(int semiSizeMb) {
  return List<String>.unmodifiable(<String>[
    '--new_gen_semi_initial_size=$semiSizeMb',
    '--new_gen_semi_max_size=$semiSizeMb',
  ]);
}

/// Default Dart VM runtime flags passed before the snapshot path on every
/// timed core worker launch and on every unlisted count worker launch.
final List<String> coreRuntimeFlags = pinnedNewGenFlags(
  corePinnedNewGenSemiSizeMb,
);

/// The rows whose count workers replace [coreRuntimeFlags] with a larger
/// pinned young generation, and those flags; every other row's count worker
/// uses [coreRuntimeFlags]. A listed row's run figure is [steadyRunFigure].
///
/// `core_incremental_first_edit_only` keeps 8 prepared documents alive that
/// its timed edits do not own, so at [corePinnedNewGenSemiSizeMb] MB the
/// scavenges and concurrent marking that trace them land across counted
/// samples. Pinning both semi-space bounds to
/// [firstEditCountNewGenSemiSizeMb] MB completes first-touch faults (samples
/// 0-1 at about 6 M instructions against 4.2 M after) and 2 scavenges at
/// [firstEditCountNewGenSemiSizeMb] MB before sample 8 (with zero
/// old-generation collections), leaving the trailing [steadySampleCount]
/// samples free of GC: the row's work excludes GC, and its allocation is
/// bounded only by peak RSS on the timed runs (at
/// [corePinnedNewGenSemiSizeMb] MB).
final Map<String, List<String>> countRuntimeFlags =
    Map<String, List<String>>.unmodifiable(<String, List<String>>{
      'core_incremental_first_edit_only': pinnedNewGenFlags(
        firstEditCountNewGenSemiSizeMb,
      ),
    });

/// For a row in [countRuntimeFlags], the trailing counted samples a run's
/// figure is taken from. At [firstEditCountNewGenSemiSizeMb] MB, samples 0-1
/// fault fresh pages at about 6 M instructions (about 1.4 times the 4.2 M
/// steady cost after recycling) and 2 scavenges complete before sample 8, so
/// the last 7 of 15 samples (samples 8..14) run in recycled semi-space pages
/// free of GC.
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

/// Builds the `dartaotruntime` argument vector for a core worker snapshot:
/// [runtimeFlags] ([coreRuntimeFlags] when omitted) before [aotPath], followed
/// by `--workload` (when [workload] is non-null), `--tiny` (when [tiny] is
/// `true`), `--repeat` (when [repeat] is non-null), `--out` (when [outPath] is
/// non-null), and [extraArgs].
List<String> coreWorkerArgs({
  required String aotPath,
  List<String>? runtimeFlags,
  String? workload,
  bool tiny = false,
  int? repeat,
  String? outPath,
  List<String> extraArgs = const <String>[],
}) => <String>[
  ...(runtimeFlags ?? coreRuntimeFlags),
  aotPath,
  if (workload != null) '--workload=$workload',
  if (tiny) '--tiny',
  if (repeat != null) '--repeat=$repeat',
  if (outPath != null) '--out=$outPath',
  ...extraArgs,
];

/// The arguments of one count worker run: [countRuntimeFlags] of [workload]
/// (or [coreRuntimeFlags] when unlisted) before [aotPath], then `--workload`,
/// `--out`, and [extraArgs].
List<String> countWorkerArgs({
  required String aotPath,
  required String workload,
  required String outPath,
  List<String> extraArgs = const <String>[],
}) => coreWorkerArgs(
  aotPath: aotPath,
  runtimeFlags: countRuntimeFlags[workload],
  workload: workload,
  outPath: outPath,
  extraArgs: extraArgs,
);

/// The arguments of one timed core layout worker launch: [coreRuntimeFlags]
/// before [aotPath], then `--workload` (when [workload] is non-null), `--tiny`
/// (for block warmups with [workload] `null`, or when [tiny] is `true`), and
/// `--out`.
List<String> layoutWorkerArgs({
  required String aotPath,
  required String outJsonPath,
  required String? workload,
  required bool tiny,
}) => coreWorkerArgs(
  aotPath: aotPath,
  workload: workload,
  tiny: workload == null || tiny,
  outPath: outJsonPath,
);

String _normalizeDirectoryPath(String rawPath) {
  final Directory dir = Directory(rawPath)..createSync(recursive: true);
  String normalized = Uri.file(dir.absolute.path).toFilePath();
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/// Launches [aotRuntime] with `workingDirectory` set to [runDir] (created if
/// absent and normalized to an absolute path), passing `<runDir>/[outFileName]`
/// to [argsBuilder], verifying exit code `0`, and reading and deleting that
/// JSON output file.
Future<Map<String, Object?>> runCoreWorkerProcess({
  required String aotRuntime,
  required String runDir,
  required String outFileName,
  required List<String> Function(String outPath) argsBuilder,
  required String workerLabel,
}) async {
  final String dir = _normalizeDirectoryPath(runDir);
  final String outPath = '$dir/$outFileName';
  final List<String> args = argsBuilder(outPath);
  final ProcessResult res = await Process.run(
    aotRuntime,
    args,
    workingDirectory: dir,
  );
  if (res.exitCode != 0) {
    throw StateError(
      '$workerLabel exited with ${res.exitCode} (${args.join(' ')}):\n'
      '${res.stdout}\n${res.stderr}',
    );
  }
  final File outFile = File(outPath);
  final Map<String, Object?> decoded =
      jsonDecode(outFile.readAsStringSync()) as Map<String, Object?>;
  outFile.deleteSync();
  return decoded;
}

/// The default [CountedWorkerRunner]: runs [aotRuntime] via
/// [runCoreWorkerProcess] in [runDir] with [countWorkerArgs] and reads the
/// worker's [TimedWork] back.
CountedWorkerRunner processCountedWorkerRunner({
  required String aotRuntime,
  required String runDir,
  List<String> extraArgs = const <String>[],
}) {
  int call = 0;
  return (String aotPath, String workload) async {
    final Map<String, Object?> json = await runCoreWorkerProcess(
      aotRuntime: aotRuntime,
      runDir: runDir,
      outFileName: 'count_${call++ % 4}.json',
      argsBuilder: (String outPath) => countWorkerArgs(
        aotPath: aotPath,
        workload: workload,
        outPath: outPath,
        extraArgs: extraArgs,
      ),
      workerLabel: 'Count worker',
    );
    final Map<String, Object?> sample =
        (json['samples']! as List<Object?>).single! as Map<String, Object?>;
    return checkedTimedWork(
      TimedWork.fromSampleJson(sample),
      aotPath: aotPath,
      workload: workload,
    );
  };
}

/// The default [LayoutWorkerInvoker]: runs [aotRuntime] via
/// [runCoreWorkerProcess] in [runDir] with [layoutWorkerArgs] and decodes the
/// worker's [WorkerRoundPayload].
LayoutWorkerInvoker processLayoutWorkerInvoker({
  required String aotRuntime,
  required String runDir,
  required String Function(String side, int slot) aotPathOf,
  required bool tiny,
}) {
  int call = 0;
  return ({required String side, required int slot, String? workload}) async {
    final String aotPath = aotPathOf(side, slot);
    final Map<String, Object?> decoded = await runCoreWorkerProcess(
      aotRuntime: aotRuntime,
      runDir: runDir,
      outFileName: 'out_${call++ % 4}.json',
      argsBuilder: (String outPath) => layoutWorkerArgs(
        aotPath: aotPath,
        outJsonPath: outPath,
        workload: workload,
        tiny: tiny,
      ),
      workerLabel: 'Core worker',
    );
    return WorkerRoundPayload.fromJson(decoded);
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
