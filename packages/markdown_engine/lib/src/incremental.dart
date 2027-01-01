import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart';
import 'block_parser.dart';
import 'budgets.dart';
import 'debug_counters.dart';
import 'document.dart';
import 'engine.dart';
import 'entities.dart' show githubControlSiteAfterEdit;
import 'html_fold.dart'
    show
        HtmlRefold,
        HtmlRunIndex,
        blockHoldsRawHtml,
        footnotesOfSectionIn,
        refoldMarkdownLayer,
        writeBackFoldBlocks;
import 'inline_parser.dart';
import 'link_definitions.dart';
import 'options.dart';
import 'reconcile.dart';
import 'unicode.dart';

/// Maximum normalized UTF-16 distance between enclosing resumable boundaries
/// for which [IncrementalMarkdownParser.plan] recommends a synchronous
/// [MarkdownReparsePlan.incremental] update rather than isolate offload.
const int _maxPlanBoundedDistance = 4096;

final Expando<Int32List> _crlfIndexCache = Expando<Int32List>('crlfLfIndex');

final List<String> _precomputedIncPrefixes = List<String>.generate(
  64,
  (int i) => 'inc$i-',
  growable: false,
);

/// Routing decision returned by [IncrementalMarkdownParser.plan].
///
/// Estimates whether an edit to a [MarkdownDocument] lies within a small
/// bounded window between recorded resumable boundaries ([incremental]) or
/// warrants scheduling a background full reparse ([full]).
/// [IncrementalMarkdownParser.parseIncremental] produces a full-parity
/// [MarkdownDocument] for every [MarkdownReparsePlan] verdict.
enum MarkdownReparsePlan {
  /// The edit lies within a bounded distance between recorded resumable
  /// boundaries so synchronous incremental parsing is expected to do minimal
  /// work.
  incremental,

  /// The edit spans a wide region, lacks recorded resumable boundaries, has
  /// footnotes, or touches link reference or abbreviation definitions, making
  /// an isolate full parse (followed by [reconcileBlockIds]) preferable.
  full,
}

/// Half-open UTF-16 edit coordinates describing a single replacement from
/// `[startOffset, oldEndOffset)` in the previous source to
/// `[startOffset, newEndOffset)` in the updated source.
@immutable
final class MarkdownTextEdit {
  /// Creates a [MarkdownTextEdit] from half-open UTF-16 range endpoints.
  const MarkdownTextEdit({
    required this.startOffset,
    required this.oldEndOffset,
    required this.newEndOffset,
  }) : assert(startOffset >= 0, 'startOffset must be non-negative'),
       assert(
         oldEndOffset >= startOffset,
         'oldEndOffset must be >= startOffset',
       ),
       assert(
         newEndOffset >= startOffset,
         'newEndOffset must be >= startOffset',
       );

  /// Creates a [MarkdownTextEdit] from [startOffset], [deletedLength], and
  /// [insertedLength].
  const MarkdownTextEdit.lengths({
    required this.startOffset,
    int deletedLength = 0,
    int insertedLength = 0,
  }) : assert(startOffset >= 0, 'startOffset must be non-negative'),
       assert(deletedLength >= 0, 'deletedLength must be non-negative'),
       assert(insertedLength >= 0, 'insertedLength must be non-negative'),
       oldEndOffset = startOffset + deletedLength,
       newEndOffset = startOffset + insertedLength;

  /// UTF-16 start offset of the edit in both old and new source strings.
  final int startOffset;

  /// Exclusive UTF-16 end offset of the replaced range in the old source.
  final int oldEndOffset;

  /// Exclusive UTF-16 end offset of the inserted range in the new source.
  final int newEndOffset;

  /// Number of UTF-16 code units removed from the old source.
  int get deletedLength => oldEndOffset - startOffset;

  /// Number of UTF-16 code units inserted into the new source.
  int get insertedLength => newEndOffset - startOffset;

  /// Net UTF-16 length change (`insertedLength - deletedLength`).
  int get delta => newEndOffset - oldEndOffset;

  /// Whether both [deletedLength] and [insertedLength] are zero.
  bool get isNoOp => startOffset == oldEndOffset && startOffset == newEndOffset;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownTextEdit &&
          startOffset == other.startOffset &&
          oldEndOffset == other.oldEndOffset &&
          newEndOffset == other.newEndOffset;

  @override
  int get hashCode => Object.hash(startOffset, oldEndOffset, newEndOffset);

  @override
  String toString() =>
      'MarkdownTextEdit(start: $startOffset, oldEnd: $oldEndOffset, '
      'newEnd: $newEndOffset)';
}

/// Result returned by [IncrementalMarkdownParser.parseIncremental], reporting
/// the resulting [MarkdownDocument] and block reuse telemetry.
@immutable
final class IncrementalParseResult {
  /// Creates an [IncrementalParseResult].
  const IncrementalParseResult({
    required this.document,
    required this.reusedBlockCount,
    required this.reparsedBlockCount,
  }) : _fellBackToFullParse = false;

  const IncrementalParseResult._({
    required this.document,
    required this.reusedBlockCount,
    required this.reparsedBlockCount,
    required bool fellBackToFullParse,
  }) : _fellBackToFullParse = fellBackToFullParse;

  /// Resulting parsed document.
  final MarkdownDocument document;

  /// Number of unchanged top-level AST blocks reused with preserved `blockId`s.
  final int reusedBlockCount;

  /// Number of newly parsed top-level AST blocks in this update.
  final int reparsedBlockCount;

  final bool _fellBackToFullParse;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IncrementalParseResult &&
          document == other.document &&
          reusedBlockCount == other.reusedBlockCount &&
          reparsedBlockCount == other.reparsedBlockCount;

  @override
  int get hashCode =>
      Object.hash(document, reusedBlockCount, reparsedBlockCount);

  @override
  String toString() =>
      'IncrementalParseResult(blocks: ${document.blocks.length}, '
      'reused: $reusedBlockCount, reparsed: $reparsedBlockCount)';
}

/// Returns whether [result] was produced by falling back to a full document
/// parse inside [IncrementalMarkdownParser.parseIncremental].
@visibleForTesting
bool fellBackToFullParse(IncrementalParseResult result) =>
    result._fellBackToFullParse;

/// Incremental Markdown parser that resumes at the last idle boundary recorded
/// by the block parser at or before an edit, reparses forward until an idle
/// boundary in the new parse aligns with an idle boundary of the previous
/// document, and splices unchanged prefix and suffix AST blocks.
final class IncrementalMarkdownParser {
  /// Creates an [IncrementalMarkdownParser].
  const IncrementalMarkdownParser({this.engine = const MarkdownEngine()});

  /// Underlying [MarkdownEngine] used for full-document parses when needed.
  final MarkdownEngine engine;

  /// Estimates from recorded resumable boundaries whether updating [previous]
  /// to [newSource] is bounded ([MarkdownReparsePlan.incremental]) or better
  /// routed to a full document parse ([MarkdownReparsePlan.full]), without
  /// running block or inline parsing.
  ///
  /// Returns [MarkdownReparsePlan.incremental] when [previous] carries
  /// block-parser-recorded resumable boundaries, has matching [options], has
  /// no footnotes (`previous.footnotes.isEmpty`), stays within
  /// [MarkdownBudgets], and the edit lies between two resumable boundaries (or
  /// between a non-zero prefix boundary and end-of-document) spanning at most
  /// `4096` normalized UTF-16 code units with at least one reusable block
  /// outside the window and no `[...]:` definition sequence in either the old
  /// or new window. Documents with link reference definitions or abbreviations
  /// stay [MarkdownReparsePlan.incremental] when neither window contains a
  /// definition token. Returns [MarkdownReparsePlan.full] otherwise.
  ///
  /// [parseIncremental] produces a correct, full-parity [MarkdownDocument] for
  /// every [MarkdownReparsePlan] answer.
  MarkdownReparsePlan plan(
    MarkdownDocument? previous,
    String newSource, {
    MarkdownTextEdit? edit,
    MarkdownOptions? options,
  }) {
    final MarkdownOptions effective =
        options ?? previous?.options ?? engine.defaultOptions;
    if (previous == null ||
        newSource.isEmpty ||
        newSource.length > effective.maxInputLength ||
        previous.options != effective) {
      return MarkdownReparsePlan.full;
    }
    final String? eagerPrev = eagerDocumentSource(previous);
    if (eagerPrev != null && identical(eagerPrev, newSource)) {
      return MarkdownReparsePlan.incremental;
    }
    if (previous.footnotes.isNotEmpty) {
      return MarkdownReparsePlan.full;
    }
    final ResumableBoundaryTable? prevBoundaries = cachedResumableBoundaries(
      previous,
    );
    final List<MarkdownBlockNode> prevBlocks = rawDocumentBlocks(previous);
    if (prevBoundaries == null ||
        prevBoundaries.isEmpty ||
        prevBlocks.isEmpty) {
      return MarkdownReparsePlan.full;
    }

    final _EditWindow win = _resolveEditWindow(
      prevDoc: previous,
      newSource: newSource,
      editStartOffset: edit?.startOffset,
      editOldEndOffset: edit?.oldEndOffset,
      editNewEndOffset: edit?.newEndOffset,
      materializeNewNorm: false,
    );
    if (win.isNoOp ||
        (win.normStart == win.normOldEnd && win.normStart == win.normNewEnd)) {
      return MarkdownReparsePlan.incremental;
    }

    final MarkdownBudgets budgets = effective.effectiveBudgets;
    final int prevBlockCount = documentTotalBlockCount(previous);
    if (hasDocumentHitBudget(previous) ||
        !_withinPlanBudgets(win.normNewLength, prevBlockCount, budgets)) {
      return MarkdownReparsePlan.full;
    }

    final int boundaryCount = prevBoundaries.length;
    final int mStart = prevBoundaries.lastAtOrBefore(win.normStart);
    final int startBoundary = prevBoundaries.offsetAt(mStart);
    final int prefixBlockCount = prevBoundaries.blockIndexAt(mStart);

    int mEnd = prevBoundaries.firstAtOrAfter(mStart, win.normOldEnd);
    while (mEnd < boundaryCount &&
        !_isPrecededByBlankLine(
          win,
          prevBoundaries.offsetAt(mEnd) + win.offsetDelta,
        )) {
      mEnd++;
    }

    if (mEnd < boundaryCount) {
      final int endBoundary = prevBoundaries.offsetAt(mEnd);
      final int endBlockIndex = prevBoundaries.blockIndexAt(mEnd);
      final int reparseDistance =
          (endBoundary - startBoundary) + win.offsetDelta;
      final bool hasReusableOutside =
          prefixBlockCount > 0 || endBlockIndex < prevBlocks.length;
      if (!hasReusableOutside ||
          reparseDistance > _maxPlanBoundedDistance ||
          prevBlockCount + reparseDistance * 2 >= budgets.maxBlocks) {
        return MarkdownReparsePlan.full;
      }
      if (mightContainDefinitionInRange(
            win.oldNorm,
            startBoundary,
            endBoundary,
          ) ||
          win.newRangeMightContainDefinition(
            startBoundary,
            startBoundary + reparseDistance,
          )) {
        return MarkdownReparsePlan.full;
      }
      return MarkdownReparsePlan.incremental;
    }

    final int tailDistance = win.normNewLength - startBoundary;
    if (prefixBlockCount <= 0 ||
        tailDistance > _maxPlanBoundedDistance ||
        prevBlockCount + tailDistance * 2 >= budgets.maxBlocks) {
      return MarkdownReparsePlan.full;
    }
    if (mightContainDefinitionInRange(
          win.oldNorm,
          startBoundary,
          win.oldNorm.length,
        ) ||
        win.newRangeMightContainDefinition(startBoundary, win.normNewLength)) {
      return MarkdownReparsePlan.full;
    }
    return MarkdownReparsePlan.incremental;
  }

