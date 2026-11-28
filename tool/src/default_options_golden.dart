import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import '../verify_spec.dart';
import 'github_corpus.dart';

/// Default path to the committed `0.2.1` `MarkdownOptions()` HTML golden.
const String defaultOptionsGoldenPath =
    'tool/default_options_golden_0.2.1.json';

/// Collects every Markdown input across `corpus/` (`extensions`, `security`,
/// `github/inputs`, `streaming`, and `spec`) in deterministic key order.
Map<String, String> loadAllCorpusMarkdownInputs({String workspaceRoot = '.'}) {
  final Map<String, String> inputs = <String, String>{};

  void addMarkdownDirectory(String relativeDir) {
    final Directory dir = Directory(
      resolveWorkspacePath(workspaceRoot, relativeDir),
    );
    if (!dir.existsSync()) {
      throw StateError('Missing corpus directory: ${dir.path}');
    }
    final List<File> files =
        dir
            .listSync()
            .whereType<File>()
            .where((File f) => f.path.endsWith('.md'))
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));
    for (final File f in files) {
      final String name = f.uri.pathSegments.last;
      inputs['$relativeDir/$name'] = f.readAsStringSync();
    }
  }

  addMarkdownDirectory('corpus/extensions');
  addMarkdownDirectory('corpus/security');
  addMarkdownDirectory('corpus/github/inputs');

  // Streaming incremental edit sequences (initial + final edited source).
  final File incFile = File(
    resolveWorkspacePath(
      workspaceRoot,
      'corpus/streaming/incremental_edits.json',
    ),
  );
  final Map<String, Object?> incJson =
      jsonDecode(incFile.readAsStringSync()) as Map<String, Object?>;
  final List<Object?> sequences = incJson['sequences'] as List<Object?>;
  for (final Object? rawSeq in sequences) {
    final Map<String, Object?> seq = rawSeq as Map<String, Object?>;
    final String id = seq['id'] as String;
    String current = seq['initialSource'] as String;
    inputs['corpus/streaming/incremental_edits.json#$id:initial'] = current;
    final List<Object?> edits = seq['edits'] as List<Object?>;
    for (final Object? rawEdit in edits) {
      final Map<String, Object?> edit = rawEdit as Map<String, Object?>;
      final int start = edit['startOffset'] as int;
      final int del = edit['deleteLength'] as int;
      final String ins = edit['insertText'] as String;
      current = current.replaceRange(start, start + del, ins);
    }
    inputs['corpus/streaming/incremental_edits.json#$id:final'] = current;
  }

  // Streaming chunk scenarios (concatenated full Markdown).
  final File streamFile = File(
    resolveWorkspacePath(
      workspaceRoot,
      'corpus/streaming/llm_response_chunks.json',
    ),
  );
  final Map<String, Object?> streamJson =
      jsonDecode(streamFile.readAsStringSync()) as Map<String, Object?>;
  final List<Object?> scenarios = streamJson['scenarios'] as List<Object?>;
  for (final Object? rawScen in scenarios) {
    final Map<String, Object?> scen = rawScen as Map<String, Object?>;
    final String id = scen['id'] as String;
    final List<Object?> chunks = scen['chunks'] as List<Object?>;
    inputs['corpus/streaming/llm_response_chunks.json#$id'] = chunks
        .cast<String>()
        .join();
  }

  // Specification suites (`commonmark`, `gfm_spec`, `gfm_extensions`).
  final List<SpecTestCase> cmCases = loadCommonMarkSpecJson(
    resolveWorkspacePath(workspaceRoot, commonMarkSpecPath),
  );
  for (final SpecTestCase c in cmCases) {
    inputs['$commonMarkSpecPath#${c.exampleNumber}'] = c.markdown;
  }

  final List<SpecTestCase> gfmCases = loadCmarkTxtSpec(
    resolveWorkspacePath(workspaceRoot, gfmSpecPath),
    suite: 'gfm_spec',
  );
  for (final SpecTestCase c in gfmCases) {
    inputs['$gfmSpecPath#${c.exampleNumber}'] = c.markdown;
  }

  final List<SpecTestCase> extCases = loadCmarkTxtSpec(
    resolveWorkspacePath(workspaceRoot, gfmExtensionsPath),
    suite: 'gfm_extensions',
  );
  for (final SpecTestCase c in extCases) {
    inputs['$gfmExtensionsPath#${c.exampleNumber}'] = c.markdown;
  }

  return inputs;
}

