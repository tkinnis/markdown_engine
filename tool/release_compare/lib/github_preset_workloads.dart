import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import 'benchmark_workloads.dart';
import 'core_workloads.dart';

/// The GitHub presets the rows of [buildGithubPresetWorkloadSpecs] run
/// under, as `(id suffix, options)`.
const List<(String, MarkdownOptions)> githubPresets =
    <(String, MarkdownOptions)>[
      ('github', MarkdownOptions.github()),
      ('github_comment', MarkdownOptions.githubComment()),
    ];

/// The API the rows of [buildGithubPresetWorkloadSpecs] exercise, which a
/// side must build for the rows to be compared on it.
const String githubPresetApi =
    'MarkdownOptions(resolveHtml: true) via MarkdownOptions.github() and '
    'MarkdownOptions.githubComment()';

/// Where the showcase rows read `doc/SHOWCASE.md` from, relative to the
/// worker's working directory (the run directory, where the gate copies the
/// harness checkout's showcase before the rows are counted).
const String githubPresetShowcaseFile = 'github_preset_fixtures/SHOWCASE.md';

/// The GitHub-preset rows: the one list of the core rows that need the
/// GitHub presets, each input under every entry of [githubPresets].
///
/// Each row builds its engine and operation the way `tool/benchmark_suite.dart`
/// builds its preset rows, `MarkdownEngine(defaultOptions: <preset>)` with
/// one `parse(doc).toHtml()` per op and no metadata read: the HTML-heavy
/// README and the 5,000-line K56 document (the documents the core rows
/// parse), `doc/SHOWCASE.md` read from [showcasePath] when the row is built,
/// the stray-`<b>` README streamed in 200 equal chunks plus `finish()`, and
/// a mid-document edit inside a `<div>` around 1,000 paragraphs.
///
/// This library is staged only into the sides that build it, so it may use
/// API `0.2.1` lacks.
List<CoreWorkloadSpec> buildGithubPresetWorkloadSpecs({
  bool tiny = false,
  String showcasePath = githubPresetShowcaseFile,
}) {
  final int measuredSamples = tiny ? 3 : minHeavyWorkloadSamples;
  return <CoreWorkloadSpec>[
    for (final (String suffix, MarkdownOptions options) in githubPresets)
      CoreWorkloadSpec(
        id: 'core_html_heavy_parse_html_$suffix',
        label: 'HTML-heavy README parse + toHtml [.$suffix preset]',
        warmupSamples: tiny ? 1 : 8,
        samples: measuredSamples,
        batchIterations: tiny ? 2 : 12,
        buildOperation: () =>
            _parseAndHtmlOp(options, buildHtmlHeavyReadmeDocument()),
      ),
    for (final (String suffix, MarkdownOptions options) in githubPresets)
      CoreWorkloadSpec(
        id: 'core_showcase_parse_html_$suffix',
        label: 'doc/SHOWCASE.md parse + toHtml [.$suffix preset]',
        warmupSamples: tiny ? 1 : 8,
        samples: measuredSamples,
        batchIterations: tiny ? 2 : 12,
        buildOperation: () =>
            _parseAndHtmlOp(options, _readShowcase(showcasePath)),
      ),
    for (final (String suffix, MarkdownOptions options) in githubPresets)
      CoreWorkloadSpec(
        id: 'core_5000_lines_parse_html_$suffix',
        label: '5,000-line K56 parse + toHtml [.$suffix preset]',
        warmupSamples: tiny ? 1 : 8,
        samples: measuredSamples,
        batchIterations: tiny ? 1 : 2,
        buildOperation: () =>
            _parseAndHtmlOp(options, buildK56DocumentFixture().baseSource),
      ),
    for (final (String suffix, MarkdownOptions options) in githubPresets)
      CoreWorkloadSpec(
        id: 'core_stray_bold_stream_200_chunks_$suffix',
        label:
            'Stray-<b> README streamed in 200 chunks + finish '
            '[.$suffix preset] (per chunk)',
        warmupSamples: tiny ? 1 : 4,
        samples: measuredSamples,
        batchIterations: tiny ? 1 : 2,
        unitDivisor: _strayBoldChunkCount,
        buildOperation: () => _strayBoldStreamOp(options),
      ),
    for (final (String suffix, MarkdownOptions options) in githubPresets)
      CoreWorkloadSpec(
        id: 'core_div_paragraphs_mid_edit_$suffix',
        label:
            'Mid edit inside a <div> around 1,000 paragraphs '
            '[.$suffix preset]',
        warmupSamples: tiny ? 1 : 30,
        samples: measuredSamples,
        batchIterations: tiny ? 3 : 250,
        buildOperation: () => _divParagraphsMidEditOp(options),
      ),
  ];
}

