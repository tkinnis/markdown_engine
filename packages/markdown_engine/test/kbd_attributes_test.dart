// A `<kbd>` start tag with attributes opens a keycap under
// `resolveHtml: false`, as `<kbd>` does.
//
// Mutation for every keycap case below: keep the exact `<kbd>` compare in
// the scanner's keycap recognition, so each attributed form stays a raw tag.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_direction.dart'
    show DirectionScopeCloses, HtmlDirection, directionScopeCloses;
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

    // A keycap whose start tag carries a valid `dir` keeps that direction as
    // a scope: its own start and end tags are the scope tokens around it,
    // as a raw pair's tags are, with the spans the converter gives its
    // tokens under `resolveHtml`. Mutation: give the keycap no tokens (red:
    // the shape and the export lose the dir).
    test('a keycap with dir sits inside its own tags as scope tokens', () {
      const String source = 'Text <kbd dir="rtl">k</kbd> end';
      final List<MarkdownInlineNode> inlines = _inlines(source, defaults);
      expect(inlines, <MarkdownInlineNode>[
        TextNode('Text ', span: _line1(0, 5)),
        RawHtmlInlineNode('<kbd dir="rtl">', span: _line1(5, 20)),
        KbdInlineNode(
          children: <MarkdownInlineNode>[TextNode('k', span: _line1(20, 21))],
          span: _line1(5, 27),
        ),
        RawHtmlInlineNode('</kbd>', span: _line1(21, 27)),
        TextNode(' end', span: _line1(27, 31)),
      ]);
      // The converter's reading of the same paragraph differs only in the
      // text of its tokens.
      final List<MarkdownInlineNode> resolved = _inlines(
        source,
        const MarkdownOptions.github(),
      );
      expect(resolved, hasLength(inlines.length));
      for (int i = 0; i < inlines.length; i++) {
        expect(resolved[i].span, inlines[i].span, reason: '$i');
        expect(resolved[i].runtimeType, inlines[i].runtimeType, reason: '$i');
      }
      final DirectionScopeCloses closes = directionScopeCloses(
        inlines,
        resolveHtml: false,
      );
      final RawHtmlInlineNode open = inlines[1] as RawHtmlInlineNode;
      expect(closes.scopeOf(open)?.direction, HtmlDirection.rtl);
      expect(closes.closeOf(open), same(inlines[3]));
    });

    // Mutation: write the keycap's own `<kbd>` tags between its scope
    // tokens (red: `<kbd dir="rtl"><kbd>k</kbd></kbd>`).
    test('a keycap with dir exports one <kbd> carrying its dir in a '
        'paragraph, a heading and a table cell', () {
      expect(
        _html('Text <kbd dir="rtl">k</kbd> end', defaults),
        '<p>Text <kbd dir="rtl">k</kbd> end</p>\n',
      );
      expect(
        _html('# H <KBD DIR=ltr>k</KBD>', defaults),
        '<h1>H <KBD DIR=ltr>k</KBD></h1>\n',
      );
      expect(
        _html('| a |\n| - |\n| <kbd dir="auto">k</kbd> |', defaults),
        contains('<td><kbd dir="auto">k</kbd></td>'),
      );
    });

    // Only a start tag that begins where the keycap begins is the keycap's
    // own; a raw `kbd` tag of its own before a plain keycap is written as
    // the source has it, and the keycap writes its `<kbd>`. Mutation: take
    // any raw `kbd` start tag before a keycap as the keycap's own (red:
    // `<p><kbd/>k</p>`).
    test('a raw kbd tag before a keycap without dir stays its own tag', () {
      for (final String source in <String>[
        '<kbd/><kbd>k</kbd>',
        '<kbd dir="rtl"></kbd><kbd>k</kbd>',
      ]) {
        expect(_html(source, defaults), '<p>$source</p>\n', reason: source);
      }
    });

    // Mutation: open a scope for any `dir` value (red: `up` gets tokens).
    test('a keycap whose dir is no direction takes no scope', () {
      expect(_inlines('<kbd dir="up">k</kbd>', defaults), <MarkdownInlineNode>[
        KbdInlineNode(
          children: <MarkdownInlineNode>[TextNode('k', span: _line1(14, 15))],
          span: _line1(0, 21),
        ),
      ]);
      expect(_html('<kbd dir="up">k</kbd>', defaults), '<p><kbd>k</kbd></p>\n');
    });

    // Mutation: read the `dir` with a second pass of the tag cursor (red:
    // two reads).
    test('the tag cursor reads a keycap dir in its one pass', () {
      final (
        List<MarkdownInlineNode> inlines,
        int reads,
      ) = countKeycapTagCursorReads(
        () => _inlines('<kbd class="k" dir="rtl">K</kbd>', defaults),
      );
      expect(inlines.first, isA<RawHtmlInlineNode>());
      expect(inlines[1], isA<KbdInlineNode>());
      expect(reads, 1);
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
