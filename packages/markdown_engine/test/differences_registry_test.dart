import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import 'support/repo_root.dart';

const String _differencesHeading = '#### Differences From GitHub';
const String _diffTagKeyword = 'difference';
const Set<String> _pinnedTableNames = <String>{'Reading', 'Drawing', 'Export'};
const Set<String> _requiredFixedTableNames = <String>{
  'Look',
  'Reading',
  'Drawing',
  'Export',
};

final RegExp _sectionBoundaryPattern = RegExp(r'^#{1,4}\s');
final RegExp _diagramHeadingPattern = RegExp(
  r'^Diagram limitations,\s+as of pele_dart\s+([^\s]+)\s*$',
);
final RegExp _tableSeparatorPattern = RegExp(r'^\|[\s:|-]+\|$');
final RegExp _kebabIdCellPattern = RegExp(r'^`([a-z0-9]+(?:-[a-z0-9]+)*)`$');
final RegExp _differenceTagPattern = RegExp(
  '\\[$_diffTagKeyword:\\s*([^\\]]+)\\]',
);
final RegExp _fixedByPattern = RegExp(r'^(?=.*[0-9])[A-Z]+-?[A-Z0-9]+$');
final RegExp _peleDartConstraintPattern = RegExp(
  r'^\s*pele_dart:\s*(.+?)\s*$',
  multiLine: true,
);
final RegExp _peleDartCitationPattern = RegExp(
  r'pele_dart\s+(\d+\.\d+\.\d+(?:\+\d+)?)',
);

/// Builds a synthetic difference tag without placing a literal tag in this
/// test file's own source text.
String _syntheticDifferenceTag(String id) => '[$_diffTagKeyword: $id]';

/// Extracts the lower bound from a pubspec version constraint line such as
/// `^1.13.0+1` or `>=1.13.0+1 <2.0.0`.
String? _extractPubspecConstraintLowerBound(String flutterPubspecText) {
  final RegExpMatch? match = _peleDartConstraintPattern.firstMatch(
    flutterPubspecText,
  );
  if (match == null) {
    return null;
  }
  String raw = match.group(1)!.trim();
  final int commentIndex = raw.indexOf('#');
  if (commentIndex >= 0) {
    raw = raw.substring(0, commentIndex).trim();
  }
  if ((raw.startsWith("'") && raw.endsWith("'")) ||
      (raw.startsWith('"') && raw.endsWith('"'))) {
    raw = raw.substring(1, raw.length - 1).trim();
  }
  if (raw.startsWith('^')) {
    raw = raw.substring(1).trim();
  } else if (raw.startsWith('>=')) {
    raw = raw.substring(2).trim();
  }
  if (raw.isEmpty) {
    return null;
  }
  final int spaceIndex = raw.indexOf(RegExp(r'\s'));
  return spaceIndex >= 0 ? raw.substring(0, spaceIndex) : raw;
}