/// The gate's medium document after a standalone `<b>` HTML block line and
/// a blank line: under `resolveHtml` the `<b>` stays open over the rest of
/// the document.
String buildStrayBoldBlockDocument() =>
    '<b>\n\n${buildMediumBenchmarkDocument()}';

/// A `<div>` around [paragraphs] one-line paragraphs separated by blank
/// lines, closed by a blank line and `</div>`.
String buildDivParagraphsDocument({int paragraphs = 1000}) {
  RangeError.checkNotNegative(paragraphs, 'paragraphs');
  final StringBuffer out = StringBuffer()
    ..writeln('<div>')
    ..writeln();
  for (int i = 1; i <= paragraphs; i++) {
    out
      ..writeln(
        'Paragraph $i exercises incremental updates inside an HTML '
        'container with **strong** text and `span_$i`.',
      )
      ..writeln();
  }
  out.writeln('</div>');
  return out.toString();
}

const int _strayBoldChunkCount = 200;

int Function() _parseAndHtmlOp(MarkdownOptions options, String doc) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  return () => engine.parse(doc).toHtml().length;
}

String _readShowcase(String path) {
  final File file = File(path);
  if (!file.existsSync()) {
    throw StateError(
      'The showcase rows read $path (from ${Directory.current.path}), which '
      'does not exist.',
    );
  }
  return file.readAsStringSync();
}

int Function() _strayBoldStreamOp(MarkdownOptions options) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final String source = buildStrayBoldBlockDocument();
  final List<String> chunks = <String>[
    for (int i = 0; i < _strayBoldChunkCount; i++)
      source.substring(
        (i * source.length) ~/ _strayBoldChunkCount,
        ((i + 1) * source.length) ~/ _strayBoldChunkCount,
      ),
  ];
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: engine,
    options: options,
  );
  MarkdownDocument streamAndFinish() {
    controller.reset();
    for (final String chunk in chunks) {
      controller.append(chunk);
    }
    return controller.finish();
  }

  if (streamAndFinish().toHtml() != engine.parse(source).toHtml()) {
    throw StateError(
      'Streamed stray-<b> finish() HTML diverged from a full parse.',
    );
  }
  return () {
    controller.reset();
    int acc = 0;
    for (final String chunk in chunks) {
      acc ^= controller.append(chunk).blocks.length;
    }
    return acc ^ controller.finish().blocks.length;
  };
}

int Function() _divParagraphsMidEditOp(MarkdownOptions options) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
    engine: engine,
  );
  final String baseSource = buildDivParagraphsDocument();
  const String needle = 'Paragraph 500 exercises';
  const String replacement = 'Paragraph 500 verifies updated';
  final int start = baseSource.indexOf(needle);
  if (start < 0) {
    throw StateError('Paragraph 500 is missing from the <div> document.');
  }
  final String editedSource =
      '${baseSource.substring(0, start)}$replacement'
      '${baseSource.substring(start + needle.length)}';
  final int oldEnd = start + needle.length;
  final int newEnd = start + replacement.length;
  final MarkdownDocument baseDoc = engine.parse(baseSource);
  IncrementalParseResult edit() => incremental.parseIncremental(
    editedSource,
    previousDocument: baseDoc,
    editStartOffset: start,
    editOldEndOffset: oldEnd,
    editNewEndOffset: newEnd,
  );
  if (edit().document.toHtml() != engine.parse(editedSource).toHtml()) {
    throw StateError(
      'The incremental edit inside the <div> diverged from a full parse.',
    );
  }
  return () {
    final IncrementalParseResult res = edit();
    return res.document.blocks.length ^ res.reusedBlockCount;
  };
}
