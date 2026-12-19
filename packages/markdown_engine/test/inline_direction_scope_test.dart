import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/security.dart' show falseModeScopeTags;
import 'package:test/test.dart';

// Where an inline direction scope opens, what it does with its content, and
// which token closes it: the facts a paragraph's drawing and its scope scan
// read in both `resolveHtml` modes.

/// The inline children of the first paragraph [source] parses to under
/// [options], the first block an HTML block converts to included.
List<MarkdownInlineNode> _inlines(
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  MarkdownBlockNode block = MarkdownEngine(
    defaultOptions: options,
  ).parse(source).blocks.first;
  if (block is HtmlBlockNode) {
    block = block.resolvedBlocks.first;
  }
  return (block as ParagraphNode).children;
}

/// Every raw token of [inlines], at any depth, in document order.
List<RawHtmlInlineNode> _tokens(List<MarkdownInlineNode> inlines) {
  final List<RawHtmlInlineNode> out = <RawHtmlInlineNode>[];
  void visit(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode node in nodes) {
      switch (node) {
        case RawHtmlInlineNode():
          out.add(node);
        case StrongNode():
          visit(node.children);
        case EmphasisNode():
          visit(node.children);
        case LinkNode():
          visit(node.children);
        default:
          break;
      }
    }
  }

  visit(inlines);
  return out;
}

/// The one raw token of [inlines] written [html].
RawHtmlInlineNode _token(List<MarkdownInlineNode> inlines, String html) =>
    _tokens(inlines).singleWhere((RawHtmlInlineNode t) => t.html == html);

const InlineDirectionScope? _none = null;

