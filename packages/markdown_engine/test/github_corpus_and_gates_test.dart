import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import '../../../tool/src/benchmark_gate.dart';
import '../../../tool/src/benchmark_workloads.dart';
import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_corpus_capture.dart';
import '../../../tool/src/github_corpus_eval.dart';
import '../../../tool/src/github_html_normalizer.dart';
import '../../../tool/src/public_api_extractor.dart';
import '../../../tool/src/sha256.dart';

const String _fakeGhScript = r'''#!/bin/sh
input_file=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "--input" ]; then
    input_file="$arg"
  fi
  prev="$arg"
done
if grep -q '"mode":"gfm"' "$input_file"; then
  printf '<p dir="auto">Line one<br>\nLine two</p>\n'
else
  printf '<div class="markdown-heading" dir="auto"><h1 class="heading-element" dir="auto">Hello</h1><a id="user-content-hello" class="anchor" href="#hello"></a></div>\n'
fi
''';

const String _baseNodesSource = r'''
@immutable
sealed class BaseNode {
  const BaseNode();
  String describe();
}
@immutable
final class LeafNode extends BaseNode {
  const LeafNode({this.label = 'a'});
  final String label;
  @override
  String describe() => label;
}
final class Options {
  const Options({this.flag = true});
  final bool flag;
  Options copyWith({bool? flag}) => Options(flag: flag ?? this.flag);
}
''';

const String _sealedSubtypeNodesSource = r'''
@immutable
sealed class BaseNode {
  const BaseNode();
  String describe();
}
@immutable
final class LeafNode extends BaseNode {
  const LeafNode({this.label = 'a'});
  final String label;
  @override
  String describe() => label;
}
@immutable
final class ExtraNode extends BaseNode {
  const ExtraNode();
  @override
  String describe() => 'extra';
}
final class Options {
  const Options({this.flag = true});
  final bool flag;
  Options copyWith({bool? flag}) => Options(flag: flag ?? this.flag);
}
''';

const String _narrowedParamNodesSource = r'''
@immutable
sealed class BaseNode {
  const BaseNode();
  String describe();
}
@immutable
final class LeafNode extends BaseNode {
  const LeafNode({required this.label});
  final String label;
  @override
  String describe() => label;
}
final class Options {
  const Options({this.flag = true});
  final bool flag;
  Options copyWith({bool? flag}) => Options(flag: flag ?? this.flag);
}
''';

const String _additiveNodesSource = r'''
@immutable
sealed class BaseNode {
  const BaseNode();
  String describe();
}
@immutable
final class LeafNode extends BaseNode {
  const LeafNode({this.label = 'a', this.extra});
  final String label;
  final String? extra;
  @override
  String describe() => label;
}
final class Options {
  const Options({this.flag = true, this.github = false});
  const Options.github() : flag = true, github = true;
  final bool flag;
  final bool github;
  Options copyWith({bool? flag, bool? github}) => Options(flag: flag ?? this.flag);
}
final class Helper {
  const Helper();
}
''';

String _resolveWorkspaceRoot() {
  if (File('REFERENCE.md').existsSync() &&
      File('corpus/github/manifest.json').existsSync()) {
    return '.';
  }
  if (File('../../REFERENCE.md').existsSync() &&
      File('../../corpus/github/manifest.json').existsSync()) {
    return '../..';
  }
  throw StateError('Unable to locate markdown_engine workspace root.');
}

