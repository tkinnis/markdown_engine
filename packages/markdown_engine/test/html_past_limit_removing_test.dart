// Elements removed together with their content, past the HTML depth bounds
// and inside them: the tree builder's removing entries and the sanitizer
// read one predicate, so the resolved tree of an element past a bound holds
// what the sanitizer leaves of it inside the bounds.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart'
    show MarkdownHtmlTagSet, MarkdownOptions;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTree,
        debugHtmlSkippedTagOf,
        htmlTagNameOf,
        resolveHtmlTree;
import 'package:test/test.dart';

import 'support/html_tree_dump.dart';

/// The tag filter off and the engine tag set: the GFM tag filter's names
/// reach the builder, and `table` and its parts stay.
const MarkdownOptions _unfiltered = MarkdownOptions(
  resolveHtml: true,
  gfmTagFilter: false,
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

/// [x] past both depth bounds of the default budgets: under 32 `div`s and
/// 64 `span`s, so a block tag is past the block bound and a phrasing tag
/// past the inline bound.
String _past(String x) =>
    '${'<div>' * 32}${'<span>' * 64}$x${'</span>' * 64}${'</div>' * 32}';

/// [x] inside the bounds, in the same kinds of element.
String _inside(String x) => '<div><span>$x</span></div>';

/// The texts of [tree], joined in document order.
String _text(HtmlTree tree) {
  final StringBuffer out = StringBuffer();
  void walk(List<HtmlNode> nodes) {
    for (final HtmlNode node in nodes) {
      if (node is HtmlText) {
        out.write(node.text);
      } else if (node is HtmlElement) {
        walk(node.children);
      }
    }
  }

  walk(tree.root.children);
  return out.toString();
}

/// The texts, elements and markers of [nodes], in document order.
List<String> _sequence(List<HtmlNode> nodes, HtmlTree tree) => <String>[
  for (final HtmlNode node in nodes)
    switch (node) {
      HtmlText() => node.text,
      HtmlElement() => '<${htmlTagNameOf(node.tagId, tree.names)}>',
      _ => () {
        final marker = debugHtmlSkippedTagOf(node)!;
        final String name = htmlTagNameOf(marker.tagId, tree.names);
        final String attrs = <String>[
          for (final a in marker.attrs) ' ${a.name}="${a.value}"',
        ].join();
        return marker.isEnd ? '[</$name>]' : '[<$name$attrs>]';
      }(),
    },
];

/// The element [n] levels down from the root, following the first child
/// element at each level.
HtmlElement _down(HtmlTree tree, int n) {
  HtmlElement at = tree.root;
  for (int i = 0; i < n; i++) {
    at = at.children.whereType<HtmlElement>().first;
  }
  return at;
}

void main() {
  group('past a bound, as the sanitizer removes inside it', () {
    // Mutations: let the builder read `_isDangerousTag` for its removing
    // entries (the `select` row loses `secret` past the bound, where the
    // sanitizer unwraps it inside); let a removing entry take a nested
    // start tag without pushing it (the inner `</video>` ends the outer
    // one and `secret` stays).
    for (final String name in <String>['iframe', 'script']) {
      test('$name loses its content', () {
        final String x = '<$name>secret</$name>after';
        final HtmlTree past = resolveHtmlTree(_past(x), _unfiltered);
        final HtmlTree inside = resolveHtmlTree(_inside(x), _unfiltered);
        expect(_text(past), _text(inside));
        expect(_text(past), 'after');
      });
    }

    for (final String name in <String>['template', 'select']) {
      test('$name keeps its content, as inside the bounds', () {
        final String x = '<$name>secret</$name> after';
        final HtmlTree past = resolveHtmlTree(_past(x), _unfiltered);
        final HtmlTree inside = resolveHtmlTree(_inside(x), _unfiltered);
        expect(_text(past), _text(inside));
        expect(_text(past), 'secret after');
      });
    }

    test('github: video loses its content', () {
      const MarkdownOptions options = MarkdownOptions.github();
      const String x =
          '<video src="https://example.com/v.mp4">secret</video>after';
      expect(_text(resolveHtmlTree(_past(x), options)), 'after');
      expect(_text(resolveHtmlTree(_inside(x), options)), 'after');
    });

    test('github: a video inside a video past the bound', () {
      expect(
        _text(
          resolveHtmlTree(
            _past('<video><video></video>secret</video>after'),
            const MarkdownOptions.github(),
          ),
        ),
        'after',
      );
    });
  });

  group('a removing entry keeps its tokenizer state', () {
    // Mutation: take a start tag past a bound without the tokenizer state
    // its tag sets (the second body is markup: its `</div>` and `</span>`
    // close elements outside the script and `secret` is kept). Read as
    // markup, the first body's `</div>` is an attribute of a `b)` start
    // tag, so that row holds under the mutation too.
    for (final String body in <String>[
      'if (a<b) </div>',
      '</div></span>secret',
    ]) {
      test('a script body past the bound pops nothing: $body', () {
        final HtmlTree tree = resolveHtmlTree(
          _past('<script>$body</script>after'),
          _unfiltered,
        );
        expect(
          dumpHtmlTree(tree),
          dumpHtmlTree(resolveHtmlTree(_past('after'), _unfiltered)),
        );
      });
    }
  });

  group('the comment view keeps a video past the bound', () {
    // Mutation: read the surface from the tag set (both presets use
    // GitHub's tag set, so the comment view removes the `video` and its
    // text).
    test('its markers and its fallback text', () {
      final HtmlTree tree = resolveHtmlTree(
        _past(
          '<video src="https://example.com/v.mp4" '
          'poster="https://example.com/p.png">fallback</video>',
        ),
        const MarkdownOptions.githubComment(),
      );
      expect(_sequence(_down(tree, 96).children, tree), <String>[
        '[<video src="https://example.com/v.mp4">]',
        'fallback',
        '[</video>]',
      ]);
    });
  });

  group('markers interleaved with content', () {
    // Mutation: append a kept marker after its element's other children,
    // a side list (the markers leave their places among `a`, `p` and `b`).
    test('cells past the block bound keep document order', () {
      final HtmlTree tree = resolveHtmlTree(
        '${'<div>' * 32}<table><tr><td>a</td><td><p>p</p>b</td></tr>'
        '</table>${'</div>' * 32}',
        _unfiltered,
      );
      expect(_sequence(_down(tree, 32).children, tree), <String>[
        '[<table>]',
        '[<tr>]',
        '[<td>]',
        'a',
        '[</td>]',
        '[<td>]',
        '<p>',
        'b',
        '[</td>]',
        '[</tr>]',
        '[</table>]',
      ]);
    });
  });
}
