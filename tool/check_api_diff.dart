import 'dart:convert';
import 'dart:io';

import 'src/cli_args.dart';
import 'src/public_api_extractor.dart';

const String _defaultBaselinePath = 'tool/api_baseline_0.2.1.json';

const List<({String packageName, String entryPath})> _monorepoPackages =
    <({String packageName, String entryPath})>[
      (
        packageName: 'markdown_engine',
        entryPath: 'packages/markdown_engine/lib/markdown_engine.dart',
      ),
      (
        packageName: 'markdown_engine_flutter',
        entryPath:
            'packages/markdown_engine_flutter/lib/markdown_engine_flutter.dart',
      ),
    ];

void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/check_api_diff.dart '
      '[--workspace-root=<dir>] [--baseline=<path>] [--update-baseline] '
      '[--require-dart-apitool | --no-dart-apitool] [--json]',
    );
    return;
  }

  final String workspaceRoot = parseStringFlag(args, 'workspace-root') ?? '.';
  final String baselinePath =
      parseStringFlag(args, 'baseline') ??
      (workspaceRoot == '.'
          ? _defaultBaselinePath
          : '$workspaceRoot/$_defaultBaselinePath');
  final bool updateBaseline = args.contains('--update-baseline');
  final bool requireDartApitool = args.contains('--require-dart-apitool');
  final bool noDartApitool = args.contains('--no-dart-apitool');
  final bool jsonOutput = args.contains('--json');

  final Map<String, PackageApiSnapshot> currentSnapshots =
      <String, PackageApiSnapshot>{};
  for (final ({String packageName, String entryPath}) pkg
      in _monorepoPackages) {
    final String resolvedEntry = workspaceRoot == '.'
        ? pkg.entryPath
        : '$workspaceRoot/${pkg.entryPath}';
    currentSnapshots[pkg.packageName] = extractPackageApi(
      packageName: pkg.packageName,
      version: 'current',
      entryFilePath: resolvedEntry,
    );
  }

  if (updateBaseline) {
    final Map<String, Object?> payload = <String, Object?>{
      'baselineVersion': '0.2.1',
      'packages': <String, Object?>{
        for (final MapEntry<String, PackageApiSnapshot> e
            in currentSnapshots.entries)
          e.key: e.value.toJson(),
      },
    };
    File(baselinePath).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
    );
    if (!jsonOutput) {
      stdout.writeln('Updated $baselinePath.');
    }
    return;
  }

  final File baselineFile = File(baselinePath);
  if (!baselineFile.existsSync()) {
    stderr.writeln('ERROR: Missing API baseline file: $baselinePath');
    exitCode = 2;
    return;
  }

  final Map<String, Object?> baselineJson =
      jsonDecode(baselineFile.readAsStringSync()) as Map<String, Object?>;
  final String baselineVersion =
      (baselineJson['baselineVersion'] as String?) ?? '0.2.1';
  final Map<String, Object?> baselinePackages =
      baselineJson['packages'] as Map<String, Object?>;

  final List<ApiDiffReport> reports = <ApiDiffReport>[];
  bool allCompatible = true;

  for (final ({String packageName, String entryPath}) pkg
      in _monorepoPackages) {
    final Map<String, Object?>? pkgBaselineJson =
        baselinePackages[pkg.packageName] as Map<String, Object?>?;
    if (pkgBaselineJson == null) {
      stderr.writeln(
        'ERROR: Missing `${pkg.packageName}` entry in $baselinePath.',
      );
      exitCode = 2;
      return;
    }
    final PackageApiSnapshot baselineSnap = PackageApiSnapshot.fromJson(
      pkgBaselineJson,
    );
    final PackageApiSnapshot currentSnap = currentSnapshots[pkg.packageName]!;
    final ApiDiffReport report = diffPackageApi(baselineSnap, currentSnap);
    if (!report.isCompatible) {
      allCompatible = false;
    }
    reports.add(report);
  }

  final ({bool executed, bool passed, String message}) dartApitoolResult =
      noDartApitool
      ? (executed: false, passed: true, message: 'skipped (--no-dart-apitool)')
      : _tryRunDartApitool(
          baselineVersion: baselineVersion,
          required: requireDartApitool,
        );
  if (!dartApitoolResult.passed) {
    allCompatible = false;
  }

  if (jsonOutput) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'compatible': allCompatible,
        'baselineVersion': baselineVersion,
        'dartApitool': <String, Object?>{
          'executed': dartApitoolResult.executed,
          'passed': dartApitoolResult.passed,
          'message': dartApitoolResult.message,
        },
        'packages': <String, Object?>{
          for (final ApiDiffReport r in reports)
            r.packageName: <String, Object?>{
              'compatible': r.isCompatible,
              'breakingChanges': r.breakingChanges,
              'additions': r.additions,
            },
        },
      }),
    );
  } else {
    for (final ApiDiffReport r in reports) {
      final String status = r.isCompatible ? 'PASS' : 'FAIL';
      stdout.writeln(
        '[$status] ${r.packageName} vs $baselineVersion: '
        '${r.breakingChanges.length} breaking, ${r.additions.length} additive.',
      );
      for (final String breaking in r.breakingChanges) {
        stderr.writeln('  BREAKING (${r.packageName}): $breaking');
      }
    }
    if (dartApitoolResult.executed || !dartApitoolResult.passed) {
      stdout.writeln('dart_apitool: ${dartApitoolResult.message}');
    }
  }

  if (!allCompatible) {
    exitCode = 1;
  }
}

({bool executed, bool passed, String message}) _tryRunDartApitool({
  required String baselineVersion,
  required bool required,
}) {
  try {
    final ProcessResult probe = Process.runSync('dart_apitool', <String>[
      '--version',
    ]);
    if (probe.exitCode != 0) {
      if (required) {
        return (
          executed: false,
          passed: false,
          message:
              'dart_apitool returned non-zero (${probe.exitCode}) when --require-dart-apitool was set.',
        );
      }
      return (
        executed: false,
        passed: true,
        message: 'dart_apitool not active; static AST extractor verified API.',
      );
    }
  } on ProcessException {
    if (required) {
      return (
        executed: false,
        passed: false,
        message:
            'dart_apitool binary not found on PATH (--require-dart-apitool).',
      );
    }
    return (
      executed: false,
      passed: true,
      message: 'dart_apitool not installed; static AST extractor verified API.',
    );
  }

  for (final ({String packageName, String entryPath}) pkg
      in _monorepoPackages) {
    final String pkgDir = 'packages/${pkg.packageName}';
    final ProcessResult diffRun = Process.runSync('dart_apitool', <String>[
      'diff',
      '--old',
      'pub://${pkg.packageName}/$baselineVersion',
      '--new',
      pkgDir,
      '--check-sdk-version=false',
    ]);
    if (diffRun.exitCode != 0) {
      return (
        executed: true,
        passed: false,
        message:
            'dart_apitool diff failed for ${pkg.packageName}: ${(diffRun.stderr as String).trim()}',
      );
    }
  }
  return (
    executed: true,
    passed: true,
    message: 'dart_apitool diff passed against $baselineVersion.',
  );
}
