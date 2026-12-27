import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_gap.dart'
    show BlockEdge, marginTransparentAt;
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        MarkdownBlockRenderContext,
        buildMarkdownBlockWidget,
        containerHorizontalInsets;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownFlowText, MarkdownParagraphLeaf, resolveNestedInset;
import 'package:markdown_engine_flutter/src/float_flow.dart'
    show
        FloatExclusion,
        FloatExclusions,
        MarkdownFlowBox,
        MarkdownFlowConstraints;
import 'package:markdown_engine_flutter/src/flow_padding.dart';
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineRunTables;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show MarkdownLastBaselineBox;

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
              'First note paragraph': 1,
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
              'First note paragraph': 1,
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

    // Mutation: give the rule under an open details summary the theme's width
    // as written -> a width under zero fails its layout.
    testWidgets('a details card whose border width is zero or less draws no '
        'line between its summary and its body', (WidgetTester tester) async {
      for (final double width in <double>[0.0, -4.0]) {
        await _pumpView(
          tester,
          '<details open><summary>Summary</summary>\n\nBody\n\n</details>',
          theme: MarkdownThemeData.light(
            chromeMetrics: MarkdownChromeMetrics(cardBorderWidth: width),
          ),
        );
        expect(tester.takeException(), isNull, reason: '$width');
        final Finder rule = find.byType(MarkdownFlowRule);
        expect(rule, findsOneWidget, reason: '$width');
        expect(tester.getSize(rule).height, 0.0, reason: '$width');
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

    // Mutation: leave the end padding out of the quote's yieldable inset in
    // containerHorizontalInsets -> fixed + yieldable falls short of the drawn
    // inset by the quote's end padding.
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
          final ({double fixed, double yieldable}) insets =
              containerHorizontalInsets(
                node,
                theme,
                theme.fontSize,
                TextScaler.noScaling,
              );
          expect(
            await _horizontalInset(tester, node, theme),
            insets.fixed + insets.yieldable,
            reason:
                '${node.runtimeType} at border '
                '${theme.chromeMetrics.cardBorderWidth}',
          );
        }
      }
      expect(covered, hasLength(5));
    });

    // Mutation: ignore alertYields or treat <details>/<figure> end borders as
    // yieldable in containerHorizontalInsets -> fixed or yieldable disagrees
    // with the expected split.
    test(
      'containerHorizontalInsets splits fixed and yieldable horizontal insets '
      'for each container kind',
      () {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        const BlockQuoteNode quote = BlockQuoteNode(
          blockId: 'q',
          children: <MarkdownBlockNode>[],
        );
        const AlertNode alert = AlertNode(
          blockId: 'a',
          kind: AlertKind.note,
          title: 'Note',
          children: <MarkdownBlockNode>[],
        );
        const DetailsBlockNode details = DetailsBlockNode(
          blockId: 'd',
          summary: 'S',
          initiallyOpen: true,
          children: <MarkdownBlockNode>[],
        );
        const FigureBlockNode figure = FigureBlockNode(
          blockId: 'f',
          children: <MarkdownBlockNode>[],
        );
        const DefinitionListNode defList = DefinitionListNode(
          blockId: 'dl',
          groups: <DefinitionGroup>[],
        );
        const FootnoteDefinitionNode footnote = FootnoteDefinitionNode(
          blockId: 'fn',
          label: '1',
          index: 1,
          referenceCount: 1,
          children: <MarkdownBlockNode>[],
        );
        const ListNode list = ListNode(
          blockId: 'l',
          ordered: false,
          items: <ListItemNode>[
            ListItemNode(blockId: 'li', children: <MarkdownBlockNode>[]),
          ],
        );

        expect(
          containerHorizontalInsets(quote, theme, 16.0, TextScaler.noScaling),
          (fixed: 18.0, yieldable: 12.0),
        );
        expect(
          containerHorizontalInsets(alert, theme, 16.0, TextScaler.noScaling),
          (fixed: 18.0, yieldable: 14.0),
        );
        expect(
          containerHorizontalInsets(
            alert,
            theme,
            16.0,
            TextScaler.noScaling,
            alertYields: false,
          ),
          (fixed: 32.0, yieldable: 0.0),
        );
        expect(
          containerHorizontalInsets(details, theme, 16.0, TextScaler.noScaling),
          (fixed: 14.0, yieldable: 12.0),
        );
        expect(
          containerHorizontalInsets(figure, theme, 16.0, TextScaler.noScaling),
          (fixed: 14.0, yieldable: 12.0),
        );
        expect(
          containerHorizontalInsets(defList, theme, 16.0, TextScaler.noScaling),
          (fixed: 28.0, yieldable: 0.0),
        );
        expect(
          containerHorizontalInsets(
            footnote,
            theme,
            16.0,
            TextScaler.noScaling,
          ),
          (fixed: 32.0, yieldable: 0.0),
        );
        expect(
          containerHorizontalInsets(list, theme, 16.0, TextScaler.noScaling),
          (fixed: 26.0, yieldable: 0.0),
        );
      },
    );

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

  group('end-padding yielding', () {
    const MarkdownFlowYieldSpec defaultSpec = (
      decisionFixed: 18.0,
      decisionYieldable: 12.0,
      requiredBelow: 204.0,
      shrinkToFit: false,
    );
    const EdgeInsetsDirectional defaultPadding = EdgeInsetsDirectional.fromSTEB(
      18.0,
      10.0,
      12.0,
      10.0,
    );
    const TextStyle ahem16 = TextStyle(fontFamily: 'Ahem', fontSize: 16.0);
    // A platform's text layout answers Ahem's 16 px to a rounding error.
    Matcher near(double value) => moreOrLessEquals(value, epsilon: 0.01);
    Matcher nearSize(Size value) => within<Size>(distance: 0.01, from: value);

    // Mutation: replace `horizontalOverflowExtent(...) == 0.0` with
    // `width > fixed + yieldable + requiredBelow` in resolveNestedInset ->
    // fails exact-threshold and precisionErrorTolerance cases.
    test('resolveNestedInset yields below threshold within '
        'precisionErrorTolerance', () {
      const double threshold = 18.0 + 12.0 + 204.0;
      expect(
        resolveNestedInset(
          width: threshold + 1.0,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: 205.0, keepsEnd: true),
      );
      expect(
        resolveNestedInset(
          width: threshold,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: 204.0, keepsEnd: true),
      );
      const double withinTolerance = threshold - precisionErrorTolerance / 2;
      expect(
        resolveNestedInset(
          width: withinTolerance,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: withinTolerance - 30.0, keepsEnd: true),
      );
      const double pastTolerance = threshold - precisionErrorTolerance * 2;
      expect(
        resolveNestedInset(
          width: pastTolerance,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: pastTolerance - 18.0, keepsEnd: false),
      );
      expect(
        resolveNestedInset(
          width: threshold - 1.0,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: 215.0, keepsEnd: false),
      );
      expect(
        resolveNestedInset(
          width: 10.0,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: 0.0, keepsEnd: false),
      );
      expect(
        resolveNestedInset(
          width: double.infinity,
          fixed: 18.0,
          yieldable: 12.0,
          requiredBelow: 204.0,
        ),
        (childWidth: double.infinity, keepsEnd: true),
      );
    });

    // Mutation: skip _paddingForWidth when `!_expandWidth` in performLayout
    // (or in computeDryLayout) -> non-expanding boxes keep the 12 px end
    // padding at width 233 and their size and dry size disagree with the
    // yielded dimensions.
    testWidgets(
      'threshold boundary, direction, expansion, and dry size without border',
      (WidgetTester tester) async {
        const double threshold = 234.0;
        const List<({double width, bool keepsEnd})> widths =
            <({double width, bool keepsEnd})>[
              (width: threshold - 1.0, keepsEnd: false),
              (width: threshold - precisionErrorTolerance * 2, keepsEnd: false),
              (width: threshold - precisionErrorTolerance / 2, keepsEnd: true),
              (width: threshold, keepsEnd: true),
              (width: threshold + 1.0, keepsEnd: true),
            ];
        for (final TextDirection direction in TextDirection.values) {
          for (final ({bool expandWidth, bool tight}) mode
              in <({bool expandWidth, bool tight})>[
                (expandWidth: true, tight: false),
                (expandWidth: false, tight: false),
                (expandWidth: false, tight: true),
              ]) {
            for (final ({double width, bool keepsEnd}) entry in widths) {
              await tester.pumpWidget(
                Directionality(
                  textDirection: direction,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: mode.tight
                          ? BoxConstraints.tightFor(width: entry.width)
                          : BoxConstraints(maxWidth: entry.width),
                      child: MarkdownFlowPadding(
                        padding: defaultPadding,
                        expandWidth: mode.expandWidth,
                        yieldSpec: defaultSpec,
                        child: const SizedBox(width: 100.0, height: 20.0),
                      ),
                    ),
                  ),
                ),
              );
              final RenderMarkdownFlowPadding box = tester
                  .renderObject<RenderMarkdownFlowPadding>(
                    find.byType(MarkdownFlowPadding),
                  );
              final RenderBox child = box.child!;
              final double hPad = entry.keepsEnd ? 30.0 : 18.0;
              final bool fillsWidth = mode.expandWidth || mode.tight;
              final double expectedBoxWidth = fillsWidth
                  ? entry.width
                  : hPad + 100.0;
              final double expectedChildWidth = fillsWidth
                  ? entry.width - hPad
                  : 100.0;
              final double expectedDx = switch (direction) {
                TextDirection.ltr => 18.0,
                TextDirection.rtl => entry.keepsEnd ? 12.0 : 0.0,
              };
              final String label =
                  '$direction expand=${mode.expandWidth} tight=${mode.tight} '
                  'w=${entry.width}';
              expect(box.size, Size(expectedBoxWidth, 40.0), reason: label);
              expect(
                box.getDryLayout(box.constraints),
                box.size,
                reason: label,
              );
              expect(child.size, Size(expectedChildWidth, 20.0), reason: label);
              expect(
                (child.parentData! as BoxParentData).offset,
                Offset(expectedDx, 10.0),
                reason: label,
              );
            }
          }
        }
      },
    );

    // Mutation: clamp the yielded end side to 0.0 instead of
    // `_decoration.padding`'s end side -> the 2 px end border is dropped on
    // yielding boxes (child widens by 2 px and sits at dx = 0 in RTL).
    testWidgets(
      'a yielding box keeps its end border and drops only end padding',
      (WidgetTester tester) async {
        final BoxDecoration allBorder = BoxDecoration(
          border: Border.all(color: const Color(0xFF000000), width: 2.0),
        );
        const BoxDecoration startOnlyBorder = BoxDecoration(
          border: BorderDirectional(
            start: BorderSide(color: Color(0xFF000000), width: 4.0),
          ),
        );
        const MarkdownFlowYieldSpec cardSpec = (
          decisionFixed: 16.0,
          decisionYieldable: 12.0,
          requiredBelow: 200.0,
          shrinkToFit: false,
        );
        for (final TextDirection direction in TextDirection.values) {
          for (final bool expandWidth in <bool>[true, false]) {
            for (final ({double width, bool keepsEnd}) entry
                in <({double width, bool keepsEnd})>[
                  (width: 227.0, keepsEnd: false),
                  (width: 228.0, keepsEnd: true),
                  (width: 229.0, keepsEnd: true),
                ]) {
              await tester.pumpWidget(
                Directionality(
                  textDirection: direction,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: entry.width),
                      child: MarkdownFlowPadding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          14.0,
                          10.0,
                          14.0,
                          10.0,
                        ),
                        decoration: allBorder,
                        expandWidth: expandWidth,
                        yieldSpec: cardSpec,
                        child: const SizedBox(width: 100.0, height: 20.0),
                      ),
                    ),
                  ),
                ),
              );
              final RenderMarkdownFlowPadding box = tester
                  .renderObject<RenderMarkdownFlowPadding>(
                    find.byType(MarkdownFlowPadding),
                  );
              final RenderBox child = box.child!;
              final double hPad = entry.keepsEnd ? 28.0 : 16.0;
              final double expectedBoxWidth = expandWidth
                  ? entry.width
                  : hPad + 100.0;
              final double expectedChildWidth = expandWidth
                  ? entry.width - hPad
                  : 100.0;
              final double expectedDx = switch (direction) {
                TextDirection.ltr => 14.0,
                TextDirection.rtl => entry.keepsEnd ? 14.0 : 2.0,
              };
              final String label =
                  'allBorder $direction expand=$expandWidth w=${entry.width}';
              expect(box.size, Size(expectedBoxWidth, 40.0), reason: label);
              expect(
                box.getDryLayout(box.constraints),
                box.size,
                reason: label,
              );
              expect(child.size, Size(expectedChildWidth, 20.0), reason: label);
              expect(
                (child.parentData! as BoxParentData).offset,
                Offset(expectedDx, 10.0),
                reason: label,
              );
            }
          }

          // Start-only border has 0 end border inset, so end drops to 0.
          await tester.pumpWidget(
            Directionality(
              textDirection: direction,
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 233.0),
                  child: const MarkdownFlowPadding(
                    padding: defaultPadding,
                    decoration: startOnlyBorder,
                    expandWidth: true,
                    yieldSpec: defaultSpec,
                    child: SizedBox(width: 100.0, height: 20.0),
                  ),
                ),
              ),
            ),
          );
          final RenderMarkdownFlowPadding startBox = tester
              .renderObject<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              );
          expect(startBox.size, const Size(233.0, 40.0));
          expect(startBox.child!.size, const Size(215.0, 20.0));
          expect(
            (startBox.child!.parentData! as BoxParentData).offset,
            Offset(direction == TextDirection.ltr ? 18.0 : 0.0, 10.0),
          );
        }
      },
    );

    // Mutations: omit _paddingForWidth in computeMinIntrinsicHeight,
    // computeMaxIntrinsicHeight, computeMinIntrinsicWidth, computeDryLayout,
    // computeDryLastAlphabeticBaseline, or performLayout -> at width 228 the
    // wrapping text measures 52 px (2 lines) or 126 px min width instead of
    // 36 px (1 line) and 114 px min width.
    testWidgets(
      'wrapping text intrinsics, layout, dry layout, and baselines agree',
      (WidgetTester tester) async {
        // Two 6-glyph Ahem words at 16 px: min word width 96, unwrapped 208.
        // At width 228 (yielded: 228 - 18 = 210 >= 208) it stays on 1 line
        // (height 36); at width 234 (unyielded: 234 - 30 = 204 < 208) it wraps
        // to 2 lines (height 52).
        for (final TextDirection direction in TextDirection.values) {
          for (final bool expandWidth in <bool>[false, true]) {
            for (final ({double width, bool yielded}) entry
                in <({double width, bool yielded})>[
                  (width: 228.0, yielded: true),
                  (width: 234.0, yielded: false),
                ]) {
              double? actualFirstBaseline;
              await tester.pumpWidget(
                Directionality(
                  textDirection: direction,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: expandWidth
                          ? BoxConstraints(maxWidth: entry.width)
                          : BoxConstraints.tightFor(width: entry.width),
                      child: _ActualBaselineProbe(
                        onBaseline: (double? b) => actualFirstBaseline = b,
                        child: MarkdownFlowPadding(
                          padding: defaultPadding,
                          expandWidth: expandWidth,
                          yieldSpec: defaultSpec,
                          child: MarkdownParagraphLeaf(
                            text: const TextSpan(
                              text: 'AAAAAA AAAAAA',
                              style: ahem16,
                            ),
                            plainText: 'AAAAAA AAAAAA',
                            textAlign: TextAlign.start,
                            textDirection: direction,
                            textScaler: TextScaler.noScaling,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              final RenderMarkdownFlowPadding box = tester
                  .renderObject<RenderMarkdownFlowPadding>(
                    find.byType(MarkdownFlowPadding),
                  );
              final double expectedHeight = entry.yielded ? 36.0 : 52.0;
              final double expectedDx = switch (direction) {
                TextDirection.ltr => 18.0,
                TextDirection.rtl => entry.yielded ? 0.0 : 12.0,
              };
              final String label =
                  '$direction expand=$expandWidth w=${entry.width}';
              expect(
                box.size,
                nearSize(Size(entry.width, expectedHeight)),
                reason: label,
              );
              expect(
                box.getDryLayout(box.constraints),
                nearSize(Size(entry.width, expectedHeight)),
                reason: label,
              );
              expect(
                (box.child!.parentData! as BoxParentData).offset,
                Offset(expectedDx, 10.0),
                reason: label,
              );
              expect(
                box.getMinIntrinsicHeight(entry.width),
                near(expectedHeight),
                reason: label,
              );
              expect(
                box.getMaxIntrinsicHeight(entry.width),
                near(expectedHeight),
                reason: label,
              );
              expect(actualFirstBaseline, isNotNull, reason: label);
              expect(
                box.getDryBaseline(box.constraints, TextBaseline.alphabetic),
                actualFirstBaseline,
                reason: label,
              );
              final double? actualLastBaseline = box.lastAlphabeticBaseline;
              expect(
                actualLastBaseline,
                near(actualFirstBaseline! + (entry.yielded ? 0.0 : 16.0)),
                reason: label,
              );
              expect(
                box.computeDryLastAlphabeticBaseline(box.constraints),
                actualLastBaseline,
                reason: label,
              );
              // At 18 + 96 = 114 the end padding is given up, so that is the
              // narrowest width that leaves the text its 96; max intrinsic width keeps full
              // padding: 30 + 208 = 238.
              expect(
                box.getMinIntrinsicWidth(double.infinity),
                near(114.0),
                reason: label,
              );
              expect(
                box.getMaxIntrinsicWidth(double.infinity),
                near(238.0),
                reason: label,
              );
            }
          }
        }

        // Minimum intrinsic width keeps the end border when yielding, and
        // keeps full padding when the threshold is met at that width.
        for (final ({double requiredBelow, double expectedMin}) scenario
            in <({double requiredBelow, double expectedMin})>[
              (requiredBelow: 200.0, expectedMin: 112.0),
              (requiredBelow: 50.0, expectedMin: 124.0),
            ]) {
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 300.0,
                  child: MarkdownFlowPadding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      14.0,
                      10.0,
                      14.0,
                      10.0,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: const Color(0xFF000000),
                        width: 2.0,
                      ),
                    ),
                    yieldSpec: (
                      decisionFixed: 16.0,
                      decisionYieldable: 12.0,
                      requiredBelow: scenario.requiredBelow,
                      shrinkToFit: false,
                    ),
                    child: const MarkdownParagraphLeaf(
                      text: TextSpan(text: 'AAAAAA AAAAAA', style: ahem16),
                      plainText: 'AAAAAA AAAAAA',
                      textAlign: TextAlign.start,
                      textDirection: TextDirection.ltr,
                      textScaler: TextScaler.noScaling,
                    ),
                  ),
                ),
              ),
            ),
          );
          final RenderMarkdownFlowPadding box = tester
              .renderObject<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              );
          expect(
            box.getMinIntrinsicWidth(double.infinity),
            near(scenario.expectedMin),
          );
          expect(box.getMaxIntrinsicWidth(double.infinity), near(236.0));
        }
      },
    );

    // Mutation: compute computeDryBaseline from `_resolved` instead of
    // `_paddingForWidth` -> at width 233 the dry first baseline returns
    // 10 + 20.3 = 30.3 instead of 10 + 21.5 = 31.5.
    testWidgets(
      'first and last dry baselines match actual baselines at yielding widths',
      (WidgetTester tester) async {
        for (final bool expandWidth in <bool>[true, false]) {
          for (final ({double width, double childMaxW}) entry
              in <({double width, double childMaxW})>[
                (width: 233.0, childMaxW: 215.0),
                (width: 234.0, childMaxW: 204.0),
              ]) {
            double? actualFirst;
            await tester.pumpWidget(
              Directionality(
                textDirection: TextDirection.ltr,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: expandWidth
                        ? BoxConstraints(maxWidth: entry.width)
                        : BoxConstraints.tightFor(width: entry.width),
                    child: _ActualBaselineProbe(
                      onBaseline: (double? b) => actualFirst = b,
                      child: MarkdownFlowPadding(
                        padding: defaultPadding,
                        expandWidth: expandWidth,
                        yieldSpec: defaultSpec,
                        child: const _MaxWidthBaselineBox(),
                      ),
                    ),
                  ),
                ),
              ),
            );
            final RenderMarkdownFlowPadding box = tester
                .renderObject<RenderMarkdownFlowPadding>(
                  find.byType(MarkdownFlowPadding),
                );
            final double expectedFirst = 10.0 + entry.childMaxW / 10.0;
            final double expectedLast = 10.0 + entry.childMaxW / 5.0;
            expect(actualFirst, expectedFirst);
            expect(
              box.getDryBaseline(box.constraints, TextBaseline.alphabetic),
              expectedFirst,
            );
            expect(box.lastAlphabeticBaseline, expectedLast);
            expect(
              box.computeDryLastAlphabeticBaseline(box.constraints),
              expectedLast,
            );
          }
        }
      },
    );

    // Mutations: pass `_resolved` instead of `_paddingForWidth` to
    // layoutPaddedInFlow in performLayout or computeDryLayout (box grows to
    // 52 px instead of 36 px at width 228); omit flow exclusion translation in
    // computeDryBaseline or computeDryLastAlphabeticBaseline (dry baselines
    // disagree with laid-out baselines beside the float).
    testWidgets(
      'yields end padding under MarkdownFlowConstraints with a float beside it',
      (WidgetTester tester) async {
        // 'AAAA BBBB' at 16 px Ahem is 144 px wide (1 line when room >= 144,
        // 2 lines when room < 144). A 60 px float with 20 px gap leaves an
        // 80 px margin band: at width 228 (yielded: child 210, float protrudes
        // 62 into child -> 148 >= 144 -> 1 line, height 36); at width 234
        // (unyielded: child 204, float protrudes 62 -> 142 < 144 -> 2 lines,
        // height 52).
        for (final TextDirection direction in TextDirection.values) {
          for (final ({double width, bool yielded}) entry
              in <({double width, bool yielded})>[
                (width: 228.0, yielded: true),
                (width: 234.0, yielded: false),
              ]) {
            final FloatExclusion float = direction == TextDirection.ltr
                ? const FloatExclusion(
                    side: MarkdownFloatSide.left,
                    imageRect: Rect.fromLTWH(0.0, 0.0, 60.0, 60.0),
                    marginRect: Rect.fromLTWH(0.0, 0.0, 80.0, 60.0),
                  )
                : FloatExclusion(
                    side: MarkdownFloatSide.right,
                    imageRect: Rect.fromLTWH(
                      entry.width - 60.0,
                      0.0,
                      60.0,
                      60.0,
                    ),
                    marginRect: Rect.fromLTWH(
                      entry.width - 80.0,
                      0.0,
                      80.0,
                      60.0,
                    ),
                  );
            final FloatExclusions exclusions = FloatExclusions(<FloatExclusion>[
              float,
            ]);
            double? actualFirst;
            await tester.pumpWidget(
              Directionality(
                textDirection: direction,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: entry.width,
                    child: _FlowHost(
                      exclusions: exclusions,
                      onActualBaseline: (double? b) => actualFirst = b,
                      child: MarkdownFlowPadding(
                        padding: defaultPadding,
                        yieldSpec: defaultSpec,
                        child: MarkdownFlowText(
                          span: const TextSpan(
                            text: 'AAAA BBBB',
                            style: ahem16,
                          ),
                          tables: InlineRunTables.empty,
                          textDirection: direction,
                          mayReceiveFloats: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            final RenderMarkdownFlowPadding box = tester
                .renderObject<RenderMarkdownFlowPadding>(
                  find.byType(MarkdownFlowPadding),
                );
            final double expectedHeight = entry.yielded ? 36.0 : 52.0;
            final double expectedDx = switch (direction) {
              TextDirection.ltr => 18.0,
              TextDirection.rtl => entry.yielded ? 0.0 : 12.0,
            };
            final String label = 'flow $direction w=${entry.width}';
            expect(
              box.size,
              nearSize(Size(entry.width, expectedHeight)),
              reason: label,
            );
            expect(
              box.getDryLayout(box.constraints),
              nearSize(Size(entry.width, expectedHeight)),
              reason: label,
            );
            expect(
              (box.child!.parentData! as BoxParentData).offset,
              Offset(expectedDx, 10.0),
              reason: label,
            );
            expect(actualFirst, isNotNull, reason: label);
            expect(
              box.getDryBaseline(box.constraints, TextBaseline.alphabetic),
              actualFirst,
              reason: label,
            );
            final double? actualLast = box.lastAlphabeticBaseline;
            expect(
              actualLast,
              near(actualFirst! + (entry.yielded ? 0.0 : 16.0)),
              reason: label,
            );
            expect(
              box.computeDryLastAlphabeticBaseline(box.constraints),
              actualLast,
              reason: label,
            );
          }

          // Flow first-baseline check with a flow child whose first baseline
          // depends directly on translated float exclusions and maxWidth.
          const FloatExclusions leftExclusions = FloatExclusions(
            <FloatExclusion>[
              FloatExclusion(
                side: MarkdownFloatSide.left,
                imageRect: Rect.fromLTWH(0.0, 0.0, 60.0, 40.0),
                marginRect: Rect.fromLTWH(0.0, 0.0, 80.0, 40.0),
              ),
            ],
          );
          double? probeFirst;
          await tester.pumpWidget(
            Directionality(
              textDirection: direction,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 233.0,
                  child: _FlowHost(
                    exclusions: leftExclusions,
                    onActualBaseline: (double? b) => probeFirst = b,
                    child: const MarkdownFlowPadding(
                      padding: defaultPadding,
                      yieldSpec: defaultSpec,
                      child: _MaxWidthBaselineBox(),
                    ),
                  ),
                ),
              ),
            ),
          );
          final RenderMarkdownFlowPadding probeBox = tester
              .renderObject<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              );
          final double childLeft = direction == TextDirection.ltr ? 18.0 : 0.0;
          final double expectedProbeFirst =
              10.0 + 215.0 / 10.0 + (80.0 - childLeft);
          expect(probeFirst, expectedProbeFirst);
          expect(
            probeBox.getDryBaseline(
              probeBox.constraints,
              TextBaseline.alphabetic,
            ),
            expectedProbeFirst,
          );
        }
      },
    );

    // Mutations: omit markNeedsLayout() in set yieldSpec (updating yieldSpec
    // leaves child at unyielded width 198); omit markNeedsLayout() in set
    // decoration when decoration.padding changes while yieldSpec != null
    // (removing the 2 px border leaves child at 208 instead of 210).
    testWidgets(
      'changing yieldSpec or decoration border padding marks layout',
      (WidgetTester tester) async {
        Future<RenderMarkdownFlowPadding> pump({
          required TextDirection direction,
          required MarkdownFlowYieldSpec? yieldSpec,
          BoxDecoration? decoration,
        }) async {
          await tester.pumpWidget(
            Directionality(
              textDirection: direction,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 228.0,
                  child: MarkdownFlowPadding(
                    padding: defaultPadding,
                    decoration: decoration,
                    expandWidth: true,
                    yieldSpec: yieldSpec,
                    child: const SizedBox(height: 20.0),
                  ),
                ),
              ),
            ),
          );
          return tester.renderObject<RenderMarkdownFlowPadding>(
            find.byType(MarkdownFlowPadding),
          );
        }

        for (final TextDirection direction in TextDirection.values) {
          final RenderMarkdownFlowPadding box = await pump(
            direction: direction,
            yieldSpec: null,
          );
          expect(box.child!.size.width, 198.0);
          expect(
            (box.child!.parentData! as BoxParentData).offset.dx,
            direction == TextDirection.ltr ? 18.0 : 12.0,
          );

          // Enabling a yielding spec on the same render object relayouts it.
          final RenderMarkdownFlowPadding afterYield = await pump(
            direction: direction,
            yieldSpec: defaultSpec,
          );
          expect(identical(afterYield, box), isTrue);
          expect(box.child!.size.width, 210.0);
          expect(
            (box.child!.parentData! as BoxParentData).offset.dx,
            direction == TextDirection.ltr ? 18.0 : 0.0,
          );

          // Assigning an equal spec does not mark layout; changing it does.
          box.yieldSpec = (
            decisionFixed: 18.0,
            decisionYieldable: 12.0,
            requiredBelow: 204.0,
            shrinkToFit: false,
          );
          expect(box.debugNeedsLayout, isFalse);
          box.yieldSpec = (
            decisionFixed: 18.0,
            decisionYieldable: 12.0,
            requiredBelow: 100.0,
            shrinkToFit: false,
          );
          expect(box.debugNeedsLayout, isTrue);

          // Updating to a non-yielding spec restores full end padding.
          await pump(
            direction: direction,
            yieldSpec: (
              decisionFixed: 18.0,
              decisionYieldable: 12.0,
              requiredBelow: 100.0,
              shrinkToFit: false,
            ),
          );
          expect(box.child!.size.width, 198.0);
          expect(
            (box.child!.parentData! as BoxParentData).offset.dx,
            direction == TextDirection.ltr ? 18.0 : 12.0,
          );

          // Adding and removing a bordered decoration while yielding marks
          // layout so the preserved end border inset updates.
          await pump(
            direction: direction,
            yieldSpec: defaultSpec,
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFF000000), width: 2.0),
            ),
          );
          expect(box.child!.size.width, 208.0);
          expect(
            (box.child!.parentData! as BoxParentData).offset.dx,
            direction == TextDirection.ltr ? 18.0 : 2.0,
          );

          await pump(direction: direction, yieldSpec: defaultSpec);
          expect(box.child!.size.width, 210.0);
          expect(
            (box.child!.parentData! as BoxParentData).offset.dx,
            direction == TextDirection.ltr ? 18.0 : 0.0,
          );
        }
      },
    );

    // Mutations: leave RenderPadding.debugPaintSize unoverridden, which reads
    // a padding cache only RenderPadding's own layout fills and throws; pass
    // _resolved instead of _paddingForWidth to debugPaintPadding, which marks
    // the reclaimed end band as padding.
    testWidgets(
      'hit testing and debug size painting match the yielded child rect',
      (WidgetTester tester) async {
        for (final TextDirection direction in TextDirection.values) {
          const ValueKey<String> childKey = ValueKey<String>('yielded-child');
          await tester.pumpWidget(
            Directionality(
              textDirection: direction,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 228.0,
                  child: const MarkdownFlowPadding(
                    padding: defaultPadding,
                    yieldSpec: defaultSpec,
                    child: MetaData(
                      key: childKey,
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(height: 20.0),
                    ),
                  ),
                ),
              ),
            ),
          );
          final RenderBox childBox = tester.renderObject<RenderBox>(
            find.byKey(childKey),
          );
          // Point inside the reclaimed 12 px end band hits the child.
          final Offset reclaimedEndPoint = Offset(
            direction == TextDirection.ltr ? 222.0 : 6.0,
            20.0,
          );
          expect(
            tester
                .hitTestOnBinding(reclaimedEndPoint)
                .path
                .map((HitTestEntry e) => e.target),
            contains(childBox),
          );
          final RenderMarkdownFlowPadding box = tester
              .renderObject<RenderMarkdownFlowPadding>(
                find.byType(MarkdownFlowPadding),
              );
          expect(
            (PaintingContext context, Offset offset) =>
                box.debugPaintSize(context, offset),
            paints..path(
              includes: <Offset>[
                Offset(direction == TextDirection.ltr ? 9.0 : 219.0, 20.0),
              ],
              excludes: <Offset>[reclaimedEndPoint],
            ),
          );
        }
      },
    );
  });
}

