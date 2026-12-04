import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlFragmentParseCount, debugResetHtmlFragmentParseCount;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;

String _resolveRepoRoot() {
  if (File('corpus/github/manifest.json').existsSync()) {
    return Directory.current.path;
  }
  final Directory upTwo = Directory.current.parent.parent;
  if (File('${upTwo.path}/corpus/github/manifest.json').existsSync()) {
    return upTwo.path;
  }
  throw StateError(
    'Unable to locate repository root from ${Directory.current.path}.',
  );
}

String _readGithubFixture(String fileName) {
  final String root = _resolveRepoRoot();
  return File('$root/corpus/github/inputs/$fileName').readAsStringSync();
}

void main() {
  setUp(debugResetHtmlFragmentParseCount);

  group('Flutter core HTML block model', () {
    testWidgets('An HTML-block rebuild runs zero fragment parses', (
      WidgetTester tester,
    ) async {
      // Mutations that must fail this test:
      // (a) Calling parseHtmlBlockFragment directly inside _buildHtmlBlockFallback
      //     on every widget build.
      // (b) Re-tokenizing empty/fallback HTML blocks (<!-- comment --> or
      //     40-deep <div>) on rebuild.
      // (c) Breaking contentIdentity cache sharing across HtmlBlockNode.shiftSpan.
      final String deepFallback =
          '<div>${'<div>' * 39}Deep fallback${'</div>' * 40}';
      final String filler = List<String>.generate(
        20,
        (int i) => 'Trailing filler paragraph $i.',
      ).join('\n\n');
      final String baseDoc =
          'Prose\n\n'
          '<table><tr><td>A</td></tr></table>\n\n'
          '<details open><summary>S</summary><p>B</p></details>\n\n'
          '<!-- comment -->\n\n'
          '$deepFallback\n\n'
          '$filler\n';
      final String editedDoc = 'Prose edited${baseDoc.substring(5)}';

      void expectHtmlBlocksRendered() {
        expect(find.text('A'), findsOneWidget);
        expect(find.text('S'), findsOneWidget);
        expect(find.text('B'), findsOneWidget);
        expect(find.text('Deep fallback'), findsOneWidget);
      }

      // 1. MarkdownView(scrollable: true): theme toggle, parent rebuild,
      // scroll, and offset-0 keystroke edit (shiftSpan) all run 0 parses.
      {
        debugResetHtmlFragmentParseCount();
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        Widget buildScrollableView({
          required String data,
          required MarkdownThemeData theme,
          required int rebuildTick,
        }) {
          return MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: Column(
                  children: <Widget>[
                    Text('tick:$rebuildTick'),
                    Expanded(
                      child: MarkdownView(
                        data,
                        selectable: false,
                        scrollController: scrollController,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildScrollableView(
            data: baseDoc,
            theme: const MarkdownThemeData.light(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 4);
        expectHtmlBlocksRendered();

        debugResetHtmlFragmentParseCount();
        await tester.pumpWidget(
          buildScrollableView(
            data: baseDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildScrollableView(
            data: baseDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 1,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        scrollController.jumpTo(120.0);
        await tester.pump();
        scrollController.jumpTo(0.0);
        await tester.pump();
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildScrollableView(
            data: editedDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 2,
          ),
        );
        expect(find.text('Prose edited'), findsOneWidget);
        expectHtmlBlocksRendered();
        expect(debugHtmlFragmentParseCount, 0);
      }

      // 2. MarkdownView(scrollable: false): theme toggle, parent rebuild, and
      // offset-0 keystroke edit (shiftSpan) all run 0 parses.
      {
        debugResetHtmlFragmentParseCount();

        Widget buildNonScrollableView({
          required String data,
          required MarkdownThemeData theme,
          required int rebuildTick,
        }) {
          return MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownTheme(
                  data: theme,
                  child: Column(
                    children: <Widget>[
                      Text('tick:$rebuildTick'),
                      MarkdownView(data, scrollable: false, selectable: false),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildNonScrollableView(
            data: baseDoc,
            theme: const MarkdownThemeData.light(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 4);
        expectHtmlBlocksRendered();

        debugResetHtmlFragmentParseCount();
        await tester.pumpWidget(
          buildNonScrollableView(
            data: baseDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildNonScrollableView(
            data: baseDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 1,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildNonScrollableView(
            data: editedDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 2,
          ),
        );
        expect(find.text('Prose edited'), findsOneWidget);
        expectHtmlBlocksRendered();
        expect(debugHtmlFragmentParseCount, 0);
      }

      // 3. SliverMarkdownDocument: theme toggle, parent rebuild, scroll, and
      // offset-0 incremental shiftSpan edit all run 0 parses.
      {
        debugResetHtmlFragmentParseCount();
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser incremental =
            IncrementalMarkdownParser();
        final MarkdownDocument initialDoc = engine.parse(baseDoc);
        final MarkdownDocument shiftedDoc = incremental
            .parseIncremental(editedDoc, previousDocument: initialDoc)
            .document;
        expect(debugHtmlFragmentParseCount, 0);

        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        Widget buildSliverView({
          required MarkdownDocument doc,
          required MarkdownThemeData theme,
          required int rebuildTick,
        }) {
          return MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: CustomScrollView(
                  controller: scrollController,
                  slivers: <Widget>[
                    SliverToBoxAdapter(child: Text('tick:$rebuildTick')),
                    SliverMarkdownDocument(document: doc),
                  ],
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildSliverView(
            doc: initialDoc,
            theme: const MarkdownThemeData.light(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 4);
        expectHtmlBlocksRendered();

        debugResetHtmlFragmentParseCount();
        await tester.pumpWidget(
          buildSliverView(
            doc: initialDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildSliverView(
            doc: initialDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 1,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        scrollController.jumpTo(120.0);
        await tester.pump();
        scrollController.jumpTo(0.0);
        await tester.pump();
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildSliverView(
            doc: shiftedDoc,
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 2,
          ),
        );
        expect(find.text('Prose edited'), findsOneWidget);
        expectHtmlBlocksRendered();
        expect(debugHtmlFragmentParseCount, 0);
      }

      // 4. MarkdownView.streaming: mid-stream append to trailing prose after
      // HTML blocks settle, plus theme toggle, parent rebuild, and scroll
      // after finish() all run 0 parses.
      {
        debugResetHtmlFragmentParseCount();
        final StreamingMarkdownController streamCtrl =
            StreamingMarkdownController(
              options: const MarkdownOptions(
                detailsBlocks: false,
                figureBlocks: false,
                alignedBlocks: false,
              ),
            );
        addTearDown(streamCtrl.dispose);
        final ScrollController scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final String settledHtmlPart =
            'Prose\n\n'
            '<table><tr><td>A</td></tr></table>\n\n'
            '<details open><summary>S</summary><p>B</p></details>\n\n'
            '<!-- comment -->\n\n'
            '$deepFallback\n\n'
            'Trailing ';
        streamCtrl.append(settledHtmlPart);
        expect(
          streamCtrl.settledBlocks.whereType<HtmlBlockNode>(),
          hasLength(4),
        );

        Widget buildStreamingView({
          required MarkdownThemeData theme,
          required int rebuildTick,
        }) {
          return MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: Column(
                  children: <Widget>[
                    Text('tick:$rebuildTick'),
                    Expanded(
                      child: MarkdownView.streaming(
                        controller: streamCtrl,
                        selectable: false,
                        scrollController: scrollController,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildStreamingView(
            theme: const MarkdownThemeData.light(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 4);
        expectHtmlBlocksRendered();

        debugResetHtmlFragmentParseCount();
        streamCtrl.append('streamed prose');
        await tester.pump();
        expect(
          streamCtrl.currentDocument.blocks.last.toPlainText(),
          'Trailing streamed prose',
        );
        expect(debugHtmlFragmentParseCount, 0);

        streamCtrl.append('\n\n$filler\n');
        streamCtrl.finish();
        await tester.pump();
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildStreamingView(
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 0,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        await tester.pumpWidget(
          buildStreamingView(
            theme: const MarkdownThemeData.dark(),
            rebuildTick: 1,
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);

        scrollController.jumpTo(120.0);
        await tester.pump();
        scrollController.jumpTo(0.0);
        await tester.pump();
        expect(debugHtmlFragmentParseCount, 0);
      }

      // 5. Pre-reading HtmlBlockNode.resolvedBlocks before mounting
      // MarkdownView.document records 4 parses up front and 0 during mount.
      {
        debugResetHtmlFragmentParseCount();
        final MarkdownDocument preDoc = const MarkdownEngine().parse(baseDoc);
        for (final HtmlBlockNode h
            in preDoc.blocks.whereType<HtmlBlockNode>()) {
          h.resolvedBlocks;
        }
        expect(debugHtmlFragmentParseCount, 4);

        debugResetHtmlFragmentParseCount();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(document: preDoc, selectable: false),
            ),
          ),
        );
        expect(debugHtmlFragmentParseCount, 0);
        expectHtmlBlocksRendered();
      }
    });

    testWidgets(
      'preserves exact cbf0758 top-level HTML table caption style, 6px '
      'spacing, and <a id> cell anchor attachment',
      (WidgetTester tester) async {
        // Mutation that must fail this test: Emitting top-level <caption> as
        // an AlignedBlockNode(ParagraphNode) (changes font size to 1.0x, color
        // to theme.foreground, spacing to theme.blockSpacing 16.0, and moves
        // the 'tbl' anchor onto the caption instead of the table cell).
        const String doc =
            '<a id="tbl">\n<table><caption>Widget <strong>Summary</strong></caption>'
            '<tr><th>Element</th></tr><tr><td>A</td></tr></table>\n</a>';
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: SingleChildScrollView(
                  child: MarkdownView(
                    doc,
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
        expect(tester.takeException(), isNull);

        final Finder captionFinder = find.byWidgetPredicate(
          (Widget w) =>
              w is Text &&
              w.textSpan != null &&
              w.textSpan!.toPlainText() == 'Widget Summary',
        );
        expect(captionFinder, findsOneWidget);
        final Text captionWidget = tester.widget<Text>(captionFinder);
        expect(captionWidget.textAlign, TextAlign.center);
        expect(
          captionWidget.style?.fontSize,
          closeTo(theme.fontSize * 0.9, 0.01),
        );
        expect(captionWidget.style?.color, theme.muted);

        final Finder tableFinder = find.byType(Table);
        expect(tableFinder, findsOneWidget);
        final double captionToTableGap =
            tester.getTopLeft(tableFinder).dy -
            tester.getBottomLeft(captionFinder).dy;
        expect(captionToTableGap, closeTo(6.0, 0.01));

        final Finder anchorFinder = find.byWidgetPredicate(
          (Widget w) => w is MarkdownAnchorTarget && w.slugs.contains('tbl'),
        );
        expect(anchorFinder, findsOneWidget);
        expect(
          find.descendant(of: tableFinder, matching: anchorFinder),
          findsOneWidget,
        );
        expect(
          await controller.scrollToAnchor('tbl', duration: Duration.zero),
          isTrue,
        );
      },
    );

    testWidgets(
      'matches cbf0758 widget output on EOF unclosed <code>/<pre> and '
      'maxHtmlInlines: 1',
      (WidgetTester tester) async {
        // Mutation that must fail this test: Tokenizing untrimmed rawHtml
        // instead of rawHtml.trim() inside parseHtmlBlockFragment.
        const MarkdownThemeData theme = MarkdownThemeData.light();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: MarkdownView(
                  '<p><code>foo',
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        expect(find.text('foo'), findsOneWidget);
        expect(find.text('foo\n'), findsNothing);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: MarkdownView(
                  '<pre>code',
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        // Header badge ('code') + code block body ('code', without trailing '\n').
        expect(find.text('code'), findsNWidgets(2));
        expect(find.text('code\n'), findsNothing);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: MarkdownView(
                  '  <p>a</p>\n',
                  options: MarkdownOptions(
                    budgets: MarkdownBudgets(maxHtmlInlines: 1),
                  ),
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        final Finder aFinder = find.text('a');
        expect(aFinder, findsOneWidget);
        final Text aWidget = tester.widget<Text>(aFinder);
        expect(aWidget.style?.color, theme.foreground);
      },
    );

    testWidgets(
      'renders corpus/github HTML core-model fixtures identically across '
      'MarkdownView, SliverMarkdownDocument, and MarkdownView.streaming',
      (WidgetTester tester) async {
        // Mutation that must fail this test: Ignoring document.options.effectiveBudgets
        // or dropping single-pass fallbackPlainText under default maxHtmlBlockDepth: 32.
        const MarkdownThemeData theme = MarkdownThemeData.light();
        const MarkdownEngine engine = MarkdownEngine();

        final String entitiesFixture = _readGithubFixture(
          'html-named-entities-full.md',
        );
        final String preFixture = _readGithubFixture(
          'html-pre-leading-newline.md',
        );
        final String olFixture = _readGithubFixture(
          'html-ol-start-leading-digits.md',
        );
        final String tableFixture = _readGithubFixture(
          'html-table-structure-and-rows.md',
        );
        final String deepFixture = _readGithubFixture(
          'html-deep-fragment-cap.md',
        );

        Future<void> pumpAcrossAllViews(
          String source, {
          MarkdownOptions options = const MarkdownOptions(),
          required void Function(String viewLabel) verify,
        }) async {
          // 1. MarkdownView
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: theme,
                  child: MarkdownView(
                    source,
                    options: options,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          verify('MarkdownView');

          // 2. SliverMarkdownDocument
          final MarkdownDocument doc = engine.parse(source, options: options);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: theme,
                  child: CustomScrollView(
                    slivers: <Widget>[SliverMarkdownDocument(document: doc)],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          verify('SliverMarkdownDocument');

          // 3. MarkdownView.streaming
          final StreamingMarkdownController ctrl = StreamingMarkdownController(
            options: options,
          );
          addTearDown(ctrl.dispose);
          ctrl.append(source);
          ctrl.finish();
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: theme,
                  child: MarkdownView.streaming(
                    controller: ctrl,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          verify('MarkdownView.streaming');
        }

        await pumpAcrossAllViews(
          entitiesFixture,
          verify: (String label) {
            expect(find.text('♥ ✓ — ∳'), findsOneWidget, reason: label);
            expect(
              find.text('Named entity title'),
              findsOneWidget,
              reason: label,
            );
          },
        );

        await pumpAcrossAllViews(
          preFixture,
          verify: (String label) {
            expect(
              find.text('line one\nline two'),
              findsOneWidget,
              reason: label,
            );
            expect(find.text('void main() {}'), findsOneWidget, reason: label);
          },
        );

        await pumpAcrossAllViews(
          olFixture,
          verify: (String label) {
            expect(find.text('3.'), findsOneWidget, reason: label);
            expect(find.text('-2.'), findsOneWidget, reason: label);
          },
        );

        await pumpAcrossAllViews(
          tableFixture,
          options: const MarkdownOptions(
            budgets: MarkdownBudgets(maxHtmlTableRows: 600),
          ),
          verify: (String label) {
            final Finder capFinder = find.text('Latency Summary');
            expect(capFinder, findsOneWidget, reason: label);
            final Text capText = tester.widget<Text>(capFinder);
            expect(
              capText.style?.fontSize,
              closeTo(theme.fontSize * 0.9, 0.01),
              reason: label,
            );
            expect(capText.style?.color, theme.muted, reason: label);
            expect(find.text('Row 505'), findsOneWidget, reason: label);
          },
        );

        await pumpAcrossAllViews(
          deepFixture,
          verify: (String label) {
            final Finder fallbackFinder = find.text(
              'Deeply nested HTML block content past 32 levels',
            );
            expect(fallbackFinder, findsOneWidget, reason: label);
            final Text fallbackText = tester.widget<Text>(fallbackFinder);
            expect(fallbackText.style?.color, theme.muted, reason: label);
          },
        );

        await pumpAcrossAllViews(
          deepFixture,
          options: const MarkdownOptions(
            budgets: MarkdownBudgets(maxHtmlBlockDepth: 48),
          ),
          verify: (String label) {
            final Finder paraFinder = find.text(
              'Deeply nested HTML block content past 32 levels',
            );
            expect(paraFinder, findsOneWidget, reason: label);
            final Text paraText = tester.widget<Text>(paraFinder);
            expect(paraText.style?.color, theme.foreground, reason: label);
          },
        );
      },
    );
  });
}
