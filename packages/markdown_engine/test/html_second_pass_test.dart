// The second pass of the resolved-HTML pipeline: a tree fed back through
// the HTML tree builder as tokens, which builds the same tree when the first
// pass made no repair and nothing was filtered, and the leading line feeds of
// a `pre`, which only the first pass drops.
//
// Each test names the mutation that fails it.
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart'
    show
        CodeBlockNode,
        HtmlBlockNode,
        MarkdownBlockNode,
        MarkdownBudgets,
        MarkdownDocument,
        MarkdownEngine,
        MarkdownGithubSurface,
        MarkdownHtmlTagSet,
        MarkdownOptions,
        ParagraphNode,
        TextNode;
import 'package:markdown_engine/src/document.dart' show documentMarkdownLayer;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlTagNames,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        countHtmlTreeReplays,
        debugHtmlSkippedTagOf,
        htmlTagNameOf,
        replayHtmlTree,
        resolveHtmlTree;
import 'package:markdown_engine/src/security.dart' show sanitizeHtmlTree;
import 'package:test/test.dart';

import 'support/html_block_shape.dart';
import 'support/html_capture_tree.dart';
import 'support/html_tree_dump.dart';

const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _comment = MarkdownOptions.githubComment();

HtmlTree _pass1(String html) => buildHtmlTree(
  html,
  profile: HtmlTokenProfile.html5,
  gfmTagFilter: true,
  facts: HtmlBuilderFacts.github,
  budgets: const MarkdownBudgets(),
  surface: MarkdownGithubSurface.fileView,
  trackLines: true,
);

HtmlTree _replay(HtmlTree tree) => replayHtmlTree(
  tree,
  facts: HtmlBuilderFacts.github,
  budgets: const MarkdownBudgets(),
  surface: MarkdownGithubSurface.fileView,
  softBreakAsHardBreak: false,
);

/// [tree] as [dumpHtmlTree] writes it, each node followed by its literal
/// offsets and lines.
String _spannedDump(HtmlTree tree) {
  final StringBuffer out = StringBuffer();
  void write(List<HtmlNode> nodes, HtmlTagNames names, int depth) {
    for (final HtmlNode node in nodes) {
      out
        ..write('  ' * depth)
        ..write(switch (node) {
          HtmlText() => '"${node.text}"',
          HtmlElement() => '<${htmlTagNameOf(node.tagId, names)}>',
          _ => () {
            final marker = debugHtmlSkippedTagOf(node)!;
            final String name = htmlTagNameOf(marker.tagId, names);
            return marker.isEnd ? '[</$name>]' : '[<$name>]';
          }(),
        })
        ..write(
          ' @${node.literalStart}-${node.literalEnd}'
          ' L${node.startLineDelta}-${node.endLineDelta}\n',
        );
      if (node is HtmlElement) {
        write(node.children, names, depth + 1);
      }
    }
  }

  write(tree.root.children, tree.names, 0);
  return out.toString();
}

/// The pieces the token soups are made of: the start and end tags of
/// `div`, `p`, `b`, `i`, `a href`, `ul`, `li`, `table`, `tr`, `td`, `span`
/// and `pre`, the void `br`, `img` and `hr`, text, and white space, line
/// feeds among it.
const List<String> _soupPieces = <String>[
  '<div>', '</div>', '<p>', '</p>', '<b>', '</b>', '<i>', '</i>', //
  '<a href="u">', '</a>', '<ul>', '</ul>', '<li>', '</li>', //
  '<table>', '</table>', '<tr>', '</tr>', '<td>', '</td>', //
  '<span>', '</span>', '<pre>', '</pre>', //
  '<br>', '<img src="x.png">', '<hr>', //
  'x', 'yz', ' ', '\n', '\n\n\n\nw', '\n\n',
];

String _soup(int seed) {
  final Random random = Random(seed);
  final int length = 1 + random.nextInt(24);
  return <String>[
    for (int i = 0; i < length; i++)
      _soupPieces[random.nextInt(_soupPieces.length)],
  ].join();
}

