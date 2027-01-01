// A scroll to a distant place of a document lays out what the new place and
// its cache extent hold, whatever the distance: the rows passed over are
// skipped by their heights, measured or estimated. The estimates are settled
// as heights are learned, and nothing in view moves with them.
//
// Each test names the mutations that fail it.
import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/sliver_markdown_document.dart'
    show
        debugResetSliverLayoutCounters,
        debugSliverCorrections,
        debugSliverJumpStarts,
        debugSliverLayoutPasses;

/// The view is 800 x 600, the size of a test's window.
const double _viewport = 600;

/// The space below every block but the last.
const double _gap = 12;

/// A view of fenced blocks whose builder counts its calls and gives block
/// `i` the height [heightOf] gives it.
final class _View {
  _View(this.tester, this.heightOf, {this.count = 1000, this.cacheExtent}) {
    addTearDown(scroll.dispose);
    addTearDown(controller.dispose);
  }

  final WidgetTester tester;
  double Function(int block) heightOf;
  final int count;
  final double? cacheExtent;
  final ScrollController scroll = ScrollController();
  final MarkdownController controller = MarkdownController();

  /// The calls of the builder since this was last set to 0.
  int built = 0;

  double get cache => cacheExtent ?? 250;

  late final MarkdownBuilderDelegates _delegates = MarkdownBuilderDelegates(
    buildersReadPositionsLate: true,
    codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
      built++;
      final int block = int.parse(node.literal.trim().split(' ').last);
      // The height is asked for again when the width changes.
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints _) =>
            SizedBox(key: ValueKey<int>(block), height: heightOf(block)),
      );
    },
  );

  /// One fence per block.
  String get source =>
      <String>[for (int i = 0; i < count; i++) '```\nblock $i\n```']
          .join('\n\n');

  Future<void> show({
    String? text,
    double width = 800,
    double? height,
    double textScale = 1,
  }) => tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: MarkdownView(
              text ?? source,
              controller: controller,
              scrollController: scroll,
              cacheExtent: cacheExtent,
              delegates: _delegates,
            ),
          ),
        ),
      ),
    ),
  );

  /// Jumps to [offset] and lays the view out once.
  Future<void> jumpTo(double offset) async {
    built = 0;
    scroll.jumpTo(offset);
    await tester.pump();
  }

  Future<void> jumpToEnd() => jumpTo(scroll.position.maxScrollExtent);

  /// The top on the screen of every block laid out, by its number.
  Map<int, double> tops() => <int, double>{
    for (final Element element
        in find
            .byWidgetPredicate(
              (Widget widget) =>
                  widget is SizedBox && widget.key is ValueKey<int>,
              skipOffstage: false,
            )
            .evaluate())
      (element.widget.key! as ValueKey<int>).value:
          (element.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
  };

  /// The most blocks [extent] pixels can hold, a block cut by each edge
  /// included, when no block is lower than [lowest].
  static int fits(double extent, double lowest) =>
      (extent / (lowest + _gap)).ceil() + 1;

  /// Walks to the end, a viewport at a time, so that every row is measured.
  Future<void> walkToEnd() async {
    while (scroll.offset < scroll.position.maxScrollExtent) {
      await jumpTo(
        math.min(scroll.offset + _viewport, scroll.position.maxScrollExtent),
      );
    }
  }

  /// The first block the viewport shows a part of, `null` when it shows none.
  int? firstShown() {
    final List<int> shown = <int>[
      for (final MapEntry<int, double> entry in tops().entries)
        if (entry.value < _viewport && entry.value + heightOf(entry.key) > 0)
          entry.key,
    ];
    return shown.isEmpty ? null : shown.reduce(math.min);
  }

  /// Takes the view down, so that [show] starts one with nothing measured.
  Future<void> close() => tester.pumpWidget(const SizedBox());

  /// How far the blocks in both [before] and [after] moved, each by the same.
  static double moved(Map<int, double> before, Map<int, double> after) {
    final List<double> moves = <double>[
      for (final MapEntry<int, double> entry in after.entries)
        if (before[entry.key] case final double top) entry.value - top,
    ];
    expect(moves, isNotEmpty);
    for (final double move in moves) {
      expect(move, moreOrLessEquals(moves.first, epsilon: 0.01));
    }
    return moves.first;
  }

  /// Whether blocks cover the viewport from top to bottom, up to the gaps
  /// between them.
  void expectCovered() {
    final Map<int, double> tops = this.tops();
    final List<int> blocks = tops.keys.toList()..sort();
    double reached = 0;
    for (final int block in blocks) {
      final double top = tops[block]!;
      if (top > _viewport || top + heightOf(block) < 0) {
        continue;
      }
      expect(top, lessThanOrEqualTo(reached + _gap + 0.01));
      reached = top + heightOf(block);
    }
    if (reached < _viewport - _gap - 0.01) {
      expect(blocks.last, count - 1, reason: 'a hole at $reached');
    }
  }
}

/// Heights from 20 to 159, in no order.
double _varied(int block) => 20.0 + (block * 37) % 140;

/// 50 low blocks, then blocks about ten times as high.
double _growing(int block) => block < 50 ? 30 : 60.0 + (block * 53) % 340;

/// 50 low blocks, then blocks more than ten times as high.
double _leaping(int block) => block < 50 ? 20 : 250.0 + (block * 53) % 340;

/// 50 high blocks, then blocks about a tenth as high.
double _shrinking(int block) => block < 50 ? 400 : 10.0 + (block * 53) % 40;

