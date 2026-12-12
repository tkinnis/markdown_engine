import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import 'github_corpus.dart';
import 'github_html_normalizer.dart';
import 'sha256.dart';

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

  /// Fixture capture mode, one of [githubCorpusModes].
  final String mode;

  /// Failure summary (`uncaptured`, `html_mismatch`, or `recorded_exception_mismatch`).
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

  /// Count of non-exception fixtures whose rendered HTML matched GitHub.
  final int passed;

  /// Count of captured fixtures whose rendered HTML mismatched expectations.
  final int failed;

  /// Count of fixtures whose `expected/*.html` has not yet been captured.
  final int uncaptured;

  /// Count of `recordedException` fixtures whose rendered HTML matched
  /// `expectedEngineHtml` (counted separately from [passed]).
  final int recordedExceptions;

  /// Detailed list of uncaptured or mismatching fixtures.
  final List<GithubFixtureFailure> failures;

  /// Whether every fixture in `manifest.json` is captured and matches its
  /// expected GitHub or recorded-exception HTML.
  bool get isGreen =>
      uncaptured == 0 && failed == 0 && (passed + recordedExceptions == total);
}

/// Evaluates `corpus/github/manifest.json` against [engine].
///
/// Uses [defaultOptionsForGithubFixture] unless [optionsResolver] is provided:
/// `file` (and `markdown`) fixtures map to [MarkdownOptions.github], and `gfm`
/// fixtures map to [MarkdownOptions.githubComment].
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
    final String actualComparable = rawHtmlComparison
        ? rawActual.trim()
        : normalizeGithubHtmlForComparison(rawActual, mode: fixture.mode);

    final bool hasRecordedException =
        fixture.recordedException != null &&
        fixture.recordedException!.trim().isNotEmpty;
    if (hasRecordedException) {
      final String? rawExpectedEngine = fixture.expectedEngineHtml;
      final String? expectedSha = fixture.expectedEngineSha256;
      final bool hasHtml =
          rawExpectedEngine != null && rawExpectedEngine.trim().isNotEmpty;
      if (!hasHtml && expectedSha == null) {
        failed++;
        failures.add(
          GithubFixtureFailure(
            id: fixture.id,
            mode: fixture.mode,
            reason: 'missing_expected_engine_html',
            actualHtml: actualComparable,
          ),
        );
        continue;
      }
      if (!hasHtml) {
        if (sha256Utf8(actualComparable) == expectedSha) {
          recordedExceptions++;
        } else {
          failed++;
          failures.add(
            GithubFixtureFailure(
              id: fixture.id,
              mode: fixture.mode,
              reason: 'recorded_exception_mismatch',
              expectedHtml: 'sha256:$expectedSha',
              actualHtml: actualComparable,
            ),
          );
        }
        continue;
      }
      final String expectedEngineComparable = rawHtmlComparison
          ? rawExpectedEngine.trim()
          : normalizeGithubHtmlForComparison(
              rawExpectedEngine,
              mode: fixture.mode,
            );
      if (actualComparable == expectedEngineComparable) {
        recordedExceptions++;
      } else {
        failed++;
        failures.add(
          GithubFixtureFailure(
            id: fixture.id,
            mode: fixture.mode,
            reason: 'recorded_exception_mismatch',
            expectedHtml: expectedEngineComparable,
            actualHtml: actualComparable,
          ),
        );
      }
      continue;
    }

    final String expectedComparable = rawHtmlComparison
        ? rawExpected.trim()
        : normalizeGithubHtmlForComparison(rawExpected, mode: fixture.mode);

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

/// Default [MarkdownOptions] mapping for a [GithubCorpusFixture].
///
/// - `file` follows GitHub's repository file view
///   ([MarkdownOptions.github]).
/// - `gfm` follows `POST /markdown` with `mode=gfm`
///   ([MarkdownOptions.githubComment]).
/// - `markdown` (`POST /markdown` with `mode=markdown`) maps to
///   [MarkdownOptions.github].
MarkdownOptions defaultOptionsForGithubFixture(GithubCorpusFixture fixture) {
  switch (fixture.mode) {
    case 'gfm':
      return const MarkdownOptions.githubComment();
    case 'file':
      return const MarkdownOptions.github();
    case 'markdown':
      return const MarkdownOptions.github();
    default:
      throw ArgumentError.value(
        fixture.mode,
        'fixture.mode',
        'Expected ${describeGithubCorpusModes()}.',
      );
  }
}
