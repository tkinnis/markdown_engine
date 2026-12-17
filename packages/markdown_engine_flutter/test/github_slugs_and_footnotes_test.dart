import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

String _buildTallGithubDocument() {
  final StringBuffer buf = StringBuffer();
  buf.writeln('# 😀\n');
  buf.writeln('Cite normalized[^Note] near top.\n');
  for (int i = 1; i <= 40; i++) {
    buf.writeln('Spacer paragraph $i.\n');
  }
  buf.writeln('## 😀\n');
  for (int i = 41; i <= 80; i++) {
    buf.writeln('Spacer paragraph $i.\n');
  }
  buf.writeln('# Straße\n');
  buf.writeln('> ## Quote\tTab\n');
  buf.writeln('[^note]: Lowercase definition body.\n');
  return buf.toString();
}

Future<bool> _scrollAnchor(
  WidgetTester tester,
  MarkdownController controller,
  String slug,
) async {
  final Future<bool> result = controller.scrollToAnchor(
    slug,
    duration: Duration.zero,
  );
  await tester.pumpAndSettle();
  return result;
}

Future<void> _verifyGithubAnchorAndFootnoteBehavior(
  WidgetTester tester, {
  required MarkdownController controller,
  required ScrollController scrollController,
}) async {
  // Mounted `# 😀` at top must not register or match `'section'`.
  expect(scrollController.offset, equals(0.0));
  expect(await _scrollAnchor(tester, controller, 'section'), isFalse);

  // Off-screen second empty heading `## 😀` resolves to `'-1'`.
  expect(await _scrollAnchor(tester, controller, '-1'), isTrue);
  expect(scrollController.offset, greaterThan(0.0));

  // With `# 😀` scrolled off-screen, `'section'` still returns false.
  expect(await _scrollAnchor(tester, controller, 'section'), isFalse);

  // Off-screen `# Straße` matches `'straße'` and rejects case-folded `'strasse'`.
  expect(await _scrollAnchor(tester, controller, 'strasse'), isFalse);
  expect(await _scrollAnchor(tester, controller, 'straße'), isTrue);
  expect(find.text('Straße'), findsOneWidget);

  // Off-screen nested `> ## Quote\tTab` matches `'quotetab'` and rejects `'quote-tab'`.
  expect(await _scrollAnchor(tester, controller, 'quote-tab'), isFalse);
  expect(await _scrollAnchor(tester, controller, 'quotetab'), isTrue);

  // Footnote ref `[^Note]` jumps to `#fn-note` and backref `↩` jumps back.
  final SemanticsHandle semantics = tester.ensureSemantics();
  try {
    scrollController.jumpTo(0.0);
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('Footnote 1'), findsOne);

    final RenderParagraph refPara = tester.renderObject<RenderParagraph>(
      find
          .byWidgetPredicate(
            (Widget w) =>
                w is RichText &&
                w.text
                    .toPlainText(includeSemanticsLabels: false)
                    .contains('[1]'),
          )
          .first,
    );
    final int refStart = refPara.text
        .toPlainText(includeSemanticsLabels: false)
        .indexOf('[1]');
    final List<TextBox> refBoxes = refPara.getBoxesForSelection(
      TextSelection(baseOffset: refStart, extentOffset: refStart + 3),
    );
    await tester.tapAt(refPara.localToGlobal(refBoxes.first.toRect().center));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final double atFootnoteOffset = scrollController.offset;
    expect(atFootnoteOffset, greaterThan(0.0));
    expect(find.textContaining('Lowercase definition body.'), findsOneWidget);

    final RenderParagraph notePara = tester.renderObject<RenderParagraph>(
      find
          .byWidgetPredicate(
            (Widget w) =>
                w is RichText &&
                w.text.toPlainText(includeSemanticsLabels: false).contains('↩'),
          )
          .first,
    );
    final int arrowAt = notePara.text
        .toPlainText(includeSemanticsLabels: false)
        .indexOf('↩');
    final List<TextBox> arrowBoxes = notePara.getBoxesForSelection(
      TextSelection(baseOffset: arrowAt, extentOffset: arrowAt + 1),
    );
    await tester.tapAt(
      notePara.localToGlobal(arrowBoxes.first.toRect().center),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(scrollController.offset, lessThan(atFootnoteOffset));
    expect(find.semantics.byLabel('Footnote 1'), findsOne);
  } finally {
    semantics.dispose();
  }
}

