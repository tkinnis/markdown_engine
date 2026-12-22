// Under `resolveHtml` a raw `<h1>` to `<h6>` makes a heading wherever it
// stands, inside a paragraph or a list item too, and that heading takes its
// slug after every heading the stream has settled, as in a full parse.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

final List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('github', const MarkdownOptions.github()),
  ('extended', const MarkdownOptions.extended().copyWith(resolveHtml: true)),
];

/// Streams [text] in chunks of [size] code units: the HTML of every
/// snapshot, its heading ids among it, equals a full parse's of the buffer.
void _expectSnapshotsEqualFull(MarkdownOptions options, String text, int size) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final StreamingMarkdownController c = StreamingMarkdownController(
    engine: engine,
  );
  addTearDown(c.dispose);
  for (int i = 0; i < text.length; i += size) {
    final int end = i + size < text.length ? i + size : text.length;
    expect(
      c.append(text.substring(i, end)).toHtml(),
      engine.parse(text.substring(0, end)).toHtml(),
      reason: 'size $size after $end code units',
    );
  }
  expect(c.finish().toHtml(), engine.parse(text).toHtml());
}

void main() {
  for (final (String preset, MarkdownOptions options) in _presets) {
    test('a raw heading inside a paragraph takes its slug after the settled '
        'headings under $preset', () {
      // Mutation that must fail this test: give the tail's resolution the
      // settled heading texts only when Phase 1 saw a heading.
      for (final String text in <String>[
        '# H\n\n<b><h2>title</h2></b>\n\npara\n',
        '# H\n\n<b><h2>title\n\n',
        '# title\n\npara <h2>title</h2> b\n\nc\n',
      ]) {
        for (final int size in <int>[1, 3, 7, text.length]) {
          _expectSnapshotsEqualFull(options, text, size);
        }
      }
    });

    test('a raw heading that settles counts for the slugs after it under '
        '$preset', () {
      // Mutation that must fail this test: record the settled headings only
      // when Phase 1 saw a heading.
      const String text =
          '# H\n\n- x <h2>H</h2>\n- y\n\n<h2>H</h2>\n\n# H\n\nz\n';
      for (final int size in <int>[1, 3, 7]) {
        _expectSnapshotsEqualFull(options, text, size);
      }
    });

    test('a definition that resolves settled raw headings again keeps the '
        'slugs around them under $preset', () {
      // Mutation that must fail this test: give a settled run's resolution
      // the heading texts before it only when Phase 1 saw a heading.
      const String text =
          '# H\n\nx [l] <h2>H</h2> y\n\npara\n\n# H\n\nz\n\n[l]: /u\n\ny\n';
      for (final int size in <int>[1, 3, 7]) {
        _expectSnapshotsEqualFull(options, text, size);
      }
    });
  }
}
