import 'dart:math' as math;

import 'candidate_only_workloads.dart';
import 'host_cpu.dart';
import 'layouts.dart';
import 'pooled_verdict.dart';
import 'rss_samples.dart';
import 'verdict.dart';
import 'work_counts.dart';

/// JSON schema version of the run report.
const int gateReportSchemaVersion = 10;

/// The whole run: purpose, ledger attempt, CPU, layout builds, the core
/// layouts suite and the Flutter suite, with VOID and DIAGNOSTIC overriding
/// the measured verdict.
final class GateRunReport {
  /// Creates a [GateRunReport].
  const GateRunReport({
    required this.purpose,
    required this.hostSummary,
    this.card,
    this.runDir,
    this.ledgerHeader,
    this.ledgerAttempt,
    this.diagnosticReasons = const <String>[],
    this.preflightForeignCores,
    this.preflightIdle = true,
    this.cpuUnits = const <CpuUnitRecord>[],
    this.cpuVoid = false,
    this.foreignBoundCores = defaultForeignCpuBoundCores,
    this.topProcessesAtVoid = const <String>[],
    this.layouts,
    this.core = const <CoreLayoutResult>[],
    this.flutter,
    this.githubPresetRowsNotCompared = const <String>[],
  });

  /// Purpose of the run.
  final LayoutPurpose purpose;

  /// Host line.
  final String hostSummary;

  /// Card id (card runs).
  final String? card;

  /// Kept run directory.
  final String? runDir;

  /// Ledger header line ("attempt N ...").
  final String? ledgerHeader;

  /// Ledger attempt number.
  final int? ledgerAttempt;

  /// Why the run is DIAGNOSTIC (empty for a gating run).
  final List<String> diagnosticReasons;

  /// Foreign CPU over the pre-flight window.
  final double? preflightForeignCores;

  /// Whether the pre-flight was within the bound.
  final bool preflightIdle;

  /// Every measured unit with its CPU.
  final List<CpuUnitRecord> cpuUnits;

  /// Whether more than 10% of some suite's units stayed over the bound.
  final bool cpuVoid;

  /// Foreign-CPU bound in cores.
  final double foreignBoundCores;

  /// Top processes when the run went VOID.
  final List<String> topProcessesAtVoid;

  /// Layout builds (core suite).
  final LayoutBuildSummary? layouts;

  /// Core layouts results.
  final List<CoreLayoutResult> core;

  /// Flutter suite report.
  final ReleaseGateReport? flutter;

  /// The GitHub-preset rows the run selected and does not compare, because
  /// its base lacks the presets; the limitations list them as
  /// candidate-only.
  final List<String> githubPresetRowsNotCompared;

  /// Whether the run is DIAGNOSTIC.
  bool get diagnostic => diagnosticReasons.isNotEmpty;

  /// Whether the host was not idle (pre-flight or units).
  bool get voided => !preflightIdle || cpuVoid;

  /// Verdict of the measurements, in the order BLOCK > REVIEW > LISTED >
  /// PASS over the gated core workloads and the Flutter suite. Reported core
  /// workloads never count.
  WorkloadVerdict get measuredVerdict {
    final List<WorkloadVerdict> all = <WorkloadVerdict>[
      for (final CoreLayoutResult r in core)
        if (r.gated) r.verdict,
      if (flutter != null) flutter!.overallVerdict,
    ];
    return overallLayoutVerdict(all);
  }

  /// `VOID`, `DIAGNOSTIC`, or the [measuredVerdict] label.
  String get verdictLabel {
    if (voided) {
      return 'VOID';
    }
    if (diagnostic) {
      return 'DIAGNOSTIC';
    }
    return measuredVerdict.label;
  }

  /// Exit code: `0` PASS (the only verdict a card lands on unattended), `1`
  /// BLOCK and DIAGNOSTIC, `3` REVIEW and VOID, `4` LISTED. The CLI exits `2`
  /// on an error.
  int get exitCode => switch (verdictLabel) {
    'PASS' => 0,
    'LISTED' => 4,
    'REVIEW' || 'VOID' => 3,
    _ => 1,
  };

  /// Whether the ledger records this run as clean: a gating PASS only.
  bool get clean => verdictLabel == 'PASS';

  String get _voidReason => !preflightIdle
      ? 'pre-flight foreign CPU '
            '${preflightForeignCores?.toStringAsFixed(2) ?? 'unknown'} cores > '
            '${foreignBoundCores.toStringAsFixed(2)}'
      : 'more than 10% of a suite\'s units stayed over '
            '${foreignBoundCores.toStringAsFixed(2)} foreign cores after their '
            'repeat';

