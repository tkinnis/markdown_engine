import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';

/// `MarkdownView.streaming` caches how many settled blocks it has checked
/// as drawable on the streaming canvas. The controller publishes every
/// discard of settled blocks first with a settled prefix of 0, and the view
/// resets that check on a prefix of 0 or a shrink before any shortcut for
/// empty or one-block documents, so a document whose settled blocks were
/// discarded never keeps the canvas for a block the canvas does not draw.

/// What a view shows: its canvas leaves, its settled slivers, and the text
/// of every text widget, which the canvas does not create.
typedef _Shown = ({int leaves, int slivers, List<String> texts});

Future<_Shown> _show(
  WidgetTester tester,
  StreamingMarkdownController stream,
  Future<void> Function() drive,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 600.0,
          height: 600.0,
          child: MarkdownView.streaming(controller: stream),
        ),
      ),
    ),
  );
  await drive();
  final List<String> texts = <String>[
    for (final Widget w
        in find
            .byWidgetPredicate(
              (Widget w) => w is Text || w is MarkdownParagraphLeaf,
            )
            .evaluate()
            .map((Element e) => e.widget))
      if (w is Text)
        w.data ?? w.textSpan?.toPlainText() ?? ''
      else
        (w as MarkdownParagraphLeaf).plainText,
  ].where((String t) => t.trim().isNotEmpty).toList()..sort();
  return (
    leaves: find.byType(MarkdownStreamingCanvasLeaf).evaluate().length,
    slivers: find.byType(SliverMarkdownDocument).evaluate().length,
    texts: texts,
  );
}

/// Drives a streamed view through [calls], one pump after each, then shows
/// a reference view whose controller received the final buffer in one
/// append, expects both to show the same, and returns what the streamed
/// view shows.
Future<_Shown> _expectMatchesReference(
  WidgetTester tester,
  List<void Function(StreamingMarkdownController)> calls,
) async {
  final StreamingMarkdownController streamed = StreamingMarkdownController();
  addTearDown(streamed.dispose);
  final _Shown got = await _show(tester, streamed, () async {
    for (final void Function(StreamingMarkdownController) call in calls) {
      call(streamed);
      await tester.pump();
    }
  });
  final String buffer = streamed.buffer;
  final StreamingMarkdownController reference = StreamingMarkdownController();
  addTearDown(reference.dispose);
  final _Shown want = await _show(tester, reference, () async {
    reference.append(buffer);
    await tester.pump();
  });
  expect(got.leaves, want.leaves, reason: 'canvas leaves');
  expect(got.slivers, want.slivers, reason: 'settled slivers');
  expect(got.texts, want.texts, reason: 'text outside the canvas');
  expect(tester.takeException(), isNull);
  return got;
}

void main() {
  testWidgets(
    'the view resets its settled canvas check when a frontmatter restart '
    'grows the settled prefix',
    (WidgetTester tester) async {
      await _expectMatchesReference(
        tester,
        <void Function(StreamingMarkdownController)>[
          (StreamingMarkdownController c) =>
              c.append('+++\ntitle = "x"\n\nmore\n\n'),
          (StreamingMarkdownController c) =>
              c.append('+++\n\nbody\n\nnext\n\nlast\n'),
        ],
      );
      expect(find.text('TOML'), findsOneWidget);
    },
  );

  testWidgets(
    'the view reaches the canvas after a discard makes an unsupported first '
    'block supported',
    (WidgetTester tester) async {
      await _expectMatchesReference(
        tester,
        <void Function(StreamingMarkdownController)>[
          (StreamingMarkdownController c) => c.append('[l](u)\n\nx\n'),
          (StreamingMarkdownController c) => c.replaceText('a\n\nb\n\nc\n'),
        ],
      );
      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
    },
  );

  testWidgets(
    'the view resets its settled canvas check when a frontmatter restart '
    'leaves one block',
    (WidgetTester tester) async {
      await _expectMatchesReference(
        tester,
        <void Function(StreamingMarkdownController)>[
          (StreamingMarkdownController c) =>
              c.append('+++\ntitle = "x"\n\nk = 1\n'),
          (StreamingMarkdownController c) => c.append('+++\n'),
          (StreamingMarkdownController c) => c.append('\nbody\n\nnext\n'),
        ],
      );
      expect(find.text('TOML'), findsOneWidget);
    },
  );

  testWidgets('the view resets its settled canvas check when a non-retained '
      'replaceText leaves one block', (WidgetTester tester) async {
    await _expectMatchesReference(
      tester,
      <void Function(StreamingMarkdownController)>[
        (StreamingMarkdownController c) => c.append('# h\n\npara\n'),
        (StreamingMarkdownController c) => c.replaceText('---\nk: v\n---\n'),
        (StreamingMarkdownController c) => c.append('\nbody\n\nz\n'),
      ],
    );
    expect(find.text('YAML'), findsOneWidget);
  });

  testWidgets('the view rechecks a block that an append after finish regrows '
      'unsupported', (WidgetTester tester) async {
    final _Shown shown = await _expectMatchesReference(
      tester,
      <void Function(StreamingMarkdownController)>[
        (StreamingMarkdownController c) => c.append('p\n\nx'),
        (StreamingMarkdownController c) => c.finish(),
        (StreamingMarkdownController c) => c.append(' [l](u)\n\nz\n\nw\n'),
      ],
    );
    expect(shown.texts, contains('x l'));
  });

  testWidgets(
    'the view rechecks a block that a retained replaceText after finish '
    'regrows unsupported',
    (WidgetTester tester) async {
      final _Shown shown = await _expectMatchesReference(
        tester,
        <void Function(StreamingMarkdownController)>[
          (StreamingMarkdownController c) => c.append('p\n\nx'),
          (StreamingMarkdownController c) => c.finish(),
          (StreamingMarkdownController c) =>
              c.replaceText('p\n\nx [l](u)\n\nz\n\nw\n'),
        ],
      );
      expect(shown.texts, contains('x l'));
    },
  );

  testWidgets(
    'the view rechecks a trailing list that a retained replaceText regrows '
    'unsupported',
    (WidgetTester tester) async {
      final _Shown shown = await _expectMatchesReference(
        tester,
        <void Function(StreamingMarkdownController)>[
          (StreamingMarkdownController c) => c.append('- a\n\nx\n'),
          (StreamingMarkdownController c) =>
              c.replaceText('- a\n\n  [l](u)\n\nz\n\nw\n'),
        ],
      );
      expect(shown.texts, contains('l'));
    },
  );
}
