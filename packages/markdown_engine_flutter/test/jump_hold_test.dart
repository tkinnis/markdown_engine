import 'dart:async' show unawaited;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show BlockVisibilitySource, attachControllerHostSource;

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

/// A scroll controller whose position counts its listeners, and those of its
/// `isScrollingNotifier`.
final class _CountingScroll extends ScrollController {
  int get listeners {
    final _CountingPosition counted = position as _CountingPosition;
    return counted.count + counted.scrolling.count;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _CountingPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

base mixin _CountsListeners on ChangeNotifier {
  int count = 0;

  @override
  void addListener(VoidCallback listener) {
    count++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    count--;
    super.removeListener(listener);
  }
}

final class _CountingNotifier = ValueNotifier<bool> with _CountsListeners;

final class _CountingPosition extends ScrollPositionWithSingleContext
    with _CountsListeners {
  _CountingPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  late final _CountingNotifier scrolling = _CountingNotifier(false);

  @override
  ValueNotifier<bool> get isScrollingNotifier => scrolling;
}

/// A host that records what it is asked to report its layouts to.
final class _RecordingHost implements BlockVisibilitySource {
  VoidCallback? callback;

  @override
  BuildContext? get hostContext => null;

  @override
  String? get firstRenderedBlockId => null;

  @override
  String? get lastRenderedBlockId => null;

  @override
  double? startAtBlock(String blockId) => null;

  @override
  void setLayoutSettledCallback(VoidCallback? callback) =>
      this.callback = callback;
}

/// A host that answers for every block with a place where it is not, from
/// when it has a [context] on.
final class _LosingHost implements BlockVisibilitySource {
  BuildContext? context;
  int asked = 0;
  VoidCallback? _callback;

  @override
  BuildContext? get hostContext => context;

  @override
  String? get firstRenderedBlockId => null;

  @override
  String? get lastRenderedBlockId => null;

  @override
  double? startAtBlock(String blockId) {
    asked++;
    // As a layout that follows does.
    _callback?.call();
    return asked.isEven ? 1 : 0;
  }

  @override
  void setLayoutSettledCallback(VoidCallback? callback) => _callback = callback;
}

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
    double viewHeight = 500,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 700,
              height: viewHeight,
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

  /// [document] as a sliver, [height] sizing its late blocks.
  Widget sliver(MarkdownDocument document, {Key? key}) =>
      SliverMarkdownDocument(
        key: key,
        document: document,
        controller: controller,
        delegates: MarkdownBuilderDelegates(
          diagramBuilder: (BuildContext _, CodeBlockNode _) => _late(height),
        ),
      );

  Future<void> showSlivers(
    List<Widget> slivers, {
    ScrollController? controller,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            controller: controller ?? scroll,
            slivers: slivers,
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

  /// Pumps the frames of [jump], which goes past the end of the content, and
  /// returns the furthest offset it reached.
  Future<double> sentPastEnd(Future<bool> Function() jump) async {
    double furthest = 0;
    void record() {
      if (scroll.position.outOfRange && scroll.offset > furthest) {
        furthest = scroll.offset;
      }
    }

    scroll.addListener(record);
    // The extents come down in the layout after the scroll.
    void recordAfterLayout(Duration _) {
      record();
      if (furthest == 0) {
        tester.binding.addPostFrameCallback(recordAfterLayout);
      }
    }

    tester.binding.addPostFrameCallback(recordAfterLayout);
    expect(await land(jump()), isTrue);
    expect(furthest, greaterThan(0), reason: 'the scroll ended in range');
    scroll.removeListener(record);
    return furthest;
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

    Future<void> expectReleased(_View view, WidgetTester tester) async {
      final double offset = view.scroll.offset;
      await view.grow(200);
      expect(view.scroll.offset, offset);
      expect(_topOf(tester, 'Footnotes'), greaterThan(100));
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
      for (int i = 0; i < 20; i++) {
        await view.grow(i.isEven ? 40 : 3000);
        expect(_topOf(tester, 'Footnotes'), closeTo(0, 1), reason: '$i');
      }
      // Mutations that fail this test: _checkHold not stepping toward a
      // target that is not mounted; `steps` not starting over once the
      // target is reached.
    });

    testWidgets('follows growth on both sides of the target', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      await view.show(
        '${_paragraphs(30, 'Before')}$_lateBlock${_paragraphs(3, 'Near')}'
        '## Goal\n\n${_paragraphs(3, 'Next')}$_lateBlock'
        '${_paragraphs(60, 'After')}',
      );
      expect(await view.land(view.controller.scrollToAnchor('goal')), isTrue);
      await view.grow(60000);
      await view.frames(30);
      expect(_topOf(tester, 'Goal'), closeTo(0, 1));
      // Mutation that fails this test: _checkHold starting a new search with
      // every step.
    });

    testWidgets('keeps up with a target that content pushes away in every '
        'frame', (WidgetTester tester) async {
      final _View view = await landed(tester);
      for (int i = 0; i < 35; i++) {
        view.height.value *= 2;
        await tester.pump(const Duration(milliseconds: 16));
      }
      await view.frames();
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
      // Mutation that fails this test: _stepToHeld searching by offsets
      // alone, which the next push outruns.
    });

    testWidgets('gives up a target that its host never builds', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      final _LosingHost host = _LosingHost();
      attachControllerHostSource(view.controller, host);
      await view.show(_source(_lateBlock));
      expect(
        await view.land(view.controller.scrollToAnchor('footnotes')),
        isTrue,
      );
      host.context = tester.element(find.byType(SliverMarkdownDocument));
      for (int i = 0; i < 40; i++) {
        view.height.value = i.isEven ? 3000 : 40;
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(host.asked, 16);
      // Mutation that fails this test: no limit on `steps`.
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

    const TargetPlatformVariant bothPhysics = TargetPlatformVariant(
      <TargetPlatform>{TargetPlatform.linux, TargetPlatform.macOS},
    );
    for (final bool toPlace in <bool>[false, true]) {
      // With 12 paragraphs after the heading its top is just within reach, and
      // with 3 it is not.
      for (final (double from, double to, int after) in <(double, double, int)>[
        (40, 440, 3),
        (440, 340, 12),
        (440, 340, 3),
      ]) {
        testWidgets('lands on ${toPlace ? 'a place' : 'an anchor'} with $after '
            'paragraphs after it when content above it goes from $from to $to '
            'during the scroll', (WidgetTester tester) async {
          final _View view = _View(tester);
          view.height.value = from;
          await view.show(
            '${_paragraphs(30, 'Before')}$_lateBlock## Last\n\n'
            '${_paragraphs(after, 'End')}',
          );
          Future<bool> jump() => toPlace
              ? view.controller.jumpToPlace(
                  view.headingPlace,
                  duration: const Duration(milliseconds: 220),
                )
              : view.controller.scrollToAnchor('last');
          await view.land(
            view.controller.jumpToPlace(
              const MarkdownReadingPlace(blockIndex: 20),
            ),
          );
          await view.frames();
          final Future<bool> first = jump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          view.height.value = to;
          expect(await view.land(first), isTrue);
          await view.frames(20);
          final double top = _topOf(tester, 'Last');
          final double offset = view.scroll.offset;

          expect(await view.land(jump()), isTrue);
          await view.frames(20);
          expect(top, closeTo(_topOf(tester, 'Last'), 1));
          expect(offset, closeTo(view.scroll.offset, 1));
          // Mutations that fail this test: _beginHold told the target's
          // offset within the extents the scroll ended in; for the case that
          // shrinks, `lead` measured from those extents. For the one that
          // shrinks with 3 paragraphs after it, `pixels` compared with the
          // extents left out in _beginHold.
        }, variant: bothPhysics);
      }
    }

    // The tall paragraphs before the heading make the list expect more after
    // it than there is, so a scroll to it ends past the end of the content.
    final String pastEnd =
        '${_paragraphs(30, 'word ' * 30)}$_lateBlock## Last\n\n'
        '${_paragraphs(12, 'End')}';

    /// Shows that source with the heading laid out and the last paragraphs
    /// not. A jump over more than a viewport starts at the heading or at the
    /// end, which lays them out.
    Future<void> showNearEnd(_View view, {double viewHeight = 500}) async {
      await view.show(pastEnd, viewHeight: viewHeight);
      await view.land(
        view.controller.jumpToPlace(const MarkdownReadingPlace(blockIndex: 27)),
      );
      expect(_text('Last'), findsOneWidget);
      expect(_text('End 11.'), findsNothing);
    }

    for (final Duration duration in <Duration>[
      Duration.zero,
      const Duration(milliseconds: 220),
    ]) {
      for (final bool toPlace in <bool>[false, true]) {
        testWidgets(
          'keeps ${toPlace ? 'a place' : 'an anchor'} a scroll over '
          '${duration.inMilliseconds} ms reaches past the end of the content',
          (WidgetTester tester) async {
            final _View view = _View(tester);
            await showNearEnd(view);
            final double sentTo = await view.sentPastEnd(
              () => toPlace
                  ? view.controller.jumpToPlace(
                      view.headingPlace,
                      duration: duration,
                    )
                  : view.controller.scrollToAnchor('last', duration: duration),
            );
            await view.frames(60);
            expect(view.scroll.offset, lessThan(sentTo - 1));
            final double top = _topOf(tester, 'Last');
            for (final double height in <double>[340, 60, 2000]) {
              await view.grow(height);
              await view.frames(20);
              expect(_topOf(tester, 'Last'), closeTo(top, 1));
            }
            // Mutations that fail this test: `pixels` compared with the
            // extents left out in _beginHold; handleScrolling taking the
            // spring back for a scroll of the reader.
          },
          variant: TargetPlatformVariant(<TargetPlatform>{
            // An animation stops at the end of the content on this one.
            if (duration == Duration.zero) TargetPlatform.linux,
            TargetPlatform.macOS,
          }),
        );
      }
    }

    testWidgets(
      'keeps an anchor a scroll reaches less than half a pixel past the end '
      'of the content',
      (WidgetTester tester) async {
        final _View view = _View(tester);
        await showNearEnd(view, viewHeight: 491.3);
        final double sentTo = await view.sentPastEnd(
          () => view.controller.scrollToAnchor('last'),
        );
        await view.frames(60);
        expect(sentTo - view.scroll.offset, inExclusiveRange(0, 0.5));
        final double top = _topOf(tester, 'Last');
        await view.grow(340);
        expect(_topOf(tester, 'Last'), closeTo(top, 1));
        // Mutation that fails this test: _checkHold leaving a small distance
        // to a spring back that then ends the hold.
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'does not begin when a drag takes over the animation past the end of '
      'the content',
      (WidgetTester tester) async {
        final _View view = _View(tester);
        await showNearEnd(view);
        final Future<bool> jump = view.controller.scrollToAnchor('last');
        final ScrollPosition position = view.scroll.position;
        for (
          int i = 0;
          i < 60 && position.pixels < position.maxScrollExtent + 1;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(position.outOfRange, isTrue);
        // As a scrollbar takes hold of its view, in one event.
        final Drag drag = position.drag(DragStartDetails(), () {});
        final double before = position.pixels;
        await view.land(jump);
        await view.frames();
        expect(position.pixels, before);
        drag.update(
          DragUpdateDetails(
            globalPosition: Offset.zero,
            delta: const Offset(0, 40),
            primaryDelta: 40,
          ),
        );
        expect(position.pixels, lessThan(before - 5));
        drag.cancel();
        await view.frames(60);
        // Mutation that fails this test: _beginHold holding whatever scrolls
        // past the end of the content.
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'gives way to a key pressed in any frame of a scroll past the end of '
      'the content',
      (WidgetTester tester) async {
        final List<int> ignored = <int>[];
        for (int frame = 1; frame <= 20; frame++) {
          await tester.pumpWidget(const SizedBox());
          final _View view = _View(tester);
          await showNearEnd(view);
          final Future<bool> jump = view.controller.scrollToAnchor('last');
          await tester.pump();
          await view.frames(frame);
          final double before = view.scroll.offset;
          Actions.invoke(
            tester.element(_text('Last')),
            const ScrollIntent(
              direction: AxisDirection.up,
              type: ScrollIncrementType.page,
            ),
          );
          await view.land(jump);
          await view.frames(20);
          if (view.scroll.offset > before - 300) {
            ignored.add(frame);
          }
        }
        expect(ignored, isEmpty);
        // Mutation that fails this test: _beginHold taking a scroll that
        // starts close to `sentTo` for the spring back from it.
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('gives way to a drag that starts on a view held past the end '
        'of the content', (WidgetTester tester) async {
      final _View view = _View(tester);
      await showNearEnd(view);
      await view.sentPastEnd(() => view.controller.scrollToAnchor('last'));
      final double before = view.scroll.offset;
      final TestGesture gesture = await tester.startGesture(
        const Offset(300, 200),
      );
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 60));
      await tester.pump();
      expect(view.scroll.offset, lessThan(before - 40));
      final double dragged = view.scroll.offset;
      await view.grow(340);
      expect(view.scroll.offset, dragged);
      await gesture.up();
      await view.frames(60);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('lands on an anchor moved during the scroll in a view that '
        'does not scroll itself', (WidgetTester tester) async {
      final _View view = _View(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: view.scroll,
              child: MarkdownView(
                _source(_lateBlock),
                controller: view.controller,
                scrollable: false,
                delegates: MarkdownBuilderDelegates(
                  diagramBuilder: (BuildContext _, CodeBlockNode _) =>
                      _late(view.height),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final Future<bool> jump = view.controller.scrollToAnchor('footnotes');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      view.height.value = 200;
      expect(await view.land(jump), isTrue);
      await view.frames();
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
      // Mutation that fails this test: _beginHold not scheduling the first
      // check.
    });

    testWidgets('keeps a match at the bottom of the view below a pinned '
        'header', (WidgetTester tester) async {
      final _View view = _View(tester);
      await view.showSlivers(<Widget>[
        const SliverAppBar(pinned: true, title: Text('Header')),
        view.sliver(
          const MarkdownEngine().parse(
            '${_paragraphs(30, 'Before')}$_lateBlock${'word ' * 300}goal.\n\n'
            '# End\n\n${_paragraphs(20, 'After')}',
          ),
        ),
      ]);
      final MarkdownTextMatch match = view.controller.find('goal').single;
      expect(
        await view.land(view.controller.revealMatch(match)),
        MarkdownRevealResult.matchShown,
      );
      await view.frames(20);
      final double shown = _topOf(tester, 'End');
      expect(shown, inInclusiveRange(590, 630));
      expect(_text('Before 29.'), findsOneWidget, reason: 'growth is built');
      await view.grow(200);
      expect(_topOf(tester, 'End'), closeTo(shown, 1));
      // Mutation that fails this test: _offsetShowing leaving out what the
      // header covers.
    });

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

    for (final bool match in <bool>[false, true]) {
      testWidgets('keeps ${match ? 'a match' : 'an anchor'} in an item of a '
          'list built row by row below a growing item that moves it out of '
          'the built range', (WidgetTester tester) async {
        final _View view = _View(tester);
        String items(int count) =>
            <String>[for (int i = 0; i < count; i++) '- Item $i\n'].join();
        await view.show(
          '${items(60)}- Late\n\n  ```late\n  x\n  ```\n'
          '- <a id="goal"></a>Goal\n${items(200)}',
          renderOptions: const MarkdownRenderOptions(
            virtualizeContainerItems: true,
          ),
        );
        if (match) {
          final MarkdownTextMatch goal = view.controller.find('Goal').single;
          expect(
            await view.land(view.controller.revealMatch(goal)),
            MarkdownRevealResult.matchShown,
          );
        } else {
          expect(
            await view.land(view.controller.scrollToAnchor('goal')),
            isTrue,
          );
        }
        await view.frames(20);
        final double top = _topOf(tester, 'Goal');
        await view.grow(2500);
        await view.frames(20);
        expect(_topOf(tester, 'Goal'), closeTo(top, 1));
        // Mutation that fails this test: a hold begun without the row.
      });
    }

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

    testWidgets('leaves no listener on a scroll position that outlives the '
        'controller', (WidgetTester tester) async {
      final _View view = _View(tester);
      final _CountingScroll scroll = _CountingScroll();
      addTearDown(scroll.dispose);
      const Widget rest = SliverToBoxAdapter(child: SizedBox(height: 9000));
      await view.showSlivers(<Widget>[rest], controller: scroll);
      final int before = scroll.listeners;
      final MarkdownController controller = MarkdownController();
      await view.showSlivers(<Widget>[
        SliverMarkdownDocument(
          document: const MarkdownEngine().parse(_source(_lateBlock)),
          controller: controller,
        ),
        rest,
      ], controller: scroll);
      expect(await view.land(controller.scrollToAnchor('footnotes')), isTrue);
      expect(scroll.listeners, greaterThan(before));
      await view.showSlivers(<Widget>[rest], controller: scroll);
      controller.dispose();
      expect(scroll.listeners, before);
      // Mutation that fails this test: dispose leaving the hold.
    });

    testWidgets('leaves no listener on the scroll position of a view that '
        'takes another controller', (WidgetTester tester) async {
      final _View view = _View(tester);
      final _CountingScroll scroll = _CountingScroll();
      addTearDown(scroll.dispose);
      final MarkdownController other = MarkdownController();
      addTearDown(other.dispose);
      Future<void> showWith(MarkdownController controller) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                _source(_lateBlock),
                controller: controller,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await showWith(other);
      final int before = scroll.listeners;
      final ScrollPosition position = scroll.position;
      await showWith(view.controller);
      expect(
        await view.land(view.controller.scrollToAnchor('footnotes')),
        isTrue,
      );
      expect(scroll.listeners, before + 2);
      await showWith(other);
      expect(scroll.position, same(position));
      expect(scroll.listeners, before);
      // Mutation that fails this test: detachScrollController leaving the
      // hold.
    });

    testWidgets('asks for layout reports only while it holds', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      await view.show(_source(_lateBlock));
      final _RecordingHost host = _RecordingHost();
      attachControllerHostSource(view.controller, host);
      expect(host.callback, isNull);
      expect(
        await view.land(view.controller.scrollToAnchor('footnotes')),
        isTrue,
      );
      expect(host.callback, isNotNull);
      view.scroll.jumpTo(view.scroll.offset + 50);
      expect(host.callback, isNull);
      // Mutation that fails this test: _endHold leaving the callbacks.
    });

    testWidgets('goes on in a sliver that replaces the one it was made in', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      final MarkdownDocument document = const MarkdownEngine().parse(
        _source(_lateBlock),
      );
      await view.showSlivers(<Widget>[
        view.sliver(document, key: const ValueKey<int>(1)),
      ]);
      expect(
        await view.land(view.controller.scrollToAnchor('footnotes')),
        isTrue,
      );
      await view.showSlivers(<Widget>[
        view.sliver(document, key: const ValueKey<int>(2)),
      ]);
      await view.frames(20);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
      await view.grow(200);
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
      // Mutation that fails this test: _attachHostSource asking for layout
      // reports only for visibleBlocks.
    });

    testWidgets('ends when the scroll view gets another position', (
      WidgetTester tester,
    ) async {
      final _View view = await landed(tester);
      final ScrollPosition position = view.scroll.position;
      addTearDown(tester.view.reset);
      tester.view.physicalSize = tester.view.physicalSize * 2;
      tester.view.devicePixelRatio = tester.view.devicePixelRatio * 2;
      await view.frames();
      expect(view.scroll.position, isNot(same(position)));
      expect(_topOf(tester, 'Footnotes'), closeTo(0, 1));
      await expectReleased(view, tester);
      expect(tester.takeException(), isNull);
      // Mutation that fails this test: a hold that measures its anchor in
      // another position than the one it scrolls.
    });

    testWidgets('does not follow its anchor to another block', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      String source(String first) =>
          '${_paragraphs(30, 'Before')}${first}One.\n\nTwo.\n\n'
          '<a id="goal"></a>Goal.\n\n${_paragraphs(60, 'After')}';
      await view.show(source('Zero.\n\n'));
      expect(await view.land(view.controller.scrollToAnchor('goal')), isTrue);
      final double offset = view.scroll.offset;
      await view.show(source('<a id="goal"></a>Zero.\n\n'));
      await view.frames();
      expect(view.scroll.offset, offset);
      // Mutation that fails this test: `offsetOf` in showAnchor measuring
      // whichever block the anchor resolves to.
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
      // Mutation that fails this test: no listener on `isScrollingNotifier`.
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

    /// A view whose match is scrolled to over 300 ms, a screen below the top
    /// of its own block.
    Future<(_View, Future<MarkdownRevealResult>)> revealing(
      WidgetTester tester,
    ) async {
      final _View view = _View(tester);
      await view.show(
        '${_paragraphs(30, 'Before')}$_lateBlock${'word ' * 210}\n\n# End\n\n'
        '${_paragraphs(20, 'After')}',
      );
      final Future<MarkdownRevealResult> reveal = view.controller.revealMatch(
        view.controller.find('word').last,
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
      return (view, reveal);
    }

    testWidgets('does not begin for a match once another navigation started', (
      WidgetTester tester,
    ) async {
      final (_View view, Future<MarkdownRevealResult> reveal) = await revealing(
        tester,
      );
      expect(await view.land(reveal), MarkdownRevealResult.matchShown);
      expect(view.scroll.position.isScrollingNotifier.value, isTrue);
      expect(await view.controller.scrollToAnchor('missing'), isFalse);
      await view.frames(30);
      final double offset = view.scroll.offset;
      final double end = _topOf(tester, 'End');
      expect(end, inInclusiveRange(490, 530));
      await view.grow(200);
      expect(view.scroll.offset, offset);
      // Mutation that fails this test: holdMatch not looking at the
      // navigation epoch.
    });

    testWidgets('does not begin again when the reader scrolls back to a '
        'match', (WidgetTester tester) async {
      final (_View view, Future<MarkdownRevealResult> reveal) = await revealing(
        tester,
      );
      expect(await view.land(reveal), MarkdownRevealResult.matchShown);
      await view.frames(30);
      final double offset = view.scroll.offset;
      for (final double to in <double>[offset - 60, offset]) {
        unawaited(
          view.scroll.animateTo(
            to,
            duration: const Duration(milliseconds: 50),
            curve: Curves.linear,
          ),
        );
        await view.frames(10);
        expect(view.scroll.offset, to);
      }
      await view.grow(200);
      expect(view.scroll.offset, offset);
      // Mutation that fails this test: holdMatch staying a listener after the
      // scroll it waits for.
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
