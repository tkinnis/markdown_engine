import 'dart:convert';
import 'dart:io';

import 'sha256.dart';

/// Default workspace-relative path to the GitHub corpus manifest.
const String defaultGithubManifestPath = 'corpus/github/manifest.json';

/// Supported fixture capture modes in `corpus/github/manifest.json`
/// (`file`, `markdown`, or `gfm`) mapped to the upstream HTML source for each
/// mode.
const Map<String, String> githubCorpusModeSources = <String, String>{
  'file':
      'the repository file view, read back through the contents API '
      '(`Accept: application/vnd.github.html`)',
  'markdown': '`POST /markdown` with `mode=markdown`',
  'gfm': '`POST /markdown` with `mode=gfm`',
};

/// Supported fixture capture modes, in [githubCorpusModeSources] order.
final Set<String> githubCorpusModes = Set<String>.unmodifiable(
  githubCorpusModeSources.keys,
);

/// Pinned GitHub REST API version sent in `X-GitHub-Api-Version` headers.
const String githubApiVersion = '2022-11-28';

/// Markdown section heading in `REFERENCE.md` tracking GitHub corpus digests.
const String githubReferenceHeading =
    '## GitHub Renderer Corpus (`corpus/github/`)';

/// Formats [githubCorpusModes] in [githubCorpusModeSources] order for
/// validation messages.
String describeGithubCorpusModes() {
  final List<String> quoted = githubCorpusModeSources.keys
      .map((String mode) => '`$mode`')
      .toList(growable: false);
  return '${quoted.sublist(0, quoted.length - 1).join(', ')}, or ${quoted.last}';
}

/// Single fixture entry in `corpus/github/manifest.json`.
final class GithubCorpusFixture {
  /// Creates a GitHub corpus fixture descriptor.
  const GithubCorpusFixture({
    required this.id,
    required this.mode,
    required this.authority,
    required this.section,
    required this.targetCard,
    required this.inputPath,
    required this.expectedPath,
    required this.differenceIds,
    required this.description,
    this.previewDecision,
    this.recordedException,
    this.expectedEngineHtml,
    this.expectedEngineSha256,
    this.capturedAt,
    this.capturedMode,
    this.inputSha256,
    this.expectedSha256,
  });

  /// Parses a fixture entry from decoded JSON.
  factory GithubCorpusFixture.fromJson(Map<String, Object?> json) {
    final List<Object?> rawDiffs =
        (json['differenceIds'] as List<Object?>?) ?? const <Object?>[];
    return GithubCorpusFixture(
      id: json['id'] as String,
      mode: json['mode'] as String,
      authority: json['authority'] as String,
      section: json['section'] as String,
      targetCard: json['targetCard'] as String,
      inputPath: json['inputPath'] as String,
      expectedPath: json['expectedPath'] as String,
      differenceIds: rawDiffs.map((Object? e) => e as String).toList(),
      description: json['description'] as String,
      previewDecision: json['previewDecision'] as String?,
      recordedException: json['recordedException'] as String?,
      expectedEngineHtml: json['expectedEngineHtml'] as String?,
      expectedEngineSha256: json['expectedEngineSha256'] as String?,
      capturedAt: json['capturedAt'] as String?,
      capturedMode: json['capturedMode'] as String?,
      inputSha256: json['inputSha256'] as String?,
      expectedSha256: json['expectedSha256'] as String?,
    );
  }

  /// Unique kebab-case fixture identifier.
  final String id;

  /// Fixture capture mode, one of [githubCorpusModes].
  final String mode;

  /// Governing behavior authority (`github` or `preview`).
  final String authority;

  /// Logical architecture-review section grouping.
  final String section;

  /// Owning implementation card name.
  final String targetCard;

  /// Workspace-relative Markdown input path under `corpus/github/inputs/`.
  final String inputPath;

  /// Workspace-relative expected HTML path under `corpus/github/expected/`.
  final String expectedPath;

  /// Difference IDs exercised by this fixture.
  final List<String> differenceIds;

  /// One-line human-readable summary of the probed behavior.
  final String description;

