import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show AlignedBlockScope, rawAlignedScope;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_gap.dart'
    show BlockEdge, blockEdgeChain, marginTransparentAt;

typedef _EdgeCase = ({
  MarkdownBlockNode node,
  bool topTransparent,
  bool bottomTransparent,
});

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const MarkdownOptions githubOptions = MarkdownOptions.github();

  group('blockEdgeChain and marginTransparentAt', () {
    // Mutation: stop the chain at ListItemNode -> chain stops at 2 entries
    // instead of descending through the nested list to the leaf paragraph.
    test('descends through nested lists to the leaf paragraph at bottom', () {
      const ParagraphNode leaf = ParagraphNode(
        blockId: 'leaf',
        children: <MarkdownInlineNode>[TextNode('Nested tail')],
      );
      const ListItemNode nestedItem = ListItemNode(
        blockId: 'nested-item',
        children: <MarkdownBlockNode>[leaf],
      );
      const ListNode nestedList = ListNode(
        blockId: 'nested-list',
        ordered: false,
        tight: true,
        items: <ListItemNode>[nestedItem],
      );
      const ListItemNode outerItem = ListItemNode(
        blockId: 'outer-item',
        children: <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'lead',
            children: <MarkdownInlineNode>[TextNode('Lead')],
          ),
          nestedList,
        ],
      );
      const ListNode outerList = ListNode(
        blockId: 'outer-list',
        ordered: false,
        tight: true,
        items: <ListItemNode>[
          ListItemNode(
            blockId: 'first-item',
            children: <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'first-para',
                children: <MarkdownInlineNode>[TextNode('First')],
              ),
            ],
          ),
          outerItem,
        ],
      );

      final List<MarkdownBlockNode> bottomChain = blockEdgeChain(
        outerList,
        BlockEdge.bottom,
        showFrontmatter: false,
      );
      expect(bottomChain, <MarkdownBlockNode>[
        outerList,
        outerItem,
        nestedList,
        nestedItem,
        leaf,
      ]);

      final List<MarkdownBlockNode> topChain = blockEdgeChain(
        outerList,
        BlockEdge.top,
        showFrontmatter: false,
      );
      expect(topChain, hasLength(3));
      expect(topChain[0], same(outerList));
      expect(topChain[1], same(outerList.items.first));
      expect(topChain[2], same(outerList.items.first.children.first));
    });

    test('steps through HtmlBlockNode and AlignedBlockNode div to heading', () {
      final MarkdownDocument doc = engine.parse(
        '<div><h2>Heading</h2></div>',
        options: githubOptions,
      );
      expect(doc.blocks, hasLength(1));
      final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
      expect(htmlBlock.resolvedBlocks, hasLength(1));
      final AlignedBlockNode alignedDiv =
          htmlBlock.resolvedBlocks.single as AlignedBlockNode;
      expect(rawAlignedScope(alignedDiv), AlignedBlockScope.div);
      final HeadingNode heading = alignedDiv.children.single as HeadingNode;

      final List<MarkdownBlockNode> htmlChain = blockEdgeChain(
        htmlBlock,
        BlockEdge.top,
        showFrontmatter: false,
        fallbackOptions: githubOptions,
      );
      expect(htmlChain, <MarkdownBlockNode>[htmlBlock, alignedDiv, heading]);

      final List<MarkdownBlockNode> divChain = blockEdgeChain(
        alignedDiv,
        BlockEdge.top,
        showFrontmatter: false,
        fallbackOptions: githubOptions,
      );
      expect(divChain, <MarkdownBlockNode>[alignedDiv, heading]);
    });

    // Mutation: make DefinitionListNode transparent at BlockEdge.top -> top
    // chain fails by descending instead of stopping at [defList].
    test('DefinitionListNode is transparent at bottom and opaque at top', () {
      const ParagraphNode firstDef = ParagraphNode(
        blockId: 'def-first',
        children: <MarkdownInlineNode>[TextNode('First def')],
      );
      const ParagraphNode lastDef = ParagraphNode(
        blockId: 'def-last',
        children: <MarkdownInlineNode>[TextNode('Last def')],
      );
      const DefinitionListNode defList = DefinitionListNode(
        blockId: 'dl',
        groups: <DefinitionGroup>[
          DefinitionGroup(
            term: <MarkdownInlineNode>[TextNode('Term A')],
            definitions: <List<MarkdownBlockNode>>[
              <MarkdownBlockNode>[firstDef],
            ],
          ),
          DefinitionGroup(
            term: <MarkdownInlineNode>[TextNode('Term B')],
            definitions: <List<MarkdownBlockNode>>[
              <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'def-mid',
                  children: <MarkdownInlineNode>[TextNode('Mid def')],
                ),
                lastDef,
              ],
            ],
          ),
        ],
      );

      expect(marginTransparentAt(defList, BlockEdge.top), isFalse);
      expect(marginTransparentAt(defList, BlockEdge.bottom), isTrue);

      expect(
        blockEdgeChain(defList, BlockEdge.top, showFrontmatter: false),
        <MarkdownBlockNode>[defList],
      );
      expect(
        blockEdgeChain(defList, BlockEdge.bottom, showFrontmatter: false),
        <MarkdownBlockNode>[defList, lastDef],
      );
    });

    test(
      'FootnoteDefinitionNode is transparent at top and opaque at bottom',
      () {
        const ParagraphNode firstChild = ParagraphNode(
          blockId: 'fn-first',
          children: <MarkdownInlineNode>[TextNode('First note')],
        );
        const ParagraphNode lastChild = ParagraphNode(
          blockId: 'fn-last',
          children: <MarkdownInlineNode>[TextNode('Last note')],
        );
        const FootnoteDefinitionNode footnoteDef = FootnoteDefinitionNode(
          blockId: 'fn-def',
          label: '1',
          index: 1,
          children: <MarkdownBlockNode>[firstChild, lastChild],
        );

        expect(marginTransparentAt(footnoteDef, BlockEdge.top), isTrue);
        expect(marginTransparentAt(footnoteDef, BlockEdge.bottom), isFalse);

        expect(
          blockEdgeChain(footnoteDef, BlockEdge.top, showFrontmatter: false),
          <MarkdownBlockNode>[footnoteDef, firstChild],
        );
        expect(
          blockEdgeChain(footnoteDef, BlockEdge.bottom, showFrontmatter: false),
          <MarkdownBlockNode>[footnoteDef],
        );
      },
    );

    // Mutation: step to children.first instead of children[firstVisibleIndex]
    // -> chain lands on the visually empty anchor/empty paragraph instead of
    // skipping directly to the heading.
    test('skips leading and trailing visually empty blocks inside transparent containers', () {
      for (final String source in const <String>[
        '<div><p><a id="top"></a></p><h2>Heading</h2></div>',
        '<div><p></p><h2>Heading</h2></div>',
      ]) {
        final MarkdownDocument doc = engine.parse(
          source,
          options: githubOptions,
        );
        final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode alignedDiv =
            htmlBlock.resolvedBlocks.single as AlignedBlockNode;
        final HeadingNode heading = alignedDiv.children
            .whereType<HeadingNode>()
            .single;

        final List<MarkdownBlockNode> chain = blockEdgeChain(
          htmlBlock,
          BlockEdge.top,
          showFrontmatter: false,
          fallbackOptions: githubOptions,
        );
        expect(chain, <MarkdownBlockNode>[
          htmlBlock,
          alignedDiv,
          heading,
        ], reason: source);
      }

      final MarkdownDocument trailingDoc = engine.parse(
        '<div><p>Visible</p><p></p><p><a id="end"></a></p></div>',
        options: githubOptions,
      );
      final HtmlBlockNode trailingHtml =
          trailingDoc.blocks.single as HtmlBlockNode;
      final AlignedBlockNode trailingDiv =
          trailingHtml.resolvedBlocks.single as AlignedBlockNode;
      final ParagraphNode visiblePara =
          trailingDiv.children.first as ParagraphNode;
      expect(
        blockEdgeChain(
          trailingHtml,
          BlockEdge.bottom,
          showFrontmatter: false,
          fallbackOptions: githubOptions,
        ),
        <MarkdownBlockNode>[trailingHtml, trailingDiv, visiblePara],
      );
    });

    test(
      'classifies all 18 MarkdownBlockNode subtypes exhaustively at both edges',
      () {
        const ParagraphNode samplePara = ParagraphNode(
          blockId: 'sample-p',
          children: <MarkdownInlineNode>[TextNode('Sample')],
        );
        const ListItemNode sampleItem = ListItemNode(
          blockId: 'sample-li',
          children: <MarkdownBlockNode>[samplePara],
        );
        const FootnoteDefinitionNode sampleFootnote = FootnoteDefinitionNode(
          blockId: 'sample-fn',
          label: '1',
          index: 1,
          children: <MarkdownBlockNode>[samplePara],
        );
        final MarkdownDocument htmlDoc = engine.parse(
          '<div><p>Inner</p></div>',
          options: githubOptions,
        );
        final HtmlBlockNode sampleHtml = htmlDoc.blocks.single as HtmlBlockNode;

        final List<_EdgeCase> cases = <_EdgeCase>[
          (
            node: const ListNode(
              blockId: 'b-list',
              ordered: false,
              tight: true,
              items: <ListItemNode>[sampleItem],
            ),
            topTransparent: true,
            bottomTransparent: true,
          ),
          (node: sampleItem, topTransparent: true, bottomTransparent: true),
          (
            node: const AlignedBlockNode(
              blockId: 'b-aligned',
              alignment: TableAlignment.center,
              children: <MarkdownBlockNode>[samplePara],
            ),
            topTransparent: true,
            bottomTransparent: true,
          ),
          (node: sampleHtml, topTransparent: true, bottomTransparent: true),
          (
            node: const DefinitionListNode(
              blockId: 'b-dl',
              groups: <DefinitionGroup>[
                DefinitionGroup(
                  term: <MarkdownInlineNode>[TextNode('T')],
                  definitions: <List<MarkdownBlockNode>>[
                    <MarkdownBlockNode>[samplePara],
                  ],
                ),
              ],
            ),
            topTransparent: false,
            bottomTransparent: true,
          ),
          (
            node: sampleFootnote,
            topTransparent: true,
            bottomTransparent: false,
          ),
          (
            node: const FrontmatterNode(
              blockId: 'b-fm',
              frontmatter: MarkdownFrontmatter(raw: 'title: test'),
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const HeadingNode(
              blockId: 'b-h',
              level: 2,
              text: 'Heading',
              children: <MarkdownInlineNode>[TextNode('Heading')],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (node: samplePara, topTransparent: false, bottomTransparent: false),
          (
            node: const CodeBlockNode(blockId: 'b-code', literal: 'x = 1'),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const BlockQuoteNode(
              blockId: 'b-quote',
              children: <MarkdownBlockNode>[samplePara],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const AlertNode(
              blockId: 'b-alert',
              kind: AlertKind.note,
              title: 'Note',
              children: <MarkdownBlockNode>[samplePara],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const TableNode(
              blockId: 'b-table',
              alignments: <TableAlignment>[TableAlignment.left],
              headers: <TableCellNode>[
                TableCellNode(children: <MarkdownInlineNode>[TextNode('H')]),
              ],
              rows: <List<TableCellNode>>[
                <TableCellNode>[
                  TableCellNode(children: <MarkdownInlineNode>[TextNode('C')]),
                ],
              ],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const ThematicBreakNode(blockId: 'b-hr'),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const DetailsBlockNode(
              blockId: 'b-details',
              summary: 'More',
              initiallyOpen: true,
              children: <MarkdownBlockNode>[samplePara],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const FigureBlockNode(
              blockId: 'b-figure',
              children: <MarkdownBlockNode>[samplePara],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const MathBlockNode(blockId: 'b-math', latex: 'x^2'),
            topTransparent: false,
            bottomTransparent: false,
          ),
          (
            node: const FootnoteSectionNode(
              blockId: 'b-fn-section',
              definitions: <FootnoteDefinitionNode>[sampleFootnote],
            ),
            topTransparent: false,
            bottomTransparent: false,
          ),
        ];

        expect(cases, hasLength(18));
        final Set<Type> seenTypes = <Type>{};
        for (final _EdgeCase entry in cases) {
          seenTypes.add(entry.node.runtimeType);
          expect(
            marginTransparentAt(entry.node, BlockEdge.top),
            entry.topTransparent,
            reason: '${entry.node.runtimeType} top transparency',
          );
          expect(
            marginTransparentAt(entry.node, BlockEdge.bottom),
            entry.bottomTransparent,
            reason: '${entry.node.runtimeType} bottom transparency',
          );

          final List<MarkdownBlockNode> topChain = blockEdgeChain(
            entry.node,
            BlockEdge.top,
            showFrontmatter: false,
            fallbackOptions: githubOptions,
          );
          final List<MarkdownBlockNode> bottomChain = blockEdgeChain(
            entry.node,
            BlockEdge.bottom,
            showFrontmatter: false,
            fallbackOptions: githubOptions,
          );
          expect(
            topChain.length > 1,
            entry.topTransparent,
            reason: '${entry.node.runtimeType} top chain length',
          );
          expect(
            bottomChain.length > 1,
            entry.bottomTransparent,
            reason: '${entry.node.runtimeType} bottom chain length',
          );
        }
        expect(seenTypes, hasLength(18));
      },
    );
  });
}
