import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/design_values.dart';

// A `<details>` summary draws its text at GitHub's normal weight, so
// formatting inside it, such as `<b>`, shows against it.

/// A `<details>` whose summary holds a plain run and a `<b>` run.
const String _summaryMarkdown =
    '<details><summary>Sum <b>bold</b></summary>body</details>';

const String _summaryAndTableMarkdown =
    '$_summaryMarkdown\n'
    '\n'
    '| Head |\n'
    '| ---- |\n'
    '| Cell |\n';

/// The weight [text] is drawn at: its run's own style merged over every
/// enclosing span and over the ambient style its [Text] widget inherits.
FontWeight? _resolvedWeight(WidgetTester tester, String text) {
  final List<FontWeight?> found = <FontWeight?>[];
  for (final Element element in find.byWidgetPredicate((Widget w) {
    return w is Text && w.textSpan != null;
  }).evaluate()) {
    final Text widget = element.widget as Text;
    final TextStyle? own = widget.style;
    final TextStyle root = own == null || own.inherit
        ? DefaultTextStyle.of(element).style.merge(own)
        : own;
    void walk(InlineSpan node, TextStyle inherited) {
      if (node is! TextSpan) {
        return;
      }
      final TextStyle merged = inherited.merge(node.style);
      if (node.text != null && node.text!.trim() == text) {
        found.add(merged.fontWeight);
      }
      for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
        walk(child, merged);
      }
    }

    walk(widget.textSpan!, root);
  }
  expect(found, hasLength(1), reason: 'one drawn run "$text"');
  return found.single;
}

Future<void> _pump(
  WidgetTester tester,
  String markdown, {
  TextStyle? ambient,
}) async {
  final Widget view = MarkdownView(
    markdown,
    options: const MarkdownOptions(),
    theme: const MarkdownThemeData.light(),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ambient == null
            ? view
            : DefaultTextStyle(style: ambient, child: view),
      ),
    ),
  );
  await tester.pump();
}

/// The declarations of the `toCss` rule opened by the line `[selector] {`.
List<String> _cssRuleBody(String css, String selector) {
  final List<String> lines = css.split('\n');
  final int open = lines.indexOf('$selector {');
  expect(open, isNot(-1), reason: 'toCss writes a "$selector" rule');
  return <String>[
    for (int j = open + 1; j < lines.length && lines[j] != '}'; j++)
      lines[j].trim(),
  ];
}

void main() {
  group('details summary weight', () {
    testWidgets('the summary text is normal weight and its <b> is bold', (
      WidgetTester tester,
    ) async {
      await _pump(tester, _summaryMarkdown);

      expect(_resolvedWeight(tester, 'Sum'), FontWeight.w400);
      expect(_resolvedWeight(tester, 'bold'), FontWeight.w700);
    });

    testWidgets(
      'an ambient weight changes neither the summary nor a table body cell',
      (WidgetTester tester) async {
        await _pump(
          tester,
          _summaryAndTableMarkdown,
          ambient: const TextStyle(fontWeight: FontWeight.w500),
        );

        expect(_resolvedWeight(tester, 'Sum'), FontWeight.w400);
        expect(_resolvedWeight(tester, 'Cell'), FontWeight.w400);
      },
    );

    test('toCss draws the summary at the weight the view reads', () {
      for (final MarkdownThemeData theme in <MarkdownThemeData>[
        const MarkdownThemeData.light(),
        const MarkdownThemeData.dark(),
      ]) {
        expect(
          _cssRuleBody(theme.toCss(), 'summary'),
          contains('font-weight: ${bodyRunFontWeight.value};'),
          reason: 'the summary rule reads the constant the view draws at',
        );
      }
    });
  });
}