  /// Preview-specific behavior decision when [authority] is `preview`.
  final String? previewDecision;

  /// Documented intentional divergence from GitHub's HTML output, if any.
  final String? recordedException;

  /// Expected HTML rendered by `MarkdownEngine` when [recordedException] is set.
  final String? expectedEngineHtml;

  /// SHA-256 of the normalized engine HTML when [recordedException] is set and
  /// the output is too large to hold inline. Used when [expectedEngineHtml] is
  /// null.
  final String? expectedEngineSha256;

  /// ISO-8601 UTC date (`YYYY-MM-DD`) when [expectedPath] was captured.
  final String? capturedAt;

  /// Capture mode, one of [githubCorpusModes], recorded when [expectedPath]
  /// was captured.
  final String? capturedMode;

  /// Lowercase SHA-256 digest of [inputPath] at capture time.
  final String? inputSha256;

  /// Lowercase SHA-256 digest of [expectedPath] at capture time.
  final String? expectedSha256;

  /// Returns a copy of this fixture with updated capture metadata.
  GithubCorpusFixture copyWith({
    String? mode,
    String? targetCard,
    List<String>? differenceIds,
    String? description,
    String? previewDecision,
    String? recordedException,
    String? expectedEngineHtml,
    String? expectedEngineSha256,
    String? capturedAt,
    String? capturedMode,
    String? inputSha256,
    String? expectedSha256,
  }) {
    return GithubCorpusFixture(
      id: id,
      mode: mode ?? this.mode,
      authority: authority,
      section: section,
      targetCard: targetCard ?? this.targetCard,
      inputPath: inputPath,
      expectedPath: expectedPath,
      differenceIds: differenceIds ?? this.differenceIds,
      description: description ?? this.description,
      previewDecision: previewDecision ?? this.previewDecision,
      recordedException: recordedException ?? this.recordedException,
      expectedEngineHtml: expectedEngineHtml ?? this.expectedEngineHtml,
      expectedEngineSha256: expectedEngineSha256 ?? this.expectedEngineSha256,
      capturedAt: capturedAt ?? this.capturedAt,
      capturedMode: capturedMode ?? this.capturedMode,
      inputSha256: inputSha256 ?? this.inputSha256,
      expectedSha256: expectedSha256 ?? this.expectedSha256,
    );
  }

  /// Serializes this fixture to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'mode': mode,
      'authority': authority,
      if (previewDecision != null) 'previewDecision': previewDecision,
      if (recordedException != null) 'recordedException': recordedException,
      if (expectedEngineHtml != null) 'expectedEngineHtml': expectedEngineHtml,
      if (expectedEngineSha256 != null)
        'expectedEngineSha256': expectedEngineSha256,
      'section': section,
      'targetCard': targetCard,
      'inputPath': inputPath,
      'expectedPath': expectedPath,
      'differenceIds': differenceIds,
      'description': description,
      if (capturedAt != null) 'capturedAt': capturedAt,
      if (capturedMode != null) 'capturedMode': capturedMode,
      if (inputSha256 != null) 'inputSha256': inputSha256,
      if (expectedSha256 != null) 'expectedSha256': expectedSha256,
    };
  }
}

/// Parsed representation of `corpus/github/manifest.json`.
final class GithubCorpusManifest {
  /// Creates a GitHub corpus manifest.
  const GithubCorpusManifest({
    required this.schemaVersion,
    required this.description,
    required this.fixtures,
  });

  /// Parses a manifest from decoded JSON.
  factory GithubCorpusManifest.fromJson(Map<String, Object?> json) {
    final List<Object?> rawFixtures =
        (json['fixtures'] as List<Object?>?) ?? const <Object?>[];
    return GithubCorpusManifest(
      schemaVersion: (json['schemaVersion'] as int?) ?? 1,
      description: (json['description'] as String?) ?? '',
      fixtures: rawFixtures
          .map(
            (Object? item) =>
                GithubCorpusFixture.fromJson(item as Map<String, Object?>),
          )
          .toList(),
    );
  }

