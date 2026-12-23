import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AlignedBlockNode,
        BlockQuoteNode,
        HtmlBlockNode,
        ListItemNode,
        ListNode,
        ParagraphNode,
        TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        VisibleBlocks,
        debugDeepNestingCheckCount,
        debugNestedInsetPrePassCount,
        debugVisibleBlocksGateCount,
        debugVisuallyEmptyCheckCount;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show
        BuiltInMermaidDiagram,
        debugDiagramHasGlobalPointerRoute,
        debugDiagramHasPanRecognizer,
        debugDiagramNavigatorLookups,
        resetDebugDiagramNavigatorLookups;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/code_tab_stops.dart'
    show codeTabStopsMinIntrinsicWidth;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/diagram_view.dart'
    show
        MarkdownDiagramCardSizing,
        MarkdownDiagramViewport,
        RenderMarkdownDiagramCardSizing,
        RenderMarkdownDiagramViewport;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastTextChrome,
        MarkdownHorizontalOverflowBox,
        MarkdownParagraphLeaf,
        MarkdownRenderEnvironment,
        RenderHorizontalOverflowBox,
        RenderMarkdownParagraph;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/find_highlight.dart'
    show MarkdownFindPaint;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show MarkdownFlowPadding, RenderMarkdownFlowPadding;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show
        MarkdownTaskCheckboxBaseline,
        debugBodyBaselineKeysEqual,
        debugBodyBaselineMeasureCount,
        debugClearBodyBaselineCache,
        debugDetachBodyBaselineSystemFontsListener,
        measureBodyAlphabeticBaseline;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show
        MarkdownItemRow,
        MarkdownRowPadding,
        MarkdownSuppressBaseline,
        RenderMarkdownItemRow;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;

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

