import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  group('0.2.1 API-subset build guard against ref-v0.2.1', () {
    late Directory tempRoot;
    late Directory stagedRefDir;

    setUpAll(() async {
      // The temp root comes first, so tearDownAll can always clean up.
      tempRoot = Directory.systemTemp.createTempSync(
        'release_compare_api_guard_',
      );
      final String templateDir = _locateTemplatePackageDir();
      final String repoRoot = Directory(templateDir).parent.parent.path;
      String? refRoot;
      final PackagePairPaths refPaths;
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
