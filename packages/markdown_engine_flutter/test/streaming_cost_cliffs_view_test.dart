import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ListNode, TableCellNode, TableNode, TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/design_values.dart'
    show bodyRunFontWeight, tableHeaderFontWeight;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownRenderEnvironment;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_auto_layout.dart'
    show SpanningCell, resolveAutoTableColumnWidths;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

final class _FillRectRecordingCanvas implements Canvas {
  final List<({Rect rect, Color color})> filledRects =
      <({Rect rect, Color color})>[];

  @override
  void drawRect(Rect rect, Paint paint) {
    if (paint.style == PaintingStyle.fill) {
      filledRects.add((rect: rect, color: paint.color));
    }
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 2000.0, 2000.0);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(() {
    debugResetStreamingCanvasCounters();
  });

  testWidgets(
    'streaming_single_list_uses_canvas_and_skips_rechecks_on_settle',
    (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      final ScrollController scrollController = ScrollController();
      addTearDown(stream.dispose);
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600.0,
              height: 600.0,
              child: MarkdownView.streaming(
                controller: stream,
                scrollController: scrollController,
              ),
            ),
          ),
        ),
      );

      const int frames = 100;
      const int itemsPerFrame = 20;
      const int totalItems = frames * itemsPerFrame;

      for (int f = 0; f < frames; f++) {
        final StringBuffer chunk = StringBuffer();
        for (int k = 0; k < itemsPerFrame; k++) {
          final int idx = f * itemsPerFrame + k;
          chunk.write('- item $idx\n');
        }
        stream.append(chunk.toString());
        final int paintedBefore = debugCanvasPaintedListItems;
        await tester.pump();
        final int paintedThisFrame =
            debugCanvasPaintedListItems - paintedBefore;
        expect(paintedThisFrame, lessThan(60));
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
      }

      // Verify binary-searched viewport painting in the middle of the list too.
      scrollController.jumpTo(15000.0);
      final int paintedMidBefore = debugCanvasPaintedListItems;
      await tester.pump();
      expect(debugCanvasPaintedListItems - paintedMidBefore, lessThan(60));

      scrollController.jumpTo(0.0);
      await tester.pump();

      // Settle the 2,000-item list with a trailing heading and pump.
      stream.append('\n# End\n');
      final int paintedSettleBefore = debugCanvasPaintedListItems;
      await tester.pump();
      expect(debugCanvasPaintedListItems - paintedSettleBefore, lessThan(60));

      expect(stream.settledPrefixBlockCount, 1);
      expect(
        (stream.currentDocument.blocks[0] as ListNode).items.length,
        totalItems,
      );
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      expect(debugCanvasListItemLayouts, lessThanOrEqualTo(2150));
      expect(debugCanvasSupportItemChecks, lessThanOrEqualTo(2150));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('streaming_canvas_list_painter_graduation_selection_and_copy', (
    WidgetTester tester,
  ) async {
    String? copiedClipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            final Map<Object?, Object?> args =
                call.arguments as Map<Object?, Object?>;
            copiedClipboard = args['text'] as String?;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final StreamingMarkdownController stream = StreamingMarkdownController();
    addTearDown(stream.dispose);

    // Frame 1: initial empty mount inside SelectionArea.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600.0,
            height: 600.0,
            child: SelectionArea(
              child: MarkdownView.streaming(
                controller: stream,
                selectable: true,
              ),
            ),
          ),
        ),
      ),
    );

    // Frame 2: two items mount on RenderMarkdownStreamingCanvas.
    stream.append('- alpha\n- beta\n');
    await tester.pump();
    expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Frame 3: '- alpha' graduates into prefixItems while '- beta' stays live.
    stream.append('- gamma\n');
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Frame 4: '- beta' graduates into prefixItems; '- delta' adds nested code.
    stream.append('- delta\n  ```dart\n  x();\n  ```\n');
    await tester.pump();
    expect(tester.takeException(), isNull);

    final RenderMarkdownStreamingCanvas canvas = tester
        .renderObject<RenderMarkdownStreamingCanvas>(
          find.byType(MarkdownStreamingCanvasLeaf),
        );
    final Selectable? selectable = canvas.debugSelectable;
    expect(selectable, isNotNull);

    selectable!.dispatchSelectionEvent(const SelectAllSelectionEvent());
    await tester.pump();
    expect(tester.takeException(), isNull);

    final SelectedContent? selected = selectable.getSelectedContent();
    expect(selected?.plainText, 'alpha\nbeta\ngamma\ndelta\nx();');
    expect(selected!.plainText.length, canvas.debugTotalSelectableLength);

    final List<Rect> copyRects = canvas.debugCopyTargetRects;
    expect(copyRects, hasLength(1));
    await tester.tapAt(canvas.localToGlobal(copyRects.single.center));
    await tester.pump();
    expect(copiedClipboard, 'x();\n');

    await tester.pump(const Duration(milliseconds: 1600));
    expect(tester.takeException(), isNull);
  });

  testWidgets('streaming_no_blank_heading_hybrid_split', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
    addTearDown(() async {
      MarkdownBuiltInRenderers.clearCaches();
      await MarkdownBuiltInRenderers.dispose();
    });

    // A surface tall enough for all 52 blocks keeps the streaming tail laid
    // out on every frame; in a short viewport it scrolls out of the cache
    // extent and is not built.
    tester.view.physicalSize = const Size(800.0, 8000.0);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final StreamingMarkdownController stream = StreamingMarkdownController();
    addTearDown(stream.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600.0,
            height: 8000.0,
            child: MarkdownView.streaming(controller: stream),
          ),
        ),
      ),
    );

    // Stream '# Title\n' with NO blank line before the Mermaid fence, plus
    // the first prose paragraph so both '# Title' and Mermaid settle on Cut B.
    stream.append('# Title\n```mermaid\ngraph TD; A-->B;\n```\nParagraph 0.\n');
    await tester.pump();

    expect(stream.settledPrefixBlockCount, 2);
    expect(find.byType(SliverMarkdownDocument), findsOneWidget);
    expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
    expect(find.byType(VectorGraphic), findsOneWidget);

    final Widget settledHeadingWidget = tester.widget(find.text('Title'));
    final RenderObject settledMermaidRender = tester.renderObject(
      find.byType(VectorGraphic),
    );

    for (int i = 1; i < 50; i++) {
      stream.append('\nParagraph $i with streaming prose tokens.\n');
      await tester.pump();
      expect(
        identical(tester.widget(find.text('Title')), settledHeadingWidget),
        isTrue,
      );
      expect(
        identical(
          tester.renderObject(find.byType(VectorGraphic)),
          settledMermaidRender,
        ),
        isTrue,
      );
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
    }

    expect(stream.settledPrefixBlockCount, 51);
    expect(tester.takeException(), isNull);
  });

  testWidgets('streaming_hybrid_canvas_tail_list_skips_settled_item_rechecks', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
    addTearDown(() async {
      MarkdownBuiltInRenderers.clearCaches();
      await MarkdownBuiltInRenderers.dispose();
    });

    tester.view.physicalSize = const Size(800.0, 8000.0);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final StreamingMarkdownController stream = StreamingMarkdownController();
    addTearDown(stream.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600.0,
            height: 8000.0,
            child: MarkdownView.streaming(controller: stream),
          ),
        ),
      ),
    );

    stream.append('```mermaid\ngraph TD; A-->B;\n```\n');
    await tester.pump();

    const int frames = 100;
    const int itemsPerFrame = 20;
    for (int f = 0; f < frames; f++) {
      final StringBuffer chunk = StringBuffer();
      for (int k = 0; k < itemsPerFrame; k++) {
        chunk.write('- item ${f * itemsPerFrame + k}\n');
      }
      stream.append(chunk.toString());
      await tester.pump();
      expect(find.byType(SliverMarkdownDocument), findsOneWidget);
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
    }

    expect(stream.settledPrefixBlockCount, 1);
    expect(
      (stream.currentDocument.blocks[1] as ListNode).items.length,
      frames * itemsPerFrame,
    );
    expect(debugCanvasSupportItemChecks, lessThanOrEqualTo(2150));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'streaming_canvas_crlf_split_on_long_list_skips_prefix_item_comparisons',
    (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600.0,
              height: 600.0,
              child: MarkdownView.streaming(controller: stream),
            ),
          ),
        ),
      );

      stream.append('${'- item\n' * 2000}- tail\r');
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final ListNode beforeLf =
          stream.currentDocument.blocks.single as ListNode;
      expect(beforeLf.items.length, 2001);

      debugResetStreamingCanvasCounters();
      stream.append('\n');
      await tester.pump();

      final ListNode afterLf = stream.currentDocument.blocks.single as ListNode;
      expect(identical(beforeLf, afterLf), isFalse);
      expect(beforeLf.span.length, afterLf.span.length);
      expect(debugCanvasListItemLayouts, 0);
      expect(debugCanvasSameListItemChecks, 1);
      expect(tester.takeException(), isNull);
    },
  );

  // Mutations that must redden this test:
  // 1. Re-introducing narrowWrapped cache invalidation on _TableCellCache
  //    (debugCanvasTableSpanBuilds spikes for previously wrapped cells on
  //    subsequent chunks).
  // 2. Re-laying out cell painters only when tp.width > innerW instead of
  //    targetWrapW != entry.wrapWidth (widening viewport resize leaves
  //    previously wrapped cells stuck at their old narrow width).
  // 3. Inlining row-fill resolution per cell (debugCanvasTableRowFillCalls
  //    equals rowCount * columnCount instead of rowCount).
  testWidgets(
    'streaming_canvas_table_reuses_width_independent_cells_relayouts_only_changed_targets_and_resolves_one_fill_per_row',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(2000.0, 1200.0);
      addTearDown(tester.view.reset);

      const MarkdownThemeData theme = MarkdownThemeData.light();
      final double twoCellPadH = theme.tableMetrics.cellPaddingHorizontal * 2.0;
      final double minColW = math.max(0.0, theme.tableMetrics.minColumnWidth);

      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);

      double viewportWidth = 600.0;
      late StateSetter setViewportState;
      late MarkdownRenderEnvironment capturedEnv;
      final Widget streamingView = MarkdownView.streaming(
        controller: stream,
        theme: theme,
        padding: EdgeInsets.zero,
        selectable: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                setViewportState = setState;
                capturedEnv = MarkdownRenderEnvironment.resolve(context);
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: viewportWidth,
                    height: 600.0,
                    child: streamingView,
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      final TextStyle headerStyle = capturedEnv.resolveTextStyle(
        theme.bodyTextStyle().copyWith(fontWeight: tableHeaderFontWeight),
      );
      final TextStyle bodyStyle = capturedEnv.resolveTextStyle(
        theme.bodyTextStyle().copyWith(fontWeight: bodyRunFontWeight),
      );

      ({double minW, double maxW}) measureCell(
        String text, {
        required bool isHeader,
      }) {
        final TextPainter tp = TextPainter(
          text: TextSpan(text: text, style: isHeader ? headerStyle : bodyStyle),
          textAlign: TextAlign.start,
          textDirection: capturedEnv.textDirection,
          textScaler: capturedEnv.textScaler,
          locale: capturedEnv.locale,
        )..layout();
        final double minW = tp.minIntrinsicWidth + twoCellPadH;
        final double maxW = tp.maxIntrinsicWidth + twoCellPadH;
        tp.dispose();
        return (minW: minW, maxW: maxW);
      }

      final List<List<String>> logicalRows = <List<String>>[];
      final List<List<({double minW, double maxW})>> measuredRows =
          <List<({double minW, double maxW})>>[];
      final List<List<double>> trackedWrapWidths = <List<double>>[];

      ({List<double> colWidths, int expectedRelayouts}) advanceModel(
        List<List<String>> appendedRows,
        double available,
      ) {
        for (final List<String> row in appendedRows) {
          final bool isHeader = logicalRows.isEmpty;
          logicalRows.add(row);
          measuredRows.add(<({double minW, double maxW})>[
            for (final String text in row)
              measureCell(text, isHeader: isHeader),
          ]);
          trackedWrapWidths.add(
            List<double>.filled(row.length, double.infinity),
          );
        }
        final List<double> colMin = List<double>.filled(3, minColW);
        final List<double> colMax = List<double>.filled(3, minColW);
        for (int r = 0; r < measuredRows.length; r++) {
          for (int c = 0; c < 3; c++) {
            colMin[c] = math.max(colMin[c], measuredRows[r][c].minW);
            colMax[c] = math.max(colMax[c], measuredRows[r][c].maxW);
          }
        }
        final List<double> colWidths = resolveAutoTableColumnWidths(
          columnMin: colMin,
          columnMax: colMax,
          spanning: const <SpanningCell>[],
          available: available,
        );
        int relayouts = 0;
        for (int r = 0; r < measuredRows.length; r++) {
          for (int c = 0; c < 3; c++) {
            final double innerW = math.max(0.0, colWidths[c] - twoCellPadH);
            final double unwrappedW = measuredRows[r][c].maxW - twoCellPadH;
            final double targetWrapW = innerW >= unwrappedW
                ? double.infinity
                : innerW;
            if (targetWrapW != trackedWrapWidths[r][c]) {
              trackedWrapWidths[r][c] = targetWrapW;
              relayouts++;
            }
          }
        }
        return (colWidths: colWidths, expectedRelayouts: relayouts);
      }

      // Chunk 1: heading + header + 2 body rows at 600 px (interpolating t).
      debugResetStreamingCanvasCounters();
      stream.append(
        '# Stream\n\n'
        '| ColA | ColB | ColC |\n'
        '| --- | --- | --- |\n'
        '| alpha beta gamma delta epsilon | one two three four five six | hi |\n'
        '| short | tiny | ok |\n',
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      expect(find.byType(SliverMarkdownDocument), findsNothing);

      final RenderMarkdownStreamingCanvas canvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      final ({List<double> colWidths, int expectedRelayouts}) step1 =
          advanceModel(<List<String>>[
            <String>['ColA', 'ColB', 'ColC'],
            <String>[
              'alpha beta gamma delta epsilon',
              'one two three four five six',
              'hi',
            ],
            <String>['short', 'tiny', 'ok'],
          ], 600.0);

      final List<double> widths1 = canvas.debugTableColumnWidths(1);
      for (int c = 0; c < 3; c++) {
        expect(widths1[c], closeTo(step1.colWidths[c], 1e-6));
      }
      expect(debugCanvasTableSpanBuilds, 9);
      expect(step1.expectedRelayouts, 2);
      expect(debugCanvasTablePainterRelayouts, step1.expectedRelayouts);
      expect(debugCanvasTableRowFillCalls, 3);

      // Chunk 2: append a row with a long unbreakable word + prose in col 2,
      // shifting t so cols 0 and 1 narrow and col 2 widens.
      debugResetStreamingCanvasCounters();
      stream.append(
        '| a | b | Supercalifragilistic longer trailing words here |\n',
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      expect(find.byType(SliverMarkdownDocument), findsNothing);

      final ({List<double> colWidths, int expectedRelayouts}) step2 =
          advanceModel(<List<String>>[
            <String>[
              'a',
              'b',
              'Supercalifragilistic longer trailing words here',
            ],
          ], 600.0);

      final List<double> widths2 = canvas.debugTableColumnWidths(1);
      expect(widths2[0], lessThan(widths1[0]));
      expect(widths2[1], lessThan(widths1[1]));
      expect(widths2[2], greaterThan(widths1[2]));
      for (int c = 0; c < 3; c++) {
        expect(widths2[c], closeTo(step2.colWidths[c], 1e-6));
      }
      expect(debugCanvasTableSpanBuilds, 3);
      expect(step2.expectedRelayouts, 3);
      expect(debugCanvasTablePainterRelayouts, step2.expectedRelayouts);
      expect(debugCanvasTableRowFillCalls, 4);

      final List<
        List<({double painterWidth, double wrapWidth, int col, int colspan})>
      >
      metrics2 = canvas.debugTableCellLayoutMetrics(1);
      for (int r = 0; r < metrics2.length; r++) {
        for (int c = 0; c < 3; c++) {
          final double innerW = math.max(0.0, widths2[c] - twoCellPadH);
          expect(metrics2[r][c].painterWidth, lessThanOrEqualTo(innerW + 1e-6));
          if (trackedWrapWidths[r][c].isInfinite) {
            expect(metrics2[r][c].wrapWidth, double.infinity);
          } else {
            expect(
              metrics2[r][c].wrapWidth,
              closeTo(trackedWrapWidths[r][c], 1e-6),
            );
          }
        }
      }
      expect(metrics2[1][0].painterWidth, lessThan(widths1[0] - twoCellPadH));
      expect(metrics2[1][1].painterWidth, lessThan(widths1[1] - twoCellPadH));

      // Chunk 3: append a short row that does not change any column width ->
      // only the 3 new cells build spans and 0 painters re-layout.
      debugResetStreamingCanvasCounters();
      stream.append('| x | y | z |\n');
      await tester.pump();
      expect(tester.takeException(), isNull);

      final ({List<double> colWidths, int expectedRelayouts}) step3 =
          advanceModel(<List<String>>[
            <String>['x', 'y', 'z'],
          ], 600.0);
      expect(debugCanvasTableSpanBuilds, 3);
      expect(step3.expectedRelayouts, 0);
      expect(debugCanvasTablePainterRelayouts, 0);
      expect(debugCanvasTableRowFillCalls, 5);

      // Viewport resize 1 (600 -> 1200): wrapped cells widen without rebuilding
      // any InlineSpan, and only the 3 wrapped cells re-layout their painters.
      debugResetStreamingCanvasCounters();
      setViewportState(() {
        viewportWidth = 1200.0;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);

      final ({List<double> colWidths, int expectedRelayouts}) step4 =
          advanceModel(const <List<String>>[], 1200.0);
      final List<double> widths4 = canvas.debugTableColumnWidths(1);
      for (int c = 0; c < 3; c++) {
        expect(widths4[c], closeTo(step4.colWidths[c], 1e-6));
      }
      expect(debugCanvasTableSpanBuilds, 0);
      expect(step4.expectedRelayouts, 3);
      expect(debugCanvasTablePainterRelayouts, step4.expectedRelayouts);
      expect(debugCanvasTableRowFillCalls, 5);

      final List<
        List<({double painterWidth, double wrapWidth, int col, int colspan})>
      >
      metrics4 = canvas.debugTableCellLayoutMetrics(1);
      for (final (int r, int c) in const <(int, int)>[(1, 0), (1, 1), (3, 2)]) {
        final double oldInnerW = widths2[c] - twoCellPadH;
        final double newInnerW = widths4[c] - twoCellPadH;
        expect(metrics4[r][c].painterWidth, greaterThan(oldInnerW));
        expect(
          metrics4[r][c].painterWidth,
          lessThanOrEqualTo(newInnerW + 1e-6),
        );
        expect(metrics4[r][c].wrapWidth, closeTo(newInnerW, 1e-6));
      }

      // Viewport resize 2 (1200 -> 1800): all columns fit at max-content width
      // so the 3 wrapped cells unwrap back to double.infinity with 0 span
      // builds.
      debugResetStreamingCanvasCounters();
      setViewportState(() {
        viewportWidth = 1800.0;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);

      final ({List<double> colWidths, int expectedRelayouts}) step5 =
          advanceModel(const <List<String>>[], 1800.0);
      expect(debugCanvasTableSpanBuilds, 0);
      expect(step5.expectedRelayouts, 3);
      expect(debugCanvasTablePainterRelayouts, step5.expectedRelayouts);
      expect(debugCanvasTableRowFillCalls, 5);

      final List<
        List<({double painterWidth, double wrapWidth, int col, int colspan})>
      >
      metrics5 = canvas.debugTableCellLayoutMetrics(1);
      for (int r = 0; r < metrics5.length; r++) {
        for (int c = 0; c < 3; c++) {
          expect(metrics5[r][c].wrapWidth, double.infinity);
          expect(
            metrics5[r][c].painterWidth,
            closeTo(measuredRows[r][c].maxW - twoCellPadH, 1e-6),
          );
        }
      }
    },
  );

  // Mutations that must redden this test:
  // 1. Returning `null` unconditionally from `_resolveCanvasTableRowFill`.
  // 2. Swapping `effectiveTableHeaderBackground` and
  //    `effectiveTableStripeBackground`.
  // 3. Computing `bodyRow = rowIndex - 1` instead of
  //    `rowIndex - (hasHeaderRow ? 1 : 0)` (stripes wrong rows on a headerless
  //    3-row table).
  // 4. Duplicating `canvas.drawRect(rowRect, fillPaint)` in `_paintLayout`.
  // 5. Using `layout.maxAvailableWidth` instead of `layout.totalWidth` for the
  //    row fill rectangle width.
  testWidgets(
    'streaming_canvas_table_paints_row_fills_with_table_width_for_headered_and_headerless_tables',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1200.0, 800.0);
      addTearDown(tester.view.reset);

      const MarkdownThemeData theme = MarkdownThemeData.light();
      const double viewportWidth = 800.0;
      expect(
        theme.effectiveTableHeaderBackground.toARGB32(),
        isNot(theme.effectiveTableStripeBackground.toARGB32()),
      );

      Future<RenderMarkdownStreamingCanvas> pumpDirectTable(
        MarkdownDocument doc,
      ) async {
        final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: doc,
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(payload.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: viewportWidth,
                  child: Builder(
                    builder: (BuildContext context) {
                      return MarkdownStreamingCanvasLeaf(
                        listenable: payload,
                        ambientTheme: theme,
                        environment: MarkdownRenderEnvironment.resolve(context),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        return tester.renderObject<RenderMarkdownStreamingCanvas>(
          find.byType(MarkdownStreamingCanvasLeaf),
        );
      }

      // 1. Headered fitting GFM table (1 header + 4 body rows): fills on
      // header row 0 and odd body rows (row indices 2 and 4), each drawn once
      // with width == totalWidth < viewportWidth.
      const String headeredMd =
          '| ColA | ColB |\n'
          '| --- | --- |\n'
          '| r0a | r0b |\n'
          '| r1a | r1b |\n'
          '| r2a | r2b |\n'
          '| r3a | r3b |\n';
      final RenderMarkdownStreamingCanvas headeredCanvas =
          await pumpDirectTable(const MarkdownEngine().parse(headeredMd));
      final ({
        double totalWidth,
        double gridHeight,
        double height,
        bool hasHorizontalOverflow,
      })
      headeredMetrics = headeredCanvas.debugTableMetrics(0)!;
      final List<double> headeredRowHeights = headeredCanvas
          .debugTableRowHeights(0);
      expect(headeredRowHeights, hasLength(5));
      expect(headeredMetrics.hasHorizontalOverflow, isFalse);
      expect(headeredMetrics.totalWidth, lessThan(viewportWidth - 100.0));

      final _FillRectRecordingCanvas headeredRecorder =
          _FillRectRecordingCanvas();
      headeredCanvas.debugPaintDirect(headeredRecorder);
      expect(headeredRecorder.filledRects, hasLength(3));

      double rowTop(List<double> heights, int index) {
        double y = 0.0;
        for (int i = 0; i < index; i++) {
          y += heights[i];
        }
        return y;
      }

      expect(
        headeredRecorder.filledRects[0].rect,
        Rect.fromLTWH(
          0.0,
          0.0,
          headeredMetrics.totalWidth,
          headeredRowHeights[0],
        ),
      );
      expect(
        headeredRecorder.filledRects[0].color.toARGB32(),
        theme.effectiveTableHeaderBackground.toARGB32(),
      );
      expect(
        headeredRecorder.filledRects[1].rect,
        Rect.fromLTWH(
          0.0,
          rowTop(headeredRowHeights, 2),
          headeredMetrics.totalWidth,
          headeredRowHeights[2],
        ),
      );
      expect(
        headeredRecorder.filledRects[1].color.toARGB32(),
        theme.effectiveTableStripeBackground.toARGB32(),
      );
      expect(
        headeredRecorder.filledRects[2].rect,
        Rect.fromLTWH(
          0.0,
          rowTop(headeredRowHeights, 4),
          headeredMetrics.totalWidth,
          headeredRowHeights[4],
        ),
      );
      expect(
        headeredRecorder.filledRects[2].color.toARGB32(),
        theme.effectiveTableStripeBackground.toARGB32(),
      );

      // 2. Headerless 3-row TableNode: exactly one fill on row 1 with the
      // stripe color.
      const TableNode headerlessTable = TableNode(
        blockId: 'headerless-fills',
        alignments: <TableAlignment>[TableAlignment.none, TableAlignment.none],
        headers: <TableCellNode>[],
        rows: <List<TableCellNode>>[
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('r0a')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('r0b')]),
          ],
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('r1a')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('r1b')]),
          ],
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('r2a')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('r2b')]),
          ],
        ],
      );
      final RenderMarkdownStreamingCanvas headerlessCanvas =
          await pumpDirectTable(
            MarkdownDocument(
              source: '',
              blocks: const <MarkdownBlockNode>[headerlessTable],
            ),
          );
      final ({
        double totalWidth,
        double gridHeight,
        double height,
        bool hasHorizontalOverflow,
      })
      headerlessMetrics = headerlessCanvas.debugTableMetrics(0)!;
      final List<double> headerlessRowHeights = headerlessCanvas
          .debugTableRowHeights(0);
      expect(headerlessRowHeights, hasLength(3));
      expect(headerlessMetrics.totalWidth, lessThan(viewportWidth - 100.0));

      final _FillRectRecordingCanvas headerlessRecorder =
          _FillRectRecordingCanvas();
      headerlessCanvas.debugPaintDirect(headerlessRecorder);
      expect(headerlessRecorder.filledRects, hasLength(1));
      expect(
        headerlessRecorder.filledRects.single.rect,
        Rect.fromLTWH(
          0.0,
          headerlessRowHeights[0],
          headerlessMetrics.totalWidth,
          headerlessRowHeights[1],
        ),
      );
      expect(
        headerlessRecorder.filledRects.single.color.toARGB32(),
        theme.effectiveTableStripeBackground.toARGB32(),
      );
    },
  );

  testWidgets(
    'streaming_canvas_table_completes_ragged_partial_row_chunk_matching_one_shot_layout',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1200.0, 800.0);
      addTearDown(tester.view.reset);

      const MarkdownThemeData theme = MarkdownThemeData.light();
      const String chunk1 =
          '# Stream\n\n'
          '| ColA | ColB | ColC |\n'
          '| --- | --- | --- |\n'
          '| a';
      const String chunk2 = ' | b | c |\n';

      final StreamingMarkdownController streamed =
          StreamingMarkdownController();
      addTearDown(streamed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.streaming(
                  key: const ValueKey<String>('streamed'),
                  controller: streamed,
                  theme: theme,
                  padding: EdgeInsets.zero,
                  selectable: false,
                ),
              ),
            ),
          ),
        ),
      );

      streamed.append(chunk1);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas streamedCanvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      expect(streamedCanvas.debugTableColumnWidths(1), hasLength(3));

      streamed.append(chunk2);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

      final List<double> streamedWidths = streamedCanvas.debugTableColumnWidths(
        1,
      );
      final List<double> streamedHeights = streamedCanvas.debugTableRowHeights(
        1,
      );
      final ({
        double totalWidth,
        double gridHeight,
        double height,
        bool hasHorizontalOverflow,
      })
      streamedMetrics = streamedCanvas.debugTableMetrics(1)!;
      final List<
        ({
          String plainText,
          InlineSpan? span,
          Offset offset,
          double width,
          int lineCount,
        })
      >
      streamedRuns = streamedCanvas.debugTextRuns;

      final StreamingMarkdownController oneShot = StreamingMarkdownController();
      addTearDown(oneShot.dispose);
      oneShot.append(chunk1 + chunk2);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.streaming(
                  key: const ValueKey<String>('oneshot'),
                  controller: oneShot,
                  theme: theme,
                  padding: EdgeInsets.zero,
                  selectable: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

      final RenderMarkdownStreamingCanvas oneShotCanvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      final List<double> oneShotWidths = oneShotCanvas.debugTableColumnWidths(
        1,
      );
      final List<double> oneShotHeights = oneShotCanvas.debugTableRowHeights(1);
      final ({
        double totalWidth,
        double gridHeight,
        double height,
        bool hasHorizontalOverflow,
      })
      oneShotMetrics = oneShotCanvas.debugTableMetrics(1)!;
      final List<
        ({
          String plainText,
          InlineSpan? span,
          Offset offset,
          double width,
          int lineCount,
        })
      >
      oneShotRuns = oneShotCanvas.debugTextRuns;

      expect(streamedWidths, hasLength(oneShotWidths.length));
      for (int c = 0; c < oneShotWidths.length; c++) {
        expect(streamedWidths[c], closeTo(oneShotWidths[c], 1e-6));
      }
      expect(streamedHeights, hasLength(oneShotHeights.length));
      for (int r = 0; r < oneShotHeights.length; r++) {
        expect(streamedHeights[r], closeTo(oneShotHeights[r], 1e-6));
      }
      expect(
        streamedMetrics.totalWidth,
        closeTo(oneShotMetrics.totalWidth, 1e-6),
      );
      expect(
        streamedMetrics.gridHeight,
        closeTo(oneShotMetrics.gridHeight, 1e-6),
      );
      expect(streamedMetrics.height, closeTo(oneShotMetrics.height, 1e-6));
      expect(
        streamedMetrics.hasHorizontalOverflow,
        oneShotMetrics.hasHorizontalOverflow,
      );
      expect(streamedRuns, hasLength(oneShotRuns.length));
      for (int i = 0; i < oneShotRuns.length; i++) {
        expect(streamedRuns[i].plainText, oneShotRuns[i].plainText);
        expect(
          streamedRuns[i].offset.dx,
          closeTo(oneShotRuns[i].offset.dx, 1e-6),
        );
        expect(
          streamedRuns[i].offset.dy,
          closeTo(oneShotRuns[i].offset.dy, 1e-6),
        );
        expect(streamedRuns[i].width, closeTo(oneShotRuns[i].width, 1e-6));
      }
    },
  );
}
