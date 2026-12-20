import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show AlignedBlockNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockLinkTarget;
import 'package:markdown_engine_flutter/src/container_rows.dart'
    show MarkdownRowTable;
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerRowTables;
import 'package:markdown_engine_flutter/src/fast_text.dart';
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show FloatExclusion, MarkdownFlowConstraints;
import 'package:markdown_engine_flutter/src/isolate_parse_io.dart';
import 'package:markdown_engine_flutter/src/render_options.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';
import 'package:tex_math_flutter/tex_math_flutter.dart' show TexMath;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

import 'support/png_data_url.dart';

/// The plain text of every text run the view's streaming canvases draw, in
/// order.
List<String> _canvasTexts(WidgetTester tester) => <String>[
  for (final Element e in find.byType(MarkdownStreamingCanvasLeaf).evaluate())
    for (final ({
          String plainText,
          InlineSpan? span,
          Offset offset,
          double width,
          int lineCount,
        })
        run
        in (e.renderObject! as RenderMarkdownStreamingCanvas).debugTextRuns)
      run.plainText,
];

const MarkdownOptions _floatOptions = MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

/// Ahem at 16 px with 24 px lines and 16 px between blocks.
MarkdownThemeData _floatTheme() => const MarkdownThemeData.light().copyWith(
  fontFamily: 'Ahem',
  codeFontFamily: 'Ahem',
  fontSize: 16.0,
  lineHeight: 1.5,
  blockSpacing: 16.0,
);

/// A floated image [width] by [height] of one opaque grey.
String _floatImg(String align, int width, int height) {
  final int d = width.gcd(height);
  final String source = pngDataUrl(
    0x80,
    0x80,
    0x80,
    width: width ~/ d,
    height: height ~/ d,
  );
  return '<img align="$align" width="$width" height="$height" alt="" '
      'src="$source">';
}

/// Each render object of the tree once.
Set<RenderObject> _distinctRenderObjects(WidgetTester tester) =>
    Set<RenderObject>.identity()..addAll(tester.allRenderObjects);

/// The floats placed in the view, relative to it.
List<Rect> _placedFloats(WidgetTester tester) {
  final Offset origin = tester.getTopLeft(find.byType(MarkdownView));
  return <Rect>[
    for (final RenderMarkdownFlowText box in _distinctRenderObjects(
      tester,
    ).whereType<RenderMarkdownFlowText>())
      for (final FloatExclusion float in box.placedFloats.floats)
        float.imageRect.shift(box.localToGlobal(Offset.zero) - origin),
  ];
}

/// The box of the content text leaf holding [text] relative to the view,
/// the x of each of its lines' first glyph, and whether it was laid out
/// beside floats it received; `null` when no mounted row builds it.
({Rect box, List<double> starts, bool receives})? _flowLeaf(
  WidgetTester tester,
  String text,
) {
  final List<MarkdownTextLeaf> leaves = _distinctRenderObjects(tester)
      .whereType<MarkdownTextLeaf>()
      .where(
        (MarkdownTextLeaf leaf) =>
            leaf.isContentLeaf && leaf.leafText.contains(text),
      )
      .toList();
  expect(leaves.length, lessThanOrEqualTo(1), reason: text);
  if (leaves.isEmpty) {
    return null;
  }
  final MarkdownTextLeaf leaf = leaves.single;
  final RenderBox box = leaf as RenderBox;
  final Offset at =
      box.localToGlobal(Offset.zero) -
      tester.getTopLeft(find.byType(MarkdownView));
  final List<double> starts = <double>[];
  double? lineTop;
  for (int i = 0; i < leaf.leafText.length; i++) {
    if (leaf.leafText[i].trim().isEmpty) {
      continue;
    }
    final Rect? r = leaf.textRangeRect(i, i + 1);
    if (r == null) {
      continue;
    }
    if (lineTop == null || r.top > lineTop + 1) {
      lineTop = r.top;
      starts.add(at.dx + r.left);
    }
  }
  final Constraints c = box.constraints;
  return (
    box: at & box.size,
    starts: starts,
    receives: c is MarkdownFlowConstraints && !c.exclusions.isEmpty,
  );
}

/// Expects the streamed view to build every block in one widget-built
/// sliver: no streaming canvas and no slice.
void _expectOneWidgetFlow(WidgetTester tester, String how) {
  expect(
    find.byType(MarkdownStreamingCanvasLeaf),
    findsNothing,
    reason: '$how: canvas',
  );
  expect(
    find.byType(MarkdownStreamingSliverAdapter),
    findsNothing,
    reason: '$how: canvas tail',
  );
  final List<SliverMarkdownDocument> slivers = tester
      .widgetList<SliverMarkdownDocument>(find.byType(SliverMarkdownDocument))
      .toList();
  expect(slivers, hasLength(1), reason: '$how: slivers');
  expect(slivers.single.startBlockIndex, 0, reason: '$how: start');
  expect(slivers.single.endBlockIndex, isNull, reason: '$how: end');
}

void _noDecoration(Canvas canvas, MarkdownBlockDecorationDetails details) {}

