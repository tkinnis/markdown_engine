import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/entities.dart' show decodeHtmlEntities;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlElement,
        HtmlTree,
        ResolvedHtmlFragment,
        parseHtmlBlockFragment,
        resolveHtmlTree,
        serializeResolvedHtml;
import 'package:markdown_engine/src/html_parse_form.dart'
    show HtmlParseFormEmitter;
import 'package:markdown_engine/src/list_nesting.dart' show ListAncestry;
import 'package:test/test.dart';

import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _githubComment = MarkdownOptions.githubComment();

String _githubInput(String id) => readRepoFile('corpus/github/inputs/$id.md');

String _githubExpected(String id) =>
    readRepoFile('corpus/github/expected/$id.html');

int _maxStrongDepth(List<MarkdownBlockNode> blocks) {
  int maxDepth = 0;

  void walkInlines(List<MarkdownInlineNode> inlines, int depth) {
    for (final MarkdownInlineNode inline in inlines) {
      if (inline is StrongNode) {
        final int next = depth + 1;
        if (next > maxDepth) {
          maxDepth = next;
        }
        walkInlines(inline.children, next);
      } else if (inline is EmphasisNode) {
        walkInlines(inline.children, depth);
      } else if (inline is LinkNode) {
        walkInlines(inline.children, depth);
      } else if (inline is StrikethroughNode) {
        walkInlines(inline.children, depth);
      } else if (inline is HighlightNode) {
        walkInlines(inline.children, depth);
      } else if (inline is SubscriptNode) {
        walkInlines(inline.children, depth);
      } else if (inline is SuperscriptNode) {
        walkInlines(inline.children, depth);
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case ParagraphNode():
          walkInlines(block.children, 0);
        case HeadingNode():
          walkInlines(block.children, 0);
        case AlignedBlockNode():
          walkBlocks(block.children);
        case BlockQuoteNode():
          walkBlocks(block.children);
        case DetailsBlockNode():
          walkBlocks(block.children);
        case FigureBlockNode():
          walkBlocks(block.children);
        case ListNode():
          for (final ListItemNode item in block.items) {
            walkBlocks(item.children);
          }
        case HtmlBlockNode():
          walkBlocks(block.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walkBlocks(blocks);
  return maxDepth;
}

List<LinkNode> _collectLinks(List<MarkdownBlockNode> blocks) {
  final List<LinkNode> links = <LinkNode>[];

  void walkInlines(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode inline in inlines) {
      if (inline is LinkNode) {
        links.add(inline);
        walkInlines(inline.children);
      } else if (inline is StrongNode) {
        walkInlines(inline.children);
      } else if (inline is EmphasisNode) {
        walkInlines(inline.children);
      } else if (inline is StrikethroughNode) {
        walkInlines(inline.children);
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case ParagraphNode():
          walkInlines(block.children);
        case HeadingNode():
          walkInlines(block.children);
        case AlignedBlockNode():
          walkBlocks(block.children);
        case BlockQuoteNode():
          walkBlocks(block.children);
        case DetailsBlockNode():
          walkBlocks(block.children);
        case HtmlBlockNode():
          walkBlocks(block.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walkBlocks(blocks);
  return links;
}

List<String> _extractHrefs(String html) {
  final RegExp hrefRe = RegExp(r'href="([^"]*)"');
  return <String>[
    for (final RegExpMatch m in hrefRe.allMatches(html)) m.group(1)!,
  ];
}

List<MathBlockNode> _collectMathBlocks(List<MarkdownBlockNode> blocks) {
  final List<MathBlockNode> found = <MathBlockNode>[];

  void walk(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode block in list) {
      switch (block) {
        case MathBlockNode():
          found.add(block);
        case AlignedBlockNode():
          walk(block.children);
        case BlockQuoteNode():
          walk(block.children);
        case DetailsBlockNode():
          walk(block.children);
        case FigureBlockNode():
          walk(block.children);
        case ListNode():
          for (final ListItemNode item in block.items) {
            walk(item.children);
          }
        case TableNode():
          for (final List<MarkdownBlockNode> cap in block.captions) {
            walk(cap);
          }
          for (final TableCellNode cell in block.headers) {
            walk(cell.blocks);
          }
          for (final List<TableCellNode> row in block.rows) {
            for (final TableCellNode cell in row) {
              walk(cell.blocks);
            }
          }
        case DefinitionListNode():
          for (final DefinitionGroup group in block.groups) {
            for (final List<MarkdownBlockNode> def in group.definitions) {
              walk(def);
            }
          }
        case HtmlBlockNode():
          walk(block.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walk(blocks);
  return found;
}

void main() {
  group('raw-HTML escaped-form autolinks and surface parity', () {
    // Mutations:
    // (a) trim trailing `&name;` entity reference in `serializeResolvedHtml`
    //     -> fails on `html5-iframe-url` (`&lt;/iframe&gt;` lost from link).
    // (b) autolink decoded text before HTML-escaping -> `</iframe>` becomes a
    //     tag or unescaped `>` appears in the export.
    // (c) autolink raw-HTML text under `MarkdownGithubSurface.comment` ->
    //     comment export emits `<a>` links.
    // (d) omit `kbd` from `githubAutolinkSkipTags` -> URL inside `<kbd>`
    //     becomes linked.
    test(
      'matches html5-iframe-url across fileView and comment without double escaping',
      () {
        final String source = _githubInput('html5-iframe-url');

        final MarkdownDocument fileDoc = _engine.parse(
          source,
          options: _github,
        );
        final String fileHtml = fileDoc.toHtml();
        expect(
          normalizeGithubHtmlForComparison(fileHtml, mode: 'file'),
          normalizeGithubHtmlForComparison(
            _githubExpected('html5-iframe-url'),
            mode: 'file',
          ),
        );
        expect(fileHtml, isNot(contains('&amp;lt;')));
        expect(fileHtml, isNot(contains('&amp;quot;')));

        final List<LinkNode> viewLinks = _collectLinks(fileDoc.blocks);
        final List<String> exportedHrefs = _extractHrefs(fileHtml);
        expect(viewLinks.length, exportedHrefs.length);
        for (int i = 0; i < viewLinks.length; i++) {
          expect(
            viewLinks[i].destination,
            decodeHtmlEntities(exportedHrefs[i]),
          );
        }

        final MarkdownDocument commentDoc = _engine.parse(
          source,
          options: _githubComment,
        );
        final String commentHtml = commentDoc.toHtml();
        expect(
          normalizeGithubHtmlForComparison(commentHtml, mode: 'gfm'),
          normalizeGithubHtmlForComparison(
            _githubExpected('html5-iframe-url-comment'),
            mode: 'gfm',
          ),
        );
        expect(commentHtml, isNot(contains('<a ')));
        expect(_collectLinks(commentDoc.blocks), isEmpty);
      },
    );

    test('preserves &gt; before trailing comma in xss_vectors iframe line', () {
      final String xss = readRepoFile('corpus/security/xss_vectors.md');
      final String iframeLine = xss
          .split('\n')
          .firstWhere((String line) => line.contains('<iframe'));
      final String blockSource = '<div>$iframeLine</div>\n';

      final MarkdownDocument fileDoc = _engine.parse(
        blockSource,
        options: _github,
      );
      final String fileHtml = fileDoc.toHtml();
      expect(
        fileHtml,
        contains(
          '<a href="https://evil.example&quot;&gt;&lt;/iframe&gt;">'
          'https://evil.example"&gt;&lt;/iframe&gt;</a>,',
        ),
      );
      expect(fileHtml, isNot(contains('&amp;lt;')));
      expect(fileHtml, isNot(contains('&amp;quot;')));

      final List<LinkNode> viewLinks = _collectLinks(fileDoc.blocks);
      final List<String> exportedHrefs = _extractHrefs(fileHtml);
      expect(viewLinks, hasLength(1));
      expect(exportedHrefs, hasLength(1));
      expect(
        viewLinks.single.destination,
        decodeHtmlEntities(exportedHrefs.single),
      );

      final String commentHtml = _engine.renderToHtml(
        blockSource,
        options: _githubComment,
      );
      expect(commentHtml, isNot(contains('<a ')));
    });

    test('skips autolinks inside kbd, samp, var, and tt and matches view', () {
      const String skipSource =
          '<div><kbd>https://example.com</kbd> '
          '<samp>https://example.com</samp> '
          '<var>https://example.com</var> '
          '<tt>https://example.com</tt></div>\n';
      final MarkdownDocument skipDoc = _engine.parse(
        skipSource,
        options: _github,
      );
      expect(skipDoc.toHtml(), isNot(contains('<a ')));
      expect(_collectLinks(skipDoc.blocks), isEmpty);

      const String mixedSource =
          '<div>Visit https://example.com/page and www.example.com&gt;</div>\n';
      final MarkdownDocument fileDoc = _engine.parse(
        mixedSource,
        options: _github,
      );
      final String fileHtml = fileDoc.toHtml();
      expect(
        fileHtml,
        '<div>Visit '
        '<a href="https://example.com/page">https://example.com/page</a> '
        'and <a href="http://www.example.com&gt;">www.example.com&gt;</a>'
        '</div>\n',
      );
      final List<LinkNode> viewLinks = _collectLinks(fileDoc.blocks);
      final List<String> exportedHrefs = _extractHrefs(fileHtml);
      expect(viewLinks, hasLength(2));
      expect(exportedHrefs, hasLength(2));
      for (int i = 0; i < viewLinks.length; i++) {
        expect(viewLinks[i].destination, decodeHtmlEntities(exportedHrefs[i]));
      }

      final MarkdownDocument commentDoc = _engine.parse(
        mixedSource,
        options: _githubComment,
      );
      expect(
        commentDoc.toHtml(),
        '<div>Visit https://example.com/page and www.example.com&gt;</div>\n',
      );
      expect(_collectLinks(commentDoc.blocks), isEmpty);
    });
  });

  group('details without an explicit summary element', () {
    // Mutation: omit `<summary>` insertion in `serializeResolvedHtml` or write
    // a hardcoded label instead of `detailsDefaultSummaryLabel` -> export
    // misses `<summary>Details</summary>`.
    test('inserts default summary on resolved details trees and matches '
        'html-details-no-summary across both surfaces', () {
      final String fixtureSource = _githubInput('html-details-no-summary');
      final String fixtureExpected = _githubExpected('html-details-no-summary');

      for (final (MarkdownOptions opts, String mode)
          in const <(MarkdownOptions, String)>[
            (_github, 'file'),
            (_githubComment, 'gfm'),
          ]) {
        final MarkdownDocument doc = _engine.parse(
          fixtureSource,
          options: opts,
        );
        final String html = doc.toHtml();
        expect(html, contains('<summary>Details</summary>'));
        if (mode == 'file') {
          expect(
            normalizeGithubHtmlForComparison(html, mode: mode),
            normalizeGithubHtmlForComparison(fixtureExpected, mode: mode),
          );
        }
        final DetailsBlockNode details = doc.blocks.first as DetailsBlockNode;
        expect(details.summaryInlines, isEmpty);
        expect(
          doc.renderedTextOf(doc.blocks.first).text,
          startsWith('Details\n'),
        );

        // Tree-serialized `<details>` inside an HTML block also inserts
        // `<summary>Details</summary>` while keeping `summaryInlines` empty.
        final MarkdownDocument htmlBlockDoc = _engine.parse(
          '<div><details><p>Hidden body.</p></details></div>\n',
          options: opts,
        );
        expect(
          htmlBlockDoc.toHtml(),
          '<div><details><summary>Details</summary>'
          '<p>Hidden body.</p></details></div>\n',
        );
        final HtmlBlockNode block = htmlBlockDoc.blocks.first as HtmlBlockNode;
        final AlignedBlockNode outer =
            block.resolvedBlocks.single as AlignedBlockNode;
        final DetailsBlockNode innerDetails =
            outer.children.single as DetailsBlockNode;
        expect(innerDetails.summaryInlines, isEmpty);
        expect(
          htmlBlockDoc.renderedTextOf(block).text,
          startsWith('Details\n'),
        );
      }
    });
  });

  group('video handling per GitHub surface', () {
    // Mutations:
    // (a) unwrap `<video>` under `fileView` -> fallback text leaks into export.
    // (b) remove `<video>` under `comment` -> `<video>` and fallback text vanish.
    // (c) skip URL policy on `<video src>` -> `javascript:` `src` stays in export.
    test(
      'removes video under fileView and keeps sanitized video under comment',
      () {
        final String unknownBlockSource = _githubInput(
          'html-unknown-block-elements',
        );

        // Parse-form + tree + serializer pipeline on html-unknown-block-elements.
        final MarkdownDocument rawFileDoc = _engine.parse(
          unknownBlockSource,
          options: _github.copyWith(resolveHtml: false),
        );
        final String fileParseForm = const HtmlParseFormEmitter(
          options: _github,
        ).emitBlocks(rawFileDoc.blocks);
        final String fileExport = serializeResolvedHtml(
          resolveHtmlTree(fileParseForm, _github),
          options: _github,
        );
        expect(fileExport, isNot(contains('<video')));
        expect(fileExport, isNot(contains('Video fallback text')));
        expect(fileExport, contains('<p></p>'));
        expect(fileExport, contains('<p>Custom element text</p>'));

        final MarkdownDocument rawCommentDoc = _engine.parse(
          unknownBlockSource,
          options: _githubComment.copyWith(resolveHtml: false),
        );
        final String commentParseForm = const HtmlParseFormEmitter(
          options: _githubComment,
        ).emitBlocks(rawCommentDoc.blocks);
        final String commentExport = serializeResolvedHtml(
          resolveHtmlTree(commentParseForm, _githubComment),
          options: _githubComment,
        );
        expect(
          commentExport,
          contains('<video src="demo.mp4">Video fallback text</video>'),
        );

        // HTML block direct rendering and URL policy / poster stripping.
        const String videoBlock =
            '<div><video src="https://example.com/clip.mp4" '
            'poster="https://example.com/poster.png" controls>'
            'Video fallback text</video></div>\n';
        final MarkdownDocument fileBlockDoc = _engine.parse(
          videoBlock,
          options: _github,
        );
        expect(fileBlockDoc.toHtml(), '<div></div>\n');
        expect(fileBlockDoc.renderedTextOf(fileBlockDoc.blocks.first).text, '');

        final MarkdownDocument commentBlockDoc = _engine.parse(
          videoBlock,
          options: _githubComment,
        );
        final String commentBlockHtml = commentBlockDoc.toHtml();
        expect(
          commentBlockHtml,
          '<div><video src="https://example.com/clip.mp4" controls="">'
          'Video fallback text</video></div>\n',
        );
        expect(commentBlockHtml, isNot(contains('poster=')));
        expect(
          commentBlockDoc.renderedTextOf(commentBlockDoc.blocks.first).text,
          contains('Video fallback text'),
        );

        // Unsafe javascript: src is stripped by URL policy even under comment.
        final MarkdownDocument unsafeVideoDoc = _engine.parse(
          '<div><video src="javascript:alert(1)">Video fallback text</video></div>\n',
          options: _githubComment,
        );
        final String unsafeVideoHtml = unsafeVideoDoc.toHtml();
        expect(
          unsafeVideoHtml,
          '<div><video>Video fallback text</video></div>\n',
        );
        expect(unsafeVideoHtml, isNot(contains('javascript:')));
      },
    );
  });

  group('parse-form + resolved tree + serializer pipeline', () {
    // Mutations:
    // (a) feed the final `\n` under `MarkdownGithubSurface.comment` ->
    //     `inline-unclosed-formatting-tag` ends with `<i>\n</i></b>` in comment
    //     mode instead of `</p></b>`.
    // (b) emit an anonymous paragraph for `<i>\n</i>` -> block count grows to 3.
    test(
      'html5-cell-markdown matches GitHub captures across both surfaces',
      () {
        final String source = _githubInput('html5-cell-markdown');
        for (final (MarkdownOptions opts, String mode, String expectedId)
            in const <(MarkdownOptions, String, String)>[
              (_github, 'file', 'html5-cell-markdown'),
              (_githubComment, 'gfm', 'html5-cell-markdown-comment'),
            ]) {
          final MarkdownDocument raw = _engine.parse(
            source,
            options: opts.copyWith(resolveHtml: false),
          );
          final String parseForm = HtmlParseFormEmitter(
            options: opts,
          ).emitBlocks(raw.blocks);
          final HtmlTree tree = resolveHtmlTree(parseForm, opts);
          final String serialized = serializeResolvedHtml(tree, options: opts);
          expect(
            normalizeGithubHtmlForComparison(serialized, mode: mode),
            normalizeGithubHtmlForComparison(
              _githubExpected(expectedId),
              mode: mode,
            ),
            reason: mode,
          );
        }
      },
    );

    test(
      'inline-unclosed-formatting-tag respects surface final newline and emits '
      'zero anonymous paragraph for trailing formatting newline',
      () {
        final String source = _githubInput('inline-unclosed-formatting-tag');

        final MarkdownDocument rawFile = _engine.parse(
          source,
          options: _github.copyWith(resolveHtml: false),
        );
        final String fileParseForm = const HtmlParseFormEmitter(
          options: _github,
        ).emitBlocks(rawFile.blocks);
        final HtmlTree fileTree = resolveHtmlTree(fileParseForm, _github);
        final String fileOut = serializeResolvedHtml(
          fileTree,
          options: _github,
        );
        expect(fileOut, endsWith('<i>\n</i></b>'));

        final ResolvedHtmlFragment fileFragment = parseHtmlBlockFragment(
          fileParseForm,
          parentBlockId: 'pf',
          options: _github,
        );
        expect(fileFragment.blocks, hasLength(2));
        expect(
          fileFragment.blocks.every(
            (MarkdownBlockNode b) => b is ParagraphNode,
          ),
          isTrue,
        );

        final MarkdownDocument rawComment = _engine.parse(
          source,
          options: _githubComment.copyWith(resolveHtml: false),
        );
        final String commentParseForm = const HtmlParseFormEmitter(
          options: _githubComment,
        ).emitBlocks(rawComment.blocks);
        final HtmlTree commentTree = resolveHtmlTree(
          commentParseForm,
          _githubComment,
        );
        final String commentOut = serializeResolvedHtml(
          commentTree,
          options: _githubComment,
        );
        expect(commentOut, endsWith('</p></b>'));
        expect(commentOut, isNot(endsWith('<i>\n</i></b>')));

        final ResolvedHtmlFragment commentFragment = parseHtmlBlockFragment(
          commentParseForm,
          parentBlockId: 'pc',
          options: _githubComment,
        );
        expect(commentFragment.blocks, hasLength(2));
      },
    );
  });

  group('raw-HTML dollar math export', () {
    // Mutation: run raw-HTML autolinking before the raw-HTML dollar math pass
    // in `serializeResolvedHtml` -> `https://example.com` inside `$...$`
    // becomes an `<a>` tag instead of staying inside math markup.
    test('wraps inline math before autolinking and matches '
        'html5-align-center-math-tight', () {
      const String mixed =
          '<div>Inline \$a + b\$ and https://example.org and '
          '\$https://example.com\$</div>\n';
      final String mixedHtml = _engine.renderToHtml(mixed, options: _github);
      expect(
        mixedHtml,
        '<div>Inline <span class="math math-inline">\$a + b\$</span> '
        'and <a href="https://example.org">https://example.org</a> and '
        '<span class="math math-inline">\$https://example.com\$</span></div>\n',
      );

      const String alignedDisplay = '<p align="center">\$\$x\$\$</p>\n';
      expect(
        _engine.renderToHtml(alignedDisplay, options: _github),
        '<p align="center"><div class="math math-display">\$\$\nx\n\$\$</div></p>\n',
      );

      const String bareDisplay = '<p>\$\$x\$\$</p>\n';
      expect(
        _engine.renderToHtml(bareDisplay, options: _github),
        '<div class="math math-display">\$\$\nx\n\$\$</div>\n',
      );

      final String tightSource = _githubInput('html5-align-center-math-tight');
      final String tightHtml = _engine.renderToHtml(
        tightSource,
        options: _github,
      );
      expect(
        normalizeGithubHtmlForComparison(tightHtml, mode: 'file'),
        normalizeGithubHtmlForComparison(
          _githubExpected('html5-align-center-math-tight'),
          mode: 'file',
        ),
      );

      final String tightCommentHtml = _engine.renderToHtml(
        tightSource,
        options: _githubComment,
      );
      expect(
        normalizeGithubHtmlForComparison(tightCommentHtml, mode: 'gfm'),
        normalizeGithubHtmlForComparison(
          _githubExpected('html5-align-center-math-tight-comment'),
          mode: 'gfm',
        ),
      );
    });

    // Mutations:
    // (a) drop `autolinkSkipDepth == 0` in `writeTextNode` -> `$x$` inside
    //     `<a>`, `<code>`, `<kbd>`, or `<pre>` gets inline math markup.
    // (b) drop `autolinkSkipDepth == 0` in whole-element display-math matching
    //     -> `<div>$$x$$</div>` inside `<pre>` or `<a>` gets display math.
    test('skips inline and display dollar math inside skip tags', () {
      const String inlineSkipped =
          '<div><a href="https://u.example">\$x\$</a> '
          '<code>\$x\$</code> <kbd>\$x\$</kbd></div>\n';
      expect(
        _engine.renderToHtml(inlineSkipped, options: _github),
        inlineSkipped,
      );

      const String preSkipped = '<pre>\$\$x\$\$</pre>\n';
      expect(_engine.renderToHtml(preSkipped, options: _github), preSkipped);

      const String preDivDisplay = '<pre><div>\$\$x\$\$</div></pre>\n';
      expect(
        _engine.renderToHtml(preDivDisplay, options: _github),
        preDivDisplay,
      );

      const String anchorDivDisplay =
          '<div><a href="https://u.example"><div>\$\$x\$\$</div></a></div>\n';
      expect(
        _engine.renderToHtml(anchorDivDisplay, options: _github),
        anchorDivDisplay,
      );
    });

    // Mutations:
    // (a) ignore `options.math` in `canMath` -> `math: false` emits math tags.
    // (b) ignore `options.mathSyntax.readsGithubForms` in `canMath` ->
    //     `MarkdownMathSyntax.engine` emits math tags.
    test(
      'leaves dollar math as plain text when math is off or syntax is engine',
      () {
        for (final MarkdownOptions opts in <MarkdownOptions>[
          _github.copyWith(math: false),
          _github.copyWith(mathSyntax: MarkdownMathSyntax.engine),
        ]) {
          expect(
            _engine.renderToHtml('<div>\$x\$</div>\n', options: opts),
            '<div>\$x\$</div>\n',
          );
          expect(
            _engine.renderToHtml('<div>\$\$x\$\$</div>\n', options: opts),
            '<div>\$\$x\$\$</div>\n',
          );
        }
      },
    );

    // Mutation: remove any container (root, `details`, `div`, `td`, `th`, `li`,
    // `blockquote`, `dd`, or engine-kept `center`, `figure`, `caption`) from
    // whole-element display-math matching in `serializeResolvedHtml` -> that
    // container exports inline math instead of `<div class="math math-display">`.
    test(
      'emits whole-element display math across every container matching the view AST',
      () {
        const String displayDiv =
            '<div class="math math-display">\$\$\nx\n\$\$</div>';
        final List<(String, String)> githubCases = <(String, String)>[
          ('<center>\$\$x\$\$</center>\n', '$displayDiv\n'),
          ('<section>\$\$x\$\$</section>\n', '$displayDiv\n'),
          (
            '<details><summary>s</summary>\$\$x\$\$</details>\n',
            '<details><summary>s</summary>$displayDiv</details>\n',
          ),
          (
            '<details>\$\$x\$\$</details>\n',
            '<details><summary>Details</summary>$displayDiv</details>\n',
          ),
          ('<div>\$\$x\$\$</div>\n', '<div>$displayDiv</div>\n'),
          (
            '<table><tr><td>\$\$x\$\$</td></tr></table>\n',
            '<table><tbody><tr><td>$displayDiv</td></tr></tbody></table>\n',
          ),
          (
            '<table><tr><th>\$\$x\$\$</th></tr></table>\n',
            '<table><tbody><tr><th>$displayDiv</th></tr></tbody></table>\n',
          ),
          ('<ul><li>\$\$x\$\$</li></ul>\n', '<ul><li>$displayDiv</li></ul>\n'),
          (
            '<blockquote>\$\$x\$\$</blockquote>\n',
            '<blockquote>$displayDiv</blockquote>\n',
          ),
          ('<dl><dd>\$\$x\$\$</dd></dl>\n', '<dl><dd>$displayDiv</dd></dl>\n'),
        ];

        for (final (String source, String expected) in githubCases) {
          final MarkdownDocument doc = _engine.parse(source, options: _github);
          expect(doc.toHtml(), expected, reason: source);
          final List<MathBlockNode> mathBlocks = _collectMathBlocks(doc.blocks);
          expect(mathBlocks, hasLength(1), reason: source);
          expect(mathBlocks.single.latex, 'x', reason: source);
        }

        final MarkdownOptions engineTags = _github.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        final List<(String, String)> engineCases = <(String, String)>[
          ('<center>\$\$x\$\$</center>\n', '<center>$displayDiv</center>\n'),
          (
            '<div><figure>\$\$x\$\$<figcaption>cap</figcaption></figure></div>\n',
            '<div><figure>$displayDiv<figcaption>cap</figcaption></figure></div>\n',
          ),
          (
            '<div><figure><figcaption>cap</figcaption>\$\$x\$\$</figure></div>\n',
            '<div><figure><figcaption>cap</figcaption>$displayDiv</figure></div>\n',
          ),
          ('<figure>\$\$x\$\$</figure>\n', '<figure>$displayDiv</figure>\n'),
          (
            '<table><caption>\$\$x\$\$</caption><tr><td>a</td></tr></table>\n',
            '<table><caption>$displayDiv</caption>'
                '<tbody><tr><td>a</td></tr></tbody></table>\n',
          ),
        ];

        for (final (String source, String expected) in engineCases) {
          final MarkdownDocument doc = _engine.parse(
            source,
            options: engineTags,
          );
          expect(doc.toHtml(), expected, reason: source);
          final List<MathBlockNode> mathBlocks = _collectMathBlocks(doc.blocks);
          expect(mathBlocks, hasLength(1), reason: source);
          expect(mathBlocks.single.latex, 'x', reason: source);
        }
      },
    );
  });

  group('past-limit skipped-tag markers in export', () {
    // Mutation: ignore `_HtmlSkippedTag` nodes in `serializeResolvedHtml` ->
    // only 64 `<b>` tags are exported for 70 nested `<b>` tags, and table/cell
    // markers past `maxHtmlBlockDepth: 4` disappear.
    test(
      'exports all 70 bold tags while capping AST StrongNode depth at 64',
      () {
        final String source = '<div>${'<b>' * 70}x${'</b>' * 70}</div>\n';
        final MarkdownDocument doc = _engine.parse(source, options: _github);
        final String html = doc.toHtml();
        expect('<b>'.allMatches(html), hasLength(70));
        expect('</b>'.allMatches(html), hasLength(70));
        expect(_maxStrongDepth(doc.blocks), 64);
      },
    );

    test('exports allowed table/cell/paragraph markers in document order past '
        'maxHtmlBlockDepth and drops disallowed or removing elements', () {
      const MarkdownOptions tightDepth = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlockDepth: 4),
      );
      const String tableSource =
          '<div><div><div><div><table><tbody><tr>'
          '<td>a</td><td><p>p</p>b</td>'
          '</tr></tbody></table></div></div></div></div>\n';
      final String tableHtml = _engine.renderToHtml(
        tableSource,
        options: tightDepth,
      );
      expect(
        tableHtml,
        '<div><div><div><div><table><tbody><tr>'
        '<td>a</td><td><p>p</p>b</td>'
        '</tr></tbody></table></div></div></div></div>\n',
      );

      const MarkdownOptions noTagFilter = MarkdownOptions(
        resolveHtml: true,
        gfmTagFilter: false,
        budgets: MarkdownBudgets(maxHtmlBlockDepth: 4),
      );
      const String dangerousSource =
          '<div><div><div><div>'
          '<script>alert(1)</script>'
          '<iframe src="https://evil.example">frame-body</iframe>'
          '</div></div></div></div>\n';
      final String dangerousHtml = _engine.renderToHtml(
        dangerousSource,
        options: noTagFilter,
      );
      expect(dangerousHtml, isNot(contains('<script')));
      expect(dangerousHtml, isNot(contains('alert(1)')));
      expect(dangerousHtml, isNot(contains('<iframe')));
      expect(dangerousHtml, isNot(contains('frame-body')));

      const String videoSource =
          '<div><div><div><div>'
          '<video src="https://example.com/v.mp4">video-body</video>'
          '</div></div></div></div>\n';
      final String fileVideoHtml = _engine.renderToHtml(
        videoSource,
        options: tightDepth,
      );
      expect(fileVideoHtml, isNot(contains('<video')));
      expect(fileVideoHtml, isNot(contains('video-body')));
    });

    // Mutation: delete `tableCellDepth` or `autolinkSkipDepth` updates in the
    // `_HtmlSkippedTag` arm -> `<h2>In Cell</h2>` inside a past-limit skipped
    // `<td>` gets an `id=`, `<h2>After</h2>` loses its `id=`, `$x$` inside a
    // past-limit skipped `<code>` gets math markup, or the URL after `</code>`
    // fails to autolink.
    test(
      'tracks tableCellDepth and autolinkSkipDepth across skipped-tag markers',
      () {
        const MarkdownOptions tightBlockDepth = MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlBlockDepth: 4),
        );
        const String cellHeadingSource =
            '<div><div><div><div><table><tbody><tr>'
            '<td><h2>In Cell</h2></td>'
            '</tr></tbody></table><h2>After</h2>'
            '</div></div></div></div>\n';
        final String cellHeadingHtml = _engine.renderToHtml(
          cellHeadingSource,
          options: tightBlockDepth,
        );
        expect(cellHeadingHtml, contains('<td><h2>In Cell</h2></td>'));
        expect(
          cellHeadingHtml,
          contains('<h2 id="user-content-after">After</h2>'),
        );

        const MarkdownOptions tightInlineDepth = MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlInlineDepth: 4),
        );
        const String codeMathSource =
            '<div><b><b><b><b><code>\$x\$</code>https://example.com'
            '</b></b></b></b></div>\n';
        final String codeMathHtml = _engine.renderToHtml(
          codeMathSource,
          options: tightInlineDepth,
        );
        expect(
          codeMathHtml,
          '<div><b><b><b><b><code>\$x\$</code>'
          '<a href="https://example.com">https://example.com</a>'
          '</b></b></b></b></div>\n',
        );
      },
    );
  });

  group('slicing, referenced whitespace, and valueless or empty id/name', () {
    // Mutation: ignore `endNodeIndex` in `serializeResolvedHtml` -> slicing
    // `[1, 2)` on a three-node root exports `<p>two</p><p>three</p>`.
    test('slices root children with [startNodeIndex, endNodeIndex)', () {
      final HtmlTree three = resolveHtmlTree(
        '<p>one</p><p>two</p><p>three</p>',
        _github,
      );
      expect(three.root.children, hasLength(3));
      expect(
        serializeResolvedHtml(
          three,
          options: _github,
          startNodeIndex: 1,
          endNodeIndex: 2,
        ),
        '<p>two</p>',
      );
      expect(
        serializeResolvedHtml(
          three,
          options: _github,
          startNodeIndex: 2,
          endNodeIndex: 2,
        ),
        '',
      );
    });

    // Mutation: drop the `_holdsAmpersand` guard in
    // `_isAllCollapsibleWhitespaceText` -> referenced whitespace (`&#32;`,
    // `&#13;`) in `<div>&#32;</div>\n` and `<div><p>a</p>&#32;<p>b</p></div>\n`
    // is lost from the view tree.
    test(
      'keeps referenced whitespace in view and export while written whitespace collapses',
      () {
        const MarkdownOptions defaults = MarkdownOptions();

        final MarkdownDocument refSpaceDoc = _engine.parse(
          '<div>&#32;</div>\n',
          options: defaults,
        );
        final List<MarkdownBlockNode> refSpaceBlocks =
            (refSpaceDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        expect(refSpaceBlocks, hasLength(1));
        final ParagraphNode refSpacePara =
            refSpaceBlocks.single as ParagraphNode;
        expect((refSpacePara.children.single as TextNode).text, ' ');
        expect(refSpaceDoc.toHtml(), '<div>&#32;</div>\n');

        final MarkdownDocument refCrDoc = _engine.parse(
          '<div>&#13;</div>\n',
          options: defaults,
        );
        final List<MarkdownBlockNode> refCrBlocks =
            (refCrDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        expect(refCrBlocks, hasLength(1));
        final ParagraphNode refCrPara = refCrBlocks.single as ParagraphNode;
        expect((refCrPara.children.single as TextNode).text, '\r');
        expect(refCrDoc.toHtml(), '<div>&#13;</div>\n');

        final MarkdownDocument betweenRefDoc = _engine.parse(
          '<div><p>a</p>&#32;<p>b</p></div>\n',
          options: defaults,
        );
        final List<MarkdownBlockNode> betweenRefBlocks =
            (betweenRefDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        expect(
          betweenRefBlocks
              .map((MarkdownBlockNode b) => b.toPlainText())
              .toList(),
          <String>['a', ' ', 'b'],
        );
        expect(betweenRefDoc.toHtml(), '<div><p>a</p>&#32;<p>b</p></div>\n');

        final MarkdownDocument writtenSpaceDoc = _engine.parse(
          '<div> </div>\n',
          options: defaults,
        );
        expect(
          (writtenSpaceDoc.blocks.single as HtmlBlockNode).resolvedBlocks,
          isEmpty,
        );

        final MarkdownDocument writtenBetweenDoc = _engine.parse(
          '<div><p>a</p> <p>b</p></div>\n',
          options: defaults,
        );
        final List<MarkdownBlockNode> writtenBetweenBlocks =
            (writtenBetweenDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        expect(
          writtenBetweenBlocks
              .map((MarkdownBlockNode b) => b.toPlainText())
              .toList(),
          <String>['a', 'b'],
        );

        // Under GitHub resolution, export keeps the referenced whitespace while
        // written whitespace collapses in the resolved block tree.
        expect(
          _engine.renderToHtml('<div>&#32;</div>\n', options: _github),
          '<div> </div>\n',
        );
        expect(
          _engine.renderToHtml(
            '<div><p>a</p>&#32;<p>b</p></div>\n',
            options: _github,
          ),
          '<div><p>a</p> <p>b</p></div>\n',
        );
        final MarkdownDocument ghWrittenSpaceDoc = _engine.parse(
          '<div> </div>\n',
          options: _github,
        );
        final HtmlBlockNode ghWrittenSpaceBlock =
            ghWrittenSpaceDoc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode ghWrittenSpace =
            ghWrittenSpaceBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(ghWrittenSpace.children, isEmpty);
        final MarkdownDocument ghWrittenBetweenDoc = _engine.parse(
          '<div><p>a</p> <p>b</p></div>\n',
          options: _github,
        );
        final HtmlBlockNode ghWrittenBetweenBlock =
            ghWrittenBetweenDoc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode ghWrittenBetween =
            ghWrittenBetweenBlock.resolvedBlocks.single as AlignedBlockNode;
        expect(ghWrittenBetween.children, hasLength(2));
      },
    );

    // Mutations:
    // (a) omit `emittedIdAttr = true` when writing a valueless `id` attribute
    //     -> `<div><h2 id>x</h2></div>\n` emits two `id` attributes.
    // (b) keep an `<a>` whose `id`/`name` cleans to empty and has no `href` ->
    //     `<div><a id="">x</a></div>\n` emits `<div><a>x</a></div>\n`.
    test(
      'handles valueless heading id, bare caption id/name, and empty-id anchors',
      () {
        expect(
          _engine.renderToHtml('<div><h2 id>x</h2></div>\n', options: _github),
          '<div><h2 id>x</h2></div>\n',
        );

        final MarkdownOptions engineTags = _github.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        expect(
          _engine.renderToHtml(
            '<table><caption id>c</caption><tr><td>a</td></tr></table>\n',
            options: engineTags,
          ),
          '<table><caption>c</caption>'
          '<tbody><tr><td>a</td></tr></tbody></table>\n',
        );
        expect(
          _engine.renderToHtml(
            '<table><caption name>c</caption><tr><td>a</td></tr></table>\n',
            options: engineTags,
          ),
          '<table><caption>c</caption>'
          '<tbody><tr><td>a</td></tr></tbody></table>\n',
        );

        expect(
          _engine.renderToHtml('<div><a id="">x</a></div>\n', options: _github),
          '<div>x</div>\n',
        );
        expect(
          _engine.renderToHtml(
            '<div><a id="   ">x</a></div>\n',
            options: _github,
          ),
          '<div>x</div>\n',
        );
        expect(
          _engine.renderToHtml(
            '<div><a name="   ">x</a></div>\n',
            options: _github,
          ),
          '<div>x</div>\n',
        );
        expect(
          _engine.renderToHtml(
            '<div><a id="ok">x</a></div>\n',
            options: _github,
          ),
          '<div><a id="user-content-ok">x</a></div>\n',
        );
        expect(
          serializeResolvedHtml(
            resolveHtmlTree('<a name>x</a>', _github),
            options: _github,
          ),
          '<a name>x</a>',
        );
        expect(
          serializeResolvedHtml(
            resolveHtmlTree('<a href>x</a>', _github),
            options: _github,
          ),
          '<a href>x</a>',
        );
      },
    );
  });

  group('tree-level GitHub list nesting', () {
    // Mutation: skip `nestResolvedHtmlLists` in `resolveHtmlTree` ->
    // over-deep `li > ul` stays nested in the tree and serialized HTML.
    test('splices over-deep li > ul in HtmlTree, resets inside table/dl, and '
        'keeps root over-deep lists as hosts', () {
      final HtmlTree spliced = resolveHtmlTree(
        '<ul><li>A<ul><li>B</li></ul>tail</li></ul>',
        _github,
        inheritedListAncestry: const ListAncestry(9, 0),
      );
      final HtmlElement hostUl = spliced.root.children.single as HtmlElement;
      expect(
        serializeResolvedHtml(spliced, options: _github),
        '<ul><li>A</li><li>B</li>tail</ul>',
      );
      expect(hostUl.children, hasLength(3));

      // Table resets list ancestry: 10 outer lists + table + ul > li > ul
      // does not splice.
      final HtmlTree inTable = resolveHtmlTree(
        '<table><tbody><tr><td><ul><li>A<ul><li>B</li></ul></li></ul></td></tr></tbody></table>',
        _github,
        inheritedListAncestry: const ListAncestry(10, 0),
      );
      expect(
        serializeResolvedHtml(inTable, options: _github),
        '<table><tbody><tr><td><ul><li>A<ul><li>B</li></ul></li></ul></td></tr></tbody></table>',
      );

      // Root list with inherited 10 lists stays a host (`parentIsItem: false`).
      final HtmlTree rootHost = resolveHtmlTree(
        '<ul><li>R1</li><li>R2</li></ul>',
        _github,
        inheritedListAncestry: const ListAncestry(10, 0),
      );
      expect(
        serializeResolvedHtml(rootHost, options: _github),
        '<ul><li>R1</li><li>R2</li></ul>',
      );
    });
  });
}
