import 'dart:async' show unawaited;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

/// Two diagrams a view compiles in the background, each far taller drawn
/// than its placeholder.
const String _diagrams =
    '```mermaid\n'
    'flowchart TD\n'
    '  A[Start] --> B[Check] --> C[Apply] --> D[End]\n'
    '```\n\n'
    '```mermaid\n'
    'sequenceDiagram\n'
    '  A->>B: one\n'
    '  B-->>A: two\n'
    '  A->>B: three\n'
    '```\n\n';

String _paragraphs(int count, String prefix) =>
    <String>[for (int i = 0; i < count; i++) '$prefix $i.\n\n'].join();

/// A source whose `## Footnotes` heading follows [above], far below the
/// first screen and far above the last one.
String _source([String above = _diagrams]) =>
    '${_paragraphs(30, 'Before')}$above## Footnotes\n\n'
    '${_paragraphs(60, 'After')}';

Finder _text(String text) => find.text(text, skipOffstage: false);

double _topOf(WidgetTester tester, String text) =>
    tester.getTopLeft(_text(text)).dy;

/// A block whose height arrives late, as a diagram's does, at a time and to
/// a height the test sets.
Widget _late(ValueNotifier<double> height) => ValueListenableBuilder<double>(
  valueListenable: height,
  builder: (BuildContext context, double value, Widget? _) =>
      SizedBox(height: value, width: 100),
);

final class _View {
  _View(this.tester) {
    addTearDown(controller.dispose);
    addTearDown(scroll.dispose);
    addTearDown(height.dispose);
  }

  final WidgetTester tester;
  final MarkdownController controller = MarkdownController();
  final ScrollController scroll = ScrollController();

  /// Height of every fence in the language `late`.
  final ValueNotifier<double> height = ValueNotifier<double>(40);

