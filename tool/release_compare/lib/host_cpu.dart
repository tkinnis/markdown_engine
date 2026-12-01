import 'dart:async';
import 'dart:ffi';
import 'dart:io';

/// Bound on CPU used outside the gate, in cores (`2.5`).
///
/// The quiet floor on the reference Mac plus the per-launch daemon work the
/// protocol itself causes is about `1.2`-`1.5` cores, and burners showed
/// absolute timings shifting from about `2.6` cores. Calibration may only
/// lower this bound.
const double defaultForeignCpuBoundCores = 2.5;

/// Length of the pre-flight foreign-CPU window.
const Duration defaultIdlePreflightWindow = Duration(seconds: 10);

/// Interval between pre-flight attempts under `--wait-for-idle`.
const Duration defaultIdleRetryInterval = Duration(seconds: 30);

/// CPU (core-seconds) that macOS launch daemons spend on each worker launch on
/// the gate's behalf; a unit's foreign reading is reduced by this amount per
/// launch it made.
const double perLaunchDaemonCoreSeconds = 0.05;

/// A unit whose foreign reading falls below this many cores is a measurement
/// error, not an idle host: the counters disagree about their units.
const double foreignSignGuardCores = -0.2;

/// Fraction of a suite's units that may stay over the bound after their
/// repeat before the run is VOID.
const double maxMarkedUnitFraction = 0.10;

/// Raw per-CPU tick counters (`user`, `system`, `idle`, `nice` for each CPU,
/// each a wrapping 32-bit count) with the gate's own CPU and a wall timestamp.
final class CpuSnapshot {
  /// Creates a [CpuSnapshot].
  const CpuSnapshot({
    required this.cpuTicks,
    required this.ticksPerSecond,
    required this.ownSeconds,
    required this.wallMicros,
  });

  /// `PROCESSOR_CPU_LOAD_INFO` tick counters, one `[user, system, idle, nice]`
  /// list per CPU.
  final List<List<int>> cpuTicks;

  /// Clock ticks per second (`sysconf(_SC_CLK_TCK)`).
  final int ticksPerSecond;

  /// The driver's own user plus system CPU, including reaped children
  /// (`RUSAGE_SELF` plus `RUSAGE_CHILDREN`), in seconds.
  final double ownSeconds;

  /// Monotonic wall time in microseconds.
  final int wallMicros;
}

/// Reads [CpuSnapshot]s; [read] returns `null` when the host cannot be
/// measured.
abstract interface class CpuClock {
  /// Takes a snapshot now, or returns `null` when unavailable.
  CpuSnapshot? read();
}

/// Delta of a wrapping 32-bit counter.
int wrappingDelta32(int before, int after) => (after - before) & 0xffffffff;

/// Host-wide busy CPU seconds between [a] and [b]: the user, system and nice
/// tick deltas of every CPU, each taken modulo 2^32 on its own counter.
///
/// Returns `null` when the two snapshots count a different number of CPUs,
/// because the counters then do not pair up.
double? busySecondsBetween(CpuSnapshot a, CpuSnapshot b) {
  if (a.cpuTicks.length != b.cpuTicks.length) {
    return null;
  }
  int busy = 0;
  for (int cpu = 0; cpu < a.cpuTicks.length; cpu++) {
    for (final int i in const <int>[0, 1, 3]) {
      busy += wrappingDelta32(a.cpuTicks[cpu][i], b.cpuTicks[cpu][i]);
    }
  }
  return busy / a.ticksPerSecond;
}

/// Raised when a unit's foreign reading is below [foreignSignGuardCores]: the
/// counters disagree about their units, so the guard cannot be trusted.
final class CpuUnitsError extends StateError {
  /// Creates a [CpuUnitsError].
  CpuUnitsError(super.message);
}

/// CPU used outside and inside the gate during one unit of work.
final class UnitCpu {
  /// Creates a [UnitCpu].
  const UnitCpu({
    required this.wallSeconds,
    required this.foreignCores,
    required this.ownCores,
    this.launches = 0,
  });

  /// Wall-clock length of the unit.
  final double wallSeconds;

  /// Mean cores busy outside the gate: (Δbusy − Δown − launch credit) / Δwall.
  final double foreignCores;

  /// Mean cores used by the gate itself.
  final double ownCores;

  /// Worker launches the unit made.
  final int launches;

  /// Serializes this unit to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'wallSeconds': _round3(wallSeconds),
    'foreignCores': _round3(foreignCores),
    'ownCores': _round3(ownCores),
    'launches': launches,
  };
}