  /// Incrementally parses [newSource] against [previousDocument] (or
  /// [previousResult]).
  ///
  /// Resumes at the last recorded resumable boundary at or before the edit,
  /// reparses forward until an idle boundary in the updated parse aligns (after
  /// the edit shift) with a recorded resumable boundary of the prior document
  /// (or completes to end-of-document when unclosed constructs extend to EOF),
  /// resolves the dirty window against [MarkdownDocument.linkDefinitions] and
  /// [MarkdownDocument.abbreviations], reconciles multi-block or [ListNode]
  /// dirty windows, gives an edited block of the same type between unchanged
  /// neighbours its previous [MarkdownBlockNode.blockId] with a new
  /// [MarkdownBlockNode.contentIdentity] (so caches built from block content
  /// key on both), and splices unchanged prefix and suffix blocks and boundary
  /// segments. Falls back to a window-aware full document parse that carries
  /// outside-window [MarkdownBlockNode.blockId] and
  /// [MarkdownBlockNode.contentIdentity] values at parse time and reconciles
  /// inside-window blocks and footnotes (or runs [MarkdownEngine.parse] and
  /// [reconcileBlockIds] when options change or recorded boundaries are absent)
  /// whenever footnotes are present, a definition might lie in either dirty
  /// window, or document-wide [MarkdownBudgets] limits are reached,
  /// guaranteeing exact parity with [MarkdownEngine.parse] for every input and
  /// every [plan] verdict.
  ///
  /// Callers may supply edit bounds via [edit] or via [editStartOffset],
  /// [editOldEndOffset], and [editNewEndOffset]; when [edit] is provided, its
  /// coordinates populate any omitted offset parameters.
  IncrementalParseResult parseIncremental(
    String newSource, {
    MarkdownDocument? previousDocument,
    IncrementalParseResult? previousResult,
    MarkdownTextEdit? edit,
    int? editStartOffset,
    int? editOldEndOffset,
    int? editNewEndOffset,
    MarkdownOptions? options,
  }) {
    final MarkdownDocument? prevDoc =
        previousDocument ?? previousResult?.document;
    final MarkdownOptions effective =
        options ?? prevDoc?.options ?? engine.defaultOptions;

    if (newSource.length > effective.maxInputLength) {
      throw RangeError.value(
        newSource.length,
        'newSource.length',
        'Input exceeds maxInputLength (${effective.maxInputLength}).',
      );
    }

    if (prevDoc == null) {
      final MarkdownDocument full = engine.parse(newSource, options: effective);
      return IncrementalParseResult._(
        document: full,
        reusedBlockCount: 0,
        reparsedBlockCount: full.blocks.length,
        fellBackToFullParse: true,
      );
    }

    if (newSource.isEmpty || prevDoc.options != effective) {
      return _fullReparseUnwindowed(newSource, effective, prevDoc: prevDoc);
    }

    final List<MarkdownBlockNode> prevBlocks = rawDocumentBlocks(prevDoc);
    final String? eagerPrev = eagerDocumentSource(prevDoc);
    if (eagerPrev != null &&
        identical(eagerPrev, newSource) &&
        cachedNormalizedSource(prevDoc) != null) {
      return IncrementalParseResult(
        document: prevDoc,
        reusedBlockCount: prevBlocks.length,
        reparsedBlockCount: 0,
      );
    }

    final ResumableBoundaryTable? prevBoundaries = cachedResumableBoundaries(
      prevDoc,
    );
    if (prevBoundaries == null) {
      return _fullReparseUnwindowed(newSource, effective, prevDoc: prevDoc);
    }

    final int? reqStart = editStartOffset ?? edit?.startOffset;
    final int? reqOldEnd = editOldEndOffset ?? edit?.oldEndOffset;
    final int? reqNewEnd = editNewEndOffset ?? edit?.newEndOffset;

    final _EditWindow win = _resolveEditWindow(
      prevDoc: prevDoc,
      newSource: newSource,
      editStartOffset: reqStart,
      editOldEndOffset: reqOldEnd,
      editNewEndOffset: reqNewEnd,
      materializeNewNorm: true,
    );
    if (win.isNoOp) {
      if (eagerPrev != null && cachedNormalizedSource(prevDoc) != null) {
        return IncrementalParseResult(
          document: prevDoc,
          reusedBlockCount: prevBlocks.length,
          reparsedBlockCount: 0,
        );
      }
      return IncrementalParseResult(
        document: _rewrapUnchangedDocument(
          prevDoc: prevDoc,
          newSource: newSource,
          effective: effective,
          prevBlocks: prevBlocks,
          newNorm: win.oldNorm,
          prevBoundaries: prevBoundaries,
        ),
        reusedBlockCount: prevBlocks.length,
        reparsedBlockCount: 0,
      );
    }
    final String oldNorm = win.oldNorm;
    final String newNorm = win.newNorm!;
    final int normStart = win.normStart;
    final int normOldEnd = win.normOldEnd;
    final int normNewEnd = win.normNewEnd;
    if (normStart == normOldEnd && normStart == normNewEnd) {
      return IncrementalParseResult(
        document: _rewrapUnchangedDocument(
          prevDoc: prevDoc,
          newSource: newSource,
          effective: effective,
          prevBlocks: prevBlocks,
          newNorm: newNorm,
          prevBoundaries: prevBoundaries,
        ),
        reusedBlockCount: prevBlocks.length,
        reparsedBlockCount: 0,
      );
    }

    if (prevDoc.footnotes.isNotEmpty ||
        hasDocumentHitBudget(prevDoc) ||
        prevBoundaries.isEmpty ||
        prevBlocks.isEmpty) {
      return _fullReparseWithWindow(
        newSource,
        effective,
        prevDoc: prevDoc,
        win: win,
      );
    }

    final MarkdownBudgets budgets = effective.effectiveBudgets;
    final int prevBlockCount = documentTotalBlockCount(prevDoc);
    final int prevExpandedBytes = documentExpandedOutputBytes(prevDoc);
    final int prevTokenCount = documentInlineTokenCount(prevDoc);
    if (prevBlockCount >= budgets.maxBlocks ||
        prevTokenCount >= budgets.maxTokens ||
        prevExpandedBytes > budgets.maxOutputBytes) {
      return _fullReparseWithWindow(
        newSource,
        effective,
        prevDoc: prevDoc,
        win: win,
      );
    }

    // The block parser splices the Markdown layer; under `resolveHtml` the
    // fold layer is refolded from it below.
    final List<MarkdownBlockNode> prevLayer = documentMarkdownLayer(prevDoc);
    final HtmlRunIndex prevRunIndex = documentRunIndex(prevDoc);
    final int mStart = prevBoundaries.lastAtOrBefore(normStart);
    final int resumeOffset = prevBoundaries.offsetAt(mStart);
    final int resumeLine = prevBoundaries.lineAt(mStart);
    final int prefixCount = prevBoundaries.blockIndexAt(mStart);

    // Each side's scan state is kept so the post-convergence check below
    // resumes from it instead of scanning the same characters again.
    final int oldScan = definitionScanState(oldNorm, resumeOffset, normOldEnd);
    final int newScan = oldScan == definitionScanFound
        ? definitionScanNone
        : definitionScanState(newNorm, resumeOffset, normNewEnd);
    if (oldScan == definitionScanFound || newScan == definitionScanFound) {
      return _fullReparseWithWindow(
        newSource,
        effective,
        prevDoc: prevDoc,
        win: win,
      );
    }

    final int baseGen = maxIdGenerationInDoc(prevDoc);
    int nextIdGen = baseGen + 1;
    final String dirtyIdPrefix =
        nextIdGen >= 0 && nextIdGen < _precomputedIncPrefixes.length
        ? _precomputedIncPrefixes[nextIdGen]
        : 'inc$nextIdGen-';
    final int offsetDelta = normNewEnd - normOldEnd;
    // The dirty parse's first block replaces the previous block at the
    // resume boundary, so it is parsed under that block's id: a changed block
    // of the same kind then keeps its id without a copy.
    final String? windowBlockId = prefixCount < prevLayer.length
        ? prevLayer[prefixCount].blockId
        : null;

    // The edit leaves every control site outside it in place, so the new
    // document's site is read near the edit alone.
    final int controlSite = effective.resolveHtml
        ? githubControlSiteAfterEdit(
            newText: newNorm,
            editStart: normStart,
            oldEnd: normOldEnd,
            newEnd: normNewEnd,
            oldSite: documentGithubControlSite(prevDoc),
          )
        : 0;
    final IncrementalBlockConvergenceResult conv = parseBlocksWithConvergence(
      newNorm: newNorm,
      options: effective,
      resumeOffset: resumeOffset,
      resumeLine: resumeLine,
      minConvergeNewOffset: normNewEnd,
      offsetDelta: offsetDelta,
      prevBoundaries: prevBoundaries,
      idPrefix: dirtyIdPrefix,
      firstBlockId: windowBlockId,
      githubControlSite: controlSite,
    );
    final Phase1Result dirtyPhase1 = conv.phase1;

    final int suffixStartIdx = conv.converged
        ? conv.convergedOldBlockIndex
        : prevLayer.length;
    final int suffixCount = prevLayer.length - suffixStartIdx;
    final int dirtyOldEnd = conv.converged
        ? conv.convergedOldOffset
        : oldNorm.length;
    final int dirtyNewEnd = conv.converged
        ? conv.convergedNewOffset
        : newNorm.length;

    // The replaced blocks' budget use is the difference between the records
    // at the resume boundary and at the convergence boundary (or the
    // document's end), so each total stays exact across edits.
    final int replacedEnd = conv.converged
        ? conv.convergedOldBoundaryIndex
        : -1;
    final int nextBlockCount =
        prevBlockCount -
        (replacedEnd < 0
            ? prevBlockCount
            : prevBoundaries.blocksBeforeAt(replacedEnd)) +
        prevBoundaries.blocksBeforeAt(mStart) +
        dirtyPhase1.totalBlockCount;
    if (dirtyPhase1.budgetExceeded ||
        dirtyPhase1.linkDefinitions.isNotEmpty ||
        dirtyPhase1.footnoteDefinitions.isNotEmpty ||
        dirtyPhase1.abbreviations.isNotEmpty ||
        nextBlockCount >= budgets.maxBlocks ||
        (dirtyOldEnd > normOldEnd &&
            resumeDefinitionScan(
                  oldNorm,
                  resumeOffset,
                  normOldEnd,
                  dirtyOldEnd,
                  oldScan,
                ) ==
                definitionScanFound) ||
        (dirtyNewEnd > normNewEnd &&
            resumeDefinitionScan(
                  newNorm,
                  resumeOffset,
                  normNewEnd,
                  dirtyNewEnd,
                  newScan,
                ) ==
                definitionScanFound)) {
      return _fullReparseWithWindow(
        newSource,
        effective,
        prevDoc: prevDoc,
        win: win,
      );
    }

    final Phase2Result dirtyPhase2 = parseInlines(
      dirtyPhase1,
      effective,
      linkDefinitionsOverride: prevDoc.linkDefinitions.isEmpty
          ? null
          : linkDefinitionsForLookup(prevDoc.linkDefinitions),
      abbreviationsOverride: prevDoc.abbreviations.isEmpty
          ? null
          : prevDoc.abbreviations,
    );
    final int nextExpandedBytes =
        prevExpandedBytes -
        (replacedEnd < 0
            ? prevExpandedBytes
            : prevBoundaries.expandedBytesBeforeAt(replacedEnd)) +
        prevBoundaries.expandedBytesBeforeAt(mStart) +
        dirtyPhase2.expandedOutputBytes;
    final int nextTokenCount =
        prevTokenCount -
        (replacedEnd < 0
            ? prevTokenCount
            : prevBoundaries.tokensBeforeAt(replacedEnd)) +
        prevBoundaries.tokensBeforeAt(mStart) +
        dirtyPhase2.totalTokens;
    if (dirtyPhase2.budgetTruncated ||
        nextExpandedBytes > budgets.maxOutputBytes ||
        nextTokenCount >= budgets.maxTokens) {
      return _fullReparseWithWindow(
        newSource,
        effective,
        prevDoc: prevDoc,
        win: win,
      );
    }
    // The window is resolved as a range of the document, which is not
    // folded alone; its Markdown layer is what the splice takes.
    List<MarkdownBlockNode> dirtyBlocks = dirtyPhase2.markdownLayer;

    final int lineDelta = conv.converged
        ? (conv.convergedNewLine - conv.convergedOldLine)
        : 0;

    final int oldMiddleLen = suffixStartIdx - prefixCount;
    if (dirtyBlocks.isNotEmpty && (oldMiddleLen > 0 || windowBlockId != null)) {
      final ({List<MarkdownBlockNode> blocks, int nextIdGen}) resolved =
          _resolveDirtyWindow(
            prevBlocks: prevLayer,
            prevStart: prefixCount,
            prevEnd: suffixStartIdx,
            dirtyBlocks: dirtyBlocks,
            edit: (oldEnd: normOldEnd, offsetDelta: offsetDelta),
            baseGen: baseGen,
            windowBlockId: windowBlockId,
            dirtyIdPrefix: dirtyIdPrefix,
          );
      dirtyBlocks = resolved.blocks;
      nextIdGen = resolved.nextIdGen;
    } else if (dirtyBlocks.isEmpty) {
      nextIdGen = baseGen;
    }

    final int dirtyCount = dirtyBlocks.length;
    final int totalLen = prefixCount + dirtyCount + suffixCount;
    final List<MarkdownBlockNode> combined;
    if (totalLen == 0) {
      combined = const <MarkdownBlockNode>[];
    } else {
      final MarkdownBlockNode sentinel = prefixCount > 0
          ? prevLayer[0]
          : (dirtyCount > 0 ? dirtyBlocks[0] : prevLayer[suffixStartIdx]);
      final List<MarkdownBlockNode> fixed = List<MarkdownBlockNode>.filled(
        totalLen,
        sentinel,
        growable: false,
      );
      for (int i = 0; i < prefixCount; i++) {
        fixed[i] = prevLayer[i];
      }
      for (int i = 0; i < dirtyCount; i++) {
        fixed[prefixCount + i] = dirtyBlocks[i];
      }
      final int suffixDest = prefixCount + dirtyCount;
      for (int i = 0; i < suffixCount; i++) {
        fixed[suffixDest + i] = prevLayer[suffixStartIdx + i].shiftSpan(
          offsetDelta,
          lineDelta,
        );
      }
      combined = fixed;
    }

    // The fold layer: the Markdown layer itself when no run forms on either
    // side of the edit; otherwise refolded from the previous fold around
    // the edit, its window's ids paired with the previous fold's.
    List<MarkdownBlockNode> layer = combined;
    HtmlRunIndex runIndex = HtmlRunIndex.empty;
    List<MarkdownBlockNode> foldBlocks = combined;
    int foldStart = prefixCount;
    int prevFoldEnd = suffixStartIdx;
    int foldEnd = prefixCount + dirtyCount;
    final List<bool>? dirtyBits = dirtyPhase2.holdsRawHtml;
    // The children each container the fold window's reconcile rebuilt
    // shares with its previous one, which the heading check passes over.
    // `null` when no fold ran, and the window is the parsed blocks alone.
    Map<List<MarkdownBlockNode>, SharedChildEnds>? sharedEnds;
    bool absorbsHeadings = false;
    if (effective.resolveHtml &&
        (!prevRunIndex.isEmpty || (dirtyBits?.contains(true) ?? false))) {
      sharedEnds = Map<List<MarkdownBlockNode>, SharedChildEnds>.identity();
      int nextFoldId = 0;
      final HtmlRefold refold = refoldMarkdownLayer(
        combined,
        options: effective,
        source: newNorm,
        holdsRawHtml: (int index) {
          final int at = index - prefixCount;
          return at >= 0 && at < dirtyCount && dirtyBits != null
              ? at < dirtyBits.length && dirtyBits[at]
              : blockHoldsRawHtml(combined[index]);
        },
        nextId: () => '${dirtyIdPrefix}fold-${nextFoldId++}',
        controlFree: controlSite < 0,
        previousBlocks: prevBlocks,
        previousMarkdownLayer: prevLayer,
        previousRunIndex: prevRunIndex,
        editIndex: prefixCount,
        convergeIndex: prefixCount + dirtyCount,
        indexShift: dirtyCount - oldMiddleLen,
        offsetDelta: offsetDelta,
        lineDelta: lineDelta,
      );
      runIndex = refold.runIndex;
      absorbsHeadings = refold.absorbsHeadings;
      foldStart = refold.foldStart;
      prevFoldEnd = refold.previousFoldEnd;
      foldEnd = refold.foldEnd;
      if (nextFoldId > 0 && nextIdGen <= baseGen) {
        nextIdGen = baseGen + 1;
      }
      if (runIndex.isEmpty && prevRunIndex.isEmpty) {
        foldBlocks = combined;
      } else {
        final List<MarkdownBlockNode> window = refold.blocks.sublist(
          foldStart,
          foldEnd,
        );
        final ({List<MarkdownBlockNode> blocks, int nextIdGen}) paired =
            window.isEmpty
            ? (blocks: window, nextIdGen: nextIdGen)
            : reconcileBlockSlice(
                prevBlocks: prevBlocks,
                prevStart: foldStart,
                prevEnd: prevFoldEnd,
                nextBlocks: window,
                initialMaxGen: nextIdGen,
                edit: (oldEnd: normOldEnd, offsetDelta: offsetDelta),
                // The previous document's ids are of generations up to
                // [baseGen], and this edit's of [baseGen] + 1.
                generationsBelow: nextIdGen > baseGen,
                sharedEnds: sharedEnds,
                knownEnds: refold.childEnds,
              );
        if (paired.nextIdGen > nextIdGen) {
          nextIdGen = paired.nextIdGen;
        }
        foldBlocks = identical(paired.blocks, window)
            ? refold.blocks
            : <MarkdownBlockNode>[
                ...refold.blocks.take(foldStart),
                ...paired.blocks,
                ...refold.blocks.skip(foldEnd),
              ];
        if (!runIndex.isEmpty) {
          // The reconciled fold nodes outside every run stand for their
          // Markdown-layer blocks, which the next edit splices.
          layer = writeBackFoldBlocks(combined, runIndex, foldBlocks);
        }
      }
    }

    // The fold window's blocks the edit left as they were, at its ends and
    // inside a container it rebuilt, hold the headings they held; a window
    // no fold widened is searched whole.
    final bool headingsChanged =
        absorbsHeadings ||
        (sharedEnds == null
            ? _rangeHoldsHeading(prevBlocks, foldStart, prevFoldEnd) ||
                  _rangeHoldsHeading(foldBlocks, foldStart, foldEnd)
            : windowHeadingsDiffer(
                prevBlocks,
                foldStart,
                prevFoldEnd,
                foldBlocks,
                foldStart,
                foldEnd,
                move: (
                  oldEnd: dirtyOldEnd,
                  offsetDelta: offsetDelta,
                  lineDelta: lineDelta,
                ),
                sharedEnds: sharedEnds,
              ));

    final List<MarkdownBlockNode> finalBlocks;
    final List<MarkdownOutlineItem>? outline;
    if (!headingsChanged) {
      finalBlocks = wrapFixedUnmodifiableList(foldBlocks);
      outline = hasResolvedDocumentOutline(prevDoc)
          ? _shiftUnchangedOutline(
              rawDocumentOutline(prevDoc),
              dirtyOldEnd: dirtyOldEnd,
              offsetDelta: offsetDelta,
              lineDelta: lineDelta,
            )
          : null;
    } else if (effective.headingSlugs) {
      final ({
        List<MarkdownBlockNode> blocks,
        List<MarkdownOutlineItem> outline,
      })
      rebuilt = recomputeSlugsAndOutline(foldBlocks, effective);
      finalBlocks = rebuilt.blocks;
      outline = hasResolvedDocumentOutline(prevDoc) ? rebuilt.outline : null;
    } else {
      finalBlocks = wrapFixedUnmodifiableList(foldBlocks);
      outline = hasResolvedDocumentOutline(prevDoc)
          ? collectOutlineFromBlocks(finalBlocks, options: effective)
          : null;
    }

    final List<String>? remoteImages;
    if (!hasResolvedDocumentRemoteImages(prevDoc)) {
      remoteImages = null;
    } else {
      final List<String> prevRemoteImages = rawDocumentRemoteImages(prevDoc);
      final List<String> dirtyImages = collectRemoteImagesFromBlockRange(
        finalBlocks,
        foldStart,
        foldEnd,
        options: effective,
      );
      if (prevRemoteImages.isEmpty && dirtyImages.isEmpty) {
        remoteImages = const <String>[];
      } else {
        final List<String> oldMiddleImages = prevFoldEnd > foldStart
            ? collectRemoteImagesFromBlockRange(
                prevBlocks,
                foldStart,
                prevFoldEnd,
                options: effective,
              )
            : const <String>[];
        remoteImages = _stringListEquals(oldMiddleImages, dirtyImages)
            ? prevRemoteImages
            : freezeFreshList(
                collectRemoteImagesFromBlocks(finalBlocks, options: effective),
              );
      }
    }

    final ResumableBoundaryTable nextBoundaries = prevBoundaries.splice(
      prefixBoundaryCount: mStart,
      prefixBlockCount: prefixCount,
      dirtyBlockCount: dirtyCount,
      conv: conv,
      offsetDelta: offsetDelta,
      lineDelta: lineDelta,
      dirtyBlocks: dirtyPhase1.totalBlockCount,
      dirtyTokens: dirtyPhase2.totalTokens,
      dirtyBytes: dirtyPhase2.expandedOutputBytes,
    );

    final MarkdownFrontmatter? nextFrontmatter = resumeOffset == 0
        ? dirtyPhase1.frontmatter?.frontmatter
        : prevDoc.frontmatter;
    final Map<String, MarkdownLinkDefinition> prevLinkDefinitions =
        prevDoc.linkDefinitions;
    final Map<String, MarkdownLinkDefinition> nextLinkDefinitions =
        prevLinkDefinitions is LinkDefinitionMap
        ? prevLinkDefinitions.shiftSuffix(dirtyOldEnd, offsetDelta, lineDelta)
        : LinkDefinitionMap.shiftPlainMap(
            prevLinkDefinitions,
            dirtyOldEnd: dirtyOldEnd,
            offsetDelta: offsetDelta,
            lineDelta: lineDelta,
          );

    final List<MarkdownFootnoteReference> prevUndefined =
        rawDocumentUndefinedFootnotes(prevDoc);
    final List<MarkdownFootnoteReference> dirtyUndefined =
        dirtyPhase2.undefinedFootnoteReferences;
    final List<MarkdownFootnoteReference> nextUndefined =
        (prevUndefined.isEmpty && dirtyUndefined.isEmpty)
        ? const <MarkdownFootnoteReference>[]
        : _spliceUndefinedFootnotes(
            prevUndefined,
            dirtyUndefined,
            resumeOffset: resumeOffset,
            dirtyOldEnd: dirtyOldEnd,
            offsetDelta: offsetDelta,
            lineDelta: lineDelta,
          );

    final MarkdownDocument resultDoc = createFrozenDocument(
      source: newSource,
      options: effective,
      blocks: finalBlocks,
      frontmatter: nextFrontmatter,
      outline: outline,
      footnotes: prevDoc.footnotes,
      undefinedFootnoteReferences: nextUndefined,
      remoteImageAddresses: remoteImages,
      linkDefinitions: nextLinkDefinitions,
      abbreviations: prevDoc.abbreviations,
      normalizedSource: newNorm,
      idGeneration: nextIdGen,
      githubControlSite: controlSite,
      resumableBoundaries: nextBoundaries,
      budgetHit: false,
      totalBlockCount: nextBlockCount,
      expandedOutputBytes: nextExpandedBytes,
      inlineTokenCount: nextTokenCount,
      // Every edit that can reach the block budget takes the full parse.
      omittedFrom: null,
      markdownLayer: layer,
      runIndex: runIndex,
    );

    return IncrementalParseResult._(
      document: resultDoc,
      reusedBlockCount: prefixCount + suffixCount,
      reparsedBlockCount: dirtyCount,
      fellBackToFullParse: false,
    );
  }

