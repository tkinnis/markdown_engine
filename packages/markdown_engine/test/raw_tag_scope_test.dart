import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/raw_inline_directive.dart';
import 'package:test/test.dart';

MarkdownDocument _parse(String source, MarkdownOptions options) =>
    MarkdownEngine(defaultOptions: options).parse(source);

MarkdownRenderedText _rendered(String source, MarkdownOptions options) {
  final MarkdownDocument doc = _parse(source, options);
  return doc.renderedTextOf(doc.blocks.single);
}

/// Reads [tags] into [scope] in order, pushing each opening tag and popping
/// each closing tag, and answers the order of the tag each one opened or
/// closed, or `null` for one that opened or closed none.
List<int?> _step(RawTagScope scope, List<String> tags) => <int?>[
  for (final String tag in tags)
    () {
      final RawInlineDirective directive = scope.read(tag);
      return scope.push(directive)?.order ?? scope.pop(directive.kind)?.order;
    }(),
];

void main() {
  group('RawTagScope.closeAll', () {
    for (final bool resolveHtml in <bool>[false, true]) {
      // Mutation: answer the closed tags in opening order. The outer `<q>`
      // then comes first, before the `<b>` and the `<q>` opened inside it.
      test('closes every tag still open, the latest opened first, with '
          'resolveHtml: $resolveHtml', () {
        final RawTagScope scope = RawTagScope(resolveHtml: resolveHtml);
        expect(
          _step(scope, <String>['<q>', '<u>', '<b>', '</u>', '<q>', '<code>']),
          <int?>[0, 1, 2, 1, 3, 4],
        );
        expect(scope.opensPreserve, isTrue);

        final List<RawOpenTag> closed = scope.closeAll();
        expect(
          <(RawInlineDirectiveKind, int)>[
            for (final RawOpenTag tag in closed) (tag.kind, tag.order),
          ],
          <(RawInlineDirectiveKind, int)>[
            (RawInlineDirectiveKind.openCode, 4),
            (RawInlineDirectiveKind.openQuote, 3),
            (RawInlineDirectiveKind.openStrong, 2),
            (RawInlineDirectiveKind.openQuote, 0),
          ],
        );
        expect(scope.openKinds, isEmpty);
        expect(scope.opensPreserve, isFalse);
        expect(scope.closeAll(), isEmpty);
      });

      // Mutation: leave the per-kind lists as they are in closeAll. The
      // `</q>` read after it then pops the `<q>` closeAll closed.
      test('a closing tag after closeAll pops nothing with '
          'resolveHtml: $resolveHtml', () {
        final RawTagScope scope = RawTagScope(resolveHtml: resolveHtml);
        _step(scope, <String>['<q>', '<em>']);
        expect(scope.closeAll(), hasLength(2));
        expect(_step(scope, <String>['</q>', '</em>']), <int?>[null, null]);
        expect(_step(scope, <String>['<q>']), <int?>[2]);
        expect(scope.openKinds, <RawInlineDirectiveKind>[
          RawInlineDirectiveKind.openQuote,
        ]);
      });
    }

    test('closes nothing in a scope with no tag open', () {
      final RawTagScope scope = RawTagScope(resolveHtml: false);
      expect(scope.closeAll(), isEmpty);
      _step(scope, <String>['<q>', '</q>', '<span>', '</b>']);
      expect(scope.closeAll(), isEmpty);
    });
  });

  group('a raw tag left open closes at the end of its container', () {
    const MarkdownOptions defaults = MarkdownOptions();

    // Each input with the text its rendered text holds under every preset:
    // the parser balances the raw tags of each container under the GitHub
    // presets, and the end of each container closes them under
    // `MarkdownOptions()`.
    const Map<String, String> quotes = <String, String>{
      '*<q>hello*</q>': '“hello”',
      'a <q>b': 'a “b”',
      'He said <q>hi</q> there': 'He said “hi” there',
      '*<q>a*b</q>': '“a”b',
      'a <q> b</q>': 'a “ b”',
      'a <q>b <q>c': 'a “b “c””',
      '*<q>a <q>b*': '“a “b””',
    };

    // Mutation B: draw no closing mark when the end of a list closes a
    // `<q>` (`*<q>hello*</q>` renders `“hello` and `a <q>b` renders `a “b`).
    // Mutation A: scope raw tags to the whole paragraph, one scope for
    // every list (the `</q>` after `*<q>a*` then closes the `<q>` the
    // emphasis opened, and `*<q>a*b</q>` renders `“ab”`).
    // Mutation C: stop after the innermost `<q>` the end of a list closes
    // writes its closing mark, so only that one draws it (`a <q>b <q>c`
    // renders `a “b “c”` and `*<q>a <q>b*` renders `“a “b”`).
    for (final MapEntry<String, String> entry in quotes.entries) {
      test('${entry.key} renders ${entry.value} under every preset', () {
        expect(_rendered(entry.key, defaults).text, entry.value);
        expect(
          _rendered(entry.key, const MarkdownOptions.github()).text,
          entry.value,
        );
        expect(
          _rendered(entry.key, const MarkdownOptions.githubComment()).text,
          entry.value,
        );
      });
    }

    // Mutation: read the content of a raw `<sub>` pair in the scope of the
    // list around it. The `<q>` opened inside it then stays open past
    // `</sub>`, and the `</q>` after `y` closes it (`a“xy”z`).
    test('a raw tag left open in a <sub> pair closes at its end', () {
      expect(_rendered('<sub>a<q>x</sub>y</q>z', defaults).text, 'a“x”yz');
    });

    // Mutation: write each mark as a run of the raw tag node beside it.
    // The mark runs then carry a raw node in place of none.
    test('each mark is a run of its own that maps to no inline node', () {
      final MarkdownRenderedText rendered = _rendered('a <q>b', defaults);
      expect(rendered.text, 'a “b”');
      expect(
        <(int, int, Type?)>[
          for (final MarkdownRenderedSpan span in rendered.spans)
            (span.renderedStart, span.renderedEnd, span.inline?.runtimeType),
        ],
        <(int, int, Type?)>[
          (0, 2, TextNode),
          (2, 3, null),
          (3, 4, TextNode),
          (4, 5, null),
        ],
      );
      expect(rendered.inlinesInRange(0, rendered.length), hasLength(2));
    });

    // The scope facts of `*<code>a  b*  c</code>`: the `<code>` opens in
    // the emphasis's list and closes at its end, and the `</code>` after
    // `c` pops nothing in the paragraph's list. Inside the emphasis the
    // preserved text keeps both spaces; outside it the run before `c`
    // collapses to one space (`a  b c`).
    // Mutation: keep the `<code>` preserve region open past the emphasis
    // end (`a  b  c`), or drop preserve inside the emphasis (`a b c`).
    test('a raw <code> left open in emphasis closes at its end', () {
      final MarkdownDocument doc = _parse('*<code>a  b*  c</code>', defaults);
      final ParagraphNode paragraph = doc.blocks.single as ParagraphNode;
      final List<MarkdownInlineNode> outer = paragraph.children;
      expect(outer, hasLength(3));
      final List<MarkdownInlineNode> emphasis =
          (outer[0] as EmphasisNode).children;

      final RawTagScope inner = RawTagScope(resolveHtml: false);
      for (final MarkdownInlineNode node in emphasis) {
        if (node is RawHtmlInlineNode) {
          inner.push(inner.read(node.html));
        }
      }
      expect(inner.opensPreserve, isTrue);
      expect(
        <RawInlineDirectiveKind>[
          for (final RawOpenTag tag in inner.closeAll()) tag.kind,
        ],
        <RawInlineDirectiveKind>[RawInlineDirectiveKind.openCode],
      );

      final RawTagScope paragraphScope = RawTagScope(resolveHtml: false);
      final RawHtmlInlineNode close = outer[2] as RawHtmlInlineNode;
      expect(close.html, '</code>');
      expect(paragraphScope.pop(paragraphScope.read(close.html).kind), isNull);

      final MarkdownRenderedText rendered = doc.renderedTextOf(paragraph);
      expect(rendered.text, 'a  b c');
      expect(
        <(int, int, String?)>[
          for (final MarkdownRenderedSpan span in rendered.spans)
            (
              span.renderedStart,
              span.renderedEnd,
              (span.inline as TextNode?)?.text,
            ),
        ],
        <(int, int, String?)>[(0, 4, 'a  b'), (4, 6, '  c')],
      );
    });
  });
}