/// Computes the [UnitCpu] between snapshots [a] and [b] for a unit that made
/// [launches] worker launches, or returns `null` when the snapshots count a
/// different number of CPUs (no reading).
///
/// Throws [CpuUnitsError] when foreign CPU comes out below
/// [foreignSignGuardCores].
UnitCpu? unitCpuBetween(CpuSnapshot a, CpuSnapshot b, {int launches = 0}) {
  final double wall = (b.wallMicros - a.wallMicros) / 1e6;
  final double own = b.ownSeconds - a.ownSeconds;
  final double? busy = busySecondsBetween(a, b);
  if (busy == null) {
    return null;
  }
  if (wall <= 0.0) {
    return UnitCpu(
      wallSeconds: 0.0,
      foreignCores: 0.0,
      ownCores: 0.0,
      launches: launches,
    );
  }
  final double foreign =
      (busy - own - perLaunchDaemonCoreSeconds * launches) / wall;
  if (foreign < foreignSignGuardCores) {
    throw CpuUnitsError(
      'Foreign CPU ${foreign.toStringAsFixed(2)} cores is below '
      '$foreignSignGuardCores: host busy ${busy.toStringAsFixed(3)} s against '
      'own ${own.toStringAsFixed(3)} s over ${wall.toStringAsFixed(3)} s.',
    );
  }
  return UnitCpu(
    wallSeconds: wall,
    foreignCores: foreign,
    ownCores: own / wall,
    launches: launches,
  );
}

/// The top five processes by CPU, from one `ps -A -o pid=,pcpu=,comm= -r`
/// snapshot, for naming foreign work on a repeat or a VOID.
List<String> topForeignProcesses() {
  try {
    final ProcessResult res = Process.runSync('ps', const <String>[
      '-A',
      '-o',
      'pid=,pcpu=,comm=',
      '-r',
    ]);
    if (res.exitCode != 0) {
      return const <String>[];
    }
    return (res.stdout as String)
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.isNotEmpty)
        .take(5)
        .toList(growable: false);
  } on ProcessException {
    return const <String>[];
  }
}

/// One unit of measured work and the CPU decision made for it.
final class CpuUnitRecord {
  /// Creates a [CpuUnitRecord].
  const CpuUnitRecord({
    required this.suite,
    required this.label,
    required this.cpu,
    this.firstAttempt,
    this.repeated = false,
    this.marked = false,
    this.topProcesses = const <String>[],
  });

  /// Suite identifier (`core` or `flutter`).
  final String suite;

  /// What the unit ran (for example `w r3` or `L7 rot1 w`).
  final String label;

  /// CPU of the kept attempt.
  final UnitCpu cpu;

  /// CPU of the first attempt when the unit was repeated.
  final UnitCpu? firstAttempt;

  /// Whether the unit ran a second time because the first was over the bound.
  final bool repeated;

  /// Whether the kept attempt was also over the bound.
  final bool marked;

  /// The top processes recorded when the unit was repeated.
  final List<String> topProcesses;

  /// Serializes this record to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'suite': suite,
    'label': label,
    ...cpu.toJson(),
    if (firstAttempt != null) 'firstAttempt': firstAttempt!.toJson(),
    'repeated': repeated,
    'marked': marked,
    if (topProcesses.isNotEmpty) 'topProcesses': topProcesses,
  };
}

/// Runs measured units under the CPU repeat rule and keeps their records.
///
/// A unit whose foreign CPU exceeds [boundCores] runs once more and the repeat
/// is kept; if the repeat is over too, it is kept and marked. The decision
/// reads CPU only: the unit's result is opaque here.
final class CpuUnitRunner {
  /// Creates a [CpuUnitRunner].
  CpuUnitRunner({
    this.clock,
    this.boundCores = defaultForeignCpuBoundCores,
    List<String> Function()? topProcesses,
    this.log,
  }) : _topProcesses = topProcesses ?? topForeignProcesses;

  /// Clock, or `null` when the host cannot be measured (no decisions made).
  final CpuClock? clock;

  /// Foreign-CPU bound in cores.
  final double boundCores;

  final List<String> Function() _topProcesses;

  /// Receives one line per repeated unit.
  final void Function(String line)? log;

  /// Records of every unit run so far.
  final List<CpuUnitRecord> records = <CpuUnitRecord>[];

