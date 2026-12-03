import 'dart:convert';
import 'dart:io';

import 'host_cpu.dart';

/// File name of the per-launch peak-RSS record inside a run directory.
const String rssSamplesFileName = 'rss_samples.jsonl';

/// Effective RSS byte count (`peakRssBytes ?? processMaxRssBytes`) and
/// run-wide `launch` index of one judged worker launch.
typedef RssLaunchReading = ({int rssBytes, int launch});

/// Peak-RSS reading of one judged worker launch in the core or Flutter suite.
final class RssSample {
  /// Creates an [RssSample].
  const RssSample({
    required this.suite,
    required this.workload,
    required this.side,
    this.slot,
    this.rotation,
    this.round,
    required this.unit,
    required this.attempt,
    required this.kept,
    required this.position,
    required this.launch,
    required this.peakRssBytes,
    required this.processMaxRssBytes,
  });

  /// Deserializes an [RssSample] from JSON.
  factory RssSample.fromJson(Map<String, Object?> json) => RssSample(
    suite: json['suite'] as String,
    workload: json['workload'] as String,
    side: json['side'] as String,
    slot: (json['slot'] as num?)?.toInt(),
    rotation: (json['rotation'] as num?)?.toInt(),
    round: (json['round'] as num?)?.toInt(),
    unit: json['unit'] as String,
    attempt: (json['attempt'] as num).toInt(),
    kept: json['kept'] as bool,
    position: (json['position'] as num).toInt(),
    launch: (json['launch'] as num).toInt(),
    peakRssBytes: (json['peakRssBytes'] as num?)?.toInt(),
    processMaxRssBytes: (json['processMaxRssBytes'] as num).toInt(),
  );

  /// Suite identifier (`core` or `flutter`).
  final String suite;

  /// Workload identifier.
  final String workload;

  /// Side label as printed in the report (`R`, `H`, `B`, `R'` in core; `ref`,
  /// `cand` in Flutter).
  final String side;

  /// Layout slot index in the core suite, or `null` in Flutter.
  final int? slot;

  /// Palindrome rotation index in the core suite, or `null` in Flutter.
  final int? rotation;

  /// 1-based round number in the Flutter suite, or `null` in core.
  final int? round;

  /// CPU unit label matching [CpuUnitRunner.run].
  final String unit;

  /// 1-based attempt number of [unit] (`1` or `2`).
  final int attempt;

  /// Whether this attempt is the one [CpuUnitRunner.run] returned for the
  /// verdict.
  final bool kept;

  /// 0-based index of this launch within its unit attempt.
  final int position;

  /// 0-based index of this launch across every judged launch of the run.
  final int launch;

  /// Per-workload `peakRssBytes` reported by the worker, or `null` when the
  /// worker reported none.
  final int? peakRssBytes;

  /// Whole-process `maxRssBytes` from the worker payload.
  final int processMaxRssBytes;

  /// Effective RSS byte count (`peakRssBytes ?? processMaxRssBytes`) read by
  /// the RSS bound.
  int get effectiveRssBytes => peakRssBytes ?? processMaxRssBytes;

  /// Serializes this sample to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'suite': suite,
    'workload': workload,
    'side': side,
    'slot': ?slot,
    'rotation': ?rotation,
    'round': ?round,
    'unit': unit,
    'attempt': attempt,
    'kept': kept,
    'position': position,
    'launch': launch,
    'peakRssBytes': peakRssBytes,
    'processMaxRssBytes': processMaxRssBytes,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RssSample &&
          other.suite == suite &&
          other.workload == workload &&
          other.side == side &&
          other.slot == slot &&
          other.rotation == rotation &&
          other.round == round &&
          other.unit == unit &&
          other.attempt == attempt &&
          other.kept == kept &&
          other.position == position &&
          other.launch == launch &&
          other.peakRssBytes == peakRssBytes &&
          other.processMaxRssBytes == processMaxRssBytes;

  @override
  int get hashCode => Object.hash(
    suite,
    workload,
    side,
    slot,
    rotation,
    round,
    unit,
    attempt,
    kept,
    position,
    launch,
    peakRssBytes,
    processMaxRssBytes,
  );

  @override
  String toString() => jsonEncode(toJson());
}

/// Summary of one side's kept RSS readings: sample count, minimum, median, and
/// maximum in bytes, plus the [maxLaunch] index where [maxBytes] occurred.
final class RssSideSpread {
  /// Creates an [RssSideSpread].
  const RssSideSpread({
    required this.n,
    required this.minBytes,
    required this.medianBytes,
    required this.maxBytes,
    this.maxLaunch,
  });

