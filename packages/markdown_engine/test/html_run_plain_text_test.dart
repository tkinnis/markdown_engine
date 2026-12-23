import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _resolved = MarkdownOptions(resolveHtml: true);

/// Loose content after a raw element that holds blank lines, and the text the
/// block that carries it gives.
const List<({String name, String source, String text})> _cases =
    <({String name, String source, String text})>[
      (
        name: 'in a quote, without the quote markers',
        source: '> a <div>\n>\n> x\n>\n> </div> c\n> d\n',
        text: 'c d',
      ),
      (
        name: 'in a list item, without the indent',
        source: '- a <div>\n\n  x\n\n  </div> c\n  d\n',
        text: 'c d',
      ),
      (
        name: 'in a footnote, without the indent',
        source: 'x[^a]\n\n[^a]: t <div>b</div> c\n    d\n',
        text: 'c d',
      ),
      (
        name: 'without tags, and with character references read',
        source: '<div>\n\nx\n\n</div> c **q** <b>e</b> &amp; f\n',
        text: 'c **q** e & f',
      ),
      (
        name: 'in a quoted pre, with its line feeds',
        source: '> <div>\n>\n> x\n>\n> </div>\n> <pre>\n> a\n> b\n> </pre>\n',
        text: 'a\nb',
      ),
    ];

String _plain(MarkdownDocument document) => <String>[
  for (final MarkdownBlockNode block in document.blocks) block.toPlainText(),
  for (final FootnoteDefinitionNode note in document.footnotes)
    note.toPlainText(),
].join('\n');

void main() {
  group('Loose content of raw HTML spread over several blocks gives its '
      'text', () {
    for (final (:String name, :String source, :String text) in _cases) {
      test(name, () {
        final String full = _plain(_engine.parse(source, options: _resolved));
        expect(full, endsWith(text));
        expect(full, isNot(contains('>')));

        for (final int step in const <int>[1, 7]) {
          final StreamingMarkdownController stream =
              StreamingMarkdownController(engine: _engine, options: _resolved);
          for (int at = 0; at < source.length; at += step) {
            stream.append(
              source.substring(
                at,
                at + step < source.length ? at + step : source.length,
              ),
            );
          }
          stream.finish();
          expect(_plain(stream.document), full, reason: 'stream by $step');
          stream.dispose();
        }

        final int at = source.length - 1;
        final String before = '${source.substring(0, at)}!\n';
        final IncrementalParseResult edited =
            const IncrementalMarkdownParser(engine: _engine).parseIncremental(
              source,
              previousDocument: _engine.parse(before, options: _resolved),
              editStartOffset: at,
              editOldEndOffset: at + 1,
              editNewEndOffset: at,
              options: _resolved,
            );
        expect(_plain(edited.document), full, reason: 'edit');
      });
    }

    test('and a raw HTML block that stands alone gives its source', () {
      expect(
        _plain(_engine.parse('<div>c <b>e</b></div>\n', options: _resolved)),
        '<div>c <b>e</b></div>',
      );
    });
  });
}
