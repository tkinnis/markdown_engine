// Core float counting, document float host indices, cache reuse across
// incremental edits and container kinds, non-parser document construction,
// and HTML export `align` preservation.
//
// Each test names the mutation(s) that must turn it red.
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        createFrozenHtmlBlockNode,
        peekHtmlBlockFragment,
        rawPreResolvedHtmlFragment,
        resolveHtmlBlockFragment;
import 'package:markdown_engine/src/document.dart' show replaceDocumentBlocks;
import 'package:markdown_engine/src/float_hosts.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        debugHtmlFragmentParseCount,
        debugResetHtmlFragmentParseCount,
        debugResetTransientHtmlFragmentParseCount,
        debugTransientHtmlFragmentParseCount;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart'
    show debugResetStreamingCounters, debugStreamingFullParses;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();
const MarkdownOptions _github = MarkdownOptions.github();

MarkdownTextEdit _diffEdit(String oldText, String newText) {
  int prefix = 0;
  final int minLen = oldText.length < newText.length
      ? oldText.length
      : newText.length;
  while (prefix < minLen &&
      oldText.codeUnitAt(prefix) == newText.codeUnitAt(prefix)) {
    prefix++;
  }
  int oldEnd = oldText.length;
  int newEnd = newText.length;
  while (oldEnd > prefix &&
      newEnd > prefix &&
      oldText.codeUnitAt(oldEnd - 1) == newText.codeUnitAt(newEnd - 1)) {
    oldEnd--;
    newEnd--;
  }
  return MarkdownTextEdit(
    startOffset: prefix,
    oldEndOffset: oldEnd,
    newEndOffset: newEnd,
  );
}

