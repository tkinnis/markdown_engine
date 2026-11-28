import 'dart:convert';
import 'dart:io';

import 'github_corpus.dart';
import 'sha256.dart';

/// Result returned by [captureGithubCorpus].
final class GithubCorpusCaptureReport {
  /// Creates a GitHub corpus capture report.
  const GithubCorpusCaptureReport({
    required this.totalFixtures,
    required this.capturedNow,
    required this.skippedExisting,
    required this.errors,
  });

  /// Total fixtures inspected from `manifest.json`.
  final int totalFixtures;

  /// Number of fixtures captured in this run.
  final int capturedNow;

  /// Number of already-captured fixtures skipped because input hash, mode, and
  /// expected HTML hash all matched `manifest.json`.
  final int skippedExisting;

  /// Errors encountered while invoking `gh api markdown` or writing files.
  final List<String> errors;

  /// Whether the capture completed without errors.
  bool get isOk => errors.isEmpty;
}

/// Captures expected HTML outputs for fixtures in [manifestPath] by calling
/// `<ghExecutable> api markdown` and updates [manifestPath] and [referencePath].
///
/// A fixture whose `expectedPath` already exists is skipped only when
/// `refreshAll` is false, `onlyFixtureIds` is null, and its live input SHA-256,
/// expected HTML SHA-256, and `capturedMode` all match [manifestPath]. Whenever
/// an input's bytes or `mode` changed, [captureGithubCorpus] recaptures that
/// fixture from `gh api markdown` or records an error without overwriting the
/// stale hash metadata.
GithubCorpusCaptureReport captureGithubCorpus({
  String manifestPath = defaultGithubManifestPath,
  String referencePath = 'REFERENCE.md',
  String workspaceRoot = '.',
  String ghExecutable = 'gh',
  bool refreshAll = false,
  Set<String>? onlyFixtureIds,
  String? captureDateOverride,
  bool updateReference = true,
  bool dryRun = false,
}) {
  final GithubCorpusManifest manifest = loadGithubCorpusManifest(manifestPath);
  final List<String> errors = <String>[];
  final String todayUtc =
      captureDateOverride ?? _formatUtcDate(DateTime.now().toUtc());

  int capturedNow = 0;
  int skippedExisting = 0;
  final List<GithubCorpusFixture> updatedFixtures = <GithubCorpusFixture>[];

  final Directory tempDir = Directory.systemTemp.createTempSync(
    'markdown_engine_gh_capture_',
  );
  try {
    for (final GithubCorpusFixture fixture in manifest.fixtures) {
      if (onlyFixtureIds != null && !onlyFixtureIds.contains(fixture.id)) {
        updatedFixtures.add(fixture);
        continue;
      }

      final String inputDiskPath = resolveWorkspacePath(
        workspaceRoot,
        fixture.inputPath,
      );
      final File inputFile = File(inputDiskPath);
      if (!inputFile.existsSync()) {
        errors.add(
          'Missing input file `${fixture.inputPath}` for `${fixture.id}`.',
        );
        updatedFixtures.add(fixture);
        continue;
      }

      final List<int> inputBytes = inputFile.readAsBytesSync();
      final String currentInputSha = sha256Hex(inputBytes);

      final String expectedDiskPath = resolveWorkspacePath(
        workspaceRoot,
        fixture.expectedPath,
      );
      final File expectedFile = File(expectedDiskPath);
      final String? currentExpectedSha = expectedFile.existsSync()
          ? sha256Hex(expectedFile.readAsBytesSync())
          : null;

      final bool upToDateOnDisk =
          currentExpectedSha != null &&
          fixture.inputSha256 != null &&
          fixture.inputSha256!.toLowerCase() == currentInputSha &&
          fixture.expectedSha256 != null &&
          fixture.expectedSha256!.toLowerCase() == currentExpectedSha &&
          fixture.capturedMode == fixture.mode &&
          fixture.capturedAt != null &&
          fixture.capturedAt!.isNotEmpty;

      if (upToDateOnDisk && !refreshAll && onlyFixtureIds == null) {
        skippedExisting++;
        updatedFixtures.add(fixture);
        continue;
      }

      if (dryRun) {
        capturedNow++;
        updatedFixtures.add(fixture);
        continue;
      }

      final String rawMarkdown = utf8.decode(inputBytes, allowMalformed: true);
      final String requestJson = jsonEncode(<String, Object?>{
        'text': rawMarkdown,
        'mode': fixture.mode,
      });
      final File requestFile = File('${tempDir.path}/${fixture.id}.json')
        ..writeAsStringSync(requestJson);

      ProcessResult result;
      try {
        result = Process.runSync(
          ghExecutable,
          <String>[
            'api',
            'markdown',
            '--method',
            'POST',
            '-H',
            'Accept: text/html',
            '-H',
            'X-GitHub-Api-Version: 2022-11-28',
            '--input',
            requestFile.path,
          ],
          stdoutEncoding: null,
          stderrEncoding: utf8,
        );
      } on ProcessException catch (err) {
        errors.add(
          'Failed to execute `$ghExecutable api markdown` for `${fixture.id}`: $err',
        );
        updatedFixtures.add(fixture);
        continue;
      }

      if (result.exitCode != 0) {
        final String errText = (result.stderr as String? ?? '').trim();
        errors.add(
          '`$ghExecutable api markdown` exited ${result.exitCode} for `${fixture.id}`: $errText',
        );
        updatedFixtures.add(fixture);
        continue;
      }

      final List<int> htmlBytes = result.stdout as List<int>;
      expectedFile.parent.createSync(recursive: true);
      expectedFile.writeAsBytesSync(htmlBytes);

      final String expectedSha = sha256Hex(htmlBytes);
      capturedNow++;
      updatedFixtures.add(
        fixture.copyWith(
          capturedAt: todayUtc,
          capturedMode: fixture.mode,
          inputSha256: currentInputSha,
          expectedSha256: expectedSha,
        ),
      );
    }
  } finally {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }

  if (!dryRun) {
    final GithubCorpusManifest nextManifest = GithubCorpusManifest(
      schemaVersion: manifest.schemaVersion,
      description: manifest.description,
      fixtures: updatedFixtures,
    );
    saveGithubCorpusManifest(manifestPath, nextManifest);

    if (updateReference) {
      final File referenceFile = File(referencePath);
      if (referenceFile.existsSync()) {
        final String currentRef = referenceFile.readAsStringSync();
        final String nextRef = updateReferenceMarkdownGithubSection(
          currentRef,
          nextManifest,
        );
        referenceFile.writeAsStringSync(nextRef);
      } else {
        errors.add('Missing REFERENCE.md at `$referencePath`.');
      }
    }
  }

  return GithubCorpusCaptureReport(
    totalFixtures: manifest.fixtures.length,
    capturedNow: capturedNow,
    skippedExisting: skippedExisting,
    errors: errors,
  );
}

String _formatUtcDate(DateTime utc) {
  final String y = utc.year.toString().padLeft(4, '0');
  final String m = utc.month.toString().padLeft(2, '0');
  final String d = utc.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}