class _ActualBaselineProbe extends SingleChildRenderObjectWidget {
  const _ActualBaselineProbe({required this.onBaseline, required super.child});

  final ValueChanged<double?> onBaseline;

  @override
  _RenderActualBaselineProbe createRenderObject(BuildContext context) =>
      _RenderActualBaselineProbe(onBaseline);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderActualBaselineProbe renderObject,
  ) {
    renderObject.onBaseline = onBaseline;
  }
}

class _RenderActualBaselineProbe extends RenderProxyBox {
  _RenderActualBaselineProbe(this.onBaseline);

  ValueChanged<double?> onBaseline;

  @override
  void performLayout() {
    super.performLayout();
    onBaseline(
      child?.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true),
    );
  }
}

class _FlowHost extends SingleChildRenderObjectWidget {
  const _FlowHost({
    required this.exclusions,
    required this.onActualBaseline,
    super.child,
  });

  final FloatExclusions exclusions;
  final ValueChanged<double?> onActualBaseline;

  @override
  _RenderFlowHost createRenderObject(BuildContext context) => _RenderFlowHost(
    exclusions: exclusions,
    onActualBaseline: onActualBaseline,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderFlowHost renderObject) {
    renderObject
      ..exclusions = exclusions
      ..onActualBaseline = onActualBaseline;
  }
}

