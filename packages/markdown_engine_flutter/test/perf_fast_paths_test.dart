import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        debugDeepNestingCheckCount,
        debugNestedInsetPrePassCount,
        debugVisuallyEmptyCheckCount;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownHorizontalOverflowBox, RenderHorizontalOverflowBox;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show
        MarkdownTaskCheckboxBaseline,
        debugBodyBaselineMeasureCount,
        debugClearBodyBaselineCache;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show MarkdownItemRow, MarkdownSuppressBaseline, RenderMarkdownItemRow;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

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

double _globalAlphabeticBaseline(RenderBox box) {
  final double? baseline = box.getDryBaseline(
    box.constraints,
    TextBaseline.alphabetic,
  );
  expect(baseline, isNotNull);
  return box.localToGlobal(Offset.zero).dy + baseline!;
}

void main() {
  const MarkdownThemeData lightTheme = MarkdownThemeData.light();

  // Mutation: drop `_sharedBodyBaselines` in `measureBodyAlphabeticBaseline`
  // so every new host lays out a fresh `TextPainter('x')`.
  testWidgets(
    'measureBodyAlphabeticBaseline caches across fresh hosts and non-scrollable views',
    (WidgetTester tester) async {
      debugClearBodyBaselineCache();
      debugBodyBaselineMeasureCount = 0;

      const String taskMd =
          '- [x] First task item\n'
          '- [ ] Second task item\n'
          '- [x] Third task item\n';

      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            taskMd,
            key: ValueKey<String>('host-1'),
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            taskMd,
            key: ValueKey<String>('host-2'),
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _wrapViewport(
          child: const SingleChildScrollView(
            child: MarkdownView(
              taskMd,
              key: ValueKey<String>('host-3'),
              scrollable: false,
              theme: lightTheme,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 1);

      const String bulletMd = '- Bullet A\n- Bullet B\n- Bullet C\n';
      final int beforeBullets = debugBodyBaselineMeasureCount;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            bulletMd,
            key: ValueKey<String>('bullet-host-1'),
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final int afterFirstBulletHost = debugBodyBaselineMeasureCount;
      expect(afterFirstBulletHost, lessThanOrEqualTo(beforeBullets + 1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            bulletMd,
            key: ValueKey<String>('bullet-host-2'),
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, afterFirstBulletHost);
    },
  );

  // Mutation: call `isVisuallyEmptyBlock` unconditionally in
  // `blockIndexHasBottomSpacing` or `findLastVisibleBlockIndex` (or revert
  // sliver/column hosts to per-block `listIndexHasBottomSpacing` scans).
  testWidgets(
    'bottom-spacing lookup runs zero isVisuallyEmptyBlock checks on non-HTML documents across build and scroll',
    (WidgetTester tester) async {
      final StringBuffer sb = StringBuffer();
      for (int i = 1; i <= 30; i++) {
        sb
          ..writeln('## Section $i')
          ..writeln()
          ..writeln('Paragraph $i with plain prose.')
          ..writeln()
          ..writeln('- Item ${i}a')
          ..writeln('- Item ${i}b')
          ..writeln();
      }
      final String docSource = sb.toString();
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      debugVisuallyEmptyCheckCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView(
            docSource,
            scrollController: scrollController,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      for (int step = 1; step <= 5; step++) {
        scrollController.jumpTo(step * 400.0);
        await tester.pump();
      }
      expect(debugVisuallyEmptyCheckCount, 0);

      await tester.pumpWidget(
        _wrapViewport(
          child: SingleChildScrollView(
            child: MarkdownView(
              docSource,
              scrollable: false,
              theme: lightTheme,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(debugVisuallyEmptyCheckCount, 0);

      // Empty HTML blocks still suppress spacing cleanly.
      const String emptyHtmlMd =
          'Alpha\n\n<!-- c1 -->\n\n<!-- c2 -->\n\nBeta\n\n<!-- trailing -->';
      debugVisuallyEmptyCheckCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            emptyHtmlMd,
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
      expect(debugVisuallyEmptyCheckCount, greaterThan(0));
    },
  );

  // Mutation: remove `_containerHasPotentialChildContainer`,
  // `nestedInsetCheckedShallow`, or `_deepNestingExpando` memoization in
  // `block_renderer.dart`.
  testWidgets(
    'shallow leaf containers skip deep-nesting walks and depth-2 containers scan once across rebuilds',
    (WidgetTester tester) async {
      const String shallowMd =
          '> Single paragraph quote.\n\n'
          '> [!NOTE]\n'
          '> Single paragraph alert.\n\n'
          '- Flat item 1\n'
          '- Flat item 2\n'
          '- Flat item 3\n\n'
          'Term A\n'
          ': Single paragraph definition.\n';

      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(child: const MarkdownView(shallowMd, theme: lightTheme)),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 0);
      expect(debugNestedInsetPrePassCount, 0);

      // Depth-2 container (blockquote holding a list): checked once on outer
      // blockquote, inner list skipped via nestedInsetCheckedShallow, and
      // memoized across a dark-theme rebuild of the same document.
      final MarkdownDocument depth2Doc = const MarkdownEngine().parse(
        '> - Nested item 1\n> - Nested item 2\n',
      );
      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(document: depth2Doc, theme: lightTheme),
        ),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 1);
      expect(debugNestedInsetPrePassCount, 0);

      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            document: depth2Doc,
            theme: const MarkdownThemeData.dark(),
          ),
        ),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 1);
      expect(debugNestedInsetPrePassCount, 0);
    },
  );

  // Mutation: drop the `effectiveContext.listDepth > 0` guard around
  // `MarkdownSuppressBaseline` in `_buildAlert`.
  testWidgets(
    'top-level alerts omit MarkdownSuppressBaseline while list-nested alerts keep it',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '> [!NOTE]\n> Top-level callout.\n',
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownSuppressBaseline), findsNothing);

      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- > [!NOTE]\n  > Alert inside list item.\n',
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownSuppressBaseline), findsOneWidget);
    },
  );

  // Mutation: remove the `DirectAlphabeticBaselineBox` fast path in
  // `RenderMarkdownItemRow.performLayout` and always call
  // `getDistanceToBaseline`.
  testWidgets(
    'RenderMarkdownItemRow resolves task and bullet baselines via DirectAlphabeticBaselineBox with zero map fallbacks',
    (WidgetTester tester) async {
      RenderMarkdownItemRow.debugBaselineMapFallbackCount = 0;

      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- Bullet one\n'
            '- Bullet two\n\n'
            '- [x] Completed task\n'
            '- [ ] Pending task\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(RenderMarkdownItemRow.debugBaselineMapFallbackCount, 0);

      // Heading inside a list item still aligns marker and heading baselines.
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- # Heading item\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(MarkdownItemRow), findsOneWidget);
      final RenderMarkdownItemRow headingRow = tester
          .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
      final double markerBase = _globalAlphabeticBaseline(
        headingRow.firstChild!,
      );
      final double headingBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.text('Heading item')),
      );
      expect((markerBase - headingBase).abs(), lessThanOrEqualTo(1.0));
    },
  );

  // Mutation: call `child.getDistanceToBaseline` inside
  // `RenderFirstChildBaselineColumn.directAlphabeticBaseline` instead of
  // returning `DirectAlphabeticBaselineBox.useFallback`, or return `null`
  // from `RenderMarkdownItemRow.directAlphabeticBaseline` when
  // `_alignedBaseline == null`.
  testWidgets(
    'RenderFirstChildBaselineColumn uses direct baselines for plain paragraphs and falls back safely for wrapped children',
    (WidgetTester tester) async {
      // Plain multi-paragraph item stays on the direct path with zero map
      // fallbacks.
      RenderMarkdownItemRow.debugBaselineMapFallbackCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- First paragraph\n\n  Second paragraph\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(RenderMarkdownItemRow.debugBaselineMapFallbackCount, 0);

      // Anchored multi-block item wraps children in MarkdownBlockAnchor inside
      // FirstChildBaselineColumn; fallback runs on the direct child during
      // RenderMarkdownItemRow.performLayout without tripping box.dart:2479.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      RenderMarkdownItemRow.debugBaselineMapFallbackCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView(
            '- Anchored first paragraph\n\n  Anchored second paragraph\n',
            controller: controller,
            renderOptions: const MarkdownRenderOptions(alignNestedBlocks: true),
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        RenderMarkdownItemRow.debugBaselineMapFallbackCount,
        greaterThan(0),
      );
      final RenderMarkdownItemRow anchoredRow = tester
          .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
      expect(
        (_globalAlphabeticBaseline(anchoredRow.firstChild!) -
                _globalAlphabeticBaseline(
                  tester.renderObject<RenderBox>(
                    find.text('Anchored first paragraph'),
                  ),
                ))
            .abs(),
        lessThanOrEqualTo(1.0),
      );

      // Leading empty HTML ahead of a heading shifts the marker down via the
      // fallback path without layout assertions.
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- <!-- c -->\n\n  # Heading After Empty\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final RenderMarkdownItemRow htmlHeadingRow = tester
          .renderObject<RenderMarkdownItemRow>(
            find.byType(MarkdownItemRow).first,
          );
      expect(
        htmlHeadingRow.firstChild!.localToGlobal(Offset.zero).dy,
        greaterThan(htmlHeadingRow.localToGlobal(Offset.zero).dy + 4.0),
      );

      // Nested MarkdownItemRow whose content has no baseline leaves
      // `_alignedBaseline == null`; directAlphabeticBaseline returns
      // useFallback so the outer row falls back to the inner marker baseline
      // (24.0) and shifts the outer marker (6.0) down by 18.0.
      await tester.pumpWidget(
        _wrapViewport(
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              MarkdownItemRow(
                children: <Widget>[
                  MarkdownTaskCheckboxBaseline(
                    baselineOffset: 6.0,
                    child: SizedBox(width: 16.0, height: 16.0),
                  ),
                  SizedBox(width: 8.0),
                  Expanded(
                    child: MarkdownItemRow(
                      children: <Widget>[
                        MarkdownTaskCheckboxBaseline(
                          baselineOffset: 24.0,
                          child: SizedBox(width: 16.0, height: 30.0),
                        ),
                        SizedBox(width: 8.0),
                        Expanded(child: SizedBox(width: 80.0, height: 60.0)),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final List<RenderMarkdownItemRow> nestedRows = tester
          .renderObjectList<RenderMarkdownItemRow>(find.byType(MarkdownItemRow))
          .toList();
      expect(nestedRows, hasLength(2));
      expect(
        nestedRows[0].firstChild!.localToGlobal(Offset.zero).dy -
            nestedRows[0].localToGlobal(Offset.zero).dy,
        closeTo(18.0, 0.01),
      );
    },
  );

  // Mutations:
  // (a) eagerly allocate `LayerHandle<ClipRectLayer>()` in
  //     `RenderHorizontalOverflowBox` -> `debugHasClipLayerHandle` is true
  //     while fitting;
  // (b) drop the `_activeOverflowingBoxCount == 0` guard in
  //     `_hasOverflowingHorizontalAncestor` -> `debugOverflowAncestorWalkCount`
  //     is > 0 when `_SafeRenderParagraph` paints;
  // (c) drop `_hasActiveHandleLayers` check in `_SafeRenderParagraph.paint` ->
  //     unselected sibling rich paragraph walks ancestors while another table
  //     overflows.
  testWidgets(
    'fitting RenderHorizontalOverflowBox allocates no clip LayerHandle and skips ancestor walks during paint',
    (WidgetTester tester) async {
      const String fittingMd =
          'Paragraph with [link](https://example.com) and `code`.\n\n'
          '| A | B | C |\n'
          '| --- | --- | --- |\n'
          '| 1 | 2 | 3 |\n\n'
          '```dart\n'
          'int x = 1;\n'
          '```\n';

      RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 600.0),
          child: const MarkdownView(fittingMd, theme: lightTheme),
        ),
      );
      await tester.pump();

      final List<RenderHorizontalOverflowBox> boxes = tester
          .renderObjectList<RenderHorizontalOverflowBox>(
            find.byType(MarkdownHorizontalOverflowBox),
          )
          .toList();
      expect(boxes, hasLength(2));
      for (final RenderHorizontalOverflowBox box in boxes) {
        expect(box.debugIsOverflowing, isFalse);
        expect(box.debugHasClipLayer, isFalse);
        expect(box.debugHasClipLayerHandle, isFalse);
        expect(box.debugHasFocusNode, isFalse);
        expect(box.debugRecognizerCount, 0);
      }
      expect(RenderHorizontalOverflowBox.debugActiveOverflowingBoxCount, 0);
      expect(RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount, 0);

      // With a wide overflowing table on the same page, active count tracks
      // accurately and an unselected rich sibling paragraph still avoids
      // ancestor walks.
      const String wideMd =
          'Sibling [link](https://example.com) paragraph.\n\n'
          '| Col1 | Col2 | Col3 | Col4 | Col5 | Col6 | Col7 | Col8 |\n'
          '| --- | --- | --- | --- | --- | --- | --- | --- |\n'
          '| WideA | WideB | WideC | WideD | WideE | WideF | WideG | WideH |\n';

      RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(240.0, 600.0),
          child: const MarkdownView(wideMd, theme: lightTheme),
        ),
      );
      await tester.pump();

      final RenderHorizontalOverflowBox wideBox = tester
          .renderObject<RenderHorizontalOverflowBox>(
            find.byType(MarkdownHorizontalOverflowBox),
          );
      expect(wideBox.debugIsOverflowing, isTrue);
      expect(wideBox.debugHasClipLayerHandle, isTrue);
      expect(RenderHorizontalOverflowBox.debugActiveOverflowingBoxCount, 1);
      expect(RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount, 0);

      // Unmounting decrements active overflowing count back to 0.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(RenderHorizontalOverflowBox.debugActiveOverflowingBoxCount, 0);
    },
  );

  // Mutation: drop `_hasAnyHorizontalOverflowWork` short-circuit in
  // `RenderMarkdownStreamingCanvas._ensureHorizontalScrollRegions` /
  // `handleEvent` -> `debugHorizontalScrollRegionScanCount > 0` on fitting
  // streaming content.
  testWidgets(
    'streaming canvas skips _hScrollRegions walks while no block overflows and scans once overflow appears',
    (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);

      stream.append(
        '# Stream Title\n\n'
        'Short streaming paragraph.\n\n'
        '| A | B |\n'
        '| --- | --- |\n'
        '| 1 | 2 |\n\n'
        '```dart\n'
        'final int a = 1;\n'
        '```\n',
      );
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 600.0),
          child: MarkdownView.streaming(controller: stream, theme: lightTheme),
        ),
      );
      await tester.pump();

      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas canvasBox = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );

      final TestPointer mouse = TestPointer(1, PointerDeviceKind.mouse);
      final Offset center = tester.getCenter(
        find.byType(MarkdownStreamingCanvasLeaf),
      );
      await tester.sendEventToBinding(mouse.hover(center));
      await tester.sendEventToBinding(mouse.scroll(const Offset(40.0, 0.0)));
      await tester.pump();

      expect(canvasBox.debugHorizontalScrollRegionScanCount, 0);
      expect(canvasBox.debugHorizontalScrollRegions, isEmpty);
      expect(canvasBox.debugHorizontalScrollRegionScanCount, 0);

      // Appending an overflowing code block triggers region collection on demand.
      stream.append('\n```dart\nfinal String wide = "${'x' * 220}";\n```\n');
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollRegions, hasLength(1));
      expect(
        canvasBox.debugHorizontalScrollRegionScanCount,
        greaterThanOrEqualTo(1),
      );
    },
  );
}
