import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 600.0, height: 600.0, child: child)),
);

const List<String> _chunks = <String>[
  '# Title\n\n',
  'Intro paragraph ',
  'with **bold** text.\n\n',
  '> quoted line\n> - nested one\n> - nested two\n\n',
  '- first item\n',
  '- second item\n',
  '  - child item\n',
  '1. ordered a\n',
  '2. ordered b\n\n',
  '| h1 | h2 |\n|----|----|\n| c1 | c2 |\n\n',
  '```dart\nvoid main() {}\n```\n\n',
  '---\n\n',
  'Closing words.\n',
];

List<RenderMarkdownStreamingCanvas> _canvases(
  WidgetTester tester,
) => <RenderMarkdownStreamingCanvas>[
  for (final Element e in find.byType(MarkdownStreamingCanvasLeaf).evaluate())
    e.renderObject! as RenderMarkdownStreamingCanvas,
];

void main() {
  setUp(debugResetStreamingCanvasCounters);

  group('streaming canvas semantics label', () {
    // Mutation: have describeSemanticsConfiguration read `_getPlainText()`
    // instead of `_getSemanticsLabel()`, which rebuilds the selectable slices
    // on every appended chunk and raises the slice-build counter.
    testWidgets(
      'appending chunks with semantics on builds no selectable slices',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        await tester.pumpWidget(
          _app(MarkdownView.streaming(controller: stream, selectable: false)),
        );
        for (final String chunk in _chunks) {
          stream.append(chunk);
          await tester.pump();
        }
        final List<RenderMarkdownStreamingCanvas> canvases = _canvases(tester);
        expect(canvases, isNotEmpty);
        expect(
          canvases.any(
            (RenderMarkdownStreamingCanvas c) =>
                c.debugSemantics?.getSemanticsData().label.isNotEmpty ?? false,
          ),
          isTrue,
        );
        expect(debugCanvasSliceBuilds, 0);
        handle.dispose();
      },
    );

    // Mutation: make `ListLayout.collectRunTexts` skip nested item children,
    // or join the runs with a space, so the label drifts from the text runs
    // the canvas draws and selects.
    testWidgets(
      'label equals the drawn text runs joined by newlines after every chunk',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        await tester.pumpWidget(
          _app(MarkdownView.streaming(controller: stream, selectable: false)),
        );
        int compared = 0;
        for (final String chunk in _chunks) {
          stream.append(chunk);
          await tester.pump();
          for (final RenderMarkdownStreamingCanvas canvas in _canvases(
            tester,
          )) {
            final String label =
                canvas.debugSemantics?.getSemanticsData().label ?? '';
            final String expected = <String>[
              for (final run in canvas.debugTextRuns) run.plainText,
            ].join('\n');
            expect(label, expected);
            compared++;
          }
        }
        expect(compared, greaterThan(_chunks.length ~/ 2));
        handle.dispose();
      },
    );
  });
}
