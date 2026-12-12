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

/// Default path to the CHANGELOG whose **Output Differs From 0.2.1** bullet
/// names every intended difference.
const String defaultOptionsChangelogPath =
    'packages/markdown_engine/CHANGELOG.md';

/// Verifies that `const MarkdownOptions()` rendering across every corpus input
/// matches the committed [goldenPath] `0.2.1` baseline, returning drift issues.
///
/// It reads the golden's `outputs` (what `0.2.1` renders, never edited) and
/// its `intendedDifferences` (corpus key to `{changelog, output}`), renders
/// the corpus once with [engine], reads [changelogPath], and returns
/// [checkDefaultOptionsGolden]'s issues. A golden file that is missing, has
/// no `entryCount`, or holds an `intendedDifferences` entry without string
/// `changelog` and `output` is reported before anything is rendered.
List<String> verifyDefaultOptionsGolden({
  String workspaceRoot = '.',
  String goldenPath = defaultOptionsGoldenPath,
  MarkdownEngine engine = const MarkdownEngine(),
  String changelogPath = defaultOptionsChangelogPath,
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
  final int? entryCount = decoded['entryCount'] as int?;
  if (entryCount == null) {
    return <String>['Golden has no entryCount.'];
  }
  final Map<String, Object?> intendedRaw =
      decoded['intendedDifferences'] as Map<String, Object?>? ??
      const <String, Object?>{};
  final Map<String, ({String changelog, String output})> intended =
      <String, ({String changelog, String output})>{};
  final List<String> shapeIssues = <String>[];
  for (final MapEntry<String, Object?> e in intendedRaw.entries) {
    final Object? value = e.value;
    if (value is Map<String, Object?> &&
        value['changelog'] is String &&
        value['output'] is String) {
      intended[e.key] = (
        changelog: value['changelog']! as String,
        output: value['output']! as String,
      );
    } else {
      shapeIssues.add(
        'intendedDifferences entry needs string changelog and output: '
        '${e.key}',
      );
    }
  }
  if (shapeIssues.isNotEmpty) {
    return shapeIssues;
  }
  final File changelogFile = File(
    resolveWorkspacePath(workspaceRoot, changelogPath),
  );
  if (!changelogFile.existsSync()) {
    return <String>['Missing CHANGELOG: $changelogPath'];
  }
  final Map<String, String> actual = renderCorpusWithDefaultOptions(
    workspaceRoot: workspaceRoot,
    engine: engine,
  );
  return checkDefaultOptionsGolden(
    goldenOutputs: expected,
    intendedDifferences: intended,
    liveOutputs: actual,
    changelogText: changelogFile.readAsStringSync(),
    entryCount: entryCount,
  );
}

/// Checks the live `const MarkdownOptions()` output of every corpus input
/// against the `0.2.1` golden and its intended differences, returning one
/// issue per broken rule, each naming the rule and the key.
///
/// The rules, in the order their issues are written:
///
/// - [entryCount], when given, equals the number of [goldenOutputs].
/// - Every golden key is a key of [liveOutputs], and an unlisted key's live
///   output equals its golden entry (drift).
/// - Every live key has a golden entry.
/// - For each key of [intendedDifferences], in key order: it is a corpus
///   input (a key of [liveOutputs]); its `0.2.1` entry is still in
///   [goldenOutputs]; its live output equals its `output`; its `0.2.1` entry
///   differs from its `output`; and its `changelog` is, verbatim, one of the
///   sub-bullets of the `- **Output Differs From 0.2.1**:` bullet in the first
///   `## ` section of [changelogText] (see [outputDiffersChangelogLines]).
List<String> checkDefaultOptionsGolden({
  required Map<String, String> goldenOutputs,
  required Map<String, ({String changelog, String output})> intendedDifferences,
  required Map<String, String> liveOutputs,
  required String changelogText,
  int? entryCount,
}) {
  final List<String> issues = <String>[];
  if (entryCount != null && entryCount != goldenOutputs.length) {
    issues.add(
      'Golden entryCount ($entryCount) != outputs.length '
      '(${goldenOutputs.length}).',
    );
  }
  for (final MapEntry<String, String> e in goldenOutputs.entries) {
    final String? live = liveOutputs[e.key];
    if (live == null) {
      issues.add('Missing corpus input key in live workspace: ${e.key}');
    } else if (!intendedDifferences.containsKey(e.key) && live != e.value) {
      issues.add('MarkdownOptions() HTML drift on ${e.key}');
    }
  }
  for (final String key in liveOutputs.keys) {
    if (!goldenOutputs.containsKey(key)) {
      issues.add('Uncovered corpus input key missing from golden: $key');
    }
  }
  final Set<String> changelogLines = outputDiffersChangelogLines(changelogText);
  final List<String> listedKeys = intendedDifferences.keys.toList()..sort();
  for (final String key in listedKeys) {
    final ({String changelog, String output}) listed =
        intendedDifferences[key]!;
    final String? live = liveOutputs[key];
    final String? golden = goldenOutputs[key];
    if (live == null) {
      issues.add('listed key is not a corpus input: $key');
    }
    if (golden == null) {
      issues.add("listed key's 0.2.1 entry is missing from outputs: $key");
    }
    if (live != null && live != listed.output) {
      issues.add("listed key's live output differs from its output: $key");
    }
    if (golden != null && golden == listed.output) {
      issues.add("listed key's 0.2.1 entry equals its output: $key");
    }
    if (!changelogLines.contains(listed.changelog)) {
      issues.add('intended difference names no CHANGELOG entry: $key');
    }
  }
  return issues;
}

/// The sub-bullets of the `- **Output Differs From 0.2.1**:` bullet in the
/// first `## ` section of [changelogText], each without its `  - ` marker.
///
/// The bullet is a line that starts with `- **Output Differs From 0.2.1**:`
/// at column 0; its sub-bullets are the consecutive lines after it that start
/// with `  - `, and the first line that does not ends them. A line anywhere
/// else, including a sub-bullet of another bullet or of an older section,
/// is not read.
Set<String> outputDiffersChangelogLines(String changelogText) {
  const String bullet = '- **Output Differs From 0.2.1**:';
  const String subBullet = '  - ';
  final Set<String> lines = <String>{};
  bool inFirstSection = false;
  bool inBullet = false;
  for (final String raw in const LineSplitter().convert(changelogText)) {
    if (raw.startsWith('## ')) {
      if (inFirstSection) {
        break;
      }
      inFirstSection = true;
      continue;
    }
    if (!inFirstSection) {
      continue;
    }
    if (inBullet && raw.startsWith(subBullet)) {
      lines.add(raw.substring(subBullet.length));
      continue;
    }
    inBullet = raw.startsWith(bullet);
  }
  return lines;
}
