import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui show Paragraph;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        BlockQuoteNode,
        DetailsBlockNode,
        FigureBlockNode,
        HeadingNode,
        ListItemNode,
        ListNode,
        ParagraphNode,
        TextNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlFragmentParseCount, debugResetHtmlFragmentParseCount;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        VisibleBlocks,
        containerHorizontalInsets,
        debugNestedInsetPrePassCount,
        isVisuallyEmptyBlock;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownHorizontalOverflowBox,
        MarkdownParagraphLeaf,
        MarkdownRenderEnvironment,
        MarkdownTextLeaf,
        RenderHorizontalOverflowBox,
        RenderMarkdownParagraph,
        isLocalPointInHorizontalBand,
        nestedContainerOverflowBox,
        revealSelectionEndpointInHorizontalOverflow;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show
        MarkdownFlowPadding,
        MarkdownFlowRule,
        RenderMarkdownFlowPadding,
        RenderMarkdownFlowRule;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInteractiveAction;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show
        BulletGeometry,
        MarkdownBulletShape,
        MarkdownListBullet,
        MarkdownTaskCheckboxBaseline,
        RenderMarkdownListBullet,
        RenderMarkdownTaskCheckboxBaseline,
        measureBodyAlphabeticBaseline;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show
        FirstChildBaselineColumn,
        MarkdownBaselineLeaderRow,
        MarkdownItemRow,
        RenderFirstChildBaselineColumn,
        RenderMarkdownBaselineLeaderRow,
        RenderMarkdownItemRow;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;

import 'support/png_data_url.dart';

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

String _readCorpusFile(String relativePath) {
  final String root = _resolveRepoRoot();
  return File('$root/$relativePath').readAsStringSync();
}

Widget _wrapViewport({
  required Size size,
  required Widget child,
  TextDirection textDirection = TextDirection.ltr,
}) {
  return MaterialApp(
    home: Directionality(
      textDirection: textDirection,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: size.width, height: size.height, child: child),
        ),
      ),
    ),
  );
}

List<RenderMarkdownItemRow> _descendantItemRows(RenderObject root) {
  final List<RenderMarkdownItemRow> rows = <RenderMarkdownItemRow>[];
  void visit(RenderObject node) {
    if (node is RenderMarkdownItemRow) {
      rows.add(node);
    }
    node.visitChildren(visit);
  }

  root.visitChildren(visit);
  return rows;
}

bool _hasOverflowingAncestor(RenderObject node) {
  RenderObject? parent = node.parent;
  while (parent != null) {
    if (parent is RenderHorizontalOverflowBox && parent.isOverflowing) {
      return true;
    }
    parent = parent.parent;
  }
  return false;
}

HtmlBlockNode _htmlBlock(String blockId, String literal) =>
    HtmlBlockNode(blockId: blockId, literal: literal);

double _globalAlphabeticBaseline(RenderBox box) {
  final double? baseline = box.getDryBaseline(
    box.constraints,
    TextBaseline.alphabetic,
  );
  expect(baseline, isNotNull);
  return box.localToGlobal(Offset.zero).dy + baseline!;
}

final class _ActualBaselineProbe extends SingleChildRenderObjectWidget {
  const _ActualBaselineProbe({required this.onBaseline, required super.child});

  final ValueChanged<double?> onBaseline;

  @override
  _RenderActualBaselineProbe createRenderObject(BuildContext context) =>
      _RenderActualBaselineProbe(onBaseline);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderActualBaselineProbe renderObject,
  ) {
    renderObject.onBaseline = onBaseline;
  }
}

final class _RenderActualBaselineProbe extends RenderProxyBox {
  _RenderActualBaselineProbe(this.onBaseline);

  ValueChanged<double?> onBaseline;

  @override
  void performLayout() {
    super.performLayout();
    onBaseline(
      child?.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true),
    );
  }
}

double _totalSliverScrollExtent(RenderObject root) {
  double total = 0.0;
  void visit(RenderObject node) {
    if (node is RenderSliver && node.geometry != null) {
      total += node.geometry!.scrollExtent;
      return;
    }
    node.visitChildren(visit);
  }

  root.visitChildren(visit);
  return total;
}

BlockQuoteNode _wrapQuotes(int count, MarkdownBlockNode inner, String prefix) {
  MarkdownBlockNode current = inner;
  for (int i = count - 1; i >= 0; i--) {
    current = BlockQuoteNode(
      blockId: '$prefix-q$i',
      children: <MarkdownBlockNode>[current],
    );
  }
  return current as BlockQuoteNode;
}

final class _CaptureSelectionRegistrar extends SelectionRegistrar {
  Selectable? captured;

  @override
  void add(Selectable selectable) {
    captured = selectable;
  }

  @override
  void remove(Selectable selectable) {
    if (identical(captured, selectable)) {
      captured = null;
    }
  }
}

