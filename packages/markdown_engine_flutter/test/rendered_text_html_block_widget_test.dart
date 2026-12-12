import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show alignLeavesToRenderedText;

List<MarkdownTextLeaf> _contentLeaves(WidgetTester tester) {
  final Set<RenderObject> seen = Set<RenderObject>.identity();
  final List<MarkdownTextLeaf> out = <MarkdownTextLeaf>[];
  for (final RenderObject ro in tester.allRenderObjects) {
    if (!seen.add(ro)) {
      continue;
    }
    if (ro case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
      out.add(leaf);
    }
  }
  return out;
}

List<String> _highlightedSpansWithColor(WidgetTester tester, Color color) {
  final List<String> out = <String>[];
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      if (span.style?.backgroundColor == color && span.text != null) {
        out.add(span.text!);
      }
      span.children?.forEach(visit);
    }
  }

  final Set<RenderObject> seen = Set<RenderObject>.identity();
  for (final RenderObject ro in tester.allRenderObjects) {
    if (!seen.add(ro)) {
      continue;
    }
    if (ro is RenderMarkdownParagraph) {
      visit(ro.paintedText);
    } else if (ro is RenderParagraph) {
      visit(ro.text);
    }
  }
  return out;
}

void main() {
  group('HTML block rendered text alignment and find highlights', () {
    // Mutation: walk `fragment.blocks` while ignoring `fragment.entries` in
    // `rendered_text.dart`, dropping the caption from `renderedTextOf` so the
    // mounted leaves fail `alignLeavesToRenderedText` and `setHighlights`
    // paints nothing.
    testWidgets(
      'aligns HTML table caption leaves under default options and paints find highlights on the caption',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<table><caption>Cap</caption><tr><td>c</td></tr></table>\n',
                controller: controller,
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final MarkdownBlockNode block = controller.document.blocks.single;
        final String renderedText = controller.document
            .renderedTextOf(block)
            .text;
        expect(renderedText, 'Cap\nc');

        final List<MarkdownTextLeaf> leaves = _contentLeaves(tester);
        final List<String> leafTexts = <String>[
          for (final MarkdownTextLeaf leaf in leaves) leaf.leafText,
        ];
        expect(leafTexts, <String>['Cap', 'c']);
        expect(alignLeavesToRenderedText(renderedText, leafTexts), isNotNull);

        final List<MarkdownTextMatch> matches = controller.find('Cap');
        expect(matches, <MarkdownTextMatch>[
          MarkdownTextMatch(blockId: block.blockId, start: 0, end: 3),
        ]);

        controller.setHighlights(matches, current: matches.single);
        await tester.pump();
        expect(tester.takeException(), isNull);

        expect(leaves.first.hasHighlight, isTrue);
        expect(leaves.last.hasHighlight, isFalse);
        expect(
          _highlightedSpansWithColor(tester, theme.currentFindMatchColor),
          <String>['Cap'],
        );
      },
    );

    // Mutation: resolve a hand-built `HtmlBlockNode` under
    // `const MarkdownOptions()` instead of `htmlBlockResolutionOptions` so
    // `<tt>a  b</tt>` collapses to `'a b'` and `controller.find('a  b')` finds
    // no match.
    testWidgets(
      'matches drawn leaf text and controller.find on a hand-built HTML block in MarkdownView.document',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        final HtmlBlockNode block = HtmlBlockNode(
          blockId: 'h',
          literal: '<div><tt>a  b</tt></div>\n',
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          options: const MarkdownOptions.github(),
          blocks: <MarkdownBlockNode>[block],
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: doc,
                controller: controller,
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final String renderedText = doc.renderedTextOf(block).text;
        expect(renderedText, 'a  b');

        final List<MarkdownTextLeaf> leaves = _contentLeaves(tester);
        expect(leaves, hasLength(1));
        expect(leaves.single.leafText, renderedText);

        final List<MarkdownTextMatch> matches = controller.find('a  b');
        expect(matches, const <MarkdownTextMatch>[
          MarkdownTextMatch(blockId: 'h', start: 0, end: 4),
        ]);
      },
    );
  });
}
