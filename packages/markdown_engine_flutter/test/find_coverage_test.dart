import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AlignedBlockNode,
        BlockQuoteNode,
        DetailsBlockNode,
        ListNode,
        ParagraphNode,
        PictureInlineNode;
// The one-walk case counts the rendered-text builder's node visits.
// ignore: implementation_imports
import 'package:markdown_engine/src/rendered_text.dart'
    show countRenderedTextNodeVisits;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show
        MarkdownBlockRenderContext,
        MarkdownContainerItemWidget,
        MarkdownTopLevelBlockWidget;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show bindDocumentImagePolicy;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, RenderMarkdownParagraph;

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

const Color _darkPage = Color(0xFF0F172A);
const Color _darkFill = Color(0x99FFC107);
const Color _darkCurrent = Color(0x99FF5722);

/// The dark theme over [_darkPage] with translucent find fills, so a fill's
/// pixel tells which surface it was composited over.
final MarkdownThemeData _darkTheme = const MarkdownThemeData.dark().copyWith(
  findMatchColor: _darkFill,
  currentFindMatchColor: _darkCurrent,
);

/// A faint find fill over [_darkPage] with a light code background, so the
/// glyph colour on a match tells the keycap's surface from the page: the fill
/// over the page takes white text and the fill over the keycap black.
const Color _faintFill = Color(0x40FFC107);
final MarkdownThemeData _lightKeycapTheme = _darkTheme.copyWith(
  codeBackground: const Color(0xFFF0F0F0),
  findMatchColor: _faintFill,
);

