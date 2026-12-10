import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show Phase1Result, ResumableBoundaryTable, parseNormalizedBlocks;
import 'package:markdown_engine/src/document.dart'
    show cachedResumableBoundaries;
import 'package:markdown_engine/src/frontmatter.dart'
    show ParsedFrontmatter, frontmatterOpenerChar, tryParseFrontmatter;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart'
    show
        debugResetStreamingCounters,
        debugStreamingFrozenListItems,
        debugStreamingRestarts;
import 'package:markdown_engine/src/unicode.dart'
    show byteOrderMarkCodeUnit, isByteOrderMark, leadingBomOffset;
import 'package:test/test.dart';

import 'support/line_invariants.dart'
    show allPaths, lineInvariantFailures, renderedTextFailures;
import 'support/streamed_table_oracle.dart'
    show
        StreamOracleTally,
        boundaryRecords,
        checkStreamedDocument,
        finishedDocumentDifference,
        recordDiff;

typedef _BomCase = ({
  String name,
  String source,
  String defaultHtml,
  String gfmHtml,
  String cmHtml,
  List<Type> defaultBlocks,
  List<Type> gfmBlocks,
  List<Type> cmBlocks,
});

const MarkdownOptions _defaultOpts = MarkdownOptions();
const MarkdownOptions _gfmOpts = MarkdownOptions.gfm();
const MarkdownOptions _cmOpts = MarkdownOptions.commonMark();

const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('default', _defaultOpts),
  ('gfm', _gfmOpts),
  ('commonMark', _cmOpts),
];

List<String> _fixedWidthChunks(String source, int width) {
  final List<String> out = <String>[];
  for (int i = 0; i < source.length; i += width) {
    final int end = i + width > source.length ? source.length : i + width;
    out.add(source.substring(i, end));
  }
  return out;
}

void _expectStreamChunkParity(
  List<String> chunks,
  MarkdownOptions options,
  String label,
) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final String fullText = chunks.join();
  final MarkdownDocument fullFinal = engine.parse(fullText);
  final bool singleLeadingBom =
      fullText.isNotEmpty &&
      isByteOrderMark(fullText.codeUnitAt(0)) &&
      (fullText.length < 2 || !isByteOrderMark(fullText.codeUnitAt(1)));
  final StreamingMarkdownController? plainController = singleLeadingBom
      ? StreamingMarkdownController(options: options)
      : null;
  bool strippedFirstBom = false;

  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  for (int i = 0; i < chunks.length; i++) {
    final String chunk = chunks[i];
    controller.append(chunk);
    if (plainController != null) {
      String plainChunk = chunk;
      if (!strippedFirstBom && chunk.isNotEmpty) {
        plainChunk = chunk.substring(1);
        strippedFirstBom = true;
      }
      plainController.append(plainChunk);
      expect(
        controller.currentDocument.toHtml(),
        plainController.currentDocument.toHtml(),
        reason: '$label chunk $i plain-stream html parity',
      );
      expect(
        controller.currentDocument.blocks
            .map((MarkdownBlockNode b) => b.span)
            .toList(),
        plainController.currentDocument.blocks
            .map((MarkdownBlockNode b) => b.span.shift(1, 0))
            .toList(),
        reason: '$label chunk $i plain-stream span parity',
      );
    }
    final MarkdownDocument fullAtChunk = engine.parse(controller.buffer);
    final String buf = controller.buffer;
    final bool unterminatedCloserAfterSettle =
        options.frontmatter &&
        controller.settledBlockCount > 0 &&
        controller.currentDocument.frontmatter == null &&
        fullAtChunk.frontmatter != null &&
        buf.isNotEmpty &&
        buf.codeUnitAt(buf.length - 1) != 0x0A &&
        buf.codeUnitAt(buf.length - 1) != 0x0D;
    if (unterminatedCloserAfterSettle) {
      // StreamingMarkdownController restarts on a terminated closer line during
      // append and checks an unterminated closing line in finish().
      final StreamingMarkdownController sub = StreamingMarkdownController(
        options: options,
      );
      for (int j = 0; j <= i; j++) {
        sub.append(chunks[j]);
      }
      expect(
        finishedDocumentDifference(sub.finish(), fullAtChunk),
        isEmpty,
        reason: '$label chunk $i finish at unterminated closer',
      );
    } else {
      expect(
        controller.currentDocument.toHtml(),
        fullAtChunk.toHtml(),
        reason: '$label chunk $i html',
      );
      expect(
        controller.currentDocument.blocks
            .map((MarkdownBlockNode b) => b.span)
            .toList(),
        fullAtChunk.blocks.map((MarkdownBlockNode b) => b.span).toList(),
        reason: '$label chunk $i spans',
      );
    }
  }
  final MarkdownDocument finished = controller.finish();
  expect(
    finishedDocumentDifference(finished, fullFinal),
    isEmpty,
    reason: '$label finish parity',
  );
  final ResumableBoundaryTable? streamedTable = cachedResumableBoundaries(
    finished,
  );
  if (streamedTable != null) {
    expect(
      recordDiff(
        boundaryRecords(streamedTable),
        boundaryRecords(cachedResumableBoundaries(fullFinal)),
      ),
      isEmpty,
      reason: '$label boundary table parity',
    );
  }
}

