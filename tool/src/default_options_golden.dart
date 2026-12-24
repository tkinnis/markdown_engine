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

/// The five corpus sources the collector takes one check key from, as key
/// prefixes, in the order [collectMissingDefaultOptionsInputs] reads them.
/// Every key [loadAllCorpusMarkdownInputs] returns lies under one of them.
const List<String> defaultOptionsCheckSources = <String>[
  'corpus/extensions/',
  'corpus/security/',
  'corpus/github/inputs/',
  'corpus/streaming/',
  'corpus/spec/',
];

/// Splits the corpus [inputs] (key to Markdown) against the golden's
/// [goldenOutputs] for the `v0.2.1` renderer.
///
/// `keys` holds every input whose key has no golden entry. `check` holds, for
/// each of [defaultOptionsCheckSources] in order, the first key in sorted
/// order that is both an input and a golden entry: the renderer renders it
/// again so the merge can prove the reference renders what the golden holds.
/// An input under none of the sources, or a source with no such key, throws a
/// [StateError] naming it.
({Map<String, String> keys, Map<String, String> check})
collectMissingDefaultOptionsInputs({
  required Map<String, String> inputs,
  required Map<String, String> goldenOutputs,
}) {
  final List<String> sorted = inputs.keys.toList()..sort();
  for (final String key in sorted) {
    if (!defaultOptionsCheckSources.any(key.startsWith)) {
      throw StateError('corpus input outside every check source: $key');
    }
  }
  final Map<String, String> keys = <String, String>{
    for (final String key in sorted)
      if (!goldenOutputs.containsKey(key)) key: inputs[key]!,
  };
  final Map<String, String> check = <String, String>{};
  for (final String source in defaultOptionsCheckSources) {
    final String? first = sorted
        .where(
          (String key) =>
              key.startsWith(source) && goldenOutputs.containsKey(key),
        )
        .firstOrNull;
    if (first == null) {
      throw StateError('no committed golden entry to check under $source');
    }
    check[first] = inputs[first]!;
  }
  return (keys: keys, check: check);
}

