import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ScrollCacheExtent, SelectionRegistrar;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        AlignedBlockScope,
        HtmlInheritedContext,
        HtmlWrapperEntry,
        HtmlWrapperKind,
        attachHtmlInheritedContext,
        createFrozenAlignedBlockNode,
        createFrozenBlockQuoteNode,
        createFrozenCodeBlockNode,
        createFrozenHeadingNode,
        createFrozenListItemNode,
        createFrozenListNode,
        createFrozenMathBlockNode,
        createFrozenParagraphNode,
        createFrozenStrongNode,
        createFrozenTableNode,
        freezeFreshList;
// ignore: implementation_imports
import 'package:markdown_engine/src/block_direction.dart' show HtmlDirection;
// ignore: implementation_imports
import 'package:markdown_engine/src/document.dart' show createFrozenDocument;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockRenderContext, nestedInsetMemoFor;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_scope.dart'
    show RootBlockSpanHandle;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText, MarkdownRenderEnvironment;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show isCanvasSupportedBlock;
import 'package:tex_math_flutter/tex_math_flutter.dart'
    show TexMath, TexMathTheme;

const MarkdownThemeData _lightTheme = MarkdownThemeData.light();
const MarkdownOptions _githubOptions = MarkdownOptions.github();
const MarkdownOptions _githubCommentOptions = MarkdownOptions.githubComment();
const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

Widget _wrapSliver({
  required MarkdownDocument document,
  ScrollController? controller,
  MarkdownController? markdownController,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool selectable = false,
  Key? scrollViewKey,
  Size size = const Size(800.0, 600.0),
  ScrollCacheExtent? scrollCacheExtent,
}) {
  final Widget scrollView = CustomScrollView(
    key: scrollViewKey,
    controller: controller,
    scrollCacheExtent: scrollCacheExtent,
    slivers: <Widget>[
      SliverMarkdownDocument(
        document: document,
        controller: markdownController,
        theme: _lightTheme,
        delegates: delegates,
      ),
    ],
  );
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: selectable ? SelectionArea(child: scrollView) : scrollView,
        ),
      ),
    ),
  );
}

TextStyle _leafStyleFor(WidgetTester tester, String text) {
  final Finder finder = find.text(text);
  expect(finder, findsOneWidget, reason: 'Expected single text "$text"');
  final FastMarkdownText widget = tester.widget<FastMarkdownText>(finder);
  TextStyle? matched;
  void walk(InlineSpan? span, TextStyle inherited) {
    if (span is! TextSpan) {
      return;
    }
    final TextStyle merged = inherited.merge(span.style);
    if (span.text == text) {
      matched = merged;
    }
    for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
      walk(child, merged);
    }
  }

  walk(widget.textSpan, widget.effectiveStyle);
  return matched ?? widget.effectiveStyle;
}

Finder _headingDividerBoxes(MarkdownThemeData theme) {
  final double thickness = theme.blockMetrics.headingDividerThickness;
  return find.byWidgetPredicate((Widget w) {
    if (w is! ColoredBox || w.color != theme.border) {
      return false;
    }
    final Widget? child = w.child;
    return child is SizedBox &&
        child.width == double.infinity &&
        child.height == thickness;
  });
}

