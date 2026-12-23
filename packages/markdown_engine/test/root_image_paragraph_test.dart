/// The paragraph an image takes of its own where a tag leaves it at the top
/// level of the document, whichever way the image is written, and nowhere
/// else.
///
/// The expected bodies are what GitHub gives for the same source, in the
/// engine's own form of an image, a back reference and a heading.
library;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        blockContentEquals,
        createFrozenHtmlBlockNode,
        htmlBlockLiteralMapOf,
        rawPreResolvedHtmlFragment,
        resolveHtmlBlockFragmentTransient;
import 'package:markdown_engine/src/document.dart' show documentMarkdownLayer;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        ResolvedHtmlFragment,
        shiftResolvedHtmlFragment,
        withResolvedHtmlFragmentBlocks;
import 'package:test/test.dart';

import 'support/resolved_body.dart';

const String _raw = '<img src="/i.png">';
const String _md = '<img src="/i.png" alt="i" />';

void main() {
  group('A Markdown image left at the top level has its own paragraph', () {
    const Map<String, (String, String)> rows = <String, (String, String)>{
      'after a paragraph a tag ends': (
        'a </p>![i](/i.png) b\n',
        '<p>a </p><p>$_md</p> b<p></p>',
      ),
      'in front of a raw table': (
        'a <table>![i](/i.png)<tr><td>cell</td></tr>\n',
        '<p>a </p><p>$_md</p><p></p><table><tbody><tr><td>cell</td></tr>\n'
            '</tbody></table>',
      ),
      'after a list a tag ends': (
        '- a </p></li></ul>![i](/i.png) b\n',
        '<ul>\n<li>a <p></p></li></ul><p>$_md</p> b',
      ),
      'after a quote a tag ends': (
        '> a </p></blockquote>![i](/i.png) b\n',
        '<blockquote>\n<p>a </p></blockquote><p>$_md</p> b<p></p>',
      ),
      'each of two images': (
        'a </p>![i](/i.png)![i](/i.png)\n',
        '<p>a </p><p>$_md</p><p>$_md</p><p></p>',
      ),
      'by reference': (
        'a </p>![i][r] b\n\n[r]: /i.png "t"\n',
        '<p>a </p><p><img src="/i.png" alt="i" title="t" /></p> b<p></p>',
      ),
      'after a table a tag ends': (
        '| a |\n|---|\n| b</td></tr></table>![i](/i.png) c |\n',
        '<table>\n<thead>\n<tr>\n<th>a</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n'
            '<td>b</td></tr></tbody></table><p>$_md</p> c',
      ),
      'before the next block': (
        'a </p>![i](/i.png)\n\nnext\n',
        '<p>a </p><p>$_md</p><p></p>\n<p>next</p>',
      ),
      'before inline code': (
        'a </p>![i](/i.png)`c`\n',
        '<p>a </p><p>$_md</p><code>c</code><p></p>',
      ),
      'in an element the tag filter unwraps': (
        'a </p><foo>![i](/i.png)</foo> b\n',
        '<p>a </p><p>$_md</p> b<p></p>',
      ),
    };
    for (final MapEntry<String, (String, String)> row in rows.entries) {
      test(row.key, () => expectBody(row.value.$1, row.value.$2));
    }

    test('after a heading a tag ends', () {
      expectBody(
        '# a </h1>![i](/i.png) b\n',
        '<h1 id="user-content-a-">a </h1><p>$_md</p> b',
        presets: githubPreset,
      );
    });
  });

  group('A Markdown image inside an element has none', () {
    const Map<String, (String, String)> rows = <String, (String, String)>{
      'a link': (
        'a </p>[![i](/i.png)](/u) b\n',
        '<p>a </p><a href="/u">$_md</a> b<p></p>',
      ),
      'strong': (
        'a </p>**![i](/i.png)** b\n',
        '<p>a </p><strong>$_md</strong> b<p></p>',
      ),
      'a quote': (
        '> a </p>![i](/i.png) b\n',
        '<blockquote>\n<p>a </p>$_md b<p></p>\n</blockquote>',
      ),
      'a tight item': (
        '- a </p>![i](/i.png) b\n',
        '<ul>\n<li>a <p></p>$_md b</li>\n</ul>',
      ),
      'a picture': (
        'a </p><picture>![i](/i.png)</picture>\n',
        '<p>a </p><picture>$_md</picture><p></p>',
      ),
    };
    for (final MapEntry<String, (String, String)> row in rows.entries) {
      test(row.key, () => expectBody(row.value.$1, row.value.$2));
    }

    test('a heading', () {
      expectBody(
        '# a <table>![i](/i.png)<tr><td>c</td></tr>\n',
        '<h1 id="user-content-a-c">a $_md<table><tbody><tr><td>c</td></tr>\n'
            '</tbody></table></h1>',
        presets: githubPreset,
      );
    });
  });

  group('A raw image inside a container has none', () {
    const Map<String, (String, String)> rows = <String, (String, String)>{
      'after a paragraph a tag ends in a quote': (
        '> a </p>$_raw b\n',
        '<blockquote>\n<p>a </p>$_raw b<p></p>\n</blockquote>',
      ),
      'in front of a raw table in a quote': (
        '> <table>$_raw</table>\n',
        '<blockquote>\n$_raw<table></table>\n</blockquote>',
      ),
      'after a raw block in a quote': (
        '> <div></div>$_raw\n',
        '<blockquote>\n<div></div>$_raw\n</blockquote>',
      ),
      'before a paragraph in a quote': (
        '> a </p>$_raw\n>\n> b\n\nc\n',
        '<blockquote>\n<p>a </p>$_raw<p></p>\n<p>b</p>\n</blockquote>\n'
            '<p>c</p>',
      ),
      'after a paragraph a tag ends in a loose item': (
        '- a </p>$_raw b\n\n- c\n',
        '<ul>\n<li>\n<p>a </p>$_raw b<p></p>\n</li>\n<li>\n<p>c</p>\n</li>\n'
            '</ul>',
      ),
      'after a raw block in an item': (
        '- <div></div>$_raw b\n',
        '<ul>\n<li>\n<div></div>$_raw b\n</li>\n</ul>',
      ),
      'in an item whose nested item ends the list': (
        '- <div>x</div>$_raw</p>\n\n  - </ul>\n',
        '<ul>\n<li>\n<div>x</div>$_raw<p></p>\n<ul>\n<li>\n</li></ul>\n</li>\n'
            '</ul>',
      ),
      'in a table cell': (
        '| a |\n|---|\n| $_raw |\n',
        '<table>\n<thead>\n<tr>\n<th>a</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n'
            '<td>$_raw</td>\n</tr>\n</tbody>\n</table>',
      ),
    };
    for (final MapEntry<String, (String, String)> row in rows.entries) {
      test(row.key, () => expectBody(row.value.$1, row.value.$2));
    }

    test('until a tag ends the container', () {
      expectBody(
        '> a\n>\n> </blockquote>$_raw\n',
        '<blockquote>\n<p>a</p>\n</blockquote><p>$_raw</p>',
      );
    });
  });

  test('A block that enters or leaves a quote reads its image anew', () {
    for (final (String quoted, String bare) in const <(String, String)>[
      ('> a </p>$_raw b\n', 'a </p>$_raw b\n'),
      ('> <table>$_raw</table>\n', '<table>$_raw</table>\n'),
      ('> x\n> \n> <div>$_raw</div>$_raw\n', '> x\n\n<div>$_raw</div>$_raw\n'),
    ]) {
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions(resolveHtml: true),
      ]) {
        for (final (String from, String to) in <(String, String)>[
          (quoted, bare),
          (bare, quoted),
        ]) {
          final MarkdownDocument edited =
              const IncrementalMarkdownParser(engine: MarkdownEngine())
                  .parseIncremental(
                    to,
                    previousDocument: const MarkdownEngine().parse(
                      from,
                      options: options,
                    ),
                    editStartOffset: 0,
                    editOldEndOffset: from.length,
                    editNewEndOffset: to.length,
                    options: options,
                  )
                  .document;
          expect(
            edited.toHtml(),
            const MarkdownEngine().parse(to, options: options).toHtml(),
            reason: '$from -> $to',
          );
        }
      }
    }
  });

  group('A block keeps whether its root images are wrapped', () {
    final MarkdownDocument document = const MarkdownEngine().parse(
      '<div>x</div>$_raw\n\n> <div>x</div>$_raw\n',
      options: const MarkdownOptions.github(),
    );
    final List<MarkdownBlockNode> layer = documentMarkdownLayer(document);
    final HtmlBlockNode bare = layer[0] as HtmlBlockNode;
    final HtmlBlockNode quoted =
        (layer[1] as BlockQuoteNode).children.single as HtmlBlockNode;

    test('and two blocks that differ in it are not one content', () {
      HtmlBlockNode holding(HtmlBlockNode block) => createFrozenHtmlBlockNode(
        blockId: 'b-1',
        literal: bare.literal,
        span: bare.span,
        literalMap: htmlBlockLiteralMapOf(bare),
        options: const MarkdownOptions.github(),
        preResolved: rawPreResolvedHtmlFragment(block),
      );
      expect(quoted.literal, bare.literal);
      expect(blockContentEquals(bare, quoted), isFalse);
      expect(blockContentEquals(holding(bare), holding(bare)), isTrue);
      expect(blockContentEquals(holding(bare), holding(quoted)), isFalse);
      expect(blockContentEquals(quoted, quoted.shiftSpan(3, 1)), isTrue);
    });

    test('through a shift and through new children', () {
      for (final (HtmlBlockNode block, bool wraps) in <(HtmlBlockNode, bool)>[
        (bare, true),
        (quoted, false),
      ]) {
        final ResolvedHtmlFragment fragment = rawPreResolvedHtmlFragment(
          block,
        )!;
        expect(fragment.wrapsRootImages, wraps);
        expect(
          shiftResolvedHtmlFragment(fragment, 3, 1).wrapsRootImages,
          wraps,
        );
        expect(
          withResolvedHtmlFragmentBlocks(
            fragment,
            fragment.blocks,
          ).wrapsRootImages,
          wraps,
        );
      }
    });

    test('when its literal is converted once more', () {
      for (final (HtmlBlockNode block, bool wraps) in <(HtmlBlockNode, bool)>[
        (bare, true),
        (quoted, false),
      ]) {
        expect(
          resolveHtmlBlockFragmentTransient(
            block,
            options: const MarkdownOptions.github(),
            trackSpans: false,
          ).wrapsRootImages,
          wraps,
        );
      }
    });
  });
}