  IncrementalParseResult _fullReparseUnwindowed(
    String newSource,
    MarkdownOptions effective, {
    required MarkdownDocument prevDoc,
  }) {
    final MarkdownDocument full = engine.parse(newSource, options: effective);
    if (newSource.isEmpty) {
      final int prevGen = maxIdGenerationInDoc(prevDoc);
      final MarkdownDocument emptyDoc =
          prevGen > 0 || cachedIdGeneration(prevDoc) != null
          ? replaceDocumentBlocks(
              full,
              blocks: emptyFrozenBlockList,
              idGeneration: prevGen,
            )
          : full;
      return IncrementalParseResult._(
        document: emptyDoc,
        reusedBlockCount: 0,
        reparsedBlockCount: 0,
        fellBackToFullParse: true,
      );
    }
    final MarkdownDocument resolved = reconcileBlockIds(prevDoc, full);
    return IncrementalParseResult._(
      document: resolved,
      reusedBlockCount: 0,
      reparsedBlockCount: resolved.blocks.length,
      fellBackToFullParse: true,
    );
  }

  IncrementalParseResult _fullReparseWithWindow(
    String newSource,
    MarkdownOptions effective, {
    required MarkdownDocument prevDoc,
    required _EditWindow win,
  }) {
    final String newNorm = win.newNorm!;
    // A block of the Markdown layer inside a run keeps the id it is parsed
    // with, beside blocks that keep a previous document's, so the parse names
    // its blocks in a generation no previous block has. Without resolveHtml
    // the reconcile names every block that keeps no previous id.
    final int parseGen = maxIdGenerationInDoc(prevDoc) + 1;
    final Phase1Result phase1 = parseBlocks(
      newNorm,
      effective,
      idPrefix: effective.resolveHtml ? 'inc$parseGen-' : '',
      alreadyNormalized: true,
      githubControlSite: effective.resolveHtml
          ? githubControlSiteAfterEdit(
              newText: newNorm,
              editStart: win.normStart,
              oldEnd: win.normOldEnd,
              newEnd: win.normNewEnd,
              oldSite: documentGithubControlSite(prevDoc),
            )
          : 0,
    );
    final List<MarkdownBlockNode> prevLayer = documentMarkdownLayer(prevDoc);
    final HtmlRunIndex prevRunIndex = documentRunIndex(prevDoc);
    final FallbackIdCarryOver carry = FallbackIdCarryOver(
      prevBlocks: prevLayer,
      prevFoldBlocks: rawDocumentBlocks(prevDoc),
      prevRunIndex: prevRunIndex,
      prevLinkDefinitions: linkDefinitionsForLookup(prevDoc.linkDefinitions),
      prevAbbreviations: prevDoc.abbreviations,
      // The resolver reads the Markdown layer's definitions, the ones a
      // run's context has not rebuilt; a document without a run holds the
      // section's definitions as its footnotes.
      prevFootnotes: prevRunIndex.isEmpty
          ? prevDoc.footnotes
          : footnotesOfSectionIn(prevDoc.footnotes, prevLayer),
      nextLinkDefinitions: linkDefinitionsForLookup(phase1.linkDefinitions),
      nextAbbreviations: phase1.abbreviations,
      nextRawFootnotes: phase1.footnoteDefinitions,
      normStart: win.normStart,
      normOldEnd: win.normOldEnd,
      normNewEnd: win.normNewEnd,
      oldWithinBudgets: !hasDocumentHitBudget(prevDoc),
    );
    final Phase2Result phase2 = parseInlines(
      phase1,
      effective,
      idCarryOver: carry,
    );
    final ({
      List<MarkdownBlockNode> blocks,
      List<FootnoteDefinitionNode> footnotes,
      int nextIdGen,
    })
    reconciled = reconcileFallbackWindow(
      previous: prevDoc,
      nextBlocks: phase2.blocks,
      nextFootnotes: phase2.footnotes,
      carry: carry,
    );
    final MarkdownDocument resolved = createFrozenDocument(
      source: newSource,
      options: effective,
      blocks: reconciled.blocks,
      frontmatter: phase1.frontmatter?.frontmatter,
      headingCount: phase2.headingCount,
      footnotes: reconciled.footnotes,
      undefinedFootnoteReferences: phase2.undefinedFootnoteReferences,
      linkDefinitions: phase1.linkDefinitions,
      abbreviations: phase1.abbreviations,
      normalizedSource: phase1.normalizedSource,
      idGeneration: phase2.runIndex.isEmpty ? reconciled.nextIdGen : parseGen,
      githubControlSite: phase1.githubControlSite,
      resumableBoundaries: phase1.resumableBoundaries,
      budgetHit: phase1.budgetExceeded || phase2.budgetTruncated,
      totalBlockCount: phase1.totalBlockCount,
      expandedOutputBytes: phase2.expandedOutputBytes,
      inlineTokenCount: phase2.totalTokens,
      omittedFrom: phase1.omittedFrom,
      // The reconciled fold nodes outside every run stand for their
      // Markdown-layer blocks, which the next carry reads. Without
      // resolveHtml the reconciled blocks are the one layer.
      markdownLayer: effective.resolveHtml
          ? writeBackFoldBlocks(
              phase2.markdownLayer,
              phase2.runIndex,
              reconciled.blocks,
            )
          : null,
      runIndex: phase2.runIndex,
    );
    return IncrementalParseResult._(
      document: resolved,
      reusedBlockCount: 0,
      reparsedBlockCount: resolved.blocks.length,
      fellBackToFullParse: true,
    );
  }

