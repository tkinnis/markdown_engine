import 'package:flutter/material.dart' show MaterialApp, Scaffold, Tooltip;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AnchorInlineNode,
        ImageNode,
        LinkNode,
        MarkdownBlockNode,
        MarkdownDocument,
        MarkdownEngine,
        MarkdownHtmlTagSet,
        MarkdownInlineNode,
        MarkdownOptions,
        MarkdownUrlPolicy,
        ParagraphNode,
        PictureInlineNode,
        TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show VisibleBlocks, isVisuallyEmptyBlock;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show LinelessMarkdownInlines, MarkdownTextLeaf;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show inlineLeafFor;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show
        RenderedAlignment,
        alignLeavesToRenderedText,
        markdownPlaceholderCharacter;

const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const MarkdownOptions _github = MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

const MarkdownOptions _engineResolveHtml = MarkdownOptions(
  resolveHtml: true,
  htmlTagSet: MarkdownHtmlTagSet.engine,
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

const MarkdownOptions _defaultsWithDataImages = MarkdownOptions(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

final Finder _imageFinder = find.byType(Image, skipOffstage: false);

Set<RenderObject> _uniqueRenderObjects(WidgetTester tester) =>
    Set<RenderObject>.identity()..addAll(tester.allRenderObjects);

List<MarkdownTextLeaf> _topContentLeaves(WidgetTester tester) {
  final List<MarkdownTextLeaf> out = <MarkdownTextLeaf>[];
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
      RenderObject? parent = ro.parent;
      bool nested = false;
      while (parent != null) {
        if (parent case final MarkdownTextLeaf anc when anc.isContentLeaf) {
          nested = true;
          break;
        }
        parent = parent.parent;
      }
      if (!nested) {
        out.add(leaf);
      }
    }
  }
  return out;
}