void main() {
  group('host survival across edits and container kinds', () {
    // Mutation: key `_floatCountCache` on `block` instance identity instead of
    // `block.contentIdentity` (red: shifted suffix host re-walks, `incWalks`
    // becomes 2 instead of 1).
    test(
      'edit before a float host preserves host index with zero walks on shifted host',
      () {
        const String initial =
            'First paragraph.\n\n'
            'Second paragraph with <img align="right" src="a.png">.\n';
        const String updated =
            'Edited first paragraph.\n\n'
            'Second paragraph with <img align="right" src="a.png">.\n';

        final MarkdownDocument doc1 = _engine.parse(initial, options: _github);
        final (List<int> initialHosts, int initialWalks) =
            countFloatHostBlockWalks(() => floatHostIndicesOf(doc1));
        expect(initialHosts, <int>[1]);
        expect(initialWalks, 2);

        final IncrementalParseResult inc = _incremental.parseIncremental(
          updated,
          previousDocument: doc1,
          edit: _diffEdit(initial, updated),
          options: _github,
        );
        expect(fellBackToFullParse(inc), isFalse);
        expect(inc.reusedBlockCount, 1);
        expect(inc.reparsedBlockCount, 1);

        final MarkdownDocument full = _engine.parse(updated, options: _github);
        final (List<int> incHosts, int incWalks) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(inc.document),
        );
        expect(incHosts, <int>[1]);
        expect(incHosts, floatHostIndicesOf(full));
        expect(incWalks, 1);
      },
    );

    // Mutation: drop `rawPreResolvedHtmlFragment(block)` in the `HtmlBlockNode`
    // arm of `floatCountOf` (red: falls through to transient parse and
    // `debugTransientHtmlFragmentParseCount` becomes non-zero, or misses the
    // pre-resolved fragment).
    test('HTML block with float and heading survives heading-slug rebind', () {
      const String initial =
          'Intro.\n\n'
          '<img align="right" src="a.png">\n<h1>Heading</h1>\n';
      const String updated =
          '# Heading\n\n'
          '<img align="right" src="a.png">\n<h1>Heading</h1>\n';

      final MarkdownDocument doc1 = _engine.parse(initial, options: _github);
      expect(doc1.blocks[1], isA<HtmlBlockNode>());
      expect(floatHostIndicesOf(doc1), <int>[1]);

      final IncrementalParseResult inc = _incremental.parseIncremental(
        updated,
        previousDocument: doc1,
        edit: _diffEdit(initial, updated),
        options: _github,
      );
      expect(inc.document.blocks[1], isA<HtmlBlockNode>());
      final HtmlBlockNode rebound = inc.document.blocks[1] as HtmlBlockNode;
      expect(rawPreResolvedHtmlFragment(rebound), isNotNull);

      debugResetTransientHtmlFragmentParseCount();
      final List<int> incHosts = floatHostIndicesOf(inc.document);
      final MarkdownDocument full = _engine.parse(updated, options: _github);
      expect(incHosts, <int>[1]);
      expect(incHosts, floatHostIndicesOf(full));
      expect(debugTransientHtmlFragmentParseCount, 0);
    });

    // Mutation: skip `ListNode` or `ListItemNode` in `floatCountOf` (red:
    // returns `[]`), or do not cache per-item counts by `contentIdentity` (red:
    // unchanged sibling item walks again).
    test(
      'float in list item survives list rebuild and reuses unchanged item counts',
      () {
        const String initial =
            '- First item with <img align="left" src="a.png">\n'
            '- Second item\n';
        const String updated =
            '- First item with <img align="left" src="a.png">\n'
            '- Second item edited\n'
            '- Third item\n';

        final MarkdownDocument doc1 = _engine.parse(initial, options: _github);
        expect(doc1.blocks.single, isA<ListNode>());
        final ListNode originalList = doc1.blocks.single as ListNode;
        final (List<int> hosts1, int walks1) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(doc1),
        );
        expect(hosts1, <int>[0]);
        expect(walks1, 5);

        final IncrementalParseResult inc = _incremental.parseIncremental(
          updated,
          previousDocument: doc1,
          edit: _diffEdit(initial, updated),
          options: _github,
        );
        expect(inc.document.blocks.single, isA<ListNode>());
        final ListNode rebuiltList = inc.document.blocks.single as ListNode;
        expect(
          identical(
            rebuiltList.items[0].contentIdentity,
            originalList.items[0].contentIdentity,
          ),
          isTrue,
        );

        final (List<int> incHosts, int incWalks) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(inc.document),
        );
        expect(incHosts, <int>[0]);
        // Rebuilt ListNode (1) + edited item 1 and its paragraph (2) + added
        // item 2 and its paragraph (2); unchanged item 0 hits cache (0).
        expect(incWalks, 5);

        final ListItemNode unchangedItem = rebuiltList.items[0];
        final (int itemCount, int itemWalks) = countFloatHostBlockWalks(
          () => floatCountOf(unchangedItem, fallbackOptions: _github),
        );
        expect(itemCount, 1);
        expect(itemWalks, 0);
      },
    );

    // Mutation: skip `FootnoteSectionNode` or `FootnoteDefinitionNode` in
    // `floatCountOf` (red: returns `[]`).
    test('float inside footnote definition reports footnote section index', () {
      const String source =
          'Body text[^1].\n\n'
          '[^1]: <img align="left" src="a.png"> footnote text\n';
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      expect(doc.blocks.length, 2);
      expect(doc.blocks[1], isA<FootnoteSectionNode>());
      expect(floatHostIndicesOf(doc), <int>[1]);
      expect(hasFloatHosts(doc), isTrue);
      expect(floatCountOf(doc.blocks[1], fallbackOptions: doc.options), 1);
    });

    // Mutation: count a cell without the `resolveHtml` gate in
    // `tableCellFloatCountOf` (red: the cell counts 1 under options whose
    // `resolveHtml` is false, after a walk).
    test('a table cell counts the floats of its own content', () {
      const String pipeTable =
          '| A | B |\n'
          '| --- | --- |\n'
          '| <img align="left" src="a.png"> | cell |\n';
      final TableNode pipe =
          _engine.parse(pipeTable, options: _github).blocks.single as TableNode;
      final TableCellNode floated = pipe.rows.single.first;
      final TableCellNode plain = pipe.rows.single.last;

      // Under options whose `resolveHtml` is false a cell counts no float,
      // without a walk, whatever its nodes hold.
      final (int offCount, int offWalks) = countFloatHostBlockWalks(
        () => tableCellFloatCountOf(
          floated,
          fallbackOptions: const MarkdownOptions(),
        ),
      );
      expect(offCount, 0);
      expect(offWalks, 0);

      final (int count, int walks) = countFloatHostBlockWalks(
        () => tableCellFloatCountOf(floated, fallbackOptions: _github),
      );
      expect(count, 1);
      expect(walks, 1);
      // The count is kept with the cell's content: a second ask walks none.
      final (int again, int againWalks) = countFloatHostBlockWalks(
        () => tableCellFloatCountOf(
          pipe.rows.single.first,
          fallbackOptions: _github,
        ),
      );
      expect(again, 1);
      expect(againWalks, 0);
      expect(tableCellFloatCountOf(plain, fallbackOptions: _github), 0);
      expect(
        tableCellFloatCountOf(pipe.headers.first, fallbackOptions: _github),
        0,
      );
      // The table itself still projects no float.
      expect(floatCountOf(pipe, fallbackOptions: _github), 0);

      // A cell that holds blocks counts the floats of its blocks.
      const String blockTable =
          '<table><tr><td><p><img align="right" src="a.png"> text</p>'
          '<p>more</p></td><td>other</td></tr></table>\n';
      final HtmlBlockNode html =
          _engine.parse(blockTable, options: _github).blocks.single
              as HtmlBlockNode;
      final TableNode htmlTable = html.resolvedBlocks.single as TableNode;
      final List<TableCellNode> cells = <TableCellNode>[
        ...htmlTable.headers,
        for (final List<TableCellNode> row in htmlTable.rows) ...row,
      ];
      final TableCellNode blockCell = cells.singleWhere(
        (TableCellNode cell) => cell.blocks.isNotEmpty,
      );
      expect(tableCellFloatCountOf(blockCell, fallbackOptions: _github), 1);
      expect(
        cells
            .where((TableCellNode cell) => !identical(cell, blockCell))
            .map(
              (TableCellNode cell) =>
                  tableCellFloatCountOf(cell, fallbackOptions: _github),
            ),
        everyElement(0),
      );
    });

    // Mutation: walk `TableNode` cells or remove `TableNode` from the fast-0
    // check in `floatCountOf` (red: pipe/HTML tables report count 1 or walk > 0
    // blocks), or walk `entry.tableCaption` in `_countHtmlBlockFloats` (red:
    // entry-caption table reports count 1).
    test('tables contain their own floats and report count 0', () {
      const String gfmTable =
          '| A | B |\n'
          '| --- | --- |\n'
          '| <img align="left" src="a.png"> | cell |\n';
      final MarkdownDocument gfmDoc = _engine.parse(gfmTable, options: _github);
      expect(gfmDoc.blocks.single, isA<TableNode>());
      final (int gfmCount, int gfmWalks) = countFloatHostBlockWalks(
        () => floatCountOf(gfmDoc.blocks.single, fallbackOptions: _github),
      );
      expect(gfmCount, 0);
      expect(gfmWalks, 0);
      expect(floatHostIndicesOf(gfmDoc), isEmpty);
      expect(hasFloatHosts(gfmDoc), isFalse);

      const String htmlTable =
          '<table><tr><td><img align="right" src="a.png"></td></tr></table>\n';
      final MarkdownDocument htmlDoc = _engine.parse(
        htmlTable,
        options: _github,
      );
      expect(htmlDoc.blocks.single, isA<HtmlBlockNode>());
      expect(
        (htmlDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single,
        isA<TableNode>(),
      );
      expect(floatCountOf(htmlDoc.blocks.single, fallbackOptions: _github), 0);
      expect(floatHostIndicesOf(htmlDoc), isEmpty);
      expect(hasFloatHosts(htmlDoc), isFalse);

      // Under MarkdownHtmlTagSet.engine a table caption lives on the
      // TableNode, so a floated image in the caption is contained by the table
      // like a floated image in a cell.
      final MarkdownOptions engineTags = _github.copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      const String captionedTable =
          '<table><caption><img align="left" src="a.png">Cap</caption>'
          '<tr><td>cell</td></tr></table>\n';
      final MarkdownDocument captionedDoc = _engine.parse(
        captionedTable,
        options: engineTags,
      );
      final HtmlBlockNode captionedBlock =
          captionedDoc.blocks.single as HtmlBlockNode;
      expect(captionedBlock.resolvedBlocks, hasLength(1));
      final TableNode captionedTableNode =
          captionedBlock.resolvedBlocks.single as TableNode;
      expect(captionedTableNode.captions, hasLength(1));
      expect(floatHostIndicesOf(captionedDoc), isEmpty);

      // The block budget does not move a caption out of its table.
      final MarkdownOptions singleBlockEngineTags = engineTags.copyWith(
        budgets: const MarkdownBudgets(maxHtmlBlocks: 1),
      );
      final MarkdownDocument singleBlockDoc = _engine.parse(
        captionedTable,
        options: singleBlockEngineTags,
      );
      final HtmlBlockNode singleBlock =
          singleBlockDoc.blocks.single as HtmlBlockNode;
      expect(
        floatCountOf(singleBlock, fallbackOptions: singleBlockEngineTags),
        0,
      );
      expect(floatHostIndicesOf(singleBlockDoc), isEmpty);
    });

    // Mutation: test `node.align != null` instead of `floatSideOf(node.align) != null`
    // (red: non-floating align values count as floats), or omit any inline or
    // block container arm in `floatCountOf` / `_countInlineFloats` (red: that
    // container reports 0).
    test(
      'inline wrappers, container blocks, and non-floating align values',
      () {
        // PictureInlineNode with dark media query and float align.
        final MarkdownDocument picDoc = _engine.parse(
          'Lead <picture><source media="(prefers-color-scheme: dark)" '
          'srcset="dark.png"><img align="right" src="a.png"></picture>\n',
          options: _github,
        );
        expect(picDoc.blocks.single, isA<ParagraphNode>());
        final ParagraphNode picPara = picDoc.blocks.single as ParagraphNode;
        expect(picPara.children.whereType<PictureInlineNode>(), hasLength(1));
        expect(floatCountOf(picDoc.blocks.single, fallbackOptions: _github), 1);
        expect(floatHostIndicesOf(picDoc), <int>[0]);

        // Linked image and nested inline wrappers.
        final MarkdownDocument linkDoc = _engine.parse(
          '[<img align="left" src="a.png">](https://example.org)\n',
          options: _github,
        );
        expect(
          floatCountOf(linkDoc.blocks.single, fallbackOptions: _github),
          1,
        );

        final MarkdownDocument inlineWrappersDoc = _engine.parse(
          '*<img align="left" src="a.png">* '
          '**<img align="right" src="b.png">** '
          '~~<img align="LEFT" src="c.png">~~ '
          '<kbd><img align="RIGHT" src="d.png"></kbd>\n',
          options: _github,
        );
        expect(
          floatCountOf(
            inlineWrappersDoc.blocks.single,
            fallbackOptions: _github,
          ),
          4,
        );

        // Remaining inline container kinds constructed directly.
        const ImageNode floatedImg = ImageNode(
          destination: 'a.png',
          alt: '',
          align: 'left',
        );
        final ParagraphNode directWrappers = ParagraphNode(
          blockId: 'p-wrap',
          children: const <MarkdownInlineNode>[
            HighlightNode(children: <MarkdownInlineNode>[floatedImg]),
            SubscriptNode(children: <MarkdownInlineNode>[floatedImg]),
            SuperscriptNode(children: <MarkdownInlineNode>[floatedImg]),
            AbbrInlineNode(
              title: 'T',
              children: <MarkdownInlineNode>[floatedImg],
            ),
            AnchorInlineNode('id', children: <MarkdownInlineNode>[floatedImg]),
          ],
        );
        expect(floatCountOf(directWrappers, fallbackOptions: _github), 5);

        // Details summary and body floats.
        final MarkdownDocument detailsSummaryDoc = _engine.parse(
          '<details><summary><img align="right" src="a.png">Sum</summary>\n\n'
          'Body\n\n</details>\n',
          options: _github,
        );
        expect(detailsSummaryDoc.blocks.single, isA<DetailsBlockNode>());
        expect(
          floatCountOf(
            detailsSummaryDoc.blocks.single,
            fallbackOptions: _github,
          ),
          1,
        );

        final MarkdownDocument detailsBodyDoc = _engine.parse(
          '<details><summary>Sum</summary>\n\n'
          '<img align="left" src="a.png">\n\n</details>\n',
          options: _github,
        );
        expect(
          floatCountOf(detailsBodyDoc.blocks.single, fallbackOptions: _github),
          1,
        );

        // AlignedBlockNode (multi-line div and inline-HTML div).
        final MarkdownDocument alignedDoc = _engine.parse(
          '<div align="center">\n\n<img align="left" src="a.png">\n\n</div>\n',
          options: _github,
        );
        expect(alignedDoc.blocks.single, isA<AlignedBlockNode>());
        expect(
          floatCountOf(alignedDoc.blocks.single, fallbackOptions: _github),
          1,
        );

        final MarkdownDocument inlineDivDoc = _engine.parse(
          '<div align="center"><img align="left" src="a.png"></div>\n',
          options: _github,
        );
        expect(floatHostIndicesOf(inlineDivDoc), <int>[0]);

        // Definition list (HTML <dl> under .github() and Markdown DL under
        // resolveHtml: true).
        final MarkdownDocument htmlDlDoc = _engine.parse(
          '<dl><dt><img align="left" src="a.png"></dt><dd>d</dd></dl>\n',
          options: _github,
        );
        expect(floatHostIndicesOf(htmlDlDoc), <int>[0]);

        const MarkdownOptions dlOptions = MarkdownOptions(resolveHtml: true);
        final MarkdownDocument mdDlDoc = _engine.parse(
          'Term <img align="left" src="a.png">\n'
          ': Body <img align="right" src="b.png">\n',
          options: dlOptions,
        );
        expect(mdDlDoc.blocks.single, isA<DefinitionListNode>());
        expect(
          floatCountOf(mdDlDoc.blocks.single, fallbackOptions: dlOptions),
          2,
        );

        // FigureBlockNode under MarkdownHtmlTagSet.engine (body + caption).
        final MarkdownOptions engineTags = _github.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        final MarkdownDocument figureDoc = _engine.parse(
          '<figure>\n\n'
          '<img align="left" src="a.png">\n\n'
          '<figcaption><img align="right" src="b.png">Cap</figcaption>\n\n'
          '</figure>\n',
          options: engineTags,
        );
        expect(figureDoc.blocks.single, isA<FigureBlockNode>());
        expect(
          floatCountOf(figureDoc.blocks.single, fallbackOptions: engineTags),
          2,
        );

        // BlockQuote, Alert, and Heading.
        final MarkdownDocument quoteDoc = _engine.parse(
          '> <img align="left" src="a.png">\n',
          options: _github,
        );
        expect(quoteDoc.blocks.single, isA<BlockQuoteNode>());
        expect(
          floatCountOf(quoteDoc.blocks.single, fallbackOptions: _github),
          1,
        );

        final MarkdownDocument alertDoc = _engine.parse(
          '> [!NOTE]\n> <img align="right" src="a.png">\n',
          options: _github,
        );
        expect(alertDoc.blocks.single, isA<AlertNode>());
        expect(
          floatCountOf(alertDoc.blocks.single, fallbackOptions: _github),
          1,
        );

        final MarkdownDocument headingDoc = _engine.parse(
          '# Title <img align="right" src="a.png">\n',
          options: _github,
        );
        expect(headingDoc.blocks.single, isA<HeadingNode>());
        expect(
          floatCountOf(headingDoc.blocks.single, fallbackOptions: _github),
          1,
        );

        // Non-floating align values never count as floats.
        final MarkdownDocument nonFloatDoc = _engine.parse(
          'a <img align="middle" src="1.png"> '
          '<img align="center" src="2.png"> '
          '<img align="top" src="3.png"> '
          '<img align="bottom" src="4.png"> '
          '<img align="baseline" src="5.png"> '
          '<img align="absbottom" src="6.png"> '
          '<img align="absmiddle" src="7.png"> '
          '<img align="foo" src="8.png"> '
          '<img align="" src="9.png"> '
          '<img align=" left " src="10.png">\n',
          options: _github,
        );
        expect(
          floatCountOf(nonFloatDoc.blocks.single, fallbackOptions: _github),
          0,
        );
        expect(floatHostIndicesOf(nonFloatDoc), isEmpty);
        expect(hasFloatHosts(nonFloatDoc), isFalse);
      },
    );

    // Mutation: change `sum +=` to `sum = max(sum, ...)` in `_sumBlockFloats`
    // (red: returns 1 instead of 2).
    test('container with two float hosts sums counts across child blocks', () {
      final MarkdownDocument quoteDoc = _engine.parse(
        '> a <img align="left" src="a.png">\n>\n'
        '> b <img align="right" src="b.png">\n',
        options: _github,
      );
      expect(quoteDoc.blocks.single, isA<BlockQuoteNode>());
      final BlockQuoteNode quote = quoteDoc.blocks.single as BlockQuoteNode;
      expect(quote.children, hasLength(2));
      expect(floatCountOf(quote, fallbackOptions: _github), 2);
    });

    // Mutation: recurse into `node.children` inside the `ImageNode` arm of
    // `_countInlineFloats` (red: returns 1 instead of 0).
    test('floated image inside another image alt children does not count', () {
      final MarkdownDocument doc = _engine.parse(
        '![<img align=left src="x.png">](y.png)\n',
        options: _github,
      );
      expect(doc.blocks.single, isA<ParagraphNode>());
      final ParagraphNode para = doc.blocks.single as ParagraphNode;
      expect(para.children.single, isA<ImageNode>());
      final ImageNode outer = para.children.single as ImageNode;
      expect(outer.align, isNull);
      expect(outer.children.single, isA<ImageNode>());
      expect((outer.children.single as ImageNode).align, 'left');
      expect(floatCountOf(para, fallbackOptions: _github), 0);
      expect(floatHostIndicesOf(doc), isEmpty);
      expect(hasFloatHosts(doc), isFalse);
    });

    // Mutations: `break` after the first matching block in `floatHostIndicesOf`
    // (red: returns `[0]` instead of `[0, 2]` / `[0, 2, 4]`), iterate in
    // reverse (red: returns `[2, 0]` / `[4, 2, 0]`), or return the list
    // without `List.unmodifiable` (red: `.add(9)` succeeds instead of throwing
    // `UnsupportedError`).
    test(
      'floatHostIndicesOf returns ascending unmodifiable indices for multi-host documents',
      () {
        final MarkdownDocument twoHostDoc = _engine.parse(
          'First <img align="left" src="a.png">\n\n'
          'Float-free middle paragraph.\n\n'
          'Third <img align="right" src="b.png">\n',
          options: _github,
        );
        expect(twoHostDoc.blocks, hasLength(3));
        expect(floatHostIndicesOf(twoHostDoc), <int>[0, 2]);
        expect(
          () => floatHostIndicesOf(twoHostDoc).add(9),
          throwsUnsupportedError,
        );

        final MarkdownDocument threeHostDoc = _engine.parse(
          'First <img align="left" src="a.png">\n\n'
          'Plain one.\n\n'
          'Third <img align="right" src="b.png">\n\n'
          'Plain two.\n\n'
          'Fifth <img align="LEFT" src="c.png">\n',
          options: _github,
        );
        expect(threeHostDoc.blocks, hasLength(5));
        final List<int> firstRead = floatHostIndicesOf(threeHostDoc);
        expect(firstRead, <int>[0, 2, 4]);
        expect(() => firstRead.add(9), throwsUnsupportedError);
        final List<int> cachedRead = floatHostIndicesOf(threeHostDoc);
        expect(cachedRead, <int>[0, 2, 4]);
        expect(() => cachedRead.add(9), throwsUnsupportedError);
      },
    );

    // Mutations: return stale cached `floatHostIndicesOf` across incremental
    // versions, miss a container rebuild, or corrupt `floatHostIndicesOf`
    // iteration/ordering (red: diverges from the per-block `floatCountOf`
    // oracle on the fresh parse).
    test(
      '500-edit seeded incremental fuzz matches fresh parse on every step',
      () {
        const List<String> pool = <String>[
          'Plain paragraph text.',
          'Lead <img align="left" src="a.png"> text.',
          'Right <img align="right" src="b.png"> text.',
          'Middle <img align="middle" src="c.png"> text.',
          'Upper <img align="LEFT" src="d.png"> text.',
          '# Heading',
          '## Heading <img align="right" src="h.png">',
          '- item one\n- item two <img align="left" src="l.png">',
          '- plain a\n- plain b',
          '> Quote <img align="right" src="q.png">',
          '> [!NOTE]\n> Alert <img align="left" src="al.png">',
          '<details><summary><img align="right" src="s.png">Sum</summary>\n\nBody\n\n</details>',
          '<img align="right" src="hb.png">\n<h1>Heading</h1>',
          '<div><img align="left" src="dv.png"></div>',
          '| H1 | H2 |\n| --- | --- |\n| <img align="left" src="tb.png"> | v |',
          '<table><tr><td><img align="right" src="ht.png"></td></tr></table>',
          'Footnote ref[^f1].\n\n[^f1]: <img align="left" src="fn.png"> note',
          '```dart\nfinal int x = 1;\n```',
          '---',
        ];

        final math.Random rng = math.Random(0x5F10A7);
        final List<String> segments = List<String>.generate(
          8,
          (int i) => pool[rng.nextInt(pool.length)],
        );
        String source = '${segments.join('\n\n')}\n';
        MarkdownDocument doc = _engine.parse(source, options: _github);

        for (int step = 0; step < 500; step++) {
          final int op = rng.nextInt(4);
          if (op == 0 && segments.length < 16) {
            segments.insert(
              rng.nextInt(segments.length + 1),
              pool[rng.nextInt(pool.length)],
            );
          } else if (op == 1 && segments.length > 2) {
            segments.removeAt(rng.nextInt(segments.length));
          } else if (op == 2) {
            segments[rng.nextInt(segments.length)] =
                pool[rng.nextInt(pool.length)];
          } else {
            final int idx = rng.nextInt(segments.length);
            segments[idx] = '${segments[idx]} edit$step';
          }
          final String nextSource = '${segments.join('\n\n')}\n';
          final IncrementalParseResult inc = _incremental.parseIncremental(
            nextSource,
            previousDocument: doc,
            edit: _diffEdit(source, nextSource),
            options: _github,
          );
          final MarkdownDocument full = _engine.parse(
            nextSource,
            options: _github,
          );
          final List<int> oracle = <int>[
            for (int i = 0; i < full.blocks.length; i++)
              if (floatCountOf(full.blocks[i], fallbackOptions: _github) > 0) i,
          ];
          expect(
            floatHostIndicesOf(inc.document),
            oracle,
            reason: 'incremental mismatch at fuzz step $step',
          );
          expect(
            floatHostIndicesOf(full),
            oracle,
            reason: 'full parse mismatch at fuzz step $step',
          );
          expect(
            hasFloatHosts(inc.document),
            oracle.isNotEmpty,
            reason: 'hasFloatHosts incremental mismatch at fuzz step $step',
          );
          expect(
            hasFloatHosts(full),
            oracle.isNotEmpty,
            reason: 'hasFloatHosts full parse mismatch at fuzz step $step',
          );
          source = nextSource;
          doc = inc.document;
        }
      },
    );
  });

  group('zero cost on default options and float-free resolved documents', () {
    // Mutation: omit the `!fallbackOptions.resolveHtml` or
    // `!document.options.resolveHtml` early exit (red: walks > 0 blocks).
    test(
      'default options walk zero blocks on 5,000-line document with aligned image',
      () {
        final StringBuffer buf = StringBuffer()
          ..writeln('<img align="left" src="a.png"> lead')
          ..writeln();
        for (int i = 0; i < 2499; i++) {
          buf
            ..writeln('Paragraph number $i.')
            ..writeln();
        }
        final MarkdownDocument doc = _engine.parse(buf.toString());
        expect(doc.options.resolveHtml, isFalse);

        final (List<int> hosts, int walks) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(doc),
        );
        expect(hosts, isEmpty);
        expect(walks, 0);
        expect(hasFloatHosts(doc), isFalse);

        final (int count, int blockWalks) = countFloatHostBlockWalks(
          () => floatCountOf(
            doc.blocks.first,
            fallbackOptions: const MarkdownOptions(),
          ),
        );
        expect(count, 0);
        expect(blockWalks, 0);
      },
    );

    // Mutation: omit `_documentFloatHostsCache` (red: repeated calls return
    // distinct list instances on a host document), or omit `_floatCountCache`
    // (red: incremental 1-paragraph edit walks ~2,500 blocks instead of < 10).
    test(
      '5,000-line float-free github document caches indices and block counts across edits',
      () {
        final List<String> paragraphs = List<String>.generate(
          2500,
          (int i) => 'Paragraph $i with *emphasis* and plain text.',
        );
        final String source = '${paragraphs.join('\n\n')}\n';
        final MarkdownDocument doc = _engine.parse(source, options: _github);
        expect(doc.blocks.length, 2500);

        final (List<int> firstHosts, int firstWalks) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(doc),
        );
        expect(firstHosts, isEmpty);
        expect(firstWalks, 2500);

        final (List<int> secondHosts, int secondWalks) =
            countFloatHostBlockWalks(() => floatHostIndicesOf(doc));
        expect(secondHosts, isEmpty);
        expect(secondWalks, 0);

        // Verify document-level cache identity on a non-empty host list.
        final MarkdownDocument hostDoc = _engine.parse(
          'Lead <img align="left" src="a.png">\n',
          options: _github,
        );
        final List<int> h1 = floatHostIndicesOf(hostDoc);
        final List<int> h2 = floatHostIndicesOf(hostDoc);
        expect(identical(h1, h2), isTrue);

        // Incremental 1-paragraph edit walks only the reparsed window.
        paragraphs[1250] = 'Edited middle paragraph with plain text.';
        final String updated = '${paragraphs.join('\n\n')}\n';
        final IncrementalParseResult inc = _incremental.parseIncremental(
          updated,
          previousDocument: doc,
          edit: _diffEdit(source, updated),
          options: _github,
        );
        expect(fellBackToFullParse(inc), isFalse);

        final (List<int> incHosts, int incWalks) = countFloatHostBlockWalks(
          () => floatHostIndicesOf(inc.document),
        );
        expect(incHosts, isEmpty);
        expect(incWalks, lessThan(10));
      },
    );

    // Mutation: omit the options check on `_floatCountCache` (red: a second
    // `resolveHtml: true` options value returns the stale cached count `1`
    // instead of `0`).
    test(
      'options mismatch on floatCountOf recomputes instead of returning stale cache',
      () {
        // Non-const instance so `Expando` caches on `contentIdentity`.
        final HtmlBlockNode htmlBlock = HtmlBlockNode(
          blockId: 'h0',
          literal: '<img align="right" src="a.png">',
        );
        const MarkdownOptions zeroBudgetGithub = MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlBlocks: 0),
        );

        expect(floatCountOf(htmlBlock, fallbackOptions: _github), 1);
        expect(
          floatCountOf(htmlBlock, fallbackOptions: const MarkdownOptions()),
          0,
        );
        expect(floatCountOf(htmlBlock, fallbackOptions: zeroBudgetGithub), 0);
        expect(floatCountOf(htmlBlock, fallbackOptions: _github), 1);
      },
    );

    // Mutation: restore the `resolveHtml` fast-0 guard on `fallbackOptions`
    // only instead of the block's effective options (red: `walks` becomes 1
    // instead of 0).
    test(
      'default-parsed HTML block queried with github fallback returns 0 with zero walks',
      () {
        final MarkdownDocument doc = _engine.parse(
          '<div><img align="right" src="a.png"></div>\n',
          options: const MarkdownOptions(),
        );
        expect(doc.blocks.single, isA<HtmlBlockNode>());
        final (int count, int walks) = countFloatHostBlockWalks(
          () => floatCountOf(doc.blocks.single, fallbackOptions: _github),
        );
        expect(count, 0);
        expect(walks, 0);
      },
    );

    // Mutation: replace `htmlBlockResolutionOptions(block, fallbackOptions)`
    // with plain `fallbackOptions` in `floatCountOf` (red: default-parsed HTML
    // block queried with `_github` returns 1 instead of 0, and `.github()`-
    // parsed HTML block queried with default options returns 0 instead of 1).
    test(
      'HtmlBlockNode own parse options override fallbackOptions in both directions',
      () {
        const String html = '<div><img align="right" src="a.png"></div>\n';
        final MarkdownDocument defaultDoc = _engine.parse(
          html,
          options: const MarkdownOptions(),
        );
        expect(defaultDoc.blocks.single, isA<HtmlBlockNode>());
        expect(
          floatCountOf(defaultDoc.blocks.single, fallbackOptions: _github),
          0,
        );

        final MarkdownDocument ghDoc = _engine.parse(html, options: _github);
        expect(ghDoc.blocks.single, isA<HtmlBlockNode>());
        expect(
          floatCountOf(
            ghDoc.blocks.single,
            fallbackOptions: const MarkdownOptions(),
          ),
          1,
        );
      },
    );

    // Mutation: key `_floatCountCache` on `fallbackOptions` instead of the
    // effective options (red: reconciling between hand-built and default-parsed
    // HTML blocks returns stale 1 or stale 0 across shared `contentIdentity`,
    // and querying a `.github()`-parsed HTML block with default fallback then
    // `_github` misses the cache and walks again).
    test(
      'reconciled HTML block counts follow effective options across shared contentIdentity',
      () {
        const String htmlSource =
            '<div><img align="right" src="a.png"></div>\n';

        // Direction A: hand-built block queried under _github (1) reconciled
        // onto a default-parsed block (own options have resolveHtml: false -> 0).
        final MarkdownDocument defaultDocA = _engine.parse(
          htmlSource,
          options: const MarkdownOptions(),
        );
        expect(defaultDocA.blocks.single, isA<HtmlBlockNode>());
        final HtmlBlockNode defaultBlockA =
            defaultDocA.blocks.single as HtmlBlockNode;
        final HtmlBlockNode handBuiltA = HtmlBlockNode(
          blockId: 'hand-a',
          blockType: defaultBlockA.blockType,
          literal: defaultBlockA.literal,
        );
        final MarkdownDocument handBuiltDocA = MarkdownDocument(
          source: '',
          options: _github,
          blocks: <MarkdownBlockNode>[handBuiltA],
        );
        expect(floatCountOf(handBuiltA, fallbackOptions: _github), 1);

        final MarkdownDocument reboundDocA = reconcileBlockIds(
          handBuiltDocA,
          defaultDocA,
        );
        final HtmlBlockNode reboundBlockA =
            reboundDocA.blocks.single as HtmlBlockNode;
        expect(
          identical(reboundBlockA.contentIdentity, handBuiltA.contentIdentity),
          isTrue,
        );
        expect(floatCountOf(reboundBlockA, fallbackOptions: _github), 0);

        // Direction B: default-parsed block queried under _github (0)
        // reconciled onto a hand-built block (options null, fallback _github -> 1).
        final MarkdownDocument defaultDocB = _engine.parse(
          htmlSource,
          options: const MarkdownOptions(),
        );
        final HtmlBlockNode defaultBlockB =
            defaultDocB.blocks.single as HtmlBlockNode;
        expect(floatCountOf(defaultBlockB, fallbackOptions: _github), 0);

        final HtmlBlockNode handBuiltB = HtmlBlockNode(
          blockId: 'hand-b',
          blockType: defaultBlockB.blockType,
          literal: defaultBlockB.literal,
        );
        final MarkdownDocument handBuiltDocB = MarkdownDocument(
          source: '',
          options: _github,
          blocks: <MarkdownBlockNode>[handBuiltB],
        );
        final MarkdownDocument reboundDocB = reconcileBlockIds(
          defaultDocB,
          handBuiltDocB,
        );
        final HtmlBlockNode reboundBlockB =
            reboundDocB.blocks.single as HtmlBlockNode;
        expect(
          identical(
            reboundBlockB.contentIdentity,
            defaultBlockB.contentIdentity,
          ),
          isTrue,
        );
        expect(floatCountOf(reboundBlockB, fallbackOptions: _github), 1);

        // Cache key uses effective options: a .github()-parsed block queried
        // with default fallback caches under its own _github options, so a
        // follow-up query with _github hits the cache with 0 walks.
        final MarkdownDocument ghDoc = _engine.parse(
          htmlSource,
          options: _github,
        );
        final HtmlBlockNode ghBlock = ghDoc.blocks.single as HtmlBlockNode;
        expect(
          floatCountOf(ghBlock, fallbackOptions: const MarkdownOptions()),
          1,
        );
        final (int cachedCount, int cachedWalks) = countFloatHostBlockWalks(
          () => floatCountOf(ghBlock, fallbackOptions: _github),
        );
        expect(cachedCount, 1);
        expect(cachedWalks, 0);
      },
    );

    // Mutation: remove any of `FrontmatterNode`, `CodeBlockNode`,
    // `ThematicBreakNode`, or `MathBlockNode` from the fast-0 guard in
    // `floatCountOf` (red: walk count for that kind becomes 1 instead of 0).
    test(
      'frontmatter, code, thematic break, and math blocks fast-exit with zero walks',
      () {
        const String source =
            '---\n'
            'title: Doc\n'
            '---\n'
            '\n'
            '```dart\n'
            'final int x = 1;\n'
            '```\n'
            '\n'
            '---\n'
            '\n'
            r'$$'
            '\n'
            'x + y\n'
            r'$$'
            '\n';
        final MarkdownDocument doc = _engine.parse(source, options: _github);
        expect(doc.blocks, hasLength(4));
        expect(doc.blocks[0], isA<FrontmatterNode>());
        expect(doc.blocks[1], isA<CodeBlockNode>());
        expect(doc.blocks[2], isA<ThematicBreakNode>());
        expect(doc.blocks[3], isA<MathBlockNode>());

        expect(
          countFloatHostBlockWalks(
            () => floatCountOf(doc.blocks[0], fallbackOptions: _github),
          ),
          (0, 0),
          reason: 'FrontmatterNode must fast-exit without walking',
        );
        expect(
          countFloatHostBlockWalks(
            () => floatCountOf(doc.blocks[1], fallbackOptions: _github),
          ),
          (0, 0),
          reason: 'CodeBlockNode must fast-exit without walking',
        );
        expect(
          countFloatHostBlockWalks(
            () => floatCountOf(doc.blocks[2], fallbackOptions: _github),
          ),
          (0, 0),
          reason: 'ThematicBreakNode must fast-exit without walking',
        );
        expect(
          countFloatHostBlockWalks(
            () => floatCountOf(doc.blocks[3], fallbackOptions: _github),
          ),
          (0, 0),
          reason: 'MathBlockNode must fast-exit without walking',
        );
      },
    );

    // Mutation: delete the `peekHtmlBlockFragment` reuse in
    // `_countHtmlBlockFloats` (red: falls through to transient parse so
    // `debugTransientHtmlFragmentParseCount` becomes 1 instead of 0).
    test(
      'memoized non-pre-resolved HTML block reuses peekHtmlBlockFragment without transient parse',
      () {
        final HtmlBlockNode block = createFrozenHtmlBlockNode(
          blockId: 'h-memo',
          literal: '<div><img align="right" src="a.png"></div>\n',
          span: SourceSpan.zero,
          literalMap: null,
          options: _github,
        );
        expect(rawPreResolvedHtmlFragment(block), isNull);
        resolveHtmlBlockFragment(block);
        expect(peekHtmlBlockFragment(block, _github), isNotNull);

        debugResetTransientHtmlFragmentParseCount();
        expect(floatCountOf(block, fallbackOptions: _github), 1);
        expect(debugTransientHtmlFragmentParseCount, 0);
      },
    );
  });

  group('documents constructed outside MarkdownEngine.parse', () {
    // Mutations: omit `try / on ArgumentError` around `Expando` access (red:
    // throws `ArgumentError` on `const` instances); call
    // `resolveHtmlBlockFragment` instead of `resolveHtmlBlockFragmentTransient`
    // (red: retains memoized fragment so `peekHtmlBlockFragment` is non-null
    // and `debugHtmlFragmentParseCount` is 1).
    test(
      'const documents and const blocks compute without throwing and do not retain transient HTML fragments',
      () {
        const MarkdownDocument constDoc = MarkdownDocument(
          source: '',
          options: MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p0',
              children: <MarkdownInlineNode>[
                ImageNode(destination: 'a.png', alt: 'x', align: 'LEFT'),
              ],
            ),
          ],
        );
        expect(floatHostIndicesOf(constDoc), <int>[0]);
        expect(hasFloatHosts(constDoc), isTrue);

        const HtmlBlockNode constHtml = HtmlBlockNode(
          blockId: 'h0',
          blockType: 6,
          literal: '<img align="right" src="a.png">',
        );
        const MarkdownDocument constHtmlDoc = MarkdownDocument(
          source: '',
          options: MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[constHtml],
        );
        debugResetHtmlFragmentParseCount();
        debugResetTransientHtmlFragmentParseCount();
        expect(floatHostIndicesOf(constHtmlDoc), <int>[0]);
        expect(hasFloatHosts(constHtmlDoc), isTrue);
        expect(debugHtmlFragmentParseCount, 0);
        expect(debugTransientHtmlFragmentParseCount, 1);
        expect(peekHtmlBlockFragment(constHtml, _github), isNull);

        // Non-const HtmlBlockNode verifies no memo is written to the Expando.
        final HtmlBlockNode heapHtml = HtmlBlockNode(
          blockId: 'h1',
          blockType: 6,
          literal: '<img align="right" src="a.png">',
        );
        final MarkdownDocument heapHtmlDoc = MarkdownDocument(
          source: '',
          options: _github,
          blocks: <MarkdownBlockNode>[heapHtml],
        );
        debugResetHtmlFragmentParseCount();
        debugResetTransientHtmlFragmentParseCount();
        expect(floatHostIndicesOf(heapHtmlDoc), <int>[0]);
        expect(debugHtmlFragmentParseCount, 0);
        expect(debugTransientHtmlFragmentParseCount, 1);
        expect(peekHtmlBlockFragment(heapHtml, _github), isNull);
      },
    );

    // Mutation: record float hosts only inside `MarkdownEngine.parse` (red:
    // returns `[]` after `replaceDocumentBlocks`).
    test('replaceDocumentBlocks reflects updated float hosts', () {
      final MarkdownDocument plain = _engine.parse(
        'Plain paragraph.\n',
        options: _github,
      );
      expect(floatHostIndicesOf(plain), isEmpty);

      final MarkdownDocument withFloat = _engine.parse(
        'Floated <img align="left" src="a.png">\n',
        options: _github,
      );
      final MarkdownDocument replaced = replaceDocumentBlocks(
        plain,
        blocks: <MarkdownBlockNode>[
          plain.blocks.single,
          withFloat.blocks.single,
        ],
      );
      expect(floatHostIndicesOf(replaced), <int>[1]);
      expect(hasFloatHosts(replaced), isTrue);
    });

    // Mutation: record float hosts only inside `MarkdownEngine.parse` (red:
    // `StreamingMarkdownController.finish()` without footnotes assembles from
    // settled blocks without calling `parse` and would return `[]`).
    test(
      'StreamingMarkdownController reports float hosts mid-stream and on finish without footnotes',
      () {
        debugResetStreamingCounters();
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: _github);
        controller.append('Lead <img align="right" src="a.png">\n\n');
        expect(floatHostIndicesOf(controller.currentDocument), <int>[0]);
        expect(hasFloatHosts(controller.currentDocument), isTrue);

        controller.append('Trailing paragraph.');
        expect(floatHostIndicesOf(controller.currentDocument), <int>[0]);

        final MarkdownDocument finished = controller.finish();
        expect(debugStreamingFullParses, 0);
        expect(floatHostIndicesOf(finished), <int>[0]);
        expect(hasFloatHosts(finished), isTrue);
      },
    );
  });

  group('HTML export align preservation', () {
    // Mutation: drop or lowercase `align` in `HtmlRenderer` (red: exported HTML
    // loses `align="right"` or `align="LEFT"`).
    test(
      'toHtml preserves align values verbatim in paragraphs and HTML blocks',
      () {
        final MarkdownDocument paraDoc = _engine.parse(
          'Text <img align="right" src="a.png" alt="r"> and '
          '<img align="LEFT" src="b.png" alt="l">.\n',
          options: _github,
        );
        expect(paraDoc.blocks.single, isA<ParagraphNode>());
        final String paraHtml = paraDoc.toHtml();
        expect(paraHtml, contains('align="right"'));
        expect(paraHtml, contains('align="LEFT"'));

        final MarkdownDocument htmlDoc = _engine.parse(
          '<div><img align="right" src="a.png" alt="r">'
          '<img align="LEFT" src="b.png" alt="l"></div>\n',
          options: _github,
        );
        expect(htmlDoc.blocks.single, isA<HtmlBlockNode>());
        final String blockHtml = htmlDoc.toHtml();
        expect(blockHtml, contains('align="right"'));
        expect(blockHtml, contains('align="LEFT"'));
      },
    );
  });
}
