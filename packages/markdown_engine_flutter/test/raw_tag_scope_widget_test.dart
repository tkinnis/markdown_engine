import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, RenderMarkdownParagraph;

const MarkdownThemeData _theme = MarkdownThemeData.light();

/// Pumps [source] as a view under [options] and answers its controller.
Future<MarkdownController> _pump(
  WidgetTester tester,
  String source,
  MarkdownOptions options,
) async {
  final MarkdownController controller = MarkdownController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView(
          source,
          options: options,
          controller: controller,
          theme: _theme,
          selectable: false,
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  return controller;
}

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

/// Every text span the mounted paragraphs paint, as painted.
List<TextSpan> _paintedSpans(WidgetTester tester) {
  final List<TextSpan> out = <TextSpan>[];
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      if (span.text != null && span.text!.isNotEmpty) {
        out.add(span);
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
  group('a raw tag left open closes at the end of its container', () {
    // Each input with the text the view draws under `MarkdownOptions()`,
    // the text the GitHub presets draw for it.
    const Map<String, String> quotes = <String, String>{
      '*<q>hello*</q>': '“hello”',
      'a <q>b': 'a “b”',
      'He said <q>hi</q> there': 'He said “hi” there',
      '*<q>a*b</q>': '“a”b',
      'a <q>b <q>c': 'a “b “c””',
      '*<q>a <q>b*': '“a “b””',
    };

    // Mutation B: draw no closing mark when the end of a list closes a
    // `<q>` (`*<q>hello*</q>` draws `“hello` and `a <q>b` draws `a “b`).
    // Mutation A: scope raw tags to the whole paragraph, one scope and one
    // style stack for every list (the `</q>` after `*<q>a*` then closes
    // the `<q>` the emphasis opened, and `*<q>a*b</q>` draws `“ab”`).
    // Mutation C: stop after the innermost `<q>` the end of a list closes
    // draws its closing mark, so only that one draws it (`a <q>b <q>c`
    // draws `a “b “c”` and `*<q>a <q>b*` draws `“a “b”`).
    // Mutation D: read the content of a raw `<sub>` pair in the scope of the
    // list around it (the `<q>` opened inside it stays open past `</sub>`,
    // and `<sub>a<q>x</sub>y</q>z` draws `a“xy”z`).
    for (final MapEntry<String, String> entry in quotes.entries) {
      for (final (String name, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('MarkdownOptions()', const MarkdownOptions()),
            ('github()', const MarkdownOptions.github()),
          ]) {
        testWidgets('${entry.key} draws ${entry.value}, its rendered text, '
            'under $name', (WidgetTester tester) async {
          final MarkdownController controller = await _pump(
            tester,
            entry.key,
            options,
          );
          final MarkdownDocument doc = controller.document;
          expect(_drawnTexts(tester), <String>[entry.value]);
          expect(doc.renderedTextOf(doc.blocks.single).text, entry.value);
        });
      }
    }

    // Mutation: close nothing at the end of the content of a raw `<sub>`
    // pair, as if that content were read in the scope of the list around
    // it. The `<q>` opened inside it then draws no closing mark there, and
    // the subscript draws `a“x` under `MarkdownOptions()`.
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('MarkdownOptions()', const MarkdownOptions()),
          ('github()', const MarkdownOptions.github()),
        ]) {
      testWidgets('a raw <q> left open in a <sub> pair closes at its end '
          'under $name', (WidgetTester tester) async {
        final MarkdownController controller = await _pump(
          tester,
          '<sub>a<q>x</sub>y</q>z',
          options,
        );
        final MarkdownDocument doc = controller.document;
        // The subscript runs inline in the paragraph leaf with no placeholder.
        expect(_drawnTexts(tester), <String>['a“x”yz']);
        expect(doc.renderedTextOf(doc.blocks.single).text, 'a“x”yz');
      });
    }

    // Mutation A: scope raw tags to the whole paragraph, one scope and one
    // style stack for every list. The `<code>` the emphasis opened then
    // stays open over `  c`, which draws in the code style.
    testWidgets('a raw <code> left open in emphasis ends its style there', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '*<code>a  b*  c</code>', const MarkdownOptions());
      expect(_drawnTexts(tester), <String>['a  b c']);
      final List<TextSpan> spans = _paintedSpans(tester);
      final TextSpan code = spans.singleWhere((TextSpan s) => s.text == 'a  b');
      final TextSpan after = spans.singleWhere(
        (TextSpan s) => s.text!.endsWith('c'),
      );
      expect(after.text, ' c');
      expect(code.style?.fontFamily, _theme.effectiveCodeFontFamily);
      expect(code.style?.backgroundColor, _theme.effectiveInlineCodeBackground);
      expect(after.style?.fontFamily, isNot(_theme.effectiveCodeFontFamily));
      expect(
        after.style?.backgroundColor,
        isNot(_theme.effectiveInlineCodeBackground),
      );
    });

    // Mutation: draw the closing mark in the style around every tag still
    // open, the `<b>` opened inside the `<q>` included. The mark then
    // draws bold, as the content before it does.
    testWidgets('the closing mark draws in the style inside the <q>', (
      WidgetTester tester,
    ) async {
      await _pump(tester, 'a <q>b <b>c', const MarkdownOptions());
      expect(_drawnTexts(tester), <String>['a “b c”']);
      final List<TextSpan> spans = _paintedSpans(tester);
      final TextSpan bold = spans.singleWhere((TextSpan s) => s.text == 'c');
      final TextSpan mark = spans.singleWhere((TextSpan s) => s.text == '”');
      final TextSpan open = spans.singleWhere((TextSpan s) => s.text == '“');
      expect(bold.style?.fontWeight, isNot(open.style?.fontWeight));
      expect(mark.style?.fontWeight, open.style?.fontWeight);
    });
  });

  group('<u/>y draws as each tag set reads the slash', () {
    // Each option set with whether `y` draws underlined: the legacy profile
    // reads `<u/>` as an empty element, the GitHub tag set drops `<u>`, and
    // the HTML5 profile with the engine tag set ignores the slash, so `<u>`
    // stays open over `y` to the end of its block.
    final List<(String, MarkdownOptions, bool)> cases =
        <(String, MarkdownOptions, bool)>[
          ('MarkdownOptions()', const MarkdownOptions(), false),
          ('github()', const MarkdownOptions.github(), false),
          (
            'github() with the engine tag set',
            const MarkdownOptions.github().copyWith(
              htmlTagSet: MarkdownHtmlTagSet.engine,
            ),
            true,
          ),
        ];

    // Mutation: have the tree builder read `<u/>` as an empty element under
    // the HTML5 profile, so `y` draws with no underline under the engine tag set.
    for (final (String name, MarkdownOptions options, bool underlined)
        in cases) {
      for (final String source in const <String>[
        '<u/>y\n',
        '<div><u/>y</div>\n',
      ]) {
        testWidgets(
          '${source.trim()} draws y${underlined ? ' underlined' : ''}, its '
          'rendered text, under $name',
          (WidgetTester tester) async {
            final MarkdownController controller = await _pump(
              tester,
              source,
              options,
            );
            final MarkdownDocument doc = controller.document;
            expect(_drawnTexts(tester), <String>['y']);
            expect(doc.renderedTextOf(doc.blocks.single).text, 'y');
            final TextSpan y = _paintedSpans(tester)
                .singleWhere((TextSpan s) => s.text == 'y');
            final TextDecoration? decoration = y.style?.decoration;
            expect(
              decoration != null &&
                  decoration.contains(TextDecoration.underline),
              underlined,
            );
          },
        );
      }
    }
  });
}
