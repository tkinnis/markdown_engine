import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show findAnchorBlockPath;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;

const Size _viewport = Size(600.0, 300.0);

String _spacers(int count, String prefix) =>
    <String>[for (int i = 0; i < count; i++) '$prefix $i.\n\n'].join();

/// A link to `#Setup` on the first screen, then an anchor `Setup` and, far
/// below it, an anchor `setup`, each well past the first screen.
final String _source =
    'Jump to [exact case](#Setup).\n\n'
    '${_spacers(30, 'Before')}'
    '<a id="Setup"></a>First target.\n\n'
    '${_spacers(30, 'Between')}'
    '<a id="setup"></a>Second target.\n\n'
    '${_spacers(30, 'After')}';

/// A lowercase anchor `setup` eighty blocks down, reached by hops over
/// unmounted blocks; `Setup` names it only through the lowercase fallback.
final String _farLowercase =
    'Top.\n\n${_spacers(80, 'Before')}'
    '<a id="setup"></a>Far target.\n\n'
    '${_spacers(20, 'After')}';

/// The paragraph drawing [text]: a plain paragraph draws through
/// `FastMarkdownText`, and one holding an anchor through a `RichText`.
Finder _paragraph(String text) => find.byWidgetPredicate(
  (Widget w) =>
      (w is FastMarkdownText && w.plainText.contains(text)) ||
      (w is RichText && w.text.toPlainText().contains(text)),
);

/// Matches a scroll offset that lies between the scroll offsets of the top
/// and the bottom of the paragraph drawing [text], so the anchor at the
/// start of that paragraph is the one at the viewport top.
Matcher _landsOn(WidgetTester tester, String text) {
  final RenderBox box = tester.renderObject<RenderBox>(_paragraph(text));
  final double top = RenderAbstractViewport.of(box)
      .getOffsetToReveal(box, 0.0)
      .offset;
  return inInclusiveRange(top - 1.0, top + box.size.height);
}

/// Taps the centre of the first line box of [target] inside the one
/// paragraph whose plain text contains it. A paragraph holding a live text
/// link draws with its text-run controls as a rich paragraph, measured by its
/// own render paragraph; a plain one draws through `FastMarkdownText`,
/// measured by laying out its span at the render box's width.
Future<void> _tapText(WidgetTester tester, String target) async {
  final Finder textFinder = find.byWidgetPredicate(
    (Widget w) => w is FastMarkdownText && w.plainText.contains(target),
  );
  if (textFinder.evaluate().isEmpty) {
    // The render tree walk can reach one render object more than once.
    final RenderParagraph paragraph = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .where(
          (RenderParagraph p) => p.text
              .toPlainText(includeSemanticsLabels: false)
              .contains(target),
        )
        .toSet()
        .single;
    final int idx = paragraph.text
        .toPlainText(includeSemanticsLabels: false)
        .indexOf(target);
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: idx, extentOffset: idx + target.length),
    );
    expect(boxes, isNotEmpty);
    await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    await tester.pumpAndSettle();
    return;
  }
  expect(textFinder, findsOneWidget);
  final FastMarkdownText text = tester.widget<FastMarkdownText>(textFinder);
  final RenderBox box = tester.renderObject<RenderBox>(textFinder);
  final int idx = text.plainText.indexOf(target);
  final TextPainter painter = TextPainter(
    text: text.textSpan,
    textDirection: text.resolvedTextDirection,
    textAlign: text.resolvedTextAlign,
    textScaler: text.resolvedTextScaler,
  )..layout(maxWidth: box.size.width);
  addTearDown(painter.dispose);
  final List<TextBox> boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: idx, extentOffset: idx + target.length),
  );
  expect(boxes, isNotEmpty);
  await tester.tapAt(box.localToGlobal(boxes.first.toRect().center));
  await tester.pumpAndSettle();
}

