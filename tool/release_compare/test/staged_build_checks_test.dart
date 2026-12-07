import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

const PackagePairPaths _ref = PackagePairPaths(
  rootOrPackagesDir: '/ref',
  corePackagePath: '/ref/markdown_engine',
  flutterPackagePath: '/ref/markdown_engine_flutter',
  version: '0.2.1',
);

const PackagePairPaths _head = PackagePairPaths(
  rootOrPackagesDir: '/head',
  corePackagePath: '/head/markdown_engine',
  flutterPackagePath: '/head/markdown_engine_flutter',
  version: '0.3.0',
);

ApiSubsetCheckResult _ok() => const ApiSubsetCheckResult(
  passed: true,
  exitCode: 0,
  stdout: '',
  stderr: '',
);

ApiSubsetCheckResult _failed(int exitCode, String stderr) =>
    ApiSubsetCheckResult(
      passed: false,
      exitCode: exitCode,
      stdout: '',
      stderr: stderr,
    );

StagedSide _side(
  String label,
  PackagePairPaths packages, {
  bool flutter = false,
}) => StagedSide(
  label: label,
  dir: '/stage/$label',
  packages: packages,
  flutter: flutter,
);

String _templateDir() {
  final String cwd = Directory.current.absolute.path;
  for (final String c in <String>[cwd, '$cwd/tool/release_compare']) {
    if (File('$c/lib/core_workloads.dart').existsSync()) {
      return c;
    }
  }
  throw StateError('Unable to locate tool/release_compare from $cwd.');
}

