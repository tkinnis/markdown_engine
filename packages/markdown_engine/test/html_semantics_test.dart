import 'dart:convert';
import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlFragmentParseCount, debugResetHtmlFragmentParseCount;
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_corpus_eval.dart'
    show defaultOptionsForGithubFixture;
import '../../../tool/src/github_html_normalizer.dart';
import 'support/html_block_shape.dart';
import 'support/repo_root.dart';

MarkdownDocument _streamAll(
  String source, {
  required MarkdownOptions options,
  int chunkSize = 1,
}) {
  final StreamingMarkdownController ctrl = StreamingMarkdownController(
    options: options,
  );
  for (int i = 0; i < source.length; i += chunkSize) {
    final int end = i + chunkSize < source.length
        ? i + chunkSize
        : source.length;
    ctrl.append(source.substring(i, end));
  }
  return ctrl.finish();
}

void _assertAllChildIdsPrefixed(List<MarkdownBlockNode> blocks, String prefix) {
  for (final MarkdownBlockNode b in blocks) {
    expect(
      b.blockId.startsWith(prefix),
      isTrue,
      reason: 'Expected ${b.blockId} to start with $prefix',
    );
    switch (b) {
      case BlockQuoteNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case AlertNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case ListNode():
        for (final ListItemNode item in b.items) {
          expect(item.blockId.startsWith(prefix), isTrue);
          _assertAllChildIdsPrefixed(item.children, prefix);
        }
      case ListItemNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case DetailsBlockNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case AlignedBlockNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case FigureBlockNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case DefinitionListNode():
        for (final DefinitionGroup g in b.groups) {
          for (final List<MarkdownBlockNode> def in g.definitions) {
            _assertAllChildIdsPrefixed(def, prefix);
          }
        }
      case FootnoteDefinitionNode():
        _assertAllChildIdsPrefixed(b.children, prefix);
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode def in b.definitions) {
          expect(def.blockId.startsWith(prefix), isTrue);
          _assertAllChildIdsPrefixed(def.children, prefix);
        }
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
        break;
    }
  }
}

List<MarkdownBlockNode> _normalizeBlockIds(List<MarkdownBlockNode> blocks) {
  int seq = 0;
  String alloc(String _) => 'n${seq++}';
  return <MarkdownBlockNode>[
    for (final MarkdownBlockNode b in blocks)
      rebindBlockIdsWithAllocator(b, alloc),
  ];
}

void _collectHtmlBlocks(
  List<MarkdownBlockNode> blocks,
  List<HtmlBlockNode> out,
) {
  for (final MarkdownBlockNode b in blocks) {
    switch (b) {
      case HtmlBlockNode():
        out.add(b);
      case BlockQuoteNode():
        _collectHtmlBlocks(b.children, out);
      case AlertNode():
        _collectHtmlBlocks(b.children, out);
      case ListNode():
        for (final ListItemNode item in b.items) {
          _collectHtmlBlocks(item.children, out);
        }
      case ListItemNode():
        _collectHtmlBlocks(b.children, out);
      case DetailsBlockNode():
        _collectHtmlBlocks(b.children, out);
      case AlignedBlockNode():
        _collectHtmlBlocks(b.children, out);
      case FigureBlockNode():
        _collectHtmlBlocks(b.children, out);
      case DefinitionListNode():
        for (final DefinitionGroup g in b.groups) {
          for (final List<MarkdownBlockNode> def in g.definitions) {
            _collectHtmlBlocks(def, out);
          }
        }
      case FootnoteDefinitionNode():
        _collectHtmlBlocks(b.children, out);
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode def in b.definitions) {
          _collectHtmlBlocks(def.children, out);
        }
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case MathBlockNode():
        break;
    }
  }
}

