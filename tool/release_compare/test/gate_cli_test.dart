import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void _writeFakeEngineCheckout(
  Directory root, {
  required String version,
  required String coreExportsSource,
}) {
  final Directory coreLib = Directory(
    '${root.path}/packages/markdown_engine/lib',
  )..createSync(recursive: true);
  Directory('${root.path}/packages/markdown_engine_flutter')
      .createSync(recursive: true);
  File('${root.path}/packages/markdown_engine/pubspec.yaml')
      .writeAsStringSync('name: markdown_engine\nversion: $version\n');
  File('${coreLib.path}/markdown_engine.dart')
      .writeAsStringSync(coreExportsSource);
  File('${root.path}/packages/markdown_engine_flutter/pubspec.yaml')
      .writeAsStringSync('name: markdown_engine_flutter\nversion: $version\n');
}

String _templateDir() {
  final String cwd = Directory.current.absolute.path;
  for (final String c in <String>[cwd, '$cwd/tool/release_compare']) {
    if (File('$c/lib/core_workloads.dart').existsSync()) {
      return c;
    }
  }
  throw StateError('Unable to locate tool/release_compare from $cwd.');
}

/// A clock whose foreign CPU stays at [foreignCores] cores.
final class _SteadyClock implements CpuClock {
  _SteadyClock(this.foreignCores);

  final double foreignCores;
  int _reads = 0;

  /// How many snapshots the run has taken.
  int get reads => _reads;

  @override
  CpuSnapshot? read() {
    final int r = _reads++;
    return CpuSnapshot(
      cpuTicks: <List<int>>[
        <int>[(r * foreignCores * 100).round(), 0, 0, 0],
      ],
      ticksPerSecond: 100,
      ownSeconds: 0,
      wallMicros: r * 1000000,
    );
  }
}

/// A [GateStager] that stages nothing and reports every side as building.
Future<GateStaging> _emptyStaging(GateRunPlan plan) async => GateStaging(
  sides: const <StagedSide>[],
  coreDirs: const <String, String>{},
);

PooledStats _pool(double ratio) =>
    poolLayoutValues(List<double>.filled(25, math.log(ratio)));

WorkDelta _flat() => WorkDelta(
  logDelta: 0.0,
  perLayout: List<double>.filled(workCountSlots, 0.0),
);

CoreLayoutResult _row(
  String id,
  CoreWorkRuleDecision decision, {
  bool gated = true,
}) => CoreLayoutResult(
  id: id,
  gated: gated,
  pools: decision.time,
  meanLogPools: decision.time,
  perLayout: <String, List<double>>{
    'H/R': List<double>.filled(25, 0.0),
    "R'/R": List<double>.filled(25, 0.0),
  },
  extended: false,
  decision: decision,
);

/// A row whose decision carries [verdict] over flat time and work.
CoreLayoutResult _core(
  String id,
  WorkloadVerdict verdict, {
  bool gated = true,
}) => _row(
  id,
  CoreWorkRuleDecision(
    work: <String, WorkDelta>{'H/R': _flat(), "R'/R": _flat()},
    time: <String, PooledStats>{'H/R': _pool(1.0), "R'/R": _pool(1.0)},
    rssRatio: 1.0,
    workBlocks: verdict == WorkloadVerdict.block,
    workVoid: verdict == WorkloadVerdict.review,
    workCause: null,
    timeBlocks: false,
    timeListed: verdict == WorkloadVerdict.listed,
    verdict: verdict,
  ),
  gated: gated,
);