/// Validates the Differences From GitHub registry across the API manual,
/// GitHub corpus manifest, package test tags, and Flutter package pubspec.
List<String> validateDifferencesRegistry({
  required String manualText,
  required GithubCorpusManifest manifest,
  required Map<String, String> testSources,
  required String flutterPubspecText,
  bool isReleaseGate = false,
}) {
  final List<String> errors = <String>[];

  final List<String> lines = manualText.split('\n');
  final int startIndex = lines.indexWhere(
    (String line) => line.trim() == _differencesHeading,
  );
  if (startIndex < 0) {
    errors.add('Missing "$_differencesHeading" section in API manual.');
    return errors;
  }

  final List<String> sectionLines = <String>[];
  for (int i = startIndex + 1; i < lines.length; i++) {
    final String line = lines[i];
    if (_sectionBoundaryPattern.hasMatch(line)) {
      break;
    }
    sectionLines.add(line);
  }

  final Set<String> allManualIds = <String>{};
  final Set<String> pinnedTableIds = <String>{};
  final Set<String> seenTables = <String>{};
  String? diagramPeleVersion;
  String? currentTable;
  bool seenHeaderRow = false;
  bool seenSeparatorRow = false;

  for (final String rawLine in sectionLines) {
    final String line = rawLine.trim();
    if (line.startsWith('##### ')) {
      final String heading = line.substring('##### '.length).trim();
      final RegExpMatch? diagramMatch = _diagramHeadingPattern.firstMatch(
        heading,
      );
      if (diagramMatch != null) {
        if (diagramPeleVersion != null) {
          errors.add('Duplicate Diagram limitations table heading.');
        }
        diagramPeleVersion = diagramMatch.group(1);
        currentTable = 'Diagram limitations';
      } else {
        if (!seenTables.add(heading)) {
          errors.add('Duplicate differences table heading "$heading".');
        }
        currentTable = heading;
      }
      seenHeaderRow = false;
      seenSeparatorRow = false;
      continue;
    }

    if (currentTable == null || !line.startsWith('|')) {
      continue;
    }
    if (!seenHeaderRow) {
      seenHeaderRow = true;
      continue;
    }
    if (!seenSeparatorRow && _tableSeparatorPattern.hasMatch(line)) {
      seenSeparatorRow = true;
      continue;
    }
    if (!seenSeparatorRow) {
      continue;
    }

    final List<String> cells = line.split('|');
    if (cells.length < 3) {
      errors.add('Malformed table row in "$currentTable": $line');
      continue;
    }
    final String firstCell = cells[1].trim();
    final RegExpMatch? idMatch = _kebabIdCellPattern.firstMatch(firstCell);
    if (idMatch == null) {
      errors.add(
        'Table "$currentTable" row id "$firstCell" is not a backticked '
        'kebab-case identifier.',
      );
      continue;
    }
    final String rowId = idMatch.group(1)!;
    if (!allManualIds.add(rowId)) {
      errors.add('Duplicate manual difference row id "$rowId".');
    }
    if (_pinnedTableNames.contains(currentTable)) {
      pinnedTableIds.add(rowId);
    }
  }

  for (final String requiredTable in _requiredFixedTableNames) {
    if (!seenTables.contains(requiredTable)) {
      errors.add(
        'Missing "##### $requiredTable" table under "$_differencesHeading".',
      );
    }
  }
  if (diagramPeleVersion == null) {
    errors.add(
      'Missing "##### Diagram limitations, as of pele_dart <version>" table '
      'under "$_differencesHeading".',
    );
  }

  final String? pubspecPeleVersion = _extractPubspecConstraintLowerBound(
    flutterPubspecText,
  );
  if (pubspecPeleVersion == null) {
    errors.add('Missing pele_dart dependency constraint in Flutter pubspec.');
  } else {
    if (diagramPeleVersion != null &&
        diagramPeleVersion != pubspecPeleVersion) {
      errors.add(
        'Diagram limitations heading version "$diagramPeleVersion" does not '
        'match Flutter pubspec pele_dart lower bound "$pubspecPeleVersion".',
      );
    }
    for (final RegExpMatch match in _peleDartCitationPattern.allMatches(
      manualText,
    )) {
      final String citedVersion = match.group(1)!;
      if (citedVersion != pubspecPeleVersion) {
        errors.add(
          'Manual cites pele_dart "$citedVersion" but Flutter pubspec lower '
          'bound is "$pubspecPeleVersion".',
        );
      }
    }
  }

  final Set<String> pinnedByTests = <String>{};
  final List<({String path, String id})> testTagRefs =
      <({String path, String id})>[];
  for (final MapEntry<String, String> entry in testSources.entries) {
    final Iterable<RegExpMatch> matches = _differenceTagPattern.allMatches(
      entry.value,
    );
    for (final RegExpMatch match in matches) {
      final String id = match.group(1)!.trim();
      testTagRefs.add((path: entry.key, id: id));
      pinnedByTests.add(id);
    }
  }

  final Set<String> pinnedByManifest = <String>{};
  for (final GithubCorpusFixture fixture in manifest.fixtures) {
    final bool hasException =
        fixture.recordedException != null &&
        fixture.recordedException!.trim().isNotEmpty;
    final String? manualDiff = fixture.manualDifference;
    final String? fixedBy = fixture.fixedBy;
    final bool hasManualDiff =
        manualDiff != null && manualDiff.trim().isNotEmpty;
    final bool hasFixedBy = fixedBy != null && fixedBy.trim().isNotEmpty;

    if (manualDiff != null && !hasManualDiff) {
      errors.add(
        'Fixture "${fixture.id}" sets an empty manualDifference value.',
      );
    }
    if (fixedBy != null && !hasFixedBy) {
      errors.add('Fixture "${fixture.id}" sets an empty fixedBy value.');
    }

    if (hasException) {
      if (!hasManualDiff && !hasFixedBy) {
        errors.add(
          'Fixture "${fixture.id}" has a recordedException but sets neither '
          'manualDifference nor fixedBy.',
        );
      } else if (hasManualDiff && hasFixedBy) {
        errors.add(
          'Fixture "${fixture.id}" sets both manualDifference and fixedBy.',
        );
      } else if (hasManualDiff) {
        pinnedByManifest.add(manualDiff);
        if (!allManualIds.contains(manualDiff)) {
          errors.add(
            'Fixture "${fixture.id}" manualDifference references unknown row '
            'id "$manualDiff".',
          );
        } else if (!pinnedTableIds.contains(manualDiff)) {
          errors.add(
            'Fixture "${fixture.id}" manualDifference "$manualDiff" must '
            'reference a Reading, Drawing, or Export row.',
          );
        }
      } else if (hasFixedBy) {
        if (!_fixedByPattern.hasMatch(fixedBy)) {
          errors.add(
            'Fixture "${fixture.id}" has invalid fixedBy identifier '
            '"$fixedBy".',
          );
        }
        if (isReleaseGate) {
          errors.add(
            'Release gate forbids remaining fixedBy "$fixedBy" on fixture '
            '"${fixture.id}".',
          );
        }
      }
    } else {
      if (manualDiff != null || fixedBy != null) {
        errors.add(
          'Fixture "${fixture.id}" has no recordedException and must not set '
          'manualDifference or fixedBy.',
        );
      }
    }
  }

  for (final ({String path, String id}) ref in testTagRefs) {
    if (!allManualIds.contains(ref.id)) {
      errors.add(
        'Test file "${ref.path}" references unknown manual difference id '
        '"${ref.id}".',
      );
    }
  }

  for (final String rowId in pinnedTableIds) {
    if (!pinnedByManifest.contains(rowId) && !pinnedByTests.contains(rowId)) {
      errors.add(
        'Manual difference row "$rowId" is not pinned by any corpus manifest '
        'manualDifference or test tag.',
      );
    }
  }

  return errors;
}

