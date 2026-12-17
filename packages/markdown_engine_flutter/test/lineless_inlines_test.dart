import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart'
    show MaterialApp, Scaffold, SelectionArea;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        BlockQuoteNode,
        HardBreakNode,
        HeadingNode,
        MarkdownInlineNode,
        ParagraphNode,
        SoftBreakNode,
        TableCellNode,
        TableNode,
        TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        FastTextChrome,
        LinelessMarkdownInlines,
        MarkdownRenderEnvironment,
        MarkdownTextLeaf,
        RenderLinelessInlines,
        headingChromeOf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show DirectAlphabeticBaselineBox, MarkdownItemRow, RenderMarkdownItemRow;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;

final class _DrawRectSpyCanvas extends Fake implements Canvas {
  final List<Rect> rects = <Rect>[];
  final List<int> colorValues = <int>[];

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add(rect);
    colorValues.add(paint.color.toARGB32());
  }
}

Set<RenderObject> _uniqueRenderObjects(WidgetTester tester) =>
    Set<RenderObject>.identity()..addAll(tester.allRenderObjects);

RenderMarkdownStreamingCanvas? _findStreamingCanvas(WidgetTester tester) {
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro is RenderMarkdownStreamingCanvas) {
      return ro;
    }
  }
  return null;
}

List<MarkdownTextLeaf> _topContentLeaves(WidgetTester tester) {
  final List<MarkdownTextLeaf> out = <MarkdownTextLeaf>[];
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
      RenderObject? parent = ro.parent;
      bool nested = false;
      while (parent != null) {
        if (parent case final MarkdownTextLeaf anc when anc.isContentLeaf) {
          nested = true;
          break;
        }
        parent = parent.parent;
      }
      if (!nested) {
        out.add(leaf);
      }
    }
  }
  return out;
}

