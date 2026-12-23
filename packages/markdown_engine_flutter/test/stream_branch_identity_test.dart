import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownHorizontalOverflowBox,
        MarkdownTextLeaf,
        RenderHorizontalOverflowBox;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

const MarkdownOptions _options = MarkdownOptions(resolveHtml: true);

/// A list whose second item holds a closed details block with a deep body.
/// The link has the view draw it with widgets.
String _detailsList(String name) =>
    '- [link](/u)\n'
    '- <details>\n'
    '  <summary>Summary</summary>\n\n'
    '  > > Deep $name\n\n'
    '  </details>';

/// A quote that holds a closed details block with a deep body.
const String _detailsQuote =
    '> [link](/u)\n'
    '>\n'
    '> <details>\n'
    '> <summary>Summary</summary>\n'
    '>\n'
    '> > > Deep one\n'
    '>\n'
    '> </details>';

/// A list long enough that a sliver gives every item a row of its own.
String _longList(String lead) =>
    <String>[for (int i = 0; i < 16; i++) '${i == 0 ? lead : '\n'}- Item $i']
        .join();

StreamingMarkdownController _streamOf(String source) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: _options,
  )..append(source);
  addTearDown(controller.dispose);
  return controller;
}

Future<void> _pumpStream(
  WidgetTester tester,
  StreamingMarkdownController controller, {
  bool scrollable = true,
  MarkdownController? markdownController,
  double width = 200.0,
}) async {
  tester.view.physicalSize = const Size(1000.0, 4000.0);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: MarkdownView.streaming(
              controller: controller,
              markdownController: markdownController,
              scrollable: scrollable,
              theme: const MarkdownThemeData.light(),
              padding: EdgeInsets.zero,
            ),
          ),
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

RenderMarkdownStreamingCanvas _canvas(WidgetTester tester) =>
    tester.renderObject<RenderMarkdownStreamingCanvas>(
      find.byType(MarkdownStreamingCanvasLeaf),
    );

/// What the reader did to a branch: the deep texts the open details show, the
/// scroll offsets, and the node that has the focus.
typedef _BranchState = ({
  List<String> deep,
  List<double> scroll,
  Object? focus,
});

_BranchState _stateOf(WidgetTester tester) => (
  deep: _drawnTexts(tester)
      .where((String text) => text.startsWith('Deep'))
      .toList(),
  scroll: <double>[
    for (final RenderHorizontalOverflowBox box in _overflowingBoxes(tester))
      box.debugScrollOffset,
  ],
  focus: FocusManager.instance.primaryFocus,
);

void _expectState(WidgetTester tester, _BranchState expected, String reason) {
  final _BranchState actual = _stateOf(tester);
  expect(actual.deep, expected.deep, reason: reason);
  expect(actual.scroll, expected.scroll, reason: reason);
  expect(actual.focus, same(expected.focus), reason: reason);
}

Future<void> _panBy(WidgetTester tester, Offset center, double dx) async {
  final TestPointer trackpad = TestPointer(5, PointerDeviceKind.trackpad);
  await tester.sendEventToBinding(trackpad.panZoomStart(center));
  await tester.sendEventToBinding(
    trackpad.panZoomUpdate(center, pan: Offset(dx, 0.0)),
  );
  await tester.sendEventToBinding(trackpad.panZoomEnd());
  await tester.pump();
}

/// Opens the one details block with the keyboard, scrolls its branch and
/// returns the state the reader left.
Future<_BranchState> _openAndScroll(WidgetTester tester) async {
  Focus.of(tester.element(find.text('Summary'))).requestFocus();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
  final RenderHorizontalOverflowBox box = _overflowingBoxes(tester).single;
  await _panBy(tester, box.localToGlobal(box.size.center(Offset.zero)), -40.0);
  final _BranchState state = _stateOf(tester);
  expect(state.deep, hasLength(1));
  expect(state.scroll, <double>[40.0]);
  return state;
}

/// The ways a stream's text changes, by name, from [before] to a text that
/// keeps the blocks of [before] or replaces them with those of [other].
typedef _Change = void Function(
  StreamingMarkdownController controller,
  String before,
  String other,
);

final Map<String, _Change> _changesThatKeep = <String, _Change>{
  'appended text': (StreamingMarkdownController c, String before, _) =>
      c.append('\n\nmore'),
  'a text that extends it': (StreamingMarkdownController c, String before, _) =>
      c.replaceText('$before\n\nmore'),
  'a text with another tail':
      (StreamingMarkdownController c, String before, _) {
        c
          ..append('\n\ntail words')
          ..replaceText('$before\n\ntail edited');
      },
};

final Map<String, _Change> _changesThatReplace = <String, _Change>{
  'another text': (StreamingMarkdownController c, _, String other) =>
      c.replaceText(other),
  'a reset and another text': (StreamingMarkdownController c, _, String other) {
    c
      ..reset()
      ..append(other);
  },
};

