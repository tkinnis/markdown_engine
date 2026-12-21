import 'dart:io';

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        CodeSpanNode,
        DetailsBlockNode,
        HardBreakNode,
        InlineBreakNode,
        LinkNode,
        ParagraphNode,
        SoftBreakNode,
        SubscriptNode,
        TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show LinelessMarkdownInlines, MarkdownTextLeaf, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineControlScope;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show MarkdownInlineText, MarkdownInteractiveAction;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show alignLeavesToRenderedText, markdownPlaceholderCharacter;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show RenderMarkdownStreamingCanvas;

const Color _matchColor = Color(0xFF00AA00);
const Color _currentColor = Color(0xFFAA0000);

String _readCorpus(String relPath) =>
    File('../../corpus/$relPath').readAsStringSync();

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Set<RenderObject> _uniqueRenderObjects(WidgetTester tester) =>
    Set<RenderObject>.identity()..addAll(tester.allRenderObjects);

bool _hasAncestorContentLeaf(RenderObject ro) {
  RenderObject? parent = ro.parent;
  while (parent != null) {
    if (parent case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
      return true;
    }
    parent = parent.parent;
  }
  return false;
}

/// Top-level content text leaves mounted in the tree (excluding nested
/// `MarkdownRichText` leaves inside inline widget spans).
List<MarkdownTextLeaf> _topContentLeaves(WidgetTester tester) {
  final List<MarkdownTextLeaf> out = <MarkdownTextLeaf>[];
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
      if (!_hasAncestorContentLeaf(ro)) {
        out.add(leaf);
      }
    }
  }
  return out;
}

MarkdownTextLeaf? _firstDescendantContentLeaf(RenderObject root) {
  if (root case final MarkdownTextLeaf leaf when leaf.isContentLeaf) {
    return leaf;
  }
  MarkdownTextLeaf? found;
  root.visitChildren((RenderObject child) {
    found ??= _firstDescendantContentLeaf(child);
  });
  return found;
}

RenderParagraph? _firstDescendantRenderParagraph(RenderObject root) {
  if (root is RenderParagraph) {
    return root;
  }
  RenderParagraph? found;
  root.visitChildren((RenderObject child) {
    found ??= _firstDescendantRenderParagraph(child);
  });
  return found;
}

String _composePlaceholderChild(RenderObject child) {
  final MarkdownTextLeaf? nested = _firstDescendantContentLeaf(child);
  if (nested != null) {
    return _composeDrawnLeaf(nested);
  }
  final RenderParagraph? paragraph = _firstDescendantRenderParagraph(child);
  if (paragraph != null) {
    return paragraph.text.toPlainText(includeSemanticsLabels: false);
  }
  return '';
}

/// Composes the drawn text of [leaf], substituting each inline-widget
/// placeholder (`U+FFFC`) with the drawn text of its corresponding child box.
String _composeDrawnLeaf(MarkdownTextLeaf leaf) {
  final String raw = leaf.leafText;
  if (!raw.contains(markdownPlaceholderCharacter)) {
    return raw;
  }
  final RenderBox box = leaf.leafBox;
  if (box is! RenderParagraph) {
    return raw;
  }
  final List<RenderBox> children = <RenderBox>[];
  RenderBox? child = box.firstChild;
  while (child != null) {
    children.add(child);
    child = box.childAfter(child);
  }
  final StringBuffer out = StringBuffer();
  int childIndex = 0;
  for (int i = 0; i < raw.length; i++) {
    final int cu = raw.codeUnitAt(i);
    if (cu == 0xFFFC) {
      if (childIndex < children.length) {
        out.write(_composePlaceholderChild(children[childIndex++]));
      }
    } else if ((cu == 0x200E || cu == 0x200F) &&
        i + 2 < raw.length &&
        raw.codeUnitAt(i + 1) == 0xFFFC &&
        raw.codeUnitAt(i + 2) == cu) {
      if (childIndex < children.length) {
        out.write(_composePlaceholderChild(children[childIndex++]));
      }
      i += 2;
    } else {
      out.writeCharCode(cu);
    }
  }
  return out.toString();
}

Map<Color, List<String>> _paintedHighlights(WidgetTester tester) {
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

  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro is RenderMarkdownParagraph) {
      visit(ro.paintedText);
    } else if (ro is RenderParagraph) {
      visit(ro.text);
    }
  }
  return out;
}

RenderMarkdownStreamingCanvas? _findStreamingCanvas(WidgetTester tester) {
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro is RenderMarkdownStreamingCanvas) {
      return ro;
    }
  }
  return null;
}

typedef _DrawnCase = ({
  String label,
  String source,
  MarkdownOptions options,
  String expectedFirstBlock,
  bool expectCanvas,
  bool expectFlat,
});

