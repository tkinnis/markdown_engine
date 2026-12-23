import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/drawn_inline.dart';
import 'package:markdown_engine/src/raw_inline_directive.dart';
import 'package:markdown_engine/src/rendered_text.dart' show renderedAtomsOf;
import 'package:test/test.dart';

import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _defaults = MarkdownOptions();
const MarkdownOptions _github = MarkdownOptions.github();

MarkdownDocument _parse(String source, {MarkdownOptions options = _defaults}) =>
    _engine.parse(source, options: options);

MarkdownRenderedText _rendered(
  String source, {
  MarkdownOptions options = _defaults,
}) {
  final MarkdownDocument doc = _parse(source, options: options);
  return doc.renderedTextOf(doc.blocks.single);
}

void _expectSpanPartition(MarkdownRenderedText rendered) {
  int cursor = 0;
  for (final MarkdownRenderedSpan span in rendered.spans) {
    expect(span.renderedStart, cursor);
    expect(span.renderedLength, greaterThan(0));
    cursor = span.renderedEnd;
  }
  expect(cursor, rendered.length);
}

void main() {
  group('heading collapse preserves HTML bytes and slug', () {
    // Mutation A: collapse double spaces inside TextNode at parse time ->
    // toHtml() and HeadingNode.slug lose the double space.
    // Mutation B: skip whitespace collapse in rendered text ->
    // renderedTextOf returns 'Two  Spaces'.
    test(
      '## Two  Spaces collapses in rendered text while keeping HTML and slug',
      () {
        final MarkdownDocument defaultDoc = _parse('## Two  Spaces\n');
        final HeadingNode defaultHeading =
            defaultDoc.blocks.single as HeadingNode;
        final MarkdownRenderedText defaultRt = defaultDoc.renderedTextOf(
          defaultHeading,
        );
        expect(defaultRt.text, 'Two Spaces');
        expect(
          defaultDoc.toPlainText(style: MarkdownTextStyle.rendered),
          'Two Spaces',
        );
        expect(defaultDoc.toHtml(), '<h2>Two  Spaces</h2>\n');
        _expectSpanPartition(defaultRt);

        final MarkdownDocument githubDoc = _parse(
          '## Two  Spaces\n',
          options: _github,
        );
        final HeadingNode githubHeading =
            githubDoc.blocks.single as HeadingNode;
        final MarkdownRenderedText githubRt = githubDoc.renderedTextOf(
          githubHeading,
        );
        expect(githubRt.text, 'Two Spaces');
        expect(
          githubDoc.toPlainText(style: MarkdownTextStyle.rendered),
          'Two Spaces',
        );
        expect(githubHeading.slug, 'two--spaces');
        expect(
          githubDoc.toHtml(),
          '<h2 id="user-content-two--spaces">Two  Spaces</h2>\n',
        );
        _expectSpanPartition(githubRt);
      },
    );
  });

  group('transparent inline HTML', () {
    // Mutation: treat only RawHtmlInlineNode comments as transparent ->
    // inline-pi-decl-cdata and inline-crossed-formatting-tags keep double
    // spaces around dropped declarations, processing instructions, CDATA,
    // or stray closing tags.
    test(
      'collapses spaces across PI, declaration, CDATA, crossed tags, and comments',
      () {
        final String piDeclCdata = readCorpusFile(
          'github/inputs/inline-pi-decl-cdata.md',
        );
        final String crossedTags = readCorpusFile(
          'github/inputs/inline-crossed-formatting-tags.md',
        );
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument piDoc = _parse(piDeclCdata, options: options);
          final MarkdownRenderedText piRt = piDoc.renderedTextOf(
            piDoc.blocks.single,
          );
          expect(piRt.text, 'Inline and and in one paragraph.');
          expect(
            piDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'Inline and and in one paragraph.',
          );
          _expectSpanPartition(piRt);

          final MarkdownDocument crossedDoc = _parse(
            crossedTags,
            options: options,
          );
          final MarkdownRenderedText crossedRt = crossedDoc.renderedTextOf(
            crossedDoc.blocks.single,
          );
          expect(
            crossedRt.text,
            'Crossed bold both italic trailing, plus stray closer here.',
          );
          expect(
            crossedDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'Crossed bold both italic trailing, plus stray closer here.',
          );
          _expectSpanPartition(crossedRt);

          final MarkdownDocument commentDoc = _parse(
            'a <!--c--> b',
            options: options,
          );
          final MarkdownRenderedText commentRt = commentDoc.renderedTextOf(
            commentDoc.blocks.single,
          );
          expect(commentRt.text, 'a b');
          expect(
            commentDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'a b',
          );
          _expectSpanPartition(commentRt);
        }
      },
    );
  });

  group('control characters and carriage-return entity', () {
    // Mutation A: collapse using the HTML tokenizer whitespace set (which
    // includes U+000C) -> 'a&#12;b' collapses to 'a b' instead of 'a\fb'.
    // Mutation B: collapse only 0x20 and 0x09 inside TextNode -> 'x &#13; y'
    // under MarkdownOptions.github() keeps 'x \n y' and 'a&#13;b' keeps its
    // CR/LF code unit.
    test('collapses tab, LF, and CR entity while preserving form feed', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        _defaults,
        _github,
      ]) {
        expect(_rendered('a\tb', options: options).text, 'a b');
        expect(_rendered('a&#13;b', options: options).text, 'a b');
        expect(_rendered('a\nb', options: options).text, 'a b');
        expect(_rendered('a&#12;b', options: options).text, 'a\fb');

        final MarkdownDocument crBothDoc = _parse(
          'x &#13; y',
          options: options,
        );
        final MarkdownRenderedText crBothRt = crBothDoc.renderedTextOf(
          crBothDoc.blocks.single,
        );
        expect(crBothRt.text, 'x y');
        expect(crBothDoc.toPlainText(style: MarkdownTextStyle.rendered), 'x y');
        _expectSpanPartition(crBothRt);
      }

      // Under MarkdownOptions.github(), &#13; decodes to U+000A inside the
      // TextNode leaf, and DrawnInline still collapses it to one space.
      final MarkdownDocument ghCrDoc = _parse('x &#13; y', options: _github);
      final ParagraphNode ghPara = ghCrDoc.blocks.single as ParagraphNode;
      expect((ghPara.children.single as TextNode).text, 'x \n y');
      expect(ghCrDoc.renderedTextOf(ghPara).text, 'x y');
    });
  });

  group('NBSP and line-start trimming', () {
    // Mutation A: start DrawnInline with _atLineStart = false -> '&#32;x'
    // keeps its leading space (' x').
    // Mutation B: treat U+00A0 as collapsible -> 'a&nbsp;&nbsp;b' collapses
    // to 'a b'.
    test(
      'keeps NBSP runs and trims leading collapsible space at line start',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          expect(
            _rendered('a&nbsp;&nbsp;b', options: options).text,
            'a\u00A0\u00A0b',
          );
          final MarkdownRenderedText leadRt = _rendered(
            '&#32;x',
            options: options,
          );
          expect(leadRt.text, 'x');
          _expectSpanPartition(leadRt);
        }
      },
    );
  });

  group('context boundaries', () {
    // Mutation A: reset whitespace state on <sub> / SubscriptNode / <abbr>
    // containers -> 'a <sub>1 </sub> b', 'a ~1&#32;~ b', and
    // 'a <abbr title="H">H </abbr> b' keep double spaces ('a 1  b', 'a H  b').
    // Mutation B: ignore maxVisualKbdDepth -> '<kbd><kbd>a<kbd> b</kbd></kbd></kbd>'
    // trims the space and returns 'ab'.
    // Mutation C: classify raw <kbd> as ownContextAtom -> 'x<kbd> K </kbd>y'
    // under MarkdownOptions(kbd: false) trims inner spaces and returns 'xKy'.
    test(
      'threads shared containers and isolates own-context keycaps below depth bound',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          expect(
            _rendered('a <sub>1 </sub> b', options: options).text,
            'a 1 b',
          );
        }

        // SubscriptNode under default tight rule and with trailing space under
        // scriptRule: any.
        expect(_rendered('a ~1~ b').text, 'a 1 b');
        const MarkdownOptions anyScript = MarkdownOptions(
          scriptRule: MarkdownScriptRule.any,
        );
        final MarkdownDocument spacedSubDoc = _parse(
          'a ~1&#32;~ b',
          options: anyScript,
        );
        final ParagraphNode spacedSubPara =
            spacedSubDoc.blocks.single as ParagraphNode;
        expect(spacedSubPara.children.whereType<SubscriptNode>(), hasLength(1));
        expect(spacedSubDoc.renderedTextOf(spacedSubPara).text, 'a 1 b');

        expect(_rendered('a <abbr title="H">H </abbr> b').text, 'a H b');
        expect(_rendered('x<kbd class="k"> K </kbd>y').text, 'xKy');

        expect(_rendered('<kbd> K </kbd>', options: _github).text, 'K');
        expect(
          _rendered('<kbd>a<kbd> b</kbd></kbd>', options: _github).text,
          'ab',
        );
        expect(
          _rendered(
            '<kbd><kbd>a<kbd> b</kbd></kbd></kbd>',
            options: _github,
          ).text,
          'a b',
        );

        expect(
          _rendered(
            'x<kbd> K </kbd>y',
            options: const MarkdownOptions(kbd: false),
          ).text,
          'x K y',
        );
      },
    );
  });

  group('phase-two trim and non-empty spans', () {
    // Mutation A: omit phase-two lookahead before <br> -> '<mark>a </mark><br>b'
    // renders 'a \nb' and 'a <sub>1 </sub><br>b' renders 'a 1 \nb'.
    // Mutation B: emit a span before trimming and empty it retroactively ->
    // 'a<mark> </mark><br>b' records a zero-length span in rendered.spans.
    test(
      'trims trailing spaces before <br> across tags and emits only non-empty spans',
      () {
        final MarkdownRenderedText markBr = _rendered('<mark>a </mark><br>b');
        expect(markBr.text, 'a\nb');
        _expectSpanPartition(markBr);

        final MarkdownRenderedText subBr = _rendered('a <sub>1 </sub><br>b');
        expect(subBr.text, 'a 1\nb');
        _expectSpanPartition(subBr);

        final MarkdownRenderedText spaceOnlyMark = _rendered(
          'a<mark> </mark><br>b',
        );
        expect(spaceOnlyMark.text, 'a\nb');
        _expectSpanPartition(spaceOnlyMark);
        expect(spaceOnlyMark.spans, hasLength(3));
      },
    );
  });

  group('inherited preserve and empty code transparency', () {
    // Mutation A: read inPreserve from the current frame alone ->
    // '<code>*a  b*</code>' collapses to 'a b'.
    // Mutation B: fail to inherit inPreserve into ownContext frames ->
    // 'x <code><kbd>a  b</kbd></code>' collapses to 'x a b'.
    // Mutation C: let empty <code></code> or CodeSpanNode('') end the space
    // run -> 'a <code></code> b' and '<div>a <code></code> b</div>' render
    // 'a  b'.
    test(
      'inherits preserve into nested emphasis and keycaps, and keeps empty code transparent',
      () {
        expect(_rendered('<code>*a  b*</code>').text, 'a  b');
        expect(
          _rendered('x <code><kbd>a  b</kbd></code>', options: _github).text,
          'x a  b',
        );
        expect(_rendered('a <code></code> b').text, 'a b');
        expect(
          _rendered('<div>a <code></code> b</div>', options: _github).text,
          'a b',
        );

        // Hand-built empty CodeSpanNode('') leaves whitespace state unchanged
        // and emits no span.
        const ParagraphNode emptyCodePara = ParagraphNode(
          blockId: 'p-empty-code',
          children: <MarkdownInlineNode>[
            TextNode('a '),
            CodeSpanNode(''),
            TextNode(' b'),
          ],
        );
        const MarkdownDocument emptyCodeDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[emptyCodePara],
        );
        final MarkdownRenderedText emptyCodeRt = emptyCodeDoc.renderedTextOf(
          emptyCodePara,
        );
        expect(emptyCodeRt.text, 'a b');
        _expectSpanPartition(emptyCodeRt);
      },
    );
  });

  group('details fallback summary label', () {
    // Mutation: keep rendered text's block.summary check instead of calling
    // detailsSummaryOf -> '<details open>x</details>' under
    // MarkdownOptions.github() renders 'x' instead of 'Details\nx'.
    test(
      'uses detailsSummaryOf for fallback label and maps synthetic label to null inline',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument doc = _parse(
            '<details open>x</details>\n',
            options: options,
          );
          final MarkdownRenderedText rt = doc.renderedTextOf(doc.blocks.single);
          expect(rt.text, 'Details\nx');
          expect(
            doc.toPlainText(style: MarkdownTextStyle.rendered),
            'Details\nx',
          );
          _expectSpanPartition(rt);
          expect(rt.inlineAt(0), isNull);
          expect(rt.spanAt(0)!.renderedEnd, detailsDefaultSummaryLabel.length);
        }

        final MarkdownDocument ghIdDoc = _parse(
          '<details open id="d">x</details>\n',
          options: _github,
        );
        final MarkdownRenderedText ghIdRt = ghIdDoc.renderedTextOf(
          ghIdDoc.blocks.single,
        );
        expect(ghIdRt.text, 'Details\nx');
        _expectSpanPartition(ghIdRt);
        expect(ghIdRt.inlineAt(0), isNull);

        final MarkdownDocument ghEmptySummaryDoc = _parse(
          '<details open id="d"><summary></summary>x</details>\n',
          options: _github,
        );
        final MarkdownRenderedText ghEmptySummaryRt = ghEmptySummaryDoc
            .renderedTextOf(ghEmptySummaryDoc.blocks.single);
        expect(ghEmptySummaryRt.text, 'Details\nx');
        _expectSpanPartition(ghEmptySummaryRt);

        final MarkdownDocument wrappedAnchorDoc = _parse(
          '<a id="d">\n<details open>x</details>\n</a>\n',
          options: _defaults,
        );
        final MarkdownRenderedText wrappedAnchorRt = wrappedAnchorDoc
            .renderedTextOf(wrappedAnchorDoc.blocks.single);
        expect(wrappedAnchorRt.text, 'Details\nx');
        _expectSpanPartition(wrappedAnchorRt);

        // A DetailsBlockNode with an anchor inline and no summary text leaf
        // writes the fallback label with a null inline.
        final DetailsBlockNode anchorOnlyDetails = createFrozenDetailsBlockNode(
          blockId: 'd-anchor',
          summary: '',
          summaryInlines: const <MarkdownInlineNode>[AnchorInlineNode('d')],
          initiallyOpen: true,
          children: const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-body',
              children: <MarkdownInlineNode>[TextNode('x')],
            ),
          ],
          hasSummaryElement: false,
          summaryDirection: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        final MarkdownDocument synthDoc = MarkdownDocument(
          source: '',
          options: _github,
          blocks: <MarkdownBlockNode>[anchorOnlyDetails],
        );
        final MarkdownRenderedText synthRt = synthDoc.renderedTextOf(
          anchorOnlyDetails,
        );
        expect(synthRt.text, 'Details\nx');
        _expectSpanPartition(synthRt);
        expect(synthRt.inlineAt(0), isNull);
        expect(synthRt.inlineAt(8), isA<TextNode>());
      },
    );
  });

  group('dangling breaks', () {
    // Mutation A: forcedBreak always emits '\n' -> '<p>\nx<br>\nx<br>\n</p>'
    // renders 'x\nx\n' and '<p><br></p>' renders '\n'.
    // Mutation B: drop every trailing break -> 'x<br><br>' renders 'x'
    // instead of 'x\n'.
    test('suppresses only a block-final dangling break', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        _defaults,
        _github,
      ]) {
        final MarkdownRenderedText trailingBr = _rendered(
          '<p>\nx<br>\nx<br>\n</p>\n',
          options: options,
        );
        expect(trailingBr.text, 'x\nx');
        _expectSpanPartition(trailingBr);

        final MarkdownRenderedText doubleBr = _rendered(
          'x<br><br>',
          options: options,
        );
        expect(doubleBr.text, 'x\n');
        _expectSpanPartition(doubleBr);

        final MarkdownDocument onlyBrDoc = _parse(
          '<p><br></p>\n',
          options: options,
        );
        final MarkdownRenderedText onlyBrRt = onlyBrDoc.renderedTextOf(
          onlyBrDoc.blocks.single,
        );
        expect(onlyBrRt.text, '');
        expect(onlyBrRt.spans, isEmpty);
        final HtmlBlockNode htmlBlock =
            onlyBrDoc.blocks.single as HtmlBlockNode;
        final ParagraphNode resolvedPara =
            htmlBlock.resolvedBlocks.single as ParagraphNode;
        expect(
          inlinesDrawLine(
            resolvedPara.children,
            resolveHtml: options.resolveHtml,
          ),
          isTrue,
        );
      }
    });
  });

  group('tentative separator rollback and autolink threading', () {
    // Mutation: omit _rollback(mark) in _writeWithTentativeSep -> leaves a
    // stray '\n\n' separator after a block whose content renders empty.
    test(
      'rolls back tentative separator across chunks, spans, and block ranges',
      () {
        const BlockQuoteNode quote = BlockQuoteNode(
          blockId: 'q-rollback',
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-1',
              children: <MarkdownInlineNode>[TextNode('One')],
            ),
            ParagraphNode(
              blockId: 'p-empty-br',
              children: <MarkdownInlineNode>[InlineBreakNode()],
            ),
            ParagraphNode(
              blockId: 'p-2',
              children: <MarkdownInlineNode>[TextNode('Two')],
            ),
          ],
        );
        const MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[quote],
        );
        final MarkdownRenderedText rt = doc.renderedTextOf(quote);
        expect(rt.text, 'One\n\nTwo');
        _expectSpanPartition(rt);
        expect(rt.blockPathAt(0).last.blockId, 'p-1');
        expect(rt.blockPathAt(3).last.blockId, 'q-rollback');
        expect(rt.blockPathAt(5).last.blockId, 'p-2');
      },
    );

    // Mutation: run autolink children in an isolated walker instead of
    // threading the outer DrawnInline -> fails to inherit preserve or collapse
    // spaces across the autolink boundary.
    test(
      'autolink threads through DrawnInline and emits one LinkNode span',
      () {
        final MarkdownRenderedText rt = _rendered(
          'Visit <https://example.org>  end.\n',
        );
        expect(rt.text, 'Visit https://example.org end.');
        _expectSpanPartition(rt);
        final int urlStart = rt.text.indexOf('https://example.org');
        final MarkdownRenderedSpan? linkSpan = rt.spanAt(urlStart);
        expect(linkSpan, isNotNull);
        expect(linkSpan!.inline, isA<LinkNode>());
        expect(linkSpan.renderedStart, urlStart);
        expect(linkSpan.renderedEnd, urlStart + 'https://example.org'.length);
      },
    );
  });

  group('rendered text guards', () {
    const String quotedInScope = '${quoteOpenMark}x${quoteCloseMark}yz';
    const String quotedInLine = '${quoteOpenMark}xy${quoteCloseMark}z';

    MarkdownRenderedText renderedParsedNest(
      MarkdownInlineNode Function(List<MarkdownInlineNode>) wrap,
      int outer,
    ) {
      List<MarkdownInlineNode> children = const <MarkdownInlineNode>[
        RawHtmlInlineNode('<sub>'),
        RawHtmlInlineNode('<q>'),
        TextNode('x'),
        RawHtmlInlineNode('</sub>'),
        TextNode('y'),
        RawHtmlInlineNode('</q>'),
        TextNode('z'),
      ];
      for (int i = 0; i < outer; i++) {
        children = <MarkdownInlineNode>[wrap(children)];
      }
      final ParagraphNode para = ParagraphNode(
        blockId: 'p',
        children: children,
      );
      final MarkdownDocument doc = MarkdownDocument(
        source: '',
        blocks: <MarkdownBlockNode>[para],
      );
      return doc.renderedTextOf(para);
    }

    // Mutation: change `inlineHtmlDepth + 1` to `inlineHtmlDepth` at the raw
    // widget-pair recursive call in `_RenderedTextAstBuilder._writeInlineRange`
    // (or `>=` to `>` in `DrawnInline.widgetPairCloseAt`) -> depth
    // `maxInlineHtmlWidgetDepth` still opens a sub-frame and renders `“x”yz`
    // instead of `“xy”z`.
    test('caps raw <sub> widget-pair depth at maxInlineHtmlWidgetDepth', () {
      String rawNest(int outer) =>
          '${'<sub>' * outer}<sub><q>x</sub>y</q>z${'</sub>' * outer}';

      final MarkdownRenderedText below = _rendered(
        rawNest(maxInlineHtmlWidgetDepth - 1),
      );
      expect(below.text, quotedInScope);
      _expectSpanPartition(below);

      final MarkdownRenderedText atBound = _rendered(
        rawNest(maxInlineHtmlWidgetDepth),
      );
      expect(atBound.text, quotedInLine);
      _expectSpanPartition(atBound);
    });

    // Mutations:
    // - change `inlineHtmlDepth + 1` to `inlineHtmlDepth` in the
    //   `SubscriptNode`, `SuperscriptNode`, or `AbbrInlineNode` caller in
    //   `_RenderedTextAstBuilder._writeInline` -> depth
    //   `maxInlineHtmlWidgetDepth` renders `“x”yz` instead of `“xy”z`;
    // - change the `: inlineHtmlDepth` cap branch in any of those three callers
    //   to `0` -> depth `maxInlineHtmlWidgetDepth + 1` renders `“x”yz` instead
    //   of `“xy”z`.
    final Map<String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>
    parsedDepthCallers =
        <String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>{
          'SubscriptNode': (List<MarkdownInlineNode> ch) =>
              SubscriptNode(children: ch),
          'SuperscriptNode': (List<MarkdownInlineNode> ch) =>
              SuperscriptNode(children: ch),
          'AbbrInlineNode': (List<MarkdownInlineNode> ch) =>
              AbbrInlineNode(title: 't', children: ch),
        };
    for (final MapEntry<
          String,
          MarkdownInlineNode Function(List<MarkdownInlineNode>)
        >
        entry
        in parsedDepthCallers.entries) {
      test('caps ${entry.key} depth at maxInlineHtmlWidgetDepth', () {
        final MarkdownRenderedText below = renderedParsedNest(
          entry.value,
          maxInlineHtmlWidgetDepth - 1,
        );
        expect(below.text, quotedInScope);
        _expectSpanPartition(below);

        final MarkdownRenderedText atBound = renderedParsedNest(
          entry.value,
          maxInlineHtmlWidgetDepth,
        );
        expect(atBound.text, quotedInLine);
        _expectSpanPartition(atBound);

        final MarkdownRenderedText pastBound = renderedParsedNest(
          entry.value,
          maxInlineHtmlWidgetDepth + 1,
        );
        expect(pastBound.text, quotedInLine);
        _expectSpanPartition(pastBound);
      });
    }

    // Mutations:
    // - delete `walker.atom();` on `PictureInlineNode` -> `'a <picture>...`
    //   collapses the trailing space and renders `'a pb'` (or `'a b'` for empty
    //   alt);
    // - change `walker.atom();` on `PictureInlineNode` to
    //   `walker.atom(nonEmpty: node.alt.isNotEmpty);` -> empty-alt picture
    //   renders `'a b'` instead of `'a  b'`;
    // - delete `walker.atom();` on `MathInlineNode` -> `'a $x$ b'` renders
    //   `'a xb'`;
    // - delete `walker.atom();` on `ImageNode`, or pass
    //   `nonEmpty: node.alt.isNotEmpty` or `nonEmpty: false` -> `'a ![](u.png) b'`
    //   renders `'a b'` instead of `'a  b'`.
    test('records PictureInlineNode, MathInlineNode, and ImageNode atoms', () {
      const String pictureAlt =
          'a <picture><source media="(prefers-color-scheme: dark)" '
          'srcset="d.png"><img src="l.png" alt="p"></picture> b';
      const String pictureEmptyAlt =
          'a <picture><source media="(prefers-color-scheme: dark)" '
          'srcset="d.png"><img src="l.png" alt=""></picture> b';
      const String pictureSrcsetFirst =
          'a <picture><source srcset="d.png" '
          'media="(prefers-color-scheme: dark)">'
          '<img src="l.png" alt="p"></picture> b';

      for (final MarkdownOptions options in const <MarkdownOptions>[
        _defaults,
        _github,
      ]) {
        final MarkdownDocument picDoc = _parse(pictureAlt, options: options);
        final ParagraphNode picPara = picDoc.blocks.single as ParagraphNode;
        expect(picPara.children.whereType<PictureInlineNode>(), hasLength(1));
        final MarkdownRenderedText picRt = picDoc.renderedTextOf(picPara);
        expect(picRt.text, 'a p b');
        _expectSpanPartition(picRt);

        final MarkdownDocument emptyPicDoc = _parse(
          pictureEmptyAlt,
          options: options,
        );
        final ParagraphNode emptyPicPara =
            emptyPicDoc.blocks.single as ParagraphNode;
        expect(
          emptyPicPara.children.whereType<PictureInlineNode>(),
          hasLength(1),
        );
        final MarkdownRenderedText emptyPicRt = emptyPicDoc.renderedTextOf(
          emptyPicPara,
        );
        expect(emptyPicRt.text, 'a  b');
        expect(emptyPicRt.spans, hasLength(2));
        _expectSpanPartition(emptyPicRt);

        final MarkdownDocument mathDoc = _parse('a \$x\$ b', options: options);
        final ParagraphNode mathPara = mathDoc.blocks.single as ParagraphNode;
        expect(mathPara.children.whereType<MathInlineNode>(), hasLength(1));
        final MarkdownRenderedText mathRt = mathDoc.renderedTextOf(mathPara);
        expect(mathRt.text, 'a x b');
        _expectSpanPartition(mathRt);

        final MarkdownDocument emptyImgDoc = _parse(
          'a ![](u.png) b',
          options: options,
        );
        final ParagraphNode emptyImgPara =
            emptyImgDoc.blocks.single as ParagraphNode;
        expect(emptyImgPara.children.whereType<ImageNode>(), hasLength(1));
        final MarkdownRenderedText emptyImgRt = emptyImgDoc.renderedTextOf(
          emptyImgPara,
        );
        expect(emptyImgRt.text, 'a  b');
        expect(emptyImgRt.spans, hasLength(2));
        _expectSpanPartition(emptyImgRt);
      }

      final MarkdownDocument ghPicDoc = _parse(
        pictureSrcsetFirst,
        options: _github,
      );
      final ParagraphNode ghPicPara = ghPicDoc.blocks.single as ParagraphNode;
      expect(ghPicPara.children.whereType<PictureInlineNode>(), hasLength(1));
      final MarkdownRenderedText ghPicRt = ghPicDoc.renderedTextOf(ghPicPara);
      expect(ghPicRt.text, 'a p b');
      _expectSpanPartition(ghPicRt);
    });

    // Mutations:
    // - skip `_writeInlineRange` for `AnchorInlineNode` -> `'a <a id="x">y </a> b'`
    //   renders `'a b'`;
    // - pass `ownContext: true` for `AnchorInlineNode` -> `'a<a id="x"> y </a>b'`
    //   trims the inner edges and renders `'ayb'`;
    // - pass `parentIndex: 0` for `AnchorInlineNode` -> `'a <a id="x">y </a><br>b'`
    //   re-scans index 1 instead of `<br>` and renders `'a y \nb'`.
    test(
      'threads AnchorInlineNode with non-empty children as a shared container',
      () {
        final MarkdownDocument doc = _parse(
          'a <a id="x">y </a> b',
          options: _github,
        );
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        final List<AnchorInlineNode> anchors = para.children
            .whereType<AnchorInlineNode>()
            .toList();
        expect(anchors, hasLength(1));
        expect(anchors.single.children, isNotEmpty);
        final MarkdownRenderedText rt = doc.renderedTextOf(para);
        expect(rt.text, 'a y b');
        _expectSpanPartition(rt);

        final MarkdownRenderedText tightRt = _rendered(
          'a<a id="x"> y </a>b',
          options: _github,
        );
        expect(tightRt.text, 'a y b');
        _expectSpanPartition(tightRt);

        final MarkdownRenderedText brRt = _rendered(
          'a <a id="x">y </a><br>b',
          options: _github,
        );
        expect(brRt.text, 'a y\nb');
        _expectSpanPartition(brRt);
      },
    );

    // Mutation: drop `resolveHtml: rules.resolveHtml` (or pass `false`) when
    // constructing `DrawnInline` in `_writeInlines` -> `'<tt>a  b</tt>'` under
    // `MarkdownOptions.github()` treats `<tt>` as unresolved and collapses to
    // `'a b'`.
    test(
      'forwards resolveHtml to DrawnInline so <tt> preserves spaces only under resolveHtml',
      () {
        final MarkdownRenderedText ghRt = _rendered(
          '<tt>a  b</tt>',
          options: _github,
        );
        expect(ghRt.text, 'a  b');
        _expectSpanPartition(ghRt);

        final MarkdownRenderedText defaultRt = _rendered(
          '<tt>a  b</tt>',
          options: _defaults,
        );
        expect(defaultRt.text, 'a b');
        _expectSpanPartition(defaultRt);
      },
    );

    // Mutations:
    // - change `if (_renderedLen > beforeHeader)` in `DetailsBlockNode` to
    //   `if (true)` -> `'<details open>\n\nx\n\n</details>\n'` prepends a
    //   stray newline and renders `'\nx'`;
    // - change `if (_renderedLen > beforeHeader)` to `if (false)` -> the titled
    //   details block omits its separator and renders `'Titlex'`.
    test('emits details header separator only when a header drew text', () {
      final MarkdownDocument noHeaderDoc = _parse(
        '<details open>\n\nx\n\n</details>\n',
        options: _defaults,
      );
      final DetailsBlockNode noHeader =
          noHeaderDoc.blocks.single as DetailsBlockNode;
      expect(noHeader.summary, isEmpty);
      final MarkdownRenderedText noHeaderRt = noHeaderDoc.renderedTextOf(
        noHeader,
      );
      expect(noHeaderRt.text, 'x');
      expect(noHeaderDoc.toPlainText(style: MarkdownTextStyle.rendered), 'x');
      _expectSpanPartition(noHeaderRt);

      final MarkdownDocument withHeaderDoc = _parse(
        '<details open>\n<summary>Title</summary>\n\nx\n\n</details>\n',
        options: _defaults,
      );
      final DetailsBlockNode withHeader =
          withHeaderDoc.blocks.single as DetailsBlockNode;
      final MarkdownRenderedText withHeaderRt = withHeaderDoc.renderedTextOf(
        withHeader,
      );
      expect(withHeaderRt.text, 'Title\nx');
      _expectSpanPartition(withHeaderRt);
    });
  });

  group('out-of-flow floated media whitespace collapsing', () {
    // Mutations:
    // (a) call walker.atom() instead of walker.mediaAtom(node.align) on
    //     ImageNode / PictureInlineNode in rendered_text.dart -> spaces around
    //     a floated image fail to collapse under MarkdownOptions.github()
    //     (e.g. 'a <img src="x.png" align="left"> b' renders 'a  b');
    // (b) skip the alt emit for floated media -> alt="pic" case drops 'pic';
    // (c) trim whitespace in align matching -> align=" left " collapses spaces
    //     instead of staying atomic as htmlImgAlignOf specifies.
    test(
      'collapses spaces across floated media under MarkdownOptions.github() and keeps atomic spacing under default options',
      () {
        const List<(String, String, String)> cases = <(String, String, String)>[
          ('a <img src="x.png" align="left"> b', 'a b', 'a  b'),
          ('a <img src="x.png" alt="pic" align="left"> b', 'a picb', 'a pic b'),
          ('a <img src="x.png" align=" left "> b', 'a  b', 'a  b'),
          (' <img src="x.png" align="right"> b', 'b', ' b'),
          ('a <img src="x.png" align="left"> ', 'a', 'a '),
          ('a<br><img src="x.png" align="left"> b', 'a\nb', 'a\n b'),
          (
            'a <picture><source media="(prefers-color-scheme: dark)" srcset="d.png"><img src="l.png" align="left"></picture> b',
            'a b',
            'a  b',
          ),
        ];

        for (final (String source, String githubText, String defaultText)
            in cases) {
          final MarkdownRenderedText ghRt = _rendered(source, options: _github);
          expect(ghRt.text, githubText, reason: 'github: $source');
          _expectSpanPartition(ghRt);

          final MarkdownRenderedText defaultRt = _rendered(
            source,
            options: _defaults,
          );
          expect(defaultRt.text, defaultText, reason: 'default: $source');
          _expectSpanPartition(defaultRt);
        }
      },
    );
  });

  group('rendered plain text and quotation marks', () {
    // Mutation: leave the quotation-mark ranges out only in the Flutter copy
    // composer, so toPlainText(style: MarkdownTextStyle.rendered) keeps the
    // marks.
    test('toPlainText under the rendered style leaves out the marks a <q> '
        'draws and renderedTextOf keeps them', () {
      final MarkdownDocument doc = _parse(
        'He said <q>hi</q> there\n',
        options: _github,
      );
      expect(
        doc.toPlainText(style: MarkdownTextStyle.rendered),
        'He said hi there',
      );
      expect(doc.renderedTextOf(doc.blocks.single).text, 'He said “hi” there');
    });

    // Mutation: skip writing the marks in the plain walk instead of cutting
    // their ranges, so a block-quote paragraph that holds only `<q></q>` also
    // loses the blank line before it.
    // Mutation: keep the blank line written before a top-level block that
    // holds only `<q></q>`.
    test('the rendered plain text is the rendered text with every '
        'quotation-mark range left out', () {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        _defaults,
        _github,
      ]) {
        for (final String source in const <String>[
          'He said <q>hi</q> there <kbd>x</kbd>\n',
          'a <q>b <q>c</q> d</q> e\n',
          'open <q>never closed\n',
          '- a\n- <q></q>\n',
          '> a\n>\n> <q></q>\n',
          '<p><q> a </q></p>\n',
          '> quoted <q>q</q>\n>\n> next\n',
          'a\n\n<q></q>\n\nb\n',
          '<q></q>\n\n***\n\nb <q>c</q>\n',
        ]) {
          final MarkdownDocument doc = _parse(source, options: options);
          final List<String> parts = <String>[];
          for (final MarkdownBlockNode block in doc.blocks) {
            final MarkdownRenderedText rendered = doc.renderedTextOf(block);
            final StringBuffer kept = StringBuffer();
            final List<int> atoms = renderedAtomsOf(rendered);
            int at = 0;
            for (int i = 0; i < atoms.length; i += 3) {
              if (atoms[i + 2] == AtomKind.quoteMark.index) {
                kept.write(rendered.text.substring(at, atoms[i]));
                at = atoms[i + 1];
              }
            }
            kept.write(rendered.text.substring(at));
            if (kept.isNotEmpty) {
              parts.add(kept.toString());
            }
          }
          expect(
            doc.toPlainText(style: MarkdownTextStyle.rendered),
            parts.join('\n\n'),
            reason: '$source (${options.resolveHtml})',
          );
        }
      }
    });
  });
}
