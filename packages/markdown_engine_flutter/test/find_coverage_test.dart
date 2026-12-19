import 'dart:async' show unawaited;

import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        BlockQuoteNode,
        DetailsBlockNode,
        ListNode,
        ParagraphNode,
        PictureInlineNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        MarkdownBlockRenderContext,
        MarkdownContainerItemWidget,
        MarkdownTopLevelBlockWidget;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show bindDocumentImagePolicy;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show RenderMarkdownParagraph;

const Color _matchColor = Color(0xFF00AA00);
const Color _currentColor = Color(0xFFAA0000);

InlineSpan _plainInlineMath(
  BuildContext _,
  MathInlineNode node,
  TextStyle style,
  GestureRecognizer? _,
) => TextSpan(text: node.latex, style: style);

Widget _plainBlockMath(BuildContext _, MathBlockNode node) => Text(node.latex);

Widget _boxImage(BuildContext _, ImageNode _) =>
    const SizedBox(width: 12, height: 12);

Widget _boxImageRequest(BuildContext _, MarkdownImageRequest _) =>
    const SizedBox(width: 12, height: 12);

Widget? _nullDiagram(BuildContext _, CodeBlockNode _) => null;

MarkdownController _controllerFor(
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownController controller = MarkdownController(
    initialDocument: const MarkdownEngine().parse(source, options: options),
  );
  addTearDown(controller.dispose);
  return controller;
}

MarkdownThemeData _theme(BuildContext context) {
  final MarkdownThemeData base = MarkdownThemeData.fromTheme(context);
  return base.copyWith(
    findMatchColor: _matchColor,
    currentFindMatchColor: _currentColor,
  );
}

Widget _app(Widget child, {double height = 400}) {
  final Widget sized = SizedBox(width: 600, height: height, child: child);
  return MaterialApp(home: Scaffold(body: sized));
}