/// The pieces of the soups the sanitizer filters: the elements the github
/// tag set unwraps or removes (`figure`, `figcaption`, `center`, a custom
/// element, `button`, `form`, an `a` with no `href`, `script` and `style`)
/// among the elements whose rules read the stack around them (`li`, `dd`,
/// `dt`, `ul`, `dl`, the headings, `p`, `b`, `pre`), text and white space.
const List<String> _filterSoupPieces = <String>[
  '<figure>', '</figure>', '<figcaption>', '</figcaption>', //
  '<center>', '</center>', '<x-y>', '</x-y>', '<button>', '</button>', //
  '<form>', '</form>', '<a title="t">', '</a>', //
  '<script>s</script>', '<style>t</style>', //
  '<ul>', '</ul>', '<li>', '</li>', '<dl>', '<dd>', '<dt>', '</dl>', //
  '<h1>', '</h1>', '<h2>', '</h2>', '<p>', '</p>', '<b>', '</b>', //
  '<pre>', '</pre>', '<div>', '</div>', '<img src="x.png">', //
  'x', 'yz', ' ', '\n', '&amp;',
];

String _filterSoup(int seed) {
  final Random random = Random(seed);
  final int length = 1 + random.nextInt(20);
  return <String>[
    for (int i = 0; i < length; i++)
      _filterSoupPieces[random.nextInt(_filterSoupPieces.length)],
  ].join();
}

HtmlTree _sanitize(HtmlTree tree) => sanitizeHtmlTree(
  tree,
  tagSet: MarkdownHtmlTagSet.github,
  surface: MarkdownGithubSurface.fileView,
  options: _github,
);

/// [tree], a replayed tree, filtered as the pipeline filters it after
/// pass 2: texts the filter brings together stay two texts.
HtmlTree _sanitizeReplayed(HtmlTree tree) => sanitizeHtmlTree(
  tree,
  tagSet: MarkdownHtmlTagSet.github,
  surface: MarkdownGithubSurface.fileView,
  options: _github,
  joinTexts: false,
);

/// Whether [nodes] or their descendants hold a `br` element.
bool _holdsBreak(List<HtmlNode> nodes, HtmlTagNames names) {
  for (final HtmlNode node in nodes) {
    if (node is HtmlElement &&
        (htmlTagNameOf(node.tagId, names) == 'br' ||
            _holdsBreak(node.children, names))) {
      return true;
    }
  }
  return false;
}

/// Whether a `pre` of [nodes] begins with a line feed.
bool _holdsPreLeadingLineFeed(List<HtmlNode> nodes, HtmlTagNames names) {
  for (final HtmlNode node in nodes) {
    if (node is! HtmlElement) {
      continue;
    }
    if (htmlTagNameOf(node.tagId, names) == 'pre' &&
        node.children.isNotEmpty &&
        node.children.first is HtmlText &&
        (node.children.first as HtmlText).text.startsWith('\n')) {
      return true;
    }
    if (_holdsPreLeadingLineFeed(node.children, names)) {
      return true;
    }
  }
  return false;
}