void main() {
  test(
    'every document-starting block and frontmatter variant skips one leading U+FEFF across default, gfm, and commonMark',
    () {
      // Mutations guarded here:
      // - Omitting `isByteOrderMark` / `leadingBomOffset` in `parseBlocks`
      //   fails `'\uFEFF# H\n'`.
      // - Omitting BOM skipping in `frontmatterOpenerChar` fails
      //   `'\uFEFF---\ntitle: x\n---\n# H\n'` and `'\uFEFF---\n\n---\n# H\n'`.
      // - Hardcoding `startOffset: 0` in `tryParseFrontmatter` fails
      //   `FrontmatterNode.span.startOffset == 1` on YAML and TOML inputs.
      // - Looping `while (isByteOrderMark(...))` instead of skipping at most
      //   one BOM fails `'\uFEFF\uFEFF# H\n'`.
      // - Stripping `0xFEFF` in `normalizeMarkdownSource` fails `'\n\uFEFF# H\n'`
      //   and `HeadingNode.span.startOffset == 1` on `'\uFEFF# H\n'`.
      // - Omitting `baseOffset == 0 && baseLine == 1` in `parseBlocks` fails
      //   `'Term\n: Def\n\n    \uFEFF# NotHeading\n'`.
      expect(byteOrderMarkCodeUnit, 0xFEFF);
      expect(isByteOrderMark(0xFEFF), isTrue);
      expect(isByteOrderMark(0x20), isFalse);
      expect(leadingBomOffset(''), 0);
      expect(leadingBomOffset('# H\n'), 0);
      expect(leadingBomOffset('\uFEFF# H\n'), 1);
      expect(leadingBomOffset('\uFEFF\uFEFF# H\n'), 1);

      const List<_BomCase> cases = <_BomCase>[
        (
          name: 'YAML frontmatter',
          source: '\uFEFF---\ntitle: x\n---\n# H\n',
          defaultHtml: '<h1>H</h1>\n',
          gfmHtml: '<hr />\n<h2>title: x</h2>\n<h1>H</h1>\n',
          cmHtml: '<hr />\n<h2>title: x</h2>\n<h1>H</h1>\n',
          defaultBlocks: <Type>[FrontmatterNode, HeadingNode],
          gfmBlocks: <Type>[ThematicBreakNode, HeadingNode, HeadingNode],
          cmBlocks: <Type>[ThematicBreakNode, HeadingNode, HeadingNode],
        ),
        (
          name: 'YAML opener with blank line 2',
          source: '\uFEFF---\n\n---\n# H\n',
          defaultHtml: '<hr />\n<hr />\n<h1>H</h1>\n',
          gfmHtml: '<hr />\n<hr />\n<h1>H</h1>\n',
          cmHtml: '<hr />\n<hr />\n<h1>H</h1>\n',
          defaultBlocks: <Type>[
            ThematicBreakNode,
            ThematicBreakNode,
            HeadingNode,
          ],
          gfmBlocks: <Type>[ThematicBreakNode, ThematicBreakNode, HeadingNode],
          cmBlocks: <Type>[ThematicBreakNode, ThematicBreakNode, HeadingNode],
        ),
        (
          name: 'TOML frontmatter',
          source: '\uFEFF+++\ntitle = 1\n+++\n# H\n',
          defaultHtml: '<h1>H</h1>\n',
          gfmHtml: '<p>+++\ntitle = 1\n+++</p>\n<h1>H</h1>\n',
          cmHtml: '<p>+++\ntitle = 1\n+++</p>\n<h1>H</h1>\n',
          defaultBlocks: <Type>[FrontmatterNode, HeadingNode],
          gfmBlocks: <Type>[ParagraphNode, HeadingNode],
          cmBlocks: <Type>[ParagraphNode, HeadingNode],
        ),
        (
          name: 'TOML opener with blank line 2',
          source: '\uFEFF+++\n\ntitle = 1\n+++\n# H\n',
          defaultHtml: '<h1>H</h1>\n',
          gfmHtml: '<p>+++</p>\n<p>title = 1\n+++</p>\n<h1>H</h1>\n',
          cmHtml: '<p>+++</p>\n<p>title = 1\n+++</p>\n<h1>H</h1>\n',
          defaultBlocks: <Type>[FrontmatterNode, HeadingNode],
          gfmBlocks: <Type>[ParagraphNode, ParagraphNode, HeadingNode],
          cmBlocks: <Type>[ParagraphNode, ParagraphNode, HeadingNode],
        ),
        (
          name: 'ATX heading',
          source: '\uFEFF# H\n',
          defaultHtml: '<h1>H</h1>\n',
          gfmHtml: '<h1>H</h1>\n',
          cmHtml: '<h1>H</h1>\n',
          defaultBlocks: <Type>[HeadingNode],
          gfmBlocks: <Type>[HeadingNode],
          cmBlocks: <Type>[HeadingNode],
        ),
        (
          name: 'Setext heading',
          source: '\uFEFFSetext\n===\n',
          defaultHtml: '<h1>Setext</h1>\n',
          gfmHtml: '<h1>Setext</h1>\n',
          cmHtml: '<h1>Setext</h1>\n',
          defaultBlocks: <Type>[HeadingNode],
          gfmBlocks: <Type>[HeadingNode],
          cmBlocks: <Type>[HeadingNode],
        ),
        (
          name: 'Bullet list',
          source: '\uFEFF- item\n',
          defaultHtml: '<ul>\n<li>item</li>\n</ul>\n',
          gfmHtml: '<ul>\n<li>item</li>\n</ul>\n',
          cmHtml: '<ul>\n<li>item</li>\n</ul>\n',
          defaultBlocks: <Type>[ListNode],
          gfmBlocks: <Type>[ListNode],
          cmBlocks: <Type>[ListNode],
        ),
        (
          name: 'Ordered list',
          source: '\uFEFF1. item\n',
          defaultHtml: '<ol>\n<li>item</li>\n</ol>\n',
          gfmHtml: '<ol>\n<li>item</li>\n</ol>\n',
          cmHtml: '<ol>\n<li>item</li>\n</ol>\n',
          defaultBlocks: <Type>[ListNode],
          gfmBlocks: <Type>[ListNode],
          cmBlocks: <Type>[ListNode],
        ),
        (
          name: 'Indented code (4 spaces)',
          source: '\uFEFF    code\n',
          defaultHtml: '<pre><code>code\n</code></pre>\n',
          gfmHtml: '<pre><code>code\n</code></pre>\n',
          cmHtml: '<pre><code>code\n</code></pre>\n',
          defaultBlocks: <Type>[CodeBlockNode],
          gfmBlocks: <Type>[CodeBlockNode],
          cmBlocks: <Type>[CodeBlockNode],
        ),
        (
          name: 'Indented code (tab)',
          source: '\uFEFF\tcode\n',
          defaultHtml: '<pre><code>code\n</code></pre>\n',
          gfmHtml: '<pre><code>code\n</code></pre>\n',
          cmHtml: '<pre><code>code\n</code></pre>\n',
          defaultBlocks: <Type>[CodeBlockNode],
          gfmBlocks: <Type>[CodeBlockNode],
          cmBlocks: <Type>[CodeBlockNode],
        ),
        (
          name: 'Indented code (3 spaces + tab column measurement)',
          source: '\uFEFF   \tcode\n',
          defaultHtml: '<pre><code>code\n</code></pre>\n',
          gfmHtml: '<pre><code>code\n</code></pre>\n',
          cmHtml: '<pre><code>code\n</code></pre>\n',
          defaultBlocks: <Type>[CodeBlockNode],
          gfmBlocks: <Type>[CodeBlockNode],
          cmBlocks: <Type>[CodeBlockNode],
        ),
        (
          name: 'Fenced code',
          source: '\uFEFF```dart\nx\n```\n',
          defaultHtml: '<pre><code class="language-dart">x\n</code></pre>\n',
          gfmHtml: '<pre><code class="language-dart">x\n</code></pre>\n',
          cmHtml: '<pre><code class="language-dart">x\n</code></pre>\n',
          defaultBlocks: <Type>[CodeBlockNode],
          gfmBlocks: <Type>[CodeBlockNode],
          cmBlocks: <Type>[CodeBlockNode],
        ),
        (
          name: 'Thematic break',
          source: '\uFEFF***\n',
          defaultHtml: '<hr />\n',
          gfmHtml: '<hr />\n',
          cmHtml: '<hr />\n',
          defaultBlocks: <Type>[ThematicBreakNode],
          gfmBlocks: <Type>[ThematicBreakNode],
          cmBlocks: <Type>[ThematicBreakNode],
        ),
        (
          name: 'GFM table',
          source: '\uFEFF| a |\n| - |\n',
          defaultHtml:
              '<table>\n<thead>\n<tr>\n<th>a</th>\n</tr>\n</thead>\n</table>\n',
          gfmHtml:
              '<table>\n<thead>\n<tr>\n<th>a</th>\n</tr>\n</thead>\n</table>\n',
          cmHtml: '<p>| a |\n| - |</p>\n',
          defaultBlocks: <Type>[TableNode],
          gfmBlocks: <Type>[TableNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'HTML block',
          source: '\uFEFF<div>x</div>\n',
          defaultHtml: '<div>x</div>\n',
          gfmHtml: '<div>x</div>\n',
          cmHtml: '<div>x</div>\n',
          defaultBlocks: <Type>[HtmlBlockNode],
          gfmBlocks: <Type>[HtmlBlockNode],
          cmBlocks: <Type>[HtmlBlockNode],
        ),
        (
          name: 'HTML block with GFM tagfilter',
          source: '\uFEFF<title>x</title>\n',
          defaultHtml: '&lt;title>x</title>\n',
          gfmHtml: '&lt;title>x</title>\n',
          cmHtml: '<title>x</title>\n',
          defaultBlocks: <Type>[HtmlBlockNode],
          gfmBlocks: <Type>[HtmlBlockNode],
          cmBlocks: <Type>[HtmlBlockNode],
        ),
        (
          name: 'Details block',
          source:
              '\uFEFF<details>\n<summary>S</summary>\n\nBody\n\n</details>\n',
          defaultHtml:
              '<details>\n<summary>S</summary>\n<p>Body</p>\n</details>\n',
          gfmHtml: '<details>\n<summary>S</summary>\n<p>Body</p>\n</details>\n',
          cmHtml: '<details>\n<summary>S</summary>\n<p>Body</p>\n</details>\n',
          defaultBlocks: <Type>[DetailsBlockNode],
          gfmBlocks: <Type>[HtmlBlockNode, ParagraphNode, HtmlBlockNode],
          cmBlocks: <Type>[HtmlBlockNode, ParagraphNode, HtmlBlockNode],
        ),
        (
          name: 'Figure block',
          source:
              '\uFEFF<figure>\n\nBody\n\n<figcaption>C</figcaption>\n</figure>\n',
          defaultHtml:
              '<figure>\n<p>Body</p>\n<figcaption>C</figcaption>\n</figure>\n',
          gfmHtml:
              '<figure>\n<p>Body</p>\n<figcaption>C</figcaption>\n</figure>\n',
          cmHtml:
              '<figure>\n<p>Body</p>\n<figcaption>C</figcaption>\n</figure>\n',
          defaultBlocks: <Type>[FigureBlockNode],
          gfmBlocks: <Type>[HtmlBlockNode, ParagraphNode, HtmlBlockNode],
          cmBlocks: <Type>[HtmlBlockNode, ParagraphNode, HtmlBlockNode],
        ),
        (
          name: 'Aligned block',
          source: '\uFEFF<div align="center">\n\nBody\n\n</div>\n',
          defaultHtml: '<div align="center">\n<p>Body</p>\n</div>\n',
          gfmHtml: '<div align="center">\n<p>Body</p>\n</div>\n',
          cmHtml: '<div align="center">\n<p>Body</p>\n</div>\n',
          defaultBlocks: <Type>[AlignedBlockNode],
          gfmBlocks: <Type>[HtmlBlockNode, ParagraphNode, HtmlBlockNode],
          cmBlocks: <Type>[HtmlBlockNode, ParagraphNode, HtmlBlockNode],
        ),
        (
          name: 'Block quote',
          source: '\uFEFF> quote\n',
          defaultHtml: '<blockquote>\n<p>quote</p>\n</blockquote>\n',
          gfmHtml: '<blockquote>\n<p>quote</p>\n</blockquote>\n',
          cmHtml: '<blockquote>\n<p>quote</p>\n</blockquote>\n',
          defaultBlocks: <Type>[BlockQuoteNode],
          gfmBlocks: <Type>[BlockQuoteNode],
          cmBlocks: <Type>[BlockQuoteNode],
        ),
        (
          name: 'Footnote definition',
          source: '\uFEFF[^1]: two words\n\nText[^1]\n',
          defaultHtml:
              '<p>Text<sup class="footnote-ref"><a href="#fn-1" id="fnref-1" data-footnote-ref>1</a></sup></p>\n'
              '<section class="footnotes" data-footnotes>\n'
              '<ol>\n'
              '<li id="fn-1">\n'
              '<p>two words <a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">\u21A9</a></p>\n'
              '</li>\n'
              '</ol>\n'
              '</section>\n',
          gfmHtml:
              '<p>Text<sup class="footnote-ref"><a href="#fn-1" id="fnref-1" data-footnote-ref>1</a></sup></p>\n'
              '<section class="footnotes" data-footnotes>\n'
              '<ol>\n'
              '<li id="fn-1">\n'
              '<p>two words <a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">\u21A9</a></p>\n'
              '</li>\n'
              '</ol>\n'
              '</section>\n',
          cmHtml: '<p>[^1]: two words</p>\n<p>Text[^1]</p>\n',
          defaultBlocks: <Type>[ParagraphNode, FootnoteSectionNode],
          gfmBlocks: <Type>[ParagraphNode, FootnoteSectionNode],
          cmBlocks: <Type>[ParagraphNode, ParagraphNode],
        ),
        (
          name: 'Link reference definition',
          source: '\uFEFF[ref]: /url\n\n[ref]\n',
          defaultHtml: '<p><a href="/url">ref</a></p>\n',
          gfmHtml: '<p><a href="/url">ref</a></p>\n',
          cmHtml: '<p><a href="/url">ref</a></p>\n',
          defaultBlocks: <Type>[ParagraphNode],
          gfmBlocks: <Type>[ParagraphNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'Abbreviation definition',
          source: '\uFEFF*[HTML]: HyperText\n\nHTML\n',
          defaultHtml: '<p><abbr title="HyperText">HTML</abbr></p>\n',
          gfmHtml: '<p>*[HTML]: HyperText</p>\n<p>HTML</p>\n',
          cmHtml: '<p>*[HTML]: HyperText</p>\n<p>HTML</p>\n',
          defaultBlocks: <Type>[ParagraphNode],
          gfmBlocks: <Type>[ParagraphNode, ParagraphNode],
          cmBlocks: <Type>[ParagraphNode, ParagraphNode],
        ),
        (
          name: 'Alert',
          source: '\uFEFF> [!NOTE]\n> body\n',
          defaultHtml:
              '<div class="markdown-alert markdown-alert-note">\n'
              '<p class="markdown-alert-title">Note</p>\n'
              '<p>body</p>\n'
              '</div>\n',
          gfmHtml: '<blockquote>\n<p>[!NOTE]\nbody</p>\n</blockquote>\n',
          cmHtml: '<blockquote>\n<p>[!NOTE]\nbody</p>\n</blockquote>\n',
          defaultBlocks: <Type>[AlertNode],
          gfmBlocks: <Type>[BlockQuoteNode],
          cmBlocks: <Type>[BlockQuoteNode],
        ),
        (
          name: 'Math block',
          source: '\uFEFF\$\$\nx + 1\n\$\$\n',
          defaultHtml:
              '<div class="math math-display">\$\$\nx + 1\n\$\$</div>\n',
          gfmHtml: '<p>\$\$\nx + 1\n\$\$</p>\n',
          cmHtml: '<p>\$\$\nx + 1\n\$\$</p>\n',
          defaultBlocks: <Type>[MathBlockNode],
          gfmBlocks: <Type>[ParagraphNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'Definition list',
          source: '\uFEFFTerm\n: Definition\n',
          defaultHtml: '<dl>\n<dt>Term</dt>\n<dd>Definition</dd>\n</dl>\n',
          gfmHtml: '<p>Term\n: Definition</p>\n',
          cmHtml: '<p>Term\n: Definition</p>\n',
          defaultBlocks: <Type>[DefinitionListNode],
          gfmBlocks: <Type>[ParagraphNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'BOM-only',
          source: '\uFEFF',
          defaultHtml: '',
          gfmHtml: '',
          cmHtml: '',
          defaultBlocks: <Type>[],
          gfmBlocks: <Type>[],
          cmBlocks: <Type>[],
        ),
        (
          name: 'BOM + LF',
          source: '\uFEFF\n',
          defaultHtml: '',
          gfmHtml: '',
          cmHtml: '',
          defaultBlocks: <Type>[],
          gfmBlocks: <Type>[],
          cmBlocks: <Type>[],
        ),
        (
          name: 'BOM + spaces',
          source: '\uFEFF   ',
          defaultHtml: '',
          gfmHtml: '',
          cmHtml: '',
          defaultBlocks: <Type>[],
          gfmBlocks: <Type>[],
          cmBlocks: <Type>[],
        ),
        (
          name: 'Two leading BOMs',
          source: '\uFEFF\uFEFF# H\n',
          defaultHtml: '<p>\uFEFF# H</p>\n',
          gfmHtml: '<p>\uFEFF# H</p>\n',
          cmHtml: '<p>\uFEFF# H</p>\n',
          defaultBlocks: <Type>[ParagraphNode],
          gfmBlocks: <Type>[ParagraphNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'BOM on line 2 (non-zero offset)',
          source: '\n\uFEFF# H\n',
          defaultHtml: '<p>\uFEFF# H</p>\n',
          gfmHtml: '<p>\uFEFF# H</p>\n',
          cmHtml: '<p>\uFEFF# H</p>\n',
          defaultBlocks: <Type>[ParagraphNode],
          gfmBlocks: <Type>[ParagraphNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'Mid-paragraph BOM',
          source: 'a\uFEFFb\n',
          defaultHtml: '<p>a\uFEFFb</p>\n',
          gfmHtml: '<p>a\uFEFFb</p>\n',
          cmHtml: '<p>a\uFEFFb</p>\n',
          defaultBlocks: <Type>[ParagraphNode],
          gfmBlocks: <Type>[ParagraphNode],
          cmBlocks: <Type>[ParagraphNode],
        ),
        (
          name: 'CRLF + BOM YAML frontmatter',
          source: '\uFEFF---\r\ntitle: x\r\n---\r\n# H\r\n',
          defaultHtml: '<h1>H</h1>\n',
          gfmHtml: '<hr />\n<h2>title: x</h2>\n<h1>H</h1>\n',
          cmHtml: '<hr />\n<h2>title: x</h2>\n<h1>H</h1>\n',
          defaultBlocks: <Type>[FrontmatterNode, HeadingNode],
          gfmBlocks: <Type>[ThematicBreakNode, HeadingNode, HeadingNode],
          cmBlocks: <Type>[ThematicBreakNode, HeadingNode, HeadingNode],
        ),
      ];

      for (final c in cases) {
        for (final (String presetName, MarkdownOptions opts) in _presets) {
          final String expectedHtml = switch (presetName) {
            'default' => c.defaultHtml,
            'gfm' => c.gfmHtml,
            _ => c.cmHtml,
          };
          final List<Type> expectedBlocks = switch (presetName) {
            'default' => c.defaultBlocks,
            'gfm' => c.gfmBlocks,
            _ => c.cmBlocks,
          };
          final MarkdownDocument doc = const MarkdownEngine().parse(
            c.source,
            options: opts,
          );
          expect(
            doc.toHtml(),
            expectedHtml,
            reason: '${c.name} ($presetName): html',
          );
          expect(
            doc.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
            expectedBlocks,
            reason: '${c.name} ($presetName): block types',
          );
          expect(
            doc.source,
            c.source,
            reason: '${c.name} ($presetName): source preserved',
          );
        }
      }

      // Verify FrontmatterNode offsets, raw text, entries, and bodyStartOffset.
      const String yamlSrc = '\uFEFF---\ntitle: x\n---\n# H\n';
      expect(frontmatterOpenerChar(yamlSrc), 0x2D);
      final ParsedFrontmatter yamlParsed = tryParseFrontmatter(yamlSrc)!;
      expect(
        yamlParsed.node.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 18,
          startLine: 1,
          endLine: 3,
        ),
      );
      expect(yamlParsed.bodyStartOffset, 18);
      expect(yamlParsed.bodyStartLine, 4);
      final MarkdownDocument yamlDoc = const MarkdownEngine().parse(yamlSrc);
      expect(yamlDoc.frontmatter?.format, 'yaml');
      expect(yamlDoc.frontmatter?.raw, 'title: x');
      expect(yamlDoc.frontmatter?['title'], 'x');
      expect(
        (yamlDoc.blocks[0] as FrontmatterNode).span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 18,
          startLine: 1,
          endLine: 3,
        ),
      );
      expect(
        (yamlDoc.blocks[1] as HeadingNode).span,
        const SourceSpan(
          startOffset: 18,
          endOffset: 22,
          startLine: 4,
          endLine: 4,
        ),
      );
      expect((yamlDoc.blocks[1] as HeadingNode).slug, 'h');

      // YAML at EOF without trailing LF.
      const String yamlEofSrc = '\uFEFF---\ntitle: x\n---';
      final ParsedFrontmatter yamlEof = tryParseFrontmatter(yamlEofSrc)!;
      expect(
        yamlEof.node.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 17,
          startLine: 1,
          endLine: 3,
        ),
      );
      expect(yamlEof.bodyStartOffset, 17);
      expect(yamlEof.bodyStartLine, 3);

      // TOML frontmatter offsets and entries.
      const String tomlSrc = '\uFEFF+++\ntitle = 1\n+++\n# H\n';
      expect(frontmatterOpenerChar(tomlSrc), 0x2B);
      final ParsedFrontmatter tomlParsed = tryParseFrontmatter(tomlSrc)!;
      expect(
        tomlParsed.node.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 19,
          startLine: 1,
          endLine: 3,
        ),
      );
      expect(tomlParsed.bodyStartOffset, 19);
      expect(tomlParsed.bodyStartLine, 4);
      final MarkdownDocument tomlDoc = const MarkdownEngine().parse(tomlSrc);
      expect(tomlDoc.frontmatter?.format, 'toml');
      expect(tomlDoc.frontmatter?.raw, 'title = 1');
      expect(tomlDoc.frontmatter?['title'], 1);
      expect(
        (tomlDoc.blocks[1] as HeadingNode).span,
        const SourceSpan(
          startOffset: 19,
          endOffset: 23,
          startLine: 4,
          endLine: 4,
        ),
      );

      // YAML opener with blank line 2 must reject frontmatter.
      expect(frontmatterOpenerChar('\uFEFF---\n\n---\n# H\n'), 0);
      expect(
        const MarkdownEngine().parse('\uFEFF---\n\n---\n# H\n').frontmatter,
        isNull,
      );

      // Link definition span, footnote, heading slug, and double-BOM span.
      final MarkdownDocument linkDoc = const MarkdownEngine().parse(
        '\uFEFF[ref]: /url\n\n[ref]\n',
      );
      expect(
        linkDoc.linkDefinitions['ref']!.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 12,
          startLine: 1,
          endLine: 1,
        ),
      );
      final MarkdownDocument fnDoc = const MarkdownEngine().parse(
        '\uFEFF[^1]: two words\n\nText[^1]\n',
      );
      expect(fnDoc.footnotes.length, 1);
      expect(fnDoc.footnotes.single.label, '1');

      final MarkdownDocument doubleBomDoc = const MarkdownEngine().parse(
        '\uFEFF\uFEFF# H\n',
      );
      expect(
        doubleBomDoc.blocks.single.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 6,
          startLine: 1,
          endLine: 1,
        ),
      );

      final MarkdownDocument defListDoc = const MarkdownEngine().parse(
        '\uFEFFTerm\n: Definition\n',
      );
      expect(
        defListDoc.blocks.single.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 19,
          startLine: 1,
          endLine: 2,
        ),
      );

      // Nested `parseBlocks` inside definition-list indented sub-block must
      // NOT skip a U+FEFF because `baseOffset > 0` and `baseLine > 1`.
      const String nestedSubBlockSrc =
          'Term\n: Def\n\n    \uFEFF# NotHeading\n';
      final MarkdownDocument nestedSubDoc = const MarkdownEngine().parse(
        nestedSubBlockSrc,
      );
      expect(
        nestedSubDoc.toHtml(),
        '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n<p>\uFEFF# NotHeading</p>\n</dd>\n</dl>\n',
      );
    },
  );

  test(
    'source spans, CRLF offset maps, lineOf, blockPathAtLine, toPlainText, and renderedTextOf count leading BOM without emitting it',
    () {
      // Mutations guarded here:
      // - Shifting spans by `0` or stripping BOM before
      //   `normalizeMarkdownSource` fails `span == unbommed.shift(1, 0)` and
      //   `sourceOffsetOf(18) == 21` on CRLF YAML frontmatter.
      // - Measuring first-line tab stops before skipping the BOM fails
      //   `'\uFEFF   \tcode\n'` (tab must advance 1 column from column 3 to 4,
      //   producing `literal == 'code\n'`, not `'\tcode\n'`).
      // - Allowing `U+FEFF` into AST text or rendered maps fails the
      //   `!contains('\uFEFF')` checks on `toPlainText` and `renderedTextOf`.
      const List<String> docs = <String>[
        '---\ntitle: x\n---\n# Heading\n\nBody **bold** and `code`.\n\n- one\n- two\n',
        '+++\ntitle = 1\n+++\n> [!NOTE]\n> Alert text\n\n| a | b |\n| - | - |\n| 1 | 2 |\n',
        'Setext\n===\n\n[^1]: footnote body\n\nRef[^1]\n',
        'Term\n: Definition\n\n\$\$\nx + 1\n\$\$\n',
        '   \tcode\n',
      ];

      for (final String d in docs) {
        for (final (String presetName, MarkdownOptions opts) in _presets) {
          final MarkdownDocument plain = const MarkdownEngine().parse(
            d,
            options: opts,
          );
          final MarkdownDocument bommed = const MarkdownEngine().parse(
            '\uFEFF$d',
            options: opts,
          );

          expect(bommed.toHtml(), plain.toHtml(), reason: '$presetName html');
          expect(
            bommed.toPlainText(style: MarkdownTextStyle.source),
            plain.toPlainText(style: MarkdownTextStyle.source),
            reason: '$presetName source plain text',
          );
          expect(
            bommed.toPlainText(style: MarkdownTextStyle.rendered),
            plain.toPlainText(style: MarkdownTextStyle.rendered),
            reason: '$presetName rendered plain text',
          );
          expect(
            bommed.toPlainText(style: MarkdownTextStyle.source),
            isNot(contains('\uFEFF')),
          );
          expect(
            bommed.toPlainText(style: MarkdownTextStyle.rendered),
            isNot(contains('\uFEFF')),
          );

          final List<List<MarkdownBlockNode>> plainPaths = allPaths(plain);
          final List<List<MarkdownBlockNode>> bomPaths = allPaths(bommed);
          expect(
            bomPaths.length,
            plainPaths.length,
            reason: '$presetName block path count',
          );
          for (int i = 0; i < plainPaths.length; i++) {
            final MarkdownBlockNode pb = plainPaths[i].last;
            final MarkdownBlockNode bb = bomPaths[i].last;
            expect(
              bb.runtimeType,
              pb.runtimeType,
              reason: '$presetName path[$i] type',
            );
            expect(
              bb.span,
              pb.span.shift(1, 0),
              reason: '$presetName path[$i] shifted span',
            );
            expect(
              bommed.lineOf(bomPaths[i], 0.0),
              plain.lineOf(plainPaths[i], 0.0),
              reason: '$presetName path[$i] lineOf(0)',
            );
            expect(
              bommed.lineOf(bomPaths[i], 1.0),
              plain.lineOf(plainPaths[i], 1.0),
              reason: '$presetName path[$i] lineOf(1)',
            );

            final MarkdownRenderedText rt = bommed.renderedTextOf(bb);
            expect(rt.text, isNot(contains('\uFEFF')));
            expect(rt.text, plain.renderedTextOf(pb).text);
            for (final MarkdownRenderedSpan span in rt.spans) {
              if (span.inline != null && span.inline!.span != SourceSpan.zero) {
                expect(
                  span.inline!.span.startOffset,
                  greaterThanOrEqualTo(1),
                  reason: '$presetName path[$i] inline span offset',
                );
              }
            }
          }

          final int lineCount = d.split('\n').length;
          for (int line = 1; line <= lineCount; line++) {
            final List<MarkdownBlockNode> pp = plain.blockPathAtLine(line);
            final List<MarkdownBlockNode> bp = bommed.blockPathAtLine(line);
            expect(
              bp.map((MarkdownBlockNode b) => b.runtimeType).toList(),
              pp.map((MarkdownBlockNode b) => b.runtimeType).toList(),
              reason: '$presetName blockPathAtLine($line)',
            );
          }

          expect(
            lineInvariantFailures(bommed, '$presetName bom'),
            isEmpty,
            reason: '$presetName line invariants',
          );
          expect(
            renderedTextFailures(bommed, '$presetName bom'),
            isEmpty,
            reason: '$presetName rendered text invariants',
          );
        }
      }

      // First-line tab stop after skipped BOM: 3 spaces + tab == 4 columns.
      final MarkdownDocument tabCodeDoc = const MarkdownEngine().parse(
        '\uFEFF   \tcode\n',
      );
      final CodeBlockNode tabCode = tabCodeDoc.blocks.single as CodeBlockNode;
      expect(tabCode.literal, 'code\n');
      expect(
        tabCode.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 10,
          startLine: 1,
          endLine: 1,
        ),
      );

      // CRLF + BOM sourceOffsetOf / normalizedOffsetOf round-trip.
      const String crlfSrc = '\uFEFF---\r\ntitle: x\r\n---\r\n# H\r\nPara\r\n';
      final MarkdownDocument crlfDoc = const MarkdownEngine().parse(crlfSrc);
      expect(
        (crlfDoc.blocks[0] as FrontmatterNode).span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 18,
          startLine: 1,
          endLine: 3,
        ),
      );
      expect(crlfDoc.sourceOffsetOf(0), 0);
      expect(crlfDoc.sourceOffsetOf(1), 1);
      expect(crlfDoc.sourceOffsetOf(18), 21);
      expect(crlfDoc.sourceOffsetOf(22), 26);
      expect(crlfDoc.sourceOffsetOf(27), 32);
      for (int normOff = 0; normOff <= 27; normOff++) {
        final int rawOff = crlfDoc.sourceOffsetOf(normOff);
        expect(crlfDoc.normalizedOffsetOf(rawOff), normOff);
      }
    },
  );

  test(
    'streaming parity across 1-char chunks, split BOM+fence chunks, empty chunks, settled blocks, frozen list items, fast paths, frontmatter closer restarts, replaceText, and maxBlocks: 0',
    () {
      // Mutations guarded here:
      // - Omitting BOM handling in `ReusableNormalizedBlockParser.parse` fails
      //   `append('\uFEFF')` + `append('# H\n')`.
      // - Keeping `bodyStartOffset == 0` instead of `frontmatterNode == null`
      //   in `_recordedIdleInBlankRun` (`block_parser.dart:870`, `951`) emits
      //   a spurious `(2, 2)` boundary on `'\uFEFF\n\nPara\n\nPara 2\n'`.
      // - Keeping `bodyStartOffset == 0` instead of `frontmatterNode == null`
      //   in `_afterBlankLine` (`block_parser.dart:872`, `954`) leaves
      //   `runRecorded == true` across line 1 and drops offset `6` to emit
      //   `[0, 7, 13]` instead of `[0, 6, 7, 13]` on
      //   `'\uFEFF# H\n\n\nPara\n\nPara 2\n'`.
      // - Leaving `stop == 0` instead of `stop == leadingBomOffset(tailSlice)`
      //   in `streaming.dart:2395` throws an assertion error on
      //   `append('\uFEFF+++\na = 1')` and `append('\uFEFF---\n')` under
      //   `MarkdownBudgets(maxBlocks: 0)`.
      const List<String> streamInputs = <String>[
        '\uFEFF---\ntitle: x\n---\n# H\n\nPara\n',
        '\uFEFF---\n\n---\n# H\n',
        '\uFEFF+++\ntitle = 1\n+++\n# H\n\nPara\n',
        '\uFEFF# H\n\nPara\n',
        '\uFEFFSetext\n===\n\nPara\n',
        '\uFEFF- item 1\n- item 2\n',
        '\uFEFF1. item 1\n2. item 2\n',
        '\uFEFF    code\n',
        '\uFEFF\tcode\n',
        '\uFEFF```dart\nx\n```\n',
        '\uFEFF***\n\nPara\n',
        '\uFEFF| a |\n| - |\n| 1 |\n',
        '\uFEFF<div>x</div>\n',
        '\uFEFF> quote\n',
        '\uFEFF[^1]: two words\n\nText[^1]\n',
        '\uFEFF[ref]: /url\n\n[ref]\n',
        '\uFEFF> [!NOTE]\n> body\n',
        '\uFEFF\$\$\nx + 1\n\$\$\n',
        '\uFEFFTerm\n: Definition\n',
        '\uFEFF',
        '\uFEFF\n',
        '\uFEFF\uFEFF# H\n',
        '\n\uFEFF# H\n',
        '\uFEFF---\r\ntitle: x\r\n---\r\n# H\r\n',
      ];

      for (final String input in streamInputs) {
        for (final (String presetName, MarkdownOptions opts) in _presets) {
          _expectStreamChunkParity(
            _fixedWidthChunks(input, 1),
            opts,
            '$presetName 1-char',
          );
          _expectStreamChunkParity(
            _fixedWidthChunks(input, 2),
            opts,
            '$presetName 2-char',
          );
        }
      }

      // Split BOM + fence chunks and empty chunks after BOM.
      _expectStreamChunkParity(
        const <String>['\uFEFF', '---', '\ntitle: x\n', '---', '\n# H\n'],
        _defaultOpts,
        'split BOM+YAML fence',
      );
      _expectStreamChunkParity(
        const <String>['\uFEFF', '', '# H\n\nPara\n'],
        _defaultOpts,
        'BOM + empty chunk',
      );
      final StreamingMarkdownController emptyAfterBom =
          StreamingMarkdownController();
      emptyAfterBom.append('\uFEFF');
      int notifications = 0;
      emptyAfterBom.addListener(() => notifications++);
      final MarkdownDocument beforeEmpty = emptyAfterBom.currentDocument;
      final MarkdownDocument afterEmpty = emptyAfterBom.append('');
      expect(identical(afterEmpty, beforeEmpty), isTrue);
      expect(notifications, 0);

      // Fast-tail append paths after leading BOM.
      const List<List<String>> fastTailCases = <List<String>>[
        <String>['\uFEFFhello', ' world'],
        <String>['\uFEFF> a', ' b'],
        <String>['\uFEFF- a', ' b'],
        <String>['\uFEFF```\nx', 'y', '\n```\n'],
        <String>['\uFEFF| a |\n| - |\n', '| 1 |\n'],
      ];
      for (final List<String> chunks in fastTailCases) {
        _expectStreamChunkParity(chunks, _defaultOpts, 'fast-tail $chunks');
      }

      // Open-list item freezing with leading BOM.
      debugResetStreamingCounters();
      final StreamingMarkdownController listStream =
          StreamingMarkdownController();
      listStream.append('\uFEFF- one\n- two\n- three');
      expect(debugStreamingFrozenListItems, greaterThan(0));
      final ListNode firstList =
          listStream.currentDocument.blocks.single as ListNode;
      final ListItemNode frozenItem0 = firstList.items[0];
      listStream.append('\n- four\n');
      final ListNode secondList =
          listStream.currentDocument.blocks.single as ListNode;
      expect(identical(secondList.items[0], frozenItem0), isTrue);
      final MarkdownDocument listFinished = listStream.finish();
      final MarkdownDocument listFull = const MarkdownEngine().parse(
        listStream.buffer,
      );
      expect(finishedDocumentDifference(listFinished, listFull), isEmpty);

      // Unclosed-then-closed BOM frontmatter settles blocks, then discards via
      // the two-notification `settledPrefixBlockCount == 0` sequence. The bare
      // `Para` line makes this body invalid YAML, so the parser keeps the raw
      // frontmatter text with empty structured `entries`.
      debugResetStreamingCounters();
      final StreamingMarkdownController fmRestart =
          StreamingMarkdownController();
      fmRestart.append('\uFEFF---\ntitle: x\n\n# Body\n\nPara\n');
      expect(fmRestart.settledPrefixBlockCount, greaterThan(0));
      final List<int> prefixHistory = <int>[];
      fmRestart.addListener(
        () => prefixHistory.add(fmRestart.settledPrefixBlockCount),
      );
      fmRestart.append('---\n# Real\n\nNext\n');
      expect(debugStreamingRestarts, 1);
      expect(prefixHistory.length, 2);
      expect(prefixHistory[0], 0);
      expect(prefixHistory[1], 2);
      final MarkdownFrontmatter? fmRaw = fmRestart.currentDocument.frontmatter;
      expect(fmRaw, isNotNull);
      expect(fmRaw!.entries, isEmpty);
      expect(fmRaw.raw, 'title: x\n\n# Body\n\nPara');
      final MarkdownDocument fmFinished = fmRestart.finish();
      final MarkdownDocument fmFull = const MarkdownEngine().parse(
        fmRestart.buffer,
      );
      expect(fmRaw, fmFull.frontmatter);
      expect(finishedDocumentDifference(fmFinished, fmFull), isEmpty);
      expect(
        recordDiff(
          boundaryRecords(cachedResumableBoundaries(fmFinished)),
          boundaryRecords(cachedResumableBoundaries(fmFull)),
        ),
        isEmpty,
      );

      // Valid-YAML BOM frontmatter restart exercises the same two-notification
      // discard sequence and preserves structured `entries` (`title == 'x'`).
      debugResetStreamingCounters();
      final StreamingMarkdownController fmValidRestart =
          StreamingMarkdownController();
      fmValidRestart.append('\uFEFF---\ntitle: x\n\n# Body\n\nauthor: Ada\n');
      expect(fmValidRestart.settledPrefixBlockCount, greaterThan(0));
      final List<int> validPrefixHistory = <int>[];
      fmValidRestart.addListener(
        () => validPrefixHistory.add(fmValidRestart.settledPrefixBlockCount),
      );
      fmValidRestart.append('---\n# Real\n\nNext\n');
      expect(debugStreamingRestarts, 1);
      expect(validPrefixHistory.length, 2);
      expect(validPrefixHistory[0], 0);
      expect(validPrefixHistory[1], 2);
      final MarkdownFrontmatter? fmValid =
          fmValidRestart.currentDocument.frontmatter;
      expect(fmValid, isNotNull);
      expect(fmValid!['title'], 'x');
      expect(fmValid['author'], 'Ada');
      expect(fmValid.raw, 'title: x\n\n# Body\n\nauthor: Ada');
      final MarkdownDocument fmValidFinished = fmValidRestart.finish();
      final MarkdownDocument fmValidFull = const MarkdownEngine().parse(
        fmValidRestart.buffer,
      );
      expect(fmValid, fmValidFull.frontmatter);
      expect(finishedDocumentDifference(fmValidFinished, fmValidFull), isEmpty);
      expect(
        recordDiff(
          boundaryRecords(cachedResumableBoundaries(fmValidFinished)),
          boundaryRecords(cachedResumableBoundaries(fmValidFull)),
        ),
        isEmpty,
      );

      // `replaceText`: inserting or deleting a leading BOM after settled blocks
      // fires the discard signal; appending after the settled prefix keeps it.
      final StreamingMarkdownController repl = StreamingMarkdownController();
      repl.append('# H\n\nPara 1\n\nPara 2\n');
      expect(repl.settledPrefixBlockCount, greaterThan(0));
      final List<int> insertBomPrefixes = <int>[];
      void recordPrefix() =>
          insertBomPrefixes.add(repl.settledPrefixBlockCount);
      repl.addListener(recordPrefix);
      repl.replaceText('\uFEFF# H\n\nPara 1\n\nPara 2\n');
      expect(insertBomPrefixes.first, 0);
      expect(
        repl.currentDocument.toHtml(),
        const MarkdownEngine().parse(repl.buffer).toHtml(),
      );
      insertBomPrefixes.clear();
      repl.replaceText('\uFEFF# H\n\nPara 1\n\nPara 2\n\nPara 3\n');
      expect(insertBomPrefixes, isNot(contains(0)));
      insertBomPrefixes.clear();
      repl.replaceText('# H\n\nPara 1\n\nPara 2\n\nPara 3\n');
      expect(insertBomPrefixes.first, 0);
      repl.removeListener(recordPrefix);
      final MarkdownDocument replFinished = repl.finish();
      expect(
        finishedDocumentDifference(
          replFinished,
          const MarkdownEngine().parse(repl.buffer),
        ),
        isEmpty,
      );

      // Exact ResumableBoundaryTable parity on `'\uFEFF\n\nPara\n\nPara 2\n'`
      // (kills keeping `bodyStartOffset == 0` instead of
      // `frontmatterNode == null` in `_recordedIdleInBlankRun`).
      const String blankAfterBom = '\uFEFF\n\nPara\n\nPara 2\n';
      for (final (String presetName, MarkdownOptions opts) in _presets) {
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final MarkdownDocument fullBlank = eng.parse(blankAfterBom);
        final List<List<int>> fullRecs = boundaryRecords(
          cachedResumableBoundaries(fullBlank),
        );
        expect(fullRecs.map((List<int> r) => r[0]).toList(), <int>[
          0,
          3,
          9,
        ], reason: '$presetName full blank-after-BOM offsets');
        expect(fullRecs.map((List<int> r) => r[1]).toList(), <int>[
          1,
          3,
          5,
        ], reason: '$presetName full blank-after-BOM lines');
        expect(fullRecs.map((List<int> r) => r[2]).toList(), <int>[
          0,
          0,
          1,
        ], reason: '$presetName full blank-after-BOM block indexes');

        final StreamingMarkdownController blankStream =
            StreamingMarkdownController(options: opts);
        blankStream.append('\uFEFF\n\nPara\n\n');
        blankStream.append('Para 2\n');
        final MarkdownDocument finishedBlank = blankStream.finish();
        final StreamOracleTally tally = StreamOracleTally();
        checkStreamedDocument(
          tally,
          eng,
          finishedBlank,
          blankAfterBom,
          Random(1),
          4,
          'blankAfterBom ($presetName)',
        );
        expect(
          tally.failures,
          isEmpty,
          reason: '$presetName oracle: ${tally.failures}',
        );
        final List<List<int>> streamRecs = boundaryRecords(
          cachedResumableBoundaries(finishedBlank),
        );
        expect(streamRecs.map((List<int> r) => r[0]).toList(), <int>[
          0,
          3,
          9,
        ], reason: '$presetName streamed blank-after-BOM offsets');
      }

      // Exact ResumableBoundaryTable parity on
      // `'\uFEFF# H\n\n\nPara\n\nPara 2\n'` (kills keeping
      // `bodyStartOffset == 0` instead of `frontmatterNode == null` in
      // `_afterBlankLine` at `block_parser.dart:872` and `954`, which drops
      // offset 6 to emit `[0, 7, 13]` instead of `[0, 6, 7, 13]`).
      const String headingTwoBlanksAfterBom = '\uFEFF# H\n\n\nPara\n\nPara 2\n';
      for (final (String presetName, MarkdownOptions opts) in _presets) {
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final MarkdownDocument fullHeadingBlanks = eng.parse(
          headingTwoBlanksAfterBom,
        );
        final List<List<int>> fullRecs = boundaryRecords(
          cachedResumableBoundaries(fullHeadingBlanks),
        );
        expect(fullRecs.map((List<int> r) => r[0]).toList(), <int>[
          0,
          6,
          7,
          13,
        ], reason: '$presetName full BOM heading + two blanks offsets');
        expect(fullRecs.map((List<int> r) => r[1]).toList(), <int>[
          1,
          3,
          4,
          6,
        ], reason: '$presetName full BOM heading + two blanks lines');
        expect(fullRecs.map((List<int> r) => r[2]).toList(), <int>[
          0,
          1,
          1,
          2,
        ], reason: '$presetName full BOM heading + two blanks block indexes');

        final StreamingMarkdownController headingBlanksStream =
            StreamingMarkdownController(options: opts);
        headingBlanksStream.append('\uFEFF# H\n\n\nPara\n\n');
        headingBlanksStream.append('Para 2\n');
        final MarkdownDocument finishedHeadingBlanks = headingBlanksStream
            .finish();
        final StreamOracleTally tally = StreamOracleTally();
        checkStreamedDocument(
          tally,
          eng,
          finishedHeadingBlanks,
          headingTwoBlanksAfterBom,
          Random(2),
          4,
          'headingTwoBlanksAfterBom ($presetName)',
        );
        expect(
          tally.failures,
          isEmpty,
          reason: '$presetName oracle: ${tally.failures}',
        );
        final List<List<int>> streamRecs = boundaryRecords(
          cachedResumableBoundaries(finishedHeadingBlanks),
        );
        expect(streamRecs.map((List<int> r) => r[0]).toList(), <int>[
          0,
          6,
          7,
          13,
        ], reason: '$presetName streamed BOM heading + two blanks offsets');
        expect(streamRecs.map((List<int> r) => r[1]).toList(), <int>[
          1,
          3,
          4,
          6,
        ], reason: '$presetName streamed BOM heading + two blanks lines');
        expect(
          streamRecs.map((List<int> r) => r[2]).toList(),
          <int>[0, 1, 1, 2],
          reason: '$presetName streamed BOM heading + two blanks block indexes',
        );
      }

      // `maxBlocks: 0` with unterminated second line after BOM-prefixed opener
      // (kills leaving `stop == 0` in `streaming.dart:2395`).
      const MarkdownOptions zeroBlockOpts = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 0),
      );
      final StreamingMarkdownController zeroToml = StreamingMarkdownController(
        options: zeroBlockOpts,
      );
      zeroToml.append('\uFEFF+++\na = 1');
      expect(zeroToml.currentDocument.blocks, isEmpty);
      zeroToml.append('\n+++\n# H\n');
      expect(zeroToml.currentDocument.frontmatter?['a'], 1);
      expect(zeroToml.currentDocument.blocks, isEmpty);
      expect(
        finishedDocumentDifference(
          zeroToml.finish(),
          const MarkdownEngine().parse(zeroToml.buffer, options: zeroBlockOpts),
        ),
        isEmpty,
      );

      final StreamingMarkdownController zeroYaml = StreamingMarkdownController(
        options: zeroBlockOpts,
      );
      zeroYaml.append('\uFEFF---\n');
      expect(zeroYaml.currentDocument.blocks, isEmpty);
      zeroYaml.append('title: x\n---\n# H\n');
      expect(zeroYaml.currentDocument.frontmatter?['title'], 'x');
      expect(zeroYaml.currentDocument.blocks, isEmpty);
      expect(
        finishedDocumentDifference(
          zeroYaml.finish(),
          const MarkdownEngine().parse(zeroYaml.buffer, options: zeroBlockOpts),
        ),
        isEmpty,
      );
    },
  );

  test(
    'incremental plan and parseIncremental parity, boundary tables, blockId stability, and reuse counts across BOM insert, delete, and offset 0/1 edits',
    () {
      // Mutations guarded here:
      // - Omitting `engine._lastRecordedOffset = bodyStartOffset` records
      //   `(1, 1)` and causes `'\uFEFF# H\n\nPara 2\n'` ->
      //   `'\uFEFF---\ntitle: x\n---\n\nPara 2\n'` to resume at `1` and miss
      //   frontmatter.
      // - Omitting `(docOff == 0 || source.codeUnitAt(docOff - 1) == 0x0A)` at
      //   `block_parser.dart:2552` records a spurious `(1, 1)` boundary on
      //   `'a\n\n# H\n'` -> replace `[0, 3)` with `'\uFEFF'` -> `'\uFEFF# H\n'`.
      // - Gating convergence on `docOff > 0` at `block_parser.dart:2552`
      //   blocks convergence at `docOff == 0` on non-BOM prefix deletions
      //   (`'same\n\nsame\n\nc\n'` -> `'same\n\nc\n'`, `'a\n\nb\n\nc\n'` ->
      //   `'b\n\nc\n'`, `'p0\n\np1\n\n\np2\n\np3\n'` -> `'p2\n\np3\n'`),
      //   changing `reusedBlockCount` / `reparsedBlockCount` from `2 / 0` to
      //   `1 / 1` and mis-assigning the surviving first block's identity.
      // - Mutating `startAfterBlank = true` at `block_parser.dart:2490` to
      //   `engineStartOffset == 0` drops offset `6` and emits `[0, 7]` instead
      //   of `[0, 6, 7]` on `'a\n'` -> `'\uFEFF# H\n\n\nPara\n'`.
      // - Omitting `&& (srcLen == 0 || source.codeUnitAt(srcLen - 1) == 0x0A)`
      //   in `processLinesWithConvergence` (`block_parser.dart:2611`) converges
      //   at EOF `1` and splices a spurious `(1, 1)` boundary on `'a\n\n'` ->
      //   replace `[0, 3)` with `'\uFEFF'` -> `'\uFEFF'`.
      // - Omitting `i == 0 && isByteOrderMark(cu)` in `_isPrecededByBlankLine`
      //   (`incremental.dart:958`) makes `plan()` return `.full` instead of
      //   `.incremental` on `'   \n# H\n'` -> `'\uFEFF   \n# H\n'`.
      // - Omitting BOM handling in `parseNormalizedBlocks` fails direct
      //   `parseNormalizedBlocks('\uFEFF# H\n', const MarkdownOptions())`.
      const MarkdownEngine engine = MarkdownEngine();
      final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
        engine: engine,
      );

      void expectIncrementalParity(
        IncrementalParseResult res,
        String newSource,
        String label,
      ) {
        final MarkdownDocument full = engine.parse(newSource);
        expect(
          finishedDocumentDifference(res.document, full),
          isEmpty,
          reason: '$label document parity',
        );
        expect(
          recordDiff(
            boundaryRecords(cachedResumableBoundaries(res.document)),
            boundaryRecords(cachedResumableBoundaries(full)),
          ),
          isEmpty,
          reason: '$label boundary table parity',
        );
      }

      // 1. Insert U+FEFF at offset 0 of a 3-paragraph document (explicit edit
      // and diff-inferred without edit).
      const String threeParas = 'Para 1\n\nPara 2\n\nPara 3\n';
      const String bomThreeParas = '\uFEFF$threeParas';
      final MarkdownDocument prev3 = engine.parse(threeParas);
      const MarkdownTextEdit insertBomEdit = MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 0,
        newEndOffset: 1,
      );
      expect(
        inc.plan(prev3, bomThreeParas, edit: insertBomEdit),
        MarkdownReparsePlan.incremental,
      );
      final IncrementalParseResult insRes = inc.parseIncremental(
        bomThreeParas,
        previousDocument: prev3,
        edit: insertBomEdit,
      );
      expect(fellBackToFullParse(insRes), isFalse);
      expect(insRes.reusedBlockCount, 2);
      expect(insRes.reparsedBlockCount, 1);
      for (int i = 0; i < 3; i++) {
        expect(insRes.document.blocks[i].blockId, prev3.blocks[i].blockId);
        expect(
          insRes.document.blocks[i].contentIdentity,
          prev3.blocks[i].contentIdentity,
        );
      }
      expectIncrementalParity(insRes, bomThreeParas, 'insert BOM explicit');

      final IncrementalParseResult insInferred = inc.parseIncremental(
        bomThreeParas,
        previousDocument: prev3,
      );
      expect(fellBackToFullParse(insInferred), isFalse);
      expect(insInferred.reusedBlockCount, 2);
      expect(insInferred.reparsedBlockCount, 1);
      expectIncrementalParity(
        insInferred,
        bomThreeParas,
        'insert BOM inferred',
      );

      // 2. Delete U+FEFF at [0, 1) from the 3-paragraph document.
      const MarkdownTextEdit deleteBomEdit = MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 1,
        newEndOffset: 0,
      );
      expect(
        inc.plan(insRes.document, threeParas, edit: deleteBomEdit),
        MarkdownReparsePlan.incremental,
      );
      final IncrementalParseResult delRes = inc.parseIncremental(
        threeParas,
        previousDocument: insRes.document,
        edit: deleteBomEdit,
      );
      expect(fellBackToFullParse(delRes), isFalse);
      expect(delRes.reusedBlockCount, 2);
      expect(delRes.reparsedBlockCount, 1);
      for (int i = 0; i < 3; i++) {
        expect(delRes.document.blocks[i].blockId, prev3.blocks[i].blockId);
      }
      expectIncrementalParity(delRes, threeParas, 'delete BOM explicit');

      // 3. Insert and delete U+FEFF at offset 0 on a frontmatter document.
      const String fmDocSrc = '---\ntitle: x\n---\n# H\n\nPara\n';
      const String bomFmDocSrc = '\uFEFF$fmDocSrc';
      final MarkdownDocument prevFm = engine.parse(fmDocSrc);
      final IncrementalParseResult insFm = inc.parseIncremental(
        bomFmDocSrc,
        previousDocument: prevFm,
        edit: insertBomEdit,
      );
      expect(fellBackToFullParse(insFm), isFalse);
      expect(insFm.reusedBlockCount, 2);
      expect(insFm.reparsedBlockCount, 1);
      expect(insFm.document.frontmatter?['title'], 'x');
      expectIncrementalParity(insFm, bomFmDocSrc, 'insert BOM on frontmatter');

      final IncrementalParseResult delFm = inc.parseIncremental(
        fmDocSrc,
        previousDocument: insFm.document,
        edit: deleteBomEdit,
      );
      expect(fellBackToFullParse(delFm), isFalse);
      expect(delFm.reusedBlockCount, 2);
      expect(delFm.reparsedBlockCount, 1);
      expect(delFm.document.frontmatter?['title'], 'x');
      expectIncrementalParity(delFm, fmDocSrc, 'delete BOM on frontmatter');

      // 4. Edit at offset 1 while keeping U+FEFF at offset 0: turning `# H`
      // into YAML frontmatter must resume at offset 0 and extract frontmatter.
      const String bomHeadingSrc = '\uFEFF# H\n\nPara 2\n';
      final MarkdownDocument prevBomHeading = engine.parse(bomHeadingSrc);
      const String bomTurnedFmSrc = '\uFEFF---\ntitle: x\n---\n\nPara 2\n';
      final IncrementalParseResult turnedFm = inc.parseIncremental(
        bomTurnedFmSrc,
        previousDocument: prevBomHeading,
        edit: const MarkdownTextEdit(
          startOffset: 1,
          oldEndOffset: 4,
          newEndOffset: 17,
        ),
      );
      expect(fellBackToFullParse(turnedFm), isFalse);
      expect(turnedFm.reusedBlockCount, 1);
      expect(turnedFm.document.frontmatter?['title'], 'x');
      expect(turnedFm.document.blocks[0], isA<FrontmatterNode>());
      expect(
        turnedFm.document.blocks[1].blockId,
        prevBomHeading.blocks[1].blockId,
      );
      expectIncrementalParity(turnedFm, bomTurnedFmSrc, 'offset 1 -> FM');

      // Edit at offset 4 while keeping U+FEFF at offset 0.
      const String bomHeading2Src = '\uFEFF# H2\n\nPara 2\n';
      final IncrementalParseResult editedHeading = inc.parseIncremental(
        bomHeading2Src,
        previousDocument: prevBomHeading,
        edit: const MarkdownTextEdit(
          startOffset: 4,
          oldEndOffset: 4,
          newEndOffset: 5,
        ),
      );
      expect(fellBackToFullParse(editedHeading), isFalse);
      expect(editedHeading.reusedBlockCount, 1);
      expect(
        editedHeading.document.blocks[1].blockId,
        prevBomHeading.blocks[1].blockId,
      );
      expectIncrementalParity(editedHeading, bomHeading2Src, 'offset 4 edit');

      // 5. Replacing `'a\n\n'` before `# H\n` with `'\uFEFF'` must NOT
      // converge at `docOff == 1` (kills omitting
      // `(docOff == 0 || source.codeUnitAt(docOff - 1) == 0x0A)` at
      // `block_parser.dart:2552`).
      final MarkdownDocument prevAHead = engine.parse('a\n\n# H\n');
      final IncrementalParseResult toBomHead = inc.parseIncremental(
        '\uFEFF# H\n',
        previousDocument: prevAHead,
        edit: const MarkdownTextEdit(
          startOffset: 0,
          oldEndOffset: 3,
          newEndOffset: 1,
        ),
      );
      expectIncrementalParity(toBomHead, '\uFEFF# H\n', 'a\\n\\n# H -> BOM# H');
      final List<List<int>> toBomHeadRecs = boundaryRecords(
        cachedResumableBoundaries(toBomHead.document),
      );
      expect(toBomHeadRecs.map((List<int> r) => r[0]).toList(), <int>[0]);

      // 6. Replacing `'a\n\n'` (non-empty `prevBlocks`, boundary at EOF `3`)
      // with `'\uFEFF'` must NOT converge at EOF `1` (kills omitting
      // `&& (srcLen == 0 || source.codeUnitAt(srcLen - 1) == 0x0A)` in
      // `processLinesWithConvergence` at `block_parser.dart:2611`).
      final MarkdownDocument prevABlank = engine.parse('a\n\n');
      expect(prevABlank.blocks, isNotEmpty);
      final IncrementalParseResult toBomOnly = inc.parseIncremental(
        '\uFEFF',
        previousDocument: prevABlank,
        edit: const MarkdownTextEdit(
          startOffset: 0,
          oldEndOffset: 3,
          newEndOffset: 1,
        ),
      );
      expect(toBomOnly.document.blocks, isEmpty);
      expect(toBomOnly.document.toHtml(), '');
      expectIncrementalParity(toBomOnly, '\uFEFF', 'a\\n\\n -> BOM-only');
      expect(
        boundaryRecords(cachedResumableBoundaries(toBomOnly.document)),
        <List<int>>[
          <int>[0, 1, 0, 0, 0, 0],
        ],
      );

      // 7. `plan()` on inserting `'\uFEFF'` ahead of blank spaces on line 1
      // (`'   \n# H\n'` -> `'\uFEFF   \n# H\n'`) must return `.incremental`,
      // while inserting two BOMs (`'\uFEFF\uFEFF   \n# H\n'`) must return
      // `.full` (kills omitting `i == 0 && isByteOrderMark(cu)` in
      // `_isPrecededByBlankLine` at `incremental.dart:958`).
      final MarkdownDocument prevBlankLead = engine.parse('   \n# H\n');
      expect(
        inc.plan(
          prevBlankLead,
          '\uFEFF   \n# H\n',
          edit: const MarkdownTextEdit(
            startOffset: 0,
            oldEndOffset: 0,
            newEndOffset: 1,
          ),
        ),
        MarkdownReparsePlan.incremental,
      );
      expect(
        inc.plan(
          prevBlankLead,
          '\uFEFF\uFEFF   \n# H\n',
          edit: const MarkdownTextEdit(
            startOffset: 0,
            oldEndOffset: 0,
            newEndOffset: 2,
          ),
        ),
        MarkdownReparsePlan.full,
      );

      // 8. Incremental insertion of BOM on `'\n\nPara\n\nPara 2\n'` preserves
      // exact `[0, 3, 9]` boundary offsets (no `(2, 2)` record).
      final MarkdownDocument prevTwoBlank = engine.parse(
        '\n\nPara\n\nPara 2\n',
      );
      final IncrementalParseResult insTwoBlank = inc.parseIncremental(
        '\uFEFF\n\nPara\n\nPara 2\n',
        previousDocument: prevTwoBlank,
        edit: insertBomEdit,
      );
      expectIncrementalParity(
        insTwoBlank,
        '\uFEFF\n\nPara\n\nPara 2\n',
        'insert BOM before blank lines',
      );
      final List<List<int>> insTwoBlankRecs = boundaryRecords(
        cachedResumableBoundaries(insTwoBlank.document),
      );
      expect(insTwoBlankRecs.map((List<int> r) => r[0]).toList(), <int>[
        0,
        3,
        9,
      ]);

      // 8b. Incremental replacement of `'a\n'` with `'\uFEFF# H\n\n\nPara\n'`
      // preserves `[0, 6, 7]` boundary offsets (kills mutating
      // `startAfterBlank = true` at `block_parser.dart:2490` to
      // `engineStartOffset == 0`, which drops offset 6 and emits `[0, 7]`).
      final MarkdownDocument prevSingleA = engine.parse('a\n');
      const String bomHeadingTwoBlanks = '\uFEFF# H\n\n\nPara\n';
      final IncrementalParseResult toBomHeadingTwoBlanks = inc.parseIncremental(
        bomHeadingTwoBlanks,
        previousDocument: prevSingleA,
        edit: const MarkdownTextEdit(
          startOffset: 0,
          oldEndOffset: 2,
          newEndOffset: 12,
        ),
      );
      expect(fellBackToFullParse(toBomHeadingTwoBlanks), isFalse);
      expectIncrementalParity(
        toBomHeadingTwoBlanks,
        bomHeadingTwoBlanks,
        'a\\n -> BOM heading + two blanks',
      );
      final List<List<int>> headingBlanksRecs = boundaryRecords(
        cachedResumableBoundaries(toBomHeadingTwoBlanks.document),
      );
      expect(headingBlanksRecs.map((List<int> r) => r[0]).toList(), <int>[
        0,
        6,
        7,
      ]);
      expect(headingBlanksRecs.map((List<int> r) => r[1]).toList(), <int>[
        1,
        3,
        4,
      ]);
      expect(headingBlanksRecs.map((List<int> r) => r[2]).toList(), <int>[
        0,
        1,
        1,
      ]);

      // 9. Direct `parseNormalizedBlocks` skips one leading BOM and preserves
      // caller offsets.
      final Phase1Result normPhase1 = parseNormalizedBlocks(
        '\uFEFF# H\n',
        _defaultOpts,
      );
      expect(normPhase1.blocks.length, 1);
      expect(normPhase1.blocks.single.span.startOffset, 1);
      expect(normPhase1.blocks.single.span.endOffset, 5);
      final Phase1Result normFmPhase1 = parseNormalizedBlocks(
        '\uFEFF---\ntitle: x\n---\n# H\n',
        _defaultOpts,
      );
      expect(normFmPhase1.frontmatter?.frontmatter['title'], 'x');
      expect(
        normFmPhase1.frontmatter?.span,
        const SourceSpan(
          startOffset: 1,
          endOffset: 18,
          startLine: 1,
          endLine: 3,
        ),
      );

      // 10. Deleting leading blocks and blank lines at offset 0 on non-BOM
      // documents converges at `docOff == 0`, preserving suffix reuse counts
      // and surviving block identities (kills gating convergence on
      // `docOff > 0` at `block_parser.dart:2552`).
      final MarkdownDocument prevSame = engine.parse('same\n\nsame\n\nc\n');
      const MarkdownTextEdit deleteSamePrefix = MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 6,
        newEndOffset: 0,
      );
      expect(
        inc.plan(prevSame, 'same\n\nc\n', edit: deleteSamePrefix),
        MarkdownReparsePlan.incremental,
      );
      final IncrementalParseResult delSame = inc.parseIncremental(
        'same\n\nc\n',
        previousDocument: prevSame,
        edit: deleteSamePrefix,
      );
      expect(fellBackToFullParse(delSame), isFalse);
      expect(delSame.reusedBlockCount, 2);
      expect(delSame.reparsedBlockCount, 0);
      expect(delSame.document.blocks.length, 2);
      expect(delSame.document.blocks[0].blockId, prevSame.blocks[1].blockId);
      expect(
        identical(
          delSame.document.blocks[0].contentIdentity,
          prevSame.blocks[1].contentIdentity,
        ),
        isTrue,
      );
      expect(delSame.document.blocks[1].blockId, prevSame.blocks[2].blockId);
      expect(
        identical(
          delSame.document.blocks[1].contentIdentity,
          prevSame.blocks[2].contentIdentity,
        ),
        isTrue,
      );
      expectIncrementalParity(
        delSame,
        'same\n\nc\n',
        'non-BOM delete equal leading block at offset 0',
      );

      final MarkdownDocument prevAbc = engine.parse('a\n\nb\n\nc\n');
      const MarkdownTextEdit deleteAbcPrefix = MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 3,
        newEndOffset: 0,
      );
      expect(
        inc.plan(prevAbc, 'b\n\nc\n', edit: deleteAbcPrefix),
        MarkdownReparsePlan.incremental,
      );
      final IncrementalParseResult delAbc = inc.parseIncremental(
        'b\n\nc\n',
        previousDocument: prevAbc,
        edit: deleteAbcPrefix,
      );
      expect(fellBackToFullParse(delAbc), isFalse);
      expect(delAbc.reusedBlockCount, 2);
      expect(delAbc.reparsedBlockCount, 0);
      expect(delAbc.document.blocks.length, 2);
      expect(delAbc.document.blocks[0].blockId, prevAbc.blocks[1].blockId);
      expect(
        identical(
          delAbc.document.blocks[0].contentIdentity,
          prevAbc.blocks[1].contentIdentity,
        ),
        isTrue,
      );
      expect(delAbc.document.blocks[1].blockId, prevAbc.blocks[2].blockId);
      expect(
        identical(
          delAbc.document.blocks[1].contentIdentity,
          prevAbc.blocks[2].contentIdentity,
        ),
        isTrue,
      );
      expectIncrementalParity(
        delAbc,
        'b\n\nc\n',
        'non-BOM delete leading block at offset 0',
      );

      final MarkdownDocument prevMulti = engine.parse(
        'p0\n\np1\n\n\np2\n\np3\n',
      );
      const MarkdownTextEdit deleteMultiPrefix = MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 9,
        newEndOffset: 0,
      );
      expect(
        inc.plan(prevMulti, 'p2\n\np3\n', edit: deleteMultiPrefix),
        MarkdownReparsePlan.incremental,
      );
      final IncrementalParseResult delMulti = inc.parseIncremental(
        'p2\n\np3\n',
        previousDocument: prevMulti,
        edit: deleteMultiPrefix,
      );
      expect(fellBackToFullParse(delMulti), isFalse);
      expect(delMulti.reusedBlockCount, 2);
      expect(delMulti.reparsedBlockCount, 0);
      expect(delMulti.document.blocks.length, 2);
      expect(delMulti.document.blocks[0].blockId, prevMulti.blocks[2].blockId);
      expect(
        identical(
          delMulti.document.blocks[0].contentIdentity,
          prevMulti.blocks[2].contentIdentity,
        ),
        isTrue,
      );
      expect(delMulti.document.blocks[1].blockId, prevMulti.blocks[3].blockId);
      expect(
        identical(
          delMulti.document.blocks[1].contentIdentity,
          prevMulti.blocks[3].contentIdentity,
        ),
        isTrue,
      );
      expectIncrementalParity(
        delMulti,
        'p2\n\np3\n',
        'non-BOM delete multiple leading blocks and blank lines at offset 0',
      );
    },
  );
}
