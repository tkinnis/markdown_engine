import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// Sources holding one unresolved `[^x]` citation inside a details summary or
/// a figure caption, with the document line the citation sits on.
final Map<String, int> _lineBySource = <String, int>{
  '<details>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n': 2,
  '<details open>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n': 2,
  '<details>\n<summary>Hello [^x]   </summary>\n\nbody\n</details>\n': 2,
  '<details><summary>A [^x]</summary>\n\nbody\n</details>\n': 1,
  // The citation on the first line of a multi-line summary.
  '<details>\n<summary>First [^x] line\nsecond line</summary>\n\nbody\n'
          '</details>\n':
      2,
  // The citation on the last line of a multi-line summary.
  '<details>\n<summary>First line\nsecond [^x] line</summary>\n\nbody\n'
          '</details>\n':
      3,
  'intro\n\n<details>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n': 4,
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>Cap [^x] tion</figcaption>\n</figure>\n':
      3,
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>\nCap\n[^x] tion  \n</figcaption>\n</figure>\n':
      5,
  // The citation on the first line of a multi-line caption.
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>First [^x]\nsecond</figcaption>\n</figure>\n':
      3,
  // The citation on the last line of a multi-line caption.
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>First\nsecond [^x]</figcaption>\n</figure>\n':
      4,
  // The closing figure tag on the caption's line.
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>Cap [^x]</figcaption></figure>\n':
      3,
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>Cap [^x]  </figcaption>  </figure>\n':
      3,
  '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>Cap [^x]</figcaption>   </figure>\n':
      3,
};

List<SourceSpan> _spans(MarkdownDocument doc) => <SourceSpan>[
  for (final MarkdownFootnoteReference r in doc.undefinedFootnoteReferences)
    r.span,
];

void main() {
  const MarkdownOptions options = MarkdownOptions.extended();
  const MarkdownEngine engine = MarkdownEngine(defaultOptions: options);

  group('unresolved footnote citations inside details and figure text', () {
    _lineBySource.forEach((String source, int line) {
      final String name = source.replaceAll('\n', r'\n');

      test('full parse puts the span of $name on the citation', () {
        final MarkdownDocument doc = engine.parse(source);
        expect(doc.undefinedFootnoteReferences, hasLength(1));
        final MarkdownFootnoteReference ref =
            doc.undefinedFootnoteReferences.single;
        final int at = source.indexOf('[^x]');
        expect(ref.label, 'x');
        expect(ref.span.startOffset, at);
        expect(ref.span.endOffset, at + 4);
        expect(ref.span.startLine, line);
        expect(ref.span.endLine, line);
      });

      test('streaming in chunks gives the full parse spans of $name', () {
        final List<SourceSpan> expected = _spans(engine.parse(source));
        for (final int size in <int>[1, 3, 7, 16]) {
          final StreamingMarkdownController controller =
              StreamingMarkdownController(engine: engine, options: options);
          for (int i = 0; i < source.length; i += size) {
            controller.append(
              source.substring(
                i,
                i + size > source.length ? source.length : i + size,
              ),
            );
          }
          expect(_spans(controller.finish()), expected, reason: 'size $size');
        }
      });

      test('an incremental edit gives the full parse spans of $name', () {
        const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: engine,
        );
        final MarkdownDocument previous = engine.parse(source);
        for (final String edited in <String>[
          '$source\ntrailing paragraph\n',
          'leading paragraph\n\n$source',
        ]) {
          final IncrementalParseResult result = parser.parseIncremental(
            edited,
            previousDocument: previous,
          );
          expect(
            _spans(result.document),
            _spans(engine.parse(edited)),
            reason: edited,
          );
        }
      });
    });

    test('the spans of one document are the same before and after toHtml', () {
      const String source =
          '<details>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n\n'
          '<figure>\n<img src="a.png" alt="a">\n'
          '<figcaption>Cap [^x]</figcaption>\n</figure>\n';
      final MarkdownDocument doc = engine.parse(source);
      final List<SourceSpan> before = _spans(doc);
      doc.toHtml();
      expect(_spans(doc), before);
      expect(before, hasLength(2));
    });
  });
}
