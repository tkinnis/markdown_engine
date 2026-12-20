import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show ResumableBoundaryTable;
import 'package:markdown_engine/src/document.dart'
    show cachedResumableBoundaries;
import 'package:test/test.dart';

/// HTML that shares an HTML block with the end tag of a folded `<details>`
/// or `<div align>` container: the HTML before the end tag stays inside the
/// container and the HTML after it follows the container, as GitHub's file
/// view renders them.
const MarkdownEngine _engine = MarkdownEngine();

const Map<String, MarkdownOptions> _presets = <String, MarkdownOptions>{
  'github': MarkdownOptions.github(),
  'githubComment': MarkdownOptions.githubComment(),
  'extended resolveHtml': MarkdownOptions.extended(resolveHtml: true),
  'extended': MarkdownOptions.extended(),
};

/// Each input with the body GitHub's file view gives for it, white space
/// between tags removed.
const List<({String name, String source, String github})>
_cases = <({String name, String source, String github})>[
  (
    name: 'top level, end tag on its own line',
    source:
        '<details>\n<summary>S</summary>\n\nText\n\n<p>X</p>\n</details>\n\nAfter.\n',
    github:
        '<details><summary>S</summary><p>Text</p><p>X</p></details><p>After.</p>',
  ),
  (
    name: 'top level, end tag on the HTML line',
    source:
        '<details>\n<summary>S</summary>\n\nText\n\n<p>X</p></details>\n\nAfter.\n',
    github:
        '<details><summary>S</summary><p>Text</p><p>X</p></details><p>After.</p>',
  ),
  (
    name: 'in a quote, end tag on its own line',
    source:
        '> <details>\n> <summary>S</summary>\n>\n> Text\n>\n> <p>X</p>\n> </details>\n\nAfter.\n',
    github:
        '<blockquote><details><summary>S</summary><p>Text</p><p>X</p></details></blockquote><p>After.</p>',
  ),
  (
    name: 'in a quote, end tag on the HTML line',
    source:
        '> <details>\n> <summary>S</summary>\n>\n> Text\n>\n> <p>X</p></details>\n\nAfter.\n',
    github:
        '<blockquote><details><summary>S</summary><p>Text</p><p>X</p></details></blockquote><p>After.</p>',
  ),
  (
    name: 'in a list item, end tag on its own line',
    source:
        '- <details>\n  <summary>S</summary>\n\n  Text\n\n  <p>X</p>\n  </details>\n\nAfter.\n',
    github:
        '<ul><li><details><summary>S</summary><p>Text</p><p>X</p></details></li></ul><p>After.</p>',
  ),
  (
    name: 'in a list item, end tag on the HTML line',
    source:
        '- <details>\n  <summary>S</summary>\n\n  Text\n\n  <p>X</p></details>\n\nAfter.\n',
    github:
        '<ul><li><details><summary>S</summary><p>Text</p><p>X</p></details></li></ul><p>After.</p>',
  ),
  (
    name: 'HTML after the end tag',
    source:
        '<details>\n<summary>S</summary>\n\nText\n\n</details>\n<p>Y</p>\n\nAfter.\n',
    github:
        '<details><summary>S</summary><p>Text</p></details><p>Y</p><p>After.</p>',
  ),
  (
    name: 'HTML before and after the end tag',
    source:
        '<details>\n<summary>S</summary>\n\nText\n\n<p>X</p>\n</details>\n<p>Y</p>\n\nAfter.\n',
    github:
        '<details><summary>S</summary><p>Text</p><p>X</p></details><p>Y</p><p>After.</p>',
  ),
  (
    name: 'nested, both end tags in one HTML block',
    source:
        '<details>\n<summary>A</summary>\n\n<details>\n<summary>B</summary>\n\nInner\n\n<p>X</p>\n</details>\n<p>Y</p>\n</details>\n\nAfter.\n',
    github:
        '<details><summary>A</summary><details><summary>B</summary><p>Inner</p><p>X</p></details><p>Y</p></details><p>After.</p>',
  ),
  (
    name: 'aligned div, HTML before the end tag',
    source: '<div align="center">\n\nText\n\n<p>X</p>\n</div>\n\nAfter.\n',
    github: '<div align="center"><p>Text</p><p>X</p></div><p>After.</p>',
  ),
  (
    name: 'aligned div, HTML after the end tag',
    source: '<div align="center">\n\nText\n\n</div>\n<p>Y</p>\n\nAfter.\n',
    github: '<div align="center"><p>Text</p></div><p>Y</p><p>After.</p>',
  ),
];

