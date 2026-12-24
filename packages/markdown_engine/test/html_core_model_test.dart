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

import 'support/repo_root.dart';

/// Whether [node] reads [memo], the blocks a copy with its content identity
/// resolved, without converting its literal again: [memo] itself where that
/// copy sat, or [memo] shifted to [node]'s own span, each block keeping its
/// content identity and equal to a conversion at [node]'s span.
bool _readsMemo(HtmlBlockNode node, List<MarkdownBlockNode> memo) {
  final List<MarkdownBlockNode> read = node.resolvedBlocks;
  if (identical(read, memo)) {
    return true;
  }
  final List<MarkdownBlockNode> atOwnSpan = resolveHtmlBlockFragmentTransient(
    node,
    options: htmlBlockResolutionOptions(node, const MarkdownOptions()),
    trackSpans: true,
  ).blocks;
  if (read.length != memo.length || read.length != atOwnSpan.length) {
    return false;
  }
  for (int i = 0; i < read.length; i++) {
    if (!identical(read[i].contentIdentity, memo[i].contentIdentity) ||
        read[i] != atOwnSpan[i]) {
      return false;
    }
  }
  return true;
}

/// The span a node built from the first [slice] of [source] carries in
/// [block]'s resolved blocks: that slice's offsets, on the lines it sits on.
SourceSpan _spanIn(HtmlBlockNode block, String source, String slice) {
  final int start = source.indexOf(slice);
  final int end = start + slice.length;
  int lineAt(int offset) =>
      block.span.startLine +
      '\n'.allMatches(source.substring(block.span.startOffset, offset)).length;
  return SourceSpan(
    startOffset: start,
    endOffset: end,
    startLine: lineAt(start),
    endLine: lineAt(end),
  );
}

String _readGithubFixture(String fileName) {
  return readCorpusFile('github/inputs/$fileName');
}