  static bool _withinPlanBudgets(
    int normLength,
    int prevBlockCount,
    MarkdownBudgets budgets,
  ) {
    return normLength <= budgets.maxTokens &&
        normLength <= budgets.maxOutputBytes &&
        prevBlockCount < budgets.maxBlocks;
  }

  static List<MarkdownOutlineItem> _shiftUnchangedOutline(
    List<MarkdownOutlineItem> prevOutline, {
    required int dirtyOldEnd,
    required int offsetDelta,
    required int lineDelta,
  }) {
    if (prevOutline.isEmpty || (offsetDelta == 0 && lineDelta == 0)) {
      return prevOutline;
    }
    bool anyNeedsShift = false;
    for (int i = prevOutline.length - 1; i >= 0; i--) {
      if (prevOutline[i].span.startOffset >= dirtyOldEnd) {
        anyNeedsShift = true;
        break;
      }
    }
    if (!anyNeedsShift) {
      return prevOutline;
    }
    final int len = prevOutline.length;
    final List<MarkdownOutlineItem> out = List<MarkdownOutlineItem>.filled(
      len,
      prevOutline[0],
      growable: false,
    );
    for (int i = 0; i < len; i++) {
      final MarkdownOutlineItem item = prevOutline[i];
      if (item.span.startOffset >= dirtyOldEnd) {
        final SourceSpan shifted = item.span.shift(offsetDelta, lineDelta);
        out[i] = MarkdownOutlineItem(
          text: item.text,
          level: item.level,
          line: shifted.startLine,
          slug: item.slug,
          span: shifted,
        );
      } else {
        out[i] = item;
      }
    }
    return wrapFixedUnmodifiableList(out);
  }

