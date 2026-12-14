import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart' show RenderObject;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf;

/// The text of each mounted leaf that draws block content.
List<String> _drawnTexts(WidgetTester tester) {
  final Set<RenderObject> seen = Set<RenderObject>.identity();
  final List<String> out = <String>[];
  for (final RenderObject ro in tester.allRenderObjects) {
    if (!seen.add(ro)) {
      continue;
    }
    if (ro case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
      out.add(leaf.leafText);
    }
  }
  return out;
}

void main() {
  // Mutation: reset the character before a quote at the start of every text
  // node, so the quote after `</strong>` opens and the view draws `Ada‘s`.
  testWidgets('a quote after closing strong emphasis draws as its rendered '
      'text reads it', (WidgetTester tester) async {
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownView(
            "**Ada**'s",
            controller: controller,
            theme: const MarkdownThemeData.light(),
            selectable: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final MarkdownDocument doc = controller.document;
    final String rendered = doc.renderedTextOf(doc.blocks.single).text;
    expect(rendered, 'Ada’s');
    expect(_drawnTexts(tester), <String>[rendered]);
  });
}