void main() {
  group('inlineDirectionScopeOf', () {
    // Mutation: trim the value before reading it (`span dir=" rtl"` opens an
    // isolate).
    test('reads the tag and its dir as the user-agent stylesheet does', () {
      final InlineDirectionScope? bdi = inlineDirectionScopeOf('bdi', null);
      expect(bdi?.kind, InlineDirectionScopeKind.isolate);
      expect(bdi?.direction, HtmlDirection.auto);
      expect(
        inlineDirectionScopeOf('span', 'auto')?.direction,
        HtmlDirection.auto,
      );
      expect(
        inlineDirectionScopeOf('span', 'auto')?.kind,
        InlineDirectionScopeKind.isolate,
      );
      expect(inlineDirectionScopeOf('span', ' rtl'), _none);
      expect(inlineDirectionScopeOf('b', null), _none);
      expect(
        inlineDirectionScopeOf('bdi', 'LTR')?.direction,
        HtmlDirection.ltr,
      );
    });

    // Mutation: treat `bdo` as a plain isolate.
    test('a bdo overrides, in the direction around it when it has no dir', () {
      final InlineDirectionScope? rtl = inlineDirectionScopeOf('bdo', 'RTL');
      expect(rtl?.kind, InlineDirectionScopeKind.isolateOverride);
      expect(rtl?.direction, HtmlDirection.rtl);
      final InlineDirectionScope? bare = inlineDirectionScopeOf('bdo', null);
      expect(bare?.kind, InlineDirectionScopeKind.isolateOverride);
      expect(bare?.direction, HtmlDirection.none);
      expect(
        inlineDirectionScopeOf('bdo', 'auto')?.kind,
        InlineDirectionScopeKind.isolateOverride,
      );
    });
  });

  group('inlineDirectionScopeOfToken', () {
    // Mutation: hand-list the tags without `sub`.
    test(
      'the candidate tags are the phrasing members of the engine tag set',
      () {
        expect(
          falseModeScopeTags,
          containsAll(<String>[
            'bdi',
            'bdo',
            'span',
            'b',
            'sub',
            'a',
            'kbd',
            'mark',
            'u',
          ]),
        );
        expect(falseModeScopeTags, isNot(contains('div')));
        expect(falseModeScopeTags, isNot(contains('p')));
        expect(falseModeScopeTags, isNot(contains('figure')));
      },
    );

    // Mutation: read a scope from a tag the candidate set does not hold.
    test(
      'one rule in both modes: bdi and bdo, or a candidate with a valid dir',
      () {
        for (final bool resolveHtml in <bool>[false, true]) {
          InlineDirectionScope? of(String html) =>
              inlineDirectionScopeOfToken(html, resolveHtml: resolveHtml);
          expect(of('<bdi>')?.direction, HtmlDirection.auto);
          expect(
            of('<BDO dir="rtl">')?.kind,
            InlineDirectionScopeKind.isolateOverride,
          );
          expect(of('<span dir="rtl">')?.direction, HtmlDirection.rtl);
          expect(of('<sub DIR=ltr>')?.direction, HtmlDirection.ltr);
          expect(of('<span>'), _none);
          expect(of('<span dir="up">'), _none);
          expect(of('<div dir="rtl">'), _none);
          expect(of('</span>'), _none);
          expect(of('<!-- dir -->'), _none);
        }
        // An element `/>` empties under the legacy profile holds no content.
        expect(
          inlineDirectionScopeOfToken('<span dir="rtl"/>', resolveHtml: false),
          _none,
        );
        expect(
          inlineDirectionScopeOfToken(
            '<span dir="rtl"/>',
            resolveHtml: true,
          )?.direction,
          HtmlDirection.rtl,
        );
      },
    );
  });

  group('directionScopeCloses', () {
    // Mutation: pair the tokens of each sibling list on their own.
    test('an end tag inside a nested emphasis closes the scope there', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        'x <span dir="rtl">a **b</span> c**',
      );
      final RawHtmlInlineNode open = _token(inlines, '<span dir="rtl">');
      final RawHtmlInlineNode close = _token(inlines, '</span>');
      expect(inlines.contains(close), isFalse, reason: 'inside the emphasis');
      final DirectionScopeCloses closes = directionScopeCloses(
        inlines,
        resolveHtml: false,
      );
      expect(closes.scopeOf(open)?.direction, HtmlDirection.rtl);
      expect(closes.closeOf(open), same(close));
      expect(closes.flat[closes.closeIndexOf(open)], same(close));
      expect(closes.flat[closes.openIndexOf(open)], same(open));
    });

    // Mutation: close an unclosed scope at the end of its own list.
    test('a scope with no end tag closes at the paragraph end', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        '<span dir="rtl">a **b** c',
      );
      final RawHtmlInlineNode open = _token(inlines, '<span dir="rtl">');
      final DirectionScopeCloses closes = directionScopeCloses(
        inlines,
        resolveHtml: false,
      );
      expect(closes.closeOf(open), isNull);
      expect(closes.closeIndexOf(open), closes.flat.length);
    });

    // Mutation: an end tag closes only the innermost open element of its
    // tag, leaving the scopes opened after it open.
    test('an end tag closes every scope opened after its own element', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        '<bdi><span dir="ltr">a</bdi>b</span>',
      );
      final RawHtmlInlineNode bdi = _token(inlines, '<bdi>');
      final RawHtmlInlineNode span = _token(inlines, '<span dir="ltr">');
      final RawHtmlInlineNode bdiEnd = _token(inlines, '</bdi>');
      final DirectionScopeCloses closes = directionScopeCloses(
        inlines,
        resolveHtml: false,
      );
      expect(closes.closeOf(bdi), same(bdiEnd));
      expect(closes.closeOf(span), same(bdiEnd));
    });

    // Mutation: track only the elements that open a scope (the `</b>`
    // closes nothing and the scope runs to `</span>`).
    test('the end tag of an element with no scope closes the scopes opened '
        'inside it', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        'x <b><span dir="rtl">p</b> q</span> r',
      );
      final RawHtmlInlineNode span = _token(inlines, '<span dir="rtl">');
      expect(
        directionScopeCloses(inlines, resolveHtml: false).closeOf(span),
        same(_token(inlines, '</b>')),
      );
    });

    // Mutation: track only the elements that open a scope (the inner
    // `</span>` closes the scope).
    test('an element of the same tag with no dir takes its own end tag', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        '<span dir="rtl">a <span>b</span> c</span> d',
      );
      final RawHtmlInlineNode open = _token(inlines, '<span dir="rtl">');
      final List<RawHtmlInlineNode> ends = _tokens(
        inlines,
      ).where((RawHtmlInlineNode t) => t.html == '</span>').toList();
      expect(ends, hasLength(2));
      expect(
        directionScopeCloses(inlines, resolveHtml: false).closeOf(open),
        same(ends.last),
      );
    });

    test('the converter tokens pair the same way under resolveHtml', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        '<p>x <b dir="rtl">a</b> y</p>',
        options: const MarkdownOptions.github(),
      );
      final RawHtmlInlineNode open = _token(inlines, '<span dir="rtl">');
      final DirectionScopeCloses closes = directionScopeCloses(
        inlines,
        resolveHtml: true,
      );
      expect(closes.scopeOf(open)?.direction, HtmlDirection.rtl);
      expect(closes.closeOf(open), same(_token(inlines, '</span>')));
    });

    // Mutation: let an element that holds nothing open a scope.
    test('a paragraph with no scope pairs nothing', () {
      final List<MarkdownInlineNode> inlines = _inlines(
        'a <span>b</span> <b>c</b> <br dir="rtl"> <span dir="rtl"/> d',
      );
      expect(directionScopeCloses(inlines, resolveHtml: false).isEmpty, isTrue);
    });

    // Mutation: no cache (a second call computes a new result).
    test('the pairing is cached per inline list', () {
      final List<MarkdownInlineNode> inlines = _inlines('<bdi>a</bdi>');
      debugResetDirectionScopeClosesCalls();
      final DirectionScopeCloses first = directionScopeCloses(
        inlines,
        resolveHtml: false,
      );
      expect(directionScopeCloses(inlines, resolveHtml: false), same(first));
      expect(debugDirectionScopeClosesCalls, 2);
    });
  });
}