Future<void> _pumpMarkdown(
  WidgetTester tester,
  String source, {
  required MarkdownOptions options,
  Key? viewKey,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600.0,
            height: 400.0,
            child: MarkdownView(
              source,
              key: viewKey,
              options: options,
              selectable: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  group('inlineLeafFor floated media under resolveHtml', () {
    // Mutations:
    // (1) delete the `_containsFloatedMediaInline` clause in `inlineLeafFor`;
    // (2) make `_nodeContainsFloatedMedia` return `false` for `ImageNode`.
    testWidgets(
      'returns null for floated media with resolveHtml: true and LinelessMarkdownInlines for lineless anchor',
      (WidgetTester tester) async {
        Widget? imageLeaf;
        Widget? pictureLeaf;
        Widget? linkedImageLeaf;
        Widget? anchorLeaf;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (BuildContext context) {
                imageLeaf = inlineLeafFor(
                  context,
                  nodes: const <MarkdownInlineNode>[
                    ImageNode(destination: _png, alt: '', align: 'left'),
                  ],
                  resolveHtml: true,
                );
                pictureLeaf = inlineLeafFor(
                  context,
                  nodes: const <MarkdownInlineNode>[
                    PictureInlineNode(
                      lightSource: _png,
                      darkSource: _png,
                      alt: '',
                      align: 'RIGHT',
                    ),
                  ],
                  resolveHtml: true,
                );
                linkedImageLeaf = inlineLeafFor(
                  context,
                  nodes: const <MarkdownInlineNode>[
                    LinkNode(
                      destination: 'https://example.com',
                      children: <MarkdownInlineNode>[
                        ImageNode(destination: _png, alt: '', align: 'left'),
                      ],
                    ),
                  ],
                  resolveHtml: true,
                );
                anchorLeaf = inlineLeafFor(
                  context,
                  nodes: const <MarkdownInlineNode>[AnchorInlineNode('a')],
                  resolveHtml: true,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(imageLeaf, isNull);
        expect(pictureLeaf, isNull);
        expect(linkedImageLeaf, isNull);
        expect(anchorLeaf, isA<LinelessMarkdownInlines>());
      },
    );

    testWidgets(
      'mounts floated image in heading, picture heading, table cell, and link under MarkdownOptions.github()',
      (WidgetTester tester) async {
        const List<(String, String)> cases = <(String, String)>[
          ('heading', '# <img src="$_png" align="left">\n'),
          (
            'picture heading',
            '# <picture><source media="(prefers-color-scheme: dark)" srcset="$_png"><img src="$_png" align="right"></picture>\n',
          ),
          (
            'table cell',
            '| H |\n| --- |\n| <img src="$_png" align="left"> |\n',
          ),
          ('link', '[<img src="$_png" align="left">](https://example.com)\n'),
        ];

        for (final (String label, String source) in cases) {
          await _pumpMarkdown(
            tester,
            source,
            options: _github,
            viewKey: ValueKey<String>(label),
          );
          expect(_imageFinder, findsOneWidget, reason: label);
          expect(
            find.byType(LinelessMarkdownInlines),
            findsNothing,
            reason: label,
          );
        }
      },
    );

    testWidgets(
      'resolveHtml: false with floated image keeps existing inline leaf path',
      (WidgetTester tester) async {
        Widget? rawImageLeaf;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (BuildContext context) {
                rawImageLeaf = inlineLeafFor(
                  context,
                  nodes: const <MarkdownInlineNode>[
                    ImageNode(destination: _png, alt: '', align: 'left'),
                  ],
                  resolveHtml: false,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(rawImageLeaf, isNull);

        await _pumpMarkdown(
          tester,
          '# <img src="$_png" align="left">\n',
          options: _defaultsWithDataImages,
          viewKey: const ValueKey<String>('raw-heading'),
        );
        expect(_imageFinder, findsOneWidget);
        expect(find.byType(LinelessMarkdownInlines), findsNothing);
      },
    );
  });

  group('rendered text alignment parity for floated inline media', () {
    // Mutation:
    // (5) drop the `mediaAtom` floated return in the `ImageNode` case of
    //     `inline_renderer.dart` -> leaf text keeps the extra space after the
    //     placeholder (`'a \uFFFC b'`) and `alignLeavesToRenderedText` returns
    //     `null` against `'a b'`.
    testWidgets(
      'aligns pumped leaf texts against renderedTextOf under MarkdownOptions.github()',
      (WidgetTester tester) async {
        const String source = 'a <img src="$_png" align="left"> b\n';
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: _github,
        );
        final String rendered = doc.renderedTextOf(doc.blocks.single).text;
        expect(rendered, 'a b');

        await _pumpMarkdown(tester, source, options: _github);
        expect(_imageFinder, findsOneWidget);

        final List<MarkdownTextLeaf> leaves = _topContentLeaves(tester);
        expect(leaves, hasLength(1));
        final List<String> leafTexts = <String>[
          for (final MarkdownTextLeaf leaf in leaves) leaf.leafText,
        ];
        expect(leafTexts, <String>['a ${markdownPlaceholderCharacter}b']);

        final RenderedAlignment? alignment = alignLeavesToRenderedText(
          rendered,
          leafTexts,
        );
        expect(alignment, isNotNull);
        final List<(int, int)> ranges = alignment!.toLeafRanges(0, 0, 3);
        expect(ranges, <(int, int)>[(0, 2), (3, 4)]);
      },
    );
  });

  group('isVisuallyEmptyBlock and VisibleBlocks for floated paragraphs', () {
    // Mutation:
    // (3) revert the `floatCountOf` clause in `isVisuallyEmptyBlock` ->
    //     `floatedPara` reports empty under `_github` and `VisibleBlocks`
    //     drops sibling spacing around it.
    test('treats a floated-image paragraph as non-empty and preserves sibling spacing', () {
      const ParagraphNode floatedPara = ParagraphNode(
        blockId: 'p-float',
        children: <MarkdownInlineNode>[
          ImageNode(destination: 'x.png', alt: '', align: 'left'),
        ],
      );
      const ParagraphNode anchorPara = ParagraphNode(
        blockId: 'p-anchor',
        children: <MarkdownInlineNode>[AnchorInlineNode('x')],
      );
      const ParagraphNode prosePara = ParagraphNode(
        blockId: 'p-prose',
        children: <MarkdownInlineNode>[TextNode('After')],
      );

      expect(
        isVisuallyEmptyBlock(
          floatedPara,
          showFrontmatter: false,
          fallbackOptions: _github,
        ),
        isFalse,
      );
      // Without fallbackOptions, resolveHtml defaults to false so ImageNode
      // is an atomic inline box that draws a line.
      expect(
        isVisuallyEmptyBlock(floatedPara, showFrontmatter: false),
        isFalse,
      );
      expect(
        isVisuallyEmptyBlock(
          anchorPara,
          showFrontmatter: false,
          fallbackOptions: _github,
        ),
        isTrue,
      );
      expect(isVisuallyEmptyBlock(anchorPara, showFrontmatter: false), isTrue);

      final VisibleBlocks floatFirst = VisibleBlocks(
        const <MarkdownBlockNode>[floatedPara, prosePara],
        showFrontmatter: false,
        fallbackOptions: _github,
      );
      expect(floatFirst.isEmptyAt(0), isFalse);
      expect(floatFirst.firstVisibleIndex, 0);
      expect(floatFirst.takesGapAfter(0, trailingSpacing: false), isTrue);
      expect(floatFirst.takesGapAfter(1, trailingSpacing: false), isFalse);

      final VisibleBlocks floatSecond = VisibleBlocks(
        const <MarkdownBlockNode>[prosePara, floatedPara],
        showFrontmatter: false,
        fallbackOptions: _github,
      );
      expect(floatSecond.isEmptyAt(1), isFalse);
      expect(floatSecond.lastVisibleIndex, 1);
      expect(floatSecond.takesGapAfter(0, trailingSpacing: false), isTrue);
    });
  });

  group('script and abbr wrappers around floated media', () {
    // Mutation:
    // (4) revert the `hasFloatedMedia` condition in `_buildScriptSpan` or
    //     `_buildAbbrSpan` early exit -> `Transform` or `Tooltip` disappears.
    testWidgets(
      'keeps Transform.translate wrapper for sup and sub around a floated image',
      (WidgetTester tester) async {
        await _pumpMarkdown(
          tester,
          '<sup><img src="$_png" align="left"></sup>\n',
          options: _github,
          viewKey: const ValueKey<String>('sup-float'),
        );
        expect(_imageFinder, findsOneWidget);
        final Finder supTransform = find.descendant(
          of: find.byType(SliverMarkdownDocument),
          matching: find.byType(Transform),
        );
        expect(supTransform, findsOneWidget);
        expect(
          find.descendant(of: supTransform, matching: _imageFinder),
          findsOneWidget,
        );
        expect(
          tester.widget<Transform>(supTransform).transform.getTranslation().y,
          lessThan(0.0),
        );

        await _pumpMarkdown(
          tester,
          '<sub><img src="$_png" align="left"></sub>\n',
          options: _github,
          viewKey: const ValueKey<String>('sub-float'),
        );
        expect(_imageFinder, findsOneWidget);
        final Finder subTransform = find.descendant(
          of: find.byType(SliverMarkdownDocument),
          matching: find.byType(Transform),
        );
        expect(subTransform, findsOneWidget);
        expect(
          find.descendant(of: subTransform, matching: _imageFinder),
          findsOneWidget,
        );
        expect(
          tester.widget<Transform>(subTransform).transform.getTranslation().y,
          greaterThan(0.0),
        );
      },
    );

    testWidgets(
      'keeps Tooltip and Semantics wrapper for abbr around a floated image and nested sup',
      (WidgetTester tester) async {
        // MarkdownHtmlTagSet.github strips <abbr> tags; MarkdownHtmlTagSet.engine
        // keeps <abbr> with resolveHtml: true so the floated image still leaves
        // drewContent false and exercises _buildAbbrSpan's hasFloatedMedia guard.
        await _pumpMarkdown(
          tester,
          '<abbr title="T"><img src="$_png" align="left"></abbr>\n',
          options: _engineResolveHtml,
          viewKey: const ValueKey<String>('abbr-float'),
        );
        expect(_imageFinder, findsOneWidget);
        final Finder tooltipFinder = find.descendant(
          of: find.byType(SliverMarkdownDocument),
          matching: find.byType(Tooltip),
        );
        expect(tooltipFinder, findsOneWidget);
        expect(tester.widget<Tooltip>(tooltipFinder).message, 'T');
        expect(
          find.descendant(of: tooltipFinder, matching: _imageFinder),
          findsOneWidget,
        );
        final Semantics abbrSem = tester.widget<Semantics>(
          find
              .ancestor(
                of: tooltipFinder,
                matching: find.byWidgetPredicate(
                  (Widget w) => w is Semantics && w.properties.tooltip != null,
                ),
              )
              .first,
        );
        expect(abbrSem.properties.tooltip, 'T');
        expect(abbrSem.excludeSemantics, isTrue);

        await _pumpMarkdown(
          tester,
          '<abbr title="Outer"><sup><img src="$_png" align="left"></sup></abbr>\n',
          options: _engineResolveHtml,
          viewKey: const ValueKey<String>('abbr-sup-float'),
        );
        final Finder outerTooltip = find.descendant(
          of: find.byType(SliverMarkdownDocument),
          matching: find.byType(Tooltip),
        );
        expect(outerTooltip, findsOneWidget);
        expect(tester.widget<Tooltip>(outerTooltip).message, 'Outer');
        final Finder innerTransform = find.descendant(
          of: outerTooltip,
          matching: find.byType(Transform),
        );
        expect(innerTransform, findsOneWidget);
        expect(
          find.descendant(of: innerTransform, matching: _imageFinder),
          findsOneWidget,
        );
      },
    );
  });
}