void main() {
  group('Flutter load outcome', () {
    test('a load is exit 79 with "No tests match" on either stream, and '
        'nothing else is (Mutation: drop the exit-code or the "No tests '
        'match" condition from flutterLoadSucceeded)', () {
      // Mutation: drop the exit-code or the "No tests match" condition from
      // flutterLoadSucceeded.
      const String noMatch = 'No tests match the requested name filter.';
      expect(
        flutterLoadSucceeded(exitCode: 79, stdout: noMatch, stderr: ''),
        isTrue,
      );
      expect(
        flutterLoadSucceeded(exitCode: 79, stdout: '', stderr: noMatch),
        isTrue,
      );
      expect(
        flutterLoadSucceeded(exitCode: 79, stdout: 'No tests ran.', stderr: ''),
        isFalse,
      );
      expect(
        flutterLoadSucceeded(exitCode: 1, stdout: noMatch, stderr: 'Error:'),
        isFalse,
      );
      expect(
        flutterLoadSucceeded(exitCode: 0, stdout: noMatch, stderr: ''),
        isFalse,
      );
    });
  });

  group('throwIfStagedBuildsFail', () {
    test(
      'refuses on a failed flutter load, naming the side and the output, '
      'and on a failed compile, and passes when every check passes '
      '(Mutation: count only compile failures in throwIfStagedBuildsFail)',
      () {
        // Mutation: count only compile failures in throwIfStagedBuildsFail.
        final StagedSide flutterR = _side('Flutter R', _ref, flutter: true);
        final StagedSide coreR = _side('R', _ref);
        expect(
          () => throwIfStagedBuildsFail(<StagedBuildResult>[
            StagedBuildResult(side: coreR, step: 'compile', result: _ok()),
            StagedBuildResult(
              side: flutterR,
              step: 'flutter load',
              result: _failed(1, 'probe load error'),
            ),
          ]),
          throwsA(
            isA<LayoutBuildError>().having(
              (LayoutBuildError e) => e.message,
              'message',
              allOf(
                contains('Flutter R does not load in flutter_tester, exit 1:'),
                contains('probe load error'),
                isNot(contains('R does not compile')),
              ),
            ),
          ),
        );
        expect(
          () => throwIfStagedBuildsFail(<StagedBuildResult>[
            StagedBuildResult(
              side: coreR,
              step: 'compile',
              result: _failed(3, 'probe compile error'),
            ),
          ]),
          throwsA(
            isA<LayoutBuildError>().having(
              (LayoutBuildError e) => e.message,
              'message',
              allOf(
                contains(
                  'R does not compile against its packages (/ref), exit 3:',
                ),
                contains('probe compile error'),
              ),
            ),
          ),
        );
        throwIfStagedBuildsFail(<StagedBuildResult>[
          StagedBuildResult(side: coreR, step: 'compile', result: _ok()),
          StagedBuildResult(
            side: flutterR,
            step: 'flutter load',
            result: _ok(),
          ),
        ]);
      },
    );
  });

  group('stageCheckedGateSides', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('rc_stage_check_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    GateRunPlan plan() {
      const ReleaseCompareCliOptions options = ReleaseCompareCliOptions(
        workloadIds: <String>[
          'core_streaming_50_chunks',
          'flutter_small_view_first_build',
        ],
      );
      return GateRunPlan(
        options: options,
        selected: selectGateWorkloads(options: options),
        referencePaths: _ref,
        candidatePaths: _head,
        runDir: '${tmp.path}/run',
        templatePackageDir: _templateDir(),
        runner: CpuUnitRunner(),
        rssLog: RssSampleLog.memory(),
      );
    }

    test('a Flutter stage that does not load refuses the run and removes the '
        'Flutter stages; a pair that does not compile is not loaded '
        '(Mutation: skip the flutter load in checkGateStaging, or keep the '
        'Flutter stages of a refused staging)', () async {
      // Mutation: skip the flutter load in checkGateStaging, or keep the
      // Flutter stages of a refused staging.
      final List<String> loaded = <String>[];
      final GateStager stager = defaultGateStager(
        pubGet: (String _) async => ProcessResult(0, 0, '', ''),
        compileCheck: (String _) async => _ok(),
        flutterLoad: (String dir) async {
          loaded.add(dir);
          return dir.endsWith('/reference')
              ? _failed(1, 'probe load error')
              : _ok();
        },
      );
      Object? caught;
      try {
        await stager(plan());
      } on Object catch (error) {
        caught = error;
      }
      expect(caught, isA<LayoutBuildError>());
      expect(
        (caught! as LayoutBuildError).message,
        allOf(
          contains('Flutter R does not load in flutter_tester, exit 1:'),
          contains('probe load error'),
          isNot(contains('Flutter H does not load')),
        ),
      );
      expect(loaded, hasLength(2));
      for (final String dir in loaded) {
        expect(Directory(dir).existsSync(), isFalse, reason: dir);
      }

      loaded.clear();
      final GateStager refFails = defaultGateStager(
        pubGet: (String _) async => ProcessResult(0, 0, '', ''),
        compileCheck: (String dir) async =>
            dir.endsWith('/stage/R') ? _failed(3, 'probe compile') : _ok(),
        flutterLoad: (String dir) async {
          loaded.add(dir);
          return _ok();
        },
      );
      await expectLater(
        refFails(plan()),
        throwsA(
          isA<LayoutBuildError>().having(
            (LayoutBuildError e) => e.message,
            'message',
            contains('R does not compile against its packages'),
          ),
        ),
      );
      expect(loaded, hasLength(1));
      expect(loaded.single, endsWith('/candidate'));
    });

    test(
      'a staging whose every check passes is returned with its Flutter '
      'stages in place (Mutation: dispose the staging the stager returns)',
      () async {
        // Mutation: dispose the staging the stager returns.
        final GateStaging staging = await defaultGateStager(
          pubGet: (String _) async => ProcessResult(0, 0, '', ''),
          compileCheck: (String _) async => _ok(),
          flutterLoad: (String _) async => _ok(),
        )(plan());
        try {
          expect(staging.coreDirs.keys, <String>['R', 'H']);
          expect(staging.flutter, isNotNull);
          expect(staging.flutter!.referenceDir.existsSync(), isTrue);
          expect(staging.flutter!.candidateDir.existsSync(), isTrue);
        } finally {
          staging.dispose();
        }
        expect(staging.flutterTempRoot!.existsSync(), isFalse);
      },
    );
  });
}
