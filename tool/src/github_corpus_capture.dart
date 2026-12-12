import 'dart:convert';
import 'dart:io';

import 'github_corpus.dart';
import 'sha256.dart';

/// Environment variable providing the fallback `owner/name` capture repository
/// for `file` mode when `--capture-repo` is omitted.
const String captureRepositoryEnvVar = 'MARKDOWN_ENGINE_CAPTURE_REPO';

/// Default folder inside the capture repository where `file`-mode Markdown
/// inputs are written.
const String defaultCaptureFolder = 'corpus';

/// Resolves the `owner/name` capture repository from `--capture-repo`
/// ([flagValue]), falling back to [captureRepositoryEnvVar] in [environment].
String? resolveCaptureRepository({
  String? flagValue,
  Map<String, String>? environment,
}) {
  final String? trimmedFlag = flagValue?.trim();
  if (trimmedFlag != null && trimmedFlag.isNotEmpty) {
    return trimmedFlag;
  }
  final String? trimmedEnv =
      (environment ?? Platform.environment)[captureRepositoryEnvVar]?.trim();
  if (trimmedEnv != null && trimmedEnv.isNotEmpty) {
    return trimmedEnv;
  }
  return null;
}

/// Builds `gh` CLI arguments to read an existing file-view capture blob's
/// metadata from the GitHub contents API.
List<String> buildFileViewReadBlobArgs({
  required String repository,
  required String folder,
  required String fixtureId,
}) {
  return <String>[
    'api',
    _fileViewContentsEndpoint(
      repository: repository,
      folder: folder,
      fixtureId: fixtureId,
    ),
  ];
}

/// Builds `gh` CLI arguments to create or update a file-view capture blob
/// through the GitHub contents API using the JSON payload at [requestFilePath].
List<String> buildFileViewPutBlobArgs({
  required String repository,
  required String folder,
  required String fixtureId,
  required String requestFilePath,
}) {
  return <String>[
    'api',
    '--method',
    'PUT',
    _fileViewContentsEndpoint(
      repository: repository,
      folder: folder,
      fixtureId: fixtureId,
    ),
    '--input',
    requestFilePath,
  ];
}

/// Builds `gh` CLI arguments to read GitHub's rendered file-view HTML from
/// the contents API (`Accept: application/vnd.github.html`).
List<String> buildFileViewRenderHtmlArgs({
  required String repository,
  required String folder,
  required String fixtureId,
}) {
  return <String>[
    'api',
    _fileViewContentsEndpoint(
      repository: repository,
      folder: folder,
      fixtureId: fixtureId,
    ),
    '-H',
    'Accept: application/vnd.github.html',
    '-H',
    'X-GitHub-Api-Version: $githubApiVersion',
  ];
}

/// Builds the JSON payload map for [buildFileViewPutBlobArgs], encoding
/// [inputBytes] as base64 and including `sha` when [existingBlobSha] is
/// non-null.
Map<String, Object?> buildFileViewPutBlobBody({
  required String fixtureId,
  required List<int> inputBytes,
  String? existingBlobSha,
}) {
  return <String, Object?>{
    'message': 'capture $fixtureId',
    'content': base64Encode(inputBytes),
    'sha': ?existingBlobSha,
  };
}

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

  /// Errors encountered while invoking `gh` or writing files.
  final List<String> errors;

  /// Whether the capture completed without errors.
  bool get isOk => errors.isEmpty;
}

