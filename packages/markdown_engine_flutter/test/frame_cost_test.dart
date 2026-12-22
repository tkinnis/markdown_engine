// What a frame of a reading view paints: a row of a scrolling view becomes
// its own repaint boundary once its parent has repainted it unchanged twice,
// so after two frames a scroll frame paints only the rows entering the
// viewport and an edit paints only the edited block, while a first build and
// a theme change add no layer, a decorated row's anchor is its boundary, and
// the non-scrolling column host keeps its rows in one layer. An edit to a
// long document reads no block it keeps to find its rows, a theme change
// with no rest omitted leaves the document notice as it is, a view mounts
// the notice only while it draws, and a block column built again unchanged
// keeps its layout.
//
// Each test names the mutation that fails it.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderObject, debugOnProfilePaint;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/container_rows.dart'
    show MarkdownRowTable;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show
        FirstChildBaselineColumn,
        MarkdownRowPadding,
        RenderFirstChildBaselineColumn,
        RenderMarkdownRowBox;
import 'package:markdown_engine_flutter/src/sliver_markdown_document.dart'
    show debugBlockIdMapCount;

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

String _paragraphs(int n) =>
    <String>[for (int i = 0; i < n; i++) 'Paragraph $i holds a line of words.']
        .join('\n\n');

/// Runs [frame] with every painted [RenderMarkdownParagraph] recorded.
Future<Set<RenderMarkdownParagraph>> _painted(
  Future<void> Function() frame,
) async {
  final Set<RenderMarkdownParagraph> painted = <RenderMarkdownParagraph>{};
  debugOnProfilePaint = (RenderObject o) {
    if (o is RenderMarkdownParagraph) {
      painted.add(o);
    }
  };
  try {
    await frame();
  } finally {
    debugOnProfilePaint = null;
  }
  return painted;
}

/// Repaint boundaries between [leaf] and its nearest enclosing viewport.
int _boundariesAbove(RenderObject leaf) {
  int count = 0;
  for (RenderObject? o = leaf.parent; o != null; o = o.parent) {
    if (o is RenderAbstractViewport) {
      return count;
    }
    if (o.isRepaintBoundary) {
      count++;
    }
  }
  return count;
}

Iterable<RenderMarkdownParagraph> _leaves(WidgetTester tester) =>
    tester.renderObjectList<RenderMarkdownParagraph>(
      find.byType(MarkdownParagraphLeaf),
    );

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 800, height: 600, child: child)),
);