/// Expects [blocks] to be the one-cell table `maxHtmlTableRows: 0`
/// resolves: a table whose row cap leaves no row keeps its count.
void _expectRowCappedTable(List<MarkdownBlockNode> blocks) {
  final TableNode table = blocks.single as TableNode;
  expect(table.headers, isEmpty);
  expect(table.rows, isEmpty);
  expect(table.omittedRowCount, 1);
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
      expect(_readsMemo(shiftedTable, resolved1), isTrue);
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
      expect(_readsMemo(matchedSame, prevResolved), isTrue);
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
      _expectRowCappedTable(matchedCapped.resolvedBlocks);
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
      expect(_readsMemo(shiftedQuoteHtml, prevQuoteResolved), isTrue);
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
      _expectRowCappedTable(matchedQuoteHtml.resolvedBlocks);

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
      _expectRowCappedTable(incQuoteHtml.resolvedBlocks);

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
      expect(_readsMemo(shiftedItemHtml, prevItemResolved), isTrue);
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
      _expectRowCappedTable(matchedItemHtml.resolvedBlocks);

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
      _expectRowCappedTable(incItemHtml.resolvedBlocks);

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
      expect(_readsMemo(shiftedFnHtml, prevFnResolved), isTrue);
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
      _expectRowCappedTable(matchedFnHtml.resolvedBlocks);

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
      _expectRowCappedTable(incFnHtml.resolvedBlocks);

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
      expect(_readsMemo(shiftedDlHtml, prevDlResolved), isTrue);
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
      _expectRowCappedTable(matchedDlHtml.resolvedBlocks);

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
      _expectRowCappedTable(incDlHtml.resolvedBlocks);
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

      // Default maxHtmlTableRows (1000) resolves all 1 header + 505 body rows
      // of html-table-structure-and-rows.md with omittedRowCount == 0; caption
      // stays attached on TableNode.captions (1 block slot).
      final MarkdownDocument defaultTableDoc = engine.parse(tableFixture);
      final HtmlBlockNode defaultTableHtml =
          defaultTableDoc.blocks.single as HtmlBlockNode;
      expect(defaultTableHtml.resolvedBlocks, hasLength(1));
      final TableNode defaultTable =
          defaultTableHtml.resolvedBlocks.single as TableNode;
      expect(defaultTable.headers, hasLength(2));
      expect(defaultTable.headers[0].colspan, 2);
      expect(defaultTable.rows, hasLength(505));
      expect(defaultTable.omittedRowCount, 0);
      expect(defaultTable.rows.last[0].toPlainText(), 'Row 505');
      expect(defaultTable.rows.last[1].toPlainText(), '505 ms');
      expect(
        defaultTable.toPlainText().startsWith(
          'Latency Summary\nMeasurements\nRow 1\t1 ms',
        ),
        isTrue,
      );
      expect(defaultTable.captions, hasLength(1));
      expect(defaultTable.captions.single, hasLength(1));
      expect(
        (defaultTable.captions.single.single as ParagraphNode).children,
        <MarkdownInlineNode>[
          TextNode(
            'Latency Summary',
            span: _spanIn(defaultTableHtml, tableFixture, 'Latency Summary'),
          ),
        ],
      );

      // A captioned top-level <table> takes one maxHtmlBlocks slot and its
      // caption's paragraph another; with one slot the caption is refused
      // and nothing after it converts.
      final MarkdownDocument twoBlockDoc = engine.parse(
        tableFixture,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBlocks: 2),
        ),
      );
      final HtmlBlockNode twoBlockHtml =
          twoBlockDoc.blocks.single as HtmlBlockNode;
      expect(twoBlockHtml.resolvedBlocks, hasLength(1));
      final TableNode twoBlockTable =
          twoBlockHtml.resolvedBlocks.single as TableNode;
      expect(twoBlockTable.captions, hasLength(1));
      expect(twoBlockTable.rows, hasLength(505));
      expect(twoBlockHtml.resolvedRestOmitted, isFalse);
      final MarkdownDocument oneBlockDoc = engine.parse(
        tableFixture,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBlocks: 1),
        ),
      );
      final HtmlBlockNode oneBlockHtml =
          oneBlockDoc.blocks.single as HtmlBlockNode;
      expect(oneBlockHtml.resolvedBlocks, isEmpty);
      expect(oneBlockHtml.resolvedRestOmitted, isTrue);

      // Explicit maxHtmlTableRows: 500 caps at 1 header + 499 body rows and
      // counts the 6 omitted rows.
      final MarkdownDocument capped500Doc = engine.parse(
        tableFixture,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlTableRows: 500),
        ),
      );
      final TableNode capped500Table =
          (capped500Doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as TableNode;
      expect(capped500Table.rows, hasLength(499));
      expect(capped500Table.omittedRowCount, 6);
      expect(capped500Table.rows.last[0].toPlainText(), 'Row 499');
      expect(capped500Table.shiftSpan(5, 1).omittedRowCount, 6);

      // Singular omission count when maxHtmlTableRows leaves 1 row omitted.
      final MarkdownDocument capped505Doc = engine.parse(
        tableFixture,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlTableRows: 505),
        ),
      );
      final TableNode capped505Table =
          (capped505Doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as TableNode;
      expect(capped505Table.rows, hasLength(504));
      expect(capped505Table.omittedRowCount, 1);

      // Default maxHtmlTableRows caps corpus/security/html_large_table.md
      // (1 header + 2,005 body rows = 2,006 total rows) and records the exact
      // omitted row count.
      final String largeTableFixture = readCorpusFile(
        'security/html_large_table.md',
      );
      final MarkdownDocument largeTableDoc = engine.parse(largeTableFixture);
      final TableNode largeTable =
          (largeTableDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as TableNode;
      expect(
        largeTable.rows,
        hasLength(MarkdownBudgets.defaultMaxHtmlTableRows - 1),
      );
      expect(
        largeTable.omittedRowCount,
        2006 - MarkdownBudgets.defaultMaxHtmlTableRows,
      );
      expect(largeTable.headers[0].colspan, 2);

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
      expect(anchoredTable.captions, hasLength(1));
      expect(
        (anchoredTable.captions.single.single as ParagraphNode).children,
        const <MarkdownInlineNode>[TextNode('Cap')],
      );

      // html-deep-fragment-cap (40 nested <div>s) caps tree construction at
      // maxHtmlBlockDepth (32) and keeps the text as a paragraph; under
      // default resolveHtml: false, plain <div> elements unwrap to it.
      final String deepFixture = _readGithubFixture(
        'html-deep-fragment-cap.md',
      );
      final HtmlBlockNode deepDefaultHtml =
          engine.parse(deepFixture).blocks.single as HtmlBlockNode;
      expect(deepDefaultHtml.resolvedBlocks, hasLength(1));
      expect(deepDefaultHtml.resolvedBlocks.single, isA<ParagraphNode>());
      expect(
        deepDefaultHtml.resolvedBlocks.single.toPlainText(),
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

      // Tree construction owns maxHtmlBlockDepth (32): 14, 15, and 20 nested
      // <blockquote>s all preserve their exact BlockQuoteNode depth without
      // converter-level cutoffs, and 40 cap at 32 with inner <p> preserved.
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
      expect(countQuoteDepth(q15.resolvedBlocks.single), 15);

      final HtmlBlockNode q20Default =
          engine.parse(nestedQuotes(20)).blocks.single as HtmlBlockNode;
      expect(countQuoteDepth(q20Default.resolvedBlocks.single), 20);

      final HtmlBlockNode q40Default =
          engine.parse(nestedQuotes(40)).blocks.single as HtmlBlockNode;
      expect(countQuoteDepth(q40Default.resolvedBlocks.single), 32);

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
      expect(codePara.children, <MarkdownInlineNode>[
        CodeSpanNode(
          'foo',
          span: _spanIn(unclosedCode, '<p><code>foo', '<code>foo'),
        ),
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
      expect(cappedPara.children, <MarkdownInlineNode>[
        TextNode('a', span: _spanIn(paddedInlineCap, '  <p>a</p>\n', 'a')),
      ]);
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

      // 2. Streaming with container post-passes enabled settles HtmlBlockNodes
      // that open no container mid-stream, holds a container opener and the
      // blocks inside it until it closes, and matches full parse on finish().
      final StreamingMarkdownController deferCtrl = StreamingMarkdownController(
        options: customDeferOpts,
      );
      addTearDown(deferCtrl.dispose);
      deferCtrl.append(multiBlock.substring(0, splitAt));
      final List<HtmlBlockNode> midDeferSettled = deferCtrl.settledBlocks
          .whereType<HtmlBlockNode>()
          .toList();
      expect(midDeferSettled, isNotEmpty);
      expectCustomTable(midDeferSettled.first);
      final StreamingMarkdownController openerCtrl =
          StreamingMarkdownController(options: customDeferOpts);
      addTearDown(openerCtrl.dispose);
      openerCtrl.append('<details>\n\n$multiBlock\n\n');
      expect(openerCtrl.settledBlocks, isEmpty);
      final MarkdownDocument openerClosed = openerCtrl.append(
        '</details>\n\nafter\n\nmore\n',
      );
      expect(
        openerClosed.toHtml(),
        engine
            .parse(
              '<details>\n\n$multiBlock\n\n</details>\n\nafter\n\nmore\n',
              options: customDeferOpts,
            )
            .toHtml(),
      );
      expect(openerCtrl.settledBlocks.first, isA<DetailsBlockNode>());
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
      expect(_readsMemo(carriedRead, preReadBlocks), isTrue);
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

    // Mutation: terminate CDATA or processing instructions on the first `>`
    // in `_HtmlTokenizer.step` instead of `]]>` / `?>` -> the blocks gain
    // `' cdata block\n]]>'` and `' b ?>'` as text.
    test('CDATA and processing instructions with internal > resolve to no '
        'block', () {
      final String htmlBlocksFixture = readCorpusFile(
        'extensions/html_blocks.md',
      );
      final MarkdownDocument doc = engine.parse(htmlBlocksFixture);
      final List<HtmlBlockNode> htmlBlocks = doc.blocks
          .whereType<HtmlBlockNode>()
          .toList();
      final HtmlBlockNode cdataBlock = htmlBlocks.firstWhere(
        (HtmlBlockNode b) => b.literal.contains('<![CDATA['),
      );
      final ResolvedHtmlFragment cdataFrag = resolveHtmlBlockFragment(
        cdataBlock,
      );
      expect(cdataFrag.blocks, isEmpty);

      final MarkdownDocument piDoc = engine.parse('<?pi a > b ?>\n');
      final HtmlBlockNode piBlock = piDoc.blocks.single as HtmlBlockNode;
      final ResolvedHtmlFragment piFrag = resolveHtmlBlockFragment(piBlock);
      expect(piFrag.blocks, isEmpty);
    });

    // Mutation: emit `\t` for covered colspan filler slots in
    // `TableNode.toPlainText` or `_RenderedTextAstBuilder._writeTableRow` ->
    // `toPlainText()` and `renderedTextOf()` emit duplicate tabs after `'Span'`.
    test('TableCellNode.colspan omits covered-slot tabs in toPlainText and '
        'renderedTextOf while preserving grid width', () {
      const String src =
          '<table>'
          '<thead><tr><th colspan="2">Span</th><th>Tail</th></tr></thead>'
          '<tbody><tr><td>A</td><td colspan="2">BC</td></tr></tbody>'
          '</table>\n';
      final MarkdownDocument doc = engine.parse(
        src,
        options: const MarkdownOptions(resolveHtml: true),
      );
      final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
      final TableNode table = html.resolvedBlocks.single as TableNode;
      expect(table.headers, hasLength(3));
      expect(table.headers[0].colspan, 2);
      expect(table.headers[2].colspan, 1);
      expect(table.rows.single, hasLength(3));
      expect(table.rows.single[1].colspan, 2);
      expect(table.toPlainText(), 'Span\tTail\nA\tBC');
      expect(doc.renderedTextOf(html).text, 'Span\tTail\nA\tBC');
      expect(
        doc.toPlainText(style: MarkdownTextStyle.rendered),
        'Span\tTail\nA\tBC',
      );
      expect(table.shiftSpan(4, 1).headers[0].colspan, 2);
    });

    // Mutation: copy a header cell's `alignment` into `TableNode.alignments`,
    // or onto the slots its `colspan` covers. A table's column alignments are
    // the delimiter row's, and an HTML table has none.
    test(
      'an HTML cell keeps its align to itself, with no column alignment',
      () {
        for (final bool resolveHtml in <bool>[true, false]) {
          TableNode tableOf(String src) {
            final MarkdownDocument doc = engine.parse(
              src,
              options: MarkdownOptions(resolveHtml: resolveHtml),
            );
            return (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as TableNode;
          }

          final TableNode table = tableOf(
            '<table>'
            '<thead><tr><th colspan="2" align="center">Banner</th>'
            '<th align="right">Num</th></tr></thead>'
            '<tbody><tr><td>A</td><td align="center">B</td><td>1</td></tr>'
            '</tbody></table>\n',
          );
          final String reason = 'resolveHtml $resolveHtml';
          expect(table.headers[0].alignment, TableAlignment.center);
          expect(table.headers[0].colspan, 2);
          expect(table.headers[1].alignment, TableAlignment.none);
          expect(table.headers[2].alignment, TableAlignment.right);
          expect(
            table.rows.single.map((TableCellNode cell) => cell.alignment),
            const <TableAlignment>[
              TableAlignment.none,
              TableAlignment.center,
              TableAlignment.none,
            ],
            reason: reason,
          );
          expect(
            table.alignments,
            List<TableAlignment>.filled(3, TableAlignment.none),
            reason: reason,
          );
        }
      },
    );

    // Mutation: ignore `cell.colspan` in `HtmlRenderer` (emits `<th>Span</th><th></th>`
    // without `colspan="2"`) or advance `c += cell.colspan` blindly without
    // using `forEachActiveTableCell` (drops `'Tail'` on unpadded public rows).
    test('HtmlRenderer, toPlainText, and renderedTextOf share one colspan row '
        'walker across rectangular and unpadded public TableNode rows', () {
      // 1. Parser-produced rectangular TableNode rendered through HtmlRenderer.
      const String src =
          '<table>'
          '<thead><tr><th colspan="2" align="center">Span</th><th>Tail</th></tr></thead>'
          '<tbody><tr><td>A</td><td colspan="2" align="right">BC</td></tr></tbody>'
          '</table>\n';
      final MarkdownDocument parsedDoc = engine.parse(
        src,
        options: const MarkdownOptions(resolveHtml: true),
      );
      final TableNode parsedTable =
          (parsedDoc.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as TableNode;
      final String renderedParsed = const HtmlRenderer().render(
        <MarkdownBlockNode>[parsedTable],
      );
      expect(
        renderedParsed,
        contains('<th colspan="2" align="center">Span</th>\n<th>Tail</th>'),
      );
      expect(
        renderedParsed,
        contains('<td>A</td>\n<td colspan="2" align="right">BC</td>'),
      );
      expect(renderedParsed, isNot(contains('<th></th>')));
      expect(renderedParsed, isNot(contains('<td></td>')));

      // 2. Publicly constructed unpadded TableNode (no dummy filler cells).
      const TableNode manualTable = TableNode(
        blockId: 't-manual',
        headers: <TableCellNode>[
          TableCellNode(
            children: <MarkdownInlineNode>[TextNode('Span')],
            colspan: 2,
          ),
          TableCellNode(children: <MarkdownInlineNode>[TextNode('Tail')]),
        ],
        rows: <List<TableCellNode>>[
          <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('C')]),
          ],
        ],
      );
      expect(tableHasColspan(manualTable), isTrue);
      expect(tableColumnCount(manualTable), 3);
      final String renderedManual = const HtmlRenderer().render(
        <MarkdownBlockNode>[manualTable],
      );
      expect(
        renderedManual,
        contains('<th colspan="2">Span</th>\n<th>Tail</th>'),
      );
      expect(manualTable.toPlainText(), 'Span\tTail\nA\tB\tC');
      final MarkdownDocument manualDoc = MarkdownDocument(
        source: '',
        blocks: const <MarkdownBlockNode>[manualTable],
      );
      expect(manualDoc.toPlainText(), 'Span\tTail\nA\tB\tC');
      expect(manualDoc.renderedTextOf(manualTable).text, 'Span\tTail\nA\tB\tC');
    });

    // Mutation: call `int.tryParse(raw.trim())` in `_parseColspan` -> 64-bit
    // overflowing digits (`99999999999999999999999999`) and HTML5 leading-digit
    // forms (`+2`, `3px`) collapse to `1`.
    test('_parseColspan parses HTML5 leading digits and saturates overflow '
        'strings to maxHtmlColspan', () {
      int parsedSpan(String attr) {
        final MarkdownDocument doc = engine.parse(
          '<table><tr><td colspan="$attr">A</td></tr></table>\n',
        );
        final TableNode table =
            (doc.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as TableNode;
        return table.rows.single.first.colspan;
      }

      expect(parsedSpan('99999999999999999999999999'), 16);
      expect(parsedSpan('+2'), 2);
      expect(parsedSpan(' 3px '), 3);
      expect(parsedSpan('000000000000000000000004'), 4);
      expect(parsedSpan('0'), 1);
      expect(parsedSpan('-2'), 1);
      expect(parsedSpan('abc'), 1);
    });

    // Mutations:
    // (a) Unconditionally emit `'\n'` before row 0 in `TableNode.toPlainText`,
    //     `_writeBlockPlainTextIfNonEmpty`, or `_RenderedTextAstBuilder` ->
    //     headerless HTML tables prepend `'\n'`.
    // (b) Delete `pendingOmittedLooseCells` tracking -> loose cells past
    //     `maxHtmlTableRows` report `omittedRowCount == 0`.
    // (c) Replace `trWouldProduceRow(child)` with `true` or treat empty
    //     stray-element `<tr><span> </span></tr>` as producing a row ->
    //     overcounts `omittedRowCount`.
    // (d) Call `parseTr(child) != null` past `maxHtmlTableRows` or fail to
    //     restore `_inlineCount` in `trWouldProduceRow` -> omitted rows exhaust
    //     `maxHtmlInlines` and drop trailing `<p>After</p>`.
    test('omits leading newline on headerless tables and counts omitted loose '
        'cells, empty stray rows, and inline budget accurately', () {
      // Headerless tables emit no leading '\n'.
      final MarkdownDocument singleHeaderlessDoc = engine.parse(
        '<table><tbody><tr><td>Alpha</td><td>Beta</td></tr></tbody></table>\n',
        options: const MarkdownOptions(resolveHtml: true),
      );
      final HtmlBlockNode singleHtml =
          singleHeaderlessDoc.blocks.single as HtmlBlockNode;
      final TableNode singleTable =
          singleHtml.resolvedBlocks.single as TableNode;
      expect(singleTable.headers, isEmpty);
      expect(singleTable.toPlainText(), 'Alpha\tBeta');
      expect(
        MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[singleTable],
        ).toPlainText(),
        'Alpha\tBeta',
      );
      expect(
        singleHeaderlessDoc.renderedTextOf(singleHtml).text,
        'Alpha\tBeta',
      );
      expect(
        singleHeaderlessDoc.toPlainText(style: MarkdownTextStyle.rendered),
        'Alpha\tBeta',
      );

      final MarkdownDocument twoHeaderlessDoc = engine.parse(
        '<table><tbody><tr><td>A</td><td>B</td></tr>'
        '<tr><td>C</td><td>D</td></tr></tbody></table>\n',
        options: const MarkdownOptions(resolveHtml: true),
      );
      final HtmlBlockNode twoHtml =
          twoHeaderlessDoc.blocks.single as HtmlBlockNode;
      final TableNode twoTable = twoHtml.resolvedBlocks.single as TableNode;
      expect(twoTable.toPlainText(), 'A\tB\nC\tD');
      expect(
        MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[twoTable],
        ).toPlainText(),
        'A\tB\nC\tD',
      );
      expect(twoHeaderlessDoc.renderedTextOf(twoHtml).text, 'A\tB\nC\tD');

      const MarkdownOptions capOneRow = MarkdownOptions(
        budgets: MarkdownBudgets(maxHtmlTableRows: 1),
      );

      // Loose <td>/<th> cells past maxHtmlTableRows inside <tbody> and directly
      // under <table> count as omitted rows.
      final TableNode sectionLoose =
          (engine
                          .parse(
                            '<table><tbody><tr><td>R1</td></tr>'
                            '<td>L1</td><td>L2</td></tbody></table>\n',
                            options: capOneRow,
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as TableNode;
      expect(sectionLoose.rows, hasLength(1));
      expect(sectionLoose.omittedRowCount, 1);

      final TableNode directLoose =
          (engine
                          .parse(
                            '<table><tr><td>R1</td></tr>'
                            '<td>L1</td><tr><td>R2</td></tr><td>L2</td></table>\n',
                            options: capOneRow,
                          )
                          .blocks
                          .single
                      as HtmlBlockNode)
                  .resolvedBlocks
                  .single
              as TableNode;
      expect(directLoose.rows, hasLength(1));
      expect(directLoose.omittedRowCount, 3);

      // Empty <tr>, whitespace-only <tr>, and empty stray-element
      // <tr><span> </span></tr> past maxHtmlTableRows do not increment
      // omittedRowCount, while non-empty stray <tr><span>ok</span></tr> does.
      for (final String wrapped in <String>[
        '<table><tbody><tr><td>R1</td></tr><tr></tr><tr>   </tr>'
            '<tr><span> </span></tr><tr><td>R2</td></tr></tbody></table>\n',
        '<table><tr><td>R1</td></tr><tr></tr><tr>   </tr>'
            '<tr><span> </span></tr><tr><td>R2</td></tr></table>\n',
      ]) {
        final TableNode t =
            (engine.parse(wrapped, options: capOneRow).blocks.single
                        as HtmlBlockNode)
                    .resolvedBlocks
                    .single
                as TableNode;
        expect(t.rows, hasLength(1), reason: wrapped);
        expect(t.omittedRowCount, 1, reason: wrapped);
      }

      // HTML5 tree construction fosters a `<span>` met in a row before the
      // table, so its row is empty and only `R2` is omitted.
      final List<MarkdownBlockNode> strayBlocks =
          (engine
                      .parse(
                        '<table><tr><td>R1</td></tr>'
                        '<tr><span>stray</span></tr><tr><td>R2</td></tr></table>\n',
                        options: capOneRow,
                      )
                      .blocks
                      .single
                  as HtmlBlockNode)
              .resolvedBlocks;
      expect(strayBlocks, hasLength(2));
      expect(strayBlocks.first.toPlainText(), 'stray');
      expect((strayBlocks.last as TableNode).omittedRowCount, 1);

      // Omitted rows must not consume maxHtmlInlines budget.
      final HtmlBlockNode budgetBlock =
          engine
                  .parse(
                    '<table><tr><td>R1</td></tr>'
                    '<tr><td><b>O1</b><i>O2</i><u>O3</u></td></tr>'
                    '<tr><td>Omitted</td></tr></table>'
                    '<p>After</p>\n',
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(
                        maxHtmlTableRows: 1,
                        maxHtmlInlines: 2,
                      ),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(budgetBlock.resolvedBlocks, hasLength(2));
      final TableNode budgetTable = budgetBlock.resolvedBlocks[0] as TableNode;
      expect(budgetTable.omittedRowCount, 2);
      expect(budgetBlock.resolvedBlocks[1].toPlainText(), 'After');
    });

    // Mutation: replace `omittedRowCount: next._omittedRowCount` or
    // `node._omittedRowCount` with `0` in `reconcileBlockIds` /
    // `rebindBlockIdsWithAllocator` (`ast.dart:7669, 7681, 8131, 8143`) ->
    // reconciled or rebound `TableNode.omittedRowCount` drops to `0`.
    test('reconcileBlockIds and rebindBlockIdsWithAllocator preserve '
        'TableNode.omittedRowCount across frozen and shifted nodes', () {
      const MarkdownOptions opts = MarkdownOptions(
        resolveHtml: true,
        budgets: MarkdownBudgets(maxHtmlTableRows: 1),
      );
      const String tableSrc =
          '<table><tr><td>R1</td></tr><tr><td>R2</td></tr>'
          '<tr><td>R3</td></tr></table>\n';
      final MarkdownDocument doc1 = engine.parse(tableSrc, options: opts);
      final HtmlBlockNode html1 = doc1.blocks.single as HtmlBlockNode;
      final TableNode table1 = html1.resolvedBlocks.single as TableNode;
      expect(table1.omittedRowCount, 2);

      final MarkdownDocument doc2 = engine.parse(
        'Lead\n\n$tableSrc',
        options: opts,
      );
      final TableNode table2Frozen =
          (doc2.blocks[1] as HtmlBlockNode).resolvedBlocks.single as TableNode;
      expect(table2Frozen.omittedRowCount, 2);

      // 1. reconcileBlockIds on frozen TableNode (childOffsetDelta == 0).
      final MarkdownDocument recFrozen = reconcileBlockIds(
        MarkdownDocument(source: '', blocks: <MarkdownBlockNode>[table1]),
        MarkdownDocument(source: '', blocks: <MarkdownBlockNode>[table2Frozen]),
      );
      expect((recFrozen.blocks.single as TableNode).omittedRowCount, 2);

      // 2. reconcileBlockIds on shifted TableNode (childOffsetDelta != 0).
      final TableNode table1Shifted = table1.shiftSpan(4, 1);
      final MarkdownDocument recShifted = reconcileBlockIds(
        MarkdownDocument(source: '', blocks: <MarkdownBlockNode>[table1]),
        MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[table1Shifted],
        ),
      );
      expect((recShifted.blocks.single as TableNode).omittedRowCount, 2);

      // 3. rebindBlockIdsWithAllocator on frozen and shifted TableNode.
      final TableNode reboundFrozen =
          rebindBlockIdsWithAllocator(table1, (String _) => 'rebound-f')
              as TableNode;
      expect(reboundFrozen.omittedRowCount, 2);
      final TableNode reboundShifted =
          rebindBlockIdsWithAllocator(table1Shifted, (String _) => 'rebound-s')
              as TableNode;
      expect(reboundShifted.omittedRowCount, 2);

      // 4. rebindBlockIdsWithAllocator on pre-resolved HtmlBlockNode.
      final HtmlBlockNode reboundHtml =
          rebindBlockIdsWithAllocator(html1, (String _) => 'rebound-h')
              as HtmlBlockNode;
      expect(
        (reboundHtml.resolvedBlocks.single as TableNode).omittedRowCount,
        2,
      );
    });

    // Mutations:
    // (a) Delete the `_line` count after a comment, CDATA section or
    //     processing instruction in `_HtmlTokenizer.step` -> the trailing
    //     `<p>` span's `startLine` drops.
    // (b) End CDATA and processing instructions at their first `>` under the
    //     legacy profile -> `line2 ?>` and `line2]]>` are read as text beside
    //     the paragraph.
    // (c) Skip an unclosed CDATA section or processing instruction to its
    //     first `>` -> ` b` becomes a block's text.
    test('tracks line deltas across multi-line PI and CDATA blocks, and with '
        'resolveHtml off ends them at ?> and ]]> past a > and discards them '
        'unclosed at the end', () {
      const MarkdownOptions resolvedOpts = MarkdownOptions(resolveHtml: true);

      final HtmlBlockNode multiLinePi =
          engine
                  .parse(
                    '<div>\n<?pi line1\nline2\nline3 ?>\n<p>AfterPI</p>\n</div>\n',
                    options: resolvedOpts,
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      final AlignedBlockNode piDiv =
          multiLinePi.resolvedBlocks.single as AlignedBlockNode;
      final ParagraphNode afterPi = piDiv.children.single as ParagraphNode;
      expect(afterPi.toPlainText(), 'AfterPI');
      expect(afterPi.span.startLine, 5);

      final HtmlBlockNode multiLineCdata =
          engine
                  .parse(
                    '<div>\n<![CDATA[\nline1\nline2\n]]>\n<p>AfterCDATA</p>\n</div>\n',
                    options: resolvedOpts,
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      final AlignedBlockNode cdataDiv =
          multiLineCdata.resolvedBlocks.single as AlignedBlockNode;
      final ParagraphNode afterCdata =
          cdataDiv.children.single as ParagraphNode;
      expect(afterCdata.toPlainText(), 'AfterCDATA');
      expect(afterCdata.span.startLine, 6);

      final HtmlBlockNode legacyPiWithGt =
          engine
                  .parse(
                    '<div>\n<?pi line1 >\nline2 ?>\n<p>LegacyPI</p>\n</div>\n',
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(legacyPiWithGt.resolvedBlocks.single.toPlainText(), 'LegacyPI');

      final HtmlBlockNode legacyCdataWithGt =
          engine
                  .parse(
                    '<div>\n<![CDATA[line1 >\nline2]]>\n<p>LegacyCDATA</p>\n</div>\n',
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(
        legacyCdataWithGt.resolvedBlocks.single.toPlainText(),
        'LegacyCDATA',
      );

      final HtmlBlockNode unclosedPi =
          engine.parse('<?pi a > b').blocks.single as HtmlBlockNode;
      final ResolvedHtmlFragment unclosedPiFrag = resolveHtmlBlockFragment(
        unclosedPi,
      );
      expect(unclosedPiFrag.blocks, isEmpty);

      final HtmlBlockNode unclosedCdata =
          engine.parse('<![CDATA[a > b').blocks.single as HtmlBlockNode;
      final ResolvedHtmlFragment unclosedCdataFrag = resolveHtmlBlockFragment(
        unclosedCdata,
      );
      expect(unclosedCdataFrag.blocks, isEmpty);
    });

    // HTML5 tree construction fosters text and elements met in a table
    // before it: text after a column-capped cell and `section` wrappers
    // around a row leave the table, which holds its cells alone.
    // Mutations:
    // (a) Drop foster parenting from the tree builder -> the stray text
    //     stays in the row and merges onto the kept cell.
    // (b) Drop the block-depth bounds of `_convertBlockElement`,
    //     `_convertTable` and `walkTableChildren` -> the quoted table
    //     resolves under `maxHtmlBlockDepth: 9`.
    test('drops stray nodes after column-capped cells and bounds unlisted table '
        'wrapper recursion to maxHtmlBlockDepth', () {
      final List<MarkdownBlockNode> colCapped =
          (engine
                      .parse(
                        '<table><tr><td>C1</td><td>C2</td>StrayAfterCap</tr></table>\n',
                        options: const MarkdownOptions(
                          budgets: MarkdownBudgets(maxHtmlTableColumns: 1),
                        ),
                      )
                      .blocks
                      .single
                  as HtmlBlockNode)
              .resolvedBlocks;
      expect(colCapped, hasLength(2));
      expect(colCapped.first.toPlainText(), 'StrayAfterCap');
      final TableNode cappedTable = colCapped.last as TableNode;
      expect(cappedTable.rows.single, hasLength(1));
      expect(cappedTable.rows.single.single.toPlainText(), 'C1');

      final String deepWrapped =
          '${'<blockquote>' * 4}<table>${'<section>' * 4}'
          '<tr><td>Deep</td></tr>'
          '${'</section>' * 4}</table>${'</blockquote>' * 4}\n';
      final HtmlBlockNode cappedDepth =
          engine
                  .parse(
                    deepWrapped,
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlBlockDepth: 9),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(cappedDepth.resolvedBlocks, hasLength(1));
      expect(cappedDepth.resolvedBlocks.single.toPlainText(), 'Deep');

      // When maxHtmlBlockDepth leaves no room for table + tbody + tr + td
      // (4 + 3 >= 5), tree construction skips the table structure and flows
      // the text into the 4th blockquote without dropping it.
      final HtmlBlockNode pastRoomDepth =
          engine
                  .parse(
                    deepWrapped,
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlBlockDepth: 5),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(pastRoomDepth.resolvedBlocks, hasLength(1));
      MarkdownBlockNode innerMost = pastRoomDepth.resolvedBlocks.single;
      for (int i = 0; i < 4; i++) {
        expect(innerMost, isA<BlockQuoteNode>());
        innerMost = (innerMost as BlockQuoteNode).children.single;
      }
      expect(innerMost, isA<ParagraphNode>());
      expect(innerMost.toPlainText(), 'Deep');

      final HtmlBlockNode allowedDepth =
          engine
                  .parse(
                    deepWrapped,
                    options: const MarkdownOptions(
                      budgets: MarkdownBudgets(maxHtmlBlockDepth: 12),
                    ),
                  )
                  .blocks
                  .single
              as HtmlBlockNode;
      expect(allowedDepth.resolvedBlocks, hasLength(1));
      expect(allowedDepth.resolvedBlocks.single.toPlainText(), 'Deep');
    });
  });
}
