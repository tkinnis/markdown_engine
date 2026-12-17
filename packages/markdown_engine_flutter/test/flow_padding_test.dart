import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_gap.dart'
    show BlockEdge, marginTransparentAt;
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        MarkdownBlockRenderContext,
        buildMarkdownBlockWidget,
        containerOwnHorizontalInset;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf;
import 'package:markdown_engine_flutter/src/flow_padding.dart';

final MarkdownOptions _engineOptions = const MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

const String _kitchenSink = '''
# Title <kbd>K</kbd>

> Quote one
>
> Quote two

> [!NOTE]
> Alert child

<details open>
<summary>Summary</summary>

Details body

</details>

<figure>

Figure body

<figcaption>Figure caption</figcaption>

</figure>

<center>

Centered text

</center>

<div align="center">

Div centered

</div>

<dl><dt>Term</dt><dd>Definition body</dd></dl>

Term two
: Definition two

<h1><table><tr><td>Split cell</td></tr></table></h1>

Text with a note[^1].

[^1]: First note paragraph.

    Second note paragraph.
''';

/// A text leaf whose plain text contains [text].
Finder _leaf(String text) => find
    .byWidgetPredicate(
      (Widget w) =>
          (w is Text &&
              (w.data ?? w.textSpan?.toPlainText() ?? '').contains(text)) ||
          (w is RichText && w.text.toPlainText().contains(text)) ||
          (w is MarkdownParagraphLeaf && w.plainText.contains(text)),
    )
    .first;

int _leafCount(String text) => find
    .byWidgetPredicate(
      (Widget w) =>
          (w is Text &&
              (w.data ?? w.textSpan?.toPlainText() ?? '').contains(text)) ||
          (w is RichText && w.text.toPlainText().contains(text)) ||
          (w is MarkdownParagraphLeaf && w.plainText.contains(text)),
    )
    .evaluate()
    .length;

