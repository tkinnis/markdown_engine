import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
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
        // The 64 unclosed keys, the keys of the 21 `<b><i><kbd>` groups
        // that fit beside the open link (21 x 3 + 1 = 64 levels), the 64 of
        // the 200 bare keys, and the key that closes itself at depth 64.
        expect('<kbd>'.allMatches(html), hasLength(64 + 21 + 64 + 1));
        // The 300 anchors of the HTML block and the one that closes itself.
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
        'caption',
        'center',
        'cite',
        'dfn',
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
  });
}