void _assertDocumentsParity(
  MarkdownDocument candidate,
  MarkdownDocument reference, {
  required String label,
}) {
  expect(
    candidate.outline.length,
    reference.outline.length,
    reason: '$label: outline length',
  );
  for (int i = 0; i < reference.outline.length; i++) {
    final MarkdownOutlineItem a = candidate.outline[i];
    final MarkdownOutlineItem b = reference.outline[i];
    expect(a.text, b.text, reason: '$label: outline[$i].text');
    expect(a.level, b.level, reason: '$label: outline[$i].level');
    expect(a.slug, b.slug, reason: '$label: outline[$i].slug');
    expect(a.line, b.line, reason: '$label: outline[$i].line');
    expect(a.span, b.span, reason: '$label: outline[$i].span');
  }
  expect(
    candidate.remoteImageAddresses,
    reference.remoteImageAddresses,
    reason: '$label: remoteImageAddresses',
  );
  expect(candidate.toHtml(), reference.toHtml(), reason: '$label: toHtml');
  expect(
    candidate.toPlainText(style: MarkdownTextStyle.rendered),
    reference.toPlainText(style: MarkdownTextStyle.rendered),
    reason: '$label: rendered plainText',
  );
  expect(
    candidate.blocks.length,
    reference.blocks.length,
    reason: '$label: top-level block count',
  );
  for (int i = 0; i < reference.blocks.length; i++) {
    expect(
      candidate.renderedTextOf(candidate.blocks[i]).text,
      reference.renderedTextOf(reference.blocks[i]).text,
      reason: '$label: renderedTextOf block[$i]',
    );
  }
  final int lineCount = '\n'.allMatches(reference.source).length + 1;
  for (int line = 1; line <= lineCount; line++) {
    final List<MarkdownBlockNode> candPath = candidate.blockPathAtLine(line);
    final List<MarkdownBlockNode> refPath = reference.blockPathAtLine(line);
    expect(
      candPath.length,
      refPath.length,
      reason: '$label: blockPathAtLine($line) length',
    );
    for (int j = 0; j < refPath.length; j++) {
      expect(
        candPath[j].runtimeType,
        refPath[j].runtimeType,
        reason: '$label: blockPathAtLine($line)[$j] type',
      );
      expect(
        candPath[j].span,
        refPath[j].span,
        reason: '$label: blockPathAtLine($line)[$j] span',
      );
    }
  }

  final List<HtmlBlockNode> candHtml = <HtmlBlockNode>[];
  final List<HtmlBlockNode> refHtml = <HtmlBlockNode>[];
  _collectHtmlBlocks(candidate.blocks, candHtml);
  _collectHtmlBlocks(reference.blocks, refHtml);
  expect(candHtml.length, refHtml.length, reason: '$label: HtmlBlock count');
  debugResetHtmlFragmentParseCount();
  for (int i = 0; i < refHtml.length; i++) {
    final HtmlBlockNode c = candHtml[i];
    final HtmlBlockNode r = refHtml[i];
    final List<MarkdownBlockNode> cResolved = c.resolvedBlocks;
    final List<MarkdownBlockNode> rResolved = r.resolvedBlocks;
    _assertAllChildIdsPrefixed(cResolved, '${c.blockId}-');
    expect(
      _normalizeBlockIds(cResolved),
      _normalizeBlockIds(rResolved),
      reason: '$label: HtmlBlock[$i].resolvedBlocks deep equality',
    );
  }
  expect(
    debugHtmlFragmentParseCount,
    0,
    reason: '$label: zero parseHtmlBlockFragment calls during parity check',
  );
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();

  setUp(debugResetHtmlFragmentParseCount);

  group('HTML semantics (resolveHtml)', () {
    test('Test 1: resolveHtml single-parse, lazy HeadingSlugBatch, and '
        'Isolate.run worker+receiver invariant', () async {
      // Mutations that must fail this test:
      // (a) Resolving HeadingSlugBatch eagerly mid-parse (throws or drops 'html-head-1').
      // (b) Reading node.slug inside _withBlockId or fragment rebinding.
      // (c) Skipping parse-time fragment resolution inside Isolate.run.
      // (d) Nulling next._preResolved in rebindMatchedBlock under !sameConfig.
      // (e) Re-invoking parseHtmlBlockFragment during shiftSpan, reconcileBlockIds,
      //     or rebindBlockIdsWithAllocator.
      const MarkdownOptions opts = MarkdownOptions(resolveHtml: true);
      const String src =
          '<table><tr><td>Cell</td></tr></table>\n\n'
          '<h2>HTML head</h2>\n\n'
          '<div><details><summary>S</summary><p>Body</p></details></div>\n\n'
          '<picture>\n'
          '  <source media="(prefers-color-scheme: dark)" srcset="https://example.org/d.png">\n'
          '  <img src="https://example.org/l.png" alt="Logo">\n'
          '</picture>\n\n'
          '## HTML head\n';

      // Direct parse on main isolate.
      debugResetHtmlFragmentParseCount();
      final MarkdownDocument directDoc = engine.parse(src, options: opts);
      // Three blocks convert alone. The picture leaves inline content open for
      // the heading after it to end, so a run takes both in and converts it.
      expect(debugHtmlFragmentParseCount, 3);
      expect(directDoc.blocks.whereType<HtmlBlockNode>().length, 4);
      expect(
        directDoc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>['html-head', 'html-head-1'],
      );
      expect(debugHtmlFragmentParseCount, 3);

      // Worker isolate parse + transfer to receiving isolate.
      final (
        MarkdownDocument doc,
        int workerParseCount,
      ) = await Isolate.run<(MarkdownDocument, int)>(() {
        debugResetHtmlFragmentParseCount();
        final MarkdownDocument parsed = const MarkdownEngine().parse(
          src,
          options: opts,
        );
        return (parsed, debugHtmlFragmentParseCount);
      });
      expect(workerParseCount, 3);

      debugResetHtmlFragmentParseCount();
      final List<HtmlBlockNode> htmlBlocks = doc.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(htmlBlocks, hasLength(4));
      for (final HtmlBlockNode h in htmlBlocks) {
        final List<MarkdownBlockNode> resolved = h.resolvedBlocks;
        expect(resolved, isNotEmpty);
        _assertAllChildIdsPrefixed(resolved, '${h.blockId}-');
      }
      expect(
        doc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>['html-head', 'html-head-1'],
      );
      expect(doc.remoteImageAddresses, <String>[
        'https://example.org/l.png',
        'https://example.org/d.png',
      ]);

      // shiftSpan transfers _preResolved with zero reparses.
      for (final HtmlBlockNode h in htmlBlocks) {
        final HtmlBlockNode shifted = h.shiftSpan(12, 2);
        expect(shifted.span, h.span.shift(12, 2));
        expect(
          shifted.resolvedBlocks.first.span,
          h.resolvedBlocks.first.span.shift(12, 2),
        );
      }
      expect(debugHtmlFragmentParseCount, 0);

      // reconcileBlockIds under sameConfig (resolveHtml: true -> true).
      final MarkdownDocument nextTrue = engine.parse(
        'Intro\n\n$src',
        options: opts,
      );
      debugResetHtmlFragmentParseCount();
      final MarkdownDocument reconciledSame = reconcileBlockIds(doc, nextTrue);
      expect(
        reconciledSame.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>['html-head', 'html-head-1'],
      );
      for (final HtmlBlockNode h
          in reconciledSame.blocks.whereType<HtmlBlockNode>()) {
        _assertAllChildIdsPrefixed(h.resolvedBlocks, '${h.blockId}-');
      }
      expect(debugHtmlFragmentParseCount, 0);

      // reconcileBlockIds under !sameConfig (resolveHtml: false -> true).
      final MarkdownDocument prevFalse = engine.parse(
        src,
        options: const MarkdownOptions(),
      );
      debugResetHtmlFragmentParseCount();
      final MarkdownDocument reconciledSwitch = reconcileBlockIds(
        prevFalse,
        nextTrue,
      );
      expect(
        reconciledSwitch.outline
            .map((MarkdownOutlineItem o) => o.slug)
            .toList(),
        <String>['html-head', 'html-head-1'],
      );
      for (final HtmlBlockNode h
          in reconciledSwitch.blocks.whereType<HtmlBlockNode>()) {
        expect(rawPreResolvedHtmlFragment(h), isNotNull);
        _assertAllChildIdsPrefixed(h.resolvedBlocks, '${h.blockId}-');
      }
      expect(debugHtmlFragmentParseCount, 0);

      // rebindBlockIdsWithAllocator preserves _preResolved with zero reparses.
      final HtmlBlockNode headingHtml = htmlBlocks[1];
      final HtmlBlockNode rebound =
          rebindBlockIdsWithAllocator(headingHtml, (String _) => 'rebound-h')
              as HtmlBlockNode;
      expect(rebound.blockId, 'rebound-h');
      _assertAllChildIdsPrefixed(rebound.resolvedBlocks, 'rebound-h-');
      expect(debugHtmlFragmentParseCount, 0);
    });

    test('Test 2: HTML headings in outline, Markdown explicitHeadingIds rule '
        'under both settings, and indented/cell/empty HTML headings', () {
      // Mutations that must fail this test:
      // (a) Ignoring options.explicitHeadingIds on HTML <h3 id="custom">.
      // (b) Disagreeing between parse, collectSettledHeadingTexts, and
      //     recomputeSlugsAndOutline.
      // (c) Failing to advance baseSpan past rawHtml leading whitespace.
      // (d) Consuming headingSlugs inside <td>/<th> or emitting empty id="user-content-".
      const MarkdownOptions githubOpts = MarkdownOptions.github();

      // (a) Unmodified corpus fixture.
      final String fixtureInput = readRepoFile(
        'corpus/github/inputs/html-headings-anchors-and-dedup.md',
      );
      final String fixtureExpected = readRepoFile(
        'corpus/github/expected/html-headings-anchors-and-dedup.html',
      );
      final MarkdownDocument fixtureDoc = engine.parse(
        fixtureInput,
        options: githubOpts,
      );
      expect(
        fixtureDoc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>['html-head', 'centred-title', 'html-head-1'],
      );
      expect(
        fixtureDoc.outline.map((MarkdownOutlineItem o) => o.level).toList(),
        <int>[2, 1, 2],
      );
      expect(
        fixtureDoc.outline.map((MarkdownOutlineItem o) => o.line).toList(),
        <int>[1, 3, 5],
      );
      expect(
        normalizeGithubHtmlForComparison(fixtureDoc.toHtml(), mode: 'markdown'),
        normalizeGithubHtmlForComparison(fixtureExpected, mode: 'markdown'),
      );

      // (b) 4-heading input under explicitHeadingIds: false and true.
      const String fourHeadings =
          '<h2>HTML head</h2>\n\n'
          '<h1 align="center">Centred Title</h1>\n\n'
          '<h3 id="custom">HTML head</h3>\n\n'
          '## HTML head\n';

      for (final bool explicitIds in <bool>[false, true]) {
        // Under resolveHtml, an HTML heading's author id attribute sets its
        // slug regardless of explicitHeadingIds (which governs Markdown {#id}).
        const List<String> expectedSlugs = <String>[
          'html-head',
          'centred-title',
          'custom',
          'html-head-1',
        ];
        final MarkdownOptions baseOpts = MarkdownOptions(
          resolveHtml: true,
          headingSlugStyle: MarkdownSlugStyle.github,
          explicitHeadingIds: explicitIds,
        );
        final MarkdownOptions settleHtmlOpts = baseOpts.copyWith(
          detailsBlocks: false,
          figureBlocks: false,
          alignedBlocks: false,
        );

        final MarkdownDocument full = engine.parse(
          fourHeadings,
          options: baseOpts,
        );
        expect(
          full.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          expectedSlugs,
          reason: 'full parse explicitHeadingIds=$explicitIds',
        );
        final HeadingNode h3Node =
            (full.blocks[2] as HtmlBlockNode).resolvedBlocks.single
                as HeadingNode;
        expect(h3Node.explicitId, 'custom');
        expect(
          full.toHtml(),
          contains('<h3 id="user-content-custom">HTML head</h3>'),
        );

        // Streaming (1-char chunks) both with default containers and settled HTML blocks.
        final MarkdownDocument streamedDefault = _streamAll(
          fourHeadings,
          options: baseOpts,
          chunkSize: 1,
        );
        final MarkdownDocument streamedSettled = _streamAll(
          fourHeadings,
          options: settleHtmlOpts,
          chunkSize: 1,
        );
        expect(
          streamedDefault.outline
              .map((MarkdownOutlineItem o) => o.slug)
              .toList(),
          expectedSlugs,
          reason: 'stream default explicitHeadingIds=$explicitIds',
        );
        expect(
          streamedSettled.outline
              .map((MarkdownOutlineItem o) => o.slug)
              .toList(),
          expectedSlugs,
          reason: 'stream settled explicitHeadingIds=$explicitIds',
        );

        // Incremental edit prepending a heading and then removing it.
        const String prefix = '<h2>HTML head</h2>\n\n';
        final IncrementalParseResult inc1 = incremental.parseIncremental(
          '$prefix$fourHeadings',
          previousDocument: full,
          editStartOffset: 0,
          editOldEndOffset: 0,
          editNewEndOffset: prefix.length,
          options: baseOpts,
        );
        final MarkdownDocument ref1 = engine.parse(
          '$prefix$fourHeadings',
          options: baseOpts,
        );
        expect(
          inc1.document.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          ref1.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          reason: 'incremental prepend explicitHeadingIds=$explicitIds',
        );

        final IncrementalParseResult inc2 = incremental.parseIncremental(
          fourHeadings,
          previousDocument: inc1.document,
          editStartOffset: 0,
          editOldEndOffset: prefix.length,
          editNewEndOffset: 0,
          options: baseOpts,
        );
        expect(
          inc2.document.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
          expectedSlugs,
          reason: 'incremental delete explicitHeadingIds=$explicitIds',
        );
      }

      // (c) Indented HTML heading, table-cell heading (a block cell's blocks are
      // outlined), and empty slug heading.
      final MarkdownDocument indentedDoc = engine.parse(
        '  <h2>Indented</h2>\n',
        options: githubOpts,
      );
      expect(indentedDoc.outline, hasLength(1));
      expect(
        indentedDoc.outline.single.span,
        const SourceSpan(
          startOffset: 2,
          endOffset: 19,
          startLine: 1,
          endLine: 1,
        ),
      );

      final MarkdownDocument cellAndEmptyDoc = engine.parse(
        '<table><tr><td><h2>Cell</h2></td></tr></table>\n'
        '<h2>After</h2>\n'
        '<h2>!</h2>\n',
        options: githubOpts,
      );
      expect(
        cellAndEmptyDoc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>['cell', 'after', ''],
      );
      final String cellHtml = cellAndEmptyDoc.toHtml();
      expect(
        cellHtml,
        contains('<td><h2 id="user-content-cell">Cell</h2></td>'),
      );
      expect(cellHtml, contains('<h2 id="user-content-after">After</h2>'));
      expect(cellHtml, contains('<h2>!</h2>'));
      expect(cellHtml, isNot(contains('id="user-content-"')));
    });

    test('Test 3: remote-image scheme matrix and picture srcset collection', () {
      // Mutations that must fail this test:
      // (a) Omitting HtmlBlockNode, PictureInlineNode.lightSourceSet, or
      //     AnchorInlineNode.children in _LazyRemoteImageCollector.
      // (b) Rejecting srcset-before-media or light-only inline <picture>.
      // (c) Leaking resolveHtml image collection onto resolveHtml: false.
      const String matrixSrc =
          '<div>\n'
          '  <img src="https://example.org/https.png" alt="a">\n'
          '  <img src="http://example.org/http.png" alt="b">\n'
          '  <img src="//cdn.example/proto.png" alt="c">\n'
          '  <img src="ftp://example.org/ftp.png" alt="d">\n'
          '  <img src="custom://host/custom.png" alt="e">\n'
          '  <img src="data:image/png;base64,AA==" alt="f">\n'
          '  <img src="#frag" alt="g">\n'
          '  <img src="relative/path.png" alt="h">\n'
          '  <img src="C:/local/a.png" alt="i">\n'
          '  <img src="javascript:alert(1)" alt="j">\n'
          '</div>\n\n'
          '<picture>\n'
          '  <source srcset="https://example.org/blk-dark-1x.png 1x, https://example.org/blk-dark-2x.png 2x" media="(prefers-color-scheme: dark)">\n'
          '  <source media="(prefers-color-scheme: light)" srcset="https://example.org/blk-light-1x.png 1x, https://example.org/blk-light-2x.png 2x">\n'
          '  <img src="https://example.org/blk-fallback.png" alt="BlockPic">\n'
          '</picture>\n\n'
          'Inline <img src="https://example.org/inline-img.png" alt="in"> '
          '<picture><source srcset="https://example.org/in-light.png 1x, https://example.org/in-light-2x.png 2x" media="(prefers-color-scheme: light)"><img src="https://example.org/in-fallback.png" alt="LightOnly"></picture> '
          '<a name="x"><img src="https://example.org/anchor-child.png" alt="ac"></a>.\n';

      final MarkdownDocument resolvedDoc = engine.parse(
        matrixSrc,
        options: const MarkdownOptions(resolveHtml: true),
      );
      expect(resolvedDoc.remoteImageAddresses, <String>[
        'https://example.org/https.png',
        'http://example.org/http.png',
        'https://example.org/blk-fallback.png',
        'https://example.org/blk-light-1x.png',
        'https://example.org/blk-light-2x.png',
        'https://example.org/blk-dark-1x.png',
        'https://example.org/blk-dark-2x.png',
        'https://example.org/inline-img.png',
        'https://example.org/in-fallback.png',
        'https://example.org/in-light.png',
        'https://example.org/in-light-2x.png',
        'https://example.org/anchor-child.png',
      ]);

      // Verify inline light-only srcset-before-media <picture> became a PictureInlineNode.
      final ParagraphNode inlinePara = resolvedDoc.blocks.last as ParagraphNode;
      final PictureInlineNode lightOnlyPic = inlinePara.children
          .whereType<PictureInlineNode>()
          .single;
      expect(lightOnlyPic.darkSource, isEmpty);
      expect(
        lightOnlyPic.lightSourceSet,
        'https://example.org/in-light.png 1x, https://example.org/in-light-2x.png 2x',
      );
      expect(lightOnlyPic.lightSource, 'https://example.org/in-fallback.png');

      // The default policy rejects the protocol-relative address, exactly as it
      // does for a Markdown image.
      expect(
        resolvedDoc.remoteImageAddresses,
        isNot(contains('//cdn.example/proto.png')),
      );

      // Custom imageUrlPolicy permitting ftp:, custom: and protocol-relative.
      final MarkdownDocument customPolicyDoc = engine.parse(
        matrixSrc,
        options: const MarkdownOptions(
          resolveHtml: true,
          imageUrlPolicy: MarkdownUrlPolicy(
            allowedSchemes: <String>{'https', 'http', 'ftp', 'custom'},
            allowProtocolRelative: true,
          ),
        ),
      );
      expect(
        customPolicyDoc.remoteImageAddresses,
        containsAll(<String>[
          '//cdn.example/proto.png',
          'ftp://example.org/ftp.png',
          'custom://host/custom.png',
        ]),
      );
      expect(
        customPolicyDoc.remoteImageAddresses,
        isNot(contains('javascript:alert(1)')),
      );

      // Default resolveHtml: false contributes zero HTML-block images.
      final MarkdownDocument defaultDoc = engine.parse(
        matrixSrc,
        options: const MarkdownOptions(),
      );
      expect(
        defaultDoc.remoteImageAddresses,
        isNot(contains('https://example.org/https.png')),
      );
      expect(
        defaultDoc.remoteImageAddresses,
        isNot(contains('https://example.org/blk-dark-1x.png')),
      );
      expect(
        defaultDoc.remoteImageAddresses,
        isNot(contains('https://example.org/in-light-2x.png')),
      );
    });

    test('Test 4: AST fields, rebuild preservation, standalone AnchorInlineNode '
        'plain text, ==, hashCode, contentHash, blockContentEqualsNoHash, and shiftSpan', () {
      // Mutations that must fail this test:
      // (a) Leaving AnchorInlineNode empty in _hasNonEmptyInlinePlainText or
      //     _writeInlinesPlainText (standalone '<a name="only">anchor-only</a>' returns '').
      // (b) Dropping anchorId/anchorName in _rebuildLinkNode or createBlockedLinkNodeFromExisting.
      // (c) Dropping empty anchored LinkNodes in _InlineSpaceNormalizer or _trimTrailingSpaces.
      // (d) Dropping hasSummaryElement or anchorId in _withBlockId, ==, hashCode, or contentHash.
      // (e) Omitting any new field from _inlineContentEqual / blockContentEqualsNoHash.
      const MarkdownOptions opts = MarkdownOptions(resolveHtml: true);

      // Public const AnchorInlineNode backward compatibility.
      const AnchorInlineNode publicAnchor = AnchorInlineNode('id');
      expect(publicAnchor.id, 'id');
      expect(publicAnchor.name, isNull);
      expect(publicAnchor.children, isEmpty);
      expect(publicAnchor.toPlainText(), '');

      // Standalone <a name="only">anchor-only</a> (zero sibling TextNodes).
      final MarkdownDocument standaloneAnchorDoc = engine.parse(
        '<a name="only">anchor-only</a>',
        options: opts,
      );
      expect(standaloneAnchorDoc.toPlainText(), 'anchor-only');
      expect(
        standaloneAnchorDoc.toPlainText(style: MarkdownTextStyle.rendered),
        'anchor-only',
      );

      // html-inline-anchor-name fixture + shiftSpan preserving hasExplicitId.
      final String anchorFixture = readRepoFile(
        'corpus/github/inputs/html-inline-anchor-name.md',
      );
      final MarkdownDocument anchorDoc = engine.parse(
        anchorFixture,
        options: opts,
      );
      expect(
        anchorDoc.toPlainText(),
        'Paragraph with named target and dual anchor.',
      );
      final ParagraphNode shiftedAnchorPara =
          (anchorDoc.blocks.single as ParagraphNode).shiftSpan(5, 1);
      final List<AnchorInlineNode> shiftedAnchors = shiftedAnchorPara.children
          .whereType<AnchorInlineNode>()
          .toList();
      expect(shiftedAnchors, hasLength(2));
      expect(shiftedAnchors[0].name, 'legacy-name');
      expect(rawAnchorHasExplicitId(shiftedAnchors[0]), isFalse);
      expect(shiftedAnchors[1].id, 'primary-id');
      expect(shiftedAnchors[1].name, 'secondary-name');
      expect(rawAnchorHasExplicitId(shiftedAnchors[1]), isTrue);

      // Space normalization inside AnchorInlineNode.children.
      final MarkdownDocument spacedAnchorDoc = engine.parse(
        '<div> <a name="n"> spaced </a> text </div>',
        options: opts,
      );
      expect(
        spacedAnchorDoc.toPlainText(style: MarkdownTextStyle.rendered),
        'spaced text',
      );

      // LinkNode anchor preservation across _rebuildLinkNode, space normalizers,
      // and createBlockedLinkNodeFromExisting (emoji post-pass).
      final MarkdownDocument linkAnchorHtmlDoc = engine.parse(
        '<p><a id="link-anchor" href="https://example.org">go</a></p>\n\n'
        '<p><a id="empty-link" href="https://example.org"></a>go</p>\n\n'
        '<a id="empty-link" href="https://example.org"></a>go\n\n'
        '<a id="emoji-link" href="https://example.org">:rocket:</a>\n',
        options: opts,
      );
      final LinkNode htmlLink =
          ((linkAnchorHtmlDoc.blocks[0] as HtmlBlockNode).resolvedBlocks.single
                      as ParagraphNode)
                  .children
                  .single
              as LinkNode;
      expect(rawLinkAnchorId(htmlLink), 'link-anchor');

      final ParagraphNode emptyLinkHtmlPara =
          (linkAnchorHtmlDoc.blocks[1] as HtmlBlockNode).resolvedBlocks.single
              as ParagraphNode;
      final LinkNode emptyLinkInHtml =
          emptyLinkHtmlPara.children.first as LinkNode;
      expect(rawLinkAnchorId(emptyLinkInHtml), 'empty-link');
      expect(emptyLinkInHtml.children, isEmpty);

      final ParagraphNode emptyLinkMdPara =
          linkAnchorHtmlDoc.blocks[2] as ParagraphNode;
      final LinkNode emptyLinkMd = emptyLinkMdPara.children.first as LinkNode;
      expect(rawLinkAnchorId(emptyLinkMd), 'empty-link');
      expect(
        engine
            .parse(
              '<a id="empty-link" href="https://example.org"></a>go',
              options: opts,
            )
            .toHtml()
            .trim(),
        '<p><a id="user-content-empty-link" href="https://example.org"></a>go</p>',
      );

      final LinkNode emojiLink =
          (linkAnchorHtmlDoc.blocks[3] as ParagraphNode).children.single
              as LinkNode;
      expect(rawLinkAnchorId(emojiLink), 'emoji-link');
      expect(emojiLink.toPlainText(), '🚀');

      // _withBlockId preserves rawAlignedAnchorId and rawDetailsHasSummaryElement.
      final MarkdownDocument htmlContainerDoc = engine.parse(
        '<div><div align="center" id="hero"><p>Hero</p></div>'
        '<details><p>Body</p></details></div>',
        options: opts,
      );
      final AlignedBlockNode outerDiv =
          (htmlContainerDoc.blocks.single as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as AlignedBlockNode;
      final List<MarkdownBlockNode> innerBlocks = outerDiv.children;
      final AlignedBlockNode alignedInHtml = innerBlocks[0] as AlignedBlockNode;
      final DetailsBlockNode detailsInHtml = innerBlocks[1] as DetailsBlockNode;
      expect(rawAlignedAnchorId(alignedInHtml), 'hero');
      expect(rawDetailsHasSummaryElement(detailsInHtml), isFalse);

      // Allowed and blocked <img> with % width, height, align, and a title
      // whose control character is U+FFFD.
      final MarkdownDocument imgDoc = engine.parse(
        '<p><img src="https://example.org/a.png" width="50%" height="25%" '
        'align="right" title="ctrl&#x0007;title" alt="bidi&#x202E;label"></p>\n\n'
        '<p><img src="javascript:alert(1)" width="50%" height="25%" '
        'align="right" title="ctrl&#x0007;title" alt="blocked"></p>\n',
        options: opts,
      );
      final ImageNode allowedImg =
          ((imgDoc.blocks[0] as HtmlBlockNode).resolvedBlocks.single
                      as ParagraphNode)
                  .children
                  .single
              as ImageNode;
      expect(allowedImg.width, isNull);
      expect(allowedImg.height, isNull);
      expect(allowedImg.widthText, '50%');
      expect(allowedImg.heightText, '25%');
      expect(allowedImg.align, 'right');
      expect(allowedImg.title, 'ctrl\uFFFDtitle');
      expect(allowedImg.alt, 'bidi\u202Elabel');

      final ImageNode blockedImg =
          ((imgDoc.blocks[1] as HtmlBlockNode).resolvedBlocks.single
                      as ParagraphNode)
                  .children
                  .single
              as ImageNode;
      expect(isBlockedImageNode(blockedImg), isTrue);
      expect(blockedImg.widthText, '50%');
      expect(blockedImg.heightText, '25%');
      expect(blockedImg.align, 'right');
      expect(blockedImg.title, 'ctrl\uFFFDtitle');

      // Mutating each new field flips ==, hashCode, contentHash, and blockContentEqualsNoHash.
      void assertBlockPairDiffers(
        MarkdownBlockNode a,
        MarkdownBlockNode b,
        String fieldName,
      ) {
        expect(a == b, isFalse, reason: '$fieldName: ==');
        expect(
          a.hashCode == b.hashCode,
          isFalse,
          reason: '$fieldName: hashCode',
        );
        expect(
          a.contentHash == b.contentHash,
          isFalse,
          reason: '$fieldName: contentHash',
        );
        expect(
          blockContentEqualsNoHash(a, b),
          isFalse,
          reason: '$fieldName: blockContentEqualsNoHash',
        );
      }

      ParagraphNode wrapInline(MarkdownInlineNode inline) =>
          createFrozenParagraphNode(
            blockId: 'p0',
            children: <MarkdownInlineNode>[inline],
            span: SourceSpan.zero,
          );

      // ImageNode fields.
      final ImageNode baseImg = createFrozenImageNode(
        destination: 'https://example.org/a.png',
        alt: 'a',
        title: null,
        width: null,
        height: null,
        widthText: '50%',
        heightText: '25%',
        align: 'left',
        children: emptyFrozenInlineList,
        span: SourceSpan.zero,
      );
      assertBlockPairDiffers(
        wrapInline(baseImg),
        wrapInline(
          createFrozenImageNode(
            destination: 'https://example.org/a.png',
            alt: 'a',
            title: null,
            width: null,
            height: null,
            widthText: '60%',
            heightText: '25%',
            align: 'left',
            children: emptyFrozenInlineList,
            span: SourceSpan.zero,
          ),
        ),
        'ImageNode.widthText',
      );
      assertBlockPairDiffers(
        wrapInline(baseImg),
        wrapInline(
          createFrozenImageNode(
            destination: 'https://example.org/a.png',
            alt: 'a',
            title: null,
            width: null,
            height: null,
            widthText: '50%',
            heightText: '30%',
            align: 'left',
            children: emptyFrozenInlineList,
            span: SourceSpan.zero,
          ),
        ),
        'ImageNode.heightText',
      );
      assertBlockPairDiffers(
        wrapInline(baseImg),
        wrapInline(
          createFrozenImageNode(
            destination: 'https://example.org/a.png',
            alt: 'a',
            title: null,
            width: null,
            height: null,
            widthText: '50%',
            heightText: '25%',
            align: 'right',
            children: emptyFrozenInlineList,
            span: SourceSpan.zero,
          ),
        ),
        'ImageNode.align',
      );

      // PictureInlineNode fields.
      const PictureInlineNode basePic = PictureInlineNode(
        lightSource: 'https://example.org/l.png',
        darkSource: 'https://example.org/d.png',
        alt: 'Logo',
        lightSourceSet: 'https://example.org/l.png 1x',
        title: 'T1',
        width: 100,
        height: 50,
        widthText: '100',
        heightText: '50',
        align: 'center',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l2.png 2x',
            title: 'T1',
            width: 100,
            height: 50,
            widthText: '100',
            heightText: '50',
            align: 'center',
          ),
        ),
        'PictureInlineNode.lightSourceSet',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l.png 1x',
            title: 'T2',
            width: 100,
            height: 50,
            widthText: '100',
            heightText: '50',
            align: 'center',
          ),
        ),
        'PictureInlineNode.title',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l.png 1x',
            title: 'T1',
            width: 200,
            height: 50,
            widthText: '100',
            heightText: '50',
            align: 'center',
          ),
        ),
        'PictureInlineNode.width',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l.png 1x',
            title: 'T1',
            width: 100,
            height: 60,
            widthText: '100',
            heightText: '50',
            align: 'center',
          ),
        ),
        'PictureInlineNode.height',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l.png 1x',
            title: 'T1',
            width: 100,
            height: 50,
            widthText: '50%',
            heightText: '50',
            align: 'center',
          ),
        ),
        'PictureInlineNode.widthText',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l.png 1x',
            title: 'T1',
            width: 100,
            height: 50,
            widthText: '100',
            heightText: '25%',
            align: 'center',
          ),
        ),
        'PictureInlineNode.heightText',
      );
      assertBlockPairDiffers(
        wrapInline(basePic),
        wrapInline(
          const PictureInlineNode(
            lightSource: 'https://example.org/l.png',
            darkSource: 'https://example.org/d.png',
            alt: 'Logo',
            lightSourceSet: 'https://example.org/l.png 1x',
            title: 'T1',
            width: 100,
            height: 50,
            widthText: '100',
            heightText: '50',
            align: 'right',
          ),
        ),
        'PictureInlineNode.align',
      );

      // AnchorInlineNode fields.
      final AnchorInlineNode baseAnchor = createFrozenAnchorInlineNode(
        id: 'a1',
        name: 'n1',
        children: const <MarkdownInlineNode>[TextNode('one')],
        hasExplicitId: true,
        span: SourceSpan.zero,
      );
      assertBlockPairDiffers(
        wrapInline(baseAnchor),
        wrapInline(
          createFrozenAnchorInlineNode(
            id: 'a1',
            name: 'n2',
            children: const <MarkdownInlineNode>[TextNode('one')],
            hasExplicitId: true,
            span: SourceSpan.zero,
          ),
        ),
        'AnchorInlineNode.name',
      );
      assertBlockPairDiffers(
        wrapInline(baseAnchor),
        wrapInline(
          createFrozenAnchorInlineNode(
            id: 'a1',
            name: 'n1',
            children: const <MarkdownInlineNode>[TextNode('two')],
            hasExplicitId: true,
            span: SourceSpan.zero,
          ),
        ),
        'AnchorInlineNode.children',
      );
      assertBlockPairDiffers(
        wrapInline(baseAnchor),
        wrapInline(
          createFrozenAnchorInlineNode(
            id: 'a1',
            name: 'n1',
            children: const <MarkdownInlineNode>[TextNode('one')],
            hasExplicitId: false,
            span: SourceSpan.zero,
          ),
        ),
        'AnchorInlineNode._hasExplicitId',
      );

      // LinkNode fields.
      final LinkNode baseLink = createFrozenLinkNode(
        destination: 'https://example.org',
        title: null,
        children: const <MarkdownInlineNode>[TextNode('go')],
        isAutolink: false,
        anchorId: 'lid1',
        anchorName: 'lname1',
        span: SourceSpan.zero,
      );
      assertBlockPairDiffers(
        wrapInline(baseLink),
        wrapInline(
          createFrozenLinkNode(
            destination: 'https://example.org',
            title: null,
            children: const <MarkdownInlineNode>[TextNode('go')],
            isAutolink: false,
            anchorId: 'lid2',
            anchorName: 'lname1',
            span: SourceSpan.zero,
          ),
        ),
        'LinkNode._anchorId',
      );
      assertBlockPairDiffers(
        wrapInline(baseLink),
        wrapInline(
          createFrozenLinkNode(
            destination: 'https://example.org',
            title: null,
            children: const <MarkdownInlineNode>[TextNode('go')],
            isAutolink: false,
            anchorId: 'lid1',
            anchorName: 'lname2',
            span: SourceSpan.zero,
          ),
        ),
        'LinkNode._anchorName',
      );

      // The has-summary bit of DetailsBlockNode._summaryFlags.
      assertBlockPairDiffers(
        createFrozenDetailsBlockNode(
          blockId: 'd0',
          summary: '',
          summaryInlines: emptyFrozenInlineList,
          initiallyOpen: false,
          children: emptyFrozenBlockList,
          hasSummaryElement: true,
          summaryDirection: HtmlDirection.none,
          span: SourceSpan.zero,
        ),
        createFrozenDetailsBlockNode(
          blockId: 'd0',
          summary: '',
          summaryInlines: emptyFrozenInlineList,
          initiallyOpen: false,
          children: emptyFrozenBlockList,
          hasSummaryElement: false,
          summaryDirection: HtmlDirection.none,
          span: SourceSpan.zero,
        ),
        'DetailsBlockNode._summaryFlags',
      );

      // AlignedBlockNode._anchorId.
      assertBlockPairDiffers(
        createFrozenAlignedBlockNode(
          blockId: 'a0',
          alignment: TableAlignment.center,
          children: emptyFrozenBlockList,
          anchorId: 'hero',
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: SourceSpan.zero,
        ),
        createFrozenAlignedBlockNode(
          blockId: 'a0',
          alignment: TableAlignment.center,
          children: emptyFrozenBlockList,
          anchorId: 'other',
          scope: AlignedBlockScope.div,
          direction: HtmlDirection.none,
          span: SourceSpan.zero,
        ),
        'AlignedBlockNode._anchorId',
      );
    });

    test('Test 5: inline <a href> pairing across emphasis/links, <kbd> '
        'entities/tags, depth-tracked nested <details> and <div align>, and '
        'blockPathAtLine inside HTML <details>', () {
      // Mutations that must fail this test:
      // (a) Flat non-recursive _resolveRawHtmlInlinePairs.
      // (b) Keeping bare <kbd> raw-substring fast path under resolveHtml: true.
      // (c) Closing <details> or <div align> on the first closing tag without
      //     depth tracking ('After' falls outside AlignedBlockNode).
      // (d) Rejecting attributed <summary class="s">.
      // (e) Failing to descend into HtmlBlockNode in resolveBlockPathAtLine.
      const MarkdownOptions opts = MarkdownOptions(resolveHtml: true);

      expect(
        engine
            .parse('**<a href="https://example.org">bold</a>**', options: opts)
            .toHtml()
            .trim(),
        '<p><strong><a href="https://example.org">bold</a></strong></p>',
      );
      expect(
        engine
            .parse(
              '<a href="https://a.org">x **[y](https://b.org)** z</a>',
              options: opts,
            )
            .toHtml()
            .trim(),
        '<p><a href="https://a.org">x </a><strong><a href="https://b.org">y</a></strong> z</p>',
      );
      expect(
        engine
            .parse(
              '[outer <a href="https://b.org">inner</a> tail](https://a.org)',
              options: opts,
            )
            .toHtml()
            .trim(),
        '<p><a href="https://a.org">outer </a><a href="https://b.org">inner</a> tail</p>',
      );
      expect(
        engine
            .parse('<kbd>&amp; <b>X</b></kbd>', options: opts)
            .toHtml()
            .trim(),
        '<p><kbd>&amp; <b>X</b></kbd></p>',
      );

      // Depth-tracked nested <details> with attributed <summary class="s">.
      final MarkdownDocument nestedDetailsDoc = engine.parse(
        '<details><summary class="s">Outer</summary>\n\n'
        '<details>\n\n'
        'Inner\n\n'
        '</details>\n\n'
        '</details>\n',
        options: opts,
      );
      expect(nestedDetailsDoc.blocks, hasLength(1));
      final DetailsBlockNode outerDetails =
          nestedDetailsDoc.blocks.single as DetailsBlockNode;
      expect(outerDetails.summary, 'Outer');
      expect(rawDetailsHasSummaryElement(outerDetails), isTrue);
      expect(outerDetails.children, hasLength(1));
      final DetailsBlockNode innerDetails =
          outerDetails.children.single as DetailsBlockNode;
      expect(rawDetailsHasSummaryElement(innerDetails), isFalse);
      expect(innerDetails.children.single.toPlainText(), 'Inner');

      // Depth-tracked <div align="center" id="hero&#x2d;1&#x0007;x"> with inner <div>.
      final MarkdownDocument nestedAlignedDoc = engine.parse(
        '<div align="center" id="hero&#x2d;1&#x0007;x">\n\n'
        '<div>\n\n'
        'Sub\n\n'
        '</div>\n\n'
        '**After**\n\n'
        '</div>\n',
        options: opts,
      );
      expect(nestedAlignedDoc.blocks, hasLength(1));
      final AlignedBlockNode aligned =
          nestedAlignedDoc.blocks.single as AlignedBlockNode;
      expect(aligned.alignment, TableAlignment.center);
      expect(rawAlignedAnchorId(aligned), 'hero-1\uFFFDx');
      expect(aligned.children.last, isA<ParagraphNode>());
      expect(aligned.children.last.toPlainText(), 'After');

      // blockPathAtLine descending into HtmlBlockNode -> AlignedBlockNode -> DetailsBlockNode -> HeadingNode.
      final MarkdownDocument htmlDetailsPathDoc = engine.parse(
        '<div>\n'
        '  <details>\n'
        '    <summary>S</summary>\n'
        '    <h2>Inside HTML Details</h2>\n'
        '  </details>\n'
        '</div>\n',
        options: opts,
      );
      final List<MarkdownBlockNode> path = htmlDetailsPathDoc.blockPathAtLine(
        4,
      );
      expect(path, hasLength(4));
      expect(path[0], isA<HtmlBlockNode>());
      expect(path[1], isA<AlignedBlockNode>());
      expect(path[2], isA<DetailsBlockNode>());
      expect(path[3], isA<HeadingNode>());
      expect(htmlDetailsPathDoc.lineOf(path), 4);
    });

    test('Test 6: all 263 targetCard engine-html-semantics GitHub corpus '
        'fixtures without a recorded exception match normalized expected '
        'HTML', () {
      // Mutations that must fail this test:
      // Any divergence from the recorded GitHub corpus fixtures on tag/attribute
      // allowlisting, <center>/style/<caption>/<svg>/<fieldset>/<abbr>/<cite>/<dfn>/<u>,
      // <details> summary omission, <tbody> wrapping, or crossed/unclosed inline tags.
      final Map<String, Object?> rawManifest =
          jsonDecode(readRepoFile('corpus/github/manifest.json'))
              as Map<String, Object?>;
      final GithubCorpusManifest manifest = GithubCorpusManifest.fromJson(
        rawManifest,
      );
      // A fixture with a recorded exception is held to its engine output by
      // the corpus gate (`evaluateGithubCorpus`), not to GitHub's recording.
      final List<GithubCorpusFixture> targetFixtures = manifest.fixtures
          .where(
            (GithubCorpusFixture f) =>
                f.targetCard == 'engine-html-semantics' &&
                f.recordedException == null,
          )
          .toList();
      expect(targetFixtures, hasLength(263));

      for (final GithubCorpusFixture fixture in targetFixtures) {
        final String input = readRepoFile(fixture.inputPath);
        final String expected = readRepoFile(fixture.expectedPath);
        final MarkdownOptions opts = defaultOptionsForGithubFixture(fixture);
        final MarkdownDocument doc = engine.parse(input, options: opts);
        final String actualNorm = normalizeGithubHtmlForComparison(
          doc.toHtml(),
          mode: fixture.mode,
        );
        final String expectedNorm = normalizeGithubHtmlForComparison(
          expected,
          mode: fixture.mode,
        );
        expect(
          actualNorm,
          expectedNorm,
          reason: 'Fixture ${fixture.id} (${fixture.mode}) mismatch',
        );
      }
    });

    test('Test 7: differential full vs parseIncremental vs '
        'StreamingMarkdownController parity including carried HTML headings on '
        'footnote documents and deep resolvedBlocks equality', () {
      // Mutations that must fail this test:
      // (a) Omitting _resolvedHeadingCount++ in rebindCarriedHtmlFragmentHeadings
      //     (causes outline on footnote + HTML-heading-only doc to return []).
      // (b) Failing to accumulate (raw.span - prev.span) + prevChildDeltas in
      //     _resolveCarriedBlock.
      // (c) Dropping child deltas in rebindMatchedBlock or rebindBlockIdsWithAllocator.
      // (d) Relying only on HtmlBlockNode.operator == instead of deep resolvedBlocks
      //     and entries comparison.
      const MarkdownOptions opts = MarkdownOptions(
        resolveHtml: true,
        headingSlugStyle: MarkdownSlugStyle.github,
      );

      // (a) Footnote + HTML-heading-only doc under parseIncremental.
      const String fnSrc = 'Ref[^1]\n\n<h2>HTML head</h2>\n\n[^1]: note\n';
      final MarkdownDocument fnDoc = engine.parse(fnSrc, options: opts);
      expect(fnDoc.outline, hasLength(1));
      expect(fnDoc.outline.single.slug, 'html-head');
      expect(fnDoc.outline.single.line, 3);

      debugResetHtmlFragmentParseCount();
      final IncrementalParseResult fnInc1 = incremental.parseIncremental(
        'Intro\n\n$fnSrc',
        previousDocument: fnDoc,
        editStartOffset: 0,
        editOldEndOffset: 0,
        editNewEndOffset: 'Intro\n\n'.length,
        options: opts,
      );
      expect(debugHtmlFragmentParseCount, 0);
      expect(fnInc1.document.outline, hasLength(1));
      expect(fnInc1.document.outline.single.slug, 'html-head');
      expect(fnInc1.document.outline.single.line, 5);
      _assertDocumentsParity(
        fnInc1.document,
        engine.parse('Intro\n\n$fnSrc', options: opts),
        label: 'fnInc1',
      );

      final IncrementalParseResult fnInc2 = incremental.parseIncremental(
        '<h2>HTML head</h2>\n\nIntro\n\n$fnSrc',
        previousDocument: fnInc1.document,
        editStartOffset: 0,
        editOldEndOffset: 0,
        editNewEndOffset: '<h2>HTML head</h2>\n\n'.length,
        options: opts,
      );
      expect(
        fnInc2.document.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>['html-head', 'html-head-1'],
      );
      _assertDocumentsParity(
        fnInc2.document,
        engine.parse('<h2>HTML head</h2>\n\nIntro\n\n$fnSrc', options: opts),
        label: 'fnInc2',
      );

      // (b) Multi-section rich document across streaming and 25 sequential edits.
      String current =
          '# Intro\n\n'
          '<h2>Shared</h2>\n\n'
          '  <h2>Indented</h2>\n\n'
          '<h3 id="custom">Shared</h3>\n\n'
          '## Shared\n\n'
          '<p>HTML para with <a href="https://example.org/h">link</a> and '
          '<img src="https://example.org/p.png" width="50%" alt="P"></p>\n\n'
          '<table><tr><td>Cell</td></tr></table>\n\n'
          '<div>\n'
          '  <details>\n'
          '    <summary>HTML S</summary>\n'
          '    <h2>Inside</h2>\n'
          '  </details>\n'
          '</div>\n\n'
          '- List item\n\n'
          '  <details>\n'
          '  <summary>Nested MD</summary>\n\n'
          '  <details>\n\n'
          '  Deep body\n\n'
          '  </details>\n\n'
          '  </details>\n\n'
          '<div align="center" id="hero">\n\n'
          '<div>\n\n'
          'Sub\n\n'
          '</div>\n\n'
          '**After**\n\n'
          '</div>\n\n'
          '<picture>\n'
          '  <source media="(prefers-color-scheme: dark)" srcset="https://example.org/d.png">\n'
          '  <source media="(prefers-color-scheme: light)" srcset="https://example.org/l.png">\n'
          '  <img src="https://example.org/l.png" alt="Logo">\n'
          '</picture>\n\n'
          'Cite[^1] and **<a href="https://example.org/b">bold</a>**.\n\n'
          '[^1]: Footnote body.\n';

      final MarkdownDocument baseFull = engine.parse(current, options: opts);

      // Chunked streaming parity (both chunkSize=7 and chunkSize=23).
      for (final int chunkSize in <int>[7, 23]) {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: opts,
        );
        for (int i = 0; i < current.length; i += chunkSize) {
          final int end = i + chunkSize < current.length
              ? i + chunkSize
              : current.length;
          stream.append(current.substring(i, end));
        }
        final MarkdownDocument streamed = stream.finish();
        _assertDocumentsParity(
          streamed,
          baseFull,
          label: 'stream(chunk=$chunkSize)',
        );
      }

      // 25 sequential parseIncremental + reconcileBlockIds edits.
      MarkdownDocument incDoc = baseFull;
      final List<String> editSnippets = <String>[
        'Lead paragraph 0.\n\n',
        '## Extra heading\n\n',
        '<h2>Shared</h2>\n\n',
        '<p>Inserted <a id="ins" href="https://example.org/i">i</a></p>\n\n',
        'Plain line.\n\n',
      ];
      for (int step = 0; step < 25; step++) {
        final String snippet = editSnippets[step % editSnippets.length];
        final int insertPos;
        if (step % 3 == 0) {
          insertPos = 0;
        } else if (step % 3 == 1) {
          final int mid = current.indexOf('## Shared');
          insertPos = mid >= 0 ? mid : 0;
        } else {
          final int tail = current.indexOf('[^1]:');
          insertPos = tail >= 0 ? tail : current.length;
        }
        final String nextSource =
            '${current.substring(0, insertPos)}$snippet${current.substring(insertPos)}';
        final IncrementalParseResult incRes = incremental.parseIncremental(
          nextSource,
          previousDocument: incDoc,
          editStartOffset: insertPos,
          editOldEndOffset: insertPos,
          editNewEndOffset: insertPos + snippet.length,
          options: opts,
        );
        final MarkdownDocument fresh = engine.parse(nextSource, options: opts);
        _assertDocumentsParity(incRes.document, fresh, label: 'incStep=$step');

        debugResetHtmlFragmentParseCount();
        final MarkdownDocument reconciled = reconcileBlockIds(incDoc, fresh);
        expect(debugHtmlFragmentParseCount, 0);
        _assertDocumentsParity(reconciled, fresh, label: 'reconcileStep=$step');

        current = nextSource;
        incDoc = incRes.document;
      }
    });
  });

  group('HTML semantics (resolveHtml) fix-round coverage', () {
    test('MarkdownOptions ==, hashCode and copyWith cover resolveHtml', () {
      // Mutation: dropping resolveHtml from operator ==, hashCode, or copyWith.
      const MarkdownOptions off = MarkdownOptions();
      const MarkdownOptions on = MarkdownOptions(resolveHtml: true);
      expect(off.resolveHtml, isFalse);
      expect(on == off, isFalse);
      expect(on.hashCode == off.hashCode, isFalse);
      expect(on, const MarkdownOptions(resolveHtml: true));
      expect(on.hashCode, const MarkdownOptions(resolveHtml: true).hashCode);
      expect(off.copyWith(resolveHtml: true), on);
      expect(off.copyWith(resolveHtml: true).resolveHtml, isTrue);
      expect(on.copyWith(resolveHtml: false), off);
      expect(on.copyWith().resolveHtml, isTrue);
      const MarkdownOptions ext = MarkdownOptions.extended(resolveHtml: true);
      expect(ext.copyWith(gfmTables: false).resolveHtml, isTrue);
    });

    test('Two HTML blocks with equal literals and different heading slugs '
        'differ in contentHash and blockContentEqualsNoHash', () {
      // Mutation: omitting hashResolvedHtmlHeadingSlugs from
      // HtmlBlockNode._computeContentHash or the slug comparison from
      // blockContentEqualsNoHash.
      const MarkdownOptions opts = MarkdownOptions(resolveHtml: true);
      final HtmlBlockNode first =
          engine.parse('<h2>Dup</h2>\n', options: opts).blocks.single
              as HtmlBlockNode;
      final HtmlBlockNode second =
          engine.parse('# Dup\n\n<h2>Dup</h2>\n', options: opts).blocks.last
              as HtmlBlockNode;
      expect(second.literal, first.literal);
      expect(first.resolvedBlocks.whereType<HeadingNode>().single.slug, 'dup');
      expect(
        second.resolvedBlocks.whereType<HeadingNode>().single.slug,
        'dup-1',
      );
      expect(first.contentHash, isNot(second.contentHash));
      expect(blockContentEqualsNoHash(first, second), isFalse);
      final HtmlBlockNode again =
          engine.parse('<h2>Dup</h2>\n', options: opts).blocks.single
              as HtmlBlockNode;
      expect(again.contentHash, first.contentHash);
      expect(blockContentEqualsNoHash(first, again), isTrue);
    });

    test('<code> raw tags keep an inner <b> URL from autolinking under '
        'resolveHtml', () {
      // Mutation: skipping the _rawCodeSkipTagDelta bookkeeping in
      // _applyGfmAutolinks.
      const MarkdownOptions opts = MarkdownOptions(resolveHtml: true);
      final String html = engine
          .parse('<code>x <b>https://e.org</b></code>\n', options: opts)
          .toHtml();
      expect(html, contains('https://e.org'));
      expect(html, isNot(contains('href="https://e.org')));
      final String outside = engine
          .parse('x <b>https://e.org</b>\n', options: opts)
          .toHtml();
      expect(outside, contains('<a href="https://e.org"'));
    });

    test('rebindMatchedBlock does not reuse a resolved HTML block for a '
        'document parsed with resolveHtml off', () {
      // Mutation: dropping the resolveHtml comparison from
      // _sameHtmlResolutionConfig.
      const String src = '<h2>Head</h2>\n';
      final HtmlBlockNode prev =
          engine
                  .parse(src, options: const MarkdownOptions(resolveHtml: true))
                  .blocks
                  .single
              as HtmlBlockNode;
      final HtmlBlockNode next =
          engine.parse(src, options: const MarkdownOptions()).blocks.single
              as HtmlBlockNode;
      expect(prev.blockId, next.blockId);
      expect(prev.span, next.span);
      final HtmlBlockNode rebound =
          rebindMatchedBlock(prev, next) as HtmlBlockNode;
      expect(identical(rebound, prev), isFalse);
      expect(rawHtmlBlockOptions(rebound)?.resolveHtml ?? false, isFalse);
      expect(rawPreResolvedHtmlFragment(rebound), isNull);
      final HtmlBlockNode back =
          rebindMatchedBlock(next, prev) as HtmlBlockNode;
      expect(identical(back, next), isFalse);
      expect(rawPreResolvedHtmlFragment(back), isNotNull);
      expect(rawHtmlBlockOptions(back)?.resolveHtml, isTrue);
    });

    test('rebindBlockIdsWithAllocator keeps the shifted child spans of an '
        'HtmlBlockNode', () {
      // Mutation: rebuilding the node with childOffsetDelta: 0 and
      // childLineDelta: 0 in rebindBlockIdsWithAllocator.
      const MarkdownOptions opts = MarkdownOptions(resolveHtml: true);
      const String body = '<h2>Moved</h2>\n';
      final HtmlBlockNode original =
          engine.parse(body, options: opts).blocks.single as HtmlBlockNode;
      const String prefix = 'Lead\n\nMore\n\n';
      final HtmlBlockNode expected =
          engine.parse('$prefix$body', options: opts).blocks.last
              as HtmlBlockNode;
      final HtmlBlockNode shifted = original.shiftSpan(
        expected.span.startOffset - original.span.startOffset,
        expected.span.startLine - original.span.startLine,
      );
      expect(
        shifted.resolvedBlocks.single.span,
        expected.resolvedBlocks.single.span,
      );
      final HtmlBlockNode rebound =
          rebindBlockIdsWithAllocator(shifted, (String _) => 'fresh-id')
              as HtmlBlockNode;
      expect(rebound.blockId, 'fresh-id');
      expect(rebound.span, expected.span);
      expect(rebound.resolvedBlocks, hasLength(1));
      expect(
        rebound.resolvedBlocks.single.span,
        expected.resolvedBlocks.single.span,
      );
      expect(rebound.resolvedBlocks.single.blockId, startsWith('fresh-id'));

      // An unmatched, shifted HTML block carried through an incremental edit
      // and reconciled keeps correct child spans too.
      const String doc = '$prefix$body';
      final MarkdownDocument base = engine.parse(doc, options: opts);
      const String edited = 'New first\n\n$doc';
      final IncrementalParseResult inc = incremental.parseIncremental(
        edited,
        previousDocument: base,
        editStartOffset: 0,
        editOldEndOffset: 0,
        editNewEndOffset: 'New first\n\n'.length,
        options: opts,
      );
      final MarkdownDocument fresh = engine.parse(edited, options: opts);
      final MarkdownDocument reconciled = reconcileBlockIds(base, fresh);
      for (final MarkdownDocument d in <MarkdownDocument>[
        inc.document,
        reconciled,
      ]) {
        final HtmlBlockNode h = d.blocks.last as HtmlBlockNode;
        final HtmlBlockNode f = fresh.blocks.last as HtmlBlockNode;
        expect(h.span, f.span);
        expect(h.resolvedBlocks.single.span, f.resolvedBlocks.single.span);
      }
    });

    test('streaming settles identically to parse for HTML containers that '
        'hold definition lists, mid-stream and at finish', () {
      // Block quotes and lists never hold a definition list (the pass runs on
      // the top level only), so their <details> children settle like parse.
      // The budget-sensitive mutations of _holdsDefinitionList live in
      // stream_budget_test.dart.
      final MarkdownOptions opts = const MarkdownOptions.extended().copyWith(
        resolveHtml: true,
      );
      const List<String> sources = <String>[
        '> <details>\n>\n> Term\n> : Def\n>\n> </details>\n\nTail\n',
        '- <details>\n\n  Term\n  : Def\n\n  </details>\n\nTail\n',
        '<details>\n\nTerm\n: Def\n\n</details>\n\nTail\n',
        '<details>\n\n<details>\n\nTerm\n: Def\n\n</details>\n\n'
            '</details>\n\nTail\n',
      ];
      for (final String source in sources) {
        for (final int chunk in <int>[1, 5]) {
          final StreamingMarkdownController ctrl = StreamingMarkdownController(
            options: opts,
          );
          for (int i = 0; i < source.length; i += chunk) {
            final int end = i + chunk < source.length
                ? i + chunk
                : source.length;
            ctrl.append(source.substring(i, end));
            final String prefix = source.substring(0, end);
            _assertDocumentsParity(
              ctrl.document,
              engine.parse(prefix, options: opts),
              label: 'mid-stream chunk=$chunk end=$end of ${source.hashCode}',
            );
          }
          _assertDocumentsParity(
            ctrl.finish(),
            engine.parse(source, options: opts),
            label: 'finish chunk=$chunk of ${source.hashCode}',
          );
        }
      }
    });
  });

  group('HTML5 numeric and named character references in raw HTML', () {
    test('maps C1 numeric references in raw HTML blocks under resolveHtml and '
        'keeps legacy C1 code points when resolveHtml is off', () {
      // Mutations:
      // (a) Skip the HTML5 C1 replacement table under html5.
      // (b) Apply the HTML5 C1 replacement table under legacy.
      const String numericSource =
          '<div>A&#65 B&#0; C&#x110000; D&#x80; E&#65; F&#x9F; '
          'G&#xD800;</div>\n'
          '\n'
          'Inline: <span>A&#65 B&#0; C&#x110000; D&#x80; E&#65;</span>\n'
          '\n'
          'Markdown text: A&#65 B&#0; C&#x110000; D&#x80; E&#65;\n';

      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(numericSource, options: opts);
        expect(doc.blocks, hasLength(3));
        final HtmlBlockNode rawBlock = doc.blocks.first as HtmlBlockNode;
        expect(
          rawBlock.resolvedBlocks.single.toPlainText(),
          'AA B\uFFFD C\uFFFD D\u20AC EA F\u0178 G\uFFFD',
        );
        expect(
          doc.renderedTextOf(rawBlock).text,
          'AA B\uFFFD C\uFFFD D\u20AC EA F\u0178 G\uFFFD',
        );

        final ParagraphNode inlineSpanPara = doc.blocks[1] as ParagraphNode;
        expect(
          inlineSpanPara.toPlainText(),
          startsWith('Inline: A&#65 B\uFFFD C\uFFFD D'),
        );
        expect(inlineSpanPara.toPlainText(), endsWith(' EA'));
        expect(
          doc.renderedTextOf(inlineSpanPara).text,
          startsWith('Inline: A&#65 B\uFFFD C\uFFFD D'),
        );
        expect(doc.renderedTextOf(inlineSpanPara).text, endsWith(' EA'));

        final ParagraphNode markdownPara = doc.blocks[2] as ParagraphNode;
        expect(
          markdownPara.toPlainText(),
          startsWith('Markdown text: A&#65 B\uFFFD C\uFFFD D'),
        );
        expect(markdownPara.toPlainText(), endsWith(' EA'));
        expect(
          doc.renderedTextOf(markdownPara).text,
          startsWith('Markdown text: A&#65 B\uFFFD C\uFFFD D'),
        );
        expect(doc.renderedTextOf(markdownPara).text, endsWith(' EA'));
      }

      final MarkdownDocument legacyDoc = engine.parse(
        '<div>&check; &#x80;</div>\n',
      );
      final HtmlBlockNode legacyBlock =
          legacyDoc.blocks.single as HtmlBlockNode;
      expect(legacyBlock.resolvedBlocks.single.toPlainText(), '\u2713 \u0080');
    });

    test('decodes HTML5-only named character references across block text, '
        'inline title, picture source, table and cell ids, and abbr title', () {
      const String namedBlockSource =
          '<div>&hearts; &check; &mdash; '
          '&CounterClockwiseContourIntegral;</div>\n'
          '\n'
          '<p><a href="https://example.org" '
          'title="&hearts; &amp; &check;">Named entity title</a></p>\n';

      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument namedDoc = engine.parse(
          namedBlockSource,
          options: opts,
        );
        final HtmlBlockNode divBlock = namedDoc.blocks[0] as HtmlBlockNode;
        expect(
          divBlock.resolvedBlocks.single.toPlainText(),
          '\u2665 \u2713 \u2014 \u2233',
        );
        final HtmlBlockNode pBlock = namedDoc.blocks[1] as HtmlBlockNode;
        final ParagraphNode pPara =
            pBlock.resolvedBlocks.single as ParagraphNode;
        expect((pPara.children.single as LinkNode).title, '\u2665 & \u2713');

        // Standalone HTML-block <img> with &apos; in alt.
        final MarkdownDocument blockImgDoc = engine.parse(
          '<img alt="it&apos;s" src="a.png">\n',
          options: opts,
        );
        final HtmlBlockNode blockImgHtml =
            blockImgDoc.blocks.single as HtmlBlockNode;
        final ParagraphNode blockImgPara =
            blockImgHtml.resolvedBlocks.single as ParagraphNode;
        final ImageNode blockImg = blockImgPara.children.single as ImageNode;
        expect(blockImg.alt, "it's");
        expect(blockImg.destination, 'a.png');

        // Inline title and apos attributes.
        final MarkdownDocument inlineTitleDoc = engine.parse(
          'Inline <a href="https://example.com/?q=it&apos;s" '
          'title="ok &check;">link</a> and '
          '<img alt="it&apos;s" title="img &check;" src="b.png">.\n',
          options: opts,
        );
        final ParagraphNode inlinePara =
            inlineTitleDoc.blocks.single as ParagraphNode;
        final LinkNode inlineLink = inlinePara.children
            .whereType<LinkNode>()
            .single;
        expect(inlineLink.destination, "https://example.com/?q=it's");
        expect(inlineLink.title, 'ok \u2713');
        final ImageNode inlineImg = inlinePara.children
            .whereType<ImageNode>()
            .single;
        expect(inlineImg.alt, "it's");
        expect(inlineImg.title, 'img \u2713');

        // <picture> source and fallback img.
        final MarkdownDocument picDoc = engine.parse(
          'Pic <picture>'
          '<source media="(prefers-color-scheme: dark)" '
          'srcset="https://example.org/dark.png?k=&check;">'
          '<img src="https://example.org/light.png?k=&check;" alt="&check;">'
          '</picture>\n',
          options: opts,
        );
        final ParagraphNode picPara = picDoc.blocks.single as ParagraphNode;
        final PictureInlineNode pic = picPara.children
            .whereType<PictureInlineNode>()
            .single;
        expect(pic.darkSource, 'https://example.org/dark.png?k=\u2713');
        expect(pic.lightSource, 'https://example.org/light.png?k=\u2713');
        expect(pic.alt, '\u2713');

        // Table and table cell id.
        final MarkdownDocument tableDoc = engine.parse(
          '<table id="tbl-&check;"><tr>'
          '<td id="cell-&check;">cell</td>'
          '</tr></table>\n',
          options: opts,
        );
        expect(tableDoc.toHtml(), contains('id="user-content-tbl-\u2713"'));
        expect(tableDoc.toHtml(), contains('id="user-content-cell-\u2713"'));
        final TableNode resolvedTable =
            (tableDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as TableNode;
        final AnchorInlineNode tableAnchor =
            resolvedTable.rows.first.first.children.first as AnchorInlineNode;
        expect(tableAnchor.id, 'tbl-\u2713');
      }

      // abbr title under engine tag set (resolveHtml: true) and default
      // options (resolveHtml: false).
      final MarkdownOptions engineTagOpts = const MarkdownOptions.github()
          .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);
      final MarkdownDocument abbrBlockDoc = engine.parse(
        '<div><abbr title="ok &check;">HTML</abbr></div>\n\n'
        'Inline <abbr title="ok &check;">HTML</abbr> end.\n',
        options: engineTagOpts,
      );
      final AlignedBlockNode abbrDiv =
          (abbrBlockDoc.blocks[0] as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ParagraphNode abbrDivPara =
          abbrDiv.children.single as ParagraphNode;
      expect(
        (abbrDivPara.children.single as AbbrInlineNode).title,
        'ok \u2713',
      );
      expect(
        abbrBlockDoc.toHtml(),
        contains('<abbr title="ok \u2713">HTML</abbr>'),
      );

      final MarkdownDocument legacyAbbrDoc = engine.parse(
        '<div><abbr title="ok &check;">HTML</abbr></div>\n',
      );
      final ParagraphNode legacyAbbrPara =
          (legacyAbbrDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ParagraphNode;
      expect(
        (legacyAbbrPara.children.single as AbbrInlineNode).title,
        'ok \u2713',
      );
    });
  });

  group('Raw-HTML decode sites distinguish html5 from legacy profile', () {
    test('text loose in an HTML block decodes under the active profile', () {
      // Mutation: decode the tree builder's text tokens under
      // HtmlTokenProfile.legacy whatever the options (red: the html5 block
      // keeps `&copy` and draws U+0080).
      const String input = '<dl>&copy &#x80;</dl>\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final HtmlBlockNode html5Block = html5Doc.blocks.single as HtmlBlockNode;
      expect(html5Doc.renderedTextOf(html5Block).text, '\u00A9 \u20AC');

      for (final MarkdownOptions legacyOpts in <MarkdownOptions>[
        const MarkdownOptions.gfm(),
        const MarkdownOptions(),
      ]) {
        final MarkdownDocument legacyDoc = engine.parse(
          input,
          options: legacyOpts,
        );
        final HtmlBlockNode legacyBlock =
            legacyDoc.blocks.single as HtmlBlockNode;
        expect(legacyDoc.renderedTextOf(legacyBlock).text, '&copy \u0080');
      }
    });

    test('unquoted HTML-block attribute decoding uses the active profile', () {
      // Mutation: pass HtmlTokenProfile.legacy for unquoted attributes in
      // _HtmlTokenizer.step.
      const String input =
          '<div><a href=https://example.org title=&copy!&#x80;>x</a></div>\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final AlignedBlockNode html5Div =
          (html5Doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ParagraphNode html5Para = html5Div.children.single as ParagraphNode;
      expect((html5Para.children.single as LinkNode).title, '\u00A9!\u20AC');

      for (final MarkdownOptions legacyOpts in <MarkdownOptions>[
        const MarkdownOptions.gfm(),
        const MarkdownOptions(),
      ]) {
        final MarkdownDocument legacyDoc = engine.parse(
          input,
          options: legacyOpts,
        );
        final ParagraphNode legacyPara =
            (legacyDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        expect((legacyPara.children.single as LinkNode).title, '&copy!\u0080');
      }
    });

    test('<pre> leading text decoding uses the active profile', () {
      // Mutation: pass HtmlTokenProfile.legacy for leading text in
      // _extractVerbatimPreText.
      const String input = '<pre>&amp c &#x80;</pre>\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final CodeBlockNode html5Pre =
          (html5Doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as CodeBlockNode;
      expect(html5Pre.literal, '& c \u20AC');

      for (final MarkdownOptions legacyOpts in <MarkdownOptions>[
        const MarkdownOptions.gfm(),
        const MarkdownOptions(),
      ]) {
        final MarkdownDocument legacyDoc = engine.parse(
          input,
          options: legacyOpts,
        );
        final CodeBlockNode legacyPre =
            (legacyDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as CodeBlockNode;
        expect(legacyPre.literal, '&amp c \u0080');
      }
    });

    test('<pre> nested element text walk uses the active profile', () {
      // Mutation: pass HtmlTokenProfile.legacy inside _extractVerbatimPreText's
      // nested walk.
      const String input = '<pre><code>&amp c &#x80;</code></pre>\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final CodeBlockNode html5Pre =
          (html5Doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as CodeBlockNode;
      expect(html5Pre.literal, '& c \u20AC');

      for (final MarkdownOptions legacyOpts in <MarkdownOptions>[
        const MarkdownOptions.gfm(),
        const MarkdownOptions(),
      ]) {
        final MarkdownDocument legacyDoc = engine.parse(
          input,
          options: legacyOpts,
        );
        final CodeBlockNode legacyPre =
            (legacyDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as CodeBlockNode;
        expect(legacyPre.literal, '&amp c \u0080');
      }
    });

    test('HTML-block <code> literal extraction uses the active profile', () {
      // Mutation: pass HtmlTokenProfile.legacy in _extractCodeLiteral.
      const String input = '<div><code>&amp c &#x80;</code></div>\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final AlignedBlockNode html5Div =
          (html5Doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final ParagraphNode html5Para = html5Div.children.single as ParagraphNode;
      expect((html5Para.children.single as CodeSpanNode).literal, '& c \u20AC');

      for (final MarkdownOptions legacyOpts in <MarkdownOptions>[
        const MarkdownOptions.gfm(),
        const MarkdownOptions(),
      ]) {
        final MarkdownDocument legacyDoc = engine.parse(
          input,
          options: legacyOpts,
        );
        final ParagraphNode legacyPara =
            (legacyDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode;
        expect(
          (legacyPara.children.single as CodeSpanNode).literal,
          '&amp c \u0080',
        );
      }
    });

    test('inline <img> attribute decoding uses the active profile', () {
      // Mutation: pass HtmlTokenProfile.legacy in _tryParseImgTag.
      const String input =
          'Inline <img src="https://example.org/?q=&copy" '
          'alt="&copy &#x80;" title="&nbsp!">\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final ImageNode html5Img = (html5Doc.blocks.single as ParagraphNode)
          .children
          .whereType<ImageNode>()
          .single;
      expect(html5Img.destination, 'https://example.org/?q=\u00A9');
      expect(html5Img.destination, endsWith('\u00A9'));
      expect(html5Img.alt, '\u00A9 \u20AC');
      expect(html5Img.title, '\u00A0!');

      final MarkdownDocument legacyDoc = engine.parse(input);
      final ImageNode legacyImg = (legacyDoc.blocks.single as ParagraphNode)
          .children
          .whereType<ImageNode>()
          .single;
      expect(legacyImg.destination, 'https://example.org/?q=&copy');
      expect(legacyImg.alt, '&copy \u0080');
      expect(legacyImg.title, '&nbsp!');
    });

    test('inline <a> attribute decoding uses the html5 profile', () {
      // Mutation: pass HtmlTokenProfile.legacy for inline <a> attributes in
      // _InlineHtmlStackBuilder.
      const String input =
          'Inline <a href="https://example.org/?q=&copy" '
          'title="&copy &#x80;">link</a>\n';

      final MarkdownDocument html5Doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final LinkNode link = (html5Doc.blocks.single as ParagraphNode).children
          .whereType<LinkNode>()
          .single;
      expect(link.destination, 'https://example.org/?q=\u00A9');
      expect(link.destination, endsWith('\u00A9'));
      expect(link.title, '\u00A9 \u20AC');
    });

    test('engine phrasing inline id extraction uses the html5 profile', () {
      // Mutation: pass HtmlTokenProfile.legacy in
      // _InlineHtmlStackBuilder._cleanInlineId.
      const String input = 'Inline <u id="u-&copy!&#x80;">text</u>\n';
      final MarkdownOptions opts = const MarkdownOptions.github().copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );

      final MarkdownDocument doc = engine.parse(input, options: opts);
      final AnchorInlineNode anchor = (doc.blocks.single as ParagraphNode)
          .children
          .whereType<AnchorInlineNode>()
          .single;
      expect(anchor.id, 'u-\u00A9!\u20AC');
    });

    test('sanitized inline open-tag formatting uses the html5 profile', () {
      // Mutation: pass HtmlTokenProfile.legacy in
      // _InlineHtmlStackBuilder._formatSanitizedInlineOpenTag.
      const String input = 'Inline <span title="&copy &#x80;">text</span>\n';

      final MarkdownDocument doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      expect(doc.toHtml(), contains('title="\u00A9 \u20AC"'));
    });

    test('<div align> container id decoding uses the html5 profile', () {
      // Mutation: pass HtmlTokenProfile.legacy in HtmlTreeBuilder.beginRun.
      const String input =
          '<div align="center" id="d-&copy!&#x80;">\n\nBody\n\n</div>\n';

      final MarkdownDocument doc = engine.parse(
        input,
        options: const MarkdownOptions.github(),
      );
      final AlignedBlockNode aligned = doc.blocks.single as AlignedBlockNode;
      expect(rawAlignedAnchorId(aligned), 'd-\u00A9!\u20AC');
      expect(doc.toHtml(), contains('id="user-content-d-\u00A9!\u20AC"'));
    });

    test('<center> container id decoding uses the html5 profile', () {
      // Mutation: pass HtmlTokenProfile.legacy in HtmlTreeBuilder.beginRun.
      const String input =
          '<center id="c-&copy!&#x80;">\n\nBody\n\n</center>\n';
      final MarkdownOptions opts = const MarkdownOptions.github().copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );

      final MarkdownDocument doc = engine.parse(input, options: opts);
      final AlignedBlockNode aligned = doc.blocks.single as AlignedBlockNode;
      expect(rawAlignedAnchorId(aligned), 'c-\u00A9!\u20AC');
      expect(doc.toHtml(), contains('id="user-content-c-\u00A9!\u20AC"'));
    });
  });

  group('HTML5 CDATA, processing instructions, and comments', () {
    test('ends CDATA and processing instructions at the first > under '
        'resolveHtml while keeping legacy delimiters when resolveHtml is off', () {
      // Mutations:
      // (a) End CDATA at `]]>` or processing instructions at `?>` under
      //     `resolveHtml` -> drops `b ]]>` and `0; ?>` from the two raw blocks.
      // (b) Drop inline CDATA or processing-instruction nodes whole under
      //     `resolveHtml` -> omits ` d ]]>` and ` f ?>` from the paragraph.
      // (c) Leave the text after an inline bogus comment undecoded -> draws
      //     `&lt;b&gt;` for `<b>`.
      // (d) Read the abrupt `<!-->` and `<!--->` under the legacy profile ->
      //     draws `x` with `resolveHtml` off.
      const String source =
          '<![CDATA[ a > b ]]>\n'
          '\n'
          '<?php echo 1 > 0; ?>\n'
          '\n'
          'Inline <![CDATA[ c > d ]]> and <?x e > f ?> and <!-- g > h --> end.\n';

      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(source, options: opts);
        // The text the CDATA section leaves waits for a block to end it, so
        // the two raw blocks are one run: one HTML block whose anonymous
        // paragraph holds both texts, as a browser lays out GitHub's HTML.
        expect(doc.blocks, hasLength(2));
        // GitHub writes `]]&gt;` and `?&gt;`; how the export escapes `>` in
        // the text of a raw block is the serializer's, so the comparison
        // reads `&gt;` as `>`.
        expect(
          doc.toHtml().replaceAll('&gt;', '>'),
          ' b ]]>\n'
          ' 0; ?>\n'
          '<p>Inline  d ]]> and  f ?> and  end.</p>\n',
        );
        expect(
          doc.toHtml(),
          endsWith('<p>Inline  d ]]&gt; and  f ?&gt; and  end.</p>\n'),
        );

        final HtmlBlockNode rawBlocks = doc.blocks[0] as HtmlBlockNode;
        final ParagraphNode inlinePara = doc.blocks[1] as ParagraphNode;
        // The rendered text drops a block's leading white space, as a
        // browser lays it out, so ` b ]]>` reads without its first space
        // here; the export above keeps it.
        expect(doc.renderedTextOf(rawBlocks).text, 'b ]]> 0; ?>');
        expect(
          doc.renderedTextOf(inlinePara).text,
          'Inline d ]]> and f ?> and end.',
        );

        for (final String abruptComment in <String>[
          '<div><!-->x</div>\n',
          '<div><!--->x</div>\n',
        ]) {
          final MarkdownDocument abruptDoc = engine.parse(
            abruptComment,
            options: opts,
          );
          expect(abruptDoc.renderedTextOf(abruptDoc.blocks.single).text, 'x');
          expect(abruptDoc.toHtml(), '<div>x</div>\n');
        }

        final MarkdownDocument decodedDoc = engine.parse(
          'a <?x > &lt;b&gt; ?> z\n',
          options: opts,
        );
        expect(
          decodedDoc.renderedTextOf(decodedDoc.blocks.single).text,
          'a <b> ?> z',
        );
      }

      final HtmlBlockNode legacyAbrupt =
          engine.parse('<div><!-->x</div>\n').blocks.single as HtmlBlockNode;
      expect(legacyAbrupt.resolvedBlocks, isEmpty);

      final MarkdownDocument defaultDoc = engine.parse(source);
      final HtmlBlockNode defaultCdata = defaultDoc.blocks[0] as HtmlBlockNode;
      expect(defaultCdata.resolvedBlocks, isEmpty);
      final HtmlBlockNode defaultPi = defaultDoc.blocks[1] as HtmlBlockNode;
      expect(defaultPi.resolvedBlocks, isEmpty);
      expect(
        defaultDoc.renderedTextOf(defaultDoc.blocks[2]).text,
        'Inline and and end.',
      );
    });

    test('reads the tags after an inline bogus comment as tags under '
        'resolveHtml', () {
      // Mutation: emit everything after the bogus comment's `>` as one text
      // node -> draws the literal `<b>bold</b>` and exports it escaped, where
      // an HTML block reads the same tags as a bold element.
      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(
          'a <?x > <b>bold</b> ?> z\n',
          options: opts,
        );
        expect(doc.toHtml(), '<p>a  <b>bold</b> ?&gt; z</p>\n');
        expect(doc.renderedTextOf(doc.blocks.single).text, 'a bold ?> z');

        final MarkdownDocument kbdDoc = engine.parse(
          'a <![CDATA[ > <kbd>k</kbd> <!-- c --> d ]]> z\n',
          options: opts,
        );
        final ParagraphNode kbdPara = kbdDoc.blocks.single as ParagraphNode;
        final KbdInlineNode kbd = kbdPara.children
            .whereType<KbdInlineNode>()
            .single;
        expect((kbd.children.single as TextNode).text, 'k');
        expect(kbdDoc.renderedTextOf(kbdPara).text, 'a k d ]]> z');

        final MarkdownDocument blockDoc = engine.parse(
          '<div><![CDATA[ a > <b>x</b> ]]></div>\n',
          options: opts,
        );
        // The HTML block reads the same tags; how it lays out the text
        // around them is the export's.
        expect(blockDoc.toHtml(), contains('<b>x</b> ]]'));
      }

      // With `resolveHtml` off the processing instruction ends at `?>` and
      // the whole raw node draws nothing.
      final MarkdownDocument legacy = engine.parse(
        'a <?x > <b>bold</b> ?> z\n',
      );
      expect(legacy.renderedTextOf(legacy.blocks.single).text, 'a z');
    });

    test('draws the images after an inline bogus comment as a raw image is '
        'drawn under resolveHtml', () {
      // Mutation: keep the entire bogus comment through its CommonMark `?>` or
      // `-->` end instead of ending at the HTML5 `>` -> the `<img>` and
      // `<picture>` inside the tail vanish from both the AST and the export.
      const String img = '<img src="a.png" alt="i">';
      const String dark =
          '<source srcset="d.png" media="(prefers-color-scheme: dark)">';
      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        for (final (String source, String html) in <(String, String)>[
          (
            'a <?x > $img ?> z\n',
            '<p>a  <img src="a.png" alt="i"> ?&gt; z</p>\n',
          ),
          (
            'a <!-- c --!> $img --> z\n',
            '<p>a  <img src="a.png" alt="i"> --&gt; z</p>\n',
          ),
          // HTML5 reads `<img/src=…>` as an `img` with a `src`.
          (
            'a <?x > <img/src="a.png"> ?> z\n',
            '<p>a  <img src="a.png"> ?&gt; z</p>\n',
          ),
        ]) {
          final MarkdownDocument doc = engine.parse(source, options: opts);
          final ParagraphNode para = doc.blocks.single as ParagraphNode;
          expect(para.children.whereType<ImageNode>(), hasLength(1));
          expect(doc.toHtml(), html, reason: source);
        }

        // A `<picture>` in the tail is read as a raw `<picture>` is.
        final MarkdownDocument picture = engine.parse(
          'a <![CDATA[ > <picture>$dark$img</picture> ]]> z\n',
          options: opts,
        );
        final ParagraphNode picPara = picture.blocks.single as ParagraphNode;
        expect(picPara.children.whereType<PictureInlineNode>(), hasLength(1));
        expect(picture.renderedTextOf(picPara).text, 'a i ]]> z');

        // A `<picture>` the tail opens and later text closes reads as the
        // same `<picture>` read where the bogus comment is not.
        final MarkdownDocument open = engine.parse(
          'a <?x ><picture>$dark ?> $img</picture> z\n',
          options: opts,
        );
        final MarkdownDocument bare = engine.parse(
          'a <picture>$dark ?> $img</picture> z\n',
          options: opts,
        );
        expect(
          (open.blocks.single as ParagraphNode).children
              .whereType<PictureInlineNode>(),
          hasLength(1),
        );
        expect(open.toHtml(), bare.toHtml());
      }
    });

    test('ends a comment at --!> under resolveHtml', () {
      // Mutation: end a comment only at `-->` under `resolveHtml` -> the
      // comment in the `div` runs to the end of the block and draws nothing,
      // and the inline comment hides ` d `.
      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument blockDoc = engine.parse(
          '<div><!-- a --!> b</div>\n',
          options: opts,
        );
        expect(blockDoc.toHtml(), '<div> b</div>\n');
        expect(blockDoc.renderedTextOf(blockDoc.blocks.single).text, 'b');

        final MarkdownDocument inlineDoc = engine.parse(
          'a <!-- c --!> d --> e\n',
          options: opts,
        );
        expect(inlineDoc.toHtml(), '<p>a  d --&gt; e</p>\n');

        // `--!-` does not end the comment; the `-->` after it does.
        final MarkdownDocument bangDash = engine.parse(
          '<div><!-- a --!--> b</div>\n',
          options: opts,
        );
        expect(bangDash.toHtml(), '<div> b</div>\n');
      }

      // With `resolveHtml` off a comment ends only at `-->`.
      final HtmlBlockNode legacy =
          engine.parse('<div><!-- a --!> b</div>\n').blocks.single
              as HtmlBlockNode;
      expect(legacy.resolvedBlocks, isEmpty);
    });
  });

  group('HTML5 end tags', () {
    test('reads a quoted > in an end tag as part of the tag under '
        'resolveHtml', () {
      // Mutation: end an end tag at its first `>` under `resolveHtml` ->
      // exports and draws `">c` after the bold text.
      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(
          '<div>\n<b>a</b x=">">c\n</div>\n',
          options: opts,
        );
        expect(doc.toHtml(), '<div>\n<b>a</b>c\n</div>\n');
        expect(doc.renderedTextOf(doc.blocks.single).text, 'ac');
      }
    });
  });

  group('HTML5 trailing slash on non-void elements', () {
    test('ignores /> on non-void elements under resolveHtml and preserves '
        'legacy self-closing behaviour when resolveHtml is off', () {
      // Mutation: treat `/>` as opening an empty element under `html5` ->
      // `<kbd/>` and `<a name="x"/>` close immediately instead of wrapping
      // the content that follows.
      const String source =
          'a <kbd/>y z\n'
          '\n'
          'a <b><kbd/>y</b> z\n'
          '\n'
          'a <a name="x"/>text and [link](https://example.com) end\n';

      for (final MarkdownOptions opts in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = engine.parse(source, options: opts);
        expect(doc.blocks, hasLength(3));
        expect(
          doc.toHtml(),
          '<p>a <kbd>y z</kbd></p>\n'
          '<p>a <b><kbd>y</kbd></b> z</p>\n'
          '<p>a <a name="user-content-x">text and </a>'
          '<a href="https://example.com">link</a> end</p>\n',
        );

        final ParagraphNode p0 = doc.blocks[0] as ParagraphNode;
        expect(p0.children, hasLength(2));
        expect((p0.children[0] as TextNode).text, 'a ');
        final KbdInlineNode kbd0 = p0.children[1] as KbdInlineNode;
        expect(kbd0.children, hasLength(1));
        expect((kbd0.children.single as TextNode).text, 'y z');

        final ParagraphNode p1 = doc.blocks[1] as ParagraphNode;
        expect(p1.children, hasLength(5));
        expect((p1.children[0] as TextNode).text, 'a ');
        expect((p1.children[1] as RawHtmlInlineNode).html, '<b>');
        final KbdInlineNode kbd1 = p1.children[2] as KbdInlineNode;
        expect(kbd1.children, hasLength(1));
        expect((kbd1.children.single as TextNode).text, 'y');
        expect((p1.children[3] as RawHtmlInlineNode).html, '</b>');
        expect((p1.children[4] as TextNode).text, ' z');

        final ParagraphNode p2 = doc.blocks[2] as ParagraphNode;
        expect(p2.children, hasLength(4));
        expect((p2.children[0] as TextNode).text, 'a ');
        final AnchorInlineNode anchor = p2.children[1] as AnchorInlineNode;
        expect(anchor.id, 'x');
        expect(anchor.name, 'x');
        expect(rawAnchorHasExplicitId(anchor), isFalse);
        final List<MarkdownInlineNode> anchorChildren = rawAnchorChildren(
          anchor,
        );
        expect(anchorChildren, hasLength(1));
        expect((anchorChildren.single as TextNode).text, 'text and ');
        final LinkNode mdLink = p2.children[2] as LinkNode;
        expect(mdLink.destination, 'https://example.com');
        expect(mdLink.children, hasLength(1));
        expect((mdLink.children.single as TextNode).text, 'link');
        expect((p2.children[3] as TextNode).text, ' end');

        final MarkdownDocument blockDoc = engine.parse(
          '<div>a <kbd/>y z</div>\n',
          options: opts,
        );
        final AlignedBlockNode blockDiv =
            (blockDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as AlignedBlockNode;
        final ParagraphNode blockPara =
            blockDiv.children.single as ParagraphNode;
        expect(blockPara.children, hasLength(2));
        expect((blockPara.children[0] as TextNode).text, 'a ');
        final KbdInlineNode blockKbd = blockPara.children[1] as KbdInlineNode;
        expect((blockKbd.children.single as TextNode).text, 'y z');

        // Mutation: decide the export scanner's emptiness by
        // `tag.selfClosingSlash || isVoidHtmlElement(name)` -> exports
        // `<kbd>y z</div>` and `<b>y z</div>`, elements with no end tag.
        expect(blockDoc.toHtml(), '<div>a <kbd>y z</kbd></div>\n');
        expect(
          engine.parse('<div>a <b/>y z</div>\n', options: opts).toHtml(),
          // The `<b>` the `</div>` closes is reconstructed for the line feed
          // after the block, which reaches the HTML stage on the file view
          // only.
          opts.githubSurface == MarkdownGithubSurface.fileView
              ? '<div>a <b>y z</b></div><b>\n</b>\n'
              : '<div>a <b>y z</b></div>\n',
        );
      }

      // With `resolveHtml` off (`HtmlTokenProfile.legacy`), `/>` closes a
      // non-void `<kbd/>` in an HTML block into an empty `KbdInlineNode`
      // followed by `y z`, and leaves inline `<kbd/>` as raw HTML followed by
      // `y z`.
      final MarkdownDocument legacyBlockDoc = engine.parse(
        '<div>a <kbd/>y z</div>\n',
      );
      final ParagraphNode legacyBlockPara =
          (legacyBlockDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as ParagraphNode;
      expect(legacyBlockPara.children, hasLength(3));
      expect((legacyBlockPara.children[0] as TextNode).text, 'a ');
      expect((legacyBlockPara.children[1] as KbdInlineNode).children, isEmpty);
      expect((legacyBlockPara.children[2] as TextNode).text, 'y z');

      final MarkdownDocument legacyInlineDoc = engine.parse('a <kbd/>y z\n');
      final ParagraphNode legacyInlinePara =
          legacyInlineDoc.blocks.single as ParagraphNode;
      expect(legacyInlinePara.children, hasLength(3));
      expect((legacyInlinePara.children[0] as TextNode).text, 'a ');
      expect(
        (legacyInlinePara.children[1] as RawHtmlInlineNode).html,
        '<kbd/>',
      );
      expect((legacyInlinePara.children[2] as TextNode).text, 'y z');
    });
  });

  group('figure caption position in the HTML converter', () {
    int nestedIdNumber(MarkdownBlockNode b) =>
        int.parse(b.blockId.substring(b.blockId.lastIndexOf('-b') + 2));

    const List<({String name, String figure, int position, int count})>
    positions = <({String name, String figure, int position, int count})>[
      (
        name: 'first',
        figure: '<figure>\n<figcaption>Cap</figcaption>\n<p>A</p>\n</figure>\n',
        position: 0,
        count: 1,
      ),
      (
        name: 'between blocks',
        figure:
            '<figure>\n<p>A</p>\n<figcaption>Cap</figcaption>\n<p>B</p>\n'
            '</figure>\n',
        position: 1,
        count: 2,
      ),
      (
        name: 'between inline content',
        figure:
            '<figure>\n<img src="a.png" alt="a">\n'
            '<figcaption>Cap</figcaption>\n<img src="b.png" alt="b">\n'
            '</figure>\n',
        position: 1,
        count: 2,
      ),
      (
        name: 'last',
        figure: '<figure>\n<p>A</p>\n<figcaption>Cap</figcaption>\n</figure>\n',
        position: 1,
        count: 1,
      ),
    ];
    const String twoCaptions =
        '<figure>\n<figcaption>One</figcaption>\n<p>A</p>\n'
        '<figcaption>Two</figcaption>\n</figure>\n';

    // The configurations whose HTML converter builds a figure: `.gfm()`
    // resolves a tight `<figure>` HTML block into `resolvedBlocks`, and the
    // engine tag set keeps a `<figure>` inside other HTML.
    final List<
      ({String name, MarkdownOptions options, String wrapStart, String wrapEnd})
    >
    configurations =
        <
          ({
            String name,
            MarkdownOptions options,
            String wrapStart,
            String wrapEnd,
          })
        >[
          (
            name: 'gfm',
            options: const MarkdownOptions.gfm(),
            wrapStart: '',
            wrapEnd: '',
          ),
          (
            name: 'github with the engine tag set',
            options: const MarkdownOptions.github().copyWith(
              htmlTagSet: MarkdownHtmlTagSet.engine,
            ),
            wrapStart: '<div>\n',
            wrapEnd: '</div>\n',
          ),
        ];

    FigureBlockNode convertedFigure(String source, MarkdownOptions options) {
      final MarkdownDocument doc = engine.parse(source, options: options);
      final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
      final MarkdownBlockNode first = html.resolvedBlocks.single;
      return first is AlignedBlockNode
          ? first.children.single as FigureBlockNode
          : first as FigureBlockNode;
    }

    test('captionPosition equals the caption\'s place in source, and the '
        'children keep source order and sequential ids', () {
      // Mutation that must turn this red: `_convertFigure` passes no caption
      // index (every caption reads as last).
      for (final c in configurations) {
        for (final p in positions) {
          final String label = '${c.name}, ${p.name}';
          final FigureBlockNode figure = convertedFigure(
            '${c.wrapStart}${p.figure}${c.wrapEnd}',
            c.options,
          );
          expect(figure.caption, 'Cap', reason: label);
          expect(figure.children, hasLength(p.count), reason: label);
          expect(figure.captionPosition, p.position, reason: label);
          expect(
            figure.captionIndex,
            p.position == p.count ? isNull : p.position,
            reason: label,
          );
          for (int i = 1; i < figure.children.length; i++) {
            expect(
              nestedIdNumber(figure.children[i]),
              greaterThan(nestedIdNumber(figure.children[i - 1])),
              reason: '$label: child ids follow source order',
            );
          }
        }
      }
    });

    test('a caption that holds only an image is a caption: it keeps its '
        'place', () {
      // Mutation that must turn this red: `hasCaption` reads only the
      // plain-text caption (an image-only caption has no text under
      // `.gfm()`, so it reads as last).
      for (final c in configurations) {
        final FigureBlockNode figure = convertedFigure(
          '${c.wrapStart}<figure>\n<figcaption><img src="x.png" alt="">'
          '</figcaption>\n<p>A</p>\n</figure>\n${c.wrapEnd}',
          c.options,
        );
        expect(figure.captionInlines, isNotEmpty, reason: c.name);
        expect(figure.hasCaption, isTrue, reason: c.name);
        expect(figure.captionIndex, 0, reason: c.name);
        expect(figure.captionPosition, 0, reason: c.name);
      }
      final FigureBlockNode gfmFigure = convertedFigure(
        '<figure>\n<figcaption><img src="x.png" alt=""></figcaption>\n'
        '<p>A</p>\n</figure>\n',
        const MarkdownOptions.gfm(),
      );
      expect(
        gfmFigure.caption,
        isNull,
        reason: 'gfm: the case reaches the inline operand alone',
      );
    });

    test('two <figcaption>s: the first is the caption and the second\'s text '
        'stays at its place', () {
      for (final c in configurations) {
        final FigureBlockNode figure = convertedFigure(
          '${c.wrapStart}$twoCaptions${c.wrapEnd}',
          c.options,
        );
        expect(figure.caption, 'One', reason: c.name);
        expect(figure.captionPosition, 0, reason: c.name);
        expect(
          figure.children.map((MarkdownBlockNode b) => b.toPlainText()),
          <String>['A', 'Two'],
          reason: c.name,
        );
      }
    });

    test('the parts keep source order in plain text, rendered text, '
        'blockPathAt, rendered match offsets and remoteImageAddresses', () {
      // Mutations that must turn this red:
      // - the rendered-text walk visits the children before the caption, or
      //   writes its separator only before a caption (a leading caption
      //   runs into the child after it);
      // - `FigureBlockNode.toPlainText` writes the caption last;
      // - `collectRemoteImagesInto` walks the children before the caption.
      const String imgA = '<img src="https://x.test/a.png" alt="a">';
      const String imgB = '<img src="https://x.test/b.png" alt="b">';
      const String imgC = '<img src="https://x.test/c.png" alt="c">';
      const List<
        ({String name, String figure, String text, List<String> images})
      >
      orders =
          <({String name, String figure, String text, List<String> images})>[
            (
              name: 'caption first',
              figure:
                  '<figure>\n<figcaption>Cap $imgC</figcaption>\n$imgA\n'
                  '<p>Body</p>\n</figure>\n',
              text: 'Cap c\na\n\nBody',
              images: <String>['https://x.test/c.png', 'https://x.test/a.png'],
            ),
            (
              name: 'caption between',
              figure:
                  '<figure>\n$imgA\n<figcaption>Cap $imgC</figcaption>\n'
                  '$imgB\n</figure>\n',
              text: 'a\nCap c\nb',
              images: <String>[
                'https://x.test/a.png',
                'https://x.test/c.png',
                'https://x.test/b.png',
              ],
            ),
          ];
      for (final c in configurations) {
        for (final o in orders) {
          final String label = '${c.name}, ${o.name}';
          final String source = '${c.wrapStart}${o.figure}${c.wrapEnd}';
          final MarkdownDocument doc = engine.parse(source, options: c.options);
          final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
          final MarkdownBlockNode firstResolved = html.resolvedBlocks.single;
          final FigureBlockNode figure = firstResolved is AlignedBlockNode
              ? firstResolved.children.single as FigureBlockNode
              : firstResolved as FigureBlockNode;
          expect(figure.toPlainText(), o.text, reason: label);
          final MarkdownRenderedText rendered = doc.renderedTextOf(html);
          expect(rendered.text, o.text, reason: label);
          expect(
            doc.toPlainText(style: MarkdownTextStyle.rendered),
            o.text,
            reason: label,
          );
          final int capAt = rendered.text.indexOf('Cap');
          expect(rendered.blockPathAt(capAt), <MarkdownBlockNode>[
            html,
            if (firstResolved is AlignedBlockNode) firstResolved,
            figure,
          ], reason: '$label: the caption belongs to the figure itself');
          final MarkdownInlineNode? capInline = rendered.inlineAt(capAt);
          expect(capInline, isA<TextNode>(), reason: label);
          expect(
            (capInline! as TextNode).text,
            (figure.captionInlines.first as TextNode).text,
            reason: '$label: a match in the caption is the caption\'s text',
          );
          // The first child's image alt, `a`, starts the text or a line.
          final int aAt = rendered.text.startsWith('a\n')
              ? 0
              : rendered.text.indexOf('\na\n') + 1;
          expect(
            rendered.blockPathAt(aAt).last,
            figure.children.first,
            reason: label,
          );
          final MarkdownInlineNode? imageInline = rendered.inlineAt(aAt);
          expect(imageInline, isA<ImageNode>(), reason: label);
          final ImageNode firstImage = (figure.children.first as ParagraphNode)
              .children
              .whereType<ImageNode>()
              .first;
          expect(
            (imageInline! as ImageNode).destination,
            firstImage.destination,
            reason: '$label: a match in the first child is its image',
          );
          expect(
            capAt < aAt,
            o.name == 'caption first',
            reason: '$label: rendered offsets keep source order',
          );
          // Under `.gfm()` raw HTML images are not remote image addresses;
          // under the engine tag set the resolved figure's images are.
          expect(
            doc.remoteImageAddresses,
            c.options.resolveHtml ? o.images : isEmpty,
            reason: label,
          );
          // The export writes the HTML block's source, in source order.
          expect(
            doc.toHtml().indexOf('<figcaption>'),
            o.name == 'caption first'
                ? lessThan(doc.toHtml().indexOf('https://x.test/a.png'))
                : greaterThan(doc.toHtml().indexOf('https://x.test/a.png')),
            reason: label,
          );
        }
      }
    });

    test('the export writes a caption that holds only an image, in source '
        'order', () {
      // Mutation that must turn this red: the export gates the caption on
      // `caption != null` (the converter leaves `caption` null when the
      // caption has no text, so the image is dropped).
      final MarkdownOptions options = const MarkdownOptions.github().copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      final MarkdownDocument doc = engine.parse(
        '<div>\n<figure>\n<figcaption><img src="https://x.test/c.png" '
        'alt=""></figcaption>\n<p>A</p>\n</figure>\n</div>\n',
        options: options,
      );
      final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
      final AlignedBlockNode outerDiv =
          html.resolvedBlocks.single as AlignedBlockNode;
      final FigureBlockNode figure =
          outerDiv.children.single as FigureBlockNode;
      expect(figure.caption, isNull);
      expect(figure.hasCaption, isTrue);
      expect(
        HtmlRenderer(options: options).render(<MarkdownBlockNode>[figure]),
        '<figure>\n<figcaption><img src="https://x.test/c.png" alt="" />'
        '</figcaption>\n<p>A</p>\n</figure>\n',
      );
    });

    test('an element\'s anchor goes on the first part in source order', () {
      // Mutation that must turn this red: prepend the anchor to
      // `children.first` whatever the caption's position.
      final MarkdownOptions options = const MarkdownOptions.github().copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      FigureBlockNode anchored(String figure) {
        final MarkdownDocument doc = engine.parse(
          '<div>\n$figure</div>\n',
          options: options,
        );
        final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
        final AlignedBlockNode outerDiv =
            html.resolvedBlocks.single as AlignedBlockNode;
        return outerDiv.children.single as FigureBlockNode;
      }

      bool startsWithAnchor(List<MarkdownInlineNode> inlines) =>
          inlines.isNotEmpty &&
          inlines.first is AnchorInlineNode &&
          (inlines.first as AnchorInlineNode).id == 'f';

      final FigureBlockNode leading = anchored(
        '<figure id="f">\n<figcaption>Cap</figcaption>\n<p>A</p>\n</figure>\n',
      );
      expect(leading.captionPosition, 0);
      expect(startsWithAnchor(leading.captionInlines), isTrue);
      expect(
        startsWithAnchor((leading.children.first as ParagraphNode).children),
        isFalse,
      );

      final FigureBlockNode trailing = anchored(
        '<figure id="f">\n<p>A</p>\n<figcaption>Cap</figcaption>\n</figure>\n',
      );
      expect(trailing.captionPosition, 1);
      expect(startsWithAnchor(trailing.captionInlines), isFalse);
      expect(
        startsWithAnchor((trailing.children.first as ParagraphNode).children),
        isTrue,
      );
    });
  });

  group('the view reads sanitized trees', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions github = MarkdownOptions.github();
    const MarkdownOptions comment = MarkdownOptions.githubComment();

    String drawn(String source, MarkdownOptions options) => engine
        .parse(source, options: options)
        .toPlainText(style: MarkdownTextStyle.rendered);

    // The `video-block` capture: the file view removes `<video>` with its
    // fallback text, the comment view keeps it and draws its text as
    // ordinary content. Mutations: unwrap `video` under the file view (the
    // text is drawn); remove it under the comment view (the text is gone).
    const String video =
        '<div><video src="https://example.com/demo.mp4" controls '
        'poster="https://example.com/p.png">Video fallback text</video>'
        '</div>\n';

    test('github: a <video> in a block is removed with its text', () {
      expect(resolvedShapeOf(video, github), <String>['Div[]']);
      expect(drawn(video, github), isNot(contains('Video fallback text')));
    });

    test('githubComment: a <video> in a block draws its text', () {
      expect(resolvedShapeOf(video, comment), <String>[
        'Div[P(Video fallback text)]',
      ]);
      expect(drawn(video, comment), contains('Video fallback text'));
    });

    // GitHub's sanitizer drops `class` before the code block's language is
    // read; with resolveHtml off there is no sanitizer and the class names
    // the language. Mutation: read `class` from the tree before sanitizing
    // (`.github()` reads `js`).
    test('a code block language comes from the sanitized tree', () {
      const String source = '<pre><code class="language-js">x</code></pre>\n';
      expect(resolvedShapeOf(source, github), <String>['Code(x|)']);
      expect(resolvedShapeOf(source, const MarkdownOptions()), <String>[
        'Code(x|js)',
      ]);
    });

    // With the GFM tag filter off, a `<script>` reaches the tree and is
    // removed with its content; a `<select>` is a tag GitHub drops and
    // keeps the text of. Mutation: drop the dangerous elements in the
    // html5 tokenizer and skip the sanitizer (`select`'s text is lost).
    test('dangerous elements are removed by the sanitizer, not the '
        'tokenizer', () {
      final MarkdownOptions unfiltered = github.copyWith(gfmTagFilter: false);
      expect(
        resolvedShapeOf(
          '<div><script>alert(1)</script>after</div>\n',
          unfiltered,
        ),
        <String>['Div[P(after)]'],
      );
      expect(
        resolvedShapeOf(
          '<div><select><option>a</option></select>after</div>\n',
          unfiltered,
        ),
        <String>['Div[P(aafter)]'],
      );
    });

    test('crossed formatting tags in paragraphs and headings reconstruct '
        'active formatting and keep heading slug ids', () {
      // Mutation: omit HTML5 active-formatting reconstruction on open-block
      // paragraphs/headings -> `<i>` is not reopened around ` italic`.
      for (final MarkdownOptions opts in <MarkdownOptions>[github, comment]) {
        final MarkdownDocument pDoc = engine.parse(
          '<b>bold <i>both</b> italic</i>\n',
          options: opts,
        );
        expect(pDoc.toHtml(), '<p><b>bold <i>both</i></b><i> italic</i></p>\n');

        final MarkdownDocument hDoc = engine.parse(
          '# <b>bold <i>both</b> italic</i>\n',
          options: opts,
        );
        final String headingOpen = opts.headingSlugs
            ? '<h1 id="user-content-bold-both-italic">'
            : '<h1>';
        expect(
          hDoc.toHtml(),
          '$headingOpen'
          '<b>bold <i>both</i></b><i> italic</i></h1>\n',
        );
      }
    });

    test('inline raw HTML href and src attributes in paragraphs and headings '
        'preserve unencoded URLs and omit synthesized alt attributes', () {
      // Mutation: render open-block raw HTML images/links through the
      // Markdown AST renderer -> percent-encodes `/a b/café` and adds
      // `alt=""` / ` />`.
      for (final MarkdownOptions opts in <MarkdownOptions>[github, comment]) {
        final MarkdownDocument doc = engine.parse(
          'Visit <a href="/a b/café">place</a> and '
          '<img src="/a b/café.png">\n\n'
          '## <a href="/a b/café">Head</a>\n',
          options: opts,
        );
        final String headingOpen = opts.headingSlugs
            ? '<h2 id="user-content-head">'
            : '<h2>';
        expect(
          doc.toHtml(),
          '<p>Visit <a href="/a b/café">place</a> and '
          '<img src="/a b/café.png"></p>\n'
          '$headingOpen<a href="/a b/café">Head</a></h2>\n',
        );
      }
    });

    test('engine tag set phrasing ids in open blocks split into empty anchor '
        'or span targets without duplicating id', () {
      // Mutation: write `id` directly on `<small>`/`<abbr>` in open-block
      // serialization, or emit `<a>` inside a link.
      final MarkdownOptions engineSet = github.copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      expect(
        engine.parse('<small id="m">M</small>\n', options: engineSet).toHtml(),
        '<p><a id="user-content-m"></a><small>M</small></p>\n',
      );
      expect(
        engine
            .parse(
              '[see <small id="x">here</small> and '
              '<abbr id="y" title="t">Y</abbr>](https://example.com)\n',
              options: engineSet,
            )
            .toHtml(),
        '<p><a href="https://example.com">see '
        '<span id="user-content-x"></span><small>here</small> and '
        '<span id="user-content-y"></span><abbr title="t">Y</abbr></a></p>\n',
      );
      expect(
        engine
            .parse(
              '<a href="https://example.com">a <small id="x">b</small></a>\n',
              options: engineSet,
            )
            .toHtml(),
        '<p><a href="https://example.com">a '
        '<span id="user-content-x"></span><small>b</small></a></p>\n',
      );
      expect(
        engine
            .parse(
              '## [h <small id="h">s</small>](https://example.com)\n',
              options: engineSet,
            )
            .toHtml(),
        '<h2 id="user-content-h-s"><a href="https://example.com">h '
        '<span id="user-content-h"></span><small>s</small></a></h2>\n',
      );
    });

    test('paragraph <img> without src emits no ImageNode while blocked src '
        'keeps a blocked ImageNode', () {
      // Mutation: map every open-block `<img>` through `_parseImageElement`
      // without tracking whether `src` was present in source.
      final MarkdownDocument noSrcDoc = engine.parse(
        'Inline <img alt="a>b" SRCSET=x>\n',
        options: github,
      );
      final ParagraphNode noSrc = noSrcDoc.blocks.single as ParagraphNode;
      expect(noSrc.children.whereType<ImageNode>(), isEmpty);

      final MarkdownDocument blockedDoc = engine.parse(
        'Inline <img src="javascript:alert(1)" alt="bad">\n',
        options: github,
      );
      final ParagraphNode blocked = blockedDoc.blocks.single as ParagraphNode;
      final ImageNode img = blocked.children.whereType<ImageNode>().single;
      expect(isBlockedImageNode(img), isTrue);
      expect(img.alt, 'bad');
    });
  });
}