void main() {
  group('pass 2 of a tree with no repair is pass 1', () {
    // Mutations: clear the fostered bit of HtmlTree.repairs (a fostering
    // soup reaches the property and its replay differs); apply the leading
    // line-feed step in the replay (a soup whose `pre` keeps a line feed
    // after pass 1's three loses it); replay a void element's end tag (a
    // soup's `br` gains a second one, which HTML5 reads from `</br>`).
    test('2,000 token soups, fixed seeds', () {
      int admitted = 0;
      int preLineFeeds = 0;
      int breaks = 0;
      for (int seed = 0; seed < 2000; seed++) {
        final String soup = _soup(seed);
        final HtmlTree pass1 = _pass1(soup);
        if (pass1.repairs != 0) {
          continue;
        }
        final HtmlTree sanitized = sanitizeHtmlTree(
          pass1,
          tagSet: MarkdownHtmlTagSet.github,
          surface: MarkdownGithubSurface.fileView,
          options: _github,
        );
        if (sanitized.filteredElements) {
          continue;
        }
        admitted++;
        if (_holdsPreLeadingLineFeed(pass1.root.children, pass1.names)) {
          preLineFeeds++;
        }
        if (_holdsBreak(pass1.root.children, pass1.names)) {
          breaks++;
        }
        expect(
          _spannedDump(_replay(pass1)),
          _spannedDump(pass1),
          reason: 'seed $seed: ${soup.replaceAll('\n', r'\n')}',
        );
      }
      // The property reaches enough soups, and soups of the line-feed and
      // void-element cases.
      expect(admitted, greaterThan(1000));
      expect(preLineFeeds, greaterThan(10));
      expect(breaks, greaterThan(100));
    });

    // Why the repair flags gate pass 2: a fostered `li` sits before the
    // table in pass 1, and in the replay it closes the item it was
    // fostered into. Mutation: replay a fostering tree as pass 1 (the
    // fostered bit cleared) and the pipeline keeps pass 1's tree.
    test('a fostered node can move in the replay', () {
      final HtmlTree pass1 = _pass1('<ul><li><table><li>b</table></ul>');
      expect(pass1.repairs & HtmlTree.fosteredRepair, isNonZero);
      expect(dumpHtmlTree(_replay(pass1)), isNot(dumpHtmlTree(pass1)));
    });
  });

  group('a tree filtered where no node can move skips pass 2', () {
    // The rule HtmlTree.replayCanChange states: a tree with no repair that
    // the sanitizer filtered without setting it is the tree pass 2 and the
    // filter after it build, node for node, offsets and lines included.
    // Mutations: drop the li walk, the heading receiver or the marker check
    // from htmlUnwrapCanMoveNodes (red: a soup whose unwrapped figure,
    // custom element or center moves a node in the replay); join no texts
    // in the sanitizer (red: the replay joins them).
    test('3,000 filter soups, fixed seeds', () {
      int skipped = 0;
      int replayed = 0;
      for (int seed = 0; seed < 3000; seed++) {
        final String soup = _filterSoup(seed);
        final HtmlTree pass1 = _pass1(soup);
        if (pass1.repairs != 0) {
          continue;
        }
        final HtmlTree sanitized = _sanitize(pass1);
        if (!sanitized.filteredElements) {
          continue;
        }
        if (sanitized.replayCanChange) {
          replayed++;
          continue;
        }
        skipped++;
        expect(
          _spannedDump(_sanitizeReplayed(_replay(sanitized))),
          _spannedDump(sanitized),
          reason: 'seed $seed: ${soup.replaceAll('\n', r'\n')}',
        );
      }
      // Both sides of the rule are reached often.
      expect(skipped, greaterThan(500));
      expect(replayed, greaterThan(500));
    });

    // Mutation: replay every filtered tree (red: the figure replays).
    test('a figure the github set unwraps takes no second pass', () {
      const String html =
          '<figure>\n  <img src="a.png" alt="A">\n'
          '  <figcaption>Figure 1: a &amp; b</figcaption>\n</figure>\n';
      for (final MarkdownOptions options in <MarkdownOptions>[
        _github,
        _comment,
      ]) {
        final (HtmlTree tree, int replays) = countHtmlTreeReplays(
          () => resolveHtmlTree(html, options, trackLines: true),
        );
        expect(replays, 0);
        expect(
          edgeTrimmedDump(tree),
          edgeTrimmedDump(
            githubRenderingTree(
              '<p><img src="a.png" alt="A"></p>\n  Figure 1: a &amp; b\n',
            ),
          ),
        );
      }
    });

    // Mutations: let a heading take an unwrapped element's children (red:
    // the h2 stays in the h1); let a special element's unwrap skip the li
    // walk (red: the second li stays in the first); keep a removed
    // element's neighbours apart (red: two texts).
    test('an unwrap that can move a node takes pass 2', () {
      int replaysOf(String html) =>
          countHtmlTreeReplays(() => resolveHtmlTree(html, _github)).$2;
      expect(replaysOf('<h1><x-y><h2>a</h2></x-y></h1>'), 1);
      expect(replaysOf('<ul><li><figure><li>b</li></figure></li></ul>'), 1);
      expect(
        replaysOf('<table><caption>c</caption><tr><td>x</td></tr></table>'),
        1,
      );
      expect(replaysOf('<p><a title="t">a</a></p>'), 1);
      expect(replaysOf('a<video>v</video>b'), 0);
      final HtmlTree joined = resolveHtmlTree('a<video>v</video>b', _github);
      expect(joined.root.children.single, isA<HtmlText>());
      expect((joined.root.children.single as HtmlText).text, 'ab');
    });
  });

  group('the filter after pass 2 joins no texts', () {
    // Past the inline depth bound, pass 2 puts the text after the dropped
    // markup in an element the filter after it unwraps, beside the text
    // before it. GitHub's sanitizer leaves the texts of its last tree as
    // they stand, so the two stay two texts, and the paragraph reads each
    // one's written form: the spaces its character references write stay.
    // Mutations: join texts in the filter after pass 2 (red: one text over
    // both runs, and a paragraph whose spaces collapse to "a x& y"); let a
    // fold conversion join two texts apart in the source whatever their
    // written form (red: the parsed document's paragraph reads "a x& y").
    test('two texts brought together past the depth bound stay two', () {
      final String html =
          '<p>${'<span>' * 61}a&#32;&#32;x<small><a><math><a title=t>'
          '&amp;&#32;&#32;y';
      final (HtmlTree tree, int replays) = countHtmlTreeReplays(
        () => resolveHtmlTree(html, _github, trackLines: true),
      );
      expect(replays, 1);
      HtmlElement deepest = tree.root;
      while (deepest.children.whereType<HtmlElement>().isNotEmpty) {
        deepest = deepest.children.whereType<HtmlElement>().last;
      }
      expect(
        <(String, int, int)>[
          for (final HtmlText text in deepest.children.cast<HtmlText>())
            (text.text, text.literalStart, text.literalEnd),
        ],
        <(String, int, int)>[('a  x', 369, 381), ('&  y', 408, 424)],
      );
      // The `p` left open reads to the end of the document, so the
      // document stream reads it as a run: the parsed document and the
      // block's own resolution, which the Markdown layer holds, both keep
      // the two texts' written spaces.
      final MarkdownDocument doc = MarkdownEngine().parse(
        html,
        options: _github,
      );
      for (final List<MarkdownBlockNode> layer in <List<MarkdownBlockNode>>[
        doc.blocks,
        documentMarkdownLayer(doc),
      ]) {
        final HtmlBlockNode block = layer.single as HtmlBlockNode;
        final ParagraphNode paragraph =
            block.resolvedBlocks.single as ParagraphNode;
        expect((paragraph.children.single as TextNode).text, 'a  x&  y');
      }
    });
  });

  group('the pipeline takes pass 2 when pass 1 repaired', () {
    // GitHub's rendering of a fostered `li`, through its Markdown API in gfm
    // mode, written here as it came back: the replay puts the `li` after the
    // item it was fostered into, and the table after it. The sanitizer
    // filters nothing here, so the repair flags alone send the tree to
    // pass 2. Mutation: gate pass 2 on the sanitizer alone (pass 1's tree,
    // with the `li` inside the first item, is the result).
    for (final MarkdownOptions options in <MarkdownOptions>[
      _github,
      _comment,
    ]) {
      final String preset = options == _github ? 'github' : 'githubComment';
      test('$preset: a fostered li moves out of its item', () {
        const String html = '<ul><li><table><li>b</table></ul>';
        final HtmlTree pass1 = _pass1(html);
        expect(pass1.repairs & HtmlTree.fosteredRepair, isNonZero);
        expect(
          sanitizeHtmlTree(
            pass1,
            tagSet: options.htmlTagSet,
            surface: options.githubSurface,
            options: options,
          ).filteredElements,
          isFalse,
        );
        expect(
          edgeTrimmedDump(resolveHtmlTree(html, options)),
          edgeTrimmedDump(
            githubRenderingTree(
              '<ul><li></li><li>b</li><markdown-accessiblity-table>'
              '<table role="table"></table></markdown-accessiblity-table></ul>',
            ),
          ),
        );
      });
    }
  });

  group('the replay takes a void element as its start tag alone', () {
    // GitHub's rendering of void elements inside an element the github tag
    // set unwraps, which sends the tree to pass 2. Mutation: replay a void
    // element's end tag (`</br>` gives a second `br`).
    for (final MarkdownOptions options in <MarkdownOptions>[
      _github,
      _comment,
    ]) {
      final String preset = options == _github ? 'github' : 'githubComment';
      test('$preset: br, img and hr inside a center', () {
        expect(
          edgeTrimmedDump(
            resolveHtmlTree(
              '<center>a<br>b<img src="x.png">c<hr>d</center>\n',
              options,
            ),
          ),
          edgeTrimmedDump(
            githubRenderingTree(
              'a<br>b<p><a target="_blank" rel="noopener noreferrer" '
              'href="x.png"><img src="x.png" style="max-width: 100%;"></a>'
              '</p>c<hr>d',
            ),
          ),
        );
      });
    }
  });

  group('the leading line feeds of a pre', () {
    // GitHub's renderings of `pre` blocks with leading line feeds. Each
    // expected tree is the rendering's, read back as a browser reads it,
    // except where the reading drops a line feed the tree holds (said
    // where it is).
    final List<({String name, String input, String rendering})> rows = [
      (name: '-1', input: '<pre>\nline</pre>\n', rendering: '<pre>line</pre>'),
      (
        name: '-2',
        input: '<pre>\n\nline</pre>\n',
        rendering: '<pre>line</pre>',
      ),
      (
        name: '-3',
        input: '<pre>\n\n\nline</pre>\n',
        rendering: '<pre>line</pre>',
      ),
      (
        name: '-1-then-caption',
        input:
            '<pre>\nline</pre><table><caption>c</caption><tr><td>x</td>'
            '</tr></table>\n',
        rendering:
            '<pre>line</pre><markdown-accessiblity-table>c<table><tbody>'
            '<tr><td>x</td></tr></tbody></table>'
            '</markdown-accessiblity-table>',
      ),
      (
        name: '-2-then-caption',
        input:
            '<pre>\n\nline</pre><table><caption>c</caption><tr><td>x</td>'
            '</tr></table>\n',
        rendering:
            '<pre>line</pre><markdown-accessiblity-table>c<table><tbody>'
            '<tr><td>x</td></tr></tbody></table>'
            '</markdown-accessiblity-table>',
      ),
      (
        name: '-space-line',
        input: '<pre>\n  \nline</pre>\n',
        rendering: '<pre>  \nline</pre>',
      ),
      (
        name: '-indent',
        input: '<pre>\n\n  line</pre>\n',
        rendering: '<pre>  line</pre>',
      ),
      (
        name: '-inner',
        input: '<pre>\n\nline1\n\n\nline2\n\n</pre>\n',
        rendering: '<pre>line1\n\n\nline2\n\n</pre>',
      ),
      (
        name: '-code',
        input: '<pre><code>\n\nline</code></pre>\n',
        rendering:
            '<div class="snippet-clipboard-content notranslate '
            'position-relative overflow-auto" '
            'data-snippet-clipboard-copy-content="\n\nline">'
            '<pre class="notranslate"><code>\n\nline</code></pre></div>',
      ),
    ];

    // Mutations: drop one line feed only (GitHub's row as the
    // specification's: `-2`, `-3` and their caption rows keep one); drop
    // line feeds past a space (`-space-line` and `-indent` lose theirs);
    // add a line feed back in the replay (the caption rows, which pass 2
    // rebuilds, hold `\nline`).
    for (final MarkdownOptions options in <MarkdownOptions>[
      _github,
      _comment,
    ]) {
      final String preset = options == _github ? 'github' : 'githubComment';
      for (final row in rows) {
        test('$preset: pre-newline${row.name}', () {
          expect(
            edgeTrimmedDump(resolveHtmlTree(row.input, options)),
            edgeTrimmedDump(githubRenderingTree(row.rendering)),
          );
        });
      }

      // GitHub writes `<pre>\n\nline</pre>` for five line feeds: it drops
      // three. A browser reading that markup drops one more, so the
      // expected tree is written here rather than read back.
      test('$preset: pre-newline-5 keeps two line feeds', () {
        expect(
          edgeTrimmedDump(
            resolveHtmlTree('<pre>\n\n\n\n\nline</pre>\n', options),
          ),
          '| <pre>\n|   "\n\nline"',
        );
      });
    }

    test('the caption rows take pass 2', () {
      final HtmlTree pass1 = _pass1(
        '<pre>\n\nline</pre><table><caption>c</caption><tr><td>x</td></tr>'
        '</table>\n',
      );
      expect(
        sanitizeHtmlTree(
          pass1,
          tagSet: MarkdownHtmlTagSet.github,
          surface: MarkdownGithubSurface.fileView,
          options: _github,
        ).filteredElements,
        isTrue,
      );
    });
  });

  group('the replay keeps offsets', () {
    // Mutation: give a replayed text the offsets of the start of the
    // fragment (each node's offsets differ).
    test('each node keeps its pass-1 offsets and lines', () {
      const String html = '<div>\n<b>x</b>\n<p>y\n<ul><li>z</ul></div>\n';
      final HtmlTree pass1 = _pass1(html);
      expect(pass1.repairs, 0);
      expect(_spannedDump(_replay(pass1)), _spannedDump(pass1));
    });

    // A fostering table sends the tree to pass 2, and a `div` past the
    // block bound is left open, so pass 1 closes it with an end marker at
    // the end of the fragment. Mutation: take a replayed end tag at the
    // start of the fragment (the end marker, and the `div`s it closes,
    // lose their offsets).
    test('a marker keeps its pass-1 offsets through pass 2', () {
      final String html = '<table>s</table>\n${'<div>\n' * 33}x';
      final HtmlTree pass1 = _pass1(html);
      expect(pass1.repairs & HtmlTree.fosteredRepair, isNonZero);
      final HtmlTree resolved = resolveHtmlTree(
        html,
        _github,
        trackLines: true,
      );
      expect(
        _spannedDump(resolved),
        _spannedDump(
          sanitizeHtmlTree(
            pass1,
            tagSet: MarkdownHtmlTagSet.github,
            surface: MarkdownGithubSurface.fileView,
            options: _github,
          ),
        ),
      );
      HtmlElement deepest = resolved.root;
      for (int i = 0; i < 32; i++) {
        deepest = deepest.children.whereType<HtmlElement>().last;
      }
      final HtmlNode end = deepest.children.last;
      expect(debugHtmlSkippedTagOf(end)?.isEnd, isTrue);
      expect(end.literalStart, html.length);
      expect(end.startLineDelta, 34);
    });

    // GitHub's paragraph around a top-level image is the image's own.
    // Mutation: give the new paragraph no offsets (each is zero).
    test('the paragraph of a top-level image takes its offsets', () {
      const String html = '<b>x</b>\n<img src="a.png">\n';
      final HtmlTree resolved = resolveHtmlTree(
        html,
        _github,
        trackLines: true,
      );
      final HtmlElement paragraph = resolved.root.children
          .whereType<HtmlElement>()
          .last;
      expect(htmlTagNameOf(paragraph.tagId, resolved.names), 'p');
      final HtmlNode image = paragraph.children.single;
      expect(
        (
          paragraph.literalStart,
          paragraph.literalEnd,
          paragraph.startLineDelta,
          paragraph.endLineDelta,
        ),
        (9, 26, 1, 1),
      );
      expect(
        (
          image.literalStart,
          image.literalEnd,
          image.startLineDelta,
          image.endLineDelta,
        ),
        (9, 26, 1, 1),
      );
    });
  });

  group('view', () {
    /// The literal of the code block [source]'s one HTML block draws.
    String drawnLiteral(String source, MarkdownOptions options) {
      final List<MarkdownBlockNode> blocks = resolvedBlocksOf(source, options);
      return (blocks.single as CodeBlockNode).literal;
    }

    // GitHub's builder drops up to three leading line feeds; the converter
    // drops one more, as a browser reading `<pre>\n\nline` does, so five
    // draw `\nline`. Mutation: drop the converter's line feed (five draw
    // `\n\nline`).
    for (final MarkdownOptions options in <MarkdownOptions>[
      _github,
      _comment,
    ]) {
      final String preset = options == _github ? 'github' : 'githubComment';
      test('$preset: a pre draws GitHub\'s leading line feeds', () {
        for (int feeds = 1; feeds <= 3; feeds++) {
          expect(
            drawnLiteral('<pre>${'\n' * feeds}line</pre>\n', options),
            'line',
            reason: '$feeds line feeds',
          );
        }
        expect(drawnLiteral('<pre>\n\n\n\n\nline</pre>\n', options), '\nline');
      });
    }

    // With resolveHtml off the builder drops no line feed and the converter
    // drops one, as 0.2.1's view does. Mutation: let the legacy builder row
    // drop a line feed (the default options draw `line`).
    test('resolveHtml off draws <pre>\\n\\nline as \\nline', () {
      expect(
        drawnLiteral('<pre>\n\nline</pre>\n', const MarkdownOptions()),
        '\nline',
      );
    });
  });
}
