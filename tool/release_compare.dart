import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String _usage =
    'Usage: dart run tool/release_compare.dart '
    '[--purpose card|release|calibration] [--card <id>] [--base <path>] '
    '[--candidate <path>] [--reference <path>] [--run-dir <dir>] '
    '[--ledger <path>] [--workload <id>] [--rounds <N>] '
    '[--core-only | --flutter-only] [--tiny] [--skip-idle-check] '
    '[--wait-for-idle <dur>] [--guard <side>=<dir>]... [--build-only] '
    '[--json]';

/// Driver script running the head-to-head `0.2.1` release regression gate in
/// `tool/release_compare/`.
Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(_usage);
    return;
  }

  final String invocationCwd = Directory.current.absolute.path;
  final ({String repoRoot, String packageDir})? resolved = _locatePackageDir(
    invocationCwd,
  );
  if (resolved == null) {
    stderr.writeln(
      'ERROR: Unable to locate tool/release_compare/pubspec.yaml '
      'from $invocationCwd.',
    );
    exitCode = 2;
    return;
  }

  final String repoRoot = resolved.repoRoot;
  final String packageDir = resolved.packageDir;

  final File packageConfig = File('$packageDir/.dart_tool/package_config.json');
  if (!packageConfig.existsSync()) {
    const List<String> offlinePubArgs = <String>['pub', 'get', '--offline'];
    ProcessResult pubRes = await Process.run(
      'flutter',
      offlinePubArgs,
      workingDirectory: packageDir,
    );
    if (pubRes.exitCode != 0) {
      const List<String> onlinePubArgs = <String>['pub', 'get'];
      pubRes = await Process.run(
        'flutter',
        onlinePubArgs,
        workingDirectory: packageDir,
      );
    }
    if (pubRes.exitCode != 0) {
      stderr.writeln(
        'ERROR: Failed to resolve dependencies in $packageDir:\n'
        '${pubRes.stdout}\n${pubRes.stderr}',
      );
      exitCode = 2;
      return;
    }
  }

  final List<String> childArgs = <String>[
    'run',
    'bin/release_compare.dart',
    '--repo-root=$repoRoot',
    '--invocation-cwd=$invocationCwd',
    ...args,
  ];
  final Process process = await Process.start(
    'dart',
    childArgs,
    workingDirectory: packageDir,
  );

  final StreamSubscription<String> outSub = process.stdout
      .transform(utf8.decoder)
      .listen(stdout.write);
  final StreamSubscription<String> errSub = process.stderr
      .transform(utf8.decoder)
      .listen(stderr.write);

  final int code = await process.exitCode;
  await outSub.cancel();
  await errSub.cancel();
  exitCode = code;
}

({String repoRoot, String packageDir})? _locatePackageDir(String cwd) {
  if (Platform.script.scheme == 'file') {
    final File scriptFile = File.fromUri(Platform.script).absolute;
    final String toolDir = scriptFile.parent.path;
    final String candidatePkg = '$toolDir/release_compare';
    if (File('$candidatePkg/pubspec.yaml').existsSync()) {
      return (
        repoRoot: Directory(toolDir).parent.path,
        packageDir: candidatePkg,
      );
    }
  }

  final List<String> candidates = <String>['$cwd/tool/release_compare', cwd];
  for (final String candidatePkg in candidates) {
    if (File('$candidatePkg/pubspec.yaml').existsSync() &&
        File('$candidatePkg/lib/driver.dart').existsSync()) {
      final String repoRoot = Directory(candidatePkg).parent.parent.path;
      return (repoRoot: repoRoot, packageDir: candidatePkg);
    }
  }
  return null;
}
