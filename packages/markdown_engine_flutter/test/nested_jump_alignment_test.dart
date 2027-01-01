// Jumps that put a block nested inside another block at the viewport top
// under MarkdownRenderOptions.alignNestedBlocks: landing per host, unbuilt
// and closed containers, virtualized items, slug parity, nested places and
// their round trips, the default path left untouched, and the anchor
// registry's lifecycle.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_anchor_registry.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerAnchorRegistryCount;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf;
import 'package:markdown_engine_flutter/src/flow_padding.dart';

const Size _viewport = Size(600.0, 300.0);
const MarkdownEngine _engine = MarkdownEngine();
const MarkdownRenderOptions _aligned = MarkdownRenderOptions(
  alignNestedBlocks: true,
);

/// One source line that wraps over many visual lines.
String _long(String word) => List<String>.filled(120, word).join(' ');

/// Headings nested in a quote, a list item, an alert, an open `<details>`
/// body, a deep list item and a footnote, each after content tall in pixels
/// and short in lines; one duplicate-name `<a id>` above the quote heading.
String _nestedDocument() {
  final StringBuffer b = StringBuffer()
    ..writeln('# Nested headings')
    ..writeln()
    ..writeln('Intro.')
    ..writeln()
    ..writeln('> <a id="quote-heading"></a>Quote lead ${_long('quote')}')
    ..writeln('>')
    ..writeln('> ## Quote heading')
    ..writeln('>')
    ..writeln('> Tail line one')
    ..writeln('> tail line two')
    ..writeln('> tail line three')
    ..writeln('> tail line four')
    ..writeln()
    ..writeln('- Item lead ${_long('item')}')
    ..writeln()
    ..writeln('  ### Item heading')
    ..writeln()
    ..writeln('  Item tail.')
    ..writeln()
    ..writeln('> [!NOTE]')
    ..writeln('> Alert lead ${_long('alert')}')
    ..writeln('>')
    ..writeln('> ### Alert heading')
    ..writeln()
    ..writeln('<details open>')
    ..writeln('<summary>Open summary</summary>')
    ..writeln()
    ..writeln('Details lead ${_long('details')}')
    ..writeln()
    ..writeln('### Details heading')
    ..writeln()
    ..writeln('</details>')
    ..writeln()
    ..writeln('- Outer')
    ..writeln('  - Inner')
    ..writeln('    - Deep lead ${_long('deep')}')
    ..writeln()
    ..writeln('      #### Deep heading')
    ..writeln()
    ..writeln('Text with a note[^n].')
    ..writeln();
  for (int i = 0; i < 60; i++) {
    b
      ..writeln('Filler paragraph $i.')
      ..writeln();
  }
  b
    ..writeln('[^n]: Note lead ${_long('note')}')
    ..writeln()
    ..writeln('    #### Note heading');
  return b.toString();
}

/// A closed and an open `<details>` inside resolved HTML blocks, each with a
/// heading after a tall paragraph.
String _htmlDetailsDocument() {
  final StringBuffer b = StringBuffer()
    ..writeln('Intro.')
    ..writeln()
    ..writeln('<div>')
    ..writeln('<details>')
    ..writeln('<summary>Closed summary</summary>')
    ..writeln('<p>Closed lead ${_long('closed')}</p>')
    ..writeln('<h3>Closed heading</h3>')
    ..writeln('</details>')
    ..writeln('</div>')
    ..writeln()
    ..writeln('<div>')
    ..writeln('<details open>')
    ..writeln('<summary>Open summary</summary>')
    ..writeln('<p>Open lead ${_long('open')}</p>')
    ..writeln('<h3>Html heading</h3>')
    ..writeln('</details>')
    ..writeln('</div>')
    ..writeln();
  for (int i = 0; i < 60; i++) {
    b
      ..writeln('Filler paragraph $i.')
      ..writeln();
  }
  return b.toString();
}

String _corpus(String name) =>
    File('../../corpus/github/inputs/$name.md').readAsStringSync();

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

enum _Host { view, sliver, columnInScrollView }

