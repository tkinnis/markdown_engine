import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show detailsDefaultSummaryLabel, detailsSummaryOf, htmlBlockLiteralMapOf;
import 'package:markdown_engine/src/drawn_inline.dart'
    show debugDrawnInlineSteps, inlinesDrawLine;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        debugHtmlInlineDecodeLookups,
        debugHtmlInlineListCopies,
        debugHtmlInlineTrimSteps,
        debugHtmlInlineWalkers,
        debugResetHtmlInlinePassCounts,
        debugResetHtmlInlineTrimSteps;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _defaults = MarkdownOptions();
const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _githubComment = MarkdownOptions.githubComment();

String _slice(String source, SourceSpan span) =>
    source.substring(span.startOffset, span.endOffset);

MarkdownBlockNode _unwrapSingleDiv(List<MarkdownBlockNode> blocks) {
  MarkdownBlockNode cur = blocks.single;
  while (cur is AlignedBlockNode) {
    cur = cur.children.single;
  }
  return cur;
}

/// The slice of [source] each node of [nodes] spans, in pre-order.
List<String> _sourceTexts(List<MarkdownInlineNode> nodes, String source) {
  final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
  _collectInlines(nodes, all);
  return <String>[
    for (final MarkdownInlineNode n in all) _slice(source, n.span),
  ];
}

void _collectInlines(
  List<MarkdownInlineNode> nodes,
  List<MarkdownInlineNode> out,
) {
  for (final MarkdownInlineNode node in nodes) {
    out.add(node);
    switch (node) {
      case EmphasisNode():
        _collectInlines(node.children, out);
      case StrongNode():
        _collectInlines(node.children, out);
      case StrikethroughNode():
        _collectInlines(node.children, out);
      case HighlightNode():
        _collectInlines(node.children, out);
      case SubscriptNode():
        _collectInlines(node.children, out);
      case SuperscriptNode():
        _collectInlines(node.children, out);
      case LinkNode():
        _collectInlines(node.children, out);
      case KbdInlineNode():
        _collectInlines(node.children, out);
      case AbbrInlineNode():
        _collectInlines(node.children, out);
      case AnchorInlineNode():
        _collectInlines(node.children, out);
      case TextNode():
      case SoftBreakNode():
      case HardBreakNode():
      case InlineBreakNode():
      case CodeSpanNode():
      case ImageNode():
      case PictureInlineNode():
      case MathInlineNode():
      case FootnoteRefNode():
      case RawHtmlInlineNode():
        break;
    }
  }
}

void _collectBlocks(
  List<MarkdownBlockNode> blocks,
  List<MarkdownBlockNode> out,
) {
  for (final MarkdownBlockNode block in blocks) {
    out.add(block);
    switch (block) {
      case BlockQuoteNode():
        _collectBlocks(block.children, out);
      case AlertNode():
        _collectBlocks(block.children, out);
      case AlignedBlockNode():
        _collectBlocks(block.children, out);
      case DetailsBlockNode():
        _collectBlocks(block.children, out);
      case FigureBlockNode():
        _collectBlocks(block.children, out);
      case ListNode():
        for (final ListItemNode item in block.items) {
          _collectBlocks(item.children, out);
        }
      case ListItemNode():
        _collectBlocks(block.children, out);
      case DefinitionListNode():
        for (final DefinitionGroup group in block.groups) {
          for (final List<MarkdownBlockNode> def in group.definitions) {
            _collectBlocks(def, out);
          }
        }
      case FootnoteDefinitionNode():
        _collectBlocks(block.children, out);
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode def in block.definitions) {
          _collectBlocks(def.children, out);
        }
      case ParagraphNode():
      case HeadingNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
      case FrontmatterNode():
        break;
    }
  }
}

void _expectAllRenderedSpansNonZero(
  MarkdownRenderedText rt, {
  required String reason,
}) {
  for (final MarkdownRenderedSpan sp in rt.spans) {
    final MarkdownInlineNode? inline = sp.inline;
    if (inline == null) {
      continue;
    }
    expect(
      inline.span,
      isNot(equals(SourceSpan.zero)),
      reason: '$reason (${inline.runtimeType})',
    );
  }
}

