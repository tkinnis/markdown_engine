import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

String _corpus(String name) =>
    File('../../corpus/github/inputs/$name.md').readAsStringSync();

MarkdownController _controllerFor(
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownController controller = MarkdownController(
    initialDocument: const MarkdownEngine().parse(source, options: options),
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  group('MarkdownController.find', () {
    testWidgets('searches blocks that were never built', (
      WidgetTester tester,
    ) async {
      final String source = <String>[
        for (int i = 0; i < 500; i++) 'Block $i body.\n',
      ].join('\n');
      final MarkdownController controller = _controllerFor(source);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: MarkdownView(source, controller: controller),
            ),
          ),
        ),
      );
      final List<MarkdownTextMatch> matches = controller.find('Block 480');
      expect(matches, hasLength(1));
      expect(matches.single.blockId, controller.document.blocks[480].blockId);
      expect(matches.single.start, 0);
      expect(matches.single.end, 9);
      // Mutation that fails this test: iterating only the registered block
      // contexts instead of document.blocks.
    });

    test('searches the rendered text, not the source', () {
      final MarkdownController soft = _controllerFor(
        _corpus('copy-soft-break-as-space'),
      );
      expect(soft.find('first line of'), isEmpty);
      expect(soft.find('soft-wrapped paragraph second line'), hasLength(1));

      final MarkdownController alert = _controllerFor(
        _corpus('copy-alert-title-and-list-markers'),
        options: const MarkdownOptions(),
      );
      expect(alert.find('Tip'), isNotEmpty);
      expect(alert.find('•'), isEmpty);
      expect(alert.find('✓'), isEmpty);

      final MarkdownController notes = _controllerFor(
        _corpus('copy-frontmatter-and-footnote-backlinks'),
      );
      expect(notes.find('↩'), isNotEmpty);

      final MarkdownController graphics = _controllerFor(
        r'Solve $x^2$ here'
        '\n\n'
        '```mermaid\ngraph LR; A-->B\n```\n',
      );
      expect(graphics.find('x^2'), isEmpty);
      expect(graphics.find('graph'), isEmpty);
      final MarkdownTextMatch here = graphics.find('here').single;
      expect(
        graphics.findTextOf(here.blockId)!.substring(here.start, here.end),
        'here',
      );
      // Mutation that fails this test: searching toPlainText(source).
    });

    test('a literal String is case-sensitive, a RegExp can ignore case', () {
      final MarkdownController controller = _controllerFor('Hello hello\n');
      expect(controller.find('hello'), hasLength(1));
      expect(
        controller.find(RegExp('hello', caseSensitive: false)),
        hasLength(2),
      );
      expect(controller.find('a.c'), isEmpty);
    });

    test('zero-length matches are skipped and matches never span blocks', () {
      final MarkdownController controller = _controllerFor('abc\n\nxxd\n');
      final List<MarkdownTextMatch> matches = controller.find(RegExp('x*'));
      expect(matches, hasLength(1));
      expect(matches.single.end - matches.single.start, 2);
      expect(controller.find('c\n\nx'), isEmpty);
      // Mutation that fails this test: keeping zero-length matches.
    });

    test('frontmatter is searched only while it is shown', () {
      final String source = _corpus('copy-frontmatter-and-footnote-backlinks');
      final MarkdownController controller = _controllerFor(source);
      expect(controller.find('Copy Document'), hasLength(1));
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      controller.attachScrollController(scroll, showFrontmatter: false);
      expect(controller.find('Copy Document'), isEmpty);
      // Mutation that fails this test: ignoring showFrontmatter.
    });

    test('closed details content is found', () {
      final MarkdownController controller = _controllerFor(
        '<details>\n<summary>Sum</summary>\n\nHidden needle\n\n</details>\n',
        options: const MarkdownOptions(resolveHtml: true),
      );
      expect(controller.find('needle'), hasLength(1));
    });

    test('find sets no highlights', () {
      final MarkdownController controller = _controllerFor('needle\n');
      controller.find('needle');
      expect(controller.highlights.value, MarkdownHighlights.none);
    });
  });
}