/// Writes the collector's file to [outputPath]: the corpus under
/// [workspaceRoot] split against the `outputs` of [goldenPath] by
/// [collectMissingDefaultOptionsInputs], as a JSON object whose `keys` and
/// `check` map each key to its Markdown. Renders nothing, and returns the two
/// counts.
({int missing, int check}) writeMissingDefaultOptionsInputs({
  String workspaceRoot = '.',
  String goldenPath = defaultOptionsGoldenPath,
  required String outputPath,
}) {
  final Map<String, Object?> golden =
      jsonDecode(
            File(
              resolveWorkspacePath(workspaceRoot, goldenPath),
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  final ({Map<String, String> keys, Map<String, String> check}) collected =
      collectMissingDefaultOptionsInputs(
        inputs: loadAllCorpusMarkdownInputs(workspaceRoot: workspaceRoot),
        goldenOutputs: _stringMap(golden['outputs'], 'golden outputs'),
      );
  final String encoded = const JsonEncoder.withIndent('  ').convert(
    <String, Object?>{'keys': collected.keys, 'check': collected.check},
  );
  File(outputPath).writeAsStringSync('$encoded\n');
  return (missing: collected.keys.length, check: collected.check.length);
}

/// Merges the `v0.2.1` renderer's file, [rendered] (a JSON object whose
/// `keys` and `check` map each key to its HTML, and whose `referenceCommit`
/// names the reference checkout's commit), into the decoded [golden] and
/// returns the merged golden; neither argument changes.
///
/// It refuses, with a [StateError], a rendered file without a
/// `referenceCommit` or without a check key, a `referenceCommit` other than
/// the golden's `generatorEngineRef` when it has one, a check key without a
/// committed
/// entry, a check output that differs from the committed entry (the reference
/// is not the checkout the golden was made from), and a key that already has
/// an entry (an existing entry is never rewritten). The merged golden holds
/// every committed entry and the new keys, in key order; `entryCount` is the
/// new number of entries and `generatorEngineRef` the reference commit, which
/// goes just before `entryCount` when the golden has none. Every other field,
/// `baselineVersion`, `originMainCommit` and `intendedDifferences` among them,
/// is kept as it is.
Map<String, Object?> mergeReferenceDefaultOptions({
  required Map<String, Object?> golden,
  required Map<String, Object?> rendered,
}) {
  final Map<String, String> outputs = _stringMap(
    golden['outputs'],
    'golden outputs',
  );
  final Map<String, String> keys = _stringMap(rendered['keys'], 'keys');
  final Map<String, String> check = _stringMap(rendered['check'], 'check');
  final Object? referenceCommit = rendered['referenceCommit'];
  if (referenceCommit is! String || referenceCommit.trim().isEmpty) {
    throw StateError('the rendered file has no referenceCommit');
  }
  final String engineRef = referenceCommit.trim();
  final Object? recordedRef = golden['generatorEngineRef'];
  if (recordedRef != null && recordedRef != engineRef) {
    throw StateError(
      'the rendered file comes from $engineRef, and the golden from '
      '$recordedRef',
    );
  }
  if (check.isEmpty) {
    throw StateError('the rendered file checks no committed key');
  }
  final List<String> checkKeys = check.keys.toList()..sort();
  for (final String key in checkKeys) {
    final String? committed = outputs[key];
    if (committed == null) {
      throw StateError('check key has no committed golden entry: $key');
    }
    if (committed != check[key]) {
      throw StateError(
        'reference output differs from the committed golden for $key',
      );
    }
  }
  final List<String> newKeys = keys.keys.toList()..sort();
  for (final String key in newKeys) {
    if (outputs.containsKey(key)) {
      throw StateError('an existing entry is never rewritten: $key');
    }
  }
  final List<String> mergedKeys = <String>[...outputs.keys, ...newKeys]..sort();
  final Map<String, String> mergedOutputs = <String, String>{
    for (final String key in mergedKeys) key: outputs[key] ?? keys[key]!,
  };
  final Map<String, Object?> merged = <String, Object?>{};
  for (final MapEntry<String, Object?> e in golden.entries) {
    switch (e.key) {
      case 'entryCount':
        if (!golden.containsKey('generatorEngineRef')) {
          merged['generatorEngineRef'] = engineRef;
        }
        merged['entryCount'] = mergedOutputs.length;
      case 'generatorEngineRef':
        merged['generatorEngineRef'] = engineRef;
      case 'outputs':
        merged['outputs'] = mergedOutputs;
      default:
        merged[e.key] = e.value;
    }
  }
  merged['generatorEngineRef'] ??= engineRef;
  merged['entryCount'] ??= mergedOutputs.length;
  return merged;
}

/// Reads the golden at [goldenPath] and the rendered file at [renderedPath],
/// merges them with [mergeReferenceDefaultOptions], and writes the golden
/// back with [encodeDefaultOptionsGolden]. Returns the number of keys added,
/// the new `entryCount`, and the recorded `generatorEngineRef`.
({int added, int entryCount, String generatorEngineRef})
mergeReferenceDefaultOptionsFile({
  String workspaceRoot = '.',
  String goldenPath = defaultOptionsGoldenPath,
  required String renderedPath,
}) {
  final File goldenFile = File(resolveWorkspacePath(workspaceRoot, goldenPath));
  final Map<String, Object?> golden =
      jsonDecode(goldenFile.readAsStringSync()) as Map<String, Object?>;
  final Map<String, Object?> rendered =
      jsonDecode(File(renderedPath).readAsStringSync()) as Map<String, Object?>;
  final Map<String, Object?> merged = mergeReferenceDefaultOptions(
    golden: golden,
    rendered: rendered,
  );
  goldenFile.writeAsStringSync(encodeDefaultOptionsGolden(merged));
  final int entryCount = merged['entryCount']! as int;
  return (
    added: entryCount - (golden['outputs']! as Map<String, Object?>).length,
    entryCount: entryCount,
    generatorEngineRef: merged['generatorEngineRef']! as String,
  );
}

/// The golden file's text for [golden]: two-space indented JSON with U+FFFD
/// written as `\ufffd`, and a final newline.
String encodeDefaultOptionsGolden(Map<String, Object?> golden) {
  final String encoded = const JsonEncoder.withIndent(
    '  ',
  ).convert(golden).replaceAll('\ufffd', r'\ufffd');
  return '$encoded\n';
}

Map<String, String> _stringMap(Object? raw, String label) {
  if (raw is! Map<String, Object?>) {
    throw StateError('$label is not a map');
  }
  return <String, String>{
    for (final MapEntry<String, Object?> e in raw.entries)
      e.key: e.value is String
          ? e.value! as String
          : throw StateError('$label entry is not a string: ${e.key}'),
  };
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
///   sub-bullets of a `- **Output Differs From 0.2.1**:` bullet of a release
///   after 0.2.1 in [changelogText] (see [outputDiffersChangelogLines]).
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

/// The sub-bullets of the `- **Output Differs From 0.2.1**:` bullets of the
/// releases after 0.2.1 in [changelogText], each without its `  - ` marker.
///
/// The releases after 0.2.1 are the `## ` sections above the `## 0.2.1` one,
/// the newest first: a change stays named by the release that made it.
///
/// The bullet is a line that starts with `- **Output Differs From 0.2.1**:`
/// at column 0; its sub-bullets are the consecutive lines after it that start
/// with `  - `, and the first line that does not ends them. A line anywhere
/// else, including a sub-bullet of another bullet or one in the section of
/// 0.2.1 or of an older release, is not read.
Set<String> outputDiffersChangelogLines(String changelogText) {
  const String bullet = '- **Output Differs From 0.2.1**:';
  const String subBullet = '  - ';
  final Set<String> lines = <String>{};
  bool inRelease = false;
  bool inBullet = false;
  for (final String raw in const LineSplitter().convert(changelogText)) {
    if (raw.startsWith('## ')) {
      if (raw.trimRight() == '## 0.2.1') {
        break;
      }
      inRelease = true;
      inBullet = false;
      continue;
    }
    if (!inRelease) {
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