final class _SpyCanvas implements Canvas {
  final List<Offset> paragraphOffsets = <Offset>[];
  final List<Rect> drawnRects = <Rect>[];

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {
    paragraphOffsets.add(offset);
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    drawnRects.add(rect);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _SpyPaintingContext extends PaintingContext {
  _SpyPaintingContext(this.spyCanvas)
    : super(ContainerLayer(), const Rect.fromLTWH(0.0, 0.0, 400.0, 400.0));

  final _SpyCanvas spyCanvas;

  @override
  Canvas get canvas => spyCanvas;
}

void main() {
  const MarkdownThemeData lightTheme = MarkdownThemeData.light();

  group('Group 1 — Deep-nesting container horizontal overflow', () {
    test('MarkdownBlockMetrics.minNestedContentEm defaults to 12 em and resolves against font size and text scale', () {
      // Mutation: hardcode 160 px instead of 12.0 em, or omit
      // minNestedContentEm from copyWith / lerp / == / hashCode.
      const MarkdownBlockMetrics defaults = MarkdownBlockMetrics();
      expect(defaults.minNestedContentEm, 12.0);
      expect(defaults.effectiveMinNestedContentWidth(16.0), 192.0);
      expect(defaults.effectiveMinNestedContentWidth(20.0), 240.0);
      expect(
        defaults.effectiveMinNestedContentWidth(
          16.0,
          textScaler: const TextScaler.linear(1.5),
        ),
        288.0,
      );

      final MarkdownBlockMetrics custom = defaults.copyWith(
        minNestedContentEm: 10.0,
      );
      expect(custom.minNestedContentEm, 10.0);
      expect(custom, isNot(defaults));
      expect(
        MarkdownBlockMetrics.lerp(defaults, custom, 0.5).minNestedContentEm,
        11.0,
      );
      expect(
        defaults.copyWith(minNestedContentEm: 12.0).hashCode,
        defaults.hashCode,
      );
    });

    testWidgets(
      'container-nesting-cap.md and deep_nesting.md activate one overflow box per deep branch at the exact threshold level with single pre-pass (N1) and zero shallow cost',
      (WidgetTester tester) async {
        // Mutations:
        // (a) pass maxWidth: double.infinity when triggerWidth != null ->
        //     RenderFlex unbounded Expanded assertion on MarkdownItemRow;
        // (b) omit expandedChildWidth / container overflow wrapping ->
        //     RenderFlex overflow at 420 px and zero-width level-64 text;
        // (c) recompute descendant insets per level instead of once per pass ->
        //     debugNestedInsetPrePassCount > 1 for a 64-level blockquote.
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String nestingCapMd = _readCorpusFile(
          'corpus/github/inputs/container-nesting-cap.md',
        );
        final String deepNestingMd = _readCorpusFile(
          'corpus/security/deep_nesting.md',
        );
        final String quoteOnly64 = '${'> ' * 68}Deep quote leaf text.';

        // Shallow 2-level containers mount zero overflow boxes and run zero
        // pre-passes.
        debugNestedInsetPrePassCount = 0;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: const MarkdownView(
              '> > Shallow quote\n\n- Outer\n  - Inner',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(MarkdownHorizontalOverflowBox), findsNothing);
        expect(debugNestedInsetPrePassCount, 0);

        // Single 64-level quote at 420 px: level 13 (index 12) is the sole
        // overflowing box, pre-pass runs exactly once.
        debugNestedInsetPrePassCount = 0;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              quoteOnly64,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(debugNestedInsetPrePassCount, 1);

        final List<RenderHorizontalOverflowBox> boxes420 = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .toList();
        final List<int> overflowingAt420 = <int>[
          for (int i = 0; i < boxes420.length; i++)
            if (boxes420[i].debugIsOverflowing) i,
        ];
        expect(overflowingAt420, <int>[12]);

        // Resize to 900 px: single layout pass moves the sole overflowing box
        // to level 40 (index 39).
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(900.0, 600.0),
            child: MarkdownView(
              quoteOnly64,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> boxes900 = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .toList();
        final List<int> overflowingAt900 = <int>[
          for (int i = 0; i < boxes900.length; i++)
            if (boxes900[i].debugIsOverflowing) i,
        ];
        expect(overflowingAt900, <int>[39]);

        // Full corpus fixtures render cleanly at 420 px and 900 px across
        // MarkdownView (virtualizeContainerItems true & false) and
        // SliverMarkdownDocument.
        for (final String fixture in <String>[nestingCapMd, deepNestingMd]) {
          for (final double width in <double>[420.0, 900.0]) {
            for (final bool virtualize in <bool>[true, false]) {
              await tester.pumpWidget(
                _wrapViewport(
                  size: Size(width, 600.0),
                  child: MarkdownView(
                    fixture,
                    padding: EdgeInsets.zero,
                    theme: lightTheme,
                    renderOptions: MarkdownRenderOptions(
                      virtualizeContainerItems: virtualize,
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
            }

            final MarkdownDocument doc = const MarkdownEngine().parse(fixture);
            await tester.pumpWidget(
              _wrapViewport(
                size: Size(width, 600.0),
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: doc,
                      padding: EdgeInsets.zero,
                      theme: lightTheme,
                    ),
                  ],
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets(
      'mixed sibling-plus-deep fixture keeps shallow siblings un-scrolled, reveals deep match in LTR and RTL, and prevents inner item-row promotion during pan',
      (WidgetTester tester) async {
        // Mutations:
        // (a) wrap the outer list as overflowing -> shallow siblings sit inside
        //     an overflowing RenderHorizontalOverflowBox;
        // (b) omit paintInsideHorizontalScroll _boxPaintsForOwnChange
        //     suppression -> inner RenderMarkdownItemRows promote after 2 pans.
        final String mixedDeep =
            '- Shallow sibling\n'
            '- ${'> ' * 32}Deep needle\n'
            '- Trailing sibling';

        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 600.0),
              textDirection: dir,
              child: MarkdownView(
                mixedDeep,
                key: ValueKey<TextDirection>(dir),
                controller: controller,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final RenderBox shallow1 = tester.renderObject<RenderBox>(
            find.text('Shallow sibling'),
          );
          final RenderBox shallow2 = tester.renderObject<RenderBox>(
            find.text('Trailing sibling'),
          );
          expect(_hasOverflowingAncestor(shallow1), isFalse);
          expect(_hasOverflowingAncestor(shallow2), isFalse);
          // Shallow siblings span full viewport width minus one list gutter
          // (420 - 26 = 394 px).
          expect(shallow1.size.width, closeTo(394.0, 1.0));
          expect(shallow2.size.width, closeTo(394.0, 1.0));

          final List<RenderHorizontalOverflowBox> overflowing = tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              )
              .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
              .toList();
          expect(overflowing, hasLength(1));

          final List<MarkdownTextMatch> matches = controller.find(
            'Deep needle',
          );
          expect(matches, hasLength(1));
          final Future<MarkdownRevealResult> revealFuture = controller
              .revealMatch(matches.single);
          await tester.pumpAndSettle();
          final MarkdownRevealResult revealed = await revealFuture;
          expect(revealed, MarkdownRevealResult.matchShown);
          expect(overflowing.single.debugScrollOffset, greaterThan(0.0));

          final RenderBox leafBox = tester.renderObject<RenderBox>(
            find.text('Deep needle'),
          );
          final Rect leafGlobal =
              leafBox.localToGlobal(Offset.zero) & leafBox.size;
          expect(
            leafGlobal.overlaps(const Rect.fromLTWH(0.0, 0.0, 420.0, 600.0)),
            isTrue,
          );
          // Leaf quote box has 12 em (192 px) content + 30 px quote padding.
          expect(leafBox.size.width, greaterThanOrEqualTo(192.0));
        }

        // Virtualized top-level list (20 items) with one deeply nested item:
        // shallow items mount no overflow boxes, deep item scrolls cleanly.
        final StringBuffer virtualMd = StringBuffer();
        for (int i = 1; i <= 20; i++) {
          if (i == 2) {
            virtualMd.writeln('- ${'> ' * 32}Deep virtual needle');
          } else {
            virtualMd.writeln('- Virtual item $i');
          }
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              virtualMd.toString(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          _hasOverflowingAncestor(
            tester.renderObject<RenderBox>(find.text('Virtual item 1')),
          ),
          isFalse,
        );
        expect(
          tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              )
              .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing),
          hasLength(1),
        );

        // Trackpad pan over 4 frames on a 30-level nested list promotes 0 inner
        // RenderMarkdownItemRows.
        final StringBuffer deepListMd = StringBuffer();
        for (int i = 0; i < 30; i++) {
          deepListMd.writeln('${'  ' * i}- Level ${i + 1}');
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              deepListMd.toString(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox listOverflow = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere(
              (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
            );
        final List<RenderMarkdownItemRow> innerRows = _descendantItemRows(
          listOverflow,
        );
        expect(innerRows, isNotEmpty);

        final Offset panPoint = listOverflow.localToGlobal(
          Offset(listOverflow.size.width * 0.5, 24.0),
        );
        final TestPointer pointer = TestPointer(1, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(pointer.panZoomStart(panPoint));
        for (int frame = 1; frame <= 4; frame++) {
          await tester.sendEventToBinding(
            pointer.panZoomUpdate(panPoint, pan: Offset(-40.0 * frame, 0.0)),
          );
          await tester.pump();
        }
        await tester.sendEventToBinding(pointer.panZoomEnd());
        await tester.pump();

        expect(listOverflow.debugScrollOffset, greaterThan(0.0));
        for (final RenderMarkdownItemRow row in innerRows) {
          expect(row.isPromoted, isFalse);
        }
      },
    );

    testWidgets('ordered list uses widest marker width across all items (N2)', (
      WidgetTester tester,
    ) async {
      // Mutation: compute ordered marker width per item (index + 1) instead
      // of across the full list (itemCount) -> item 1 and item 15 content
      // edges shift horizontally.
      final StringBuffer orderedMd = StringBuffer();
      for (int i = 1; i <= 15; i++) {
        orderedMd.writeln('$i. Ordered entry $i');
      }
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(420.0, 600.0),
          child: MarkdownView(
            orderedMd.toString(),
            padding: EdgeInsets.zero,
            theme: lightTheme,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final double item1X = tester
          .renderObject<RenderBox>(find.text('Ordered entry 1'))
          .localToGlobal(Offset.zero)
          .dx;
      final double item15X = tester
          .renderObject<RenderBox>(find.text('Ordered entry 15'))
          .localToGlobal(Offset.zero)
          .dx;
      expect((item1X - item15X).abs(), lessThanOrEqualTo(0.01));
    });

    testWidgets(
      'RenderMarkdownStreamingCanvas registers deep quote/list horizontal scroll regions and pans in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: omit _CanvasBlockQuoteLayout / _CanvasListLayout scroll
        // regions in RenderMarkdownStreamingCanvas -> debugHorizontalScrollRegions
        // is empty, pan leaves scrollX == 0.0, and leaf text is crushed to 0 px.
        final String nestingCapMd = _readCorpusFile(
          'corpus/github/inputs/container-nesting-cap.md',
        );
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          final StreamingMarkdownController streamCtrl =
              StreamingMarkdownController();
          addTearDown(streamCtrl.dispose);
          streamCtrl.append(nestingCapMd);
          streamCtrl.finish();

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 600.0),
              textDirection: dir,
              child: MarkdownView.streaming(
                key: ValueKey<TextDirection>(dir),
                controller: streamCtrl,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final RenderMarkdownStreamingCanvas canvas = tester
              .renderObject<RenderMarkdownStreamingCanvas>(
                find.byType(MarkdownStreamingCanvasLeaf),
              );
          final regions = canvas.debugHorizontalScrollRegions;
          expect(regions, hasLength(2));
          // 64-level quote at 420 px: levels 0..11 yield 12 px end padding
          // (420 - 12 * 18 = 204 < 18 + 192), overflowing at level 12 with
          // expandedChildWidth = 52 * 18 + 192 = 1128 and
          // maxScrollOffset = 1128 - 204 = 924.0.
          expect(regions[0].maxScrollOffset, closeTo(924.0, 0.5));
          expect(regions[1].maxScrollOffset, greaterThan(400.0));

          final Offset quoteHit = canvas.localToGlobal(
            Offset(
              regions[0].blockRect.center.dx,
              regions[0].blockRect.top + 40.0,
            ),
          );
          final TestPointer pointer = TestPointer(
            1,
            PointerDeviceKind.trackpad,
          );
          await tester.sendEventToBinding(pointer.panZoomStart(quoteHit));
          await tester.sendEventToBinding(
            pointer.panZoomUpdate(
              quoteHit,
              pan: Offset(dir == TextDirection.rtl ? 120.0 : -120.0, 0.0),
            ),
          );
          await tester.pump();
          await tester.sendEventToBinding(pointer.panZoomEnd());
          await tester.pump();

          expect(
            canvas.debugHorizontalScrollOffsetOf(regions[0].blockId),
            closeTo(120.0, 1.0),
          );

          final deepRun = canvas.debugTextRuns.firstWhere(
            (r) => r.plainText.contains('Deep quote past 64 levels'),
          );
          expect(deepRun.width, greaterThanOrEqualTo(190.0));
        }
      },
    );

    testWidgets(
      'container-mode RenderHorizontalOverflowBox computes intrinsic width and height across trigger threshold',
      (WidgetTester tester) async {
        // Mutation: delete the _triggerWidth != null && _expandedChildWidth !=
        // null branches in computeMinIntrinsicWidth, computeMaxIntrinsicWidth,
        // computeMinIntrinsicHeight, or computeMaxIntrinsicHeight -> intrinsic
        // width returns 80.0 instead of 400.0 and intrinsic height at 180.0
        // omits scrollbarBandExtent.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(300.0, 200.0),
            child: nestedContainerOverflowBox(
              triggerWidth: 220.0,
              expandedChildWidth: 400.0,
              showScrollbar: true,
              theme: lightTheme,
              child: const SizedBox(width: 80.0, height: 50.0),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final MarkdownChromeMetrics cm = lightTheme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;
        expect(box.getMinIntrinsicWidth(double.infinity), closeTo(400.0, 0.01));
        expect(box.getMaxIntrinsicWidth(double.infinity), closeTo(400.0, 0.01));
        expect(
          box.getMinIntrinsicHeight(180.0),
          closeTo(50.0 + bandExtent, 0.01),
        );
        expect(
          box.getMaxIntrinsicHeight(180.0),
          closeTo(50.0 + bandExtent, 0.01),
        );
        expect(box.getMinIntrinsicHeight(300.0), closeTo(50.0, 0.01));
        expect(box.getMaxIntrinsicHeight(300.0), closeTo(50.0, 0.01));
      },
    );

    testWidgets(
      'accounts for FigureBlockNode, DetailsBlockNode, AlertNode, DefinitionListNode, and FootnoteDefinitionNode insets and overflow wrapping in deep nesting',
      (WidgetTester tester) async {
        // Mutations:
        // (a) assign 0.0 own inset to FigureBlockNode, DetailsBlockNode,
        //     AlertNode, DefinitionListNode, or FootnoteDefinitionNode in
        //     populateNestedInsetMemo -> expandedChildWidth under-expands and
        //     leaf width drops below 12 em (192 px);
        // (b) return false in _hasDeepNesting or omit
        //     _maybeWrapNestedContainerOverflow in _buildAlert or
        //     _buildDefinitionList -> zero overflowing boxes and RenderFlex
        //     overflow / crushed leaf.
        const double minContentW = 192.0;

        // 1. FigureBlockNode inside deep quotes: 14 px fixed inset.
        final MarkdownDocument figDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            _wrapQuotes(
              15,
              FigureBlockNode(
                blockId: 'fig-1',
                children: <MarkdownBlockNode>[
                  _wrapQuotes(
                    3,
                    const ParagraphNode(
                      blockId: 'fig-leaf',
                      children: <MarkdownInlineNode>[
                        TextNode('Deep figure leaf'),
                      ],
                    ),
                    'fig-in',
                  ),
                ],
              ),
              'fig-out',
            ),
          ],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: figDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> figOverflows = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(figOverflows, hasLength(1));
        expect(
          figOverflows.single.child!.size.width,
          closeTo(6 * 18.0 + 14.0 + minContentW, 0.5),
        );
        expect(
          tester
              .renderObject<RenderBox>(find.text('Deep figure leaf'))
              .size
              .width,
          greaterThanOrEqualTo(minContentW - 0.5),
        );

        // 2. DetailsBlockNode inside deep quotes: 14 px fixed inset.
        final MarkdownDocument detailsDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            _wrapQuotes(
              15,
              DetailsBlockNode(
                blockId: 'det-1',
                summary: 'Deep details',
                initiallyOpen: true,
                children: <MarkdownBlockNode>[
                  _wrapQuotes(
                    3,
                    const ParagraphNode(
                      blockId: 'det-leaf',
                      children: <MarkdownInlineNode>[
                        TextNode('Deep details leaf'),
                      ],
                    ),
                    'det-in',
                  ),
                ],
              ),
              'det-out',
            ),
          ],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: detailsDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> detailsOverflows = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(detailsOverflows, hasLength(1));
        expect(
          detailsOverflows.single.child!.size.width,
          closeTo(6 * 18.0 + 14.0 + minContentW, 0.5),
        );
        expect(
          tester
              .renderObject<RenderBox>(find.text('Deep details leaf'))
              .size
              .width,
          greaterThanOrEqualTo(minContentW - 0.5),
        );

        // 3. Nested AlertNode (default and custom alertBuilder).
        MarkdownBlockNode alertChain = const ParagraphNode(
          blockId: 'al-leaf',
          children: <MarkdownInlineNode>[TextNode('Deep alert leaf')],
        );
        for (int i = 13; i >= 0; i--) {
          alertChain = AlertNode(
            blockId: 'al-$i',
            kind: AlertKind.note,
            title: 'Note',
            children: <MarkdownBlockNode>[alertChain],
          );
        }
        final MarkdownDocument alertDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[alertChain],
        );
        for (final bool useBuilder in <bool>[false, true]) {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 600.0),
              child: MarkdownView.document(
                key: ValueKey<bool>(useBuilder),
                document: alertDoc,
                padding: EdgeInsets.zero,
                theme: lightTheme,
                delegates: useBuilder
                    ? MarkdownBuilderDelegates(
                        alertBuilder:
                            (BuildContext ctx, AlertNode node, Widget body) =>
                                Container(
                                  padding: const EdgeInsets.only(
                                    left: 18.0,
                                    right: 14.0,
                                  ),
                                  child: body,
                                ),
                      )
                    : const MarkdownBuilderDelegates(),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final List<RenderHorizontalOverflowBox> alertOverflows = tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              )
              .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
              .toList();
          expect(alertOverflows, hasLength(1));
          expect(
            tester
                .renderObject<RenderBox>(find.text('Deep alert leaf'))
                .size
                .width,
            greaterThanOrEqualTo(minContentW - 0.5),
          );
        }

        // 4. Nested DefinitionListNode.
        MarkdownBlockNode defChain = const ParagraphNode(
          blockId: 'dl-leaf',
          children: <MarkdownInlineNode>[TextNode('Deep def leaf')],
        );
        for (int i = 11; i >= 0; i--) {
          defChain = DefinitionListNode(
            blockId: 'dl-$i',
            groups: <DefinitionGroup>[
              DefinitionGroup(
                term: const <MarkdownInlineNode>[TextNode('Term')],
                definitions: <List<MarkdownBlockNode>>[
                  <MarkdownBlockNode>[defChain],
                ],
              ),
            ],
          );
        }
        final MarkdownDocument defDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[defChain],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: defDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> defOverflows = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(defOverflows, hasLength(1));
        expect(
          tester.renderObject<RenderBox>(find.text('Deep def leaf')).size.width,
          greaterThanOrEqualTo(minContentW - 0.5),
        );

        // 5. FootnoteDefinitionNode inside deep quotes:
        // footnoteGutterWidth (24) + footnoteGutterGap (8) = 32 px own inset.
        final double expectedFnInset =
            lightTheme.blockMetrics.footnoteGutterWidth +
            lightTheme.blockMetrics.footnoteGutterGap;
        final MarkdownDocument fnDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            _wrapQuotes(
              15,
              FootnoteSectionNode(
                blockId: 'fn-sec',
                definitions: <FootnoteDefinitionNode>[
                  FootnoteDefinitionNode(
                    blockId: 'fn-def',
                    label: '1',
                    index: 1,
                    referenceCount: 1,
                    children: <MarkdownBlockNode>[
                      _wrapQuotes(
                        3,
                        const ParagraphNode(
                          blockId: 'fn-leaf',
                          children: <MarkdownInlineNode>[
                            TextNode('Deep fn leaf'),
                          ],
                        ),
                        'fn-in',
                      ),
                    ],
                  ),
                ],
              ),
              'fn-out',
            ),
          ],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: fnDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> fnOverflows = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(fnOverflows, hasLength(1));
        expect(
          fnOverflows.single.child!.size.width,
          closeTo(6 * 18.0 + expectedFnInset + minContentW, 0.5),
        );
        expect(
          tester.renderObject<RenderBox>(find.text('Deep fn leaf')).size.width,
          greaterThanOrEqualTo(minContentW - 0.5),
        );
      },
    );

    testWidgets(
      'multi-ancestor widget selection auto-scrolls and band-checks both inner code box and outer deep container',
      (WidgetTester tester) async {
        // Mutation: break out of the ancestor while-loop after the first
        // RenderHorizontalOverflowBox in revealSelectionEndpointInHorizontalOverflow
        // or isLocalPointInHorizontalBand -> outerBox stays at 0.0 on reveal
        // and band check returns true when outerBox clips the inner start edge.
        final String wideCode = 'final String wide = "${'a' * 100}";';
        final MarkdownBlockNode level12Content = BlockQuoteNode(
          blockId: 'q12',
          children: <MarkdownBlockNode>[
            _wrapQuotes(
              3,
              CodeBlockNode(
                blockId: 'inner-code',
                literal: '$wideCode\n',
                isFenced: true,
              ),
              'branch-a',
            ),
            _wrapQuotes(
              12,
              const ParagraphNode(
                blockId: 'deep-leaf',
                children: <MarkdownInlineNode>[TextNode('Deep sibling leaf')],
              ),
              'branch-b',
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[_wrapQuotes(12, level12Content, 'outer')],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: doc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(2));
        final RenderHorizontalOverflowBox outerBox = overflowing[0];
        final RenderHorizontalOverflowBox innerBox = overflowing[1];
        expect(outerBox.debugMaxScrollOffset, greaterThan(200.0));
        expect(innerBox.debugMaxScrollOffset, greaterThan(200.0));

        final RenderBox codeLeaf = tester.renderObject<RenderBox>(
          find.text(wideCode),
        );
        final bool revealed = revealSelectionEndpointInHorizontalOverflow(
          codeLeaf,
          SelectionPoint(
            localPosition: Offset(codeLeaf.size.width, 16.0),
            lineHeight: 16.0,
            handleType: TextSelectionHandleType.right,
          ),
        );
        expect(revealed, isTrue);
        expect(innerBox.debugScrollOffset, greaterThan(0.0));
        expect(outerBox.debugScrollOffset, greaterThan(0.0));

        // Reset inner to 0 and scroll outer to max so codeLeaf's left edge
        // sits inside innerBox's visible band yet outside outerBox's band.
        innerBox.scrollBy(-innerBox.debugMaxScrollOffset);
        outerBox.scrollBy(outerBox.debugMaxScrollOffset);
        await tester.pump();
        expect(innerBox.debugScrollOffset, 0.0);
        expect(
          isLocalPointInHorizontalBand(codeLeaf, const Offset(0.0, 8.0)),
          isFalse,
        );
      },
    );

    testWidgets(
      'RenderMarkdownStreamingCanvas handles nested-container selection, inner-before-outer reveal, boundary handoff, and container-width rules',
      (WidgetTester tester) async {
        // Mutations:
        // (a) reveal outerOverflowId before overflowId in dispatchSelectionEvent
        //     -> outer scrolls instead of inner when extending into visible code;
        // (b) omit directional boundary handoff in _createCanvasPanRecognizer
        //     or PointerScrollEvent -> pan/wheel at inner boundary fails to
        //     scroll enclosing quote;
        // (c) omit outerOverflowBlockId / overflowBlockId on canvas quote/list
        //     layouts, _ensureSlices, or _isEndpointInHorizontalBand -> slice
        //     offsets fail to shift with outer scroll and off-band handle stays
        //     mounted;
        // (d) paint heading dividers or thematic breaks at _laidOutContentWidth
        //     -> rules cross RTL quote border/padding.
        final String wideWords = List<String>.generate(
          80,
          (int i) => 'word${i.toString().padLeft(2, '0')}',
        ).join(' ');
        // At 420 px, outerQuoteRegion starts at quote index 12 (viewportLeft
        // 12 * 18 = 216, viewportWidth 204). Place wideWords at 13 quotes
        // (dx = 234 inside outerQuoteRegion) and offscreenCode at 26 quotes
        // (dx = 468 > 420, maxScrollOffset = 14 * 18 + 192 - 204 = 240.0).
        final String deepQuoteLines = List<String>.generate(
          26,
          (_) => '>',
        ).join(' ');
        final String deepListPrefix = List<String>.generate(
          19,
          (int i) => '${'  ' * i}- Level $i',
        ).join('\n');
        final String offscreenCode = 'offscreen_${'q' * 120}';
        final String md =
            '${'> ' * 13}```\n'
            '${'> ' * 13}$wideWords\n'
            '${'> ' * 13}```\n'
            '${'> ' * 13}\n'
            '$deepQuoteLines ```\n'
            '$deepQuoteLines $offscreenCode\n'
            '$deepQuoteLines ```\n'
            '$deepQuoteLines\n'
            '$deepQuoteLines Deepest quote leaf\n\n'
            '$deepListPrefix\n'
            '${'  ' * 19}- Deep list leaf';

        final MarkdownDocument doc = const MarkdownEngine().parse(md);
        final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: doc,
                themeOverride: lightTheme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(payload.dispose);
        final _CaptureSelectionRegistrar registrar =
            _CaptureSelectionRegistrar();

        tester.view.physicalSize = const Size(420.0, 1600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 1600.0),
            child: SelectionRegistrarScope(
              registrar: registrar,
              child: Builder(
                builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
                  listenable: payload,
                  ambientTheme: lightTheme,
                  environment: MarkdownRenderEnvironment.resolve(context),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(registrar.captured, isNotNull);

        final Selectable selectable = registrar.captured!;
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final regions = canvas.debugHorizontalScrollRegions;
        // Inner code block (registered ahead of enclosing quote), outer quote,
        // and outer deep list.
        expect(regions.length, greaterThanOrEqualTo(3));
        final innerCodeRegion = regions[0];
        final outerQuoteRegion = regions[1];
        final deepListRegion = regions[2];
        expect(innerCodeRegion.maxScrollOffset, greaterThan(400.0));
        expect(outerQuoteRegion.maxScrollOffset, greaterThan(200.0));
        expect(deepListRegion.maxScrollOffset, greaterThan(100.0));

        // 0. Off-screen nested code block at outerScroll == 0 is clipped out of
        // _hScrollRegionsById so only outerOverflowBlockId suppresses handles.
        final LayerLink startLink = LayerLink();
        final LayerLink endLink = LayerLink();
        selectable.pushHandleLayers(startLink, endLink);
        final offscreenRun = canvas.debugTextRuns.firstWhere(
          (r) => r.plainText.startsWith('offscreen_'),
        );
        selectable.dispatchSelectionEvent(
          SelectParagraphSelectionEvent(
            globalPosition: canvas.localToGlobal(
              offscreenRun.offset + const Offset(4.0, 8.0),
            ),
            absorb: false,
          ),
        );
        await tester.pump();
        expect(canvas.debugHasStartHandleLayer, isFalse);
        expect(canvas.debugHasEndHandleLayer, isFalse);

        // 1. Extending selection inside visible code scrolls inner BEFORE outer.
        final codeRun0 = canvas.debugTextRuns.firstWhere(
          (r) => r.plainText.startsWith('word00'),
        );
        final Offset codeStartGlobal = canvas.localToGlobal(
          codeRun0.offset + const Offset(4.0, 8.0),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(globalPosition: codeStartGlobal),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(globalPosition: codeStartGlobal),
        );
        for (int c = 0; c < 30; c++) {
          selectable.dispatchSelectionEvent(
            const GranularlyExtendSelectionEvent(
              forward: true,
              isEnd: true,
              granularity: TextGranularity.character,
            ),
          );
        }
        await tester.pump();
        expect(
          canvas.debugHorizontalScrollOffsetOf(innerCodeRegion.blockId),
          greaterThan(0.0),
        );
        expect(
          canvas.debugHorizontalScrollOffsetOf(outerQuoteRegion.blockId),
          0.0,
        );

        // 2. Handle band check + _ensureSlices outer shift on outer scroll.
        // Reset selection onto start of codeRun0 at innerScroll == 0 by panning
        // inner back to 0 first.
        final Offset innerHit = canvas.localToGlobal(
          innerCodeRegion.blockRect.center,
        );
        final TestPointer innerPtr = TestPointer(
          10,
          PointerDeviceKind.trackpad,
        );
        await tester.sendEventToBinding(innerPtr.panZoomStart(innerHit));
        await tester.sendEventToBinding(
          innerPtr.panZoomUpdate(innerHit, pan: const Offset(10000.0, 0.0)),
        );
        await tester.sendEventToBinding(innerPtr.panZoomEnd());
        await tester.pump();
        expect(
          canvas.debugHorizontalScrollOffsetOf(innerCodeRegion.blockId),
          0.0,
        );

        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(globalPosition: codeStartGlobal),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(
            globalPosition: codeStartGlobal + const Offset(16.0, 0.0),
          ),
        );
        await tester.pump();
        expect(canvas.debugHasStartHandleLayer, isTrue);
        final double codeDxBeforeOuter = canvas.debugTextRuns
            .firstWhere((r) => r.plainText.startsWith('word00'))
            .offset
            .dx;

        // Pan outer quote below the code block to scroll outer by 100 px.
        final Offset outerOnlyHit = canvas.localToGlobal(
          Offset(
            outerQuoteRegion.blockRect.center.dx,
            outerQuoteRegion.blockRect.bottom - 30.0,
          ),
        );
        final TestPointer outerPtr = TestPointer(
          11,
          PointerDeviceKind.trackpad,
        );
        await tester.sendEventToBinding(outerPtr.panZoomStart(outerOnlyHit));
        await tester.sendEventToBinding(
          outerPtr.panZoomUpdate(outerOnlyHit, pan: const Offset(-100.0, 0.0)),
        );
        await tester.sendEventToBinding(outerPtr.panZoomEnd());
        await tester.pump();
        expect(
          canvas.debugHorizontalScrollOffsetOf(outerQuoteRegion.blockId),
          closeTo(100.0, 1.0),
        );
        final double codeDxAfterOuter = canvas.debugTextRuns
            .firstWhere((r) => r.plainText.startsWith('word00'))
            .offset
            .dx;
        expect(codeDxBeforeOuter - codeDxAfterOuter, closeTo(100.0, 1.0));
        // Code start endpoint sits left of outerQuoteRegion.viewportLeft ->
        // start handle suppressed solely by outerOverflowBlockId.
        expect(canvas.debugHasStartHandleLayer, isFalse);

        // 3. Directional boundary handoff (pan and horizontal wheel) over inner
        // code block at innerScroll == 0 hands off to outer quote (at 100 px).
        final refreshedInner = canvas.debugHorizontalScrollRegions.firstWhere(
          (r) => r.blockId == innerCodeRegion.blockId,
        );
        final Offset handoffHit = canvas.localToGlobal(
          refreshedInner.blockRect.center,
        );
        final TestPointer handoffPan = TestPointer(
          12,
          PointerDeviceKind.trackpad,
        );
        await tester.sendEventToBinding(handoffPan.panZoomStart(handoffHit));
        await tester.sendEventToBinding(
          handoffPan.panZoomUpdate(handoffHit, pan: const Offset(40.0, 0.0)),
        );
        await tester.sendEventToBinding(handoffPan.panZoomEnd());
        await tester.pump();
        expect(
          canvas.debugHorizontalScrollOffsetOf(outerQuoteRegion.blockId),
          closeTo(60.0, 1.0),
        );

        // Send horizontal wheel directly at handoffHit via PointerScrollEvent.
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: handoffHit,
            scrollDelta: const Offset(-20.0, 0.0),
          ),
        );
        await tester.pump();
        expect(
          canvas.debugHorizontalScrollOffsetOf(outerQuoteRegion.blockId),
          closeTo(40.0, 1.0),
        );

        // 4. Deep list selection reveals deep list overflow region.
        final listLeafRun = canvas.debugTextRuns.firstWhere(
          (r) => r.plainText.contains('Deep list leaf'),
        );
        final Offset listLeafGlobal = canvas.localToGlobal(
          listLeafRun.offset + const Offset(4.0, 8.0),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forStart(globalPosition: listLeafGlobal),
        );
        selectable.dispatchSelectionEvent(
          SelectionEdgeUpdateEvent.forEnd(globalPosition: listLeafGlobal),
        );
        await tester.pump();
        expect(
          canvas.debugHorizontalScrollOffsetOf(deepListRegion.blockId),
          greaterThan(0.0),
        );

        // 5. RTL blockquote heading divider and thematic break paint at
        // container inner width (390 px), never full canvas width (420 px).
        final MarkdownDocument rtlRuleDoc = const MarkdownEngine().parse(
          '> # RTL Heading\n>\n> ---',
        );
        final ValueNotifier<MarkdownStreamingCanvasPayload> rtlPayload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: rtlRuleDoc,
                themeOverride: lightTheme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(rtlPayload.dispose);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 300.0),
            textDirection: TextDirection.rtl,
            child: Builder(
              builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
                listenable: rtlPayload,
                ambientTheme: lightTheme,
                environment: MarkdownRenderEnvironment.resolve(context),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas rtlCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _SpyCanvas spy = _SpyCanvas();
        rtlCanvas.debugPaintDirect(spy);
        final List<Rect> rules = spy.drawnRects
            .where((Rect r) => r.height == 1.0 && r.width > 100.0)
            .toList();
        expect(rules, hasLength(2));
        for (final Rect rule in rules) {
          expect(rule.left, closeTo(12.0, 0.01));
          expect(rule.width, closeTo(390.0, 0.01));
          expect(rule.right, lessThan(416.0));
        }
      },
    );

    testWidgets(
      'deep quote overflow box extends flush to the column end in LTR and RTL at 420 and 900 px',
      (WidgetTester tester) async {
        // Mutation: omit yieldSpec on _buildBlockQuote's MarkdownFlowPadding ->
        // outer levels keep 12 px end padding so LTR box right stops short of
        // the column end (336.0 at 420 px) and RTL box left sits at 84.0.
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String deepNestingMd = _readCorpusFile(
          'corpus/security/deep_nesting.md',
        );
        const List<(double, double, double)> cases = <(double, double, double)>[
          (420.0, 216.0, 204.0),
          (900.0, 702.0, 198.0),
        ];
        for (final (double width, double startInset, double bandWidth)
            in cases) {
          for (final TextDirection dir in <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            await tester.pumpWidget(
              _wrapViewport(
                size: Size(width, 600.0),
                textDirection: dir,
                child: MarkdownView(
                  deepNestingMd,
                  key: ValueKey<String>('t24a-$width-${dir.name}'),
                  padding: EdgeInsets.zero,
                  theme: lightTheme,
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderHorizontalOverflowBox quoteBox = tester
                .renderObjectList<RenderHorizontalOverflowBox>(
                  find.ancestor(
                    of: find.textContaining('Deep blockquote leaf'),
                    matching: find.byType(MarkdownHorizontalOverflowBox),
                  ),
                )
                .singleWhere(
                  (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
                );
            final Rect rect =
                quoteBox.localToGlobal(Offset.zero) & quoteBox.size;
            expect(rect.width, closeTo(bandWidth, 0.01));
            if (dir == TextDirection.ltr) {
              expect(rect.left, closeTo(startInset, 0.01));
              expect(rect.right, closeTo(width, 0.01));
            } else {
              expect(rect.left, closeTo(0.0, 0.01));
              expect(rect.right, closeTo(bandWidth, 0.01));
            }
          }
        }
      },
    );

    testWidgets(
      'deep quote leaf sits flush with the column end at maxScrollOffset without trailing end padding in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: remove `effectiveContext.nestedInsetMemo == null &&` from
        // the single-paragraph fast path in _buildBlockQuote -> level 64 keeps
        // 12 px trailing end padding inside FastTextChrome and leaf right/left
        // misses the column end by 12 px.
        final String deepNestingMd = _readCorpusFile(
          'corpus/security/deep_nesting.md',
        );
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 600.0),
              textDirection: dir,
              child: MarkdownView(
                deepNestingMd,
                key: ValueKey<String>('t24b-${dir.name}'),
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final Finder leafFinder = find.textContaining('Deep blockquote leaf');
          final RenderHorizontalOverflowBox quoteBox = tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.ancestor(
                  of: leafFinder,
                  matching: find.byType(MarkdownHorizontalOverflowBox),
                ),
              )
              .singleWhere(
                (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
              );
          expect(quoteBox.debugMaxScrollOffset, closeTo(924.0, 0.01));

          // Level 64 skipped the single-paragraph fast path and uses
          // MarkdownFlowPadding.
          expect(
            tester
                .renderObjectList<RenderMarkdownFlowPadding>(
                  find.ancestor(
                    of: leafFinder,
                    matching: find.byType(MarkdownFlowPadding),
                  ),
                )
                .length,
            64,
          );
          expect(
            tester
                .widgetList<MarkdownParagraphLeaf>(
                  find.descendant(
                    of: leafFinder,
                    matching: find.byType(MarkdownParagraphLeaf),
                  ),
                )
                .every(
                  (MarkdownParagraphLeaf l) => l.chrome.startBorderWidth == 0.0,
                ),
            isTrue,
          );

          quoteBox.scrollBy(quoteBox.debugMaxScrollOffset);
          await tester.pump();

          final RenderBox leafBox = tester.renderObject<RenderBox>(leafFinder);
          final Rect leafRect =
              leafBox.localToGlobal(Offset.zero) & leafBox.size;
          expect(leafRect.width, closeTo(192.0, 0.01));
          if (dir == TextDirection.ltr) {
            expect(leafRect.left, closeTo(228.0, 0.01));
            expect(leafRect.right, closeTo(420.0, 0.01));
          } else {
            expect(leafRect.left, closeTo(0.0, 0.01));
            expect(leafRect.right, closeTo(192.0, 0.01));
          }
        }
      },
    );

    testWidgets(
      'outer deep quote bar ends flush with the overflowing box bottom when the horizontal scrollbar is shown',
      (WidgetTester tester) async {
        // Mutation: pass `bottom: bm.blockquotePaddingVertical` instead of
        // `bottom: vertical.bottom` in _buildBlockQuote -> outerQuote bottom
        // sits 120 px below overflowBox bottom.
        final String quoteOnly64 = '${'> ' * 68}Deep quote leaf text.';
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              quoteOnly64,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              renderOptions: const MarkdownRenderOptions(
                horizontalScrollbar: true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox overflowBox = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere(
              (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
            );
        final RenderMarkdownFlowPadding outerQuote = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.byType(MarkdownFlowPadding),
            )
            .first;
        final double overflowBottom = overflowBox
            .localToGlobal(Offset(0.0, overflowBox.size.height))
            .dy;
        final double outerBottom = outerQuote
            .localToGlobal(Offset(0.0, outerQuote.size.height))
            .dy;
        expect(overflowBottom, closeTo(outerBottom, 0.01));
      },
    );

    testWidgets(
      'six-level quote at 900 px keeps full end padding at every level and mounts zero overflowing boxes',
      (WidgetTester tester) async {
        // Mutation: ignore `decision.keepsEnd` in RenderMarkdownFlowPadding ->
        // all six levels drop 12 px end padding and leaf width widens to 792.0.
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(900.0, 600.0),
            child: MarkdownView(
              '${'> ' * 6}Six level quote',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        expect(
          tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              )
              .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing),
          isEmpty,
        );
        final List<RenderMarkdownFlowPadding> quoteBoxes = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.byType(MarkdownFlowPadding),
            )
            .toList();
        expect(quoteBoxes, hasLength(6));
        for (final RenderMarkdownFlowPadding box in quoteBoxes) {
          expect(box.size.width - box.child!.size.width, closeTo(30.0, 0.01));
        }
        expect(
          tester
              .renderObject<RenderBox>(find.text('Six level quote'))
              .size
              .width,
          closeTo(720.0, 0.01),
        );
      },
    );

    testWidgets(
      'controller.find and revealMatch bring deep quote leaf into the yielded visible band in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: pass full 30 px inset as ownInset in _buildBlockQuote ->
        // LTR visible band starts at 210.0 instead of 216.0 or reveal fails to
        // scroll the overflowing box into the [216, 420] / [0, 204] band.
        final String deepNestingMd = _readCorpusFile(
          'corpus/security/deep_nesting.md',
        );
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 600.0),
              textDirection: dir,
              child: MarkdownView(
                deepNestingMd,
                key: ValueKey<String>('t24e-${dir.name}'),
                controller: controller,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final List<MarkdownTextMatch> matches = controller.find(
            'Deep blockquote leaf',
          );
          expect(matches, hasLength(1));
          final Future<MarkdownRevealResult> revealFuture = controller
              .revealMatch(matches.single);
          await tester.pumpAndSettle();
          expect(await revealFuture, MarkdownRevealResult.matchShown);

          final Finder leafFinder = find.textContaining('Deep blockquote leaf');
          final RenderHorizontalOverflowBox quoteBox = tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.ancestor(
                  of: leafFinder,
                  matching: find.byType(MarkdownHorizontalOverflowBox),
                ),
              )
              .singleWhere(
                (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
              );
          expect(quoteBox.debugScrollOffset, greaterThan(0.0));

          // The leaf holds the markers past the nesting cap before its
          // words, and the reveal shows the match, not the whole leaf.
          final RenderMarkdownParagraph leaf = tester
              .renderObject<RenderMarkdownParagraph>(
                find.byWidgetPredicate(
                  (Widget w) =>
                      w is MarkdownParagraphLeaf &&
                      w.plainText.endsWith('Deep blockquote leaf'),
                ),
              );
          final int matchEnd = leaf.leafText.length;
          final Rect matchRect = MatrixUtils.transformRect(
            leaf.getTransformTo(null),
            leaf.textRangeRect(
              matchEnd - 'Deep blockquote leaf'.length,
              matchEnd,
            )!,
          );
          final Rect visibleBand = dir == TextDirection.ltr
              ? const Rect.fromLTWH(216.0, 0.0, 204.0, 600.0)
              : const Rect.fromLTWH(0.0, 0.0, 204.0, 600.0);
          expect(matchRect.overlaps(visibleBand), isTrue);
          expect(matchRect.left, greaterThanOrEqualTo(visibleBand.left - 0.5));
          expect(matchRect.right, lessThanOrEqualTo(visibleBand.right + 0.5));
        }
      },
    );

    testWidgets(
      'alert, details, and figure inside 14 outer quotes drop end padding while keeping every border',
      (WidgetTester tester) async {
        // Mutation: omit yieldSpec on the details summary padding (summary text
        // right edge sits 13.0 px inside card right instead of 1.0 px), or drop
        // figure's end border alongside its end padding (figRight - childRight
        // becomes 0.0 instead of 1.0).
        final String q14 = '> ' * 14;
        final String q15 = '> ' * 15;

        // (a) AlertNode inside 14 outer quotes.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              '$q15[!NOTE]\n${q15}Alert body',
              options: const MarkdownOptions(),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final RenderMarkdownFlowPadding alertPadding = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.ancestor(
                of: find.text('Alert body'),
                matching: find.byType(MarkdownFlowPadding),
              ),
            )
            .first;
        final Rect alertRect =
            alertPadding.localToGlobal(Offset.zero) & alertPadding.size;
        final Rect alertChildRect =
            alertPadding.child!.localToGlobal(Offset.zero) &
            alertPadding.child!.size;
        expect(alertRect.width, closeTo(210.0, 0.01));
        expect(alertChildRect.left - alertRect.left, closeTo(18.0, 0.01));
        expect(alertRect.right - alertChildRect.right, closeTo(0.0, 0.01));
        expect(alertChildRect.width, closeTo(192.0, 0.01));

        // (b) DetailsBlockNode inside 14 outer quotes.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              '$q14<details open>\n'
              '$q14<summary>Sum</summary>\n'
              '$q14\n'
              '${q14}Body\n'
              '$q14\n'
              '$q14</details>',
              options: const MarkdownOptions(
                resolveHtml: true,
                htmlTagSet: MarkdownHtmlTagSet.engine,
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderMarkdownFlowPadding> bodyAncestors = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.ancestor(
                of: find.text('Body'),
                matching: find.byType(MarkdownFlowPadding),
              ),
            )
            .toList();
        final RenderMarkdownFlowPadding detailsBodyPadding = bodyAncestors[0];
        final RenderMarkdownFlowPadding detailsCardPadding = bodyAncestors[1];
        final Rect detailsCardRect =
            detailsCardPadding.localToGlobal(Offset.zero) &
            detailsCardPadding.size;
        final Rect summaryTextRect = tester.getRect(find.text('Sum'));
        final Rect bodyTextRect = tester.getRect(find.text('Body'));
        expect(detailsCardRect.width, closeTo(206.0, 0.01));
        expect(
          detailsCardRect.right - summaryTextRect.right,
          closeTo(1.0, 0.01),
        );
        expect(detailsCardRect.right - bodyTextRect.right, closeTo(1.0, 0.01));
        expect(summaryTextRect.right, closeTo(bodyTextRect.right, 0.01));
        expect(detailsBodyPadding.child!.size.width, closeTo(192.0, 0.01));

        // (c) FigureBlockNode inside 14 outer quotes.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              '$q14<figure>\n'
              '$q14\n'
              '${q14}FigBody\n'
              '$q14\n'
              '$q14<figcaption>Cap</figcaption>\n'
              '$q14</figure>',
              options: const MarkdownOptions(
                resolveHtml: true,
                htmlTagSet: MarkdownHtmlTagSet.engine,
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final RenderMarkdownFlowPadding figPadding = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.ancestor(
                of: find.text('FigBody'),
                matching: find.byType(MarkdownFlowPadding),
              ),
            )
            .first;
        final Rect figRect =
            figPadding.localToGlobal(Offset.zero) & figPadding.size;
        final Rect figChildRect =
            figPadding.child!.localToGlobal(Offset.zero) &
            figPadding.child!.size;
        expect(figRect.width, closeTo(206.0, 0.01));
        expect(figChildRect.left - figRect.left, closeTo(13.0, 0.01));
        expect(figRect.right - figChildRect.right, closeTo(1.0, 0.01));
        expect(figChildRect.width, closeTo(figRect.width - 14.0, 0.01));
        expect(figChildRect.width, closeTo(192.0, 0.01));
      },
    );

    testWidgets(
      '30-level quote at 900 px partially yields on levels 14..29 with zero overflows in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: drop end padding unconditionally in memo mode -> levels
        // 0..13 drop to 18.0 inset instead of 30.0 and leaf width becomes
        // 360.0 instead of 192.0.
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String quote30 = '${'> ' * 30}Thirty level leaf';
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(900.0, 600.0),
              textDirection: dir,
              child: MarkdownView(
                quote30,
                key: ValueKey<String>('t24h-${dir.name}'),
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          expect(
            tester
                .renderObjectList<RenderHorizontalOverflowBox>(
                  find.byType(MarkdownHorizontalOverflowBox),
                )
                .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing),
            isEmpty,
          );
          final List<RenderMarkdownFlowPadding> quoteBoxes = tester
              .renderObjectList<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              )
              .toList();
          expect(quoteBoxes, hasLength(30));
          for (int i = 0; i < 14; i++) {
            expect(
              quoteBoxes[i].size.width - quoteBoxes[i].child!.size.width,
              closeTo(30.0, 0.01),
              reason: 'level $i keeps end padding',
            );
          }
          expect(quoteBoxes[13].child!.size.width, closeTo(480.0, 0.01));
          for (int i = 14; i < 30; i++) {
            expect(
              quoteBoxes[i].size.width - quoteBoxes[i].child!.size.width,
              closeTo(18.0, 0.01),
              reason: 'level $i yields end padding',
            );
          }
          final RenderBox leafBox = tester.renderObject<RenderBox>(
            find.text('Thirty level leaf'),
          );
          final Rect leafRect =
              leafBox.localToGlobal(Offset.zero) & leafBox.size;
          expect(leafRect.width, closeTo(192.0, 0.01));
          if (dir == TextDirection.ltr) {
            expect(leafRect.left, closeTo(540.0, 0.01));
            expect(leafRect.right, closeTo(732.0, 0.01));
          } else {
            expect(leafRect.left, closeTo(168.0, 0.01));
            expect(leafRect.right, closeTo(360.0, 0.01));
          }
        }
      },
    );

    testWidgets(
      '32 nested details, 32 nested figures, and 10 nested footnote definitions count as levels and overflow at the exact threshold',
      (WidgetTester tester) async {
        // Mutation: keep `remaining` unchanged in `_hasDeepNesting` for
        // DetailsBlockNode, FigureBlockNode, or FootnoteDefinitionNode -> zero
        // overflowing boxes mount and innermost content collapses below 192 px.
        //
        // (a) 32 nested DetailsBlockNodes at 420 px: index 16 overflows
        // (420 - 16 * 14 = 196 < 206), expandedChildWidth = 16 * 14 + 192 = 416.
        MarkdownBlockNode detailsChain = const ParagraphNode(
          blockId: 't24k-det-leaf',
          children: <MarkdownInlineNode>[TextNode('Deep details leaf text')],
        );
        for (int i = 31; i >= 0; i--) {
          detailsChain = DetailsBlockNode(
            blockId: 't24k-det-$i',
            summary: 'S$i',
            initiallyOpen: true,
            children: <MarkdownBlockNode>[detailsChain],
          );
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[detailsChain],
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> detBoxes = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .toList();
        expect(
          <int>[
            for (int i = 0; i < detBoxes.length; i++)
              if (detBoxes[i].debugIsOverflowing) i,
          ],
          <int>[16],
        );
        expect(detBoxes[16].child!.size.width, closeTo(416.0, 0.01));
        expect(
          tester
              .renderObject<RenderBox>(find.text('Deep details leaf text'))
              .size
              .width,
          closeTo(192.0, 0.01),
        );
        final List<RenderMarkdownFlowPadding> detCards = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.byType(MarkdownFlowPadding),
            )
            .where((RenderMarkdownFlowPadding b) => b.decoration != null)
            .toList();
        expect(detCards, hasLength(32));
        for (int i = 1; i < 16; i++) {
          expect(
            detCards[i].localToGlobal(Offset.zero).dx -
                detCards[i - 1].localToGlobal(Offset.zero).dx,
            closeTo(13.0, 0.01),
            reason: 'details card $i start border pitch',
          );
        }

        // (b) 32 nested FigureBlockNodes at 420 px: index 16 overflows
        // (420 - 16 * 14 = 196 < 206), expandedChildWidth = 16 * 14 + 192 = 416.
        MarkdownBlockNode figChain = const ParagraphNode(
          blockId: 't24k-fig-leaf',
          children: <MarkdownInlineNode>[TextNode('DeepFigureLeaf12')],
        );
        for (int i = 31; i >= 0; i--) {
          figChain = FigureBlockNode(
            blockId: 't24k-fig-$i',
            children: <MarkdownBlockNode>[figChain],
          );
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[figChain],
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> figBoxes = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .toList();
        expect(
          <int>[
            for (int i = 0; i < figBoxes.length; i++)
              if (figBoxes[i].debugIsOverflowing) i,
          ],
          <int>[16],
        );
        expect(figBoxes[16].child!.size.width, closeTo(416.0, 0.01));
        final List<RenderMarkdownFlowPadding> figCards = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.byType(MarkdownFlowPadding),
            )
            .toList();
        expect(figCards, hasLength(32));
        expect(figCards.last.child!.size.width, closeTo(192.0, 0.01));
        expect(
          tester
              .renderObject<RenderBox>(find.text('DeepFigureLeaf12'))
              .size
              .width,
          closeTo(192.0, 0.01),
        );
        for (int i = 1; i < 16; i++) {
          expect(
            figCards[i].localToGlobal(Offset.zero).dx -
                figCards[i - 1].localToGlobal(Offset.zero).dx,
            closeTo(13.0, 0.01),
            reason: 'figure card $i start border pitch',
          );
        }

        // (c) 10 nested FootnoteDefinitionNodes at 420 px: index 7 overflows
        // (420 - 7 * 32 = 196 < 224), expandedChildWidth = 3 * 32 + 192 = 288.
        MarkdownBlockNode fnChain = const ParagraphNode(
          blockId: 't24k-fn-leaf',
          children: <MarkdownInlineNode>[TextNode('Deep footnote leaf text')],
        );
        for (int i = 9; i >= 0; i--) {
          fnChain = FootnoteDefinitionNode(
            blockId: 't24k-fn-$i',
            label: '${i + 1}',
            index: i + 1,
            referenceCount: 1,
            children: <MarkdownBlockNode>[fnChain],
          );
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[
                  FootnoteSectionNode(
                    blockId: 't24k-fn-sec',
                    definitions: <FootnoteDefinitionNode>[
                      fnChain as FootnoteDefinitionNode,
                    ],
                  ),
                ],
              ),
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> fnBoxes = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .toList();
        expect(
          <int>[
            for (int i = 0; i < fnBoxes.length; i++)
              if (fnBoxes[i].debugIsOverflowing) i,
          ],
          <int>[7],
        );
        expect(fnBoxes[7].child!.size.width, closeTo(288.0, 0.01));
        expect(
          tester
              .renderObject<RenderBox>(
                find.textContaining(
                  'Deep footnote leaf text',
                  findRichText: true,
                ),
              )
              .size
              .width,
          closeTo(192.0, 0.01),
        );
      },
    );

    testWidgets(
      'three-level blockquote start inset matches containerHorizontalInsets.fixed at 4 px and 0 px borders',
      (WidgetTester tester) async {
        // Mutation: add blockquoteBorderWidth twice or skip _drawnBorderWidth
        // in containerHorizontalInsets -> drawn start inset disagrees with
        // containerHorizontalInsets.fixed.
        const BlockQuoteNode probe = BlockQuoteNode(
          blockId: 't24l-probe',
          children: <MarkdownBlockNode>[],
        );
        const List<(double, double)> cases = <(double, double)>[
          (4.0, 18.0),
          (0.0, 14.0),
        ];
        for (final (double border, double expectedFixed) in cases) {
          final MarkdownThemeData theme = MarkdownThemeData.light(
            blockMetrics: MarkdownBlockMetrics(
              blockquoteBorderWidth: border,
              blockquotePaddingStart: 14.0,
              blockquotePaddingEnd: 12.0,
            ),
          );
          final ({double fixed, double yieldable}) insets =
              containerHorizontalInsets(
                probe,
                theme,
                theme.fontSize,
                TextScaler.noScaling,
              );
          expect(insets.fixed, expectedFixed);
          expect(insets.yieldable, 12.0);

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(420.0, 600.0),
              child: MarkdownView(
                '> > > Leaf',
                key: ValueKey<double>(border),
                padding: EdgeInsets.zero,
                theme: theme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final List<RenderMarkdownFlowPadding> boxes = tester
              .renderObjectList<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              )
              .toList();
          expect(boxes, hasLength(3));
          for (final RenderMarkdownFlowPadding box in boxes) {
            final double drawnStart =
                box.child!.localToGlobal(Offset.zero).dx -
                box.localToGlobal(Offset.zero).dx;
            expect(drawnStart, closeTo(insets.fixed, 0.01));
          }
        }
      },
    );

    testWidgets(
      'details divider and action span the card inner width and summary/body end edges match on yielded levels even with distinct summary padding',
      (WidgetTester tester) async {
        // Mutation: omit yieldSpec on the details summary padding (summary end
        // edge sits 17.0 px inside card edge instead of 1.0 px), or subtract
        // decisionYieldable (12) instead of clamping summary end padding (16)
        // to 0 (summary end edge misses body end edge by 4.0 px).
        const MarkdownThemeData customTheme = MarkdownThemeData.light(
          chromeMetrics: MarkdownChromeMetrics(
            cardBorderWidth: 1.0,
            detailsSummaryPaddingHorizontal: 16.0,
            detailsBodyPadding: 12.0,
          ),
        );
        final StringBuffer openBuf = StringBuffer();
        final StringBuffer closeBuf = StringBuffer();
        for (int i = 0; i < 16; i++) {
          openBuf.write('<details open>\n<summary>S$i</summary>\n\n');
          closeBuf.write('\n\n</details>');
        }
        final String details16 = '${openBuf}Deep details body$closeBuf';

        // At 434 px: level 0 keeps end padding (432 >= 426), levels 1..15 yield.
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(434.0, 600.0),
              textDirection: dir,
              child: MarkdownView(
                details16,
                key: ValueKey<String>('t24m-${dir.name}'),
                options: const MarkdownOptions(
                  resolveHtml: true,
                  htmlTagSet: MarkdownHtmlTagSet.engine,
                ),
                padding: EdgeInsets.zero,
                theme: customTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final List<RenderMarkdownFlowPadding> cards = tester
              .renderObjectList<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              )
              .where((RenderMarkdownFlowPadding b) => b.decoration != null)
              .toList();
          final List<RenderMarkdownFlowRule> dividers = tester
              .renderObjectList<RenderMarkdownFlowRule>(
                find.byType(MarkdownFlowRule),
              )
              .toList();
          final List<RenderBox> actions = tester
              .renderObjectList<RenderBox>(
                find.byType(MarkdownInteractiveAction),
              )
              .toList();
          final List<RenderMarkdownFlowPadding> innerPaddings = tester
              .renderObjectList<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              )
              .where((RenderMarkdownFlowPadding b) => b.decoration == null)
              .toList();

          expect(cards, hasLength(16));
          expect(dividers, hasLength(16));
          expect(actions, hasLength(16));
          expect(innerPaddings, hasLength(32));

          for (int i = 0; i < 16; i++) {
            final Rect cardRect =
                cards[i].localToGlobal(Offset.zero) & cards[i].size;
            expect(
              dividers[i].size.width,
              closeTo(cardRect.width - 2.0, 0.01),
              reason: 'level $i divider width',
            );
            expect(
              actions[i].size.width,
              closeTo(cardRect.width - 2.0, 0.01),
              reason: 'level $i action width',
            );
            final RenderMarkdownFlowPadding summaryPad = innerPaddings[2 * i];
            final RenderMarkdownFlowPadding bodyPad = innerPaddings[2 * i + 1];
            final Rect summaryChildRect =
                summaryPad.child!.localToGlobal(Offset.zero) &
                summaryPad.child!.size;
            final Rect bodyChildRect =
                bodyPad.child!.localToGlobal(Offset.zero) & bodyPad.child!.size;
            final double summaryEndInset = dir == TextDirection.ltr
                ? cardRect.right - summaryChildRect.right
                : summaryChildRect.left - cardRect.left;
            final double bodyEndInset = dir == TextDirection.ltr
                ? cardRect.right - bodyChildRect.right
                : bodyChildRect.left - cardRect.left;
            if (i == 0) {
              expect(summaryEndInset, closeTo(17.0, 0.01));
              expect(bodyEndInset, closeTo(13.0, 0.01));
            } else {
              expect(
                summaryEndInset,
                closeTo(1.0, 0.01),
                reason: 'yielded level $i summary end edge',
              );
              expect(
                bodyEndInset,
                closeTo(1.0, 0.01),
                reason: 'yielded level $i body end edge',
              );
            }
          }
        }
      },
    );

    testWidgets(
      'float beside deep quote preserves float flow when partially yielding at 900 px and drops below float when overflowing at 420 px',
      (WidgetTester tester) async {
        // Mutation: wrap MarkdownFlowPadding in a non-MarkdownFlowBox shifted
        // box -> debugFlowBreakAbove throws a FlutterError, or the overflowing
        // box at 420 px fails to clear below the 200 px float.
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String imgUrl = pngDataUrl(0x80, 0x80, 0x80, width: 1, height: 1);
        final String md =
            '<img align="left" width="240" height="200" alt="" src="$imgUrl">'
            ' Lead.\n\n'
            '${'> ' * 26}Float beside deep quote text';
        const MarkdownOptions githubDataImages = MarkdownOptions.github(
          urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
        );

        // At 900 px: 26 quotes partially yield (levels 20..25 drop end padding)
        // with zero overflowing boxes; leaf text sits beside the 200 px float.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(900.0, 600.0),
            child: MarkdownView(
              md,
              key: const ValueKey<String>('t24n-900'),
              options: githubDataImages,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              )
              .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing),
          isEmpty,
        );
        final MarkdownTextLeaf leafAt900Node =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<MarkdownTextLeaf>()
                .singleWhere(
                  (MarkdownTextLeaf l) =>
                      l.leafText.contains('Float beside deep quote'),
                );
        final RenderBox leafAt900 = leafAt900Node as RenderBox;
        expect(leafAt900.localToGlobal(Offset.zero).dy, lessThan(200.0));
        expect(leafAt900.size.width, closeTo(192.0, 0.01));

        // At 420 px: level 12 overflows at [216, 420], crossing the [0, 260]
        // float exclusion, so its child clears below the 200 px float as a
        // block formatting context.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView(
              md,
              key: const ValueKey<String>('t24n-420'),
              options: githubDataImages,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final RenderHorizontalOverflowBox overflowAt420 = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere(
              (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
            );
        final Rect overflowRect =
            overflowAt420.localToGlobal(Offset.zero) & overflowAt420.size;
        expect(overflowRect.left, closeTo(216.0, 0.01));
        expect(overflowRect.right, closeTo(420.0, 0.01));
        expect(
          overflowAt420.child!.localToGlobal(Offset.zero).dy,
          greaterThanOrEqualTo(199.5),
        );
        final MarkdownTextLeaf leafAt420Node =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<MarkdownTextLeaf>()
                .singleWhere(
                  (MarkdownTextLeaf l) =>
                      l.leafText.contains('Float beside deep quote'),
                );
        final RenderBox leafAt420 = leafAt420Node as RenderBox;
        expect(
          leafAt420.localToGlobal(Offset.zero).dy,
          greaterThanOrEqualTo(199.5),
        );
      },
    );

    testWidgets(
      'virtualized and plain 20-item lists agree on a deep item at 420 px and 200 px',
      (WidgetTester tester) async {
        // Mutation: populate buildMarkdownListItemRow with yieldable insets
        // instead of nestedInsetMemoFor -> at 200 px virtualized
        // expandedChildWidth becomes 1178.0 instead of 794.0.
        final StringBuffer md = StringBuffer();
        for (int i = 1; i <= 20; i++) {
          if (i == 2) {
            md.writeln('- ${'> ' * 32}Deep virtual agreement leaf');
          } else {
            md.writeln('- Plain item $i');
          }
        }
        final String source = md.toString();

        const List<(double, double, double, double, double)> cases =
            <(double, double, double, double, double)>[
              (420.0, 224.0, 420.0, 570.0, 374.0),
              (200.0, 0.0, 200.0, 794.0, 594.0),
            ];
        for (final (
              double width,
              double boxLeft,
              double boxRight,
              double childWidth,
              double maxScroll,
            )
            in cases) {
          for (final bool virtualize in <bool>[false, true]) {
            await tester.pumpWidget(
              _wrapViewport(
                size: Size(width, 600.0),
                child: MarkdownView(
                  source,
                  key: ValueKey<String>('list20-$width-$virtualize'),
                  padding: EdgeInsets.zero,
                  theme: lightTheme,
                  renderOptions: MarkdownRenderOptions(
                    virtualizeContainerItems: virtualize,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderHorizontalOverflowBox box = tester
                .renderObjectList<RenderHorizontalOverflowBox>(
                  find.byType(MarkdownHorizontalOverflowBox),
                )
                .singleWhere(
                  (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
                );
            final Rect rect = box.localToGlobal(Offset.zero) & box.size;
            expect(rect.left, closeTo(boxLeft, 0.01));
            expect(rect.right, closeTo(boxRight, 0.01));
            expect(box.child!.size.width, closeTo(childWidth, 0.01));
            expect(box.debugMaxScrollOffset, closeTo(maxScroll, 0.01));
            expect(
              tester
                  .renderObject<RenderBox>(
                    find.text('Deep virtual agreement leaf'),
                  )
                  .size
                  .width,
              closeTo(192.0, 0.01),
            );
          }
        }
      },
    );

    testWidgets(
      'footnote inside a deep quote keeps the branch root minimum width across its inner quotes',
      (WidgetTester tester) async {
        // Mutation: compute minContentW from noteTheme.fontSize (14 px -> 168)
        // in _yieldSpecFor instead of reading memo[_branchMinContentWidthKey]
        // (192.0) -> two inner quotes keep 12 px end padding and leaf width
        // shrinks from 192.0 to 168.0.
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            _wrapQuotes(
              15,
              FootnoteSectionNode(
                blockId: 'fn-branch-sec',
                definitions: <FootnoteDefinitionNode>[
                  FootnoteDefinitionNode(
                    blockId: 'fn-branch-def',
                    label: '1',
                    index: 1,
                    referenceCount: 1,
                    children: <MarkdownBlockNode>[
                      _wrapQuotes(
                        3,
                        const ParagraphNode(
                          blockId: 'fn-branch-leaf',
                          children: <MarkdownInlineNode>[
                            TextNode('Footnote branch min width leaf'),
                          ],
                        ),
                        'fn-branch-in',
                      ),
                    ],
                  ),
                ],
              ),
              'fn-branch-out',
            ),
          ],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              document: doc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox box = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere(
              (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
            );
        expect(box.child!.size.width, closeTo(332.0, 0.01));
        expect(box.debugMaxScrollOffset, closeTo(128.0, 0.01));
        expect(
          tester
              .renderObject<RenderBox>(
                find.text('Footnote branch min width leaf'),
              )
              .size
              .width,
          closeTo(192.0, 0.01),
        );
      },
    );

    testWidgets(
      'deep alert with a host alertBuilder keeps its whole inset as fixed while default alert yields',
      (WidgetTester tester) async {
        // Mutation: pass `alertYields: true` unconditionally when
        // `delegates.alertBuilder != null` -> zero overflow boxes mount for the
        // 12-level host alert chain and leaf width collapses from 192.0 to 36.0.
        MarkdownBlockNode alertChain = const ParagraphNode(
          blockId: 'host-al-leaf',
          children: <MarkdownInlineNode>[TextNode('Host alert leaf text')],
        );
        for (int i = 11; i >= 0; i--) {
          alertChain = AlertNode(
            blockId: 'host-al-$i',
            kind: AlertKind.note,
            title: 'Note',
            children: <MarkdownBlockNode>[alertChain],
          );
        }
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[alertChain],
        );

        // Default alert yields 14 px end padding on all 12 levels:
        // 12 * 18 + 192 = 408 <= 420 -> zero overflow boxes, leaf width 204.0.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              key: const ValueKey<String>('alert-default-12'),
              document: doc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          tester
              .renderObjectList<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              )
              .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing),
          isEmpty,
        );
        expect(
          tester
              .renderObject<RenderBox>(find.text('Host alert leaf text'))
              .size
              .width,
          closeTo(204.0, 0.01),
        );

        // Host alertBuilder keeps its whole 32 px inset fixed: index 7
        // overflows (420 - 7 * 32 = 196 < 224), expandedChildWidth = 352.0,
        // leaf width = 192.0.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 600.0),
            child: MarkdownView.document(
              key: const ValueKey<String>('alert-host-12'),
              document: doc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              delegates: MarkdownBuilderDelegates(
                alertBuilder: (BuildContext ctx, AlertNode node, Widget body) =>
                    Container(
                      padding: const EdgeInsets.only(left: 18.0, right: 14.0),
                      child: body,
                    ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final List<RenderHorizontalOverflowBox> hostBoxes = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .toList();
        expect(
          <int>[
            for (int i = 0; i < hostBoxes.length; i++)
              if (hostBoxes[i].debugIsOverflowing) i,
          ],
          <int>[7],
        );
        expect(hostBoxes[7].child!.size.width, closeTo(352.0, 0.01));
        expect(hostBoxes[7].debugMaxScrollOffset, closeTo(156.0, 0.01));
        expect(
          tester
              .renderObject<RenderBox>(find.text('Host alert leaf text'))
              .size
              .width,
          closeTo(192.0, 0.01),
        );
      },
    );

    testWidgets(
      'streaming canvas deep quote overflow region extends flush to the column end in LTR and RTL at 420 and 900 px',
      (WidgetTester tester) async {
        // Mutation: omit nestedInsetMemoFor at the BlockQuoteNode root (or use
        // ownInsets.fixed + ownInsets.yieldable instead of resolveNestedInset)
        // in streaming_canvas.dart -> LTR region at 420 px overflows at level 7
        // with right 336.0 instead of 420.0, and RTL viewportLeft sits at 84.0
        // instead of 0.0.
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String quoteOnly64 = '${'> ' * 68}Deep quote leaf text.';
        const List<(double, double, double, double)> cases =
            <(double, double, double, double)>[
              (420.0, 216.0, 204.0, 924.0),
              (900.0, 702.0, 198.0, 444.0),
            ];
        int pointerId = 40;
        for (final (
              double width,
              double startInset,
              double bandWidth,
              double expectedMaxScroll,
            )
            in cases) {
          for (final TextDirection dir in <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            final StreamingMarkdownController streamCtrl =
                StreamingMarkdownController();
            addTearDown(streamCtrl.dispose);
            streamCtrl.append(quoteOnly64);
            streamCtrl.finish();

            await tester.pumpWidget(
              _wrapViewport(
                size: Size(width, 600.0),
                textDirection: dir,
                child: MarkdownView.streaming(
                  key: ValueKey<String>('canvas-t24a-$width-${dir.name}'),
                  controller: streamCtrl,
                  padding: EdgeInsets.zero,
                  theme: lightTheme,
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderMarkdownStreamingCanvas canvas = tester
                .renderObject<RenderMarkdownStreamingCanvas>(
                  find.byType(MarkdownStreamingCanvasLeaf),
                );
            final regions = canvas.debugHorizontalScrollRegions;
            expect(regions, hasLength(1));
            final region = regions.single;
            expect(region.blockRect.width, closeTo(bandWidth, 0.01));
            expect(region.maxScrollOffset, closeTo(expectedMaxScroll, 0.01));
            if (dir == TextDirection.ltr) {
              expect(region.blockRect.left, closeTo(startInset, 0.01));
              expect(region.blockRect.right, closeTo(width, 0.01));
            } else {
              expect(region.blockRect.left, closeTo(0.0, 0.01));
              expect(region.blockRect.right, closeTo(bandWidth, 0.01));
            }
            expect(canvas.debugTextRuns.single.width, closeTo(192.0, 0.01));

            if (width == 420.0) {
              final Offset hit = canvas.localToGlobal(
                Offset(region.blockRect.center.dx, region.blockRect.top + 16.0),
              );
              final TestPointer pointer = TestPointer(
                pointerId++,
                PointerDeviceKind.trackpad,
              );
              await tester.sendEventToBinding(pointer.panZoomStart(hit));
              await tester.sendEventToBinding(
                pointer.panZoomUpdate(
                  hit,
                  pan: Offset(dir == TextDirection.rtl ? 2000.0 : -2000.0, 0.0),
                ),
              );
              await tester.pump();
              await tester.sendEventToBinding(pointer.panZoomEnd());
              await tester.pump();

              expect(
                canvas.debugHorizontalScrollOffsetOf(region.blockId),
                closeTo(924.0, 0.01),
              );
              final scrolledLeaf = canvas.debugTextRuns.single;
              expect(scrolledLeaf.width, closeTo(192.0, 0.01));
              if (dir == TextDirection.ltr) {
                expect(scrolledLeaf.offset.dx, closeTo(228.0, 0.01));
                expect(
                  scrolledLeaf.offset.dx + scrolledLeaf.width,
                  closeTo(420.0, 0.01),
                );
              } else {
                expect(scrolledLeaf.offset.dx, closeTo(0.0, 0.01));
                expect(
                  scrolledLeaf.offset.dx + scrolledLeaf.width,
                  closeTo(192.0, 0.01),
                );
              }
            }
          }
        }
      },
    );

    testWidgets(
      'streaming canvas 30-level quote at 900 px partially yields on levels 14..29 with zero overflows in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: set `childDx = ownInsets.yieldable` unconditionally in RTL
        // (or skip resolveNestedInset) in streaming_canvas.dart -> RTL leaf
        // offset.dx becomes 360.0 instead of 168.0 (or levels 14..29 fail to
        // yield and overflow).
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String quote30 = '${'> ' * 30}Thirty level leaf';
        for (final TextDirection dir in <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          final StreamingMarkdownController streamCtrl =
              StreamingMarkdownController();
          addTearDown(streamCtrl.dispose);
          streamCtrl.append(quote30);
          streamCtrl.finish();

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(900.0, 600.0),
              textDirection: dir,
              child: MarkdownView.streaming(
                key: ValueKey<String>('canvas-t24h-${dir.name}'),
                controller: streamCtrl,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final RenderMarkdownStreamingCanvas canvas = tester
              .renderObject<RenderMarkdownStreamingCanvas>(
                find.byType(MarkdownStreamingCanvasLeaf),
              );
          expect(canvas.debugHorizontalScrollRegions, isEmpty);
          final List<Rect> rects = canvas.debugBlockQuoteRects(0);
          expect(rects, hasLength(30));
          for (int i = 0; i < 14; i++) {
            expect(
              rects[i].width,
              closeTo(900.0 - i * 30.0, 0.01),
              reason: 'level $i width',
            );
            expect(
              rects[i].width - rects[i + 1].width,
              closeTo(30.0, 0.01),
              reason: 'level $i keeps end padding',
            );
          }
          expect(rects[14].width, closeTo(480.0, 0.01));
          for (int i = 14; i < 29; i++) {
            expect(
              rects[i].width - rects[i + 1].width,
              closeTo(18.0, 0.01),
              reason: 'level $i yields end padding',
            );
          }
          expect(rects[29].width, closeTo(210.0, 0.01));

          final leafRun = canvas.debugTextRuns.single;
          expect(leafRun.width, closeTo(192.0, 0.01));
          if (dir == TextDirection.ltr) {
            expect(leafRun.offset.dx, closeTo(540.0, 0.01));
            expect(leafRun.offset.dx + leafRun.width, closeTo(732.0, 0.01));
          } else {
            for (int i = 14; i < 30; i++) {
              expect(
                rects[i].left,
                closeTo(168.0, 0.01),
                reason: 'yielded RTL level $i adds zero left shift',
              );
            }
            expect(leafRun.offset.dx, closeTo(168.0, 0.01));
            expect(leafRun.offset.dx + leafRun.width, closeTo(360.0, 0.01));
          }
        }
      },
    );

    testWidgets(
      'streaming canvas and widget view agree on viewportLeft, viewportWidth, and maxScrollOffset for deep quotes and lists in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: keep `insets.fixed + insets.yieldable` in
        // resolveCanvasNestedContainerOverflow (or omit nestedInsetMemoFor in
        // streaming_canvas.dart) -> canvas quote region diverges from widget
        // (126 / 210 / 1692 instead of 216 / 204 / 924 at 420 px).
        tester.view.physicalSize = const Size(960.0, 1600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final String quoteOnly64 = '${'> ' * 68}Deep quote leaf text.';
        // Each list level spends two of the 64 nesting levels (the list and
        // its item), so 32 of the 35 levels nest.
        final String list35 = List<String>.generate(
          35,
          (int i) => '${'  ' * i}- Level ${i + 1}',
        ).join('\n');
        final List<
          ({
            String label,
            String md,
            double width,
            double ltrLeft,
            double bandWidth,
            double maxScroll,
          })
        >
        cases =
            <
              ({
                String label,
                String md,
                double width,
                double ltrLeft,
                double bandWidth,
                double maxScroll,
              })
            >[
              (
                label: 'quote-420',
                md: quoteOnly64,
                width: 420.0,
                ltrLeft: 216.0,
                bandWidth: 204.0,
                maxScroll: 924.0,
              ),
              (
                label: 'quote-900',
                md: quoteOnly64,
                width: 900.0,
                ltrLeft: 702.0,
                bandWidth: 198.0,
                maxScroll: 444.0,
              ),
              (
                label: 'list-420',
                md: list35,
                width: 420.0,
                ltrLeft: 208.0,
                bandWidth: 212.0,
                maxScroll: 604.0,
              ),
              (
                label: 'list-900',
                md: list35,
                width: 900.0,
                ltrLeft: 702.0,
                bandWidth: 198.0,
                maxScroll: 124.0,
              ),
            ];

        for (final c in cases) {
          for (final TextDirection dir in <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            final double expectedLeft = dir == TextDirection.ltr
                ? c.ltrLeft
                : 0.0;

            await tester.pumpWidget(
              _wrapViewport(
                size: Size(c.width, 1600.0),
                textDirection: dir,
                child: MarkdownView(
                  c.md,
                  key: ValueKey<String>('t24g-widget-${c.label}-${dir.name}'),
                  padding: EdgeInsets.zero,
                  theme: lightTheme,
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderHorizontalOverflowBox widgetBox = tester
                .renderObjectList<RenderHorizontalOverflowBox>(
                  find.byType(MarkdownHorizontalOverflowBox),
                )
                .singleWhere(
                  (RenderHorizontalOverflowBox b) => b.debugIsOverflowing,
                );
            final double widgetLeft = widgetBox.localToGlobal(Offset.zero).dx;
            final double widgetWidth = widgetBox.size.width;
            final double widgetMaxScroll = widgetBox.debugMaxScrollOffset;

            final StreamingMarkdownController streamCtrl =
                StreamingMarkdownController();
            addTearDown(streamCtrl.dispose);
            streamCtrl.append(c.md);
            streamCtrl.finish();

            await tester.pumpWidget(
              _wrapViewport(
                size: Size(c.width, 1600.0),
                textDirection: dir,
                child: MarkdownView.streaming(
                  key: ValueKey<String>('t24g-canvas-${c.label}-${dir.name}'),
                  controller: streamCtrl,
                  padding: EdgeInsets.zero,
                  theme: lightTheme,
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderMarkdownStreamingCanvas canvas = tester
                .renderObject<RenderMarkdownStreamingCanvas>(
                  find.byType(MarkdownStreamingCanvasLeaf),
                );
            final region = canvas.debugHorizontalScrollRegions.single;

            expect(region.blockRect.left, closeTo(expectedLeft, 0.01));
            expect(region.blockRect.width, closeTo(c.bandWidth, 0.01));
            expect(region.maxScrollOffset, closeTo(c.maxScroll, 0.01));
            expect(region.blockRect.left, closeTo(widgetLeft, 0.5));
            expect(region.blockRect.width, closeTo(widgetWidth, 0.5));
            expect(region.maxScrollOffset, closeTo(widgetMaxScroll, 0.5));
          }
        }
      },
    );

    testWidgets(
      'streaming canvas invalidates quote and list child reuse when a shallow branch turns deep',
      (WidgetTester tester) async {
        // Mutations:
        // (a) omit `previousLayout.childMaxW == childMaxW` (and
        //     `childInMemoMode`) in `prevQuoteLayout` in streaming_canvas.dart
        //     -> doc 1 streamed run 0 stays at width 870.0 (2 lines) instead
        //     of 882.0 (1 line);
        // (b) omit `previousLayout.childInMemoMode == childInMemoMode` in
        //     `canReuseItems` in `_layoutList` -> doc 2 streamed run 0 stays
        //     at width 184.0 (2 lines) instead of 196.0 (1 line).
        tester.view.physicalSize = const Size(960.0, 600.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // Document 1: blockquote transitions from 1-level shallow to 41-level
        // deep at 900 px while outer contentWidth stays 900.0.
        // 54 characters of 16.25 px (16 px glyph, 0.25 px letter spacing) =
        // 877.5 px: wraps to 2 lines at 870 px, 1 line at 882 px.
        final String quoteLine1 = '${'a' * 49} bbbb';
        final String quoteChunk1 = '> $quoteLine1\n';
        final String quoteChunk2 = '>\n> ${'> ' * 40}deep\n';

        debugNestedInsetPrePassCount = 0;
        final StreamingMarkdownController quoteStream =
            StreamingMarkdownController();
        addTearDown(quoteStream.dispose);
        quoteStream.append(quoteChunk1);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(900.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('t24i-quote-stream'),
              controller: quoteStream,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(debugNestedInsetPrePassCount, 0);

        final RenderMarkdownStreamingCanvas quoteCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(quoteCanvas.debugTextRuns, hasLength(1));
        expect(quoteCanvas.debugTextRuns.single.width, closeTo(870.0, 0.01));
        expect(quoteCanvas.debugTextRuns.single.lineCount, 2);

        quoteStream.append(quoteChunk2);
        await tester.pump();
        expect(tester.takeException(), isNull);

        final streamedQuoteRuns = quoteCanvas.debugTextRuns;
        expect(streamedQuoteRuns, hasLength(2));
        expect(streamedQuoteRuns[0].width, closeTo(882.0, 0.01));
        expect(streamedQuoteRuns[0].lineCount, 1);
        expect(streamedQuoteRuns[1].width, closeTo(192.0, 0.01));

        final StreamingMarkdownController quoteFresh =
            StreamingMarkdownController();
        addTearDown(quoteFresh.dispose);
        quoteFresh.append(quoteChunk1 + quoteChunk2);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(900.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('t24i-quote-fresh'),
              controller: quoteFresh,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final freshQuoteRuns = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            )
            .debugTextRuns;
        expect(streamedQuoteRuns.length, freshQuoteRuns.length);
        for (int i = 0; i < streamedQuoteRuns.length; i++) {
          expect(streamedQuoteRuns[i].plainText, freshQuoteRuns[i].plainText);
          expect(
            streamedQuoteRuns[i].offset.dx,
            closeTo(freshQuoteRuns[i].offset.dx, 0.01),
          );
          expect(
            streamedQuoteRuns[i].offset.dy,
            closeTo(freshQuoteRuns[i].offset.dy, 0.01),
          );
          expect(
            streamedQuoteRuns[i].width,
            closeTo(freshQuoteRuns[i].width, 0.01),
          );
          expect(streamedQuoteRuns[i].lineCount, freshQuoteRuns[i].lineCount);
        }

        // Document 2: list transitions from 2-level shallow (`- > ...`) to
        // 3-level deep (`- > > leaf`) at 240 px while ListNode contentWidth
        // stays 240.0 and childInsideHScroll stays false.
        // 12 characters of 16.25 px = 195 px: wraps to 2 lines at 184 px (240 - 26 - 30),
        // 1 line at 196 px (240 - 26 - 18).
        const String listChunk1 = '- > aaaaaaa bbbb\n';
        const String listChunk2 = '- > > leaf\n';

        debugNestedInsetPrePassCount = 0;
        final StreamingMarkdownController listStream =
            StreamingMarkdownController();
        addTearDown(listStream.dispose);
        listStream.append(listChunk1);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(240.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('t24i-list-stream'),
              controller: listStream,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(debugNestedInsetPrePassCount, 0);

        final RenderMarkdownStreamingCanvas listCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(listCanvas.debugTextRuns, hasLength(1));
        expect(listCanvas.debugTextRuns.single.width, closeTo(184.0, 0.01));
        expect(listCanvas.debugTextRuns.single.lineCount, 2);

        listStream.append(listChunk2);
        await tester.pump();
        expect(tester.takeException(), isNull);

        final streamedListRuns = listCanvas.debugTextRuns;
        expect(streamedListRuns, hasLength(2));
        expect(streamedListRuns[0].width, closeTo(196.0, 0.01));
        expect(streamedListRuns[0].lineCount, 1);
        expect(streamedListRuns[1].width, closeTo(192.0, 0.01));

        final StreamingMarkdownController listFresh =
            StreamingMarkdownController();
        addTearDown(listFresh.dispose);
        listFresh.append(listChunk1 + listChunk2);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(240.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('t24i-list-fresh'),
              controller: listFresh,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final freshListRuns = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            )
            .debugTextRuns;
        expect(streamedListRuns.length, freshListRuns.length);
        for (int i = 0; i < streamedListRuns.length; i++) {
          expect(streamedListRuns[i].plainText, freshListRuns[i].plainText);
          expect(
            streamedListRuns[i].offset.dx,
            closeTo(freshListRuns[i].offset.dx, 0.01),
          );
          expect(
            streamedListRuns[i].offset.dy,
            closeTo(freshListRuns[i].offset.dy, 0.01),
          );
          expect(
            streamedListRuns[i].width,
            closeTo(freshListRuns[i].width, 0.01),
          );
          expect(streamedListRuns[i].lineCount, freshListRuns[i].lineCount);
        }
      },
    );

    testWidgets(
      'streaming canvas quote with zero-width border starts its text where the widget view does in LTR and RTL',
      (WidgetTester tester) async {
        // Mutation: compute `childDx = isRtl ? bm.blockquotePaddingEnd :
        // bm.blockquoteBorderWidth + bm.blockquotePaddingStart` (or omit
        // _drawnBorderWidth in containerHorizontalInsets) -> deep RTL text
        // starts at 12.0 instead of 0.0, and non-zero fallback border shifts
        // shallow LTR from 14.0 to 18.0.
        final MarkdownThemeData zeroBorderTheme = lightTheme.copyWith(
          blockMetrics: lightTheme.blockMetrics.copyWith(
            blockquoteBorderWidth: 0.0,
          ),
        );
        const List<
          ({
            String label,
            String md,
            String needle,
            double width,
            double ltrLeft,
            double rtlLeft,
            double textWidth,
          })
        >
        cases =
            <
              ({
                String label,
                String md,
                String needle,
                double width,
                double ltrLeft,
                double rtlLeft,
                double textWidth,
              })
            >[
              (
                label: 'shallow',
                md: '> Zero border shallow\n>\n> Second line',
                needle: 'Zero border shallow',
                width: 420.0,
                ltrLeft: 14.0,
                rtlLeft: 12.0,
                textWidth: 394.0,
              ),
              (
                label: 'deep',
                md: '> > > Zero border deep',
                needle: 'Zero border deep',
                width: 240.0,
                ltrLeft: 42.0,
                rtlLeft: 0.0,
                textWidth: 198.0,
              ),
            ];

        for (final c in cases) {
          for (final TextDirection dir in <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            final double expectedLeft = dir == TextDirection.ltr
                ? c.ltrLeft
                : c.rtlLeft;

            await tester.pumpWidget(
              _wrapViewport(
                size: Size(c.width, 400.0),
                textDirection: dir,
                child: MarkdownView(
                  c.md,
                  key: ValueKey<String>(
                    'zero-border-widget-${c.label}-${dir.name}',
                  ),
                  padding: EdgeInsets.zero,
                  theme: zeroBorderTheme,
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderBox widgetLeaf = tester.renderObject<RenderBox>(
              find.text(c.needle),
            );
            final double widgetLeft = widgetLeaf.localToGlobal(Offset.zero).dx;
            final double widgetWidth = widgetLeaf.size.width;

            final StreamingMarkdownController streamCtrl =
                StreamingMarkdownController();
            addTearDown(streamCtrl.dispose);
            streamCtrl.append(c.md);
            streamCtrl.finish();

            await tester.pumpWidget(
              _wrapViewport(
                size: Size(c.width, 400.0),
                textDirection: dir,
                child: MarkdownView.streaming(
                  key: ValueKey<String>(
                    'zero-border-canvas-${c.label}-${dir.name}',
                  ),
                  controller: streamCtrl,
                  padding: EdgeInsets.zero,
                  theme: zeroBorderTheme,
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            final RenderMarkdownStreamingCanvas canvas = tester
                .renderObject<RenderMarkdownStreamingCanvas>(
                  find.byType(MarkdownStreamingCanvasLeaf),
                );
            final canvasRun = canvas.debugTextRuns.firstWhere(
              (r) => r.plainText == c.needle,
            );
            expect(canvasRun.offset.dx, closeTo(expectedLeft, 0.01));
            expect(canvasRun.width, closeTo(c.textWidth, 0.01));
            expect(canvasRun.offset.dx, closeTo(widgetLeft, 0.01));
            expect(canvasRun.width, closeTo(widgetWidth, 0.01));
          }
        }
      },
    );

    testWidgets(
      'streaming canvas invalidates quote child reuse when childMaxW changes while memo mode stays active',
      (WidgetTester tester) async {
        // Default quote metrics: border 4 + start 14 = 18 fixed, end 12
        // yieldable, minContentW = 12 * 16 = 192, triggerWidth = 18 + 192 = 210.
        // At 300 px both chunks stay in memo mode with contentWidth = 300:
        // Chunk 1 has 3 levels: totalFixed = 3 * 18 = 54,
        // requiredBelow = (54 - 18) + 192 = 228; 18 + 12 + 228 = 258 <= 300,
        // so keepsEnd = true and childMaxW = 300 - 30 = 270.
        // 'aaaaaaaaaaaa bbbb' (17 chars * 16.25 = 276.25 px) wraps to 2 lines.
        // Chunk 2 adds a 6-level sibling: totalFixed = 6 * 18 = 108,
        // requiredBelow = (108 - 18) + 192 = 282; 18 + 12 + 282 = 312 > 300,
        // so keepsEnd = false and childMaxW = 300 - 18 = 282 (1 line).
        const String chunk1 = '> aaaaaaaaaaaa bbbb\n>\n> > > s\n';
        const String chunk2 = '>\n> > > > > > deep\n';

        final StreamingMarkdownController streamCtrl =
            StreamingMarkdownController();
        addTearDown(streamCtrl.dispose);
        streamCtrl.append(chunk1);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(300.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('canvas-quote-childmaxw-stream'),
              controller: streamCtrl,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownStreamingCanvas streamedCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(streamedCanvas.debugTextRuns, hasLength(2));
        expect(streamedCanvas.debugTextRuns[0].width, closeTo(270.0, 0.01));
        expect(streamedCanvas.debugTextRuns[0].lineCount, 2);

        streamCtrl.append(chunk2);
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Size streamedSize = streamedCanvas.size;
        final streamedRuns = streamedCanvas.debugTextRuns;
        expect(streamedRuns, hasLength(3));
        expect(streamedRuns[0].width, closeTo(282.0, 0.01));
        expect(streamedRuns[0].lineCount, 1);

        final StreamingMarkdownController freshCtrl =
            StreamingMarkdownController();
        addTearDown(freshCtrl.dispose);
        freshCtrl.append(chunk1 + chunk2);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(300.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('canvas-quote-childmaxw-fresh'),
              controller: freshCtrl,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownStreamingCanvas freshCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final freshRuns = freshCanvas.debugTextRuns;
        expect(streamedSize.width, closeTo(freshCanvas.size.width, 0.01));
        expect(streamedSize.height, closeTo(freshCanvas.size.height, 0.01));
        expect(streamedRuns.length, freshRuns.length);
        for (int i = 0; i < streamedRuns.length; i++) {
          expect(streamedRuns[i].plainText, freshRuns[i].plainText);
          expect(streamedRuns[i].span, freshRuns[i].span);
          expect(
            streamedRuns[i].offset.dx,
            closeTo(freshRuns[i].offset.dx, 0.01),
          );
          expect(
            streamedRuns[i].offset.dy,
            closeTo(freshRuns[i].offset.dy, 0.01),
          );
          expect(streamedRuns[i].width, closeTo(freshRuns[i].width, 0.01));
          expect(streamedRuns[i].lineCount, freshRuns[i].lineCount);
        }
      },
    );

    testWidgets(
      'streaming canvas invalidates quote child reuse when memo mode activates while outer childMaxW stays unchanged',
      (WidgetTester tester) async {
        // Quote metrics: border 4 + start 14 = 18 fixed, end 24 yieldable
        // (full 42), minContentW = 12 * 16 = 192.
        // At 272 px:
        // Chunk 1 has 2 levels (shallow, childInMemoMode = false):
        //   outer childMaxW = 272 - 42 = 230;
        //   inner text width = 230 - 42 = 188.
        //   'aaaaaaaa bbb' (12 chars * 16.25 = 195 px) wraps to 2 lines.
        // Chunk 2 adds a 2-level sibling (3 levels total, childInMemoMode = true):
        //   outer totalFixed = 3 * 18 = 54, requiredBelow = (54 - 18) + 192 = 228;
        //   18 + 24 + 228 = 270 <= 272, so outer keepsEnd = true and
        //   childMaxW stays 230.
        //   Inner child 0 receives memo mode at 230 with requiredBelow = 192;
        //   18 + 24 + 192 = 234 > 230, so inner yields to 230 - 18 = 212 (1 line).
        const MarkdownThemeData wideEndTheme = MarkdownThemeData.light(
          blockMetrics: MarkdownBlockMetrics(blockquotePaddingEnd: 24.0),
        );
        const String chunk1 = '> > aaaaaaaa bbb\n';
        const String chunk2 = '>\n> > > deep\n';

        debugNestedInsetPrePassCount = 0;
        final StreamingMarkdownController streamCtrl =
            StreamingMarkdownController();
        addTearDown(streamCtrl.dispose);
        streamCtrl.append(chunk1);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(272.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('canvas-quote-memo-stream'),
              controller: streamCtrl,
              padding: EdgeInsets.zero,
              theme: wideEndTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(debugNestedInsetPrePassCount, 0);

        final RenderMarkdownStreamingCanvas streamedCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(streamedCanvas.debugTextRuns, hasLength(1));
        expect(streamedCanvas.debugTextRuns[0].width, closeTo(188.0, 0.01));
        expect(streamedCanvas.debugTextRuns[0].lineCount, 2);

        streamCtrl.append(chunk2);
        await tester.pump();
        expect(tester.takeException(), isNull);

        final Size streamedSize = streamedCanvas.size;
        final streamedRuns = streamedCanvas.debugTextRuns;
        expect(streamedRuns, hasLength(2));
        expect(streamedRuns[0].width, closeTo(212.0, 0.01));
        expect(streamedRuns[0].lineCount, 1);

        final StreamingMarkdownController freshCtrl =
            StreamingMarkdownController();
        addTearDown(freshCtrl.dispose);
        freshCtrl.append(chunk1 + chunk2);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(272.0, 600.0),
            child: MarkdownView.streaming(
              key: const ValueKey<String>('canvas-quote-memo-fresh'),
              controller: freshCtrl,
              padding: EdgeInsets.zero,
              theme: wideEndTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownStreamingCanvas freshCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final freshRuns = freshCanvas.debugTextRuns;
        expect(streamedSize.width, closeTo(freshCanvas.size.width, 0.01));
        expect(streamedSize.height, closeTo(freshCanvas.size.height, 0.01));
        expect(streamedRuns.length, freshRuns.length);
        for (int i = 0; i < streamedRuns.length; i++) {
          expect(streamedRuns[i].plainText, freshRuns[i].plainText);
          expect(streamedRuns[i].span, freshRuns[i].span);
          expect(
            streamedRuns[i].offset.dx,
            closeTo(freshRuns[i].offset.dx, 0.01),
          );
          expect(
            streamedRuns[i].offset.dy,
            closeTo(freshRuns[i].offset.dy, 0.01),
          );
          expect(streamedRuns[i].width, closeTo(freshRuns[i].width, 0.01));
          expect(streamedRuns[i].lineCount, freshRuns[i].lineCount);
        }
      },
    );

    testWidgets(
      'streaming canvas quote with negative border width clamps border to zero for childDx',
      (WidgetTester tester) async {
        // Negative blockquoteBorderWidth (-4) draws no line, so fixed start
        // inset is 0 + 14 = 14 (not -4 + 14 = 10) and content width at 420 px
        // is 420 - 14 - 12 = 394.
        const MarkdownThemeData negQuoteTheme = MarkdownThemeData.light(
          blockMetrics: MarkdownBlockMetrics(
            blockquoteBorderWidth: -4.0,
            blockquotePaddingStart: 14.0,
            blockquotePaddingEnd: 12.0,
          ),
        );
        final StreamingMarkdownController streamCtrl =
            StreamingMarkdownController();
        addTearDown(streamCtrl.dispose);
        streamCtrl.append('> Negative border quote');
        streamCtrl.finish();

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 200.0),
            child: MarkdownView.streaming(
              controller: streamCtrl,
              padding: EdgeInsets.zero,
              theme: negQuoteTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final run = canvas.debugTextRuns.single;
        expect(run.offset.dx, closeTo(14.0, 0.01));
        expect(run.width, closeTo(394.0, 0.01));
      },
    );

    testWidgets(
      'negative blockquote border width clamps to zero in containerHorizontalInsets and deep quote overflow',
      (WidgetTester tester) async {
        // Negative blockquoteBorderWidth (-4) draws no line:
        // fixed = 0 + 14 = 14, yieldable = 12.
        // For 3 nested quotes at 200 px (minContentW = 12 * 16 = 192):
        // triggerWidth = 14 + 192 = 206 > 200 (overflows),
        // expandedChildWidth = 3 * 14 + 192 = 234, leaf = 234 - 42 = 192.
        const MarkdownThemeData negQuoteTheme = MarkdownThemeData.light(
          blockMetrics: MarkdownBlockMetrics(
            blockquoteBorderWidth: -4.0,
            blockquotePaddingStart: 14.0,
            blockquotePaddingEnd: 12.0,
          ),
        );
        const BlockQuoteNode probe = BlockQuoteNode(
          blockId: 'neg-q-probe',
          children: <MarkdownBlockNode>[],
        );
        final ({double fixed, double yieldable}) insets =
            containerHorizontalInsets(
              probe,
              negQuoteTheme,
              negQuoteTheme.fontSize,
              TextScaler.noScaling,
            );
        expect(insets.fixed, 14.0);
        expect(insets.yieldable, 12.0);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(200.0, 300.0),
            child: const MarkdownView(
              '> > > Leaf',
              padding: EdgeInsets.zero,
              theme: negQuoteTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(1));
        expect(overflowing.single.child!.size.width, closeTo(234.0, 0.01));
        expect(
          tester.renderObject<RenderBox>(find.text('Leaf')).size.width,
          closeTo(192.0, 0.01),
        );
      },
    );

    testWidgets(
      'negative card border width clamps to zero for details in containerHorizontalInsets and deep overflow',
      (WidgetTester tester) async {
        // Negative cardBorderWidth (-2) draws no line:
        // fixed = 2 * 0 + 12 = 12, yieldable = 12.
        // For 3 nested closed details at 200 px (minContentW = 12 * 16 = 192):
        // triggerWidth = 12 + 192 = 204 > 200 (overflows),
        // expandedChildWidth = 3 * 12 + 192 = 228.
        const MarkdownThemeData negCardTheme = MarkdownThemeData.light(
          chromeMetrics: MarkdownChromeMetrics(
            cardBorderWidth: -2.0,
            detailsBodyPadding: 12.0,
          ),
        );
        const DetailsBlockNode probe = DetailsBlockNode(
          blockId: 'neg-d-probe',
          summary: 'S',
          children: <MarkdownBlockNode>[],
        );
        final ({double fixed, double yieldable}) insets =
            containerHorizontalInsets(
              probe,
              negCardTheme,
              negCardTheme.fontSize,
              TextScaler.noScaling,
            );
        expect(insets.fixed, 12.0);
        expect(insets.yieldable, 12.0);

        MarkdownBlockNode chain = const ParagraphNode(
          blockId: 'neg-d-leaf',
          children: <MarkdownInlineNode>[TextNode('Leaf')],
        );
        for (int i = 2; i >= 0; i--) {
          chain = DetailsBlockNode(
            blockId: 'neg-d-$i',
            summary: 'S$i',
            initiallyOpen: false,
            children: <MarkdownBlockNode>[chain],
          );
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(200.0, 300.0),
            child: MarkdownView.document(
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[chain],
              ),
              padding: EdgeInsets.zero,
              theme: negCardTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(1));
        expect(overflowing.single.child!.size.width, closeTo(228.0, 0.01));
      },
    );

    testWidgets(
      'negative card border width clamps to zero for figure in containerHorizontalInsets and deep overflow',
      (WidgetTester tester) async {
        // Negative cardBorderWidth (-2) draws no line:
        // fixed = 2 * 0 + 12 = 12, yieldable = 12.
        // For 3 nested figures at 200 px (minContentW = 12 * 16 = 192):
        // triggerWidth = 12 + 192 = 204 > 200 (overflows),
        // expandedChildWidth = 3 * 12 + 192 = 228,
        // innermost figure child width = 228 - 3 * 12 = 192.
        const MarkdownThemeData negCardTheme = MarkdownThemeData.light(
          chromeMetrics: MarkdownChromeMetrics(
            cardBorderWidth: -2.0,
            figurePadding: 12.0,
          ),
        );
        const FigureBlockNode probe = FigureBlockNode(
          blockId: 'neg-f-probe',
          children: <MarkdownBlockNode>[],
        );
        final ({double fixed, double yieldable}) insets =
            containerHorizontalInsets(
              probe,
              negCardTheme,
              negCardTheme.fontSize,
              TextScaler.noScaling,
            );
        expect(insets.fixed, 12.0);
        expect(insets.yieldable, 12.0);

        MarkdownBlockNode chain = const ParagraphNode(
          blockId: 'neg-f-leaf',
          children: <MarkdownInlineNode>[TextNode('NegativeBorderFigure')],
        );
        for (int i = 2; i >= 0; i--) {
          chain = FigureBlockNode(
            blockId: 'neg-f-$i',
            children: <MarkdownBlockNode>[chain],
          );
        }
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(200.0, 300.0),
            child: MarkdownView.document(
              document: MarkdownDocument(
                source: '',
                blocks: <MarkdownBlockNode>[chain],
              ),
              padding: EdgeInsets.zero,
              theme: negCardTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(1));
        expect(overflowing.single.child!.size.width, closeTo(228.0, 0.01));
        final List<RenderMarkdownFlowPadding> figCards = tester
            .renderObjectList<RenderMarkdownFlowPadding>(
              find.byType(MarkdownFlowPadding),
            )
            .toList();
        expect(figCards, hasLength(3));
        expect(figCards.last.child!.size.width, closeTo(192.0, 0.01));
      },
    );

    testWidgets(
      'virtualized list item row keeps host alertBuilder inset fixed when starting the branch memo',
      (WidgetTester tester) async {
        // 20-item virtualized top-level list (>= virtualizedListMinItems 16)
        // starts the branch memo on item 0 in buildMarkdownListItemRow.
        // Item 0 holds 3 nested AlertNodes rendered by a host alertBuilder
        // keeping its full 32 px inset (left 18 + right 14):
        //   ownInset = 18 (unordered marker) + 8 (marker gap) = 26,
        //   maxChildInset = 3 * (4 + 14 + 14) = 96,
        //   minContentW = 12 * 16 = 192,
        //   triggerWidth = 26 + 192 = 218 > 200 (overflows),
        //   expandedChildWidth = 26 + 96 + 192 = 314,
        //   maxScrollOffset = 314 - 200 = 114,
        //   leaf width = 314 - 26 - 96 = 192.
        MarkdownBlockNode alertChain = const ParagraphNode(
          blockId: 'item-row-host-al-leaf',
          children: <MarkdownInlineNode>[TextNode('Item row host alert leaf')],
        );
        for (int i = 2; i >= 0; i--) {
          alertChain = AlertNode(
            blockId: 'item-row-host-al-$i',
            kind: AlertKind.note,
            title: 'Note',
            children: <MarkdownBlockNode>[alertChain],
          );
        }
        final List<ListItemNode> items = <ListItemNode>[
          ListItemNode(
            blockId: 'item-row-host-0',
            children: <MarkdownBlockNode>[alertChain],
          ),
          for (int i = 1; i < 20; i++)
            ListItemNode(
              blockId: 'item-row-host-$i',
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'item-row-host-p-$i',
                  children: <MarkdownInlineNode>[TextNode('Plain item $i')],
                ),
              ],
            ),
        ];
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            ListNode(
              blockId: 'item-row-host-list',
              items: items,
              ordered: false,
              tight: true,
            ),
          ],
        );

        debugNestedInsetPrePassCount = 0;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(200.0, 600.0),
            child: MarkdownView.document(
              document: doc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
              delegates: MarkdownBuilderDelegates(
                alertBuilder: (BuildContext ctx, AlertNode node, Widget body) =>
                    Container(
                      padding: const EdgeInsets.only(left: 18.0, right: 14.0),
                      child: body,
                    ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(debugNestedInsetPrePassCount, 1);

        final List<RenderHorizontalOverflowBox> overflowing = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox b) => b.debugIsOverflowing)
            .toList();
        expect(overflowing, hasLength(1));
        expect(overflowing.single.child!.size.width, closeTo(314.0, 0.01));
        expect(overflowing.single.debugMaxScrollOffset, closeTo(114.0, 0.01));
        expect(
          tester
              .renderObject<RenderBox>(find.text('Item row host alert leaf'))
              .size
              .width,
          closeTo(192.0, 0.01),
        );
      },
    );
  });

  group('Group 5 — List marker alphabetic baseline alignment', () {
    testWidgets(
      'aligns bullet, nested bullet, and task checkbox to heading and alert baselines while keeping leading-image bullet at top',
      (WidgetTester tester) async {
        // Mutations:
        // (a) keep markerDy = 0.0 in RenderMarkdownItemRow.performLayout ->
        //     fails on heading, nested-heading, alert, and task-heading items;
        // (b) walk all vertical Column children instead of firstChild only ->
        //     drops the leading-image bullet down onto 'Caption'.
        final String headingInList = _readCorpusFile(
          'corpus/github/inputs/perf-heading-semantics-platform.md',
        );
        final String alertInList = _readCorpusFile(
          'corpus/github/inputs/alert-nested-in-list.md',
        );

        // 1. Heading inside list item.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView(
              headingInList,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownItemRow headingRow = tester
            .renderObject<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow).first,
            );
        final double headingMarkerBase = _globalAlphabeticBaseline(
          headingRow.firstChild!,
        );
        final double headingTextBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Heading Inside List Item')),
        );
        expect(
          (headingMarkerBase - headingTextBase).abs(),
          lessThanOrEqualTo(1.0),
        );

        // 2. Alert nested inside list item.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView(
              alertInList,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownItemRow alertRow = tester
            .renderObject<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow).first,
            );
        final double alertMarkerBase = _globalAlphabeticBaseline(
          alertRow.firstChild!,
        );
        final double alertTitleBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Note')),
        );
        expect(
          (alertMarkerBase - alertTitleBase).abs(),
          lessThanOrEqualTo(1.0),
        );

        // 3. Double-nested list with H1 heading aligns both outer and inner
        // bullets.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: const MarkdownView(
              '- - # Nested Heading',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final List<RenderMarkdownItemRow> nestedRows = tester
            .renderObjectList<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow),
            )
            .toList();
        expect(nestedRows, hasLength(2));
        final double nestedHeadingBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Nested Heading')),
        );
        for (final RenderMarkdownItemRow row in nestedRows) {
          expect(
            (_globalAlphabeticBaseline(row.firstChild!) - nestedHeadingBase)
                .abs(),
            lessThanOrEqualTo(1.0),
          );
        }

        // 4. Task checkbox with heading shifts down onto the heading baseline,
        // while a plain task paragraph keeps its content unshifted at top 0.
        final MarkdownDocument taskHeadingDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            const ListNode(
              blockId: 'tl1',
              ordered: false,
              items: <ListItemNode>[
                ListItemNode(
                  blockId: 'ti1',
                  taskState: true,
                  children: <MarkdownBlockNode>[
                    HeadingNode(
                      blockId: 'th1',
                      level: 2,
                      text: 'Task Heading',
                      children: <MarkdownInlineNode>[TextNode('Task Heading')],
                    ),
                  ],
                ),
                ListItemNode(
                  blockId: 'ti2',
                  taskState: false,
                  children: <MarkdownBlockNode>[
                    ParagraphNode(
                      blockId: 'tp2',
                      children: <MarkdownInlineNode>[TextNode('Plain Task')],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView.document(
              document: taskHeadingDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final List<RenderMarkdownItemRow> taskRows = tester
            .renderObjectList<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow),
            )
            .toList();
        expect(taskRows, hasLength(2));
        final RenderMarkdownItemRow taskRow = taskRows[0];
        expect(taskRow.firstChild, isA<RenderMarkdownTaskCheckboxBaseline>());
        final double taskMarkerBase = _globalAlphabeticBaseline(
          taskRow.firstChild!,
        );
        final double taskHeadingBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Task Heading')),
        );
        expect(
          (taskMarkerBase - taskHeadingBase).abs(),
          lessThanOrEqualTo(1.0),
        );
        expect(
          taskRow.firstChild!.localToGlobal(Offset.zero).dy,
          greaterThan(taskRow.localToGlobal(Offset.zero).dy + 4.0),
        );
        final RenderMarkdownItemRow plainTaskRow = taskRows[1];
        expect(
          (plainTaskRow.firstChild!.localToGlobal(Offset.zero).dy -
                  plainTaskRow.localToGlobal(Offset.zero).dy)
              .abs(),
          lessThanOrEqualTo(0.01),
        );
        expect(
          (plainTaskRow.lastChild!.localToGlobal(Offset.zero).dy -
                  plainTaskRow.localToGlobal(Offset.zero).dy)
              .abs(),
          lessThanOrEqualTo(0.01),
        );
        expect(
          plainTaskRow.size.height,
          closeTo(plainTaskRow.lastChild!.size.height, 0.01),
        );

        // 5. Leading baseline-less image followed by a caption keeps bullet at
        // top == 0.0 instead of dropping onto 'Caption'.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView(
              '- ![alt](pic.png)\n\n  Caption',
              padding: EdgeInsets.zero,
              theme: lightTheme,
              delegates: MarkdownBuilderDelegates(
                imageBuilder: (BuildContext context, ImageNode node) =>
                    const SizedBox(width: 80.0, height: 60.0),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownItemRow imgRow = tester
            .renderObject<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow).first,
            );
        expect(
          (imgRow.firstChild!.localToGlobal(Offset.zero).dy -
                  imgRow.localToGlobal(Offset.zero).dy)
              .abs(),
          lessThanOrEqualTo(0.01),
        );
      },
    );

    testWidgets(
      'streaming canvas aligns list markers to heading, quote, nested list, ordered, and task baselines and leaves leading rule at top',
      (WidgetTester tester) async {
        // Mutation: hardcode bulletCenterY = lineHeightPx * 0.5 and ordered
        // markerDy = 0 in _layoutList -> markerDy stays 0 on heading/quote
        // items and baselines diverge by > 10 px.
        const String canvasListMd =
            '- ## Heading Inside List\n\n'
            '- > Quote Inside List\n\n'
            '- - # Nested Canvas Heading\n\n'
            '1. ## Ordered Heading\n\n'
            '- [x] Plain Canvas Task\n\n'
            '- ***\n\n'
            '  After rule';
        final StreamingMarkdownController streamCtrl =
            StreamingMarkdownController();
        addTearDown(streamCtrl.dispose);
        streamCtrl.append(canvasListMd);
        streamCtrl.finish();

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 600.0),
            child: MarkdownView.streaming(
              controller: streamCtrl,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final items = canvas.debugListItemBaselines;
        // 6 top-level items + 1 inner item from `- - # Nested Canvas Heading`.
        expect(items, hasLength(7));
        for (int i = 0; i < 5; i++) {
          expect(items[i].firstBlockBaseline, isNotNull);
          expect(items[i].markerDy, greaterThan(4.0));
          expect(
            (items[i].markerBaseline - items[i].firstBlockBaseline!).abs(),
            lessThanOrEqualTo(1.0),
          );
        }
        // Plain task item keeps markerDy == 0.0.
        expect(items[5].isTaskItem, isTrue);
        expect(items[5].markerDy, 0.0);
        // Leading thematic break item has no first-block baseline -> markerDy 0.
        expect(items[6].firstBlockBaseline, isNull);
        expect(items[6].markerDy, 0.0);

        // Task item whose leading block is a heading shifts checkbox down onto
        // the heading baseline in RenderMarkdownStreamingCanvas.
        final MarkdownDocument canvasTaskHeadingDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            const ListNode(
              blockId: 'ctl1',
              ordered: false,
              items: <ListItemNode>[
                ListItemNode(
                  blockId: 'cti1',
                  taskState: true,
                  children: <MarkdownBlockNode>[
                    HeadingNode(
                      blockId: 'cth1',
                      level: 2,
                      text: 'Task Canvas Heading',
                      children: <MarkdownInlineNode>[
                        TextNode('Task Canvas Heading'),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final ValueNotifier<MarkdownStreamingCanvasPayload> taskPayload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: canvasTaskHeadingDoc,
                themeOverride: lightTheme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(taskPayload.dispose);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 200.0),
            child: Builder(
              builder: (BuildContext context) => MarkdownStreamingCanvasLeaf(
                listenable: taskPayload,
                ambientTheme: lightTheme,
                environment: MarkdownRenderEnvironment.resolve(context),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final RenderMarkdownStreamingCanvas taskCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final taskItems = taskCanvas.debugListItemBaselines;
        expect(taskItems, hasLength(1));
        expect(taskItems.single.isTaskItem, isTrue);
        expect(taskItems.single.markerDy, greaterThan(4.0));
        expect(
          (taskItems.single.markerBaseline -
                  taskItems.single.firstBlockBaseline!)
              .abs(),
          lessThanOrEqualTo(1.0),
        );
      },
    );

    testWidgets(
      'scales task checkbox topPad, canvas checkboxTop, canvas bulletCenterY, and baseline probes under TextScaler.linear(2.0), and updates baselineOffset dynamically',
      (WidgetTester tester) async {
        // Mutations:
        // (a) compute topPad / lineHeightPx from unscaled fontSize -> widget
        //     checkbox topPad stays 4.4 instead of 16.8 at 2.0x text scale;
        //     measure the bullet's ascent unscaled -> canvas bulletCenterY
        //     sits 4 px above the marker baseline instead of 8 px;
        // (b) hardcode TextScaler.noScaling in bodyBaselineFor /
        //     measureBodyAlphabeticBaseline -> marker baselines fail to match
        //     2.0x paragraph baseline;
        // (c) omit markNeedsLayout() in
        //     RenderMarkdownTaskCheckboxBaseline.baselineOffset setter ->
        //     updating baselineOffset leaves marker offset unchanged.
        const TextScaler scale2x = TextScaler.linear(2.0);
        final double scaledLineH =
            lightTheme.fontSize * 2.0 * lightTheme.lineHeight;
        final double expectedTopPad = (scaledLineH - 16.0) / 2.0;

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: const MediaQuery(
              data: MediaQueryData(textScaler: scale2x),
              child: MarkdownView(
                '- [x] Scaled task\n- Scaled bullet',
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final List<RenderMarkdownItemRow> rows = tester
            .renderObjectList<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow),
            )
            .toList();
        expect(rows, hasLength(2));
        final RenderBox checkboxBox = tester.renderObject<RenderBox>(
          find.descendant(
            of: find.byType(MarkdownTaskCheckboxBaseline),
            matching: find.byType(Container),
          ),
        );
        expect(
          checkboxBox.localToGlobal(Offset.zero).dy -
              rows[0].localToGlobal(Offset.zero).dy,
          closeTo(expectedTopPad, 1.0),
        );
        final double taskTextBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Scaled task')),
        );
        expect(
          (_globalAlphabeticBaseline(rows[0].firstChild!) - taskTextBase).abs(),
          lessThanOrEqualTo(1.0),
        );
        final double bulletTextBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Scaled bullet')),
        );
        expect(
          (_globalAlphabeticBaseline(rows[1].firstChild!) - bulletTextBase)
              .abs(),
          lessThanOrEqualTo(1.0),
        );
        expect(
          rows[0].firstChild!.getDryBaseline(
            rows[0].firstChild!.constraints,
            TextBaseline.alphabetic,
          )!,
          greaterThan(28.0),
        );

        // Streaming canvas under TextScaler.linear(2.0).
        final StreamingMarkdownController streamCtrl =
            StreamingMarkdownController();
        addTearDown(streamCtrl.dispose);
        streamCtrl.append('- [x] Scaled canvas task\n- Scaled canvas bullet');
        streamCtrl.finish();
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MediaQuery(
              data: const MediaQueryData(textScaler: scale2x),
              child: MarkdownView.streaming(
                controller: streamCtrl,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final canvasItems = canvas.debugListItemBaselines;
        expect(canvasItems, hasLength(2));
        expect(canvasItems[0].checkboxTop, closeTo(expectedTopPad, 1.0));
        // The bullet's centre is a third of the scaled ascent (the test
        // font's 0.75 em) above the marker baseline.
        expect(
          canvasItems[1].bulletCenterY,
          closeTo(
            canvasItems[1].markerBaseline -
                lightTheme.fontSize * 2.0 * 0.75 / 3,
            0.01,
          ),
        );

        // Dynamic RenderMarkdownTaskCheckboxBaseline.baselineOffset setter.
        double? probedMarkerActual;
        Widget buildSetterHarness(double baselineOffset) => _wrapViewport(
          size: const Size(400.0, 200.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              MarkdownItemRow(
                children: <Widget>[
                  _ActualBaselineProbe(
                    onBaseline: (double? b) => probedMarkerActual = b,
                    child: MarkdownTaskCheckboxBaseline(
                      baselineOffset: baselineOffset,
                      child: const SizedBox(width: 16.0, height: 16.0),
                    ),
                  ),
                  const SizedBox(width: 8.0),
                  const Expanded(
                    child: MarkdownTaskCheckboxBaseline(
                      baselineOffset: 30.0,
                      child: SizedBox(width: 100.0, height: 40.0),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
        await tester.pumpWidget(buildSetterHarness(10.0));
        await tester.pump();
        final RenderMarkdownItemRow setterRow = tester
            .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
        expect(probedMarkerActual, closeTo(10.0, 0.01));
        expect(
          setterRow.firstChild!.localToGlobal(Offset.zero).dy -
              setterRow.localToGlobal(Offset.zero).dy,
          closeTo(20.0, 0.01),
        );
        await tester.pumpWidget(buildSetterHarness(24.0));
        await tester.pump();
        expect(probedMarkerActual, closeTo(24.0, 0.01));
        expect(
          setterRow.firstChild!.localToGlobal(Offset.zero).dy -
              setterRow.localToGlobal(Offset.zero).dy,
          closeTo(6.0, 0.01),
        );
      },
    );

    testWidgets(
      'RenderMarkdownListBullet places a marker from its style\'s body baseline and primary-font ascent, whatever font a glyph would fall back to',
      (WidgetTester tester) async {
        // Mutation: measure the ascent in FontVerticalMetrics with the
        // style's line height (the laid-out line's ascent) -> the square
        // grows and its centre rises by more than 2 px.
        await tester.runAsync(() async {
          final ByteData mathFontBytes = await rootBundle.load(
            'packages/tex_math_flutter/assets/fonts/NewCMMath-Regular.otf',
          );
          final FontLoader loader = FontLoader('NewCMMath')
            ..addFont(Future<ByteData>.value(mathFontBytes));
          await loader.load();
        });

        const TextStyle fallbackStyle = TextStyle(
          fontFamily: 'Ahem',
          fontFamilyFallback: <String>['NewCMMath'],
          fontSize: 16.0,
          height: 1.55,
        );
        // Ahem's ascent is 0.8 em.
        const double ascent = 16.0 * 0.8;
        final double bodyBase = measureBodyAlphabeticBaseline(
          style: fallbackStyle,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
          locale: null,
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(200.0, 100.0),
            child: Builder(
              builder: (BuildContext context) => MarkdownListBullet(
                shape: MarkdownBulletShape.square,
                geometry: BulletGeometry.of(
                  MarkdownBulletShape.square,
                  const MarkdownListMetrics(),
                  fallbackStyle,
                  MarkdownRenderEnvironment.resolve(context),
                ),
                color: const Color(0xFF57606A),
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownListBullet bullet = tester
            .renderObject<RenderMarkdownListBullet>(
              find.byType(MarkdownListBullet),
            );
        expect(
          bullet.getDryBaseline(bullet.constraints, TextBaseline.alphabetic),
          closeTo(bodyBase, 0.01),
        );
        final _SpyCanvas spy = _SpyCanvas();
        bullet.paint(_SpyPaintingContext(spy), Offset.zero);
        expect(spy.paragraphOffsets, isEmpty);
        final Rect square = spy.drawnRects.single;
        expect(square.width, closeTo((ascent * 2 / 3 + 1) / 2, 0.01));
        expect(square.height, closeTo((ascent * 2 / 3 + 1) / 2, 0.01));
        expect(square.center.dy, closeTo(bodyBase - ascent / 3, 0.01));
        expect(square.center.dx, closeTo(bullet.size.width / 2, 0.01));
      },
    );

    testWidgets(
      'aligns shallower first-line baselines (code span), extends row height when needed, honors FirstChildBaselineColumn index/setter, and overrides computeDryBaseline on custom flex boxes',
      (WidgetTester tester) async {
        // Mutations:
        // (a) clamp markerDy = max(0, contentBaseline - markerBaseline) without
        //     shifting content down -> `- \`code\`` stays misaligned in widget
        //     and streaming canvas modes;
        // (b) omit row height extension in RenderMarkdownItemRow -> shifted
        //     tall marker overflows row.size.height;
        // (c) hardcode firstBaselineChildIndex: 0 or omit markNeedsLayout() in
        //     set firstBaselineChildIndex -> leading empty HTML ahead of
        //     heading keeps marker at top;
        // (d) omit computeDryBaseline on RenderFirstChildBaselineColumn,
        //     RenderMarkdownBaselineLeaderRow, or RenderMarkdownItemRow -> dry
        //     baseline disagrees with actual baseline.

        // 1. Shallower first-line baseline (`- \`code\``) in widget mode.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 200.0),
            child: const MarkdownView(
              '- `code`',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownItemRow codeRow = tester
            .renderObject<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow).first,
            );
        expect(
          codeRow.lastChild!.localToGlobal(Offset.zero).dy,
          greaterThan(codeRow.localToGlobal(Offset.zero).dy + 0.5),
        );
        expect(
          (_globalAlphabeticBaseline(codeRow.firstChild!) -
                  _globalAlphabeticBaseline(
                    tester.renderObject<RenderBox>(find.text('code')),
                  ))
              .abs(),
          lessThanOrEqualTo(0.5),
        );
        final double codeRowLocalBaseline =
            _globalAlphabeticBaseline(codeRow.firstChild!) -
            codeRow.localToGlobal(Offset.zero).dy;
        expect(
          codeRow.getDryBaseline(codeRow.constraints, TextBaseline.alphabetic),
          closeTo(codeRowLocalBaseline, 0.01),
        );

        // 2. Shallower first-line baseline (`- \`code\``) in streaming canvas.
        final StreamingMarkdownController codeStream =
            StreamingMarkdownController();
        addTearDown(codeStream.dispose);
        codeStream.append('- `code`\n- Plain item');
        codeStream.finish();
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 200.0),
            child: MarkdownView.streaming(
              controller: codeStream,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas codeCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final canvasCodeItem = codeCanvas.debugListItemBaselines.first;
        expect(canvasCodeItem.contentDy, greaterThan(0.5));
        expect(
          (canvasCodeItem.markerBaseline - canvasCodeItem.firstBlockBaseline!)
              .abs(),
          lessThanOrEqualTo(0.5),
        );

        // 3. Row height extends when markerDy + markerHeight > contentHeight,
        // and RenderMarkdownItemRow.computeDryBaseline matches actual baseline.
        double? probedTallRowActual;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 200.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _ActualBaselineProbe(
                  onBaseline: (double? b) => probedTallRowActual = b,
                  child: const MarkdownItemRow(
                    children: <Widget>[
                      MarkdownTaskCheckboxBaseline(
                        baselineOffset: 6.0,
                        child: SizedBox(width: 16.0, height: 30.0),
                      ),
                      SizedBox(width: 8.0),
                      Expanded(
                        child: MarkdownTaskCheckboxBaseline(
                          baselineOffset: 24.0,
                          child: SizedBox(width: 100.0, height: 28.0),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownItemRow tallMarkerRow = tester
            .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
        expect(tallMarkerRow.size.height, closeTo(48.0, 0.01));
        expect(probedTallRowActual, closeTo(24.0, 0.01));
        expect(
          tallMarkerRow.getDryBaseline(
            tallMarkerRow.constraints,
            TextBaseline.alphabetic,
          ),
          closeTo(probedTallRowActual!, 0.01),
        );

        // 4. Leading empty HTML ahead of heading inside a list item uses
        // non-zero firstBaselineChildIndex and matches computeDryBaseline.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 300.0),
            child: const MarkdownView(
              '- <!-- c -->\n\n  # Heading After Empty',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownItemRow htmlHeadingRow = tester
            .renderObject<RenderMarkdownItemRow>(
              find.byType(MarkdownItemRow).first,
            );
        expect(
          htmlHeadingRow.firstChild!.localToGlobal(Offset.zero).dy,
          greaterThan(htmlHeadingRow.localToGlobal(Offset.zero).dy + 4.0),
        );
        final double headingGlobalBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('Heading After Empty')),
        );
        expect(
          (_globalAlphabeticBaseline(htmlHeadingRow.firstChild!) -
                  headingGlobalBase)
              .abs(),
          lessThanOrEqualTo(1.0),
        );
        final RenderFirstChildBaselineColumn col = tester
            .renderObject<RenderFirstChildBaselineColumn>(
              find.descendant(
                of: find.byType(MarkdownItemRow).first,
                matching: find.byType(FirstChildBaselineColumn),
              ),
            );
        expect(col.firstBaselineChildIndex, 1);
        expect(
          col.getDryBaseline(col.constraints, TextBaseline.alphabetic),
          closeTo(headingGlobalBase - col.localToGlobal(Offset.zero).dy, 0.01),
        );
        expect(
          htmlHeadingRow.getDryBaseline(
            htmlHeadingRow.constraints,
            TextBaseline.alphabetic,
          ),
          closeTo(
            headingGlobalBase - htmlHeadingRow.localToGlobal(Offset.zero).dy,
            0.01,
          ),
        );

        // 5. Dynamic firstBaselineChildIndex setter & null dry/actual baseline
        // when index 0 has no baseline.
        double? probedDynColActual;
        Widget buildColumnIndexHarness(int index) => _wrapViewport(
          size: const Size(400.0, 200.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              MarkdownItemRow(
                children: <Widget>[
                  const MarkdownTaskCheckboxBaseline(
                    baselineOffset: 10.0,
                    child: SizedBox(width: 16.0, height: 16.0),
                  ),
                  const SizedBox(width: 8.0),
                  Expanded(
                    child: _ActualBaselineProbe(
                      onBaseline: (double? b) => probedDynColActual = b,
                      child: FirstChildBaselineColumn(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        firstBaselineChildIndex: index,
                        children: const <Widget>[
                          SizedBox(width: 20.0, height: 20.0),
                          MarkdownTaskCheckboxBaseline(
                            baselineOffset: 14.0,
                            child: SizedBox(width: 100.0, height: 24.0),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
        await tester.pumpWidget(buildColumnIndexHarness(0));
        await tester.pump();
        final RenderFirstChildBaselineColumn dynCol = tester
            .renderObject<RenderFirstChildBaselineColumn>(
              find.byType(FirstChildBaselineColumn),
            );
        final RenderMarkdownItemRow dynRow = tester
            .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
        expect(probedDynColActual, isNull);
        expect(
          dynCol.getDryBaseline(dynCol.constraints, TextBaseline.alphabetic),
          isNull,
        );
        expect(
          dynRow.firstChild!.localToGlobal(Offset.zero).dy -
              dynRow.localToGlobal(Offset.zero).dy,
          closeTo(0.0, 0.01),
        );
        await tester.pumpWidget(buildColumnIndexHarness(1));
        await tester.pump();
        expect(probedDynColActual, closeTo(34.0, 0.01));
        expect(
          dynCol.getDryBaseline(dynCol.constraints, TextBaseline.alphabetic),
          closeTo(probedDynColActual!, 0.01),
        );
        expect(
          dynRow.firstChild!.localToGlobal(Offset.zero).dy -
              dynRow.localToGlobal(Offset.zero).dy,
          closeTo(24.0, 0.01),
        );

        // 6. RenderMarkdownBaselineLeaderRow.computeDryBaseline returns summary
        // baseline rather than chevron baseline, matching actual baseline.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 200.0),
            child: const MarkdownView(
              '<details>\n<summary>Dry Summary</summary>\n\nBody\n\n</details>',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownBaselineLeaderRow leaderRow = tester
            .renderObject<RenderMarkdownBaselineLeaderRow>(
              find.byType(MarkdownBaselineLeaderRow),
            );
        final double summaryLocalBaseline =
            _globalAlphabeticBaseline(
              tester.renderObject<RenderBox>(find.text('Dry Summary')),
            ) -
            leaderRow.localToGlobal(Offset.zero).dy;
        expect(
          leaderRow.getDryBaseline(
            leaderRow.constraints,
            TextBaseline.alphabetic,
          ),
          closeTo(summaryLocalBaseline, 0.01),
        );

        double? probedLeaderActual;
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(400.0, 120.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _ActualBaselineProbe(
                  onBaseline: (double? b) => probedLeaderActual = b,
                  child: const MarkdownBaselineLeaderRow(
                    children: <Widget>[
                      MarkdownTaskCheckboxBaseline(
                        baselineOffset: 10.0,
                        child: SizedBox(width: 16.0, height: 16.0),
                      ),
                      SizedBox(width: 4.0),
                      Expanded(
                        child: MarkdownTaskCheckboxBaseline(
                          baselineOffset: 22.0,
                          child: SizedBox(width: 100.0, height: 28.0),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownBaselineLeaderRow probedLeader = tester
            .renderObject<RenderMarkdownBaselineLeaderRow>(
              find.byType(MarkdownBaselineLeaderRow),
            );
        expect(probedLeaderActual, closeTo(22.0, 0.01));
        expect(
          probedLeader.getDryBaseline(
            probedLeader.constraints,
            TextBaseline.alphabetic,
          ),
          closeTo(probedLeaderActual!, 0.01),
        );
      },
    );
  });

  group('Group 12 — Empty HTML block spacing', () {
    setUp(debugResetHtmlFragmentParseCount);

    testWidgets(
      'suppresses block spacing for visually empty HTML blocks across scrolling, non-scrolling, hybrid streaming, nested block columns, and cold-cache manual ASTs',
      (WidgetTester tester) async {
        // Mutations:
        // (a) return hasBottomSpacing = true on empty HtmlBlockNode -> gap
        //     becomes 5 * theme.blockSpacing;
        // (b) omit forward scan for trailing empty blocks -> adds extra
        //     theme.blockSpacing below 'Paragraph B'.
        const String md =
            'Paragraph A\n\n'
            '<!-- c1 -->\n\n'
            '<?xml version="1.0"?>\n\n'
            '<!DOCTYPE html>\n\n'
            '<![CDATA[plain cdata]]>\n\n'
            'Paragraph B\n\n'
            '<!-- trailing -->';

        // 1. Scrolling MarkdownView.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: const MarkdownView(
              md,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final Rect rectAScroll = tester.getRect(find.text('Paragraph A'));
        final Rect rectBScroll = tester.getRect(find.text('Paragraph B'));
        expect(
          rectBScroll.top - rectAScroll.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );

        // 2. Non-scrolling MarkdownView (verifies zero trailing gap too).
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 600.0,
                  child: MarkdownView(
                    md,
                    scrollable: false,
                    padding: EdgeInsets.zero,
                    theme: lightTheme,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final Rect rectANonScroll = tester.getRect(find.text('Paragraph A'));
        final Rect rectBNonScroll = tester.getRect(find.text('Paragraph B'));
        final Rect viewRect = tester.getRect(find.byType(MarkdownView));
        expect(
          rectBNonScroll.top - rectANonScroll.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );
        expect(
          viewRect.height,
          closeTo(rectBNonScroll.bottom - rectANonScroll.top, 0.5),
        );

        // 3. Active (un-finished) hybrid streaming view suppresses trailing
        // blockSpacing when only empty HTML blocks follow settled content.
        final StreamingMarkdownController activeStreamCtrl =
            StreamingMarkdownController();
        addTearDown(activeStreamCtrl.dispose);
        activeStreamCtrl.append(md);
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView.streaming(
              controller: activeStreamCtrl,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final Rect rectAActive = tester.getRect(find.text('Paragraph A'));
        final Rect rectBActive = tester.getRect(find.text('Paragraph B'));
        expect(
          rectBActive.top - rectAActive.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );
        final double activeExtent = _totalSliverScrollExtent(
          tester.renderObject(find.byType(CustomScrollView)),
        );
        expect(
          activeExtent,
          closeTo(rectBActive.bottom - rectAActive.top, 0.5),
        );

        // Finished streaming view preserves the same spacing.
        activeStreamCtrl.finish();
        await tester.pumpAndSettle();
        final Rect rectAStream = tester.getRect(find.text('Paragraph A'));
        final Rect rectBStream = tester.getRect(find.text('Paragraph B'));
        expect(
          rectBStream.top - rectAStream.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );

        // 3b. Leading empty HTML inside a multi-block footnote definition
        // leaks zero vertical padding above the trailing paragraph.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: const MarkdownView(
              'Ref[^1].\n\n[^1]: <!-- c -->\n\n    Footnote body',
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(
          (tester.getTopLeft(find.textContaining('Footnote body')).dy -
                  tester.getTopLeft(find.text('1.')).dy)
              .abs(),
          lessThanOrEqualTo(1.0),
        );

        // 4. Nested blockquote (_buildBlockColumn).
        const String quotedMd =
            '> Paragraph A\n'
            '>\n'
            '> <!-- c1 -->\n'
            '>\n'
            '> <?xml version="1.0"?>\n'
            '>\n'
            '> <!DOCTYPE html>\n'
            '>\n'
            '> <![CDATA[plain cdata]]>\n'
            '>\n'
            '> Paragraph B\n'
            '>\n'
            '> <!-- trailing -->';
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: const MarkdownView(
              quotedMd,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        final Rect rectAQuote = tester.getRect(find.text('Paragraph A'));
        final Rect rectBQuote = tester.getRect(find.text('Paragraph B'));
        expect(
          rectBQuote.top - rectAQuote.bottom,
          closeTo(
            lightTheme.blockSpacing *
                lightTheme.blockMetrics.nestedBlockSpacingFactor,
            0.5,
          ),
        );

        // 5. Cold-cache manual AST (rawHtmlBlockOptions == null) with
        // non-default MarkdownOptions.github() under default selectable: true:
        // honors fallback options in both block_selection and block_renderer
        // and parses each unique HtmlBlockNode at most once across rebuilds.
        await tester.pumpWidget(const SizedBox.shrink());
        debugResetHtmlFragmentParseCount();
        final MarkdownDocument manualDoc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            const ParagraphNode(
              blockId: 'p1',
              children: <MarkdownInlineNode>[TextNode('Manual A')],
            ),
            // The visible block's `<p>` carries the paragraph's bottom
            // margin, so the gap below it is one block spacing whether or not
            // an empty HTML block follows it.
            _htmlBlock('h1', '<div><p><cite>Visible cite</cite></p></div>'),
            _htmlBlock('h2', '<!-- empty -->'),
            const ParagraphNode(
              blockId: 'p2',
              children: <MarkdownInlineNode>[TextNode('Manual B')],
            ),
          ],
          options: MarkdownOptions.github(),
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView.document(
              document: manualDoc,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Visible cite'), findsOneWidget);
        expect(debugHtmlFragmentParseCount, 2);

        final Rect citeRect = tester.getRect(find.text('Visible cite'));
        final Rect manualBRect = tester.getRect(find.text('Manual B'));
        expect(
          manualBRect.top - citeRect.bottom,
          closeTo(lightTheme.blockSpacing, 0.5),
        );

        // Rebuild with dark theme and non-scrolling host under default
        // selectable: true triggers zero additional HTML fragment parses.
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView.document(
              document: manualDoc,
              padding: EdgeInsets.zero,
              theme: const MarkdownThemeData.dark(),
              scrollable: false,
            ),
          ),
        );
        await tester.pump();
        expect(debugHtmlFragmentParseCount, 2);

        // Direct unit checks on isVisuallyEmptyBlock & VisibleBlocks.
        expect(
          isVisuallyEmptyBlock(
            const FrontmatterNode(
              blockId: 'fm',
              frontmatter: MarkdownFrontmatter(
                format: 'yaml',
                raw: 'title: x',
                entries: <String, Object?>{'title': 'x'},
              ),
            ),
            showFrontmatter: false,
          ),
          isTrue,
        );
        expect(
          VisibleBlocks(const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'a',
              children: <MarkdownInlineNode>[TextNode('A')],
            ),
            HtmlBlockNode(blockId: 'e', literal: '<!-- end -->'),
          ], showFrontmatter: false).takesGapAfter(0, trailingSpacing: false),
          isFalse,
        );
      },
    );
  });

  group('Group 14 — Repeat footnote back-link superscripts', () {
    // The paragraph holding the back-link arrows, its plain text, and each
    // arrow's offset in that text.
    ({RenderParagraph paragraph, String plain, List<int> arrows}) backLinkRun(
      WidgetTester tester,
    ) {
      final Set<RenderObject> seen = Set<RenderObject>.identity();
      final RenderParagraph paragraph = <RenderParagraph>[
        for (final RenderObject ro in tester.allRenderObjects)
          if (seen.add(ro) &&
              ro is RenderParagraph &&
              ro.text.toPlainText(includeSemanticsLabels: false).contains('↩'))
            ro,
      ].single;
      final String plain = paragraph.text.toPlainText(
        includeSemanticsLabels: false,
      );
      return (
        paragraph: paragraph,
        plain: plain,
        arrows: <int>[
          for (int i = 0; i < plain.length; i++)
            if (plain[i] == '↩') i,
        ],
      );
    }

    Rect boxOf(RenderParagraph paragraph, int start, int end) => paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        )
        .first
        .toRect();

    TextStyle styleOfText(InlineSpan root, String text) {
      TextStyle? found;
      void visit(InlineSpan span, TextStyle inherited) {
        if (span is! TextSpan || found != null) {
          return;
        }
        final TextStyle style = span.style == null
            ? inherited
            : inherited.merge(span.style);
        if (span.text == text) {
          found = style;
          return;
        }
        for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
          visit(child, style);
        }
      }

      visit(root, const TextStyle());
      return found!;
    }

    testWidgets(
      'renders repeat back-link occurrence as superscript digit with indexed semantics label',
      (WidgetTester tester) async {
        // Mutation: draw the occurrence number at the arrow's size on the
        // arrow's baseline, or label the repeat back-link like the first
        // -> fails the script-size, raise and '1-2' semantics checks.
        final SemanticsHandle semantics = tester.ensureSemantics();
        try {
          final String fnMd = _readCorpusFile(
            'corpus/github/inputs/footnote-case-insensitive-label.md',
          );
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(600.0, 400.0),
              child: MarkdownView(
                fnMd,
                options: const MarkdownOptions(
                  footnoteLabelMatching:
                      MarkdownFootnoteLabelMatching.normalized,
                ),
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          final double noteFontSize =
              lightTheme.fontSize * lightTheme.blockMetrics.footnoteFontScale;
          void expectRaisedRepeat(String label) {
            final ({RenderParagraph paragraph, String plain, List<int> arrows})
            run = backLinkRun(tester);
            expect(run.plain, endsWith('↩ ↩2'), reason: label);
            expect(run.arrows, hasLength(2), reason: label);
            expect(
              styleOfText(run.paragraph.text, '2').fontSize,
              closeTo(
                noteFontSize * lightTheme.chromeMetrics.scriptFontScale,
                0.01,
              ),
              reason: label,
            );
            final double firstArrowTop = boxOf(
              run.paragraph,
              run.arrows.first,
              run.arrows.first + 1,
            ).top;
            final double repeatArrowTop = boxOf(
              run.paragraph,
              run.arrows.last,
              run.arrows.last + 1,
            ).top;
            final double digitTop = boxOf(
              run.paragraph,
              run.arrows.last + 1,
              run.arrows.last + 2,
            ).top;
            expect(
              (firstArrowTop - repeatArrowTop).abs(),
              lessThanOrEqualTo(0.5),
              reason: label,
            );
            expect(digitTop, lessThan(repeatArrowTop - 1.0), reason: label);
            expect(
              find.semantics.byLabel('Back to footnote reference 1-2'),
              findsOne,
              reason: label,
            );
          }

          expectRaisedRepeat('paragraph last');
          expect(
            find.semantics.byLabel('Back to footnote reference 1'),
            findsOne,
          );

          // A footnote ending with a code block draws its back-links as a line
          // of their own below it, with the same raised repeat number.
          const String nonParaFnMd =
              'Ref[^1] and again[^1].\n\n'
              '[^1]: Intro.\n\n'
              '    ```dart\n'
              '    void main() {}\n'
              '    ```\n';
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(600.0, 400.0),
              child: const MarkdownView(
                nonParaFnMd,
                padding: EdgeInsets.zero,
                theme: lightTheme,
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expectRaisedRepeat('code block last');
          expect(
            backLinkRun(tester).plain,
            '↩ ↩2',
            reason: 'the back-link line holds only the back-links',
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('Group 15 — <details> disclosure triangle baseline', () {
    testWidgets(
      'aligns disclosure chevron alphabetic baseline with line 1 of single-line and multi-line wrapped summaries',
      (WidgetTester tester) async {
        // Mutation: restore CrossAxisAlignment.center with height: 1.1 on the
        // chevron -> chevron baseline sits > 2.0 px above single-line summary
        // and drops to line 2 on a 3-line wrapped summary.
        final String detailsMd = _readCorpusFile(
          'corpus/github/inputs/html-details-open-attribute.md',
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(600.0, 400.0),
            child: MarkdownView(
              detailsMd,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderBox openSummaryBox = tester.renderObject<RenderBox>(
          find.text('Expanded Details'),
        );
        final RenderBox openSummaryRow = tester.renderObject<RenderBox>(
          find.byType(MarkdownBaselineLeaderRow).first,
        );
        final double openChevronBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('▾')),
        );
        final double openSummaryBase = _globalAlphabeticBaseline(
          openSummaryBox,
        );
        expect(
          (openChevronBase - openSummaryBase).abs(),
          lessThanOrEqualTo(0.5),
        );
        expect(
          openSummaryRow.size.height,
          closeTo(openSummaryBox.size.height, 0.01),
        );

        const String wrappedDetailsMd =
            '<details>\n'
            '<summary>This is a deliberately long disclosure summary that wraps cleanly across at least three lines inside a four hundred twenty pixel viewport</summary>\n\n'
            'Body text.\n\n'
            '</details>';
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(420.0, 400.0),
            child: const MarkdownView(
              wrappedDetailsMd,
              padding: EdgeInsets.zero,
              theme: lightTheme,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderBox wrappedSummaryBox = tester.renderObject<RenderBox>(
          find.textContaining('This is a deliberately long'),
        );
        expect(
          wrappedSummaryBox.size.height,
          greaterThanOrEqualTo(
            lightTheme.fontSize * lightTheme.lineHeight * 2.5,
          ),
        );
        final double wrappedChevronBase = _globalAlphabeticBaseline(
          tester.renderObject<RenderBox>(find.text('▸')),
        );
        final double wrappedSummaryBase = _globalAlphabeticBaseline(
          wrappedSummaryBox,
        );
        expect(
          (wrappedChevronBase - wrappedSummaryBase).abs(),
          lessThanOrEqualTo(0.5),
        );
      },
    );
  });
}
