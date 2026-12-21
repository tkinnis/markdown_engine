// Tab and Shift+Tab through the default scrolling view reach the stops of
// rows the view has not built yet, in order, jumping straight to the row
// that holds the next one, and move past the view in the same frame,
// without scrolling it, when the document holds no further stop.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

/// A document with a link at its start, one far below it and a long tail of
/// text after that, each gap many viewports high.
final String _source = <String>[
  '[First link](#first)',
  for (int i = 0; i < 80; i++) 'Paragraph $i of the gap.',
  '[Second link](#second)',
  for (int i = 0; i < 80; i++) 'Paragraph $i of the tail.',
].join('\n\n');

/// A document whose one link lies many viewports below its start.
final String _late = <String>[
  for (int i = 0; i < 80; i++) 'Paragraph $i before the link.',
  '[Late link](#late)',
  for (int i = 0; i < 20; i++) 'Paragraph $i after the link.',
].join('\n\n');

/// A document of [count] paragraphs of plain text.
List<String> _plain(int count, String name) => <String>[
  for (int i = 0; i < count; i++) 'Paragraph $i of the $name.',
];

/// Many viewports of text and no link.
final String _linkFree = _plain(3000, 'text').join('\n\n');

/// A link at the start and a long tail of text after it.
final String _longTail = <String>[
  '[Only link](#only)',
  ..._plain(3000, 'tail'),
].join('\n\n');

/// A long run of text and a link at its end.
final String _longHead = <String>[
  ..._plain(3000, 'head'),
  '[Last link](#last)',
].join('\n\n');

/// Two links with a long run of text between them.
final String _longGap = <String>[
  '[Near link](#near)',
  ..._plain(3000, 'gap'),
  '[Far link](#far)',
  ..._plain(5, 'end'),
].join('\n\n');

/// A link at the start and a long tail of [rows] after it.
String _tailOf(List<String> rows) =>
    <String>['[Only link](#only)', ...rows].join('\n\n');

/// A link and many viewports of local images, none inside a link.
final String _imageTail = _tailOf(<String>[
  for (int i = 0; i < 3000; i++) 'Picture $i: ![Picture $i](picture$i.png)',
]);

/// A link and many viewports of inline math.
final String _mathTail = _tailOf(<String>[
  for (int i = 0; i < 3000; i++)
    r'Paragraph with $x^{2}$ math, number '
        '$i.',
]);

/// A link and many viewports of inline formatting HTML.
final String _htmlTail = _tailOf(<String>[
  for (int i = 0; i < 3000; i++)
    'Paragraph $i with <b>bold</b>, <sub>low</sub> and <kbd>K</kbd>.',
]);

/// A link and a run of small tables that fit the view and hold no link.
final String _tableTail = _tailOf(<String>[
  for (int i = 0; i < 300; i++) '| Name | Value |\n|---|---|\n| Row | $i |',
]);

/// A link, a long gap of text and a quote nested so deep that its content
/// scrolls sideways in the view.
final String _deepQuote = <String>[
  '[Only link](#only)',
  ..._plain(80, 'gap'),
  '${'> ' * 14}Deeply quoted text that has to scroll sideways.',
  ..._plain(5, 'end'),
].join('\n\n');

