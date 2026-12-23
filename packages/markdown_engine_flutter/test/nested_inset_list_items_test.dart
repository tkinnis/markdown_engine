import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';

/// Where a view draws its texts and the boxes of it that scroll sideways.
typedef _Drawn = ({
  Map<String, ({Offset offset, double width})> texts,
  List<({Rect rect, double maxScroll})> boxes,
});

Future<void> _pump(
  WidgetTester tester,
  Widget view, {
  required double width,
  required TextDirection textDirection,
}) async {
  tester.view.physicalSize = const Size(1000.0, 12000.0);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Directionality(
        textDirection: textDirection,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: view),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

Future<_Drawn> _drawnByWidgets(
  WidgetTester tester,
  String source, {
  required double width,
  required bool virtualize,
  TextDirection textDirection = TextDirection.ltr,
}) async {
  await _pump(
    tester,
    MarkdownView(
      source,
      key: UniqueKey(),
      theme: const MarkdownThemeData.light(),
      padding: EdgeInsets.zero,
      renderOptions: MarkdownRenderOptions(
        virtualizeContainerItems: virtualize,
      ),
    ),
    width: width,
    textDirection: textDirection,
  );
  final Map<String, ({Offset offset, double width})> texts =
      <String, ({Offset offset, double width})>{};
  final List<({Rect rect, double maxScroll})> boxes =
      <({Rect rect, double maxScroll})>[];
  for (final RenderObject object
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    if (object is MarkdownTextLeaf) {
      final MarkdownTextLeaf leaf = object as MarkdownTextLeaf;
      if (leaf.isContentLeaf) {
        texts[leaf.leafText] = (
          offset: leaf.leafBox.localToGlobal(Offset.zero),
          width: leaf.leafBox.size.width,
        );
      }
    }
    if (object is RenderHorizontalOverflowBox && object.debugIsOverflowing) {
      boxes.add((
        rect: object.localToGlobal(Offset.zero) & object.size,
        maxScroll: object.debugMaxScrollOffset,
      ));
    }
  }
  return (texts: texts, boxes: boxes);
}

RenderMarkdownStreamingCanvas _canvas(WidgetTester tester) =>
    tester.renderObject<RenderMarkdownStreamingCanvas>(
      find.byType(MarkdownStreamingCanvasLeaf),
    );

_Drawn _drawnByCanvas(RenderMarkdownStreamingCanvas canvas) => (
  texts: <String, ({Offset offset, double width})>{
    for (final (
          :String plainText,
          :Offset offset,
          :double width,
          span: _,
          lineCount: _,
        )
        in canvas.debugTextRuns)
      plainText: (offset: offset, width: width),
  },
  boxes: <({Rect rect, double maxScroll})>[
    for (final region in canvas.debugHorizontalScrollRegions)
      (rect: region.blockRect, maxScroll: region.maxScrollOffset),
  ],
);

Future<RenderMarkdownStreamingCanvas> _pumpCanvas(
  WidgetTester tester,
  StreamingMarkdownController controller, {
  required double width,
  TextDirection textDirection = TextDirection.ltr,
  MarkdownThemeData theme = const MarkdownThemeData.light(),
}) async {
  await _pump(
    tester,
    MarkdownView.streaming(
      key: ValueKey<StreamingMarkdownController>(controller),
      controller: controller,
      theme: theme,
      padding: EdgeInsets.zero,
    ),
    width: width,
    textDirection: textDirection,
  );
  return _canvas(tester);
}

/// The numbers a canvas draws beside its list items, `null` beside a bullet.
List<String?> _markers(RenderMarkdownStreamingCanvas canvas) => <String?>[
  for (final item in canvas.debugListItemBaselines) item.markerText,
];

void _expectSameDrawing(_Drawn actual, _Drawn expected, String reason) {
  expect(actual.texts.keys, expected.texts.keys, reason: reason);
  for (final String text in expected.texts.keys) {
    final String where = '$reason, "$text"';
    expect(
      actual.texts[text]!.width,
      moreOrLessEquals(expected.texts[text]!.width, epsilon: 0.01),
      reason: '$where width',
    );
    expect(
      actual.texts[text]!.offset,
      offsetMoreOrLessEquals(expected.texts[text]!.offset, epsilon: 0.01),
      reason: '$where offset',
    );
  }
  expect(actual.boxes.length, expected.boxes.length, reason: '$reason boxes');
  for (int i = 0; i < expected.boxes.length; i++) {
    expect(
      actual.boxes[i].rect,
      rectMoreOrLessEquals(expected.boxes[i].rect, epsilon: 0.01),
      reason: '$reason, box $i',
    );
    expect(
      actual.boxes[i].maxScroll,
      moreOrLessEquals(expected.boxes[i].maxScroll, epsilon: 0.01),
      reason: '$reason, box $i',
    );
  }
}

/// A list whose first two items nest three and ten quotes, followed by
/// shallow items, the first of them wide enough to wrap.
String _mixedList(int length, {required bool ordered}) => <String>[
  for (int i = 1; i <= length; i++)
    '${ordered ? '$i.' : '-'} ${switch (i) {
      1 => '> > > Three quotes leaf',
      2 => '${'> ' * 10}Ten quotes leaf',
      3 => 'Plain item with enough words to wrap in a narrow column',
      _ => 'Plain item $i',
    }}\n',
].join();