  /// Serializes the report (schema 10); a VOID run withholds statistics and
  /// verdicts.
  Map<String, Object?> toJson({Map<String, Object?>? host}) {
    final Map<String, Object?> meta = <String, Object?>{
      'schemaVersion': gateReportSchemaVersion,
      'mode': 'layouts',
      'purpose': purpose.name,
      'card': ?card,
      'runDir': ?runDir,
      'workerWorkingDirectory': ?runDir,
      'coreRuntimeFlags': coreRuntimeFlags,
      'countRuntimeFlags': countRuntimeFlags,
      'ledgerAttempt': ?ledgerAttempt,
      'ledgerHeader': ?ledgerHeader,
      'verdict': verdictLabel,
      'exitCode': exitCode,
      'clean': clean,
      'voided': voided,
      'diagnostic': diagnostic,
      'diagnosticReasons': diagnosticReasons,
      'foreignBoundCores': foreignBoundCores,
      'preflightForeignCores': ?preflightForeignCores,
      'cpuVoid': cpuVoid,
      'host': ?host,
      'cpuUnits': cpuUnits
          .map((CpuUnitRecord r) => r.toJson())
          .toList(growable: false),
    };
    if (voided) {
      return <String, Object?>{
        ...meta,
        'voidReason': _voidReason,
        'topProcesses': topProcessesAtVoid,
      };
    }
    return <String, Object?>{
      ...meta,
      if (layouts != null) 'layouts': layouts!.toJson(),
      'core': core
          .map((CoreLayoutResult r) => r.toJson())
          .toList(growable: false),
      if (flutter != null) 'flutter': flutter!.toJson(),
      'limitations': limitations,
    };
  }

  /// What the verdict does not cover, printed with every report.
  List<String> get limitations => <String>[
    'Allocations are not counted directly: work is the timed region\'s '
        'retired instructions per op, which include allocation, GC, barriers '
        'and dispatch under ${coreRuntimeFlags.join(' ')}; memory is bounded '
        'only by peak RSS <= 1.10 above the pinned '
        '$corePinnedNewGenSemiSizeMb MB semi-space floor (per-sample record in '
        '${runDir != null ? '$runDir/$rssSamplesFileName' : '$rssSamplesFileName in the run directory'}).',
    if (layouts != null)
      for (final MapEntry<String, String?> e in layouts!.identityGuard.entries)
        if (e.value == null)
          '${e.key} has no identity reference: its timed builds are checked '
              'only by the layout invariant.',
    for (final MapEntry<String, List<String>> e in countRuntimeFlags.entries)
      '${e.key} counts its work with ${e.value.join(' ')}: its work excludes '
          'GC, its allocation is bounded only by peak RSS on the timed runs, '
          'and it is judged on the median of its last $steadySampleCount '
          'counted samples, the steady regime after the '
          '$firstEditCountNewGenSemiSizeMb MB semi-space\'s first-touch '
          'faults and 2 scavenges before sample 8.',
    candidateOnlyLimitation(githubPresetRows: githubPresetRowsNotCompared),
    if (_countedRows.isNotEmpty)
      'The GitHub-preset rows are counted rows: each is judged on its '
          '${_countedRows.first.work.keys.single} work alone, with no time, '
          "RSS or A/A (R'/R) measure, since every timed palindrome holds the "
          "0.2.1 sides R and R', which cannot run them: "
          '${_countedRows.map((CoreLayoutResult r) => r.id).join(', ')}.',
    if (purpose == LayoutPurpose.card)
      'Flutter in a card run compares H with B only: a base-only Flutter '
          'slowdown does not hold the card, and a Flutter H/B above 1.03 '
          'blocks it even when H is not slower than 0.2.1; Flutter rows have '
          'no work count (flutter_tester runs JIT under Rosetta).',
  ];

  List<CoreLayoutResult> get _countedRows => <CoreLayoutResult>[
    for (final CoreLayoutResult r in core)
      if (r.countedOnly) r,
  ];