void main() {
  const MarkdownOptions githubOptions = MarkdownOptions(
    headingSlugStyle: MarkdownSlugStyle.github,
    footnoteLabelMatching: MarkdownFootnoteLabelMatching.normalized,
  );

  group('Test 8: Flutter MarkdownController.scrollToAnchor & view parity for GitHub slugs and normalized footnotes', () {
    test('re-exports MarkdownSlugStyle, MarkdownFootnoteLabelMatching, and MarkdownFootnoteReference', () {
      // Mutation: omit any of the three new re-exports from
      // markdown_engine_flutter.dart.
      const MarkdownFootnoteReference ref = MarkdownFootnoteReference(
        label: 'missing',
        span: SourceSpan(
          startOffset: 0,
          endOffset: 10,
          startLine: 1,
          endLine: 1,
        ),
      );
      expect(ref.label, equals('missing'));
      expect(MarkdownSlugStyle.github, isNot(MarkdownSlugStyle.engine));
      expect(
        MarkdownFootnoteLabelMatching.normalized,
        isNot(MarkdownFootnoteLabelMatching.exact),
      );
    });

    testWidgets(
      'MarkdownView honors GitHub heading slugs and normalized footnote jumps',
      (WidgetTester tester) async {
        // Corpus fixtures: heading-slug-strasse, heading-slug-tab,
        // heading-slug-empty, footnote-case-insensitive-label.
        // Mutation: omit style in controller.dart (_blockMatchesAnchor),
        // block_renderer.dart (_headingSlugs), or
        // MarkdownBlockRenderContext.copyWith; register '' or 'section' on
        // `# 😀`; or mismatch `#fn-note` / `#fnref-note` labels.
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView(
                  _buildTallGithubDocument(),
                  options: githubOptions,
                  controller: controller,
                  scrollController: scrollController,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _verifyGithubAnchorAndFootnoteBehavior(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );

    testWidgets(
      'standalone SliverMarkdownDocument honors GitHub heading slugs and normalized footnote jumps',
      (WidgetTester tester) async {
        // Mutation: omit headingSlugStyle when constructing
        // MarkdownBlockRenderContext in sliver_markdown_document.dart.
        final MarkdownDocument doc = const MarkdownEngine().parse(
          _buildTallGithubDocument(),
          options: githubOptions,
        );
        final ScrollController scrollController = ScrollController();
        final MarkdownController controller = MarkdownController(
          initialDocument: doc,
        );
        controller.attachScrollController(scrollController);
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: CustomScrollView(
                  controller: scrollController,
                  slivers: <Widget>[
                    SliverMarkdownDocument(
                      document: doc,
                      controller: controller,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _verifyGithubAnchorAndFootnoteBehavior(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );

    testWidgets(
      'MarkdownView.streaming honors GitHub heading slugs and normalized footnote jumps',
      (WidgetTester tester) async {
        // Mutation: drop headingSlugStyle across streaming view rebuilds or
        // footnote anchor jumps in MarkdownView.streaming.
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: githubOptions,
        );
        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          stream.dispose();
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView.streaming(
                  controller: stream,
                  markdownController: controller,
                  scrollController: scrollController,
                  selectable: false,
                ),
              ),
            ),
          ),
        );

        final String full = _buildTallGithubDocument();
        const int step = 128;
        for (int i = 0; i < full.length; i += step) {
          final int end = i + step > full.length ? full.length : i + step;
          stream.append(full.substring(i, end));
          await tester.pump();
        }
        stream.finish();
        await tester.pumpAndSettle();

        await _verifyGithubAnchorAndFootnoteBehavior(
          tester,
          controller: controller,
          scrollController: scrollController,
        );
      },
    );

    testWidgets(
      'off-screen HeadingNode with slug == null (headingSlugs: false) uses GitHub slug fallback',
      (WidgetTester tester) async {
        // Corpus fixture: heading-slug-tab.
        // Mutation: fall back to slugifyHeadingText(block.text) without
        // headingSlugStyle in controller.dart or block_renderer.dart when
        // HeadingNode.slug is null.
        final StringBuffer buf = StringBuffer();
        buf.writeln('# Intro\n');
        for (int i = 1; i <= 80; i++) {
          buf.writeln('Spacer paragraph $i.\n');
        }
        buf.writeln('## Tab\there\n');

        final MarkdownController controller = MarkdownController();
        final ScrollController scrollController = ScrollController();
        addTearDown(() {
          controller.dispose();
          scrollController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600.0,
                height: 300.0,
                child: MarkdownView(
                  buf.toString(),
                  options: const MarkdownOptions(
                    headingSlugs: false,
                    headingSlugStyle: MarkdownSlugStyle.github,
                  ),
                  controller: controller,
                  scrollController: scrollController,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(await _scrollAnchor(tester, controller, 'tab-here'), isFalse);
        expect(await _scrollAnchor(tester, controller, 'tabhere'), isTrue);
        expect(scrollController.offset, greaterThan(0.0));
      },
    );
  });
}