void main() {
  // Mutation: compare `blockId`s in `_MarkdownViewState._sameSlot`, which a
  // paragraph and the list it turns into share.
  testWidgets('a paragraph that turns into a list as it streams is drawn as '
      'one', (WidgetTester tester) async {
    final StreamingMarkdownController controller = _streamOf('1');
    final MarkdownController markdown = MarkdownController();
    addTearDown(markdown.dispose);
    await _pumpStream(tester, controller, markdownController: markdown);
    final String blockId = controller.document.blocks.single.blockId;

    controller.append('. [link](/u)');
    await tester.pump();
    expect(controller.document.blocks.single, isA<ListNode>());
    expect(controller.document.blocks.single.blockId, blockId);
    expect(_drawnTexts(tester), contains('link'));
  });

  // Mutation: return a `ValueKey` of the branch identity from `_branchKeyOf`.
  for (final (String name, String source) in <(String, String)>[
    (
      'an item of a list with rows of its own',
      '${_detailsList('one')}'
          '${_longList('\n')}',
    ),
    (
      'a short list after one with rows of its own',
      '${_longList('')}\n\n'
          '# Break\n\n${_detailsList('one')}',
    ),
    (
      'a quote after a list with rows of its own',
      '${_longList('')}\n\n'
          '# Break\n\n$_detailsQuote',
    ),
  ]) {
    testWidgets('a stream that ends keeps the open details, scroll offset and '
        'focus in $name', (WidgetTester tester) async {
      final StreamingMarkdownController controller = _streamOf(source);
      await _pumpStream(tester, controller);
      final _BranchState state = await _openAndScroll(tester);

      controller.finish();
      await tester.pump();
      await tester.pump();
      _expectState(tester, state, 'once finished');
    });
  }

  // Mutation: return `block.blockId` from `streamedBlockId`, which changes
  // when a block settles.
  for (final (String name, String source) in <(String, String)>[
    ('quote', _detailsQuote),
    (
      'details block',
      '<details>\n<summary>Summary</summary>\n\n> > Deep one\n\n</details>',
    ),
    (
      'details block without its end',
      '<details>\n<summary>Summary</summary>\n\n> > Deep one\n',
    ),
  ]) {
    for (final bool scrollable in <bool>[true, false]) {
      testWidgets('a top-level $name keeps its open details, scroll offset and '
          'focus as it settles in a '
          '${scrollable ? 'scrolling' : 'plain'} view', (
        WidgetTester tester,
      ) async {
        final StreamingMarkdownController controller = _streamOf(
          'First [l](/u).\n\n',
        )..append(source);
        await _pumpStream(
          tester,
          controller,
          scrollable: scrollable,
          width: 160.0,
        );
        final String openId = controller.document.blocks[1].blockId;
        final _BranchState state = await _openAndScroll(tester);

        controller.append('\n\nnext [l](/u)\n\nlast [l](/u)');
        await tester.pump();
        expect(controller.document.blocks[1].blockId, isNot(openId));
        _expectState(tester, state, 'after more text');
        controller.finish();
        await tester.pump();
        _expectState(tester, state, 'once finished');
      });
    }
  }

  // Mutation: return `this` from `StreamTextRevisions.afterReplacing`; for
  // the reset, drop the revision from `StreamingMarkdownController.reset`.
  for (final MapEntry<String, _Change> change in _changesThatReplace.entries) {
    testWidgets('a branch in a stream that takes ${change.key} starts afresh', (
      WidgetTester tester,
    ) async {
      final String before = _detailsList('one');
      final StreamingMarkdownController controller = _streamOf(before);
      await _pumpStream(tester, controller);
      await _openAndScroll(tester);

      change.value(controller, before, _detailsList('two'));
      await tester.pump();
      await tester.pump();
      expect(_drawnTexts(tester), contains('Summary'));
      expect(_stateOf(tester).deep, isEmpty);

      await tester.tap(find.text('Summary'));
      await tester.pumpAndSettle();
      expect(_stateOf(tester).deep, <String>['Deep two']);
      expect(_stateOf(tester).scroll, <double>[0.0]);
    });
  }

  // Mutation: give out a new revision for every replaced text in
  // `StreamTextRevisions.afterReplacing`.
  for (final MapEntry<String, _Change> change in _changesThatKeep.entries) {
    testWidgets('a branch in a stream that takes ${change.key} keeps its open '
        'details, scroll offset and focus', (WidgetTester tester) async {
      final String before = _detailsList('one');
      final StreamingMarkdownController controller = _streamOf(before);
      await _pumpStream(tester, controller);
      final _BranchState state = await _openAndScroll(tester);

      change.value(controller, before, '');
      await tester.pump();
      await tester.pump();
      _expectState(tester, state, change.key);
    });
  }

  // Mutation: leave the stream out of `stylesInvalid` in the canvas layout.
  for (final (bool keeps, Map<String, _Change> changes)
      in <(bool, Map<String, _Change>)>[
        (true, _changesThatKeep),
        (false, _changesThatReplace),
      ]) {
    for (final MapEntry<String, _Change> change in changes.entries) {
      testWidgets('a region of the streaming canvas '
          '${keeps ? 'keeps' : 'gives up'} its scroll offset when the stream '
          'takes ${change.key}', (WidgetTester tester) async {
        const String before = '- Plain\n- > > > > > > Deep 1';
        final StreamingMarkdownController controller = _streamOf(before);
        await _pumpStream(tester, controller);
        double offset() =>
            _canvas(tester).debugHorizontalScrollRegions.single.scrollOffset;

        final RenderMarkdownStreamingCanvas canvas = _canvas(tester);
        await _panBy(
          tester,
          canvas.localToGlobal(
            canvas.debugHorizontalScrollRegions.single.blockRect.center,
          ),
          -60.0,
        );
        expect(offset(), 60.0);

        change.value(controller, before, '- Other\n- > > > > > > Deep 2');
        await tester.pump();
        await tester.pump();
        expect(offset(), keeps ? 60.0 : 0.0);
      });
    }
  }

  // Mutation: leave the scroll offsets alone in `_ensureLayoutSynced` where the
  // payload is of another stream.
  testWidgets('a region of the streaming canvas starts afresh when the view '
      'takes another stream', (WidgetTester tester) async {
    await _pumpStream(tester, _streamOf('- Plain\n- > > > > > > Deep 1'));
    double offset() =>
        _canvas(tester).debugHorizontalScrollRegions.single.scrollOffset;
    final RenderMarkdownStreamingCanvas canvas = _canvas(tester);
    await _panBy(
      tester,
      canvas.localToGlobal(
        canvas.debugHorizontalScrollRegions.single.blockRect.center,
      ),
      -60.0,
    );
    expect(offset(), 60.0);

    await _pumpStream(tester, _streamOf('- Other\n- > > > > > > Deep 2'));
    await tester.pump();
    expect(offset(), 0.0);
  });

  // Mutation: drop the check for an empty span from `streamedBlockId`.
  for (final bool scrollable in <bool>[true, false]) {
    testWidgets('an empty block that starts where the next block does has a '
        'place of its own (scrollable: $scrollable)', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController controller = _streamOf(
        '<section>\n\nx</section><div></div>\n'
        '<section><details><summary>Summary</summary>y</details></section>',
      );
      final List<MarkdownBlockNode> blocks = controller.document.blocks;
      expect(
        blocks.where(
          (MarkdownBlockNode b) =>
              b.span.startOffset == blocks.last.span.startOffset &&
              b.runtimeType == blocks.last.runtimeType,
        ),
        hasLength(2),
        reason: 'the source puts two blocks of one type at one offset',
      );

      await _pumpStream(tester, controller, scrollable: scrollable);
      expect(tester.takeException(), isNull);
      expect(_drawnTexts(tester), contains('Summary'));
    });
  }

  // Mutation: leave the revision of the item's text out of `listItemBranchId`,
  // where the list itself starts before the replaced text.
  for (final (String name, String first) in <(String, String)>[
    ('drawn with widgets', '[link](/u)'),
    ('on the streaming canvas', 'Plain'),
  ]) {
    testWidgets('an item of a list $name that is replaced gives up its scroll '
        'offset and the item above it keeps its own', (
      WidgetTester tester,
    ) async {
      String source(String last) =>
          '- $first\n- > > > > > > Deep 1\n- > > > > > > $last\n\nmore';
      final StreamingMarkdownController controller = _streamOf(
        source('Deep 2'),
      );
      await _pumpStream(tester, controller);
      final bool onCanvas = first == 'Plain';
      List<double> offsets() => onCanvas
          ? <double>[
              for (final region in _canvas(tester).debugHorizontalScrollRegions)
                region.scrollOffset,
            ]
          : _stateOf(tester).scroll;
      Offset centerOf(int index) {
        if (onCanvas) {
          final RenderMarkdownStreamingCanvas canvas = _canvas(tester);
          return canvas.localToGlobal(
            canvas.debugHorizontalScrollRegions[index].blockRect.center,
          );
        }
        final RenderHorizontalOverflowBox box = _overflowingBoxes(
          tester,
        )[index];
        return box.localToGlobal(box.size.center(Offset.zero));
      }

      await _panBy(tester, centerOf(0), -40.0);
      await _panBy(tester, centerOf(1), -50.0);
      expect(offsets(), <double>[40.0, 50.0]);

      controller.replaceText(source('Other 2'));
      await tester.pump();
      await tester.pump();
      expect(offsets(), <double>[40.0, 0.0]);
    });
  }
}