  /// Formats the human-readable report; a VOID run withholds statistics and
  /// verdicts.
  String formatText({
    required String referenceSummary,
    required String candidateSummary,
  }) {
    final String countOverrides = countRuntimeFlags.entries
        .map(
          (MapEntry<String, List<String>> e) =>
              '${e.key} count: ${e.value.join(' ')}',
        )
        .join('; ');
    final StringBuffer out = StringBuffer()
      ..writeln(
        '=== Release Regression Gate (${purpose.name}${card != null ? ' $card' : ''}) ===',
      )
      ..writeln('Host:      $hostSummary')
      ..writeln('Reference: $referenceSummary')
      ..writeln('Candidate: $candidateSummary');
    if (ledgerHeader != null) {
      out.writeln('Ledger:    $ledgerHeader');
    }
    if (runDir != null) {
      out
        ..writeln('Run dir:   $runDir')
        ..writeln('Work dir:  $runDir')
        ..writeln('RSS log:   $runDir/$rssSamplesFileName');
    }
    out.writeln(
      'Core heap: ${coreRuntimeFlags.join(' ')}'
      '${countOverrides.isEmpty ? '' : ' ($countOverrides)'}',
    );
    if (diagnostic) {
      out.writeln('DIAGNOSTIC: ${diagnosticReasons.join('; ')}');
    }
    _writeCpu(out);
    if (voided) {
      out
        ..writeln()
        ..writeln('Overall verdict: VOID ($_voidReason)')
        ..writeln(
          'Statistics and verdicts are withheld; raw data stays in '
          '${runDir ?? 'the run directory'}.',
        );
      if (topProcessesAtVoid.isNotEmpty) {
        out.writeln('Top processes: ${topProcessesAtVoid.join(' | ')}');
      }
      return out.toString();
    }
    if (layouts != null) {
      out.writeln();
      for (final SideLayoutBuild s in layouts!.sides) {
        final int minClasses = s.hotClasses.isEmpty
            ? 0
            : s.hotClasses.values.reduce(math.min);
        out.writeln(
          'Layouts ${s.side}: ${s.pads.length} builds, invariant passed, hot '
          'functions take >= $minClasses of 16 mod-64 classes',
        );
      }
      out.writeln('Pre-pad differences: none');
      for (final MapEntry<String, String?> e
          in layouts!.identityGuard.entries) {
        out.writeln(
          e.value == null
              ? 'Identity guard ${e.key}: unguarded (no reference)'
              : 'Identity guard ${e.key}: every timed .nm equals ${e.value}',
        );
      }
    }
    if (core.isNotEmpty) {
      _writeCore(out);
    }
    if (flutter != null) {
      out
        ..writeln()
        ..write(
          flutter!.formatStdoutTable(
            referenceSummary: referenceSummary,
            candidateSummary: candidateSummary,
            hostSummary: hostSummary,
          ),
        );
    }
    out
      ..writeln()
      ..writeln('Limitations:');
    for (final String l in limitations) {
      out.writeln('  - $l');
    }
    out
      ..writeln()
      ..writeln(
        diagnostic
            ? 'Overall verdict: DIAGNOSTIC (not a gating run: '
                  '${diagnosticReasons.join('; ')})'
            : 'Overall verdict: ${measuredVerdict.label} (exit $exitCode)',
      );
    return out.toString();
  }

  void _writeCpu(StringBuffer out) {
    final double? pre = preflightForeignCores;
    out.writeln(
      'CPU:       pre-flight foreign '
      '${pre != null ? pre.toStringAsFixed(2) : 'unavailable'} cores, bound '
      '${foreignBoundCores.toStringAsFixed(2)}',
    );
    final Map<String, List<CpuUnitRecord>> bySuite =
        <String, List<CpuUnitRecord>>{};
    for (final CpuUnitRecord r in cpuUnits) {
      bySuite.putIfAbsent(r.suite, () => <CpuUnitRecord>[]).add(r);
    }
    for (final MapEntry<String, List<CpuUnitRecord>> e in bySuite.entries) {
      double sum = 0.0;
      double max = 0.0;
      for (final CpuUnitRecord r in e.value) {
        sum += r.cpu.foreignCores;
        max = math.max(max, r.cpu.foreignCores);
      }
      out.writeln(
        'CPU ${e.key}: ${e.value.length} units, foreign mean '
        '${(sum / e.value.length).toStringAsFixed(2)} max '
        '${max.toStringAsFixed(2)} cores, '
        '${e.value.where((CpuUnitRecord r) => r.repeated).length} repeated, '
        '${e.value.where((CpuUnitRecord r) => r.marked).length} marked',
      );
    }
    for (final CpuUnitRecord r in cpuUnits.where(
      (CpuUnitRecord r) => r.repeated,
    )) {
      out.writeln(
        '  repeated ${r.suite} ${r.label}: '
        '${r.firstAttempt!.foreignCores.toStringAsFixed(2)} -> '
        '${r.cpu.foreignCores.toStringAsFixed(2)} cores'
        '${r.marked ? ' (marked)' : ''}; top: ${r.topProcesses.join(' | ')}',
      );
    }
  }

