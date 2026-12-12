import 'dart:convert';
import 'dart:io';

import 'src/cli_args.dart';
import 'src/github_corpus.dart';
import 'src/github_corpus_capture.dart';
import 'verify_spec.dart';

void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/capture_github_corpus.dart '
      '[--all] [--id=<fixture-id[,id2]>] [--manifest=<path>] '
      '[--reference=<path>] [--gh-bin=<path>] [--date=<YYYY-MM-DD>] '
      '[--capture-repo=<owner/name>] [--capture-folder=<path>] '
      '[--no-update-reference] [--dry-run] [--json]',
    );
    return;
  }

  final bool refreshAll = args.contains('--all') || args.contains('--refresh');
  final bool updateReference = !args.contains('--no-update-reference');
  final bool dryRun = args.contains('--dry-run');
  final bool jsonOutput = args.contains('--json');
  final String manifestPath =
      parseStringFlag(args, 'manifest') ?? defaultGithubManifestPath;
  final String referencePath =
      parseStringFlag(args, 'reference') ?? 'REFERENCE.md';
  final String ghBin = parseStringFlag(args, 'gh-bin') ?? 'gh';
  final String? dateOverride = parseStringFlag(args, 'date');
  final String? captureRepo = resolveCaptureRepository(
    flagValue: parseStringFlag(args, 'capture-repo'),
  );
  final String captureFolder =
      parseStringFlag(args, 'capture-folder') ?? defaultCaptureFolder;
  final String? rawIds = parseStringFlag(args, 'id');
  final Set<String>? onlyIds = rawIds
      ?.split(',')
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toSet();

  final GithubCorpusCaptureReport report = captureGithubCorpus(
    manifestPath: manifestPath,
    referencePath: referencePath,
    ghExecutable: ghBin,
    captureRepository: captureRepo,
    captureFolder: captureFolder,
    refreshAll: refreshAll,
    onlyFixtureIds: onlyIds,
    captureDateOverride: dateOverride,
    updateReference: updateReference,
    dryRun: dryRun,
  );

  final File coverageDoc = File('doc/COVERAGE.md');
  if (!dryRun &&
      updateReference &&
      report.capturedNow > 0 &&
      manifestPath == defaultGithubManifestPath &&
      coverageDoc.existsSync()) {
    coverageDoc.writeAsStringSync(
      computeCoverageMarkdown(manifestPath: manifestPath),
    );
  }

  if (jsonOutput) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'ok': report.isOk,
        'totalFixtures': report.totalFixtures,
        'capturedNow': report.capturedNow,
        'skippedExisting': report.skippedExisting,
        'errors': report.errors,
      }),
    );
  } else {
    for (final String error in report.errors) {
      stderr.writeln('ERROR: $error');
    }
    stdout.writeln(
      'GitHub corpus capture: captured=${report.capturedNow}, '
      'skippedExisting=${report.skippedExisting}, '
      'total=${report.totalFixtures}, errors=${report.errors.length}.',
    );
  }

  if (!report.isOk) {
    exitCode = 1;
  }
}
