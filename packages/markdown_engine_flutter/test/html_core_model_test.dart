import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ContainerLayer, PaintingContext, RenderSliverList, SemanticsNode;
import 'package:flutter/semantics.dart' show SemanticsData, SemanticsRole;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show TableCellNode, TableNode, TextNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlFragmentParseCount, debugResetHtmlFragmentParseCount;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownHorizontalOverflowBox,
        MarkdownParagraphLeaf,
        RenderHorizontalOverflowBox,
        RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineControlKind, InlineControlScope, InlineRunControl;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownAnchorTarget;
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show MarkdownListBullet;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, isCanvasSupportedBlock;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, MarkdownTableCell, RenderMarkdownTable;

base class _SpyCanvas implements Canvas {
  final List<({Rect rect, Color color, PaintingStyle style})> rects =
      <({Rect rect, Color color, PaintingStyle style})>[];
  final List<({RRect rrect, Color color, PaintingStyle style})> rrects =
      <({RRect rrect, Color color, PaintingStyle style})>[];
  final List<({Offset p1, Offset p2, Color color})> lines =
      <({Offset p1, Offset p2, Color color})>[];

  @override
  void save() {}

  @override
  void restore() {}

  @override
  void clipRRect(RRect rrect, {bool doAntiAlias = true}) {}

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add((rect: rect, color: paint.color, style: paint.style));
  }

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add((rrect: rrect, color: paint.color, style: paint.style));
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    lines.add((p1: p1, p2: p2, color: paint.color));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _DisposingSpyCanvas extends _SpyCanvas {
  bool disposed = false;

  void _checkAlive() {
    if (disposed) {
      throw StateError('Spy canvas used after stopRecordingIfNeeded');
    }
  }

  @override
  void save() {
    _checkAlive();
    super.save();
  }

  @override
  void restore() {
    _checkAlive();
    super.restore();
  }

  @override
  void clipRRect(RRect rrect, {bool doAntiAlias = true}) {
    _checkAlive();
    super.clipRRect(rrect, doAntiAlias: doAntiAlias);
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    _checkAlive();
    super.drawRect(rect, paint);
  }

  @override
  void drawRRect(RRect rrect, Paint paint) {
    _checkAlive();
    super.drawRRect(rrect, paint);
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    _checkAlive();
    super.drawLine(p1, p2, paint);
  }
}

final class _RecordingPaintingContext extends PaintingContext {
  _RecordingPaintingContext(this._spy)
    : super(ContainerLayer(), const Rect.fromLTWH(0, 0, 1000, 1000));

  final _SpyCanvas _spy;

  @override
  Canvas get canvas => _spy;
}

final class _SplitCanvasPaintingContext extends PaintingContext {
  _SplitCanvasPaintingContext(this.beforeChild, this.afterChild)
    : super(ContainerLayer(), const Rect.fromLTWH(0, 0, 1000, 1000));

  final _DisposingSpyCanvas beforeChild;
  final _DisposingSpyCanvas afterChild;
  bool _paintedChild = false;

  @override
  Canvas get canvas => _paintedChild ? afterChild : beforeChild;

  @override
  void paintChild(RenderObject child, Offset offset) {
    if (!_paintedChild) {
      beforeChild.disposed = true;
      _paintedChild = true;
    }
  }
}

final class _CompressibleCell extends LeafRenderObjectWidget {
  const _CompressibleCell({
    required this.minWidth,
    required this.maxWidth,
    required this.height,
    this.onMinIntrinsicWidthQuery,
  });

  final double minWidth;
  final double maxWidth;
  final double height;
  final VoidCallback? onMinIntrinsicWidthQuery;

  @override
  _RenderCompressibleCell createRenderObject(BuildContext context) =>
      _RenderCompressibleCell(
        minWidth,
        maxWidth,
        height,
        onMinIntrinsicWidthQuery,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCompressibleCell renderObject,
  ) {
    renderObject
      ..minWidth = minWidth
      ..maxWidth = maxWidth
      ..fixedHeight = height
      ..onMinIntrinsicWidthQuery = onMinIntrinsicWidthQuery;
  }
}

final class _RenderCompressibleCell extends RenderBox {
  _RenderCompressibleCell(
    this._minWidth,
    this._maxWidth,
    this._fixedHeight,
    this._onMinIntrinsicWidthQuery,
  );

  double _minWidth;
  double _maxWidth;
  double _fixedHeight;
  VoidCallback? _onMinIntrinsicWidthQuery;

  set minWidth(double value) {
    if (_minWidth != value) {
      _minWidth = value;
      markNeedsLayout();
    }
  }

  set maxWidth(double value) {
    if (_maxWidth != value) {
      _maxWidth = value;
      markNeedsLayout();
    }
  }

  set fixedHeight(double value) {
    if (_fixedHeight != value) {
      _fixedHeight = value;
      markNeedsLayout();
    }
  }

  set onMinIntrinsicWidthQuery(VoidCallback? value) {
    _onMinIntrinsicWidthQuery = value;
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    _onMinIntrinsicWidthQuery?.call();
    return _minWidth;
  }

  @override
  double computeMaxIntrinsicWidth(double height) => _maxWidth;

  @override
  double computeMinIntrinsicHeight(double width) => _fixedHeight;

  @override
  double computeMaxIntrinsicHeight(double width) => _fixedHeight;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(Size(_maxWidth, _fixedHeight));

