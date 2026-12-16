import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/drawn_inline.dart';
import 'package:markdown_engine/src/raw_inline_directive.dart';
import 'package:test/test.dart';

typedef _LinearCase = ({
  String Function(int n) input,
  String Function(int n) expected,
});

typedef _DetailsSummary = ({
  List<MarkdownInlineNode> inlines,
  String? label,
  String semanticLabel,
});

/// Walks [nodes] with [DrawnInline] in document order, returning the combined
/// drawn text, the non-empty emitted chunks, and whether the root frame drew
/// content.
({String text, List<String> chunks, bool drewContent}) _walkDrawn(
  List<MarkdownInlineNode> nodes, {
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
}) {
  final DrawnInline walker = DrawnInline(
    resolveHtml: resolveHtml,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  final List<String> chunks = <String>[];

  void emit(String piece) {
    if (piece.isNotEmpty) {
      chunks.add(piece);
    }
  }

  bool walkRange(
    List<MarkdownInlineNode> list,
    int start,
    int end, {
    required int? parentIndex,
    bool ownContext = false,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    walker.enterList(
      list,
      start,
      end,
      parentIndex: parentIndex,
      ownContext: ownContext,
      inlineHtmlDepth: inlineHtmlDepth,
      kbdDepth: kbdDepth,
    );
    for (int i = start; i < end; i++) {
      final MarkdownInlineNode node = list[i];
      switch (node) {
        case TextNode():
          emit(walker.text(list, i));
        case SoftBreakNode():
          emit(walker.softBreak(list, i));
        case HardBreakNode():
        case InlineBreakNode():
          if (walker.forcedBreak(list, i)) {
            emit('\n');
          }
        case CodeSpanNode():
          walker.atom(nonEmpty: node.literal.isNotEmpty);
          emit(node.literal);
        case ImageNode():
          walker.mediaAtom(node.align);
          emit(node.alt);
        case PictureInlineNode():
          walker.mediaAtom(node.align);
          emit(node.alt);
        case MathInlineNode():
          walker.atom();
          emit(node.latex);
        case FootnoteRefNode():
          walker.atom();
          emit('[${node.index}]');
        case KbdInlineNode():
          final List<MarkdownInlineNode> children = rawKbdChildren(node);
          walkRange(
            children,
            0,
            children.length,
            ownContext: kbdDepth < maxVisualKbdDepth,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth + 1,
            parentIndex: i,
          );
        case EmphasisNode():
          final List<MarkdownInlineNode> children = rawEmphasisChildren(node);
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case StrongNode():
          final List<MarkdownInlineNode> children = rawStrongChildren(node);
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case StrikethroughNode():
          final List<MarkdownInlineNode> children = rawStrikethroughChildren(
            node,
          );
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case HighlightNode():
          final List<MarkdownInlineNode> children = rawHighlightChildren(node);
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case LinkNode():
          final List<MarkdownInlineNode> children = rawLinkChildren(node);
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case SubscriptNode():
          final List<MarkdownInlineNode> children = rawSubscriptChildren(node);
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case SuperscriptNode():
          final List<MarkdownInlineNode> children = rawSuperscriptChildren(
            node,
          );
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case AbbrInlineNode():
          final List<MarkdownInlineNode> children = rawAbbrChildren(node);
          walkRange(
            children,
            0,
            children.length,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
            parentIndex: i,
          );
        case AnchorInlineNode():
          final List<MarkdownInlineNode> children = rawAnchorChildren(node);
          if (children.isNotEmpty) {
            walkRange(
              children,
              0,
              children.length,
              inlineHtmlDepth: inlineHtmlDepth,
              kbdDepth: kbdDepth,
              parentIndex: i,
            );
          }
        case RawHtmlInlineNode():
          final RawInlineDirective directive = walker.readRawTag(node.html);
          switch (directive.kind) {
            case RawInlineDirectiveKind.openQuote:
              walker.pushRawTag(directive);
              emit(quoteOpenMark);
            case RawInlineDirectiveKind.closeQuote:
              if (walker.popRawTag(directive.kind) != null) {
                emit(quoteCloseMark);
              }
            case RawInlineDirectiveKind.openUnderline:
            case RawInlineDirectiveKind.openStrikethrough:
            case RawInlineDirectiveKind.openStrong:
            case RawInlineDirectiveKind.openEmphasis:
            case RawInlineDirectiveKind.openCite:
            case RawInlineDirectiveKind.openDfn:
            case RawInlineDirectiveKind.openSmall:
            case RawInlineDirectiveKind.openCode:
            case RawInlineDirectiveKind.openSamp:
            case RawInlineDirectiveKind.openVar:
            case RawInlineDirectiveKind.openHighlight:
              walker.pushRawTag(directive);
            case RawInlineDirectiveKind.closeUnderline:
            case RawInlineDirectiveKind.closeStrikethrough:
            case RawInlineDirectiveKind.closeStrong:
            case RawInlineDirectiveKind.closeEmphasis:
            case RawInlineDirectiveKind.closeCite:
            case RawInlineDirectiveKind.closeDfn:
            case RawInlineDirectiveKind.closeSmall:
            case RawInlineDirectiveKind.closeCode:
            case RawInlineDirectiveKind.closeSamp:
            case RawInlineDirectiveKind.closeVar:
            case RawInlineDirectiveKind.closeHighlight:
              walker.popRawTag(directive.kind);
            case RawInlineDirectiveKind.openSubscript:
            case RawInlineDirectiveKind.openSuperscript:
            case RawInlineDirectiveKind.openAbbr:
              final int? closeIndex = walker.widgetPairCloseAt(i);
              if (closeIndex != null) {
                if (i + 1 < closeIndex) {
                  walkRange(
                    list,
                    i + 1,
                    closeIndex,
                    inlineHtmlDepth: inlineHtmlDepth + 1,
                    kbdDepth: kbdDepth,
                    parentIndex: closeIndex,
                  );
                }
                i = closeIndex;
              }
            case RawInlineDirectiveKind.closeSubscript:
            case RawInlineDirectiveKind.closeSuperscript:
            case RawInlineDirectiveKind.closeAbbr:
            case RawInlineDirectiveKind.anchor:
            case RawInlineDirectiveKind.none:
              break;
          }
      }
    }
    for (final RawOpenTag closed in walker.closeOpenRawTags()) {
      if (closed.kind == RawInlineDirectiveKind.openQuote) {
        emit(quoteCloseMark);
      }
    }
    return walker.exitList();
  }

  final bool drew = walkRange(nodes, 0, nodes.length, parentIndex: null);
  return (text: chunks.join(), chunks: chunks, drewContent: drew);
}

List<MarkdownInlineNode> _parseParagraphInlines(
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownDocument doc = const MarkdownEngine().parse(
    source,
    options: options,
  );
  expect(doc.blocks, hasLength(1));
  expect(doc.blocks.single, isA<ParagraphNode>());
  return rawParagraphInlines(doc.blocks.single as ParagraphNode);
}

void main() {
  group('collapsible inline whitespace', () {
    test('collapses only space, tab, LF and CR; keeps FF and NBSP as text', () {
      // Mutation: delegate to isHtmlAsciiWhitespace (which includes 0x0C) so
      // form feed collapses and fails this assertion.
      expect(isCollapsibleInlineWhitespace(0x20), isTrue);
      expect(isCollapsibleInlineWhitespace(0x09), isTrue);
      expect(isCollapsibleInlineWhitespace(0x0A), isTrue);
      expect(isCollapsibleInlineWhitespace(0x0D), isTrue);

      expect(isCollapsibleInlineWhitespace(0x0C), isFalse);
      expect(isCollapsibleInlineWhitespace(0x0B), isFalse);
      expect(isCollapsibleInlineWhitespace(0x00), isFalse);
      expect(isCollapsibleInlineWhitespace(0xA0), isFalse);
      expect(isCollapsibleInlineWhitespace(0x2003), isFalse);
      expect(isCollapsibleInlineWhitespace(0x3000), isFalse);
    });
  });

  group('step table totality and classify', () {
    test(
      'every InlineStepClass value maps through all four total column switches',
      () {
        // Mutation: adding a value to InlineStepClass without adding a branch
        // to whitespaceEffectOf, lineDrawingOf, lineBreakingOf, or atomKindOf
        // is a compile error in those exhaustive switches (no default clause).
        final Map<InlineStepClass, InlineWhitespaceEffect>
        expectedWs = <InlineStepClass, InlineWhitespaceEffect>{
          InlineStepClass.text: InlineWhitespaceEffect.collapse,
          InlineStepClass.preserveRegion: InlineWhitespaceEffect.preserveRegion,
          InlineStepClass.preserveAtom: InlineWhitespaceEffect.preserveAtom,
          InlineStepClass.ownContextAtom: InlineWhitespaceEffect.ownContextAtom,
          InlineStepClass.sharedContainer: InlineWhitespaceEffect.shared,
          InlineStepClass.quoteContainer: InlineWhitespaceEffect.quote,
          InlineStepClass.forcedBreak: InlineWhitespaceEffect.forcedBreak,
          InlineStepClass.softBreak: InlineWhitespaceEffect.softBreak,
          InlineStepClass.transparent: InlineWhitespaceEffect.none,
          InlineStepClass.outOfFlow: InlineWhitespaceEffect.none,
        };
        final Map<InlineStepClass, InlineLineDrawing>
        expectedLine = <InlineStepClass, InlineLineDrawing>{
          InlineStepClass.text: InlineLineDrawing.whenDrawsCharacter,
          InlineStepClass.preserveRegion: InlineLineDrawing.whenDrawsCharacter,
          InlineStepClass.preserveAtom: InlineLineDrawing.always,
          InlineStepClass.ownContextAtom: InlineLineDrawing.always,
          InlineStepClass.sharedContainer: InlineLineDrawing.whenContentDraws,
          InlineStepClass.quoteContainer: InlineLineDrawing.always,
          InlineStepClass.forcedBreak: InlineLineDrawing.always,
          InlineStepClass.softBreak: InlineLineDrawing.asSoftBreak,
          InlineStepClass.transparent: InlineLineDrawing.never,
          InlineStepClass.outOfFlow: InlineLineDrawing.never,
        };
        final Map<InlineStepClass, InlineLineBreaking> expectedBreak =
            <InlineStepClass, InlineLineBreaking>{
              InlineStepClass.text: InlineLineBreaking.inRun,
              InlineStepClass.preserveRegion: InlineLineBreaking.inRun,
              InlineStepClass.preserveAtom: InlineLineBreaking.inRun,
              InlineStepClass.ownContextAtom: InlineLineBreaking.atomic,
              InlineStepClass.sharedContainer: InlineLineBreaking.inRun,
              InlineStepClass.quoteContainer: InlineLineBreaking.inRun,
              InlineStepClass.forcedBreak: InlineLineBreaking.inRun,
              InlineStepClass.softBreak: InlineLineBreaking.inRun,
              InlineStepClass.transparent: InlineLineBreaking.inRun,
              InlineStepClass.outOfFlow: InlineLineBreaking.outOfFlow,
            };
        final Map<InlineStepClass, AtomKind> expectedAtom =
            <InlineStepClass, AtomKind>{
              InlineStepClass.text: AtomKind.none,
              InlineStepClass.preserveRegion: AtomKind.none,
              InlineStepClass.preserveAtom: AtomKind.none,
              InlineStepClass.ownContextAtom: AtomKind.none,
              InlineStepClass.sharedContainer: AtomKind.none,
              InlineStepClass.quoteContainer: AtomKind.none,
              InlineStepClass.forcedBreak: AtomKind.none,
              InlineStepClass.softBreak: AtomKind.none,
              InlineStepClass.transparent: AtomKind.none,
              InlineStepClass.outOfFlow: AtomKind.floatedImage,
            };

        expect(expectedWs.length, InlineStepClass.values.length);
        expect(expectedLine.length, InlineStepClass.values.length);
        expect(expectedBreak.length, InlineStepClass.values.length);
        expect(expectedAtom.length, InlineStepClass.values.length);
        for (final InlineStepClass step in InlineStepClass.values) {
          expect(whitespaceEffectOf(step), expectedWs[step]);
          expect(lineDrawingOf(step), expectedLine[step]);
          expect(lineBreakingOf(step), expectedBreak[step]);
          expect(atomKindOf(step), expectedAtom[step]);
        }

        // Mutations:
        // (a) classify FootnoteRefNode as sharedContainer -> fails
        //     whitespaceEffectOf and lineDrawingOf;
        // (b) return atomic for FootnoteRefNode in lineBreakingOf -> fails
        //     inRun check;
        // (c) return a non-none AtomKind for FootnoteRefNode in atomKindOf ->
        //     fails AtomKind.none check;
        // (d) return atomic or AtomKind.kbd for KbdInlineNode at
        //     depth >= maxVisualKbdDepth -> fails inRun and AtomKind.none checks.
        const FootnoteRefNode ref = FootnoteRefNode(label: '1', index: 1);
        final InlineStepClass refStep = classify(ref);
        expect(refStep, InlineStepClass.ownContextAtom);
        expect(
          whitespaceEffectOf(refStep),
          InlineWhitespaceEffect.ownContextAtom,
        );
        expect(lineDrawingOf(refStep), InlineLineDrawing.always);
        expect(lineBreakingOf(refStep, ref), InlineLineBreaking.inRun);
        expect(atomKindOf(refStep, ref), AtomKind.none);

        const MathInlineNode math = MathInlineNode('x');
        expect(lineBreakingOf(classify(math), math), InlineLineBreaking.atomic);
        expect(atomKindOf(classify(math), math), AtomKind.inlineMath);

        const ImageNode img = ImageNode(destination: 'i.png', alt: '');
        expect(lineBreakingOf(classify(img), img), InlineLineBreaking.atomic);
        expect(atomKindOf(classify(img), img), AtomKind.image);

        const ImageNode floatedImg = ImageNode(
          destination: 'i.png',
          alt: '',
          align: 'left',
        );
        expect(
          atomKindOf(classify(floatedImg, resolveHtml: false), floatedImg),
          AtomKind.image,
        );
        expect(
          atomKindOf(classify(floatedImg, resolveHtml: true), floatedImg),
          AtomKind.floatedImage,
        );

        const PictureInlineNode pic = PictureInlineNode(
          lightSource: 'l.png',
          darkSource: 'd.png',
          alt: '',
        );
        expect(lineBreakingOf(classify(pic), pic), InlineLineBreaking.atomic);
        expect(atomKindOf(classify(pic), pic), AtomKind.picture);

        const PictureInlineNode floatedPic = PictureInlineNode(
          lightSource: 'l.png',
          darkSource: 'd.png',
          alt: '',
          align: 'right',
        );
        expect(
          atomKindOf(classify(floatedPic, resolveHtml: false), floatedPic),
          AtomKind.picture,
        );
        expect(
          atomKindOf(classify(floatedPic, resolveHtml: true), floatedPic),
          AtomKind.floatedImage,
        );

        const KbdInlineNode kbd = KbdInlineNode();
        expect(
          lineBreakingOf(classify(kbd, kbdDepth: 0), kbd),
          InlineLineBreaking.atomic,
        );
        expect(atomKindOf(classify(kbd, kbdDepth: 0), kbd), AtomKind.kbd);
        expect(
          lineBreakingOf(classify(kbd, kbdDepth: maxVisualKbdDepth - 1), kbd),
          InlineLineBreaking.atomic,
        );
        expect(
          atomKindOf(classify(kbd, kbdDepth: maxVisualKbdDepth - 1), kbd),
          AtomKind.kbd,
        );
        expect(
          lineBreakingOf(classify(kbd, kbdDepth: maxVisualKbdDepth), kbd),
          InlineLineBreaking.inRun,
        );
        expect(
          atomKindOf(classify(kbd, kbdDepth: maxVisualKbdDepth), kbd),
          AtomKind.none,
        );
      },
    );

    test('classifies all 20 MarkdownInlineNode subtypes and raw tags', () {
      // Mutation: classifying CodeSpanNode('') as preserveAtom turns the empty
      // code span check red; ignoring kbdDepth or resolveHtml turns the
      // respective depth or <tt> checks red.
      expect(classify(const TextNode('a')), InlineStepClass.text);
      expect(
        classify(const TextNode('a'), inPreserve: true),
        InlineStepClass.preserveRegion,
      );

      expect(classify(const SoftBreakNode()), InlineStepClass.softBreak);
      expect(
        classify(const SoftBreakNode(), softBreakAsHardBreak: true),
        InlineStepClass.forcedBreak,
      );
      expect(classify(const HardBreakNode()), InlineStepClass.forcedBreak);
      expect(classify(const InlineBreakNode()), InlineStepClass.forcedBreak);

      expect(classify(const CodeSpanNode('')), InlineStepClass.transparent);
      expect(classify(const CodeSpanNode('x')), InlineStepClass.preserveAtom);
      expect(classify(const CodeSpanNode(' ')), InlineStepClass.preserveAtom);

      expect(
        classify(const ImageNode(destination: 'i.png', alt: '')),
        InlineStepClass.ownContextAtom,
      );
      expect(
        classify(
          const PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: '',
          ),
        ),
        InlineStepClass.ownContextAtom,
      );
      expect(
        classify(const MathInlineNode('x')),
        InlineStepClass.ownContextAtom,
      );
      expect(
        classify(const FootnoteRefNode(label: '1', index: 1)),
        InlineStepClass.ownContextAtom,
      );

      expect(
        classify(const KbdInlineNode(), kbdDepth: 0),
        InlineStepClass.ownContextAtom,
      );
      expect(
        classify(const KbdInlineNode(), kbdDepth: 1),
        InlineStepClass.ownContextAtom,
      );
      expect(
        classify(const KbdInlineNode(), kbdDepth: maxVisualKbdDepth),
        InlineStepClass.sharedContainer,
      );

      expect(classify(const EmphasisNode()), InlineStepClass.sharedContainer);
      expect(classify(const StrongNode()), InlineStepClass.sharedContainer);
      expect(
        classify(const StrikethroughNode()),
        InlineStepClass.sharedContainer,
      );
      expect(classify(const HighlightNode()), InlineStepClass.sharedContainer);
      expect(
        classify(const LinkNode(destination: 'https://example.com')),
        InlineStepClass.sharedContainer,
      );
      expect(
        classify(
          const LinkNode(destination: 'https://example.com', isAutolink: true),
        ),
        InlineStepClass.sharedContainer,
      );

      expect(
        classify(const SubscriptNode(), inlineHtmlDepth: 0),
        InlineStepClass.sharedContainer,
      );
      expect(
        classify(
          const SubscriptNode(),
          inlineHtmlDepth: maxInlineHtmlWidgetDepth,
        ),
        InlineStepClass.sharedContainer,
      );
      expect(
        classify(const SuperscriptNode(), inlineHtmlDepth: 0),
        InlineStepClass.sharedContainer,
      );
      expect(
        classify(
          const SuperscriptNode(),
          inlineHtmlDepth: maxInlineHtmlWidgetDepth,
        ),
        InlineStepClass.sharedContainer,
      );
      expect(
        classify(const AbbrInlineNode(title: 'T'), inlineHtmlDepth: 0),
        InlineStepClass.sharedContainer,
      );
      expect(
        classify(
          const AbbrInlineNode(title: 'T'),
          inlineHtmlDepth: maxInlineHtmlWidgetDepth,
        ),
        InlineStepClass.sharedContainer,
      );

      expect(
        classify(const AnchorInlineNode('a')),
        InlineStepClass.transparent,
      );
      expect(
        classify(
          const AnchorInlineNode(
            'a',
            children: <MarkdownInlineNode>[TextNode('x')],
          ),
        ),
        InlineStepClass.sharedContainer,
      );

      expect(
        classify(const RawHtmlInlineNode('<code>')),
        InlineStepClass.preserveRegion,
      );
      expect(
        classify(const RawHtmlInlineNode('</code>')),
        InlineStepClass.preserveRegion,
      );
      expect(
        classify(const RawHtmlInlineNode('</code>'), isMatchedClose: false),
        InlineStepClass.transparent,
      );
      expect(
        classify(const RawHtmlInlineNode('<tt>'), resolveHtml: false),
        InlineStepClass.transparent,
      );
      expect(
        classify(const RawHtmlInlineNode('<tt>'), resolveHtml: true),
        InlineStepClass.preserveRegion,
      );
      expect(
        classify(const RawHtmlInlineNode('</tt>'), resolveHtml: true),
        InlineStepClass.preserveRegion,
      );
      expect(
        classify(
          const RawHtmlInlineNode('</tt>'),
          resolveHtml: true,
          isMatchedClose: false,
        ),
        InlineStepClass.transparent,
      );

      expect(
        classify(const RawHtmlInlineNode('<q>')),
        InlineStepClass.quoteContainer,
      );
      expect(
        classify(const RawHtmlInlineNode('</q>')),
        InlineStepClass.quoteContainer,
      );
      expect(
        classify(const RawHtmlInlineNode('</q>'), isMatchedClose: false),
        InlineStepClass.transparent,
      );

      for (final String tag in const <String>[
        'u',
        'ins',
        'del',
        's',
        'strike',
        'strong',
        'b',
        'em',
        'i',
        'cite',
        'dfn',
        'small',
        'samp',
        'var',
        'mark',
      ]) {
        expect(
          classify(RawHtmlInlineNode('<$tag>')),
          InlineStepClass.sharedContainer,
          reason: '<$tag>',
        );
        expect(
          classify(RawHtmlInlineNode('</$tag>')),
          InlineStepClass.sharedContainer,
          reason: '</$tag>',
        );
        expect(
          classify(RawHtmlInlineNode('</$tag>'), isMatchedClose: false),
          InlineStepClass.transparent,
          reason: 'unmatched </$tag>',
        );
      }

      for (final String tag in const <String>[
        '<sub>',
        '<sup>',
        '<abbr title="T">',
        '<abbr>',
      ]) {
        expect(
          classify(RawHtmlInlineNode(tag), inlineHtmlDepth: 0),
          InlineStepClass.sharedContainer,
          reason: '$tag below bound',
        );
        expect(
          classify(
            RawHtmlInlineNode(tag),
            inlineHtmlDepth: maxInlineHtmlWidgetDepth,
          ),
          InlineStepClass.transparent,
          reason: '$tag at bound',
        );
      }
      for (final String tag in const <String>['</sub>', '</sup>', '</abbr>']) {
        expect(
          classify(RawHtmlInlineNode(tag), inlineHtmlDepth: 0),
          InlineStepClass.sharedContainer,
        );
        expect(
          classify(
            RawHtmlInlineNode(tag),
            inlineHtmlDepth: 0,
            isMatchedClose: false,
          ),
          InlineStepClass.transparent,
        );
        expect(
          classify(
            RawHtmlInlineNode(tag),
            inlineHtmlDepth: maxInlineHtmlWidgetDepth,
          ),
          InlineStepClass.transparent,
        );
      }

      for (final String raw in const <String>[
        '<a id="x">',
        '<a name="y">',
        '<!-- comment -->',
        '<?pi target?>',
        '<!DOCTYPE html>',
        '<![CDATA[text]]>',
        '<span>',
        '</span>',
        '<bdi>',
        '<bdo dir="rtl">',
        '<kbd>',
        '<unknown>',
      ]) {
        expect(
          classify(RawHtmlInlineNode(raw)),
          InlineStepClass.transparent,
          reason: raw,
        );
      }
    });
  });

  group('linear disjoint lookahead', () {
    int measureSteps(String input, {required String expectedText}) {
      final List<MarkdownInlineNode> inlines = _parseParagraphInlines(input);
      debugDrawnInlineSteps = 0;
      final ({String text, List<String> chunks, bool drewContent}) result =
          _walkDrawn(inlines);
      expect(result.text, expectedText);
      return debugDrawnInlineSteps;
    }

    test('walks adversarial inline runs in linear time', () {
      // Mutation: restarting _nextDrawn from i + 1 on every call without
      // keeping the trimmed-tail lookahead result, or running lookahead on
      // every text node unconditionally, grows quadratically on the comment
      // and whitespace-only <sub> runs.
      final Map<String, _LinearCase> cases = <String, _LinearCase>{
        'comments between words': (
          input: (int n) => 'a ${'<!---->' * n}b',
          expected: (int n) => 'a b',
        ),
        'repeated word and break': (
          input: (int n) => 'a <br>' * n,
          expected: (int n) => List<String>.filled(n, 'a').join('\n'),
        ),
        'repeated whitespace-only sub': (
          input: (int n) => '<sub> </sub>' * n,
          expected: (int n) => '',
        ),
        'word then whitespace-only subs then break': (
          input: (int n) => 'a ${'<sub> </sub>' * n}<br>b',
          expected: (int n) => 'a\nb',
        ),
        'repeated emphasis and space': (
          input: (int n) => '*a* ' * n,
          expected: (int n) => List<String>.filled(n, 'a').join(' '),
        ),
      };

      for (final MapEntry<String, _LinearCase> entry in cases.entries) {
        final int steps64 = measureSteps(
          entry.value.input(64),
          expectedText: entry.value.expected(64),
        );
        final int steps512 = measureSteps(
          entry.value.input(512),
          expectedText: entry.value.expected(512),
        );
        expect(steps64, greaterThan(0), reason: entry.key);
        expect(
          steps512,
          lessThanOrEqualTo(12 * steps64),
          reason: '${entry.key}: steps(512)=$steps512, steps(64)=$steps64',
        );
        expect(
          steps512,
          lessThanOrEqualTo(20 * 512),
          reason: '${entry.key}: steps(512)=$steps512',
        );
      }
    });
  });

  group('DrawnInline direct walker', () {
    test('returns clean prose TextNode.text with zero allocation', () {
      const String prose = 'Hello world';
      const List<MarkdownInlineNode> nodes = <MarkdownInlineNode>[
        TextNode(prose),
      ];
      final DrawnInline walker = DrawnInline()
        ..enterList(nodes, 0, 1, parentIndex: null);
      final String out = walker.text(nodes, 0);
      expect(identical(out, prose), isTrue);
      expect(walker.exitList(), isTrue);

      // Trailing single space followed by drawn text is also returned
      // identically with zero allocation.
      const String leading = 'Hello ';
      const List<MarkdownInlineNode> twoNodes = <MarkdownInlineNode>[
        TextNode(leading),
        TextNode('world'),
      ];
      final DrawnInline walker2 = DrawnInline()
        ..enterList(twoNodes, 0, 2, parentIndex: null);
      expect(identical(walker2.text(twoNodes, 0), leading), isTrue);
      expect(identical(walker2.text(twoNodes, 1), 'world'), isTrue);
      expect(walker2.exitList(), isTrue);
    });

    test('collapses space, tab, LF, CR and preserves FF and NBSP', () {
      // Mutation: using isHtmlAsciiWhitespace collapses \f (0x0C) and fails.
      const List<MarkdownInlineNode> nodes = <MarkdownInlineNode>[
        TextNode(' \t\n\ra  \t\n\rb\fc\u00A0\u00A0d \t\r\n'),
      ];
      final ({String text, List<String> chunks, bool drewContent}) result =
          _walkDrawn(nodes);
      expect(result.text, 'a b\fc\u00A0\u00A0d');
      expect(result.drewContent, isTrue);

      // Form feed and NBSP survive at line start and before a forced break.
      const List<MarkdownInlineNode> edgeNodes = <MarkdownInlineNode>[
        TextNode(' \f '),
        InlineBreakNode(),
        TextNode(' \u00A0 '),
      ];
      expect(_walkDrawn(edgeNodes).text, '\f\n\u00A0');
    });

    test(
      'phase-two drops spaces before breaks and context end across tags',
      () {
        const List<MarkdownInlineNode> beforeBreak = <MarkdownInlineNode>[
          TextNode('a'),
          RawHtmlInlineNode('<mark>'),
          TextNode(' '),
          RawHtmlInlineNode('</mark>'),
          InlineBreakNode(),
          TextNode('b'),
        ];
        final ({String text, List<String> chunks, bool drewContent}) r1 =
            _walkDrawn(beforeBreak);
        expect(r1.text, 'a\nb');
        expect(r1.chunks, <String>['a', '\n', 'b']);

        const List<MarkdownInlineNode> atEnd = <MarkdownInlineNode>[
          TextNode('a'),
          RawHtmlInlineNode('<mark>'),
          TextNode(' '),
          RawHtmlInlineNode('</mark>'),
        ];
        final ({String text, List<String> chunks, bool drewContent}) r2 =
            _walkDrawn(atEnd);
        expect(r2.text, 'a');
        expect(r2.chunks, <String>['a']);
      },
    );

    test('inherits inPreserve into EmphasisNode and KbdInlineNode', () {
      // Mutation: resetting inPreserve on own-context entry collapses spaces
      // inside <code><kbd> a  b </kbd></code> and fails.
      const List<MarkdownInlineNode> emInCode = <MarkdownInlineNode>[
        RawHtmlInlineNode('<code>'),
        EmphasisNode(children: <MarkdownInlineNode>[TextNode('a  b')]),
        RawHtmlInlineNode('</code>'),
      ];
      expect(_walkDrawn(emInCode).text, 'a  b');

      const List<MarkdownInlineNode> kbdInCode = <MarkdownInlineNode>[
        TextNode('x '),
        RawHtmlInlineNode('<code>'),
        KbdInlineNode(children: <MarkdownInlineNode>[TextNode(' a  b ')]),
        RawHtmlInlineNode('</code>'),
      ];
      expect(_walkDrawn(kbdInCode).text, 'x  a  b ');

      // <tt> inherits preserve only when resolveHtml is true.
      const List<MarkdownInlineNode> emInTt = <MarkdownInlineNode>[
        RawHtmlInlineNode('<tt>'),
        EmphasisNode(children: <MarkdownInlineNode>[TextNode('a  b')]),
        RawHtmlInlineNode('</tt>'),
      ];
      expect(_walkDrawn(emInTt, resolveHtml: false).text, 'a b');
      expect(_walkDrawn(emInTt, resolveHtml: true).text, 'a  b');
    });

    test('trims own-context <kbd> below bound and shares at bound', () {
      const List<MarkdownInlineNode> singleKbd = <MarkdownInlineNode>[
        KbdInlineNode(children: <MarkdownInlineNode>[TextNode(' K ')]),
      ];
      expect(_walkDrawn(singleKbd).text, 'K');

      const List<MarkdownInlineNode> depthTwo = <MarkdownInlineNode>[
        KbdInlineNode(
          children: <MarkdownInlineNode>[
            TextNode('a'),
            KbdInlineNode(children: <MarkdownInlineNode>[TextNode(' b')]),
          ],
        ),
      ];
      expect(_walkDrawn(depthTwo).text, 'ab');

      const List<MarkdownInlineNode> depthThree = <MarkdownInlineNode>[
        KbdInlineNode(
          children: <MarkdownInlineNode>[
            KbdInlineNode(
              children: <MarkdownInlineNode>[
                TextNode('a'),
                KbdInlineNode(children: <MarkdownInlineNode>[TextNode(' b')]),
              ],
            ),
          ],
        ),
      ];
      expect(_walkDrawn(depthThree).text, 'a b');
    });

    test(
      'threads shared-container spaces across siblings and climbs to breaks',
      () {
        // Mutation: failing to climb out of shared containers in _nextDrawn
        // keeps the trailing space inside <sub>1 </sub><br>b and fails.
        const List<MarkdownInlineNode> subBeforeText = <MarkdownInlineNode>[
          TextNode('a '),
          RawHtmlInlineNode('<sub>'),
          TextNode('1 '),
          RawHtmlInlineNode('</sub>'),
          TextNode(' b'),
        ];
        final ({String text, List<String> chunks, bool drewContent}) r1 =
            _walkDrawn(subBeforeText);
        expect(r1.text, 'a 1 b');
        expect(r1.chunks, <String>['a ', '1 ', 'b']);

        const List<MarkdownInlineNode> subBeforeBreak = <MarkdownInlineNode>[
          TextNode('a '),
          RawHtmlInlineNode('<sub>'),
          TextNode('1 '),
          RawHtmlInlineNode('</sub>'),
          InlineBreakNode(),
          TextNode('b'),
        ];
        final ({String text, List<String> chunks, bool drewContent}) r2 =
            _walkDrawn(subBeforeBreak);
        expect(r2.text, 'a 1\nb');
        expect(r2.chunks, <String>['a ', '1', '\n', 'b']);

        // Same-list sub-range with parentIndex: null advances parent cursor to
        // end (the raw closing tag), so lookahead climbs past </sub> to <br>.
        final DrawnInline rawPairWalker = DrawnInline()
          ..enterList(
            subBeforeBreak,
            0,
            subBeforeBreak.length,
            parentIndex: null,
          );
        expect(rawPairWalker.text(subBeforeBreak, 0), 'a ');
        expect(rawPairWalker.widgetPairCloseAt(1), 3);
        rawPairWalker.enterList(
          subBeforeBreak,
          2,
          3,
          inlineHtmlDepth: 1,
          parentIndex: null,
        );
        expect(rawPairWalker.text(subBeforeBreak, 2), '1');
        expect(rawPairWalker.exitList(), isTrue);
        expect(rawPairWalker.forcedBreak(subBeforeBreak, 4), isTrue);
        expect(rawPairWalker.text(subBeforeBreak, 5), 'b');
        expect(rawPairWalker.exitList(), isTrue);

        // Same behavior for SubscriptNode container with explicit parentIndex.
        const List<MarkdownInlineNode> subNodeBeforeBreak =
            <MarkdownInlineNode>[
              TextNode('a '),
              SubscriptNode(children: <MarkdownInlineNode>[TextNode('1 ')]),
              InlineBreakNode(),
              TextNode('b'),
            ];
        expect(_walkDrawn(subNodeBeforeBreak).chunks, <String>[
          'a ',
          '1',
          '\n',
          'b',
        ]);
      },
    );

    test(
      'enterList uses deterministic parentIndex across skipped siblings',
      () {
        // Mutation: setting parent._cursor = 0 (or leaving it stale) in
        // enterList causes lookahead inside the child container to re-scan an
        // earlier sibling instead of climbing past the entered container.
        const TextNode xSpace = TextNode('x ');
        const List<MarkdownInlineNode> autolinkThenSub = <MarkdownInlineNode>[
          LinkNode(
            destination: 'https://a.b',
            isAutolink: true,
            children: <MarkdownInlineNode>[xSpace],
          ),
          SubscriptNode(children: <MarkdownInlineNode>[xSpace]),
          InlineBreakNode(),
          TextNode('y'),
        ];
        final DrawnInline w1 = DrawnInline()
          ..enterList(
            autolinkThenSub,
            0,
            autolinkThenSub.length,
            parentIndex: null,
          );
        final List<String> chunks1 = <String>[];
        // Autolink handled outside enterList.
        chunks1.add(xSpace.text);
        w1.atom();
        final List<MarkdownInlineNode> subChildren = rawSubscriptChildren(
          autolinkThenSub[1] as SubscriptNode,
        );
        w1.enterList(
          subChildren,
          0,
          subChildren.length,
          inlineHtmlDepth: 1,
          parentIndex: 1,
        );
        chunks1.add(w1.text(subChildren, 0));
        expect(w1.exitList(), isTrue);
        expect(w1.forcedBreak(autolinkThenSub, 2), isTrue);
        chunks1.add('\n');
        chunks1.add(w1.text(autolinkThenSub, 3));
        expect(w1.exitList(), isTrue);
        expect(chunks1, <String>['x ', 'x', '\n', 'y']);

        // Second shape: shared prefix TextNode inside autolink and emphasis.
        const TextNode x = TextNode('x');
        const List<MarkdownInlineNode> autolinkThenEm = <MarkdownInlineNode>[
          LinkNode(
            destination: 'https://a.b',
            isAutolink: true,
            children: <MarkdownInlineNode>[x, TextNode('y')],
          ),
          EmphasisNode(children: <MarkdownInlineNode>[x, TextNode(' ')]),
          InlineBreakNode(),
          TextNode('z'),
        ];
        final DrawnInline w2 = DrawnInline()
          ..enterList(
            autolinkThenEm,
            0,
            autolinkThenEm.length,
            parentIndex: null,
          );
        final List<String> chunks2 = <String>[];
        chunks2.add('xy');
        w2.atom();
        final List<MarkdownInlineNode> emChildren = rawEmphasisChildren(
          autolinkThenEm[1] as EmphasisNode,
        );
        w2.enterList(emChildren, 0, emChildren.length, parentIndex: 1);
        chunks2.add(w2.text(emChildren, 0));
        expect(w2.text(emChildren, 1), '');
        expect(w2.exitList(), isTrue);
        expect(w2.forcedBreak(autolinkThenEm, 2), isTrue);
        chunks2.add('\n');
        chunks2.add(w2.text(autolinkThenEm, 3));
        expect(w2.exitList(), isTrue);
        expect(chunks2, <String>['xy', 'x', '\n', 'z']);

        // Third shape: skipped empty anchor, atom image, then SubscriptNode at
        // index 2.
        const List<MarkdownInlineNode> anchorImageEmptySub =
            <MarkdownInlineNode>[
              AnchorInlineNode('a'),
              ImageNode(destination: 'i.png', alt: 'i'),
              SubscriptNode(),
            ];
        final DrawnInline w3 = DrawnInline()
          ..enterList(
            anchorImageEmptySub,
            0,
            anchorImageEmptySub.length,
            parentIndex: null,
          );
        w3.atom();
        final List<MarkdownInlineNode> emptySubChildren = rawSubscriptChildren(
          anchorImageEmptySub[2] as SubscriptNode,
        );
        w3.enterList(
          emptySubChildren,
          0,
          emptySubChildren.length,
          inlineHtmlDepth: 1,
          parentIndex: 2,
        );
        expect(w3.exitList(), isFalse);
        expect(w3.exitList(), isTrue);

        // Trailing space in index-2 SubscriptNode after ImageNode drops at end
        // instead of seeing ImageNode at index 1.
        const List<MarkdownInlineNode> anchorImageSpaceSub =
            <MarkdownInlineNode>[
              AnchorInlineNode('a'),
              ImageNode(destination: 'i.png', alt: 'i'),
              SubscriptNode(children: <MarkdownInlineNode>[TextNode(' ')]),
            ];
        final DrawnInline w4 = DrawnInline()
          ..enterList(
            anchorImageSpaceSub,
            0,
            anchorImageSpaceSub.length,
            parentIndex: null,
          );
        w4.atom();
        final List<MarkdownInlineNode> spaceSubChildren = rawSubscriptChildren(
          anchorImageSpaceSub[2] as SubscriptNode,
        );
        w4.enterList(
          spaceSubChildren,
          0,
          spaceSubChildren.length,
          inlineHtmlDepth: 1,
          parentIndex: 2,
        );
        expect(w4.text(spaceSubChildren, 0), '');
        expect(w4.exitList(), isFalse);
        expect(w4.exitList(), isTrue);

        // Passing null parentIndex for a distinct child list fails the assert.
        final DrawnInline wAssert = DrawnInline()
          ..enterList(
            anchorImageSpaceSub,
            0,
            anchorImageSpaceSub.length,
            parentIndex: null,
          );
        expect(
          () => wAssert.enterList(
            spaceSubChildren,
            0,
            spaceSubChildren.length,
            parentIndex: null,
          ),
          throwsA(isA<AssertionError>()),
        );
      },
    );

    test('handles quotes, empty code, soft breaks, and dangling breaks', () {
      // Unclosed <q> draws its closing mark at list end, keeping the space
      // before it; an unmatched </q> is transparent.
      const List<MarkdownInlineNode> unclosedQuote = <MarkdownInlineNode>[
        TextNode('a '),
        RawHtmlInlineNode('<q>'),
        TextNode('b '),
      ];
      expect(_walkDrawn(unclosedQuote).text, 'a “b ”');

      const List<MarkdownInlineNode> unmatchedCloseQuote = <MarkdownInlineNode>[
        TextNode('a '),
        RawHtmlInlineNode('</q>'),
        TextNode(' b'),
      ];
      expect(_walkDrawn(unmatchedCloseQuote).text, 'a b');

      // Empty code spans and empty <code></code> collapse surrounding spaces.
      const List<MarkdownInlineNode> emptyCodeSpan = <MarkdownInlineNode>[
        TextNode('a '),
        CodeSpanNode(''),
        TextNode(' b'),
      ];
      expect(_walkDrawn(emptyCodeSpan).text, 'a b');

      const List<MarkdownInlineNode> spaceCodeSpan = <MarkdownInlineNode>[
        TextNode('a '),
        CodeSpanNode(' '),
        TextNode(' b'),
      ];
      expect(_walkDrawn(spaceCodeSpan).text, 'a   b');

      const List<MarkdownInlineNode> emptyRawCode = <MarkdownInlineNode>[
        TextNode('a '),
        RawHtmlInlineNode('<code>'),
        RawHtmlInlineNode('</code>'),
        TextNode(' b'),
      ];
      expect(_walkDrawn(emptyRawCode).text, 'a b');

      // Soft breaks inside and outside preserve, with and without
      // softBreakAsHardBreak.
      const List<MarkdownInlineNode> softNodes = <MarkdownInlineNode>[
        TextNode('a'),
        SoftBreakNode(),
        TextNode('b'),
        SoftBreakNode(),
      ];
      expect(_walkDrawn(softNodes).text, 'a b');
      expect(_walkDrawn(softNodes, softBreakAsHardBreak: true).text, 'a\nb');

      const List<MarkdownInlineNode> softInCode = <MarkdownInlineNode>[
        RawHtmlInlineNode('<code>'),
        TextNode('a'),
        SoftBreakNode(),
        RawHtmlInlineNode('</code>'),
      ];
      expect(_walkDrawn(softInCode).text, 'a ');
      expect(_walkDrawn(softInCode, softBreakAsHardBreak: true).text, 'a');

      // Dangling forced breaks draw no trailing line feed.
      expect(
        _walkDrawn(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
        ]).text,
        'x',
      );
      expect(
        _walkDrawn(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          InlineBreakNode(),
        ]).text,
        'x\n',
      );
      expect(
        _walkDrawn(const <MarkdownInlineNode>[InlineBreakNode()]).text,
        '',
      );
    });

    test('table columns drive lookahead, blockEndOf, text, and softBreak', () {
      // Mutation: lineDrawingOf(InlineStepClass.forcedBreak) -> never
      // reddens inlinesDrawLine([InlineBreakNode()]), blockEndOf(x<br>), and
      // phase-two trim before <br>.
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[InlineBreakNode()]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        _walkDrawn(const <MarkdownInlineNode>[
          TextNode('a '),
          InlineBreakNode(),
          TextNode('b'),
        ]).chunks,
        <String>['a', '\n', 'b'],
      );

      // Mutation: lineDrawingOf(InlineStepClass.ownContextAtom) -> never
      // reddens inlinesDrawLine([ImageNode(...)]).
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          ImageNode(destination: 'i.png', alt: ''),
        ]),
        isTrue,
      );

      // Mutation: whitespaceEffectOf(InlineStepClass.preserveRegion) ->
      // collapse reddens text inside raw <code>.
      expect(
        _walkDrawn(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          TextNode('a  b'),
          RawHtmlInlineNode('</code>'),
        ]).text,
        'a  b',
      );

      // Mutation: whitespaceEffectOf(InlineStepClass.forcedBreak) -> none
      // reddens softBreak under softBreakAsHardBreak.
      expect(
        _walkDrawn(const <MarkdownInlineNode>[
          TextNode('a'),
          SoftBreakNode(),
          TextNode('b'),
        ], softBreakAsHardBreak: true).chunks,
        <String>['a', '\n', 'b'],
      );
    });

    test(
      'softBreak line-start and after-space guards suppress redundant spaces',
      () {
        // Mutation: deleting `if (_atLineStart || _afterCollapsibleSpace)
        // return '';` in DrawnInline.softBreak emits ' b' and 'a  b'.
        const List<MarkdownInlineNode> atStart = <MarkdownInlineNode>[
          SoftBreakNode(),
          TextNode('b'),
        ];
        final DrawnInline w1 = DrawnInline()
          ..enterList(atStart, 0, atStart.length, parentIndex: null);
        expect(w1.softBreak(atStart, 0), '');
        expect(w1.text(atStart, 1), 'b');
        expect(w1.exitList(), isTrue);

        const List<MarkdownInlineNode> afterSpace = <MarkdownInlineNode>[
          TextNode('a '),
          SoftBreakNode(),
          TextNode('b'),
        ];
        final DrawnInline w2 = DrawnInline()
          ..enterList(afterSpace, 0, afterSpace.length, parentIndex: null);
        expect(w2.text(afterSpace, 0), 'a ');
        expect(w2.softBreak(afterSpace, 1), '');
        expect(w2.text(afterSpace, 2), 'b');
        expect(w2.exitList(), isTrue);
      },
    );

    test(
      'exitList reports empty frames false and propagates drewContent to parent',
      () {
        // Mutation: forcing exitList() to return true or removing
        // child-to-parent drewContent propagation turns these red.
        const List<MarkdownInlineNode> spaceSub = <MarkdownInlineNode>[
          SubscriptNode(children: <MarkdownInlineNode>[TextNode(' ')]),
        ];
        final DrawnInline w1 = DrawnInline()
          ..enterList(spaceSub, 0, spaceSub.length, parentIndex: null);
        final List<MarkdownInlineNode> spaceChildren = rawSubscriptChildren(
          spaceSub[0] as SubscriptNode,
        );
        w1.enterList(spaceChildren, 0, 1, inlineHtmlDepth: 1, parentIndex: 0);
        expect(w1.text(spaceChildren, 0), '');
        expect(w1.exitList(), isFalse);
        expect(w1.drewContent, isFalse);
        expect(w1.exitList(), isFalse);

        const List<MarkdownInlineNode> drawnSub = <MarkdownInlineNode>[
          SubscriptNode(children: <MarkdownInlineNode>[TextNode('a')]),
        ];
        final DrawnInline w2 = DrawnInline()
          ..enterList(drawnSub, 0, drawnSub.length, parentIndex: null);
        final List<MarkdownInlineNode> drawnChildren = rawSubscriptChildren(
          drawnSub[0] as SubscriptNode,
        );
        w2.enterList(drawnChildren, 0, 1, inlineHtmlDepth: 1, parentIndex: 0);
        expect(w2.text(drawnChildren, 0), 'a');
        expect(w2.exitList(), isTrue);
        expect(w2.drewContent, isTrue);
        expect(w2.exitList(), isTrue);

        // Own-context frame marks parent drawn even when its inner text draws
        // nothing.
        const List<MarkdownInlineNode> ownCtxSpace = <MarkdownInlineNode>[
          KbdInlineNode(children: <MarkdownInlineNode>[TextNode(' ')]),
        ];
        final DrawnInline w3 = DrawnInline()
          ..enterList(ownCtxSpace, 0, ownCtxSpace.length, parentIndex: null);
        final List<MarkdownInlineNode> kbdChildren = rawKbdChildren(
          ownCtxSpace[0] as KbdInlineNode,
        );
        w3.enterList(
          kbdChildren,
          0,
          1,
          ownContext: true,
          kbdDepth: 1,
          parentIndex: 0,
        );
        expect(w3.text(kbdChildren, 0), '');
        expect(w3.exitList(), isFalse);
        expect(w3.drewContent, isTrue);
        expect(w3.exitList(), isTrue);

        // Collapsed multi-space dropped before a break leaves child frame
        // undrawn.
        const List<MarkdownInlineNode> multiSpaceBeforeBreak =
            <MarkdownInlineNode>[
              TextNode('a'),
              SubscriptNode(children: <MarkdownInlineNode>[TextNode('  ')]),
              InlineBreakNode(),
              TextNode('b'),
            ];
        final DrawnInline w4 = DrawnInline()
          ..enterList(
            multiSpaceBeforeBreak,
            0,
            multiSpaceBeforeBreak.length,
            parentIndex: null,
          );
        expect(w4.text(multiSpaceBeforeBreak, 0), 'a');
        final List<MarkdownInlineNode> multiSpaceChildren =
            rawSubscriptChildren(multiSpaceBeforeBreak[1] as SubscriptNode);
        w4.enterList(
          multiSpaceChildren,
          0,
          1,
          inlineHtmlDepth: 1,
          parentIndex: 1,
        );
        expect(w4.text(multiSpaceChildren, 0), '');
        expect(w4.exitList(), isFalse);
        expect(w4.forcedBreak(multiSpaceBeforeBreak, 2), isTrue);
        expect(w4.text(multiSpaceBeforeBreak, 3), 'b');
        expect(w4.exitList(), isTrue);
      },
    );

    test(
      'inPreserve, drewContent, and hasOpenRawTags reflect live frame state',
      () {
        // Mutation: forcing any of inPreserve, drewContent, or hasOpenRawTags
        // to false turns these assertions red.
        final DrawnInline walker = DrawnInline();
        expect(walker.inPreserve, isFalse);
        expect(walker.drewContent, isFalse);
        expect(walker.hasOpenRawTags, isFalse);

        const List<MarkdownInlineNode> nodes = <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          TextNode('a'),
          RawHtmlInlineNode('</code>'),
          RawHtmlInlineNode('<b>'),
          RawHtmlInlineNode('</b>'),
        ];
        walker.enterList(nodes, 0, nodes.length, parentIndex: null);
        expect(walker.inPreserve, isFalse);
        expect(walker.drewContent, isFalse);
        expect(walker.hasOpenRawTags, isFalse);

        walker.pushRawTag(walker.readRawTag('<code>'));
        expect(walker.inPreserve, isTrue);
        expect(walker.hasOpenRawTags, isTrue);
        expect(walker.drewContent, isFalse);

        expect(walker.text(nodes, 1), 'a');
        expect(walker.drewContent, isTrue);

        walker.popRawTag(RawInlineDirectiveKind.closeCode);
        expect(walker.inPreserve, isFalse);
        expect(walker.hasOpenRawTags, isFalse);

        walker.pushRawTag(walker.readRawTag('<b>'));
        expect(walker.hasOpenRawTags, isTrue);
        expect(walker.inPreserve, isFalse);

        walker.popRawTag(RawInlineDirectiveKind.closeStrong);
        expect(walker.hasOpenRawTags, isFalse);
        expect(walker.exitList(), isTrue);
      },
    );

    test('matched </q> updates walker, lookahead, and blockEndOf', () {
      // Mutation: removing the matched </q> handling in popRawTag or the
      // shared traversal breaks <q>a</q><br>, <q>a </q><br>b, <q>a </q> b,
      // and blockEndOf.
      const List<MarkdownInlineNode> quoteThenDanglingBreak =
          <MarkdownInlineNode>[
            RawHtmlInlineNode('<q>'),
            TextNode('a'),
            RawHtmlInlineNode('</q>'),
            InlineBreakNode(),
          ];
      final ({String text, List<String> chunks, bool drewContent}) r1 =
          _walkDrawn(quoteThenDanglingBreak);
      expect(r1.text, '“a”');
      expect(r1.chunks, <String>['“', 'a', '”']);
      expect(blockEndOf(quoteThenDanglingBreak), isTrue);

      const List<MarkdownInlineNode> quoteSpaceBeforeBreak =
          <MarkdownInlineNode>[
            RawHtmlInlineNode('<q>'),
            TextNode('a '),
            RawHtmlInlineNode('</q>'),
            InlineBreakNode(),
            TextNode('b'),
          ];
      final ({String text, List<String> chunks, bool drewContent}) r2 =
          _walkDrawn(quoteSpaceBeforeBreak);
      expect(r2.text, '“a ”\nb');
      expect(r2.chunks, <String>['“', 'a ', '”', '\n', 'b']);

      const List<MarkdownInlineNode> quoteSpaceThenSpaceText =
          <MarkdownInlineNode>[
            RawHtmlInlineNode('<q>'),
            TextNode('a '),
            RawHtmlInlineNode('</q>'),
            TextNode(' b'),
          ];
      expect(_walkDrawn(quoteSpaceThenSpaceText).text, '“a ” b');

      // With <q> open, </q> draws its closing mark so a preceding break or
      // space is kept; an unmatched </q> draws no line.
      const List<MarkdownInlineNode> quoteAroundBreak = <MarkdownInlineNode>[
        RawHtmlInlineNode('<q>'),
        InlineBreakNode(),
        RawHtmlInlineNode('</q>'),
      ];
      expect(_walkDrawn(quoteAroundBreak).text, '“\n”');
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[RawHtmlInlineNode('</q>')]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<q>'),
          RawHtmlInlineNode('</q>'),
        ]),
        isTrue,
      );
    });

    test(
      'softBreak lookahead trims before hard-converted soft break and draws in preserve',
      () {
        // Mutation: returning drawn instead of forcedBreak for SoftBreakNode
        // under softBreakAsHardBreak keeps the trailing space in 'a ';
        // removing the preserve branch drops inlinesDrawLine/blockEndOf.
        const List<MarkdownInlineNode> spaceThenSoft = <MarkdownInlineNode>[
          TextNode('a '),
          SoftBreakNode(),
          TextNode('b'),
        ];
        expect(
          _walkDrawn(spaceThenSoft, softBreakAsHardBreak: true).chunks,
          <String>['a', '\n', 'b'],
        );

        const List<MarkdownInlineNode> softOnlyInCode = <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          SoftBreakNode(),
          RawHtmlInlineNode('</code>'),
        ];
        expect(inlinesDrawLine(softOnlyInCode), isTrue);
        expect(blockEndOf(softOnlyInCode), isFalse);

        const List<MarkdownInlineNode> breakThenCodeSoft = <MarkdownInlineNode>[
          TextNode('a'),
          InlineBreakNode(),
          RawHtmlInlineNode('<code>'),
          SoftBreakNode(),
          RawHtmlInlineNode('</code>'),
        ];
        expect(blockEndOf(breakThenCodeSoft), isFalse);
      },
    );

    test(
      'enforces maxInlineHtmlWidgetDepth and shares widgetPairCloses in sub-ranges',
      () {
        // Mutation: ignoring maxInlineHtmlWidgetDepth in widgetPairCloseAt
        // pairs raw <sub> at the bound; ignoring shared widgetPairCloses drops
        // inner pair lookup on same-list sub-ranges.
        const List<MarkdownInlineNode> rawSub = <MarkdownInlineNode>[
          RawHtmlInlineNode('<sub>'),
          TextNode('x'),
          RawHtmlInlineNode('</sub>'),
        ];
        final DrawnInline atBound = DrawnInline()
          ..enterList(
            rawSub,
            0,
            rawSub.length,
            inlineHtmlDepth: maxInlineHtmlWidgetDepth,
            parentIndex: null,
          );
        expect(atBound.widgetPairCloseAt(0), isNull);
        expect(atBound.exitList(), isFalse);

        final DrawnInline belowBound = DrawnInline()
          ..enterList(
            rawSub,
            0,
            rawSub.length,
            inlineHtmlDepth: maxInlineHtmlWidgetDepth - 1,
            parentIndex: null,
          );
        expect(belowBound.widgetPairCloseAt(0), 2);
        expect(belowBound.exitList(), isFalse);

        // Nested SubscriptNodes deeper than maxInlineHtmlWidgetDepth still draw
        // their text and propagate line/break queries.
        MarkdownInlineNode deepText = const TextNode('deep');
        MarkdownInlineNode deepBreak = const InlineBreakNode();
        for (int i = 0; i < maxInlineHtmlWidgetDepth + 2; i++) {
          deepText = SubscriptNode(children: <MarkdownInlineNode>[deepText]);
          deepBreak = SubscriptNode(children: <MarkdownInlineNode>[deepBreak]);
        }
        expect(_walkDrawn(<MarkdownInlineNode>[deepText]).text, 'deep');
        expect(inlinesDrawLine(<MarkdownInlineNode>[deepText]), isTrue);
        expect(blockEndOf(<MarkdownInlineNode>[deepBreak]), isTrue);

        // Shared widgetPairCloses finds a nested pair inside a same-list
        // sub-range and rejects a crossed close outside the sub-range end.
        const List<MarkdownInlineNode> nestedRaw = <MarkdownInlineNode>[
          RawHtmlInlineNode('<sub>'),
          RawHtmlInlineNode('<sup>'),
          TextNode('x'),
          RawHtmlInlineNode('</sup>'),
          RawHtmlInlineNode('</sub>'),
        ];
        final DrawnInline nestedWalker = DrawnInline()
          ..enterList(nestedRaw, 0, nestedRaw.length, parentIndex: null);
        expect(nestedWalker.widgetPairCloseAt(0), 4);
        nestedWalker.enterList(
          nestedRaw,
          1,
          4,
          inlineHtmlDepth: 1,
          parentIndex: null,
        );
        expect(nestedWalker.widgetPairCloseAt(1), 3);
        expect(nestedWalker.exitList(), isFalse);
        expect(nestedWalker.exitList(), isFalse);

        const List<MarkdownInlineNode> crossedRaw = <MarkdownInlineNode>[
          RawHtmlInlineNode('<sub>'),
          RawHtmlInlineNode('<sup>'),
          TextNode('x'),
          RawHtmlInlineNode('</sub>'),
          RawHtmlInlineNode('</sup>'),
        ];
        final DrawnInline crossedWalker = DrawnInline()
          ..enterList(crossedRaw, 0, crossedRaw.length, parentIndex: null);
        expect(crossedWalker.widgetPairCloseAt(0), 3);
        crossedWalker.enterList(
          crossedRaw,
          1,
          3,
          inlineHtmlDepth: 1,
          parentIndex: null,
        );
        expect(crossedWalker.widgetPairCloseAt(1), isNull);
        expect(crossedWalker.exitList(), isFalse);
        expect(crossedWalker.exitList(), isFalse);
      },
    );

    test(
      'empty preserved and unpreserved TextNode leaves drewContent unchanged',
      () {
        // Mutation: removing `if (len == 0) return raw;` in DrawnInline.text
        // marks drewContent true for empty TextNode('') inside raw <code>.
        const List<MarkdownInlineNode> plainEmpty = <MarkdownInlineNode>[
          TextNode(''),
        ];
        final DrawnInline w1 = DrawnInline()
          ..enterList(plainEmpty, 0, 1, parentIndex: null);
        expect(w1.text(plainEmpty, 0), '');
        expect(w1.drewContent, isFalse);
        expect(w1.exitList(), isFalse);

        const List<MarkdownInlineNode> preservedEmpty = <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          TextNode(''),
          RawHtmlInlineNode('</code>'),
        ];
        final DrawnInline w2 = DrawnInline()
          ..enterList(
            preservedEmpty,
            0,
            preservedEmpty.length,
            parentIndex: null,
          );
        w2.pushRawTag(w2.readRawTag('<code>'));
        expect(w2.text(preservedEmpty, 1), '');
        expect(w2.drewContent, isFalse);
        w2.popRawTag(RawInlineDirectiveKind.closeCode);
        expect(w2.exitList(), isFalse);
        expect(inlinesDrawLine(preservedEmpty), isFalse);
      },
    );

    test(
      'suppressed dangling forcedBreak leaves drewContent false while inlinesDrawLine is true',
      () {
        const List<MarkdownInlineNode> loneBreak = <MarkdownInlineNode>[
          InlineBreakNode(),
        ];
        final DrawnInline walker = DrawnInline()
          ..enterList(loneBreak, 0, 1, parentIndex: null);
        expect(walker.forcedBreak(loneBreak, 0), isFalse);
        expect(walker.drewContent, isFalse);
        expect(walker.exitList(), isFalse);
        expect(inlinesDrawLine(loneBreak), isTrue);
      },
    );

    test('documents and pins intended differences from GitHub file view', () {
      // Difference 1: SoftBreakNode inside raw <code> or <tt> draws ' '
      // unless softBreakAsHardBreak turns it into '\n'.
      // Mutation: returning '\n' from the preserve branch of softBreak turns
      // the chunks check below red.
      const List<MarkdownInlineNode> softInCode = <MarkdownInlineNode>[
        RawHtmlInlineNode('<code>'),
        TextNode('a'),
        SoftBreakNode(),
        TextNode('b'),
        RawHtmlInlineNode('</code>'),
      ];
      final ({String text, List<String> chunks, bool drewContent}) softRes =
          _walkDrawn(softInCode);
      expect(softRes.chunks, <String>['a', ' ', 'b']);
      expect(softRes.text, 'a b');
      expect(
        _walkDrawn(softInCode, softBreakAsHardBreak: true).chunks,
        <String>['a', '\n', 'b'],
      );

      const List<MarkdownInlineNode> softInTt = <MarkdownInlineNode>[
        RawHtmlInlineNode('<tt>'),
        TextNode('a'),
        SoftBreakNode(),
        TextNode('b'),
        RawHtmlInlineNode('</tt>'),
      ];
      expect(_walkDrawn(softInTt, resolveHtml: true).chunks, <String>[
        'a',
        ' ',
        'b',
      ]);

      // Difference 2: <br> inside raw <code> or <tt> draws '\n'.
      const List<MarkdownInlineNode> brInCode = <MarkdownInlineNode>[
        RawHtmlInlineNode('<code>'),
        TextNode('a'),
        InlineBreakNode(),
        TextNode('b'),
        RawHtmlInlineNode('</code>'),
      ];
      final ({String text, List<String> chunks, bool drewContent}) brRes =
          _walkDrawn(brInCode);
      expect(brRes.chunks, <String>['a', '\n', 'b']);
      expect(brRes.text, 'a\nb');

      const List<MarkdownInlineNode> brInTt = <MarkdownInlineNode>[
        RawHtmlInlineNode('<tt>'),
        TextNode('a'),
        InlineBreakNode(),
        TextNode('b'),
        RawHtmlInlineNode('</tt>'),
      ];
      expect(_walkDrawn(brInTt, resolveHtml: true).chunks, <String>[
        'a',
        '\n',
        'b',
      ]);

      // Difference 3: explicit empty <summary></summary> storing 'Details'
      // draws label 'Details' under resolveHtml: true.
      final DetailsBlockNode explicitEmptySummary =
          createFrozenDetailsBlockNode(
            blockId: 'd-explicit-empty',
            summary: 'Details',
            summaryInlines: const <MarkdownInlineNode>[],
            initiallyOpen: true,
            children: const <MarkdownBlockNode>[],
            hasSummaryElement: true,
            summaryDirection: HtmlDirection.none,
            span: SourceSpan.zero,
          );
      final _DetailsSummary summaryResult = detailsSummaryOf(
        explicitEmptySummary,
        resolveHtml: true,
      );
      expect(summaryResult.inlines, isEmpty);
      expect(summaryResult.label, 'Details');
      expect(summaryResult.semanticLabel, 'Details');
    });
  });

  group('derived queries and detailsSummaryOf', () {
    test('inlinesDrawLine stops at the first line-drawing step', () {
      // Mutation: returning false on forcedBreak turns [InlineBreakNode()] red.
      expect(inlinesDrawLine(const <MarkdownInlineNode>[]), isFalse);
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[InlineBreakNode()]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[HardBreakNode()]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[TextNode('   ')]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[TextNode('\t\n\r ')]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[TextNode('\f')]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[TextNode('\u00A0')]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[AnchorInlineNode('x')]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<a id="x">'),
          RawHtmlInlineNode('</a>'),
        ]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[CodeSpanNode('')]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[CodeSpanNode(' ')]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          RawHtmlInlineNode('</code>'),
        ]),
        isFalse,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          TextNode(' '),
          RawHtmlInlineNode('</code>'),
        ]),
        isTrue,
      );

      const List<MarkdownInlineNode> ttSpace = <MarkdownInlineNode>[
        RawHtmlInlineNode('<tt>'),
        TextNode(' '),
        RawHtmlInlineNode('</tt>'),
      ];
      expect(inlinesDrawLine(ttSpace, resolveHtml: false), isFalse);
      expect(inlinesDrawLine(ttSpace, resolveHtml: true), isTrue);

      const List<MarkdownInlineNode> loneSoft = <MarkdownInlineNode>[
        SoftBreakNode(),
      ];
      expect(inlinesDrawLine(loneSoft, softBreakAsHardBreak: false), isFalse);
      expect(inlinesDrawLine(loneSoft, softBreakAsHardBreak: true), isTrue);

      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[KbdInlineNode()]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[RawHtmlInlineNode('<q>')]),
        isTrue,
      );

      // Atom branch: every ownContextAtom inline node draws a line alone.
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          ImageNode(destination: 'i.png', alt: ''),
        ]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          PictureInlineNode(lightSource: 'l.png', darkSource: 'd.png', alt: ''),
        ]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[MathInlineNode('x')]),
        isTrue,
      );
      expect(
        inlinesDrawLine(const <MarkdownInlineNode>[
          FootnoteRefNode(label: '1', index: 1),
        ]),
        isTrue,
      );
    });

    test(
      'firstStepDraws agrees with classify and implies inlinesDrawLine across all 20 subtypes and media align variants',
      () {
        const List<MarkdownInlineNode> allSubtypes = <MarkdownInlineNode>[
          TextNode('a'),
          TextNode(' a'),
          TextNode(''),
          SoftBreakNode(),
          HardBreakNode(),
          InlineBreakNode(),
          CodeSpanNode('x'),
          CodeSpanNode(''),
          ImageNode(destination: 'i.png', alt: ''),
          ImageNode(destination: 'i.png', alt: 'a', align: 'left'),
          ImageNode(destination: 'i.png', alt: 'a', align: 'center'),
          ImageNode(destination: 'i.png', alt: 'a', align: 'middle'),
          PictureInlineNode(lightSource: 'l.png', darkSource: 'd.png', alt: ''),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'a',
            align: 'RIGHT',
          ),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'a',
            align: 'center',
          ),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'a',
            align: 'middle',
          ),
          MathInlineNode('x'),
          FootnoteRefNode(label: '1', index: 1),
          KbdInlineNode(),
          EmphasisNode(children: <MarkdownInlineNode>[TextNode('a')]),
          StrongNode(children: <MarkdownInlineNode>[TextNode('a')]),
          StrikethroughNode(children: <MarkdownInlineNode>[TextNode('a')]),
          HighlightNode(children: <MarkdownInlineNode>[TextNode('a')]),
          SubscriptNode(children: <MarkdownInlineNode>[TextNode('a')]),
          SuperscriptNode(children: <MarkdownInlineNode>[TextNode('a')]),
          LinkNode(
            destination: 'https://example.com',
            children: <MarkdownInlineNode>[TextNode('a')],
          ),
          AbbrInlineNode(
            title: 'T',
            children: <MarkdownInlineNode>[TextNode('a')],
          ),
          AnchorInlineNode('a'),
          AnchorInlineNode('a', children: <MarkdownInlineNode>[TextNode('a')]),
          RawHtmlInlineNode('<code>'),
          RawHtmlInlineNode('<q>'),
          RawHtmlInlineNode('<!---->'),
        ];

        for (final MarkdownInlineNode node in allSubtypes) {
          final List<MarkdownInlineNode> list = <MarkdownInlineNode>[node];
          final bool gate = firstStepDraws(list);
          final InlineStepClass rawStep = classify(node, resolveHtml: false);
          final InlineStepClass htmlStep = classify(node, resolveHtml: true);
          final bool raw = lineDrawingOf(rawStep) == InlineLineDrawing.always;
          final bool html = lineDrawingOf(htmlStep) == InlineLineDrawing.always;
          final bool expectedGate = switch (node) {
            TextNode() =>
              node.text.isNotEmpty &&
                  !isCollapsibleInlineWhitespace(node.text.codeUnitAt(0)),
            RawHtmlInlineNode() => false,
            _ => raw && html,
          };
          expect(gate, expectedGate, reason: node.runtimeType.toString());
          if (gate) {
            expect(
              inlinesDrawLine(list, resolveHtml: false),
              isTrue,
              reason: '${node.runtimeType} (resolveHtml: false)',
            );
            expect(
              inlinesDrawLine(list, resolveHtml: true),
              isTrue,
              reason: '${node.runtimeType} (resolveHtml: true)',
            );
          }
        }
      },
    );

    test(
      'floated media classifies as outOfFlow only under resolveHtml while non-float align stays atomic',
      () {
        // Mutations:
        // (a) ignore resolveHtml in classify for align: 'left' -> resolveHtml:
        //     false checks fail;
        // (b) treat align: 'center' or padded ' left ' as outOfFlow ->
        //     non-float align checks fail;
        // (c) leave firstStepDraws returning true for floated media ->
        //     firstStepDraws([floated]) fails;
        // (d) set drewContent in mediaAtom when floated ->
        //     _walkDrawn(single, resolveHtml: true).drewContent fails.
        const List<MarkdownInlineNode> floatedMedia = <MarkdownInlineNode>[
          ImageNode(destination: 'i.png', alt: 'a', align: 'left'),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'a',
            align: 'RIGHT',
          ),
        ];

        for (final MarkdownInlineNode floated in floatedMedia) {
          final List<MarkdownInlineNode> single = <MarkdownInlineNode>[floated];
          final List<MarkdownInlineNode> afterBreak = <MarkdownInlineNode>[
            const TextNode('x'),
            const InlineBreakNode(),
            floated,
          ];
          final List<MarkdownInlineNode> spaced = <MarkdownInlineNode>[
            const TextNode('a '),
            floated,
            const TextNode(' b'),
          ];

          final InlineStepClass htmlStep = classify(floated, resolveHtml: true);
          expect(htmlStep, InlineStepClass.outOfFlow);
          expect(
            lineBreakingOf(htmlStep, floated),
            InlineLineBreaking.outOfFlow,
          );
          expect(whitespaceEffectOf(htmlStep), InlineWhitespaceEffect.none);
          expect(lineDrawingOf(htmlStep), InlineLineDrawing.never);
          expect(inlinesDrawLine(single, resolveHtml: true), isFalse);
          expect(blockEndOf(afterBreak, resolveHtml: true), isTrue);
          expect(firstStepDraws(single), isFalse);
          expect(_walkDrawn(single, resolveHtml: true).drewContent, isFalse);

          final InlineStepClass rawStep = classify(floated, resolveHtml: false);
          expect(rawStep, InlineStepClass.ownContextAtom);
          expect(lineBreakingOf(rawStep, floated), InlineLineBreaking.atomic);
          expect(inlinesDrawLine(single, resolveHtml: false), isTrue);
          expect(blockEndOf(afterBreak, resolveHtml: false), isFalse);
          expect(_walkDrawn(single, resolveHtml: false).drewContent, isTrue);

          final ({String text, List<String> chunks, bool drewContent}) r1 =
              _walkDrawn(spaced, resolveHtml: true);
          expect(r1.chunks, <String>['a ', 'a', 'b']);
          final ({String text, List<String> chunks, bool drewContent}) r2 =
              _walkDrawn(spaced, resolveHtml: false);
          expect(r2.chunks, <String>['a ', 'a', ' b']);
        }

        // Whitespace around align is part of the value (htmlImgAlignOf does not
        // trim), so ' left ' stays an ordinary atomic inline image.
        const List<MarkdownInlineNode> nonFloatAligned = <MarkdownInlineNode>[
          ImageNode(destination: 'i.png', alt: 'a', align: 'center'),
          ImageNode(destination: 'i.png', alt: 'a', align: 'middle'),
          ImageNode(destination: 'i.png', alt: 'a', align: ' left '),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'a',
            align: 'center',
          ),
          PictureInlineNode(
            lightSource: 'l.png',
            darkSource: 'd.png',
            alt: 'a',
            align: 'middle',
          ),
        ];

        for (final MarkdownInlineNode media in nonFloatAligned) {
          final List<MarkdownInlineNode> single = <MarkdownInlineNode>[media];
          for (final bool resolve in const <bool>[false, true]) {
            final InlineStepClass step = classify(media, resolveHtml: resolve);
            expect(step, InlineStepClass.ownContextAtom);
            expect(lineBreakingOf(step, media), InlineLineBreaking.atomic);
            expect(inlinesDrawLine(single, resolveHtml: resolve), isTrue);
            expect(
              _walkDrawn(single, resolveHtml: resolve).drewContent,
              isTrue,
            );
          }
          expect(firstStepDraws(single), isTrue);
        }
      },
    );

    test('firstStepDraws inspects only the first step and first code unit', () {
      expect(firstStepDraws(const <MarkdownInlineNode>[]), isFalse);
      expect(
        firstStepDraws(const <MarkdownInlineNode>[TextNode('Hello')]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[TextNode(' x')]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[TextNode('\tx')]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[TextNode('\fx')]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[TextNode('\u00A0x')]),
        isTrue,
      );
      expect(firstStepDraws(const <MarkdownInlineNode>[TextNode('')]), isFalse);

      expect(
        firstStepDraws(const <MarkdownInlineNode>[CodeSpanNode('x')]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[CodeSpanNode(' ')]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[CodeSpanNode('')]),
        isFalse,
      );

      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          ImageNode(destination: 'i.png', alt: ''),
        ]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          PictureInlineNode(lightSource: 'l.png', darkSource: 'd.png', alt: ''),
        ]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[MathInlineNode('x')]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          FootnoteRefNode(label: '1', index: 1),
        ]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[KbdInlineNode()]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[HardBreakNode()]),
        isTrue,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[InlineBreakNode()]),
        isTrue,
      );

      expect(
        firstStepDraws(const <MarkdownInlineNode>[SoftBreakNode()]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[RawHtmlInlineNode('<q>')]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          AnchorInlineNode('x', children: <MarkdownInlineNode>[TextNode('a')]),
        ]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          EmphasisNode(children: <MarkdownInlineNode>[TextNode('a')]),
        ]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          StrongNode(children: <MarkdownInlineNode>[TextNode('a')]),
        ]),
        isFalse,
      );
      expect(
        firstStepDraws(const <MarkdownInlineNode>[
          LinkNode(
            destination: 'https://example.com',
            children: <MarkdownInlineNode>[TextNode('a')],
          ),
        ]),
        isFalse,
      );
    });

    test('blockEndOf detects dangling forced breaks at block context end', () {
      expect(blockEndOf(const <MarkdownInlineNode>[]), isFalse);
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          TextNode('   '),
          RawHtmlInlineNode('<!---->'),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          TextNode('y'),
        ]),
        isFalse,
      );
      expect(blockEndOf(const <MarkdownInlineNode>[TextNode('x')]), isFalse);
      expect(blockEndOf(const <MarkdownInlineNode>[InlineBreakNode()]), isTrue);
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          EmphasisNode(children: <MarkdownInlineNode>[InlineBreakNode()]),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          KbdInlineNode(
            children: <MarkdownInlineNode>[TextNode('a'), InlineBreakNode()],
          ),
        ]),
        isFalse,
      );

      const List<MarkdownInlineNode> breakThenTtSpace = <MarkdownInlineNode>[
        TextNode('x'),
        InlineBreakNode(),
        RawHtmlInlineNode('<tt>'),
        TextNode(' '),
        RawHtmlInlineNode('</tt>'),
      ];
      expect(blockEndOf(breakThenTtSpace, resolveHtml: false), isTrue);
      expect(blockEndOf(breakThenTtSpace, resolveHtml: true), isFalse);

      const List<MarkdownInlineNode> textThenSoft = <MarkdownInlineNode>[
        TextNode('x'),
        SoftBreakNode(),
      ];
      expect(blockEndOf(textThenSoft, softBreakAsHardBreak: false), isFalse);
      expect(blockEndOf(textThenSoft, softBreakAsHardBreak: true), isTrue);

      // Unclosed <q> draws a closing mark after the break.
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<q>'),
          TextNode('a'),
          InlineBreakNode(),
        ]),
        isFalse,
      );

      // Dangling break after raw <sub>x</sub> pair, AnchorInlineNode with
      // children, KbdInlineNode, <q></q>, and <code></code>.
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<sub>'),
          TextNode('x'),
          RawHtmlInlineNode('</sub>'),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<sub>'),
          RawHtmlInlineNode('<q>'),
          TextNode('x'),
          RawHtmlInlineNode('</sub>'),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<sub>'),
          TextNode('x'),
          InlineBreakNode(),
          RawHtmlInlineNode('</sub>'),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          AnchorInlineNode('a', children: <MarkdownInlineNode>[TextNode('x')]),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          AnchorInlineNode(
            'a',
            children: <MarkdownInlineNode>[TextNode('x'), InlineBreakNode()],
          ),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          AnchorInlineNode('a', children: <MarkdownInlineNode>[TextNode('y')]),
        ]),
        isFalse,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          KbdInlineNode(children: <MarkdownInlineNode>[TextNode('x')]),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        _walkDrawn(const <MarkdownInlineNode>[
          KbdInlineNode(
            children: <MarkdownInlineNode>[
              KbdInlineNode(
                children: <MarkdownInlineNode>[
                  TextNode('a '),
                  KbdInlineNode(
                    children: <MarkdownInlineNode>[InlineBreakNode()],
                  ),
                  TextNode('b'),
                ],
              ),
            ],
          ),
        ]).chunks,
        <String>['a', '\n', 'b'],
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<q>'),
          RawHtmlInlineNode('</q>'),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          RawHtmlInlineNode('<q>'),
          RawHtmlInlineNode('</q>'),
        ]),
        isFalse,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          RawHtmlInlineNode('<code>'),
          RawHtmlInlineNode('</code>'),
          InlineBreakNode(),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          RawHtmlInlineNode('<code>'),
          RawHtmlInlineNode('</code>'),
        ]),
        isTrue,
      );
      expect(
        blockEndOf(const <MarkdownInlineNode>[
          TextNode('x'),
          InlineBreakNode(),
          RawHtmlInlineNode('<code>'),
          TextNode(''),
          RawHtmlInlineNode('</code>'),
        ]),
        isTrue,
      );
      for (final MarkdownInlineNode atom in const <MarkdownInlineNode>[
        ImageNode(destination: 'i.png', alt: ''),
        PictureInlineNode(lightSource: 'l.png', darkSource: 'd.png', alt: ''),
        MathInlineNode('x'),
        FootnoteRefNode(label: '1', index: 1),
      ]) {
        expect(
          blockEndOf(<MarkdownInlineNode>[
            const TextNode('x'),
            const InlineBreakNode(),
            atom,
          ]),
          isFalse,
          reason: atom.runtimeType.toString(),
        );
      }
    });

    test(
      'detailsSummaryOf resolves summary inlines, fallback label, and anchors',
      () {
        // Mutation: dropping inlines when fallback label is chosen loses the
        // prepended AnchorInlineNode and fails the anchor-preservation check.
        expect(detailsDefaultSummaryLabel, 'Details');

        final DetailsBlockNode noSummaryPlain = createFrozenDetailsBlockNode(
          blockId: 'd-0',
          summary: '',
          summaryInlines: const <MarkdownInlineNode>[],
          initiallyOpen: true,
          children: const <MarkdownBlockNode>[],
          hasSummaryElement: false,
          summaryDirection: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        final _DetailsSummary resolvedDefault = detailsSummaryOf(
          noSummaryPlain,
          resolveHtml: true,
        );
        expect(resolvedDefault.inlines, isEmpty);
        expect(resolvedDefault.label, detailsDefaultSummaryLabel);
        expect(resolvedDefault.semanticLabel, detailsDefaultSummaryLabel);

        final _DetailsSummary unresolvedDefault = detailsSummaryOf(
          noSummaryPlain,
          resolveHtml: false,
        );
        expect(unresolvedDefault.inlines, isEmpty);
        expect(unresolvedDefault.label, isNull);
        expect(unresolvedDefault.semanticLabel, '');

        const AnchorInlineNode anchor = AnchorInlineNode('d');
        final DetailsBlockNode noSummaryWithAnchor =
            createFrozenDetailsBlockNode(
              blockId: 'd-1',
              summary: '',
              summaryInlines: const <MarkdownInlineNode>[anchor],
              initiallyOpen: true,
              children: const <MarkdownBlockNode>[],
              hasSummaryElement: false,
              summaryDirection: HtmlDirection.none,
              span: SourceSpan.zero,
            );
        final _DetailsSummary withAnchor = detailsSummaryOf(
          noSummaryWithAnchor,
          resolveHtml: true,
        );
        expect(withAnchor.inlines, const <MarkdownInlineNode>[anchor]);
        expect(withAnchor.label, detailsDefaultSummaryLabel);
        expect(withAnchor.semanticLabel, detailsDefaultSummaryLabel);

        final DetailsBlockNode explicitSummary = createFrozenDetailsBlockNode(
          blockId: 'd-2',
          summary: 'Click',
          summaryInlines: const <MarkdownInlineNode>[TextNode('Click')],
          initiallyOpen: false,
          children: const <MarkdownBlockNode>[],
          hasSummaryElement: true,
          summaryDirection: HtmlDirection.none,
          span: SourceSpan.zero,
        );
        final _DetailsSummary explicitResult = detailsSummaryOf(
          explicitSummary,
          resolveHtml: true,
        );
        expect(explicitResult.inlines, const <MarkdownInlineNode>[
          TextNode('Click'),
        ]);
        expect(explicitResult.label, isNull);
        expect(explicitResult.semanticLabel, 'Click');

        const DetailsBlockNode explicitEmpty = DetailsBlockNode(
          blockId: 'd-3',
          summary: '',
        );
        final _DetailsSummary emptyResult = detailsSummaryOf(
          explicitEmpty,
          resolveHtml: true,
        );
        expect(emptyResult.inlines, isEmpty);
        expect(emptyResult.label, isNull);
        expect(emptyResult.semanticLabel, '');

        const DetailsBlockNode handBuiltSummary = DetailsBlockNode(
          blockId: 'd-4',
          summary: 'More',
        );
        final _DetailsSummary handBuiltResult = detailsSummaryOf(
          handBuiltSummary,
          resolveHtml: false,
        );
        expect(handBuiltResult.inlines, isEmpty);
        expect(handBuiltResult.label, 'More');
        expect(handBuiltResult.semanticLabel, 'More');
      },
    );
  });

  group('isMermaidFence and pre lang resolution', () {
    CodeBlockNode parseSingleCodeBlock(
      String source, {
      required MarkdownOptions options,
    }) {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: options,
      );
      expect(doc.blocks, hasLength(1), reason: source);
      final MarkdownBlockNode root = doc.blocks.single;
      if (root is CodeBlockNode) {
        return root;
      }
      expect(root, isA<HtmlBlockNode>(), reason: source);
      final List<MarkdownBlockNode> resolved =
          (root as HtmlBlockNode).resolvedBlocks;
      expect(resolved, hasLength(1), reason: source);
      expect(resolved.single, isA<CodeBlockNode>(), reason: source);
      return resolved.single as CodeBlockNode;
    }

    test(
      'matches lowercase fences and raw pre lang under GitHub presets and rejects uppercase or code lang',
      () {
        // Mutations:
        // (a) match fenced MERMAID case-insensitively under GitHub presets ->
        //     fails uppercase fence assertions;
        // (b) skip _extractPreLanguage under resolveHtml -> fails raw pre lang
        //     assertions;
        // (c) read lang from a child <code> element -> fails <code lang> check.
        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          for (final String source in const <String>[
            '```mermaid\ngraph TD; A-->B\n```\n',
            '```mermaid extra\ngraph TD; A-->B\n```\n',
            '~~~mermaid\ngraph TD; A-->B\n~~~\n',
            '<pre lang="mermaid">graph TD; A-->B</pre>\n',
            '<pre lang="mermaid"><code>graph TD; A-->B</code></pre>\n',
          ]) {
            final CodeBlockNode code = parseSingleCodeBlock(
              source,
              options: options,
            );
            expect(
              isMermaidFence(code, options: options),
              isTrue,
              reason: '$options: $source',
            );
          }

          for (final String source in const <String>[
            '```MERMAID\ngraph TD; A-->B\n```\n',
            '```Mermaid\ngraph TD; A-->B\n```\n',
            '<pre lang="MERMAID">graph TD; A-->B</pre>\n',
            '<pre><code lang="mermaid">graph TD; A-->B</code></pre>\n',
            '<pre><code class="language-mermaid">graph TD; A-->B</code></pre>\n',
          ]) {
            final CodeBlockNode code = parseSingleCodeBlock(
              source,
              options: options,
            );
            expect(
              isMermaidFence(code, options: options),
              isFalse,
              reason: '$options: $source',
            );
          }

          final CodeBlockNode codeLang = parseSingleCodeBlock(
            '<pre><code lang="mermaid">graph TD; A-->B</code></pre>\n',
            options: options,
          );
          expect(codeLang.language, isNull);
        }
      },
    );

    test(
      'keeps case-insensitive fenced Mermaid and exact lowercase raw pre under default options',
      () {
        const MarkdownOptions options = MarkdownOptions();

        for (final String source in const <String>[
          '```MERMAID\ngraph TD; A-->B\n```\n',
          '```Mermaid\ngraph TD; A-->B\n```\n',
          '<pre lang="mermaid">graph TD; A-->B</pre>\n',
          '<pre><code class="language-mermaid">graph TD; A-->B</code></pre>\n',
        ]) {
          final CodeBlockNode code = parseSingleCodeBlock(
            source,
            options: options,
          );
          expect(
            isMermaidFence(code, options: options),
            isTrue,
            reason: source,
          );
        }

        for (final String source in const <String>[
          '<pre lang="MERMAID">graph TD; A-->B</pre>\n',
          '<pre><code lang="mermaid">graph TD; A-->B</code></pre>\n',
        ]) {
          final CodeBlockNode code = parseSingleCodeBlock(
            source,
            options: options,
          );
          expect(
            isMermaidFence(code, options: options),
            isFalse,
            reason: source,
          );
        }

        final CodeBlockNode codeLang = parseSingleCodeBlock(
          '<pre><code lang="mermaid">graph TD; A-->B</code></pre>\n',
          options: options,
        );
        expect(codeLang.language, isNull);
      },
    );
  });
}