  /// Manifest schema version.
  final int schemaVersion;

  /// Human-readable manifest summary.
  final String description;

  /// Ordered fixture entries.
  final List<GithubCorpusFixture> fixtures;

  /// Serializes this manifest to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'schemaVersion': schemaVersion,
      'description': description,
      'fixtures': fixtures
          .map((GithubCorpusFixture f) => f.toJson())
          .toList(growable: false),
    };
  }
}

/// Row parsed from the GitHub corpus table in `REFERENCE.md`.
final class GithubReferenceRow {
  /// Creates a parsed `REFERENCE.md` GitHub corpus row.
  const GithubReferenceRow({
    required this.id,
    required this.mode,
    required this.authority,
    required this.capturedAt,
    required this.expectedSha256,
  });

  /// Fixture identifier.
  final String id;

  /// Recorded capture mode, one of [githubCorpusModes].
  final String mode;

  /// Recorded authority (`github` or `preview`).
  final String authority;

  /// Recorded capture date (`YYYY-MM-DD`) or `pending`.
  final String capturedAt;

  /// Recorded 64-character lowercase SHA-256 digest or `pending`.
  final String expectedSha256;
}

/// Summary returned by [verifyGithubCorpusIntegrity].
final class GithubCorpusIntegrityResult {
  /// Creates a GitHub corpus integrity verification result.
  const GithubCorpusIntegrityResult({
    required this.totalFixtures,
    required this.capturedFixtures,
    required this.pendingFixtures,
    required this.errors,
  });

  /// Total fixtures declared in `manifest.json`.
  final int totalFixtures;

  /// Count of fixtures with an on-disk captured HTML output.
  final int capturedFixtures;

  /// Count of fixtures still awaiting `capture_github_corpus.dart`.
  final int pendingFixtures;

  /// Validation error messages; empty when integrity verification succeeds.
  final List<String> errors;

  /// Whether verification succeeded with zero errors.
  bool get isOk => errors.isEmpty;
}

/// Loads and parses a [GithubCorpusManifest] from [manifestPath].
GithubCorpusManifest loadGithubCorpusManifest(String manifestPath) {
  final File file = File(manifestPath);
  if (!file.existsSync()) {
    throw StateError('Missing GitHub corpus manifest: $manifestPath');
  }
  final Object? decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('Invalid JSON object in $manifestPath');
  }
  return GithubCorpusManifest.fromJson(decoded);
}

/// Writes [manifest] formatted with 2-space indentation to [manifestPath].
void saveGithubCorpusManifest(
  String manifestPath,
  GithubCorpusManifest manifest,
) {
  final String encoded = const JsonEncoder.withIndent(
    '  ',
  ).convert(manifest.toJson());
  File(manifestPath).writeAsStringSync('$encoded\n');
}

/// Extracts all GitHub corpus rows under [githubReferenceHeading] from
/// [referenceContent].
List<GithubReferenceRow> extractAllGithubReferenceRows(
  String referenceContent,
) {
  final String? section = _extractGithubReferenceSectionSlice(referenceContent);
  if (section == null) {
    return const <GithubReferenceRow>[];
  }
  final RegExp rowPattern = RegExp(
    r'^\|\s*`([^`\n|]+)`\s*\|\s*`([^`\n|]+)`\s*\|\s*`([^`\n|]+)`\s*\|\s*`([^`\n|]+)`\s*\|\s*`([^`\n|]+)`\s*\|',
    multiLine: true,
  );
  final List<GithubReferenceRow> rows = <GithubReferenceRow>[];
  for (final RegExpMatch match in rowPattern.allMatches(section)) {
    rows.add(
      GithubReferenceRow(
        id: match.group(1)!.trim(),
        mode: match.group(2)!.trim(),
        authority: match.group(3)!.trim(),
        capturedAt: match.group(4)!.trim(),
        expectedSha256: match.group(5)!.trim().toLowerCase(),
      ),
    );
  }
  return rows;
}

