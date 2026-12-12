import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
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
    test('manifest declares 95 unique fixtures with existing inputs', () {
      // Mutation: drop a fixture, duplicate an ID, or reference a missing .md file.
      final GithubCorpusManifest manifest = loadGithubCorpusManifest(
        manifestPath,
      );
      expect(manifest.fixtures.length, 95);
      final Set<String> ids = <String>{};
      final Set<String> diffIds = <String>{};
      for (final GithubCorpusFixture f in manifest.fixtures) {
        expect(ids.add(f.id), isTrue, reason: 'Duplicate fixture ID ${f.id}');
        expect(f.mode, anyOf('markdown', 'gfm'));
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
      'alerts, math, and GFM task-checkbox fixtures use gfm mode without soft breaks',
      () {
        // Mutation: revert alert/math/task fixtures to mode="markdown" or add a soft break in prose.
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

        // Frontmatter is stripped by neither mode on /markdown, so frontmatter fixtures remain in markdown mode.
        expect(byId['frontmatter-nested-yaml']!.mode, 'markdown');
        expect(
          byId['copy-frontmatter-and-footnote-backlinks']!.mode,
          'markdown',
        );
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
        expect(result.totalFixtures, 95);
        expect(result.pendingFixtures, 0);
        expect(result.errors, isEmpty);
      },
    );
  });

  group('GitHub HTML normalizer chrome rules and diff preservation', () {
    test(
      'Rule 1 (stripHeadingPermalinkChrome) drops empty anchor id and trims heading newline',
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
      'Rule 2 (stripAlertTitleOcticonAndWhitespace) removes Octicon SVG and normalizes alert newlines',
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
      'Rule 3 (stripMathRendererChrome) strips <math-renderer> and data-run-id while keeping dollar delimiters',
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
      'Rule 4 (stripHighlightCodeFenceChrome) unwraps PrettyLights spans and preserves trailing newline',
      () {
        // Mutation: omit trailing newline before </code></pre> or keep <span class="pl-*"> tags.
        final String captured = File(
          '$repoRoot/corpus/github/expected/perf-keystroke-suffix-identity.html',
        ).readAsStringSync();
        final RegExp highlightBlock = RegExp(
          r'<div class="highlight highlight-source-dart">[\s\S]*?</div>',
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
      'Rule 5 (stripCamoAndLightboxChrome) unwraps Camo lightbox links, restores <source srcset>, and strips responsive img style',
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
      'Rule 6 (footnote chrome) strips sr-only heading, footnote-ref/backref classes, and data-footnote-backref-idx',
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
      'Rule 6 (task-list checkbox chrome) strips injected id="" and aria-label on captured gfm task-list fixtures',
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
  });

  group('Stale capture detection, integrity checks, and recordedException', () {
    test(
      'captureGithubCorpus recaptures when inputSha256 or mode changes and preserves stale metadata if gh fails',
      () {
        // Mutation: skip gh api markdown whenever expectedFile.existsSync() and overwrite inputSha256.
        final Directory temp = Directory.systemTemp.createTempSync(
          'gh_stale_capture_test_',
        );
        try {
          final String inDir = '${temp.path}/corpus/github/inputs';
          final String outDir = '${temp.path}/corpus/github/expected';
          Directory(inDir).createSync(recursive: true);
          Directory(outDir).createSync(recursive: true);

          final File fakeGh = File('${temp.path}/fake_gh.sh');
          fakeGh.writeAsStringSync(
            '#!/bin/sh\n'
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
                mode: 'markdown',
                authority: 'github',
                section: 'syntax',
                targetCard: 'engine-github-inline-rules',
                inputPath: 'corpus/github/inputs/sample.md',
                expectedPath: 'corpus/github/expected/sample.html',
                differenceIds: const <String>['d1'],
                description: 'Sample fixture.',
                capturedAt: '2026-11-28',
                capturedMode: 'markdown',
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

          // 4. Changing mode ("markdown" -> "gfm") triggers recapture even when input bytes match.
          final GithubCorpusManifest afterCap = loadGithubCorpusManifest(
            tempManifestPath,
          );
          saveGithubCorpusManifest(
            tempManifestPath,
            GithubCorpusManifest(
              schemaVersion: 1,
              description: 'Test',
              fixtures: <GithubCorpusFixture>[
                afterCap.fixtures.single.copyWith(mode: 'gfm'),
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
            captureDateOverride: '2026-11-29',
          );
          expect(okModeReport.isOk, isTrue);
          expect(okModeReport.capturedNow, 1);
          expect(expectedFile.readAsStringSync(), contains('"mode":"gfm"'));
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
              mode: 'markdown',
              authority: 'github',
              section: 'syntax',
              targetCard: 'c1',
              inputPath: 'corpus/github/inputs/a.md',
              expectedPath: 'corpus/github/expected/a.html',
              differenceIds: const <String>[],
              description: 'Fixture A.',
              capturedAt: '2026-11-28',
              capturedMode: 'markdown',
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
                  mode: 'markdown',
                  authority: 'github',
                  section: 'syntax',
                  targetCard: 'c1',
                  inputPath: 'corpus/github/inputs/a.md',
                  expectedPath: 'corpus/github/expected/a.html',
                  differenceIds: const <String>[],
                  description: 'Fixture A.',
                  capturedAt: '2026-11-28',
                  capturedMode: 'markdown',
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
              '$validRef\n| `orphan-id` | `markdown` | `github` | `2026-11-28` | `$outSha` |\n';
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
                mode: 'markdown',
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
                  mode: 'markdown',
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
                  mode: 'markdown',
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
        // The one copy of the corpus count: the key checks above pass when a
        // corpus file and its golden entry are deleted together; this does not.
        expect(rawGolden['entryCount'], 1496);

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
        } finally {
          if (temp.existsSync()) {
            temp.deleteSync(recursive: true);
          }
        }
      },
    );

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
      expect(unclosedCellDoc.blocks.length, greaterThan(1));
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
      expect(strayBoldDoc.blocks.length, greaterThan(1));
      expect(strayBoldDoc.blocks.first, isA<HtmlBlockNode>());
      final HtmlBlockNode strayBoldBlock =
          strayBoldDoc.blocks.first as HtmlBlockNode;
      expect(strayBoldBlock.literal, contains('<b>'));
      expect(strayBoldBlock.literal, isNot(contains('</b>')));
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

          // 3. benchmark_suite.dart: passes on --no-aot --tiny --check-regressions --relative-report-only,
          //    and fails when --enforce-relative runs against an impossible 0.0001 us baseline.
          final ProcessResult benchOk = _runDart(repoRoot, <String>[
            '$repoRoot/tool/benchmark_suite.dart',
            '--no-aot',
            '--tiny',
            '--check-regressions',
            '--relative-report-only',
            '--baseline=$repoRoot/tool/benchmark_baseline.json',
          ]);
          expect(
            benchOk.exitCode,
            0,
            reason: 'stdout:\n${benchOk.stdout}\nstderr:\n${benchOk.stderr}',
          );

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
          final ProcessResult benchFail = _runDart(repoRoot, <String>[
            '$repoRoot/tool/benchmark_suite.dart',
            '--no-aot',
            '--tiny',
            '--check-regressions',
            '--enforce-relative',
            '--baseline=${impossibleBenchBaseline.path}',
          ]);
          expect(benchFail.exitCode, isNot(0));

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
  });

  group('GitHub presets drive the corpus gate', () {
    // Mutation: swap the two presets in defaultOptionsForGithubFixture.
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
    });

    // Mutation: delete one recorded exception, or restore MarkdownOptions().
    test('the corpus is green with 86 passed and 9 recorded exceptions', () {
      final GithubCorpusEvaluation e = evaluateGithubCorpus(
        manifestPath: manifestPath,
        workspaceRoot: repoRoot,
      );
      expect(e.failures.map((GithubFixtureFailure f) => f.id), isEmpty);
      expect(e.isGreen, isTrue);
      expect(e.failed, 0);
      expect(e.uncaptured, 0);
      expect(e.passed, 86);
      expect(e.recordedExceptions, 9);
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
        for (final Object? e in json['fixtures'] as List<Object?>) {
          final Map<String, Object?> f = e as Map<String, Object?>;
          if (f['id'] == 'html-table-structure-and-rows') {
            expect(f['expectedEngineSha256'], hasLength(64));
            f['expectedEngineSha256'] = '1' * 64;
          }
        }
        final File changed = File('${temp.path}/manifest.json')
          ..writeAsStringSync(jsonEncode(json));
        final GithubCorpusEvaluation e = evaluateGithubCorpus(
          manifestPath: changed.path,
          workspaceRoot: repoRoot,
        );
        expect(e.failed, 1);
        expect(e.failures.single.id, 'html-table-structure-and-rows');
        expect(e.failures.single.reason, 'recorded_exception_mismatch');
        expect(e.recordedExceptions, 8);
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
      expect(
        n('<pre><code>&quot;</code></pre>'),
        '<pre><code>&quot;</code></pre>',
      );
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