String _tagsOnly(String html) => html.replaceAll(RegExp(r'>\s+<'), '><').trim();

MarkdownDocument _streamed(String source, MarkdownOptions options) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  for (int i = 0; i < source.length; i += 3) {
    controller.append(
      source.substring(i, i + 3 < source.length ? i + 3 : source.length),
    );
  }
  return controller.finish();
}

void main() {
  group('HTML on the lines of a container end tag', () {
    for (final MapEntry<String, MarkdownOptions> preset in _presets.entries) {
      for (final c in _cases) {
        test('${preset.key}: ${c.name}', () {
          final MarkdownDocument doc = _engine.parse(
            c.source,
            options: preset.value,
          );
          expect(_tagsOnly(doc.toHtml()), c.github);
        });
      }
    }

    test('the HTML before the end tag is a child of the details block, read '
        'as the paragraph it is, and the HTML after it is the next top-level '
        'block', () {
      const String source =
          '<details>\n<summary>S</summary>\n\nText\n\n<p>X</p>\n</details>\n<p>Y</p>\n\nAfter.\n';
      final MarkdownDocument doc = _engine.parse(
        source,
        options: const MarkdownOptions.github(),
      );
      expect(doc.blocks, hasLength(3));
      final DetailsBlockNode details = doc.blocks[0] as DetailsBlockNode;
      expect(details.children, hasLength(2));
      expect(details.children[0], isA<ParagraphNode>());
      final ParagraphNode before = details.children[1] as ParagraphNode;
      expect(before.toPlainText().trim(), 'X');
      expect(
        source.substring(before.span.startOffset, before.span.endOffset),
        startsWith('<p>X</p>'),
      );
      expect(before.span.startLine, 6);
      expect(before.span.endLine, 6);
      expect(details.span.startOffset, 0);
      expect(details.span.endLine, 7);
      expect(
        source.substring(details.span.startOffset, details.span.endOffset),
        startsWith('<details>'),
      );
      expect(
        source.substring(0, details.span.endOffset).trimRight(),
        endsWith('</details>'),
      );
      final HtmlBlockNode after = doc.blocks[1] as HtmlBlockNode;
      expect(after.span.startLine, 8);
      expect(
        source.substring(after.span.startOffset, after.span.endOffset),
        startsWith('<p>Y</p>'),
      );
      expect(doc.blocks[2], isA<ParagraphNode>());
    });

    // Mutation: count a closing block's net tag depth over the whole block
    // instead of stopping at the end tag -> the open tag after it keeps the
    // container open and no boundary is recorded after the block.
    for (final (String tag, String open) in <(String, String)>[
      ('details', '<details>\n<summary>S</summary>'),
      ('div', '<div align="center">'),
    ]) {
      test('the container state ends at the $tag end tag, so a start tag '
          'after it on the block lines opens no container', () {
        final String source =
            '$open\n\nText\n\n</$tag>\n<$tag>body\n\nAfter.\n';
        final MarkdownDocument doc = _engine.parse(
          source,
          options: const MarkdownOptions.github(),
        );
        final ResumableBoundaryTable table = cachedResumableBoundaries(doc)!;
        expect(<int>[
          for (int q = 0; q < table.length; q++) table.offsetAt(q),
        ], contains(source.indexOf('After.')));
      });
    }

    for (final String name in <String>['github', 'extended resolveHtml']) {
      final MarkdownOptions options = _presets[name]!;
      test('$name: a streamed parse and an incremental edit equal a fresh '
          'parse', () {
        const IncrementalMarkdownParser incremental =
            IncrementalMarkdownParser();
        for (final c in _cases) {
          final MarkdownDocument fresh = _engine.parse(
            c.source,
            options: options,
          );
          expect(
            _streamed(c.source, options).toHtml(),
            fresh.toHtml(),
            reason: c.name,
          );
          for (final String edit in <String>['After.', 'Text', '<p>X</p>']) {
            if (!c.source.contains(edit)) {
              continue;
            }
            final String edited = c.source.replaceFirst(edit, '${edit}z');
            final IncrementalParseResult result = incremental.parseIncremental(
              edited,
              previousDocument: fresh,
              options: options,
            );
            expect(
              result.document.toHtml(),
              _engine.parse(edited, options: options).toHtml(),
              reason: '${c.name}: edit $edit',
            );
          }
        }
      });
    }
  });
}
