import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        FootnoteBackrefPlacement,
        footnoteBackrefLeadingSpace,
        footnoteBackrefPlacement,
        isFootnoteInlineBlockList;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const String _backref1 =
    '<a href="#fnref-1" class="footnote-backref" '
    'data-footnote-backref data-footnote-backref-idx="1" '
    'aria-label="Back to reference 1">↩</a>';

FootnoteSectionNode _footnoteSection(MarkdownDocument doc) =>
    doc.blocks.whereType<FootnoteSectionNode>().single;

FootnoteDefinitionNode _footnoteDef(MarkdownDocument doc) =>
    _footnoteSection(doc).definitions.single;

String _wrapFn1Html(String liInner) =>
    '<p>Ref<sup class="footnote-ref"><a href="#fn-1" id="fnref-1" '
    'data-footnote-ref>1</a></sup></p>\n'
    '<section class="footnotes" data-footnotes>\n'
    '<ol>\n'
    '<li id="fn-1">\n'
    '$liInner'
    '</li>\n'
    '</ol>\n'
    '</section>\n';

typedef _AfterBlockCase = ({
  String label,
  String source,
  String expectedFnText,
});

typedef _HtmlPlacementCase = ({
  String label,
  String source,
  MarkdownOptions options,
  FootnoteBackrefPlacement expectedPlacement,
  String expectedLiInner,
});

