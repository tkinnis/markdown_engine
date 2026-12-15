import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show MarkdownOptions;
import 'package:markdown_engine_release_compare/release_compare.dart';

String _templateDir() {
  final String cwd = Directory.current.absolute.path;
  for (final String c in <String>[cwd, '$cwd/tool/release_compare']) {
    if (File('$c/lib/core_workloads.dart').existsSync()) {
      return c;
    }
  }
  throw StateError('Unable to locate tool/release_compare from $cwd.');
}

const List<String> _rowIds = <String>[
  'core_html_heavy_parse_html_github',
  'core_html_heavy_parse_html_github_comment',
  'core_showcase_parse_html_github',
  'core_showcase_parse_html_github_comment',
  'core_5000_lines_parse_html_github',
  'core_5000_lines_parse_html_github_comment',
  'core_stray_bold_stream_200_chunks_github',
  'core_stray_bold_stream_200_chunks_github_comment',
  'core_div_paragraphs_mid_edit_github',
  'core_div_paragraphs_mid_edit_github_comment',
];

const PackagePairPaths _ref = PackagePairPaths(
  rootOrPackagesDir: '/ref',
  corePackagePath: '/ref/core',
  flutterPackagePath: '/ref/flutter',
);
const PackagePairPaths _head = PackagePairPaths(
  rootOrPackagesDir: '/head',
  corePackagePath: '/head/core',
  flutterPackagePath: '/head/flutter',
);
const PackagePairPaths _base = PackagePairPaths(
  rootOrPackagesDir: '/base',
  corePackagePath: '/base/core',
  flutterPackagePath: '/base/flutter',
);

ApiSubsetCheckResult _ok() => const ApiSubsetCheckResult(
  passed: true,
  exitCode: 0,
  stdout: '',
  stderr: '',
);

/// One `--format=machine` analyzer error on the span of [name] in the probe
/// source, as a side without that preset reports it.
String _probeError(String dir, String name) {
  final List<String> lines = githubPresetProbeSource.split('\n');
  final int row = lines.indexWhere(
    (String l) => l.contains('MarkdownOptions.$name()'),
  );
  final int column = lines[row].indexOf('.$name(') + 2;
  return 'ERROR|COMPILE_TIME_ERROR|UNDEFINED_METHOD|'
      '$dir/$githubPresetProbeFile|${row + 1}|$column|${name.length}|'
      "The method '$name' isn't defined for the type 'MarkdownOptions'.";
}

/// The probe result of a side without the presets: one error on each
/// preset constructor, as `0.2.1` reports them.
ApiSubsetCheckResult _lacks([String dir = '/stage']) => ApiSubsetCheckResult(
  passed: false,
  exitCode: 3,
  stdout: <String>[
    for (final String name in githubPresetConstructors) _probeError(dir, name),
  ].join('\n'),
  stderr: '',
);

/// A probe result that fails for a reason other than a missing preset.
ApiSubsetCheckResult _probeFault(String dir) => ApiSubsetCheckResult(
  passed: false,
  exitCode: 3,
  stdout:
      'ERROR|COMPILE_TIME_ERROR|URI_DOES_NOT_EXIST|'
      '$dir/$githubPresetProbeFile|1|8|46|'
      "Target of URI doesn't exist: "
      "'package:markdown_engine/markdown_engine.dart'.",
  stderr: '',
);

WorkDelta _delta(double fraction) => WorkDelta(
  logDelta: math.log(1.0 + fraction),
  perLayout: List<double>.filled(workCountSlots, math.log(1.0 + fraction)),
);

/// A clock whose foreign CPU stays at 0.3 cores.
final class _SteadyUnitClock implements CpuClock {
  int _reads = 0;

  @override
  CpuSnapshot? read() {
    final int r = _reads++;
    return CpuSnapshot(
      cpuTicks: <List<int>>[
        <int>[r * 130, 0, 0, 0],
      ],
      ticksPerSecond: 100,
      ownSeconds: r.toDouble(),
      wallMicros: r * 1000000,
    );
  }
}

/// Collects what the CLI writes to stdout.
final class _CapturedStdout implements Stdout {
  final StringBuffer text = StringBuffer();

  @override
  void write(Object? object) => text.write(object);