  @override
  void performLayout() {
    size = constraints.constrain(Size(_maxWidth, _fixedHeight));
  }
}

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

        final Finder tableFinder = find.byType(MarkdownTable);
        expect(tableFinder, findsOneWidget);
        final double captionToTableGap =
            tester.getTopLeft(tableFinder).dy -
            tester.getBottomLeft(captionFinder).dy;
        expect(captionToTableGap, closeTo(6.0, 0.01));

        expect(find.byType(MarkdownAnchorTarget), findsNothing);
        final Finder anchorFinder = find.byWidgetPredicate(
          (Widget w) =>
              w is InlineControlScope &&
              w.tables.controls.any(
                (InlineRunControl c) =>
                    c.kind == InlineControlKind.anchor &&
                    c.anchorSlugs.contains('tbl'),
              ),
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
        // Mutation that must fail this test: ignoring
        // document.options.effectiveBudgets, or drawing a fragment past the
        // default maxHtmlBlockDepth (32) as a muted run of its text.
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

        // Default maxHtmlTableRows (1000) resolves all 505 body rows of
        // html-table-structure-and-rows.md with no omitted-rows notice.
        await pumpAcrossAllViews(
          tableFixture,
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
            expect(find.textContaining('omitted'), findsNothing, reason: label);
          },
        );

        // Explicit maxHtmlTableRows: 500 caps at 1 header + 499 body rows and
        // renders the omission footer across all three views.
        // Mutation: stop counting omitted rows when maxRows is reached ->
        // omits the `'… 6 more rows omitted'` footer.
        await pumpAcrossAllViews(
          tableFixture,
          options: const MarkdownOptions(
            budgets: MarkdownBudgets(maxHtmlTableRows: 500),
          ),
          verify: (String label) {
            expect(find.text('Row 499'), findsOneWidget, reason: label);
            expect(find.text('Row 500'), findsNothing, reason: label);
            expect(
              find.text('… 6 more rows omitted'),
              findsOneWidget,
              reason: label,
            );
          },
        );

        // Singular wording when exactly 1 row is omitted.
        await pumpAcrossAllViews(
          tableFixture,
          options: const MarkdownOptions(
            budgets: MarkdownBudgets(maxHtmlTableRows: 505),
          ),
          verify: (String label) {
            expect(
              find.text('… 1 more row omitted'),
              findsOneWidget,
              reason: label,
            );
          },
        );

        // Default maxHtmlTableRows caps corpus/security/html_large_table.md
        // (2,006 total rows) and shows the omitted row count notice.
        final String largeTableFixture = File(
          '${_resolveRepoRoot()}/corpus/security/html_large_table.md',
        ).readAsStringSync();
        final int expectedLargeOmitted =
            2006 - MarkdownBudgets.defaultMaxHtmlTableRows;
        await pumpAcrossAllViews(
          largeTableFixture,
          verify: (String label) {
            expect(
              find.text('… $expectedLargeOmitted more rows omitted'),
              findsOneWidget,
              reason: label,
            );
          },
        );

        await pumpAcrossAllViews(
          deepFixture,
          verify: (String label) {
            final Finder paraFinder = find.text(
              'Deeply nested HTML block content past 32 levels',
            );
            expect(paraFinder, findsOneWidget, reason: label);
            final Text paraText = tester.widget<Text>(paraFinder);
            expect(paraText.style?.color, theme.foreground, reason: label);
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

    // Mutation: place the omitted-rows notice inside
    // `MarkdownHorizontalOverflowBox` -> panning the wide table horizontally
    // by 100 px shifts the notice left instead of keeping it pinned at the
    // start edge.
    testWidgets(
      'keeps the omitted-rows notice pinned outside horizontal table scroll',
      (WidgetTester tester) async {
        final StringBuffer wideTable = StringBuffer('<table><thead><tr>');
        for (int c = 0; c < 10; c++) {
          wideTable.write('<th>WideColumnHeader_$c</th>');
        }
        wideTable.write('</tr></thead><tbody>');
        for (int r = 1; r <= 6; r++) {
          wideTable.write('<tr>');
          for (int c = 0; c < 10; c++) {
            wideTable.write('<td>LongCellPayload_${r}_$c</td>');
          }
          wideTable.write('</tr>');
        }
        wideTable.write('</tbody></table>\n');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420.0,
                height: 400.0,
                child: MarkdownView(
                  wideTable.toString(),
                  options: const MarkdownOptions(
                    budgets: MarkdownBudgets(maxHtmlTableRows: 3),
                  ),
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final Finder noticeFinder = find.text('… 4 more rows omitted');
        expect(noticeFinder, findsOneWidget);
        final Finder boxFinder = find.byType(MarkdownHorizontalOverflowBox);
        expect(boxFinder, findsOneWidget);
        final RenderHorizontalOverflowBox overflowBox = tester
            .renderObject<RenderHorizontalOverflowBox>(boxFinder);
        expect(overflowBox.debugMaxScrollOffset, greaterThan(100.0));

        final double noticeLeftBefore = tester.getTopLeft(noticeFinder).dx;
        final Offset boxCenter = tester.getCenter(boxFinder);
        final TestPointer pointer = TestPointer(1, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pointer.panZoomStart(boxCenter));
        await tester.sendEventToBinding(
          pointer.panZoomUpdate(boxCenter, pan: const Offset(-100.0, 0.0)),
        );
        await tester.pump();

        expect(overflowBox.debugScrollOffset, closeTo(100.0, 1.0));
        expect(
          tester.getTopLeft(noticeFinder).dx,
          closeTo(noticeLeftBefore, 0.5),
        );

        await tester.sendEventToBinding(pointer.panZoomEnd());
        await tester.pump();
      },
    );

    // Mutation: give an HTML table's columns its header cells' alignment ->
    // the unaligned body cells are drawn right and centred.
    testWidgets('an align on an HTML header cell leaves the cells below it at '
        'the start, and a pipe table aligns its whole column', (
      WidgetTester tester,
    ) async {
      TextAlign? alignOf(String text) =>
          tester.widget<Text>(find.text(text)).textAlign;
      const String cells =
          '<th align="right">HeadA</th><th align="center">HeadB</th>';
      const String body =
          '<tr><td>a1</td><td>b1</td></tr>'
          '<tr><td align="center">a2</td><td>b2</td></tr>';
      for (final (String name, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('default', const MarkdownOptions()),
            ('github', const MarkdownOptions.github()),
            ('githubComment', const MarkdownOptions.githubComment()),
          ]) {
        for (final String table in <String>[
          '<table><thead><tr>$cells</tr></thead><tbody>$body</tbody></table>\n',
          '<table><tr>$cells</tr>$body</table>\n',
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(table, options: options, selectable: false),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final String reason = '$name: $table';
          expect(alignOf('HeadA'), TextAlign.right, reason: reason);
          expect(alignOf('HeadB'), TextAlign.center, reason: reason);
          expect(alignOf('a1'), TextAlign.start, reason: reason);
          expect(alignOf('b1'), TextAlign.start, reason: reason);
          expect(alignOf('a2'), TextAlign.center, reason: reason);
          expect(alignOf('b2'), TextAlign.start, reason: reason);
        }
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '| HeadA | HeadB |\n| ---: | :---: |\n| a1 | b1 |\n',
                options: options,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(alignOf('a1'), TextAlign.right, reason: name);
        expect(alignOf('b1'), TextAlign.center, reason: name);
      }
    });

    // Mutations:
    // (a) Ignore `cell.colspan` and render through Flutter's `Table` ->
    //     `'Measurements'` shifts to column 0 and row 0 keeps a bisecting
    //     vertical divider.
    // (b) Hardcode `Alignment.center` on all `colspan > 1` cells -> fails
    //     `'LeftTH'` and `'StartTD'` alignment checks.
    // (c) Leave unanchored columns at 0.0 when an adjacent anchored column
    //     absorbs `spanW` -> fails `colWidths[1] >= tm.minColumnWidth` on the
    //     3-column all-spanning table.
    testWidgets(
      'renders HTML table colspan spans, alignment defaults vs explicit align, '
      'and all-spanning column widths across LTR and RTL',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();

        // 1. corpus/github/inputs/html-table-structure-and-rows.md
        final String tableFixture = _readGithubFixture(
          'html-table-structure-and-rows.md',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: MarkdownView(tableFixture, selectable: false),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final Finder spanTableFinder = find.byType(MarkdownTable);
        expect(spanTableFinder, findsOneWidget);
        final RenderMarkdownTable spanRender = tester
            .renderObject<RenderMarkdownTable>(spanTableFinder);
        expect(spanRender.debugHasInteriorVerticalBorder(0, 0), isFalse);
        expect(spanRender.debugHasInteriorVerticalBorder(1, 0), isTrue);

        final Finder measurementsFinder = find.text('Measurements');
        expect(measurementsFinder, findsOneWidget);
        final double tableMidX = tester.getCenter(spanTableFinder).dx;
        final RenderMarkdownParagraph measurementsLeaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.descendant(
                of: measurementsFinder,
                matching: find.byType(MarkdownParagraphLeaf),
              ),
            );
        final Rect measurementsGlyph = measurementsLeaf.textRangeRect(
          0,
          'Measurements'.length,
        )!;
        final double measurementsMidX = measurementsLeaf
            .localToGlobal(measurementsGlyph.center)
            .dx;
        expect(measurementsMidX, closeTo(tableMidX, 1.0));
        expect(
          tester.widget<Text>(find.text('Row 1')).textAlign,
          TextAlign.left,
        );
        expect(
          tester.widget<Text>(find.text('1 ms')).textAlign,
          TextAlign.right,
        );

        // 2. Explicit align vs browser defaults on spanning <th> and <td>
        // in both LTR and RTL.
        const String alignSpanTable =
            '<table>'
            '<tr><th colspan="2" align="left">LeftTH</th></tr>'
            '<tr><th colspan="2">DefaultTH</th></tr>'
            '<tr><td colspan="2">StartTD</td></tr>'
            '<tr><td colspan="2" align="center">CenterTD</td></tr>'
            '<tr><td>ColumnAlphaWide</td><td>ColumnBetaWide</td></tr>'
            '<tr><td>Short</td><td>Tiny</td></tr>'
            '</table>\n';

        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: dir,
                child: Scaffold(
                  body: MarkdownTheme(
                    data: theme,
                    child: MarkdownView(
                      alignSpanTable,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$dir');

          RenderMarkdownParagraph leafOf(String text) =>
              tester.renderObject<RenderMarkdownParagraph>(
                find.descendant(
                  of: find.text(text),
                  matching: find.byType(MarkdownParagraphLeaf),
                ),
              );

          final RenderMarkdownParagraph leftTh = leafOf('LeftTH');
          final Rect leftThGlyph = leftTh.textRangeRect(0, 'LeftTH'.length)!;
          expect(
            tester.widget<Text>(find.text('LeftTH')).textAlign,
            TextAlign.left,
            reason: '$dir',
          );
          expect(
            leftThGlyph.center.dx,
            lessThan(leftTh.size.width * 0.5 - 20.0),
            reason: 'LeftTH physically left in $dir',
          );

          final RenderMarkdownParagraph defaultTh = leafOf('DefaultTH');
          final Rect defaultThGlyph = defaultTh.textRangeRect(
            0,
            'DefaultTH'.length,
          )!;
          expect(
            tester.widget<Text>(find.text('DefaultTH')).textAlign,
            TextAlign.center,
            reason: '$dir',
          );
          expect(
            defaultThGlyph.center.dx,
            closeTo(defaultTh.size.width * 0.5, 1.5),
            reason: 'DefaultTH centered in $dir',
          );

          final RenderMarkdownParagraph startTd = leafOf('StartTD');
          final Rect startTdGlyph = startTd.textRangeRect(0, 'StartTD'.length)!;
          expect(
            tester.widget<Text>(find.text('StartTD')).textAlign,
            TextAlign.start,
            reason: '$dir',
          );
          if (dir == TextDirection.ltr) {
            expect(
              startTdGlyph.center.dx,
              lessThan(startTd.size.width * 0.5 - 20.0),
              reason: 'StartTD on left in LTR',
            );
          } else {
            expect(
              startTdGlyph.center.dx,
              greaterThan(startTd.size.width * 0.5 + 20.0),
              reason: 'StartTD on right in RTL',
            );
          }

          final RenderMarkdownParagraph centerTd = leafOf('CenterTD');
          final Rect centerTdGlyph = centerTd.textRangeRect(
            0,
            'CenterTD'.length,
          )!;
          expect(
            tester.widget<Text>(find.text('CenterTD')).textAlign,
            TextAlign.center,
            reason: '$dir',
          );
          expect(
            centerTdGlyph.center.dx,
            closeTo(centerTd.size.width * 0.5, 1.5),
            reason: 'CenterTD centered in $dir',
          );

          // Mutation (table_span_layout.dart:644): disable RTL column mirroring
          // -> ColumnAlphaWide stays left of ColumnBetaWide in TextDirection.rtl.
          final double alphaX = tester
              .getTopLeft(find.text('ColumnAlphaWide'))
              .dx;
          final double betaX = tester
              .getTopLeft(find.text('ColumnBetaWide'))
              .dx;
          if (dir == TextDirection.ltr) {
            expect(alphaX, lessThan(betaX), reason: 'col 0 left of col 1 LTR');
          } else {
            expect(
              alphaX,
              greaterThan(betaX),
              reason: 'col 0 right of col 1 RTL',
            );
          }

          // Mutation (html_block_parser.dart:5340, 5428): leak spanning
          // <th colspan="2" align="left"> into TableNode.alignments -> forces
          // unaligned body <td> cells to physical TextAlign.left in RTL.
          expect(
            tester.widget<Text>(find.text('ColumnAlphaWide')).textAlign,
            TextAlign.start,
            reason: 'unaligned col 0 td stays start in $dir',
          );
          expect(
            tester.widget<Text>(find.text('ColumnBetaWide')).textAlign,
            TextAlign.start,
            reason: 'unaligned col 1 td stays start in $dir',
          );
          final RenderMarkdownParagraph shortLeaf = leafOf('Short');
          final Rect shortGlyph = shortLeaf.textRangeRect(0, 'Short'.length)!;
          if (dir == TextDirection.ltr) {
            expect(
              shortGlyph.center.dx,
              lessThan(shortLeaf.size.width * 0.5 - 15.0),
              reason: 'Short sits on left in LTR',
            );
          } else {
            expect(
              shortGlyph.center.dx,
              greaterThan(shortLeaf.size.width * 0.5 + 15.0),
              reason: 'Short sits on right in RTL',
            );
          }
        }

        // 3. All-spanning middle column in a 3-column table.
        const String allSpanMiddle =
            '<table>'
            '<tr><td>Col0</td><td colspan="2">Span12 Wide Label</td></tr>'
            '<tr><td colspan="2">Span01 Wide Label</td><td>Col2</td></tr>'
            '</table>\n';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownTheme(
                data: theme,
                child: MarkdownView(
                  allSpanMiddle,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final Finder midTableFinder = find.byType(MarkdownTable);
        expect(midTableFinder, findsOneWidget);
        final RenderMarkdownTable midRender = tester
            .renderObject<RenderMarkdownTable>(midTableFinder);
        final List<double> colWidths = midRender.debugColumnWidths;
        expect(colWidths, hasLength(3));
        for (int c = 0; c < 3; c++) {
          expect(
            colWidths[c],
            greaterThanOrEqualTo(theme.tableMetrics.minColumnWidth),
            reason: 'column $c must not collapse',
          );
        }
        final double sumWidths = colWidths[0] + colWidths[1] + colWidths[2];
        expect(sumWidths, closeTo(midRender.size.width, 0.5));
        // Mutation (table_span_layout.dart:431): remove
        // `if (unanchoredInSpan > 0 && unanchoredInSpan < span)` -> spanning
        // excess over-widens anchored Col0/Col2 asymmetrically.
        expect(colWidths[1], greaterThan(colWidths[0]));
        expect(colWidths[1], greaterThan(colWidths[2]));
        expect(colWidths[0], closeTo(colWidths[2], 1.0));
        expect(find.text('Span12 Wide Label'), findsOneWidget);
        expect(find.text('Span01 Wide Label'), findsOneWidget);
      },
    );

    // The fixture draws without an exception and keeps the caption of its
    // `caption-in-unlisted-wrapper` case (`X`). Its `caption-in-cell` case,
    // drawn alone: HTML5 tree construction closes the cell and the row at
    // a caption met in a cell, fosters the text after it before the table,
    // and starts a row for the next cell; GitHub's tag set unwraps the
    // caption, whose text the second reading fosters after `y`. Mutation:
    // drop foster parenting from the tree builder -> `y` stays in the row
    // and no `y` or `yCap` paragraph is drawn.
    testWidgets('renders malformed HTML table captions and cell text from '
        'corpus/extensions/html_tag_sets.md', (WidgetTester tester) async {
      final String tagSetsFixture = File(
        '${_resolveRepoRoot()}/corpus/extensions/html_tag_sets.md',
      ).readAsStringSync();
      final List<String> fixtureLines = tagSetsFixture.split('\n');
      final String captionInCell =
          fixtureLines[fixtureLines.indexOf('<!-- caption-in-cell -->') + 1];
      expect(captionInCell, startsWith('<table><tr><td>x<caption>'));

      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(
          resolveHtml: true,
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
        const MarkdownOptions.github(),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownView(
                  tagSetsFixture,
                  options: options,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$options');
        expect(find.text('X'), findsOneWidget, reason: '$options');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                captionInCell,
                options: options,
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$options');
        final bool engineSet = options.htmlTagSet == MarkdownHtmlTagSet.engine;
        for (final String text in <String>[
          'x',
          'z',
          if (engineSet) ...<String>['y', 'Cap'] else 'yCap',
        ]) {
          expect(find.text(text), findsOneWidget, reason: '$options $text');
        }
      }

      // Verify unclosed <colgroup> before <tr> renders both caption and row.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '<table><caption>CapColgroup<colgroup><tr><td>AfterColgroup</td></tr></table>',
              options: MarkdownOptions(
                resolveHtml: true,
                htmlTagSet: MarkdownHtmlTagSet.engine,
              ),
              scrollable: false,
              selectable: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('CapColgroup'), findsOneWidget);
      expect(find.text('AfterColgroup'), findsOneWidget);
    });

    // Mutations:
    // (a) Render truncated table notice via `MarkdownRichText` (or `findable: true`)
    //     at `block_renderer.dart:2761` -> `alignLeavesToRenderedText` returns
    //     null, `setHighlights` paints zero highlights, and `revealMatch`
    //     degrades from `matchShown` to `blockReached`.
    // (b) Pass an active `selectionRegistrar` (or remove `selectionRegistrar: null`)
    //     on the notice -> dragging across the truncated table copies
    //     `'… 2 more rows omitted'` to the clipboard.
    testWidgets(
      'truncated HTML table keeps find highlights, revealMatch, and clean '
      'selection copy excluding the omitted-rows notice',
      (WidgetTester tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (
              MethodCall call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                final Map<Object?, Object?> args =
                    call.arguments as Map<Object?, Object?>;
                copiedText = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        const String src =
            '<table>'
            '<thead><tr><th colspan="2" align="center">Measurements</th></tr></thead>'
            '<tbody>'
            '<tr><td>Row 1</td><td>10 ms</td></tr>'
            '<tr><td>Row 2</td><td>20 ms</td></tr>'
            '<tr><td>Row 3</td><td>30 ms</td></tr>'
            '</tbody>'
            '</table>\n';
        const MarkdownOptions opts = MarkdownOptions(
          resolveHtml: true,
          budgets: MarkdownBudgets(maxHtmlTableRows: 2),
        );

        for (final MarkdownTextStyle copyStyle in <MarkdownTextStyle>[
          MarkdownTextStyle.rendered,
          MarkdownTextStyle.source,
        ]) {
          final MarkdownController controller = MarkdownController();
          final FocusNode focus = FocusNode();
          addTearDown(controller.dispose);
          addTearDown(focus.dispose);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  src,
                  key: ValueKey<MarkdownTextStyle>(copyStyle),
                  options: opts,
                  controller: controller,
                  focusNode: focus,
                  renderOptions: MarkdownRenderOptions(
                    copyTextStyle: copyStyle,
                  ),
                  scrollable: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$copyStyle');

          final Finder noticeFinder = find.text('… 2 more rows omitted');
          expect(noticeFinder, findsOneWidget, reason: '$copyStyle');
          final RenderMarkdownParagraph noticeLeaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.descendant(
                  of: noticeFinder,
                  matching: find.byType(MarkdownParagraphLeaf),
                ),
              );
          expect(noticeLeaf.isContentLeaf, isFalse, reason: '$copyStyle');

          // Find, highlight, and reveal match inside the truncated table.
          final List<MarkdownTextMatch> matches = controller.find('Row 1');
          expect(matches, hasLength(1), reason: '$copyStyle');
          controller.setHighlights(matches);
          await tester.pump();
          final RenderMarkdownParagraph row1Leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.descendant(
                  of: find.text('Row 1'),
                  matching: find.byType(MarkdownParagraphLeaf),
                ),
              );
          expect(row1Leaf.hasHighlight, isTrue, reason: '$copyStyle');
          final Future<MarkdownRevealResult> revealFuture = controller
              .revealMatch(matches.single, duration: Duration.zero);
          for (int p = 0; p < 4; p++) {
            await tester.pump();
          }
          final MarkdownRevealResult reveal = await revealFuture;
          expect(reveal, MarkdownRevealResult.matchShown, reason: '$copyStyle');

          // Drag selection from table header across the notice text and copy.
          final Rect headerRect = tester.getRect(find.text('Measurements'));
          final Rect noticeRect = tester.getRect(noticeFinder);
          final TestGesture drag = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await drag.down(headerRect.topLeft + const Offset(1, 5));
          await tester.pump();
          await drag.moveTo(noticeRect.bottomRight - const Offset(1, 2));
          await tester.pump();
          await drag.up();
          await tester.pump();

          copiedText = null;
          Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
          await tester.pump();
          expect(copiedText, isNotNull, reason: '$copyStyle');
          expect(copiedText, contains('Measurements'), reason: '$copyStyle');
          expect(copiedText, contains('Row 1'), reason: '$copyStyle');
          expect(copiedText, isNot(contains('omitted')), reason: '$copyStyle');
          expect(
            tester.takeException(),
            isNull,
            reason: '$copyStyle after drag/copy',
          );
        }
      },
    );

    // Mutation: clamp a table cell's layout width below its assigned column
    // width -> centered cells shift left and right/RTL-start cells pull away
    // from the right border.
    testWidgets(
      "a cell's text fills its assigned column width in LTR and RTL",
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        const String widenedTable =
            '<table>'
            '<tr><th colspan="2">SuperWideSpanningBannerText</th></tr>'
            '<tr><td align="center">EightChr</td><td align="right">Hi</td></tr>'
            '<tr><td align="center">Mid</td><td>B</td></tr>'
            '<tr><td align="right">End</td><td>C</td></tr>'
            '<tr><td>Start</td><td>D</td></tr>'
            '<tr><td align="right"><kbd>KbdEnd</kbd></td><td>E</td></tr>'
            '</table>\n';
        final double cellPadH = theme.tableMetrics.cellPaddingHorizontal;

        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: dir,
                child: Scaffold(
                  body: MarkdownTheme(
                    data: theme,
                    child: MarkdownView(
                      widenedTable,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$dir');

          final RenderMarkdownTable tableRender = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
          expect(
            tableRender.debugColumnWidths[0],
            greaterThan(115.0),
            reason: 'col 0 widened by spanning banner in $dir',
          );

          RenderMarkdownParagraph leafOf(String text) =>
              tester.renderObject<RenderMarkdownParagraph>(
                find.descendant(
                  of: find.text(text),
                  matching: find.byType(MarkdownParagraphLeaf),
                ),
              );

          final RenderMarkdownParagraph midLeaf = leafOf('Mid');
          final Rect midGlyph = midLeaf.textRangeRect(0, 'Mid'.length)!;
          expect(
            midGlyph.center.dx,
            closeTo(midLeaf.size.width * 0.5, 1.5),
            reason: 'Mid centered across full widened cell in $dir',
          );

          final RenderMarkdownParagraph endLeaf = leafOf('End');
          final Rect endGlyph = endLeaf.textRangeRect(0, 'End'.length)!;
          expect(
            endGlyph.right,
            closeTo(endLeaf.size.width - cellPadH, 1.5),
            reason: 'End flush with right padding in $dir',
          );

          if (dir == TextDirection.rtl) {
            final RenderMarkdownParagraph startLeaf = leafOf('Start');
            final Rect startGlyph = startLeaf.textRangeRect(0, 'Start'.length)!;
            expect(
              startGlyph.right,
              closeTo(startLeaf.size.width - cellPadH, 1.5),
              reason: 'Start flush with right padding in RTL',
            );
          }

          // Rich cell (<kbd>) aligns against the full assigned column width.
          final Rect endCellRect = tester.getRect(find.text('End'));
          final Rect kbdRect = tester.getRect(find.text('KbdEnd'));
          expect(
            kbdRect.right,
            greaterThan(endCellRect.left + 95.0),
            reason: 'rich right-aligned cell uses full widened width in $dir',
          );
        }
      },
    );

    // Mutations:
    // (a) Distribute spans in unsorted order -> colspan="3" widens col 2 before
    //     colspan="2" runs, bloating col 2 and total table width.
    // (b) Assign SemanticsRole.cell to header cells or retain Semantics(header:
    //     true) around header cells -> columnHeader / !isHeader checks fail.
    // (c) Advance `c += cell.colspan` blindly instead of `forEachActiveTableCell`
    //     in `_buildTable` -> drops `'Tail'` on manually constructed unpadded
    //     `TableNode`.
    testWidgets(
      'MarkdownTable sorts spanning passes by span, exposes columnHeader '
      'semantics without heading flag, and renders unpadded public TableNode rows',
      (WidgetTester tester) async {
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          const MarkdownThemeData theme = MarkdownThemeData.light();

          // 1. Mixed colspan="3" above colspan="2" + table/row/cell semantics.
          const String mixedSpans =
              '<table>'
              '<thead><tr><th colspan="3">SpanThreeWideLabel</th></tr></thead>'
              '<tbody>'
              '<tr><td colspan="2">SpanTwoWideVal</td><td>C</td></tr>'
              '<tr><td>A</td><td>B</td><td>C</td></tr>'
              '</tbody>'
              '</table>\n';
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: theme,
                  child: MarkdownView(
                    mixedSpans,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final RenderMarkdownTable mixedRender = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
          expect(mixedRender.debugColumnWidths, hasLength(3));
          expect(mixedRender.debugColumnWidths[2], lessThan(70.0));
          expect(mixedRender.size.width, lessThan(330.0));

          final SemanticsNode tableSem = tester.getSemantics(
            find.byType(MarkdownTable),
          );
          expect(tableSem.getSemanticsData().role, SemanticsRole.table);
          final List<SemanticsNode> rowNodes = <SemanticsNode>[];
          tableSem.visitChildren((SemanticsNode child) {
            rowNodes.add(child);
            return true;
          });
          expect(rowNodes, hasLength(3));
          final List<SemanticsNode> cellNodes = <SemanticsNode>[];
          for (final SemanticsNode rowNode in rowNodes) {
            expect(rowNode.getSemanticsData().role, SemanticsRole.row);
            rowNode.visitChildren((SemanticsNode cell) {
              cellNodes.add(cell);
              return true;
            });
          }
          final SemanticsNode headerCell = cellNodes.singleWhere(
            (SemanticsNode n) =>
                n.getSemanticsData().label == 'SpanThreeWideLabel',
          );
          expect(
            headerCell.getSemanticsData().role,
            SemanticsRole.columnHeader,
          );
          final SemanticsNode bodyCell = cellNodes.singleWhere(
            (SemanticsNode n) => n.getSemanticsData().label == 'SpanTwoWideVal',
          );
          expect(bodyCell.getSemanticsData().role, SemanticsRole.cell);
          for (final SemanticsNode cell in cellNodes) {
            expect(cell.getSemanticsData().flagsCollection.isHeader, isFalse);
          }

          // 2. Publicly constructed unpadded TableNode without filler slots.
          const TableNode manualTable = TableNode(
            blockId: 't-manual',
            headers: <TableCellNode>[
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('Span')],
                colspan: 2,
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('Tail')]),
            ],
            rows: <List<TableCellNode>>[
              <TableCellNode>[
                TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
                TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
                TableCellNode(children: <MarkdownInlineNode>[TextNode('C')]),
              ],
            ],
          );
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownTheme(
                  data: theme,
                  child: MarkdownView.document(
                    document: MarkdownDocument(
                      source: '',
                      blocks: const <MarkdownBlockNode>[manualTable],
                    ),
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final MarkdownTable manualWidget = tester.widget<MarkdownTable>(
            find.byType(MarkdownTable),
          );
          expect(manualWidget.columnCount, 3);
          expect(find.text('Span'), findsOneWidget);
          expect(find.text('Tail'), findsOneWidget);
          expect(find.text('A'), findsOneWidget);
          expect(find.text('B'), findsOneWidget);
          expect(find.text('C'), findsOneWidget);
        } finally {
          semHandle.dispose();
        }
      },
    );

    // Mutations:
    // (a) Omit assembleSemanticsNode on RenderMarkdownTable -> table/row roles
    //     disappear.
    // (b) Assign SemanticsRole.cell to header cells -> columnHeader check fails.
    // (c) Wrap header cells in Semantics(container: true, header: true) ->
    //     flagsCollection.isHeader becomes true.
    // (d) Build row rects from the wrong row index, from size.height, or with
    //     Rect.fromLTWH(0, 0, ...) for every row -> exact row rect check fails.
    testWidgets(
      'GFM pipe tables and HTML colspan tables expose table, row, cell, and '
      'columnHeader semantics roles without the heading flag',
      (WidgetTester tester) async {
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          const MarkdownThemeData theme = MarkdownThemeData.light();

          Future<void> verifyTableSemantics({
            required String markdown,
            required int expectedRows,
            required Set<String> expectedHeaders,
            required Set<String> expectedBodyCells,
          }) async {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownTheme(
                    data: theme,
                    child: MarkdownView(
                      markdown,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            final Finder tableFinder = find.byType(MarkdownTable);
            expect(tableFinder, findsOneWidget);
            expect(
              find.descendant(
                of: tableFinder,
                matching: find.byWidgetPredicate(
                  (Widget w) => w is Semantics && w.properties.header == true,
                ),
              ),
              findsNothing,
            );

            final RenderMarkdownTable tableRender = tester
                .renderObject<RenderMarkdownTable>(tableFinder);
            final List<double> rowTops = tableRender.debugRowTops;
            final List<double> rowHeights = tableRender.debugRowHeights;
            expect(rowTops, hasLength(expectedRows));
            expect(rowHeights, hasLength(expectedRows));
            expect(tableRender.size.width, greaterThan(0.0));

            final SemanticsNode tableSem = tester.getSemantics(tableFinder);
            expect(tableSem.getSemanticsData().role, SemanticsRole.table);

            final List<SemanticsNode> rowNodes = <SemanticsNode>[];
            tableSem.visitChildren((SemanticsNode child) {
              rowNodes.add(child);
              return true;
            });
            expect(rowNodes, hasLength(expectedRows));

            final Set<String> seenHeaders = <String>{};
            final Set<String> seenBody = <String>{};
            for (int r = 0; r < rowNodes.length; r++) {
              final SemanticsNode rowNode = rowNodes[r];
              final SemanticsData rowData = rowNode.getSemanticsData();
              expect(rowData.role, SemanticsRole.row);
              expect(rowHeights[r], greaterThan(0.0));
              expect(
                rowNode.rect,
                Rect.fromLTWH(
                  0.0,
                  rowTops[r],
                  tableRender.size.width,
                  rowHeights[r],
                ),
              );
              rowNode.visitChildren((SemanticsNode cellNode) {
                final SemanticsData cellData = cellNode.getSemanticsData();
                expect(cellData.flagsCollection.isHeader, isFalse);
                if (cellData.role == SemanticsRole.columnHeader) {
                  seenHeaders.add(cellData.label);
                } else if (cellData.role == SemanticsRole.cell) {
                  seenBody.add(cellData.label);
                } else {
                  fail('Unexpected cell semantics role: ${cellData.role}');
                }
                return true;
              });
            }
            expect(seenHeaders, expectedHeaders);
            expect(seenBody, expectedBodyCells);
          }

          await verifyTableSemantics(
            markdown:
                '| Name | Role |\n'
                '| --- | --- |\n'
                '| Ada | Maintainer |\n'
                '| Bob | Reviewer |\n',
            expectedRows: 3,
            expectedHeaders: const <String>{'Name', 'Role'},
            expectedBodyCells: const <String>{
              'Ada',
              'Maintainer',
              'Bob',
              'Reviewer',
            },
          );

          await verifyTableSemantics(
            markdown:
                '<table>'
                '<thead><tr><th colspan="2">Summary</th></tr></thead>'
                '<tbody>'
                '<tr><th>Metric</th><th>Value</th></tr>'
                '<tr><td>Latency</td><td>12 ms</td></tr>'
                '</tbody>'
                '</table>\n',
            expectedRows: 3,
            expectedHeaders: const <String>{'Summary', 'Metric', 'Value'},
            expectedBodyCells: const <String>{'Latency', '12 ms'},
          );
        } finally {
          semHandle.dispose();
        }
      },
    );

    // Mutations:
    // (a) Replace `(isRtl ? _colEnds[c + 1] : _colStarts[c + 1])` with
    //     `_colStarts[c + 1]`, or delete header / stripe fills, horizontal
    //     dividers, or outer border -> canvas paint assertions fail.
    // (b) Ignore available/minTotal in _computeColumnWidths, or omit
    //     computeMinIntrinsicWidth / computeMaxIntrinsicWidth /
    //     computeMinIntrinsicHeight / computeMaxIntrinsicHeight /
    //     computeDryLayout -> column resolution and intrinsic/dry queries fail.
    // (c) Remove `markNeedsLayout()` / `markNeedsPaint()` from any
    //     `RenderMarkdownTable` setter or `_TableCellSlot.applyParentData` ->
    //     dirty flags or live colspan updates fail.
    testWidgets(
      'RenderMarkdownTable paints RTL/LTR borders and fills, resolves '
      'automatic column widths and intrinsics/dry layout, and marks setters dirty',
      (WidgetTester tester) async {
        const Color headerBg = Color(0xFF112233);
        const Color stripeBg = Color(0xFF445566);
        const Color borderCol = Color(0xFF778899);

        List<MarkdownTableCell> asymmetricCells() => const <MarkdownTableCell>[
          MarkdownTableCell(
            row: 0,
            column: 0,
            colspan: 2,
            isHeader: true,
            child: SizedBox(width: 240, height: 20),
          ),
          MarkdownTableCell(
            row: 1,
            column: 0,
            colspan: 1,
            child: SizedBox(width: 60, height: 20),
          ),
          MarkdownTableCell(
            row: 1,
            column: 1,
            colspan: 1,
            child: SizedBox(width: 180, height: 20),
          ),
          MarkdownTableCell(
            row: 2,
            column: 0,
            colspan: 1,
            child: SizedBox(width: 60, height: 20),
          ),
          MarkdownTableCell(
            row: 2,
            column: 1,
            colspan: 1,
            child: SizedBox(width: 180, height: 20),
          ),
        ];

        List<MarkdownTableCell>
        compressibleCells() => const <MarkdownTableCell>[
          MarkdownTableCell(
            row: 0,
            column: 0,
            colspan: 2,
            isHeader: true,
            child: _CompressibleCell(minWidth: 150, maxWidth: 240, height: 20),
          ),
          MarkdownTableCell(
            row: 1,
            column: 0,
            colspan: 1,
            child: _CompressibleCell(minWidth: 30, maxWidth: 60, height: 20),
          ),
          MarkdownTableCell(
            row: 1,
            column: 1,
            colspan: 1,
            child: _CompressibleCell(minWidth: 60, maxWidth: 180, height: 20),
          ),
          MarkdownTableCell(
            row: 2,
            column: 0,
            colspan: 1,
            child: _CompressibleCell(minWidth: 30, maxWidth: 60, height: 20),
          ),
          MarkdownTableCell(
            row: 2,
            column: 1,
            colspan: 1,
            child: _CompressibleCell(minWidth: 60, maxWidth: 180, height: 20),
          ),
        ];

        // 1. Canvas paint inspection in LTR & RTL, rounded and square border.
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          for (final double radius in <double>[6.0, 0.0]) {
            await tester.pumpWidget(
              Directionality(
                textDirection: dir,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: MarkdownTable(
                    columnCount: 2,
                    rowCount: 3,
                    hasHeaderRow: true,
                    textDirection: dir,
                    minColumnWidth: 24.0,
                    borderColor: borderCol,
                    borderWidth: 1.0,
                    borderRadius: radius,
                    headerBackground: headerBg,
                    stripeBackground: stripeBg,
                    cells: asymmetricCells(),
                  ),
                ),
              ),
            );
            final RenderMarkdownTable render = tester
                .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
            final _SpyCanvas spy = _SpyCanvas();
            render.paint(_RecordingPaintingContext(spy), Offset.zero);

            final List<({Rect rect, Color color, PaintingStyle style})> fills =
                spy.rects
                    .where(
                      (({Rect rect, Color color, PaintingStyle style}) r) =>
                          r.style == PaintingStyle.fill,
                    )
                    .toList();
            expect(
              fills,
              hasLength(3),
              reason: 'header cell + two odd body cells in $dir radius=$radius',
            );
            expect(
              fills.any(
                (({Rect rect, Color color, PaintingStyle style}) r) =>
                    r.color.toARGB32() == headerBg.toARGB32() &&
                    r.rect == const Rect.fromLTWH(0, 0, 240, 20),
              ),
              isTrue,
              reason: 'header fill in $dir radius=$radius',
            );
            final List<Rect> stripeRects = <Rect>[
              for (final r in fills)
                if (r.color.toARGB32() == stripeBg.toARGB32()) r.rect,
            ];
            expect(
              stripeRects,
              unorderedEquals(
                dir == TextDirection.ltr
                    ? const <Rect>[
                        Rect.fromLTWH(0, 40, 60, 20),
                        Rect.fromLTWH(60, 40, 180, 20),
                      ]
                    : const <Rect>[
                        Rect.fromLTWH(180, 40, 60, 20),
                        Rect.fromLTWH(0, 40, 180, 20),
                      ],
              ),
              reason: 'odd body stripe cell fills in $dir radius=$radius',
            );
            // Two horizontal dividers at y=20 and y=40.
            final List<({Offset p1, Offset p2, Color color})> hLines = spy.lines
                .where(
                  (({Offset p1, Offset p2, Color color}) l) =>
                      l.p1.dy == l.p2.dy &&
                      l.color.toARGB32() == borderCol.toARGB32(),
                )
                .toList();
            expect(hLines, hasLength(2), reason: 'hLines $dir');
            expect(hLines[0].p1.dy, 20.0);
            expect(hLines[1].p1.dy, 40.0);

            // Two vertical dividers (rows 1 & 2, none in spanning row 0) at
            // x=60 in LTR and x=180 in RTL.
            final double expectedV = dir == TextDirection.ltr ? 60.0 : 180.0;
            final List<({Offset p1, Offset p2, Color color})> vLines = spy.lines
                .where(
                  (({Offset p1, Offset p2, Color color}) l) =>
                      l.p1.dx == l.p2.dx &&
                      l.color.toARGB32() == borderCol.toARGB32(),
                )
                .toList();
            expect(vLines, hasLength(2), reason: 'vLines $dir');
            expect(vLines[0].p1.dx, closeTo(expectedV, 0.5));
            expect(vLines[0].p1.dy, 20.0);
            expect(vLines[0].p2.dy, 40.0);
            expect(vLines[1].p1.dx, closeTo(expectedV, 0.5));
            expect(vLines[1].p1.dy, 40.0);
            expect(vLines[1].p2.dy, 60.0);

            if (radius > 0.0) {
              expect(
                spy.rrects.any(
                  (({RRect rrect, Color color, PaintingStyle style}) r) =>
                      r.color.toARGB32() == borderCol.toARGB32() &&
                      r.style == PaintingStyle.stroke,
                ),
                isTrue,
                reason: 'outer RRect border',
              );
            } else {
              expect(
                spy.rects.any(
                  (({Rect rect, Color color, PaintingStyle style}) r) =>
                      r.color.toARGB32() == borderCol.toARGB32() &&
                      r.style == PaintingStyle.stroke &&
                      r.rect == const Rect.fromLTWH(0, 0, 240, 60),
                ),
                isTrue,
                reason: 'outer Rect border',
              );
            }
          }
        }

        // 2. Spanning minimum excess and automatic interpolation for
        //    compressibleCells(), fixed-min clamping for asymmetricCells
        //    ([60, 180]), minTotal scaling, intrinsic widths/heights, and dry
        //    layout.
        //    Arithmetic from resolveAutoTableColumnWidths:
        //    - Single-column mins [30, 60] (sum 90) and maxes [60, 180] (sum
        //      240), both columns anchored (floor 24).
        //    - Spanning cell (col 0, span 2, min 150, max 240): min excess
        //      150 - 90 = 60 splits equally (+30 each) -> resolved mins
        //      [60, 90] (Σmin = 150). Max excess 240 - 240 = 0 -> resolved
        //      maxes [60, 180] (Σmax = 240).
        //    - At available = 195: t = (195 - 150) / (240 - 150) = 0.5 ->
        //      col 0 = 60 + 0.5 * (60 - 60) = 60, col 1 = 195 - 60 = 135.
        //    - At narrow available = 90 (<= Σmin = 150): columns take resolved
        //      mins [60, 90] (sum 150); size.width constrains to 90.
        //    Mutation: replacing spanning cell.box.getMinIntrinsicWidth(...)
        //    with 0.0 leaves resolved mins at [30, 60] (sum 90), giving
        //    [51, 144] at available = 195 and [30, 60] at available = 90.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 195.0),
                child: MarkdownTable(
                  columnCount: 2,
                  rowCount: 3,
                  hasHeaderRow: true,
                  textDirection: TextDirection.ltr,
                  minColumnWidth: 24.0,
                  borderColor: borderCol,
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: headerBg,
                  stripeBackground: stripeBg,
                  cells: compressibleCells(),
                ),
              ),
            ),
          ),
        );
        final RenderMarkdownTable interpolated = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(interpolated.getMinIntrinsicWidth(double.infinity), 150.0);
        expect(interpolated.getMaxIntrinsicWidth(double.infinity), 240.0);
        expect(interpolated.size.width, closeTo(195.0, 1e-6));
        expect(interpolated.debugColumnWidths[0], closeTo(60.0, 1e-6));
        expect(interpolated.debugColumnWidths[1], closeTo(135.0, 1e-6));
        expect(interpolated.getMinIntrinsicHeight(195.0), 60.0);
        expect(interpolated.getMaxIntrinsicHeight(195.0), 60.0);
        expect(
          interpolated.getDryLayout(
            const BoxConstraints.tightFor(width: 195.0),
          ),
          const Size(195.0, 60.0),
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 90.0),
                child: MarkdownTable(
                  columnCount: 2,
                  rowCount: 3,
                  hasHeaderRow: true,
                  textDirection: TextDirection.ltr,
                  minColumnWidth: 24.0,
                  borderColor: borderCol,
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: headerBg,
                  stripeBackground: stripeBg,
                  cells: compressibleCells(),
                ),
              ),
            ),
          ),
        );
        final RenderMarkdownTable narrowSpan = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(narrowSpan.debugColumnWidths, const <double>[60.0, 90.0]);
        expect(
          narrowSpan.debugColumnWidths.fold<double>(
            0.0,
            (double a, double b) => a + b,
          ),
          closeTo(150.0, 1e-6),
        );
        expect(narrowSpan.size.width, closeTo(90.0, 1e-6));

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150.0),
                child: MarkdownTable(
                  columnCount: 2,
                  rowCount: 3,
                  hasHeaderRow: true,
                  textDirection: TextDirection.ltr,
                  minColumnWidth: 24.0,
                  borderColor: borderCol,
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: headerBg,
                  stripeBackground: stripeBg,
                  cells: asymmetricCells(),
                ),
              ),
            ),
          ),
        );
        final RenderMarkdownTable clampedMins = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(clampedMins.debugColumnWidths, const <double>[60.0, 180.0]);
        expect(clampedMins.size.width, closeTo(150.0, 0.5));

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints.tightFor(width: 480.0),
                child: MarkdownTable(
                  columnCount: 2,
                  rowCount: 3,
                  hasHeaderRow: true,
                  textDirection: TextDirection.ltr,
                  minColumnWidth: 24.0,
                  borderColor: borderCol,
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: headerBg,
                  stripeBackground: stripeBg,
                  cells: asymmetricCells(),
                ),
              ),
            ),
          ),
        );
        final RenderMarkdownTable minScaled = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(minScaled.size.width, closeTo(480.0, 0.5));
        expect(
          minScaled.debugColumnWidths.reduce((double a, double b) => a + b),
          closeTo(480.0, 0.5),
        );

        // 3. Every RenderMarkdownTable setter marks layout/paint dirty,
        //    and _TableCellSlot.applyParentData updates a live cell's span
        //    without adding or removing sibling children.
        final GlobalKey cell0Key = GlobalKey();
        final GlobalKey cell10Key = GlobalKey();
        final GlobalKey cell11Key = GlobalKey();
        int liveColspan = 1;
        late StateSetter rebuildTable;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  rebuildTable = setState;
                  return MarkdownTable(
                    columnCount: 2,
                    rowCount: 2,
                    hasHeaderRow: true,
                    textDirection: TextDirection.ltr,
                    minColumnWidth: 24.0,
                    borderColor: borderCol,
                    borderWidth: 1.0,
                    borderRadius: 4.0,
                    headerBackground: headerBg,
                    stripeBackground: stripeBg,
                    cells: <MarkdownTableCell>[
                      MarkdownTableCell(
                        row: 0,
                        column: 0,
                        colspan: liveColspan,
                        isHeader: true,
                        child: SizedBox(key: cell0Key, width: 60, height: 20),
                      ),
                      MarkdownTableCell(
                        row: 1,
                        column: 0,
                        colspan: 1,
                        child: SizedBox(key: cell10Key, width: 60, height: 20),
                      ),
                      MarkdownTableCell(
                        row: 1,
                        column: 1,
                        colspan: 1,
                        child: SizedBox(key: cell11Key, width: 120, height: 20),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
        final RenderMarkdownTable liveRender = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(liveRender.debugHasInteriorVerticalBorder(0, 0), isTrue);
        expect(tester.getSize(find.byKey(cell0Key)).width, closeTo(60.0, 0.5));

        rebuildTable(() {
          liveColspan = 2;
        });
        await tester.pump();
        expect(liveRender.debugHasInteriorVerticalBorder(0, 0), isFalse);
        expect(tester.getSize(find.byKey(cell0Key)).width, closeTo(180.0, 0.5));

        // Layout-affecting setters.
        expect(liveRender.debugNeedsLayout, isFalse);
        liveRender.columnCount = 3;
        expect(liveRender.debugNeedsLayout, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsLayout, isFalse);
        liveRender.rowCount = 3;
        expect(liveRender.debugNeedsLayout, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsLayout, isFalse);
        liveRender.textDirection = TextDirection.rtl;
        expect(liveRender.debugNeedsLayout, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsLayout, isFalse);
        liveRender.minColumnWidth = 36.0;
        expect(liveRender.debugNeedsLayout, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsLayout, isFalse);
        liveRender.minColumnWidth = 48.0;
        expect(liveRender.debugNeedsLayout, isTrue);
        await tester.pump();

        // Paint-affecting setters.
        expect(liveRender.debugNeedsPaint, isFalse);
        liveRender.hasHeaderRow = false;
        expect(liveRender.debugNeedsPaint, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsPaint, isFalse);
        liveRender.borderColor = const Color(0xFFFF0000);
        expect(liveRender.debugNeedsPaint, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsPaint, isFalse);
        liveRender.borderWidth = 2.0;
        expect(liveRender.debugNeedsPaint, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsPaint, isFalse);
        liveRender.borderRadius = 8.0;
        expect(liveRender.debugNeedsPaint, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsPaint, isFalse);
        liveRender.headerBackground = const Color(0xFF00FF00);
        expect(liveRender.debugNeedsPaint, isTrue);
        await tester.pump();
        expect(liveRender.debugNeedsPaint, isFalse);
        liveRender.stripeBackground = const Color(0xFF0000FF);
        expect(liveRender.debugNeedsPaint, isTrue);
        await tester.pump();
      },
    );

    // Mutation: cache `final Canvas canvas = context.canvas;` before
    // `defaultPaint(context, offset)` and reuse it for borders -> painting a
    // composited cell (such as a `RepaintBoundary` or a selected paragraph
    // pushing handle `LeaderLayer`s) stops recording and disposes the
    // pre-child `Canvas`, throwing `StateError` on border paint.
    testWidgets('RenderMarkdownTable obtains a fresh Canvas after painting a '
        'composited child', (WidgetTester tester) async {
      const Color headerBg = Color(0xFF112233);
      const Color stripeBg = Color(0xFF445566);
      const Color borderCol = Color(0xFF778899);

      // 1. Real Flutter PaintingContext with a RepaintBoundary cell:
      //    PaintingContext.paintChild calls stopRecordingIfNeeded(),
      //    disposing the pre-child dart:ui Canvas before borders paint.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: MarkdownTable(
              columnCount: 2,
              rowCount: 3,
              hasHeaderRow: true,
              textDirection: TextDirection.ltr,
              minColumnWidth: 24.0,
              borderColor: borderCol,
              borderWidth: 1.0,
              borderRadius: 6.0,
              headerBackground: headerBg,
              stripeBackground: stripeBg,
              cells: const <MarkdownTableCell>[
                MarkdownTableCell(
                  row: 0,
                  column: 0,
                  colspan: 2,
                  isHeader: true,
                  child: RepaintBoundary(
                    child: SizedBox(width: 240, height: 20),
                  ),
                ),
                MarkdownTableCell(
                  row: 1,
                  column: 0,
                  colspan: 1,
                  child: SizedBox(width: 60, height: 20),
                ),
                MarkdownTableCell(
                  row: 1,
                  column: 1,
                  colspan: 1,
                  child: SizedBox(width: 180, height: 20),
                ),
                MarkdownTableCell(
                  row: 2,
                  column: 0,
                  colspan: 1,
                  child: SizedBox(width: 60, height: 20),
                ),
                MarkdownTableCell(
                  row: 2,
                  column: 1,
                  colspan: 1,
                  child: SizedBox(width: 180, height: 20),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 2. Split spy context marking the pre-child Canvas disposed during
      //    paintChild, confirming backgrounds paint before child painting
      //    and all borders paint on a fresh post-child Canvas.
      final RenderMarkdownTable render = tester
          .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
      final _DisposingSpyCanvas before = _DisposingSpyCanvas();
      final _DisposingSpyCanvas after = _DisposingSpyCanvas();
      render.paint(_SplitCanvasPaintingContext(before, after), Offset.zero);
      expect(before.disposed, isTrue);
      expect(
        before.rects.any(
          (({Rect rect, Color color, PaintingStyle style}) r) =>
              r.color.toARGB32() == headerBg.toARGB32(),
        ),
        isTrue,
      );
      expect(before.lines, isEmpty);
      expect(after.lines, hasLength(4));
      expect(
        after.rrects.any(
          (({RRect rrect, Color color, PaintingStyle style}) r) =>
              r.color.toARGB32() == borderCol.toARGB32() &&
              r.style == PaintingStyle.stroke,
        ),
        isTrue,
      );
    });

    // Mutation: skip child getMinIntrinsicWidth queries when !available.isFinite
    // on tables with spanning cells (passing minContentWidth: 0.0) ->
    // getMaxIntrinsicWidth(double.infinity) returns 310.0 instead of 450.0,
    // failing equality against the laid-out column sum at maxWidth: 600.
    testWidgets(
      'RenderMarkdownTable spanning max intrinsic width matches laid-out width '
      'when spanning minimum raises an unanchored column maximum',
      (WidgetTester tester) async {
        // Column 0 is anchored (min 50, max 200); column 1 is unanchored
        // (floor 20 for both min and max). The colspan-2 cell (min 300, max
        // 310) puts its min excess 300 - (50 + 20) = 230 onto unanchored
        // column 1 -> mins = [50, 250]. Its max excess 310 - (200 + 20) = 90
        // also goes to column 1 -> maxes = [200, 110]. Raising maxes to mins
        // gives [200, 250] (sum 450), which fits available = 600 and equals
        // the unbounded max-content width.
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600.0),
                child: MarkdownTable(
                  columnCount: 2,
                  rowCount: 2,
                  hasHeaderRow: true,
                  textDirection: TextDirection.ltr,
                  minColumnWidth: 20.0,
                  borderColor: const Color(0xFF778899),
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: null,
                  stripeBackground: null,
                  cells: const <MarkdownTableCell>[
                    MarkdownTableCell(
                      row: 0,
                      column: 0,
                      colspan: 2,
                      isHeader: true,
                      child: _CompressibleCell(
                        minWidth: 300,
                        maxWidth: 310,
                        height: 20,
                      ),
                    ),
                    MarkdownTableCell(
                      row: 1,
                      column: 0,
                      colspan: 1,
                      child: _CompressibleCell(
                        minWidth: 50,
                        maxWidth: 200,
                        height: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(table.debugColumnWidths, const <double>[200.0, 250.0]);
        final double laidOutSum = table.debugColumnWidths.fold<double>(
          0.0,
          (double a, double b) => a + b,
        );
        expect(laidOutSum, closeTo(450.0, 1e-6));
        expect(table.size.width, closeTo(450.0, 1e-6));

        final double intrinsicMax = table.getMaxIntrinsicWidth(double.infinity);
        expect(intrinsicMax, closeTo(laidOutSum, 1e-6));
        expect(intrinsicMax, greaterThanOrEqualTo(300.0));
        expect(
          table.getMinIntrinsicWidth(double.infinity),
          closeTo(300.0, 1e-6),
        );
      },
    );

    // Mutations:
    // (a) Treat row == 0 as header when _hasHeaderRow is false -> row 0 paints
    //     headerBg instead of no fill.
    // (b) Offset bodyRow by 1 regardless of _hasHeaderRow -> row 2 paints
    //     stripeBg instead of row 1.
    testWidgets(
      'RenderMarkdownTable with hasHeaderRow: false paints only odd body row '
      '1 with stripeBackground and no headerBackground',
      (WidgetTester tester) async {
        const Color headerBg = Color(0xFF112233);
        const Color stripeBg = Color(0xFF445566);
        const Color borderCol = Color(0xFF778899);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 2,
                rowCount: 3,
                hasHeaderRow: false,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderCol,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: headerBg,
                stripeBackground: stripeBg,
                cells: const <MarkdownTableCell>[
                  MarkdownTableCell(
                    row: 0,
                    column: 0,
                    colspan: 1,
                    child: SizedBox(width: 60, height: 20),
                  ),
                  MarkdownTableCell(
                    row: 0,
                    column: 1,
                    colspan: 1,
                    child: SizedBox(width: 180, height: 20),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 0,
                    colspan: 1,
                    child: SizedBox(width: 60, height: 20),
                  ),
                  MarkdownTableCell(
                    row: 1,
                    column: 1,
                    colspan: 1,
                    child: SizedBox(width: 180, height: 20),
                  ),
                  MarkdownTableCell(
                    row: 2,
                    column: 0,
                    colspan: 1,
                    child: SizedBox(width: 60, height: 20),
                  ),
                  MarkdownTableCell(
                    row: 2,
                    column: 1,
                    colspan: 1,
                    child: SizedBox(width: 180, height: 20),
                  ),
                ],
              ),
            ),
          ),
        );
        final RenderMarkdownTable render = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final _SpyCanvas spy = _SpyCanvas();
        render.paint(_RecordingPaintingContext(spy), Offset.zero);

        final List<({Rect rect, Color color, PaintingStyle style})> fills = spy
            .rects
            .where(
              (({Rect rect, Color color, PaintingStyle style}) r) =>
                  r.style == PaintingStyle.fill,
            )
            .toList();
        expect(fills, hasLength(2));
        expect(
          fills.every(
            (({Rect rect, Color color, PaintingStyle style}) r) =>
                r.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
        );
        expect(
          fills.map(
            (({Rect rect, Color color, PaintingStyle style}) r) => r.rect,
          ),
          unorderedEquals(const <Rect>[
            Rect.fromLTWH(0, 20, 60, 20),
            Rect.fromLTWH(60, 20, 180, 20),
          ]),
        );
        expect(
          fills.any(
            (({Rect rect, Color color, PaintingStyle style}) r) =>
                r.color.toARGB32() == headerBg.toARGB32(),
          ),
          isFalse,
        );
      },
    );

    // Mutations:
    // (a) Query child getMinIntrinsicWidth unconditionally in pass 1 ->
    //     minQueries > 0.
    // (b) Return columnMax without honouring minTotal -> widths stay
    //     [50, 100, 150] (sum 300) instead of [80, 160, 240] (sum 480).
    testWidgets(
      'fitting non-spanning RenderMarkdownTable honours minTotal > Σmax '
      'proportionally without querying child min intrinsic widths',
      (WidgetTester tester) async {
        // Arithmetic from resolveAutoTableColumnWidths(columnMin: [50, 100,
        // 150], columnMax: [50, 100, 150], spanning: [], available: 480,
        // minTotal: 480):
        // - Σmax = 50 + 100 + 150 = 300 <= 480, so pass 1 short-circuits with
        //   zero getMinIntrinsicWidth calls.
        // - Excess minTotal - Σmax = 480 - 300 = 180 distributes in proportion
        //   to columnMax / Σmax:
        //   col 0: 50  + 180 * (50  / 300) = 50  + 30 = 80
        //   col 1: 100 + 180 * (100 / 300) = 100 + 60 = 160
        //   col 2: 150 + 180 * (150 / 300) = 150 + 90 = 240
        //   Sum = 80 + 160 + 240 = 480.
        int minQueries = 0;
        void onMinQuery() {
          minQueries++;
        }

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints.tightFor(width: 480.0),
                child: MarkdownTable(
                  columnCount: 3,
                  rowCount: 1,
                  hasHeaderRow: false,
                  textDirection: TextDirection.ltr,
                  minColumnWidth: 20.0,
                  borderColor: const Color(0xFF778899),
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: null,
                  stripeBackground: null,
                  cells: <MarkdownTableCell>[
                    MarkdownTableCell(
                      row: 0,
                      column: 0,
                      colspan: 1,
                      child: _CompressibleCell(
                        minWidth: 20,
                        maxWidth: 50,
                        height: 20,
                        onMinIntrinsicWidthQuery: onMinQuery,
                      ),
                    ),
                    MarkdownTableCell(
                      row: 0,
                      column: 1,
                      colspan: 1,
                      child: _CompressibleCell(
                        minWidth: 20,
                        maxWidth: 100,
                        height: 20,
                        onMinIntrinsicWidthQuery: onMinQuery,
                      ),
                    ),
                    MarkdownTableCell(
                      row: 0,
                      column: 2,
                      colspan: 1,
                      child: _CompressibleCell(
                        minWidth: 20,
                        maxWidth: 150,
                        height: 20,
                        onMinIntrinsicWidthQuery: onMinQuery,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(minQueries, 0);
        expect(table.debugColumnWidths, const <double>[80.0, 160.0, 240.0]);
        expect(
          table.debugColumnWidths.fold<double>(
            0.0,
            (double a, double b) => a + b,
          ),
          closeTo(480.0, 1e-6),
        );
        expect(table.size.width, closeTo(480.0, 1e-6));
        expect(
          table.getMaxIntrinsicWidth(double.infinity),
          closeTo(300.0, 1e-6),
        );
        expect(minQueries, 0);
      },
    );

    // Mutations:
    // (a) Allocate a fresh SemanticsNode per row on every assemble -> the
    //     first row node id changes after shrinking to 2 rows.
    // (b) Retain stale _rowSemanticsNodes entries past _rowCount -> 3 row
    //     nodes remain after shrinking to 2 rows.
    // (c) Emit a row SemanticsNode for a row with no cells -> 3 row nodes
    //     appear when row 1 has no cells.
    testWidgets(
      'RenderMarkdownTable.assembleSemanticsNode preserves row nodes across '
      'in-place shrinks, prunes stale rows, and skips empty rows',
      (WidgetTester tester) async {
        final SemanticsHandle semHandle = tester.ensureSemantics();
        try {
          Widget buildTable({
            required int rowCount,
            required List<MarkdownTableCell> cells,
          }) {
            return MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: MarkdownTable(
                    columnCount: 2,
                    rowCount: rowCount,
                    hasHeaderRow: true,
                    textDirection: TextDirection.ltr,
                    minColumnWidth: 24.0,
                    borderColor: const Color(0xFF778899),
                    borderWidth: 1.0,
                    borderRadius: 0.0,
                    headerBackground: null,
                    stripeBackground: null,
                    cells: cells,
                  ),
                ),
              ),
            );
          }

          List<SemanticsNode> childrenOf(SemanticsNode node) {
            final List<SemanticsNode> result = <SemanticsNode>[];
            node.visitChildren((SemanticsNode child) {
              result.add(child);
              return true;
            });
            return result;
          }

          // 1. Initial 3-row table.
          await tester.pumpWidget(
            buildTable(
              rowCount: 3,
              cells: const <MarkdownTableCell>[
                MarkdownTableCell(
                  row: 0,
                  column: 0,
                  colspan: 1,
                  isHeader: true,
                  child: SizedBox(width: 100, height: 24, child: Text('H0')),
                ),
                MarkdownTableCell(
                  row: 0,
                  column: 1,
                  colspan: 1,
                  isHeader: true,
                  child: SizedBox(width: 120, height: 24, child: Text('H1')),
                ),
                MarkdownTableCell(
                  row: 1,
                  column: 0,
                  colspan: 1,
                  child: SizedBox(width: 100, height: 32, child: Text('A1')),
                ),
                MarkdownTableCell(
                  row: 1,
                  column: 1,
                  colspan: 1,
                  child: SizedBox(width: 120, height: 32, child: Text('B1')),
                ),
                MarkdownTableCell(
                  row: 2,
                  column: 0,
                  colspan: 1,
                  child: SizedBox(width: 100, height: 40, child: Text('A2')),
                ),
                MarkdownTableCell(
                  row: 2,
                  column: 1,
                  colspan: 1,
                  child: SizedBox(width: 120, height: 40, child: Text('B2')),
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final Finder tableFinder = find.byType(MarkdownTable);
          final RenderMarkdownTable render = tester
              .renderObject<RenderMarkdownTable>(tableFinder);
          final SemanticsNode tableSem1 = tester.getSemantics(tableFinder);
          expect(tableSem1.getSemanticsData().role, SemanticsRole.table);
          final List<SemanticsNode> rows1 = childrenOf(tableSem1);
          expect(rows1, hasLength(3));
          for (int r = 0; r < 3; r++) {
            expect(rows1[r].getSemanticsData().role, SemanticsRole.row);
            expect(childrenOf(rows1[r]), isNotEmpty);
            expect(
              rows1[r].rect,
              Rect.fromLTWH(
                0.0,
                render.debugRowTops[r],
                render.size.width,
                render.debugRowHeights[r],
              ),
            );
          }
          final int firstRowId = rows1[0].id;

          // 2. Shrink in place to 2 rows with distinct dimensions.
          await tester.pumpWidget(
            buildTable(
              rowCount: 2,
              cells: const <MarkdownTableCell>[
                MarkdownTableCell(
                  row: 0,
                  column: 0,
                  colspan: 1,
                  isHeader: true,
                  child: SizedBox(width: 110, height: 28, child: Text('H0')),
                ),
                MarkdownTableCell(
                  row: 0,
                  column: 1,
                  colspan: 1,
                  isHeader: true,
                  child: SizedBox(width: 130, height: 28, child: Text('H1')),
                ),
                MarkdownTableCell(
                  row: 1,
                  column: 0,
                  colspan: 1,
                  child: SizedBox(width: 110, height: 36, child: Text('A1')),
                ),
                MarkdownTableCell(
                  row: 1,
                  column: 1,
                  colspan: 1,
                  child: SizedBox(width: 130, height: 36, child: Text('B1')),
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          expect(
            identical(
              tester.renderObject<RenderMarkdownTable>(tableFinder),
              render,
            ),
            isTrue,
          );
          final SemanticsNode tableSem2 = tester.getSemantics(tableFinder);
          expect(tableSem2.getSemanticsData().role, SemanticsRole.table);
          final List<SemanticsNode> rows2 = childrenOf(tableSem2);
          expect(rows2, hasLength(2));
          expect(rows2[0].id, firstRowId);
          expect(render.size.width, closeTo(240.0, 1e-6));
          expect(render.debugRowTops, const <double>[0.0, 28.0]);
          expect(render.debugRowHeights, const <double>[28.0, 36.0]);
          for (int r = 0; r < 2; r++) {
            expect(rows2[r].getSemanticsData().role, SemanticsRole.row);
            expect(childrenOf(rows2[r]), isNotEmpty);
            expect(
              rows2[r].rect,
              Rect.fromLTWH(
                0.0,
                render.debugRowTops[r],
                render.size.width,
                render.debugRowHeights[r],
              ),
            );
          }

          // 3. Re-pump with 3 rows where row 1 has no cells.
          await tester.pumpWidget(
            buildTable(
              rowCount: 3,
              cells: const <MarkdownTableCell>[
                MarkdownTableCell(
                  row: 0,
                  column: 0,
                  colspan: 1,
                  isHeader: true,
                  child: SizedBox(width: 110, height: 24, child: Text('H0')),
                ),
                MarkdownTableCell(
                  row: 0,
                  column: 1,
                  colspan: 1,
                  isHeader: true,
                  child: SizedBox(width: 130, height: 24, child: Text('H1')),
                ),
                MarkdownTableCell(
                  row: 2,
                  column: 0,
                  colspan: 1,
                  child: SizedBox(width: 110, height: 34, child: Text('A2')),
                ),
                MarkdownTableCell(
                  row: 2,
                  column: 1,
                  colspan: 1,
                  child: SizedBox(width: 130, height: 34, child: Text('B2')),
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          expect(
            identical(
              tester.renderObject<RenderMarkdownTable>(tableFinder),
              render,
            ),
            isTrue,
          );
          final SemanticsNode tableSem3 = tester.getSemantics(tableFinder);
          expect(tableSem3.getSemanticsData().role, SemanticsRole.table);
          final List<SemanticsNode> rows3 = childrenOf(tableSem3);
          expect(rows3, hasLength(2));
          expect(rows3[0].id, firstRowId);
          expect(rows3[0].getSemanticsData().role, SemanticsRole.row);
          expect(rows3[1].getSemanticsData().role, SemanticsRole.row);
          expect(childrenOf(rows3[0]), isNotEmpty);
          expect(childrenOf(rows3[1]), isNotEmpty);
          expect(
            rows3[0].rect,
            Rect.fromLTWH(
              0.0,
              render.debugRowTops[0],
              render.size.width,
              render.debugRowHeights[0],
            ),
          );
          expect(
            rows3[1].rect,
            Rect.fromLTWH(
              0.0,
              render.debugRowTops[2],
              render.size.width,
              render.debugRowHeights[2],
            ),
          );
        } finally {
          semHandle.dispose();
        }
      },
    );
    // An HTML block nested past the block bound draws its blocks, never a
    // run of its text: the text of 40 nested quotes in the deepest of 32
    // drawn quotes, in the quote colour, and bold text inside 35 `div`s in
    // bold body text. The bound drops no text, so no omission notice is
    // drawn.
    // Mutation: draw a fragment past the bound as a muted run of its text
    // (red: the quote text sits at the start edge in the muted colour and
    // the bold text loses its weight).
    testWidgets('an HTML block past the block bound draws its blocks', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(4000, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      const Color quoteColor = Color(0xFF123456);
      final MarkdownThemeData theme = const MarkdownThemeData.light().copyWith(
        blockquoteForeground: quoteColor,
      );
      final MarkdownBlockMetrics bm = theme.blockMetrics;
      final String source =
          '${'<blockquote>' * 40}<p>Deep quote text</p>'
          '${'</blockquote>' * 40}\n\n'
          '${'<div>' * 35}<b>Deep bold text</b>${'</div>' * 35}\n';

      TextStyle styleOf(String text) {
        final Text widget = tester.widget<Text>(find.text(text));
        TextStyle? found;
        void walk(InlineSpan? span, TextStyle inherited) {
          if (span is! TextSpan) {
            return;
          }
          final TextStyle merged = inherited.merge(span.style);
          if (span.text == text) {
            found = merged;
          }
          for (final InlineSpan child in span.children ?? <InlineSpan>[]) {
            walk(child, merged);
          }
        }

        final TextStyle base = widget.style ?? const TextStyle();
        if (widget.textSpan == null) {
          return base;
        }
        walk(widget.textSpan, base);
        expect(found, isNotNull, reason: 'no span "$text"');
        return found!;
      }

      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.github(),
      ]) {
        final String label = 'resolveHtml ${options.resolveHtml}';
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

        expect(find.text('Deep quote text'), findsOneWidget, reason: label);
        final TextStyle quote = styleOf('Deep quote text');
        expect(quote.color, quoteColor, reason: label);
        expect(
          tester.getTopLeft(find.text('Deep quote text')).dx,
          // The deepest quote draws its bar and inset inside the text's own
          // box, so the text starts past the other 31.
          greaterThanOrEqualTo(
            31 * (bm.blockquoteBorderWidth + bm.blockquotePaddingStart),
          ),
          reason: '$label: inside 32 drawn quotes',
        );

        expect(find.text('Deep bold text'), findsOneWidget, reason: label);
        final TextStyle bold = styleOf('Deep bold text');
        expect(bold.fontWeight, FontWeight.w700, reason: label);
        expect(bold.color, theme.foreground, reason: label);

        expect(find.textContaining('omitted'), findsNothing, reason: label);
      }
    });
  });

  group('margin collapse across anonymous paragraphs, empty paragraphs, and transparent divs', () {
    const MarkdownThemeData lightTheme = MarkdownThemeData.light();
    const MarkdownOptions github = MarkdownOptions.github();
    final double nestedGap =
        lightTheme.blockSpacing *
        lightTheme.blockMetrics.nestedBlockSpacingFactor;

    Widget wrapHost(Widget child) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 800.0, height: 600.0, child: child),
          ),
        ),
      );
    }

    Future<double> measureNonScrollingHeight(
      WidgetTester tester,
      String source,
    ) async {
      await tester.pumpWidget(
        wrapHost(
          SingleChildScrollView(
            child: MarkdownView(
              source,
              key: UniqueKey(),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
              scrollable: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      return tester.getRect(find.byType(MarkdownView)).height;
    }

    Future<double> measureSliverExtent(
      WidgetTester tester,
      String source,
    ) async {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: github,
      );
      await tester.pumpWidget(
        wrapHost(
          CustomScrollView(
            key: UniqueKey(),
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: doc,
                trailingBlockSpacing: false,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final RenderSliverList sliver = tester.allRenderObjects
          .whereType<RenderSliverList>()
          .single;
      return sliver.geometry!.scrollExtent;
    }

    // Mutation: stop blockEdgeChain at AlignedBlockNode -> <div>x</div> + <p>y</p>
    // inserts blockSpacing instead of collapsing to 0.0 through the transparent div.
    testWidgets(
      'collapses anonymous paragraph bottom margin through transparent div against paragraph and heading',
      (WidgetTester tester) async {
        for (final bool scrollable in <bool>[true, false]) {
          // Single HTML block: <div>x</div>\n<p>y</p>
          final Widget sameBlockView = MarkdownView(
            '<div>x</div>\n<p>y</p>',
            key: ValueKey<String>('div-p-$scrollable'),
            options: github,
            padding: EdgeInsets.zero,
            theme: lightTheme,
            selectable: false,
            scrollable: scrollable,
          );
          await tester.pumpWidget(
            wrapHost(
              scrollable
                  ? sameBlockView
                  : SingleChildScrollView(child: sameBlockView),
            ),
          );
          await tester.pump();
          expect(
            tester.getRect(find.text('y')).top -
                tester.getRect(find.text('x')).bottom,
            closeTo(0.0, 0.5),
            reason: '<div>x</div>\\n<p>y</p> (scrollable: $scrollable)',
          );

          // Separate top-level blocks: <div>x</div>\n\n## H
          final Widget headingView = MarkdownView(
            '<div>x</div>\n\n## H',
            key: ValueKey<String>('div-h-$scrollable'),
            options: github,
            padding: EdgeInsets.zero,
            theme: lightTheme,
            selectable: false,
            scrollable: scrollable,
          );
          await tester.pumpWidget(
            wrapHost(
              scrollable
                  ? headingView
                  : SingleChildScrollView(child: headingView),
            ),
          );
          await tester.pump();
          expect(
            tester.getRect(find.text('H')).top -
                tester.getRect(find.text('x')).bottom,
            closeTo(lightTheme.blockSpacing, 0.5),
            reason: '<div>x</div>\\n\\n## H (scrollable: $scrollable)',
          );
        }
      },
    );

    // Mutation: ignore isEmptyParagraphNode in between -> collapses
    // after.<p></p><ul> to 0.0 instead of one unit spacing.
    testWidgets(
      'collapses interior empty paragraphs to one unit spacing and omits gap between bare text and list without empty paragraph',
      (WidgetTester tester) async {
        // <p>a</p><p></p><p>c</p> collapses to one blockSpacing (not 24, not 0).
        await tester.pumpWidget(
          wrapHost(
            const MarkdownView(
              '<p>a</p><p></p><p>c</p>',
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('c')).top -
              tester.getRect(find.text('a')).bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );

        // Direct HTML block: <p></p> between anonymous `after.` and `<ul>`
        // adds one blockSpacing; omitting <p></p> leaves 0.0.
        await tester.pumpWidget(
          wrapHost(
            const MarkdownView(
              '<table><tr><td>cell</td></tr></table>after.<p></p><ul><li>item</li></ul>',
              key: ValueKey<String>('direct-after-empty-p-ul'),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('item')).top -
              tester.getRect(find.text('after.')).bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );

        await tester.pumpWidget(
          wrapHost(
            const MarkdownView(
              '<table><tr><td>cell</td></tr></table>after.<ul><li>item</li></ul>',
              key: ValueKey<String>('direct-after-ul'),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('item')).top -
              tester.getRect(find.text('after.')).bottom,
          closeTo(0.0, 0.5),
        );

        // Inside <div> (nested AlignedBlockNode): <p></p> between anonymous
        // `after.` and `<ul>` adds one nested gap; omitting <p></p> leaves 0.0.
        await tester.pumpWidget(
          wrapHost(
            const MarkdownView(
              '<div>before<table><tr><td>cell</td></tr></table>after.<p></p><ul><li>item</li></ul></div>',
              key: ValueKey<String>('div-after-empty-p-ul'),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('item')).top -
              tester.getRect(find.text('after.')).bottom,
          closeTo(nestedGap, 0.5),
        );

        await tester.pumpWidget(
          wrapHost(
            const MarkdownView(
              '<div>after.<ul><li>item</li></ul></div>',
              key: ValueKey<String>('div-after-ul'),
              options: github,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              selectable: false,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.text('item')).top -
              tester.getRect(find.text('after.')).bottom,
          closeTo(0.0, 0.5),
        );
      },
    );

    // Mutations:
    // (a) Count the last child's bottom margin on a single trailing <p></p> ->
    //     adds an extra unit spacing at the end of document, quote, and div.
    // (b) Ignore leading empty paragraphs -> <p></p>inside and
    //     <div><p></p>inside</div> draw at y == 0 instead of shifted down.
    testWidgets(
      'applies leading and trailing empty-paragraph collapse rules across document, blockquote, and div',
      (WidgetTester tester) async {
        // Trailing <p></p> at document end (both single HTML block and separate
        // top-level blocks, in non-scrolling MarkdownView and SliverMarkdownDocument).
        final double docBaseView = await measureNonScrollingHeight(
          tester,
          '<p>Alpha</p>',
        );
        final double docOneSameView = await measureNonScrollingHeight(
          tester,
          '<p>Alpha</p><p></p>',
        );
        final double docTwoSameView = await measureNonScrollingHeight(
          tester,
          '<p>Alpha</p><p></p><p></p>',
        );
        final double docOneSplitView = await measureNonScrollingHeight(
          tester,
          '<p>Alpha</p>\n\n<p></p>',
        );
        final double docTwoSplitView = await measureNonScrollingHeight(
          tester,
          '<p>Alpha</p>\n\n<p></p>\n\n<p></p>',
        );
        expect(docOneSameView, closeTo(docBaseView, 0.5));
        expect(
          docTwoSameView,
          closeTo(docBaseView + lightTheme.blockSpacing, 0.5),
        );
        expect(docOneSplitView, closeTo(docBaseView, 0.5));
        expect(
          docTwoSplitView,
          closeTo(docBaseView + lightTheme.blockSpacing, 0.5),
        );

        final double docBaseSliver = await measureSliverExtent(
          tester,
          '<p>Alpha</p>',
        );
        final double docOneSliver = await measureSliverExtent(
          tester,
          '<p>Alpha</p>\n\n<p></p>',
        );
        final double docTwoSliver = await measureSliverExtent(
          tester,
          '<p>Alpha</p>\n\n<p></p>\n\n<p></p>',
        );
        expect(docOneSliver, closeTo(docBaseSliver, 0.5));
        expect(
          docTwoSliver,
          closeTo(docBaseSliver + lightTheme.blockSpacing, 0.5),
        );

        // Trailing <p></p> inside a blockquote.
        final double quoteBase = await measureNonScrollingHeight(
          tester,
          '> Alpha',
        );
        final double quoteOne = await measureNonScrollingHeight(
          tester,
          '> Alpha\n>\n> <p></p>',
        );
        final double quoteTwo = await measureNonScrollingHeight(
          tester,
          '> Alpha\n>\n> <p></p>\n>\n> <p></p>',
        );
        expect(quoteOne, closeTo(quoteBase, 0.5));
        expect(quoteTwo, closeTo(quoteBase + nestedGap, 0.5));

        // Trailing <p></p> inside a <div>.
        final double divBase = await measureNonScrollingHeight(
          tester,
          '<div><p>Alpha</p></div>',
        );
        final double divOne = await measureNonScrollingHeight(
          tester,
          '<div><p>Alpha</p><p></p></div>',
        );
        final double divTwo = await measureNonScrollingHeight(
          tester,
          '<div><p>Alpha</p><p></p><p></p></div>',
        );
        expect(divOne, closeTo(divBase, 0.5));
        expect(divTwo, closeTo(divBase + nestedGap, 0.5));

        // Leading <p></p> in direct HTML block, separate top-level blocks, and
        // inside a <div>.
        Future<double> measureLeadingTop(String source) async {
          await tester.pumpWidget(
            wrapHost(
              MarkdownView(
                source,
                key: UniqueKey(),
                options: github,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                selectable: false,
              ),
            ),
          );
          await tester.pump();
          final double originY = tester
              .getTopLeft(find.byType(MarkdownView))
              .dy;
          return tester.getRect(find.text('inside')).top - originY;
        }

        expect(
          await measureLeadingTop('<p></p>inside'),
          closeTo(lightTheme.blockSpacing, 0.5),
        );
        expect(
          await measureLeadingTop('<p></p>\n\ninside'),
          closeTo(lightTheme.blockSpacing, 0.5),
        );
        expect(
          await measureLeadingTop('<div><p></p>inside</div>'),
          closeTo(nestedGap, 0.5),
        );
        expect(await measureLeadingTop('<div>inside</div>'), closeTo(0.0, 0.5));
        expect(
          await measureLeadingTop('<div><p><a id="m"></a></p>inside</div>'),
          closeTo(0.0, 0.5),
        );
      },
    );

    // Mutation: drop the isMarginTransparentContainer guard in
    // _buildBlockColumn's firstVisibleBlockIndex < 0 branch -> visually empty
    // HtmlBlockNode and AlignedBlockNode emit a second trailing gap (24, 21,
    // and 18 instead of 12, 12, and 9).
    testWidgets(
      'does not double-count trailing empty-paragraph gaps inside visually empty html blocks and divs',
      (WidgetTester tester) async {
        Future<double> measureAlphaBetaGap(String source) async {
          await tester.pumpWidget(
            wrapHost(
              MarkdownView(
                source,
                key: UniqueKey(),
                options: github,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                selectable: false,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          return tester.getRect(find.text('Beta')).top -
              tester.getRect(find.text('Alpha')).bottom;
        }

        expect(
          await measureAlphaBetaGap(
            '<p>Alpha</p>\n\n<p></p><p></p>\n\n<p>Beta</p>',
          ),
          closeTo(lightTheme.blockSpacing, 0.5),
        );
        expect(
          await measureAlphaBetaGap(
            '<p>Alpha</p>\n\n<div><p></p><p></p></div>\n\n<p>Beta</p>',
          ),
          closeTo(lightTheme.blockSpacing, 0.5),
        );
        expect(
          await measureAlphaBetaGap(
            '<div><p>Alpha</p><div><p></p><p></p></div><p>Beta</p></div>',
          ),
          closeTo(nestedGap, 0.5),
        );

        final double alphaBaseHeight = await measureNonScrollingHeight(
          tester,
          '<p>Alpha</p>',
        );
        expect(
          await measureNonScrollingHeight(
            tester,
            '<p>Alpha</p>\n\n<p></p><p></p>',
          ),
          closeTo(alphaBaseHeight + lightTheme.blockSpacing, 0.5),
        );
        expect(
          await measureNonScrollingHeight(tester, '<div><p></p><p></p></div>'),
          closeTo(lightTheme.blockSpacing, 0.5),
        );
      },
    );
  });

  group('streaming fallback for rowspan and block-cell tables', () {
    testWidgets(
      'isCanvasSupportedBlock rejects rowspan, block-cell, and captioned '
      'TableNodes and MarkdownView.streaming falls back to MarkdownTable',
      (WidgetTester tester) async {
        // Mutation: omit tableHasRowspan(block) || tableHoldsBlocks(block) ||
        // block.captions.isNotEmpty in streaming_canvas.dart's
        // isCanvasSupportedBlock (rowspan, block-cell, and captioned TableNodes
        // report true, red).
        const MarkdownEngine engine = MarkdownEngine();
        const MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates();

        final TableNode plainGfmTable =
            engine.parse('| A | B |\n| --- | --- |\n| 1 | 2 |\n').blocks.single
                as TableNode;
        expect(isCanvasSupportedBlock(plainGfmTable, delegates), isTrue);

        TableNode parseHtmlTable(String html, MarkdownOptions options) {
          final HtmlBlockNode block =
              engine.parse(html, options: options).blocks.single
                  as HtmlBlockNode;
          return block.resolvedBlocks.single as TableNode;
        }

        final TableNode rowspanTable = parseHtmlTable(
          '<table><tr><td rowspan="2">Span</td><td>R1</td></tr>'
          '<tr><td>R2</td></tr></table>\n',
          const MarkdownOptions.github(),
        );
        expect(isCanvasSupportedBlock(rowspanTable, delegates), isFalse);

        final TableNode blockCellTable = parseHtmlTable(
          '<table><tr><td><p>Cell para</p>'
          '<ul><li>Cell item</li></ul></td></tr></table>\n',
          const MarkdownOptions.github(),
        );
        expect(isCanvasSupportedBlock(blockCellTable, delegates), isFalse);

        final TableNode captionedTable = parseHtmlTable(
          '<table><caption>Cap</caption><tr><td>A</td></tr></table>\n',
          const MarkdownOptions.github().copyWith(
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        );
        expect(isCanvasSupportedBlock(captionedTable, delegates), isFalse);

        // 1. Streaming a plain GFM pipe table uses MarkdownStreamingCanvasLeaf,
        //    then appending an HTML rowspan table mounts widget MarkdownTable.
        final StreamingMarkdownController rowspanStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.github(),
            );
        addTearDown(rowspanStream.dispose);
        rowspanStream.append(
          'Intro paragraph.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                key: const ValueKey<String>('rowspan-stream'),
                controller: rowspanStream,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(MarkdownTable), findsNothing);

        rowspanStream.append(
          '\n<table><tr><td rowspan="2">Span</td><td>R1</td></tr>'
          '<tr><td>R2</td></tr></table>\n',
        );
        rowspanStream.finish();
        await tester.pumpAndSettle();

        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(MarkdownTable), findsAtLeastNWidgets(1));
        expect(find.text('Span'), findsOneWidget);
        expect(find.text('R1'), findsOneWidget);
        expect(find.text('R2'), findsOneWidget);
        final Iterable<RenderMarkdownTable> streamedTables = tester
            .renderObjectList<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(
          streamedTables.any(
            (RenderMarkdownTable t) =>
                t.rowCount == 2 && !t.debugHasInteriorHorizontalBorder(0, 0),
          ),
          isTrue,
        );

        // 2. Streaming plain prose uses MarkdownStreamingCanvasLeaf, then
        //    appending an HTML block-cell table mounts widget MarkdownTable
        //    with block children rendered inside the cell.
        final StreamingMarkdownController blockCellStream =
            StreamingMarkdownController(
              options: const MarkdownOptions.github(),
            );
        addTearDown(blockCellStream.dispose);
        blockCellStream.append(
          'Intro paragraph one.\n\nIntro paragraph two.\n',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                key: const ValueKey<String>('block-cell-stream'),
                controller: blockCellStream,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(MarkdownTable), findsNothing);

        blockCellStream.append(
          '\n<table><tr><td><p>Cell para</p>'
          '<ul><li>Cell item</li></ul></td></tr></table>\n',
        );
        blockCellStream.finish();
        await tester.pumpAndSettle();

        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(find.byType(MarkdownTable), findsOneWidget);
        expect(find.text('Cell para'), findsOneWidget);
        expect(find.text('Cell item'), findsOneWidget);
        expect(find.byType(MarkdownListBullet), findsOneWidget);
      },
    );
  });
}