/// Captures expected HTML outputs for fixtures in [manifestPath] using
/// [ghExecutable] (the GitHub contents API for `file` mode in
/// [captureRepository]/[captureFolder], and `gh api markdown` for `markdown`
/// and `gfm` modes) and updates [manifestPath] and [referencePath].
///
/// A fixture whose `expectedPath` already exists is skipped only when
/// `refreshAll` is false, `onlyFixtureIds` is null, and its live input SHA-256,
/// expected HTML SHA-256, and `capturedMode` all match [manifestPath]. Whenever
/// an input's bytes or `mode` changed, [captureGithubCorpus] recaptures that
/// fixture or records an error without overwriting the stale hash metadata.
GithubCorpusCaptureReport captureGithubCorpus({
  String manifestPath = defaultGithubManifestPath,
  String referencePath = 'REFERENCE.md',
  String workspaceRoot = '.',
  String ghExecutable = 'gh',
  String? captureRepository,
  String captureFolder = defaultCaptureFolder,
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
  final String? normalizedCaptureRepo = _normalizeCaptureRepository(
    captureRepository,
  );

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

      if (!githubCorpusModes.contains(fixture.mode)) {
        errors.add(
          'Invalid mode `${fixture.mode}` on fixture `${fixture.id}` '
          '(expected ${describeGithubCorpusModes()}).',
        );
        updatedFixtures.add(fixture);
        continue;
      }

      if (fixture.mode == 'file' && normalizedCaptureRepo == null) {
        final String? rawRepo = captureRepository?.trim();
        if (rawRepo == null || rawRepo.isEmpty) {
          errors.add(
            'Fixture `${fixture.id}` uses `file` mode and requires a capture '
            'repository (`--capture-repo=<owner/name>` or '
            '`$captureRepositoryEnvVar`).',
          );
        } else {
          errors.add(
            'Fixture `${fixture.id}` uses `file` mode with invalid capture '
            'repository `$rawRepo` (expected `<owner/name>` via '
            '`--capture-repo=<owner/name>` or `$captureRepositoryEnvVar`).',
          );
        }
        updatedFixtures.add(fixture);
        continue;
      }

      if (dryRun) {
        capturedNow++;
        updatedFixtures.add(fixture);
        continue;
      }

      final List<int>? htmlBytes = fixture.mode == 'file'
          ? _captureFileViewFixture(
              ghExecutable: ghExecutable,
              repository: normalizedCaptureRepo!,
              folder: captureFolder,
              fixtureId: fixture.id,
              inputBytes: inputBytes,
              tempDir: tempDir,
              errors: errors,
            )
          : _captureMarkdownApiFixture(
              ghExecutable: ghExecutable,
              mode: fixture.mode,
              fixtureId: fixture.id,
              inputBytes: inputBytes,
              tempDir: tempDir,
              errors: errors,
            );
      if (htmlBytes == null) {
        updatedFixtures.add(fixture);
        continue;
      }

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

String _fileViewContentsEndpoint({
  required String repository,
  required String folder,
  required String fixtureId,
}) {
  final String cleanRepo = repository.trim().replaceAll(RegExp(r'^/+|/+$'), '');
  final String cleanFolder = folder.trim().replaceAll(RegExp(r'^/+|/+$'), '');
  if (cleanFolder.isEmpty) {
    return 'repos/$cleanRepo/contents/$fixtureId.md';
  }
  return 'repos/$cleanRepo/contents/$cleanFolder/$fixtureId.md';
}

String? _normalizeCaptureRepository(String? repository) {
  if (repository == null) {
    return null;
  }
  final String trimmed = repository.trim().replaceAll(RegExp(r'^/+|/+$'), '');
  if (trimmed.isEmpty) {
    return null;
  }
  final List<String> segments = trimmed.split('/');
  if (segments.length != 2 ||
      segments[0].trim().isEmpty ||
      segments[1].trim().isEmpty) {
    return null;
  }
  return '${segments[0].trim()}/${segments[1].trim()}';
}

/// Returns true only when a non-zero `gh api` blob read failed with `HTTP 404`.
///
/// `gh` prints `gh: Not Found (HTTP 404)` for a missing file (and for a
/// missing or inaccessible repository, where the subsequent `PUT` fails and
/// reports the error); every other non-zero blob read is an error for that
/// fixture with no `PUT`.
bool _isMissingBlobStderr(String stderrText) {
  return stderrText.contains('HTTP 404');
}

List<int>? _captureMarkdownApiFixture({
  required String ghExecutable,
  required String mode,
  required String fixtureId,
  required List<int> inputBytes,
  required Directory tempDir,
  required List<String> errors,
}) {
  final String rawMarkdown = utf8.decode(inputBytes, allowMalformed: true);
  final String requestJson = jsonEncode(<String, Object?>{
    'text': rawMarkdown,
    'mode': mode,
  });
  final File requestFile = File('${tempDir.path}/$fixtureId.json')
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
        'X-GitHub-Api-Version: $githubApiVersion',
        '--input',
        requestFile.path,
      ],
      stdoutEncoding: null,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (err) {
    errors.add(
      'Failed to execute `$ghExecutable api markdown` for `$fixtureId`: $err',
    );
    return null;
  }

  if (result.exitCode != 0) {
    final String errText = (result.stderr as String? ?? '').trim();
    errors.add(
      '`$ghExecutable api markdown` exited ${result.exitCode} for `$fixtureId`: $errText',
    );
    return null;
  }

  return result.stdout as List<int>;
}

List<int>? _captureFileViewFixture({
  required String ghExecutable,
  required String repository,
  required String folder,
  required String fixtureId,
  required List<int> inputBytes,
  required Directory tempDir,
  required List<String> errors,
}) {
  ProcessResult readResult;
  try {
    readResult = Process.runSync(
      ghExecutable,
      buildFileViewReadBlobArgs(
        repository: repository,
        folder: folder,
        fixtureId: fixtureId,
      ),
      stdoutEncoding: null,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (err) {
    errors.add(
      'Failed to execute `$ghExecutable api` blob read for `$fixtureId`: $err',
    );
    return null;
  }

  String? existingBlobSha;
  if (readResult.exitCode == 0) {
    final String bodyText = utf8.decode(
      readResult.stdout as List<int>,
      allowMalformed: true,
    );
    Object? decoded;
    try {
      decoded = jsonDecode(bodyText);
    } on FormatException catch (err) {
      errors.add(
        'Invalid JSON from `$ghExecutable api` blob read for `$fixtureId`: $err',
      );
      return null;
    }
    if (decoded is! Map<String, Object?> ||
        decoded['sha'] is! String ||
        (decoded['sha'] as String).trim().isEmpty) {
      errors.add(
        'Missing blob `sha` in `$ghExecutable api` response for `$fixtureId`.',
      );
      return null;
    }
    existingBlobSha = (decoded['sha'] as String).trim();
  } else {
    final String errText = (readResult.stderr as String? ?? '').trim();
    if (!_isMissingBlobStderr(errText)) {
      errors.add(
        '`$ghExecutable api` blob read exited ${readResult.exitCode} for `$fixtureId`: $errText',
      );
      return null;
    }
  }

  final String putJson = jsonEncode(
    buildFileViewPutBlobBody(
      fixtureId: fixtureId,
      inputBytes: inputBytes,
      existingBlobSha: existingBlobSha,
    ),
  );
  final File requestFile = File('${tempDir.path}/$fixtureId.put.json')
    ..writeAsStringSync('$putJson\n');

  ProcessResult putResult;
  try {
    putResult = Process.runSync(
      ghExecutable,
      buildFileViewPutBlobArgs(
        repository: repository,
        folder: folder,
        fixtureId: fixtureId,
        requestFilePath: requestFile.path,
      ),
      stdoutEncoding: null,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (err) {
    errors.add(
      'Failed to execute `$ghExecutable api` PUT for `$fixtureId`: $err',
    );
    return null;
  }
  if (putResult.exitCode != 0) {
    final String errText = (putResult.stderr as String? ?? '').trim();
    errors.add(
      '`$ghExecutable api` PUT exited ${putResult.exitCode} for `$fixtureId`: $errText',
    );
    return null;
  }

  ProcessResult renderResult;
  try {
    renderResult = Process.runSync(
      ghExecutable,
      buildFileViewRenderHtmlArgs(
        repository: repository,
        folder: folder,
        fixtureId: fixtureId,
      ),
      stdoutEncoding: null,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (err) {
    errors.add(
      'Failed to execute `$ghExecutable api` HTML read for `$fixtureId`: $err',
    );
    return null;
  }
  if (renderResult.exitCode != 0) {
    final String errText = (renderResult.stderr as String? ?? '').trim();
    errors.add(
      '`$ghExecutable api` HTML read exited ${renderResult.exitCode} for `$fixtureId`: $errText',
    );
    return null;
  }

  return renderResult.stdout as List<int>;
}
