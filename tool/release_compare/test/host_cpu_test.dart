import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/host_cpu.dart';

/// A snapshot with [busy] user ticks (100 per second), [own] seconds of the
/// gate's CPU and a wall time of [wall] seconds.
CpuSnapshot snap(int busy, double own, double wall, {int idle = 0}) =>
    CpuSnapshot(
      cpuTicks: <List<int>>[
        <int>[busy & 0xffffffff, 0, idle, 0],
      ],
      ticksPerSecond: 100,
      ownSeconds: own,
      wallMicros: (wall * 1e6).round(),
    );

/// A clock that replays [snapshots] in order.
final class FakeClock implements CpuClock {
  FakeClock(this.snapshots);

  final List<CpuSnapshot?> snapshots;
  int reads = 0;

  @override
  CpuSnapshot? read() => snapshots[reads++];
}

void main() {
  group('Host-wide tick CPU measure', () {
    test('busy seconds add each CPU\'s user, system and nice tick deltas, each modulo 2^32 '
        '(Mutation: subtract raw counters without the 32-bit wrap, count idle ticks as busy, or read only the first CPU)', () {
      // Mutation: subtract raw counters without the 32-bit wrap, count idle
      // ticks as busy, or read only the first CPU.
      expect(wrappingDelta32(0xfffffff0, 0x10), 0x20);
      final CpuSnapshot a = CpuSnapshot(
        cpuTicks: const <List<int>>[
          <int>[0xffffff9c, 10, 5000, 20],
          <int>[1000, 0xffffffff, 7, 0],
        ],
        ticksPerSecond: 100,
        ownSeconds: 0,
        wallMicros: 0,
      );
      final CpuSnapshot b = CpuSnapshot(
        cpuTicks: const <List<int>>[
          <int>[100, 60, 9000, 70],
          <int>[1100, 99, 9007, 0],
        ],
        ticksPerSecond: 100,
        ownSeconds: 0,
        wallMicros: 1000000,
      );
      // CPU 0: user 200 + system 50 + nice 50 ticks; CPU 1: user 100 +
      // system 100 (across the wrap) ticks. 500 ticks = 5 s.
      expect(busySecondsBetween(a, b), closeTo(5.0, 1e-9));
    });

    test('snapshots that count a different number of CPUs give no reading, and the runner records no unit for them '
        '(Mutation: pair the counters of the shorter snapshot and report a reading)', () async {
      // Mutation: pair the counters of the shorter snapshot and report a
      // reading.
      CpuSnapshot cpus(int n, int busy, double wall) => CpuSnapshot(
        cpuTicks: <List<int>>[
          for (int i = 0; i < n; i++) <int>[busy, 0, 0, 0],
        ],
        ticksPerSecond: 100,
        ownSeconds: 0,
        wallMicros: (wall * 1e6).round(),
      );
      expect(busySecondsBetween(cpus(4, 0, 0), cpus(3, 900, 1)), isNull);
      expect(unitCpuBetween(cpus(4, 0, 0), cpus(3, 900, 1)), isNull);
      final CpuUnitRunner runner = CpuUnitRunner(
        clock: FakeClock(<CpuSnapshot>[cpus(4, 0, 0), cpus(3, 900, 1)]),
        topProcesses: () => const <String>[],
      );
      expect(
        await runner.run<int>(suite: 'core', label: 'u', unit: () async => 7),
        7,
      );
      expect(runner.records, isEmpty);
    });

    test(
      'a clock whose per-CPU counters step by different amounts on each CPU gives each unit its own foreign reading '
      '(Mutation: read only the first CPU, or drop the system ticks)',
      () async {
        // Mutation: read only the first CPU, or drop the system ticks.
        // Four CPUs. Per read the counters step by user 30/10/0/5 ticks and
        // system 0/0/20/0 ticks: 65 ticks = 0.65 s per 0.5 s step. CPU 2's
        // system counter starts 40 ticks below the wrap.
        const List<int> userStep = <int>[30, 10, 0, 5];
        const List<int> systemStep = <int>[0, 0, 20, 0];
        CpuSnapshot at(int step) => CpuSnapshot(
          cpuTicks: <List<int>>[
            for (int cpu = 0; cpu < 4; cpu++)
              <int>[
                (userStep[cpu] * step) & 0xffffffff,
                (0xffffffd8 + systemStep[cpu] * step) & 0xffffffff,
                1000 * step,
                0,
              ],
          ],
          ticksPerSecond: 100,
          ownSeconds: 0.15 * step,
          wallMicros: step * 500000,
        );
        final CpuUnitRunner runner = CpuUnitRunner(
          clock: FakeClock(<CpuSnapshot>[at(0), at(1), at(1), at(3)]),
          topProcesses: () => const <String>[],
        );
        await runner.run<int>(suite: 'core', label: 'a', unit: () async => 0);
        await runner.run<int>(
          suite: 'core',
          label: 'b',
          unit: () async => 0,
          launches: 2,
        );
        // Unit a: (0.65 - 0.15) / 0.5 = 1.0 cores.
        expect(runner.records[0].cpu.foreignCores, closeTo(1.0, 1e-9));
        // Unit b: two steps, (1.30 - 0.30 - 0.10) / 1.0 = 0.9 cores.
        expect(runner.records[1].cpu.foreignCores, closeTo(0.9, 1e-9));
        expect(runner.records[1].cpu.ownCores, closeTo(0.3, 1e-9));
      },
    );

    test(
      'foreign = (host busy - own - 0.05 core-s per launch) / wall '
      '(Mutation: skip subtracting own CPU, or drop the per-launch credit)',
      () {
        // Mutation: skip subtracting own CPU, or drop the per-launch credit.
        final UnitCpu u = unitCpuBetween(
          snap(0, 1.0, 0.0),
          snap(400, 2.5, 2.0),
          launches: 4,
        )!;
        // busy 4.0 - own 1.5 - 0.2 launch credit = 2.3 over 2 s.
        expect(u.foreignCores, closeTo(1.15, 1e-9));
        expect(u.ownCores, closeTo(0.75, 1e-9));
        expect(u.wallSeconds, closeTo(2.0, 1e-9));
      },
    );

    test('a foreign reading below -0.2 cores is an error, not an idle host '
        '(Mutation: remove the foreign sign guard)', () {
      // Mutation: remove the foreign sign guard.
      expect(
        () => unitCpuBetween(snap(100, 0.0, 0.0), snap(100, 1.0, 1.0)),
        throwsA(isA<CpuUnitsError>()),
      );
      expect(
        unitCpuBetween(snap(100, 0.0, 0.0), snap(110, 0.2, 1.0))!.foreignCores,
        closeTo(-0.1, 1e-9),
      );
    });

    test('the repeat rule decides from CPU alone: same readings with different results give the same decisions '
        '(Mutation: let the repeat decision read the unit result)', () async {
      // Mutation: let the repeat decision read the unit result.
      Future<List<bool>> decisions(List<double> results) async {
        // Unit 1 quiet (1.0 cores); unit 2 busy (3.0) then quiet on repeat;
        // unit 3 busy twice (3.0, 2.8).
        final FakeClock clock = FakeClock(<CpuSnapshot>[
          snap(0, 0, 0),
          snap(100, 0, 1),
          snap(100, 0, 1),
          snap(400, 0, 2),
          snap(400, 0, 2),
          snap(500, 0, 3),
          snap(500, 0, 3),
          snap(800, 0, 4),
          snap(800, 0, 4),
          snap(1080, 0, 5),
        ]);
        final CpuUnitRunner runner = CpuUnitRunner(
          clock: clock,
          topProcesses: () => const <String>['1 99.0 burner'],
        );
        int i = 0;
        for (int u = 0; u < 3; u++) {
          await runner.run<double>(
            suite: 'core',
            label: 'u$u',
            unit: () async => results[i++ % results.length],
          );
        }
        return <bool>[
          for (final CpuUnitRecord r in runner.records) ...<bool>[
            r.repeated,
            r.marked,
          ],
        ];
      }

      final List<bool> a = await decisions(const <double>[1.0, 1.0]);
      final List<bool> b = await decisions(const <double>[0.5, 1.7, 9.0]);
      expect(a, <bool>[false, false, true, false, true, true]);
      expect(b, a);
    });

    test('the repeat keeps the second result, and more than 10% marked units in a suite voids the run '
        '(Mutation: keep the first attempt, or void at exactly 10%)', () async {
      // Mutation: keep the first attempt, or void at exactly 10%.
      final List<CpuSnapshot> snaps = <CpuSnapshot>[];
      int t = 0;
      void add(double cores) {
        snaps
          ..add(snap((t * 100), 0, t.toDouble()))
          ..add(snap((t * 100 + cores * 100).round(), 0, t + 1.0));
        t++;
      }

      // Ten units: one over twice (marked), nine quiet.
      add(3.0);
      add(3.0);
      for (int k = 0; k < 9; k++) {
        add(0.5);
      }
      final CpuUnitRunner runner = CpuUnitRunner(
        clock: FakeClock(snaps),
        topProcesses: () => const <String>[],
      );
      int attempt = 0;
      final int kept = await runner.run<int>(
        suite: 'flutter',
        label: 'w r1',
        unit: () async => ++attempt,
      );
      expect(kept, 2);
      for (int k = 0; k < 9; k++) {
        await runner.run<int>(
          suite: 'flutter',
          label: 'q$k',
          unit: () async => 0,
        );
      }
      expect(runner.records.where((CpuUnitRecord r) => r.marked), hasLength(1));
      expect(runner.markedFraction('flutter'), closeTo(0.1, 1e-12));
      expect(runner.voidsRun, isFalse);

      add(3.0);
      add(3.0);
      await runner.run<int>(
        suite: 'flutter',
        label: 'w r2',
        unit: () async => 0,
      );
      expect(runner.markedFraction('flutter'), closeTo(2 / 11, 1e-12));
      expect(runner.voidsRun, isTrue);
    });

    test(
      'the pre-flight retries under --wait-for-idle and reports the last reading '
      '(Mutation: give up after the first busy window, or ignore the bound)',
      () async {
        // Mutation: give up after the first busy window, or ignore the bound.
        final FakeClock busyThenQuiet = FakeClock(<CpuSnapshot>[
          snap(0, 0, 0),
          snap(300, 0, 1),
          snap(300, 0, 1),
          snap(350, 0, 2),
        ]);
        final ({double? foreignCores, bool idle}) ok = await awaitIdleHost(
          busyThenQuiet,
          window: Duration.zero,
          waitForIdle: const Duration(seconds: 1),
          retry: Duration.zero,
        );
        expect(ok.idle, isTrue);
        expect(ok.foreignCores, closeTo(0.5, 1e-9));

        final FakeClock alwaysBusy = FakeClock(<CpuSnapshot>[
          snap(0, 0, 0),
          snap(300, 0, 1),
        ]);
        final ({double? foreignCores, bool idle}) busy = await awaitIdleHost(
          alwaysBusy,
          window: Duration.zero,
          retry: const Duration(seconds: 30),
        );
        expect(busy.idle, isFalse);
        expect(busy.foreignCores, closeTo(3.0, 1e-9));
      },
    );

    test('the macOS clock sees the gate\'s own spin in each of 20 consecutive 0.3 s windows '
        '(Mutation: read the aggregate host counter, which holds still for about a second at a time)', () {
      // Mutation: read the aggregate host counter, which holds still for
      // about a second at a time.
      final HostCpuClock clock = HostCpuClock();
      if (!Platform.isMacOS) {
        expect(clock.read(), isNull);
        return;
      }
      int x = 1;
      final List<String> short = <String>[];
      CpuSnapshot a = clock.read()!;
      for (int w = 0; w < 20; w++) {
        final Stopwatch spin = Stopwatch()..start();
        while (spin.elapsedMilliseconds < 300) {
          x = (x * 1103515245 + 12345) & 0x7fffffff;
        }
        final CpuSnapshot b = clock.read()!;
        final double own = b.ownSeconds - a.ownSeconds;
        final double busy = busySecondsBetween(a, b)!;
        if (busy < 0.9 * own) {
          short.add(
            'window $w: busy ${busy.toStringAsFixed(3)} s, '
            'own ${own.toStringAsFixed(3)} s',
          );
        }
        a = b;
      }
      expect(x, isNot(-1));
      expect(short, isEmpty);
    });

    test('the macOS clock reads monotone counters, and own CPU includes reaped children '
        '(Mutation: omit RUSAGE_CHILDREN from own CPU, or read tv_usec at the wrong offset)', () {
      // Mutation: omit RUSAGE_CHILDREN from own CPU, or read tv_usec at the
      // wrong offset.
      final HostCpuClock clock = HostCpuClock();
      final CpuSnapshot? a = clock.read();
      if (!Platform.isMacOS) {
        expect(a, isNull);
        return;
      }
      final Stopwatch spin = Stopwatch()..start();
      int x = 1;
      while (spin.elapsedMilliseconds < 600) {
        x = (x * 1103515245 + 12345) & 0x7fffffff;
      }
      final ProcessResult child = Process.runSync('/bin/sh', <String>[
        '-c',
        'i=0; while [ \$i -lt 400000 ]; do i=\$((i+1)); done',
      ]);
      expect(child.exitCode, 0);
      final CpuSnapshot b = clock.read()!;
      expect(x, isNot(-1));
      final double own = b.ownSeconds - a!.ownSeconds;
      final double busy = busySecondsBetween(a, b)!;
      expect(b.wallMicros, greaterThan(a.wallMicros));
      // The 0.6 s spin plus the child's loop, which only RUSAGE_CHILDREN sees.
      expect(own, greaterThan(0.8));
      expect(busy, greaterThanOrEqualTo(0.9 * own));
      expect(own, lessThan((b.wallMicros - a.wallMicros) / 1e6 * 1.5 + 0.5));
    });
  });
}