  Future<void> show(
    String source, {
    MarkdownReadingPlace? initialPlace,
    MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 700,
              height: 500,
              child: MarkdownView(
                source,
                controller: controller,
                scrollController: scroll,
                initialPlace: initialPlace,
                renderOptions: renderOptions,
                delegates: source.contains('```late')
                    ? MarkdownBuilderDelegates(
                        diagramBuilder: (BuildContext _, CodeBlockNode _) =>
                            _late(height),
                      )
                    : const MarkdownBuilderDelegates(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Pumps the frames of a jump and of the layout it lands in.
  Future<T> land<T>(Future<T> jump) async {
    T? result;
    unawaited(jump.then((T value) => result = value));
    for (int i = 0; i < 60 && result == null; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(result, isNotNull, reason: 'the jump did not end');
    await tester.pump();
    return result as T;
  }

  /// Lets the background compiles of the mounted diagrams finish, and draws
  /// the frames they ask for.
  Future<void> compile() async {
    final Finder waiting = find.text(
      'Mermaid diagram preview',
      skipOffstage: false,
    );
    expect(waiting, findsWidgets, reason: 'no diagram was waiting');
    for (int i = 0; i < 400 && waiting.evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    expect(waiting, findsNothing, reason: 'a diagram never compiled');
    await frames();
  }

  Future<void> grow(double to) async {
    height.value = to;
    await frames();
  }

  Future<void> frames([int count = 5]) async {
    for (int i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// The place of the source's one top-level heading.
  MarkdownReadingPlace get headingPlace {
    final List<MarkdownBlockNode> blocks = controller.document.blocks;
    final int index = blocks.indexWhere(
      (MarkdownBlockNode block) => block is HeadingNode,
    );
    return MarkdownReadingPlace(
      blockIndex: index,
      blockId: blocks[index].blockId,
    );
  }
}

const String _lateBlock = '```late\nx\n```\n\n';

void main() {
  void compileInBackground() {
    MarkdownBuiltInRenderers.clearCaches();
    MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = true;
    addTearDown(() async {
      MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
      MarkdownBuiltInRenderers.clearCaches();
      await MarkdownBuiltInRenderers.dispose();
    });
  }

  group('a jump keeps its target in place while diagrams above it compile', () {
    for (final Duration duration in <Duration>[
      Duration.zero,
      const Duration(milliseconds: 220),
    ]) {
      testWidgets('scrollToAnchor over ${duration.inMilliseconds} ms', (
        WidgetTester tester,
      ) async {
        compileInBackground();
        final _View view = _View(tester);
        await view.show(_source());
        expect(
          await view.land(
            view.controller.scrollToAnchor('footnotes', duration: duration),
          ),
          isTrue,
        );
        expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
        final double landed = view.scroll.offset;

        await view.compile();

        expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
        expect(view.scroll.offset, greaterThan(landed + 100));
        expect(view.controller.readingPlace.blockId, view.headingPlace.blockId);
        // Mutation that fails this test: `showAnchor` in scrollToAnchor not
        // holding the anchor it scrolled to.
      });
    }

    testWidgets('jumpToPlace', (WidgetTester tester) async {
      compileInBackground();
      final _View view = _View(tester);
      await view.show(_source());
      final MarkdownReadingPlace place = view.headingPlace;
      expect(await view.land(view.controller.jumpToPlace(place)), isTrue);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));

      await view.compile();

      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
      expect(view.controller.readingPlace, place);
      // Mutation that fails this test: `finish` in _convergeViewportToPlace
      // not holding the place.
    });

    testWidgets('scrollToLine', (WidgetTester tester) async {
      compileInBackground();
      final _View view = _View(tester);
      final String source = _source();
      await view.show(source);
      final int line = source
          .substring(0, source.indexOf('## Footnotes'))
          .split('\n')
          .length;
      expect(await view.land(view.controller.scrollToLine(line)), isTrue);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));

      await view.compile();

      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
      expect(view.controller.lineOfPlace(view.controller.readingPlace), line);
    });

    testWidgets('initialPlace', (WidgetTester tester) async {
      compileInBackground();
      final String source = _source();
      final int index = const MarkdownEngine()
          .parse(source)
          .blocks
          .indexWhere((MarkdownBlockNode block) => block is HeadingNode);
      final _View view = _View(tester);
      await view.show(
        source,
        initialPlace: MarkdownReadingPlace(blockIndex: index),
      );
      await view.frames(3);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));

      await view.compile();

      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
    });

    testWidgets('revealMatch', (WidgetTester tester) async {
      compileInBackground();
      final _View view = _View(tester);
      await view.show(_source());
      final MarkdownTextMatch match = view.controller.find('Footnotes').single;
      expect(
        await view.land(view.controller.revealMatch(match)),
        MarkdownRevealResult.matchShown,
      );
      await view.frames(20);
      final double shown = _topOf(tester, 'Footnotes');
      expect(shown, inInclusiveRange(0, 450));

      await view.compile();

      expect(_topOf(tester, 'Footnotes'), closeTo(shown, 2));
      // Mutations that fail this test: the scroll to the match not holding
      // it; `lead` left out of the offset _checkHold scrolls to.
    });

    testWidgets('with diagrams compiled in the frame that builds them', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      await view.show(_source());
      expect(
        await view.land(view.controller.scrollToAnchor('footnotes')),
        isTrue,
      );
      final double landed = view.scroll.offset;
      await view.frames(20);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
      expect(view.scroll.offset, landed);
      expect(view.controller.readingPlace.blockId, view.headingPlace.blockId);
      // Mutation that fails this test: _checkHold scrolling a target that is
      // where it belongs.
    });
  });

  group('the hold after a jump', () {
    Future<_View> landed(
      WidgetTester tester, {
      String above = _lateBlock,
    }) async {
      final _View view = _View(tester);
      await view.show(_source(above));
      expect(
        await view.land(view.controller.scrollToAnchor('footnotes')),
        isTrue,
      );
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 2));
      return view;
    }

    testWidgets('follows content that grows and shrinks, any number of times', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      for (final double height in <double>[140, 230, 60, 180]) {
        await view.grow(height);
        expect(_topOf(tester, 'Footnotes'), closeTo(0, 1), reason: '$height');
      }
    });