void main() {
  testWidgets(
    'a deep item keeps its scroll offset when a deep item is inserted above it',
    (WidgetTester tester) async {
      const String deep = '- > > > > > > Deep text\n';
      Widget view(String source) => MarkdownView(
        source,
        theme: const MarkdownThemeData.light(),
        padding: EdgeInsets.zero,
      );
      await _pump(
        tester,
        view('- > > > > > > First\n$deep'),
        width: 200.0,
        textDirection: TextDirection.ltr,
      );
      Offset place() => tester.allRenderObjects
          .whereType<MarkdownTextLeaf>()
          .firstWhere((MarkdownTextLeaf leaf) => leaf.leafText == 'Deep text')
          .leafBox
          .localToGlobal(Offset.zero);
      final Offset start = place();
      await tester.dragFrom(
        start + const Offset(10.0, 5.0),
        const Offset(-60.0, 0.0),
      );
      await tester.pumpAndSettle();
      final double scrolled = place().dx;
      expect(scrolled, lessThan(start.dx - 20.0));
      await _pump(
        tester,
        view('- > > > > > > First\n- > > > > > > Inserted\n$deep'),
        width: 200.0,
        textDirection: TextDirection.ltr,
      );
      expect(place().dx, scrolled);
    },
  );

  for (final TextDirection direction in TextDirection.values) {
    for (final bool ordered in <bool>[false, true]) {
      testWidgets(
        'each deep item of ${ordered ? 'an ordered' : 'a bullet'} list '
        'scrolls in its own box and leaves the other items at the column\'s '
        'width, in the widget view and the streaming canvas, '
        '${direction.name}',
        (WidgetTester tester) async {
          for (final int length in <int>[4, 20]) {
            final String source = _mixedList(length, ordered: ordered);
            final _Drawn rows = await _drawnByWidgets(
              tester,
              source,
              width: 200.0,
              virtualize: true,
              textDirection: direction,
            );
            expect(rows.boxes, hasLength(2));
            expect(rows.texts['Three quotes leaf']!.width, 192.0);
            expect(rows.texts['Ten quotes leaf']!.width, 192.0);
            expect(
              rows
                  .texts['Plain item with enough words to wrap in a narrow '
                      'column']!
                  .width,
              lessThan(200.0),
            );

            _expectSameDrawing(
              await _drawnByWidgets(
                tester,
                source,
                width: 200.0,
                virtualize: false,
                textDirection: direction,
              ),
              rows,
              'the whole list in one row, $length items',
            );

            final StreamingMarkdownController controller =
                StreamingMarkdownController();
            addTearDown(controller.dispose);
            controller
              ..append(source)
              ..finish();
            _expectSameDrawing(
              _drawnByCanvas(
                await _pumpCanvas(
                  tester,
                  controller,
                  width: 200.0,
                  textDirection: direction,
                ),
              ),
              rows,
              'the streaming canvas, $length items',
            );
            expect(_markers(_canvas(tester)), <String?>[
              for (int i = 1; i <= length; i++) ordered ? '$i.' : null,
            ]);
          }
        },
      );
    }
  }

  testWidgets(
    'a list streamed item by item is drawn as the same list laid out at once '
    'as its items turn deep and stay shallow',
    (WidgetTester tester) async {
      final StreamingMarkdownController streamed =
          StreamingMarkdownController();
      addTearDown(streamed.dispose);
      const List<String> chunks = <String>[
        '- First\n',
        '\n  > quoted\n',
        '  > - inner\n',
        '  >   > deepest text\n',
        '- Second\n',
        '- > > > Third quoted',
        ' and more words\n',
        '- Fourth\n',
      ];
      final List<_Drawn> grown = <_Drawn>[];
      for (final String chunk in chunks) {
        streamed.append(chunk);
        grown.add(
          _drawnByCanvas(await _pumpCanvas(tester, streamed, width: 200.0)),
        );
      }
      for (int i = 0; i < chunks.length; i++) {
        final StreamingMarkdownController whole = StreamingMarkdownController()
          ..append(chunks.sublist(0, i + 1).join());
        addTearDown(whole.dispose);
        _expectSameDrawing(
          grown[i],
          _drawnByCanvas(await _pumpCanvas(tester, whole, width: 200.0)),
          'after chunk $i',
        );
      }
    },
  );

  testWidgets(
    'an item that turns shallow lays its lists out from themselves in a theme '
    'whose markers take no width',
    (WidgetTester tester) async {
      const MarkdownThemeData light = MarkdownThemeData.light();
      final MarkdownThemeData theme = light.copyWith(
        listMetrics: light.listMetrics.copyWith(
          unorderedMarkerWidth: 0.0,
          markerGap: 0.0,
        ),
      );
      const List<String> chunks = <String>['- - First\n  - +', 'Second\n'];
      final StreamingMarkdownController streamed =
          StreamingMarkdownController();
      addTearDown(streamed.dispose);
      late _Drawn grown;
      for (final String chunk in chunks) {
        streamed.append(chunk);
        grown = _drawnByCanvas(
          await _pumpCanvas(tester, streamed, width: 300.0, theme: theme),
        );
      }
      final StreamingMarkdownController whole = StreamingMarkdownController()
        ..append(chunks.join());
      addTearDown(whole.dispose);
      _expectSameDrawing(
        grown,
        _drawnByCanvas(
          await _pumpCanvas(tester, whole, width: 300.0, theme: theme),
        ),
        'streamed',
      );
      expect(grown.texts.keys, <String>['First', '+Second']);
    },
  );

  for (final String host in <String>[
    'the streaming canvas',
    'a streamed widget view',
    'an edited view',
    'an edited view that scrolls',
  ]) {
    testWidgets(
      'a token added to the end of a long shallow list in $host reads the '
      'nesting of the item it lands in and of no other item',
      (WidgetTester tester) async {
        // The blocks the nesting checks read for one token, once the list is
        // mounted.
        Future<int> visitsForOneToken(String item, int length) async {
          final bool streams =
              host == 'the streaming canvas' ||
              host == 'a streamed widget view';
          // A link keeps a list off the canvas.
          String source =
              '${item * length}- '
              '${host == 'the streaming canvas' ? '' : '[link](/url) '}tail';
          final StreamingMarkdownController controller =
              StreamingMarkdownController()..append(source);
          addTearDown(controller.dispose);
          final Key key = UniqueKey();
          Future<void> pump() => _pump(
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
            textDirection: TextDirection.ltr,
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
          );
          return debugDeepNestingVisitCount;
        }

        for (final String item in <String>[
          '- Item\n',
          '- Item\n  - Inner\n',
          '- > Quoted\n',
        ]) {
          final int visits = await visitsForOneToken(item, 20);
          expect(visits, lessThan(12), reason: item);
          expect(await visitsForOneToken(item, 100), visits, reason: item);
        }
      },
    );
  }
}
