import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

const Size _viewport = Size(600.0, 300.0);

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: _viewport.width,
        height: _viewport.height,
        child: child,
      ),
    ),
  ),
);

String _spacers(int count, [String prefix = 'Spacer']) =>
    <String>[for (int i = 0; i < count; i++) '$prefix $i.\n\n'].join();

/// A long source whose `## Target heading` sits inside a closed disclosure
/// far below the first screen.
final String _anchorSource =
    'Top.\n\n${_spacers(60)}'
    '<details>\n<summary>Box</summary>\n\n## Target heading\n\n'
    'Inside the box.\n\n</details>\n\n${_spacers(20, 'Tail')}';

/// Scroll offset at which the mounted render box of [finder] starts.
double _offsetOf(WidgetTester tester, Finder finder) {
  final RenderBox box = tester.renderObject<RenderBox>(finder);
  return RenderAbstractViewport.of(box).getOffsetToReveal(box, 0.0).offset;
}

/// Index in [document] of the top-level block whose id is [blockId].
int _indexOf(MarkdownDocument document, String blockId) =>
    document.blocks.indexWhere((MarkdownBlockNode b) => b.blockId == blockId);

List<MarkdownBlockNode> _paragraphs(String prefix, int count) =>
    <MarkdownBlockNode>[
      for (int i = 0; i < count; i++)
        ParagraphNode(
          blockId: '$prefix$i',
          children: <MarkdownInlineNode>[TextNode('Paragraph $prefix$i')],
        ),
    ];

const ParagraphNode _goal = ParagraphNode(
  blockId: 'goal',
  children: <MarkdownInlineNode>[TextNode('The goal paragraph')],
);

