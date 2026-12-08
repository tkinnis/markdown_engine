// What a frame of a reading view paints: each row of a scrolling view is its
// own repaint boundary, so a scroll frame paints only the rows entering the
// viewport and an edit paints only the edited block, while the non-scrolling
// column host keeps its rows in one layer.
//
// Each test names the mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderObject, debugOnProfilePaint;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, RenderMarkdownParagraph;

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

String _paragraphs(int n) =>
    <String>[for (int i = 0; i < n; i++) 'Paragraph $i holds a line of words.']
        .join('\n\n');

/// Runs [frame] with every painted [RenderMarkdownParagraph] recorded.
Future<Set<RenderMarkdownParagraph>> _painted(
  Future<void> Function() frame,
) async {
  final Set<RenderMarkdownParagraph> painted = <RenderMarkdownParagraph>{};
  debugOnProfilePaint = (RenderObject o) {
    if (o is RenderMarkdownParagraph) {
      painted.add(o);
    }
  };
  try {
    await frame();
  } finally {
    debugOnProfilePaint = null;
  }
  return painted;
}

/// Repaint boundaries between [leaf] and its nearest enclosing viewport.
int _boundariesAbove(RenderObject leaf) {
  int count = 0;
  for (RenderObject? o = leaf.parent; o != null; o = o.parent) {
    if (o is RenderAbstractViewport) {
      return count;
    }
    if (o.isRepaintBoundary) {
      count++;
    }
  }
  return count;
}

Iterable<RenderMarkdownParagraph> _leaves(WidgetTester tester) =>
    tester.renderObjectList<RenderMarkdownParagraph>(
      find.byType(MarkdownParagraphLeaf),
    );

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 800, height: 600, child: child)),
);

void main() {
  // Mutation: build reading rows without boundaries (pass
  // `addRepaintBoundaries: false` from `MarkdownView` to its sliver).
  testWidgets('a scroll frame paints only the rows entering the viewport', (
    WidgetTester tester,
  ) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      _app(MarkdownView(_paragraphs(300), scrollController: scroll)),
    );
    for (int i = 1; i <= 3; i++) {
      scroll.jumpTo(5.0 * i);
      await tester.pump();
    }
    final Set<RenderMarkdownParagraph> third = await _painted(() async {
      scroll.jumpTo(20);
      await tester.pump();
    });
    final Set<RenderMarkdownParagraph> fourth = await _painted(() async {
      scroll.jumpTo(25);
      await tester.pump();
    });
    expect(_leaves(tester).length, greaterThan(10));
    expect(fourth.intersection(third), isEmpty);
    for (final RenderMarkdownParagraph leaf in _leaves(tester)) {
      expect(_boundariesAbove(leaf), 1);
    }
  });

  // Mutation: as above; without row boundaries the edit repaints every
  // visible paragraph.
  testWidgets('an edit to one visible block paints only that block', (
    WidgetTester tester,
  ) async {
    final String src = _paragraphs(40);
    final IncrementalParseResult r0 = _parser.parseIncremental(src);
    await tester.pumpWidget(_app(MarkdownView.document(document: r0.document)));
    final int at = src.indexOf('Paragraph 5 ') + 'Paragraph 5'.length;
    final IncrementalParseResult r1 = _parser.parseIncremental(
      '${src.substring(0, at)}x${src.substring(at)}',
      previousResult: r0,
      editStartOffset: at,
      editOldEndOffset: at,
      editNewEndOffset: at + 1,
    );
    final Set<RenderMarkdownParagraph> painted = await _painted(
      () =>
          tester.pumpWidget(_app(MarkdownView.document(document: r1.document))),
    );
    expect(painted.map((RenderMarkdownParagraph p) => p.leafText), <String>[
      'Paragraph 5x holds a line of words.',
    ]);
  });

  // Mutation: make the decoration anchor a boundary whether or not the
  // sliver adds one (`isRepaintBoundary: true` in `_decoratingRowBuilder`).
  testWidgets('a decorated view has one boundary per row, and a decoration '
      'change adds none', (WidgetTester tester) async {
    final ValueNotifier<Set<String>> marked = ValueNotifier<Set<String>>(
      <String>{},
    );
    addTearDown(marked.dispose);
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final MarkdownBlockDecorations decorations = MarkdownBlockDecorations(
      blockIds: marked,
      painter: (Canvas canvas, MarkdownBlockDecorationDetails details) {},
    );
    final MarkdownDocument doc = const MarkdownEngine().parse(_paragraphs(100));
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          scrollController: scroll,
          blockDecorations: decorations,
        ),
      ),
    );
    scroll.jumpTo(300);
    await tester.pump();
    for (final RenderMarkdownParagraph leaf in _leaves(tester)) {
      expect(_boundariesAbove(leaf), 1);
    }
    marked.value = <String>{doc.blocks[12].blockId};
    await tester.pump();
    for (final RenderMarkdownParagraph leaf in _leaves(tester)) {
      expect(_boundariesAbove(leaf), 1);
    }
  });

  // Mutation: give the column host's rows a boundary without a decoration
  // hook (`isRepaintBoundary` on every row it builds).
  testWidgets('the non-scrolling column host keeps its rows in one layer, and '
      'one per row with a decoration hook', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final MarkdownDocument doc = const MarkdownEngine().parse(_paragraphs(200));
    final ValueNotifier<Set<String>> marked = ValueNotifier<Set<String>>(
      <String>{},
    );
    addTearDown(marked.dispose);
    for (final bool hook in <bool>[false, true]) {
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            controller: scroll,
            child: MarkdownView.document(
              document: doc,
              scrollable: false,
              blockDecorations: hook
                  ? MarkdownBlockDecorations(
                      blockIds: marked,
                      painter: (
                        Canvas canvas,
                        MarkdownBlockDecorationDetails d,
                      ) {},
                    )
                  : null,
            ),
          ),
        ),
      );
      for (double y = 0; y < scroll.position.maxScrollExtent; y += 900) {
        scroll.jumpTo(y);
        await tester.pump();
      }
      final Iterable<RenderMarkdownParagraph> leaves = _leaves(tester);
      expect(leaves.length, 200);
      for (final RenderMarkdownParagraph leaf in leaves) {
        expect(_boundariesAbove(leaf), hook ? 1 : 0, reason: 'hook: $hook');
      }
      scroll.jumpTo(0);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