  static List<MarkdownFootnoteReference> _spliceUndefinedFootnotes(
    List<MarkdownFootnoteReference> prev,
    List<MarkdownFootnoteReference> dirty, {
    required int resumeOffset,
    required int dirtyOldEnd,
    required int offsetDelta,
    required int lineDelta,
  }) {
    final int prevLen = prev.length;
    int lo = 0;
    int hi = prevLen;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (prev[mid].span.endOffset <= resumeOffset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final int prefixLen = lo;

    lo = prefixLen;
    hi = prevLen;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (prev[mid].span.startOffset < dirtyOldEnd) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final int suffixStart = lo;
    final int suffixLen = prevLen - suffixStart;
    final int dirtyLen = dirty.length;
    final int totalLen = prefixLen + dirtyLen + suffixLen;
    if (totalLen == 0) {
      return const <MarkdownFootnoteReference>[];
    }
    if (dirtyLen == 0 &&
        suffixStart == prefixLen &&
        (suffixLen == 0 || (offsetDelta == 0 && lineDelta == 0))) {
      return prev;
    }
    final MarkdownFootnoteReference fill = dirtyLen > 0
        ? dirty[0]
        : (prefixLen > 0 ? prev[0] : prev[suffixStart]);
    final List<MarkdownFootnoteReference> out =
        List<MarkdownFootnoteReference>.filled(totalLen, fill, growable: false);
    int dst = 0;
    for (int i = 0; i < prefixLen; i++) {
      out[dst++] = prev[i];
    }
    for (int i = 0; i < dirtyLen; i++) {
      out[dst++] = dirty[i];
    }
    if (offsetDelta == 0 && lineDelta == 0) {
      for (int i = suffixStart; i < prevLen; i++) {
        out[dst++] = prev[i];
      }
    } else {
      for (int i = suffixStart; i < prevLen; i++) {
        final MarkdownFootnoteReference ref = prev[i];
        out[dst++] = MarkdownFootnoteReference(
          label: ref.label,
          span: ref.span.shift(offsetDelta, lineDelta),
        );
      }
    }
    return wrapFixedUnmodifiableList(out);
  }
}

bool _isPrecededByBlankLine(_EditWindow win, int newOffset) {
  if (newOffset == 0) {
    return true;
  }
  if (newOffset > win.normNewLength ||
      win.normCodeUnitAt(newOffset - 1) != 0x0A) {
    return false;
  }
  for (int i = newOffset - 2; i >= 0; i--) {
    final int cu = win.normCodeUnitAt(i);
    if (cu == 0x0A) {
      return true;
    }
    if (!isSpaceOrTab(cu)) {
      return i == 0 && isByteOrderMark(cu);
    }
  }
  return true;
}

final class _EditWindow {
  const _EditWindow({
    required this.isNoOp,
    required this.oldNorm,
    required this.newNorm,
    required this.normStart,
    required this.normOldEnd,
    required this.normNewEnd,
    required this.normNewLength,
    this.normStartBase = 0,
    this.normOldEndBase = 0,
    this.normInserted = '',
  });

  static const _EditWindow noOp = _EditWindow(
    isNoOp: true,
    oldNorm: '',
    newNorm: '',
    normStart: 0,
    normOldEnd: 0,
    normNewEnd: 0,
    normNewLength: 0,
  );

  final bool isNoOp;
  final String oldNorm;
  final String? newNorm;
  final int normStart;
  final int normOldEnd;
  final int normNewEnd;
  final int normNewLength;
  final int normStartBase;
  final int normOldEndBase;
  final String normInserted;

  int get offsetDelta => normNewEnd - normOldEnd;

  int normCodeUnitAt(int index) {
    final String? direct = newNorm;
    if (direct != null) {
      return direct.codeUnitAt(index);
    }
    final int insStart = normStartBase;
    if (index < insStart) {
      return oldNorm.codeUnitAt(index);
    }
    final int insEnd = insStart + normInserted.length;
    if (index < insEnd) {
      return normInserted.codeUnitAt(index - insStart);
    }
    return oldNorm.codeUnitAt(index - offsetDelta);
  }

