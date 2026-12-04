import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// Documents whose first footnote citation arrives after plain text has
/// streamed through the fast append paths for a paragraph, a list item and a
/// table row.
const Map<String, String> _documents = <String, String>{
  'paragraph':
      'First paragraph without notes.\n\nSecond paragraph, still plain text '
      'for a while.\n\nThird paragraph cites [^late] only here.\n\nEnd.\n',
  'list':
      '- plain item one\n- plain item two\n- third item cites [^late] now\n'
      '- last item\n',
  'table':
      '| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n| late [^late] | 6 |\n'
      '| 7 | 8 |\n',
  'quote': '> plain quote line\n> another plain line\n> cites [^late] here\n',
  'defined and undefined':
      'Plain start.\n\nPlain middle.\n\nUndefined [^late] and defined [^d].\n\n'
      '[^d]: The note.\n',
  'two citations':
      'Plain.\n\nOne [^a] arrives late.\n\nPlain again.\n\nTwo [^b] later.\n',
  'citation a later code span swallows':
      'Plain.\n\nText `code [^gone] still code` and a real [^z] at the end.\n',
  'citation defined later':
      'Plain.\n\nCites [^n] and [^m] early in a paragraph that keeps going\n'
      'onto a second line.\n\nPlain.\n\n[^n]: Defined after the citation.\n',
};

List<SourceSpan> _spans(MarkdownDocument doc) => <SourceSpan>[
  for (final MarkdownFootnoteReference r in doc.undefinedFootnoteReferences)
    r.span,
];

void main() {
  const MarkdownOptions options = MarkdownOptions.extended();
  const MarkdownEngine engine = MarkdownEngine(defaultOptions: options);

  _documents.forEach((String name, String source) {
    group('a citation that arrives late in a $name stream', () {
      final MarkdownDocument full = engine.parse(source);

      for (final int size in <int>[1, 2, 5, 9, 16, 64]) {
        test('chunks of $size match the full parse at every append', () {
          final StreamingMarkdownController controller =
              StreamingMarkdownController(engine: engine, options: options);
          for (int i = 0; i < source.length; i += size) {
            final int end = i + size > source.length ? source.length : i + size;
            final MarkdownDocument snapshot = controller.append(
              source.substring(i, end),
            );
            final MarkdownDocument prefix = engine.parse(
              source.substring(0, end),
            );
            expect(
              _spans(snapshot),
              _spans(prefix),
              reason: 'after ${source.substring(0, end)}',
            );
          }
          final MarkdownDocument finished = controller.finish();
          expect(_spans(finished), _spans(full));
          expect(finished.toHtml(), full.toHtml());
          expect(full.undefinedFootnoteReferences, isNotEmpty);
        });
      }

      test('replaceText that removes and restores the citations matches '
          'the full parse', () {
        final String removed = source.replaceAll('[^', '[ ');
        final MarkdownDocument removedFull = engine.parse(removed);
        final StreamingMarkdownController controller =
            StreamingMarkdownController(engine: engine, options: options);
        controller.append(source);
        final MarkdownDocument afterRemoval = controller.replaceText(removed);
        expect(_spans(afterRemoval), _spans(removedFull));
        expect(removedFull.undefinedFootnoteReferences, isEmpty);
        final MarkdownDocument afterRestore = controller.replaceText(source);
        expect(_spans(afterRestore), _spans(full));
        final MarkdownDocument finished = controller.finish();
        expect(_spans(finished), _spans(full));
        expect(finished.toHtml(), full.toHtml());
      });
    });
  });
}
