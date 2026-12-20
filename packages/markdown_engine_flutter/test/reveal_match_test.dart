import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart';

const double _height = 300;

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 600, height: _height, child: child),
    ),
  ),
);

Future<MarkdownRevealResult> _reveal(
  WidgetTester tester,
  Future<MarkdownRevealResult> future,
) async {
  MarkdownRevealResult? result;
  unawaited(future.then((MarkdownRevealResult r) => result = r));
  for (int i = 0; i < 60 && result == null; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(result, isNotNull, reason: 'the reveal did not finish');
  return result!;
}

/// The global rectangle of the first line box of [needle] in a mounted leaf.
Rect? _needleRect(WidgetTester tester, String needle) {
  final Set<RenderObject> all = Set<RenderObject>.identity()
    ..addAll(tester.allRenderObjects);
  for (final MarkdownTextLeaf leaf in all.whereType<MarkdownTextLeaf>()) {
    final int at = leaf.leafText.indexOf(needle);
    if (at < 0) {
      continue;
    }
    final Rect? local = leaf.textRangeRect(at, at + needle.length);
    if (local == null) {
      continue;
    }
    return MatrixUtils.transformRect(leaf.leafBox.getTransformTo(null), local);
  }
  return null;
}

void main() {
  group('MarkdownController.revealMatch', () {
    testWidgets('shows a match on the last line of a block taller than the '
        'viewport', (WidgetTester tester) async {
      final String code = <String>[
        for (int i = 0; i < 80; i++) i == 79 ? 'last needle line' : 'line $i',
      ].join('\n');
      final String data = <String>[
        for (int i = 0; i < 250; i++)
          i == 200 ? '```text\n$code\n```\n' : 'Paragraph $i\n',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_app(MarkdownView(data, controller: controller)));
      await tester.pump();
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(1));
      final MarkdownRevealResult result = await _reveal(
        tester,
        controller.revealMatch(found.single, duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      await tester.pump(const Duration(milliseconds: 100));
      final Rect view = tester.getRect(find.byType(MarkdownView));
      final Rect? rect = _needleRect(tester, 'needle');
      expect(rect, isNotNull);
      expect(rect!.top, greaterThanOrEqualTo(view.top - 1));
      expect(rect.bottom, lessThanOrEqualTo(view.bottom + 1));
      expect(controller.highlights.value, MarkdownHighlights.none);
      // Mutation that fails this test: stopping at jumpToPlace, which leaves
      // the last line of the block below the viewport.
    });

    testWidgets('opens the details that hide a body match, not a summary '
        'match', (WidgetTester tester) async {
      const String data =
          '<details>\n<summary>Summary needle</summary>\n\n'
          'Body needle\n\n</details>\n\nAfter\n';
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView(
            data,
            options: const MarkdownOptions(resolveHtml: true),
            controller: controller,
          ),
        ),
      );
      await tester.pump();
      final MarkdownBlockNode details = controller.document.blocks.firstWhere(
        (MarkdownBlockNode b) => b is DetailsBlockNode,
      );
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(2));
      expect(controller.isDetailsOpen(details.blockId), isFalse);

      expect(
        await _reveal(
          tester,
          controller.revealMatch(found.first, duration: Duration.zero),
        ),
        MarkdownRevealResult.matchShown,
      );
      expect(controller.isDetailsOpen(details.blockId), isFalse);

      expect(
        await _reveal(
          tester,
          controller.revealMatch(found.last, duration: Duration.zero),
        ),
        MarkdownRevealResult.matchShown,
      );
      expect(controller.isDetailsOpen(details.blockId), isTrue);
      await tester.pump(const Duration(milliseconds: 100));
      final Rect view = tester.getRect(find.byType(MarkdownView));
      final Rect? rect = _needleRect(tester, 'Body needle');
      expect(rect, isNotNull);
      expect(view.overlaps(rect!), isTrue);
      // Mutation that fails this test: opening every details on the path,
      // which opens the one whose summary holds the first match.
    });

    testWidgets('a stale match is not found and a newer navigation cancels '
        'an older reveal', (WidgetTester tester) async {
      final String data = <String>[
        for (int i = 0; i < 100; i++) 'Paragraph $i needle\n',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_app(MarkdownView(data, controller: controller)));
      await tester.pump();
      final List<MarkdownTextMatch> found = controller.find('needle');
      final MarkdownTextMatch stale = MarkdownTextMatch(
        blockId: found.first.blockId,
        start: 0,
        end: 9999,
      );
      expect(
        await _reveal(tester, controller.revealMatch(stale)),
        MarkdownRevealResult.notFound,
      );
      expect(
        await _reveal(
          tester,
          controller.revealMatch(
            const MarkdownTextMatch(blockId: 'ghost', start: 0, end: 1),
          ),
        ),
        MarkdownRevealResult.notFound,
      );

      final Future<MarkdownRevealResult> older = controller.revealMatch(
        found[80],
        duration: Duration.zero,
      );
      await tester.pump();
      unawaited(
        controller.jumpToPlace(
          MarkdownReadingPlace(
            blockIndex: 10,
            blockId: controller.document.blocks[10].blockId,
          ),
        ),
      );
      expect(await _reveal(tester, older), MarkdownRevealResult.cancelled);
      // Mutation that fails this test: skipping the epoch check.
    });

    testWidgets('an ambiguous block reaches the block but shows no match', (
      WidgetTester tester,
    ) async {
      final String filler = <String>[for (int i = 0; i < 60; i++) 'filler $i']
          .join('\n\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView(
            '$filler\n\n> ```\n> Note\n> ```\n>\n> Note\n',
            controller: controller,
            delegates: MarkdownBuilderDelegates(
              codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
                  Text(node.literal),
            ),
          ),
        ),
      );
      await tester.pump();
      final List<MarkdownTextMatch> found = controller.find('Note');
      expect(found, hasLength(2));
      expect(
        await _reveal(
          tester,
          controller.revealMatch(found.last, duration: Duration.zero),
        ),
        MarkdownRevealResult.blockReached,
      );
    });
  });
}
