import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import 'src/cli_args.dart';
import 'src/github_corpus.dart';
import 'src/github_corpus_eval.dart';

/// Workspace-relative path to the vendored CommonMark 0.31.2 JSON fixture.
const String commonMarkSpecPath = 'corpus/spec/commonmark_0.31.2.json';

/// Workspace-relative path to the vendored GFM 0.29.0.gfm.13 spec fixture.
const String gfmSpecPath = 'corpus/spec/gfm_0.29.0_spec.txt';

/// Workspace-relative path to the vendored GFM extensions fixture.
const String gfmExtensionsPath = 'corpus/spec/gfm_0.29.0_extensions.txt';

const String _defaultCoverageDocPath = 'doc/COVERAGE.md';

/// Parsed CommonMark or GFM specification example.
final class SpecTestCase {
  /// Creates a specification test case.
  const SpecTestCase({
    required this.suite,
    required this.exampleNumber,
    required this.section,
    required this.markdown,
    required this.expectedHtml,
    this.tag = '',
    this.ignored = false,
    this.disabled = false,
  });

  /// Suite identifier (`commonmark`, `gfm_spec`, or `gfm_extensions`).
  final String suite;

  /// 1-based example number within the suite.
  final int exampleNumber;

  /// Specification heading section name.
  final String section;

  /// Raw Markdown input fixture (with spec tab arrows expanded).
  final String markdown;

  /// Expected HTML output from the specification.
  final String expectedHtml;

  /// Optional cmark-gfm tag (`table`, `autolink`, `strikethrough`, etc.).
  final String tag;

  /// Whether expected output is `<IGNORE>` (crash-regression fixture).
  final bool ignored;

  /// Whether the upstream example is marked `disabled`.
  final bool disabled;
}

