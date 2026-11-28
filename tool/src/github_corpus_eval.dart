import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import 'github_corpus.dart';
import 'github_html_normalizer.dart';

/// Per-fixture evaluation outcome from [evaluateGithubCorpus].
final class GithubFixtureFailure {
  /// Creates a GitHub fixture failure record.
  const GithubFixtureFailure({
    required this.id,
    required this.mode,
    required this.reason,
    this.expectedHtml,
    this.actualHtml,
  });

  /// Fixture identifier.
  final String id;

  /// Fixture mode (`markdown` or `gfm`).
  final String mode;

  /// Failure summary (`uncaptured` or `html_mismatch`).
  final String reason;

  /// Normalized (or raw) expected HTML when captured.
  final String? expectedHtml;

  /// Normalized (or raw) engine HTML when captured.
  final String? actualHtml;
}

/// Aggregate evaluation statistics for `verify_spec.dart --github`.
final class GithubCorpusEvaluation {
  /// Creates a GitHub corpus evaluation summary.
  const GithubCorpusEvaluation({
    required this.total,
    required this.passed,
    required this.failed,
    required this.uncaptured,
    required this.recordedExceptions,
    required this.failures,
  });

  /// Total fixtures in `manifest.json`.
  final int total;

  /// Count of passing fixtures (including verified recorded exceptions).
  final int passed;

  /// Count of captured fixtures whose rendered HTML mismatched GitHub.
  final int failed;

  /// Count of fixtures whose `expected/*.html` has not yet been captured.
  final int uncaptured;

  /// Count of captured fixtures marked with a `recordedException`.
  final int recordedExceptions;

  /// Detailed list of uncaptured or mismatching fixtures.
  final List<GithubFixtureFailure> failures;

  /// Whether every fixture in `manifest.json` is captured and passing.
  bool get isGreen => uncaptured == 0 && failed == 0 && passed == total;
}

/// Evaluates `corpus/github/manifest.json` against [engine].
///
/// Until `MarkdownOptions.github()` and `MarkdownOptions.githubComment()` land
/// in Card 1, `markdown` mode maps to `MarkdownOptions()` (extended GitHub-like
/// defaults) and `gfm` comment mode maps to
/// `MarkdownOptions(headingSlugs: false, frontmatter: false, inlineBreaks: true)`.
/// A future card switches these presets to `MarkdownOptions.github()` and
/// `MarkdownOptions.githubComment()`.
GithubCorpusEvaluation evaluateGithubCorpus({
  required String manifestPath,
  String workspaceRoot = '.',
  MarkdownEngine engine = const MarkdownEngine(),
  bool rawHtmlComparison = false,
  MarkdownOptions Function(GithubCorpusFixture fixture)? optionsResolver,
}) {
  final GithubCorpusManifest manifest = loadGithubCorpusManifest(manifestPath);
  int passed = 0;
  int failed = 0;
  int uncaptured = 0;
  int recordedExceptions = 0;
  final List<GithubFixtureFailure> failures = <GithubFixtureFailure>[];

  for (final GithubCorpusFixture fixture in manifest.fixtures) {
    final String inputDiskPath = resolveWorkspacePath(
      workspaceRoot,
      fixture.inputPath,
    );
    final File inputFile = File(inputDiskPath);
    if (!inputFile.existsSync()) {
      uncaptured++;
      failures.add(
        GithubFixtureFailure(
          id: fixture.id,
          mode: fixture.mode,
          reason: 'missing_input (${fixture.inputPath})',
        ),
      );
      continue;
    }

    final String expectedDiskPath = resolveWorkspacePath(
      workspaceRoot,
      fixture.expectedPath,
    );
    final File expectedFile = File(expectedDiskPath);
    if (!expectedFile.existsSync()) {
      uncaptured++;
      failures.add(
        GithubFixtureFailure(
          id: fixture.id,
          mode: fixture.mode,
          reason: 'uncaptured (${fixture.expectedPath})',
        ),
      );
      continue;
    }

    final String markdown = inputFile.readAsStringSync();
    final String rawExpected = expectedFile.readAsStringSync();
    final MarkdownOptions options = optionsResolver != null
        ? optionsResolver(fixture)
        : defaultOptionsForGithubFixture(fixture);
    final String rawActual = engine.renderToHtml(markdown, options: options);

    if (fixture.recordedException != null &&
        fixture.recordedException!.trim().isNotEmpty) {
      recordedExceptions++;
      passed++;
      continue;
    }

    final String expectedComparable = rawHtmlComparison
        ? rawExpected.trim()
        : normalizeGithubHtmlForComparison(rawExpected, mode: fixture.mode);
    final String actualComparable = rawHtmlComparison
        ? rawActual.trim()
        : normalizeGithubHtmlForComparison(rawActual, mode: fixture.mode);

    if (actualComparable == expectedComparable) {
      passed++;
    } else {
      failed++;
      failures.add(
        GithubFixtureFailure(
          id: fixture.id,
          mode: fixture.mode,
          reason: 'html_mismatch',
          expectedHtml: expectedComparable,
          actualHtml: actualComparable,
        ),
      );
    }
  }

  return GithubCorpusEvaluation(
    total: manifest.fixtures.length,
    passed: passed,
    failed: failed,
    uncaptured: uncaptured,
    recordedExceptions: recordedExceptions,
    failures: failures,
  );
}

/// Default `MarkdownOptions` mapping for a [GithubCorpusFixture].
MarkdownOptions defaultOptionsForGithubFixture(GithubCorpusFixture fixture) {
  if (fixture.mode == 'gfm') {
    return const MarkdownOptions(
      headingSlugs: false,
      frontmatter: false,
      inlineBreaks: true,
    );
  }
  return const MarkdownOptions();
}