  /// Runs [unit] (which makes [launches] worker launches) as one CPU unit and
  /// returns the kept attempt's result.
  Future<T> run<T>({
    required String suite,
    required String label,
    required Future<T> Function() unit,
    int launches = 0,
  }) async {
    final CpuClock? c = clock;
    if (c == null) {
      return unit();
    }
    Future<(T, UnitCpu?)> attempt() async {
      final CpuSnapshot? a = c.read();
      final T result = await unit();
      final CpuSnapshot? b = c.read();
      if (a == null || b == null) {
        return (result, null);
      }
      return (result, unitCpuBetween(a, b, launches: launches));
    }

    final (T first, UnitCpu? firstCpu) = await attempt();
    if (firstCpu == null) {
      return first;
    }
    if (firstCpu.foreignCores <= boundCores) {
      records.add(CpuUnitRecord(suite: suite, label: label, cpu: firstCpu));
      return first;
    }
    final List<String> top = _topProcesses();
    log?.call(
      'Repeating $suite unit $label: foreign CPU '
      '${firstCpu.foreignCores.toStringAsFixed(2)} cores > '
      '${boundCores.toStringAsFixed(2)}; top: ${top.join(' | ')}',
    );
    final (T second, UnitCpu? secondCpu) = await attempt();
    final UnitCpu kept = secondCpu ?? firstCpu;
    records.add(
      CpuUnitRecord(
        suite: suite,
        label: label,
        cpu: kept,
        firstAttempt: firstCpu,
        repeated: true,
        marked: kept.foreignCores > boundCores,
        topProcesses: top,
      ),
    );
    return second;
  }

  /// Fraction of [suite]'s units that are marked (`0` with no units).
  double markedFraction(String suite) {
    final List<CpuUnitRecord> units = records
        .where((CpuUnitRecord r) => r.suite == suite)
        .toList(growable: false);
    if (units.isEmpty) {
      return 0.0;
    }
    return units.where((CpuUnitRecord r) => r.marked).length / units.length;
  }

  /// Whether any suite has more than [maxMarkedUnitFraction] of its units
  /// marked, which makes the run VOID.
  bool get voidsRun {
    final Set<String> suites = <String>{
      for (final CpuUnitRecord r in records) r.suite,
    };
    return suites.any((String s) => markedFraction(s) > maxMarkedUnitFraction);
  }
}

/// Measures foreign CPU over [window] with [clock] (the pre-flight check), or
/// returns `null` when the host cannot be measured.
Future<double?> measurePreflightForeignCores(
  CpuClock clock, {
  Duration window = defaultIdlePreflightWindow,
}) async {
  final CpuSnapshot? a = clock.read();
  if (a == null) {
    return null;
  }
  await Future<void>.delayed(window);
  final CpuSnapshot? b = clock.read();
  if (b == null) {
    return null;
  }
  return unitCpuBetween(a, b)?.foreignCores;
}

/// Runs the pre-flight, retrying every [retry] for up to [waitForIdle], and
/// returns the last reading and whether it was within [boundCores].
Future<({double? foreignCores, bool idle})> awaitIdleHost(
  CpuClock clock, {
  Duration window = defaultIdlePreflightWindow,
  Duration waitForIdle = Duration.zero,
  Duration retry = defaultIdleRetryInterval,
  double boundCores = defaultForeignCpuBoundCores,
}) async {
  final Stopwatch waited = Stopwatch()..start();
  while (true) {
    final double? foreign = await measurePreflightForeignCores(
      clock,
      window: window,
    );
    if (foreign == null || foreign <= boundCores) {
      return (foreignCores: foreign, idle: true);
    }
    if (waited.elapsed + retry > waitForIdle) {
      return (foreignCores: foreign, idle: false);
    }
    await Future<void>.delayed(retry);
  }
}

typedef _MachHostSelfC = Uint32 Function();
typedef _MachHostSelfDart = int Function();
typedef _HostProcessorInfoC = Int32 Function(
  Uint32,
  Int32,
  Pointer<Uint32>,
  Pointer<Pointer<Uint32>>,
  Pointer<Uint32>,
);
typedef _HostProcessorInfoDart = int Function(
  int,
  int,
  Pointer<Uint32>,
  Pointer<Pointer<Uint32>>,
  Pointer<Uint32>,
);
typedef _VmDeallocateC = Int32 Function(Uint32, UintPtr, UintPtr);
typedef _VmDeallocateDart = int Function(int, int, int);
typedef _GetrusageC = Int32 Function(Int32, Pointer<Uint8>);
typedef _GetrusageDart = int Function(int, Pointer<Uint8>);
typedef _SysconfC = Int64 Function(Int32);
typedef _SysconfDart = int Function(int);
typedef _MallocC = Pointer<Void> Function(IntPtr);
typedef _MallocDart = Pointer<Void> Function(int);
typedef _FreeC = Void Function(Pointer<Void>);
typedef _FreeDart = void Function(Pointer<Void>);