void main() {
  // Mutation: never promote a row (return early from
  // `RenderMarkdownRowBox._promote`).
  testWidgets('after two scroll frames a scroll frame paints only the rows '
      'entering the viewport', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      _app(MarkdownView(_paragraphs(300), scrollController: scroll)),
    );
    for (int i = 1; i <= 2; i++) {
      scroll.jumpTo(5.0 * i);
      await tester.pump();
    }
    final Set<RenderMarkdownParagraph> third = await _painted(() async {
      scroll.jumpTo(15);
      await tester.pump();
    });
    final Set<RenderMarkdownParagraph> fourth = await _painted(() async {
      scroll.jumpTo(20);
      await tester.pump();
    });
    expect(third.length, greaterThan(10));
    expect(fourth.intersection(third), isEmpty);
    for (final RenderMarkdownParagraph leaf in third) {
      expect(_boundariesAbove(leaf), 1);
    }
  });

  // Mutations: count a paint that follows a change inside the row (drop the
  // `!_ownChange` term in `RenderMarkdownRowBox.paint`); record no change in
  // `RenderMarkdownRowBox.markNeedsPaint`.
  testWidgets('a first build and eight theme toggles give no row a layer', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument doc = const MarkdownEngine().parse(_paragraphs(60));
    for (int i = 0; i <= 8; i++) {
      await tester.pumpWidget(
        _app(
          MarkdownView.document(
            document: doc,
            theme: i.isEven
                ? const MarkdownThemeData.light()
                : const MarkdownThemeData.dark(),
          ),
        ),
      );
      await tester.pump();
    }
    expect(_leaves(tester).length, greaterThan(10));
    for (final RenderMarkdownParagraph leaf in _leaves(tester)) {
      expect(_boundariesAbove(leaf), 0);
    }
  });

  // Mutation: promote after one unchanged repaint (`promotionThreshold = 1`).
  testWidgets('a row gets its layer after its second unchanged repaint', (
    WidgetTester tester,
  ) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      _app(MarkdownView(_paragraphs(100), scrollController: scroll)),
    );
    final RenderMarkdownParagraph first = _leaves(tester).first;
    scroll.jumpTo(1);
    await tester.pump();
    await tester.pump();
    expect(_boundariesAbove(first), 0);
    scroll.jumpTo(2);
    await tester.pump();
    await tester.pump();
    expect(_boundariesAbove(first), 1);
  });

  // Mutation: keep a promoted row's layer when it stops being adaptive (drop
  // the demotion in the `RenderMarkdownRowBox.adaptive` setter).
  testWidgets('a promoted row that stops being adaptive drops its layer in '
      'place', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    Widget host({required bool adaptive}) => _app(
      SingleChildScrollView(
        controller: scroll,
        child: Column(
          children: <Widget>[
            MarkdownRowPadding(
              padding: EdgeInsets.zero,
              adaptive: adaptive,
              child: const SizedBox(height: 100, child: Text('row')),
            ),
            const SizedBox(height: 2000),
          ],
        ),
      ),
    );
    await tester.pumpWidget(host(adaptive: true));
    final Element element = tester.element(find.byType(MarkdownRowPadding));
    final RenderMarkdownRowBox box = tester.renderObject(
      find.byType(MarkdownRowPadding),
    );
    for (int i = 1; i <= 2; i++) {
      scroll.jumpTo(i.toDouble());
      await tester.pump();
    }
    await tester.pump();
    expect(box.isPromoted, isTrue);
    expect(box.debugLayer, isNotNull);

    await tester.pumpWidget(host(adaptive: false));
    expect(tester.element(find.byType(MarkdownRowPadding)), same(element));
    expect(tester.renderObject(find.byType(MarkdownRowPadding)), same(box));
    expect(box.isPromoted, isFalse);
    expect(box.isRepaintBoundary, isFalse);
    expect(box.debugLayer, isNull);
  });

  // Mutation: as the first test; without promoted rows the edit repaints
  // every visible paragraph.
  testWidgets('after warm-up edits an edit to one visible block paints only '
      'that block', (WidgetTester tester) async {
    final String src = _paragraphs(40);
    IncrementalParseResult r = _parser.parseIncremental(src);
    await tester.pumpWidget(_app(MarkdownView.document(document: r.document)));
    IncrementalParseResult key(IncrementalParseResult r) {
      final int at =
          r.document.source.indexOf('Paragraph 5') + 'Paragraph 5'.length;
      return _parser.parseIncremental(
        '${r.document.source.substring(0, at)}x'
        '${r.document.source.substring(at)}',
        previousResult: r,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
      );
    }

    for (int i = 0; i < 3; i++) {
      r = key(r);
      await tester.pumpWidget(
        _app(MarkdownView.document(document: r.document)),
      );
    }
    r = key(r);
    final Set<RenderMarkdownParagraph> painted = await _painted(
      () =>
          tester.pumpWidget(_app(MarkdownView.document(document: r.document))),
    );
    expect(painted.map((RenderMarkdownParagraph p) => p.leafText), <String>[
      'Paragraph 5xxxx holds a line of words.',
    ]);
  });

  // Mutations: read the row table without the table before the edit
  // (`previous` left out in the sliver's `_splitRowTableOf`), so every edit
  // scans the document; find a kept row's index in a map of every block id
  // (the cached row index left unread in `_visibleIndexOf`).
  testWidgets('an edit to one paragraph of a 600-paragraph document scans '
      'no block list for its rows and maps no block id to find the rows it '
      'keeps', (WidgetTester tester) async {
    IncrementalParseResult r = _parser.parseIncremental(_paragraphs(600));
    await tester.pumpWidget(_app(MarkdownView.document(document: r.document)));
    final int scans = MarkdownRowTable.debugScanCount;
    final int maps = debugBlockIdMapCount;
    for (int i = 0; i < 4; i++) {
      final int at =
          r.document.source.indexOf('Paragraph 3') + 'Paragraph 3'.length;
      r = _parser.parseIncremental(
        '${r.document.source.substring(0, at)}x'
        '${r.document.source.substring(at)}',
        previousResult: r,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
      );
      await tester.pumpWidget(
        _app(MarkdownView.document(document: r.document)),
      );
    }
    expect(MarkdownRowTable.debugScanCount, scans);
    expect(debugBlockIdMapCount, maps);
    expect(
      _leaves(tester).map((RenderMarkdownParagraph p) => p.leafText),
      contains('Paragraph 3xxxx holds a line of words.'),
    );
  });

  // Mutation: notify the notice of every theme change
  // (`_DocumentNoticeSource.update` compares the theme whether or not the
  // rest is omitted).
  testWidgets('eight theme toggles of a view with no rest omitted rebuild no '
      'document notice', (WidgetTester tester) async {
    final MarkdownDocument doc = const MarkdownEngine().parse(_paragraphs(60));
    final ValueNotifier<bool> dark = ValueNotifier<bool>(false);
    addTearDown(dark.dispose);
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<bool>(
          valueListenable: dark,
          builder: (BuildContext context, bool isDark, Widget? _) =>
              MarkdownView.document(
                document: doc,
                theme: isDark
                    ? const MarkdownThemeData.dark()
                    : const MarkdownThemeData.light(),
              ),
        ),
      ),
    );
    int notices = 0;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      if (element.widget is SliverMarkdownOmissionNotice) {
        notices++;
      }
    };
    try {
      for (int i = 0; i < 8; i++) {
        dark.value = !dark.value;
        await tester.pump();
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(_leaves(tester).length, greaterThan(10));
    expect(notices, 0);
  });

  // Mutations: mount the notice sliver whether or not it draws
  // (`if (noticeDraws) notice` in `_buildScrollableShell` made
  // unconditional), or the non-scrolling shell's notice whether or not the
  // rest is omitted.
  testWidgets('a view mounts its document notice only while the notice '
      'draws', (WidgetTester tester) async {
    final MarkdownDocument whole = const MarkdownEngine().parse(_paragraphs(6));
    final MarkdownDocument cut = MarkdownEngine(
      defaultOptions: MarkdownOptions(
        budgets: const MarkdownBudgets(maxBlocks: 2),
      ),
    ).parse(_paragraphs(6));
    expect(whole.omittedRest, isNull);
    expect(cut.omittedRest, isNotNull);
    // An empty notice sliver has no extent, so offstage widgets are found
    // too.
    final Finder sliverNotice = find.byType(
      SliverMarkdownOmissionNotice,
      skipOffstage: false,
    );
    final Finder boxNotice = find.byType(
      MarkdownOmissionNotice,
      skipOffstage: false,
    );

    await tester.pumpWidget(_app(MarkdownView.document(document: whole)));
    expect(sliverNotice, findsNothing);
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: whole,
          padding: const EdgeInsets.only(bottom: 24.0),
        ),
      ),
    );
    expect(sliverNotice, findsOneWidget);
    await tester.pumpWidget(_app(MarkdownView.document(document: cut)));
    expect(sliverNotice, findsOneWidget);
    await tester.pumpWidget(_app(MarkdownView.document(document: whole)));
    expect(sliverNotice, findsNothing);

    await tester.pumpWidget(
      _app(MarkdownView.document(document: whole, scrollable: false)),
    );
    expect(boxNotice, findsNothing);
    await tester.pumpWidget(
      _app(MarkdownView.document(document: cut, scrollable: false)),
    );
    expect(boxNotice, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());

    final StreamingMarkdownController stream = StreamingMarkdownController();
    addTearDown(stream.dispose);
    await tester.pumpWidget(_app(MarkdownView.streaming(controller: stream)));
    for (final String chunk in <String>['# Title\n\n', 'Some ', 'words.']) {
      stream.append(chunk);
      await tester.pump();
      expect(find.byType(MarkdownView), findsOneWidget);
      expect(sliverNotice, findsNothing);
    }
    stream.finish();
    await tester.pump();
    expect(sliverNotice, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Mutation: set the column's direction after `Flex.updateRenderObject`
  // has set the one `Flex` reads (null for a centred column), so every
  // update turns it twice and lays the column out again.
  testWidgets('a block column built again unchanged keeps its layout', (
    WidgetTester tester,
  ) async {
    // A new column each pump, so the second pump updates its box.
    Widget column() => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: FirstChildBaselineColumn(
          children: <Widget>[const SizedBox(width: 40, height: 10)],
        ),
      ),
    );
    await tester.pumpWidget(column());
    final RenderFirstChildBaselineColumn box = tester
        .renderObject<RenderFirstChildBaselineColumn>(
          find.byType(FirstChildBaselineColumn),
        );
    expect(box.textDirection, TextDirection.ltr);
    await tester.pumpWidget(column(), phase: EnginePhase.build);
    expect(box.debugNeedsLayout, isFalse);
    expect(box.textDirection, TextDirection.ltr);
  });

  // A decorated row's anchor is its boundary from the first frame, and its
  // padding box never becomes one. Mutation: keep a decorated row's padding
  // box adaptive (`adaptiveRowBoundaries: hostAdaptiveRows` in the sliver),
  // so a scrolled row nests its own layer in its anchor's.
  testWidgets('a decorated view has one boundary per row, and a decoration '
      'change adds none', (WidgetTester tester) async {
    final ValueNotifier<Set<String>> marked = ValueNotifier<Set<String>>(
      <String>{},
    );
    addTearDown(marked.dispose);
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final MarkdownBlockDecorations decorations = MarkdownBlockDecorations(
      blockIds: marked,
      painter: (Canvas canvas, MarkdownBlockDecorationDetails details) {},
    );
    final MarkdownDocument doc = const MarkdownEngine().parse(_paragraphs(100));
    await tester.pumpWidget(
      _app(
        MarkdownView.document(
          document: doc,
          scrollController: scroll,
          blockDecorations: decorations,
        ),
      ),
    );
    scroll.jumpTo(300);
    await tester.pump();
    final List<RenderMarkdownParagraph> shown = _leaves(tester).toList();
    expect(shown.length, greaterThan(5));
    for (final RenderMarkdownParagraph leaf in shown) {
      expect(_boundariesAbove(leaf), 1);
    }
    final Set<RenderMarkdownParagraph> scrolled = await _painted(() async {
      for (int i = 1; i <= 3; i++) {
        scroll.jumpTo(300.0 + i);
        await tester.pump();
      }
    });
    expect(scrolled.intersection(shown.toSet()), isEmpty);
    for (final RenderMarkdownParagraph leaf in _leaves(tester)) {
      expect(_boundariesAbove(leaf), 1);
    }
    marked.value = <String>{doc.blocks[12].blockId};
    await tester.pump();
    for (final RenderMarkdownParagraph leaf in _leaves(tester)) {
      expect(_boundariesAbove(leaf), 1);
    }
  });

  // Mutation: give the column host's rows a boundary without a decoration
  // hook (`isRepaintBoundary` on every row it builds).
  testWidgets('the non-scrolling column host keeps its rows in one layer, and '
      'one per row with a decoration hook', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final MarkdownDocument doc = const MarkdownEngine().parse(_paragraphs(200));
    final ValueNotifier<Set<String>> marked = ValueNotifier<Set<String>>(
      <String>{},
    );
    addTearDown(marked.dispose);
    for (final bool hook in <bool>[false, true]) {
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            controller: scroll,
            child: MarkdownView.document(
              document: doc,
              scrollable: false,
              blockDecorations: hook
                  ? MarkdownBlockDecorations(
                      blockIds: marked,
                      painter: (
                        Canvas canvas,
                        MarkdownBlockDecorationDetails d,
                      ) {},
                    )
                  : null,
            ),
          ),
        ),
      );
      for (double y = 0; y < scroll.position.maxScrollExtent; y += 900) {
        scroll.jumpTo(y);
        await tester.pump();
      }
      final Iterable<RenderMarkdownParagraph> leaves = _leaves(tester);
      expect(leaves.length, 200);
      for (final RenderMarkdownParagraph leaf in leaves) {
        expect(_boundariesAbove(leaf), hook ? 1 : 0, reason: 'hook: $hook');
      }
      scroll.jumpTo(0);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
