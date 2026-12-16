import 'dart:typed_data' show Int32List;

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
import 'package:markdown_engine_flutter/src/delegates.dart'
    show MarkdownBuilderDelegates;
import 'package:markdown_engine_flutter/src/find_text.dart';

MarkdownRenderedText _renderedSingle(String source) {
  final MarkdownDocument doc = const MarkdownEngine().parse(source);
  return doc.renderedTextOf(doc.blocks.single);
}

void main() {
  group('buildFindText and MarkdownFindText.toRendered', () {
    test('toRendered maps identity and replaced graphic atoms', () {
      final MarkdownRenderedText plain = _renderedSingle('plain text\n');
      final MarkdownFindText plainFind = buildFindText(
        plain,
        MarkdownFindDrawing.defaultDrawing,
      );
      expect(plainFind.segments, isEmpty);
      expect(plainFind.toRendered(-1), 0);
      expect(plainFind.toRendered(0), 0);
      expect(plainFind.toRendered(5), 5);
      expect(plainFind.toRendered(10), 10);
      expect(plainFind.toRendered(99), 10);

      final MarkdownRenderedText withImage = _renderedSingle(
        'a![alt](x.png)b\n',
      );
      expect(withImage.text, 'aaltb');
      final MarkdownFindText imageFind = buildFindText(
        withImage,
        MarkdownFindDrawing.defaultDrawing,
      );
      expect(imageFind.text, 'ab');
      expect(imageFind.renderedLength, 5);
      expect(imageFind.edges, <int>[1]);
      expect(imageFind.toRendered(-1), 0);
      expect(imageFind.toRendered(0), 0);
      expect(imageFind.toRendered(1), 4);
      expect(imageFind.toRendered(2), 5);
      expect(imageFind.toRendered(99), 5);

      final MarkdownRenderedText onlyImage = _renderedSingle('![alt](x.png)\n');
      final MarkdownFindText emptyFind = buildFindText(
        onlyImage,
        MarkdownFindDrawing.defaultDrawing,
      );
      expect(emptyFind.text, '');
      expect(emptyFind.renderedLength, 3);
      expect(emptyFind.toRendered(0), 0);

      final MarkdownRenderedText withMath = _renderedSingle(
        'ab\$\\alpha\$cd\n',
      );
      expect(withMath.text, r'ab\alphacd');
      final Int32List mathInternal = Int32List.fromList(<int>[1, 2]);
      final MarkdownFindText mathFind = buildFindText(
        withMath,
        MarkdownFindDrawing.defaultDrawing,
        MarkdownGraphicTexts(
          formula: (String slice, {required bool display}) =>
              (text: 'XYZ', internalEdges: mathInternal),
        ),
      );
      expect(mathFind.text, 'abXYZcd');
      expect(mathFind.renderedLength, 10);
      expect(mathFind.toRendered(0), 0);
      expect(mathFind.toRendered(1), 1);
      expect(mathFind.toRendered(2), 2);
      expect(mathFind.toRendered(3), 2);
      expect(mathFind.toRendered(4), 2);
      expect(mathFind.toRendered(5), 8);
      expect(mathFind.toRendered(6), 9);
      expect(mathFind.toRendered(7), 10);
      // Mutations that fail this test:
      // (a) changing `<=` to `<` in MarkdownFindText.toRendered (maps
      //     toRendered(1) to 1 instead of 4 and toRendered(5) to 2 instead of
      //     8);
      // (b) returning `clamped` unconditionally in toRendered;
      // (c) setting reachesDrawnText to true on AtomKind.image in kGitHubFind
      //     (leaves 'alt' in imageFind.text).
    });

    test('MarkdownGraphicTexts.formula supplies text and edges', () {
      bool? seenInlineDisplay;
      String? seenInlineSlice;
      final MarkdownFindText inlineFind = buildFindText(
        _renderedSingle('a\$\\frac{x}{y}\$b\n'),
        MarkdownFindDrawing.defaultDrawing,
        MarkdownGraphicTexts(
          formula: (String slice, {required bool display}) {
            seenInlineDisplay = display;
            seenInlineSlice = slice;
            return (text: 'xy', internalEdges: Int32List.fromList(<int>[1]));
          },
        ),
      );
      expect(seenInlineDisplay, isFalse);
      expect(seenInlineSlice, r'\frac{x}{y}');
      expect(inlineFind.text, 'axyb');
      expect(inlineFind.edges, <int>[1, 2, 3]);
      expect(inlineFind.hasEdgeStrictlyInside(1, 2), isFalse);
      expect(inlineFind.hasEdgeStrictlyInside(2, 3), isFalse);
      expect(inlineFind.hasEdgeStrictlyInside(1, 3), isTrue);
      expect(inlineFind.hasEdgeStrictlyInside(0, 2), isTrue);
      expect(inlineFind.hasEdgeStrictlyInside(2, 4), isTrue);

      bool? seenBlockDisplay;
      String? seenBlockSlice;
      final MarkdownFindText displayFind = buildFindText(
        _renderedSingle('\$\$\\frac{x}{y}\$\$\n'),
        MarkdownFindDrawing.defaultDrawing,
        MarkdownGraphicTexts(
          formula: (String slice, {required bool display}) {
            seenBlockDisplay = display;
            seenBlockSlice = slice;
            return (text: 'xy', internalEdges: Int32List.fromList(<int>[1]));
          },
        ),
      );
      expect(seenBlockDisplay, isTrue);
      expect(seenBlockSlice, r'\frac{x}{y}');
      expect(displayFind.text, 'xy');
      expect(displayFind.edges, <int>[0, 1, 2]);
      expect(displayFind.hasEdgeStrictlyInside(0, 1), isFalse);
      expect(displayFind.hasEdgeStrictlyInside(1, 2), isFalse);
      expect(displayFind.hasEdgeStrictlyInside(0, 2), isTrue);
      // Mutation that fails this test: dropping rep.internalEdges when packing
      // edges in buildFindText (makes hasEdgeStrictlyInside(1, 3) false).
    });

    test('MarkdownGraphicTexts.diagramLabels joins labels with edges', () {
      bool? seenClosedUnclosed;
      String? seenClosedSlice;
      final MarkdownFindText closedFind = buildFindText(
        _renderedSingle('```mermaid\ngraph TD; A-->B\n```\n'),
        MarkdownFindDrawing.defaultDrawing,
        MarkdownGraphicTexts(
          diagramLabels: (String slice, {required bool unclosed}) {
            seenClosedUnclosed = unclosed;
            seenClosedSlice = slice;
            return const <String>['Alpha', 'Beta'];
          },
        ),
      );
      expect(seenClosedUnclosed, isFalse);
      expect(seenClosedSlice, 'graph TD; A-->B');
      expect(closedFind.text, 'Alpha\nBeta');
      expect(closedFind.edges, <int>[0, 5, 6, 10]);
      expect(closedFind.hasEdgeStrictlyInside(0, 5), isFalse);
      expect(closedFind.hasEdgeStrictlyInside(6, 10), isFalse);
      expect(closedFind.hasEdgeStrictlyInside(4, 7), isTrue);
      expect(closedFind.hasEdgeStrictlyInside(0, 6), isTrue);
      expect(closedFind.hasEdgeStrictlyInside(5, 10), isTrue);

      bool? seenOpenUnclosed;
      String? seenOpenSlice;
      final MarkdownFindText unclosedFind = buildFindText(
        _renderedSingle('```mermaid\ngraph TD; A-->B\n'),
        MarkdownFindDrawing.defaultDrawing,
        MarkdownGraphicTexts(
          diagramLabels: (String slice, {required bool unclosed}) {
            seenOpenUnclosed = unclosed;
            seenOpenSlice = slice;
            return const <String>['One'];
          },
        ),
      );
      expect(seenOpenUnclosed, isTrue);
      expect(seenOpenSlice, 'graph TD; A-->B');
      expect(unclosedFind.text, 'One');
      expect(unclosedFind.edges, <int>[0, 3]);
      expect(unclosedFind.hasEdgeStrictlyInside(0, 3), isFalse);
      // Mutations that fail this test:
      // (a) dropping internal edges between diagramLabels entries;
      // (b) treating unclosedMermaidFence as not replaced in _replacesAtom.
    });

    test('kGitHubFind drives replacement and findDrawingOf maps options', () {
      expect(kGitHubFind[AtomKind.image]!.reachesDrawnText, isFalse);
      expect(kGitHubFind[AtomKind.picture]!.reachesDrawnText, isFalse);
      expect(kGitHubFind[AtomKind.floatedImage]!.reachesDrawnText, isFalse);
      expect(kGitHubFind[AtomKind.quoteMark]!.reachesDrawnText, isFalse);
      expect(kGitHubFind[AtomKind.kbd]!.reachesDrawnText, isTrue);
      expect(kGitHubFind[AtomKind.inlineMath]!.reachesDrawnText, isTrue);
      expect(kGitHubFind[AtomKind.displayMath]!.reachesDrawnText, isTrue);
      expect(kGitHubFind[AtomKind.mermaidFence]!.reachesDrawnText, isTrue);
      expect(
        kGitHubFind[AtomKind.unclosedMermaidFence]!.reachesDrawnText,
        isTrue,
      );

      expect(
        findDrawingOf(const MarkdownBuilderDelegates()),
        MarkdownFindDrawing.defaultDrawing,
      );
      expect(
        findDrawingOf(
          const MarkdownBuilderDelegates(
            enableBuiltInMath: false,
            enableBuiltInMermaid: false,
          ),
        ),
        const MarkdownFindDrawing(
          inlineMath: false,
          displayMath: false,
          diagrams: false,
        ),
      );
    });
  });
}
