// The resolved-HTML pipeline's filters on the tree: the sanitizer (unwrap,
// remove with content, the per-surface `<video>`, attributes and URLs, the
// markers of tags met past an HTML depth bound), the second pass it makes
// needed, and the paragraph a top-level image takes.
//
// Expected trees are GitHub's renderings, read back as a browser reads them
// ([githubRenderingTree]); an input GitHub reads as a paragraph is fed as
// the HTML cmark-gfm writes for it.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart'
    show
        MarkdownBudgets,
        MarkdownGithubSurface,
        MarkdownHtmlTagSet,
        MarkdownOptions;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        debugHtmlSkippedTagOf,
        htmlTagNameOf,
        resolveHtmlTree,
        serializeResolvedHtml;
import 'package:markdown_engine/src/security.dart' show sanitizeHtmlTree;
import 'package:test/test.dart';

import 'support/html_capture_tree.dart';
import 'support/html_tree_dump.dart';

const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _comment = MarkdownOptions.githubComment();
const MarkdownOptions _engineSet = MarkdownOptions(
  resolveHtml: true,
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

const List<MarkdownOptions> _presets = <MarkdownOptions>[_github, _comment];

String _presetName(MarkdownOptions options) =>
    options == _github ? 'github' : 'githubComment';

/// The tree [resolveHtmlTree] gives [html] under [options], once every
/// input a test resolves is checked to sanitize idempotently: sanitizing
/// the first pass's sanitized tree again changes nothing and filters
/// nothing, and sanitizing the resolved tree changes nothing.
HtmlTree _resolve(String html, MarkdownOptions options) {
  _expectIdempotent(html, options);
  return resolveHtmlTree(html, options);
}

HtmlTree _sanitize(HtmlTree tree, MarkdownOptions options) => sanitizeHtmlTree(
  tree,
  tagSet: options.htmlTagSet,
  surface: options.githubSurface,
  options: options,
);

void _expectIdempotent(String html, MarkdownOptions options) {
  final HtmlTree once = _sanitize(
    buildHtmlTree(
      html,
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: options.gfmTagFilter,
      facts: HtmlBuilderFacts.github,
      budgets: options.budgets,
      surface: options.githubSurface,
    ),
    options,
  );
  final HtmlTree twice = _sanitize(once, options);
  expect(dumpHtmlTree(twice), dumpHtmlTree(once), reason: 'idempotence');
  expect(twice.filteredElements, isFalse, reason: 'idempotence');
  final HtmlTree resolved = resolveHtmlTree(html, options);
  expect(
    dumpHtmlTree(_sanitize(resolved, options)),
    dumpHtmlTree(resolved),
    reason: 'idempotence',
  );
}

/// Expects [html] under [options] to resolve to the tree of GitHub's
/// [rendering].
void _expectRendering(
  String html,
  MarkdownOptions options,
  String rendering, {
  String? reason,
}) {
  expect(
    edgeTrimmedDump(_resolve(html, options)),
    edgeTrimmedDump(githubRenderingTree(rendering)),
    reason: reason,
  );
}

/// The texts of [nodes] and the markers among them, in document order.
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

/// Whether [nodes] or their descendants hold a marker.
bool _holdsMarker(List<HtmlNode> nodes) {
  for (final HtmlNode node in nodes) {
    if (debugHtmlSkippedTagOf(node) != null) {
      return true;
    }
    if (node is HtmlElement && _holdsMarker(node.children)) {
      return true;
    }
  }
  return false;
}

/// An image rendering as GitHub's file view writes it: the image link
/// around it and its style are the view's decorations.
String _image(String src, String alt, {String extra = ''}) =>
    '<a target="_blank" rel="noopener noreferrer" href="$src">'
    '<img src="$src"$extra alt="$alt" style="max-width: 100%;"></a>';

String _table(String inner) =>
    '<markdown-accessiblity-table><table><tbody>$inner</tbody></table>'
    '</markdown-accessiblity-table>';

void main() {
  group('captions (github tag set)', () {
    // The comment view's renderings normalise to the same trees.
    // Mutations: drop `caption` tags before the builder takes them (the
    // last row's `C2` lands in the cell, and the engine set keeps no
    // caption); skip pass 2 (the unwrapped captions' texts stay children of
    // the table).
    for (final MarkdownOptions options in _presets) {
      test('${_presetName(options)}: two captions are fostered, joined', () {
        _expectRendering(
          '<table><caption>First</caption><caption>Second</caption>'
              '<tr><td>x</td></tr></table>\n',
          options,
          '<markdown-accessiblity-table>FirstSecond<table><tbody><tr><td>x'
              '</td></tr></tbody></table></markdown-accessiblity-table>',
        );
      });

      test('${_presetName(options)}: a caption in a cell', () {
        _expectRendering(
          '<table><caption>Cap<tr><td>x<caption>C2</caption>y</td></tr>'
              '</table>\n',
          options,
          'y${_table('<tr><td>x</td></tr>').replaceFirst('<table>', 'CapC2<table>')}',
        );
      });
    }

    test('the engine tag set keeps the captions in the table', () {
      expect(
        edgeTrimmedDump(
          _resolve(
            '<table><caption>Cap<tr><td>x<caption>C2</caption>y</td></tr>'
            '</table>\n',
            _engineSet,
          ),
        ),
        '| "y"\n'
        '| <table>\n'
        '|   <caption>\n'
        '|     "Cap"\n'
        '|   <tbody>\n'
        '|     <tr>\n'
        '|       <td>\n'
        '|         "x"\n'
        '|   <caption>\n'
        '|     "C2"',
      );
    });
  });

  group('trees the builder repairs, sanitized', () {
    // Mutations: let an `<li>` start tag's search stop at an open `div`
    // (the raw list's second item stays in the `div`); insert a `td` start tag met in body
    // as an element (the bare row gains a cell); keep a `p` inside a
    // `select` (the select row gains a `p`); put `select` in the removing
    // set (the select row loses its text).
    for (final MarkdownOptions options in _presets) {
      final String preset = _presetName(options);
      test('$preset: select swallows tags and keeps their text', () {
        _expectRendering(
          '<p><select><option>a</option><b>bold</b><div>d</div><p>p</p>'
              '</select> after</p>\n',
          options,
          '<p dir="auto">abolddp after</p>',
        );
      });

      test('$preset: a td in a b outside a table', () {
        _expectRendering(
          '<p><b><td>cell</td> after</b></p>\n',
          options,
          '<p dir="auto"><b>cell after</b></p>',
        );
      });

      test('$preset: a b between a row and its cell', () {
        _expectRendering(
          '<table><tr><b><td>cell</td></b></tr></table>\n',
          options,
          '<b></b>${_table('<tr><td>cell</td></tr>')}',
        );
      });

      test('$preset: a b across two cells', () {
        _expectRendering(
          '<table><tr><td><b>x<td>y</b></td></tr></table>\n',
          options,
          _table('<tr><td><b>x</b></td><td>y</td></tr>'),
        );
      });

      test('$preset: an li after an open div', () {
        _expectRendering(
          '<ul>\n<li><div>one\n<li>two\n</ul>\n',
          options,
          '<ul dir="auto">\n<li><div dir="auto">one\n</div></li><li>two\n'
              '</li></ul>',
        );
      });

      test('$preset: text between cells', () {
        _expectRendering(
          '<table><tr><td>a</td>stray text<td>b</td></tr></table>\n',
          options,
          'stray text${_table('<tr><td>a</td><td>b</td></tr>')}',
        );
      });
    }

    // The file view feeds the final line feed of the rendered Markdown to
    // its HTML stage and the comment view does not.
    test('github: an unclosed select, then paragraphs', () {
      _expectRendering(
        '<p><select><option>a</p>\n<p>Next paragraph with <strong>bold'
            '</strong> and <a href="https://example.com">a link</a>.</p>\n'
            '<p>Last paragraph.</p>\n',
        _github,
        '<p dir="auto">a\nNext paragraph with bold and a link.\n'
            'Last paragraph.\n</p>',
      );
    });

    test('githubComment: an unclosed select, then paragraphs', () {
      _expectRendering(
        '<p><select><option>a</p>\n<p>Next paragraph with <strong>bold'
            '</strong> and <a href="https://example.com">a link</a>.</p>\n'
            '<p>Last paragraph.</p>',
        _comment,
        '<p>a\nNext paragraph with bold and a link.\nLast paragraph.</p>',
        reason: 'mode=gfm',
      );
    });
  });

  group('an a with none of href, name and id', () {
    // Mutation: keep every `a` (the `a` stays, holding the text).
    for (final MarkdownOptions options in _presets) {
      final String preset = _presetName(options);
      // GitHub keeps an `a` that holds an `id` alone
      // (`<a id="user-content-…"></a>`). Mutation: keep an `a` for `href`
      // or `name` only (the `a id` is unwrapped).
      test('$preset: an a id is kept and an a title is unwrapped', () {
        expect(
          edgeTrimmedDump(
            _resolve(
              '<div><a id="x">t</a> <a title="t">u</a></div>\n',
              options,
            ),
          ),
          '| <div>\n|   <a>\n|     id="x"\n|     "t"\n|   " u"',
        );
      });
      test('$preset: an open <a title> block is unwrapped', () {
        // GitHub writes the block's line feed alone.
        _expectRendering('<a title="t">\n', options, '');
        expect(dumpHtmlTree(_resolve('<a title="t">\n', options)), '| "\n"');
      });

      test('$preset: its content stays in its place', () {
        expect(
          edgeTrimmedDump(
            _resolve(
              '<div><a title="t">x</a> <a name="n">y</a></div>\n',
              options,
            ),
          ),
          '| <div>\n|   "x "\n|   <a>\n|     name="n"\n|     "y"',
        );
      });

      test('$preset: an a whose href the policy drops', () {
        expect(
          edgeTrimmedDump(
            _resolve(
              '<div><a href="javascript:alert(1)">x</a></div>\n',
              options,
            ),
          ),
          '| <div>\n|   "x"',
        );
      });
    }
  });

  group('a top-level image takes a paragraph', () {
    // Mutations: wrap an image whose parent is any element (the image in
    // the `div` gains a paragraph); wrap before tag filtering (the image
    // in `center` is not at the top level yet and stays bare).
    final List<({String name, String input, String rendering})> rows = [
      (
        name: 'img-root',
        input: '<img src="a.png" alt="A">\n',
        rendering: '<p dir="auto">${_image('a.png', 'A')}</p>',
      ),
      (
        name: 'center-img',
        input: '<center><img src="a.png" alt="A"></center>\n',
        rendering: '<p dir="auto">${_image('a.png', 'A')}</p>',
      ),
      (
        name: 'figure-between',
        input:
            '<figure>\n<img src="a.png" alt="A">\n<figcaption>Caption between'
            '</figcaption>\n<img src="b.png" alt="B">\n</figure>\n',
        rendering:
            '\n<p dir="auto">${_image('a.png', 'A')}</p>\nCaption between\n'
            '<p dir="auto">${_image('b.png', 'B')}</p>\n',
      ),
      (
        name: 'figure-first',
        input:
            '<figure>\n<figcaption>Caption first</figcaption>\n'
            '<img src="a.png" alt="A">\n</figure>\n',
        rendering:
            '\nCaption first\n<p dir="auto">${_image('a.png', 'A')}</p>\n',
      ),
      (
        name: 'figure-last',
        input:
            '<figure>\n<img src="a.png" alt="A">\n<figcaption>Caption last'
            '</figcaption>\n</figure>\n',
        rendering:
            '\n<p dir="auto">${_image('a.png', 'A')}</p>\nCaption last\n',
      ),
      (
        name: 'figure-markdown',
        input:
            '<figure>\n<p><img src="a.png" alt="x" /></p>\n<figcaption>'
            'Markdown figure caption</figcaption>\n</figure>\n',
        rendering:
            '\n<p dir="auto">${_image('a.png', 'x')}</p>\n'
            'Markdown figure caption\n',
      ),
      (
        name: 'figure-none',
        input: '<figure>\n<img src="a.png" alt="A">\n</figure>\n',
        rendering: '\n<p dir="auto">${_image('a.png', 'A')}</p>\n',
      ),
      (
        name: 'reach-beside-text-root',
        input: '<p><img src="a.png" alt="A" /> text after the image</p>\n',
        rendering:
            '<p dir="auto">${_image('a.png', 'A')} text after the image</p>',
      ),
      (
        name: 'reach-beside-text',
        input: '<div>text <img src="a.png" alt="A"> more</div>\n',
        rendering: '<div dir="auto">text ${_image('a.png', 'A')} more</div>',
      ),
      (
        name: 'reach-blockquote',
        input: '<blockquote><img src="a.png" alt="A"></blockquote>\n',
        rendering: '<blockquote>${_image('a.png', 'A')}</blockquote>',
      ),
      (
        name: 'reach-center-b',
        input: '<center><b>bold</b></center>\n',
        rendering: '<b>bold</b>',
      ),
      (
        name: 'reach-center-beside-text',
        input: '<center>text <img src="a.png" alt="A"> more</center>\n',
        rendering: 'text <p dir="auto">${_image('a.png', 'A')}</p> more',
      ),
      (
        name: 'reach-center-linked',
        input:
            '<center><a href="https://example.com"><img src="a.png" alt="A">'
            '</a></center>\n',
        rendering:
            '<a href="https://example.com" rel="nofollow"><img src="a.png" '
            'alt="A" style="max-width: 100%;"></a>',
      ),
      (
        name: 'reach-center-picture',
        input:
            '<center><picture><source srcset="b.png"><img src="a.png" '
            'alt="A"></picture></center>\n',
        rendering:
            '<themed-picture data-catalyst-inline="true"><picture><source '
            'srcset="b.png"><img src="a.png" alt="A"></picture>'
            '</themed-picture>',
      ),
      (
        name: 'reach-center-text',
        input: '<center>just text</center>\n',
        rendering: 'just text',
      ),
      (
        name: 'reach-center-two-imgs',
        input:
            '<center><img src="a.png" alt="A"> <img src="b.png" alt="B">'
            '</center>\n',
        rendering:
            '<p dir="auto">${_image('a.png', 'A')}</p> '
            '<p dir="auto">${_image('b.png', 'B')}</p>',
      ),
      (
        name: 'reach-dd',
        input: '<dl><dt>T</dt><dd><img src="a.png" alt="A"></dd></dl>\n',
        rendering: '<dl><dt>T</dt><dd>${_image('a.png', 'A')}</dd></dl>',
      ),
      (
        name: 'reach-details',
        input:
            '<details open><summary>S</summary><img src="a.png" alt="A">'
            '</details>\n',
        rendering:
            '<details open=""><summary>S</summary>${_image('a.png', 'A')}'
            '</details>',
      ),
      (
        name: 'reach-div',
        input: '<div><img src="a.png" alt="A"></div>\n',
        rendering: '<div dir="auto">${_image('a.png', 'A')}</div>',
      ),
      (
        name: 'reach-figure-text-img',
        input: '<figure>text <img src="a.png" alt="A"> more</figure>\n',
        rendering: 'text <p dir="auto">${_image('a.png', 'A')}</p> more',
      ),
      (
        name: 'reach-float-alone-tight',
        input:
            '<img src="a.png" align="right" alt="F">\n'
            'A line in the same HTML block.\n',
        rendering:
            '<p dir="auto">${_image('a.png', 'F', extra: ' align="right"')}'
            '</p>\nA line in the same HTML block.',
      ),
      (
        name: 'reach-float-alone',
        input: '<img src="a.png" align="right" alt="F">\n',
        rendering:
            '<p dir="auto">${_image('a.png', 'F', extra: ' align="right"')}'
            '</p>',
      ),
      (
        name: 'reach-li',
        input: '<ul><li><img src="a.png" alt="A"></li></ul>\n',
        rendering: '<ul dir="auto"><li>${_image('a.png', 'A')}</li></ul>',
      ),
      (
        name: 'reach-linked-root',
        input:
            '<p><a href="https://example.com"><img src="a.png" alt="A" /></a>'
            '</p>\n',
        rendering:
            '<p dir="auto"><a href="https://example.com" rel="nofollow">'
            '<img src="a.png" alt="A" style="max-width: 100%;"></a></p>',
      ),
      (
        name: 'reach-root-img-then-b',
        input: '<img src="a.png" alt="A">\n<b>bold</b> tail\n',
        rendering:
            '<p dir="auto">${_image('a.png', 'A')}</p>\n<b>bold</b> tail',
      ),
      (
        name: 'reach-root-two-imgs',
        input: '<img src="a.png" alt="A">\n<img src="b.png" alt="B">\n',
        rendering:
            '<p dir="auto">${_image('a.png', 'A')}</p>\n'
            '<p dir="auto">${_image('b.png', 'B')}</p>',
      ),
      (
        name: 'reach-td',
        input: '<table><tr><td><img src="a.png" alt="A"></td></tr></table>\n',
        rendering: _table('<tr><td>${_image('a.png', 'A')}</td></tr>'),
      ),
    ];
    for (final MarkdownOptions options in _presets) {
      for (final row in rows) {
        test('${_presetName(options)}: ${row.name}', () {
          _expectRendering(row.input, options, row.rendering);
        });
      }
    }

    test('the engine tag set wraps a top-level image too', () {
      expect(
        edgeTrimmedDump(_resolve('<img src="a.png" alt="A">\n', _engineSet)),
        '| <p>\n|   <img>\n|     alt="A"\n|     src="a.png"',
      );
    });
  });

  group('the xss_vectors document, block by block', () {
    // Mutation: keep an attribute the allowlist does not name (the
    // `onerror`, `onclick` and `style` rows keep theirs).
    final List<({String input, String rendering})> rows = [
      (
        input: '<script>alert(1)</script>\n',
        rendering: '&lt;script&gt;alert(1)&lt;/script&gt;',
      ),
      (
        input: '<img src="x" onerror="alert(1)" />\n',
        rendering:
            '<p dir="auto"><a target="_blank" rel="noopener noreferrer" '
            'href="x"><img src="x" style="max-width: 100%;"></a></p>',
      ),
      // The `svg` and its `circle` are unwrapped and leave no content, so
      // the paragraph stays empty.
      (
        input:
            '<p><svg onload="alert(1)"><circle cx="10" cy="10" r="5" /></svg>'
            '</p>\n',
        rendering: '<p dir="auto"></p>',
      ),
      (
        input:
            '<div onclick="alert(1)" style="background:url(javascript:alert(1))">'
            'Click</div>\n',
        rendering: '<div dir="auto">Click</div>',
      ),
      (
        input: '<!-- --><script>alert(2)</script><!-- -->\n',
        rendering: '&lt;script&gt;alert(2)&lt;/script&gt;',
      ),
    ];
    for (final MarkdownOptions options in _presets) {
      for (final row in rows) {
        test('${_presetName(options)}: ${row.input.trim()}', () {
          _expectRendering(row.input, options, row.rendering);
        });
      }
    }
  });

  group('URL attributes', () {
    // GitHub's renderings, through its Markdown API in gfm mode (its file
    // view renders attribute values the same): a URL value is kept as
    // written, an empty one and its white space included; a scheme after
    // white space, a tab or a character reference for a space is not read,
    // so the attribute is dropped (and an `a` left with no `href`
    // unwrapped); an `img` `src` loses its leading white space alone, and
    // one that is then empty stays as `src=""`; a `javascript:` URL in
    // `cite`, `longdesc` or `srcset` drops the attribute, and a `srcset`
    // with one such candidate among allowed ones drops it too. The HTML
    // export reads the same rule (githubHtmlUrlAttributeValue), so each row
    // also states what the export writes. Mutations: drop an empty value
    // (the empty `href` row unwraps its `a`, the export writes no `href`);
    // trim the value (the padded `href` and `cite` rows lose their spaces);
    // read the scheme after stripping white space (the padded-scheme rows
    // keep the URL); trim both ends of an `img` `src` (the trailing-space
    // row keeps no spaces); keep an `img` `src`'s leading white space (the
    // rows after white space and a tab keep it); drop an empty or
    // white-space `img` `src` (the first two rows lose it); leave `cite` or
    // `longdesc` out of the URL attributes (its row keeps the URL); check a
    // `srcset` as one URL (the mixed row keeps it).
    final List<({String name, String input, String rendering, Matcher export})>
    rows = [
      (
        name: 'an empty img src',
        input: '<div><img src="" alt="a"></div>\n',
        rendering: '<div>${_image('', 'a')}</div>',
        export: contains('<img src="" alt="a">'),
      ),
      (
        name: 'an img src of white space',
        input: '<div><img src=" " alt="b"></div>\n',
        rendering: '<div>${_image('', 'b')}</div>',
        export: contains('<img src="" alt="b">'),
      ),
      (
        name: 'an img src after white space',
        input: '<div><img src="  x.png" alt="c"></div>\n',
        rendering: '<div>${_image('x.png', 'c')}</div>',
        export: contains('<img src="x.png" alt="c">'),
      ),
      (
        name: 'an img src after a tab',
        input: '<div><img src="\tx.png" alt="t"></div>\n',
        rendering: '<div>${_image('x.png', 't')}</div>',
        export: contains('<img src="x.png" alt="t">'),
      ),
      (
        name: 'an img src before white space',
        input: '<div><img src="x.png  " alt="d"></div>\n',
        rendering: '<div>${_image('x.png  ', 'd')}</div>',
        export: contains('<img src="x.png  " alt="d">'),
      ),
      // GitHub links an image with no `src` to `href=""`, a link the
      // normalizer keeps since it has no `src` to match, so the next two
      // renderings are written without GitHub's image link, which the
      // engine never writes.
      (
        name: 'a scheme after white space in an img src',
        input: '<div><img src="  https://e.com/a.png" alt="s"></div>\n',
        rendering: '<div><img alt="s"></div>',
        export: allOf(contains('<img alt="s">'), isNot(contains('e.com'))),
      ),
      (
        name: 'a tab inside the scheme of an img src',
        input: '<div><img src="java&Tab;script:alert(1)" alt="t"></div>\n',
        rendering: '<div><img alt="t"></div>',
        export: allOf(contains('<img alt="t">'), isNot(contains('script'))),
      ),
      (
        name: 'an img src before a tab',
        input: '<div><img src="x.png&Tab;" alt="u"></div>\n',
        rendering: '<div>${_image('', 'u')}</div>',
        export: contains('<img src="" alt="u">'),
      ),
      (
        name: 'an empty href',
        input: '<div><a href="">g</a></div>\n',
        rendering: '<div><a href="">g</a></div>',
        export: contains('<a href="">g</a>'),
      ),
      (
        name: 'an href of white space',
        input: '<div><a href=" ">h</a></div>\n',
        rendering: '<div><a href=" ">h</a></div>',
        export: contains('<a href=" ">h</a>'),
      ),
      (
        name: 'an href after white space',
        input: '<div><a href="  /x">l</a></div>\n',
        rendering: '<div><a href="  /x">l</a></div>',
        export: contains('<a href="  /x">l</a>'),
      ),
      (
        name: 'an href before white space',
        input: '<div><a href="/x  ">m</a></div>\n',
        rendering: '<div><a href="/x  ">m</a></div>',
        export: contains('<a href="/x  ">m</a>'),
      ),
      (
        name: 'a fragment href after white space',
        input: '<div><a href=" #f">w</a></div>\n',
        rendering: '<div><a href=" #f">w</a></div>',
        export: contains('<a href=" #f">w</a>'),
      ),
      (
        name: 'a scheme after white space in an href',
        input: '<div><a href="  https://e.com">n</a></div>\n',
        rendering: '<div>n</div>',
        export: isNot(contains('e.com')),
      ),
      (
        name: 'a scheme after a tab in an href',
        input: '<div><a href="\thttps://e.com">u</a></div>\n',
        rendering: '<div>u</div>',
        export: isNot(contains('e.com')),
      ),
      (
        name: 'a scheme after a character reference for a space',
        input: '<div><a href="&#32;https://e.com">v</a></div>\n',
        rendering: '<div>v</div>',
        export: isNot(contains('e.com')),
      ),
      (
        name: 'a cite after white space',
        input: '<div><blockquote cite="  /c">q</blockquote></div>\n',
        rendering: '<div><blockquote cite="  /c">q</blockquote></div>',
        export: contains('<blockquote cite="  /c">q</blockquote>'),
      ),
      (
        name: 'a scheme after white space in a cite',
        input:
            '<div><blockquote cite=" https://e.com/c">q</blockquote></div>\n',
        rendering: '<div><blockquote>q</blockquote></div>',
        export: contains('<blockquote>q</blockquote>'),
      ),
      (
        name: 'a javascript: cite',
        input: '<div><blockquote cite="javascript:x">q</blockquote></div>\n',
        rendering: '<div><blockquote>q</blockquote></div>',
        export: contains('<blockquote>q</blockquote>'),
      ),
      (
        name: 'a javascript: longdesc',
        input:
            '<div><img src="/a.png" longdesc="javascript:x" alt="l"></div>\n',
        rendering: '<div>${_image('/a.png', 'l')}</div>',
        export: contains('<img src="/a.png" alt="l">'),
      ),
      (
        name: 'a javascript: srcset',
        input:
            '<div><picture><source srcset="javascript:x 1x">'
            '<img src="/b.png" alt="p"></picture></div>\n',
        rendering:
            '<div><themed-picture data-catalyst-inline="true"><picture>'
            '<source><img src="/b.png" alt="p"></picture></themed-picture>'
            '</div>',
        export: contains('<source><img src="/b.png" alt="p">'),
      ),
      (
        name: 'a srcset with one javascript: candidate',
        input:
            '<div><img src="/a.png" srcset="/a.png 1x, javascript:x 2x" '
            'alt="s"></div>\n',
        rendering: '<div>${_image('/a.png', 's')}</div>',
        export: contains('<img src="/a.png" alt="s">'),
      ),
    ];
    for (final MarkdownOptions options in _presets) {
      for (final row in rows) {
        test('${_presetName(options)}: ${row.name}', () {
          _expectRendering(row.input, options, row.rendering);
          expect(
            serializeResolvedHtml(
              resolveHtmlTree(row.input, options),
              options: options,
            ),
            row.export,
            reason: 'the export',
          );
        });
      }
    }

    // The export's link filter reads an `href` with its white space trimmed,
    // the address a browser resolves, and the export writes the value as
    // written. Mutation: give the filter the value untrimmed (the filter
    // refuses it and the `href` is dropped).
    test('the link filter reads a padded href trimmed', () {
      final List<String> seen = <String>[];
      expect(
        serializeResolvedHtml(
          resolveHtmlTree('<div><a href="  /x  ">l</a></div>\n', _github),
          options: _github,
          linkFilter: (String url) {
            seen.add(url);
            return url == '/x';
          },
        ),
        contains('<a href="  /x  ">l</a>'),
      );
      expect(seen, <String>['/x']);
    });

    // The policies apply only where URLs are sanitized, as in the export.
    // Mutation: run the policy whatever sanitizeUrls says (the `href` is
    // dropped and the `a` unwrapped).
    test('sanitizeUrls: false keeps a javascript: href', () {
      expect(
        edgeTrimmedDump(
          _resolve(
            '<div><a href="javascript:x">y</a></div>\n',
            const MarkdownOptions(resolveHtml: true, sanitizeUrls: false),
          ),
        ),
        '| <div>\n|   <a>\n|     href="javascript:x"\n|     "y"',
      );
    });
  });

  group('video and audio', () {
    // Mutations: unwrap `video` under the file view (its fallback text
    // stays); read the surface from the tag set (both presets use GitHub's
    // tag set, so the comment view loses its `video`); remove `video`
    // under the comment view; skip the URL policy on `src` (the
    // `javascript:` source stays); keep `poster`; remove `audio` with its
    // content.
    const String video =
        '<div><video src="https://example.com/demo.mp4" controls '
        'poster="https://example.com/p.png">Video fallback text</video>'
        '</div>\n';

    test('github: video-block is removed with its content', () {
      _expectRendering(video, _github, '<div dir="auto"></div>');
    });

    test('githubComment: video-block is kept, with src and controls', () {
      _expectRendering(
        video,
        _comment,
        '<div><video src="https://example.com/demo.mp4" controls="">'
        'Video fallback text</video></div>',
      );
    });

    // `html-unknown-block-elements`: a line that starts `<video` is a
    // paragraph.
    test('github: a video paragraph leaves an empty paragraph', () {
      _expectRendering(
        '<p><video src="demo.mp4">Video fallback text</video></p>\n'
            '<p><custom-el data-x="1">Custom element text</custom-el></p>\n',
        _github,
        '<p dir="auto"></p>\n<p dir="auto">Custom element text</p>',
      );
    });

    test('githubComment: a video paragraph keeps its video', () {
      _expectRendering(
        '<p><video src="demo.mp4">Video fallback text</video></p>\n'
            '<p><custom-el data-x="1">Custom element text</custom-el></p>',
        _comment,
        '<p><video src="demo.mp4">Video fallback text</video></p>\n'
            '<p>Custom element text</p>',
        reason: 'mode=gfm',
      );
    });

    // Mutations: keep `src` and `controls` alone (`width`, `height`, `title`
    // and `muted` go); drop `muted` from the video's own names; keep `loop`.
    test('githubComment: a video keeps its size, title and muted', () {
      _expectRendering(
        '<div><video src="https://example.com/a.mp4" width="320" '
            'height="180" title="t" controls muted loop autoplay '
            'preload="none" poster="https://example.com/p.png" class="c">'
            'v</video></div>\n',
        _comment,
        '<div><video src="https://example.com/a.mp4" width="320" '
            'height="180" title="t" controls="" muted="">v</video></div>',
      );
    });

    test('githubComment: a javascript: source is dropped', () {
      expect(
        edgeTrimmedDump(
          _resolve(
            '<div><video src="javascript:alert(1)" controls>t</video></div>\n',
            _comment,
          ),
        ),
        '| <div>\n|   <video>\n|     controls=""\n|     "t"',
      );
    });

    for (final MarkdownOptions options in _presets) {
      test('${_presetName(options)}: audio-block keeps its text', () {
        _expectRendering(
          '<div><audio src="https://example.com/a.mp3">Audio fallback text'
              '</audio></div>\n',
          options,
          '<div dir="auto">Audio fallback text</div>',
        );
      });
    }
  });

  group('elements unwrapped, their content kept', () {
    // Mutation: put any of the nine in the removing set (its row loses
    // `secret` and `bold`).
    for (final String name in <String>[
      'applet',
      'button',
      'form',
      'noscript',
      'object',
      'option',
      'select',
      'svg',
      'template',
    ]) {
      for (final MarkdownOptions options in _presets) {
        test('${_presetName(options)}: removes-$name-block', () {
          _expectRendering(
            '<div><$name>secret <b>bold</b></$name> after</div>\n',
            options,
            name == 'select'
                ? '<div dir="auto">secret bold after</div>'
                : '<div dir="auto">secret <b>bold</b> after</div>',
          );
        });
      }
    }
  });

  group('class is gone before a reader sees the tree', () {
    // Mutation: let `class` through on `pre` and `code` (both keep it).
    for (final MarkdownOptions options in _presets) {
      test('${_presetName(options)}: a code language class', () {
        expect(
          edgeTrimmedDump(
            _resolve(
              '<pre><code class="language-js">x</code></pre>\n',
              options,
            ),
          ),
          '| <pre>\n|   <code>\n|     "x"',
        );
      });
    }
  });

  group('markers of tags met past a depth bound', () {
    // Mutation: keep the markers of a tag the tag set unwraps (the
    // `center` row keeps two).
    test('a skipped center leaves no marker', () {
      final HtmlTree tree = _resolve(
        '${'<div>' * 32}<center>x</center>${'</div>' * 32}',
        _github,
      );
      expect(_holdsMarker(tree.root.children), isFalse);
      expect(_sequence(_down(tree, 32).children, tree), <String>['x']);
    });

    test('a skipped div keeps both markers', () {
      final HtmlTree tree = _resolve(
        '${'<div>' * 33}x${'</div>' * 33}',
        _github,
      );
      expect(_sequence(_down(tree, 32).children, tree), <String>[
        '[<div>]',
        'x',
        '[</div>]',
      ]);
    });

    // Mutation: copy a marker's attributes unfiltered (the `href` stays).
    test('a skipped a keeps its markers, its href dropped', () {
      final HtmlTree tree = _resolve(
        '${'<span>' * 64}<a href="javascript:x" title="t">y</a>'
        '${'</span>' * 64}',
        _github,
      );
      expect(_sequence(_down(tree, 64).children, tree), <String>[
        '[<a title="t">]',
        'y',
        '[</a>]',
      ]);
    });

    // Mutation: append a kept marker after its element's other children
    // (the markers leave their places among the texts).
    test('markers keep their order through pass 2', () {
      const String html =
          '<table><tr>stray<td>a<div>b</div>c</td></tr></table>';
      final HtmlTree tree = _resolve(
        '${'<div>' * 28}$html${'</div>' * 28}',
        _github,
      );
      final HtmlElement div = _down(tree, 28);
      expect(_sequence(div.children, tree), <String>['stray', '<table>']);
      final HtmlElement cell = _down(tree, 32);
      expect(htmlTagNameOf(cell.tagId, tree.names), 'td');
      expect(_sequence(cell.children, tree), <String>[
        'a',
        '[<div>]',
        'b',
        '[</div>]',
        'c',
      ]);
    });
  });

  group('sanitizing is idempotent', () {
    // Every input the tests above resolve is checked by [_resolve]; these
    // rows hold the attributes a second sanitize could still filter.
    // Mutation: unwrap an `a` with no `href` or `name` by the attributes it
    // had before filtering (the first sanitize keeps an `a` whose `href`
    // the policy dropped, the second unwraps it).
    test('an a whose href the policy drops', () {
      for (final MarkdownOptions options in _presets) {
        _expectIdempotent(
          '<div><a href="javascript:alert(1)" title="t">x</a></div>\n',
          options,
        );
      }
    });

    test('an img src with a tab keeps an empty src, twice', () {
      final HtmlTree tree = _resolve('<img src="a\tb.png" alt="t">\n', _github);
      expect(
        edgeTrimmedDump(tree),
        '| <p>\n|   <img>\n|     alt="t"\n|     src=""',
      );
    });
  });

  // Mutations: copy the root, a kept element or its attribute list when
  // every attribute stays (red: not identical); keep the dropped class
  // (red: the dump).
  test('the input tree is filtered in place', () {
    final HtmlTree built = buildHtmlTree(
      '<center><a href="javascript:x" class="c">y</a></center>'
      '<p title="t">z</p>',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: true,
      facts: HtmlBuilderFacts.github,
      budgets: const MarkdownBudgets(),
      surface: MarkdownGithubSurface.fileView,
    );
    final HtmlElement paragraph = built.root.children.last as HtmlElement;
    final List<HtmlAttribute> paragraphAttrs = paragraph.attrs;
    final HtmlTree sanitized = sanitizeHtmlTree(
      built,
      tagSet: MarkdownHtmlTagSet.github,
      surface: MarkdownGithubSurface.fileView,
      options: _github,
    );
    expect(identical(sanitized.root, built.root), isTrue);
    expect(identical(sanitized.root.children.last, paragraph), isTrue);
    expect(identical(paragraph.attrs, paragraphAttrs), isTrue);
    expect(dumpHtmlTree(sanitized), '| "y"\n| <p>\n|   title="t"\n|   "z"');
    expect(sanitized.filteredElements, isTrue);
  });
}
