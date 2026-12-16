import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ParagraphNode, RawHtmlInlineNode, TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show VisibleBlocks;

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
        expect(
          rectTwo.top - rectOne.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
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
      final Rect rectTable = tester.getRect(find.byType(Table));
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

      // Lineless table caption: Table top aligns with block top.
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
      final Rect tableRect = tester.getRect(find.byType(Table));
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
}