typedef _EmptyBoxCase = ({
  String source,
  MarkdownOptions options,
  String expected,
});

typedef _DetailsAnchorCase = ({
  String label,
  String source,
  MarkdownOptions options,
});

typedef _AbbrCase = ({
  String source,
  String expectedOuter,
  String expectedInner,
  String expectedRendered,
});

typedef _TtCase = ({String label, MarkdownOptions options, String expected});

typedef _SingleFastNodeCase = ({
  String id,
  List<MarkdownInlineNode> nodes,
  MarkdownOptions options,
  bool expectLineless,
});

typedef _FastSourceCase = ({String source, String expected});

void main() {
  group('fast path, rich path, streaming canvas and find alignment', () {
    // Mutations:
    // (a) retain private whitespace state in `buildFastSimpleInlineSpan` or
    //     `_InlineBuildAccumulator` -> drawn text diverges from
    //     `renderedTextOf` and `alignLeavesToRenderedText` returns null;
    // (b) call `walker.atom()` inside `_InlineBuildAccumulator.recordVisibleAtom`
    //     -> `a <sub>1 </sub> b` keeps the trailing space outside `<sub>` and
    //     draws `a 1  b` instead of `a 1 b`.
    final List<_DrawnCase> cases = <_DrawnCase>[
      (
        label: 'heading double space',
        source: '## Two  Spaces\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'Two Spaces',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'paragraph double space',
        source: 'keep  two\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'keep two',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'prose tab',
        source: 'a\tb\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a b',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'CR entity under default options',
        source: 'x &#13; y\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'x y',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'CR entity under github preset',
        source: 'x &#13; y\n',
        options: const MarkdownOptions.github(),
        expectedFirstBlock: 'x y',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'form feed preserved as text',
        source: 'a&#12;b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a\fb',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'non-breaking spaces preserved',
        source: 'a&nbsp;&nbsp;b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a\u00A0\u00A0b',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'leading space entity stripped',
        source: '&#32;x\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'x',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'PI, declaration, and CDATA corpus fixture',
        source: _readCorpus('github/inputs/inline-pi-decl-cdata.md'),
        options: const MarkdownOptions(),
        expectedFirstBlock: 'Inline and and in one paragraph.',
        expectCanvas: false,
        expectFlat: true,
      ),
      (
        label: 'crossed formatting tags corpus fixture',
        source: _readCorpus('github/inputs/inline-crossed-formatting-tags.md'),
        options: const MarkdownOptions(),
        expectedFirstBlock:
            'Crossed bold both italic trailing, plus stray closer here.',
        expectCanvas: false,
        expectFlat: true,
      ),
      (
        label: 'phase-two trim across raw mark before br',
        source: '<mark>a </mark><br>b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a\nb',
        expectCanvas: false,
        expectFlat: true,
      ),
      (
        label: 'block-final br suppressed',
        source: 'x<br>\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'x',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'double trailing br keeps one newline',
        source: 'x<br><br>\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'x\n',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'inline code atom',
        source: 'a  `c`  b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a c b',
        expectCanvas: true,
        expectFlat: true,
      ),
      (
        label: 'inline image atom',
        source: 'a  ![alt](local.png)  b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a alt b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'inline picture atom',
        source:
            'a  <picture><source media="(prefers-color-scheme: dark)" '
            'srcset="dark.png"><img src="light.png" alt="pic"></picture>  b\n',
        options: const MarkdownOptions.github(),
        expectedFirstBlock: 'a pic b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'inline math atom',
        source: 'a  \$x\$  b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a x b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'footnote reference atom',
        source: 'a  [^1]  b\n\n[^1]: note\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a [1] b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'kbd depth 1 own context',
        source: 'a  <kbd> K </kbd>  b\n',
        options: const MarkdownOptions.github(),
        expectedFirstBlock: 'a K b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'kbd depth 2 own context',
        source: 'a  <kbd>x<kbd> y</kbd></kbd>  b\n',
        options: const MarkdownOptions.github(),
        expectedFirstBlock: 'a xy b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'kbd depth 3 shared container at cap',
        source: 'a  <kbd><kbd>x<kbd> y</kbd></kbd></kbd>  b\n',
        options: const MarkdownOptions.github(),
        expectedFirstBlock: 'a x y b',
        expectCanvas: false,
        expectFlat: false,
      ),
      (
        label: 'raw q marks',
        source: 'a  <q> hi </q>  b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a “ hi ” b',
        expectCanvas: false,
        expectFlat: true,
      ),
      (
        label: 'shared-container sub trailing space threads out',
        source: 'a <sub>1 </sub> b\n',
        options: const MarkdownOptions(),
        expectedFirstBlock: 'a 1 b',
        expectCanvas: false,
        expectFlat: true,
      ),
    ];

    for (final _DrawnCase tc in cases) {
      testWidgets(
        '${tc.label} matches renderedTextOf across scrollable, non-scrolling, and streaming views',
        (WidgetTester tester) async {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            tc.source,
            options: tc.options,
          );
          final String expected = doc.renderedTextOf(doc.blocks.first).text;
          expect(expected, tc.expectedFirstBlock, reason: tc.label);

          const MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
            enableBuiltInMath: false,
          );

          for (final bool scrollable in const <bool>[true, false]) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    tc.source,
                    options: tc.options,
                    delegates: delegates,
                    scrollable: scrollable,
                    selectable: false,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull, reason: tc.label);

            final List<MarkdownTextLeaf> leaves = _topContentLeaves(tester);
            expect(leaves, isNotEmpty, reason: tc.label);
            final MarkdownTextLeaf firstLeaf = leaves.first;
            expect(
              _composeDrawnLeaf(firstLeaf),
              expected,
              reason: '${tc.label} (scrollable: $scrollable)',
            );
            if (tc.expectFlat) {
              expect(
                firstLeaf.leafText,
                expected,
                reason: '${tc.label} flat leaf (scrollable: $scrollable)',
              );
            }
            expect(
              alignLeavesToRenderedText(expected, <String>[firstLeaf.leafText]),
              isNotNull,
              reason: '${tc.label} alignment (scrollable: $scrollable)',
            );
          }

          final StreamingMarkdownController stream =
              StreamingMarkdownController(options: tc.options);
          addTearDown(stream.dispose);
          stream.append(tc.expectCanvas ? '${tc.source}\n\ntail\n' : tc.source);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView.streaming(
                  controller: stream,
                  delegates: tc.expectCanvas
                      ? const MarkdownBuilderDelegates()
                      : delegates,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull, reason: tc.label);

          if (tc.expectCanvas) {
            final RenderMarkdownStreamingCanvas? canvas = _findStreamingCanvas(
              tester,
            );
            expect(canvas, isNotNull, reason: '${tc.label} canvas mount');
            final List<
              ({
                String plainText,
                InlineSpan? span,
                Offset offset,
                double width,
                int lineCount,
              })
            >
            runs = canvas!.debugTextRuns;
            expect(runs, isNotEmpty, reason: tc.label);
            expect(
              runs.first.plainText,
              expected,
              reason: '${tc.label} canvas debugTextRuns',
            );
          } else {
            final List<MarkdownTextLeaf> streamLeaves = _topContentLeaves(
              tester,
            );
            expect(streamLeaves, isNotEmpty, reason: tc.label);
            expect(
              _composeDrawnLeaf(streamLeaves.first),
              expected,
              reason: '${tc.label} streaming widget leaf',
            );
          }
        },
      );
    }

    testWidgets('find and setHighlights paint collapsed heading Two Spaces', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '## Two  Spaces\n',
              controller: controller,
              theme: const MarkdownThemeData.light().copyWith(
                findMatchColor: _matchColor,
                currentFindMatchColor: _currentColor,
              ),
              selectable: false,
            ),
          ),
        ),
      );
      await _settle(tester);

      final List<MarkdownTextMatch> matches = controller.find('Two Spaces');
      expect(matches, hasLength(1));
      controller.setHighlights(matches);
      await _settle(tester);
      expect(_paintedHighlights(tester)[_matchColor], <String>['Two Spaces']);
    });
  });

  group('script trailing-space width and phase-two trimming', () {
    // Mutation: trim trailing spaces inside the <sub> span ('1' instead of
    // '1 ') -> spaced leaf measures the same width as the tight leaf and draws
    // 'a 1b' instead of 'a 1 b'.
    testWidgets(
      'sub span keeps trailing space and measures wider in a <sub>1 </sub> b',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView('a <sub>1 </sub> b\n', selectable: false),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownParagraph spacedLeaf =
            _topContentLeaves(tester).single as RenderMarkdownParagraph;
        expect(spacedLeaf.leafText, 'a 1 b');
        final double spacedWidth = spacedLeaf.getMaxIntrinsicWidth(
          double.infinity,
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView('a <sub>1</sub>b\n', selectable: false),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownParagraph tightLeaf =
            _topContentLeaves(tester).single as RenderMarkdownParagraph;
        expect(tightLeaf.leafText, 'a 1b');
        final double tightWidth = tightLeaf.getMaxIntrinsicWidth(
          double.infinity,
        );

        expect(spacedWidth, greaterThan(tightWidth));
      },
    );

    // Mutation: seal the <sub> span before phase-two lookahead sees <br> ->
    // leaf draws 'a 1 \nb' instead of 'a 1\nb'.
    testWidgets(
      'phase-two lookahead trims trailing space inside sub before <br>',
      (WidgetTester tester) async {
        const String source = 'a <sub>1 </sub><br>b\n';
        final MarkdownDocument doc = const MarkdownEngine().parse(source);
        final String rendered = doc.renderedTextOf(doc.blocks.single).text;
        expect(rendered, 'a 1\nb');

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: MarkdownView(source, selectable: false)),
          ),
        );
        await tester.pump();

        final RenderMarkdownParagraph leaf =
            _topContentLeaves(tester).single as RenderMarkdownParagraph;
        expect(leaf.leafText, 'a 1\nb');
        expect(leaf.leafText, rendered);
        expect(
          alignLeavesToRenderedText(rendered, <String>[leaf.leafText]),
          isNotNull,
        );
      },
    );
  });

  group('inherited preserve regions and empty code', () {
    // Mutations:
    // (a) fail to inherit `inPreserve` into child lists or own-context keycaps
    //     -> `<code>*a  b*</code>` or `x <code><kbd>a  b</kbd></code>`
    //     collapses to `'a b'`;
    // (b) treat empty `CodeSpanNode('')` or `<code></code>` as non-empty atom
    //     -> `a <code></code> b` draws `'a  b'` instead of `'a b'`.
    testWidgets(
      'preserves whitespace inside emphasis and keycaps under raw code',
      (WidgetTester tester) async {
        const String emInCode = '<code>*a  b*</code>\n';
        final MarkdownDocument emDoc = const MarkdownEngine().parse(emInCode);
        expect(emDoc.renderedTextOf(emDoc.blocks.single).text, 'a  b');

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: MarkdownView(emInCode, selectable: false)),
          ),
        );
        await tester.pump();
        final MarkdownTextLeaf emLeaf = _topContentLeaves(tester).single;
        expect(emLeaf.leafText, 'a  b');

        const String kbdInCode = 'x <code><kbd>a  b</kbd></code>\n';
        final MarkdownDocument kbdDoc = const MarkdownEngine().parse(
          kbdInCode,
          options: const MarkdownOptions.github(),
        );
        expect(kbdDoc.renderedTextOf(kbdDoc.blocks.single).text, 'x a  b');

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                kbdInCode,
                options: MarkdownOptions.github(),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final MarkdownTextLeaf kbdOuter = _topContentLeaves(tester).single;
        expect(kbdOuter.leafText, 'x \u{FFFC}');
        expect(_composeDrawnLeaf(kbdOuter), 'x a  b');
        final Finder keycapRichText = find.descendant(
          of: find.descendant(
            of: find.byType(MarkdownView),
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is Container &&
                  w.decoration is BoxDecoration &&
                  (w.decoration! as BoxDecoration).border != null,
            ),
          ),
          matching: find.byType(MarkdownRichText),
        );
        expect(keycapRichText, findsOneWidget);
        expect(
          tester
              .widget<MarkdownRichText>(keycapRichText)
              .textSpan
              ?.toPlainText(),
          'a  b',
        );
      },
    );

    testWidgets(
      'empty raw code and empty CodeSpanNode collapse surrounding spaces',
      (WidgetTester tester) async {
        for (final (String source, MarkdownOptions options)
            in <(String, MarkdownOptions)>[
              ('a <code></code> b\n', const MarkdownOptions()),
              (
                '<div>a <code></code> b</div>\n',
                const MarkdownOptions.github(),
              ),
            ]) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: options,
          );
          expect(
            doc.renderedTextOf(doc.blocks.single).text,
            'a b',
            reason: source,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(source, options: options, selectable: false),
              ),
            ),
          );
          await tester.pump();
          final MarkdownTextLeaf leaf = _topContentLeaves(tester).single;
          expect(leaf.leafText, 'a b', reason: source);
        }

        // Fast-path empty CodeSpanNode('') leaves whitespace state unchanged.
        final MarkdownDocument fastEmptyCodeDoc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-empty-code',
              children: <MarkdownInlineNode>[
                TextNode('a '),
                CodeSpanNode(''),
                TextNode(' b'),
              ],
            ),
          ],
        );
        expect(
          fastEmptyCodeDoc.renderedTextOf(fastEmptyCodeDoc.blocks.single).text,
          'a b',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: fastEmptyCodeDoc,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final MarkdownTextLeaf fastLeaf = _topContentLeaves(tester).single;
        expect(fastLeaf, isA<RenderMarkdownParagraph>());
        expect(fastLeaf.leafText, 'a b');
      },
    );
  });

  group('empty script and abbr boxes omit widgets and hoist anchors', () {
    // Mutations:
    // (a) build a WidgetSpan when `!drewContent` -> U+FFFC and Transform
    //     appear in the tree, or an abbreviation control with its tooltip
    //     gestures mounts;
    // (b) drop `childSpans` when `!drewContent` -> `scrollToAnchor` returns
    //     false for anchors inside empty `<sub>` or `<abbr>`.
    testWidgets(
      'empty sub, subscript, and abbr draw plain paragraphs with zero widget spans',
      (WidgetTester tester) async {
        int abbrBuilderCalls = 0;
        final List<_EmptyBoxCase> cases = <_EmptyBoxCase>[
          (
            source: 'a <sub> </sub> b\n',
            options: const MarkdownOptions(),
            expected: 'a b',
          ),
          (
            source: 'x<sub> </sub>\n',
            options: const MarkdownOptions(),
            expected: 'x',
          ),
          (
            source: 'a ~&#32;~ b\n',
            options: const MarkdownOptions(scriptRule: MarkdownScriptRule.any),
            expected: 'a b',
          ),
          (
            source: 'a <abbr title="t"> </abbr> b\n',
            options: const MarkdownOptions(),
            expected: 'a b',
          ),
        ];

        for (final _EmptyBoxCase tc in cases) {
          final String source = tc.source;
          final MarkdownOptions options = tc.options;
          final String expected = tc.expected;
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: options,
          );
          if (source.contains('~&#32;~')) {
            final ParagraphNode para = doc.blocks.single as ParagraphNode;
            expect(para.children.whereType<SubscriptNode>(), hasLength(1));
          }
          expect(
            doc.renderedTextOf(doc.blocks.single).text,
            expected,
            reason: source,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  options: options,
                  delegates: MarkdownBuilderDelegates(
                    abbrBuilder:
                        (BuildContext _, AbbrInlineNode _, Widget child) {
                          abbrBuilderCalls++;
                          return child;
                        },
                  ),
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final MarkdownTextLeaf leaf = _topContentLeaves(tester).single;
          expect(leaf, isA<RenderMarkdownParagraph>(), reason: source);
          expect(leaf.leafText, expected, reason: source);
          expect(
            leaf.leafText.contains(markdownPlaceholderCharacter),
            isFalse,
            reason: source,
          );
          expect(
            find.byType(SliverMarkdownDocument),
            findsOneWidget,
            reason: source,
          );
          expect(
            find.descendant(
              of: find.byType(SliverMarkdownDocument),
              matching: find.byType(Transform),
            ),
            findsNothing,
            reason: source,
          );
          expect(find.byType(InlineControlScope), findsNothing, reason: source);
        }
        expect(abbrBuilderCalls, 0);
      },
    );

    testWidgets(
      'anchors inside empty sub and abbr hoist and remain scroll targets',
      (WidgetTester tester) async {
        for (final (String source, String slug) in const <(String, String)>[
          ('a <sub><a id="i"></a> </sub> b\n', 'i'),
          ('a <abbr title="t"><a id="j"></a></abbr> b\n', 'j'),
        ]) {
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('empty-anchor-app-$slug'),
              home: Scaffold(
                body: SizedBox(
                  height: 240,
                  child: MarkdownView(
                    source,
                    key: ValueKey<String>('empty-anchor-view-$slug'),
                    controller: controller,
                    padding: const EdgeInsets.only(top: 600, bottom: 600),
                    cacheExtent: 1200,
                    selectable: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(
            find.byType(SliverMarkdownDocument),
            findsOneWidget,
            reason: source,
          );
          expect(
            find.descendant(
              of: find.byType(SliverMarkdownDocument),
              matching: find.byType(Transform),
            ),
            findsNothing,
            reason: source,
          );
          for (final InlineControlScope scope
              in tester.widgetList<InlineControlScope>(
                find.byType(InlineControlScope),
              )) {
            expect(scope.tables.hasTooltipControl, isFalse, reason: source);
          }
          expect(controller.scrollController!.offset, 0.0, reason: source);

          final Future<bool> scrolled = controller.scrollToAnchor(
            slug,
            duration: Duration.zero,
          );
          await tester.pumpAndSettle();
          expect(await scrolled, isTrue, reason: source);
          expect(
            controller.scrollController!.offset,
            greaterThan(0.0),
            reason: source,
          );
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  });

  group('details summary label and anchor landing', () {
    // Mutation: replace `summary.inlines` with `[TextNode('Details')]` instead
    // of appending `TextNode(summary.label!)` after `summary.inlines` ->
    // `scrollToAnchor('d')` fails on `<details open id="d">x</details>` under
    // `MarkdownOptions.github()`.
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('MarkdownOptions()', const MarkdownOptions()),
          ('MarkdownOptions.github()', const MarkdownOptions.github()),
        ]) {
      testWidgets(
        '<details open>x</details> draws Details and x matching renderedTextOf under $name',
        (WidgetTester tester) async {
          const String source = '<details open>x</details>\n';
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: options,
          );
          expect(doc.renderedTextOf(doc.blocks.single).text, 'Details\nx');

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(source, options: options, selectable: false),
              ),
            ),
          );
          await tester.pump();

          final List<String> drawn = <String>[
            for (final MarkdownTextLeaf leaf in _topContentLeaves(tester))
              _composeDrawnLeaf(leaf),
          ];
          expect(drawn, <String>['Details', 'x']);
          expect(find.bySemanticsLabel('Details'), findsOneWidget);
          final MarkdownInteractiveAction disclosure = tester
              .widget<MarkdownInteractiveAction>(
                find.byType(MarkdownInteractiveAction),
              );
          expect(disclosure.semanticLabel, 'Details');
        },
      );
    }

    final List<_DetailsAnchorCase> anchorCases = <_DetailsAnchorCase>[
      (
        label: 'details open id under github',
        source: '<details open id="d">x</details>\n',
        options: const MarkdownOptions.github(),
      ),
      (
        label: 'details open id with empty summary under github',
        source: '<details open id="d"><summary></summary>x</details>\n',
        options: const MarkdownOptions.github(),
      ),
      (
        label: '3-line anchor-wrapped details open under default options',
        source: '<a id="d">\n<details open>x</details>\n</a>\n',
        options: const MarkdownOptions(),
      ),
    ];

    for (final _DetailsAnchorCase tc in anchorCases) {
      final String label = tc.label;
      final String source = tc.source;
      final MarkdownOptions options = tc.options;
      testWidgets('$label draws Details and x and scrolls to anchor d', (
        WidgetTester tester,
      ) async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        expect(
          doc.renderedTextOf(doc.blocks.single).text,
          'Details\nx',
          reason: label,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 240,
                child: MarkdownView(
                  source,
                  options: options,
                  controller: controller,
                  padding: const EdgeInsets.only(top: 600, bottom: 600),
                  cacheExtent: 1200,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final List<String> drawn = <String>[
          for (final MarkdownTextLeaf leaf in _topContentLeaves(tester))
            _composeDrawnLeaf(leaf),
        ];
        expect(drawn, <String>['Details', 'x'], reason: label);
        expect(controller.scrollController!.offset, 0.0, reason: label);

        final Future<bool> scrolled = controller.scrollToAnchor(
          'd',
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        expect(await scrolled, isTrue, reason: label);
        expect(
          controller.scrollController!.offset,
          greaterThan(0.0),
          reason: label,
        );
      });
    }

    // Mutation: use `summary.inlines` from `detailsSummaryOf` instead of
    // `widget.node.summaryInlines` in `_MarkdownDetailsBlockState.build` ->
    // after an incremental prefix edit shifts the details block, `imageBuilder`
    // receives the pre-shift span offsets instead of the shifted ones.
    testWidgets(
      'shifted details summary forwards shifted image span to imageBuilder',
      (WidgetTester tester) async {
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String baseSource =
            'Lead\n\n<details><summary>![alt](a.png)</summary>\n\nx\n\n</details>\n';
        const String prepend = 'Extra 1\nExtra 2\n\n';

        final MarkdownDocument doc0 = engine.parse(baseSource);
        final DetailsBlockNode details0 = doc0.blocks[1] as DetailsBlockNode;
        final ImageNode img0 = details0.summaryInlines
            .whereType<ImageNode>()
            .single;
        expect(img0.span.startOffset, greaterThan(0));

        final MarkdownDocument doc1 = inc
            .parseIncremental('$prepend$baseSource', previousDocument: doc0)
            .document;
        final DetailsBlockNode details1 = doc1.blocks[2] as DetailsBlockNode;
        expect(details1.blockId, details0.blockId);
        expect(
          identical(details1.contentIdentity, details0.contentIdentity),
          isTrue,
        );
        final ImageNode img1 = details1.summaryInlines
            .whereType<ImageNode>()
            .single;
        expect(img1.span.startOffset, img0.span.startOffset + prepend.length);
        expect(img1.span.endOffset, img0.span.endOffset + prepend.length);
        expect(img1.span.startLine, img0.span.startLine + 3);

        final List<SourceSpan> recorded = <SourceSpan>[];
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          imageBuilder: (BuildContext _, ImageNode node) {
            recorded.add(node.span);
            return Text(node.alt);
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('details-summary-shift'),
                  document: doc0,
                  delegates: delegates,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(recorded, <SourceSpan>[img0.span]);

        recorded.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('details-summary-shift'),
                  document: doc1,
                  delegates: delegates,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(recorded, <SourceSpan>[img1.span]);
        expect(recorded.single, isNot(equals(img0.span)));

        recorded.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 400.0,
                child: MarkdownView.document(
                  key: const ValueKey<String>('details-summary-shift-fresh'),
                  document: doc1,
                  delegates: delegates,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(recorded, <SourceSpan>[img1.span]);
        expect(recorded.single, isNot(equals(img0.span)));
      },
    );
  });

  group('rich inline builder paths', () {
    // Mutation: in `_MarkdownInlineTextState._buildInline`, change
    // `walker.atom(nonEmpty: false)` on empty `CodeSpanNode` to `walker.atom()`
    // -> the space after the empty code span is kept (`'a  b x'` instead of
    // `'a b x'`).
    testWidgets(
      'rich path empty CodeSpanNode collapses adjacent spaces before LinkNode',
      (WidgetTester tester) async {
        const MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-rich-empty-code',
              children: <MarkdownInlineNode>[
                TextNode('a '),
                CodeSpanNode(''),
                TextNode(' b '),
                LinkNode(
                  destination: 'https://example.com',
                  children: <MarkdownInlineNode>[TextNode('x')],
                ),
              ],
            ),
          ],
        );
        final String expected = doc.renderedTextOf(doc.blocks.single).text;
        expect(expected, 'a b x');

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: doc,
                scrollable: false,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownInlineText), findsOneWidget);
        final MarkdownTextLeaf leaf = _topContentLeaves(tester).single;
        expect(leaf.leafText, 'a b x');
        expect(leaf.leafText, expected);
      },
    );

    // Mutation: in `_MarkdownInlineTextState._buildAbbrSpan`, give the
    // builder's `childAcc` a fresh `DrawnInline` instead of sharing
    // `acc.walker` -> the inner abbr paragraph trims its trailing space
    // (`'H'` instead of `'H '`) on `'a <abbr title="t">H </abbr> b'`, and on
    // `'a <abbr title="t">H</abbr> b'` the outer leaf drops the space after
    // the abbr (`'a \u{FFFC}b'` instead of `'a \u{FFFC} b'`). Without a
    // builder the abbreviation is text in the outer leaf, which equals the
    // rendered text with no placeholder.
    testWidgets(
      'an abbrBuilder placeholder shares the DrawnInline walker with the outer paragraph, and the default abbreviation is outer text',
      (WidgetTester tester) async {
        const List<_AbbrCase> cases = <_AbbrCase>[
          (
            source: 'a <abbr title="t">H </abbr> b\n',
            expectedOuter: 'a \u{FFFC}b',
            expectedInner: 'H ',
            expectedRendered: 'a H b',
          ),
          (
            source: 'a <abbr title="t">H</abbr> b\n',
            expectedOuter: 'a \u{FFFC} b',
            expectedInner: 'H',
            expectedRendered: 'a H b',
          ),
        ];
        for (final _AbbrCase tc in cases) {
          final MarkdownDocument doc = const MarkdownEngine().parse(tc.source);
          expect(
            doc.renderedTextOf(doc.blocks.single).text,
            tc.expectedRendered,
            reason: tc.source,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  tc.source,
                  key: UniqueKey(),
                  delegates: MarkdownBuilderDelegates(
                    abbrBuilder: (
                      BuildContext _,
                      AbbrInlineNode _,
                      Widget child,
                    ) => child,
                  ),
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final MarkdownTextLeaf outer = _topContentLeaves(tester).single;
          expect(outer.leafText, tc.expectedOuter, reason: tc.source);
          final RenderParagraph outerBox = outer.leafBox as RenderParagraph;
          final RenderBox abbrSlot = outerBox.firstChild!;
          expect(outerBox.childAfter(abbrSlot), isNull, reason: tc.source);
          final RenderParagraph abbrParagraph = _firstDescendantRenderParagraph(
            abbrSlot,
          )!;
          expect(
            abbrParagraph.text.toPlainText(includeSemanticsLabels: false),
            tc.expectedInner,
            reason: tc.source,
          );
          expect(
            _composeDrawnLeaf(outer),
            tc.expectedRendered,
            reason: tc.source,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  tc.source,
                  key: UniqueKey(),
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final MarkdownTextLeaf drawn = _topContentLeaves(tester).single;
          expect(drawn.leafText, tc.expectedRendered, reason: tc.source);
          expect(
            (drawn.leafBox as RenderParagraph).firstChild,
            isNull,
            reason: tc.source,
          );
        }
      },
    );

    // Mutation: in `_MarkdownInlineTextState.build`, change
    // `resolveHtml: widget.resolveHtml` to `resolveHtml: false` -> the GitHub
    // preset case collapses `<tt>x  y</tt>` to `'a x y b'` instead of
    // `'a x  y b'`.
    testWidgets(
      'raw tt preserves whitespace under github preset and collapses under default options',
      (WidgetTester tester) async {
        const String source = 'a <tt>x  y</tt> b\n';
        const List<_TtCase> cases = <_TtCase>[
          (
            label: 'github preset',
            options: MarkdownOptions.github(),
            expected: 'a x  y b',
          ),
          (
            label: 'default options',
            options: MarkdownOptions(),
            expected: 'a x y b',
          ),
        ];
        for (final _TtCase tc in cases) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: tc.options,
          );
          expect(
            doc.renderedTextOf(doc.blocks.single).text,
            tc.expected,
            reason: tc.label,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  options: tc.options,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(
            find.byType(MarkdownInlineText),
            findsOneWidget,
            reason: tc.label,
          );
          final MarkdownTextLeaf leaf = _topContentLeaves(tester).single;
          expect(leaf.leafText, tc.expected, reason: tc.label);
        }
      },
    );
  });

  group('fast-path inline arms', () {
    // Mutation: swap expectLineless on any case or hardcode
    // softBreakAsHardBreak in inlineLeafFor -> the mismatched case fails its
    // LinelessMarkdownInlines / RenderMarkdownParagraph assertion.
    testWidgets(
      'single break and empty code span lists mount lineless or empty paragraph as specified',
      (WidgetTester tester) async {
        const List<_SingleFastNodeCase> cases = <_SingleFastNodeCase>[
          (
            id: 'p-single-inline-break',
            nodes: <MarkdownInlineNode>[InlineBreakNode()],
            options: MarkdownOptions(),
            expectLineless: false,
          ),
          (
            id: 'p-single-hard-break',
            nodes: <MarkdownInlineNode>[HardBreakNode()],
            options: MarkdownOptions(),
            expectLineless: false,
          ),
          (
            id: 'p-single-soft-break-false',
            nodes: <MarkdownInlineNode>[SoftBreakNode()],
            options: MarkdownOptions(softBreakAsHardBreak: false),
            expectLineless: true,
          ),
          (
            id: 'p-single-soft-break-true',
            nodes: <MarkdownInlineNode>[SoftBreakNode()],
            options: MarkdownOptions(softBreakAsHardBreak: true),
            expectLineless: false,
          ),
          (
            id: 'p-single-empty-code-span',
            nodes: <MarkdownInlineNode>[CodeSpanNode('')],
            options: MarkdownOptions(),
            expectLineless: true,
          ),
        ];
        for (final _SingleFastNodeCase tc in cases) {
          final MarkdownDocument doc = MarkdownDocument(
            source: '',
            options: tc.options,
            blocks: <MarkdownBlockNode>[
              ParagraphNode(blockId: tc.id, children: tc.nodes),
            ],
          );
          expect(doc.renderedTextOf(doc.blocks.single).text, '', reason: tc.id);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView.document(
                  document: doc,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.byType(MarkdownInlineText), findsNothing, reason: tc.id);
          final List<MarkdownTextLeaf> leaves = _topContentLeaves(tester);
          if (tc.expectLineless) {
            expect(
              find.byType(LinelessMarkdownInlines),
              findsOneWidget,
              reason: tc.id,
            );
            expect(leaves, isEmpty, reason: tc.id);
            expect(
              _uniqueRenderObjects(tester).whereType<RenderMarkdownParagraph>(),
              isEmpty,
              reason: tc.id,
            );
          } else {
            expect(
              find.byType(LinelessMarkdownInlines),
              findsNothing,
              reason: tc.id,
            );
            final MarkdownTextLeaf leaf = leaves.single;
            expect(leaf, isA<RenderMarkdownParagraph>(), reason: tc.id);
            expect(leaf.leafText, '', reason: tc.id);
          }
        }
      },
    );

    testWidgets(
      'single strong, single emphasis, and emphasis-wrapped br draw via fast path',
      (WidgetTester tester) async {
        const List<_FastSourceCase> cases = <_FastSourceCase>[
          (source: '**a  b**\n', expected: 'a b'),
          (source: '*a  b*\n', expected: 'a b'),
          (source: 'a *<br>* b\n', expected: 'a\nb'),
          (source: 'a *<br>*\n', expected: 'a'),
        ];
        for (final _FastSourceCase tc in cases) {
          final MarkdownDocument doc = const MarkdownEngine().parse(tc.source);
          final String rendered = doc.renderedTextOf(doc.blocks.single).text;
          expect(rendered, tc.expected, reason: tc.source);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  tc.source,
                  scrollable: false,
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(
            find.byType(MarkdownInlineText),
            findsNothing,
            reason: tc.source,
          );
          final MarkdownTextLeaf leaf = _topContentLeaves(tester).single;
          expect(leaf, isA<RenderMarkdownParagraph>(), reason: tc.source);
          expect(leaf.leafText, tc.expected, reason: tc.source);
          expect(
            alignLeavesToRenderedText(rendered, <String>[leaf.leafText]),
            isNotNull,
            reason: tc.source,
          );
        }
      },
    );
  });
}