/// The macOS host clock: per-CPU `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`
/// for host-wide ticks (every process, short-lived ones included) and
/// `getrusage` for the driver plus its reaped children. On other hosts [read]
/// returns `null`.
///
/// The per-CPU counters advance continuously. The aggregate
/// `host_statistics(HOST_CPU_LOAD_INFO)` counter holds still for about a
/// second at a time and then catches up, so a sub-second unit read through it
/// can see no busy ticks at all.
final class HostCpuClock implements CpuClock {
  /// Creates a [HostCpuClock].
  HostCpuClock() {
    if (!Platform.isMacOS) {
      return;
    }
    final DynamicLibrary lib = DynamicLibrary.process();
    _hostProcessorInfo = lib
        .lookupFunction<_HostProcessorInfoC, _HostProcessorInfoDart>(
          'host_processor_info',
        );
    _vmDeallocate = lib.lookupFunction<_VmDeallocateC, _VmDeallocateDart>(
      'vm_deallocate',
    );
    _task = lib.lookup<Uint32>('mach_task_self_').value;
    _getrusage = lib.lookupFunction<_GetrusageC, _GetrusageDart>('getrusage');
    final _SysconfDart sysconf = lib.lookupFunction<_SysconfC, _SysconfDart>(
      'sysconf',
    );
    _malloc = lib.lookupFunction<_MallocC, _MallocDart>('malloc');
    _free = lib.lookupFunction<_FreeC, _FreeDart>('free');
    _host = lib.lookupFunction<_MachHostSelfC, _MachHostSelfDart>(
      'mach_host_self',
    )();
    const int scClkTck = 3;
    _ticksPerSecond = sysconf(scClkTck);
  }

  static const int _processorCpuLoadInfo = 2;
  static const int _cpuStateMax = 4;
  static const int _rusageSelf = 0;
  static const int _rusageChildren = -1;
  static const int _rusageBytes = 256;

  final Stopwatch _wall = Stopwatch()..start();
  _HostProcessorInfoDart? _hostProcessorInfo;
  _VmDeallocateDart? _vmDeallocate;
  _GetrusageDart? _getrusage;
  _MallocDart? _malloc;
  _FreeDart? _free;
  int _host = 0;
  int _task = 0;
  int _ticksPerSecond = 100;

  @override
  CpuSnapshot? read() {
    final _HostProcessorInfoDart? hostProcessorInfo = _hostProcessorInfo;
    final _GetrusageDart? getrusage = _getrusage;
    if (hostProcessorInfo == null || getrusage == null) {
      return null;
    }
    final Pointer<Uint32> cpuCount = _malloc!(4).cast<Uint32>();
    final Pointer<Pointer<Uint32>> info = _malloc!(sizeOf<Pointer<Uint32>>())
        .cast<Pointer<Uint32>>();
    final Pointer<Uint32> infoCount = _malloc!(4).cast<Uint32>();
    final Pointer<Uint8> usage = _malloc!(_rusageBytes).cast<Uint8>();
    try {
      if (hostProcessorInfo(
            _host,
            _processorCpuLoadInfo,
            cpuCount,
            info,
            infoCount,
          ) !=
          0) {
        return null;
      }
      final Pointer<Uint32> array = info.value;
      final List<List<int>> cpuTicks;
      try {
        final int cpus = cpuCount.value;
        if (infoCount.value < cpus * _cpuStateMax) {
          return null;
        }
        cpuTicks = <List<int>>[
          for (int cpu = 0; cpu < cpus; cpu++)
            List<int>.unmodifiable(<int>[
              for (int i = 0; i < _cpuStateMax; i++)
                array[cpu * _cpuStateMax + i],
            ]),
        ];
      } finally {
        _vmDeallocate!(_task, array.address, infoCount.value * 4);
      }
      double own = 0.0;
      for (final int who in const <int>[_rusageSelf, _rusageChildren]) {
        if (getrusage(who, usage) != 0) {
          return null;
        }
        own += rusageCpuSeconds(usage);
      }
      return CpuSnapshot(
        cpuTicks: cpuTicks,
        ticksPerSecond: _ticksPerSecond,
        ownSeconds: own,
        wallMicros: _wall.elapsedMicroseconds,
      );
    } finally {
      _free!(cpuCount.cast<Void>());
      _free!(info.cast<Void>());
      _free!(infoCount.cast<Void>());
      _free!(usage.cast<Void>());
    }
  }
}

/// User plus system CPU seconds from a Darwin `struct rusage` at [usage]:
/// `ru_utime` and `ru_stime` are `timeval`s with `tv_sec` as Int64 at offsets
/// 0 and 16 and `tv_usec` as Int32 at offsets 8 and 24.
double rusageCpuSeconds(Pointer<Uint8> usage) {
  double timeval(int offset) =>
      (usage + offset).cast<Int64>().value +
      (usage + offset + 8).cast<Int32>().value / 1e6;
  return timeval(0) + timeval(16);
}

double _round3(double v) => (v * 1000.0).roundToDouble() / 1000.0;