void main() {
  final String root = _resolveWorkspaceRoot();

  group('GitHub renderer corpus & REFERENCE.md integrity', () {
    test('manifest declares 95 fixtures covering 87+ differences', () {
      // Mutation: delete a fixture entry from corpus/github/manifest.json or remove an input .md file.
      final String manifestPath = '$root/$defaultGithubManifestPath';
      final GithubCorpusManifest manifest = loadGithubCorpusManifest(
        manifestPath,
      );
      expect(manifest.fixtures.length, 95);
      expect(manifest.fixtures.length, greaterThanOrEqualTo(87));

      final Set<String> ids = <String>{};
      final Set<String> differenceIds = <String>{};
      bool sawMarkdownMode = false;
      bool sawGfmMode = false;

      for (final GithubCorpusFixture fixture in manifest.fixtures) {
        expect(ids.add(fixture.id), isTrue, reason: fixture.id);
        expect(fixture.inputPath, startsWith('corpus/github/inputs/'));
        expect(fixture.expectedPath, startsWith('corpus/github/expected/'));
        if (fixture.mode == 'markdown') {
          sawMarkdownMode = true;
        } else if (fixture.mode == 'gfm') {
          sawGfmMode = true;
        } else {
          fail('Unexpected mode ${fixture.mode} on ${fixture.id}');
        }

        final File inputFile = File('$root/${fixture.inputPath}');
        expect(inputFile.existsSync(), isTrue, reason: fixture.inputPath);
        expect(
          inputFile.readAsBytesSync(),
          isNotEmpty,
          reason: fixture.inputPath,
        );
        differenceIds.addAll(fixture.differenceIds);
      }

      expect(sawMarkdownMode, isTrue);
      expect(sawGfmMode, isTrue);
      expect(ids, contains('heading-weight'));
      expect(ids, contains('emoji-image-only-octocat'));
      expect(differenceIds.length, greaterThanOrEqualTo(87));

      final GithubCorpusFixture octocat = manifest.fixtures.firstWhere(
        (GithubCorpusFixture f) => f.id == 'emoji-image-only-octocat',
      );
      expect(octocat.recordedException, isNotNull);
      expect(octocat.recordedException, isNotEmpty);

      // Verify bare CR (0x0D) and CRLF are preserved in the CR probe input.
      final String crPath =
          '$root/corpus/github/inputs/outline-cr-normalisation-lines.md';
      final List<int> crBytes = File(crPath).readAsBytesSync();
      expect(crBytes, contains(0x0D));

      final String refPath = '$root/REFERENCE.md';
      final String referenceText = File(refPath).readAsStringSync();
      final GithubCorpusIntegrityResult res = verifyGithubCorpusIntegrity(
        manifestPath: manifestPath,
        referenceText: referenceText,
        workspaceRoot: root,
      );
      expect(res.errors, isEmpty);
      expect(res.totalFixtures, 95);
    });

    test('pure-Dart SHA-256 matches FIPS 180-4 and spec digests', () {
      // Mutation: alter a round constant or bit-rotation shift in tool/src/sha256.dart.
      expect(
        sha256Utf8(''),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        sha256Utf8('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        sha256Utf8('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      expect(
        computeFileSha256('$root/corpus/spec/commonmark_0.31.2.json'),
        'd431b29d97b6f73e69d547109cf5081578fac931e72afe95639ebe766c1b2a20',
      );
      expect(
        computeFileSha256('$root/corpus/spec/gfm_0.29.0_spec.txt'),
        '7d8e5814befec287ac116786d81ff14e0adc9b13295b4494649e995408fd871c',
      );
      expect(
        computeFileSha256('$root/corpus/spec/gfm_0.29.0_extensions.txt'),
        'a2a45e98be9fca95f564f927265a0f63beea6cae5369d1cf4bde44caa51b2a3a',
      );
    });

    test('captureGithubCorpus updates REFERENCE.md and checks hashes', () {
      // Mutation: skip updating REFERENCE.md in captureGithubCorpus or omit SHA-256 verification in verifyGithubCorpusIntegrity.
      final Directory temp = Directory.systemTemp.createTempSync(
        'markdown_engine_capture_test_',
      );
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });

      final String inputsDir = '${temp.path}/corpus/github/inputs';
      Directory(inputsDir).createSync(recursive: true);
      File('$inputsDir/sample-doc.md').writeAsStringSync('# Hello\n');
      final File commentInput = File('$inputsDir/sample-comment.md');
      commentInput.writeAsStringSync('Line one\nLine two\n');

      const GithubCorpusManifest initialManifest = GithubCorpusManifest(
        schemaVersion: 1,
        description: 'Test manifest',
        fixtures: <GithubCorpusFixture>[
          GithubCorpusFixture(
            id: 'sample-doc',
            mode: 'markdown',
            authority: 'github',
            section: 'syntax',
            targetCard: 'engine-github-slugs-footnotes',
            inputPath: 'corpus/github/inputs/sample-doc.md',
            expectedPath: 'corpus/github/expected/sample-doc.html',
            differenceIds: <String>['builders-extensions/heading-slugs'],
            description: 'Heading sample.',
          ),
          GithubCorpusFixture(
            id: 'sample-comment',
            mode: 'gfm',
            authority: 'github',
            section: 'comment_and_links',
            targetCard: 'engine-github-inline-rules',
            inputPath: 'corpus/github/inputs/sample-comment.md',
            expectedPath: 'corpus/github/expected/sample-comment.html',
            differenceIds: <String>['surfaces/pr-description-and-comments'],
            description: 'Comment soft break sample.',
          ),
        ],
      );

      final String manifestFile = '${temp.path}/corpus/github/manifest.json';
      final String refFile = '${temp.path}/REFERENCE.md';
      saveGithubCorpusManifest(manifestFile, initialManifest);
      final String initialRef = updateReferenceMarkdownGithubSection(
        '# Reference\n',
        initialManifest,
      );
      File(refFile).writeAsStringSync(initialRef);

      final File fakeGh = File('${temp.path}/fake_gh.sh');
      fakeGh.writeAsStringSync(_fakeGhScript);
      final List<String> chmodArgs = <String>['+x', fakeGh.path];
      final ProcessResult chmod = Process.runSync('chmod', chmodArgs);
      expect(chmod.exitCode, 0);

      final GithubCorpusCaptureReport report = captureGithubCorpus(
        manifestPath: manifestFile,
        referencePath: refFile,
        workspaceRoot: temp.path,
        ghExecutable: fakeGh.path,
        captureDateOverride: '2026-11-28',
      );
      expect(report.errors, isEmpty);
      expect(report.capturedNow, 2);
      expect(report.skippedExisting, 0);

      final GithubCorpusIntegrityResult verified = verifyGithubCorpusIntegrity(
        manifestPath: manifestFile,
        referenceText: File(refFile).readAsStringSync(),
        workspaceRoot: temp.path,
        requireAllCaptured: true,
      );
      expect(verified.errors, isEmpty);
      expect(verified.capturedFixtures, 2);
      expect(verified.pendingFixtures, 0);

      final GithubCorpusCaptureReport skipped = captureGithubCorpus(
        manifestPath: manifestFile,
        referencePath: refFile,
        workspaceRoot: temp.path,
        ghExecutable: fakeGh.path,
        refreshAll: false,
      );
      expect(skipped.capturedNow, 0);
      expect(skipped.skippedExisting, 2);

      // Tamper with a captured HTML file and confirm integrity check fails.
      final String tamperedPath =
          '${temp.path}/corpus/github/expected/sample-doc.html';
      File(tamperedPath).writeAsStringSync('<p>tampered</p>\n');
      final GithubCorpusIntegrityResult tampered = verifyGithubCorpusIntegrity(
        manifestPath: manifestFile,
        referenceText: File(refFile).readAsStringSync(),
        workspaceRoot: temp.path,
        requireAllCaptured: true,
      );
      expect(tampered.isOk, isFalse);
      expect(
        tampered.errors.join('\n'),
        contains('Expected HTML SHA-256 mismatch'),
      );
    });
  });

  group('verify_spec --github evaluation & HTML normalizer', () {
    test('evaluateGithubCorpus fails when HTML is uncaptured', () {
      // Mutation: allow uncaptured > 0 in GithubCorpusEvaluation.isGreen.
      final Directory temp = Directory.systemTemp.createTempSync(
        'markdown_engine_uncaptured_eval_',
      );
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });

      final String inputsDir = '${temp.path}/corpus/github/inputs';
      Directory(inputsDir).createSync(recursive: true);
      File('$inputsDir/one.md').writeAsStringSync('# One\n');
      final String manifestPath = '${temp.path}/corpus/github/manifest.json';
      saveGithubCorpusManifest(
        manifestPath,
        const GithubCorpusManifest(
          schemaVersion: 1,
          description: 'Uncaptured test',
          fixtures: <GithubCorpusFixture>[
            GithubCorpusFixture(
              id: 'one',
              mode: 'markdown',
              authority: 'github',
              section: 'syntax',
              targetCard: 'engine-github-slugs-footnotes',
              inputPath: 'corpus/github/inputs/one.md',
              expectedPath: 'corpus/github/expected/one.html',
              differenceIds: <String>[],
              description: 'Uncaptured fixture.',
            ),
          ],
        ),
      );

      final GithubCorpusEvaluation eval = evaluateGithubCorpus(
        manifestPath: manifestPath,
        workspaceRoot: temp.path,
      );
      expect(eval.isGreen, isFalse);
      expect(eval.uncaptured, 1);
    });

    test('normalizer strips GitHub chrome while preserving semantics', () {
      // Mutation: strip heading id attributes or <br> tags in normalizeGithubHtmlForComparison.
      const String githubHeading =
          '<div class="markdown-heading" dir="auto">'
          '<h1 class="heading-element" dir="auto">Straße</h1>'
          '<a id="user-content-straße" class="anchor" aria-label="Permalink: Straße" href="#straße">'
          '<svg class="octicon octicon-link" viewBox="0 0 16 16"></svg></a>'
          '</div>';
      final String normalizedHeading = normalizeGithubHtmlForComparison(
        githubHeading,
        mode: 'markdown',
      );
      expect(normalizedHeading, '<h1 id="user-content-straße">Straße</h1>');
      expect(
        normalizedHeading,
        isNot('<h1 id="user-content-strasse">Straße</h1>'),
      );

      final String gfmWithBr = normalizeGithubHtmlForComparison(
        '<p dir="auto">First<br>\nSecond</p>',
        mode: 'gfm',
      );
      final String gfmWithoutBr = normalizeGithubHtmlForComparison(
        '<p>First\nSecond</p>',
        mode: 'gfm',
      );
      expect(gfmWithBr, isNot(gfmWithoutBr));

      // Verify recordedException accounting vs real HTML mismatch detection.
      final Directory temp = Directory.systemTemp.createTempSync(
        'markdown_engine_eval_cases_',
      );
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      final String inputsDir = '${temp.path}/corpus/github/inputs';
      final String expectedDir = '${temp.path}/corpus/github/expected';
      Directory(inputsDir).createSync(recursive: true);
      Directory(expectedDir).createSync(recursive: true);
      const String excHtml =
          '<p><img class="emoji" alt=":octocat:" src="https://github.githubassets.com/images/icons/emoji/octocat.png"></p>\n';
      const String mismatchHtml =
          '<h1 id="user-content-heading">Heading</h1>\n';
      File('$inputsDir/exc.md').writeAsStringSync(':octocat:\n');
      File('$expectedDir/exc.html').writeAsStringSync(excHtml);
      File('$inputsDir/mismatch.md').writeAsStringSync('# Heading\n');
      File('$expectedDir/mismatch.html').writeAsStringSync(mismatchHtml);

      final String manifestPath = '${temp.path}/corpus/github/manifest.json';
      saveGithubCorpusManifest(
        manifestPath,
        const GithubCorpusManifest(
          schemaVersion: 1,
          description: 'Mixed eval',
          fixtures: <GithubCorpusFixture>[
            GithubCorpusFixture(
              id: 'exc',
              mode: 'markdown',
              authority: 'github',
              recordedException: 'Intentional octocat privacy exception.',
              section: 'syntax',
              targetCard: 'engine-github-preset-emoji',
              inputPath: 'corpus/github/inputs/exc.md',
              expectedPath: 'corpus/github/expected/exc.html',
              differenceIds: <String>[],
              description: 'Exception case.',
            ),
            GithubCorpusFixture(
              id: 'mismatch',
              mode: 'markdown',
              authority: 'github',
              section: 'syntax',
              targetCard: 'engine-github-slugs-footnotes',
              inputPath: 'corpus/github/inputs/mismatch.md',
              expectedPath: 'corpus/github/expected/mismatch.html',
              differenceIds: <String>[],
              description: 'Heading id mismatch before Card 3.',
            ),
          ],
        ),
      );

      final GithubCorpusEvaluation eval = evaluateGithubCorpus(
        manifestPath: manifestPath,
        workspaceRoot: temp.path,
      );
      expect(eval.recordedExceptions, 1);
      expect(eval.passed, 1);
      expect(eval.failed, 1);
      expect(eval.isGreen, isFalse);
    });
  });

  group('0.2.1 public API compatibility gate', () {
    test('live packages match 0.2.1 baseline with zero breaks', () {
      // Mutation: remove or rename any public symbol, parameter, or sealed subtype relative to tool/api_baseline_0.2.1.json.
      final String baselinePath = '$root/tool/api_baseline_0.2.1.json';
      final String rawBaseline = File(baselinePath).readAsStringSync();
      final Map<String, Object?> baselineJson =
          jsonDecode(rawBaseline) as Map<String, Object?>;
      final Map<String, Object?> packagesJson =
          baselineJson['packages'] as Map<String, Object?>;

      final PackageApiSnapshot baseCore = PackageApiSnapshot.fromJson(
        packagesJson['markdown_engine'] as Map<String, Object?>,
      );
      final PackageApiSnapshot currCore = extractPackageApi(
        packageName: 'markdown_engine',
        version: 'current',
        entryFilePath:
            '$root/packages/markdown_engine/lib/markdown_engine.dart',
      );
      final ApiDiffReport coreDiff = diffPackageApi(baseCore, currCore);
      expect(coreDiff.breakingChanges, isEmpty);
      expect(baseCore.sealedSubtypes['MarkdownBlockNode']!.length, 18);
      expect(baseCore.sealedSubtypes['MarkdownInlineNode']!.length, 20);
      expect(currCore.sealedSubtypes['MarkdownBlockNode']!.length, 18);
      expect(currCore.sealedSubtypes['MarkdownInlineNode']!.length, 20);

      final PackageApiSnapshot baseFlutter = PackageApiSnapshot.fromJson(
        packagesJson['markdown_engine_flutter'] as Map<String, Object?>,
      );
      final PackageApiSnapshot currFlutter = extractPackageApi(
        packageName: 'markdown_engine_flutter',
        version: 'current',
        entryFilePath:
            '$root/packages/markdown_engine_flutter/lib/markdown_engine_flutter.dart',
      );
      final ApiDiffReport flutterDiff = diffPackageApi(
        baseFlutter,
        currFlutter,
      );
      expect(flutterDiff.breakingChanges, isEmpty);
    });

    test('diffPackageApi catches removals and new sealed subtypes', () {
      // Mutation: skip sealedSubtypes or named-parameter requiredness checks in diffPackageApi, or over-consume identifiers after @annotations in _skipAnnotations.
      final PackageApiSnapshot baseline = extractPackageApiFromSources(
        packageName: 'sample_pkg',
        version: '0.2.1',
        sources: const <String, String>{
          'entry.dart':
              "export 'src/nodes.dart' show BaseNode, LeafNode, Options;",
          'src/nodes.dart': _baseNodesSource,
        },
      );
      expect(baseline.sealedSubtypes['BaseNode'], <String>['LeafNode']);
      expect(baseline.classes['LeafNode']!.methods, contains('describe'));

      // 1. Adding a new subtype to a sealed class must be rejected.
      final PackageApiSnapshot withSealedSub = extractPackageApiFromSources(
        packageName: 'sample_pkg',
        version: '0.3.0',
        sources: const <String, String>{
          'entry.dart':
              "export 'src/nodes.dart' show BaseNode, ExtraNode, LeafNode, Options;",
          'src/nodes.dart': _sealedSubtypeNodesSource,
        },
      );
      final ApiDiffReport subtypeDiff = diffPackageApi(baseline, withSealedSub);
      expect(subtypeDiff.isCompatible, isFalse);
      expect(
        subtypeDiff.breakingChanges.join('\n'),
        contains('Added new subtype `ExtraNode` to sealed class `BaseNode`'),
      );

      // 2. Making an optional named parameter required must be rejected.
      final PackageApiSnapshot narrowedParam = extractPackageApiFromSources(
        packageName: 'sample_pkg',
        version: '0.3.0',
        sources: const <String, String>{
          'entry.dart':
              "export 'src/nodes.dart' show BaseNode, LeafNode, Options;",
          'src/nodes.dart': _narrowedParamNodesSource,
        },
      );
      final ApiDiffReport narrowedDiff = diffPackageApi(
        baseline,
        narrowedParam,
      );
      expect(narrowedDiff.isCompatible, isFalse);
      expect(
        narrowedDiff.breakingChanges.join('\n'),
        contains('Changed optional named parameter `label` to `required`'),
      );

      // 3. Additive optional named params, constructors, and classes pass.
      final PackageApiSnapshot additive = extractPackageApiFromSources(
        packageName: 'sample_pkg',
        version: '0.3.0',
        sources: const <String, String>{
          'entry.dart':
              "export 'src/nodes.dart' show BaseNode, Helper, LeafNode, Options;",
          'src/nodes.dart': _additiveNodesSource,
        },
      );
      final ApiDiffReport additiveDiff = diffPackageApi(baseline, additive);
      expect(additiveDiff.isCompatible, isTrue);
      expect(additiveDiff.additions, isNotEmpty);
    });
  });

  group('Relative benchmark gate, new workloads & non-breaking defaults', () {
    test('relative benchmark gate enforces 15% on idle host only', () {
      // Mutation: hardcode reportOnly = true or omit (1 + tolerance) comparison in evaluateRelativeBaselineChecks.
      final Map<String, Object?> baseline = <String, Object?>{
        'hardware': <String, Object?>{
          'cpuBrand': 'Apple M4',
          'arch': 'arm64',
          'os': 'macos',
          'executionMode': 'Native AOT',
        },
        'benchmarks': <Object?>[
          <String, Object?>{'id': 'medium_doc_parse_and_html', 'medianUs': 250},
        ],
      };

      final RelativeBenchmarkGateReport r1 = evaluateRelativeBaselineChecks(
        measuredMediansUs: const <String, double>{
          'medium_doc_parse_and_html': 275.0,
        },
        baselineJson: baseline,
        currentCpuBrand: 'Apple M4',
        currentArch: 'arm64',
        currentOs: 'macos',
        currentExecutionMode: 'Native AOT',
        tolerance: 0.15,
      );
      expect(r1.reportOnly, isFalse);
      expect(r1.passed, isTrue);

      final RelativeBenchmarkGateReport r2 = evaluateRelativeBaselineChecks(
        measuredMediansUs: const <String, double>{
          'medium_doc_parse_and_html': 310.0,
        },
        baselineJson: baseline,
        currentCpuBrand: 'Apple M4',
        currentArch: 'arm64',
        currentOs: 'macos',
        currentExecutionMode: 'Native AOT',
        tolerance: 0.15,
      );
      expect(r2.reportOnly, isFalse);
      expect(r2.passed, isFalse);

      final RelativeBenchmarkGateReport r3 = evaluateRelativeBaselineChecks(
        measuredMediansUs: const <String, double>{
          'medium_doc_parse_and_html': 310.0,
        },
        baselineJson: baseline,
        currentCpuBrand: 'Apple M4',
        currentArch: 'arm64',
        currentOs: 'macos',
        currentExecutionMode: 'Native AOT',
        environment: const <String, String>{'CI': 'true'},
        tolerance: 0.15,
      );
      expect(r3.reportOnly, isTrue);
      expect(r3.passed, isTrue);
    });

    test('HTML-heavy, K56, 550 KB, and suffix workloads run cleanly', () {
      // Mutation: omit guide550KbBudgets maxInputLength override or corrupt K56 incremental edit offsets.
      const MarkdownEngine engine = MarkdownEngine();

      final String htmlHeavy = buildHtmlHeavyReadmeDocument();
      final String htmlHeavyRendered = engine.renderToHtml(htmlHeavy);
      expect(htmlHeavyRendered, contains('<picture>'));
      expect(htmlHeavyRendered, contains('<table>'));
      expect(htmlHeavyRendered, contains('<details'));
      expect(htmlHeavyRendered, contains('<figure>'));

      final K56EditFixture k56 = buildK56DocumentFixture();
      expect(k56.lineCount, greaterThanOrEqualTo(5000));
      final suffixRun = measureSuffixIdentityEdit(k56);
      expect(suffixRun.telemetry.preservedIdRatio, greaterThan(0.99));
      expect(
        suffixRun.result.document.toHtml(),
        engine.renderToHtml(k56.editedSource),
      );

      final String guide550Kb = buildGuide550KbDocument();
      expect(utf8.encode(guide550Kb).length, greaterThanOrEqualTo(550 * 1024));
      final MarkdownDocument guideDoc = engine.parse(
        guide550Kb,
        options: const MarkdownOptions(budgets: guide550KbBudgets),
      );
      expect(guideDoc.blocks, isNotEmpty);
    });

    test('default MarkdownOptions() preserves extended() HTML parity', () {
      // Mutation: alter default MarkdownOptions() flags so existing callers observe changed HTML output.
      const MarkdownEngine engine = MarkdownEngine();
      final List<Directory> dirs = <Directory>[
        Directory('$root/corpus/extensions'),
        Directory('$root/corpus/security'),
        Directory('$root/corpus/github/inputs'),
      ];
      int checkedFiles = 0;
      for (final Directory dir in dirs) {
        for (final FileSystemEntity entity in dir.listSync()) {
          if (entity is! File || !entity.path.endsWith('.md')) {
            continue;
          }
          final String src = entity.readAsStringSync();
          final String defaultHtml = engine.renderToHtml(
            src,
            options: const MarkdownOptions(),
          );
          final String extendedHtml = engine.renderToHtml(
            src,
            options: const MarkdownOptions.extended(),
          );
          expect(defaultHtml, extendedHtml, reason: entity.path);
          checkedFiles++;
        }
      }
      expect(checkedFiles, greaterThanOrEqualTo(105));
    });
  });
}