  bool newRangeMightContainDefinition(int start, int end) {
    if (start + 2 > end) {
      return false;
    }
    final String? direct = newNorm;
    if (direct != null) {
      return mightContainDefinitionInRange(direct, start, end);
    }
    final int insStart = normStartBase;
    final int insLen = normInserted.length;
    final int insEnd = insStart + insLen;
    final int a0 = start < insStart ? start : insStart;
    final int a1 = end < insStart ? end : insStart;
    final String partA = a0 < a1 ? oldNorm.substring(a0, a1) : '';
    final int b0 = start > insStart ? start - insStart : 0;
    final int b1 = end < insEnd ? end - insStart : insLen;
    final String partB = b0 < b1 ? normInserted.substring(b0, b1) : '';
    final int delta = offsetDelta;
    final int c0 = start > insEnd ? start - delta : normOldEndBase;
    final int c1 = end > insEnd ? end - delta : normOldEndBase;
    final String partC = c0 < c1 ? oldNorm.substring(c0, c1) : '';
    final String slice = '$partA$partB$partC';
    return mightContainDefinitionInRange(slice, 0, slice.length);
  }
}

MarkdownDocument _rewrapUnchangedDocument({
  required MarkdownDocument prevDoc,
  required String newSource,
  required MarkdownOptions effective,
  required List<MarkdownBlockNode> prevBlocks,
  required String newNorm,
  required ResumableBoundaryTable prevBoundaries,
}) {
  return createFrozenDocument(
    source: newSource,
    options: effective,
    blocks: prevBlocks,
    frontmatter: prevDoc.frontmatter,
    outline: hasResolvedDocumentOutline(prevDoc)
        ? rawDocumentOutline(prevDoc)
        : null,
    footnotes: prevDoc.footnotes,
    undefinedFootnoteReferences: rawDocumentUndefinedFootnotes(prevDoc),
    remoteImageAddresses: hasResolvedDocumentRemoteImages(prevDoc)
        ? rawDocumentRemoteImages(prevDoc)
        : null,
    linkDefinitions: prevDoc.linkDefinitions,
    abbreviations: prevDoc.abbreviations,
    normalizedSource: newNorm,
    idGeneration: cachedIdGeneration(prevDoc),
    githubControlSite: documentGithubControlSite(prevDoc),
    resumableBoundaries: prevBoundaries,
    budgetHit: hasDocumentHitBudget(prevDoc),
    totalBlockCount: documentTotalBlockCount(prevDoc),
    expandedOutputBytes: documentExpandedOutputBytes(prevDoc),
    inlineTokenCount: documentInlineTokenCount(prevDoc),
    omittedFrom: documentOmittedFrom(prevDoc),
    markdownLayer: documentMarkdownLayer(prevDoc),
    runIndex: documentRunIndex(prevDoc),
  );
}

_EditWindow _resolveEditWindow({
  required MarkdownDocument prevDoc,
  required String newSource,
  required int? editStartOffset,
  required int? editOldEndOffset,
  required int? editNewEndOffset,
  required bool materializeNewNorm,
}) {
  final String? eagerPrev = eagerDocumentSource(prevDoc);
  final String? cachedNorm = cachedNormalizedSource(prevDoc);
  final String oldNorm;
  final bool oldIsCleanLf;
  String? resolvedPrev = eagerPrev;
  if (cachedNorm != null) {
    oldNorm = cachedNorm;
    oldIsCleanLf = eagerPrev != null
        ? identical(oldNorm, eagerPrev)
        : (documentSourceLength(prevDoc) == oldNorm.length &&
              isDeferredDocumentSourceCleanLf(prevDoc));
  } else {
    final String raw = eagerPrev ?? prevDoc.source;
    resolvedPrev = raw;
    oldNorm = normalizeMarkdownSource(raw);
    oldIsCleanLf = identical(oldNorm, raw);
  }

  final int prevRawLength = oldIsCleanLf
      ? oldNorm.length
      : (resolvedPrev != null
            ? resolvedPrev.length
            : documentSourceLength(prevDoc));

  if (editStartOffset != null &&
      editOldEndOffset != null &&
      editNewEndOffset != null &&
      editStartOffset >= 0 &&
      editStartOffset <= editOldEndOffset &&
      editStartOffset <= editNewEndOffset &&
      editOldEndOffset <= prevRawLength &&
      editNewEndOffset <= newSource.length &&
      prevRawLength - editOldEndOffset == newSource.length - editNewEndOffset) {
    if (oldIsCleanLf &&
        _hasNoCrOrNul(newSource, editStartOffset, editNewEndOffset)) {
      int p = editStartOffset;
      while (p < editOldEndOffset &&
          p < editNewEndOffset &&
          oldNorm.codeUnitAt(p) == newSource.codeUnitAt(p)) {
        p++;
      }
      int oldEnd = editOldEndOffset;
      int newEnd = editNewEndOffset;
      while (oldEnd > p &&
          newEnd > p &&
          oldNorm.codeUnitAt(oldEnd - 1) == newSource.codeUnitAt(newEnd - 1)) {
        oldEnd--;
        newEnd--;
      }
      if (p == oldEnd && p == newEnd) {
        return _EditWindow.noOp;
      }
      return _EditWindow(
        isNoOp: false,
        oldNorm: oldNorm,
        newNorm: newSource,
        normStart: p,
        normOldEnd: oldEnd,
        normNewEnd: newEnd,
        normNewLength: newSource.length,
      );
    }

    final String rawPrev = oldIsCleanLf
        ? oldNorm
        : (resolvedPrev ?? prevDoc.source);
    return _resolveCrlfOrNulSliceWindow(
      prevDoc: prevDoc,
      rawPrev: rawPrev,
      oldNorm: oldNorm,
      oldIsCleanLf: oldIsCleanLf,
      newSource: newSource,
      rawStart: editStartOffset,
      rawOldEnd: editOldEndOffset,
      rawNewEnd: editNewEndOffset,
      materializeNewNorm: materializeNewNorm,
    );
  }

  if (oldIsCleanLf &&
      editStartOffset != null &&
      editOldEndOffset == null &&
      editNewEndOffset == null &&
      editStartOffset >= 0 &&
      editStartOffset <= oldNorm.length &&
      editStartOffset <= newSource.length) {
    final int minLen = oldNorm.length < newSource.length
        ? oldNorm.length
        : newSource.length;
    final int suffixLen = _commonSuffixLen(
      oldNorm,
      newSource,
      minLen - editStartOffset,
    );
    final int rawOldEnd = oldNorm.length - suffixLen;
    final int rawNewEnd = newSource.length - suffixLen;
    int p = editStartOffset;
    while (p < rawOldEnd &&
        p < rawNewEnd &&
        oldNorm.codeUnitAt(p) == newSource.codeUnitAt(p)) {
      p++;
    }
    if (p == rawOldEnd && p == rawNewEnd) {
      return _EditWindow.noOp;
    }
    if (_hasNoCrOrNul(newSource, p, rawNewEnd)) {
      return _EditWindow(
        isNoOp: false,
        oldNorm: oldNorm,
        newNorm: newSource,
        normStart: p,
        normOldEnd: rawOldEnd,
        normNewEnd: rawNewEnd,
        normNewLength: newSource.length,
      );
    }
    return _resolveCrlfOrNulSliceWindow(
      prevDoc: prevDoc,
      rawPrev: oldNorm,
      oldNorm: oldNorm,
      oldIsCleanLf: true,
      newSource: newSource,
      rawStart: p,
      rawOldEnd: rawOldEnd,
      rawNewEnd: rawNewEnd,
      materializeNewNorm: materializeNewNorm,
    );
  }

  if (oldIsCleanLf) {
    final int rawStart = _commonPrefixLen(oldNorm, newSource);
    if (rawStart == oldNorm.length && oldNorm.length == newSource.length) {
      return _EditWindow.noOp;
    }
    final int minLen = oldNorm.length < newSource.length
        ? oldNorm.length
        : newSource.length;
    final int suffixLen = _commonSuffixLen(
      oldNorm,
      newSource,
      minLen - rawStart,
    );
    final int rawOldEnd = oldNorm.length - suffixLen;
    final int rawNewEnd = newSource.length - suffixLen;
    if (_hasNoCrOrNul(newSource, rawStart, rawNewEnd)) {
      return _EditWindow(
        isNoOp: false,
        oldNorm: oldNorm,
        newNorm: newSource,
        normStart: rawStart,
        normOldEnd: rawOldEnd,
        normNewEnd: rawNewEnd,
        normNewLength: newSource.length,
      );
    }
    return _resolveCrlfOrNulSliceWindow(
      prevDoc: prevDoc,
      rawPrev: oldNorm,
      oldNorm: oldNorm,
      oldIsCleanLf: true,
      newSource: newSource,
      rawStart: rawStart,
      rawOldEnd: rawOldEnd,
      rawNewEnd: rawNewEnd,
      materializeNewNorm: materializeNewNorm,
    );
  }

  final String rawPrev = resolvedPrev ?? prevDoc.source;
  final int rawStart = _commonPrefixLen(rawPrev, newSource);
  if (rawStart == rawPrev.length && rawPrev.length == newSource.length) {
    return _EditWindow.noOp;
  }
  final int minRawLen = rawPrev.length < newSource.length
      ? rawPrev.length
      : newSource.length;
  final int rawSuffix = _commonSuffixLen(
    rawPrev,
    newSource,
    minRawLen - rawStart,
  );
  return _resolveCrlfOrNulSliceWindow(
    prevDoc: prevDoc,
    rawPrev: rawPrev,
    oldNorm: oldNorm,
    oldIsCleanLf: false,
    newSource: newSource,
    rawStart: rawStart,
    rawOldEnd: rawPrev.length - rawSuffix,
    rawNewEnd: newSource.length - rawSuffix,
    materializeNewNorm: materializeNewNorm,
  );
}

_EditWindow _resolveCrlfOrNulSliceWindow({
  required MarkdownDocument prevDoc,
  required String rawPrev,
  required String oldNorm,
  required bool oldIsCleanLf,
  required String newSource,
  required int rawStart,
  required int rawOldEnd,
  required int rawNewEnd,
  required bool materializeNewNorm,
}) {
  // Expand across any adjacent `\r\n` pair straddling the dirty slice edges
  // and map raw offsets in O(log CRs) via the cached CR-LF index.
  int expandedStart = rawStart;
  while (expandedStart > 0 && rawPrev.codeUnitAt(expandedStart - 1) == 0x0D) {
    expandedStart--;
  }
  int expandedOldEnd = rawOldEnd;
  int expandedNewEnd = rawNewEnd;
  if (expandedOldEnd < rawPrev.length &&
      rawPrev.codeUnitAt(expandedOldEnd) == 0x0A) {
    expandedOldEnd++;
    expandedNewEnd++;
  }
  if (expandedStart == expandedOldEnd && expandedStart == expandedNewEnd) {
    return _EditWindow.noOp;
  }

  final int normStartBase;
  final int normOldEndBase;
  if (oldIsCleanLf) {
    normStartBase = expandedStart;
    normOldEndBase = expandedOldEnd;
  } else {
    final Int32List crlfIndex = _getOrBuildCrlfLfOffsets(prevDoc, rawPrev);
    final int crlfLen = crlfIndex.length;
    normStartBase =
        expandedStart - _countBefore(crlfIndex, crlfLen, expandedStart);
    normOldEndBase =
        expandedOldEnd - _countBefore(crlfIndex, crlfLen, expandedOldEnd);
  }
  final String normInserted = normalizeMarkdownSource(
    newSource.substring(expandedStart, expandedNewEnd),
  );

  final int oldSliceLen = normOldEndBase - normStartBase;
  final int newSliceLen = normInserted.length;
  final int minSliceLen = oldSliceLen < newSliceLen ? oldSliceLen : newSliceLen;

  int localP = 0;
  if (minSliceLen >= 1024) {
    const int step = 512;
    while (localP + step <= minSliceLen &&
        oldNorm.startsWith(
          normInserted.substring(localP, localP + step),
          normStartBase + localP,
        )) {
      localP += step;
    }
  }
  final int minSlice8 = minSliceLen - 7;
  while (localP < minSlice8) {
    final int oi = normStartBase + localP;
    final int diff =
        (oldNorm.codeUnitAt(oi) ^ normInserted.codeUnitAt(localP)) |
        (oldNorm.codeUnitAt(oi + 1) ^ normInserted.codeUnitAt(localP + 1)) |
        (oldNorm.codeUnitAt(oi + 2) ^ normInserted.codeUnitAt(localP + 2)) |
        (oldNorm.codeUnitAt(oi + 3) ^ normInserted.codeUnitAt(localP + 3)) |
        (oldNorm.codeUnitAt(oi + 4) ^ normInserted.codeUnitAt(localP + 4)) |
        (oldNorm.codeUnitAt(oi + 5) ^ normInserted.codeUnitAt(localP + 5)) |
        (oldNorm.codeUnitAt(oi + 6) ^ normInserted.codeUnitAt(localP + 6)) |
        (oldNorm.codeUnitAt(oi + 7) ^ normInserted.codeUnitAt(localP + 7));
    if (diff != 0) {
      break;
    }
    localP += 8;
  }
  while (localP < minSliceLen &&
      oldNorm.codeUnitAt(normStartBase + localP) ==
          normInserted.codeUnitAt(localP)) {
    localP++;
  }

  final int maxLocalSuffix = minSliceLen - localP;
  int localS = 0;
  if (maxLocalSuffix >= 1024) {
    const int step = 512;
    while (localS + step <= maxLocalSuffix &&
        oldNorm.startsWith(
          normInserted.substring(
            newSliceLen - localS - step,
            newSliceLen - localS,
          ),
          normOldEndBase - localS - step,
        )) {
      localS += step;
    }
  }
  int oi = normOldEndBase - 1 - localS;
  int ni = newSliceLen - 1 - localS;
  final int maxLocalS8 = maxLocalSuffix - 7;
  while (localS < maxLocalS8) {
    final int diff =
        (oldNorm.codeUnitAt(oi) ^ normInserted.codeUnitAt(ni)) |
        (oldNorm.codeUnitAt(oi - 1) ^ normInserted.codeUnitAt(ni - 1)) |
        (oldNorm.codeUnitAt(oi - 2) ^ normInserted.codeUnitAt(ni - 2)) |
        (oldNorm.codeUnitAt(oi - 3) ^ normInserted.codeUnitAt(ni - 3)) |
        (oldNorm.codeUnitAt(oi - 4) ^ normInserted.codeUnitAt(ni - 4)) |
        (oldNorm.codeUnitAt(oi - 5) ^ normInserted.codeUnitAt(ni - 5)) |
        (oldNorm.codeUnitAt(oi - 6) ^ normInserted.codeUnitAt(ni - 6)) |
        (oldNorm.codeUnitAt(oi - 7) ^ normInserted.codeUnitAt(ni - 7));
    if (diff != 0) {
      break;
    }
    localS += 8;
    oi -= 8;
    ni -= 8;
  }
  while (localS < maxLocalSuffix &&
      oldNorm.codeUnitAt(oi) == normInserted.codeUnitAt(ni)) {
    localS++;
    oi--;
    ni--;
  }

  final int normStart = normStartBase + localP;
  final int normOldEnd = normOldEndBase - localS;
  final int normNewEnd = normStartBase + newSliceLen - localS;
  final int normNewLength = oldNorm.length - oldSliceLen + newSliceLen;
  if (normStart == normOldEnd &&
      normStart == normNewEnd &&
      expandedOldEnd - expandedStart == expandedNewEnd - expandedStart &&
      _slicesEqual(
        rawPrev,
        expandedStart,
        newSource,
        expandedStart,
        expandedOldEnd - expandedStart,
      )) {
    return _EditWindow.noOp;
  }

  final String? splicedNewNorm;
  if (!materializeNewNorm) {
    splicedNewNorm = null;
  } else if (normStart == normOldEnd && normStart == normNewEnd) {
    splicedNewNorm = oldNorm;
  } else {
    final String tightenedInserted = (localP == 0 && localS == 0)
        ? normInserted
        : normInserted.substring(localP, newSliceLen - localS);
    splicedNewNorm =
        '${oldNorm.substring(0, normStart)}'
        '$tightenedInserted'
        '${oldNorm.substring(normOldEnd)}';
  }

  return _EditWindow(
    isNoOp: false,
    oldNorm: oldNorm,
    newNorm: splicedNewNorm,
    normStart: normStart,
    normOldEnd: normOldEnd,
    normNewEnd: normNewEnd,
    normNewLength: normNewLength,
    normStartBase: normStartBase,
    normOldEndBase: normOldEndBase,
    normInserted: normInserted,
  );
}

bool _slicesEqual(String a, int aStart, String b, int bStart, int len) {
  for (int i = 0; i < len; i++) {
    if (a.codeUnitAt(aStart + i) != b.codeUnitAt(bStart + i)) {
      return false;
    }
  }
  return true;
}

final Int32List _emptyCrlfIndex = Int32List(0);

Int32List _getOrBuildCrlfLfOffsets(MarkdownDocument doc, String rawSource) {
  final Int32List? cached = _crlfIndexCache[doc];
  if (cached != null) {
    return cached;
  }
  final int len = rawSource.length;
  Int32List buf = Int32List(64);
  int count = 0;
  for (int i = 0; i + 1 < len; i++) {
    if (rawSource.codeUnitAt(i) == 0x0D &&
        rawSource.codeUnitAt(i + 1) == 0x0A) {
      if (count >= buf.length) {
        final Int32List grown = Int32List(buf.length * 2);
        grown.setRange(0, count, buf);
        buf = grown;
      }
      buf[count++] = i + 1;
      i++;
    }
  }
  final Int32List compact = count == 0
      ? _emptyCrlfIndex
      : Int32List.sublistView(buf, 0, count);
  _crlfIndexCache[doc] = compact;
  return compact;
}

int _countBefore(Int32List sortedOffsets, int len, int target) {
  int lo = 0;
  int hi = len;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (sortedOffsets[mid] < target) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

bool _stringListEquals(List<String> a, List<String> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _hasNoCrOrNul(String text, int start, int end) {
  for (int i = start; i < end; i++) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x0D || cu == 0x00) {
      return false;
    }
  }
  return true;
}

int _commonPrefixLen(String a, String b) {
  final int minLen = a.length < b.length ? a.length : b.length;
  if (minLen == 0) {
    return 0;
  }
  int p = 0;
  if (minLen >= 8) {
    final int firstDiff =
        (a.codeUnitAt(0) ^ b.codeUnitAt(0)) |
        (a.codeUnitAt(1) ^ b.codeUnitAt(1)) |
        (a.codeUnitAt(2) ^ b.codeUnitAt(2)) |
        (a.codeUnitAt(3) ^ b.codeUnitAt(3)) |
        (a.codeUnitAt(4) ^ b.codeUnitAt(4)) |
        (a.codeUnitAt(5) ^ b.codeUnitAt(5)) |
        (a.codeUnitAt(6) ^ b.codeUnitAt(6)) |
        (a.codeUnitAt(7) ^ b.codeUnitAt(7));
    if (firstDiff != 0) {
      while (a.codeUnitAt(p) == b.codeUnitAt(p)) {
        p++;
      }
      return p;
    }
    p = 8;
  }
  if (minLen - p >= 1024) {
    const int smallStep = 512;
    if (b.startsWith(a.substring(p, p + smallStep), p)) {
      p += smallStep;
      if (minLen - p >= 16384) {
        const int bigStep = 8192;
        while (p + bigStep <= minLen &&
            b.startsWith(a.substring(p, p + bigStep), p)) {
          p += bigStep;
        }
      }
      while (p + smallStep <= minLen &&
          b.startsWith(a.substring(p, p + smallStep), p)) {
        p += smallStep;
      }
    }
  }
  final int minLen8 = minLen - 7;
  while (p < minLen8) {
    final int diff =
        (a.codeUnitAt(p) ^ b.codeUnitAt(p)) |
        (a.codeUnitAt(p + 1) ^ b.codeUnitAt(p + 1)) |
        (a.codeUnitAt(p + 2) ^ b.codeUnitAt(p + 2)) |
        (a.codeUnitAt(p + 3) ^ b.codeUnitAt(p + 3)) |
        (a.codeUnitAt(p + 4) ^ b.codeUnitAt(p + 4)) |
        (a.codeUnitAt(p + 5) ^ b.codeUnitAt(p + 5)) |
        (a.codeUnitAt(p + 6) ^ b.codeUnitAt(p + 6)) |
        (a.codeUnitAt(p + 7) ^ b.codeUnitAt(p + 7));
    if (diff != 0) {
      break;
    }
    p += 8;
  }
  while (p < minLen && a.codeUnitAt(p) == b.codeUnitAt(p)) {
    p++;
  }
  return p;
}

int _commonSuffixLen(String a, String b, int maxSuffix) {
  final int aLen = a.length;
  final int bLen = b.length;
  final int minLen = aLen < bLen ? aLen : bLen;
  final int limit = maxSuffix < minLen ? maxSuffix : minLen;
  if (limit <= 0) {
    return 0;
  }
  int s = 0;
  if (limit >= 8) {
    final int ai0 = aLen - 1;
    final int bi0 = bLen - 1;
    final int firstDiff =
        (a.codeUnitAt(ai0) ^ b.codeUnitAt(bi0)) |
        (a.codeUnitAt(ai0 - 1) ^ b.codeUnitAt(bi0 - 1)) |
        (a.codeUnitAt(ai0 - 2) ^ b.codeUnitAt(bi0 - 2)) |
        (a.codeUnitAt(ai0 - 3) ^ b.codeUnitAt(bi0 - 3)) |
        (a.codeUnitAt(ai0 - 4) ^ b.codeUnitAt(bi0 - 4)) |
        (a.codeUnitAt(ai0 - 5) ^ b.codeUnitAt(bi0 - 5)) |
        (a.codeUnitAt(ai0 - 6) ^ b.codeUnitAt(bi0 - 6)) |
        (a.codeUnitAt(ai0 - 7) ^ b.codeUnitAt(bi0 - 7));
    if (firstDiff != 0) {
      while (a.codeUnitAt(ai0 - s) == b.codeUnitAt(bi0 - s)) {
        s++;
      }
      return s;
    }
    s = 8;
  }
  if (limit - s >= 1024) {
    const int smallStep = 512;
    if (b.startsWith(
      a.substring(aLen - s - smallStep, aLen - s),
      bLen - s - smallStep,
    )) {
      s += smallStep;
      if (limit - s >= 16384) {
        const int bigStep = 8192;
        while (s + bigStep <= limit &&
            b.startsWith(
              a.substring(aLen - s - bigStep, aLen - s),
              bLen - s - bigStep,
            )) {
          s += bigStep;
        }
      }
      while (s + smallStep <= limit &&
          b.startsWith(
            a.substring(aLen - s - smallStep, aLen - s),
            bLen - s - smallStep,
          )) {
        s += smallStep;
      }
    }
  }
  int ai = aLen - 1 - s;
  int bi = bLen - 1 - s;
  final int maxS8 = limit - 7;
  while (s < maxS8) {
    final int diff =
        (a.codeUnitAt(ai) ^ b.codeUnitAt(bi)) |
        (a.codeUnitAt(ai - 1) ^ b.codeUnitAt(bi - 1)) |
        (a.codeUnitAt(ai - 2) ^ b.codeUnitAt(bi - 2)) |
        (a.codeUnitAt(ai - 3) ^ b.codeUnitAt(bi - 3)) |
        (a.codeUnitAt(ai - 4) ^ b.codeUnitAt(bi - 4)) |
        (a.codeUnitAt(ai - 5) ^ b.codeUnitAt(bi - 5)) |
        (a.codeUnitAt(ai - 6) ^ b.codeUnitAt(bi - 6)) |
        (a.codeUnitAt(ai - 7) ^ b.codeUnitAt(bi - 7));
    if (diff != 0) {
      break;
    }
    s += 8;
    ai -= 8;
    bi -= 8;
  }
  while (s < limit && a.codeUnitAt(ai) == b.codeUnitAt(bi)) {
    s++;
    ai--;
    bi--;
  }
  return s;
}

/// Reconciles the blocks of an edit's dirty window, [dirtyBlocks] (parsed
/// with the ids of generation `baseGen + 1`, with [dirtyIdPrefix], except a
/// first block parsed under [windowBlockId]), against the previous blocks
/// `[prevStart, prevEnd)` they replace, and returns them with the document's
/// id generation, which advances past [baseGen] only when the result holds an
/// id of a new generation.
///
/// [windowBlockId] is the id of `prevBlocks[prevStart]`, the block the first
/// dirty block replaces, or null when the window starts at the document's
/// end. The dirty parse gives it to the first block it opens, which is the
/// first dirty block or, when a container is built around blocks already
/// parsed (a figure, a definition list), nested in it. A first dirty block
/// that holds it and pairs with that block (one block on each side, of the
/// same kind) keeps it, with no copy for a leaf. Anywhere else it is given
/// back for the id the dirty parse would otherwise have given, so an inserted
/// block does not share the id of the block kept after it and a block of
/// another kind, or a nested one, takes a fresh id; the slice reconciler
/// gives every block it returns, nested ones included, a previous block's id
/// or a fresh one, so a window it reconciles needs no such step.
///
/// A window of one block on each side, neither a list, pairs the two blocks
/// directly: a nested block left unmatched keeps the dirty parse's id, which
/// is already collision-free, but for one made from [windowBlockId]
/// ([_ownDirtyId]). Any other window goes through the slice
/// reconciler. Kept out of `parseIncremental` so that function compiles as it
/// would without it.
@pragma('vm:never-inline')
({List<MarkdownBlockNode> blocks, int nextIdGen}) _resolveDirtyWindow({
  required List<MarkdownBlockNode> prevBlocks,
  required int prevStart,
  required int prevEnd,
  required List<MarkdownBlockNode> dirtyBlocks,
  required WindowEdit edit,
  required int baseGen,
  required String? windowBlockId,
  required String dirtyIdPrefix,
}) {
  final int dirtyGen = baseGen + 1;
  final int prevLen = prevEnd - prevStart;
  final MarkdownBlockNode first = dirtyBlocks[0];
  assert(() {
    for (int i = 1; i < dirtyBlocks.length; i++) {
      if (windowBlockId != null &&
          _holdsBlockId(dirtyBlocks[i], windowBlockId)) {
        return false;
      }
    }
    return true;
  }(), 'Only the first dirty block may hold the window block id.');
  if (prevLen == 0) {
    return (
      blocks: windowBlockId != null && _holdsBlockId(first, windowBlockId)
          ? _giveBackWindowBlockId(dirtyBlocks, windowBlockId, dirtyIdPrefix)
          : dirtyBlocks,
      nextIdGen: dirtyGen,
    );
  }
  if (prevLen == 1 &&
      dirtyBlocks.length == 1 &&
      prevBlocks[prevStart] is! ListNode &&
      first is! ListNode) {
    final MarkdownBlockNode prev = prevBlocks[prevStart];
    List<MarkdownBlockNode> window = dirtyBlocks;
    if (windowBlockId != null && first.blockId == windowBlockId) {
      final MarkdownBlockNode? paired = pairWindowBlockParsedUnderItsId(
        prev,
        first,
        (String id) => _ownDirtyId(id, windowBlockId, dirtyIdPrefix),
        edit: edit,
      );
      if (identical(paired, first)) {
        // A leaf, whose only id is the previous block's.
        return (blocks: dirtyBlocks, nextIdGen: baseGen);
      }
      if (paired != null) {
        return _singlePairedWindow(paired, baseGen);
      }
    }
    if (windowBlockId != null && _holdsBlockId(first, windowBlockId)) {
      window = _giveBackWindowBlockId(
        dirtyBlocks,
        windowBlockId,
        dirtyIdPrefix,
      );
    }
    final MarkdownBlockNode newSingle = window[0];
    final MarkdownBlockNode resolved = pairSingleWindowBlock(
      prev,
      newSingle,
      _keepDirtyId,
      edit: edit,
    );
    if (identical(resolved, newSingle)) {
      return (blocks: window, nextIdGen: dirtyGen);
    }
    return _singlePairedWindow(resolved, baseGen);
  }
  final ({List<MarkdownBlockNode> blocks, int nextIdGen}) reconciled =
      reconcileBlockSlice(
        prevBlocks: prevBlocks,
        prevStart: prevStart,
        prevEnd: prevEnd,
        nextBlocks: dirtyBlocks,
        initialMaxGen: dirtyGen,
        edit: edit,
      );
  assert(
    windowBlockId == null ||
        reconciled.blocks
                .where((MarkdownBlockNode b) => _holdsBlockId(b, windowBlockId))
                .length <=
            1,
    'The slice reconciler gives the window block id to one block at most.',
  );
  return (
    blocks: reconciled.blocks,
    nextIdGen: reconciled.nextIdGen > dirtyGen ? reconciled.nextIdGen : baseGen,
  );
}

/// A one-block window holding [paired], a block that takes a previous
/// block's id, with the generation of the ids it holds.
({List<MarkdownBlockNode> blocks, int nextIdGen}) _singlePairedWindow(
  MarkdownBlockNode paired,
  int baseGen,
) {
  final int dirtyGen = baseGen + 1;
  // The window's blocks are only read, and copied into the document's own
  // list, so the one paired block needs no frozen view.
  return (
    blocks: List<MarkdownBlockNode>.filled(1, paired),
    nextIdGen: maxIdGenerationInBlock(paired) == dirtyGen ? dirtyGen : baseGen,
  );
}

/// [dirtyBlocks] with [windowBlockId], which the first block or one nested in
/// it holds, replaced by the id the dirty parse gives the first block it
/// opens when it has no window block id, which no other block holds. The ids
/// made from [windowBlockId] go with it ([_ownDirtyId]): they are those of
/// blocks inside the first and of the siblings its HTML split it into, which
/// follow it.
List<MarkdownBlockNode> _giveBackWindowBlockId(
  List<MarkdownBlockNode> dirtyBlocks,
  String windowBlockId,
  String dirtyIdPrefix,
) {
  final List<MarkdownBlockNode> out = List<MarkdownBlockNode>.of(
    dirtyBlocks,
    growable: false,
  );
  String ownId(String id) => id == windowBlockId
      ? '${dirtyIdPrefix}b-1'
      : _ownDirtyId(id, windowBlockId, dirtyIdPrefix);
  for (
    int i = 0;
    i == 0 || i < out.length && out[i].blockId.startsWith('$windowBlockId-');
    i++
  ) {
    out[i] = rebindBlockIdsWithAllocator(out[i], ownId);
  }
  return out;
}

/// Whether [block] or a block nested in it holds [id].
bool _holdsBlockId(MarkdownBlockNode block, String id) {
  if (block.blockId == id) {
    return true;
  }
  final List<MarkdownBlockNode> children = switch (block) {
    BlockQuoteNode() => rawBlockQuoteChildren(block),
    AlertNode() => rawAlertChildren(block),
    ListNode() => rawListItems(block),
    ListItemNode() => rawListItemChildren(block),
    DetailsBlockNode() => rawDetailsChildren(block),
    AlignedBlockNode() => rawAlignedChildren(block),
    FigureBlockNode() => rawFigureChildren(block),
    FootnoteDefinitionNode() => rawFootnoteDefChildren(block),
    FootnoteSectionNode() => rawFootnoteSectionDefs(block),
    DefinitionListNode() => <MarkdownBlockNode>[
      for (final DefinitionGroup g in block.groups)
        for (final List<MarkdownBlockNode> d in g.definitions) ...d,
    ],
    FrontmatterNode() ||
    HeadingNode() ||
    ParagraphNode() ||
    CodeBlockNode() ||
    TableNode() ||
    ThematicBreakNode() ||
    HtmlBlockNode() ||
    MathBlockNode() => const <MarkdownBlockNode>[],
  };
  for (int i = 0; i < children.length; i++) {
    if (_holdsBlockId(children[i], id)) {
      return true;
    }
  }
  return false;
}

/// The allocator of a one-block window: a nested block left unmatched keeps
/// the dirty parse's id, which no other block of the document holds.
String _keepDirtyId(String id) => id;

/// [id], which the dirty parse gave a block, or one of this edit's own in its
/// place when it is made from [windowBlockId], as those of the blocks in a
/// table's cells are: the previous version of the block can hold it too.
String _ownDirtyId(String id, String windowBlockId, String dirtyIdPrefix) =>
    id.startsWith('$windowBlockId-') ? '$dirtyIdPrefix$id' : id;

final DebugCounterSlot<DebugStepCount> _windowHeadingVisits =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of blocks
/// [windowHeadingsDiffer] searched for a heading inside [action], at any
/// depth. Counted in debug builds only.
@visibleForTesting
(T, int) countWindowHeadingVisits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _windowHeadingVisits.run(counter, action);
  return (result, counter.count);
}

