import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine(
    defaultOptions: MarkdownOptions.extended(),
  );

  group(
    'unresolved footnote citations inside details summaries and figure captions',
    () {
      // Each source holds one `[^x]` citation with no definition; its span is
      // where the token sits in the source, on the line it is written on.
      final Map<String, int> lineBySource = <String, int>{
        '<details>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n': 2,
        '<details open>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n':
            2,
        '<details>\n<summary>Hello [^x]   </summary>\n\nbody\n</details>\n': 2,
        '<figure>\n<img src="a.png" alt="a">\n'
                '<figcaption>Cap [^x] tion</figcaption>\n</figure>\n':
            3,
        '<figure>\n<img src="a.png" alt="a">\n'
                '<figcaption>\nCap\n[^x] tion  \n</figcaption>\n</figure>\n':
            5,
        'intro\n\n<details>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n':
            4,
      };

      lineBySource.forEach((String source, int line) {
        test('the span of ${source.replaceAll('\n', r'\n')}', () {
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
      });

      test('reading the references after rendering gives the same spans', () {
        const String source =
            '<details>\n<summary>Hello [^x]</summary>\n\nbody\n</details>\n\n'
            '<figure>\n<img src="a.png" alt="a">\n'
            '<figcaption>Cap [^x]</figcaption>\n</figure>\n';
        final MarkdownDocument rendered = engine.parse(source)..toHtml();
        final MarkdownDocument untouched = engine.parse(source);
        expect(
          rendered.undefinedFootnoteReferences.map(
            (MarkdownFootnoteReference r) => r.span,
          ),
          untouched.undefinedFootnoteReferences.map(
            (MarkdownFootnoteReference r) => r.span,
          ),
        );
        expect(untouched.undefinedFootnoteReferences, hasLength(2));
      });
    },
  );
}
