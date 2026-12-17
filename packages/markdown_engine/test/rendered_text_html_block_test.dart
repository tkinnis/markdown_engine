import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        createFrozenHtmlBlockNode,
        peekHtmlBlockFragment,
        rebindBlockIdsWithAllocator;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        ResolvedHtmlFragment,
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

  group('the span check on HTML fragments resolved with span tracking', () {
    // Mutation: drop the span check from the walk's run emission, so a
    // span-tracked fragment that holds a leaf with `SourceSpan.zero` writes
    // its text with no `AssertionError`.
    test(
      'a leaf with SourceSpan.zero in a fragment attached at parse time fails the check',
      () {
        const String literal = '<div>bad</div>\n';
        final HtmlBlockNode block = createFrozenHtmlBlockNode(
          blockId: 'h',
          literal: literal,
          span: const SourceSpan(
            startOffset: 0,
            endOffset: literal.length,
            startLine: 1,
            endLine: 1,
          ),
          literalMap: null,
          preResolved: ResolvedHtmlFragment(
            blocks: const <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'h-0',
                children: <MarkdownInlineNode>[TextNode('bad')],
              ),
            ],
            headingBindings: const <Never>[],
            restOmitted: false,
          ),
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: literal,
          options: const MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[block],
        );

        expect(() => doc.renderedTextOf(block), throwsA(isA<AssertionError>()));
        expect(
          () => doc.toPlainText(style: MarkdownTextStyle.rendered),
          throwsA(isA<AssertionError>()),
        );
      },
    );

    // Mutation: treat every transient resolution as tracking spans, so the
    // hand-built block's leaves, which carry `SourceSpan.zero`, fail the
    // check.
    test(
      'a hand-built HTML block and a parsed one pass the check, and the parsed one maps every leaf inside its span',
      () {
        const HtmlBlockNode handBuilt = HtmlBlockNode(
          blockId: 'h',
          literal: '<div><tt>a  b</tt></div>\n',
        );
        const MarkdownDocument handBuiltDoc = MarkdownDocument(
          source: '',
          options: MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[handBuilt],
        );
        final MarkdownRenderedText handBuiltText = handBuiltDoc.renderedTextOf(
          handBuilt,
        );
        expect(handBuiltText.text, 'a  b');
        expect(
          handBuiltDoc.toPlainText(style: MarkdownTextStyle.rendered),
          'a  b',
        );
        expect(handBuiltText.blockPathAt(0), isNotEmpty);

        const String source = '<div><tt>a  b</tt> <b>c</b></div>\n';
        final MarkdownDocument parsed = engine.parse(
          source,
          options: const MarkdownOptions.github(),
        );
        final MarkdownBlockNode block = parsed.blocks.single;
        final MarkdownRenderedText rendered = parsed.renderedTextOf(block);
        expect(rendered.text, 'a  b c');
        final Iterable<MarkdownInlineNode> leaves = rendered.spans
            .map((MarkdownRenderedSpan s) => s.inline)
            .whereType<MarkdownInlineNode>();
        expect(leaves, isNotEmpty);
        for (final MarkdownInlineNode leaf in leaves) {
          expect(leaf.span, isNot(SourceSpan.zero));
          expect(leaf.span.startOffset, greaterThanOrEqualTo(0));
          expect(leaf.span.endOffset, lessThanOrEqualTo(block.span.endOffset));
        }
      },
    );
  });

  group('table grids, block cells and captions', () {
    /// Expects [source] parsed under [options] to render [text] through both
    /// `renderedTextOf` and `toPlainText`, with every leaf run carrying a
    /// span that is not `SourceSpan.zero` and slices its own text from
    /// [source].
    void expectRendered(String source, MarkdownOptions options, String text) {
      final MarkdownDocument doc = engine.parse(source, options: options);
      final MarkdownRenderedText rendered = doc.renderedTextOf(
        doc.blocks.single,
      );
      expect(rendered.text, text, reason: source);
      expect(
        doc.toPlainText(style: MarkdownTextStyle.rendered),
        text,
        reason: source,
      );
      for (final MarkdownRenderedSpan run in rendered.spans) {
        final MarkdownInlineNode? leaf = run.inline;
        if (leaf == null) {
          continue;
        }
        expect(leaf.span, isNot(SourceSpan.zero), reason: source);
        expect(
          source.substring(leaf.span.startOffset, leaf.span.endOffset),
          text.substring(run.renderedStart, run.renderedEnd),
          reason: source,
        );
      }
    }

    // Mutation: walk the table's rows with `forEachActiveTableCell` in place
    // of the placed grid, so the slot a `rowspan` covers writes a `\t`
    // (`A\tB\n\tC` and `L1\tM\tR1\nL2\t\tR2`).
    test('a slot a rowspan covers writes nothing', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.github(),
      ]) {
        expectRendered(
          '<table><tr><td rowspan="2">A</td><td>B</td></tr>'
              '<tr><td>C</td></tr></table>\n',
          options,
          'A\tB\nC',
        );
        expectRendered(
          '<table><tr><td>L1</td><td rowspan="2">M</td><td>R1</td></tr>'
              '<tr><td>L2</td><td>R2</td></tr></table>\n',
          options,
          'L1\tM\tR1\nL2\tR2',
        );
      }
    });

    // Mutation: write a block cell's inline projection in place of its
    // blocks, so its paragraphs join with one line feed (`first\nsecond`).
    test(
      'a block cell writes its blocks joined by a blank line and an empty paragraph writes nothing',
      () {
        const MarkdownOptions github = MarkdownOptions.github();
        expectRendered(
          '<table><tr><td><p>first</p><p></p><p>second</p></td>'
              '<td>side</td></tr></table>\n',
          github,
          'first\n\nsecond\tside',
        );
        expectRendered(
          '<table><tr><td><p>x</p><p>y</p></td><td>z</td></tr></table>\n',
          github,
          'x\n\ny\tz',
        );
        expectRendered(
          '<table><tr><td><p></p>w</td></tr></table>\n',
          github,
          'w',
        );
        expectRendered(
          '| h | i |\n| - | - |\n| a<ul><li>x</li><li>y</li></ul> | z |\n',
          github,
          'h\ti\na\n\nx\ny\tz',
        );
      },
    );

    // Mutation: join two captions with a blank line in place of one line
    // feed (`One\n\nTwo\n\nSecond cap\ncell`).
    test(
      'captions write their blocks joined by a blank line, one line feed between captions and before the grid, and nothing when they draw nothing',
      () {
        final MarkdownOptions engineTags = const MarkdownOptions.github()
            .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);
        expectRendered(
          '<table><caption><p>One</p><p>Two</p></caption>'
              '<caption>Second cap</caption><tr><td>cell</td></tr></table>\n',
          engineTags,
          'One\n\nTwo\nSecond cap\ncell',
        );
        expectRendered(
          '<table><caption><p>A</p><p>B</p></caption><tr><td>c</td></tr>'
              '</table>\n',
          engineTags,
          'A\n\nB\nc',
        );
        expectRendered(
          '<table><caption><!-- empty --></caption><tr><td>cell</td></tr>'
              '</table>\n',
          engineTags,
          'cell',
        );
        expectRendered(
          '<table><caption><a id="cap"></a></caption><tr><td>cell</td></tr>'
              '</table>\n',
          engineTags,
          'cell',
        );
        expectRendered(
          '<table><caption>Cap</caption><tr><td>cell</td></tr></table>\n',
          const MarkdownOptions.github(),
          'Cap\n\ncell',
        );
      },
    );
  });

  group('<u/>y', () {
    // The text half of the `<u/>y` check: whether the slash empties `<u>`
    // changes how `y` draws, never its text. The drawn half and its
    // mutation (the tree builder reading `<u/>` as an empty element under
    // the HTML5 profile) are in the Flutter view's raw tag scope test.
    test('renders y, sliced from its source, under every tag set', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.github(),
        const MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      ]) {
        for (final String source in const <String>[
          '<u/>y\n',
          '<div><u/>y</div>\n',
        ]) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final MarkdownRenderedText rendered = doc.renderedTextOf(
            doc.blocks.single,
          );
          expect(rendered.text, 'y', reason: '$source $options');
          final MarkdownInlineNode leaf = rendered.spans.single.inline!;
          expect(
            source.substring(leaf.span.startOffset, leaf.span.endOffset),
            'y',
            reason: '$source $options',
          );
        }
      }
    });
  });
}
