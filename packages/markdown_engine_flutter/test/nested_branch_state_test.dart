import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart' show forEachChildBlockList;
import 'package:markdown_engine/src/document.dart' show replaceDocumentBlocks;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show carryNestingFacts, containerNestsDeeply, debugDeepNestingVisitCount;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownHorizontalOverflowBox,
        MarkdownTextLeaf,
        RenderHorizontalOverflowBox;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show FirstChildBaselineColumn, MarkdownItemRow;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

const MarkdownOptions _htmlOptions = MarkdownOptions(resolveHtml: true);

Future<void> _pumpHost(
  WidgetTester tester,
  Widget view, {
  required double width,
  double height = 4000.0,
}) async {
  tester.view.physicalSize = Size(1000.0, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: view),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

Set<String> _drawnTexts(WidgetTester tester) => <String>{
  for (final RenderObject object
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
    if (object case final MarkdownTextLeaf leaf when leaf.isContentLeaf)
      leaf.leafText,
};

List<RenderHorizontalOverflowBox> _overflowingBoxes(WidgetTester tester) =>
    tester
        .renderObjectList<RenderHorizontalOverflowBox>(
          find.byType(MarkdownHorizontalOverflowBox),
        )
        .where((RenderHorizontalOverflowBox box) => box.debugIsOverflowing)
        .toList();

Offset _centerOf(RenderBox box) =>
    box.localToGlobal(box.size.center(Offset.zero));

FocusNode _overflowBoxFocusNode() =>
    FocusManager.instance.rootScope.descendants.singleWhere(
      (FocusNode node) => node.debugLabel == 'MarkdownHorizontalOverflowBox',
    );

RenderMarkdownStreamingCanvas _canvas(WidgetTester tester) =>
    tester.renderObject<RenderMarkdownStreamingCanvas>(
      find.byType(MarkdownStreamingCanvasLeaf),
    );

String _detailsIdAt(StreamingMarkdownController controller, int itemIndex) {
  final ListNode list = controller.document.blocks.single as ListNode;
  final DetailsBlockNode details =
      list.items[itemIndex].children.single as DetailsBlockNode;
  return details.blockId;
}

Future<void> _panBy(
  WidgetTester tester,
  Offset center,
  double dx, {
  int pointer = 1,
}) async {
  final TestPointer trackpad = TestPointer(pointer, PointerDeviceKind.trackpad);
  await tester.sendEventToBinding(trackpad.panZoomStart(center));
  await tester.sendEventToBinding(
    trackpad.panZoomUpdate(center, pan: Offset(dx, 0.0)),
  );
  await tester.sendEventToBinding(trackpad.panZoomEnd());
  await tester.pump();
}

/// Sources with a container in which two blocks of one type start at the same
/// offset.
const List<String> _sharedOffsetSources = <String>[
  '> </p>\n> \n> </li>x',
  'x<li>\n<p>',
];

/// The most blocks of one type any one container in [blocks] has at one
/// source offset.
int _mostAtOneOffset(List<MarkdownBlockNode> blocks) {
  int most = 0;
  void visit(List<MarkdownBlockNode> children) {
    final Map<String, int> counts = <String, int>{};
    for (final MarkdownBlockNode child in children) {
      final String start = '${child.runtimeType}@${child.span.startOffset}';
      final int count = counts[start] = (counts[start] ?? 0) + 1;
      most = math.max(most, count);
      forEachChildBlockList(child, visit);
    }
  }

  visit(blocks);
  return most;
}

const List<String> _nestingPieces = <String>[
  '> ',
  '> > ',
  '- ',
  '  - ',
  '    ',
  '1. ',
  'word ',
  'word\n',
  '\n',
  '\n\n',
  '>\n',
  '> - item\n',
  '> > > deep\n',
  '- > quote\n',
  '> [!NOTE]\n',
  '<details>\n<summary>s</summary>\n\n',
  '</details>\n\n',
  '<div>',
  '</div>\n',
  '<blockquote>',
  '</blockquote>\n',
  '[^1]',
  '\n[^1]: note\n',
  '```\n',
  '[^2]',
  '\n[^2]: > note\n',
  '    > > deep\n',
  '\n\n    > > > deep\n',
  '![<blockquote><blockquote>Deep</blockquote></blockquote>][ref]\n',
  '\n[ref]: /a\n',
  '> \n> [ref]: /a\n',
  '> middle\n',
  'HTML ',
  '\n*[HTML]: x\n',
];

/// Whether each container in [blocks] nests deeply, in document order, each
/// asked before the ones inside it.
List<bool> _deepContainers(List<MarkdownBlockNode> blocks) {
  final List<bool> deep = <bool>[];
  void visit(List<MarkdownBlockNode> children) {
    for (final MarkdownBlockNode child in children) {
      deep.add(containerNestsDeeply(child, fallbackOptions: _htmlOptions));
      forEachChildBlockList(child, visit);
    }
  }

  visit(blocks);
  return deep;
}

void main() {
  // Mutation: return `list.items[index].blockId` from `listItemBranchId` in
  // `block_scope.dart` so `_ensureHorizontalScrollRegions` disposes the scroll
  // state when `_tailIdPrefix` rotates.
  testWidgets(
    'a streamed list item on the canvas keeps its horizontal scroll offset '
    'and view focus across leading freezes, unfreeze, and finish',
    (WidgetTester tester) async {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: _htmlOptions);
      controller.append('- Plain < 0\n- > > > > > > Deep 1');
      addTearDown(controller.dispose);
      final FocusNode viewFocus = FocusNode();
      addTearDown(viewFocus.dispose);

      await _pumpHost(
        tester,
        MarkdownView.streaming(
          key: const ValueKey<String>('canvas-stream'),
          controller: controller,
          focusNode: viewFocus,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        ),
        width: 200.0,
      );
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas canvas = _canvas(tester);
      final ListNode list0 = controller.document.blocks.single as ListNode;
      final String initialListId = list0.blockId;
      final String initialItemId = list0.items[1].blockId;

      viewFocus.requestFocus();
      await tester.pump();
      expect(viewFocus.hasPrimaryFocus, isTrue);
      expect(canvas.debugHorizontalScrollRegions, hasLength(1));
      expect(canvas.debugHorizontalScrollRegions.single.maxScrollOffset, 126.0);

      final Offset center = canvas.localToGlobal(
        canvas.debugHorizontalScrollRegions.single.blockRect.center,
      );
      await _panBy(tester, center, -60.0);
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 60.0);
      expect(viewFocus.hasPrimaryFocus, isTrue);

      // `Plain < 0` freezes, so the next parse starts at `Deep 1`.
      controller.append('\n- Plain 2');
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 60.0);
      expect(viewFocus.hasPrimaryFocus, isTrue);

      // That parse gives `Deep 1` another block id, then freezes it and
      // `Plain 2`.
      controller.append('\n- Plain 3\n');
      await tester.pump();
      final String afterFirstFreezeId =
          (controller.document.blocks.single as ListNode).items[1].blockId;
      expect(afterFirstFreezeId, isNot(initialItemId));
      expect(
        (controller.document.blocks.single as ListNode).items,
        hasLength(4),
      );
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 60.0);
      expect(viewFocus.hasPrimaryFocus, isTrue);

      // Blank line turns the list loose and triggers `_unfreezeOpenList()`,
      // rotating both `list.blockId` and `Deep 1`'s blockId.
      controller.append('\n- Loose 4\n');
      await tester.pump();
      final ListNode unfrozen = controller.document.blocks.single as ListNode;
      expect(unfrozen.blockId, isNot(initialListId));
      expect(unfrozen.items[1].blockId, isNot(afterFirstFreezeId));
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 60.0);
      expect(viewFocus.hasPrimaryFocus, isTrue);

      controller.finish();
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 60.0);
      expect(viewFocus.hasPrimaryFocus, isTrue);
    },
  );

  // Mutation: set `blockId: list.items[index].blockId` in
  // `RenderMarkdownStreamingCanvas._listOfItem` so the active pan recognizer is
  // disposed mid-gesture when a leading item freezes.
  testWidgets(
    'an active horizontal drag on the streaming canvas continues without '
    'cancellation across leading freezes, unfreeze, and finish',
    (WidgetTester tester) async {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: _htmlOptions);
      controller.append('- Plain < 0\n- > > > > > > Deep 1');
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        MarkdownView.streaming(
          key: const ValueKey<String>('canvas-drag'),
          controller: controller,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        ),
        width: 200.0,
      );
      final RenderMarkdownStreamingCanvas canvas = _canvas(tester);
      final Offset center = canvas.localToGlobal(
        canvas.debugHorizontalScrollRegions.single.blockRect.center,
      );

      final TestPointer drag = TestPointer(2, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(drag.panZoomStart(center));
      await tester.sendEventToBinding(
        drag.panZoomUpdate(center, pan: const Offset(-20.0, 0.0)),
      );
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 20.0);
      expect(canvas.debugHorizontalScrollRecognizerCount, 1);

      controller.append('\n- Plain 2');
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(center, pan: const Offset(-35.0, 0.0)),
      );
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 35.0);

      controller.append('\n- Plain 3\n');
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(center, pan: const Offset(-50.0, 0.0)),
      );
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 50.0);

      controller.append('\n- Loose 4\n');
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(center, pan: const Offset(-65.0, 0.0)),
      );
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 65.0);

      controller.finish();
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(center, pan: const Offset(-80.0, 0.0)),
      );
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 80.0);

      await tester.sendEventToBinding(drag.panZoomEnd());
      await tester.pump();
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 80.0);
    },
  );

  // Mutation: return `list.blockId` from `streamedBlockId` or read
  // `renderContext.streamIdentity?.value ?? false` instead of
  // `renderContext.streamIdentity != null` in `_buildList`, unmounting
  // the item's overflow box on unfreeze or `finish()`.
  testWidgets(
    'a streamed deep item on the widget path keeps its scroll offset, focus, '
    'and an active drag across leading freezes, unfreeze, and finish',
    (WidgetTester tester) async {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: _htmlOptions);
      controller.append('- [link](/u) Plain < 0\n- > > > > > > Deep 1');
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        MarkdownView.streaming(
          key: const ValueKey<String>('widget-stream'),
          controller: controller,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        ),
        width: 200.0,
      );
      await tester.pump();
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);

      final ListNode list0 = controller.document.blocks.single as ListNode;
      final String initialListId = list0.blockId;
      final String initialItemId = list0.items[1].blockId;

      final RenderHorizontalOverflowBox box = _overflowingBoxes(tester).single;
      expect(box.debugMaxScrollOffset, 126.0);
      final FocusNode boxFocus = _overflowBoxFocusNode();
      boxFocus.requestFocus();
      await tester.pump();
      expect(boxFocus.hasPrimaryFocus, isTrue);

      final Offset center = _centerOf(_overflowingBoxes(tester).single);
      await _panBy(tester, center, -60.0, pointer: 3);
      expect(box.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Plain 2');
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Plain 3\n');
      await tester.pump();
      final String afterFirstFreezeId =
          (controller.document.blocks.single as ListNode).items[1].blockId;
      expect(afterFirstFreezeId, isNot(initialItemId));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Loose 4\n');
      await tester.pump();
      final ListNode unfrozen = controller.document.blocks.single as ListNode;
      expect(unfrozen.blockId, isNot(initialListId));
      expect(unfrozen.items[1].blockId, isNot(afterFirstFreezeId));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      controller.finish();
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 108.0);

      // Verify an active drag in progress on the widget path survives all
      // four streaming state transitions without cancellation.
      final StreamingMarkdownController dragController =
          StreamingMarkdownController(options: _htmlOptions);
      dragController.append('- [link](/u) Plain < 0\n- > > > > > > Deep 1');
      addTearDown(dragController.dispose);

      await _pumpHost(
        tester,
        MarkdownView.streaming(
          key: const ValueKey<String>('widget-drag'),
          controller: dragController,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        ),
        width: 200.0,
      );
      final Offset dragCenter = _centerOf(_overflowingBoxes(tester).single);
      final TestPointer drag = TestPointer(4, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(drag.panZoomStart(dragCenter));
      await tester.sendEventToBinding(
        drag.panZoomUpdate(dragCenter, pan: const Offset(-20.0, 0.0)),
      );
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 20.0);
      expect(_overflowingBoxes(tester).single.debugIsPanning, isTrue);

      dragController.append('\n- Plain 2');
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(dragCenter, pan: const Offset(-35.0, 0.0)),
      );
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 35.0);
      expect(_overflowingBoxes(tester).single.debugIsPanning, isTrue);

      dragController.append('\n- Plain 3\n');
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(dragCenter, pan: const Offset(-50.0, 0.0)),
      );
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 50.0);
      expect(_overflowingBoxes(tester).single.debugIsPanning, isTrue);

      dragController.append('\n- Loose 4\n');
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(dragCenter, pan: const Offset(-65.0, 0.0)),
      );
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 65.0);
      expect(_overflowingBoxes(tester).single.debugIsPanning, isTrue);

      dragController.finish();
      await tester.pump();
      await tester.sendEventToBinding(
        drag.panZoomUpdate(dragCenter, pan: const Offset(-80.0, 0.0)),
      );
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 80.0);
      expect(_overflowingBoxes(tester).single.debugIsPanning, isTrue);

      await tester.sendEventToBinding(drag.panZoomEnd());
      await tester.pump();
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 80.0);
      expect(_overflowingBoxes(tester).single.debugIsPanning, isFalse);
    },
  );

  // Mutation: return `node.blockId` unconditionally from
  // `_DetailsBranchState._stateKeyOf` so freezing a leading item forgets the
  // open state of an uncontrolled `<details>` block when its `blockId` rotates.
  testWidgets(
    'a streamed list item with an uncontrolled details block keeps it open, '
    'focused, and scrolled across leading freezes, unfreeze, and finish',
    (WidgetTester tester) async {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: _htmlOptions);
      controller.append(
        '- [link](/u) Plain < 0\n'
        '- <details>\n'
        '  <summary>Summary</summary>\n\n'
        '  > > Deep 1\n\n'
        '  </details>',
      );
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        MarkdownView.streaming(
          key: const ValueKey<String>('widget-details-stream'),
          controller: controller,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        ),
        width: 200.0,
      );
      expect(_overflowingBoxes(tester), isEmpty);
      expect(_drawnTexts(tester), isNot(contains('Deep 1')));

      final String initialDetailsId = _detailsIdAt(controller, 1);

      final FocusNode summaryFocus = Focus.of(
        tester.element(find.text('Summary')),
      );
      summaryFocus.requestFocus();
      await tester.pump();
      expect(summaryFocus.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_drawnTexts(tester), contains('Deep 1'));
      expect(summaryFocus.hasPrimaryFocus, isTrue);
      expect(_overflowingBoxes(tester).single.debugMaxScrollOffset, 68.0);

      final Offset center = _centerOf(_overflowingBoxes(tester).single);
      await _panBy(tester, center, -60.0, pointer: 5);
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(summaryFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Plain 2');
      await tester.pump();
      final String afterFirstFreezeDetailsId = _detailsIdAt(controller, 1);
      expect(afterFirstFreezeDetailsId, isNot(initialDetailsId));
      expect(_drawnTexts(tester), contains('Deep 1'));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(summaryFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Plain 3\n');
      await tester.pump();
      expect(_drawnTexts(tester), contains('Deep 1'));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(summaryFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Loose 4\n');
      await tester.pump();
      expect(_drawnTexts(tester), contains('Deep 1'));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(summaryFocus.hasPrimaryFocus, isTrue);

      controller.finish();
      await tester.pump();
      expect(_drawnTexts(tester), contains('Deep 1'));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(summaryFocus.hasPrimaryFocus, isTrue);
    },
  );

  // Mutation: key non-streamed list item branches by slot index
  // (`'${list.blockId}#$index'`) in `listItemBranchId`
  // so inserting or removing items above transfers state to the wrong item.
  testWidgets(
    'an edited list keeps scroll offset, focus, and open details state on '
    'the item whose content moved when items are inserted or removed above',
    (WidgetTester tester) async {
      const Key viewKey = ValueKey<String>('edited-list');
      const String first = '- > > > > > > First\n';
      const String inserted = '- > > > > > > Inserted\n';
      const String details =
          '- <details>\n'
          '  <summary>Summary</summary>\n\n'
          '  > > Deep\n\n'
          '  </details>\n';

      Widget buildView(String source) => MarkdownView(
        source,
        key: viewKey,
        options: _htmlOptions,
        theme: const MarkdownThemeData.light(),
        padding: EdgeInsets.zero,
      );

      await _pumpHost(tester, buildView('$first$details'), width: 200.0);
      final FocusNode summaryFocus = Focus.of(
        tester.element(find.text('Summary')),
      );
      summaryFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      List<double> maxScrolls() => <double>[
        for (final RenderHorizontalOverflowBox b in _overflowingBoxes(tester))
          b.debugMaxScrollOffset,
      ];
      List<double> scrollOffsets() => <double>[
        for (final RenderHorizontalOverflowBox b in _overflowingBoxes(tester))
          b.debugScrollOffset,
      ];

      final List<RenderHorizontalOverflowBox> boxes = _overflowingBoxes(tester);
      expect(maxScrolls(), <double>[126.0, 68.0]);
      final Offset detailsBoxCenter = _centerOf(boxes[1]);
      await _panBy(tester, detailsBoxCenter, -60.0, pointer: 6);
      expect(scrollOffsets(), <double>[0.0, 60.0]);

      await _pumpHost(
        tester,
        buildView('$first$inserted$details'),
        width: 200.0,
      );
      expect(maxScrolls(), <double>[126.0, 126.0, 68.0]);
      expect(scrollOffsets(), <double>[0.0, 0.0, 60.0]);
      expect(_drawnTexts(tester), contains('Deep'));
      expect(summaryFocus.hasPrimaryFocus, isTrue);

      await _pumpHost(tester, buildView(details), width: 200.0);
      expect(maxScrolls(), <double>[68.0]);
      expect(scrollOffsets(), <double>[60.0]);
      expect(_drawnTexts(tester), contains('Deep'));
      expect(summaryFocus.hasPrimaryFocus, isTrue);
    },
  );

  // Mutation: in `reconcileFallbackWindow`, give the blocks of a definition
  // whose content differs the ids the next document made.
  testWidgets(
    'a details block that is a whole footnote stays open as its text is '
    'edited',
    (WidgetTester tester) async {
      Widget buildView(String body) => MarkdownView(
        'Text[^1].\n\n[^1]: <details><summary>Summary</summary>\n\n'
        '    $body\n\n    </details>\n',
        key: const ValueKey<String>('edited-footnote'),
        options: _htmlOptions,
        theme: const MarkdownThemeData.light(),
        padding: EdgeInsets.zero,
      );

      await _pumpHost(tester, buildView('bod'), width: 400.0);
      expect(_drawnTexts(tester), isNot(contains('bod')));
      await tester.tap(find.text('Summary'));
      await tester.pumpAndSettle();
      expect(_drawnTexts(tester), contains('bod'));

      for (final String body in <String>['body', 'bodys']) {
        await _pumpHost(tester, buildView(body), width: 400.0);
        await tester.pumpAndSettle();
        expect(_drawnTexts(tester), contains(body));
      }
    },
  );

  // Mutation: set `final bool singleItemStartsBranch = false;` in `_buildList`
  // so a 1-item list omits `FirstChildBaselineColumn` and `ValueKey`, dropping
  // the surviving branch when growing to 2 items or shrinking back to 1.
  testWidgets(
    'a list growing from one item to two and shrinking back keeps the branch '
    'of the item that stays, whether first or last',
    (WidgetTester tester) async {
      const String deepItem = '- > > > > > > Deep text\n';
      const String detailsItem =
          '- <details>\n'
          '  <summary>Summary</summary>\n\n'
          '  > > Deep text\n\n'
          '  </details>\n';

      for (final bool staysFirst in <bool>[true, false]) {
        final Key deepKey = ValueKey<String>('deep-$staysFirst');
        Widget deepView(String source) => MarkdownView(
          source,
          key: deepKey,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        );

        await _pumpHost(tester, deepView(deepItem), width: 200.0);
        await tester.pump();
        final FocusNode boxFocus = _overflowBoxFocusNode();
        boxFocus.requestFocus();
        await tester.pump();
        expect(boxFocus.hasPrimaryFocus, isTrue);
        expect(_overflowingBoxes(tester).single.debugMaxScrollOffset, 126.0);

        await _panBy(
          tester,
          _centerOf(_overflowingBoxes(tester).single),
          -60.0,
          pointer: staysFirst ? 10 : 11,
        );
        expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);

        final String twoDeep = staysFirst
            ? '$deepItem- Second\n'
            : '- First\n$deepItem';
        await _pumpHost(tester, deepView(twoDeep), width: 200.0);
        expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
        expect(boxFocus.hasPrimaryFocus, isTrue);

        await _pumpHost(tester, deepView(deepItem), width: 200.0);
        expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
        expect(boxFocus.hasPrimaryFocus, isTrue);

        final Key detailsKey = ValueKey<String>('details-$staysFirst');
        Widget detailsView(String source) => MarkdownView(
          source,
          key: detailsKey,
          options: _htmlOptions,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        );

        await _pumpHost(tester, detailsView(detailsItem), width: 200.0);
        final FocusNode summaryFocus = Focus.of(
          tester.element(find.text('Summary')),
        );
        summaryFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(_overflowingBoxes(tester).single.debugMaxScrollOffset, 68.0);

        await _panBy(
          tester,
          _centerOf(_overflowingBoxes(tester).single),
          -60.0,
          pointer: staysFirst ? 12 : 13,
        );
        expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);

        final String twoDetails = staysFirst
            ? '$detailsItem- Second\n'
            : '- First\n$detailsItem';
        await _pumpHost(tester, detailsView(twoDetails), width: 200.0);
        expect(_drawnTexts(tester), contains('Deep text'));
        expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
        expect(summaryFocus.hasPrimaryFocus, isTrue);

        await _pumpHost(tester, detailsView(detailsItem), width: 200.0);
        expect(_drawnTexts(tester), contains('Deep text'));
        expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
        expect(summaryFocus.hasPrimaryFocus, isTrue);
      }
    },
  );

  // Mutation: set `final bool singleItemStartsBranch = items.length == 1;` in
  // `_buildList` so flat one-item lists pay for `FirstChildBaselineColumn` and
  // item keys.
  testWidgets(
    'a flat or shallow one-item list builds without FirstChildBaselineColumn '
    'while a one-item branch list mounts one',
    (WidgetTester tester) async {
      for (final String shallow in <String>[
        '- Flat item\n',
        '- > Shallow quote\n',
      ]) {
        await _pumpHost(
          tester,
          MarkdownView(
            shallow,
            key: ValueKey<String>(shallow),
            theme: const MarkdownThemeData.light(),
            padding: EdgeInsets.zero,
          ),
          width: 200.0,
        );
        expect(find.byType(FirstChildBaselineColumn), findsNothing);
        expect(
          tester.widget<MarkdownItemRow>(find.byType(MarkdownItemRow)).key,
          isNull,
        );
      }

      await _pumpHost(
        tester,
        const MarkdownView(
          '- > > > > > > Deep text\n',
          key: ValueKey<String>('single-branch'),
          theme: MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        ),
        width: 200.0,
      );
      expect(find.byType(FirstChildBaselineColumn), findsOneWidget);
    },
  );

  // Mutation: let `_startsDetailsBranch` also ask for a depth of three, or let
  // `nestedInsetMemoFor` return `null` for a shallow branch, so an edit across
  // the threshold swaps the widgets above the details block and drops its open
  // state and focus.
  testWidgets(
    'an edit taking a container with an uncontrolled details block across '
    'the depth threshold in either direction keeps it open and focused',
    (WidgetTester tester) async {
      const String topShallow =
          '<details>\n<summary>Summary</summary>\n\n'
          '> One quote\n\n</details>\n';
      const String topDeep =
          '<details>\n<summary>Summary</summary>\n\n'
          '> > Two quotes\n\n</details>\n';
      const String quotedShallow =
          '> <details>\n> <summary>Summary</summary>\n>\n'
          '> Plain body\n>\n> </details>\n';
      const String quotedDeep =
          '> <details>\n> <summary>Summary</summary>\n>\n'
          '> > Quoted body\n>\n> </details>\n';
      const Map<String, List<String>> cases = <String, List<String>>{
        'top-level details': <String>[topShallow, topDeep],
        'quoted details': <String>[quotedShallow, quotedDeep],
      };

      for (final MapEntry<String, List<String>> entry in cases.entries) {
        final String name = entry.key;
        final String shallow = entry.value[0];
        final String deep = entry.value[1];
        final bool isTop = name == 'top-level details';
        final String shallowLeaf = isTop ? 'One quote' : 'Plain body';
        final String deepLeaf = isTop ? 'Two quotes' : 'Quoted body';

        // Direction 1: shallow (2 levels) -> deep (3 levels) -> shallow.
        final Key upKey = ValueKey<String>('$name-up');
        Widget upView(String source) => MarkdownView(
          source,
          key: upKey,
          options: _htmlOptions,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        );

        await _pumpHost(tester, upView(shallow), width: 200.0);
        final FocusNode upFocus = Focus.of(
          tester.element(find.text('Summary')),
        );
        upFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(_drawnTexts(tester), contains(shallowLeaf), reason: name);
        expect(_overflowingBoxes(tester), isEmpty, reason: name);
        expect(upFocus.hasPrimaryFocus, isTrue, reason: name);

        await _pumpHost(tester, upView(deep), width: 200.0);
        expect(_drawnTexts(tester), contains(deepLeaf), reason: name);
        expect(
          _overflowingBoxes(tester).single.debugMaxScrollOffset,
          42.0,
          reason: name,
        );
        expect(upFocus.hasPrimaryFocus, isTrue, reason: name);

        await _pumpHost(tester, upView(shallow), width: 200.0);
        expect(_drawnTexts(tester), contains(shallowLeaf), reason: name);
        expect(_overflowingBoxes(tester), isEmpty, reason: name);
        expect(upFocus.hasPrimaryFocus, isTrue, reason: name);

        // Direction 2: deep (3 levels) -> shallow (2 levels) -> deep.
        final Key downKey = ValueKey<String>('$name-down');
        Widget downView(String source) => MarkdownView(
          source,
          key: downKey,
          options: _htmlOptions,
          theme: const MarkdownThemeData.light(),
          padding: EdgeInsets.zero,
        );

        await _pumpHost(tester, downView(deep), width: 200.0);
        final FocusNode downFocus = Focus.of(
          tester.element(find.text('Summary')),
        );
        downFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(_drawnTexts(tester), contains(deepLeaf), reason: name);
        expect(
          _overflowingBoxes(tester).single.debugMaxScrollOffset,
          42.0,
          reason: name,
        );
        expect(downFocus.hasPrimaryFocus, isTrue, reason: name);

        await _pumpHost(tester, downView(shallow), width: 200.0);
        expect(_drawnTexts(tester), contains(shallowLeaf), reason: name);
        expect(_overflowingBoxes(tester), isEmpty, reason: name);
        expect(downFocus.hasPrimaryFocus, isTrue, reason: name);

        await _pumpHost(tester, downView(deep), width: 200.0);
        expect(_drawnTexts(tester), contains(deepLeaf), reason: name);
        expect(
          _overflowingBoxes(tester).single.debugMaxScrollOffset,
          42.0,
          reason: name,
        );
        expect(downFocus.hasPrimaryFocus, isTrue, reason: name);
      }
    },
  );

  // Mutation: do nothing in `carryNestingFacts`, so a stream walks every item
  // again for each token, or ignore the facts kept for a child in
  // `_walkNesting`, so an edited view does.
  testWidgets(
    'a token appended to a shallow two-level quote of 200 blocks walks the '
    'same constant node count as one of 20 blocks',
    (WidgetTester tester) async {
      Future<int> visitsForQuote({
        required String host,
        required String lead,
        required String Function(int index) childAt,
        required String tailPrefix,
        required int blockCount,
      }) async {
        final bool streams =
            host == 'the streaming canvas' || host == 'a streamed widget view';
        final StringBuffer buffer = StringBuffer(lead);
        for (int i = 0; i < blockCount; i++) {
          buffer.write(childAt(i));
        }
        buffer.write(tailPrefix);
        if (host != 'the streaming canvas') {
          buffer.write('[link](/url) ');
        }
        buffer.write('tail');
        String source = buffer.toString();

        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: _htmlOptions)..append(source);
        addTearDown(controller.dispose);
        final Key key = UniqueKey();
        Future<void> pump() => _pumpHost(
          tester,
          streams
              ? MarkdownView.streaming(
                  key: key,
                  controller: controller,
                  theme: const MarkdownThemeData.light(),
                )
              : MarkdownView(
                  source,
                  key: key,
                  options: _htmlOptions,
                  theme: const MarkdownThemeData.light(),
                  scrollable: host == 'an edited view that scrolls',
                ),
          width: 300.0,
          // Tall enough for 200 blocks in a view that does not scroll.
          height: 12000.0,
        );
        Future<void> addToken() {
          source += ' word';
          controller.append(' word');
          return streams ? tester.pump() : pump();
        }

        await pump();
        await addToken();
        debugDeepNestingVisitCount = 0;
        await addToken();
        expect(
          find.byType(MarkdownStreamingCanvasLeaf),
          host == 'the streaming canvas' ? findsOneWidget : findsNothing,
          reason: host,
        );
        return debugDeepNestingVisitCount;
      }

      for (final String host in <String>[
        'the streaming canvas',
        'a streamed widget view',
        'an edited view',
        'an edited view that scrolls',
      ]) {
        final int paragraph20 = await visitsForQuote(
          host: host,
          lead: '> > lead\n',
          childAt: (int i) => '>\n> paragraph $i\n',
          tailPrefix: '>\n> ',
          blockCount: 20,
        );
        final int paragraph200 = await visitsForQuote(
          host: host,
          lead: '> > lead\n',
          childAt: (int i) => '>\n> paragraph $i\n',
          tailPrefix: '>\n> ',
          blockCount: 200,
        );
        // The quote itself: a paragraph is no container to walk.
        expect(paragraph20, 1, reason: '$host paragraphs');
        expect(paragraph200, 1, reason: '$host paragraphs');

        final int list20 = await visitsForQuote(
          host: host,
          lead: '> > lead\n>\n',
          childAt: (int i) => '> - item $i\n',
          tailPrefix: '> - ',
          blockCount: 20,
        );
        final int list200 = await visitsForQuote(
          host: host,
          lead: '> > lead\n>\n',
          childAt: (int i) => '> - item $i\n',
          tailPrefix: '> - ',
          blockCount: 200,
        );
        // The quote, its list and the item the token is in.
        expect(list20, 3, reason: '$host list items');
        expect(list200, 3, reason: '$host list items');
      }

      const String detailsLead =
          '> <details>\n> <summary>Summary</summary>\n>\n'
          '> Plain\n>\n> </details>\n';
      for (final String host in <String>[
        'a streamed widget view',
        'an edited view',
        'an edited view that scrolls',
      ]) {
        final int details20 = await visitsForQuote(
          host: host,
          lead: detailsLead,
          childAt: (int i) => '>\n> paragraph $i\n',
          tailPrefix: '>\n> ',
          blockCount: 20,
        );
        final int details200 = await visitsForQuote(
          host: host,
          lead: detailsLead,
          childAt: (int i) => '>\n> paragraph $i\n',
          tailPrefix: '>\n> ',
          blockCount: 200,
        );
        // The closed details block keeps its body out of what is drawn.
        expect(_drawnTexts(tester), isNot(contains('Plain')), reason: host);
        expect(details20, 1, reason: '$host details');
        expect(details200, 1, reason: '$host details');
      }
    },
  );

  // Mutation: answer `block.children.isNotEmpty` for a `DetailsBlockNode` in
  // `blockNeedsOwnSelectionContainer`, so the first text below the summary
  // mounts a selection container above the block.
  testWidgets(
    'a streamed details block opened before its body arrives stays open and '
    'focused as the body does',
    (WidgetTester tester) async {
      const Map<String, (String, String)> cases = <String, (String, String)>{
        'in a quote': ('> ', '> '),
        'in a list item': ('- ', '  '),
      };
      for (final MapEntry<String, (String, String)> entry in cases.entries) {
        final (String first, String rest) = entry.value;
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: _htmlOptions)..append(
              '$first<details>\n$rest<summary>Summary</summary>\n$rest\n',
            );
        addTearDown(controller.dispose);
        await _pumpHost(
          tester,
          MarkdownView.streaming(
            key: ValueKey<String>(entry.key),
            controller: controller,
            theme: const MarkdownThemeData.light(),
            padding: EdgeInsets.zero,
          ),
          width: 300.0,
        );
        final FocusNode focus = Focus.of(tester.element(find.text('Summary')));
        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue, reason: entry.key);

        controller.append('${rest}Body');
        await tester.pump();
        expect(_drawnTexts(tester), contains('Body'), reason: entry.key);
        expect(focus.hasPrimaryFocus, isTrue, reason: entry.key);
      }
    },
  );

  // Mutation: return the start offset id of every block in
  // `_streamedSiblingIds`, so two blocks of one column get one key.
  testWidgets(
    'streamed HTML blocks that start at one offset inside a container get '
    'keys of their own',
    (WidgetTester tester) async {
      for (final String source in _sharedOffsetSources) {
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: _htmlOptions)..append(source);
        addTearDown(controller.dispose);
        expect(_mostAtOneOffset(controller.document.blocks), 2, reason: source);

        await _pumpHost(
          tester,
          MarkdownView.streaming(
            key: ValueKey<String>(source),
            controller: controller,
            theme: const MarkdownThemeData.light(),
          ),
          width: 300.0,
        );
      }
    },
  );

  // Mutation: let `_SettledNesting.leads` hold for every list that is long
  // enough, whatever block ends the part the fold covers.
  test('the nesting facts a stream carries over are those of a fresh walk', () {
    final math.Random random = math.Random(7);
    int deep = 0;
    for (int run = 0; run < 400; run++) {
      final StreamingMarkdownController carried = StreamingMarkdownController(
        options: _htmlOptions,
      );
      final StreamingMarkdownController fresh = StreamingMarkdownController(
        options: _htmlOptions,
      );
      MarkdownDocument previous = carried.document;
      final StringBuffer source = StringBuffer();
      for (int step = 0; step < 24; step++) {
        final String piece =
            _nestingPieces[random.nextInt(_nestingPieces.length)];
        if (step == 12 && run.isOdd) {
          source.clear();
          carried.reset();
          fresh.reset();
        }
        source.write(piece);
        carried.append(piece);
        fresh.append(piece);
        final MarkdownDocument next = carried.document;
        carryNestingFacts(previous, next);
        previous = next;
        final List<bool> expected = _deepContainers(fresh.document.blocks);
        expect(
          _deepContainers(next.blocks),
          expected,
          reason: source.toString(),
        );
        deep += expected.where((bool isDeep) => isDeep).length;
      }
      carried.dispose();
      fresh.dispose();
    }
    expect(deep, greaterThan(1000));
  });

  // Mutation: carry the facts of a footnote section as those of a container
  // whose children grow at its end; for the late definition, drop
  // `_resolution++` from `StreamingMarkdownController._takeTailDefinitions`.
  for (final (String name, String source, String more)
      in <(String, String, String)>[
        (
          'a definition that arrives after the image that reads it',
          '> - ![<blockquote><blockquote>Deep</blockquote></blockquote>][ref]\n'
              '>\n> middle\n>\n> tail',
          '\n>\n> [ref]: /a.png\n>\n> more',
        ),
        (
          'text in a footnote that is cited before others',
          'Cite [^1], [^2], [^3].\n\n[^2]: plain\n\n[^3]: plain\n\n'
              '[^1]: start',
          '\n\n    > > deep',
        ),
      ]) {
    test('$name takes part in the nesting facts of the blocks before it', () {
      final StreamingMarkdownController carried = StreamingMarkdownController(
        options: _htmlOptions,
      )..append(source);
      final StreamingMarkdownController fresh = StreamingMarkdownController(
        options: _htmlOptions,
      )..append(source);
      addTearDown(carried.dispose);
      addTearDown(fresh.dispose);
      final MarkdownDocument before = carried.document;
      final List<bool> shallow = _deepContainers(before.blocks);

      carried.append(more);
      fresh.append(more);
      carryNestingFacts(before, carried.document);
      final List<bool> expected = _deepContainers(fresh.document.blocks);
      expect(shallow, isNot(expected));
      expect(_deepContainers(carried.document.blocks), expected);
    });
  }

  // Mutation: give the new document the resolution of the old one in
  // `replaceDocumentBlocks`.
  test('replaced blocks of a document take no nesting facts over', () {
    final StreamingMarkdownController controller = StreamingMarkdownController()
      ..append('> - abc\n>\n> middle\n>\n> text');
    addTearDown(controller.dispose);
    final MarkdownDocument before = controller.document;
    expect(containerNestsDeeply(before.blocks.single), isFalse);

    final BlockQuoteNode quote = before.blocks.single as BlockQuoteNode;
    final BlockQuoteNode deep =
        const MarkdownEngine().parse('> > > b').blocks.single as BlockQuoteNode;
    final MarkdownDocument after = replaceDocumentBlocks(
      before,
      blocks: <MarkdownBlockNode>[
        BlockQuoteNode(
          blockId: quote.blockId,
          span: quote.span,
          children: <MarkdownBlockNode>[
            deep.children.single,
            ...quote.children.skip(1),
          ],
        ),
      ],
    );
    carryNestingFacts(before, after);
    expect(containerNestsDeeply(after.blocks.single), isTrue);
  });

  // Mutation: walk the blocks of both documents to the end in
  // `carryNestingFacts`, where the footnote section stops the walk.
  for (final (String name, String lead, String quote)
      in <(String, String, String)>[
        ('without footnotes', '', '> '),
        ('after a cited footnote', 'See [^1].\n\n[^1]: Note.\n\n', '> '),
        (
          'in the open footnote',
          'See [^1] and [^2].\n\n[^2]: Other.\n\n[^1]: > x\n',
          '    > ',
        ),
      ]) {
    test('a token under a long container $name reads a few blocks', () {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: _htmlOptions)..append(
            '$lead$quote> lead\n$quote\n${'$quote- item\n' * 200}$quote- tail',
          );
      addTearDown(controller.dispose);
      MarkdownDocument before = controller.document;
      _deepContainers(before.blocks);
      for (int i = 0; i < 4; i++) {
        controller.append(' word');
        carryNestingFacts(before, controller.document);
        before = controller.document;
        final int visits = debugDeepNestingVisitCount;
        for (final MarkdownBlockNode block in before.blocks) {
          containerNestsDeeply(block, fallbackOptions: _htmlOptions);
        }
        expect(debugDeepNestingVisitCount - visits, lessThan(20));
      }
    });
  }

  // Mutation: drop the `documentExtends` check from `carryNestingFacts`.
  test('text that replaces a stream takes no nesting facts over', () {
    final StreamingMarkdownController controller = StreamingMarkdownController()
      ..append('> - abc\n>\n> middle\n>\n> text');
    addTearDown(controller.dispose);
    final MarkdownDocument before = controller.document;
    expect(containerNestsDeeply(before.blocks.single), isFalse);

    // The middle paragraph, the last of the settled children, is the same.
    controller.replaceText('> > > b\n>\n> middle\n>\n> text');
    final MarkdownDocument after = controller.document;
    carryNestingFacts(before, after);
    expect(containerNestsDeeply(after.blocks.single), isTrue);
  });
}