  /// Computes the spread of [readings] using the sorted middle index
  /// `sorted[sorted.length ~/ 2]`.
  factory RssSideSpread.fromReadings(Iterable<RssLaunchReading> readings) {
    final List<RssLaunchReading> list = readings.toList(growable: false);
    if (list.isEmpty) {
      return const RssSideSpread(
        n: 0,
        minBytes: 0,
        medianBytes: 0,
        maxBytes: 0,
      );
    }
    final List<int> sorted = <int>[
      for (final RssLaunchReading r in list) r.rssBytes,
    ]..sort();
    int maxBytes = list.first.rssBytes;
    int maxLaunch = list.first.launch;
    for (int i = 1; i < list.length; i++) {
      final RssLaunchReading r = list[i];
      if (r.rssBytes > maxBytes ||
          (r.rssBytes == maxBytes && r.launch < maxLaunch)) {
        maxBytes = r.rssBytes;
        maxLaunch = r.launch;
      }
    }
    return RssSideSpread(
      n: list.length,
      minBytes: sorted.first,
      medianBytes: sorted[sorted.length ~/ 2],
      maxBytes: maxBytes,
      maxLaunch: maxLaunch,
    );
  }

  /// Kept sample count.
  final int n;

  /// Minimum kept RSS reading in bytes.
  final int minBytes;

  /// Median kept RSS reading in bytes (`sorted[sorted.length ~/ 2]`).
  final int medianBytes;

  /// Maximum kept RSS reading in bytes.
  final int maxBytes;

  /// Run-wide `launch` index of the maximum kept RSS reading.
  final int? maxLaunch;

  static const double _bytesPerMiB = 1024.0 * 1024.0;

  /// [minBytes] in MiB.
  double get minMiB => minBytes / _bytesPerMiB;

  /// [medianBytes] in MiB.
  double get medianMiB => medianBytes / _bytesPerMiB;

  /// [maxBytes] in MiB.
  double get maxMiB => maxBytes / _bytesPerMiB;

  /// Serializes this spread to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'n': n,
    'minBytes': minBytes,
    'medianBytes': medianBytes,
    'maxBytes': maxBytes,
    'maxLaunch': ?maxLaunch,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RssSideSpread &&
          other.n == n &&
          other.minBytes == minBytes &&
          other.medianBytes == medianBytes &&
          other.maxBytes == maxBytes &&
          other.maxLaunch == maxLaunch;

  @override
  int get hashCode =>
      Object.hash(n, minBytes, medianBytes, maxBytes, maxLaunch);
}

final class _PendingRssSample {
  const _PendingRssSample({
    required this.suite,
    required this.workload,
    required this.side,
    this.slot,
    this.rotation,
    this.round,
    required this.unit,
    required this.attempt,
    required this.position,
    required this.launch,
    required this.peakRssBytes,
    required this.processMaxRssBytes,
  });

  final String suite;
  final String workload;
  final String side;
  final int? slot;
  final int? rotation;
  final int? round;
  final String unit;
  final int attempt;
  final int position;
  final int launch;
  final int? peakRssBytes;
  final int processMaxRssBytes;

  RssSample toSample({required bool kept}) => RssSample(
    suite: suite,
    workload: workload,
    side: side,
    slot: slot,
    rotation: rotation,
    round: round,
    unit: unit,
    attempt: attempt,
    kept: kept,
    position: position,
    launch: launch,
    peakRssBytes: peakRssBytes,
    processMaxRssBytes: processMaxRssBytes,
  );
}

final class _UnitAttempt<T> {
  _UnitAttempt(this.result, this.pending);

  final T result;
  final List<_PendingRssSample> pending;
}

/// Collects one CPU unit attempt's judged worker launches in memory while the
/// unit runs, performing zero file I/O.
final class RssUnitCollector {
  RssUnitCollector._(this._suite, this._unit, this._attempt, this._nextLaunch);

  final String _suite;
  final String _unit;
  final int _attempt;
  final int Function() _nextLaunch;
  final List<_PendingRssSample> _pending = <_PendingRssSample>[];

  /// Records one judged core worker launch in memory and returns its effective
  /// RSS bytes and run-wide launch index.
  RssLaunchReading recordCore({
    required String workload,
    required String side,
    required int slot,
    required int rotation,
    required int? peakRssBytes,
    required int processMaxRssBytes,
  }) {
    final int position = _pending.length;
    final int launch = _nextLaunch();
    _pending.add(
      _PendingRssSample(
        suite: _suite,
        workload: workload,
        side: side,
        slot: slot,
        rotation: rotation,
        unit: _unit,
        attempt: _attempt,
        position: position,
        launch: launch,
        peakRssBytes: peakRssBytes,
        processMaxRssBytes: processMaxRssBytes,
      ),
    );
    return (rssBytes: peakRssBytes ?? processMaxRssBytes, launch: launch);
  }

