import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart';

import 'support/top_level_block.dart';

const Size _viewport = Size(600.0, 300.0);

String _tallDocument({int blocks = 120}) {
  final StringBuffer buffer = StringBuffer('# Title\n\n');
  buffer.writeln('```text');
  for (int i = 0; i < 36; i++) {
    buffer.writeln('code line $i');
  }
  buffer.writeln('```\n');
  for (int i = 2; i < blocks; i++) {
    if (i == 115) {
      buffer.writeln('```text');
      for (int j = 0; j < 12; j++) {
        buffer.writeln('tail line $j');
      }
      buffer.writeln('```\n');
    } else if (i % 7 == 0) {
      buffer.writeln('```text\na\nb\nc\n```\n');
    } else {
      buffer.writeln('Paragraph $i text.\n');
    }
  }
  return buffer.toString();
}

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

/// Scroll-offset top and height of the mounted top-level [block].
({double top, double height}) _blockExtent(
  WidgetTester tester,
  MarkdownBlockNode block,
) {
  final RenderBox box = tester.renderObject<RenderBox>(
    findTopLevelBlock(block),
  );
  final RenderAbstractViewport viewport = RenderAbstractViewport.of(box);
  return (
    top: viewport.getOffsetToReveal(box, 0.0).offset,
    height: box.size.height,
  );
}

Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle();

