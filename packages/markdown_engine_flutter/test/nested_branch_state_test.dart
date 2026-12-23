import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show DetailsBlockNode, ListNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show debugDeepNestingVisitCount;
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
}) async {
  tester.view.physicalSize = const Size(1000.0, 4000.0);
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

      // First freeze: `Plain < 0` freezes and rotates `Deep 1`'s blockId.
      controller.append('\n- Plain 2');
      await tester.pump();
      final String afterFirstFreezeId =
          (controller.document.blocks.single as ListNode).items[1].blockId;
      expect(afterFirstFreezeId, isNot(initialItemId));
      expect(canvas.debugHorizontalScrollRegions.single.scrollOffset, 60.0);
      expect(viewFocus.hasPrimaryFocus, isTrue);

      // Second freeze: `Deep 1` and `Plain 2` freeze into `_openListItems`.
      controller.append('\n- Plain 3\n');
      await tester.pump();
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

  // Mutation: return `list.blockId` from `streamTopListId` or read
  // `renderContext.streamActiveListenable?.value ?? false` instead of
  // `renderContext.streamActiveListenable != null` in `_buildList`, unmounting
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

      final Offset center = tester.getCenter(
        find.byType(MarkdownHorizontalOverflowBox),
      );
      await _panBy(tester, center, -60.0, pointer: 3);
      expect(box.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Plain 2');
      await tester.pump();
      final String afterFirstFreezeId =
          (controller.document.blocks.single as ListNode).items[1].blockId;
      expect(afterFirstFreezeId, isNot(initialItemId));
      expect(_overflowingBoxes(tester).single.debugScrollOffset, 60.0);
      expect(boxFocus.hasPrimaryFocus, isTrue);

      controller.append('\n- Plain 3\n');
      await tester.pump();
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
      final Offset dragCenter = tester.getCenter(
        find.byType(MarkdownHorizontalOverflowBox),
      );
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

      final Offset center = tester.getCenter(
        find.byType(MarkdownHorizontalOverflowBox),
      );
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
  // (`'${streamTopListId(list, isStream: true)}#$index'`) in `listItemBranchId`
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
      final Offset detailsBoxCenter = boxes[1].localToGlobal(
        boxes[1].size.center(Offset.zero),
      );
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
          tester.getCenter(find.byType(MarkdownHorizontalOverflowBox)),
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
          tester.getCenter(find.byType(MarkdownHorizontalOverflowBox)),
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

  // Mutation: gate `_NestingFacts.holdsDetails` on `depth >= 3` (or omit
  // `detailsDisclosures` from `MarkdownBlockRenderContext`), swapping
  // `_DetailsBranch` across the 2-level / 3-level threshold and closing the
  // uncontrolled `<details>` block.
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

  // Mutation: omit `seedUnchangedNestingFacts` or skip `_nestingFactsExpando`
  // child memoization in `_nestingFactsOf` so appending one token to a
  // 200-block shallow quote walks all 200 children instead of matching 20.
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
            StreamingMarkdownController()..append(source);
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
                  theme: const MarkdownThemeData.light(),
                  scrollable: host == 'an edited view that scrolls',
                ),
          width: 300.0,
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
        expect(paragraph20, 2, reason: '$host paragraphs');
        expect(paragraph200, 2, reason: '$host paragraphs');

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
        expect(list20, 4, reason: '$host list items');
        expect(list200, 4, reason: '$host list items');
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
        expect(details20, 2, reason: '$host details');
        expect(details200, 2, reason: '$host details');
      }
    },
  );
}
