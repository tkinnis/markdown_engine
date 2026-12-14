// A `<kbd>` start tag with attributes draws a keycap under
// `MarkdownOptions()`, as `<kbd>` does.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

/// The bordered boxes the view mounts; a keycap is one.
Finder _borderedBoxes() => find.byWidgetPredicate(
  (Widget w) =>
      w is Container &&
      w.decoration is BoxDecoration &&
      (w.decoration! as BoxDecoration).border != null,
);

/// The text each keycap draws, read from the rich run inside its box.
List<String> _keycapTexts(WidgetTester tester) => <String>[
  for (final MarkdownRichText t in tester.widgetList<MarkdownRichText>(
    find.descendant(
      of: _borderedBoxes(),
      matching: find.byType(MarkdownRichText),
    ),
  ))
    t.textSpan?.toPlainText() ?? t.data ?? '',
];

Future<void> _pump(WidgetTester tester, String source) async {
  await tester.pumpWidget(
    _app(
      MarkdownView(source, options: const MarkdownOptions(), selectable: false),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  // Mutation: keep the exact `<kbd>` compare in the scanner's keycap
  // recognition (the attributed forms stay raw tags, which no builder
  // draws, so no keycap box mounts).
  for (final String source in const <String>[
    '<kbd class="k">K</kbd>',
    '<kbd >K</kbd>',
    "<KBD Class='k'>K</KBD>",
  ]) {
    testWidgets('$source draws a keycap as <kbd>K</kbd> does', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '<kbd>K</kbd>');
      expect(_borderedBoxes(), findsOneWidget);
      expect(find.bySemanticsLabel('Key K'), findsOneWidget);
      expect(_keycapTexts(tester), <String>['K']);

      await _pump(tester, source);
      expect(_borderedBoxes(), findsOneWidget);
      expect(find.bySemanticsLabel('Key K'), findsOneWidget);
      expect(_keycapTexts(tester), <String>['K']);
    });
  }

  // The keycap draws its inner spaces and the rendered text keeps them;
  // dropping them, as GitHub draws `xKy` for an inline-block, is the
  // own-context rule of the rendered-text walk and the drawing, not the
  // scanner's.
  testWidgets('x<kbd class="k"> K </kbd>y draws " K " in its keycap', (
    WidgetTester tester,
  ) async {
    const String source = 'x<kbd class="k"> K </kbd>y';
    await _pump(tester, source);
    expect(_borderedBoxes(), findsOneWidget);
    expect(_keycapTexts(tester), <String>[' K ']);
    final MarkdownDocument doc = const MarkdownEngine().parse(source);
    expect(doc.renderedTextOf(doc.blocks.single).text, 'x K y');
  });

  // Mutation: drop the self-closing check (`<kbd/>` opens a keycap that
  // holds `K`).
  testWidgets('<kbd/>K</kbd> draws no keycap', (WidgetTester tester) async {
    await _pump(tester, '<kbd/>K</kbd>');
    expect(_borderedBoxes(), findsNothing);
  });
}
