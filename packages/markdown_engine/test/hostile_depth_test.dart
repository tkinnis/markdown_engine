// Deeply nested HTML: the shapes the past-limit rule gives at the default
// HTML depth bounds, and the walkers that finish on the deepest AST those
// bounds allow.
//
// Each test names the mutation that fails it.
import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart' show childBlockListsOf;
import 'package:markdown_engine/src/document.dart' show documentMarkdownLayer;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        countHtmlTreeBuilderStackVisits,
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

/// The deepest nesting of [blocks]: one level per block, per resolved HTML
/// block and per inline element, walked with an explicit stack so that the
/// count itself never runs out of stack.
int _astDepth(List<MarkdownBlockNode> blocks) {
  int deepest = 0;
  final List<(Object, int)> pending = <(Object, int)>[
    for (final MarkdownBlockNode block in blocks) (block, 1),
  ];
  while (pending.isNotEmpty) {
    final (Object node, int depth) = pending.removeLast();
    if (depth > deepest) {
      deepest = depth;
    }
    switch (node) {
      case HtmlBlockNode():
        for (final MarkdownBlockNode child in node.resolvedBlocks) {
          pending.add((child, depth + 1));
        }
      case ParagraphNode():
        for (final MarkdownInlineNode child in node.children) {
          pending.add((child, depth + 1));
        }
      case HeadingNode():
        for (final MarkdownInlineNode child in node.children) {
          pending.add((child, depth + 1));
        }
      case MarkdownBlockNode():
        for (final List<MarkdownBlockNode> list in childBlockListsOf(node)) {
          for (final MarkdownBlockNode child in list) {
            pending.add((child, depth + 1));
          }
        }
      case MarkdownInlineNode():
        final List<MarkdownInlineNode> children = switch (node) {
          StrongNode() => node.children,
          EmphasisNode() => node.children,
          StrikethroughNode() => node.children,
          HighlightNode() => node.children,
          SubscriptNode() => node.children,
          SuperscriptNode() => node.children,
          LinkNode() => node.children,
          ImageNode() => node.children,
          AbbrInlineNode() => node.children,
          KbdInlineNode() => node.children,
          AnchorInlineNode() => node.children,
          _ => const <MarkdownInlineNode>[],
        };
        for (final MarkdownInlineNode child in children) {
          pending.add((child, depth + 1));
        }
    }
  }
  return deepest;
}