void main() {
  group('Gate CLI: purposes, DIAGNOSTIC, ledger and VOID', () {
    late Directory sandbox;
    late String repoRoot;
    late Directory ref;
    late Directory cand;
    late String ledger;
    final Map<String, TreeState> trees = <String, TreeState>{};

    // Keys are path suffixes, since checkouts resolve to canonical paths.
    TreeState treeOf(String dir) {
      for (final MapEntry<String, TreeState> e in trees.entries) {
        if (dir.endsWith(e.key)) {
          return e.value;
        }
      }
      return (tree: 'tree-of-$dir', headSha: 'sha', clean: true);
    }

    setUp(() {
      repoRoot = Directory(_templateDir()).parent.parent.path;
      sandbox = Directory.systemTemp.createTempSync('rc_gate_cli_');
      ref = Directory('${sandbox.path}/ref_021');
      cand = Directory('${sandbox.path}/cand_030');
      _writeFakeEngineCheckout(
        ref,
        version: '0.2.1',
        coreExportsSource: "export 'src/engine.dart' show MarkdownEngine;\n",
      );
      _writeFakeEngineCheckout(
        cand,
        version: '0.3.0',
        coreExportsSource: "export 'src/engine.dart' show MarkdownEngine;\n",
      );
      ledger = '${sandbox.path}/ledger.jsonl';
      trees.clear();
    });
    tearDown(() => sandbox.deleteSync(recursive: true));

    Future<int> run(
      List<String> extra, {
      double foreign = 0.5,
      List<CoreLayoutResult> core = const <CoreLayoutResult>[],
      List<CpuUnitRecord> units = const <CpuUnitRecord>[],
      bool macOS = true,
      void Function()? onSuites,
      void Function(GateRunPlan plan)? onPlan,
      void Function(GateStaging staging)? onStaging,
      Error? suitesThrow,
      Map<String, String> env = const <String, String>{},
      GateStager? stager,
      _SteadyClock? clock,
    }) => runReleaseCompareCli(
      <String>[
        '--repo-root=$repoRoot',
        '--reference=${ref.path}',
        '--run-dir=${sandbox.path}/run',
        // A gating release run guards R; tests that set --guard pass their
        // own.
        if (!extra.any((String a) => a.startsWith('--guard')))
          '--guard=R=${sandbox.path}/refs/R',
        ...extra,
      ],
      cpuClock: clock ?? _SteadyClock(foreign),
      idlePreflightWindow: Duration.zero,
      environment: <String, String>{'HOME': sandbox.path, ...env},
      treeStateOf: treeOf,
      hostIsMacOS: macOS,
      injectedCpuUnits: units,
      stageSuites: stager ?? _emptyStaging,
      executeSuites: (GateRunPlan plan, GateStaging staging) async {
        onSuites?.call();
        onPlan?.call(plan);
        onStaging?.call(staging);
        if (suitesThrow != null) {
          throw suitesThrow;
        }
        return (
          core: core,
          layouts: null,
          flutter: const <WorkloadComparisonResult>[],
          flutterRss: const <RssComparisonResult>[],
        );
      },
    );

    List<Map<String, Object?>> ledgerLines(String path) =>
        File(path)
            .readAsLinesSync()
            .map((String l) => jsonDecode(l) as Map<String, Object?>)
            .toList();

    test('a clean release run exits 0 on PASS, records attempt 1 as clean, and a second run on identical content is refused; REVIEW exits 3 '
        '(Mutation: allow a rerun after PASS, or exit 0 on REVIEW)', () async {
      // Mutation: allow a rerun after PASS, or exit 0 on REVIEW.
      final String defaultLedger =
          '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
      final List<String> args = <String>['--candidate=${cand.path}'];
      expect(
        await run(
          args,
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
        ),
        0,
      );
      final List<Map<String, Object?>> lines = ledgerLines(defaultLedger);
      expect(lines.single['verdict'], 'PASS');
      expect(lines.single['attempt'], 1);
      expect(lines.single['diagnostic'], isFalse);
      expect(lines.single['clean'], isTrue);
      expect(await run(args), 2);
      // Different content is allowed and counts as attempt 2.
      trees['cand_030/packages'] = (tree: 'other', headSha: 's', clean: true);
      expect(
        await run(
          args,
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.review)],
        ),
        3,
      );
      expect(ledgerLines(defaultLedger).last['attempt'], 2);
      expect(ledgerLines(defaultLedger).last['verdict'], 'REVIEW');
      expect(ledgerLines(defaultLedger).last['clean'], isFalse);
      // REVIEW leaves a repeat on identical content open.
      expect(
        await run(
          args,
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
        ),
        0,
      );
    });

    test('RELEASE_COMPARE_LEDGER names the default ledger: a run without --ledger, or with --ledger set to the same path, gates and appends there, and any other --ledger is DIAGNOSTIC; an empty value falls back to the per-user default '
        '(Mutation: ignore RELEASE_COMPARE_LEDGER, or compare --ledger against the per-user default only)', () async {
      // Mutation: ignore RELEASE_COMPARE_LEDGER, or compare --ledger against
      // the per-user default only.
      final String envLedger = '${sandbox.path}/kept/ledger.jsonl';
      final Map<String, String> env = <String, String>{
        releaseCompareLedgerEnv: envLedger,
      };
      final List<CoreLayoutResult> pass = <CoreLayoutResult>[
        _core('w', WorkloadVerdict.pass),
      ];
      expect(
        await run(<String>['--candidate=${cand.path}'], core: pass, env: env),
        0,
      );
      expect(ledgerLines(envLedger).single['diagnostic'], isFalse);
      expect(
        File('${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl')
            .existsSync(),
        isFalse,
      );
      trees['cand_030/packages'] = (tree: 'second', headSha: 's', clean: true);
      expect(
        await run(
          <String>['--candidate=${cand.path}', '--ledger=$envLedger'],
          core: pass,
          env: env,
        ),
        0,
      );
      expect(ledgerLines(envLedger).last['attempt'], 2);
      trees['cand_030/packages'] = (tree: 'third', headSha: 's', clean: true);
      expect(
        await run(
          <String>['--candidate=${cand.path}', '--ledger=$ledger'],
          core: pass,
          env: env,
        ),
        1,
      );
      expect(ledgerLines(ledger).single['diagnostic'], isTrue);
      expect(
        defaultLedgerPath(<String, String>{
          'HOME': '/h',
          releaseCompareLedgerEnv: '',
        }),
        '/h/.markdown_engine/release_compare/ledger.jsonl',
      );
    });

    test('a run that reuses a run directory starts rss_samples.jsonl empty before its suites '
        '(Mutation: drop the rssLog.begin() call before the suites)', () async {
      // Mutation: drop the rssLog.begin() call before the suites.
      final File log = File('${sandbox.path}/run/$rssSamplesFileName')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"stale":"line from an earlier run"}\n');
      int? lengthAtSuites;
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
          onPlan: (GateRunPlan plan) => lengthAtSuites = log.lengthSync(),
        ),
        0,
      );
      expect(lengthAtSuites, 0);
    });

    test('a 1.0300 row makes the run LISTED with exit 4, recorded as not clean, and an identical repeat is refused; BLOCK exits 1 and REVIEW outranks LISTED '
        '(Mutation: exit 0 on LISTED, or record LISTED as clean)', () async {
      // Mutation: exit 0 on LISTED, or record LISTED as clean.
      final String defaultLedger =
          '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
      final List<String> args = <String>['--candidate=${cand.path}'];
      final CoreWorkRuleDecision at1030 = decideWorkRule(
        time: <String, PooledStats>{'H/R': _pool(1.0300), "R'/R": _pool(1.0)},
        work: <String, WorkDelta>{'H/R': _flat(), "R'/R": _flat()},
      );
      expect(at1030.verdict, WorkloadVerdict.listed);
      final List<CoreLayoutResult> listed = <CoreLayoutResult>[
        _row('w', at1030),
        _core('ok', WorkloadVerdict.pass),
      ];
      final GateRunReport report = GateRunReport(
        purpose: LayoutPurpose.release,
        hostSummary: 'h',
        core: listed,
      );
      expect(report.verdictLabel, 'LISTED');
      expect(report.exitCode, 4);
      expect(report.clean, isFalse);
      expect(await run(args, core: listed), 4);
      final Map<String, Object?> line = ledgerLines(defaultLedger).single;
      expect(line['verdict'], 'LISTED');
      expect(line['clean'], isFalse);
      expect(await run(args, core: listed), 2);
      trees['cand_030/packages'] = (tree: 'blocked', headSha: 's', clean: true);
      expect(
        await run(
          args,
          core: <CoreLayoutResult>[
            _core('a', WorkloadVerdict.listed),
            _core('b', WorkloadVerdict.review),
            _core('c', WorkloadVerdict.block),
          ],
        ),
        1,
      );
      expect(ledgerLines(defaultLedger).last['verdict'], 'BLOCK');
      expect(ledgerLines(defaultLedger).last['clean'], isFalse);
      expect(
        GateRunReport(
          purpose: LayoutPurpose.release,
          hostSummary: 'h',
          core: <CoreLayoutResult>[
            _core('a', WorkloadVerdict.listed),
            _core('b', WorkloadVerdict.review),
          ],
        ).exitCode,
        3,
      );
    });

    test(
      'an error after admission exits 2 and appends an ERROR ledger line with the attempt, the trees and the error class, and the next run counts it as an attempt '
      '(Mutation: let an error escape the CLI, or write no ledger line for it)',
      () async {
        // Mutation: let an error escape the CLI, or write no ledger line for
        // it.
        final String defaultLedger =
            '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
        final List<String> args = <String>['--candidate=${cand.path}'];
        expect(
          await run(args, suitesThrow: StateError('worker payload missing')),
          2,
        );
        final Map<String, Object?> line = ledgerLines(defaultLedger).single;
        expect(line['verdict'], 'ERROR');
        expect(line['attempt'], 1);
        expect(line['error'], 'StateError');
        expect(line['headTree'], contains('cand_030/packages'));
        expect(line['harnessTree'], contains('release_compare'));
        expect(await run(args, suitesThrow: LayoutBuildError('invariant')), 2);
        expect(ledgerLines(defaultLedger).last['error'], 'LayoutBuildError');
        expect(ledgerLines(defaultLedger).last['attempt'], 2);
        expect(
          await run(
            args,
            core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
          ),
          0,
        );
        expect(ledgerLines(defaultLedger).last['attempt'], 3);
      },
    );

    test('a side that does not build exits 2 before the idle pre-flight and '
        'before admission: no ledger line, no suites, and the stages it made '
        'are removed (Mutation: stage inside admitted(), stage after the '
        'pre-flight, or keep the stages of a refused run)', () async {
      // Mutation: stage inside admitted(), stage after the pre-flight, or
      // keep the stages of a refused run.
      final String defaultLedger =
          '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
      final _SteadyClock clock = _SteadyClock(0.5);
      int? readsAtStaging;
      bool ran = false;
      expect(
        await run(
          <String>['--candidate=${cand.path}', '--wait-for-idle=30m'],
          clock: clock,
          onSuites: () => ran = true,
          stager: (GateRunPlan plan) async {
            readsAtStaging = clock.reads;
            File('${plan.runDir}/stage/R/lib/core_workloads.dart')
              ..createSync(recursive: true)
              ..writeAsStringSync('// staged');
            throw LayoutBuildError('R does not compile against its packages');
          },
        ),
        2,
      );
      expect(readsAtStaging, 0);
      expect(clock.reads, 0);
      expect(ran, isFalse);
      expect(File(defaultLedger).existsSync(), isFalse);
      expect(Directory('${sandbox.path}/run').existsSync(), isFalse);

      // A run directory that already existed is kept; only its stages go.
      final Directory kept = Directory('${sandbox.path}/run')..createSync();
      File('${kept.path}/notes.txt').writeAsStringSync('kept');
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          stager: (GateRunPlan plan) async {
            Directory('${plan.runDir}/stage/H').createSync(recursive: true);
            throw LayoutBuildError('H does not compile');
          },
        ),
        2,
      );
      expect(File('${kept.path}/notes.txt').existsSync(), isTrue);
      expect(Directory('${kept.path}/stage').existsSync(), isFalse);
      expect(File(defaultLedger).existsSync(), isFalse);
    });

    test('the suites run on the staging checked before admission, after the '
        'pre-flight, and the run removes its Flutter stages when it ends, on '
        'an error, on a VOID pre-flight and on PASS; a ledger line keeps the '
        'core stages of the run directory it names: the ERROR line names it '
        'and keeps them, the VOID line names none and removes them '
        '(Mutation: stage again in the executor, skip GateStaging.dispose, '
        'keep the core stages of a VOID run, or write the ERROR line without '
        'its run directory)', () async {
      // Mutation: stage again in the executor, skip GateStaging.dispose,
      // keep the core stages of a VOID run, or write the ERROR line without
      // its run directory.
      final String defaultLedger =
          '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
      final List<String> order = <String>[];
      late Directory flutterRoot;
      late GateStaging staged;
      late String stagedRunDir;
      Future<GateStaging> stager(GateRunPlan plan) async {
        order.add('stage');
        stagedRunDir = plan.runDir;
        Directory('${plan.runDir}/stage/R').createSync(recursive: true);
        flutterRoot = Directory.systemTemp.createTempSync('rc_cli_stage_');
        staged = GateStaging(
          sides: const <StagedSide>[],
          coreDirs: <String, String>{'R': '${plan.runDir}/stage/R'},
          flutterTempRoot: flutterRoot,
        );
        return staged;
      }

      // ERROR and VOID leave a repeat open, so the PASS run comes last.
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          stager: stager,
          suitesThrow: LayoutBuildError('invariant'),
        ),
        2,
      );
      expect(flutterRoot.existsSync(), isFalse);
      expect(Directory('${sandbox.path}/run/stage/R').existsSync(), isTrue);
      final Map<String, Object?> errorLine = ledgerLines(defaultLedger).last;
      expect(errorLine['verdict'], 'ERROR');
      expect(errorLine['runDir'], stagedRunDir);
      expect(Directory('$stagedRunDir/stage/R').existsSync(), isTrue);

      Directory('${sandbox.path}/run').deleteSync(recursive: true);
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          foreign: 5.0,
          stager: stager,
        ),
        3,
      );
      expect(flutterRoot.existsSync(), isFalse);
      expect(Directory('${sandbox.path}/run').existsSync(), isFalse);
      final Map<String, Object?> voidLine = ledgerLines(defaultLedger).last;
      expect(voidLine['verdict'], 'VOID');
      expect(voidLine.containsKey('runDir'), isFalse);

      order.clear();
      final _SteadyClock clock = _SteadyClock(0.5);
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
          clock: clock,
          stager: stager,
          onStaging: (GateStaging s) {
            order.add('suites after ${clock.reads > 0 ? '' : 'no '}reads');
            expect(identical(s, staged), isTrue);
            expect(flutterRoot.existsSync(), isTrue);
          },
        ),
        0,
      );
      expect(order, <String>['stage', 'suites after reads']);
      expect(flutterRoot.existsSync(), isFalse);
      expect(Directory('${sandbox.path}/run/stage/R').existsSync(), isTrue);
    });

    test('DIAGNOSTIC runs (a subset, --tiny, --skip-idle-check, a dirty tree, a non-macOS host or a non-default ledger) exit 1 when everything passes and still write a ledger line '
        '(Mutation: let --skip-idle-check or --tiny exit 0, write no ledger line for DIAGNOSTIC, or accept a non-default ledger as gating)', () async {
      // Mutation: let --skip-idle-check or --tiny exit 0, write no ledger
      // line for DIAGNOSTIC, or accept a non-default ledger as gating.
      final List<CoreLayoutResult> pass = <CoreLayoutResult>[
        _core('core_small_parse_html_default', WorkloadVerdict.pass),
      ];
      final String l = '--ledger=$ledger';
      expect(await run(<String>['--candidate=${cand.path}', l], core: pass), 1);
      final String gatingLedger =
          '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
      for (final List<String> flags in <List<String>>[
        <String>['--workload=core_small_parse_html_default'],
        <String>['--tiny'],
        <String>['--skip-idle-check'],
        <String>['--core-only'],
      ]) {
        expect(
          await run(<String>['--candidate=${cand.path}', ...flags], core: pass),
          1,
          reason: '$flags',
        );
      }
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          core: pass,
          macOS: false,
        ),
        1,
      );
      trees['cand_030/packages'] = (tree: null, headSha: 'sha', clean: false);
      expect(await run(<String>['--candidate=${cand.path}'], core: pass), 1);
      final List<Map<String, Object?>> lines = ledgerLines(gatingLedger);
      expect(lines, hasLength(6));
      expect(
        lines.every((Map<String, Object?> e) => e['diagnostic'] == true),
        isTrue,
      );
      expect(lines.last['dirty'], isTrue);
      expect(
        lines.every((Map<String, Object?> e) => e['verdict'] == 'DIAGNOSTIC'),
        isTrue,
      );
      expect(ledgerLines(ledger).single['diagnostic'], isTrue);
    });

    test('a busy pre-flight is VOID (exit 3) without running suites; marked units past 10% void the run and withhold statistics from the JSON '
        '(Mutation: run the suites on a busy host, exit 2 on VOID, or print the measured verdict of a VOID run)', () async {
      // Mutation: run the suites on a busy host, exit 2 on VOID, or print the
      // measured verdict of a VOID run.
      bool ran = false;
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          foreign: 5.0,
          onSuites: () => ran = true,
        ),
        3,
      );
      expect(ran, isFalse);
      const CpuUnitRecord marked = CpuUnitRecord(
        suite: 'core',
        label: 'L3 rot0 w',
        cpu: UnitCpu(wallSeconds: 1, foreignCores: 3.0, ownCores: 1),
        firstAttempt: UnitCpu(wallSeconds: 1, foreignCores: 3.2, ownCores: 1),
        repeated: true,
        marked: true,
      );
      trees['cand_030/packages'] = (tree: 'voided', headSha: 's', clean: true);
      final GateRunReport report = GateRunReport(
        purpose: LayoutPurpose.release,
        hostSummary: 'Test Host',
        cpuUnits: const <CpuUnitRecord>[marked],
        cpuVoid: true,
        core: <CoreLayoutResult>[_core('w', WorkloadVerdict.block)],
      );
      expect(report.verdictLabel, 'VOID');
      expect(report.exitCode, 3);
      final Map<String, Object?> json = report.toJson();
      expect(json['schemaVersion'], 10);
      expect(json['voided'], isTrue);
      expect(json.containsKey('core'), isFalse);
      final String text = report.formatText(
        referenceSummary: 'r',
        candidateSummary: 'c',
      );
      expect(text, contains('Overall verdict: VOID'));
      expect(text, isNot(contains('BLOCK')));
      expect(
        await run(
          <String>['--candidate=${cand.path}'],
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
          units: const <CpuUnitRecord>[marked],
        ),
        3,
      );
    });

    test(
      'reported workloads never change the overall verdict; a gated BLOCK does '
      '(Mutation: count reported workloads in the overall verdict)',
      () {
        // Mutation: count reported workloads in the overall verdict.
        GateRunReport r(List<CoreLayoutResult> core) => GateRunReport(
          purpose: LayoutPurpose.card,
          hostSummary: 'h',
          core: core,
        );
        expect(
          r(<CoreLayoutResult>[
            _core('g', WorkloadVerdict.pass),
            _core('rep', WorkloadVerdict.block, gated: false),
          ]).verdictLabel,
          'PASS',
        );
        expect(
          r(<CoreLayoutResult>[_core('g', WorkloadVerdict.block)]).verdictLabel,
          'BLOCK',
        );
        expect(
          r(<CoreLayoutResult>[_core('g', WorkloadVerdict.review)]).exitCode,
          3,
        );
      },
    );

    test('--guard takes side=dir per side of the purpose, expands a leading ~/ from HOME, and refuses a malformed value, a repeated side or a side the purpose lacks with exit 2 '
        '(Mutation: accept a side the purpose lacks, or pass ~/ through unexpanded)', () async {
      // Mutation: accept a side the purpose lacks, or pass ~/ through
      // unexpanded.
      Map<String, String>? seen;
      expect(
        await run(
          <String>[
            '--candidate=${cand.path}',
            '--guard',
            'R=~/scratch/calibration-e/R',
            "--guard=R'=refs/aa",
          ],
          core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
          onPlan: (GateRunPlan plan) => seen = plan.guardReferences,
        ),
        0,
      );
      expect(seen!['R'], '${sandbox.path}/scratch/calibration-e/R');
      expect(seen!["R'"], endsWith('/refs/aa'));
      expect(seen!["R'"], startsWith('/'));
      for (final List<String> bad in <List<String>>[
        <String>['--guard=B=/x'],
        <String>['--guard=R'],
        <String>['--guard=R=/x', '--guard=R=/y'],
      ]) {
        trees['cand_030/packages'] = (
          tree: 'bad-${bad.join()}',
          headSha: 's',
          clean: true,
        );
        expect(
          await run(<String>['--candidate=${cand.path}', ...bad]),
          2,
          reason: '$bad',
        );
      }
      expect(
        parseReleaseCompareArgs(<String>[
          '--purpose=card',
          '--card=c',
          '--base=/b',
          '--guard=B=/x',
        ]).guardReferences,
        <String, String>{'B': '/x'},
      );
    });

    test('a gating run with R unguarded, or a card run with R\' or B unguarded, is DIAGNOSTIC; a card\'s H may stay unguarded and is disclosed '
        '(Mutation: let a card run with B unguarded gate)', () async {
      // Mutation: let a card run with B unguarded gate.
      final String defaultLedger =
          '${sandbox.path}/.markdown_engine/release_compare/ledger.jsonl';
      final List<CoreLayoutResult> pass = <CoreLayoutResult>[
        _core('w', WorkloadVerdict.pass),
      ];
      expect(
        await run(<String>[
          '--candidate=${cand.path}',
          '--guard=H=/h',
        ], core: pass),
        1,
      );
      expect(ledgerLines(defaultLedger).last['verdict'], 'DIAGNOSTIC');
      final Directory base = Directory('${sandbox.path}/base_030');
      _writeFakeEngineCheckout(
        base,
        version: '0.3.0',
        coreExportsSource: "export 'src/engine.dart' show MarkdownEngine;\n",
      );
      final List<CoreLayoutResult> cardPass = <CoreLayoutResult>[
        _row(
          'w',
          decideWorkRule(
            time: <String, PooledStats>{
              for (final String p in <String>['H/R', 'H/B', 'B/R', "R'/R"])
                p: _pool(1.0),
            },
            work: <String, WorkDelta>{
              for (final String p in <String>['H/R', 'H/B', 'B/R', "R'/R"])
                p: _flat(),
            },
          ),
        ),
      ];
      final List<String> card = <String>[
        '--purpose=card',
        '--card=c1',
        '--candidate=${cand.path}',
        '--base=${base.path}',
      ];
      expect(
        await run(<String>[
          ...card,
          '--guard=R=/r',
          "--guard=R'=/a",
        ], core: cardPass),
        1,
      );
      expect(ledgerLines(defaultLedger).last['diagnostic'], isTrue);
      expect(
        await run(<String>[
          ...card,
          '--guard=R=/r',
          '--guard=B=/b',
        ], core: cardPass),
        1,
      );
      expect(
        await run(<String>[
          ...card,
          '--guard=R=/r',
          "--guard=R'=/a",
          '--guard=B=/b',
        ], core: cardPass),
        0,
      );
      expect(ledgerLines(defaultLedger).last['verdict'], 'PASS');
      expect(ledgerLines(defaultLedger).last['clean'], isTrue);
      expect(
        diagnosticReasonsFor(
          parseReleaseCompareArgs(<String>['--purpose=calibration']),
          hostIsMacOS: true,
          defaultLedger: '',
          trees: const <String, TreeState>{},
        ),
        isEmpty,
      );
      expect(
        diagnosticReasonsFor(
          parseReleaseCompareArgs(<String>['--purpose=release']),
          hostIsMacOS: true,
          defaultLedger: '',
          trees: const <String, TreeState>{},
        ),
        <String>['no --guard reference for R'],
      );
    });

    test('reference and candidate validation still refuse with exit 2 '
        '(Mutation: allow reference == candidate outside calibration, or skip the v0.2.1 version check)', () async {
      // Mutation: allow reference == candidate outside calibration, or skip
      // the v0.2.1 version check.
      expect(await run(<String>['--candidate=${ref.path}']), 2);
      final Directory wrong = Directory('${sandbox.path}/ref_010');
      _writeFakeEngineCheckout(
        wrong,
        version: '0.1.0',
        coreExportsSource: "export 'src/engine.dart' show MarkdownEngine;\n",
      );
      expect(
        await runReleaseCompareCli(
          <String>[
            '--repo-root=$repoRoot',
            '--reference=${wrong.path}',
            '--purpose=calibration',
          ],
          cpuClock: _SteadyClock(0.5),
          idlePreflightWindow: Duration.zero,
          environment: <String, String>{'HOME': sandbox.path},
          treeStateOf: treeOf,
        ),
        2,
      );
    });

    test(
      'resolveRunDir resolves relative, ~ and default run directories against '
      '--invocation-cwd, including when HOME is unset or empty '
      '(Mutation: resolve --run-dir against Directory.current, or expand ~ / '
      'defaultRunDir against "" or "." when HOME is unset or empty)',
      () async {
        // Mutation: resolve --run-dir against Directory.current, or expand ~ /
        // defaultRunDir against "" or "." when HOME is unset or empty.
        final Directory caller = Directory('${sandbox.path}/caller');
        caller.createSync();
        final Directory home = Directory('${sandbox.path}/home');
        home.createSync();
        expect(caller.absolute.path, isNot(Directory.current.absolute.path));

        Future<String> callerRun(
          List<String> extra,
          Map<String, String> env,
        ) async {
          String? seenRunDir;
          final int code = await runReleaseCompareCli(
            <String>[
              '--repo-root=$repoRoot',
              '--invocation-cwd=${caller.path}',
              '--reference=${ref.path}',
              '--candidate=${cand.path}',
              '--ledger=$ledger',
              ...extra,
            ],
            cpuClock: _SteadyClock(0.5),
            idlePreflightWindow: Duration.zero,
            environment: env,
            treeStateOf: treeOf,
            hostIsMacOS: true,
            now: () => DateTime.utc(2026, 12, 3, 15, 4, 5),
            stageSuites: _emptyStaging,
            executeSuites: (GateRunPlan plan, GateStaging staging) async {
              seenRunDir = plan.runDir;
              return (
                core: <CoreLayoutResult>[_core('w', WorkloadVerdict.pass)],
                layouts: null,
                flutter: const <WorkloadComparisonResult>[],
                flutterRss: const <RssComparisonResult>[],
              );
            },
          );
          expect(code, 1);
          expect(seenRunDir, isNotNull);
          expect(Directory(seenRunDir!).existsSync(), isTrue);
          expect(ledgerLines(ledger).last['runDir'], seenRunDir);
          return seenRunDir!;
        }

        final Map<String, String> homeEnv = <String, String>{'HOME': home.path};
        const Map<String, String> noHome = <String, String>{};
        const Map<String, String> emptyHome = <String, String>{'HOME': ''};
        expect(
          await callerRun(const <String>['--run-dir=rel/sub/../run'], homeEnv),
          '${caller.path}/rel/run',
        );
        expect(
          await callerRun(const <String>['--run-dir=~/runs/r1'], homeEnv),
          '${home.path}/runs/r1',
        );
        expect(
          await callerRun(const <String>['--run-dir=~'], homeEnv),
          home.path,
        );
        expect(
          await callerRun(const <String>['--run-dir=~/runs/no_home'], noHome),
          '${caller.path}/runs/no_home',
        );
        expect(
          await callerRun(const <String>[
            '--run-dir=~/runs/empty_home',
          ], emptyHome),
          '${caller.path}/runs/empty_home',
        );
        expect(
          await callerRun(const <String>['--run-dir=~'], emptyHome),
          caller.path,
        );
        const String stampSuffix =
            '.markdown_engine/release_compare/runs/20261203T150405-release';
        expect(
          await callerRun(const <String>[], noHome),
          '${caller.path}/$stampSuffix',
        );
        expect(
          await callerRun(const <String>[], emptyHome),
          '${caller.path}/$stampSuffix',
        );
        expect(
          await callerRun(const <String>[], <String, String>{
            'HOME': home.path,
            releaseCompareRunsEnv: '${sandbox.path}/kept_runs',
          }),
          '${sandbox.path}/kept_runs/20261203T150405-release',
        );
        expect(
          await callerRun(const <String>[], <String, String>{
            'HOME': home.path,
            releaseCompareRunsEnv: '',
          }),
          '${home.path}/$stampSuffix',
        );
      },
    );
  });

  group('Ledger', () {
    LedgerEntry e({
      String verdict = 'PASS',
      String? card = 'c1',
      String? head = 'h1',
      String? base = 'b1',
      bool diagnostic = false,
      int? attempt,
    }) => LedgerEntry(
      time: '2026-11-29T00:00:00Z',
      purpose: 'card',
      card: card,
      headTree: head,
      baseTree: base,
      harnessTree: 'x1',
      sdk: '3.13.5',
      verdict: verdict,
      diagnostic: diagnostic,
      attempt: attempt,
    );

    test('checkLedger counts attempts per card, flags identical content, and refuses only after PASS, LISTED, BLOCK or FAIL '
        '(Mutation: refuse after VOID or REVIEW, allow a repeat after LISTED, count DIAGNOSTIC lines as attempts, or key attempts by head tree only)', () {
      // Mutation: refuse after VOID or REVIEW, allow a repeat after LISTED,
      // count DIAGNOSTIC lines as attempts, or key attempts by head tree
      // only.
      final List<LedgerEntry> history = <LedgerEntry>[
        e(verdict: 'VOID', attempt: 1),
        e(verdict: 'REVIEW', attempt: 2),
        e(verdict: 'DIAGNOSTIC', diagnostic: true, head: 'h1'),
        e(verdict: 'PASS', card: 'other', head: 'h9', attempt: 1),
      ];
      final LedgerCheck again = checkLedger(history, e(verdict: 'PLANNED'));
      expect(again.attempt, 3);
      expect(again.refusal, isNull);
      expect(again.identicalTo, 2);
      expect(again.diagnosticRunsOnHeadTree, 1);
      expect(again.attemptsOnBaseTree, 3);
      expect(again.header, contains('attempt 3'));
      expect(again.header, contains('identical content to attempt 2'));

      final LedgerCheck afterFail = checkLedger(<LedgerEntry>[
        ...history,
        e(verdict: 'FAIL', attempt: 3),
      ], e(verdict: 'PLANNED'));
      expect(afterFail.refusal, contains('FAIL'));
      for (final String decided in <String>['PASS', 'LISTED', 'BLOCK']) {
        expect(
          checkLedger(<LedgerEntry>[
            ...history,
            e(verdict: decided, attempt: 3),
          ], e(verdict: 'PLANNED')).refusal,
          contains(decided),
        );
      }
      final LedgerCheck changed = checkLedger(<LedgerEntry>[
        ...history,
        e(verdict: 'FAIL', attempt: 3),
      ], e(verdict: 'PLANNED', head: 'h2'));
      expect(changed.refusal, isNull);
    });

    test('identical content includes the base tree: a card re-gate after its base moves is allowed '
        '(Mutation: ignore the base tree in sameContentAs)', () {
      // Mutation: ignore the base tree in sameContentAs.
      final List<LedgerEntry> history = <LedgerEntry>[
        e(verdict: 'FAIL', attempt: 1),
      ];
      expect(
        checkLedger(history, e(verdict: 'PLANNED')).refusal,
        contains('FAIL'),
      );
      final LedgerCheck moved = checkLedger(
        history,
        e(verdict: 'PLANNED', base: 'b2'),
      );
      expect(moved.refusal, isNull);
      expect(moved.identicalTo, isNull);
      expect(moved.attempt, 2);
    });

    test(
      'ledger lines round-trip and a missing ledger reads as empty '
      '(Mutation: drop the diagnostic, dirty or clean field from the line)',
      () {
        // Mutation: drop the diagnostic, dirty or clean field from the line.
        final Directory tmp = Directory.systemTemp.createTempSync('rc_ledger_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final RunLedger l = RunLedger('${tmp.path}/sub/l.jsonl');
        expect(l.read(), isEmpty);
        l.append(e(diagnostic: true, verdict: 'DIAGNOSTIC'));
        l.append(
          LedgerEntry(
            time: '2026-11-29T00:00:00Z',
            purpose: 'card',
            card: 'c1',
            headTree: 'h1',
            baseTree: 'b1',
            harnessTree: 'x1',
            sdk: '3.13.5',
            verdict: 'PASS',
            diagnostic: false,
            clean: true,
            attempt: 1,
          ),
        );
        final List<LedgerEntry> back = l.read();
        expect(back, hasLength(2));
        expect(back.first.diagnostic, isTrue);
        expect(back.first.clean, isFalse);
        expect(back.last.clean, isTrue);
        expect(back.last.attempt, 1);
        expect(back.last.sameContentAs(e()), isTrue);
      },
    );
  });
}
