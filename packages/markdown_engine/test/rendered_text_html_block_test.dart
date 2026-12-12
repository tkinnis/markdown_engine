import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show peekHtmlBlockFragment, rebindBlockIdsWithAllocator;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        debugHtmlFragmentParseCount,
        debugResetHtmlFragmentParseCount,
        debugResetTransientHtmlFragmentParseCount,
        debugTransientHtmlFragmentParseCount;
import 'package:test/test.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('HTML block rendered text and resolution options', () {
    // Mutation B: write the resolved fragment into the view memo during a
    // rendered-text query (`peekHtmlBlockFragment` becomes non-null).
    // Mutation C: ignore `peekHtmlBlockFragment` during text-only walks
    // (`toPlainText(style: MarkdownTextStyle.rendered)` runs a transient parse
    // after `resolvedBlocks` populates the memo).
    test(
      'resolves unresolved HTML blocks transiently without writing the view memo and reuses an existing memo on text-only walks',
      () {
        final MarkdownDocument doc = engine.parse(
          '<div>a <b>x</b> <img src="i.png" alt="P"></div>\n',
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;

        debugResetHtmlFragmentParseCount();
        debugResetTransientHtmlFragmentParseCount();
        expect(doc.renderedTextOf(block).text, 'a x P');
        expect(doc.toPlainText(style: MarkdownTextStyle.rendered), 'a x P');
        expect(peekHtmlBlockFragment(block, doc.options), isNull);
        expect(debugHtmlFragmentParseCount, 0);
        expect(debugTransientHtmlFragmentParseCount, 2);

        expect(block.resolvedBlocks, isNotEmpty);
        expect(peekHtmlBlockFragment(block, doc.options), isNotNull);
        expect(debugHtmlFragmentParseCount, 1);

        debugResetHtmlFragmentParseCount();
        debugResetTransientHtmlFragmentParseCount();
        expect(doc.toPlainText(style: MarkdownTextStyle.rendered), 'a x P');
        expect(debugHtmlFragmentParseCount, 0);
        expect(debugTransientHtmlFragmentParseCount, 0);

        debugResetHtmlFragmentParseCount();
        debugResetTransientHtmlFragmentParseCount();
        final MarkdownRenderedText rendered = doc.renderedTextOf(block);
        expect(rendered.text, 'a x P');
        expect(debugHtmlFragmentParseCount, 0);
        expect(debugTransientHtmlFragmentParseCount, 1);

        debugResetHtmlFragmentParseCount();
        debugResetTransientHtmlFragmentParseCount();
        expect(rendered.blockPathAt(0).last, isA<ParagraphNode>());
        expect(debugHtmlFragmentParseCount, 0);
        expect(debugTransientHtmlFragmentParseCount, 0);
      },
    );

    // Mutation: drop the `blockId` check from the view memo's validity check,
    // so a text-only walk of a block given a new id reads the fragment
    // resolved under the old one.
    test(
      'a text-only walk reads the view memo only for the blockId it was resolved under',
      () {
        final MarkdownDocument doc = engine.parse('<div>a</div>\n');
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        expect(block.resolvedBlocks.single.blockId, startsWith(block.blockId));
        expect(peekHtmlBlockFragment(block, doc.options), isNotNull);

        final HtmlBlockNode rebound =
            rebindBlockIdsWithAllocator(block, (String _) => 'r-0')
                as HtmlBlockNode;
        expect(
          identical(rebound.contentIdentity, block.contentIdentity),
          isTrue,
        );
        expect(peekHtmlBlockFragment(rebound, doc.options), isNull);

        final MarkdownRenderedText rendered = doc.renderedTextOf(rebound);
        expect(rendered.text, 'a');
        final List<MarkdownBlockNode> path = rendered.blockPathAt(0);
        expect(path.first, same(rebound));
        expect(path.last, isA<ParagraphNode>());
        expect(path.last.blockId, startsWith('r-0-'));
      },
    );

    // Mutation: walk `fragment.blocks` while ignoring `fragment.entries`,
    // dropping `<caption>Cap</caption>` under `MarkdownOptions()`.
    test('includes HTML table captions under default and GitHub presets', () {
      const String source =
          '<table><caption>Cap</caption><tr><td>c</td></tr></table>\n';

      final MarkdownDocument defaultDoc = engine.parse(source);
      expect(
        defaultDoc.renderedTextOf(defaultDoc.blocks.single).text,
        'Cap\nc',
      );
      expect(
        defaultDoc.toPlainText(style: MarkdownTextStyle.rendered),
        'Cap\nc',
      );

      final MarkdownDocument githubDoc = engine.parse(
        source,
        options: const MarkdownOptions.github(),
      );
      expect(
        githubDoc.renderedTextOf(githubDoc.blocks.single).text,
        'Cap\n\nc',
      );
      expect(
        githubDoc.toPlainText(style: MarkdownTextStyle.rendered),
        'Cap\n\nc',
      );
    });

    // Mutations: join captioned entries with one line feed; keep the line
    // feed after a caption that writes nothing; write a separator before the
    // first entry that writes text.
    test(
      'writes captioned entries in order and drops the separators of entries that write nothing',
      () {
        for (final (String source, String text) in const <(String, String)>[
          (
            '<div><table><caption>A</caption><tr><td>x</td></tr></table>'
                '<p>mid</p><table><caption>B</caption><tr><td>y</td></tr>'
                '</table></div>\n',
            'A\nx\n\nmid\n\nB\ny',
          ),
          (
            '<table><caption><img src="i.png"></caption><tr><td>c</td></tr>'
                '</table>\n',
            'c',
          ),
          (
            '<p><img src="a.png"></p><table><caption>A</caption><tr><td>x'
                '</td></tr></table>\n',
            'A\nx',
          ),
        ]) {
          final MarkdownDocument doc = engine.parse(source);
          expect(
            doc.renderedTextOf(doc.blocks.single).text,
            text,
            reason: source,
          );
          expect(
            doc.toPlainText(style: MarkdownTextStyle.rendered),
            text,
            reason: source,
          );
        }
      },
    );

    // Mutation: compare the memo against the options a block resolves under
    // in a document with `const MarkdownOptions()`, so a text-only walk reads
    // a hand-built block's memo resolved under those options.
    test(
      'a text-only walk reads a hand-built block\'s memo only when it was resolved under the document options',
      () {
        final HtmlBlockNode block = HtmlBlockNode(
          blockId: 'h',
          literal: '<div><tt>a  b</tt></div>\n',
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          options: const MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[block],
        );
        expect(block.resolvedBlocks, isNotEmpty);
        expect(
          peekHtmlBlockFragment(block, const MarkdownOptions()),
          isNotNull,
        );
        expect(peekHtmlBlockFragment(block, doc.options), isNull);
        expect(doc.toPlainText(style: MarkdownTextStyle.rendered), 'a  b');
      },
    );

    // Mutation: resolve a hand-built `HtmlBlockNode` under
    // `const MarkdownOptions()` instead of `htmlBlockResolutionOptions` so
    // `<tt>` is not treated as code and `'a  b'` collapses to `'a b'`.
    test(
      'resolves a hand-built HTML block under document options with SourceSpan.zero on every inline leaf',
      () {
        const MarkdownDocument doc = MarkdownDocument(
          source: '',
          options: MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[
            HtmlBlockNode(blockId: 'h', literal: '<div><tt>a  b</tt></div>\n'),
          ],
        );

        final MarkdownRenderedText rendered = doc.renderedTextOf(
          doc.blocks.single,
        );
        expect(rendered.text, 'a  b');
        expect(rendered.spans, isNotEmpty);
        for (final MarkdownRenderedSpan span in rendered.spans) {
          expect(span.inline, isNotNull);
          expect(span.inline!.span, SourceSpan.zero);
        }
      },
    );

    // Mutation: build any internal rendered-text entry point (`renderedTextOf`,
    // `toPlainText(style: MarkdownTextStyle.rendered)`, or `blockPathAt`)
    // without the document's rules (such as `renderedTextRulesOf(const
    // MarkdownOptions())`), collapsing `<tt>a  b</tt>` by one unit and shifting
    // `'c'` out of range for `blockPathAt`.
    test(
      'preserves code whitespace pins and routes document rules through blockPathAt on hand-built containers',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions(),
          MarkdownOptions.github(),
        ]) {
          final MarkdownDocument backtickDoc = engine.parse(
            '`a  b`\n',
            options: options,
          );
          expect(
            backtickDoc.renderedTextOf(backtickDoc.blocks.single).text,
            'a  b',
          );
          expect(
            backtickDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'a  b',
          );

          final MarkdownDocument inlineCodeDoc = engine.parse(
            '<code>a  b</code>\n',
            options: options,
          );
          expect(
            inlineCodeDoc.renderedTextOf(inlineCodeDoc.blocks.single).text,
            'a  b',
          );
          expect(
            inlineCodeDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'a  b',
          );

          final MarkdownDocument blockCodeDoc = engine.parse(
            '<div><code>a  b</code></div>\n',
            options: options,
          );
          expect(
            blockCodeDoc.renderedTextOf(blockCodeDoc.blocks.single).text,
            'a  b',
          );
          expect(
            blockCodeDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'a  b',
          );
        }

        for (final String ttSource in const <String>[
          '<tt>a  b</tt>\n',
          '<div><tt>a  b</tt></div>\n',
        ]) {
          final MarkdownDocument ttGithubDoc = engine.parse(
            ttSource,
            options: const MarkdownOptions.github(),
          );
          expect(
            ttGithubDoc.renderedTextOf(ttGithubDoc.blocks.single).text,
            'a  b',
          );
          expect(
            ttGithubDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'a  b',
          );
        }

        const ParagraphNode trailingParagraph = ParagraphNode(
          blockId: 'p',
          children: <MarkdownInlineNode>[TextNode('c')],
        );
        const BlockQuoteNode quote = BlockQuoteNode(
          blockId: 'q',
          children: <MarkdownBlockNode>[
            HtmlBlockNode(blockId: 'h', literal: '<div><tt>a  b</tt></div>\n'),
            trailingParagraph,
          ],
        );
        const MarkdownDocument handBuiltDoc = MarkdownDocument(
          source: '',
          options: MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[quote],
        );

        final MarkdownRenderedText rendered = handBuiltDoc.renderedTextOf(
          quote,
        );
        expect(rendered.text, 'a  b\n\nc');
        expect(
          handBuiltDoc.toPlainText(style: MarkdownTextStyle.rendered),
          'a  b\n\nc',
        );
        final List<MarkdownBlockNode> path = rendered.blockPathAt(
          rendered.text.indexOf('c'),
        );
        expect(path, isNotEmpty);
        expect(path.last, same(trailingParagraph));
      },
    );
  });
}