/// How an edit moved the blocks after its window: the end of the window
/// in the previous source and the offset and line deltas, as the outline
/// kept for an edit that changed no heading moves its items
/// ([IncrementalMarkdownParser._shiftUnchangedOutline]).
typedef EditMove = ({int oldEnd, int offsetDelta, int lineDelta});

/// Whether a block of [prev] from [prevStart] to [prevEnd] or of [next]
/// from [nextStart] to [nextEnd], the two sides of an edit's window, that
/// is not on the other side holds a heading.
///
/// The blocks the two sides share at their ends are passed over: the same
/// node, or a node that holds its block's id and content identity (a copy
/// a move made), whose content and so whose headings are its block's, when
/// [move] moved it, so the outline kept for the edit moves its headings'
/// items with it. One block left on each side, a container of the same
/// kind holding as many child lists, is compared by its child lists in the
/// same way, from the ends a reconcile found the two lists share
/// ([sharedEnds]) on, unless it holds headings no child list does
/// ([HtmlRunAttachment.absorbedHeadings]).
@visibleForTesting
bool windowHeadingsDiffer(
  List<MarkdownBlockNode> prev,
  int prevStart,
  int prevEnd,
  List<MarkdownBlockNode> next,
  int nextStart,
  int nextEnd, {
  required EditMove move,
  Map<List<MarkdownBlockNode>, SharedChildEnds>? sharedEnds,
}) {
  final SharedChildEnds? ends = sharedEnds?[next];
  if (ends != null &&
      identical(ends.prev, prev) &&
      prevStart == 0 &&
      nextStart == 0 &&
      prevEnd == prev.length &&
      nextEnd == next.length &&
      (ends.tail == 0 ||
          (_sameWindowBlock(
                prev[prevEnd - ends.tail],
                next[nextEnd - ends.tail],
                move,
              ) &&
              _sameWindowBlock(prev[prevEnd - 1], next[nextEnd - 1], move)))) {
    prevStart = ends.head;
    nextStart = ends.head;
    prevEnd -= ends.tail;
    nextEnd -= ends.tail;
  }
  while (prevStart < prevEnd &&
      nextStart < nextEnd &&
      _sameWindowBlock(prev[prevStart], next[nextStart], move)) {
    prevStart++;
    nextStart++;
  }
  while (prevEnd > prevStart &&
      nextEnd > nextStart &&
      _sameWindowBlock(prev[prevEnd - 1], next[nextEnd - 1], move)) {
    prevEnd--;
    nextEnd--;
  }
  if (prevEnd - prevStart == 1 && nextEnd - nextStart == 1) {
    final MarkdownBlockNode was = prev[prevStart];
    final MarkdownBlockNode now = next[nextStart];
    if (absorbedHeadingsOf(was) != null || absorbedHeadingsOf(now) != null) {
      return true;
    }
    if (was.runtimeType == now.runtimeType &&
        was is! HtmlBlockNode &&
        holdsChildBlockLists(was) &&
        holdsChildBlockLists(now)) {
      final List<List<MarkdownBlockNode>> wasLists = childBlockListsOf(
        was,
      ).toList(growable: false);
      final List<List<MarkdownBlockNode>> nowLists = childBlockListsOf(
        now,
      ).toList(growable: false);
      if (wasLists.length == nowLists.length) {
        for (int k = 0; k < wasLists.length; k++) {
          if (windowHeadingsDiffer(
            wasLists[k],
            0,
            wasLists[k].length,
            nowLists[k],
            0,
            nowLists[k].length,
            move: move,
            sharedEnds: sharedEnds,
          )) {
            return true;
          }
        }
        return false;
      }
    }
  }
  return _rangeHoldsHeading(prev, prevStart, prevEnd) ||
      _rangeHoldsHeading(next, nextStart, nextEnd);
}

