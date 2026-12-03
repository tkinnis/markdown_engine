import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show ListNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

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
}