void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/verify_spec.dart '
      '[--suite=all|commonmark|gfm|extensions|github] '
      '[--github] [--raw-github] [--update-coverage] [--strict] '
      '[--workspace-root=<dir>] [--manifest=<path>] [--coverage=<path>] [--json]',
    );
    return;
  }

  final bool githubFlag = args.contains('--github');
  final bool rawGithub = args.contains('--raw-github');
  final String? explicitSuite = parseStringFlag(args, 'suite');
  final String suiteFilter = explicitSuite ?? (githubFlag ? 'github' : 'all');
  final bool runGithubSuite = githubFlag || suiteFilter == 'github';
  final bool runSpecSuites = suiteFilter != 'github';
  final bool updateCoverage = args.contains('--update-coverage');
  final bool strict = args.contains('--strict');
  final bool jsonOutput = args.contains('--json');
  final bool verbose = args.contains('--verbose');
  final String workspaceRoot = parseStringFlag(args, 'workspace-root') ?? '.';
  final String manifestPath =
      parseStringFlag(args, 'manifest') ??
      resolveWorkspacePath(workspaceRoot, defaultGithubManifestPath);
  final String coverageDocPath =
      parseStringFlag(args, 'coverage') ??
      resolveWorkspacePath(workspaceRoot, _defaultCoverageDocPath);

  const MarkdownEngine engine = MarkdownEngine();
  final Map<String, SuiteStats> statsBySuite = <String, SuiteStats>{};
  int totalActive = 0;
  int totalPassed = 0;

  if (runSpecSuites) {
    final List<SpecTestCase> selected = <SpecTestCase>[
      if (suiteFilter == 'all' || suiteFilter == 'commonmark')
        ...loadCommonMarkSpecJson(
          resolveWorkspacePath(workspaceRoot, commonMarkSpecPath),
        ),
      if (suiteFilter == 'all' || suiteFilter == 'gfm')
        ...loadCmarkTxtSpec(
          resolveWorkspacePath(workspaceRoot, gfmSpecPath),
          suite: 'gfm_spec',
        ),
      if (suiteFilter == 'all' || suiteFilter == 'extensions')
        ...loadCmarkTxtSpec(
          resolveWorkspacePath(workspaceRoot, gfmExtensionsPath),
          suite: 'gfm_extensions',
        ),
    ];

    if (selected.isEmpty) {
      stderr.writeln('ERROR: Unknown or empty --suite filter "$suiteFilter".');
      exitCode = 2;
      return;
    }

    for (final SpecTestCase testCase in selected) {
      final SuiteStats suiteStats = statsBySuite.putIfAbsent(
        testCase.suite,
        () => SuiteStats(testCase.suite),
      );
      suiteStats.total++;

      if (testCase.disabled) {
        suiteStats.disabled++;
        continue;
      }

      final MarkdownOptions options = _optionsForCase(testCase);
      final String actualHtml = engine.renderToHtml(
        testCase.markdown,
        options: options,
      );

      if (testCase.ignored) {
        suiteStats.ignored++;
        suiteStats.passed++;
        totalActive++;
        totalPassed++;
        continue;
      }

      totalActive++;
      if (actualHtml == testCase.expectedHtml) {
        suiteStats.passed++;
        totalPassed++;
      } else {
        suiteStats.failed++;
        if (verbose && !jsonOutput) {
          stderr.writeln(
            'FAIL [${testCase.suite} #${testCase.exampleNumber} '
            '(${testCase.section})]:\n'
            '  MD:  ${jsonEncode(testCase.markdown)}\n'
            '  EXP: ${jsonEncode(testCase.expectedHtml)}\n'
            '  ACT: ${jsonEncode(actualHtml)}',
          );
        }
      }
    }
  }

  GithubCorpusEvaluation? githubEval;
  if (runGithubSuite || updateCoverage) {
    githubEval = evaluateGithubCorpus(
      manifestPath: manifestPath,
      workspaceRoot: workspaceRoot,
      engine: engine,
      rawHtmlComparison: rawGithub,
    );
    if (runGithubSuite && verbose && !jsonOutput) {
      for (final GithubFixtureFailure failure in githubEval.failures) {
        stderr.writeln(
          'FAIL [github ${failure.id} (${failure.mode})]: ${failure.reason}'
          '${failure.expectedHtml != null ? '\n  EXP: ${jsonEncode(failure.expectedHtml)}\n  ACT: ${jsonEncode(failure.actualHtml)}' : ''}',
        );
      }
    }
  }

  if (updateCoverage) {
    final String markdown = renderCoverageMarkdown(
      commonmarkStats: statsBySuite['commonmark'],
      gfmSpecStats: statsBySuite['gfm_spec'],
      gfmExtStats: statsBySuite['gfm_extensions'],
      githubEval: githubEval,
    );
    final File outFile = File(coverageDocPath);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(markdown);
    if (!jsonOutput) {
      stdout.writeln('Updated $coverageDocPath.');
    }
  }

  if (jsonOutput) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'suiteFilter': suiteFilter,
        'activeCases': totalActive,
        'passedCases': totalPassed,
        'suites': <String, Object?>{
          for (final SuiteStats s in statsBySuite.values)
            s.name: <String, Object?>{
              'total': s.total,
              'passed': s.passed,
              'failed': s.failed,
              'disabled': s.disabled,
              'ignored': s.ignored,
            },
          if (runGithubSuite && githubEval != null)
            'github': <String, Object?>{
              'total': githubEval.total,
              'passed': githubEval.passed,
              'failed': githubEval.failed,
              'uncaptured': githubEval.uncaptured,
              'recordedExceptions': githubEval.recordedExceptions,
            },
        },
      }),
    );
  } else {
    for (final SuiteStats s in statsBySuite.values) {
      final int active = s.total - s.disabled;
      stdout.writeln(
        '${s.name}: ${s.passed}/$active passed '
        '(failed: ${s.failed}, disabled: ${s.disabled}, ignored: ${s.ignored})',
      );
    }
    if (runGithubSuite && githubEval != null) {
      stdout.writeln(
        'github: ${githubEval.passed}/${githubEval.total} passed '
        '(recordedExceptions: ${githubEval.recordedExceptions}, '
        'failed: ${githubEval.failed}, uncaptured: ${githubEval.uncaptured})',
      );
    }
  }

  final bool specFailed =
      runSpecSuites &&
      totalPassed != totalActive &&
      (!updateCoverage || strict);
  final bool githubFailed =
      runGithubSuite &&
      githubEval != null &&
      !githubEval.isGreen &&
      (!updateCoverage || strict || githubFlag || suiteFilter == 'github');
  if (specFailed || githubFailed) {
    exitCode = 1;
  }
}

/// Loads CommonMark JSON examples from [path].
List<SpecTestCase> loadCommonMarkSpecJson(String path) {
  final File file = File(path);
  if (!file.existsSync()) {
    throw StateError('Missing CommonMark spec JSON: $path');
  }
  final List<Object?> rawList =
      jsonDecode(file.readAsStringSync()) as List<Object?>;
  final List<SpecTestCase> cases = <SpecTestCase>[];
  for (final Object? item in rawList) {
    final Map<String, Object?> map = item as Map<String, Object?>;
    cases.add(
      SpecTestCase(
        suite: 'commonmark',
        exampleNumber: map['example'] as int,
        section: map['section'] as String,
        markdown: map['markdown'] as String,
        expectedHtml: map['html'] as String,
      ),
    );
  }
  return cases;
}