void main() {
  final MarkdownOptions githubEngine = _github.copyWith(
    htmlTagSet: MarkdownHtmlTagSet.engine,
  );

  group('HTML converter inline source spans', () {
    // Mutations: pass SourceSpan.zero to createFrozenKbdInlineNode or
    // createFrozenAbbrInlineNode; drop span on TextNode, InlineBreakNode, or
    // CodeSpanNode; drop literalMap in _HtmlLiteralSpans.
    test(
      'attaches exact source spans to prose, formatting, kbd, abbr, entities, br, and code',
      () {
        const String source =
            '<p>Hello <b>world</b> &amp; <kbd>Ctrl</kbd> '
            '<abbr title="HyperText">HTML</abbr><br><code>x</code></p>\n';

        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          githubEngine,
        ]) {
          final MarkdownDocument doc = _engine.parse(source, options: options);
          final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              _unwrapSingleDiv(htmlBlock.resolvedBlocks) as ParagraphNode;

          final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
          _collectInlines(para.children, all);
          for (final MarkdownInlineNode node in all) {
            expect(
              node.span,
              isNot(equals(SourceSpan.zero)),
              reason:
                  '${node.runtimeType} under '
                  'resolveHtml=${options.resolveHtml}',
            );
          }

          final TextNode helloText = all.whereType<TextNode>().first;
          expect(helloText.text, 'Hello ');
          expect(_slice(source, helloText.span), 'Hello ');

          final StrongNode strong = all.whereType<StrongNode>().single;
          expect(_slice(source, strong.span), '<b>world</b>');
          expect(_slice(source, strong.children.single.span), 'world');

          final KbdInlineNode kbd = all.whereType<KbdInlineNode>().single;
          expect(_slice(source, kbd.span), '<kbd>Ctrl</kbd>');
          expect(_slice(source, kbd.children.single.span), 'Ctrl');

          final AbbrInlineNode abbr = all.whereType<AbbrInlineNode>().single;
          expect(
            _slice(source, abbr.span),
            '<abbr title="HyperText">HTML</abbr>',
          );
          expect(_slice(source, abbr.children.single.span), 'HTML');

          final InlineBreakNode br = all.whereType<InlineBreakNode>().single;
          expect(_slice(source, br.span), '<br>');

          final CodeSpanNode code = all.whereType<CodeSpanNode>().single;
          expect(_slice(source, code.span), '<code>x</code>');

          final TextNode ampText = all.whereType<TextNode>().firstWhere(
            (TextNode t) => t.text.contains('&'),
          );
          expect(_slice(source, ampText.span), ' &amp; ');

          final MarkdownRenderedText rt = doc.renderedTextOf(htmlBlock);
          expect(rt.text, 'Hello world & Ctrl HTML\nx');
          _expectAllRenderedSpansNonZero(
            rt,
            reason: 'resolveHtml=${options.resolveHtml}',
          );
        }

        const String directSource =
            '<div>\n'
            't <kbd>K</kbd> <abbr title="t">A</abbr> b<br>'
            'c www.example.com <code>k</code> &amp; d\n'
            '</div>\n';
        for (final MarkdownOptions options in <MarkdownOptions>[
          _github,
          _githubComment,
          githubEngine,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            directSource,
            options: options,
          );
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              _unwrapSingleDiv(block.resolvedBlocks) as ParagraphNode;
          final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
          _collectInlines(para.children, all);

          final TextNode leadText = para.children.first as TextNode;
          expect(leadText.text, 't ');
          expect(_slice(directSource, leadText.span), 't ');

          final KbdInlineNode kbd = all.whereType<KbdInlineNode>().single;
          expect(_slice(directSource, kbd.span), '<kbd>K</kbd>');
          expect(_slice(directSource, kbd.children.single.span), 'K');

          if (options.htmlTagSet == MarkdownHtmlTagSet.engine) {
            final AbbrInlineNode abbr = all.whereType<AbbrInlineNode>().single;
            expect(_slice(directSource, abbr.span), '<abbr title="t">A</abbr>');
            expect(_slice(directSource, abbr.children.single.span), 'A');

            final TextNode afterAbbr = all.whereType<TextNode>().firstWhere(
              (TextNode t) => t.text == ' b',
            );
            expect(_slice(directSource, afterAbbr.span), ' b');
          } else {
            expect(all.whereType<AbbrInlineNode>(), isEmpty);
            final TextNode merged = all.whereType<TextNode>().firstWhere(
              (TextNode t) => t.text == ' A b',
            );
            expect(
              _slice(directSource, merged.span),
              ' <abbr title="t">A</abbr> b',
            );
          }

          final TextNode ampText = all.whereType<TextNode>().firstWhere(
            (TextNode t) => t.text == ' & d',
          );
          expect(_slice(directSource, ampText.span), ' &amp; d');

          final MarkdownRenderedText rt = doc.renderedTextOf(block);
          _expectAllRenderedSpansNonZero(
            rt,
            reason:
                'direct case ${options.githubSurface}/${options.htmlTagSet}',
          );

          final MarkdownRenderedSpan kSpan = rt.spans.firstWhere(
            (MarkdownRenderedSpan s) =>
                rt.text.substring(s.renderedStart, s.renderedEnd) == 'K',
          );
          expect(_slice(directSource, kSpan.inline!.span), 'K');

          final MarkdownRenderedSpan brSpan = rt.spans.firstWhere(
            (MarkdownRenderedSpan s) => s.inline is InlineBreakNode,
          );
          expect(_slice(directSource, brSpan.inline!.span), '<br>');

          final MarkdownRenderedSpan codeSpan = rt.spans.firstWhere(
            (MarkdownRenderedSpan s) => s.inline is CodeSpanNode,
          );
          expect(_slice(directSource, codeSpan.inline!.span), '<code>k</code>');

          if (options.githubSurface == MarkdownGithubSurface.fileView) {
            final TextNode beforeAuto = all.whereType<TextNode>().firstWhere(
              (TextNode t) => t.text == 'c ',
            );
            expect(_slice(directSource, beforeAuto.span), 'c ');

            final MarkdownRenderedSpan autoSpan = rt.spans.firstWhere(
              (MarkdownRenderedSpan s) =>
                  s.inline is LinkNode && (s.inline! as LinkNode).isAutolink,
            );
            expect(
              _slice(directSource, autoSpan.inline!.span),
              'www.example.com',
            );
          } else {
            final TextNode plainUrl = all.whereType<TextNode>().firstWhere(
              (TextNode t) => t.text == 'c www.example.com ',
            );
            expect(_slice(directSource, plainUrl.span), 'c www.example.com ');
            expect(
              rt.spans.where((MarkdownRenderedSpan s) => s.inline is LinkNode),
              isEmpty,
            );
          }
        }
      },
    );

    // Mutations: restore span: SourceSpan.zero in _parseImageElement's
    // !resolveHtml branch; omit span: on _parseImageElement or
    // PictureInlineNode in _parsePictureElement's !resolveHtml branch.
    test(
      'attaches exact element spans to img and picture under both resolveHtml modes',
      () {
        const String imgSource =
            '<div>a <b>x</b> '
            '<img src="https://example.com/a.png" alt="alpha"></div>\n';
        const String picDarkSource =
            '<div><picture>'
            '<source media="(prefers-color-scheme: dark)" '
            'srcset="https://example.com/d.png">'
            '<img src="https://example.com/l.png" alt="pic">'
            '</picture></div>\n';
        const String picFallbackSource =
            '<div><picture>'
            '<img src="https://example.com/l.png" alt="fallback">'
            '</picture></div>\n';

        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument imgDoc = _engine.parse(
            imgSource,
            options: options,
          );
          final HtmlBlockNode imgBlock = imgDoc.blocks.single as HtmlBlockNode;
          final MarkdownRenderedText imgRt = imgDoc.renderedTextOf(imgBlock);
          expect(imgRt.text, 'a x alpha');
          _expectAllRenderedSpansNonZero(imgRt, reason: 'img');
          final MarkdownRenderedSpan imgSpan = imgRt.spans.firstWhere(
            (MarkdownRenderedSpan s) => s.inline is ImageNode,
          );
          expect(
            _slice(imgSource, imgSpan.inline!.span),
            '<img src="https://example.com/a.png" alt="alpha">',
          );
          expect(_slice(imgSource, imgRt.spans[0].inline!.span), 'a ');
          expect(_slice(imgSource, imgRt.spans[1].inline!.span), 'x');

          final MarkdownDocument picDoc = _engine.parse(
            picDarkSource,
            options: options,
          );
          final HtmlBlockNode picBlock = picDoc.blocks.single as HtmlBlockNode;
          final MarkdownRenderedText picRt = picDoc.renderedTextOf(picBlock);
          expect(picRt.text, 'pic');
          final PictureInlineNode pic =
              picRt.spans.single.inline! as PictureInlineNode;
          expect(
            _slice(picDarkSource, pic.span),
            '<picture>'
            '<source media="(prefers-color-scheme: dark)" '
            'srcset="https://example.com/d.png">'
            '<img src="https://example.com/l.png" alt="pic">'
            '</picture>',
          );

          final MarkdownDocument fbDoc = _engine.parse(
            picFallbackSource,
            options: options,
          );
          final HtmlBlockNode fbBlock = fbDoc.blocks.single as HtmlBlockNode;
          final MarkdownRenderedText fbRt = fbDoc.renderedTextOf(fbBlock);
          expect(fbRt.text, 'fallback');
          final ImageNode fbImg = fbRt.spans.single.inline! as ImageNode;
          expect(
            _slice(picFallbackSource, fbImg.span),
            '<picture>'
            '<img src="https://example.com/l.png" alt="fallback">'
            '</picture>',
          );
        }

        // The lazily resolved blocks hold the leaves rendered text maps.
        final MarkdownDocument lazyDoc = _engine.parse(imgSource);
        final HtmlBlockNode lazyBlock = lazyDoc.blocks.single as HtmlBlockNode;
        final List<MarkdownInlineNode> lazyInlines = <MarkdownInlineNode>[];
        _collectInlines(
          (lazyBlock.resolvedBlocks.single as ParagraphNode).children,
          lazyInlines,
        );
        final MarkdownRenderedText lazyRt = lazyDoc.renderedTextOf(lazyBlock);
        expect(
          lazyInlines,
          containsAll(<MarkdownInlineNode>[
            for (final MarkdownRenderedSpan s in lazyRt.spans) ?s.inline,
          ]),
        );
        for (final MarkdownInlineNode inline in lazyInlines) {
          expect(inline.span, isNot(SourceSpan.zero));
        }
      },
    );

    // Mutations: leave SourceSpan.zero on autolink LinkNode, its label
    // TextNode, or surrounding TextNodes; leave trimmed TextNode without its
    // span before <br>.
    test(
      'maps raw-HTML autolinks, entity-prefixed autolinks, and trimmed text before br',
      () {
        const String source =
            '<div>Visit https://example.com/docs and mail '
            'user@example.com today.</div>\n';
        final MarkdownDocument doc = _engine.parse(source, options: _github);
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final ParagraphNode para =
            _unwrapSingleDiv(block.resolvedBlocks) as ParagraphNode;
        expect(para.children, hasLength(5));

        final TextNode lead = para.children[0] as TextNode;
        final LinkNode urlLink = para.children[1] as LinkNode;
        final TextNode mid = para.children[2] as TextNode;
        final LinkNode mailLink = para.children[3] as LinkNode;
        final TextNode tail = para.children[4] as TextNode;

        expect(_slice(source, lead.span), 'Visit ');
        expect(_slice(source, urlLink.span), 'https://example.com/docs');
        expect(
          _slice(source, urlLink.children.single.span),
          'https://example.com/docs',
        );
        expect(_slice(source, mid.span), ' and mail ');
        expect(_slice(source, mailLink.span), 'user@example.com');
        expect(
          _slice(source, mailLink.children.single.span),
          'user@example.com',
        );
        expect(_slice(source, tail.span), ' today.');

        expect(lead.span.endOffset, urlLink.span.startOffset);
        expect(urlLink.span.endOffset, mid.span.startOffset);
        expect(mid.span.endOffset, mailLink.span.startOffset);
        expect(mailLink.span.endOffset, tail.span.startOffset);

        // Character reference before an autolink maps each slice accurately.
        const String entitySource =
            '<div>See &amp; https://example.com/a done.</div>\n';
        final MarkdownDocument entityDoc = _engine.parse(
          entitySource,
          options: _github,
        );
        final ParagraphNode entityPara =
            _unwrapSingleDiv(
                  (entityDoc.blocks.single as HtmlBlockNode).resolvedBlocks,
                )
                as ParagraphNode;
        expect(entityPara.children, hasLength(3));
        expect(_slice(entitySource, entityPara.children[0].span), 'See &amp; ');
        final LinkNode entityLink = entityPara.children[1] as LinkNode;
        expect(_slice(entitySource, entityLink.span), 'https://example.com/a');
        expect(
          _slice(entitySource, entityLink.children.single.span),
          'https://example.com/a',
        );
        expect(_slice(entitySource, entityPara.children[2].span), ' done.');

        // Ancestor skip tags suppress raw-HTML autolinking.
        const String skipSource =
            '<div><code>https://a.example</code> '
            '<kbd>https://b.example</kbd> '
            '<samp>https://c.example</samp> '
            '<var>https://d.example</var> '
            '<tt>https://e.example</tt> '
            '<a name="n">https://f.example</a></div>\n';
        final MarkdownDocument skipDoc = _engine.parse(
          skipSource,
          options: _github,
        );
        final List<MarkdownInlineNode> skipInlines = <MarkdownInlineNode>[];
        _collectInlines(
          (_unwrapSingleDiv(
                    (skipDoc.blocks.single as HtmlBlockNode).resolvedBlocks,
                  )
                  as ParagraphNode)
              .children,
          skipInlines,
        );
        expect(skipInlines.whereType<LinkNode>(), isEmpty);

        // Trimmed text before <br> keeps a shortened span covering the kept text.
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          const String br1 = '<div>a <br>b</div>\n';
          final MarkdownDocument d1 = _engine.parse(br1, options: options);
          final MarkdownRenderedText rt1 = d1.renderedTextOf(d1.blocks.single);
          expect(rt1.text, 'a\nb');
          expect(_slice(br1, rt1.spans.first.inline!.span), 'a');

          const String br2 = '<div><b>x </b><br>y</div>\n';
          final MarkdownDocument d2 = _engine.parse(br2, options: options);
          final MarkdownRenderedText rt2 = d2.renderedTextOf(d2.blocks.single);
          expect(rt2.text, 'x\ny');
          expect(_slice(br2, rt2.spans.first.inline!.span), 'x');
        }
      },
    );

    // Mutations: omit span on cell <pre> CodeSpanNode, extra <thead> StrongNode
    // wrapper, flattened cell separator TextNode(' '), or flattened row
    // InlineBreakNode.
    test(
      'attaches element spans to inline table cells, cell pre, extra thead, and flattened nested tables',
      () {
        const String source =
            '<table>'
            '<thead>'
            '<tr><th>H1</th><th>H2</th><th>H3</th></tr>'
            '<tr><th>Sub</th><th></th><th></th></tr>'
            '</thead>'
            '<tbody>'
            '<tr>'
            '<td>alpha</td>'
            '<td><pre>code</pre></td>'
            '<td><table><tr><td><b>c1</b></td><td><b>c2</b></td></tr>'
            '<tr><td>r2</td></tr></table></td>'
            '</tr>'
            '</tbody>'
            '</table>\n';

        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument doc = _engine.parse(source, options: options);
          final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
          final TableNode table = htmlBlock.resolvedBlocks.single as TableNode;

          // Extra <thead> row wraps cell content in StrongNode with cell span.
          final StrongNode subStrong =
              table.rows[0][0].children.single as StrongNode;
          expect(_slice(source, subStrong.span), '<th>Sub</th>');

          // Cell <pre> produces CodeSpanNode spanning <pre>code</pre>.
          final CodeSpanNode preCode =
              table.rows[1][1].children.single as CodeSpanNode;
          expect(preCode.literal, 'code');
          expect(_slice(source, preCode.span), '<pre>code</pre>');

          // Flattened nested table: cell separator's span (second <td>) unions
          // with the adjacent cell texts, and the row break spans the second
          // <tr>.
          final List<MarkdownInlineNode> nestedCell = table.rows[1][2].children;
          final TextNode firstRowText = nestedCell[0] as TextNode;
          expect(firstRowText.text, 'c1 c2');
          expect(
            _slice(source, firstRowText.span),
            'c1</b></td><td><b>c2</b></td>',
          );

          final InlineBreakNode rowBr = nestedCell
              .whereType<InlineBreakNode>()
              .single;
          expect(_slice(source, rowBr.span), '<tr><td>r2</td></tr>');

          final MarkdownRenderedText rt = doc.renderedTextOf(htmlBlock);
          _expectAllRenderedSpansNonZero(
            rt,
            reason: 'table resolveHtml=${options.resolveHtml}',
          );
          for (final MarkdownRenderedSpan sp in rt.spans) {
            final MarkdownInlineNode? inline = sp.inline;
            if (inline == null) {
              continue;
            }
            expect(
              inline.span.startOffset,
              greaterThanOrEqualTo(table.span.startOffset),
            );
            expect(
              inline.span.endOffset,
              lessThanOrEqualTo(table.span.endOffset),
            );
          }
        }

        // Flattened nested table with autolinked cells keeps a standalone
        // TextNode(' ') separator whose exact span covers the second <td>.
        const String linkTableSource =
            '<table><tr><td><table>'
            '<tr><td>https://a.test</td><td>https://b.test</td></tr>'
            '</table></td></tr></table>\n';
        final MarkdownDocument linkTableDoc = _engine.parse(
          linkTableSource,
          options: _github,
        );
        final TableNode linkTable =
            (linkTableDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as TableNode;
        final List<MarkdownInlineNode> linkCell = linkTable.rows[0][0].children;
        final TextNode standaloneSep = linkCell.whereType<TextNode>().single;
        expect(standaloneSep.text, ' ');
        expect(
          _slice(linkTableSource, standaloneSep.span),
          '<td>https://b.test</td>',
        );
      },
    );

    // Mutation: synthesise TextNode(block.summary) in _prependAnchorToBlock's
    // DetailsBlockNode arm (leaves a zero-span TextNode in summaryInlines).
    test(
      'attaches anchor to summaryless details without synthesising a summary TextNode',
      () {
        const List<({String source, String anchorSlice})>
        githubCases = <({String source, String anchorSlice})>[
          (
            source: '<details open id="d"><p>Body</p></details>\n',
            anchorSlice: '<details open id="d"><p>Body</p></details>',
          ),
          (
            source:
                '<details open id="d"><summary></summary><p>Body</p></details>\n',
            anchorSlice:
                '<details open id="d"><summary></summary><p>Body</p></details>',
          ),
          (
            source:
                '<span id="sec">\n<details open><p>Body</p></details>\n</span>\n',
            anchorSlice:
                '<span id="sec">\n<details open><p>Body</p></details>\n</span>',
          ),
          (
            source:
                '<a name="top">\n<details open><p>Body</p></details>\n</a>\n',
            anchorSlice:
                '<a name="top">\n<details open><p>Body</p></details>\n</a>',
          ),
        ];
        for (final ({String source, String anchorSlice}) c in githubCases) {
          final String source = c.source;
          final MarkdownDocument doc = _engine.parse(source, options: _github);
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          final DetailsBlockNode details =
              block.resolvedBlocks.single as DetailsBlockNode;

          expect(details.summaryInlines, hasLength(1));
          expect(details.summaryInlines.single, isA<AnchorInlineNode>());
          expect(
            _slice(source, details.summaryInlines.single.span),
            c.anchorSlice,
          );
          expect(details.summaryInlines.whereType<TextNode>(), isEmpty);
          expect(
            inlinesDrawLine(details.summaryInlines, resolveHtml: true),
            isFalse,
          );
          expect(
            detailsSummaryOf(details, resolveHtml: true).label,
            detailsDefaultSummaryLabel,
          );

          final MarkdownRenderedText rt = doc.renderedTextOf(block);
          expect(rt.text, 'Details\nBody');
          expect(
            rt.text.substring(
              rt.spans.first.renderedStart,
              rt.spans.first.renderedEnd,
            ),
            'Details',
          );
          expect(rt.spans.first.inline, isNull);
          _expectAllRenderedSpansNonZero(rt, reason: source);
        }

        // Under default options, a type-7 anchor block around <details> routes
        // through _prependAnchorToBlock without synthesising a TextNode.
        const List<({String source, String anchorSlice})>
        defaultCases = <({String source, String anchorSlice})>[
          (
            source: '<a id="d">\n<details open><p>Body</p></details>\n</a>\n',
            anchorSlice:
                '<a id="d">\n<details open><p>Body</p></details>\n</a>',
          ),
          (
            source:
                '<a name="top">\n<details open><p>Body</p></details>\n</a>\n',
            anchorSlice:
                '<a name="top">\n<details open><p>Body</p></details>\n</a>',
          ),
        ];
        for (final ({String source, String anchorSlice}) c in defaultCases) {
          final String source = c.source;
          final MarkdownDocument doc = _engine.parse(
            source,
            options: _defaults,
          );
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          final DetailsBlockNode details =
              block.resolvedBlocks.single as DetailsBlockNode;

          expect(details.summaryInlines, hasLength(1));
          expect(details.summaryInlines.single, isA<AnchorInlineNode>());
          expect(
            _slice(source, details.summaryInlines.single.span),
            c.anchorSlice,
          );
          expect(details.summaryInlines.whereType<TextNode>(), isEmpty);
          expect(
            inlinesDrawLine(details.summaryInlines, resolveHtml: false),
            isFalse,
          );
          expect(
            detailsSummaryOf(details, resolveHtml: false).label,
            detailsDefaultSummaryLabel,
          );

          final MarkdownRenderedText rt = doc.renderedTextOf(block);
          expect(rt.text, 'Details\nBody');
          expect(rt.spans.first.inline, isNull);
          _expectAllRenderedSpansNonZero(rt, reason: source);
        }
      },
    );

    // Mutation: pass literalMap: null to TextSourceMap in
    // _parseHtmlBlockFragmentBody (spans inside prefixed containers shift early
    // by the prefix bytes).
    test(
      'maps HTML-derived leaf spans accurately inside nested containers and after incremental shifts',
      () {
        const String quotedListSource =
            '> - <div align="center"><b>lead</b>\n'
            '>\t<b>quoted</b> <kbd>K</kbd> '
            '<img src="https://example.com/a.png" alt="i">\n'
            '>   </div>\n';
        const String prefix = '# Heading\n\nIntro line.\n\n';
        const String editedQuotedList = '$prefix$quotedListSource';
        final IncrementalMarkdownParser incremental =
            IncrementalMarkdownParser();

        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            quotedListSource,
            options: options,
          );
          final List<MarkdownBlockNode> blocks = <MarkdownBlockNode>[];
          _collectBlocks(doc.blocks, blocks);
          final HtmlBlockNode htmlBlock = blocks
              .whereType<HtmlBlockNode>()
              .single;
          expect(htmlBlockLiteralMapOf(htmlBlock), isNotNull);

          final MarkdownRenderedText rt = doc.renderedTextOf(htmlBlock);
          expect(rt.text, 'lead quoted K i');
          _expectAllRenderedSpansNonZero(rt, reason: 'nested container');

          MarkdownRenderedSpan spanForText(
            MarkdownRenderedText rendered,
            String text,
          ) => rendered.spans.firstWhere(
            (MarkdownRenderedSpan s) =>
                rendered.text.substring(s.renderedStart, s.renderedEnd) == text,
          );

          expect(
            _slice(quotedListSource, spanForText(rt, 'lead').inline!.span),
            'lead',
          );
          expect(
            _slice(quotedListSource, spanForText(rt, 'quoted').inline!.span),
            'quoted',
          );
          expect(
            _slice(quotedListSource, spanForText(rt, 'K').inline!.span),
            'K',
          );
          final MarkdownRenderedSpan imgSpan = rt.spans.firstWhere(
            (MarkdownRenderedSpan s) => s.inline is ImageNode,
          );
          expect(
            _slice(quotedListSource, imgSpan.inline!.span),
            '<img src="https://example.com/a.png" alt="i">',
          );

          final IncrementalParseResult inc = incremental.parseIncremental(
            editedQuotedList,
            previousDocument: doc,
            editStartOffset: 0,
            editOldEndOffset: 0,
            editNewEndOffset: prefix.length,
            options: options,
          );
          final MarkdownDocument fresh = _engine.parse(
            editedQuotedList,
            options: options,
          );
          expect(
            inc.document.renderedTextOf(inc.document.blocks.last),
            fresh.renderedTextOf(fresh.blocks.last),
          );
          final MarkdownRenderedText shiftedRt = inc.document.renderedTextOf(
            inc.document.blocks.last,
          );
          _expectAllRenderedSpansNonZero(shiftedRt, reason: 'shifted nested');
          expect(
            _slice(
              editedQuotedList,
              spanForText(shiftedRt, 'quoted').inline!.span,
            ),
            'quoted',
          );
          expect(
            _slice(editedQuotedList, spanForText(shiftedRt, 'K').inline!.span),
            'K',
          );
          final MarkdownRenderedSpan shiftedImg = shiftedRt.spans.firstWhere(
            (MarkdownRenderedSpan s) => s.inline is ImageNode,
          );
          expect(
            _slice(editedQuotedList, shiftedImg.inline!.span),
            '<img src="https://example.com/a.png" alt="i">',
          );
        }

        // Multi-line blockquote, list item, details, and figure containers.
        for (final ({String src, List<String> tokens}) containerCase
            in const <({String src, List<String> tokens})>[
              (
                src: '> <div>\n> a <b>y</b>\n> </div>\n',
                tokens: <String>['a ', 'y'],
              ),
              (
                src: '- <div>\n  a <b>y</b>\n  </div>\n',
                tokens: <String>['a ', 'y'],
              ),
              (
                src:
                    '<details open>\n<summary>S</summary>\n\n'
                    '<div><b>inside</b></div>\n\n</details>\n',
                tokens: <String>['inside'],
              ),
            ]) {
          for (final MarkdownOptions options in const <MarkdownOptions>[
            _defaults,
            _github,
          ]) {
            final MarkdownDocument doc = _engine.parse(
              containerCase.src,
              options: options,
            );
            final MarkdownRenderedText rt = doc.renderedTextOf(
              doc.blocks.single,
            );
            _expectAllRenderedSpansNonZero(rt, reason: containerCase.src);
            for (final String token in containerCase.tokens) {
              final MarkdownRenderedSpan target = rt.spans.firstWhere(
                (MarkdownRenderedSpan s) =>
                    rt.text.substring(s.renderedStart, s.renderedEnd) == token,
              );
              expect(_slice(containerCase.src, target.inline!.span), token);
            }
          }
        }

        const String figureSource =
            '<figure>\n\n<div><b>fig</b></div>\n\n'
            '<figcaption>Cap</figcaption>\n</figure>\n';
        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          githubEngine,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            figureSource,
            options: options,
          );
          final MarkdownRenderedText rt = doc.renderedTextOf(doc.blocks.single);
          _expectAllRenderedSpansNonZero(rt, reason: 'figure');
          final MarkdownRenderedSpan figSpan = rt.spans.firstWhere(
            (MarkdownRenderedSpan s) =>
                rt.text.substring(s.renderedStart, s.renderedEnd) == 'fig',
          );
          expect(_slice(figureSource, figSpan.inline!.span), 'fig');
        }
      },
    );

    // Mutations: add rawHtmlChildOffsetDelta/rawHtmlChildLineDelta to a
    // transient resolution's runs, drop inherited (offD, lineD), or leave an
    // attached fragment's leaves unshifted.
    test(
      'shifted unresolved and resolved HTML blocks match fresh parses across warm, cold, and reconciled paths',
      () {
        const String base =
            'Paragraph.\n\n<div><b>bold</b> <i>ital</i></div>\n';
        const String insert = '# Heading\n\n';
        const String edited = '$insert$base';
        final IncrementalMarkdownParser incremental =
            IncrementalMarkdownParser();

        final MarkdownDocument warmBase = _engine.parse(base);
        // The lazily resolved memo carries every leaf's document span.
        final HtmlBlockNode baseHtml = warmBase.blocks[1] as HtmlBlockNode;
        expect(
          _sourceTexts(
            (baseHtml.resolvedBlocks.single as ParagraphNode).children,
            base,
          ),
          <String>['<b>bold</b>', 'bold', ' ', '<i>ital</i>', 'ital'],
        );

        final IncrementalParseResult shifted = incremental.parseIncremental(
          edited,
          previousDocument: warmBase,
          editStartOffset: 0,
          editOldEndOffset: 0,
          editNewEndOffset: insert.length,
        );
        final MarkdownDocument fresh = _engine.parse(edited);
        final HtmlBlockNode shiftedBlock =
            shifted.document.blocks.last as HtmlBlockNode;
        final HtmlBlockNode freshBlock = fresh.blocks.last as HtmlBlockNode;

        final MarkdownRenderedText shiftedRt = shifted.document.renderedTextOf(
          shiftedBlock,
        );
        final MarkdownRenderedText freshRt = fresh.renderedTextOf(freshBlock);
        expect(shiftedRt.text, 'bold ital');
        expect(shiftedRt, freshRt);
        _expectAllRenderedSpansNonZero(shiftedRt, reason: 'shifted unresolved');
        expect(_slice(edited, shiftedRt.spans[0].inline!.span), 'bold');
        expect(_slice(edited, shiftedRt.spans[1].inline!.span), ' ');
        expect(_slice(edited, shiftedRt.spans[2].inline!.span), 'ital');
        // The shifted copy reads the memo at its own position.
        expect(
          _sourceTexts(
            (shiftedBlock.resolvedBlocks.single as ParagraphNode).children,
            edited,
          ),
          <String>['<b>bold</b>', 'bold', ' ', '<i>ital</i>', 'ital'],
        );

        // Nested quoted HTML block across warm, cold, and reconciled shifts.
        const String nestedBase = 'x\n\n> <div>a <b>y</b></div>\n';
        const String nestedEdited = '$insert$nestedBase';
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument warmDoc = _engine.parse(
            nestedBase,
            options: options,
          );
          warmDoc.renderedTextOf(warmDoc.blocks.last);
          final MarkdownDocument coldDoc = _engine.parse(
            nestedBase,
            options: options,
          );
          final MarkdownDocument freshNested = _engine.parse(
            nestedEdited,
            options: options,
          );
          final MarkdownRenderedText expectedRt = freshNested.renderedTextOf(
            freshNested.blocks.last,
          );

          final MarkdownDocument warmShifted = incremental
              .parseIncremental(
                nestedEdited,
                previousDocument: warmDoc,
                editStartOffset: 0,
                editOldEndOffset: 0,
                editNewEndOffset: insert.length,
                options: options,
              )
              .document;
          final MarkdownDocument coldShifted = incremental
              .parseIncremental(
                nestedEdited,
                previousDocument: coldDoc,
                editStartOffset: 0,
                editOldEndOffset: 0,
                editNewEndOffset: insert.length,
                options: options,
              )
              .document;
          final MarkdownDocument reconciled = reconcileBlockIds(
            warmDoc,
            freshNested,
          );

          for (final MarkdownDocument candidate in <MarkdownDocument>[
            warmShifted,
            coldShifted,
            reconciled,
          ]) {
            final MarkdownRenderedText rt = candidate.renderedTextOf(
              candidate.blocks.last,
            );
            expect(rt, expectedRt);
            _expectAllRenderedSpansNonZero(rt, reason: 'nested shift');
            expect(_slice(nestedEdited, rt.spans[0].inline!.span), 'a ');
            expect(_slice(nestedEdited, rt.spans[1].inline!.span), 'y');
          }
        }
      },
    );

    // Mutation: pass span: SourceSpan.zero to RawHtmlInlineNode('<$tag>', ...)
    // or RawHtmlInlineNode('</$tag>', ...) in _appendInlineNode's complex
    // code/tt branch.
    test(
      'attaches exact element spans to complex code and tt raw-tag pairs',
      () {
        const String codeSource = '<div><code>a <b>x</b></code></div>\n';
        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          _github,
          githubEngine,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            codeSource,
            options: options,
          );
          final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              _unwrapSingleDiv(htmlBlock.resolvedBlocks) as ParagraphNode;
          final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
          _collectInlines(para.children, all);

          final List<RawHtmlInlineNode> rawTags = all
              .whereType<RawHtmlInlineNode>()
              .toList();
          expect(
            rawTags.map((RawHtmlInlineNode n) => n.html).toList(),
            <String>['<code>', '</code>'],
          );
          for (final RawHtmlInlineNode rawTag in rawTags) {
            expect(_slice(codeSource, rawTag.span), '<code>a <b>x</b></code>');
          }
          final StrongNode strong = all.whereType<StrongNode>().single;
          expect(_slice(codeSource, strong.span), '<b>x</b>');
          expect(_slice(codeSource, strong.children.single.span), 'x');
        }

        const String ttSource = '<div><tt>a <i>x</i></tt></div>\n';
        for (final MarkdownOptions options in <MarkdownOptions>[
          _github,
          githubEngine,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            ttSource,
            options: options,
          );
          final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              _unwrapSingleDiv(htmlBlock.resolvedBlocks) as ParagraphNode;
          final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
          _collectInlines(para.children, all);

          final List<RawHtmlInlineNode> rawTags = all
              .whereType<RawHtmlInlineNode>()
              .toList();
          expect(
            rawTags.map((RawHtmlInlineNode n) => n.html).toList(),
            <String>['<tt>', '</tt>'],
          );
          for (final RawHtmlInlineNode rawTag in rawTags) {
            expect(_slice(ttSource, rawTag.span), '<tt>a <i>x</i></tt>');
          }
          final EmphasisNode em = all.whereType<EmphasisNode>().single;
          expect(_slice(ttSource, em.span), '<i>x</i>');
          expect(_slice(ttSource, em.children.single.span), 'x');
        }

        final MarkdownDocument defaultTtDoc = _engine.parse(
          ttSource,
          options: _defaults,
        );
        final HtmlBlockNode defaultTtBlock =
            defaultTtDoc.blocks.single as HtmlBlockNode;
        final ParagraphNode defaultTtPara =
            defaultTtBlock.resolvedBlocks.single as ParagraphNode;
        final List<MarkdownInlineNode> defaultTtAll = <MarkdownInlineNode>[];
        _collectInlines(defaultTtPara.children, defaultTtAll);
        expect(defaultTtAll.whereType<RawHtmlInlineNode>(), isEmpty);
        final EmphasisNode defaultTtEm = defaultTtAll
            .whereType<EmphasisNode>()
            .single;
        expect(_slice(ttSource, defaultTtEm.span), '<i>x</i>');
        expect(_slice(ttSource, defaultTtEm.children.single.span), 'x');
      },
    );

    // Mutation: pass span: SourceSpan.zero at any _emitRawTagPair call site or
    // inside _emitRawTagPair on RawHtmlInlineNode(open/close, span: span).
    test(
      'attaches exact element spans to u, ins, small, q, samp, and var raw-tag pairs',
      () {
        const List<({String tag, bool inGithubSet})> cases =
            <({String tag, bool inGithubSet})>[
              (tag: 'u', inGithubSet: false),
              (tag: 'ins', inGithubSet: true),
              (tag: 'small', inGithubSet: false),
              (tag: 'q', inGithubSet: true),
              (tag: 'samp', inGithubSet: true),
              (tag: 'var', inGithubSet: true),
            ];

        for (final ({String tag, bool inGithubSet}) testCase in cases) {
          final String tag = testCase.tag;
          final String element = '<$tag>x</$tag>';
          final String source = '<p>a $element b</p>\n';
          final List<MarkdownOptions> presets = <MarkdownOptions>[
            _defaults,
            githubEngine,
            if (testCase.inGithubSet) _github,
          ];

          for (final MarkdownOptions options in presets) {
            final MarkdownDocument doc = _engine.parse(
              source,
              options: options,
            );
            final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
            final ParagraphNode para =
                htmlBlock.resolvedBlocks.single as ParagraphNode;
            final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
            _collectInlines(para.children, all);

            final List<RawHtmlInlineNode> rawTags = all
                .whereType<RawHtmlInlineNode>()
                .toList();
            expect(
              rawTags.map((RawHtmlInlineNode n) => n.html).toList(),
              <String>['<$tag>', '</$tag>'],
              reason: '$tag under ${options.resolveHtml}/${options.htmlTagSet}',
            );
            for (final RawHtmlInlineNode rawTag in rawTags) {
              expect(
                _slice(source, rawTag.span),
                element,
                reason:
                    '$tag ${rawTag.html} under '
                    '${options.resolveHtml}/${options.htmlTagSet}',
              );
            }
            final TextNode inner = all.whereType<TextNode>().firstWhere(
              (TextNode t) => t.text == 'x',
            );
            expect(_slice(source, inner.span), 'x');
          }
        }
      },
    );

    // Mutation: pass span: SourceSpan.zero to any formatting container
    // constructor in _appendInlineNode or _normalizeInlineRange.
    test(
      'attaches exact element and child spans to emphasis, strong, strikethrough, highlight, subscript, and superscript',
      () {
        void checkContainer<T extends MarkdownInlineNode>(
          String tag,
          List<MarkdownInlineNode> Function(T) childrenOf, {
          required bool inGithubSet,
        }) {
          final String element = '<$tag>x</$tag>';
          final String source = '<p>a $element b</p>\n';
          final List<MarkdownOptions> presets = <MarkdownOptions>[
            _defaults,
            githubEngine,
            if (inGithubSet) _github,
          ];
          for (final MarkdownOptions options in presets) {
            final MarkdownDocument doc = _engine.parse(
              source,
              options: options,
            );
            final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
            final ParagraphNode para =
                htmlBlock.resolvedBlocks.single as ParagraphNode;
            final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
            _collectInlines(para.children, all);

            final T container = all.whereType<T>().single;
            expect(
              _slice(source, container.span),
              element,
              reason: '$tag under ${options.resolveHtml}/${options.htmlTagSet}',
            );
            final TextNode child = childrenOf(container).single as TextNode;
            expect(child.text, 'x');
            expect(_slice(source, child.span), 'x');
          }
        }

        checkContainer<EmphasisNode>(
          'i',
          (EmphasisNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<EmphasisNode>(
          'em',
          (EmphasisNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<StrongNode>(
          'b',
          (StrongNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<StrongNode>(
          'strong',
          (StrongNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<StrikethroughNode>(
          's',
          (StrikethroughNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<StrikethroughNode>(
          'del',
          (StrikethroughNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<StrikethroughNode>(
          'strike',
          (StrikethroughNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<HighlightNode>(
          'mark',
          (HighlightNode n) => n.children,
          inGithubSet: false,
        );
        checkContainer<SubscriptNode>(
          'sub',
          (SubscriptNode n) => n.children,
          inGithubSet: true,
        );
        checkContainer<SuperscriptNode>(
          'sup',
          (SuperscriptNode n) => n.children,
          inGithubSet: true,
        );
      },
    );

    // Mutations: pass span: SourceSpan.zero at _buildHtmlLinkNode call sites
    // (or inside _buildHtmlLinkNode); drop the hasAnchor guard at the
    // empty-children branch of _normalizeInlineRange.
    test(
      'attaches exact spans to html links and applies the empty-link anchor keep rule',
      () {
        const String plainLinkSource =
            '<p>x <a href="https://example.com/u">label</a> y</p>\n';
        const String formattedLinkSource =
            '<p><a href="https://example.com/u"><b>bold</b></a></p>\n';
        const String emptyLinkSource =
            '<p>x <a href="https://example.com/u"></a> y</p>\n';
        const String whitespaceLinkSource =
            '<p><a href="https://example.com/u">   </a></p>\n';
        const String anchoredEmptyLinkSource =
            '<p>x <a id="k" href="https://example.com/u"></a> y</p>\n';
        const String anchoredWhitespaceLinkSource =
            '<p><a id="k" href="https://example.com/u">   </a></p>\n';

        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          _github,
          githubEngine,
        ]) {
          final MarkdownDocument plainDoc = _engine.parse(
            plainLinkSource,
            options: options,
          );
          final HtmlBlockNode plainBlock =
              plainDoc.blocks.single as HtmlBlockNode;
          final ParagraphNode plainPara =
              plainBlock.resolvedBlocks.single as ParagraphNode;
          final List<MarkdownInlineNode> plainAll = <MarkdownInlineNode>[];
          _collectInlines(plainPara.children, plainAll);
          final LinkNode plainLink = plainAll.whereType<LinkNode>().single;
          expect(
            _slice(plainLinkSource, plainLink.span),
            '<a href="https://example.com/u">label</a>',
          );
          final TextNode plainLabel = plainLink.children.single as TextNode;
          expect(plainLabel.text, 'label');
          expect(_slice(plainLinkSource, plainLabel.span), 'label');

          final MarkdownDocument fmtDoc = _engine.parse(
            formattedLinkSource,
            options: options,
          );
          final HtmlBlockNode fmtBlock = fmtDoc.blocks.single as HtmlBlockNode;
          final ParagraphNode fmtPara =
              fmtBlock.resolvedBlocks.single as ParagraphNode;
          final List<MarkdownInlineNode> fmtAll = <MarkdownInlineNode>[];
          _collectInlines(fmtPara.children, fmtAll);
          final LinkNode fmtLink = fmtAll.whereType<LinkNode>().single;
          expect(
            _slice(formattedLinkSource, fmtLink.span),
            '<a href="https://example.com/u"><b>bold</b></a>',
          );
          final StrongNode fmtStrong = fmtLink.children.single as StrongNode;
          expect(_slice(formattedLinkSource, fmtStrong.span), '<b>bold</b>');
          expect(
            _slice(formattedLinkSource, fmtStrong.children.single.span),
            'bold',
          );

          final MarkdownDocument emptyDoc = _engine.parse(
            emptyLinkSource,
            options: options,
          );
          final HtmlBlockNode emptyBlock =
              emptyDoc.blocks.single as HtmlBlockNode;
          final ParagraphNode emptyPara =
              emptyBlock.resolvedBlocks.single as ParagraphNode;
          final List<MarkdownInlineNode> emptyAll = <MarkdownInlineNode>[];
          _collectInlines(emptyPara.children, emptyAll);
          expect(emptyAll.whereType<LinkNode>(), isEmpty);
          expect(emptyAll.whereType<AnchorInlineNode>(), isEmpty);

          final MarkdownDocument wsDoc = _engine.parse(
            whitespaceLinkSource,
            options: options,
          );
          final HtmlBlockNode wsBlock = wsDoc.blocks.single as HtmlBlockNode;
          final List<MarkdownBlockNode> wsResolved = wsBlock.resolvedBlocks;
          if (options.resolveHtml) {
            final ParagraphNode wsPara = wsResolved.single as ParagraphNode;
            expect(wsPara.children, isEmpty);
          } else {
            expect(wsResolved, isEmpty);
          }

          final MarkdownDocument anchoredDoc = _engine.parse(
            anchoredEmptyLinkSource,
            options: options,
          );
          final HtmlBlockNode anchoredBlock =
              anchoredDoc.blocks.single as HtmlBlockNode;
          final ParagraphNode anchoredPara =
              anchoredBlock.resolvedBlocks.single as ParagraphNode;
          final List<MarkdownInlineNode> anchoredAll = <MarkdownInlineNode>[];
          _collectInlines(anchoredPara.children, anchoredAll);
          if (options.resolveHtml) {
            final LinkNode anchoredLink = anchoredAll
                .whereType<LinkNode>()
                .single;
            expect(anchoredLink.destination, 'https://example.com/u');
            expect(anchoredLink.children, isEmpty);
            expect(
              _slice(anchoredEmptyLinkSource, anchoredLink.span),
              '<a id="k" href="https://example.com/u"></a>',
            );
          } else {
            expect(anchoredAll.whereType<LinkNode>(), isEmpty);
            final AnchorInlineNode anchor = anchoredAll
                .whereType<AnchorInlineNode>()
                .single;
            expect(anchor.id, 'k');
            expect(
              _slice(anchoredEmptyLinkSource, anchor.span),
              '<a id="k" href="https://example.com/u"></a>',
            );
          }

          final MarkdownDocument anchoredWsDoc = _engine.parse(
            anchoredWhitespaceLinkSource,
            options: options,
          );
          final HtmlBlockNode anchoredWsBlock =
              anchoredWsDoc.blocks.single as HtmlBlockNode;
          final ParagraphNode anchoredWsPara =
              anchoredWsBlock.resolvedBlocks.single as ParagraphNode;
          final List<MarkdownInlineNode> anchoredWsAll = <MarkdownInlineNode>[];
          _collectInlines(anchoredWsPara.children, anchoredWsAll);
          if (options.resolveHtml) {
            final LinkNode anchoredWsLink = anchoredWsAll
                .whereType<LinkNode>()
                .single;
            expect(anchoredWsLink.destination, 'https://example.com/u');
            expect(anchoredWsLink.children, isEmpty);
            expect(
              _slice(anchoredWhitespaceLinkSource, anchoredWsLink.span),
              '<a id="k" href="https://example.com/u">   </a>',
            );
          } else {
            expect(anchoredWsAll.whereType<LinkNode>(), isEmpty);
            final AnchorInlineNode anchor = anchoredWsAll
                .whereType<AnchorInlineNode>()
                .single;
            expect(anchor.id, 'k');
            expect(
              _slice(anchoredWhitespaceLinkSource, anchor.span),
              '<a id="k" href="https://example.com/u">   </a>',
            );
          }
        }
      },
    );

    // Mutation: emit const InlineBreakNode() with SourceSpan.zero at any of
    // the three synthetic break sites in _appendCellInlines or the row-break
    // site in _flattenTableInlines.
    test(
      'attaches exact element spans to flattened table-cell block and nested-table InlineBreakNodes',
      () {
        const List<({String source, List<String> expectedBreaks})>
        cases = <({String source, List<String> expectedBreaks})>[
          (
            source: '<table><tr><td><p>one</p><p>two</p></td></tr></table>\n',
            expectedBreaks: <String>['<p>one</p>'],
          ),
          (
            source:
                '<table><tr><td><div>one</div><div>two</div></td></tr></table>\n',
            expectedBreaks: <String>['<div>one</div>'],
          ),
          (
            source: '<table><tr><td>lead<p>two</p></td></tr></table>\n',
            expectedBreaks: <String>['<p>two</p>'],
          ),
          (
            source: '<table><tr><td>lead<div>two</div></td></tr></table>\n',
            expectedBreaks: <String>['<div>two</div>'],
          ),
          (
            source:
                '<table><tr><td>lead<table><tr><td>r1</td></tr>'
                '<tr><td>r2</td></tr></table></td></tr></table>\n',
            expectedBreaks: <String>[
              '<table><tr><td>r1</td></tr><tr><td>r2</td></tr></table>',
              '<tr><td>r2</td></tr>',
            ],
          ),
        ];

        for (final ({String source, List<String> expectedBreaks}) c in cases) {
          for (final MarkdownOptions options in <MarkdownOptions>[
            _defaults,
            _github,
            githubEngine,
          ]) {
            final MarkdownDocument doc = _engine.parse(
              c.source,
              options: options,
            );
            final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
            final TableNode table =
                htmlBlock.resolvedBlocks.single as TableNode;
            final List<MarkdownInlineNode> all = <MarkdownInlineNode>[];
            _collectInlines(table.rows[0][0].children, all);

            final List<InlineBreakNode> breaks = all
                .whereType<InlineBreakNode>()
                .toList();
            final List<String> actualBreaks = <String>[
              for (final InlineBreakNode b in breaks) _slice(c.source, b.span),
            ];
            expect(
              actualBreaks,
              c.expectedBreaks,
              reason:
                  '${c.source.trim()} under '
                  '${options.resolveHtml}/${options.htmlTagSet}',
            );
          }
        }
      },
    );
  });

  group('HTML converter single whitespace and preserve pass', () {
    // Mutations: normalize <kbd> or <abbr> eagerly before seeing an enclosing
    // complex <code>/<tt>; read preserve state from the current list only;
    // fail to inherit preserve into own-context frames.
    test(
      'preserves whitespace inside complex code and tt across nested formatting, kbd, and abbr',
      () {
        const String nestedBold = '<div><code>a <b>x  z</b>  y</code></div>\n';
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            nestedBold,
            options: options,
          );
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              _unwrapSingleDiv(block.resolvedBlocks) as ParagraphNode;
          expect(para.children, hasLength(5));
          expect((para.children[0] as RawHtmlInlineNode).html, '<code>');
          expect((para.children[1] as TextNode).text, 'a ');
          final StrongNode strong = para.children[2] as StrongNode;
          expect((strong.children.single as TextNode).text, 'x  z');
          expect((para.children[3] as TextNode).text, '  y');
          expect((para.children[4] as RawHtmlInlineNode).html, '</code>');
          expect(doc.renderedTextOf(block).text, 'a x  z  y');
        }

        const String richCode =
            '<p><code><i>a  b</i><kbd> c  d </kbd>'
            '<abbr title="t"> e  f </abbr></code></p>\n';
        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          githubEngine,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            richCode,
            options: options,
          );
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              _unwrapSingleDiv(block.resolvedBlocks) as ParagraphNode;
          final KbdInlineNode kbd = para.children
              .whereType<KbdInlineNode>()
              .single;
          expect((kbd.children.single as TextNode).text, ' c  d ');
          final AbbrInlineNode abbr = para.children
              .whereType<AbbrInlineNode>()
              .single;
          expect((abbr.children.single as TextNode).text, ' e  f ');
          expect(doc.renderedTextOf(block).text, 'a  b c  d  e  f ');
        }

        const String richCodeSpaced =
            '<p><code><i>a  b</i> <kbd> c  d </kbd> '
            '<abbr title="t"> e  f </abbr></code></p>\n';
        final MarkdownDocument ghCodeDoc = _engine.parse(
          richCodeSpaced,
          options: _github,
        );
        final HtmlBlockNode ghCodeBlock =
            ghCodeDoc.blocks.single as HtmlBlockNode;
        final KbdInlineNode ghKbd =
            (ghCodeBlock.resolvedBlocks.single as ParagraphNode).children
                .whereType<KbdInlineNode>()
                .single;
        expect((ghKbd.children.single as TextNode).text, ' c  d ');
        expect(
          ghCodeDoc.renderedTextOf(ghCodeBlock).text,
          'a  b  c  d   e  f ',
        );

        const String ttKbd = '<p><tt><kbd> c  d </kbd></tt></p>\n';
        final MarkdownDocument ttDoc = _engine.parse(ttKbd, options: _github);
        final HtmlBlockNode ttBlock = ttDoc.blocks.single as HtmlBlockNode;
        final KbdInlineNode ttKbdNode =
            (ttBlock.resolvedBlocks.single as ParagraphNode).children
                .whereType<KbdInlineNode>()
                .single;
        expect((ttKbdNode.children.single as TextNode).text, ' c  d ');
        expect(ttDoc.renderedTextOf(ttBlock).text, ' c  d ');

        // Outside <code>, <kbd> trims its own formatting context.
        const String outsideKbd = '<p>x <kbd> c  d </kbd> y</p>\n';
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            outsideKbd,
            options: options,
          );
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          final KbdInlineNode kbd =
              (block.resolvedBlocks.single as ParagraphNode).children
                  .whereType<KbdInlineNode>()
                  .single;
          expect((kbd.children.single as TextNode).text, 'c d');
          expect(doc.renderedTextOf(block).text, 'x c d y');
        }

        const String tightKbd = '<div>x<kbd> K </kbd>y</div>\n';
        final MarkdownDocument tightDoc = _engine.parse(
          tightKbd,
          options: _github,
        );
        expect(tightDoc.renderedTextOf(tightDoc.blocks.single).text, 'xKy');

        const String codeTightKbd =
            '<div><code>x<kbd> K </kbd>y</code></div>\n';
        final MarkdownDocument codeTightDoc = _engine.parse(
          codeTightKbd,
          options: _github,
        );
        expect(
          codeTightDoc.renderedTextOf(codeTightDoc.blocks.single).text,
          'x K y',
        );
      },
    );

    // Mutation: trim each inline container on its own rather than threading
    // DrawnInline across shared containers.
    test(
      'matches DrawnInline across shared containers, breaks, and quotes',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          expect(
            _engine
                .parse('<p><b>a </b><i> b</i></p>\n', options: options)
                .toPlainText(style: MarkdownTextStyle.rendered),
            'a b',
          );
          expect(
            _engine
                .parse('<p>a <sub>1 </sub> b</p>\n', options: options)
                .toPlainText(style: MarkdownTextStyle.rendered),
            'a 1 b',
          );
          expect(
            _engine
                .parse('<p>a <sub>1 </sub><br>b</p>\n', options: options)
                .toPlainText(style: MarkdownTextStyle.rendered),
            'a 1\nb',
          );
          // <q> draws its quote marks as non-space content, matching Markdown.
          final String htmlQuote = _engine
              .parse('<p><q> a </q></p>\n', options: options)
              .toPlainText(style: MarkdownTextStyle.rendered);
          final String mdQuote = _engine
              .parse('<q> a </q>\n', options: options)
              .toPlainText(style: MarkdownTextStyle.rendered);
          expect(htmlQuote, '“ a ”');
          expect(htmlQuote, mdQuote);

          // Empty <q></q> stays mounted and draws its quote marks.
          expect(
            _engine
                .parse('<p><q></q></p>\n', options: options)
                .toPlainText(style: MarkdownTextStyle.rendered),
            '“”',
          );

          // Empty raw formatting pairs are dropped; under resolveHtml the
          // enclosing explicit `<p>` remains as an empty paragraph.
          for (final String emptyTag in const <String>[
            '<p><u>   </u></p>\n',
            '<p><ins>   </ins></p>\n',
          ]) {
            final MarkdownDocument emptyDoc = _engine.parse(
              emptyTag,
              options: options,
            );
            final List<MarkdownBlockNode> emptyResolved =
                (emptyDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
            if (options.resolveHtml) {
              final ParagraphNode emptyPara =
                  emptyResolved.single as ParagraphNode;
              expect(emptyPara.children, isEmpty);
            } else {
              expect(emptyResolved, isEmpty);
            }
          }
        }

        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          githubEngine,
        ]) {
          expect(
            _engine
                .parse(
                  '<p>a <abbr title="H">H </abbr> b</p>\n',
                  options: options,
                )
                .toPlainText(style: MarkdownTextStyle.rendered),
            'a H b',
          );
        }
      },
    );

    // Mutation: stop trailing-space trimming at AnchorInlineNode.
    test(
      'collapses across transparent comments and trims around edge anchors while keeping their spans',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          expect(
            _engine
                .parse('<p>a   <!-- c -->   b</p>\n', options: options)
                .toPlainText(style: MarkdownTextStyle.rendered),
            'a b',
          );

          const String anchorSource =
              '<p>   <a id="x"></a>   hello   <a id="y"></a>   </p>\n';
          final MarkdownDocument doc = _engine.parse(
            anchorSource,
            options: options,
          );
          final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
          expect(doc.renderedTextOf(block).text, 'hello');

          final ParagraphNode para =
              block.resolvedBlocks.single as ParagraphNode;
          expect(para.children, hasLength(3));
          final AnchorInlineNode firstAnchor =
              para.children[0] as AnchorInlineNode;
          final TextNode text = para.children[1] as TextNode;
          final AnchorInlineNode secondAnchor =
              para.children[2] as AnchorInlineNode;

          expect(firstAnchor.id, 'x');
          expect(_slice(anchorSource, firstAnchor.span), '<a id="x"></a>');
          expect(text.text, 'hello');
          expect(_slice(anchorSource, text.span), 'hello');
          expect(secondAnchor.id, 'y');
          expect(_slice(anchorSource, secondAnchor.span), '<a id="y"></a>');
        }
      },
    );

    // Mutation: collapse with isHtmlAsciiWhitespace (includes U+000C) rather
    // than isCollapsibleInlineWhitespace.
    test(
      'preserves form feed and NBSP while collapsing space, tab, LF, and CR',
      () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          _defaults,
          _github,
        ]) {
          final MarkdownDocument ffDoc = _engine.parse(
            '<p>a\fb</p>\n',
            options: options,
          );
          final HtmlBlockNode ffBlock = ffDoc.blocks.single as HtmlBlockNode;
          expect(
            ((ffBlock.resolvedBlocks.single as ParagraphNode).children.single
                    as TextNode)
                .text,
            'a\fb',
          );
          expect(ffDoc.renderedTextOf(ffBlock).text, 'a\fb');

          final MarkdownDocument ffSpaced = _engine.parse(
            '<p>a \f b</p>\n',
            options: options,
          );
          expect(
            ffSpaced.renderedTextOf(ffSpaced.blocks.single).text,
            'a \f b',
          );

          final MarkdownDocument nbspDoc = _engine.parse(
            '<p>a\u00A0\u00A0b</p>\n',
            options: options,
          );
          expect(
            nbspDoc.renderedTextOf(nbspDoc.blocks.single).text,
            'a\u00A0\u00A0b',
          );

          final MarkdownDocument collapsible = _engine.parse(
            '<p>a\t\n&#13;b</p>\n',
            options: options,
          );
          expect(
            collapsible.renderedTextOf(collapsible.blocks.single).text,
            'a b',
          );
        }
      },
    );

    // Mutations: rescan from index i + 1 without DrawnInline's disjoint
    // lookahead horizon; normalize per element rather than once per block.
    test(
      'normalizes HTML inline lists in linear time across lookahead and nesting depth',
      () {
        ({int trimSteps, int drawnSteps}) measureSteps(
          String source,
          MarkdownOptions options,
        ) {
          debugResetHtmlInlineTrimSteps();
          final int drawnBefore = debugDrawnInlineSteps;
          final MarkdownDocument doc = _engine.parse(source, options: options);
          if (!options.resolveHtml) {
            (doc.blocks.single as HtmlBlockNode).resolvedBlocks;
          }
          return (
            trimSteps: debugHtmlInlineTrimSteps,
            drawnSteps: debugDrawnInlineSteps - drawnBefore,
          );
        }

        // Lookahead horizon across repeated whitespace spans and empty tags.
        final ({int trimSteps, int drawnSteps}) span64 = measureSteps(
          '<p>a ${'<span> </span>' * 64}<br>${'<i></i>' * 64}b</p>\n',
          _github,
        );
        final ({int trimSteps, int drawnSteps}) span512 = measureSteps(
          '<p>a ${'<span> </span>' * 512}<br>${'<i></i>' * 512}b</p>\n',
          _github,
        );
        expect(span64.trimSteps, greaterThan(0));
        expect(span512.trimSteps, lessThanOrEqualTo(12 * span64.trimSteps));
        expect(span64.drawnSteps, greaterThan(0));
        expect(span512.drawnSteps, lessThanOrEqualTo(12 * span64.drawnSteps));

        // Lookahead horizon across repeated trailing anchors.
        final ({int trimSteps, int drawnSteps}) anchor64 = measureSteps(
          '<p>text ${'<a id="x"></a>' * 64}</p>\n',
          _github,
        );
        final ({int trimSteps, int drawnSteps}) anchor512 = measureSteps(
          '<p>text ${'<a id="x"></a>' * 512}</p>\n',
          _github,
        );
        expect(anchor64.trimSteps, greaterThan(0));
        expect(anchor512.trimSteps, lessThanOrEqualTo(12 * anchor64.trimSteps));
        expect(anchor64.drawnSteps, greaterThan(0));
        expect(
          anchor512.drawnSteps,
          lessThanOrEqualTo(12 * anchor64.drawnSteps),
        );

        // Nested <abbr> depth with and without enclosing <code>.
        const MarkdownOptions deepDefaults = MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBlockDepth: 64),
        );
        for (final MarkdownOptions options in <MarkdownOptions>[
          deepDefaults,
          githubEngine,
        ]) {
          for (final bool wrapCode in const <bool>[false, true]) {
            String nestedAbbr(int n) {
              final String inner =
                  '${'<abbr title="t">' * n}a  b${'</abbr>' * n}';
              return wrapCode
                  ? '<div><code>$inner</code></div>\n'
                  : '<div>$inner</div>\n';
            }

            final ({int trimSteps, int drawnSteps}) steps15 = measureSteps(
              nestedAbbr(15),
              options,
            );
            final ({int trimSteps, int drawnSteps}) steps30 = measureSteps(
              nestedAbbr(30),
              options,
            );
            expect(steps15.trimSteps, greaterThan(0));
            expect(
              steps30.trimSteps,
              lessThanOrEqualTo((steps15.trimSteps * 2.2).ceil()),
            );
            expect(steps15.drawnSteps, greaterThan(0));
            expect(
              steps30.drawnSteps,
              lessThanOrEqualTo((steps15.drawnSteps * 2.2).ceil()),
            );
          }
        }
      },
    );

    // Mutations: allocate an output list for every sibling list; rebuild a
    // container whose children came back unchanged; create a walker per
    // inline list; look every text up in the written-text map once it is
    // allocated, empty or not.
    test(
      'copies an inline list only once a node of it changes, with one walker per converter and no written-text lookup while the map is empty',
      () {
        ({int copies, int walkers, int lookups, String text}) counts(
          String source,
          MarkdownOptions options,
        ) {
          debugResetHtmlInlinePassCounts();
          final MarkdownDocument doc = _engine.parse(source, options: options);
          for (final MarkdownBlockNode block in doc.blocks) {
            if (block is HtmlBlockNode) {
              block.resolvedBlocks;
            }
          }
          final ({int copies, int walkers, int lookups}) seen = (
            copies: debugHtmlInlineListCopies,
            walkers: debugHtmlInlineWalkers,
            lookups: debugHtmlInlineDecodeLookups,
          );
          final StringBuffer text = StringBuffer();
          for (final MarkdownBlockNode block in doc.blocks) {
            text.write(doc.renderedTextOf(block).text);
          }
          return (
            copies: seen.copies,
            walkers: seen.walkers,
            lookups: seen.lookups,
            text: text.toString(),
          );
        }

        for (final MarkdownOptions options in <MarkdownOptions>[
          _defaults,
          _github,
          githubEngine,
        ]) {
          final ({int copies, int walkers, int lookups, String text}) clean =
              counts(
                '<p><b>bold</b> and <i>it</i> <code>c</code></p>\n',
                options,
              );
          expect(clean.copies, 0, reason: '$options');
          expect(clean.text, contains('bold and it c'));

          // The run of spaces in <b> changes its list, so the paragraph's
          // list takes the rebuilt <b>; the clean <i> list stays as built.
          final ({int copies, int walkers, int lookups, String text}) changed =
              counts('<p><b>a  b</b> and <i>it</i></p>\n', options);
          expect(changed.copies, 2, reason: '$options');
          expect(changed.text, contains('a b and it'));

          final ({int copies, int walkers, int lookups, String text}) three =
              counts(
                '<div>\n<p>a  b</p>\n<p>c</p>\n<p>d <b>e</b></p>\n</div>\n',
                options,
              );
          expect(three.walkers, 1, reason: '$options');
          expect(three.text, contains('a b'));

          final int withReference = counts(
            '<div>\n<p>a &amp;  b</p>\n</div>\n',
            options,
          ).lookups;
          expect(withReference, greaterThan(0), reason: '$options');
          final ({int copies, int walkers, int lookups, String text})
          after = counts(
            '<div>\n<p>a &amp;  b</p>\n<p>c</p>\n<p>d <b>e</b></p>\n</div>\n',
            options,
          );
          expect(after.lookups, withReference, reason: '$options');
          expect(after.text, contains('a & b'));
          expect(
            counts(
              '<div>\n<p>c</p>\n<p>d <b>e</b></p>\n</div>\n',
              options,
            ).lookups,
            0,
            reason: '$options',
          );
        }
      },
    );
  });
}
