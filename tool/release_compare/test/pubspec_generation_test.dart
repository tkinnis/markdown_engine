import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  group('Pubspec generation & temporary workspace staging', () {
    test('stages isolated reference and candidate pubspecs with publish_to none and identical sources '
        '(Mutation: point candidate dependency_overrides at reference path or omit publish_to: none)', () {
      // Mutation: point candidate dependency_overrides at reference path or omit publish_to: none.
      final String templateDir = _locateTemplatePackageDir();
      final Directory sandbox = Directory.systemTemp.createTempSync(
        'release_compare_pubspec_test_',
      );
      try {
        final Directory fakeRef = Directory('${sandbox.path}/fake_ref');
        final Directory fakeCand = Directory('${sandbox.path}/fake_cand');
        _writeMinimalEnginePair(fakeRef, version: '0.2.1');
        _writeMinimalEnginePair(fakeCand, version: '0.3.0');

        final PackagePairPaths refPaths = resolvePackagePairPaths(
          fakeRef.path,
          roleLabel: 'reference',
        );
        final PackagePairPaths candPaths = resolvePackagePairPaths(
          fakeCand.path,
          roleLabel: 'candidate',
        );
        expect(refPaths.version, '0.2.1');
        expect(candPaths.version, '0.3.0');

        final Directory stageRoot = Directory('${sandbox.path}/staged');
        final StagedComparisonWorkspaces staged = stageComparisonWorkspaces(
          tempRoot: stageRoot,
          templatePackageDir: templateDir,
          referencePaths: refPaths,
          candidatePaths: candPaths,
        );

        final File refPubspecFile = File(
          '${staged.referenceDir.path}/pubspec.yaml',
        );
        final File candPubspecFile = File(
          '${staged.candidateDir.path}/pubspec.yaml',
        );
        final String refPubspec = refPubspecFile.readAsStringSync();
        final String candPubspec = candPubspecFile.readAsStringSync();

        expect(refPubspec, contains('publish_to: none'));
        expect(candPubspec, contains('publish_to: none'));
        expect(refPubspec, isNot(contains('resolution: workspace')));
        expect(candPubspec, isNot(contains('resolution: workspace')));

        final String refCoreEntry =
            '  markdown_engine:\n'
            '    path: ${_yamlSingleQuote(refPaths.corePackagePath)}\n';
        final String refFlutterEntry =
            '  markdown_engine_flutter:\n'
            '    path: ${_yamlSingleQuote(refPaths.flutterPackagePath)}\n';
        final String candCoreEntry =
            '  markdown_engine:\n'
            '    path: ${_yamlSingleQuote(candPaths.corePackagePath)}\n';
        final String candFlutterEntry =
            '  markdown_engine_flutter:\n'
            '    path: ${_yamlSingleQuote(candPaths.flutterPackagePath)}\n';

        expect(
          _countOccurrences(refPubspec, refCoreEntry),
          2,
          reason: 'Both sections must bind markdown_engine to reference.',
        );
        expect(
          _countOccurrences(refPubspec, refFlutterEntry),
          2,
          reason:
              'Both sections must bind markdown_engine_flutter to reference.',
        );
        expect(refPubspec, isNot(contains(candPaths.corePackagePath)));
        expect(refPubspec, isNot(contains(candPaths.flutterPackagePath)));

        expect(
          _countOccurrences(candPubspec, candCoreEntry),
          2,
          reason: 'Both sections must bind markdown_engine to candidate.',
        );
        expect(
          _countOccurrences(candPubspec, candFlutterEntry),
          2,
          reason:
              'Both sections must bind markdown_engine_flutter to candidate.',
        );
        expect(candPubspec, isNot(contains(refPaths.corePackagePath)));
        expect(candPubspec, isNot(contains(refPaths.flutterPackagePath)));

        const List<String> sharedFiles = <String>[
          'analysis_options.yaml',
          'lib/benchmark_workloads.dart',
          'lib/core_workloads.dart',
          'lib/counted_workloads.dart',
          'lib/flutter_workloads.dart',
          'bin/core_worker.dart',
          'test/flutter_bench_test.dart',
        ];
        for (final String relative in sharedFiles) {
          final File refFile = File('${staged.referenceDir.path}/$relative');
          final File candFile = File('${staged.candidateDir.path}/$relative');
          expect(
            refFile.existsSync(),
            isTrue,
            reason: 'Missing $relative in reference',
          );
          expect(
            candFile.existsSync(),
            isTrue,
            reason: 'Missing $relative in candidate',
          );
          expect(
            candFile.readAsStringSync(),
            refFile.readAsStringSync(),
            reason: 'Staged $relative diverged',
          );
        }
      } finally {
        if (sandbox.existsSync()) {
          sandbox.deleteSync(recursive: true);
        }
      }
    });

    test('resolvePackagePairPaths accepts either repository root or direct packages/ directory '
        '(Mutation: append /packages unconditionally when --candidate points at packages/)', () {
      // Mutation: append /packages unconditionally when --candidate points at packages/.
      final Directory sandbox = Directory.systemTemp.createTempSync(
        'release_compare_paths_test_',
      );
      try {
        final String repoPath = '${sandbox.path}/cand_repo';
        final Directory repoDir = Directory(repoPath);
        _writeMinimalEnginePair(repoDir, version: '0.3.0');

        final PackagePairPaths fromRoot = resolvePackagePairPaths(
          repoDir.path,
          roleLabel: 'candidate',
        );
        final PackagePairPaths fromPackages = resolvePackagePairPaths(
          '${repoDir.path}/packages',
          roleLabel: 'candidate',
        );

        expect(fromPackages.corePackagePath, fromRoot.corePackagePath);
        expect(fromPackages.flutterPackagePath, fromRoot.flutterPackagePath);
        expect(fromPackages.version, '0.3.0');

        final String badPath = '${sandbox.path}/incomplete';
        final Directory incomplete = Directory(badPath);
        incomplete.createSync(recursive: true);
        expect(
          () => resolvePackagePairPaths(badPath, roleLabel: 'broken'),
          throwsArgumentError,
        );
      } finally {
        if (sandbox.existsSync()) {
          sandbox.deleteSync(recursive: true);
        }
      }
    });
  });
}

void _writeMinimalEnginePair(Directory repoDir, {required String version}) {
  final Directory coreDir = Directory(
    '${repoDir.path}/packages/markdown_engine',
  );
  coreDir.createSync(recursive: true);
  final Directory flutterDir = Directory(
    '${repoDir.path}/packages/markdown_engine_flutter',
  );
  flutterDir.createSync(recursive: true);

  final File corePubspec = File('${coreDir.path}/pubspec.yaml');
  corePubspec.writeAsStringSync('name: markdown_engine\nversion: $version\n');
  final File flutterPubspec = File('${flutterDir.path}/pubspec.yaml');
  flutterPubspec.writeAsStringSync(
    'name: markdown_engine_flutter\nversion: $version\n',
  );
}

String _yamlSingleQuote(String value) {
  final String escaped = value.replaceAll("'", "''");
  return "'$escaped'";
}

int _countOccurrences(String haystack, String needle) {
  int count = 0;
  int index = 0;
  while (true) {
    final int match = haystack.indexOf(needle, index);
    if (match == -1) {
      return count;
    }
    count++;
    index = match + needle.length;
  }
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