Widget _host(
  _Host host,
  MarkdownDocument doc,
  MarkdownController controller,
  ScrollController scroll, {
  MarkdownRenderOptions renderOptions = _aligned,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) => switch (host) {
  _Host.view => MarkdownView.document(
    document: doc,
    controller: controller,
    scrollController: scroll,
    renderOptions: renderOptions,
    delegates: delegates,
  ),
  _Host.sliver => CustomScrollView(
    controller: scroll,
    slivers: <Widget>[
      SliverMarkdownDocument(
        document: doc,
        controller: controller,
        renderOptions: renderOptions,
        delegates: delegates,
      ),
    ],
  ),
  _Host.columnInScrollView => SingleChildScrollView(
    controller: scroll,
    child: MarkdownView.document(
      document: doc,
      controller: controller,
      scrollable: false,
      renderOptions: renderOptions,
      delegates: delegates,
    ),
  ),
};

/// Mounts [doc] on [host] and returns its controller and scroll controller.
Future<(MarkdownController, ScrollController)> _mount(
  WidgetTester tester,
  _Host host,
  MarkdownDocument doc, {
  MarkdownRenderOptions renderOptions = _aligned,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) async {
  final MarkdownController controller = MarkdownController();
  addTearDown(controller.dispose);
  final ScrollController scroll = ScrollController();
  addTearDown(scroll.dispose);
  await tester.pumpWidget(
    _app(
      _host(
        host,
        doc,
        controller,
        scroll,
        renderOptions: renderOptions,
        delegates: delegates,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller, scroll);
}

Finder _anchorOf(String blockId) => find.byWidgetPredicate(
  (Widget w) => w is MarkdownBlockAnchor && w.blockId == blockId,
  skipOffstage: false,
);

/// The attached render box of the nested block [blockId].
RenderBox _anchorBox(WidgetTester tester, String blockId) => tester
    .renderObjectList<RenderBox>(_anchorOf(blockId))
    .lastWhere((RenderBox box) => box.attached && box.hasSize);

/// Scroll-offset top of [box] in its viewport.
double _boxTop(RenderBox box) =>
    RenderAbstractViewport.of(box).getOffsetToReveal(box, 0.0).offset;

/// Top of the nested block [blockId] on the screen. Two jumps to one block
/// that lay out different rows on the way give it different scroll offsets,
/// as those rest on the heights estimated above it, and the same top here.
double _screenTop(WidgetTester tester, String blockId) =>
    _anchorBox(tester, blockId).localToGlobal(Offset.zero).dy;

double _clamped(ScrollController scroll, double offset) => offset.clamp(
  scroll.position.minScrollExtent,
  scroll.position.maxScrollExtent,
);

/// Every nested heading of [doc] with the line it starts on.
List<({String id, int line, String text})> _nestedHeadings(
  MarkdownDocument doc,
) {
  final List<({String id, int line, String text})> out =
      <({String id, int line, String text})>[];
  final Set<String> seen = <String>{};
  final int lines = doc.source.split('\n').length;
  for (int line = 1; line <= lines; line++) {
    final List<MarkdownBlockNode> path = doc.blockPathAtLine(line);
    if (path.length > 1 &&
        path.last is HeadingNode &&
        seen.add(path.last.blockId)) {
      out.add((
        id: path.last.blockId,
        line: path.last.span.startLine,
        text: (path.last as HeadingNode).text,
      ));
    }
  }
  return out;
}

Future<void> _jumpTo(WidgetTester tester, Future<bool> jump) async {
  await tester.pumpAndSettle();
  expect(await jump, isTrue);
  await tester.pumpAndSettle();
}

/// The ids of every block a view builds below the top level: children of
/// containers, items, footnote definitions, definitions and open details,
/// and HTML fragment children under [resolveHtml].
List<String> _builtNestedIds(
  MarkdownDocument doc,
  MarkdownController controller, {
  required bool resolveHtml,
}) {
  final List<String> ids = <String>[];
  void visit(MarkdownBlockNode node, {required bool top}) {
    if (!top) {
      ids.add(node.blockId);
    }
    final List<MarkdownBlockNode> children = switch (node) {
      BlockQuoteNode() => node.children,
      AlertNode() => node.children,
      ListNode() => node.items,
      ListItemNode() => node.children,
      DetailsBlockNode() =>
        controller.isDetailsOpen(node.blockId)
            ? node.children
            : const <MarkdownBlockNode>[],
      AlignedBlockNode() => node.children,
      FigureBlockNode() => node.children,
      FootnoteDefinitionNode() => node.children,
      FootnoteSectionNode() => node.definitions,
      DefinitionListNode() => <MarkdownBlockNode>[
        for (final DefinitionGroup g in node.groups)
          for (final List<MarkdownBlockNode> d in g.definitions) ...d,
      ],
      HtmlBlockNode() =>
        resolveHtml ? node.resolvedBlocks : const <MarkdownBlockNode>[],
      _ => const <MarkdownBlockNode>[],
    };
    for (final MarkdownBlockNode child in children) {
      visit(child, top: false);
    }
  }

  for (final MarkdownBlockNode block in doc.blocks) {
    visit(block, top: true);
  }
  return ids;
}

int _count(Finder finder) => finder.evaluate().length;

void main() {
  group('a line in a nested block puts that block at the top', () {
    for (final _Host host in _Host.values) {
      testWidgets('every nested heading on $host', (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse(_nestedDocument());
        final (MarkdownController controller, ScrollController scroll) =
            await _mount(tester, host, doc);
        final List<({String id, int line, String text})> headings =
            _nestedHeadings(doc);
        expect(headings.map((h) => h.text), <String>[
          'Quote heading',
          'Item heading',
          'Alert heading',
          'Details heading',
          'Deep heading',
          'Note heading',
        ]);
        for (final ({String id, int line, String text}) h in headings) {
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(tester, controller.scrollToLine(h.line));
          final double expected = _clamped(
            scroll,
            _boxTop(_anchorBox(tester, h.id)),
          );
          expect(scroll.offset, closeTo(expected, 0.5), reason: h.text);
          expect(controller.readingPlace.nestedBlockId, h.id, reason: h.text);
          expect(controller.lineOfPlace(controller.readingPlace), h.line);
        }
        // Mutation that fails this test: computing `raw` from the container
        // `target` even when a nested anchor is found (dropping the nested
        // substitution in `_convergeViewportToPlace`).
      });

      testWidgets('a lone simple paragraph of a quote on $host', (
        WidgetTester tester,
      ) async {
        final StringBuffer src = StringBuffer('Intro.\n\n- Item\n\n');
        src.writeln('  > First ${_long('lone')}');
        src.writeln('  > second ${_long('lone')}');
        src.writeln('  > third ${_long('lone')}');
        src.writeln();
        for (int i = 0; i < 40; i++) {
          src.writeln('Filler $i.\n');
        }
        final MarkdownDocument doc = _engine.parse(src.toString());
        final (MarkdownController controller, ScrollController scroll) =
            await _mount(tester, host, doc);
        final List<MarkdownBlockNode> path = doc.blockPathAtLine(5);
        expect(path.last, isA<ParagraphNode>());
        expect(path[path.length - 2], isA<BlockQuoteNode>());
        final ParagraphNode para = path.last as ParagraphNode;
        for (final int line in <int>[5, 7]) {
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(tester, controller.scrollToLine(line));
          final RenderBox box = _anchorBox(tester, para.blockId);
          final double f = line == 5 ? 0.0 : 1.0 - 0.25 / 2;
          expect(
            scroll.offset,
            closeTo(_clamped(scroll, _boxTop(box) + f * box.size.height), 0.5),
          );
        }
        // Mutation that fails this test: keeping the quote fast path with
        // the registry on (the paragraph has no anchor and the quote stands
        // in, landing 10 px above the paragraph at its first line).
      });
    }
  });

  testWidgets('a nested heading inside an unmounted top-level block', (
    WidgetTester tester,
  ) async {
    final StringBuffer src = StringBuffer();
    for (int i = 0; i < 110; i++) {
      src.writeln('Paragraph $i.\n');
    }
    src
      ..writeln('> Lead ${_long('far')}')
      ..writeln('>')
      ..writeln('> ## Far heading')
      ..writeln();
    for (int i = 0; i < 20; i++) {
      src.writeln('Tail $i.\n');
    }
    final MarkdownDocument doc = _engine.parse(src.toString());
    final (MarkdownController controller, ScrollController scroll) =
        await _mount(tester, _Host.view, doc);
    final ({String id, int line, String text}) h = _nestedHeadings(doc).single;
    expect(_count(_anchorOf(h.id)), 0);
    await _jumpTo(tester, controller.scrollToLine(h.line));
    expect(scroll.offset, closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5));
    // Mutation that fails this test: looking up the nested anchor only on
    // the first hop (the block is not mounted then).
  });

  group('closed disclosures', () {
    testWidgets('revealCollapsed opens the disclosure and aligns the heading', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(
        _htmlDetailsDocument(),
        options: const MarkdownOptions(resolveHtml: true),
      );
      final (MarkdownController controller, ScrollController scroll) =
          await _mount(tester, _Host.view, doc);
      final List<MarkdownBlockNode> path = doc.blockPathAtLine(7);
      expect(path.map((b) => b.runtimeType), <Type>[
        HtmlBlockNode,
        AlignedBlockNode,
        DetailsBlockNode,
        HeadingNode,
      ]);
      expect(controller.isDetailsOpen(path[2].blockId), isFalse);
      await _jumpTo(tester, controller.scrollToLine(7, revealCollapsed: true));
      expect(controller.isDetailsOpen(path[2].blockId), isTrue);
      expect(
        scroll.offset,
        closeTo(_boxTop(_anchorBox(tester, path.last.blockId)), 0.5),
      );
      // The open disclosure's heading is aligned too.
      final List<MarkdownBlockNode> open = doc.blockPathAtLine(15);
      expect(open.last, isA<HeadingNode>());
      await _jumpTo(tester, controller.scrollToLine(15));
      expect(
        scroll.offset,
        closeTo(_boxTop(_anchorBox(tester, open.last.blockId)), 0.5),
      );
      // Mutation that fails this test: measuring before the reveal's frame
      // wait (the heading is not built yet and the disclosure stands in).
    });

    testWidgets(
      'without revealCollapsed the closed disclosure stands in at its top',
      (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse(
          _htmlDetailsDocument(),
          options: const MarkdownOptions(resolveHtml: true),
        );
        final (MarkdownController controller, ScrollController scroll) =
            await _mount(tester, _Host.view, doc);
        final List<MarkdownBlockNode> path = doc.blockPathAtLine(7);
        await _jumpTo(tester, controller.scrollToLine(7));
        expect(controller.isDetailsOpen(path[2].blockId), isFalse);
        expect(_count(_anchorOf(path.last.blockId)), 0);
        expect(
          scroll.offset,
          closeTo(_boxTop(_anchorBox(tester, path[2].blockId)), 0.5),
        );
        // Mutations that fail this test: falling back to the approach fraction
        // instead of the innermost anchored ancestor; a closed `<details>`
        // stand-in taking the line's fraction of its lines.
      },
    );

    testWidgets(
      'a line jump whose document is replaced during the reveal frame '
      'reports the new line',
      (WidgetTester tester) async {
        const MarkdownOptions options = MarkdownOptions(resolveHtml: true);
        final MarkdownDocument first = _engine.parse(
          _htmlDetailsDocument(),
          options: options,
        );
        final MarkdownDocument shifted = reconcileBlockIds(
          first,
          _engine.parse(
            'Inserted.\n\n${_htmlDetailsDocument()}',
            options: options,
          ),
        );
        final List<MarkdownBlockNode> before = first.blockPathAtLine(7);
        final List<MarkdownBlockNode> after = shifted.blockPathAtLine(9);
        expect(after.last, isA<HeadingNode>());
        expect(after.last.blockId, before.last.blockId);
        expect(after.first.blockId, before.first.blockId);
        final (MarkdownController controller, ScrollController scroll) =
            await _mount(tester, _Host.view, first);
        final Future<bool> jump = controller.scrollToLine(
          7,
          duration: Duration.zero,
          revealCollapsed: true,
        );
        await tester.pumpWidget(
          _app(_host(_Host.view, shifted, controller, scroll)),
        );
        await _jumpTo(tester, jump);
        expect(controller.readingPlace.nestedBlockId, after.last.blockId);
        expect(controller.lineOfPlace(controller.readingPlace), 9);
        expect(
          scroll.offset,
          closeTo(
            _clamped(scroll, _boxTop(_anchorBox(tester, after.last.blockId))),
            0.5,
          ),
        );
        // Mutation that fails this test: seeding the nested path in
        // scrollToLine whatever the document (`if (true)` for the
        // `!documentChanged` guard), so the path found in the replaced
        // document is recorded against the current one and the place reads
        // the replaced document's line.
      },
    );
  });

  testWidgets('a nested heading in an unmounted item of a virtualized list', (
    WidgetTester tester,
  ) async {
    final StringBuffer src = StringBuffer('Intro.\n\n');
    for (int i = 0; i < 60; i++) {
      if (i == 40) {
        src
          ..writeln('- Lead ${_long('virtual')}')
          ..writeln()
          ..writeln('  ### Item forty heading')
          ..writeln();
      } else {
        src
          ..writeln('- Item $i')
          ..writeln();
      }
    }
    src.writeln('After.');
    final MarkdownDocument doc = _engine.parse(src.toString());
    const MarkdownRenderOptions options = MarkdownRenderOptions(
      alignNestedBlocks: true,
      virtualizeContainerItems: true,
    );
    final (MarkdownController controller, ScrollController scroll) =
        await _mount(tester, _Host.view, doc, renderOptions: options);
    final ({String id, int line, String text}) h = _nestedHeadings(doc).single;
    expect(_count(_anchorOf(h.id)), 0);
    await _jumpTo(tester, controller.scrollToLine(h.line));
    expect(scroll.offset, closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5));
    final MarkdownReadingPlace place = controller.readingPlace;
    final ListNode list = doc.blocks[1] as ListNode;
    expect(place.itemIndex, 40);
    expect(place.itemId, list.items[40].blockId);
    expect(place.nestedBlockId, h.id);
    final double landed = _screenTop(tester, h.id);
    scroll.jumpTo(0.0);
    await tester.pumpAndSettle();
    await _jumpTo(tester, controller.jumpToPlace(place));
    expect(_screenTop(tester, h.id), closeTo(landed, 0.5));
    expect(controller.readingPlace, place);
    // Mutation that fails this test: taking the approach fraction from the
    // list's span instead of the item's, which mounts the wrong item.
  });

  group('slug and line land on the same pixel', () {
    for (final _Host host in _Host.values) {
      testWidgets('nested headings on $host', (WidgetTester tester) async {
        final StringBuffer filler = StringBuffer();
        for (int i = 0; i < 200; i++) {
          filler.writeln('Filler $i.\n');
        }
        final String source =
            '${_nestedDocument()}\n'
            '$filler\n${_corpus('outline-nested-headings-quotes-lists')}\n'
            '$filler\n${_corpus('nav-details-closed-anchor-reveal')}\n'
            '$filler';
        final MarkdownDocument doc = _engine.parse(source);
        final (MarkdownController controller, ScrollController scroll) =
            await _mount(tester, host, doc);
        int compared = 0;
        for (final MarkdownOutlineItem item in doc.outline) {
          final List<MarkdownBlockNode> path = doc.blockPathAtLine(item.line);
          if (path.length < 2) {
            continue;
          }
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(
            tester,
            controller.scrollToLine(item.line, revealCollapsed: true),
          );
          final String target = path.last.blockId;
          final double byLine = _screenTop(tester, target);
          if (item.slug == 'quote-heading') {
            expect(
              scroll.offset,
              closeTo(_boxTop(_anchorBox(tester, target)), 0.5),
            );
          }
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(
            tester,
            controller.scrollToAnchor(item.slug, revealCollapsed: true),
          );
          final double bySlug = _screenTop(tester, target);
          if (item.slug == 'quote-heading') {
            // The `<a id>` above the heading takes the slug (first match
            // wins); the line reaches the heading itself.
            expect(bySlug, greaterThan(byLine + 100.0), reason: item.text);
          } else {
            expect(bySlug, closeTo(byLine, 0.01), reason: item.text);
            compared++;
          }
        }
        expect(compared, greaterThanOrEqualTo(7));
        // Mutations that fail this test: measuring the nested fraction
        // against the container span instead of `path.last.span`; wrapping
        // the anchor outside the list-item gap `Padding`; resolving the
        // duplicate-name heading through its slug.
      });
    }
  });

  group('nested places', () {
    testWidgets('every line round trips through readingPlace', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final (MarkdownController controller, ScrollController scroll) =
          await _mount(tester, _Host.view, doc);
      final List<int> lines = <int>[
        for (final ({String id, int line, String text}) h in _nestedHeadings(
          doc,
        ))
          h.line,
        9,
        10,
        11,
        12,
      ];
      expect(doc.blockPathAtLine(10).last, isA<ParagraphNode>());
      for (final int line in lines) {
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        await _jumpTo(tester, controller.scrollToLine(line));
        final MarkdownReadingPlace place = controller.readingPlace;
        expect(place.nestedBlockId, isNotNull, reason: 'line $line');
        final double landed = _screenTop(tester, place.nestedBlockId!);
        expect(controller.lineOfPlace(place), line, reason: 'line $line');
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        await _jumpTo(tester, controller.jumpToPlace(place));
        expect(
          _screenTop(tester, place.nestedBlockId!),
          closeTo(landed, 0.5),
          reason: 'line $line',
        );
        expect(controller.lineOfPlace(controller.readingPlace), line);
      }
      // Mutation that fails this test: `finish` setting a place built from
      // pixel metrics (dropping `nestedBlockId`), so `lineOfPlace`
      // interpolates over the top-level block.
    });

    testWidgets(
      'a nested place reads as its line on a view without the option',
      (WidgetTester tester) async {
        final MarkdownDocument doc = _engine.parse(_nestedDocument());
        final ({String id, int line, String text}) h = _nestedHeadings(doc)[1];
        final List<MarkdownBlockNode> path = doc.blockPathAtLine(h.line);
        final MarkdownReadingPlace place = MarkdownReadingPlace(
          blockIndex: doc.blocks.indexOf(path.first),
          blockId: path.first.blockId,
          nestedBlockId: h.id,
        );
        final (
          MarkdownController controller,
          ScrollController scroll,
        ) = await _mount(
          tester,
          _Host.view,
          doc,
          renderOptions: const MarkdownRenderOptions(),
        );
        expect(controller.lineOfPlace(place), h.line);
        await _jumpTo(tester, controller.scrollToLine(h.line));
        final double byLine = scroll.offset;
        final MarkdownReadingPlace lineReading = controller.readingPlace;
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        await _jumpTo(tester, controller.jumpToPlace(place));
        expect(scroll.offset, closeTo(byLine, 0.5));
        expect(controller.readingPlace, lineReading);
        expect(controller.readingPlace.nestedBlockId, isNull);

        // A heading inside item 40 of a 60-item list on a host that does not
        // virtualize.
        final StringBuffer src = StringBuffer('Intro.\n\n');
        for (int i = 0; i < 60; i++) {
          src.writeln(i == 40 ? '- Lead\n\n  ### Forty\n' : '- Item $i\n');
        }
        final MarkdownDocument listDoc = _engine.parse(src.toString());
        final ({String id, int line, String text}) forty = _nestedHeadings(
          listDoc,
        ).single;
        final ListNode list = listDoc.blocks[1] as ListNode;
        final MarkdownReadingPlace itemPlace = MarkdownReadingPlace(
          blockIndex: 1,
          blockId: list.blockId,
          itemId: list.items[40].blockId,
          itemIndex: 40,
          nestedBlockId: forty.id,
        );
        controller.updateDocument(listDoc);
        await tester.pumpWidget(
          _app(
            MarkdownView.document(
              document: listDoc,
              controller: controller,
              scrollController: scroll,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(controller.lineOfPlace(itemPlace), forty.line);
        await _jumpTo(tester, controller.scrollToLine(forty.line));
        final double fortyByLine = scroll.offset;
        scroll.jumpTo(0.0);
        await tester.pumpAndSettle();
        await _jumpTo(tester, controller.jumpToPlace(itemPlace));
        expect(scroll.offset, closeTo(fortyByLine, 0.5));
        expect(controller.readingPlace.nestedBlockId, isNull);
        expect(controller.readingPlace.itemIndex, isNull);
        // Mutations that fail this test: reading a nested `offsetFraction` as
        // the top-level fraction; resolving the item fields before the nested
        // field, so the nested fraction is binned as an item fraction.
      },
    );

    testWidgets('a slug jump reports the nested block that holds the target', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final ({String id, int line, String text}) h = _nestedHeadings(doc)[2];
      for (final bool aligned in <bool>[true, false]) {
        final (
          MarkdownController controller,
          ScrollController scroll,
        ) = await _mount(
          tester,
          _Host.view,
          doc,
          renderOptions: MarkdownRenderOptions(alignNestedBlocks: aligned),
        );
        await _jumpTo(tester, controller.scrollToAnchor('alert-heading'));
        await tester.pump(const Duration(milliseconds: 50));
        if (aligned) {
          expect(controller.readingPlace.nestedBlockId, h.id);
          expect(controller.lineOfPlace(controller.readingPlace), h.line);
        } else {
          expect(controller.readingPlace.nestedBlockId, isNull);
          final List<MarkdownBlockNode> path = doc.blockPathAtLine(h.line);
          final RenderBox top = tester.renderObject<RenderBox>(
            find.byKey(ValueKey<String>(path.first.blockId)),
          );
          final double fraction =
              (scroll.offset - _boxTop(top)) / top.size.height;
          expect(controller.readingPlace.blockId, path.first.blockId);
          expect(
            controller.readingPlace.offsetFraction,
            closeTo(fraction, 1e-6),
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
      // Mutation that fails this test: setting the nested place before
      // `ensureVisible` completes (the scroll sync overwrites it).
    });

    group('a slug jump whose document is replaced while it scrolls', () {
      /// Thirty paragraphs, a quote whose heading follows a lead, then thirty
      /// more paragraphs, with [lead] in front and the last [drop] fillers
      /// left out.
      String quoteSource({String lead = '', int drop = 0}) {
        final StringBuffer b = StringBuffer(lead);
        for (int i = 0; i < 30; i++) {
          b.writeln('Before $i.\n');
        }
        b.writeln('> Quote lead.\n>\n> ## Quote heading\n');
        for (int i = 0; i < 30 - drop; i++) {
          b.writeln('After $i.\n');
        }
        return b.toString();
      }

      /// Mounts [first], starts a slug jump to the quote heading, replaces the
      /// document with [next] while it animates, and returns the controller
      /// once the jump has returned [lands].
      Future<MarkdownController> jumpAcross(
        WidgetTester tester,
        MarkdownDocument first,
        MarkdownDocument next, {
        required bool lands,
      }) async {
        final (MarkdownController controller, ScrollController scroll) =
            await _mount(tester, _Host.view, first);
        final Future<bool> jump = controller.scrollToAnchor(
          'quote-heading',
          duration: const Duration(milliseconds: 300),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpWidget(
          _app(_host(_Host.view, next, controller, scroll)),
        );
        await tester.pumpAndSettle();
        expect(await jump, lands);
        await tester.pumpAndSettle();
        return controller;
      }

      testWidgets('a document without the target ends the jump and sets no '
          'nested place', (WidgetTester tester) async {
        final String source = quoteSource();
        final MarkdownDocument first = _engine.parse(source);
        expect(first.blocks[30], isA<BlockQuoteNode>());
        final MarkdownDocument cut = _engine.parse(
          source.substring(0, source.indexOf('> Quote lead.')),
        );
        expect(cut.blocks, hasLength(30));
        final MarkdownController controller = await jumpAcross(
          tester,
          first,
          cut,
          lands: false,
        );
        expect(controller.readingPlace.nestedBlockId, isNull);
        expect(controller.readingPlace.blockIndex, lessThan(30));
        // Mutation that fails this test: locking the nested place before the
        // jump checks that its document is still the one the slug was found
        // in (`target.topBlockIndex` into the shorter document throws a
        // `RangeError`).
      });

      testWidgets('a document that keeps the target locks it where its '
          'anchor resolves now', (WidgetTester tester) async {
        final MarkdownDocument first = _engine.parse(quoteSource());
        final MarkdownDocument shifted = reconcileBlockIds(
          first,
          _engine.parse(quoteSource(lead: 'Inserted.\n\n', drop: 1)),
        );
        expect(shifted.blocks, hasLength(first.blocks.length));
        final ({String id, int line, String text}) before = _nestedHeadings(
          first,
        ).single;
        final ({String id, int line, String text}) after = _nestedHeadings(
          shifted,
        ).single;
        expect(after.id, before.id);
        final BlockQuoteNode quote = shifted.blocks[31] as BlockQuoteNode;
        expect(quote.blockId, first.blocks[30].blockId);
        final MarkdownController controller = await jumpAcross(
          tester,
          first,
          shifted,
          lands: true,
        );
        expect(
          controller.readingPlace,
          MarkdownReadingPlace(
            blockIndex: 31,
            blockId: quote.blockId,
            nestedBlockId: after.id,
          ),
        );
        expect(controller.lineOfPlace(controller.readingPlace), after.line);
        // Mutation that fails this test: locking with the top-level index
        // and path the slug was found with (the place pairs the paragraph now
        // at index 30 with the heading's id).
      });
    });

    group('a place whose block id names no block', () {
      for (final bool aligned in <bool>[false, true]) {
        testWidgets('reads as the start of its fallback block, aligned '
            '$aligned', (WidgetTester tester) async {
          final StringBuffer src = StringBuffer();
          for (int i = 0; i < 30; i++) {
            src.writeln('Before $i.\n');
          }
          // The quote's first line holds no nested block, so a line jump to it
          // places the quote itself on every view.
          src
            ..writeln('>')
            ..writeln('> Quote lead ${_long('stale')}')
            ..writeln('>')
            ..writeln('> ## Stale heading')
            ..writeln('>');
          for (int i = 0; i < 20; i++) {
            src.writeln('> Quote tail line $i');
          }
          src.writeln();
          for (int i = 0; i < 30; i++) {
            src.writeln('After $i.\n');
          }
          final MarkdownDocument doc = _engine.parse(src.toString());
          final BlockQuoteNode quote = doc.blocks[30] as BlockQuoteNode;
          expect(doc.blockPathAtLine(quote.span.startLine), hasLength(1));
          final ({String id, int line, String text}) h = _nestedHeadings(doc)
              .single;
          final MarkdownReadingPlace stale = MarkdownReadingPlace(
            blockIndex: 30,
            blockId: 'no-such-block',
            offsetFraction: 0.9,
            nestedBlockId: h.id,
          );
          final (
            MarkdownController controller,
            ScrollController scroll,
          ) = await _mount(
            tester,
            _Host.view,
            doc,
            renderOptions: MarkdownRenderOptions(alignNestedBlocks: aligned),
          );
          final int line = controller.lineOfPlace(stale);
          expect(line, quote.span.startLine);
          await _jumpTo(tester, controller.scrollToLine(line));
          RenderBox quoteBox() => tester.renderObject<RenderBox>(
            find.byKey(ValueKey<String>(quote.blockId)),
          );
          final double byLine = quoteBox().localToGlobal(Offset.zero).dy;
          expect(
            scroll.offset,
            closeTo(_clamped(scroll, _boxTop(quoteBox())), 0.5),
          );
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(tester, controller.jumpToPlace(stale));
          expect(
            quoteBox().localToGlobal(Offset.zero).dy,
            closeTo(byLine, 0.5),
          );
          expect(
            controller.readingPlace,
            MarkdownReadingPlace(blockIndex: 30, blockId: quote.blockId),
          );
          expect(controller.lineOfPlace(controller.readingPlace), line);
          // Mutations that fail this test: keeping the nested fraction on a
          // block the place does not name (the jump lands 0.9 into the
          // quote); `lineOfPlace` resolving the nested id inside a block the
          // place does not name (it returns the heading's line).
        });
      }
    });

    testWidgets('a waiting nested place is reported as itself', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final ({String id, int line, String text}) h = _nestedHeadings(doc)[0];
      final List<MarkdownBlockNode> path = doc.blockPathAtLine(h.line);
      final MarkdownReadingPlace nested = MarkdownReadingPlace(
        blockIndex: doc.blocks.indexOf(path.first),
        blockId: path.first.blockId,
        nestedBlockId: h.id,
      );
      final MarkdownController controller = MarkdownController(
        initialDocument: doc,
        initialPlace: nested,
      );
      addTearDown(controller.dispose);
      expect(controller.readingPlace, nested);
      expect(controller.lineOfPlace(controller.readingPlace), h.line);
      controller.updateDocument(_engine.parse(doc.source));
      expect(controller.readingPlace, nested);
      expect(controller.lineOfPlace(controller.readingPlace), h.line);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _app(_host(_Host.view, controller.document, controller, scroll)),
      );
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5));
      expect(controller.lineOfPlace(controller.readingPlace), h.line);
      expect(controller.readingPlace.nestedBlockId, h.id);
      // Mutation that fails this test: `_resolvePlaceAgainstBlocks` building
      // the place without `nestedBlockId`.
    });

    testWidgets('a waiting item place keeps its item fields', (
      WidgetTester tester,
    ) async {
      final StringBuffer src = StringBuffer('Intro.\n\n');
      for (int i = 0; i < 60; i++) {
        src.writeln('- Item $i');
      }
      final MarkdownDocument doc = _engine.parse(src.toString());
      final ListNode list = doc.blocks[1] as ListNode;
      final MarkdownReadingPlace itemPlace = MarkdownReadingPlace(
        blockIndex: 1,
        blockId: list.blockId,
        offsetFraction: 0.5,
        itemId: list.items[40].blockId,
        itemIndex: 40,
      );
      final MarkdownController controller = MarkdownController(
        initialDocument: doc,
        initialPlace: itemPlace,
      );
      addTearDown(controller.dispose);
      expect(controller.readingPlace, itemPlace);
      controller.updateDocument(_engine.parse(doc.source));
      expect(controller.readingPlace, itemPlace);

      final MarkdownController moved = MarkdownController(
        initialDocument: doc,
        initialPlace: MarkdownReadingPlace(
          blockIndex: 1,
          blockId: 'gone',
          itemId: list.items[40].blockId,
          itemIndex: 40,
          nestedBlockId: 'gone-too',
        ),
      );
      addTearDown(moved.dispose);
      expect(moved.readingPlace.itemId, isNull);
      expect(moved.readingPlace.itemIndex, isNull);
      expect(moved.readingPlace.nestedBlockId, isNull);
      // Mutations that fail this test: `_resolvePlaceAgainstBlocks` dropping
      // the item fields; or carrying them across a block change.
    });

    testWidgets('the path of a nested place is walked once per document', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(_nestedDocument());
      final ({String id, int line, String text}) h = _nestedHeadings(doc)[0];
      final List<MarkdownBlockNode> path = doc.blockPathAtLine(h.line);
      final MarkdownReadingPlace place = MarkdownReadingPlace(
        blockIndex: doc.blocks.indexOf(path.first),
        blockId: path.first.blockId,
        nestedBlockId: h.id,
      );
      final MarkdownController controller = MarkdownController(
        initialDocument: doc,
      );
      addTearDown(controller.dispose);
      for (int i = 0; i < 100; i++) {
        expect(controller.lineOfPlace(place), h.line);
      }
      expect(controller.debugNestedPathWalks, 1);
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: _engine,
      );
      const String inserted = 'One.\n\nTwo.\n\n';
      final MarkdownDocument edited = incremental
          .parseIncremental(
            inserted + doc.source,
            previousDocument: doc,
            editStartOffset: 0,
            editOldEndOffset: 0,
            editNewEndOffset: inserted.length,
          )
          .document;
      expect(
        edited.blocks.map((MarkdownBlockNode b) => b.blockId),
        contains(path.first.blockId),
      );
      controller.updateDocument(edited);
      expect(controller.lineOfPlace(place), h.line + 4);
      expect(controller.debugNestedPathWalks, 2);
      final MarkdownReadingPlace stale = place.copyWith(
        nestedBlockId: 'missing',
      );
      expect(controller.lineOfPlace(stale), path.first.span.startLine + 4);
      expect(controller.lineOfPlace(stale), path.first.span.startLine + 4);
      expect(controller.debugNestedPathWalks, 3);
      // Mutations that fail this test: no cache (100 walks); the cache kept
      // across a document change (the unshifted line).
    });
  });

  group('the default path', () {
    final Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
      'default': const MarkdownOptions(),
      'commonMark': const MarkdownOptions.commonMark(),
      'gfm': const MarkdownOptions.gfm(),
      'extended': const MarkdownOptions.extended(),
    };
    for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
      for (final _Host host in _Host.values) {
        testWidgets('${preset.key} on $host builds no anchor', (
          WidgetTester tester,
        ) async {
          final MarkdownDocument doc = _engine.parse(
            '${_nestedDocument()}\n> Lone quote paragraph.\n',
            options: preset.value,
          );
          final (
            MarkdownController controller,
            ScrollController scroll,
          ) = await _mount(
            tester,
            host,
            doc,
            renderOptions: const MarkdownRenderOptions(),
          );
          expect(
            _count(find.byType(MarkdownBlockAnchor, skipOffstage: false)),
            0,
          );
          expect(
            _count(find.byType(MarkdownBlockScope, skipOffstage: false)),
            0,
          );
          expect(debugControllerAnchorRegistryCount(controller), 0);
          for (final BlockAnchorHostDebug state
              in tester.allStates.whereType<BlockAnchorHostDebug>()) {
            expect(state.debugAnchorRegistryCount, 0);
            expect(state.debugSpanHandleCount, 0);
          }
          final List<({String id, int line, String text})> headings =
              _nestedHeadings(doc);
          final List<MarkdownBlockNode> path = doc.blockPathAtLine(
            headings.first.line,
          );
          await _jumpTo(tester, controller.scrollToLine(headings.first.line));
          expect(controller.readingPlace.nestedBlockId, isNull);
          final RenderBox top = tester.renderObject<RenderBox>(
            find.byKey(ValueKey<String>(path.first.blockId)),
          );
          final SourceSpan span = path.first.span;
          final double f =
              (headings.first.line - span.startLine) /
              (span.endLine - span.startLine);
          expect(
            scroll.offset,
            closeTo(_clamped(scroll, _boxTop(top) + f * top.size.height), 0.5),
          );
          // Mutations that fail this test: `alignNestedBlocks` defaulting to
          // `true`; the registry created unconditionally; `nestedBlockWrap`
          // ignoring `blockAnchors == null`.
        });
      }
    }

    testWidgets('a lone simple quote paragraph stays one fast leaf', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse('> Lone quote paragraph.\n');
      await _mount(
        tester,
        _Host.view,
        doc,
        renderOptions: const MarkdownRenderOptions(),
      );
      final Finder containers = find.descendant(
        of: find.byType(MarkdownView),
        matching: find.byType(MarkdownFlowPadding),
      );
      expect(_count(containers), 0);
      await _mount(tester, _Host.view, doc);
      expect(_count(containers), 1);
      expect(_count(find.byType(MarkdownBlockAnchor)), 1);
      // Mutation that fails this test: skipping the quote fast path
      // unconditionally (a container padding box is built without the
      // option).
    });

    testWidgets('span roots without the option scope every nested block', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _engine.parse(
        '> Para.\n>\n> ## Heading\n\n- a\n- b\n\n```\ncode\n```\n',
      );
      await _mount(
        tester,
        _Host.view,
        doc,
        renderOptions: const MarkdownRenderOptions(),
        delegates: MarkdownBuilderDelegates(
          codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
              Text(node.literal),
        ),
      );
      expect(_count(find.byType(MarkdownBlockAnchor, skipOffstage: false)), 0);
      final int nested = _builtNestedIds(
        doc,
        MarkdownController(initialDocument: doc),
        resolveHtml: false,
      ).length;
      expect(
        _count(find.byType(MarkdownBlockScope, skipOffstage: false)),
        greaterThanOrEqualTo(nested),
      );
      // Mutation that fails this test: dropping bit 1 of `nestedBlockWrap`
      // (no scope under span roots).
    });

    test('the value types print and compare as the 0.2.1 values do', () {
      const MarkdownReadingPlace place = MarkdownReadingPlace(
        blockIndex: 2,
        blockId: 'b-3',
        offsetFraction: 0.25,
        itemId: 'b-3-i',
        itemIndex: 1,
      );
      expect(
        place.toString(),
        'MarkdownReadingPlace(blockIndex: 2, blockId: b-3, '
        'offsetFraction: 0.25, itemId: b-3-i, itemIndex: 1)',
      );
      expect(
        const MarkdownRenderOptions().toString(),
        'MarkdownRenderOptions(headingSemantics: '
        'MarkdownHeadingSemantics.all, copyTextStyle: '
        'MarkdownTextStyle.source, virtualizeContainerItems: true, '
        'followStreamEnd: false)',
      );
      expect(place.copyWith(), place);
      expect(place.copyWith().hashCode, place.hashCode);
      final MarkdownReadingPlace nested = place.copyWith(nestedBlockId: 'n');
      expect(nested, isNot(place));
      expect(nested.toString(), endsWith(', nestedBlockId: n)'));
      expect(nested.copyWith(offsetFraction: 0.5).nestedBlockId, 'n');
      expect(nested.copyWith(itemIndex: 2).nestedBlockId, isNull);
      expect(nested.copyWith(blockId: 'other').nestedBlockId, isNull);
      expect(_aligned, _aligned.copyWith());
      expect(_aligned.hashCode, _aligned.copyWith().hashCode);
      expect(_aligned, isNot(const MarkdownRenderOptions()));
      expect(_aligned.toString(), endsWith(', alignNestedBlocks: true)'));
      // Mutation that fails this test: the place's `toString` printing
      // `nestedBlockId: null`.
    });
  });

  group('switching the option', () {
    for (final _Host host in _Host.values) {
      for (final bool virtualize in <bool>[false, true]) {
        testWidgets('on and off on $host, virtualize $virtualize', (
          WidgetTester tester,
        ) async {
          final StringBuffer src = StringBuffer(_nestedDocument());
          for (int i = 0; i < 20; i++) {
            src.writeln('- Item $i\n\n  > quoted $i\n');
          }
          final MarkdownDocument doc = _engine.parse(src.toString());
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          final ScrollController scroll = ScrollController();
          addTearDown(scroll.dispose);
          Future<void> show(bool aligned) async {
            await tester.pumpWidget(
              _app(
                _host(
                  host,
                  doc,
                  controller,
                  scroll,
                  renderOptions: MarkdownRenderOptions(
                    alignNestedBlocks: aligned,
                    virtualizeContainerItems: virtualize,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          List<Type> renderTypes() {
            final List<Type> types = <Type>[];
            void visit(RenderObject node) {
              types.add(node.runtimeType);
              node.visitChildren(visit);
            }

            visit(tester.renderObject(find.byType(MaterialApp)));
            return types;
          }

          Future<void> scrollThrough() async {
            scroll.jumpTo(scroll.position.maxScrollExtent);
            await tester.pumpAndSettle();
            scroll.jumpTo(0.0);
            await tester.pumpAndSettle();
          }

          await show(false);
          await scrollThrough();
          final List<Type> never = renderTypes();
          await show(true);
          expect(debugControllerAnchorRegistryCount(controller), 1);
          expect(
            _count(find.byType(MarkdownBlockAnchor, skipOffstage: false)),
            greaterThan(0),
          );
          await scrollThrough();
          await show(false);
          expect(debugControllerAnchorRegistryCount(controller), 0);
          expect(
            _count(find.byType(MarkdownBlockAnchor, skipOffstage: false)),
            0,
          );
          expect(
            _count(find.byType(MarkdownBlockScope, skipOffstage: false)),
            0,
          );
          for (final BlockAnchorHostDebug state
              in tester.allStates.whereType<BlockAnchorHostDebug>()) {
            expect(state.debugAnchorRegistryCount, 0);
            expect(state.debugSpanHandleCount, 0);
          }
          expect(renderTypes(), never);
          final ({String id, int line, String text}) h = _nestedHeadings(doc)
              .first;
          await _jumpTo(tester, controller.scrollToLine(h.line));
          expect(controller.readingPlace.nestedBlockId, isNull);
          await show(true);
          scroll.jumpTo(0.0);
          await tester.pumpAndSettle();
          await _jumpTo(tester, controller.scrollToLine(h.line));
          expect(controller.readingPlace.nestedBlockId, h.id);
          expect(
            scroll.offset,
            closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5),
          );
          // Mutations that fail this test: the option creating span handles
          // (the registry added to `baseNeedsScope`); the host not
          // unregistering its registry when switched off; `blockAnchors`
          // left out of `MarkdownBlockRenderContext.==` (cached blocks keep
          // their anchors).
        });
      }
    }
  });

  group('a view without a controller', () {
    /// A code block whose builder reads [MarkdownBlockVisibility], so a view
    /// without a controller makes one to report the range, followed by the
    /// nested-heading document.
    String visibilitySource() => '```\ncode\n```\n\n${_nestedDocument()}';

    MarkdownBuilderDelegates visibilityReader(List<Object> reads) =>
        MarkdownBuilderDelegates(
          codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
            reads.add(MarkdownBlockVisibility.of(context));
            return const SizedBox(height: 40.0);
          },
        );

    void expectNoAnchors(WidgetTester tester) {
      expect(_count(find.byType(MarkdownBlockAnchor, skipOffstage: false)), 0);
      for (final BlockAnchorHostDebug state
          in tester.allStates.whereType<BlockAnchorHostDebug>()) {
        expect(state.debugAnchorRegistryCount, 0);
      }
    }

    testWidgets('tracks no anchor for the controller that reports '
        'visibility', (WidgetTester tester) async {
      final List<Object> reads = <Object>[];
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: _engine.parse(visibilitySource()),
            renderOptions: _aligned,
            delegates: visibilityReader(reads),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reads, isNotEmpty);
      expect(tester.allStates.whereType<BlockAnchorHostDebug>(), isNotEmpty);
      expectNoAnchors(tester);
      // Mutation that fails this test: the sliver registering with any
      // controller of its `MarkdownView` (the one made for
      // `MarkdownBlockVisibility` never jumps, yet every nested block gets an
      // anchor).
    });

    testWidgets('aligns its initialPlace, then drops the anchors when the '
        'controller stays for visibility', (WidgetTester tester) async {
      final MarkdownDocument doc = _engine.parse(visibilitySource());
      final ({String id, int line, String text}) h = _nestedHeadings(doc).first;
      final MarkdownBlockNode top = doc.blockPathAtLine(h.line).first;
      final List<Object> reads = <Object>[];
      final (
        MarkdownController reference,
        ScrollController referenceScroll,
      ) = await _mount(
        tester,
        _Host.view,
        doc,
        delegates: visibilityReader(reads),
      );
      await _jumpTo(tester, reference.scrollToLine(h.line));
      final double aligned = referenceScroll.offset;
      await tester.pumpWidget(const SizedBox());

      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      reads.clear();
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            scrollController: scroll,
            initialPlace: MarkdownReadingPlace(
              blockIndex: doc.blocks.indexOf(top),
              blockId: top.blockId,
              nestedBlockId: h.id,
            ),
            renderOptions: _aligned,
            delegates: visibilityReader(reads),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reads, isNotEmpty);
      expect(aligned, greaterThan(0.0));
      expect(scroll.offset, closeTo(aligned, 0.5));
      expectNoAnchors(tester);
      // Mutations that fail this test: the view leaving the settled
      // callback on the controller it keeps for visibility, or not
      // rebuilding its sliver after clearing it (the anchors stay for a
      // controller that never jumps again).
    });
  });

  testWidgets('a builder that drops the body leaves its block to stand in', (
    WidgetTester tester,
  ) async {
    final StringBuffer src = StringBuffer('Intro.\n\n> [!NOTE]\n');
    for (int i = 0; i < 9; i++) {
      src.writeln('> Body line $i');
    }
    src
      ..writeln('>')
      ..writeln('> ### Ninth line heading')
      ..writeln('>')
      ..writeln('> Last body line.')
      ..writeln();
    for (int i = 0; i < 40; i++) {
      src.writeln('Filler $i.\n');
    }
    final MarkdownDocument doc = _engine.parse(src.toString());
    final (
      MarkdownController controller,
      ScrollController scroll,
    ) = await _mount(
      tester,
      _Host.view,
      doc,
      delegates: MarkdownBuilderDelegates(
        alertBuilder: (BuildContext context, AlertNode node, Widget body) =>
            SizedBox(
              height: _viewport.height * 3,
              child: const Text('Replaced'),
            ),
      ),
    );
    final ({String id, int line, String text}) h = _nestedHeadings(doc).single;
    await _jumpTo(tester, controller.scrollToLine(h.line));
    final AlertNode alert = doc.blocks[1] as AlertNode;
    final RenderBox box = tester.renderObject<RenderBox>(
      find.byKey(ValueKey<String>(alert.blockId)),
    );
    final double fAlert =
        (h.line - alert.span.startLine) /
        (alert.span.endLine - alert.span.startLine);
    expect(fAlert, greaterThan(0.5));
    expect(
      scroll.offset,
      closeTo(_boxTop(box) + fAlert * box.size.height, 0.5),
    );
    // Mutations that fail this test: a stand-in at `0.0` (lands at the
    // alert top); returning without moving when no nested anchor is found.
  });

  testWidgets('an anchor reused for another block moves its registration', (
    WidgetTester tester,
  ) async {
    // A block quote's only child that becomes a heading takes a fresh id
    // while the quote keeps its own; the quote builds its child in the same
    // unkeyed slot, so the element that built the paragraph's anchor is
    // updated in place with the heading's id.
    final StringBuffer filler = StringBuffer();
    for (int i = 0; i < 40; i++) {
      filler.writeln('Filler $i.\n');
    }
    final String v1Source = 'Intro.\n\n> Quoted text.\n\n$filler';
    final MarkdownDocument v1 = _engine.parse(v1Source);
    final MarkdownDocument v2 = reconcileBlockIds(
      v1,
      _engine.parse(v1Source.replaceFirst('> Quoted text.', '> ## Quoted')),
    );
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    MarkdownBlockNode child(MarkdownDocument doc) =>
        (doc.blocks[1] as BlockQuoteNode).children.single;
    expect(v2.blocks[1].blockId, v1.blocks[1].blockId);
    expect(child(v2).blockId, isNot(child(v1).blockId));
    await tester.pumpWidget(_app(_host(_Host.view, v1, controller, scroll)));
    await tester.pumpAndSettle();
    final RenderBox paragraphBox = _anchorBox(tester, child(v1).blockId);
    await tester.pumpWidget(_app(_host(_Host.view, v2, controller, scroll)));
    await tester.pumpAndSettle();
    // The render box that held the paragraph holds the heading.
    expect(_anchorBox(tester, child(v2).blockId), same(paragraphBox));
    final MarkdownBlockAnchorRegistry registry = _registryOf(tester);
    expect(registry.debugAnchorsFor(child(v2).blockId), hasLength(1));
    expect(registry.debugAnchorsFor(child(v1).blockId), isEmpty);
    scroll.jumpTo(0.0);
    await tester.pumpAndSettle();
    await _jumpTo(tester, controller.scrollToLine(child(v2).span.startLine));
    expect(
      scroll.offset,
      closeTo(_boxTop(_anchorBox(tester, child(v2).blockId)), 0.5),
    );
    // Mutation that fails this test: the anchor reading its id only in
    // `createRenderObject` (the reused box stays registered under the
    // paragraph's id, so the heading has no anchor).
  });

  group('streaming', () {
    /// The document a stream of [chunks] ends with; a stream given the same
    /// chunks gives its blocks the same ids.
    MarkdownDocument streamedDocument(List<String> chunks) {
      final StreamingMarkdownController stream = StreamingMarkdownController();
      chunks.forEach(stream.append);
      stream.finish();
      return stream.document;
    }

    /// Forty paragraphs, a quote whose heading follows a tall lead, and forty
    /// more paragraphs, as three chunks: the quote's lead arrives in the
    /// first, its heading in the second.
    List<String> quoteChunks(String word) {
      final StringBuffer first = StringBuffer();
      for (int i = 0; i < 40; i++) {
        first.writeln('Streamed paragraph $i.\n');
      }
      first.writeln('> Quote lead ${_long(word)}\n>');
      final StringBuffer last = StringBuffer();
      for (int i = 0; i < 40; i++) {
        last.writeln('After paragraph $i.\n');
      }
      return <String>[
        first.toString(),
        '> ## Streamed heading\n\nBetween.\n\n',
        last.toString(),
      ];
    }

    /// The offset a document view of [doc] reaches for [line] when it
    /// aligns nested blocks.
    Future<double> alignedOffset(
      WidgetTester tester,
      MarkdownDocument doc,
      int line,
    ) async {
      final (MarkdownController reference, ScrollController scroll) =
          await _mount(tester, _Host.view, doc);
      await _jumpTo(tester, reference.scrollToLine(line));
      return scroll.offset;
    }

    testWidgets(
      'an initialPlace without a controller aligns a nested heading',
      (WidgetTester tester) async {
        final List<String> chunks = quoteChunks('alone');
        final MarkdownDocument finished = streamedDocument(chunks);
        final ({String id, int line, String text}) h = _nestedHeadings(finished)
            .single;
        final MarkdownBlockNode quote = finished.blockPathAtLine(h.line).first;
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _app(
            MarkdownView.streaming(
              controller: stream,
              scrollController: scroll,
              initialPlace: MarkdownReadingPlace(
                blockIndex: finished.blocks.indexOf(quote),
                nestedBlockId: h.id,
              ),
              renderOptions: _aligned,
            ),
          ),
        );
        for (final String chunk in chunks) {
          stream.append(chunk);
          await tester.pump();
        }
        stream.finish();
        await tester.pumpAndSettle();
        final double landed = scroll.offset;
        expect(landed, greaterThan(0.0));
        expect(
          landed,
          closeTo(await alignedOffset(tester, finished, h.line), 0.5),
        );
        // Mutation that fails this test: registering the anchor registry
        // with `widget.controller` only (the view's own controller gets none
        // and the place lands at the approach fraction).
      },
    );

    testWidgets('a settled nested heading is aligned in a hybrid tail', (
      WidgetTester tester,
    ) async {
      final List<String> chunks = quoteChunks('hybrid');
      final StreamingMarkdownController stream = StreamingMarkdownController();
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
            renderOptions: _aligned,
          ),
        ),
      );
      for (final String chunk in chunks) {
        stream.append(chunk);
        await tester.pump();
      }
      stream.append('Open tail ');
      await tester.pumpAndSettle();
      final ({String id, int line, String text}) h = _nestedHeadings(
        controller.document,
      ).single;
      await _jumpTo(tester, controller.scrollToLine(h.line));
      expect(scroll.offset, closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5));
      expect(controller.readingPlace.nestedBlockId, h.id);
      // Mutation that fails this test: the sliver of a streaming view not
      // carrying the registry on its render context (no anchors).
    });

    testWidgets('switching the option between chunks', (
      WidgetTester tester,
    ) async {
      final List<String> chunks = quoteChunks('toggle');
      final StreamingMarkdownController stream = StreamingMarkdownController();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      Future<void> show(bool aligned) async {
        await tester.pumpWidget(
          _app(
            MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
              scrollController: scroll,
              renderOptions: MarkdownRenderOptions(alignNestedBlocks: aligned),
            ),
          ),
        );
        await tester.pump();
      }

      await show(true);
      stream.append(chunks[0]);
      await tester.pump();
      stream.append(chunks[1]);
      await tester.pumpAndSettle();
      final ({String id, int line, String text}) h = _nestedHeadings(
        controller.document,
      ).single;
      await _jumpTo(tester, controller.scrollToLine(h.line));
      expect(debugControllerAnchorRegistryCount(controller), greaterThan(0));
      expect(controller.readingPlace.nestedBlockId, h.id);
      expect(
        _count(find.byType(MarkdownBlockAnchor, skipOffstage: false)),
        greaterThan(0),
      );

      await show(false);
      stream
        ..append(chunks[2])
        ..append('Open tail ');
      await tester.pumpAndSettle();
      scroll.jumpTo(0.0);
      await tester.pumpAndSettle();
      await _jumpTo(tester, controller.scrollToLine(h.line));
      expect(controller.readingPlace.nestedBlockId, isNull);
      expect(debugControllerAnchorRegistryCount(controller), 0);
      expect(_count(find.byType(MarkdownBlockAnchor, skipOffstage: false)), 0);
      expect(_count(find.byType(MarkdownBlockScope, skipOffstage: false)), 0);
      final Iterable<BlockAnchorHostDebug> hosts = tester.allStates
          .whereType<BlockAnchorHostDebug>();
      expect(hosts, isNotEmpty);
      for (final BlockAnchorHostDebug state in hosts) {
        expect(state.debugAnchorRegistryCount, 0);
        expect(state.debugSpanHandleCount, 0);
      }

      await show(true);
      stream.append('tail.\n\nMore after the switch.\n\n');
      await tester.pumpAndSettle();
      scroll.jumpTo(0.0);
      await tester.pumpAndSettle();
      await _jumpTo(tester, controller.scrollToLine(h.line));
      expect(controller.readingPlace.nestedBlockId, h.id);
      expect(scroll.offset, closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5));
      // Mutation that fails this test: a sliver that re-reads its registry
      // only while the option is on (switched off, it keeps its registry,
      // its anchors and its registration with the controller).
    });

    testWidgets('a nested initialPlace waits for its nested block', (
      WidgetTester tester,
    ) async {
      final List<String> chunks = quoteChunks('wait');
      final MarkdownDocument finished = streamedDocument(chunks);
      final ({String id, int line, String text}) h = _nestedHeadings(finished)
          .single;
      final int quoteIndex = finished.blocks.indexOf(
        finished.blockPathAtLine(h.line).first,
      );
      final MarkdownReadingPlace place = MarkdownReadingPlace(
        blockIndex: quoteIndex,
        nestedBlockId: h.id,
      );
      final StreamingMarkdownController stream = StreamingMarkdownController();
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
            initialPlace: place,
            renderOptions: _aligned,
          ),
        ),
      );
      stream.append(chunks.first);
      await tester.pump();
      await tester.pump();
      expect(controller.document.blocks[quoteIndex], isA<BlockQuoteNode>());
      expect(controller.readingPlace, place);
      expect(scroll.offset, 0.0);
      stream
        ..append(chunks[1])
        ..append(chunks[2]);
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(_boxTop(_anchorBox(tester, h.id)), 0.5));
      expect(controller.readingPlace.nestedBlockId, h.id);
      // Mutation that fails this test: `_hasPlaceTargetArrived` checking
      // only the top-level block (the jump runs on the first chunk and lands
      // in the quote's lead).
    });

    testWidgets('an item initialPlace waits for its item', (
      WidgetTester tester,
    ) async {
      final List<String> chunks = <String>[
        'Intro.\n\n',
        for (int part = 0; part < 6; part++)
          <String>[
            for (int i = part * 10; i < part * 10 + 10; i++) '- Item $i\n',
          ].join(),
        '\nAfter.\n\n',
      ];
      const MarkdownReadingPlace place = MarkdownReadingPlace(
        blockIndex: 1,
        itemIndex: 40,
      );
      final StreamingMarkdownController stream = StreamingMarkdownController();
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
            initialPlace: place,
          ),
        ),
      );
      for (final String chunk in chunks.take(4)) {
        stream.append(chunk);
        await tester.pump();
        await tester.pump();
      }
      expect(controller.document.blocks[1], isA<ListNode>());
      expect(controller.readingPlace, place);
      expect(scroll.offset, 0.0);
      for (final String chunk in chunks.skip(4)) {
        stream.append(chunk);
        await tester.pump();
      }
      stream.finish();
      await tester.pumpAndSettle();
      final ListNode shown = controller.document.blocks[1] as ListNode;
      expect(shown.items, hasLength(60));
      // A finished stream builds the rows a view of the finished document
      // builds, its long list item by item, so the jump lands on item 40's
      // own row.
      final RenderBox item = tester
          .renderObjectList<RenderBox>(
            find.byKey(ValueKey<String>(shown.items[40].blockId)),
          )
          .lastWhere((RenderBox box) => box.attached && box.hasSize);
      expect(scroll.offset, closeTo(_boxTop(item), item.size.height));
      // Mutation that fails this test: `_hasPlaceTargetArrived` ignoring the
      // item fields (the jump runs once the list arrives and lands at the
      // end of its first ten items).
    });
  });

  group('every built nested block has exactly one anchor', () {
    for (final bool resolveHtml in <bool>[false, true]) {
      testWidgets('resolveHtml $resolveHtml', (WidgetTester tester) async {
        final String source =
            '${_nestedDocument()}\n'
            '${_corpus('outline-nested-headings-quotes-lists')}\n'
            '${_corpus('nav-details-closed-anchor-reveal')}\n'
            '> Lone top-level quote paragraph.\n\n'
            '- Item\n\n  > Lone item quote paragraph.\n\n'
            'Term\n: Definition\n\n'
            '<div align="center">\n\nAligned\n\n</div>\n\n'
            '<figure>\n\n![a](b.png)\n\n<figcaption>C</figcaption>\n</figure>\n\n'
            '${_htmlDetailsDocument()}';
        final MarkdownDocument doc = _engine.parse(
          source,
          options: MarkdownOptions(resolveHtml: resolveHtml),
        );
        final (MarkdownController controller, _) = await _mount(
          tester,
          _Host.columnInScrollView,
          doc,
        );
        void openAll(List<MarkdownBlockNode> blocks) {
          for (final MarkdownBlockNode b in blocks) {
            if (b is DetailsBlockNode) {
              controller.setDetailsOpen(b.blockId, true);
              openAll(b.children);
            } else if (b is HtmlBlockNode && resolveHtml) {
              openAll(b.resolvedBlocks);
            }
          }
        }

        openAll(doc.blocks);
        await tester.pumpAndSettle();
        final List<String> expected = _builtNestedIds(
          doc,
          controller,
          resolveHtml: resolveHtml,
        )..sort();
        final List<String> registered = _registryOf(tester).debugRegisteredIds
          ..sort();
        expect(registered, expected);
        // Mutations that fail this test: keeping the quote fast path with
        // the registry on (the lone paragraph is missing);
        // `_buildHtmlChildBlock` suppressing only under span roots (fragment
        // children anchored under `resolveHtml: false`); no anchor at the
        // footnote-note wrap site.
      });
    }
  });

  group('the option moves no pixel', () {
    for (final _Host host in _Host.values) {
      testWidgets('render boxes on $host', (WidgetTester tester) async {
        final String source =
            '${_nestedDocument()}\n> Lone quote paragraph.\n\n'
            '- Item\n\n  > Lone item quote paragraph.\n';
        final MarkdownDocument doc = _engine.parse(source);
        Future<Map<String, Rect>> rects(MarkdownRenderOptions options) async {
          await _mount(tester, host, doc, renderOptions: options);
          final Map<String, Rect> out = <String, Rect>{};
          int leafIndex = 0;
          void visit(RenderObject node) {
            if (node is MarkdownTextLeaf && node.attached) {
              final MarkdownTextLeaf leaf = node as MarkdownTextLeaf;
              final int length = leaf.leafText.length;
              if (length > 0) {
                final Rect? first = leaf.textRangeRect(0, 1);
                final Rect? last = leaf.textRangeRect(length - 1, length);
                final Offset origin = leaf.leafBox.localToGlobal(Offset.zero);
                final int i = leafIndex++;
                if (first != null) {
                  out['leaf $i first'] = first.shift(origin);
                }
                if (last != null) {
                  out['leaf $i last'] = last.shift(origin);
                }
              }
            }
            node.visitChildren(visit);
          }

          visit(tester.renderObject(find.byType(MaterialApp)));
          for (final MarkdownBlockNode block in doc.blocks) {
            final Finder f = find.byKey(
              ValueKey<String>(block.blockId),
              skipOffstage: false,
            );
            for (final RenderBox box in tester.renderObjectList<RenderBox>(f)) {
              if (box.attached && box.hasSize) {
                out[block.blockId] = box.localToGlobal(Offset.zero) & box.size;
              }
            }
          }
          return out;
        }

        final Map<String, Rect> off = await rects(
          const MarkdownRenderOptions(),
        );
        final Map<String, Rect> on = await rects(_aligned);
        expect(on.keys.toSet(), off.keys.toSet());
        for (final String key in off.keys) {
          expect(on[key], off[key], reason: key);
        }
        // Mutations that fail this test: an anchor that does not forward
        // `computeDistanceToActualBaseline` (list markers shift); a general
        // quote path whose insets differ from the fast path's.
      });
    }
  });
}

MarkdownBlockAnchorRegistry _registryOf(WidgetTester tester) {
  final MarkdownBlockAnchor anchor = tester
      .widgetList<MarkdownBlockAnchor>(
        find.byType(MarkdownBlockAnchor, skipOffstage: false),
      )
      .first;
  return anchor.registry;
}