/// Extracts a GitHub corpus row for [fixtureId] from [referenceContent].
GithubReferenceRow? extractGithubReferenceRow(
  String referenceContent,
  String fixtureId,
) {
  for (final GithubReferenceRow row in extractAllGithubReferenceRows(
    referenceContent,
  )) {
    if (row.id == fixtureId) {
      return row;
    }
  }
  return null;
}

String? _extractGithubReferenceSectionSlice(String referenceContent) {
  final int headingIndex = referenceContent.indexOf(githubReferenceHeading);
  if (headingIndex == -1) {
    return null;
  }
  final int afterHeading = headingIndex + githubReferenceHeading.length;
  final RegExp nextBoundary = RegExp(r'\n---\n|\n## ', multiLine: true);
  final RegExpMatch? boundaryMatch = nextBoundary.firstMatch(
    referenceContent.substring(afterHeading),
  );
  if (boundaryMatch == null) {
    return referenceContent.substring(headingIndex);
  }
  return referenceContent.substring(
    headingIndex,
    afterHeading + boundaryMatch.start,
  );
}

/// Renders the `## GitHub Renderer Corpus` Markdown section for `REFERENCE.md`.
String renderGithubReferenceSection(GithubCorpusManifest manifest) {
  int capturedCount = 0;
  for (final GithubCorpusFixture f in manifest.fixtures) {
    if (f.expectedSha256 != null && f.expectedSha256!.isNotEmpty) {
      capturedCount++;
    }
  }
  final String modeSources = _describeManifestModeSources(manifest);
  final StringBuffer out = StringBuffer()
    ..writeln(githubReferenceHeading)
    ..writeln()
    ..writeln(
      '`tool/capture_github_corpus.dart` records verbatim GitHub HTML — '
      '$modeSources (`X-GitHub-Api-Version: $githubApiVersion`) — across '
      '`${manifest.fixtures.length}` fixtures (`$capturedCount` captured, '
      '`${manifest.fixtures.length - capturedCount}` pending), and '
      '`tool/sync_reference.dart --verify --require-github-captured` '
      'validates every captured digest below:',
    )
    ..writeln()
    ..writeln(
      '| Fixture ID | Mode | Authority | Capture Date | Expected HTML SHA-256 |',
    )
    ..writeln('| :--- | :--- | :--- | :--- | :--- |');

  for (final GithubCorpusFixture fixture in manifest.fixtures) {
    final String date =
        (fixture.capturedAt != null && fixture.capturedAt!.isNotEmpty)
        ? fixture.capturedAt!
        : 'pending';
    final String sha =
        (fixture.expectedSha256 != null && fixture.expectedSha256!.isNotEmpty)
        ? fixture.expectedSha256!.toLowerCase()
        : 'pending';
    final String recordedMode = fixture.capturedMode ?? fixture.mode;
    out.writeln(
      '| `${fixture.id}` | `$recordedMode` | `${fixture.authority}` | `$date` | `$sha` |',
    );
  }
  return out.toString().trimRight();
}

/// Replaces or appends the `## GitHub Renderer Corpus` section in
/// [referenceContent] with fresh rows from [manifest].
String updateReferenceMarkdownGithubSection(
  String referenceContent,
  GithubCorpusManifest manifest,
) {
  final String modeSources = _describeManifestModeSources(manifest);
  final String updated = referenceContent.replaceAllMapped(
    RegExp(
      r'(\|\s*\*\*GitHub Renderer\*\*\s*\|\s*`corpus/github/`\s*\|\s*)`\d+`\s+recorded GitHub[^\n|]*(\|)',
    ),
    (Match m) =>
        '${m.group(1)!}`${manifest.fixtures.length}` recorded GitHub renderer '
        'fixtures ($modeSources) captured via '
        '`tool/capture_github_corpus.dart` and evaluated via '
        '`tool/verify_spec.dart --github`. ${m.group(2)!}',
  );

  final String renderedSection = renderGithubReferenceSection(manifest);
  final int headingIndex = updated.indexOf(githubReferenceHeading);
  if (headingIndex == -1) {
    final String trimmed = updated.trimRight();
    return '$trimmed\n\n---\n\n$renderedSection\n';
  }

  final int afterHeading = headingIndex + githubReferenceHeading.length;
  final RegExp nextBoundary = RegExp(r'\n---\n|\n## ', multiLine: true);
  final RegExpMatch? boundaryMatch = nextBoundary.firstMatch(
    updated.substring(afterHeading),
  );
  if (boundaryMatch == null) {
    final String prefix = updated.substring(0, headingIndex);
    return '$prefix$renderedSection\n';
  }

  final int boundaryOffset = afterHeading + boundaryMatch.start;
  final String prefix = updated.substring(0, headingIndex);
  final String suffix = updated.substring(boundaryOffset);
  return '$prefix$renderedSection$suffix';
}