/// Whether a block of [blocks] from [start] to [end] holds a heading.
bool _rangeHoldsHeading(List<MarkdownBlockNode> blocks, int start, int end) {
  for (int i = start; i < end; i++) {
    if (_holdsHeading(blocks[i])) {
      return true;
    }
  }
  return false;
}

/// [blockContainsHeading] for [windowHeadingsDiffer], which counts, in
/// debug builds, every block the search reads.
bool _holdsHeading(MarkdownBlockNode block) {
  assert(() {
    final DebugStepCount? counter = _windowHeadingVisits.current;
    if (counter != null) {
      counter.count += countTotalBlocks(<MarkdownBlockNode>[block]);
    }
    return true;
  }());
  return blockContainsHeading(block);
}

/// Whether [now] stands for [was] with the same content and headings at
/// the places the outline kept for the edit gives them: the same node, or
/// one holding its id and content identity, which nodes of equal content
/// alone share, that [move] moved from after the edit's window.
bool _sameWindowBlock(
  MarkdownBlockNode was,
  MarkdownBlockNode now,
  EditMove move,
) {
  if (identical(was, now)) {
    return true;
  }
  if (!identical(was.contentIdentity, now.contentIdentity) ||
      was.blockId != now.blockId) {
    return false;
  }
  final SourceSpan from = was.span;
  final SourceSpan to = now.span;
  return from.startOffset >= move.oldEnd &&
      to.startOffset == from.startOffset + move.offsetDelta &&
      to.startLine == from.startLine + move.lineDelta;
}
