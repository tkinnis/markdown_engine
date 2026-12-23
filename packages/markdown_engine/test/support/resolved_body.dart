/// Expects the exported body of a document whose raw HTML is resolved, by
/// every way the document can be reached.
library;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser(
  engine: _engine,
);

const List<({String name, MarkdownOptions options})> resolvingPresets =
    <({String name, MarkdownOptions options})>[
      (name: 'github', options: MarkdownOptions.github()),
      (name: 'resolveHtml', options: MarkdownOptions(resolveHtml: true)),
    ];

const List<({String name, MarkdownOptions options})> commentPreset =
    <({String name, MarkdownOptions options})>[
      (name: 'githubComment', options: MarkdownOptions.githubComment()),
    ];

const List<({String name, MarkdownOptions options})> githubPreset =
    <({String name, MarkdownOptions options})>[
      (name: 'github', options: MarkdownOptions.github()),
    ];

String _bodyOf(MarkdownDocument document) => document.toHtml().trimRight();

MarkdownDocument _stream(String source, MarkdownOptions options, int size) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: _engine,
    options: options,
  );
  for (int i = 0; i < source.length; i += size) {
    final int end = i + size < source.length ? i + size : source.length;
    controller.append(source.substring(i, end));
  }
  return controller.finish();
}

/// [source] reached by inserting the character at [at].
MarkdownDocument _typedAt(String source, int at, MarkdownOptions options) {
  final String before = source.replaceRange(at, at + 1, '');
  return _incremental
      .parseIncremental(
        source,
        previousDocument: _engine.parse(before, options: options),
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
        options: options,
      )
      .document;
}

/// Expects [source] to export as [body] under [presets], parsed whole,
/// streamed in chunks of one and three code units, and reached by typing any
/// one of its characters.
void expectBody(
  String source,
  String body, {
  List<({String name, MarkdownOptions options})> presets = resolvingPresets,
}) {
  final String expected = body.trimRight();
  for (final ({String name, MarkdownOptions options}) preset in presets) {
    final MarkdownOptions options = preset.options;
    final String label = '${preset.name}: $source';
    expect(
      _bodyOf(_engine.parse(source, options: options)),
      expected,
      reason: label,
    );
    for (final int size in const <int>[1, 3]) {
      expect(
        _bodyOf(_stream(source, options, size)),
        expected,
        reason: 'streamed by $size, $label',
      );
    }
    for (int at = 0; at < source.length; at++) {
      expect(
        _bodyOf(_typedAt(source, at, options)),
        expected,
        reason: 'typed at $at, $label',
      );
    }
  }
}
