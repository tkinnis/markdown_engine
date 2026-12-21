import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AlignedBlockNode,
        DetailsBlockNode,
        HeadingNode,
        HtmlBlockNode,
        MarkdownBlockNode,
        ParagraphNode,
        SourceSpan,
        reconcileBlockIds;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlFragmentParseCount, debugResetHtmlFragmentParseCount;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_scope.dart'
    show findNestedBlockSpanById;
import 'package:markdown_engine_flutter/src/controller.dart'
    show findAnchorBlockPath;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownFlowText;

/// The widgets that draw exactly [text]: a text or rich text, or the flow
/// text a run is drawn by where floats may reach it.
Finder _drawnText(String text) => find.byWidgetPredicate(
  (Widget w) =>
      (w is Text && w.data == text) ||
      (w is RichText && w.text.toPlainText() == text) ||
      (w is MarkdownFlowText && w.span.toPlainText() == text),
);

/// The span tree of the one leaf whose text holds [text]: a fast text's,
/// or a flow text's where floats may reach the run.
InlineSpan _drawnSpanHolding(WidgetTester tester, String text) {
  final Widget leaf = tester.widget(
    find.byWidgetPredicate(
      (Widget w) =>
          (w is FastMarkdownText && w.plainText.contains(text)) ||
          (w is MarkdownFlowText && w.span.toPlainText().contains(text)),
    ),
  );
  return leaf is MarkdownFlowText
      ? leaf.span
      : (leaf as FastMarkdownText).textSpan!;
}

Future<bool> _scrollAnchor(
  WidgetTester tester,
  MarkdownController controller,
  String slug,
) async {
  final Future<bool> result = controller.scrollToAnchor(
    slug,
    duration: Duration.zero,
  );
  await tester.pumpAndSettle();
  return result;
}

/// Taps the centre of the first line box of [target] inside the one
/// paragraph whose plain text contains it.
///
/// A paragraph holding a link with an action is a `RenderParagraph`, which
/// measures the target itself. Any other paragraph is a `FastMarkdownText`
/// painted through `RenderMarkdownParagraph`, which keeps its text painter
/// private, so the target's position is measured by laying out the
/// paragraph's own span at the render box's width.
Future<void> _tapSubstringInMarkdownText(
  WidgetTester tester,
  String target,
) async {
  final Set<RenderParagraph> rich = <RenderParagraph>{
    for (final RenderObject object in tester.allRenderObjects)
      if (object is RenderParagraph &&
          object.text
              .toPlainText(includeSemanticsLabels: false)
              .contains(target))
        object,
  };
  if (rich.isNotEmpty) {
    expect(rich, hasLength(1));
    final RenderParagraph paragraph = rich.single;
    final int idx = paragraph.text
        .toPlainText(includeSemanticsLabels: false)
        .indexOf(target);
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: idx, extentOffset: idx + target.length),
    );
    expect(boxes, isNotEmpty);
    await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    await tester.pumpAndSettle();
    return;
  }
  final Finder textFinder = find.byWidgetPredicate(
    (Widget w) => w is FastMarkdownText && w.plainText.contains(target),
  );
  expect(textFinder, findsOneWidget);
  final FastMarkdownText text = tester.widget<FastMarkdownText>(textFinder);
  final RenderBox box = tester.renderObject<RenderBox>(textFinder);
  final int idx = text.plainText.indexOf(target);
  expect(idx, greaterThanOrEqualTo(0));
  final TextPainter painter = TextPainter(
    text: text.textSpan,
    textDirection: text.resolvedTextDirection,
    textAlign: text.resolvedTextAlign,
    textScaler: text.resolvedTextScaler,
  )..layout(maxWidth: box.size.width);
  addTearDown(painter.dispose);
  final List<TextBox> boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: idx, extentOffset: idx + target.length),
  );
  expect(boxes, isNotEmpty);
  await tester.tapAt(box.localToGlobal(boxes.first.toRect().center));
  await tester.pumpAndSettle();
}