Future<void> _pumpView(
  WidgetTester tester,
  String markdown, {
  MarkdownOptions? options,
  MarkdownThemeData theme = const MarkdownThemeData.light(),
  double width = 600.0,
}) async {
  tester.view.physicalSize = const Size(800.0, 2400.0);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 2400.0,
            child: MarkdownView(
              markdown,
              options: options,
              theme: theme,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// The render boxes from the leaf holding [text] up to the first ancestor
/// that is not a box: the block's own boxes and the containers around it.
List<RenderBox> _boxChain(WidgetTester tester, String text) {
  final List<RenderBox> chain = <RenderBox>[];
  RenderObject? node = tester.renderObject(_leaf(text));
  while (node is RenderBox) {
    chain.add(node);
    node = node.parent;
  }
  return chain;
}

/// Each place in [chain] where a padding box sits directly inside a
/// decorated box: the pair a container draws its inset and chrome with
/// when it is not one padding box.
List<String> _paddingDecoratedPairs(List<RenderBox> chain) => <String>[
  for (int i = 0; i + 1 < chain.length; i++)
    if (chain[i] is RenderPadding &&
        chain[i] is! RenderMarkdownFlowPadding &&
        chain[i + 1] is RenderDecoratedBox)
      '${chain[i].runtimeType} in ${chain[i + 1].runtimeType}',
];

bool _expandsByConstraint(RenderBox box) =>
    box is RenderConstrainedBox &&
    box.additionalConstraints.minWidth == double.infinity;

/// A block kind's sample: its markdown under [_engineOptions], the node of
/// that kind picked from the parse, and whether it holds the two probe
/// paragraphs `Ptop` and `Pbottom` as its first and last visible content.
typedef _KindSample = ({
  String markdown,
  MarkdownBlockNode Function(MarkdownDocument document) pick,
  bool holdsProbes,
});

MarkdownBlockNode _first(MarkdownDocument d) => d.blocks.first;

MarkdownBlockNode _resolvedFirst(MarkdownDocument d) =>
    (d.blocks.first as HtmlBlockNode).resolvedBlocks.first;

final List<_KindSample> _kindSamples = <_KindSample>[
  (markdown: '---\ntitle: x\n---\n\nBody', pick: _first, holdsProbes: false),
  (markdown: '# Heading', pick: _first, holdsProbes: false),
  (markdown: 'Paragraph', pick: _first, holdsProbes: false),
  (markdown: '```\ncode\n```', pick: _first, holdsProbes: false),
  (markdown: '| a |\n| - |\n| b |', pick: _first, holdsProbes: false),
  (markdown: '---', pick: _first, holdsProbes: false),
  (
    markdown:
        r'$$'
        '\nx\n'
        r'$$',
    pick: _first,
    holdsProbes: false,
  ),
  (markdown: '> Ptop\n>\n> Pbottom', pick: _first, holdsProbes: true),
  (
    markdown: '> [!NOTE]\n> Ptop\n>\n> Pbottom',
    pick: _first,
    holdsProbes: true,
  ),
  (markdown: '- Ptop\n\n  Pbottom', pick: _first, holdsProbes: true),
  (
    markdown: '- Ptop\n\n  Pbottom',
    pick: (MarkdownDocument d) => (d.blocks.first as ListNode).items.first,
    holdsProbes: true,
  ),
  (
    markdown: '<div><p>Ptop</p><p>Pbottom</p></div>',
    pick: _first,
    holdsProbes: true,
  ),
  (
    markdown:
        '<details open><summary>S</summary>\n\nPtop\n\nPbottom\n\n</details>',
    pick: _first,
    holdsProbes: true,
  ),
  (
    markdown: '<div align="center">\n\nPtop\n\nPbottom\n\n</div>',
    pick: _first,
    holdsProbes: true,
  ),
  (
    markdown: '<figure>\n\nPtop\n\nPbottom\n\n</figure>',
    pick: _first,
    holdsProbes: true,
  ),
  (
    markdown: '<dl><dt>Term</dt><dd><p>Ptop</p><p>Pbottom</p></dd></dl>',
    pick: _resolvedFirst,
    holdsProbes: true,
  ),
  (
    markdown: 'x[^1]\n\n[^1]: Ptop\n\n    Pbottom',
    pick: (MarkdownDocument d) =>
        (d.blocks.last as FootnoteSectionNode).definitions.first,
    holdsProbes: true,
  ),
  (
    markdown: 'x[^1]\n\n[^1]: Ptop\n\n    Pbottom',
    pick: (MarkdownDocument d) => d.blocks.last,
    holdsProbes: true,
  ),
];

/// The vertical space [node]'s builder draws between its outer box edge and
/// its first (top) or last (bottom) probe paragraph's box edge.
Future<({double top, double bottom})> _edgeInsets(
  WidgetTester tester,
  MarkdownBlockNode node,
) async {
  const ValueKey<String> outer = ValueKey<String>('outer');
  await tester.pumpWidget(
    MaterialApp(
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
                        theme: const MarkdownThemeData.light(),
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
  final Rect box = tester.getRect(find.byKey(outer));
  final Rect top = tester.getRect(_leaf('Ptop'));
  final Rect bottom = tester.getRect(_leaf('Pbottom'));
  return (top: top.top - box.top, bottom: box.bottom - bottom.bottom);
}

/// The horizontal space [node]'s builder draws, under [theme], between its
/// outer box edges and the box its innermost padding box lays the probe
/// paragraph `Ptop` out in.
Future<double> _horizontalInset(
  WidgetTester tester,
  MarkdownBlockNode node,
  MarkdownThemeData theme,
) async {
  const ValueKey<String> outer = ValueKey<String>('outer');
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600.0,
            child: Builder(
              builder: (BuildContext context) => KeyedSubtree(
                key: outer,
                child: buildMarkdownBlockWidget(
                  context,
                  node,
                  MarkdownBlockRenderContext(
                    theme: theme,
                    delegates: const MarkdownBuilderDelegates(),
                    urlPolicy: const MarkdownUrlPolicy.strict(),
                    resolveHtml: true,
                    documentOptions: _engineOptions,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  final RenderBox content = _boxChain(
    tester,
    'Ptop',
  ).whereType<RenderMarkdownFlowPadding>().first.child!;
  return tester.getRect(find.byKey(outer)).width - content.size.width;
}

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey key) async {
  final RenderRepaintBoundary boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage();
    final ByteData? data = await image.toByteData();
    image.dispose();
    return data;
  }))!;
  return bytes.buffer.asUint8List();
}

void main() {
  group('the container padding box', () {
    // Mutations: leave the alert's Container in _buildAlert (a padding box
    // inside a decorated box on the alert's chain); keep
    // SizedBox(width: double.infinity) in _buildAlignedBlock (an expanding
    // constrained box on the aligned blocks' chains); keep the rich
    // heading's Padding (no padding box on the heading's chain); keep the
    // Padding that carries a lineless split heading's top padding to the
    // block after it (no padding box on the split cell's chain); keep the
    // Padding of the details summary inset (one padding box on its chain).
    for (final ({String name, MarkdownOptions options, Map<String, int> probes})
        config
        in <({String name, MarkdownOptions options, Map<String, int> probes})>[
          (
            name: 'default options',
            options: const MarkdownOptions(),
            probes: <String, int>{
              'Title': 1,
              'Quote two': 1,
              'Alert child': 1,
              'Summary': 2,
              'Details body': 2,
              'Figure caption': 1,
              'Div centered': 1,
              'Definition two': 3,
              'First note paragraph': 2,
            },
          ),
          (
            name: 'the engine tag set',
            options: _engineOptions,
            probes: <String, int>{
              'Title': 1,
              'Quote two': 1,
              'Alert child': 1,
              'Summary': 2,
              'Details body': 2,
              'Figure caption': 1,
              'Centered text': 1,
              'Div centered': 1,
              'Definition body': 3,
              'Split cell': 1,
              'First note paragraph': 2,
            },
          ),
        ]) {
      testWidgets('every container site under ${config.name} is one padding '
          'box', (WidgetTester tester) async {
        await _pumpView(tester, _kitchenSink, options: config.options);
        for (final MapEntry<String, int> probe in config.probes.entries) {
          expect(_leafCount(probe.key), greaterThan(0), reason: probe.key);
          final List<RenderBox> chain = _boxChain(tester, probe.key);
          expect(
            chain.whereType<RenderMarkdownFlowPadding>().length,
            probe.value,
            reason: '${probe.key}: container padding boxes on its chain',
          );
          expect(
            _paddingDecoratedPairs(chain),
            isEmpty,
            reason: '${probe.key}: padding and decorated box pairs',
          );
          expect(
            chain.where(_expandsByConstraint),
            isEmpty,
            reason: '${probe.key}: constrained boxes of infinite width',
          );
        }
      });
    }

    // Mutation: add the decoration's padding to padding inside
    // RenderMarkdownFlowPadding -> the 2 px border is counted twice and the
    // child sits 18 px in.
    testWidgets('an alert border is counted once in the inset', (
      WidgetTester tester,
    ) async {
      for (final double borderWidth in <double>[2.0, 0.0]) {
        await _pumpView(
          tester,
          '> [!NOTE]\n> Alert child',
          theme: MarkdownThemeData.light(
            blockMetrics: MarkdownBlockMetrics(
              alertBorderWidth: borderWidth,
              alertPaddingStart: 14.0,
            ),
          ),
        );
        final Finder card = find.byType(MarkdownFlowPadding);
        expect(card, findsOneWidget);
        final MarkdownFlowPadding box = tester.widget<MarkdownFlowPadding>(
          card,
        );
        expect(box.padding.resolve(TextDirection.ltr).left, borderWidth + 14.0);
        expect(
          tester.getTopLeft(_leaf('Alert child')).dx -
              tester.getTopLeft(card).dx,
          borderWidth + 14.0,
        );
        final BorderDirectional border =
            box.decoration!.border! as BorderDirectional;
        if (borderWidth == 0.0) {
          expect(border.start, BorderSide.none);
        } else {
          expect(border.start.width, borderWidth);
        }
      }
    });

    // Mutation: keep SizedBox(width: double.infinity) in _buildAlignedBlock
    // -> no expanding padding box mounts for the aligned block.
    testWidgets('an aligned block takes the offered width and answers its '
        "child's intrinsic widths", (WidgetTester tester) async {
      await _pumpView(tester, '<div align="right">Right</div>');
      final Finder aligned = find.byWidgetPredicate(
        (Widget w) => w is MarkdownFlowPadding && w.expandWidth,
      );
      expect(aligned, findsOneWidget);
      final RenderMarkdownFlowPadding box = tester
          .renderObject<RenderMarkdownFlowPadding>(aligned);
      expect(box.size.width, 600.0);
      final RenderBox child = box.child!;
      final double maxIntrinsic = box.getMaxIntrinsicWidth(double.infinity);
      final double minIntrinsic = box.getMinIntrinsicWidth(double.infinity);
      expect(maxIntrinsic, lessThan(600.0));
      expect(maxIntrinsic, child.getMaxIntrinsicWidth(double.infinity));
      expect(minIntrinsic, child.getMinIntrinsicWidth(double.infinity));
      expect(
        box.getDryLayout(const BoxConstraints(maxWidth: 320.0)).width,
        320.0,
      );

      await _pumpView(
        tester,
        '<table><tr><td><div align="center">Cell</div></td>'
        '<td>Other</td></tr></table>',
        options: _engineOptions,
      );
      final Finder cell = find.ancestor(
        of: _leaf('Cell'),
        matching: find.byWidgetPredicate(
          (Widget w) => w is MarkdownFlowPadding && w.expandWidth,
        ),
      );
      expect(cell, findsOneWidget);
      expect(tester.getSize(cell).width, lessThan(300.0));
    });

    // Mutation: give the footnote definition's leading blocks a 1 px top
    // inset while marginTransparentAt keeps FootnoteDefinitionNode
    // transparent at the top -> the top edge measures 1 px.
    testWidgets('each block kind draws no inset of its own at an edge '
        'marginTransparentAt marks transparent', (WidgetTester tester) async {
      const MarkdownEngine engine = MarkdownEngine();
      final Set<Type> kinds = <Type>{};
      for (final _KindSample sample in _kindSamples) {
        final MarkdownBlockNode node = sample.pick(
          engine.parse(sample.markdown, options: _engineOptions),
        );
        kinds.add(node.runtimeType);
        if (!sample.holdsProbes) {
          expect(marginTransparentAt(node, BlockEdge.top), isFalse);
          expect(marginTransparentAt(node, BlockEdge.bottom), isFalse);
          continue;
        }
        final ({double top, double bottom}) inset = await _edgeInsets(
          tester,
          node,
        );
        for (final (BlockEdge edge, double measured) in <(BlockEdge, double)>[
          (BlockEdge.top, inset.top),
          (BlockEdge.bottom, inset.bottom),
        ]) {
          if (marginTransparentAt(node, edge)) {
            expect(
              measured,
              0.0,
              reason: '${node.runtimeType} at ${edge.name}',
            );
          }
        }
      }
      expect(kinds, hasLength(18));
    });

    // Mutation: add the decoration's padding to padding inside
    // RenderMarkdownFlowPadding -> every bordered box insets its child by
    // the border a second time and the pixels differ.
    testWidgets('a padding box paints the pixels of the container pair it '
        'stands for', (WidgetTester tester) async {
      const Widget content = SizedBox(
        height: 24.0,
        child: ColoredBox(color: Color(0xFF3366CC)),
      );
      const BoxDecoration startBar = BoxDecoration(
        color: Color(0xFFEEF2F6),
        borderRadius: BorderRadiusDirectional.only(
          topEnd: Radius.circular(8.0),
          bottomEnd: Radius.circular(8.0),
        ),
        border: BorderDirectional(
          start: BorderSide(color: Color(0xFF0969DA), width: 4.0),
        ),
      );
      final BoxDecoration card = BoxDecoration(
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(color: const Color(0xFFD0D7DE)),
      );
      final List<(Widget, Widget)> pairs = <(Widget, Widget)>[
        (
          Container(
            width: double.infinity,
            padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 12),
            decoration: startBar,
            child: content,
          ),
          const MarkdownFlowPadding(
            expandWidth: true,
            padding: EdgeInsetsDirectional.fromSTEB(18, 10, 14, 12),
            decoration: startBar,
            child: content,
          ),
        ),
        (
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12.0),
            decoration: card,
            child: content,
          ),
          MarkdownFlowPadding(
            expandWidth: true,
            padding: const EdgeInsets.all(13.0),
            decoration: card,
            child: content,
          ),
        ),
        (
          Container(decoration: card, child: content),
          MarkdownFlowPadding(
            padding: const EdgeInsets.all(1.0),
            decoration: card,
            child: content,
          ),
        ),
      ];
      for (final TextDirection direction in TextDirection.values) {
        for (final (Widget container, Widget flow) in pairs) {
          final List<Uint8List> images = <Uint8List>[];
          for (final Widget box in <Widget>[container, flow]) {
            final GlobalKey key = GlobalKey();
            await tester.pumpWidget(
              Directionality(
                textDirection: direction,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: RepaintBoundary(
                    key: key,
                    child: SizedBox(
                      width: 200.0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[box],
                      ),
                    ),
                  ),
                ),
              ),
            );
            images.add(await _pixels(tester, key));
          }
          expect(images.first.length, images.last.length);
          int differing = 0;
          for (int i = 0; i < images.first.length; i++) {
            if (images.first[i] != images.last[i]) {
              differing++;
            }
          }
          expect(differing, 0, reason: '$direction ${flow.runtimeType}');
        }
      }
    });

    // Mutation: leave the end padding out of the quote's own inset in
    // containerOwnHorizontalInset -> the own inset falls short of the drawn
    // one by the quote's end padding.
    testWidgets("each container's own horizontal inset is the inset its box "
        'draws', (WidgetTester tester) async {
      const MarkdownEngine engine = MarkdownEngine();
      final Set<Type> covered = <Type>{};
      for (final MarkdownThemeData theme in <MarkdownThemeData>[
        const MarkdownThemeData.light(),
        for (final double border in <double>[3.0, 0.0])
          MarkdownThemeData.light(
            blockMetrics: MarkdownBlockMetrics(
              blockquoteBorderWidth: border,
              blockquotePaddingStart: 7.0,
              blockquotePaddingEnd: 5.0,
              alertBorderWidth: border,
              alertPaddingStart: 9.0,
              alertPaddingEnd: 6.0,
              definitionIndent: 11.0,
              definitionBarWidth: border,
              definitionContentPaddingStart: 8.0,
            ),
            chromeMetrics: MarkdownChromeMetrics(
              cardBorderWidth: border,
              detailsBodyPadding: 9.0,
              figurePadding: 7.0,
            ),
          ),
      ]) {
        for (final _KindSample sample in <_KindSample>[
          for (final _KindSample kind in _kindSamples)
            if (kind.holdsProbes) kind,
        ]) {
          final MarkdownBlockNode node = sample.pick(
            engine.parse(sample.markdown, options: _engineOptions),
          );
          if (node is! BlockQuoteNode &&
              node is! AlertNode &&
              node is! DetailsBlockNode &&
              node is! FigureBlockNode &&
              node is! DefinitionListNode) {
            continue;
          }
          covered.add(node.runtimeType);
          expect(
            await _horizontalInset(tester, node, theme),
            containerOwnHorizontalInset(
              node,
              theme,
              theme.fontSize,
              TextScaler.noScaling,
            ),
            reason:
                '${node.runtimeType} at border '
                '${theme.chromeMetrics.cardBorderWidth}',
          );
        }
      }
      expect(covered, hasLength(5));
    });

    // Mutations: return false from hitTestSelf (a tap on the alert's start
    // padding reaches no box of the alert); return true from hitTestSelf (a
    // tap on a definition's undecorated indent hits the indent box).
    testWidgets('a tap on padding hits the box only where a decoration is '
        'drawn', (WidgetTester tester) async {
      await _pumpView(tester, '> [!NOTE]\n> Alert child');
      final Finder card = find.byType(MarkdownFlowPadding);
      expect(card, findsOneWidget);
      final RenderMarkdownFlowPadding alert = tester
          .renderObject<RenderMarkdownFlowPadding>(card);
      final Rect cardRect = tester.getRect(card);
      final Rect alertText = tester.getRect(_leaf('Alert child'));
      final Offset onAlertPadding = Offset(
        cardRect.left + 9.0,
        alertText.center.dy,
      );
      expect(onAlertPadding.dx, lessThan(alertText.left));
      expect(
        tester
            .hitTestOnBinding(onAlertPadding)
            .path
            .map((HitTestEntry entry) => entry.target),
        contains(alert),
      );

      await _pumpView(
        tester,
        'Term\n: Definition text',
        options: const MarkdownOptions(),
      );
      final Finder indent = find
          .ancestor(
            of: _leaf('Definition text'),
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is MarkdownFlowPadding &&
                  w.decoration == null &&
                  w.padding.resolve(TextDirection.ltr).left > 0.0,
            ),
          )
          .first;
      final RenderMarkdownFlowPadding indentBox = tester
          .renderObject<RenderMarkdownFlowPadding>(indent);
      final Rect indentRect = tester.getRect(indent);
      final Rect definitionText = tester.getRect(_leaf('Definition text'));
      final Offset onIndent = Offset(
        indentRect.left + indentBox.padding.resolve(TextDirection.ltr).left / 2,
        definitionText.center.dy,
      );
      expect(indentRect.contains(onIndent), isTrue);
      expect(onIndent.dx, lessThan(definitionText.left));
      expect(
        tester
            .hitTestOnBinding(onIndent)
            .path
            .map((HitTestEntry entry) => entry.target),
        isNot(contains(indentBox)),
      );
    });

    // Mutation: compute the dry baseline from the incoming constraints
    // instead of the tightened ones -> the child measures its baseline at
    // no minimum width and the dry baseline differs from the laid-out one.
    testWidgets('an expanding box answers the dry baseline its layout '
        'gives', (WidgetTester tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: Baseline(
              baseline: 100.0,
              baselineType: TextBaseline.alphabetic,
              child: MarkdownFlowPadding(
                expandWidth: true,
                padding: EdgeInsets.all(4.0),
                child: _MinWidthBaseline(),
              ),
            ),
          ),
        ),
      );
      final Finder padded = find.byType(MarkdownFlowPadding);
      final RenderMarkdownFlowPadding box = tester
          .renderObject<RenderMarkdownFlowPadding>(padded);
      expect(box.constraints.minWidth, 0.0);
      final double laidOut = 100.0 - tester.getTopLeft(padded).dy;
      expect(laidOut, 4.0 + (box.constraints.maxWidth - 8.0) / 10.0);
      expect(
        box.getDryBaseline(box.constraints, TextBaseline.alphabetic),
        laidOut,
      );
    });
  });
}

/// A box whose baseline sits a tenth of its minimum width below its top, so
/// its baseline depends on the width it is made to take.
class _MinWidthBaseline extends LeafRenderObjectWidget {
  const _MinWidthBaseline();

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMinWidthBaseline();
}

class _RenderMinWidthBaseline extends RenderBox {
  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.constrain(Size(constraints.minWidth, 40.0));

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => constraints.minWidth / 10.0;

  @override
  void performLayout() {
    size = computeDryLayout(constraints);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      constraints.minWidth / 10.0;
}