    testWidgets('follows growth that moves the target out of the built range', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      await view.grow(3000);
      await view.frames(20);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
      // Mutation that fails this test: _checkHold not stepping toward a
      // target that is not mounted.
    });

    for (final double height in <double>[200, 3000]) {
      testWidgets('lands on an anchor content grown to $height moved during '
          'the scroll itself', (WidgetTester tester) async {
        final _View view = _View(tester);
        await view.show(_source(_lateBlock));
        await view.land(
          view.controller.jumpToPlace(
            const MarkdownReadingPlace(blockIndex: 20),
          ),
        );
        await view.frames();
        final Future<bool> jump = view.controller.scrollToAnchor('footnotes');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        view.height.value = height;
        expect(await view.land(jump), isTrue);
        await view.frames(20);
        expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
        // Mutation that fails the taller case: _beginHold holding only a
        // target that is mounted.
      });
    }

    testWidgets('keeps a match whose block an edit gave another index during '
        'the scroll', (WidgetTester tester) async {
      final _View view = _View(tester);
      const String comments = '<!-- a -->\n\n';
      // The match is a screen below the top of its own block, so showing it
      // scrolls after the block is reached.
      final String tail =
          '$_lateBlock${'word ' * 210}\n\n# End\n\n'
          '${_paragraphs(20, 'After')}';
      await view.show('${comments * 80}${_paragraphs(30, 'Before')}$tail');
      final MarkdownTextMatch match = view.controller.find('word').last;
      final Future<MarkdownRevealResult> reveal = view.controller.revealMatch(
        match,
        duration: const Duration(milliseconds: 300),
      );
      for (
        int i = 0;
        i < 60 && !view.scroll.position.isScrollingNotifier.value;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(view.scroll.position.isScrollingNotifier.value, isTrue);
      await view.show('${_paragraphs(30, 'Before')}$tail');
      expect(await view.land(reveal), MarkdownRevealResult.matchShown);
      await view.frames(30);
      expect(tester.takeException(), isNull);
      final double shown = _topOf(tester, 'End');
      expect(shown, inInclusiveRange(490, 530));
      expect(_text('Before 29.'), findsOneWidget, reason: 'growth is built');
      await view.grow(200);
      expect(_topOf(tester, 'End'), closeTo(shown, 1));
      // Mutations that fail this test: holdMatch taking the block's index
      // from before the scroll; the scroll to the match not holding it.
    });

    testWidgets('keeps an anchor below growing content of its own block', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(
        tester,
        above:
            '<details open>\n<summary>Box</summary>\n\nIntro.\n\n'
            '$_lateBlock### Inside\n\nBody.\n\n</details>\n\n',
      );
      expect(await view.land(view.controller.scrollToAnchor('inside')), isTrue);
      final double top = _topOf(tester, 'Inside');
      expect(top, closeTo(0, 2));
      await view.grow(200);
      expect(_topOf(tester, 'Inside'), closeTo(top, 1));
    });

    testWidgets('keeps a nested place below growing content of its block', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      final String source = _source(
        '> Intro.\n>\n> ```late\n> x\n> ```\n>\n> Nested goal.\n\n',
      );
      await view.show(
        source,
        renderOptions: const MarkdownRenderOptions(alignNestedBlocks: true),
      );
      final int line = source
          .substring(0, source.indexOf('Nested goal'))
          .split('\n')
          .length;
      expect(await view.land(view.controller.scrollToLine(line)), isTrue);
      final double top = _topOf(tester, 'Nested goal.');
      expect(top, closeTo(0, 2));
      await view.grow(200);
      expect(_topOf(tester, 'Nested goal.'), closeTo(top, 1));
    });

    testWidgets('keeps a target the end of the content stopped short of the '
        'top where it is', (WidgetTester tester) async {
      final _View view = _View(tester);
      await view.show(
        '${_paragraphs(30, 'Before')}$_lateBlock## Last\n\n'
        '${_paragraphs(3, 'End')}',
      );
      expect(await view.land(view.controller.scrollToAnchor('last')), isTrue);
      final double top = _topOf(tester, 'Last');
      expect(top, greaterThan(100));
      await view.grow(160);
      expect(_topOf(tester, 'Last'), closeTo(top, 1));
      final MarkdownReadingPlace place = view.headingPlace;
      expect(await view.land(view.controller.jumpToPlace(place)), isTrue);
      await view.grow(230);
      expect(_topOf(tester, 'Last'), closeTo(top, 1));
      expect(view.controller.readingPlace, place);
      // Mutation that fails this test: `_lockedPixels` left where the jump
      // ended.
    });

    testWidgets('keeps an item of a list built row by row below growth that '
        'moves it out of the built range', (WidgetTester tester) async {
      final _View view = _View(tester);
      await view.show(
        '$_lateBlock${<String>[for (int i = 0; i < 200; i++) '- Item $i\n'].join()}'
        '\n${_paragraphs(40, 'After')}',
        renderOptions: const MarkdownRenderOptions(
          virtualizeContainerItems: true,
        ),
      );
      final MarkdownReadingPlace place = MarkdownReadingPlace(
        blockIndex: 1,
        blockId: view.controller.document.blocks[1].blockId,
        itemIndex: 4,
      );
      expect(await view.land(view.controller.jumpToPlace(place)), isTrue);
      final double top = _topOf(tester, 'Item 4');
      expect(top, closeTo(0, 6));
      for (final double height in <double>[160, 2500]) {
        await view.grow(height);
        await view.frames(20);
        expect(_topOf(tester, 'Item 4'), closeTo(top, 1), reason: '$height');
        expect(view.controller.readingPlace.itemIndex, 4);
      }
    });

    testWidgets('follows an edit above the target', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      await view.show(
        '# New\n\n${_paragraphs(6, 'New')}${_source(_lateBlock)}',
      );
      await view.frames();
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
    });

    testWidgets('ends when another document replaces the one it was made in', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      Future<void> showParsed(String source) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView.document(
              document: const MarkdownEngine().parse(source),
              controller: view.controller,
              scrollController: view.scroll,
            ),
          ),
        ),
      );
      await showParsed(_source(''));
      final MarkdownReadingPlace place = view.headingPlace;
      expect(await view.land(view.controller.jumpToPlace(place)), isTrue);
      final double offset = view.scroll.offset;
      // The block at the same position has the same id in both documents, and
      // is further down in this one, whose blocks are taller.
      await showParsed('# Other\n\n' * 91);
      expect(
        view.controller.document.blocks[place.blockIndex].blockId,
        place.blockId,
      );
      await view.frames();
      expect(view.scroll.offset, offset);
      // Mutation that fails this test: a hold that finds its block by id
      // alone.
    });

    testWidgets('leaves nothing behind when the view goes away', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final Future<bool> jump = view.controller.scrollToAnchor('footnotes');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await jump;
      // ignore: invalid_use_of_protected_member
      expect(view.scroll.hasListeners, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('moves nothing when no jump was made', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      await view.show(_source(_lateBlock));
      view.scroll.jumpTo(view.scroll.position.maxScrollExtent * 30 / 92);
      await view.frames();
      final double offset = view.scroll.offset;
      final double top = _topOf(tester, 'Footnotes');
      await view.grow(200);
      expect(view.scroll.offset, offset);
      expect(_topOf(tester, 'Footnotes'), closeTo(top + 160, 1));
      // Mutation that fails this test: a hold on readingPlace that needs no
      // jump.
    });

    Future<void> expectReleased(_View view, WidgetTester tester) async {
      final double offset = view.scroll.offset;
      await view.grow(200);
      expect(view.scroll.offset, offset);
      expect(_topOf(tester, 'Footnotes'), greaterThan(100));
    }

    testWidgets('ends when the reader turns the wheel', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final double before = view.scroll.offset;
      final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse)
        ..hover(const Offset(300, 200));
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 50)));
      await view.frames();
      expect(view.scroll.offset, closeTo(before + 50, 1));
      await expectReleased(view, tester);
      // Mutation that fails this test: no listener on the held position.
    });

    testWidgets('ends on a scroll of less than a pixel', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      view.scroll.jumpTo(view.scroll.offset + 0.75);
      await view.frames();
      await expectReleased(view, tester);
      // Mutation that fails this test: a tolerance in handleScroll.
    });

    testWidgets('ends when the reader drags, during the drag', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final double before = view.scroll.offset;
      final TestGesture gesture = await tester.startGesture(
        const Offset(300, 300),
      );
      await gesture.moveBy(const Offset(0, -30));
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      final double dragged = view.scroll.offset;
      expect(dragged, greaterThan(before + 20));
      view.height.value = 200;
      await view.frames();
      expect(view.scroll.offset, dragged);
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(view.scroll.offset, closeTo(dragged + 30, 1));
      await gesture.up();
      await view.frames(30);
    });

    testWidgets('leaves a drag alone that has not moved the view yet', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final double before = view.scroll.offset;
      final TestGesture gesture = await tester.startGesture(
        const Offset(300, 300),
      );
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(view.scroll.offset, before);
      expect(view.scroll.position.isScrollingNotifier.value, isTrue);
      view.height.value = 200;
      await view.frames();
      expect(view.scroll.offset, before);
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(view.scroll.offset, closeTo(before + 30, 1));
      await gesture.up();
      await view.frames(30);
      // Mutation that fails this test: _checkHold not looking at
      // `isScrollingNotifier`.
    });

    testWidgets('ends when the reader scrolls with the keyboard', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final double before = view.scroll.offset;
      Actions.invoke(
        tester.element(_text('Footnotes')),
        const ScrollIntent(direction: AxisDirection.down),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      view.height.value = 200;
      await view.frames(20);
      expect(view.scroll.offset, closeTo(before + 50, 1));
    });

    testWidgets('does not begin when the reader takes over the animation', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      await view.show(_source(_lateBlock));
      await view.land(
        view.controller.jumpToPlace(const MarkdownReadingPlace(blockIndex: 20)),
      );
      await view.frames();
      final Future<bool> jump = view.controller.scrollToAnchor('footnotes');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse)
        ..hover(const Offset(300, 200));
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, -20)));
      await view.land(jump);
      await view.frames();
      final double offset = view.scroll.offset;
      expect(_topOf(tester, 'Footnotes'), greaterThan(20));
      await view.grow(200);
      expect(view.scroll.offset, offset);
      // Mutation that fails this test: a hold that begins without checking
      // that the scroll ended where it was sent.
    });

    testWidgets('gives way to the next navigation', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      await view.land(
        view.controller.jumpToPlace(const MarkdownReadingPlace(blockIndex: 5)),
      );
      await view.frames();
      final double top = _topOf(tester, 'Before 5.');
      expect(top, closeTo(0, 2));
      await view.grow(200);
      expect(_topOf(tester, 'Before 5.'), top);
    });

    testWidgets('gives way to a navigation that finds no target', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final double before = view.scroll.offset;
      // The growth takes the heading out of the built range in the frame in
      // which the navigation starts.
      view.height.value = 3000;
      expect(await view.controller.scrollToAnchor('missing'), isFalse);
      await view.frames();
      expect(view.scroll.offset, before);
      // Mutation that fails this test: _beginNavigation leaving the hold of
      // the navigation before it.
    });

    testWidgets('ends when a disclosure above the target is opened', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(
        tester,
        above:
            '<details>\n<summary>Box</summary>\n\n'
            '${_paragraphs(4, 'Hidden')}\n</details>\n\n',
      );
      view.controller.setDetailsOpen(
        view.controller.document.blocks
            .whereType<DetailsBlockNode>()
            .single
            .blockId,
        true,
      );
      final double offset = view.scroll.offset;
      await view.frames();
      expect(view.scroll.offset, offset);
      expect(_topOf(tester, 'Footnotes'), greaterThan(60));
      // Mutation that fails this test: setDetailsOpen leaving the hold.
    });

    testWidgets('leaves nothing scheduled once the content is still', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      await view.frames();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await view.grow(200);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });
}