class _RenderFlowHost extends RenderProxyBox {
  _RenderFlowHost({required this._exclusions, required this.onActualBaseline});

  FloatExclusions _exclusions;
  set exclusions(FloatExclusions value) {
    if (value == _exclusions) {
      return;
    }
    _exclusions = value;
    markNeedsLayout();
  }

  ValueChanged<double?> onActualBaseline;

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final MarkdownFlowConstraints flowConstraints =
        MarkdownFlowConstraints.from(constraints, exclusions: _exclusions);
    child.layout(flowConstraints, parentUsesSize: true);
    size = child.size;
    onActualBaseline(
      child.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true),
    );
  }
}

/// A flow-capable probe box whose first baseline depends on incoming max width
/// and any translated left float exclusion, and whose last baseline is twice
/// the width component.
class _MaxWidthBaselineBox extends LeafRenderObjectWidget {
  const _MaxWidthBaselineBox();

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMaxWidthBaselineBox();
}

class _RenderMaxWidthBaselineBox extends RenderBox
    implements MarkdownFlowBox, MarkdownLastBaselineBox {
  double _firstBaselineFor(BoxConstraints c) {
    final double floatShift =
        c is MarkdownFlowConstraints && !c.exclusions.isEmpty
        ? c.exclusions.floats.first.marginRect.right
        : 0.0;
    return c.maxWidth / 10.0 + floatShift;
  }

  double _lastBaselineFor(BoxConstraints c) => c.maxWidth / 5.0;

  @override
  FloatExclusions get placedFloats => FloatExclusions.none;

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      FloatExclusions.none;

  @override
  double get firstLineStartInset => 0.0;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.constrain(Size(constraints.maxWidth, 40.0));

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _firstBaselineFor(constraints);

  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) =>
      _lastBaselineFor(constraints);

  @override
  double? get lastAlphabeticBaseline => _lastBaselineFor(constraints);

  @override
  void performLayout() {
    size = computeDryLayout(constraints);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      _firstBaselineFor(constraints);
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
