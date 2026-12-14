import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'core_workloads.dart';

/// Whether the counted worker reads the process's retired instructions and
/// cycles (macOS `proc_pid_rusage`, `RUSAGE_INFO_V4`) around each timed
/// sample. Off by default (`-Drelease_compare.timed_rusage=true` turns it on).
///
/// Only the count builds' worker imports this library, so the timed binaries
/// carry none of this code and `core_workloads.dart` is unchanged by it.
const bool kTimedRusage = bool.fromEnvironment('release_compare.timed_rusage');

/// The timed-region counts of one workload in a counted worker: each timed
/// sample's retired instructions and cycles.
final class TimedWork {
  /// Creates a [TimedWork].
  const TimedWork({
    required this.opsPerSample,
    required this.sampleInstructions,
    required this.sampleCycles,
  });

  /// Reads the counts a counted worker adds to a sample's JSON; `null` when
  /// the sample has none (a timed worker, or a counted one built without
  /// [kTimedRusage]).
  static TimedWork? fromSampleJson(Map<String, Object?> json) {
    final num? ops = json['timedOpsPerSample'] as num?;
    final List<Object?>? instructions =
        json['timedSampleInstructions'] as List<Object?>?;
    final List<Object?>? cycles = json['timedSampleCycles'] as List<Object?>?;
    if (ops == null || instructions == null || cycles == null) {
      return null;
    }
    return TimedWork(
      opsPerSample: ops.toInt(),
      sampleInstructions: <int>[
        for (final Object? v in instructions) (v! as num).toInt(),
      ],
      sampleCycles: <int>[for (final Object? v in cycles) (v! as num).toInt()],
    );
  }

  /// Operations timed in each sample (`batch × divisor`).
  final int opsPerSample;

  /// Retired instructions of the process inside each timed sample, in
  /// sample order.
  final List<int> sampleInstructions;

  /// Cycles of the process inside each timed sample, in sample order.
  final List<int> sampleCycles;

  /// Each timed sample's instructions per operation, in sample order.
  List<double> get sampleInstructionsPerOp => <double>[
    for (final int i in sampleInstructions) i / opsPerSample,
  ];

  /// Instructions per timed operation: the median over the timed samples of
  /// each sample's instructions per operation, so the work of a rare GC
  /// pause that lands inside one sample does not count.
  double get instructionsPerOp {
    final List<double> sorted = sampleInstructionsPerOp..sort();
    return _medianOfSorted(sorted);
  }

  /// The mean over the timed samples of each sample's instructions per
  /// operation, reported beside [instructionsPerOp] and never judged.
  double get meanInstructionsPerOp {
    final List<double> v = sampleInstructionsPerOp;
    return v.isEmpty ? 0.0 : v.reduce((double a, double b) => a + b) / v.length;
  }

  /// The JSON keys a counted worker adds to each sample.
  Map<String, Object?> toJson() => <String, Object?>{
    'timedOpsPerSample': opsPerSample,
    'timedSampleInstructions': sampleInstructions,
    'timedSampleCycles': sampleCycles,
  };
}

/// Builds the workloads one worker can run; `--tiny` passes [tiny].
typedef CoreWorkloadCatalog = List<CoreWorkloadSpec> Function({bool tiny});

/// CLI entrypoint of the count builds' worker: [runCoreWorkloadsWorkerMain]'s
/// arguments and output, with each sample's JSON carrying [TimedWork]'s keys
/// in a build with [kTimedRusage] on, over the workloads of [catalog] (the
/// core rows unless a count build names another list). Returns the process
/// exit code.
int runCountedWorkerMain(
  List<String> args, {
  CoreWorkloadCatalog catalog = buildCoreWorkloadSpecs,
}) {
  final CoreWorkerCliOptions options;
  try {
    options = parseCoreWorkerArgs(args);
  } on FormatException catch (e) {
    stderr.writeln('ERROR: ${e.message}');
    return 2;
  }
  if (options.help) {
    stdout.writeln(coreWorkerUsage);
    return 0;
  }
  final List<CoreWorkloadSpec> selected;
  try {
    selected = selectCoreWorkloads(
      catalog(tiny: options.tiny),
      workloadIds: options.workloadIds,
    );
  } on ArgumentError catch (e) {
    stderr.writeln('ERROR: ${e.message}');
    return 2;
  }
  ({WorkerRoundPayload payload, Map<String, TimedWork> work}) round =
      executeCountedCoreWorkloadsRound(
        selected,
        enforceHeavySampleFloor: !options.tiny,
      );
  for (int r = 1; r < options.repeat; r++) {
    round = executeCountedCoreWorkloadsRound(
      selected,
      enforceHeavySampleFloor: !options.tiny,
    );
  }
  final Map<String, Object?> json = round.payload.toJson();
  json['samples'] = <Object?>[
    for (final Object? s in json['samples']! as List<Object?>)
      <String, Object?>{
        ...s! as Map<String, Object?>,
        ...?round.work[(s as Map<String, Object?>)['id']]?.toJson(),
      },
  ];
  final String encoded = const JsonEncoder.withIndent('  ').convert(json);
  final String? outPath = options.outPath;
  if (outPath != null && outPath.isNotEmpty) {
    File(outPath).writeAsStringSync('$encoded\n');
  } else {
    stdout.writeln(encoded);
  }
  return 0;
}