/// Runs every document walker over the parse of [source] under [options]
/// and returns the deepest nesting of its AST and how many HTML blocks it
/// holds at any depth.
(int, int) _walkEverything(String source, MarkdownOptions options) {
  final MarkdownDocument doc = const MarkdownEngine().parse(
    source,
    options: options,
  );
  doc.toHtml();
  doc.toPlainText(style: MarkdownTextStyle.rendered);
  doc.toPlainText(style: MarkdownTextStyle.source);
  doc.toJson();
  doc.outline;
  doc.remoteImageAddresses;
  for (final MarkdownBlockNode block in doc.blocks) {
    doc.renderedTextOf(block);
  }
  // The HTML block is one of the Markdown layer, which the document stream
  // folds into the blocks under `resolveHtml`.
  int htmlBlocks = 0;
  List<MarkdownBlockNode> level = documentMarkdownLayer(doc);
  while (level.isNotEmpty) {
    final MarkdownBlockNode first = level.first;
    if (first is HtmlBlockNode) {
      htmlBlocks++;
    }
    level = <MarkdownBlockNode>[
      for (final List<MarkdownBlockNode> list in childBlockListsOf(first))
        ...list,
    ];
  }
  return (_astDepth(doc.blocks), htmlBlocks);
}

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

  group('stack visits past the bounds', () {
    // 32 `div`s fill the block bound; the `table`, its row and cell, and
    // 10,000 `<section><article>` pairs are skipped runs, and each of the
    // 30,000 `</div>` checks for a `div` in scope past them. The builder's
    // searches read the real elements and the indexes of the skipped runs,
    // never the runs between, so the entries they read stay within a
    // constant per token.
    // Mutation: answer a scope check by walking the skipped runs down from
    // the top (red: each `</div>` reads 20,000 runs).
    test('the builder reads a constant number of stack entries per token', () {
      const int pairs = 10000;
      final String html =
          '${'<div>' * 32}<table><tr><td>'
          '${'<section><article>' * pairs}${'</div>' * 30000}x';
      final int tokens = '<'.allMatches(html).length + 1;
      for (final HtmlTokenProfile profile in _profiles) {
        final (HtmlTree tree, int visits) = countHtmlTreeBuilderStackVisits(
          () => _tree(html, profile),
        );
        // The guard on the axis: every run is open when the end tags come,
        // so the deepest `div` holds the start markers, then `x`, then the
        // end markers the fragment end writes.
        final List<String> kids = _kids(_nth(tree.root, tree, 'div', 32), tree);
        expect(kids, hasLength(2 * (3 + 2 * pairs) + 1), reason: '$profile');
        expect(kids.take(3), <String>['[<table>]', '[<tr>]', '[<td>]']);
        expect(kids[3 + 2 * pairs], '"x"', reason: '$profile');
        expect(visits, greaterThan(tokens), reason: '$profile');
        expect(
          visits,
          lessThan(
            tokens *
                (MarkdownBudgets.defaultMaxHtmlBlockDepth +
                    MarkdownBudgets.defaultMaxHtmlInlineDepth),
          ),
          reason: '$profile: $visits entries read for $tokens tokens',
        );
      }
    });
  });

  group('walkers at the deepest AST', () {
    // The deepest Markdown nesting the parse allows (64 quotes, and 22
    // quotes around 21 lists), holding the deepest HTML the builder allows
    // and far more: 45,000 `div`s and 10,000 `<b>`, and a table, 10,000
    // `<section><article>` pairs and 30,000 `</div>` after 32 `div`s. Each
    // AST nests at most the three bounds plus a constant, and every walker
    // finishes on a background isolate.
    // Mutation: open every element past the bounds (red: the AST nests one
    // level per element, past the bound, or a walker runs out of stack).
    test('every walker finishes on the deepest AST the bounds allow', () async {
      const MarkdownBudgets bounds = MarkdownBudgets();
      const int bound =
          MarkdownBudgets.defaultMaxNestingDepth +
          MarkdownBudgets.defaultMaxHtmlBlockDepth +
          MarkdownBudgets.defaultMaxHtmlInlineDepth +
          8;
      final List<(String, int, int)> results = await Isolate.run(() {
        final List<String> containers = <String>[
          '> ' * bounds.maxNestingDepth,
          '${'> - ' * 21}> ',
        ];
        final List<String> html = <String>[
          '${'<div>' * 45000}${'<b>' * 10000}deep',
          '${'<div>' * 32}<table><tr><td>'
              '${'<section><article>' * 10000}${'</div>' * 30000}x',
        ];
        return <(String, int, int)>[
          for (final MarkdownOptions options in const <MarkdownOptions>[
            MarkdownOptions(),
            MarkdownOptions.github(),
          ])
            for (int c = 0; c < containers.length; c++)
              for (int h = 0; h < html.length; h++)
                switch (_walkEverything(
                  '${containers[c]}${html[h]}\n',
                  options,
                )) {
                  (final int depth, final int htmlBlocks) => (
                    'containers $c, html $h, resolveHtml '
                        '${options.resolveHtml}',
                    depth,
                    htmlBlocks,
                  ),
                },
        ];
      });
      expect(results, hasLength(8));
      for (final (String name, int depth, int htmlBlocks) in results) {
        // The guard on the axis: the HTML block sits inside the deepest
        // Markdown nesting and nests below it.
        expect(htmlBlocks, 1, reason: name);
        expect(depth, greaterThan(bounds.maxNestingDepth), reason: name);
        expect(depth, lessThanOrEqualTo(bound), reason: name);
      }
    });
  });
}