void main() {
  group('footnote back-link placement and leading-space rule', () {
    // Mutation: return `leadingSpace: true` for `afterLastBlock` or `alone`.
    test(
      'afterLastBlock and alone definitions omit any leading space before the arrow',
      () {
        const List<_AfterBlockCase> afterBlockCases = <_AfterBlockCase>[
          (
            label: 'fenced code block last',
            source: 'Ref[^1]\n\n[^1]:\n    ```dart\n    x();\n    ```\n',
            expectedFnText: 'x();\n↩',
          ),
          (
            label: 'ordered list last',
            source: 'Ref[^1]\n\n[^1]:\n    1. one\n',
            expectedFnText: 'one\n↩',
          ),
          (
            label: 'unordered list last',
            source: 'Ref[^1]\n\n[^1]:\n    - one\n',
            expectedFnText: 'one\n↩',
          ),
        ];

        for (final _AfterBlockCase c in afterBlockCases) {
          final MarkdownDocument doc = _engine.parse(c.source);
          final FootnoteSectionNode section = _footnoteSection(doc);
          final FootnoteDefinitionNode def = _footnoteDef(doc);
          expect(
            footnoteBackrefPlacement(def),
            FootnoteBackrefPlacement.afterLastBlock,
            reason: c.label,
          );
          expect(footnoteBackrefLeadingSpace(def), isFalse, reason: c.label);
          expect(
            footnoteBackrefLeadingSpace(def, resolveHtml: true),
            isFalse,
            reason: c.label,
          );
          final MarkdownRenderedText rendered = doc.renderedTextOf(section);
          expect(rendered.text, c.expectedFnText, reason: c.label);
          expect(rendered.spans.last.inline, isNull, reason: c.label);
          expect(
            doc.toPlainText(style: MarkdownTextStyle.rendered),
            'Ref[1]\n\n${c.expectedFnText}',
            reason: c.label,
          );
        }

        final MarkdownDocument emptySingle = _engine.parse(
          'Ref[^1]\n\n[^1]:\n',
        );
        final FootnoteSectionNode emptySection = _footnoteSection(emptySingle);
        final FootnoteDefinitionNode emptyDef = _footnoteDef(emptySingle);
        expect(
          footnoteBackrefPlacement(emptyDef),
          FootnoteBackrefPlacement.alone,
        );
        expect(footnoteBackrefLeadingSpace(emptyDef), isFalse);
        final MarkdownRenderedText emptyRendered = emptySingle.renderedTextOf(
          emptySection,
        );
        expect(emptyRendered.text, '↩');
        expect(emptyRendered.spans.single.inline, isNull);
        expect(
          emptySingle.toPlainText(style: MarkdownTextStyle.rendered),
          'Ref[1]\n\n↩',
        );

        final MarkdownDocument emptyDouble = _engine.parse(
          'Ref[^1] again[^1]\n\n[^1]:\n',
        );
        final FootnoteSectionNode doubleSection = _footnoteSection(emptyDouble);
        final FootnoteDefinitionNode doubleDef = _footnoteDef(emptyDouble);
        expect(
          footnoteBackrefPlacement(doubleDef),
          FootnoteBackrefPlacement.alone,
        );
        expect(footnoteBackrefLeadingSpace(doubleDef), isFalse);
        expect(emptyDouble.renderedTextOf(doubleSection).text, '↩ ↩2');
        expect(
          emptyDouble.toPlainText(style: MarkdownTextStyle.rendered),
          'Ref[1] again[1]\n\n↩ ↩2',
        );
      },
    );

    // Mutation: omit `inlinesDrawLine` in `footnoteBackrefLeadingSpace`
    // (produces `' ↩'` instead of `'↩'` for an anchor-only paragraph).
    test('lineless anchor-only joined paragraph emits no leading space', () {
      const String source = 'Ref[^1]\n\n[^1]: <a id="x"></a>\n';
      for (final (String label, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('default', const MarkdownOptions()),
            ('github', const MarkdownOptions.github()),
          ]) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final FootnoteSectionNode section = _footnoteSection(doc);
        final FootnoteDefinitionNode def = _footnoteDef(doc);
        expect(
          footnoteBackrefPlacement(def),
          FootnoteBackrefPlacement.joinLastParagraph,
          reason: label,
        );
        expect(
          footnoteBackrefLeadingSpace(def, resolveHtml: options.resolveHtml),
          isFalse,
          reason: label,
        );
        final MarkdownRenderedText rendered = doc.renderedTextOf(section);
        expect(rendered.text, '↩', reason: label);
        expect(rendered.spans.single.inline, isNull, reason: label);
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          'Ref[1]\n\n↩',
          reason: label,
        );
      }
    });

    // Mutation: omit `resolveHtml` in `footnoteBackrefLeadingSpace` (floated
    // image under `.github()` produces `' ↩'` instead of `'↩'`), or omit
    // `softBreakAsHardBreak` forwarding.
    test(
      'float-only joined paragraph suppresses leading space under resolveHtml only',
      () {
        // Two inline images or a <span>-wrapped image stay inside a
        // ParagraphNode rather than opening a CommonMark Type 7 HTML block.
        const List<(String, String)> paragraphFloatSources = <(String, String)>[
          (
            'two floated images',
            'Ref[^1]\n\n[^1]: <img align="left" src="a.png"><img align="right" src="b.png">\n',
          ),
          (
            'span-wrapped floated image',
            'Ref[^1]\n\n[^1]: <span><img align="left" src="a.png"></span>\n',
          ),
        ];

        for (final (String label, String source) in paragraphFloatSources) {
          final MarkdownDocument ghDoc = _engine.parse(
            source,
            options: const MarkdownOptions.github(),
          );
          final FootnoteSectionNode ghSection = _footnoteSection(ghDoc);
          final FootnoteDefinitionNode ghDef = _footnoteDef(ghDoc);
          expect(
            footnoteBackrefPlacement(ghDef),
            FootnoteBackrefPlacement.joinLastParagraph,
            reason: '$label (github)',
          );
          expect(
            footnoteBackrefLeadingSpace(ghDef, resolveHtml: true),
            isFalse,
            reason: '$label (github, resolveHtml: true)',
          );
          expect(
            footnoteBackrefLeadingSpace(ghDef, resolveHtml: false),
            isTrue,
            reason: '$label (github AST with resolveHtml: false)',
          );
          final MarkdownRenderedText ghRendered = ghDoc.renderedTextOf(
            ghSection,
          );
          expect(ghRendered.text, '↩', reason: '$label (github)');
          expect(ghRendered.spans.single.inline, isNull, reason: label);
          expect(
            ghDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'Ref[1]\n\n↩',
            reason: '$label (github)',
          );

          final MarkdownDocument defDoc = _engine.parse(source);
          final FootnoteSectionNode defSection = _footnoteSection(defDoc);
          final FootnoteDefinitionNode defDef = _footnoteDef(defDoc);
          expect(
            footnoteBackrefPlacement(defDef),
            FootnoteBackrefPlacement.joinLastParagraph,
            reason: '$label (default)',
          );
          expect(
            footnoteBackrefLeadingSpace(defDef, resolveHtml: false),
            isTrue,
            reason: '$label (default)',
          );
          expect(
            defDoc.renderedTextOf(defSection).text,
            ' ↩',
            reason: '$label (default)',
          );
          expect(
            defDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'Ref[1]\n\n ↩',
            reason: '$label (default)',
          );
        }

        // Direct AST single floated image confirms single-node behavior with
        // resolveHtml toggled on the same node.
        const FootnoteDefinitionNode singleFloatDef = FootnoteDefinitionNode(
          blockId: 'fn-float',
          label: '1',
          index: 1,
          referenceCount: 1,
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-float',
              children: <MarkdownInlineNode>[
                ImageNode(destination: 'a.png', alt: '', align: 'left'),
              ],
            ),
          ],
        );
        expect(
          footnoteBackrefPlacement(singleFloatDef),
          FootnoteBackrefPlacement.joinLastParagraph,
        );
        expect(
          footnoteBackrefLeadingSpace(singleFloatDef, resolveHtml: true),
          isFalse,
        );
        expect(
          footnoteBackrefLeadingSpace(singleFloatDef, resolveHtml: false),
          isTrue,
        );

        // softBreakAsHardBreak forwarding on a soft-break-only paragraph.
        const FootnoteDefinitionNode softBreakDef = FootnoteDefinitionNode(
          blockId: 'fn-sb',
          label: '1',
          index: 1,
          referenceCount: 1,
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-sb',
              children: <MarkdownInlineNode>[SoftBreakNode()],
            ),
          ],
        );
        expect(
          footnoteBackrefLeadingSpace(
            softBreakDef,
            softBreakAsHardBreak: false,
          ),
          isFalse,
        );
        expect(
          footnoteBackrefLeadingSpace(softBreakDef, softBreakAsHardBreak: true),
          isTrue,
        );
      },
    );

    // Mutation: decide leading space from `_renderedLen == beforeBody` instead
    // of `footnoteBackrefLeadingSpace` (`[^1]: ![](a.png)` produces `'↩'`
    // instead of `' ↩'`).
    test(
      'image-only joined paragraph keeps leading space even with empty alt text',
      () {
        final MarkdownDocument emptyAltSingle = _engine.parse(
          'Ref[^1]\n\n[^1]: ![](a.png)\n',
        );
        final FootnoteSectionNode singleSection = _footnoteSection(
          emptyAltSingle,
        );
        final FootnoteDefinitionNode singleDef = _footnoteDef(emptyAltSingle);
        expect(
          footnoteBackrefPlacement(singleDef),
          FootnoteBackrefPlacement.joinLastParagraph,
        );
        expect(footnoteBackrefLeadingSpace(singleDef), isTrue);
        final MarkdownRenderedText singleRendered = emptyAltSingle
            .renderedTextOf(singleSection);
        expect(singleRendered.text, ' ↩');
        expect(singleRendered.spans.single.inline, isNull);
        expect(
          emptyAltSingle.toPlainText(style: MarkdownTextStyle.rendered),
          'Ref[1]\n\n ↩',
        );

        final MarkdownDocument emptyAltDouble = _engine.parse(
          'Ref[^1] again[^1]\n\n[^1]: ![](a.png)\n',
        );
        final FootnoteSectionNode doubleSection = _footnoteSection(
          emptyAltDouble,
        );
        final FootnoteDefinitionNode doubleDef = _footnoteDef(emptyAltDouble);
        expect(
          footnoteBackrefPlacement(doubleDef),
          FootnoteBackrefPlacement.joinLastParagraph,
        );
        expect(footnoteBackrefLeadingSpace(doubleDef), isTrue);
        expect(emptyAltDouble.renderedTextOf(doubleSection).text, ' ↩ ↩2');
        expect(
          emptyAltDouble.toPlainText(style: MarkdownTextStyle.rendered),
          'Ref[1] again[1]\n\n ↩ ↩2',
        );

        final MarkdownDocument withAlt = _engine.parse(
          'Ref[^1]\n\n[^1]: ![alt](a.png)\n',
        );
        final FootnoteSectionNode altSection = _footnoteSection(withAlt);
        final FootnoteDefinitionNode altDef = _footnoteDef(withAlt);
        expect(
          footnoteBackrefPlacement(altDef),
          FootnoteBackrefPlacement.joinLastParagraph,
        );
        expect(footnoteBackrefLeadingSpace(altDef), isTrue);
        final MarkdownRenderedText altRendered = withAlt.renderedTextOf(
          altSection,
        );
        expect(altRendered.text, 'alt ↩');
        expect(altRendered.spans.first.inline, isA<ImageNode>());
        expect(altRendered.spans.last.inline, isNull);
        expect(
          withAlt.toPlainText(style: MarkdownTextStyle.rendered),
          'Ref[1]\n\nalt ↩',
        );
      },
    );
  });

  group('HTML export placement agreement', () {
    // Mutation: classify an image-only ParagraphNode as `afterLastBlock` in
    // `footnoteBackrefPlacement`, or diverge from HTML export placement.
    test(
      'footnoteBackrefPlacement agrees with toHtml placement and preserves baseline HTML bytes',
      () {
        const List<_HtmlPlacementCase> cases = <_HtmlPlacementCase>[
          (
            label: 'paragraph last',
            source: 'Ref[^1]\n\n[^1]: Note.\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.joinLastParagraph,
            expectedLiInner: '<p>Note. $_backref1</p>\n',
          ),
          (
            label: 'multi-paragraph',
            source: 'Ref[^1]\n\n[^1]: First.\n\n    Second.\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.joinLastParagraph,
            expectedLiInner: '<p>First.</p>\n<p>Second. $_backref1</p>\n',
          ),
          (
            label: 'code block last',
            source: 'Ref[^1]\n\n[^1]:\n    ```dart\n    x();\n    ```\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.afterLastBlock,
            expectedLiInner:
                '<pre><code class="language-dart">x();\n</code></pre>\n'
                '$_backref1\n',
          ),
          (
            label: 'unordered list last',
            source: 'Ref[^1]\n\n[^1]:\n    - one\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.afterLastBlock,
            expectedLiInner: '<ul>\n<li>one</li>\n</ul>\n$_backref1\n',
          ),
          (
            label: 'ordered list last',
            source: 'Ref[^1]\n\n[^1]:\n    1. one\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.afterLastBlock,
            expectedLiInner: '<ol>\n<li>one</li>\n</ol>\n$_backref1\n',
          ),
          (
            label: 'empty definition',
            source: 'Ref[^1]\n\n[^1]:\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.alone,
            expectedLiInner: '$_backref1\n',
          ),
          (
            label: 'image-only last paragraph',
            source: 'Ref[^1]\n\n[^1]: ![](a.png)\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.joinLastParagraph,
            expectedLiInner: '<p><img src="a.png" alt="" /> $_backref1</p>\n',
          ),
          (
            label: 'anchor-only last paragraph (default)',
            source: 'Ref[^1]\n\n[^1]: <a id="x"></a>\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.joinLastParagraph,
            expectedLiInner: '<p><a id="x"></a> $_backref1</p>\n',
          ),
          (
            label: 'anchor-only last paragraph (github)',
            source: 'Ref[^1]\n\n[^1]: <a id="x"></a>\n',
            options: MarkdownOptions.github(),
            expectedPlacement: FootnoteBackrefPlacement.joinLastParagraph,
            expectedLiInner: '<p><a id="user-content-x"></a> $_backref1</p>\n',
          ),
          (
            label: 'float-only last paragraph (github)',
            source:
                'Ref[^1]\n\n[^1]: <img align="left" src="a.png"><img align="right" src="b.png">\n',
            options: MarkdownOptions.github(),
            expectedPlacement: FootnoteBackrefPlacement.joinLastParagraph,
            expectedLiInner:
                '<p><img src="a.png" alt="" align="left" />'
                '<img src="b.png" alt="" align="right" /> $_backref1</p>\n',
          ),
          (
            label: 'standalone Type 7 HTML img block (default)',
            source: 'Ref[^1]\n\n[^1]: <img align="left" src="a.png">\n',
            options: MarkdownOptions(),
            expectedPlacement: FootnoteBackrefPlacement.afterLastBlock,
            expectedLiInner: '<img align="left" src="a.png">\n$_backref1\n',
          ),
        ];

        for (final _HtmlPlacementCase c in cases) {
          final MarkdownDocument doc = _engine.parse(
            c.source,
            options: c.options,
          );
          final FootnoteDefinitionNode def = _footnoteDef(doc);
          final FootnoteBackrefPlacement placement = footnoteBackrefPlacement(
            def,
          );
          final String html = doc.toHtml();
          expect(placement, c.expectedPlacement, reason: c.label);
          expect(html, _wrapFn1Html(c.expectedLiInner), reason: c.label);

          final bool insideParagraph = html.contains(' $_backref1</p>\n');
          expect(
            insideParagraph,
            placement == FootnoteBackrefPlacement.joinLastParagraph,
            reason: c.label,
          );
          if (placement == FootnoteBackrefPlacement.alone) {
            expect(
              html,
              contains('<li id="fn-1">\n$_backref1\n</li>\n'),
              reason: c.label,
            );
          } else if (placement == FootnoteBackrefPlacement.afterLastBlock) {
            expect(
              html,
              endsWith('\n$_backref1\n</li>\n</ol>\n</section>\n'),
              reason: c.label,
            );
          }
        }

        // Standalone Type 7 HTML img block under `.github()` also places the
        // backref outside `<p>`, agreeing with `afterLastBlock`.
        final MarkdownDocument standaloneGh = _engine.parse(
          'Ref[^1]\n\n[^1]: <img align="left" src="a.png">\n',
          options: const MarkdownOptions.github(),
        );
        final FootnoteDefinitionNode standaloneGhDef = _footnoteDef(
          standaloneGh,
        );
        expect(
          footnoteBackrefPlacement(standaloneGhDef),
          FootnoteBackrefPlacement.afterLastBlock,
        );
        expect(
          footnoteBackrefLeadingSpace(standaloneGhDef, resolveHtml: true),
          isFalse,
        );
        expect(
          standaloneGh.renderedTextOf(_footnoteSection(standaloneGh)).text,
          '↩',
        );
        final String standaloneGhHtml = standaloneGh.toHtml();
        expect(
          standaloneGhHtml,
          endsWith('\n$_backref1\n</li>\n</ol>\n</section>\n'),
        );
        expect(standaloneGhHtml, isNot(contains(' $_backref1</p>\n')));
      },
    );
  });

  group('isFootnoteInlineBlockList', () {
    // Mutation: ignore `!node.ordered` or ignore `inFootnote`.
    test('returns true only for unordered lists inside a footnote context', () {
      final MarkdownDocument ulDoc = _engine.parse(
        'Ref[^1]\n\n[^1]:\n    - one\n',
      );
      final ListNode unordered =
          _footnoteDef(ulDoc).children.single as ListNode;
      final MarkdownDocument olDoc = _engine.parse(
        'Ref[^1]\n\n[^1]:\n    1. one\n',
      );
      final ListNode ordered = _footnoteDef(olDoc).children.single as ListNode;

      expect(isFootnoteInlineBlockList(unordered, inFootnote: true), isTrue);
      expect(isFootnoteInlineBlockList(unordered, inFootnote: false), isFalse);
      expect(isFootnoteInlineBlockList(ordered, inFootnote: true), isFalse);
      expect(isFootnoteInlineBlockList(ordered, inFootnote: false), isFalse);

      const ListNode syntheticUnordered = ListNode(
        blockId: 'ul-0',
        ordered: false,
      );
      const ListNode syntheticOrdered = ListNode(
        blockId: 'ol-0',
        ordered: true,
      );
      expect(
        isFootnoteInlineBlockList(syntheticUnordered, inFootnote: true),
        isTrue,
      );
      expect(
        isFootnoteInlineBlockList(syntheticUnordered, inFootnote: false),
        isFalse,
      );
      expect(
        isFootnoteInlineBlockList(syntheticOrdered, inFootnote: true),
        isFalse,
      );
      expect(
        isFootnoteInlineBlockList(syntheticOrdered, inFootnote: false),
        isFalse,
      );
    });
  });
}