enum _Host { view, sliver, columnInScrollView }

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('jumpToPlace restores the offset fraction', () {
    for (final _Host host in _Host.values) {
      testWidgets('round trip of a mid-block place on $host', (
        WidgetTester tester,
      ) async {
        final MarkdownDocument doc = engine.parse(_tallDocument());
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final Widget content = switch (host) {
          _Host.view => MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
          ),
          _Host.sliver => CustomScrollView(
            controller: scroll,
            slivers: <Widget>[
              SliverMarkdownDocument(document: doc, controller: controller),
            ],
          ),
          _Host.columnInScrollView => SingleChildScrollView(
            controller: scroll,
            child: MarkdownView.document(
              document: doc,
              controller: controller,
              scrollable: false,
            ),
          ),
        };
        await tester.pumpWidget(_app(content));
        await _settle(tester);

        final String tallId = doc.blocks[1].blockId;
        final ({double top, double height}) extent = _blockExtent(
          tester,
          doc.blocks[1],
        );
        expect(extent.height, greaterThan(_viewport.height));
        final double savedOffset = extent.top + extent.height * 0.4;
        scroll.jumpTo(savedOffset);
        await _settle(tester);
        final MarkdownReadingPlace savedPlace = MarkdownReadingPlace(
          blockIndex: 1,
          blockId: tallId,
          offsetFraction: 0.4,
        );

        scroll.jumpTo(0.0);
        await _settle(tester);
        final Future<bool> away = controller.jumpToPlace(
          MarkdownReadingPlace(
            blockIndex: 110,
            blockId: doc.blocks[110].blockId,
          ),
        );
        await _settle(tester);
        expect(await away, isTrue);
        if (host != _Host.columnInScrollView) {
          expect(find.byKey(ValueKey<String>(tallId)), findsNothing);
        }

        final Future<bool> back = controller.jumpToPlace(savedPlace);
        await _settle(tester);
        expect(await back, isTrue);
        expect(scroll.offset, closeTo(savedOffset, 0.01));
        expect(controller.readingPlace.blockIndex, 1);
        expect(controller.readingPlace.offsetFraction, closeTo(0.4, 1e-4));
        // Mutation that fails this test: `Scrollable.ensureVisible(...,
        // alignment: 0.0)` ignoring offsetFraction lands at extent.top.
      });
    }

    testWidgets('an unmounted tall block is reached over several frames', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = engine.parse(_tallDocument());
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await _settle(tester);
      final String id = doc.blocks[115].blockId;
      expect(find.byKey(ValueKey<String>(id)), findsNothing);

      final Future<bool> jump = controller.jumpToPlace(
        MarkdownReadingPlace(blockIndex: 115, blockId: id, offsetFraction: 0.6),
      );
      await _settle(tester);
      expect(await jump, isTrue);
      final ({double top, double height}) extent = _blockExtent(
        tester,
        doc.blocks[115],
      );
      final double wanted = (extent.top + 0.6 * extent.height).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      );
      expect(scroll.offset, closeTo(wanted, 0.5));
      // Mutation that fails this test: one proportional
      // `maxScrollExtent * ratio` jump without frame convergence.
    });

    testWidgets('a second sliver of one viewport is reached from the first', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument docA = engine.parse(_tallDocument(blocks: 200));
      final MarkdownDocument docB = engine.parse(_tallDocument(blocks: 40));
      final MarkdownController controllerA = MarkdownController();
      final MarkdownController controllerB = MarkdownController();
      addTearDown(controllerA.dispose);
      addTearDown(controllerB.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          CustomScrollView(
            controller: scroll,
            slivers: <Widget>[
              SliverMarkdownDocument(document: docA, controller: controllerA),
              SliverMarkdownDocument(document: docB, controller: controllerB),
            ],
          ),
        ),
      );
      await _settle(tester);
      expect(scroll.offset, 0.0);

      final String id = docB.blocks[15].blockId;
      final Future<bool> jump = controllerB.jumpToPlace(
        MarkdownReadingPlace(blockIndex: 15, blockId: id, offsetFraction: 0.5),
      );
      await _settle(tester);
      expect(await jump, isTrue);
      final ({double top, double height}) extent = _blockExtent(
        tester,
        docB.blocks[15],
      );
      final double wanted = (extent.top + 0.5 * extent.height).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      );
      expect(scroll.offset, closeTo(wanted, 0.5));
      expect(controllerB.readingPlace.blockIndex, 15);
      // Mutation that fails this test: stopping the search at
      // `if (mounted.isEmpty) break;` while the viewport is still in the
      // first sliver, where controllerB mounts no block.
    });
  });

  group('initialPlace restores the reading place once the target is laid out', () {
    const int targetIndex = 98;
    const double targetFraction = 0.55;
    final MarkdownReadingPlace savedPlace = const MarkdownReadingPlace(
      blockIndex: targetIndex,
      offsetFraction: targetFraction,
    );

    void expectAtTarget(
      WidgetTester tester,
      ScrollController scroll,
      MarkdownDocument doc,
    ) {
      final ({double top, double height}) extent = _blockExtent(
        tester,
        doc.blocks[targetIndex],
      );
      expect(
        scroll.offset,
        closeTo(
          (extent.top + targetFraction * extent.height).clamp(
            0.0,
            scroll.position.maxScrollExtent,
          ),
          0.5,
        ),
      );
    }

    testWidgets(
      'MarkdownView without a controller restores the place and keeps onTapLink for footnotes',
      (WidgetTester tester) async {
        final String source =
            'Citation[^1] here.\n\n${_tallDocument()}\n[^1]: Note.\n';
        final MarkdownDocument doc = engine.parse(
          source,
          options: const MarkdownOptions.extended(),
        );
        final SemanticsHandle semantics = tester.ensureSemantics();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final List<String> taps = <String>[];
        await tester.pumpWidget(
          _app(
            MarkdownView(
              source,
              initialPlace: savedPlace,
              scrollController: scroll,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String destination, String? title) =>
                    taps.add(destination),
              ),
            ),
          ),
        );
        await _settle(tester);
        expectAtTarget(tester, scroll, doc);

        // A later rebuild with another place does not move the view.
        final double settledOffset = scroll.offset;
        await tester.pumpWidget(
          _app(
            MarkdownView(
              source,
              initialPlace: const MarkdownReadingPlace(blockIndex: 3),
              scrollController: scroll,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String destination, String? title) =>
                    taps.add(destination),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(scroll.offset, settledOffset);

        scroll.jumpTo(0.0);
        await _settle(tester);
        expect(find.semantics.byLabel('Footnote 1'), findsOne);
        final RenderParagraph refPara = tester.renderObject<RenderParagraph>(
          find
              .byWidgetPredicate(
                (Widget w) =>
                    w is RichText &&
                    w.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('[1]'),
              )
              .first,
        );
        final int refStart = refPara.text
            .toPlainText(includeSemanticsLabels: false)
            .indexOf('[1]');
        final List<TextBox> refBoxes = refPara.getBoxesForSelection(
          TextSelection(baseOffset: refStart, extentOffset: refStart + 3),
        );
        await tester.tapAt(
          refPara.localToGlobal(refBoxes.first.toRect().center),
        );
        await _settle(tester);
        expect(taps, <String>['#fn-1']);
        semantics.dispose();
        // Mutation that fails this test: ignoring MarkdownView.initialPlace
        // when no controller is given, which leaves the view at offset 0.
      },
    );

    testWidgets(
      'a view that reads the visible range still gives footnote taps to onTapLink',
      (WidgetTester tester) async {
        final String source =
            'Citation[^1] here.\n\n${_tallDocument()}\n[^1]: Note.\n';
        final SemanticsHandle semantics = tester.ensureSemantics();
        final List<String> taps = <String>[];
        await tester.pumpWidget(
          _app(
            MarkdownView(
              source,
              options: const MarkdownOptions.extended(),
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String destination, String? title) =>
                    taps.add(destination),
                codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
                  MarkdownBlockVisibility.of(context);
                  return const SizedBox(height: 40.0, child: Text('code'));
                },
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(find.semantics.byLabel('Footnote 1'), findsOne);
        final RenderParagraph refPara = tester.renderObject<RenderParagraph>(
          find
              .byWidgetPredicate(
                (Widget w) =>
                    w is RichText &&
                    w.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('[1]'),
              )
              .first,
        );
        final int refStart = refPara.text
            .toPlainText(includeSemanticsLabels: false)
            .indexOf('[1]');
        final List<TextBox> refBoxes = refPara.getBoxesForSelection(
          TextSelection(baseOffset: refStart, extentOffset: refStart + 3),
        );
        await tester.tapAt(
          refPara.localToGlobal(refBoxes.first.toRect().center),
        );
        await _settle(tester);
        expect(taps, <String>['#fn-1']);
        semantics.dispose();
        // Mutation that fails this test: injecting the block registry into
        // renderContext.controller, which routes the footnote tap to
        // scrollToAnchor and never calls onTapLink.
      },
    );

    testWidgets(
      'standalone SliverMarkdownDocument syncs its document and restores',
      (WidgetTester tester) async {
        final MarkdownDocument doc = engine.parse(_tallDocument());
        final MarkdownController controller = MarkdownController(
          initialPlace: savedPlace,
        );
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            CustomScrollView(
              controller: scroll,
              slivers: <Widget>[
                SliverMarkdownDocument(document: doc, controller: controller),
              ],
            ),
          ),
        );
        await _settle(tester);
        expect(controller.document.blocks.length, doc.blocks.length);
        expectAtTarget(tester, scroll, doc);
        // Mutation that fails this test: SliverMarkdownDocument never syncing
        // its document to the controller or never scheduling the pending jump.
      },
    );

    testWidgets('scrollable: false inside a SingleChildScrollView restores', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = engine.parse(_tallDocument());
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            controller: scroll,
            child: MarkdownView.document(
              document: doc,
              controller: controller,
              scrollable: false,
              initialPlace: savedPlace,
            ),
          ),
        ),
      );
      await _settle(tester);
      expectAtTarget(tester, scroll, doc);
      // Mutation that fails this test: requiring an attached ScrollController
      // to schedule the pending place.
    });

    testWidgets(
      'a place whose host never lays out is retried a bounded number of frames',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController(
          initialDocument: engine.parse(_tallDocument()),
          initialPlace: savedPlace,
        );
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        controller.attachScrollController(scroll);
        int frames = 0;
        while (tester.binding.hasScheduledFrame && frames < 50) {
          await tester.pump();
          frames++;
        }
        expect(frames, inInclusiveRange(3, 10));
        expect(controller.readingPlace.blockIndex, targetIndex);
        // Mutation that fails this test: `_initialPlaceAttempts++ < 4` raised
        // to a bound the loop never reaches, or lowered to `< 0`.
      },
    );

    testWidgets(
      'hidden frontmatter on the first frame does not consume the place',
      (WidgetTester tester) async {
        const MarkdownOptions extended = MarkdownOptions.extended();
        final MarkdownDocument frontmatterOnly = engine.parse(
          '---\ntitle: x\n---\n',
          options: extended,
        );
        final MarkdownDocument full = engine.parse(
          '---\ntitle: x\n---\n\n${_tallDocument()}',
          options: extended,
        );
        expect(frontmatterOnly.blocks.single, isA<FrontmatterNode>());
        final MarkdownController controller = MarkdownController(
          initialPlace: const MarkdownReadingPlace(
            blockIndex: 99,
            offsetFraction: 0.5,
          ),
        );
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        late StateSetter rebuild;
        MarkdownDocument shown = frontmatterOnly;
        await tester.pumpWidget(
          _app(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                return CustomScrollView(
                  controller: scroll,
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: shown,
                      controller: controller,
                      showFrontmatter: false,
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await _settle(tester);
        expect(controller.readingPlace.blockIndex, 99);
        rebuild(() => shown = full);
        await _settle(tester);
        expect(controller.readingPlace.blockIndex, 99);
        final ({double top, double height}) extent = _blockExtent(
          tester,
          full.blocks[99],
        );
        expect(scroll.offset, closeTo(extent.top + 0.5 * extent.height, 0.5));
        // Mutation that fails this test: consuming the pending place while no
        // block is visible yet, which drops it with the frontmatter-only
        // first frame.
      },
    );

    testWidgets('a streamed view waits for the target block to arrive', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: const MarkdownOptions.extended(),
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.streaming(
            controller: stream,
            markdownController: controller,
            scrollController: scroll,
            initialPlace: savedPlace,
            renderOptions: const MarkdownRenderOptions(followStreamEnd: false),
          ),
        ),
      );
      final List<String> paragraphs = <String>[
        for (int i = 0; i < 130; i++) 'Streamed paragraph $i.\n\n',
      ];
      stream.append(paragraphs.sublist(0, 2).join());
      await tester.pump();
      await tester.pump();
      expect(controller.readingPlace.blockIndex, targetIndex);
      expect(scroll.offset, 0.0);
      stream.append(paragraphs.sublist(2, 42).join());
      await tester.pump();
      await tester.pump();
      expect(scroll.offset, 0.0);
      stream.append(paragraphs.sublist(42, 120).join());
      await _settle(tester);
      expect(scroll.offset, greaterThan(0.0));
      final MarkdownDocument doc = controller.document;
      final ({double top, double height}) extent = _blockExtent(
        tester,
        doc.blocks[targetIndex],
      );
      expect(
        scroll.offset,
        closeTo(extent.top + targetFraction * extent.height, 0.5),
      );
      // Mutation that fails this test: consuming the pending place on the
      // first chunk, before block 98 has arrived.
    });

    testWidgets(
      'a stream without a controller re-engages the canvas once the place is restored',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.streaming(
              controller: stream,
              scrollController: scroll,
              initialPlace: const MarkdownReadingPlace(blockIndex: 60),
              renderOptions: const MarkdownRenderOptions(
                followStreamEnd: false,
              ),
            ),
          ),
        );
        stream.append(
          <String>[for (int i = 0; i < 120; i++) 'Streamed paragraph $i.\n\n']
                  .join() +
              'Open tail ',
        );
        await _settle(tester);
        expect(scroll.offset, greaterThan(0.0));
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        // Mutation that fails this test: keeping the block registry after the
        // place is restored, which disables the canvas for the rest of the
        // stream.
      },
    );

    testWidgets('a place on the view replaces one on the controller', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = engine.parse(_tallDocument());
      final MarkdownController controller = MarkdownController(
        initialPlace: const MarkdownReadingPlace(blockIndex: 20),
      );
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
            initialPlace: savedPlace,
          ),
        ),
      );
      await _settle(tester);
      expectAtTarget(tester, scroll, doc);
      // Mutation that fails this test: letting the controller's own place win
      // over MarkdownView.initialPlace.
    });
  });

  detailsAndAnchorTests();
  visibleBlocksTests();

  group('scrollToLine and lineOfPlace', () {
    /// Builds a CRLF document and the 1-based line each named marker sits on.
    ({String source, Map<String, int> lines}) build({int padding = 0}) {
      final List<String> out = <String>[];
      final Map<String, int> lines = <String, int>{};
      void add(String text, [String? marker]) {
        if (marker != null) {
          lines[marker] = out.length + 1;
        }
        out.add(text);
      }

      for (int i = 0; i < padding; i++) {
        add('Inserted line $i.');
        add('');
      }
      add('```text', 'code-start');
      add('a');
      add('b');
      add('c');
      add('```', 'code-end');
      add('');
      add('<details>', 'details-start');
      add('<summary>Closed disclosure</summary>', 'summary');
      add('', 'blank-in-details');
      add('Body line one.', 'body');
      add('');
      add('</details>');
      add('');
      for (int i = 0; i < 30; i++) {
        add('Spacer $i.');
        add('');
      }
      add('Cites [^first] and [^second].', 'cites');
      add('');
      add('[^second]:', 'second');
      add('    ```text');
      for (int i = 0; i < 10; i++) {
        add('    second $i');
      }
      add('    ```');
      add('');
      add('[^first]:', 'first');
      add('    ```text');
      for (int i = 0; i < 10; i++) {
        add('    first $i');
      }
      add('    ```');
      return (source: out.join('\r\n'), lines: lines);
    }

    Future<
      ({
        MarkdownController controller,
        ScrollController scroll,
        MarkdownDocument doc,
        Map<String, int> lines,
      })
    >
    mount(WidgetTester tester, {int padding = 0}) async {
      final built = build(padding: padding);
      final MarkdownDocument doc = engine.parse(
        built.source,
        options: const MarkdownOptions.extended(),
      );
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await _settle(tester);
      return (
        controller: controller,
        scroll: scroll,
        doc: doc,
        lines: built.lines,
      );
    }

    Future<bool> go(
      WidgetTester tester,
      MarkdownController controller,
      int line, {
      bool reveal = false,
    }) async {
      final Future<bool> result = controller.scrollToLine(
        line,
        duration: Duration.zero,
        revealCollapsed: reveal,
      );
      await _settle(tester);
      return result;
    }

    testWidgets(
      'every line of a multi-line block round trips and the last line stays in view',
      (WidgetTester tester) async {
        final m = await mount(tester);
        final int start = m.lines['code-start']!;
        for (int line = start; line <= m.lines['code-end']!; line++) {
          expect(await go(tester, m.controller, line), isTrue);
          expect(m.controller.lineOfPlace(m.controller.readingPlace), line);
          expect(m.controller.readingPlace.blockIndex, 0);
          expect(m.controller.visibleBlocks.value.contains(0), isTrue);
        }
        final ({double top, double height}) extent = _blockExtent(
          tester,
          m.doc.blocks[0],
        );
        expect(m.scroll.offset, lessThan(extent.top + extent.height));
        // Mutation that fails this test: encoding the last line as
        // offsetFraction 1.0, which scrolls the block off the top.
      },
    );

    testWidgets(
      'a line inside a closed disclosure opens it only below the summary',
      (WidgetTester tester) async {
        final m = await mount(tester);
        final String detailsId = m.doc.blocks[1].blockId;
        expect(m.doc.blocks[1], isA<DetailsBlockNode>());

        expect(await go(tester, m.controller, m.lines['body']!), isTrue);
        expect(m.controller.isDetailsOpen(detailsId), isFalse);

        expect(
          await go(tester, m.controller, m.lines['summary']!, reveal: true),
          isTrue,
        );
        expect(m.controller.isDetailsOpen(detailsId), isFalse);

        expect(
          await go(
            tester,
            m.controller,
            m.lines['blank-in-details']!,
            reveal: true,
          ),
          isTrue,
        );
        expect(m.controller.isDetailsOpen(detailsId), isTrue);
        m.controller.setDetailsOpen(detailsId, false);
        await _settle(tester);
        expect(
          await go(tester, m.controller, m.lines['body']!, reveal: true),
          isTrue,
        );
        expect(m.controller.isDetailsOpen(detailsId), isTrue);
        // Mutation that fails this test: skipping path.last when it is a
        // DetailsBlockNode, which leaves the blank-line case closed.
      },
    );

    testWidgets('footnote definitions of a tall section keep their own lines', (
      WidgetTester tester,
    ) async {
      final m = await mount(tester);
      m.scroll.jumpTo(m.scroll.position.maxScrollExtent);
      await _settle(tester);
      final double sectionHeight = _blockExtent(
        tester,
        m.doc.blocks.last,
      ).height;
      expect(sectionHeight, greaterThan(_viewport.height));
      final Map<int, double> offsets = <int, double>{};
      for (final String marker in <String>['first', 'second']) {
        final int line = m.lines[marker]!;
        expect(await go(tester, m.controller, line), isTrue);
        expect(m.controller.lineOfPlace(m.controller.readingPlace), line);
        expect(m.controller.readingPlace.blockIndex, m.doc.blocks.length - 1);
        offsets[line] = m.scroll.offset;
      }
      expect(offsets.values.toSet().length, 2);
      // Mutation that fails this test: reading the place of another
      // definition for a line, such as a bin index that ignores the
      // definition's position in the section.
    });

    testWidgets(
      'a scroll within the lock tolerance keeps the place a jump resolved',
      (WidgetTester tester) async {
        final m = await mount(tester);
        final int line = m.lines['second']!;
        expect(await go(tester, m.controller, line), isTrue);
        final double pixels = m.scroll.position.pixels;
        m.scroll.position.jumpTo(pixels - 0.005);
        await tester.pump();
        expect(m.controller.lineOfPlace(m.controller.readingPlace), line);
        // Mutation that fails this test: clearing _lockedPlace in
        // _convergeViewportToPlace (assigning null), where the
        // resync from a position 0.005 px above the target decodes to the
        // preceding definition.
      },
    );

    testWidgets(
      'a section fraction just below a definition bin still reads that definition',
      (WidgetTester tester) async {
        final m = await mount(tester);
        final int last = m.doc.blocks.length - 1;
        final int secondLine = m.lines['second']!;
        final int firstLine = m.lines['first']!;
        // The section orders definitions by first reference: the second
        // definition's fraction bin starts at one half.
        final int expected = m.controller.lineOfPlace(
          MarkdownReadingPlace(
            blockIndex: last,
            blockId: m.doc.blocks[last].blockId,
            offsetFraction: 0.5,
          ),
        );
        expect(<int>[firstLine, secondLine], contains(expected));
        expect(
          m.controller.lineOfPlace(
            MarkdownReadingPlace(
              blockIndex: last,
              blockId: m.doc.blocks[last].blockId,
              offsetFraction: 0.5 - 2e-10,
            ),
          ),
          expected,
        );
        // Mutation that fails this test: flooring the section fraction without
        // _footnoteBinTolerance in lineOfPlace.
      },
    );

    testWidgets('lines shift with inserted CRLF lines', (
      WidgetTester tester,
    ) async {
      final plain = await mount(tester);
      final shifted = await mount(tester, padding: 3);
      final int line = plain.lines['body']!;
      expect(
        await go(tester, shifted.controller, shifted.lines['body']!),
        isTrue,
      );
      expect(shifted.lines['body'], line + 6);
      expect(
        shifted.controller.lineOfPlace(shifted.controller.readingPlace),
        line + 6,
      );
      // Mutation that fails this test: mapping CRLF source lines without
      // normalizing, which counts each CRLF as two lines.
    });
  });
}