/// A first block far higher than the 40 px of every other one.
double _tallFirst(int block) => block == 0 ? 3000 : 40;

/// Every 17th block or so 1,500 high, and the others 15 to 64.
double _mixed(int block) =>
    (block * 7919) % 17 == 0 ? 1500 : 15.0 + (block * 7919) % 50;

void main() {
  setUp(debugResetSliverLayoutCounters);

  for (final double? cacheExtent in <double?>[null, 0]) {
    group('with a cache extent of ${cacheExtent ?? 250}', () {
      // Mutation: return from the jump's start before the rule for a region
      // below the laid-out rows.
      testWidgets('a jump down builds what the new place shows, whatever the '
          'distance', (WidgetTester tester) async {
        final _View view = _View(tester, (_) => 60, cacheExtent: cacheExtent);
        await view.show();
        final int most = _View.fits(_viewport + 2 * view.cache, 60);
        for (final int viewports in <int>[1, 3, 10, 40, 100]) {
          await view.jumpTo(0);
          await view.jumpTo(viewports * _viewport);
          expect(view.built, lessThanOrEqualTo(most), reason: '$viewports');
          expect(view.scroll.offset, viewports * _viewport);
          view.expectCovered();
        }
      });

      // Mutation: leave out the rule for a region above the laid-out rows.
      testWidgets('a jump up builds what the new place shows, whatever the '
          'distance', (WidgetTester tester) async {
        final _View view = _View(tester, (_) => 60, cacheExtent: cacheExtent);
        await view.show();
        final int most = _View.fits(_viewport + 2 * view.cache, 60);
        for (final int viewports in <int>[1, 3, 10, 40, 100]) {
          await view.jumpTo(118 * _viewport);
          await view.jumpTo((118 - viewports) * _viewport);
          expect(view.built, lessThanOrEqualTo(most), reason: '$viewports');
          expect(view.scroll.offset, (118 - viewports) * _viewport);
          view.expectCovered();
        }
      });

      // Mutation: place a row by its estimate at the end too.
      testWidgets('a jump to the end of blocks of every height shows the last '
          'one at the bottom in one frame', (WidgetTester tester) async {
        final _View view = _View(tester, _varied, cacheExtent: cacheExtent);
        await view.show();
        await view.jumpToEnd();
        expect(
          view.built,
          lessThanOrEqualTo(_View.fits(_viewport + view.cache, 20)),
        );
        expect(
          view.tops()[999]! + _varied(999),
          moreOrLessEquals(_viewport, epsilon: 0.01),
        );
        expect(
          view.scroll.offset,
          moreOrLessEquals(view.scroll.position.maxScrollExtent),
        );
        view.expectCovered();
      });

      // Mutation: place the last row by the mean height, and not by its own.
      testWidgets('a jump to the end builds the last block alone when it fills '
          'the region', (WidgetTester tester) async {
        final _View view = _View(
          tester,
          (int block) => block < 999 ? 60 : 5000,
          cacheExtent: cacheExtent,
        );
        await view.show();
        await view.jumpToEnd();
        expect(view.built, 1);
        expect(
          view.tops()[999]! + 5000,
          moreOrLessEquals(_viewport, epsilon: 0.01),
        );
      });

      // Mutations: leave the rows where they are when they run out before the
      // estimated end, inside the region (20) or, with no cache extent,
      // before it (1).
      for (final (double last, double fromEnd) in <(double, double)>[
        (20, 10),
        (1, 2),
      ]) {
        testWidgets('a jump to just before the end leaves no hole when the '
            'last blocks are $last high', (WidgetTester tester) async {
          final _View view = _View(
            tester,
            (int block) => block < 940 ? 100 : last,
            cacheExtent: cacheExtent,
          );
          await view.show();
          await view.jumpTo(
            view.scroll.position.maxScrollExtent - view.cache - fromEnd,
          );
          expect(
            view.built,
            lessThanOrEqualTo(_View.fits(_viewport + 2 * view.cache, last) + 2),
          );
          final int lowest = view.tops().keys.reduce(math.max);
          expect(lowest, greaterThanOrEqualTo(998));
          expect(
            view.tops()[lowest]! + last,
            greaterThanOrEqualTo(_viewport - _gap - 0.01),
          );
          view.expectCovered();
        });
      }

      // Mutations: move rows that run out to the estimated end, and not to the
      // bottom of the view; take a region that reaches the end for a view
      // that does.
      for (final (String name, double Function(int) heights, double lowest)
          in <(String, double Function(int), double)>[
            ('50 high first ones', _shrinking, 10),
            ('one tall first one', _tallFirst, 40),
          ]) {
        testWidgets('the further down a jump goes toward the end, the further '
            'down is what it shows, under $name', (WidgetTester tester) async {
          final _View view = _View(tester, heights, cacheExtent: cacheExtent);
          int shown = 0;
          for (final double part in <double>[
            0.9, 0.93, 0.95, 0.96, 0.97, 0.98, 0.985, //
            0.99, 0.992, 0.994, 0.996, 0.998, 0.999, //
            // So near that the region reaches the end, and the view does not.
            1 - 1e-4, 1,
          ]) {
            await view.close();
            await view.show();
            await view.jumpTo(view.scroll.position.maxScrollExtent * part);
            expect(
              view.built,
              lessThanOrEqualTo(_View.fits(_viewport + 2 * view.cache, lowest)),
              reason: '$part',
            );
            expect(view.firstShown(), isNotNull, reason: '$part');
            expect(
              view.firstShown(),
              greaterThanOrEqualTo(shown),
              reason: '$part',
            );
            expect(
              view.scroll.offset,
              lessThanOrEqualTo(view.scroll.position.maxScrollExtent + 0.01),
            );
            shown = view.firstShown()!;
            view.expectCovered();
          }
          expect(
            view.tops()[999]! + heights(999),
            moreOrLessEquals(_viewport, epsilon: 0.01),
          );
        });
      }

      // Mutations: place an unmeasured row that holds the start of the region
      // at its estimated top, in a jump down and in one up.
      for (final double first in <double>[3000, 30000]) {
        testWidgets('a jump over blocks estimated far too high by a first one '
            'of $first builds what the new place shows', (
          WidgetTester tester,
        ) async {
          final _View view = _View(
            tester,
            (int block) => block == 0 ? first : 40,
            cacheExtent: cacheExtent,
          );
          final int most = _View.fits(_viewport + 2 * view.cache, 40);
          for (final double part in <double>[0.3, 0.5]) {
            await view.close();
            await view.show();
            final double offset = view.scroll.position.maxScrollExtent * part;
            await view.jumpTo(offset);
            expect(view.built, lessThanOrEqualTo(most));
            expect(view.scroll.offset, offset);
            view.expectCovered();
            expect(view.firstShown(), isNotNull);

            // Up, while the blocks above still count as high.
            await view.jumpTo(offset / 2);
            expect(view.built, lessThanOrEqualTo(most));
            expect(view.scroll.offset, offset / 2);
            view.expectCovered();
            expect(view.firstShown(), isNotNull);
          }
        });
      }

      // Mutation: take the end for reached only by the height the view has now.
      testWidgets('a jump to the end in the frame in which the view gets lower '
          'keeps the end', (WidgetTester tester) async {
        final _View view = _View(tester, _shrinking, cacheExtent: cacheExtent);
        await view.show();
        final double end = view.scroll.position.maxScrollExtent;
        view.scroll.jumpTo(end);
        await view.show(height: _viewport - 4);
        expect(view.scroll.offset, end);
        expect(view.scroll.position.maxScrollExtent, moreOrLessEquals(end + 4));
        expect(
          view.tops()[999]! + _shrinking(999),
          moreOrLessEquals(_viewport, epsilon: 0.01),
        );
      });

      // Mutation: ask for the end only of a region below the laid-out rows.
      testWidgets('a jump to the end of a document that is higher than '
          'estimated shows the last block from just over a viewport away', (
        WidgetTester tester,
      ) async {
        final _View view = _View(
          tester,
          (int block) => block < 50 ? 12 : 700,
          count: 60,
          cacheExtent: cacheExtent,
        );
        await view.show();
        final double end = view.scroll.position.maxScrollExtent;
        expect(end, lessThan(2 * _viewport));
        await view.jumpTo(end);
        expect(view.scroll.offset, end);
        expect(view.scroll.position.maxScrollExtent, moreOrLessEquals(end));
        expect(
          view.tops()[59]! + 700,
          moreOrLessEquals(_viewport, epsilon: 0.01),
        );
      });

      // Mutation: leave out the rule for a scroll offset of 0.
      testWidgets('a jump to 0 from just below it shows row 0 when the blocks '
          'above are higher than estimated', (WidgetTester tester) async {
        final _View view = _View(tester, _shrinking, cacheExtent: cacheExtent);
        await view.show();
        await view.jumpToEnd();
        // Drops the heights, those of the high first blocks too.
        await view.show(width: 700);
        await tester.pumpAndSettle();
        await view.jumpTo(300 + view.cache);
        expect(view.tops()[0], isNull);
        await view.jumpTo(0);
        expect(view.scroll.offset, 0);
        expect(view.tops()[0], 0);
        view.expectCovered();
      });

      // Mutation: place the row that holds the top of the view, and not the
      // start of the cache region (no difference with no cache extent).
      testWidgets('a jump to near the start keeps its offset when the blocks '
          'above are higher than estimated', (WidgetTester tester) async {
        final _View view = _View(tester, _shrinking, cacheExtent: cacheExtent);
        await view.show();
        await view.jumpToEnd();
        await view.show(width: 700);
        await tester.pumpAndSettle();
        await view.jumpTo(150 + view.cache);
        expect(view.scroll.offset, 150 + view.cache);
        view.expectCovered();
      });

      // Mutation: leave out the rules for a scroll offset of 0 and for a
      // region above the laid-out rows.
      for (final double Function(int) heights in <double Function(int)>[
        _growing,
        _shrinking,
      ]) {
        final String name = heights == _growing ? 'low' : 'high';
        testWidgets('a jump to 0 past unmeasured blocks shows the $name first '
            'ones at the top', (WidgetTester tester) async {
          final _View view = _View(tester, heights, cacheExtent: cacheExtent);
          await view.show();
          for (final double from in <double>[1, 0.5]) {
            await view.jumpTo(view.scroll.position.maxScrollExtent * from);
            await view.jumpTo(0);
            expect(
              view.built,
              lessThanOrEqualTo(_View.fits(_viewport + view.cache, 10)),
            );
            expect(view.tops()[0], 0);
            expect(view.scroll.offset, 0);
            view.expectCovered();
          }
        });

        // Mutations: correct by the whole scroll offset where row 0 is
        // reached; correct by what one row lacks where the room above runs
        // out.
        testWidgets('a scroll up from the end to $name first blocks moves what '
            'is in view by each step', (WidgetTester tester) async {
          final _View view = _View(tester, heights, cacheExtent: cacheExtent);
          await view.show();
          await view.jumpToEnd();
          Map<int, double> before = view.tops();
          int frames = 0;
          int corrected = 0;
          while (view.scroll.offset > 0) {
            expect(++frames, lessThan(4000));
            final double step = math.min(100, view.scroll.offset);
            debugResetSliverLayoutCounters();
            await view.jumpTo(view.scroll.offset - step);
            expect(view.built, lessThanOrEqualTo(100 / 22 + 1));
            expect(debugSliverLayoutPasses, lessThanOrEqualTo(4));
            corrected += debugSliverCorrections == 0 ? 0 : 1;
            final Map<int, double> after = view.tops();
            // With no cache extent the step that asks for 0 is also the first
            // to lay out the rows above, and the start of the document wins.
            if (view.scroll.offset > 0 || view.cache > 0) {
              expect(
                _View.moved(before, after),
                moreOrLessEquals(step, epsilon: 0.5),
              );
            }
            before = after;
          }
          expect(before[0], 0);
          expect(corrected, lessThan(frames / 10));
          view.expectCovered();
        });
      }

      // Mutation: place a row by the mean above the laid-out rows too, and
      // not by what the rows there are taken to be.
      testWidgets('a jump back over unmeasured blocks counts them as the jump '
          'over them did', (WidgetTester tester) async {
        final _View view = _View(tester, _leaping, cacheExtent: cacheExtent);
        await view.show();
        await view.jumpToEnd();
        // Before the estimate is settled: 32 px a block, and about 250 blocks.
        await view.jumpTo(view.scroll.offset - 8000);
        expect(view.tops().keys.reduce(math.min), inInclusiveRange(700, 760));
      });

      // Mutation: leave out the rule for a region above the laid-out rows,
      // which then corrects the offset on the way up.
      testWidgets('300 jumps leave the offset as asked, in one pass each', (
        WidgetTester tester,
      ) async {
        final _View view = _View(tester, _growing, cacheExtent: cacheExtent);
        await view.show();
        final math.Random random = math.Random(7);
        for (int i = 0; i < 300; i++) {
          final double offset =
              random.nextDouble() * view.scroll.position.maxScrollExtent;
          final bool leaps = (offset - view.scroll.offset).abs() > 1200;
          debugResetSliverLayoutCounters();
          await view.jumpTo(offset);
          if (leaps) {
            expect(view.scroll.offset, offset);
            expect(debugSliverLayoutPasses, 1);
          }
          view.expectCovered();
        }
      });
    });
  }

  group('at rest after a badly estimated jump', () {
    // Mutations: ask for the correction while the position scrolls, which
    // lays the view out in every frame; correct without waiting for the
    // position to rest.
    testWidgets('the offset is settled once, and nothing in view moves', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester, _leaping);
      await view.show();
      final double estimated = view.scroll.position.maxScrollExtent;
      view.scroll.jumpTo(estimated);
      final Drag drag = view.scroll.position.drag(DragStartDetails(), () {});
      await tester.pump();
      debugResetSliverLayoutCounters();
      for (int i = 0; i < 3; i++) {
        await tester.pump();
      }
      final Map<int, double> before = view.tops();
      expect(debugSliverCorrections, 0);
      expect(debugSliverLayoutPasses, 0);
      expect(view.scroll.offset, estimated);

      drag.cancel();
      for (int i = 0; i < 5; i++) {
        await tester.pump();
      }
      expect(debugSliverCorrections, 1);
      expect(_View.moved(before, view.tops()), moreOrLessEquals(0));
      expect(view.scroll.offset, greaterThan(1.5 * estimated));
      expect(
        view.scroll.offset,
        moreOrLessEquals(view.scroll.position.maxScrollExtent, epsilon: 0.01),
      );
    });

    // Mutation: settle the estimate in a layout that has no measured height.
    testWidgets('a width that changes in the frame of the correction puts it '
        'off until heights are measured', (WidgetTester tester) async {
      final _View view = _View(tester, _leaping);
      await view.show();
      await view.jumpToEnd();
      final double jumpedTo = view.scroll.offset;
      await view.show(width: 700);
      expect(view.scroll.offset, jumpedTo);
      final Map<int, double> before = view.tops();
      await tester.pumpAndSettle();
      expect(debugSliverCorrections, 1);
      expect(_View.moved(before, view.tops()), moreOrLessEquals(0));
      expect(view.scroll.offset, greaterThan(300 * 1000));
    });

    // Mutation: settle the estimate in a layout whose blocks are not those
    // last laid out.
    for (final (String name, double Function(int) heights, int count)
        in <(String, double Function(int), int)>[
          ('1,000 blocks', _mixed, 1000),
          ('60 blocks', _mixed, 60),
          ('50 low blocks, then high ones', (int b) => b < 50 ? 30 : 400, 200),
        ]) {
      testWidgets('a block removed above in the frame of the correction moves '
          'nothing in view, over $name', (WidgetTester tester) async {
        final _View view = _View(tester, heights, count: count);
        await view.show();
        await view.jumpToEnd();
        final Map<int, double> before = view.tops();
        final String text = view.source.replaceFirst(
          '```\nblock 35\n```\n\n',
          '',
        );
        await view.show(text: text);
        for (int i = 0; i < 20; i++) {
          expect(_View.moved(before, view.tops()), moreOrLessEquals(0));
          expect(view.firstShown(), isNotNull);
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(
          view.scroll.offset,
          moreOrLessEquals(view.scroll.position.maxScrollExtent, epsilon: 0.01),
        );
      });
    }

    // Mutations: correct the offset where the room above runs out while the
    // animation runs; leave the rows where they are at rest.
    for (final double to in <double>[0, 40, 500]) {
      testWidgets('an animation to $to moves the view by its own steps where '
          'the blocks above need more room than they have', (
        WidgetTester tester,
      ) async {
        for (double from = 1500; from <= 1900; from += 20) {
          final _View view = _View(tester, _shrinking);
          await view.close();
          await view.show();
          await view.jumpToEnd();
          await tester.pumpAndSettle();
          await view.jumpTo(from);
          await tester.pumpAndSettle();
          Map<int, double> before = view.tops();
          double offset = view.scroll.offset;
          debugResetSliverLayoutCounters();
          unawaited(
            view.scroll.animateTo(
              to,
              duration: const Duration(milliseconds: 100),
              curve: Curves.linear,
            ),
          );
          await tester.pump();
          while (view.scroll.position.isScrollingNotifier.value) {
            await tester.pump(const Duration(milliseconds: 16));
            final Map<int, double> after = view.tops();
            final bool rests = !view.scroll.position.isScrollingNotifier.value;
            if (!rests) {
              expect(debugSliverCorrections, 0, reason: '$from');
            }
            // At 0 the start of the document wins. At rest the offset is
            // settled, and the rows have moved by the last step all the same.
            final double reached = rests ? to : view.scroll.offset;
            if (reached > 0) {
              expect(
                _View.moved(before, after),
                moreOrLessEquals(offset - reached, epsilon: 0.5),
                reason: '$from',
              );
            }
            view.expectCovered();
            before = after;
            offset = view.scroll.offset;
          }
          await tester.pumpAndSettle();
          if (to == 0) {
            expect(view.scroll.offset, 0);
            expect(view.tops()[0], 0);
          } else {
            expect(_View.moved(before, view.tops()), moreOrLessEquals(0));
            // The blocks above have their room again.
            final Map<int, double> tops = view.tops();
            expect(
              view.scroll.offset + tops[tops.keys.reduce(math.min)]!,
              greaterThan(-0.01),
            );
          }
        }
      });
    }

    // Mutation: leave out the check, in the layout that would correct the
    // offset, that the position still rests.
    testWidgets('an animation that starts first keeps its distance', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester, _leaping);
      await view.show();
      await view.jumpToEnd();
      final Map<int, double> before = view.tops();
      unawaited(
        view.scroll.animateTo(
          view.scroll.offset - 480,
          duration: const Duration(milliseconds: 100),
          curve: Curves.linear,
        ),
      );
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(debugSliverCorrections, 0);
      }
      await tester.pumpAndSettle();
      expect(debugSliverCorrections, 1);
      expect(
        _View.moved(before, view.tops()),
        moreOrLessEquals(480, epsilon: 0.5),
      );
    });

    // Mutation: correct while the animation runs.
    //
    // With 580 a page reaches row 0 above the view and goes on.
    for (final double distance in <double>[480, 580]) {
      testWidgets('animated pages of $distance from the end to the start each '
          'move the view by a page', (WidgetTester tester) async {
        final _View view = _View(tester, _growing);
        await view.show();
        await view.jumpToEnd();
        await tester.pump();
        int pages = 0;
        while (view.scroll.offset > 0) {
          expect(++pages, lessThan(1000));
          final double page = math.min(distance, view.scroll.offset);
          final Map<int, double> before = view.tops();
          unawaited(
            view.scroll.animateTo(
              view.scroll.offset - page,
              duration: const Duration(milliseconds: 100),
              curve: Curves.easeInOut,
            ),
          );
          for (int i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            view.expectCovered();
          }
          await tester.pump();
          // The last page ends where row 0 comes into view.
          if ((view.tops()[0] ?? -1) < -0.5) {
            expect(
              _View.moved(before, view.tops()),
              moreOrLessEquals(page, epsilon: 0.5),
              reason: 'page $pages',
            );
          }
        }
        expect(view.tops()[0], 0);
      });
    }
  });

  group('heights over an edit', () {
    String edited(_View view, int block) =>
        view.source.replaceFirst('block $block\n', 'new block $block\n');

    // Mutation: drop every height when the blocks change.
    testWidgets('an edit above and one below leave the rows above measured', (
      WidgetTester tester,
    ) async {
      final _View view = _View(
        tester,
        (int block) => block < 100 ? 30 : 400,
        count: 200,
      );
      await view.show();
      await view.walkToEnd();
      await view.jumpTo(view.scroll.offset * 0.7);
      final Map<int, double> before = view.tops();
      await view.show(text: edited(view, 3));
      await view.show(text: '${edited(view, 3)}\n\n```\nblock 200\n```');
      expect(_View.moved(before, view.tops()), 0);
      debugResetSliverLayoutCounters();
      while (view.scroll.offset > 0) {
        final Map<int, double> before = view.tops();
        final double step = math.min(100, view.scroll.offset);
        await view.jumpTo(view.scroll.offset - step);
        expect(_View.moved(before, view.tops()), moreOrLessEquals(step));
        // At rest, when an estimate that is off is settled.
        await tester.pump();
      }
      expect(debugSliverCorrections, 0);
    });

    // Mutation: keep the height of the row before the changed ones.
    testWidgets('the changed row and the one before it are measured again', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester, _varied, count: 200);
      await view.show();
      await view.walkToEnd();
      await view.jumpTo(0);
      double rowOf(int block) => _varied(block) + (block == 199 ? 0 : _gap);
      final double all = <double>[for (int i = 0; i < 200; i++) rowOf(i)]
          .reduce((double a, double b) => a + b);
      expect(
        view.scroll.position.maxScrollExtent,
        moreOrLessEquals(all - _viewport, epsilon: 0.01),
      );
      await view.show(text: edited(view, 150));
      final double measured = all - rowOf(149) - rowOf(150);
      expect(
        view.scroll.position.maxScrollExtent,
        moreOrLessEquals(
          measured + 2 * measured / 198 - _viewport,
          epsilon: 0.01,
        ),
      );
    });

    // Mutation: start every layout at a row placed by height.
    testWidgets('appends and edits start no jump and build what changed', (
      WidgetTester tester,
    ) async {
      final _View view = _View(tester, (_) => 60, count: 20);
      await view.show();
      String text = view.source;
      for (int i = 0; i < 20; i++) {
        text = '$text\n\n```\nblock ${20 + i}\n```';
        view.built = 0;
        await view.show(text: text);
        expect(view.built, lessThanOrEqualTo(1));
      }
      for (int i = 0; i < 20; i++) {
        text = i.isEven
            ? text.replaceFirst('block 2\n', 'new block 2\n')
            : text.replaceFirst('new block 2\n', 'block 2\n');
        view.built = 0;
        await view.show(text: text);
        expect(view.built, lessThanOrEqualTo(1));
      }
      expect(debugSliverJumpStarts, 0);
      expect(debugSliverCorrections, 0);
    });
  });

  // The settled part of a stream is such a document, with the part still
  // arriving after it.
  //
  // Mutation: start a jump in a layout whose region begins where the last
  // one's did.
  testWidgets('blocks added above a view that stands still past the document '
      'are measured, not estimated', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
        final int block = int.parse(node.literal.trim().split(' ').last);
        return SizedBox(height: block < 20 ? 60 : 300);
      },
    );
    // The blocks that stay keep their identity, as in a stream.
    const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
    IncrementalParseResult? parsed;
    Future<void> show(int count) {
      parsed = parser.parseIncremental(
        <String>[for (int i = 0; i < count; i++) '```\nblock $i\n```']
            .join('\n\n'),
        previousResult: parsed,
      );
      return tester.pumpWidget(
        MaterialApp(
          home: CustomScrollView(
            controller: scroll,
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: parsed!.document,
                delegates: delegates,
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 3000)),
            ],
          ),
        ),
      );
    }

    await show(20);
    for (int i = 0; i < 4; i++) {
      scroll.jumpTo(scroll.offset + 600);
      await tester.pump();
    }
    final double before = scroll.position.maxScrollExtent;
    expect(before, moreOrLessEquals(20 * 72 - _gap + 3000 - _viewport));
    debugResetSliverLayoutCounters();
    await show(22);
    expect(
      scroll.position.maxScrollExtent,
      moreOrLessEquals(before + 2 * (300 + _gap)),
    );
    expect(debugSliverJumpStarts, 0);
  });

  // Mutations: keep the heights when the width changes, and when the render
  // context does.
  testWidgets('the width and the text scale change what the heights are '
      'estimated from, and the ends stay exact', (WidgetTester tester) async {
    double height = 60;
    final _View view = _View(tester, (_) => height);
    await view.show();
    await view.jumpTo(40000);
    for (final (double width, double textScale, double next)
        in <(double, double, double)>[(500, 1, 180), (500, 2, 30)]) {
      height = next;
      await view.show(width: width, textScale: textScale);
      final Map<int, double> tops = view.tops();
      final int last = tops.keys.reduce(math.max);
      expect(last, lessThan(990));
      expect(
        view.scroll.position.maxScrollExtent,
        moreOrLessEquals(
          view.scroll.offset +
              tops[last]! +
              (1000 - last) * (height + _gap) -
              _viewport,
          epsilon: 0.01,
        ),
      );
      final int most = _View.fits(_viewport + view.cache, height);
      await view.jumpToEnd();
      expect(view.built, lessThanOrEqualTo(most));
      expect(
        view.tops()[999]! + height,
        moreOrLessEquals(_viewport, epsilon: 0.01),
      );
      await view.jumpTo(0);
      expect(view.built, lessThanOrEqualTo(most));
      expect(view.tops()[0], 0);
      view.expectCovered();
      await view.jumpTo(20000);
      expect(tester.takeException(), isNull);
    }
  });

  // Mutations: leave the kept rows where they were laid out; place them a
  // frame later.
  testWidgets('a row kept for its selection is placed by the heights learned '
      'since', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final String source = <String>[
      for (int i = 0; i < 400; i++)
        'P$i ${'word ' * (i < 30 ? 3 : 20 + (i * 53) % 150)}',
    ].join('\n\n');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MarkdownView(source, scrollController: scroll)),
      ),
    );
    scroll.jumpTo(scroll.position.maxScrollExtent * 0.9);
    await tester.pumpAndSettle();
    final TestGesture gesture = await tester.startGesture(
      const Offset(60, 200),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(const Offset(300, 220));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    /// The kept rows and the end of the laid-out ones.
    (Map<int, double>, int, double) rows() {
      final RenderSliverMultiBoxAdaptor sliver = tester.allRenderObjects
          .whereType<RenderSliverMultiBoxAdaptor>()
          .first;
      final Map<int, double> kept = <int, double>{};
      sliver.visitChildren((RenderObject child) {
        final SliverMultiBoxAdaptorParentData data =
            child.parentData! as SliverMultiBoxAdaptorParentData;
        if (data.keptAlive) {
          kept[data.index!] = data.layoutOffset!;
        }
      });
      final RenderBox last = sliver.lastChild!;
      return (
        kept,
        sliver.indexOf(last),
        sliver.childScrollOffset(last)! + last.size.height,
      );
    }

    scroll.jumpTo(0);
    await tester.pump();
    final int selected = rows().$1.keys.single;
    final double placedAtStart = rows().$1[selected]!;
    while (rows().$2 < selected - 40) {
      scroll.jumpTo(scroll.offset + 300);
      (Map<int, double>, int, double)? inFrame;
      tester.binding.addPostFrameCallback((_) => inFrame = rows());
      await tester.pump();
      final (Map<int, double> kept, int last, double end) = inFrame!;
      if (last < selected) {
        expect(kept[selected], greaterThanOrEqualTo(end));
        // In the frame itself, which is when a selection reads it.
        expect(kept[selected], rows().$1[selected]);
      }
    }
    expect(rows().$1[selected], greaterThan(1.5 * placedAtStart));
  });

  group('between other slivers', () {
    for (final bool padded in <bool>[false, true]) {
      // Mutation: leave out the rule for a region below the laid-out rows.
      testWidgets(
        'jumps past and into a document ${padded ? 'with a padding ' : ''}'
        'leave the slivers around it in place',
        (WidgetTester tester) async {
          final ScrollController scroll = ScrollController();
          addTearDown(scroll.dispose);
          int built = 0;
          const Key head = ValueKey<String>('head');
          const Key foot = ValueKey<String>('foot');
          final MarkdownDocument document = const MarkdownEngine().parse(
            <String>[for (int i = 0; i < 1000; i++) '```\nblock $i\n```']
                .join('\n\n'),
          );
          final Widget sliver = SliverMarkdownDocument(
            document: document,
            padding: padded ? const EdgeInsets.all(20) : null,
            delegates: MarkdownBuilderDelegates(
              codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
                built++;
                final int block = int.parse(
                  node.literal.trim().split(' ').last,
                );
                return SizedBox(
                  key: ValueKey<int>(block),
                  height: _growing(block),
                );
              },
            ),
          );
          await tester.pumpWidget(
            MaterialApp(
              home: CustomScrollView(
                controller: scroll,
                slivers: <Widget>[
                  const SliverToBoxAdapter(
                    key: head,
                    child: SizedBox(height: 3000, child: Placeholder()),
                  ),
                  sliver,
                  const SliverToBoxAdapter(
                    child: SizedBox(key: foot, height: 3000),
                  ),
                ],
              ),
            ),
          );
          // Lays out the first rows.
          scroll.jumpTo(3000);
          await tester.pump();
          built = 0;
          final double end = scroll.position.maxScrollExtent;
          scroll.jumpTo(end);
          await tester.pump();
          expect(built, lessThanOrEqualTo(1));
          expect(scroll.offset, end);
          expect(scroll.position.maxScrollExtent, moreOrLessEquals(end));
          expect(
            tester.getBottomLeft(find.byKey(foot)).dy,
            moreOrLessEquals(600),
          );

          // Up to the document, whose last block then ends where the sliver
          // after it starts.
          scroll.jumpTo(end - 2700);
          await tester.pump();
          expect(
            tester.getTopLeft(find.byKey(foot)).dy,
            moreOrLessEquals(
              tester.getBottomLeft(find.byKey(const ValueKey<int>(999))).dy +
                  (padded ? 20 : 0),
              epsilon: 0.01,
            ),
          );

          // Over the document at once: the one before it has not moved.
          built = 0;
          scroll.jumpTo(2600);
          await tester.pump();
          expect(built, lessThanOrEqualTo(_View.fits(_viewport, 30)));
          expect(
            tester.getTopLeft(find.byKey(const ValueKey<int>(0))).dy,
            moreOrLessEquals(padded ? 420 : 400),
          );
          expect(scroll.offset, 2600);
          expect(tester.takeException(), isNull);
        },
      );
    }

    // Mutation: share the offsets of the last layout between slivers.
    testWidgets('two views of one document jump on their own', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument document = const MarkdownEngine().parse(
        <String>[for (int i = 0; i < 1000; i++) 'Line $i.'].join('\n\n'),
      );
      final List<ScrollController> scrolls = <ScrollController>[
        ScrollController(),
        ScrollController(),
      ];
      for (final ScrollController scroll in scrolls) {
        addTearDown(scroll.dispose);
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Row(
            children: <Widget>[
              for (final ScrollController scroll in scrolls)
                Expanded(
                  child: MarkdownView.document(
                    document: document,
                    scrollController: scroll,
                  ),
                ),
            ],
          ),
        ),
      );
      scrolls.first.jumpTo(scrolls.first.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Line 999.'), findsOneWidget);
      expect(find.text('Line 0.'), findsOneWidget);
      expect(scrolls.last.offset, 0);
      expect(debugSliverJumpStarts, 1);

      // To where the other view is.
      scrolls.last.jumpTo(scrolls.first.offset);
      await tester.pumpAndSettle();
      expect(find.text('Line 999.'), findsNWidgets(2));
      expect(debugSliverJumpStarts, 2);
    });
  });

  group('jumps of the controller over 1,000 blocks', () {
    /// A heading before every tenth fence.
    String sourceOf() => <String>[
      for (int i = 0; i < 1000; i++) ...<String>[
        if (i % 10 == 0) '## Part $i',
        '```\nblock $i\n```',
      ],
    ].join('\n\n');

    // Mutation: leave out the rule for a region below the laid-out rows.
    testWidgets('a heading, its line and its place are reached with few '
        'builds', (WidgetTester tester) async {
      final _View view = _View(tester, _growing);
      await view.show(text: sourceOf());
      final math.Random random = math.Random(3);
      for (int i = 0; i < 20; i++) {
        final int part = 10 * random.nextInt(97);
        final MarkdownReadingPlace place = MarkdownReadingPlace(
          blockIndex: part ~/ 10 * 11,
        );
        for (final Future<Object?> Function() jump
            in <Future<Object?> Function()>[
              () => view.controller.scrollToAnchor(
                'part-$part',
                duration: Duration.zero,
              ),
              () => view.controller.scrollToLine(
                view.controller.document.outline[part ~/ 10].line,
                duration: Duration.zero,
              ),
              () => view.controller.jumpToPlace(place, duration: Duration.zero),
            ]) {
          await view.jumpTo(random.nextDouble() * 30000);
          await tester.pump();
          view.built = 0;
          bool done = false;
          unawaited(jump().whenComplete(() => done = true));
          int frames = 0;
          await tester.idle();
          while (!done) {
            expect(++frames, lessThan(16));
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pump();
          expect(
            view.built,
            lessThanOrEqualTo((frames + 1) * _View.fits(1100, 30)),
          );
          expect(
            tester.getTopLeft(find.text('Part $part')).dy,
            moreOrLessEquals(0, epsilon: 0.5),
          );
        }
      }
    });

    // Mutations: step to a block that is not laid out by the offsets of the
    // laid-out ones alone, which are estimates of their own in every frame.
    for (final (String name, double Function(int) heights)
        in <(String, double Function(int))>[
          ('a tall first block', _tallFirst),
          ('blocks of mixed heights', _mixed),
        ]) {
      for (final double from in <double>[0, 0.5, 1]) {
        testWidgets('every heading is reached from $from of the extent, over '
            '$name', (WidgetTester tester) async {
          final _View view = _View(tester, heights);
          final String source = sourceOf();
          for (int part = 0; part < 1000; part += 10) {
            final int kind = part ~/ 10 % 3;
            await view.close();
            await view.show(text: source);
            await view.jumpTo(view.scroll.position.maxScrollExtent * from);
            await tester.pump();
            bool? reached;
            unawaited(
              switch (kind) {
                0 => view.controller.scrollToAnchor(
                  'part-$part',
                  duration: Duration.zero,
                ),
                1 => view.controller.scrollToLine(
                  view.controller.document.outline[part ~/ 10].line,
                  duration: Duration.zero,
                ),
                _ => view.controller.jumpToPlace(
                  MarkdownReadingPlace(blockIndex: part ~/ 10 * 11),
                ),
              }.then((bool value) => reached = value),
            );
            int frames = 0;
            await tester.idle();
            while (reached == null) {
              expect(
                ++frames,
                lessThanOrEqualTo(kind == 0 ? 1 : 2),
                reason: '$part',
              );
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(reached, isTrue, reason: '$part');
            for (int i = 0; i < 3; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            final double top = tester.getTopLeft(find.text('Part $part')).dy;
            final double end = view.scroll.position.maxScrollExtent;
            if (view.scroll.offset < end - 0.5) {
              expect(top, moreOrLessEquals(0, epsilon: 0.5), reason: '$part');
            } else {
              expect(top, inInclusiveRange(-0.5, _viewport), reason: '$part');
            }
          }
        });
      }
    }

    // Mutation: put row 0 at 0 without a correction when the jump to the
    // heading reaches it, as in a jump to an offset.
    testWidgets('a heading below blocks far lower than estimated is reached in '
        'one frame', (WidgetTester tester) async {
      final _View view = _View(tester, (int block) => block < 50 ? 1 : 400);
      await view.show(text: sourceOf());
      await view.jumpToEnd();
      // Drops the heights of the low blocks.
      await view.show(text: sourceOf(), width: 700);
      await tester.pumpAndSettle();
      bool? reached;
      unawaited(
        view.controller
            .scrollToAnchor('part-10', duration: Duration.zero)
            .then((bool value) => reached = value),
      );
      await tester.pump();
      expect(reached, isTrue);
      expect(
        tester.getTopLeft(find.text('Part 10')).dy,
        moreOrLessEquals(0, epsilon: 0.5),
      );
    });

    // Mutation: leave the locked offset as it was when the held target is
    // found in place.
    testWidgets('a place reached by a jump stays the reading place when the '
        'offset is settled at rest', (WidgetTester tester) async {
      final _View view = _View(
        tester,
        (int block) => switch (block) {
          < 50 => 20,
          < 999 => 800,
          _ => 300,
        },
      );
      await view.show(text: sourceOf());
      // The document ends before this block is at the top of the view, where
      // another block is then, so only the jump tells that it is the place.
      const MarkdownReadingPlace place = MarkdownReadingPlace(blockIndex: 1099);
      unawaited(view.controller.jumpToPlace(place, duration: Duration.zero));
      double? jumpedTo;
      for (int i = 0; i < 20; i++) {
        final int corrections = debugSliverCorrections;
        final double offset = view.scroll.offset;
        await tester.pump();
        if (debugSliverCorrections > corrections) {
          jumpedTo = offset;
        }
      }
      expect(jumpedTo, isNotNull);
      expect(view.scroll.offset, isNot(moreOrLessEquals(jumpedTo!)));
      final MarkdownReadingPlace reached = view.controller.readingPlace;
      // What tells every listener of the position where it is.
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      view.scroll.position.notifyListeners();
      await tester.pump();
      expect(reached.blockIndex, 1099);
      expect(view.controller.readingPlace, reached);
    });
  });
}