void main() {
  group('sliver row rebuild on HtmlInheritedContext toggle', () {
    // Mutation: ignore HtmlInheritedContext in contentHash or
    // MarkdownBlockRenderContext.operator == (sliver row serves stale bold or
    // h1 widget after toggling to italic or h3).
    testWidgets(
      'rebuilds mounted sliver rows when parseIncremental toggles <b> to <i> and <h1> to <h3>',
      (WidgetTester tester) async {
        const String src1 =
            '<b>\n<pre>sample</pre>\n</b>\n\n'
            '<h1>Head <table><tr><td>c</td></tr></table></h1>\n';
        final MarkdownDocument doc1 = _engine.parse(
          src1,
          options: _githubOptions,
        );

        await tester.pumpWidget(_wrapSliver(document: doc1));
        await tester.pump();

        final TextStyle codeBefore = _leafStyleFor(tester, 'sample');
        expect(codeBefore.fontWeight, FontWeight.w700);
        expect(codeBefore.fontStyle, isNot(FontStyle.italic));

        final TextStyle cellBefore = _leafStyleFor(tester, 'c');
        expect(cellBefore.fontSize, _lightTheme.fontSize * _lightTheme.h1Scale);
        expect(cellBefore.fontWeight, _lightTheme.headingFontWeight);
        expect(_headingDividerBoxes(_lightTheme), findsOneWidget);

        // Toggle <b> -> <i> on the code block.
        const String src2 =
            '<i>\n<pre>sample</pre>\n</i>\n\n'
            '<h1>Head <table><tr><td>c</td></tr></table></h1>\n';
        final IncrementalParseResult inc1 = _incremental.parseIncremental(
          src2,
          previousDocument: doc1,
          editStartOffset: 0,
          editOldEndOffset: '<b>\n<pre>sample</pre>\n</b>'.length,
          editNewEndOffset: '<i>\n<pre>sample</pre>\n</i>'.length,
          options: _githubOptions,
        );

        await tester.pumpWidget(_wrapSliver(document: inc1.document));
        await tester.pump();

        final TextStyle codeAfter = _leafStyleFor(tester, 'sample');
        expect(codeAfter.fontStyle, FontStyle.italic);
        expect(codeAfter.fontWeight, isNot(FontWeight.w700));

        // Toggle <h1> -> <h3> on the heading-group table.
        const String src3 =
            '<i>\n<pre>sample</pre>\n</i>\n\n'
            '<h3>Head <table><tr><td>c</td></tr></table></h3>\n';
        final int hStart = src2.indexOf('<h1>');
        final IncrementalParseResult inc2 = _incremental.parseIncremental(
          src3,
          previousDocument: inc1.document,
          editStartOffset: hStart,
          editOldEndOffset: src2.length,
          editNewEndOffset: src3.length,
          options: _githubOptions,
        );

        await tester.pumpWidget(_wrapSliver(document: inc2.document));
        await tester.pump();

        final TextStyle cellAfter = _leafStyleFor(tester, 'c');
        expect(cellAfter.fontSize, _lightTheme.fontSize * _lightTheme.h3Scale);
        expect(_headingDividerBoxes(_lightTheme), findsNothing);
      },
    );

    testWidgets(
      'reconcileBlockIds and MarkdownBlockRenderContext equality invalidate cached sliver and nested rows when context toggles',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        const HtmlInheritedContext italicCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'i'),
          ],
        );
        const HtmlInheritedContext linkCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(
              kind: HtmlWrapperKind.link,
              tagName: 'a',
              destination: 'https://example.com/m',
            ),
          ],
        );
        const HtmlInheritedContext h1Ctx = HtmlInheritedContext(
          headingLevel: 1,
          endsHeadingGroup: true,
        );
        const HtmlInheritedContext h3Ctx = HtmlInheritedContext(
          headingLevel: 3,
          endsHeadingGroup: true,
        );

        final CodeBlockNode sharedNestedCode = createFrozenCodeBlockNode(
          blockId: 'nested-code',
          literal: 'nested\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );

        CodeBlockNode code1 = createFrozenCodeBlockNode(
          blockId: 'c1',
          literal: 'top\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );
        code1 = attachHtmlInheritedContext(code1, boldCtx);

        MathBlockNode math1 = createFrozenMathBlockNode(
          blockId: 'm1',
          latex: 'x',
          span: SourceSpan.zero,
        );
        math1 = attachHtmlInheritedContext(math1, linkCtx);

        TableNode table1 = createFrozenTableNode(
          blockId: 't1',
          alignments: const <TableAlignment>[TableAlignment.none],
          headers: const <TableCellNode>[],
          rows: const <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('cell')]),
            ],
          ],
          span: SourceSpan.zero,
        );
        table1 = attachHtmlInheritedContext(table1, h1Ctx);

        AlignedBlockNode container1 = createFrozenAlignedBlockNode(
          blockId: 'box-1',
          alignment: TableAlignment.none,
          children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            sharedNestedCode,
          ]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        container1 = attachHtmlInheritedContext(container1, boldCtx);

        final MarkdownDocument doc1 = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            code1,
            math1,
            table1,
            container1,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );

        await tester.pumpWidget(_wrapSliver(document: doc1));
        await tester.pump();

        expect(_leafStyleFor(tester, 'top').fontWeight, FontWeight.w700);
        expect(
          TexMathTheme.of(tester.element(find.byType(TexMath))).foreground,
          _lightTheme.effectiveLinkColor,
        );
        expect(
          _leafStyleFor(tester, 'cell').fontSize,
          _lightTheme.fontSize * _lightTheme.h1Scale,
        );
        expect(_headingDividerBoxes(_lightTheme), findsOneWidget);
        expect(_leafStyleFor(tester, 'nested').fontWeight, FontWeight.w700);

        CodeBlockNode code2 = createFrozenCodeBlockNode(
          blockId: 'c2',
          literal: 'top\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );
        code2 = attachHtmlInheritedContext(code2, italicCtx);

        final MathBlockNode math2 = createFrozenMathBlockNode(
          blockId: 'm2',
          latex: 'x',
          span: SourceSpan.zero,
        );

        TableNode table2 = createFrozenTableNode(
          blockId: 't2',
          alignments: const <TableAlignment>[TableAlignment.none],
          headers: const <TableCellNode>[],
          rows: const <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('cell')]),
            ],
          ],
          span: SourceSpan.zero,
        );
        table2 = attachHtmlInheritedContext(table2, h3Ctx);

        // Reuse the exact same child CodeBlockNode instance under a parent
        // whose inherited wrapper switches from bold to italic so nested-block
        // reuse depends on MarkdownBlockRenderContext.operator ==.
        AlignedBlockNode container2 = createFrozenAlignedBlockNode(
          blockId: 'box-1',
          alignment: TableAlignment.none,
          children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            sharedNestedCode,
          ]),
          anchorId: null,
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        container2 = attachHtmlInheritedContext(container2, italicCtx);

        final MarkdownDocument doc2 = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            code2,
            math2,
            table2,
            container2,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );
        final MarkdownDocument reconciled = reconcileBlockIds(doc1, doc2);
        for (int i = 0; i < 4; i++) {
          expect(
            identical(
              reconciled.blocks[i].contentIdentity,
              doc1.blocks[i].contentIdentity,
            ),
            isFalse,
            reason: 'Block $i contentIdentity must differ on context toggle',
          );
        }

        await tester.pumpWidget(_wrapSliver(document: reconciled));
        await tester.pump();

        expect(_leafStyleFor(tester, 'top').fontStyle, FontStyle.italic);
        expect(
          TexMathTheme.of(tester.element(find.byType(TexMath))).foreground,
          _lightTheme.foreground,
        );
        expect(
          _leafStyleFor(tester, 'cell').fontSize,
          _lightTheme.fontSize * _lightTheme.h3Scale,
        );
        expect(_headingDividerBoxes(_lightTheme), findsNothing);
        expect(_leafStyleFor(tester, 'nested').fontStyle, FontStyle.italic);

        // Direct MarkdownBlockRenderContext equality check across all inherited
        // fields.
        const MarkdownBlockRenderContext baseCtx = MarkdownBlockRenderContext(
          theme: _lightTheme,
          delegates: MarkdownBuilderDelegates(),
          urlPolicy: MarkdownUrlPolicy.strict(),
        );
        expect(
          baseCtx.withHtmlInherited(
            enclosingBlockLink: const HtmlWrapperEntry(
              kind: HtmlWrapperKind.link,
              tagName: 'a',
              destination: 'https://example.com',
            ),
            inheritedHeadingLevel: null,
            inheritedWrapperStyle: null,
            mountedWrapperAnchors: null,
          ),
          isNot(equals(baseCtx)),
        );
        expect(
          baseCtx.withHtmlInherited(
            enclosingBlockLink: null,
            inheritedHeadingLevel: 2,
            inheritedWrapperStyle: null,
            mountedWrapperAnchors: null,
          ),
          isNot(equals(baseCtx)),
        );
        expect(
          baseCtx.withHtmlInherited(
            enclosingBlockLink: null,
            inheritedHeadingLevel: null,
            inheritedWrapperStyle: const TextStyle(fontWeight: FontWeight.bold),
            mountedWrapperAnchors: null,
          ),
          isNot(equals(baseCtx)),
        );
        expect(
          baseCtx.withHtmlInherited(
            enclosingBlockLink: null,
            inheritedHeadingLevel: null,
            inheritedWrapperStyle: null,
            mountedWrapperAnchors: const <String>['anchor-1'],
          ),
          isNot(equals(baseCtx)),
        );
      },
    );

    testWidgets(
      'block-local distributed list edited in item 2 keeps all three items bold after parseIncremental and list reconciliation',
      (WidgetTester tester) async {
        const String listBefore =
            '<b>\n<ul><li>one</li><li>two</li><li>three</li></ul>\n</b>\n';
        const String listAfter =
            '<b>\n<ul><li>one</li><li>two edited</li><li>three</li></ul>\n</b>\n';

        final MarkdownDocument docBefore = _engine.parse(
          listBefore,
          options: _githubOptions,
        );
        await tester.pumpWidget(_wrapSliver(document: docBefore));
        await tester.pump();

        expect(_leafStyleFor(tester, 'one').fontWeight, FontWeight.w700);
        expect(_leafStyleFor(tester, 'two').fontWeight, FontWeight.w700);
        expect(_leafStyleFor(tester, 'three').fontWeight, FontWeight.w700);

        final int editStart = listBefore.indexOf('two');
        final IncrementalParseResult inc = _incremental.parseIncremental(
          listAfter,
          previousDocument: docBefore,
          editStartOffset: editStart,
          editOldEndOffset: editStart + 'two'.length,
          editNewEndOffset: editStart + 'two edited'.length,
          options: _githubOptions,
        );

        await tester.pumpWidget(_wrapSliver(document: inc.document));
        await tester.pump();

        expect(_leafStyleFor(tester, 'one').fontWeight, FontWeight.w700);
        expect(_leafStyleFor(tester, 'two edited').fontWeight, FontWeight.w700);
        expect(_leafStyleFor(tester, 'three').fontWeight, FontWeight.w700);

        // Verify list-plan reconciliation preserves HtmlInheritedContext across
        // an item-2 edit when items carry code blocks styled strictly by
        // inherited wrapper context.
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );

        ListNode buildBoldCodeList(String midLiteral, String prefix) {
          ListItemNode makeItem(String id, String text) {
            final CodeBlockNode code = createFrozenCodeBlockNode(
              blockId: '$id-code',
              literal: '$text\n',
              info: '',
              language: null,
              isFenced: true,
              span: SourceSpan.zero,
            );
            return createFrozenListItemNode(
              blockId: id,
              taskState: null,
              children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
                code,
              ]),
              span: SourceSpan.zero,
              direction: HtmlDirection.none,
            );
          }

          ListNode list = createFrozenListNode(
            blockId: '$prefix-list',
            ordered: false,
            start: 1,
            tight: true,
            delimiter: '-',
            items: freezeFreshList<ListItemNode>(<ListItemNode>[
              makeItem('$prefix-i0', 'alpha'),
              makeItem('$prefix-i1', midLiteral),
              makeItem('$prefix-i2', 'gamma'),
            ]),
            span: SourceSpan.zero,
          );
          list = attachHtmlInheritedContext(list, boldCtx);
          return list;
        }

        final MarkdownDocument prevListDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            buildBoldCodeList('beta', 'prev'),
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );
        final MarkdownDocument nextListDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            buildBoldCodeList('beta edited', 'next'),
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );
        final MarkdownDocument reconciledListDoc = reconcileBlockIds(
          prevListDoc,
          nextListDoc,
        );

        await tester.pumpWidget(_wrapSliver(document: prevListDoc));
        await tester.pump();
        await tester.pumpWidget(_wrapSliver(document: reconciledListDoc));
        await tester.pump();

        expect(_leafStyleFor(tester, 'alpha').fontWeight, FontWeight.w700);
        expect(
          _leafStyleFor(tester, 'beta edited').fontWeight,
          FontWeight.w700,
        );
        expect(_leafStyleFor(tester, 'gamma').fontWeight, FontWeight.w700);
      },
    );

    // Mutation: leave MarkdownListRowPlan.sameLayout ignoring inheritedContext
    // (stale bold rows reused after toggling to italic); skip inherited wrapper
    // style application in buildMarkdownListItemRow (items lose bold/italic);
    // let a list that opens a link split into item rows (`litem-19` is not
    // built at mount).
    testWidgets(
      'virtualized 16+ item list in SliverMarkdownDocument applies inherited wrapper style and heading rule and invalidates rows on toggle, and a list inside a link is one row with one link target and anchor',
      (WidgetTester tester) async {
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        const HtmlInheritedContext italicCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'i'),
          ],
        );

        MarkdownDocument buildVirtualizedCodeListDoc(
          HtmlInheritedContext ctx,
          String prefix,
        ) {
          final List<ListItemNode> items = List<ListItemNode>.generate(20, (
            int i,
          ) {
            final CodeBlockNode code = createFrozenCodeBlockNode(
              blockId: '$prefix-c$i',
              literal: 'vcode-$i\n',
              info: '',
              language: null,
              isFenced: true,
              span: SourceSpan.zero,
            );
            return createFrozenListItemNode(
              blockId: '$prefix-i$i',
              taskState: null,
              children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
                code,
              ]),
              span: SourceSpan.zero,
              direction: HtmlDirection.none,
            );
          });
          ListNode list = createFrozenListNode(
            blockId: '$prefix-list',
            ordered: false,
            start: 1,
            tight: true,
            delimiter: '-',
            items: freezeFreshList<ListItemNode>(items),
            span: SourceSpan.zero,
          );
          list = attachHtmlInheritedContext(list, ctx);
          return createFrozenDocument(
            source: '',
            blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
              list,
            ]),
            omittedFrom: null,
            options: _githubOptions,
          );
        }

        final MarkdownDocument boldDoc = buildVirtualizedCodeListDoc(
          boldCtx,
          'v1',
        );
        final MarkdownDocument italicRaw = buildVirtualizedCodeListDoc(
          italicCtx,
          'v2',
        );
        final MarkdownDocument italicDoc = reconcileBlockIds(
          boldDoc,
          italicRaw,
        );
        final ScrollController styleScroll = ScrollController();
        addTearDown(styleScroll.dispose);

        await tester.pumpWidget(
          _wrapSliver(
            document: boldDoc,
            controller: styleScroll,
            scrollViewKey: const ValueKey<String>('vlist-style-toggle'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
          ),
        );
        await tester.pump();

        expect(find.text('vcode-19'), findsNothing);
        expect(_leafStyleFor(tester, 'vcode-0').fontWeight, FontWeight.w700);
        expect(
          _leafStyleFor(tester, 'vcode-0').fontStyle,
          isNot(FontStyle.italic),
        );

        await tester.pumpWidget(
          _wrapSliver(
            document: italicDoc,
            controller: styleScroll,
            scrollViewKey: const ValueKey<String>('vlist-style-toggle'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
          ),
        );
        await tester.pump();

        expect(_leafStyleFor(tester, 'vcode-0').fontStyle, FontStyle.italic);
        expect(
          _leafStyleFor(tester, 'vcode-0').fontWeight,
          isNot(FontWeight.w700),
        );

        styleScroll.jumpTo(styleScroll.position.maxScrollExtent);
        await tester.pump();
        expect(_leafStyleFor(tester, 'vcode-19').fontStyle, FontStyle.italic);

        // Toggle an 18-item HTML list from <b> to <i> through parseIncremental.
        final String itemsHtml = List<String>.generate(
          18,
          (int i) => '<li><pre>pitem-$i</pre></li>',
        ).join('\n');
        final String boldHtml = '<b>\n<ul>\n$itemsHtml\n</ul>\n</b>\n';
        final String italicHtml = '<i>\n<ul>\n$itemsHtml\n</ul>\n</i>\n';
        final MarkdownDocument parsedBold = _engine.parse(
          boldHtml,
          options: _githubOptions,
        );
        await tester.pumpWidget(
          _wrapSliver(
            document: parsedBold,
            scrollViewKey: const ValueKey<String>('parsed-18-list'),
          ),
        );
        await tester.pump();
        expect(_leafStyleFor(tester, 'pitem-0').fontWeight, FontWeight.w700);

        final IncrementalParseResult parsedItalic = _incremental
            .parseIncremental(
              italicHtml,
              previousDocument: parsedBold,
              editStartOffset: 0,
              editOldEndOffset: boldHtml.length,
              editNewEndOffset: italicHtml.length,
              options: _githubOptions,
            );
        await tester.pumpWidget(
          _wrapSliver(
            document: parsedItalic.document,
            scrollViewKey: const ValueKey<String>('parsed-18-list'),
          ),
        );
        await tester.pump();
        expect(_leafStyleFor(tester, 'pitem-0').fontStyle, FontStyle.italic);
        expect(
          _leafStyleFor(tester, 'pitem-0').fontWeight,
          isNot(FontWeight.w700),
        );

        // A 20-item list under <a href="..." id="vlist-anchor"> opens a link,
        // so it is one row: every item builds at mount, under one link target
        // and one anchor.
        final List<(String, String?)> tapped = <(String, String?)>[];
        final MarkdownController mdController = MarkdownController();
        final ScrollController linkScroll = ScrollController();
        addTearDown(mdController.dispose);
        addTearDown(linkScroll.dispose);

        ListNode linkedList = createFrozenListNode(
          blockId: 'vlink-list',
          ordered: false,
          start: 1,
          tight: true,
          delimiter: '-',
          items: freezeFreshList<ListItemNode>(
            List<ListItemNode>.generate(20, (int i) {
              final ParagraphNode p = createFrozenParagraphNode(
                blockId: 'vl-p$i',
                children: freezeFreshList<MarkdownInlineNode>(
                  <MarkdownInlineNode>[TextNode('litem-$i')],
                ),
                span: SourceSpan.zero,
              );
              return createFrozenListItemNode(
                blockId: 'vl-i$i',
                taskState: null,
                children: freezeFreshList<MarkdownBlockNode>(
                  <MarkdownBlockNode>[p],
                ),
                span: SourceSpan.zero,
                direction: HtmlDirection.none,
              );
            }),
          ),
          span: SourceSpan.zero,
        );
        linkedList = attachHtmlInheritedContext(
          linkedList,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com/vlist',
                anchorId: 'vlist-anchor',
              ),
            ],
          ),
        );
        final MarkdownDocument linkedDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            linkedList,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );

        await tester.pumpWidget(
          _wrapSliver(
            document: linkedDoc,
            controller: linkScroll,
            markdownController: mdController,
            delegates: MarkdownBuilderDelegates(
              onTapLink: (String dest, String? title) =>
                  tapped.add((dest, title)),
            ),
            size: const Size(800.0, 300.0),
            scrollViewKey: const ValueKey<String>('vlist-link'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
          ),
        );
        await tester.pump();

        expect(find.text('litem-19'), findsOneWidget);
        expect(find.byType(MarkdownAnchorTarget), findsOneWidget);
        expect(
          tester
              .widget<MarkdownAnchorTarget>(find.byType(MarkdownAnchorTarget))
              .slugs,
          <String>['vlist-anchor'],
        );
        await tester.tap(find.text('litem-0'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/vlist', null),
        ]);

        linkScroll.jumpTo(linkScroll.position.maxScrollExtent);
        await tester.pump();
        await tester.tap(find.text('litem-19'));
        await tester.pump();
        expect(tapped, <(String, String?)>[
          ('https://example.com/vlist', null),
          ('https://example.com/vlist', null),
        ]);

        // 20-item virtualized list closing an h1 heading group draws items in
        // h1 typography and emits one closing divider on the final item only.
        final ScrollController headingScroll = ScrollController();
        addTearDown(headingScroll.dispose);
        ListNode headingList = createFrozenListNode(
          blockId: 'vh1-list',
          ordered: false,
          start: 1,
          tight: true,
          delimiter: '-',
          items: freezeFreshList<ListItemNode>(
            List<ListItemNode>.generate(20, (int i) {
              final ParagraphNode p = createFrozenParagraphNode(
                blockId: 'vh1-p$i',
                children: freezeFreshList<MarkdownInlineNode>(
                  <MarkdownInlineNode>[TextNode('hitem-$i')],
                ),
                span: SourceSpan.zero,
              );
              return createFrozenListItemNode(
                blockId: 'vh1-i$i',
                taskState: null,
                children: freezeFreshList<MarkdownBlockNode>(
                  <MarkdownBlockNode>[p],
                ),
                span: SourceSpan.zero,
                direction: HtmlDirection.none,
              );
            }),
          ),
          span: SourceSpan.zero,
        );
        headingList = attachHtmlInheritedContext(
          headingList,
          const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
        );
        final MarkdownDocument headingDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
            headingList,
          ]),
          omittedFrom: null,
          options: _githubOptions,
        );

        await tester.pumpWidget(
          _wrapSliver(
            document: headingDoc,
            controller: headingScroll,
            size: const Size(800.0, 300.0),
            scrollViewKey: const ValueKey<String>('vlist-h1'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
          ),
        );
        await tester.pump();

        expect(
          _leafStyleFor(tester, 'hitem-0').fontSize,
          _lightTheme.fontSize * _lightTheme.h1Scale,
        );
        expect(
          _leafStyleFor(tester, 'hitem-0').fontWeight,
          _lightTheme.headingFontWeight,
        );
        expect(_headingDividerBoxes(_lightTheme), findsNothing);

        headingScroll.jumpTo(headingScroll.position.maxScrollExtent);
        await tester.pump();
        expect(
          _leafStyleFor(tester, 'hitem-19').fontSize,
          _lightTheme.fontSize * _lightTheme.h1Scale,
        );
        expect(_headingDividerBoxes(_lightTheme), findsOneWidget);
      },
    );

    // Mutation: force sameContext to true in _buildNestedBlock (pump 3 serves
    // stale italic widget from NestedReuseSlot instead of rebuilding bold).
    testWidgets(
      'three-pump toggle on a single row exercises NestedReuseSlot previous.context equality',
      (WidgetTester tester) async {
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        const HtmlInheritedContext italicCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.italic, tagName: 'i'),
          ],
        );

        final CodeBlockNode sharedNestedCode = createFrozenCodeBlockNode(
          blockId: 'nested-code',
          literal: 'reused\n',
          info: '',
          language: null,
          isFenced: true,
          span: SourceSpan.zero,
        );

        MarkdownDocument singleRowDoc(HtmlInheritedContext ctx) {
          AlignedBlockNode box = createFrozenAlignedBlockNode(
            blockId: 'box-1',
            alignment: TableAlignment.none,
            children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
              sharedNestedCode,
            ]),
            anchorId: null,
            scope: AlignedBlockScope.div,
            direction: HtmlDirection.none,
            span: SourceSpan.zero,
          );
          box = attachHtmlInheritedContext(box, ctx);
          return createFrozenDocument(
            source: '',
            blocks: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
              box,
            ]),
            omittedFrom: null,
            options: _githubOptions,
          );
        }

        // Pump 1: initial build under boldCtx.
        await tester.pumpWidget(
          _wrapSliver(
            document: singleRowDoc(boldCtx),
            scrollViewKey: const ValueKey<String>('three-pump-reuse'),
          ),
        );
        await tester.pump();
        expect(_leafStyleFor(tester, 'reused').fontWeight, FontWeight.w700);
        expect(
          _leafStyleFor(tester, 'reused').fontStyle,
          isNot(FontStyle.italic),
        );

        // Pump 2: first rebuild under italicCtx populates NestedReuseSlot for
        // 'box-1'.
        await tester.pumpWidget(
          _wrapSliver(
            document: singleRowDoc(italicCtx),
            scrollViewKey: const ValueKey<String>('three-pump-reuse'),
          ),
        );
        await tester.pump();
        expect(_leafStyleFor(tester, 'reused').fontStyle, FontStyle.italic);
        expect(
          _leafStyleFor(tester, 'reused').fontWeight,
          isNot(FontWeight.w700),
        );

        // Pump 3: second rebuild under boldCtx enters NestedReuseSlot with a
        // populated previous slot, exercising previous.context == renderContext.
        await tester.pumpWidget(
          _wrapSliver(
            document: singleRowDoc(boldCtx),
            scrollViewKey: const ValueKey<String>('three-pump-reuse'),
          ),
        );
        await tester.pump();
        expect(_leafStyleFor(tester, 'reused').fontWeight, FontWeight.w700);
        expect(
          _leafStyleFor(tester, 'reused').fontStyle,
          isNot(FontStyle.italic),
        );
      },
    );

    // Mutation: drop any of the four HTML-context fields from any of the six
    // MarkdownBlockRenderContext.with* derived-context methods (that method's
    // assertions turn red).
    testWidgets(
      'all six MarkdownBlockRenderContext with* methods preserve inherited HTML fields and SelectionArea renders inherited styles cleanly',
      (WidgetTester tester) async {
        SelectionRegistrar? registrar;
        MarkdownRenderEnvironment? env;

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: SelectionArea(
                child: Builder(
                  builder: (BuildContext ctx) {
                    registrar = SelectionContainer.maybeOf(ctx);
                    env = MarkdownRenderEnvironment.resolve(ctx);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(registrar, isNotNull);
        expect(env, isNotNull);

        const HtmlWrapperEntry link = HtmlWrapperEntry(
          kind: HtmlWrapperKind.link,
          tagName: 'a',
          destination: 'https://example.com/derived',
        );
        const TextStyle wrapperStyle = TextStyle(
          fontWeight: FontWeight.bold,
          fontStyle: FontStyle.italic,
        );
        const List<String> anchors = <String>['sec-a', 'sec-b'];

        final MarkdownBlockRenderContext baseCtx = MarkdownBlockRenderContext(
          theme: _lightTheme,
          delegates: const MarkdownBuilderDelegates(),
          urlPolicy: const MarkdownUrlPolicy.strict(),
          environment: env!.withSelectionRegistrar(null),
          enclosingBlockLink: link,
          inheritedHeadingLevel: 2,
          inheritedWrapperStyle: wrapperStyle,
          mountedWrapperAnchors: anchors,
        );

        final ParagraphNode samplePara = createFrozenParagraphNode(
          blockId: 'span-p',
          children: freezeFreshList<MarkdownInlineNode>(
            const <MarkdownInlineNode>[TextNode('x')],
          ),
          span: SourceSpan.zero,
        );
        final RootBlockSpanHandle spanRoot = RootBlockSpanHandle(
          samplePara,
          blockIndex: 0,
        );
        addTearDown(spanRoot.dispose);

        final List<(String, MarkdownBlockRenderContext)> derivedCases =
            <(String, MarkdownBlockRenderContext)>[
              (
                'withNestedInsetMemo',
                baseCtx.withNestedInsetMemo(
                  nestedInsetMemoFor(
                    const BlockQuoteNode(
                      blockId: 'q1',
                      children: <MarkdownBlockNode>[
                        BlockQuoteNode(
                          blockId: 'q2',
                          children: <MarkdownBlockNode>[
                            BlockQuoteNode(
                              blockId: 'q3',
                              children: <MarkdownBlockNode>[],
                            ),
                          ],
                        ),
                      ],
                    ),
                    theme: baseCtx.theme,
                    textScaler: TextScaler.noScaling,
                  )!,
                ),
              ),
              ('withShallowNestedSubtree', baseCtx.withShallowNestedSubtree()),
              (
                'withSelectionRegistrar',
                baseCtx.withSelectionRegistrar(registrar),
              ),
              ('withSpanRoot', baseCtx.withSpanRoot(spanRoot)),
              (
                'withSuppressNestedBlockScope',
                baseCtx.withSuppressNestedBlockScope(),
              ),
              (
                'withInlinePositionSpan',
                baseCtx.withInlinePositionSpan(
                  const SourceSpan(
                    startOffset: 1,
                    endOffset: 5,
                    startLine: 0,
                    endLine: 0,
                  ),
                ),
              ),
            ];

        for (final (String name, MarkdownBlockRenderContext derived)
            in derivedCases) {
          expect(identical(derived, baseCtx), isFalse, reason: name);
          expect(derived.enclosingBlockLink, link, reason: name);
          expect(derived.inheritedHeadingLevel, 2, reason: name);
          expect(derived.inheritedWrapperStyle, wrapperStyle, reason: name);
          expect(derived.mountedWrapperAnchors, anchors, reason: name);
        }

        // Verify live selectable rendering under SelectionArea in both
        // SliverMarkdownDocument and MarkdownView(selectable: true).
        final MarkdownDocument sliverDoc = _engine.parse(
          '<b>\n<pre>sel-sliver</pre>\n</b>\n',
          options: _githubOptions,
        );
        await tester.pumpWidget(
          _wrapSliver(
            document: sliverDoc,
            selectable: true,
            scrollViewKey: const ValueKey<String>('selectable-sliver'),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(_leafStyleFor(tester, 'sel-sliver').fontWeight, FontWeight.w700);

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 600.0,
                child: MarkdownView(
                  '<b>\n<pre>sel-view</pre>\n</b>\n',
                  key: const ValueKey<String>('selectable-view'),
                  options: _githubOptions,
                  theme: _lightTheme,
                  selectable: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(_leafStyleFor(tester, 'sel-view').fontWeight, FontWeight.w700);
      },
    );
  });

  group('long-document sliver virtualization and streaming canvas guard', () {
    testWidgets(
      'virtualizes 200 top-level blocks and 200-item lists in a 600 px viewport and renders wrapped HTML documents cleanly',
      (WidgetTester tester) async {
        // 200 top-level paragraphs under both GitHub presets virtualize cleanly.
        final String twoHundredParas = List<String>.generate(
          200,
          (int i) => 'Para $i',
        ).join('\n\n');

        for (final MarkdownOptions preset in <MarkdownOptions>[
          _githubOptions,
          _githubCommentOptions,
        ]) {
          final MarkdownDocument doc = _engine.parse(
            twoHundredParas,
            options: preset,
          );
          final ScrollController scrollController = ScrollController();
          addTearDown(scrollController.dispose);

          await tester.pumpWidget(
            _wrapSliver(
              document: doc,
              controller: scrollController,
              scrollViewKey: ValueKey<String>(
                'top-${preset.githubSurface.name}',
              ),
              scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
            ),
          );
          await tester.pump();

          final int mountedTop = tester
              .widgetList<FastMarkdownText>(find.byType(FastMarkdownText))
              .length;
          expect(mountedTop, greaterThan(0));
          expect(mountedTop, lessThan(40));
          expect(find.text('Para 0'), findsOneWidget);
          expect(find.text('Para 199'), findsNothing);

          scrollController.jumpTo(scrollController.position.maxScrollExtent);
          await tester.pump();
          expect(find.text('Para 199'), findsOneWidget);
          expect(find.text('Para 0'), findsNothing);
        }

        // 200 top-level distributed bold paragraphs (stray-<b> shape) mount
        // only visible rows and keep bold typography on scrolled-in tail rows.
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        final List<MarkdownBlockNode> boldBlocks = <MarkdownBlockNode>[
          for (int i = 0; i < 200; i++)
            () {
              ParagraphNode p = createFrozenParagraphNode(
                blockId: 'bp-$i',
                children: freezeFreshList<MarkdownInlineNode>(
                  <MarkdownInlineNode>[
                    createFrozenStrongNode(
                      children: freezeFreshList<MarkdownInlineNode>(
                        <MarkdownInlineNode>[TextNode('BoldTop $i')],
                      ),
                      delimiter: '**',
                      span: SourceSpan.zero,
                    ),
                  ],
                ),
                span: SourceSpan.zero,
              );
              p = attachHtmlInheritedContext(p, boldCtx);
              return p;
            }(),
        ];
        final MarkdownDocument boldTopDoc = createFrozenDocument(
          source: '',
          blocks: freezeFreshList<MarkdownBlockNode>(boldBlocks),
          omittedFrom: null,
          options: _githubOptions,
        );
        final ScrollController boldController = ScrollController();
        addTearDown(boldController.dispose);

        await tester.pumpWidget(
          _wrapSliver(
            document: boldTopDoc,
            controller: boldController,
            scrollViewKey: const ValueKey<String>('bold-top'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
          ),
        );
        await tester.pump();

        expect(
          tester
              .widgetList<FastMarkdownText>(find.byType(FastMarkdownText))
              .length,
          lessThan(40),
        );
        expect(_leafStyleFor(tester, 'BoldTop 0').fontWeight, FontWeight.w700);
        expect(find.text('BoldTop 199'), findsNothing);

        boldController.jumpTo(boldController.position.maxScrollExtent);
        await tester.pump();
        expect(
          _leafStyleFor(tester, 'BoldTop 199').fontWeight,
          FontWeight.w700,
        );

        // 200-item Markdown list virtualizes per item in SliverMarkdownDocument.
        final String twoHundredItems = List<String>.generate(
          200,
          (int i) => '- Item $i',
        ).join('\n');
        final MarkdownDocument listDoc = _engine.parse(
          twoHundredItems,
          options: _githubOptions,
        );
        final ScrollController listController = ScrollController();
        addTearDown(listController.dispose);

        await tester.pumpWidget(
          _wrapSliver(
            document: listDoc,
            controller: listController,
            scrollViewKey: const ValueKey<String>('list-200'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0.0),
          ),
        );
        await tester.pump();

        expect(
          tester
              .widgetList<FastMarkdownText>(find.byType(FastMarkdownText))
              .length,
          lessThan(50),
        );
        expect(find.text('Item 0'), findsOneWidget);
        expect(find.text('Item 199'), findsNothing);

        listController.jumpTo(listController.position.maxScrollExtent);
        await tester.pump();
        expect(find.text('Item 199'), findsOneWidget);

        // <div>-wrapped and <b>-wrapped 200-paragraph HTML blocks render
        // cleanly and scroll to their final paragraph without exceptions.
        final String divWrapped =
            '<div>\n'
            '${List<String>.generate(200, (int i) => '<p>DivPara $i</p>').join('\n')}\n'
            '</div>\n';
        final String boldWrapped =
            '<b>\n'
            '${List<String>.generate(200, (int i) => '<p>BoldPara $i</p>').join('\n')}\n'
            '</b>\n';

        for (final ({String md, String first, String last, bool expectBold})
            entry
            in <({String md, String first, String last, bool expectBold})>[
              (
                md: divWrapped,
                first: 'DivPara 0',
                last: 'DivPara 199',
                expectBold: false,
              ),
              (
                md: boldWrapped,
                first: 'BoldPara 0',
                last: 'BoldPara 199',
                expectBold: true,
              ),
            ]) {
          final MarkdownDocument htmlDoc = _engine.parse(
            entry.md,
            options: _githubOptions,
          );
          final ScrollController htmlController = ScrollController();
          addTearDown(htmlController.dispose);

          await tester.pumpWidget(
            _wrapSliver(
              document: htmlDoc,
              controller: htmlController,
              scrollViewKey: ValueKey<String>('html-${entry.first}'),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text(entry.first), findsOneWidget);
          if (entry.expectBold) {
            expect(
              _leafStyleFor(tester, entry.first).fontWeight,
              FontWeight.w700,
            );
          }

          htmlController.jumpTo(htmlController.position.maxScrollExtent);
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text(entry.last), findsOneWidget);
        }
      },
    );

    // Mutation: omit the htmlInheritedContextOf guard at the top of
    // isCanvasSupportedBlock (wrapped blocks return true and route to the
    // streaming canvas instead of the widget renderer).
    test('isCanvasSupportedBlock excludes any block or descendant carrying HtmlInheritedContext', () {
      const MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates();
      const HtmlInheritedContext boldCtx = HtmlInheritedContext(
        wrappers: <HtmlWrapperEntry>[
          HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
        ],
      );

      final ParagraphNode plainPara = createFrozenParagraphNode(
        blockId: 'p0',
        children: freezeFreshList<MarkdownInlineNode>(
          const <MarkdownInlineNode>[TextNode('plain')],
        ),
        span: SourceSpan.zero,
      );
      ParagraphNode wrappedPara = createFrozenParagraphNode(
        blockId: 'p1',
        children: freezeFreshList<MarkdownInlineNode>(
          const <MarkdownInlineNode>[TextNode('plain')],
        ),
        span: SourceSpan.zero,
      );
      wrappedPara = attachHtmlInheritedContext(wrappedPara, boldCtx);

      expect(isCanvasSupportedBlock(plainPara, delegates), isTrue);
      expect(isCanvasSupportedBlock(wrappedPara, delegates), isFalse);

      final CodeBlockNode plainCode = createFrozenCodeBlockNode(
        blockId: 'c0',
        literal: 'x\n',
        info: '',
        language: null,
        isFenced: true,
        span: SourceSpan.zero,
      );
      CodeBlockNode wrappedCode = createFrozenCodeBlockNode(
        blockId: 'c1',
        literal: 'x\n',
        info: '',
        language: null,
        isFenced: true,
        span: SourceSpan.zero,
      );
      wrappedCode = attachHtmlInheritedContext(wrappedCode, boldCtx);

      expect(isCanvasSupportedBlock(plainCode, delegates), isTrue);
      expect(isCanvasSupportedBlock(wrappedCode, delegates), isFalse);

      final HeadingNode plainHeading = createFrozenHeadingNode(
        blockId: 'h0',
        level: 2,
        text: 'Head',
        children: freezeFreshList<MarkdownInlineNode>(
          const <MarkdownInlineNode>[TextNode('Head')],
        ),
        slug: 'head',
        explicitId: null,
        isSetext: false,
        span: SourceSpan.zero,
      );
      HeadingNode wrappedHeading = createFrozenHeadingNode(
        blockId: 'h1',
        level: 2,
        text: 'Head',
        children: freezeFreshList<MarkdownInlineNode>(
          const <MarkdownInlineNode>[TextNode('Head')],
        ),
        slug: 'head',
        explicitId: null,
        isSetext: false,
        span: SourceSpan.zero,
      );
      wrappedHeading = attachHtmlInheritedContext(wrappedHeading, boldCtx);

      expect(isCanvasSupportedBlock(plainHeading, delegates), isTrue);
      expect(isCanvasSupportedBlock(wrappedHeading, delegates), isFalse);

      final TableNode plainTable = createFrozenTableNode(
        blockId: 't0',
        alignments: const <TableAlignment>[TableAlignment.none],
        headers: const <TableCellNode>[],
        rows: const <List<TableCellNode>>[
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('v')]),
          ],
        ],
        span: SourceSpan.zero,
      );
      TableNode wrappedTable = createFrozenTableNode(
        blockId: 't1',
        alignments: const <TableAlignment>[TableAlignment.none],
        headers: const <TableCellNode>[],
        rows: const <List<TableCellNode>>[
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('v')]),
          ],
        ],
        span: SourceSpan.zero,
      );
      wrappedTable = attachHtmlInheritedContext(
        wrappedTable,
        const HtmlInheritedContext(headingLevel: 1, endsHeadingGroup: true),
      );

      expect(isCanvasSupportedBlock(plainTable, delegates), isTrue);
      expect(isCanvasSupportedBlock(wrappedTable, delegates), isFalse);

      // Descendant with inherited context inside an unwrapped container also
      // excludes the container from the streaming canvas.
      final BlockQuoteNode plainQuote = createFrozenBlockQuoteNode(
        blockId: 'q0',
        children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
          plainPara,
        ]),
        span: SourceSpan.zero,
      );
      final BlockQuoteNode quoteWithWrappedChild = createFrozenBlockQuoteNode(
        blockId: 'q1',
        children: freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
          wrappedPara,
        ]),
        span: SourceSpan.zero,
      );

      expect(isCanvasSupportedBlock(plainQuote, delegates), isTrue);
      expect(isCanvasSupportedBlock(quoteWithWrappedChild, delegates), isFalse);
    });
  });
}