/// Renders every corpus input under `const MarkdownOptions()` using [engine].
Map<String, String> renderCorpusWithDefaultOptions({
  String workspaceRoot = '.',
  MarkdownEngine engine = const MarkdownEngine(),
}) {
  final Map<String, String> inputs = loadAllCorpusMarkdownInputs(
    workspaceRoot: workspaceRoot,
  );
  final List<String> keys = inputs.keys.toList()..sort();
  return <String, String>{
    for (final String k in keys)
      k: engine.renderToHtml(inputs[k]!, options: const MarkdownOptions()),
  };
}

/// Writes [defaultOptionsGoldenPath] under [workspaceRoot] from the current
/// `MarkdownEngine` (`origin/main` `0.2.1` baseline).
void writeDefaultOptionsGoldenFile({
  String workspaceRoot = '.',
  String goldenPath = defaultOptionsGoldenPath,
  String originMainCommit = '3ab36c9',
}) {
  final Map<String, String> outputs = renderCorpusWithDefaultOptions(
    workspaceRoot: workspaceRoot,
  );
  final Map<String, Object?> payload = <String, Object?>{
    'schemaVersion': 1,
    'baselineVersion': '0.2.1',
    'originMainCommit': originMainCommit,
    'generatedBy': 'dart run tool/generate_default_options_golden.dart',
    'entryCount': outputs.length,
    'outputs': outputs,
  };
  final String resolved = resolveWorkspacePath(workspaceRoot, goldenPath);
  final String encoded = const JsonEncoder.withIndent(
    '  ',
  ).convert(payload).replaceAll('\uFFFD', r'\ufffd');
  File(resolved).writeAsStringSync('$encoded\n');
}

/// Verifies that `const MarkdownOptions()` rendering across every corpus input
/// matches the committed [goldenPath] `0.2.1` baseline, returning drift issues.
List<String> verifyDefaultOptionsGolden({
  String workspaceRoot = '.',
  String goldenPath = defaultOptionsGoldenPath,
  MarkdownEngine engine = const MarkdownEngine(),
}) {
  final File file = File(resolveWorkspacePath(workspaceRoot, goldenPath));
  if (!file.existsSync()) {
    return <String>['Missing default options golden file: $goldenPath'];
  }
  final Map<String, Object?> decoded =
      jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final Map<String, Object?> expectedRaw =
      decoded['outputs'] as Map<String, Object?>;
  final Map<String, String> expected = <String, String>{
    for (final MapEntry<String, Object?> e in expectedRaw.entries)
      e.key: e.value as String,
  };
  final Map<String, String> actual = renderCorpusWithDefaultOptions(
    workspaceRoot: workspaceRoot,
    engine: engine,
  );

  final List<String> issues = <String>[];
  final int? entryCount = decoded['entryCount'] as int?;
  if (entryCount != expected.length) {
    issues.add(
      'Golden entryCount ($entryCount) != outputs.length (${expected.length}).',
    );
  }
  for (final String key in expected.keys) {
    if (!actual.containsKey(key)) {
      issues.add('Missing corpus input key in live workspace: $key');
    } else if (actual[key] != expected[key]) {
      issues.add('MarkdownOptions() HTML drift on $key');
    }
  }
  for (final String key in actual.keys) {
    if (!expected.containsKey(key)) {
      issues.add('Uncovered corpus input key missing from golden: $key');
    }
  }
  return issues;
}