  void _writeCountedRow(
    StringBuffer out,
    CoreLayoutResult r,
    String Function(double) pct,
  ) {
    final List<String> labels = r.decision.labels;
    out.writeln(
      '${r.id.padRight(44)} ${r.gated ? 'gated   ' : 'reported'} counted  '
      '${r.verdict.label}${labels.isEmpty ? '' : ': ${labels.join('; ')}'}',
    );
    final StringBuffer work = StringBuffer('    work');
    for (final MapEntry<String, WorkDelta> e in r.work.entries) {
      work.write(
        '  ${e.key} ${pct(e.value.delta)}'
        '${e.value.meanDelta == null ? '' : ' mean ${pct(e.value.meanDelta!)}'}',
      );
    }
    out
      ..writeln(work.toString())
      ..writeln('    no time, RSS or A/A measure (counted row)');
    if (r.decision.acceptedLabel != null) {
      final String pair = r.work.keys.single;
      final String causes = r.decision.acceptedCauses.join('; ');
      out.writeln(
        '    ${r.decision.acceptedLabel}: work $pair '
        '${pct(r.work[pair]!.delta)}${causes.isEmpty ? '' : ' ($causes)'}',
      );
    }
  }

  void _writeCore(StringBuffer out) {
    String ratio(double log) => '${math.exp(log).toStringAsFixed(4)}x';
    String pct(double d) =>
        '${d >= 0 ? '+' : ''}${(d * 100).toStringAsFixed(3)}%';
    final List<String> pairs = <String>[
      for (final (String, String) p in layoutPairs(purpose)) '${p.$1}/${p.$2}',
    ];
    final String rss = '${rssPair(purpose).$1}/${rssPair(purpose).$2}';
    final bool card = purpose == LayoutPurpose.card;
    final String line = '+${(workLine * 100).toStringAsFixed(2)}%';
    final String over = timeBlockRatio.toStringAsFixed(2);
    final String est = timeListEstimate.toStringAsFixed(3);
    final String up = timeListUpper.toStringAsFixed(3);
    out
      ..writeln()
      ..writeln(
        card
            ? 'Core: work blocks at a pooled H/B timed-instructions-per-op '
                  'delta >= $line (cause card); time never blocks: an H/B '
                  'estimate > $est or upper bound > $up lists the row, and '
                  'an H/R estimate > $over lists it as "$cardOverReferenceLabel". '
                  'B/R and H/R work >= $line and H/R or B/R time > $est go '
                  'to the base-debt section, held for 0.3.0, which never '
                  'changes the verdict or the exit code.'
            : 'Core: work blocks at a pooled H/R timed-instructions-per-op '
                  'delta >= $line; an H/R estimate > $over lists the row as '
                  '"$overReferenceLabel" when the work is under the line and '
                  'blocks it otherwise; an estimate > $est or an upper bound '
                  '> $up lists it.',
      )
      ..writeln(
        'Work is L0-L${workCountSlots - 1} x $workCountRounds rounds per '
        'side, each run the median over its timed samples of instructions '
        'per op (the mean of those samples beside it, never judged), so the '
        'work of a rare GC pause no longer counts; a change that allocates '
        'more still shows in its own instructions and in the RSS bound. '
        "R'/R work outside ±${(workVoidBand * 100).toStringAsFixed(2)}% "
        'voids the row (REVIEW).',
      );
    for (final MapEntry<String, List<String>> e in countRuntimeFlags.entries) {
      out.writeln(
        '${e.key} counts its work with ${e.value.join(' ')}: its work '
        'excludes GC, and its allocation is bounded only by peak RSS on '
        'the timed runs. The $firstEditCountNewGenSemiSizeMb MB semi-space '
        'completes its first-touch faults (samples 0-1 at ~6 M instructions '
        'against ~4.2 M after) and 2 scavenges before sample 8, so a run\'s '
        'figure is the median of its last $steadySampleCount counted samples '
        '(samples 8..14), the steady regime free of GC; a steady sample more '
        'than ${(steadySpreadLimit * 100).toStringAsFixed(0)}% from their '
        'median voids its work (REVIEW). The mean beside it is over all '
        'samples.',
      );
    }
    out.writeln(
      '$rss RSS <= 1.10; 49 layouts when the H/R'
      '${card ? ' or H/B' : ''} SE > 0.25%. Time is the geomean of '
      'per-layout values [its t upper bound], each round the median of '
      'index-paired sample log ratios, with the mean of those logs beside '
      'it.',
    );
    for (final CoreLayoutResult r in core) {
      final List<String> labels = r.decision.labels;
      if (r.countedOnly) {
        _writeCountedRow(out, r, pct);
        continue;
      }
      out.writeln(
        '${r.id.padRight(44)} ${r.gated ? 'gated   ' : 'reported'} '
        'n=${r.pools.values.first.n}${r.extended ? ' (extended)' : ''}  '
        '${r.verdict.label}${labels.isEmpty ? '' : ': ${labels.join('; ')}'}',
      );
      final StringBuffer time = StringBuffer('    time');
      for (final String p in pairs) {
        final PooledStats s = r.pools[p]!;
        time.write(
          '  $p ${ratio(s.mean)} [${ratio(s.upper)}] '
          'mean-of-logs ${ratio(r.meanLogPools[p]!.mean)}',
        );
      }
      out.writeln(time.toString());
      final StringBuffer work = StringBuffer('    work');
      for (final String p in pairs) {
        final WorkDelta d = r.work[p]!;
        work.write(
          '  $p ${pct(d.delta)}'
          '${d.meanDelta == null ? '' : ' mean ${pct(d.meanDelta!)}'}',
        );
      }
      final List<double> spreads = <double>[
        for (final WorkDelta d in r.work.values)
          if (d.steadySpread != null) d.steadySpread!,
      ];
      if (spreads.isNotEmpty) {
        work.write(
          '  steady spread '
          '${(spreads.reduce(math.max) * 100).toStringAsFixed(2)}%',
        );
      }
      if (r.work.values.any((WorkDelta d) => d.fullSampleFallback)) {
        work.write(
          '  full-sample median (tiny run: fewer than $steadySampleCount '
          'samples, no steady check)',
        );
      }
      out
        ..writeln(work.toString())
        ..writeln(
          '    RSS $rss ${r.rssRatio.toStringAsFixed(3)}x'
          '${r.decision.rssBlocks ? ' (> 1.10)' : ''}',
        );
      if (r.decision.acceptedLabel != null) {
        final String workPair = card ? 'H/B' : 'H/R';
        final List<String> figures = <String>[
          if (r.decision.workAccepted)
            'work $workPair ${pct(r.work[workPair]!.delta)}',
          if (r.decision.timeAccepted)
            'time H/R ${ratio(r.pools['H/R']!.mean)}',
        ];
        final String causes = r.decision.acceptedCauses.join('; ');
        out.writeln(
          '    ${r.decision.acceptedLabel}: ${figures.join(', ')}'
          '${causes.isEmpty ? '' : ' ($causes)'}',
        );
      }
      if (r.decision.rssBlocks) {
        final (String numSide, String denSide) = rssPair(purpose);
        for (final String side in <String>[numSide, denSide]) {
          final RssSideSpread? spread = r.rssSpread[side];
          if (spread != null) {
            out.writeln(
              '      $side: n=${spread.n} '
              'min ${spread.minMiB.toStringAsFixed(1)} MiB '
              'median ${spread.medianMiB.toStringAsFixed(1)} MiB '
              'max ${spread.maxMiB.toStringAsFixed(1)} MiB'
              '${spread.maxLaunch != null ? ' (launch ${spread.maxLaunch})' : ''}',
            );
          }
        }
      }
      final WorstLayout? worst = r.worstLayout;
      if (worst != null) {
        out.writeln(
          '    H/R layouts over ${timeBlockRatio.toStringAsFixed(2)}: '
          '${worst.over}, largest L${worst.slot} '
          '${worst.ratio.toStringAsFixed(4)}x; profile with: '
          '${worst.sampleCommand}',
        );
      }
    }
    out.writeln(
      'Core verdict: ${overallLayoutVerdict(<WorkloadVerdict>[for (final CoreLayoutResult r in core)
        if (r.gated) r.verdict]).label}',
    );
    if (card) {
      final List<CoreLayoutResult> debt = <CoreLayoutResult>[
        for (final CoreLayoutResult r in core)
          if (r.decision.baseDebt.isNotEmpty) r,
      ];
      out.writeln(
        'Base debt (held for 0.3.0; never changes this card\'s verdict or '
        'exit code): ${debt.isEmpty ? 'none' : '${debt.length} row${debt.length == 1 ? '' : 's'}'}',
      );
      for (final CoreLayoutResult r in debt) {
        out.writeln(
          '  ${r.id.padRight(44)} '
          '${r.decision.baseDebt.map((BaseDebt d) => d.label).join('; ')}',
        );
      }
    }
  }
}