Future<ScrollController> _pump(
  WidgetTester tester, {
  String? source,
  bool selectable = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(400, 600);
  addTearDown(tester.view.reset);
  final ScrollController scroll = ScrollController();
  addTearDown(scroll.dispose);
  final FocusNode after = FocusNode(debugLabel: 'after the view');
  addTearDown(after.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: <Widget>[
            SizedBox(
              height: 300,
              child: MarkdownView(
                source ?? _source,
                selectable: selectable,
                scrollController: scroll,
                delegates: MarkdownBuilderDelegates(
                  onTapLink: (String _, String? _) {},
                ),
              ),
            ),
            TextButton(
              focusNode: after,
              onPressed: () {},
              child: const Text('After'),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return scroll;
}

String? _focused() => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _press(WidgetTester tester, {bool shift = false}) async {
  if (shift) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
  }
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  if (shift) {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
  }
  await tester.pumpAndSettle();
}

/// Presses Tab (Shift+Tab with [shift]) and pumps one frame at a time, at
/// most [frames], until the focus is named [label]; returns the frames
/// pumped, and every scroll offset seen on the way in [offsets].
Future<int> _pressWithin(
  WidgetTester tester, {
  required String label,
  required int frames,
  required ScrollController scroll,
  List<double>? offsets,
  bool shift = false,
}) async {
  if (shift) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
  }
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  if (shift) {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
  }
  int pumped = 0;
  while (true) {
    offsets?.add(scroll.offset);
    if ((_focused() ?? '').startsWith(label) || pumped == frames) {
      return pumped;
    }
    await tester.pump();
    pumped++;
  }
}

/// Whether the link named [text] is built and inside the view's viewport.
bool _shown(WidgetTester tester, String text) {
  final Finder link = find.textContaining(text, findRichText: true);
  if (link.evaluate().isEmpty) {
    return false;
  }
  final Rect view = tester.getRect(find.byType(MarkdownView));
  final Rect rect = tester.getRect(link.first);
  return rect.top >= view.top && rect.bottom <= view.bottom;
}

void main() {
  // Mutation: traverse as the policy does from every stop (Tab leaves the
  // view at the last built stop).
  testWidgets('Tab reaches a stop in a row not built yet and then moves past '
      'the view; Shift+Tab comes back through both', (
    WidgetTester tester,
  ) async {
    final ScrollController scroll = await _pump(tester);
    expect(
      find.textContaining('Second link', findRichText: true),
      findsNothing,
    );

    await _press(tester);
    expect(_focused(), startsWith('link:#first'));

    await _press(tester);
    expect(_focused(), startsWith('link:#second'));
    expect(_shown(tester, 'Second link'), isTrue);

    // No stop below the second link: the view scrolls back to it and the
    // focus moves on past the view.
    final double atSecond = scroll.offset;
    await _press(tester);
    expect(_focused(), 'after the view');
    expect(scroll.offset, atSecond);

    await _press(tester, shift: true);
    expect(_focused(), startsWith('link:#second'));

    await _press(tester, shift: true);
    expect(_focused(), startsWith('link:#first'));
    expect(_shown(tester, 'First link'), isTrue);
  });

  // Mutation: take every row as one that may hold a stop (the focus stays in
  // the view while it scrolls through the tail).
  testWidgets('Tab from the last stop before a long tail leaves the view in '
      'the same frame without scrolling it', (WidgetTester tester) async {
    final ScrollController scroll = await _pump(tester, source: _longTail);
    await _press(tester);
    expect(_focused(), startsWith('link:#only'));
    final List<double> offsets = <double>[];
    final int frames = await _pressWithin(
      tester,
      label: 'after the view',
      frames: 3,
      scroll: scroll,
      offsets: offsets,
    );
    expect(_focused(), 'after the view');
    expect(frames, lessThanOrEqualTo(1));
    expect(offsets, everyElement(0.0));
  });

  // Mutation: take every row as one that may hold a stop (Tab from the
  // selection area scrolls through a document with no link).
  testWidgets('Tab from the selection area of a long document with no link '
      'leaves the view in the same frame without scrolling it', (
    WidgetTester tester,
  ) async {
    final ScrollController scroll = await _pump(
      tester,
      source: _linkFree,
      selectable: true,
    );
    await _press(tester);
    expect(_focused(), 'SelectableRegion');
    final List<double> offsets = <double>[];
    final int frames = await _pressWithin(
      tester,
      label: 'after the view',
      frames: 3,
      scroll: scroll,
      offsets: offsets,
    );
    expect(_focused(), 'after the view');
    expect(frames, lessThanOrEqualTo(1));
    expect(offsets, everyElement(0.0));
  });

  // Mutation: take every row as one that may hold a stop (Shift+Tab from the
  // only stop scrolls up through the document).
  testWidgets('Shift+Tab from the first stop after a long run of text leaves '
      'it in the same frame without scrolling the view', (
    WidgetTester tester,
  ) async {
    final ScrollController scroll = await _pump(tester, source: _longHead);
    // The extent grows as the rows are measured: jump until the end stays.
    for (
      int i = 0;
      i < 100 && scroll.offset < scroll.position.maxScrollExtent;
      i++
    ) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(_shown(tester, 'Last link'), isTrue);
    await _press(tester, shift: true);
    expect(_focused(), 'after the view');
    await _press(tester, shift: true);
    expect(_focused(), startsWith('link:#last'));
    final double end = scroll.offset;
    final List<double> offsets = <double>[];
    final int frames = await _pressWithin(
      tester,
      label: 'after the view',
      frames: 3,
      scroll: scroll,
      offsets: offsets,
      shift: true,
    );
    expect(_focused(), 'after the view');
    expect(frames, lessThanOrEqualTo(1));
    expect(offsets, everyElement(end));
  });

  // Mutation: take every row as one that may hold a stop (the far link takes
  // a frame for every viewport between).
  testWidgets('Tab jumps straight to a stop thousands of rows on and '
      'Shift+Tab straight back', (WidgetTester tester) async {
    final ScrollController scroll = await _pump(tester, source: _longGap);
    await _press(tester);
    expect(_focused(), startsWith('link:#near'));
    final int there = await _pressWithin(
      tester,
      label: 'link:#far',
      frames: 12,
      scroll: scroll,
    );
    expect(_focused(), startsWith('link:#far'));
    expect(there, lessThanOrEqualTo(8));
    await tester.pumpAndSettle();
    expect(_shown(tester, 'Far link'), isTrue);

    final int back = await _pressWithin(
      tester,
      label: 'link:#near',
      frames: 12,
      scroll: scroll,
      shift: true,
    );
    expect(_focused(), startsWith('link:#near'));
    expect(back, lessThanOrEqualTo(8));
    await tester.pumpAndSettle();
    expect(_shown(tester, 'Near link'), isTrue);
  });

  // Mutation: search only from a stop of the view (Tab from the selection
  // area leaves the view).
  testWidgets('Tab from the selection area that holds the view reaches a '
      'stop in a row not built yet', (WidgetTester tester) async {
    await _pump(tester, source: _late, selectable: true);
    await _press(tester);
    expect(_focused(), 'SelectableRegion');
    await _press(tester);
    expect(_focused(), startsWith('link:#late'));
    expect(_shown(tester, 'Late link'), isTrue);
  });

  // Mutation: answer that an image outside a link may hold a stop (Tab
  // builds every viewport of the tail).
  testWidgets('Tab from the last stop before a long tail of images outside '
      'links leaves the view in the same frame without scrolling it', (
    WidgetTester tester,
  ) async {
    await _expectLeavesAtOnce(tester, _imageTail);
  });

  // Mutation: answer that inline math may hold a stop (Tab builds every
  // viewport of the tail).
  testWidgets('Tab from the last stop before a long tail of inline math '
      'leaves the view in the same frame without scrolling it', (
    WidgetTester tester,
  ) async {
    await _expectLeavesAtOnce(tester, _mathTail);
  });

  // Mutation: answer that inline HTML may hold a stop (Tab builds every
  // viewport of the tail).
  testWidgets('Tab from the last stop before a long tail of formatting HTML '
      'leaves the view in the same frame without scrolling it', (
    WidgetTester tester,
  ) async {
    await _expectLeavesAtOnce(tester, _htmlTail);
  });

  // Mutation: record no row the search built and found without a stop (the
  // second Tab builds every viewport of the tables again).
  testWidgets('Tab passes rows it has built and found without a stop in the '
      'same frame the next time', (WidgetTester tester) async {
    final ScrollController scroll = await _pump(tester, source: _tableTail);
    await _press(tester);
    expect(_focused(), startsWith('link:#only'));
    // The first pass builds the tables, as only their layout says whether
    // they scroll sideways.
    await _press(tester);
    expect(_focused(), 'after the view');
    expect(scroll.offset, 0.0);
    await _press(tester, shift: true);
    expect(_focused(), startsWith('link:#only'));
    final List<double> offsets = <double>[];
    final int frames = await _pressWithin(
      tester,
      label: 'after the view',
      frames: 3,
      scroll: scroll,
      offsets: offsets,
    );
    expect(_focused(), 'after the view');
    expect(frames, lessThanOrEqualTo(1));
    expect(offsets, everyElement(0.0));
  });

  // Mutation: answer that a quote holding only plain text holds no stop at
  // any depth (Tab leaves the view past the sideways-scrolling quote).
  testWidgets('Tab reaches the sideways scroll of a deeply nested quote in a '
      'row not built yet', (WidgetTester tester) async {
    await _pump(tester, source: _deepQuote);
    await _press(tester);
    expect(_focused(), startsWith('link:#only'));
    await _press(tester);
    expect(_focused(), 'MarkdownHorizontalOverflowBox');
  });
}

/// Pumps [source], focuses its one link and expects the next Tab to leave
/// the view within a frame, the view never scrolling.
Future<void> _expectLeavesAtOnce(WidgetTester tester, String source) async {
  final ScrollController scroll = await _pump(tester, source: source);
  await _press(tester);
  expect(_focused(), startsWith('link:#only'));
  final List<double> offsets = <double>[];
  final int frames = await _pressWithin(
    tester,
    label: 'after the view',
    frames: 3,
    scroll: scroll,
    offsets: offsets,
  );
  expect(_focused(), 'after the view');
  expect(frames, lessThanOrEqualTo(1));
  expect(offsets, everyElement(0.0));
}