String _buildOffscreenHtmlAnchorDoc() {
  final StringBuffer buf = StringBuffer();
  buf.writeln('# Top\n');
  for (int i = 1; i <= 40; i++) {
    buf.writeln('Spacer paragraph $i.\n');
  }
  buf.writeln('<div><p><a id="block-anchor"></a>Target</p></div>\n');
  buf.writeln('<div id="install"><p>Run</p></div>\n');
  buf.writeln('<p id="intro">Hi</p>\n');
  buf.writeln('<h2>HTML head</h2>\n');
  buf.writeln('<div align="center" id="hero">\n\nHero\n\n</div>\n');
  buf.writeln('<p><a id="primary-id" name="secondary-name">dual</a></p>\n');
  buf.writeln('<p><a id="link-anchor" href="https://example.org">go</a></p>\n');
  buf.writeln(
    '<div><details open><summary>Open S</summary>'
    '<p><a id="open-html-details"></a>Inside open</p></details></div>\n',
  );
  return buf.toString();
}

const List<String> _allExpectedAnchorSlugs = <String>[
  'block-anchor',
  'user-content-block-anchor',
  '#user-content-block-anchor',
  'install',
  'user-content-install',
  'intro',
  'html-head',
  'user-content-html-head',
  'hero',
  'primary-id',
  'secondary-name',
  'link-anchor',
  'open-html-details',
];

Future<void> _verifyAllHtmlAnchorsScroll(
  WidgetTester tester, {
  required MarkdownController controller,
  required ScrollController scrollController,
}) async {
  for (final String slug in _allExpectedAnchorSlugs) {
    scrollController.jumpTo(0.0);
    await tester.pumpAndSettle();
    expect(scrollController.offset, equals(0.0));
    final bool ok = await _scrollAnchor(tester, controller, slug);
    expect(ok, isTrue, reason: 'scrollToAnchor("$slug") must return true');
    expect(
      scrollController.offset,
      greaterThan(0.0),
      reason: 'scrollToAnchor("$slug") must scroll off-screen target into view',
    );
  }
}

