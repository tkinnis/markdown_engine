import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_gap.dart'
    show BlockEdge, marginTransparentAt;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        MarkdownBlockRenderContext,
        buildMarkdownBlockWidget,
        debugVisuallyEmptyCheckCount;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show MarkdownFlowPadding;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

/// The light theme with a 40 px ordered marker column. The test font draws
/// every glyph one em wide, so the default 26 px column wraps `1.` onto a
/// second line that hangs below the item's content; 40 px keeps the marker on
/// one line, as a proportional font does.
final MarkdownThemeData _theme = const MarkdownThemeData.light().copyWith(
  listMetrics: const MarkdownThemeData.light().listMetrics.copyWith(
    orderedMarkerMinWidth: 40.0,
  ),
);

final MarkdownOptions _githubOptions = const MarkdownOptions.github();

final MarkdownOptions _engineOptions = const MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

const double _tolerance = 0.5;

/// The eight-level quote of the showcase's deep-nesting section: one
/// paragraph per level before its child quote.
const String _showcaseQuote =
    '> Level 1 quote\n'
    '> > Level 2\n'
    '> > > Level 3\n'
    '> > > > Level 4\n'
    '> > > > > Level 5\n'
    '> > > > > > Level 6\n'
    '> > > > > > > Level 7\n'
    '> > > > > > > > Level 8, with a sentence long enough to wrap several '
    'times at the narrow width so the minimum text width is exercised.';

/// Whether [w] draws a blockquote's box: a multi-block quote's padding box or
/// a single-paragraph quote's text leaf, each with the quote's background
/// and start bar.
bool _isQuoteBox(Widget w) {
  if (w is MarkdownFlowPadding) {
    final BoxDecoration? decoration = w.decoration;
    final BoxBorder? border = decoration?.border;
    return decoration?.color == _theme.effectiveBlockquoteBackground &&
        border is BorderDirectional &&
        border.start.color == _theme.effectiveBlockquoteBorder;
  }
  if (w is MarkdownParagraphLeaf) {
    return w.chrome.backgroundColor == _theme.effectiveBlockquoteBackground &&
        w.chrome.startBorderColor == _theme.effectiveBlockquoteBorder;
  }
  return false;
}

/// Outermost first: wider boxes first, then by top and start.
int _outerFirst(Rect a, Rect b) {
  final int byWidth = b.width.compareTo(a.width);
  if (byWidth != 0) {
    return byWidth;
  }
  final int byTop = a.top.compareTo(b.top);
  return byTop != 0 ? byTop : a.left.compareTo(b.left);
}

/// The global rects of every blockquote box on screen, outermost first.
List<Rect> _widgetQuoteRects(WidgetTester tester) {
  final List<Rect> rects = <Rect>[
    for (final Element e in find.byWidgetPredicate(_isQuoteBox).evaluate())
      (e.renderObject! as RenderBox).localToGlobal(Offset.zero) &
          (e.renderObject! as RenderBox).size,
  ]..sort(_outerFirst);
  return rects;
}

/// [rects] moved so the first (outermost) rect starts at the origin.
List<Rect> _relative(List<Rect> rects) {
  final Offset origin = rects.first.topLeft;
  return <Rect>[for (final Rect r in rects) r.shift(-origin)];
}

/// A text leaf whose plain text contains [text].
Finder _leaf(String text) => find
    .byWidgetPredicate(
      (Widget w) => w is MarkdownParagraphLeaf && w.plainText.contains(text),
    )
    .first;