Widget _view(
  String data,
  MarkdownController controller, {
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) => _app(
  Builder(
    builder: (BuildContext context) => MarkdownView(
      data,
      options: options,
      delegates: delegates,
      controller: controller,
      theme: _theme(context),
    ),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<MarkdownRevealResult> _reveal(
  WidgetTester tester,
  Future<MarkdownRevealResult> future,
) async {
  MarkdownRevealResult? result;
  unawaited(future.then((MarkdownRevealResult r) => result = r));
  for (int i = 0; i < 60 && result == null; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(result, isNotNull, reason: 'the reveal did not finish');
  return result!;
}

Map<Color, List<String>> _painted(WidgetTester tester) {
  final Map<Color, List<String>> out = <Color, List<String>>{};
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      final Color? c = span.style?.backgroundColor;
      if ((c == _matchColor || c == _currentColor) && span.text != null) {
        out.putIfAbsent(c!, () => <String>[]).add(span.text!);
      }
      span.children?.forEach(visit);
    }
  }

  final Set<RenderObject> all = Set<RenderObject>.identity()
    ..addAll(tester.allRenderObjects);
  for (final RenderObject ro in all) {
    if (ro is RenderMarkdownParagraph) {
      visit(ro.paintedText);
    } else if (ro is RenderParagraph) {
      visit(ro.text);
    }
  }
  return out;
}

void main() {
  tearDownAll(() async {
    await MarkdownBuiltInRenderers.dispose();
  });

  group('find coverage: images, picture, and floated images', () {
    testWidgets(
      'image, picture, and floated image alt text is omitted regardless of image builders or policy',
      (WidgetTester tester) async {
        const String source =
            '![Diagram](x.png)\n\n'
            '<picture><img alt="Diagram" src="x.png"></picture>\n\n'
            '<picture><source media="(prefers-color-scheme: dark)" '
            'srcset="d.png"><img alt="Diagram" src="x.png"></picture>\n\n'
            '<img alt="Diagram" align="left" src="x.png">\n';
        const MarkdownOptions github = MarkdownOptions.github();

        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(_view(source, controller, options: github));
        await _settle(tester);
        expect(controller.find('Diagram'), isEmpty);

        await tester.pumpWidget(
          _view(
            source,
            controller,
            options: github,
            delegates: const MarkdownBuilderDelegates(imageBuilder: _boxImage),
          ),
        );
        await _settle(tester);
        expect(controller.find('Diagram'), isEmpty);

        for (final MarkdownImagePolicy policy in MarkdownImagePolicy.values) {
          await tester.pumpWidget(
            _view(
              source,
              controller,
              options: github,
              delegates: MarkdownBuilderDelegates(
                imagePolicy: policy,
                imageRequestBuilder: _boxImageRequest,
              ),
            ),
          );
          await _settle(tester);
          expect(controller.find('Diagram'), isEmpty, reason: 'policy=$policy');
        }
        // Mutations that fail this test:
        // (a) keeping alt text in findText;
        // (b) adding an images flag to MarkdownFindDrawing so imageBuilder
        //     restores alt text.
      },
    );

    test('matches cannot cross inline or floated image edges', () {
      const MarkdownOptions github = MarkdownOptions.github();

      final MarkdownController inlineAlt = _controllerFor(
        'foo![alt](x.png)bar\n',
        options: github,
      );
      expect(inlineAlt.find('foobar'), isEmpty);
      expect(inlineAlt.find('alt'), isEmpty);
      expect(inlineAlt.find('foo'), hasLength(1));
      expect(inlineAlt.find('bar'), hasLength(1));

      final MarkdownController emptyAlt = _controllerFor(
        'foo![](x.png)bar\n',
        options: github,
      );
      expect(emptyAlt.find('foobar'), isEmpty);
      expect(emptyAlt.find('foo'), hasLength(1));
      expect(emptyAlt.find('bar'), hasLength(1));

      final MarkdownController spaced = _controllerFor(
        'foo ![alt](x.png) bar\n',
        options: github,
      );
      expect(spaced.find('foo  bar'), isEmpty);
      expect(spaced.find('foo'), hasLength(1));
      expect(spaced.find('bar'), hasLength(1));

      final MarkdownController floated = _controllerFor(
        'foo<img alt="alt" align="left" src="x.png">bar\n',
        options: github,
      );
      expect(floated.find('foobar'), isEmpty);
      expect(floated.find('alt'), isEmpty);
      expect(floated.find('foo'), hasLength(1));
      expect(floated.find('bar'), hasLength(1));
      // Mutation that fails this test: omitting image ends from edges (causes
      // find('foobar') and find('foo  bar') to return 1), or setting
      // reachesDrawnText true on AtomKind.image (causes find('alt') to return
      // 1).
    });

    test('matches cannot cross picture edges', () {
      const MarkdownOptions github = MarkdownOptions.github();

      final MarkdownController simplePicture = _controllerFor(
        'foo<picture><img alt="alt" src="x.png"></picture>bar\n',
        options: github,
      );
      expect(simplePicture.find('foobar'), isEmpty);
      expect(simplePicture.find('alt'), isEmpty);
      expect(simplePicture.find('foo'), hasLength(1));
      expect(simplePicture.find('bar'), hasLength(1));

      final MarkdownController multiSourcePicture = _controllerFor(
        'foo<picture><source media="(prefers-color-scheme: dark)" '
        'srcset="d.png"><img alt="alt" src="x.png"></picture>bar\n',
        options: github,
      );
      final ParagraphNode para =
          multiSourcePicture.document.blocks.single as ParagraphNode;
      expect(para.children.whereType<PictureInlineNode>(), hasLength(1));
      expect(multiSourcePicture.find('foobar'), isEmpty);
      expect(multiSourcePicture.find('alt'), isEmpty);
      expect(multiSourcePicture.find('foo'), hasLength(1));
      expect(multiSourcePicture.find('bar'), hasLength(1));
      // Mutation that fails this test: setting endsAreEdges to false on
      // AtomKind.picture (causes find('foobar') to return 1).
    });
  });

  group('find coverage: kbd, raw q marks, and crossing inlines', () {
    test('kbd boundaries act as edges up to the visual depth cap', () {
      const MarkdownOptions github = MarkdownOptions.github();

      final MarkdownController combo = _controllerFor(
        'Press <kbd>Ctrl</kbd>+<kbd>K</kbd>\n',
        options: github,
      );
      expect(combo.find('Ctrl'), hasLength(1));
      expect(combo.find('K'), hasLength(1));
      expect(combo.find('Ctrl+'), isEmpty);
      expect(combo.find('+K'), isEmpty);
      expect(combo.find('Press Ctrl'), isEmpty);

      final MarkdownController ctrlC = _controllerFor(
        'Press <kbd>Ctrl</kbd>+<kbd>C</kbd>\n',
        options: github,
      );
      expect(ctrlC.find('Ctrl'), hasLength(1));
      expect(ctrlC.find('C'), hasLength(2));
      expect(ctrlC.find('Ctrl+'), isEmpty);
      expect(ctrlC.find('+C'), isEmpty);
      expect(ctrlC.find('Press Ctrl'), isEmpty);

      final MarkdownController nested = _controllerFor(
        '<kbd>A <kbd>B</kbd></kbd>\n',
        options: github,
      );
      expect(nested.find('A '), hasLength(1));
      expect(nested.find('B'), hasLength(1));
      expect(nested.find('A B'), isEmpty);

      final MarkdownController depthThree = _controllerFor(
        '<kbd>A <kbd>B <kbd>C</kbd></kbd></kbd>\n',
        options: github,
      );
      expect(depthThree.find('A B'), isEmpty);
      expect(depthThree.find('B C'), hasLength(1));

      final MarkdownController depthThreeOnly = _controllerFor(
        '<kbd><kbd><kbd>C</kbd></kbd></kbd>\n',
        options: github,
      );
      expect(depthThreeOnly.find('C'), hasLength(1));

      final MarkdownController kbdWithImage = _controllerFor(
        'x<kbd>![alt](x.png)Key</kbd>y\n',
        options: github,
      );
      expect(kbdWithImage.find('Key'), hasLength(1));
      expect(kbdWithImage.find('xKey'), isEmpty);
      expect(kbdWithImage.find('Keyy'), isEmpty);
      expect(kbdWithImage.find('alt'), isEmpty);
      // Mutation that fails this test: omitting kbd ends from edges (causes
      // find('Ctrl+') and find('A B') to return 1).
    });

    testWidgets(
      'raw q quotation marks are omitted without an edge and highlights skip the marks',
      (WidgetTester tester) async {
        const String source = 'He said <q>hi</q> there\n';
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(_view(source, controller));
        await _settle(tester);

        final List<MarkdownTextMatch> found = controller.find('said hi there');
        expect(found, hasLength(1));
        expect(controller.find('\u201Chi\u201D'), isEmpty);
        expect(controller.find('\u201C'), isEmpty);
        expect(controller.findTextOf(found.single.blockId), 'He said hi there');

        controller.setHighlights(found);
        await _settle(tester);
        final List<String>? painted = _painted(tester)[_matchColor];
        expect(painted, <String>['said ', 'hi', ' there']);
        // Mutation that fails this test: keeping quotation marks in findText or
        // emitting an edge at quoteMark (causes find('said hi there') to be 0).
      },
    );

    test('scripts, abbreviations, links, and footnotes cross edges', () {
      void check(MarkdownOptions options) {
        final MarkdownController sub = _controllerFor(
          'H<sub>2</sub>O\n',
          options: options,
        );
        expect(sub.find('H2O'), hasLength(1));
        final MarkdownController sup = _controllerFor(
          'x<sup>2</sup>\n',
          options: options,
        );
        expect(sup.find('x2'), hasLength(1));
        final MarkdownController abbr = _controllerFor(
          '<abbr title="Hypertext">HTML</abbr>5\n',
          options: options,
        );
        expect(abbr.find('HTML5'), hasLength(1));
        final MarkdownController link = _controllerFor(
          '[link](https://example.com)ed\n',
          options: options,
        );
        expect(link.find('linked'), hasLength(1));
        final MarkdownController footnote = _controllerFor(
          'note[^1]\n\n[^1]: body\n',
          options: options,
        );
        expect(footnote.find('note[1]'), hasLength(1));
      }

      check(const MarkdownOptions());
      check(const MarkdownOptions.github());
      // Mutation that fails this test: recording edges for sup, sub, abbr,
      // links, or footnote references (causes crossing matches to return 0).
    });
  });

  group('find coverage: drawing choice, fences, revision, and coordinates', () {
    testWidgets(
      'math source is omitted for built-in rendering and searched when disabled or custom-built',
      (WidgetTester tester) async {
        const String source =
            'Solve \$\\frac{a}{b}\$:\n\n\$\$\\sum_{i=1}^n x_i\$\$\n';
        final MarkdownController controller = _controllerFor(source);

        expect(controller.find('frac'), isEmpty);
        expect(controller.find('sum'), isEmpty);
        expect(controller.find(r'\'), isEmpty);

        await tester.pumpWidget(
          _view(
            source,
            controller,
            delegates: const MarkdownBuilderDelegates(enableBuiltInMath: false),
          ),
        );
        await _settle(tester);
        expect(controller.find('frac'), hasLength(1));
        expect(controller.find('sum'), hasLength(1));

        await tester.pumpWidget(
          _view(
            source,
            controller,
            delegates: const MarkdownBuilderDelegates(
              mathInlineBuilder: _plainInlineMath,
            ),
          ),
        );
        await _settle(tester);
        expect(controller.find('frac'), hasLength(1));
        expect(controller.find('sum'), isEmpty);

        await tester.pumpWidget(
          _view(
            source,
            controller,
            delegates: const MarkdownBuilderDelegates(
              mathBlockBuilder: _plainBlockMath,
            ),
          ),
        );
        await _settle(tester);
        expect(controller.find('frac'), isEmpty);
        expect(controller.find('sum'), hasLength(1));

        await tester.pumpWidget(
          _view(
            source,
            controller,
            delegates: const MarkdownBuilderDelegates(
              mathInlineBuilder: _plainInlineMath,
              mathBlockBuilder: _plainBlockMath,
            ),
          ),
        );
        await _settle(tester);
        expect(controller.find('frac'), hasLength(1));
        expect(controller.find('sum'), hasLength(1));
        // Mutation that fails this test: searching renderedTextOf directly for
        // built-in math (causes default find('frac') and find('sum') to be 1).
      },
    );

    testWidgets(
      'Mermaid source is omitted for built-in rendering and searched when disabled or diagramBuilder is set',
      (WidgetTester tester) async {
        const String source = '```mermaid\ngraph TD; A-->B\n```\n';
        final MarkdownController controller = _controllerFor(source);

        expect(controller.find('graph'), isEmpty);
        expect(controller.find('-->'), isEmpty);

        await tester.pumpWidget(
          _view(
            source,
            controller,
            delegates: const MarkdownBuilderDelegates(
              enableBuiltInMermaid: false,
            ),
          ),
        );
        await _settle(tester);
        expect(controller.find('graph'), hasLength(1));
        expect(controller.find('-->'), hasLength(1));

        await tester.pumpWidget(
          _view(
            source,
            controller,
            delegates: const MarkdownBuilderDelegates(
              diagramBuilder: _nullDiagram,
            ),
          ),
        );
        await _settle(tester);
        expect(controller.find('graph'), hasLength(1));

        await tester.pumpWidget(_view(source, controller));
        await _settle(tester);
        expect(controller.find('graph'), isEmpty);
        // Mutation that fails this test: searching renderedTextOf directly for
        // built-in Mermaid, or ignoring diagramBuilder when it returns null.
      },
    );

    test('GitHub preset treats uppercase Mermaid fences as code blocks', () {
      const String source =
          '```MERMAID\ngraph LR; A-->B\n```\n\n'
          '```Mermaid\ngraph LR; A-->B\n```\n\n'
          '```mermaid\ngraph LR; A-->B\n```\n';

      final MarkdownController github = _controllerFor(
        source,
        options: const MarkdownOptions.github(),
      );
      final List<MarkdownTextMatch> matches = github.find('A-->B');
      expect(matches, hasLength(2));
      expect(matches[0].blockId, github.document.blocks[0].blockId);
      expect(matches[1].blockId, github.document.blocks[1].blockId);

      final MarkdownController defaults = _controllerFor(source);
      expect(defaults.find('A-->B'), isEmpty);
      // Mutation that fails this test: matching fence language
      // case-insensitively under MarkdownOptions.github() (causes find('A-->B')
      // to return 0).
    });

    testWidgets(
      'SliverMarkdownDocument records drawing choice for unmounted blocks, bumps findTextRevision on change, and ignores equal drawing rebuilds',
      (WidgetTester tester) async {
        final String source = <String>[
          for (int i = 0; i < 500; i++)
            i == 480 ? r'Block 480 $alpha_0$ tail.' : 'Block $i body.',
        ].join('\n\n');
        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        addTearDown(controller.dispose);

        expect(controller.find('alpha_0'), isEmpty);
        expect(controller.findTextRevision.value, 0);

        int revisionNotifications = 0;
        controller.findTextRevision.addListener(() {
          revisionNotifications++;
        });

        Widget buildSliver(MarkdownBuilderDelegates delegates) => _app(
          CustomScrollView(
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: doc,
                controller: controller,
                delegates: delegates,
              ),
            ],
          ),
        );

        const MarkdownBuilderDelegates mathOff = MarkdownBuilderDelegates(
          enableBuiltInMath: false,
        );
        await tester.pumpWidget(buildSliver(mathOff));
        await _settle(tester);

        expect(controller.findTextRevision.value, 1);
        expect(revisionNotifications, 1);
        final List<MarkdownTextMatch> offscreenMatches = controller.find(
          'alpha_0',
        );
        expect(offscreenMatches, hasLength(1));
        expect(offscreenMatches.single.blockId, doc.blocks[480].blockId);

        final List<MarkdownTextMatch> topMatches = controller.find('Block 0');
        expect(topMatches, hasLength(1));
        controller.setHighlights(topMatches, current: topMatches.single);
        await _settle(tester);
        expect(controller.highlights.value.matches, hasLength(1));

        // bindDocumentImagePolicy produces a fresh delegates instance with
        // identical math/diagram drawing choices.
        final MarkdownBuilderDelegates rebound = bindDocumentImagePolicy(
          mathOff,
          const MarkdownOptions(imageUrlPolicy: MarkdownUrlPolicy.strict()),
        );
        expect(identical(mathOff, rebound), isFalse);
        await tester.pumpWidget(buildSliver(rebound));
        await _settle(tester);

        expect(controller.findTextRevision.value, 1);
        expect(revisionNotifications, 1);
        expect(controller.highlights.value.matches, hasLength(1));

        await tester.pumpWidget(buildSliver(const MarkdownBuilderDelegates()));
        await _settle(tester);

        expect(controller.findTextRevision.value, 2);
        expect(revisionNotifications, 2);
        expect(controller.highlights.value, MarkdownHighlights.none);
        expect(controller.find('alpha_0'), isEmpty);
        // Mutation that fails this test: comparing delegates by identity
        // instead of findDrawingOf value equality (drops highlights and bumps
        // findTextRevision on rebound).
      },
    );

    test('findTextOf matches find slices and bounds setHighlights', () async {
      const String source =
          'before ![alt](x.png) after\n\n'
          'He said <q>hi</q> there\n\n'
          'Area \$\\pi r^2\$ done\n';
      final MarkdownController controller = _controllerFor(source);

      final MarkdownBlockNode imgBlock = controller.document.blocks[0];
      final MarkdownBlockNode quoteBlock = controller.document.blocks[1];
      final MarkdownBlockNode mathBlock = controller.document.blocks[2];

      expect(controller.findTextOf(imgBlock.blockId), 'before  after');
      expect(controller.findTextOf(quoteBlock.blockId), 'He said hi there');
      expect(controller.findTextOf(mathBlock.blockId), 'Area  done');
      expect(controller.findTextOf('absent-block-id'), isNull);

      const List<String> needles = <String>['after', 'said hi there', 'done'];
      for (final String needle in needles) {
        final MarkdownTextMatch m = controller.find(needle).single;
        expect(
          controller.findTextOf(m.blockId)!.substring(m.start, m.end),
          needle,
        );
      }

      // Rendered text for mathBlock is 17 code units ('Area \pi r^2 done'),
      // while find text is 10 code units ('Area  done').
      expect(controller.document.renderedTextOf(mathBlock).length, 17);
      expect(controller.findTextOf(mathBlock.blockId)!.length, 10);

      final MarkdownTextMatch pastFindEnd = MarkdownTextMatch(
        blockId: mathBlock.blockId,
        start: 0,
        end: 15,
      );
      final MarkdownTextMatch validMatch = controller.find('done').single;
      expect(validMatch.start, 6);
      expect(validMatch.end, 10);

      controller.setHighlights(<MarkdownTextMatch>[pastFindEnd, validMatch]);
      final List<MarkdownTextMatch> kept = controller.highlights.value.matches;
      expect(kept, <MarkdownTextMatch>[validMatch]);

      expect(
        await controller.revealMatch(pastFindEnd),
        MarkdownRevealResult.notFound,
      );
      // Mutation that fails this test: validating setHighlights or
      // revealMatch against renderedTextOf.length instead of findText.length.
    });

    testWidgets(
      'matches cannot cross inline math, display math, or Mermaid fence edges',
      (WidgetTester tester) async {
        final MarkdownController inlineMath = _controllerFor(
          'Area \$\\pi r^2\$ done\n',
        );
        expect(inlineMath.find('Area  done'), isEmpty);
        expect(inlineMath.find('Area'), hasLength(1));
        expect(inlineMath.find('done'), hasLength(1));

        final MarkdownController displayMath = _controllerFor(
          '> before\n>\n> \$\$x^2\$\$\n>\n> after\n',
        );
        final BlockQuoteNode mathQuote =
            displayMath.document.blocks.single as BlockQuoteNode;
        expect(mathQuote.children[1], isA<MathBlockNode>());
        expect(displayMath.find('before\n\n\n\nafter'), isEmpty);
        expect(displayMath.find('x^2'), isEmpty);
        expect(displayMath.find('before'), hasLength(1));
        expect(displayMath.find('after'), hasLength(1));

        const String mathOffSource = 'Block 480 \$alpha_0\$ tail.\n';
        final MarkdownController mathOffController = MarkdownController();
        addTearDown(mathOffController.dispose);
        await tester.pumpWidget(
          _view(
            mathOffSource,
            mathOffController,
            delegates: const MarkdownBuilderDelegates(enableBuiltInMath: false),
          ),
        );
        await _settle(tester);
        expect(mathOffController.find('alpha_0'), hasLength(1));
        expect(mathOffController.find('480 alpha_0'), isEmpty);
        expect(mathOffController.find('alpha_0 tail'), isEmpty);

        final MarkdownController closedMermaid = _controllerFor(
          '> before\n>\n> ```mermaid\n> graph TD; A-->B\n> ```\n>\n> after\n',
        );
        final BlockQuoteNode mermaidQuote =
            closedMermaid.document.blocks.single as BlockQuoteNode;
        final CodeBlockNode closedFence =
            mermaidQuote.children[1] as CodeBlockNode;
        expect(closedFence.isFenceClosed, isTrue);
        expect(closedMermaid.find('before\n\n\n\nafter'), isEmpty);
        expect(closedMermaid.find('graph'), isEmpty);
        expect(closedMermaid.find('before'), hasLength(1));
        expect(closedMermaid.find('after'), hasLength(1));

        final MarkdownController unclosedMermaid = _controllerFor(
          '- before\n\n  ```mermaid\n  graph TD; A-->B\n- after\n',
        );
        final ListNode unclosedList =
            unclosedMermaid.document.blocks.single as ListNode;
        final CodeBlockNode unclosedFence =
            unclosedList.items.first.children[1] as CodeBlockNode;
        expect(unclosedFence.isFenceClosed, isFalse);
        expect(unclosedMermaid.find('before\n\n\nafter'), isEmpty);
        expect(unclosedMermaid.find('graph'), isEmpty);
        expect(unclosedMermaid.find('before'), hasLength(1));
        expect(unclosedMermaid.find('after'), hasLength(1));

        final MarkdownController standaloneUnclosed = _controllerFor(
          '```mermaid\ngraph TD; A-->B\n',
        );
        expect(
          (standaloneUnclosed.document.blocks.single as CodeBlockNode)
              .isFenceClosed,
          isFalse,
        );
        expect(standaloneUnclosed.find('graph'), isEmpty);
        // Mutations that fail this test:
        // (a) setting endsAreEdges false on inlineMath, displayMath,
        //     mermaidFence, or unclosedMermaidFence;
        // (b) returning false from _replacesAtom for unclosedMermaidFence.
      },
    );

    testWidgets(
      'SliverMarkdownDocument records the drawing choice with no block mounted',
      (WidgetTester tester) async {
        const String source = 'Solve \$alpha_0\$ tail.\n';
        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        addTearDown(controller.dispose);

        expect(controller.find('alpha_0'), isEmpty);

        Widget buildSliver(MarkdownBuilderDelegates delegates) => _app(
          CustomScrollView(
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: doc,
                controller: controller,
                delegates: delegates,
                endBlockIndex: 0,
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          buildSliver(const MarkdownBuilderDelegates(enableBuiltInMath: false)),
        );
        await _settle(tester);
        expect(
          find.byType(MarkdownTopLevelBlockWidget, skipOffstage: false),
          findsNothing,
        );
        expect(find.byType(MarkdownContainerItemWidget), findsNothing);
        expect(controller.find('alpha_0'), hasLength(1));

        await tester.pumpWidget(buildSliver(const MarkdownBuilderDelegates()));
        await _settle(tester);
        expect(
          find.byType(MarkdownTopLevelBlockWidget, skipOffstage: false),
          findsNothing,
        );
        expect(controller.find('alpha_0'), isEmpty);
        // Mutation that fails this test: deleting
        // `recordFindDrawing(controller, findDrawingOf(widget.delegates))` in
        // `_SliverMarkdownDocumentState._syncControllerDocument` leaves the
        // controller on its default drawing so the first `find('alpha_0')`
        // returns empty.
      },
    );

    testWidgets(
      'non-scrolling MarkdownView records drawing choice through top-level block host',
      (WidgetTester tester) async {
        const String source = 'Solve \$alpha_0\$ tail.\n';
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        Widget buildNonScrolling(MarkdownBuilderDelegates delegates) => _app(
          Builder(
            builder: (BuildContext context) => MarkdownView(
              source,
              scrollable: false,
              controller: controller,
              delegates: delegates,
              theme: _theme(context),
            ),
          ),
        );

        await tester.pumpWidget(
          buildNonScrolling(
            const MarkdownBuilderDelegates(enableBuiltInMath: false),
          ),
        );
        await _settle(tester);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        expect(find.byType(MarkdownTopLevelBlockWidget), findsOneWidget);
        expect(controller.find('alpha_0'), hasLength(1));

        await tester.pumpWidget(
          buildNonScrolling(const MarkdownBuilderDelegates()),
        );
        await _settle(tester);
        expect(controller.find('alpha_0'), isEmpty);
        // Mutation that fails this test: deleting recordFindDrawing from
        // MarkdownTopLevelBlockWidget._registerWithController or
        // didUpdateWidget.
      },
    );

    testWidgets(
      'virtualized list records drawing choice through container-item host',
      (WidgetTester tester) async {
        final String source = <String>[
          for (int i = 0; i < 20; i++) '- item $i \$alpha_$i\$ tail',
        ].join('\n');
        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        final ListNode list = doc.blocks.single as ListNode;
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        addTearDown(controller.dispose);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);
        final ValueNotifier<bool> showDefault = ValueNotifier<bool>(false);
        addTearDown(showDefault.dispose);

        const MarkdownBuilderDelegates mathOff = MarkdownBuilderDelegates(
          enableBuiltInMath: false,
        );
        await tester.pumpWidget(
          _app(
            Column(
              children: <Widget>[
                SizedBox(
                  height: 120,
                  child: Builder(
                    builder: (BuildContext context) => MarkdownView.document(
                      document: doc,
                      controller: controller,
                      scrollController: scroll,
                      delegates: mathOff,
                      cacheExtent: 0,
                      theme: _theme(context),
                    ),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: showDefault,
                  builder: (BuildContext context, bool show, Widget? _) {
                    if (!show) {
                      return const SizedBox.shrink();
                    }
                    return SizedBox(
                      height: 60,
                      child: SingleChildScrollView(
                        child: MarkdownView.document(
                          document: doc,
                          scrollable: false,
                          controller: controller,
                          delegates: const MarkdownBuilderDelegates(),
                          theme: _theme(context),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
        await _settle(tester);

        final int mountedInitial = tester
            .widgetList(find.byType(MarkdownContainerItemWidget))
            .length;
        expect(mountedInitial, greaterThan(0));
        expect(mountedInitial, lessThan(20));
        expect(controller.find('alpha_19'), hasLength(1));

        showDefault.value = true;
        await _settle(tester);
        expect(controller.find('alpha_19'), isEmpty);

        showDefault.value = false;
        await _settle(tester);
        expect(controller.find('alpha_19'), isEmpty);

        scroll.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        expect(controller.find('alpha_19'), hasLength(1));

        // Verify MarkdownContainerItemWidget.didUpdateWidget updates drawing on
        // delegates rebuild without an enclosing SliverMarkdownDocument.
        final MarkdownController itemController = MarkdownController(
          initialDocument: doc,
        );
        addTearDown(itemController.dispose);
        expect(itemController.find('alpha_0'), isEmpty);

        Widget buildItemHost(MarkdownBuilderDelegates delegates) => _app(
          Builder(
            builder: (BuildContext context) => MarkdownContainerItemWidget(
              topBlock: list,
              rowBlock: list.items.first,
              itemIndex: 0,
              renderContext: MarkdownBlockRenderContext(
                theme: _theme(context),
                delegates: delegates,
                urlPolicy: MarkdownUrlPolicy.strict(),
                controller: itemController,
              ),
              bottomSpacing: 0,
              prebuiltInner: const SizedBox(height: 20),
            ),
          ),
        );

        await tester.pumpWidget(buildItemHost(mathOff));
        await _settle(tester);
        expect(itemController.find('alpha_0'), hasLength(1));

        await tester.pumpWidget(
          buildItemHost(const MarkdownBuilderDelegates()),
        );
        await _settle(tester);
        expect(itemController.find('alpha_0'), isEmpty);
        // Mutation that fails this test: deleting recordFindDrawing from
        // MarkdownContainerItemWidget._register or didUpdateWidget.
      },
    );

    testWidgets(
      'revealMatch maps find offset to rendered offset to open details with image in summary',
      (WidgetTester tester) async {
        const String source =
            '<details><summary>Sum ![long alt](x.png)</summary>\n\n'
            'Body needle\n\n</details>\n';
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(_view(source, controller));
        await _settle(tester);

        final DetailsBlockNode details = controller.document.blocks
            .whereType<DetailsBlockNode>()
            .single;
        expect(controller.isDetailsOpen(details.blockId), isFalse);

        final List<MarkdownTextMatch> found = controller.find('needle');
        expect(found, hasLength(1));

        final MarkdownRevealResult result = await _reveal(
          tester,
          controller.revealMatch(found.single, duration: Duration.zero),
        );
        expect(result, MarkdownRevealResult.matchShown);
        expect(controller.isDetailsOpen(details.blockId), isTrue);
        // Mutation that fails this test: passing match.start directly to
        // rendered.blockPathAt in revealMatch (leaves details closed and
        // returns blockReached).
      },
    );

    testWidgets(
      'revealMatch returns notFound when findTextRevision changes mid-reveal',
      (WidgetTester tester) async {
        const String source = 'Solve \$alpha_0\$ tail.\n';
        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        addTearDown(controller.dispose);

        Widget buildDocView(MarkdownBuilderDelegates delegates) => _app(
          Builder(
            builder: (BuildContext context) => MarkdownView.document(
              document: doc,
              controller: controller,
              delegates: delegates,
              theme: _theme(context),
            ),
          ),
        );

        await tester.pumpWidget(
          buildDocView(
            const MarkdownBuilderDelegates(enableBuiltInMath: false),
          ),
        );
        await _settle(tester);

        final List<MarkdownTextMatch> found = controller.find('tail');
        expect(found, hasLength(1));

        final Future<MarkdownRevealResult> reveal = controller.revealMatch(
          found.single,
          duration: Duration.zero,
        );
        await tester.pumpWidget(buildDocView(const MarkdownBuilderDelegates()));
        final MarkdownRevealResult result = await _reveal(tester, reveal);
        expect(result, MarkdownRevealResult.notFound);
        // Mutation that fails this test: removing the _findRevision guard from
        // relocate() in revealMatch (returns stale matchShown).
      },
    );

    testWidgets(
      'match spanning two virtualized list items highlights both items and reveals',
      (WidgetTester tester) async {
        final String source = <String>[
          '- item 0 alpha',
          '- beta item 1',
          for (int i = 2; i < 20; i++) '- item $i body',
        ].join('\n');
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(_view(source, controller));
        await _settle(tester);

        expect(find.byType(MarkdownContainerItemWidget), findsWidgets);
        final List<MarkdownTextMatch> found = controller.find('alpha\nbeta');
        expect(found, hasLength(1));

        controller.setHighlights(found, current: found.single);
        await _settle(tester);
        expect(_painted(tester)[_currentColor], <String>['alpha', 'beta']);

        final MarkdownRevealResult result = await _reveal(
          tester,
          controller.revealMatch(found.single, duration: Duration.zero),
        );
        expect(result, MarkdownRevealResult.matchShown);
        // Mutation that fails this test: rejecting ranges that cross a
        // virtualized item boundary instead of clipping them to [group.base,
        // groupEnd) in _applyHighlight and revealMatch.
      },
    );
  });
}