MarkdownDocument _handBuilt(List<MarkdownBlockNode> blocks) =>
    MarkdownDocument(source: '', blocks: blocks);

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('a jump re-resolves its target after a document change', () {
    Future<(MarkdownController, ScrollController)> mountSource(
      WidgetTester tester,
      String source,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView(
            source,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (controller, scroll);
    }

    Future<void> replaceSource(
      WidgetTester tester,
      MarkdownController controller,
      ScrollController scroll,
      String source,
    ) => tester.pumpWidget(
      _app(
        MarkdownView(source, controller: controller, scrollController: scroll),
      ),
    );

    testWidgets(
      'scrollToAnchor lands on the anchor when blocks are inserted above it during the reveal frame',
      (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, _anchorSource);
        final String boxId = controller.document.blocks
            .whereType<DetailsBlockNode>()
            .single
            .blockId;

        final Future<bool> jump = controller.scrollToAnchor(
          'target-heading',
          duration: Duration.zero,
          revealCollapsed: true,
        );
        await replaceSource(
          tester,
          controller,
          scroll,
          '${_spacers(40, 'Inserted')}$_anchorSource',
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        final MarkdownDocument now = controller.document;
        expect(_indexOf(now, boxId), greaterThan(60));
        final Finder heading = find.text('Target heading');
        expect(heading, findsOneWidget);
        expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
        expect(controller.readingPlace.blockId, boxId);
        expect(controller.readingPlace.blockIndex, _indexOf(now, boxId));
        // Mutation that fails this test: `stillTargeted` in scrollToAnchor
        // returning `true` without resolving the anchor again, which steers
        // to the old index, forty blocks above the disclosure, and gives up.
      },
    );

    testWidgets(
      'scrollToAnchor is abandoned without moving when its anchor leaves the document during the reveal frame',
      (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, _anchorSource);
        final double before = scroll.offset;

        final Future<bool> jump = controller.scrollToAnchor(
          'target-heading',
          duration: Duration.zero,
          revealCollapsed: true,
        );
        await replaceSource(
          tester,
          controller,
          scroll,
          'Top.\n\n${_spacers(60)}${_spacers(20, 'Tail')}',
        );
        await tester.pumpAndSettle();

        expect(await jump, isFalse);
        expect(scroll.offset, before);
        // Mutation that fails this test: `stillTargeted` in scrollToAnchor
        // returning `true` without resolving the anchor again, which scrolls
        // toward the spacer now at the old index.
      },
    );

    testWidgets(
      'scrollToAnchor is abandoned, not thrown, when a shorter document replaces it during the reveal frame',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: engine.parse(_anchorSource),
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Future<bool> jump = controller.scrollToAnchor(
          'target-heading',
          duration: Duration.zero,
          revealCollapsed: true,
        );
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: engine.parse('Only.\n\nTwo blocks.\n'),
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(await jump, isFalse);
        expect(scroll.offset, 0.0);
        // Mutation that fails this test: `stillTargeted` in scrollToAnchor
        // returning `true` without resolving the anchor again, together with
        // `anchorInTarget` taking its top-level block id from
        // `_document.blocks[target.topBlockIndex]`: the old index read
        // against the new document, a RangeError in the two-block document.
      },
    );

    testWidgets('scrollToAnchor follows its anchor into a swapped document', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: engine.parse(_anchorSource),
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Future<bool> jump = controller.scrollToAnchor(
        'target-heading',
        duration: Duration.zero,
        revealCollapsed: true,
      );
      final MarkdownDocument swapped = engine.parse(
        'Top.\n\n${_spacers(30, 'Other')}## Target heading\n\n'
        '${_spacers(60, 'Late')}',
      );
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: swapped,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(await jump, isTrue);
      final Finder heading = find.text('Target heading');
      expect(heading, findsOneWidget);
      expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
      expect(controller.readingPlace.blockIndex, 31);
      expect(controller.readingPlace.blockId, swapped.blocks[31].blockId);
      // Mutation that fails this test: `stillTargeted` in scrollToAnchor
      // returning `true` without resolving the anchor again, which looks for
      // the anchor under the swapped document's block 61, a spacer that
      // carries the old disclosure's id.
    });

    testWidgets(
      'jumpToPlace lands on its block when blocks are inserted above it mid-convergence',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        Future<void> show(MarkdownDocument doc) => tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            _goal,
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('goal')), findsNothing);

        final Future<bool> jump = controller.jumpToPlace(
          const MarkdownReadingPlace(blockIndex: 60, blockId: 'goal'),
        );
        final MarkdownDocument inserted = _handBuilt(<MarkdownBlockNode>[
          ..._paragraphs('new', 12),
          ..._paragraphs('a', 60),
          _goal,
          ..._paragraphs('z', 30),
        ]);
        await show(inserted);
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        expect(find.byKey(const ValueKey<String>('goal')), findsOneWidget);
        expect(
          _offsetOf(tester, find.byKey(const ValueKey<String>('goal'))),
          closeTo(scroll.offset, 0.5),
        );
        expect(
          controller.readingPlace,
          const MarkdownReadingPlace(blockIndex: 72, blockId: 'goal'),
        );
        // Mutation that fails this test: `_currentPlaceJump` returning
        // `jump` without planning it again, which matches mounted blocks
        // against the old index 60 and lands on `a48`.
      },
    );

    testWidgets(
      'jumpToPlace is abandoned when its block leaves the document mid-convergence',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        Future<void> show(MarkdownDocument doc) => tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            _goal,
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();

        final Future<bool> jump = controller.jumpToPlace(
          const MarkdownReadingPlace(blockIndex: 60, blockId: 'goal'),
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();

        expect(await jump, isFalse);
        // Mutation that fails this test: `_currentPlaceJump` returning
        // `jump` without planning it again, which converges on the old index
        // 60, now `z0`, and reports success.
      },
    );

    testWidgets(
      'scrollToLine is abandoned when its block leaves the document during the reveal frame',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final MarkdownDocument doc = engine.parse(_anchorSource);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final int line = _anchorSource.split('\n').indexOf('Inside the box.');

        final Future<bool> jump = controller.scrollToLine(
          line + 1,
          duration: Duration.zero,
          revealCollapsed: true,
        );
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: engine.parse('Only.\n\nTwo blocks.\n'),
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(await jump, isFalse);
        expect(controller.readingPlace.blockIndex, 0);
        // Mutation that fails this test: dropping the `foundIndex == null`
        // return in scrollToLine, so `?? 0` jumps to the first block of the
        // new document and reports success.
      },
    );

    testWidgets(
      'revealMatch reports notFound when its block leaves the document during the reveal frame',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        Future<void> show(MarkdownDocument doc) => tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            _goal,
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();
        final MarkdownTextMatch match = controller
            .find('goal paragraph')
            .single;

        final Future<MarkdownRevealResult> reveal = controller.revealMatch(
          match,
          duration: Duration.zero,
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();

        expect(await reveal, MarkdownRevealResult.notFound);
        expect(find.byKey(const ValueKey<String>('z0')), findsNothing);
        // Mutation that fails this test: `relocate` in revealMatch returning
        // `true` without finding the block again, which jumps to the old
        // index 60, now `z0`, and reports blockReached.
      },
    );

    testWidgets(
      'revealMatch reports notFound when its block is edited during the reveal frame',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        Future<void> show(MarkdownDocument doc) => tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            _goal,
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();
        final MarkdownTextMatch match = controller
            .find('goal paragraph')
            .single;

        final Future<MarkdownRevealResult> reveal = controller.revealMatch(
          match,
          duration: Duration.zero,
        );
        await show(
          _handBuilt(<MarkdownBlockNode>[
            ..._paragraphs('a', 60),
            const ParagraphNode(
              blockId: 'goal',
              children: <MarkdownInlineNode>[
                TextNode('Rewritten words of the goal'),
              ],
            ),
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();

        expect(await reveal, MarkdownRevealResult.notFound);
        // Mutation that fails this test: `relocate` in revealMatch returning
        // `true` without finding the block again, which reads the stale
        // range against the rewritten block and reports blockReached.
      },
    );
  });
}