void main() {
  Widget view(
    String source,
    MarkdownOptions options,
    MarkdownController controller,
    ScrollController scroll,
  ) => MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: _viewport.width,
          height: _viewport.height,
          child: MarkdownView(
            source,
            options: options,
            controller: controller,
            scrollController: scroll,
            selectable: false,
          ),
        ),
      ),
    ),
  );

  Future<(MarkdownController, ScrollController)> mount(
    WidgetTester tester,
    MarkdownOptions options, {
    String? source,
  }) async {
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      view(source ?? _source, options, controller, scroll),
    );
    await tester.pumpAndSettle();
    return (controller, scroll);
  }

  Future<bool> jump(
    WidgetTester tester,
    MarkdownController controller,
    ScrollController scroll,
    String slug,
  ) async {
    scroll.jumpTo(0.0);
    await tester.pumpAndSettle();
    final Future<bool> result = controller.scrollToAnchor(
      slug,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    return result;
  }

  for (final (String name, MarkdownOptions options)
      in <(String, MarkdownOptions)>[
        ('github()', const MarkdownOptions.github()),
        ('githubComment()', const MarkdownOptions.githubComment()),
      ]) {
    group('under $name', () {
      // Mutation: drop the lowercase fallback in the lookup (`Setup` finds
      // no anchor and the call returns false).
      testWidgets('scrollToAnchor tries the fragment as given, then '
          'lowercased, and lands on the first matching anchor', (
        WidgetTester tester,
      ) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mount(tester, options);
        for (final String slug in <String>[
          'Setup',
          '#Setup',
          'user-content-Setup',
          'SETUP',
          'setup',
        ]) {
          expect(await jump(tester, controller, scroll, slug), isTrue);
          expect(scroll.offset, _landsOn(tester, 'First target'), reason: slug);
        }
        expect(await jump(tester, controller, scroll, 'Setupx'), isFalse);
        expect(findAnchorBlockPath(controller, 'Setup'), isNotNull);
      });

      // Mutation: drop the lowercase fallback in the lookup (the tap stays
      // at the top).
      testWidgets('a tap on a link to #Setup lands on the first anchor', (
        WidgetTester tester,
      ) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mount(tester, options);
        expect(scroll.offset, 0.0);
        await _tapText(tester, 'exact case');
        expect(scroll.offset, greaterThan(0.0));
        expect(scroll.offset, _landsOn(tester, 'First target'));
      });

      // Mutation: resolve the fragment as given, without the lowercase
      // fallback, when the jump re-resolves its anchor after a document
      // change (`Setup` names no anchor in the new document and the call
      // returns false).
      testWidgets('a jump to Setup re-resolves through the lowercase '
          'fallback when blocks are inserted above its anchor during the '
          'first hop frame', (WidgetTester tester) async {
        final (MarkdownController controller, ScrollController scroll) =
            await mount(tester, options, source: _farLowercase);
        final String anchorId = controller.document.blocks[81].blockId;

        final Future<bool> jump = controller.scrollToAnchor(
          'Setup',
          duration: Duration.zero,
        );
        await tester.pumpWidget(
          view(
            '${_spacers(60, 'Inserted')}$_farLowercase',
            options,
            controller,
            scroll,
          ),
        );
        await tester.pumpAndSettle();

        expect(await jump, isTrue);
        expect(
          controller.document.blocks.indexWhere(
            (MarkdownBlockNode b) => b.blockId == anchorId,
          ),
          141,
        );
        expect(scroll.offset, _landsOn(tester, 'Far target'));
      });
    });
  }

  group('under MarkdownOptions(resolveHtml: true)', () {
    // Mutations: key the fallback on `resolveHtml` alone (`SETUP` lands);
    // lowercase author ids under this option set (`Setup` and `setup` land
    // on the same anchor).
    testWidgets('the lookup is exact and case-sensitive', (
      WidgetTester tester,
    ) async {
      final (MarkdownController controller, ScrollController scroll) =
          await mount(tester, const MarkdownOptions(resolveHtml: true));
      expect(await jump(tester, controller, scroll, 'SETUP'), isFalse);
      expect(scroll.offset, 0.0);
      expect(findAnchorBlockPath(controller, 'SETUP'), isNull);
      expect(await jump(tester, controller, scroll, 'Setup'), isTrue);
      expect(scroll.offset, _landsOn(tester, 'First target'));
      expect(await jump(tester, controller, scroll, 'setup'), isTrue);
      expect(scroll.offset, _landsOn(tester, 'Second target'));
    });
  });
}
