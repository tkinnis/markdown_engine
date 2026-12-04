import 'dart:io';
import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/entities.dart' show decodeHtmlEntities;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        ResolvedHtmlFragment,
        debugHtmlFragmentParseCount,
        debugResetHtmlFragmentParseCount;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:test/test.dart';

String _resolveRepoRoot() {
  if (File('corpus/github/manifest.json').existsSync()) {
    return Directory.current.path;
  }
  final Directory upTwo = Directory.current.parent.parent;
  if (File('${upTwo.path}/corpus/github/manifest.json').existsSync()) {
    return upTwo.path;
  }
  throw StateError(
    'Unable to locate repository root from ${Directory.current.path}.',
  );
}

String _readGithubFixture(String fileName) {
  final String root = _resolveRepoRoot();
  return File('$root/corpus/github/inputs/$fileName').readAsStringSync();
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();

  setUp(debugResetHtmlFragmentParseCount);

  group('Core HTML block model', () {
    test('resolves HtmlBlockNode.resolvedBlocks lazily once per node and carries '
        'cache across shiftSpan and reconcileBlockIds', () {
      // Mutations that must fail this test:
      // (a) Calling parseHtmlBlockFragment on every resolvedBlocks read without caching.
      // (b) Failing to cache empty ResolvedHtmlFragment.empty results.
      // (c) Breaking contentIdentity carry-over in HtmlBlockNode.shiftSpan.
      // (d) Keeping stale prev.contentIdentity or passing contentIdentity: null
      //     on !sameConfig in rebindMatchedBlock.
      // (e) Keeping contentIdentity: prev.contentIdentity on container branches
      //     in rebindMatchedBlock when a nested HtmlBlockNode changes
      //     contentIdentity under !sameConfig.
      const String src =
          'Intro\n\n<table><tr><td>Cell</td></tr></table>\n\n<!-- comment -->\n';

      debugResetHtmlFragmentParseCount();
      final MarkdownDocument doc = engine.parse(src);
      expect(debugHtmlFragmentParseCount, 0);

      final HtmlBlockNode tableHtmlBlock = doc.blocks[1] as HtmlBlockNode;
      final HtmlBlockNode commentHtmlBlock = doc.blocks[2] as HtmlBlockNode;

      final List<MarkdownBlockNode> resolved1 = tableHtmlBlock.resolvedBlocks;
      expect(debugHtmlFragmentParseCount, 1);
      expect(resolved1, hasLength(1));
      expect(resolved1.single, isA<TableNode>());
      expect(() => resolved1.add(resolved1.single), throwsUnsupportedError);

      final List<MarkdownBlockNode> resolved2 = tableHtmlBlock.resolvedBlocks;
      expect(debugHtmlFragmentParseCount, 1);
      expect(identical(resolved2, resolved1), isTrue);

      final List<MarkdownBlockNode> commentResolved1 =
          commentHtmlBlock.resolvedBlocks;
      expect(debugHtmlFragmentParseCount, 2);
      expect(commentResolved1, isEmpty);
      expect(identical(commentResolved1, emptyFrozenBlockList), isTrue);

      final List<MarkdownBlockNode> commentResolved2 =
          commentHtmlBlock.resolvedBlocks;
      expect(debugHtmlFragmentParseCount, 2);
      expect(identical(commentResolved2, emptyFrozenBlockList), isTrue);

      // Incremental edit at offset 0 shifts both HtmlBlockNodes via shiftSpan
      // without triggering any new HTML fragment parses.
      final IncrementalParseResult incRes = incremental.parseIncremental(
        'Edited $src',
        previousDocument: doc,
      );
      expect(fellBackToFullParse(incRes), isFalse);
      final HtmlBlockNode shiftedTable =
          incRes.document.blocks[1] as HtmlBlockNode;
      final HtmlBlockNode shiftedComment =
          incRes.document.blocks[2] as HtmlBlockNode;
      expect(
        identical(shiftedTable.contentIdentity, tableHtmlBlock.contentIdentity),
        isTrue,
      );
      expect(
        shiftedTable.span.startOffset,
        greaterThan(tableHtmlBlock.span.startOffset),
      );
      expect(identical(shiftedTable.resolvedBlocks, resolved1), isTrue);
      expect(
        identical(shiftedComment.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );
      expect(debugHtmlFragmentParseCount, 2);

      // Middle-window reconcileBlockIds edit shifting both block count and
      // byte offset so rebindMatchedBlock executes HtmlBlockNode._frozen
      // under both sameConfig and !sameConfig.
      const String recBefore =
          '# H1\n\nOld\n\n<table><tr><td>Cell</td></tr></table>\n\nTail 1\n';
      const String recAfter =
          '# H2\n\nAdded\n\nNewer\n\n<table><tr><td>Cell</td></tr></table>\n\nTail 2\n';

      final MarkdownDocument prevDoc = engine.parse(recBefore);
      final HtmlBlockNode prevTable = prevDoc.blocks[2] as HtmlBlockNode;
      expect(prevTable.blockId, 'b-3');
      expect(prevTable.span.startOffset, 11);

      debugResetHtmlFragmentParseCount();
      final List<MarkdownBlockNode> prevResolved = prevTable.resolvedBlocks;
      expect(debugHtmlFragmentParseCount, 1);

      // Same-config reconcile reuses cached fragment with 0 added parses.
      final MarkdownDocument nextSameDoc = engine.parse(recAfter);
      final HtmlBlockNode rawNextSame = nextSameDoc.blocks[3] as HtmlBlockNode;
      expect(rawNextSame.blockId, 'b-4');
      expect(rawNextSame.span.startOffset, 20);
      final MarkdownDocument reconciledSame = reconcileBlockIds(
        prevDoc,
        nextSameDoc,
      );
      final HtmlBlockNode matchedSame =
          reconciledSame.blocks[3] as HtmlBlockNode;
      expect(identical(matchedSame, prevTable), isFalse);
      expect(identical(matchedSame, rawNextSame), isFalse);
      expect(matchedSame.blockId, prevTable.blockId);
      expect(matchedSame.span, rawNextSame.span);
      expect(
        identical(matchedSame.contentIdentity, prevTable.contentIdentity),
        isTrue,
      );
      expect(identical(matchedSame.resolvedBlocks, prevResolved), isTrue);
      expect(debugHtmlFragmentParseCount, 1);
      for (final MarkdownBlockNode b in reconciledSame.blocks) {
        expect(hasCachedBlockContentHash(b), isTrue);
      }

      // Changed-config reconcile preserves next.contentIdentity (and its
      // cached contentHash) while recomputing resolvedBlocks under new budgets.
      const MarkdownOptions zeroRowsOpts = MarkdownOptions(
        budgets: MarkdownBudgets(maxHtmlTableRows: 0),
      );
      final MarkdownDocument nextCappedDoc = engine.parse(
        recAfter,
        options: zeroRowsOpts,
      );
      final HtmlBlockNode rawNextCapped =
          nextCappedDoc.blocks[3] as HtmlBlockNode;
      expect(rawNextCapped.blockId, 'b-4');
      expect(rawNextCapped.span.startOffset, 20);
      final MarkdownDocument reconciledCapped = reconcileBlockIds(
        prevDoc,
        nextCappedDoc,
      );
      final HtmlBlockNode matchedCapped =
          reconciledCapped.blocks[3] as HtmlBlockNode;
      expect(identical(matchedCapped, prevTable), isFalse);
      expect(identical(matchedCapped, rawNextCapped), isFalse);
      expect(matchedCapped.blockId, prevTable.blockId);
      expect(matchedCapped.span, rawNextCapped.span);
      expect(
        identical(matchedCapped.contentIdentity, prevTable.contentIdentity),
        isFalse,
      );
      expect(
        identical(matchedCapped.contentIdentity, rawNextCapped.contentIdentity),
        isTrue,
      );
      for (final MarkdownBlockNode b in reconciledCapped.blocks) {
        expect(hasCachedBlockContentHash(b), isTrue);
      }
      final List<MarkdownBlockNode> cappedResolved =
          matchedCapped.resolvedBlocks;
      expect(cappedResolved, isEmpty);
      expect(identical(cappedResolved, emptyFrozenBlockList), isTrue);
      expect(debugHtmlFragmentParseCount, 2);

      // Changing blockId via rebindBlockIdsWithAllocator updates child IDs.
      final HtmlBlockNode reallocated =
          rebindBlockIdsWithAllocator(matchedSame, (String _) => 'inc9-0')
              as HtmlBlockNode;
      expect(reallocated.blockId, 'inc9-0');
      expect(reallocated.resolvedBlocks.single.blockId, 'inc9-0-h0');

      // Nested containers keep prev.contentIdentity when unchanged or
      // span-shifted under matching options, and switch to next.contentIdentity
      // when a nested HtmlBlockNode changes resolution config through
      // reconcileBlockIds or parseIncremental(..., options: ...).
      const String quoteSrc = '> <table><tr><td>Cell</td></tr></table>\n';
      final MarkdownDocument prevQuoteDoc = engine.parse(quoteSrc);
      final BlockQuoteNode prevQuote =
          prevQuoteDoc.blocks.single as BlockQuoteNode;
      final HtmlBlockNode prevQuoteHtml =
          prevQuote.children.single as HtmlBlockNode;
      debugResetHtmlFragmentParseCount();
      final List<MarkdownBlockNode> prevQuoteResolved =
          prevQuoteHtml.resolvedBlocks;
      expect(prevQuoteResolved.single, isA<TableNode>());
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument quoteSameRec = reconcileBlockIds(
        prevQuoteDoc,
        engine.parse(quoteSrc),
      );
      final BlockQuoteNode sameQuote =
          quoteSameRec.blocks.single as BlockQuoteNode;
      expect(identical(sameQuote, prevQuote), isTrue);
      expect(
        identical(sameQuote.contentIdentity, prevQuote.contentIdentity),
        isTrue,
      );
      final MarkdownDocument quoteShiftedRec = reconcileBlockIds(
        prevQuoteDoc,
        engine.parse('Lead\n\n$quoteSrc'),
      );
      final BlockQuoteNode shiftedQuote =
          quoteShiftedRec.blocks[1] as BlockQuoteNode;
      final HtmlBlockNode shiftedQuoteHtml =
          shiftedQuote.children.single as HtmlBlockNode;
      expect(identical(shiftedQuote, prevQuote), isFalse);
      expect(shiftedQuote.blockId, prevQuote.blockId);
      expect(
        identical(shiftedQuote.contentIdentity, prevQuote.contentIdentity),
        isTrue,
      );
      expect(
        identical(
          shiftedQuoteHtml.contentIdentity,
          prevQuoteHtml.contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(shiftedQuoteHtml.resolvedBlocks, prevQuoteResolved),
        isTrue,
      );
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument nextQuoteCapped = engine.parse(
        quoteSrc,
        options: zeroRowsOpts,
      );
      final BlockQuoteNode rawNextQuoteCapped =
          nextQuoteCapped.blocks.single as BlockQuoteNode;
      final MarkdownDocument recQuoteCapped = reconcileBlockIds(
        prevQuoteDoc,
        nextQuoteCapped,
      );
      final BlockQuoteNode matchedQuoteCapped =
          recQuoteCapped.blocks.single as BlockQuoteNode;
      final HtmlBlockNode matchedQuoteHtml =
          matchedQuoteCapped.children.single as HtmlBlockNode;
      expect(matchedQuoteCapped.blockId, prevQuote.blockId);
      expect(
        identical(
          matchedQuoteCapped.contentIdentity,
          prevQuote.contentIdentity,
        ),
        isFalse,
      );
      expect(
        identical(
          matchedQuoteCapped.contentIdentity,
          rawNextQuoteCapped.contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(
          matchedQuoteHtml.contentIdentity,
          prevQuoteHtml.contentIdentity,
        ),
        isFalse,
      );
      expect(matchedQuoteHtml.resolvedBlocks, isEmpty);
      expect(
        identical(matchedQuoteHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );

      final IncrementalParseResult incQuoteCapped = incremental
          .parseIncremental(
            quoteSrc,
            previousDocument: prevQuoteDoc,
            options: zeroRowsOpts,
          );
      expect(fellBackToFullParse(incQuoteCapped), isTrue);
      final BlockQuoteNode incQuote =
          incQuoteCapped.document.blocks.single as BlockQuoteNode;
      final HtmlBlockNode incQuoteHtml =
          incQuote.children.single as HtmlBlockNode;
      expect(incQuote.blockId, prevQuote.blockId);
      expect(
        identical(incQuote.contentIdentity, prevQuote.contentIdentity),
        isFalse,
      );
      expect(
        identical(incQuoteHtml.contentIdentity, prevQuoteHtml.contentIdentity),
        isFalse,
      );
      expect(incQuoteHtml.resolvedBlocks, isEmpty);
      expect(
        identical(incQuoteHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );

      // ListNode / ListItemNode wrapping an HTML table.
      const String listSrc = '- <table><tr><td>Cell</td></tr></table>\n';
      final MarkdownDocument prevListDoc = engine.parse(listSrc);
      final ListNode prevList = prevListDoc.blocks.single as ListNode;
      final ListItemNode prevItem = prevList.items.single;
      final HtmlBlockNode prevItemHtml =
          prevItem.children.single as HtmlBlockNode;
      debugResetHtmlFragmentParseCount();
      final List<MarkdownBlockNode> prevItemResolved =
          prevItemHtml.resolvedBlocks;
      expect(prevItemResolved.single, isA<TableNode>());
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument listSameRec = reconcileBlockIds(
        prevListDoc,
        engine.parse(listSrc),
      );
      expect(identical(listSameRec.blocks.single, prevList), isTrue);
      final MarkdownDocument listShiftedRec = reconcileBlockIds(
        prevListDoc,
        engine.parse('Lead\n\n$listSrc'),
      );
      final ListNode shiftedList = listShiftedRec.blocks[1] as ListNode;
      final ListItemNode shiftedItem = shiftedList.items.single;
      final HtmlBlockNode shiftedItemHtml =
          shiftedItem.children.single as HtmlBlockNode;
      expect(
        identical(shiftedList.contentIdentity, prevList.contentIdentity),
        isTrue,
      );
      expect(
        identical(shiftedItem.contentIdentity, prevItem.contentIdentity),
        isTrue,
      );
      expect(
        identical(shiftedItemHtml.resolvedBlocks, prevItemResolved),
        isTrue,
      );
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument nextListCapped = engine.parse(
        listSrc,
        options: zeroRowsOpts,
      );
      final ListNode rawNextListCapped =
          nextListCapped.blocks.single as ListNode;
      final ListItemNode rawNextItemCapped = rawNextListCapped.items.single;
      final MarkdownDocument recListCapped = reconcileBlockIds(
        prevListDoc,
        nextListCapped,
      );
      final ListNode matchedListCapped =
          recListCapped.blocks.single as ListNode;
      final ListItemNode matchedItemCapped = matchedListCapped.items.single;
      final HtmlBlockNode matchedItemHtml =
          matchedItemCapped.children.single as HtmlBlockNode;
      expect(matchedListCapped.blockId, prevList.blockId);
      expect(matchedItemCapped.blockId, prevItem.blockId);
      expect(
        identical(matchedListCapped.contentIdentity, prevList.contentIdentity),
        isFalse,
      );
      expect(
        identical(
          matchedListCapped.contentIdentity,
          rawNextListCapped.contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(matchedItemCapped.contentIdentity, prevItem.contentIdentity),
        isFalse,
      );
      expect(
        identical(
          matchedItemCapped.contentIdentity,
          rawNextItemCapped.contentIdentity,
        ),
        isTrue,
      );
      expect(matchedItemHtml.resolvedBlocks, isEmpty);
      expect(
        identical(matchedItemHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );

      final IncrementalParseResult incListCapped = incremental.parseIncremental(
        listSrc,
        previousDocument: prevListDoc,
        options: zeroRowsOpts,
      );
      expect(fellBackToFullParse(incListCapped), isTrue);
      final ListNode incList = incListCapped.document.blocks.single as ListNode;
      final ListItemNode incItem = incList.items.single;
      final HtmlBlockNode incItemHtml =
          incItem.children.single as HtmlBlockNode;
      expect(incList.blockId, prevList.blockId);
      expect(incItem.blockId, prevItem.blockId);
      expect(
        identical(incList.contentIdentity, prevList.contentIdentity),
        isFalse,
      );
      expect(
        identical(incItem.contentIdentity, prevItem.contentIdentity),
        isFalse,
      );
      expect(incItemHtml.resolvedBlocks, isEmpty);
      expect(
        identical(incItemHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );

      // FootnoteSectionNode / FootnoteDefinitionNode wrapping an HTML table.
      const String fnSrc =
          'Ref[^1]\n\n[^1]: <table><tr><td>Cell</td></tr></table>\n';
      final MarkdownDocument prevFnDoc = engine.parse(fnSrc);
      final FootnoteSectionNode prevFnSection =
          prevFnDoc.blocks[1] as FootnoteSectionNode;
      final FootnoteDefinitionNode prevFnDef = prevFnSection.definitions.single;
      final HtmlBlockNode prevFnHtml =
          prevFnDef.children.single as HtmlBlockNode;
      debugResetHtmlFragmentParseCount();
      final List<MarkdownBlockNode> prevFnResolved = prevFnHtml.resolvedBlocks;
      expect(prevFnResolved.single, isA<TableNode>());
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument fnSameRec = reconcileBlockIds(
        prevFnDoc,
        engine.parse(fnSrc),
      );
      expect(identical(fnSameRec.blocks[1], prevFnSection), isTrue);
      final MarkdownDocument fnShiftedRec = reconcileBlockIds(
        prevFnDoc,
        engine.parse('Lead\n\n$fnSrc'),
      );
      final FootnoteSectionNode shiftedFnSection =
          fnShiftedRec.blocks[2] as FootnoteSectionNode;
      final FootnoteDefinitionNode shiftedFnDef =
          shiftedFnSection.definitions.single;
      final HtmlBlockNode shiftedFnHtml =
          shiftedFnDef.children.single as HtmlBlockNode;
      expect(
        identical(
          shiftedFnSection.contentIdentity,
          prevFnSection.contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(shiftedFnDef.contentIdentity, prevFnDef.contentIdentity),
        isTrue,
      );
      expect(identical(shiftedFnHtml.resolvedBlocks, prevFnResolved), isTrue);
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument nextFnCapped = engine.parse(
        fnSrc,
        options: zeroRowsOpts,
      );
      final FootnoteSectionNode rawNextFnSection =
          nextFnCapped.blocks[1] as FootnoteSectionNode;
      final FootnoteDefinitionNode rawNextFnDef =
          rawNextFnSection.definitions.single;
      final MarkdownDocument recFnCapped = reconcileBlockIds(
        prevFnDoc,
        nextFnCapped,
      );
      final FootnoteSectionNode matchedFnSection =
          recFnCapped.blocks[1] as FootnoteSectionNode;
      final FootnoteDefinitionNode matchedFnDef =
          matchedFnSection.definitions.single;
      final HtmlBlockNode matchedFnHtml =
          matchedFnDef.children.single as HtmlBlockNode;
      expect(matchedFnSection.blockId, prevFnSection.blockId);
      expect(matchedFnDef.blockId, prevFnDef.blockId);
      expect(
        identical(
          matchedFnSection.contentIdentity,
          prevFnSection.contentIdentity,
        ),
        isFalse,
      );
      expect(
        identical(
          matchedFnSection.contentIdentity,
          rawNextFnSection.contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(matchedFnDef.contentIdentity, prevFnDef.contentIdentity),
        isFalse,
      );
      expect(
        identical(matchedFnDef.contentIdentity, rawNextFnDef.contentIdentity),
        isTrue,
      );
      expect(identical(recFnCapped.footnotes.single, matchedFnDef), isTrue);
      expect(matchedFnHtml.resolvedBlocks, isEmpty);
      expect(
        identical(matchedFnHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );

      final IncrementalParseResult incFnCapped = incremental.parseIncremental(
        fnSrc,
        previousDocument: prevFnDoc,
        options: zeroRowsOpts,
      );
      expect(fellBackToFullParse(incFnCapped), isTrue);
      final FootnoteSectionNode incFnSection =
          incFnCapped.document.blocks[1] as FootnoteSectionNode;
      final FootnoteDefinitionNode incFnDef = incFnSection.definitions.single;
      final HtmlBlockNode incFnHtml = incFnDef.children.single as HtmlBlockNode;
      expect(incFnSection.blockId, prevFnSection.blockId);
      expect(incFnDef.blockId, prevFnDef.blockId);
      expect(
        identical(incFnSection.contentIdentity, prevFnSection.contentIdentity),
        isFalse,
      );
      expect(
        identical(incFnDef.contentIdentity, prevFnDef.contentIdentity),
        isFalse,
      );
      expect(
        identical(incFnCapped.document.footnotes.single, incFnDef),
        isTrue,
      );
      expect(incFnHtml.resolvedBlocks, isEmpty);
      expect(identical(incFnHtml.resolvedBlocks, emptyFrozenBlockList), isTrue);

      // DefinitionListNode wrapping an HTML table.
      const String dlSrc =
          'Term\n: Def\n\n    <table><tr><td>Cell</td></tr></table>\n';
      final MarkdownDocument prevDlDoc = engine.parse(dlSrc);
      final DefinitionListNode prevDl =
          prevDlDoc.blocks.single as DefinitionListNode;
      final HtmlBlockNode prevDlHtml =
          prevDl.groups.single.definitions.single[1] as HtmlBlockNode;
      debugResetHtmlFragmentParseCount();
      final List<MarkdownBlockNode> prevDlResolved = prevDlHtml.resolvedBlocks;
      expect(prevDlResolved.single, isA<TableNode>());
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument dlSameRec = reconcileBlockIds(
        prevDlDoc,
        engine.parse(dlSrc),
      );
      expect(identical(dlSameRec.blocks.single, prevDl), isTrue);
      final MarkdownDocument dlShiftedRec = reconcileBlockIds(
        prevDlDoc,
        engine.parse('Lead\n\n$dlSrc'),
      );
      final DefinitionListNode shiftedDl =
          dlShiftedRec.blocks[1] as DefinitionListNode;
      final HtmlBlockNode shiftedDlHtml =
          shiftedDl.groups.single.definitions.single[1] as HtmlBlockNode;
      expect(
        identical(shiftedDl.contentIdentity, prevDl.contentIdentity),
        isTrue,
      );
      expect(identical(shiftedDlHtml.resolvedBlocks, prevDlResolved), isTrue);
      expect(debugHtmlFragmentParseCount, 1);

      final MarkdownDocument nextDlCapped = engine.parse(
        dlSrc,
        options: zeroRowsOpts,
      );
      final DefinitionListNode rawNextDlCapped =
          nextDlCapped.blocks.single as DefinitionListNode;
      final MarkdownDocument recDlCapped = reconcileBlockIds(
        prevDlDoc,
        nextDlCapped,
      );
      final DefinitionListNode matchedDlCapped =
          recDlCapped.blocks.single as DefinitionListNode;
      final HtmlBlockNode matchedDlHtml =
          matchedDlCapped.groups.single.definitions.single[1] as HtmlBlockNode;
      expect(matchedDlCapped.blockId, prevDl.blockId);
      expect(
        identical(matchedDlCapped.contentIdentity, prevDl.contentIdentity),
        isFalse,
      );
      expect(
        identical(
          matchedDlCapped.contentIdentity,
          rawNextDlCapped.contentIdentity,
        ),
        isTrue,
      );
      expect(matchedDlHtml.resolvedBlocks, isEmpty);
      expect(
        identical(matchedDlHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );

      final IncrementalParseResult incDlCapped = incremental.parseIncremental(
        dlSrc,
        previousDocument: prevDlDoc,
        options: zeroRowsOpts,
      );
      expect(fellBackToFullParse(incDlCapped), isTrue);
      final DefinitionListNode incDl =
          incDlCapped.document.blocks.single as DefinitionListNode;
      final HtmlBlockNode incDlHtml =
          incDl.groups.single.definitions.single[1] as HtmlBlockNode;
      expect(incDl.blockId, prevDl.blockId);
      expect(identical(incDl.contentIdentity, prevDl.contentIdentity), isFalse);
      expect(incDlHtml.resolvedBlocks, isEmpty);
      expect(identical(incDlHtml.resolvedBlocks, emptyFrozenBlockList), isTrue);
    });

    test('unifies entity decoding onto HTML5 table, preserves blocked HTML links '
        'across space normalization, and maps lone surrogates to U+FFFD', () {
      // Cites corpus/github fixture: html-named-entities-full.
      // Mutations that must fail this test:
      // (a) Keeping the 48-entry _namedHtmlEntities map or .toLowerCase() folding.
      // (b) Omitting 0xD800..0xDFFF surrogate replacement in entities.dart.
      // (c) Capping decodeHtmlEntities decimal digit scan at 8 digits.
      // (d) Reconstructing LinkNode in _InlineSpaceNormalizer._normalizeNode
      //     or _trimTrailingSpaces without preserving isBlockedLinkNode.
      final String fixture = _readGithubFixture('html-named-entities-full.md');
      final MarkdownDocument fixtureDoc = engine.parse(fixture);
      final HtmlBlockNode block0 = fixtureDoc.blocks[0] as HtmlBlockNode;
      final HtmlBlockNode block1 = fixtureDoc.blocks[1] as HtmlBlockNode;

      final List<MarkdownBlockNode> resolved0 = block0.resolvedBlocks;
      expect(resolved0, hasLength(1));
      expect(resolved0.single, isA<ParagraphNode>());
      expect(resolved0.single.toPlainText(), '♥ ✓ — ∳');

      final List<MarkdownBlockNode> resolved1 = block1.resolvedBlocks;
      expect(resolved1, hasLength(1));
      final ParagraphNode linkPara = resolved1.single as ParagraphNode;
      final LinkNode allowedLink = linkPara.children.single as LinkNode;
      expect(allowedLink.destination, 'https://example.org');
      expect(allowedLink.title, '♥ & ✓');
      expect(isBlockedLinkNode(allowedLink), isFalse);
      expect(allowedLink.toPlainText(), 'Named entity title');

      // Official uppercase HTML5 named references decode; non-HTML5 casings
      // (including removed 48-entry map names) stay literal.
      expect(decodeHtmlEntities('&AMP; &COPY;'), '& ©');
      expect(decodeHtmlEntities('&Amp; &MDASH; &hearts;'), '&Amp; &MDASH; ♥');

      // Lone UTF-16 surrogates map to U+FFFD across both entity decoders.
      expect(
        decodeHtmlEntities('&#xD800; &#55296; &#xDFFF;'),
        '\uFFFD \uFFFD \uFFFD',
      );
      expect(decodeHtmlEntities('&#xD800 &#55296'), '\uFFFD \uFFFD');
      expect(engine.parse('&#xD800;').toPlainText(), '\uFFFD');

      // Leading-zero obfuscation and trailing-space blocked HTML <a> links
      // keep destination == '' and isBlockedLinkNode == true after space
      // normalization and trailing-space trimming.
      const List<String> blockedHtmlCases = <String>[
        '<p><a href="&#0000000106;avascript:alert(1)">xss</a></p>',
        '<p><a href="javascript:alert(1)">xss </a></p>',
        '<a href="javascript:alert(1)">\n<p>xss </p>\n</a>',
      ];
      for (final String htmlCase in blockedHtmlCases) {
        final MarkdownDocument blockedDoc = engine.parse(htmlCase);
        final HtmlBlockNode htmlNode =
            blockedDoc.blocks.single as HtmlBlockNode;
        final ParagraphNode para =
            htmlNode.resolvedBlocks.single as ParagraphNode;
        final LinkNode blockedLink = para.children.single as LinkNode;
        expect(blockedLink.destination, '', reason: htmlCase);
        expect(blockedLink.toPlainText(), 'xss', reason: htmlCase);
        expect(isBlockedLinkNode(blockedLink), isTrue, reason: htmlCase);
      }

      // Inline raw <a> inside a Markdown paragraph stays RawHtmlInlineNode
      // under default options.
      final MarkdownDocument inlineDoc = engine.parse(
        'See <a href="https://example.org">inline</a>.',
      );
      final ParagraphNode inlinePara = inlineDoc.blocks.single as ParagraphNode;
      expect(
        inlinePara.children
            .map(
              (MarkdownInlineNode n) => switch (n) {
                TextNode(:final String text) => 'text:$text',
                RawHtmlInlineNode(:final String html) => 'html:$html',
                _ => n.runtimeType.toString(),
              },
            )
            .toList(),
        <String>[
          'text:See ',
          'html:<a href="https://example.org">',
          'text:inline',
          'html:</a>',
          'text:.',
        ],
      );
    });

    test('enforces all seven HTML MarkdownBudgets caps with unchanged cbf0758 '
        'depth arithmetic and top-level table caption slot accounting', () {
      // Cites corpus/github fixtures: html-table-structure-and-rows,
      // html-deep-fragment-cap.
      // Mutations that must fail this test:
      // Hardcoding any of the 7 old constants, altering depth increments,
      // emitting top-level <caption> as a separate AlignedBlockNode, or
      // omitting any of the 7 fields from MarkdownBudgets.copyWith/==/hashCode.
      final String tableFixture = _readGithubFixture(
        'html-table-structure-and-rows.md',
      );

      // Default maxHtmlTableRows (500) = 1 header + 499 body rows; caption
      // stays attached to HtmlBlockEntry.tableCaption (1 block slot).
      final MarkdownDocument defaultTableDoc = engine.parse(tableFixture);
      final HtmlBlockNode defaultTableHtml =
          defaultTableDoc.blocks.single as HtmlBlockNode;
      expect(defaultTableHtml.resolvedBlocks, hasLength(1));
      final TableNode defaultTable =
          defaultTableHtml.resolvedBlocks.single as TableNode;
      expect(defaultTable.headers, hasLength(2));
      expect(defaultTable.rows, hasLength(499));
      final ResolvedHtmlFragment defaultFrag = resolveHtmlBlockFragment(
        defaultTableHtml,
      );
      expect(defaultFrag.entries, hasLength(1));
      expect(
        defaultFrag.entries!.single.tableCaption,
        const <MarkdownInlineNode>[TextNode('Latency Summary')],
      );

      // Captioned top-level <table> consumes 1 maxHtmlBlocks slot.
      final MarkdownDocument oneBlockDoc = engine.parse(
        tableFixture,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBlocks: 1),
        ),
      );
      final HtmlBlockNode oneBlockHtml =
          oneBlockDoc.blocks.single as HtmlBlockNode;
      expect(oneBlockHtml.resolvedBlocks, hasLength(1));
      expect(oneBlockHtml.resolvedBlocks.single, isA<TableNode>());

      // Raising maxHtmlTableRows to 600 resolves all 505 body rows.
      final MarkdownDocument fullTableDoc = engine.parse(
        tableFixture,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlTableRows: 600),
        ),
      );
      final TableNode fullTable =
          (fullTableDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as TableNode;
      expect(fullTable.rows, hasLength(505));
      expect(fullTable.rows.last[0].toPlainText(), 'Row 505');
      expect(fullTable.rows.last[1].toPlainText(), '505 ms');

      // <a id="tbl"> around a captioned top-level <table> attaches to the
      // TableNode's first cell and keeps b0-h0 / b0-h1 sibling numbering.
      const HtmlBlockNode anchoredCaption = HtmlBlockNode(
        blockId: 'b0',
        literal:
            '<a id="tbl"><table><caption>Cap</caption>'
            '<tr><td>A</td></tr></table></a>'
            '<dl><dt>T</dt><dd>D</dd></dl>',
      );
      final List<MarkdownBlockNode> anchoredBlocks =
          anchoredCaption.resolvedBlocks;
      expect(anchoredBlocks, hasLength(2));
      expect(anchoredBlocks[0], isA<TableNode>());
      expect(anchoredBlocks[0].blockId, 'b0-h0');
      expect(anchoredBlocks[1], isA<DefinitionListNode>());
      expect(anchoredBlocks[1].blockId, 'b0-h1');
      final TableNode anchoredTable = anchoredBlocks[0] as TableNode;
      expect(
        anchoredTable.rows.first.first.children.first,
        const AnchorInlineNode('tbl'),
      );
      expect(
        resolveHtmlBlockFragment(anchoredCaption).entries!.first.tableCaption,
        const <MarkdownInlineNode>[TextNode('Cap')],
      );

      // html-deep-fragment-cap (40 nested <div>s) caps under default 32 with
      // fallbackPlainText and resolves ParagraphNode under maxHtmlBlockDepth: 48.
      final String deepFixture = _readGithubFixture(
        'html-deep-fragment-cap.md',
      );
      final HtmlBlockNode deepDefaultHtml =
          engine.parse(deepFixture).blocks.single as HtmlBlockNode;
      expect(deepDefaultHtml.resolvedBlocks, isEmpty);
      expect(
        identical(deepDefaultHtml.resolvedBlocks, emptyFrozenBlockList),
        isTrue,
      );
      expect(
        resolveHtmlBlockFragment(deepDefaultHtml).fallbackPlainText,
        'Deeply nested HTML block content past 32 levels',
      );

      final HtmlBlockNode deepRaisedHtml =
          engine
                  .parse(
                    deepFixture,
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlBlockDepth: 48),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(deepRaisedHtml.resolvedBlocks, hasLength(1));
      expect(deepRaisedHtml.resolvedBlocks.single, isA<ParagraphNode>());
      expect(
        deepRaisedHtml.resolvedBlocks.single.toPlainText(),
        'Deeply nested HTML block content past 32 levels',
      );

      // Exact cbf0758 blockquote depth thresholds: 14 succeed under 32,
      // 15 and 20 cap under 32 with fallbackPlainText == 'inner', and 20
      // resolve all 20 nested BlockQuoteNodes under maxHtmlBlockDepth: 48.
      String nestedQuotes(int count) =>
          '${'<blockquote>' * count}<p>inner</p>${'</blockquote>' * count}';

      int countQuoteDepth(MarkdownBlockNode node) {
        int depth = 0;
        MarkdownBlockNode current = node;
        while (current is BlockQuoteNode) {
          depth++;
          current = current.children.single;
        }
        expect(current, isA<ParagraphNode>());
        expect(current.toPlainText(), 'inner');
        return depth;
      }

      final HtmlBlockNode q14 =
          engine.parse(nestedQuotes(14)).blocks.single as HtmlBlockNode;
      expect(countQuoteDepth(q14.resolvedBlocks.single), 14);

      final HtmlBlockNode q15 =
          engine.parse(nestedQuotes(15)).blocks.single as HtmlBlockNode;
      expect(q15.resolvedBlocks, isEmpty);
      expect(resolveHtmlBlockFragment(q15).fallbackPlainText, 'inner');

      final HtmlBlockNode q20Default =
          engine.parse(nestedQuotes(20)).blocks.single as HtmlBlockNode;
      expect(q20Default.resolvedBlocks, isEmpty);
      expect(resolveHtmlBlockFragment(q20Default).fallbackPlainText, 'inner');

      final HtmlBlockNode q20Raised =
          engine
                  .parse(
                    nestedQuotes(20),
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlBlockDepth: 48),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(countQuoteDepth(q20Raised.resolvedBlocks.single), 20);

      // Remaining HTML budget caps: columns, colspan (including 0 clamp),
      // list items, blocks, and inlines.
      final TableNode cappedCols =
          (engine
                          .parse(
                            '<table><tr><td>1</td><td>2</td><td>3</td></tr></table>',
                            options: const MarkdownOptions(
                              budgets: MarkdownBudgets(maxHtmlTableColumns: 2),
                            ),
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as TableNode;
      expect(cappedCols.rows.single, hasLength(2));

      final TableNode cappedColspan =
          (engine
                          .parse(
                            '<table><tr><td colspan="10">A</td></tr></table>',
                            options: const MarkdownOptions(
                              budgets: MarkdownBudgets(maxHtmlColspan: 3),
                            ),
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as TableNode;
      expect(cappedColspan.rows.single, hasLength(3));

      final TableNode zeroColspan =
          (engine
                          .parse(
                            '<table><tr><td colspan="10">A</td></tr></table>',
                            options: const MarkdownOptions(
                              budgets: MarkdownBudgets(maxHtmlColspan: 0),
                            ),
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as TableNode;
      expect(zeroColspan.rows.single, hasLength(1));

      final ListNode cappedList =
          (engine
                          .parse(
                            '<ul><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li></ul>',
                            options: const MarkdownOptions(
                              budgets: MarkdownBudgets(maxHtmlListItems: 3),
                            ),
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as ListNode;
      expect(cappedList.items, hasLength(3));

      final HtmlBlockNode cappedBlocks =
          engine
                  .parse(
                    '<p>1</p><p>2</p><p>3</p>',
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlBlocks: 2),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(cappedBlocks.resolvedBlocks, hasLength(2));

      final HtmlBlockNode cappedInlines =
          engine
                  .parse(
                    '<p>a <b>b</b> <i>c</i> <u>d</u></p>',
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlInlines: 3),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(cappedInlines.resolvedBlocks.single.toPlainText(), 'a b');

      // MarkdownBudgets copyWith, ==, hashCode, and toString cover all 7 fields.
      const MarkdownBudgets baseBudgets = MarkdownBudgets();
      final List<MarkdownBudgets> variants = <MarkdownBudgets>[
        baseBudgets.copyWith(maxHtmlBlockDepth: 48),
        baseBudgets.copyWith(maxHtmlTableRows: 600),
        baseBudgets.copyWith(maxHtmlTableColumns: 12),
        baseBudgets.copyWith(maxHtmlColspan: 4),
        baseBudgets.copyWith(maxHtmlListItems: 50),
        baseBudgets.copyWith(maxHtmlBlocks: 25),
        baseBudgets.copyWith(maxHtmlInlines: 100),
      ];
      for (final MarkdownBudgets variant in variants) {
        expect(variant, isNot(baseBudgets));
        expect(variant.hashCode, isNot(baseBudgets.hashCode));
        expect(variant.copyWith(), variant);
      }
      expect(baseBudgets.toString(), contains('maxHtmlBlockDepth: 32'));
      expect(baseBudgets.toString(), contains('maxHtmlInlines: 4000'));
    });

    test('strips a single leading newline in HTML <pre> blocks without stripping '
        '<code> indentation or entity newlines', () {
      // Cites corpus/github fixture: html-pre-leading-newline.
      // Mutation that must fail this test: Skipping single-leading-newline
      // removal in _extractVerbatimPreText or stripping after decodeHtmlEntities
      // / using .trimLeft().
      final String fixture = _readGithubFixture('html-pre-leading-newline.md');
      final MarkdownDocument doc = engine.parse(fixture);
      final CodeBlockNode firstCode =
          (doc.blocks[0] as HtmlBlockNode).resolvedBlocks.single
              as CodeBlockNode;
      expect(firstCode.literal, 'line one\nline two\n');
      expect(firstCode.language, isNull);

      final CodeBlockNode secondCode =
          (doc.blocks[1] as HtmlBlockNode).resolvedBlocks.single
              as CodeBlockNode;
      expect(secondCode.literal, 'void main() {}');
      expect(secondCode.info, 'dart');
      expect(secondCode.language, 'dart');

      final CodeBlockNode indentedCode =
          (engine
                          .parse(
                            '<pre><code class="language-dart">  void main() {}</code></pre>',
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as CodeBlockNode;
      expect(indentedCode.literal, '  void main() {}');

      final CodeBlockNode parsedCrlf =
          (engine.parse('<pre>\r\nline\r\n</pre>').blocks.single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as CodeBlockNode;
      expect(parsedCrlf.literal, 'line\n');

      final CodeBlockNode doubleLf =
          (engine.parse('<pre>\n\ntwo\n</pre>').blocks.single as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as CodeBlockNode;
      expect(doubleLf.literal, '\ntwo\n');

      final CodeBlockNode entityLf =
          (engine.parse('<pre>&#10;entity</pre>').blocks.single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as CodeBlockNode;
      expect(entityLf.literal, '\nentity');

      // Direct const HtmlBlockNode inputs preserve raw CRLF / CR line endings
      // while stripping exactly one leading \r\n or \r.
      final CodeBlockNode directCrlf =
          const HtmlBlockNode(
                blockId: 'b0',
                literal: '<pre>\r\nline\r\n</pre>',
              ).resolvedBlocks.single
              as CodeBlockNode;
      expect(directCrlf.literal, 'line\r\n');

      final CodeBlockNode directCr =
          const HtmlBlockNode(
                blockId: 'b1',
                literal: '<pre>\rcr\r</pre>',
              ).resolvedBlocks.single
              as CodeBlockNode;
      expect(directCr.literal, 'cr\r');
    });

    test('parses HTML <ol start> signed leading digits per HTML5', () {
      // Cites corpus/github fixture: html-ol-start-leading-digits.
      // Mutation that must fail this test: Using int.tryParse(attr.trim())
      // instead of HTML5 leading-digits integer parsing.
      final String fixture = _readGithubFixture(
        'html-ol-start-leading-digits.md',
      );
      final MarkdownDocument doc = engine.parse(fixture);
      final ListNode firstList =
          (doc.blocks[0] as HtmlBlockNode).resolvedBlocks.single as ListNode;
      final ListNode secondList =
          (doc.blocks[1] as HtmlBlockNode).resolvedBlocks.single as ListNode;
      expect(firstList.start, 3);
      expect(secondList.start, -2);

      int olStartFor(String html) =>
          ((engine.parse(html).blocks.single as HtmlBlockNode)
                      .resolvedBlocks
                      .single
                  as ListNode)
              .start;

      expect(olStartFor('<ol start="+4px"><li>a</li></ol>'), 4);
      expect(olStartFor('<ol start="abc"><li>a</li></ol>'), 1);
      expect(
        olStartFor('<ol start="99999999999999999999999999"><li>a</li></ol>'),
        1,
      );
    });

    test('matches cbf0758 exact output on EOF unclosed <code>/<pre> and '
        'maxHtmlInlines: 1', () {
      // Mutation that must fail this test: Tokenizing untrimmed rawHtml
      // instead of binding final String trimmed = rawHtml.trim() once in
      // parseHtmlBlockFragment.
      final HtmlBlockNode unclosedCode =
          engine.parse('<p><code>foo').blocks.single as HtmlBlockNode;
      final ParagraphNode codePara =
          unclosedCode.resolvedBlocks.single as ParagraphNode;
      expect(codePara.children, const <MarkdownInlineNode>[
        CodeSpanNode('foo'),
      ]);

      final HtmlBlockNode unclosedPre =
          engine.parse('<pre>code').blocks.single as HtmlBlockNode;
      final CodeBlockNode preCode =
          unclosedPre.resolvedBlocks.single as CodeBlockNode;
      expect(preCode.literal, 'code');

      final HtmlBlockNode paddedInlineCap =
          engine
                  .parse(
                    '  <p>a</p>\n',
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlInlines: 1),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      final ParagraphNode cappedPara =
          paddedInlineCap.resolvedBlocks.single as ParagraphNode;
      expect(cappedPara.children, const <MarkdownInlineNode>[TextNode('a')]);
    });

    test('agrees on HtmlBlockNode.resolvedBlocks across full parse, streaming '
        'mid-stream settle, finish(), converged and footnote-fallback '
        'parseIncremental, and Isolate.run', () async {
      // Mutations that must fail this test:
      // (a) Omitting options: options in _resolveFreshBlock (inline_parser.dart).
      // (b) Omitting options: options in _resolveCarriedBlock (inline_parser.dart).
      // (c) Breaking contentIdentity carry-over in _resolveCarriedBlock.
      const MarkdownOptions customSettleOpts = MarkdownOptions(
        detailsBlocks: false,
        figureBlocks: false,
        alignedBlocks: false,
        budgets: MarkdownBudgets(maxHtmlTableRows: 1),
        urlPolicy: MarkdownUrlPolicy(allowedSchemes: <String>{'custom'}),
      );
      final MarkdownOptions customDeferOpts = customSettleOpts.copyWith(
        detailsBlocks: true,
        figureBlocks: true,
        alignedBlocks: true,
      );

      const String multiBlock =
          '<table><tr><td><a href="custom://ok">OK</a></td></tr>'
          '<tr><td>R2</td></tr></table>\n\n'
          '<ol start="3abc"><li>Item</li></ol>\n\n'
          '<pre>\ncode\n</pre>\n\n'
          '<!-- comment -->\n\n'
          'Trailing prose';

      void expectCustomTable(HtmlBlockNode htmlNode) {
        final TableNode table = htmlNode.resolvedBlocks.single as TableNode;
        expect(table.rows, hasLength(1));
        final LinkNode link =
            table.rows.single.single.children.single as LinkNode;
        expect(link.destination, 'custom://ok');
        expect(isBlockedLinkNode(link), isFalse);
      }

      final MarkdownDocument fullSettleDoc = engine.parse(
        multiBlock,
        options: customSettleOpts,
      );
      final List<HtmlBlockNode> fullSettleHtmls = fullSettleDoc.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(fullSettleHtmls, hasLength(4));
      expectCustomTable(fullSettleHtmls.first);

      // 1. Streaming with container post-passes disabled settles HtmlBlockNodes
      // mid-stream with custom options intact.
      final StreamingMarkdownController settleCtrl =
          StreamingMarkdownController(options: customSettleOpts);
      addTearDown(settleCtrl.dispose);
      final int splitAt = multiBlock.indexOf('prose');
      settleCtrl.append(multiBlock.substring(0, splitAt));
      final List<HtmlBlockNode> midSettled = settleCtrl.settledBlocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(midSettled, isNotEmpty);
      expectCustomTable(midSettled.first);
      settleCtrl.append(multiBlock.substring(splitAt));
      final MarkdownDocument finishedSettle = settleCtrl.finish();
      final List<HtmlBlockNode> finishedSettleHtmls = finishedSettle.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(finishedSettleHtmls, hasLength(fullSettleHtmls.length));
      for (int i = 0; i < fullSettleHtmls.length; i++) {
        expect(
          finishedSettleHtmls[i].resolvedBlocks,
          fullSettleHtmls[i].resolvedBlocks,
        );
      }

      // 2. Streaming with container post-passes enabled defers HtmlBlockNodes
      // until finish() and matches full parse on finish().
      final StreamingMarkdownController deferCtrl = StreamingMarkdownController(
        options: customDeferOpts,
      );
      addTearDown(deferCtrl.dispose);
      deferCtrl.append(multiBlock.substring(0, splitAt));
      expect(deferCtrl.settledBlocks.whereType<HtmlBlockNode>(), isEmpty);
      deferCtrl.append(multiBlock.substring(splitAt));
      final MarkdownDocument finishedDefer = deferCtrl.finish();
      final MarkdownDocument fullDeferDoc = engine.parse(
        multiBlock,
        options: customDeferOpts,
      );
      final List<HtmlBlockNode> finishedDeferHtmls = finishedDefer.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      final List<HtmlBlockNode> fullDeferHtmls = fullDeferDoc.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(finishedDeferHtmls, hasLength(fullDeferHtmls.length));
      expectCustomTable(finishedDeferHtmls.first);
      for (int i = 0; i < fullDeferHtmls.length; i++) {
        expect(
          finishedDeferHtmls[i].resolvedBlocks,
          fullDeferHtmls[i].resolvedBlocks,
        );
      }

      // 3. Converged parseIncremental edit preserves custom options across shiftSpan.
      final String leadBefore = 'Lead\n\n$multiBlock';
      final String leadAfter = 'Lead edited\n\n$multiBlock';
      final MarkdownDocument leadDoc = engine.parse(
        leadBefore,
        options: customSettleOpts,
      );
      final IncrementalParseResult convergedRes = incremental.parseIncremental(
        leadAfter,
        previousDocument: leadDoc,
        options: customSettleOpts,
      );
      expect(fellBackToFullParse(convergedRes), isFalse);
      final HtmlBlockNode convergedTable =
          convergedRes.document.blocks[1] as HtmlBlockNode;
      expectCustomTable(convergedTable);

      // 4. Footnote-bearing parseIncremental forces _fullReparseWithWindow ->
      // _resolveCarriedBlock (tested with both unread and pre-read prevDoc).
      const String fnBefore =
          'Lead[^1]\n\n'
          '<table><tr><td><a href="custom://ok">OK</a></td></tr>'
          '<tr><td>R2</td></tr></table>\n\n'
          '[^1]: Note.\n';
      const String fnAfter =
          'Edited[^1]\n\n'
          '<table><tr><td><a href="custom://ok">OK</a></td></tr>'
          '<tr><td>R2</td></tr></table>\n\n'
          '[^1]: Note.\n';

      // 4a. Unread prevDoc -> carried HtmlBlockNode must still carry options.
      final MarkdownDocument fnPrevUnread = engine.parse(
        fnBefore,
        options: customSettleOpts,
      );
      final IncrementalParseResult fnResUnread = incremental.parseIncremental(
        fnAfter,
        previousDocument: fnPrevUnread,
        options: customSettleOpts,
      );
      expect(fellBackToFullParse(fnResUnread), isTrue);
      final HtmlBlockNode carriedUnread =
          fnResUnread.document.blocks[1] as HtmlBlockNode;
      expectCustomTable(carriedUnread);

      // 4b. Pre-read prevDoc -> carried HtmlBlockNode reuses cached fragment
      // with 0 added fragment parses.
      final MarkdownDocument fnPrevRead = engine.parse(
        fnBefore,
        options: customSettleOpts,
      );
      final HtmlBlockNode prevReadHtml = fnPrevRead.blocks[1] as HtmlBlockNode;
      debugResetHtmlFragmentParseCount();
      final List<MarkdownBlockNode> preReadBlocks = prevReadHtml.resolvedBlocks;
      expect(debugHtmlFragmentParseCount, 1);

      final IncrementalParseResult fnResRead = incremental.parseIncremental(
        fnAfter,
        previousDocument: fnPrevRead,
        options: customSettleOpts,
      );
      expect(fellBackToFullParse(fnResRead), isTrue);
      final HtmlBlockNode carriedRead =
          fnResRead.document.blocks[1] as HtmlBlockNode;
      expect(
        identical(carriedRead.contentIdentity, prevReadHtml.contentIdentity),
        isTrue,
      );
      expect(identical(carriedRead.resolvedBlocks, preReadBlocks), isTrue);
      expect(debugHtmlFragmentParseCount, 1);

      // 5. Isolate.run transfers MarkdownDocument cleanly and resolves equal blocks.
      final MarkdownDocument isoDoc = await Isolate.run<MarkdownDocument>(
        () => engine.parse(multiBlock, options: customSettleOpts),
      );
      final List<HtmlBlockNode> isoHtmls = isoDoc.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(isoHtmls, hasLength(fullSettleHtmls.length));
      expectCustomTable(isoHtmls.first);
      for (int i = 0; i < fullSettleHtmls.length; i++) {
        expect(isoHtmls[i].resolvedBlocks, fullSettleHtmls[i].resolvedBlocks);
      }
    });
  });
}
