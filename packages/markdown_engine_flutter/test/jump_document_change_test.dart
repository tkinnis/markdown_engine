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
      String source, {
      MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
    }) async {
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
            renderOptions: renderOptions,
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
      String source, {
      MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
    }) => tester.pumpWidget(
      _app(
        MarkdownView(
          source,
          controller: controller,
          scrollController: scroll,
          renderOptions: renderOptions,
        ),
      ),
    );

    /// A source whose `## Target heading` is mounted below the first
    /// screen, reached by one animated scroll.
    final String nearSource =
        'Top.\n\n${_spacers(6)}## Target heading\n\n${_spacers(80, 'Tail')}';

    /// A source whose `## Target heading` sits eighty blocks down, reached
    /// by hops over unmounted blocks.
    final String farSource =
        'Top.\n\n${_spacers(80)}## Target heading\n\n'
        'After.\n\n${_spacers(20, 'Tail')}';

    testWidgets(
      'scrollToAnchor lands on the anchor when blocks are inserted above it during the final scroll',
      (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, nearSource);
        final String headingId = controller.document.blocks[7].blockId;

        final Future<bool> jump = controller.scrollToAnchor('target-heading');
        await tester.pump(const Duration(milliseconds: 50));
        await replaceSource(
          tester,
          controller,
          scroll,
          '${_spacers(10, 'Inserted')}$nearSource',
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        final Finder heading = find.text('Target heading');
        expect(heading, findsOneWidget);
        expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(blockIndex: 17, blockId: headingId),
        );
        // Mutation that fails this test: drop the post-ensureVisible
        // document check (`showAnchor` in scrollToAnchor returning `true`
        // once its scroll ends), which reports success with the heading
        // pushed below the viewport by the inserted blocks.
      },
    );

    testWidgets(
      'scrollToAnchor is abandoned when its anchor leaves the document during the final scroll',
      (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, nearSource);

        final Future<bool> jump = controller.scrollToAnchor('target-heading');
        await tester.pump(const Duration(milliseconds: 50));
        await replaceSource(
          tester,
          controller,
          scroll,
          nearSource.replaceFirst('## Target heading\n\n', ''),
        );
        await tester.pumpAndSettle();

        expect(await jump, isFalse);
        // Mutation that fails this test: drop the post-ensureVisible
        // document check (`showAnchor` in scrollToAnchor returning `true`
        // once its scroll ends), which reports success for an anchor the
        // document no longer has.
      },
    );

    testWidgets(
      'scrollToAnchor lands on the anchor when blocks are inserted above it during the first hop frame',
      (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, farSource);
        final String headingId = controller.document.blocks[81].blockId;

        final Future<bool> jump = controller.scrollToAnchor(
          'target-heading',
          duration: Duration.zero,
        );
        await replaceSource(
          tester,
          controller,
          scroll,
          '${_spacers(60, 'Inserted')}$farSource',
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        expect(_indexOf(controller.document, headingId), 141);
        final Finder heading = find.text('Target heading');
        expect(heading, findsOneWidget);
        expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
        // Mutation MA that fails this test: the hop loop in scrollToAnchor
        // checking only `_isDisposed || _navigationEpoch != navEpoch` in
        // place of `!stillTargeted()`, which keeps hopping toward the old
        // index 81, sixty blocks above the heading.
      },
    );

    testWidgets(
      'an animated jumpToPlace lands on its block when blocks are inserted above it mid-animation',
      (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, farSource);
        final Future<bool> near = controller.jumpToPlace(
          const MarkdownReadingPlace(blockIndex: 75),
        );
        await tester.pumpAndSettle();
        expect(await near, isTrue);
        final String headingId = controller.document.blocks[81].blockId;
        expect(
          find.text('Target heading', skipOffstage: false),
          findsOneWidget,
        );

        final Future<bool> jump = controller.jumpToPlace(
          MarkdownReadingPlace(blockIndex: 81, blockId: headingId),
          duration: const Duration(milliseconds: 300),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await replaceSource(
          tester,
          controller,
          scroll,
          '${_spacers(10, 'Inserted')}$farSource',
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        final Finder heading = find.text('Target heading');
        expect(heading, findsOneWidget);
        expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(blockIndex: 91, blockId: headingId),
        );
        // Mutation MB that fails this test: the animateTo branch of
        // `_convergeViewportToPlace` always returning `finish()`, which ends
        // the move where the animation stopped, ten blocks above the heading.
      },
    );

    testWidgets(
      'scrollToAnchor reaches an anchor in an unmounted list item when blocks are inserted above the list while the item mounts',
      (WidgetTester tester) async {
        const MarkdownRenderOptions virtual = MarkdownRenderOptions(
          virtualizeContainerItems: true,
        );
        final String listSource =
            'Lead.\n\n${<String>[for (int k = 0; k < 100; k++) k == 77 ? '- ## Deep heading' : '- Item $k'].join('\n')}\n';
        final (MarkdownController controller, ScrollController scroll) =
            await mountSource(tester, listSource, renderOptions: virtual);
        final String listId = controller.document.blocks[1].blockId;
        expect(find.text('Deep heading'), findsNothing);

        final Future<bool> jump = controller.scrollToAnchor(
          'deep-heading',
          duration: Duration.zero,
        );
        await replaceSource(
          tester,
          controller,
          scroll,
          '${_spacers(20, 'Inserted')}$listSource',
          renderOptions: virtual,
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        expect(_indexOf(controller.document, listId), 21);
        final Finder heading = find.text('Deep heading');
        expect(heading, findsOneWidget);
        expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
        // Mutation that fails this test: `_mountVirtualItem` building its
        // place without the list's `blockId`, so the item-mount convergence
        // cannot find the list again in the new document and gives up.
      },
    );

    testWidgets(
      'revealMatch shows its match in a block moved by an insertion above it during the reveal frame',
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
            ..._paragraphs('new', 12),
            ..._paragraphs('a', 60),
            _goal,
            ..._paragraphs('z', 30),
          ]),
        );
        await tester.pumpAndSettle();

        expect(await reveal, MarkdownRevealResult.matchShown);
        final Finder goal = find.byKey(const ValueKey<String>('goal'));
        expect(goal, findsOneWidget);
        expect(_offsetOf(tester, goal), closeTo(scroll.offset, 0.5));
        expect(
          controller.readingPlace,
          const MarkdownReadingPlace(blockIndex: 72, blockId: 'goal'),
        );
        // Mutation that fails this test: `relocate` in revealMatch
        // returning `false` for every changed document, which reports
        // notFound for a block that only moved.
      },
    );

    testWidgets(
      'revealMatch is cancelled by a navigation started during its first frame',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: _handBuilt(<MarkdownBlockNode>[
                ..._paragraphs('a', 60),
                _goal,
                ..._paragraphs('z', 30),
              ]),
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final MarkdownTextMatch match = controller
            .find('goal paragraph')
            .single;

        final Future<MarkdownRevealResult> reveal = controller.revealMatch(
          match,
          duration: Duration.zero,
        );
        final Future<bool> navigation = controller.jumpToPlace(
          const MarkdownReadingPlace(blockIndex: 20, blockId: 'a20'),
        );
        await tester.pumpAndSettle();

        expect(await reveal, MarkdownRevealResult.cancelled);
        expect(await navigation, isTrue);
        final Finder a20 = find.byKey(const ValueKey<String>('a20'));
        expect(a20, findsOneWidget);
        expect(_offsetOf(tester, a20), closeTo(scroll.offset, 0.5));
        expect(find.byKey(const ValueKey<String>('goal')), findsNothing);
        // Mutation that fails this test: revealMatch checking only
        // `_isDisposed` after its first frame, which starts its own jump over
        // the navigation and scrolls to the goal paragraph.
      },
    );

    testWidgets(
      'jumpToPlace lands on its block when the blocks below it go and the blocks above it grow mid-convergence',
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
            ..._paragraphs('a', 50),
            _goal,
            ..._paragraphs('z', 2000),
          ]),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('goal')), findsNothing);

        final Future<bool> jump = controller.jumpToPlace(
          const MarkdownReadingPlace(blockIndex: 50, blockId: 'goal'),
        );
        final String tall = List<String>.filled(120, 'tall words').join(' ');
        await show(
          _handBuilt(<MarkdownBlockNode>[
            for (int i = 0; i < 50; i++)
              ParagraphNode(
                blockId: 't$i',
                children: <MarkdownInlineNode>[TextNode('$tall $i')],
              ),
            _goal,
            ..._paragraphs('z', 10),
          ]),
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        final Finder goal = find.byKey(const ValueKey<String>('goal'));
        expect(goal, findsOneWidget);
        expect(_offsetOf(tester, goal), closeTo(scroll.offset, 0.5));
        // Mutation that fails this test: `_BlockSearch.steersToward`
        // ignoring `visibleCount`, which keeps brackets sized for 2,051
        // blocks in a document of 61 and creeps toward the goal half a
        // viewport per hop until the hop budget runs out.
      },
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
        // Mutation that fails this test: dropping the
        // `documentChanged && _indexForBlockId(path.first.blockId) == null`
        // return in scrollToLine, so the jump carries on with a place built
        // from the replaced document and reports success.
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

  // Mutation: keep the hop loop's search whenever the target's visible
  // index is unchanged, though the blocks below it went (`steersToward`
  // reading the index alone at the hop site); this reddens.
  testWidgets(
    'scrollToAnchor lands on the anchor when the blocks below it go and the blocks above it grow during the first hop frame',
    (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      String spacers(int count, String prefix) =>
          <String>[for (int i = 0; i < count; i++) '$prefix $i.\n\n'].join();
      final String tall = List<String>.filled(120, 'tall words').join(' ');
      final String before =
          'Top.\n\n${spacers(50, 'Spacer')}## Target heading\n\n'
          '${spacers(2000, 'Tail')}';
      final String after =
          'Top.\n\n${<String>[for (int i = 0; i < 50; i++) '$tall $i.\n\n'].join()}'
          '## Target heading\n\n${spacers(10, 'Tail')}';
      await tester.pumpWidget(
        _app(
          MarkdownView(
            before,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Future<bool> jump = controller.scrollToAnchor(
        'target-heading',
        duration: Duration.zero,
      );
      await tester.pumpWidget(
        _app(
          MarkdownView(after, controller: controller, scrollController: scroll),
        ),
      );
      await tester.pumpAndSettle();

      expect(await jump, isTrue);
      final Finder heading = find.text('Target heading');
      expect(heading, findsOneWidget);
      expect(_offsetOf(tester, heading), closeTo(scroll.offset, 1.0));
    },
  );
}
