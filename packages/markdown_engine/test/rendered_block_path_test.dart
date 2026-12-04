import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

MarkdownDocument _parse(String source, {bool resolveHtml = false}) =>
    MarkdownEngine(
      defaultOptions: MarkdownOptions(resolveHtml: resolveHtml),
    ).parse(source);

List<Type> _types(List<MarkdownBlockNode> path) =>
    path.map((MarkdownBlockNode n) => n.runtimeType).toList();

void main() {
  group('MarkdownRenderedText.blockPathAt', () {
    test('a details summary ends at the details node, its body continues', () {
      final MarkdownDocument doc = _parse(
        '<details>\n<summary>Collapsed Disclosure</summary>\n\n'
        'Paragraph inside closed disclosure.\n\n</details>\n',
        resolveHtml: true,
      );
      final MarkdownBlockNode details = doc.blocks.firstWhere(
        (MarkdownBlockNode b) =>
            b is DetailsBlockNode ||
            doc.renderedTextOf(b).text.contains('Collapsed'),
      );
      final MarkdownRenderedText rendered = doc.renderedTextOf(details);
      final int summary = rendered.text.indexOf('Collapsed');
      final int body = rendered.text.indexOf('Paragraph');
      expect(summary, greaterThanOrEqualTo(0));
      expect(body, greaterThan(summary));
      final List<MarkdownBlockNode> summaryPath = rendered.blockPathAt(summary);
      expect(summaryPath.last, isA<DetailsBlockNode>());
      final List<MarkdownBlockNode> bodyPath = rendered.blockPathAt(body);
      expect(bodyPath.last, isA<ParagraphNode>());
      expect(bodyPath.whereType<DetailsBlockNode>(), isNotEmpty);
      expect(bodyPath.length, greaterThan(summaryPath.length));
    });

    test('a list inside a quote nests quote, list, item, paragraph', () {
      final MarkdownDocument doc = _parse('> - one\n> - two\n');
      final MarkdownRenderedText rendered = doc.renderedTextOf(
        doc.blocks.single,
      );
      final List<MarkdownBlockNode> path = rendered.blockPathAt(
        rendered.text.indexOf('two'),
      );
      expect(_types(path), <Type>[
        BlockQuoteNode,
        ListNode,
        ListItemNode,
        ParagraphNode,
      ]);
    });

    test(
      'an item separator belongs to the list, and out of range is empty',
      () {
        final MarkdownDocument doc = _parse('> - one\n> - two\n');
        final MarkdownRenderedText rendered = doc.renderedTextOf(
          doc.blocks.single,
        );
        expect(rendered.text, 'one\ntwo');
        expect(rendered.text[3], '\n');
        expect(_types(rendered.blockPathAt(3)), <Type>[
          BlockQuoteNode,
          ListNode,
        ]);
        expect(rendered.blockPathAt(-1), isEmpty);
        expect(rendered.blockPathAt(rendered.length), isEmpty);
      },
    );

    test('a blank-line separator between sibling blocks is in no child', () {
      final MarkdownDocument doc = _parse('> a\n>\n> b\n');
      final MarkdownRenderedText rendered = doc.renderedTextOf(
        doc.blocks.single,
      );
      expect(rendered.text, 'a\n\nb');
      expect(_types(rendered.blockPathAt(1)), <Type>[BlockQuoteNode]);
      expect(_types(rendered.blockPathAt(3)), <Type>[
        BlockQuoteNode,
        ParagraphNode,
      ]);
    });

    test(
      'renderedTextOf records no ranges and the text matches toPlainText',
      () {
        final MarkdownDocument doc = _parse('> - one\n> - two\n\npara\n');
        final String joined = doc.blocks
            .map((MarkdownBlockNode b) => doc.renderedTextOf(b).text)
            .where((String t) => t.isNotEmpty)
            .join('\n\n');
        expect(joined, doc.toPlainText(style: MarkdownTextStyle.rendered));
      },
    );

    test('an instance built by hand has no path', () {
      expect(MarkdownRenderedText(text: 'abc').blockPathAt(1), isEmpty);
    });
  });
}