  @override
  void writeln([Object? object = '']) => text.writeln(object);

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _writeFakeCheckout(Directory root, String version) {
  final String core = '${root.path}/packages/markdown_engine';
  final String flutter = '${root.path}/packages/markdown_engine_flutter';
  Directory('$core/lib').createSync(recursive: true);
  Directory(flutter).createSync(recursive: true);
  File('$core/pubspec.yaml')
      .writeAsStringSync('name: markdown_engine\nversion: $version\n');
  File('$core/lib/markdown_engine.dart')
      .writeAsStringSync("export 'src/engine.dart' show MarkdownEngine;\n");
  File('$flutter/pubspec.yaml')
      .writeAsStringSync('name: markdown_engine_flutter\nversion: $version\n');
}

/// Layout symbols that satisfy the layout invariant for [pad], as an
/// `nm -n` read of a core worker build returns them.
List<LayoutSymbol> _layoutSymbols(LayoutPadSpec pad) {
  final List<(String, int)> funcs = <(String, int)>[
    ('_kDartSnapshotText', 128),
    ('LayoutHead.noSuchMethod', 96),
    ('layoutHeadBody', 32 + 4 * pad.head.length),
    ('main', 64),
    ('StringBuffer._addPart', 96),
    ('LayoutPad.toString', 92),
    ('layoutMidBody', 32 + 4 * pad.mid.length),
    ('layoutPad', 144),
    ('layoutTail', 32 + 4 * pad.tail.length),
    ('new LayoutPad', 12),
  ];
  final List<LayoutSymbol> out = <LayoutSymbol>[];
  int addr = 0x4000;
  for (final (String name, int size) in funcs) {
    out.add(LayoutSymbol(addr, name, size));
    addr += size;
  }
  return out;
}

void main() {
  group('GitHub-preset rows: the one row list', () {
    test('ten rows, five inputs under both presets, none of them staged for '
        'every side or among the core rows, and selection keeps them apart '
        'from the core rows (Mutation: drop a preset or an input, stage the '
        'library for every side, or mix the rows into coreWorkloads)', () {
      // Mutation: drop a preset or an input, add the library to
      // stagedWorkloadFiles, or mix the rows into coreWorkloads.
      final List<CoreWorkloadSpec> rows = buildGithubPresetWorkloadSpecs();
      expect(rows.map((CoreWorkloadSpec s) => s.id).toList(), _rowIds);
      expect(githubPresets.map(((String, Object) p) => p.$1).toList(), <String>[
        'github',
        'github_comment',
      ]);
      expect(stagedWorkloadFiles, isNot(contains(githubPresetWorkloadFile)));
      final Set<String> coreIds = <String>{
        for (final CoreWorkloadSpec s in buildCoreWorkloadSpecs()) s.id,
      };
      expect(coreIds.intersection(_rowIds.toSet()), isEmpty);

      final SelectedGateWorkloads all = selectGateWorkloads(
        options: const ReleaseCompareCliOptions(),
      );
      expect(
        all.githubPresetWorkloads.map((CoreWorkloadSpec s) => s.id).toList(),
        _rowIds,
      );
      expect(
        all.coreWorkloads.map((CoreWorkloadSpec s) => s.id).toSet(),
        coreIds,
      );
      expect(
        selectGateWorkloads(
          options: const ReleaseCompareCliOptions(flutterOnly: true),
        ).githubPresetWorkloads,
        isEmpty,
      );
      final SelectedGateWorkloads one = selectGateWorkloads(
        options: parseReleaseCompareArgs(<String>[
          '--workload=core_showcase_parse_html_github,core_small_parse_html_gfm',
        ]),
      );
      expect(
        one.githubPresetWorkloads.map((CoreWorkloadSpec s) => s.id),
        <String>['core_showcase_parse_html_github'],
      );
      expect(one.coreWorkloads.map((CoreWorkloadSpec s) => s.id), <String>[
        'core_small_parse_html_gfm',
      ]);
      expect(
        selectGateWorkloads(
          options: parseReleaseCompareArgs(<String>[
            '--workload=core_small_parse_html_gfm',
          ]),
        ).githubPresetWorkloads,
        isEmpty,
      );
    });

    test('every row runs against the checkout\'s packages through the counted '
        'loop, its streamed and edited outputs checked against a full parse '
        '(Mutation: drop a row\'s operation, or read the showcase from a '
        'path the worker does not use)', () {
      // Mutation: drop a row's operation, or read the showcase elsewhere.
      final String repoRoot = Directory(_templateDir()).parent.parent.path;
      final List<CoreWorkloadSpec> rows = buildGithubPresetWorkloadSpecs(
        tiny: true,
        showcasePath: '$repoRoot/doc/SHOWCASE.md',
      );
      final ({WorkerRoundPayload payload, Map<String, TimedWork> work}) round =
          executeCountedCoreWorkloadsRound(
            rows,
            enforceHeavySampleFloor: false,
          );
      expect(
        round.payload.samples.map((WorkloadRoundSample s) => s.id).toList(),
        _rowIds,
      );
      for (final WorkloadRoundSample s in round.payload.samples) {
        expect(s.medianUs, greaterThan(0.0), reason: s.id);
      }
      final CoreWorkloadSpec showcase = buildGithubPresetWorkloadSpecs(
        showcasePath: '${Directory.systemTemp.path}/no_such_showcase.md',
      ).firstWhere((CoreWorkloadSpec s) => s.id.startsWith('core_showcase'));
      expect(showcase.buildOperation, throwsA(isA<StateError>()));
      expect(githubPresetShowcaseFile, 'github_preset_fixtures/SHOWCASE.md');
    });

    test('the preset count worker runs the counted loop over the preset rows, '
        'and neither the timed worker nor the core count worker imports '
        'them (Mutation: import the preset library in every counted worker, '
        'or build a timed preset worker)', () {
      // Mutation: import the preset library in every counted worker, or
      // build a timed preset worker.
      final String preset = layoutWorkerSource(
        LayoutPadSpec.plain,
        counted: true,
        githubPresets: true,
      );
      expect(
        preset,
        contains(
          "import 'package:markdown_engine_release_compare/"
          "github_preset_workloads.dart';",
        ),
      );
      expect(
        preset,
        contains(
          'runCountedWorkerMain(args, catalog: '
          'buildGithubPresetWorkloadSpecs)',
        ),
      );
      for (final String source in <String>[
        layoutWorkerSource(LayoutPadSpec.plain),
        layoutWorkerSource(LayoutPadSpec.plain, counted: true),
      ]) {
        expect(source, isNot(contains('github_preset_workloads')));
      }
      expect(
        () => layoutWorkerSource(LayoutPadSpec.plain, githubPresets: true),
        throwsArgumentError,
      );
    });
  });

  group('GitHub-preset rows: which bases compare them', () {
    test('a card run compares them on H/B when the base and the head both '
        'build them, lists them when the base lacks them, and refuses a head '
        'that lacks what its base has; a release run against 0.2.1 and '
        'calibration never compare them (Mutation: compare them whenever the '
        'head builds them, or ignore the head)', () {
      // Mutation: compare whenever the head builds them, or ignore the head.
      expect(githubPresetProbeSides(LayoutPurpose.card), <String>['H', 'B']);
      expect(githubPresetProbeSides(LayoutPurpose.release), <String>['H', 'R']);
      expect(githubPresetProbeSides(LayoutPurpose.calibration), isEmpty);
      expect(
        githubPresetPair(
          purpose: LayoutPurpose.card,
          support: const <String, bool>{'H': true, 'B': true},
        ),
        ('H', 'B'),
      );
      expect(
        githubPresetPair(
          purpose: LayoutPurpose.card,
          support: const <String, bool>{'H': true, 'B': false},
        ),
        isNull,
      );
      expect(
        githubPresetPair(
          purpose: LayoutPurpose.release,
          support: const <String, bool>{'H': true, 'R': false},
        ),
        isNull,
      );
      expect(
        githubPresetPair(
          purpose: LayoutPurpose.release,
          support: const <String, bool>{'H': true, 'R': true},
        ),
        ('H', 'R'),
      );
      expect(
        githubPresetPair(
          purpose: LayoutPurpose.calibration,
          support: const <String, bool>{'H': true, 'R': true},
        ),
        isNull,
      );
      expect(
        githubPresetPair(
          purpose: LayoutPurpose.card,
          support: const <String, bool>{},
        ),
        isNull,
      );
      expect(
        () => githubPresetPair(
          purpose: LayoutPurpose.card,
          support: const <String, bool>{'H': false, 'B': true},
        ),
        throwsA(
          isA<LayoutBuildError>().having(
            (LayoutBuildError e) => e.message,
            'message',
            allOf(contains('H'), contains('B')),
          ),
        ),
      );
    });

    test('the probe reads absent only when every analyzer error lies on a '
        'preset constructor in the probe file; a pass is present, and any '
        'other failure is a fault (Mutation: read any failure as absent, or '
        'accept an error outside the constructor spans)', () {
      // Mutation: read any failure as absent, or accept an error outside the
      // constructor spans.
      expect(
        githubPresetProbeSource,
        allOf(
          contains('MarkdownOptions.github()'),
          contains('MarkdownOptions.githubComment()'),
        ),
      );
      expect(
        identical(githubPresets[0].$2, const MarkdownOptions.github()),
        isTrue,
      );
      expect(
        identical(githubPresets[1].$2, const MarkdownOptions.githubComment()),
        isTrue,
      );
      expect(githubPresetProbeOutcome(_ok()), GithubPresetProbeOutcome.present);
      expect(
        githubPresetProbeOutcome(_lacks()),
        GithubPresetProbeOutcome.absent,
      );
      expect(
        githubPresetProbeOutcome(
          ApiSubsetCheckResult(
            passed: false,
            exitCode: 3,
            stdout: _probeError('/s', 'githubComment'),
            stderr: '',
          ),
        ),
        GithubPresetProbeOutcome.absent,
      );
      expect(
        githubPresetProbeOutcome(_probeFault('/s')),
        GithubPresetProbeOutcome.fault,
      );
      expect(
        githubPresetProbeOutcome(
          ApiSubsetCheckResult(
            passed: false,
            exitCode: 3,
            stdout:
                '${_probeError('/s', 'github')}\n'
                '${_probeFault('/s').stdout}',
            stderr: '',
          ),
        ),
        GithubPresetProbeOutcome.fault,
      );
      expect(
        githubPresetProbeOutcome(
          ApiSubsetCheckResult(
            passed: false,
            exitCode: 3,
            stdout: _probeError(
              '/s',
              'github',
            ).replaceFirst(githubPresetProbeFile, 'lib/other.dart'),
            stderr: '',
          ),
        ),
        GithubPresetProbeOutcome.fault,
      );
      for (final int exitCode in <int>[64, 255]) {
        expect(
          githubPresetProbeOutcome(
            ApiSubsetCheckResult(
              passed: false,
              exitCode: exitCode,
              stdout: '',
              stderr: 'analysis server crashed',
            ),
          ),
          GithubPresetProbeOutcome.fault,
        );
      }
    });

    test('--build-only names the pair or the candidate-only listing with '
        'each probed side (Mutation: print the pair when the run lists the '
        'rows)', () {
      // Mutation: print the pair when the run lists the rows.
      expect(
        githubPresetSelectionLine(
          GateStaging(
            sides: const <StagedSide>[],
            coreDirs: const <String, String>{},
            githubPresetSupport: const <String, bool>{'R': false, 'H': true},
          ),
          LayoutPurpose.release,
        ),
        'GitHub-preset rows: candidate-only, not compared in a release run '
        '(R lacks them, H has them)',
      );
      expect(
        githubPresetSelectionLine(
          GateStaging(
            sides: const <StagedSide>[],
            coreDirs: const <String, String>{},
            githubPresetSupport: const <String, bool>{'H': true, 'B': true},
            githubPresetPair: ('H', 'B'),
          ),
          LayoutPurpose.card,
        ),
        'GitHub-preset rows: compared on H/B (H has them, B has them)',
      );
    });

    group('stageGateSides', () {
      late Directory tmp;
      setUp(() => tmp = Directory.systemTemp.createTempSync('rc_gh_stage_'));
      tearDown(() => tmp.deleteSync(recursive: true));

      Future<(GateStaging, List<String>)> stage(
        LayoutPurpose purpose, {
        required bool baseSupports,
        List<String> workloads = const <String>[],
        bool headSupports = true,
        bool baseFault = false,
      }) async {
        final List<String> probed = <String>[];
        final ReleaseCompareCliOptions options = ReleaseCompareCliOptions(
          purpose: purpose,
          coreOnly: true,
          workloadIds: workloads,
        );
        final GateStaging staging = await stageGateSides(
          purpose: purpose,
          selected: selectGateWorkloads(options: options),
          referencePaths: _ref,
          candidatePaths: _head,
          basePaths: purpose == LayoutPurpose.card ? _base : null,
          runDir: '${tmp.path}/run',
          templatePackageDir: _templateDir(),
          pubGet: (String _) async => ProcessResult(0, 0, '', ''),
          requestedWorkloadIds: workloads,
          githubPresetProbe: (String dir) async {
            final String side = dir.split('/').last;
            probed.add(side);
            expect(
              File('$dir/$githubPresetProbeFile').readAsStringSync(),
              githubPresetProbeSource,
              reason: 'the probe reads the probe file on $side',
            );
            expect(
              File('$dir/$githubPresetWorkloadFile').existsSync(),
              isFalse,
              reason: 'the probe answers before the row library is staged',
            );
            return switch (side) {
              'H' => headSupports ? _ok() : _lacks(dir),
              _ when baseFault => _probeFault(dir),
              _ => baseSupports ? _ok() : _lacks(dir),
            };
          },
        );
        return (staging, probed);
      }

      bool staged(GateStaging s, String side) =>
          File('${s.coreDirs[side]}/$githubPresetWorkloadFile').existsSync();

      bool probeLeft(GateStaging s) => <String>[
        for (final String dir in s.coreDirs.values)
          if (File('$dir/$githubPresetProbeFile').existsSync()) dir,
      ].isNotEmpty;

      test('a supporting base keeps the library in H and B only and pairs '
          'them; a base that lacks the presets loses it and leaves the rows '
          'not compared; R is never probed in a card run (Mutation: select '
          'the rows against a base whose probe failed, or keep the library '
          'in a stage that cannot build it)', () async {
        // Mutation: select the rows against a base whose probe failed, or
        // keep the library in a stage that cannot build it.
        final (GateStaging supported, List<String> probed) = await stage(
          LayoutPurpose.card,
          baseSupports: true,
        );
        expect(probed, <String>['H', 'B']);
        expect(supported.githubPresetSupport, <String, bool>{
          'H': true,
          'B': true,
        });
        expect(supported.githubPresetPair, ('H', 'B'));
        expect(staged(supported, 'H'), isTrue);
        expect(staged(supported, 'B'), isTrue);
        expect(staged(supported, 'R'), isFalse);
        expect(probeLeft(supported), isFalse);

        tmp.deleteSync(recursive: true);
        tmp.createSync();
        final (GateStaging lacking, _) = await stage(
          LayoutPurpose.card,
          baseSupports: false,
        );
        expect(lacking.githubPresetSupport, <String, bool>{
          'H': true,
          'B': false,
        });
        expect(lacking.githubPresetPair, isNull);
        expect(staged(lacking, 'B'), isFalse);
        expect(staged(lacking, 'R'), isFalse);

        tmp.deleteSync(recursive: true);
        tmp.createSync();
        final (GateStaging release, List<String> releaseProbed) = await stage(
          LayoutPurpose.release,
          baseSupports: false,
        );
        expect(releaseProbed, <String>['R', 'H']);
        expect(release.githubPresetPair, isNull);
        expect(staged(release, 'R'), isFalse);

        tmp.deleteSync(recursive: true);
        tmp.createSync();
        await expectLater(
          stage(LayoutPurpose.card, baseSupports: true, headSupports: false),
          throwsA(isA<LayoutBuildError>()),
        );
      });

      test('a probe that fails on anything but a preset constructor stops '
          'staging with the analyzer output instead of listing the rows, and '
          'leaves no probe file behind (Mutation: read any probe failure as '
          'a base that lacks the presets)', () async {
        // Mutation: read any probe failure as a base that lacks the presets.
        await expectLater(
          stage(LayoutPurpose.card, baseSupports: true, baseFault: true),
          throwsA(
            isA<LayoutBuildError>().having(
              (LayoutBuildError e) => e.message,
              'message',
              allOf(contains('probe on B'), contains('URI_DOES_NOT_EXIST')),
            ),
          ),
        );
        expect(
          File('${tmp.path}/run/stage/B/$githubPresetProbeFile').existsSync(),
          isFalse,
        );
      });

      test('--workload naming a GitHub-preset row is refused when the run '
          'does not compare it (a base that lacks the presets, or a '
          'calibration run) and accepted when it does (Mutation: accept a '
          'named row the run cannot compare)', () async {
        // Mutation: accept a named row the run cannot compare.
        const List<String> named = <String>[
          'core_showcase_parse_html_github',
          'core_small_parse_html_gfm',
        ];
        await expectLater(
          stage(LayoutPurpose.card, baseSupports: false, workloads: named),
          throwsA(
            isA<LayoutBuildError>().having(
              (LayoutBuildError e) => e.message,
              'message',
              allOf(
                contains('"core_showcase_parse_html_github" is candidate-only'),
                contains('the base side B lacks it'),
                isNot(contains('core_small_parse_html_gfm')),
              ),
            ),
          ),
        );
        tmp.deleteSync(recursive: true);
        tmp.createSync();
        await expectLater(
          stage(LayoutPurpose.release, baseSupports: false, workloads: named),
          throwsA(isA<LayoutBuildError>()),
        );
        tmp.deleteSync(recursive: true);
        tmp.createSync();
        await expectLater(
          stage(
            LayoutPurpose.calibration,
            baseSupports: true,
            workloads: named,
          ),
          throwsA(
            isA<LayoutBuildError>().having(
              (LayoutBuildError e) => e.message,
              'message',
              contains('a calibration run compares no GitHub-preset row'),
            ),
          ),
        );
        tmp.deleteSync(recursive: true);
        tmp.createSync();
        final (GateStaging compared, _) = await stage(
          LayoutPurpose.card,
          baseSupports: true,
          workloads: named,
        );
        expect(compared.githubPresetPair, ('H', 'B'));
      });

      test('a side with the presets must then build the row library: the '
          'compile check runs over a stage that carries it, and a failure '
          'there refuses the run naming the side and the compiler output '
          '(Mutation: run the compile check before the library is staged, '
          'or drop the library when it does not build)', () async {
        // Mutation: run the compile check before the library is staged, or
        // drop the library when it does not build.
        final Map<String, bool> carried = <String, bool>{};
        final ReleaseCompareCliOptions options = parseReleaseCompareArgs(
          <String>[
            '--purpose=card',
            '--card=gh',
            '--base=/base',
            '--core-only',
          ],
        );
        GateRunPlan plan() => GateRunPlan(
          options: options,
          selected: selectGateWorkloads(options: options),
          referencePaths: _ref,
          candidatePaths: _head,
          basePaths: _base,
          runDir: '${tmp.path}/run',
          templatePackageDir: _templateDir(),
          runner: CpuUnitRunner(),
          rssLog: RssSampleLog.memory(),
        );
        final GateStaging ok = await defaultGateStager(
          pubGet: (String _) async => ProcessResult(0, 0, '', ''),
          githubPresetProbe: (String _) async => _ok(),
          compileCheck: (String dir) async {
            carried[dir.split('/').last] = File(
              '$dir/$githubPresetWorkloadFile',
            ).existsSync();
            return _ok();
          },
        )(plan());
        ok.dispose();
        expect(carried, <String, bool>{'R': false, 'H': true, 'B': true});

        tmp.deleteSync(recursive: true);
        tmp.createSync();
        await expectLater(
          defaultGateStager(
            pubGet: (String _) async => ProcessResult(0, 0, '', ''),
            githubPresetProbe: (String _) async => _ok(),
            compileCheck: (String dir) async => dir.endsWith('/B')
                ? const ApiSubsetCheckResult(
                    passed: false,
                    exitCode: 3,
                    stdout:
                        'error - lib/github_preset_workloads.dart:1:1 - '
                        'row library error',
                    stderr: '',
                  )
                : _ok(),
          )(plan()),
          throwsA(
            isA<LayoutBuildError>().having(
              (LayoutBuildError e) => e.message,
              'message',
              allOf(
                contains('B does not compile'),
                contains('row library error'),
              ),
            ),
          ),
        );
      });

      test('a run that selects no preset row stages and probes nothing for '
          'them (Mutation: probe whenever core rows run)', () async {
        // Mutation: probe whenever core rows run.
        final (GateStaging s, List<String> probed) = await stage(
          LayoutPurpose.card,
          baseSupports: true,
          workloads: const <String>['core_small_parse_html_gfm'],
        );
        expect(probed, isEmpty);
        expect(s.githubPresetPair, isNull);
        expect(staged(s, 'H'), isFalse);
        expect(staged(s, 'B'), isFalse);
      });
    });
  });

  group('GitHub-preset rows: report and verdict', () {
    test('rows a run does not compare are listed with the candidate-only '
        'Flutter workloads under one limitation, with the API they exercise '
        '(Mutation: drop them from the limitation, or list them when they '
        'were compared)', () {
      // Mutation: drop them from the limitation, or list them when compared.
      final GateRunReport report = GateRunReport(
        purpose: LayoutPurpose.release,
        hostSummary: 'Test Host',
        githubPresetRowsNotCompared: _rowIds,
      );
      final String limitation = candidateOnlyLimitation(
        githubPresetRows: _rowIds,
      );
      expect(report.limitations, contains(limitation));
      expect(
        report.limitations.where((String l) => l.startsWith('Candidate-only')),
        hasLength(1),
      );
      expect(limitation, startsWith(candidateOnlyLimitation()));
      for (final String id in _rowIds) {
        expect(limitation, contains(id));
      }
      expect(limitation, contains(githubPresetApi));
      final String text = report.formatText(
        referenceSummary: 'ref',
        candidateSummary: 'cand',
      );
      expect(text, contains('  - $limitation'));
      final Map<String, Object?> json = report.toJson();
      expect(json['limitations'], contains(limitation));
      expect(
        GateRunReport(
          purpose: LayoutPurpose.card,
          hostSummary: 'Test Host',
        ).limitations,
        contains(candidateOnlyLimitation()),
      );
    });

    test('a counted row decides on its gated pair alone: H/B at or over '
        '+0.10% blocks with cause card, under it passes, a count that is not '
        'finite is REVIEW, an accepted allowance lists it, and no time, A/A '
        'or base-debt measure applies (Mutation: judge it without the work '
        'line, or read a time pair it does not have)', () {
      // Mutation: judge it without the work line, or read a time pair.
      CoreWorkRuleDecision decide(
        double hb, {
        AcceptedAllowance? accepted,
        String pair = 'H/B',
      }) => decideWorkRule(
        time: const <String, PooledStats>{},
        work: <String, WorkDelta>{pair: _delta(hb)},
        countedOnly: true,
        acceptedWork: accepted,
      );
      final CoreWorkRuleDecision over = decide(0.0013);
      expect(over.verdict, WorkloadVerdict.block);
      expect(over.workCause, 'card');
      expect(over.labels, <String>['work (card)']);
      expect(over.baseDebt, isEmpty);
      expect(decide(0.001).verdict, WorkloadVerdict.block);
      expect(decide(0.0009).verdict, WorkloadVerdict.pass);
      expect(decide(-0.05).verdict, WorkloadVerdict.pass);
      expect(decide(0.002, pair: 'H/R').verdict, WorkloadVerdict.block);
      expect(decide(0.002, pair: 'H/R').workCause, isNull);
      final CoreWorkRuleDecision voided = decideWorkRule(
        time: const <String, PooledStats>{},
        work: <String, WorkDelta>{
          'H/B': WorkDelta(
            logDelta: double.nan,
            perLayout: List<double>.filled(workCountSlots, double.nan),
          ),
        },
        countedOnly: true,
      );
      expect(voided.verdict, WorkloadVerdict.review);
      final CoreWorkRuleDecision accepted = decide(
        0.004,
        accepted: const AcceptedAllowance(
          measure: AcceptedMeasure.work,
          allowance: 0.005,
          decisions: <String>['owner test decision'],
          causes: <String>['test cause'],
        ),
      );
      expect(accepted.verdict, WorkloadVerdict.listed);
      expect(accepted.acceptedLabel, 'listed: accepted (owner test decision)');
      expect(
        () => decideWorkRule(
          time: const <String, PooledStats>{},
          work: <String, WorkDelta>{'H/B': _delta(0.0), "R'/R": _delta(0.0)},
          countedOnly: true,
        ),
        throwsArgumentError,
      );
    });

    test('a card run with a supporting base builds the preset count worker '
        'for H and B only, copies the showcase into the run directory, and '
        'an over-line GitHub row blocks the run (Mutation: drop the preset '
        'rows from the verdict, report them as not gated, or count them on '
        'R)', () async {
      // Mutation: drop the preset rows from the verdict, report them as not
      // gated, or count them on R.
      final Directory tmp = Directory.systemTemp.createTempSync('rc_gh_e2e_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final File log = File('${tmp.path}/launches.log');
      // H's preset count builds retire 0.2% more instructions per op.
      final File runtime = File('${tmp.path}/fake_aot_runtime.sh')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'set -eu\n'
          'printf \'%s\\n\' "\$*" >> "${log.path}"\n'
          'wl="warm"\n'
          'out=""\n'
          'n=100000\n'
          'for a in "\$@"; do\n'
          '  case "\$a" in\n'
          '    --workload=*) wl="\${a#--workload=}" ;;\n'
          '    --out=*) out="\${a#--out=}" ;;\n'
          '    */H/count_github/*) n=100200 ;;\n'
          '  esac\n'
          'done\n'
          'printf \'{"suite":"core","maxRssBytes":1,"samples":[{'
          '"id":"%s","label":"%s","medianUs":50.0,"samplesUs":[50.0],'
          '"timedOpsPerSample":1,'
          '"timedSampleInstructions":[%s,%s,%s],'
          '"timedSampleCycles":[1,1,1]}]}\' '
          '"\$wl" "\$wl" "\$n" "\$n" "\$n" > "\$out"\n',
        );
      Process.runSync('chmod', <String>['+x', runtime.path]);
      final List<(String, bool)> built = <(String, bool)>[];
      Future<List<LayoutSymbol>> fakeSnapshots({
        required String stagedDir,
        required String outDir,
        required LayoutPadSpec pad,
        String? fileStem,
        List<String> defines = const <String>[],
        bool counted = false,
        bool githubPresets = false,
      }) async {
        built.add((outDir, githubPresets));
        return const <LayoutSymbol>[];
      }

      final ReleaseCompareCliOptions options = parseReleaseCompareArgs(<String>[
        '--purpose=card',
        '--card=gh',
        '--base=/base',
        '--core-only',
        '--workload=core_html_heavy_parse_html_github,'
            'core_html_heavy_parse_html_github_comment',
      ]);
      final GateRunPlan plan = GateRunPlan(
        options: options,
        selected: selectGateWorkloads(options: options),
        referencePaths: _ref,
        candidatePaths: _head,
        basePaths: _base,
        runDir: '${tmp.path}/run',
        templatePackageDir: _templateDir(),
        runner: CpuUnitRunner(),
        rssLog: RssSampleLog.memory(),
      );
      final GateStaging staging = await defaultGateStager(
        pubGet: (String _) async => ProcessResult(0, 0, '', ''),
        compileCheck: (String _) async => _ok(),
        githubPresetProbe: (String _) async => _ok(),
      )(plan);
      final ({
        List<CoreLayoutResult> core,
        LayoutBuildSummary? layouts,
        List<WorkloadComparisonResult> flutter,
        List<RssComparisonResult> flutterRss,
      })
      suites = await defaultGateSuitesExecutor(
        aotRuntime: runtime.path,
        nmPath: runtime.path,
        buildSnapshot: fakeSnapshots,
      )(plan, staging);

      expect(suites.layouts, isNull);
      expect(built, hasLength(2 * workCountSlots));
      for (final (String outDir, bool presets) in built) {
        expect(presets, isTrue);
        expect(
          outDir,
          anyOf(
            '${tmp.path}/run/H/$githubPresetCountDir',
            '${tmp.path}/run/B/$githubPresetCountDir',
          ),
        );
      }
      final List<String> launches = log.readAsLinesSync();
      expect(launches, hasLength(2 * 2 * workCountSlots * workCountRounds));
      expect(launches.where((String l) => l.contains('/R/')), isEmpty);
      expect(
        File('${tmp.path}/run/$githubPresetShowcaseFile').readAsStringSync(),
        File('${Directory(_templateDir()).parent.parent.path}/doc/SHOWCASE.md')
            .readAsStringSync(),
      );
      expect(suites.core.map((CoreLayoutResult r) => r.id), <String>[
        'core_html_heavy_parse_html_github',
        'core_html_heavy_parse_html_github_comment',
      ]);
      for (final CoreLayoutResult r in suites.core) {
        expect(r.gated, isTrue, reason: r.id);
        expect(r.countedOnly, isTrue, reason: r.id);
        expect(r.work.keys, <String>['H/B'], reason: r.id);
        expect(r.work['H/B']!.delta, closeTo(0.002, 1e-9), reason: r.id);
        expect(r.verdict, WorkloadVerdict.block, reason: r.id);
      }

      final GateRunReport report = GateRunReport(
        purpose: LayoutPurpose.card,
        hostSummary: 'Test Host',
        core: suites.core,
      );
      expect(report.measuredVerdict, WorkloadVerdict.block);
      expect(report.exitCode, 1);
      final String text = report.formatText(
        referenceSummary: 'ref',
        candidateSummary: 'cand',
      );
      expect(
        text,
        contains(
          '${'core_html_heavy_parse_html_github'.padRight(44)} gated    '
          'counted  BLOCK: work (card)',
        ),
      );
      expect(text, contains('    work  H/B +0.200%'));
      expect(
        report.limitations.where((String l) => l.contains('counted rows')),
        hasLength(1),
      );
      final Map<String, Object?> first =
          ((jsonDecode(jsonEncode(report.toJson()))
                          as Map<String, Object?>)['core']!
                      as List<Object?>)
                  .first!
              as Map<String, Object?>;
      expect(first['countedOnly'], isTrue);
      expect(first['verdict'], 'BLOCK');
    });
  });

  group('GitHub-preset rows: the driver', () {
    test('a card run that selects core rows and GitHub rows against a base '
        'with the presets gates both sets together: the core row on its '
        'layouts, each GitHub row on its H/B work with the accepted-rows '
        'table applied, and an over-line GitHub row blocks the run '
        '(Mutation: drop the GitHub rows from the verdict whenever core rows '
        'run, drop the core rows when the GitHub rows are compared, or never '
        'pass a GitHub row its accepted work)', () async {
      // Mutation: drop the GitHub rows whenever core rows run, drop the core
      // rows when the GitHub rows are compared, or never pass a GitHub row
      // its accepted work.
      final Directory tmp = Directory.systemTemp.createTempSync('rc_gh_mix_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      // Every count build retires 100,000 instructions per op except H's
      // GitHub-preset builds, which retire 0.2% more.
      final File runtime = File('${tmp.path}/fake_aot_runtime.sh')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'set -eu\n'
          'wl="warm"\n'
          'out=""\n'
          'n=100000\n'
          'for a in "\$@"; do\n'
          '  case "\$a" in\n'
          '    --workload=*) wl="\${a#--workload=}" ;;\n'
          '    --out=*) out="\${a#--out=}" ;;\n'
          '    */H/$githubPresetCountDir/*) n=100200 ;;\n'
          '  esac\n'
          'done\n'
          'printf \'{"suite":"core","maxRssBytes":48234496,"samples":[{'
          '"id":"%s","label":"%s","medianUs":50.0,"samplesUs":[50.0],'
          '"peakRssBytes":48234496,"timedOpsPerSample":1,'
          '"timedSampleInstructions":[%s,%s,%s],'
          '"timedSampleCycles":[1,1,1]}]}\' '
          '"\$wl" "\$wl" "\$n" "\$n" "\$n" > "\$out"\n',
        );
      Process.runSync('chmod', <String>['+x', runtime.path]);
      Future<List<LayoutSymbol>> fakeSnapshots({
        required String stagedDir,
        required String outDir,
        required LayoutPadSpec pad,
        String? fileStem,
        List<String> defines = const <String>[],
        bool counted = false,
        bool githubPresets = false,
      }) async => _layoutSymbols(pad);

      const String coreRow = 'core_small_parse_html_gfm';
      const String acceptedRow = 'core_html_heavy_parse_html_github';
      const String blockedRow = 'core_html_heavy_parse_html_github_comment';
      final ReleaseCompareCliOptions options = parseReleaseCompareArgs(<String>[
        '--purpose=card',
        '--card=gh',
        '--base=/base',
        '--core-only',
        '--json',
        '--workload=$coreRow,$acceptedRow,$blockedRow',
      ]);
      final GateRunPlan plan = GateRunPlan(
        options: options,
        selected: selectGateWorkloads(options: options),
        referencePaths: _ref,
        candidatePaths: _head,
        basePaths: _base,
        runDir: '${tmp.path}/run',
        templatePackageDir: _templateDir(),
        runner: CpuUnitRunner(clock: _SteadyUnitClock(), log: (String _) {}),
        rssLog: RssSampleLog.memory(),
      );
      final GateStaging staging = await defaultGateStager(
        pubGet: (String _) async => ProcessResult(0, 0, '', ''),
        compileCheck: (String _) async => _ok(),
        githubPresetProbe: (String _) async => _ok(),
      )(plan);
      addTearDown(staging.dispose);
      expect(staging.githubPresetPair, ('H', 'B'));
      final ({
        List<CoreLayoutResult> core,
        LayoutBuildSummary? layouts,
        List<WorkloadComparisonResult> flutter,
        List<RssComparisonResult> flutterRss,
      })
      suites = await defaultGateSuitesExecutor(
        aotRuntime: runtime.path,
        nmPath: runtime.path,
        buildSnapshot: fakeSnapshots,
        acceptedRowTable: const <AcceptedRow>[
          AcceptedRow(
            workload: acceptedRow,
            scope: AcceptedScope.card('gh'),
            measure: AcceptedMeasure.work,
            allowance: 0.005,
            decision: 'owner test decision',
            cause: 'test cause',
          ),
        ],
      )(plan, staging);

      expect(suites.layouts, isNotNull);
      expect(suites.core.map((CoreLayoutResult r) => r.id), <String>[
        coreRow,
        acceptedRow,
        blockedRow,
      ]);
      final Map<String, CoreLayoutResult> byId = <String, CoreLayoutResult>{
        for (final CoreLayoutResult r in suites.core) r.id: r,
      };
      final CoreLayoutResult core = byId[coreRow]!;
      expect(core.countedOnly, isFalse);
      expect(core.gated, isTrue);
      expect(core.pools.keys, contains('H/B'));
      expect(core.work['H/B']!.delta, closeTo(0.0, 1e-12));
      expect(core.verdict, WorkloadVerdict.pass);
      for (final String id in <String>[acceptedRow, blockedRow]) {
        final CoreLayoutResult r = byId[id]!;
        expect(r.gated, isTrue, reason: id);
        expect(r.countedOnly, isTrue, reason: id);
        expect(r.work.keys, <String>['H/B'], reason: id);
        expect(r.work['H/B']!.delta, closeTo(0.002, 1e-9), reason: id);
      }
      expect(byId[acceptedRow]!.verdict, WorkloadVerdict.listed);
      expect(
        byId[acceptedRow]!.decision.acceptedLabel,
        'listed: accepted (owner test decision)',
      );
      expect(byId[blockedRow]!.verdict, WorkloadVerdict.block);
      expect(byId[blockedRow]!.decision.workCause, 'card');

      final GateRunReport report = GateRunReport(
        purpose: LayoutPurpose.card,
        hostSummary: 'Test Host',
        core: suites.core,
      );
      expect(report.measuredVerdict, WorkloadVerdict.block);
      expect(report.exitCode, 1);
    });

    test('a run whose base lacks the presets lists every GitHub row under '
        '"Candidate-only, not compared" in its report, and a run whose base '
        'has them lists none (Mutation: leave the GitHub rows out of the '
        'listing the driver passes to the report, or list them when they '
        'are compared)', () async {
      // Mutation: leave the GitHub rows out of the driver's listing, or list
      // them when they are compared.
      final Directory tmp = Directory.systemTemp.createTempSync('rc_gh_cli_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final Directory ref = Directory('${tmp.path}/ref_021');
      final Directory cand = Directory('${tmp.path}/cand_030');
      final Directory base = Directory('${tmp.path}/base_030');
      _writeFakeCheckout(ref, '0.2.1');
      _writeFakeCheckout(cand, '0.3.0');
      _writeFakeCheckout(base, '0.3.0');
      final String repoRoot = Directory(_templateDir()).parent.parent.path;
      const TreeState clean = (tree: 'clean', headSha: 'sha', clean: true);

      Future<List<String>> limitations({
        required String purpose,
        required bool baseHasPresets,
      }) async {
        final _CapturedStdout out = _CapturedStdout();
        final int code = await IOOverrides.runZoned<Future<int>>(
          () => runReleaseCompareCli(
            <String>[
              '--purpose=$purpose',
              if (purpose == 'card') ...<String>[
                '--card=gh',
                '--base=${base.path}',
              ],
              '--repo-root=$repoRoot',
              '--invocation-cwd=${tmp.path}',
              '--reference=${ref.path}',
              '--candidate=${cand.path}',
              '--core-only',
              '--json',
              '--run-dir=${tmp.path}/run_${purpose}_$baseHasPresets',
            ],
            cpuClock: _SteadyUnitClock(),
            idlePreflightWindow: Duration.zero,
            environment: <String, String>{
              'HOME': tmp.path,
              releaseCompareLedgerEnv: '${tmp.path}/ledger.jsonl',
            },
            treeStateOf: (String _) => clean,
            hostIsMacOS: true,
            stageSuites: defaultGateStager(
              pubGet: (String _) async => ProcessResult(0, 0, '', ''),
              compileCheck: (String _) async => _ok(),
              githubPresetProbe: (String dir) async =>
                  dir.endsWith('/H') || baseHasPresets ? _ok() : _lacks(dir),
            ),
            executeSuites: (GateRunPlan plan, GateStaging staging) async => (
              core: const <CoreLayoutResult>[],
              layouts: null,
              flutter: const <WorkloadComparisonResult>[],
              flutterRss: const <RssComparisonResult>[],
            ),
          ),
          stdout: () => out,
        );
        await out.close();
        // --core-only makes the run DIAGNOSTIC.
        expect(code, 1, reason: out.text.toString());
        final Map<String, Object?> json =
            jsonDecode(out.text.toString()) as Map<String, Object?>;
        return (json['limitations']! as List<Object?>).cast<String>();
      }

      String candidateOnly(List<String> all) =>
          all.singleWhere((String l) => l.startsWith('Candidate-only'));

      for (final String purpose in <String>['release', 'card']) {
        final String listed = candidateOnly(
          await limitations(purpose: purpose, baseHasPresets: false),
        );
        expect(
          listed,
          candidateOnlyLimitation(githubPresetRows: _rowIds),
          reason: purpose,
        );
        for (final String id in _rowIds) {
          expect(listed, contains(id), reason: '$purpose: $id');
        }
      }
      final String compared = candidateOnly(
        await limitations(purpose: 'card', baseHasPresets: true),
      );
      expect(compared, candidateOnlyLimitation());
      for (final String id in _rowIds) {
        expect(compared, isNot(contains(id)), reason: id);
      }
    });
  });
}
