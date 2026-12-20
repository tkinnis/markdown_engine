import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show resolveHtmlTree, serializeResolvedHtml;
import 'package:markdown_engine/src/security.dart'
    show engineHtmlBlockTags, engineHtmlPhrasingTags;
import 'package:test/test.dart';

import 'support/repo_root.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  final String root = corpusRoot;

  group('Security & Sanitization', () {
    test('sanitizes XSS vectors when sanitizeHtml is enabled', () {
      final String source = File(
        '$root/security/xss_vectors.md',
      ).readAsStringSync();
      final MarkdownDocument doc = engine.parse(
        source,
        options: const MarkdownOptions.gfm(sanitizeHtml: true),
      );
      final String html = doc.toHtml();
      final String lower = html.toLowerCase();

      expect(lower, isNot(contains('<script')));
      expect(lower, isNot(contains('<svg')));
      expect(lower, isNot(contains('<iframe')));
      expect(lower, isNot(contains('<style')));
      expect(lower, isNot(contains('onerror=')));
      expect(lower, isNot(contains('onload=')));
      expect(lower, isNot(contains('onclick=')));
      expect(lower, isNot(contains('javascript:')));
      expect(html, contains('<div>Click</div>'));
      expect(html, contains('id="fn-%22%3E%3Cscript%3Ealert(3)%3C/script%3E"'));
    });

    test(
      'blocks dangerous URL schemes including control-character obfuscation',
      () {
        final String source = File(
          '$root/security/unsafe_urls.md',
        ).readAsStringSync();
        final MarkdownDocument doc = engine.parse(
          source,
          options: const MarkdownOptions.gfm(sanitizeUrls: true),
        );
        final String html = doc.toHtml();
        final String lower = html.toLowerCase();

        expect(lower, isNot(contains('javascript:')));
        expect(lower, isNot(contains('vbscript:')));
        expect(lower, isNot(contains('data:text/html')));

        // Safe schemes remain intact.
        expect(html, contains('href="https://example.com/docs"'));
        expect(html, contains('href="http://example.com"'));
        expect(html, contains('href="mailto:security@example.com"'));
        expect(html, contains('href="#section-1"'));
        expect(html, contains('href="/docs/reference"'));
      },
    );

    test('MarkdownUrlPolicy enforces allowlists and safe data images', () {
      const MarkdownUrlPolicy strict = MarkdownUrlPolicy(
        allowedSchemes: <String>{'https'},
        allowedHosts: <String>{'docs.example.com'},
        allowRelative: false,
        allowFragments: false,
        allowSafeImageDataUrls: true,
      );

      expect(strict.isAllowed('https://docs.example.com/guide'), isTrue);
      expect(strict.isAllowed('https://evil.example.com/guide'), isFalse);
      expect(strict.isAllowed('http://docs.example.com/guide'), isFalse);
      expect(strict.isAllowed('/relative/path'), isFalse);
      expect(strict.isAllowed('#frag'), isFalse);
      expect(strict.isAllowed('data:image/png;base64,iVBORw0KGgo='), isTrue);
      expect(strict.isAllowed('data:image/svg+xml;base64,PHN2Zz4='), isFalse);
      expect(strict.isAllowed('java\x09script:alert(1)'), isFalse);
    });

    test('handles deep nesting without stack overflow or quadratic hang', () {
      final String source = File(
        '$root/security/deep_nesting.md',
      ).readAsStringSync();
      final MarkdownDocument doc = engine.parse(
        source,
        options: const MarkdownOptions.gfm(maxNestingDepth: 64),
      );
      expect(doc.blocks, isNotEmpty);
      expect(doc.toHtml(), isNotEmpty);

      // Verify block nesting never exceeds maxNestingDepth.
      int measureQuoteDepth(MarkdownBlockNode node) {
        if (node is BlockQuoteNode) {
          int maxChild = 0;
          for (final MarkdownBlockNode c in node.children) {
            final int d = measureQuoteDepth(c);
            if (d > maxChild) {
              maxChild = d;
            }
          }
          return 1 + maxChild;
        }
        return 0;
      }

      expect(measureQuoteDepth(doc.blocks.first), lessThanOrEqualTo(64));
    });

    // Mutation: drop the maxHtmlInlineDepth check in the inline HTML pairing,
    // so the 200 unclosed keys of the fixture nest 200 deep.
    test('nests unclosed inline HTML elements to maxHtmlInlineDepth', () {
      final String source = File(
        '$root/security/inline_html_nesting.md',
      ).readAsStringSync();
      int keyDepth(List<MarkdownInlineNode> nodes) {
        int depth = 0;
        List<MarkdownInlineNode> level = nodes;
        while (true) {
          final Iterable<KbdInlineNode> keys = level.whereType<KbdInlineNode>();
          if (keys.isEmpty) {
            return depth;
          }
          depth++;
          level = keys.first.children;
        }
      }

      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(source, options: options);
        final ParagraphNode keys = doc.blocks.first as ParagraphNode;
        expect(
          keyDepth(keys.children),
          MarkdownBudgets.defaultMaxHtmlInlineDepth,
        );
        final String html = doc.toHtml();
        // Past the bound an element is not drawn, but the export keeps its
        // tags: the 200 unclosed keys, the keys of the 50 `<b><i><kbd>`
        // groups, the 200 bare keys and the `<kbd/>` past 64 bold elements.
        expect('<kbd>'.allMatches(html), hasLength(200 + 50 + 200 + 1));
        // The 300 anchors of the HTML block and the `<a id="k"/>` past 64
        // bold elements.
        expect(RegExp('<a id=').allMatches(html), hasLength(300 + 1));
        // One picture of the 200 holds the image; the rest give none.
        expect('<img'.allMatches(html), hasLength(1));
        expect('<br>'.allMatches(html), hasLength(300));
        expect(doc.toPlainText(), contains('key'));
      }
    });

    test(
      'parses large table and enforces table row/column/block/html budgets',
      () {
        final String source = File(
          '$root/security/large_table.md',
        ).readAsStringSync();
        final MarkdownDocument full = engine.parse(source);
        final TableNode table = full.blocks.single as TableNode;
        expect(table.headers.length, 6);
        expect(table.rows.length, 120);

        final MarkdownDocument rowBounded = engine.parse(
          source,
          options: const MarkdownOptions.gfm(
            budgets: MarkdownBudgets(maxTableRows: 10),
          ),
        );
        final TableNode cappedTable = rowBounded.blocks.first as TableNode;
        expect(cappedTable.rows.length, 10);

        final MarkdownDocument colBounded = engine.parse(
          source,
          options: const MarkdownOptions.gfm(
            budgets: MarkdownBudgets(maxTableColumns: 3),
          ),
        );
        expect(colBounded.blocks.whereType<TableNode>(), isEmpty);

        final MarkdownDocument blockBounded = engine.parse(
          'P1\n\nP2\n\nP3\n\nP4\n\nP5\n',
          options: const MarkdownOptions.gfm(
            budgets: MarkdownBudgets(maxBlocks: 2),
          ),
        );
        expect(blockBounded.blocks.length, lessThanOrEqualTo(2));

        final MarkdownDocument htmlBounded = engine.parse(
          '<div class="a">one</div>\n\n<div class="b">two</div>\n',
          options: const MarkdownOptions.gfm(
            budgets: MarkdownBudgets(maxHtmlBytes: 20),
          ),
        );
        expect(
          htmlBounded.toHtml(),
          contains('&lt;div class=&quot;b&quot;&gt;'),
        );
      },
    );
  });

  group('engine HTML tag set', () {
    // Mutation: skip `isGithubAllowedHtmlAttr` for the engine tags in the
    // export.
    test('keeps the attribute, URL and dangerous-element rules', () {
      final RegExp handler = RegExp(r'<[a-z][^<>]*\son[a-z]+\s*=');
      final RegExp styled = RegExp(
        r'<(abbr|caption|center|cite|dfn|mark|small|u)\b[^<>]*\s(style|class)=',
      );
      for (final String name in <String>[
        'xss_vectors.md',
        'unsafe_urls.md',
        'html_tag_set_vectors.md',
      ]) {
        final String source = File('$root/security/$name').readAsStringSync();
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(
            resolveHtml: true,
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
          const MarkdownOptions.extended(
            resolveHtml: true,
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        ]) {
          final String lower = engine
              .parse(source, options: options)
              .toHtml()
              .toLowerCase();
          for (final String banned in <String>[
            '<script',
            '<svg',
            '<iframe',
            '<style',
          ]) {
            expect(lower, isNot(contains(banned)), reason: '$name $banned');
          }
          // The tag-set vectors filter `<iframe src="javascript:...">` to
          // text, which keeps the URL as text; no tag may hold one.
          final bool asText = name == 'html_tag_set_vectors.md';
          for (final String scheme in <String>[
            'javascript:',
            'vbscript:',
            'data:text/html',
          ]) {
            expect(
              RegExp(asText ? '<[a-z][^<>]*$scheme' : scheme).hasMatch(lower),
              isFalse,
              reason: '$name $scheme',
            );
          }
          expect(handler.hasMatch(lower), isFalse, reason: name);
          expect(styled.hasMatch(lower), isFalse, reason: name);
        }
      }
      expect(
        engine
            .parse(
              '<div><abbr title="t" onmouseover="x" class="c">a</abbr></div>',
              options: const MarkdownOptions(
                resolveHtml: true,
                htmlTagSet: MarkdownHtmlTagSet.engine,
              ),
            )
            .toHtml(),
        contains('<abbr title="t">a</abbr>'),
      );
    });

    // Mutation: add `script` to `engineHtmlBlockTags` (the set differs from
    // the approved one, and `<script>` loses its content).
    test('adds exactly the approved tags, and each survives', () {
      final Set<String> union = <String>{
        ...engineHtmlPhrasingTags,
        ...engineHtmlBlockTags,
      };
      expect(union, <String>{
        'abbr',
        'bdi',
        'bdo',
        'caption',
        'center',
        'cite',
        'dfn',
        'figcaption',
        'figure',
        'mark',
        'small',
        'u',
      });
      const MarkdownOptions options = MarkdownOptions(
        resolveHtml: true,
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      for (final String tag in union) {
        final String inner = '<$tag>kept</$tag>';
        final List<String> sources = <String>[
          if (tag == 'caption')
            '<div><table>$inner<tr><td>a</td></tr></table></div>'
          else if (tag == 'figcaption')
            '<div><figure>$inner</figure></div>'
          else
            '<div>$inner</div>',
          if (engineHtmlPhrasingTags.contains(tag)) 'x $inner y',
        ];
        for (final String source in sources) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          final String html = doc.toHtml();
          expect(html, contains('<$tag>'), reason: source);
          expect(html, contains('kept'), reason: source);
          expect(
            doc.toPlainText(style: MarkdownTextStyle.rendered),
            contains('kept'),
            reason: source,
          );
        }
      }
    });

    // Mutations:
    // (a) Call `applyGfmTagFilter` instead of `applyResolvedGfmTagFilter` in
    //     `buildHtmlTree` -> drops closing `&lt;/script&gt;` and
    //     `&lt;/iframe&gt;` from `toHtml()`.
    // (b) Omit `gfmTagFilter` literal-token handling in `_HtmlTokenizer.step` ->
    //     `HtmlBlockNode.resolvedBlocks` strips `<script>` and `<iframe>`
    //     subtrees instead of emitting literal tag text under `resolveHtml: true`.
    test('escapes opening and closing GFM tagfilter tags in HTML blocks under '
        'resolveHtml: true && gfmTagFilter: true while keeping strip behavior '
        'when resolveHtml or gfmTagFilter is false', () {
      final String vectors = File(
        '$root/security/html_tag_set_vectors.md',
      ).readAsStringSync();
      final String xss = File(
        '$root/security/xss_vectors.md',
      ).readAsStringSync();

      const MarkdownOptions engineResolved = MarkdownOptions(
        resolveHtml: true,
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      const MarkdownOptions githubResolved = MarkdownOptions.github();

      final MarkdownDocument engineVecDoc = engine.parse(
        vectors,
        options: engineResolved,
      );
      final String engineVecHtml = engineVecDoc.toHtml();
      expect(
        engineVecHtml,
        contains(
          '<div><center>&lt;script&gt;alert(1)&lt;/script&gt;</center></div>',
        ),
      );
      expect(
        engineVecHtml,
        contains(
          '<div><cite>&lt;iframe src="javascript:alert(1)"&gt;&lt;/iframe&gt;</cite></div>',
        ),
      );
      final String engineVecText = engineVecDoc.toPlainText(
        style: MarkdownTextStyle.rendered,
      );
      expect(engineVecText, contains('<script>alert(1)</script>'));
      expect(
        engineVecText,
        contains('<iframe src="javascript:alert(1)"></iframe>'),
      );
      final String engineHtmlBlockText = engineVecDoc.blocks
          .whereType<HtmlBlockNode>()
          .expand((HtmlBlockNode b) => b.resolvedBlocks)
          .map((MarkdownBlockNode c) => c.toPlainText())
          .join('\n');
      expect(engineHtmlBlockText, contains('<script>alert(1)</script>'));
      expect(
        engineHtmlBlockText,
        contains('<iframe src="javascript:alert(1)"></iframe>'),
      );

      final MarkdownDocument githubVecDoc = engine.parse(
        vectors,
        options: githubResolved,
      );
      final String githubVecHtml = githubVecDoc.toHtml();
      expect(
        githubVecHtml,
        contains('<div>&lt;script&gt;alert(1)&lt;/script&gt;</div>'),
      );
      expect(
        githubVecHtml,
        contains(
          '<div>&lt;iframe src="javascript:alert(1)"&gt;&lt;/iframe&gt;</div>',
        ),
      );
      final String githubVecText = githubVecDoc.toPlainText(
        style: MarkdownTextStyle.rendered,
      );
      expect(githubVecText, contains('<script>alert(1)</script>'));
      expect(
        githubVecText,
        contains('<iframe src="javascript:alert(1)"></iframe>'),
      );
      final String githubHtmlBlockText = githubVecDoc.blocks
          .whereType<HtmlBlockNode>()
          .expand((HtmlBlockNode b) => b.resolvedBlocks)
          .map((MarkdownBlockNode c) => c.toPlainText())
          .join('\n');
      expect(githubHtmlBlockText, contains('<script>alert(1)</script>'));
      expect(
        githubHtmlBlockText,
        contains('<iframe src="javascript:alert(1)"></iframe>'),
      );

      for (final MarkdownOptions opt in <MarkdownOptions>[
        engineResolved,
        githubResolved,
      ]) {
        final MarkdownDocument xssDoc = engine.parse(xss, options: opt);
        final String xssHtml = xssDoc.toHtml();
        expect(xssHtml, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
        expect(xssHtml, contains('&lt;script&gt;alert(2)&lt;/script&gt;'));
        expect(
          xssDoc.toPlainText(style: MarkdownTextStyle.rendered),
          contains('<script>alert(1)</script>'),
        );
      }

      // With resolveHtml: false or gfmTagFilter: false, HTML blocks strip
      // dangerous subtrees instead of emitting literal tag text.
      for (final MarkdownOptions strippedOpts in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions(resolveHtml: true, gfmTagFilter: false),
      ]) {
        final MarkdownDocument strippedDoc = engine.parse(
          '<div><center><script>alert(1)</script></center></div>\n\n'
          '<div><cite><iframe src="javascript:alert(1)"></iframe></cite></div>\n',
          options: strippedOpts,
        );
        final Iterable<HtmlBlockNode> htmlBlocks = strippedDoc.blocks
            .whereType<HtmlBlockNode>();
        for (final HtmlBlockNode block in htmlBlocks) {
          for (final MarkdownBlockNode child in block.resolvedBlocks) {
            expect(child.toPlainText(), isNot(contains('alert(1)')));
          }
        }
      }
    });

    // Mutations:
    // (a) Remove any of the 9 tag names (`title`, `textarea`, `style`, `xmp`,
    //     `iframe`, `noembed`, `noframes`, `script`, `plaintext`) from
    //     `gfmTagFilterNames` (`security.dart:596`) -> that tag stops escaping
    //     in `toHtml()` and `HtmlBlockNode.resolvedBlocks`.
    // (b) Evaluate `gfmTagFilter` in `_HtmlTokenizer.step` after attribute
    //     scanning (`html_block_parser.dart:2577`) or without checking
    //     `isGfmTagFilterBoundaryCodeUnit` on closing tags -> swallows `<b>`
    //     inside unclosed/quoted `<script ...>` attributes or keeps literal
    //     `</script"foo>`.
    // (c) Drop unclosed `<script` at EOF before escaping (`tagEnd == null`) ->
    //     `'<div><script'` loses `'<script'` in `resolvedBlocks`.
    test(
      'escapes all nine GFM tagfilter tags and matches applyResolvedGfmTagFilter '
      'boundary rules in resolved HTML blocks',
      () {
        const List<String> allFilteredTags = <String>[
          'title',
          'textarea',
          'style',
          'xmp',
          'iframe',
          'noembed',
          'noframes',
          'script',
          'plaintext',
        ];
        const List<MarkdownOptions> resolvedVariants = <MarkdownOptions>[
          MarkdownOptions(
            resolveHtml: true,
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
          MarkdownOptions.github(),
        ];

        for (final MarkdownOptions opt in resolvedVariants) {
          for (final String tag in allFilteredTags) {
            final MarkdownDocument doc = engine.parse(
              '<div><$tag>body</$tag></div>\n',
              options: opt,
            );
            expect(
              doc.toHtml(),
              '<div>&lt;$tag&gt;body&lt;/$tag&gt;</div>\n',
              reason: 'toHtml for <$tag> under $opt',
            );
            final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
            expect(
              html.resolvedBlocks.single.toPlainText(),
              '<$tag>body</$tag>',
              reason: 'resolvedBlocks for <$tag> under $opt',
            );
          }

          // Unclosed `<script` at EOF without `>` stays literal under
          // gfmTagFilter: true. `_HtmlOpenBlock.materializeLiteral` appends a
          // trailing `\n` to `HtmlBlockNode.literal`, which the sanitizer keeps
          // inside the auto-closed `<div>` (`<div>&lt;script\n</div>\n`); a
          // direct fragment without `\n` closes immediately at EOF.
          final MarkdownDocument unclosedDoc = engine.parse(
            '<div><script',
            options: opt,
          );
          expect(unclosedDoc.toHtml(), '<div>&lt;script\n</div>\n');
          expect(
            serializeResolvedHtml(
              resolveHtmlTree('<div><script', opt),
              options: opt,
            ),
            '<div>&lt;script</div>',
          );
          // The `div` the block leaves open reads to the end of the
          // document, which the document stream folds to an aligned block.
          final AlignedBlockNode unclosedDiv =
              unclosedDoc.blocks.single as AlignedBlockNode;
          expect(unclosedDiv.children.single.toPlainText(), '<script');

          // Opening tagfilter checks post-name boundary before attribute
          // scanning so subsequent HTML tags (`<b>`) parse identically in
          // toHtml() and resolvedBlocks.
          final MarkdownDocument unclosedAttrDoc = engine.parse(
            '<div><script a="unclosed><b>bold</b></div>\n',
            options: opt,
          );
          expect(
            unclosedAttrDoc.toHtml(),
            '<div>&lt;script a="unclosed&gt;<b>bold</b></div>\n',
          );
          final AlignedBlockNode unclosedAttrDiv =
              (unclosedAttrDoc.blocks.single as HtmlBlockNode)
                      .resolvedBlocks
                      .single
                  as AlignedBlockNode;
          final ParagraphNode unclosedAttrPara =
              unclosedAttrDiv.children.single as ParagraphNode;
          expect(
            unclosedAttrPara.children
                .whereType<StrongNode>()
                .single
                .toPlainText(),
            'bold',
          );
          expect(unclosedAttrPara.toPlainText(), '<script a="unclosed>bold');

          final MarkdownDocument quotedTagDoc = engine.parse(
            '<div><script a="<b>hi</b>">x</script></div>\n',
            options: opt,
          );
          expect(
            quotedTagDoc.toHtml(),
            '<div>&lt;script a="<b>hi</b>"&gt;x&lt;/script&gt;</div>\n',
          );
          final AlignedBlockNode quotedTagDiv =
              (quotedTagDoc.blocks.single as HtmlBlockNode)
                      .resolvedBlocks
                      .single
                  as AlignedBlockNode;
          final ParagraphNode quotedTagPara =
              quotedTagDiv.children.single as ParagraphNode;
          expect(
            quotedTagPara.children.whereType<StrongNode>().single.toPlainText(),
            'hi',
          );
          expect(quotedTagPara.toPlainText(), '<script a="hi">x</script>');

          // Closing tag without a valid tagfilter boundary (`"` is not in
          // `[\x00-\x20/>]`) is stripped in both toHtml() and resolvedBlocks,
          // while space and `/` boundaries are escaped in both.
          final MarkdownDocument nonBoundaryCloseDoc = engine.parse(
            '<div></script"foo>x</div>\n',
            options: opt,
          );
          expect(nonBoundaryCloseDoc.toHtml(), '<div>x</div>\n');
          expect(
            (nonBoundaryCloseDoc.blocks.single as HtmlBlockNode)
                .resolvedBlocks
                .single
                .toPlainText(),
            'x',
          );

          final MarkdownDocument spaceCloseDoc = engine.parse(
            '<div></script >x</div>\n',
            options: opt,
          );
          expect(spaceCloseDoc.toHtml(), '<div>&lt;/script &gt;x</div>\n');
          expect(
            (spaceCloseDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                .toPlainText(),
            '</script >x',
          );

          final MarkdownDocument slashCloseDoc = engine.parse(
            '<div></script/>x</div>\n',
            options: opt,
          );
          expect(slashCloseDoc.toHtml(), '<div>&lt;/script/&gt;x</div>\n');
          expect(
            (slashCloseDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                .toPlainText(),
            '</script/>x',
          );
        }

        // Without gfmTagFilter, unclosed `<script` at EOF is still stripped,
        // leaving only the empty enclosing `<div>`, which reads to the end of
        // the document, as an empty AlignedBlockNode.
        final AlignedBlockNode emptyDiv =
            engine
                    .parse(
                      '<div><script',
                      options: const MarkdownOptions(
                        resolveHtml: true,
                        gfmTagFilter: false,
                      ),
                    )
                    .blocks
                    .single
                as AlignedBlockNode;
        expect(emptyDiv.children, isEmpty);
      },
    );
  });

  group('Entity-encoded URI schemes and authored URI attributes', () {
    test('decodes character references in href and src before URL policy '
        'evaluation and re-escapes decoded safe attributes in export', () {
      // Mutations:
      // (a) Run the URL policy on the undecoded attribute value.
      // (b) Write the raw undecoded attribute in the HTML export.
      // (c) Write the decoded src that holds a tab.
      // (d) Keep a refused src with an empty value, as a src holding a tab
      //     in an allowed URL is kept (the block's image gains `src=""`).
      const String maliciousBlock =
          '<div>'
          '<a href="javascript&colon;alert(1)">colon link</a> '
          '<a href="java&Tab;script:alert(1)">tab link</a> '
          '<img src="javascript&colon;alert(1)" alt="colon img"> '
          '<img src="java&Tab;script:alert(1)" alt="tab img">'
          '</div>\n';
      const String maliciousInline =
          'Inline '
          '<a href="javascript&colon;alert(1)">colon link</a> '
          '<a href="java&Tab;script:alert(1)">tab link</a> '
          '<img src="javascript&colon;alert(1)" alt="colon img"> '
          '<img src="java&Tab;script:alert(1)" alt="tab img">.\n';

      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument blockDoc = engine.parse(
          maliciousBlock,
          options: opts,
        );
        final String blockHtml = blockDoc.toHtml();
        expect(blockHtml.toLowerCase(), isNot(contains('javascript')));
        expect(blockHtml, isNot(contains('href=')));
        // A src the URL policy refuses is dropped, a tab inside its scheme
        // included, as GitHub drops it.
        expect(blockHtml, isNot(contains(RegExp('src="[^"]'))));
        expect(blockHtml, contains('<img alt="tab img">'));
        expect(blockDoc.remoteImageAddresses, isEmpty);

        final AlignedBlockNode resolvedDiv =
            (blockDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        final ParagraphNode resolvedPara =
            resolvedDiv.children.single as ParagraphNode;
        final List<LinkNode> blockLinks = resolvedPara.children
            .whereType<LinkNode>()
            .toList();
        final List<ImageNode> blockImages = resolvedPara.children
            .whereType<ImageNode>()
            .toList();
        // GitHub unwraps an `a` whose `href` the policy dropped, so the
        // link texts are plain text; each image keeps its alt with no
        // address.
        expect(blockLinks, isEmpty);
        expect(resolvedPara.toPlainText(), contains('colon link tab link'));
        expect(blockImages, hasLength(2));
        for (final ImageNode img in blockImages) {
          expect(img.destination, isEmpty);
        }

        final MarkdownDocument inlineDoc = engine.parse(
          maliciousInline,
          options: opts,
        );
        final String inlineHtml = inlineDoc.toHtml();
        expect(inlineHtml.toLowerCase(), isNot(contains('javascript')));
        expect(inlineHtml, isNot(contains('href=')));
        expect(inlineHtml, isNot(contains(RegExp('src="[^"]'))));
        expect(inlineDoc.remoteImageAddresses, isEmpty);

        final ParagraphNode inlinePara =
            inlineDoc.blocks.single as ParagraphNode;
        for (final LinkNode link in inlinePara.children.whereType<LinkNode>()) {
          expect(link.destination, isEmpty);
        }
        for (final ImageNode img
            in inlinePara.children.whereType<ImageNode>()) {
          expect(img.destination, isEmpty);
        }

        // Safe entity-encoded attribute values decode first and re-escape.
        final MarkdownDocument safeExportDoc = engine.parse(
          '<div><a href="https://example.com/?q=it&apos;s&amp;k=1&amp">'
          'safe</a></div>\n',
          options: opts,
        );
        expect(
          safeExportDoc.toHtml(),
          '<div><a href="https://example.com/?q=it\'s&amp;k=1&amp;">'
          'safe</a></div>\n',
        );
        final AlignedBlockNode safeDiv =
            (safeExportDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        final ParagraphNode safePara = safeDiv.children.single as ParagraphNode;
        expect(
          (safePara.children.single as LinkNode).destination,
          "https://example.com/?q=it's&k=1&",
        );
      }

      // Default MarkdownOptions() (legacy profile): inline AST and sanitized
      // export block entity-obfuscated javascript schemes too.
      final MarkdownDocument defaultInlineDoc = engine.parse(maliciousInline);
      expect(defaultInlineDoc.remoteImageAddresses, isEmpty);
      final ParagraphNode defaultPara =
          defaultInlineDoc.blocks.single as ParagraphNode;
      for (final ImageNode img in defaultPara.children.whereType<ImageNode>()) {
        expect(img.destination, isEmpty);
      }
      final String defaultInlineHtml = defaultInlineDoc.toHtml(
        sanitizeHtml: true,
      );
      expect(defaultInlineHtml.toLowerCase(), isNot(contains('javascript')));
      expect(defaultInlineHtml, isNot(contains('href=')));
      expect(defaultInlineHtml, isNot(contains('src=')));

      final MarkdownDocument defaultBlockDoc = engine.parse(maliciousBlock);
      expect(defaultBlockDoc.remoteImageAddresses, isEmpty);
      final ParagraphNode defaultBlockPara =
          (defaultBlockDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ParagraphNode;
      for (final LinkNode link
          in defaultBlockPara.children.whereType<LinkNode>()) {
        expect(link.destination, isEmpty);
      }
      final String defaultBlockHtml = defaultBlockDoc.toHtml(
        sanitizeHtml: true,
      );
      expect(defaultBlockHtml.toLowerCase(), isNot(contains('javascript')));
      expect(defaultBlockHtml, isNot(contains('href=')));
      expect(defaultBlockHtml, isNot(contains('src=')));
    });

    test('stores authored href, src, and name in HTML-block and paragraph AST '
        'nodes and writes HTML-block attributes without percent-escaping', () {
      // Mutation: percent-escape URI attributes in the HTML-block export or in
      // the AST.
      const String captureSource =
          '<a href="https://example.com/a b">space href</a>\n'
          '\n'
          '<a href="https://example.com/\u00E9t\u00E9">non-ascii href</a>\n'
          '\n'
          '<img src="i m.png" alt="space src">\n'
          '\n'
          '<img src="\u00FC.png" alt="non-ascii src">\n'
          '\n'
          '<a name="a b">space name</a>\n'
          '\n'
          '<a name="\u00E9">non-ascii name</a>\n'
          '\n'
          'Inline: <a href="https://example.com/a b">space</a> '
          '<a href="https://example.com/\u00E9">na</a> '
          '<img src="i m.png"> <img src="\u00FC.png"> '
          '<a name="c d">n</a> <a name="\u00FC">n2</a>\n';

      const String blockHtmlSource =
          '<div>'
          '<a href="https://example.com/a b">space href</a> '
          '<a href="https://example.com/\u00E9t\u00E9">non-ascii href</a> '
          '<img src="i m.png" alt="space src"> '
          '<img src="\u00FC.png" alt="non-ascii src"> '
          '<a name="a b">space name</a> '
          '<a name="\u00E9">non-ascii name</a>'
          '</div>\n';

      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(captureSource, options: opts);
        expect(doc.blocks, hasLength(7));

        final LinkNode link0 =
            (doc.blocks[0] as ParagraphNode).children.single as LinkNode;
        expect(link0.destination, 'https://example.com/a b');

        final LinkNode link1 =
            (doc.blocks[1] as ParagraphNode).children.single as LinkNode;
        expect(link1.destination, 'https://example.com/\u00E9t\u00E9');

        final ParagraphNode imgPara2 =
            (doc.blocks[2] as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        final ImageNode img2 = imgPara2.children.single as ImageNode;
        expect(img2.destination, 'i m.png');

        final ParagraphNode imgPara3 =
            (doc.blocks[3] as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        final ImageNode img3 = imgPara3.children.single as ImageNode;
        expect(img3.destination, '\u00FC.png');

        final ParagraphNode anchorPara4 = doc.blocks[4] as ParagraphNode;
        final AnchorInlineNode anchor4 =
            anchorPara4.children.single as AnchorInlineNode;
        expect(anchor4.name, 'a b');

        final ParagraphNode anchorPara5 = doc.blocks[5] as ParagraphNode;
        final AnchorInlineNode anchor5 =
            anchorPara5.children.single as AnchorInlineNode;
        expect(anchor5.name, '\u00E9');

        final ParagraphNode inlinePara = doc.blocks[6] as ParagraphNode;
        expect(
          inlinePara.children
              .whereType<LinkNode>()
              .map((LinkNode n) => n.destination)
              .toList(),
          <String>['https://example.com/a b', 'https://example.com/\u00E9'],
        );
        expect(
          inlinePara.children
              .whereType<ImageNode>()
              .map((ImageNode n) => n.destination)
              .toList(),
          <String>['i m.png', '\u00FC.png'],
        );
        expect(
          inlinePara.children
              .whereType<AnchorInlineNode>()
              .map((AnchorInlineNode n) => n.name)
              .toList(),
          <String?>['c d', '\u00FC'],
        );

        final String exportedCapture = doc.toHtml();
        final List<String> captureLines = exportedCapture.trimRight().split(
          '\n',
        );
        expect(captureLines, hasLength(7));
        expect(captureLines[2], '<p><img src="i m.png" alt="space src"></p>');
        expect(
          captureLines[3],
          '<p><img src="\u00FC.png" alt="non-ascii src"></p>',
        );
        expect(
          captureLines[4],
          '<p><a name="user-content-a b">space name</a></p>',
        );
        expect(
          captureLines[5],
          '<p><a name="user-content-\u00E9">non-ascii name</a></p>',
        );
        expect(captureLines[6], contains('<a name="user-content-c d">n</a>'));
        expect(
          captureLines[6],
          contains('<a name="user-content-\u00FC">n2</a>'),
        );

        // HTML block export and AST for all three attributes (`href`, `src`,
        // `name`).
        final MarkdownDocument blockDoc = engine.parse(
          blockHtmlSource,
          options: opts,
        );
        final String blockHtml = blockDoc.toHtml();
        expect(blockHtml, contains('href="https://example.com/a b"'));
        expect(blockHtml, contains('href="https://example.com/\u00E9t\u00E9"'));
        expect(blockHtml, contains('src="i m.png"'));
        expect(blockHtml, contains('src="\u00FC.png"'));
        expect(blockHtml, contains('name="user-content-a b"'));
        expect(blockHtml, contains('name="user-content-\u00E9"'));
      }

      // Raw inline HTML export under sanitizeRawHtml preserves authored URI
      // attributes without percent-escaping.
      final MarkdownDocument rawSanitizedDoc = engine.parse(
        captureSource,
        options: const MarkdownOptions.gfm(sanitizeHtml: true),
      );
      final String rawSanitizedHtml = rawSanitizedDoc.toHtml();
      expect(rawSanitizedHtml, contains('href="https://example.com/a b"'));
      expect(
        rawSanitizedHtml,
        contains('href="https://example.com/\u00E9t\u00E9"'),
      );
      expect(rawSanitizedHtml, contains('href="https://example.com/\u00E9"'));
      expect(rawSanitizedHtml, contains('src="i m.png"'));
      expect(rawSanitizedHtml, contains('src="\u00FC.png"'));
      expect(rawSanitizedHtml, contains('name="c d"'));
      expect(rawSanitizedHtml, contains('name="\u00FC"'));
    });
  });
}