/// Resolves a workspace-relative [relativePath] under [workspaceRoot].
String resolveWorkspacePath(String workspaceRoot, String relativePath) {
  if (relativePath.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(relativePath) ||
      workspaceRoot == '.' ||
      workspaceRoot.isEmpty) {
    return relativePath;
  }
  if (workspaceRoot.endsWith('/')) {
    return '$workspaceRoot$relativePath';
  }
  return '$workspaceRoot/$relativePath';
}

/// Verifies `corpus/github/manifest.json`, input files, captured expected HTML
/// files, and `REFERENCE.md` table rows and summary counts.
GithubCorpusIntegrityResult verifyGithubCorpusIntegrity({
  required String manifestPath,
  required String referenceText,
  String workspaceRoot = '.',
  bool requireAllCaptured = false,
}) {
  final List<String> errors = <String>[];
  final File manifestFile = File(manifestPath);
  if (!manifestFile.existsSync()) {
    return GithubCorpusIntegrityResult(
      totalFixtures: 0,
      capturedFixtures: 0,
      pendingFixtures: 0,
      errors: <String>['Missing GitHub corpus manifest: $manifestPath.'],
    );
  }

  final GithubCorpusManifest manifest;
  try {
    manifest = loadGithubCorpusManifest(manifestPath);
  } on Object catch (err) {
    return GithubCorpusIntegrityResult(
      totalFixtures: 0,
      capturedFixtures: 0,
      pendingFixtures: 0,
      errors: <String>['Failed to parse $manifestPath: $err'],
    );
  }

  final List<GithubReferenceRow> allRows = extractAllGithubReferenceRows(
    referenceText,
  );
  final Map<String, GithubReferenceRow> rowsById =
      <String, GithubReferenceRow>{};
  for (final GithubReferenceRow r in allRows) {
    if (rowsById.containsKey(r.id)) {
      errors.add('Duplicate GitHub corpus row `${r.id}` in REFERENCE.md.');
    } else {
      rowsById[r.id] = r;
    }
  }

  final Set<String> seenIds = <String>{};
  final RegExp datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  final RegExp shaPattern = RegExp(r'^[0-9a-f]{64}$');
  int capturedCount = 0;
  int pendingCount = 0;

  for (final GithubCorpusFixture fixture in manifest.fixtures) {
    if (!seenIds.add(fixture.id)) {
      errors.add('Duplicate GitHub corpus fixture ID `${fixture.id}`.');
    }
    if (!githubCorpusModes.contains(fixture.mode)) {
      errors.add(
        'Invalid mode `${fixture.mode}` on fixture `${fixture.id}` '
        '(expected ${describeGithubCorpusModes()}).',
      );
    }
    if (fixture.authority != 'github' && fixture.authority != 'preview') {
      errors.add(
        'Invalid authority `${fixture.authority}` on fixture `${fixture.id}` '
        '(expected `github` or `preview`).',
      );
    }
    if (fixture.recordedException != null &&
        fixture.recordedException!.trim().isNotEmpty) {
      final bool hasHtml =
          fixture.expectedEngineHtml != null &&
          fixture.expectedEngineHtml!.trim().isNotEmpty;
      final String? sha = fixture.expectedEngineSha256;
      if (!hasHtml && sha == null) {
        errors.add(
          'Fixture `${fixture.id}` declares `recordedException` without '
          '`expectedEngineHtml` or `expectedEngineSha256`.',
        );
      }
      if (sha != null && !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
        errors.add(
          'Fixture `${fixture.id}` has an `expectedEngineSha256` that is not '
          '64 lowercase hex characters.',
        );
      }
    }

    final String inputDiskPath = resolveWorkspacePath(
      workspaceRoot,
      fixture.inputPath,
    );
    final File inputFile = File(inputDiskPath);
    String? actualInputSha;
    if (!inputFile.existsSync()) {
      errors.add(
        'Missing input Markdown file `${fixture.inputPath}` for `${fixture.id}`.',
      );
    } else {
      actualInputSha = computeFileSha256(inputDiskPath);
      if (fixture.inputSha256 != null && fixture.inputSha256!.isNotEmpty) {
        if (actualInputSha != fixture.inputSha256!.toLowerCase()) {
          errors.add(
            'Input SHA-256 mismatch for `${fixture.inputPath}`: '
            'actual=$actualInputSha, manifest=${fixture.inputSha256}.',
          );
        }
      }
    }

    final GithubReferenceRow? row = rowsById[fixture.id];
    if (row == null) {
      errors.add(
        'Missing GitHub corpus row for `${fixture.id}` in REFERENCE.md.',
      );
    } else {
      if (row.mode != fixture.mode) {
        errors.add(
          'Mode mismatch for `${fixture.id}` in REFERENCE.md: '
          'row=${row.mode}, manifest=${fixture.mode}.',
        );
      }
      if (row.authority != fixture.authority) {
        errors.add(
          'Authority mismatch for `${fixture.id}` in REFERENCE.md: '
          'row=${row.authority}, manifest=${fixture.authority}.',
        );
      }
    }

    final String expectedDiskPath = resolveWorkspacePath(
      workspaceRoot,
      fixture.expectedPath,
    );
    final File expectedFile = File(expectedDiskPath);
    if (expectedFile.existsSync()) {
      capturedCount++;
      final String? actualExpectedSha = computeFileSha256(expectedDiskPath);
      if (actualExpectedSha == null) {
        errors.add(
          'Unable to compute SHA-256 digest of `${fixture.expectedPath}`.',
        );
        continue;
      }
      if (fixture.inputSha256 == null ||
          !shaPattern.hasMatch(fixture.inputSha256!.toLowerCase())) {
        errors.add(
          'Captured fixture `${fixture.id}` is missing a 64-character lowercase '
          '`inputSha256` digest in manifest.json.',
        );
      }
      if (fixture.capturedMode != null &&
          fixture.capturedMode != fixture.mode) {
        errors.add(
          'Stale captured mode on `${fixture.id}`: manifest mode=${fixture.mode}, '
          'capturedMode=${fixture.capturedMode}.',
        );
      }
      if (fixture.capturedAt == null ||
          !datePattern.hasMatch(fixture.capturedAt!)) {
        errors.add(
          'Captured fixture `${fixture.id}` is missing a YYYY-MM-DD '
          '`capturedAt` date in manifest.json.',
        );
      }
      if (fixture.expectedSha256 == null ||
          fixture.expectedSha256!.toLowerCase() != actualExpectedSha) {
        errors.add(
          'Expected HTML SHA-256 mismatch in manifest.json for `${fixture.id}`: '
          'actual=$actualExpectedSha, manifest=${fixture.expectedSha256}.',
        );
      }
      if (row != null) {
        if (!datePattern.hasMatch(row.capturedAt) ||
            (fixture.capturedAt != null &&
                row.capturedAt != fixture.capturedAt)) {
          errors.add(
            'Capture date mismatch in REFERENCE.md for `${fixture.id}`: '
            'REFERENCE.md=${row.capturedAt}, manifest=${fixture.capturedAt}.',
          );
        }
        if (!shaPattern.hasMatch(row.expectedSha256) ||
            row.expectedSha256 != actualExpectedSha) {
          errors.add(
            'Expected HTML SHA-256 mismatch in REFERENCE.md for `${fixture.id}`: '
            'actual=$actualExpectedSha, REFERENCE.md=${row.expectedSha256}.',
          );
        }
      }
    } else {
      pendingCount++;
      if (requireAllCaptured) {
        errors.add(
          'Uncaptured GitHub fixture `${fixture.id}`: missing `${fixture.expectedPath}`.',
        );
      }
      if (fixture.expectedSha256 != null &&
          fixture.expectedSha256!.isNotEmpty) {
        errors.add(
          'Fixture `${fixture.id}` records expectedSha256 in manifest.json '
          'without `${fixture.expectedPath}` on disk.',
        );
      }
      if (row != null && row.expectedSha256 != 'pending') {
        errors.add(
          'Uncaptured fixture `${fixture.id}` must record `pending` in '
          'REFERENCE.md (found `${row.expectedSha256}`).',
        );
      }
    }
  }

  for (final String rowId in rowsById.keys) {
    if (!seenIds.contains(rowId)) {
      errors.add(
        'Extra orphan GitHub corpus row `$rowId` in REFERENCE.md not present in manifest.json.',
      );
    }
  }

  final String? sectionSlice = _extractGithubReferenceSectionSlice(
    referenceText,
  );
  if (sectionSlice == null) {
    errors.add('Missing `$githubReferenceHeading` section in REFERENCE.md.');
  } else {
    final RegExp summaryPattern = RegExp(
      r'across `(\d+)` fixtures \(`(\d+)` captured, `(\d+)` pending\)',
    );
    final RegExpMatch? summaryMatch = summaryPattern.firstMatch(sectionSlice);
    if (summaryMatch == null) {
      errors.add(
        'Missing fixture count summary line under `$githubReferenceHeading` in REFERENCE.md.',
      );
    } else {
      final int docTotal = int.parse(summaryMatch.group(1)!);
      final int docCaptured = int.parse(summaryMatch.group(2)!);
      final int docPending = int.parse(summaryMatch.group(3)!);
      if (docTotal != manifest.fixtures.length ||
          docCaptured != capturedCount ||
          docPending != pendingCount) {
        errors.add(
          'GitHub corpus summary count mismatch in REFERENCE.md: '
          'documented=($docTotal total, $docCaptured captured, $docPending pending), '
          'actual=(${manifest.fixtures.length} total, $capturedCount captured, $pendingCount pending).',
        );
      }
    }
  }

  final RegExp overviewRowPattern = RegExp(
    r'\|\s*\*\*GitHub Renderer\*\*\s*\|\s*`corpus/github/`\s*\|\s*`(\d+)`\s+recorded GitHub',
  );
  final RegExpMatch? overviewMatch = overviewRowPattern.firstMatch(
    referenceText,
  );
  if (overviewMatch != null) {
    final int overviewCount = int.parse(overviewMatch.group(1)!);
    if (overviewCount != manifest.fixtures.length) {
      errors.add(
        'GitHub Renderer overview row count mismatch in REFERENCE.md: '
        'documented=$overviewCount, manifest=${manifest.fixtures.length}.',
      );
    }
  }

  return GithubCorpusIntegrityResult(
    totalFixtures: manifest.fixtures.length,
    capturedFixtures: capturedCount,
    pendingFixtures: pendingCount,
    errors: errors,
  );
}

String _describeManifestModeSources(GithubCorpusManifest manifest) {
  final Set<String> presentModes = <String>{
    for (final GithubCorpusFixture fixture in manifest.fixtures)
      fixture.capturedMode ?? fixture.mode,
  };
  final List<String> clauses = <String>[
    for (final MapEntry<String, String> entry
        in githubCorpusModeSources.entries)
      if (presentModes.contains(entry.key))
        '${entry.value} for `${entry.key}` rows',
  ];
  if (clauses.length <= 1) {
    return clauses.join();
  }
  if (clauses.length == 2) {
    return '${clauses[0]} and ${clauses[1]}';
  }
  return '${clauses.sublist(0, clauses.length - 1).join(', ')}, and ${clauses.last}';
}
