import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_anchor_registry.dart'
    show MarkdownRowDecorationAnchor;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_gap.dart'
    show listItemGapAfter, listUsesScalarItemGap;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockRenderContext, MarkdownListRowPlan;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/container_rows.dart'
    show rowTableOf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownRenderEnvironment;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;

typedef _ListGapSpec = ({String md, double expectedGap, String label});

Widget _wrapViewport({
  required Widget child,
  Size size = const Size(800.0, 900.0),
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
  final MarkdownListMetrics lm = lightTheme.listMetrics;
  const MarkdownEngine engine = MarkdownEngine();
  const MarkdownOptions github = MarkdownOptions.github();

  group('per-item list gaps across widget, sliver, and streaming canvas', () {
    // Mutation: keep a single scalar gap in MarkdownListRowPlan or _buildList
    // -> mixed HTML list items fail to separate a->b by looseItemSpacing (8.0)
    // and b->c by tightItemSpacing (4.0), and virtualized sliver rows diverge
    // from non-virtualized MarkdownView.
    testWidgets(
      'spaces mixed HTML list items per item in widget view, row plan, and virtualized sliver',
      (WidgetTester tester) async {
        const String mixedHtml =
            '<ul><li><p>Alpha</p></li><li>Beta</li><li>Gamma</li></ul>';
        for (final bool scrollable in <bool>[true, false]) {
          final Widget view = MarkdownView(
            mixedHtml,
            key: ValueKey<bool>(scrollable),
            options: github,
            padding: EdgeInsets.zero,
            theme: lightTheme,
            selectable: false,
            scrollable: scrollable,
          );
          await tester.pumpWidget(
            _wrapViewport(
              child: scrollable ? view : SingleChildScrollView(child: view),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final Rect rectA = tester.getRect(find.text('Alpha'));
          final Rect rectB = tester.getRect(find.text('Beta'));
          final Rect rectC = tester.getRect(find.text('Gamma'));
          expect(
            rectB.top - rectA.bottom,
            closeTo(lm.looseItemSpacing, 0.5),
            reason: 'Alpha -> Beta loose gap (scrollable: $scrollable)',
          );
          expect(
            rectC.top - rectB.bottom,
            closeTo(lm.tightItemSpacing, 0.5),
            reason: 'Beta -> Gamma tight gap (scrollable: $scrollable)',
          );
        }

        // Verify MarkdownListRowPlan allocates per-item gaps [8.0, 4.0].
        final MarkdownDocument parsedMixed = engine.parse(
          mixedHtml,
          options: github,
        );
        final ListNode mixedList =
            (parsedMixed.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ListNode;
        late MarkdownListRowPlan mixedPlan;
        await tester.pumpWidget(
          _wrapViewport(
            child: Builder(
              builder: (BuildContext context) {
                mixedPlan = MarkdownListRowPlan.of(
                  context,
                  mixedList,
                  const MarkdownBlockRenderContext(
                    theme: lightTheme,
                    delegates: MarkdownBuilderDelegates(),
                    urlPolicy: MarkdownUrlPolicy.strict(),
                    resolveHtml: true,
                    documentOptions: github,
                  ),
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(mixedPlan.hasPerItemGaps, isTrue);
        expect(mixedPlan.itemGapAfter(0), lm.looseItemSpacing);
        expect(mixedPlan.itemGapAfter(1), lm.tightItemSpacing);

        // Build a 25-item mixed HTML list at top level so SliverMarkdownDocument
        // builds the list item by item.
        final StringBuffer manyHtml = StringBuffer('<ul>');
        for (int i = 0; i < 25; i++) {
          if (i % 3 == 0) {
            manyHtml.write('<li><p>Item $i</p></li>');
          } else {
            manyHtml.write('<li>Item $i</li>');
          }
        }
        manyHtml.write('</ul>');
        final MarkdownDocument parsedMany = engine.parse(
          manyHtml.toString(),
          options: github,
        );
        final ListNode manyList =
            (parsedMany.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ListNode;
        final MarkdownDocument topListDoc = MarkdownDocument(
          source: manyHtml.toString(),
          blocks: <MarkdownBlockNode>[manyList],
          options: github,
        );
        expect(
          rowTableOf(
            topListDoc.blocks,
            fallbackOptions: topListDoc.options,
            virtualizeContainerItems: true,
          ).hasSplitBlocks,
          isTrue,
        );

        // Measure non-virtualized gaps for the first 10 items.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 1400.0),
            child: SingleChildScrollView(
              child: MarkdownView.document(
                key: const ValueKey<String>('non-virtualized-25'),
                document: topListDoc,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final List<double> nonVirtGaps = <double>[];
        for (int i = 0; i < 9; i++) {
          final Rect r0 = tester.getRect(find.text('Item $i'));
          final Rect r1 = tester.getRect(find.text('Item ${i + 1}'));
          nonVirtGaps.add(r1.top - r0.bottom);
        }

        // Measure virtualized sliver gaps for the same items (also exercising
        // _decoratingRowBuilder with blockDecorations).
        final ValueNotifier<Set<String>> decoratedIds =
            ValueNotifier<Set<String>>(<String>{
              manyList.items[0].blockId,
              manyList.items[1].blockId,
            });
        addTearDown(decoratedIds.dispose);
        final Map<String, double> decoratedHeights = <String, double>{};
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 1400.0),
            child: MarkdownView.document(
              key: const ValueKey<String>('virtualized-25'),
              document: topListDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
              scrollable: true,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
              blockDecorations: MarkdownBlockDecorations(
                blockIds: decoratedIds,
                painter: (Canvas canvas, MarkdownBlockDecorationDetails d) {
                  decoratedHeights[d.blockId] = d.rect.height;
                },
              ),
            ),
          ),
        );
        await tester.pump();
        expect(decoratedHeights.keys, contains(manyList.items[0].blockId));
        expect(decoratedHeights.keys, contains(manyList.items[1].blockId));
        // Both items are single-line text, so excluding their differing
        // bottom spacings (8.0 vs 4.0) leaves identical decorated heights.
        expect(
          decoratedHeights[manyList.items[0].blockId]!,
          closeTo(decoratedHeights[manyList.items[1].blockId]!, 0.5),
        );

        for (int i = 0; i < 9; i++) {
          final Rect r0 = tester.getRect(find.text('Item $i'));
          final Rect r1 = tester.getRect(find.text('Item ${i + 1}'));
          final double virtGap = r1.top - r0.bottom;
          final double expected = (i % 3 == 0 || (i + 1) % 3 == 0)
              ? lm.looseItemSpacing
              : lm.tightItemSpacing;
          expect(
            virtGap,
            closeTo(expected, 0.5),
            reason: 'virtualized gap $i -> ${i + 1}',
          );
          expect(
            virtGap,
            closeTo(nonVirtGaps[i], 0.5),
            reason: 'virtualized matches non-virtualized at $i -> ${i + 1}',
          );
        }
      },
    );

    // Mutation: compute item gap from list.isItemTight(i) alone without
    // blockEdgeChain across facing edges -> fails on trailing nested <ul>
    // facing bare item and on bare-text + <p> mixed item boundaries.
    testWidgets(
      'collapses facing nested-list and bare-text+paragraph item boundaries via blockEdgeChain',
      (WidgetTester tester) async {
        const String nestedTailHtml =
            '<ul><li><p>Outer</p><ul><li>Nested</li></ul></li><li>After</li></ul>';
        await tester.pumpWidget(
          _wrapViewport(
            child: const MarkdownView(
              nestedTailHtml,
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final Rect nestedRect = tester.getRect(find.text('Nested'));
        final Rect afterRect = tester.getRect(find.text('After'));
        expect(
          afterRect.top - nestedRect.bottom,
          closeTo(lm.tightItemSpacing, 0.5),
        );

        final MarkdownDocument nestedDoc = engine.parse(
          nestedTailHtml,
          options: github,
        );
        final ListNode nestedList =
            (nestedDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ListNode;
        expect(
          listItemGapAfter(nestedList, 0, lightTheme, fallbackOptions: github),
          lm.tightItemSpacing,
        );

        const String mixedChildHtml =
            '<ul><li>First</li><li>Bare<p>Para</p></li><li>Last</li></ul>';
        await tester.pumpWidget(
          _wrapViewport(
            child: const MarkdownView(
              mixedChildHtml,
              key: ValueKey<String>('mixed-child'),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final Rect firstRect = tester.getRect(find.text('First'));
        final Rect bareRect = tester.getRect(find.text('Bare'));
        final Rect paraRect = tester.getRect(find.text('Para'));
        final Rect lastRect = tester.getRect(find.text('Last'));

        expect(
          bareRect.top - firstRect.bottom,
          closeTo(lm.tightItemSpacing, 0.5),
          reason: 'tight item -> bare anonymous text takes tightItemSpacing',
        );
        expect(
          paraRect.top - bareRect.bottom,
          closeTo(lightTheme.blockSpacing * lm.looseChildSpacingFactor, 0.01),
          reason: 'bare text -> <p> inside same item takes the child spacing',
        );
        expect(
          lastRect.top - paraRect.bottom,
          closeTo(lm.looseItemSpacing, 0.5),
          reason: '<p> -> tight item takes looseItemSpacing',
        );

        // Mutation: give a <p> inside an item listMetrics.looseItemSpacing as
        // its margin against the item's other children -> custom
        // looseItemSpacing (14.0) widens Bare -> <p>Para</p> to 14.0.
        const MarkdownThemeData customLooseTheme = MarkdownThemeData.light(
          listMetrics: MarkdownListMetrics(looseItemSpacing: 14.0),
        );
        await tester.pumpWidget(
          _wrapViewport(
            child: const MarkdownView(
              mixedChildHtml,
              key: ValueKey<String>('mixed-child-custom-loose'),
              options: github,
              padding: EdgeInsets.zero,
              theme: customLooseTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('Para')).top -
              tester.getRect(find.text('Bare')).bottom,
          closeTo(
            customLooseTheme.blockSpacing *
                customLooseTheme.listMetrics.looseChildSpacingFactor,
            0.01,
          ),
          reason: 'children of one item keep the child spacing',
        );
        expect(
          tester.getRect(find.text('Last')).top -
              tester.getRect(find.text('Para')).bottom,
          closeTo(14.0, 0.5),
          reason: '<p> -> next item tracks listMetrics.looseItemSpacing',
        );
      },
    );

    // Mutation: read node.tight scalar in streaming_canvas.dart _layoutList or
    // allocate per-item gap list for uniform Markdown lists -> fails scalar
    // fast-path check or facing nested-list / empty-item canvas parity.
    testWidgets(
      'keeps scalar fast path for standard Markdown lists and matches tight facing edges on widget, sliver, and canvas',
      (WidgetTester tester) async {
        const String tightMd = '- Alpha\n- Beta\n- Gamma\n';
        const String looseMd = '- Alpha\n\n- Beta\n\n- Gamma\n';

        final ListNode tightList =
            engine.parse(tightMd).blocks.single as ListNode;
        final ListNode looseList =
            engine.parse(looseMd).blocks.single as ListNode;
        expect(listUsesScalarItemGap(tightList), isTrue);
        expect(listUsesScalarItemGap(looseList), isTrue);

        late MarkdownListRowPlan tightPlan;
        late MarkdownListRowPlan loosePlan;
        await tester.pumpWidget(
          _wrapViewport(
            child: Builder(
              builder: (BuildContext context) {
                const MarkdownBlockRenderContext rc =
                    MarkdownBlockRenderContext(
                      theme: lightTheme,
                      delegates: MarkdownBuilderDelegates(),
                      urlPolicy: MarkdownUrlPolicy.strict(),
                    );
                tightPlan = MarkdownListRowPlan.of(context, tightList, rc);
                loosePlan = MarkdownListRowPlan.of(context, looseList, rc);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(tightPlan.hasPerItemGaps, isFalse);
        expect(tightPlan.itemGap, lm.tightItemSpacing);
        expect(loosePlan.hasPerItemGaps, isFalse);
        expect(loosePlan.itemGap, lm.looseItemSpacing);

        final List<_ListGapSpec> specs = <_ListGapSpec>[
          (md: tightMd, expectedGap: lm.tightItemSpacing, label: 'tight'),
          (md: looseMd, expectedGap: lm.looseItemSpacing, label: 'loose'),
        ];
        for (final _ListGapSpec spec in specs) {
          await tester.pumpWidget(
            _wrapViewport(
              child: MarkdownView(
                spec.md,
                key: ValueKey<String>(spec.label),
                padding: EdgeInsets.zero,
                theme: lightTheme,
                selectable: false,
              ),
            ),
          );
          await tester.pump();
          final Rect rA = tester.getRect(find.text('Alpha'));
          final Rect rB = tester.getRect(find.text('Beta'));
          final Rect rC = tester.getRect(find.text('Gamma'));
          expect(
            rB.top - rA.bottom,
            closeTo(spec.expectedGap, 0.5),
            reason: '${spec.label} A->B',
          );
          expect(
            rC.top - rB.bottom,
            closeTo(spec.expectedGap, 0.5),
            reason: '${spec.label} B->C',
          );
        }

        // Facing nested lists in a loose Markdown list give tightItemSpacing
        // on widget, sliver, and streaming canvas.
        const String facingNestedMd = '- Top\n  - NestedA\n\n- - NestedB\n';
        double? sliverOriginY;
        double? sliverNestedATop;
        double? sliverNestedBTop;
        for (final bool scrollable in <bool>[true, false]) {
          final Widget view = MarkdownView(
            facingNestedMd,
            key: ValueKey<String>('facing-$scrollable'),
            padding: EdgeInsets.zero,
            theme: lightTheme,
            selectable: false,
            scrollable: scrollable,
          );
          await tester.pumpWidget(
            _wrapViewport(
              child: scrollable ? view : SingleChildScrollView(child: view),
            ),
          );
          await tester.pump();
          final Rect rectA = tester.getRect(find.text('NestedA'));
          final Rect rectB = tester.getRect(find.text('NestedB'));
          expect(
            rectB.top - rectA.bottom,
            closeTo(lm.tightItemSpacing, 0.5),
            reason: 'facing nested lists (scrollable: $scrollable)',
          );
          if (scrollable) {
            sliverOriginY = tester.getTopLeft(find.byType(MarkdownView)).dy;
            sliverNestedATop = rectA.top - sliverOriginY;
            sliverNestedBTop = rectB.top - sliverOriginY;
          }
        }

        // Stream chunk by chunk: item 2 grows as a nested list facing item 1's
        // nested list, then a loose paragraph item follows.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append('- Top\n  - NestedA\n\n- ');
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.streaming(
              key: const ValueKey<String>('stream-facing'),
              controller: stream,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

        stream.append('- NestedB\n');
        await tester.pump();
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(canvas.debugTextRuns.length, 3);
        expect(canvas.debugTextRuns[1].plainText, 'NestedA');
        expect(canvas.debugTextRuns[2].plainText, 'NestedB');
        expect(
          canvas.debugTextRuns[1].offset.dy,
          closeTo(sliverNestedATop!, 0.01),
        );
        expect(
          canvas.debugTextRuns[2].offset.dy,
          closeTo(sliverNestedBTop!, 0.01),
        );

        // Append a trailing loose paragraph item and verify canvas matches
        // sliver (tight between NestedA and NestedB, loose between NestedB and
        // Tail).
        stream.append('\n- Tail\n');
        await tester.pump();
        expect(canvas.debugTextRuns.length, 4);
        final double canvasTailTop = canvas.debugTextRuns[3].offset.dy;
        final double canvasNestedBTop = canvas.debugTextRuns[2].offset.dy;
        final double canvasNestedATop = canvas.debugTextRuns[1].offset.dy;
        expect(
          (canvasTailTop - canvasNestedBTop) -
              (canvasNestedBTop - canvasNestedATop),
          closeTo(lm.looseItemSpacing - lm.tightItemSpacing, 0.5),
        );

        // Empty item in a Markdown list matches across widget, sliver, and
        // streaming canvas.
        const String emptyItemMd = '-\n- AfterEmpty\n';
        await tester.pumpWidget(
          _wrapViewport(
            child: const MarkdownView(
              emptyItemMd,
              key: ValueKey<String>('empty-item-sliver'),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final double emptyOriginY = tester
            .getTopLeft(find.byType(MarkdownView))
            .dy;
        final double sliverAfterEmptyTop =
            tester.getRect(find.text('AfterEmpty')).top - emptyOriginY;

        final StreamingMarkdownController emptyStream =
            StreamingMarkdownController();
        addTearDown(emptyStream.dispose);
        emptyStream.append(emptyItemMd);
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.streaming(
              key: const ValueKey<String>('empty-item-stream'),
              controller: emptyStream,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas emptyCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(emptyCanvas.debugTextRuns, hasLength(1));
        expect(
          emptyCanvas.debugTextRuns.single.offset.dy,
          closeTo(sliverAfterEmptyTop, 0.01),
        );

        // A loose Markdown item keeps the list's loose child spacing between
        // its paragraph and its nested list, while the next item stays
        // separated by looseItemSpacing.
        // Mutation: give a loose item's paragraph looseItemSpacing as its
        // margin against the item's other children -> the paragraph to
        // nested list gap grows from 6.5 to 8.0.
        const MarkdownThemeData compactTheme = MarkdownThemeData.light(
          fontSize: 15.0,
          blockSpacing: 10.0,
        );
        const String looseNestedMd =
            '- Unordered parent\n'
            '  - Nested child\n'
            '\n'
            '- Following item\n';
        await tester.pumpWidget(
          _wrapViewport(
            child: const MarkdownView(
              looseNestedMd,
              key: ValueKey<String>('loose-nested-compact'),
              padding: EdgeInsets.zero,
              theme: compactTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        final Rect parentRect = tester.getRect(find.text('Unordered parent'));
        final Rect nestedChildRect = tester.getRect(find.text('Nested child'));
        final Rect followingRect = tester.getRect(find.text('Following item'));
        expect(
          nestedChildRect.top - parentRect.bottom,
          closeTo(
            compactTheme.blockSpacing *
                compactTheme.listMetrics.looseChildSpacingFactor,
            0.01,
          ),
          reason: 'a Markdown loose item keeps its loose child spacing',
        );
        expect(
          followingRect.top - nestedChildRect.bottom,
          closeTo(compactTheme.listMetrics.looseItemSpacing, 0.5),
          reason: 'following loose item keeps looseItemSpacing',
        );
      },
    );

    // Mutation: omit `a.tight == other.tight` from _sameCanvasBlock ->
    // updating item 1's per-item tightness on MarkdownStreamingCanvasLeaf keeps
    // stale layout and leaves gap 1->2 at tightItemSpacing.
    testWidgets(
      'invalidates canvas list layout when ListItemNode.tight toggles',
      (WidgetTester tester) async {
        MarkdownDocument docWithItem1Tight(bool item1Tight) {
          return MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[
              ListNode(
                blockId: 'list-0',
                ordered: false,
                tight: false,
                items: <ListItemNode>[
                  const ListItemNode(
                    blockId: 'item-0',
                    tight: false,
                    children: <MarkdownBlockNode>[
                      ParagraphNode(
                        blockId: 'p-0',
                        children: <MarkdownInlineNode>[TextNode('Row0')],
                      ),
                    ],
                  ),
                  ListItemNode(
                    blockId: 'item-1',
                    tight: item1Tight,
                    children: const <MarkdownBlockNode>[
                      ParagraphNode(
                        blockId: 'p-1',
                        children: <MarkdownInlineNode>[TextNode('Row1')],
                      ),
                    ],
                  ),
                  ListItemNode(
                    blockId: 'item-2',
                    tight: true,
                    children: const <MarkdownBlockNode>[
                      ParagraphNode(
                        blockId: 'p-2',
                        children: <MarkdownInlineNode>[TextNode('Row2')],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          );
        }

        final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: docWithItem1Tight(true),
                themeOverride: lightTheme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(payload.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            child: Builder(
              builder: (BuildContext context) {
                return MarkdownStreamingCanvasLeaf(
                  listenable: payload,
                  ambientTheme: lightTheme,
                  environment: MarkdownRenderEnvironment.resolve(context),
                );
              },
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(canvas.debugTextRuns, hasLength(3));
        final double step01Initial =
            canvas.debugTextRuns[1].offset.dy -
            canvas.debugTextRuns[0].offset.dy;
        final double step12Initial =
            canvas.debugTextRuns[2].offset.dy -
            canvas.debugTextRuns[1].offset.dy;
        expect(
          step01Initial - step12Initial,
          closeTo(lm.looseItemSpacing - lm.tightItemSpacing, 0.5),
        );

        // Toggle item 1 from tight to loose without changing text or span.
        payload.value = MarkdownStreamingCanvasPayload(
          document: docWithItem1Tight(false),
          themeOverride: lightTheme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 2,
        );
        await tester.pump();
        final double step01After =
            canvas.debugTextRuns[1].offset.dy -
            canvas.debugTextRuns[0].offset.dy;
        final double step12After =
            canvas.debugTextRuns[2].offset.dy -
            canvas.debugTextRuns[1].offset.dy;
        expect(step01After, closeTo(step01Initial, 0.1));
        expect(step12After, closeTo(step01After, 0.5));
      },
    );

    // Mutation: return false for DefinitionListNode (or FootnoteDefinitionNode)
    // in _tightSubtreeCanProduceLooseMargin -> listUsesScalarItemGap wrongly
    // returns true and renders tightItemSpacing (4.0) instead of 8.0.
    testWidgets(
      'scans definition lists and footnote definitions in tight lists for loose transparent descendants',
      (WidgetTester tester) async {
        final MarkdownDocument parsedLoose = engine.parse(
          '<ul><li><p>Loose</p></li></ul>',
          options: github,
        );
        final HtmlBlockNode looseHtmlList =
            parsedLoose.blocks.single as HtmlBlockNode;

        final ListNode defListOuter = ListNode(
          blockId: 'tight-dl-list',
          ordered: false,
          tight: true,
          items: <ListItemNode>[
            ListItemNode(
              blockId: 'dl-item-0',
              children: <MarkdownBlockNode>[
                DefinitionListNode(
                  blockId: 'dl-0',
                  groups: <DefinitionGroup>[
                    DefinitionGroup(
                      term: const <MarkdownInlineNode>[TextNode('Term')],
                      definitions: <List<MarkdownBlockNode>>[
                        <MarkdownBlockNode>[looseHtmlList],
                      ],
                    ),
                  ],
                ),
              ],
            ),
            const ListItemNode(
              blockId: 'dl-item-1',
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'dl-next',
                  children: <MarkdownInlineNode>[TextNode('Next')],
                ),
              ],
            ),
          ],
        );

        expect(
          listUsesScalarItemGap(defListOuter, fallbackOptions: github),
          isFalse,
        );
        final double expectedDlGap = listItemGapAfter(
          defListOuter,
          0,
          lightTheme,
          fallbackOptions: github,
        );
        expect(expectedDlGap, lm.looseItemSpacing);

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('tight-list-with-dl'),
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[defListOuter],
                options: github,
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(find.text('Next')).top -
              tester.getRect(find.text('Loose')).bottom,
          closeTo(expectedDlGap, 0.5),
        );
        final Rect dlItem0Rect = tester.getRect(
          find.byKey(const ValueKey<String>('dl-item-0')),
        );
        final Rect dlItem1Rect = tester.getRect(
          find.byKey(const ValueKey<String>('dl-item-1')),
        );
        expect(
          dlItem1Rect.top - dlItem0Rect.bottom,
          closeTo(expectedDlGap, 0.5),
        );

        final MarkdownDocument parsedLooseNote = engine.parse(
          '<ul><li><p>LooseNote</p></li></ul>',
          options: github,
        );
        final HtmlBlockNode looseNoteList =
            parsedLooseNote.blocks.single as HtmlBlockNode;

        final ListNode fnOuter = ListNode(
          blockId: 'tight-fn-list',
          ordered: false,
          tight: true,
          items: <ListItemNode>[
            const ListItemNode(
              blockId: 'fn-item-0',
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'fn-before',
                  children: <MarkdownInlineNode>[TextNode('Before')],
                ),
              ],
            ),
            ListItemNode(
              blockId: 'fn-item-1',
              children: <MarkdownBlockNode>[
                FootnoteDefinitionNode(
                  blockId: 'fn-def-1',
                  label: '1',
                  index: 1,
                  children: <MarkdownBlockNode>[looseNoteList],
                ),
              ],
            ),
          ],
        );

        expect(
          listUsesScalarItemGap(fnOuter, fallbackOptions: github),
          isFalse,
        );
        final double expectedFnGap = listItemGapAfter(
          fnOuter,
          0,
          lightTheme,
          fallbackOptions: github,
        );
        expect(expectedFnGap, lm.looseItemSpacing);

        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('tight-list-with-fn'),
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[fnOuter],
                options: github,
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final Rect fnItem0Rect = tester.getRect(
          find.byKey(const ValueKey<String>('fn-item-0')),
        );
        final Rect fnItem1Rect = tester.getRect(
          find.byKey(const ValueKey<String>('fn-item-1')),
        );
        expect(
          fnItem1Rect.top - fnItem0Rect.bottom,
          closeTo(expectedFnGap, 0.5),
        );
      },
    );

    // Mutation: delete the _perItemGaps comparison in
    // MarkdownListRowPlan.sameLayout -> updating item 1's tightness keeps the
    // cached plan and leaves gap 1->2 at tightItemSpacing (4.0) instead of 8.0.
    testWidgets(
      'invalidates cached virtualized list plan when per-item tightness changes',
      (WidgetTester tester) async {
        MarkdownDocument buildVirtualizedListDoc({required bool item1Tight}) {
          final ListNode list = ListNode(
            blockId: 'virt-list-same-layout',
            ordered: false,
            tight: false,
            items: <ListItemNode>[
              for (int i = 0; i < 25; i++)
                ListItemNode(
                  blockId: 'virt-item-$i',
                  tight: i == 1 ? item1Tight : (i % 3 != 0),
                  children: <MarkdownBlockNode>[
                    ParagraphNode(
                      blockId: 'virt-p-$i',
                      children: <MarkdownInlineNode>[TextNode('Row $i')],
                    ),
                  ],
                ),
            ],
          );
          return MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[list],
            options: github,
          );
        }

        final MarkdownDocument initialDoc = buildVirtualizedListDoc(
          item1Tight: true,
        );
        expect(
          rowTableOf(
            initialDoc.blocks,
            fallbackOptions: initialDoc.options,
            virtualizeContainerItems: true,
          ).hasSplitBlocks,
          isTrue,
        );

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 1400.0),
            child: MarkdownView.document(
              key: const ValueKey<String>('virt-update-same-layout'),
              document: initialDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
              scrollable: true,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('Row 2')).top -
              tester.getRect(find.text('Row 1')).bottom,
          closeTo(lm.tightItemSpacing, 0.5),
        );

        final MarkdownDocument updatedDoc = buildVirtualizedListDoc(
          item1Tight: false,
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 1400.0),
            child: MarkdownView.document(
              key: const ValueKey<String>('virt-update-same-layout'),
              document: updatedDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
              scrollable: true,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('Row 2')).top -
              tester.getRect(find.text('Row 1')).bottom,
          closeTo(lm.looseItemSpacing, 0.5),
        );
      },
    );

    // Mutation: pass bottomSpacing: 0.0 in _decoratingRowBuilder for a
    // virtualized list row -> the outer list decoration on the last item fails
    // to subtract the list's trailing bottom spacing.
    testWidgets(
      'subtracts trailing list bottom spacing from outer decorated virtualized list anchor',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800.0, 1400.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final ListNode outerList = ListNode(
          blockId: 'decorated-outer-list',
          ordered: false,
          tight: false,
          items: <ListItemNode>[
            for (int i = 0; i < 25; i++)
              ListItemNode(
                blockId: 'dec-item-$i',
                tight: i % 3 != 0,
                children: <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'dec-p-$i',
                    children: <MarkdownInlineNode>[TextNode('DecItem $i')],
                  ),
                ],
              ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            outerList,
            const ParagraphNode(
              blockId: 'trailing-after-list',
              children: <MarkdownInlineNode>[TextNode('After list')],
            ),
          ],
          options: github,
        );
        expect(
          rowTableOf(
            doc.blocks,
            fallbackOptions: doc.options,
            virtualizeContainerItems: true,
          ).hasSplitBlocks,
          isTrue,
        );

        final ValueNotifier<Set<String>> decoratedIds =
            ValueNotifier<Set<String>>(<String>{outerList.blockId});
        addTearDown(decoratedIds.dispose);
        double? lastRowDecoratedHeight;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800.0, 1400.0),
            child: MarkdownView.document(
              key: const ValueKey<String>('decorated-outer-list-view'),
              document: doc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
              scrollable: true,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
              blockDecorations: MarkdownBlockDecorations(
                blockIds: decoratedIds,
                painter: (Canvas canvas, MarkdownBlockDecorationDetails d) {
                  if (d.blockId == outerList.blockId && !d.continuesAfter) {
                    lastRowDecoratedHeight = d.rect.height;
                  }
                },
              ),
            ),
          ),
        );
        await tester.pump();
        expect(lastRowDecoratedHeight, isNotNull);
        final Rect lastRowBox = tester.getRect(
          find.ancestor(
            of: find.text('DecItem 24'),
            matching: find.byType(MarkdownRowDecorationAnchor),
          ),
        );
        final double undecoratedGap =
            tester.getRect(find.text('After list')).top -
            tester.getRect(find.text('DecItem 24')).bottom;
        expect(undecoratedGap, closeTo(lightTheme.blockSpacing, 0.5));
        expect(
          lastRowBox.height - lastRowDecoratedHeight!,
          closeTo(undecoratedGap, 0.5),
        );
      },
    );

    // Mutation: pass tight: false in buildMarkdownBlockWidget's standalone
    // ListItemNode case -> standalone tight ListItemNode spaces its children at
    // looseItemSpacing (8.0) instead of tightChildSpacing (4.0).
    testWidgets(
      'honors tight flag on a standalone ListItemNode rendered at top level',
      (WidgetTester tester) async {
        const ListItemNode standaloneTight = ListItemNode(
          blockId: 'standalone-tight-item',
          tight: true,
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'st-p-0',
              children: <MarkdownInlineNode>[TextNode('StandaloneA')],
            ),
            ParagraphNode(
              blockId: 'st-p-1',
              children: <MarkdownInlineNode>[TextNode('StandaloneB')],
            ),
          ],
        );
        await tester.pumpWidget(
          _wrapViewport(
            child: MarkdownView.document(
              key: const ValueKey<String>('standalone-tight-item-view'),
              document: MarkdownDocument(
                source: '',
                blocks: const <MarkdownBlockNode>[standaloneTight],
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(find.text('StandaloneB')).top -
              tester.getRect(find.text('StandaloneA')).bottom,
          closeTo(lm.tightChildSpacing, 0.5),
        );
      },
    );
  });
}
