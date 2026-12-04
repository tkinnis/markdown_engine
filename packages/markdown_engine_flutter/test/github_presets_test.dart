// The GitHub presets and `MarkdownEmojiSet` through the Flutter views.
//
// Each test names the one-line mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

List<String> _texts(WidgetTester tester) => <String>[
  for (final FastMarkdownText t in tester.widgetList<FastMarkdownText>(
    find.byType(FastMarkdownText),
  ))
    t.plainText,
  for (final RichText t in tester.widgetList<RichText>(find.byType(RichText)))
    t.text.toPlainText(),
  for (final MarkdownRichText t in tester.widgetList<MarkdownRichText>(
    find.byType(MarkdownRichText),
  ))
    t.textSpan?.toPlainText() ?? t.data ?? '',
];

const String _source = 'Done :sparkles: and :octocat: here';

void main() {
  // Mutation: omit `MarkdownEmojiSet` from the `show` list of
  // `markdown_engine_flutter.dart`.
  test('the barrel re-exports MarkdownEmojiSet', () {
    const MarkdownOptions options = MarkdownOptions(
      emojiSet: MarkdownEmojiSet.gemoji,
    );
    expect(options.emojiSet, MarkdownEmojiSet.gemoji);
    expect(const MarkdownOptions.github().emojiSet, MarkdownEmojiSet.gemoji);
  });

  for (final bool scrollable in <bool>[true, false]) {
    testWidgets('MarkdownView draws gemoji (scrollable: $scrollable)', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          MarkdownView(
            _source,
            options: const MarkdownOptions.github(),
            scrollable: scrollable,
            selectable: false,
          ),
        ),
      );
      await tester.pump();
      expect(_texts(tester), contains('Done ✨ and :octocat: here'));
    });
  }

  // Mutation: omit `emojiSet` from `MarkdownOptions.==`, so the view keeps its
  // document.
  testWidgets('changing only emojiSet redraws the view', (
    WidgetTester tester,
  ) async {
    Future<void> pump(MarkdownOptions o) async {
      await tester.pumpWidget(
        _app(MarkdownView(':smiley:', options: o, selectable: false)),
      );
      await tester.pump();
    }

    await pump(const MarkdownOptions());
    expect(_texts(tester), contains(':smiley:'));
    await pump(const MarkdownOptions(emojiSet: MarkdownEmojiSet.gemoji));
    expect(_texts(tester), contains('\u{1F603}'));
  });

  testWidgets('MarkdownView.streaming draws gemoji on its canvas', (
    WidgetTester tester,
  ) async {
    final StreamingMarkdownController stream = StreamingMarkdownController(
      options: const MarkdownOptions.github(),
    );
    addTearDown(stream.dispose);
    for (int i = 0; i < _source.length; i += 5) {
      stream.append(
        _source.substring(i, i + 5 > _source.length ? _source.length : i + 5),
      );
    }
    await tester.pumpWidget(
      _app(MarkdownView.streaming(controller: stream, selectable: false)),
    );
    await tester.pump();
    final List<String> drawn = <String>[
      ..._texts(tester),
      for (final Element e
          in find.byType(MarkdownStreamingCanvasLeaf).evaluate())
        for (final run
            in (e.renderObject as RenderMarkdownStreamingCanvas).debugTextRuns)
          run.plainText,
    ];
    expect(drawn, contains('Done \u2728 and :octocat: here'));
  });
}
