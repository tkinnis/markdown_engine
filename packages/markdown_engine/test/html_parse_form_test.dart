import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        AlignedBlockScope,
        createAnonymousParagraphNode,
        createFrozenAlignedBlockNode;
import 'package:markdown_engine/src/block_direction.dart' show HtmlDirection;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        debugHtmlElementModelFacts,
        resolveHtmlTree;
import 'package:markdown_engine/src/html_parse_form.dart';
import 'package:test/test.dart';

import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _gfm = MarkdownOptions.gfm();
const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _githubComment = MarkdownOptions.githubComment();

String? _firstHtmlTag(String html) {
  final RegExpMatch? m = RegExp(
    r'^\s*<([a-zA-Z][a-zA-Z0-9-]*)',
  ).firstMatch(html);
  return m?.group(1)?.toLowerCase();
}

String _serializeTreeNodes(HtmlTree tree, List<HtmlNode> nodes) {
  final StringBuffer out = StringBuffer();
  void writeNode(HtmlNode node) {
    switch (node) {
      case HtmlText():
        out.write(node.text);
      case HtmlElement():
        final String tag = tree.names.nameOf(node.tagId);
        out
          ..write('<')
          ..write(tag);
        for (final HtmlAttribute attr in node.attrs) {
          out
            ..write(' ')
            ..write(attr.name);
          if (attr.hasValue) {
            out
              ..write('="')
              ..write(attr.value)
              ..write('"');
          }
        }
        out.write('>');
        for (final HtmlNode child in node.children) {
          writeNode(child);
        }
        if (tag != 'br' && tag != 'hr' && tag != 'img' && tag != 'input') {
          out
            ..write('</')
            ..write(tag)
            ..write('>');
        }
      default:
        break;
    }
  }

  for (final HtmlNode node in nodes) {
    writeNode(node);
  }
  return out.toString();
}