Map<String, String> _loadPackageTestSources() {
  final Map<String, String> sources = <String, String>{};
  for (final String relativeDir in const <String>[
    'packages/markdown_engine/test',
    'packages/markdown_engine_flutter/test',
  ]) {
    final Directory dir = Directory(repoPath(relativeDir));
    if (!dir.existsSync()) {
      continue;
    }
    final List<File> files = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('_test.dart'))
        .toList();
    files.sort((File a, File b) => a.path.compareTo(b.path));
    for (final File file in files) {
      sources[repoRelativePath(file)] = file.readAsStringSync();
    }
  }
  return sources;
}

GithubCorpusFixture _withoutAttribution(GithubCorpusFixture fixture) {
  final Map<String, Object?> json = fixture.toJson()
    ..remove('manualDifference')
    ..remove('fixedBy');
  return GithubCorpusFixture.fromJson(json);
}

/// [manifest] with its first recorded exception attributed to [fixedBy] alone.
GithubCorpusManifest _withFixedBy(
  GithubCorpusManifest manifest,
  String fixedBy,
) {
  final String id = manifest.fixtures
      .firstWhere((GithubCorpusFixture f) => f.recordedException != null)
      .id;
  return GithubCorpusManifest(
    schemaVersion: manifest.schemaVersion,
    description: manifest.description,
    fixtures: <GithubCorpusFixture>[
      for (final GithubCorpusFixture f in manifest.fixtures)
        if (f.id == id)
          _withoutAttribution(f).copyWith(fixedBy: fixedBy)
        else
          f,
    ],
  );
}