/// Pumps a [MarkdownView] of [data] under [theme], [_darkTheme] by default,
/// over a [ColoredBox] of [_darkPage] inside a [RepaintBoundary] keyed
/// [boundaryKey].
Future<void> _pumpDark(
  WidgetTester tester,
  String data,
  MarkdownController controller, {
  required GlobalKey boundaryKey,
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  MarkdownThemeData? theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RepaintBoundary(
          key: boundaryKey,
          child: ColoredBox(
            color: _darkPage,
            child: MarkdownView(
              data,
              controller: controller,
              options: options,
              delegates: delegates,
              theme: theme ?? _darkTheme,
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

/// The colour of the pixel at the centre of the character at content
/// [offset] of [leaf], read from the [RepaintBoundary] keyed [boundaryKey].
Future<Color> _pixelAtCharacter(
  WidgetTester tester,
  GlobalKey boundaryKey,
  MarkdownTextLeaf leaf,
  int offset,
) async {
  final RenderRepaintBoundary boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final Rect rect = leaf.textRangeRect(offset, offset + 1)!;
  final Offset at = boundary.globalToLocal(
    leaf.leafBox.localToGlobal(rect.center),
  );
  return (await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage();
    try {
      final ByteData? bytes = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final int i = (at.dy.floor() * image.width + at.dx.floor()) * 4;
      return Color.fromARGB(
        bytes!.getUint8(i + 3),
        bytes.getUint8(i),
        bytes.getUint8(i + 1),
        bytes.getUint8(i + 2),
      );
    } finally {
      image.dispose();
    }
  }))!;
}

/// Whether every channel of [a] and [b] is within one 8-bit step.
bool _within1(Color a, Color b) {
  final int x = a.toARGB32();
  final int y = b.toARGB32();
  for (int shift = 0; shift < 32; shift += 8) {
    if ((((x >> shift) & 0xFF) - ((y >> shift) & 0xFF)).abs() > 1) {
      return false;
    }
  }
  return true;
}

/// The WCAG 2 contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Every mounted content leaf, in tree order.
List<MarkdownTextLeaf> _contentLeaves(WidgetTester tester) =>
    <MarkdownTextLeaf>[
      for (final RenderObject ro
          in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        if (ro case final MarkdownTextLeaf leaf when leaf.isContentLeaf) leaf,
    ];

/// The one mounted content leaf whose content text is [text].
MarkdownTextLeaf _leafOf(WidgetTester tester, String text) {
  final List<MarkdownTextLeaf> leaves = <MarkdownTextLeaf>[
    for (final MarkdownTextLeaf leaf in _contentLeaves(tester))
      if (leaf.leafText == text) leaf,
  ];
  expect(leaves, hasLength(1), reason: 'one content leaf reads "$text"');
  return leaves.single;
}

/// The characters of [leaf] a find fill covers, in order.
String _filledText(MarkdownTextLeaf leaf) {
  final String text = leaf.leafText;
  final StringBuffer out = StringBuffer();
  for (int o = 0; o < text.length; o++) {
    if (leaf.debugFindFillAt(o) != null) {
      out.write(text[o]);
    }
  }
  return out.toString();
}

/// [_filledText] of every mounted content leaf that paints a find fill,
/// keyed by the leaf's content text.
Map<String, String> _filledLeaves(WidgetTester tester) => <String, String>{
  for (final MarkdownTextLeaf leaf in _contentLeaves(tester))
    if (_filledText(leaf) case final String filled when filled.isNotEmpty)
      leaf.leafText: filled,
};

/// Highlights [matches], the first of them current, and lets the highlight
/// install.
Future<void> _highlightAll(
  WidgetTester tester,
  MarkdownController controller,
  List<MarkdownTextMatch> matches,
) async {
  controller.setHighlights(matches, current: matches.first);
  await _settle(tester);
}

/// An abbreviation builder that pads the engine's label.
Widget _paddedAbbr(BuildContext _, AbbrInlineNode _, Widget child) =>
    Padding(padding: const EdgeInsets.all(2), child: child);

/// An abbreviation builder that draws an object replacement character before
/// the engine's label in a run of its own, which records no placeholders.
Widget _authorCharacterAbbr(BuildContext _, AbbrInlineNode _, Widget child) =>
    MarkdownRichText.rich(
      TextSpan(
        children: <InlineSpan>[
          const TextSpan(text: '￼ '),
          WidgetSpan(child: child),
        ],
      ),
    );

/// An inline math builder that draws the formula's source in an engine text
/// leaf.
InlineSpan _richTextInlineMath(
  BuildContext _,
  MathInlineNode node,
  TextStyle style,
  GestureRecognizer? _,
) => WidgetSpan(
  alignment: PlaceholderAlignment.baseline,
  baseline: TextBaseline.alphabetic,
  child: MarkdownRichText(node.latex, style: style),
);

/// A document of [source] parsed under GitHub's options.
MarkdownDocument _githubDoc(
  String source, {
  MarkdownBudgets budgets = const MarkdownBudgets(),
}) => const MarkdownEngine().parse(
  source,
  options: MarkdownOptions.github(budgets: budgets),
);

/// [count] lines of [tag] elements, the k-th holding [body] of k.
String _elements(String tag, int count, String Function(int k) body) =>
    <String>[for (int k = 0; k < count; k++) '<$tag>${body(k)}</$tag>']
        .join('\n');

/// Pumps a 600 by 300 scrolling [MarkdownView] of [doc] that builds a long
/// list or container row by row.
Future<({MarkdownController controller, ScrollController scroll})> _pumpRows(
  WidgetTester tester,
  MarkdownDocument doc,
) async {
  final MarkdownController controller = MarkdownController();
  addTearDown(controller.dispose);
  final ScrollController scroll = ScrollController();
  addTearDown(scroll.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            height: 300,
            child: MarkdownView.document(
              document: doc,
              controller: controller,
              scrollController: scroll,
              renderOptions: const MarkdownRenderOptions(
                virtualizeContainerItems: true,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (controller: controller, scroll: scroll);
}

/// The mounted content leaves whose content text is [text].
List<MarkdownTextLeaf> _leavesOf(WidgetTester tester, String text) =>
    <MarkdownTextLeaf>[
      for (final MarkdownTextLeaf leaf in _contentLeaves(tester))
        if (leaf.leafText == text) leaf,
    ];

/// Whether the whole content range `[start, end)` of [leaf] lies inside the
/// mounted [MarkdownView].
bool _shownInView(
  WidgetTester tester,
  MarkdownTextLeaf leaf,
  int start,
  int end,
) {
  final Rect viewport = tester.getRect(find.byType(MarkdownView));
  final Rect rect = MatrixUtils.transformRect(
    leaf.leafBox.getTransformTo(null),
    leaf.textRangeRect(start, end)!,
  );
  return viewport.inflate(0.5).contains(rect.topLeft) &&
      viewport.inflate(0.5).contains(rect.bottomRight);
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

  group('find coverage: text leaves inside inline widgets', () {
    testWidgets('a keycap paints its match over the keycap fill and reveals '
        'it', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpDark(
        tester,
        'x <kbd>Ctrl K</kbd> y\n',
        controller,
        boundaryKey: boundaryKey,
        theme: _lightKeycapTheme,
      );
      final List<MarkdownTextMatch> found = controller.find('Ctrl K');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await _settle(tester);

      final MarkdownTextLeaf keycap = _leafOf(tester, 'Ctrl K');
      expect(_filledLeaves(tester), <String, String>{'Ctrl K': 'Ctrl K'});
      final Color surface = Color.alphaBlend(
        _lightKeycapTheme.codeBackground,
        _darkPage,
      );
      // The FlutterTest font draws each glyph as a solid box, so the fill is
      // read at the space inside the match.
      final Color pixel = await _pixelAtCharacter(
        tester,
        boundaryKey,
        keycap,
        4,
      );
      final Color want = Color.alphaBlend(_faintFill, surface);
      expect(
        _within1(pixel, want),
        isTrue,
        reason:
            'pixel ${pixel.toARGB32().toRadixString(16)} where '
            '${want.toARGB32().toRadixString(16)}',
      );
      final Color onKeycap = markdownTextOnFill(
        fill: _faintFill,
        surface: surface,
      );
      expect(
        onKeycap,
        isNot(markdownTextOnFill(fill: _faintFill, surface: _darkPage)),
        reason: 'the glyph colour tells the keycap from the page',
      );
      expect(keycap.debugFindTextColorAt(0), onKeycap);

      final MarkdownRevealResult result = await _reveal(
        tester,
        controller.revealMatch(found.single, duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      // Mutations that fail this test: the walk returns at the first leaf
      // (nothing painted, the reveal reaches only the block), and the surface
      // resolver starts at the paragraph (the fill over the page).
    });

    testWidgets('a keycap deep in a tall paragraph is revealed by its own '
        'rect', (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final String filler = List<String>.filled(300, 'word').join(' ');
      await tester.pumpWidget(
        _view('lead $filler <kbd>Ctrl K</kbd> tail\n', controller),
      );
      await _settle(tester);
      final Rect viewport = tester.getRect(find.byType(MarkdownView));

      /// The global rect of [leaf]'s content range `[start, end)`.
      Rect globalRect(MarkdownTextLeaf leaf, int start, int end) =>
          MatrixUtils.transformRect(
            leaf.leafBox.getTransformTo(null),
            leaf.textRangeRect(start, end)!,
          );

      final MarkdownTextLeaf paragraph = _leafOf(tester, 'lead $filler ￼ tail');
      final Rect before = globalRect(
        paragraph,
        paragraph.leafText.length - 6,
        paragraph.leafText.length - 5,
      );
      expect(
        viewport.overlaps(before),
        isFalse,
        reason: 'the keycap starts below the viewport',
      );
      final List<MarkdownTextMatch> found = controller.find('Ctrl K');
      expect(found, hasLength(1));
      final MarkdownRevealResult result = await _reveal(
        tester,
        controller.revealMatch(found.single, duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      await _settle(tester);
      final Rect shown = globalRect(_leafOf(tester, 'Ctrl K'), 0, 6);
      expect(
        viewport.inflate(0.5).contains(shown.topLeft) &&
            viewport.inflate(0.5).contains(shown.bottomRight),
        isTrue,
        reason: 'keycap match at $shown inside the viewport $viewport',
      );
      // Mutation that fails this test: showing the keycap's rect from the
      // paragraph's box (the reveal stays at the paragraph's top).
    });

    testWidgets('builder labels and math chips paint their own matches', (
      WidgetTester tester,
    ) async {
      final MarkdownController abbr = MarkdownController();
      addTearDown(abbr.dispose);
      await tester.pumpWidget(
        _view(
          '<abbr title="t">HTML</abbr>s\n',
          abbr,
          delegates: const MarkdownBuilderDelegates(abbrBuilder: _paddedAbbr),
        ),
      );
      await _settle(tester);
      await _highlightAll(tester, abbr, abbr.find('HTML'));
      expect(_filledLeaves(tester), <String, String>{'HTML': 'HTML'});
      final List<MarkdownTextMatch> across = abbr.find('HTMLs');
      expect(across, hasLength(1));
      await _highlightAll(tester, abbr, across);
      expect(_filledLeaves(tester), <String, String>{
        'HTML': 'HTML',
        '￼s': 's',
      });

      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController chip = MarkdownController();
      addTearDown(chip.dispose);
      await _pumpDark(
        tester,
        'a \$x y\$ b\n',
        chip,
        boundaryKey: boundaryKey,
        delegates: const MarkdownBuilderDelegates(enableBuiltInMath: false),
      );
      final List<MarkdownTextMatch> formula = chip.find('x y');
      expect(formula, hasLength(1));
      chip.setHighlights(formula);
      await _settle(tester);
      expect(_filledLeaves(tester), <String, String>{'x y': 'x y'});
      final Color pixel = await _pixelAtCharacter(
        tester,
        boundaryKey,
        _leafOf(tester, 'x y'),
        1,
      );
      final Color want = Color.alphaBlend(
        _darkFill,
        Color.alphaBlend(_darkTheme.effectiveInlineCodeBackground, _darkPage),
      );
      expect(
        _within1(pixel, want),
        isTrue,
        reason:
            'pixel ${pixel.toARGB32().toRadixString(16)} where '
            '${want.toARGB32().toRadixString(16)}',
      );

      final MarkdownController nested = MarkdownController();
      addTearDown(nested.dispose);
      await tester.pumpWidget(
        _view(
          '<abbr title="t">a <kbd>K</kbd></abbr>\n',
          nested,
          delegates: const MarkdownBuilderDelegates(abbrBuilder: _paddedAbbr),
        ),
      );
      await _settle(tester);
      await _highlightAll(tester, nested, <MarkdownTextMatch>[
        ...nested.find('K'),
        ...nested.find('a'),
      ]);
      expect(_filledLeaves(tester), <String, String>{'a ￼': 'a', 'K': 'K'});
      // Mutations that fail this test: skipping a consumer widget's subtree
      // in the walk, recording an edge at a consumer widget's ends (red on
      // `HTMLs`), classifying math by node kind instead of the drawing choice
      // (the chip finds nothing), compositing the chip as opaque
      // `codeBackground` (red on the chip pixel), and pairing only a run's
      // own slots without descending through `none` slots (red on `K` and
      // `a`).
    });

    const String census =
        'lead <kbd>capw</kbd> mid <kbd>Kone <kbd>Ktwo <kbd>Kthree</kbd>'
        '</kbd></kbd> <sup>supw</sup> <sub>subw</sub> ^cart^ ~tild~ fn[^1] '
        '<abbr title="t">abru</abbr> [linkw](https://example.com) '
        '\$mathw\$ ![altw](x.png) '
        '<picture><img alt="picw" src="x.png"></picture>\n\n'
        '[^1]: notew\n';
    const List<String> censusWords = <String>[
      'capw',
      'Kone',
      'Ktwo',
      'Kthree',
      'supw',
      'subw',
      'cart',
      'tild',
      '1',
      'abru',
      'linkw',
      'notew',
      '↩',
    ];
    for (final (String name, MarkdownBuilderDelegates delegates, bool formula)
        in <(String, MarkdownBuilderDelegates, bool)>[
          (
            'the default builders',
            const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.block,
            ),
            false,
          ),
          (
            'an abbreviation builder',
            const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.block,
              abbrBuilder: _paddedAbbr,
            ),
            false,
          ),
          (
            'built-in math off',
            const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.block,
              enableBuiltInMath: false,
            ),
            true,
          ),
          (
            'an inline math builder drawing engine text',
            const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.block,
              mathInlineBuilder: _richTextInlineMath,
            ),
            true,
          ),
        ]) {
      testWidgets('every text kind under $name paints and reveals its match', (
        WidgetTester tester,
      ) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _view(
            census,
            controller,
            options: MarkdownOptions.github().copyWith(
              superscript: true,
              subscript: true,
            ),
            delegates: delegates,
          ),
        );
        await _settle(tester);
        expect(controller.find('altw'), isEmpty);
        expect(controller.find('picw'), isEmpty);
        for (final String word in <String>[
          ...censusWords,
          if (formula) 'mathw',
        ]) {
          final List<MarkdownTextMatch> found = controller.find(word);
          expect(found, hasLength(1), reason: word);
          await _highlightAll(tester, controller, found);
          expect(
            _filledLeaves(tester).values.join(),
            word,
            reason: 'painted for "$word"',
          );
          final MarkdownRevealResult result = await _reveal(
            tester,
            controller.revealMatch(found.single, duration: Duration.zero),
          );
          expect(result, MarkdownRevealResult.matchShown, reason: word);
        }
        // Mutations that fail this test: adding an image's alt to the find
        // text without painting it, and leaving keycaps out of the walk.
      });
    }

    testWidgets('each match paints at its own place', (
      WidgetTester tester,
    ) async {
      final MarkdownController same = MarkdownController();
      addTearDown(same.dispose);
      await tester.pumpWidget(_view('a <kbd>a</kbd> a\n', same));
      await _settle(tester);
      final List<MarkdownTextMatch> found = same.find('a');
      expect(found, hasLength(3));
      same.setHighlights(found, current: found[1]);
      await _settle(tester);
      final MarkdownTextLeaf paragraph = _leafOf(tester, 'a ￼ a');
      final MarkdownTextLeaf keycap = _leafOf(tester, 'a');
      expect(keycap.debugFindFillAt(0), _currentColor);
      expect(paragraph.debugFindFillAt(0), _matchColor);
      expect(paragraph.debugFindFillAt(4), _matchColor);
      same.setHighlights(found, current: found[2]);
      await _settle(tester);
      expect(keycap.debugFindFillAt(0), _matchColor);
      expect(paragraph.debugFindFillAt(0), _matchColor);
      expect(paragraph.debugFindFillAt(4), _currentColor);

      final MarkdownController pair = MarkdownController();
      addTearDown(pair.dispose);
      await tester.pumpWidget(_view('<kbd>A</kbd><kbd>B</kbd>\n', pair));
      await _settle(tester);
      final List<MarkdownTextMatch> both = <MarkdownTextMatch>[
        ...pair.find('A'),
        ...pair.find('B'),
      ];
      expect(both, hasLength(2));
      pair.setHighlights(both, current: both.last);
      await _settle(tester);
      expect(_leafOf(tester, 'A').debugFindFillAt(0), _matchColor);
      expect(_leafOf(tester, 'B').debugFindFillAt(0), _currentColor);

      final MarkdownController replaced = MarkdownController();
      addTearDown(replaced.dispose);
      await tester.pumpWidget(
        _view(
          '<abbr title="t">HTML</abbr> word\n',
          replaced,
          delegates: MarkdownBuilderDelegates(
            abbrBuilder: (BuildContext _, AbbrInlineNode _, Widget _) =>
                const MarkdownRichText('X'),
          ),
        ),
      );
      await _settle(tester);
      await _highlightAll(tester, replaced, replaced.find('word'));
      expect(_filledLeaves(tester), <String, String>{'￼ word': 'word'});
      // Mutation that fails this test: appending the nested pieces after
      // their parent's in one flat list (red on `a <kbd>a</kbd> a`).
    });

    testWidgets('a keycap holding right-to-left text paints its logical match '
        'with contrast', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String word = 'مفتاح';
      await _pumpDark(
        tester,
        'مرحبا <kbd>Key <span dir="rtl">$word</span>'
        '</kbd> عالم\n',
        controller,
        boundaryKey: boundaryKey,
        options: MarkdownOptions.github(),
        theme: _lightKeycapTheme,
      );
      final List<MarkdownTextMatch> found = controller.find(word);
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await _settle(tester);
      final MarkdownTextLeaf keycap = _leafOf(tester, 'Key $word');
      expect(_filledLeaves(tester), <String, String>{'Key $word': word});
      final Color surface = Color.alphaBlend(
        _lightKeycapTheme.codeBackground,
        _darkPage,
      );
      for (int o = 4; o < 4 + word.length; o++) {
        final Color fill = keycap.debugFindFillAt(o)!;
        final Color text = keycap.debugFindTextColorAt(o)!;
        expect(
          _contrast(text, Color.alphaBlend(fill, surface)),
          greaterThanOrEqualTo(4.5),
          reason: 'glyph at $o',
        );
      }
      expect(keycap.textRangeRect(4, 4 + word.length), isNotNull);
      // Mutations that fail this test: the walk reads the leaf's layout text
      // instead of its content text (the range shifts by the inserted unit),
      // and the surface resolver starts at the paragraph (white text over the
      // light keycap).
    });

    testWidgets('a streamed keycap keeps its highlight across chunks that '
        'leave it unchanged', (WidgetTester tester) async {
      final StreamingMarkdownController stream = StreamingMarkdownController()
        ..append('intro\n\nx <kbd>Ctrl</kbd> y');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
              theme: _theme(context),
            ),
          ),
        ),
      );
      await _settle(tester);
      await _highlightAll(tester, controller, controller.find('Ctrl'));
      expect(_filledLeaves(tester), <String, String>{'Ctrl': 'Ctrl'});

      int applied = controller.debugHighlightApplications;
      stream.append(' z');
      await _settle(tester);
      expect(controller.debugHighlightApplications, greaterThan(applied));
      expect(controller.highlights.value.matches, isEmpty);
      expect(_filledLeaves(tester), isEmpty);
      // The changed block, highlighted again, paints in its keycap's leaf.
      await _highlightAll(tester, controller, controller.find('Ctrl'));
      expect(_filledLeaves(tester), <String, String>{'Ctrl': 'Ctrl'});

      stream.append('\n\nlast');
      await _settle(tester);
      await _highlightAll(tester, controller, controller.find('Ctrl'));
      expect(_filledLeaves(tester), <String, String>{'Ctrl': 'Ctrl'});
      for (int chunk = 0; chunk < 3; chunk++) {
        applied = controller.debugHighlightApplications;
        stream.append(' more');
        await _settle(tester);
        expect(
          controller.debugHighlightApplications,
          applied,
          reason: 'chunk $chunk',
        );
        expect(_filledLeaves(tester), <String, String>{'Ctrl': 'Ctrl'});
      }

      final MarkdownController reading = MarkdownController();
      addTearDown(reading.dispose);
      await tester.pumpWidget(_view('x <kbd>Ctrl</kbd> y\n\nother\n', reading));
      await _settle(tester);
      await _highlightAll(tester, reading, reading.find('Ctrl'));
      applied = reading.debugHighlightApplications;
      await tester.pumpWidget(
        _view('x <kbd>Ctrl</kbd> y\n\nother edited\n', reading),
      );
      await _settle(tester);
      expect(reading.debugHighlightApplications, applied);
      expect(_filledLeaves(tester), <String, String>{'Ctrl': 'Ctrl'});
      // Mutation that fails this test: re-applying every highlighted block
      // on any document change.
    });

    testWidgets('a streaming diagram hint leaves the quote around it painted', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController stream = StreamingMarkdownController()
        ..append('intro\n\n> word\n>\n> ```mermaid\n\nafter\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => MarkdownView.streaming(
              controller: stream,
              markdownController: controller,
              theme: _theme(context),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Waiting for diagram definition...'), findsOneWidget);
      await _highlightAll(tester, controller, controller.find('word'));
      expect(_filledLeaves(tester), <String, String>{'word': 'word'});
      // Mutation that fails this test: drawing the hint as `MarkdownRichText`
      // (the quote's group does not place).
    });

    testWidgets('an author-typed object replacement character is text beside '
        'an inline widget, which keeps its own matches', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_view('a ￼ b <kbd>K</kbd> c\n', controller));
      await _settle(tester);
      final List<MarkdownTextMatch> found = <MarkdownTextMatch>[
        ...controller.find('K'),
        ...controller.find('￼ b'),
        ...controller.find('c'),
      ];
      expect(found, hasLength(3));
      controller.setHighlights(found, current: found.first);
      await _settle(tester);
      expect(_filledLeaves(tester), <String, String>{
        'a ￼ b ￼ c': '￼ bc',
        'K': 'K',
      });
      expect(
        await _reveal(tester, controller.revealMatch(found.first)),
        MarkdownRevealResult.matchShown,
      );

      final MarkdownController chip = MarkdownController();
      addTearDown(chip.dispose);
      await tester.pumpWidget(
        _view(
          'a ￼ \$x y\$ b\n',
          chip,
          delegates: const MarkdownBuilderDelegates(enableBuiltInMath: false),
        ),
      );
      await _settle(tester);
      await _highlightAll(tester, chip, chip.find('x y'));
      expect(_filledLeaves(tester), <String, String>{'x y': 'x y'});
      // Mutation that fails this test: counting a leaf's placeholders from
      // the object replacement characters of its content text instead of
      // `MarkdownTextLeaf.leafPlaceholders` (the counts differ, so the keycap
      // and the chip stay unpainted and the author's character is a
      // placeholder's wildcard instead of text).
    });

    // Mutations: the keycap's tables are resolved without
    // `holdsPlaceholders`, or the keycap draws its run through
    // `MarkdownRichText.rich` when its tables hold only placeholders (either
    // way its run records no placeholders and its two object replacement
    // characters do not number its one widget: red, the keycap paints ` z`
    // and the chip nothing); the same two for the abbreviation's label (red:
    // nothing is painted).
    testWidgets('a keycap and an abbreviation label that hold an inline '
        'widget beside an author-typed object replacement character keep '
        'their placeholders', (WidgetTester tester) async {
      for (final (
            String data,
            MarkdownOptions options,
            MarkdownBuilderDelegates delegates,
          )
          in <(String, MarkdownOptions, MarkdownBuilderDelegates)>[
            (
              'a <kbd>￼ z \$y w\$</kbd> b\n',
              const MarkdownOptions.github(),
              const MarkdownBuilderDelegates(enableBuiltInMath: false),
            ),
            (
              'a <abbr title="t">￼ z <kbd>y w</kbd></abbr> b\n',
              const MarkdownOptions(),
              const MarkdownBuilderDelegates(abbrBuilder: _paddedAbbr),
            ),
          ]) {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _view(data, controller, options: options, delegates: delegates),
        );
        await _settle(tester);
        final List<MarkdownTextMatch> found = <MarkdownTextMatch>[
          ...controller.find('￼ z'),
          ...controller.find('y w'),
        ];
        expect(found, hasLength(2), reason: data);
        await _highlightAll(tester, controller, found);
        expect(tester.takeException(), isNull);
        expect(_filledLeaves(tester), <String, String>{
          '￼ z ￼': '￼ z',
          'y w': 'y w',
        }, reason: data);
      }
    });

    testWidgets('a builder run that holds an object replacement character '
        'beside its widget keeps the paragraph painted', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view(
          '<abbr title="t">HTML</abbr> c\n',
          controller,
          delegates: const MarkdownBuilderDelegates(
            abbrBuilder: _authorCharacterAbbr,
          ),
        ),
      );
      await _settle(tester);
      final List<MarkdownTextMatch> found = controller.find('c');
      expect(found, hasLength(1));
      controller.setHighlights(found);
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(_filledLeaves(tester), <String, String>{'￼ c': 'c'});
      // Mutation that fails this test: asserting that a leaf's element
      // children match its placeholders (the builder's run records none, so
      // its object replacement characters stand for them).
    });

    testWidgets('one highlight application walks the rendered text once', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _view('> one\n>\n> two\n>\n> three\n', controller),
      );
      await _settle(tester);
      final MarkdownDocument document = controller.document;
      final MarkdownBlockNode block = document.blocks.single;
      final int oneWalk = countRenderedTextNodeVisits(
        () => document.renderedTextOf(block),
      ).$2;
      expect(oneWalk, greaterThan(0));
      final List<MarkdownTextMatch> found = controller.find('two');
      expect(found, hasLength(1));
      final int applied = controller.debugHighlightApplications;
      final int visits = countRenderedTextNodeVisits(
        () => controller.setHighlights(found),
      ).$2;
      expect(controller.debugHighlightApplications, applied + 1);
      // One walk checks the matches' ranges and one serves the application.
      expect(visits, 2 * oneWalk);
      // Mutation that fails this test: taking the application's find text and
      // its groups from two rendered-text walks (three walks).
    });
  });

  group('find coverage: rows of a split block', () {
    testWidgets('a split list paints the keycaps of its mounted rows and '
        'reveals the one in item 37', (WidgetTester tester) async {
      final MarkdownDocument doc = _githubDoc(
        '${<String>[for (int k = 0; k < 40; k++) switch (k) {
            3 => '- item 3 <kbd>Ctrl A</kbd>',
            37 => '- item 37 <kbd>Ctrl Z</kbd>',
            _ => '- item $k',
          }].join('\n')}\n',
      );
      final ListNode list = doc.blocks.single as ListNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpRows(tester, doc);
      expect(
        _contentLeaves(tester).length,
        lessThan(40),
        reason: 'the list builds row by row',
      );
      final List<MarkdownTextMatch> found = h.controller.find('Ctrl');
      expect(found, hasLength(2));
      h.controller.setHighlights(found);
      await _settle(tester);
      expect(_filledText(_leafOf(tester, 'Ctrl A')), 'Ctrl');
      final MarkdownRevealResult result = await _reveal(
        tester,
        h.controller.revealMatch(found[1], duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      expect(h.controller.readingPlace.itemId, list.items[37].blockId);
      final MarkdownTextLeaf keycap = _leafOf(tester, 'Ctrl Z');
      expect(_filledText(keycap), 'Ctrl');
      expect(_shownInView(tester, keycap, 0, 4), isTrue);
      // Mutation that fails this test: building nested targets only for the
      // first row group of a split block (the keycaps of the later rows
      // unpainted).
    });

    testWidgets('a split right-to-left div paints the keycaps of rows 2 and '
        '38 and reveal names row 38', (WidgetTester tester) async {
      final MarkdownDocument doc = _githubDoc(
        '<div dir="rtl">\n${_elements('p', 40, (int k) => k == 2 || k == 38 ? 'para $k <kbd>Ctrl $k</kbd>' : 'para $k')}\n</div>\n',
      );
      final AlignedBlockNode div =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpRows(tester, doc);
      expect(_contentLeaves(tester).length, lessThan(40));
      final List<MarkdownTextMatch> found = h.controller.find('Ctrl');
      expect(found, hasLength(2));
      h.controller.setHighlights(found);
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(_filledText(_leafOf(tester, 'Ctrl 2')), 'Ctrl');
      final MarkdownRevealResult result = await _reveal(
        tester,
        h.controller.revealMatch(found[1], duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      expect(h.controller.readingPlace.itemId, div.children[38].blockId);
      final MarkdownTextLeaf keycap = _leafOf(tester, 'Ctrl 38');
      expect(_filledText(keycap), 'Ctrl');
      expect(_shownInView(tester, keycap, 0, 4), isTrue);
      // Mutation that fails this test: passing the top block's host as a row
      // group's stopAt (the surface walk from row 2 meets the sliver first).
    });

    testWidgets('a keycap in item 250 of a list in a div is revealed by its '
        'item, and highlighting it walks the rendered text twice', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _githubDoc(
        '<div>\n<ul>\n${_elements('li', 300, (int k) => k == 250 ? 'item 250 <kbd>Ctrl K</kbd>' : 'item $k')}\n</ul>\n</div>\n',
      );
      final HtmlBlockNode top = doc.blocks.single as HtmlBlockNode;
      final ListNode list =
          (top.resolvedBlocks.single as AlignedBlockNode).children.single
              as ListNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpRows(tester, doc);
      final List<MarkdownTextMatch> found = h.controller.find('Ctrl K');
      expect(found, hasLength(1));
      final MarkdownRevealResult result = await _reveal(
        tester,
        h.controller.revealMatch(found.single, duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      expect(h.controller.readingPlace.itemId, list.items[250].blockId);
      final MarkdownTextLeaf keycap = _leafOf(tester, 'Ctrl K');
      expect(_shownInView(tester, keycap, 0, 6), isTrue);
      expect(
        _contentLeaves(tester).length,
        lessThan(100),
        reason: 'only the rows around item 250 are mounted',
      );

      final MarkdownDocument document = h.controller.document;
      final int oneWalk = countRenderedTextNodeVisits(
        () => document.renderedTextOf(top),
      ).$2;
      expect(oneWalk, greaterThan(0));
      final int applied = h.controller.debugHighlightApplications;
      final int visits = countRenderedTextNodeVisits(
        () => h.controller.setHighlights(found),
      ).$2;
      expect(h.controller.debugHighlightApplications, applied + 1);
      // One walk checks the match's range and one serves the application.
      expect(visits, 2 * oneWalk);
      expect(_filledText(keycap), 'Ctrl K');
      // Mutation that fails this test: finding each row's range by searching
      // the rendered text of the rows before it (the visits grow with the
      // rows above the mounted one).
    });

    testWidgets('a long HTML block resolved under the view\'s options paints '
        'the match in row 30', (WidgetTester tester) async {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '<section>\n${_elements('p', 40, (int k) => k == 30 ? 'para 30 needle' : 'para $k')}\n</section>\n',
      );
      expect(doc.options.resolveHtml, isFalse);
      // The block holds no fragment of its own: its rows resolve it through
      // its memo, and the rendered-text walk resolves it for itself.
      final AlignedBlockNode section =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpRows(tester, doc);
      expect(
        _contentLeaves(tester).length,
        lessThan(40),
        reason: 'the block builds row by row',
      );
      final List<MarkdownTextMatch> found = h.controller.find('needle');
      expect(found, hasLength(1));
      h.controller.setHighlights(found);
      final MarkdownRevealResult result = await _reveal(
        tester,
        h.controller.revealMatch(found.single, duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      expect(h.controller.readingPlace.itemId, section.children[30].blockId);
      expect(_filledText(_leafOf(tester, 'para 30 needle')), 'needle');
      // Mutation that fails this test: matching a row's blocks to the
      // recorded block ranges by identity (the row's blocks come from the
      // block's memo and the walk's from its own resolution, so row 30 finds
      // no range and stays unpainted).
    });

    testWidgets('forty equal rows each paint their own keycap', (
      WidgetTester tester,
    ) async {
      final MarkdownDocument doc = _githubDoc(
        '<div>\n${_elements('p', 40, (int _) => 'same <kbd>K</kbd>')}\n</div>\n',
      );
      final HtmlBlockNode top = doc.blocks.single as HtmlBlockNode;
      final AlignedBlockNode div =
          top.resolvedBlocks.single as AlignedBlockNode;
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpRows(tester, doc);
      final List<MarkdownTextMatch> found = h.controller.find('K');
      expect(found, hasLength(40));
      h.controller.setHighlights(found);
      await _settle(tester);
      final List<MarkdownTextLeaf> first = _leavesOf(tester, 'K');
      expect(first.length, inInclusiveRange(10, 39));
      for (final MarkdownTextLeaf leaf in first) {
        expect(_filledText(leaf), 'K');
      }
      final Future<bool> jumped = h.controller.jumpToPlace(
        MarkdownReadingPlace(
          blockIndex: 0,
          blockId: top.blockId,
          itemId: div.children[35].blockId,
        ),
      );
      await tester.pumpAndSettle();
      expect(await jumped, isTrue);
      expect(h.controller.readingPlace.itemId, div.children[35].blockId);
      final List<MarkdownTextLeaf> later = _leavesOf(tester, 'K');
      expect(later, isNotEmpty);
      for (final MarkdownTextLeaf leaf in later) {
        expect(_filledText(leaf), 'K');
      }
    });

    testWidgets('the last row of a cut list paints and reveals its match '
        'above the row notice', (WidgetTester tester) async {
      final MarkdownDocument doc = _githubDoc(
        '<ul>\n${_elements('li', 25, (int k) => k == 19 ? 'item 19 needle' : 'item $k')}\n</ul>\n',
        budgets: const MarkdownBudgets(maxHtmlListItems: 20),
      );
      final ListNode list =
          (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ListNode;
      expect(list.items, hasLength(20));
      final ({MarkdownController controller, ScrollController scroll}) h =
          await _pumpRows(tester, doc);
      expect(_contentLeaves(tester).length, lessThan(20));
      final List<MarkdownTextMatch> found = h.controller.find('needle');
      expect(found, hasLength(1));
      h.controller.setHighlights(found);
      final MarkdownRevealResult result = await _reveal(
        tester,
        h.controller.revealMatch(found.single, duration: Duration.zero),
      );
      expect(result, MarkdownRevealResult.matchShown);
      expect(h.controller.readingPlace.itemId, list.items.last.blockId);
      expect(
        <MarkdownTextLeaf>[
          for (final RenderObject ro
              in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
            if (ro case final MarkdownTextLeaf leaf
                when !leaf.isContentLeaf &&
                    leaf.leafText == '… 5 more items omitted')
              leaf,
        ],
        hasLength(1),
        reason: 'the last row draws the notice',
      );
      expect(_filledText(_leafOf(tester, 'item 19 needle')), 'needle');
      // Mutation that fails this test: drawing the notice as a content leaf
      // (the last row's group does not place, its match unpainted).
    });
  });
}