void main() {
  const MarkdownOptions resolveOpts = MarkdownOptions(
    resolveHtml: true,
    headingSlugStyle: MarkdownSlugStyle.github,
  );

  group('Test 1: off-screen HTML anchors and user-content- normalization', () {
    testWidgets(
      'MarkdownView (scrollable) scrolls to all off-screen HTML anchors',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Failing to canonicalize 'user-content-' in _normalizeAnchor.
        // (b) Dropping attrs['id'] on <div>/<p> or LinkNode._anchorId in _rebuildLinkNode.
        // (c) Omitting MarkdownAnchorTarget on _buildAlignedBlock or _buildLinkSpan.
        // (d) Failing to walk HtmlBlockNode.resolvedBlocks in findAnchorBlockPath.
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView(
                  _buildOffscreenHtmlAnchorDoc(),
                  options: resolveOpts,
                  controller: controller,
                  scrollController: scrollController,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _verifyAllHtmlAnchorsScroll(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );

    testWidgets(
      'MarkdownView (scrollable: false) scrolls to all off-screen HTML anchors',
      (WidgetTester tester) async {
        // Mutation: omitting resolveHtml on MarkdownBlockRenderContext in
        // _NonScrollingPayloadHost (markdown_view.dart).
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        controller.attachScrollController(scrollController);
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: MarkdownView(
                    _buildOffscreenHtmlAnchorDoc(),
                    options: resolveOpts,
                    controller: controller,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _verifyAllHtmlAnchorsScroll(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );

    testWidgets(
      'SliverMarkdownDocument scrolls to all off-screen HTML anchors',
      (WidgetTester tester) async {
        // Mutation: omitting resolveHtml on MarkdownBlockRenderContext in
        // sliver_markdown_document.dart.
        final MarkdownDocument doc = const MarkdownEngine().parse(
          _buildOffscreenHtmlAnchorDoc(),
          options: resolveOpts,
        );
        final ScrollController scrollController = ScrollController();
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        controller.attachScrollController(scrollController);
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: CustomScrollView(
                  controller: scrollController,
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: doc,
                      controller: controller,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _verifyAllHtmlAnchorsScroll(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );

    testWidgets(
      'MarkdownView.streaming scrolls to all off-screen HTML anchors',
      (WidgetTester tester) async {
        // Mutation: dropping resolveHtml or HTML anchor resolution in
        // MarkdownView.streaming.
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: resolveOpts,
        );
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          stream.dispose();
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  markdownController: controller,
                  scrollController: scrollController,
                  selectable: false,
                ),
              ),
            ),
          ),
        );

        final String src = _buildOffscreenHtmlAnchorDoc();
        const int step = 128;
        for (int i = 0; i < src.length; i += step) {
          final int end = i + step > src.length ? src.length : i + step;
          stream.append(src.substring(i, end));
          await tester.pump();
        }
        stream.finish();
        await tester.pumpAndSettle();

        await _verifyAllHtmlAnchorsScroll(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );
  });

  group(
    'Test 2: HTML <details> DetailsBlockNode stability and enclosing path',
    () {
      testWidgets('findAnchorBlockPath and blockPathAtLine expose enclosing DetailsBlockNode '
          'paths with stable blockIds across reconcileBlockIds while leaving closed '
          '<details> closed in Card 8', (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Failing to resolve HTML <details> into DetailsBlockNodes with rebound blockIds.
        // (b) Failing to descend into HtmlBlockNode.resolvedBlocks in findAnchorBlockPath
        //     or blockPathAtLine.
        // (c) Treating summaryInlines matches as body descendants instead of path.last.
        // (d) Opening closed <details> on scrollToAnchor in Card 8.
        const String src =
            '<details>\n'
            '<summary>Outer MD</summary>\n\n'
            '<details>\n'
            '<summary>Inner MD</summary>\n\n'
            '### Deep MD\n\n'
            '</details>\n\n'
            '</details>\n\n'
            '<div>\n'
            '  <details>\n'
            '    <summary>HTML S</summary>\n'
            '    <details>\n'
            '      <summary>Inner HTML S</summary>\n'
            '      <h2>Deep HTML</h2>\n'
            '      <p><a id="html-deep-anchor"></a>Target</p>\n'
            '    </details>\n'
            '  </details>\n'
            '</div>\n\n'
            '<details>\n'
            '<summary><a id="summary-anchor"></a>Sum</summary>\n\n'
            'Summary body\n\n'
            '</details>\n';

        final MarkdownDocument doc = const MarkdownEngine().parse(
          src,
          options: resolveOpts,
        );
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        // Verify nested Markdown <details> path.
        final List<MarkdownBlockNode>? mdPath = findAnchorBlockPath(
          controller,
          'deep-md',
        );
        expect(mdPath, isNotNull);
        expect(mdPath, hasLength(3));
        expect(mdPath![0], isA<DetailsBlockNode>());
        expect(mdPath[1], isA<DetailsBlockNode>());
        expect(mdPath[2], isA<HeadingNode>());
        final List<MarkdownBlockNode> mdLinePath = doc.blockPathAtLine(
          mdPath[2].span.startLine,
        );
        expect(
          mdLinePath.map((MarkdownBlockNode b) => b.blockId).toList(),
          mdPath.map((MarkdownBlockNode b) => b.blockId).toList(),
        );

        // Verify nested HTML-block <details> paths (heading and inline anchor).
        final List<MarkdownBlockNode>? htmlHeadingPath = findAnchorBlockPath(
          controller,
          'user-content-deep-html',
        );
        expect(htmlHeadingPath, isNotNull);
        expect(htmlHeadingPath, hasLength(5));
        expect(htmlHeadingPath![0], isA<HtmlBlockNode>());
        expect(htmlHeadingPath[1], isA<AlignedBlockNode>());
        expect(htmlHeadingPath[2], isA<DetailsBlockNode>());
        expect(htmlHeadingPath[3], isA<DetailsBlockNode>());
        expect(htmlHeadingPath[4], isA<HeadingNode>());
        final List<MarkdownBlockNode> htmlHeadingLinePath = doc.blockPathAtLine(
          htmlHeadingPath[4].span.startLine,
        );
        expect(
          htmlHeadingLinePath.map((MarkdownBlockNode b) => b.blockId).toList(),
          htmlHeadingPath.map((MarkdownBlockNode b) => b.blockId).toList(),
        );

        final List<MarkdownBlockNode>? htmlAnchorPath = findAnchorBlockPath(
          controller,
          'html-deep-anchor',
        );
        expect(htmlAnchorPath, isNotNull);
        expect(htmlAnchorPath, hasLength(5));
        expect(htmlAnchorPath![0], isA<HtmlBlockNode>());
        expect(htmlAnchorPath[1], isA<AlignedBlockNode>());
        expect(htmlAnchorPath[2], isA<DetailsBlockNode>());
        expect(htmlAnchorPath[3], isA<DetailsBlockNode>());
        expect(htmlAnchorPath[4], isA<ParagraphNode>());
        final List<MarkdownBlockNode> htmlAnchorLinePath = doc.blockPathAtLine(
          htmlAnchorPath[4].span.startLine,
        );
        expect(
          htmlAnchorLinePath.map((MarkdownBlockNode b) => b.blockId).toList(),
          htmlAnchorPath.map((MarkdownBlockNode b) => b.blockId).toList(),
        );

        // Verify summary anchor ends at DetailsBlockNode itself (zero strict ancestors).
        final List<MarkdownBlockNode>? summaryPath = findAnchorBlockPath(
          controller,
          'summary-anchor',
        );
        expect(summaryPath, isNotNull);
        expect(summaryPath, hasLength(1));
        expect(summaryPath!.last, isA<DetailsBlockNode>());

        // Verify stable DetailsBlockNode blockIds across reconcileBlockIds after prepend.
        final MarkdownDocument prependedRaw = const MarkdownEngine().parse(
          'Intro\n\n$src',
          options: resolveOpts,
        );
        final MarkdownDocument reconciled = reconcileBlockIds(
          doc,
          prependedRaw,
        );
        final MarkdownController reconciledController = MarkdownController(
          initialDocument: reconciled,
        );
        addTearDown(reconciledController.dispose);
        final List<MarkdownBlockNode>? nextMdPath = findAnchorBlockPath(
          reconciledController,
          'deep-md',
        );
        final List<MarkdownBlockNode>? nextHtmlPath = findAnchorBlockPath(
          reconciledController,
          'html-deep-anchor',
        );
        expect(nextMdPath![0].blockId, mdPath[0].blockId);
        expect(nextMdPath[1].blockId, mdPath[1].blockId);
        expect(nextHtmlPath![0].blockId, htmlAnchorPath[0].blockId);
        expect(nextHtmlPath[1].blockId, htmlAnchorPath[1].blockId);
        expect(nextHtmlPath[2].blockId, htmlAnchorPath[2].blockId);
        expect(nextHtmlPath[3].blockId, htmlAnchorPath[3].blockId);

        // Mount view and verify Card 8 scrollToAnchor leaves closed <details> closed.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  document: doc,
                  controller: controller,
                  scrollController: scrollController,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Deep HTML'), findsNothing);
        expect(await _scrollAnchor(tester, controller, 'deep-html'), isFalse);
        expect(find.text('Deep HTML'), findsNothing);
      });
    },
  );

  group('Test 3: <picture> light/dark switching, metadata forwarding, and '
      'default-path invariance for <details> and <tt>', () {
    testWidgets(
      'forwards <picture> light/dark srcset and metadata under resolveHtml: true '
      'with zero reparses on theme toggle, while keeping resolveHtml: false identical',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // (a) Leaking selectPictureSource, 'Details' header fallback, or case 'tt'
        //     onto resolveHtml: false.
        // (b) Omitting title, width, height, widthText, heightText, or align when
        //     constructing synthetic ImageNode from PictureInlineNode.
        // (c) Reparsing HtmlBlockNode fragments when toggling light/dark theme.
        const String src =
            '<picture>\n'
            '  <source media="(prefers-color-scheme: dark)" srcset="https://example.org/logo-dark.png 1x, https://example.org/logo-dark-2x.png 2x">\n'
            '  <source media="(prefers-color-scheme: light)" srcset="https://example.org/logo-light.png 1x, https://example.org/logo-light-2x.png 2x">\n'
            '  <img alt="Brand Logo" width="240" height="60" align="center" title="Brand" src="https://example.org/fallback.png">\n'
            '</picture>\n\n'
            'Inline <picture><source media="(prefers-color-scheme: dark)" srcset="https://example.org/in-dark.png 1x"><source media="(prefers-color-scheme: light)" srcset="https://example.org/in-light.png 1x"><img alt="Inline Logo" width="120" height="30" align="left" title="InlineTitle" src="https://example.org/in-fallback.png"></picture>.\n\n'
            '<p><img src="https://example.org/banner.png" width="50%" align="right" alt="Half"></p>\n\n'
            '<details>\n\n'
            'No summary\n\n'
            '</details>\n\n'
            'Code <tt>mono</tt> text.\n';

        final MarkdownDocument resolvedDoc = const MarkdownEngine().parse(
          src,
          options: resolveOpts,
        );
        final List<ImageNode> captured = <ImageNode>[];
        bool isDark = false;
        late StateSetter setHostState;

        debugResetHtmlFragmentParseCount();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return SingleChildScrollView(
                    child: MarkdownView.document(
                      document: resolvedDoc,
                      theme: isDark
                          ? const MarkdownThemeData.dark()
                          : const MarkdownThemeData.light(),
                      scrollable: false,
                      selectable: false,
                      delegates: MarkdownBuilderDelegates(
                        imagePolicy: MarkdownImagePolicy.load,
                        imageBuilder: (BuildContext _, ImageNode node) {
                          captured.add(node);
                          return SizedBox(
                            key: ValueKey<String>('img-${node.alt}'),
                            width: 10.0,
                            height: 10.0,
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(debugHtmlFragmentParseCount, 0);
        final ImageNode lightBlockPic = captured.firstWhere(
          (ImageNode n) => n.alt == 'Brand Logo',
        );
        expect(lightBlockPic.destination, 'https://example.org/logo-light.png');
        expect(lightBlockPic.width, 240);
        expect(lightBlockPic.height, 60);
        expect(lightBlockPic.widthText, '240');
        expect(lightBlockPic.heightText, '60');
        expect(lightBlockPic.title, 'Brand');
        expect(lightBlockPic.align, 'center');

        final ImageNode lightInlinePic = captured.firstWhere(
          (ImageNode n) => n.alt == 'Inline Logo',
        );
        expect(lightInlinePic.destination, 'https://example.org/in-light.png');
        expect(lightInlinePic.width, 120);
        expect(lightInlinePic.height, 30);
        expect(lightInlinePic.title, 'InlineTitle');
        expect(lightInlinePic.align, 'left');

        final ImageNode percentImg = captured.firstWhere(
          (ImageNode n) => n.alt == 'Half',
        );
        expect(percentImg.width, isNull);
        expect(percentImg.widthText, '50%');
        expect(percentImg.align, 'right');

        // Summary-less <details> shows 'Details' fallback under resolveHtml:
        // true. The floated image before it may reach it, so its summary is
        // a flow text.
        expect(_drawnText('Details'), findsOneWidget);

        // <tt>mono</tt> uses monospace code font under resolveHtml: true.
        final MarkdownThemeData lightTheme = const MarkdownThemeData.light();
        String? ttFontFamilyResolved;
        // The floated image before the paragraph may reach it, so a flow
        // text draws it.
        _drawnSpanHolding(tester, 'mono').visitChildren((InlineSpan span) {
          if (span is TextSpan && span.text == 'mono') {
            ttFontFamilyResolved = span.style?.fontFamily;
          }
          return true;
        });
        expect(ttFontFamilyResolved, lightTheme.effectiveCodeFontFamily);

        // Toggle to dark theme: zero HTML fragment reparses, dark sources chosen.
        captured.clear();
        setHostState(() => isDark = true);
        await tester.pumpAndSettle();
        expect(debugHtmlFragmentParseCount, 0);

        final ImageNode darkBlockPic = captured.firstWhere(
          (ImageNode n) => n.alt == 'Brand Logo',
        );
        expect(darkBlockPic.destination, 'https://example.org/logo-dark.png');
        expect(darkBlockPic.width, 240);
        expect(darkBlockPic.height, 60);
        expect(darkBlockPic.widthText, '240');
        expect(darkBlockPic.heightText, '60');
        expect(darkBlockPic.title, 'Brand');
        expect(darkBlockPic.align, 'center');

        final ImageNode darkInlinePic = captured.firstWhere(
          (ImageNode n) => n.alt == 'Inline Logo',
        );
        expect(darkInlinePic.destination, 'https://example.org/in-dark.png');

        // Under resolveHtml: false, <details>, <tt>, and <picture> stay on default behavior.
        captured.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownView(
                  src,
                  options: const MarkdownOptions(),
                  theme: lightTheme,
                  scrollable: false,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    imagePolicy: MarkdownImagePolicy.load,
                    imageBuilder: (BuildContext _, ImageNode node) {
                      captured.add(node);
                      return SizedBox(
                        key: ValueKey<String>('def-img-${node.alt}'),
                        width: 10.0,
                        height: 10.0,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ImageNode defaultBlockPic = captured.firstWhere(
          (ImageNode n) => n.alt == 'Brand Logo',
        );
        expect(defaultBlockPic.destination, 'https://example.org/fallback.png');
        expect(defaultBlockPic.title, isNull);
        expect(defaultBlockPic.width, isNull);
        expect(defaultBlockPic.widthText, isNull);
        expect(defaultBlockPic.align, isNull);

        expect(_drawnText('Details'), findsNothing);

        String? ttFontFamilyDefault;
        final FastMarkdownText ttRichDefault = tester.widget<FastMarkdownText>(
          find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText.contains('mono'),
          ),
        );
        ttRichDefault.textSpan!.visitChildren((InlineSpan span) {
          if (span is TextSpan && span.text == 'mono') {
            ttFontFamilyDefault = span.style?.fontFamily;
          }
          return true;
        });
        expect(
          ttFontFamilyDefault,
          isNot(equals(lightTheme.effectiveCodeFontFamily)),
        );
      },
    );
  });

  group('Test 4: inline <a href> interactive tap across MarkdownView and '
      'MarkdownView.streaming', () {
    const String tapDoc =
        'Read <a href="https://example.org/docs" title="Docs">the guide</a> '
        'and **<a href="https://example.org/bold">bold link</a>**.\n\n'
        '| Col |\n'
        '| :--- |\n'
        '| <a href="https://example.org/cell">cell link</a> |\n';

    testWidgets(
      'tapping inline <a href> in MarkdownView fires onTapLink under resolveHtml: true '
      'and does not fire under resolveHtml: false',
      (WidgetTester tester) async {
        // Mutation: failing to pair inline <a href> inside emphasis or enabling it
        // when resolveHtml is false.
        final List<(String, String?)> tapped = <(String, String?)>[];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView(
                  tapDoc,
                  options: resolveOpts,
                  scrollable: false,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    onTapLink: (String dest, String? title) {
                      tapped.add((dest, title));
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _tapSubstringInMarkdownText(tester, 'the guide');
        await _tapSubstringInMarkdownText(tester, 'bold link');
        await _tapSubstringInMarkdownText(tester, 'cell link');
        expect(tapped, <(String, String?)>[
          ('https://example.org/docs', 'Docs'),
          ('https://example.org/bold', null),
          ('https://example.org/cell', null),
        ]);

        // Under resolveHtml: false, tapping fires neither callback.
        tapped.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView(
                  tapDoc,
                  options: const MarkdownOptions(),
                  scrollable: false,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    onTapLink: (String dest, String? title) {
                      tapped.add((dest, title));
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _tapSubstringInMarkdownText(tester, 'the guide');
        await _tapSubstringInMarkdownText(tester, 'bold link');
        await _tapSubstringInMarkdownText(tester, 'cell link');
        expect(tapped, isEmpty);
      },
    );

    testWidgets(
      'tapping inline <a href> in MarkdownView.streaming fires onTapLink under resolveHtml: true',
      (WidgetTester tester) async {
        // Mutation: streaming view dropping inline <a href> pairing under resolveHtml: true.
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: resolveOpts,
        );
        addTearDown(stream.dispose);
        final List<(String, String?)> tapped = <(String, String?)>[];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  selectable: false,
                  delegates: MarkdownBuilderDelegates(
                    onTapLink: (String dest, String? title) {
                      tapped.add((dest, title));
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        stream.append(tapDoc);
        stream.finish();
        await tester.pumpAndSettle();

        await _tapSubstringInMarkdownText(tester, 'the guide');
        await _tapSubstringInMarkdownText(tester, 'bold link');
        await _tapSubstringInMarkdownText(tester, 'cell link');
        expect(tapped, <(String, String?)>[
          ('https://example.org/docs', 'Docs'),
          ('https://example.org/bold', null),
          ('https://example.org/cell', null),
        ]);
      },
    );
  });

  group('fix-round coverage', () {
    testWidgets('default options keep user-content- as part of the slug, so '
        '"foo" and "user-content-foo" name different headings', (
      WidgetTester tester,
    ) async {
      // Mutation: stripping `user-content-` in _normalizeAnchor regardless of
      // MarkdownOptions.resolveHtml.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String src = '## foo\n\nBody\n\n## user-content-foo\n\nEnd\n';
      for (final bool resolve in <bool>[false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView(
                  src,
                  options: MarkdownOptions(resolveHtml: resolve),
                  controller: controller,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final String? first = findAnchorBlockPath(
          controller,
          'foo',
        )?.whereType<HeadingNode>().single.text;
        final String? second = findAnchorBlockPath(
          controller,
          'user-content-foo',
        )?.whereType<HeadingNode>().single.text;
        expect(first, 'foo', reason: 'resolveHtml=$resolve');
        expect(
          second,
          resolve ? 'foo' : 'user-content-foo',
          reason: 'resolveHtml=$resolve',
        );
      }
    });

    testWidgets('MarkdownBlockScope.spanOf on a nested HTML <details> child '
        'follows the child after a preceding edit', (
      WidgetTester tester,
    ) async {
      // Mutation: findNestedBlockSpanById returning null for HtmlBlockNode.
      const String htmlBlock =
          '<div>\n'
          '<details open>\n'
          '<summary>S</summary>\n'
          '<h2>Inside Heading</h2>\n'
          '</details>\n'
          '</div>\n';
      const String base = 'Lead\n\n$htmlBlock';
      const String edited = 'Extra one\n\nExtra two\n\n$base';
      const MarkdownEngine engine = MarkdownEngine();
      final MarkdownDocument doc0 = engine.parse(base, options: resolveOpts);
      final MarkdownDocument doc1 = reconcileBlockIds(
        doc0,
        engine.parse(edited, options: resolveOpts),
      );

      HeadingNode headingIn(MarkdownDocument d) {
        HeadingNode? found;
        void walk(List<MarkdownBlockNode> blocks) {
          for (final MarkdownBlockNode b in blocks) {
            if (found != null) {
              return;
            }
            switch (b) {
              case HeadingNode():
                if (b.text == 'Inside Heading') {
                  found = b;
                }
              case HtmlBlockNode():
                walk(b.resolvedBlocks);
              case AlignedBlockNode():
                walk(b.children);
              case DetailsBlockNode():
                walk(b.children);
              default:
                break;
            }
          }
        }

        walk(d.blocks);
        return found!;
      }

      final HeadingNode h0 = headingIn(doc0);
      final HeadingNode h1 = headingIn(doc1);
      expect(h1.blockId, h0.blockId);
      final HtmlBlockNode html0 = doc0.blocks.last as HtmlBlockNode;
      final HtmlBlockNode html1 = doc1.blocks.last as HtmlBlockNode;
      expect(findNestedBlockSpanById(html0, h0.blockId), h0.span);
      expect(findNestedBlockSpanById(html1, h1.blockId), h1.span);
      expect(findNestedBlockSpanById(html1, 'no-such-id'), isNull);
      expect(h1.span.startLine, isNot(h0.span.startLine));

      Future<void> pumpDoc(MarkdownDocument d) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.document(
                  document: d,
                  scrollable: false,
                  selectable: false,
                  delegates: const MarkdownBuilderDelegates(
                    buildersReadPositionsLate: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpDoc(doc0);
      final ValueListenable<SourceSpan> span = MarkdownBlockScope.spanOf(
        tester.element(
          find.byWidgetPredicate(
            (Widget w) =>
                w is FastMarkdownText && w.plainText.contains('Inside Heading'),
          ),
        ),
      );
      expect(span.value, h0.span);

      await pumpDoc(doc1);
      expect(span.value, h1.span);
    });

    testWidgets('MarkdownBlockScope.spanOf on the only child resolved from an '
        'HTML block follows it after a preceding edit', (
      WidgetTester tester,
    ) async {
      // Mutation: findNestedBlockSpanById returning null for HtmlBlockNode
      // (the single-child update path drops the handle).
      const MarkdownEngine engine = MarkdownEngine();
      const String base = 'Lead\n\n<h2>Only</h2>\n';
      const String edited = 'Extra one\n\nExtra two\n\n$base';
      final MarkdownDocument doc0 = engine.parse(base, options: resolveOpts);
      final MarkdownDocument doc1 = reconcileBlockIds(
        doc0,
        engine.parse(edited, options: resolveOpts),
      );
      HeadingNode only(MarkdownDocument d) =>
          (d.blocks.last as HtmlBlockNode).resolvedBlocks.single as HeadingNode;
      Future<void> pumpDoc(MarkdownDocument d) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.document(
                  document: d,
                  scrollable: false,
                  selectable: false,
                  delegates: const MarkdownBuilderDelegates(
                    buildersReadPositionsLate: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpDoc(doc0);
      final ValueListenable<SourceSpan> span = MarkdownBlockScope.spanOf(
        tester.element(
          find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == 'Only',
          ),
        ),
      );
      expect(span.value, only(doc0).span);
      await pumpDoc(doc1);
      expect(only(doc1).span, isNot(only(doc0).span));
      expect(span.value, only(doc1).span);
    });
  });

  group('engine HTML tag set', () {
    const MarkdownOptions engineOpts = MarkdownOptions(
      resolveHtml: true,
      htmlTagSet: MarkdownHtmlTagSet.engine,
    );

    Future<void> pumpView(
      WidgetTester tester,
      String source,
      MarkdownOptions options, {
      MarkdownController? controller,
      ScrollController? scrollController,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600.0,
              height: 300.0,
              child: MarkdownView(
                source,
                options: options,
                controller: controller,
                scrollController: scrollController,
                selectable: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Mutation: remove `u` from `engineHtmlPhrasingTags` (the underline is
    // lost).
    testWidgets('phrasing tags draw as with resolveHtml off', (
      WidgetTester tester,
    ) async {
      const String source =
          'A <abbr title="X Y">XY</abbr> <mark>m</mark> <u>u</u> '
          '<small>s</small> <cite>c</cite> <dfn>d</dfn>.';
      // Every text widget's span tree: the paragraph's, which holds the
      // abbreviation's text in its run.
      List<String> spans() => tester
          .widgetList<Text>(
            find.byWidgetPredicate(
              (Widget w) => w is Text && w.textSpan != null,
            ),
          )
          .map(
            (Text t) => t.textSpan!.toStringDeep().replaceAll(
              RegExp('#[0-9a-f]{5}'),
              '',
            ),
          )
          .toList();
      await pumpView(tester, source, const MarkdownOptions());
      final List<String> off = spans();
      await pumpView(tester, source, engineOpts);
      final List<String> on = spans();
      expect(on, off);
      expect(on, hasLength(1));
      expect(on.join(), contains('TextDecoration.underline'));
      expect(on.join(), contains('"XY"'));
    });

    // Mutation: the top-level caption built as GitHub's plain paragraph in
    // place of `_engineCaptionBlock`.
    testWidgets('a table caption is centred directly above the table', (
      WidgetTester tester,
    ) async {
      await pumpView(
        tester,
        '<table><caption>Cap</caption><tr><td>cell</td></tr></table>',
        engineOpts,
      );
      final Finder caption = find.byWidgetPredicate(
        (Widget w) => w is FastMarkdownText && w.plainText == 'Cap',
      );
      final Finder cell = find.byWidgetPredicate(
        (Widget w) => w is FastMarkdownText && w.plainText == 'cell',
      );
      expect(
        tester.widget<FastMarkdownText>(caption).resolvedTextAlign,
        TextAlign.center,
      );
      expect(
        tester.getRect(caption).bottom,
        lessThanOrEqualTo(tester.getRect(cell).top),
      );
    });

    // Mutations: build the aligned block with `anchorId: null`; emit no
    // anchor for a kept paragraph tag (the `m`, `mk` and `bx` slugs fail);
    // emit none for one inside an open link (the `lm`, `lmk` and `hu` slugs
    // fail).
    testWidgets('scrollToAnchor reaches each kept phrasing tag id', (
      WidgetTester tester,
    ) async {
      final StringBuffer buf = StringBuffer();
      for (int i = 1; i <= 40; i++) {
        buf.writeln('Spacer paragraph $i.\n');
      }
      buf.writeln('<center id="c">Mid</center>\n');
      buf.writeln('Small <small id="m">here</small>.\n');
      buf.writeln(
        '[Linked <small id="lm">here</small>](https://example.com)\n',
      );
      buf.writeln('<a href="https://example.com">a <u id="hu">b</u></a>\n');
      buf.writeln('Marked <mark id="mk">here</mark>.\n');
      buf.writeln('[Linked <mark id="lmk">here</mark>](https://example.com)\n');
      buf.writeln('Bold <b id="bx">here</b>.\n');
      final MarkdownController controller = MarkdownController();
      final ScrollController scrollController = ScrollController();
      addTearDown(() {
        controller.dispose();
        scrollController.dispose();
      });
      await pumpView(
        tester,
        buf.toString(),
        engineOpts,
        controller: controller,
        scrollController: scrollController,
      );
      for (final String slug in <String>[
        'c',
        'm',
        'lm',
        'hu',
        'mk',
        'lmk',
        'bx',
      ]) {
        scrollController.jumpTo(0.0);
        await tester.pumpAndSettle();
        expect(await _scrollAnchor(tester, controller, slug), isTrue);
        expect(scrollController.offset, greaterThan(0.0), reason: slug);
      }
    });
  });
}
