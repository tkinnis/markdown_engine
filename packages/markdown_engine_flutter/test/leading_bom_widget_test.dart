import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/built_in_mermaid.dart'
    show isFencedCodeBlockClosed;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf;
import 'package:vector_graphics/vector_graphics.dart' show VectorGraphic;

List<String> _renderedWidgetTexts() {
  final List<String> out = <String>[];
  final Finder finder = find.byWidgetPredicate(
    (Widget w) => w is Text || w is RichText || w is MarkdownParagraphLeaf,
  );
  for (final Element e in finder.evaluate()) {
    final Widget w = e.widget;
    if (w is Text) {
      out.add(w.data ?? w.textSpan?.toPlainText() ?? '');
    } else if (w is RichText) {
      out.add(w.text.toPlainText());
    } else if (w is MarkdownParagraphLeaf) {
      out.add(w.plainText);
    }
  }
  return out;
}

void main() {
  setUp(() {
    MarkdownBuiltInRenderers.resetCacheDefaults();
    MarkdownBuiltInRenderers.clearCaches();
    MarkdownBuiltInRenderers.debugForceAsyncMermaidInTests = false;
  });

  tearDownAll(() async {
    await MarkdownBuiltInRenderers.dispose();
  });

  test('isFencedCodeBlockClosed respects node.span.startOffset after a skipped leading BOM', () {
    // Mutation guarded here:
    // - Hardcoding `start = 0` instead of `node.span.startOffset` in
    //   `isFencedCodeBlockClosed` (`built_in_mermaid.dart:579`) scans line 1
    //   (`\uFEFF\n`) on `'\uFEFF\n```mermaid\ngraph TD\n  A-->B\n'`, finds no
    //   opening fence (`openStart == -1`), and falsely returns `true` for the
    //   unclosed block.
    const MarkdownEngine engine = MarkdownEngine();
    const String openSrc = '\uFEFF```mermaid\ngraph TD\n  A-->B\n';
    final MarkdownDocument openDoc = engine.parse(openSrc);
    final CodeBlockNode openNode = openDoc.blocks.single as CodeBlockNode;
    expect(
      openNode.span,
      const SourceSpan(startOffset: 1, endOffset: 29, startLine: 1, endLine: 3),
    );
    expect(isFencedCodeBlockClosed(openSrc, openNode), isFalse);

    const String closedSrc = '\uFEFF```mermaid\ngraph TD\n  A-->B\n```\n';
    final MarkdownDocument closedDoc = engine.parse(closedSrc);
    final CodeBlockNode closedNode = closedDoc.blocks.single as CodeBlockNode;
    expect(
      closedNode.span,
      const SourceSpan(startOffset: 1, endOffset: 33, startLine: 1, endLine: 4),
    );
    expect(isFencedCodeBlockClosed(closedSrc, closedNode), isTrue);

    const String afterBlankOpenSrc = '\uFEFF\n```mermaid\ngraph TD\n  A-->B\n';
    final MarkdownDocument afterBlankOpenDoc = engine.parse(afterBlankOpenSrc);
    final CodeBlockNode afterBlankOpenNode =
        afterBlankOpenDoc.blocks.single as CodeBlockNode;
    expect(
      afterBlankOpenNode.span,
      const SourceSpan(startOffset: 2, endOffset: 30, startLine: 2, endLine: 4),
    );
    expect(
      isFencedCodeBlockClosed(afterBlankOpenSrc, afterBlankOpenNode),
      isFalse,
    );

    const String afterBlankClosedSrc =
        '\uFEFF\n```mermaid\ngraph TD\n  A-->B\n```\n';
    final MarkdownDocument afterBlankClosedDoc = engine.parse(
      afterBlankClosedSrc,
    );
    final CodeBlockNode afterBlankClosedNode =
        afterBlankClosedDoc.blocks.single as CodeBlockNode;
    expect(
      afterBlankClosedNode.span,
      const SourceSpan(startOffset: 2, endOffset: 34, startLine: 2, endLine: 5),
    );
    expect(
      isFencedCodeBlockClosed(afterBlankClosedSrc, afterBlankClosedNode),
      isTrue,
    );
  });

  testWidgets(
    'MarkdownView and StreamingMarkdownController omit leading BOM from rendered output and align heading, Mermaid, and line navigation',
    (WidgetTester tester) async {
      // Mutations guarded here:
      // - Failing to skip a leading `U+FEFF` before frontmatter/heading/Mermaid
      //   breaks `FrontmatterNode`, H1 `HeadingNode` on line 4, Mermaid
      //   `VectorGraphic` rendering, or emits `U+FEFF` into rendered text.
      // - Misaligning 1-based source line spans breaks `MarkdownController`
      //   `scrollToLine` targeting lines 1, 4, and 6.
      final StringBuffer srcBuf = StringBuffer(
        '\uFEFF---\ntitle: x\n---\n# Heading\n\n```mermaid\ngraph TD\n  A-->B\n```\n',
      );
      for (int i = 0; i < 20; i++) {
        srcBuf.writeln('\nFiller paragraph $i for scrollable line navigation.');
      }
      final String source = srcBuf.toString();

      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 640.0,
              height: 240.0,
              child: MarkdownView(
                source,
                controller: controller,
                scrollController: scrollController,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(controller.document.frontmatter?['title'], 'x');
      expect(controller.document.blocks[0], isA<FrontmatterNode>());
      expect(controller.document.blocks[1], isA<HeadingNode>());
      expect((controller.document.blocks[1] as HeadingNode).level, 1);
      expect(controller.document.blocks[1].span.startLine, 4);
      expect(controller.document.blocks[2], isA<CodeBlockNode>());
      expect(controller.document.blocks[2].span.startLine, 6);
      expect(controller.outline.single.text, 'Heading');
      expect(controller.outline.single.line, 4);

      final List<String> staticTexts = _renderedWidgetTexts();
      expect(
        staticTexts.any((String t) => t.contains('Heading')),
        isTrue,
        reason: 'Heading should render in MarkdownView',
      );
      expect(
        staticTexts.any((String t) => t.contains('\uFEFF')),
        isFalse,
        reason: 'Leading BOM must not appear in rendered text',
      );
      expect(
        controller.document.toPlainText(style: MarkdownTextStyle.rendered),
        isNot(contains('\uFEFF')),
      );

      final Future<bool> jumpHeading = controller.scrollToLine(
        4,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await jumpHeading, isTrue);
      expect(controller.readingPlace.blockIndex, 1);
      expect(
        controller.readingPlace.blockId,
        controller.document.blocks[1].blockId,
      );

      final Future<bool> jumpMermaid = controller.scrollToLine(
        6,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await jumpMermaid, isTrue);
      expect(controller.readingPlace.blockIndex, 2);
      expect(find.byType(VectorGraphic), findsOneWidget);

      final Future<bool> jumpFrontmatter = controller.scrollToLine(
        1,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(await jumpFrontmatter, isTrue);
      expect(controller.readingPlace.blockIndex, 0);

      // StreamingMarkdownController with BOM split ahead of frontmatter,
      // heading, and Mermaid fence.
      final StreamingMarkdownController stream = StreamingMarkdownController();
      addTearDown(stream.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 640.0,
              height: 600.0,
              child: MarkdownView.streaming(controller: stream),
            ),
          ),
        ),
      );

      stream.append('\uFEFF');
      await tester.pump();
      expect(stream.currentDocument.blocks, isEmpty);
      expect(tester.takeException(), isNull);

      stream.append(
        '---\ntitle: x\n---\n# Heading\n\n```mermaid\ngraph TD\n  A-->B\n',
      );
      await tester.pump();
      expect(stream.currentDocument.frontmatter?['title'], 'x');
      expect(find.text('Mermaid diagram preview'), findsOneWidget);
      expect(find.byType(VectorGraphic), findsNothing);
      final CodeBlockNode openMermaid =
          stream.currentDocument.blocks[2] as CodeBlockNode;
      expect(isFencedCodeBlockClosed(stream.buffer, openMermaid), isFalse);

      stream.append('```\n');
      await tester.pumpAndSettle();
      expect(find.byType(VectorGraphic), findsOneWidget);
      expect(find.text('Mermaid diagram preview'), findsNothing);
      final CodeBlockNode closedMermaid =
          stream.currentDocument.blocks[2] as CodeBlockNode;
      expect(isFencedCodeBlockClosed(stream.buffer, closedMermaid), isTrue);

      final MarkdownDocument finished = stream.finish();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(VectorGraphic), findsOneWidget);
      final List<String> streamedTexts = _renderedWidgetTexts();
      expect(streamedTexts.any((String t) => t.contains('Heading')), isTrue);
      expect(streamedTexts.any((String t) => t.contains('\uFEFF')), isFalse);
      expect(
        finished.toPlainText(style: MarkdownTextStyle.rendered),
        isNot(contains('\uFEFF')),
      );
    },
  );
}
