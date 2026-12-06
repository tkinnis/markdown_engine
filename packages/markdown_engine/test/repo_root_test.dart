// The repo-root helpers that every corpus-reading test goes through.
//
// Each test names the mutation that fails it.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/repo_root.dart';

/// Runs `support/repo_root_probe.dart` with [workingDirectory] as the
/// current directory and returns what it printed.
Map<String, Object?> _probeFrom(String workingDirectory) {
  final ProcessResult result = Process.runSync(
    Platform.resolvedExecutable,
    <String>[packagePath('test/support/repo_root_probe.dart')],
    workingDirectory: workingDirectory,
  );
  expect(
    result.exitCode,
    0,
    reason: 'probe from $workingDirectory: ${result.stdout}${result.stderr}',
  );
  return jsonDecode(result.stdout as String) as Map<String, Object?>;
}

void main() {
  group('repo root', () {
    // Mutation: resolve the package root one directory too high or too low
    // (`resolve('../../')` or `resolve('./')`); the marker check throws or
    // the paths below stop matching.
    test('names the directory that holds corpus/ and this package', () {
      expect(File(corpusPath('github/manifest.json')).existsSync(), isTrue);
      expect(File(packagePath('pubspec.yaml')).existsSync(), isTrue);
      expect(
        File(packagePath('lib/markdown_engine.dart')).existsSync(),
        isTrue,
      );
      expect(Directory(packageRoot).parent.parent.path, repoRoot);
      expect(Directory(repoRoot).isAbsolute, isTrue);
      for (final String root in <String>[repoRoot, packageRoot]) {
        expect(root.endsWith('/'), isFalse, reason: root);
        expect(root.endsWith(Platform.pathSeparator), isFalse, reason: root);
      }
    });

    // Mutation: find the root from the working directory (try `.` and
    // `../..` for `corpus/`); the probe started in `packages/` or in a
    // temporary directory throws and exits non-zero.
    test('resolves the same files whichever directory the run starts in', () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'repo_root_probe_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final int manifestLength = readCorpusFile('github/manifest.json').length;
      for (final String start in <String>[
        repoRoot,
        repoPath('packages'),
        packageRoot,
        temp.path,
      ]) {
        final Map<String, Object?> probe = _probeFrom(start);
        expect(probe['repoRoot'], repoRoot, reason: start);
        expect(probe['packageRoot'], packageRoot, reason: start);
        expect(probe['manifestLength'], manifestLength, reason: start);
      }
    });
  });
}