Future<void> _pumpWidgetView(
  WidgetTester tester,
  String markdown, {
  MarkdownOptions? options,
  double width = 900.0,
}) async {
  tester.view.physicalSize = Size(width + 100.0, 2400.0);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 2400.0,
            child: MarkdownView(
              markdown,
              key: ValueKey<String>(markdown),
              options: options,
              theme: _theme,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

Future<List<Rect>> _widgetRects(
  WidgetTester tester,
  String markdown, {
  MarkdownOptions? options,
}) async {
  await _pumpWidgetView(tester, markdown, options: options);
  return _widgetQuoteRects(tester);
}

/// The quote rects the streaming canvas lays out for [markdown]'s first
/// block, relative to the outermost quote, outermost first. A closing
/// paragraph follows [markdown], since a one-block stream is drawn by the
/// widget path.
Future<List<Rect>> _canvasRects(WidgetTester tester, String markdown) async {
  tester.view.physicalSize = const Size(1000.0, 2400.0);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final StreamingMarkdownController controller = StreamingMarkdownController();
  addTearDown(controller.dispose);
  controller.append('$markdown\n\nend');
  controller.finish();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 900.0,
            height: 2400.0,
            child: MarkdownView.streaming(
              key: ValueKey<String>('canvas $markdown'),
              controller: controller,
              theme: _theme,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  final RenderMarkdownStreamingCanvas canvas = tester
      .renderObject<RenderMarkdownStreamingCanvas>(
        find.byType(MarkdownStreamingCanvasLeaf),
      );
  final List<Rect> rects = canvas.debugBlockQuoteRects(0).toList()
    ..sort(_outerFirst);
  expect(rects, isNotEmpty, reason: 'the canvas draws $markdown');
  return _relative(rects);
}

void _expectSharedTop(List<Rect> rects, {String? reason}) {
  for (int i = 1; i < rects.length; i++) {
    expect(
      rects[i].top,
      moreOrLessEquals(rects.first.top, epsilon: _tolerance),
      reason: '${reason ?? ''} quote $i top',
    );
  }
}

void _expectSharedBottom(List<Rect> rects, {String? reason}) {
  for (int i = 1; i < rects.length; i++) {
    expect(
      rects[i].bottom,
      moreOrLessEquals(rects.first.bottom, epsilon: _tolerance),
      reason: '${reason ?? ''} quote $i bottom',
    );
  }
}

/// The height of a one-line body paragraph.
Future<double> _paragraphHeight(WidgetTester tester, String text) async {
  await _pumpWidgetView(tester, text);
  return tester.getSize(_leaf(text)).height;
}

/// The kind of [node] among the sealed [MarkdownBlockNode] kinds.
Type _kindOf(MarkdownBlockNode node) => switch (node) {
  FrontmatterNode() => FrontmatterNode,
  HeadingNode() => HeadingNode,
  ParagraphNode() => ParagraphNode,
  CodeBlockNode() => CodeBlockNode,
  BlockQuoteNode() => BlockQuoteNode,
  AlertNode() => AlertNode,
  ListNode() => ListNode,
  ListItemNode() => ListItemNode,
  TableNode() => TableNode,
  ThematicBreakNode() => ThematicBreakNode,
  HtmlBlockNode() => HtmlBlockNode,
  AlignedBlockNode() => AlignedBlockNode,
  DetailsBlockNode() => DetailsBlockNode,
  FigureBlockNode() => FigureBlockNode,
  MathBlockNode() => MathBlockNode,
  DefinitionListNode() => DefinitionListNode,
  FootnoteDefinitionNode() => FootnoteDefinitionNode,
  FootnoteSectionNode() => FootnoteSectionNode,
};

/// A block kind's sample under [_engineOptions]: its markdown and the node of
/// that kind picked from the parse. A container sample holds the probe
/// quotes `Qtop` and `Qbottom` as its first and last quote.
typedef _EdgeSample = ({
  String markdown,
  MarkdownBlockNode Function(MarkdownDocument document) pick,
  bool holdsQuotes,
});

MarkdownBlockNode _first(MarkdownDocument d) => d.blocks.first;

MarkdownBlockNode _resolvedFirst(MarkdownDocument d) =>
    (d.blocks.first as HtmlBlockNode).resolvedBlocks.first;

final List<_EdgeSample> _edgeSamples = <_EdgeSample>[
  (markdown: '---\ntitle: x\n---\n\nBody', pick: _first, holdsQuotes: false),
  (markdown: '# Heading', pick: _first, holdsQuotes: false),
  (markdown: 'Paragraph', pick: _first, holdsQuotes: false),
  (markdown: '```\ncode\n```', pick: _first, holdsQuotes: false),
  (
    markdown:
        r'$$'
        '\nx\n'
        r'$$',
    pick: _first,
    holdsQuotes: false,
  ),
  (markdown: '---', pick: _first, holdsQuotes: false),
  (markdown: '> > Qtop\n>\n> > Qbottom', pick: _first, holdsQuotes: true),
  (
    markdown: '> [!NOTE]\n> > Qtop\n>\n> > Qbottom',
    pick: _first,
    holdsQuotes: true,
  ),
  (markdown: '- > Qtop\n\n  > Qbottom', pick: _first, holdsQuotes: true),
  (
    markdown: '- > Qtop\n\n  > Qbottom',
    pick: (MarkdownDocument d) => (d.blocks.first as ListNode).items.first,
    holdsQuotes: true,
  ),
  (
    markdown:
        '<table><tr><td><blockquote>Qtop</blockquote>'
        '<blockquote>Qbottom</blockquote></td></tr></table>',
    pick: _resolvedFirst,
    holdsQuotes: true,
  ),
  (
    markdown:
        '<div><blockquote>Qtop</blockquote>'
        '<blockquote>Qbottom</blockquote></div>',
    pick: _first,
    holdsQuotes: true,
  ),
  (
    markdown: '<div align="center">\n\n> Qtop\n\n> Qbottom\n\n</div>',
    pick: _first,
    holdsQuotes: true,
  ),
  (
    markdown:
        '<details open><summary>S</summary>\n\n> Qtop\n\n> Qbottom\n\n'
        '</details>',
    pick: _first,
    holdsQuotes: true,
  ),
  (
    markdown: '<figure>\n\n> Qtop\n\n> Qbottom\n\n</figure>',
    pick: _first,
    holdsQuotes: true,
  ),
  (
    markdown:
        '<dl><dt>Term</dt><dd><blockquote>Qtop</blockquote>'
        '<blockquote>Qbottom</blockquote></dd></dl>',
    pick: _resolvedFirst,
    holdsQuotes: true,
  ),
  (
    markdown: 'x[^1]\n\n[^1]: > Qtop\n\n    > Qbottom',
    pick: (MarkdownDocument d) =>
        (d.blocks.last as FootnoteSectionNode).definitions.first,
    holdsQuotes: true,
  ),
  (
    markdown: 'x[^1]\n\n[^1]: > Qtop\n\n    > Qbottom',
    pick: (MarkdownDocument d) => d.blocks.last,
    holdsQuotes: true,
  ),
];

/// The vertical space [node]'s builder draws between its outer box edge and
/// the bar of its first (top) or last (bottom) probe quote.
Future<({double top, double bottom})> _quoteEdgeSpace(
  WidgetTester tester,
  MarkdownBlockNode node,
) async {
  const ValueKey<String> outer = ValueKey<String>('outer');
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600.0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Builder(
                  builder: (BuildContext context) => KeyedSubtree(
                    key: outer,
                    child: buildMarkdownBlockWidget(
                      context,
                      node,
                      MarkdownBlockRenderContext(
                        theme: _theme,
                        delegates: const MarkdownBuilderDelegates(),
                        urlPolicy: const MarkdownUrlPolicy.strict(),
                        resolveHtml: true,
                        documentOptions: _engineOptions,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  final Rect box = tester.getRect(find.byKey(outer));
  final List<Rect> quotes = _widgetQuoteRects(tester);
  Rect barOf(String text) {
    final Rect leaf = tester.getRect(_leaf(text));
    Rect? best;
    for (final Rect q in quotes) {
      if (q.inflate(_tolerance).contains(leaf.topLeft) &&
          q.inflate(_tolerance).contains(leaf.bottomRight) &&
          (best == null || q.width < best.width)) {
        best = q;
      }
    }
    expect(best, isNotNull, reason: 'a quote bar around $text');
    return best!;
  }

  return (
    top: barOf('Qtop').top - box.top,
    bottom: box.bottom - barOf('Qbottom').bottom,
  );
}

void main() {
  group('Nested blockquotes share their top and bottom edges', () {
    // Mutation: keep per-level padding (pass no edge values to the general
    // path's container padding) -> each level adds 10 px above and below its
    // child quote.
    testWidgets('three nested quotes share one top and bottom, and the outer '
        'height is the paragraph height plus the 10 px above and below', (
      WidgetTester tester,
    ) async {
      final double paragraph = await _paragraphHeight(tester, 'text');
      final List<Rect> rects = await _widgetRects(tester, '> > > text');
      expect(rects, hasLength(3));
      _expectSharedTop(rects);
      _expectSharedBottom(rects);
      expect(
        rects.first.height,
        moreOrLessEquals(paragraph + 20.0, epsilon: _tolerance),
      );
    });

    // Mutation: collapse only the top edge -> the tops of the eight bars are
    // equal and the bottoms stair-step.
    testWidgets('in the showcase quote the eight bars end together and their '
        'tops step down one paragraph per level', (WidgetTester tester) async {
      final List<Rect> rects = await _widgetRects(tester, _showcaseQuote);
      expect(rects, hasLength(8));
      _expectSharedBottom(rects);
      final double step = rects[1].top - rects[0].top;
      expect(step, greaterThan(_theme.blockMetrics.blockquotePaddingVertical));
      for (int i = 2; i < rects.length; i++) {
        expect(
          rects[i].top - rects[i - 1].top,
          moreOrLessEquals(step, epsilon: _tolerance),
          reason: 'level ${i + 1} top step',
        );
      }
    });

    // Mutation: default the padding to 0 (top and bottom always 0) -> the
    // multi-paragraph quote's text touches its box.
    testWidgets('a single quote keeps 10 px above and below its content', (
      WidgetTester tester,
    ) async {
      final double padding = _theme.blockMetrics.blockquotePaddingVertical;
      expect(padding, 10.0);
      final double paragraph = await _paragraphHeight(tester, 'text');

      final List<Rect> single = await _widgetRects(tester, '> text');
      expect(single, hasLength(1));
      expect(
        single.first.height,
        moreOrLessEquals(paragraph + 2 * padding, epsilon: _tolerance),
      );

      final List<Rect> twoParagraphs = await _widgetRects(
        tester,
        '> a\n>\n> b',
      );
      expect(twoParagraphs, hasLength(1));
      expect(
        tester.getRect(_leaf('a')).top - twoParagraphs.first.top,
        moreOrLessEquals(padding, epsilon: _tolerance),
      );
      expect(
        twoParagraphs.first.bottom - tester.getRect(_leaf('b')).bottom,
        moreOrLessEquals(padding, epsilon: _tolerance),
      );
    });

    // Mutation: the canvas keeps `blockquotePaddingVertical` at both edges of
    // every quote -> the canvas bars stair-step and differ from the widget
    // path's.
    testWidgets('the streaming canvas draws the same quote bars as the widget '
        'path', (WidgetTester tester) async {
      for (final String markdown in <String>[
        '> > > text',
        _showcaseQuote,
        '> - item\n>   > q',
        '> 1. > q',
        '> - > q',
      ]) {
        final List<Rect> widget = _relative(
          await _widgetRects(tester, markdown),
        );
        final List<Rect> canvas = await _canvasRects(tester, markdown);
        expect(canvas, hasLength(widget.length), reason: markdown);
        _expectSharedBottom(canvas, reason: markdown);
        for (int i = 0; i < widget.length; i++) {
          expect(
            canvas[i].top,
            moreOrLessEquals(widget[i].top, epsilon: _tolerance),
            reason: '$markdown quote $i top',
          );
          expect(
            canvas[i].bottom,
            moreOrLessEquals(widget[i].bottom, epsilon: _tolerance),
            reason: '$markdown quote $i bottom',
          );
        }
      }
    });

    // Mutations: a chain of length one (direct children only) -> no case
    // collapses; `marginTransparentAt` without `AlignedBlockNode` -> the
    // aligned case keeps both paddings; `DefinitionListNode` transparent at
    // the top in the edge walk -> the outer quote above a definition list
    // gives up the padding above the term.
    testWidgets('quote edges collapse through lists, aligned blocks, HTML '
        'blocks and the end of a definition list', (WidgetTester tester) async {
      const MarkdownEngine engine = MarkdownEngine();

      final List<Rect> itemThenQuote = await _widgetRects(
        tester,
        '> - item\n>   > q',
      );
      expect(itemThenQuote, hasLength(2));
      _expectSharedBottom(itemThenQuote);
      expect(itemThenQuote[1].top, greaterThan(itemThenQuote[0].top + 10.0));

      for (final String markdown in <String>['> 1. > q', '> - > q']) {
        final List<Rect> rects = await _widgetRects(tester, markdown);
        expect(rects, hasLength(2), reason: markdown);
        _expectSharedTop(rects, reason: markdown);
        _expectSharedBottom(rects, reason: markdown);
      }

      const String aligned = '> <div align="center">\n>\n> > q\n>\n> </div>';
      final BlockQuoteNode alignedQuote =
          engine.parse(aligned, options: _githubOptions).blocks.single
              as BlockQuoteNode;
      final AlignedBlockNode alignedBlock =
          alignedQuote.children.single as AlignedBlockNode;
      expect(alignedBlock.children.single, isA<BlockQuoteNode>());
      final List<Rect> alignedRects = await _widgetRects(
        tester,
        aligned,
        options: _githubOptions,
      );
      expect(alignedRects, hasLength(2));
      _expectSharedTop(alignedRects);
      _expectSharedBottom(alignedRects);

      const String dlLast =
          '> a\n>\n> <dl><dt>t</dt><dd><blockquote>q</blockquote></dd></dl>';
      final BlockQuoteNode dlQuote =
          engine.parse(dlLast, options: _engineOptions).blocks.single
              as BlockQuoteNode;
      final HtmlBlockNode dlHtml = dlQuote.children.last as HtmlBlockNode;
      final DefinitionListNode dl =
          dlHtml.resolvedBlocks.single as DefinitionListNode;
      expect(dl.groups.last.definitions.last.last, isA<BlockQuoteNode>());
      final List<Rect> dlRects = await _widgetRects(
        tester,
        dlLast,
        options: _engineOptions,
      );
      expect(dlRects, hasLength(2));
      _expectSharedBottom(dlRects);
      expect(dlRects[1].top, greaterThan(dlRects[0].top + 10.0));

      const String dlOnly =
          '> <dl><dt>t</dt><dd><blockquote>q</blockquote></dd></dl>';
      final List<Rect> dlOnlyRects = await _widgetRects(
        tester,
        dlOnly,
        options: _engineOptions,
      );
      expect(dlOnlyRects, hasLength(2));
      _expectSharedBottom(dlOnlyRects);
      expect(
        tester.getRect(_leaf('t')).top - dlOnlyRects[0].top,
        greaterThanOrEqualTo(
          _theme.blockMetrics.blockquotePaddingVertical - _tolerance,
        ),
      );

      const String html = '> <blockquote>q</blockquote>';
      final BlockQuoteNode htmlQuote =
          engine.parse(html, options: _githubOptions).blocks.single
              as BlockQuoteNode;
      final HtmlBlockNode htmlBlock =
          htmlQuote.children.single as HtmlBlockNode;
      expect(htmlBlock.resolvedBlocks.single, isA<BlockQuoteNode>());
      final List<Rect> htmlRects = await _widgetRects(
        tester,
        html,
        options: _githubOptions,
      );
      expect(htmlRects, hasLength(2));
      _expectSharedTop(htmlRects);
      _expectSharedBottom(htmlRects);
    });

    // Mutations (each in `marginTransparentAt`): add `AlertNode`; drop
    // `ListItemNode`; `DefinitionListNode` transparent at the top;
    // `FootnoteDefinitionNode` not transparent at the top -> the marked set
    // and the measured set differ at that kind's edge.
    testWidgets('the kinds an edge reaches a quote through are exactly the '
        'kinds that draw no space between that edge and the quote', (
      WidgetTester tester,
    ) async {
      const MarkdownEngine engine = MarkdownEngine();
      final Set<Type> kinds = <Type>{};
      for (final _EdgeSample sample in _edgeSamples) {
        final MarkdownBlockNode node = sample.pick(
          engine.parse(sample.markdown, options: _engineOptions),
        );
        final Type kind = _kindOf(node);
        expect(kinds.add(kind), isTrue, reason: '$kind sampled once');
        if (!sample.holdsQuotes || node is BlockQuoteNode) {
          // A leaf holds no quote, and a quote is the walk's end.
          expect(marginTransparentAt(node, BlockEdge.top), isFalse);
          expect(marginTransparentAt(node, BlockEdge.bottom), isFalse);
          continue;
        }
        final ({double top, double bottom}) space = await _quoteEdgeSpace(
          tester,
          node,
        );
        for (final (BlockEdge edge, double measured) in <(BlockEdge, double)>[
          (BlockEdge.top, space.top),
          (BlockEdge.bottom, space.bottom),
        ]) {
          expect(
            measured,
            greaterThan(-_tolerance),
            reason: '$kind at ${edge.name}',
          );
          expect(
            marginTransparentAt(node, edge),
            measured < _tolerance,
            reason: '$kind at ${edge.name} draws $measured px',
          );
        }
        if (node is FootnoteDefinitionNode) {
          expect(marginTransparentAt(node, BlockEdge.top), isTrue);
          expect(marginTransparentAt(node, BlockEdge.bottom), isFalse);
        }
      }
      expect(kinds, hasLength(18));
    });

    // Mutation: start the edge walk at the raw first and last child instead
    // of the first and last visible child -> the comment stops the walk and
    // the outer quote keeps its padding at that edge.
    testWidgets('a comment at a quote edge leaves the nested quote at that '
        'edge', (WidgetTester tester) async {
      for (final String markdown in <String>[
        '> <!-- c -->\n> > inner',
        '> > inner\n>\n> <!-- c -->',
      ]) {
        final List<Rect> rects = await _widgetRects(tester, markdown);
        expect(rects, hasLength(2), reason: markdown);
        _expectSharedTop(rects, reason: markdown);
        _expectSharedBottom(rects, reason: markdown);
      }
    });

    // Mutation: read the edge children with `isVisuallyEmptyBlock` directly
    // instead of through the column's `VisibleBlocks` -> every quote edge
    // runs a full emptiness check.
    testWidgets('prose quotes build and scroll with no full emptiness check', (
      WidgetTester tester,
    ) async {
      final StringBuffer sb = StringBuffer();
      for (int i = 1; i <= 30; i++) {
        sb
          ..writeln('> a$i')
          ..writeln('>')
          ..writeln('> b$i')
          ..writeln('>')
          ..writeln('> > c$i')
          ..writeln();
      }
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      tester.view.physicalSize = const Size(900.0, 600.0);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      debugVisuallyEmptyCheckCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: MarkdownView(
              sb.toString(),
              scrollController: scrollController,
              theme: _theme,
            ),
          ),
        ),
      );
      await tester.pump();
      for (int step = 1; step <= 5; step++) {
        scrollController.jumpTo(step * 400.0);
        await tester.pump();
      }
      expect(find.byWidgetPredicate(_isQuoteBox), findsWidgets);
      expect(debugVisuallyEmptyCheckCount, 0);
    });
  });
}