DetailsBlockNode? _findDetails(List<MarkdownBlockNode> blocks, String summary) {
  for (final MarkdownBlockNode block in blocks) {
    DetailsBlockNode? found;
    switch (block) {
      case DetailsBlockNode():
        found = block.summary == summary
            ? block
            : _findDetails(block.children, summary);
      case HtmlBlockNode():
        found = _findDetails(block.resolvedBlocks, summary);
      case BlockQuoteNode():
        found = _findDetails(block.children, summary);
      default:
        break;
    }
    if (found != null) {
      return found;
    }
  }
  return null;
}

String _spacers(int count, [String prefix = 'Spacer']) =>
    <String>[for (int i = 0; i < count; i++) '$prefix $i.\n\n'].join();

void detailsAndAnchorTests() {
  const MarkdownEngine engine = MarkdownEngine();
  const MarkdownOptions options = MarkdownOptions.extended();

  group('details state lives in the controller', () {
    final String source =
        '[Jump inside closed details](#hidden-heading)\n\n'
        '<details>\n<summary>Disclosure A</summary>\n\n'
        '### Hidden Heading\n\nParagraph inside A.\n\n</details>\n\n'
        '<details>\n<summary>Disclosure B</summary>\n\nBody of B.\n\n</details>\n\n'
        '<details open>\n<summary>Disclosure C</summary>\n\nBody of C.\n\n</details>\n\n'
        '<div><details open><summary>HTML Open</summary><p>HTML Open Body</p></details></div>\n\n'
        '${_spacers(50)}';

    testWidgets('open state, taps, revealCollapsed and link taps', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = engine.parse(source, options: options);
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      await _settle(tester);
      final String a = _findDetails(doc.blocks, 'Disclosure A')!.blockId;
      final String b = _findDetails(doc.blocks, 'Disclosure B')!.blockId;
      final String c = _findDetails(doc.blocks, 'Disclosure C')!.blockId;
      final String html = _findDetails(doc.blocks, 'HTML Open')!.blockId;
      expect(controller.isDetailsOpen(a), isFalse);
      expect(controller.isDetailsOpen(b), isFalse);
      expect(controller.isDetailsOpen(c), isTrue);
      expect(controller.isDetailsOpen(html), isTrue);
      expect(controller.isDetailsOpen('missing'), isFalse);

      // The first tap on an open HTML disclosure closes it.
      expect(find.text('HTML Open Body'), findsOneWidget);
      await tester.tap(find.text('HTML Open'));
      await _settle(tester);
      expect(controller.isDetailsOpen(html), isFalse);
      expect(find.text('HTML Open Body'), findsNothing);

      // A closed ancestor stops a programmatic jump unless asked to reveal.
      expect(await _anchor(tester, controller, 'hidden-heading'), isFalse);
      expect(controller.isDetailsOpen(a), isFalse);
      expect(
        await _anchor(tester, controller, 'hidden-heading', reveal: true),
        isTrue,
      );
      expect(controller.isDetailsOpen(a), isTrue);
      expect(controller.isDetailsOpen(b), isFalse);
      expect(find.text('Hidden Heading'), findsOneWidget);

      // A tap on the summary closes it; the link tap opens it again.
      scroll.jumpTo(0.0);
      await _settle(tester);
      await tester.tap(find.text('Disclosure A'));
      await _settle(tester);
      expect(controller.isDetailsOpen(a), isFalse);
      scroll.jumpTo(0.0);
      await _settle(tester);
      await tester.tap(find.text('Jump inside closed details'));
      await _settle(tester);
      expect(controller.isDetailsOpen(a), isTrue);
      expect(controller.isDetailsOpen(b), isFalse);
      // Mutation that fails this test: a disclosure keeping its own open flag
      // instead of reading the controller, or omitting revealCollapsed: true
      // at the link tap.
    });

    testWidgets(
      'nested disclosures open in one frame and summary anchors stay closed',
      (WidgetTester tester) async {
        const DetailsBlockNode inner = DetailsBlockNode(
          blockId: 'inner',
          summary: 'Inner',
          summaryInlines: <MarkdownInlineNode>[TextNode('Inner')],
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'deep',
              children: <MarkdownInlineNode>[
                AnchorInlineNode('deep-md'),
                TextNode('Deep MD'),
              ],
            ),
          ],
        );
        const DetailsBlockNode outer = DetailsBlockNode(
          blockId: 'outer',
          summary: 'Outer',
          summaryInlines: <MarkdownInlineNode>[TextNode('Outer')],
          children: <MarkdownBlockNode>[inner],
        );
        const DetailsBlockNode withSummaryAnchor = DetailsBlockNode(
          blockId: 'sum',
          summary: 'Sum',
          summaryInlines: <MarkdownInlineNode>[
            AnchorInlineNode('sum-id'),
            TextNode('Sum'),
          ],
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'sum-body',
              children: <MarkdownInlineNode>[TextNode('Sum body')],
            ),
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            for (int i = 0; i < 30; i++)
              ParagraphNode(
                blockId: 'p$i',
                children: <MarkdownInlineNode>[TextNode('Filler $i')],
              ),
            outer,
            withSummaryAnchor,
          ],
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _app(MarkdownView.document(document: doc, controller: controller)),
        );
        await _settle(tester);

        expect(await _anchor(tester, controller, 'deep-md'), isFalse);
        expect(
          await _anchor(tester, controller, 'deep-md', reveal: true),
          isTrue,
        );
        expect(controller.isDetailsOpen('outer'), isTrue);
        expect(controller.isDetailsOpen('inner'), isTrue);
        expect(find.textContaining('Deep MD'), findsOneWidget);

        expect(
          await _anchor(tester, controller, 'sum-id', reveal: true),
          isTrue,
        );
        expect(controller.isDetailsOpen('sum'), isFalse);
        // Mutation that fails this test: opening the matched details itself
        // (path[length - 1]) for an anchor in its own summary.
      },
    );

    testWidgets(
      'state survives incremental edits and streaming settles and is pruned on removal',
      (WidgetTester tester) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        String data =
            '# Title\n\n<details>\n<summary>Stream Info</summary>\n\nBody\n\n</details>\n';
        late StateSetter rebuild;
        await tester.pumpWidget(
          _app(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                return MarkdownView(
                  data,
                  options: options,
                  controller: controller,
                );
              },
            ),
          ),
        );
        await _settle(tester);
        String idOf() =>
            _findDetails(controller.document.blocks, 'Stream Info')!.blockId;
        await tester.tap(find.text('Stream Info'));
        await _settle(tester);
        expect(controller.isDetailsOpen(idOf()), isTrue);
        expect(find.text('Body'), findsOneWidget);

        rebuild(
          () => data = '# Title\n\n<details>\n<summary>Stream Info</summary>\n\nBody typed\n\n</details>\n',
        );
        await _settle(tester);
        expect(controller.isDetailsOpen(idOf()), isTrue);
        expect(find.text('Body typed'), findsOneWidget);

        rebuild(() => data = '# Title\n');
        await _settle(tester);
        expect(controller.isDetailsOpen('b1'), isFalse);
        expect(controller.document.blocks.length, 1);
        // Mutation that fails this test: pruning by block id alone, which drops
        // the state when an edit reissues the disclosure's id.
      },
    );

    testWidgets(
      'a streamed disclosure keeps its state across settle and finish, reset prunes it',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: options,
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
            ),
          ),
        );
        stream.append(
          '# Title\n\n<details>\n<summary>Stream Info</summary>\n\nBody\n\n</details>\n',
        );
        await _settle(tester);
        String idOf() =>
            _findDetails(controller.document.blocks, 'Stream Info')!.blockId;
        await tester.tap(find.text('Stream Info'));
        await _settle(tester);
        expect(controller.isDetailsOpen(idOf()), isTrue);

        stream.append('\nMore text.\n');
        await _settle(tester);
        stream.finish();
        await _settle(tester);
        expect(controller.isDetailsOpen(idOf()), isTrue);
        expect(find.text('Body'), findsOneWidget);

        final String before = idOf();
        stream.reset();
        await _settle(tester);
        expect(controller.isDetailsOpen(before), isFalse);
        // Mutation that fails this test: pruning without pairing a reissued
        // blockId ('b3' -> 's1-b0') to the disclosure it replaces.
      },
    );

    testWidgets('a state set before the first document attaches survives it', (
      WidgetTester tester,
    ) async {
      const String first = '# Title\n\n';
      const String late =
          '<details>\n<summary>Late</summary>\n\nBody\n\n</details>\n';
      final StreamingMarkdownController probe = StreamingMarkdownController(
        options: options,
      )..append(first + late);
      final String lateId = _findDetails(
        probe.currentDocument.blocks,
        'Late',
      )!.blockId;
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: options,
      );
      final MarkdownController controller = MarkdownController()
        ..setDetailsOpen(lateId, true);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.streaming(
            controller: stream,
            markdownController: controller,
          ),
        ),
      );
      stream.append(first);
      await _settle(tester);
      stream.append(late);
      await _settle(tester);
      expect(controller.isDetailsOpen(lateId), isTrue);
      expect(find.text('Body'), findsOneWidget);
      // Mutation that fails this test: pruning every state the first
      // non-empty document does not pair to a previous disclosure.
    });

    testWidgets(
      'a state set before a non-streaming first document survives it and unmatched ids are dropped on the next',
      (WidgetTester tester) async {
        const String first =
            '# Title\n\n<details>\n<summary>Late</summary>\n\nBody\n\n</details>\n';
        const String second =
            '# Title\n\n<details>\n<summary>Late</summary>\n\nBody typed\n\n</details>\n';
        final String lateId = _findDetails(
          engine.parse(first, options: options).blocks,
          'Late',
        )!.blockId;
        final MarkdownController controller = MarkdownController()
          ..setDetailsOpen(lateId, true)
          ..setDetailsOpen('ghost', true);
        addTearDown(controller.dispose);
        late StateSetter rebuild;
        String data = first;
        await tester.pumpWidget(
          _app(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                return MarkdownView(
                  data,
                  options: options,
                  controller: controller,
                );
              },
            ),
          ),
        );
        await _settle(tester);
        expect(controller.isDetailsOpen(lateId), isTrue);
        expect(find.text('Body'), findsOneWidget);
        expect(controller.isDetailsOpen('ghost'), isTrue);

        rebuild(() => data = second);
        await _settle(tester);
        expect(
          controller.isDetailsOpen(
            _findDetails(controller.document.blocks, 'Late')!.blockId,
          ),
          isTrue,
        );
        expect(find.text('Body typed'), findsOneWidget);
        expect(controller.isDetailsOpen('ghost'), isFalse);
        // Mutation that fails this test: `previous.blocks.isEmpty ||
        // _isStreamingActive` reduced to `_isStreamingActive` (the first
        // document drops the seeded state), or widened to keep unmatched ids
        // on every update (the ghost id survives the second document).
      },
    );
  });

  group('footnote taps and nested line reveals open closed disclosures', () {
    Future<MarkdownController> mountDocument(
      WidgetTester tester,
      MarkdownDocument doc,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(MarkdownView.document(document: doc, controller: controller)),
      );
      await _settle(tester);
      return controller;
    }

    List<MarkdownBlockNode> fillers(String prefix) => <MarkdownBlockNode>[
      for (int i = 0; i < 30; i++)
        ParagraphNode(
          blockId: '$prefix$i',
          children: <MarkdownInlineNode>[TextNode('Filler $prefix$i')],
        ),
    ];

    testWidgets(
      'a back-reference tap opens the disclosure that holds the reference',
      (WidgetTester tester) async {
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            const DetailsBlockNode(
              blockId: 'holder',
              summary: 'Holder',
              summaryInlines: <MarkdownInlineNode>[TextNode('Holder')],
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'cites',
                  children: <MarkdownInlineNode>[
                    TextNode('Cited'),
                    FootnoteRefNode(label: '1', index: 1),
                  ],
                ),
              ],
            ),
            ...fillers('a'),
            const FootnoteSectionNode(
              blockId: 'notes',
              definitions: <FootnoteDefinitionNode>[
                FootnoteDefinitionNode(
                  blockId: 'def1',
                  label: '1',
                  index: 1,
                  referenceCount: 1,
                  children: <MarkdownBlockNode>[
                    ParagraphNode(
                      blockId: 'def1-body',
                      children: <MarkdownInlineNode>[
                        TextNode('Definition one'),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final MarkdownController controller = await mountDocument(tester, doc);
        expect(find.textContaining('[1]', findRichText: true), findsNothing);
        unawaited(controller.scrollToAnchor('fn-1', duration: Duration.zero));
        await _settle(tester);
        expect(
          find.textContaining('Definition one', findRichText: true),
          findsOneWidget,
        );
        expect(controller.isDetailsOpen('holder'), isFalse);

        final RenderParagraph notePara = tester.renderObject<RenderParagraph>(
          find
              .byWidgetPredicate(
                (Widget w) =>
                    w is RichText &&
                    w.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('↩'),
              )
              .first,
        );
        final int arrowAt = notePara.text
            .toPlainText(includeSemanticsLabels: false)
            .indexOf('↩');
        await tester.tapAt(
          notePara.localToGlobal(
            notePara
                .getBoxesForSelection(
                  TextSelection(baseOffset: arrowAt, extentOffset: arrowAt + 1),
                )
                .first
                .toRect()
                .center,
          ),
        );
        await _settle(tester);
        expect(controller.isDetailsOpen('holder'), isTrue);
        expect(find.textContaining('[1]', findRichText: true), findsOneWidget);
        // Mutation that fails this test: scrollToAnchor(refSlug) without
        // revealCollapsed: true in the back-reference handler of
        // block_renderer.dart.
      },
    );

    testWidgets(
      'a footnote reference tap opens the disclosure that holds its definition',
      (WidgetTester tester) async {
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            const ParagraphNode(
              blockId: 'cites',
              children: <MarkdownInlineNode>[
                TextNode('Cited'),
                FootnoteRefNode(label: '1', index: 1),
              ],
            ),
            ...fillers('a'),
            const DetailsBlockNode(
              blockId: 'holder',
              summary: 'Holder',
              summaryInlines: <MarkdownInlineNode>[TextNode('Holder')],
              children: <MarkdownBlockNode>[
                FootnoteSectionNode(
                  blockId: 'notes',
                  definitions: <FootnoteDefinitionNode>[
                    FootnoteDefinitionNode(
                      blockId: 'def1',
                      label: '1',
                      index: 1,
                      referenceCount: 1,
                      children: <MarkdownBlockNode>[
                        ParagraphNode(
                          blockId: 'def1-body',
                          children: <MarkdownInlineNode>[
                            TextNode('Definition one'),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final MarkdownController controller = await mountDocument(tester, doc);
        expect(controller.isDetailsOpen('holder'), isFalse);
        final RenderParagraph refPara = tester.renderObject<RenderParagraph>(
          find
              .byWidgetPredicate(
                (Widget w) =>
                    w is RichText &&
                    w.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('[1]'),
              )
              .first,
        );
        final int refStart = refPara.text
            .toPlainText(includeSemanticsLabels: false)
            .indexOf('[1]');
        expect(refStart, greaterThanOrEqualTo(0));
        final List<TextBox> refBoxes = refPara.getBoxesForSelection(
          TextSelection(baseOffset: refStart, extentOffset: refStart + 3),
        );
        expect(refBoxes, isNotEmpty);
        await tester.tapAt(
          refPara.localToGlobal(refBoxes.first.toRect().center),
        );
        await _settle(tester);
        expect(controller.isDetailsOpen('holder'), isTrue);
        expect(
          find.textContaining('Definition one', findRichText: true),
          findsOneWidget,
        );
        // Mutation that fails this test: scrollToAnchor(targetAnchorId) without
        // revealCollapsed: true in the footnote reference handler of
        // inline_renderer.dart.
      },
    );

    testWidgets(
      'scrollToLine opens every closed ancestor and leaves a summary line closed',
      (WidgetTester tester) async {
        final List<String> lines = <String>[
          '> <details>',
          '> <summary>Quoted</summary>',
          '>',
          '> Quote body.',
          '>',
          '> </details>',
          '',
          '<details>',
          '<summary>Outer</summary>',
          '',
          '<details>',
          '<summary>Inner</summary>',
          '',
          'Deep body.',
          '',
          '</details>',
          '',
          '</details>',
          '',
          for (int i = 0; i < 30; i++) ...<String>['Filler $i', ''],
        ];
        final List<int> starts = <int>[];
        int offset = 0;
        for (final String line in lines) {
          starts.add(offset);
          offset += line.length + 1;
        }
        SourceSpan span(int first, int last) => SourceSpan(
          startOffset: starts[first - 1],
          endOffset: starts[last - 1] + lines[last - 1].length,
          startLine: first,
          endLine: last,
        );
        DetailsBlockNode details(
          String id,
          String summary,
          SourceSpan at,
          List<MarkdownBlockNode> children,
        ) => DetailsBlockNode(
          blockId: id,
          summary: summary,
          summaryInlines: <MarkdownInlineNode>[TextNode(summary)],
          children: children,
          span: at,
        );
        ParagraphNode paragraph(String id, String text, int line) =>
            ParagraphNode(
              blockId: id,
              children: <MarkdownInlineNode>[TextNode(text)],
              span: span(line, line),
            );
        final MarkdownDocument doc = MarkdownDocument(
          source: lines.join('\n'),
          blocks: <MarkdownBlockNode>[
            BlockQuoteNode(
              blockId: 'quote',
              span: span(1, 6),
              children: <MarkdownBlockNode>[
                details('quoted', 'Quoted', span(1, 6), <MarkdownBlockNode>[
                  paragraph('quote-body', 'Quote body.', 4),
                ]),
              ],
            ),
            details('outer', 'Outer', span(8, 18), <MarkdownBlockNode>[
              details('inner', 'Inner', span(11, 16), <MarkdownBlockNode>[
                paragraph('deep', 'Deep body.', 14),
              ]),
            ]),
            for (int i = 0; i < 30; i++)
              paragraph('f$i', 'Filler $i', 20 + 2 * i),
          ],
        );
        final MarkdownController controller = await mountDocument(tester, doc);

        Future<bool> go(int line) async {
          final Future<bool> result = controller.scrollToLine(
            line,
            duration: Duration.zero,
            revealCollapsed: true,
          );
          await _settle(tester);
          return result;
        }

        expect(await go(12), isTrue);
        expect(controller.isDetailsOpen('outer'), isTrue);
        expect(controller.isDetailsOpen('inner'), isFalse);

        expect(await go(14), isTrue);
        expect(controller.isDetailsOpen('outer'), isTrue);
        expect(controller.isDetailsOpen('inner'), isTrue);

        expect(await go(2), isTrue);
        expect(controller.isDetailsOpen('quoted'), isFalse);
        expect(await go(4), isTrue);
        expect(controller.isDetailsOpen('quoted'), isTrue);
        // Mutation that fails this test: the reveal loop in scrollToLine
        // stopping after path[0] (`i < 1`), which leaves the inner and quoted
        // disclosures closed.
      },
    );
  });

  group('anchors', () {
    testWidgets(
      'anchor keys keep their case and, under resolveHtml, only a lowercase user-content- prefix is stripped',
      (WidgetTester tester) async {
        final String source =
            'Upper <a id="Setup"></a>anchor target.\n\n${_spacers(40, 'First spacer')}'
            'Lower <a id="setup"></a>anchor target.\n\n${_spacers(40, 'Second spacer')}'
            'Literal <a id="USER-CONTENT-Setup"></a>prefix target.\n\n${_spacers(40, 'Third spacer')}'
            '# Intro {#custom}\n\nEnd.\n';
        final MarkdownDocument doc = engine.parse(
          source,
          options: options.copyWith(resolveHtml: true),
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await _settle(tester);

        expect(await _anchor(tester, controller, 'Setup'), isTrue);
        expect(find.textContaining('Upper'), findsOneWidget);
        expect(await _anchor(tester, controller, '#Setup'), isTrue);
        expect(await _anchor(tester, controller, 'user-content-Setup'), isTrue);
        expect(find.textContaining('Upper'), findsOneWidget);

        expect(await _anchor(tester, controller, 'setup'), isTrue);
        expect(find.textContaining('Lower'), findsOneWidget);
        expect(await _anchor(tester, controller, 'user-content-setup'), isTrue);
        expect(find.textContaining('Lower'), findsOneWidget);

        expect(await _anchor(tester, controller, 'USER-CONTENT-Setup'), isTrue);
        expect(find.textContaining('Literal'), findsOneWidget);
        expect(await _anchor(tester, controller, 'SETUP'), isFalse);

        expect(await _anchor(tester, controller, 'custom'), isTrue);
        expect(await _anchor(tester, controller, 'intro'), isFalse);
        // Mutation that fails this test: lowercasing the key, or stripping
        // user-content- case-insensitively.
      },
    );

    testWidgets(
      'without resolveHtml the user-content- prefix is part of the anchor key',
      (WidgetTester tester) async {
        final String source =
            'Plain <a id="setup"></a>anchor target.\n\n${_spacers(40)}'
            'Prefixed <a id="user-content-setup"></a>anchor target.\n\nEnd.\n';
        final MarkdownDocument doc = engine.parse(source, options: options);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await _settle(tester);

        expect(await _anchor(tester, controller, 'user-content-setup'), isTrue);
        expect(find.textContaining('Prefixed'), findsOneWidget);
        expect(await _anchor(tester, controller, 'setup'), isTrue);
        expect(find.textContaining('Plain'), findsOneWidget);
        // Mutation that fails this test: stripping user-content- without
        // consulting resolveHtml, so the prefixed anchor answers to `setup`.
      },
    );

    testWidgets(
      'a document that flips resolveHtml re-keys the mounted anchors',
      (WidgetTester tester) async {
        final String source =
            'Top.\n\n${_spacers(40)}'
            'Prefixed <a id="user-content-setup"></a>anchor target.\n\nEnd.\n';
        final MarkdownDocument plain = engine.parse(source, options: options);
        final MarkdownDocument resolved = engine.parse(
          source,
          options: options.copyWith(resolveHtml: true),
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        Widget view(MarkdownDocument d) => _app(
          MarkdownView.document(
            document: d,
            controller: controller,
            scrollController: scroll,
          ),
        );
        await tester.pumpWidget(view(plain));
        await _settle(tester);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        expect(await _anchor(tester, controller, 'user-content-setup'), isTrue);

        await tester.pumpWidget(view(resolved));
        await _settle(tester);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        // The mounted anchor now answers to the stripped key, and the old
        // registration under the prefixed key is gone.
        expect(await _anchor(tester, controller, 'setup'), isTrue);
        expect(await _anchor(tester, controller, 'user-content-setup'), isTrue);

        await tester.pumpWidget(view(plain));
        await _settle(tester);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        expect(await _anchor(tester, controller, 'user-content-setup'), isTrue);
        expect(await _anchor(tester, controller, 'setup'), isFalse);
        // Mutation that fails this test: dropping _rekeyAnchorContexts, which
        // leaves the mounted anchor registered under the key of the document
        // before the flip.
      },
    );

    testWidgets(
      'a footnote section never answers for an earlier heading or anchor',
      (WidgetTester tester) async {
        final String source =
            '# fn-1\n\nCitations[^1] and [^2].\n\n<p><a id="fn-2"></a>Author anchor.</p>\n\n'
            '${_spacers(40)}[^1]: First footnote target.\n[^2]: Second footnote target.\n';
        final MarkdownDocument doc = engine.parse(source, options: options);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await _settle(tester);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        expect(find.textContaining('First footnote target'), findsOneWidget);
        expect(await _anchor(tester, controller, 'fn-1'), isTrue);
        expect(scroll.offset, 0.0);
        expect(find.text('fn-1'), findsOneWidget);
        // Mutation that fails this test: picking the mounted footnote section
        // anchor while the earlier heading is unmounted.
      },
    );

    testWidgets(
      '[difference: export-footnote-ids] hand-written #fn-<label> link scrolls to the footnote definition',
      (WidgetTester tester) async {
        final StringBuffer source = StringBuffer(
          '[jump](#fn-1)\n\nCitations[^first] and [^1].\n\n',
        )..write(_spacers(30));
        source.writeln('[^first]: Tall first footnote.\n');
        for (int i = 0; i < 16; i++) {
          source.writeln('    Continuation paragraph $i.\n');
        }
        source.writeln('[^1]: Target footnote body.');
        final MarkdownDocument doc = engine.parse(
          source.toString(),
          options: const MarkdownOptions.github(),
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final List<String> tapped = <String>[];
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
              delegates: MarkdownBuilderDelegates(
                onTapLink: (String destination, String? title) =>
                    tapped.add(destination),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(scroll.offset, 0.0);

        final RenderParagraph jumpParagraph = tester
            .renderObject<RenderParagraph>(
              find.descendant(
                of: find.text('jump'),
                matching: find.byWidgetPredicate((Widget w) => w is RichText),
              ),
            );
        final Offset linkTap = jumpParagraph.localToGlobal(
          jumpParagraph
              .getBoxesForSelection(
                const TextSelection(baseOffset: 0, extentOffset: 4),
              )
              .first
              .toRect()
              .center,
        );
        await tester.tapAt(linkTap);
        await tester.pump(const Duration(milliseconds: 500));
        await _settle(tester);

        expect(tapped, <String>['#fn-1']);
        expect(find.textContaining('Target footnote body.'), findsOneWidget);
        final Rect viewRect = tester.getRect(find.byType(MarkdownView));
        final Rect targetRect = tester.getRect(
          find.textContaining('Target footnote body.'),
        );
        expect(targetRect.top, lessThan(viewRect.bottom));
        expect(targetRect.bottom, greaterThan(viewRect.top));

        scroll.jumpTo(0.0);
        await _settle(tester);
        expect(await _anchor(tester, controller, 'fn-1'), isTrue);
        // Mutation that fails this test: dropping `'fn-${node.label}'` from
        // `MarkdownAnchorTarget.slugs` in `_buildFootnoteDefinition`
        // (`block_renderer.dart`), which stops at the top of the footnote
        // section above the tall first footnote and leaves `Target footnote
        // body.` below the viewport while returning `false` from
        // `scrollToAnchor('fn-1')`.
      },
    );

    testWidgets(
      'a closed disclosure ahead of a mounted duplicate wins in document order',
      (WidgetTester tester) async {
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            BlockQuoteNode(
              blockId: 'quote',
              children: <MarkdownBlockNode>[
                DetailsBlockNode(
                  blockId: 'closed',
                  summary: 'Closed',
                  summaryInlines: const <MarkdownInlineNode>[
                    TextNode('Closed'),
                  ],
                  children: <MarkdownBlockNode>[
                    const HeadingNode(
                      blockId: 'first-heading',
                      level: 3,
                      text: 'Target',
                      slug: 'target',
                      children: <MarkdownInlineNode>[TextNode('Target')],
                    ),
                    const ParagraphNode(
                      blockId: 'first-dup',
                      children: <MarkdownInlineNode>[
                        AnchorInlineNode('dup'),
                        TextNode('First'),
                      ],
                    ),
                  ],
                ),
                for (int i = 0; i < 12; i++)
                  ParagraphNode(
                    blockId: 'gap$i',
                    children: <MarkdownInlineNode>[TextNode('Gap $i')],
                  ),
              ],
            ),
            const HeadingNode(
              blockId: 'second-heading',
              level: 3,
              text: 'Target',
              slug: 'target-1',
              children: <MarkdownInlineNode>[TextNode('Target')],
            ),
            const ParagraphNode(
              blockId: 'second-dup',
              children: <MarkdownInlineNode>[
                AnchorInlineNode('dup'),
                TextNode('Second'),
              ],
            ),
          ],
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
            ),
          ),
        );
        await _settle(tester);

        for (final String key in <String>['target', 'dup']) {
          scroll.jumpTo(0.0);
          await _settle(tester);
          expect(await _anchor(tester, controller, key), isFalse);
          expect(scroll.offset, 0.0);
        }
        expect(await _anchor(tester, controller, 'target-1'), isTrue);

        scroll.jumpTo(0.0);
        await _settle(tester);
        expect(await _anchor(tester, controller, 'dup', reveal: true), isTrue);
        expect(controller.isDetailsOpen('closed'), isTrue);
        expect(find.textContaining('First'), findsOneWidget);
        expect(scroll.offset, lessThan(200.0));
        expect(find.textContaining('Second'), findsNothing);
        // Mutation that fails this test: looking up the mounted anchor before
        // checking for a closed ancestor, which scrolls to the second `dup`.
      },
    );
  });
}

Future<bool> _anchor(
  WidgetTester tester,
  MarkdownController controller,
  String slug, {
  bool reveal = false,
}) async {
  final Future<bool> result = controller.scrollToAnchor(
    slug,
    duration: Duration.zero,
    revealCollapsed: reveal,
  );
  await _settle(tester);
  return result;
}

/// Blocks of the documents in `ids` whose mounted box intersects the viewport.
MarkdownBlockRange _geometricRange(
  WidgetTester tester,
  List<String> ids,
  Rect viewport,
) {
  int first = -1;
  int last = -1;
  for (int i = 0; i < ids.length; i++) {
    final Finder finder = find.byKey(ValueKey<String>(ids[i]));
    if (finder.evaluate().isEmpty) {
      continue;
    }
    final Rect rect = tester.getRect(finder);
    if (rect.bottom > viewport.top + 0.01 &&
        rect.top < viewport.bottom - 0.01) {
      first = first < 0 ? i : first;
      last = i;
    }
  }
  return first < 0
      ? MarkdownBlockRange.empty
      : MarkdownBlockRange(startBlockIndex: first, endBlockIndex: last + 1);
}

MarkdownDocument _blockDocument(int count, {bool frontmatter = false}) =>
    const MarkdownEngine().parse(
      '${frontmatter ? '---\ntitle: x\n---\n\n' : ''}'
      '${_spacers(count, 'Block')}',
      options: const MarkdownOptions.extended(),
    );

void visibleBlocksTests() {
  group('the block registry of a view with initialPlace and no controller', () {
    const MarkdownReadingPlace place = MarkdownReadingPlace(blockIndex: 98);

    Future<ScrollController> mountView(
      WidgetTester tester, {
      required bool reads,
      required List<ValueListenable<MarkdownBlockRange>> captured,
    }) async {
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView(
            _tallDocument(),
            initialPlace: place,
            scrollController: scroll,
            delegates: reads
                ? MarkdownBuilderDelegates(
                    codeBlockBuilder:
                        (BuildContext context, CodeBlockNode node) {
                          captured.add(MarkdownBlockVisibility.of(context));
                          return const SizedBox(height: 40.0);
                        },
                  )
                : const MarkdownBuilderDelegates(),
          ),
        ),
      );
      await _settle(tester);
      return scroll;
    }

    testWidgets(
      'is kept once the place settles when a builder reads the range',
      (WidgetTester tester) async {
        final List<ValueListenable<MarkdownBlockRange>> captured =
            <ValueListenable<MarkdownBlockRange>>[];
        final ScrollController scroll = await mountView(
          tester,
          reads: true,
          captured: captured,
        );
        expect(captured, isNotEmpty);
        final ValueListenable<MarkdownBlockRange> range = captured.first;
        expect(captured.toSet().length, 1);
        expect(range.value.contains(98), isTrue);
        scroll.jumpTo(0.0);
        await _settle(tester);
        expect(range.value.contains(98), isFalse);
        expect(range.value.startBlockIndex, 0);
        // Mutation that fails this test: dropping the _registryWanted check in
        // _onRegistryPlaceSettled, which disposes the registry the reader holds
        // so the next read is served by a second one.
      },
    );

    testWidgets(
      'is dropped once the place settles when nothing reads the range',
      (WidgetTester tester) async {
        final ScrollController scroll = await mountView(
          tester,
          reads: false,
          captured: <ValueListenable<MarkdownBlockRange>>[],
        );
        // ignore: invalid_use_of_protected_member
        expect(scroll.hasListeners, isFalse);
        // Mutation that fails this test: dropping the registry only when a
        // reader is absent inverted, so the registry of a view that never reads
        // the range stays attached to the scroll controller.
      },
    );
  });

  group('visibleBlocks', () {
    Rect viewportRect(WidgetTester tester) =>
        tester.getRect(find.byType(SizedBox).first);

    testWidgets('first read, scroll notifications and document updates', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _blockDocument(100, frontmatter: true);
      final List<String> ids = <String>[
        for (final MarkdownBlockNode b in doc.blocks) b.blockId,
      ];
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            controller: controller,
            scrollController: scroll,
          ),
        ),
      );
      final Rect view = viewportRect(tester);
      // The first read after the frame already reflects the layout.
      final MarkdownBlockRange initial = controller.visibleBlocks.value;
      expect(initial, _geometricRange(tester, ids, view));
      expect(initial.startBlockIndex, 0);
      expect(initial.endBlockIndex, greaterThan(3));

      int notifications = 0;
      controller.visibleBlocks.addListener(() => notifications++);
      final double firstBottom = tester
          .getRect(find.byKey(ValueKey<String>(ids[0])))
          .bottom;
      const double within = 0.5;
      expect(firstBottom, greaterThan(within * 2));
      scroll.jumpTo(within);
      await tester.pump();
      expect(notifications, 0);
      expect(controller.visibleBlocks.value, initial);

      scroll.jumpTo(firstBottom + 1.0);
      await tester.pump();
      expect(notifications, 1);
      expect(
        controller.visibleBlocks.value,
        _geometricRange(tester, ids, view),
      );
      expect(controller.visibleBlocks.value.startBlockIndex, 1);
      // Mutation that fails this test: notifying on every scroll tick, or
      // not recomputing after the layout that follows the scroll.

      // A shorter document never leaves the range out of bounds in a
      // synchronous listener.
      int? observedEnd;
      void observe() => observedEnd =
          controller.visibleBlocks.value.endBlockIndex <=
              controller.document.blocks.length
          ? 0
          : controller.visibleBlocks.value.endBlockIndex;
      controller.addListener(observe);
      controller.updateDocument(_blockDocument(2));
      expect(
        controller.visibleBlocks.value.endBlockIndex,
        lessThanOrEqualTo(2),
      );
      controller.removeListener(observe);
      expect(observedEnd == null || observedEnd == 0, isTrue);
      // Mutation that fails this test: leaving the range unclamped until the
      // next frame.
    });

    for (final _Host host in <_Host>[_Host.view, _Host.sliver]) {
      for (final bool preRead in <bool>[false, true]) {
        testWidgets(
          'blocks resizing in place move the range with no scroll or extent change on $host (range read ${preRead ? 'before' : 'after'} the first frame)',
          (WidgetTester tester) async {
            final MarkdownDocument doc = engine().parse(
              <String>[for (int i = 0; i < 5; i++) '```text\nc$i\n```\n']
                  .join('\n'),
            );
            // Block heights summing to one value before and after, so that
            // the scroll extent, the scroll offset and the set of mounted
            // blocks are all unchanged.
            final ValueNotifier<List<double>> heights =
                ValueNotifier<List<double>>(<double>[
                  100.0,
                  100.0,
                  100.0,
                  100.0,
                  100.0,
                ]);
            addTearDown(heights.dispose);
            final MarkdownController controller = MarkdownController();
            addTearDown(controller.dispose);
            if (preRead) {
              controller.visibleBlocks;
            }
            final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
              codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
                final int index = int.parse(node.literal.trim().substring(1));
                return ValueListenableBuilder<List<double>>(
                  valueListenable: heights,
                  builder: (
                    BuildContext _,
                    List<double> value,
                    Widget? child,
                  ) => SizedBox(height: value[index]),
                );
              },
            );
            await tester.pumpWidget(
              _app(
                host == _Host.view
                    ? MarkdownView.document(
                        document: doc,
                        controller: controller,
                        delegates: delegates,
                      )
                    : CustomScrollView(
                        slivers: <Widget>[
                          SliverMarkdownDocument(
                            document: doc,
                            controller: controller,
                            delegates: delegates,
                          ),
                        ],
                      ),
              ),
            );
            await tester.pump();
            await tester.pump();
            expect(controller.visibleBlocks.value.startBlockIndex, 0);
            expect(controller.visibleBlocks.value.endBlockIndex, 3);

            heights.value = <double>[250.0, 100.0, 100.0, 50.0, 0.0];
            await tester.pump();
            await tester.pump();
            expect(controller.visibleBlocks.value.startBlockIndex, 0);
            expect(controller.visibleBlocks.value.endBlockIndex, 2);
            // Mutation that fails this test: assigning null to
            // _RenderMarkdownSliverList.onLayoutSettled in
            // _applyLayoutSettledCallback, or (for a range read before the
            // sliver mounts) dropping the post-frame retry in
            // setLayoutSettledCallback.
          },
        );
      }
    }

    testWidgets('a hidden frontmatter block moves the range without a scroll', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _blockDocument(100, frontmatter: true);
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      late StateSetter rebuild;
      bool show = true;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return MarkdownView.document(
                document: doc,
                controller: controller,
                showFrontmatter: show,
              );
            },
          ),
        ),
      );
      expect(controller.visibleBlocks.value.startBlockIndex, 0);
      rebuild(() => show = false);
      await tester.pump();
      await tester.pump();
      expect(controller.visibleBlocks.value.startBlockIndex, 1);
      // Mutation that fails this test: deduplicating by the sliver-local
      // indices, which do not change when the frontmatter block is hidden.
    });

    testWidgets(
      'swapping the controller resets the old range and seeds the new',
      (WidgetTester tester) async {
        final MarkdownDocument doc = _blockDocument(100);
        final MarkdownController a = MarkdownController();
        final MarkdownController b = MarkdownController();
        addTearDown(a.dispose);
        addTearDown(b.dispose);
        late StateSetter rebuild;
        MarkdownController current = a;
        await tester.pumpWidget(
          _app(
            StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                return MarkdownView.document(
                  key: const ValueKey<String>('view'),
                  document: doc,
                  controller: current,
                );
              },
            ),
          ),
        );
        expect(a.visibleBlocks.value.isNotEmpty, isTrue);
        final ValueListenable<MarkdownBlockRange> bRange = b.visibleBlocks;
        expect(bRange.value.isEmpty, isTrue);
        rebuild(() => current = b);
        await tester.pump();
        await tester.pump();
        expect(a.visibleBlocks.value.isEmpty, isTrue);
        expect(b.visibleBlocks.value.isNotEmpty, isTrue);
        expect(b.visibleBlocks.value.startBlockIndex, 0);
        // Mutation that fails this test: skipping the recompute when the
        // controller of a mounted view changes.
      },
    );

    testWidgets(
      'a column in a SingleChildScrollView reports what intersects the viewport',
      (WidgetTester tester) async {
        final MarkdownDocument doc = _blockDocument(100);
        final List<String> ids = <String>[
          for (final MarkdownBlockNode b in doc.blocks) b.blockId,
        ];
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _app(
            SingleChildScrollView(
              child: MarkdownView.document(
                document: doc,
                controller: controller,
                scrollable: false,
              ),
            ),
          ),
        );
        final MarkdownBlockRange range = controller.visibleBlocks.value;
        expect(range, _geometricRange(tester, ids, viewportRect(tester)));
        expect(range.endBlockIndex, lessThan(100));
        expect(range.endBlockIndex, greaterThan(1));
        // Mutation that fails this test: reporting every mounted block of a
        // non-scrolling column as visible.
      },
    );

    testWidgets(
      'a settled builder reading the range moves a canvas tail to widgets',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        MarkdownBlockRange? seen;
        await tester.pumpWidget(
          _app(
            MarkdownView.streaming(
              controller: stream,
              delegates: MarkdownBuilderDelegates(
                mathBlockBuilder: (BuildContext context, MathBlockNode node) {
                  final ValueListenable<MarkdownBlockRange> range =
                      MarkdownBlockVisibility.of(context);
                  return ValueListenableBuilder<MarkdownBlockRange>(
                    valueListenable: range,
                    builder:
                        (
                          BuildContext _,
                          MarkdownBlockRange value,
                          Widget? child,
                        ) {
                          seen = value;
                          return const Text('settled math');
                        },
                  );
                },
              ),
            ),
          ),
        );
        stream.append(
          r'$$x$$'
          '\n\nTrailing plain ',
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        await tester.pump();
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsNothing);
        expect(
          seen,
          const MarkdownBlockRange(startBlockIndex: 0, endBlockIndex: 2),
        );
        // Mutation that fails this test: leaving the canvas tail mounted, which
        // registers no tail block with the range.
      },
    );

    testWidgets('a builder reads the range of a view without a controller', (
      WidgetTester tester,
    ) async {
      final List<MarkdownBlockRange> seen = <MarkdownBlockRange>[];
      final MarkdownDocument doc = engine().parse(
        '```text\ncode\n```\n\n${_spacers(40)}',
      );
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            delegates: MarkdownBuilderDelegates(
              codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
                final ValueListenable<MarkdownBlockRange> range =
                    MarkdownBlockVisibility.of(context);
                return ValueListenableBuilder<MarkdownBlockRange>(
                  valueListenable: range,
                  builder:
                      (
                        BuildContext _,
                        MarkdownBlockRange value,
                        Widget? child,
                      ) {
                        seen.add(value);
                        return Text(
                          'range ${value.startBlockIndex}-${value.endBlockIndex}',
                        );
                      },
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(seen, isNotEmpty);
      final MarkdownBlockRange last = seen.last;
      expect(last.startBlockIndex, 0);
      expect(last.endBlockIndex, greaterThan(1));
      expect(find.text('range 0-${last.endBlockIndex}'), findsOneWidget);
      expect(
        () => MarkdownBlockVisibility.of(
          tester.element(find.byType(MaterialApp)),
        ),
        throwsFlutterError,
      );
      // Mutation that fails this test: MarkdownBlockVisibility.maybeOf not
      // finding the enclosing MarkdownView when no controller is given.
    });
  });
}

MarkdownEngine engine() => const MarkdownEngine();
