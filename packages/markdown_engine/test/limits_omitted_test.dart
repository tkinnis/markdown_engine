// What the HTML tree builder does with what lies past the HTML depth
// bounds: the past-limit rule's skipped entries on the one ordered stack,
// their markers, and the entries removed together with their content.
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

import 'support/html_tree_dump.dart';

/// The tree of [html] under [profile], with the builder row and tag filter
/// the view gives that profile ([gfmTagFilter] for the html5 one) and no
/// surface under the legacy profile.
HtmlTree _tree(
  String html, {
  required HtmlTokenProfile profile,
  MarkdownBudgets budgets = const MarkdownBudgets(),
  MarkdownGithubSurface surface = MarkdownGithubSurface.fileView,
  bool gfmTagFilter = true,
}) {
  final bool html5 = profile == HtmlTokenProfile.html5;
  return buildHtmlTree(
    html,
    profile: profile,
    gfmTagFilter: html5 && gfmTagFilter,
    facts: html5 ? HtmlBuilderFacts.github : HtmlBuilderFacts.legacy,
    budgets: budgets,
    surface: html5 ? surface : null,
    trackSpans: true,
  );
}

const List<HtmlTokenProfile> _profiles = <HtmlTokenProfile>[
  HtmlTokenProfile.html5,
  HtmlTokenProfile.legacy,
];

String _open(String tag, int n) => '<$tag>' * n;
String _close(String tag, int n) => '</$tag>' * n;

/// The element [n] levels down [from], following the first child element
/// named [tag] at each level.
HtmlElement _nth(HtmlElement from, HtmlTree tree, String tag, int n) {
  HtmlElement at = from;
  for (int i = 0; i < n; i++) {
    at = at.children.whereType<HtmlElement>().firstWhere(
      (HtmlElement e) => htmlTagNameOf(e.tagId, tree.names) == tag,
    );
  }
  return at;
}

/// [element]'s children, one entry each: `<tag>` for an element, `"text"`
/// for a text, `[<tag>]` and `[</tag>]` for markers.
List<String> _kids(HtmlElement element, HtmlTree tree) => <String>[
  for (final HtmlNode node in element.children)
    switch (node) {
      HtmlElement() => '<${htmlTagNameOf(node.tagId, tree.names)}>',
      HtmlText() => '"${node.text}"',
      _ => () {
        final marker = debugHtmlSkippedTagOf(node)!;
        final String name = htmlTagNameOf(marker.tagId, tree.names);
        return marker.isEnd ? '[</$name>]' : '[<$name>]';
      }(),
    },
];

/// Every text of [tree] in document order, joined by single spaces.
String _words(HtmlTree tree) {
  final List<String> texts = <String>[];
  void walk(HtmlElement element) {
    for (final HtmlNode node in element.children) {
      if (node is HtmlText) {
        texts.add(node.text);
      } else if (node is HtmlElement) {
        walk(node);
      }
    }
  }

  walk(tree.root);
  return texts
      .join(' ')
      .split(RegExp(r'\s+'))
      .where((String w) {
        return w.isNotEmpty;
      })
      .join(' ');
}

/// The elements whose children hold a marker with no partner: a start
/// marker no later end marker of its tag in the same children closes, or
/// an end marker that closes no start marker there.
List<String> _unbalanced(HtmlTree tree) {
  final List<String> problems = <String>[];
  void walk(HtmlElement element) {
    final List<int> open = <int>[];
    for (final HtmlNode node in element.children) {
      final marker = debugHtmlSkippedTagOf(node);
      if (marker != null) {
        if (!marker.isEnd) {
          open.add(marker.tagId);
        } else if (open.isEmpty || open.removeLast() != marker.tagId) {
          problems.add(
            'stray </${htmlTagNameOf(marker.tagId, tree.names)}> in '
            '<${htmlTagNameOf(element.tagId, tree.names)}>',
          );
        }
      } else if (node is HtmlElement) {
        walk(node);
      }
    }
    for (final int tagId in open) {
      problems.add(
        'unclosed <${htmlTagNameOf(tagId, tree.names)}> in '
        '<${htmlTagNameOf(element.tagId, tree.names)}>',
      );
    }
  }

  walk(tree.root);
  return problems;
}

/// The literal offsets of [node], a marker.
(int, int) _span(HtmlNode node) {
  final marker = debugHtmlSkippedTagOf(node)!;
  return (marker.literalStart, marker.literalEnd);
}

