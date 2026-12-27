import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_direction.dart'
    show githubAutoDirectionTags;
import 'package:test/test.dart';

import '../../../tool/benchmark_suite.dart' hide main;
import '../../../tool/generate_emoji.dart'
    show gemojiCommit, gemojiDbSha256, gemojiLicenseSha256, gemojiTag;
import '../../../tool/src/benchmark_gate.dart';
import '../../../tool/src/benchmark_workloads.dart';
import '../../../tool/src/default_options_golden.dart';
import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_corpus_capture.dart';
import '../../../tool/src/github_corpus_eval.dart';
import '../../../tool/src/github_html_normalizer.dart';
import '../../../tool/src/public_api_extractor.dart';
import '../../../tool/src/sha256.dart';
import '../../../tool/verify_spec.dart';
import 'support/repo_root.dart';

typedef _GateReport = RelativeBenchmarkGateReport;
typedef _IntegrityResult = GithubCorpusIntegrityResult;

Map<String, GithubCorpusFixture> _fixturesById(GithubCorpusManifest manifest) {
  return <String, GithubCorpusFixture>{
    for (final GithubCorpusFixture f in manifest.fixtures) f.id: f,
  };
}

Map<String, String> _loadPackageLibSources(String libDirPath) {
  final Directory libDir = Directory(libDirPath);
  final String root = libDir.path.replaceAll(r'\', '/');
  final Map<String, String> sources = <String, String>{};
  for (final FileSystemEntity entity in libDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    final String norm = entity.path.replaceAll(r'\', '/');
    final String rel = norm.startsWith('$root/')
        ? norm.substring(root.length + 1)
        : norm;
    sources[rel] = entity.readAsStringSync();
  }
  return sources;
}

bool _hasSoftParagraphLineBreak(String markdown) {
  final List<String> lines = markdown
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  bool inFence = false;
  bool prevWasProseLine = false;
  for (final String rawLine in lines) {
    final String trimmed = rawLine.trim();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      prevWasProseLine = false;
      continue;
    }
    if (inFence || trimmed.isEmpty) {
      prevWasProseLine = false;
      continue;
    }
    String stripped = trimmed;
    while (stripped.startsWith('>')) {
      stripped = stripped.substring(1).trimLeft();
    }
    if (stripped.isEmpty ||
        stripped.startsWith('#') ||
        stripped.startsWith('[!') ||
        stripped.startsWith('- ') ||
        stripped.startsWith('* ') ||
        RegExp(r'^\d+\.\s').hasMatch(stripped) ||
        stripped == r'$$') {
      prevWasProseLine = false;
      continue;
    }
    if (prevWasProseLine) {
      return true;
    }
    prevWasProseLine = true;
  }
  return false;
}

ProcessResult _runDart(String repoRoot, List<String> args) {
  return Process.runSync(
    Platform.resolvedExecutable,
    args,
    workingDirectory: repoRoot,
  );
}

void main() {
  final String manifestPath = '$repoRoot/corpus/github/manifest.json';

  group('GitHub corpus manifest, modes, inputs, and targetCards', () {
    test('manifest declares 396 unique fixtures with existing inputs', () {
      // Mutation: drop a fixture, duplicate an ID, reference a missing .md file, or record a fixture in a mode other than file or gfm.
      final GithubCorpusManifest manifest = loadGithubCorpusManifest(
        manifestPath,
      );
      expect(manifest.fixtures.length, 396);
      final Set<String> ids = <String>{};
      final Set<String> diffIds = <String>{};
      for (final GithubCorpusFixture f in manifest.fixtures) {
        expect(ids.add(f.id), isTrue, reason: 'Duplicate fixture ID ${f.id}');
        expect(f.mode, isIn(githubCorpusModes));
        expect(f.mode, anyOf('file', 'gfm'));
        expect(f.authority, anyOf('github', 'preview'));
        expect(f.description.trim(), isNotEmpty);
        expect(
          File('$repoRoot/${f.inputPath}').existsSync(),
          isTrue,
          reason: 'Missing input ${f.inputPath}',
        );
        diffIds.addAll(f.differenceIds);
      }
      expect(diffIds.length, greaterThanOrEqualTo(86));
    });

    test(
      'every imported file fixture has a gfm -comment twin with the same input bytes, and the 84 single file recordings are the fixtures outside the imported groups',
      () {
        // Mutations: delete one imported `-comment` fixture (red); point a twin at other input bytes (red); record a twin in file mode (red).
        const List<String> importedGroupPrefixes = <String>[
          'html5-',
          'github-text-',
          'html-tag-set-',
          'list-nesting-',
          'showcase-',
          'math-in-footnote',
        ];
        // Imported `file` fixtures recorded once, each with the reason it has
        // no comment twin.
        const Map<String, String> singleRecordingAllowlist = <String, String>{};
        final GithubCorpusManifest manifest = loadGithubCorpusManifest(
          manifestPath,
        );
        final Map<String, GithubCorpusFixture> byId = _fixturesById(manifest);
        bool imported(String id) => importedGroupPrefixes.any(id.startsWith);
        int singleFileRecordings = 0;
        int twins = 0;
        for (final GithubCorpusFixture f in manifest.fixtures) {
          if (imported(f.id) && f.id.endsWith('-comment')) {
            final String fileId = f.id.substring(
              0,
              f.id.length - '-comment'.length,
            );
            expect(f.mode, 'gfm', reason: f.id);
            expect(byId[fileId]?.mode, 'file', reason: '${f.id} file twin');
            continue;
          }
          if (f.mode != 'file') {
            continue;
          }
          if (!imported(f.id)) {
            singleFileRecordings++;
            continue;
          }
          if (singleRecordingAllowlist.containsKey(f.id)) {
            continue;
          }
          final GithubCorpusFixture? twin = byId['${f.id}-comment'];
          expect(twin, isNotNull, reason: '${f.id} has no -comment twin');
          expect(twin!.mode, 'gfm', reason: twin.id);
          expect(
            File('$repoRoot/${twin.inputPath}').readAsBytesSync(),
            File('$repoRoot/${f.inputPath}').readAsBytesSync(),
            reason: twin.id,
          );
          twins++;
        }
        expect(singleFileRecordings, 84);
        expect(twins, 147);
        for (final String id in singleRecordingAllowlist.keys) {
          expect(byId[id]?.mode, 'file', reason: id);
        }
      },
    );

    test(
      'alerts, math, and GFM task-checkbox fixtures use gfm mode without soft breaks',
      () {
        // Mutation: move an alert/math/task fixture to mode="file", add a soft break in its prose, or move a frontmatter fixture to mode="gfm".
        final GithubCorpusManifest manifest = loadGithubCorpusManifest(
          manifestPath,
        );
        final Map<String, GithubCorpusFixture> byId = _fixturesById(manifest);

        const List<String> requiredGfmFeatureFixtures = <String>[
          'math-inline-double-dollar',
          'math-escaped-parens-brackets',
          'math-dollar-currency-probe',
          'math-dollar-spacing-rules',
          'math-backtick-inline',
          'math-fenced-code-block',
          'alert-lowercase-marker',
          'alert-text-on-marker-line',
          'alert-nested-in-list',
          'alert-nested-in-blockquote',
          'look-task-checkbox-sizing',
          'rtl-alert-bar-and-corners',
          'copy-alert-title-and-list-markers',
        ];

        for (final String id in requiredGfmFeatureFixtures) {
          final GithubCorpusFixture fixture = byId[id]!;
          expect(
            fixture.mode,
            'gfm',
            reason: '$id requires mode=gfm so /markdown activates the filter.',
          );
          final String input = File(
            '$repoRoot/${fixture.inputPath}',
          ).readAsStringSync();
          expect(
            _hasSoftParagraphLineBreak(input),
            isFalse,
            reason:
                '$id must avoid soft line breaks so gfm hard_wrap does not alter paragraphs.',
          );
        }

        // The file view parses frontmatter (mode=gfm does not), so the frontmatter fixtures record the file view.
        expect(byId['frontmatter-nested-yaml']!.mode, 'file');
        expect(byId['copy-frontmatter-and-footnote-backlinks']!.mode, 'file');
        expect(byId['frontmatter-toml']!.mode, 'file');
        expect(byId['frontmatter-duplicate-key']!.mode, 'file');
        expect(byId['frontmatter-toml-comment'], isNull);
        expect(byId['frontmatter-duplicate-key-comment'], isNull);
      },
    );

    test(
      'four boundary/dedup fixture inputs and five targetCard mappings match architecture plan',
      () {
        // Mutation: shrink nesting/table caps below engine thresholds, invert Dup-1 order, or misassign targetCard.
        final String nestingMd = File(
          '$repoRoot/corpus/github/inputs/container-nesting-cap.md',
        ).readAsStringSync();
        final String firstQuoteLine = nestingMd.split('\n').first;
        final int quoteDepth = '>'.allMatches(firstQuoteLine).length;
        expect(quoteDepth, greaterThan(MarkdownBudgets.defaultMaxNestingDepth));
        final int bulletItems = RegExp(
          r'^\s*-\s+',
          multiLine: true,
        ).allMatches(nestingMd).length;
        expect(
          bulletItems * 2,
          greaterThan(MarkdownBudgets.defaultMaxNestingDepth),
        );

        final String deepHtmlMd = File(
          '$repoRoot/corpus/github/inputs/html-deep-fragment-cap.md',
        ).readAsStringSync();
        final int divOpenCount = '<div'.allMatches(deepHtmlMd).length;
        expect(divOpenCount, greaterThan(32));

        final String tableRowsMd = File(
          '$repoRoot/corpus/github/inputs/html-table-structure-and-rows.md',
        ).readAsStringSync();
        final int trCount = '<tr'.allMatches(tableRowsMd).length;
        expect(trCount, greaterThan(500));

        final String slugDedupMd = File(
          '$repoRoot/corpus/github/inputs/heading-slug-duplicate-dedup.md',
        ).readAsStringSync();
        final int explicitDup1Idx = slugDedupMd.indexOf('### Dup-1');
        final int firstDupIdx = slugDedupMd.indexOf('## Dup\n');
        expect(explicitDup1Idx, greaterThanOrEqualTo(0));
        expect(firstDupIdx, greaterThan(explicitDup1Idx));

        final GithubCorpusManifest manifest = loadGithubCorpusManifest(
          manifestPath,
        );
        final Map<String, GithubCorpusFixture> byId = _fixturesById(manifest);
        expect(
          byId['inline-abbr-tooltip']!.targetCard,
          'engine-html-semantics',
        );
        expect(byId['container-nesting-cap']!.targetCard, 'engine-budgets');
        expect(
          byId['heading-explicit-id-atx']!.targetCard,
          'engine-github-preset-emoji',
        );
        expect(
          byId['heading-explicit-id-setext-nested-charset']!.targetCard,
          'engine-github-preset-emoji',
        );
        const String virtualId = 'perf-virtualization-and-selection-containers';
        expect(byId[virtualId]!.targetCard, 'engine-flutter-container-items');
        final String virtualDecision = byId[virtualId]!.previewDecision!;
        expect(virtualDecision.contains('followStreamEnd'), isFalse);
      },
    );

    test(
      'live workspace passes verifyGithubCorpusIntegrity with requireAllCaptured: true',
      () {
        // Mutation: omit a captured HTML file, leave stale inputSha256/capturedMode, or desync REFERENCE.md.
        final String refText = File(
          '$repoRoot/REFERENCE.md',
        ).readAsStringSync();
        final GithubCorpusIntegrityResult result = verifyGithubCorpusIntegrity(
          manifestPath: manifestPath,
          referenceText: refText,
          workspaceRoot: repoRoot,
          requireAllCaptured: true,
        );
        expect(result.totalFixtures, 396);
        expect(result.pendingFixtures, 0);
        expect(result.errors, isEmpty);
      },
    );

    test(
      'verifyGithubCorpusIntegrity accepts file mode through githubCorpusModes and rejects unknown modes naming the preset of each mode',
      () {
        // Mutation: drop 'file' from githubCorpusModeSources (red: file-ok fails and bogus-mode message loses `file`); name the wrong preset for a mode (red); join a single mode like a list (red).
        expect(githubCorpusModes, equals(<String>{'file', 'gfm'}));
        final List<String> orderedModes = githubCorpusModes.toList();
        expect(orderedModes, <String>['file', 'gfm']);
        expect(githubCorpusModePresets, <String, String>{
          'file': 'MarkdownOptions.github()',
          'gfm': 'MarkdownOptions.githubComment()',
        });
        expect(() => githubCorpusModes.add('extra'), throwsUnsupportedError);
        expect(githubCorpusModePresets.keys, orderedModes);
        expect(
          describeGithubCorpusModes(),
          '`file`, compared with `MarkdownOptions.github()`, or `gfm`, '
          'compared with `MarkdownOptions.githubComment()`',
        );
        // One mode is named alone, with no list separator before it.
        expect(
          describeGithubCorpusModes(
            modePresets: const <String, String>{
              'file': 'MarkdownOptions.github()',
            },
          ),
          '`file`, compared with `MarkdownOptions.github()`',
        );
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_integrity_modes_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);

          final File fileIn = File('$inDir/file-ok.md')
            ..writeAsStringSync('# File view\n');
          final File fileOut = File('$outDir/file-ok.html')
            ..writeAsStringSync('<h1>File view</h1>\n');
          final File bogusIn = File('$inDir/bogus-mode.md')
            ..writeAsStringSync('# Bogus\n');
          final File bogusOut = File('$outDir/bogus-mode.html')
            ..writeAsStringSync('<h1>Bogus</h1>\n');

          final GithubCorpusManifest testManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Mode validation test',
            fixtures: <GithubCorpusFixture>[
              GithubCorpusFixture(
                id: 'file-ok',
                mode: 'file',
                authority: 'github',
                section: 'syntax',
                targetCard: 'html-stream',
                inputPath: 'corpus/github/inputs/file-ok.md',
                expectedPath: 'corpus/github/expected/file-ok.html',
                differenceIds: const <String>[],
                description: 'Valid file-mode fixture.',
                capturedAt: '2026-12-12',
                capturedMode: 'file',
                inputSha256: sha256Hex(fileIn.readAsBytesSync()),
                expectedSha256: sha256Hex(fileOut.readAsBytesSync()),
              ),
              GithubCorpusFixture(
                id: 'bogus-mode',
                mode: 'bogus',
                authority: 'github',
                section: 'syntax',
                targetCard: 'html-stream',
                inputPath: 'corpus/github/inputs/bogus-mode.md',
                expectedPath: 'corpus/github/expected/bogus-mode.html',
                differenceIds: const <String>[],
                description: 'Invalid mode fixture.',
                capturedAt: '2026-12-12',
                capturedMode: 'bogus',
                inputSha256: sha256Hex(bogusIn.readAsBytesSync()),
                expectedSha256: sha256Hex(bogusOut.readAsBytesSync()),
              ),
            ],
          );
          final String tempManifest =
              '${temp.path}/corpus/github/manifest.json';
          saveGithubCorpusManifest(tempManifest, testManifest);
          final String refText = renderGithubReferenceSection(testManifest);
          expect(refText, contains('Accept: application/vnd.github.html'));
          expect(refText, contains('contents API'));
          expect(refText, isNot(contains('`mode=gfm`')));
          expect(refText, isNot(contains('`mode=markdown`')));
          expect(refText, contains('| `file-ok` | `file` | `github` |'));

          final GithubCorpusIntegrityResult result =
              verifyGithubCorpusIntegrity(
                manifestPath: tempManifest,
                referenceText: refText,
                workspaceRoot: temp.path,
                requireAllCaptured: true,
              );
          expect(result.isOk, isFalse);
          expect(
            result.errors.where((String e) => e.contains('`file-ok`')),
            isEmpty,
          );
          expect(result.errors, <String>[
            'Invalid mode `bogus` on fixture `bogus-mode`: expected `file`, '
                'compared with `MarkdownOptions.github()`, or `gfm`, compared '
                'with `MarkdownOptions.githubComment()`.',
          ]);
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'verifyGithubCorpusIntegrity reports a markdown fixture as an invalid mode naming file for MarkdownOptions.github()',
      () {
        // Mutation: keep 'markdown' in githubCorpusModeSources (red: the fixture passes the check).
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_integrity_markdown_mode_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);
          final File input = File('$inDir/md-mode.md')
            ..writeAsStringSync('# Title\n');
          final File expected = File('$outDir/md-mode.html')
            ..writeAsStringSync('<h1>Title</h1>\n');
          final GithubCorpusManifest testManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'markdown mode',
            fixtures: <GithubCorpusFixture>[
              GithubCorpusFixture(
                id: 'md-mode',
                mode: 'markdown',
                authority: 'github',
                section: 'syntax',
                targetCard: 'html-stream',
                inputPath: 'corpus/github/inputs/md-mode.md',
                expectedPath: 'corpus/github/expected/md-mode.html',
                differenceIds: const <String>[],
                description: 'A POST /markdown recording with mode=markdown.',
                capturedAt: '2026-12-12',
                capturedMode: 'markdown',
                inputSha256: sha256Hex(input.readAsBytesSync()),
                expectedSha256: sha256Hex(expected.readAsBytesSync()),
              ),
            ],
          );
          final String tempManifest =
              '${temp.path}/corpus/github/manifest.json';
          saveGithubCorpusManifest(tempManifest, testManifest);
          final GithubCorpusIntegrityResult result =
              verifyGithubCorpusIntegrity(
                manifestPath: tempManifest,
                referenceText: renderGithubReferenceSection(testManifest),
                workspaceRoot: temp.path,
                requireAllCaptured: true,
              );
          expect(result.errors, <String>[
            'Invalid mode `markdown` on fixture `md-mode`: expected `file`, '
                'compared with `MarkdownOptions.github()`, or `gfm`, compared '
                'with `MarkdownOptions.githubComment()`.',
          ]);
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    // The manifest is ASCII: the writer escapes every code unit past
    // U+007F, so a capture leaves the entries it does not touch byte for
    // byte. Mutation: write the encoder's output as it is (red: the file
    // holds `Straße`).
    test('saveGithubCorpusManifest escapes every non-ASCII code unit', () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'gh_manifest_ascii_test_',
      );
      try {
        final String path = '${temp.path}/manifest.json';
        const String description = 'Straße, ↩ and 😀 in "quotes"\n';
        saveGithubCorpusManifest(
          path,
          const GithubCorpusManifest(
            schemaVersion: 1,
            description: description,
            fixtures: <GithubCorpusFixture>[],
          ),
        );
        final String written = File(path).readAsStringSync();
        expect(written.codeUnits.where((int u) => u > 0x7F), isEmpty);
        expect(
          written,
          contains(r'"Stra\u00dfe, \u21a9 and \ud83d\ude00 in \"quotes\"\n"'),
        );
        expect(loadGithubCorpusManifest(path).description, description);
      } finally {
        temp.deleteSync(recursive: true);
      }
    });

    test(
      'renderGithubReferenceSection and updateReferenceMarkdownGithubSection describe only manifest modes in map order',
      () {
        // Mutations: hardcode the file+gfm clauses (red on the gfm-only manifest); iterate fixture order instead of githubCorpusModeSources map order (red when gfm precedes file); change any word of the summary-row replacement text (red).
        const String liveOverviewRow =
            '| **GitHub Renderer** | `corpus/github/` | `95` recorded GitHub '
            '`/markdown` REST API fixtures (`mode=markdown` and `mode=gfm`) '
            'captured via `tool/capture_github_corpus.dart` and evaluated via '
            '`tool/verify_spec.dart --github`. |';
        const String seedReference =
            '# Reference\n\n'
            '| Suite | Path | Scope |\n'
            '| :--- | :--- | :--- |\n'
            '$liveOverviewRow\n\n'
            '---\n\n'
            '## GitHub Renderer Corpus (`corpus/github/`)\n\n'
            'Placeholder.\n';

        GithubCorpusFixture makeFixture(String id, String mode) {
          return GithubCorpusFixture(
            id: id,
            mode: mode,
            authority: 'github',
            section: 'syntax',
            targetCard: 'html-stream',
            inputPath: 'corpus/github/inputs/$id.md',
            expectedPath: 'corpus/github/expected/$id.html',
            differenceIds: const <String>[],
            description: 'Fixture $id.',
            capturedAt: '2026-12-12',
            capturedMode: mode,
            inputSha256: 'a' * 64,
            expectedSha256: 'b' * 64,
          );
        }

        String header(String clause, int count) =>
            '`tool/capture_github_corpus.dart` records verbatim GitHub HTML — '
            '$clause (`X-GitHub-Api-Version: 2022-11-28`) — '
            'across `$count` fixtures (`$count` captured, `0` pending), and '
            '`tool/sync_reference.dart --verify --require-github-captured` '
            'validates every captured digest below:';
        String summaryRow(String clause, int count) =>
            '| **GitHub Renderer** | `corpus/github/` | `$count` recorded GitHub '
            'renderer fixtures ($clause) captured via '
            '`tool/capture_github_corpus.dart` and evaluated via '
            '`tool/verify_spec.dart --github`. |';

        final GithubCorpusManifest gfmOnly = GithubCorpusManifest(
          schemaVersion: 1,
          description: 'gfm only',
          fixtures: <GithubCorpusFixture>[makeFixture('gfm-sample', 'gfm')],
        );
        const String gfmClause =
            '`POST /markdown` with `mode=gfm` for `gfm` rows';
        expect(
          renderGithubReferenceSection(gfmOnly).split('\n')[2],
          header(gfmClause, 1),
        );
        final String updatedGfm = updateReferenceMarkdownGithubSection(
          seedReference,
          gfmOnly,
        );
        expect(updatedGfm.split('\n')[4], summaryRow(gfmClause, 1));
        expect(updatedGfm, isNot(contains('contents API')));
        expect(updatedGfm, isNot(contains('mode=markdown')));

        final GithubCorpusManifest gfmThenFile = GithubCorpusManifest(
          schemaVersion: 1,
          description: 'gfm and file',
          fixtures: <GithubCorpusFixture>[
            makeFixture('gfm-sample', 'gfm'),
            makeFixture('file-sample', 'file'),
          ],
        );
        const String fileGfmClause =
            'the repository file view, read back through the contents API '
            '(`Accept: application/vnd.github.html`) for `file` rows and '
            '`POST /markdown` with `mode=gfm` for `gfm` rows';
        expect(
          renderGithubReferenceSection(gfmThenFile).split('\n')[2],
          header(fileGfmClause, 2),
        );
        final String updatedFileGfm = updateReferenceMarkdownGithubSection(
          seedReference,
          gfmThenFile,
        );
        expect(updatedFileGfm.split('\n')[4], summaryRow(fileGfmClause, 2));
        expect(updatedFileGfm, contains(header(fileGfmClause, 2)));
        expect(updatedFileGfm, isNot(contains('mode=markdown')));
      },
    );

    test(
      'the generated GitHub section lists every recorded exception and an update keeps the hand-written subsections after it',
      () {
        // Mutations: end the rewritten span at the next `## ` only (red: the normalizer subsection is lost); render the exception rows without the Area or Reason column (red); escape no pipe in a reason (red); keep a reason's newlines (red: the `wrapped` row splits).
        GithubCorpusFixture makeFixture(String id, {String? exception}) {
          return GithubCorpusFixture(
            id: id,
            mode: 'file',
            authority: 'github',
            section: 'syntax',
            targetCard: 'area-$id',
            inputPath: 'corpus/github/inputs/$id.md',
            expectedPath: 'corpus/github/expected/$id.html',
            differenceIds: const <String>[],
            description: 'Fixture $id.',
            capturedAt: '2026-12-12',
            capturedMode: 'file',
            inputSha256: 'a' * 64,
            expectedSha256: 'b' * 64,
            recordedException: exception,
            expectedEngineSha256: exception == null ? null : 'c' * 64,
          );
        }

        final GithubCorpusManifest manifest = GithubCorpusManifest(
          schemaVersion: 1,
          description: 'exceptions',
          fixtures: <GithubCorpusFixture>[
            makeFixture('plain'),
            makeFixture(
              'held',
              exception: 'GitHub draws `a|b`; the engine draws `a`.',
            ),
            makeFixture(
              'wrapped',
              exception:
                  '  GitHub draws two lines;\n   the engine draws one.\n',
            ),
          ],
        );
        final String section = renderGithubReferenceSection(manifest);
        final List<String> lines = section.split('\n');
        final int headingIndex = lines.indexOf('### Recorded Exceptions');
        expect(headingIndex, greaterThan(0));
        expect(lines[headingIndex + 1], isEmpty);
        expect(lines[headingIndex + 2], githubRecordedExceptionsIntro);
        expect(lines[headingIndex + 3], isEmpty);
        expect(lines.sublist(headingIndex + 4), <String>[
          '| Fixture ID | Area | Reason |',
          '| :--- | :--- | :--- |',
          r'| `held` | `area-held` | GitHub draws `a\|b`; the engine draws `a`. |',
          '| `wrapped` | `area-wrapped` | GitHub draws two lines; the engine '
              'draws one. |',
        ]);
        expect(
          renderGithubReferenceSection(
            GithubCorpusManifest(
              schemaVersion: 1,
              description: 'no exceptions',
              fixtures: <GithubCorpusFixture>[makeFixture('plain')],
            ),
          ),
          isNot(contains('### Recorded Exceptions')),
        );

        const String normalizerSubsection =
            '### Comparison Normalizer Rules\n\nHand-written rules.\n';
        const String reference =
            '# Reference\n\n'
            '## GitHub Renderer Corpus (`corpus/github/`)\n\n'
            'Stale summary.\n\n'
            '### Recorded Exceptions\n\n'
            '| Fixture ID | Area | Reason |\n'
            '| :--- | :--- | :--- |\n'
            '| `gone` | `area-gone` | Stale row. |\n\n'
            '$normalizerSubsection\n'
            '## Gemoji Emoji Table\n\nPins.\n';
        final String updated = updateReferenceMarkdownGithubSection(
          reference,
          manifest,
        );
        expect(
          updated,
          '# Reference\n\n$section\n\n$normalizerSubsection\n'
          '## Gemoji Emoji Table\n\nPins.\n',
        );
        expect(
          updateReferenceMarkdownGithubSection(updated, manifest),
          updated,
        );
      },
    );

    test(
      'verifyGithubCorpusIntegrity holds the generated section, recorded exceptions included, to the manifest and leaves the hand-written subsections after it alone',
      () {
        // Mutations: skip the comparison with renderGithubReferenceSection (red: a changed, dropped or added exception passes); read the section up to the next `## ` only (red: the hand-written subsection counts as drift).
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_integrity_exceptions_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);
          GithubCorpusFixture makeFixture(String id, {String? exception}) {
            final File input = File('$inDir/$id.md')
              ..writeAsStringSync('# $id\n');
            final File expected = File('$outDir/$id.html')
              ..writeAsStringSync('<h1>$id</h1>\n');
            return GithubCorpusFixture(
              id: id,
              mode: 'file',
              authority: 'github',
              section: 'syntax',
              targetCard: 'area-$id',
              inputPath: 'corpus/github/inputs/$id.md',
              expectedPath: 'corpus/github/expected/$id.html',
              differenceIds: const <String>[],
              description: 'Fixture $id.',
              capturedAt: '2026-12-12',
              capturedMode: 'file',
              inputSha256: sha256Hex(input.readAsBytesSync()),
              expectedSha256: sha256Hex(expected.readAsBytesSync()),
              recordedException: exception,
              expectedEngineSha256: exception == null ? null : 'c' * 64,
            );
          }

          final String tempManifest =
              '${temp.path}/corpus/github/manifest.json';
          List<String> errorsFor(
            List<GithubCorpusFixture> fixtures,
            String referenceText,
          ) {
            saveGithubCorpusManifest(
              tempManifest,
              GithubCorpusManifest(
                schemaVersion: 1,
                description: 'exceptions',
                fixtures: fixtures,
              ),
            );
            return verifyGithubCorpusIntegrity(
              manifestPath: tempManifest,
              referenceText: referenceText,
              workspaceRoot: temp.path,
              requireAllCaptured: true,
            ).errors;
          }

          final List<GithubCorpusFixture> recorded = <GithubCorpusFixture>[
            makeFixture('plain'),
            makeFixture('held', exception: 'GitHub draws a; the engine b.'),
          ];
          final String recordedSection = renderGithubReferenceSection(
            GithubCorpusManifest(
              schemaVersion: 1,
              description: 'exceptions',
              fixtures: recorded,
            ),
          );
          final String reference =
              '# Reference\n\n$recordedSection\n\n'
              '### Comparison Normalizer Rules\n\nHand-written rules.\n\n'
              '## Gemoji Emoji Table\n\nPins.\n';
          expect(errorsFor(recorded, reference), isEmpty);

          const String drift =
              'REFERENCE.md `## GitHub Renderer Corpus (`corpus/github/`)` '
              'section differs from the section manifest.json generates, ';
          const String rewrite =
              '. `dart run tool/capture_github_corpus.dart` rewrites it from '
              'manifest.json.';
          // The `held` exception row is the section's last line.
          final int heldLine = recordedSection.split('\n').length;

          // A changed reason.
          expect(
            errorsFor(<GithubCorpusFixture>[
              recorded[0],
              makeFixture('held', exception: 'GitHub draws a; the engine c.'),
            ], reference),
            <String>[
              '${drift}first at line $heldLine of the section: '
                  'REFERENCE.md=| `held` | `area-held` | GitHub draws a; the '
                  'engine b. |, manifest=| `held` | `area-held` | GitHub draws '
                  'a; the engine c. |$rewrite',
            ],
          );

          // A dropped exception: the manifest generates no exception table.
          expect(
            errorsFor(<GithubCorpusFixture>[
              recorded[0],
              makeFixture('held'),
            ], reference),
            <String>[
              '${drift}first at line ${heldLine - 7} of the section: '
                  'REFERENCE.md=, manifest=<end of section>$rewrite',
            ],
          );

          // An added exception: REFERENCE.md lacks its row.
          expect(
            errorsFor(<GithubCorpusFixture>[
              makeFixture('plain', exception: 'GitHub draws p; the engine q.'),
              recorded[1],
            ], reference),
            <String>[
              '${drift}first at line $heldLine of the section: '
                  'REFERENCE.md=| `held` | `area-held` | GitHub draws a; the '
                  'engine b. |, manifest=| `plain` | `area-plain` | GitHub '
                  'draws p; the engine q. |$rewrite',
            ],
          );
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );
  });

  group('GitHub HTML normalizer chrome rules and diff preservation', () {
    test(
      '[difference: export-page-chrome] Rule 1 (stripHeadingPermalinkChrome) drops empty anchor id and trims heading newline',
      () {
        // Mutation: emit <h1 id=""></h1> on empty heading slugs or leave trailing newline before </h2>.
        final String emptyHeadingHtml = File(
          '$repoRoot/corpus/github/expected/heading-slug-empty.html',
        ).readAsStringSync();
        final String normalizedEmpty = normalizeGithubHtmlForComparison(
          emptyHeadingHtml,
          mode: 'markdown',
        );
        expect(
          normalizedEmpty,
          '<h1></h1>\n<h2 id="user-content--1">😀</h2>\n<h3>***</h3>',
        );

        const String multilineHeading =
            '<div class="markdown-heading" dir="auto">'
            '<h2 class="heading-element" dir="auto">Line one\n</h2>'
            '<a id="user-content-line-one" class="anchor" aria-label="Permalink: Line one" href="#line-one"></a>'
            '</div>';
        expect(
          normalizeGithubHtmlForComparison(multilineHeading, mode: 'markdown'),
          '<h2 id="user-content-line-one">Line one</h2>',
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 2 (stripAlertTitleOcticonAndWhitespace) removes Octicon SVG and normalizes alert newlines',
      () {
        // Mutation: leave <svg class="octicon"> inside <p class="markdown-alert-title">.
        const String ghAlert =
            '<div class="markdown-alert markdown-alert-tip" dir="auto">'
            '<p class="markdown-alert-title" dir="auto">'
            '<svg class="octicon octicon-light-bulb mr-2" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path d="M8 1"></path></svg>'
            'Tip</p>'
            '<p dir="auto">Helpful hint.</p>'
            '</div>';
        final String engineAlert = const MarkdownEngine().renderToHtml(
          '> [!TIP]\n> Helpful hint.\n',
        );
        expect(
          normalizeGithubHtmlForComparison(ghAlert, mode: 'gfm'),
          normalizeGithubHtmlForComparison(engineAlert, mode: 'gfm'),
        );
      },
    );

    test(
      'Rule 7c (collapseListItemWhiteSpace) drops white space before </li> and between items',
      () {
        // Mutations: keep the white space before `</li>` (red: `L10\n</li>`
        // differs from `L10</li>`); keep the white space between items or
        // drop it entirely (red: `</li><li>` differs from `</li>\n<li>`);
        // apply the rule inside `<pre>` (red: the code keeps its line feed).
        const String github =
            '<ul dir="auto">\n<li>L10\n\n</li><li>L11\n\n</li><li>L12</li>\n</ul>';
        const String engine =
            '<ul>\n<li>L10</li>\n<li>L11</li>\n<li>L12</li>\n</ul>';
        expect(
          normalizeGithubHtmlForComparison(github, mode: 'markdown'),
          '<ul>\n<li>L10</li>\n<li>L11</li>\n<li>L12</li>\n</ul>',
        );
        expect(
          normalizeGithubHtmlForComparison(engine, mode: 'markdown'),
          normalizeGithubHtmlForComparison(github, mode: 'markdown'),
        );
        expect(
          collapseListItemWhiteSpace(
            '<li>\n<p>a</p>\n</li>  <li><code>b </code></li>',
          ),
          '<li>\n<p>a</p></li>\n<li><code>b </code></li>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<pre><code>&lt;li&gt;a\n</li>\n</code></pre>',
            mode: 'markdown',
          ),
          '<pre><code>&lt;li&gt;a\n</li>\n</code></pre>',
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 3 (stripMathRendererChrome) strips <math-renderer> and data-run-id while keeping dollar delimiters',
      () {
        // Mutation: strip outer $ delimiters from <math-renderer> or keep data-run-id.
        const String ghMath =
            '<p dir="auto">Formula '
            '<math-renderer class="js-inline-math" style="display: inline" data-static-url="https://github.githubassets.com/static" data-run-id="98ab12">\$x + 1\$</math-renderer>'
            ' end.</p>\n'
            '<math-renderer class="js-display-math" style="display: block" data-run-id="98ab12">\$\$\na^2 + b^2 = c^2\n\$\$</math-renderer>';
        final String engineMath = const MarkdownEngine().renderToHtml(
          'Formula \$x + 1\$ end.\n\n\$\$\na^2 + b^2 = c^2\n\$\$\n',
        );
        expect(
          normalizeGithubHtmlForComparison(ghMath, mode: 'gfm'),
          normalizeGithubHtmlForComparison(engineMath, mode: 'gfm'),
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 4 (stripHighlightCodeFenceChrome) unwraps PrettyLights spans and preserves trailing newline',
      () {
        // Mutation: omit trailing newline before </code></pre> or keep <span class="pl-*"> tags.
        final String captured = File(
          '$repoRoot/corpus/github/expected/perf-keystroke-suffix-identity.html',
        ).readAsStringSync();
        final RegExp highlightBlock = RegExp(
          r'<div class="highlight highlight-source-dart[^"]*"[^>]*>[\s\S]*?</div>',
        );
        final RegExpMatch fenceMatch = highlightBlock.firstMatch(captured)!;
        final String capturedFence = fenceMatch.group(0)!;
        final String engineFence = const MarkdownEngine().renderToHtml(
          '```dart\nfinal int cachedFence = 42;\n```\n',
        );
        expect(
          normalizeGithubHtmlForComparison(capturedFence, mode: 'markdown'),
          normalizeGithubHtmlForComparison(engineFence, mode: 'markdown'),
        );
      },
    );

    test(
      '[difference: image-link] Rule 5 (stripCamoAndLightboxChrome) unwraps Camo lightbox links, restores <source srcset>, and strips responsive img style',
      () {
        // Mutation: rewrite <img src> before comparing <a href> == <img src>, keep Camo <source srcset>, or keep GitHub max-width style on <img>.
        final String percentImgHtml = File(
          '$repoRoot/corpus/github/expected/html-img-percent-width.html',
        ).readAsStringSync();
        expect(
          normalizeGithubHtmlForComparison(percentImgHtml, mode: 'markdown'),
          '<p><img alt="Half-width banner" src="https://example.org/banner.png" width="50%"></p>',
        );

        final String alignImgHtml = File(
          '$repoRoot/corpus/github/expected/html-img-align-attribute.html',
        ).readAsStringSync();
        expect(
          normalizeGithubHtmlForComparison(alignImgHtml, mode: 'markdown'),
          '<p><img align="right" alt="Right aligned" height="120" src="https://example.org/avatar.png" width="120"></p>',
        );

        final String pictureHtml = File(
          '$repoRoot/corpus/github/expected/html-picture-prefers-color-scheme.html',
        ).readAsStringSync();
        final String normalizedPic = normalizeGithubHtmlForComparison(
          pictureHtml,
          mode: 'markdown',
        );
        expect(normalizedPic.contains('camo.githubusercontent.com'), isFalse);
        expect(
          normalizedPic.contains(
            '<source media="(prefers-color-scheme: dark)" srcset="https://example.org/logo-dark.png">',
          ),
          isTrue,
        );
        expect(
          normalizedPic.contains(
            '<source media="(prefers-color-scheme: light)" srcset="https://example.org/logo-light.png">',
          ),
          isTrue,
        );
      },
    );

    test(
      '[difference: image-link] Rule 5 unwraps a lightbox link with an empty href around an image GitHub writes with no source, and keeps one around an image with a source',
      () {
        // Mutations: unwrap only where the href equals the source; unwrap an
        // empty href around an image that keeps its source.
        const String lightbox =
            '<a target="_blank" rel="noopener noreferrer" href="">'
            '<img alt="Data image" style="max-width: 100%;"></a>';
        expect(
          stripCamoAndLightboxChrome('<p>$lightbox</p>'),
          '<p><img alt="Data image" style="max-width: 100%;"></p>',
        );
        const String sourced =
            '<a target="_blank" rel="noopener noreferrer" href="">'
            '<img src="a.png" alt="A"></a>';
        expect(
          stripCamoAndLightboxChrome('<p>$sourced</p>'),
          '<p>$sourced</p>',
        );
        const String noLightboxRel =
            '<a target="_blank" href=""><img alt="B"></a>';
        expect(
          stripCamoAndLightboxChrome('<p>$noLightboxRel</p>'),
          '<p>$noLightboxRel</p>',
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 6 (footnote chrome) strips sr-only heading, footnote-ref/backref classes, and data-footnote-backref-idx',
      () {
        // Mutation: omit footnote-ref, footnote-backref, or data-footnote-backref-idx from scoped footnote chrome stripping.
        final String ghFootnote = File(
          '$repoRoot/corpus/github/expected/look-footnote-section-muted-gutter.html',
        ).readAsStringSync();
        final String mdFootnote = File(
          '$repoRoot/corpus/github/inputs/look-footnote-section-muted-gutter.md',
        ).readAsStringSync();
        final String engineFootnote = const MarkdownEngine()
            .renderToHtml(mdFootnote)
            .replaceAll('id="fnref-', 'id="user-content-fnref-')
            .replaceAll('id="fn-', 'id="user-content-fn-');
        expect(
          normalizeGithubHtmlForComparison(ghFootnote, mode: 'markdown'),
          normalizeGithubHtmlForComparison(engineFootnote, mode: 'markdown'),
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 6 (task-list checkbox chrome) strips injected id="" and aria-label on captured gfm task-list fixtures',
      () {
        // Mutation: omit isTaskCheckboxInput id="" or Completed/Incomplete task aria-label stripping in _shouldStripScopedChromeAttr.
        final GithubCorpusManifest manifest = loadGithubCorpusManifest(
          manifestPath,
        );
        final Map<String, GithubCorpusFixture> byId = _fixturesById(manifest);
        const MarkdownEngine engine = MarkdownEngine();

        for (final String fixtureId in const <String>[
          'look-task-checkbox-sizing',
          'copy-alert-title-and-list-markers',
        ]) {
          final GithubCorpusFixture fixture = byId[fixtureId]!;
          final String markdown = File(
            '$repoRoot/${fixture.inputPath}',
          ).readAsStringSync();
          final String capturedHtml = File(
            '$repoRoot/${fixture.expectedPath}',
          ).readAsStringSync();
          expect(capturedHtml, contains('class="task-list-item-checkbox"'));
          expect(capturedHtml, contains('id=""'));
          expect(capturedHtml, contains('aria-label="Completed task"'));

          final String engineHtml = engine.renderToHtml(
            markdown,
            options: defaultOptionsForGithubFixture(fixture),
          );
          expect(
            normalizeGithubHtmlForComparison(capturedHtml, mode: fixture.mode),
            normalizeGithubHtmlForComparison(engineHtml, mode: fixture.mode),
            reason: '$fixtureId should match engine cmark-gfm task-list HTML.',
          );
        }

        final GithubCorpusEvaluation eval = evaluateGithubCorpus(
          manifestPath: manifestPath,
          workspaceRoot: repoRoot,
          engine: engine,
        );
        expect(
          eval.failures.any(
            (GithubFixtureFailure f) =>
                f.id == 'look-task-checkbox-sizing' ||
                f.id == 'copy-alert-title-and-list-markers',
          ),
          isFalse,
        );
      },
    );

    test(
      'preserves id="" and task aria-label attributes as differences on non-task-checkbox elements',
      () {
        // Mutation: strip id="" or task aria-label globally or on inputs lacking class="task-list-item-checkbox".
        final String divWithTaskAttrs = normalizeGithubHtmlForComparison(
          '<div id="" aria-label="Completed task">x</div>',
          mode: 'gfm',
        );
        final String plainDiv = normalizeGithubHtmlForComparison(
          '<div>x</div>',
          mode: 'gfm',
        );
        expect(
          divWithTaskAttrs,
          '<div aria-label="Completed task" id="">x</div>',
        );
        expect(divWithTaskAttrs, isNot(equals(plainDiv)));

        expect(
          normalizeGithubHtmlForComparison('<span id="">x</span>', mode: 'gfm'),
          isNot(
            equals(
              normalizeGithubHtmlForComparison('<span>x</span>', mode: 'gfm'),
            ),
          ),
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<span aria-label="Incomplete task">x</span>',
            mode: 'gfm',
          ),
          isNot(
            equals(
              normalizeGithubHtmlForComparison('<span>x</span>', mode: 'gfm'),
            ),
          ),
        );

        final String textInputWithAttrs = normalizeGithubHtmlForComparison(
          '<input type="text" id="" aria-label="Completed task">',
          mode: 'gfm',
        );
        final String plainTextInput = normalizeGithubHtmlForComparison(
          '<input type="text">',
          mode: 'gfm',
        );
        expect(
          textInputWithAttrs,
          '<input aria-label="Completed task" id="" type="text">',
        );
        expect(textInputWithAttrs, isNot(equals(plainTextInput)));

        expect(
          normalizeGithubHtmlForComparison(
            '<p><input type="checkbox" id="">x</p>',
            mode: 'gfm',
          ),
          isNot(
            equals(
              normalizeGithubHtmlForComparison(
                '<p><input type="checkbox">x</p>',
                mode: 'gfm',
              ),
            ),
          ),
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<p><input type="checkbox" aria-label="Completed task">x</p>',
            mode: 'gfm',
          ),
          isNot(
            equals(
              normalizeGithubHtmlForComparison(
                '<p><input type="checkbox">x</p>',
                mode: 'gfm',
              ),
            ),
          ),
        );

        expect(
          normalizeGithubHtmlForComparison(
            '<input type="checkbox" class="task-list-item-checkbox" id="task-1" disabled="">',
            mode: 'gfm',
          ),
          isNot(
            equals(
              normalizeGithubHtmlForComparison(
                '<input type="checkbox" disabled="">',
                mode: 'gfm',
              ),
            ),
          ),
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<input type="checkbox" class="task-list-item-checkbox" aria-label="Select item" disabled="">',
            mode: 'gfm',
          ),
          isNot(
            equals(
              normalizeGithubHtmlForComparison(
                '<input type="checkbox" disabled="">',
                mode: 'gfm',
              ),
            ),
          ),
        );
      },
    );

    test(
      'never strips dir="rtl" vs dir="ltr" or non-chrome rel, aria-*, and tabindex attributes',
      () {
        // Mutation: strip dir, rel, aria-*, or tabindex unconditionally on all elements.
        final String rtl = normalizeGithubHtmlForComparison(
          '<p dir="rtl">x</p>',
          mode: 'markdown',
        );
        final String ltr = normalizeGithubHtmlForComparison(
          '<p dir="ltr">x</p>',
          mode: 'markdown',
        );
        final String autoDir = normalizeGithubHtmlForComparison(
          '<p dir="auto">x</p>',
          mode: 'markdown',
        );
        expect(rtl, '<p dir="rtl">x</p>');
        expect(ltr, '<p dir="ltr">x</p>');
        expect(rtl, isNot(equals(ltr)));
        expect(autoDir, '<p>x</p>');

        expect(
          normalizeGithubHtmlForComparison(
            '<a href="https://example.com" rel="me">x</a>',
            mode: 'markdown',
          ),
          '<a href="https://example.com" rel="me">x</a>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<a href="https://example.com" rel="nofollow">x</a>',
            mode: 'markdown',
          ),
          '<a href="https://example.com">x</a>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<div aria-label="Custom" aria-describedby="desc-1" tabindex="-1">x</div>',
            mode: 'markdown',
          ),
          '<div aria-describedby="desc-1" aria-label="Custom" tabindex="-1">x</div>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<pre tabindex="0"><code>ok\n</code></pre>',
            mode: 'markdown',
          ),
          '<pre><code>ok\n</code></pre>',
        );
      },
    );

    test(
      'strips dir="auto" exactly as written and only on the tags GitHub marks auto, so a mark on any other element fails the comparison',
      () {
        // Mutations: keep `_autoDirChromeTags`; keep the `trim()` of the
        // `dir` value.
        for (final String tag in githubAutoDirectionTags) {
          expect(
            normalizeGithubHtmlForComparison(
              '<$tag dir="auto">x</$tag>',
              mode: 'file',
            ),
            '<$tag>x</$tag>',
            reason: tag,
          );
        }
        for (final String tag in <String>[
          'li',
          'blockquote',
          'details',
          'summary',
          'table',
          'section',
          'pre',
        ]) {
          expect(
            normalizeGithubHtmlForComparison(
              '<$tag dir="auto">x</$tag>',
              mode: 'file',
            ),
            '<$tag dir="auto">x</$tag>',
            reason: tag,
          );
        }
        expect(
          normalizeGithubHtmlForComparison(
            '<p dir=" auto">x</p>',
            mode: 'file',
          ),
          '<p dir=" auto">x</p>',
        );
        expect(
          normalizeGithubHtmlForComparison('<p dir="AUTO">x</p>', mode: 'file'),
          '<p dir="AUTO">x</p>',
        );

        // A recorded fixture with a mark injected on a list item differs
        // from the engine's output for the same input.
        final GithubCorpusFixture blocks =
            loadGithubCorpusManifest(manifestPath).fixtures.singleWhere(
              (GithubCorpusFixture f) => f.id == 'rtl-dir-blocks',
            );
        final String recorded = File(
          '$repoRoot/${blocks.expectedPath}',
        ).readAsStringSync();
        final String engine = normalizeGithubHtmlForComparison(
          const MarkdownEngine().renderToHtml(
            File('$repoRoot/${blocks.inputPath}').readAsStringSync(),
            options: defaultOptionsForGithubFixture(blocks),
          ),
          mode: 'file',
        );
        expect(
          normalizeGithubHtmlForComparison(recorded, mode: 'file'),
          engine,
        );
        expect(recorded, contains('<li>one</li>'));
        for (final String injected in <String>[
          '<li dir="auto">one</li>',
          '<li dir=" auto">one</li>',
        ]) {
          final String normalized = normalizeGithubHtmlForComparison(
            recorded.replaceFirst('<li>one</li>', injected),
            mode: 'file',
          );
          expect(normalized, contains(injected), reason: injected);
          expect(normalized, isNot(engine), reason: injected);
        }
      },
    );

    test(
      'preserves duplicate attributes as mismatches and keeps self-closing slash on non-void tags',
      () {
        // Mutation: store parsed attributes in a last-wins Map or drop / on non-void <div />.
        final String dupHref = normalizeGithubHtmlForComparison(
          '<a href="https://evil.example" href="https://safe.example">x</a>',
          mode: 'markdown',
        );
        final String singleHref = normalizeGithubHtmlForComparison(
          '<a href="https://safe.example">x</a>',
          mode: 'markdown',
        );
        expect(
          dupHref,
          '<a href="https://evil.example" href="https://safe.example">x</a>',
        );
        expect(dupHref, isNot(equals(singleHref)));

        final String selfClosingDiv = normalizeGithubHtmlForComparison(
          '<div />x',
          mode: 'markdown',
        );
        final String openDiv = normalizeGithubHtmlForComparison(
          '<div>x',
          mode: 'markdown',
        );
        expect(selfClosingDiv, '<div />x');
        expect(openDiv, '<div>x');
        expect(selfClosingDiv, isNot(equals(openDiv)));
      },
    );

    test(
      '[difference: export-page-chrome] Rule 8 (stripFileViewPageWrapper) strips outer file-view div/article wrapper and keeps author articles',
      () {
        // Mutation: remove stripFileViewPageWrapper (positive red), match any <div><article> wrapper (negative red), or delete the <article> depth loop (closed-wrapper-then-author-article depth == 0 and unclosed-inner-article depth != 1 negatives red).
        const String fileViewWrapped =
            '<div id="file" class="md" data-path="docs/readme.md">'
            '<article class="markdown-body entry-content container-lg" itemprop="text">'
            '<p dir="auto">Hello world.</p>'
            '</article></div>';
        final String engineParagraph = const MarkdownEngine().renderToHtml(
          'Hello world.\n',
          options: const MarkdownOptions.github(),
        );
        expect(
          normalizeGithubHtmlForComparison(fileViewWrapped, mode: 'markdown'),
          normalizeGithubHtmlForComparison(engineParagraph, mode: 'markdown'),
        );

        const String fileViewBareBodyClass =
            '<div id="file" class="md" data-path="docs/readme.md">'
            '<article class="markdown-body" itemprop="text">'
            '<p dir="auto">Hello world.</p>'
            '</article></div>';
        expect(
          normalizeGithubHtmlForComparison(
            fileViewBareBodyClass,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(engineParagraph, mode: 'markdown'),
        );

        const String authorDivArticle =
            '<div><article><p>Author article body.</p></article></div>';
        expect(
          normalizeGithubHtmlForComparison(authorDivArticle, mode: 'markdown'),
          authorDivArticle,
        );

        const String wrappedWithAuthorArticle =
            '<div id="file" class="md" data-path="docs/guide.md">'
            '<article class="markdown-body entry-content container-lg" itemprop="text">'
            '<p dir="auto">Intro.</p>\n'
            '<article><p dir="auto">Embedded article.</p></article>'
            '</article></div>';
        expect(
          normalizeGithubHtmlForComparison(
            wrappedWithAuthorArticle,
            mode: 'markdown',
          ),
          '<p>Intro.</p>\n<article><p>Embedded article.</p></article>',
        );

        const String closedWrapperThenAuthorArticle =
            '<div id="file" class="md" data-path="docs/readme.md">'
            '<article class="markdown-body" itemprop="text">'
            '<p>First.</p>'
            '</article></div>\n'
            '<div><article><p>Second.</p></article></div>';
        expect(
          normalizeGithubHtmlForComparison(
            closedWrapperThenAuthorArticle,
            mode: 'markdown',
          ),
          '<div class="md" data-path="docs/readme.md" id="file">'
          '<article class="markdown-body" itemprop="text">'
          '<p>First.</p>'
          '</article></div>\n'
          '<div><article><p>Second.</p></article></div>',
        );

        const String wrappedWithUnclosedArticle =
            '<div id="file" class="md" data-path="docs/readme.md">'
            '<article class="markdown-body" itemprop="text">'
            '<article><p>Unclosed inner article.</p>'
            '</article></div>';
        expect(
          normalizeGithubHtmlForComparison(
            wrappedWithUnclosedArticle,
            mode: 'markdown',
          ),
          '<div class="md" data-path="docs/readme.md" id="file">'
          '<article class="markdown-body" itemprop="text">'
          '<article><p>Unclosed inner article.</p>'
          '</article></div>',
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 9 (stripAccessibilityTableChrome) unwraps <markdown-accessiblity-table> and strips role="table" while keeping other roles',
      () {
        // Mutation: remove stripAccessibilityTableChrome (positive red), strip every role attribute on <table> (negative red), or scan raw <table> attributes with a regex so role='table' inside a quoted attribute value is stripped (quoted-substring negative red).
        const String ghWrappedTable =
            '<markdown-accessiblity-table><table role="table">\n'
            '<thead>\n<tr>\n<th>a</th>\n<th>b</th>\n</tr>\n</thead>\n'
            '<tbody>\n<tr>\n<td>1</td>\n<td>2</td>\n</tr>\n</tbody>\n'
            '</table></markdown-accessiblity-table>';
        final String engineTable = const MarkdownEngine().renderToHtml(
          '| a | b |\n| --- | --- |\n| 1 | 2 |\n',
          options: const MarkdownOptions.github(),
        );
        expect(
          normalizeGithubHtmlForComparison(ghWrappedTable, mode: 'gfm'),
          normalizeGithubHtmlForComparison(engineTable, mode: 'gfm'),
        );

        const String singleQuotedRoleTable =
            "<table role='table'><tbody><tr><td>cell</td></tr></tbody></table>";
        expect(
          normalizeGithubHtmlForComparison(singleQuotedRoleTable, mode: 'gfm'),
          '<table><tbody><tr><td>cell</td></tr></tbody></table>',
        );

        expect(
          normalizeGithubHtmlForComparison(
            "<table data-flag title='say \"hi\"' role='table'></table>",
            mode: 'gfm',
          ),
          normalizeGithubHtmlForComparison(
            "<table data-flag title='say \"hi\"'></table>",
            mode: 'gfm',
          ),
        );

        const String quotedRoleInTableTitle =
            '<table title="a role=\'table\' b">';
        expect(
          normalizeGithubHtmlForComparison(quotedRoleInTableTitle, mode: 'gfm'),
          '<table title="a role=\'table\' b">',
        );

        const String ghFosteredCaptionTable =
            '<markdown-accessiblity-table>'
            'Cap<table><tbody><tr><td>cell</td></tr></tbody></table>'
            '</markdown-accessiblity-table>';
        const String unwrappedFosteredCaptionTable =
            'Cap<table><tbody><tr><td>cell</td></tr></tbody></table>';
        expect(
          normalizeGithubHtmlForComparison(
            ghFosteredCaptionTable,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(
            unwrappedFosteredCaptionTable,
            mode: 'markdown',
          ),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghFosteredCaptionTable,
            mode: 'markdown',
          ),
          unwrappedFosteredCaptionTable,
        );

        const String authorGridTable =
            '<table role="grid"><tbody><tr><td>cell</td></tr></tbody></table>';
        expect(
          normalizeGithubHtmlForComparison(authorGridTable, mode: 'gfm'),
          authorGridTable,
        );

        const String preWithTableWrapper =
            '<pre><code><markdown-accessiblity-table><table role="table"></table></markdown-accessiblity-table>\n</code></pre>';
        expect(
          normalizeGithubHtmlForComparison(preWithTableWrapper, mode: 'gfm'),
          preWithTableWrapper,
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 10 (stripMermaidEnrichmentChrome) writes a file-view Mermaid enrichment section as the fence the engine writes and keeps every other section',
      () {
        // Mutation: remove the call from normalizeGithubHtmlForComparison (file-view case red), match only a bare <pre> body (inner <code> case red), drop the final newline step (final-newline case red), key on any <section> (author-section case red), or find data-type="mermaid" by a substring search of the start tag (aria-label case red).
        const String sectionHead =
            '<section class="js-render-needs-enrichment render-needs-enrichment position-relative" data-identity="1c4931db-79d8-425e-8a14-0eb64dfabc32" data-host="https://viewscreen.githubusercontent.com" data-src="https://viewscreen.githubusercontent.com/markdown/mermaid?docs_host=https%3A%2F%2Fdocs.github.com" data-type="mermaid" aria-label="mermaid rendered output container">\n'
            '  <div class="js-render-enrichment-target" data-json="{&quot;data&quot;:&quot;graph LR\\n  A --&gt; B\\n&quot;}" data-plain="graph LR\n'
            '  A --&gt; B\n'
            '" dir="auto">\n'
            '    <div class="render-plaintext-hidden" dir="auto">\n'
            '      ';
        const String sectionTail =
            '\n'
            '    </div>\n'
            '  </div>\n'
            '  <span class="js-render-enrichment-loader d-flex flex-justify-center flex-items-center width-full" style="min-height:100px" role="presentation">\n'
            '    <span data-view-component="true">\n'
            '  <svg style="box-sizing: content-box; color: var(--color-icon-primary);" width="16" height="16" viewBox="0 0 16 16" fill="none" aria-hidden="true" data-view-component="true" class="octospinner mx-auto tmp-mx-auto anim-rotate">\n'
            '    <circle cx="8" cy="8" r="7" stroke="currentColor" stroke-opacity="0.25" stroke-width="2" vector-effect="non-scaling-stroke" fill="none"></circle>\n'
            '    <path d="M15 8a7.002 7.002 0 00-7-7" stroke="currentColor" stroke-width="2" stroke-linecap="round" vector-effect="non-scaling-stroke"></path>\n'
            '</svg>    <span class="sr-only">Loading</span>\n'
            '</span>\n'
            '  </span>\n'
            '</section>';
        const String fileViewSection =
            '$sectionHead'
            '<pre lang="mermaid" aria-label="Raw mermaid code">graph LR\n'
            '  A --&gt; B\n'
            '</pre>'
            '$sectionTail';
        const String fence =
            '<pre><code class="language-mermaid">graph LR\n  A --&gt; B\n</code></pre>';

        // The file view, the comment view and the engine reach one form.
        const String commentFence =
            '<div class="highlight highlight-source-mermaid"><pre class="notranslate"><span class="pl-k">graph</span> <span class="pl-c1">LR</span>\n'
            '  <span class="pl-ent">A</span> <span class="pl-k">--&gt;</span> <span class="pl-ent">B</span></pre></div>';
        final String engineFence = const MarkdownEngine().renderToHtml(
          '```mermaid\ngraph LR\n  A --> B\n```\n',
          options: const MarkdownOptions.github(),
        );
        final String fileView = normalizeGithubHtmlForComparison(
          fileViewSection,
          mode: 'file',
        );
        expect(fileView, fence);
        expect(
          normalizeGithubHtmlForComparison(commentFence, mode: 'gfm'),
          fileView,
        );
        expect(
          normalizeGithubHtmlForComparison(engineFence, mode: 'file'),
          fileView,
        );

        // An inner <code> around the hidden source is optional.
        const String codeWrappedSection =
            '$sectionHead'
            '<pre lang="mermaid" aria-label="Raw mermaid code"><code>graph LR\n'
            '  A --&gt; B\n'
            '</code></pre>'
            '$sectionTail';
        expect(
          normalizeGithubHtmlForComparison(codeWrappedSection, mode: 'file'),
          fence,
        );

        // A hidden source without a final newline takes one.
        const String noFinalNewlineSection =
            '$sectionHead'
            '<pre lang="mermaid" aria-label="Raw mermaid code">graph LR\n'
            '  A --&gt; B</pre>'
            '$sectionTail';
        expect(stripMermaidEnrichmentChrome(noFinalNewlineSection), fence);

        // A section inside an alert or a list item is written in place.
        expect(
          stripMermaidEnrichmentChrome(
            '<div class="markdown-alert markdown-alert-note">\n'
            '<p class="markdown-alert-title">Note</p>\n'
            '$fileViewSection\n'
            '</div>',
          ),
          '<div class="markdown-alert markdown-alert-note">\n'
          '<p class="markdown-alert-title">Note</p>\n'
          '$fence\n'
          '</div>',
        );
        expect(
          stripMermaidEnrichmentChrome(
            '<ul>\n<li>Before\n$fileViewSection\nafter</li>\n</ul>',
          ),
          '<ul>\n<li>Before\n$fence\nafter</li>\n</ul>',
        );

        // Every other section is returned byte for byte: another enrichment
        // type, author sections (one holding a raw Mermaid pre), a section
        // whose attribute value holds the key's text, and a Mermaid section
        // with no hidden source.
        const List<String> keptSections = <String>[
          '<section class="js-render-needs-enrichment render-needs-enrichment position-relative" data-type="geojson" aria-label="geojson rendered output container">\n'
              '  <div class="render-plaintext-hidden" dir="auto">\n'
              '    <pre lang="geojson" aria-label="Raw geojson code">{"type":"Point","coordinates":[0,0]}\n</pre>\n'
              '  </div>\n'
              '</section>',
          '<section><p>x</p></section>',
          '<section>\n<pre lang="mermaid">graph LR\n  A --&gt; B\n</pre>\n</section>',
          "<section aria-label='data-type=\"mermaid\"'>\n"
              '<pre lang="mermaid">graph LR\n  A --&gt; B\n</pre>\n</section>',
          '<section data-type="mermaid" aria-label="mermaid rendered output container">\n'
              '  <span class="js-render-enrichment-loader">Loading</span>\n'
              '</section>',
        ];
        for (final String kept in keptSections) {
          expect(stripMermaidEnrichmentChrome(kept), kept);
        }
      },
    );

    test(
      '[difference: export-page-chrome] Rule 11 (stripPreParagraphAutoDirection) writes a file-view <p dir="auto"> inside <pre> as <p> and keeps every other dir',
      () {
        // Mutation: remove the call from normalizeGithubHtmlForComparison
        // (the file-view case red), or apply the rule outside <pre> (the
        // paragraph-outside case red).
        const String inside = '<pre><p dir="auto">line</p></pre><p></p>';
        expect(
          stripPreParagraphAutoDirection(inside),
          '<pre><p>line</p></pre><p></p>',
        );
        expect(
          normalizeGithubHtmlForComparison(inside, mode: 'file'),
          '<pre><p>line</p></pre><p></p>',
        );
        const String outside = '<div><p dir="auto">line</p></div>';
        expect(stripPreParagraphAutoDirection(outside), outside);
        const String otherInside = '<pre><span dir="auto">x</span></pre>';
        expect(stripPreParagraphAutoDirection(otherInside), otherInside);
        expect(
          normalizeGithubHtmlForComparison(otherInside, mode: 'file'),
          contains('<span dir="auto">'),
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 12 (stripBareTaggedFenceChrome) writes a bare <pre lang> holding one <code> as the fence rule 4 writes and keeps every other pre',
      () {
        // Mutations: remove the call from normalizeGithubHtmlForComparison
        // (the comment and footnote fences red); drop the attribute check
        // (the id, class and lang-free negatives red); drop the nested pre or
        // code check (the two-code negative red); accept more than one `lang`
        // (the two-lang negative red).
        const String commentFence =
            '<pre lang="text" class="notranslate">'
            '<code class="notranslate">quoted code\n</code></pre>';
        const String footnoteFence =
            '<pre lang="text"><code>footnote code\n</code></pre>';
        final String engineFence = const MarkdownEngine().renderToHtml(
          '```text\nquoted code\n```\n',
          options: const MarkdownOptions.github(),
        );
        expect(
          normalizeGithubHtmlForComparison(commentFence, mode: 'gfm'),
          normalizeGithubHtmlForComparison(engineFence, mode: 'gfm'),
        );
        expect(
          normalizeGithubHtmlForComparison(footnoteFence, mode: 'file'),
          '<pre><code class="language-text">footnote code\n</code></pre>',
        );
        // The same fence inside the clipboard wrapper: rule 4 gives the form
        // rule 12 gives outside it.
        const String wrappedFence =
            '<div class="snippet-clipboard-content notranslate position-relative overflow-auto" '
            'data-snippet-clipboard-copy-content="footnote code">'
            '<pre lang="text" class="notranslate"><code>footnote code\n</code></pre>'
            '</div>';
        expect(
          normalizeGithubHtmlForComparison(wrappedFence, mode: 'file'),
          normalizeGithubHtmlForComparison(footnoteFence, mode: 'file'),
        );
        for (final String kept in <String>[
          '<pre lang="x" id="a"><code>t\n</code></pre>',
          '<pre lang="x" class="wide"><code>t\n</code></pre>',
          '<pre lang="x"><code class="language-y">t\n</code></pre>',
          '<pre lang=""><code>t\n</code></pre>',
          '<pre><code>t\n</code></pre>',
          '<pre lang="mermaid">graph LR\n</pre>',
          '<pre lang="x"><code>a</code><code>b\n</code></pre>',
          '<pre lang="x" lang="y"><code>t\n</code></pre>',
        ]) {
          expect(stripBareTaggedFenceChrome(kept), kept, reason: kept);
        }
      },
    );

    test(
      '[difference: export-page-chrome] Rule 13 (decodePreTextQuotes) compares a quote and &quot; inside <pre> as equal and keeps attribute values',
      () {
        // Mutations: remove the call from normalizeGithubHtmlForComparison
        // (the fence and diagram cases red); decode the whole element (the
        // attribute case red).
        const String github =
            '<pre><code class="language-json">{"ok": true}\n</code></pre>';
        final String engine = const MarkdownEngine().renderToHtml(
          '```json\n{"ok": true}\n```\n',
          options: const MarkdownOptions.github(),
        );
        expect(engine, contains('&quot;ok&quot;'));
        expect(
          normalizeGithubHtmlForComparison(engine, mode: 'file'),
          normalizeGithubHtmlForComparison(github, mode: 'file'),
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<pre><code class="language-mermaid">pie\n  &quot;A&quot; : 60\n</code></pre>',
            mode: 'file',
          ),
          '<pre><code class="language-mermaid">pie\n  "A" : 60\n</code></pre>',
        );
        expect(
          decodePreTextQuotes('<pre title="&quot;"><code>&quot;</code></pre>'),
          '<pre title="&quot;"><code>"</code></pre>',
        );
        expect(
          decodePreTextQuotes('<p title="&quot;">&quot;</p>'),
          '<p title="&quot;">&quot;</p>',
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 14 (stripFootnoteRefCellLineFeed) drops the line feed after a footnote reference that ends a cell and keeps every other',
      () {
        // Mutations: remove the call from normalizeGithubHtmlForComparison
        // (the recorded cell red); run it after rule 6 (the reference has no
        // data-footnote-ref left and the cell red); match any `</sup>` (the
        // plain superscript case red).
        const String hex = 'e303d03161b12628c884a858b9287797';
        const String github =
            '<table>\n<tbody>\n<tr>\n'
            '<td>note<sup><a href="#user-content-fn-cell-$hex" '
            'id="user-content-fnref-cell-$hex" data-footnote-ref="" '
            'aria-describedby="footnote-label">1</a></sup>\n</td>\n'
            '</tr>\n</tbody>\n</table>';
        const String engine =
            '<table>\n<tbody>\n<tr>\n'
            '<td>note<sup><a href="#fn-cell" id="fnref-cell">1</a></sup></td>\n'
            '</tr>\n</tbody>\n</table>';
        expect(
          normalizeGithubHtmlForComparison(github, mode: 'file'),
          normalizeGithubHtmlForComparison(engine, mode: 'file'),
        );
        for (final String kept in <String>[
          '<td>x<sup>2</sup>\n</td>',
          '<td>x<sup><a href="#n" data-footnote-ref="">1</a></sup> \n</td>',
          '<p>x<sup><a href="#n" data-footnote-ref="">1</a></sup>\n</p>',
        ]) {
          expect(stripFootnoteRefCellLineFeed(kept), kept, reason: kept);
        }
      },
    );

    test(
      '[difference: export-page-chrome] Rule 4 (stripHighlightCodeFenceChrome) unwraps snippet-clipboard-content plain fences and keeps a wrapper div without both clipboard marks',
      () {
        // Mutation: remove the clipboard-fence step, drop class="language-..." for every fence, append a trailing newline to the clipboard wrapper's code, or delete the snippet-clipboard-content / data-snippet-clipboard-copy-content guard (wrapped-div negatives red: the div goes).
        const String ghTaggedPlainFence =
            '<div class="snippet-clipboard-content notranslate position-relative overflow-auto" '
            'data-snippet-clipboard-copy-content="final int x = 1;">'
            '<pre lang="dart" class="notranslate"><code>final int x = 1;\n</code></pre>'
            '</div>';
        // A raw-HTML `<pre><code>` with no trailing newline, as the file view
        // wraps it: the code keeps its text as written.
        const String ghRawPreCodeWithoutTrailingNewline =
            '<div class="snippet-clipboard-content notranslate position-relative overflow-auto" '
            'data-snippet-clipboard-copy-content="void main() {}">'
            '<pre class="notranslate"><code>void main() {}</code></pre>'
            '</div>';
        final String engineTaggedFence = const MarkdownEngine().renderToHtml(
          '```dart\nfinal int x = 1;\n```\n',
          options: const MarkdownOptions.github(),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghTaggedPlainFence,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(engineTaggedFence, mode: 'markdown'),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghRawPreCodeWithoutTrailingNewline,
            mode: 'markdown',
          ),
          '<pre><code>void main() {}</code></pre>',
        );

        const String ghUntaggedPlainFence =
            '<div class="snippet-clipboard-content notranslate position-relative overflow-auto" '
            'data-snippet-clipboard-copy-content="plain line">'
            '<pre class="notranslate"><code>plain line\n</code></pre>'
            '</div>';
        final String engineUntaggedFence = const MarkdownEngine().renderToHtml(
          '```\nplain line\n```\n',
          options: const MarkdownOptions.github(),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghUntaggedPlainFence,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(
            engineUntaggedFence,
            mode: 'markdown',
          ),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghUntaggedPlainFence,
            mode: 'markdown',
          ),
          '<pre><code>plain line\n</code></pre>',
        );

        // A div without both clipboard marks stays; the `pre` inside it is
        // rule 12's.
        const String plainDivPreWithLang =
            '<div><pre lang="x"><code>raw line\n</code></pre></div>';
        expect(
          normalizeGithubHtmlForComparison(
            plainDivPreWithLang,
            mode: 'markdown',
          ),
          '<div><pre><code class="language-x">raw line\n</code></pre></div>',
        );

        const String classOnlyDivPreWithLang =
            '<div class="snippet-clipboard-content">'
            '<pre lang="x"><code>raw line\n</code></pre></div>';
        expect(
          normalizeGithubHtmlForComparison(
            classOnlyDivPreWithLang,
            mode: 'markdown',
          ),
          '<div class="snippet-clipboard-content">'
          '<pre><code class="language-x">raw line\n</code></pre></div>',
        );

        const String copyAttrOnlyDivPreWithLang =
            '<div data-snippet-clipboard-copy-content="raw line">'
            '<pre lang="x"><code>raw line\n</code></pre></div>';
        expect(
          normalizeGithubHtmlForComparison(
            copyAttrOnlyDivPreWithLang,
            mode: 'markdown',
          ),
          '<div data-snippet-clipboard-copy-content="raw line">'
          '<pre><code class="language-x">raw line\n</code></pre></div>',
        );
      },
    );

    test(
      '[difference: export-footnote-ids] Rule 6 and 7b (footnote chrome) canonicalizes file-view prefixed hrefs and 32-hex suffixes on footnote elements only',
      () {
        // Mutation: strip user-content- and -[0-9a-f]{32} on every element (all three negatives red), strip the suffix greedily (repeat -2 red), strip -[0-9a-f]{32} without the user-content- prefix check (32-hex label red), remove isFootnoteBackrefLink || from the id condition (backref id red), or drop the # check in _canonicalizeFootnoteHref (non-fragment href red).
        const String hex = '1e89d7ac812d74fbcd235d955ba71b0d';
        const String ghFileViewFootnotes =
            '<p dir="auto">First<sup><a href="#user-content-fn-1-$hex" '
            'id="user-content-fnref-1-$hex" data-footnote-ref="" '
            'aria-describedby="footnote-label">1</a></sup> and repeat'
            '<sup><a href="#user-content-fn-1-$hex" '
            'id="user-content-fnref-1-2-$hex" data-footnote-ref="" '
            'aria-describedby="footnote-label">1</a></sup>.</p>\n'
            '<section data-footnotes="" class="footnotes">'
            '<h2 id="footnote-label" class="sr-only" dir="auto">Footnotes</h2>\n'
            '<ol dir="auto">\n'
            '<li id="user-content-fn-1-$hex">\n'
            '<p dir="auto">Note body. '
            '<a href="#user-content-fnref-1-$hex" data-footnote-backref="" '
            'aria-label="Back to reference 1" class="data-footnote-backref">↩</a> '
            '<a href="#user-content-fnref-1-2-$hex" data-footnote-backref="" '
            'aria-label="Back to reference 1-2" class="data-footnote-backref">'
            '↩<sup>2</sup></a></p>\n'
            '</li>\n'
            '</ol>\n'
            '</section>';
        final String engineFootnotes = const MarkdownEngine().renderToHtml(
          'First[^1] and repeat[^1].\n\n[^1]: Note body.\n',
          options: const MarkdownOptions.github(),
        );
        final String normalizedGh = normalizeGithubHtmlForComparison(
          ghFileViewFootnotes,
          mode: 'markdown',
        );
        final String normalizedEngine = normalizeGithubHtmlForComparison(
          engineFootnotes,
          mode: 'markdown',
        );
        expect(normalizedGh, normalizedEngine);
        expect(normalizedGh, contains('id="fnref-1-2"'));
        expect(normalizedGh, contains('href="#fnref-1-2"'));
        expect(normalizedGh, isNot(contains('aria-describedby')));
        expect(normalizedGh, isNot(contains('class="footnotes"')));
        expect(normalizedGh, isNot(contains('sr-only')));
        expect(normalizedGh, isNot(contains('data-footnote-backref')));

        const String digestHex = 'abcdef0123456789abcdef0123456789';
        const String ghHexLabelFootnote =
            '<p dir="auto">Hex label<sup><a '
            'href="#user-content-fn-note-$hex-$digestHex" '
            'id="user-content-fnref-note-$hex-$digestHex" '
            'data-footnote-ref="" aria-describedby="footnote-label">1</a></sup>.</p>\n'
            '<section data-footnotes="" class="footnotes">'
            '<h2 id="footnote-label" class="sr-only" dir="auto">Footnotes</h2>\n'
            '<ol dir="auto">\n'
            '<li id="user-content-fn-note-$hex-$digestHex">\n'
            '<p dir="auto">Hex note body. '
            '<a href="#user-content-fnref-note-$hex-$digestHex" '
            'data-footnote-backref="" aria-label="Back to reference 1" '
            'class="data-footnote-backref">↩</a></p>\n'
            '</li>\n'
            '</ol>\n'
            '</section>';
        final String engineHexLabelFootnote = const MarkdownEngine()
            .renderToHtml(
              'Hex label[^note-$hex].\n\n[^note-$hex]: Hex note body.\n',
              options: const MarkdownOptions.github(),
            );
        final String normalizedGhHexLabel = normalizeGithubHtmlForComparison(
          ghHexLabelFootnote,
          mode: 'markdown',
        );
        final String normalizedEngineHexLabel =
            normalizeGithubHtmlForComparison(
              engineHexLabelFootnote,
              mode: 'markdown',
            );
        expect(normalizedEngineHexLabel, normalizedGhHexLabel);
        expect(normalizedEngineHexLabel, contains('<li id="fn-note-$hex">'));
        expect(normalizedEngineHexLabel, contains('href="#fn-note-$hex"'));

        expect(
          normalizeGithubHtmlForComparison(
            '<a id="user-content-fnback-1-$hex" '
            'href="#user-content-fnref-1-$hex" data-footnote-backref="">↩</a>',
            mode: 'markdown',
          ),
          '<a href="#fnref-1" id="fnback-1">↩</a>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<a href="https://example.org/a-$hex" data-footnote-ref="">1</a>',
            mode: 'markdown',
          ),
          '<a href="https://example.org/a-$hex">1</a>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<a href="user-content-fn-1-$hex" data-footnote-ref="">1</a>',
            mode: 'markdown',
          ),
          '<a href="user-content-fn-1-$hex">1</a>',
        );

        expect(
          normalizeGithubHtmlForComparison(
            '<p><a id="user-content-fn-2"></a>Author anchor.</p>',
            mode: 'markdown',
          ),
          '<p><a id="user-content-fn-2"></a>Author anchor.</p>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<h2 id="user-content-digest-$hex">Digest</h2>',
            mode: 'markdown',
          ),
          '<h2 id="user-content-digest-$hex">Digest</h2>',
        );
        expect(
          normalizeGithubHtmlForComparison(
            '<p><a href="#user-content-section-$hex">Jump</a></p>',
            mode: 'markdown',
          ),
          '<p><a href="#user-content-section-$hex">Jump</a></p>',
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 1 (stripHeadingPermalinkChrome) removes file-view permalink <svg> octicon and keeps non-permalink <svg>',
      () {
        // Mutation: narrow stripHeadingPermalinkChrome to a <span> anchor body (positive red).
        const String fileViewHeading =
            '<div class="markdown-heading" dir="auto">'
            '<h1 class="heading-element" dir="auto">Overview</h1>'
            '<a id="user-content-overview" class="anchor" aria-label="Permalink: Overview" href="#overview">'
            '<svg data-component="Octicon" class="octicon octicon-link" viewBox="0 0 16 16" version="1.1" width="16" height="16" aria-hidden="true">'
            '<path d="m7.775 3.275 1.25-1.25"></path>'
            '</svg></a></div>';
        const String apiHeading =
            '<div class="markdown-heading">'
            '<h1 class="heading-element">Overview</h1>'
            '<a id="user-content-overview" class="anchor" aria-label="Permalink: Overview" href="#overview">'
            '<span aria-hidden="true" class="octicon octicon-link"></span>'
            '</a></div>';
        expect(
          normalizeGithubHtmlForComparison(fileViewHeading, mode: 'markdown'),
          normalizeGithubHtmlForComparison(apiHeading, mode: 'markdown'),
        );
        expect(
          normalizeGithubHtmlForComparison(fileViewHeading, mode: 'markdown'),
          '<h1 id="user-content-overview">Overview</h1>',
        );

        const String nonPermalinkSvg =
            '<p><svg class="octicon octicon-link" height="16" width="16">'
            '<path d="M0 0h16v16H0z"></path></svg>Icon</p>';
        expect(
          normalizeGithubHtmlForComparison(nonPermalinkSvg, mode: 'markdown'),
          nonPermalinkSvg,
        );
      },
    );

    test(
      '[difference: export-page-chrome] Rule 5 (stripCamoAndLightboxChrome) strips image fallback chrome on sized <img> only',
      () {
        // Mutation: strip image fallback style/class on every <img> regardless of width and height, scan raw <img> attributes with regexes (quoted-substring negatives red), return true from _isSizedImgFallbackStyleDecl (mixed author+fallback style red), or drop _applyOutsidePre around the image step (<pre> negative red).
        const String sizedWithCamoAndFallback =
            '<p dir="auto"><a target="_blank" rel="noopener noreferrer nofollow" '
            'href="https://camo.githubusercontent.com/abc/123">'
            '<img src="https://camo.githubusercontent.com/abc/123" '
            'width="120" height="80" align="right" alt="Diagram" '
            'data-canonical-src="https://example.org/diagram.png" '
            'style="max-width: 100%; height: auto; max-height: 80px;; '
            'aspect-ratio: 120 / 80; background-color: var(--bgColor-muted); '
            'border-radius: 6px" class="js-gh-image-fallback"></a></p>';
        const String sizedPlain =
            '<p><img src="https://example.org/diagram.png" '
            'width="120" height="80" align="right" alt="Diagram"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            sizedWithCamoAndFallback,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(sizedPlain, mode: 'markdown'),
        );

        const String localSizedFallback =
            '<p><img src="assets/box.png" width="200" height="40" alt="Box" '
            'style="aspect-ratio: 200 / 40; background-color: var(--bgColor-muted); '
            'border-radius: 6px" class="js-gh-image-fallback"></p>';
        const String localSizedPlain =
            '<p><img src="assets/box.png" width="200" height="40" alt="Box"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            localSizedFallback,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(localSizedPlain, mode: 'markdown'),
        );

        const String singleQuotedSizedFallback =
            '<p><img src="assets/box.png" width="200" height="40" alt="Box" '
            "class='js-gh-image-fallback' "
            "style='aspect-ratio: 200 / 40; background-color: var(--bgColor-muted); border-radius: 6px'>"
            '</p>';
        expect(
          normalizeGithubHtmlForComparison(
            singleQuotedSizedFallback,
            mode: 'markdown',
          ),
          '<p><img alt="Box" height="40" src="assets/box.png" width="200"></p>',
        );

        const String quotedStyleInAlt =
            '<img alt="a style=\'border-radius: 6px\' b" width="10" height="10">';
        expect(
          normalizeGithubHtmlForComparison(quotedStyleInAlt, mode: 'markdown'),
          '<img alt="a style=\'border-radius: 6px\' b" height="10" width="10">',
        );

        const String quotedDimensionsInAlt =
            '<img alt="a width=\'10\' height=\'10\' b" style="border-radius: 6px">';
        expect(
          normalizeGithubHtmlForComparison(
            quotedDimensionsInAlt,
            mode: 'markdown',
          ),
          '<img alt="a width=\'10\' height=\'10\' b" style="border-radius: 6px">',
        );

        const String sizedMixedAuthorAndFallbackStyle =
            '<p><img alt="Faded" height="100" src="assets/box.png" '
            'style="opacity: 0.5; aspect-ratio: 2 / 1; border-radius: 6px" '
            'width="200"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            sizedMixedAuthorAndFallbackStyle,
            mode: 'markdown',
          ),
          '<p><img alt="Faded" height="100" src="assets/box.png" style="opacity: 0.5" width="200"></p>',
        );

        const String preWithSizedFallbackImg =
            '<pre><code><img src="assets/box.png" width="200" height="40" '
            'class="js-gh-image-fallback" '
            'style="aspect-ratio: 200 / 40; background-color: var(--bgColor-muted); border-radius: 6px">\n'
            '</code></pre>';
        expect(
          normalizeGithubHtmlForComparison(
            preWithSizedFallbackImg,
            mode: 'markdown',
          ),
          preWithSizedFallbackImg,
        );

        const String sizedWithExtraClass =
            '<p><img alt="Box" class="custom-thumb js-gh-image-fallback" '
            'height="40" src="assets/box.png" width="200"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            sizedWithExtraClass,
            mode: 'markdown',
          ),
          '<p><img alt="Box" class="custom-thumb" height="40" src="assets/box.png" width="200"></p>',
        );

        const String unsizedWithAuthorStyle =
            '<p><img alt="Banner" src="https://example.org/banner.png" '
            'style="aspect-ratio: 16 / 9; border-radius: 6px"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            unsizedWithAuthorStyle,
            mode: 'markdown',
          ),
          unsizedWithAuthorStyle,
        );

        const String dataSizedWithStyle =
            '<p><img alt="Data" class="js-gh-image-fallback" data-height="40" '
            'data-width="200" src="https://example.org/data.png" '
            'style="border-radius: 6px"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            dataSizedWithStyle,
            mode: 'markdown',
          ),
          dataSizedWithStyle,
        );

        const String sizedWithDataClassAndStyle =
            '<p><img alt="Box" data-class="js-gh-image-fallback" '
            'data-style="border-radius: 6px" height="40" src="assets/box.png" '
            'width="200"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            sizedWithDataClassAndStyle,
            mode: 'markdown',
          ),
          sizedWithDataClassAndStyle,
        );

        const String widthOnlyWithStyle =
            '<p><img alt="Half" src="https://example.org/half.png" '
            'style="border-radius: 6px" width="120"></p>';
        expect(
          normalizeGithubHtmlForComparison(
            widthOnlyWithStyle,
            mode: 'markdown',
          ),
          widthOnlyWithStyle,
        );
      },
    );

    test(
      'Rule 3 (stripMathRendererChrome) unwraps attribute-free <p> around sole display math-renderer only',
      () {
        // Mutation: unwrap a <p> with attributes (align="center" negative red), treat any dir value as attribute-free (dir="rtl" negative red), require dir="auto" on <p> (bare <p> positive red), drop dm.start != 0 or unwrap regardless of surrounding content (leading/trailing text negatives red), make displayMathRenderer greedy (two-display-math negative red), or drop _applyOutsidePre in the paragraph step (<pre> negative red).
        const String ghParagraphDisplayMath =
            '<p dir="auto"><math-renderer class="js-display-math" '
            'style="display: block" data-run-id="a1501992">\$\$x\$\$</math-renderer></p>';
        final String engineDisplayMath = const MarkdownEngine().renderToHtml(
          '\$\$\nx\n\$\$\n',
          options: const MarkdownOptions.github(),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghParagraphDisplayMath,
            mode: 'markdown',
          ),
          normalizeGithubHtmlForComparison(engineDisplayMath, mode: 'markdown'),
        );
        expect(
          normalizeGithubHtmlForComparison(
            ghParagraphDisplayMath,
            mode: 'markdown',
          ),
          '<div class="math math-display">\$\$\nx\n\$\$</div>',
        );

        const String bareParagraphDisplayMath =
            '<p><math-renderer class="js-display-math">\$\$x\$\$</math-renderer></p>';
        expect(
          normalizeGithubHtmlForComparison(
            bareParagraphDisplayMath,
            mode: 'gfm',
          ),
          '<div class="math math-display">\$\$\nx\n\$\$</div>',
        );

        const String alignedParagraphDisplayMath =
            '<p align="center" dir="auto">'
            '<math-renderer class="js-display-math">\$\$x\$\$</math-renderer>'
            '</p>';
        expect(
          normalizeGithubHtmlForComparison(
            alignedParagraphDisplayMath,
            mode: 'markdown',
          ),
          '<p align="center"><div class="math math-display">\$\$\nx\n\$\$</div></p>',
        );

        const String rtlParagraphDisplayMath =
            '<p dir="rtl"><math-renderer class="js-display-math">\$\$x\$\$</math-renderer></p>';
        expect(
          normalizeGithubHtmlForComparison(
            rtlParagraphDisplayMath,
            mode: 'markdown',
          ),
          '<p dir="rtl"><div class="math math-display">\$\$\nx\n\$\$</div></p>',
        );

        const String inlineMathParagraph =
            '<p>a <math-renderer class="js-inline-math">\$x\$</math-renderer> b</p>';
        expect(
          normalizeGithubHtmlForComparison(inlineMathParagraph, mode: 'gfm'),
          '<p>a <span class="math math-inline">\$x\$</span> b</p>',
        );

        const String leadingTextDisplayMathParagraph =
            '<p dir="auto">leading <math-renderer class="js-display-math">\$\$x\$\$</math-renderer></p>';
        expect(
          normalizeGithubHtmlForComparison(
            leadingTextDisplayMathParagraph,
            mode: 'markdown',
          ),
          '<p>leading <div class="math math-display">\$\$\nx\n\$\$</div></p>',
        );

        const String mixedDisplayMathParagraph =
            '<p dir="auto"><math-renderer class="js-display-math">\$\$x\$\$</math-renderer> trailing</p>';
        expect(
          normalizeGithubHtmlForComparison(
            mixedDisplayMathParagraph,
            mode: 'markdown',
          ),
          '<p><div class="math math-display">\$\$\nx\n\$\$</div> trailing</p>',
        );

        const String twoDisplayMathParagraph =
            '<p dir="auto"><math-renderer class="js-display-math">\$\$x\$\$</math-renderer> '
            '<math-renderer class="js-display-math">\$\$y\$\$</math-renderer></p>';
        expect(
          normalizeGithubHtmlForComparison(
            twoDisplayMathParagraph,
            mode: 'markdown',
          ),
          '<p><div class="math math-display">\$\$\nx\n\$\$</div> '
          '<div class="math math-display">\$\$\ny\n\$\$</div></p>',
        );

        const String preParagraphDisplayMath =
            '<pre><code><p><math-renderer class="js-display-math">\$\$x\$\$</math-renderer></p>\n</code></pre>';
        expect(
          normalizeGithubHtmlForComparison(
            preParagraphDisplayMath,
            mode: 'markdown',
          ),
          '<pre><code><p><div class="math math-display">\$\$\nx\n\$\$</div></p>\n</code></pre>',
        );
      },
    );
  });

  group('Stale capture detection, integrity checks, and recordedException', () {
    test(
      'captureGithubCorpus recaptures when inputSha256 or mode changes and preserves stale metadata if gh fails',
      () {
        // Mutation: skip gh whenever expectedFile.existsSync() and overwrite inputSha256.
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_stale_capture_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);

          // `api markdown` echoes its request body; the contents API reports
          // no blob, accepts the PUT and renders a fixed file view.
          final File fakeGh = File('${temp.path}/fake_gh.sh');
          fakeGh.writeAsStringSync(
            '#!/bin/sh\n'
            'for a; do\n'
            '  case "\$a" in\n'
            '    PUT) printf \'{"content":{"sha":"abc"}}\\n\'; exit 0 ;;\n'
            '    "Accept: application/vnd.github.html") '
            'printf "<p>file-view</p>\\n"; exit 0 ;;\n'
            '  esac\n'
            'done\n'
            'case "\$2" in\n'
            '  repos/*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;\n'
            'esac\n'
            'for last; do :; done\n'
            'printf "<p>recaptured:%s</p>\\n" "\$(cat "\$last")"\n',
          );
          Process.runSync('chmod', <String>['+x', fakeGh.path]);

          final File failGh = File('${temp.path}/fail_gh.sh');
          failGh.writeAsStringSync('#!/bin/sh\necho "offline" >&2\nexit 1\n');
          Process.runSync('chmod', <String>['+x', failGh.path]);

          final File inputFile = File('$inDir/sample.md');
          inputFile.writeAsStringSync('Original input\n');
          final String oldInputSha = sha256Hex(inputFile.readAsBytesSync());

          final File expectedFile = File('$outDir/sample.html');
          expectedFile.writeAsStringSync('<p>Original input</p>\n');
          final String oldExpectedSha = sha256Hex(
            expectedFile.readAsBytesSync(),
          );

          final GithubCorpusManifest initialManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Test',
            fixtures: <GithubCorpusFixture>[
              GithubCorpusFixture(
                id: 'sample',
                mode: 'gfm',
                authority: 'github',
                section: 'syntax',
                targetCard: 'engine-github-inline-rules',
                inputPath: 'corpus/github/inputs/sample.md',
                expectedPath: 'corpus/github/expected/sample.html',
                differenceIds: const <String>['d1'],
                description: 'Sample fixture.',
                capturedAt: '2026-11-28',
                capturedMode: 'gfm',
                inputSha256: oldInputSha,
                expectedSha256: oldExpectedSha,
              ),
            ],
          );
          final String tempManifestPath =
              '${temp.path}/corpus/github/manifest.json';
          final String tempRefPath = '${temp.path}/REFERENCE.md';
          saveGithubCorpusManifest(tempManifestPath, initialManifest);
          File(tempRefPath).writeAsStringSync(
            '# Reference\n\n${renderGithubReferenceSection(initialManifest)}\n',
          );

          // 1. Up-to-date fixture is skipped without calling gh.
          final GithubCorpusCaptureReport skipReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: failGh.path,
          );
          expect(skipReport.isOk, isTrue);
          expect(skipReport.skippedExisting, 1);
          expect(skipReport.capturedNow, 0);

          // 2. Edit input .md -> failed gh must fail and NOT overwrite old inputSha256!
          inputFile.writeAsStringSync('Updated input\n');
          final GithubCorpusCaptureReport failReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: failGh.path,
          );
          expect(failReport.isOk, isFalse);
          final GithubCorpusManifest afterFail = loadGithubCorpusManifest(
            tempManifestPath,
          );
          expect(afterFail.fixtures.single.inputSha256, oldInputSha);

          // Verify integrity check catches the stale input hash!
          final String refAfterFail = File(tempRefPath).readAsStringSync();
          final GithubCorpusIntegrityResult stale = verifyGithubCorpusIntegrity(
            manifestPath: tempManifestPath,
            referenceText: refAfterFail,
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(stale.isOk, isFalse);
          expect(
            stale.errors.any(
              (String e) => e.contains('Input SHA-256 mismatch'),
            ),
            isTrue,
          );

          // 3. Working gh recaptures the modified input and updates manifest + REFERENCE.md.
          final GithubCorpusCaptureReport okInputReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: fakeGh.path,
            captureDateOverride: '2026-11-29',
          );
          expect(okInputReport.isOk, isTrue);
          expect(okInputReport.capturedNow, 1);
          expect(expectedFile.readAsStringSync(), contains('Updated input'));

          // 4. Changing mode ("gfm" -> "file") triggers recapture even when input bytes match.
          final GithubCorpusManifest afterCap = loadGithubCorpusManifest(
            tempManifestPath,
          );
          saveGithubCorpusManifest(
            tempManifestPath,
            GithubCorpusManifest(
              schemaVersion: 1,
              description: 'Test',
              fixtures: <GithubCorpusFixture>[
                afterCap.fixtures.single.copyWith(mode: 'file'),
              ],
            ),
          );
          final _IntegrityResult modeErr = verifyGithubCorpusIntegrity(
            manifestPath: tempManifestPath,
            referenceText: File(tempRefPath).readAsStringSync(),
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(modeErr.isOk, isFalse);

          final GithubCorpusCaptureReport okModeReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: fakeGh.path,
            captureRepository: 'owner/captures',
            captureDateOverride: '2026-11-29',
          );
          expect(okModeReport.errors, isEmpty);
          expect(okModeReport.capturedNow, 1);
          expect(expectedFile.readAsStringSync(), '<p>file-view</p>\n');
          final _IntegrityResult afterModeOk = verifyGithubCorpusIntegrity(
            manifestPath: tempManifestPath,
            referenceText: File(tempRefPath).readAsStringSync(),
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(afterModeOk.isOk, isTrue);
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'file-view request builders build exact gh argument lists, PUT payloads, and repository fallback',
      () {
        // Mutations: drop the Accept: application/vnd.github.html header (red); omit sha on update (red); delete the slash trimming on folder (red); delete the empty-folder branch (red); fail to fall back on spaces-only flagValue, return spaces-only env instead of null, or return untrimmed flagValue (red).
        const String repo = 'example-owner/example-captures';
        const String folder = 'corpus';
        const String id = 'sample';

        expect(
          buildFileViewReadBlobArgs(
            repository: repo,
            folder: folder,
            fixtureId: id,
          ),
          <String>[
            'api',
            'repos/example-owner/example-captures/contents/corpus/sample.md',
          ],
        );
        expect(
          buildFileViewReadBlobArgs(
            repository: repo,
            folder: '/nested/dir/',
            fixtureId: id,
          ),
          <String>[
            'api',
            'repos/example-owner/example-captures/contents/nested/dir/sample.md',
          ],
        );
        expect(
          buildFileViewReadBlobArgs(
            repository: repo,
            folder: '',
            fixtureId: id,
          ),
          <String>[
            'api',
            'repos/example-owner/example-captures/contents/sample.md',
          ],
        );
        expect(
          buildFileViewPutBlobArgs(
            repository: repo,
            folder: folder,
            fixtureId: id,
            requestFilePath: '/tmp/sample.put.json',
          ),
          <String>[
            'api',
            '--method',
            'PUT',
            'repos/example-owner/example-captures/contents/corpus/sample.md',
            '--input',
            '/tmp/sample.put.json',
          ],
        );
        expect(
          buildFileViewRenderHtmlArgs(
            repository: repo,
            folder: folder,
            fixtureId: id,
          ),
          <String>[
            'api',
            'repos/example-owner/example-captures/contents/corpus/sample.md',
            '-H',
            'Accept: application/vnd.github.html',
            '-H',
            'X-GitHub-Api-Version: 2022-11-28',
          ],
        );

        final List<int> inputBytes = utf8.encode('# Sample\n\nBody.\n');
        expect(
          buildFileViewPutBlobBody(fixtureId: id, inputBytes: inputBytes),
          <String, Object?>{
            'message': 'capture sample',
            'content': base64Encode(inputBytes),
          },
        );
        expect(
          buildFileViewPutBlobBody(
            fixtureId: id,
            inputBytes: inputBytes,
            existingBlobSha: 'abc123def',
          ),
          <String, Object?>{
            'message': 'capture sample',
            'content': base64Encode(inputBytes),
            'sha': 'abc123def',
          },
        );
        expect(
          buildFileViewPutBlobBody(
            fixtureId: id,
            inputBytes: inputBytes,
            existingBlobSha: '',
          ),
          <String, Object?>{
            'message': 'capture sample',
            'content': base64Encode(inputBytes),
            'sha': '',
          },
        );

        expect(
          resolveCaptureRepository(
            flagValue: repo,
            environment: const <String, String>{
              captureRepositoryEnvVar: 'other-owner/other-captures',
            },
          ),
          repo,
        );
        expect(
          resolveCaptureRepository(
            flagValue: '  example-owner/example-captures  ',
            environment: const <String, String>{},
          ),
          repo,
        );
        expect(
          resolveCaptureRepository(
            flagValue: '   ',
            environment: const <String, String>{
              captureRepositoryEnvVar: 'other-owner/other-captures',
            },
          ),
          'other-owner/other-captures',
        );
        expect(
          resolveCaptureRepository(
            environment: const <String, String>{captureRepositoryEnvVar: repo},
          ),
          repo,
        );
        expect(
          resolveCaptureRepository(
            environment: const <String, String>{captureRepositoryEnvVar: '  '},
          ),
          isNull,
        );
        expect(
          resolveCaptureRepository(environment: const <String, String>{}),
          isNull,
        );
      },
    );

    test(
      'captureGithubCorpus captures file fixtures via contents API, passes sha on refresh, and errors without captureRepository',
      () {
        // Mutations: render before the PUT (log order red); capture a file fixture through api markdown (red: fake page never produced); treat every non-zero read as "no blob" (red: PUT is logged); match "not found" instead of "HTTP 404" (red on "Host not found"); pass defaultCaptureFolder instead of captureFolder (red).
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_file_view_capture_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);

          final File logFile = File('${temp.path}/gh_calls.log');
          final File putBodiesFile = File('${temp.path}/gh_put_bodies.log');
          final File blobStateFile = File('${temp.path}/blob_state.txt');
          final File fakeGh = File('${temp.path}/fake_gh.sh');
          fakeGh.writeAsStringSync(
            '#!/bin/sh\n'
            'set -eu\n'
            'LOG_FILE="${logFile.path}"\n'
            'PUT_BODIES="${putBodiesFile.path}"\n'
            'STATE_FILE="${blobStateFile.path}"\n'
            'first=1\n'
            'for a in "\$@"; do\n'
            '  if [ "\$first" -eq 1 ]; then\n'
            '    printf "%s" "\$a" >> "\$LOG_FILE"\n'
            '    first=0\n'
            '  else\n'
            '    printf "\\t%s" "\$a" >> "\$LOG_FILE"\n'
            '  fi\n'
            'done\n'
            'printf "\\n" >> "\$LOG_FILE"\n'
            'method="GET"\n'
            'accept=""\n'
            'input_file=""\n'
            'endpoint=""\n'
            'prev=""\n'
            'for arg in "\$@"; do\n'
            '  case "\$prev" in\n'
            '    --method) method="\$arg"; prev=""; continue ;;\n'
            '    -H)\n'
            '      case "\$arg" in\n'
            '        Accept:*) accept="\$arg" ;;\n'
            '      esac\n'
            '      prev=""; continue ;;\n'
            '    --input) input_file="\$arg"; prev=""; continue ;;\n'
            '  esac\n'
            '  case "\$arg" in\n'
            '    --method|-H|--input) prev="\$arg" ;;\n'
            '    api) ;;\n'
            '    *) if [ -z "\$endpoint" ]; then endpoint="\$arg"; fi ;;\n'
            '  esac\n'
            'done\n'
            'if [ "\$endpoint" = "markdown" ]; then\n'
            '  printf "<p>markdown-endpoint</p>\\n"\n'
            '  exit 0\n'
            'fi\n'
            'if [ "\$method" = "PUT" ]; then\n'
            '  printf "%s\\n" "\$(cat "\$input_file")" >> "\$PUT_BODIES"\n'
            '  printf "%s\\n" "\$(cat "\$input_file")" | '
            'sed -n \'s/.*"content":"\\([^"]*\\)".*/\\1/p\' | '
            'base64 -d > "\$STATE_FILE"\n'
            '  printf \'{"content":{"sha":"abc"}}\\n\'\n'
            '  exit 0\n'
            'fi\n'
            'if [ "\$accept" = "Accept: application/vnd.github.html" ]; then\n'
            '  if [ ! -f "\$STATE_FILE" ]; then\n'
            '    echo "gh: Not Found (HTTP 404)" >&2\n'
            '    exit 1\n'
            '  fi\n'
            '  printf "<p>file-view:%s</p>\\n" "\$(cat "\$STATE_FILE")"\n'
            '  exit 0\n'
            'fi\n'
            'if [ ! -f "\$STATE_FILE" ]; then\n'
            '  echo "gh: Not Found (HTTP 404)" >&2\n'
            '  exit 1\n'
            'fi\n'
            'printf \'{"sha":"abc"}\\n\'\n',
          );
          Process.runSync('chmod', <String>['+x', fakeGh.path]);

          final File readErrLogFile = File('${temp.path}/read_err_calls.log');
          final File readErrMsgFile = File('${temp.path}/read_err_msg.txt');
          final File non404ReadGh = File('${temp.path}/non_404_read_gh.sh')
            ..writeAsStringSync(
              '#!/bin/sh\n'
              'set -eu\n'
              'printf "%s\\n" "\$*" >> "${readErrLogFile.path}"\n'
              'for arg in "\$@"; do\n'
              '  if [ "\$arg" = "PUT" ]; then\n'
              '    printf \'{"content":{"sha":"abc"}}\\n\'\n'
              '    exit 0\n'
              '  fi\n'
              '  if [ "\$arg" = "Accept: application/vnd.github.html" ]; then\n'
              '    printf "<p>unexpected-render</p>\\n"\n'
              '    exit 0\n'
              '  fi\n'
              'done\n'
              'cat "${readErrMsgFile.path}" >&2\n'
              'exit 1\n',
            );
          Process.runSync('chmod', <String>['+x', non404ReadGh.path]);

          final File inputFile = File('$inDir/sample.md')
            ..writeAsStringSync('Hello file view\n');
          final File expectedFile = File('$outDir/sample.html');

          const GithubCorpusFixture initialFixture = GithubCorpusFixture(
            id: 'sample',
            mode: 'file',
            authority: 'github',
            section: 'syntax',
            targetCard: 'html-stream',
            inputPath: 'corpus/github/inputs/sample.md',
            expectedPath: 'corpus/github/expected/sample.html',
            differenceIds: <String>['d1'],
            description: 'Sample file-view fixture.',
          );
          const GithubCorpusManifest initialManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Test',
            fixtures: <GithubCorpusFixture>[initialFixture],
          );
          final String tempManifestPath =
              '${temp.path}/corpus/github/manifest.json';
          final String tempRefPath = '${temp.path}/REFERENCE.md';
          saveGithubCorpusManifest(tempManifestPath, initialManifest);
          File(tempRefPath).writeAsStringSync(
            '# Reference\n\n${renderGithubReferenceSection(initialManifest)}\n',
          );

          // 1. Missing captureRepository reports error naming --capture-repo (both normal and --dry-run) and leaves manifest unchanged.
          final GithubCorpusCaptureReport noRepoReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: fakeGh.path,
          );
          expect(noRepoReport.isOk, isFalse);
          expect(noRepoReport.capturedNow, 0);
          expect(noRepoReport.errors, hasLength(1));
          expect(noRepoReport.errors.single, contains('--capture-repo'));
          expect(noRepoReport.errors.single, contains(captureRepositoryEnvVar));
          expect(logFile.existsSync(), isFalse);
          expect(expectedFile.existsSync(), isFalse);
          expect(
            loadGithubCorpusManifest(tempManifestPath).fixtures.single.toJson(),
            initialFixture.toJson(),
          );

          final GithubCorpusCaptureReport dryNoRepoReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: fakeGh.path,
            dryRun: true,
          );
          expect(dryNoRepoReport.isOk, isFalse);
          expect(dryNoRepoReport.capturedNow, 0);
          expect(dryNoRepoReport.errors, hasLength(1));
          expect(dryNoRepoReport.errors.single, contains('--capture-repo'));

          // 2. Non-404 blob read failures report a blob-read error with no PUT call, even if PUT and render would succeed.
          for (final String stderrMsg in const <String>[
            'gh: HTTP 500 Internal Server Error',
            'gh: Host not found',
            'command not found',
            'config file does not exist',
          ]) {
            if (readErrLogFile.existsSync()) {
              readErrLogFile.deleteSync();
            }
            readErrMsgFile.writeAsStringSync('$stderrMsg\n');
            final GithubCorpusCaptureReport errReport = captureGithubCorpus(
              manifestPath: tempManifestPath,
              referencePath: tempRefPath,
              workspaceRoot: temp.path,
              ghExecutable: non404ReadGh.path,
              captureRepository: 'example-owner/example-captures',
              captureFolder: 'engine-corpus',
            );
            expect(errReport.isOk, isFalse, reason: stderrMsg);
            expect(errReport.capturedNow, 0, reason: stderrMsg);
            expect(errReport.errors, hasLength(1), reason: stderrMsg);
            expect(
              errReport.errors.single,
              contains('blob read'),
              reason: stderrMsg,
            );
            expect(
              errReport.errors.single,
              contains(stderrMsg),
              reason: stderrMsg,
            );
            expect(
              readErrLogFile.readAsLinesSync(),
              hasLength(1),
              reason: stderrMsg,
            );
            expect(expectedFile.existsSync(), isFalse, reason: stderrMsg);
          }

          // 3. First capture with custom captureFolder: HTTP 404 -> PUT without sha -> HTML render.
          const String expectedEndpoint =
              'repos/example-owner/example-captures/contents/engine-corpus/sample.md';
          final GithubCorpusCaptureReport firstReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: fakeGh.path,
            captureRepository: 'example-owner/example-captures',
            captureFolder: 'engine-corpus',
            captureDateOverride: '2026-12-12',
          );
          expect(
            firstReport.isOk,
            isTrue,
            reason: firstReport.errors.join('\n'),
          );
          expect(firstReport.capturedNow, 1);
          expect(
            expectedFile.readAsStringSync(),
            '<p>file-view:Hello file view</p>\n',
          );

          final GithubCorpusFixture afterFirst = loadGithubCorpusManifest(
            tempManifestPath,
          ).fixtures.single;
          expect(afterFirst.capturedMode, 'file');
          expect(afterFirst.capturedAt, '2026-12-12');
          expect(
            afterFirst.inputSha256,
            sha256Hex(inputFile.readAsBytesSync()),
          );
          expect(
            afterFirst.expectedSha256,
            sha256Hex(expectedFile.readAsBytesSync()),
          );

          final List<List<String>> firstCalls = logFile
              .readAsLinesSync()
              .map((String line) => line.split('\t'))
              .toList();
          expect(firstCalls, hasLength(3));
          expect(firstCalls[0], <String>['api', expectedEndpoint]);
          expect(firstCalls[1].sublist(0, 5), <String>[
            'api',
            '--method',
            'PUT',
            expectedEndpoint,
            '--input',
          ]);
          expect(firstCalls[1][5], endsWith('/sample.put.json'));
          expect(firstCalls[2], <String>[
            'api',
            expectedEndpoint,
            '-H',
            'Accept: application/vnd.github.html',
            '-H',
            'X-GitHub-Api-Version: 2022-11-28',
          ]);

          final List<String> putLinesAfterFirst = putBodiesFile
              .readAsLinesSync();
          expect(putLinesAfterFirst, hasLength(1));
          final Map<String, Object?> firstPutJson =
              jsonDecode(putLinesAfterFirst[0]) as Map<String, Object?>;
          expect(firstPutJson, <String, Object?>{
            'message': 'capture sample',
            'content': base64Encode(inputFile.readAsBytesSync()),
          });

          // 4. Second run with refreshAll: true reads {"sha":"abc"} and sends sha: abc on PUT.
          final GithubCorpusCaptureReport secondReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            referencePath: tempRefPath,
            workspaceRoot: temp.path,
            ghExecutable: fakeGh.path,
            captureRepository: 'example-owner/example-captures',
            captureFolder: 'engine-corpus',
            refreshAll: true,
            captureDateOverride: '2026-12-12',
          );
          expect(
            secondReport.isOk,
            isTrue,
            reason: secondReport.errors.join('\n'),
          );
          expect(secondReport.capturedNow, 1);

          final List<List<String>> allCalls = logFile
              .readAsLinesSync()
              .map((String line) => line.split('\t'))
              .toList();
          expect(allCalls, hasLength(6));
          expect(allCalls[3], <String>['api', expectedEndpoint]);
          expect(allCalls[4].sublist(0, 5), <String>[
            'api',
            '--method',
            'PUT',
            expectedEndpoint,
            '--input',
          ]);
          expect(allCalls[5], <String>[
            'api',
            expectedEndpoint,
            '-H',
            'Accept: application/vnd.github.html',
            '-H',
            'X-GitHub-Api-Version: 2022-11-28',
          ]);

          final List<String> putLinesAfterSecond = putBodiesFile
              .readAsLinesSync();
          expect(putLinesAfterSecond, hasLength(2));
          final Map<String, Object?> secondPutJson =
              jsonDecode(putLinesAfterSecond[1]) as Map<String, Object?>;
          expect(secondPutJson, <String, Object?>{
            'message': 'capture sample',
            'content': base64Encode(inputFile.readAsBytesSync()),
            'sha': 'abc',
          });

          final _IntegrityResult integrityAfterSecond =
              verifyGithubCorpusIntegrity(
                manifestPath: tempManifestPath,
                referenceText: File(tempRefPath).readAsStringSync(),
                workspaceRoot: temp.path,
                requireAllCaptured: true,
              );
          expect(integrityAfterSecond.isOk, isTrue);
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'captureGithubCorpus covers invalid mode, dryRun, malformed captureRepository, missing blob sha, PUT/render failures, and missing ghExecutable',
      () {
        // Mutations: delete the capture loop invalid-mode check (red: fake gh is called); delete if (dryRun) (red: fake gh is called and manifest changes); accept any non-empty captureRepository (red: fake gh is called); treat a missing blob sha on exit 0 as "no blob" (red: PUT is logged); skip the PUT exit check (red: render call runs); skip the render exit check (red: expected file is written); omit ProcessException handling (red: throws).
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_file_view_branches_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);
          File('$inDir/sample.md').writeAsStringSync('Branch probe\n');
          final File expectedFile = File('$outDir/sample.html');
          final String tempManifestPath =
              '${temp.path}/corpus/github/manifest.json';

          final File callLog = File('${temp.path}/branch_gh.log');
          final File modeFile = File('${temp.path}/branch_mode.txt')
            ..writeAsStringSync('ok\n');
          final File branchGh = File('${temp.path}/branch_gh.sh')
            ..writeAsStringSync(
              '#!/bin/sh\n'
              'set -eu\n'
              'MODE="\$(tr -d "\\r\\n" < "${modeFile.path}")"\n'
              'printf "%s\\n" "\$*" >> "${callLog.path}"\n'
              'is_put=0\n'
              'is_html=0\n'
              'for arg in "\$@"; do\n'
              '  if [ "\$arg" = "PUT" ]; then is_put=1; fi\n'
              '  if [ "\$arg" = "Accept: application/vnd.github.html" ]; then is_html=1; fi\n'
              'done\n'
              'if [ "\$is_put" -eq 1 ]; then\n'
              '  if [ "\$MODE" = "put_fail" ]; then\n'
              '    echo "gh: HTTP 422 Unprocessable Entity" >&2\n'
              '    exit 1\n'
              '  fi\n'
              '  printf \'{"content":{"sha":"abc"}}\\n\'\n'
              '  exit 0\n'
              'fi\n'
              'if [ "\$is_html" -eq 1 ]; then\n'
              '  if [ "\$MODE" = "render_fail" ]; then\n'
              '    echo "gh: HTTP 502 Bad Gateway" >&2\n'
              '    exit 1\n'
              '  fi\n'
              '  printf "<p>ok</p>\\n"\n'
              '  exit 0\n'
              'fi\n'
              'if [ "\$MODE" = "no_sha" ]; then\n'
              '  printf "{}\\n"\n'
              '  exit 0\n'
              'fi\n'
              'echo "gh: Not Found (HTTP 404)" >&2\n'
              'exit 1\n',
            );
          Process.runSync('chmod', <String>['+x', branchGh.path]);

          // 1. Invalid mode reports the exact verifyGithubCorpusIntegrity message and makes no gh call.
          const GithubCorpusManifest bogusManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Invalid mode',
            fixtures: <GithubCorpusFixture>[
              GithubCorpusFixture(
                id: 'sample',
                mode: 'bogus',
                authority: 'github',
                section: 'syntax',
                targetCard: 'html-stream',
                inputPath: 'corpus/github/inputs/sample.md',
                expectedPath: 'corpus/github/expected/sample.html',
                differenceIds: <String>[],
                description: 'Invalid mode fixture.',
              ),
            ],
          );
          saveGithubCorpusManifest(tempManifestPath, bogusManifest);
          final GithubCorpusIntegrityResult bogusIntegrity =
              verifyGithubCorpusIntegrity(
                manifestPath: tempManifestPath,
                referenceText: renderGithubReferenceSection(bogusManifest),
                workspaceRoot: temp.path,
              );
          final GithubCorpusCaptureReport bogusCapture = captureGithubCorpus(
            manifestPath: tempManifestPath,
            workspaceRoot: temp.path,
            ghExecutable: branchGh.path,
            captureRepository: 'example-owner/example-captures',
            updateReference: false,
          );
          expect(bogusCapture.isOk, isFalse);
          expect(bogusCapture.capturedNow, 0);
          expect(bogusCapture.errors, bogusIntegrity.errors);
          expect(bogusCapture.errors, <String>[
            'Invalid mode `bogus` on fixture `sample`: expected `file`, '
                'compared with `MarkdownOptions.github()`, or `gfm`, compared '
                'with `MarkdownOptions.githubComment()`.',
          ]);
          expect(callLog.existsSync(), isFalse);

          // Switch manifest to a valid file-mode fixture for file-view branch cases.
          const GithubCorpusFixture initialFileFixture = GithubCorpusFixture(
            id: 'sample',
            mode: 'file',
            authority: 'github',
            section: 'syntax',
            targetCard: 'html-stream',
            inputPath: 'corpus/github/inputs/sample.md',
            expectedPath: 'corpus/github/expected/sample.html',
            differenceIds: <String>[],
            description: 'File-view branch fixture.',
          );
          const GithubCorpusManifest fileManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'File branches',
            fixtures: <GithubCorpusFixture>[initialFileFixture],
          );
          final File tempManifestFile = File(tempManifestPath);
          saveGithubCorpusManifest(tempManifestPath, fileManifest);
          final String savedManifestRaw = tempManifestFile.readAsStringSync();

          // 2. dryRun: true with a valid captureRepository counts capturedNow == 1, calls no gh, and leaves manifest unchanged.
          final GithubCorpusCaptureReport dryOk = captureGithubCorpus(
            manifestPath: tempManifestPath,
            workspaceRoot: temp.path,
            ghExecutable: branchGh.path,
            captureRepository: 'example-owner/example-captures',
            dryRun: true,
            updateReference: false,
          );
          expect(dryOk.isOk, isTrue);
          expect(dryOk.capturedNow, 1);
          expect(callLog.existsSync(), isFalse);
          expect(expectedFile.existsSync(), isFalse);
          expect(File(tempManifestPath).readAsStringSync(), savedManifestRaw);

          // 3. Malformed non-empty captureRepository values ('badrepo' and 'a/b/c') fail with no gh call.
          for (final String badRepo in const <String>['badrepo', 'a/b/c']) {
            final GithubCorpusCaptureReport badReport = captureGithubCorpus(
              manifestPath: tempManifestPath,
              workspaceRoot: temp.path,
              ghExecutable: branchGh.path,
              captureRepository: badRepo,
              updateReference: false,
            );
            expect(badReport.isOk, isFalse, reason: badRepo);
            expect(badReport.capturedNow, 0, reason: badRepo);
            expect(badReport.errors, hasLength(1), reason: badRepo);
            expect(badReport.errors.single, contains(badRepo), reason: badRepo);
            expect(
              badReport.errors.single,
              contains('--capture-repo'),
              reason: badRepo,
            );
            expect(callLog.existsSync(), isFalse, reason: badRepo);
          }

          // 4. Exit-0 blob read with {} (no sha) reports an error containing 'sha' and skips PUT.
          modeFile.writeAsStringSync('no_sha\n');
          final GithubCorpusCaptureReport noShaReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            workspaceRoot: temp.path,
            ghExecutable: branchGh.path,
            captureRepository: 'example-owner/example-captures',
            updateReference: false,
          );
          expect(noShaReport.isOk, isFalse);
          expect(noShaReport.capturedNow, 0);
          expect(noShaReport.errors, hasLength(1));
          expect(noShaReport.errors.single, contains('sha'));
          expect(callLog.readAsLinesSync(), hasLength(1));
          expect(expectedFile.existsSync(), isFalse);
          expect(
            loadGithubCorpusManifest(tempManifestPath).fixtures.single.toJson(),
            initialFileFixture.toJson(),
          );

          // 5. PUT exiting 1 reports an error containing 'PUT', skips render, writes no expected file, and keeps manifest unchanged.
          callLog.deleteSync();
          modeFile.writeAsStringSync('put_fail\n');
          final GithubCorpusCaptureReport putFailReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            workspaceRoot: temp.path,
            ghExecutable: branchGh.path,
            captureRepository: 'example-owner/example-captures',
            updateReference: false,
          );
          expect(putFailReport.isOk, isFalse);
          expect(putFailReport.capturedNow, 0);
          expect(putFailReport.errors, hasLength(1));
          expect(putFailReport.errors.single, contains('PUT'));
          expect(callLog.readAsLinesSync(), hasLength(2));
          expect(expectedFile.existsSync(), isFalse);
          expect(
            loadGithubCorpusManifest(tempManifestPath).fixtures.single.toJson(),
            initialFileFixture.toJson(),
          );

          // 6. Render HTML read exiting 1 reports an error containing 'HTML read', writes no expected file, and keeps manifest unchanged.
          callLog.deleteSync();
          modeFile.writeAsStringSync('render_fail\n');
          final GithubCorpusCaptureReport renderFailReport =
              captureGithubCorpus(
                manifestPath: tempManifestPath,
                workspaceRoot: temp.path,
                ghExecutable: branchGh.path,
                captureRepository: 'example-owner/example-captures',
                updateReference: false,
              );
          expect(renderFailReport.isOk, isFalse);
          expect(renderFailReport.capturedNow, 0);
          expect(renderFailReport.errors, hasLength(1));
          expect(renderFailReport.errors.single, contains('HTML read'));
          expect(callLog.readAsLinesSync(), hasLength(3));
          expect(expectedFile.existsSync(), isFalse);
          expect(
            loadGithubCorpusManifest(tempManifestPath).fixtures.single.toJson(),
            initialFileFixture.toJson(),
          );

          // 7. Non-existent ghExecutable reports an error containing 'Failed to execute'.
          final GithubCorpusCaptureReport noGhReport = captureGithubCorpus(
            manifestPath: tempManifestPath,
            workspaceRoot: temp.path,
            ghExecutable: '${temp.path}/does_not_exist_gh',
            captureRepository: 'example-owner/example-captures',
            updateReference: false,
          );
          expect(noGhReport.isOk, isFalse);
          expect(noGhReport.capturedNow, 0);
          expect(noGhReport.errors, hasLength(1));
          expect(noGhReport.errors.single, contains('Failed to execute'));
          expect(expectedFile.existsSync(), isFalse);
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'verifyGithubCorpusIntegrity rejects missing inputSha256, orphan/missing REFERENCE rows, count drift, and uncaptured files',
      () {
        // Mutation: allow null inputSha256 on captured fixtures, ignore extra REFERENCE rows, or skip requireAllCaptured.
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_integrity_rules_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);
          final File inFile = File('$inDir/a.md');
          inFile.writeAsStringSync('# A\n');
          final File outFile = File('$outDir/a.html');
          outFile.writeAsStringSync('<h1>A</h1>\n');
          final String inSha = sha256Hex(inFile.readAsBytesSync());
          final String outSha = sha256Hex(outFile.readAsBytesSync());

          GithubCorpusFixture validFixture() {
            return GithubCorpusFixture(
              id: 'a',
              mode: 'file',
              authority: 'github',
              section: 'syntax',
              targetCard: 'c1',
              inputPath: 'corpus/github/inputs/a.md',
              expectedPath: 'corpus/github/expected/a.html',
              differenceIds: const <String>[],
              description: 'Fixture A.',
              capturedAt: '2026-11-28',
              capturedMode: 'file',
              inputSha256: inSha,
              expectedSha256: outSha,
            );
          }

          final String tempManifest =
              '${temp.path}/corpus/github/manifest.json';
          final GithubCorpusManifest baseManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Test',
            fixtures: <GithubCorpusFixture>[validFixture()],
          );
          saveGithubCorpusManifest(tempManifest, baseManifest);
          final String validRef = renderGithubReferenceSection(baseManifest);

          final _IntegrityResult validRes = verifyGithubCorpusIntegrity(
            manifestPath: tempManifest,
            referenceText: validRef,
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(validRes.isOk, isTrue);

          // Missing inputSha256 on captured fixture fails.
          saveGithubCorpusManifest(
            tempManifest,
            GithubCorpusManifest(
              schemaVersion: 1,
              description: 'Test',
              fixtures: <GithubCorpusFixture>[
                GithubCorpusFixture(
                  id: 'a',
                  mode: 'file',
                  authority: 'github',
                  section: 'syntax',
                  targetCard: 'c1',
                  inputPath: 'corpus/github/inputs/a.md',
                  expectedPath: 'corpus/github/expected/a.html',
                  differenceIds: const <String>[],
                  description: 'Fixture A.',
                  capturedAt: '2026-11-28',
                  capturedMode: 'file',
                  expectedSha256: outSha,
                ),
              ],
            ),
          );
          final _IntegrityResult missingShaRes = verifyGithubCorpusIntegrity(
            manifestPath: tempManifest,
            referenceText: validRef,
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(missingShaRes.errors, contains(contains('inputSha256')));

          // Restore valid manifest; add extra orphan row to REFERENCE.md -> fails.
          saveGithubCorpusManifest(tempManifest, baseManifest);
          final String extraRowRef =
              '$validRef\n| `orphan-id` | `file` | `github` | `2026-11-28` | `$outSha` |\n';
          final _IntegrityResult orphanRes = verifyGithubCorpusIntegrity(
            manifestPath: tempManifest,
            referenceText: extraRowRef,
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(
            orphanRes.errors,
            contains(contains('Extra orphan GitHub corpus row `orphan-id`')),
          );

          // Corrupt summary count in REFERENCE.md -> fails.
          final String badCountRef = validRef.replaceFirst(
            'across `1` fixtures (`1` captured, `0` pending)',
            'across `95` fixtures (`95` captured, `0` pending)',
          );
          final _IntegrityResult badCountRes = verifyGithubCorpusIntegrity(
            manifestPath: tempManifest,
            referenceText: badCountRef,
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(
            badCountRes.errors,
            contains(contains('summary count mismatch')),
          );

          // Delete expected HTML and mark pending -> fails when requireAllCaptured: true.
          outFile.deleteSync();
          final GithubCorpusManifest pendingManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Test',
            fixtures: <GithubCorpusFixture>[
              const GithubCorpusFixture(
                id: 'a',
                mode: 'file',
                authority: 'github',
                section: 'syntax',
                targetCard: 'c1',
                inputPath: 'corpus/github/inputs/a.md',
                expectedPath: 'corpus/github/expected/a.html',
                differenceIds: <String>[],
                description: 'Fixture A.',
              ),
            ],
          );
          saveGithubCorpusManifest(tempManifest, pendingManifest);
          final String pendingRef = renderGithubReferenceSection(
            pendingManifest,
          );
          final _IntegrityResult pendingRes = verifyGithubCorpusIntegrity(
            manifestPath: tempManifest,
            referenceText: pendingRef,
            workspaceRoot: temp.path,
            requireAllCaptured: true,
          );
          expect(
            pendingRes.errors,
            contains(contains('Uncaptured GitHub fixture `a`')),
          );
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'evaluateGithubCorpus compares HTML on recordedException fixtures and counts them separately from passed',
      () {
        // Mutation: increment passed++ unconditionally when recordedException is non-empty without checking rendered HTML.
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_recorded_exception_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);
          final String octoIn = '${temp.path}/corpus/github/inputs/octo.md';
          final String octoOut =
              '${temp.path}/corpus/github/expected/octo.html';
          File(octoIn).writeAsStringSync(
            'Image-backed GitHub custom shortcode :octocat: in prose.\n',
          );
          File(octoOut).writeAsStringSync(
            '<p><img class="emoji" alt=":octocat:" src="https://github.githubassets.com/images/icons/emoji/octocat.png"></p>\n',
          );
          final String tempManifest =
              '${temp.path}/corpus/github/manifest.json';

          // Matching expectedEngineHtml -> recordedExceptions == 1, passed == 0, isGreen == true.
          saveGithubCorpusManifest(
            tempManifest,
            const GithubCorpusManifest(
              schemaVersion: 1,
              description: 'Test',
              fixtures: <GithubCorpusFixture>[
                GithubCorpusFixture(
                  id: 'octo',
                  mode: 'file',
                  authority: 'github',
                  section: 'syntax',
                  targetCard: 'engine-github-preset-emoji',
                  inputPath: 'corpus/github/inputs/octo.md',
                  expectedPath: 'corpus/github/expected/octo.html',
                  differenceIds: <String>[],
                  description: 'Octocat recorded exception.',
                  recordedException: 'Remote emoji image omitted for privacy.',
                  expectedEngineHtml:
                      '<p>Image-backed GitHub custom shortcode :octocat: in prose.</p>',
                ),
              ],
            ),
          );

          final GithubCorpusEvaluation matchingEval = evaluateGithubCorpus(
            manifestPath: tempManifest,
            workspaceRoot: temp.path,
          );
          expect(matchingEval.passed, 0);
          expect(matchingEval.recordedExceptions, 1);
          expect(matchingEval.failed, 0);
          expect(matchingEval.isGreen, isTrue);

          // Mismatched HTML (e.g., if engine emitted remote <img> or wrong text) -> fails!
          saveGithubCorpusManifest(
            tempManifest,
            const GithubCorpusManifest(
              schemaVersion: 1,
              description: 'Test',
              fixtures: <GithubCorpusFixture>[
                GithubCorpusFixture(
                  id: 'octo',
                  mode: 'file',
                  authority: 'github',
                  section: 'syntax',
                  targetCard: 'engine-github-preset-emoji',
                  inputPath: 'corpus/github/inputs/octo.md',
                  expectedPath: 'corpus/github/expected/octo.html',
                  differenceIds: <String>[],
                  description: 'Octocat recorded exception.',
                  recordedException: 'Remote emoji image omitted for privacy.',
                  expectedEngineHtml: '<p>Different expected output.</p>',
                ),
              ],
            ),
          );

          final GithubCorpusEvaluation mismatchEval = evaluateGithubCorpus(
            manifestPath: tempManifest,
            workspaceRoot: temp.path,
          );
          expect(mismatchEval.passed, 0);
          expect(mismatchEval.recordedExceptions, 0);
          expect(mismatchEval.failed, 1);
          expect(mismatchEval.isGreen, isFalse);
          expect(
            mismatchEval.failures.single.reason,
            'recorded_exception_mismatch',
          );
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );
  });

  group('Public API extractor and 0.2.1 compatibility gate', () {
    late Map<String, String> coreSources021;
    late Map<String, String> flutterSources021;
    late PackageApiSnapshot coreBaseline021;
    late PackageApiSnapshot flutterBaseline021;

    setUpAll(() {
      coreSources021 = _loadPackageLibSources(
        '$repoRoot/packages/markdown_engine/lib',
      );
      flutterSources021 = _loadPackageLibSources(
        '$repoRoot/packages/markdown_engine_flutter/lib',
      );
      final String rawBaseline = File(
        '$repoRoot/tool/api_baseline_0.2.1.json',
      ).readAsStringSync();
      final Map<String, Object?> baselineJson =
          jsonDecode(rawBaseline) as Map<String, Object?>;
      final Map<String, Object?> pkgs =
          baselineJson['packages'] as Map<String, Object?>;
      coreBaseline021 = PackageApiSnapshot.fromJson(
        pkgs['markdown_engine'] as Map<String, Object?>,
      );
      flutterBaseline021 = PackageApiSnapshot.fromJson(
        pkgs['markdown_engine_flutter'] as Map<String, Object?>,
      );
    });

    test(
      'live packages match tool/api_baseline_0.2.1.json without generic initializer field leaks',
      () {
        // Mutation: remove a public 0.2.1 symbol or split <K, V>{} field initializers on commas.
        final PackageApiSnapshot liveCore = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'current',
          sources: coreSources021,
          entryKey: 'markdown_engine.dart',
        );
        final PackageApiSnapshot liveFlutter = extractPackageApiFromSources(
          packageName: 'markdown_engine_flutter',
          version: 'current',
          sources: flutterSources021,
          entryKey: 'markdown_engine_flutter.dart',
          externalPackageSources: <String, Map<String, String>>{
            'markdown_engine': coreSources021,
          },
        );
        expect(
          diffPackageApi(coreBaseline021, liveCore).breakingChanges,
          isEmpty,
        );
        expect(
          diffPackageApi(flutterBaseline021, liveFlutter).breakingChanges,
          isEmpty,
        );
        expect(
          liveCore.classes['HeadingSlugGenerator']!.getters.containsKey('int'),
          isFalse,
        );
        expect(
          liveFlutter.classes['MarkdownController']!.getters.containsKey(
            'BuildContext',
          ),
          isFalse,
        );
      },
    );

    test('catches return, getter, and parameter type mutations on 0.2.1 copy', () {
      // Mutation: omit returnType, getter types, or parameter types in diffPackageApi.
      final Map<String, String> mutated = Map<String, String>.of(
        coreSources021,
      );
      final String prevDoc = mutated['src/document.dart']!;
      mutated['src/document.dart'] = prevDoc.replaceFirst(
        'String toHtml({bool? sanitizeHtml, MarkdownHtmlRenderOptions? render}) {',
        'int toHtml({bool? sanitizeHtml, MarkdownHtmlRenderOptions? render}) {',
      );
      final PackageApiSnapshot snap = extractPackageApiFromSources(
        packageName: 'markdown_engine',
        version: 'mutated',
        sources: mutated,
        entryKey: 'markdown_engine.dart',
      );
      final ApiDiffReport diff = diffPackageApi(coreBaseline021, snap);
      expect(diff.isCompatible, isFalse);
      expect(
        diff.breakingChanges,
        contains(
          contains('Changed return type on method `MarkdownDocument.toHtml`'),
        ),
      );
    });

    test('catches typedef signature mutation on 0.2.1 copy', () {
      // Mutation: record only typedef names without canonicalized signatures.
      final Map<String, String> mutated = Map<String, String>.of(
        flutterSources021,
      );
      final String prevDel = mutated['src/delegates.dart']!;
      mutated['src/delegates.dart'] = prevDel.replaceFirst(
        'typedef MarkdownMathBlockBuilder = Widget Function(\n'
            '  BuildContext context,\n'
            '  MathBlockNode node,\n'
            ');',
        'typedef MarkdownMathBlockBuilder = Widget Function(BuildContext context);',
      );
      final PackageApiSnapshot snap = extractPackageApiFromSources(
        packageName: 'markdown_engine_flutter',
        version: 'mutated',
        sources: mutated,
        entryKey: 'markdown_engine_flutter.dart',
        externalPackageSources: <String, Map<String, String>>{
          'markdown_engine': coreSources021,
        },
      );
      final ApiDiffReport diff = diffPackageApi(flutterBaseline021, snap);
      expect(diff.isCompatible, isFalse);
      expect(
        diff.breakingChanges,
        contains(
          contains('Changed signature of typedef `MarkdownMathBlockBuilder`'),
        ),
      );
    });

    test('catches dropping const from a 0.2.1 constructor', () {
      // Mutation: ignore CallableApi.isConst when diffing class constructors.
      final Map<String, String> mutated = Map<String, String>.of(
        coreSources021,
      );
      final String prevOpt = mutated['src/options.dart']!;
      mutated['src/options.dart'] = prevOpt.replaceFirst(
        '  const MarkdownOptions({',
        '  MarkdownOptions({',
      );
      final PackageApiSnapshot snap = extractPackageApiFromSources(
        packageName: 'markdown_engine',
        version: 'mutated',
        sources: mutated,
        entryKey: 'markdown_engine.dart',
      );
      final ApiDiffReport diff = diffPackageApi(coreBaseline021, snap);
      expect(diff.isCompatible, isFalse);
      expect(
        diff.breakingChanges,
        contains(
          contains(
            'Removed `const` modifier from constructor `MarkdownOptions.new`',
          ),
        ),
      );
    });

    test(
      'catches dropping superclass, interface, or mixin clauses on 0.2.1 copy',
      () {
        // Mutation: ignore superclass, interfaces, mixins, and publicSupertypes on ClassApi.
        final Map<String, String> mutated = Map<String, String>.of(
          flutterSources021,
        );
        final String prevReader = mutated['src/document_reader.dart']!;
        mutated['src/document_reader.dart'] = prevReader.replaceFirst(
          'final class MarkdownDocumentReader extends ChangeNotifier\n'
              '    implements ValueListenable<MarkdownDocument> {',
          'final class MarkdownDocumentReader {',
        );
        final PackageApiSnapshot snap = extractPackageApiFromSources(
          packageName: 'markdown_engine_flutter',
          version: 'mutated',
          sources: mutated,
          entryKey: 'markdown_engine_flutter.dart',
          externalPackageSources: <String, Map<String, String>>{
            'markdown_engine': coreSources021,
          },
        );
        final ApiDiffReport diff = diffPackageApi(flutterBaseline021, snap);
        expect(diff.isCompatible, isFalse);
        expect(
          diff.breakingChanges.any(
            (String c) =>
                c.contains('MarkdownDocumentReader') &&
                c.contains('ChangeNotifier'),
          ),
          isTrue,
        );
        expect(
          diff.breakingChanges.any(
            (String c) =>
                c.contains('MarkdownDocumentReader') &&
                c.contains('ValueListenable'),
          ),
          isTrue,
        );
      },
    );

    test(
      'catches removing an inherited public member from a superclass on 0.2.1 copy',
      () {
        // Mutation: inspect only syntactically declared members on subclasses without resolving inherited members.
        final Map<String, String> withBaseMethod = Map<String, String>.of(
          coreSources021,
        );
        final String prevAst = withBaseMethod['src/ast.dart']!;
        withBaseMethod['src/ast.dart'] = prevAst.replaceFirst(
          '  final String blockId;',
          '  final String blockId;\n  bool get hasNonEmptyId => blockId.isNotEmpty;',
        );
        final PackageApiSnapshot baseSnap = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'base',
          sources: withBaseMethod,
          entryKey: 'markdown_engine.dart',
        );
        expect(
          baseSnap.classes['ParagraphNode']!.getters['hasNonEmptyId'],
          'bool',
        );

        final PackageApiSnapshot afterRemoval = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'curr',
          sources: coreSources021,
          entryKey: 'markdown_engine.dart',
        );
        final ApiDiffReport diff = diffPackageApi(baseSnap, afterRemoval);
        expect(diff.isCompatible, isFalse);
        expect(
          diff.breakingChanges,
          contains(contains('Removed getter `ParagraphNode.hasNonEmptyId`')),
        );
      },
    );

    test(
      'catches breaking changes to exported extension and mixin declarations',
      () {
        // Mutation: ignore top-level extension and mixin declarations in extractPackageApiFromSources.
        final Map<String, String> baseSources = Map<String, String>.of(
          coreSources021,
        );
        baseSources['src/ext_and_mixin.dart'] = '''
import 'document.dart';

mixin MarkdownTagMixin on Object {
  String get tagLabel => 'md';
}

extension MarkdownDocExt on MarkdownDocument {
  int get blockCount => blocks.length;
}
''';
        final String prevMain = baseSources['markdown_engine.dart']!;
        baseSources['markdown_engine.dart'] =
            "$prevMain\nexport 'src/ext_and_mixin.dart';\n";

        final PackageApiSnapshot baseSnap = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'base',
          sources: baseSources,
          entryKey: 'markdown_engine.dart',
        );

        final Map<String, String> mutatedSources = Map<String, String>.of(
          baseSources,
        );
        mutatedSources['src/ext_and_mixin.dart'] = '''
import 'document.dart';

mixin MarkdownTagMixin on MarkdownDocument {
  String get tagLabel => 'md';
}

extension MarkdownDocExt on MarkdownDocument {
  String get blockCount => '';
}
''';

        final PackageApiSnapshot currSnap = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'curr',
          sources: mutatedSources,
          entryKey: 'markdown_engine.dart',
        );
        final ApiDiffReport diff = diffPackageApi(baseSnap, currSnap);
        expect(diff.isCompatible, isFalse);
        expect(
          diff.breakingChanges.any(
            (String c) => c.contains('MarkdownTagMixin'),
          ),
          isTrue,
        );
        expect(
          diff.breakingChanges.any(
            (String c) => c.contains('MarkdownDocExt.blockCount'),
          ),
          isTrue,
        );
      },
    );

    test('catches bare export narrowing via hide on 0.2.1 copy', () {
      // Mutation: inspect only `export ... show` clauses while ignoring bare `export` and `hide`.
      final Map<String, String> bareBase = Map<String, String>.of(
        coreSources021,
      );
      final String prevEntry = bareBase['markdown_engine.dart']!;
      bareBase['markdown_engine.dart'] = prevEntry.replaceFirst(
        RegExp(r"export 'src/options\.dart'\s+show\s+[^;]+;"),
        "export 'src/options.dart';",
      );
      expect(
        bareBase['markdown_engine.dart'],
        contains("export 'src/options.dart';"),
      );
      final PackageApiSnapshot snapBase = extractPackageApiFromSources(
        packageName: 'markdown_engine',
        version: 'base',
        sources: bareBase,
        entryKey: 'markdown_engine.dart',
      );
      expect(snapBase.exports, contains('MarkdownOptions'));

      final Map<String, String> narrowed = Map<String, String>.of(bareBase);
      final String bareEntry = narrowed['markdown_engine.dart']!;
      narrowed['markdown_engine.dart'] = bareEntry.replaceFirst(
        "export 'src/options.dart';",
        "export 'src/options.dart' hide MarkdownOptions;",
      );
      expect(
        narrowed['markdown_engine.dart'],
        contains("export 'src/options.dart' hide MarkdownOptions;"),
      );
      final PackageApiSnapshot snapCurr = extractPackageApiFromSources(
        packageName: 'markdown_engine',
        version: 'curr',
        sources: narrowed,
        entryKey: 'markdown_engine.dart',
      );
      final ApiDiffReport diff = diffPackageApi(snapBase, snapCurr);
      expect(diff.isCompatible, isFalse);
      expect(
        diff.breakingChanges,
        contains('Removed exported symbol `MarkdownOptions`.'),
      );
    });

    test(
      'catches new sealed subtype added in nested subdirectory lib/src/html/foo.dart',
      () {
        // Mutation: scan lib/src non-recursively so nested subdirectory subtypes escape sealed exhaustiveness checks.
        final Map<String, String> mutated = Map<String, String>.of(
          coreSources021,
        );
        mutated['src/html/foo.dart'] = '''
import '../ast.dart';

final class NestedHtmlSubBlockNode extends MarkdownBlockNode {
  const NestedHtmlSubBlockNode({required super.blockId});
  @override
  String toPlainText() => '';
  @override
  MarkdownBlockNode shiftSpan(int offsetDelta, int lineDelta) => this;
}
''';
        final PackageApiSnapshot snap = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'mutated',
          sources: mutated,
          entryKey: 'markdown_engine.dart',
        );
        final ApiDiffReport diff = diffPackageApi(coreBaseline021, snap);
        expect(diff.isCompatible, isFalse);
        expect(
          diff.breakingChanges,
          contains(
            contains(
              'Added new subtype `NestedHtmlSubBlockNode` to sealed class `MarkdownBlockNode`',
            ),
          ),
        );
      },
    );

    test(
      'counts a subtype a switch over the sealed class must name, private or '
      'not, and not a subclass of a final subtype',
      () {
        // Mutation: collect every transitive descendant of the sealed class,
        // also through a subtype that is not sealed (the subclass of the
        // final TableNode reads as a new subtype).
        final Map<String, String> mutated = Map<String, String>.of(
          coreSources021,
        );
        mutated['src/extra_blocks.dart'] = '''
import 'ast.dart';

final class _PrivateBlockNode extends MarkdownBlockNode {
  const _PrivateBlockNode({required super.blockId});
  @override
  String toPlainText() => '';
  @override
  MarkdownBlockNode shiftSpan(int offsetDelta, int lineDelta) => this;
}

final class ExtraTableNode extends TableNode {
  const ExtraTableNode({required super.blockId});
}
''';
        final PackageApiSnapshot snap = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'mutated',
          sources: mutated,
          entryKey: 'markdown_engine.dart',
        );
        final List<String> sealedChanges = diffPackageApi(
          coreBaseline021,
          snap,
        ).breakingChanges.where((String c) => c.contains('subtype')).toList();
        expect(sealedChanges, <String>[
          'Added new subtype `_PrivateBlockNode` to sealed class '
              '`MarkdownBlockNode` (breaks exhaustive consumer switches).',
        ]);
        expect(
          snap.sealedSubtypes['MarkdownBlockNode'],
          isNot(contains('ExtraTableNode')),
        );
        expect(snap.sealedSubtypes['MarkdownBlockNode'], contains('TableNode'));
      },
    );
  });

  group('0.2.1 golden, relative benchmarks, and CLI gates', () {
    test(
      'MarkdownOptions() output matches committed 0.2.1 golden across every corpus input',
      () {
        // Mutation: change HtmlRenderer output under const MarkdownOptions() so live presets shift together.
        final List<String> issues = verifyDefaultOptionsGolden(
          workspaceRoot: repoRoot,
        );
        expect(issues, isEmpty);

        final String rawGoldenText = File(
          '$repoRoot/$defaultOptionsGoldenPath',
        ).readAsStringSync();
        final Map<String, Object?> rawGolden =
            jsonDecode(rawGoldenText) as Map<String, Object?>;
        expect(rawGolden['baselineVersion'], '0.2.1');
        // The merge records the reference checkout that rendered the entries.
        expect(
          rawGolden['generatorEngineRef'],
          '3ab36c9e372340ef56d8ff76daa57993f4a82bd7',
        );
        // The one copy of the corpus count: the key checks above pass when a
        // corpus file and its golden entry are deleted together; this does not.
        expect(rawGolden['entryCount'], 1653);
        // Each step that changes default output lists its keys here in its
        // own commit.
        expect(
          (rawGolden['intendedDifferences']! as Map<String, Object?>).keys,
          unorderedEquals(<String>[
            'corpus/extensions/definition_list_bodies.md',
            'corpus/extensions/figure-two-captions.md',
            'corpus/github/inputs/html-tag-set-figure-between.md',
            'corpus/github/inputs/html-tag-set-figure-first.md',
            'corpus/github/inputs/html5-entities.md',
            'corpus/github/inputs/inline-kbd-bare-vs-attributed.md',
            'corpus/github/inputs/showcase-definitions-abbreviations-emoji.md',
            'corpus/github/inputs/showcase-html.md',
            'corpus/github/inputs/showcase-inline-formatting.md',
            'corpus/github/inputs/superscript-spaces-and-brackets.md',
            'corpus/github/inputs/tilde-spaced-strikethrough.md',
            'corpus/spec/commonmark_0.31.2.json#106',
            'corpus/spec/commonmark_0.31.2.json#12',
            'corpus/spec/commonmark_0.31.2.json#27',
            'corpus/spec/commonmark_0.31.2.json#343',
            'corpus/spec/commonmark_0.31.2.json#395',
            'corpus/spec/commonmark_0.31.2.json#41',
            'corpus/spec/commonmark_0.31.2.json#632',
            'corpus/spec/gfm_0.29.0_extensions.txt#18',
            'corpus/spec/gfm_0.29.0_extensions.txt#19',
            'corpus/spec/gfm_0.29.0_spec.txt#308',
            'corpus/spec/gfm_0.29.0_spec.txt#323',
            'corpus/spec/gfm_0.29.0_spec.txt#337',
            'corpus/spec/gfm_0.29.0_spec.txt#353',
            'corpus/spec/gfm_0.29.0_spec.txt#404',
            'corpus/spec/gfm_0.29.0_spec.txt#651',
            'corpus/spec/gfm_0.29.0_spec.txt#76',
          ]),
        );

        // Mutate one golden entry in a temp file and verify verifyDefaultOptionsGolden fails.
        final Directory temp = Directory.systemTemp.createTempSync(
          'golden_mutation_test_',
        );
        try {
          final Map<String, Object?> mutatedOutputs = Map<String, Object?>.of(
            rawGolden['outputs'] as Map<String, Object?>,
          );
          final String firstKey = mutatedOutputs.keys.first;
          mutatedOutputs[firstKey] = '<p>mutated</p>\n';
          final File mutatedFile = File('${temp.path}/mutated_golden.json');
          mutatedFile.writeAsStringSync(
            jsonEncode(<String, Object?>{
              ...rawGolden,
              'outputs': mutatedOutputs,
            }),
          );
          final List<String> mutatedIssues = verifyDefaultOptionsGolden(
            workspaceRoot: repoRoot,
            goldenPath: mutatedFile.path,
          );
          expect(
            mutatedIssues,
            contains('MarkdownOptions() HTML drift on $firstKey'),
          );

          // The same drift listed in `intendedDifferences` with the live
          // output and an Output Differs line of the CHANGELOG read from
          // `changelogPath` passes the gate.
          // Mutation: read the golden without `intendedDifferences`, or read
          // the CHANGELOG from its default path, and drift or "names no
          // CHANGELOG entry" is reported.
          const String changelogLine =
              'The first corpus input renders as it does today (Fixed).';
          // The committed intended differences stay listed, with their lines.
          final Map<String, Object?> committed =
              rawGolden['intendedDifferences']! as Map<String, Object?>;
          final StringBuffer committedLines = StringBuffer();
          for (final Object? entry in committed.values) {
            final Map<String, Object?> listed = entry! as Map<String, Object?>;
            committedLines.write('  - ${listed['changelog']}\n');
          }
          final File changelogFile = File('${temp.path}/CHANGELOG.md');
          changelogFile.writeAsStringSync(
            '## 0.3.0\n\n### Changed\n\n'
            '- **Output Differs From 0.2.1**: Each change below is detailed '
            'in its own entry.\n'
            '  - $changelogLine\n'
            '$committedLines',
          );
          final File listedFile = File('${temp.path}/listed_golden.json');
          listedFile.writeAsStringSync(
            jsonEncode(<String, Object?>{
              ...rawGolden,
              'outputs': mutatedOutputs,
              'intendedDifferences': <String, Object?>{
                ...committed,
                firstKey: <String, Object?>{
                  'changelog': changelogLine,
                  'output':
                      (rawGolden['outputs'] as Map<String, Object?>)[firstKey],
                },
              },
            }),
          );
          expect(
            verifyDefaultOptionsGolden(
              workspaceRoot: repoRoot,
              goldenPath: listedFile.path,
              changelogPath: changelogFile.path,
            ),
            isEmpty,
          );
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    group('checkDefaultOptionsGolden intended differences', () {
      const String listedLine =
          'A synthetic input renders its second paragraph differently (Fixed).';
      const String changelog =
          '## 0.3.0\n'
          '\n'
          'Release summary.\n'
          '\n'
          '### Added\n'
          '\n'
          '- **Something New**: Added a thing.\n'
          '\n'
          '### Changed\n'
          '\n'
          '- **Output Differs From 0.2.1**: Each change below is detailed in '
          'its own entry.\n'
          '  - An unrelated input renders differently (Changed).\n'
          '  - $listedLine\n'
          '- **Other Change**: Detailed text.\n'
          '\n'
          '## 0.2.1\n'
          '\n'
          '- Earlier fix.\n';
      const Map<String, String> golden = <String, String>{
        'corpus/a.md': '<p>a</p>\n',
        'corpus/b.md': '<p>b as 0.2.1 renders it</p>\n',
        'corpus/c.md': '<p>c</p>\n',
      };
      const Map<String, String> live = <String, String>{
        'corpus/a.md': '<p>a</p>\n',
        'corpus/b.md': '<p>b as the engine renders it</p>\n',
        'corpus/c.md': '<p>c</p>\n',
      };
      const Map<String, ({String changelog, String output})> listed =
          <String, ({String changelog, String output})>{
            'corpus/b.md': (
              changelog: listedLine,
              output: '<p>b as the engine renders it</p>\n',
            ),
          };

      List<String> check({
        Map<String, String> goldenOutputs = golden,
        Map<String, ({String changelog, String output})> intended = listed,
        Map<String, String> liveOutputs = live,
        String changelogText = changelog,
        int? entryCount,
      }) => checkDefaultOptionsGolden(
        goldenOutputs: goldenOutputs,
        intendedDifferences: intended,
        liveOutputs: liveOutputs,
        changelogText: changelogText,
        entryCount: entryCount,
      );

      test(
        'a listed key whose live output is its output and whose line is an Output Differs sub-bullet passes',
        () {
          // Mutation: ignore `intendedDifferences` in the drift rule, and
          // "MarkdownOptions() HTML drift on corpus/b.md" is reported.
          expect(check(entryCount: 3), isEmpty);
          // The same drift unlisted is reported.
          expect(
            check(
              intended: const <String, ({String changelog, String output})>{},
            ),
            <String>['MarkdownOptions() HTML drift on corpus/b.md'],
          );
        },
      );

      test(
        'a line of any release after 0.2.1 names the change, whichever release came first in the file',
        () {
          // Mutation: read only the first section, or keep only the lines of
          // the last section read, and one of these reports the key.
          expect(
            check(
              changelogText: '## 0.3.1\n\n### Fixed\n\n- A fix.\n\n$changelog',
            ),
            isEmpty,
          );
          expect(
            check(
              changelogText:
                  '## 0.4.0\n\n### Changed\n\n'
                  '- **Output Differs From 0.2.1**: Newer entry.\n'
                  '  - Another input renders differently (Changed).\n\n'
                  '$changelog',
            ),
            isEmpty,
          );
          expect(
            check(
              changelogText:
                  '## 0.4.0\n\n### Changed\n\n'
                  '- **Output Differs From 0.2.1**: Newer entry.\n'
                  '  - $listedLine\n\n'
                  '${changelog.replaceFirst('  - $listedLine\n', '')}',
            ),
            isEmpty,
          );
        },
      );

      test(
        'a listed key whose line is not an Output Differs sub-bullet of a release after 0.2.1 names no CHANGELOG entry',
        () {
          // Mutation: accept the line anywhere in the file, or under the
          // Output Differs bullet of 0.2.1 or an older release, or as a
          // substring of a sub-bullet, and a variant below passes.
          const List<String> expected = <String>[
            'intended difference names no CHANGELOG entry: corpus/b.md',
          ];
          final String withoutLine = changelog.replaceFirst(
            '  - $listedLine\n',
            '',
          );
          expect(check(changelogText: withoutLine), expected);
          // Under `### Added`, as a bullet and as a sub-bullet.
          expect(
            check(
              changelogText: withoutLine.replaceFirst(
                '- **Something New**: Added a thing.\n',
                '- **Something New**: Added a thing.\n  - $listedLine\n'
                    '- $listedLine\n',
              ),
            ),
            expected,
          );
          // After the Output Differs sub-bullets end.
          expect(
            check(
              changelogText: withoutLine.replaceFirst(
                '- **Other Change**: Detailed text.\n',
                '- **Other Change**: Detailed text.\n  - $listedLine\n',
              ),
            ),
            expected,
          );
          // Under an Output Differs bullet of 0.2.1 itself.
          expect(
            check(
              changelogText:
                  '$withoutLine\n### Changed\n\n'
                  '- **Output Differs From 0.2.1**: Older entry.\n'
                  '  - $listedLine\n',
            ),
            expected,
          );
          // A sub-bullet that only contains the line.
          expect(
            check(
              changelogText: changelog.replaceFirst(
                '  - $listedLine\n',
                '  - $listedLine Also more.\n',
              ),
            ),
            expected,
          );
          // An empty CHANGELOG.
          expect(check(changelogText: ''), expected);
        },
      );

      test(
        'a listed key whose live output equals neither its output nor its 0.2.1 entry, or reverts to the 0.2.1 entry, is reported',
        () {
          // Mutation: compare a listed key's live output with its 0.2.1 entry
          // instead of its output, and the issue below becomes drift.
          const List<String> expected = <String>[
            "listed key's live output differs from its output: corpus/b.md",
          ];
          expect(
            check(
              liveOutputs: <String, String>{
                ...live,
                'corpus/b.md': '<p>b a third way</p>\n',
              },
            ),
            expected,
          );
          expect(
            check(
              liveOutputs: <String, String>{
                ...live,
                'corpus/b.md': golden['corpus/b.md']!,
              },
            ),
            expected,
          );
        },
      );

      test(
        "a listed key whose output is its 0.2.1 entry is reported as listed key's 0.2.1 entry equals its output",
        () {
          // Mutation: drop the rule that a listed key's 0.2.1 entry differs
          // from its output, and this passes.
          expect(
            check(
              liveOutputs: golden,
              intended: <String, ({String changelog, String output})>{
                'corpus/b.md': (
                  changelog: listedLine,
                  output: golden['corpus/b.md']!,
                ),
              },
            ),
            <String>["listed key's 0.2.1 entry equals its output: corpus/b.md"],
          );
        },
      );

      test('an edited 0.2.1 entry of an unlisted key is drift', () {
        // Mutation: skip the drift rule for every key when any key is listed,
        // and this passes.
        expect(
          check(
            goldenOutputs: <String, String>{
              ...golden,
              'corpus/a.md': '<p>edited</p>\n',
            },
          ),
          <String>['MarkdownOptions() HTML drift on corpus/a.md'],
        );
      });

      test(
        'a listed key removed from outputs, or one that is not a corpus input, is reported',
        () {
          // Mutation: drop the rule that a listed key's 0.2.1 entry is still
          // in `outputs`, or the rule that a listed key is a corpus input,
          // and an issue below is missing.
          expect(
            check(
              goldenOutputs: <String, String>{
                'corpus/a.md': golden['corpus/a.md']!,
                'corpus/c.md': golden['corpus/c.md']!,
              },
            ),
            <String>[
              'Uncovered corpus input key missing from golden: corpus/b.md',
              "listed key's 0.2.1 entry is missing from outputs: corpus/b.md",
            ],
          );
          expect(
            check(
              intended: <String, ({String changelog, String output})>{
                ...listed,
                'corpus/z.md': (changelog: listedLine, output: '<p>z</p>\n'),
              },
            ),
            <String>[
              'listed key is not a corpus input: corpus/z.md',
              "listed key's 0.2.1 entry is missing from outputs: corpus/z.md",
            ],
          );
        },
      );

      test('entry count, missing and uncovered keys keep their rules', () {
        // Mutation: drop the entry-count, missing-key or uncovered-key rule,
        // and an issue below is missing.
        expect(check(entryCount: 4), <String>[
          'Golden entryCount (4) != outputs.length (3).',
        ]);
        expect(
          check(
            liveOutputs: <String, String>{
              'corpus/b.md': live['corpus/b.md']!,
              'corpus/c.md': live['corpus/c.md']!,
              'corpus/d.md': '<p>d</p>\n',
            },
          ),
          <String>[
            'Missing corpus input key in live workspace: corpus/a.md',
            'Uncovered corpus input key missing from golden: corpus/d.md',
          ],
        );
      });

      test(
        'verifyDefaultOptionsGolden reports a malformed intendedDifferences entry before rendering',
        () {
          // Mutation: read a listed entry without checking that `changelog`
          // and `output` are strings, and the cast throws.
          final Directory temp = Directory.systemTemp.createTempSync(
            'golden_intended_shape_test_',
          );
          try {
            final File file = File('${temp.path}/golden.json');
            file.writeAsStringSync(
              jsonEncode(<String, Object?>{
                'entryCount': 0,
                'outputs': <String, Object?>{},
                'intendedDifferences': <String, Object?>{
                  'corpus/b.md': <String, Object?>{'changelog': listedLine},
                },
              }),
            );
            expect(
              verifyDefaultOptionsGolden(
                workspaceRoot: repoRoot,
                goldenPath: file.path,
              ),
              <String>[
                'intendedDifferences entry needs string changelog and output: corpus/b.md',
              ],
            );
            // Mutation: pass a missing `entryCount` to the checker as
            // unchecked, or read a missing CHANGELOG as empty, and the corpus
            // renders and reports uncovered keys instead.
            file.writeAsStringSync(
              jsonEncode(<String, Object?>{'outputs': <String, Object?>{}}),
            );
            expect(
              verifyDefaultOptionsGolden(
                workspaceRoot: repoRoot,
                goldenPath: file.path,
              ),
              <String>['Golden has no entryCount.'],
            );
            file.writeAsStringSync(
              jsonEncode(<String, Object?>{
                'entryCount': 0,
                'outputs': <String, Object?>{},
              }),
            );
            final String missingChangelog = '${temp.path}/CHANGELOG.md';
            expect(
              verifyDefaultOptionsGolden(
                workspaceRoot: repoRoot,
                goldenPath: file.path,
                changelogPath: missingChangelog,
              ),
              <String>['Missing CHANGELOG: $missingChangelog'],
            );
          } finally {
            temp.deleteSync(recursive: true);
          }
        },
      );
    });

    group('0.2.1 golden collector and merge', () {
      const Map<String, String> inputs = <String, String>{
        'corpus/extensions/b.md': 'ext b',
        'corpus/extensions/a.md': 'ext a',
        'corpus/extensions/new.md': 'ext new',
        'corpus/security/s.md': 'sec s',
        'corpus/security/t.md': 'sec t',
        'corpus/github/inputs/g.md': 'gh g',
        'corpus/github/inputs/new.md': 'gh new',
        'corpus/streaming/llm_response_chunks.json#x': 'stream x',
        'corpus/streaming/incremental_edits.json#y:final': 'stream y',
        'corpus/spec/commonmark_0.31.2.json#2': 'spec 2',
        'corpus/spec/commonmark_0.31.2.json#10': 'spec 10',
      };
      const Map<String, String> committed = <String, String>{
        'corpus/extensions/a.md': '<p>ext a</p>\n',
        'corpus/extensions/b.md': '<p>ext b</p>\n',
        'corpus/security/s.md': '<p>sec s</p>\n',
        'corpus/security/t.md': '<p>sec t</p>\n',
        'corpus/github/inputs/g.md': '<p>gh g</p>\n',
        'corpus/streaming/incremental_edits.json#y:final': '<p>y</p>\n',
        'corpus/streaming/llm_response_chunks.json#x': '<p>x</p>\n',
        'corpus/spec/commonmark_0.31.2.json#10': '<p>10</p>\n',
        'corpus/spec/commonmark_0.31.2.json#2': '<p>2</p>\n',
      };

      test(
        'the collector writes every key missing from the golden and the first existing key of each of the five sources',
        () {
          // Mutation: pick the check keys from `corpus/extensions` only, and
          // the check keys hold none from the other four sources.
          final ({Map<String, String> keys, Map<String, String> check})
          collected = collectMissingDefaultOptionsInputs(
            inputs: inputs,
            goldenOutputs: committed,
          );
          expect(collected.keys, <String, String>{
            'corpus/extensions/new.md': 'ext new',
            'corpus/github/inputs/new.md': 'gh new',
          });
          expect(collected.check, <String, String>{
            'corpus/extensions/a.md': 'ext a',
            'corpus/security/s.md': 'sec s',
            'corpus/github/inputs/g.md': 'gh g',
            'corpus/streaming/incremental_edits.json#y:final': 'stream y',
            'corpus/spec/commonmark_0.31.2.json#10': 'spec 10',
          });
          expect(
            defaultOptionsCheckSources.map(
              (String source) => collected.check.keys
                  .where((String key) => key.startsWith(source))
                  .length,
            ),
            <int>[1, 1, 1, 1, 1],
          );

          // A source with no committed entry has no key to prove the
          // reference with, and the collector says which.
          expect(
            () => collectMissingDefaultOptionsInputs(
              inputs: inputs,
              goldenOutputs: <String, String>{
                for (final MapEntry<String, String> e in committed.entries)
                  if (!e.key.startsWith('corpus/security/')) e.key: e.value,
              },
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'no committed golden entry to check under corpus/security/',
              ),
            ),
          );
        },
      );

      test(
        'the collector refuses an input outside every check source, and every corpus input lies under one',
        () {
          // Mutation: drop the source guard from the collector, and an input
          // from a corpus source the check list lacks goes unchecked.
          expect(
            () => collectMissingDefaultOptionsInputs(
              inputs: <String, String>{
                ...inputs,
                'corpus/other/o.md': 'other o',
              },
              goldenOutputs: committed,
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'corpus input outside every check source: corpus/other/o.md',
              ),
            ),
          );
          final Map<String, String> corpus = loadAllCorpusMarkdownInputs(
            workspaceRoot: repoRoot,
          );
          for (final String source in defaultOptionsCheckSources) {
            expect(
              corpus.keys.where((String key) => key.startsWith(source)),
              isNotEmpty,
              reason: source,
            );
          }
          for (final String key in corpus.keys) {
            expect(
              defaultOptionsCheckSources.where(key.startsWith),
              hasLength(1),
              reason: key,
            );
          }
        },
      );

      test(
        'the collector reads the corpus and the golden file and writes the keys and check maps',
        () {
          // Mutation: write the check keys under `keys`, or read the golden's
          // outputs from the default path, and the two removed keys are not
          // the missing ones.
          final Map<String, Object?> rawGolden =
              jsonDecode(
                    File(
                      '$repoRoot/$defaultOptionsGoldenPath',
                    ).readAsStringSync(),
                  )
                  as Map<String, Object?>;
          final Map<String, Object?> outputs = Map<String, Object?>.of(
            rawGolden['outputs']! as Map<String, Object?>,
          );
          const String removedExtension = 'corpus/extensions/alerts.md';
          const String removedSpec = 'corpus/spec/gfm_0.29.0_spec.txt#200';
          expect(outputs.remove(removedExtension), isNotNull);
          expect(outputs.remove(removedSpec), isNotNull);
          final Directory temp = Directory.systemTemp.createTempSync(
            'golden_collect_test_',
          );
          try {
            final File goldenFile = File('${temp.path}/golden.json');
            goldenFile.writeAsStringSync(
              jsonEncode(<String, Object?>{...rawGolden, 'outputs': outputs}),
            );
            final String outputPath = '${temp.path}/missing.json';
            final ({int missing, int check}) counts =
                writeMissingDefaultOptionsInputs(
                  workspaceRoot: repoRoot,
                  goldenPath: goldenFile.path,
                  outputPath: outputPath,
                );
            expect(counts, (missing: 2, check: 5));
            final Map<String, Object?> written =
                jsonDecode(File(outputPath).readAsStringSync())
                    as Map<String, Object?>;
            final Map<String, String> corpus = loadAllCorpusMarkdownInputs(
              workspaceRoot: repoRoot,
            );
            expect(written['keys'], <String, Object?>{
              removedExtension: corpus[removedExtension],
              removedSpec: corpus[removedSpec],
            });
            final Map<String, Object?> check =
                written['check']! as Map<String, Object?>;
            expect(check.keys, hasLength(5));
            expect(check.keys, isNot(contains(removedExtension)));
            for (final String key in check.keys) {
              expect(check[key], corpus[key]);
              expect(outputs, contains(key));
            }
          } finally {
            temp.deleteSync(recursive: true);
          }
        },
      );

      Map<String, Object?> goldenWith(Map<String, String> outputs) =>
          <String, Object?>{
            'schemaVersion': 1,
            'baselineVersion': '0.2.1',
            'originMainCommit': '3ab36c9',
            'generatedBy': 'dart run tool/generate_default_options_golden.dart',
            'entryCount': outputs.length,
            'intendedDifferences': <String, Object?>{
              'corpus/extensions/b.md': <String, Object?>{
                'changelog': 'A listed line.',
                'output': '<p>b today</p>\n',
              },
            },
            'outputs': outputs,
          };
      const String referenceCommit = '3ab36c9e372340ef56d8ff76daa57993f4a82bd7';
      final Map<String, Object?> rendered = <String, Object?>{
        'keys': <String, Object?>{
          'corpus/github/inputs/new.md': '<p>gh new</p>\n',
          'corpus/extensions/new.md': '<p>ext new</p>\n',
        },
        'check': <String, Object?>{
          'corpus/extensions/a.md': '<p>ext a</p>\n',
          'corpus/security/s.md': '<p>sec s</p>\n',
        },
        'referenceCommit': referenceCommit,
      };

      test(
        'the merge adds only the new keys in key order, sets entryCount and generatorEngineRef, and keeps the rest of the header',
        () {
          // Mutation: leave entryCount or generatorEngineRef unset, or drop
          // intendedDifferences, and the merged header differs.
          final Map<String, Object?> golden = goldenWith(committed);
          final Map<String, Object?> merged = mergeReferenceDefaultOptions(
            golden: golden,
            rendered: rendered,
          );
          expect(merged.keys, <String>[
            'schemaVersion',
            'baselineVersion',
            'originMainCommit',
            'generatedBy',
            'generatorEngineRef',
            'entryCount',
            'intendedDifferences',
            'outputs',
          ]);
          expect(merged['generatorEngineRef'], referenceCommit);
          expect(merged['entryCount'], committed.length + 2);
          expect(merged['baselineVersion'], '0.2.1');
          expect(merged['originMainCommit'], '3ab36c9');
          expect(merged['intendedDifferences'], golden['intendedDifferences']);
          final Map<String, Object?> mergedOutputs =
              merged['outputs']! as Map<String, Object?>;
          final List<String> expectedKeys = <String>[
            ...committed.keys,
            'corpus/extensions/new.md',
            'corpus/github/inputs/new.md',
          ]..sort();
          expect(mergedOutputs.keys, expectedKeys);
          for (final MapEntry<String, String> e in committed.entries) {
            expect(mergedOutputs[e.key], e.value);
          }
          expect(mergedOutputs['corpus/extensions/new.md'], '<p>ext new</p>\n');
          expect(golden['outputs'], same(committed));

          // A second merge of the same rendered file is refused: its keys are
          // existing entries of the merged golden.
          expect(
            () => mergeReferenceDefaultOptions(
              golden: merged,
              rendered: rendered,
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'an existing entry is never rewritten: '
                    'corpus/extensions/new.md',
              ),
            ),
          );
        },
      );

      test(
        'the merge refuses a reference commit other than the golden generatorEngineRef, and keeps an equal one',
        () {
          // Mutation: let the merge replace the golden generatorEngineRef,
          // and a merge from another commit relabels every earlier entry.
          const String otherCommit = '0123456789abcdef0123456789abcdef01234567';
          final Map<String, Object?> recorded = <String, Object?>{
            ...goldenWith(committed),
            'generatorEngineRef': otherCommit,
          };
          expect(
            () => mergeReferenceDefaultOptions(
              golden: recorded,
              rendered: rendered,
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'the rendered file comes from $referenceCommit, and the '
                    'golden from $otherCommit',
              ),
            ),
          );
          final Map<String, Object?> merged = mergeReferenceDefaultOptions(
            golden: <String, Object?>{
              ...goldenWith(committed),
              'generatorEngineRef': referenceCommit,
            },
            rendered: <String, Object?>{
              ...rendered,
              'referenceCommit': ' $referenceCommit\n',
            },
          );
          expect(merged['generatorEngineRef'], referenceCommit);
          expect(merged['entryCount'], committed.length + 2);
        },
      );

      test('the merge refuses a rendered map that holds an existing key', () {
        // Mutation: let the merge overwrite an existing key, and the rendered
        // map replaces the committed 0.2.1 entry.
        final Map<String, Object?> rewriting = <String, Object?>{
          ...rendered,
          'keys': <String, Object?>{
            'corpus/extensions/new.md': '<p>ext new</p>\n',
            'corpus/security/t.md': '<p>sec t rendered elsewhere</p>\n',
          },
        };
        expect(
          () => mergeReferenceDefaultOptions(
            golden: goldenWith(committed),
            rendered: rewriting,
          ),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              'an existing entry is never rewritten: corpus/security/t.md',
            ),
          ),
        );
      });

      test(
        'the merge refuses when a check output differs from the committed golden, or when no key was checked',
        () {
          // Mutation: skip the check comparison, and output rendered by a
          // checkout other than the golden's merges.
          final Map<String, Object?> drifted = <String, Object?>{
            ...rendered,
            'check': <String, Object?>{
              'corpus/extensions/a.md': '<p>ext a</p>\n',
              'corpus/security/s.md': '<p>sec s, another engine</p>\n',
            },
          };
          expect(
            () => mergeReferenceDefaultOptions(
              golden: goldenWith(committed),
              rendered: drifted,
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'reference output differs from the committed golden for '
                    'corpus/security/s.md',
              ),
            ),
          );
          // Mutation: accept an empty check map, and a rendered file that
          // proves nothing about its reference merges.
          expect(
            () => mergeReferenceDefaultOptions(
              golden: goldenWith(committed),
              rendered: <String, Object?>{
                ...rendered,
                'check': <String, Object?>{},
              },
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'the rendered file checks no committed key',
              ),
            ),
          );
          expect(
            () => mergeReferenceDefaultOptions(
              golden: goldenWith(committed),
              rendered: <String, Object?>{
                ...rendered,
                'check': <String, Object?>{
                  'corpus/extensions/new.md': '<p>ext new</p>\n',
                },
              },
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'check key has no committed golden entry: '
                    'corpus/extensions/new.md',
              ),
            ),
          );
          expect(
            () => mergeReferenceDefaultOptions(
              golden: goldenWith(committed),
              rendered: <String, Object?>{
                'keys': rendered['keys'],
                'check': rendered['check'],
              },
            ),
            throwsA(
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                'the rendered file has no referenceCommit',
              ),
            ),
          );
        },
      );

      test(
        'the merge file wrapper writes the committed golden back byte for byte apart from the merged fields',
        () {
          // Mutation: encode the golden without the indent or without the
          // U+FFFD escape, and the committed golden does not round-trip.
          final String committedText = File(
            '$repoRoot/$defaultOptionsGoldenPath',
          ).readAsStringSync();
          final Map<String, Object?> rawGolden =
              jsonDecode(committedText) as Map<String, Object?>;
          expect(encodeDefaultOptionsGolden(rawGolden), committedText);

          final Map<String, Object?> outputs =
              rawGolden['outputs']! as Map<String, Object?>;
          final String checkKey = outputs.keys.first;
          final Directory temp = Directory.systemTemp.createTempSync(
            'golden_merge_test_',
          );
          try {
            final File goldenFile = File('${temp.path}/golden.json');
            goldenFile.writeAsStringSync(committedText);
            final File renderedFile = File('${temp.path}/rendered.json');
            renderedFile.writeAsStringSync(
              jsonEncode(<String, Object?>{
                'keys': <String, Object?>{
                  'corpus/extensions/zz-added.md': '<p>added</p>\n',
                },
                'check': <String, Object?>{checkKey: outputs[checkKey]},
                'referenceCommit': referenceCommit,
              }),
            );
            final ({int added, int entryCount, String generatorEngineRef})
            result = mergeReferenceDefaultOptionsFile(
              workspaceRoot: repoRoot,
              goldenPath: goldenFile.path,
              renderedPath: renderedFile.path,
            );
            expect(result, (
              added: 1,
              entryCount: outputs.length + 1,
              generatorEngineRef: referenceCommit,
            ));
            final String writtenText = goldenFile.readAsStringSync();
            expect(
              writtenText,
              encodeDefaultOptionsGolden(
                mergeReferenceDefaultOptions(
                  golden: rawGolden,
                  rendered:
                      jsonDecode(renderedFile.readAsStringSync())
                          as Map<String, Object?>,
                ),
              ),
            );
            final Map<String, Object?> written =
                jsonDecode(writtenText) as Map<String, Object?>;
            expect(written['entryCount'], outputs.length + 1);
            expect(written['generatorEngineRef'], referenceCommit);
          } finally {
            temp.deleteSync(recursive: true);
          }
        },
      );
    });

    test(
      'evaluateRelativeBaselineChecks uses strictly relative ratios, fails on unbaselined workloads when enforced, and respects host idle check',
      () {
        // Mutation: round maxAllowedMedianUs to 0.01 us (0.12 us step), ignore unbaselinedIds, or enforce on a busy host.
        final Map<String, Object?> baselineJson = <String, Object?>{
          'hardware': <String, Object?>{
            'cpuBrand': 'Apple M4',
            'arch': 'arm64',
            'os': 'macos',
            'executionMode': 'aot-exe',
          },
          'benchmarks': <Object?>[
            <String, Object?>{
              'id': 'streaming_llm_50_chunks_per_chunk',
              'medianUs': 0.83,
            },
          ],
        };

        // 0.83 * 1.15 = 0.9545 exactly (would fail if truncated to 0.95 / +0.12 us!).
        final _GateReport exactPass = evaluateRelativeBaselineChecks(
          measuredMediansUs: <String, double>{
            'streaming_llm_50_chunks_per_chunk': 0.954,
          },
          baselineJson: baselineJson,
          currentCpuBrand: 'Apple M4',
          currentArch: 'arm64',
          currentOs: 'macos',
          currentExecutionMode: 'aot-exe',
          currentHostIsIdle: true,
          tolerance: 0.15,
        );
        expect(exactPass.reportOnly, isFalse);
        expect(exactPass.passed, isTrue);

        // 0.96 us (+15.66%) exceeds 15% relative ceiling and fails on idle matching host.
        final _GateReport relativeBreach = evaluateRelativeBaselineChecks(
          measuredMediansUs: <String, double>{
            'streaming_llm_50_chunks_per_chunk': 0.96,
          },
          baselineJson: baselineJson,
          currentCpuBrand: 'Apple M4',
          currentArch: 'arm64',
          currentOs: 'macos',
          currentExecutionMode: 'aot-exe',
          currentHostIsIdle: true,
          tolerance: 0.15,
        );
        expect(relativeBreach.passed, isFalse);

        // Unbaselined workload fails when enforced (reportOnly == false).
        final _GateReport unbaselinedEnforced = evaluateRelativeBaselineChecks(
          measuredMediansUs: <String, double>{
            'streaming_llm_50_chunks_per_chunk': 0.83,
            'html_heavy_readme_parse_and_html': 1200.0,
          },
          baselineJson: baselineJson,
          currentCpuBrand: 'Apple M4',
          currentArch: 'arm64',
          currentOs: 'macos',
          currentExecutionMode: 'aot-exe',
          currentHostIsIdle: true,
        );
        expect(
          unbaselinedEnforced.unbaselinedIds,
          contains('html_heavy_readme_parse_and_html'),
        );
        expect(unbaselinedEnforced.passed, isFalse);

        // Busy host (currentHostIsIdle: false) switches to reportOnly unless enforceRelative is set.
        final _GateReport busyHost = evaluateRelativeBaselineChecks(
          measuredMediansUs: <String, double>{
            'streaming_llm_50_chunks_per_chunk': 1.50,
          },
          baselineJson: baselineJson,
          currentCpuBrand: 'Apple M4',
          currentArch: 'arm64',
          currentOs: 'macos',
          currentExecutionMode: 'aot-exe',
          currentHostIsIdle: false,
          currentLoadAvg1m: 7.2,
        );
        expect(busyHost.reportOnly, isTrue);
        expect(busyHost.passed, isTrue);
      },
    );

    test(
      'runBenchmarkWorkloads builds each workload fixture only after the previous workload finishes',
      () {
        // Mutation: build all fixtures upfront again.
        final List<String> events = <String>[];
        final List<String> builtIds = <String>[];
        final Map<String, int> runCounts = <String, int>{
          'stub_1': 0,
          'stub_2': 0,
          'stub_3': 0,
        };
        const Map<String, int> expectedTotalRuns = <String, int>{
          'stub_1': 6, // (1 warmup + 2 samples) * 2 batchIterations
          'stub_2': 6, // (1 warmup + 2 samples) * 2 batchIterations
          'stub_3': 2, // (0 warmup + 2 samples) * 1 batchIteration
        };

        BenchmarkWorkload makeStub({
          required String id,
          required String? previousId,
          required int warmupSamples,
          required int samples,
          required int batchIterations,
        }) {
          return BenchmarkWorkload(
            id: id,
            label: id,
            warmupSamples: warmupSamples,
            samples: samples,
            batchIterations: batchIterations,
            buildFixture: () {
              if (previousId != null) {
                expect(
                  runCounts[previousId],
                  expectedTotalRuns[previousId],
                  reason:
                      '$id built its fixture before $previousId finished all iterations.',
                );
              }
              expect(builtIds, isNot(contains(id)));
              builtIds.add(id);
              events.add('build:$id');
              final String fixturePayload = '$id-payload';
              return PreparedBenchmarkWorkload(
                description: 'Stub $id',
                payloadBytes: fixturePayload.length,
                lineCount: 1,
                operation: () {
                  expect(
                    builtIds.last,
                    id,
                    reason:
                        'A subsequent workload built its fixture while $id was still running.',
                  );
                  final int nextCount = (runCounts[id] ?? 0) + 1;
                  runCounts[id] = nextCount;
                  events.add('run:$id:$nextCount');
                  return fixturePayload.length;
                },
              );
            },
          );
        }

        final List<BenchmarkWorkload> stubs = <BenchmarkWorkload>[
          makeStub(
            id: 'stub_1',
            previousId: null,
            warmupSamples: 1,
            samples: 2,
            batchIterations: 2,
          ),
          makeStub(
            id: 'stub_2',
            previousId: 'stub_1',
            warmupSamples: 1,
            samples: 2,
            batchIterations: 2,
          ),
          makeStub(
            id: 'stub_3',
            previousId: 'stub_2',
            warmupSamples: 0,
            samples: 2,
            batchIterations: 1,
          ),
        ];

        expect(builtIds, isEmpty);
        expect(events, isEmpty);

        final List<BenchmarkResult> results = runBenchmarkWorkloads(stubs);
        expect(results.map((BenchmarkResult r) => r.id).toList(), <String>[
          'stub_1',
          'stub_2',
          'stub_3',
        ]);
        expect(events, <String>[
          'build:stub_1',
          'run:stub_1:1',
          'run:stub_1:2',
          'run:stub_1:3',
          'run:stub_1:4',
          'run:stub_1:5',
          'run:stub_1:6',
          'build:stub_2',
          'run:stub_2:1',
          'run:stub_2:2',
          'run:stub_2:3',
          'run:stub_2:4',
          'run:stub_2:5',
          'run:stub_2:6',
          'build:stub_3',
          'run:stub_3:1',
          'run:stub_3:2',
        ]);

        // Verify the production suite descriptor list also defers every
        // workload's buildFixture until the preceding workload finishes, and
        // warms each isolated workload in --tiny mode before timed sampling.
        final List<String> suiteLifecycle = <String>[];
        final List<BenchmarkWorkload> rawSuite = buildSuiteWorkloads(
          tiny: true,
        );
        expect(rawSuite.length, 27);
        for (final BenchmarkWorkload w in rawSuite) {
          expect(w.warmupSamples, greaterThanOrEqualTo(2));
          expect(w.samples, greaterThanOrEqualTo(3));
          expect(w.batchIterations, 1);
        }
        final List<BenchmarkWorkload> instrumentedSuite = <BenchmarkWorkload>[
          for (final BenchmarkWorkload w in rawSuite)
            BenchmarkWorkload(
              id: w.id,
              label: w.label,
              warmupSamples: w.warmupSamples,
              samples: w.samples,
              batchIterations: w.batchIterations,
              buildFixture: () {
                suiteLifecycle.add('build:${w.id}');
                final PreparedBenchmarkWorkload inner = w.buildFixture();
                int completedRuns = 0;
                final int totalRuns =
                    (w.warmupSamples + w.samples) * w.batchIterations;
                return PreparedBenchmarkWorkload(
                  description: inner.description,
                  payloadBytes: inner.payloadBytes,
                  lineCount: inner.lineCount,
                  unitDivisor: inner.unitDivisor,
                  throughputBytesPerUnit: inner.throughputBytesPerUnit,
                  operation: () {
                    final int value = inner.operation();
                    completedRuns++;
                    suiteLifecycle.add('run:${w.id}:$completedRuns/$totalRuns');
                    return value;
                  },
                );
              },
            ),
        ];
        expect(suiteLifecycle, isEmpty);
        final List<BenchmarkResult> suiteResults = runBenchmarkWorkloads(
          instrumentedSuite,
        );
        expect(suiteResults.length, 27);
        expect(suiteLifecycle, <String>[
          for (final BenchmarkWorkload w in rawSuite) ...<String>[
            'build:${w.id}',
            for (
              int r = 1;
              r <= (w.warmupSamples + w.samples) * w.batchIterations;
              r++
            )
              'run:${w.id}:$r/${(w.warmupSamples + w.samples) * w.batchIterations}',
          ],
        ]);
      },
    );

    test('buildSuiteWorkloads includes the fourteen resolveHtml preset rows '
        'with sanity ceilings', () {
      // Mutation: delete one per-row ceiling entry, or drop github_comment.
      const List<String> expectedIds = <String>[
        'github_html_heavy_readme_parse_and_html',
        'github_showcase_parse_and_html',
        'github_div_wrapped_readme_parse_and_html',
        'github_unclosed_cell_list_parse_and_html',
        'github_stray_bold_block_parse_and_html',
        'github_stray_bold_block_stream_200_chunks',
        'github_div_paragraphs_mid_edit_incremental',
        'github_comment_html_heavy_readme_parse_and_html',
        'github_comment_showcase_parse_and_html',
        'github_comment_div_wrapped_readme_parse_and_html',
        'github_comment_unclosed_cell_list_parse_and_html',
        'github_comment_stray_bold_block_parse_and_html',
        'github_comment_stray_bold_block_stream_200_chunks',
        'github_comment_div_paragraphs_mid_edit_incremental',
      ];
      final List<String> suiteIds = buildSuiteWorkloads()
          .map((BenchmarkWorkload w) => w.id)
          .toList();
      final Map<String, double> ceilings = benchmarkSanityCeilingsUs;
      for (final String id in expectedIds) {
        expect(
          suiteIds.where((String candidate) => candidate == id).length,
          1,
          reason: id,
        );
      }
      for (final String id in suiteIds) {
        expect(ceilings.containsKey(id), isTrue, reason: id);
        expect(ceilings[id], greaterThan(0.0), reason: id);
      }
    });

    test('resolveHtml parse_and_html rows measure preset toHtml lengths', () {
      // Mutation: swap _resolveHtmlBenchPresets options, or use blocks.length.
      const MarkdownEngine githubEngine = MarkdownEngine(
        defaultOptions: MarkdownOptions.github(),
      );
      const MarkdownEngine githubCommentEngine = MarkdownEngine(
        defaultOptions: MarkdownOptions.githubComment(),
      );
      final Map<String, String> documentsBySuffix = <String, String>{
        'html_heavy_readme_parse_and_html': buildHtmlHeavyReadmeDocument(),
        'showcase_parse_and_html': readRepoFile('doc/SHOWCASE.md'),
        'div_wrapped_readme_parse_and_html': buildDivWrappedReadmeDocument(),
        'unclosed_cell_list_parse_and_html': buildUnclosedCellListDocument(),
        'stray_bold_block_parse_and_html': buildStrayBoldBlockDocument(),
      };
      expect(
        documentsBySuffix.values.any(
          (String doc) =>
              githubEngine.parse(doc).toHtml().length !=
              githubCommentEngine.parse(doc).toHtml().length,
        ),
        isTrue,
      );
      final List<BenchmarkWorkload> suite = buildSuiteWorkloads(tiny: true);
      final List<BenchmarkWorkload> parseWorkloads = suite
          .where(
            (BenchmarkWorkload w) =>
                w.id.startsWith('github_') && w.id.endsWith('_parse_and_html'),
          )
          .toList();
      expect(parseWorkloads, hasLength(10));
      for (final BenchmarkWorkload workload in parseWorkloads) {
        final bool isComment = workload.id.startsWith('github_comment_');
        final MarkdownEngine expectedEngine = isComment
            ? githubCommentEngine
            : githubEngine;
        final String suffix = isComment
            ? workload.id.substring('github_comment_'.length)
            : workload.id.substring('github_'.length);
        final String? doc = documentsBySuffix[suffix];
        expect(doc, isNotNull, reason: workload.id);
        final PreparedBenchmarkWorkload prepared = workload.buildFixture();
        expect(
          prepared.operation(),
          expectedEngine.parse(doc!).toHtml().length,
          reason: workload.id,
        );
      }
    });

    test('resolveHtml streaming rows set unitDivisor to 200 chunks', () {
      // Mutation: set chunkCount = 50 on the stray-bold streaming fixture.
      final List<BenchmarkWorkload> suite = buildSuiteWorkloads(tiny: true);
      final List<BenchmarkWorkload> streamWorkloads = suite
          .where(
            (BenchmarkWorkload w) =>
                w.id.endsWith('_stray_bold_block_stream_200_chunks'),
          )
          .toList();
      expect(
        streamWorkloads.map((BenchmarkWorkload w) => w.id).toList(),
        <String>[
          'github_stray_bold_block_stream_200_chunks',
          'github_comment_stray_bold_block_stream_200_chunks',
        ],
      );
      for (final BenchmarkWorkload workload in streamWorkloads) {
        final PreparedBenchmarkWorkload prepared = workload.buildFixture();
        expect(prepared.unitDivisor, 200, reason: workload.id);
      }
    });

    test('resolveHtml benchmark document builders hold their named HTML shapes '
        'under MarkdownOptions.github()', () {
      // Mutation: drop ..writeln() between paragraphs or drop closing </div>.
      const MarkdownEngine engine = MarkdownEngine(
        defaultOptions: MarkdownOptions.github(),
      );

      final String divWrappedSource = buildDivWrappedReadmeDocument();
      final MarkdownDocument divWrappedDoc = engine.parse(divWrappedSource);
      expect(divWrappedDoc.source.startsWith('<div>\n\n'), isTrue);
      expect(divWrappedDoc.source.endsWith('\n\n</div>\n'), isTrue);
      expect(divWrappedDoc.blocks, isNotEmpty);

      final String divParagraphsSource = buildDivParagraphsDocument();
      final MarkdownDocument divParagraphsDoc = engine.parse(
        divParagraphsSource,
      );
      expect(divParagraphsDoc.source.startsWith('<div>\n\n'), isTrue);
      expect(divParagraphsDoc.source.endsWith('\n\n</div>\n'), isTrue);
      final List<String> paragraphLines = divParagraphsDoc.source.split('\n');
      final int paragraphLineCount = paragraphLines
          .where((String line) => line.startsWith('Paragraph '))
          .length;
      expect(paragraphLineCount, 1000);
      for (int i = 1; i < paragraphLines.length; i++) {
        expect(
          paragraphLines[i - 1].isNotEmpty && paragraphLines[i].isNotEmpty,
          isFalse,
          reason: 'line $i',
        );
      }

      final String unclosedCellSource = buildUnclosedCellListDocument();
      final MarkdownDocument unclosedCellDoc = engine.parse(unclosedCellSource);
      // The cell left open in the first item takes in the rest of the
      // document, so the list is the one top-level block.
      expect(unclosedCellDoc.blocks, hasLength(1));
      expect(unclosedCellDoc.blocks.first, isA<ListNode>());
      final ListNode firstList = unclosedCellDoc.blocks.first as ListNode;
      final ListItemNode firstItem = firstList.items.first;
      final String firstItemSource = unclosedCellDoc.source.substring(
        firstItem.span.startOffset,
        firstItem.span.endOffset,
      );
      expect(firstItemSource, contains('<td>'));
      expect(firstItemSource, isNot(contains('</td>')));

      final String strayBoldSource = buildStrayBoldBlockDocument();
      final MarkdownDocument strayBoldDoc = engine.parse(strayBoldSource);
      // The `<b>` the first HTML block leaves open applies to every later
      // block, each its own top-level block.
      expect(strayBoldDoc.blocks.length, greaterThan(1));
      expect(strayBoldSource.trimLeft(), startsWith('<b>'));
      expect(strayBoldSource, isNot(contains('</b>')));
      expect(strayBoldDoc.toHtml(), startsWith('<b>'));
    });

    test(
      'doc/COVERAGE.md matches computeCoverageMarkdown from live evaluation',
      () {
        // Mutation: commit hand-edited or stale pending-capture rows in doc/COVERAGE.md.
        final String committedCoverage = File(
          '$repoRoot/doc/COVERAGE.md',
        ).readAsStringSync();
        final String expectedCoverage = computeCoverageMarkdown(
          workspaceRoot: repoRoot,
        );
        expect(committedCoverage, expectedCoverage);
        expect(committedCoverage.contains('pending capture'), isFalse);
      },
    );

    test(
      'CLI gate entrypoints (verify_spec, check_api_diff, benchmark_suite, sync_reference) exit 0 when green and non-zero when broken',
      () {
        // Mutation: delete exitCode = 1 in verify_spec.dart, check_api_diff.dart, benchmark_suite.dart, or sync_reference.dart.
        final Directory temp = Directory.systemTemp.createTempSync(
          'cli_gates_subprocess_test_',
        );
        try {
          // 1. verify_spec.dart: passes on --suite=extensions --strict, fails on --github when a fixture mismatches.
          final ProcessResult specOk = _runDart(repoRoot, <String>[
            '$repoRoot/tool/verify_spec.dart',
            '--suite=extensions',
            '--strict',
            '--workspace-root=$repoRoot',
          ]);
          expect(specOk.exitCode, 0, reason: '${specOk.stderr}');

          final ProcessResult specGreen = _runDart(repoRoot, <String>[
            '$repoRoot/tool/verify_spec.dart',
            '--github',
            '--workspace-root=$repoRoot',
          ]);
          expect(specGreen.exitCode, 0, reason: '${specGreen.stdout}');

          final Map<String, Object?> specBrokenJson =
              jsonDecode(
                    File(
                      '$repoRoot/corpus/github/manifest.json',
                    ).readAsStringSync(),
                  )
                  as Map<String, Object?>;
          final List<Object?> specBrokenFixtures =
              specBrokenJson['fixtures'] as List<Object?>;
          for (final Object? entry in specBrokenFixtures) {
            final Map<String, Object?> fixture = entry as Map<String, Object?>;
            if (fixture['id'] == 'emoji-gemoji-sparkles') {
              fixture['recordedException'] = 'forced';
              fixture['expectedEngineSha256'] = '0' * 64;
            }
          }
          final File specBrokenFile = File('${temp.path}/manifest.json')
            ..writeAsStringSync(jsonEncode(specBrokenJson));
          final ProcessResult specFail = _runDart(repoRoot, <String>[
            '$repoRoot/tool/verify_spec.dart',
            '--github',
            '--workspace-root=$repoRoot',
            '--manifest=${specBrokenFile.path}',
          ]);
          expect(specFail.exitCode, isNot(0));

          // 2. check_api_diff.dart: passes on live baseline, fails when baseline demands a missing symbol.
          final ProcessResult apiOk = _runDart(repoRoot, <String>[
            '$repoRoot/tool/check_api_diff.dart',
            '--workspace-root=$repoRoot',
            '--no-dart-apitool',
          ]);
          expect(apiOk.exitCode, 0, reason: '${apiOk.stderr}');

          final String rawBaseApi = File(
            '$repoRoot/tool/api_baseline_0.2.1.json',
          ).readAsStringSync();
          final Map<String, Object?> baseApiJson =
              jsonDecode(rawBaseApi) as Map<String, Object?>;
          final Map<String, Object?> pkgsJson = Map<String, Object?>.of(
            baseApiJson['packages'] as Map<String, Object?>,
          );
          final Map<String, Object?> corePkgJson = Map<String, Object?>.of(
            pkgsJson['markdown_engine'] as Map<String, Object?>,
          );
          final List<Object?> prevExports =
              corePkgJson['exports'] as List<Object?>;
          corePkgJson['exports'] = <Object?>[
            ...prevExports,
            'MissingSymbolFromBaseline',
          ];
          pkgsJson['markdown_engine'] = corePkgJson;
          final File brokenApiFile = File('${temp.path}/broken_api.json');
          brokenApiFile.writeAsStringSync(
            jsonEncode(<String, Object?>{...baseApiJson, 'packages': pkgsJson}),
          );
          final ProcessResult apiFail = _runDart(repoRoot, <String>[
            '$repoRoot/tool/check_api_diff.dart',
            '--workspace-root=$repoRoot',
            '--baseline=${brokenApiFile.path}',
            '--no-dart-apitool',
          ]);
          expect(apiFail.exitCode, isNot(0));

          // 3. benchmark_suite.dart: passes when no limit on a timing can be
          //    missed, and fails when every sanity ceiling is 0 and when
          //    --enforce-relative runs against an impossible 0.0001 us
          //    baseline. The arguments decide each result: a --tiny run takes
          //    a few unoptimized samples, which say nothing about the
          //    ceilings of the real gate.
          ProcessResult runTinyBench(List<String> limits) =>
              _runDart(repoRoot, <String>[
                '$repoRoot/tool/benchmark_suite.dart',
                '--no-aot',
                '--tiny',
                '--check-regressions',
                '--min-incremental-speedup=0',
                ...limits,
              ]);
          List<String> failedChecks(ProcessResult run) => <String>[
            for (final String line in LineSplitter.split('${run.stdout}'))
              if (line.contains('[FAIL]')) line.trim(),
          ];

          final ProcessResult benchOk = runTinyBench(<String>[
            '--tolerance=1e9',
            '--relative-report-only',
            '--baseline=$repoRoot/tool/benchmark_baseline.json',
          ]);
          expect(
            benchOk.exitCode,
            0,
            reason: 'stdout:\n${benchOk.stdout}\nstderr:\n${benchOk.stderr}',
          );
          expect(benchOk.stdout, contains('[PASS] small_doc_parse_and_html: '));

          final ProcessResult benchOverCeiling = runTinyBench(<String>[
            '--tolerance=0',
            '--relative-report-only',
            '--baseline=$repoRoot/tool/benchmark_baseline.json',
          ]);
          expect(benchOverCeiling.exitCode, 1);
          expect(
            failedChecks(benchOverCeiling),
            contains(startsWith('[FAIL] small_doc_parse_and_html: ')),
          );
          expect(failedChecks(benchOverCeiling), everyElement(contains('<= ')));

          final File impossibleBenchBaseline = File(
            '${temp.path}/impossible_bench.json',
          );
          impossibleBenchBaseline.writeAsStringSync(
            jsonEncode(<String, Object?>{
              'hardware': <String, Object?>{
                'cpuBrand': 'Synthetic',
                'arch': 'arm64',
                'os': 'macos',
                'executionMode': 'jit',
              },
              'benchmarks': <Object?>[
                <String, Object?>{
                  'id': 'small_doc_parse_and_html',
                  'medianUs': 0.0001,
                },
              ],
            }),
          );
          final ProcessResult benchFail = runTinyBench(<String>[
            '--tolerance=1e9',
            '--enforce-relative',
            '--baseline=${impossibleBenchBaseline.path}',
          ]);
          expect(benchFail.exitCode, 1);
          expect(
            failedChecks(benchFail),
            contains(
              allOf(
                startsWith('[FAIL] small_doc_parse_and_html: '),
                contains(' vs '),
              ),
            ),
          );

          // 4. sync_reference.dart --verify --require-github-captured:
          //    passes when spec + GitHub hashes match, fails when manifest is corrupt, and checks live workspace.
          final GithubCorpusManifest liveManifest = loadGithubCorpusManifest(
            manifestPath,
          );
          final Map<String, GithubCorpusFixture> liveById = _fixturesById(
            liveManifest,
          );
          final GithubCorpusFixture upToDateFixture =
              liveById['heading-slug-empty']!;
          final GithubCorpusManifest okSubManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'Single verified fixture',
            fixtures: <GithubCorpusFixture>[upToDateFixture],
          );
          final File okManifestFile = File('${temp.path}/ok_manifest.json');
          saveGithubCorpusManifest(okManifestFile.path, okSubManifest);
          final String liveRefText = File(
            '$repoRoot/REFERENCE.md',
          ).readAsStringSync();
          final File okRefFile = File('${temp.path}/ok_REFERENCE.md');
          okRefFile.writeAsStringSync(
            updateReferenceMarkdownGithubSection(liveRefText, okSubManifest),
          );
          final ProcessResult syncOk = _runDart(repoRoot, <String>[
            '$repoRoot/tool/sync_reference.dart',
            '--verify',
            '--require-github-captured',
            '--workspace-root=$repoRoot',
            '--reference=${okRefFile.path}',
            '--manifest=${okManifestFile.path}',
          ]);
          expect(syncOk.exitCode, 0, reason: '${syncOk.stderr}');

          final File brokenManifest = File('${temp.path}/broken_manifest.json');
          brokenManifest.writeAsStringSync(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'description': 'Broken',
              'fixtures': <Object?>[],
            }),
          );
          final ProcessResult syncFail = _runDart(repoRoot, <String>[
            '$repoRoot/tool/sync_reference.dart',
            '--verify',
            '--require-github-captured',
            '--workspace-root=$repoRoot',
            '--manifest=${brokenManifest.path}',
          ]);
          expect(syncFail.exitCode, isNot(0));

          final ProcessResult syncLive = _runDart(repoRoot, <String>[
            '$repoRoot/tool/sync_reference.dart',
            '--verify',
            '--require-github-captured',
            '--workspace-root=$repoRoot',
          ]);
          expect(syncLive.exitCode, 0, reason: '${syncLive.stderr}');
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'capture_github_corpus CLI resolves --capture-repo, MARKDOWN_ENGINE_CAPTURE_REPO fallback, --capture-folder, and --dry-run errors',
      () {
        // Mutations: drop the --capture-repo parse (red); drop the MARKDOWN_ENGINE_CAPTURE_REPO environment fallback (red); drop the --capture-folder pass-through (red).
        final Directory temp = Directory.systemTemp.createTempSync(
          'capture_cli_subprocess_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);
          File('$inDir/cli-sample.md').writeAsStringSync('# CLI capture\n');
          final File expectedFile = File('$outDir/cli-sample.html');
          final String tempManifestPath =
              '${temp.path}/corpus/github/manifest.json';
          const GithubCorpusManifest initialManifest = GithubCorpusManifest(
            schemaVersion: 1,
            description: 'CLI test',
            fixtures: <GithubCorpusFixture>[
              GithubCorpusFixture(
                id: 'cli-sample',
                mode: 'file',
                authority: 'github',
                section: 'syntax',
                targetCard: 'html-stream',
                inputPath: 'corpus/github/inputs/cli-sample.md',
                expectedPath: 'corpus/github/expected/cli-sample.html',
                differenceIds: <String>[],
                description: 'CLI file-view fixture.',
              ),
            ],
          );

          final File logFile = File('${temp.path}/cli_gh.log');
          final File fakeGh = File('${temp.path}/fake_cli_gh.sh')
            ..writeAsStringSync(
              '#!/bin/sh\n'
              'set -eu\n'
              'LOG_FILE="${logFile.path}"\n'
              'first=1\n'
              'for a in "\$@"; do\n'
              '  if [ "\$first" -eq 1 ]; then\n'
              '    printf "%s" "\$a" >> "\$LOG_FILE"\n'
              '    first=0\n'
              '  else\n'
              '    printf "\\t%s" "\$a" >> "\$LOG_FILE"\n'
              '  fi\n'
              'done\n'
              'printf "\\n" >> "\$LOG_FILE"\n'
              'is_put=0\n'
              'is_html=0\n'
              'for arg in "\$@"; do\n'
              '  if [ "\$arg" = "PUT" ]; then is_put=1; fi\n'
              '  if [ "\$arg" = "Accept: application/vnd.github.html" ]; then is_html=1; fi\n'
              'done\n'
              'if [ "\$is_put" -eq 1 ]; then\n'
              '  printf \'{"content":{"sha":"abc"}}\\n\'\n'
              '  exit 0\n'
              'fi\n'
              'if [ "\$is_html" -eq 1 ]; then\n'
              '  printf "<p>cli-captured</p>\\n"\n'
              '  exit 0\n'
              'fi\n'
              'echo "gh: Not Found (HTTP 404)" >&2\n'
              'exit 1\n',
            );
          Process.runSync('chmod', <String>['+x', fakeGh.path]);

          void resetCliWorkspace() {
            saveGithubCorpusManifest(tempManifestPath, initialManifest);
            if (expectedFile.existsSync()) {
              expectedFile.deleteSync();
            }
            if (logFile.existsSync()) {
              logFile.deleteSync();
            }
          }

          ProcessResult runCaptureCli(
            List<String> extraArgs, {
            required String envRepo,
          }) {
            return Process.runSync(
              Platform.resolvedExecutable,
              <String>[
                '--packages=$repoRoot/.dart_tool/package_config.json',
                '$repoRoot/tool/capture_github_corpus.dart',
                '--manifest=$tempManifestPath',
                '--gh-bin=${fakeGh.path}',
                '--no-update-reference',
                ...extraArgs,
              ],
              workingDirectory: temp.path,
              environment: <String, String>{
                'MARKDOWN_ENGINE_CAPTURE_REPO': envRepo,
              },
            );
          }

          resetCliWorkspace();
          final ProcessResult flagRun = runCaptureCli(const <String>[
            '--capture-repo=example-owner/example-captures',
            '--capture-folder=engine-corpus',
          ], envRepo: '');
          expect(
            flagRun.exitCode,
            0,
            reason: 'stdout:\n${flagRun.stdout}\nstderr:\n${flagRun.stderr}',
          );
          final List<List<String>> flagCalls = logFile
              .readAsLinesSync()
              .map((String l) => l.split('\t'))
              .toList();
          expect(flagCalls, hasLength(3));
          const String expectedFlagEndpoint =
              'repos/example-owner/example-captures/contents/engine-corpus/cli-sample.md';
          expect(flagCalls[0], <String>['api', expectedFlagEndpoint]);
          expect(flagCalls[1][3], expectedFlagEndpoint);
          expect(flagCalls[2][1], expectedFlagEndpoint);

          resetCliWorkspace();
          final ProcessResult envRun = runCaptureCli(
            const <String>[],
            envRepo: 'example-owner/env-captures',
          );
          expect(
            envRun.exitCode,
            0,
            reason: 'stdout:\n${envRun.stdout}\nstderr:\n${envRun.stderr}',
          );
          final List<List<String>> envCalls = logFile
              .readAsLinesSync()
              .map((String l) => l.split('\t'))
              .toList();
          expect(envCalls, hasLength(3));
          const String expectedEnvEndpoint =
              'repos/example-owner/env-captures/contents/corpus/cli-sample.md';
          expect(envCalls[0], <String>['api', expectedEnvEndpoint]);
          expect(envCalls[1][3], expectedEnvEndpoint);
          expect(envCalls[2][1], expectedEnvEndpoint);

          resetCliWorkspace();
          final ProcessResult dryMissingRepoRun = runCaptureCli(const <String>[
            '--dry-run',
          ], envRepo: '');
          expect(dryMissingRepoRun.exitCode, isNot(0));
          expect(
            '${dryMissingRepoRun.stdout}\n${dryMissingRepoRun.stderr}',
            contains('--capture-repo'),
          );
          expect(logFile.existsSync(), isFalse);
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );
  });

  group('GitHub presets drive the corpus gate', () {
    // Mutation: swap the two presets in defaultOptionsForGithubFixture, map file to githubComment(), or return github() for an unknown mode or for markdown.
    test('the fixture mapping uses github() and githubComment()', () {
      final GithubCorpusManifest manifest = loadGithubCorpusManifest(
        manifestPath,
      );
      for (final GithubCorpusFixture f in manifest.fixtures) {
        expect(
          defaultOptionsForGithubFixture(f),
          f.mode == 'gfm'
              ? const MarkdownOptions.githubComment()
              : const MarkdownOptions.github(),
          reason: f.id,
        );
      }
      final GithubCorpusFixture fileFixture = manifest.fixtures.first.copyWith(
        mode: 'file',
        capturedMode: 'file',
      );
      expect(
        defaultOptionsForGithubFixture(fileFixture),
        const MarkdownOptions.github(),
      );
      for (final String badMode in <String>['bogus', 'markdown']) {
        final GithubCorpusFixture badFixture = manifest.fixtures.first.copyWith(
          mode: badMode,
          capturedMode: badMode,
        );
        expect(
          () => defaultOptionsForGithubFixture(badFixture),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.message.toString(),
              'message',
              allOf(
                contains(describeGithubCorpusModes()),
                contains('`file`, compared with `MarkdownOptions.github()`'),
              ),
            ),
          ),
          reason: badMode,
        );
      }
    });

    // Mutation: delete one recorded exception, or restore MarkdownOptions().
    test('the corpus is green with 372 passed and 24 recorded exceptions', () {
      final GithubCorpusEvaluation e = evaluateGithubCorpus(
        manifestPath: manifestPath,
        workspaceRoot: repoRoot,
      );
      expect(e.failures.map((GithubFixtureFailure f) => f.id), isEmpty);
      expect(e.isGreen, isTrue);
      expect(e.failed, 0);
      expect(e.uncaptured, 0);
      expect(e.passed, 372);
      expect(e.recordedExceptions, 24);
    });

    // Mutation: add an exception with neither engine HTML nor a digest.
    test('every exception has a reason and exactly one engine output', () {
      final GithubCorpusManifest manifest = loadGithubCorpusManifest(
        manifestPath,
      );
      for (final GithubCorpusFixture f in manifest.fixtures.where(
        (GithubCorpusFixture f) => f.recordedException != null,
      )) {
        expect(f.recordedException!.trim(), isNotEmpty, reason: f.id);
        expect(
          (f.expectedEngineHtml != null ? 1 : 0) +
              (f.expectedEngineSha256 != null ? 1 : 0),
          1,
          reason: f.id,
        );
      }
    });

    // Mutation: skip the digest comparison in the evaluator.
    test('a digest-form exception passes and a changed digest fails', () {
      final Directory temp = Directory.systemTemp.createTempSync('sha_exc_');
      try {
        final Map<String, Object?> json =
            jsonDecode(File(manifestPath).readAsStringSync())
                as Map<String, Object?>;
        // One exception written in the digest form, then the same with its
        // digest changed.
        const String id = 'heading-slug-empty';
        Map<String, Object?>? fixture;
        for (final Object? e in json['fixtures'] as List<Object?>) {
          final Map<String, Object?> f = e as Map<String, Object?>;
          if (f['id'] == id) {
            fixture = f;
          }
        }
        final String engineHtml =
            fixture!.remove('expectedEngineHtml')! as String;
        fixture['expectedEngineSha256'] = sha256Utf8(
          normalizeGithubHtmlForComparison(
            engineHtml,
            mode: fixture['mode']! as String,
          ),
        );
        final File digest = File('${temp.path}/digest.json')
          ..writeAsStringSync(jsonEncode(json));
        final GithubCorpusEvaluation passing = evaluateGithubCorpus(
          manifestPath: digest.path,
          workspaceRoot: repoRoot,
        );
        expect(passing.failed, 0);
        expect(passing.recordedExceptions, 24);
        fixture['expectedEngineSha256'] = '1' * 64;
        final File changed = File('${temp.path}/manifest.json')
          ..writeAsStringSync(jsonEncode(json));
        final GithubCorpusEvaluation e = evaluateGithubCorpus(
          manifestPath: changed.path,
          workspaceRoot: repoRoot,
        );
        expect(e.failed, 1);
        expect(e.failures.single.id, id);
        expect(e.failures.single.reason, 'recorded_exception_mismatch');
        expect(e.recordedExceptions, 23);
      } finally {
        temp.deleteSync(recursive: true);
      }
    });

    // Mutation: leave expectedEngineSha256 out of fromJson or toJson.
    test('the manifest round-trips the digest field', () {
      final GithubCorpusFixture base = loadGithubCorpusManifest(
        manifestPath,
      ).fixtures.first;
      expect(
        base.copyWith(expectedEngineSha256: 'abc').expectedEngineSha256,
        'abc',
      );
      final GithubCorpusFixture parsed = GithubCorpusFixture.fromJson(
        <String, Object?>{...base.toJson(), 'expectedEngineSha256': '2' * 64},
      );
      expect(parsed.expectedEngineSha256, '2' * 64);
      expect(parsed.toJson()['expectedEngineSha256'], '2' * 64);
    });

    // Mutation: apply the replacement to the whole string.
    test('rule 7a decodes quotes in text nodes only', () {
      String n(String h) =>
          normalizeGithubHtmlForComparison(h, mode: 'markdown');
      expect(n('<p>"q"</p>'), n('<p>&quot;q&quot;</p>'));
      expect(n('<a title="&quot;">x</a>'), contains('title="&quot;"'));
    });

    // Mutation: strip every `user-content-` id.
    test('rule 7b strips the prefix from footnote ids only', () {
      String n(String h) =>
          normalizeGithubHtmlForComparison(h, mode: 'markdown');
      expect(
        n(
          '<a href="#fn-1" id="user-content-fnref-1" data-footnote-ref="">1</a>',
        ),
        contains('id="fnref-1"'),
      );
      expect(n('<li id="user-content-fn-1">x</li>'), '<li id="fn-1">x</li>');
      expect(
        n('<h1 id="user-content-fn-1">t</h1>'),
        contains('id="user-content-fn-1"'),
      );
      expect(
        n('<a id="user-content-fn-2"></a>'),
        contains('id="user-content-fn-2"'),
      );
    });

    // Rule 7b hides this difference, so the engine's output is pinned: when
    // the footnote renderer prefixes ids, this test and the rule go together.
    test('toHtml writes footnote ids without the prefix', () {
      final String html = const MarkdownEngine()
          .parse('a[^1]\n\n[^1]: n\n', options: const MarkdownOptions.github())
          .toHtml();
      expect(html, contains('id="fnref-1"'));
      expect(html, contains('<li id="fn-1">'));
      expect(html, isNot(contains('user-content-fn')));
    });

    // Mutation: change a pin in the generator without the REFERENCE row.
    test('REFERENCE.md records the gemoji pins and the exceptions', () {
      final String reference = File(
        '$repoRoot/REFERENCE.md',
      ).readAsStringSync();
      expect(reference, contains('## Gemoji Emoji Table'));
      for (final String pin in <String>[
        gemojiTag,
        gemojiCommit,
        gemojiDbSha256,
        gemojiLicenseSha256,
        'b57e1122a1ecb7a76aeef9f54fed7e6f941688d6683852d5e4850374237cc7c9',
      ]) {
        expect(reference, contains(pin));
      }
      final GithubCorpusManifest manifest = loadGithubCorpusManifest(
        manifestPath,
      );
      for (final GithubCorpusFixture f in manifest.fixtures.where(
        (GithubCorpusFixture f) => f.recordedException != null,
      )) {
        expect(
          reference.substring(reference.indexOf('### Recorded Exceptions')),
          contains('| `${f.id}` | `${f.targetCard}` |'),
          reason: f.id,
        );
      }
    });
  });
}