  /// Records one judged Flutter worker launch in memory and returns its
  /// effective RSS bytes and run-wide launch index.
  RssLaunchReading recordFlutter({
    required String workload,
    required String side,
    required int round,
    required int? peakRssBytes,
    required int processMaxRssBytes,
  }) {
    final int position = _pending.length;
    final int launch = _nextLaunch();
    _pending.add(
      _PendingRssSample(
        suite: _suite,
        workload: workload,
        side: side,
        round: round,
        unit: _unit,
        attempt: _attempt,
        position: position,
        launch: launch,
        peakRssBytes: peakRssBytes,
        processMaxRssBytes: processMaxRssBytes,
      ),
    );
    return (rssBytes: peakRssBytes ?? processMaxRssBytes, launch: launch);
  }
}

/// Owner of per-launch [RssSample] creation, `kept`-attempt attribution, and
/// between-unit persistence.
///
/// Samples are buffered in memory inside [RssUnitCollector] while a CPU unit
/// executes and emitted only after [CpuUnitRunner.run] returns (or after the
/// unit when no runner is configured). Which attempt is kept is decided by
/// object identity against the attempt returned by [CpuUnitRunner.run].
///
/// Runs with a kept run directory pass [RssSampleLog.inRunDir]; in-memory test
/// runs pass [RssSampleLog.memory], which writes nowhere on disk.
sealed class RssSampleLog {
  RssSampleLog();

  /// Appends one JSON line per sample to `<runDir>/rss_samples.jsonl` between
  /// CPU units.
  factory RssSampleLog.inRunDir(String runDir) = _FileRssSampleLog.inRunDir;

  /// Appends one JSON line per sample to [path] between CPU units.
  factory RssSampleLog.file(String path) = _FileRssSampleLog;

  /// Collects unit attempts in memory and writes nowhere on disk.
  factory RssSampleLog.memory() = _MemoryRssSampleLog;

  int _nextLaunch = 0;

  int _allocateLaunch() => _nextLaunch++;

  /// Starts this run's record empty, so a run directory reused by a later run
  /// holds only that run's samples. Called once, before the first unit.
  void begin();

  /// Executes [unit] directly or through [cpu], sets `kept: true` on the
  /// attempt returned by [cpu] and `kept: false` on any discarded attempt by
  /// identity, and emits all recorded samples after the unit finishes.
  Future<T> runUnit<T>({
    required String suite,
    required String label,
    required int launches,
    required Future<T> Function(RssUnitCollector collector) unit,
    CpuUnitRunner? cpu,
  }) async {
    final List<_UnitAttempt<T>> attempts = <_UnitAttempt<T>>[];
    Future<_UnitAttempt<T>> runAttempt() async {
      final RssUnitCollector collector = RssUnitCollector._(
        suite,
        label,
        attempts.length + 1,
        _allocateLaunch,
      );
      final T result = await unit(collector);
      final _UnitAttempt<T> finished = _UnitAttempt<T>(
        result,
        collector._pending,
      );
      attempts.add(finished);
      return finished;
    }

    final _UnitAttempt<T> keptAttempt = cpu == null
        ? await runAttempt()
        : await cpu.run<_UnitAttempt<T>>(
            suite: suite,
            label: label,
            launches: launches,
            unit: runAttempt,
          );
    final List<RssSample> finalized = <RssSample>[
      for (final _UnitAttempt<T> a in attempts)
        for (final _PendingRssSample p in a.pending)
          p.toSample(kept: identical(a, keptAttempt)),
    ];
    if (finalized.isNotEmpty) {
      _emit(finalized);
    }
    return keptAttempt.result;
  }

  void _emit(List<RssSample> samples);
}

final class _FileRssSampleLog extends RssSampleLog {
  _FileRssSampleLog(this.path);

  _FileRssSampleLog.inRunDir(String runDir)
    : path = '$runDir/$rssSamplesFileName';

  final String path;

  @override
  void begin() {
    final File file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('');
  }

  @override
  void _emit(List<RssSample> samples) {
    final File file = File(path);
    file.parent.createSync(recursive: true);
    final StringBuffer buffer = StringBuffer();
    for (final RssSample s in samples) {
      buffer.writeln(jsonEncode(s.toJson()));
    }
    file.writeAsStringSync(buffer.toString(), mode: FileMode.append);
  }
}

final class _MemoryRssSampleLog extends RssSampleLog {
  _MemoryRssSampleLog();

  @override
  void begin() {}

  @override
  void _emit(List<RssSample> samples) {}
}

/// Reads every [RssSample] recorded in [path], or returns an empty list when
/// [path] does not exist.
List<RssSample> readRssSampleLog(String path) {
  final File file = File(path);
  if (!file.existsSync()) {
    return const <RssSample>[];
  }
  return <RssSample>[
    for (final String line in file.readAsLinesSync())
      if (line.trim().isNotEmpty)
        RssSample.fromJson(jsonDecode(line) as Map<String, Object?>),
  ];
}