/// Runs [workloads] as [executeCoreWorkloadsRound] does, each through the
/// counted copy of the timed loop, and returns the payload with each
/// workload's [TimedWork] (empty without [kTimedRusage]).
({WorkerRoundPayload payload, Map<String, TimedWork> work})
executeCountedCoreWorkloadsRound(
  List<CoreWorkloadSpec> workloads, {
  bool enforceHeavySampleFloor = true,
}) {
  final List<WorkloadRoundSample> samples = <WorkloadRoundSample>[];
  final Map<String, TimedWork> work = <String, TimedWork>{};
  int sink = 0;
  for (final CoreWorkloadSpec spec in workloads) {
    final (
      WorkloadRoundSample sample,
      TimedWork? counted,
      int specSink,
    ) = _runCountedCoreSpec(
      spec,
      enforceHeavySampleFloor: enforceHeavySampleFloor,
    );
    sink ^= specSink;
    samples.add(sample);
    if (counted != null) {
      work[spec.id] = counted;
    }
  }
  if (sink == -1) {
    stderr.writeln('unreachable sink guard: $sink');
  }
  return (
    payload: WorkerRoundPayload(
      suite: 'core',
      maxRssBytes: ProcessInfo.maxRss,
      samples: samples,
      timerFrequency: Stopwatch().frequency,
    ),
    work: work,
  );
}

/// The timed loop of `core_workloads.dart`'s `_runIsolatedCoreSpec` with the
/// [kTimedRusage] reads around each timed sample; a test pins that the two
/// differ in nothing else.
@pragma('vm:never-inline')
(WorkloadRoundSample, TimedWork?, int) _runCountedCoreSpec(
  CoreWorkloadSpec spec, {
  required bool enforceHeavySampleFloor,
}) {
  final int Function() op = spec.buildOperation();
  final void Function()? prepare = spec.prepareSample;
  int sink = 0;
  for (int w = 0; w < spec.warmupSamples; w++) {
    prepare?.call();
    for (int i = 0; i < spec.batchIterations; i++) {
      sink ^= op();
    }
  }

  final Stopwatch sw = Stopwatch();
  int startInstructions = 0;
  int startCycles = 0;
  final List<int> sampleInstructions = <int>[];
  final List<int> sampleCycles = <int>[];
  final List<double> perUnitUs = <double>[];
  final int denom = spec.batchIterations * spec.unitDivisor;
  final double usPerTick = 1e6 / Stopwatch().frequency;
  int targetSamples = spec.samples;
  for (int s = 0; s < targetSamples; s++) {
    prepare?.call();
    if (kTimedRusage) {
      _TimedRusage.read();
      startInstructions = _TimedRusage.instructions;
      startCycles = _TimedRusage.cycles;
    }
    sw
      ..reset()
      ..start();
    for (int i = 0; i < spec.batchIterations; i++) {
      sink ^= op();
    }
    sw.stop();
    if (kTimedRusage) {
      _TimedRusage.read();
      sampleInstructions.add(_TimedRusage.instructions - startInstructions);
      sampleCycles.add(_TimedRusage.cycles - startCycles);
    }
    final double elapsedUs = sw.elapsedTicks * usPerTick;
    if (enforceHeavySampleFloor &&
        elapsedUs > heavyWorkloadSampleThresholdUs &&
        targetSamples < minHeavyWorkloadSamples) {
      targetSamples = minHeavyWorkloadSamples;
    }
    perUnitUs.add(elapsedUs / denom);
  }

  final List<double> inOrder = List<double>.unmodifiable(
    perUnitUs.map(_roundTiming),
  );
  perUnitUs.sort();
  final double medianUs = _medianOfSorted(perUnitUs);
  return (
    WorkloadRoundSample(
      id: spec.id,
      label: spec.label,
      medianUs: _roundTiming(medianUs),
      sampleCount: perUnitUs.length,
      peakRssBytes: ProcessInfo.maxRss,
      samplesUs: inOrder,
    ),
    kTimedRusage
        ? TimedWork(
            opsPerSample: denom,
            sampleInstructions: sampleInstructions,
            sampleCycles: sampleCycles,
          )
        : null,
    sink,
  );
}

double _medianOfSorted(List<double> sorted) {
  if (sorted.isEmpty) {
    return 0.0;
  }
  final int mid = sorted.length >> 1;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

double _roundTiming(double us) {
  if (us < 10.0) {
    return (us * 10000.0).roundToDouble() / 10000.0;
  }
  return (us * 100.0).roundToDouble() / 100.0;
}

abstract final class _TimedRusage {
  static final ffi.DynamicLibrary _lib = ffi.DynamicLibrary.process();
  static final int Function(int, int, ffi.Pointer<ffi.Uint64>) _rusage = _lib
      .lookupFunction<
        ffi.Int32 Function(ffi.Int32, ffi.Int32, ffi.Pointer<ffi.Uint64>),
        int Function(int, int, ffi.Pointer<ffi.Uint64>)
      >('proc_pid_rusage');
  static final ffi.Pointer<ffi.Uint64> _buf = _lib
      .lookupFunction<
        ffi.Pointer<ffi.Uint64> Function(ffi.Size),
        ffi.Pointer<ffi.Uint64> Function(int)
      >('malloc')(304);
  static int instructions = 0;
  static int cycles = 0;

  static void read() {
    if (_rusage(pid, 4, _buf) != 0) {
      throw StateError('proc_pid_rusage failed');
    }
    instructions = _buf[31];
    cycles = _buf[32];
  }
}
