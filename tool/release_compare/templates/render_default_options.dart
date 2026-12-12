// Staged as `bin/render.dart` in a package whose only dependency is the
// v0.2.1 reference checkout's markdown_engine, so it imports nothing but the
// public library and dart: libraries.
import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

/// Renders every Markdown value of the input file's `keys` and `check` maps
/// with `MarkdownEngine().renderToHtml` under `const MarkdownOptions()`, and
/// writes the two maps of HTML by key, under `keys` and `check`, with the
/// commit given as the third argument under `referenceCommit`.
///
/// Usage: `dart run bin/render.dart <input.json> <output.json> <sha>`.
void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln(
      'Usage: dart run bin/render.dart <input.json> <output.json> '
      '<reference-commit>',
    );
    exitCode = 64;
    return;
  }
  final Map<String, Object?> input =
      jsonDecode(File(args[0]).readAsStringSync()) as Map<String, Object?>;
  const MarkdownEngine engine = MarkdownEngine();

  Map<String, String> render(String field) {
    final Map<String, Object?> sources = input[field]! as Map<String, Object?>;
    final List<String> keys = sources.keys.toList()..sort();
    return <String, String>{
      for (final String key in keys)
        key: engine.renderToHtml(
          sources[key]! as String,
          options: const MarkdownOptions(),
        ),
    };
  }

  final Map<String, Object?> output = <String, Object?>{
    'keys': render('keys'),
    'check': render('check'),
    'referenceCommit': args[2],
  };
  File(args[1]).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(output)}\n',
  );
}
