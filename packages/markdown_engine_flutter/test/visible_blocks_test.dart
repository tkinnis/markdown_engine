import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliverList;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AlignedBlockNode,
        HtmlBlockNode,
        IncrementalMarkdownParser,
        MarkdownBlockNode,
        MarkdownDocument,
        MarkdownEngine,
        MarkdownOptions,
        MarkdownTextEdit,
        ParagraphNode,
        RawHtmlInlineNode,
        TextNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show AlignedBlockScope, rawAlignedScope;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show VisibleBlocks, debugVisuallyEmptyCheckCount, isVisuallyEmptyBlock;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show MarkdownListBullet;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;

Widget _wrapViewport({
  required Widget child,
  Size size = const Size(800.0, 600.0),
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: size.width, height: size.height, child: child),
      ),
    ),
  );
}

void main() {
  const MarkdownThemeData lightTheme = MarkdownThemeData.light();

  Future<void> expectSingleGap(
    WidgetTester tester,
    String markdown, {
    required MarkdownOptions options,
    required String label,
  }) async {
    for (final bool scrollable in <bool>[true, false]) {
      final Widget view = MarkdownView(
        markdown,
        options: options,
        padding: EdgeInsets.zero,
        theme: lightTheme,
        scrollable: scrollable,
      );
      await tester.pumpWidget(
        _wrapViewport(
          child: scrollable ? view : SingleChildScrollView(child: view),
        ),
      );
      await tester.pump();
      final Rect rectAlpha = tester.getRect(find.text('Alpha'));
      final Rect rectBeta = tester.getRect(find.text('Beta'));
      expect(
        rectBeta.top - rectAlpha.bottom,
        closeTo(lightTheme.blockSpacing, 0.5),
        reason: '$label (scrollable: $scrollable)',
      );
    }
  }

  Future<void> expectAnchorScrolls(
    WidgetTester tester,
    String middleMarkdown, {
    required String anchor,
    required MarkdownOptions options,
    required String label,
  }) async {
    final String leading = List<String>.generate(
      4,
      (int i) => 'Lead paragraph $i.',
    ).join('\n\n');
    final String trailing = List<String>.generate(
      24,
      (int i) => 'Trail paragraph $i.',
    ).join('\n\n');
    final String full = '$leading\n\n$middleMarkdown\n\n$trailing';
    final MarkdownController controller = MarkdownController();
    final ScrollController scrollController = ScrollController();
    addTearDown(controller.dispose);
    addTearDown(scrollController.dispose);
    await tester.pumpWidget(
      _wrapViewport(
        size: const Size(600.0, 400.0),
        child: MarkdownView(
          full,
          key: UniqueKey(),
          options: options,
          controller: controller,
          scrollController: scrollController,
          padding: EdgeInsets.zero,
          theme: lightTheme,
        ),
      ),
    );
    await tester.pump();
    expect(scrollController.offset, 0.0, reason: '$label starts at top');
    final Future<bool> scrolled = controller.scrollToAnchor(
      anchor,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    expect(await scrolled, isTrue, reason: '$label scrollToAnchor($anchor)');
    expect(
      scrollController.offset,
      greaterThan(50.0),
      reason: '$label scrolled to anchor',
    );
  }

  // Mutations:
  // A: omit ParagraphNode or HtmlBlockNode child-block inspection from
  //    isVisuallyEmptyBlock (gap becomes 2 * blockSpacing).
  // B: replace visually empty blocks with SizedBox.shrink() instead of
  //    building them (scrollToAnchor('x') / ('y') fails).
  testWidgets(
    'empty paragraphs, empty code blocks, and anchor-only divs add no sibling spacing while mounting anchors',
    (WidgetTester tester) async {
      await expectSingleGap(
        tester,
        'Alpha\n\n<svg></svg>\n\nBeta',
        options: const MarkdownOptions.github(),
        label: 'stripped svg paragraph under github',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<div><a id="x"></a></div>\n\nBeta',
        options: const MarkdownOptions(),
        label: 'anchor-only div under default options',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<div><a id="x"></a></div>\n\nBeta',
        options: const MarkdownOptions.github(),
        label: 'anchor-only div under github',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<a id="y"></a>\n\nBeta',
        options: const MarkdownOptions(),
        label: 'anchor-only paragraph under default options',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<a id="y"></a>\n\nBeta',
        options: const MarkdownOptions.github(),
        label: 'anchor-only paragraph under github',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<p><code></code></p>\n\nBeta',
        options: const MarkdownOptions.github(),
        label: 'empty code paragraph under github',
      );

      await expectAnchorScrolls(
        tester,
        '<div><a id="x"></a></div>',
        anchor: 'x',
        options: const MarkdownOptions(),
        label: 'anchor-only div under default options',
      );
      await expectAnchorScrolls(
        tester,
        '<div><a id="x"></a></div>',
        anchor: 'x',
        options: const MarkdownOptions.github(),
        label: 'anchor-only div under github',
      );
      await expectAnchorScrolls(
        tester,
        '<a id="y"></a>',
        anchor: 'y',
        options: const MarkdownOptions(),
        label: 'anchor-only paragraph under default options',
      );
      await expectAnchorScrolls(
        tester,
        '<a id="y"></a>',
        anchor: 'y',
        options: const MarkdownOptions.github(),
        label: 'anchor-only paragraph under github',
      );
    },
  );

  // Mutations:
  // A: keep one answer per block whatever the options (the default-options
  //    reading adds no evaluation).
  // B: read every block again on each call (the counts rise on the second
  //    mount and after the edit).
  testWidgets(
    'reads a block\'s visual emptiness once per content and options, across mounts and an edit that leaves the block unchanged',
    (WidgetTester tester) async {
      const MarkdownOptions github = MarkdownOptions.github();
      const String source =
          'Alpha\n\n<svg></svg>\n\n<div><a id="x"></a></div>\n\nBeta';
      const MarkdownEngine engine = MarkdownEngine(defaultOptions: github);
      final MarkdownDocument doc = engine.parse(source);
      final ParagraphNode svg = doc.blocks[1] as ParagraphNode;
      final HtmlBlockNode div = doc.blocks[2] as HtmlBlockNode;

      bool emptyUnder(MarkdownBlockNode block, MarkdownOptions options) =>
          isVisuallyEmptyBlock(
            block,
            showFrontmatter: false,
            fallbackOptions: options,
          );

      // The div's answer reads the blocks its HTML resolves to, so the
      // first reading evaluates more than the two blocks asked about.
      debugVisuallyEmptyCheckCount = 0;
      expect(emptyUnder(svg, github), isTrue);
      expect(emptyUnder(div, github), isTrue);
      final int firstReading = debugVisuallyEmptyCheckCount;
      expect(firstReading, greaterThanOrEqualTo(2));
      expect(emptyUnder(svg, github), isTrue);
      expect(emptyUnder(div, github), isTrue);
      expect(debugVisuallyEmptyCheckCount, firstReading);
      // Other options read the block again.
      expect(emptyUnder(svg, const MarkdownOptions()), isTrue);
      expect(debugVisuallyEmptyCheckCount, firstReading + 1);
      expect(emptyUnder(svg, const MarkdownOptions()), isTrue);
      expect(debugVisuallyEmptyCheckCount, firstReading + 1);

      Future<void> mount(MarkdownDocument document, String key) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: ValueKey<String>(key),
              document: document,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final Rect rectAlpha = tester.getRect(find.textContaining('Alpha'));
        final Rect rectBeta = tester.getRect(find.text('Beta'));
        expect(
          rectBeta.top - rectAlpha.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
          reason: key,
        );
      }

      await mount(doc, 'first');
      debugVisuallyEmptyCheckCount = 0;
      await mount(doc, 'second');
      expect(debugVisuallyEmptyCheckCount, 0);

      final MarkdownDocument edited =
          const IncrementalMarkdownParser(engine: engine)
              .parseIncremental(
                'X$source',
                previousDocument: doc,
                edit: const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 0,
                  newEndOffset: 1,
                ),
              )
              .document;
      expect(identical(edited.blocks[1], svg), isFalse);
      expect(
        identical(edited.blocks[1].contentIdentity, svg.contentIdentity),
        isTrue,
      );
      debugVisuallyEmptyCheckCount = 0;
      await mount(edited, 'second');
      expect(debugVisuallyEmptyCheckCount, 0);
    },
  );

  // Mutations:
  // A: gate anyVisible on `block is! HtmlBlockNode` (treats empty paragraphs
  //    as visible).
  // B: stop nextVisibleIndex at the first candidate instead of scanning to the
  //    next block that draws.
  testWidgets(
    'VisibleBlocks.anyVisible and nextVisibleIndex skip empty paragraphs and empty HTML blocks',
    (WidgetTester tester) async {
      const MarkdownOptions github = MarkdownOptions.github();
      const String source = 'Alpha\n\n<p></p>\n\n<p></p>\n\nBeta';
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: github,
      );
      expect(doc.blocks.length, 4);

      final VisibleBlocks visible = VisibleBlocks(
        doc.blocks,
        showFrontmatter: false,
        fallbackOptions: doc.options,
      );
      expect(visible.anyVisible(1, 3), isFalse);
      expect(visible.anyVisible(0, 4), isTrue);
      expect(visible.anyVisible(1, 4), isTrue);
      expect(visible.nextVisibleIndex(0), 3);
      expect(visible.nextVisibleIndex(1), 3);
      expect(visible.nextVisibleIndex(3), 4);
      expect(visible.firstVisibleIndex, 0);
      expect(visible.lastVisibleIndex, 3);
      expect(visible.takesGapAfter(0, trailingSpacing: false), isTrue);
      expect(visible.takesGapAfter(1, trailingSpacing: false), isFalse);
      expect(visible.takesGapAfter(3, trailingSpacing: false), isFalse);
      expect(visible.takesGapAfter(3, trailingSpacing: true), isTrue);

      final VisibleBlocks emptyParagraphs = VisibleBlocks(
        const <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'p0',
            children: <MarkdownInlineNode>[TextNode(' ')],
          ),
          ParagraphNode(
            blockId: 'p1',
            children: <MarkdownInlineNode>[
              RawHtmlInlineNode('<svg>'),
              RawHtmlInlineNode('</svg>'),
            ],
          ),
        ],
        showFrontmatter: false,
        fallbackOptions: github,
      );
      expect(emptyParagraphs.anyVisible(0, 2), isFalse);
      expect(emptyParagraphs.firstVisibleIndex, -1);
      expect(emptyParagraphs.lastVisibleIndex, -1);
      expect(emptyParagraphs.nextVisibleIndex(0), 2);

      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            source,
            options: github,
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final Rect rectAlpha = tester.getRect(find.text('Alpha'));
      final Rect rectBeta = tester.getRect(find.text('Beta'));
      expect(
        rectBeta.top - rectAlpha.bottom,
        closeTo(lightTheme.blockSpacing, 0.5),
      );
    },
  );

  // Mutations:
  // A: omit AlignedBlockNode from canBeVisuallyEmptyBlock /
  //    isVisuallyEmptyBlock.
  // B: keep unconditional bottom padding in _buildHtmlBlockFallback's blocks
  //    column.
  // C: keep unconditional bottom padding in _buildHtmlBlockFallback's
  //    captionedEntries column.
  testWidgets(
    'aligned blocks and HTML fallback columns omit spacing for empty children while mounting anchors',
    (WidgetTester tester) async {
      await expectSingleGap(
        tester,
        'Alpha\n\n<div align="center"><a id="x"></a></div>\n\nBeta',
        options: const MarkdownOptions(),
        label: 'single-line aligned empty div under default options',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<div align="center"><a id="x"></a></div>\n\nBeta',
        options: const MarkdownOptions.github(),
        label: 'single-line aligned empty div under github',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<div align="center">\n\n<a id="x"></a>\n\n</div>\n\nBeta',
        options: const MarkdownOptions(),
        label: 'multi-line aligned empty block under default options',
      );
      await expectSingleGap(
        tester,
        'Alpha\n\n<div align="center">\n\n<a id="x"></a>\n\n</div>\n\nBeta',
        options: const MarkdownOptions.github(),
        label: 'multi-line aligned empty block under github',
      );

      await expectAnchorScrolls(
        tester,
        '<div align="center"><a id="x"></a></div>',
        anchor: 'x',
        options: const MarkdownOptions(),
        label: 'single-line aligned empty div under default options',
      );
      await expectAnchorScrolls(
        tester,
        '<div align="center"><a id="x"></a></div>',
        anchor: 'x',
        options: const MarkdownOptions.github(),
        label: 'single-line aligned empty div under github',
      );
      await expectAnchorScrolls(
        tester,
        '<div align="center">\n\n<a id="x"></a>\n\n</div>',
        anchor: 'x',
        options: const MarkdownOptions(),
        label: 'multi-line aligned empty block under default options',
      );
      await expectAnchorScrolls(
        tester,
        '<div align="center">\n\n<a id="x"></a>\n\n</div>',
        anchor: 'x',
        options: const MarkdownOptions.github(),
        label: 'multi-line aligned empty block under github',
      );

      const String htmlBlocksColumn =
          '<div><p>One</p><p><a id="m"></a></p><p>Two</p></div>';
      final double nestedGap =
          lightTheme.blockSpacing *
          lightTheme.blockMetrics.nestedBlockSpacingFactor;
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.github(),
      ]) {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              htmlBlocksColumn,
              options: options,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final Rect rectOne = tester.getRect(find.text('One'));
        final Rect rectTwo = tester.getRect(find.text('Two'));
        // Under resolveHtml, `<div>` maps to an AlignedBlockNode whose children
        // use nested block spacing; under default options, the unaligned `<div>`
        // unwraps directly into the HTML blocks column at blockSpacing.
        expect(
          rectTwo.top - rectOne.bottom,
          closeTo(
            options.resolveHtml ? nestedGap : lightTheme.blockSpacing,
            0.5,
          ),
          reason:
              'HTML blocks column gap (resolveHtml: ${options.resolveHtml})',
        );
        await expectAnchorScrolls(
          tester,
          htmlBlocksColumn,
          anchor: 'm',
          options: options,
          label:
              'HTML blocks column anchor (resolveHtml: ${options.resolveHtml})',
        );
      }

      const String directHtmlBlocksColumn =
          '<p>One</p>\n<p><a id="m"></a></p>\n<p>Two</p>';
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            directHtmlBlocksColumn,
            options: MarkdownOptions.github(),
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(
        tester.getRect(find.text('Two')).top -
            tester.getRect(find.text('One')).bottom,
        closeTo(lightTheme.blockSpacing, 0.5),
        reason: 'direct HTML blocks column gap under github',
      );
      await expectAnchorScrolls(
        tester,
        directHtmlBlocksColumn,
        anchor: 'm',
        options: const MarkdownOptions.github(),
        label: 'direct HTML blocks column anchor under github',
      );

      const String captionedEntriesHtml =
          '<div><table><caption>C</caption><tr><td>x</td></tr></table><p><a id="e"></a></p><p>after</p></div>';
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            captionedEntriesHtml,
            options: MarkdownOptions(),
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final Rect rectTable = tester.getRect(find.byType(MarkdownTable));
      final Rect rectAfter = tester.getRect(find.text('after'));
      expect(
        rectAfter.top - rectTable.bottom,
        closeTo(lightTheme.blockSpacing, 0.5),
      );
      await expectAnchorScrolls(
        tester,
        captionedEntriesHtml,
        anchor: 'e',
        options: const MarkdownOptions(),
        label: 'HTML captioned-entries column anchor',
      );

      final MarkdownOptions githubNoAligned = const MarkdownOptions.github()
          .copyWith(alignedBlocks: false);
      for (final ({String label, String html, int depth}) divCase
          in const <({String label, String html, int depth})>[
            (
              label: 'unaligned empty anchor div under github',
              html: '<div><a id="x"></a></div>',
              depth: 1,
            ),
            (
              label: 'nested unaligned empty anchor div under github',
              html: '<div><div><a id="x"></a></div></div>',
              depth: 2,
            ),
          ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          divCase.html,
          options: githubNoAligned,
        );
        final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode outerDiv =
            htmlBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(
          rawAlignedScope(outerDiv),
          AlignedBlockScope.div,
          reason: divCase.label,
        );
        if (divCase.depth == 2) {
          final AlignedBlockNode innerDiv =
              outerDiv.children.single as AlignedBlockNode;
          expect(
            rawAlignedScope(innerDiv),
            AlignedBlockScope.div,
            reason: '${divCase.label} inner div',
          );
        }
        await expectSingleGap(
          tester,
          'Alpha\n\n${divCase.html}\n\nBeta',
          options: githubNoAligned,
          label: divCase.label,
        );
        await expectAnchorScrolls(
          tester,
          divCase.html,
          anchor: 'x',
          options: githubNoAligned,
          label: divCase.label,
        );
      }
    },
  );

  // Mutation: keep `if (node.children.isNotEmpty)` for alertBodySpacing in
  // _buildAlert (adds alertBodySpacing below the title when body draws nothing).
  testWidgets(
    'alert with visually empty body omits alertBodySpacing while mounting anchors',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              '> [!NOTE]',
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      final double headerOnlyHeight = tester
          .getRect(find.byType(MarkdownView))
          .height;

      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              '> [!NOTE]\n> &#32;',
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      final double emptyBodyHeight = tester
          .getRect(find.byType(MarkdownView))
          .height;
      expect(emptyBodyHeight, closeTo(headerOnlyHeight, 0.5));

      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              '> [!NOTE]\n> <a id="alert-a"></a>',
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        tester.getRect(find.byType(MarkdownView)).height,
        closeTo(headerOnlyHeight, 0.5),
      );
      await expectAnchorScrolls(
        tester,
        '> [!NOTE]\n> <a id="alert-a"></a>',
        anchor: 'alert-a',
        options: const MarkdownOptions(),
        label: 'alert empty-body anchor',
      );
    },
  );

  // Mutations:
  // A: add captionBottomSpacing whenever caption.isNotEmpty in
  //    _buildHtmlBlockEntry.
  // B: ignore inlinesDrawLine(captionNodes) in _buildFigureBlock.
  // C: ignore !anyVisible on figure body runs in _buildFigureBlock.
  testWidgets(
    'lineless table and figure captions and empty figure bodies omit caption spacing while mounting anchors',
    (WidgetTester tester) async {
      final MarkdownChromeMetrics chrome = lightTheme.chromeMetrics;
      final double figureChromeVertical =
          2.0 * (chrome.figurePadding + chrome.cardBorderWidth);

      // Lineless table caption: the table top aligns with the block top.
      const String tableWithLinelessCaption =
          '<table><caption><a id="c"></a></caption><tr><td>x</td></tr></table>';
      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              tableWithLinelessCaption,
              options: MarkdownOptions(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      final Rect viewRectTable = tester.getRect(find.byType(MarkdownView));
      final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
      expect(tableRect.top, closeTo(viewRectTable.top, 0.5));
      await expectAnchorScrolls(
        tester,
        tableWithLinelessCaption,
        anchor: 'c',
        options: const MarkdownOptions(),
        label: 'lineless table caption anchor',
      );

      // Multi-line figure with data-URI image and lineless caption.
      const String imageDataUri =
          'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
      const String figureImageNoCaption =
          '<figure>\n\n![I]($imageDataUri)\n\n</figure>';
      const String figureImageLinelessCaption =
          '<figure>\n\n![I]($imageDataUri)\n\n<figcaption><a id="f"></a></figcaption>\n</figure>';
      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              figureImageNoCaption,
              options: MarkdownOptions(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      final double imageFigureNoCaptionHeight = tester
          .getRect(find.byType(MarkdownView))
          .height;

      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              figureImageLinelessCaption,
              options: MarkdownOptions(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        tester.getRect(find.byType(MarkdownView)).height,
        closeTo(imageFigureNoCaptionHeight, 0.5),
      );
      await expectAnchorScrolls(
        tester,
        figureImageLinelessCaption,
        anchor: 'f',
        options: const MarkdownOptions(),
        label: 'multi-line figure lineless caption anchor',
      );

      // Single-block HTML figure with text body and lineless caption.
      const String htmlFigureLinelessCaption =
          '<figure><p>Body</p><figcaption><a id="fb"></a></figcaption></figure>';
      const MarkdownOptions htmlFigureOptions = MarkdownOptions(
        figureBlocks: false,
      );
      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              htmlFigureLinelessCaption,
              options: htmlFigureOptions,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      final double htmlFigureInnerHeight =
          tester.getRect(find.byType(MarkdownView)).height -
          figureChromeVertical;
      final double bodyHeight = tester.getRect(find.text('Body')).height;
      expect(htmlFigureInnerHeight, closeTo(bodyHeight, 0.5));
      await expectAnchorScrolls(
        tester,
        htmlFigureLinelessCaption,
        anchor: 'fb',
        options: htmlFigureOptions,
        label: 'HTML figure lineless caption anchor',
      );

      // Figure with empty anchor-only body and drawing caption (both container
      // syntax under default options and single-block HTML figure).
      Future<void> checkEmptyBody(
        String source,
        MarkdownOptions options,
        String label,
      ) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: SingleChildScrollView(
              child: MarkdownView(
                source,
                key: UniqueKey(),
                options: options,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final double emptyBodyFigureInnerHeight =
            tester.getRect(find.byType(MarkdownView)).height -
            figureChromeVertical;
        final double captionHeight = tester.getRect(find.text('Cap')).height;
        expect(
          emptyBodyFigureInnerHeight,
          closeTo(captionHeight, 0.5),
          reason: label,
        );
        await expectAnchorScrolls(
          tester,
          source,
          anchor: 'g',
          options: options,
          label: label,
        );
      }

      await checkEmptyBody(
        '<figure>\n\n<a id="g"></a>\n\n<figcaption>Cap</figcaption>\n</figure>',
        const MarkdownOptions(),
        'figure container empty body anchor',
      );
      await checkEmptyBody(
        '<figure><a id="g"></a><figcaption>Cap</figcaption></figure>',
        htmlFigureOptions,
        'HTML figure empty body anchor',
      );

      // Lineless caption between two visible body runs inserts one nested body
      // gap while still mounting its anchor.
      Future<void> checkMidCaption(
        String source,
        MarkdownOptions options,
        String label,
      ) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: SingleChildScrollView(
              child: MarkdownView(
                source,
                key: UniqueKey(),
                options: options,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final Rect rectFirst = tester.getRect(find.text('First'));
        final Rect rectSecond = tester.getRect(find.text('Second'));
        expect(
          rectSecond.top - rectFirst.bottom,
          closeTo(
            lightTheme.blockSpacing *
                lightTheme.blockMetrics.nestedBlockSpacingFactor,
            0.5,
          ),
          reason: label,
        );
        await expectAnchorScrolls(
          tester,
          source,
          anchor: 'mid',
          options: options,
          label: label,
        );
      }

      await checkMidCaption(
        '<figure>\n\nFirst\n\n<figcaption><a id="mid"></a></figcaption>\n\nSecond\n</figure>',
        const MarkdownOptions(),
        'figure container mid-body lineless caption anchor',
      );
      await checkMidCaption(
        '<figure><p>First</p><figcaption><a id="mid"></a></figcaption><p>Second</p></figure>',
        htmlFigureOptions,
        'HTML figure mid-body lineless caption anchor',
      );
    },
  );

  // Mutations:
  // A: keep unconditional `+ blockSpacing` in the streaming canvas top-level
  //    loop (tail and mid-document empty paragraph heights inflate by
  //    blockSpacing).
  // B: seed `y` at `firstDirty > 0` with `+ blockSpacing` (chunked empty-tail
  //    and subsequent visible appends inflate by blockSpacing).
  // C: keep `if (i > 0) cy += gap` or `children.first.firstBaseline` in
  //    BlockQuoteNode layout (blockquote height, following block top, and
  //    leading-empty-child blockquote baseline alignment fail).
  // D: keep `if (j > 0) cy += childGap` or `childLayouts.first.firstBaseline`
  //    in _layoutList (list-item height, following item top, and leading-empty
  //    child marker baseline alignment fail).
  testWidgets(
    'streaming canvas matches sliver geometry for empty paragraphs and headings across top-level, blockquotes, and list items',
    (WidgetTester tester) async {
      const Size viewportSize = Size(600.0, 800.0);

      Future<
        ({
          double height,
          Map<String, double> labelTops,
          List<double> bulletTops,
        })
      >
      measureSliverGeometry(
        String source, {
        required List<String> labels,
        Set<String> majorHeadingLabels = const <String>{},
        int expectedBullets = 0,
      }) async {
        await tester.pumpWidget(
          _wrapViewport(
            size: viewportSize,
            child: MarkdownView(
              source,
              key: UniqueKey(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final Set<RenderObject> uniqueRenderObjects =
            Set<RenderObject>.identity()..addAll(tester.allRenderObjects);
        final List<RenderSliverList> slivers = uniqueRenderObjects
            .whereType<RenderSliverList>()
            .toList();
        expect(slivers, hasLength(1));
        final double height = slivers.single.geometry!.scrollExtent;
        final double originY = tester.getTopLeft(find.byType(MarkdownView)).dy;
        final Map<String, double> labelTops = <String, double>{};
        for (final String label in labels) {
          final double chromeTop = majorHeadingLabels.contains(label)
              ? lightTheme.blockMetrics.majorHeadingTopPadding
              : 0.0;
          labelTops[label] =
              tester.getRect(find.text(label)).top - originY + chromeTop;
        }
        final List<double> bulletTops = <double>[];
        if (expectedBullets > 0) {
          final Finder bullets = find.byType(MarkdownListBullet);
          expect(bullets, findsNWidgets(expectedBullets));
          for (int i = 0; i < expectedBullets; i++) {
            bulletTops.add(tester.getRect(bullets.at(i)).top - originY);
          }
        }
        return (height: height, labelTops: labelTops, bulletTops: bulletTops);
      }

      void assertCanvasMatchesSliver(
        RenderMarkdownStreamingCanvas canvas,
        ({
          double height,
          Map<String, double> labelTops,
          List<double> bulletTops,
        })
        sliver, {
        required List<String> labels,
        required String label,
        bool expectShiftedFirstMarker = false,
      }) {
        expect(
          canvas.size.height,
          closeTo(sliver.height, 0.01),
          reason: '$label total height',
        );
        expect(
          canvas.debugTextRuns.length,
          labels.length,
          reason: '$label drawn run count',
        );
        for (int i = 0; i < labels.length; i++) {
          expect(
            canvas.debugTextRuns[i].plainText,
            labels[i],
            reason: '$label run $i text',
          );
          expect(
            canvas.debugTextRuns[i].offset.dy,
            closeTo(sliver.labelTops[labels[i]]!, 0.01),
            reason: '$label run "${labels[i]}" top',
          );
        }
        if (sliver.bulletTops.isNotEmpty) {
          expect(
            canvas.debugListItemBaselines,
            hasLength(sliver.bulletTops.length),
            reason: '$label list item count',
          );
          expect(
            canvas.debugListItemBaselines.first.markerDy,
            closeTo(sliver.bulletTops.first, 0.01),
            reason: '$label leading marker vertical alignment',
          );
          if (expectShiftedFirstMarker) {
            expect(
              canvas.debugListItemBaselines.first.markerDy,
              greaterThan(0.0),
              reason: '$label leading marker shifts to first visible baseline',
            );
            expect(
              canvas.debugListItemBaselines.first.firstBlockBaseline,
              closeTo(canvas.debugListItemBaselines.first.markerBaseline, 0.01),
              reason: '$label leading marker aligns with first visible block',
            );
          }
        }
      }

      Future<void> expectSingleChunkParity(
        String source, {
        required List<String> labels,
        required String label,
        Set<String> majorHeadingLabels = const <String>{},
        int expectedBullets = 0,
        bool expectShiftedFirstMarker = false,
      }) async {
        final ({
          double height,
          Map<String, double> labelTops,
          List<double> bulletTops,
        })
        sliver = await measureSliverGeometry(
          source,
          labels: labels,
          majorHeadingLabels: majorHeadingLabels,
          expectedBullets: expectedBullets,
        );
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append(source);
        await tester.pumpWidget(
          _wrapViewport(
            size: viewportSize,
            child: MarkdownView.streaming(
              key: UniqueKey(),
              controller: stream,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.byType(MarkdownStreamingCanvasLeaf),
          findsOneWidget,
          reason: '$label mounts streaming canvas',
        );
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        assertCanvasMatchesSliver(
          canvas,
          sliver,
          labels: labels,
          label: label,
          expectShiftedFirstMarker: expectShiftedFirstMarker,
        );
      }

      // 1a. Chunked tail empty paragraph followed by a visible paragraph:
      // 'Alpha\n\n' -> '&#32;' -> '\n\nBeta'.
      final ({
        double height,
        Map<String, double> labelTops,
        List<double> bulletTops,
      })
      sliverTailEmpty = await measureSliverGeometry(
        'Alpha\n\n&#32;',
        labels: const <String>['Alpha'],
      );
      final ({
        double height,
        Map<String, double> labelTops,
        List<double> bulletTops,
      })
      sliverTailEmptyThenBeta = await measureSliverGeometry(
        'Alpha\n\n&#32;\n\nBeta',
        labels: const <String>['Alpha', 'Beta'],
      );
      final StreamingMarkdownController twoBlockStream =
          StreamingMarkdownController();
      addTearDown(twoBlockStream.dispose);
      twoBlockStream.append('Alpha\n\n');
      await tester.pumpWidget(
        _wrapViewport(
          size: viewportSize,
          child: MarkdownView.streaming(
            key: UniqueKey(),
            controller: twoBlockStream,
            padding: EdgeInsets.zero,
            theme: lightTheme,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      twoBlockStream.append('&#32;');
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas tailCanvasChunk2 = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      assertCanvasMatchesSliver(
        tailCanvasChunk2,
        sliverTailEmpty,
        labels: const <String>['Alpha'],
        label: 'chunked tail empty paragraph (2 chunks)',
      );
      twoBlockStream.append('\n\nBeta');
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas tailCanvasChunk3 = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      expect(identical(tailCanvasChunk3, tailCanvasChunk2), isTrue);
      assertCanvasMatchesSliver(
        tailCanvasChunk3,
        sliverTailEmptyThenBeta,
        labels: const <String>['Alpha', 'Beta'],
        label: 'chunked tail empty paragraph then Beta (3 chunks)',
      );

      // 1b. Chunked empty-tail append onto an already mounted canvas so
      // firstDirty > 0 executes on the empty-tail chunk itself.
      final ({
        double height,
        Map<String, double> labelTops,
        List<double> bulletTops,
      })
      sliverLeadTailEmpty = await measureSliverGeometry(
        'Lead\n\nAlpha\n\n&#32;',
        labels: const <String>['Lead', 'Alpha'],
      );
      final ({
        double height,
        Map<String, double> labelTops,
        List<double> bulletTops,
      })
      sliverLeadTailEmptyThenBeta = await measureSliverGeometry(
        'Lead\n\nAlpha\n\n&#32;\n\nBeta',
        labels: const <String>['Lead', 'Alpha', 'Beta'],
      );
      final StreamingMarkdownController incrementalStream =
          StreamingMarkdownController();
      addTearDown(incrementalStream.dispose);
      incrementalStream.append('Lead\n\nAlpha\n\n');
      await tester.pumpWidget(
        _wrapViewport(
          size: viewportSize,
          child: MarkdownView.streaming(
            key: UniqueKey(),
            controller: incrementalStream,
            padding: EdgeInsets.zero,
            theme: lightTheme,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas incCanvasChunk1 = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      incrementalStream.append('&#32;');
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas incCanvasChunk2 = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      expect(identical(incCanvasChunk2, incCanvasChunk1), isTrue);
      assertCanvasMatchesSliver(
        incCanvasChunk2,
        sliverLeadTailEmpty,
        labels: const <String>['Lead', 'Alpha'],
        label: 'incremental firstDirty > 0 empty tail',
      );
      incrementalStream.append('\n\nBeta');
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas incCanvasChunk3 = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      expect(identical(incCanvasChunk3, incCanvasChunk1), isTrue);
      assertCanvasMatchesSliver(
        incCanvasChunk3,
        sliverLeadTailEmptyThenBeta,
        labels: const <String>['Lead', 'Alpha', 'Beta'],
        label: 'incremental firstDirty > 0 empty tail then Beta',
      );

      // 1c. Empty headings at the streamed tail.
      await expectSingleChunkParity(
        'Alpha\n\n#',
        labels: const <String>['Alpha'],
        label: 'tail empty h1',
      );
      await expectSingleChunkParity(
        'Alpha\n\n###',
        labels: const <String>['Alpha'],
        label: 'tail empty h3',
      );

      // 2. Empty paragraphs and empty headings mid-document.
      await expectSingleChunkParity(
        'Alpha\n\n&#32;\n\nBeta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'mid-document empty paragraph',
      );
      await expectSingleChunkParity(
        'Alpha\n\n&#32;\n\n&#32;\n\nBeta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'mid-document consecutive empty paragraphs',
      );
      await expectSingleChunkParity(
        'Alpha\n\n#\n\nBeta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'mid-document empty h1',
      );
      await expectSingleChunkParity(
        'Alpha\n\n###\n\nBeta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'mid-document empty h3',
      );

      // 3. Inside a blockquote (paired with a trailing top-level paragraph so
      // streaming selects full-canvas mode and verifies following-block top).
      await expectSingleChunkParity(
        '> Alpha\n>\n> &#32;\n\nTail',
        labels: const <String>['Alpha', 'Tail'],
        label: 'blockquote trailing empty paragraph',
      );
      await expectSingleChunkParity(
        '> &#32;\n>\n> Alpha\n\nTail',
        labels: const <String>['Alpha', 'Tail'],
        label: 'blockquote leading empty paragraph',
      );
      await expectSingleChunkParity(
        '> Alpha\n>\n> &#32;\n>\n> Beta\n\nTail',
        labels: const <String>['Alpha', 'Beta', 'Tail'],
        label: 'blockquote mid empty paragraph',
      );
      await expectSingleChunkParity(
        '> Alpha\n>\n> #\n\nBeta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'blockquote trailing empty h1',
      );
      await expectSingleChunkParity(
        '- > &#32;\n  >\n  > Alpha\n- Beta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'list item with leading-empty blockquote baseline alignment',
        expectedBullets: 2,
        expectShiftedFirstMarker: true,
      );

      // 4. Inside a list item.
      await expectSingleChunkParity(
        '- Alpha\n\n  &#32;\n- Beta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'list item trailing empty paragraph',
        expectedBullets: 2,
      );
      await expectSingleChunkParity(
        '- &#32;\n\n  Alpha\n- Beta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'list item leading empty paragraph',
        expectedBullets: 2,
      );
      await expectSingleChunkParity(
        '- &#32;\n\n  # H1\n- Beta',
        labels: const <String>['H1', 'Beta'],
        majorHeadingLabels: const <String>{'H1'},
        label: 'list item leading empty paragraph before h1 baseline alignment',
        expectedBullets: 2,
        expectShiftedFirstMarker: true,
      );
      await expectSingleChunkParity(
        '- Alpha\n\n  &#32;\n\n  Gamma\n- Beta',
        labels: const <String>['Alpha', 'Gamma', 'Beta'],
        label: 'list item mid empty paragraph',
        expectedBullets: 2,
      );
      await expectSingleChunkParity(
        '- Alpha\n\n  ###\n- Beta',
        labels: const <String>['Alpha', 'Beta'],
        label: 'list item trailing empty h3',
        expectedBullets: 2,
      );
    },
  );

  // Mutation: treat anchor-only or whitespace-only visually empty paragraphs
  // as explicit empty <p></p> blocks -> leading or repeated trailing anchor
  // paragraphs shift visible content downward or inflate document height.
  testWidgets(
    'distinguishes explicit empty paragraphs from anchor-only and whitespace-only blocks at container ends',
    (WidgetTester tester) async {
      const MarkdownOptions github = MarkdownOptions.github();

      Future<double> measureLeadingTop(String source) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView(
              source,
              key: UniqueKey(),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final double originY = tester.getTopLeft(find.byType(MarkdownView)).dy;
        return tester.getRect(find.text('Visible')).top - originY;
      }

      // Leading explicit <p></p> adds one blockSpacing; leading anchor-only
      // paragraph or HTML comment adds 0.0.
      expect(
        await measureLeadingTop('<p></p>\n\nVisible'),
        closeTo(lightTheme.blockSpacing, 0.5),
      );
      expect(
        await measureLeadingTop('<p><a id="top"></a></p>\n\nVisible'),
        closeTo(0.0, 0.5),
      );
      expect(
        await measureLeadingTop('<!-- comment -->\n\nVisible'),
        closeTo(0.0, 0.5),
      );

      // Repeated trailing anchor-only paragraphs add 0.0, whereas two trailing
      // explicit <p></p> blocks add one blockSpacing.
      Future<double> measureHeight(String source) async {
        await tester.pumpWidget(
          _wrapViewport(
            child: SingleChildScrollView(
              child: MarkdownView(
                source,
                key: UniqueKey(),
                options: github,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        return tester.getRect(find.byType(MarkdownView)).height;
      }

      final double baseHeight = await measureHeight('Visible');
      expect(
        await measureHeight(
          'Visible\n\n<p><a id="a"></a></p>\n\n<p><a id="b"></a></p>',
        ),
        closeTo(baseHeight, 0.5),
      );
      expect(
        await measureHeight('Visible\n\n<p></p>'),
        closeTo(baseHeight, 0.5),
      );
      expect(
        await measureHeight('Visible\n\n<p></p>\n\n<p></p>'),
        closeTo(baseHeight + lightTheme.blockSpacing, 0.5),
      );
    },
  );

  // Mutations: answer the float rule in a second predicate outside
  // VisibleBlocks (the alert body loses its spacing); count a float-only
  // block as empty; give it a gap of its own.
  test('a block whose only content is a float is not empty and takes no gap '
      'of its own, unless it is the first block that draws', () {
    const MarkdownOptions github = MarkdownOptions.github();
    for (final String float in <String>[
      '<p><img align="right" width="40" height="40" src="a.png"></p>',
      '<img align="left" width="40" height="40" src="a.png">',
    ]) {
      final List<MarkdownBlockNode> between = const MarkdownEngine()
          .parse('Before.\n\n$float\n\nAfter.\n', options: github)
          .blocks;
      expect(between, hasLength(3), reason: float);
      final VisibleBlocks visible = VisibleBlocks(
        between,
        showFrontmatter: false,
        fallbackOptions: github,
      );
      expect(visible.isEmptyAt(1), isFalse, reason: float);
      expect(visible.anyVisible(1, 2), isTrue, reason: float);
      expect(visible.takesGapAfter(0, trailingSpacing: false), isTrue);
      expect(
        visible.takesGapAfter(1, trailingSpacing: true),
        isFalse,
        reason: float,
      );

      final List<MarkdownBlockNode> first = const MarkdownEngine()
          .parse('$float\n\nAfter.\n', options: github)
          .blocks;
      expect(
        VisibleBlocks(
          first,
          showFrontmatter: false,
          fallbackOptions: github,
        ).takesGapAfter(0, trailingSpacing: false),
        isTrue,
        reason: float,
      );
    }
    // A float in a paragraph with text draws its line and takes its gap.
    final List<MarkdownBlockNode> text = const MarkdownEngine()
        .parse(
          'Before.\n\n<img align="left" src="a.png">Text.\n\nAfter.\n',
          options: github,
        )
        .blocks;
    expect(
      VisibleBlocks(
        text,
        showFrontmatter: false,
        fallbackOptions: github,
      ).takesGapAfter(1, trailingSpacing: false),
      isTrue,
    );
  });
}
