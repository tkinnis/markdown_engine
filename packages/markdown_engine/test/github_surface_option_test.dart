// `MarkdownOptions.githubSurface` and its surface table.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart' show sameHtmlResolutionOptions;
import 'package:markdown_engine/src/html_block_parser.dart'
    show htmlModelTagIdOf;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/security.dart'
    show githubSurfaceFacts, htmlRemovesWithContent;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const String _realElementAutolink =
    '<div>https://example.com/x and www.example.com</div>\n'
    '\n'
    '<p>https://example.com/p and www.example.org</p>\n'
    '\n'
    'Inline <span>https://example.com/s and www.example.net</span> end.\n'
    '\n'
    'After.\n';

List<(String, String)> _linksOf(List<MarkdownInlineNode> inlines) => inlines
    .whereType<LinkNode>()
    .map((LinkNode link) => (link.destination, link.toPlainText()))
    .toList();

void main() {
  group('githubSurface option', () {
    // Mutations: omit `githubSurface` from `==`; omit it from `copyWith`;
    // default any non-comment preset to `comment`; omit it from `hashCode` or
    // `toString`.
    test(
      'defaults per preset and participates in copyWith, equality, hashCode, and toString',
      () {
        expect(
          const MarkdownOptions().githubSurface,
          MarkdownGithubSurface.fileView,
        );
        expect(
          const MarkdownOptions.commonMark().githubSurface,
          MarkdownGithubSurface.fileView,
        );
        expect(
          const MarkdownOptions.gfm().githubSurface,
          MarkdownGithubSurface.fileView,
        );
        expect(
          const MarkdownOptions.extended().githubSurface,
          MarkdownGithubSurface.fileView,
        );
        expect(
          const MarkdownOptions.github().githubSurface,
          MarkdownGithubSurface.fileView,
        );
        expect(
          const MarkdownOptions.githubComment().githubSurface,
          MarkdownGithubSurface.comment,
        );

        expect(
          const MarkdownOptions(githubSurface: MarkdownGithubSurface.comment),
          const MarkdownOptions().copyWith(
            githubSurface: MarkdownGithubSurface.comment,
          ),
        );
        expect(
          const MarkdownOptions.commonMark(
            githubSurface: MarkdownGithubSurface.comment,
          ).githubSurface,
          MarkdownGithubSurface.comment,
        );
        expect(
          const MarkdownOptions.gfm(
            githubSurface: MarkdownGithubSurface.comment,
          ).githubSurface,
          MarkdownGithubSurface.comment,
        );
        expect(
          const MarkdownOptions.extended(
            githubSurface: MarkdownGithubSurface.comment,
          ).githubSurface,
          MarkdownGithubSurface.comment,
        );

        for (final MarkdownOptions preset in const <MarkdownOptions>[
          MarkdownOptions(),
          MarkdownOptions.commonMark(),
          MarkdownOptions.gfm(),
          MarkdownOptions.extended(),
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          final MarkdownGithubSurface otherSurface =
              preset.githubSurface == MarkdownGithubSurface.fileView
              ? MarkdownGithubSurface.comment
              : MarkdownGithubSurface.fileView;
          final MarkdownOptions flipped = preset.copyWith(
            githubSurface: otherSurface,
          );
          expect(flipped.githubSurface, otherSurface);
          expect(flipped, isNot(equals(preset)));
          expect(flipped.hashCode, isNot(equals(preset.hashCode)));
          expect(
            flipped.copyWith(githubSurface: preset.githubSurface),
            equals(preset),
          );
        }

        expect(
          const MarkdownOptions.githubComment().copyWith().githubSurface,
          MarkdownGithubSurface.comment,
        );
        expect(
          const MarkdownOptions.githubComment()
              .copyWith(sanitizeHtml: false)
              .githubSurface,
          MarkdownGithubSurface.comment,
        );

        expect(
          const MarkdownOptions().toString(),
          contains('githubSurface: MarkdownGithubSurface.fileView'),
        );
        expect(
          const MarkdownOptions.githubComment().toString(),
          contains('githubSurface: MarkdownGithubSurface.comment'),
        );

        expect(githubSurfaceFacts(MarkdownGithubSurface.fileView), (
          autolinksRawHtmlText: true,
          feedsFinalNewline: true,
          removesVideo: true,
        ));
        expect(githubSurfaceFacts(MarkdownGithubSurface.comment), (
          autolinksRawHtmlText: false,
          feedsFinalNewline: false,
          removesVideo: false,
        ));
      },
    );

    // The removing set GitHub's file view and comments show: the tag
    // filter's names, which GitHub always escapes and which stay removing
    // when the filter is off, and `video` under the file view only; every
    // other element GitHub drops keeps its content. Mutations: `removesVideo`
    // true for `comment` (red: the `comment` video row); `video` removing
    // under `null` (red: its `null` row); any of the nine captured names or
    // `audio` in the set (red on its row); a tag-filter name dropped from
    // the set (red on its row).
    test('htmlRemovesWithContent: the tag filter names, and video under the '
        'file view', () {
      const List<MarkdownGithubSurface?> surfaces = <MarkdownGithubSurface?>[
        MarkdownGithubSurface.fileView,
        MarkdownGithubSurface.comment,
        null,
      ];
      const List<String> tagFilter = <String>[
        'script',
        'style',
        'iframe',
        'title',
        'textarea',
        'xmp',
        'noembed',
        'noframes',
        'plaintext',
      ];
      const List<String> kept = <String>[
        'applet',
        'button',
        'form',
        'noscript',
        'object',
        'option',
        'select',
        'svg',
        'template',
        'audio',
      ];
      final Map<(String, MarkdownGithubSurface?), bool> expected =
          <(String, MarkdownGithubSurface?), bool>{
            for (final MarkdownGithubSurface? surface in surfaces) ...{
              for (final String name in tagFilter) (name, surface): true,
              for (final String name in kept) (name, surface): false,
              ('video', surface): surface == MarkdownGithubSurface.fileView,
            },
          };
      expect(<(String, MarkdownGithubSurface?), bool>{
        for (final (String name, MarkdownGithubSurface? surface)
            in expected.keys)
          (name, surface): htmlRemovesWithContent(
            htmlModelTagIdOf(name),
            surface,
          ),
      }, expected);
    });

    // Mutations: omit `githubSurface` from `MarkdownOptions.==` (so `plan`
    // returns `incremental` and `parseIncremental` skips `_fullReparseUnwindowed`);
    // omit `githubSurface` from `_sameHtmlResolutionConfig` (so
    // `reconcileBlockIds` keeps the previous `fileView` fragment).
    test(
      'changing githubSurface routes IncrementalMarkdownParser to a full reparse',
      () {
        const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: _engine,
        );
        const MarkdownOptions fileOptions = MarkdownOptions.github();
        final MarkdownOptions commentOptions = fileOptions.copyWith(
          githubSurface: MarkdownGithubSurface.comment,
        );
        final MarkdownDocument previous = _engine.parse(
          _realElementAutolink,
          options: fileOptions,
        );

        expect(
          parser.plan(previous, _realElementAutolink, options: fileOptions),
          MarkdownReparsePlan.incremental,
        );
        expect(
          parser.plan(previous, _realElementAutolink, options: commentOptions),
          MarkdownReparsePlan.full,
        );

        final HtmlBlockNode previousDiv =
            previous.blocks.first as HtmlBlockNode;
        expect(
          sameHtmlResolutionOptions(previousDiv, fileOptions.copyWith()),
          isTrue,
        );
        expect(sameHtmlResolutionOptions(previousDiv, commentOptions), isFalse);

        final HtmlBlockNode unresolvedDiv =
            _engine.parse('<div>x</div>').blocks.single as HtmlBlockNode;
        expect(
          sameHtmlResolutionOptions(
            unresolvedDiv,
            const MarkdownOptions(githubSurface: MarkdownGithubSurface.comment),
          ),
          isTrue,
        );

        final IncrementalParseResult result = parser.parseIncremental(
          _realElementAutolink,
          previousDocument: previous,
          options: commentOptions,
        );
        expect(fellBackToFullParse(result), isTrue);
        expect(result.reusedBlockCount, 0);
        expect(result.reparsedBlockCount, previous.blocks.length);
        expect(result.document.options, commentOptions);

        final HtmlBlockNode reparsedDiv =
            result.document.blocks.first as HtmlBlockNode;
        final AlignedBlockNode reparsedAligned =
            reparsedDiv.resolvedBlocks.single as AlignedBlockNode;
        final ParagraphNode reparsedPara =
            reparsedAligned.children.single as ParagraphNode;
        expect(_linksOf(reparsedPara.children), isEmpty);

        // An edit above the `<div>` moves it, so block-id reconciliation
        // rebinds the moved block instead of keeping it in place.
        const String lead = 'Lead.\n\n';
        final IncrementalParseResult shifted = parser.parseIncremental(
          '$lead$_realElementAutolink',
          previousDocument: previous,
          options: commentOptions,
        );
        final HtmlBlockNode shiftedDiv =
            shifted.document.blocks[1] as HtmlBlockNode;
        expect(shiftedDiv.span, isNot(previousDiv.span));
        final AlignedBlockNode shiftedAligned =
            shiftedDiv.resolvedBlocks.single as AlignedBlockNode;
        final ParagraphNode shiftedPara =
            shiftedAligned.children.single as ParagraphNode;
        expect(_linksOf(shiftedPara.children), isEmpty);
        expect(
          shifted.document.toHtml(),
          startsWith(
            '<p>Lead.</p>\n'
            '<div>https://example.com/x and www.example.com</div>\n',
          ),
        );
      },
    );

    // Mutations: read `fileView`'s row for every surface (the comment case
    // links raw-HTML text); drop the view gate in `_HtmlAstBuilder` (the view
    // links raw-HTML text under comment while the export does not); drop the
    // export gate in `sanitizeGithubHtmlFragment` (the export links raw-HTML
    // text under comment).
    test(
      'autolinks raw-HTML text under fileView and leaves it unlinked under comment while keeping inline Markdown autolinks in both',
      () {
        final MarkdownDocument fileDoc = _engine.parse(
          _realElementAutolink,
          options: const MarkdownOptions.github(),
        );
        expect(fileDoc.blocks, hasLength(4));

        final AlignedBlockNode fileDiv =
            (fileDoc.blocks[0] as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        final ParagraphNode fileDivPara =
            fileDiv.children.single as ParagraphNode;
        expect(_linksOf(fileDivPara.children), <(String, String)>[
          ('https://example.com/x', 'https://example.com/x'),
          ('http://www.example.com', 'www.example.com'),
        ]);

        final ParagraphNode fileRawPara =
            (fileDoc.blocks[1] as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        expect(_linksOf(fileRawPara.children), <(String, String)>[
          ('https://example.com/p', 'https://example.com/p'),
          ('http://www.example.org', 'www.example.org'),
        ]);

        final ParagraphNode fileInlinePara = fileDoc.blocks[2] as ParagraphNode;
        expect(_linksOf(fileInlinePara.children), <(String, String)>[
          ('https://example.com/s', 'https://example.com/s'),
          ('http://www.example.net', 'www.example.net'),
        ]);

        expect(
          fileDoc.toHtml(),
          '<div><a href="https://example.com/x">https://example.com/x</a> and '
          '<a href="http://www.example.com">www.example.com</a></div>\n'
          '<p><a href="https://example.com/p">https://example.com/p</a> and '
          '<a href="http://www.example.org">www.example.org</a></p>\n'
          '<p>Inline <span><a href="https://example.com/s">'
          'https://example.com/s</a> and '
          '<a href="http://www.example.net">www.example.net</a></span> end.'
          '</p>\n'
          '<p>After.</p>\n',
        );

        final MarkdownDocument commentDoc = _engine.parse(
          _realElementAutolink,
          options: const MarkdownOptions.githubComment(),
        );
        expect(commentDoc.blocks, hasLength(4));

        final AlignedBlockNode commentDiv =
            (commentDoc.blocks[0] as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        final ParagraphNode commentDivPara =
            commentDiv.children.single as ParagraphNode;
        expect(_linksOf(commentDivPara.children), isEmpty);
        expect(
          commentDivPara.toPlainText(),
          'https://example.com/x and www.example.com',
        );

        final ParagraphNode commentRawPara =
            (commentDoc.blocks[1] as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        expect(_linksOf(commentRawPara.children), isEmpty);
        expect(
          commentRawPara.toPlainText(),
          'https://example.com/p and www.example.org',
        );

        final ParagraphNode commentInlinePara =
            commentDoc.blocks[2] as ParagraphNode;
        expect(_linksOf(commentInlinePara.children), <(String, String)>[
          ('https://example.com/s', 'https://example.com/s'),
          ('http://www.example.net', 'www.example.net'),
        ]);

        expect(
          commentDoc.toHtml(),
          '<div>https://example.com/x and www.example.com</div>\n'
          '<p>https://example.com/p and www.example.org</p>\n'
          '<p>Inline <span><a href="https://example.com/s">'
          'https://example.com/s</a> and '
          '<a href="http://www.example.net">www.example.net</a></span> end.'
          '</p>\n'
          '<p>After.</p>\n',
        );
      },
    );

    // Mutations: drop `options.gfmAutolinks` from either gate (fileView with
    // autolinks off links); drop the skip-depth condition from the export gate
    // (the `<code>` text links); write fostered table text to the table's own
    // buffer instead of the foster buffer (the text moves into the table).
    test('the surface gate keeps the autolink option, skipped tags and '
        'fostered table text as they are on each surface', () {
      const String skipped =
          '<div><code>https://example.com/c</code> https://example.com/d</div>\n';
      const String fostered =
          '<table>https://example.com/f<tr><td>https://example.com/g</td></tr>'
          '</table>\n';

      String exportOf(String markdown, MarkdownOptions options) =>
          _engine.parse(markdown, options: options).toHtml();
      List<(String, String)> viewLinksOf(
        String markdown,
        MarkdownOptions options,
      ) {
        final HtmlBlockNode block =
            _engine.parse(markdown, options: options).blocks.single
                as HtmlBlockNode;
        final MarkdownBlockNode root = block.resolvedBlocks.single;
        final ParagraphNode paragraph = root is AlignedBlockNode
            ? root.children.single as ParagraphNode
            : root as ParagraphNode;
        return _linksOf(paragraph.children);
      }

      const MarkdownOptions fileView = MarkdownOptions.github();
      const MarkdownOptions comment = MarkdownOptions.githubComment();
      final MarkdownOptions fileViewWithoutAutolinks = fileView.copyWith(
        gfmAutolinks: false,
      );

      expect(viewLinksOf(skipped, fileView), <(String, String)>[
        ('https://example.com/d', 'https://example.com/d'),
      ]);
      expect(
        exportOf(skipped, fileView),
        '<div>\n<code>https://example.com/c</code> '
        '<a href="https://example.com/d">https://example.com/d</a></div>\n',
      );
      for (final MarkdownOptions unlinked in <MarkdownOptions>[
        comment,
        fileViewWithoutAutolinks,
      ]) {
        expect(viewLinksOf(skipped, unlinked), isEmpty);
        expect(
          exportOf(skipped, unlinked),
          '<div>\n<code>https://example.com/c</code> '
          'https://example.com/d</div>\n',
        );
      }

      expect(
        exportOf(fostered, fileView),
        '<a href="https://example.com/f">https://example.com/f</a>'
        '<table><tbody><tr><td>'
        '<a href="https://example.com/g">https://example.com/g</a>'
        '</td></tr></tbody></table>\n',
      );
      for (final MarkdownOptions unlinked in <MarkdownOptions>[
        comment,
        fileViewWithoutAutolinks,
      ]) {
        expect(
          exportOf(fostered, unlinked),
          'https://example.com/f'
          '<table><tbody><tr><td>https://example.com/g</td></tr></tbody>'
          '</table>\n',
        );
      }
    });
  });
}