/// Loads `cmark-gfm` text specification examples from [path].
List<SpecTestCase> loadCmarkTxtSpec(String path, {required String suite}) {
  final File file = File(path);
  if (!file.existsSync()) {
    throw StateError('Missing GFM spec fixture: $path');
  }

  final List<String> lines = file.readAsLinesSync();
  final List<SpecTestCase> cases = <SpecTestCase>[];
  final RegExp fenceOpen = RegExp(r'^`{32} example(?:\s+(.*))?$');
  final RegExp fenceClose = RegExp(r'^`{32}$');
  final RegExp headingPattern = RegExp(r'^#{1,6}\s+(.+)$');

  String currentSection = 'General';
  int exampleNumber = 0;

  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    final RegExpMatch? fenceMatch = fenceOpen.firstMatch(line);
    if (fenceMatch != null) {
      exampleNumber++;
      final String tag = (fenceMatch.group(1) ?? '').trim();
      final List<String> mdLines = <String>[];
      final List<String> htmlLines = <String>[];

      i++;
      while (i < lines.length && lines[i] != '.') {
        mdLines.add(lines[i].replaceAll('\u2192', '\t'));
        i++;
      }
      if (i >= lines.length || lines[i] != '.') {
        throw FormatException(
          'Missing "." separator in $path at line ${i + 1}',
        );
      }

      i++;
      while (i < lines.length && !fenceClose.hasMatch(lines[i])) {
        htmlLines.add(lines[i].replaceAll('\u2192', '\t'));
        i++;
      }
      if (i >= lines.length) {
        throw FormatException('Unclosed example block in $path at line $i');
      }

      final String markdown = '${mdLines.join('\n')}\n';
      final String rawHtml = htmlLines.join('\n');
      final bool isIgnored = rawHtml.trim() == '<IGNORE>';
      final String expectedHtml = htmlLines.isEmpty ? '' : '$rawHtml\n';

      cases.add(
        SpecTestCase(
          suite: suite,
          exampleNumber: exampleNumber,
          section: currentSection,
          markdown: markdown,
          expectedHtml: expectedHtml,
          tag: tag,
          ignored: isIgnored,
          disabled: tag == 'disabled',
        ),
      );
      continue;
    }

    if (line == '.') {
      exampleNumber++;
      final List<String> mdLines = <String>[];
      final List<String> htmlLines = <String>[];
      i++;
      while (i < lines.length && lines[i] != '.') {
        mdLines.add(lines[i].replaceAll('\u2192', '\t'));
        i++;
      }
      i++;
      while (i < lines.length && lines[i] != '.') {
        htmlLines.add(lines[i].replaceAll('\u2192', '\t'));
        i++;
      }
      final String markdown = '${mdLines.join('\n')}\n';
      final String rawHtml = htmlLines.join('\n');
      cases.add(
        SpecTestCase(
          suite: suite,
          exampleNumber: exampleNumber,
          section: currentSection,
          markdown: markdown,
          expectedHtml: htmlLines.isEmpty ? '' : '$rawHtml\n',
          ignored: rawHtml.trim() == '<IGNORE>',
        ),
      );
      continue;
    }

    final RegExpMatch? headingMatch = headingPattern.firstMatch(line);
    if (headingMatch != null) {
      currentSection = headingMatch.group(1)!.trim();
    }
  }

  return cases;
}

/// Evaluates all specification suites and [manifestPath] under [workspaceRoot]
/// and returns the exact `doc/COVERAGE.md` Markdown content.
String computeCoverageMarkdown({
  String workspaceRoot = '.',
  String? manifestPath,
  MarkdownEngine engine = const MarkdownEngine(),
}) {
  final String resolvedManifest =
      manifestPath ??
      resolveWorkspacePath(workspaceRoot, defaultGithubManifestPath);
  final List<SpecTestCase> cases = <SpecTestCase>[
    ...loadCommonMarkSpecJson(
      resolveWorkspacePath(workspaceRoot, commonMarkSpecPath),
    ),
    ...loadCmarkTxtSpec(
      resolveWorkspacePath(workspaceRoot, gfmSpecPath),
      suite: 'gfm_spec',
    ),
    ...loadCmarkTxtSpec(
      resolveWorkspacePath(workspaceRoot, gfmExtensionsPath),
      suite: 'gfm_extensions',
    ),
  ];
  final Map<String, SuiteStats> statsBySuite = <String, SuiteStats>{};
  for (final SpecTestCase testCase in cases) {
    final SuiteStats stats = statsBySuite.putIfAbsent(
      testCase.suite,
      () => SuiteStats(testCase.suite),
    );
    stats.total++;
    if (testCase.disabled) {
      stats.disabled++;
      continue;
    }
    final MarkdownOptions options = _optionsForCase(testCase);
    final String actualHtml = engine.renderToHtml(
      testCase.markdown,
      options: options,
    );
    if (testCase.ignored) {
      stats.ignored++;
      stats.passed++;
    } else if (actualHtml == testCase.expectedHtml) {
      stats.passed++;
    } else {
      stats.failed++;
    }
  }
  final GithubCorpusEvaluation githubEval = evaluateGithubCorpus(
    manifestPath: resolvedManifest,
    workspaceRoot: workspaceRoot,
    engine: engine,
  );
  return renderCoverageMarkdown(
    commonmarkStats: statsBySuite['commonmark'],
    gfmSpecStats: statsBySuite['gfm_spec'],
    gfmExtStats: statsBySuite['gfm_extensions'],
    githubEval: githubEval,
  );
}

