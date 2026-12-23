import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/widgets.dart'
    show
        BoxFit,
        BuildContext,
        Canvas,
        Color,
        Rect,
        SingleChildRenderObjectWidget,
        SizedBox,
        TextDirection,
        Widget;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

void main() {
  test('the barrel exports the reader support types', () {
    // Mutation: drop MarkdownDocumentFacet, MarkdownReparsePlan,
    // MarkdownTextEdit or reconcileBlockIds from the barrel's show list.
    final MarkdownDocumentReader reader = MarkdownDocumentReader(
      resolveInBackground: const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.outline,
      },
    );
    addTearDown(reader.dispose);
    const MarkdownTextEdit edit = MarkdownTextEdit.lengths(
      startOffset: 0,
      deletedLength: 0,
      insertedLength: 1,
    );
    final MarkdownDocument previous = const MarkdownEngine().parse('a\n');
    final MarkdownDocument next = const MarkdownEngine().parse('b\n');
    expect(
      IncrementalMarkdownParser().plan(previous, 'ba\n', edit: edit),
      isA<MarkdownReparsePlan>(),
    );
    expect(reconcileBlockIds(previous, next).blocks, hasLength(1));
    expect(reader.resolveInBackground, hasLength(1));
  });

  test('the barrel exports the omission model', () {
    // Mutation: drop MarkdownOmission, MarkdownOmissionKind or
    // MarkdownOmissionText from the barrel's show list.
    String words(MarkdownOmission omission) => 'cut ${omission.count}';
    final MarkdownOmissionText text = words;
    const MarkdownOmission omission = MarkdownOmission(
      kind: MarkdownOmissionKind.htmlListItems,
      count: 2,
    );
    expect(text(omission), 'cut 2');
    expect(omission.notice, '\u2026 2 more items omitted');
    expect(MarkdownOmissionKind.values, hasLength(6));
    final MarkdownBlockNode block = const MarkdownEngine()
        .parse('a\n')
        .blocks
        .single;
    expect(block.omissions, isEmpty);
  });

  test('the barrel exports the omission builder type', () {
    // Mutation: drop MarkdownOmissionBuilder from the barrel's show list.
    Widget notice(BuildContext c, MarkdownOmission o) => const SizedBox();
    final MarkdownOmissionBuilder builder = notice;
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      omissionBuilder: builder,
    );
    expect(delegates.omissionBuilder, same(builder));
  });

  test('the barrel exports the list nesting rule', () {
    // Mutation: drop MarkdownListNesting from the barrel's show list.
    expect(
      const MarkdownOptions.github().listNesting,
      MarkdownListNesting.github,
    );
    expect(MarkdownListNesting.values, hasLength(2));
  });

  test('the barrel exports the emoji rule', () {
    // Mutation: drop MarkdownEmojiRule from the barrel's show list.
    expect(const MarkdownOptions.github().emojiRule, MarkdownEmojiRule.github);
    expect(const MarkdownOptions().emojiRule, MarkdownEmojiRule.any);
    expect(MarkdownEmojiRule.values, hasLength(2));
  });

  test('the barrel exports the link and image delegate types', () {
    // Mutation: drop MarkdownImageRefusal, MarkdownImageRequest,
    // MarkdownImageRequestBuilder or MarkdownLinkFilter from the show list.
    bool filter(String d) => true;
    Widget? builder(BuildContext c, MarkdownImageRequest r) => null;
    final MarkdownLinkFilter typedFilter = filter;
    final MarkdownImageRequestBuilder typedBuilder = builder;
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      linkFilter: typedFilter,
      imageRequestBuilder: typedBuilder,
    );
    expect(delegates.linkFilter, same(filter));
    expect(MarkdownImageRefusal.values, hasLength(3));
  });

  test('the barrel exports the image sizing helper', () {
    // Mutation: drop sizeMarkdownImage from the image_sizing.dart show list.
    const SizedBox child = SizedBox();
    expect(
      sizeMarkdownImage(const ImageNode(destination: 'a.png', alt: ''), child),
      isA<SingleChildRenderObjectWidget>().having(
        (SingleChildRenderObjectWidget box) => box.child,
        'child',
        same(child),
      ),
    );
  });

  test('the barrel exports markdownImageFit', () {
    // Mutation: omit markdownImageFit from the image_sizing.dart show list.
    final BoxFit Function(ImageNode node) fit = markdownImageFit;
    expect(fit(const ImageNode(destination: 'a.png', alt: '')), BoxFit.contain);
  });

  test('the barrel exports the text-on-fill rule', () {
    // Mutation: drop the find_highlight.dart export from the barrel.
    final Color Function({required Color fill, required Color surface}) rule =
        markdownTextOnFill;
    expect(
      rule(fill: const Color(0xFFFFFFFF), surface: const Color(0xFF000000)),
      const Color(0xFF000000),
    );
  });

  test('the barrel exports the block decorator builder types and nodes', () {
    // Mutation: drop DefinitionGroup, MarkdownAbbrBuilder or any other block
    // decorator type from a show list.
    Widget alert(BuildContext c, AlertNode n, Widget body) => body;
    Widget notes(BuildContext c, FootnoteSectionNode n, List<Widget> w) =>
        w.first;
    Widget items(BuildContext c, DefinitionListNode n, List<Widget> w) =>
        w.first;
    Widget front(BuildContext c, FrontmatterNode n) => const SizedBox();
    Widget abbr(BuildContext c, AbbrInlineNode n, Widget w) => w;
    final MarkdownAlertBuilder a = alert;
    final MarkdownFootnoteSectionBuilder f = notes;
    final MarkdownDefinitionListBuilder d = items;
    final MarkdownFrontmatterBuilder m = front;
    final MarkdownAbbrBuilder b = abbr;
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      alertBuilder: a,
      footnoteSectionBuilder: f,
      definitionListBuilder: d,
      frontmatterBuilder: m,
      abbrBuilder: b,
    );
    expect(delegates.abbrBuilder, same(abbr));
    final MarkdownDocument doc = const MarkdownEngine().parse(
      '*[X]: y\n\nX\n\nterm\n: def\n\nfn[^1]\n\n[^1]: note\n',
      options: MarkdownOptions.extended(),
    );
    final Object first = doc.blocks.first;
    expect(first is HtmlBlockNode, isFalse);
    expect(first is AlertNode, isFalse);
    expect(first is FrontmatterNode, isFalse);
    expect(
      doc.blocks.whereType<DefinitionListNode>().single.groups,
      isA<List<DefinitionGroup>>(),
    );
    expect(
      doc.blocks.whereType<FootnoteSectionNode>().single.definitions,
      isA<List<FootnoteDefinitionNode>>(),
    );
  });

  test('the barrel exports the block decoration types', () {
    // Mutation: drop MarkdownBlockDecorationDetails,
    // MarkdownBlockDecorationPainter or MarkdownBlockDecorations from the
    // barrel's show list.
    void paint(Canvas canvas, MarkdownBlockDecorationDetails details) {}
    final MarkdownBlockDecorationPainter painter = paint;
    final ValueNotifier<Set<String>> ids = ValueNotifier<Set<String>>(
      const <String>{},
    );
    addTearDown(ids.dispose);
    final MarkdownBlockDecorations hook = MarkdownBlockDecorations(
      blockIds: ids,
      painter: painter,
    );
    expect(hook, MarkdownBlockDecorations(blockIds: ids, painter: painter));
    const MarkdownBlockDecorationDetails details =
        MarkdownBlockDecorationDetails(
          blockId: 'b',
          rect: Rect.fromLTWH(10.0, 0.0, 50.0, 20.0),
          rowRect: Rect.fromLTWH(10.0, 0.0, 80.0, 20.0),
          depth: 0,
          textDirection: TextDirection.rtl,
        );
    expect(details.rowStart, 90.0);
  });
}
