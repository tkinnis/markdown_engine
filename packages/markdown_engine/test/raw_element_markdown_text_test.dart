// Markdown blocks inside raw elements that hold inline content or verbatim
// text (`summary`, `dt`, `td`, `pre`): the nodes hold the blocks' text.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const Map<String, MarkdownOptions> _presets = <String, MarkdownOptions>{
  'github': MarkdownOptions.github(),
  'resolveHtml': MarkdownOptions(resolveHtml: true),
};

String _facts(MarkdownDocument document) => <Object?>[
  document.toHtml(),
  document.toPlainText(),
  document.toPlainText(style: MarkdownTextStyle.rendered),
  document.outline,
].join('\u0001');

Iterable<MarkdownBlockNode> _walk(List<MarkdownBlockNode> blocks) sync* {
  for (final MarkdownBlockNode block in blocks) {
    yield block;
    yield* switch (block) {
      HtmlBlockNode() => _walk(block.resolvedBlocks),
      DetailsBlockNode() => _walk(block.children),
      AlignedBlockNode() => _walk(block.children),
      _ => const <MarkdownBlockNode>[],
    };
  }
}

T _only<T extends MarkdownBlockNode>(String source, MarkdownOptions options) =>
    _walk(_engine.parse(source, options: options).blocks).whereType<T>().single;

void _expectSameByStreamAndEdit(String source, MarkdownOptions options) {
  final String fresh = _facts(_engine.parse(source, options: options));
  for (final int step in <int>[1, 7]) {
    final StreamingMarkdownController stream = StreamingMarkdownController(
      engine: _engine,
      options: options,
    );
    for (int i = 0; i < source.length; i += step) {
      stream.append(
        source.substring(
          i,
          i + step < source.length ? i + step : source.length,
        ),
      );
    }
    expect(_facts(stream.finish()), fresh, reason: 'streamed by $step');
  }
  final int at = source.indexOf('qa');
  final String without = source.replaceRange(at, at + 1, '');
  final MarkdownDocument edited =
      const IncrementalMarkdownParser(engine: _engine)
          .parseIncremental(
            source,
            previousDocument: _engine.parse(without, options: options),
            edit: MarkdownTextEdit.lengths(startOffset: at, insertedLength: 1),
            options: options,
          )
          .document;
  expect(_facts(edited), fresh, reason: 'edited');
}

void main() {
  for (final MapEntry<String, MarkdownOptions> preset in _presets.entries) {
    final MarkdownOptions options = preset.value;
    group(preset.key, () {
      // Mutation: skip an element that stands for a Markdown block in
      // `_appendInlineNode`.
      for (final (String content, String text) in <(String, String)>[
        ('qa **qb**', 'qa qb'),
        ('qa\n\nqb', 'qa qb'),
        ('- qa\n- qb', 'qa qb'),
        ('```\nqa\n```', 'qa'),
        ('## qa', 'qa'),
        ('<div>\n\nqa\n\n</div>', 'qa'),
      ]) {
        test('summary holds ${content.replaceAll('\n', r'\n')}', () {
          final String source =
              '<details>\n<summary>\n\n$content\n\n</summary>\n\n'
              'body\n\n</details>\n';
          final DetailsBlockNode details = _only<DetailsBlockNode>(
            source,
            options,
          );
          expect(details.summary, text);
          _expectSameByStreamAndEdit(source, options);
        });
      }

      test('a Markdown paragraph in a summary keeps its inline nodes', () {
        // Mutation: give the summary the paragraph's text instead of its
        // inlines.
        const String source =
            '<details>\n<summary>\n\nqa **qb** `qc`\n\n</summary>\n\n'
            'body\n\n</details>\n';
        final DetailsBlockNode details = _only<DetailsBlockNode>(
          source,
          options,
        );
        expect(details.summaryInlines.whereType<StrongNode>(), hasLength(1));
        expect(details.summaryInlines.whereType<CodeSpanNode>(), hasLength(1));
      });

      test('a term holds the text of a Markdown paragraph', () {
        const String source =
            '<dl><dt>\n\nqa\n\n</dt><dd>\n\nqb\n\n</dd></dl>\n\nx\n';
        expect(
          _only<DefinitionListNode>(source, options).toPlainText(),
          allOf(contains('qa'), contains('qb')),
        );
        _expectSameByStreamAndEdit(source, options);
      });

      test('the text of a cell holds the text of its Markdown blocks', () {
        const String source =
            '<table><tr><td>\n\nqa\n\n- qb\n\n</td><td>qc</td></tr></table>'
            '\n\nx\n';
        final TableNode table = _only<TableNode>(source, options);
        expect(
          table.toPlainText(),
          stringContainsInOrder(<String>['qa', 'qb', 'qc']),
        );
        _expectSameByStreamAndEdit(source, options);
      });

      // Mutation: read a Markdown code block or table in a cell as the raw
      // `pre` or `table` element of the same name.
      for (final String content in <String>[
        '```\nqa\n```',
        '| qa | qb |\n|--|--|\n| qc | qd |',
      ]) {
        test('a cell holds ${content.replaceAll('\n', r'\n')}', () {
          final String source =
              '<table><tr><td>ra\n\n$content\n\n</td></tr></table>\n\nx\n';
          final String text = _only<TableNode>(source, options).toPlainText();
          for (final Match word in RegExp('q[a-d]').allMatches(content)) {
            expect(text, contains(word[0]));
          }
          _expectSameByStreamAndEdit(source, options);
        });
      }

      // Mutation: read only an element's children in
      // `_extractVerbatimPreText`.
      for (final (String source, String text) in <(String, String)>[
        (
          '<details>\n<pre>\ncode\n\nqa *b*\n</pre>\n</details>\n',
          'code\nqa b',
        ),
        ('<div><pre><code>\ncode\n\nqa\n\n* c\n</code></pre></div>\n', 'qa'),
      ]) {
        test('pre holds ${source.replaceAll('\n', r'\n')}', () {
          expect(_only<CodeBlockNode>(source, options).literal, contains(text));
          _expectSameByStreamAndEdit(source, options);
        });
      }
    });
  }
}