void main() {
  group('markdownElementTags and outer element lookup', () {
    // Mutation: return post-filter wrappers (for example `div` for headings,
    // alerts, or display math) from `markdownBlockElementTagOf` or emit them
    // from `HtmlParseFormEmitter` (outer tag mismatches fail).
    test(
      'matches the outer element of every Markdown block kind in cmark-gfm and parse form',
      () {
        final String gfmSource = <String>[
          '# H1',
          '## H2',
          '### H3',
          '#### H4',
          '##### H5',
          '###### H6',
          'Setext H1\n===',
          'Setext H2\n---',
          'A paragraph with footnote[^1].',
          '- tight ul 1\n- tight ul 2',
          '* loose ul 1\n\n* loose ul 2',
          '1. tight ol 1\n2. tight ol 2',
          '1) loose ol 1\n\n2) loose ol 2',
          '```dart\nfinal x = 1;\n```',
          '    indented code',
          '> quoted text',
          '| A | B |\n| - | - |\n| 1 | 2 |',
          '---',
          '[^1]: footnote body',
        ].join('\n\n');

        final MarkdownDocument gfmDoc = _engine.parse(gfmSource, options: _gfm);
        const HtmlRenderer gfmRenderer = HtmlRenderer(options: _gfm);
        const HtmlParseFormEmitter gfmEmitter = HtmlParseFormEmitter(
          options: _gfm,
        );

        final List<MarkdownBlockNode> gfmBlocks = gfmDoc.blocks;
        expect(gfmBlocks.whereType<HeadingNode>(), hasLength(8));
        expect(gfmBlocks.whereType<ParagraphNode>(), hasLength(1));
        expect(gfmBlocks.whereType<ListNode>(), hasLength(4));
        expect(gfmBlocks.whereType<CodeBlockNode>(), hasLength(2));
        expect(gfmBlocks.whereType<BlockQuoteNode>(), hasLength(1));
        expect(gfmBlocks.whereType<TableNode>(), hasLength(1));
        expect(gfmBlocks.whereType<ThematicBreakNode>(), hasLength(1));
        expect(gfmBlocks.whereType<FootnoteSectionNode>(), hasLength(1));

        for (final MarkdownBlockNode block in gfmBlocks) {
          final String? tag = markdownBlockElementTagOf(block);
          expect(tag, isNotNull, reason: block.runtimeType.toString());
          expect(
            markdownElementTags,
            contains(tag),
            reason: 'missing $tag from markdownElementTags',
          );
          final String gfmHtml = gfmRenderer.render(<MarkdownBlockNode>[block]);
          expect(
            _firstHtmlTag(gfmHtml),
            tag,
            reason: 'gfm export outer tag for ${block.runtimeType}',
          );
          final String parseForm = gfmEmitter.emitBlock(block);
          expect(
            _firstHtmlTag(parseForm),
            tag,
            reason: 'parse-form outer tag for ${block.runtimeType}',
          );
        }

        // Tight vs loose list item paragraphs (including emitBlock forwarding).
        final ListNode tightUl = gfmBlocks.whereType<ListNode>().first;
        final ParagraphNode tightPara =
            tightUl.items.first.children.single as ParagraphNode;
        expect(
          markdownBlockElementTagOf(tightPara, tightItemParagraph: true),
          isNull,
        );
        expect(
          markdownBlockElementTagOf(tightPara, tightItemParagraph: false),
          'p',
        );
        expect(
          gfmEmitter.emitBlock(tightPara, tightItemParagraph: true),
          'tight ul 1\n',
        );
        expect(
          gfmEmitter.emitBlock(
            tightPara,
            includeTrailingNewline: false,
            tightItemParagraph: true,
          ),
          'tight ul 1',
        );
        expect(gfmEmitter.emitBlock(tightPara), '<p>tight ul 1</p>\n');
        final String tightUlHtml = gfmEmitter.emitBlock(tightUl);
        expect(tightUlHtml, contains('<li>tight ul 1</li>'));
        expect(tightUlHtml, isNot(contains('<p>tight ul 1</p>')));

        final ListNode looseUl = gfmBlocks.whereType<ListNode>().elementAt(1);
        final String looseUlHtml = gfmEmitter.emitBlock(looseUl);
        expect(looseUlHtml, contains('<li>\n<p>loose ul 1</p>\n</li>'));

        // Footnote definition outer tag is `li`.
        final FootnoteSectionNode fnSection = gfmBlocks
            .whereType<FootnoteSectionNode>()
            .single;
        final FootnoteDefinitionNode fnDef = fnSection.definitions.single;
        expect(markdownBlockElementTagOf(fnDef), 'li');
        expect(_firstHtmlTag(gfmEmitter.emitBlock(fnDef)), 'li');

        // Alerts and display math (enabled under GitHub presets, not strict GFM).
        final MarkdownDocument githubDoc = _engine.parse(
          '> [!NOTE]\n> Alert body\n\n\$\$\nx\n\$\$\n',
          options: _github,
        );
        final AlertNode alert = githubDoc.blocks.whereType<AlertNode>().single;
        final MathBlockNode math = githubDoc.blocks
            .whereType<MathBlockNode>()
            .single;
        const HtmlParseFormEmitter githubEmitter = HtmlParseFormEmitter(
          options: _github,
        );
        expect(markdownBlockElementTagOf(alert), 'blockquote');
        expect(_firstHtmlTag(githubEmitter.emitBlock(alert)), 'blockquote');
        expect(markdownBlockElementTagOf(math), 'p');
        final String mathParseForm = githubEmitter.emitBlock(math);
        expect(_firstHtmlTag(mathParseForm), 'p');
        expect(
          mathParseForm,
          '<p><math-renderer class="js-display-math">\$\$\nx\n\$\$</math-renderer></p>\n',
        );

        // Extension and null-tag block kinds.
        final MarkdownDocument extDoc = _engine.parse(
          '---\ntitle: Test\n---\n\n'
          'Term\n: Def\n\n'
          '<details>\n<summary>S</summary>\n\nBody\n\n</details>\n\n'
          '<figure>\n\n![a](i.png)\n\n<figcaption>C</figcaption>\n</figure>\n\n'
          '<div align="center">\n\nAligned\n\n</div>\n\n'
          '<div>raw</div>\n',
          options: const MarkdownOptions(),
        );
        expect(
          markdownBlockElementTagOf(
            extDoc.blocks.whereType<FrontmatterNode>().single,
          ),
          isNull,
        );
        expect(
          githubEmitter.emitBlock(
            extDoc.blocks.whereType<FrontmatterNode>().single,
          ),
          '',
        );
        expect(
          markdownBlockElementTagOf(
            extDoc.blocks.whereType<DefinitionListNode>().single,
          ),
          'dl',
        );
        expect(
          markdownBlockElementTagOf(
            extDoc.blocks.whereType<DetailsBlockNode>().single,
          ),
          'details',
        );
        expect(
          markdownBlockElementTagOf(
            extDoc.blocks.whereType<FigureBlockNode>().single,
          ),
          'figure',
        );
        expect(
          markdownBlockElementTagOf(
            extDoc.blocks.whereType<AlignedBlockNode>().single,
          ),
          'div',
        );
        final AlignedBlockNode centerBlock = createFrozenAlignedBlockNode(
          blockId: 'c0',
          alignment: TableAlignment.center,
          children: const <MarkdownBlockNode>[],
          anchorId: null,
          isCenterTag: true,
          hasExplicitAlign: false,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        expect(markdownBlockElementTagOf(centerBlock), 'center');
        expect(
          markdownBlockElementTagOf(
            extDoc.blocks.whereType<HtmlBlockNode>().single,
          ),
          isNull,
        );
        final ParagraphNode anonPara = createAnonymousParagraphNode(
          blockId: 'anon',
          children: const <MarkdownInlineNode>[TextNode('bare')],
          span: SourceSpan.zero,
        );
        expect(markdownBlockElementTagOf(anonPara), isNull);
        expect(githubEmitter.emitBlock(anonPara), 'bare\n');

        // Exact set equality for `markdownElementTags`.
        // Mutation: remove `'li'` from `markdownElementTags` (fails exact set
        // equality).
        expect(markdownElementTags, const <String>{
          'h1',
          'h2',
          'h3',
          'h4',
          'h5',
          'h6',
          'p',
          'pre',
          'blockquote',
          'ol',
          'ul',
          'li',
          'table',
          'hr',
          'details',
          'figure',
          'center',
          'div',
          'dl',
          'section',
          'br',
          'code',
          'em',
          'strong',
          'del',
          'mark',
          'sub',
          'sup',
          'a',
          'img',
          'math-renderer',
          'kbd',
          'abbr',
          'picture',
        });

        // `markdownFormattingInlineTags` equals the intersection of
        // `markdownElementTags` with HTML5's formatting category, minus `a`.
        final Set<String> expectedFormatting = markdownElementTags.intersection(
          debugHtmlElementModelFacts()['formatting']!,
        );
        expectedFormatting.remove('a');
        expect(markdownFormattingInlineTags, expectedFormatting);

        // Every arm of `markdownInlineElementTagOf` checked against the real
        // `.gfm()` export outer tag (and parse-form outer tag for inline math).
        String renderInlineGfm(
          MarkdownInlineNode node, {
          bool softBreakAsHardBreak = false,
        }) {
          final HtmlRenderer renderer = HtmlRenderer(
            options: softBreakAsHardBreak
                ? _gfm.copyWith(softBreakAsHardBreak: true)
                : _gfm,
          );
          final ParagraphNode bare = createAnonymousParagraphNode(
            blockId: 'inl-check',
            children: <MarkdownInlineNode>[node],
            span: SourceSpan.zero,
          );
          return renderer.render(<MarkdownBlockNode>[bare]);
        }

        const List<MarkdownInlineNode> gfmInlines = <MarkdownInlineNode>[
          HardBreakNode(),
          InlineBreakNode(),
          CodeSpanNode('x'),
          EmphasisNode(children: <MarkdownInlineNode>[TextNode('e')]),
          StrongNode(children: <MarkdownInlineNode>[TextNode('s')]),
          StrikethroughNode(children: <MarkdownInlineNode>[TextNode('d')]),
          HighlightNode(children: <MarkdownInlineNode>[TextNode('h')]),
          SubscriptNode(children: <MarkdownInlineNode>[TextNode('b')]),
          SuperscriptNode(children: <MarkdownInlineNode>[TextNode('p')]),
          LinkNode(
            destination: 'https://example.com',
            children: <MarkdownInlineNode>[TextNode('l')],
          ),
          ImageNode(destination: 'i.png', alt: 'a'),
          FootnoteRefNode(label: '1', index: 1),
          KbdInlineNode(children: <MarkdownInlineNode>[TextNode('k')]),
          AbbrInlineNode(
            title: 'HyperText',
            children: <MarkdownInlineNode>[TextNode('HTML')],
          ),
          AnchorInlineNode('sec'),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'p',
          ),
        ];
        const List<String> expectedGfmInlineTags = <String>[
          'br',
          'br',
          'code',
          'em',
          'strong',
          'del',
          'mark',
          'sub',
          'sup',
          'a',
          'img',
          'sup',
          'kbd',
          'abbr',
          'a',
          'picture',
        ];
        expect(gfmInlines.length, expectedGfmInlineTags.length);
        for (int i = 0; i < gfmInlines.length; i++) {
          final MarkdownInlineNode inline = gfmInlines[i];
          final String? tag = markdownInlineElementTagOf(inline);
          expect(
            tag,
            expectedGfmInlineTags[i],
            reason: inline.runtimeType.toString(),
          );
          expect(
            markdownElementTags,
            contains(tag),
            reason: 'missing $tag from markdownElementTags',
          );
          expect(
            _firstHtmlTag(renderInlineGfm(inline)),
            tag,
            reason: 'gfm export outer tag for ${inline.runtimeType}',
          );
          expect(
            _firstHtmlTag(gfmEmitter.emitInlines(<MarkdownInlineNode>[inline])),
            tag,
            reason: 'parse-form outer tag for ${inline.runtimeType}',
          );
        }

        // Inline math emits `<math-renderer>` in parse form.
        const MathInlineNode mathInline = MathInlineNode('x');
        expect(markdownInlineElementTagOf(mathInline), 'math-renderer');
        expect(markdownElementTags, contains('math-renderer'));
        expect(
          _firstHtmlTag(
            gfmEmitter.emitInlines(const <MarkdownInlineNode>[mathInline]),
          ),
          'math-renderer',
        );

        // Null-tag and soft-break inline arms.
        const TextNode plainText = TextNode('plain');
        expect(markdownInlineElementTagOf(plainText), isNull);
        expect(_firstHtmlTag(renderInlineGfm(plainText)), isNull);

        const SoftBreakNode softBreak = SoftBreakNode();
        expect(markdownInlineElementTagOf(softBreak), isNull);
        expect(_firstHtmlTag(renderInlineGfm(softBreak)), isNull);
        expect(
          markdownInlineElementTagOf(softBreak, softBreakAsHardBreak: true),
          'br',
        );
        expect(
          _firstHtmlTag(renderInlineGfm(softBreak, softBreakAsHardBreak: true)),
          'br',
        );

        const RawHtmlInlineNode rawInline = RawHtmlInlineNode('<span>');
        expect(markdownInlineElementTagOf(rawInline), isNull);
      },
    );
  });

  group('the HTML writer spells the lookups\' tags', () {
    // The writer writes each tag below as one literal; these cases hold every
    // literal, opening and closing, equal to the tag the lookups name.
    // Mutation: write `'<marx>'` for a HighlightNode in either writer arm,
    // `'</h3>\n'` at the fourth heading level, `'<ul>\n'` for an ordered
    // list, or swap two entries of a cell tag list (each case fails).
    String? openTag(String html) =>
        RegExp(r'^<([a-z][a-z0-9-]*)[ >]').firstMatch(html)?.group(1);
    String? closeTag(String html) =>
        RegExp(r'</([a-z][a-z0-9-]*)>\n?$').firstMatch(html)?.group(1);

    void expectOuterTag(String html, String? tag, String reason) {
      expect(tag, isNotNull, reason: reason);
      expect(openTag(html), tag, reason: 'opening tag of $reason in $html');
      expect(closeTag(html), tag, reason: 'closing tag of $reason in $html');
    }

    test('in every inline arm that knows its node kind', () {
      const List<MarkdownInlineNode> inlines = <MarkdownInlineNode>[
        HighlightNode(children: <MarkdownInlineNode>[TextNode('h')]),
        SubscriptNode(children: <MarkdownInlineNode>[TextNode('b')]),
        SuperscriptNode(children: <MarkdownInlineNode>[TextNode('p')]),
        KbdInlineNode(children: <MarkdownInlineNode>[TextNode('k')]),
        AbbrInlineNode(
          title: 'HyperText',
          children: <MarkdownInlineNode>[TextNode('HTML')],
        ),
        PictureInlineNode(lightSource: 'l.png', darkSource: 'd.png', alt: 'p'),
      ];
      for (final MarkdownInlineNode inline in inlines) {
        final String html = const HtmlRenderer().render(<MarkdownBlockNode>[
          createAnonymousParagraphNode(
            blockId: 'inline',
            children: <MarkdownInlineNode>[inline],
            span: SourceSpan.zero,
          ),
        ]);
        expectOuterTag(
          html,
          markdownInlineElementTagOf(inline),
          inline.runtimeType.toString(),
        );
      }

      // A paragraph holding raw HTML is written from its paired tree, whose
      // Markdown containers the open-block arm writes.
      const MarkdownOptions resolving = MarkdownOptions(resolveHtml: true);
      final MarkdownDocument paired = _engine.parse(
        '<span>s</span> ==m==',
        options: resolving,
      );
      final HighlightNode highlight = (paired.blocks.single as ParagraphNode)
          .children
          .whereType<HighlightNode>()
          .single;
      final String pairedHtml = paired.toHtml();
      expect(
        pairedHtml,
        '<p><span>s</span> <mark>m</mark></p>\n',
        reason: 'the paired tree writes the highlight',
      );
      final String markTag = markdownInlineElementTagOf(highlight)!;
      expect(pairedHtml, contains('<$markTag>m</$markTag>'));
    });

    test('in every block arm that knows its node kind', () {
      for (int level = 1; level <= 6; level++) {
        final MarkdownDocument doc = _engine.parse(
          '${'#' * level} Title {#t}',
          options: const MarkdownOptions(explicitHeadingIds: true),
        );
        final HeadingNode heading = doc.blocks.single as HeadingNode;
        final String tag = markdownBlockElementTagOf(heading)!;
        expect(tag, markdownHeadingTagOf(level));
        final String withId = doc.toHtml();
        expect(withId, '<$tag id="t">Title</$tag>\n');
        final String bare = doc.toHtml(
          render: const MarkdownHtmlRenderOptions(
            headingIds: MarkdownHtmlHeadingIds.none,
          ),
        );
        expect(bare, '<$tag>Title</$tag>\n');
      }

      final MarkdownDocument extDoc = _engine.parse(
        '- u\n\n'
        '1. o\n\n'
        'Term\n: Def\n\n'
        '<details>\n<summary>S</summary>\n\nBody\n\n</details>\n\n'
        '<figure>\n\n![a](i.png)\n\n<figcaption>C</figcaption>\n</figure>\n\n'
        'Ref[^1].\n\n'
        '[^1]: Note\n',
        options: const MarkdownOptions(),
      );
      final List<Type> kinds = <Type>[];
      for (final MarkdownBlockNode block in extDoc.blocks) {
        if (block is ParagraphNode) {
          continue;
        }
        kinds.add(block.runtimeType);
        expectOuterTag(
          const HtmlRenderer().render(<MarkdownBlockNode>[block]),
          markdownBlockElementTagOf(block),
          block.runtimeType.toString(),
        );
      }
      expect(
        kinds.map((Type t) => t.toString()).toSet(),
        containsAll(<String>[
          'ListNode',
          'DefinitionListNode',
          'DetailsBlockNode',
          'FigureBlockNode',
          'FootnoteSectionNode',
        ]),
      );
      final List<ListNode> lists = extDoc.blocks.whereType<ListNode>().toList();
      expect(lists.map((ListNode l) => l.ordered), <bool>[false, true]);
    });

    test('in each table cell with each alignment', () {
      final MarkdownDocument doc = _engine.parse(
        '| a | b | c | d |\n| - | :- | :-: | -: |\n| 1 | 2 | 3 | 4 |\n',
        options: _gfm,
      );
      final TableNode table = doc.blocks.single as TableNode;
      final String html = doc.toHtml();
      for (final (String cellTag, List<TableCellNode> cells)
          in <(String, List<TableCellNode>)>[
            ('th', table.headers),
            ('td', table.rows.single),
          ]) {
        expect(cells.map((TableCellNode c) => c.alignment), <TableAlignment>[
          TableAlignment.none,
          TableAlignment.left,
          TableAlignment.center,
          TableAlignment.right,
        ]);
        final StringBuffer expected = StringBuffer();
        for (final TableCellNode cell in cells) {
          expected.write('<$cellTag');
          writeTableAlignmentAttr(expected, cell.alignment);
          expected.write('>');
        }
        final Iterable<String> written = RegExp(
          '<$cellTag(?: [^>]*)?>',
        ).allMatches(html).map((RegExpMatch m) => m.group(0)!);
        expect(written.join(), expected.toString(), reason: cellTag);
      }
    });
  });

  group('HtmlParseFormEmitter display math and unclosed paragraphs', () {
    // Mutation: emit `<div class="math math-display">` or bare
    // `<math-renderer>` without `<p>` for `MathBlockNode` (the unclosed
    // `<p align="center">` either absorbs the `<math-renderer>` or is followed
    // by a `<div>` instead of a `<p>`).
    test(
      'blank-line display math closes unclosed <p align=center> while tight block keeps it inside',
      () {
        for (final MarkdownOptions opts in <MarkdownOptions>[
          _github,
          _githubComment,
        ]) {
          final MarkdownDocument splitDoc = _engine.parse(
            '<p align=center>\n\n\$\$x\$\$\n',
            options: opts,
          );
          expect(splitDoc.blocks, hasLength(2));
          expect(splitDoc.blocks[0], isA<HtmlBlockNode>());
          expect(splitDoc.blocks[1], isA<MathBlockNode>());

          final HtmlParseFormEmitter emitter = HtmlParseFormEmitter(
            options: opts,
          );
          final String parseForm = emitter.emitBlocks(splitDoc.blocks);

          // Pre-sanitize HTML5 tree: `<p align="center">` closes when the
          // math block's `<p>` opens, keeping `<math-renderer>` in its own `<p>`.
          final HtmlTree built = buildHtmlTree(
            parseForm,
            profile: HtmlTokenProfile.html5,
            gfmTagFilter: opts.gfmTagFilter,
            facts: HtmlBuilderFacts.github,
            budgets: opts.budgets,
            surface: opts.githubSurface,
          );
          final List<HtmlElement> builtElements = built.root.children
              .whereType<HtmlElement>()
              .toList();
          expect(builtElements, hasLength(2));
          expect(built.names.nameOf(builtElements[0].tagId), 'p');
          expect(builtElements[0].attr('align'), 'center');
          expect(builtElements[0].children.whereType<HtmlElement>(), isEmpty);

          expect(built.names.nameOf(builtElements[1].tagId), 'p');
          expect(builtElements[1].attrs, isEmpty);
          final HtmlElement mathElem =
              builtElements[1].children.single as HtmlElement;
          expect(built.names.nameOf(mathElem.tagId), 'math-renderer');
          expect(mathElem.attr('class'), 'js-display-math');
          expect((mathElem.children.single as HtmlText).text, '\$\$\nx\n\$\$');

          // Post-sanitize HTML5 tree (`resolveHtmlTree`): still two separate
          // `<p>` elements with the aligned `<p>` closed before the formula.
          final HtmlTree resolved = resolveHtmlTree(parseForm, opts);
          final List<HtmlElement> resolvedElements = resolved.root.children
              .whereType<HtmlElement>()
              .toList();
          expect(resolvedElements, hasLength(2));
          expect(resolved.names.nameOf(resolvedElements[0].tagId), 'p');
          expect(resolvedElements[0].attr('align'), 'center');
          expect(
            resolvedElements[0].children
                .whereType<HtmlText>()
                .map((HtmlText t) => t.text)
                .join()
                .trim(),
            isEmpty,
          );
          expect(resolved.names.nameOf(resolvedElements[1].tagId), 'p');
          expect(resolvedElements[1].attrs, isEmpty);
          expect(
            resolvedElements[1].children
                .whereType<HtmlText>()
                .map((HtmlText t) => t.text)
                .join(),
            '\$\$\nx\n\$\$',
          );

          // Tight form without blank line: single Type-6 HTML block keeps
          // `$$x$$` inside `<p align="center">`.
          final MarkdownDocument tightDoc = _engine.parse(
            '<p align=center>\n\$\$x\$\$\n',
            options: opts,
          );
          expect(tightDoc.blocks, hasLength(1));
          expect(tightDoc.blocks.single, isA<HtmlBlockNode>());
          final HtmlTree tightResolved = resolveHtmlTree(
            emitter.emitBlocks(tightDoc.blocks),
            opts,
          );
          final List<HtmlElement> tightElements = tightResolved.root.children
              .whereType<HtmlElement>()
              .toList();
          expect(tightElements, hasLength(1));
          expect(tightResolved.names.nameOf(tightElements.single.tagId), 'p');
          expect(tightElements.single.attr('align'), 'center');
          expect(
            tightElements.single.children
                .whereType<HtmlText>()
                .map((HtmlText t) => t.text)
                .join()
                .trim(),
            '\$\$x\$\$',
          );
        }

        // Full fixture parity against the recorded capture after
        // `stripMathRendererChrome` / GitHub normalization.
        final String fixtureSource = readRepoFile(
          'corpus/github/inputs/html5-align-center-math.md',
        );
        final String fixtureExpected = readRepoFile(
          'corpus/github/expected/html5-align-center-math.html',
        );
        final MarkdownDocument fixtureDoc = _engine.parse(
          fixtureSource,
          options: _github,
        );
        final String fixtureParseForm = const HtmlParseFormEmitter(
          options: _github,
        ).emitBlocks(fixtureDoc.blocks);
        final HtmlTree fixtureTree = buildHtmlTree(
          fixtureParseForm,
          profile: HtmlTokenProfile.html5,
          gfmTagFilter: _github.gfmTagFilter,
          facts: HtmlBuilderFacts.github,
          budgets: _github.budgets,
          surface: _github.githubSurface,
        );
        final String treeHtml = _serializeTreeNodes(
          fixtureTree,
          fixtureTree.root.children,
        );
        expect(
          stripMathRendererChrome(treeHtml),
          contains(
            '<p align="center">\n</p><div class="math math-display">\$\$\nx\n\$\$</div>',
          ),
        );
        expect(
          normalizeGithubHtmlForComparison(treeHtml, mode: 'file'),
          normalizeGithubHtmlForComparison(fixtureExpected, mode: 'file'),
        );

        // Comment-surface capture parity (`mode: 'gfm'`) for the same fixture.
        final String commentExpected = readRepoFile(
          'corpus/github/expected/html5-align-center-math-comment.html',
        );
        final MarkdownDocument commentFixtureDoc = _engine.parse(
          fixtureSource,
          options: _githubComment,
        );
        final String commentParseForm = const HtmlParseFormEmitter(
          options: _githubComment,
        ).emitBlocks(commentFixtureDoc.blocks);
        final HtmlTree commentFixtureTree = buildHtmlTree(
          commentParseForm,
          profile: HtmlTokenProfile.html5,
          gfmTagFilter: _githubComment.gfmTagFilter,
          facts: HtmlBuilderFacts.github,
          budgets: _githubComment.budgets,
          surface: _githubComment.githubSurface,
        );
        final String commentTreeHtml = _serializeTreeNodes(
          commentFixtureTree,
          commentFixtureTree.root.children,
        );
        expect(
          normalizeGithubHtmlForComparison(commentTreeHtml, mode: 'gfm'),
          normalizeGithubHtmlForComparison(commentExpected, mode: 'gfm'),
        );
      },
    );
  });

  group('HtmlParseFormEmitter surface newline and inline forms', () {
    // Mutation: emit a trailing newline after the final block under
    // `MarkdownGithubSurface.comment` (breaks comment surface expectation and
    // causes HTML5 to reconstruct a trailing `<i>\n</i>`).
    test(
      'feeds trailing newline under fileView and omits final newline under comment',
      () {
        final MarkdownDocument doc = _engine.parse(
          'First\n\nSecond\n',
          options: _github,
        );
        final String fileViewOut = const HtmlParseFormEmitter(
          options: _github,
        ).emitBlocks(doc.blocks);
        final String commentOut = const HtmlParseFormEmitter(
          options: _githubComment,
        ).emitBlocks(doc.blocks);
        expect(fileViewOut, '<p>First</p>\n<p>Second</p>\n');
        expect(commentOut, '<p>First</p>\n<p>Second</p>');

        // Unclosed formatting tags at end of document: fileView feeds the
        // trailing `\n` so HTML5 reconstructs `<i>\n</i>`; comment omits it.
        // Parse with `resolveHtml: false` so raw `<b>` and `<i>` inline tags
        // stay unclosed in the Markdown layer fed to `HtmlParseFormEmitter`.
        const String unclosed = 'Start <b>bold\n\nNext <i>italic';
        final MarkdownDocument unclosedDoc = _engine.parse(
          unclosed,
          options: _gfm,
        );
        final HtmlTree fileTree = resolveHtmlTree(
          const HtmlParseFormEmitter(
            options: _github,
          ).emitBlocks(unclosedDoc.blocks),
          _github,
        );
        final HtmlTree commentTree = resolveHtmlTree(
          const HtmlParseFormEmitter(
            options: _githubComment,
          ).emitBlocks(unclosedDoc.blocks),
          _githubComment,
        );
        expect(
          _serializeTreeNodes(fileTree, fileTree.root.children),
          endsWith('<i>\n</i></b>'),
        );
        expect(
          _serializeTreeNodes(commentTree, commentTree.root.children),
          endsWith('</p></b>'),
        );
      },
    );

    // Mutation: restore the frontmatter-only skip in `emitBlocks` (trailing
    // empty `HtmlBlockNode` under `comment` causes the preceding block to emit
    // a trailing newline).
    test(
      'skips trailing frontmatter and empty HtmlBlockNode when omitting final newline under comment',
      () {
        const ParagraphNode body = ParagraphNode(
          blockId: 'p0',
          children: <MarkdownInlineNode>[TextNode('Body')],
        );
        const FrontmatterNode trailingFm = FrontmatterNode(
          blockId: 'fm-tail',
          frontmatter: MarkdownFrontmatter(raw: 'k: v'),
        );
        const HtmlBlockNode emptyHtml = HtmlBlockNode(
          blockId: 'empty-html',
          literal: '',
        );

        const HtmlParseFormEmitter file = HtmlParseFormEmitter(
          options: _github,
        );
        const HtmlParseFormEmitter comment = HtmlParseFormEmitter(
          options: _githubComment,
        );

        expect(
          comment.emitBlocks(const <MarkdownBlockNode>[body, trailingFm]),
          '<p>Body</p>',
        );
        expect(
          file.emitBlocks(const <MarkdownBlockNode>[body, trailingFm]),
          '<p>Body</p>\n',
        );

        expect(
          comment.emitBlocks(const <MarkdownBlockNode>[body, emptyHtml]),
          '<p>Body</p>',
        );
        expect(
          file.emitBlocks(const <MarkdownBlockNode>[body, emptyHtml]),
          '<p>Body</p>\n',
        );

        expect(comment.emitBlocks(const <MarkdownBlockNode>[emptyHtml]), '');
        expect(file.emitBlocks(const <MarkdownBlockNode>[emptyHtml]), '');

        // Non-empty `HtmlBlockNode` ending in `\n` strips its final newline
        // under `comment` and preserves it under `fileView`.
        const HtmlBlockNode htmlWithNewline = HtmlBlockNode(
          blockId: 'html-nl',
          literal: '<div>a</div>\n',
        );
        expect(
          comment.emitBlocks(const <MarkdownBlockNode>[htmlWithNewline]),
          '<div>a</div>',
        );
        expect(
          file.emitBlocks(const <MarkdownBlockNode>[htmlWithNewline]),
          '<div>a</div>\n',
        );
      },
    );

    // Mutation: replace `writeEscapedHtml` with `buffer.write` on
    // `MathBlockNode.latex`, `MathInlineNode.latex`, or `TextNode.text`
    // (leaves raw `<`, `>`, or `&` unescaped).
    test(
      'escapes <, >, and & in MathBlockNode, MathInlineNode, and TextNode',
      () {
        const HtmlParseFormEmitter emitter = HtmlParseFormEmitter(
          options: _github,
        );
        expect(
          emitter.emitBlock(
            const MathBlockNode(blockId: 'mb-esc', latex: 'a < b & c > d'),
          ),
          '<p><math-renderer class="js-display-math">\$\$\n'
          'a &lt; b &amp; c &gt; d\n'
          '\$\$</math-renderer></p>\n',
        );
        expect(
          emitter.emitInlines(const <MarkdownInlineNode>[
            MathInlineNode('a < b & c > d'),
          ]),
          r'<math-renderer class="js-inline-math">'
          r'$a &lt; b &amp; c &gt; d$'
          '</math-renderer>',
        );
        expect(
          emitter.emitInlines(const <MarkdownInlineNode>[
            TextNode('a < b & c > d'),
          ]),
          'a &lt; b &amp; c &gt; d',
        );
      },
    );

    test('emits soft breaks, inline math, and verbatim raw HTML', () {
      final MarkdownDocument fileDoc = _engine.parse(
        'line1\nline2 \$a + b\$\n',
        options: _github,
      );
      final String fileOut = const HtmlParseFormEmitter(
        options: _github,
      ).emitBlocks(fileDoc.blocks);
      expect(
        fileOut,
        '<p>line1\nline2 <math-renderer class="js-inline-math">\$a + b\$</math-renderer></p>\n',
      );

      final MarkdownDocument rawInlineDoc = _engine.parse(
        'before <span data-x="1">raw</span> after\n',
        options: _gfm,
      );
      final String rawInlineOut = const HtmlParseFormEmitter(
        options: _github,
      ).emitBlocks(rawInlineDoc.blocks);
      expect(rawInlineOut, '<p>before <span data-x="1">raw</span> after</p>\n');

      final MarkdownDocument commentDoc = _engine.parse(
        'line1\nline2\n',
        options: _githubComment,
      );
      final String commentOut = const HtmlParseFormEmitter(
        options: _githubComment,
      ).emitBlocks(commentDoc.blocks);
      expect(commentOut, '<p>line1<br>\nline2</p>');
    });
  });
}
