import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  group('0.2.1 API-subset build guard against ref-v0.2.1', () {
    late Directory tempRoot;
    late Directory stagedRefDir;
    late String templateDir;
    late PackagePairPaths refPaths;
    late PackagePairPaths candidatePaths;

    setUpAll(() async {
      // The temp root comes first, so tearDownAll can always clean up.
      tempRoot = Directory.systemTemp.createTempSync(
        'release_compare_api_guard_',
      );
      templateDir = _locateTemplatePackageDir();
      final String repoRoot = Directory(templateDir).parent.parent.path;
      candidatePaths = resolvePackagePairPaths(
        '$repoRoot/packages',
        roleLabel: 'candidate',
      );
      String? refRoot;
      try {
        refRoot = resolveDefaultReferenceDir(repoRoot);
        refPaths = resolvePackagePairPaths(
          refRoot,
          roleLabel: 'reference (v0.2.1)',
        );
      } on Object catch (error) {
        fail(
          'reference not found: the 0.2.1 checkout '
          '${refRoot ?? '(unresolved)'} could not be resolved: $error',
        );
      }
      expect(refPaths.version, '0.2.1');

      stagedRefDir = Directory('${tempRoot.path}/reference');
      stageSingleComparisonPackage(
        targetDir: stagedRefDir,
        templatePackageDir: templateDir,
        packagePaths: refPaths,
      );

      final ProcessResult pubRes = await runFlutterPubGet(stagedRefDir.path);
      expect(
        pubRes.exitCode,
        0,
        reason:
            'flutter pub get failed in staged reference dir:\n'
            '${pubRes.stdout}\n${pubRes.stderr}',
      );
    });

    tearDownAll(() {
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    test('committed core and Flutter workloads pass 0.2.1 API-subset guard and AOT build '
        '(Mutation: reference a post-0.2.1 symbol in lib/core_workloads.dart or lib/flutter_workloads.dart)', () async {
      // Mutation: reference a post-0.2.1 symbol in lib/core_workloads.dart or lib/flutter_workloads.dart.
      final ApiSubsetCheckResult result = await verifyApiSubsetInStagedPackage(
        stagedRefDir.path,
        compileCoreAot: true,
      );
      expect(result.passed, isTrue, reason: result.combinedOutput);
      expect(result.exitCode, 0);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'fails the build when a core workload uses post-0.2.1 reconcileBlockIds '
      '(Mutation: wire staged reference pubspec to candidate packages/ instead of ref-v0.2.1)',
      () async {
        // Mutation: wire staged reference pubspec to candidate packages/ instead of ref-v0.2.1.
        final File coreFile = File(
          '${stagedRefDir.path}/lib/core_workloads.dart',
        );
        final String original = coreFile.readAsStringSync();
        try {
          coreFile.writeAsStringSync(
            '$original\n'
            'MarkdownDocument probePostZeroTwoOneSymbol(MarkdownDocument doc) =>\n'
            '    reconcileBlockIds(doc, doc);\n',
          );

          final ApiSubsetCheckResult result =
              await verifyApiSubsetInStagedPackage(
                stagedRefDir.path,
                compileCoreAot: true,
              );
          expect(result.passed, isFalse);
          expect(result.exitCode, isNonZero);
          expect(result.combinedOutput, contains('reconcileBlockIds'));
        } finally {
          coreFile.writeAsStringSync(original);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('fails the build when a Flutter workload uses a symbol 0.2.1 lacks '
        '(Mutation: skip lib/flutter_workloads.dart in verifyApiSubsetInStagedPackage)', () async {
      // Mutation: skip lib/flutter_workloads.dart in verifyApiSubsetInStagedPackage.
      final File flutterFile = File(
        '${stagedRefDir.path}/lib/flutter_workloads.dart',
      );
      final String original = flutterFile.readAsStringSync();
      try {
        flutterFile.writeAsStringSync(
          '$original\n'
          'bool probePostZeroTwoOneFlutterSymbol() =>\n'
          "    isRemoteImageAddress('https://example.com/a.png');\n",
        );

        final ApiSubsetCheckResult result =
            await verifyApiSubsetInStagedPackage(stagedRefDir.path);
        expect(result.passed, isFalse);
        expect(result.exitCode, isNonZero);
        expect(result.combinedOutput, contains('isRemoteImageAddress'));
      } finally {
        flutterFile.writeAsStringSync(original);
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'a release run refuses before any layout build or timed launch when the '
      'shared workload source uses API 0.2.1 lacks, naming the side and the '
      'symbol (Mutation: drop the staged compile check from '
      '_executeGateSuites, or run it after the core suite)',
      () async {
        // Mutation: drop the staged compile check from _executeGateSuites, or
        // run it after the core suite.
        final Directory template = Directory(
          '${tempRoot.path}/template_with_post_021_use',
        );
        _copyTree(
          Directory('$templateDir/lib'),
          Directory('${template.path}/lib'),
        );
        _copyTree(
          Directory('$templateDir/bin'),
          Directory('${template.path}/bin'),
        );
        File('$templateDir/analysis_options.yaml')
            .copySync('${template.path}/analysis_options.yaml');
        final File flutterFile = File(
          '${template.path}/lib/flutter_workloads.dart',
        );
        flutterFile.writeAsStringSync(
          '${flutterFile.readAsStringSync()}\n'
          'Object probePostZeroTwoOneRenderOptions() =>\n'
          '    MarkdownRenderOptions(virtualizeContainerItems: true);\n',
        );

        int layoutBuilds = 0;
        final GateSuitesExecutor executor = defaultGateSuitesExecutor(
          aotRuntime: '/usr/bin/false',
          nmPath: '/usr/bin/false',
          buildSnapshot:
              ({
                required String stagedDir,
                required String outDir,
                required LayoutPadSpec pad,
                String? fileStem,
                List<String> defines = const <String>[],
                bool counted = false,
              }) async {
                layoutBuilds++;
                throw StateError('a layout build started');
              },
        );
        const ReleaseCompareCliOptions options = ReleaseCompareCliOptions(
          workloadIds: <String>[
            'core_streaming_50_chunks',
            'flutter_small_view_first_build',
          ],
        );
        final GateRunPlan plan = GateRunPlan(
          options: options,
          selected: selectGateWorkloads(options: options),
          referencePaths: refPaths,
          candidatePaths: candidatePaths,
          runDir: '${tempRoot.path}/run',
          templatePackageDir: template.path,
          runner: CpuUnitRunner(),
          rssLog: RssSampleLog.memory(),
        );

        Object? caught;
        try {
          await executor(plan);
        } on Object catch (error) {
          caught = error;
        }
        expect(
          layoutBuilds,
          0,
          reason: 'refused after a layout build: $caught',
        );
        expect(caught, isA<LayoutBuildError>());
        final String message = (caught! as LayoutBuildError).message;
        expect(message, contains('R does not compile against its packages'));
        expect(message, contains('MarkdownRenderOptions'));
        expect(message, isNot(contains('H does not compile')));
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );

    test(
      'the candidate-only Flutter workloads do not compile against 0.2.1, so '
      'no comparison side can carry them '
      '(Mutation: rewrite a candidate-only workload to the 0.2.1 API while '
      'keeping it out of the compared catalog)',
      () async {
        // Mutation: rewrite a candidate-only workload to the 0.2.1 API while
        // keeping it out of the compared catalog.
        final Directory probe = Directory(
          '${tempRoot.path}/candidate_only_probe',
        );
        stageSingleComparisonPackage(
          targetDir: probe,
          templatePackageDir: templateDir,
          packagePaths: refPaths,
        );
        for (final String rel in <String>[
          'lib/candidate_only_workloads.dart',
          'lib/candidate_only_flutter_workloads.dart',
        ]) {
          File('$templateDir/$rel').copySync('${probe.path}/$rel');
        }
        expect((await runFlutterPubGet(probe.path)).exitCode, 0);
        final ApiSubsetCheckResult result =
            await verifyApiSubsetInStagedPackage(probe.path, errorsOnly: true);
        expect(result.passed, isFalse);
        for (final CandidateOnlyFlutterWorkload w
            in candidateOnlyFlutterWorkloads) {
          expect(
            result.combinedOutput,
            contains(w.api.substring(0, w.api.indexOf('('))),
            reason: w.descriptor.id,
          );
        }
        expect(
          result.combinedOutput,
          contains('lib/candidate_only_flutter_workloads.dart'),
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('--build-only stages R and H the way a release run does, compiles '
        'each against its packages and loads each Flutter stage, and exits 0 '
        'with nothing timed '
        '(Mutation: skip the Flutter load in checkGateStaging, or return 0 '
        'from runBuildOnly when a check fails)', () async {
      // Mutation: skip the Flutter load in checkGateStaging, or return 0
      // from runBuildOnly when a check fails.
      const ReleaseCompareCliOptions options = ReleaseCompareCliOptions(
        buildOnly: true,
      );
      final List<String> lines = <String>[];
      final int code = await runBuildOnly(
        options: options,
        selected: selectGateWorkloads(options: options),
        referencePaths: refPaths,
        candidatePaths: candidatePaths,
        templatePackageDir: templateDir,
        log: lines.add,
      );
      expect(code, 0, reason: lines.join('\n'));
      expect(lines.where((String l) => l.startsWith('Build ')), <Matcher>[
        startsWith('Build R compile: ok (exit 0;'),
        startsWith('Build H compile: ok (exit 0;'),
        startsWith('Build Flutter R flutter load: ok (exit 0;'),
        startsWith('Build Flutter H flutter load: ok (exit 0;'),
        equals('Build only: every staged side builds (4 checks).'),
      ]);
    }, timeout: const Timeout(Duration(minutes: 6)));
  });
}

String _locateTemplatePackageDir() {
  final String cwd = Directory.current.absolute.path;
  if (File('$cwd/lib/core_workloads.dart').existsSync() &&
      File('$cwd/pubspec.yaml').existsSync()) {
    return cwd;
  }
  final String nested = '$cwd/tool/release_compare';
  if (File('$nested/lib/core_workloads.dart').existsSync()) {
    return nested;
  }
  throw StateError('Unable to locate tool/release_compare from $cwd.');
}

void _copyTree(Directory from, Directory to) {
  for (final FileSystemEntity e in from.listSync(recursive: true)) {
    if (e is File) {
      final String rel = e.path.substring(from.path.length);
      final File out = File('${to.path}$rel');
      out.parent.createSync(recursive: true);
      e.copySync(out.path);
    }
  }
}
