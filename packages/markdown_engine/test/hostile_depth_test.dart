// Deeply nested HTML: the shapes the past-limit rule gives at the default
// HTML depth bounds.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart'
    show MarkdownBudgets, MarkdownGithubSurface;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        debugHtmlSkippedTagOf,
        htmlTagNameOf;
import 'package:test/test.dart';

/// The tree of [html] at the default bounds, under [profile] with the
/// builder row, tag filter and surface the view gives it.
HtmlTree _tree(String html, HtmlTokenProfile profile) {
  final bool html5 = profile == HtmlTokenProfile.html5;
  return buildHtmlTree(
    html,
    profile: profile,
    gfmTagFilter: html5,
    facts: html5 ? HtmlBuilderFacts.github : HtmlBuilderFacts.legacy,
    budgets: const MarkdownBudgets(),
    surface: html5 ? MarkdownGithubSurface.fileView : null,
  );
}

String _wrap(int n, String inner) => '${'<div>' * n}$inner${'</div>' * n}';

String _name(HtmlTree tree, int tagId) => htmlTagNameOf(tagId, tree.names);

/// The element [n] levels down [from], following the first child element
/// named [tag] at each level.
HtmlElement _nth(HtmlElement from, HtmlTree tree, String tag, int n) {
  HtmlElement at = from;
  for (int i = 0; i < n; i++) {
    at = at.children.whereType<HtmlElement>().firstWhere(
      (HtmlElement e) => _name(tree, e.tagId) == tag,
    );
  }
  return at;
}

/// How many [tag] elements nest from [from] down, following the first
/// child [tag] at each level.
int _levels(HtmlElement from, HtmlTree tree, String tag) {
  int n = 0;
  HtmlElement at = from;
  while (true) {
    final Iterable<HtmlElement> next = at.children
        .whereType<HtmlElement>()
        .where((HtmlElement e) => _name(tree, e.tagId) == tag);
    if (next.isEmpty) {
      return n;
    }
    at = next.first;
    n++;
  }
}

/// [element]'s children, one entry each: `<tag>` for an element, `"text"`
/// for a text, `[<tag>]` and `[</tag>]` for markers.
List<String> _kids(HtmlElement element, HtmlTree tree) => <String>[
  for (final HtmlNode node in element.children)
    switch (node) {
      HtmlElement() => '<${_name(tree, node.tagId)}>',
      HtmlText() => '"${node.text}"',
      _ => () {
        final marker = debugHtmlSkippedTagOf(node)!;
        final String name = _name(tree, marker.tagId);
        return marker.isEnd ? '[</$name>]' : '[<$name>]';
      }(),
    },
];

const List<HtmlTokenProfile> _profiles = <HtmlTokenProfile>[
  HtmlTokenProfile.html5,
  HtmlTokenProfile.legacy,
];