/// Renders `doc/COVERAGE.md` directly from evaluated specification and GitHub
/// corpus statistics.
String renderCoverageMarkdown({
  SuiteStats? commonmarkStats,
  SuiteStats? gfmSpecStats,
  SuiteStats? gfmExtStats,
  GithubCorpusEvaluation? githubEval,
}) {
  final StringBuffer out = StringBuffer()
    ..writeln('# Specification Coverage Matrix')
    ..writeln()
    ..writeln(
      'This report is generated by `dart run tool/verify_spec.dart --update-coverage` against the vendored CommonMark `0.31.2` and `cmark-gfm 0.29.0.gfm.13` fixtures in `corpus/spec/` and the recorded GitHub `/markdown` renderer corpus in `corpus/github/`.',
    )
    ..writeln()
    ..writeln('## Summary by Suite')
    ..writeln()
    ..writeln('| Suite | Passed | Failed | Disabled | Total | Pass Rate |')
    ..writeln('| :--- | ---: | ---: | ---: | ---: | ---: |');

  for (final SuiteStats? s in <SuiteStats?>[
    commonmarkStats,
    gfmSpecStats,
    gfmExtStats,
  ]) {
    if (s == null) {
      continue;
    }
    final int active = s.total - s.disabled;
    final String pct = active > 0
        ? '${(s.passed * 100.0 / active).toStringAsFixed(1)}%'
        : '0.0%';
    out.writeln(
      '| `${s.name}` | ${s.passed} | ${s.failed} | ${s.disabled} | '
      '${s.total} | $pct |',
    );
  }

  out
    ..writeln()
    ..writeln(
      'Note: `gfm_extensions` (30/30) includes 1 `<IGNORE>` crash-regression fixture from upstream `cmark-gfm` (`test/extensions.txt`), matching [`REFERENCE.md`](../REFERENCE.md).',
    );

  if (githubEval != null) {
    final int nonExceptionTotal =
        githubEval.total - githubEval.recordedExceptions;
    final String ghRate = githubEval.uncaptured == githubEval.total
        ? 'pending capture'
        : '${(githubEval.passed * 100.0 / (nonExceptionTotal > 0 ? nonExceptionTotal : githubEval.total)).toStringAsFixed(1)}%';
    out
      ..writeln()
      ..writeln('## GitHub Renderer Corpus (`corpus/github/`)')
      ..writeln()
      ..writeln(
        '| Suite | Passed | Recorded Exceptions | Failed | Uncaptured | Total | Pass Rate |',
      )
      ..writeln('| :--- | ---: | ---: | ---: | ---: | ---: | ---: |')
      ..writeln(
        '| `github` | ${githubEval.passed} | ${githubEval.recordedExceptions} | '
        '${githubEval.failed} | ${githubEval.uncaptured} | '
        '${githubEval.total} | $ghRate |',
      )
      ..writeln()
      ..writeln(
        'Populate or refresh `corpus/github/expected/*.html` with `dart run tool/capture_github_corpus.dart` and enforce parity with `dart run tool/verify_spec.dart --github`.',
      );
  }

  return out.toString();
}

/// Per-suite verification counts collected by `verify_spec.dart`.
final class SuiteStats {
  /// Creates a [SuiteStats] accumulator for [name].
  SuiteStats(this.name);

  /// Suite identifier.
  final String name;

  /// Total examples in the suite.
  int total = 0;

  /// Passing examples.
  int passed = 0;

  /// Failing examples.
  int failed = 0;

  /// Upstream disabled examples.
  int disabled = 0;

  /// Upstream `<IGNORE>` crash-regression examples.
  int ignored = 0;
}

MarkdownOptions _optionsForCase(SpecTestCase testCase) {
  if (testCase.suite == 'commonmark') {
    return const MarkdownOptions.commonMark();
  }
  if (testCase.suite == 'gfm_spec') {
    final String tag = testCase.tag;
    return MarkdownOptions.commonMark(collapseNestedStrong: true).copyWith(
      gfmTables: tag == 'table',
      gfmStrikethrough: tag == 'strikethrough',
      gfmAutolinks: tag == 'autolink',
      gfmTagFilter: tag == 'tagfilter',
    );
  }
  return const MarkdownOptions.gfm(headingSlugs: false);
}