void main() {
  late String liveManualText;
  late GithubCorpusManifest liveManifest;
  late Map<String, String> liveTestSources;
  late String liveFlutterPubspecText;

  setUpAll(() {
    liveManualText = readRepoFile('doc/API_MANUAL.md');
    liveManifest = loadGithubCorpusManifest(
      repoPath(defaultGithubManifestPath),
    );
    liveTestSources = _loadPackageTestSources();
    liveFlutterPubspecText = readRepoFile(
      'packages/markdown_engine_flutter/pubspec.yaml',
    );
  });

  group('Differences From GitHub registry', () {
    test('live repository satisfies all registry invariants', () {
      final bool isReleaseGate =
          Platform.environment['MARKDOWN_ENGINE_RELEASE_GATE'] == '1';
      final List<String> errors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
        isReleaseGate: isReleaseGate,
      );
      expect(errors, isEmpty, reason: errors.join('\n'));
    });

    test('reports unattributed, doubly-attributed, and non-exception fixtures', () {
      // Mutation: remove manualDifference (and fixedBy) from a recordedException
      // fixture -> reports unattributed exception; set both -> reports conflict;
      // attribute a fixture without recordedException -> reports stray metadata.
      final GithubCorpusFixture exceptionFixture = liveManifest.fixtures
          .firstWhere(
            (GithubCorpusFixture f) =>
                f.recordedException != null && f.manualDifference != null,
          );
      final GithubCorpusManifest missingAttribution = GithubCorpusManifest(
        schemaVersion: liveManifest.schemaVersion,
        description: liveManifest.description,
        fixtures: <GithubCorpusFixture>[
          for (final GithubCorpusFixture f in liveManifest.fixtures)
            if (f.id == exceptionFixture.id) _withoutAttribution(f) else f,
        ],
      );
      final List<String> missingErrors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: missingAttribution,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        missingErrors,
        contains(contains('Fixture "${exceptionFixture.id}"')),
      );

      final GithubCorpusManifest bothSet = GithubCorpusManifest(
        schemaVersion: liveManifest.schemaVersion,
        description: liveManifest.description,
        fixtures: <GithubCorpusFixture>[
          for (final GithubCorpusFixture f in liveManifest.fixtures)
            if (f.id == exceptionFixture.id)
              f.copyWith(fixedBy: 'STEP1')
            else
              f,
        ],
      );
      final List<String> bothErrors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: bothSet,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        bothErrors,
        contains(contains('sets both manualDifference and fixedBy')),
      );

      final GithubCorpusFixture cleanFixture = liveManifest.fixtures.firstWhere(
        (GithubCorpusFixture f) => f.recordedException == null,
      );
      final GithubCorpusManifest strayAttribution = GithubCorpusManifest(
        schemaVersion: liveManifest.schemaVersion,
        description: liveManifest.description,
        fixtures: <GithubCorpusFixture>[
          for (final GithubCorpusFixture f in liveManifest.fixtures)
            if (f.id == cleanFixture.id) f.copyWith(fixedBy: 'STEP1') else f,
        ],
      );
      final List<String> strayErrors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: strayAttribution,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        strayErrors,
        contains(contains('has no recordedException and must not set')),
      );
    });

    test('reports deleted manual row with dangling tag and unpinned row', () {
      // Mutation: delete the `toml-frontmatter` row from manualText -> dangling
      // test tag reported; add an unpinned row -> missing pin reported.
      final String deletedRowManual = liveManualText
          .split('\n')
          .where((String line) => !line.startsWith('| `toml-frontmatter` |'))
          .join('\n');
      final List<String> deletedErrors = validateDifferencesRegistry(
        manualText: deletedRowManual,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        deletedErrors,
        contains(contains('unknown manual difference id "toml-frontmatter"')),
      );

      final String unpinnedRowManual = liveManualText.replaceFirst(
        '| `toml-frontmatter` |',
        '| `unpinned-row` | Synthetic | Synthetic | Synthetic | None |\n'
            '| `toml-frontmatter` |',
      );
      final List<String> unpinnedErrors = validateDifferencesRegistry(
        manualText: unpinnedRowManual,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        unpinnedErrors,
        contains(contains('row "unpinned-row" is not pinned')),
      );
    });

    test('reports renamed test difference tag as unknown and unpinned', () {
      // Mutation: rename the `kbd-box-cap` test tag to `kbd-cap-typo` ->
      // unknown tag id and unpinned manual row are both reported.
      final String targetTag = _syntheticDifferenceTag('kbd-box-cap');
      final String typoTag = _syntheticDifferenceTag('kbd-cap-typo');
      final Map<String, String> mutatedSources = <String, String>{
        for (final MapEntry<String, String> entry in liveTestSources.entries)
          entry.key: entry.value.replaceAll(targetTag, typoTag),
      };
      final List<String> errors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: liveManifest,
        testSources: mutatedSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        errors,
        contains(contains('unknown manual difference id "kbd-cap-typo"')),
      );
      expect(errors, contains(contains('row "kbd-box-cap" is not pinned')));
    });

    test('reports pele_dart constraint lower-bound drift', () {
      // Mutation: bump `pele_dart: ^1.13.0+1` to `^1.13.0+2` in Flutter
      // pubspec without updating the Diagram limitations heading -> version
      // drift reported.
      final String bumpedPubspec = liveFlutterPubspecText.replaceFirst(
        RegExp(r'pele_dart:\s*\^[^\s]+'),
        'pele_dart: ^1.13.0+2',
      );
      final List<String> errors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: bumpedPubspec,
      );
      expect(
        errors,
        contains(contains('does not match Flutter pubspec pele_dart')),
      );
    });

    test('release gate fails while any fixedBy entry remains', () {
      // Mutation: delete the `if (isReleaseGate)` check -> the release gate
      // accepts a fixture still waiting for a fix.
      final GithubCorpusManifest waiting = _withFixedBy(liveManifest, 'STEP1');
      List<String> errorsWith({required bool isReleaseGate}) =>
          validateDifferencesRegistry(
            manualText: liveManualText,
            manifest: waiting,
            testSources: liveTestSources,
            flutterPubspecText: liveFlutterPubspecText,
            isReleaseGate: isReleaseGate,
          );
      final Matcher forbidden = contains(
        contains('Release gate forbids remaining fixedBy "STEP1"'),
      );
      expect(errorsWith(isReleaseGate: true), forbidden);
      expect(errorsWith(isReleaseGate: false), isNot(forbidden));
    });

    test('reports fixture manualDifference referencing unknown row id', () {
      // Mutation: delete the `!allManualIds.contains(manualDiff)` check ->
      // unknown manualDifference id is not reported as an unknown row id.
      final GithubCorpusFixture exceptionFixture = liveManifest.fixtures
          .firstWhere(
            (GithubCorpusFixture f) =>
                f.recordedException != null && f.manualDifference != null,
          );
      final GithubCorpusManifest unknownRowManifest = GithubCorpusManifest(
        schemaVersion: liveManifest.schemaVersion,
        description: liveManifest.description,
        fixtures: <GithubCorpusFixture>[
          for (final GithubCorpusFixture f in liveManifest.fixtures)
            if (f.id == exceptionFixture.id)
              f.copyWith(manualDifference: 'unknown-row-id')
            else
              f,
        ],
      );
      final List<String> errors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: unknownRowManifest,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(errors, contains(contains('references unknown row id')));
    });

    test(
      'reports fixture manualDifference pointing to Look or Diagram limitations row',
      () {
        // Mutation: delete the `!pinnedTableIds.contains(manualDiff)` check ->
        // Look and Diagram limitations ids are accepted on corpus fixtures.
        final GithubCorpusFixture exceptionFixture = liveManifest.fixtures
            .firstWhere(
              (GithubCorpusFixture f) =>
                  f.recordedException != null && f.manualDifference != null,
            );
        for (final String nonPinnedId in const <String>[
          'footnote-section',
          'diagram-c4-labels',
        ]) {
          final GithubCorpusManifest badTargetManifest = GithubCorpusManifest(
            schemaVersion: liveManifest.schemaVersion,
            description: liveManifest.description,
            fixtures: <GithubCorpusFixture>[
              for (final GithubCorpusFixture f in liveManifest.fixtures)
                if (f.id == exceptionFixture.id)
                  f.copyWith(manualDifference: nonPinnedId)
                else
                  f,
            ],
          );
          final List<String> errors = validateDifferencesRegistry(
            manualText: liveManualText,
            manifest: badTargetManifest,
            testSources: liveTestSources,
            flutterPubspecText: liveFlutterPubspecText,
          );
          expect(
            errors,
            contains(
              contains('must reference a Reading, Drawing, or Export row'),
            ),
            reason: 'row id "$nonPinnedId"',
          );
        }
      },
    );

    test('reports invalid fixedBy identifier on recordedException fixture', () {
      // Mutation: replace `!_fixedByPattern.hasMatch(fixedBy)` with
      // `if (fixedBy != null)` or delete the pattern check -> malformed fixedBy
      // identifiers are accepted.
      for (final String badFixedBy in const <String>[
        'lower',
        'STEP1+STEP2',
        'STEP',
        'STEP1a',
      ]) {
        final List<String> errors = validateDifferencesRegistry(
          manualText: liveManualText,
          manifest: _withFixedBy(liveManifest, badFixedBy),
          testSources: liveTestSources,
          flutterPubspecText: liveFlutterPubspecText,
        );
        expect(
          errors,
          contains(contains('invalid fixedBy identifier')),
          reason: 'fixedBy "$badFixedBy"',
        );
      }
    });

    test('reports duplicate row id across two differences tables', () {
      // Mutation: delete the `!allManualIds.add(rowId)` check -> copying a
      // Reading row into the Export table is silently accepted.
      final String readingRow = liveManualText
          .split('\n')
          .firstWhere(
            (String line) => line.startsWith('| `toml-frontmatter` |'),
          );
      final String duplicateRowManual = liveManualText.replaceFirst(
        '| `export-frontmatter` |',
        '$readingRow\n| `export-frontmatter` |',
      );
      final List<String> errors = validateDifferencesRegistry(
        manualText: duplicateRowManual,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(errors, contains(contains('Duplicate manual difference row id')));
    });

    test('accepts matching >= pele_dart constraint and reports >= drift', () {
      // Mutation: delete the `>=` branch in `_extractPubspecConstraintLowerBound`
      // -> `>=1.13.0+1 <2.0.0` fails with a false version drift error.
      final String matchingRangePubspec = liveFlutterPubspecText.replaceFirst(
        RegExp(r'pele_dart:\s*\^[^\s]+'),
        'pele_dart: ">=1.13.0+1 <2.0.0"',
      );
      final List<String> matchingErrors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: matchingRangePubspec,
      );
      expect(matchingErrors, isEmpty, reason: matchingErrors.join('\n'));

      final String driftedRangePubspec = liveFlutterPubspecText.replaceFirst(
        RegExp(r'pele_dart:\s*\^[^\s]+'),
        'pele_dart: ">=1.13.0+2 <2.0.0"',
      );
      final List<String> driftedErrors = validateDifferencesRegistry(
        manualText: liveManualText,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: driftedRangePubspec,
      );
      expect(
        driftedErrors,
        contains(contains('does not match Flutter pubspec pele_dart')),
      );
    });

    test('reports pele_dart version drift in manual prose outside section', () {
      // Mutation: skip the whole-manual `_peleDartCitationPattern` scan ->
      // drifting the section 7.4 pele_dart citation leaves the heading green
      // and reports no error.
      const String section74Sentence =
          'See [diagram layout limitations](#differences-from-github) for '
          'known layout differences in `pele_dart 1.13.0+1`.';
      const String driftedSentence =
          'See [diagram layout limitations](#differences-from-github) for '
          'known layout differences in `pele_dart 1.12.0`.';
      expect(liveManualText, contains(section74Sentence));
      final String driftedManual = liveManualText.replaceFirst(
        section74Sentence,
        driftedSentence,
      );
      final List<String> errors = validateDifferencesRegistry(
        manualText: driftedManual,
        manifest: liveManifest,
        testSources: liveTestSources,
        flutterPubspecText: liveFlutterPubspecText,
      );
      expect(
        errors,
        contains(
          'Manual cites pele_dart "1.12.0" but Flutter pubspec lower bound is '
          '"1.13.0+1".',
        ),
      );
    });
  });
}