/// Whether some text of [tree] holds [word].
bool _holds(HtmlTree tree, String word) => _words(tree).contains(word);

void main() {
  group('past-limit rule, tree', () {
    // An outer real `<ul><li>` opened inside 30 `div`s fills the block
    // bound, so everything inside the outer item is past it.
    final String outer = '${_open('div', 30)}<ul><li>';
    const String outerEnd = '</li><li>outer2</li></ul>';

    // Mutations: per-name unordered counts in place of the ordered stack,
    // which find a skipped entry of the tag whatever stands between (red:
    // the outer list gains an item); a close rule that ignores skipped
    // entries (red: the inner `<li>` closes the outer real `li`).
    test('skipped lists close in order inside a real item', () {
      for (final HtmlTokenProfile profile in _profiles) {
        for (final (String inner, List<String> markers)
            in <(String, List<String>)>[
              (
                '<ul><li>a<li>b</ul>',
                <String>[
                  '[<ul>]',
                  '[<li>]',
                  '"a"',
                  '[</li>]',
                  '[<li>]',
                  '"b"',
                  '[</li>]',
                  '[</ul>]',
                ],
              ),
              (
                '<ul><li>a<ul><li>b</li></ul></li></ul>',
                <String>[
                  '[<ul>]',
                  '[<li>]',
                  '"a"',
                  '[<ul>]',
                  '[<li>]',
                  '"b"',
                  '[</li>]',
                  '[</ul>]',
                  '[</li>]',
                  '[</ul>]',
                ],
              ),
            ]) {
          final HtmlTree tree = _tree(
            '$outer$inner$outerEnd${_close('div', 30)}',
            profile: profile,
          );
          final HtmlElement ul = _nth(
            _nth(tree.root, tree, 'div', 30),
            tree,
            'ul',
            1,
          );
          expect(_kids(ul, tree), <String>['<li>', '<li>'], reason: inner);
          final HtmlElement first = _nth(ul, tree, 'li', 1);
          expect(_kids(first, tree), markers, reason: inner);
          expect(_words(tree), contains('a b outer2'), reason: inner);
          expect(_unbalanced(tree), isEmpty, reason: inner);
        }
      }
    });

    // Mutation: clear skipped entries only at the fragment end (red: the
    // skipped `div`s and `td` stay open across the `<tr>`, so `x` follows
    // the first cell's markers and the end markers come after it).
    test('a <tr> after deep content in a cell closes the cell', () {
      for (final HtmlTokenProfile profile in _profiles) {
        // The table and its parts past the bound, inside the outer item.
        final HtmlTree skipped = _tree(
          '$outer<table><tr><td>${_open('div', 32)}<tr><td>x</table>'
          '$outerEnd${_close('div', 30)}',
          profile: profile,
        );
        final HtmlElement item = _nth(
          _nth(_nth(skipped.root, skipped, 'div', 30), skipped, 'ul', 1),
          skipped,
          'li',
          1,
        );
        expect(_kids(item, skipped), <String>[
          '[<table>]',
          '[<tr>]',
          '[<td>]',
          ...List<String>.filled(32, '[<div>]'),
          ...List<String>.filled(32, '[</div>]'),
          '[</td>]',
          '[</tr>]',
          '[<tr>]',
          '[<td>]',
          '"x"',
          '[</td>]',
          '[</tr>]',
          '[</table>]',
        ]);
        expect(_unbalanced(skipped), isEmpty);

        // A real table whose cell holds 28 real and 4 skipped `div`s: the
        // `<tr>` closes the skipped entries, then the cell, and `x` is in a
        // new real row.
        final HtmlTree real = _tree(
          '<table><tr><td>${_open('div', 32)}<tr><td>x</table>',
          profile: profile,
        );
        final HtmlElement body = _nth(
          _nth(real.root, real, 'table', 1),
          real,
          'tbody',
          1,
        );
        expect(_kids(body, real), <String>['<tr>', '<tr>']);
        final HtmlElement cell = _nth(_nth(body, real, 'tr', 1), real, 'td', 1);
        expect(_kids(_nth(cell, real, 'div', 28), real), <String>[
          ...List<String>.filled(4, '[<div>]'),
          ...List<String>.filled(4, '[</div>]'),
        ]);
        final HtmlElement second = body.children[1] as HtmlElement;
        expect(_kids(_nth(second, real, 'td', 1), real), <String>['"x"']);
        expect(_unbalanced(real), isEmpty);
      }
    });

    // Mutations: push the skipped entry above the open phrasing element
    // (red: the adoption agency pops it, `</div>` closes the 32nd `div` and
    // `z` lands one level up); reconstruct no formatting element above the
    // skipped entry (red: `x` is not in a `b`).
    test('a real <b> before a skipped <div>', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<b><div>x</b>y</div>z${_close('div', 32)}',
          profile: profile,
        );
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<b>',
          '[<div>]',
          '<b>',
          '"y"',
          '[</div>]',
          '"z"',
        ]);
        expect(_kids(deep.children[0] as HtmlElement, tree), isEmpty);
        expect(_kids(deep.children[2] as HtmlElement, tree), <String>['"x"']);
        expect(_words(tree), 'x y z');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutation: push the skipped entry above the open phrasing element
    // (red: the markers land in the `span`).
    test('a real <span dir="rtl"> before a skipped <div>', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<span dir="rtl"><div>x</div>y</span>'
          '${_close('div', 32)}',
          profile: profile,
        );
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<span>',
          '[<div>]',
          '"x"',
          '[</div>]',
          '"y"',
        ]);
        expect(_kids(deep.children.first as HtmlElement, tree), isEmpty);
        expect(_words(tree), 'x y');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutations: pop only real phrasing elements before a skipped block tag
    // (red: the skipped `span` stays above the 64th `b` and the `div`'s
    // markers land inside it); pop a skipped entry without its end marker
    // (red: the `span`'s start marker has no partner); write a marker for
    // an end tag that matches no open entry (red: a stray `</span>`).
    test('a skipped <span> before a skipped <div> at both bounds', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final String html =
            '${_open('div', 32)}${_open('b', 64)}'
            '<span><div>x</div>y</span>z'
            '${_close('b', 64)}${_close('div', 32)}';
        final HtmlTree tree = _tree(html, profile: profile);
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<b>',
          '[<div>]',
          '<b>',
          '[</div>]',
          '<b>',
        ]);
        final HtmlElement first = _nth(deep, tree, 'b', 64);
        expect(_kids(first, tree), <String>['[<span>]', '[</span>]']);
        final int divAt = html.indexOf('<span><div>') + '<span>'.length;
        expect(_span(first.children.last), (divAt, divAt));
        // The `b`s reconstructed above the skipped `div` and after it: the
        // list of active formatting elements holds three entries of one tag
        // with the same attributes (Noah's Ark), so three are rebuilt.
        HtmlElement chain(int child) {
          HtmlElement at = deep.children[child] as HtmlElement;
          for (int i = 1; i < 3; i++) {
            expect(_kids(at, tree), <String>['<b>']);
            at = at.children.single as HtmlElement;
          }
          return at;
        }

        expect(_kids(chain(2), tree), <String>['"x"']);
        expect(_kids(chain(4), tree), <String>['"yz"']);
        expect(_words(tree), 'x yz');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // The adoption agency's common ancestor is the skipped entry below a
    // formatting element reconstructed above it: the furthest block goes
    // where the entry's content goes. Mutation: append the furthest block
    // to the skipped entry itself (red: the `p`, `y` and `z` leave the
    // tree).
    test('a furthest block moves out to where a skipped entry\'s content '
        'goes', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<b><div>x<p>y</b>z</p></div>${_close('div', 32)}',
          profile: profile,
        );
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<b>',
          '[<div>]',
          '<b>',
          '<p>',
          '[</div>]',
        ]);
        final HtmlElement p = deep.children[3] as HtmlElement;
        expect(_kids(p, tree), <String>['<b>', '"z"']);
        expect(_kids(p.children.first as HtmlElement, tree), <String>['"y"']);
        expect(_words(tree), 'x y z');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutations: as the case before; every phrasing element is skipped
    // here.
    test('an inline bound of 0 skips every phrasing element', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<span><div>x</div>y</span>${_close('div', 32)}',
          profile: profile,
          budgets: const MarkdownBudgets(maxHtmlInlineDepth: 0),
        );
        expect(_kids(_nth(tree.root, tree, 'div', 32), tree), <String>[
          '[<span>]',
          '[</span>]',
          '[<div>]',
          '"x"',
          '[</div>]',
          '"y"',
        ]);
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Under the legacy profile `/>` makes an element that is not void hold
    // nothing, and a skipped entry in its place as well, wherever the bound
    // falls; under the html5 profile the `/>` is ignored. Mutation: close a
    // skipped entry written with `/>` only where "in body" inserts it,
    // which no start tag inside a skipped region reaches (red: inside the
    // skipped `section` the `div`'s markers enclose `x`).
    test('a skipped entry written with /> holds nothing under the legacy '
        'profile', () {
      const MarkdownBudgets one = MarkdownBudgets(maxHtmlBlockDepth: 1);
      for (final HtmlTokenProfile profile in _profiles) {
        final bool legacy = profile == HtmlTokenProfile.legacy;
        const String html = '<div><section><div/>x</section></div>';
        final HtmlTree tree = _tree(html, profile: profile, budgets: one);
        final HtmlElement div = _nth(tree.root, tree, 'div', 1);
        expect(
          _kids(div, tree),
          legacy
              ? <String>[
                  '[<section>]',
                  '[<div>]',
                  '[</div>]',
                  '"x"',
                  '[</section>]',
                ]
              : <String>[
                  '[<section>]',
                  '[<div>]',
                  '"x"',
                  '[</div>]',
                  '[</section>]',
                ],
          reason: '$profile',
        );
        if (legacy) {
          final int end = html.indexOf('x');
          expect(_span(div.children[2]), (end, end));
        }
        expect(_unbalanced(tree), isEmpty, reason: '$profile');

        // The same tag at the first skipped level, and inside the bound.
        final HtmlTree first = _tree(
          '<div><div/>x</div>',
          profile: profile,
          budgets: one,
        );
        expect(
          _kids(_nth(first.root, first, 'div', 1), first),
          legacy
              ? <String>['[<div>]', '[</div>]', '"x"']
              : <String>['[<div>]', '"x"', '[</div>]'],
          reason: '$profile',
        );
        final HtmlTree inside = _tree('<div><div/>x</div>', profile: profile);
        expect(
          _kids(_nth(inside.root, inside, 'div', 1), inside),
          legacy ? <String>['<div>', '"x"'] : <String>['<div>'],
          reason: '$profile',
        );
      }
    });

    // An SVG `foreignObject` past the inline bound bounds scope as its
    // element would: the `<div>` at it closes no `p` below the `svg`, and
    // opens where the entry's content goes. Under the legacy profile the
    // tokenizer drops the `svg` with its content. Mutation: let no skipped
    // SVG or MathML entry bound a scope (red: the `<div>` closes the `p`
    // and the `div` leaves the `svg`).
    test('a skipped SVG scope boundary bounds scope', () {
      // 63 `b`s leave the inline bound room for the `svg` alone.
      final String html =
          '<p>${_open('b', 63)}'
          '<svg><foreignObject><div>x</div></foreignObject></svg>y</p>';
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(html, profile: profile);
        expect(_kids(tree.root, tree), <String>['<p>']);
        final HtmlElement b63 = _nth(
          _nth(tree.root, tree, 'p', 1),
          tree,
          'b',
          63,
        );
        if (profile == HtmlTokenProfile.legacy) {
          expect(_kids(b63, tree), <String>['"y"']);
          continue;
        }
        expect(_kids(b63, tree), <String>['<svg>', '"y"']);
        final HtmlElement svg = b63.children.first as HtmlElement;
        expect(_kids(svg, tree), <String>[
          '[<foreignObject>]',
          '<div>',
          '[</foreignObject>]',
        ]);
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // An end tag in SVG content matches the SVG entries above the nearest
    // HTML entry and no others, as HTML5's walk down the stack stops there:
    // `</g>` in the inner `svg` passes the skipped `i` and is ignored.
    // Mutation: match a skipped SVG entry of the end tag's name wherever it
    // stands (red: `</g>` closes the inner `svg`, the `i`, the
    // `foreignObject` and the `g`, and `x` follows their end markers).
    test('an end tag in SVG content stops at the nearest HTML entry', () {
      final String html =
          '<div>${_open('b', 63)}'
          '<svg><g><foreignObject><i><svg></g>x</svg>y';
      final HtmlTree tree = _tree(html, profile: HtmlTokenProfile.html5);
      final HtmlElement b63 = _nth(
        _nth(tree.root, tree, 'div', 1),
        tree,
        'b',
        63,
      );
      final HtmlElement svg = b63.children.single as HtmlElement;
      expect(_kids(svg, tree), <String>[
        '[<g>]',
        '[<foreignObject>]',
        '[<i>]',
        '[<svg>]',
        '"x"',
        '[</svg>]',
        '"y"',
        '[</i>]',
        '[</foreignObject>]',
        '[</g>]',
      ]);
      expect(_unbalanced(tree), isEmpty);
    });

    // Mutation: pop a skipped entry without its end marker (red: the
    // `section` has no end marker).
    test('an entry open at the fragment end closes there', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final String html = '${_open('div', 32)}<section>a';
        final HtmlTree tree = _tree(html, profile: profile);
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '[<section>]',
          '"a"',
          '[</section>]',
        ]);
        expect(_span(deep.children.last), (html.length, html.length));
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // X past a bound, whichever way the element model classes it: inside
    // `<div><div><b><i>` under block and inline bounds of 1, and after 32
    // `div`s and 64 `<b>` at the defaults.
    const MarkdownBudgets ones = MarkdownBudgets(
      maxHtmlBlockDepth: 1,
      maxHtmlInlineDepth: 1,
    );
    String small(String x) =>
        '<div><div><b><i>$x</i></b></div></div><p>after</p>';
    String deep(String x) =>
        '${_open('div', 32)}${_open('b', 64)}$x'
        '${_close('b', 64)}${_close('div', 32)}<p>after</p>';
    final List<(String, MarkdownBudgets, String Function(String))> places =
        <(String, MarkdownBudgets, String Function(String))>[
          ('bounds of 1', ones, small),
          ('the defaults', const MarkdownBudgets(), deep),
        ];

    // Mutations: treat a removing tag past a bound like any skipped tag
    // (red: a marker and `secret`); read the predicate without the surface
    // (red: the `fileView` video keeps `secret`, or the `comment` one
    // loses it); skip the tokenizer state for a skipped `script` (red:
    // `</div>` in its body pops the skipped and real `div`s, and `secret`
    // is kept); discard tags inside a removing entry without pushing them
    // (red: the inner `</video>` closes the outer one and `secret` is
    // kept); let an end tag inside a removing entry imply its element (red:
    // `</p>` and `</br>` create a `p` and a `br` there, and the build
    // throws placing them in the entry); read the predicate for HTML
    // elements alone (red: an SVG `title`, `script` or `style` keeps
    // `secret`).
    test('entries removed together with their content past a bound', () {
      for (final (
            String where,
            MarkdownBudgets budgets,
            String Function(String) at,
          )
          in places) {
        // The axis: a non-removing tag in X's place is a skipped entry.
        final HtmlTree control = _tree(
          at('<span>secret</span>'),
          profile: HtmlTokenProfile.html5,
          budgets: budgets,
        );
        expect(
          dumpHtmlTree(control),
          contains('[skipped <span>]'),
          reason: where,
        );
        expect(_holds(control, 'secret'), isTrue, reason: where);

        for (final String name in <String>['iframe', 'script']) {
          for (final String body in <String>['secret', '</div></b>secret']) {
            final String input = at('<$name>$body</$name>');
            final HtmlTree html5 = _tree(
              input,
              profile: HtmlTokenProfile.html5,
              budgets: budgets,
              gfmTagFilter: false,
            );
            final String dump = dumpHtmlTree(html5);
            expect(_holds(html5, 'secret'), isFalse, reason: '$where $name');
            expect(dump, isNot(contains('<$name>')), reason: '$where $name');
            expect(
              dump,
              dumpHtmlTree(
                _tree(
                  at(''),
                  profile: HtmlTokenProfile.html5,
                  budgets: budgets,
                ),
              ),
              reason: '$where $name $body: nothing of X is left',
            );
            expect(_words(html5), 'after', reason: '$where $name');
            expect(
              _kids(html5.root, html5).last,
              '<p>',
              reason: '$where $name: after is in the outermost context',
            );
            // The legacy tokenizer drops the element with its content.
            final HtmlTree legacy = _tree(
              input,
              profile: HtmlTokenProfile.legacy,
              budgets: budgets,
            );
            expect(_holds(legacy, 'secret'), isFalse, reason: '$where $name');
            expect(_words(legacy), 'after', reason: '$where $name');
          }
          // Inside the bounds the element is created, for the sanitizer.
          expect(
            dumpHtmlTree(
              _tree(
                at('<$name>secret</$name>'),
                profile: HtmlTokenProfile.html5,
                budgets: const MarkdownBudgets(
                  maxHtmlBlockDepth: 1 << 20,
                  maxHtmlInlineDepth: 1 << 20,
                ),
                gfmTagFilter: false,
              ),
            ),
            contains('<$name>'),
            reason: where,
          );
        }

        const String video = '<video src="https://example.com/v.mp4">';
        for (final String x in <String>[
          '${video}secret</video>',
          '$video<video></video>secret</video>',
        ]) {
          final HtmlTree fileView = _tree(
            at(x),
            profile: HtmlTokenProfile.html5,
            budgets: budgets,
          );
          expect(_holds(fileView, 'secret'), isFalse, reason: '$where $x');
          expect(dumpHtmlTree(fileView), isNot(contains('video')));
          expect(_words(fileView), 'after', reason: '$where $x');
          for (final HtmlTree kept in <HtmlTree>[
            _tree(
              at(x),
              profile: HtmlTokenProfile.html5,
              budgets: budgets,
              surface: MarkdownGithubSurface.comment,
            ),
            _tree(at(x), profile: HtmlTokenProfile.legacy, budgets: budgets),
          ]) {
            expect(
              dumpHtmlTree(kept),
              matches(
                RegExp(
                  r'\[skipped <video>\]\n\| +src="https://example\.com/v\.mp4"',
                ),
              ),
              reason: '$where $x',
            );
            expect(_words(kept), 'secret after', reason: '$where $x');
            expect(_unbalanced(kept), isEmpty, reason: '$where $x');
          }
        }

        // An end tag that implies its element where none is open implies
        // none inside a removing entry.
        final String nothing = dumpHtmlTree(
          _tree(at(''), profile: HtmlTokenProfile.html5, budgets: budgets),
        );
        for (final String end in <String>['</p>', '</br>']) {
          final HtmlTree tree = _tree(
            at('$video${end}secret</video>'),
            profile: HtmlTokenProfile.html5,
            budgets: budgets,
          );
          expect(dumpHtmlTree(tree), nothing, reason: '$where $end');
          expect(_words(tree), 'after', reason: '$where $end');
        }

        // The predicate names an element in any namespace: an SVG element
        // named like a member is removed with its content as well.
        for (final String name in <String>['title', 'script', 'style']) {
          final HtmlTree tree = _tree(
            at('<svg><$name>secret</$name></svg>'),
            profile: HtmlTokenProfile.html5,
            budgets: budgets,
            gfmTagFilter: false,
          );
          expect(_holds(tree, 'secret'), isFalse, reason: '$where svg $name');
          expect(_words(tree), 'after', reason: '$where svg $name');
          expect(_unbalanced(tree), isEmpty, reason: '$where svg $name');
        }
      }
    });

    // Mutation: put `template` in the removing set (red: its row loses
    // `secret`).
    test('template, select and audio past a bound keep their content', () {
      for (final (
            String where,
            MarkdownBudgets budgets,
            String Function(String) at,
          )
          in places) {
        for (final String name in <String>['template', 'select', 'audio']) {
          for (final MarkdownGithubSurface surface
              in MarkdownGithubSurface.values) {
            final HtmlTree tree = _tree(
              at('<$name>secret</$name>'),
              profile: HtmlTokenProfile.html5,
              budgets: budgets,
              surface: surface,
              gfmTagFilter: false,
            );
            final String dump = dumpHtmlTree(tree);
            expect(dump, contains('[skipped <$name>]'), reason: '$where $name');
            expect(
              dump,
              contains('[skipped </$name>]'),
              reason: '$where $name',
            );
            expect(_words(tree), 'secret after', reason: '$where $name');
            expect(_unbalanced(tree), isEmpty, reason: '$where $name');
          }
          // The legacy tokenizer drops `template` and `select` with their
          // content, and keeps `audio`.
          final HtmlTree legacy = _tree(
            at('<$name>secret</$name>'),
            profile: HtmlTokenProfile.legacy,
            budgets: budgets,
          );
          expect(
            _words(legacy),
            name == 'audio' ? 'secret after' : 'after',
            reason: '$where $name',
          );
        }
      }
    });
  });
}