Future<void> _notifySystemFontsChanged(WidgetTester tester) async {
  final Completer<void> done = Completer<void>();
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.system.name,
    SystemChannels.system.codec.encodeMessage(<String, Object>{
      'type': 'fontsChange',
    }),
    (ByteData? _) {
      if (!done.isCompleted) {
        done.complete();
      }
    },
  );
  await done.future;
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

  // Mutations:
  // (a) register `systemFonts` listener only on cache miss (after identity-slot
  //     and `_sharedBodyBaselines` hits) so pre-binding cached entries never
  //     attach the listener after `PaintingBinding` initializes (fails on
  //     87b0c08);
  // (b) delete `_ensureSystemFontsListener()` or omit `_lastBaselineValue =
  //     null` in `_clearSharedBodyBaselines()`;
  // (c) omit `textDirection`, `textScaler`, or `locale` from the identity slot
  //     or `_BodyBaselineKey.operator ==`.
  testWidgets(
    'measureBodyAlphabeticBaseline keys on fontSize, TextScaler, TextDirection, Locale, and invalidates on systemFonts',
    (WidgetTester tester) async {
      addTearDown(debugClearBodyBaselineCache);
      debugClearBodyBaselineCache();
      debugBodyBaselineMeasureCount = 0;

      // Exercise theme fontSize, TextScaler, and TextDirection through views.
      const String taskMd = '- [x] Task item\n';
      await tester.pumpWidget(
        _wrapViewport(child: const MarkdownView(taskMd, theme: lightTheme)),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 1);

      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView(
            taskMd,
            theme: lightTheme.copyWith(fontSize: 24.0),
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 2);

      await tester.pumpWidget(
        _wrapViewport(
          child: Builder(
            builder: (BuildContext context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2.0)),
              child: const MarkdownView(taskMd, theme: lightTheme),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 3);

      await tester.pumpWidget(
        _wrapViewport(
          child: const Directionality(
            textDirection: TextDirection.rtl,
            child: MarkdownView(taskMd, theme: lightTheme),
          ),
        ),
      );
      await tester.pump();
      expect(debugBodyBaselineMeasureCount, 4);

      // Direct cache-key and identity-slot verification with a retained
      // `const TextStyle`.
      debugClearBodyBaselineCache();
      debugBodyBaselineMeasureCount = 0;

      const TextStyle retainedStyle = TextStyle(fontSize: 16.0, height: 1.5);
      final double baseLtr = measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, 1);

      expect(
        measureBodyAlphabeticBaseline(
          style: retainedStyle,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
          locale: null,
        ),
        baseLtr,
      );
      expect(debugBodyBaselineMeasureCount, 1);

      final double scaled = measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: const TextScaler.linear(2.0),
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, 2);
      expect(scaled, closeTo(baseLtr * 2.0, 0.5));

      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.rtl,
        textScaler: const TextScaler.linear(2.0),
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, 3);

      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.rtl,
        textScaler: const TextScaler.linear(2.0),
        locale: const Locale('ja', 'JP'),
      );
      expect(debugBodyBaselineMeasureCount, 4);

      final double largeFont = measureBodyAlphabeticBaseline(
        style: const TextStyle(fontSize: 28.0, height: 1.5),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, 5);
      expect(largeFont, greaterThan(baseLtr + 8.0));

      final double runtimeFontSize = retainedStyle.fontSize!;
      final TextStyle freshEqualStyle = TextStyle(
        fontSize: runtimeFontSize,
        height: 1.5,
      );
      expect(identical(freshEqualStyle, retainedStyle), isFalse);
      expect(
        measureBodyAlphabeticBaseline(
          style: freshEqualStyle,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
          locale: null,
        ),
        baseLtr,
      );
      expect(debugBodyBaselineMeasureCount, 5);

      expect(
        debugBodyBaselineKeysEqual(
          styleA: retainedStyle,
          textDirectionA: TextDirection.ltr,
          textScalerA: TextScaler.noScaling,
          localeA: null,
          styleB: freshEqualStyle,
          textDirectionB: TextDirection.ltr,
          textScalerB: TextScaler.noScaling,
          localeB: null,
        ),
        isTrue,
      );
      expect(
        debugBodyBaselineKeysEqual(
          styleA: retainedStyle,
          textDirectionA: TextDirection.ltr,
          textScalerA: TextScaler.noScaling,
          localeA: null,
          styleB: retainedStyle,
          textDirectionB: TextDirection.rtl,
          textScalerB: TextScaler.noScaling,
          localeB: null,
        ),
        isFalse,
      );
      expect(
        debugBodyBaselineKeysEqual(
          styleA: retainedStyle,
          textDirectionA: TextDirection.ltr,
          textScalerA: TextScaler.noScaling,
          localeA: null,
          styleB: retainedStyle,
          textDirectionB: TextDirection.ltr,
          textScalerB: const TextScaler.linear(2.0),
          localeB: null,
        ),
        isFalse,
      );
      expect(
        debugBodyBaselineKeysEqual(
          styleA: retainedStyle,
          textDirectionA: TextDirection.ltr,
          textScalerA: TextScaler.noScaling,
          localeA: null,
          styleB: retainedStyle,
          textDirectionB: TextDirection.ltr,
          textScalerB: TextScaler.noScaling,
          localeB: const Locale('ja', 'JP'),
        ),
        isFalse,
      );
      expect(
        debugBodyBaselineKeysEqual(
          styleA: retainedStyle,
          textDirectionA: TextDirection.ltr,
          textScalerA: TextScaler.noScaling,
          localeA: null,
          styleB: const TextStyle(fontSize: 28.0, height: 1.5),
          textDirectionB: TextDirection.ltr,
          textScalerB: TextScaler.noScaling,
          localeB: null,
        ),
        isFalse,
      );

      // System font notifications clear both the map and identity slot.
      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      final int beforeFontChange = debugBodyBaselineMeasureCount;
      await _notifySystemFontsChanged(tester);
      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, beforeFontChange + 1);

      // Pre-binding simulation: listener registration must run even on
      // identity-slot and map hits so post-binding font loads evict cached
      // entries.
      const TextStyle otherStyle = TextStyle(fontSize: 20.0, height: 1.5);
      measureBodyAlphabeticBaseline(
        style: otherStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      final int afterWarmOther = debugBodyBaselineMeasureCount;

      debugDetachBodyBaselineSystemFontsListener();
      measureBodyAlphabeticBaseline(
        style: otherStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, afterWarmOther);
      await _notifySystemFontsChanged(tester);
      measureBodyAlphabeticBaseline(
        style: otherStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, afterWarmOther + 1);

      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      measureBodyAlphabeticBaseline(
        style: otherStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      final int beforeMapHit = debugBodyBaselineMeasureCount;
      debugDetachBodyBaselineSystemFontsListener();
      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, beforeMapHit);
      await _notifySystemFontsChanged(tester);
      measureBodyAlphabeticBaseline(
        style: retainedStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        locale: null,
      );
      expect(debugBodyBaselineMeasureCount, beforeMapHit + 1);
    },
  );

  // Mutations:
  // A: call `lastVisibleIndex` or scan all blocks eagerly in
  //    `SliverMarkdownDocument.build` or `VisibleBlocks` constructor (runs
  //    5,000 gate checks on initial build and incremental edit).
  // B: omit the `firstStepDraws` gate on `ParagraphNode` in
  //    `canBeVisuallyEmptyBlock` (`debugVisuallyEmptyCheckCount > 0` on prose).
  // C: do not cache `lastVisibleIndex` on `VisibleBlocks` (every mounted row
  //    re-scans the trailing empty run, multiplying the 3 checks and 4 gates).
  testWidgets(
    'VisibleBlocks runs zero empty checks on prose, stays lazy on 5000-block slivers, and caches trailing empty runs',
    (WidgetTester tester) async {
      // (a) 30-section prose-and-list build and scroll in sliver and
      // non-scrolling hosts runs zero full empty checks.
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

      // (b) 5,000-paragraph prose document in a 600-px sliver, followed by a
      // 1-character incremental edit at offset 0: zero full empty checks and
      // at most (mounted rows + 1) gate calls per pump.
      final StringBuffer proseBuffer = StringBuffer();
      for (int i = 0; i < 5000; i++) {
        proseBuffer
          ..writeln('Paragraph $i with plain prose.')
          ..writeln();
      }
      final String proseSource = proseBuffer.toString();
      const MarkdownEngine engine = MarkdownEngine();
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      final MarkdownDocument proseDoc = engine.parse(proseSource);
      expect(proseDoc.blocks.length, 5000);

      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            key: const ValueKey<String>('sliver-prose-5000'),
            document: proseDoc,
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final int mountedInitial = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      expect(mountedInitial, greaterThan(5));
      expect(mountedInitial, lessThan(60));
      expect(debugVisuallyEmptyCheckCount, 0);
      expect(
        debugVisibleBlocksGateCount,
        lessThanOrEqualTo(mountedInitial + 1),
      );

      final MarkdownDocument editedProseDoc = incremental
          .parseIncremental(
            'X$proseSource',
            previousDocument: proseDoc,
            edit: const MarkdownTextEdit(
              startOffset: 0,
              oldEndOffset: 0,
              newEndOffset: 1,
            ),
          )
          .document;
      expect(editedProseDoc.blocks.length, 5000);

      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            key: const ValueKey<String>('sliver-prose-5000'),
            document: editedProseDoc,
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final int mountedAfterEdit = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      expect(debugVisuallyEmptyCheckCount, 0);
      expect(
        debugVisibleBlocksGateCount,
        lessThanOrEqualTo(mountedAfterEdit + 1),
      );

      // (c) Append three whitespace-only paragraphs (`&#32;`) and repeat both
      // pumps at scroll offset 0: each pump adds exactly 4 gate calls for the
      // trailing run (three empty blocks + the last visible block) beyond the
      // mounted top rows, the first runs exactly 3 full checks, and the pump
      // after the edit runs none, as the trailing blocks are unchanged.
      final String trailingSource = '$proseSource&#32;\n\n&#32;\n\n&#32;\n';
      final MarkdownDocument trailingDoc = engine.parse(trailingSource);
      expect(trailingDoc.blocks.length, 5003);
      expect(trailingDoc.blocks.last, isA<ParagraphNode>());

      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            key: const ValueKey<String>('sliver-trailing-5000'),
            document: trailingDoc,
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final int mountedTrailingInitial = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      expect(debugVisuallyEmptyCheckCount, 3);
      expect(debugVisibleBlocksGateCount, mountedTrailingInitial + 4);

      final MarkdownDocument editedTrailingDoc = incremental
          .parseIncremental(
            'X$trailingSource',
            previousDocument: trailingDoc,
            edit: const MarkdownTextEdit(
              startOffset: 0,
              oldEndOffset: 0,
              newEndOffset: 1,
            ),
          )
          .document;
      expect(editedTrailingDoc.blocks.length, 5003);

      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            key: const ValueKey<String>('sliver-trailing-5000'),
            document: editedTrailingDoc,
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final int mountedTrailingAfterEdit = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      // The edit leaves the trailing paragraphs' content unchanged, so their
      // kept answers stand and none is read again.
      expect(debugVisuallyEmptyCheckCount, 0);
      expect(debugVisibleBlocksGateCount, mountedTrailingAfterEdit + 4);

      // Constructing `VisibleBlocks` performs no eager scan over the block
      // list.
      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      final VisibleBlocks lazyReader = VisibleBlocks(
        trailingDoc.blocks,
        showFrontmatter: false,
        fallbackOptions: trailingDoc.options,
      );
      expect(debugVisibleBlocksGateCount, 0);
      expect(debugVisuallyEmptyCheckCount, 0);
      expect(lazyReader.isEmptyAt(0), isFalse);
      expect(debugVisibleBlocksGateCount, 1);
      expect(debugVisuallyEmptyCheckCount, 0);

      // With `trailingBlockSpacing: true`, mounted prose rows short-circuit
      // `takesGapAfter` without reading `lastVisibleIndex`, so the trailing
      // empty run stays uninspected.
      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: CustomScrollView(
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: trailingDoc,
                trailingBlockSpacing: true,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      final int mountedWithTrailingSpacing = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      expect(mountedWithTrailingSpacing, greaterThan(5));
      expect(mountedWithTrailingSpacing, lessThan(60));
      expect(debugVisuallyEmptyCheckCount, 0);
      expect(debugVisibleBlocksGateCount, mountedWithTrailingSpacing);

      // (d) Empty HTML blocks still suppress spacing cleanly.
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

      // (e) Under MarkdownOptions.github(), trailing empty anchor-only divs
      // each resolve to an AlignedBlockNode holding an anchor-only
      // ParagraphNode: mounted top prose rows still run zero eager trailing
      // scans with trailingBlockSpacing: true and constant bounded checks
      // (3 checks per trailing block: HtmlBlockNode, AlignedBlockNode,
      // ParagraphNode) with trailingBlockSpacing: false.
      const MarkdownOptions githubOptions = MarkdownOptions.github();
      final String trailingDivSource =
          '$proseSource<div><a id="a1"></a></div>\n\n'
          '<div><a id="a2"></a></div>\n\n'
          '<div><a id="a3"></a></div>\n';
      final MarkdownDocument trailingDivDoc = engine.parse(
        trailingDivSource,
        options: githubOptions,
      );
      expect(trailingDivDoc.blocks.length, 5003);
      final HtmlBlockNode lastDivHtml =
          trailingDivDoc.blocks.last as HtmlBlockNode;
      final AlignedBlockNode lastDivAligned =
          lastDivHtml.resolvedBlocks.single as AlignedBlockNode;
      expect(lastDivAligned.children.single, isA<ParagraphNode>());

      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: CustomScrollView(
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: trailingDivDoc,
                trailingBlockSpacing: true,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      final int mountedDivTrailingTrue = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      expect(mountedDivTrailingTrue, greaterThan(5));
      expect(mountedDivTrailingTrue, lessThan(60));
      expect(debugVisuallyEmptyCheckCount, 0);
      expect(debugVisibleBlocksGateCount, mountedDivTrailingTrue);

      debugVisuallyEmptyCheckCount = 0;
      debugVisibleBlocksGateCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            key: const ValueKey<String>('sliver-trailing-div-5000'),
            document: trailingDivDoc,
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final int mountedDivTrailingFalse = tester
          .widgetList(find.byType(MarkdownRowPadding, skipOffstage: false))
          .length;
      expect(mountedDivTrailingFalse, greaterThan(5));
      expect(mountedDivTrailingFalse, lessThan(60));
      expect(debugVisuallyEmptyCheckCount, 9);
      expect(debugVisibleBlocksGateCount, mountedDivTrailingFalse + 10);
    },
  );

  // Mutation: leave `DetailsBlockNode`, `FigureBlockNode`, or
  // `FootnoteDefinitionNode` returning `true` in
  // `_containerHasPotentialChildContainer`, remove
  // `nestedInsetCheckedShallow` / `_deepNestingExpando`, or attach `yieldSpec`
  // outside memo mode in `block_renderer.dart`.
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
          ': Single paragraph definition.\n\n'
          '<details open>\n'
          '<summary>Shallow summary</summary>\n\n'
          'Single paragraph details.\n\n'
          '</details>\n\n'
          '<figure>\n\n'
          'Single paragraph figure.\n\n'
          '<figcaption>Shallow caption</figcaption>\n\n'
          '</figure>\n\n'
          'Text with note[^1].\n\n'
          '[^1]: Single paragraph footnote.\n';

      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 2000.0),
          child: const MarkdownView(
            shallowMd,
            theme: lightTheme,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Single paragraph details.'), findsOneWidget);
      expect(find.text('Single paragraph figure.'), findsOneWidget);
      expect(
        find.textContaining('Single paragraph footnote.', findRichText: true),
        findsOneWidget,
      );
      expect(debugDeepNestingCheckCount, 0);
      expect(debugNestedInsetPrePassCount, 0);
      final List<RenderMarkdownFlowPadding> shallowFlowBoxes = tester
          .renderObjectList<RenderMarkdownFlowPadding>(
            find.byType(MarkdownFlowPadding),
          )
          .toList();
      expect(shallowFlowBoxes, isNotEmpty);
      for (final RenderMarkdownFlowPadding box in shallowFlowBoxes) {
        expect(box.yieldSpec, isNull);
      }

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
      for (final RenderMarkdownFlowPadding box
          in tester.renderObjectList<RenderMarkdownFlowPadding>(
            find.byType(MarkdownFlowPadding),
          )) {
        expect(box.yieldSpec, isNull);
      }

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

      // Depth-2 blockquote preserves the single-paragraph fast path and
      // attaches no yieldSpec.
      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '> > Depth 2 quote\n',
            theme: lightTheme,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 1);
      expect(debugNestedInsetPrePassCount, 0);
      expect(find.byType(MarkdownHorizontalOverflowBox), findsNothing);
      for (final RenderMarkdownFlowPadding box
          in tester.renderObjectList<RenderMarkdownFlowPadding>(
            find.byType(MarkdownFlowPadding),
          )) {
        expect(box.yieldSpec, isNull);
      }
      expect(
        tester
            .widgetList<MarkdownParagraphLeaf>(
              find.byType(MarkdownParagraphLeaf),
            )
            .where((MarkdownParagraphLeaf l) => l.chrome.startBorderWidth > 0.0)
            .length,
        1,
      );

      // Virtualized lists (>= 16 items) route through
      // `buildMarkdownListItemRow`: flat items skip `_checkDeepNesting` via
      // `_listHasPotentialContainer(item.children)` and depth-2 items mark
      // their subtree shallow via `withShallowNestedSubtree()`.
      final String flatVirtualMd = List<String>.generate(
        18,
        (int i) => '- Flat virtual item ${i + 1}',
      ).join('\n');
      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(child: MarkdownView(flatVirtualMd, theme: lightTheme)),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 0);
      expect(debugNestedInsetPrePassCount, 0);

      final String tailVirtualMd = List<String>.generate(
        17,
        (int i) => '- Flat virtual item ${i + 2}',
      ).join('\n');
      final String depth2VirtualMd =
          '- > <!-- shallow -->\n'
          '  >\n'
          '  > Quoted body in virtualized item 1\n'
          '$tailVirtualMd\n';
      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(child: MarkdownView(depth2VirtualMd, theme: lightTheme)),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 1);
      expect(debugNestedInsetPrePassCount, 0);
    },
  );

  // Mutations:
  // (a) drop `&& cached.options == fallbackOptions` in `_checkDeepNesting`
  //     (`block_renderer.dart:1640`);
  // (b) drop `_lastVisibleOptions == widget.document.options` in
  //     `_resolvedLastVisibleBlockIndex` (`sliver_markdown_document.dart:923`).
  testWidgets(
    'shared manual-AST HtmlBlockNode updates deep-nesting and last-visible-block caches when MarkdownOptions change',
    (WidgetTester tester) async {
      const MarkdownOptions zeroHtmlOpts = MarkdownOptions(
        budgets: MarkdownBudgets(maxHtmlBlocks: 0),
      );
      const MarkdownOptions defaultOpts = MarkdownOptions();

      final HtmlBlockNode deepHtml = HtmlBlockNode(
        blockId: 'html-deep',
        literal: '<blockquote><p>Inner</p></blockquote>',
      );
      final BlockQuoteNode outerQuote = BlockQuoteNode(
        blockId: 'bq-outer',
        children: <MarkdownBlockNode>[
          BlockQuoteNode(
            blockId: 'bq-inner',
            children: <MarkdownBlockNode>[deepHtml],
          ),
        ],
      );
      final List<MarkdownBlockNode> deepBlocks = <MarkdownBlockNode>[
        outerQuote,
      ];

      debugDeepNestingCheckCount = 0;
      debugNestedInsetPrePassCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            document: MarkdownDocument(
              source: '',
              options: zeroHtmlOpts,
              blocks: deepBlocks,
            ),
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 1);
      expect(debugNestedInsetPrePassCount, 0);
      expect(find.byType(MarkdownHorizontalOverflowBox), findsNothing);

      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            document: MarkdownDocument(
              source: '',
              options: defaultOpts,
              blocks: deepBlocks,
            ),
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(debugDeepNestingCheckCount, 2);
      expect(debugNestedInsetPrePassCount, 1);
      expect(find.byType(MarkdownHorizontalOverflowBox), findsWidgets);

      final List<MarkdownBlockNode> sharedVisBlocks = <MarkdownBlockNode>[
        ParagraphNode(
          blockId: 'p-alpha',
          children: <MarkdownInlineNode>[const TextNode('Alpha')],
        ),
        HtmlBlockNode(blockId: 'html-hr', literal: '<hr>'),
      ];

      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            document: MarkdownDocument(
              source: '',
              options: zeroHtmlOpts,
              blocks: sharedVisBlocks,
            ),
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(SliverMarkdownDocument),
          matching: find.byType(ColoredBox),
        ),
        findsNothing,
      );

      await tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView.document(
            document: MarkdownDocument(
              source: '',
              options: defaultOpts,
              blocks: sharedVisBlocks,
            ),
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      final Finder ruleFinder = find.descendant(
        of: find.byType(SliverMarkdownDocument),
        matching: find.byType(ColoredBox),
      );
      expect(ruleFinder, findsOneWidget);
      final Rect rectAlpha = tester.getRect(find.text('Alpha'));
      final Rect rectRule = tester.getRect(ruleFinder);
      expect(
        rectRule.top - rectAlpha.bottom,
        closeTo(
          lightTheme.blockSpacing +
              lightTheme.blockMetrics.thematicBreakVerticalPadding,
          0.5,
        ),
      );
    },
  );

  // Mutation: gate `MarkdownSuppressBaseline(child: iconBadge)` in
  // `_buildAlert` on `effectiveContext.listDepth > 0` (as on 87b0c08) or omit
  // `MarkdownSuppressBaseline`, shifting top-level alert baselines onto the
  // decorative badge glyph instead of `Text(node.title)`.
  testWidgets(
    'top-level and list-nested alerts suppress icon badge baseline and align to title text',
    (WidgetTester tester) async {
      final MarkdownThemeData largeTheme = lightTheme.copyWith(fontSize: 28.0);
      await tester.pumpWidget(
        _wrapViewport(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              SizedBox(
                width: 400.0,
                child: MarkdownView(
                  '> [!NOTE]\n> Top-level callout.\n',
                  scrollable: false,
                  padding: EdgeInsets.zero,
                  theme: largeTheme,
                ),
              ),
              const Text('Ref', style: TextStyle(fontSize: 20.0)),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownSuppressBaseline), findsOneWidget);

      final double titleBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.text('Note')),
      );
      final double alertViewBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.byType(MarkdownView)),
      );
      final double refBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.text('Ref')),
      );
      expect(alertViewBase, closeTo(titleBase, 0.1));
      expect(refBase, closeTo(titleBase, 0.1));

      // Also verify under TextScaler.linear(2.0), where alertIconBadgeSize
      // stays fixed while title text scales.
      await tester.pumpWidget(
        _wrapViewport(
          child: Builder(
            builder: (BuildContext context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2.0)),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  SizedBox(
                    width: 400.0,
                    child: MarkdownView(
                      '> [!NOTE]\n> Scaled top-level callout.\n',
                      scrollable: false,
                      padding: EdgeInsets.zero,
                      theme: lightTheme,
                    ),
                  ),
                  Text('Ref', style: TextStyle(fontSize: 16.0)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownSuppressBaseline), findsOneWidget);

      final double scaledTitleBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.text('Note')),
      );
      final double scaledAlertBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.byType(MarkdownView)),
      );
      final double scaledRefBase = _globalAlphabeticBaseline(
        tester.renderObject<RenderBox>(find.text('Ref')),
      );
      expect(scaledAlertBase, closeTo(scaledTitleBase, 0.1));
      expect(scaledRefBase, closeTo(scaledTitleBase, 0.1));

      // List-nested alerts continue to align the list marker to `Text(title)`.
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- > [!NOTE]\n  > Alert inside list item.\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(MarkdownSuppressBaseline), findsOneWidget);
      final RenderMarkdownItemRow listAlertRow = tester
          .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
      expect(
        (_globalAlphabeticBaseline(listAlertRow.firstChild!) -
                _globalAlphabeticBaseline(
                  tester.renderObject<RenderBox>(find.text('Note')),
                ))
            .abs(),
        lessThanOrEqualTo(1.0),
      );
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

      // Nested equal-baseline list keeps zero map fallbacks (kills omitting
      // `_alignedBaseline = markerBaseline` in the equal-baseline fast return
      // at `row_repaint.dart:522`).
      RenderMarkdownItemRow.debugBaselineMapFallbackCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '- - Nested bullet\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(RenderMarkdownItemRow.debugBaselineMapFallbackCount, 0);

      // `<details><summary>` plain summary aligns via
      // `RenderMarkdownBaselineLeaderRow` with zero map fallbacks on `content`
      // (`row_repaint.dart:389`).
      RenderMarkdownItemRow.debugBaselineMapFallbackCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            '<details><summary>Plain</summary>\n\nBody\n</details>\n',
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(RenderMarkdownItemRow.debugBaselineMapFallbackCount, 0);

      // `RenderMarkdownParagraph.computeDistanceToActualBaseline` honors
      // `TextBaseline.ideographic` separately from `TextBaseline.alphabetic`
      // (kills removing `if (baseline == TextBaseline.alphabetic)` at
      // `fast_text.dart:4508`).
      await tester.pumpWidget(
        _wrapViewport(
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: 200.0,
                child: Baseline(
                  baseline: 60.0,
                  baselineType: TextBaseline.alphabetic,
                  child: MarkdownView(
                    'Baseline probe',
                    scrollable: false,
                    padding: EdgeInsets.zero,
                    theme: lightTheme,
                  ),
                ),
              ),
              SizedBox(
                width: 200.0,
                child: Baseline(
                  baseline: 60.0,
                  baselineType: TextBaseline.ideographic,
                  child: MarkdownView(
                    'Baseline probe',
                    scrollable: false,
                    padding: EdgeInsets.zero,
                    theme: lightTheme,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      final Finder leaves = find.byType(MarkdownParagraphLeaf);
      expect(leaves, findsNWidgets(2));
      final double alphabeticBaseline =
          60.0 - tester.getTopLeft(leaves.first).dy;
      final double ideographicBaseline =
          60.0 - tester.getTopLeft(leaves.last).dy;
      expect(ideographicBaseline, greaterThan(alphabeticBaseline + 1.0));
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
      final MarkdownBuilderDelegates linkDelegates = MarkdownBuilderDelegates(
        onTapLink: (String _, String? _) {},
      );

      RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 600.0),
          child: MarkdownView(
            fittingMd,
            delegates: linkDelegates,
            theme: lightTheme,
          ),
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
          '| Col1 | Col2 | Col3 | Col4 |\n'
          '| --- | --- | --- | --- |\n'
          '| WideA | WideB | WideC | WideD |\n';

      RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(240.0, 600.0),
          child: MarkdownView(
            wideMd,
            delegates: linkDelegates,
            theme: lightTheme,
          ),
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

      // Pushing handle links onto the sibling rich paragraph activates the
      // ancestor walk while another box overflows; clearing them via
      // `pushHandleLayers(null, null)` resets `_hasActiveHandleLayers` so
      // subsequent repaints skip walks (kills omitting reset at
      // `fast_text.dart:2744`).
      // The sibling paragraph holds a live text link, so it is drawn rich
      // with its text-run controls; its selection container is the nearest
      // one around its text.
      final Finder richContainerFinder = find
          .ancestor(
            of: find.byWidgetPredicate(
              (Widget w) =>
                  w is RichText && w.text.toPlainText().contains('Sibling'),
            ),
            matching: find.byType(SelectionContainer),
          )
          .first;
      expect(richContainerFinder, findsOneWidget);
      final SelectionContainer richContainer = tester
          .widget<SelectionContainer>(richContainerFinder);
      final SelectionContainerDelegate richDelegate = richContainer.delegate!;
      final Finder richTextFinder = find.descendant(
        of: richContainerFinder,
        matching: find.byWidgetPredicate((Widget w) => w is RichText),
      );
      expect(richTextFinder, findsOneWidget);
      final RenderParagraph richParagraph = tester
          .renderObject<RenderParagraph>(richTextFinder);
      richDelegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
      final LayerLink startLink = LayerLink();
      final LayerLink endLink = LayerLink();
      richDelegate.pushHandleLayers(startLink, endLink);
      richParagraph.markNeedsPaint();
      await tester.pump();
      expect(
        RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount,
        greaterThan(0),
      );

      richDelegate.pushHandleLayers(null, null);
      richDelegate.dispatchSelectionEvent(const ClearSelectionEvent());
      await tester.pump();
      RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount = 0;
      richParagraph.markNeedsPaint();
      await tester.pump();
      expect(RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount, 0);

      // Resizing the attached overflowing box wider until it fits clears the
      // clip handle and decrements `_activeOverflowingBoxCount` back to 0
      // (kills omitting `_clipLayer = null` at `fast_text.dart:6501` and
      // omitting `_syncOverflowingCount()` on `true -> false` while attached
      // at `fast_text.dart:6468`/`6509-6511`).
      RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount = 0;
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 600.0),
          child: MarkdownView(
            wideMd,
            delegates: linkDelegates,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(wideBox.attached, isTrue);
      expect(wideBox.debugIsOverflowing, isFalse);
      expect(wideBox.debugHasClipLayer, isFalse);
      expect(wideBox.debugHasClipLayerHandle, isFalse);
      expect(RenderHorizontalOverflowBox.debugActiveOverflowingBoxCount, 0);
      expect(RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount, 0);

      richDelegate.dispatchSelectionEvent(const SelectAllSelectionEvent());
      richDelegate.pushHandleLayers(startLink, endLink);
      richParagraph.markNeedsPaint();
      await tester.pump();
      expect(RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount, 0);
      richDelegate.pushHandleLayers(null, null);
      richDelegate.dispatchSelectionEvent(const ClearSelectionEvent());
      await tester.pump();

      // Narrow again so unmounting also decrements active overflowing count.
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(240.0, 600.0),
          child: MarkdownView(
            wideMd,
            delegates: linkDelegates,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(RenderHorizontalOverflowBox.debugActiveOverflowingBoxCount, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(RenderHorizontalOverflowBox.debugActiveOverflowingBoxCount, 0);
    },
  );

  // Mutations:
  // (a) eagerly allocate `LayerHandle<LeaderLayer>()` in
  //     `_MarkdownTextSelectable` (`fast_text.dart:4661-4662`);
  // (b) drop the `hasHandleLayers || hasRetainedHandleLayers` guard in
  //     `RenderMarkdownParagraph.paint` (`fast_text.dart:4639-4642`) or drop
  //     `|| selectable.hasRetainedHandleLayers`.
  testWidgets(
    'RenderMarkdownParagraph allocates handle LayerHandles lazily and skips pushLeaderLayers while idle',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrapViewport(
          child: const MarkdownView(
            'Plain selectable paragraph.\n',
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();

      final RenderMarkdownParagraph leaf = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          );
      expect(leaf.debugHasHandleLayerHandles, isFalse);
      expect(leaf.debugHasStartHandleLayer, isFalse);
      expect(leaf.debugHasEndHandleLayer, isFalse);
      expect(leaf.debugPushLeaderLayersCallCount, 0);

      leaf.markNeedsPaint();
      await tester.pump();
      expect(leaf.debugPushLeaderLayersCallCount, 0);

      final Selectable selectable = leaf.debugSelectable!;
      selectable.dispatchSelectionEvent(const SelectAllSelectionEvent());
      final LayerLink startLink = LayerLink();
      final LayerLink endLink = LayerLink();
      selectable.pushHandleLayers(startLink, endLink);
      await tester.pump();
      expect(leaf.debugHasHandleLayerHandles, isTrue);
      expect(leaf.debugHasStartHandleLayer, isTrue);
      expect(leaf.debugHasEndHandleLayer, isTrue);
      expect(leaf.debugPushLeaderLayersCallCount, greaterThan(0));

      // Clearing selection while handle links remain non-null relies on
      // `hasRetainedHandleLayers` in `paint()` to tear down both handles.
      selectable.dispatchSelectionEvent(const ClearSelectionEvent());
      leaf.markNeedsPaint();
      await tester.pump();
      expect(leaf.debugHasHandleLayerHandles, isFalse);
      expect(leaf.debugHasStartHandleLayer, isFalse);
      expect(leaf.debugHasEndHandleLayer, isFalse);

      selectable.pushHandleLayers(null, null);
      await tester.pump();
      final int callsAfterClear = leaf.debugPushLeaderLayersCallCount;
      leaf.markNeedsPaint();
      await tester.pump();
      expect(leaf.debugPushLeaderLayersCallCount, callsAfterClear);

      selectable.dispatchSelectionEvent(const SelectAllSelectionEvent());
      selectable.pushHandleLayers(startLink, endLink);
      await tester.pump();
      expect(leaf.debugHasHandleLayerHandles, isTrue);
      selectable.pushHandleLayers(null, null);
      expect(leaf.debugHasHandleLayerHandles, isFalse);
      selectable.dispatchSelectionEvent(const ClearSelectionEvent());
      await tester.pump();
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

  // Mutations:
  // (a) delete `_overflowingEntryCount = 0` (`streaming_canvas.dart:1432`) or
  //     `_overflowingEntryCount--` (`streaming_canvas.dart:1840`, `1910`);
  // (b) drop stale region/state/hover checks from
  //     `_hasAnyHorizontalOverflowWork` (`streaming_canvas.dart:2186-2189`);
  // (c) drop `prefixHasHorizontalOverflow` across list graduation and shrunk
  //     prefix reuse (`streaming_canvas.dart:4786`, `4790-4792`, `4805-4807`,
  //     `5061`).
  testWidgets(
    'streaming canvas preserves graduated list-prefix overflow and cleans up overflow state when content fits',
    (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);

      final String wideLine = 'final String wide = "${'x' * 16}";';
      final String item1 = '- Item 1\n\n  ```dart\n  $wideLine\n  ```\n';
      stream.append('$item1\n- Plain item 2\n');

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320.0, 600.0),
          child: MarkdownView.streaming(controller: stream, theme: lightTheme),
        ),
      );
      await tester.pump();

      final RenderMarkdownStreamingCanvas canvasBox = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );

      // Stream two more plain items before any pointer event or region query
      // so item 1 graduates into `prefixItems` and is preserved across a
      // second graduation.
      stream.append('\n- Plain item 3\n');
      await tester.pump();
      stream.append('\n- Plain item 4\n');
      await tester.pump();

      final List<
        ({
          String blockId,
          Rect blockRect,
          Rect scrollbarRect,
          double maxScrollOffset,
          double scrollOffset,
        })
      >
      regions = canvasBox.debugHorizontalScrollRegions;
      expect(regions, hasLength(1));
      expect(regions.first.scrollbarRect.isEmpty, isFalse);

      // Hover the scrollbar without scrolling so `_hScrollRegions` and
      // `_hoveredScrollbarBlockId` are populated while `_hScrollStates` is
      // still empty.
      final TestPointer mouse = TestPointer(1, PointerDeviceKind.mouse);
      final Offset scrollbarCenter = canvasBox.localToGlobal(
        regions.first.scrollbarRect.center,
      );
      await tester.sendEventToBinding(mouse.hover(scrollbarCenter));
      await tester.pump();
      expect(canvasBox.cursor, SystemMouseCursors.basic);
      expect(canvasBox.debugHorizontalScrollStateCount, 0);

      Offset canvasCenter() =>
          tester.getCenter(find.byType(MarkdownStreamingCanvasLeaf));

      // Widen until everything fits: one scan clears regions and cursor, and
      // subsequent fitting appends + hovers trigger 0 scans.
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 600.0),
          child: MarkdownView.streaming(controller: stream, theme: lightTheme),
        ),
      );
      await tester.pump();
      final int scansBeforeCleanup =
          canvasBox.debugHorizontalScrollRegionScanCount;
      await tester.sendEventToBinding(mouse.hover(canvasCenter()));
      await tester.pump();
      expect(
        canvasBox.debugHorizontalScrollRegionScanCount,
        scansBeforeCleanup + 1,
      );
      expect(canvasBox.cursor, SystemMouseCursors.text);
      expect(canvasBox.debugHorizontalScrollRegions, isEmpty);
      expect(
        canvasBox.debugHorizontalScrollRegionScanCount,
        scansBeforeCleanup + 1,
      );

      stream.append('\n- Fitting item 5\n');
      await tester.pump();
      await tester.sendEventToBinding(mouse.hover(canvasCenter()));
      await tester.pump();
      expect(
        canvasBox.debugHorizontalScrollRegionScanCount,
        scansBeforeCleanup + 1,
      );

      // Narrow again, scroll horizontally so `_hScrollStates` is non-empty,
      // then widen and verify states clear and future hovers trigger 0 scans.
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320.0, 600.0),
          child: MarkdownView.streaming(controller: stream, theme: lightTheme),
        ),
      );
      await tester.pump();
      final List<
        ({
          String blockId,
          Rect blockRect,
          Rect scrollbarRect,
          double maxScrollOffset,
          double scrollOffset,
        })
      >
      narrowRegions = canvasBox.debugHorizontalScrollRegions;
      expect(narrowRegions, hasLength(1));
      final Offset codeCenter = canvasBox.localToGlobal(
        narrowRegions.first.blockRect.center,
      );
      await tester.sendEventToBinding(mouse.hover(codeCenter));
      await tester.sendEventToBinding(mouse.scroll(const Offset(40.0, 0.0)));
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollStateCount, 1);
      expect(
        canvasBox.debugHorizontalScrollOffsetOf(narrowRegions.first.blockId),
        greaterThan(0.0),
      );

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(800.0, 600.0),
          child: MarkdownView.streaming(controller: stream, theme: lightTheme),
        ),
      );
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollStateCount, 0);
      expect(canvasBox.debugHorizontalScrollRegions, isEmpty);
      final int scansAfterStateClear =
          canvasBox.debugHorizontalScrollRegionScanCount;
      stream.append('\n- Fitting item 6\n');
      await tester.pump();
      await tester.sendEventToBinding(mouse.hover(canvasCenter()));
      await tester.pump();
      expect(
        canvasBox.debugHorizontalScrollRegionScanCount,
        scansAfterStateClear,
      );

      // Keep constant narrow width (`configInvalid == false`) and >= 2 blocks
      // so the canvas stays mounted while exercising both trailing entry
      // truncation (`streaming_canvas.dart:1910`) and in-place slot
      // replacement (`streaming_canvas.dart:1840`).
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320.0, 600.0),
          child: MarkdownView.streaming(controller: stream, theme: lightTheme),
        ),
      );
      await tester.pump();

      stream.replaceText(
        'Lead paragraph.\n\nSecond paragraph.\n\n```dart\n$wideLine\n```\n',
      );
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollRegions, hasLength(1));

      stream.replaceText('Lead paragraph.\n\nSecond paragraph.\n');
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollRegions, isEmpty);
      final int scansAfterTruncate =
          canvasBox.debugHorizontalScrollRegionScanCount;
      stream.append(' more');
      await tester.pump();
      await tester.sendEventToBinding(mouse.hover(canvasCenter()));
      await tester.pump();
      expect(
        canvasBox.debugHorizontalScrollRegionScanCount,
        scansAfterTruncate,
      );

      stream.replaceText('```dart\n$wideLine\n```\n\nTail paragraph.\n');
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollRegions, hasLength(1));

      stream.replaceText('Short replacement.\n\nTail paragraph.\n');
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollRegions, isEmpty);
      final int scansAfterReplace =
          canvasBox.debugHorizontalScrollRegionScanCount;
      stream.append(' more');
      await tester.pump();
      await tester.sendEventToBinding(mouse.hover(canvasCenter()));
      await tester.pump();
      expect(canvasBox.debugHorizontalScrollRegionScanCount, scansAfterReplace);

      // Exercise the shrunk-prefix branch (`shared < previousLayout.prefixCount`
      // at `streaming_canvas.dart:4805-4807`) by driving
      // `MarkdownStreamingCanvasLeaf` with shared `ListItemNode` instances.
      final ListItemNode sharedOverflowItem = ListItemNode(
        blockId: 'li-1',
        children: <MarkdownBlockNode>[
          CodeBlockNode(
            blockId: 'code-1',
            literal: '$wideLine\n',
            language: 'dart',
            isFenced: true,
          ),
        ],
      );
      final ListItemNode plainItem2 = ListItemNode(
        blockId: 'li-2',
        children: <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'p-2',
            children: <MarkdownInlineNode>[const TextNode('Plain 2')],
          ),
        ],
      );
      final ListItemNode plainItem3 = ListItemNode(
        blockId: 'li-3',
        children: <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'p-3',
            children: <MarkdownInlineNode>[const TextNode('Plain 3')],
          ),
        ],
      );
      final ListItemNode editedItem2 = ListItemNode(
        blockId: 'li-2',
        children: <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'p-2b',
            children: <MarkdownInlineNode>[const TextNode('Edited 2')],
          ),
        ],
      );

      MarkdownStreamingCanvasPayload makeListPayload(
        int revision,
        List<ListItemNode> items,
      ) => MarkdownStreamingCanvasPayload(
        document: MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            ListNode(blockId: 'list-1', ordered: false, items: items),
          ],
        ),
        themeOverride: lightTheme,
        padding: EdgeInsets.zero,
        showFrontmatter: false,
        revision: revision,
      );

      final ValueNotifier<MarkdownStreamingCanvasPayload> payloadNotifier =
          ValueNotifier<MarkdownStreamingCanvasPayload>(
            makeListPayload(1, <ListItemNode>[sharedOverflowItem]),
          );
      addTearDown(payloadNotifier.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320.0, 600.0),
          child: Builder(
            builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
              listenable: payloadNotifier,
              ambientTheme: lightTheme,
              environment: MarkdownRenderEnvironment.resolve(context),
            ),
          ),
        ),
      );
      await tester.pump();

      payloadNotifier.value = makeListPayload(2, <ListItemNode>[
        sharedOverflowItem,
        plainItem2,
      ]);
      await tester.pump();
      payloadNotifier.value = makeListPayload(3, <ListItemNode>[
        sharedOverflowItem,
        plainItem2,
        plainItem3,
      ]);
      await tester.pump();
      payloadNotifier.value = makeListPayload(4, <ListItemNode>[
        sharedOverflowItem,
        editedItem2,
      ]);
      await tester.pump();

      final RenderMarkdownStreamingCanvas directCanvas = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      expect(directCanvas.debugHorizontalScrollRegions, hasLength(1));
    },
  );
  // A table measures every cell's min-content and max-content widths; a fast
  // leaf answers both from one layout at no width limit and keeps them
  // through relayouts that clear its render object's intrinsic cache.
  // Mutation: no memo, each intrinsic width query laying the text out at no
  // width limit -> two such layouts per leaf on the first layout, and more on
  // each relayout.
  testWidgets(
    'a table lays each fast leaf out once at no width limit for its intrinsic widths',
    (WidgetTester tester) async {
      const String table =
          '| Parameter | Default | Scope | Description |\n'
          '| :--- | :---: | :--- | :--- |\n'
          '| `gfmTables` | `true` | Block | Enables pipe table alignment and '
          'cell escaping in chapter 1 |\n'
          '| `gfmAutolinks` | `true` | Inline | Expands bare `https://` and '
          '`www.` links with trailing-punctuation trim |\n'
          '| `sanitizeUrls` | `true` | Export | Applies `MarkdownUrlPolicy` '
          'before emitting `href` or `src` attributes |\n';

      Future<void> pumpAt(double width) => tester.pumpWidget(
        _wrapViewport(
          size: Size(width, 600.0),
          child: const MarkdownView(table),
        ),
      );

      List<RenderMarkdownParagraph> leaves() => tester
          .renderObjectList<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf, skipOffstage: false),
          )
          .toList();

      await pumpAt(800.0);
      final List<RenderMarkdownParagraph> first = leaves();
      // The header and the three rows, four cells each.
      expect(first, hasLength(16));
      // The memo's min-content width is the longest word with the cell's
      // padding, below the unwrapped max-content width. The padding is read
      // from a single-word body cell. Mutation: the min reads the memo's max.
      final RenderMarkdownParagraph description = first.singleWhere(
        (RenderMarkdownParagraph leaf) => leaf.leafText.startsWith('Enables'),
      );
      final RenderMarkdownParagraph scope = first.singleWhere(
        (RenderMarkdownParagraph leaf) => leaf.leafText == 'Block',
      );
      double measured(InlineSpan span) {
        final TextPainter painter = TextPainter(
          text: span,
          textDirection: TextDirection.ltr,
        )..layout();
        final double width = painter.width;
        painter.dispose();
        return width;
      }

      final double padding =
          scope.getMaxIntrinsicWidth(double.infinity) -
          measured(scope.paintedText);
      final TextStyle? descriptionStyle =
          (description.paintedText as TextSpan).style;
      final double longestWord = <String>['alignment', 'escaping']
          .map(
            (String word) =>
                measured(TextSpan(text: word, style: descriptionStyle)),
          )
          .reduce(math.max);
      expect(
        description.getMinIntrinsicWidth(double.infinity),
        closeTo(longestWord + padding, 0.01),
      );
      expect(
        description.getMinIntrinsicWidth(double.infinity),
        lessThan(description.getMaxIntrinsicWidth(double.infinity)),
      );
      expect(
        first.map(
          (RenderMarkdownParagraph leaf) =>
              leaf.debugUnboundedIntrinsicLayoutCount,
        ),
        everyElement(1),
      );

      for (final double width in <double>[700.0, 900.0]) {
        // A relayout that clears each leaf's intrinsic cache, as any
        // relayout of the leaf itself does, makes the table measure every
        // cell again.
        for (final RenderMarkdownParagraph leaf in leaves()) {
          leaf.markNeedsLayout();
        }
        await pumpAt(width);
        final List<RenderMarkdownParagraph> relaid = leaves();
        expect(relaid, hasLength(16));
        for (int i = 0; i < relaid.length; i++) {
          expect(relaid[i], same(first[i]), reason: 'leaf $i at $width');
          expect(
            relaid[i].debugUnboundedIntrinsicLayoutCount,
            1,
            reason: 'leaf $i at $width',
          );
        }
      }
    },
  );

  group('a fast leaf measures its intrinsic widths again', () {
    Widget leafIn(
      Key key,
      InlineSpan text, {
      FastTextChrome chrome = FastTextChrome.none,
      bool codeTabStops = false,
      TextScaler textScaler = TextScaler.noScaling,
    }) => Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: IntrinsicWidth(
          child: MarkdownParagraphLeaf(
            key: key,
            text: text,
            plainText: text.toPlainText(),
            textAlign: TextAlign.start,
            textDirection: TextDirection.ltr,
            textScaler: textScaler,
            chrome: chrome,
            codeTabStops: codeTabStops,
          ),
        ),
      ),
    );

    RenderMarkdownParagraph leafOf(WidgetTester tester, Key key) =>
        tester.renderObject<RenderMarkdownParagraph>(find.byKey(key));

    // Each case pumps one leaf, rebuilds it with one change to its text
    // layout, and checks that the same render object answers both intrinsic
    // widths and lays out as a leaf built with that change from the start,
    // after one more layout at no width limit. Mutations: the layout change
    // leaves the memo in place (drop `_intrinsicWidths = null` from the one
    // place a text layout change lands, or skip that place from
    // `updateContent`'s layout branch or the `codeTabStops` setter) -> the
    // leaf answers the widths of its old text layout.
    const TextSpan short = TextSpan(
      text: 'tab\tstop',
      style: TextStyle(fontSize: 10),
    );
    final Map<String, (Widget Function(Key), Widget Function(Key))> cases =
        <String, (Widget Function(Key), Widget Function(Key))>{
          'longer text': (
            (Key k) => leafIn(k, short),
            (Key k) => leafIn(
              k,
              const TextSpan(
                text: 'a longer line of text in the same leaf',
                style: TextStyle(fontSize: 10),
              ),
            ),
          ),
          'a larger text scaler': (
            (Key k) => leafIn(k, short),
            (Key k) =>
                leafIn(k, short, textScaler: const TextScaler.linear(2.0)),
          ),
          'wider content padding': (
            (Key k) => leafIn(
              k,
              short,
              chrome: const FastTextChrome(contentPadding: EdgeInsets.all(2)),
            ),
            (Key k) => leafIn(
              k,
              short,
              chrome: const FastTextChrome(
                contentPadding: EdgeInsets.symmetric(horizontal: 24),
              ),
            ),
          ),
          'a min width': (
            (Key k) => leafIn(k, short),
            (Key k) =>
                leafIn(k, short, chrome: const FastTextChrome(minWidth: 300)),
          ),
          'a max width': (
            (Key k) => leafIn(k, short),
            (Key k) =>
                leafIn(k, short, chrome: const FastTextChrome(maxWidth: 40)),
          ),
          'code tab stops': (
            (Key k) => leafIn(k, short),
            (Key k) => leafIn(k, short, codeTabStops: true),
          ),
        };
    for (final MapEntry<String, (Widget Function(Key), Widget Function(Key))>
        entry
        in cases.entries) {
      testWidgets('after ${entry.key}', (WidgetTester tester) async {
        const Key reused = ValueKey<String>('reused');
        const Key fresh = ValueKey<String>('fresh');
        final (Widget Function(Key) before, Widget Function(Key) after) =
            entry.value;

        await tester.pumpWidget(before(reused));
        final RenderMarkdownParagraph leaf = leafOf(tester, reused);
        expect(leaf.debugUnboundedIntrinsicLayoutCount, 1);
        final double oldMax = leaf.getMaxIntrinsicWidth(double.infinity);

        await tester.pumpWidget(after(reused));
        expect(leafOf(tester, reused), same(leaf));
        expect(leaf.debugUnboundedIntrinsicLayoutCount, 2);
        final double min = leaf.getMinIntrinsicWidth(double.infinity);
        final double max = leaf.getMaxIntrinsicWidth(double.infinity);
        final Size size = leaf.size;

        await tester.pumpWidget(after(fresh));
        final RenderMarkdownParagraph expected = leafOf(tester, fresh);
        expect(expected, isNot(same(leaf)));
        expect(max, expected.getMaxIntrinsicWidth(double.infinity));
        expect(min, expected.getMinIntrinsicWidth(double.infinity));
        expect(size, expected.size);
        if (entry.key != 'code tab stops') {
          expect(max, isNot(oldMax), reason: 'the change moves the width');
        }
      });
    }

    // A table reuses a cell's leaf when the cell's text changes, and sizes
    // the column from the leaf's intrinsic widths. Mutation: drop
    // `_intrinsicWidths = null` from the one place a text layout change
    // lands -> the column keeps the width of the old text and the new text
    // wraps in it.
    testWidgets('in a table cell whose text grows', (
      WidgetTester tester,
    ) async {
      Future<void> pumpCell(String cell) => tester.pumpWidget(
        _wrapViewport(
          child: MarkdownView('| a | b |\n| - | - |\n| $cell | y |\n'),
        ),
      );
      RenderMarkdownParagraph cellLeaf(String text) => tester
          .renderObjectList<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf, skipOffstage: false),
          )
          .singleWhere((RenderMarkdownParagraph leaf) => leaf.leafText == text);

      await pumpCell('x');
      final RenderMarkdownParagraph leaf = cellLeaf('x');
      final Size shortSize = leaf.size;
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 1);

      final String long = 'x' * 24;
      await pumpCell(long);
      expect(cellLeaf(long), same(leaf));
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 2);
      final double max = leaf.getMaxIntrinsicWidth(double.infinity);
      expect(leaf.size.width, greaterThan(shortSize.width * 4));
      expect(leaf.size.width, greaterThanOrEqualTo(max - 0.01));
      expect(leaf.size.height, shortSize.height, reason: 'one line');
    });

    // Mutation: drop `_intrinsicWidths = null` from the one place a text
    // layout change lands -> the system fonts change keeps the memo, and the
    // leaf lays nothing out at no width limit again.
    testWidgets('after a system fonts change', (WidgetTester tester) async {
      const Key key = ValueKey<String>('leaf');
      await tester.pumpWidget(leafIn(key, short));
      final RenderMarkdownParagraph leaf = leafOf(tester, key);
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 1);
      await _notifySystemFontsChanged(tester);
      await tester.pump();
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 2);
    });

    // Mutation: as above -> the span swap keeps the memo.
    testWidgets('after a find highlight swaps its span', (
      WidgetTester tester,
    ) async {
      const Key key = ValueKey<String>('leaf');
      await tester.pumpWidget(leafIn(key, short));
      final RenderMarkdownParagraph leaf = leafOf(tester, key);
      leaf.setHighlightRanges(
        <(int, int)>[(0, 3)],
        0,
        const MarkdownFindPaint(
          match: Color(0xFFFFFF00),
          current: Color(0xFFFF8800),
          surface: Color(0xFFFFFFFF),
        ),
      );
      await tester.pump();
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 2);
      leaf.clearHighlightRanges();
      await tester.pump();
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 3);
    });

    // The min-content width of code text with tab stops whose lines start
    // with a letter-spaced character holds each line's inset, and the memo
    // keeps it. Mutation: the memo's min takes the painter's own
    // min-content width with tab stops on -> the inset is lost.
    testWidgets('code text with tab stops keeps its line insets in its min', (
      WidgetTester tester,
    ) async {
      const Key key = ValueKey<String>('leaf');
      const TextSpan spaced = TextSpan(
        text: 'ab cd\tef\ngh ij',
        style: TextStyle(fontSize: 10, letterSpacing: 8),
      );
      await tester.pumpWidget(
        leafIn(
          key,
          spaced,
          codeTabStops: true,
          chrome: const FastTextChrome(
            contentPadding: EdgeInsets.symmetric(horizontal: 6),
          ),
        ),
      );
      final RenderMarkdownParagraph leaf = leafOf(tester, key);
      final TextPainter painter = TextPainter(
        text: spaced,
        textDirection: TextDirection.ltr,
      )..layout();
      addTearDown(painter.dispose);
      final double plainMin = painter.minIntrinsicWidth;
      final double tabStopMin = codeTabStopsMinIntrinsicWidth(
        painter,
        plainMin,
      );
      expect(tabStopMin, greaterThan(plainMin + 0.01));
      expect(
        leaf.getMinIntrinsicWidth(double.infinity),
        closeTo(tabStopMin + 12, 0.01),
      );
    });

    // An intrinsic width query on a laid-out leaf lays its text out at no
    // width limit and then lays it out again at its own width, so what it
    // paints and reports keeps its wrapped lines. Mutation: drop the
    // `_restoreLayoutIfSized()` that follows the memo's layout -> the text
    // stays on one line until the next layout.
    testWidgets('an intrinsic width query keeps the wrapped layout', (
      WidgetTester tester,
    ) async {
      const Key key = ValueKey<String>('leaf');
      const String text = 'one two three four five six seven eight';
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 80,
              child: MarkdownParagraphLeaf(
                key: key,
                text: const TextSpan(
                  text: text,
                  style: TextStyle(fontSize: 10),
                ),
                plainText: text,
                textAlign: TextAlign.start,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
              ),
            ),
          ),
        ),
      );
      final RenderMarkdownParagraph leaf = leafOf(tester, key);
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 0);
      final Rect lastWord = leaf.textRangeRect(text.length - 5, text.length)!;
      expect(lastWord.top, greaterThan(0), reason: 'the text wraps');

      leaf.getMinIntrinsicWidth(double.infinity);
      expect(leaf.debugUnboundedIntrinsicLayoutCount, 1);
      expect(leaf.isLayoutClean, isTrue);
      expect(leaf.textRangeRect(text.length - 5, text.length), lastWord);
    });
  });

  group('Built-in Mermaid viewer cost', () {
    Widget wideDiagramApp({MarkdownMermaidTapCallback? onTapMermaid}) {
      final String chain = List<String>.generate(
        15,
        (int i) => 'M$i',
      ).join(' --> ');
      return _wrapViewport(
        size: const Size(420.0, 500.0),
        child: MarkdownView(
          '```mermaid\nflowchart LR\n  $chain\n```\n',
          theme: lightTheme,
          delegates: MarkdownBuilderDelegates(onTapMermaid: onTapMermaid),
        ),
      );
    }

    int countUnderDiagram<T extends RenderObject>(WidgetTester tester) {
      int count = 0;
      void visit(RenderObject node) {
        if (node is T) {
          count++;
        }
        node.visitChildren(visit);
      }

      visit(tester.renderObject(find.byType(BuiltInMermaidDiagram)));
      return count;
    }

    Future<void> hoverDiagram(WidgetTester tester) async {
      final TestGesture mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 1,
      );
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();
      final Rect cardRect = tester.getRect(find.byType(BuiltInMermaidDiagram));
      await mouse.moveTo(Offset(cardRect.left + 20.0, cardRect.center.dy));
      await tester.pump();
    }

    // At rest a diagram builds one focus, one mouse region that also takes
    // its taps, and one semantics node whose custom actions are described
    // only when semantics are on. Mutations that must redden this test:
    // (a) build the focus group, the outer focus or the control stack before
    //     hover, focus or a gesture;
    // (b) wrap the card in a separate pointer Listener;
    // (c) build the custom-action map with the widget, or look up the root
    //     Navigator when the card mounts.
    testWidgets(
      'a diagram at rest builds one focus and one region with no focus group, stack, listener, action map or Navigator lookup',
      semanticsEnabled: false,
      (WidgetTester tester) async {
        resetDebugDiagramNavigatorLookups();
        addTearDown(resetDebugDiagramNavigatorLookups);
        await tester.pumpWidget(wideDiagramApp());
        await tester.pumpAndSettle();

        Finder under(Type type) => find.descendant(
          of: find.byType(BuiltInMermaidDiagram),
          matching: find.byType(type),
        );
        expect(under(Focus), findsOneWidget);
        expect(under(FocusTraversalGroup), findsNothing);
        expect(under(FocusTraversalOrder), findsNothing);
        expect(under(Stack), findsNothing);
        expect(under(Listener), findsNothing);
        expect(countUnderDiagram<RenderMouseRegion>(tester), 1);
        expect(countUnderDiagram<RenderPointerListener>(tester), 0);
        for (final Semantics semantics in tester.widgetList<Semantics>(
          under(Semantics),
        )) {
          expect(semantics.properties.customSemanticsActions, isNull);
        }
        expect(debugDiagramNavigatorLookups, 0);

        await hoverDiagram(tester);

        expect(under(FocusTraversalGroup), findsOneWidget);
        expect(under(Stack), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(BuiltInMermaidDiagram),
            matching: find.byType(MarkdownInteractiveAction),
          ),
          findsWidgets,
        );
        expect(debugDiagramNavigatorLookups, 1);
      },
    );

    // With semantics on, the custom actions are described from the state the
    // card holds, so the screen reader sees Expand and Copy at rest. Mutation
    // that must redden this test: describe no custom actions until the chrome
    // mounts.
    testWidgets(
      'a diagram at rest describes its Expand and Copy actions to semantics with one Navigator lookup',
      (WidgetTester tester) async {
        resetDebugDiagramNavigatorLookups();
        addTearDown(resetDebugDiagramNavigatorLookups);
        await tester.pumpWidget(wideDiagramApp());
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(BuiltInMermaidDiagram),
            matching: find.byType(FocusTraversalGroup),
          ),
          findsNothing,
        );
        final SemanticsNode node = tester.getSemantics(
          find
              .descendant(
                of: find.byType(BuiltInMermaidDiagram),
                matching: find.byType(Semantics),
              )
              .first,
        );
        final List<String> labels = <String>[
          for (final int id
              in node.getSemanticsData().customSemanticsActionIds ??
                  const <int>[])
            if (CustomSemanticsAction.getAction(id)?.label
                case final String label)
              label,
        ];
        expect(labels, <String>['Expand diagram', 'Copy Mermaid source']);
        expect(debugDiagramNavigatorLookups, 1);

        // The chrome mounting on hover keeps the diagram's semantics node.
        await hoverDiagram(tester);
        expect(
          find.descendant(
            of: find.byType(BuiltInMermaidDiagram),
            matching: find.byType(FocusTraversalGroup),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .getSemantics(
                find
                    .descendant(
                      of: find.byType(BuiltInMermaidDiagram),
                      matching: find.byType(Semantics),
                    )
                    .first,
              )
              .id,
          node.id,
        );
      },
    );

    // A focus that reaches the diagram at rest mounts the chrome; the diagram
    // keeps that focus, and its card moves under the focus group without
    // being built or laid out again. Mutation that must redden this test:
    // drop the key that carries the diagram's body into the chrome (the card
    // gets a new viewport, laid out afresh).
    testWidgets(
      'a focus that arrives at rest stays on the diagram and keeps its card while the chrome mounts, and Tab then reaches Expand',
      semanticsEnabled: false,
      (WidgetTester tester) async {
        await tester.pumpWidget(wideDiagramApp());
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(BuiltInMermaidDiagram),
            matching: find.byType(FocusTraversalGroup),
          ),
          findsNothing,
        );
        final RenderMarkdownDiagramViewport viewportAtRest = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final int layoutsAtRest = viewportAtRest.debugLayoutCount;

        FocusNode? diagramNode;
        for (int i = 0; i < 6 && diagramNode == null; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final FocusNode? primary = FocusManager.instance.primaryFocus;
          if (primary?.debugLabel == 'BuiltInMermaidDiagram') {
            diagramNode = primary;
          }
        }
        expect(diagramNode, isNotNull);
        await tester.pump();

        expect(
          find.descendant(
            of: find.byType(BuiltInMermaidDiagram),
            matching: find.byType(FocusTraversalGroup),
          ),
          findsOneWidget,
        );
        expect(FocusManager.instance.primaryFocus, same(diagramNode));
        expect(diagramNode!.hasPrimaryFocus, isTrue);
        expect(
          tester.renderObject(find.byType(MarkdownDiagramViewport)),
          same(viewportAtRest),
        );
        expect(viewportAtRest.debugLayoutCount, layoutsAtRest);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'BuiltInMermaidDiagramExpand',
        );
      },
    );

    // The card's region sees every pointer that hits it, the controls' too,
    // so a press that starts on a control is not a tap on the diagram.
    // Mutation that must redden this test: drop the controls' pointer-down
    // record (a click on Zoom in also calls onTapMermaid).
    testWidgets(
      'a click on a control does not reach the diagram tap, and a click on the diagram does',
      semanticsEnabled: false,
      (WidgetTester tester) async {
        int taps = 0;
        await tester.pumpWidget(
          wideDiagramApp(
            onTapMermaid: (BuildContext context, MarkdownMermaidDiagram d) {
              taps++;
            },
          ),
        );
        await tester.pumpAndSettle();
        await hoverDiagram(tester);

        await tester.tap(
          find.descendant(
            of: find.byType(MarkdownInteractiveAction),
            matching: find.byWidgetPredicate(
              (Widget w) => w is Semantics && w.properties.label == 'Zoom in',
            ),
          ),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(taps, 0);
        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        expect(viewport.geometry.scale, greaterThan(viewport.geometry.fit));

        await tester.tap(
          find.descendant(
            of: find.byType(MarkdownInteractiveAction),
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is Semantics && w.properties.label == 'Reset view',
            ),
          ),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(taps, 0);
        expect(viewport.geometry.scale, viewport.geometry.fit);

        final Rect cardRect = tester.getRect(
          find.byType(BuiltInMermaidDiagram),
        );
        await tester.tapAt(
          Offset(cardRect.left + 20.0, cardRect.bottom - 8.0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(taps, 1);
      },
    );

    // Mutations that must redden this test:
    // (a) look up root Navigator inside build() or LayoutBuilder (counter
    //     grows beyond 1 across rebuilds or resize);
    // (b) build controls eagerly at rest (MarkdownInteractiveAction > 0);
    // (c) mount pan recognizer or global pointer route at fit;
    // (d) lay out card sizing, viewport, or sibling paragraph on zoom.
    testWidgets(
      'plain documents pay zero viewer cost and mounted Mermaid diagrams pay zero idle controls, single Navigator lookup, and zero layout on zoom',
      (WidgetTester tester) async {
        resetDebugDiagramNavigatorLookups();
        addTearDown(resetDebugDiagramNavigatorLookups);

        // Plain Markdown without Mermaid mounts zero viewports and makes zero
        // root-Navigator lookups.
        await tester.pumpWidget(
          _wrapViewport(
            child: const MarkdownView(
              '# Heading\n\nPlain prose paragraph without diagrams.\n',
              theme: lightTheme,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MarkdownDiagramViewport), findsNothing);
        expect(debugDiagramNavigatorLookups, 0);

        // Mount a document with a sibling paragraph and one Mermaid diagram.
        double width = 420.0;
        int tick = 0;
        late StateSetter setHostState;
        final String wideChain = List<String>.generate(
          15,
          (int i) => 'M$i',
        ).join(' --> ');

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  setHostState = setState;
                  return Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width,
                      height: 500.0,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text('Rebuild $tick'),
                          Expanded(
                            child: MarkdownView(
                              'Sibling paragraph before diagram.\n\n'
                              '```mermaid\nflowchart LR\n  $wideChain\n```\n',
                              theme: lightTheme,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final State diagramState = tester.state(
          find.byType(BuiltInMermaidDiagram),
        );
        expect(
          find.descendant(
            of: find.byType(BuiltInMermaidDiagram),
            matching: find.byType(MarkdownInteractiveAction),
          ),
          findsNothing,
        );
        expect(debugDiagramHasPanRecognizer(diagramState), isFalse);
        expect(debugDiagramHasGlobalPointerRoute(diagramState), isFalse);
        expect(debugDiagramNavigatorLookups, 1);

        // 10 parent rebuilds and a width resize do not repeat Navigator lookup.
        for (int i = 1; i <= 10; i++) {
          setHostState(() {
            tick = i;
          });
          await tester.pump();
        }
        expect(debugDiagramNavigatorLookups, 1);

        setHostState(() {
          width = 600.0;
        });
        await tester.pumpAndSettle();
        expect(debugDiagramNavigatorLookups, 1);

        final RenderMarkdownDiagramCardSizing cardSizing = tester
            .renderObject<RenderMarkdownDiagramCardSizing>(
              find.byType(MarkdownDiagramCardSizing),
            );
        final RenderMarkdownDiagramViewport viewport = tester
            .renderObject<RenderMarkdownDiagramViewport>(
              find.byType(MarkdownDiagramViewport),
            );
        final RenderMarkdownParagraph siblingParagraph = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf).first,
            );
        final int sizingLayoutsBefore = cardSizing.debugLayoutCount;
        final int viewportLayoutsBefore = viewport.debugLayoutCount;
        final int siblingUnboundedBefore =
            siblingParagraph.debugUnboundedIntrinsicLayoutCount;

        // Hover and Zoom in repaints viewport without laying out card sizing,
        // viewport, or sibling paragraph.
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          pointer: 1,
        );
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();
        final Rect cardRect = tester.getRect(
          find.byType(BuiltInMermaidDiagram),
        );
        await mouse.moveTo(Offset(cardRect.left + 20.0, cardRect.center.dy));
        await tester.pump();

        await tester.tap(find.bySemanticsLabel('Zoom in'));
        await tester.pump();

        expect(viewport.geometry.scale, greaterThan(viewport.geometry.fit));
        expect(cardSizing.debugLayoutCount, sizingLayoutsBefore);
        expect(viewport.debugLayoutCount, viewportLayoutsBefore);
        expect(
          siblingParagraph.debugUnboundedIntrinsicLayoutCount,
          siblingUnboundedBefore,
        );
        expect(siblingParagraph.isLayoutClean, isTrue);
        expect(debugDiagramNavigatorLookups, 1);
      },
    );
  });
}