/// Pumps [view] in a 600 x 600 box.
Future<void> _pumpFloatView(WidgetTester tester, Widget view) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 600.0, height: 600.0, child: view),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  group('Zero-reparse theme toggle', () {
    testWidgets(
      'toggling Light and Dark theme performs 0 re-parses and updates styling',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        bool isDark = false;
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuildHost = setState;
              final MarkdownThemeData mdTheme = isDark
                  ? const MarkdownThemeData.dark()
                  : const MarkdownThemeData.light();
              return MaterialApp(
                theme: ThemeData(
                  colorScheme: ColorScheme.fromSeed(
                    seedColor: Colors.blue,
                    brightness: isDark ? Brightness.dark : Brightness.light,
                  ),
                ),
                home: Scaffold(
                  body: MarkdownTheme(
                    data: mdTheme,
                    child: MarkdownView(
                      '# Theme Invariance\n\nParagraph text stays parsed once.',
                      options: const MarkdownOptions.extended(),
                      controller: controller,
                    ),
                  ),
                ),
              );
            },
          ),
        );

        expect(controller.parseCount, 1);
        expect(controller.outline.length, 1);
        expect(find.text('Theme Invariance'), findsOneWidget);

        // Toggle to dark theme.
        rebuildHost(() => isDark = true);
        await tester.pumpAndSettle();
        expect(controller.parseCount, 1);

        // Toggle back to light theme.
        rebuildHost(() => isDark = false);
        await tester.pumpAndSettle();
        expect(controller.parseCount, 1);

        // Verify dark text color actually resolved during dark mode.
        rebuildHost(() => isDark = true);
        await tester.pumpAndSettle();
        final Text paragraphText = tester.widget<Text>(
          find.text('Paragraph text stays parsed once.'),
        );
        expect(
          paragraphText.textSpan?.style?.color,
          const MarkdownThemeData.dark().foreground,
        );
        expect(controller.parseCount, 1);
      },
    );

    testWidgets(
      're-parses only when data or options change, and never in MarkdownView.document',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        String source = 'Initial paragraph';
        MarkdownOptions options = const MarkdownOptions.gfm();
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    source,
                    options: options,
                    controller: controller,
                  ),
                ),
              );
            },
          ),
        );

        expect(controller.parseCount, 1);

        // Rebuild with identical data & options: still 1 parse.
        rebuildHost(() {});
        await tester.pump();
        expect(controller.parseCount, 1);

        // Change data -> 2 parses.
        rebuildHost(() => source = 'Updated paragraph');
        await tester.pump();
        expect(controller.parseCount, 2);
        expect(find.text('Updated paragraph'), findsOneWidget);

        // Change options -> 3 parses.
        rebuildHost(() => options = const MarkdownOptions.extended());
        await tester.pump();
        expect(controller.parseCount, 3);

        // MarkdownView.document performs zero parsing.
        final MarkdownController docController = MarkdownController();
        addTearDown(docController.dispose);
        final MarkdownDocument preParsed = const MarkdownEngine().parse(
          '# Preparsed\n\nZero parse widget.',
          options: const MarkdownOptions.gfm(),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: preParsed,
                controller: docController,
              ),
            ),
          ),
        );
        expect(docController.parseCount, 0);
        expect(docController.document, same(preParsed));
        expect(find.text('Preparsed'), findsOneWidget);
      },
    );
  });

  group('Sliver virtualization and navigation', () {
    testWidgets(
      '400-block document materializes far fewer than 400 block widgets on screen',
      (WidgetTester tester) async {
        final StringBuffer buffer = StringBuffer();
        for (int i = 0; i < 400; i++) {
          if (i % 50 == 0) {
            buffer.writeln('## Section $i\n');
          } else {
            buffer.writeln('Block paragraph number $i with content.\n');
          }
        }
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 500.0,
                child: MarkdownView(
                  buffer.toString(),
                  options: const MarkdownOptions.gfm(),
                  controller: controller,
                ),
              ),
            ),
          ),
        );

        expect(controller.document.blocks.length, 400);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);

        // First block is visible; last block is virtualized off-screen.
        expect(find.text('Section 0'), findsOneWidget);
        expect(
          find.text('Block paragraph number 399 with content.'),
          findsNothing,
        );

        // Count actual materialized top-level block elements by ValueKey<String>.
        final Set<String> allBlockIds = controller.document.blocks
            .map((MarkdownBlockNode b) => b.blockId)
            .toSet();
        final Finder materializedBlocks = find.byWidgetPredicate(
          (Widget w) =>
              w.key is ValueKey<String> &&
              allBlockIds.contains((w.key! as ValueKey<String>).value),
        );
        final int builtCount = materializedBlocks.evaluate().length;
        expect(builtCount, greaterThan(0));
        expect(builtCount, lessThan(80));

        // Programmatic navigation to a distant anchor and line works cleanly.
        final Future<bool> scrolledFuture = controller.scrollToAnchor(
          'section-350',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolledFuture, isTrue);
        expect(find.text('Section 350'), findsOneWidget);
        expect(controller.readingPlace.blockIndex, greaterThanOrEqualTo(340));

        final Future<bool> jumpedLine = controller.scrollToLine(
          1,
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await jumpedLine, isTrue);
        expect(controller.readingPlace.blockIndex, 0);
        expect(find.text('Section 0'), findsOneWidget);
      },
    );

    testWidgets(
      'SliverMarkdownDocument composes cleanly inside a CustomScrollView',
      (WidgetTester tester) async {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          '# Header\n\nBody paragraph inside sliver.',
          options: const MarkdownOptions.gfm(),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: <Widget>[
                  const SliverToBoxAdapter(child: Text('Top Banner')),
                  SliverMarkdownDocument(
                    document: doc,
                    padding: const EdgeInsets.all(16.0),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.text('Top Banner'), findsOneWidget);
        expect(find.text('Header'), findsOneWidget);
        expect(find.text('Body paragraph inside sliver.'), findsOneWidget);
      },
    );
  });

  group('MarkdownView.streaming', () {
    testWidgets(
      'updates incrementally across chunked StreamingMarkdownController.append calls',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.gfm(),
        );
        final MarkdownController viewController = MarkdownController();
        addTearDown(viewController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                markdownController: viewController,
              ),
            ),
          ),
        );

        expect(find.byType(SizedBox), findsOneWidget);

        stream.append('# Streaming Title\n\nFirst settled ');
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Streaming Title'), findsOneWidget);
        expect(find.text('First settled'), findsOneWidget);

        stream.append('paragraph.\n\nSecond ');
        await tester.pump(const Duration(milliseconds: 50));
        expect(stream.settledBlockCount, greaterThanOrEqualTo(2));
        expect(find.text('First settled paragraph.'), findsOneWidget);
        expect(find.text('Second'), findsOneWidget);

        stream.append('tail paragraph.');
        stream.finish();
        await tester.pumpAndSettle();

        expect(find.text('Second tail paragraph.'), findsOneWidget);
        expect(viewController.document.blocks.length, 3);
      },
    );

    // Mutations: build rows while the stream is live (the sliver's live
    // slots read a row table); build the finished stream's rows with the
    // flag off (all 400 paragraphs mount).
    testWidgets('a div across blank lines streamed in 40 chunks builds no '
        'row table while live, and once finished the streaming view builds '
        'the rows a fresh view of the same source builds', (
      WidgetTester tester,
    ) async {
      final String source =
          '<div>\n\n${<String>[for (int k = 0; k < 400; k++) 'para $k'].join('\n\n')}'
          '\n\n</div>\n';
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.github(),
      );
      addTearDown(stream.dispose);
      final MarkdownController viewController = MarkdownController();
      addTearDown(viewController.dispose);
      final ScrollController streamScroll = ScrollController();
      addTearDown(streamScroll.dispose);
      Widget host(Widget view) => MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 600, height: 300, child: view),
          ),
        ),
      );
      Map<String, Rect> mounted() => <String, Rect>{
        for (final RenderObject ro
            in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
          if (ro case final MarkdownTextLeaf leaf
              when leaf.isContentLeaf && leaf.leafText.startsWith('para '))
            leaf.leafText:
                leaf.leafBox.localToGlobal(Offset.zero) & leaf.leafBox.size,
      };

      await tester.pumpWidget(
        host(
          MarkdownView.streaming(
            controller: stream,
            markdownController: viewController,
            scrollController: streamScroll,
          ),
        ),
      );
      final int before = MarkdownRowTable.debugScanCount;
      final int chunk = (source.length / 40).ceil();
      for (int at = 0; at < source.length; at += chunk) {
        stream.append(
          source.substring(
            at,
            at + chunk > source.length ? source.length : at + chunk,
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(MarkdownRowTable.debugScanCount, before, reason: 'at $at');
      }
      stream.finish();
      await tester.pumpAndSettle();
      final MarkdownDocument streamedDoc = viewController.document;
      final MarkdownDocument freshDoc = const MarkdownEngine().parse(
        source,
        options: const MarkdownOptions.github(),
      );
      final AlignedBlockNode streamedDiv =
          streamedDoc.blocks.single as AlignedBlockNode;
      final AlignedBlockNode freshDiv =
          freshDoc.blocks.single as AlignedBlockNode;
      expect(streamedDiv.children, hasLength(400));
      expect(
        <String>[
          for (final MarkdownBlockNode b in streamedDiv.children)
            streamedDoc.renderedTextOf(b).text,
        ],
        <String>[
          for (final MarkdownBlockNode b in freshDiv.children)
            freshDoc.renderedTextOf(b).text,
        ],
      );

      streamScroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(
        debugControllerRowTables(viewController).single.rows,
        hasLength(400),
      );
      final Map<String, Rect> streamed = mounted();
      expect(streamed.length, inExclusiveRange(1, 40));

      final MarkdownController freshController = MarkdownController();
      addTearDown(freshController.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        host(
          MarkdownView.document(
            document: freshDoc,
            controller: freshController,
          ),
        ),
      );
      await tester.pump();
      expect(
        debugControllerRowTables(freshController).single.rows,
        hasLength(400),
      );
      expect(mounted(), streamed);
    });

    // Mutation: build no rows in a sliver a streaming host gives slots,
    // finished or not (thirty targets after finish).
    testWidgets('the blocks one <a> holds across blank lines are one link '
        'target in a streaming view once its stream has finished', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.github(),
      );
      addTearDown(stream.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 300,
              child: MarkdownView.streaming(
                controller: stream,
                delegates: MarkdownBuilderDelegates(
                  onTapLink: (String destination, String? title) {},
                ),
              ),
            ),
          ),
        ),
      );
      stream.append(
        '<a href="https://example.com/u">\n\n'
        '${<String>[for (int k = 0; k < 30; k++) 'para $k'].join('\n\n')}'
        '\n\n</a>\n\nafter\n',
      );
      await tester.pump(const Duration(milliseconds: 50));
      stream.finish();
      await tester.pumpAndSettle();
      expect(
        find.byType(MarkdownBlockLinkTarget, skipOffstage: false),
        findsOneWidget,
      );
      expect(find.text('para 29', skipOffstage: false), findsOneWidget);
    });

    testWidgets('supports external Listenable without polling', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.gfm(),
      );
      final ValueNotifier<int> tick = ValueNotifier<int>(0);
      addTearDown(tick.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView.streaming(
              controller: stream,
              listenable: tick,
              pollInterval: null,
            ),
          ),
        ),
      );

      stream.append('Chunk driven by listenable.');
      tick.value++;
      await tester.pump();

      expect(_canvasTexts(tester), <String>['Chunk driven by listenable.']);
    });

    testWidgets('draws a first block on the canvas that keeps drawing it as '
        'later blocks arrive', (WidgetTester tester) async {
      // Mutation: send a one-block document to the widget path in
      // `_computeUseStreamingCanvas` (red: the first chunk builds a settled
      // sliver and no canvas, and the second chunk replaces it with a new
      // canvas render object).
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.gfm(),
      );
      addTearDown(stream.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView.streaming(controller: stream, selectable: false),
          ),
        ),
      );

      stream.append('First ');
      await tester.pump();
      expect(find.byType(SliverMarkdownDocument), findsNothing);
      expect(_canvasTexts(tester), <String>['First']);
      final RenderObject canvas = tester.renderObject(
        find.byType(MarkdownStreamingCanvasLeaf),
      );

      stream.append('paragraph.\n\nSecond ');
      await tester.pump();
      expect(find.byType(SliverMarkdownDocument), findsNothing);
      expect(
        tester.renderObject(find.byType(MarkdownStreamingCanvasLeaf)),
        same(canvas),
      );
      expect(_canvasTexts(tester), <String>['First paragraph.', 'Second']);
    });
  });

  group('MarkdownDocumentReader', () {
    test('parses short documents synchronously (< 4096 code units)', () async {
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);

      final MarkdownDocument doc = await reader.update(
        '# Short\n\nFast synchronous path.',
      );

      expect(reader.isParsing, isFalse);
      expect(reader.lastError, isNull);
      expect(reader.parseCount, 1);
      expect(reader.backgroundParseCount, 0);
      expect(doc.blocks.length, 2);
      expect(reader.document, same(doc));
    });

    test('parses large documents (>= 4096 code units) in a background isolate with latest-wins coalescing', () async {
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        engine: const MarkdownEngine(defaultOptions: MarkdownOptions.gfm()),
      );
      addTearDown(reader.dispose);

      String makeLargeDoc(String tag) {
        final StringBuffer sb = StringBuffer('# Document $tag\n\n');
        for (int i = 0; i < 140; i++) {
          sb.writeln(
            'Paragraph $i in $tag with **bold** and `code` text to exceed threshold.\n',
          );
        }
        return sb.toString();
      }

      final String docA = makeLargeDoc('Alpha');
      final String docB = makeLargeDoc('Beta');
      final String docC = makeLargeDoc('Gamma');
      expect(docA.length, greaterThanOrEqualTo(4096));
      expect(docC.length, greaterThanOrEqualTo(4096));

      final List<bool> parsingStates = <bool>[];
      reader.addListener(() => parsingStates.add(reader.isParsing));

      final Future<MarkdownDocument> fA = reader.update(docA);
      final Future<MarkdownDocument> fB = reader.update(docB);
      final Future<MarkdownDocument> fC = reader.update(docC);

      expect(reader.isParsing, isTrue);

      final List<MarkdownDocument> results = await Future.wait(
        <Future<MarkdownDocument>>[fA, fB, fC],
      );

      expect(reader.isParsing, isFalse);
      expect(reader.lastError, isNull);
      expect(reader.backgroundParseCount, greaterThanOrEqualTo(1));
      expect(reader.document.source, docC);
      expect(results.last.source, docC);
      expect(reader.document.outline.first.text, 'Document Gamma');
      expect(parsingStates, contains(true));
      expect(parsingStates.last, isFalse);
    });

    test('captures parse budget errors cleanly in lastError', () async {
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      addTearDown(reader.dispose);

      await reader.update(
        'Too long input',
        options: const MarkdownOptions(maxInputLength: 4),
      );

      expect(reader.lastError, isA<RangeError>());
      expect(reader.isParsing, isFalse);
      expect(reader.hasRead, isFalse);
    });
  });

  group('Wave 3 streaming, incremental, controller & selection regressions', () {
    testWidgets(
      'MarkdownView.streaming pushes chunks with zero timers and supports reset() + append() after finish()',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: MarkdownView.streaming(controller: stream)),
          ),
        );

        stream.append('First push chunk.');
        await tester.pump();
        expect(_canvasTexts(tester), <String>['First push chunk.']);

        stream.finish();
        await tester.pump();
        expect(stream.isFinished, isTrue);

        // Reset and stream new chunks without recreating MarkdownView.
        stream.reset();
        await tester.pump();
        expect(find.text('First push chunk.'), findsNothing);
        expect(_canvasTexts(tester), isEmpty);

        stream.append('Second stream after reset.');
        await tester.pump();
        expect(_canvasTexts(tester), <String>['Second stream after reset.']);
      },
    );

    testWidgets(
      'MarkdownView.didUpdateWidget uses IncrementalMarkdownParser and preserves <details> state',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        String trailing = 'Trailing v1';
        late StateSetter rebuild;

        String makeSource(String tail) =>
            '''
<details>
<summary>Persistent Disclosure</summary>

Disclosure inner body.

</details>

$tail
''';

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    makeSource(trailing),
                    options: const MarkdownOptions.extended(),
                    controller: controller,
                    selectable: false,
                  ),
                ),
              );
            },
          ),
        );

        final String initialDetailsId =
            controller.document.blocks.first.blockId;
        await tester.tap(find.text('Persistent Disclosure'));
        await tester.pump();
        expect(find.text('Disclosure inner body.'), findsOneWidget);

        rebuild(() => trailing = 'Trailing v2');
        await tester.pump();

        expect(find.text('Trailing v2'), findsOneWidget);
        expect(controller.document.blocks.first.blockId, initialDetailsId);
        expect(find.text('Disclosure inner body.'), findsOneWidget);
      },
    );

    testWidgets(
      'swapping MarkdownView instances preserves shared ScrollController ownership and RenderBox readingPlace',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(controller.dispose);
        addTearDown(scrollController.dispose);
        addTearDown(stream.dispose);

        final StringBuffer doc = StringBuffer();
        for (int i = 0; i < 60; i++) {
          doc.writeln('## Heading $i\n\nParagraph content $i.\n');
        }
        stream.append(doc.toString());
        stream.finish();

        bool useStreaming = false;
        late StateSetter rebuild;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 600.0,
                    height: 300.0,
                    child: useStreaming
                        ? MarkdownView.streaming(
                            controller: stream,
                            markdownController: controller,
                            scrollController: scrollController,
                          )
                        : MarkdownView(
                            doc.toString(),
                            options: const MarkdownOptions.extended(),
                            controller: controller,
                            scrollController: scrollController,
                          ),
                  ),
                ),
              );
            },
          ),
        );

        // Swap to streaming view sharing both controller and scrollController.
        rebuild(() => useStreaming = true);
        await tester.pump();

        // ScrollController must still be attached to controller after oldState.dispose().
        expect(controller.scrollController, same(scrollController));

        int docNotifyCount = 0;
        int placeNotifyCount = 0;
        controller.addListener(() => docNotifyCount++);
        controller.readingPlaceNotifier.addListener(() => placeNotifyCount++);

        scrollController.jumpTo(900.0);
        await tester.pump();

        expect(placeNotifyCount, greaterThan(0));
        expect(docNotifyCount, 0);
        expect(controller.readingPlace.blockIndex, greaterThan(0));
      },
    );

    testWidgets(
      'scrollToAnchor handles showFrontmatter: false, variable-height docs, duplicate anchors, and unreachable targets',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        final StringBuffer doc = StringBuffer(
          '---\ntitle: Hidden Frontmatter\n---\n\n'
          '# Intro {#intro}\n\n',
        );
        // Variable heights: tall code blocks early, short paragraphs later.
        for (int i = 1; i <= 150; i++) {
          if (i <= 20) {
            doc.writeln(
              '```dart\n// Block $i\n' + ('int x$i = $i;\n' * 12) + '```\n',
            );
          } else if (i == 120) {
            doc.writeln(
              '## Variable Target {#var-target}\n\nReached paragraph.\n',
            );
          } else {
            doc.writeln('Short line $i.\n');
          }
        }
        doc.writeln(
          '<details>\n<summary>Closed Target</summary>\n\n<a id="inside-closed"></a>\n\n</details>\n',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 350.0,
                child: MarkdownView(
                  doc.toString(),
                  options: const MarkdownOptions.extended(),
                  controller: controller,
                  showFrontmatter: false,
                ),
              ),
            ),
          ),
        );

        // First visible block is # Intro even though FrontmatterNode is block 0.
        final Future<bool> introFuture = controller.scrollToAnchor(
          'intro',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await introFuture, isTrue);
        expect(controller.scrollController!.offset, 0.0);

        // Variable-height offscreen convergence reaches block 120 cleanly.
        final Future<bool> targetFuture = controller.scrollToAnchor(
          'var-target',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await targetFuture, isTrue);
        expect(find.text('Variable Target'), findsOneWidget);

        // Capture mounted context before probing down to collapsed <details>.
        final BuildContext firstCtx = tester.element(
          find.text('Variable Target'),
        );
        controller.registerAnchor('dup-slug', firstCtx);

        // Unreachable anchor inside collapsed <details> returns false cleanly.
        final Future<bool> hiddenFuture = controller.scrollToAnchor(
          'inside-closed',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await hiddenFuture, isFalse);

        // Missing anchor returns false.
        expect(
          await controller.scrollToAnchor(
            'does-not-exist',
            duration: Duration.zero,
          ),
          isFalse,
        );

        // Duplicate anchors/blocks do not erase remaining mounted context.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (BuildContext ctx) {
                  controller.registerAnchor('dup-slug', ctx);
                  return const Text('Second mount');
                },
              ),
            ),
          ),
        );
        // Unmounting firstCtx happens after registering ctx; dup-slug stays reachable.
        expect(
          await controller.scrollToAnchor('dup-slug', duration: Duration.zero),
          isTrue,
        );
      },
    );

    testWidgets(
      'SliverMarkdownDocument defaults addAutomaticKeepAlives to true and offscreen Cmd+A exports full plainText',
      (WidgetTester tester) async {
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

        final FocusNode focusNode = FocusNode();
        final MarkdownController controller = MarkdownController();
        addTearDown(focusNode.dispose);
        addTearDown(controller.dispose);

        final StringBuffer bigDoc = StringBuffer();
        for (int i = 0; i < 200; i++) {
          bigDoc.writeln('Virtualized paragraph #$i for full Cmd+A.\n');
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView(
                  bigDoc.toString(),
                  controller: controller,
                  focusNode: focusNode,
                ),
              ),
            ),
          ),
        );

        final SliverMarkdownDocument sliver = tester
            .widget<SliverMarkdownDocument>(
              find.byType(SliverMarkdownDocument),
            );
        expect(sliver.addAutomaticKeepAlives, isTrue);
        expect(
          find.text('Virtualized paragraph #199 for full Cmd+A.'),
          findsNothing,
        );

        focusNode.requestFocus();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();

        expect(copiedClipboard, controller.document.toPlainText());
        expect(
          copiedClipboard,
          contains('Virtualized paragraph #199 for full Cmd+A.'),
        );
      },
    );

    test('MarkdownDocumentReader implements ValueListenable, dedups active in-flight work, avoids spurious finally notify, and falls back on IsolateSpawnException', () async {
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        syncThreshold: 128,
      );
      addTearDown(reader.dispose);

      expect(reader, isA<ValueListenable<MarkdownDocument>>());
      expect(reader.hasRead, isFalse);
      expect(reader.value, same(reader.document));

      final String largeA = 'Paragraph A ' * 20;
      expect(largeA.length, greaterThanOrEqualTo(128));

      // Duplicate concurrent update on the exact same in-flight source reuses active parse.
      final Future<MarkdownDocument> f1 = reader.update(largeA);
      final Future<MarkdownDocument> f2 = reader.update(largeA);
      final List<MarkdownDocument> sameResults = await Future.wait(
        <Future<MarkdownDocument>>[f1, f2],
      );
      expect(sameResults[0], same(sameResults[1]));
      expect(reader.backgroundParseCount, 1);
      expect(reader.hasRead, isTrue);
      expect(reader.value, same(reader.document));

      // Sync update superseding active background parse must not fire spurious finally notify.
      int notifications = 0;
      reader.addListener(() => notifications++);
      final String largeB = 'Paragraph B ' * 20;
      final Future<MarkdownDocument> bg = reader.update(largeB);
      await reader.update('Short override');
      final int countAfterSync = notifications;
      await bg;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(notifications, countAfterSync);
      expect(reader.document.source, 'Short override');

      reader.clear();
      expect(reader.hasRead, isFalse);

      // IsolateSpawnException fallback executes synchronous parse cleanly.
      final MarkdownDocument fallbackDoc = await parseMarkdownWithIsolateRunner(
        const MarkdownEngine(),
        '# Fallback Heading',
        const MarkdownOptions(),
        runIsolate: (MarkdownDocument Function() _) async {
          throw IsolateSpawnException('Simulated spawn block');
        },
      );
      expect(fallbackDoc.blocks.length, 1);
      expect(fallbackDoc.outline.first.text, 'Fallback Heading');
    });

    testWidgets(
      'MarkdownDocumentReader defers notifyListeners safely during widget build phase',
      (WidgetTester tester) async {
        final MarkdownDocumentReader reader = MarkdownDocumentReader();
        addTearDown(reader.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: ValueListenableBuilder<MarkdownDocument>(
              valueListenable: reader,
              builder: (BuildContext context, MarkdownDocument doc, Widget? _) {
                if (!reader.hasRead) {
                  reader.update('# Deferred Build Read');
                }
                return Text(doc.toPlainText());
              },
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Deferred Build Read'), findsOneWidget);
      },
    );
  });

  group('Hybrid two-sliver streaming tail canvas', () {
    testWidgets(
      'mixed settled MathBlockNode, CodeBlockNode(mermaid), and AlertNode freeze in settled SliverMarkdownDocument while trailing prose streams on MarkdownStreamingCanvasLeaf',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(stream.dispose);

        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600.0,
                  height: 700.0,
                  child: MarkdownView.streaming(
                    controller: stream,
                    padding: const EdgeInsets.all(16.0),
                  ),
                ),
              ),
            ),
          );

          stream.append(
            r'$$\int_0^1 x^2\,dx = \frac{1}{3}$$'
            '\n\n'
            '```mermaid\n'
            'flowchart LR\n'
            '  A[Alpha] --> B[Beta]\n'
            '```\n\n'
            '> [!NOTE]\n'
            '> Settled alert body.\n\n'
            'Trailing canvas prose ',
          );
          await tester.pumpAndSettle();

          expect(stream.settledPrefixBlockCount, 3);
          expect(find.byType(SliverMarkdownDocument), findsOneWidget);
          expect(find.byType(MarkdownStreamingSliverAdapter), findsOneWidget);
          expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
          expect(find.byType(TexMath), findsOneWidget);
          expect(find.byType(VectorGraphic), findsOneWidget);
          expect(find.text('Note'), findsOneWidget);
          expect(find.text('Settled alert body.'), findsOneWidget);
          expect(
            find.bySemanticsLabel(RegExp('Trailing canvas prose')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // Capture settled widget and RenderObject instances across rich blocks.
          final Widget settledMathWidget = tester.widget(find.byType(TexMath));
          final RenderObject settledMathRender = tester.renderObject(
            find.byType(TexMath),
          );
          final Widget settledMermaidWidget = tester.widget(
            find.byType(VectorGraphic),
          );
          final RenderObject settledMermaidRender = tester.renderObject(
            find.byType(VectorGraphic),
          );
          final Widget settledAlertWidget = tester.widget(
            find.text('Settled alert body.'),
          );
          final RenderObject settledAlertRender = tester.renderObject(
            find.text('Settled alert body.'),
          );

          // Append tail prose tokens; settled rich prefix must remain untouched.
          for (final String token in <String>[
            'with ',
            'multiple ',
            'incremental ',
            'tokens.',
          ]) {
            stream.append(token);
            await tester.pump();

            expect(find.byType(SliverMarkdownDocument), findsOneWidget);
            expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
            expect(
              identical(tester.widget(find.byType(TexMath)), settledMathWidget),
              isTrue,
            );
            expect(
              identical(
                tester.renderObject(find.byType(TexMath)),
                settledMathRender,
              ),
              isTrue,
            );
            expect(
              identical(
                tester.widget(find.byType(VectorGraphic)),
                settledMermaidWidget,
              ),
              isTrue,
            );
            expect(
              identical(
                tester.renderObject(find.byType(VectorGraphic)),
                settledMermaidRender,
              ),
              isTrue,
            );
            expect(
              identical(
                tester.widget(find.text('Settled alert body.')),
                settledAlertWidget,
              ),
              isTrue,
            );
            expect(
              identical(
                tester.renderObject(find.text('Settled alert body.')),
                settledAlertRender,
              ),
              isTrue,
            );
          }

          expect(
            find.bySemanticsLabel(
              RegExp('Trailing canvas prose with multiple incremental tokens.'),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'per-block delegate compatibility keeps prose tail on MarkdownStreamingCanvasLeaf even when custom math/diagram/code delegates exist, falling back only when trailing block invokes them',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(stream.dispose);

        int mathBuilds = 0;
        int diagramBuilds = 0;
        int codeBuilds = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  delegates: MarkdownBuilderDelegates(
                    mathBlockBuilder: (BuildContext _, MathBlockNode node) {
                      mathBuilds++;
                      return Text('CUSTOM_MATH:${node.latex.trim()}');
                    },
                    diagramBuilder: (BuildContext _, CodeBlockNode node) {
                      if (node.language != 'mermaid') {
                        return null;
                      }
                      diagramBuilds++;
                      return Text('CUSTOM_DIAGRAM:${node.literal.trim()}');
                    },
                    codeBlockBuilder: (BuildContext _, CodeBlockNode node) {
                      codeBuilds++;
                      return Text('CUSTOM_CODE:${node.literal.trim()}');
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        stream.append(
          r'$$\alpha + \beta$$'
          '\n\n'
          '```mermaid\nflowchart TD\n  X --> Y\n```\n\n'
          'Trailing plain ',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 2);
        expect(mathBuilds, 1);
        expect(diagramBuilds, 1);
        expect(codeBuilds, 0);
        expect(find.text(r'CUSTOM_MATH:\alpha + \beta'), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

        // Appending more plain prose keeps tail on canvas without rebuilding custom delegates.
        stream.append('prose words.');
        await tester.pump();
        expect(mathBuilds, 1);
        expect(diagramBuilds, 1);
        expect(codeBuilds, 0);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

        // Trailing code block invokes codeBlockBuilder -> tail switches to widget tail.
        stream.append('\n\n```dart\nfinal int v = 42;');
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsNWidgets(2));
        expect(find.text('CUSTOM_CODE:final int v = 42;'), findsOneWidget);
        expect(mathBuilds, 1);
        expect(diagramBuilds, 1);

        // Once the code block settles behind subsequent prose, tail returns to canvas.
        stream.append('\n```\n\nBack to prose ');
        await tester.pump();
        expect(stream.settledPrefixBlockCount, 4);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(mathBuilds, 1);
        expect(diagramBuilds, 1);
        expect(codeBuilds, 2);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'full multi-phase transition (full canvas -> widget tail -> hybrid settled widgets + canvas tail -> finish -> reset) maintains split padding and zero assertions',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(stream.dispose);

        const EdgeInsets outerPadding = EdgeInsets.fromLTRB(
          12.0,
          16.0,
          14.0,
          20.0,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  padding: outerPadding,
                ),
              ),
            ),
          ),
        );

        // Phase 1: Pure prose (>= 2 blocks) -> full-document streaming canvas.
        stream.append('Introductory paragraph.\n\nActive prose ');
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        expect(tester.takeException(), isNull);

        // Phase 2: Trailing block becomes live display math -> hybrid widget tail.
        stream.append('\n\n\$\$\n\\sum_{i=1}^n i');
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsNWidgets(2));
        expect(tester.takeException(), isNull);

        // Phase 3: Close display math and stream subsequent prose -> hybrid canvas tail.
        stream.append('\n\$\$\n\nResumed prose ');
        await tester.pump();
        expect(stream.settledPrefixBlockCount, 3);
        expect(find.byType(TexMath), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);

        // Check split outer padding & trailingBlockSpacing between the two slivers.
        final SliverMarkdownDocument settledSliver = tester
            .widget<SliverMarkdownDocument>(
              find.byType(SliverMarkdownDocument),
            );
        expect(
          settledSliver.padding,
          const EdgeInsets.fromLTRB(12.0, 16.0, 14.0, 0.0),
        );
        expect(settledSliver.trailingBlockSpacing, isTrue);

        final Rect settledMathRect = tester.getRect(find.byType(TexMath));
        final Rect tailCanvasRect = tester.getRect(
          find.byType(MarkdownStreamingCanvasLeaf),
        );
        expect(
          tailCanvasRect.top,
          greaterThanOrEqualTo(settledMathRect.bottom),
        );
        expect(tester.takeException(), isNull);

        // Phase 4: Finish stream -> switches cleanly to unified SliverMarkdownDocument.
        stream.finish();
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(TexMath), findsOneWidget);
        expect(find.text('Resumed prose'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Phase 5: Reset stream cleanly -> empty without errors, then restart pure prose.
        stream.reset();
        await tester.pump();
        expect(find.byType(TexMath), findsNothing);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(tester.takeException(), isNull);

        stream.append('Restarted first.\n\nRestarted second ');
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'cross-sliver SelectionArea drag selection and SelectAll copy work across settled rich blocks and hybrid canvas tail',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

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

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        final FocusNode focusNode = FocusNode();
        addTearDown(stream.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  focusNode: focusNode,
                  padding: const EdgeInsets.all(16.0),
                ),
              ),
            ),
          ),
        );

        stream.append(
          '> [!NOTE]\n'
          '> Alert settled text.\n\n'
          r'$$E = mc^2$$'
          '\n\n'
          'Tail canvas sentence alpha beta ',
        );
        await tester.pump();

        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(TexMath), findsOneWidget);

        // Drag mouse selection from settled alert text down across trailing canvas leaf.
        final Offset alertLeft =
            tester.getRect(find.text('Alert settled text.')).centerLeft +
            const Offset(2.0, 0.0);
        final Rect tailRect = tester.getRect(
          find.byType(MarkdownStreamingCanvasLeaf),
        );
        final Offset tailEnd = Offset(tailRect.right - 8.0, tailRect.center.dy);

        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(drag.removePointer);
        await drag.down(alertLeft);
        await tester.pump();
        await drag.moveTo(tailEnd);
        await tester.pump();
        await drag.up();
        await tester.pump();

        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();

        expect(copiedClipboard, isNotNull);
        expect(copiedClipboard, contains('Alert settled text.'));
        expect(copiedClipboard, contains('Tail canvas sentence alpha beta'));

        // Now invoke SelectAll, stream another token while SelectAll is active, and copy.
        copiedClipboard = null;
        focusNode.requestFocus();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();

        stream.append('gamma.');
        await tester.pump();

        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();

        expect(copiedClipboard, stream.document.toPlainText());
        expect(copiedClipboard, contains('Alert settled text.'));
        expect(
          copiedClipboard,
          contains('Tail canvas sentence alpha beta gamma.'),
        );
      },
    );

    testWidgets(
      'showFrontmatter: false handles leading FrontmatterNode cleanly without off-by-1 split or empty settled sliver',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  showFrontmatter: false,
                  padding: const EdgeInsets.fromLTRB(16.0, 24.0, 16.0, 16.0),
                ),
              ),
            ),
          ),
        );

        // Case A1: Frontmatter is the only settled block and trailing block is canvas-eligible.
        stream.append(
          '---\n'
          'title: Secret Frontmatter\n'
          '---\n\n'
          'First visible paragraph ',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 1);
        expect(find.textContaining('Secret Frontmatter'), findsNothing);
        // Must NOT mount an empty SliverMarkdownDocument stealing top padding.
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final double heightWithTopPadding = tester
            .getRect(find.byType(MarkdownStreamingCanvasLeaf))
            .height;
        expect(tester.takeException(), isNull);

        // Case B: Leading frontmatter + settled paragraph + settled MathBlockNode + streaming prose tail.
        stream.append('\n\n\$\$x^2 + y^2 = z^2\$\$\n\nTrailing hybrid prose ');
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 3);
        expect(find.textContaining('Secret Frontmatter'), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.text('First visible paragraph'), findsOneWidget);
        expect(find.byType(TexMath), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.text('Trailing hybrid prose '), findsNothing);
        expect(tester.takeException(), isNull);

        // Case B2: Leading frontmatter (filtered) + single settled MathBlockNode + prose tail (settledCount == 2).
        final StreamingMarkdownController frontmatterPlusMathStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        addTearDown(frontmatterPlusMathStream.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: frontmatterPlusMathStream,
                  showFrontmatter: false,
                  padding: const EdgeInsets.fromLTRB(16.0, 24.0, 16.0, 16.0),
                ),
              ),
            ),
          ),
        );
        frontmatterPlusMathStream.append(
          '---\n'
          'title: Also Hidden\n'
          '---\n\n'
          '\$\$a^2 + b^2 = c^2\$\$\n\n'
          'Only trailing prose ',
        );
        await tester.pump();

        expect(frontmatterPlusMathStream.settledPrefixBlockCount, 2);
        expect(find.textContaining('Also Hidden'), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(TexMath), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.text('Only trailing prose '), findsNothing);
        expect(tester.takeException(), isNull);

        // Also verify frontmatter-only settled + rich unsupported tail avoids empty top sliver.
        final StreamingMarkdownController richTailStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        addTearDown(richTailStream.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: richTailStream,
                  showFrontmatter: false,
                  padding: const EdgeInsets.fromLTRB(16.0, 24.0, 16.0, 16.0),
                ),
              ),
            ),
          ),
        );

        richTailStream.append(
          '---\n'
          'title: Hidden Only\n'
          '---\n\n'
          '> [!NOTE]\n'
          '> Trailing alert body.',
        );
        await tester.pump();

        expect(richTailStream.settledPrefixBlockCount, 1);
        expect(find.textContaining('Hidden Only'), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.text('Trailing alert body.'), findsOneWidget);
        expect(
          tester
              .widget<SliverMarkdownDocument>(
                find.byType(SliverMarkdownDocument),
              )
              .padding,
          // The bottom padding is drawn by the document notice sliver after
          // the payload slivers.
          const EdgeInsets.fromLTRB(16.0, 24.0, 16.0, 0.0),
        );
        expect(tester.takeException(), isNull);

        // Compare top-24 vs top-0 padding on the same hidden-frontmatter stream.
        final StreamingMarkdownController zeroTopStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        addTearDown(zeroTopStream.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: zeroTopStream,
                  showFrontmatter: false,
                  padding: const EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 16.0),
                ),
              ),
            ),
          ),
        );
        zeroTopStream.append(
          '---\n'
          'title: Secret Frontmatter\n'
          '---\n\n'
          'First visible paragraph ',
        );
        await tester.pump();
        final double heightWithoutTopPadding = tester
            .getRect(find.byType(MarkdownStreamingCanvasLeaf))
            .height;
        expect(heightWithTopPadding - heightWithoutTopPadding, 24.0);
      },
    );

    testWidgets(
      'MarkdownController preserves prefix memoization and block/anchor registrations across hybrid widget-tail transitions',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        final MarkdownController viewController = MarkdownController();
        addTearDown(stream.dispose);
        addTearDown(viewController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 320.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  markdownController: viewController,
                ),
              ),
            ),
          ),
        );

        stream.append(
          '# Intro {#intro}\n\n'
          '```mermaid\n'
          'flowchart LR\n'
          '  A[One] --> B[Two]\n'
          '```\n\n'
          'Active tail ',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 2);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsNWidgets(2));
        expect(find.byType(VectorGraphic), findsOneWidget);

        final Widget settledHeadingWidget = tester.widget(find.text('Intro'));
        final RenderObject settledMermaidRender = tester.renderObject(
          find.byType(VectorGraphic),
        );

        // Append tail content including multiple filler paragraphs and a tail heading anchor.
        final StringBuffer tailAppend = StringBuffer('more tokens.\n\n');
        for (int i = 0; i < 12; i++) {
          tailAppend.writeln('Filler tail paragraph $i for scrollability.\n');
        }
        tailAppend.writeln('## Tail Section {#tail-sec}\n\nTail bottom line.');
        stream.append(tailAppend.toString());
        await tester.pump();

        expect(
          identical(tester.widget(find.text('Intro')), settledHeadingWidget),
          isTrue,
        );
        expect(
          identical(
            tester.renderObject(find.byType(VectorGraphic)),
            settledMermaidRender,
          ),
          isTrue,
        );

        stream.finish();
        await tester.pump();

        final Future<bool> tailAnchorFuture = viewController.scrollToAnchor(
          'tail-sec',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await tailAnchorFuture, isTrue);
        expect(find.text('Tail Section'), findsOneWidget);

        final Future<bool> introAnchorFuture = viewController.scrollToAnchor(
          'intro',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await introAnchorFuture, isTrue);
        expect(find.text('Intro'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'mid-stream reference/footnote definitions resolving settled blocks in place and replaceText() on settled blocks refresh _StreamingBlockSlot without stale text',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        addTearDown(stream.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 600.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  delegates: MarkdownBuilderDelegates(
                    onTapLink: (String _, String? _) {},
                  ),
                ),
              ),
            ),
          ),
        );

        // Phase 1: settled paragraph with unresolved [docs] & [^1] + settled math + canvas tail.
        stream.append(
          'See [docs] and note[^1].\n\n'
          r'$$\alpha = 1$$'
          '\n\n'
          'Active tail ',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 2);
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.text('See [docs] and note[^1].'), findsOneWidget);
        final TexMath mathBefore = tester.widget<TexMath>(find.byType(TexMath));

        // replaceText() keeping settledPrefixBlockCount == 2 (hybridCanvasTail) must refresh both slots.
        stream.replaceText(
          'See [docs] and updated note[^1].\n\n'
          r'$$\beta = 2$$'
          '\n\n'
          'Active tail ',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 2);
        expect(find.text('See [docs] and updated note[^1].'), findsOneWidget);
        expect(find.text('See [docs] and note[^1].'), findsNothing);
        final TexMath mathAfterCanvasReplace = tester.widget<TexMath>(
          find.byType(TexMath),
        );
        expect(
          identical(mathAfterCanvasReplace.displayList, mathBefore.displayList),
          isFalse,
        );

        // Transition to hybridWidgetTail via inline math in active tail, then replaceText() settled blocks again.
        stream.append(r'with $z$.');
        await tester.pump();
        expect(stream.settledPrefixBlockCount, 2);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(SliverMarkdownDocument), findsNWidgets(2));

        stream.replaceText(
          'See [docs] now[^1].\n\n'
          r'$$\gamma = 3$$'
          '\n\n'
          r'Active tail with $z$.',
        );
        await tester.pump();

        expect(stream.settledPrefixBlockCount, 2);
        expect(find.text('See [docs] now[^1].'), findsOneWidget);
        final TexMath mathAfterWidgetReplace = tester
            .widgetList<TexMath>(find.byType(TexMath))
            .first;
        expect(
          identical(
            mathAfterWidgetReplace.displayList,
            mathAfterCanvasReplace.displayList,
          ),
          isFalse,
        );

        // Mid-stream reference + footnote definitions arrive: the settled
        // paragraph that reads them is resolved again in place, keeping its
        // block id and the settled prefix, and announced through the discard
        // pair, so its slot must show the resolved link & footnote marker at
        // once while the stream stays active. The tail paragraph that only
        // definitions follow settles too.
        final String settledParagraphId = stream.document.blocks.first.blockId;
        stream.append(
          '\n\n[docs]: https://example.com/docs\n[^1]: Resolved footnote body.',
        );
        await tester.pump();

        expect(stream.isFinished, isFalse);
        expect(stream.settledPrefixBlockCount, 3);
        expect(stream.document.blocks.first.blockId, settledParagraphId);
        expect(find.text('See [docs] now[^1].'), findsNothing);
        expect(find.textContaining('See docs now'), findsOneWidget);
        expect(find.textContaining('Resolved footnote body.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'swapping StreamingMarkdownController or toggling showFrontmatter clears stale SelectAll state cleanly',
      (WidgetTester tester) async {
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

        final StreamingMarkdownController firstStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        final StreamingMarkdownController secondStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        final FocusNode focusNode = FocusNode();
        addTearDown(firstStream.dispose);
        addTearDown(secondStream.dispose);
        addTearDown(focusNode.dispose);

        firstStream.append(
          '---\ntitle: Front\n---\n\nFirst stream body.\n\nSecond paragraph.',
        );
        secondStream.append('Second stream replacement.');

        StreamingMarkdownController activeStream = firstStream;
        bool showFrontmatter = true;
        late StateSetter rebuild;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuild = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 600.0,
                    height: 400.0,
                    child: MarkdownView.streaming(
                      controller: activeStream,
                      focusNode: focusNode,
                      showFrontmatter: showFrontmatter,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // Trigger SelectAll on firstStream with showFrontmatter: true.
        focusNode.requestFocus();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(copiedClipboard, contains('First stream body.'));

        // Toggle showFrontmatter -> stale SelectAll state must clear cleanly without crash.
        rebuild(() => showFrontmatter = false);
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Re-select all, then swap to secondStream -> stale SelectAll cleared cleanly.
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        rebuild(() => activeStream = secondStream);
        await tester.pump();

        copiedClipboard = null;
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(
          copiedClipboard == null ||
              !copiedClipboard!.contains('First stream body.'),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'document switching with nested SingleChildScrollView and Text.rich WidgetSpan avoids ConcurrentModificationError with and without active selection',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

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

        const String docA =
            '# Preset A\n\n'
            'Inline math \$x^2 + y^2\$ in rich text.\n\n'
            '```mermaid\n'
            'flowchart LR\n'
            '  A[Alpha] --> B[Bravo] --> C[Charlie] --> D[Delta] --> E[Echo]\n'
            '```\n\n'
            // An invalid diagram shows its source in a sideways scroll view.
            '```mermaid\n'
            'not_a_valid_diagram_header\n'
            '  A --> B\n'
            '```\n\n'
            '| Col 1 | Col 2 | Col 3 |\n'
            '| :--- | :--- | :--- |\n'
            '| Wide cell \$a^2\$ | Second cell alpha | Third cell beta |\n\n'
            '> [!NOTE]\n'
            '> Alert inside Preset A.';

        const String docB =
            '# Preset B\n\n'
            'Switched paragraph \$z^3\$ without crash.\n\n'
            '```dart\nfinal int cleanSwitch = 1;\n```';

        final FocusNode focusNode = FocusNode();
        addTearDown(focusNode.dispose);
        String currentDoc = docA;
        late StateSetter rebuild;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuild = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 280.0,
                    height: 500.0,
                    child: MarkdownView(
                      currentDoc,
                      options: const MarkdownOptions.extended(),
                      focusNode: focusNode,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        expect(find.byType(SingleChildScrollView), findsWidgets);
        expect(find.text('Preset A'), findsOneWidget);

        // 1. Switch without any active selection.
        rebuild(() => currentDoc = docB);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Preset B'), findsOneWidget);

        // Switch back to docA with nested table WidgetSpans.
        rebuild(() => currentDoc = docA);
        await tester.pump();
        expect(tester.takeException(), isNull);

        // 2. Activate SelectAll across nested SingleChildScrollView + Text.rich, then switch.
        focusNode.requestFocus();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        rebuild(() => currentDoc = docB);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Preset B'), findsOneWidget);

        copiedClipboard = null;
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(
          copiedClipboard == null || !copiedClipboard!.contains('Preset A'),
          isTrue,
        );

        // 3. Mouse drag selection over docA paragraph with WidgetSpan, then switch to docB.
        rebuild(() => currentDoc = docA);
        await tester.pump();
        final Offset start =
            tester.getRect(find.text('Preset A')).centerLeft +
            const Offset(2.0, 0.0);
        final Offset end =
            tester.getRect(find.text('Preset A')).centerRight -
            const Offset(2.0, 0.0);
        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(drag.removePointer);
        await drag.down(start);
        await tester.pump();
        await drag.moveTo(end);
        await tester.pump();
        await drag.up();
        await tester.pump();

        rebuild(() => currentDoc = docB);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Sliver leading scroll-offset batching and extent caching', () {
    RenderSliverMultiBoxAdaptor findMarkdownSliver(WidgetTester tester) {
      return tester.allRenderObjects
          .whereType<RenderSliverMultiBoxAdaptor>()
          .first;
    }

    void expectMonotonicChildLayoutOffsets(
      RenderSliverMultiBoxAdaptor sliver, {
      bool requireFirstIndexZero = false,
    }) {
      RenderBox? child = sliver.firstChild;
      expect(child, isNotNull);
      final SliverMultiBoxAdaptorParentData firstPd =
          child!.parentData! as SliverMultiBoxAdaptorParentData;
      if (requireFirstIndexZero) {
        expect(firstPd.index, 0);
        expect(firstPd.layoutOffset, 0.0);
      }
      double prevOffset = -1.0;
      int? prevIndex;
      while (child != null) {
        final SliverMultiBoxAdaptorParentData pd =
            child.parentData! as SliverMultiBoxAdaptorParentData;
        expect(pd.layoutOffset, isNotNull);
        expect(pd.layoutOffset!.isNaN, isFalse);
        expect(pd.layoutOffset!.isFinite, isTrue);
        expect(pd.layoutOffset!, greaterThanOrEqualTo(prevOffset));
        if (prevIndex != null) {
          expect(pd.index, prevIndex + 1);
        }
        prevIndex = pd.index;
        prevOffset = pd.layoutOffset!;
        child = sliver.childAfter(child);
      }
    }

    testWidgets(
      '500-section document survives deep scroll, width narrowing, and negative overscroll (-503.977, -2500, -5000) without exceeding RenderViewport cycles',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StringBuffer buf = StringBuffer('# 500-Section Stress\n\n');
        for (int i = 1; i <= 500; i++) {
          buf
            ..writeln('## Section $i {#section-$i}')
            ..writeln()
            ..writeln(
              'Paragraph $i exercises virtualized sliver layout with **bold**, '
              '_italic_, `block-$i`, inline math \$x_{$i} = ${i * 2}\$, and '
              'additional prose tokens that wrap onto many tall lines when the '
              'viewport narrows sharply.',
            )
            ..writeln();
        }
        final String stressDoc = buf.toString();
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        double viewportWidth = 1100.0;
        double viewportHeight = 700.0;
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: viewportWidth,
                    height: viewportHeight,
                    child: MarkdownView(
                      stressDoc,
                      options: const MarkdownOptions.extended(),
                      padding: const EdgeInsets.all(20.0),
                      physics: const BouncingScrollPhysics(),
                      cacheExtent: 2000.0,
                      scrollController: scrollController,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // Jump deep so blocks 0..15 are collected from the leading edge.
        scrollController.jumpTo(8500.0);
        await tester.pump();
        expect(find.text('500-Section Stress'), findsNothing);

        // Narrow width & shrink viewport height to 300px so blocks 0..15 grow
        // much taller than dead-reckoned layoutOffsets while cacheExtent stays 2000.
        rebuildHost(() {
          viewportWidth = 260.0;
          viewportHeight = 300.0;
        });
        await tester.pump();

        // Drive extreme negative overscroll directly from deep offset so
        // RenderSliverList batches leading children in bounded cycles without
        // exceeding RenderViewport.maxLayoutCycles.
        for (final double overscroll in <double>[-503.977, -2500.0, -5000.0]) {
          scrollController.jumpTo(9500.0);
          await tester.pump();
          scrollController.jumpTo(overscroll);
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expectMonotonicChildLayoutOffsets(findMarkdownSliver(tester));
        }

        // Now position near the top cache zone (blocks 0..15 taller than
        // dead-reckoned offsets) and drive negative overscroll + settle back
        // to index 0 with monotonic layoutOffsets.
        for (final double overscroll in <double>[-503.977, -2500.0, -5000.0]) {
          scrollController.jumpTo(9500.0);
          await tester.pump();
          scrollController.jumpTo(1200.0);
          await tester.pump();
          scrollController.jumpTo(overscroll);
          await tester.pump();
          expect(tester.takeException(), isNull);
          // Finish settling any residual positive correction back to block 0.
          while (scrollController.position.pixels > 0.0) {
            scrollController.jumpTo(0.0);
            await tester.pump();
            expect(tester.takeException(), isNull);
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final RenderSliverMultiBoxAdaptor sliver = findMarkdownSliver(tester);
          expectMonotonicChildLayoutOffsets(
            sliver,
            requireFirstIndexZero: true,
          );
          expect(find.text('500-Section Stress'), findsOneWidget);
        }

        // Real upward ballistic fling from near the top cache zone past 0.
        scrollController.jumpTo(1400.0);
        await tester.pump();
        await tester.fling(
          find.byType(CustomScrollView),
          const Offset(0.0, 2600.0),
          7500.0,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectMonotonicChildLayoutOffsets(
          findMarkdownSliver(tester),
          requireFirstIndexZero: true,
        );
      },
    );

    testWidgets(
      'short blocks (<20px tall) in top cache zone converge without RenderViewport cycle errors when scrolling back without negative overscroll',
      (WidgetTester tester) async {
        final StringBuffer buf = StringBuffer();
        for (int i = 0; i < 120; i++) {
          buf.writeln('Row $i\n');
        }
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownTheme(
                  data: const MarkdownThemeData.light(blockSpacing: 2.0),
                  child: MarkdownView(
                    buf.toString(),
                    padding: EdgeInsets.zero,
                    physics: const ClampingScrollPhysics(),
                    cacheExtent: 250.0,
                    scrollController: scrollController,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Scroll deep so >25 short (<20px) blocks above the cache zone are collected.
        scrollController.jumpTo(1400.0);
        await tester.pump();
        final RenderSliverMultiBoxAdaptor sliverDeep = findMarkdownSliver(
          tester,
        );
        final SliverMultiBoxAdaptorParentData deepFirst =
            sliverDeep.firstChild!.parentData!
                as SliverMultiBoxAdaptorParentData;
        expect(deepFirst.index, greaterThan(15));

        // Scroll back near top and directly to 0.0 without negative overscroll.
        scrollController.jumpTo(5.0);
        await tester.pump();
        expect(tester.takeException(), isNull);
        scrollController.jumpTo(0.0);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expectMonotonicChildLayoutOffsets(
          findMarkdownSliver(tester),
          requireFirstIndexZero: true,
        );
        expect(find.text('Row 0'), findsOneWidget);
      },
    );

    testWidgets(
      'zero-height leading blocks (HTML comments + blockSpacing: 0.0) prepend at scrollOffset == 0.0 without scrollOffsetCorrection == 0.0 failure',
      (WidgetTester tester) async {
        // Case A: all leading zero-height blocks plus positive body blocks.
        final StringBuffer buf = StringBuffer();
        for (int i = 0; i < 20; i++) {
          buf.writeln('<!-- leading zero block $i -->\n');
        }
        for (int i = 0; i < 60; i++) {
          buf.writeln('Visible paragraph #$i after zero-height comments.\n');
        }

        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownTheme(
                  data: const MarkdownThemeData.light(blockSpacing: 0.0),
                  child: MarkdownView(
                    buf.toString(),
                    padding: EdgeInsets.zero,
                    physics: const ClampingScrollPhysics(),
                    cacheExtent: 0.0,
                    scrollController: scrollController,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        scrollController.jumpTo(1200.0);
        await tester.pump();
        final RenderSliverMultiBoxAdaptor deepSliver = findMarkdownSliver(
          tester,
        );
        expect(
          (deepSliver.firstChild!.parentData!
                  as SliverMultiBoxAdaptorParentData)
              .index,
          greaterThan(20),
        );

        scrollController.jumpTo(0.0);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expectMonotonicChildLayoutOffsets(
          findMarkdownSliver(tester),
          requireFirstIndexZero: true,
        );
        expect(
          find.text('Visible paragraph #0 after zero-height comments.'),
          findsOneWidget,
        );

        // Case B: prepending strictly 0-height leading blocks when firstChild is already at layoutOffset 0.0.
        String toggledSource =
            'First block\n\nSecond block\n\nThird block\n\nTail block';
        late StateSetter rebuild;
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuild = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 600.0,
                    height: 300.0,
                    child: MarkdownTheme(
                      data: const MarkdownThemeData.light(blockSpacing: 0.0),
                      child: MarkdownView(
                        toggledSource,
                        padding: EdgeInsets.zero,
                        physics: const ClampingScrollPhysics(),
                        cacheExtent: 0.0,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        rebuild(() {
          toggledSource =
              '<!-- z0 -->\n\n<!-- z1 -->\n\n<!-- z2 -->\n\n'
              'First block\n\nSecond block\n\nThird block\n\nTail block';
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
        expectMonotonicChildLayoutOffsets(
          findMarkdownSliver(tester),
          requireFirstIndexZero: true,
        );
      },
    );

    testWidgets(
      'non-first SliverMarkdownDocument after 5000px leading sliver and shrinkWrap: true MarkdownView produce zero exceptions or NaN metrics',
      (WidgetTester tester) async {
        final StringBuffer buf = StringBuffer();
        for (int i = 0; i < 80; i++) {
          buf.writeln('Sliver body block #$i with **rich** content.\n');
        }
        final MarkdownDocument doc = const MarkdownEngine(
          defaultOptions: MarkdownOptions.gfm(),
        ).parse(buf.toString());
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: CustomScrollView(
                  controller: scrollController,
                  physics: const BouncingScrollPhysics(),
                  slivers: <Widget>[
                    const SliverToBoxAdapter(child: SizedBox(height: 5000.0)),
                    SliverMarkdownDocument(document: doc),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Scroll deep into the second sliver so its leading blocks collect.
        scrollController.jumpTo(7600.0);
        await tester.pump();
        expect(find.textContaining('Sliver body block #0'), findsNothing);

        // Cross back above the leading 5000px boundary and into negative overscroll.
        scrollController.jumpTo(4900.0);
        await tester.pump();
        expect(tester.takeException(), isNull);
        scrollController.jumpTo(-500.0);
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Verify shrinkWrap: true + BouncingScrollPhysics produces zero NaN geometry.
        final ScrollController shrinkController = ScrollController();
        addTearDown(shrinkController.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500.0,
                height: 350.0,
                child: MarkdownView(
                  buf.toString(),
                  shrinkWrap: true,
                  physics: const BouncingScrollPhysics(),
                  scrollController: shrinkController,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        shrinkController.jumpTo(600.0);
        await tester.pump();
        shrinkController.jumpTo(-300.0);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(shrinkController.position.maxScrollExtent.isNaN, isFalse);
      },
    );

    testWidgets(
      'visual continuity: visible block screen-Y stays within 0.5px of scroll delta across batched leading correction',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1200.0, 900.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final StringBuffer buf = StringBuffer();
        for (int i = 0; i < 120; i++) {
          buf.writeln(
            'Paragraph $i carries multiple descriptive words so narrowing '
            'from desktop width to mobile width increases line wrapping height '
            'substantially.',
          );
          buf.writeln();
        }
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        double width = 1000.0;
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: width,
                    height: 800.0,
                    child: MarkdownView(
                      buf.toString(),
                      padding: const EdgeInsets.all(20.0),
                      physics: const BouncingScrollPhysics(),
                      cacheExtent: 0.0,
                      scrollController: scrollController,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // Scroll past top blocks so blocks 0..k are unmounted at wide width.
        scrollController.jumpTo(320.0);
        await tester.pump();

        // Narrow viewport while staying scrolled at 320.0 (unmounted leading
        // blocks now have much larger wrapped height than dead-reckoned offset).
        rebuildHost(() => width = 280.0);
        await tester.pump();

        // Pick a visible paragraph near the top of the 800px viewport so after
        // a 360px upward scroll step it remains visible inside the viewport.
        String? anchorPrefix;
        double? topBefore;
        for (int i = 0; i < 120; i++) {
          final String needle = 'Paragraph $i carries';
          final Finder f = find.textContaining(needle);
          if (f.evaluate().isNotEmpty) {
            final double dy = tester.getTopLeft(f.first).dy;
            if (dy >= 0.0 && dy <= 300.0) {
              anchorPrefix = needle;
              topBefore = dy;
              break;
            }
          }
        }
        expect(anchorPrefix, isNotNull);
        expect(topBefore, isNotNull);

        // Scroll upward into negative overscroll/leading correction region so
        // RenderSliverList batches all taller leading blocks in one pass while
        // the anchor paragraph remains inside the 800px viewport.
        const double targetPixels = -40.0;
        final double expectedScreenDelta =
            scrollController.position.pixels - targetPixels;
        scrollController.jumpTo(targetPixels);
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Finder anchorFinder = find.textContaining(anchorPrefix!);
        expect(anchorFinder, findsOneWidget);
        final double topAfter = tester.getTopLeft(anchorFinder).dy;
        expect(
          (topAfter - topBefore! - expectedScreenDelta).abs(),
          lessThan(0.5),
        );
      },
    );
  });

  group('Keep-alive selection safety across offscreen mutations', () {
    testWidgets(
      'Studio repro: inline math, links, kbd, sub/sup, footnotes, and WidgetSpans survive SelectAll + drag, offscreen _keepAliveBucket scroll (>3000px), Light/Dark toggle, and source updates',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final StringBuffer docBuf = StringBuffer(
          '# Studio Selection Repro\n\n'
          'Top rich line with \$x_i = 2i\$, [Dart](https://dart.dev), '
          '<kbd>Cmd</kbd>, H~2~O, 2^3^, and note[^n1].\n\n'
          '```dart\nfinal int code = 42;\n```\n\n',
        );
        for (int i = 1; i <= 120; i++) {
          docBuf
            ..writeln('## Section $i')
            ..writeln()
            ..writeln(
              'Scrollable body $i with inline math \$y_$i = $i\$ and '
              '<kbd>K$i</kbd> plus [Link $i](https://example.com/$i).',
            )
            ..writeln();
        }
        docBuf.writeln('[^n1]: Footnote detail text.');

        String currentSource = docBuf.toString();
        bool isDark = false;
        final ScrollController scrollController = ScrollController();
        final FocusNode focusNode = FocusNode();
        addTearDown(scrollController.dispose);
        addTearDown(focusNode.dispose);
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 800.0,
                    height: 500.0,
                    child: MarkdownTheme(
                      data: isDark
                          ? const MarkdownThemeData.dark()
                          : const MarkdownThemeData.light(),
                      child: MarkdownView(
                        currentSource,
                        options: const MarkdownOptions.extended(),
                        scrollController: scrollController,
                        focusNode: focusNode,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // 1. Pointer drag selection on top rich line -> scroll >3000px into
        // _keepAliveBucket -> toggle theme & update source -> scroll back.
        final Finder topPara = find.textContaining('Top rich line');
        expect(topPara, findsOneWidget);
        final Rect topRect = tester.getRect(topPara);
        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(drag.removePointer);
        await drag.down(topRect.centerLeft + const Offset(4.0, 0.0));
        await tester.pump();
        await drag.moveTo(topRect.centerRight - const Offset(4.0, 0.0));
        await tester.pump();
        await drag.up();
        await tester.pump();
        expect(tester.takeException(), isNull);

        scrollController.jumpTo(3600.0);
        await tester.pump();
        rebuildHost(() => isDark = true);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        rebuildHost(() => isDark = false);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        scrollController.jumpTo(0.0);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        // 2. SelectAll -> scroll >3000px into _keepAliveBucket -> toggle theme
        // Light<->Dark and update source across multiple frames.
        focusNode.requestFocus();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        scrollController.jumpTo(3800.0);
        await tester.pump();
        rebuildHost(() => isDark = true);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        rebuildHost(() {
          isDark = false;
          currentSource = currentSource.replaceFirst(
            'Top rich line with',
            'Updated rich line with',
          );
        });
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        scrollController.jumpTo(0.0);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Updated rich line'), findsOneWidget);
      },
    );

    testWidgets(
      'copy order after deferred reorder preserves exact reading order for kept-alive WidgetSpan paragraphs',
      (WidgetTester tester) async {
        await tester.runAsync(MarkdownBuiltInRenderers.warmUp);
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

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

        final StringBuffer docBuf = StringBuffer(
          'before \$x^2\$ after\n\n'
          'before <kbd>K</kbd> after\n\n',
        );
        for (int i = 0; i < 120; i++) {
          docBuf.writeln(
            'Spacer paragraph #$i pushing kept-alive blocks offscreen.\n',
          );
        }

        double viewportWidth = 600.0;
        final ScrollController scrollController = ScrollController();
        final FocusNode focusNode = FocusNode();
        addTearDown(scrollController.dispose);
        addTearDown(focusNode.dispose);
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: viewportWidth,
                    height: 360.0,
                    child: MarkdownView(
                      docBuf.toString(),
                      options: const MarkdownOptions.extended(),
                      scrollController: scrollController,
                      focusNode: focusNode,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // Select across both "before $x^2$ after" and "before <kbd>K</kbd> after".
        final Finder firstRich = find.byWidgetPredicate(
          (Widget w) =>
              w is MarkdownRichText &&
              w.textSpan != null &&
              w.textSpan!.toPlainText().contains('before') &&
              w.textSpan!.toPlainText().contains('after'),
        );
        expect(firstRich, findsNWidgets(2));
        final Rect firstRect = tester.getRect(firstRich.first);
        final Rect secondRect = tester.getRect(firstRich.at(1));
        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(drag.removePointer);
        await drag.down(firstRect.centerLeft + const Offset(2.0, 0.0));
        await tester.pump();
        await drag.moveTo(secondRect.centerRight - const Offset(2.0, 0.0));
        await tester.pump();
        await drag.up();
        await tester.pump();

        // Capture kept-alive RenderParagraph objects for the selected WidgetSpan
        // paragraphs while still mounted.
        final List<RenderParagraph> keptParagraphs = tester
            .renderObjectList<RenderParagraph>(
              find.byWidgetPredicate(
                (Widget w) =>
                    w is RichText && w.text.toPlainText().contains('before'),
              ),
            )
            .toList(growable: false);
        expect(keptParagraphs, isNotEmpty);

        // Scroll offscreen (>3000px into _keepAliveBucket), dirty the kept-alive
        // paragraphs via width change + explicit markNeedsLayout while offscreen.
        scrollController.jumpTo(3600.0);
        await tester.pump();
        for (final RenderParagraph ro in keptParagraphs) {
          ro.markNeedsLayout();
        }
        rebuildHost(() => viewportWidth = 420.0);
        await tester.pump();
        await tester.pump();

        // Scroll back on-screen and copy WITHOUT another pointer drag.
        scrollController.jumpTo(0.0);
        await tester.pump();
        await tester.pump();

        focusNode.requestFocus();
        await tester.pump();
        copiedClipboard = null;
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(copiedClipboard, isNotNull);

        final int firstBefore = copiedClipboard!.indexOf('before');
        final int firstAfter = copiedClipboard!.indexOf('after');
        expect(firstBefore, greaterThanOrEqualTo(0));
        expect(firstAfter, greaterThan(firstBefore));

        final int secondBefore = copiedClipboard!.indexOf('before', firstAfter);
        final int kIdx = copiedClipboard!.indexOf('K', secondBefore);
        final int secondAfter = copiedClipboard!.indexOf('after', secondBefore);
        expect(secondBefore, greaterThan(firstAfter));
        expect(kIdx, greaterThan(secondBefore));
        expect(secondAfter, greaterThan(kIdx));
      },
    );

    testWidgets(
      'FastMarkdownText (useLeafRenderBox: true and false) kept-alive mutation, SelectAll, and SelectionContainer.disabled badges stay non-selectable',
      (WidgetTester tester) async {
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

        final ScrollController scrollController = ScrollController();
        final FocusNode focusNode = FocusNode();
        addTearDown(scrollController.dispose);
        addTearDown(focusNode.dispose);

        bool mutated = false;
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 600.0,
                    height: 360.0,
                    child: SelectionArea(
                      focusNode: focusNode,
                      child: CustomScrollView(
                        controller: scrollController,
                        slivers: <Widget>[
                          SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (BuildContext context, int index) {
                                final SelectionRegistrar? registrar =
                                    SelectionContainer.maybeOf(context);
                                if (index == 0) {
                                  return Row(
                                    children: <Widget>[
                                      Expanded(
                                        child: FastMarkdownText(
                                          span: TextSpan(
                                            text: mutated
                                                ? 'Leaf mutated paragraph'
                                                : 'Leaf initial paragraph',
                                          ),
                                          plainText: mutated
                                              ? 'Leaf mutated paragraph'
                                              : 'Leaf initial paragraph',
                                          effectiveStyle: const TextStyle(
                                            fontSize: 16.0,
                                          ),
                                          resolvedTextAlign: TextAlign.start,
                                          resolvedTextDirection:
                                              TextDirection.ltr,
                                          resolvedTextScaler:
                                              TextScaler.noScaling,
                                          selectionRegistrar: registrar,
                                          selectionColor: Colors.blue,
                                          useLeafRenderBox: true,
                                        ),
                                      ),
                                      const SelectionContainer.disabled(
                                        child: Text('CHROME-BADGE'),
                                      ),
                                    ],
                                  );
                                }
                                if (index == 1) {
                                  return FastMarkdownText(
                                    span: TextSpan(
                                      text: mutated
                                          ? 'Rich mutated link paragraph'
                                          : 'Rich initial link paragraph',
                                    ),
                                    plainText: mutated
                                        ? 'Rich mutated link paragraph'
                                        : 'Rich initial link paragraph',
                                    effectiveStyle: const TextStyle(
                                      fontSize: 16.0,
                                    ),
                                    resolvedTextAlign: TextAlign.start,
                                    resolvedTextDirection: TextDirection.ltr,
                                    resolvedTextScaler: TextScaler.noScaling,
                                    selectionRegistrar: registrar,
                                    selectionColor: Colors.blue,
                                    useLeafRenderBox: false,
                                  );
                                }
                                return SizedBox(
                                  height: 60.0,
                                  child: Text('Filler item $index'),
                                );
                              },
                              childCount: 80,
                              addAutomaticKeepAlives: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // SelectAll, scroll top FastMarkdownText items offscreen (>3000px),
        // mutate them while kept-alive, scroll back, and re-copy.
        focusNode.requestFocus();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(copiedClipboard, contains('Leaf initial paragraph'));
        expect(copiedClipboard, contains('Rich initial link paragraph'));
        expect(copiedClipboard, isNot(contains('CHROME-BADGE')));

        scrollController.jumpTo(3500.0);
        await tester.pump();
        rebuildHost(() => mutated = true);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        scrollController.jumpTo(0.0);
        await tester.pump();
        await tester.pump();
        Actions.invoke(
          focusNode.context!,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
        await tester.pump();
        copiedClipboard = null;
        Actions.invoke(focusNode.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(copiedClipboard, contains('Leaf mutated paragraph'));
        expect(copiedClipboard, contains('Rich mutated link paragraph'));
        expect(copiedClipboard, isNot(contains('CHROME-BADGE')));
      },
    );

    testWidgets(
      'streaming canvas preserves drag selection on macOS right-click inside selection and selects word outside',
      (WidgetTester tester) async {
        SelectedContent? currentSelection;
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        final FocusNode focusNode = FocusNode();
        addTearDown(stream.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800.0,
                height: 300.0,
                child: SelectionArea(
                  focusNode: focusNode,
                  onSelectionChanged: (SelectedContent? content) {
                    currentSelection = content;
                  },
                  child: MarkdownView.streaming(
                    controller: stream,
                    selectable: true,
                  ),
                ),
              ),
            ),
          ),
        );

        stream.append(
          'prefix alpha beta gamma suffix\n\nSecond streaming block.',
        );
        await tester.pump();

        final Finder canvasFinder = find.byType(MarkdownStreamingCanvasLeaf);
        expect(canvasFinder, findsOneWidget);
        final Rect canvasRect = tester.getRect(canvasFinder);
        final double lineCenterY = canvasRect.top + 12.0;
        final Offset alphaStart = Offset(
          canvasRect.left + 7 * 16.0 + 4.0,
          lineCenterY,
        );
        final Offset betaCenter = Offset(
          canvasRect.left + 15 * 16.0,
          lineCenterY,
        );
        final Offset gammaEnd = Offset(
          canvasRect.left + 23 * 16.0 - 2.0,
          lineCenterY,
        );
        final Offset suffixCenter = Offset(
          canvasRect.left + 27 * 16.0,
          lineCenterY,
        );

        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(drag.removePointer);
        await drag.down(alphaStart);
        await tester.pump();
        await drag.moveTo(gammaEnd);
        await tester.pump();
        await drag.up();
        await tester.pump();

        expect(currentSelection?.plainText, 'alpha beta gamma');

        // Right-click inside selection preserves full drag selection and shows toolbar.
        final TestGesture rightClickInside = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        addTearDown(rightClickInside.removePointer);
        await rightClickInside.down(betaCenter);
        await tester.pump();
        await rightClickInside.up();
        await tester.pump();

        expect(currentSelection?.plainText, 'alpha beta gamma');
        expect(find.text('Copy'), findsOneWidget);

        // Right-click outside selection selects clicked word 'suffix'.
        final TestGesture rightClickOutside = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        addTearDown(rightClickOutside.removePointer);
        await rightClickOutside.down(suffixCenter);
        await tester.pump();
        await rightClickOutside.up();
        await tester.pump();

        expect(currentSelection?.plainText, 'suffix');
      },
      variant: const TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.macOS,
      }),
    );
  });

  group('MarkdownRenderOptions.followStreamEnd', () {
    String buildParagraphs(int count, {String prefix = 'Paragraph'}) {
      final StringBuffer sb = StringBuffer();
      for (int i = 0; i < count; i++) {
        sb.writeln(
          '$prefix $i with enough prose to occupy a full line inside a compact '
          'scrollable Markdown viewport.\n',
        );
      }
      return sb.toString();
    }

    // Mutation: re-parsing in didUpdateWidget when renderOptions changes,
    // omitting followStreamEnd from MarkdownRenderOptions.==/hashCode, or
    // failing to activate following when followStreamEnd toggles false -> true
    // on a mounted MarkdownView.
    testWidgets(
      'MarkdownRenderOptions value semantics, zero-reparse toggle, and false -> true activation on mounted MarkdownView',
      (WidgetTester tester) async {
        const MarkdownRenderOptions defaultOpts = MarkdownRenderOptions();
        expect(defaultOpts.followStreamEnd, isFalse);
        const MarkdownRenderOptions enabledOpts = MarkdownRenderOptions(
          followStreamEnd: true,
        );
        expect(defaultOpts.copyWith(followStreamEnd: true), enabledOpts);
        expect(enabledOpts.copyWith(), enabledOpts);
        expect(defaultOpts == enabledOpts, isFalse);
        expect(defaultOpts.hashCode == enabledOpts.hashCode, isFalse);
        expect(enabledOpts.toString(), contains('followStreamEnd: true'));

        final MarkdownController mdCtrl = MarkdownController();
        final ScrollController scrollCtrl = ScrollController();
        addTearDown(mdCtrl.dispose);
        addTearDown(scrollCtrl.dispose);

        MarkdownRenderOptions activeOptions = const MarkdownRenderOptions();
        late StateSetter rebuildHost;
        final String source = buildParagraphs(30);

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (BuildContext _, StateSetter setState) {
              rebuildHost = setState;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 500.0,
                    height: 260.0,
                    child: MarkdownView(
                      source,
                      controller: mdCtrl,
                      scrollController: scrollCtrl,
                      renderOptions: activeOptions,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(mdCtrl.parseCount, 1);
        expect(scrollCtrl.position.maxScrollExtent, greaterThan(0.0));
        expect(scrollCtrl.offset, 0.0);

        // Toggling followStreamEnd false -> true must not re-parse and must
        // immediately jump the mounted view to maxScrollExtent.
        rebuildHost(() {
          activeOptions = const MarkdownRenderOptions(followStreamEnd: true);
        });
        await tester.pumpAndSettle();

        expect(mdCtrl.parseCount, 1);
        expect(scrollCtrl.offset, scrollCtrl.position.maxScrollExtent);

        // Toggling back true -> false keeps parseCount unchanged.
        rebuildHost(() {
          activeOptions = const MarkdownRenderOptions();
        });
        await tester.pumpAndSettle();
        expect(mdCtrl.parseCount, 1);
      },
    );

    // Mutation: defaulting followStreamEnd to true, wiring followStreamEnd only
    // on SliverMarkdownDocument (breaking canvasFull and hybridCanvasTail), or
    // failing to keep following across hybridWidgetTail -> finish() widgetFull.
    testWidgets(
      'MarkdownView.streaming defaults to offset 0.0 and follows maxScrollExtent across canvasFull, hybridCanvasTail, hybridWidgetTail, and finish()',
      (WidgetTester tester) async {
        // Default followStreamEnd: false keeps scroll offset at 0.0.
        final StreamingMarkdownController defaultStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        final ScrollController defaultSc = ScrollController();
        addTearDown(defaultStream.dispose);
        addTearDown(defaultSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500.0,
                height: 260.0,
                child: MarkdownView.streaming(
                  controller: defaultStream,
                  scrollController: defaultSc,
                ),
              ),
            ),
          ),
        );
        for (int i = 0; i < 25; i++) {
          defaultStream.append(
            'Default paragraph $i with enough text to overflow the viewport.\n\n',
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(defaultSc.position.maxScrollExtent, greaterThan(0.0));
        expect(defaultSc.offset, 0.0);

        // (a) canvasFull mode: 25 prose paragraphs streamed incrementally.
        final StreamingMarkdownController canvasStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        final ScrollController canvasSc = ScrollController();
        addTearDown(canvasStream.dispose);
        addTearDown(canvasSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500.0,
                height: 260.0,
                child: MarkdownView.streaming(
                  controller: canvasStream,
                  scrollController: canvasSc,
                  renderOptions: const MarkdownRenderOptions(
                    followStreamEnd: true,
                  ),
                ),
              ),
            ),
          ),
        );
        for (int i = 0; i < 25; i++) {
          canvasStream.append(
            'Canvas paragraph $i streaming into the bottom of the view.\n\n',
          );
          await tester.pumpAndSettle();
        }
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(canvasSc.position.maxScrollExtent, greaterThan(0.0));
        expect(canvasSc.offset, canvasSc.position.maxScrollExtent);

        // (b) hybridCanvasTail mode: settled display math + 20 prose tail chunks.
        final StreamingMarkdownController hybridCanvasStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        final ScrollController hybridCanvasSc = ScrollController();
        addTearDown(hybridCanvasStream.dispose);
        addTearDown(hybridCanvasSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500.0,
                height: 260.0,
                child: MarkdownView.streaming(
                  controller: hybridCanvasStream,
                  scrollController: hybridCanvasSc,
                  renderOptions: const MarkdownRenderOptions(
                    followStreamEnd: true,
                  ),
                ),
              ),
            ),
          ),
        );
        hybridCanvasStream.append('\$\$\nx^2 + y^2 = z^2\n\$\$\n\n');
        await tester.pumpAndSettle();
        for (int i = 0; i < 20; i++) {
          hybridCanvasStream.append(
            'Hybrid canvas tail paragraph $i growing past viewport height.\n\n',
          );
          await tester.pumpAndSettle();
        }
        hybridCanvasStream.append('Trailing active sentence ');
        await tester.pumpAndSettle();
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(hybridCanvasSc.position.maxScrollExtent, greaterThan(0.0));
        expect(hybridCanvasSc.offset, hybridCanvasSc.position.maxScrollExtent);

        // (c) hybridWidgetTail -> finish() widgetFull transition.
        final StreamingMarkdownController hybridWidgetStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        final ScrollController hybridWidgetSc = ScrollController();
        addTearDown(hybridWidgetStream.dispose);
        addTearDown(hybridWidgetSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500.0,
                height: 260.0,
                child: MarkdownView.streaming(
                  controller: hybridWidgetStream,
                  scrollController: hybridWidgetSc,
                  renderOptions: const MarkdownRenderOptions(
                    followStreamEnd: true,
                  ),
                ),
              ),
            ),
          ),
        );
        hybridWidgetStream.append('> [!NOTE]\n> Settled alert block.\n\n');
        for (int i = 0; i < 16; i++) {
          hybridWidgetStream.append(
            'Rich stream paragraph $i filling vertical extent.\n\n',
          );
          await tester.pump();
        }
        hybridWidgetStream.append('> [!TIP]\n> Active trailing alert body.');
        await tester.pumpAndSettle();

        expect(find.byType(SliverMarkdownDocument), findsNWidgets(2));
        expect(hybridWidgetSc.position.maxScrollExtent, greaterThan(0.0));
        expect(hybridWidgetSc.offset, hybridWidgetSc.position.maxScrollExtent);

        hybridWidgetStream.finish();
        await tester.pumpAndSettle();
        expect(find.byType(SliverMarkdownDocument), findsOneWidget);
        expect(hybridWidgetSc.offset, hybridWidgetSc.position.maxScrollExtent);
      },
    );

    // Mutation: checking atEnd before upward motion (trapping slow -1px upward
    // scrolls inside the 2px band), failing to unpin on upward drag, forgetting
    // resetPin() on stream.reset(), or deleting notification.depth == 0 /
    // notification.metrics.axis == Axis.vertical in onMetricsNotification.
    testWidgets(
      'slow upward scroll inside 2px band unpins, downward scroll re-pins, stream.reset() re-pins, and nested/horizontal ScrollMetricsNotification is ignored',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        final ScrollController sc = ScrollController();
        addTearDown(stream.dispose);
        addTearDown(sc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 260.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  scrollController: sc,
                  renderOptions: const MarkdownRenderOptions(
                    followStreamEnd: true,
                  ),
                ),
              ),
            ),
          ),
        );

        final StringBuffer initial = StringBuffer();
        for (int i = 0; i < 20; i++) {
          initial.writeln('Stream line $i with prose content.\n');
        }
        initial.writeln(
          '```dart\n'
          'final String veryWideLine = "${'x' * 160}";\n'
          '```\n',
        );
        stream.append(initial.toString());
        await tester.pumpAndSettle();

        expect(sc.position.maxScrollExtent, greaterThan(0.0));
        expect(sc.offset, sc.position.maxScrollExtent);

        // Slow -1.0 px upward PointerScrollEvent stays within 2.0 px of
        // maxScrollExtent yet must immediately unpin followStreamEnd.
        final double pinnedBottom = sc.offset;
        final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(
          pointer.hover(tester.getCenter(find.byType(MarkdownView))),
        );
        await tester.sendEventToBinding(
          pointer.scroll(const Offset(0.0, -1.0)),
        );
        await tester.pump();
        expect(sc.offset, closeTo(pinnedBottom - 1.0, 0.01));

        stream.append('\nExtra chunk 1.\n\nExtra chunk 2.\n\nExtra chunk 3.\n');
        await tester.pumpAndSettle();
        expect(sc.offset, closeTo(pinnedBottom - 1.0, 0.01));
        expect(sc.offset, lessThan(sc.position.maxScrollExtent));

        // Scrolling back down to maxScrollExtent re-engages following.
        sc.jumpTo(sc.position.maxScrollExtent);
        await tester.pump();
        stream.append('\nRe-pinned chunk 1.\n\nRe-pinned chunk 2.\n');
        await tester.pumpAndSettle();
        expect(sc.offset, sc.position.maxScrollExtent);

        // Larger upward drag disengages following until stream.reset().
        final Finder outerVerticalScrollable = find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byWidgetPredicate(
            (Widget w) =>
                w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        await tester.drag(outerVerticalScrollable, const Offset(0.0, 150.0));
        await tester.pumpAndSettle();
        final double draggedUpOffset = sc.offset;
        expect(draggedUpOffset, lessThan(sc.position.maxScrollExtent - 2.0));

        stream.append('\nPaused 1.\n\nPaused 2.\n\nPaused 3.\n\nPaused 4.\n');
        await tester.pumpAndSettle();
        expect(sc.offset, closeTo(draggedUpOffset, 0.01));

        // stream.reset() restores pinned state for subsequent appends.
        stream.reset();
        await tester.pumpAndSettle();
        stream.append(buildParagraphs(20, prefix: 'Fresh'));
        await tester.pumpAndSettle();
        expect(sc.position.maxScrollExtent, greaterThan(0.0));
        expect(sc.offset, sc.position.maxScrollExtent);

        // Nested horizontal & nested vertical ScrollMetricsNotifications must
        // never trigger outer jumps (fails if depth == 0 check is removed).
        final ScrollController outerSc = ScrollController();
        final MarkdownStreamEndFollower nestedFollower =
            MarkdownStreamEndFollower();
        addTearDown(outerSc.dispose);
        addTearDown(nestedFollower.dispose);

        double innerHorizWidth = 200.0;
        double innerVertHeight = 100.0;
        late StateSetter rebuildNested;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300.0,
                height: 240.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildNested = setState;
                    return NotificationListener<ScrollMetricsNotification>(
                      onNotification: nestedFollower.onMetricsNotification,
                      child: SingleChildScrollView(
                        controller: outerSc,
                        child: Column(
                          children: <Widget>[
                            SizedBox(
                              width: 300.0,
                              height: 60.0,
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: SizedBox(
                                  width: innerHorizWidth,
                                  height: 40.0,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 300.0,
                              height: 80.0,
                              child: SingleChildScrollView(
                                child: SizedBox(
                                  width: 280.0,
                                  height: innerVertHeight,
                                ),
                              ),
                            ),
                            const SizedBox(height: 500.0),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        nestedFollower.attachController(outerSc);
        expect(outerSc.offset, 0.0);
        expect(outerSc.position.maxScrollExtent, greaterThan(0.0));

        rebuildNested(() {
          innerHorizWidth = 900.0;
        });
        await tester.pumpAndSettle();
        expect(outerSc.offset, 0.0);
        expect(nestedFollower.debugJumpCount, 0);

        rebuildNested(() {
          innerVertHeight = 450.0;
        });
        await tester.pumpAndSettle();
        expect(outerSc.offset, 0.0);
        expect(nestedFollower.debugJumpCount, 0);

        // Depth-0 horizontal ScrollMetricsNotification must also be ignored
        // (fails if metrics.axis == Axis.vertical check is removed).
        final ScrollController horizSc = ScrollController();
        final MarkdownStreamEndFollower horizFollower =
            MarkdownStreamEndFollower();
        addTearDown(horizSc.dispose);
        addTearDown(horizFollower.dispose);

        double horizContentWidth = 500.0;
        late StateSetter rebuildHoriz;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300.0,
                height: 120.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildHoriz = setState;
                    return NotificationListener<ScrollMetricsNotification>(
                      onNotification: horizFollower.onMetricsNotification,
                      child: SingleChildScrollView(
                        controller: horizSc,
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: horizContentWidth,
                          height: 100.0,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        horizFollower.attachController(horizSc);
        expect(horizSc.offset, 0.0);
        expect(horizSc.position.maxScrollExtent, greaterThan(0.0));

        rebuildHoriz(() {
          horizContentWidth = 1100.0;
        });
        await tester.pumpAndSettle();
        expect(horizSc.offset, 0.0);
        expect(horizFollower.debugJumpCount, 0);
      },
    );

    // Mutation: resetting _convergenceSteps = 0 when fromMetrics is true or
    // when an auto-jump already ran in the same frame, making the 8-step
    // convergence ceiling unreachable under oscillating layout extents.
    testWidgets(
      'oscillating maxScrollExtent during auto-jump terminates within the 8-step convergence cap',
      (WidgetTester tester) async {
        final ScrollController sc = ScrollController();
        final MarkdownStreamEndFollower follower = MarkdownStreamEndFollower();
        addTearDown(sc.dispose);
        addTearDown(follower.dispose);

        double extraHeight = 0.0;
        int growthSteps = 0;
        late StateSetter rebuildOsc;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300.0,
                height: 200.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildOsc = setState;
                    return NotificationListener<ScrollMetricsNotification>(
                      onNotification: follower.onMetricsNotification,
                      child: SingleChildScrollView(
                        controller: sc,
                        child: SizedBox(
                          width: 300.0,
                          height: 400.0 + extraHeight,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        sc.addListener(() {
          if (growthSteps < 20) {
            growthSteps++;
            rebuildOsc(() {
              extraHeight += 24.0;
            });
          }
        });

        follower.attachController(sc);
        follower.scheduleFollow();
        await tester.pumpAndSettle();

        expect(follower.debugJumpCount, 8);
        expect(growthSteps, lessThan(20));
      },
    );

    // Mutation: implementing followStreamEnd only inside _syncFromStream (fails
    // MarkdownView(data), MarkdownView.document, and standalone
    // SliverMarkdownDocument), omitting oldWidget.engine != widget.engine, or
    // dropping _schedulePostFrame(resetConvergence: false) in
    // _jumpToEndIfPinned.
    testWidgets(
      'followStreamEnd parity across MarkdownView(data), MarkdownView.document, standalone SliverMarkdownDocument, scrollable: false, and multi-block burst convergence',
      (WidgetTester tester) async {
        const MarkdownEngine engine = MarkdownEngine();
        final List<double> reachedMaxExtents = <double>[];

        // (a) MarkdownView(data)
        {
          final ScrollController sc = ScrollController();
          addTearDown(sc.dispose);
          String data = buildParagraphs(5, prefix: 'Parity');
          late StateSetter rebuild;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  height: 260.0,
                  child: StatefulBuilder(
                    builder: (BuildContext _, StateSetter setState) {
                      rebuild = setState;
                      return MarkdownView(
                        data,
                        engine: engine,
                        scrollController: sc,
                        renderOptions: const MarkdownRenderOptions(
                          followStreamEnd: true,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (int count = 10; count <= 25; count += 5) {
            rebuild(() => data = buildParagraphs(count, prefix: 'Parity'));
            await tester.pumpAndSettle();
            expect(sc.offset, sc.position.maxScrollExtent);
          }
          expect(sc.position.maxScrollExtent, greaterThan(0.0));
          reachedMaxExtents.add(sc.position.maxScrollExtent);

          // Scrolling up disengages, scrolling to bottom re-engages.
          sc.jumpTo(20.0);
          await tester.pump();
          rebuild(() => data = buildParagraphs(28, prefix: 'Parity'));
          await tester.pumpAndSettle();
          expect(sc.offset, 20.0);

          sc.jumpTo(sc.position.maxScrollExtent);
          await tester.pump();
          rebuild(() => data = buildParagraphs(30, prefix: 'Parity'));
          await tester.pumpAndSettle();
          expect(sc.offset, sc.position.maxScrollExtent);
        }

        // (a2) MarkdownView(data) engine swap with constant data (fails if
        // oldWidget.engine != widget.engine is omitted in didUpdateWidget).
        {
          const MarkdownEngine gfmEngine = MarkdownEngine(
            defaultOptions: MarkdownOptions.gfm(),
          );
          final StringBuffer fmOnlyBuf = StringBuffer('---\n');
          for (int i = 0; i < 25; i++) {
            fmOnlyBuf.writeln('entry_$i: value_$i\n');
          }
          fmOnlyBuf.writeln('---');
          final String fmOnlyData = fmOnlyBuf.toString();

          final ScrollController sc = ScrollController();
          addTearDown(sc.dispose);
          MarkdownEngine activeEngine = gfmEngine;
          late StateSetter rebuild;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  height: 260.0,
                  child: StatefulBuilder(
                    builder: (BuildContext _, StateSetter setState) {
                      rebuild = setState;
                      return MarkdownView(
                        fmOnlyData,
                        engine: activeEngine,
                        scrollController: sc,
                        showFrontmatter: false,
                        renderOptions: const MarkdownRenderOptions(
                          followStreamEnd: true,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(sc.position.maxScrollExtent, greaterThan(0.0));
          expect(sc.offset, sc.position.maxScrollExtent);

          // Unpin by scrolling upward.
          sc.jumpTo(20.0);
          await tester.pump();
          expect(sc.offset, 20.0);

          // Swap to the default engine (frontmatter: true): with
          // showFrontmatter: false, visible blocks drop to 0 and resetPin()
          // runs.
          rebuild(() => activeEngine = engine);
          await tester.pumpAndSettle();
          expect(sc.hasClients, isFalse);

          // Swap back to the GFM engine (frontmatter: false): visible blocks
          // reappear and the reset follower pins to maxScrollExtent.
          rebuild(() => activeEngine = gfmEngine);
          await tester.pumpAndSettle();
          expect(sc.hasClients, isTrue);
          expect(sc.position.maxScrollExtent, greaterThan(0.0));
          expect(sc.offset, sc.position.maxScrollExtent);
        }

        // (b) MarkdownView.document
        {
          final ScrollController sc = ScrollController();
          addTearDown(sc.dispose);
          MarkdownDocument doc = engine.parse(
            buildParagraphs(5, prefix: 'Parity'),
          );
          late StateSetter rebuild;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  height: 260.0,
                  child: StatefulBuilder(
                    builder: (BuildContext _, StateSetter setState) {
                      rebuild = setState;
                      return MarkdownView.document(
                        document: doc,
                        scrollController: sc,
                        renderOptions: const MarkdownRenderOptions(
                          followStreamEnd: true,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (int count = 10; count <= 25; count += 5) {
            rebuild(
              () =>
                  doc = engine.parse(buildParagraphs(count, prefix: 'Parity')),
            );
            await tester.pumpAndSettle();
            expect(sc.offset, sc.position.maxScrollExtent);
          }
          reachedMaxExtents.add(sc.position.maxScrollExtent);
        }

        // (c) Standalone SliverMarkdownDocument
        {
          final ScrollController sc = ScrollController();
          addTearDown(sc.dispose);
          MarkdownDocument doc = engine.parse(
            buildParagraphs(5, prefix: 'Parity'),
          );
          late StateSetter rebuild;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  height: 260.0,
                  child: StatefulBuilder(
                    builder: (BuildContext _, StateSetter setState) {
                      rebuild = setState;
                      return CustomScrollView(
                        controller: sc,
                        slivers: <Widget>[
                          SliverMarkdownDocument(
                            document: doc,
                            renderOptions: const MarkdownRenderOptions(
                              followStreamEnd: true,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (int count = 10; count <= 25; count += 5) {
            rebuild(
              () =>
                  doc = engine.parse(buildParagraphs(count, prefix: 'Parity')),
            );
            await tester.pumpAndSettle();
            expect(sc.offset, sc.position.maxScrollExtent);
          }
          reachedMaxExtents.add(sc.position.maxScrollExtent);
        }

        expect(reachedMaxExtents[1], closeTo(reachedMaxExtents[0], 0.01));
        expect(reachedMaxExtents[2], closeTo(reachedMaxExtents[0], 0.01));

        // (d) Non-scrolling safety: scrollable: false with followStreamEnd: true.
        final StreamingMarkdownController nonScrollStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.extended(),
            );
        addTearDown(nonScrollStream.dispose);
        nonScrollStream.append(buildParagraphs(5, prefix: 'Static'));

        final SemanticsHandle nonScrollSemantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: MarkdownView.streaming(
                    controller: nonScrollStream,
                    scrollable: false,
                    renderOptions: const MarkdownRenderOptions(
                      followStreamEnd: true,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
          expect(find.bySemanticsLabel(RegExp('Static 4')), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          nonScrollSemantics.dispose();
        }

        // (e) Single burst of 20 short + 5 tall blocks in standalone
        // SliverMarkdownDocument converges to the mounted final block.
        final StringBuffer burstBuf = StringBuffer();
        for (int i = 0; i < 20; i++) {
          burstBuf.writeln('Short burst $i\n');
        }
        for (int i = 0; i < 5; i++) {
          burstBuf.writeln('```text');
          for (int line = 0; line < 10; line++) {
            burstBuf.writeln(
              i == 4 && line == 9
                  ? 'FINAL_TALL_BLOCK_SENTINEL'
                  : 'Tall block $i line $line',
            );
          }
          burstBuf.writeln('```\n');
        }
        final MarkdownDocument burstDoc = engine.parse(burstBuf.toString());
        final ScrollController burstSc = ScrollController();
        addTearDown(burstSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 260.0,
                child: CustomScrollView(
                  controller: burstSc,
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: burstDoc,
                      renderOptions: const MarkdownRenderOptions(
                        followStreamEnd: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(burstSc.position.maxScrollExtent, greaterThan(0.0));
        expect(burstSc.offset, burstSc.position.maxScrollExtent);
        expect(
          find.textContaining('FINAL_TALL_BLOCK_SENTINEL'),
          findsOneWidget,
        );

        // (f) Direct MarkdownStreamEndFollower convergence on 20 short + 5 tall
        // SliverList items without NotificationListener or sliver callbacks
        // (fails if _schedulePostFrame(resetConvergence: false) is dropped).
        final ScrollController directSc = ScrollController();
        final MarkdownStreamEndFollower directFollower =
            MarkdownStreamEndFollower();
        addTearDown(directSc.dispose);
        addTearDown(directFollower.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300.0,
                height: 260.0,
                child: CustomScrollView(
                  controller: directSc,
                  slivers: <Widget>[
                    SliverList(
                      delegate: SliverChildBuilderDelegate((
                        BuildContext _,
                        int index,
                      ) {
                        final bool isTall = index >= 20;
                        return SizedBox(
                          height: isTall ? 220.0 : 24.0,
                          child: Text(
                            index == 24
                                ? 'FOLLOWER_CONVERGENCE_END'
                                : 'Item $index',
                          ),
                        );
                      }, childCount: 25),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        directFollower.attachController(directSc);
        directFollower.scheduleFollow();
        await tester.pumpAndSettle();

        expect(directSc.position.maxScrollExtent, greaterThan(0.0));
        expect(directSc.offset, directSc.position.maxScrollExtent);
        expect(find.text('FOLLOWER_CONVERGENCE_END'), findsOneWidget);
      },
    );

    // Mutation: returning early on blocks.isEmpty before follower wiring in
    // _SliverMarkdownDocumentState.build, omitting showFrontmatter in
    // didUpdateWidget, or failing to reset _lastReportedScrollExtent on shrink
    // in _RenderMarkdownSliverList.performLayout.
    testWidgets(
      'standalone SliverMarkdownDocument survives empty->controller/physics swap, empty->non-empty mount, showFrontmatter toggle, and shrink-then-async-Mermaid growth',
      (WidgetTester tester) async {
        const MarkdownEngine engine = MarkdownEngine();
        final MarkdownDocument emptyDoc = const MarkdownDocument(source: '');
        final MarkdownDocument initialDoc = engine.parse(
          buildParagraphs(12, prefix: 'Init'),
        );
        final MarkdownDocument grownDoc = engine.parse(
          buildParagraphs(25, prefix: 'Grown'),
        );

        // 1. Non-empty -> empty -> swap controller & physics -> non-empty.
        final ScrollController sc1 = ScrollController();
        final ScrollController sc2 = ScrollController();
        addTearDown(sc1.dispose);
        addTearDown(sc2.dispose);

        MarkdownDocument activeDoc = initialDoc;
        ScrollController activeSc = sc1;
        ScrollPhysics activePhysics = const ClampingScrollPhysics();
        late StateSetter rebuildSwap;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildSwap = setState;
                    return CustomScrollView(
                      controller: activeSc,
                      physics: activePhysics,
                      slivers: <Widget>[
                        SliverMarkdownDocument(
                          document: activeDoc,
                          renderOptions: const MarkdownRenderOptions(
                            followStreamEnd: true,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(sc1.offset, sc1.position.maxScrollExtent);

        rebuildSwap(() => activeDoc = emptyDoc);
        await tester.pumpAndSettle();

        rebuildSwap(() {
          activeSc = sc2;
          activePhysics = const BouncingScrollPhysics();
        });
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        rebuildSwap(() => activeDoc = grownDoc);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(sc2.position.maxScrollExtent, greaterThan(0.0));
        expect(sc2.offset, sc2.position.maxScrollExtent);

        // 2. Mount empty -> update to 25 blocks + toggle showFrontmatter.
        final ScrollController sc3 = ScrollController();
        addTearDown(sc3.dispose);
        MarkdownDocument doc3 = emptyDoc;
        bool showFm = false;
        late StateSetter rebuildEmptyMount;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildEmptyMount = setState;
                    return CustomScrollView(
                      controller: sc3,
                      slivers: <Widget>[
                        SliverMarkdownDocument(
                          document: doc3,
                          showFrontmatter: showFm,
                          renderOptions: const MarkdownRenderOptions(
                            followStreamEnd: true,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        rebuildEmptyMount(() => doc3 = grownDoc);
        await tester.pumpAndSettle();
        expect(sc3.position.maxScrollExtent, greaterThan(0.0));
        expect(sc3.offset, sc3.position.maxScrollExtent);

        final MarkdownDocument fmDoc = engine.parse(
          '---\ntitle: Meta\n---\n\n${buildParagraphs(18, prefix: 'FmBody')}',
        );
        rebuildEmptyMount(() {
          doc3 = fmDoc;
          showFm = false;
        });
        await tester.pumpAndSettle();
        final double extentWithoutFm = sc3.position.maxScrollExtent;
        expect(sc3.offset, extentWithoutFm);

        rebuildEmptyMount(() => showFm = true);
        await tester.pumpAndSettle();
        expect(sc3.position.maxScrollExtent, greaterThan(extentWithoutFm));
        expect(sc3.offset, sc3.position.maxScrollExtent);

        // 3. Shrink from tall document (> 1000px) to shorter document ending in
        // an async Mermaid diagram whose expansion remains below the old peak.
        MarkdownBuiltInRenderers.clearCaches();
        await MarkdownBuiltInRenderers.dispose();
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
        addTearDown(() async {
          MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        final MarkdownDocument tallDoc = engine.parse(
          buildParagraphs(50, prefix: 'TallPeak'),
        );
        final MarkdownDocument shortWithMermaid = engine.parse(
          '${buildParagraphs(8, prefix: 'ShortTail')}'
          '```mermaid\n'
          'flowchart TD\n'
          '  S1[One] --> S2[Two] --> S3[Three] --> S4[Four] --> S5[Five]\n'
          '```\n',
        );
        final ScrollController shrinkSc = ScrollController();
        addTearDown(shrinkSc.dispose);
        MarkdownDocument shrinkDoc = tallDoc;
        late StateSetter rebuildShrink;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildShrink = setState;
                    return CustomScrollView(
                      controller: shrinkSc,
                      slivers: <Widget>[
                        SliverMarkdownDocument(
                          document: shrinkDoc,
                          renderOptions: const MarkdownRenderOptions(
                            followStreamEnd: true,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final double tallExtent = shrinkSc.position.maxScrollExtent;
        expect(tallExtent, greaterThan(800.0));
        expect(shrinkSc.offset, tallExtent);

        rebuildShrink(() => shrinkDoc = shortWithMermaid);
        await tester.pump();
        await tester.pump();
        await tester.pump();
        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        final double beforeMermaidMax = shrinkSc.position.maxScrollExtent;
        expect(beforeMermaidMax, lessThan(tallExtent));

        for (int step = 0; step < 400; step++) {
          if (find.byType(VectorGraphic).evaluate().isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(
          shrinkSc.position.maxScrollExtent,
          greaterThan(beforeMermaidMax),
        );
        expect(shrinkSc.position.maxScrollExtent, lessThan(tallExtent));
        expect(shrinkSc.offset, shrinkSc.position.maxScrollExtent);
      },
    );

    // Mutation: skipping scheduleFollow() on position/controller change in
    // _SliverMarkdownDocumentState._syncStandaloneFollower or
    // _MarkdownViewState._syncFollowStreamEnd, or leaving _lastObservedPixels
    // stale across attachPosition/attachController in
    // MarkdownStreamEndFollower.
    testWidgets(
      'swapping ScrollController on mounted non-empty standalone SliverMarkdownDocument and MarkdownView re-attaches follower, resets observed pixels, and follows appended content',
      (WidgetTester tester) async {
        const MarkdownEngine engine = MarkdownEngine();
        final MarkdownDocument initialDoc = engine.parse(
          buildParagraphs(25, prefix: 'SwapInit'),
        );
        final MarkdownDocument appendedDoc = engine.parse(
          buildParagraphs(35, prefix: 'SwapAppend'),
        );

        // (a) Standalone SliverMarkdownDocument: mount non-empty, swap
        // CustomScrollView controller, append content.
        final ScrollController sc1 = ScrollController();
        final ScrollController sc2 = _FreshPositionScrollController();
        addTearDown(sc1.dispose);
        addTearDown(sc2.dispose);

        MarkdownDocument activeDoc = initialDoc;
        ScrollController activeSc = sc1;
        late StateSetter rebuildSliver;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildSliver = setState;
                    return CustomScrollView(
                      controller: activeSc,
                      slivers: <Widget>[
                        SliverMarkdownDocument(
                          document: activeDoc,
                          renderOptions: const MarkdownRenderOptions(
                            followStreamEnd: true,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(sc1.position.maxScrollExtent, greaterThan(0.0));
        expect(sc1.offset, sc1.position.maxScrollExtent);

        rebuildSliver(() => activeSc = sc2);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final double swappedExtent = sc2.position.maxScrollExtent;
        expect(swappedExtent, greaterThan(0.0));
        expect(sc2.offset, swappedExtent);

        rebuildSliver(() => activeDoc = appendedDoc);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(sc2.position.maxScrollExtent, greaterThan(swappedExtent));
        expect(sc2.offset, sc2.position.maxScrollExtent);

        // (b) MarkdownView.document parity: mount non-empty, swap controller,
        // append content.
        final ScrollController mvSc1 = ScrollController();
        final ScrollController mvSc2 = _FreshPositionScrollController();
        addTearDown(mvSc1.dispose);
        addTearDown(mvSc2.dispose);

        MarkdownDocument mvDoc = initialDoc;
        ScrollController mvActiveSc = mvSc1;
        late StateSetter rebuildView;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildView = setState;
                    return MarkdownView.document(
                      document: mvDoc,
                      scrollController: mvActiveSc,
                      renderOptions: const MarkdownRenderOptions(
                        followStreamEnd: true,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(mvSc1.position.maxScrollExtent, greaterThan(0.0));
        expect(mvSc1.offset, mvSc1.position.maxScrollExtent);

        rebuildView(() => mvActiveSc = mvSc2);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final double mvSwappedExtent = mvSc2.position.maxScrollExtent;
        expect(mvSwappedExtent, greaterThan(0.0));
        expect(mvSc2.offset, mvSwappedExtent);

        rebuildView(() => mvDoc = appendedDoc);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(mvSc2.position.maxScrollExtent, greaterThan(mvSwappedExtent));
        expect(mvSc2.offset, mvSc2.position.maxScrollExtent);

        // (c) Re-attaching MarkdownStreamEndFollower to a fresh position
        // without content dimensions (during build) or to an unattached
        // controller resets _lastObservedPixels so a downward scroll from 0.0
        // does not falsely unpin.
        final MarkdownStreamEndFollower posFollower =
            MarkdownStreamEndFollower();
        final ScrollController posSc1 = ScrollController();
        final ScrollController posSc2 = _FreshPositionScrollController();
        addTearDown(posSc1.dispose);
        addTearDown(posSc2.dispose);
        ScrollController activePosSc = posSc1;
        late StateSetter rebuildPosSwap;

        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 300.0,
                  height: 260.0,
                  child: StatefulBuilder(
                    builder: (BuildContext _, StateSetter setState) {
                      rebuildPosSwap = setState;
                      return CustomScrollView(
                        controller: activePosSc,
                        slivers: <Widget>[
                          SliverToBoxAdapter(
                            child: Builder(
                              builder: (BuildContext ctx) {
                                posFollower.attachPosition(
                                  Scrollable.of(ctx).position,
                                );
                                return const SizedBox(height: 1200.0);
                              },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          posSc1.jumpTo(posSc1.position.maxScrollExtent);
          await tester.pump();
          expect(posFollower.isPinnedToEnd, isTrue);

          rebuildPosSwap(() => activePosSc = posSc2);
          await tester.pump();
          expect(posSc2.offset, 0.0);
          expect(posFollower.isPinnedToEnd, isTrue);

          posSc2.jumpTo(50.0);
          await tester.pump();
          expect(posFollower.isPinnedToEnd, isTrue);
        } finally {
          posFollower.dispose();
        }

        final ScrollController ctrlSc1 = ScrollController();
        final ScrollController ctrlSc2 = _FreshPositionScrollController();
        final MarkdownStreamEndFollower ctrlFollower =
            MarkdownStreamEndFollower();
        addTearDown(ctrlSc1.dispose);
        addTearDown(ctrlSc2.dispose);
        addTearDown(ctrlFollower.dispose);
        ScrollController activeCtrlSc = ctrlSc1;
        late StateSetter rebuildCtrlSwap;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300.0,
                height: 260.0,
                child: StatefulBuilder(
                  builder: (BuildContext _, StateSetter setState) {
                    rebuildCtrlSwap = setState;
                    return CustomScrollView(
                      controller: activeCtrlSc,
                      slivers: const <Widget>[
                        SliverToBoxAdapter(child: SizedBox(height: 1200.0)),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        ctrlFollower.attachController(ctrlSc1);
        ctrlSc1.jumpTo(ctrlSc1.position.maxScrollExtent);
        await tester.pump();
        expect(ctrlFollower.isPinnedToEnd, isTrue);

        ctrlFollower.attachController(ctrlSc2);
        rebuildCtrlSwap(() => activeCtrlSc = ctrlSc2);
        await tester.pump();
        expect(ctrlSc2.offset, 0.0);
        expect(ctrlFollower.isPinnedToEnd, isTrue);

        ctrlSc2.jumpTo(50.0);
        await tester.pump();
        expect(ctrlFollower.isPinnedToEnd, isTrue);
      },
    );

    // Mutation: omitting ScrollMetricsNotification handling in MarkdownView or
    // _onScrollExtentIncreased in _RenderMarkdownSliverList when an async
    // trailing Mermaid diagram expands height after compile completes.
    testWidgets(
      'async trailing Mermaid diagram height expansion while pinned scrolls to updated maxScrollExtent in MarkdownView.streaming and standalone SliverMarkdownDocument',
      (WidgetTester tester) async {
        MarkdownBuiltInRenderers.clearCaches();
        await MarkdownBuiltInRenderers.dispose();
        MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
        addTearDown(() async {
          MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
          MarkdownBuiltInRenderers.clearCaches();
          await MarkdownBuiltInRenderers.dispose();
        });

        const String mermaidTail =
            '```mermaid\n'
            'flowchart TD\n'
            '  M1[Alpha] --> M2[Bravo] --> M3[Charlie] --> M4[Delta] --> M5[Echo]\n'
            '```\n';

        // 1. MarkdownView.streaming
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: const MarkdownOptions.extended(),
        );
        final ScrollController streamSc = ScrollController();
        addTearDown(stream.dispose);
        addTearDown(streamSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  scrollController: streamSc,
                  renderOptions: const MarkdownRenderOptions(
                    followStreamEnd: true,
                  ),
                ),
              ),
            ),
          ),
        );

        stream.append(
          '${buildParagraphs(15, prefix: 'StreamMermaid')}$mermaidTail',
        );
        stream.finish();
        await tester.pump();
        await tester.pump();
        await tester.pump();

        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        final double streamBeforeMax = streamSc.position.maxScrollExtent;
        expect(streamSc.offset, streamBeforeMax);

        for (int step = 0; step < 400; step++) {
          if (find.byType(VectorGraphic).evaluate().isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(streamSc.position.maxScrollExtent, greaterThan(streamBeforeMax));
        expect(streamSc.offset, streamSc.position.maxScrollExtent);

        // 2. Standalone SliverMarkdownDocument (fresh diagram code for cold compile)
        MarkdownBuiltInRenderers.clearCaches();
        const MarkdownEngine engine = MarkdownEngine();
        final MarkdownDocument standaloneDoc = engine.parse(
          '${buildParagraphs(15, prefix: 'SliverMermaid')}'
          '```mermaid\n'
          'flowchart TD\n'
          '  N1[One] --> N2[Two] --> N3[Three] --> N4[Four] --> N5[Five]\n'
          '```\n',
        );
        final ScrollController sliverSc = ScrollController();
        addTearDown(sliverSc.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 480.0,
                height: 260.0,
                child: CustomScrollView(
                  controller: sliverSc,
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: standaloneDoc,
                      renderOptions: const MarkdownRenderOptions(
                        followStreamEnd: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();

        expect(find.text('Mermaid diagram preview'), findsOneWidget);
        final double sliverBeforeMax = sliverSc.position.maxScrollExtent;
        expect(sliverSc.offset, sliverBeforeMax);

        for (int step = 0; step < 400; step++) {
          if (find.byType(VectorGraphic).evaluate().isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byType(VectorGraphic), findsOneWidget);
        expect(sliverSc.position.maxScrollExtent, greaterThan(sliverBeforeMax));
        expect(sliverSc.offset, sliverSc.position.maxScrollExtent);
      },
    );
  });

  group('Streamed documents with floats', () {
    Widget streamingView(StreamingMarkdownController stream) =>
        MarkdownView.streaming(
          key: const ValueKey<String>('stream'),
          controller: stream,
          theme: _floatTheme(),
          selectable: false,
        );

    // Mutation: resolve the stream mode without the float host check (the
    // settled host is a slice above a canvas or widget tail).
    testWidgets(
      'a stream whose settled prefix holds a float host lays every block out '
      'in one widget-built flow on every append, the paragraph after the host '
      'wraps beside the float, and finish() equals the widget view',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: _floatOptions,
        );
        addTearDown(stream.dispose);
        await _pumpFloatView(tester, streamingView(stream));

        stream.append('${_floatImg('left', 200, 400)}Host.\n\n');
        stream.append('Next aaa ');
        await tester.pump();
        expect(stream.settledPrefixBlockCount, 1);
        final List<String> tokens = <String>[
          'bbbb ',
          'cccc ',
          'ddd eee ffff gggg.',
          '\n\nThird aaa bbbb ',
          'cccc ddd.',
          '\n\nFourth aaa.',
        ];
        for (int i = 0; i <= tokens.length; i++) {
          final String how = 'append $i';
          _expectOneWidgetFlow(tester, how);
          expect(tester.takeException(), isNull, reason: how);
          final Rect float = _placedFloats(tester).single;
          expect(float, const Rect.fromLTWH(0.0, 0.0, 200.0, 400.0));
          final ({Rect box, List<double> starts, bool receives}) next =
              _flowLeaf(tester, 'Next aaa')!;
          expect(next.receives, isTrue, reason: how);
          expect(next.starts.first, closeTo(220.0, 0.5), reason: how);
          if (i < tokens.length) {
            stream.append(tokens[i]);
            await tester.pump();
          }
        }

        stream.finish();
        await tester.pump();
        expect(tester.takeException(), isNull);
        const List<String> texts = <String>[
          'Host.',
          'Next aaa',
          'Third aaa',
          'Fourth aaa',
        ];
        final Map<String, ({Rect box, List<double> starts, bool receives})>
        streamed = <String, ({Rect box, List<double> starts, bool receives})>{
          for (final String text in texts) text: _flowLeaf(tester, text)!,
        };
        final List<Rect> streamedFloats = _placedFloats(tester);

        await _pumpFloatView(
          tester,
          MarkdownView.document(
            key: const ValueKey<String>('document'),
            document: stream.currentDocument,
            theme: _floatTheme(),
            selectable: false,
          ),
        );
        expect(_placedFloats(tester), streamedFloats);
        for (final String text in texts) {
          final ({Rect box, List<double> starts, bool receives}) built =
              _flowLeaf(tester, text)!;
          // The rows sit where the document's rows sit and lay their lines
          // out alike; the box of the last row's text may reach down to the
          // float its row contains.
          expect(streamed[text]!.box.topLeft, built.box.topLeft, reason: text);
          expect(streamed[text]!.starts, built.starts, reason: text);
          expect(streamed[text]!.receives, built.receives, reason: text);
        }
        expect(streamed['Third aaa']!.receives, isTrue);
        expect(streamed['Fourth aaa']!.receives, isTrue);
      },
    );

    // Mutation: resolve the stream mode on any float host in the document
    // (a host in the tail ends the hybrid mode before it settles).
    testWidgets(
      'a stream whose only float host is in the unsettled tail keeps its '
      'hybrid mode until the host settles',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: _floatOptions,
        );
        addTearDown(stream.dispose);
        await _pumpFloatView(tester, streamingView(stream));

        stream.append('Lead aaa.\n\nMore lead.\n\n');
        stream.append('${_floatImg('left', 200, 400)}Host ');
        await tester.pump();
        expect(stream.settledPrefixBlockCount, 2);
        for (final String token in <String>['aaa ', 'bbbb.']) {
          final List<SliverMarkdownDocument> slivers = tester
              .widgetList<SliverMarkdownDocument>(
                find.byType(SliverMarkdownDocument),
              )
              .toList();
          expect(slivers, hasLength(2), reason: token);
          expect(slivers.first.endBlockIndex, 2, reason: token);
          expect(slivers.last.startBlockIndex, 2, reason: token);
          expect(_placedFloats(tester), hasLength(1), reason: token);
          stream.append(token);
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        stream.append('\n\nAfter aaa bbbb.');
        await tester.pump();
        expect(stream.settledPrefixBlockCount, 3);
        _expectOneWidgetFlow(tester, 'settled host');
        final ({Rect box, List<double> starts, bool receives}) after =
            _flowLeaf(tester, 'After aaa')!;
        expect(after.receives, isTrue);
        expect(after.starts.first, closeTo(220.0, 0.5));
      },
    );

    // Mutations: keep the slivers when a block starts hosting a float with
    // no other change (the list's row does not contain its float); reuse a
    // block's slot when its row's float facts change (the list built
    // without them receives floats).
    testWidgets(
      'a streamed block that starts hosting a float is laid out in the flow '
      'at once, and the blocks after it wrap beside the float',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: _floatOptions,
        );
        addTearDown(stream.dispose);
        final ValueNotifier<Set<String>> decorated = ValueNotifier<Set<String>>(
          const <String>{},
        );
        addTearDown(decorated.dispose);
        // Decorations keep the stream on its widget-built paths.
        await _pumpFloatView(
          tester,
          MarkdownView.streaming(
            key: const ValueKey<String>('decorated stream'),
            controller: stream,
            theme: _floatTheme(),
            selectable: false,
            blockDecorations: MarkdownBlockDecorations(
              blockIds: decorated,
              painter: _noDecoration,
            ),
          ),
        );

        stream.append('- Item aaa bbbb ');
        await tester.pump();
        _expectOneWidgetFlow(tester, 'plain item');
        expect(_placedFloats(tester), isEmpty);

        stream.append('${_floatImg('left', 200, 800)} more');
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(stream.currentDocument.blocks, hasLength(1));
        _expectOneWidgetFlow(tester, 'host item');
        final Rect float = _placedFloats(tester).single;
        final ScrollPosition position = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(position.maxScrollExtent, closeTo(float.bottom - 600.0, 0.5));

        stream.append('\n\nNext aaa bbbb.');
        await tester.pump();
        expect(tester.takeException(), isNull);
        final ({Rect box, List<double> starts, bool receives}) next = _flowLeaf(
          tester,
          'Next aaa',
        )!;
        expect(next.receives, isTrue);
        expect(next.starts.first, closeTo(float.right + 20.0, 0.5));
      },
    );

    // Mutation: draw a one-block stream on the canvas without the canvas
    // checks of its block.
    testWidgets('a one-block stream whose block hosts a float never mounts the '
        'streaming canvas', (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: _floatOptions,
      );
      addTearDown(stream.dispose);
      await _pumpFloatView(tester, streamingView(stream));

      final String block =
          '<p>${_floatImg('right', 200, 100)}</p> text aaa bbbb';
      for (int end = 1; end <= block.length; end += 7) {
        stream.append(
          block.substring(end - 1, math.min(end + 6, block.length)),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
      }
      expect(stream.currentDocument.blocks, hasLength(1));
      expect(_placedFloats(tester), hasLength(1));
      stream.finish();
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
      expect(_placedFloats(tester), hasLength(1));
    });
  });
}

final class _FreshPositionScrollController extends ScrollController {
  _FreshPositionScrollController() : super(keepScrollOffset: false);

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return ScrollPositionWithSingleContext(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
    );
  }
}
