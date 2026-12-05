@TestOn('mac-os')
library;

import 'dart:io';

import 'package:test/test.dart';

String _resolveRepoRoot() {
  for (final Directory dir in <Directory>[
    Directory.current,
    Directory.current.parent.parent,
  ]) {
    if (File(
      '${dir.path}/tool/run_macos_profile_benchmark.dart',
    ).existsSync()) {
      return dir.path;
    }
  }
  throw StateError(
    'Unable to locate repository root from ${Directory.current.path}.',
  );
}

/// Runs `tool/run_macos_profile_benchmark.dart` with a stand-in `flutter`
/// first on `PATH` whose body is [script].
ProcessResult _runWithFakeFlutter(String repoRoot, String script) {
  final Directory bin = Directory.systemTemp.createTempSync('fake_flutter_');
  addTearDown(() => bin.deleteSync(recursive: true));
  final File flutter = File('${bin.path}/flutter')
    ..writeAsStringSync('#!/bin/sh\n$script\n');
  Process.runSync('chmod', <String>['+x', flutter.path]);
  return Process.runSync(
    Platform.resolvedExecutable,
    <String>[
      'run',
      'tool/run_macos_profile_benchmark.dart',
      '--no-pub',
      '--timeout=60',
    ],
    workingDirectory: repoRoot,
    environment: <String, String>{
      'PATH': '${bin.path}:${Platform.environment['PATH']}',
    },
  );
}

void main() {
  final String repoRoot = _resolveRepoRoot();

  group('run_macos_profile_benchmark exit status', () {
    // Mutation: await `outSub.asFuture()` / `errSub.asFuture()` only after
    // the process exits. The tool then exits 0 in the first two cases.
    test('a failed flutter run fails the tool', () {
      final ProcessResult result = _runWithFakeFlutter(
        repoRoot,
        'echo "build failed" >&2; exit 1',
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
    });

    test('a run without the keystroke rebuild line fails the tool', () {
      final ProcessResult result = _runWithFakeFlutter(
        repoRoot,
        'echo "Scroll (500 sections): p50 1.0 ms"; exit 0',
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
      expect(result.stderr, contains('builderRebuilds: code=0 image=0'));
    });

    test('a run reporting zero keystroke rebuilds passes', () {
      final ProcessResult result = _runWithFakeFlutter(
        repoRoot,
        'echo "Keystroke (30 edits): builderRebuilds: code=0 image=0"; exit 0',
      );
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    });
  });
}