void main() {
  group('builder shapes', () {
    // Mutation: count the root toward the block bound (red: 32 quotes give
    // 31 levels).
    test('15, 32 and 40 nested blockquotes keep 15, 32 and 32 levels', () {
      for (final HtmlTokenProfile profile in _profiles) {
        for (final (int n, int levels) in <(int, int)>[
          (15, 15),
          (32, 32),
          (40, 32),
        ]) {
          final HtmlTree tree = _tree(
            '${'<blockquote>' * n}inner${'</blockquote>' * n}',
            profile,
          );
          expect(_levels(tree.root, tree, 'blockquote'), levels, reason: '$n');
          final HtmlElement deepest = _nth(
            tree.root,
            tree,
            'blockquote',
            levels,
          );
          expect(_kids(deepest, tree), <String>[
            ...List<String>.filled(n - levels, '[<blockquote>]'),
            '"inner"',
            ...List<String>.filled(n - levels, '[</blockquote>]'),
          ], reason: '$n');
        }
      }
    });

    // Mutation: drop the sticky rule so a skipped table's `tr` and `td`
    // open or are ignored by "in body" (red: no cell markers, the cell
    // texts joined).
    test('a 2x2 table opens inside 28 divs; inside 29 to 32 its parts are '
        'markers', () {
      const String table =
          '<table><tr><td>1</td><td>2</td></tr><tr><td>3</td><td>4</td></tr>'
          '</table>';
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree open = _tree(_wrap(28, table), profile);
        final HtmlElement real = _nth(
          _nth(open.root, open, 'div', 28),
          open,
          'table',
          1,
        );
        expect(_kids(_nth(real, open, 'tbody', 1), open), <String>[
          '<tr>',
          '<tr>',
        ]);
        for (final int n in <int>[29, 30, 31, 32]) {
          final HtmlTree tree = _tree(_wrap(n, table), profile);
          expect(_levels(tree.root, tree, 'div'), n);
          List<String> row(String a, String b) => <String>[
            '[<tr>]',
            '[<td>]',
            '"$a"',
            '[</td>]',
            '[<td>]',
            '"$b"',
            '[</td>]',
            '[</tr>]',
          ];
          expect(_kids(_nth(tree.root, tree, 'div', n), tree), <String>[
            '[<table>]',
            ...row('1', '2'),
            ...row('3', '4'),
            '[</table>]',
          ], reason: '$n');
        }
      }
    });

    // Mutation: drop the room rule for `ul` and `details` (k = 0) (red:
    // they open inside 31).
    test('a ul and a details open inside 30; inside 31 and 32 they are '
        'markers', () {
      const String list = '<ul><li>a</li><li>b</li><li>c</li></ul>';
      const String details = '<details><summary>s</summary>body</details>';
      for (final HtmlTokenProfile profile in _profiles) {
        for (final (String html, String tag) in <(String, String)>[
          (list, 'ul'),
          (details, 'details'),
        ]) {
          final HtmlTree open = _tree(_wrap(30, html), profile);
          expect(_kids(_nth(open.root, open, 'div', 30), open), <String>[
            '<$tag>',
          ]);
          for (final int n in <int>[31, 32]) {
            final HtmlTree tree = _tree(_wrap(n, html), profile);
            expect(
              _kids(_nth(tree.root, tree, 'div', n), tree),
              tag == 'ul'
                  ? <String>[
                      '[<ul>]',
                      for (final String item in <String>[
                        'a',
                        'b',
                        'c',
                      ]) ...<String>['[<li>]', '"$item"', '[</li>]'],
                      '[</ul>]',
                    ]
                  : <String>[
                      '[<details>]',
                      '[<summary>]',
                      '"s"',
                      '[</summary>]',
                      '"body"',
                      '[</details>]',
                    ],
              reason: '$tag $n',
            );
          }
        }
      }
    });

    // Mutation: `dl` k = 1 (red: inside 30 the `dl` opens).
    test('a dl, with and without div groups, opens inside 29', () {
      for (final HtmlTokenProfile profile in _profiles) {
        for (final String dl in <String>[
          '<dl><dt>t</dt><dd>d</dd></dl>',
          '<dl><div><dt>t</dt><dd>d</dd></div></dl>',
        ]) {
          final HtmlTree open = _tree(_wrap(29, dl), profile);
          expect(_kids(_nth(open.root, open, 'div', 29), open), <String>[
            '<dl>',
          ], reason: dl);
          final HtmlTree tree = _tree(_wrap(30, dl), profile);
          final List<String> kids = _kids(
            _nth(tree.root, tree, 'div', 30),
            tree,
          );
          expect(kids.first, '[<dl>]', reason: dl);
          expect(kids.last, '[</dl>]', reason: dl);
          expect(kids, containsAllInOrder(<String>['"t"', '"d"']), reason: dl);
        }
      }
    });

    // Mutation: drop the leaf rule (red: `pre` and `h2` past 32 are
    // markers).
    test('pre and h2 open inside 32 and 33 divs', () {
      for (final HtmlTokenProfile profile in _profiles) {
        for (final (String html, String tag, String text)
            in <(String, String, String)>[
              ('<pre>a\nb</pre>', 'pre', 'a\nb'),
              ('<h2>Heading</h2>', 'h2', 'Heading'),
            ]) {
          for (final int n in <int>[32, 33]) {
            final HtmlTree tree = _tree(_wrap(n, html), profile);
            final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
            expect(_kids(deep, tree), <String>[
              if (n == 33) '[<div>]',
              '<$tag>',
              if (n == 33) '[</div>]',
            ], reason: '$tag $n');
            expect(_kids(_nth(deep, tree, tag, 1), tree), <String>[
              '"$text"',
            ], reason: '$tag $n');
          }
        }
      }
    });

    // Mutation: count phrasing elements toward the block bound (red: the
    // `a` and the `b` are markers).
    test('<a href> and <b> keep their elements inside 32 divs', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          _wrap(32, '<a href="https://example.com/">link</a> <b>bold</b>'),
          profile,
        );
        expect(_kids(_nth(tree.root, tree, 'div', 32), tree), <String>[
          '<a>',
          '" "',
          '<b>',
        ]);
      }
    });

    // An element that leaves the stack from below its top (an `<a>` start
    // tag removes an open `a` the adoption agency could not reach) closes
    // the skipped entries whose content goes into it, so the content after
    // goes into an open element and the tree stays within the bounds.
    // The legacy tokenizer drops an `object` with its content, so the case
    // runs under the html5 profile. Mutation: leave those entries open
    // (red: the `a`s nest seven deep past the 63 `b`s, 70 phrasing
    // levels).
    test('an <a> that removes an <a> past a skipped <object> keeps the '
        'inline bound', () {
      final HtmlTree tree = _tree(
        '<div>${'<b>' * 63}<a href="x">'
        '${'<object><a href="y">' * 6}z',
        HtmlTokenProfile.html5,
      );
      final HtmlElement b63 = _nth(
        _nth(tree.root, tree, 'div', 1),
        tree,
        'b',
        63,
      );
      expect(_kids(b63, tree), List<String>.filled(7, '<a>'));
      for (int k = 0; k < 6; k++) {
        expect(_kids(b63.children[k] as HtmlElement, tree), <String>[
          '[<object>]',
          '[</object>]',
        ], reason: '$k');
      }
      expect(_kids(b63.children.last as HtmlElement, tree), <String>['"z"']);
    });

    // Only the fragment's own elements count: Markdown containers around
    // an HTML block never do. Mutation: start the block counter at 3 for
    // levels outside the fragment (red: the 30th `div` is a marker).
    test('a 30-deep div block builds 30 levels', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(_wrap(30, 'x'), profile);
        expect(_levels(tree.root, tree, 'div'), 30);
        expect(_kids(_nth(tree.root, tree, 'div', 30), tree), <String>['"x"']);
      }
    });
  });

  group('time past the bounds', () {
    /// The median of three timed builds of [html] at the default bounds,
    /// in microseconds, after one untimed build.
    int timed(String html) {
      _tree(html, HtmlTokenProfile.html5);
      final List<int> samples = <int>[];
      for (int run = 0; run < 3; run++) {
        final Stopwatch watch = Stopwatch()..start();
        _tree(html, HtmlTokenProfile.html5);
        samples.add(watch.elapsedMicroseconds);
      }
      samples.sort();
      return samples[1];
    }

    // n entries past a bound, then n tags that search the open entries:
    // each input costs within a small factor of an HTML control of the same
    // shape, measured in the same run, so a search that walks the skipped
    // entries (n squared) fails and a loaded machine slows both alike.
    const int n = 40000;
    late int control;
    setUpAll(() {
      control = timed(
        '${'<div>' * 33}${'<section><article>' * n}${'</zz>' * n}',
      );
    });

    void expectNearControl(String html, String reason) {
      expect(timed(html), lessThan(10 * control + 100000), reason: reason);
    }

    // Mutation: answer an end tag in foreign content by walking the stack
    // down to the nearest HTML entry (red: both inputs).
    test('end tags in SVG content past the inline bound', () {
      expectNearControl(
        '<svg>${'<g>' * n}${'</zz>' * n}',
        'nested <g>, unmatched end tags',
      );
      expectNearControl(
        '<p><svg>${'<g><path>' * n}${'x</zz>' * n}',
        '<g><path> pairs, text and unmatched end tags',
      );
    });

    // A skipped `select` past the inline bound, a removing `video` inside
    // it, and `optgroup` and `option` entries discarded inside that, each
    // its own run. Mutation: answer a select-scope check by walking the
    // skipped runs down to one that bounds select scope (red).
    test('select-scope checks past the inline bound', () {
      expectNearControl(
        '<div>${'<b>' * 64}<select><video>'
            '${'<optgroup><option>' * n}${'</select>' * n}',
        '</select> past alternating optgroup and option entries',
      );
    });
  });
}
