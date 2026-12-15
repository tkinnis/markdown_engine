// A `<kbd>` start tag with attributes opens a keycap under
// `resolveHtml: false`, as `<kbd>` does.
//
// Mutation for every keycap case below: keep the exact `<kbd>` compare in
// the scanner's keycap recognition, so each attributed form stays a raw tag.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlTagRead, HtmlTokenProfile, readHtmlTag;
import 'package:markdown_engine/src/inline_parser.dart'
    show countKeycapTagCursorReads;
import 'package:test/test.dart';

List<MarkdownInlineNode> _inlines(String source, MarkdownOptions options) {
  final MarkdownDocument doc = const MarkdownEngine().parse(
    source,
    options: options,
  );
  return (doc.blocks.single as ParagraphNode).children;
}

String _html(String source, MarkdownOptions options) =>
    const MarkdownEngine().parse(source, options: options).toHtml();

SourceSpan _line1(int start, int end) =>
    SourceSpan(startOffset: start, endOffset: end, startLine: 1, endLine: 1);

void main() {
  const MarkdownOptions defaults = MarkdownOptions();

  group('under MarkdownOptions()', () {
    for (final (String source, int innerStart) in const <(String, int)>[
      ('<kbd class="k">K</kbd>', 15),
      ('<kbd >K</kbd>', 6),
      ("<KBD Class='k'>K</KBD>", 15),
      ('<kbd title="a>b">K</kbd>', 17),
      // The tag reader reads `b/` as the unquoted value, so the tag does not
      // close itself.
      ('<kbd a=b/>K</kbd>', 10),
    ]) {
      test('$source parses to one keycap holding K and exports <kbd>', () {
        final List<MarkdownInlineNode> inlines = _inlines(source, defaults);
        expect(inlines, hasLength(1));
        final MarkdownInlineNode kbd = inlines.single;
        expect(kbd, isA<KbdInlineNode>());
        expect((kbd as KbdInlineNode).children, <MarkdownInlineNode>[
          TextNode('K', span: _line1(innerStart, innerStart + 1)),
        ]);
        expect(kbd.span, _line1(0, source.length));
        expect(_html(source, defaults), '<p><kbd>K</kbd></p>\n');
      });
    }

    test('keeps the inner text literally, spaces included', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        'x<kbd class="k"> K </kbd>y',
        defaults,
      );
      expect(inlines, <MarkdownInlineNode>[
        TextNode('x', span: _line1(0, 1)),
        KbdInlineNode(
          children: <MarkdownInlineNode>[TextNode(' K ', span: _line1(16, 19))],
          span: _line1(1, 25),
        ),
        TextNode('y', span: _line1(25, 26)),
      ]);
      expect(
        _html('x<kbd class="k"> K </kbd>y', defaults),
        '<p>x<kbd> K </kbd>y</p>\n',
      );
    });

    // Mutation: treat `KbdInlineNode` below `maxVisualKbdDepth` as a shared
    // container rather than an own-context atom in `DrawnInline` -> keeps the
    // leading and trailing spaces (`'x K y'` instead of `'xKy'`).
    test('rendered text trims the keycap inner spaces', () {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        'x<kbd class="k"> K </kbd>y',
        options: defaults,
      );
      expect(doc.renderedTextOf(doc.blocks.single).text, 'xKy');
    });

    // Mutation: drop the self-closing check, or end the name at the first
    // non-letter (`<kbd-x>` opens a keycap).
    test('a start tag opens a keycap exactly when readHtmlTag reads it as '
        'a kbd start tag that does not close itself', () {
      for (final String tag in const <String>[
        '<kbd>',
        '<KBD>',
        '<kbd class="k">',
        '<kbd\nclass="k">',
        "<kbd title='a/>'>",
        '<kbd a=b/>',
        '<kbd/>',
        '<kbd />',
        '<kbd a="b"/>',
        '<kbd a="b" />',
        '<kbdx>',
        '<kbd-x>',
        '<kbd1 class="k">',
      ]) {
        final HtmlTagRead? read = readHtmlTag(tag, 0, HtmlTokenProfile.legacy);
        expect(read, isNotNull, reason: tag);
        final bool opens =
            !read!.isEnd && read.name == 'kbd' && !read.selfClosingSlash;
        final List<MarkdownInlineNode> inlines = _inlines(
          '${tag}K</kbd>',
          defaults,
        );
        expect(
          inlines.whereType<KbdInlineNode>(),
          opens ? hasLength(1) : isEmpty,
          reason: tag,
        );
        expect(
          inlines.first,
          opens ? isA<KbdInlineNode>() : isA<RawHtmlInlineNode>(),
          reason: tag,
        );
      }
    });

    // A plain `<kbd>` answers from its five code units; only a tag with
    // more takes the tag cursor. Mutation: read every `kbd` tag through the
    // cursor (red: the plain tags count), or answer the fast test for a tag
    // other than `<kbd>` (red: `<kbdx>` opens a keycap).
    test('a plain <kbd> opens a keycap with no tag cursor read', () {
      for (final String tag in const <String>['<kbd>', '<KBD>', '<kBd>']) {
        final (
          List<MarkdownInlineNode> inlines,
          int reads,
        ) = countKeycapTagCursorReads(
          () => _inlines('${tag}K</kbd>', defaults),
        );
        expect(inlines.single, isA<KbdInlineNode>(), reason: tag);
        expect(reads, 0, reason: tag);
      }
      for (final (String tag, bool opens) in const <(String, bool)>[
        ('<kbd class="k">', true),
        ('<kbd >', true),
        ('<kbdx>', false),
        ('<kbd/>', false),
      ]) {
        final (
          List<MarkdownInlineNode> inlines,
          int reads,
        ) = countKeycapTagCursorReads(
          () => _inlines('${tag}K</kbd>', defaults),
        );
        expect(
          inlines.first,
          opens ? isA<KbdInlineNode>() : isA<RawHtmlInlineNode>(),
          reason: tag,
        );
        expect(reads, 1, reason: tag);
      }
    });

    // Mutation: drop the self-closing check (`<kbd/>` opens a keycap).
    test('<kbd/> stays a raw tag', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        '<kbd/>K</kbd>',
        defaults,
      );
      expect(inlines.first, RawHtmlInlineNode('<kbd/>', span: _line1(0, 6)));
      expect(inlines.whereType<KbdInlineNode>(), isEmpty);
      expect(_inlines('<kbd/>K', defaults), <MarkdownInlineNode>[
        RawHtmlInlineNode('<kbd/>', span: _line1(0, 6)),
        TextNode('K', span: _line1(6, 7)),
      ]);
    });

    // Mutation: open a keycap without a `</kbd>` after the start tag.
    test('an attributed <kbd> with no </kbd> after it stays raw', () {
      expect(_inlines('<kbd class="k">K', defaults), <MarkdownInlineNode>[
        RawHtmlInlineNode('<kbd class="k">', span: _line1(0, 15)),
        TextNode('K', span: _line1(15, 16)),
      ]);
      expect(_html('<kbd class="k">K', defaults), '<p><kbd class="k">K</p>\n');
    });

    // Mutation: read any start tag whose name begins with `kbd`.
    test('a start tag of another name stays raw', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        '<kbdx class="k">K</kbd>',
        defaults,
      );
      expect(inlines.whereType<KbdInlineNode>(), isEmpty);
      expect(inlines.first, isA<RawHtmlInlineNode>());
    });
  });

  // Mutation: drop the `kbd` option from the condition.
  test('under MarkdownOptions(kbd: false) an attributed <kbd> stays raw', () {
    expect(
      _inlines('<kbd class="k">K</kbd>', const MarkdownOptions(kbd: false)),
      <MarkdownInlineNode>[
        RawHtmlInlineNode('<kbd class="k">', span: _line1(0, 15)),
        TextNode('K', span: _line1(15, 16)),
        RawHtmlInlineNode('</kbd>', span: _line1(16, 22)),
      ],
    );
  });

  // The converter reads `<kbd>` under `resolveHtml`; these are the nodes it
  // gives for each input before the scanner reads attributed start tags.
  // Mutation: drop `!options.resolveHtml` from the condition (the scanner's
  // keycap keeps `*a*` as literal text where the converter reads emphasis).
  group('under MarkdownOptions.github()', () {
    const MarkdownOptions github = MarkdownOptions.github();
    test('the converter gives the keycaps it gives without this rule', () {
      expect(_inlines('<kbd class="k">K</kbd>', github), <MarkdownInlineNode>[
        KbdInlineNode(
          children: <MarkdownInlineNode>[TextNode('K', span: _line1(15, 16))],
          span: _line1(0, 22),
        ),
      ]);
      expect(
        _inlines('x<kbd class="k"> K </kbd>y', github),
        <MarkdownInlineNode>[
          TextNode('x', span: _line1(0, 1)),
          KbdInlineNode(
            children: <MarkdownInlineNode>[
              TextNode(' K ', span: _line1(16, 19)),
            ],
            span: _line1(1, 25),
          ),
          TextNode('y', span: _line1(25, 26)),
        ],
      );
      expect(_inlines('<kbd/>K', github), <MarkdownInlineNode>[
        KbdInlineNode(
          children: <MarkdownInlineNode>[TextNode('K', span: _line1(6, 7))],
          span: _line1(0, 7),
        ),
      ]);
      expect(
        _inlines('<kbd class="k">*a*</kbd>', github).single,
        isA<KbdInlineNode>().having(
          (KbdInlineNode k) => k.children.single,
          'child',
          isA<EmphasisNode>(),
        ),
      );
      expect(_html('<kbd class="k">K</kbd>', github), '<p><kbd>K</kbd></p>\n');
      expect(
        _html('x<kbd class="k"> K </kbd>y', github),
        '<p>x<kbd> K </kbd>y</p>\n',
      );
    });
  });
}