Future<RenderMarkdownStreamingCanvas> _pumpActiveStreamingCanvas(
  WidgetTester tester,
  String source, {
  MarkdownThemeData theme = const MarkdownThemeData.light(),
  MarkdownOptions options = const MarkdownOptions(),
}) async {
  final StreamingMarkdownController stream = StreamingMarkdownController(
    options: options,
  );
  addTearDown(stream.dispose);
  stream.append(source);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 600.0,
          height: 400.0,
          child: MarkdownView.streaming(
            controller: stream,
            theme: theme,
            selectable: false,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  final RenderMarkdownStreamingCanvas? canvas = _findStreamingCanvas(tester);
  expect(canvas, isNotNull);
  return canvas!;
}

Future<RenderMarkdownStreamingCanvas> _pumpCanvasDocument(
  WidgetTester tester,
  MarkdownDocument document, {
  MarkdownThemeData theme = const MarkdownThemeData.light(),
}) async {
  final ValueNotifier<MarkdownStreamingCanvasPayload> notifier =
      ValueNotifier<MarkdownStreamingCanvasPayload>(
        MarkdownStreamingCanvasPayload(
          document: document,
          themeOverride: theme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 1,
        ),
      );
  addTearDown(notifier.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600.0,
            child: Builder(
              builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
                key: UniqueKey(),
                listenable: notifier,
                ambientTheme: theme,
                environment: MarkdownRenderEnvironment.resolve(context),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  final RenderMarkdownStreamingCanvas? canvas = _findStreamingCanvas(tester);
  expect(canvas, isNotNull);
  return canvas!;
}

void main() {
  group('RenderLinelessInlines chrome layout, intrinsics and paint', () {
    // Mutation: drop chrome arithmetic or baseline overrides on
    // RenderLinelessInlines -> intrinsics, dry layout, paint rects or
    // DirectAlphabeticBaselineBox contract fail.
    testWidgets(
      'computes intrinsics, dry layout, null baselines, no semantics and paints chrome',
      (WidgetTester tester) async {
        const FastTextChrome chrome = FastTextChrome(
          topPadding: 12.0,
          dividerSpacing: 6.0,
          dividerThickness: 2.0,
          dividerColor: Color(0xFFCCCCCC),
          contentPadding: EdgeInsetsDirectional.fromSTEB(
            18.0,
            10.0,
            12.0,
            10.0,
          ),
          backgroundColor: Color(0xFFF5F5F5),
          startBorderColor: Color(0xFF336699),
          startBorderWidth: 4.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );

        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.rtl,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 300.0,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: LinelessMarkdownInlines(
                    chrome: chrome,
                    textDirection: TextDirection.rtl,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderLinelessInlines box = tester
            .renderObject<RenderLinelessInlines>(
              find.byType(LinelessMarkdownInlines),
            );
        expect(box, isA<DirectAlphabeticBaselineBox>());
        expect(box, isNot(isA<MarkdownTextLeaf>()));

        // Expected height: topPadding (12) + vertical padding (20) +
        // dividerSpacing (6) + dividerThickness (2) = 40.
        const double expectedHeight = 40.0;
        // dividerColor is set, so width fills cappedMaxW (min(300, 240) = 240).
        expect(box.size, const Size(240.0, expectedHeight));
        expect(
          box.getDryLayout(const BoxConstraints(maxWidth: 300.0)),
          const Size(240.0, expectedHeight),
        );
        expect(box.getMinIntrinsicWidth(double.infinity), 50.0);
        expect(box.getMaxIntrinsicWidth(double.infinity), 50.0);
        expect(box.getMinIntrinsicHeight(300.0), expectedHeight);
        expect(box.getMaxIntrinsicHeight(300.0), expectedHeight);
        expect(box.directAlphabeticBaseline, isNull);
        expect(
          // ignore: invalid_use_of_protected_member
          box.computeDistanceToActualBaseline(TextBaseline.alphabetic),
          isNull,
        );
        expect(
          box.getDryBaseline(
            const BoxConstraints(maxWidth: 300.0),
            TextBaseline.alphabetic,
          ),
          isNull,
        );

        final SemanticsConfiguration config = SemanticsConfiguration();
        // ignore: invalid_use_of_protected_member
        box.describeSemanticsConfiguration(config);
        expect(config.label, isEmpty);
        expect(config.isSemanticBoundary, isFalse);

        // Verify paint emits background, RTL start border on the right edge,
        // and divider at the bottom edge.
        final _DrawRectSpyCanvas spy = _DrawRectSpyCanvas();
        box.paint(_StubPaintingContext(spy), const Offset(10.0, 20.0));
        expect(spy.rects, <Rect>[
          const Rect.fromLTWH(10.0, 20.0, 240.0, expectedHeight),
          const Rect.fromLTWH(246.0, 20.0, 4.0, expectedHeight),
          const Rect.fromLTWH(10.0, 58.0, 240.0, 2.0),
        ]);
      },
    );

    // Mutations: make RenderLinelessInlines.update a no-op, or drop
    // markNeedsLayout / markNeedsPaint for any diffed field -> size, painted
    // rects, colors, or debugNeedsPaint fail on the same mounted render box.
    testWidgets(
      'updateRenderObject updates chrome and textDirection in place across every diffed field',
      (WidgetTester tester) async {
        Future<void> pumpBox(FastTextChrome chrome, TextDirection dir) async {
          await tester.pumpWidget(
            Directionality(
              textDirection: dir,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 300.0,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: LinelessMarkdownInlines(
                      chrome: chrome,
                      textDirection: dir,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        }

        _DrawRectSpyCanvas paintAtOrigin(RenderLinelessInlines box) {
          final _DrawRectSpyCanvas spy = _DrawRectSpyCanvas();
          box.paint(_StubPaintingContext(spy), Offset.zero);
          return spy;
        }

        const FastTextChrome initialChrome = FastTextChrome(
          topPadding: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(10.0, 6.0, 4.0, 6.0),
          backgroundColor: Color(0xFF111111),
          startBorderColor: Color(0xFF222222),
          startBorderWidth: 2.0,
          expandWidth: false,
          minWidth: 40.0,
          maxWidth: 200.0,
        );
        await pumpBox(initialChrome, TextDirection.ltr);
        final RenderLinelessInlines box = tester
            .renderObject<RenderLinelessInlines>(
              find.byType(LinelessMarkdownInlines),
            );
        expect(box.size, const Size(40.0, 16.0));
        final _DrawRectSpyCanvas initialSpy = paintAtOrigin(box);
        expect(initialSpy.rects, <Rect>[
          const Rect.fromLTWH(0.0, 0.0, 40.0, 16.0),
          const Rect.fromLTWH(0.0, 0.0, 2.0, 16.0),
        ]);
        expect(initialSpy.colorValues, const <int>[0xFF111111, 0xFF222222]);

        // Re-pump with changed topPadding, contentPadding, startBorderWidth,
        // dividerColor presence, and TextDirection.rtl on the same render box.
        const FastTextChrome rtlRuleChrome = FastTextChrome(
          topPadding: 10.0,
          dividerSpacing: 6.0,
          dividerThickness: 2.0,
          dividerColor: Color(0xFFAAAAAA),
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF333333),
          startBorderColor: Color(0xFF444444),
          startBorderWidth: 4.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(rtlRuleChrome, TextDirection.rtl);
        expect(
          identical(
            tester.renderObject<RenderLinelessInlines>(
              find.byType(LinelessMarkdownInlines),
            ),
            box,
          ),
          isTrue,
        );
        expect(box.textDirection, TextDirection.rtl);
        expect(box.chrome, rtlRuleChrome);
        expect(box.size, const Size(240.0, 34.0));
        final _DrawRectSpyCanvas rtlSpy = paintAtOrigin(box);
        expect(rtlSpy.rects, <Rect>[
          const Rect.fromLTWH(0.0, 0.0, 240.0, 34.0),
          const Rect.fromLTWH(236.0, 0.0, 4.0, 34.0),
          const Rect.fromLTWH(0.0, 32.0, 240.0, 2.0),
        ]);
        expect(rtlSpy.colorValues, const <int>[
          0xFF333333,
          0xFF444444,
          0xFFAAAAAA,
        ]);

        // topPadding diff triggers relayout.
        const FastTextChrome topPadChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 6.0,
          dividerThickness: 2.0,
          dividerColor: Color(0xFFAAAAAA),
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF333333),
          startBorderColor: Color(0xFF444444),
          startBorderWidth: 4.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(topPadChrome, TextDirection.rtl);
        expect(box.size, const Size(240.0, 38.0));

        // dividerSpacing diff triggers relayout.
        const FastTextChrome spacingChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 2.0,
          dividerColor: Color(0xFFAAAAAA),
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF333333),
          startBorderColor: Color(0xFF444444),
          startBorderWidth: 4.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(spacingChrome, TextDirection.rtl);
        expect(box.size, const Size(240.0, 42.0));

        // dividerThickness diff while a divider is active triggers relayout.
        const FastTextChrome thickChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          dividerColor: Color(0xFFAAAAAA),
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF333333),
          startBorderColor: Color(0xFF444444),
          startBorderWidth: 4.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(thickChrome, TextDirection.rtl);
        expect(box.size, const Size(240.0, 44.0));
        expect(
          paintAtOrigin(box).rects.last,
          const Rect.fromLTWH(0.0, 40.0, 240.0, 4.0),
        );

        // dividerColor color-only diff preserves size and repaints new color.
        const FastTextChrome ruleColorChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          dividerColor: Color(0xFFBBBBBB),
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF333333),
          startBorderColor: Color(0xFF444444),
          startBorderWidth: 4.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(ruleColorChrome, TextDirection.rtl);
        expect(box.size, const Size(240.0, 44.0));
        expect(paintAtOrigin(box).colorValues.last, 0xFFBBBBBB);

        // backgroundColor, startBorderColor, and startBorderWidth paint-only
        // diffs preserve size and update painted rects and colors.
        const FastTextChrome paintChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          dividerColor: Color(0xFFBBBBBB),
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF555555),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(paintChrome, TextDirection.rtl);
        expect(box.size, const Size(240.0, 44.0));
        final _DrawRectSpyCanvas paintSpy = paintAtOrigin(box);
        expect(paintSpy.rects[1], const Rect.fromLTWH(234.0, 0.0, 6.0, 44.0));
        expect(paintSpy.colorValues, const <int>[
          0xFF555555,
          0xFF666666,
          0xFFBBBBBB,
        ]);

        // Removing dividerColor drops divider height and fillWidth.
        const FastTextChrome noRuleChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF555555),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: false,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(noRuleChrome, TextDirection.rtl);
        expect(box.size, const Size(50.0, 30.0));
        expect(paintAtOrigin(box).rects, <Rect>[
          const Rect.fromLTWH(0.0, 0.0, 50.0, 30.0),
          const Rect.fromLTWH(44.0, 0.0, 6.0, 30.0),
        ]);

        // expandWidth diff fills up to maxWidth.
        const FastTextChrome expandChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF555555),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: true,
          minWidth: 50.0,
          maxWidth: 240.0,
        );
        await pumpBox(expandChrome, TextDirection.rtl);
        expect(box.size, const Size(240.0, 30.0));

        // maxWidth diff caps expanded width.
        const FastTextChrome maxWChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF555555),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: true,
          minWidth: 50.0,
          maxWidth: 180.0,
        );
        await pumpBox(maxWChrome, TextDirection.rtl);
        expect(box.size, const Size(180.0, 30.0));

        // minWidth diff widens non-expanded chrome.
        const FastTextChrome minWChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(16.0, 8.0, 8.0, 8.0),
          backgroundColor: Color(0xFF555555),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: false,
          minWidth: 90.0,
          maxWidth: 180.0,
        );
        await pumpBox(minWChrome, TextDirection.rtl);
        expect(box.size, const Size(90.0, 30.0));

        // contentPadding diff updates both width and height.
        const FastTextChrome padChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(
            60.0,
            12.0,
            50.0,
            12.0,
          ),
          backgroundColor: Color(0xFF555555),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: false,
          minWidth: 90.0,
          maxWidth: 180.0,
        );
        await pumpBox(padChrome, TextDirection.rtl);
        expect(box.size, const Size(110.0, 38.0));

        // textDirection-only diff flips start border from right edge to left.
        await pumpBox(padChrome, TextDirection.ltr);
        expect(
          identical(
            tester.renderObject<RenderLinelessInlines>(
              find.byType(LinelessMarkdownInlines),
            ),
            box,
          ),
          isTrue,
        );
        expect(box.size, const Size(110.0, 38.0));
        expect(
          paintAtOrigin(box).rects[1],
          const Rect.fromLTWH(0.0, 0.0, 6.0, 38.0),
        );

        // Paint-only update schedules repaint without relayout.
        expect(box.debugNeedsPaint, isFalse);
        expect(box.debugNeedsLayout, isFalse);
        const FastTextChrome repaintOnlyChrome = FastTextChrome(
          topPadding: 14.0,
          dividerSpacing: 10.0,
          dividerThickness: 4.0,
          contentPadding: EdgeInsetsDirectional.fromSTEB(
            60.0,
            12.0,
            50.0,
            12.0,
          ),
          backgroundColor: Color(0xFF777777),
          startBorderColor: Color(0xFF666666),
          startBorderWidth: 6.0,
          expandWidth: false,
          minWidth: 90.0,
          maxWidth: 180.0,
        );
        box.update(chrome: repaintOnlyChrome, textDirection: TextDirection.ltr);
        expect(box.debugNeedsPaint, isTrue);
        expect(box.debugNeedsLayout, isFalse);
        await tester.pump();
      },
    );
  });

  group('<p><br></p> versus empty and anchor-only paragraphs', () {
    // Mutation: inlinesDrawLine ignores forcedBreak -> '<p><br></p>' collapses
    // to a zero-height RenderLinelessInlines instead of one text line.
    testWidgets(
      '<p><br></p> takes one text line while empty and anchor-only paragraphs take zero height',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  child: MarkdownView(
                    'x\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final double oneLineHeight = tester
            .getSize(find.byType(MarkdownView))
            .height;
        expect(oneLineHeight, greaterThan(0.0));

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  child: MarkdownView(
                    '<p><br></p>\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinelessMarkdownInlines), findsNothing);
        expect(
          tester.getSize(find.byType(MarkdownView)).height,
          closeTo(oneLineHeight, 0.01),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  child: MarkdownView(
                    '<p>   </p>\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.getSize(find.byType(MarkdownView)).height, 0.0);
        expect(_topContentLeaves(tester), isEmpty);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400.0,
                  child: MarkdownView(
                    '&#32;   &#32;\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(
          tester
              .renderObject<RenderLinelessInlines>(
                find.byType(LinelessMarkdownInlines),
              )
              .size
              .height,
          0.0,
        );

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
                width: 400.0,
                height: 240.0,
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: MarkdownView(
                    '<p><a id="x"></a></p>\n',
                    theme: theme,
                    controller: controller,
                    padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(
          tester
              .renderObject<RenderLinelessInlines>(
                find.byType(LinelessMarkdownInlines),
              )
              .size
              .height,
          0.0,
        );

        final Future<bool> scrolled = controller.scrollToAnchor(
          'x',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue);
        expect(scrollController.offset, greaterThan(0.0));
      },
    );
  });

  group('empty headings on sliver and canvas, and heading trailing breaks', () {
    // Mutations:
    // (a) build the text leaf on empty headings -> height includes one heading
    //     line instead of chrome only;
    // (b) omit width on _CanvasHeadingLayout -> null-painter crash or missing
    //     divider rect when painting an empty level 1 heading on the canvas.
    testWidgets(
      'empty h1 and h3 match heading chrome on sliver and canvas, and anchor-only h1 lands',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownBlockMetrics bm = theme.blockMetrics;
        final FastTextChrome h1Chrome = headingChromeOf(1, bm, theme);
        final FastTextChrome h3Chrome = headingChromeOf(3, bm, theme);
        final double expectedH1 =
            h1Chrome.topPadding +
            h1Chrome.dividerSpacing +
            h1Chrome.dividerThickness;
        final double expectedH3 = h3Chrome.topPadding;

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    '#\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        final double sliverH1 = tester
            .getSize(find.byType(LinelessMarkdownInlines))
            .height;
        expect(sliverH1, closeTo(expectedH1, 0.01));

        // The streaming canvas activates on documents with two or more blocks,
        // so pump two empty headings and derive each heading's height.
        final RenderMarkdownStreamingCanvas canvasH1 =
            await _pumpActiveStreamingCanvas(tester, '#\n\n#\n', theme: theme);
        expect(
          canvasH1.size.height,
          closeTo(2.0 * expectedH1 + theme.blockSpacing, 0.01),
        );
        expect(
          (canvasH1.size.height - theme.blockSpacing) * 0.5,
          closeTo(sliverH1, 0.01),
        );
        expect(canvasH1.debugTextRuns, isEmpty);
        final _DrawRectSpyCanvas h1Spy = _DrawRectSpyCanvas();
        canvasH1.debugPaintDirect(h1Spy);
        expect(h1Spy.rects, <Rect>[
          Rect.fromLTWH(
            0.0,
            bm.majorHeadingTopPadding + bm.headingDividerSpacing,
            canvasH1.size.width,
            bm.headingDividerThickness,
          ),
          Rect.fromLTWH(
            0.0,
            expectedH1 +
                theme.blockSpacing +
                bm.majorHeadingTopPadding +
                bm.headingDividerSpacing,
            canvasH1.size.width,
            bm.headingDividerThickness,
          ),
        ]);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    '###\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        final double sliverH3 = tester
            .getSize(find.byType(LinelessMarkdownInlines))
            .height;
        expect(sliverH3, closeTo(expectedH3, 0.01));

        final RenderMarkdownStreamingCanvas canvasH3 =
            await _pumpActiveStreamingCanvas(
              tester,
              '###\n\n###\n',
              theme: theme,
            );
        expect(
          canvasH3.size.height,
          closeTo(2.0 * expectedH3 + theme.blockSpacing, 0.01),
        );
        expect(
          (canvasH3.size.height - theme.blockSpacing) * 0.5,
          closeTo(sliverH3, 0.01),
        );
        expect(canvasH3.debugTextRuns, isEmpty);
        final _DrawRectSpyCanvas h3Spy = _DrawRectSpyCanvas();
        canvasH3.debugPaintDirect(h3Spy);
        expect(h3Spy.rects, isEmpty);

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 240.0,
                child: MarkdownView(
                  '# <a id="h"></a>\n',
                  theme: theme,
                  controller: controller,
                  padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                  cacheExtent: 1200.0,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Future<bool> scrolled = controller.scrollToAnchor(
          'h',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue);
        expect(controller.scrollController!.offset, greaterThan(0.0));
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(
          tester.getSize(find.byType(LinelessMarkdownInlines)).height,
          closeTo(expectedH1, 0.01),
        );
      },
    );

    // Mutation: emit a trailing newline for a dangling heading break -> '# a<br>'
    // grows to two text lines tall instead of matching '# a'.
    testWidgets(
      'heading trailing single break stays one text line tall while double break is two lines tall',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownBlockMetrics bm = theme.blockMetrics;
        final double chromeH1 =
            bm.majorHeadingTopPadding +
            bm.headingDividerSpacing +
            bm.headingDividerThickness;

        Future<double> measureHeadingHeight(String source) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 600.0,
                    child: MarkdownView(
                      source,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.byType(FastMarkdownText), findsOneWidget);
          return tester.getSize(find.byType(FastMarkdownText)).height;
        }

        final double oneLine = await measureHeadingHeight('# a\n');
        final double textLineHeight = oneLine - chromeH1;
        expect(textLineHeight, greaterThan(0.0));

        expect(await measureHeadingHeight('# a<br>\n'), closeTo(oneLine, 0.01));
        expect(await measureHeadingHeight('# a\\\n'), closeTo(oneLine, 0.01));

        // Explicit HardBreakNode at the end of a heading also stays one line tall.
        const MarkdownDocument hardBreakDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            HeadingNode(
              blockId: 'h-hard-break',
              level: 1,
              text: 'a',
              children: <MarkdownInlineNode>[TextNode('a'), HardBreakNode()],
            ),
          ],
        );
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView.document(
                    document: hardBreakDoc,
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getSize(find.byType(FastMarkdownText)).height,
          closeTo(oneLine, 0.01),
        );

        final double twoLine = await measureHeadingHeight('# a<br><br>\n');
        expect(twoLine, greaterThan(oneLine));
        expect(twoLine - chromeH1, closeTo(2.0 * textLineHeight, 1.0));
      },
    );

    // Mutation: hardcode the canvas heading trailing break to always draw or
    // never draw -> '# a<br>', '# a\\', or '# a<br><br>' diverges from sliver
    // height on RenderMarkdownStreamingCanvas.
    testWidgets(
      'streaming canvas matches sliver height for heading trailing single and double breaks',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownBlockMetrics bm = theme.blockMetrics;
        final double chromeH1 =
            bm.majorHeadingTopPadding +
            bm.headingDividerSpacing +
            bm.headingDividerThickness;

        Future<double> measureSliver(String source) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 600.0,
                    child: MarkdownView(
                      source,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.byType(FastMarkdownText), findsOneWidget);
          return tester.getSize(find.byType(FastMarkdownText)).height;
        }

        Future<({double perHeading, String plainText})> measureCanvas(
          String source,
        ) async {
          final RenderMarkdownStreamingCanvas canvas =
              await _pumpActiveStreamingCanvas(
                tester,
                '$source\n$source',
                theme: theme,
              );
          expect(canvas.debugTextRuns, hasLength(2));
          return (
            perHeading: (canvas.size.height - theme.blockSpacing) * 0.5,
            plainText: canvas.debugTextRuns.first.plainText,
          );
        }

        final double sliverOneLine = await measureSliver('# a\n');
        final double textLineHeight = sliverOneLine - chromeH1;
        expect(textLineHeight, greaterThan(0.0));

        final ({double perHeading, String plainText}) canvasPlain =
            await measureCanvas('# a\n');
        expect(canvasPlain.perHeading, closeTo(sliverOneLine, 0.01));
        expect(canvasPlain.plainText, 'a');

        final double sliverBackslash = await measureSliver('# a\\\n');
        final ({double perHeading, String plainText}) canvasBackslash =
            await measureCanvas('# a\\\n');
        expect(canvasBackslash.perHeading, closeTo(sliverBackslash, 0.01));
        expect(canvasBackslash.perHeading, closeTo(sliverOneLine, 0.01));
        expect(canvasBackslash.plainText, r'a\');

        final double sliverSingleBr = await measureSliver('# a<br>\n');
        final ({double perHeading, String plainText}) canvasSingleBr =
            await measureCanvas('# a<br>\n');
        expect(canvasSingleBr.perHeading, closeTo(sliverSingleBr, 0.01));
        expect(canvasSingleBr.perHeading, closeTo(sliverOneLine, 0.01));
        expect(canvasSingleBr.plainText, 'a');

        final double sliverTwoLine = await measureSliver('# a<br><br>\n');
        final ({double perHeading, String plainText}) canvasTwoLine =
            await measureCanvas('# a<br><br>\n');
        expect(canvasTwoLine.perHeading, closeTo(sliverTwoLine, 0.5));
        expect(canvasTwoLine.perHeading, greaterThan(sliverOneLine));
        expect(
          canvasTwoLine.perHeading - chromeH1,
          closeTo(2.0 * textLineHeight, 1.0),
        );
        expect(canvasTwoLine.plainText, 'a\n');

        // Explicit trailing HardBreakNode on a heading stays one line on canvas.
        const MarkdownDocument hardBreakDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            HeadingNode(
              blockId: 'h-canvas-hard-break',
              level: 1,
              text: 'a',
              children: <MarkdownInlineNode>[TextNode('a'), HardBreakNode()],
            ),
          ],
        );
        final RenderMarkdownStreamingCanvas canvasHardBreak =
            await _pumpCanvasDocument(tester, hardBreakDoc, theme: theme);
        expect(canvasHardBreak.size.height, closeTo(sliverOneLine, 0.01));
        expect(canvasHardBreak.debugTextRuns.single.plainText, 'a');
      },
    );
  });

  group('lineless list item baseline and selection skip', () {
    // Mutations:
    // (a) omit DirectAlphabeticBaselineBox on RenderLinelessInlines or wrap
    //     MarkdownAnchorTarget in ExcludeSemantics ->
    //     RenderMarkdownItemRow.debugBaselineMapFallbackCount > 0 on
    //     '- <a id="x"></a>';
    // (b) register a Selectable on RenderLinelessInlines -> dragging selection
    //     across Alpha / <a id="mid"></a> / Beta adds an extra selectable and
    //     extra separator compared to Alpha / Beta.
    testWidgets(
      'anchor-only list item reports null baseline directly with zero fallback and matches empty item height',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        RenderMarkdownItemRow.debugBaselineMapFallbackCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                height: 240.0,
                child: MarkdownView(
                  '- <a id="x"></a>\n- &#32;\n',
                  controller: controller,
                  padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                  cacheExtent: 1200.0,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Future<bool> scrolled = controller.scrollToAnchor(
          'x',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue);
        expect(controller.scrollController!.offset, greaterThan(0.0));

        expect(RenderMarkdownItemRow.debugBaselineMapFallbackCount, 0);
        final List<RenderMarkdownItemRow> linelessRows = tester
            .renderObjectList<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow),
            )
            .toList();
        expect(linelessRows, hasLength(2));
        expect(
          linelessRows[0].size.height,
          closeTo(linelessRows[1].size.height, 0.01),
        );
        final double linelessRowHeight = linelessRows[0].size.height;

        // Compare row height of '- <a id="x"></a>' directly against an empty
        // '- ' item.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                height: 240.0,
                child: MarkdownView(
                  '- <a id="x"></a>\n- \n',
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final List<RenderMarkdownItemRow> mixedRows = tester
            .renderObjectList<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow),
            )
            .toList();
        expect(mixedRows, hasLength(2));
        expect(
          mixedRows[0].size.height,
          closeTo(mixedRows[1].size.height, 0.01),
        );
        expect(mixedRows[0].size.height, closeTo(linelessRowHeight, 0.01));
      },
    );

    testWidgets(
      'drag selection across a lineless middle paragraph skips it and copies only neighbours',
      (WidgetTester tester) async {
        Future<({String selected, int selectableCount})> dragAcross(
          String source,
        ) async {
          String? selected;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SelectionArea(
                  onSelectionChanged: (SelectedContent? content) {
                    selected = content?.plainText;
                  },
                  child: SizedBox(
                    width: 400.0,
                    height: 300.0,
                    child: MarkdownView(source, selectable: true),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          int countLeafSelectables(
            MultiSelectableSelectionContainerDelegate container,
          ) {
            int total = 0;
            // ignore: invalid_use_of_protected_member
            for (final Selectable s in container.selectables) {
              if (s case final State state) {
                final Widget childWidget = state.widget;
                if (childWidget is SelectionContainer &&
                    childWidget.delegate
                        is MultiSelectableSelectionContainerDelegate) {
                  total += countLeafSelectables(
                    childWidget.delegate!
                        as MultiSelectableSelectionContainerDelegate,
                  );
                  continue;
                }
              }
              total += 1;
            }
            return total;
          }

          final SelectionContainer viewContainer = tester
              .widget<SelectionContainer>(
                find
                    .descendant(
                      of: find.byType(MarkdownView),
                      matching: find.byType(SelectionContainer),
                    )
                    .first,
              );
          final MultiSelectableSelectionContainerDelegate delegate =
              viewContainer.delegate!
                  as MultiSelectableSelectionContainerDelegate;
          final int count = countLeafSelectables(delegate);

          final Rect alphaRect = tester.getRect(find.text('Alpha'));
          final Rect betaRect = tester.getRect(find.text('Beta'));
          final Offset start = Offset(
            alphaRect.left + 1.0,
            alphaRect.center.dy,
          );
          final Offset mid = Offset(
            alphaRect.left + 10.0,
            (alphaRect.bottom + betaRect.top) * 0.5,
          );
          final Offset end = Offset(betaRect.right - 1.0, betaRect.center.dy);

          final TestGesture gesture = await tester.startGesture(
            start,
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          await gesture.moveTo(mid);
          await tester.pump();
          await gesture.moveTo(end);
          await tester.pump();
          await gesture.up();
          await tester.pump();

          return (selected: selected ?? '', selectableCount: count);
        }

        final ({String selected, int selectableCount}) baseline =
            await dragAcross('Alpha\n\nBeta\n');
        expect(baseline.selectableCount, 2);
        expect(baseline.selected, contains('Alpha'));
        expect(baseline.selected, contains('Beta'));

        final ({String selected, int selectableCount}) withLineless =
            await dragAcross('Alpha\n\n<a id="mid"></a>\n\nBeta\n');
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(withLineless.selectableCount, 2);
        expect(withLineless.selected, baseline.selected);
        expect(withLineless.selected, isNot(contains('\n\n')));
      },
    );
  });

  group('public MarkdownRichText empty string preserved', () {
    // Mutation: collapse empty MarkdownRichText inside fast_text.dart ->
    // standalone MarkdownRichText('') has height 0.0 instead of one line.
    testWidgets('standalone MarkdownRichText("") remains one line tall', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: MarkdownRichText('x', style: TextStyle(fontSize: 16.0)),
            ),
          ),
        ),
      );
      await tester.pump();
      final double oneLineHeight = tester
          .getSize(find.byType(MarkdownRichText))
          .height;
      expect(oneLineHeight, greaterThan(0.0));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: MarkdownRichText('', style: TextStyle(fontSize: 16.0)),
            ),
          ),
        ),
      );
      await tester.pump();
      final double emptyHeight = tester
          .getSize(find.byType(MarkdownRichText))
          .height;
      expect(emptyHeight, greaterThan(0.0));
      expect(emptyHeight, closeTo(oneLineHeight, 0.5));
    });
  });

  group('empty table cells on sliver and canvas', () {
    // Mutations:
    // (a) RenderLinelessInlines ignores contentPadding or minWidth -> empty
    //     table row height collapses to 0 or columns narrow below minColumnWidth;
    // (b) _layoutTable sizes empty cells via TextPainter -> canvas empty row
    //     stays 1 text line + 2 * cellPaddingVertical tall instead of
    //     2 * cellPaddingVertical.
    testWidgets(
      'empty row takes 2 * cellPaddingVertical and respects minColumnWidth on sliver and canvas',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownTableMetrics tm = theme.tableMetrics;
        const String tableThreeRows =
            '| H1 | H2 |\n| --- | --- |\n| | |\n| x | |\n';
        const String tableTwoRows = '| H1 | H2 |\n| --- | --- |\n| x | |\n';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    tableThreeRows,
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownTable), findsOneWidget);
        expect(find.byType(LinelessMarkdownInlines), findsNWidgets(3));
        final List<RenderLinelessInlines> emptyCells = tester
            .renderObjectList<RenderLinelessInlines>(
              find.byType(LinelessMarkdownInlines),
            )
            .toList();
        for (final RenderLinelessInlines cell in emptyCells) {
          expect(cell.size.height, closeTo(2.0 * tm.cellPaddingVertical, 0.01));
          expect(cell.size.width, greaterThanOrEqualTo(tm.minColumnWidth));
        }

        final double headerRowHeight = tester.getSize(find.text('H1')).height;
        final double xRowHeight = tester.getSize(find.text('x')).height;
        expect(xRowHeight, greaterThan(2.0 * tm.cellPaddingVertical));
        final double widgetTableHeight = tester
            .getSize(find.byType(MarkdownTable))
            .height;
        expect(
          widgetTableHeight,
          closeTo(
            headerRowHeight + 2.0 * tm.cellPaddingVertical + xRowHeight,
            0.01,
          ),
        );

        // Streaming canvas: compare 3-row table (with empty row) against 2-row
        // table (without empty row), appending a zero-height lineless
        // paragraph so the 2-block document renders on the streaming canvas.
        final RenderMarkdownStreamingCanvas canvas3 =
            await _pumpActiveStreamingCanvas(
              tester,
              '$tableThreeRows\n&#32;\n',
              theme: theme,
            );
        final double canvas3Height = canvas3.size.height;
        expect(canvas3Height, closeTo(widgetTableHeight, 0.5));
        final List<String> runTexts = canvas3.debugTextRuns
            .map((r) => r.plainText)
            .toList();
        expect(runTexts, <String>['H1', 'H2', 'x']);
        expect(
          canvas3.debugTextRuns.last.offset.dy,
          closeTo(
            headerRowHeight +
                2.0 * tm.cellPaddingVertical +
                tm.cellPaddingVertical,
            0.5,
          ),
        );

        final RenderMarkdownStreamingCanvas canvas2 =
            await _pumpActiveStreamingCanvas(
              tester,
              '$tableTwoRows\n&#32;\n',
              theme: theme,
            );
        expect(
          canvas3Height - canvas2.size.height,
          closeTo(2.0 * tm.cellPaddingVertical, 0.01),
        );

        // Verify minColumnWidth > 2 * cellPaddingHorizontal is enforced on both
        // widget table and canvas when a column contains only empty cells.
        final MarkdownThemeData wideMinTheme = theme.copyWith(
          tableMetrics: tm.copyWith(
            minColumnWidth: 64.0,
            cellPaddingHorizontal: 8.0,
            cellPaddingVertical: 6.0,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    '| | x |\n| --- | --- |\n| | |\n',
                    theme: wideMinTheme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final List<RenderLinelessInlines> wideEmptyCells = tester
            .renderObjectList<RenderLinelessInlines>(
              find.byType(LinelessMarkdownInlines),
            )
            .toList();
        expect(wideEmptyCells, hasLength(3));
        expect(wideEmptyCells.first.size.width, greaterThanOrEqualTo(64.0));
        expect(wideEmptyCells.first.size.height, closeTo(12.0, 0.01));

        final RenderMarkdownStreamingCanvas canvasWideMin =
            await _pumpActiveStreamingCanvas(
              tester,
              '| | x |\n| --- | --- |\n| | |\n\n&#32;\n',
              theme: wideMinTheme,
            );
        expect(canvasWideMin.debugTextRuns, hasLength(1));
        expect(
          canvasWideMin.debugTextRuns.single.offset.dx,
          greaterThanOrEqualTo(64.0 + 8.0 - 0.01),
        );

        // Rich lineless cell with inline anchor keeps 2 * cellPaddingVertical
        // row height and registers the anchor target.
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 240.0,
                child: MarkdownView(
                  '| H1 | H2 |\n| --- | --- |\n| <a id="c"></a> | |\n',
                  theme: theme,
                  controller: controller,
                  padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                  cacheExtent: 1200.0,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Future<bool> scrolled = controller.scrollToAnchor(
          'c',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue);
        expect(controller.scrollController!.offset, greaterThan(0.0));
        expect(find.byType(LinelessMarkdownInlines), findsNWidgets(2));
        expect(
          tester.getSize(find.byType(MarkdownTable)).height,
          closeTo(headerRowHeight + 2.0 * tm.cellPaddingVertical, 0.01),
        );
      },
    );
  });

  group('atoms alone in a paragraph always draw a line', () {
    // Mutation: require non-empty inner text or alt on ImageNode,
    // PictureInlineNode, or KbdInlineNode in inlinesDrawLine ->
    // '![](i.png)', '<picture><img src="i.png" alt=""></picture>', or
    // '<kbd></kbd>' collapses to a zero-height RenderLinelessInlines.
    final List<({String label, String source, MarkdownOptions options})> cases =
        <({String label, String source, MarkdownOptions options})>[
          (
            label: 'empty-alt image standalone',
            source: '![](i.png)\n',
            options: const MarkdownOptions(),
          ),
          (
            label: 'empty-alt image through inline path',
            source: '![](i.png)<!---->\n',
            options: const MarkdownOptions(),
          ),
          (
            label: 'empty-alt picture standalone under github',
            source: '<picture><img src="i.png" alt=""></picture>\n',
            options: const MarkdownOptions.github(),
          ),
          (
            label: 'empty-alt picture through inline path under github',
            source:
                '<picture><img src="i.png" alt=""></picture><a id="p"></a>\n',
            options: const MarkdownOptions.github(),
          ),
          (
            label: 'inline math atom',
            source:
                r'$x$'
                '\n',
            options: const MarkdownOptions(),
          ),
          (
            label: 'footnote reference atom',
            source: '[^1]\n\n[^1]: note\n',
            options: const MarkdownOptions(),
          ),
          (
            label: 'empty kbd atom under github',
            source: '<kbd></kbd>\n',
            options: const MarkdownOptions.github(),
          ),
        ];

    for (final ({String label, String source, MarkdownOptions options}) tc
        in cases) {
      testWidgets(
        '${tc.label} mounts no lineless box and has positive height',
        (WidgetTester tester) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 600.0,
                    child: MarkdownView(
                      tc.source,
                      options: tc.options,
                      delegates: const MarkdownBuilderDelegates(
                        enableBuiltInMath: false,
                      ),
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull, reason: tc.label);
          expect(
            find.byType(LinelessMarkdownInlines),
            findsNothing,
            reason: tc.label,
          );
          expect(
            tester.getSize(find.byType(MarkdownView)).height,
            greaterThan(0.0),
            reason: tc.label,
          );
        },
      );
    }
  });

  group('empty blockquote on sliver and canvas', () {
    // Mutation: skip inlineLeafFor in _buildBlockquote's single-paragraph path
    // -> '> &#32;' stays 1 text line + 2 * blockquotePaddingVertical tall in
    // MarkdownView instead of 2 * blockquotePaddingVertical.
    testWidgets(
      '> &#32; draws chrome only on sliver and canvas, and > <a id="q"></a> lands',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final double expectedQuoteHeight =
            2.0 * theme.blockMetrics.blockquotePaddingVertical;

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    '> &#32;\n',
                    theme: theme,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(
          tester.getSize(find.byType(LinelessMarkdownInlines)).height,
          closeTo(expectedQuoteHeight, 0.01),
        );

        final RenderMarkdownStreamingCanvas canvas =
            await _pumpActiveStreamingCanvas(
              tester,
              '> &#32;\n\n> &#32;\n',
              theme: theme,
            );
        expect(
          canvas.size.height,
          closeTo(2.0 * expectedQuoteHeight + theme.blockSpacing, 0.01),
        );
        expect(
          (canvas.size.height - theme.blockSpacing) * 0.5,
          closeTo(expectedQuoteHeight, 0.01),
        );
        expect(canvas.debugTextRuns, isEmpty);

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 240.0,
                child: MarkdownView(
                  '> <a id="q"></a>\n',
                  theme: theme,
                  controller: controller,
                  padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                  cacheExtent: 1200.0,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Future<bool> scrolled = controller.scrollToAnchor(
          'q',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue);
        expect(controller.scrollController!.offset, greaterThan(0.0));
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(
          tester.getSize(find.byType(LinelessMarkdownInlines)).height,
          closeTo(expectedQuoteHeight, 0.01),
        );
      },
    );
  });

  group('footnote back-link preserved on anchor-only body', () {
    // Mutation: inlineLeafFor ignores the back-link run -> '[^1]: <a id="x"></a>'
    // collapses to a lineless box and drops the '↩' back-link.
    testWidgets(
      'footnote with anchor-only body renders its back-link on one line and lands anchor',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 240.0,
                child: MarkdownView(
                  'Text[^1]\n\n[^1]: <a id="x"></a>\n',
                  controller: controller,
                  padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                  cacheExtent: 1200.0,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final Future<bool> scrolled = controller.scrollToAnchor(
          'x',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue);
        expect(controller.scrollController!.offset, greaterThan(0.0));

        expect(
          find.byType(LinelessMarkdownInlines, skipOffstage: false),
          findsNothing,
        );
        final Finder backLink = find.byWidgetPredicate(
          (Widget w) =>
              w is RichText &&
              w.text.toPlainText(includeSemanticsLabels: false) == '↩',
        );
        expect(backLink, findsOneWidget);
        expect(tester.getSize(backLink).height, greaterThan(0.0));
      },
    );
  });

  group('soft break follows softBreakAsHardBreak', () {
    // Mutations: hardcode softBreakAsHardBreak to false or true at any
    // inlinesDrawLine caller (inlineLeafFor, buildFastOrRichInlineText,
    // _buildHeading, _buildBlockQuote, or the heading/paragraph/table-cell
    // layout arms in RenderMarkdownStreamingCanvas) -> the matching false or
    // true block case fails.
    testWidgets(
      'heading, paragraph, blockquote and table cell with lone SoftBreakNode toggle between lineless and one line',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownBlockMetrics bm = theme.blockMetrics;
        final MarkdownTableMetrics tm = theme.tableMetrics;
        final FastTextChrome h1Chrome = headingChromeOf(1, bm, theme);
        final double chromeH1 =
            h1Chrome.topPadding +
            h1Chrome.dividerSpacing +
            h1Chrome.dividerThickness;
        final double chromeQuote = 2.0 * bm.blockquotePaddingVertical;
        final double chromeEmptyRow = 2.0 * tm.cellPaddingVertical;

        const List<MarkdownInlineNode> onlySoft = <MarkdownInlineNode>[
          SoftBreakNode(),
        ];
        const HeadingNode headingBlock = HeadingNode(
          blockId: 'sb-h',
          level: 1,
          text: '',
          children: onlySoft,
        );
        const ParagraphNode paragraphBlock = ParagraphNode(
          blockId: 'sb-p',
          children: onlySoft,
        );
        const BlockQuoteNode quoteBlock = BlockQuoteNode(
          blockId: 'sb-q',
          children: <MarkdownBlockNode>[
            ParagraphNode(blockId: 'sb-qp', children: onlySoft),
          ],
        );
        const TableNode tableBlock = TableNode(
          blockId: 'sb-t',
          alignments: <TableAlignment>[TableAlignment.none],
          headers: <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[TableCellNode(children: onlySoft)],
          ],
        );

        MarkdownDocument docFor(
          MarkdownBlockNode block, {
          required bool softBreakAsHardBreak,
        }) => MarkdownDocument(
          source: '',
          options: MarkdownOptions(softBreakAsHardBreak: softBreakAsHardBreak),
          blocks: <MarkdownBlockNode>[block],
        );

        Future<double> pumpViewDoc(MarkdownDocument doc) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 600.0,
                    child: MarkdownView.document(
                      document: doc,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          return tester.getSize(find.byType(MarkdownView)).height;
        }

        // Heading: sliver and canvas.
        final double hFalseView = await pumpViewDoc(
          docFor(headingBlock, softBreakAsHardBreak: false),
        );
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(hFalseView, closeTo(chromeH1, 0.01));

        final double hTrueView = await pumpViewDoc(
          docFor(headingBlock, softBreakAsHardBreak: true),
        );
        expect(find.byType(LinelessMarkdownInlines), findsNothing);
        expect(find.byType(FastMarkdownText), findsOneWidget);
        expect(hTrueView, greaterThan(chromeH1));

        final RenderMarkdownStreamingCanvas hFalseCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(headingBlock, softBreakAsHardBreak: false),
              theme: theme,
            );
        expect(hFalseCanvas.size.height, closeTo(chromeH1, 0.01));
        expect(hFalseCanvas.debugTextRuns, isEmpty);

        final RenderMarkdownStreamingCanvas hTrueCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(headingBlock, softBreakAsHardBreak: true),
              theme: theme,
            );
        expect(hTrueCanvas.size.height, greaterThan(chromeH1));
        expect(hTrueCanvas.debugTextRuns, hasLength(1));

        // Paragraph: sliver and canvas.
        final double pFalseView = await pumpViewDoc(
          docFor(paragraphBlock, softBreakAsHardBreak: false),
        );
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(pFalseView, 0.0);

        final double pTrueView = await pumpViewDoc(
          docFor(paragraphBlock, softBreakAsHardBreak: true),
        );
        expect(find.byType(LinelessMarkdownInlines), findsNothing);
        expect(find.byType(FastMarkdownText), findsOneWidget);
        expect(pTrueView, greaterThan(0.0));

        final RenderMarkdownStreamingCanvas pFalseCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(paragraphBlock, softBreakAsHardBreak: false),
              theme: theme,
            );
        expect(pFalseCanvas.size.height, 0.0);
        expect(pFalseCanvas.debugTextRuns, isEmpty);

        final RenderMarkdownStreamingCanvas pTrueCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(paragraphBlock, softBreakAsHardBreak: true),
              theme: theme,
            );
        expect(pTrueCanvas.size.height, greaterThan(0.0));
        expect(pTrueCanvas.debugTextRuns, hasLength(1));

        // Blockquote single-paragraph: sliver and canvas.
        final double qFalseView = await pumpViewDoc(
          docFor(quoteBlock, softBreakAsHardBreak: false),
        );
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(qFalseView, closeTo(chromeQuote, 0.01));

        final double qTrueView = await pumpViewDoc(
          docFor(quoteBlock, softBreakAsHardBreak: true),
        );
        expect(find.byType(LinelessMarkdownInlines), findsNothing);
        expect(find.byType(FastMarkdownText), findsOneWidget);
        expect(qTrueView, greaterThan(chromeQuote));

        final RenderMarkdownStreamingCanvas qFalseCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(quoteBlock, softBreakAsHardBreak: false),
              theme: theme,
            );
        expect(qFalseCanvas.size.height, closeTo(chromeQuote, 0.01));
        expect(qFalseCanvas.debugTextRuns, isEmpty);

        final RenderMarkdownStreamingCanvas qTrueCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(quoteBlock, softBreakAsHardBreak: true),
              theme: theme,
            );
        expect(qTrueCanvas.size.height, greaterThan(chromeQuote));
        expect(qTrueCanvas.debugTextRuns, hasLength(1));

        // Table cell: sliver and canvas.
        final double tFalseView = await pumpViewDoc(
          docFor(tableBlock, softBreakAsHardBreak: false),
        );
        expect(find.byType(LinelessMarkdownInlines), findsOneWidget);
        expect(
          tester.getSize(find.byType(LinelessMarkdownInlines)).height,
          closeTo(chromeEmptyRow, 0.01),
        );

        final double tTrueView = await pumpViewDoc(
          docFor(tableBlock, softBreakAsHardBreak: true),
        );
        expect(find.byType(LinelessMarkdownInlines), findsNothing);
        expect(tTrueView, greaterThan(tFalseView));

        final RenderMarkdownStreamingCanvas tFalseCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(tableBlock, softBreakAsHardBreak: false),
              theme: theme,
            );
        expect(
          tFalseCanvas.debugTextRuns.map((r) => r.plainText).toList(),
          <String>['H'],
        );
        final double tFalseCanvasHeight = tFalseCanvas.size.height;
        expect(tFalseCanvasHeight, closeTo(tFalseView, 0.5));

        final RenderMarkdownStreamingCanvas tTrueCanvas =
            await _pumpCanvasDocument(
              tester,
              docFor(tableBlock, softBreakAsHardBreak: true),
              theme: theme,
            );
        expect(tTrueCanvas.debugTextRuns, hasLength(2));
        expect(tTrueCanvas.size.height, greaterThan(tFalseCanvasHeight));
      },
    );
  });

  group('resolveHtml forwarding and lineless anchor slug arms', () {
    // Mutations:
    // (a) hardcode resolveHtml to false in inlineLeafFor,
    //     buildFastOrRichInlineText, _buildHeading, or _buildBlockQuote ->
    //     scrollToAnchor fails on the matching <a id="..." href="..."></a>
    //     block under MarkdownOptions.github();
    // (b) delete the AnchorInlineNode.name, LinkNode, or container-recursion
    //     arms of the lineless slug collector -> scrollToAnchor returns false
    //     on <a name="n"></a>, <a id/name href>, or *<a name="n"></a>*.
    testWidgets(
      'github preset registers link anchors, name anchors, and container-nested anchors on lineless blocks',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownBlockMetrics bm = theme.blockMetrics;
        final FastTextChrome h1Chrome = headingChromeOf(1, bm, theme);
        final double expectedH1 =
            h1Chrome.topPadding +
            h1Chrome.dividerSpacing +
            h1Chrome.dividerThickness;
        final double expectedQuote = 2.0 * bm.blockquotePaddingVertical;

        Future<void> expectLinelessAnchorLands(
          String source,
          String slug,
          double expectedHeight,
        ) async {
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 240.0,
                  child: MarkdownView(
                    '$source\nAfter\n',
                    key: UniqueKey(),
                    options: const MarkdownOptions.github(),
                    theme: theme,
                    controller: controller,
                    padding: const EdgeInsets.only(top: 600.0, bottom: 600.0),
                    cacheExtent: 1200.0,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final Future<bool> scrolled = controller.scrollToAnchor(
            slug,
            duration: Duration.zero,
          );
          await tester.pumpAndSettle();
          expect(await scrolled, isTrue, reason: '$source -> #$slug');
          expect(
            controller.scrollController!.offset,
            greaterThan(0.0),
            reason: '$source -> #$slug',
          );
          expect(
            find.byType(LinelessMarkdownInlines),
            findsOneWidget,
            reason: source,
          );
          expect(
            tester.getSize(find.byType(LinelessMarkdownInlines)).height,
            closeTo(expectedHeight, 0.01),
            reason: source,
          );
        }

        await expectLinelessAnchorLands(
          '<a id="x" href="https://example.com"></a>\n',
          'x',
          0.0,
        );
        await expectLinelessAnchorLands(
          '<a name="lname" href="https://example.com"></a>\n',
          'lname',
          0.0,
        );
        await expectLinelessAnchorLands(
          '# <a id="hlink" href="https://example.com"></a>\n',
          'hlink',
          expectedH1,
        );
        await expectLinelessAnchorLands(
          '> <a id="qlink" href="https://example.com"></a>\n',
          'qlink',
          expectedQuote,
        );
        await expectLinelessAnchorLands('<a name="n"></a>\n', 'n', 0.0);
        await expectLinelessAnchorLands('*<a name="n"></a>*\n', 'n', 0.0);
      },
    );

    // Mutation: hardcode resolveHtml to false at inlinesDrawLine in
    // inlineLeafFor, buildFastOrRichInlineText, _buildHeading, or
    // _buildBlockQuote -> <tt>   </tt> collapses to LinelessMarkdownInlines
    // under MarkdownOptions.github() instead of preserving spaces on one line.
    testWidgets(
      '<tt>   </tt> draws a line under github preset across paragraph, heading and blockquote, and collapses under default options',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownBlockMetrics bm = theme.blockMetrics;
        final FastTextChrome h1Chrome = headingChromeOf(1, bm, theme);
        final double expectedH1 =
            h1Chrome.topPadding +
            h1Chrome.dividerSpacing +
            h1Chrome.dividerThickness;
        final double expectedQuote = 2.0 * bm.blockquotePaddingVertical;

        Future<double> pumpTt(String source, MarkdownOptions options) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 600.0,
                    child: MarkdownView(
                      source,
                      options: options,
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull, reason: source);
          return tester.getSize(find.byType(MarkdownView)).height;
        }

        final List<(String, double)> shapes = <(String, double)>[
          ('<tt>   </tt>\n', 0.0),
          ('# <tt>   </tt>\n', expectedH1),
          ('> <tt>   </tt>\n', expectedQuote),
        ];
        for (final (String source, double chromeHeight) in shapes) {
          final double githubHeight = await pumpTt(
            source,
            const MarkdownOptions.github(),
          );
          expect(
            find.byType(LinelessMarkdownInlines),
            findsNothing,
            reason: 'github: $source',
          );
          expect(
            githubHeight,
            greaterThan(chromeHeight),
            reason: 'github: $source',
          );

          final double defaultHeight = await pumpTt(
            source,
            const MarkdownOptions(),
          );
          expect(
            find.byType(LinelessMarkdownInlines),
            findsOneWidget,
            reason: 'default: $source',
          );
          expect(
            defaultHeight,
            closeTo(chromeHeight, 0.01),
            reason: 'default: $source',
          );
        }
      },
    );
  });
}

final class _StubPaintingContext extends Fake implements PaintingContext {
  _StubPaintingContext(this.canvas);

  @override
  final Canvas canvas;
}
