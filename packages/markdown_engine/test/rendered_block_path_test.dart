import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/rendered_text.dart'
    show countRenderedTextNodeVisits;
import 'package:test/test.dart';

MarkdownDocument _parse(String source, {bool resolveHtml = false}) =>
    MarkdownEngine(
      defaultOptions: MarkdownOptions(resolveHtml: resolveHtml),
    ).parse(source);

List<Type> _types(List<MarkdownBlockNode> path) =>
    path.map((MarkdownBlockNode n) => n.runtimeType).toList();

/// The type and `blockId` of each block in [path], the identity a block path
/// and `HtmlBlockNode.resolvedBlocks` share whatever spans each carries.
List<(Type, String)> _identities(List<MarkdownBlockNode> path) =>
    path.map((MarkdownBlockNode n) => (n.runtimeType, n.blockId)).toList();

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

    // Mutation: re-walk the subtree inside blockPathAt -> visits > 0.
    test(
      'renderedTextOf text matches toPlainText and blockPathAt performs no second AST walk',
      () {
        final MarkdownDocument doc = _parse('> - one\n> - two\n\npara\n');
        final String joined = doc.blocks
            .map((MarkdownBlockNode b) => doc.renderedTextOf(b).text)
            .where((String t) => t.isNotEmpty)
            .join('\n\n');
        expect(joined, doc.toPlainText(style: MarkdownTextStyle.rendered));

        final MarkdownRenderedText quoteRendered = doc.renderedTextOf(
          doc.blocks.first,
        );
        final int twoOffset = quoteRendered.text.indexOf('two');
        List<MarkdownBlockNode> queryAll() {
          List<MarkdownBlockNode> target = const <MarkdownBlockNode>[];
          for (int i = 0; i < quoteRendered.length; i++) {
            final List<MarkdownBlockNode> p = quoteRendered.blockPathAt(i);
            if (i == twoOffset) {
              target = p;
            }
          }
          return target;
        }

        final (List<MarkdownBlockNode>, int) lookup =
            countRenderedTextNodeVisits(queryAll);
        expect(lookup.$2, 0);
        expect(_types(lookup.$1), <Type>[
          BlockQuoteNode,
          ListNode,
          ListItemNode,
          ParagraphNode,
        ]);
      },
    );

    test('an instance built by hand has no path', () {
      expect(MarkdownRenderedText(text: 'abc').blockPathAt(1), isEmpty);
    });

    // Mutations: drop a figure's caption or body range from the recorded
    // block ranges -> the path stops short of the figure or its child; re-walk
    // the subtree inside blockPathAt -> visits > 0; resolve the block with
    // `SourceSpan.zero` under `resolveHtml: false` -> the recorded figure and
    // the body's inline leaf carry no document span.
    test(
      'unresolved HTML block blockPathAt reaches the resolvedBlocks blocks at document spans with zero second walk',
      () {
        const String source =
            '<figure>\n<figcaption>Cap</figcaption>\n<p>Body</p>\n</figure>\n';
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: const MarkdownOptions.gfm(),
        );
        final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
        final FigureBlockNode figure =
            html.resolvedBlocks.single as FigureBlockNode;
        final MarkdownRenderedText rendered = doc.renderedTextOf(html);
        final int capOffset = rendered.text.indexOf('Cap');
        final int bodyOffset = rendered.text.indexOf('Body');

        final (List<MarkdownBlockNode>, int) capLookup =
            countRenderedTextNodeVisits(() => rendered.blockPathAt(capOffset));
        expect(capLookup.$2, 0);
        expect(
          _identities(capLookup.$1),
          _identities(<MarkdownBlockNode>[html, figure]),
        );
        expect(capLookup.$1.first, same(html));

        final (List<MarkdownBlockNode>, int) bodyLookup =
            countRenderedTextNodeVisits(() => rendered.blockPathAt(bodyOffset));
        expect(bodyLookup.$2, 0);
        expect(
          _identities(bodyLookup.$1),
          _identities(<MarkdownBlockNode>[
            html,
            figure,
            figure.children.single,
          ]),
        );

        final MarkdownBlockNode recordedFigure = bodyLookup.$1[1];
        expect(
          source.substring(
            recordedFigure.span.startOffset,
            recordedFigure.span.endOffset,
          ),
          startsWith('<figure>'),
        );
        final MarkdownInlineNode? body = rendered.inlineAt(bodyOffset);
        expect(body, isA<TextNode>());
        expect(
          source.substring(body!.span.startOffset, body.span.endOffset),
          'Body',
        );
      },
    );
  });

  group('inline whitespace collapse in rendered text', () {
    // Mutation: omit transparent-HTML whitespace collapse in `DrawnInline`,
    // leaving double spaces around dropped PI/declaration/CDATA nodes.
    test(
      'collapses spaces around dropped inline HTML while preserving source plain text',
      () {
        final String fixture = File(
          '../../corpus/github/inputs/inline-pi-decl-cdata.md',
        ).readAsStringSync();
        final MarkdownDocument doc = const MarkdownEngine().parse(fixture);
        final MarkdownRenderedText rendered = doc.renderedTextOf(
          doc.blocks.single,
        );
        expect(rendered.text, 'Inline and and in one paragraph.');
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          'Inline and and in one paragraph.',
        );
        expect(
          doc.toPlainText(style: MarkdownTextStyle.source),
          'Inline  and  and  in one paragraph.',
        );
        expect(rendered.spans, isNotEmpty);
        int cursor = 0;
        for (final MarkdownRenderedSpan span in rendered.spans) {
          expect(span.renderedStart, cursor);
          expect(span.renderedLength, greaterThan(0));
          cursor = span.renderedEnd;
        }
        expect(cursor, rendered.length);
        final int tail = rendered.text.indexOf('in one paragraph.');
        expect(rendered.inlineAt(tail), isA<TextNode>());
        expect(_types(rendered.blockPathAt(tail)), <Type>[ParagraphNode]);
      },
    );

    // Mutation: omit line-start leading-space stripping or phase-two space
    // trimming around `InlineBreakNode` / `HardBreakNode` / hard
    // `SoftBreakNode` in `DrawnInline`, leaving spaces before or after
    // newlines.
    test('strips leading ASCII spaces and tabs after inline and hard breaks', () {
      final String fixture = File(
        '../../corpus/github/inputs/comment-extensions-alerts-math-details-kbd.md',
      ).readAsStringSync();
      for (final MarkdownOptions opts in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          fixture,
          options: opts,
        );
        final MarkdownBlockNode alert = doc.blocks.first;
        expect(
          doc.renderedTextOf(alert).text,
          'Tip\nComment alert with inline math x + 1, Enter, and\nbreak.',
        );
      }

      const MarkdownEngine engine = MarkdownEngine();
      final MarkdownDocument brDoc = engine.parse('Line with<br> break.');
      expect(
        brDoc.renderedTextOf(brDoc.blocks.single).text,
        'Line with\nbreak.',
      );

      final MarkdownDocument tabBrDoc = engine.parse(
        'Line with<br>   \t break.',
      );
      expect(
        tabBrDoc.renderedTextOf(tabBrDoc.blocks.single).text,
        'Line with\nbreak.',
      );

      final MarkdownDocument brSoftDoc = engine.parse('a<br>\nb');
      expect(brSoftDoc.renderedTextOf(brSoftDoc.blocks.single).text, 'a\nb');

      final MarkdownDocument hardSoftDoc = engine.parse(
        'a\n b',
        options: const MarkdownOptions(softBreakAsHardBreak: true),
      );
      expect(
        hardSoftDoc.renderedTextOf(hardSoftDoc.blocks.single).text,
        'a\nb',
      );
    });

    // Mutation: skip collapsing prose double spaces in `DrawnInline`, strip
    // spaces inside `CodeSpanNode`, emit empty `MarkdownRenderedSpan`s when a
    // whitespace-only `TextNode` is trimmed, or fail to drop a dangling break
    // and leading space at the start of a sibling block.
    test(
      'collapses plain double spaces while preserving code spans, NBSP, empty-node span partitions, and block boundaries',
      () {
        const MarkdownEngine engine = MarkdownEngine();
        final MarkdownDocument plainDoc = engine.parse('keep  two');
        expect(
          plainDoc.renderedTextOf(plainDoc.blocks.single).text,
          'keep two',
        );

        final MarkdownDocument codeDoc = engine.parse('a `  code  ` b');
        expect(
          codeDoc.renderedTextOf(codeDoc.blocks.single).text,
          'a  code  b',
        );

        final MarkdownDocument nbspDoc = engine.parse('a<br>\u00A0nb');
        expect(
          nbspDoc.renderedTextOf(nbspDoc.blocks.single).text,
          'a\n\u00A0nb',
        );

        final MarkdownDocument emptyBetweenDoc = engine.parse(
          'a <?pi?>   <?pi?> b',
        );
        final MarkdownRenderedText emptyRt = emptyBetweenDoc.renderedTextOf(
          emptyBetweenDoc.blocks.single,
        );
        expect(emptyRt.text, 'a b');
        for (final MarkdownRenderedSpan span in emptyRt.spans) {
          expect(span.renderedLength, greaterThan(0));
        }

        final BlockQuoteNode quote = BlockQuoteNode(
          blockId: 'q0',
          children: const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p0',
              children: <MarkdownInlineNode>[
                TextNode('One'),
                InlineBreakNode(),
              ],
            ),
            ParagraphNode(
              blockId: 'p1',
              children: <MarkdownInlineNode>[TextNode(' Two')],
            ),
          ],
        );
        final MarkdownDocument synthDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[quote],
        );
        expect(synthDoc.renderedTextOf(quote).text, 'One\n\nTwo');

        // Mutation: strip leading spaces on `CodeSpanNode.literal` after a
        // line break or transparent HTML -> loses the two leading spaces
        // inside `` `  code` ``.
        final MarkdownDocument brCodeDoc = engine.parse('a<br>`  code`');
        expect(
          brCodeDoc.renderedTextOf(brCodeDoc.blocks.single).text,
          'a\n  code',
        );
        final MarkdownDocument htmlCodeDoc = engine.parse('a <!--c-->`  code`');
        expect(
          htmlCodeDoc.renderedTextOf(htmlCodeDoc.blocks.single).text,
          'a   code',
        );
      },
    );

    // Mutations:
    // (a) treat paired raw `<sup>`/`<sub>`/`<abbr title="...">` as own-context
    //     containers rather than shared containers in `DrawnInline` -> leaves
    //     double spaces or a post-break space in `'a <sup>1\t</sup> b'`,
    //     `'a <sup>x<br></sup> b'`, `'a <sub>1 </sub> b'`, and
    //     `'a <abbr title="Hypertext">H </abbr> b'`;
    // (b) ignore `maxVisualKbdDepth` in `_RenderedTextAstBuilder` -> trims
    //     `' b'` in `'<kbd><kbd>a<kbd> b</kbd></kbd></kbd>'` (`'ab'` instead
    //     of `'a b'`).
    test(
      'threads whitespace through paired raw sup/sub/titled abbr and shares state at kbd depth >= 2',
      () {
        const MarkdownEngine engine = MarkdownEngine();

        final MarkdownDocument supTabDoc = engine.parse('a <sup>1\t</sup> b');
        expect(supTabDoc.renderedTextOf(supTabDoc.blocks.single).text, 'a 1 b');
        final MarkdownDocument supBrDoc = engine.parse('a <sup>x<br></sup> b');
        expect(supBrDoc.renderedTextOf(supBrDoc.blocks.single).text, 'a x\nb');
        final MarkdownDocument subSpaceDoc = engine.parse('a <sub>1 </sub> b');
        expect(
          subSpaceDoc.renderedTextOf(subSpaceDoc.blocks.single).text,
          'a 1 b',
        );
        final MarkdownDocument abbrTitledDoc = engine.parse(
          'a <abbr title="Hypertext">H </abbr> b',
        );
        expect(
          abbrTitledDoc.renderedTextOf(abbrTitledDoc.blocks.single).text,
          'a H b',
        );

        // Untitled `<abbr>` and empty `<sup></sup>` share state as well.
        final MarkdownDocument untitledAbbrDoc = engine.parse(
          'a <abbr>H </abbr> b',
        );
        expect(
          untitledAbbrDoc.renderedTextOf(untitledAbbrDoc.blocks.single).text,
          'a H b',
        );
        final MarkdownDocument emptySupDoc = engine.parse('a <sup></sup> b');
        expect(
          emptySupDoc.renderedTextOf(emptySupDoc.blocks.single).text,
          'a b',
        );

        // Depth-1 `<kbd>` starts its own formatting context and trims its
        // leading space; depth-2 `<kbd>` shares outer whitespace state with
        // its enclosing span.
        final MarkdownDocument kbdDepth1BrDoc = engine.parse(
          '<kbd>a<br><kbd> b</kbd></kbd>',
          options: const MarkdownOptions.github(),
        );
        expect(
          kbdDepth1BrDoc.renderedTextOf(kbdDepth1BrDoc.blocks.single).text,
          'a\nb',
        );

        final MarkdownDocument kbdDepth1Doc = engine.parse(
          '<kbd>a<kbd> b</kbd></kbd>',
          options: const MarkdownOptions.github(),
        );
        expect(
          kbdDepth1Doc.renderedTextOf(kbdDepth1Doc.blocks.single).text,
          'ab',
        );

        final MarkdownDocument kbdDepth2Doc = engine.parse(
          '<kbd><kbd>a<kbd> b</kbd></kbd></kbd>',
          options: const MarkdownOptions.github(),
        );
        expect(
          kbdDepth2Doc.renderedTextOf(kbdDepth2Doc.blocks.single).text,
          'a b',
        );

        // An HTML block under default options resolves transiently to the same
        // rendered text as under the GitHub preset.
        final MarkdownDocument htmlBlockKbdDepth2Doc = engine.parse(
          '<div><kbd><kbd>a<br><kbd> b</kbd></kbd></kbd></div>',
        );
        expect(
          htmlBlockKbdDepth2Doc
              .renderedTextOf(htmlBlockKbdDepth2Doc.blocks.single)
              .text,
          'a\nb',
        );
        final MarkdownDocument resolvedBlockKbdDepth2Doc = engine.parse(
          '<div><kbd><kbd>a<br><kbd> b</kbd></kbd></kbd></div>',
          options: const MarkdownOptions.github(),
        );
        expect(
          resolvedBlockKbdDepth2Doc
              .renderedTextOf(resolvedBlockKbdDepth2Doc.blocks.single)
              .text,
          'a\nb',
        );
      },
    );
  });
}
