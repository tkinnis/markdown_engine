import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        AlignedBlockScope,
        HeadingSlugBatch,
        HtmlInheritedContext,
        HtmlWrapperEntry,
        HtmlWrapperKind,
        htmlInheritedContextOf,
        isAnonymousParagraph,
        isEmptyParagraphNode,
        rawAlignedAnchorId,
        rawAlignedHasExplicitAlign,
        rawAlignedIsCenterTag,
        rawAlignedScope,
        rawLinkAnchorId,
        rawLinkAnchorName,
        rawPreResolvedHtmlFragment;
import 'package:markdown_engine/src/ast_walkers.dart'
    show recomputeResolvedHtmlBlockSlugs;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        ResolvedHtmlFragment,
        collectResolvedHtmlHeadingSlugs,
        parseHtmlBlockFragment,
        rebindCarriedHtmlFragmentHeadings,
        resolveHeadingAtPath;
import 'package:markdown_engine/src/security.dart' show githubAutolinkSkipTags;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

String _slice(String source, SourceSpan span) =>
    source.substring(span.startOffset, span.endOffset);

List<String> _collectAnchors(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void walkInlines(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode node in inlines) {
      switch (node) {
        case AnchorInlineNode():
          out.add(node.id);
          walkInlines(node.children);
        case LinkNode():
          final String? id = rawLinkAnchorId(node);
          final String? name = rawLinkAnchorName(node);
          if (id != null) {
            out.add(id);
          }
          if (name != null && name != id) {
            out.add(name);
          }
          walkInlines(node.children);
        case StrongNode(:final List<MarkdownInlineNode> children):
        case EmphasisNode(:final List<MarkdownInlineNode> children):
        case StrikethroughNode(:final List<MarkdownInlineNode> children):
        case HighlightNode(:final List<MarkdownInlineNode> children):
        case SubscriptNode(:final List<MarkdownInlineNode> children):
        case SuperscriptNode(:final List<MarkdownInlineNode> children):
        case KbdInlineNode(:final List<MarkdownInlineNode> children):
        case AbbrInlineNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        default:
          break;
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case ParagraphNode(:final List<MarkdownInlineNode> children):
        case HeadingNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        case AlignedBlockNode(:final List<MarkdownBlockNode> children):
          final String? id = rawAlignedAnchorId(block);
          if (id != null) {
            out.add(id);
          }
          walkBlocks(children);
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case DetailsBlockNode(:final List<MarkdownBlockNode> children):
        case FigureBlockNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
          walkBlocks(children);
        case ListNode(:final List<ListItemNode> items):
          for (final ListItemNode item in items) {
            walkBlocks(item.children);
          }
        case TableNode():
          for (final List<MarkdownBlockNode> cap in block.captions) {
            walkBlocks(cap);
          }
          for (final TableCellNode cell in block.headers) {
            if (cell.blocks.isNotEmpty) {
              walkBlocks(cell.blocks);
            } else {
              walkInlines(cell.children);
            }
          }
          for (final List<TableCellNode> row in block.rows) {
            for (final TableCellNode cell in row) {
              if (cell.blocks.isNotEmpty) {
                walkBlocks(cell.blocks);
              } else {
                walkInlines(cell.children);
              }
            }
          }
        case HtmlBlockNode():
          walkBlocks(block.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walkBlocks(blocks);
  return out;
}

List<MathInlineNode> _collectMathInlines(List<MarkdownBlockNode> blocks) {
  final List<MathInlineNode> out = <MathInlineNode>[];
  void walkInlines(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode node in inlines) {
      switch (node) {
        case MathInlineNode():
          out.add(node);
        case LinkNode(:final List<MarkdownInlineNode> children):
        case AnchorInlineNode(:final List<MarkdownInlineNode> children):
        case StrongNode(:final List<MarkdownInlineNode> children):
        case EmphasisNode(:final List<MarkdownInlineNode> children):
        case StrikethroughNode(:final List<MarkdownInlineNode> children):
        case HighlightNode(:final List<MarkdownInlineNode> children):
        case SubscriptNode(:final List<MarkdownInlineNode> children):
        case SuperscriptNode(:final List<MarkdownInlineNode> children):
        case KbdInlineNode(:final List<MarkdownInlineNode> children):
        case AbbrInlineNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        default:
          break;
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case ParagraphNode(:final List<MarkdownInlineNode> children):
        case HeadingNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        case AlignedBlockNode(:final List<MarkdownBlockNode> children):
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case DetailsBlockNode(:final List<MarkdownBlockNode> children):
        case FigureBlockNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
          walkBlocks(children);
        case ListNode(:final List<ListItemNode> items):
          for (final ListItemNode item in items) {
            walkBlocks(item.children);
          }
        case TableNode():
          for (final List<MarkdownBlockNode> cap in block.captions) {
            walkBlocks(cap);
          }
          for (final TableCellNode cell in block.headers) {
            if (cell.blocks.isNotEmpty) {
              walkBlocks(cell.blocks);
            } else {
              walkInlines(cell.children);
            }
          }
          for (final List<TableCellNode> row in block.rows) {
            for (final TableCellNode cell in row) {
              if (cell.blocks.isNotEmpty) {
                walkBlocks(cell.blocks);
              } else {
                walkInlines(cell.children);
              }
            }
          }
        case HtmlBlockNode():
          walkBlocks(block.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walkBlocks(blocks);
  return out;
}

void main() {
  group('div, center, and figure mapping under resolveHtml', () {
    // Mutations: gate div -> AlignedBlockNode on options.alignedBlocks or
    // unwrap a single-child unaligned div under resolveHtml; attach
    // _extractCleanId a second time as a child AnchorInlineNode on div.
    test(
      'every div maps to AlignedBlockNode(scope: div) regardless of alignedBlocks',
      () {
        for (final bool alignedFlag in <bool>[false, true]) {
          final MarkdownOptions opts = const MarkdownOptions.github().copyWith(
            alignedBlocks: alignedFlag,
          );
          final HtmlBlockNode block =
              _engine.parse('<div>plain</div>\n', options: opts).blocks.single
                  as HtmlBlockNode;
          final AlignedBlockNode div =
              block.resolvedBlocks.single as AlignedBlockNode;
          expect(
            rawAlignedScope(div),
            AlignedBlockScope.div,
            reason: 'alignedBlocks=$alignedFlag',
          );
          expect(div.alignment, TableAlignment.none);
          expect(rawAlignedHasExplicitAlign(div), isFalse);
          expect(rawAlignedIsCenterTag(div), isFalse);
          expect(rawAlignedAnchorId(div), isNull);
          final ParagraphNode inner = div.children.single as ParagraphNode;
          expect(isAnonymousParagraph(inner), isTrue);
          expect(inner.toPlainText(), 'plain');
        }
      },
    );

    test(
      'div align and id record anchorId once on AlignedBlockNode without duplicate child anchor',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        final MarkdownDocument doc = _engine.parse(
          '<div align="right" id="Box">plain</div>\n',
          options: opts,
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode div =
            block.resolvedBlocks.single as AlignedBlockNode;
        expect(rawAlignedScope(div), AlignedBlockScope.div);
        expect(div.alignment, TableAlignment.right);
        expect(rawAlignedHasExplicitAlign(div), isTrue);
        expect(rawAlignedAnchorId(div), 'box');
        final ParagraphNode inner = div.children.single as ParagraphNode;
        expect(inner.children.whereType<AnchorInlineNode>(), isEmpty);
        expect(_collectAnchors(block.resolvedBlocks), <String>['box']);
      },
    );

    test('div directly inside dl stays a dl group wrapper', () {
      const MarkdownOptions opts = MarkdownOptions.github();
      final MarkdownDocument doc = _engine.parse(
        '<dl><div><dt>T</dt><dd>D</dd></div></dl>\n',
        options: opts,
      );
      final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
      final DefinitionListNode dl =
          block.resolvedBlocks.single as DefinitionListNode;
      expect(dl.groups, hasLength(1));
      expect((dl.groups.single.term.single as TextNode).text, 'T');
      expect(dl.groups.single.definitions.single.single.toPlainText(), 'D');
    });

    test(
      'center and figure map under engine tag set and unwrap under github',
      () {
        const MarkdownOptions githubSet = MarkdownOptions.github();
        final MarkdownOptions engineSet = githubSet.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );

        final MarkdownDocument engineCenterDoc = _engine.parse(
          '<center>mid</center>\n',
          options: engineSet,
        );
        final HtmlBlockNode engineCenterBlock =
            engineCenterDoc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode centerNode =
            engineCenterBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(centerNode.alignment, TableAlignment.center);
        expect(rawAlignedIsCenterTag(centerNode), isTrue);

        final MarkdownDocument githubCenterDoc = _engine.parse(
          '<center>mid</center>\n',
          options: githubSet,
        );
        final HtmlBlockNode githubCenterBlock =
            githubCenterDoc.blocks.single as HtmlBlockNode;
        expect(githubCenterBlock.resolvedBlocks.single, isA<ParagraphNode>());
        expect(githubCenterBlock.resolvedBlocks.single.toPlainText(), 'mid');

        const String figSrc =
            '<div><figure><img src="a.png" alt="A"><figcaption>Cap</figcaption></figure></div>\n';
        final HtmlBlockNode engineFigBlock =
            _engine.parse(figSrc, options: engineSet).blocks.single
                as HtmlBlockNode;
        final AlignedBlockNode engineFigDiv =
            engineFigBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(engineFigDiv.children.single, isA<FigureBlockNode>());

        final HtmlBlockNode githubFigBlock =
            _engine.parse(figSrc, options: githubSet).blocks.single
                as HtmlBlockNode;
        final AlignedBlockNode githubFigDiv =
            githubFigBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(githubFigDiv.children.whereType<FigureBlockNode>(), isEmpty);
      },
    );

    test(
      'default options (resolveHtml: false) keep single-child div unwrapped',
      () {
        final HtmlBlockNode block =
            _engine.parse('<div>plain</div>\n').blocks.single as HtmlBlockNode;
        final ParagraphNode para = block.resolvedBlocks.single as ParagraphNode;
        expect(para.toPlainText(), 'plain');
      },
    );
  });

  group('inline wrapper distribution, empty paragraphs, heading groups', () {
    // Mutations: fail to attach HtmlInheritedContext to distributed
    // CodeBlockNode or TableNode; emit an anonymous paragraph for collapsible
    // whitespace inside <i>\n</i> or between distributed blocks; compute heading
    // group slug from HeadingNode.text instead of whole <h1> element text.
    test(
      'distributes inline wrapper over blocks with AST wrapping and inherited context',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        final MarkdownDocument doc = _engine.parse(
          '<b>\n<p>one</p>between<pre>two</pre></b>\n',
          options: opts,
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final List<MarkdownBlockNode> resolved = block.resolvedBlocks;
        expect(resolved, hasLength(3));

        final ParagraphNode p1 = resolved[0] as ParagraphNode;
        expect(isAnonymousParagraph(p1), isFalse);
        expect(p1.children.single, isA<StrongNode>());
        expect(p1.toPlainText(), 'one');

        final ParagraphNode p2 = resolved[1] as ParagraphNode;
        expect(isAnonymousParagraph(p2), isTrue);
        expect(p2.children.single, isA<StrongNode>());
        expect(p2.toPlainText(), 'between');

        final CodeBlockNode code = resolved[2] as CodeBlockNode;
        expect(code.literal, 'two');

        const HtmlInheritedContext expectedCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        for (final MarkdownBlockNode child in resolved) {
          expect(htmlInheritedContextOf(child), expectedCtx);
        }
        expect(identical(p1.contentIdentity, p2.contentIdentity), isFalse);
        expect(identical(p2.contentIdentity, code.contentIdentity), isFalse);

        // Newline between distributed blocks produces no anonymous paragraph.
        final MarkdownDocument wsDoc = _engine.parse(
          '<b>\n<p>one</p>\n<pre>two</pre></b>\n',
          options: opts,
        );
        final HtmlBlockNode wsBlock = wsDoc.blocks.single as HtmlBlockNode;
        expect(wsBlock.resolvedBlocks, hasLength(2));
        expect(wsBlock.resolvedBlocks[0], isA<ParagraphNode>());
        expect(wsBlock.resolvedBlocks[1], isA<CodeBlockNode>());

        // Sibling inline runs before and after a distributed inline element
        // merge with its leading and trailing inline runs into single
        // anonymous paragraphs.
        final MarkdownDocument siblingMergeDoc = _engine.parse(
          '<div>Para <b>x <div>y</div> z</b> end.</div>\n',
          options: opts,
        );
        final HtmlBlockNode siblingHtml =
            siblingMergeDoc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode outerDiv =
            siblingHtml.resolvedBlocks.single as AlignedBlockNode;
        expect(outerDiv.children, hasLength(3));
        expect(outerDiv.children[0].toPlainText(), 'Para x');
        expect(outerDiv.children[1], isA<AlignedBlockNode>());
        expect(outerDiv.children[1].toPlainText(), 'y');
        expect(htmlInheritedContextOf(outerDiv.children[1]), expectedCtx);
        expect(outerDiv.children[2].toPlainText(), 'z end.');
      },
    );

    test(
      'distributes link wrapper onto AlignedBlockNode with single anchor emission',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        final MarkdownDocument doc = _engine.parse(
          '<a href="https://example.com" id="card">\n'
          '<div>inside</div></a>\n',
          options: opts,
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode div =
            block.resolvedBlocks.single as AlignedBlockNode;
        final HtmlInheritedContext? ctx = htmlInheritedContextOf(div);
        expect(ctx, isNotNull);
        expect(ctx!.wrappers, <HtmlWrapperEntry>[
          const HtmlWrapperEntry(
            kind: HtmlWrapperKind.link,
            tagName: 'a',
            destination: 'https://example.com',
          ),
        ]);
        expect(_collectAnchors(block.resolvedBlocks), <String>['card']);
        final ParagraphNode inner = div.children.single as ParagraphNode;
        final LinkNode link = inner.children.whereType<LinkNode>().single;
        expect(link.destination, 'https://example.com');
        expect(link.toPlainText(), 'inside');
      },
    );

    test(
      'explicit empty paragraphs emit empty ParagraphNode while whitespace-only runs drop',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        for (final String src in <String>['<p></p>\n', '<p>   </p>\n']) {
          final HtmlBlockNode block =
              _engine.parse(src, options: opts).blocks.single as HtmlBlockNode;
          final ParagraphNode para =
              block.resolvedBlocks.single as ParagraphNode;
          expect(isEmptyParagraphNode(para), isTrue, reason: src);
          expect(para.children, isEmpty, reason: src);
        }

        final MarkdownDocument wsRunDoc = _engine.parse(
          '<div><i>\n</i><p>x</p></div>\n',
          options: opts,
        );
        final HtmlBlockNode wsRunBlock =
            wsRunDoc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode div =
            wsRunBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(div.children, hasLength(1));
        final ParagraphNode para = div.children.single as ParagraphNode;
        expect(isAnonymousParagraph(para), isFalse);
        expect(para.toPlainText(), 'x');
      },
    );

    test(
      'heading group computes whole-element slug, marks final block, and records binding path',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        const String headingGroupSrc =
            '<h1>Title <table><tr><td>Cell</td></tr></table></h1>\n';
        final MarkdownDocument doc = _engine.parse(
          headingGroupSrc,
          options: opts,
        );
        final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
        final List<MarkdownBlockNode> resolved = htmlBlock.resolvedBlocks;
        expect(resolved, hasLength(2));

        final HeadingNode heading = resolved[0] as HeadingNode;
        expect(heading.level, 1);
        expect(heading.text, 'Title');
        expect(heading.slug, 'title-cell');

        final TableNode table = resolved[1] as TableNode;
        expect(
          htmlInheritedContextOf(table),
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
        );

        final ResolvedHtmlFragment fragment = rawPreResolvedHtmlFragment(
          htmlBlock,
        )!;
        expect(fragment.headingBindings, hasLength(1));
        expect(fragment.headingBindings.single.path, <int>[0]);
        expect(
          resolveHeadingAtPath(
            htmlBlock.resolvedBlocks,
            fragment.headingBindings.single.path,
          ),
          same(heading),
        );

        // Deduplicates against an earlier Markdown heading of the same whole
        // text across both full parse and incremental edit.
        const String withEarlier = '# Title Cell\n\n$headingGroupSrc';
        final MarkdownDocument dupDoc = _engine.parse(
          withEarlier,
          options: opts,
        );
        expect(
          dupDoc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          <String>['title-cell', 'title-cell-1'],
        );
        final HtmlBlockNode dupHtml = dupDoc.blocks[1] as HtmlBlockNode;
        final HeadingNode dupHeading = dupHtml.resolvedBlocks[0] as HeadingNode;
        expect(dupHeading.slug, 'title-cell-1');
        expect(
          resolveHeadingAtPath(
            dupHtml.resolvedBlocks,
            rawPreResolvedHtmlFragment(dupHtml)!.headingBindings.single.path,
          )?.slug,
          'title-cell-1',
        );

        const String prefix = '# Title Cell\n\n';
        final IncrementalParseResult inc = _incremental.parseIncremental(
          '$prefix$headingGroupSrc',
          previousDocument: doc,
          editStartOffset: 0,
          editOldEndOffset: 0,
          editNewEndOffset: prefix.length,
          options: opts,
        );
        expect(
          inc.document.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          <String>['title-cell', 'title-cell-1'],
        );

        // Heading group with trailing text marks the final emitted block only.
        final MarkdownDocument tailDoc = _engine.parse(
          '<h1>Head <table><tr><td>cell</td></tr></table> tail</h1>\n',
          options: opts,
        );
        final HtmlBlockNode tailGroup = tailDoc.blocks.single as HtmlBlockNode;
        expect(tailGroup.resolvedBlocks, hasLength(3));
        final HeadingNode tailHeading =
            tailGroup.resolvedBlocks[0] as HeadingNode;
        expect(tailHeading.text, 'Head');
        expect(tailHeading.slug, 'head-cell-tail');
        expect(
          htmlInheritedContextOf(tailGroup.resolvedBlocks[1]),
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: false),
        );
        expect(
          htmlInheritedContextOf(tailGroup.resolvedBlocks[2]),
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
        );
      },
    );
  });

  group('author-id anchors and heading slugs', () {
    // Mutation: gate HTML heading slug = explicitId on
    // options.explicitHeadingIds (heading.slug becomes 'intro' instead of
    // 'setup_guide').
    test(
      'HTML heading id sets slug regardless of explicitHeadingIds with preset case rules',
      () {
        const String src = '<h2 id="Setup_Guide">Intro</h2>\n';

        const MarkdownOptions github = MarkdownOptions.github();
        expect(github.explicitHeadingIds, isFalse);
        final MarkdownDocument ghDoc = _engine.parse(src, options: github);
        final HeadingNode ghHeading =
            (ghDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as HeadingNode;
        expect(ghHeading.explicitId, 'setup_guide');
        expect(ghHeading.slug, 'setup_guide');
        expect(ghDoc.outline.single.slug, 'setup_guide');

        // Survives incremental edit adding a colliding heading above.
        const String prefix = '# Intro\n\n';
        final IncrementalParseResult inc = _incremental.parseIncremental(
          '$prefix$src',
          previousDocument: ghDoc,
          editStartOffset: 0,
          editOldEndOffset: 0,
          editNewEndOffset: prefix.length,
          options: github,
        );
        expect(
          inc.document.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          <String>['intro', 'setup_guide'],
        );

        const MarkdownOptions nonGithub = MarkdownOptions(
          resolveHtml: true,
          explicitHeadingIds: false,
        );
        final MarkdownDocument ngDoc = _engine.parse(src, options: nonGithub);
        final HeadingNode ngHeading =
            (ngDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as HeadingNode;
        expect(ngHeading.explicitId, 'Setup_Guide');
        expect(ngHeading.slug, 'Setup_Guide');
        expect(ngDoc.outline.single.slug, 'Setup_Guide');
      },
    );

    test(
      'div id follows preset case rules and div name records no view anchor while a name does',
      () {
        final MarkdownDocument ghDoc = _engine.parse(
          '<div id="My_Box">x</div>\n',
          options: const MarkdownOptions.github(),
        );
        final AlignedBlockNode ghDiv =
            (ghDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        expect(rawAlignedAnchorId(ghDiv), 'my_box');

        final MarkdownDocument nonGhDoc = _engine.parse(
          '<div id="My_Box">x</div>\n',
          options: const MarkdownOptions(resolveHtml: true),
        );
        final AlignedBlockNode nonGhDiv =
            (nonGhDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        expect(rawAlignedAnchorId(nonGhDiv), 'My_Box');

        final MarkdownDocument divNameDoc = _engine.parse(
          '<div name="Ignore">x</div>\n',
          options: const MarkdownOptions.github(),
        );
        expect(_collectAnchors(divNameDoc.blocks), isEmpty);

        final MarkdownDocument aNameDoc = _engine.parse(
          '<div><a name="Target"></a></div>\n',
          options: const MarkdownOptions.github(),
        );
        expect(_collectAnchors(aNameDoc.blocks), <String>['target']);
      },
    );
  });

  group('raw-HTML dollar math', () {
    // Mutations: run raw-HTML autolink scanning before dollar-math scanning
    // ($https://example.com$ splits into a link); scan inside skip tags such as
    // <code> or <a>; emit MathInlineNode or MathBlockNode with SourceSpan.zero.
    test(
      'scans inline single-dollar and double-dollar math with exact non-zero spans',
      () {
        const String src =
            r'<div>Inline $a + b$ and $$c^2$$ here.</div>'
            '\n';
        final MarkdownDocument doc = _engine.parse(
          src,
          options: const MarkdownOptions.github(),
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode div =
            block.resolvedBlocks.single as AlignedBlockNode;
        final ParagraphNode para = div.children.single as ParagraphNode;
        final List<MathInlineNode> maths = para.children
            .whereType<MathInlineNode>()
            .toList();
        expect(maths, hasLength(2));
        expect(maths[0].latex, 'a + b');
        expect(maths[0].span, isNot(SourceSpan.zero));
        expect(_slice(src, maths[0].span), r'$a + b$');
        expect(maths[1].latex, 'c^2');
        expect(maths[1].span, isNot(SourceSpan.zero));
        expect(_slice(src, maths[1].span), r'$$c^2$$');
      },
    );

    test(
      'whole-element double-dollar spans emit MathBlockNode with exact non-zero spans',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();

        const String divSrc =
            r'<div>$$E = mc^2$$</div>'
            '\n';
        final MarkdownDocument divDoc = _engine.parse(divSrc, options: opts);
        final AlignedBlockNode div =
            (divDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        final MathBlockNode divMath = div.children.single as MathBlockNode;
        expect(divMath.latex, 'E = mc^2');
        expect(divMath.span, isNot(SourceSpan.zero));
        expect(_slice(divSrc, divMath.span), r'$$E = mc^2$$');

        const String pSrc =
            r'<p>  $$\int_0^1 x\,dx$$  </p>'
            '\n';
        final MarkdownDocument pDoc = _engine.parse(pSrc, options: opts);
        final MathBlockNode pMath =
            (pDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as MathBlockNode;
        expect(pMath.latex, r'\int_0^1 x\,dx');
        expect(pMath.span, isNot(SourceSpan.zero));
        expect(_slice(pSrc, pMath.span), r'$$\int_0^1 x\,dx$$');

        const String alignedPSrc = '<p align="center">\n\$\$x\$\$\n</p>\n';
        final MarkdownDocument alignedPDoc = _engine.parse(
          alignedPSrc,
          options: opts,
        );
        final AlignedBlockNode alignedP =
            (alignedPDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        expect(alignedP.alignment, TableAlignment.center);
        final MathBlockNode alignedMath =
            alignedP.children.single as MathBlockNode;
        expect(alignedMath.latex, 'x');
        expect(alignedMath.span, isNot(SourceSpan.zero));
        expect(_slice(alignedPSrc, alignedMath.span), r'$$x$$');
      },
    );

    test(
      'enforces currency and word-boundary rules matching Markdown inline math',
      () {
        const String src =
            r'<div>$5 and $10 or word$x$ or $\alpha$</div>'
            '\n';
        final MarkdownDocument doc = _engine.parse(
          src,
          options: const MarkdownOptions.github(),
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final List<MathInlineNode> maths = _collectMathInlines(
          block.resolvedBlocks,
        );
        expect(maths, hasLength(1));
        expect(maths.single.latex, r'\alpha');
        expect(_slice(src, maths.single.span), r'$\alpha$');
      },
    );

    test('skips dollar math inside code, pre, a, and kbd', () {
      const String src =
          r'<div><code>$a$</code> <pre>$b$</pre> '
          r'<a href="https://example.com">$c$</a> <kbd>$d$</kbd></div>'
          '\n';
      final MarkdownDocument doc = _engine.parse(
        src,
        options: const MarkdownOptions.github(),
      );
      final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
      expect(_collectMathInlines(block.resolvedBlocks), isEmpty);
    });

    test(
      'scans dollar math before raw-HTML autolinks so URLs inside formulas stay math',
      () {
        const String src =
            r'<div>$https://example.com$ and https://example.org</div>'
            '\n';
        final MarkdownDocument doc = _engine.parse(
          src,
          options: const MarkdownOptions.github(),
        );
        final HtmlBlockNode block = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode div =
            block.resolvedBlocks.single as AlignedBlockNode;
        final ParagraphNode para = div.children.single as ParagraphNode;
        final List<MathInlineNode> maths = para.children
            .whereType<MathInlineNode>()
            .toList();
        final List<LinkNode> links = para.children
            .whereType<LinkNode>()
            .toList();
        expect(maths, hasLength(1));
        expect(maths.single.latex, 'https://example.com');
        expect(_slice(src, maths.single.span), r'$https://example.com$');
        expect(links, hasLength(1));
        expect(links.single.destination, 'https://example.org');
        expect(_slice(src, links.single.span), 'https://example.org');
      },
    );

    test(
      'leaves dollar text literal when resolveHtml is false or math is off',
      () {
        const String src =
            r'<div>$a$</div>'
            '\n';
        final HtmlBlockNode defaultBlock =
            _engine.parse(src).blocks.single as HtmlBlockNode;
        expect(_collectMathInlines(defaultBlock.resolvedBlocks), isEmpty);
        expect(defaultBlock.resolvedBlocks.single.toPlainText(), r'$a$');

        final MarkdownDocument mathOffDoc = _engine.parse(
          src,
          options: const MarkdownOptions.github().copyWith(math: false),
        );
        final HtmlBlockNode mathOffBlock =
            mathOffDoc.blocks.single as HtmlBlockNode;
        expect(_collectMathInlines(mathOffBlock.resolvedBlocks), isEmpty);
        expect(mathOffBlock.resolvedBlocks.single.toPlainText(), r'$a$');
      },
    );
  });

  group('raw-HTML autolinks and trailing character references', () {
    // Mutations: call findGithubTextAutolinks without
    // keepTrailingEntityReference: true under fileView (trailing &gt; gets
    // stripped); autolink raw-HTML text under githubComment().
    ParagraphNode onlyDivParagraph(String src, MarkdownOptions options) {
      final HtmlBlockNode block =
          _engine.parse(src, options: options).blocks.single as HtmlBlockNode;
      final AlignedBlockNode div =
          block.resolvedBlocks.single as AlignedBlockNode;
      return div.children.single as ParagraphNode;
    }

    test(
      'fileView keeps trailing character references and escaped angle tags while trimming GFM punctuation',
      () {
        const MarkdownOptions fileView = MarkdownOptions.github();
        const MarkdownOptions comment = MarkdownOptions.githubComment();

        const String gtSrc = '<div>https://example.com&gt;</div>\n';
        final ParagraphNode gtPara = onlyDivParagraph(gtSrc, fileView);
        final LinkNode gtLink = gtPara.children.single as LinkNode;
        expect(gtLink.isAutolink, isTrue);
        expect(gtLink.destination, 'https://example.com>');
        expect(gtLink.toPlainText(), 'https://example.com>');
        expect(_slice(gtSrc, gtLink.span), 'https://example.com&gt;');
        expect(
          onlyDivParagraph(gtSrc, comment).children.whereType<LinkNode>(),
          isEmpty,
        );

        const String tagSrc = '<div>https://example.com&lt;b&gt;</div>\n';
        final ParagraphNode tagPara = onlyDivParagraph(tagSrc, fileView);
        final LinkNode tagLink = tagPara.children.single as LinkNode;
        expect(tagLink.destination, 'https://example.com<b>');
        expect(tagLink.toPlainText(), 'https://example.com<b>');
        expect(_slice(tagSrc, tagLink.span), 'https://example.com&lt;b&gt;');
        expect(
          onlyDivParagraph(tagSrc, comment).children.whereType<LinkNode>(),
          isEmpty,
        );

        const String parenSrc = '<div>(https://example.com)</div>\n';
        final ParagraphNode parenPara = onlyDivParagraph(parenSrc, fileView);
        expect(parenPara.children, hasLength(3));
        expect((parenPara.children[0] as TextNode).text, '(');
        final LinkNode parenLink = parenPara.children[1] as LinkNode;
        expect(parenLink.destination, 'https://example.com');
        expect(_slice(parenSrc, parenLink.span), 'https://example.com');
        expect((parenPara.children[2] as TextNode).text, ')');
        expect(
          onlyDivParagraph(parenSrc, comment).children.whereType<LinkNode>(),
          isEmpty,
        );

        const String dotSrc = '<div>https://example.com.</div>\n';
        final ParagraphNode dotPara = onlyDivParagraph(dotSrc, fileView);
        expect(dotPara.children, hasLength(2));
        final LinkNode dotLink = dotPara.children[0] as LinkNode;
        expect(dotLink.destination, 'https://example.com');
        expect(_slice(dotSrc, dotLink.span), 'https://example.com');
        expect((dotPara.children[1] as TextNode).text, '.');
        expect(
          onlyDivParagraph(dotSrc, comment).children.whereType<LinkNode>(),
          isEmpty,
        );

        const String commaGtSrc = '<div>https://example.com&gt;,</div>\n';
        final ParagraphNode commaGtPara = onlyDivParagraph(
          commaGtSrc,
          fileView,
        );
        expect(commaGtPara.children, hasLength(2));
        final LinkNode commaGtLink = commaGtPara.children[0] as LinkNode;
        expect(commaGtLink.destination, 'https://example.com>');
        expect(_slice(commaGtSrc, commaGtLink.span), 'https://example.com&gt;');
        expect((commaGtPara.children[1] as TextNode).text, ',');

        const String iframeSrc =
            '<iframe src="https://example.com/embed">see '
            'https://example.com/page and www.example.com</iframe>\n';
        final MarkdownDocument iframeDoc = _engine.parse(
          iframeSrc,
          options: fileView,
        );
        final ParagraphNode iframePara =
            (iframeDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        final List<LinkNode> iframeLinks = iframePara.children
            .whereType<LinkNode>()
            .toList();
        expect(
          iframeLinks.map((LinkNode l) => l.destination).toList(),
          <String>[
            'https://example.com/embed">see',
            'https://example.com/page',
            'http://www.example.com</iframe>',
          ],
        );
        final MarkdownDocument commentIframeDoc = _engine.parse(
          iframeSrc,
          options: comment,
        );
        final ParagraphNode commentIframePara =
            (commentIframeDoc.blocks.single as HtmlBlockNode)
                    .resolvedBlocks
                    .single
                as ParagraphNode;
        expect(commentIframePara.children.whereType<LinkNode>(), isEmpty);
      },
    );

    // Mutation: in the escape loop of findGithubRawHtmlTextAutolinks, write
    // U+00A0 as `&nbsp;` (with six escToDec entries); the match then runs past
    // it and this test reddens.
    test(
      'fileView stops raw-HTML autolinks at &nbsp; and literal U+00A0 with exact spans',
      () {
        const MarkdownOptions fileView = MarkdownOptions.github();
        const MarkdownOptions comment = MarkdownOptions.githubComment();

        const String entityNbspSrc =
            '<div>https://example.com&nbsp;foo</div>\n';
        final ParagraphNode entityPara = onlyDivParagraph(
          entityNbspSrc,
          fileView,
        );
        expect(entityPara.children, hasLength(2));
        final LinkNode entityLink = entityPara.children[0] as LinkNode;
        expect(entityLink.isAutolink, isTrue);
        expect(entityLink.destination, 'https://example.com');
        expect(entityLink.toPlainText(), 'https://example.com');
        expect(_slice(entityNbspSrc, entityLink.span), 'https://example.com');
        final TextNode entityTail = entityPara.children[1] as TextNode;
        expect(entityTail.text, '\u00A0foo');
        expect(_slice(entityNbspSrc, entityTail.span), '&nbsp;foo');
        expect(
          onlyDivParagraph(
            entityNbspSrc,
            comment,
          ).children.whereType<LinkNode>(),
          isEmpty,
        );

        const String literalNbspSrc =
            '<div>https://example.com\u00A0foo</div>\n';
        final ParagraphNode literalPara = onlyDivParagraph(
          literalNbspSrc,
          fileView,
        );
        expect(literalPara.children, hasLength(2));
        final LinkNode literalLink = literalPara.children[0] as LinkNode;
        expect(literalLink.isAutolink, isTrue);
        expect(literalLink.destination, 'https://example.com');
        expect(literalLink.toPlainText(), 'https://example.com');
        expect(_slice(literalNbspSrc, literalLink.span), 'https://example.com');
        final TextNode literalTail = literalPara.children[1] as TextNode;
        expect(literalTail.text, '\u00A0foo');
        expect(_slice(literalNbspSrc, literalTail.span), '\u00A0foo');

        const String twoUrlsNbspSrc =
            '<div>https://a.example&nbsp;https://b.example</div>\n';
        final ParagraphNode twoPara = onlyDivParagraph(
          twoUrlsNbspSrc,
          fileView,
        );
        expect(twoPara.children, hasLength(3));
        final LinkNode firstUrl = twoPara.children[0] as LinkNode;
        expect(firstUrl.destination, 'https://a.example');
        expect(_slice(twoUrlsNbspSrc, firstUrl.span), 'https://a.example');
        expect((twoPara.children[1] as TextNode).text, '\u00A0');
        final LinkNode secondUrl = twoPara.children[2] as LinkNode;
        expect(secondUrl.destination, 'https://b.example');
        expect(_slice(twoUrlsNbspSrc, secondUrl.span), 'https://b.example');

        const String gtThenNbspSrc =
            '<div>https://example.com&gt;&nbsp;foo</div>\n';
        final ParagraphNode gtNbspPara = onlyDivParagraph(
          gtThenNbspSrc,
          fileView,
        );
        expect(gtNbspPara.children, hasLength(2));
        final LinkNode gtNbspLink = gtNbspPara.children[0] as LinkNode;
        expect(gtNbspLink.destination, 'https://example.com>');
        expect(
          _slice(gtThenNbspSrc, gtNbspLink.span),
          'https://example.com&gt;',
        );
        expect((gtNbspPara.children[1] as TextNode).text, '\u00A0foo');
      },
    );
  });

  group('empty divs, inline anchors, heading-group heads, and list wrappers', () {
    // Mutation: restore `children.isEmpty && anchorId == null` early return in
    // `_appendBlockElement`'s `div` arm (drops empty divs without an id).
    test(
      'empty and whitespace-only divs emit AlignedBlockNode(scope: div) with empty children',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        for (final ({String src, String? expectedAnchor}) row
            in <({String src, String? expectedAnchor})>[
              (src: '<div></div>\n', expectedAnchor: null),
              (src: '<div> </div>\n', expectedAnchor: null),
              (src: '<div id="x"></div>\n', expectedAnchor: 'x'),
            ]) {
          final HtmlBlockNode block =
              _engine.parse(row.src, options: opts).blocks.single
                  as HtmlBlockNode;
          final AlignedBlockNode div =
              block.resolvedBlocks.single as AlignedBlockNode;
          expect(rawAlignedScope(div), AlignedBlockScope.div, reason: row.src);
          expect(div.children, isEmpty, reason: row.src);
          expect(rawAlignedAnchorId(div), row.expectedAnchor, reason: row.src);
        }
      },
    );

    // Mutation: restore the `splitIndex > 0` guard in `_appendBlockElement`'s
    // heading-group arm (drops the leading HeadingNode when a block leads).
    test(
      'heading group starting with a block emits leading empty-inline HeadingNode with id, outline, binding, and slug dedup',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();

        const String explicitIdSrc = '<h1 id="top"><div>x</div></h1>\n';
        final MarkdownDocument idDoc = _engine.parse(
          explicitIdSrc,
          options: opts,
        );
        final HtmlBlockNode idHtml = idDoc.blocks.single as HtmlBlockNode;
        expect(idHtml.resolvedBlocks, hasLength(2));
        final HeadingNode idHead = idHtml.resolvedBlocks[0] as HeadingNode;
        expect(idHead.level, 1);
        expect(idHead.children, isEmpty);
        expect(idHead.text, isEmpty);
        expect(idHead.explicitId, 'top');
        expect(idHead.slug, 'top');
        final AlignedBlockNode idDiv =
            idHtml.resolvedBlocks[1] as AlignedBlockNode;
        expect(idDiv.toPlainText(), 'x');
        expect(
          htmlInheritedContextOf(idDiv),
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
        );
        final ResolvedHtmlFragment idFrag = rawPreResolvedHtmlFragment(idHtml)!;
        expect(idFrag.headingBindings, hasLength(1));
        expect(idFrag.headingBindings.single.path, <int>[0]);
        expect(
          resolveHeadingAtPath(
            idFrag.blocks,
            idFrag.headingBindings.single.path,
          ),
          same(idHead),
        );
        expect(idDoc.outline, hasLength(1));
        expect(idDoc.outline.single.slug, 'top');
        expect(idDoc.outline.single.level, 1);
        expect(idDoc.toPlainText(style: MarkdownTextStyle.rendered), 'x');

        const String tableHeadSrc =
            '<h1><table><tr><td>c</td></tr></table></h1>\n\n'
            '<h1><table><tr><td>c</td></tr></table></h1>\n';
        final MarkdownDocument dupDoc = _engine.parse(
          tableHeadSrc,
          options: opts,
        );
        final HtmlBlockNode firstHtml = dupDoc.blocks[0] as HtmlBlockNode;
        final HtmlBlockNode secondHtml = dupDoc.blocks[1] as HtmlBlockNode;
        final HeadingNode h1 = firstHtml.resolvedBlocks[0] as HeadingNode;
        final HeadingNode h2 = secondHtml.resolvedBlocks[0] as HeadingNode;
        expect(h1.children, isEmpty);
        expect(h1.slug, 'c');
        expect(h2.children, isEmpty);
        expect(h2.slug, 'c-1');
        expect(
          htmlInheritedContextOf(firstHtml.resolvedBlocks[1] as TableNode),
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
        );
        expect(
          htmlInheritedContextOf(secondHtml.resolvedBlocks[1] as TableNode),
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
        );
        expect(
          dupDoc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          <String>['c', 'c-1'],
        );
      },
    );

    // Mutation: re-add per-item attribute cloning in `_appendList` (duplicates
    // anchor `x` across list items).
    test(
      'list inline wrappers flow through _activeWrappers with single anchor emission and keep nested <b><a><li> as a list item',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );

        for (final String src in <String>[
          '<b>\n<ul><li>one</li><li><pre>two</pre></li></ul></b>\n',
          '<ul><b><li>one</li><li><pre>two</pre></li></b></ul>\n',
        ]) {
          final HtmlBlockNode block =
              _engine.parse(src, options: opts).blocks.single as HtmlBlockNode;
          final ListNode list = block.resolvedBlocks.single as ListNode;
          expect(list.items, hasLength(2), reason: src);
          final ParagraphNode p =
              list.items[0].children.single as ParagraphNode;
          expect(p.children.single, isA<StrongNode>(), reason: src);
          expect(p.toPlainText(), 'one', reason: src);
          expect(htmlInheritedContextOf(p), boldCtx, reason: src);
          final CodeBlockNode code =
              list.items[1].children.single as CodeBlockNode;
          expect(code.literal, 'two', reason: src);
          expect(htmlInheritedContextOf(code), boldCtx, reason: src);
        }

        for (final String src in <String>[
          '<a id="x" href="https://example.com">\n'
              '<ul><li>a</li><li>b</li></ul></a>\n',
          '<ul><a id="x" href="https://example.com">'
              '<li>a</li><li>b</li></a></ul>\n',
        ]) {
          final HtmlBlockNode block =
              _engine.parse(src, options: opts).blocks.single as HtmlBlockNode;
          final ListNode list = block.resolvedBlocks.single as ListNode;
          expect(list.items, hasLength(2), reason: src);
          expect(_collectAnchors(block.resolvedBlocks), <String>[
            'x',
          ], reason: src);
          for (final ListItemNode item in list.items) {
            final ParagraphNode itemP = item.children.single as ParagraphNode;
            final LinkNode link = itemP.children.whereType<LinkNode>().single;
            expect(link.destination, 'https://example.com', reason: src);
          }
        }

        for (final String src in <String>[
          '<ul><b><a href="https://example.com"><li>x</li></a></b></ul>\n',
          '<b>\n<a href="https://example.com"><li>x</li></a></b>\n',
        ]) {
          final HtmlBlockNode block =
              _engine.parse(src, options: opts).blocks.single as HtmlBlockNode;
          final ListNode list = block.resolvedBlocks.single as ListNode;
          expect(list.items, hasLength(1), reason: src);
          final ParagraphNode itemP =
              list.items.single.children.single as ParagraphNode;
          final StrongNode strong = itemP.children.single as StrongNode;
          final LinkNode link = strong.children.single as LinkNode;
          expect(link.destination, 'https://example.com', reason: src);
          expect(link.toPlainText(), 'x', reason: src);
          expect(
            htmlInheritedContextOf(itemP),
            const HtmlInheritedContext(
              wrappers: <HtmlWrapperEntry>[
                HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
                HtmlWrapperEntry(
                  kind: HtmlWrapperKind.link,
                  tagName: 'a',
                  destination: 'https://example.com',
                ),
              ],
            ),
            reason: src,
          );
        }
      },
    );

    // Mutation: restore the tag allow-list in `_appendInlineNode` (drops `bb`,
    // `cc`, `ii` anchors).
    test(
      'every kept inline element registers its id anchor under resolveHtml without duplicating after mergeLeading',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        final HtmlBlockNode block =
            _engine
                    .parse(
                      '<p>x <b id="bb">y</b> <code id="cc">z</code> '
                      '<img id="ii" src="a.png"></p>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        expect(_collectAnchors(block.resolvedBlocks), <String>[
          'bb',
          'cc',
          'ii',
        ]);

        final HtmlBlockNode moreTags =
            _engine
                    .parse(
                      '<p><strong id="s1">a</strong> <em id="e1">b</em> '
                      '<del id="d1">c</del> <sub id="sub1">d</sub> '
                      '<sup id="sup1">e</sup> <ins id="ins1">f</ins> '
                      '<q id="q1">g</q> <kbd id="k1">h</kbd></p>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        expect(_collectAnchors(moreTags.resolvedBlocks), <String>[
          's1',
          'e1',
          'd1',
          'sub1',
          'sup1',
          'ins1',
          'q1',
          'k1',
        ]);

        // mergeLeading emits the anchor on the leading clone and marks
        // anchorConsumed so the trailing block does not duplicate it.
        final HtmlBlockNode merged =
            _engine
                    .parse(
                      '<div>x <b id="bb">y<p>z</p></b></div>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        expect(_collectAnchors(merged.resolvedBlocks), <String>['bb']);
      },
    );

    // Mutation: drop `_hasActiveCodePreserveWrapper()` seeding in
    // `_normalizeHtmlInlines` (`<code><p>a  b</p></code>` collapses to `a b`).
    test(
      'distributed code and tt wrappers preserve inline whitespace while non-code wrappers collapse it',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();

        final HtmlBlockNode codeBlock =
            _engine
                    .parse(
                      '<div><code><p>a  b</p></code></div>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final ParagraphNode codePara =
            (codeBlock.resolvedBlocks.single as AlignedBlockNode)
                    .children
                    .single
                as ParagraphNode;
        expect(codePara.toPlainText(), 'a  b');

        final HtmlBlockNode ttBlock =
            _engine
                    .parse('<div><tt><p>a  b</p></tt></div>\n', options: opts)
                    .blocks
                    .single
                as HtmlBlockNode;
        final ParagraphNode ttPara =
            (ttBlock.resolvedBlocks.single as AlignedBlockNode).children.single
                as ParagraphNode;
        expect(ttPara.toPlainText(), 'a  b');

        final HtmlBlockNode boldBlock =
            _engine
                    .parse('<div><b><p>a  b</p></b></div>\n', options: opts)
                    .blocks
                    .single
                as HtmlBlockNode;
        final ParagraphNode boldPara =
            (boldBlock.resolvedBlocks.single as AlignedBlockNode)
                    .children
                    .single
                as ParagraphNode;
        expect(boldPara.toPlainText(), 'a b');
      },
    );
  });

  group('carried context, table heading slugs, and shared-owner pins', () {
    // Mutation: skip `TableNode` in `collectResolvedHtmlHeadingSlugs` (table
    // caption and cell heading slugs are omitted).
    test(
      'bolded header cell blocks, table caption/cell heading slugs, and heading rebinds carry context and slugs',
      () {
        const MarkdownOptions githubOpts = MarkdownOptions.github();
        final MarkdownOptions engineOpts = const MarkdownOptions.github()
            .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);

        // Distributed <b> around a table with a body <th> block cell exercises
        // `_boldBlockCellBlocks` and keeps HtmlInheritedContext on the block.
        final HtmlBlockNode boldTableHtml =
            _engine
                    .parse(
                      '<div><b><table><thead><tr><th>Col</th></tr></thead>'
                      '<tbody><tr><th><p>RowHead</p></th></tr></tbody>'
                      '</table></b></div>\n',
                      options: githubOpts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final TableNode boldTable =
            (boldTableHtml.resolvedBlocks.single as AlignedBlockNode)
                    .children
                    .single
                as TableNode;
        final ParagraphNode rowHeadPara =
            boldTable.rows.single.single.blocks.single as ParagraphNode;
        expect(
          htmlInheritedContextOf(rowHeadPara),
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
            ],
          ),
        );

        // Table caption + cell headings deduplicate in document order and
        // appear in `collectResolvedHtmlHeadingSlugs`.
        final MarkdownDocument tableHeadingDoc = _engine.parse(
          '<table><caption><h2>Same</h2></caption>'
          '<tr><td><h2>Same</h2></td></tr></table>\n',
          options: engineOpts,
        );
        final HtmlBlockNode tableHeadingHtml =
            tableHeadingDoc.blocks.single as HtmlBlockNode;
        final TableNode headingTable =
            tableHeadingHtml.resolvedBlocks.single as TableNode;
        final HeadingNode capHeading =
            headingTable.captions.single.single as HeadingNode;
        final HeadingNode cellHeading =
            headingTable.rows.single.single.blocks.single as HeadingNode;
        expect(capHeading.slug, 'same');
        expect(cellHeading.slug, 'same-1');
        expect(
          collectResolvedHtmlHeadingSlugs(
            rawPreResolvedHtmlFragment(tableHeadingHtml),
          ),
          <String?>['same', 'same-1'],
        );
        expect(
          tableHeadingDoc.outline
              .map((MarkdownOutlineItem o) => o.slug)
              .toList(),
          <String>['same', 'same-1'],
        );

        // Export writes each heading's own slug, in the table cell and on the
        // fostered and following headings.
        // Mutations: dropping `deferredCellHeadings` shifts `After`'s id to
        // `user-content-cell`; advancing eagerly instead of deferring to
        // `</table>` shifts `Fostered`'s id to `user-content-cell`.
        final MarkdownDocument fosterCellDoc = _engine.parse(
          '<table><tbody><tr><td><h2>Cell</h2></td></tr></tbody>'
          '<h2>Fostered</h2></table>\n'
          '<h2>After</h2>\n',
          options: githubOpts,
        );
        expect(
          fosterCellDoc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          <String>['fostered', 'cell', 'after'],
        );
        final String fosterCellHtml = fosterCellDoc.toHtml();
        expect(
          fosterCellHtml,
          contains('<h2 id="user-content-fostered">Fostered</h2>'),
        );
        expect(
          fosterCellHtml,
          contains('<td><h2 id="user-content-cell">Cell</h2></td>'),
        );
        expect(
          fosterCellHtml,
          contains('<h2 id="user-content-after">After</h2>'),
        );

        // `rebindCarriedHtmlFragmentHeadings` preserves HtmlInheritedContext
        // on rebuilt containers and headings.
        final HtmlBlockNode nestedHeadHtml =
            _engine
                    .parse(
                      '<div><b><div><h2>Title</h2></div></b></div>\n',
                      options: githubOpts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final ResolvedHtmlFragment origFrag = rawPreResolvedHtmlFragment(
          nestedHeadHtml,
        )!;
        final AlignedBlockNode origOuter =
            origFrag.blocks.single as AlignedBlockNode;
        final AlignedBlockNode origInner =
            origOuter.children.single as AlignedBlockNode;
        const HtmlInheritedContext expectedBold = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        expect(htmlInheritedContextOf(origInner), expectedBold);

        final ({ResolvedHtmlFragment fragment, bool allHeadingsSlugSafe})
        rebound = rebindCarriedHtmlFragmentHeadings(
          origFrag,
          options: githubOpts,
          headingsStable: false,
          obtainSlugBatch: HeadingSlugBatch.new,
          onHeadingCreated: () {},
        );
        expect(rebound.allHeadingsSlugSafe, isFalse);
        final AlignedBlockNode nextOuter =
            rebound.fragment.blocks.single as AlignedBlockNode;
        final AlignedBlockNode nextInner =
            nextOuter.children.single as AlignedBlockNode;
        final HeadingNode nextHead = nextInner.children.single as HeadingNode;
        expect(identical(nextInner, origInner), isFalse);
        expect(htmlInheritedContextOf(nextInner), expectedBold);
        expect(htmlInheritedContextOf(nextHead), expectedBold);
      },
    );

    test(
      'shared owners pin local vs document heading-slug recompute, whole-display-math detector, and skip-tag set',
      () {
        const MarkdownOptions githubOpts = MarkdownOptions.github();
        final MarkdownOptions engineOpts = const MarkdownOptions.github()
            .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);

        // 1. Local fragment slug resolution and document-level slug recompute
        // share `recomputeResolvedHtmlBlockSlugs`.
        const String headingSrc =
            '<h1>Head <table><tr><td>Cell</td></tr></table></h1>\n';
        final ResolvedHtmlFragment localFrag = parseHtmlBlockFragment(
          headingSrc,
          parentBlockId: 'b0',
          options: githubOpts,
        );
        final MarkdownDocument fullDoc = _engine.parse(
          headingSrc,
          options: githubOpts,
        );
        final ResolvedHtmlFragment docFrag = rawPreResolvedHtmlFragment(
          fullDoc.blocks.single as HtmlBlockNode,
        )!;
        expect(
          collectResolvedHtmlHeadingSlugs(localFrag),
          collectResolvedHtmlHeadingSlugs(docFrag),
        );
        expect(localFrag.headingBindings.single.path, <int>[0]);

        final List<MarkdownBlockNode> recomputed =
            recomputeResolvedHtmlBlockSlugs(
              localFrag.blocks,
              githubOpts,
              HeadingSlugGenerator(style: githubOpts.headingSlugStyle),
            );
        expect((recomputed.first as HeadingNode).slug, 'head-cell');

        // 2. Whole-display-math detection and construction share one rule
        // across table cells and blocks.
        final HtmlBlockNode tableMathHtml =
            _engine
                    .parse(
                      '<table><tr><td>  \$\$E = mc^2\$\$  </td>'
                      '<td>\$\$   \$\$</td></tr></table>\n',
                      options: githubOpts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final TableNode mathTable =
            tableMathHtml.resolvedBlocks.single as TableNode;
        final TableCellNode displayCell = mathTable.rows.single[0];
        final TableCellNode emptyMathCell = mathTable.rows.single[1];
        expect(displayCell.blocks.single, isA<MathBlockNode>());
        expect((displayCell.blocks.single as MathBlockNode).latex, 'E = mc^2');
        expect(emptyMathCell.blocks, isEmpty);
        expect(emptyMathCell.toPlainText(), r'$$ $$');

        // 3. `githubAutolinkSkipTags` is the single set suppressing raw-HTML
        // autolinks and dollar math.
        List<LinkNode> collectAutolinks(List<MarkdownBlockNode> blocks) {
          final List<LinkNode> found = <LinkNode>[];
          void walkInlines(List<MarkdownInlineNode> inlines) {
            for (final MarkdownInlineNode n in inlines) {
              switch (n) {
                case LinkNode():
                  if (n.isAutolink) {
                    found.add(n);
                  }
                  walkInlines(n.children);
                case StrongNode(:final List<MarkdownInlineNode> children):
                case EmphasisNode(:final List<MarkdownInlineNode> children):
                case StrikethroughNode(
                  :final List<MarkdownInlineNode> children,
                ):
                case HighlightNode(:final List<MarkdownInlineNode> children):
                case SubscriptNode(:final List<MarkdownInlineNode> children):
                case SuperscriptNode(:final List<MarkdownInlineNode> children):
                case KbdInlineNode(:final List<MarkdownInlineNode> children):
                case AbbrInlineNode(:final List<MarkdownInlineNode> children):
                case AnchorInlineNode(:final List<MarkdownInlineNode> children):
                  walkInlines(children);
                default:
                  break;
              }
            }
          }

          void walkBlocks(List<MarkdownBlockNode> list) {
            for (final MarkdownBlockNode b in list) {
              switch (b) {
                case ParagraphNode(:final List<MarkdownInlineNode> children):
                case HeadingNode(:final List<MarkdownInlineNode> children):
                  walkInlines(children);
                case AlignedBlockNode(:final List<MarkdownBlockNode> children):
                case BlockQuoteNode(:final List<MarkdownBlockNode> children):
                case DetailsBlockNode(:final List<MarkdownBlockNode> children):
                case FigureBlockNode(:final List<MarkdownBlockNode> children):
                  walkBlocks(children);
                case HtmlBlockNode():
                  walkBlocks(b.resolvedBlocks);
                default:
                  break;
              }
            }
          }

          walkBlocks(blocks);
          return found;
        }

        expect(githubAutolinkSkipTags, <String>{
          'a',
          'code',
          'pre',
          'tt',
          'kbd',
          'samp',
          'var',
        });
        for (final String skipTag in githubAutolinkSkipTags) {
          final String open = skipTag == 'a'
              ? '<a href="https://other.example">'
              : '<$skipTag>';
          final String src =
              '<div>$open https://example.com \$x\$ </$skipTag></div>\n';
          final HtmlBlockNode skipBlock =
              _engine.parse(src, options: engineOpts).blocks.single
                  as HtmlBlockNode;
          expect(
            _collectMathInlines(skipBlock.resolvedBlocks),
            isEmpty,
            reason: skipTag,
          );
          expect(
            collectAutolinks(skipBlock.resolvedBlocks),
            isEmpty,
            reason: skipTag,
          );
        }
        final HtmlBlockNode boldBoth =
            _engine
                    .parse(
                      '<div><b>https://example.com \$x\$</b></div>\n',
                      options: githubOpts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        expect(_collectMathInlines(boldBoth.resolvedBlocks), hasLength(1));
        final ParagraphNode boldBothP =
            (boldBoth.resolvedBlocks.single as AlignedBlockNode).children.single
                as ParagraphNode;
        expect(
          (boldBothP.children.single as StrongNode).children
              .whereType<LinkNode>()
              .single
              .destination,
          'https://example.com',
        );
      },
    );
  });

  group('dollar-math parity, readsGithubForms gate, and linearity', () {
    // Mutation: remove `isGithubUnescapedDollarAt(text, r.start - 1)` from
    // `findGithubRawHtmlDollarMath` (both inputs emit two math nodes instead
    // of one).
    test(
      'raw-HTML dollar scan matches inline parser after partially consumed dollar runs',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        for (final ({String text, List<String> expectedLatex}) row
            in <({String text, List<String> expectedLatex})>[
              (
                text: r'costs $5 and $10, $$y$$ inline',
                expectedLatex: <String>['10, '],
              ),
              (text: r'$a$$$b$$', expectedLatex: <String>['a']),
            ]) {
          final MarkdownDocument htmlDoc = _engine.parse(
            '<div>${row.text}</div>\n',
            options: opts,
          );
          final MarkdownDocument mdDoc = _engine.parse(
            '${row.text}\n',
            options: opts,
          );
          final List<String> htmlLatex = _collectMathInlines(
            htmlDoc.blocks,
          ).map((MathInlineNode m) => m.latex).toList();
          final List<String> mdLatex = _collectMathInlines(
            mdDoc.blocks,
          ).map((MathInlineNode m) => m.latex).toList();
          expect(htmlLatex, mdLatex, reason: row.text);
          expect(htmlLatex, row.expectedLatex, reason: row.text);
        }
      },
    );

    // Mutation: ignore `options.mathSyntax.readsGithubForms` in
    // `_canScanRawHtmlDollarMath` (engine mathSyntax emits math nodes).
    test(
      'raw-HTML dollar math respects options.mathSyntax.readsGithubForms',
      () {
        const MarkdownOptions engineMath = MarkdownOptions(
          resolveHtml: true,
          math: true,
          mathSyntax: MarkdownMathSyntax.engine,
        );
        const MarkdownOptions githubMath = MarkdownOptions.github();

        const String inlineSrc =
            r'<div>Inline $a + b$ and $$c^2$$</div>'
            '\n';
        final HtmlBlockNode engineInline =
            _engine.parse(inlineSrc, options: engineMath).blocks.single
                as HtmlBlockNode;
        expect(_collectMathInlines(engineInline.resolvedBlocks), isEmpty);
        expect(
          engineInline.resolvedBlocks.single.toPlainText(),
          r'Inline $a + b$ and $$c^2$$',
        );
        final HtmlBlockNode githubInline =
            _engine.parse(inlineSrc, options: githubMath).blocks.single
                as HtmlBlockNode;
        expect(_collectMathInlines(githubInline.resolvedBlocks), hasLength(2));

        const String displaySrc =
            r'<div>$$E = mc^2$$</div>'
            '\n';
        final HtmlBlockNode engineDisplay =
            _engine.parse(displaySrc, options: engineMath).blocks.single
                as HtmlBlockNode;
        final AlignedBlockNode engineDiv =
            engineDisplay.resolvedBlocks.single as AlignedBlockNode;
        expect(engineDiv.children.single, isA<ParagraphNode>());
        final HtmlBlockNode githubDisplay =
            _engine.parse(displaySrc, options: githubMath).blocks.single
                as HtmlBlockNode;
        final AlignedBlockNode githubDiv =
            githubDisplay.resolvedBlocks.single as AlignedBlockNode;
        expect(githubDiv.children.single, isA<MathBlockNode>());
      },
    );

    test(
      'dollar scan handles 20000 repeated dollar runs linearly without quadratic work',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        final String heavy = '<div>${r'$a ' * 20000}</div>\n';
        final HtmlBlockNode block =
            _engine.parse(heavy, options: opts).blocks.single as HtmlBlockNode;
        expect(_collectMathInlines(block.resolvedBlocks), isEmpty);
        final AlignedBlockNode div =
            block.resolvedBlocks.single as AlignedBlockNode;
        final ParagraphNode para = div.children.single as ParagraphNode;
        expect(para.children, hasLength(1));
        expect(para.children.single, isA<TextNode>());
      },
    );
  });

  group('all wrapper kinds and container distribution coverage', () {
    test(
      'every wrapper tag distributes its AST inline wrapper onto a distributed <p>',
      () {
        const MarkdownOptions githubOpts = MarkdownOptions.github();
        final MarkdownOptions engineOpts = const MarkdownOptions.github()
            .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);

        ParagraphNode distributedPara(String innerHtml, MarkdownOptions opts) {
          final HtmlBlockNode block =
              _engine
                      .parse('<div>$innerHtml</div>\n', options: opts)
                      .blocks
                      .single
                  as HtmlBlockNode;
          final AlignedBlockNode div =
              block.resolvedBlocks.single as AlignedBlockNode;
          return div.children.single as ParagraphNode;
        }

        // Bold: b, strong
        for (final String tag in <String>['b', 'strong']) {
          final ParagraphNode p = distributedPara(
            '<$tag><p>body</p></$tag>',
            githubOpts,
          );
          expect(p.children.single, isA<StrongNode>(), reason: tag);
          expect(p.toPlainText(), 'body', reason: tag);
          expect(
            htmlInheritedContextOf(p)?.wrappers.single.kind,
            HtmlWrapperKind.bold,
            reason: tag,
          );
        }

        // Italic: i, em, cite, dfn
        for (final ({String tag, MarkdownOptions opts}) row
            in <({String tag, MarkdownOptions opts})>[
              (tag: 'i', opts: githubOpts),
              (tag: 'em', opts: githubOpts),
              (tag: 'cite', opts: engineOpts),
              (tag: 'dfn', opts: engineOpts),
            ]) {
          final ParagraphNode p = distributedPara(
            '<${row.tag}><p>body</p></${row.tag}>',
            row.opts,
          );
          expect(p.children.single, isA<EmphasisNode>(), reason: row.tag);
          expect(p.toPlainText(), 'body', reason: row.tag);
          expect(
            htmlInheritedContextOf(p)?.wrappers.single.kind,
            HtmlWrapperKind.italic,
            reason: row.tag,
          );
        }

        // Underline: u, ins
        for (final ({String tag, MarkdownOptions opts}) row
            in <({String tag, MarkdownOptions opts})>[
              (tag: 'u', opts: engineOpts),
              (tag: 'ins', opts: githubOpts),
            ]) {
          final ParagraphNode p = distributedPara(
            '<${row.tag}><p>body</p></${row.tag}>',
            row.opts,
          );
          expect(p.children, hasLength(3), reason: row.tag);
          expect(
            (p.children[0] as RawHtmlInlineNode).html,
            '<${row.tag}>',
            reason: row.tag,
          );
          expect((p.children[1] as TextNode).text, 'body', reason: row.tag);
          expect(
            (p.children[2] as RawHtmlInlineNode).html,
            '</${row.tag}>',
            reason: row.tag,
          );
          expect(
            htmlInheritedContextOf(p)?.wrappers.single.kind,
            HtmlWrapperKind.underline,
            reason: row.tag,
          );
        }

        // Strikethrough: s, del, strike
        for (final String tag in <String>['s', 'del', 'strike']) {
          final ParagraphNode p = distributedPara(
            '<$tag><p>body</p></$tag>',
            githubOpts,
          );
          expect(p.children.single, isA<StrikethroughNode>(), reason: tag);
          expect(p.toPlainText(), 'body', reason: tag);
          expect(
            htmlInheritedContextOf(p)?.wrappers.single.kind,
            HtmlWrapperKind.strikethrough,
            reason: tag,
          );
        }

        // Highlight: mark
        final ParagraphNode markP = distributedPara(
          '<mark><p>body</p></mark>',
          engineOpts,
        );
        expect(markP.children.single, isA<HighlightNode>());
        expect(markP.toPlainText(), 'body');
        expect(htmlInheritedContextOf(markP)?.wrappers.single.tagName, 'mark');

        // Subscript & Superscript: sub, sup
        final ParagraphNode subP = distributedPara(
          '<sub><p>body</p></sub>',
          githubOpts,
        );
        expect(subP.children.single, isA<SubscriptNode>());
        expect(subP.toPlainText(), 'body');
        final ParagraphNode supP = distributedPara(
          '<sup><p>body</p></sup>',
          githubOpts,
        );
        expect(supP.children.single, isA<SuperscriptNode>());
        expect(supP.toPlainText(), 'body');

        // Raw-tag pair wrappers: small, q, samp, var, code, tt
        for (final ({String tag, MarkdownOptions opts}) row
            in <({String tag, MarkdownOptions opts})>[
              (tag: 'small', opts: engineOpts),
              (tag: 'q', opts: githubOpts),
              (tag: 'samp', opts: githubOpts),
              (tag: 'var', opts: githubOpts),
              (tag: 'code', opts: githubOpts),
              (tag: 'tt', opts: githubOpts),
            ]) {
          final ParagraphNode p = distributedPara(
            '<${row.tag}><p>body</p></${row.tag}>',
            row.opts,
          );
          expect(p.children, hasLength(3), reason: row.tag);
          expect(
            (p.children[0] as RawHtmlInlineNode).html,
            '<${row.tag}>',
            reason: row.tag,
          );
          expect((p.children[1] as TextNode).text, 'body', reason: row.tag);
          expect(
            (p.children[2] as RawHtmlInlineNode).html,
            '</${row.tag}>',
            reason: row.tag,
          );
          expect(
            htmlInheritedContextOf(p)?.wrappers.single.tagName,
            row.tag,
            reason: row.tag,
          );
        }

        // Link: a
        final ParagraphNode aP = distributedPara(
          '<a href="https://example.com"><p>body</p></a>',
          githubOpts,
        );
        final LinkNode aLink = aP.children.single as LinkNode;
        expect(aLink.destination, 'https://example.com');
        expect(aLink.toPlainText(), 'body');
        expect(
          htmlInheritedContextOf(aP)?.wrappers.single.kind,
          HtmlWrapperKind.link,
        );

        // Span: span
        final ParagraphNode spanP = distributedPara(
          '<span><p>body</p></span>',
          githubOpts,
        );
        expect((spanP.children.single as TextNode).text, 'body');
        expect(
          htmlInheritedContextOf(spanP)?.wrappers.single.kind,
          HtmlWrapperKind.span,
        );

        // Keycap: kbd
        final ParagraphNode kbdP = distributedPara(
          '<kbd><p>body</p></kbd>',
          githubOpts,
        );
        expect(kbdP.children.single, isA<KbdInlineNode>());
        expect(kbdP.toPlainText(), 'body');
        expect(
          htmlInheritedContextOf(kbdP)?.wrappers.single.kind,
          HtmlWrapperKind.kbd,
        );

        // Abbreviation: abbr (with title)
        final ParagraphNode abbrP = distributedPara(
          '<abbr title="Tip"><p>body</p></abbr>',
          engineOpts,
        );
        final AbbrInlineNode abbr = abbrP.children.single as AbbrInlineNode;
        expect(abbr.title, 'Tip');
        expect(abbr.toPlainText(), 'body');
        expect(htmlInheritedContextOf(abbrP)?.wrappers.single.tagName, 'abbr');

        // Font: stripped by sanitizer under resolveHtml, keeping inner text.
        final ParagraphNode fontP = distributedPara(
          '<font><p>body</p></font>',
          engineOpts,
        );
        expect((fontP.children.single as TextNode).text, 'body');
      },
    );

    test(
      'distributes active wrappers across list items, table cells, and heading groups',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();

        // List item
        final HtmlBlockNode listBlock =
            _engine
                    .parse(
                      '<div><b><ul><li>item</li></ul></b></div>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final ListNode list =
            (listBlock.resolvedBlocks.single as AlignedBlockNode)
                    .children
                    .single
                as ListNode;
        final ParagraphNode listP =
            list.items.single.children.single as ParagraphNode;
        expect(listP.children.single, isA<StrongNode>());
        expect(listP.toPlainText(), 'item');
        expect(
          htmlInheritedContextOf(listP)?.wrappers.single.kind,
          HtmlWrapperKind.bold,
        );

        // Table cell
        final HtmlBlockNode tableBlock =
            _engine
                    .parse(
                      '<div><i><table><tr><td>cell</td></tr></table></i></div>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final TableNode table =
            (tableBlock.resolvedBlocks.single as AlignedBlockNode)
                    .children
                    .single
                as TableNode;
        final TableCellNode cell = table.rows.single.single;
        expect(cell.children.single, isA<EmphasisNode>());
        expect(cell.toPlainText(), 'cell');
        expect(
          htmlInheritedContextOf(table)?.wrappers.single.kind,
          HtmlWrapperKind.italic,
        );

        // Heading group
        final HtmlBlockNode headingGroupBlock =
            _engine
                    .parse(
                      '<div><i><h1>Title <div>body</div></h1></i></div>\n',
                      options: opts,
                    )
                    .blocks
                    .single
                as HtmlBlockNode;
        final AlignedBlockNode outerDiv =
            headingGroupBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(outerDiv.children, hasLength(2));
        final HeadingNode head = outerDiv.children[0] as HeadingNode;
        expect(head.children.single, isA<EmphasisNode>());
        expect(head.toPlainText(), 'Title');
        expect(head.slug, 'title-body');
        expect(
          htmlInheritedContextOf(head),
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'i'),
            ],
            leadsHeadingGroup: true,
          ),
        );
        final AlignedBlockNode bodyDiv =
            outerDiv.children[1] as AlignedBlockNode;
        final ParagraphNode bodyP = bodyDiv.children.single as ParagraphNode;
        expect(bodyP.children.single, isA<EmphasisNode>());
        expect(bodyP.toPlainText(), 'body');
        expect(
          htmlInheritedContextOf(bodyDiv),
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'i'),
            ],
            headingLevel: 1,
            endsHeadingGroup: true,
          ),
        );
      },
    );
  });

  group('floated media in converted inline runs', () {
    List<String> describe(List<MarkdownInlineNode> inlines) => inlines
        .map(
          (MarkdownInlineNode n) => switch (n) {
            TextNode(:final String text) => 'text:$text',
            ImageNode(:final String? align) => 'img:$align',
            PictureInlineNode(:final String? align) => 'picture:$align',
            _ => n.runtimeType.toString(),
          },
        )
        .toList();

    // Mutations: drop the floated-media case from the content check that
    // keeps a converted inline run (the run holding only a floated image
    // emits no paragraph, and a heading group's leading floated image is
    // lost); call `walker.atom()` instead of `walker.mediaAtom(node.align)`
    // for an `ImageNode` or `PictureInlineNode` in the converter's
    // whitespace pass (the space after a floated image is kept).
    test(
      'a run holding only a floated image or picture keeps its paragraph, and white space collapses across it',
      () {
        const MarkdownOptions opts = MarkdownOptions.github();
        for (final (String source, List<String> expected)
            in <(String, List<String>)>[
              (
                '<div><img align="right" src="a.png"></div>\n',
                <String>['img:right'],
              ),
              (
                '<div> <img align="LEFT" src="a.png"> </div>\n',
                <String>['img:LEFT'],
              ),
              (
                '<div><picture><source media="(prefers-color-scheme: dark)" '
                    'srcset="d.png"><img align="left" src="a.png"></picture>'
                    '</div>\n',
                <String>['picture:left'],
              ),
              (
                '<div>a <img src="a.png" align="left"> b</div>\n',
                <String>['text:a ', 'img:left', 'text:b'],
              ),
              (
                '<div>a <img src="a.png" align="middle"> b</div>\n',
                <String>['text:a ', 'img:middle', 'text: b'],
              ),
            ]) {
          final HtmlBlockNode block =
              _engine.parse(source, options: opts).blocks.single
                  as HtmlBlockNode;
          final AlignedBlockNode div =
              block.resolvedBlocks.single as AlignedBlockNode;
          final ParagraphNode para = div.children.single as ParagraphNode;
          expect(describe(para.children), expected, reason: source);
        }

        const String headingSrc =
            '<h2><img align="left" src="a.png"><p>Body</p></h2>\n';
        final HtmlBlockNode headingBlock =
            _engine.parse(headingSrc, options: opts).blocks.single
                as HtmlBlockNode;
        final HeadingNode heading =
            headingBlock.resolvedBlocks.first as HeadingNode;
        expect(describe(heading.children), <String>['img:left']);
      },
    );
  });
}
