import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'block_direction.dart' show HtmlDirection, htmlStartTagDirection;
import 'budgets.dart';
import 'debug_counters.dart';
import 'entities.dart';
import 'frontmatter.dart';
import 'html_block_parser.dart' show HtmlTokenProfile, htmlTokenProfileOf;
import 'link_definitions.dart';
import 'list_nesting.dart' show ListAncestry, debugCountListNestingMarkRead;
import 'options.dart';
import 'resumable_boundaries.dart';
import 'security.dart'
    show
        foldsFigureContainers,
        githubAuthorIdOf,
        keepsHtmlElement,
        lowercasesAuthorIds;
import 'text_source_map.dart';
import 'unicode.dart';
import 'url_utils.dart';

export 'resumable_boundaries.dart';

/// Phase 1 parser output containing the structural block tree (with raw inline
/// payloads ready for Phase 2) and extracted document-level tables.
final class Phase1Result {
  /// Creates a [Phase1Result].
  const Phase1Result({
    required this.blocks,
    required this.frontmatter,
    required this.linkDefinitions,
    required this.footnoteDefinitions,
    required this.abbreviations,
    required this.normalizedSource,
    this.baseOffset = 0,
    this.idPrefix = '',
    this.totalBlockCount = 0,
    this.hasHeading = true,
    this.budgetExceeded = false,
    this.resumableBoundaries,
    this.boundaryRecords,
    this.boundaryRecordCount = 0,
    this.githubControlSite = 0,
    this.omittedFromOffset = -1,
    this.omittedFromLine = 0,
    this.lineCount = 0,
    this.mayHoistLists = false,
  });

  /// Top-level block builders/nodes produced by Phase 1.
  final List<RawBlock> blocks;

  /// Extracted frontmatter node if present and enabled.
  final FrontmatterNode? frontmatter;

  /// First-wins link reference definitions keyed by normalized label.
  final Map<String, MarkdownLinkDefinition> linkDefinitions;

  /// Footnote definitions keyed by raw label in definition order.
  final Map<String, RawFootnoteDef> footnoteDefinitions;

  /// Extracted abbreviation definitions (`*[ABBR]: Title`).
  final Map<String, String> abbreviations;

  /// Line-ending and NUL normalized source string.
  final String normalizedSource;

  /// Document UTF-16 offset corresponding to index `0` of [normalizedSource].
  final int baseOffset;

  /// Block ID prefix used during Phase 1 (forwarded to Phase 2).
  final String idPrefix;

  /// Total blocks opened during Phase 1 (including nested containers).
  final int totalBlockCount;

  /// Whether Phase 1 produced at least one [RawHeading] anywhere in the tree.
  final bool hasHeading;

  /// Whether `budgets.maxBlocks` stopped additional blocks from opening.
  final bool budgetExceeded;

  /// Resumable boundary table in [normalizedSource] where the block parser
  /// state is completely idle; `null` for a streaming parse that reports
  /// its block use, whose caller reads [boundaryRecords] alone.
  final ResumableBoundaryTable? resumableBoundaries;

  /// The backing records of [resumableBoundaries], or of the dirty records of
  /// a reparsed slice, whose block-index, token, and expanded-byte slots
  /// Phase 2 fills as it resolves the top-level blocks.
  final Int32List? boundaryRecords;

  /// Number of records in [boundaryRecords].
  final int boundaryRecordCount;

  /// A control site of the whole document's normalized source
  /// ([firstGithubControlSite]): -1 when it has none, so Phase 2 and the
  /// export run no control replacement, otherwise at or before the first,
  /// and 0 when the parse was not given or asked to find one.
  final int githubControlSite;

  /// The normalized document offset of the start of the first line
  /// `budgets.maxBlocks` left out, or -1 when the parse omitted nothing.
  ///
  /// It is the start of the first line a block budget refusal dropped, of
  /// the first line holding text past the line where the line loop stopped,
  /// of a dropped frontmatter block, of the first top-level block past the
  /// budget, of a `:` line whose definition the definition-list pass
  /// refused, or of the line holding the first body line a definition's
  /// parse refused or stopped before, whichever comes first.
  ///
  /// A parse given a source map (a definition body) reports the document
  /// offset the map gives the first character of the refused body line,
  /// which follows any indentation the body stripped, and the definition
  /// pass converts it to the start of the document line that holds it.
  final int omittedFromOffset;

  /// The 1-based document line that starts at [omittedFromOffset], or 0 when
  /// the parse omitted nothing. A parse given a source map reports the line
  /// that holds the refused body line, as its lines are consecutive source
  /// lines from `baseLine`.
  final int omittedFromLine;

  /// The document line of the parsed source's last character, which ends the
  /// omitted rest, when [omittedFromOffset] is set; 0 otherwise.
  final int lineCount;

  /// Whether a block of [blocks] or a definition of [footnoteDefinitions] is
  /// [rawBlockMayHoistLists]; false lets Phase 2 skip every block's check.
  final bool mayHoistLists;

  /// Where the omitted rest starts, as `MarkdownDocument.omittedRest` reads
  /// it, or `null` when the parse omitted nothing.
  ({int offset, int line, int lineCount})? get omittedFrom =>
      omittedFromOffset < 0
      ? null
      : (
          offset: omittedFromOffset,
          line: omittedFromLine,
          lineCount: lineCount,
        );
}

/// Streaming-only metadata for the [RawList] ending `Phase1Result.blocks` when
/// that list is the parser's trailing root child (`rootChildren.last`),
/// holds at least two items, holds no list GitHub's list nesting may move
/// ([rawBlockMayHoistLists]) and holds no HTML block that rule reads at
/// parse time.
final class TrailingListMeta {
  TrailingListMeta({
    required this.list,
    required this.firstLooseIndex,
    required this.itemBlocksAfter,
  });

  /// The exact [RawList] at `Phase1Result.blocks.last`.
  final RawList list;

  /// Smallest item index in [list] that has internal blank lines or a blank
  /// line before the next item, or `-1` when no item of [list] does: [list]
  /// is tight, or loose only through the earlier items a `looseList` parse
  /// continues.
  final int firstLooseIndex;

  /// Cumulative document blocks opened after each item `0 .. list.items.length - 1`.
  final Int32List itemBlocksAfter;

  /// Cumulative inline tokens and expanded bytes (`2 * j`, `2 * j + 1`) after
  /// each item of [list], attached by
  /// `ReusableBlockInlineResolver.parseStreaming`.
  Int32List? itemInlineAfter;
}

/// Outcome of [parseBlocksWithConvergence], pairing the Phase 1 result of the
/// reparsed slice with convergence coordinates when an idle boundary aligned
/// with a recorded resumable boundary of the previous document.
final class IncrementalBlockConvergenceResult extends BoundaryConvergence {
  /// Creates an [IncrementalBlockConvergenceResult].
  const IncrementalBlockConvergenceResult({
    required this.phase1,
    required super.converged,
    required super.convergedNewOffset,
    required super.convergedNewLine,
    required super.convergedOldOffset,
    required super.convergedOldLine,
    required super.convergedOldBlockIndex,
    required super.convergedOldBoundaryIndex,
    required super.dirtyBoundaryCount,
    required super.dirtyFirstOffset,
    required super.dirtyFirstLine,
    required super.dirtyFirstBlockIndex,
    required super.dirtyBoundaries,
  });

  /// Phase 1 parse result covering `[resumeOffset, convergedNewOffset)` (or
  /// `[resumeOffset, newNorm.length)` when [converged] is `false`).
  final Phase1Result phase1;
}

/// Intermediate Phase 1 block representation carrying raw inline text before
/// Phase 2 inline resolution.
sealed class RawBlock {
  const RawBlock({
    required this.blockId,
    required this.span,
    this.endsWithBlankLine = false,
  });

  final String blockId;
  final SourceSpan span;
  final bool endsWithBlankLine;
}

/// The top-level raw blocks and footnote definitions that hold a list inside
/// ten lists of its own kind.
final Expando<bool> _rawMayHoistLists = Expando<bool>();

/// Whether the top-level raw block or footnote definition [raw] holds a list
/// inside ten lists of its own kind, so GitHub's list nesting may move it.
/// Always false unless the parse ran under [MarkdownListNesting.github].
@pragma('vm:prefer-inline')
bool rawBlockMayHoistLists(RawBlock raw) {
  debugCountListNestingMarkRead();
  return _rawMayHoistLists[raw] ?? false;
}

/// The map from positions in a raw block's text to normalized-source offsets
/// that [textStartRel] and [textSegs] record for a block spanning [span], or
/// null when [textStartRel] is negative (no map recorded).
///
/// With [textSegs] null the text is the contiguous source run that starts at
/// `span.startOffset + textStartRel`; otherwise [textSegs] holds the
/// [TextSourceMap.segs] table relative to `span.startOffset`.
TextSourceMap? recordedTextSourceMap(
  SourceSpan span,
  int textStartRel,
  Int32List? textSegs,
) {
  if (textStartRel < 0) {
    return null;
  }
  return TextSourceMap(
    recordedTextMapBase(span, textStartRel, textSegs),
    textSegs,
  );
}

/// The [TextSourceMap.base] of the map [recordedTextSourceMap] makes for
/// [span], [textStartRel] and [textSegs], or [noTextSourceMap] when it makes
/// none.
@pragma('vm:prefer-inline')
int recordedTextMapBase(
  SourceSpan span,
  int textStartRel,
  Int32List? textSegs,
) => textStartRel < 0
    ? noTextSourceMap
    : _recordedMapBase(span.startOffset, textStartRel, textSegs);

/// The [TextSourceMap.base] of the map [recordedTextSourceMap] makes for a
/// block starting at [relativeTo] that records [textStartRel] and
/// [textSegs].
@pragma('vm:prefer-inline')
int _recordedMapBase(int relativeTo, int textStartRel, Int32List? textSegs) =>
    textSegs == null ? relativeTo + textStartRel : relativeTo;

/// The normalized-source offset of position [local] of a text that [map]
/// maps, or that is the source run starting at offset [base] when [map] is
/// null.
@pragma('vm:prefer-inline')
int _mappedStartOf(TextSourceMap? map, int base, int local) =>
    map == null ? base + local : map.sourceStartOf(local);

/// The normalized-source exclusive end offset of exclusive end [local] of a
/// text that [map] maps, or that is the source run starting at offset [base]
/// when [map] is null.
@pragma('vm:prefer-inline')
int _mappedEndOf(TextSourceMap? map, int base, int local) =>
    map == null ? base + local : map.sourceEndOf(local);

/// Intermediate Phase 1 paragraph node.
final class RawParagraph extends RawBlock {
  /// A paragraph whose text [rawText] maps to the source through the map
  /// [textStartRel] and [textSegs] record (see [recordedTextSourceMap]), or
  /// records no map when [textStartRel] is negative.
  const RawParagraph({
    required super.blockId,
    required super.span,
    required this.rawText,
    this.textStartRel = -1,
    this.textSegs,
    this.hasDefListStarter = false,
    super.endsWithBlankLine,
  });

  final String rawText;
  final bool hasDefListStarter;

  /// The normalized-source offset of [rawText]'s first unit relative to
  /// `span.startOffset`, or `-1` when no map from [rawText] to the source is
  /// recorded.
  final int textStartRel;

  /// The segment table of the map from [rawText] to the source, relative to
  /// `span.startOffset` (see [TextSourceMap.segs]), or null when [rawText] is
  /// the contiguous source run at [textStartRel] or no map is recorded.
  final Int32List? textSegs;
}

/// Intermediate Phase 1 heading node.
final class RawHeading extends RawBlock {
  const RawHeading({
    required super.blockId,
    required super.span,
    required this.level,
    required this.rawText,
    required this.isSetext,
    this.explicitId,
    this.textStartRel = -1,
    this.textSegs,
    super.endsWithBlankLine,
  });

  final int level;
  final String rawText;
  final bool isSetext;
  final String? explicitId;

  /// The normalized-source offset of [rawText]'s first unit relative to
  /// `span.startOffset`, or `-1` when no map from [rawText] to the source is
  /// recorded.
  final int textStartRel;

  /// The segment table of the map from [rawText] to the source, relative to
  /// `span.startOffset` (see [TextSourceMap.segs]), or null when [rawText] is
  /// the contiguous source run at [textStartRel] or no map is recorded.
  final Int32List? textSegs;
}

/// Intermediate Phase 1 code block node.
final class RawCodeBlock extends RawBlock {
  const RawCodeBlock({
    required super.blockId,
    required super.span,
    required this.info,
    required this.language,
    required this.literal,
    required this.isFenced,
    required this.codeUnitOffset,
    this.fenceChar = 0,
    this.fenceIndent = 0,
    this.isClosed = true,
    this.textStartRel = -1,
    this.textSegs,
    super.endsWithBlankLine,
  });

  final String info;
  final String? language;
  final String literal;
  final bool isFenced;
  final int codeUnitOffset;
  final int fenceChar;
  final int fenceIndent;
  final bool isClosed;

  /// The normalized-source offset of [literal]'s first unit relative to
  /// `span.startOffset` (for a first unit that is a space left of a partly
  /// consumed tab, that tab's offset), or `-1` when no map from [literal] to
  /// the source is recorded.
  final int textStartRel;

  /// The segment table of the map from [literal] to the source, relative to
  /// `span.startOffset` (see [TextSourceMap.segs]): a copy segment for each
  /// run of source the literal holds, the line end that joins two lines
  /// included, and a pad segment for the spaces a line takes from a partly
  /// consumed tab. Null when [literal] is the contiguous source run at
  /// [textStartRel] or no map is recorded.
  final Int32List? textSegs;
}

/// Intermediate Phase 1 thematic break node.
final class RawThematicBreak extends RawBlock {
  const RawThematicBreak({
    required super.blockId,
    required super.span,
    super.endsWithBlankLine,
  });
}

/// Intermediate Phase 1 HTML block node.
final class RawHtmlBlock extends RawBlock {
  const RawHtmlBlock({
    required super.blockId,
    required super.span,
    required this.literal,
    required this.literalMap,
    required this.blockType,
    super.endsWithBlankLine,
    this.listAncestry,
  });

  /// The block's lines, each ending with a line end, the last one too when
  /// its source has none; a block split from another keeps that.
  final String literal;

  /// The map from positions of [literal] to source offsets, as
  /// [TextSourceMap.segs] relative to [span]'s start offset, or null when
  /// [literal] is the source run that starts there.
  final Int32List? literalMap;
  final int blockType;

  /// Under GitHub's list nesting with HTML resolved at parse time, the lists
  /// around this block when it sits in a top-level block, which Phase 2
  /// checks its fragment's recorded list depths against
  /// ([ListAncestry.reachesLimit]); null otherwise. A block split from
  /// another keeps it.
  final ListAncestry? listAncestry;
}

/// Intermediate Phase 1 display math block node.
final class RawMathBlock extends RawBlock {
  const RawMathBlock({
    required super.blockId,
    required super.span,
    required this.latex,
    this.isFenced = false,
    super.endsWithBlankLine,
  });

  final String latex;

  /// Whether a ```` ```math ```` fence wrote the block.
  final bool isFenced;
}

/// Intermediate Phase 1 blockquote container.
final class RawBlockQuote extends RawBlock {
  const RawBlockQuote({
    required super.blockId,
    required super.span,
    required this.children,
    super.endsWithBlankLine,
  });

  final List<RawBlock> children;
}

/// Intermediate Phase 1 GitHub-style alert container.
final class RawAlert extends RawBlock {
  const RawAlert({
    required super.blockId,
    required super.span,
    required this.kind,
    required this.title,
    required this.children,
    this.originalQuoteChildren,
    super.endsWithBlankLine,
  });

  final AlertKind kind;
  final String title;
  final List<RawBlock> children;

  /// The blockquote's children as parsed, marker paragraph included; set only
  /// under [MarkdownAlertPlacement.topLevel], where an enclosing HTML container
  /// turns the alert back into a blockquote.
  final List<RawBlock>? originalQuoteChildren;
}

/// Intermediate Phase 1 list container.
final class RawList extends RawBlock {
  const RawList({
    required super.blockId,
    required super.span,
    required this.ordered,
    required this.start,
    required this.tight,
    required this.delimiter,
    required this.items,
    super.endsWithBlankLine,
  });

  final bool ordered;
  final int start;
  final bool tight;
  final String delimiter;
  final List<RawListItem> items;
}

/// Intermediate Phase 1 list item container.
final class RawListItem extends RawBlock {
  const RawListItem({
    required super.blockId,
    required super.span,
    required this.taskStateCode,
    required this.children,
    super.endsWithBlankLine,
  });

  final int taskStateCode;
  final List<RawBlock> children;
}

/// Intermediate Phase 1 table node.
final class RawTable extends RawBlock {
  const RawTable({
    required super.blockId,
    required super.span,
    required this.alignments,
    required this.headerCells,
    required this.rows,
    required this.cellSources,
    super.endsWithBlankLine,
  });

  final List<TableAlignment> alignments;
  final List<String> headerCells;
  final List<List<String>> rows;

  /// Where each cell of [headerCells] and [rows] starts in the source, and
  /// where each `\|` its text unescapes sits.
  final TableCellSources cellSources;
}

final DebugCounterSlot<DebugStepCount> _htmlLiteralMapBuilds =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of HTML
/// block literal maps read through the map builder inside [action]: a
/// block whose literal is the source run from its span start takes its
/// null map with no builder. Counted in debug builds only.
@visibleForTesting
(T, int) countHtmlLiteralMapBuilds<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlLiteralMapBuilds.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _linesRecordedForRefusal =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of lines
/// the block parser's line loops inside [action] recorded for a block
/// budget refusal: only a line that starts within reach of
/// `budgets.maxBlocks` keeps its position and the ends of the open blocks.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countLinesRecordedForRefusal<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _linesRecordedForRefusal.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _figcaptionStartTagReads =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of
/// `<figcaption>` start tags the figure extraction read to their end inside
/// [action]: one for each caption a figure takes, read with its body and its
/// close tag in one pass. Counted in debug builds only.
@visibleForTesting
(T, int) countFigcaptionStartTagReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _figcaptionStartTagReads.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countFigcaptionStartTagRead() {
  assert(() {
    _figcaptionStartTagReads.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _tableCellStartArrays =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of cell-start
/// arrays the [TableCellSources] of the tables it parses allocated, the
/// first one of each table and each one that grows it included. Counted in
/// debug builds only.
@visibleForTesting
(T, int) countTableCellStartArrays<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _tableCellStartArrays.run(counter, action);
  return (result, counter.count);
}

/// Where the cells of one table start in the normalized source, recorded
/// while its rows are split ([splitTableRowSpan]).
///
/// Holds [columns] entries per row, the header row first and then each body
/// row in order: the source offset of the cell's first unit after its
/// leading spaces and tabs, or -1 for a cell a short row lacks. Every row
/// shares one flat array, which grows by doubling. For each cell whose text
/// unescapes a `\|` to `|`, it also holds the source offset of each such
/// backslash, as `(cell, offset)` pairs in cell order, allocated only for a
/// table that holds one.
///
/// A cell's text is the source run from its start, less one unit per
/// unescaped pipe: a cell with no such pipe maps its text position `p` to
/// its start plus `p`.
final class TableCellSources {
  /// An empty record for a table of [columns] columns whose header row is
  /// on document line [headerLine].
  TableCellSources(this.columns, {this.headerLine = 0})
    : _starts = _newStarts(columns * 4);

  /// The number of entries each row holds.
  final int columns;

  /// The document line of the table's header row, the line before its
  /// delimiter row, which the table's span need not start on: a table
  /// whose header follows link reference definitions in its paragraph
  /// spans them. Body row `r` is on line `headerLine + 2 + r`. Zero for a
  /// record of rows alone.
  final int headerLine;

  Int32List _starts;
  int _cellCount = 0;
  Int32List? _pipes;
  int _pipeLength = 0;

  static Int32List _newStarts(int length) {
    assert(() {
      _tableCellStartArrays.current?.count++;
      return true;
    }());
    return Int32List(length < 4 ? 4 : length);
  }

  /// The number of cell entries recorded.
  int get cellCount => _cellCount;

  /// The source offset where the cell at [cell] (counted across rows, the
  /// header row first) starts, or -1 for a cell its row lacks.
  int startOf(int cell) => _starts[cell];

  /// The number of unescaped pipes recorded.
  int get pipeCount => _pipeLength >> 1;

  /// The cell holding the unescaped pipe at [index] (in cell order).
  int pipeCellAt(int index) => _pipes![index * 2];

  /// The source offset of the backslash of the unescaped pipe at [index].
  int pipeOffsetAt(int index) => _pipes![index * 2 + 1];

  /// Forgets every recorded entry, keeping the arrays for the next rows.
  void clear() {
    _cellCount = 0;
    _pipeLength = 0;
  }

  /// Records the start [offset] of the next cell: in place, or through
  /// [_addStartGrowing] when the array is full.
  @pragma('vm:prefer-inline')
  void _addStart(int offset) {
    final int count = _cellCount;
    final Int32List starts = _starts;
    if (count < starts.length) {
      starts[count] = offset;
      _cellCount = count + 1;
    } else {
      _addStartGrowing(offset);
    }
  }

  /// [_addStart] into an array twice as long as the full one.
  @pragma('vm:never-inline')
  void _addStartGrowing(int offset) {
    _starts = _newStarts(_cellCount * 2)..setRange(0, _cellCount, _starts);
    _starts[_cellCount++] = offset;
  }

  /// Records the backslash [offset] of an unescaped pipe in the cell whose
  /// start [_addStart] records next.
  void _addPipe(int offset) {
    Int32List? pipes = _pipes;
    if (pipes == null) {
      pipes = _pipes = Int32List(8);
    } else if (_pipeLength == pipes.length) {
      pipes = _pipes = Int32List(_pipeLength * 2)
        ..setRange(0, _pipeLength, pipes);
    }
    pipes[_pipeLength] = _cellCount;
    pipes[_pipeLength + 1] = offset;
    _pipeLength += 2;
  }

  /// Fills the row whose first entry is [rowStart] to [columns] entries,
  /// with -1 for each cell it lacks.
  void _closeRow(int rowStart) {
    final int end = rowStart + columns;
    while (_cellCount < end) {
      _addStart(-1);
    }
  }
}

/// Intermediate Phase 1 definition group.
final class RawDefGroup {
  /// A group whose term [termRaw] maps to the source through the map
  /// [termStartRel] and [termSegs] record (see [recordedTextSourceMap]), or
  /// records no map when [termStartRel] is negative.
  const RawDefGroup({
    required this.termRaw,
    required this.definitions,
    required this.span,
    this.termStartRel = -1,
    this.termSegs,
  });

  final String termRaw;

  /// The normalized-source offset of [termRaw]'s first unit relative to
  /// `span.startOffset`, or `-1` when no map is recorded.
  final int termStartRel;

  /// The segment table of the map from [termRaw] to the source, relative to
  /// `span.startOffset` (see [TextSourceMap.segs]), or null when [termRaw] is
  /// the contiguous source run at [termStartRel].
  final Int32List? termSegs;
  final List<List<RawBlock>> definitions;
  final SourceSpan span;
}

/// Intermediate Phase 1 definition list node.
final class RawDefinitionList extends RawBlock {
  const RawDefinitionList({
    required super.blockId,
    required super.span,
    required this.groups,
    super.endsWithBlankLine,
  });

  final List<RawDefGroup> groups;
}

/// Intermediate Phase 1 footnote definition node.
final class RawFootnoteDef extends RawBlock {
  const RawFootnoteDef({
    required super.blockId,
    required super.span,
    required this.label,
    required this.children,
    super.endsWithBlankLine,
  });

  final String label;
  final List<RawBlock> children;
}

/// Intermediate Phase 1 `<details>` disclosure block.
final class RawDetailsBlock extends RawBlock {
  const RawDetailsBlock({
    required super.blockId,
    required super.span,
    required this.summaryRaw,
    required this.initiallyOpen,
    required this.children,
    required this.summaryBody,
    this.hasSummaryElement = true,
    super.endsWithBlankLine,
  });

  final String summaryRaw;
  final bool initiallyOpen;
  final List<RawBlock> children;
  final bool hasSummaryElement;

  /// The summary text, [summaryRaw], with the map from its positions to the
  /// source that inline resolution reads.
  final TagBodySlice summaryBody;
}

/// Intermediate Phase 1 aligned container block.
final class RawAlignedBlock extends RawBlock {
  const RawAlignedBlock({
    required super.blockId,
    required super.span,
    required this.alignment,
    required this.children,
    this.anchorId,
    this.isCenterTag = false,
    this.hasExplicitAlign = false,
    this.scope = AlignedBlockScope.div,
    this.direction = HtmlDirection.none,
    super.endsWithBlankLine,
  });

  final TableAlignment alignment;
  final List<RawBlock> children;
  final String? anchorId;
  final bool isCenterTag;
  final bool hasExplicitAlign;

  /// Which element the aligned block stands for: a `div` scope, or a
  /// `presentation` scope over the one figure a figure's `dir` wraps.
  final AlignedBlockScope scope;

  /// The direction the block records, none with `resolveHtml` off.
  final HtmlDirection direction;
}

/// Intermediate Phase 1 figure container block.
final class RawFigureBlock extends RawBlock {
  const RawFigureBlock({
    required super.blockId,
    required super.span,
    required this.children,
    required this.captionRaw,
    required this.captionIndex,
    required this.captionBody,
    this.captionDirection = HtmlDirection.none,
    super.endsWithBlankLine,
  });

  final List<RawBlock> children;
  final String? captionRaw;

  /// The direction the caption's `<figcaption>` start tag gives under
  /// `resolveHtml`, none with `resolveHtml` off or with no caption.
  final HtmlDirection captionDirection;

  /// The number of [children] before the caption, recorded when the caption
  /// is taken; `null` when the figure has no caption.
  final int? captionIndex;

  /// The caption text, [captionRaw], with the map from its positions to the
  /// source that inline resolution reads; null with no caption.
  final TagBodySlice? captionBody;
}

/// Intermediate Phase 1 frontmatter wrapper block.
final class RawFrontmatter extends RawBlock {
  const RawFrontmatter({
    required super.blockId,
    required super.span,
    required this.node,
  });

  final FrontmatterNode node;
}

/// Normalizes line endings (`\r\n`/`\r` -> `\n`) and NUL (`\u0000` -> `\uFFFD`)
/// per CommonMark Section 2.1.
String normalizeMarkdownSource(String source) {
  if (!source.contains('\r') && !source.contains('\x00')) {
    return source;
  }
  StringBuffer? out;
  int last = 0;
  for (int i = 0; i < source.length; i++) {
    final int cu = source.codeUnitAt(i);
    if (cu == 0x0D) {
      out ??= StringBuffer();
      if (i > last) {
        out.write(source.substring(last, i));
      }
      out.writeCharCode(0x0A);
      if (i + 1 < source.length && source.codeUnitAt(i + 1) == 0x0A) {
        i++;
      }
      last = i + 1;
    } else if (cu == 0x00) {
      out ??= StringBuffer();
      if (i > last) {
        out.write(source.substring(last, i));
      }
      out.writeCharCode(0xFFFD);
      last = i + 1;
    }
  }
  if (out == null) {
    return source;
  }
  if (last < source.length) {
    out.write(source.substring(last));
  }
  return out.toString();
}

/// Executes Phase 1 block parsing on [source] with [options], returning raw
/// AST structure plus document-wide link/footnote/abbreviation definitions.
///
/// Without [sourceMap], position `p` of [source] is the normalized-source
/// offset `baseOffset + p`. With it, [source] is normalized text whose
/// positions are not one source run, such as a definition's indented
/// continuation with each line's indentation and container prefixes
/// removed, and [sourceMap] maps each of its positions to the source: every
/// block span and every map a block records is formed through it, one
/// position at a time, so a sub-block spans its own source and the text maps
/// it records compose with [sourceMap]. Lines stay [baseLine] plus the line
/// of [source], which needs [source]'s lines to be consecutive source lines.
/// A parse through [sourceMap] records no resumable boundaries, whatever
/// [recordBoundaries] says: a boundary is a position of a top-level parse.
///
/// [blocksBefore] is the number of blocks of the document opened before
/// [source], so `MarkdownBudgets.maxBlocks` counts them: the parse opens
/// blocks while the document total stays within the budget and keeps no
/// more top-level blocks than the budget leaves, and its
/// [Phase1Result.totalBlockCount] includes them.
///
/// [Phase1Result.githubControlSite] records [githubControlSite], a control
/// site ([firstGithubControlSite]) of the whole normalized document that a
/// caller who knows one gives. [findGithubControlSite] says [source] is a
/// whole document whose site the parse finds instead, under
/// `MarkdownOptions.resolveHtml`: the clean line split finds it as it reads
/// each code unit, and a source that split does not take, one to normalize
/// or one given as already normalized, records 0.
Phase1Result parseBlocks(
  String source,
  MarkdownOptions options, {
  int baseOffset = 0,
  int baseLine = 1,
  String idPrefix = '',
  MarkdownBudgets? budgetsOverride,
  bool alreadyNormalized = false,
  bool recordBoundaries = true,
  TextSourceMap? sourceMap,
  int blocksBefore = 0,
  int githubControlSite = 0,
  bool findGithubControlSite = false,
}) {
  final MarkdownBudgets budgets = budgetsOverride ?? options.effectiveBudgets;

  final String normalized;
  FrontmatterNode? frontmatterNode;
  bool hasUnclosedFrontmatter = false;
  final int srcLen = source.length;
  int bom = 0;
  int firstAfterBom = -1;
  if (baseOffset == 0 && baseLine == 1 && srcLen > 0) {
    final int c0 = source.codeUnitAt(0);
    if (isByteOrderMark(c0)) {
      bom = 1;
      if (srcLen > 1) {
        firstAfterBom = source.codeUnitAt(1);
      }
    } else {
      firstAfterBom = c0;
    }
  }
  int bodyStartOffset = bom;
  int bodyStartLine = baseLine;
  final ({Int32List ranges, int lineCount}) split;

  final bool mayHaveFrontmatter =
      options.frontmatter &&
      srcLen >= bom + 3 &&
      (firstAfterBom == 0x2D || firstAfterBom == 0x2B);

  // The control site is read in the one pass that splits a clean source
  // into lines, a loop of its own that the plain split does not share; a
  // source the split cannot take as it is records 0, and its texts take the
  // control replacement.
  final _ControlSiteSearch? controls =
      findGithubControlSite && options.resolveHtml
      ? _ControlSiteSearch()
      : null;
  int controlSite = controls == null ? githubControlSite : 0;

  if (!alreadyNormalized && !mayHaveFrontmatter) {
    final ({Int32List ranges, int lineCount})? clean = controls == null
        ? (bom == 0
              ? _trySplitCleanNormalizedLines(source)
              : _trySplitCleanNormalizedLinesFrom(source, bom))
        : (bom == 0
              ? _trySplitCleanFindingControlSite(source, controls)
              : _trySplitCleanFindingControlSiteFrom(source, bom, controls));
    if (clean != null) {
      normalized = source;
      split = clean;
      controlSite = controls?.site ?? 0;
    } else {
      normalized = normalizeMarkdownSource(source);
      split = _splitLineRanges(normalized, startOffset: bom);
    }
  } else if (!alreadyNormalized &&
      mayHaveFrontmatter &&
      srcLen >= bom + 4 &&
      source.codeUnitAt(bom + 3) == 0x0A) {
    final ParsedFrontmatter? preParsed = tryParseFrontmatter(source);
    final ({Int32List ranges, int lineCount})? cleanBody =
        (preParsed != null &&
            _isCleanLfPrefix(source, preParsed.bodyStartOffset))
        ? (controls == null
              ? _trySplitCleanNormalizedLinesFrom(
                  source,
                  preParsed.bodyStartOffset,
                )
              : _trySplitCleanFindingControlSiteFrom(
                  source,
                  preParsed.bodyStartOffset,
                  controls,
                ))
        : null;
    if (preParsed != null && cleanBody != null) {
      normalized = source;
      frontmatterNode = preParsed.node;
      bodyStartOffset = preParsed.bodyStartOffset;
      bodyStartLine = preParsed.bodyStartLine;
      split = cleanBody;
      if (controls != null) {
        // The frontmatter ends on a line of its own, so no reference runs
        // from it into the body.
        final int inFrontmatter = firstGithubControlSite(
          source,
          0,
          bodyStartOffset,
        );
        controlSite = inFrontmatter >= 0 ? inFrontmatter : controls.site;
      }
    } else {
      normalized = normalizeMarkdownSource(source);
      final ParsedFrontmatter? parsed = tryParseFrontmatter(normalized);
      if (parsed != null) {
        frontmatterNode = parsed.node;
        bodyStartOffset = parsed.bodyStartOffset;
        bodyStartLine = parsed.bodyStartLine;
      } else if (hasFrontmatterOpenerLine(normalized)) {
        hasUnclosedFrontmatter = true;
      }
      split = _splitLineRanges(normalized, startOffset: bodyStartOffset);
    }
  } else {
    normalized = alreadyNormalized ? source : normalizeMarkdownSource(source);
    if (mayHaveFrontmatter) {
      final ParsedFrontmatter? parsed = tryParseFrontmatter(normalized);
      if (parsed != null) {
        frontmatterNode = parsed.node;
        bodyStartOffset = parsed.bodyStartOffset;
        bodyStartLine = parsed.bodyStartLine;
      } else if (hasFrontmatterOpenerLine(normalized)) {
        hasUnclosedFrontmatter = true;
      }
    }
    split = _splitLineRanges(normalized, startOffset: bodyStartOffset);
  }

  return _parseSplitBlocks(
    normalized: normalized,
    ranges: split.ranges,
    lineCount: split.lineCount,
    baseOffset: baseOffset,
    baseLine: baseLine,
    bodyStartOffset: bodyStartOffset,
    bodyStartLine: bodyStartLine,
    options: options,
    budgets: budgets,
    idPrefix: idPrefix,
    frontmatterNode: frontmatterNode,
    hasUnclosedFrontmatter: hasUnclosedFrontmatter,
    recordBoundaries: recordBoundaries && sourceMap == null,
    sourceMap: sourceMap,
    blocksBefore: blocksBefore,
    githubControlSite: controlSite,
  );
}

/// Where a line split that reads a source for its control site
/// ([firstGithubControlSite]) puts the site it finds: -1 when there is none.
final class _ControlSiteSearch {
  int site = -1;
}

/// Executes Phase 1 block parsing on already-normalized [normalizedSource].
Phase1Result parseNormalizedBlocks(
  String normalizedSource,
  MarkdownOptions options, {
  int baseOffset = 0,
  int baseLine = 1,
  String idPrefix = '',
  MarkdownBudgets? budgetsOverride,
  bool recordBoundaries = true,
}) {
  final MarkdownBudgets budgets = budgetsOverride ?? options.effectiveBudgets;
  FrontmatterNode? frontmatterNode;
  bool hasUnclosedFrontmatter = false;
  final int normLen = normalizedSource.length;
  int bom = 0;
  int firstAfterBom = -1;
  if (baseOffset == 0 && baseLine == 1 && normLen > 0) {
    final int c0 = normalizedSource.codeUnitAt(0);
    if (isByteOrderMark(c0)) {
      bom = 1;
      if (normLen > 1) {
        firstAfterBom = normalizedSource.codeUnitAt(1);
      }
    } else {
      firstAfterBom = c0;
    }
  }
  int bodyStartOffset = bom;
  int bodyStartLine = baseLine;
  if (options.frontmatter &&
      normLen >= bom + 3 &&
      (firstAfterBom == 0x2D || firstAfterBom == 0x2B)) {
    final ParsedFrontmatter? parsed = tryParseFrontmatter(normalizedSource);
    if (parsed != null) {
      frontmatterNode = parsed.node;
      bodyStartOffset = parsed.bodyStartOffset;
      bodyStartLine = parsed.bodyStartLine;
    } else if (hasFrontmatterOpenerLine(normalizedSource)) {
      hasUnclosedFrontmatter = true;
    }
  }
  final ({Int32List ranges, int lineCount}) split =
      (bodyStartOffset == 0
          ? _trySplitCleanNormalizedLines(normalizedSource)
          : _trySplitCleanNormalizedLinesFrom(
              normalizedSource,
              bodyStartOffset,
            )) ??
      _splitLineRanges(normalizedSource, startOffset: bodyStartOffset);
  return _parseSplitBlocks(
    normalized: normalizedSource,
    ranges: split.ranges,
    lineCount: split.lineCount,
    baseOffset: baseOffset,
    baseLine: baseLine,
    bodyStartOffset: bodyStartOffset,
    bodyStartLine: bodyStartLine,
    options: options,
    budgets: budgets,
    idPrefix: idPrefix,
    frontmatterNode: frontmatterNode,
    hasUnclosedFrontmatter: hasUnclosedFrontmatter,
    recordBoundaries: recordBoundaries,
  );
}

/// Reparses already-normalized [newNorm] forward from a recorded resumable
/// boundary `([resumeOffset], [resumeLine])`, stopping as soon as an idle
/// boundary at or after [minConvergeNewOffset] aligns (after [offsetDelta])
/// with a recorded resumable boundary in [prevBoundaries].
///
/// Block ids take [idPrefix], except that the first block the slice opens
/// takes [firstBlockId] when it is given and the slice has no frontmatter:
/// the id of the previous block at the resume boundary, which the first
/// block replaces. A first block that converts in place (a paragraph that
/// becomes a table) keeps it.
///
/// [githubControlSite] is the control site of all of [newNorm]
/// ([Phase1Result.githubControlSite]), recorded on the slice's result.
IncrementalBlockConvergenceResult parseBlocksWithConvergence({
  required String newNorm,
  required MarkdownOptions options,
  required int resumeOffset,
  required int resumeLine,
  required int minConvergeNewOffset,
  required int offsetDelta,
  required ResumableBoundaryTable prevBoundaries,
  required String idPrefix,
  String? firstBlockId,
  int githubControlSite = 0,
}) {
  final MarkdownBudgets budgets = options.effectiveBudgets;
  FrontmatterNode? frontmatterNode;
  bool hasUnclosedFrontmatter = false;
  final int bom = resumeOffset == 0 ? leadingBomOffset(newNorm) : 0;
  int engineStartOffset = resumeOffset == 0 ? bom : resumeOffset;
  int engineStartLine = resumeLine;

  if (options.frontmatter &&
      resumeOffset == 0 &&
      newNorm.length >= bom + 3 &&
      (newNorm.codeUnitAt(bom) == 0x2D || newNorm.codeUnitAt(bom) == 0x2B)) {
    final ParsedFrontmatter? parsed = tryParseFrontmatter(newNorm);
    if (parsed != null) {
      frontmatterNode = parsed.node;
      engineStartOffset = parsed.bodyStartOffset;
      engineStartLine = parsed.bodyStartLine;
    } else if (hasFrontmatterOpenerLine(newNorm)) {
      hasUnclosedFrontmatter = true;
    }
  }

  final _BlockEngine engine =
      _BlockEngine(
          source: newNorm,
          lineCount: 0,
          baseOffset: 0,
          baseLine: 1,
          startLine: engineStartLine,
          options: options,
          budgets: budgets,
          idPrefix: idPrefix,
          recordBoundaries: true,
          hasUnclosedFrontmatter: hasUnclosedFrontmatter,
        )
        ..firstBlockId = frontmatterNode == null ? firstBlockId : null
        ..githubControlSite = githubControlSite;

  return engine.processLinesWithConvergence(
    frontmatter: frontmatterNode,
    resumeOffset: resumeOffset,
    engineStartOffset: engineStartOffset,
    engineStartLine: engineStartLine,
    minConvergeNewOffset: minConvergeNewOffset,
    offsetDelta: offsetDelta,
    prevBoundaries: prevBoundaries,
  );
}

/// The link labels and abbreviation keys a document defines before the
/// start of a parse of its tail, which the parse's caps count with its own:
/// a link label is taken while the document holds fewer than 65,536
/// labels, and an abbreviation line is a definition while it holds fewer
/// than 512 keys, as in a full parse of the document.
///
/// A label or key the seed holds is not new: a link definition of it is
/// consumed but not taken, as the first definition of a label wins, and an
/// abbreviation definition of it is taken without counting again, as the
/// last definition of a key gives its title.
final class DefinitionKeySeed {
  /// Creates a seed from a membership test and a count for each kind.
  const DefinitionKeySeed({
    required this.linkLabelCount,
    required this.holdsLinkLabel,
    required this.abbreviationKeyCount,
    required this.holdsAbbreviationKey,
  });

  /// Creates a seed holding [linkLabels] (normalized) and
  /// [abbreviationKeys] (trimmed).
  factory DefinitionKeySeed.fromKeys({
    Iterable<String> linkLabels = const <String>[],
    Iterable<String> abbreviationKeys = const <String>[],
  }) {
    final Set<String> labels = linkLabels.toSet();
    final Set<String> keys = abbreviationKeys.toSet();
    return DefinitionKeySeed(
      linkLabelCount: labels.length,
      holdsLinkLabel: labels.contains,
      abbreviationKeyCount: keys.length,
      holdsAbbreviationKey: keys.contains,
    );
  }

  /// The distinct link labels defined before the parse.
  final int linkLabelCount;

  /// Whether a normalized link label is defined before the parse.
  final bool Function(String normalizedLabel) holdsLinkLabel;

  /// The distinct abbreviation keys defined before the parse.
  final int abbreviationKeyCount;

  /// Whether an abbreviation key is defined before the parse.
  final bool Function(String key) holdsAbbreviationKey;
}

/// Reusable Phase 1 block parser for already-normalized Markdown slices,
/// keeping [_BlockEngine], line-range buffers, and cursors across chunks.
final class ReusableNormalizedBlockParser {
  /// Creates a [ReusableNormalizedBlockParser] configured with [options].
  ReusableNormalizedBlockParser(this.options)
    : budgets = options.effectiveBudgets;

  /// Effective block parsing options.
  final MarkdownOptions options;

  /// Effective parsing budgets derived from [options].
  final MarkdownBudgets budgets;

  _BlockEngine? _engine;
  Int32List _lineRanges = Int32List(128);

  /// Whether parses record resumable boundaries with the block parser's own
  /// rule and log each top-level block's close (streaming boundary tables).
  bool streamRecording = false;

  /// Whether parses log every abbreviation definition they take
  /// ([lastAbbreviationLog]).
  bool logAbbreviations = false;

  /// With [logAbbreviations], every abbreviation definition the last parse
  /// took, in source order: its key, its title and the document offset
  /// where its line starts. A definition the parse took back at the
  /// omitted rest is not in it.
  List<(String, String, int)> get lastAbbreviationLog =>
      _engine?._abbreviationLog ?? const <(String, String, int)>[];

  /// The last parse's close log (see `_BlockEngine.topCloseLog`).
  Int32List? get lastTopCloseLog => _engine?.topCloseLog;

  /// Root-child slots the last parse's close log covers.
  int get lastTopCloseCount => _engine?.topCloseCount ?? 0;

  /// Top-level blocks the last parse opened, before any post-pass.
  int get lastRootChildCount => _engine?.rootChildCount ?? 0;

  /// Of [lastRootChildCount], the top-level blocks that built a block, before
  /// any post-pass: a paragraph that holds only link reference or
  /// abbreviation definitions builds none.
  int get lastBuiltRootCount => _engine?.builtRootCount ?? 0;

  /// The opener character (`frontmatterOpenerChar`) of the unclosed
  /// frontmatter opener the last parse started on at the document start,
  /// or 0 when it started on none. An unclosed opener keeps a full parse
  /// from ever being idle. Set only while [streamRecording] is on.
  int lastUnclosedFrontmatterChar = 0;

  /// Whether the last parse started at the document start on an unclosed
  /// frontmatter opener, which keeps a full parse from ever being idle.
  bool get lastHadUnclosedFrontmatter => lastUnclosedFrontmatterChar != 0;

  /// The document offset of the line where the last parse stopped opening
  /// blocks because the block budget was reached, when that line has a
  /// line ending; -1 when the parse did not stop or stopped on its
  /// unterminated last line.
  ///
  /// The stop is decided at the top of the line loop from the earlier
  /// lines alone, so no text after a terminated stop line changes the
  /// blocks of a parse that reaches it.
  int get lastTerminatedStopOffset => _engine?._terminatedStopOffset ?? -1;

  /// The value the block counter started at in the last parse: the
  /// `blocksBefore` it was given.
  int get lastBlocksStart => _engine?._blockCountStart ?? 0;

  /// With `reportBlockUse`, two integers per top-level block of the last
  /// parse's result, in order: the blocks opened through that block,
  /// counted from the document start as the budget counts them, and the
  /// top-level slots that block used (see [parse]).
  Int32List? get lastBlockUse => _engine?.blockUse;

  /// With `reportBlockUse`, whether a definition list or an HTML container
  /// the container post-passes fold was still open once the last top-level
  /// line block that block [index] of the last parse's result covers
  /// closed: the close log's flag of that block's last root slot (see
  /// `_BlockEngine.topCloseLog`). A block that covers no root slot (the
  /// text a figure leaves after its closing tag) reads the flag of the
  /// block before it, and frontmatter reads `false`. The flag describes the
  /// document only when the parse ended with no unclosed frontmatter opener
  /// and inside the block budget.
  bool lastBlockLeavesContainerOpen(int index) =>
      _engine!.blockOpenAfter![index] != 0;

  /// With `reportBlockUse`, metadata for the [RawList] ending the last parse's
  /// `blocks` when that list is the parser's trailing root child and holds at
  /// least two items; `null` otherwise.
  TrailingListMeta? get trailingListMeta =>
      (_engine != null && _engine!.reportBlockUse)
      ? _engine!._trailingListMeta
      : null;

  /// With `reportBlockUse`, whether [cutOffset] is a final top-level Cut A or
  /// Cut B boundary according to the parser's streaming hazard store.
  bool isFinalCutBoundary(int cutOffset) =>
      _engine == null ||
      !_engine!.reportBlockUse ||
      (_engine!._hazards?.isFinalCutBoundary(cutOffset) ?? true);

  /// With `reportBlockUse`, whether [itemStartOffset] is a final list
  /// item-start freeze boundary according to the parser's streaming hazard
  /// store.
  bool isFinalItemFreezeBoundary(int itemStartOffset) =>
      _engine == null ||
      !_engine!.reportBlockUse ||
      (_engine!._hazards?.isFinalItemFreezeBoundary(itemStartOffset) ?? true);

  /// Parses already-normalized [normalizedSource] reusing scratch buffers.
  ///
  /// With [streamRecording], a parse from the document start records
  /// resumable boundaries as a full parse does, and a parse past it records
  /// only at line starts after [recordAfter].
  ///
  /// [blocksBefore] and [topSlotsBefore] are the blocks opened and the
  /// top-level slots used before [baseOffset], so a parse of a document's
  /// tail counts `MarkdownBudgets.maxBlocks` across the whole document, as
  /// a full parse does: it stops opening blocks where the document total
  /// reaches the budget, and keeps no more top-level blocks than the slots
  /// left. Its boundary records then hold blocks-before counts from the
  /// document start.
  ///
  /// With [reportBlockUse] (which needs [streamRecording]), the parse fills
  /// [lastBlockUse]: for each top-level block of the result, the blocks
  /// opened through it (the count when its last top-level line block
  /// closed, or, for a definition list the post-pass builds, the count
  /// after the post-pass built it; a frontmatter block opens none), and the
  /// top-level slots it used (1 for frontmatter and for a block no
  /// post-pass merged, the sum of the merged blocks for a closed
  /// `<details>`, `<figure>` or aligned container or a definition list
  /// that joined blocks). It also populates the streaming boundary-hazard
  /// store ([isFinalCutBoundary], [isFinalItemFreezeBoundary]) and sets
  /// [trailingListMeta] in `finalize` when the result ends in the parser's
  /// trailing root [RawList] of at least two items (or `null` otherwise).
  /// Such a parse builds no `Phase1Result.resumableBoundaries`, and the
  /// next one refills its `Phase1Result.boundaryRecords`, so a caller reads
  /// the records before it parses again.
  ///
  /// With [looseList], [normalizedSource] starts with an item of a list
  /// whose earlier items, before [baseOffset], make it loose: the root list
  /// that item opens is loose, as it is in the whole document, whatever the
  /// items in [normalizedSource] hold.
  ///
  /// [keySeed] holds the link labels and abbreviation keys the document
  /// defines before [baseOffset], so the parse takes the definitions a full
  /// parse takes there: its result holds the link definitions a full parse
  /// takes from [normalizedSource], and the abbreviation keys it defines
  /// there with the last title each takes there.
  Phase1Result parse(
    String normalizedSource, {
    int baseOffset = 0,
    int baseLine = 1,
    bool afterBlank = true,
    String idPrefix = '',
    int recordAfter = -1,
    int blocksBefore = 0,
    int topSlotsBefore = 0,
    bool reportBlockUse = false,
    bool looseList = false,
    DefinitionKeySeed? keySeed,
  }) {
    FrontmatterNode? frontmatterNode;
    final int bom = baseOffset == 0 && baseLine == 1
        ? leadingBomOffset(normalizedSource)
        : 0;
    int bodyStartOffset = bom;
    int bodyStartLine = baseLine;
    int unclosedChar = 0;
    if (options.frontmatter &&
        baseOffset == 0 &&
        baseLine == 1 &&
        normalizedSource.length >= bom + 3 &&
        (normalizedSource.codeUnitAt(bom) == 0x2D ||
            normalizedSource.codeUnitAt(bom) == 0x2B)) {
      final ParsedFrontmatter? parsed = tryParseFrontmatter(normalizedSource);
      if (parsed != null) {
        frontmatterNode = parsed.node;
        bodyStartOffset = parsed.bodyStartOffset;
        bodyStartLine = parsed.bodyStartLine;
      } else if (streamRecording) {
        unclosedChar = frontmatterOpenerChar(normalizedSource);
      }
    }
    lastUnclosedFrontmatterChar = unclosedChar;
    final bool unclosedFrontmatter = unclosedChar != 0;
    final int lineCount = _splitNormalizedLinesIntoScratch(
      normalizedSource,
      bodyStartOffset,
    );
    _BlockEngine? engine = _engine;
    if (engine == null) {
      engine = _BlockEngine(
        source: normalizedSource,
        lineCount: lineCount,
        baseOffset: baseOffset,
        baseLine: baseLine,
        startLine: bodyStartLine,
        options: options,
        budgets: budgets,
        idPrefix: idPrefix,
        recordBoundaries: streamRecording,
        hasUnclosedFrontmatter: unclosedFrontmatter,
      );
      _engine = engine;
    } else {
      engine.reset(
        source: normalizedSource,
        lineCount: lineCount,
        baseOffset: baseOffset,
        baseLine: baseLine,
        startLine: bodyStartLine,
        idPrefix: idPrefix,
        recordBoundaries: streamRecording,
        hasUnclosedFrontmatter: unclosedFrontmatter,
      );
    }
    assert(!reportBlockUse || streamRecording);
    engine._blockCount = blocksBefore;
    engine._blockCountStart = engine._blockCount;
    engine.topSlotsBefore = topSlotsBefore;
    engine.reportBlockUse = reportBlockUse;
    engine.looseLeadingList = looseList;
    engine.keySeed = keySeed;
    engine.logsAbbreviationsForCaller = logAbbreviations;
    if (reportBlockUse) {
      (engine._hazards ??= _StreamingHazardStore()).reset();
    }
    if (streamRecording) {
      engine.topCloseLog ??= Int32List(128);
      engine.topCloseCount = 0;
      if (baseOffset == 0) {
        // The document start, seeded exactly as a full parse seeds it.
        engine._recordBoundary(0, 1);
        if (frontmatterNode == null) {
          engine._lastRecordedOffset = bodyStartOffset;
        }
        engine._recordedIdleInBlankRun = frontmatterNode == null;
        engine._afterBlankLine =
            frontmatterNode == null ||
            normalizedSource.codeUnitAt(bodyStartOffset - 1) == 0x0A;
      } else {
        // A streaming tail starts with [afterBlank] from the cut before it.
        // The parse that settled the blocks before it decided every line up to
        // [recordAfter].
        engine._afterBlankLine = afterBlank;
        engine._recordedIdleInBlankRun = afterBlank;
        engine._lastRecordedOffset = recordAfter;
      }
    }
    engine.processLines(_lineRanges);
    return engine.finalize(
      normalizedSource: normalizedSource,
      frontmatter: frontmatterNode,
    );
  }

  int _splitNormalizedLinesIntoScratch(String normalized, int startOffset) {
    final int len = normalized.length;
    if (startOffset >= len) {
      return 0;
    }
    Int32List ranges = _lineRanges;
    int rangesLen = ranges.length;
    int slot = 0;
    int cursor = startOffset;
    while (cursor < len) {
      final int nl = normalized.indexOf('\n', cursor);
      final int lineEnd = nl == -1 ? len : nl;
      if (slot + 1 >= rangesLen) {
        final Int32List grown = Int32List(rangesLen * 2);
        grown.setRange(0, rangesLen, ranges);
        ranges = grown;
        _lineRanges = grown;
        rangesLen = grown.length;
      }
      ranges[slot++] = cursor;
      ranges[slot++] = lineEnd;
      if (nl == -1) {
        break;
      }
      cursor = nl + 1;
    }
    return slot >> 1;
  }
}

Phase1Result _parseSplitBlocks({
  required String normalized,
  required Int32List ranges,
  required int lineCount,
  required int baseOffset,
  required int baseLine,
  required int bodyStartOffset,
  required int bodyStartLine,
  required MarkdownOptions options,
  required MarkdownBudgets budgets,
  required String idPrefix,
  required FrontmatterNode? frontmatterNode,
  required bool hasUnclosedFrontmatter,
  required bool recordBoundaries,
  TextSourceMap? sourceMap,
  int blocksBefore = 0,
  int githubControlSite = 0,
}) {
  final _BlockEngine engine = _BlockEngine(
    source: normalized,
    lineCount: lineCount,
    baseOffset: baseOffset,
    baseLine: baseLine,
    startLine: bodyStartLine,
    options: options,
    budgets: budgets,
    idPrefix: idPrefix,
    recordBoundaries: recordBoundaries,
    hasUnclosedFrontmatter: hasUnclosedFrontmatter,
    sourceMap: sourceMap,
  )..githubControlSite = githubControlSite;
  if (blocksBefore != 0) {
    engine._blockCount = blocksBefore;
    engine._blockCountStart = blocksBefore;
    engine.topSlotsBefore = blocksBefore;
  }
  if (recordBoundaries) {
    if (baseOffset == 0) {
      engine._recordBoundary(0, 1);
      if (frontmatterNode == null) {
        engine._lastRecordedOffset = bodyStartOffset;
      }
      engine._recordedIdleInBlankRun = frontmatterNode == null;
    }
    final bool afterBlank =
        frontmatterNode == null ||
        normalized.codeUnitAt(bodyStartOffset - 1) == 0x0A;
    engine._afterBlankLine = afterBlank;
  }
  engine.processLines(ranges);
  return engine.finalize(
    normalizedSource: normalized,
    frontmatter: frontmatterNode,
  );
}

final Int32List _emptyInt32List = Int32List(0);

/// The id of the [index]th block a parse with id prefix [prefix] opens.
String _prefixedBlockId(String prefix, int index) =>
    prefix.isEmpty ? 'b-$index' : '${prefix}b-$index';

/// The id prefix of the blocks of the [index]th definition body a parse
/// with id prefix [prefix] reads.
String _definitionBodyIdPrefix(String prefix, int index) =>
    '${prefix}dlsub-$index-';

/// The ids of the first block of the definition bodies of a parse with no id
/// prefix, by body index, made as bodies need them up to
/// [_definitionBodyFirstIdLimit].
final List<String> _definitionBodyFirstIds = <String>[''];

const int _definitionBodyFirstIdLimit = 4096;

/// The id of the first block of the [index]th definition body a parse with
/// id prefix [prefix] reads.
String _definitionBodyFirstId(String prefix, int index) {
  if (prefix.isEmpty && index < _definitionBodyFirstIdLimit) {
    final List<String> ids = _definitionBodyFirstIds;
    while (ids.length <= index) {
      ids.add(_prefixedBlockId(_definitionBodyIdPrefix('', ids.length), 1));
    }
    return ids[index];
  }
  return _prefixedBlockId(_definitionBodyIdPrefix(prefix, index), 1);
}

final List<String> _precomputedBlockIds = List<String>.generate(
  4096,
  (int i) => _prefixedBlockId('', i),
  growable: false,
);

const int _precomputedSettledGroupCount = 32;
const int _precomputedSettledIdsPerGroup = 8;
const int _precomputedSettledTotalSlots =
    _precomputedSettledGroupCount * _precomputedSettledIdsPerGroup;

/// Block IDs for the streaming settle prefixes `s0-` to `s31-`.
///
/// Each prefix family has its own table because a top-level `final` is
/// built on first read: a streaming session builds only these, and an
/// incremental parse only [_precomputedIncBlockIds].
final List<String> _precomputedSettledBlockIds = List<String>.generate(
  _precomputedSettledTotalSlots,
  (int slot) => _prefixedBlockId(
    's${slot ~/ _precomputedSettledIdsPerGroup}-',
    (slot % _precomputedSettledIdsPerGroup) + 1,
  ),
  growable: false,
);

/// Block IDs for the incremental re-parse prefixes `inc0-` to `inc31-`.
final List<String> _precomputedIncBlockIds = List<String>.generate(
  _precomputedSettledTotalSlots,
  (int slot) => _prefixedBlockId(
    'inc${slot ~/ _precomputedSettledIdsPerGroup}-',
    (slot % _precomputedSettledIdsPerGroup) + 1,
  ),
  growable: false,
);

int _computeIdPrefixGroupOffset(String prefix) {
  final int len = prefix.length;
  if (len < 3 || prefix.codeUnitAt(len - 1) != 0x2D) {
    return -1;
  }
  int digitStart;
  int baseSlot;
  final int c0 = prefix.codeUnitAt(0);
  if (c0 == 0x73) {
    // 's<0..31>-'
    if (len > 4) {
      return -1;
    }
    digitStart = 1;
    baseSlot = 0;
  } else if (c0 == 0x69 &&
      len >= 5 &&
      len <= 6 &&
      prefix.codeUnitAt(1) == 0x6E &&
      prefix.codeUnitAt(2) == 0x63) {
    // 'inc<0..31>-'
    digitStart = 3;
    baseSlot = _precomputedSettledTotalSlots;
  } else {
    return -1;
  }
  final int digitCount = len - 1 - digitStart;
  final int d0 = prefix.codeUnitAt(digitStart) - 0x30;
  if (d0 < 0 || d0 > 9) {
    return -1;
  }
  final int group;
  if (digitCount == 1) {
    group = d0;
  } else {
    if (d0 == 0) {
      return -1;
    }
    final int d1 = prefix.codeUnitAt(digitStart + 1) - 0x30;
    if (d1 < 0 || d1 > 9) {
      return -1;
    }
    group = d0 * 10 + d1;
    if (group >= _precomputedSettledGroupCount) {
      return -1;
    }
  }
  return baseSlot + group * _precomputedSettledIdsPerGroup;
}

bool _isCleanLfPrefix(String source, int end) {
  for (int i = 0; i < end; i++) {
    final int cu = source.codeUnitAt(i);
    if (cu == 0x0D || cu == 0x00) {
      return false;
    }
  }
  return true;
}

/// Splits all of [source] into line ranges, or returns null when it holds a
/// carriage return or NUL and needs normalizing first.
///
/// Inlining [_trySplitCleanNormalizedLinesFrom] here with the constant start 0
/// lets the compiler prove the per-character loop index non-negative, so the
/// loop reads code units without a bounds check.
({Int32List ranges, int lineCount})? _trySplitCleanNormalizedLines(
  String source,
) => _trySplitCleanNormalizedLinesFrom(source, 0);

/// [_trySplitCleanNormalizedLines] reading [source] for its control site
/// into [controls] as it splits.
///
/// Kept out of line, so the loop is compiled on its own rather than inside
/// the parse that calls it, and with the constant start 0.
@pragma('vm:never-inline')
({Int32List ranges, int lineCount})? _trySplitCleanFindingControlSite(
  String source,
  _ControlSiteSearch controls,
) => _trySplitCleanFindingControlSiteInline(source, 0, controls);

/// [_trySplitCleanFindingControlSite] from [startOffset].
@pragma('vm:never-inline')
({Int32List ranges, int lineCount})? _trySplitCleanFindingControlSiteFrom(
  String source,
  int startOffset,
  _ControlSiteSearch controls,
) => _trySplitCleanFindingControlSiteInline(source, startOffset, controls);

/// Splits [source] from [startOffset] to its end into line ranges as
/// [_trySplitCleanNormalizedLinesFrom] does, and in the same reading of each
/// code unit finds the first control site from [startOffset] on
/// ([beginsGithubControlSite]), which it puts in [controls] when the split
/// succeeds; [controls] keeps -1 when there is none.
///
/// Its loop is its own, so a split that does not search keeps a loop that
/// tests nothing more than line ends. Here a code unit above `&` begins a
/// site only as a delete or C1 control ([isGithubReplacedDeleteOrC1Control]),
/// so printable ASCII past `&` takes two comparisons and the space one more.
/// Every other code unit takes the line-end tests and then, until a site is
/// found, the C0 test ([isGithubReplacedC0Control]) or at `&` the reference
/// test ([referencesGithubControl]).
@pragma('vm:prefer-inline')
({Int32List ranges, int lineCount})? _trySplitCleanFindingControlSiteInline(
  String source,
  int startOffset,
  _ControlSiteSearch controls,
) {
  final int len = source.length;
  if (startOffset < 0) {
    throw RangeError.range(startOffset, 0, len, 'startOffset');
  }
  if (startOffset >= len) {
    return (ranges: _emptyInt32List, lineCount: 0);
  }
  final int rem = len - startOffset;
  int cap = (rem >> 5) + 32;
  if (rem < 256) {
    cap = 16;
  } else if (cap < 32) {
    cap = 32;
  }
  Int32List ranges = Int32List(cap * 2);
  int rangesLen = ranges.length;
  int slot = 0;
  int lineStart = startOffset;
  int site = -1;
  for (int i = startOffset; i < len; i++) {
    final int cu = source.codeUnitAt(i);
    if (cu > 0x26) {
      if (!isGithubReplacedDeleteOrC1Control(cu) || site >= 0) {
        continue;
      }
      site = i;
      continue;
    }
    if (cu == 0x20) {
      continue;
    }
    if (cu == 0x0A) {
      if (slot + 1 >= rangesLen) {
        final Int32List grown = Int32List(rangesLen * 2);
        grown.setRange(0, rangesLen, ranges);
        ranges = grown;
        rangesLen = grown.length;
      }
      ranges[slot++] = lineStart;
      ranges[slot++] = i;
      lineStart = i + 1;
    } else if (cu == 0x0D || cu == 0x00) {
      return null;
    } else if (site < 0) {
      if (cu < 0x20) {
        if (isGithubReplacedC0Control(cu)) {
          site = i;
        }
      } else if (cu == 0x26 && referencesGithubControl(source, i)) {
        site = i;
      }
    }
  }
  if (lineStart < len) {
    if (slot + 1 >= rangesLen) {
      final Int32List grown = Int32List(rangesLen * 2);
      grown.setRange(0, rangesLen, ranges);
      ranges = grown;
    }
    ranges[slot++] = lineStart;
    ranges[slot++] = len;
  }
  controls.site = site;
  return (ranges: ranges, lineCount: slot >> 1);
}

/// Splits [source] from [startOffset] to its end into line ranges, or returns
/// null when that part holds a carriage return or NUL.
///
/// Each line is a `(start, end)` pair of offsets into [source], `end`
/// excluding the line feed. Throws a [RangeError] when [startOffset] is
/// negative; a [startOffset] at or past the end gives no lines.
///
/// An inner loop passes over the code units above `\r`, which are most of a
/// line, testing each once; only a code unit at or below `\r` reaches the
/// line-end and normalization tests and the range bookkeeping.
@pragma('vm:prefer-inline')
({Int32List ranges, int lineCount})? _trySplitCleanNormalizedLinesFrom(
  String source,
  int startOffset,
) {
  final int len = source.length;
  if (startOffset < 0) {
    throw RangeError.range(startOffset, 0, len, 'startOffset');
  }
  if (startOffset >= len) {
    return (ranges: _emptyInt32List, lineCount: 0);
  }
  final int rem = len - startOffset;
  int cap = (rem >> 5) + 32;
  if (rem < 256) {
    cap = 16;
  } else if (cap < 32) {
    cap = 32;
  }
  Int32List ranges = Int32List(cap * 2);
  int rangesLen = ranges.length;
  int slot = 0;
  int lineStart = startOffset;
  int i = startOffset;
  while (true) {
    int cu = 0;
    while (i < len && (cu = source.codeUnitAt(i)) > 0x0D) {
      i++;
    }
    if (i >= len) {
      break;
    }
    if (cu == 0x0A) {
      if (slot + 1 >= rangesLen) {
        final Int32List grown = Int32List(rangesLen * 2);
        grown.setRange(0, rangesLen, ranges);
        ranges = grown;
        rangesLen = grown.length;
      }
      ranges[slot++] = lineStart;
      ranges[slot++] = i;
      lineStart = i + 1;
    } else if (cu == 0x0D || cu == 0x00) {
      return null;
    }
    i++;
  }
  if (lineStart < len) {
    if (slot + 1 >= rangesLen) {
      final Int32List grown = Int32List(rangesLen * 2);
      grown.setRange(0, rangesLen, ranges);
      ranges = grown;
    }
    ranges[slot++] = lineStart;
    ranges[slot++] = len;
  }
  return (ranges: ranges, lineCount: slot >> 1);
}

({Int32List ranges, int lineCount}) _splitLineRanges(
  String normalized, {
  required int startOffset,
}) {
  final int len = normalized.length;
  if (startOffset >= len) {
    return (ranges: _emptyInt32List, lineCount: 0);
  }
  int cap = ((len - startOffset) >> 5) + 32;
  if (len - startOffset < 256) {
    cap = 16;
  } else if (cap < 32) {
    cap = 32;
  }
  Int32List ranges = Int32List(cap * 2);
  int count = 0;
  int cursor = startOffset;
  while (cursor < len) {
    final int nl = normalized.indexOf('\n', cursor);
    final int lineEnd = nl == -1 ? len : nl;
    final int slot = count * 2;
    if (slot + 1 >= ranges.length) {
      final Int32List grown = Int32List(ranges.length * 2);
      grown.setRange(0, ranges.length, ranges);
      ranges = grown;
    }
    ranges[slot] = cursor;
    ranges[slot + 1] = lineEnd;
    count++;
    if (nl == -1) {
      break;
    }
    cursor = nl + 1;
  }
  return (ranges: ranges, lineCount: count);
}

/// Splits clean [source] into line ranges as a parse does: from the start
/// through the zero-start entry when [startOffset] is null, otherwise from
/// [startOffset]. Returns null when the split part holds a carriage return or
/// NUL.
@visibleForTesting
({Int32List ranges, int lineCount})? debugTrySplitCleanNormalizedLines(
  String source, {
  int? startOffset,
}) => startOffset == null
    ? _trySplitCleanNormalizedLines(source)
    : _trySplitCleanNormalizedLinesFrom(source, startOffset);

/// Splits clean [source] into line ranges as a parse that reads it for its
/// control site does, from the start through the zero-start entry when
/// [startOffset] is null, otherwise from [startOffset], with the control
/// site the split finds from there (-1 for none). Returns null when the split
/// part holds a carriage return or NUL.
@visibleForTesting
({({Int32List ranges, int lineCount}) split, int controlSite})?
debugTrySplitCleanFindingControlSite(String source, {int? startOffset}) {
  final _ControlSiteSearch controls = _ControlSiteSearch();
  final ({Int32List ranges, int lineCount})? split = startOffset == null
      ? _trySplitCleanFindingControlSite(source, controls)
      : _trySplitCleanFindingControlSiteFrom(source, startOffset, controls);
  return split == null ? null : (split: split, controlSite: controls.site);
}

/// Splits normalized [normalized] into line ranges from [startOffset] with
/// the line-feed search a parse uses for normalized text.
@visibleForTesting
({Int32List ranges, int lineCount}) debugSplitLineRanges(
  String normalized,
  int startOffset,
) => _splitLineRanges(normalized, startOffset: startOffset);

final DebugCounterSlot<DebugStepCount> _fullDefinitionBodyParses =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] with every definition body parsed in full, a body of one
/// line that opens a paragraph included, and returns its result paired with
/// the number of such one-line bodies parsed. Debug builds only: the switch
/// is read inside an assertion.
@visibleForTesting
(T, int) debugParseDefinitionBodiesInFull<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _fullDefinitionBodyParses.run(counter, action);
  return (result, counter.count);
}

/// Counts of top-level finalize work, kept by debug assertions only so
/// release builds never touch them.
@visibleForTesting
abstract final class TopLevelFinalizeProbe {
  /// Calls of the definition-list and HTML-container state update made when
  /// a top-level block closes during boundary recording.
  static int calls = 0;
}

final class _LineCursor {
  _LineCursor(this.source);

  String source;
  int lineIndex = 0;
  int lineStart = 0;
  int lineEnd = 0;
  int spanStartOffset = 0;
  int spanEndOffset = 0;
  int lineNumber = 1;

  int index = 0;
  int column = 0;
  int pendingTabSpaces = 0;

  int firstNonSpaceIndex = 0;
  int firstNonSpaceColumn = 0;
  int firstNonSpacePendingSpaces = 0;
  int indent = 0;
  bool blank = false;
  bool _nonSpaceValid = false;

  void reset({
    required int lineIndex,
    required int lineStart,
    required int lineEnd,
    required int spanStartOffset,
    required int spanEndOffset,
    required int lineNumber,
  }) {
    this.lineIndex = lineIndex;
    this.lineStart = lineStart;
    this.lineEnd = lineEnd;
    this.spanStartOffset = spanStartOffset;
    this.spanEndOffset = spanEndOffset;
    this.lineNumber = lineNumber;
    index = lineStart;
    column = 0;
    pendingTabSpaces = 0;
    firstNonSpaceIndex = lineStart;
    firstNonSpaceColumn = 0;
    firstNonSpacePendingSpaces = 0;
    indent = 0;
    blank = false;
    _nonSpaceValid = false;
  }

  bool get isAtEnd => pendingTabSpaces == 0 && index >= lineEnd;

  void findNextNonSpace() {
    if (_nonSpaceValid) {
      return;
    }
    _nonSpaceValid = true;
    int i = index;
    int col = column;
    int pending = pendingTabSpaces;
    if (pending == 0 && i < lineEnd && source.codeUnitAt(i) > 0x20) {
      blank = false;
      firstNonSpaceIndex = i;
      firstNonSpaceColumn = col;
      firstNonSpacePendingSpaces = 0;
      indent = 0;
      return;
    }
    if (pending > 0) {
      col += pending;
      pending = 0;
    }
    while (i < lineEnd) {
      final int cu = source.codeUnitAt(i);
      if (cu == 0x20) {
        i++;
        col++;
      } else if (cu == 0x09) {
        col += 4 - (col % 4);
        i++;
      } else {
        break;
      }
    }
    blank = i >= lineEnd;
    firstNonSpaceIndex = i;
    firstNonSpaceColumn = col;
    firstNonSpacePendingSpaces = pending;
    indent = col - column;
  }

  void advanceToNextNonSpace() {
    index = firstNonSpaceIndex;
    column = firstNonSpaceColumn;
    pendingTabSpaces = firstNonSpacePendingSpaces;
    _nonSpaceValid = false;
  }

  void advanceOffset(int chars) {
    _nonSpaceValid = false;
    for (int k = 0; k < chars && index < lineEnd; k++) {
      final int cu = source.codeUnitAt(index);
      if (cu == 0x09) {
        column += 4 - (column % 4);
      } else {
        column++;
      }
      index++;
      pendingTabSpaces = 0;
    }
  }

  void advanceColumns(int count) {
    _nonSpaceValid = false;
    int remaining = count;
    if (pendingTabSpaces > 0) {
      final int take = remaining < pendingTabSpaces
          ? remaining
          : pendingTabSpaces;
      pendingTabSpaces -= take;
      column += take;
      remaining -= take;
    }
    while (remaining > 0 && index < lineEnd) {
      final int cu = source.codeUnitAt(index);
      if (cu == 0x20) {
        index++;
        column++;
        remaining--;
      } else if (cu == 0x09) {
        final int tabWidth = 4 - (column % 4);
        if (tabWidth <= remaining) {
          index++;
          column += tabWidth;
          remaining -= tabWidth;
        } else {
          index++;
          column += remaining;
          pendingTabSpaces = tabWidth - remaining;
          remaining = 0;
        }
      } else {
        break;
      }
    }
  }

  int peekCodeUnitAtNonSpace([int offset = 0]) {
    final int pos = firstNonSpaceIndex + offset;
    if (pos >= lineEnd) {
      return -1;
    }
    return source.codeUnitAt(pos);
  }

  String restOfLine() {
    final String tail = index >= lineEnd
        ? ''
        : source.substring(index, lineEnd);
    if (pendingTabSpaces == 0) {
      return tail;
    }
    return switch (pendingTabSpaces) {
      1 => ' $tail',
      2 => '  $tail',
      3 => '   $tail',
      _ => '${' ' * pendingTabSpaces}$tail',
    };
  }
}

sealed class _OpenBlock {
  _OpenBlock({
    required this.blockId,
    required this.startOffset,
    required this.startLine,
    this.isContainer = false,
  }) : endOffset = startOffset,
       endLine = startLine;

  String blockId;
  final int startOffset;
  int endOffset;
  final int startLine;
  int endLine;
  final bool isContainer;

  bool endsWithBlank = false;

  /// Whether a list inside this top-level block or footnote definition sits
  /// inside ten lists of its own kind, so GitHub's list nesting may move it
  /// ([rawBlockMayHoistLists]). Set only under [MarkdownListNesting.github].
  bool mayHoistLists = false;

  bool get acceptsLines => false;

  void extendSpan(int nextEndOffset, int nextEndLine) {
    endOffset = nextEndOffset;
    endLine = nextEndLine;
  }
}

final class _DocOpenBlock extends _OpenBlock {
  _DocOpenBlock()
    : super(blockId: 'doc', startOffset: 0, startLine: 1, isContainer: true);

  final List<_OpenBlock> children = <_OpenBlock>[];
}

final class _BlockQuoteOpenBlock extends _OpenBlock {
  _BlockQuoteOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
  }) : super(isContainer: true);

  final List<_OpenBlock> children = <_OpenBlock>[];
}

final class _ListOpenBlock extends _OpenBlock {
  _ListOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.ordered,
    required this.start,
    required this.delimiter,
    required this.bulletChar,
  }) : super(isContainer: true);

  final bool ordered;
  final int start;
  final String delimiter;
  final int bulletChar;
  final List<_ListItemOpenBlock> items = <_ListItemOpenBlock>[];
  bool tight = true;
}

final class _ListItemOpenBlock extends _OpenBlock {
  _ListItemOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.contentIndent,
    required this.ordered,
    required this.start,
    required this.delimiter,
    required this.bulletChar,
  }) : super(isContainer: true);

  final int contentIndent;
  final bool ordered;
  final int start;
  final String delimiter;
  final int bulletChar;
  final List<_OpenBlock> children = <_OpenBlock>[];
  bool hadContentLine = false;
  bool hadBlankBeforeChild = false;
  bool hasBlankBetweenChildren = false;
  bool startedBlank = false;
  bool closedBySecondBlank = false;
}

final class _FootnoteDefOpenBlock extends _OpenBlock {
  _FootnoteDefOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.label,
  }) : super(isContainer: true);

  final String label;
  final List<_OpenBlock> children = <_OpenBlock>[];
  bool hadBlankLine = false;
}

final class _ParagraphOpenBlock extends _OpenBlock {
  _ParagraphOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
  });

  /// While [rawContiguous], the text is the source run from [rawStart] to
  /// [rawEnd] (local offsets, exclusive end).
  int rawStart = -1;
  int rawEnd = -1;
  bool rawContiguous = false;
  int firstLineIndex = -1;
  int lineCount = 0;

  /// Once the lines stop being one contiguous run: `(start, end)` local source
  /// offsets of each run of lines, the text being the runs joined by `\n`
  /// (each joining `\n` is the source line end at its run's `end`).
  Int32List? _ranges;

  /// Number of `int` elements of [_ranges] in use (`2 * runs`).
  int _rangeLen = 0;

  /// Number of units of the text that link reference definitions consumed
  /// when [finalizedText] was last extracted.
  int linkDefPrefix = 0;
  String? finalizedText;
  bool hasDefListStarter = false;
  bool hasAbbrCandidate = false;

  /// The table this block became once a delimiter row confirmed it, or null
  /// while it is a paragraph.
  _OpenTable? table;

  /// Whether this block is a table ([table]).
  bool get isTable => table != null;

  /// Appends the line whose content is the local source range [segStart] to
  /// [segEnd] (exclusive, before its line end).
  void appendLine(String source, int segStart, int segEnd, int lineIdx) {
    if (lineCount == 0) {
      firstLineIndex = lineIdx;
      lineCount = 1;
      rawStart = segStart;
      rawEnd = segEnd;
      rawContiguous = true;
      return;
    }
    lineCount++;
    if (rawContiguous) {
      if (segStart == rawEnd + 1 && source.codeUnitAt(rawEnd) == 0x0A) {
        rawEnd = segEnd;
        return;
      }
      rawContiguous = false;
      _rangeLen = 0;
      _addRange(rawStart, rawEnd);
      _addRange(segStart, segEnd);
      return;
    }
    final Int32List ranges = _ranges!;
    final int lastEnd = ranges[_rangeLen - 1];
    if (segStart == lastEnd + 1 && source.codeUnitAt(lastEnd) == 0x0A) {
      ranges[_rangeLen - 1] = segEnd;
      return;
    }
    _addRange(segStart, segEnd);
  }

  void _addRange(int start, int end) {
    Int32List? ranges = _ranges;
    if (ranges == null) {
      ranges = _ranges = Int32List(8);
    } else if (_rangeLen + 2 > ranges.length) {
      final Int32List grown = Int32List(ranges.length << 1);
      grown.setRange(0, _rangeLen, ranges);
      ranges = _ranges = grown;
    }
    ranges[_rangeLen] = start;
    ranges[_rangeLen + 1] = end;
    _rangeLen += 2;
  }

  /// The paragraph's text before trailing trimming: the contiguous run, or
  /// the recorded runs joined by `\n`; empty when no line holds content.
  String buildText(String source) {
    if (rawContiguous) {
      return rawStart >= 0 && rawStart < rawEnd
          ? source.substring(rawStart, rawEnd)
          : '';
    }
    final Int32List? ranges = _ranges;
    if (ranges == null || _rangeLen == 0) {
      return '';
    }
    if (_rangeLen == 2) {
      return source.substring(ranges[0], ranges[1]);
    }
    if (_rangeLen == 4) {
      return '${source.substring(ranges[0], ranges[1])}\n'
          '${source.substring(ranges[2], ranges[3])}';
    }
    final StringBuffer sb = StringBuffer();
    for (int i = 0; i < _rangeLen; i += 2) {
      if (i > 0) {
        sb.writeCharCode(0x0A);
      }
      sb.write(source.substring(ranges[i], ranges[i + 1]));
    }
    return sb.toString();
  }

  /// The local source offset where the last line of the text [buildText]
  /// returns starts, [lineRanges] holding the local start and end of each
  /// source line: that line ends the last recorded run, which starts on it
  /// where its content does, or on an earlier line, in which case the run
  /// holds the whole of each later line ([appendLine] joins a line to the
  /// run before it only when the line starts right after that run's line
  /// end), so the last line's content starts where the line does.
  @pragma('vm:prefer-inline')
  int lastLineLocalStart(Int32List lineRanges) {
    final int runStart = rawContiguous ? rawStart : _ranges![_rangeLen - 2];
    final int lineStart = lineRanges[(firstLineIndex + lineCount - 1) * 2];
    return runStart > lineStart ? runStart : lineStart;
  }

  /// Keeps only the text positions [textStart] to [textEnd] (exclusive) of
  /// the text [buildText] returns, recording them as source runs.
  void keepTextRange(int textStart, int textEnd) {
    if (rawContiguous) {
      final int start = rawStart;
      rawStart = start + textStart;
      rawEnd = start + textEnd;
      return;
    }
    final Int32List ranges = _ranges!;
    final int oldLen = _rangeLen;
    int out = 0;
    int pos = 0;
    for (int i = 0; i < oldLen; i += 2) {
      final int start = ranges[i];
      final int end = ranges[i + 1];
      final int runEnd = pos + (end - start);
      final int from = textStart > pos ? textStart : pos;
      final int to = textEnd < runEnd ? textEnd : runEnd;
      if (from < to) {
        ranges[out] = start + (from - pos);
        ranges[out + 1] = start + (to - pos);
        out += 2;
      }
      pos = runEnd + 1;
      if (pos >= textEnd) {
        break;
      }
    }
    _rangeLen = out;
  }

  /// The map from the text [buildText] returns, less its first [dropPrefix]
  /// units, to the normalized source, as a block starting at [relativeTo]
  /// records it (see [recordedTextSourceMap]): returns its `textSegs` and
  /// leaves its `textStartRel` in [_BlockEngine._mapStartRel]; [engine] maps
  /// the local offsets this paragraph records.
  @pragma('vm:prefer-inline')
  Int32List? textMap(
    _BlockEngine engine,
    int relativeTo, {
    int dropPrefix = 0,
  }) {
    if (rawContiguous) {
      return engine._runMap(rawStart + dropPrefix, rawEnd, relativeTo);
    }
    return _runsMap(engine, relativeTo, dropPrefix);
  }

  /// [textMap] of a text recorded as runs.
  Int32List? _runsMap(_BlockEngine engine, int relativeTo, int dropPrefix) {
    final Int32List ranges = _ranges!;
    if (_rangeLen == 4 && dropPrefix == 0 && engine.sourceMap == null) {
      // Two runs: the first with the line end that joins them, then the
      // second.
      final int base = engine.baseOffset;
      final int firstStart = base + ranges[0];
      engine._mapStartRel = firstStart - relativeTo;
      return TextSourceMapBuilder.twoCopySegs(
        firstStart,
        ranges[1] - ranges[0] + 1,
        base + ranges[2],
        ranges[3] - ranges[2],
        relativeTo,
      );
    }
    final TextSourceMapBuilder builder = engine._emptyMapBuilder();
    for (int i = 0; i < _rangeLen; i += 2) {
      if (i > 0) {
        engine._appendSource(builder, ranges[i - 1], ranges[i - 1] + 1);
      }
      engine._appendSource(builder, ranges[i], ranges[i + 1]);
    }
    builder.dropPrefix(dropPrefix);
    return engine._builtMap(relativeTo);
  }

  @override
  bool get acceptsLines => true;
}

/// The table an open paragraph became: allocated only once a delimiter row
/// confirms it, so a paragraph that stays one holds a single null field for
/// it.
final class _OpenTable {
  _OpenTable(
    this.alignments,
    this.headerCells,
    this.cellSources, {
    this.tookId = false,
  });

  final List<TableAlignment> alignments;
  final List<String> headerCells;
  final List<List<String>> rows = <List<String>>[];

  /// Where the cells of [headerCells] and [rows] start in the source.
  final TableCellSources cellSources;

  /// Whether the paragraph took a new id as it became this table in place,
  /// an id past the one it opened with ([_BlockEngine._loopCounts]).
  final bool tookId;
}

final class _HeadingOpenBlock extends _OpenBlock {
  _HeadingOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.level,
    required this.rawText,
    required this.isSetext,
    this.explicitId,
    this.textStartRel = -1,
    this.textSegs,
  });

  final int level;
  final String rawText;
  final bool isSetext;
  final String? explicitId;

  /// [RawHeading.textStartRel], relative to [startOffset].
  final int textStartRel;

  /// [RawHeading.textSegs], relative to [startOffset].
  final Int32List? textSegs;
}

/// The lines of a block whose literal keeps each line's source after its
/// container prefixes: one contiguous source run while the lines are one,
/// then each line's local source range and the spaces it takes from a partly
/// consumed tab.
mixin _LineRecords {
  /// While [rawContiguous], the literal's lines are the source run from
  /// [rawStart] to [rawEnd] (local offsets, exclusive end).
  int rawStart = -1;
  int rawEnd = -1;
  bool rawContiguous = false;

  /// Once the lines stop being one contiguous run: the local source range
  /// `(start, end)` of each line, after the spaces it takes from a partly
  /// consumed tab.
  Int32List? _lines;

  /// Number of `int` elements of [_lines] in use (`2 * lines`).
  int _linesLen = 0;

  /// Once a line takes spaces from a partly consumed tab: at the index of
  /// each line's range in [_lines], the local offset of that tab and the
  /// number of those spaces (`0` for a line that takes none, and for a line
  /// past its end); null while no line takes any.
  Int32List? _pads;

  /// Number of lines recorded in [_lines].
  int get recordedLineCount => _linesLen >> 1;

  /// The local offset of the tab whose leading spaces line [line] of
  /// [_lines] starts with, or `-1` when it starts with none.
  int padTabOf(int line) => padWidthOf(line) == 0 ? -1 : _pads![line << 1];

  /// The number of leading spaces line [line] of [_lines] takes from a
  /// partly consumed tab.
  int padWidthOf(int line) {
    final Int32List? pads = _pads;
    final int at = (line << 1) + 1;
    return pads == null || at >= pads.length ? 0 : pads[at];
  }

  /// The local start offset of the source range of line [line] of [_lines].
  int lineStartOf(int line) => _lines![line << 1];

  /// The local exclusive end offset of the source range of line [line] of
  /// [_lines], which is that line's end.
  int lineEndOf(int line) => _lines![(line << 1) + 1];

  /// Appends the line whose content is the local source range [segStart] to
  /// [segEnd] (exclusive, ending at its line end).
  void appendLineRange(String source, int segStart, int segEnd) {
    if (rawStart < 0 && _lines == null) {
      rawStart = segStart;
      rawEnd = segEnd;
      rawContiguous = true;
      return;
    }
    if (rawContiguous &&
        segStart == rawEnd + 1 &&
        source.codeUnitAt(rawEnd) == 0x0A) {
      rawEnd = segEnd;
      return;
    }
    _materializeLines(source);
    _addLine(segStart, segEnd);
  }

  /// Appends the rest of [cursor]'s line: the spaces left of a partly
  /// consumed tab, then the source from the cursor to the line end.
  void appendLine(
    String source,
    _LineCursor cursor, {
    bool allowContiguous = true,
  }) {
    final int pad = cursor.pendingTabSpaces;
    if (allowContiguous && pad == 0) {
      appendLineRange(source, cursor.index, cursor.lineEnd);
      return;
    }
    _materializeLines(source);
    final int lineEnd = cursor.lineEnd;
    final int start = cursor.index < lineEnd ? cursor.index : lineEnd;
    if (pad > 0) {
      // A partly consumed tab is the unit before the cursor.
      _addPad(cursor.index - 1, pad);
    }
    _addLine(start, lineEnd);
  }

  /// Records the lines of the contiguous run, if any, in [_lines], once.
  void _materializeLines(String source) {
    if (_lines != null) {
      return;
    }
    rawContiguous = false;
    _lines = Int32List(8);
    if (rawStart < 0) {
      return;
    }
    int start = rawStart;
    while (true) {
      final int nl = start < rawEnd ? source.indexOf('\n', start) : -1;
      if (nl == -1 || nl >= rawEnd) {
        _addLine(start, rawEnd);
        return;
      }
      _addLine(start, nl);
      start = nl + 1;
    }
  }

  /// Records the local source range [start] to [end] of the next line.
  void _addLine(int start, int end) {
    Int32List lines = _lines!;
    if (_linesLen + 2 > lines.length) {
      final Int32List grown = Int32List(lines.length << 1)
        ..setRange(0, _linesLen, lines);
      lines = _lines = grown;
    }
    lines[_linesLen] = start;
    lines[_linesLen + 1] = end;
    _linesLen += 2;
  }

  /// Records that the next line [_addLine] records starts with [width]
  /// spaces from the partly consumed tab at local offset [tab].
  void _addPad(int tab, int width) {
    final int at = _linesLen;
    Int32List? pads = _pads;
    if (pads == null || pads.length < at + 2) {
      final int capacity = _lines!.length;
      final Int32List grown = Int32List(
        capacity >= at + 2 ? capacity : (at + 2) << 1,
      );
      if (pads != null) {
        grown.setRange(0, pads.length, pads);
      }
      pads = _pads = grown;
    }
    pads[at] = tab;
    pads[at + 1] = width;
  }

  /// The literal of the first [lineCount] recorded lines: each line's spaces
  /// from a partly consumed tab, then its source, then a line end.
  String recordedLiteral(String source, int lineCount) {
    int length = 0;
    for (int i = 0; i < lineCount; i++) {
      length += padWidthOf(i) + lineEndOf(i) - lineStartOf(i) + 1;
    }
    final Uint16List units = Uint16List(length);
    int j = 0;
    for (int i = 0; i < lineCount; i++) {
      for (int k = padWidthOf(i); k > 0; k--) {
        units[j++] = 0x20;
      }
      final int end = lineEndOf(i);
      for (int k = lineStartOf(i); k < end; k++) {
        units[j++] = source.codeUnitAt(k);
      }
      units[j++] = 0x0A;
    }
    return String.fromCharCodes(units);
  }
}

final class _CodeOpenBlock extends _OpenBlock with _LineRecords {
  _CodeOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.isFenced,
    this.fenceChar = 0,
    this.fenceLength = 0,
    this.fenceIndent = 0,
    this.info = '',
    this.codeUnitOffset = 0,
  });

  final bool isFenced;
  final int fenceChar;
  final int fenceLength;
  final int fenceIndent;
  final String info;
  final int codeUnitOffset;
  bool isClosed = false;

  @override
  bool get acceptsLines => true;
}

enum _MathDelimiterKind { dollar, bracket }

final class _MathOpenBlock extends _OpenBlock {
  _MathOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.kind,
    required this.singleLineLatex,
    String? firstLineLatex,
  }) : isClosed = singleLineLatex != null {
    if (firstLineLatex != null && firstLineLatex.isNotEmpty) {
      lines.add(firstLineLatex);
    }
  }

  final _MathDelimiterKind kind;
  final String? singleLineLatex;
  final List<String> lines = <String>[];
  bool isClosed;

  @override
  bool get acceptsLines => !isClosed;
}

final class _HtmlOpenBlock extends _OpenBlock with _LineRecords {
  _HtmlOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
    required this.blockType,
  });

  final int blockType;
  String? finalizedLiteral;

  /// [RawHtmlBlock.listAncestry] ([_BlockEngine._noteHtmlBlockNesting]).
  ListAncestry? listAncestry;

  /// The block's literal: its lines, each with its spaces from a partly
  /// consumed tab, joined by line ends, with one final line end; a lone line
  /// end with no line.
  String materializeLiteral(String source) {
    final String? cached = finalizedLiteral;
    if (cached != null) {
      return cached;
    }
    final String built;
    if (rawContiguous) {
      if (rawEnd < source.length && source.codeUnitAt(rawEnd) == 0x0A) {
        built = source.substring(rawStart, rawEnd + 1);
      } else {
        built = '${source.substring(rawStart, rawEnd)}\n';
      }
    } else {
      final int lineCount = recordedLineCount;
      built = lineCount == 0 ? '\n' : recordedLiteral(source, lineCount);
    }
    finalizedLiteral = built;
    return built;
  }

  @override
  bool get acceptsLines => true;
}

final class _ThematicBreakOpenBlock extends _OpenBlock {
  _ThematicBreakOpenBlock({
    required super.blockId,
    required super.startOffset,
    required super.startLine,
  });
}

/// Disjoint `<`-coalesced open intervals `(start, end)` (`end >= start + 2`)
/// backed by a reusable flat [Int32List].
///
/// Strictly overlapping intervals (`s_2 < e_1`) coalesce on insertion while
/// adjacent intervals (`s_2 == e_1`) stay separate so integer membership
/// `offset > s && offset < e` equals the exact union of inserted intervals.
final class _IntervalSet {
  Int32List _buf = Int32List(32);
  int _count = 0;

  void clear() {
    _count = 0;
  }

  @pragma('vm:never-inline')
  void add(int start, int end) {
    Int32List buf = _buf;
    final int n = _count;
    if (n > 0) {
      final int prevStart = buf[2 * (n - 1)];
      final int prevEnd = buf[2 * (n - 1) + 1];
      if (start >= prevStart) {
        if (start < prevEnd) {
          if (end > prevEnd) {
            buf[2 * (n - 1) + 1] = end;
          }
          return;
        }
      } else {
        int ins = n;
        while (ins > 0 && start < buf[2 * (ins - 1)]) {
          ins--;
        }
        if (ins > 0 && start < buf[2 * (ins - 1) + 1]) {
          ins--;
          start = buf[2 * ins];
          if (buf[2 * ins + 1] > end) {
            end = buf[2 * ins + 1];
          }
        }
        int mergeEnd = ins;
        while (mergeEnd < n && buf[2 * mergeEnd] < end) {
          if (buf[2 * mergeEnd + 1] > end) {
            end = buf[2 * mergeEnd + 1];
          }
          mergeEnd++;
        }
        if (mergeEnd == ins) {
          if (2 * n + 1 >= buf.length) {
            final Int32List grown = Int32List(buf.length * 2);
            grown.setRange(0, 2 * n, buf);
            buf = _buf = grown;
          }
          buf.setRange(2 * (ins + 1), 2 * (n + 1), buf, 2 * ins);
          buf[2 * ins] = start;
          buf[2 * ins + 1] = end;
          _count = n + 1;
        } else {
          buf[2 * ins] = start;
          buf[2 * ins + 1] = end;
          final int removed = mergeEnd - (ins + 1);
          if (removed > 0) {
            final int nextCount = n - removed;
            buf.setRange(2 * (ins + 1), 2 * nextCount, buf, 2 * mergeEnd);
            _count = nextCount;
          }
        }
        return;
      }
    }
    if (2 * n + 1 >= buf.length) {
      final Int32List grown = Int32List(buf.length * 2);
      grown.setRange(0, 2 * n, buf);
      buf = _buf = grown;
    }
    buf[2 * n] = start;
    buf[2 * n + 1] = end;
    _count = n + 1;
  }

  bool contains(int offset) {
    final int n = _count;
    if (n == 0) {
      return false;
    }
    final Int32List buf = _buf;
    int lo = 0;
    int hi = n - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      final int s = buf[2 * mid];
      final int e = buf[2 * mid + 1];
      if (offset <= s) {
        hi = mid - 1;
      } else if (offset >= e) {
        lo = mid + 1;
      } else {
        return true;
      }
    }
    return false;
  }
}

/// Streaming boundary-hazard store owned by `_BlockEngine` answering whether a
/// candidate offset is a final streaming boundary.
///
/// `_BlockEngine` populates this store under `reportBlockUse` from six parser
/// events:
///
/// 1. **Bounded failed multi-line math lookahead** (`(mathStart, abortEnd)`):
///    `_hasClosingMathLine` aborted on a `\n`-terminated blank line or
///    container-exit line. Because the lookahead failed, no math block opened
///    at `mathStart`; the open interval covers cuts strictly between the opener
///    and its aborting line without rejecting `mathStart` itself.
/// 2. **Unbounded failed multi-line math lookahead** (`(mathStart, 0x7FFFFFFF)`):
///    `_hasClosingMathLine` reached the end of input or an unterminated line
///    without finding a closer, so a later append can still supply a closing
///    delimiter and open math at `mathStart`. Because no math block has opened
///    at `mathStart`, the interval is open at `mathStart` (allowing a completed
///    list item before a sibling item starting at `mathStart` to freeze) and
///    rejects every offset strictly after `mathStart`.
/// 3. **Unterminated confirmed multi-line math lookahead**
///    (`(mathStart - 1, 0x7FFFFFFF)`): `_hasClosingMathLine` confirmed a
///    multi-line math opener on an unterminated last line. Extending that
///    unterminated line can turn the confirmation into a failure and merge the
///    opener at `mathStart` back into the preceding block or container, so the
///    hazard is unbounded and starts at `mathStart - 1` to reject the boundary
///    at `mathStart` itself as well as every offset after it.
/// 4. **Confirm-past-close multi-line math lookahead**
///    (`(mathStart - 1, confirmEnd)`): `_hasClosingMathLine` skipped a closing
///    delimiter on or inside a code fence and confirmed on a later
///    `\n`-terminated line past where `_tryCloseMathBlock` closes the block.
///    Because both the block boundary opened at `mathStart` and every block
///    boundary before `confirmEnd` depend on text up to `confirmEnd`, the
///    interval starts at `mathStart - 1` and ends at `confirmEnd`, rejecting
///    `mathStart` itself and every offset in `(mathStart, confirmEnd)`.
/// 5. **Unterminated table delimiter confirmation**
///    (`(tableStart - 1, 0x7FFFFFFF)`): `_tryConvertParagraphTailToTable`
///    converted a paragraph or paragraph tail into a table on an unterminated
///    delimiter row (`delimiterCursor.lineEnd >= source.length`). Extending
///    that unterminated line can invalidate the delimiter syntax or column
///    count and revert the table into paragraph text, so the hazard is
///    unbounded and starts at `tableStart - 1` to reject the boundary at
///    `tableStart` itself as well as every offset after it. Once the delimiter
///    row is `\n`-terminated, table existence never depends on text after it.
/// 6. **Context-dependent line start**
///    (`(lineStartOffset - 1, lineStartOffset + 1)`): the block or sibling list
///    item starting at `lineStartOffset` depended on preceding open state (a
///    paragraph-tail split table header whose line would open another block
///    from a fresh root, or a `>= 4`-space-indented line whose indented-code
///    starter was suppressed by a preceding table tip).
///
/// The two boundary queries differ only on event (1):
///
/// * [isFinalCutBoundary] rejects all six events (`_cutIntervals`), because a
///   settled top-level prefix retained across `replaceText` must never end
///   strictly between a failed math opener and its aborting line or at/within
///   any unfinalized block confirmation or context-dependent line start.
/// * [isFinalItemFreezeBoundary] rejects events (2), (3), (4), (5), and (6)
///   (`_freezeIntervals`), while treating event (1) as final: a math lookahead
///   whose abort was caused by a terminated blank line or by the container
///   ending at a terminated sibling item opener (such as `'- $$ 0\n- $$ 1\n'`)
///   cannot be undone by later appends, and `replaceText` clears frozen list
///   items and reparses the open list from `_settledBlocksOffset`. Keeping
///   `_freezeIntervals` separate prevents `<`-coalescing from fusing a bounded
///   item-exit interval `(s_0, e_0)` with the next item's unbounded interval
///   `(s_1, 0x7FFFFFFF)` across `s_1`.
final class _StreamingHazardStore {
  final _IntervalSet _cutIntervals = _IntervalSet();
  final _IntervalSet _freezeIntervals = _IntervalSet();

  void reset() {
    _cutIntervals.clear();
    _freezeIntervals.clear();
  }

  void recordBoundedFailedMathLookahead(int mathStart, int abortEnd) {
    _cutIntervals.add(mathStart, abortEnd);
  }

  void recordUnboundedFailedMathLookahead(int mathStart) {
    _cutIntervals.add(mathStart, 0x7FFFFFFF);
    _freezeIntervals.add(mathStart, 0x7FFFFFFF);
  }

  void recordUnterminatedConfirmedMathLookahead(int mathStart) {
    final int start = mathStart - 1;
    _cutIntervals.add(start, 0x7FFFFFFF);
    _freezeIntervals.add(start, 0x7FFFFFFF);
  }

  void recordConfirmPastCloseMathLookahead(int mathStart, int confirmEnd) {
    final int start = mathStart - 1;
    _cutIntervals.add(start, confirmEnd);
    _freezeIntervals.add(start, confirmEnd);
  }

  void recordUnterminatedTableConfirmation(int tableStart) {
    final int start = tableStart - 1;
    _cutIntervals.add(start, 0x7FFFFFFF);
    _freezeIntervals.add(start, 0x7FFFFFFF);
  }

  void recordContextLineHazard(int lineStartOffset) {
    final int start = lineStartOffset - 1;
    final int end = lineStartOffset + 1;
    _cutIntervals.add(start, end);
    _freezeIntervals.add(start, end);
  }

  /// Whether [cutOffset] is a final top-level Cut A or Cut B boundary.
  bool isFinalCutBoundary(int cutOffset) => !_cutIntervals.contains(cutOffset);

  /// Whether [itemStartOffset] is a final list item-start freeze boundary.
  bool isFinalItemFreezeBoundary(int itemStartOffset) =>
      !_freezeIntervals.contains(itemStartOffset);
}

final class _BlockEngine {
  _BlockEngine({
    required this.source,
    required this.lineCount,
    required this.baseOffset,
    required this.baseLine,
    required this.startLine,
    required this.options,
    required this.budgets,
    this.idPrefix = '',
    this.recordBoundaries = false,
    this.hasUnclosedFrontmatter = false,
    this.sourceMap,
  }) : _cursor = _LineCursor(source),
       _idPrefixGroupOffset = _computeIdPrefixGroupOffset(idPrefix),
       _foldsFigures = foldsFigureContainers(options),
       _hasTopLevelFinalizeOptions =
           options.definitionLists ||
           options.detailsBlocks ||
           foldsFigureContainers(options) ||
           options.alignedBlocks,
       _bracketDisplayMath =
           options.math && options.mathSyntax.readsBackslashForms,
       _fencedMath = options.math && options.mathSyntax.readsGithubForms,
       _topLevelAlertsOnly =
           options.alerts &&
           options.alertPlacement == MarkdownAlertPlacement.topLevel,
       _githubListNesting = options.listNesting == MarkdownListNesting.github;

  String source;
  int lineCount;
  int baseOffset;
  int baseLine;
  int startLine;
  final MarkdownOptions options;

  /// The document's control site ([Phase1Result.githubControlSite]): -1
  /// lets an author id read here skip its control replacement.
  int githubControlSite = 0;

  /// The map from positions in [source] to normalized-source offsets when
  /// [source] is not one contiguous source run (a definition body, its
  /// lines' indentation and container prefixes removed), or null when
  /// position `p` is source offset `baseOffset + p`. Every source offset the
  /// engine forms goes through [_mappedStartOf] or [_mappedEndOf]: through
  /// [_src] or [_srcEnd], or with this field read once ahead of a line loop
  /// (the line loop of [processLines] and the look-ahead of
  /// [_hasClosingMathLine]); every map it records goes through
  /// [_appendSource] or [_runMap].
  final TextSourceMap? sourceMap;

  /// The normalized-source offset of position [local] of [source].
  @pragma('vm:prefer-inline')
  int _src(int local) => _mappedStartOf(sourceMap, baseOffset, local);

  /// The normalized-source exclusive end offset of exclusive end [local] in
  /// [source].
  @pragma('vm:prefer-inline')
  int _srcEnd(int local) => _mappedEndOf(sourceMap, baseOffset, local);

  /// Appends to [builder] the source of the positions [segStart] to [segEnd]
  /// (exclusive) of [source].
  void _appendSource(TextSourceMapBuilder builder, int segStart, int segEnd) {
    final TextSourceMap? map = sourceMap;
    if (map == null) {
      builder.copy(baseOffset + segStart, segEnd - segStart);
    } else {
      builder.slice(map, segStart, segEnd);
    }
  }

  /// The `textStartRel` of the map the last call that records a text map
  /// made (see [recordedTextSourceMap]); such a call returns the map's
  /// `textSegs`.
  int _mapStartRel = 0;

  /// The map of the text that is the positions [start] to [end] (exclusive)
  /// of [source], as a block starting at [relativeTo] records it: returns
  /// its `textSegs`, its `textStartRel` in [_mapStartRel].
  @pragma('vm:prefer-inline')
  Int32List? _runMap(int start, int end, int relativeTo) {
    if (sourceMap == null) {
      _mapStartRel = baseOffset + start - relativeTo;
      return null;
    }
    return _mappedRunMap(start, end, relativeTo);
  }

  /// [_runMap] through [sourceMap].
  Int32List? _mappedRunMap(int start, int end, int relativeTo) {
    final TextSourceMapBuilder builder = _emptyMapBuilder();
    _appendSource(builder, start, end);
    return _builtMap(relativeTo);
  }

  /// The builder this engine forms the maps it records with, one at a time,
  /// emptied for the next one.
  final TextSourceMapBuilder _mapBuilder = TextSourceMapBuilder();

  /// [_mapBuilder], emptied.
  TextSourceMapBuilder _emptyMapBuilder() => _mapBuilder..reset();

  /// The map [_mapBuilder] holds, as a block starting at [relativeTo]
  /// records it: returns its `textSegs`, its `textStartRel` in
  /// [_mapStartRel].
  Int32List? _builtMap(int relativeTo) {
    final TextSourceMapBuilder builder = _mapBuilder;
    _mapStartRel = builder.startRelativeTo(relativeTo);
    return builder.buildSegs(relativeTo: relativeTo);
  }

  /// The map of the text range [textStart] to [textEnd] (exclusive) of the
  /// text whose map a block starting at [relativeTo] records as
  /// [textStartRel] and [textSegs], recorded the same way: returns its
  /// `textSegs`, its `textStartRel` in [_mapStartRel] (`-1` when
  /// [textStartRel] is negative, no map recorded). A text that keeps one
  /// range of another keeps that range's source.
  Int32List? _sliceRecordedMap(
    int relativeTo,
    int textStartRel,
    Int32List? textSegs,
    int textStart,
    int textEnd,
  ) {
    if (textStartRel < 0) {
      _mapStartRel = -1;
      return null;
    }
    if (textSegs == null) {
      _mapStartRel = textStartRel + textStart;
      return null;
    }
    _emptyMapBuilder().sliceRecorded(relativeTo, textSegs, textStart, textEnd);
    return _builtMap(relativeTo);
  }

  /// [_sliceRecordedMap] of [paragraph]'s recorded map.
  Int32List? _sliceParagraphMap(
    RawParagraph paragraph,
    int textStart,
    int textEnd,
  ) => _sliceRecordedMap(
    paragraph.span.startOffset,
    paragraph.textStartRel,
    paragraph.textSegs,
    textStart,
    textEnd,
  );

  /// The map of the text made of the lines of the text whose map a block
  /// starting at [relativeTo] records as [textStartRel] and [textSegs] whose
  /// `(start, end)` positions [keptLines] holds, joined by `\n`, recorded the
  /// same way: returns its `textSegs`, its `textStartRel` in [_mapStartRel].
  /// Each line keeps its source, and the `\n` that joins two kept lines is
  /// the line end after the first of them.
  Int32List? _keptLinesMap(
    int relativeTo,
    int textStartRel,
    Int32List? textSegs,
    Int32List keptLines,
  ) {
    final int base = _recordedMapBase(relativeTo, textStartRel, textSegs);
    final TextSourceMapBuilder builder = _emptyMapBuilder();
    for (int i = 0; i < keptLines.length; i += 2) {
      if (i > 0) {
        builder.sliceRecorded(
          base,
          textSegs,
          keptLines[i - 1],
          keptLines[i - 1] + 1,
        );
      }
      builder.sliceRecorded(base, textSegs, keptLines[i], keptLines[i + 1]);
    }
    return _builtMap(relativeTo);
  }

  /// Whether Markdown written between `<figure>` and `</figure>` lines folds
  /// into a figure ([foldsFigureContainers]); every figure-container read of
  /// this parser reads it.
  final bool _foldsFigures;

  /// Whether [options] turn on an extension whose state
  /// [_onTopLevelBlockFinalized] keeps: definition lists, or the details,
  /// figure, or aligned HTML containers. With all four off the hook only
  /// clears a definition-list flag that is never set.
  final bool _hasTopLevelFinalizeOptions;

  /// Whether `\[...\]` lines open display math.
  final bool _bracketDisplayMath;

  /// Whether a fenced `math` code block is display math.
  final bool _fencedMath;

  /// Whether alerts are extracted from top-level blockquotes only
  /// ([MarkdownAlertPlacement.topLevel]).
  final bool _topLevelAlertsOnly;

  /// Whether lists nest as GitHub draws them ([MarkdownListNesting.github]),
  /// so a list open checks whether it is over-deep.
  final bool _githubListNesting;

  /// Whether a top-level block of this parse was marked
  /// [rawBlockMayHoistLists].
  bool _anyMayHoistLists = false;

  /// The block [_stackListAncestry] last found GitHub's list nesting marks.
  _OpenBlock? _nestingHost;

  /// The block GitHub's list nesting marks for the HTML block this parse
  /// opened last under it with HTML resolved at parse time
  /// ([_noteHtmlBlockNesting]), or null before one opens. Every block opened
  /// after the last top-level block started is inside it, so that block
  /// holds such an HTML block exactly when it is this one.
  _OpenBlock? _lastHtmlNestingHost;

  /// Whether a footnote definition of this parse was marked
  /// [rawBlockMayHoistLists].
  bool _anyDefinitionMayHoistLists = false;

  /// The options a definition body parses with: [options] without
  /// definition lists or frontmatter, and with alerts only where they may
  /// stand below the top level.
  late final MarkdownOptions _definitionBodyOptions = options.copyWith(
    definitionLists: false,
    frontmatter: false,
    alerts: options.alerts && !_topLevelAlertsOnly,
  );
  final MarkdownBudgets budgets;
  String idPrefix;
  bool recordBoundaries;
  bool hasUnclosedFrontmatter;
  int _idPrefixGroupOffset;
  final _LineCursor _cursor;
  _LineCursor? _lookaheadCursor;

  bool _inTopLevelDefList = false;
  int _htmlContainerState = 0;

  /// Streaming only (a recording tail parse): per root-child slot, the
  /// blocks opened once that top-level block closed (`2 * slot`) and whether
  /// a definition list or an HTML container was still open after it
  /// (`2 * slot + 1`), written when a stack pop leaves only the root. A
  /// removed and replaced child's slot is rewritten when its replacement
  /// closes.
  Int32List? topCloseLog;
  int topCloseCount = 0;

  /// Top-level slots used before [baseOffset]: a streaming tail parse
  /// keeps at most `maxBlocks` minus these top-level blocks.
  int topSlotsBefore = 0;

  /// The value [_blockCount] started at for this parse.
  int _blockCountStart = 0;

  /// The document offset of the line where the line loop stopped at the
  /// block budget, when that line is terminated; -1 otherwise.
  int _terminatedStopOffset = -1;

  /// Where the first line the block budget left out starts ([_refuseAt]),
  /// as [Phase1Result.omittedFromOffset] gives it, or -1 while nothing is
  /// left out.
  int _refusedOffset = -1;

  /// That line, as [Phase1Result.omittedFromLine] gives it.
  int _refusedLine = 0;

  /// Where the line the line loop is incorporating starts, which a refusal
  /// in [_canOpenBlock] records, in the coordinates
  /// [Phase1Result.omittedFromOffset] gives, when the block budget is
  /// within reach of that line ([_recordLineForRefusal]); -1 otherwise and
  /// outside the line loop, where [_canOpenBlock] records nothing.
  int _loopLineOffset = -1;

  /// The line of the line the line loop is incorporating, in the
  /// coordinates [Phase1Result.omittedFromLine] gives, when
  /// [_loopLineOffset] is set.
  int _loopLineNumber = 0;

  /// The block count from which a line can reach the block budget: the
  /// line loop records a line for a refusal ([_recordLineForRefusal]) and
  /// checks whether it stops only at a line that starts with at least this
  /// many blocks opened. A line charges at most two blocks for each
  /// container it opens, and opens a container only below
  /// `budgets.maxNestingDepth`, plus one leaf, so a line that starts below
  /// it never meets a refusal. A refusal sets it to 0, so the loop checks
  /// every line after one.
  int _refusalReachFrom = 0;

  /// Whether a line loop is running, which a refusal in [_canOpenBlock]
  /// asserts only a line recorded for a refusal meets.
  bool _inLineLoop = false;

  /// The open blocks below the root when the line [_loopLineNumber]
  /// started and their ends then, two integers each, kept by
  /// [_recordLineForRefusal]: a refusal of that line ends every container
  /// it continued where it ended before it ([_dropRefusedLine]). Made at the
  /// first line recorded for a refusal, so a parse that never comes within
  /// reach of the block budget makes neither list.
  List<_OpenBlock>? _lineStartStack;
  List<int>? _lineStartEnds;

  /// The ids the line loop gave, which [finalize] keeps before it builds
  /// the top-level blocks, as building takes ids of its own for the
  /// containers it extracts; a top-level slot cut lowers it to the ids of
  /// the blocks it keeps.
  int _idCountAfterLoop = 0;

  /// The blocks the line loop opened, which [finalize] keeps before the
  /// definition-list pass changes the count; a cut at the omitted rest
  /// returns those of the top-level blocks at or after it
  /// ([_cutAtOmittedRest]).
  int _blockCountAfterLoop = 0;

  /// The document line whose first block open [_noteLineOpen] kept, or 0.
  int _lineOpenLine = 0;

  /// The block that line first opened a block into, and the flag
  /// [_noteLineOpen] keeps for it.
  _OpenBlock? _lineOpenParent;
  bool _lineOpenParentFlag = false;

  /// Whether [finalize] fills [blockUse] (streaming tail parses).
  bool reportBlockUse = false;

  /// Whether the list the source's first line opens at the root starts
  /// loose: the source continues a list whose earlier items, outside it,
  /// make it loose.
  bool looseLeadingList = false;

  /// The link labels and abbreviation keys defined before the source, which
  /// the caps on both count ([DefinitionKeySeed]), or null when the source
  /// starts the document.
  DefinitionKeySeed? keySeed;

  /// Whether a caller reads the abbreviation definitions taken
  /// ([_abbreviationLog]) whatever [_logsAbbreviations] needs.
  bool logsAbbreviationsForCaller = false;

  /// The keys [_abbreviations] holds that [keySeed] holds too, which the
  /// cap on abbreviation keys has counted already.
  int _seededAbbreviationKeys = 0;

  /// Two integers per top-level block of the last result: blocks opened
  /// through it and top-level slots it used. Filled when [reportBlockUse].
  Int32List? blockUse;

  /// Per top-level block of the last result, the [topCloseLog] flag of the
  /// last root slot it covers (`1` while a definition list or HTML
  /// container is open after it). Filled when [reportBlockUse].
  Uint8List? blockOpenAfter;

  /// The root-child index of each built top-level entry (-1 for
  /// frontmatter), filled by [finalize] when [reportBlockUse].
  Int32List? _entryRoots;

  /// The root children [finalize] built a block from.
  int builtRootCount = 0;

  /// Pairs of (start offset, blocks opened after it was built) for the
  /// definition lists the post-pass built, when [reportBlockUse].
  Int32List? _defListUse;
  int _defListUseCount = 0;

  /// Streaming boundary-hazard store populated when [reportBlockUse] is true.
  _StreamingHazardStore? _hazards;

  /// Metadata for the exact [RawList] ending `Phase1Result.blocks` when that
  /// list is `_root.children.last` with at least two items, or `null` when
  /// [reportBlockUse] is off or the parse does not end in such a list.
  TrailingListMeta? _trailingListMeta;
  Int32List? _trailingListBlocksScratch;

  /// Top-level blocks opened so far.
  int get rootChildCount => _root.children.length;

  /// Writes the close log entry of the top-level block closing now, the
  /// root's last child.
  @pragma('vm:never-inline')
  void _logTopClose() {
    final int slot = _root.children.length - 1;
    Int32List log = topCloseLog!;
    if (2 * slot + 1 >= log.length) {
      final Int32List grown = Int32List(2 * slot + 64)
        ..setRange(0, log.length, log);
      topCloseLog = log = grown;
    }
    log[2 * slot] = _blockCount;
    log[2 * slot + 1] = (_inTopLevelDefList || _htmlContainerState != 0)
        ? 1
        : 0;
    if (slot + 1 > topCloseCount) {
      topCloseCount = slot + 1;
    }
  }

  /// Whether the first line [processLines] records at follows a blank line.
  bool _afterBlankLine = true;

  /// Whether the blank run the first line [processLines] records at belongs
  /// to already holds a record (the document-start record).
  bool _recordedIdleInBlankRun = false;
  int _lastRecordedOffset = -1;
  int _boundaryCount = 0;
  int _firstBoundaryOffset = 0;
  int _firstBoundaryLine = 0;
  int _firstBoundaryBlockIdx = 0;

  /// Blocks opened before the first record: 0 from the document start, the
  /// seeded count and what the tail opened before it in a streaming tail.
  int _firstBoundaryBlocksBefore = 0;
  Int32List? _boundaryBuffer;

  /// The records buffer of the last parse that reported its block use, kept
  /// for the next such parse to fill: a streaming parse's records are read
  /// before the next parse starts. A parse that does not report its block
  /// use takes a buffer of its own, which its resumable table keeps.
  Int32List? _spareBoundaryBuffer;
  Int32List? _finalizedDirtyBoundaries;

  /// Blocks the definition-list pass has opened so far, which every
  /// boundary record after those definition lists counts as before it.
  int _defListBlocksAdded = 0;

  /// First boundary record slot the definition-list pass has not yet
  /// credited with [_defListBlocksAdded].
  int _defListRecordSlot = 0;

  bool _lazyScanningActive = false;
  int _lazyScanCursor = 0;
  int _lazyScanStep = 4;
  Int32List? _lazyLineRanges;

  void reset({
    required String source,
    required int lineCount,
    required int baseOffset,
    required int baseLine,
    required int startLine,
    required String idPrefix,
    bool recordBoundaries = false,
    bool hasUnclosedFrontmatter = false,
  }) {
    this.source = source;
    this.lineCount = lineCount;
    this.baseOffset = baseOffset;
    this.baseLine = baseLine;
    this.startLine = startLine;
    this.idPrefix = idPrefix;
    this.recordBoundaries = recordBoundaries;
    this.hasUnclosedFrontmatter = hasUnclosedFrontmatter;
    _idPrefixGroupOffset = _computeIdPrefixGroupOffset(idPrefix);
    _cursor.source = source;
    _lookaheadCursor?.source = source;
    _root
      ..children.clear()
      ..endsWithBlank = false
      ..endOffset = 0
      ..endLine = 1;
    _stack.clear();
    _lastHtmlNestingHost = null;
    _linkDefinitions = null;
    _footnoteDefs = null;
    _abbreviations = null;
    _abbreviationLog = null;
    _seededAbbreviationKeys = 0;
    _idCounter = 0;
    firstBlockId = null;
    _blockCount = 0;
    _blockCountStart = 0;
    _terminatedStopOffset = -1;
    _refusedOffset = -1;
    _refusedLine = 0;
    _loopLineOffset = -1;
    _inLineLoop = false;
    _lineOpenLine = 0;
    _lineOpenParent = null;
    _defListUseCount = 0;
    _subIdCounter = 0;
    _budgetExceeded = false;
    _hasHeading = false;
    _hasPotentialDefList = false;
    _hasTopLevelHtmlBlock = false;
    _inTopLevelDefList = false;
    _htmlContainerState = 0;
    // Only recording reads these, so a non-recording reuse skips them. The
    // boundary buffer and the definition-list credit state are read by the
    // definition-list pass on every parse and are always reset.
    if (recordBoundaries) {
      _afterBlankLine = true;
      _recordedIdleInBlankRun = false;
      _lastRecordedOffset = -1;
      _boundaryCount = 0;
      _firstBoundaryOffset = 0;
      _firstBoundaryLine = 0;
      _firstBoundaryBlockIdx = 0;
      _finalizedDirtyBoundaries = null;
    }
    _boundaryBuffer = null;
    _defListBlocksAdded = 0;
    _defListRecordSlot = 0;
    _lazyScanningActive = false;
    _lazyScanCursor = 0;
    _lazyScanStep = 4;
    _failedDollarSearchContainer = null;
    _failedDollarSearchLimit = -1;
    _failedBracketSearchContainer = null;
    _failedBracketSearchLimit = -1;
    _allContainersMatched = true;
    _atxLevel = 0;
    _atxContent = '';
    _atxExplicitId = null;
    _atxContentStart = 0;
    _explicitText = '';
    _explicitId = null;
    _listOrdered = false;
    _listStart = 1;
    _listDelimiter = '';
    _listBulletChar = 0;
    _listIndent = 0;
    _listMarkerChars = 0;
    _listPadding = 0;
    _listSpacesConsumed = 0;
  }

  static final Uint8List _blockStarterLut = _buildBlockStarterLut();

  static Uint8List _buildBlockStarterLut() {
    final Uint8List lut = Uint8List(128);
    lut[0x3E] = 1; // '>'
    lut[0x23] = 1; // '#'
    lut[0x60] = 1; // '`'
    lut[0x7E] = 1; // '~'
    lut[0x24] = 1; // '$'
    lut[0x5C] = 1; // '\'
    lut[0x3C] = 1; // '<'
    lut[0x3D] = 1; // '='
    lut[0x2D] = 1; // '-'
    lut[0x7C] = 1; // '|'
    lut[0x3A] = 1; // ':'
    lut[0x2A] = 1; // '*'
    lut[0x5F] = 1; // '_'
    lut[0x5B] = 1; // '['
    lut[0x2B] = 1; // '+'
    for (int c = 0x30; c <= 0x39; c++) {
      lut[c] = 1; // '0'..'9'
    }
    return lut;
  }

  /// Whether a line whose first unit is [cu] opens a paragraph at the top
  /// level of a parse with no block start to try: the unit is neither a
  /// space, a tab or another control unit nor one that can begin a block.
  @pragma('vm:prefer-inline')
  static bool _opensParagraph(int cu) =>
      cu > 0x20 && (cu >= 128 || _blockStarterLut[cu] == 0);

  final _DocOpenBlock _root = _DocOpenBlock();
  final List<_OpenBlock> _stack = <_OpenBlock>[];
  Map<String, MarkdownLinkDefinition>? _linkDefinitions;
  Map<String, RawFootnoteDef>? _footnoteDefs;
  Map<String, String>? _abbreviations;

  /// Every abbreviation definition [_abbreviations] took, in order: its
  /// abbreviation, its title and the document offset where its line
  /// starts, so a cut at the omitted rest can take back those past it
  /// ([_cutAtOmittedRest]). Null until a definition is taken, and while
  /// [_logsAbbreviations] is false.
  List<(String, String, int)>? _abbreviationLog;

  /// Whether the definitions [_abbreviations] takes are logged: when a
  /// caller reads them ([logsAbbreviationsForCaller]), and when the
  /// definition-list pass runs, as only a refusal of that pass leaves
  /// definitions past the rest (building the top-level blocks takes them
  /// from blocks the line loop kept).
  bool get _logsAbbreviations =>
      logsAbbreviationsForCaller ||
      (options.definitionLists && _hasPotentialDefList);

  int _idCounter = 0;

  /// The id the first block this engine opens takes in place of one with
  /// [idPrefix], or null when that block takes one with [idPrefix] too.
  String? firstBlockId;
  int _blockCount = 0;
  int _subIdCounter = 0;
  bool _budgetExceeded = false;
  bool _hasHeading = false;
  bool _hasPotentialDefList = false;
  bool _hasTopLevelHtmlBlock = false;
  _OpenBlock? _failedDollarSearchContainer;
  int _failedDollarSearchLimit = -1;
  _OpenBlock? _failedBracketSearchContainer;
  int _failedBracketSearchLimit = -1;

  // Scratch match fields to avoid short-lived wrapper object allocations on
  // headings and list markers.
  int _atxLevel = 0;
  String _atxContent = '';
  String? _atxExplicitId;

  /// Local source offset at which the last matched ATX heading's content
  /// starts; its text is the source run from there.
  int _atxContentStart = 0;
  String _explicitText = '';
  String? _explicitId;
  bool _listOrdered = false;
  int _listStart = 1;
  String _listDelimiter = '';
  int _listBulletChar = 0;
  int _listIndent = 0;
  int _listMarkerChars = 0;
  int _listPadding = 0;
  int _listSpacesConsumed = 0;

  int _lineNumber(int lineIdx) => startLine + lineIdx;

  // A full parse (no [idPrefix], so no [firstBlockId]) takes its ids from
  // the precomputed table without reading [firstBlockId].
  String _nextId() {
    final int idx = ++_idCounter;
    if (_idPrefixGroupOffset >= 0 && idx <= _precomputedSettledIdsPerGroup) {
      final String? first = idx == 1 ? firstBlockId : null;
      if (first != null) {
        return first;
      }
      final int slot = _idPrefixGroupOffset + idx - 1;
      return slot < _precomputedSettledTotalSlots
          ? _precomputedSettledBlockIds[slot]
          : _precomputedIncBlockIds[slot - _precomputedSettledTotalSlots];
    }
    if (idPrefix.isEmpty && idx < _precomputedBlockIds.length) {
      return _precomputedBlockIds[idx];
    }
    final String? first = idx == 1 ? firstBlockId : null;
    if (first != null) {
      return first;
    }
    return _prefixedBlockId(idPrefix, idx);
  }

  /// Whether [count] more blocks fit `budgets.maxBlocks`. A refusal during
  /// the line loop records the line being incorporated as the first omitted
  /// line and drops what that line did before the refusal
  /// ([_dropRefusedLine]); every caller then returns without adding the
  /// line anywhere. The test is made in place and a refusal out of line
  /// ([_refuseBlock]).
  @pragma('vm:prefer-inline')
  bool _canOpenBlock([int count = 1]) {
    if (_blockCount + count > budgets.maxBlocks) {
      _refuseBlock();
      return false;
    }
    return true;
  }

  /// Records a refusal of [_canOpenBlock].
  @pragma('vm:never-inline')
  void _refuseBlock() {
    _budgetExceeded = true;
    _refusalReachFrom = 0;
    assert(
      _loopLineOffset >= 0 || !_inLineLoop,
      'a line that meets a refusal starts within reach of the budget',
    );
    if (_loopLineOffset >= 0) {
      _refuseAt(_loopLineOffset, _loopLineNumber);
      _dropRefusedLine(_loopLineNumber);
    }
  }

  /// Undoes what the refused document line [line] did before its refusal,
  /// so the open blocks are those the lines before it left: the blocks it
  /// opened leave their parents and the block count and ids, the parent it
  /// first added to (or the list it reopened) gets back the flag closing it
  /// reads ([_noteLineOpen]), and every container it continued ends where
  /// it ended when the line started ([_recordLineForRefusal]). The blocks
  /// it closed stay closed, as the end of the source would close them; a
  /// list it reopened closes again there, which its first close already
  /// decided.
  @pragma('vm:never-inline')
  void _dropRefusedLine(int line) {
    int dropped = 0;
    while (_stack.length > 1) {
      final _OpenBlock top = _stack[_stack.length - 1];
      if (top.startLine != line) {
        break;
      }
      _stack.removeLast();
      final _OpenBlock parent = _stack[_stack.length - 1];
      switch (parent) {
        case _ListOpenBlock():
          parent.items.removeLast();
        case _ListItemOpenBlock():
          parent.children.removeLast();
        case _DocOpenBlock():
          parent.children.removeLast();
        case _BlockQuoteOpenBlock():
          parent.children.removeLast();
        case _FootnoteDefOpenBlock():
          parent.children.removeLast();
        default:
          assert(false, 'a block opened on a line has a container parent');
      }
      dropped++;
    }
    _blockCount -= dropped;
    _idCounter -= dropped;
    if (_lineOpenLine == line) {
      final bool flag = _lineOpenParentFlag;
      switch (_lineOpenParent) {
        case final _ListItemOpenBlock item:
          item.hasBlankBetweenChildren = flag;
        case final _ListOpenBlock list:
          list.tight = flag;
        default:
          break;
      }
      _lineOpenLine = 0;
      _lineOpenParent = null;
    }
    for (int d = 1; d < _stack.length; d++) {
      final _OpenBlock block = _stack[d];
      if (block.endLine == line && block.startLine < line) {
        // Only matching a container extends it over the line, so the block
        // was open when the line started.
        final int at = _lineStartStack?.indexOf(block) ?? -1;
        assert(at >= 0, 'a container the line continued was open before it');
        if (at >= 0) {
          final List<int> ends = _lineStartEnds!;
          block.endOffset = ends[2 * at];
          block.endLine = ends[2 * at + 1];
        }
      }
    }
  }

  /// Starts a line loop: a line is recorded for a refusal, and checked for
  /// a stop at the budget, only from [_refusalReachFrom] blocks on.
  void _beginLineLoop() {
    _inLineLoop = true;
    final int maxBlocks = budgets.maxBlocks;
    final int depth = budgets.maxNestingDepth < 0 ? 0 : budgets.maxNestingDepth;
    _refusalReachFrom = _budgetExceeded || depth >= maxBlocks
        ? 0
        : maxBlocks - 2 * depth - 2;
  }

  /// Ends a line loop, after which a refusal records no line.
  void _endLineLoop() {
    _inLineLoop = false;
    _loopLineOffset = -1;
    final List<_OpenBlock>? starts = _lineStartStack;
    if (starts != null && starts.isNotEmpty) {
      starts.clear();
      _lineStartEnds!.clear();
    }
  }

  /// Records the line the line loop is about to incorporate, which starts
  /// at [offset] on [line], for a refusal it may meet: where it starts, and
  /// the open blocks with their ends, which a refusal restores for the
  /// containers the line continued ([_dropRefusedLine]). Runs only for a
  /// line that starts within reach of the block budget
  /// ([_refusalReachFrom]); from then on [_noteLineOpen] keeps the first
  /// block open of each line.
  @pragma('vm:never-inline')
  void _recordLineForRefusal(int offset, int line) {
    assert(() {
      _linesRecordedForRefusal.current?.count++;
      return true;
    }());
    _loopLineOffset = offset;
    _loopLineNumber = line;
    final List<_OpenBlock> stack = _stack;
    final List<_OpenBlock> starts = (_lineStartStack ??= <_OpenBlock>[])
      ..clear();
    final List<int> ends = (_lineStartEnds ??= <int>[])..clear();
    for (int d = 1; d < stack.length; d++) {
      final _OpenBlock block = stack[d];
      starts.add(block);
      ends
        ..add(block.endOffset)
        ..add(block.endLine);
    }
  }

  /// Keeps what [_dropRefusedLine] restores when the line it is given, a
  /// line recorded for a refusal ([_recordLineForRefusal]), opens its first
  /// block into [parent]: [parent] and the flag a block open sets
  /// on it that closing it reads, an item's blank line between children or
  /// a list's tightness. The flags a block open sets for the lines after it
  /// need nothing, as no line follows a refusal. Later opens on the same
  /// line add to blocks that line opened, which the drop removes whole.
  @pragma('vm:prefer-inline')
  void _noteLineOpen(_OpenBlock parent, int line) {
    if (_lineOpenLine == line) {
      return;
    }
    _lineOpenLine = line;
    _lineOpenParent = parent;
    _lineOpenParentFlag = switch (parent) {
      _ListItemOpenBlock() => parent.hasBlankBetweenChildren,
      _ListOpenBlock() => parent.tight,
      _ => false,
    };
  }

  /// Records that `budgets.maxBlocks` leaves out the source from the line
  /// at [offset] and [line] (in the coordinates
  /// [Phase1Result.omittedFromOffset] gives) to the end. Of every call in a
  /// parse the one with the smallest offset holds, so the result names the
  /// first omitted line.
  @pragma('vm:never-inline')
  void _refuseAt(int offset, int line) {
    if (_refusedOffset < 0 || offset < _refusedOffset) {
      _refusedOffset = offset;
      _refusedLine = line;
    }
  }

  /// Records the first line at or after [lineIdx] that holds a character
  /// other than a space or a tab, where the line loop stops at the block
  /// budget with nothing refused, or nothing when no such line follows.
  /// [lineRanges] is null when the lines are scanned lazily.
  @pragma('vm:never-inline')
  void _refuseFirstTextLineFrom(Int32List? lineRanges, int lineIdx) {
    for (int j = lineIdx; ; j++) {
      if (j >= lineCount &&
          (lineRanges != null || !_scanMoreLines(lineCount + 64))) {
        return;
      }
      final Int32List ranges = lineRanges ?? _lazyLineRanges!;
      final int lineStart = ranges[j * 2];
      if (!_isBlankLineRange(source, lineStart, ranges[j * 2 + 1])) {
        _refuseAt(_src(lineStart), _lineNumber(j));
        return;
      }
    }
  }

  /// The document line of the last character of [source]: the end line of a
  /// span that reaches its end.
  int _sourceEndLine() {
    final String src = source;
    final int srcLen = src.length;
    int newlines = 0;
    for (int i = 0; i < srcLen; i++) {
      if (src.codeUnitAt(i) == 0x0A) {
        newlines++;
      }
    }
    return srcLen > 0 && src.codeUnitAt(srcLen - 1) == 0x0A
        ? baseLine + newlines - 1
        : baseLine + newlines;
  }

  @pragma('vm:prefer-inline')
  bool get _hasTrailingTopLevelList =>
      _root.children.isNotEmpty && _root.children.last is _ListOpenBlock;

  @pragma('vm:prefer-inline')
  bool get _isIdleAtLineBoundary =>
      !hasUnclosedFrontmatter &&
      !_budgetExceeded &&
      _blockCount < budgets.maxBlocks &&
      _stack.length == 1 &&
      !_inTopLevelDefList &&
      _htmlContainerState == 0 &&
      !_hasTrailingTopLevelList;

  void _recordBoundary(int offset, int line) {
    final int count = _boundaryCount;
    if (count == 0) {
      _firstBoundaryOffset = offset;
      _firstBoundaryLine = line;
      _firstBoundaryBlocksBefore = _blockCount;
      _boundaryCount = 1;
      _lastRecordedOffset = offset;
      return;
    }
    Int32List? buf = _boundaryBuffer;
    final int slot = count * boundaryRecordStride;
    if (buf == null) {
      final Int32List? spare = reportBlockUse ? _spareBoundaryBuffer : null;
      if (spare != null) {
        _spareBoundaryBuffer = null;
        buf = spare;
      } else {
        buf = Int32List(_initialBoundaryInts());
      }
      buf[0] = _firstBoundaryOffset;
      buf[1] = _firstBoundaryLine;
      buf[boundaryBlocksBeforeSlot] = _firstBoundaryBlocksBefore;
      _boundaryBuffer = buf;
    } else if (slot + boundaryRecordStride > buf.length) {
      final Int32List grown = Int32List(buf.length * 2);
      grown.setRange(0, slot, buf);
      buf = grown;
      _boundaryBuffer = grown;
    }
    buf[slot] = offset;
    buf[slot + 1] = line;
    buf[slot + boundaryBlocksBeforeSlot] = _blockCount;
    _boundaryCount = count + 1;
    _lastRecordedOffset = offset;
  }

  /// The length of a new boundary records buffer: room for a record per
  /// four lines, from 16 to 256 records, or 8 while lines are scanned
  /// lazily.
  int _initialBoundaryInts() {
    int records;
    if (_lazyScanningActive) {
      records = 8;
    } else {
      records = (lineCount >> 2) + 8;
      if (records < 16) {
        records = 16;
      } else if (records > 256) {
        records = 256;
      }
    }
    return records * boundaryRecordStride;
  }

  @pragma('vm:prefer-inline')
  static bool _isBlankLineRange(String src, int start, int end) =>
      isBlankSpacesAndTabsSlice(src, start, end);

  bool _scanMoreLines(int targetLineCount) {
    final int srcLen = source.length;
    if (_lazyScanCursor >= srcLen) {
      return lineCount > 0 && lineCount >= targetLineCount;
    }
    Int32List ranges = _lazyLineRanges ??= Int32List(16);
    int rangesLen = ranges.length;
    int slot = lineCount * 2;
    int cursor = _lazyScanCursor;
    final int startCount = lineCount;

    while (cursor < srcLen && lineCount < targetLineCount) {
      final int nl = source.indexOf('\n', cursor);
      final int lineEnd = nl == -1 ? srcLen : nl;
      if (slot + 1 >= rangesLen) {
        final Int32List grown = Int32List(rangesLen * 2);
        grown.setRange(0, slot, ranges);
        ranges = grown;
        _lazyLineRanges = grown;
        rangesLen = grown.length;
      }
      ranges[slot++] = cursor;
      ranges[slot++] = lineEnd;
      lineCount++;
      cursor = nl == -1 ? srcLen : nl + 1;
    }
    _lazyScanCursor = cursor;
    return lineCount > startCount;
  }

  void processLines(Int32List lineRanges) {
    _stack.add(_root);
    final int srcLen = source.length;
    final int baseOff = baseOffset;
    _beginLineLoop();
    if (!recordBoundaries) {
      final TextSourceMap? map = sourceMap;
      for (int lineIdx = 0; lineIdx < lineCount; lineIdx++) {
        final int pairIdx = lineIdx * 2;
        final int lineStart = lineRanges[pairIdx];
        if (_blockCount >= _refusalReachFrom) {
          if (_budgetExceeded ||
              (_blockCount >= budgets.maxBlocks && _stack.length == 1)) {
            _budgetExceeded = true;
            _noteStop(lineRanges, lineIdx);
            if (_refusedOffset < 0) {
              _refuseFirstTextLineFrom(lineRanges, lineIdx);
            }
            break;
          }
          _recordLineForRefusal(
            _mappedStartOf(map, baseOff, lineStart),
            startLine + lineIdx,
          );
        }
        final int lineEnd = lineRanges[pairIdx + 1];
        final int spanEnd = lineEnd < srcLen ? lineEnd + 1 : lineEnd;
        final int spanStart = _mappedStartOf(map, baseOff, lineStart);
        _incorporateLine(
          lineIdx,
          lineStart,
          lineEnd,
          spanStart,
          _mappedEndOf(map, baseOff, spanEnd),
          lineRanges,
        );
      }
      _endLineLoop();
      _closeStackDownTo(0);
      return;
    }
    // A parse that records boundaries is a top-level one, whose positions
    // are source offsets from baseOffset.
    assert(sourceMap == null);
    // [_afterBlankLine] and [_recordedIdleInBlankRun] seed the first line;
    // after that the loop keeps both in locals. Only a line that starts at
    // stack depth 1 can be idle, so only those lines look at blankness: the
    // previous line's from its range (or the one-line cache), and their own
    // when the previous line was blank.
    final bool seedAfterBlank = _afterBlankLine;
    bool runRecorded = _recordedIdleInBlankRun;
    int cacheLine = -1;
    bool cacheBlank = false;
    for (int lineIdx = 0; lineIdx < lineCount; lineIdx++) {
      final int pairIdx = lineIdx * 2;
      final int lineStart = lineRanges[pairIdx];
      if (_blockCount >= _refusalReachFrom) {
        if (_budgetExceeded ||
            (_blockCount >= budgets.maxBlocks && _stack.length == 1)) {
          _budgetExceeded = true;
          _noteStop(lineRanges, lineIdx);
          if (_refusedOffset < 0) {
            _refuseFirstTextLineFrom(lineRanges, lineIdx);
          }
          break;
        }
        _recordLineForRefusal(baseOff + lineStart, startLine + lineIdx);
      }
      final int lineEnd = lineRanges[pairIdx + 1];
      if (_stack.length == 1) {
        final bool afterBlank;
        if (lineIdx == 0) {
          afterBlank = seedAfterBlank;
        } else if (cacheLine == lineIdx - 1) {
          afterBlank = cacheBlank;
        } else {
          afterBlank = _isBlankLineRange(
            source,
            lineRanges[pairIdx - 2],
            lineRanges[pairIdx - 1],
          );
        }
        if (afterBlank) {
          final bool blank = _isBlankLineRange(source, lineStart, lineEnd);
          cacheLine = lineIdx;
          cacheBlank = blank;
          runRecorded = _recordAtLineAfterBlank(
            baseOff + lineStart,
            startLine + lineIdx,
            blank,
            runRecorded,
          );
        }
      }
      _incorporateLine(
        lineIdx,
        lineStart,
        lineEnd,
        baseOff + lineStart,
        baseOff + (lineEnd < srcLen ? lineEnd + 1 : lineEnd),
        lineRanges,
      );
    }
    _endLineLoop();
    final bool afterBlankAtEof;
    if (lineCount == 0) {
      afterBlankAtEof = seedAfterBlank;
    } else {
      final int last = (lineCount - 1) * 2;
      afterBlankAtEof =
          (cacheLine == lineCount - 1
              ? cacheBlank
              : _isBlankLineRange(
                  source,
                  lineRanges[last],
                  lineRanges[last + 1],
                )) &&
          lineRanges[last + 1] < srcLen;
    }
    if (afterBlankAtEof && _isIdleAtLineBoundary) {
      final int eofOff = baseOff + srcLen;
      if (eofOff > _lastRecordedOffset) {
        _recordBoundary(eofOff, startLine + lineCount);
      }
    }
    _closeStackDownTo(0);
  }

  /// Notes the line [lineIdx] where the line loop stops at the block
  /// budget: its document offset when the line has a line ending.
  @pragma('vm:never-inline')
  void _noteStop(Int32List lineRanges, int lineIdx) {
    final int pairIdx = lineIdx * 2;
    _terminatedStopOffset = lineRanges[pairIdx + 1] < source.length
        ? _src(lineRanges[pairIdx])
        : -1;
  }

  /// Records a boundary at the start of a line that follows a blank line
  /// when the engine is idle there, and returns whether the current blank run
  /// now holds a record.
  ///
  /// A non-blank line records when it lies past the last record and ends the
  /// run. In a run of blank lines only the first idle one past the last
  /// record records, so a run contributes at most one blank-line record.
  @pragma('vm:prefer-inline')
  bool _recordAtLineAfterBlank(
    int docOff,
    int line,
    bool blank,
    bool runRecorded,
  ) {
    if (_isIdleAtLineBoundary) {
      if (!blank) {
        if (docOff > _lastRecordedOffset) {
          _recordBoundary(docOff, line);
        }
      } else if (!runRecorded && docOff > _lastRecordedOffset) {
        _recordBoundary(docOff, line);
        return true;
      }
    }
    return blank && runRecorded;
  }

  IncrementalBlockConvergenceResult processLinesWithConvergence({
    required FrontmatterNode? frontmatter,
    required int resumeOffset,
    required int engineStartOffset,
    required int engineStartLine,
    required int minConvergeNewOffset,
    required int offsetDelta,
    required ResumableBoundaryTable prevBoundaries,
  }) {
    _stack.add(_root);
    final int srcLen = source.length;
    final int prevBoundaryCount = prevBoundaries.length;
    // The boundary at offset 0 records the document-start state, where
    // frontmatter is recognised, so only another document start could match
    // it. Convergence happens at or after the edit's end, which is never the
    // start of the new document, so the search begins past offset 0 and a
    // previous frontmatter block is never reused as suffix.
    final int minOldOff = minConvergeNewOffset - offsetDelta;
    int oldBoundaryIdx = prevBoundaries.firstAtOrAfter(
      0,
      minOldOff < 1 ? 1 : minOldOff,
    );

    final bool startAfterBlank;
    bool runRecorded;
    if (resumeOffset == 0) {
      _recordBoundary(0, 1);
      if (frontmatter == null) {
        _lastRecordedOffset = engineStartOffset;
        startAfterBlank = true;
        runRecorded = true;
      } else {
        startAfterBlank =
            engineStartOffset == 0 ||
            source.codeUnitAt(engineStartOffset - 1) == 0x0A;
        runRecorded = false;
      }
    } else {
      startAfterBlank = source.codeUnitAt(engineStartOffset - 1) == 0x0A;
      runRecorded = false;
    }
    int cacheLine = -1;
    bool cacheBlank = false;

    _lazyScanningActive = true;
    _lazyScanCursor = engineStartOffset;
    _lazyScanStep = 4;
    _lazyLineRanges = Int32List(16);
    lineCount = 0;

    int lineIdx = 0;
    _beginLineLoop();
    while (true) {
      if (lineIdx >= lineCount) {
        final int step = _lazyScanStep;
        if (step < 256) {
          _lazyScanStep = step * 2;
        }
        if (!_scanMoreLines(lineCount + step)) {
          break;
        }
      }
      final Int32List ranges = _lazyLineRanges!;
      final int pairIdx = lineIdx * 2;
      final int lineStart = ranges[pairIdx];
      final int lineNum = engineStartLine + lineIdx;
      if (_blockCount >= _refusalReachFrom) {
        if (_budgetExceeded ||
            (_blockCount >= budgets.maxBlocks && _stack.length == 1)) {
          _budgetExceeded = true;
          if (_refusedOffset < 0) {
            _refuseFirstTextLineFrom(null, lineIdx);
          }
          break;
        }
        _recordLineForRefusal(_src(lineStart), lineNum);
      }

      final int lineEnd = ranges[pairIdx + 1];
      final int docOff = lineStart;
      bool afterBlank = false;
      if (_stack.length == 1) {
        if (lineIdx == 0) {
          afterBlank = startAfterBlank;
        } else if (cacheLine == lineIdx - 1) {
          afterBlank = cacheBlank;
        } else {
          afterBlank = _isBlankLineRange(
            source,
            ranges[pairIdx - 2],
            ranges[pairIdx - 1],
          );
        }
      }

      if (docOff >= minConvergeNewOffset &&
          afterBlank &&
          _isIdleAtLineBoundary &&
          (docOff == 0 || source.codeUnitAt(docOff - 1) == 0x0A)) {
        final int targetOldOff = docOff - offsetDelta;
        if (oldBoundaryIdx < prevBoundaryCount &&
            prevBoundaries.offsetAt(oldBoundaryIdx) < targetOldOff) {
          oldBoundaryIdx = prevBoundaries.firstAtOrAfter(
            oldBoundaryIdx + 1,
            targetOldOff,
          );
        }
        if (oldBoundaryIdx < prevBoundaryCount &&
            prevBoundaries.offsetAt(oldBoundaryIdx) == targetOldOff) {
          _lazyScanningActive = false;
          _endLineLoop();
          final Phase1Result partial = finalize(
            normalizedSource: source,
            frontmatter: frontmatter,
            buildBoundaryTable: false,
          );
          return IncrementalBlockConvergenceResult(
            phase1: partial,
            converged: true,
            convergedNewOffset: docOff,
            convergedNewLine: lineNum,
            convergedOldOffset: targetOldOff,
            convergedOldLine: prevBoundaries.lineAt(oldBoundaryIdx),
            convergedOldBlockIndex: prevBoundaries.blockIndexAt(oldBoundaryIdx),
            convergedOldBoundaryIndex: oldBoundaryIdx,
            dirtyBoundaryCount: _boundaryCount,
            dirtyFirstOffset: _firstBoundaryOffset,
            dirtyFirstLine: _firstBoundaryLine,
            dirtyFirstBlockIndex: _firstBoundaryBlockIdx,
            dirtyBoundaries: _finalizedDirtyBoundaries,
          );
        }
      }

      if (afterBlank) {
        final bool blank = _isBlankLineRange(source, lineStart, lineEnd);
        cacheLine = lineIdx;
        cacheBlank = blank;
        runRecorded = _recordAtLineAfterBlank(
          docOff,
          lineNum,
          blank,
          runRecorded,
        );
      }

      final int spanEndOffset = lineEnd < srcLen ? lineEnd + 1 : lineEnd;
      final int spanStartOffset = _src(lineStart);
      _incorporateLine(
        lineIdx,
        lineStart,
        lineEnd,
        spanStartOffset,
        spanEndOffset,
        ranges,
      );
      lineIdx++;
    }

    _endLineLoop();
    _lazyScanningActive = false;
    final int eofOff = srcLen;
    final int eofLine = engineStartLine + lineIdx;
    final bool afterBlankAtEof;
    if (lineIdx == 0) {
      afterBlankAtEof =
          startAfterBlank &&
          (srcLen == 0 || source.codeUnitAt(srcLen - 1) == 0x0A);
    } else {
      final Int32List scanned = _lazyLineRanges!;
      final int last = (lineIdx - 1) * 2;
      afterBlankAtEof =
          (cacheLine == lineIdx - 1
              ? cacheBlank
              : _isBlankLineRange(source, scanned[last], scanned[last + 1])) &&
          scanned[last + 1] < srcLen;
    }

    if (eofOff >= minConvergeNewOffset &&
        afterBlankAtEof &&
        _isIdleAtLineBoundary) {
      final int targetOldOff = eofOff - offsetDelta;
      if (oldBoundaryIdx < prevBoundaryCount &&
          prevBoundaries.offsetAt(oldBoundaryIdx) < targetOldOff) {
        oldBoundaryIdx = prevBoundaries.firstAtOrAfter(
          oldBoundaryIdx + 1,
          targetOldOff,
        );
      }
      if (oldBoundaryIdx < prevBoundaryCount &&
          prevBoundaries.offsetAt(oldBoundaryIdx) == targetOldOff) {
        final Phase1Result partial = finalize(
          normalizedSource: source,
          frontmatter: frontmatter,
          buildBoundaryTable: false,
        );
        return IncrementalBlockConvergenceResult(
          phase1: partial,
          converged: true,
          convergedNewOffset: eofOff,
          convergedNewLine: eofLine,
          convergedOldOffset: targetOldOff,
          convergedOldLine: prevBoundaries.lineAt(oldBoundaryIdx),
          convergedOldBlockIndex: prevBoundaries.blockIndexAt(oldBoundaryIdx),
          convergedOldBoundaryIndex: oldBoundaryIdx,
          dirtyBoundaryCount: _boundaryCount,
          dirtyFirstOffset: _firstBoundaryOffset,
          dirtyFirstLine: _firstBoundaryLine,
          dirtyFirstBlockIndex: _firstBoundaryBlockIdx,
          dirtyBoundaries: _finalizedDirtyBoundaries,
        );
      }
    }

    final bool idleAtEof =
        eofOff == 0 || (afterBlankAtEof && _isIdleAtLineBoundary);
    if (idleAtEof && eofOff > _lastRecordedOffset) {
      _recordBoundary(eofOff, eofLine);
    }

    _closeStackDownTo(0);
    final Phase1Result tailResult = finalize(
      normalizedSource: source,
      frontmatter: frontmatter,
      buildBoundaryTable: false,
    );
    return IncrementalBlockConvergenceResult(
      phase1: tailResult,
      converged: false,
      convergedNewOffset: eofOff,
      convergedNewLine: eofLine,
      convergedOldOffset: 0,
      convergedOldLine: 1,
      convergedOldBlockIndex: 0,
      convergedOldBoundaryIndex: prevBoundaryCount,
      dirtyBoundaryCount: _boundaryCount,
      dirtyFirstOffset: _firstBoundaryOffset,
      dirtyFirstLine: _firstBoundaryLine,
      dirtyFirstBlockIndex: _firstBoundaryBlockIdx,
      dirtyBoundaries: _finalizedDirtyBoundaries,
    );
  }

  Phase1Result finalize({
    required String normalizedSource,
    required FrontmatterNode? frontmatter,
    bool buildBoundaryTable = true,
  }) {
    assert(() {
      final ({int ids, int blocks}) counts = _loopCounts(_root.children.length);
      return counts.ids == _idCounter &&
          counts.blocks == _blockCount - _blockCountStart;
    }(), 'the open blocks account for every id and block the line loop gave');
    _idCountAfterLoop = _idCounter;
    _blockCountAfterLoop = _blockCount;
    _anyMayHoistLists = false;
    _anyDefinitionMayHoistLists = false;
    final List<RawBlock> topBlocks = <RawBlock>[];
    final List<_OpenBlock> rootChildren = _root.children;
    Int32List? entryRoots;
    if (reportBlockUse) {
      entryRoots = _entryRoots;
      if (entryRoots == null || entryRoots.length <= rootChildren.length) {
        entryRoots = _entryRoots = Int32List(rootChildren.length + 64);
      }
    }
    if (frontmatter != null) {
      if (budgets.maxBlocks > 0) {
        if (entryRoots != null) {
          entryRoots[0] = -1;
        }
        topBlocks.add(
          RawFrontmatter(
            blockId: frontmatter.blockId,
            span: frontmatter.span,
            node: frontmatter,
          ),
        );
      } else {
        _budgetExceeded = true;
        _refuseAt(frontmatter.span.startOffset, frontmatter.span.startLine);
      }
    }
    final int slotsLeft = budgets.maxBlocks - topSlotsBefore;
    final int builtBefore = topBlocks.length;
    for (int i = 0; i < rootChildren.length; i++) {
      if (topBlocks.length >= slotsLeft) {
        _budgetExceeded = true;
        final _OpenBlock dropped = rootChildren[i];
        _refuseAt(dropped.startOffset, dropped.startLine);
        // The dropped blocks' ids return, so the blocks built from here on
        // take the ids the parse of the source before them gives, unless
        // building took ids of its own ([_returnIdsPast]).
        if (_idCounter == _idCountAfterLoop) {
          _idCounter = _idCountAfterLoop = _idCountBefore(dropped.startOffset);
        }
        break;
      }
      final _OpenBlock root = rootChildren[i];
      final RawBlock? built = _buildBlock(root, isTopLevel: true);
      if (built != null) {
        if (entryRoots != null) {
          entryRoots[topBlocks.length] = i;
        }
        if (root.mayHoistLists) {
          _rawMayHoistLists[built] = true;
          _anyMayHoistLists = true;
        }
        topBlocks.add(built);
        if (built is RawHtmlBlock) {
          _hasTopLevelHtmlBlock = true;
        }
      }
    }
    builtRootCount = topBlocks.length - builtBefore;
    final List<RawBlock> transformed = _postProcessBlocks(topBlocks);
    if (_anyMayHoistLists && !identical(transformed, topBlocks)) {
      _markTransformedMayHoist(topBlocks, transformed);
    }
    if (entryRoots != null) {
      _fillBlockUse(topBlocks, entryRoots, transformed);
      _trailingListMeta = _buildTrailingListMeta(rootChildren, transformed);
    }
    ResumableBoundaryTable? resumableBoundaries;
    Int32List? boundaryRecords;
    int boundaryRecordCount = 0;
    _finalizedDirtyBoundaries = null;
    if (recordBoundaries) {
      final int count = _boundaryCount;
      final Int32List? buf = _boundaryBuffer;
      _boundaryBuffer = null;
      if (count == 0) {
        _firstBoundaryBlockIdx = 0;
        if (buildBoundaryTable) {
          resumableBoundaries = emptyResumableBoundaryTable;
        }
      } else if (count == 1) {
        int blockIdx = 0;
        final int transformedLen = transformed.length;
        while (blockIdx < transformedLen &&
            transformed[blockIdx].span.endOffset <= _firstBoundaryOffset) {
          blockIdx++;
        }
        _firstBoundaryBlockIdx = blockIdx;
        if (buildBoundaryTable) {
          final Int32List single;
          if (reportBlockUse) {
            single = _spareBoundaryBuffer ??= Int32List(_initialBoundaryInts());
          } else {
            single = Int32List(boundaryRecordStride);
          }
          single[0] = _firstBoundaryOffset;
          single[1] = _firstBoundaryLine;
          single[2] = blockIdx;
          single[boundaryBlocksBeforeSlot] = _firstBoundaryBlocksBefore;
          boundaryRecords = single;
          boundaryRecordCount = 1;
          if (!reportBlockUse) {
            resumableBoundaries = ResumableBoundaryTable.flat(single, 1);
          }
        }
      } else {
        final Int32List activeBuf = buf!;
        if (!buildBoundaryTable) {
          final int usedLen = count * boundaryRecordStride;
          int blockIdx = 0;
          final int transformedLen = transformed.length;
          for (int slot = 0; slot < usedLen; slot += boundaryRecordStride) {
            final int off = activeBuf[slot];
            while (blockIdx < transformedLen &&
                transformed[blockIdx].span.endOffset <= off) {
              blockIdx++;
            }
            activeBuf[slot + 2] = blockIdx;
          }
        }
        // A full parse's block indexes are filled by Phase 2, which already
        // walks the top-level blocks in order.
        _firstBoundaryBlockIdx = activeBuf[2];
        boundaryRecords = activeBuf;
        boundaryRecordCount = count;
        if (buildBoundaryTable) {
          if (reportBlockUse) {
            _spareBoundaryBuffer = activeBuf;
          } else {
            resumableBoundaries = ResumableBoundaryTable.flat(activeBuf, count);
          }
        } else {
          _finalizedDirtyBoundaries = activeBuf;
        }
      }
    }
    final Map<String, MarkdownLinkDefinition>? linkDefs = _linkDefinitions;
    _linkDefinitions = null;
    final Map<String, RawFootnoteDef>? footnoteDefs = _footnoteDefs;
    _footnoteDefs = null;
    final Map<String, String>? abbrs = _abbreviations;
    _abbreviations = null;
    return Phase1Result(
      blocks: transformed,
      frontmatter: frontmatter,
      linkDefinitions: linkDefs == null
          ? const <String, MarkdownLinkDefinition>{}
          : LinkDefinitionMap.fresh(linkDefs),
      footnoteDefinitions: footnoteDefs ?? const <String, RawFootnoteDef>{},
      abbreviations: abbrs == null
          ? const <String, String>{}
          : freezeFreshMap(abbrs),
      normalizedSource: normalizedSource,
      baseOffset: baseOffset,
      idPrefix: idPrefix,
      totalBlockCount: _blockCount,
      hasHeading: _hasHeading,
      budgetExceeded: _budgetExceeded,
      resumableBoundaries: resumableBoundaries,
      boundaryRecords: boundaryRecords,
      boundaryRecordCount: boundaryRecordCount,
      githubControlSite: githubControlSite,
      omittedFromOffset: _refusedOffset,
      omittedFromLine: _refusedLine,
      lineCount: _refusedOffset < 0 ? 0 : _sourceEndLine(),
      mayHoistLists: _anyMayHoistLists || _anyDefinitionMayHoistLists,
    );
  }

  /// Fills [blockUse] for the top-level blocks [out] that the post-passes
  /// made from [entries], whose root-child indexes are [entryRoots].
  ///
  /// Each output block covers a run of entries in source order: itself when
  /// no post-pass changed it, otherwise every entry that starts before its
  /// end. A block that covers no entry (the text a figure leaves after its
  /// closing tag) uses no slot and opened nothing past the block before it.
  @pragma('vm:never-inline')
  void _fillBlockUse(
    List<RawBlock> entries,
    Int32List entryRoots,
    List<RawBlock> out,
  ) {
    final int n = out.length;
    Int32List use = blockUse ??= Int32List(2 * n + 64);
    if (use.length < 2 * n) {
      use = blockUse = Int32List(2 * n + 64);
    }
    Uint8List openAfter = blockOpenAfter ??= Uint8List(n + 64);
    if (openAfter.length < n) {
      openAfter = blockOpenAfter = Uint8List(n + 64);
    }
    final Int32List log = topCloseLog!;
    final int entryCount = entries.length;
    int p = 0;
    int opened = _blockCountStart;
    int defCursor = 0;
    int open = 0;
    for (int k = 0; k < n; k++) {
      final RawBlock o = out[k];
      int slots = 0;
      int lastRoot = -2;
      if (p < entryCount && identical(entries[p], o)) {
        lastRoot = entryRoots[p];
        slots = 1;
        p++;
      } else {
        final int end = o.span.endOffset;
        while (p < entryCount && entries[p].span.startOffset < end) {
          lastRoot = entryRoots[p];
          slots++;
          p++;
        }
      }
      if (o is RawDefinitionList) {
        final Int32List defs = _defListUse!;
        final int start = o.span.startOffset;
        while (defCursor < _defListUseCount && defs[2 * defCursor] < start) {
          defCursor++;
        }
        assert(
          defCursor < _defListUseCount && defs[2 * defCursor] == start,
          'a definition list the post-pass did not note',
        );
        opened = defs[2 * defCursor + 1];
      } else if (lastRoot >= 0) {
        opened = log[2 * lastRoot];
      }
      if (lastRoot >= 0) {
        open = log[2 * lastRoot + 1];
      } else if (lastRoot == -1) {
        open = 0;
      }
      use[2 * k] = opened;
      use[2 * k + 1] = slots;
      openAfter[k] = open;
    }
  }

  /// Notes, for the block use report, the blocks opened once the
  /// definition-list post-pass built the definition list starting at
  /// [startOffset]; a list that joins the previous one updates its note.
  void _noteDefListUse(int startOffset) {
    Int32List defs = _defListUse ??= Int32List(32);
    final int n = _defListUseCount;
    if (n > 0 && defs[2 * (n - 1)] == startOffset) {
      defs[2 * (n - 1) + 1] = _blockCount;
      return;
    }
    if (2 * n + 1 >= defs.length) {
      defs = _defListUse = Int32List(defs.length * 2)
        ..setRange(0, defs.length, defs);
    }
    defs[2 * n] = startOffset;
    defs[2 * n + 1] = _blockCount;
    _defListUseCount = n + 1;
  }

  /// Builds [TrailingListMeta] when [transformed] ends with [rootChildren]'s
  /// last child as a [RawList] of at least two items, or returns `null`.
  /// A list holding an HTML block GitHub's list nesting reads at parse time
  /// ([_lastHtmlNestingHost]) gets none, as a list that rule may move does.
  @pragma('vm:never-inline')
  TrailingListMeta? _buildTrailingListMeta(
    List<_OpenBlock> rootChildren,
    List<RawBlock> transformed,
  ) {
    if (transformed.isEmpty ||
        transformed.last is! RawList ||
        rootChildren.isEmpty ||
        rootChildren.last is! _ListOpenBlock ||
        rootChildren.last.mayHoistLists ||
        identical(rootChildren.last, _lastHtmlNestingHost) ||
        transformed.last.blockId != rootChildren.last.blockId) {
      return null;
    }
    final RawList rawList = transformed.last as RawList;
    final _ListOpenBlock lastList = rootChildren.last as _ListOpenBlock;
    final List<_ListItemOpenBlock> items = lastList.items;
    final int m = items.length;
    if (m < 2 || rawList.items.length != m) {
      return null;
    }
    int looseAt = -1;
    if (!lastList.tight) {
      for (int i = 0; i < m; i++) {
        final _ListItemOpenBlock item = items[i];
        if (item.hasBlankBetweenChildren) {
          looseAt = i;
          break;
        }
        if (i + 1 < m) {
          final _ListItemOpenBlock nextItem = items[i + 1];
          if (item.endsWithBlank ||
              (item.children.isNotEmpty &&
                  item.children[item.children.length - 1].endsWithBlank) ||
              (item.children.isEmpty &&
                  item.startLine + 1 < nextItem.startLine)) {
            looseAt = i;
            break;
          }
        }
      }
    }
    Int32List? blocksAfter = _trailingListBlocksScratch;
    if (blocksAfter == null || blocksAfter.length < m) {
      blocksAfter = _trailingListBlocksScratch = Int32List(m + 16);
    }
    int sumOpened = 0;
    for (int i = 0; i < m; i++) {
      final int itemOpened = _countOpenedBlocksIn(items[i]);
      sumOpened += itemOpened;
      blocksAfter[i] = sumOpened;
    }
    final int basePlusShell = _blockCount - sumOpened;
    for (int i = 0; i < m; i++) {
      blocksAfter[i] += basePlusShell;
    }
    assert(blocksAfter[m - 1] == _blockCount);
    return TrailingListMeta(
      list: rawList,
      firstLooseIndex: looseAt,
      itemBlocksAfter: Int32List.sublistView(blocksAfter, 0, m),
    );
  }

  static int _countOpenedBlocksIn(_OpenBlock node) {
    int total = node is _HeadingOpenBlock && node.isSetext ? 2 : 1;
    if (node is _ListItemOpenBlock) {
      final List<_OpenBlock> ch = node.children;
      for (int i = 0; i < ch.length; i++) {
        total += _countOpenedBlocksIn(ch[i]);
      }
    } else if (node is _ListOpenBlock) {
      final List<_ListItemOpenBlock> it = node.items;
      for (int i = 0; i < it.length; i++) {
        total += _countOpenedBlocksIn(it[i]);
      }
    } else if (node is _BlockQuoteOpenBlock) {
      final List<_OpenBlock> ch = node.children;
      for (int i = 0; i < ch.length; i++) {
        total += _countOpenedBlocksIn(ch[i]);
      }
    } else if (node is _FootnoteDefOpenBlock) {
      final List<_OpenBlock> ch = node.children;
      for (int i = 0; i < ch.length; i++) {
        total += _countOpenedBlocksIn(ch[i]);
      }
    }
    return total;
  }

  /// Credits the boundary records before [limit] with the blocks the
  /// definition-list pass has opened in the definition lists before them.
  ///
  /// Records and definition lists both run in source order and no record
  /// falls inside a definition list, so one cursor visits each record once.
  void _creditDefListBlocksBefore(int limit) {
    final Int32List? buf = _boundaryBuffer;
    if (buf == null) {
      return;
    }
    final int end = _boundaryCount * boundaryRecordStride;
    final int added = _defListBlocksAdded;
    int slot = _defListRecordSlot;
    while (slot < end && buf[slot] < limit) {
      buf[slot + boundaryBlocksBeforeSlot] += added;
      slot += boundaryRecordStride;
    }
    _defListRecordSlot = slot;
  }

  /// Incorporates the line [lineIdx], the local range [lineStart] to
  /// [lineEnd], whose span runs from the source offset [spanStartOffset] to
  /// [spanEndOffset] (after its line end).
  void _incorporateLine(
    int lineIdx,
    int lineStart,
    int lineEnd,
    int spanStartOffset,
    int spanEndOffset,
    Int32List lineRanges,
  ) {
    final int stackLen = _stack.length;
    if (stackLen <= 2) {
      final _OpenBlock? singleChild = stackLen == 2 ? _stack[1] : null;
      if (lineStart == lineEnd) {
        if (singleChild == null) {
          _root.endsWithBlank = true;
          return;
        }
        if (singleChild is _ParagraphOpenBlock) {
          _popLeaf();
          _root.endsWithBlank = true;
          return;
        }
      } else if (singleChild is _ParagraphOpenBlock && singleChild.isTable) {
        final _OpenTable table = singleChild.table!;
        if (lineStart < lineEnd &&
            source.codeUnitAt(lineStart) == 0x7C &&
            table.rows.length < budgets.maxTableRows) {
          table.rows.add(_splitRecordedTableRow(table, lineStart, lineEnd));
          singleChild.extendSpan(spanEndOffset, _lineNumber(lineIdx));
          return;
        }
      } else if (singleChild == null || singleChild is _ParagraphOpenBlock) {
        if (_opensParagraph(source.codeUnitAt(lineStart))) {
          final int lineNum = _lineNumber(lineIdx);
          if (singleChild is _ParagraphOpenBlock) {
            singleChild.appendLine(source, lineStart, lineEnd, lineIdx);
            singleChild.extendSpan(spanEndOffset, lineNum);
            singleChild.endsWithBlank = false;
            _root.endsWithBlank = false;
            return;
          }
          if (!_canOpenBlock()) {
            return;
          }
          final _ParagraphOpenBlock para = _ParagraphOpenBlock(
            blockId: _nextId(),
            startOffset: spanStartOffset,
            startLine: lineNum,
          );
          para.appendLine(source, lineStart, lineEnd, lineIdx);
          para.extendSpan(spanEndOffset, lineNum);
          _root.endsWithBlank = false;
          _root.children.add(para);
          _stack.add(para);
          _blockCount++;
          return;
        }
      } else if (singleChild is _CodeOpenBlock &&
          singleChild.isFenced &&
          singleChild.fenceIndent == 0 &&
          lineStart < lineEnd) {
        final int cu = source.codeUnitAt(lineStart);
        if (cu != 0x20 && cu != 0x09 && cu != singleChild.fenceChar) {
          singleChild.appendLineRange(source, lineStart, lineEnd);
          singleChild.extendSpan(spanEndOffset, _lineNumber(lineIdx));
          return;
        }
      }
    }

    _incorporateLineWithCursor(
      lineIdx,
      lineStart,
      lineEnd,
      spanStartOffset,
      spanEndOffset,
      lineRanges,
    );
  }

  bool _allContainersMatched = true;

  void _incorporateLineWithCursor(
    int lineIdx,
    int lineStart,
    int lineEnd,
    int spanStartOffset,
    int spanEndOffset,
    Int32List lineRanges,
  ) {
    final _LineCursor cursor = _cursor;
    cursor.reset(
      lineIndex: lineIdx,
      lineStart: lineStart,
      lineEnd: lineEnd,
      spanStartOffset: spanStartOffset,
      spanEndOffset: spanEndOffset,
      lineNumber: _lineNumber(lineIdx),
    );
    final int lastMatched = _matchOpenContainers(cursor);
    final bool allMatched = _allContainersMatched;
    final _OpenBlock oldTip = _stack[_stack.length - 1];
    final bool oldTipWasParagraph =
        oldTip is _ParagraphOpenBlock && !oldTip.isTable;
    final bool oldTipWasTable = oldTip is _ParagraphOpenBlock && oldTip.isTable;

    // An indented code block closes immediately when indent < 4 on a non-blank
    // line (or when an ancestor container failed), allowing Step 2 starters.
    if (oldTip is _CodeOpenBlock && !oldTip.isFenced) {
      cursor.findNextNonSpace();
      if (!allMatched || (!cursor.blank && cursor.indent < 4)) {
        _popLeaf();
      }
    }

    // Step 2: check block starters unless inside an unbroken code block,
    // HTML block, or math block whose ancestor containers all matched.
    final _OpenBlock tipBeforeStarters = _stack[_stack.length - 1];
    final bool insideUnbrokenVerbatim =
        allMatched &&
        (tipBeforeStarters is _CodeOpenBlock ||
            tipBeforeStarters is _HtmlOpenBlock ||
            tipBeforeStarters is _MathOpenBlock);

    bool closedUnmatched = false;
    bool keepCheckingStarters = !insideUnbrokenVerbatim;

    while (keepCheckingStarters) {
      cursor.findNextNonSpace();
      final _OpenBlock currentContainer = closedUnmatched
          ? _stack[_stack.length - 1]
          : _stack[lastMatched];
      final int containerDepth = closedUnmatched
          ? _stack.length - 1
          : lastMatched;
      final bool atMaxDepth = containerDepth >= budgets.maxNestingDepth;

      if (cursor.indent < 4) {
        final int firstCu = cursor.peekCodeUnitAtNonSpace();
        if (firstCu < 0 || firstCu >= 128 || _blockStarterLut[firstCu] == 0) {
          break;
        }
        if (!oldTipWasParagraph &&
            (firstCu == 0x7C || firstCu == 0x3A || firstCu == 0x3D)) {
          break;
        }

        // 1. Blockquote (`>`), subject to maxNestingDepth.
        if (firstCu == 0x3E && !atMaxDepth) {
          if (!_canOpenBlock()) {
            return;
          }
          if (!closedUnmatched) {
            closedUnmatched = true;
            _closeStackDownTo(lastMatched);
          }
          cursor.advanceToNextNonSpace();
          cursor.advanceOffset(1);
          if (!cursor.isAtEnd) {
            if (cursor.pendingTabSpaces > 0) {
              cursor.advanceColumns(1);
            } else {
              final int nextCu = source.codeUnitAt(cursor.index);
              if (nextCu == 0x20 || nextCu == 0x09) {
                cursor.advanceColumns(1);
              }
            }
          }
          _addChild(
            _BlockQuoteOpenBlock(
              blockId: _nextId(),
              startOffset: cursor.spanStartOffset,
              startLine: cursor.lineNumber,
            ),
            cursor,
          );
          continue;
        }

        // 2. ATX Heading (`#`).
        if (firstCu == 0x23 && _matchAtxHeading(cursor)) {
          if (!_canOpenBlock()) {
            return;
          }
          if (!closedUnmatched) {
            closedUnmatched = true;
            _closeStackDownTo(lastMatched);
          }
          _addChild(
            _HeadingOpenBlock(
              blockId: _nextId(),
              startOffset: cursor.spanStartOffset,
              startLine: cursor.lineNumber,
              level: _atxLevel,
              rawText: _atxContent,
              isSetext: false,
              explicitId: _atxExplicitId,
              textStartRel: _src(_atxContentStart) - cursor.spanStartOffset,
            ),
            cursor,
          );
          _popLeaf();
          return;
        }

        // 3. Fenced Code Block (``` or ~~~).
        if (firstCu == 0x60 || firstCu == 0x7E) {
          if (_tryOpenFencedCode(
            cursor,
            lastMatched: lastMatched,
            closedUnmatched: closedUnmatched,
          )) {
            return;
          }
        }

        // 4. Display Math Block (`$$` or `\[...\]`).
        if (options.math &&
            (firstCu == 0x24 || (firstCu == 0x5C && _bracketDisplayMath))) {
          if (_tryOpenMathBlock(
            cursor,
            lineRanges,
            lastMatched: lastMatched,
            closedUnmatched: closedUnmatched,
            containerDepth: containerDepth,
            currentContainer: currentContainer,
          )) {
            return;
          }
        }

        // 5. HTML Block (Conditions 1..7).
        if (firstCu == 0x3C) {
          if (_tryOpenHtmlBlock(
            cursor,
            lastMatched: lastMatched,
            closedUnmatched: closedUnmatched,
            oldTipWasParagraph: oldTipWasParagraph,
          )) {
            return;
          }
        }

        // 6. Setext Heading Underline (`===` or `---`) on an active paragraph.
        if (!closedUnmatched &&
            allMatched &&
            oldTip is _ParagraphOpenBlock &&
            !oldTip.isTable &&
            (firstCu == 0x3D || firstCu == 0x2D)) {
          if (_tryConvertParagraphToSetext(oldTip, cursor)) {
            return;
          }
        }

        // 7. GFM Pipe Table Delimiter Row interrupting an active paragraph.
        if (options.gfmTables &&
            !closedUnmatched &&
            allMatched &&
            oldTip is _ParagraphOpenBlock &&
            !oldTip.isTable &&
            (firstCu == 0x7C || firstCu == 0x2D || firstCu == 0x3A)) {
          if (_tryInterceptTableFromParagraph(oldTip, cursor, lineRanges)) {
            return;
          }
        }

        // 8. Thematic Break (`***`, `---`, `___`).
        if (firstCu == 0x2A || firstCu == 0x2D || firstCu == 0x5F) {
          if (_tryOpenThematicBreak(
            cursor,
            lastMatched: lastMatched,
            closedUnmatched: closedUnmatched,
          )) {
            return;
          }
        }

        // 9. Footnote Definition (`[^label]: ...`), matching cmark-gfm so
        // consecutive definitions and definitions after paragraphs open cleanly.
        if (options.footnotes && firstCu == 0x5B && !atMaxDepth) {
          final int fnRes = _tryOpenFootnoteDef(
            cursor,
            lastMatched: lastMatched,
            closedUnmatched: closedUnmatched,
          );
          if (fnRes != 0) {
            if (fnRes < 0) {
              return;
            }
            closedUnmatched = true;
            continue;
          }
        }

        // 10. List Item (`-`, `+`, `*`, `1.`, `1)`).
        if (firstCu == 0x2D ||
            firstCu == 0x2B ||
            firstCu == 0x2A ||
            isAsciiDigit(firstCu)) {
          final int listRes = _tryOpenListItem(
            cursor,
            lastMatched: lastMatched,
            allMatched: allMatched,
            closedUnmatched: closedUnmatched,
            oldTipWasParagraph: oldTipWasParagraph,
            atMaxDepth: atMaxDepth,
          );
          if (listRes != 0) {
            if (listRes < 0) {
              return;
            }
            closedUnmatched = true;
            continue;
          }
        }
      }

      // 11. Indented Code Block (`indent >= 4`).
      final bool tipIsParagraph = !closedUnmatched && oldTipWasParagraph;
      if (cursor.indent >= 4 && !cursor.blank && !tipIsParagraph) {
        if (!oldTipWasTable) {
          _openIndentedCode(
            cursor,
            lastMatched: lastMatched,
            closedUnmatched: closedUnmatched,
          );
          return;
        }
        // A preceding table tip suppressed indented code on this line; record
        // a context hazard at the start of the line whenever it does not join
        // that table, covering both a top-level block and a sibling list item
        // starting on this line.
        if (reportBlockUse &&
            !(allMatched &&
                !closedUnmatched &&
                oldTip.table!.rows.length < budgets.maxTableRows)) {
          _hazards!.recordContextLineHazard(_src(lineStart));
        }
      }

      keepCheckingStarters = false;
      final _ = currentContainer;
    }

    _appendRemainingLineToTip(
      cursor,
      oldTip,
      lastMatched,
      allMatched,
      closedUnmatched,
      lineIdx,
      lineEnd,
    );
  }

  @pragma('vm:never-inline')
  bool _tryOpenThematicBreak(
    _LineCursor cursor, {
    required int lastMatched,
    required bool closedUnmatched,
  }) {
    if (!_matchThematicBreakSpan(
      source,
      cursor.firstNonSpaceIndex,
      cursor.lineEnd,
    )) {
      return false;
    }
    if (!_canOpenBlock()) {
      return true;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    _addChild(
      _ThematicBreakOpenBlock(
        blockId: _nextId(),
        startOffset: cursor.spanStartOffset,
        startLine: cursor.lineNumber,
      ),
      cursor,
    );
    _popLeaf();
    return true;
  }

  @pragma('vm:never-inline')
  void _openIndentedCode(
    _LineCursor cursor, {
    required int lastMatched,
    required bool closedUnmatched,
  }) {
    if (!_canOpenBlock()) {
      return;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    cursor.advanceColumns(4);
    final _CodeOpenBlock code = _CodeOpenBlock(
      blockId: _nextId(),
      startOffset: cursor.spanStartOffset,
      startLine: cursor.lineNumber,
      isFenced: false,
      codeUnitOffset: cursor.spanStartOffset,
    );
    code.appendLine(source, cursor);
    code.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
    _addChild(code, cursor);
  }

  int _matchOpenContainers(_LineCursor cursor) {
    int matchedDepth = 0;
    bool allMatched = true;
    for (int d = 1; d < _stack.length; d++) {
      final _OpenBlock container = _stack[d];
      if (!container.isContainer) {
        break;
      }
      if (container is _ListOpenBlock) {
        // Keep `matchedDepth` at the list's parent until a child list item
        // actually matches, so a failed list item closes the list cleanly
        // unless a sibling list item of the same type opens in Step 2.
        continue;
      }
      cursor.findNextNonSpace();

      if (container is _BlockQuoteOpenBlock) {
        if (cursor.indent <= 3 && cursor.peekCodeUnitAtNonSpace() == 0x3E) {
          cursor.advanceToNextNonSpace();
          cursor.advanceOffset(1);
          if (!cursor.isAtEnd) {
            if (cursor.pendingTabSpaces > 0) {
              cursor.advanceColumns(1);
            } else {
              final int nextCu = source.codeUnitAt(cursor.index);
              if (nextCu == 0x20 || nextCu == 0x09) {
                cursor.advanceColumns(1);
              }
            }
          }
          container.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
          matchedDepth = d;
        } else {
          allMatched = false;
          break;
        }
      } else if (container is _ListItemOpenBlock) {
        if (cursor.blank) {
          if (container.children.isEmpty && container.startedBlank) {
            allMatched = false;
            break;
          }
          cursor.advanceToNextNonSpace();
          matchedDepth = d;
        } else if (cursor.indent >= container.contentIndent) {
          cursor.advanceColumns(container.contentIndent);
          container.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
          matchedDepth = d;
        } else {
          allMatched = false;
          break;
        }
      } else if (container is _FootnoteDefOpenBlock) {
        if (cursor.blank) {
          cursor.advanceToNextNonSpace();
          matchedDepth = d;
        } else if (cursor.indent >= 4) {
          cursor.advanceColumns(4);
          container.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
          matchedDepth = d;
        } else {
          allMatched = false;
          break;
        }
      }
    }
    _allContainersMatched = allMatched;
    return matchedDepth;
  }

  void _appendRemainingLineToTip(
    _LineCursor cursor,
    _OpenBlock oldTip,
    int lastMatched,
    bool allMatched,
    bool closedUnmatched,
    int lineIdx,
    int lineEnd,
  ) {
    // Step 3: handle remaining text for the current leaf or container tip.
    if (!closedUnmatched && !allMatched) {
      // Check lazy paragraph continuation.
      if (oldTip is _ParagraphOpenBlock && !oldTip.isTable && !cursor.blank) {
        // Lazy paragraph continuation (must not be a blank line).
        cursor.advanceToNextNonSpace();
        final int idx = cursor.index;
        final int cu = source.codeUnitAt(idx);
        if (cu == 0x3A &&
            options.definitionLists &&
            (idx + 1 >= lineEnd || _isRegExpWs(source.codeUnitAt(idx + 1)))) {
          _hasPotentialDefList = true;
          oldTip.hasDefListStarter = true;
        } else if (cu == 0x2A &&
            options.abbreviations &&
            idx + 1 < lineEnd &&
            source.codeUnitAt(idx + 1) == 0x5B) {
          oldTip.hasAbbrCandidate = true;
        }
        oldTip.appendLine(source, idx, lineEnd, lineIdx);
        oldTip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
        _clearEndsWithBlankUpTo(oldTip);
        return;
      }
      _closeStackDownTo(lastMatched);
    }

    final _OpenBlock tip = _stack[_stack.length - 1];

    if (tip is _CodeOpenBlock ||
        tip is _MathOpenBlock ||
        tip is _HtmlOpenBlock) {
      if (_appendLiteralTipLine(tip, cursor)) {
        return;
      }
    }

    if (tip is _ParagraphOpenBlock && tip.isTable) {
      cursor.findNextNonSpace();
      if (cursor.blank) {
        _popLeaf();
        _markBlankLineOnStack();
        return;
      }
      final _OpenTable table = tip.table!;
      if (table.rows.length < budgets.maxTableRows) {
        table.rows.add(
          _splitRecordedTableRow(table, cursor.index, cursor.lineEnd),
        );
        tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
        return;
      } else {
        _popLeaf();
      }
    }

    final _OpenBlock activeTip = _stack[_stack.length - 1];
    cursor.findNextNonSpace();

    if (cursor.blank) {
      if (activeTip is _ParagraphOpenBlock) {
        _popLeaf();
      }
      _markBlankLineOnStack();
      return;
    }

    if (activeTip is _ParagraphOpenBlock) {
      cursor.advanceToNextNonSpace();
      final int idx = cursor.index;
      final int cu = source.codeUnitAt(idx);
      if (cu == 0x3A &&
          options.definitionLists &&
          (idx + 1 >= lineEnd || _isRegExpWs(source.codeUnitAt(idx + 1)))) {
        _hasPotentialDefList = true;
        activeTip.hasDefListStarter = true;
      } else if (cu == 0x2A &&
          options.abbreviations &&
          idx + 1 < lineEnd &&
          source.codeUnitAt(idx + 1) == 0x5B) {
        activeTip.hasAbbrCandidate = true;
      }
      activeTip.appendLine(source, idx, lineEnd, lineIdx);
      activeTip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
      _clearEndsWithBlankUpTo(activeTip);
      return;
    }

    // Open a new paragraph (unless block budget exceeded).
    if (!_canOpenBlock()) {
      return;
    }
    cursor.advanceToNextNonSpace();
    final int idx = cursor.index;
    final bool startsWithAbbr =
        options.abbreviations &&
        idx + 1 < lineEnd &&
        source.codeUnitAt(idx) == 0x2A &&
        source.codeUnitAt(idx + 1) == 0x5B;
    final _ParagraphOpenBlock para = _ParagraphOpenBlock(
      blockId: _nextId(),
      startOffset: cursor.spanStartOffset,
      startLine: cursor.lineNumber,
    )..hasAbbrCandidate = startsWithAbbr;
    if (activeTip is _ListItemOpenBlock) {
      if (activeTip.hadBlankBeforeChild && activeTip.children.isNotEmpty) {
        activeTip.hasBlankBetweenChildren = true;
      }
      activeTip.hadBlankBeforeChild = false;
      activeTip.hadContentLine = true;
    } else if (activeTip is _FootnoteDefOpenBlock) {
      activeTip.hadBlankLine = false;
    }
    para.appendLine(source, idx, lineEnd, lineIdx);
    para.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
    _clearEndsWithBlankUpTo(para);
    _addChild(para, cursor);
  }

  int _tryOpenListItem(
    _LineCursor cursor, {
    required int lastMatched,
    required bool allMatched,
    required bool closedUnmatched,
    required bool oldTipWasParagraph,
    required bool atMaxDepth,
  }) {
    final bool tipIsMatchedParagraph =
        !closedUnmatched && allMatched && oldTipWasParagraph;
    if (atMaxDepth ||
        !_matchListMarker(
          cursor,
          interruptingParagraph: tipIsMatchedParagraph,
          skipThematicCheck: true,
        )) {
      return 0;
    }
    final _OpenBlock tipBeforeList = closedUnmatched
        ? _stack[_stack.length - 1]
        : _stack[lastMatched];
    final _OpenBlock? prevLastChild = _lastChildOf(tipBeforeList);
    final bool reusesExistingList =
        (tipBeforeList is _ListOpenBlock &&
            tipBeforeList.ordered == _listOrdered &&
            tipBeforeList.delimiter == _listDelimiter &&
            tipBeforeList.bulletChar == _listBulletChar) ||
        (prevLastChild is _ListOpenBlock &&
            prevLastChild.ordered == _listOrdered &&
            prevLastChild.delimiter == _listDelimiter &&
            prevLastChild.bulletChar == _listBulletChar);
    if (!_canOpenBlock(reusesExistingList ? 1 : 2)) {
      return -1;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    final int contentIndent = _listIndent + _listPadding;
    cursor.advanceToNextNonSpace();
    cursor.advanceOffset(_listMarkerChars);
    cursor.advanceColumns(_listSpacesConsumed);

    _ListOpenBlock? listBlock;
    final _OpenBlock tipNow = _stack[_stack.length - 1];
    final _OpenBlock? lastChild = _lastChildOf(tipNow);
    if (tipNow is _ListOpenBlock &&
        tipNow.ordered == _listOrdered &&
        tipNow.delimiter == _listDelimiter &&
        tipNow.bulletChar == _listBulletChar) {
      listBlock = tipNow;
    } else if (lastChild is _ListOpenBlock &&
        lastChild.ordered == _listOrdered &&
        lastChild.delimiter == _listDelimiter &&
        lastChild.bulletChar == _listBulletChar) {
      // Reopen immediately preceding list of the same marker type. A block
      // a line opens has no children, so the reopen is the line's first open.
      if (_loopLineOffset >= 0) {
        assert(_lineOpenLine != cursor.lineNumber);
        _noteLineOpen(lastChild, cursor.lineNumber);
      }
      if (lastChild.items.isNotEmpty &&
          lastChild.items[lastChild.items.length - 1].endsWithBlank) {
        lastChild.tight = false;
      }
      _stack.add(lastChild);
      listBlock = lastChild;
    } else {
      if (tipNow is _ListOpenBlock) {
        _closeTopBlock();
      }
      if (_githubListNesting) {
        _noteListNesting(ordered: _listOrdered);
      }
      listBlock = _ListOpenBlock(
        blockId: _nextId(),
        startOffset: cursor.spanStartOffset,
        startLine: cursor.lineNumber,
        ordered: _listOrdered,
        start: _listStart,
        delimiter: _listDelimiter,
        bulletChar: _listBulletChar,
      );
      if (looseLeadingList &&
          tipNow is _DocOpenBlock &&
          tipNow.children.isEmpty) {
        listBlock.tight = false;
      }
      _addChild(listBlock, cursor);
    }

    final _ListItemOpenBlock itemBlock = _ListItemOpenBlock(
      blockId: _nextId(),
      startOffset: cursor.spanStartOffset,
      startLine: cursor.lineNumber,
      contentIndent: contentIndent,
      ordered: _listOrdered,
      start: _listStart,
      delimiter: _listDelimiter,
      bulletChar: _listBulletChar,
    );
    cursor.findNextNonSpace();
    if (cursor.blank) {
      itemBlock.startedBlank = true;
      _addChild(itemBlock, cursor);
      return -1;
    }
    _addChild(itemBlock, cursor);
    return 1;
  }

  /// The lists the open-block stack holds, counted by kind as GitHub's list
  /// nesting counts them, with [_nestingHost] set to the block that rule
  /// marks [_OpenBlock.mayHoistLists] for a list among them: the innermost
  /// open footnote definition, counted as one ordered list as GitHub draws
  /// footnotes, or else the top-level block. The stack holds at least one
  /// block below the document.
  ListAncestry _stackListAncestry() {
    _OpenBlock host = _stack[1];
    int ul = 0;
    int ol = 0;
    for (int d = 1; d < _stack.length; d++) {
      final _OpenBlock open = _stack[d];
      if (open is _ListOpenBlock) {
        if (open.ordered) {
          ol++;
        } else {
          ul++;
        }
      } else if (open is _FootnoteDefOpenBlock) {
        host = open;
        ul = ListAncestry.footnote.ul;
        ol = ListAncestry.footnote.ol;
      }
    }
    _nestingHost = host;
    return ul == 0 && ol == 0 ? ListAncestry.none : ListAncestry(ul, ol);
  }

  /// Marks the block an opening list belongs to ([_stackListAncestry]) as
  /// [_OpenBlock.mayHoistLists] when the list, of the kind [ordered] names,
  /// is over-deep. The open-block stack is the list's ancestry.
  @pragma('vm:never-inline')
  void _noteListNesting({required bool ordered}) {
    if (_stack.length < 2) {
      return;
    }
    if (_stackListAncestry().overDeep(ordered: ordered)) {
      _nestingHost!.mayHoistLists = true;
    }
  }

  /// Records what GitHub's list nesting needs for the HTML block [html],
  /// just opened on the stack ([_stackListAncestry]): inside a footnote
  /// definition, it marks the definition [_OpenBlock.mayHoistLists];
  /// otherwise it records on [html] the lists around it, which Phase 2
  /// checks against the depths the resolved fragment records
  /// ([RawHtmlBlock.listAncestry]).
  @pragma('vm:never-inline')
  void _noteHtmlBlockNesting(_HtmlOpenBlock html) {
    final ListAncestry around = _stackListAncestry();
    final _OpenBlock host = _lastHtmlNestingHost = _nestingHost!;
    if (host is _FootnoteDefOpenBlock) {
      host.mayHoistLists = true;
    } else {
      html.listAncestry = around;
    }
  }

  bool _tryOpenFencedCode(
    _LineCursor cursor, {
    required int lastMatched,
    required bool closedUnmatched,
  }) {
    final _FenceOpenMatch? fence = _matchFenceOpen(cursor);
    if (fence == null) {
      return false;
    }
    if (!_canOpenBlock()) {
      return true;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    _addChild(
      _CodeOpenBlock(
        blockId: _nextId(),
        startOffset: cursor.spanStartOffset,
        startLine: cursor.lineNumber,
        isFenced: true,
        fenceChar: fence.fenceChar,
        fenceLength: fence.fenceLength,
        fenceIndent: fence.indent,
        info: fence.info,
        codeUnitOffset: cursor.spanEndOffset,
      ),
      cursor,
    );
    return true;
  }

  int _tryOpenFootnoteDef(
    _LineCursor cursor, {
    required int lastMatched,
    required bool closedUnmatched,
  }) {
    final _FootnoteStartMatch? fn = _matchFootnoteStart(cursor);
    if (fn == null) {
      return 0;
    }
    if (!_canOpenBlock()) {
      return -1;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    cursor.advanceToNextNonSpace();
    cursor.advanceOffset(fn.consumedChars);
    final _FootnoteDefOpenBlock fnBlock = _FootnoteDefOpenBlock(
      blockId: _nextId(),
      startOffset: cursor.spanStartOffset,
      startLine: cursor.lineNumber,
      label: fn.label,
    );
    _addChild(fnBlock, cursor);
    return 1;
  }

  bool _appendLiteralTipLine(_OpenBlock tip, _LineCursor cursor) {
    if (tip is _CodeOpenBlock) {
      if (tip.isFenced) {
        cursor.findNextNonSpace();
        if (cursor.indent <= 3 &&
            _matchFenceClose(
              source,
              cursor.firstNonSpaceIndex,
              cursor.lineEnd,
              tip.fenceChar,
              tip.fenceLength,
            )) {
          tip.isClosed = true;
          tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
          _popLeaf();
          return true;
        }
        // Strip up to opening fence indent spaces.
        cursor.advanceColumns(tip.fenceIndent);
        tip.appendLine(source, cursor);
        tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
        return true;
      } else {
        // Indented code block.
        cursor.findNextNonSpace();
        if (cursor.blank) {
          cursor.advanceColumns(4);
          tip.appendLine(source, cursor, allowContiguous: false);
          tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
          return true;
        }
        if (cursor.indent >= 4) {
          cursor.advanceColumns(4);
          tip.appendLine(source, cursor, allowContiguous: false);
          tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
          return true;
        }
        _popLeaf();
        return false;
      }
    }

    if (tip is _MathOpenBlock) {
      if (_tryCloseMathBlock(tip, cursor)) {
        return true;
      }
      tip.lines.add(cursor.restOfLine());
      tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
      return true;
    }

    if (tip is _HtmlOpenBlock) {
      if (tip.blockType >= 6) {
        cursor.findNextNonSpace();
        if (cursor.blank) {
          _popLeaf();
          _markBlankLineOnStack();
          return true;
        }
      }
      tip.appendLine(source, cursor);
      tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
      if (tip.blockType <= 5 &&
          _matchHtmlBlockEndSpan(
            tip.blockType,
            source,
            cursor.index,
            cursor.lineEnd,
          )) {
        _popLeaf();
      }
      return true;
    }
    return false;
  }

  bool _tryOpenMathBlock(
    _LineCursor cursor,
    Int32List lineRanges, {
    required int lastMatched,
    required bool closedUnmatched,
    required int containerDepth,
    required _OpenBlock currentContainer,
  }) {
    final _MathOpenMatch? mathMatch = _matchMathOpen(
      cursor,
      lineRanges,
      activeDepth: containerDepth,
      currentContainer: currentContainer,
    );
    if (mathMatch == null) {
      return false;
    }
    if (!_canOpenBlock()) {
      return true;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    final _MathOpenBlock mathBlock = _MathOpenBlock(
      blockId: _nextId(),
      startOffset: cursor.spanStartOffset,
      startLine: cursor.lineNumber,
      kind: mathMatch.kind,
      singleLineLatex: mathMatch.singleLineLatex,
      firstLineLatex: mathMatch.firstLineLatex,
    );
    _addChild(mathBlock, cursor);
    if (mathBlock.isClosed) {
      _popLeaf();
    }
    return true;
  }

  bool _tryOpenHtmlBlock(
    _LineCursor cursor, {
    required int lastMatched,
    required bool closedUnmatched,
    required bool oldTipWasParagraph,
  }) {
    final bool tipIsActivePara = !closedUnmatched && oldTipWasParagraph;
    final int? htmlType = _matchHtmlBlockStart(
      source,
      cursor.firstNonSpaceIndex,
      cursor.lineEnd,
      allowType7: !tipIsActivePara,
    );
    if (htmlType == null) {
      return false;
    }
    if (!_canOpenBlock()) {
      return true;
    }
    if (!closedUnmatched) {
      _closeStackDownTo(lastMatched);
    }
    final _HtmlOpenBlock htmlBlock = _HtmlOpenBlock(
      blockId: _nextId(),
      startOffset: cursor.spanStartOffset,
      startLine: cursor.lineNumber,
      blockType: htmlType,
    );
    htmlBlock.appendLine(source, cursor);
    htmlBlock.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
    _addChild(htmlBlock, cursor);
    if (_githubListNesting && options.resolveHtml) {
      _noteHtmlBlockNesting(htmlBlock);
    }
    if (htmlType <= 5 &&
        _matchHtmlBlockEndSpan(
          htmlType,
          source,
          cursor.index,
          cursor.lineEnd,
        )) {
      _popLeaf();
    }
    return true;
  }

  bool _tryConvertParagraphToSetext(
    _ParagraphOpenBlock oldTip,
    _LineCursor cursor,
  ) {
    final int? setextLevel = _matchSetextUnderlineSpan(
      source,
      cursor.firstNonSpaceIndex,
      cursor.lineEnd,
    );
    if (setextLevel == null) {
      return false;
    }
    final String remaining = _extractLinkDefsFromParagraph(oldTip);
    if (remaining.isEmpty) {
      return false;
    }
    final _OpenBlock parent = _stack[_stack.length - 2];
    _stack.removeLast();
    _removeLastChild(parent);
    _extractExplicitId(remaining, enabled: options.explicitHeadingIds);
    // The heading text is a prefix of the paragraph's text after its link
    // definitions (an explicit id only removes units from its end), so the
    // paragraph's map past them is its map.
    final Int32List? textSegs = oldTip.textMap(
      this,
      oldTip.startOffset,
      dropPrefix: oldTip.linkDefPrefix,
    );
    final int textStartRel = _mapStartRel;
    final _HeadingOpenBlock heading = _HeadingOpenBlock(
      blockId: _nextId(),
      startOffset: oldTip.startOffset,
      startLine: oldTip.startLine,
      level: setextLevel,
      rawText: _explicitText,
      isSetext: true,
      explicitId: _explicitId,
      textStartRel: textStartRel,
      textSegs: textSegs,
    )..extendSpan(cursor.spanEndOffset, cursor.lineNumber);
    _addChild(heading, cursor);
    _popLeaf();
    return true;
  }

  bool _tryInterceptTableFromParagraph(
    _ParagraphOpenBlock oldTip,
    _LineCursor cursor,
    Int32List lineRanges,
  ) {
    final List<TableAlignment>? alignments = _matchTableDelimiterRowSpan(
      source,
      cursor.firstNonSpaceIndex,
      cursor.lineEnd,
      maxColumns: budgets.maxTableColumns,
    );
    if (alignments == null || alignments.length > budgets.maxTableColumns) {
      return false;
    }
    return _tryConvertParagraphTailToTable(
      oldTip,
      alignments,
      cursor,
      lineRanges,
    );
  }

  bool _tryConvertParagraphTailToTable(
    _ParagraphOpenBlock para,
    List<TableAlignment> alignments,
    _LineCursor delimiterCursor,
    Int32List lineRanges,
  ) {
    // First consume any leading link reference definitions from the paragraph!
    final String remaining = _extractLinkDefsFromParagraph(para);
    if (remaining.isEmpty) {
      return false;
    }
    final int lastNl = remaining.lastIndexOf('\n');
    final String headerLine = lastNl == -1
        ? remaining
        : remaining.substring(lastNl + 1);
    final int headerStart = para.lastLineLocalStart(lineRanges);
    assert(
      source.startsWith(headerLine, headerStart),
      'the header row is the last line of the paragraph',
    );
    final TableCellSources cellSources = TableCellSources(
      alignments.length,
      headerLine: delimiterCursor.lineNumber - 1,
    );
    final List<String> headerCells = splitTableRowSpan(
      source,
      headerStart,
      headerStart + headerLine.length,
      cellSources,
      maxColumns: alignments.length + 1,
      sourceMap: sourceMap,
      sourceBase: baseOffset,
    );
    if (headerCells.length != alignments.length) {
      return false;
    }
    // Check that either header or delimiter line actually contains a pipe
    // unless multi-column. Single-column table without pipes would shadow
    // setext heading, which was already checked before tables.
    if (!headerLine.contains('|') &&
        !_spanContainsCodeUnit(
          source,
          delimiterCursor.lineStart,
          delimiterCursor.lineEnd,
          0x7C,
        )) {
      return false;
    }

    if (lastNl == -1) {
      // Convert the paragraph block to a table in place. A paragraph holding
      // the engine's first block id keeps it, as the block it replaces holds
      // that id.
      final bool tookId = !identical(para.blockId, firstBlockId);
      if (tookId) {
        para.blockId = _nextId();
      }
      para.table = _OpenTable(
        alignments,
        headerCells,
        cellSources,
        tookId: tookId,
      );
      para.endsWithBlank = false;
      para.extendSpan(
        delimiterCursor.spanEndOffset,
        delimiterCursor.lineNumber,
      );
      if (reportBlockUse && delimiterCursor.lineEnd >= source.length) {
        _hazards!.recordUnterminatedTableConfirmation(para.startOffset);
      }
      return true;
    } else {
      if (!_canOpenBlock()) {
        // The delimiter row is the refused line: it is consumed and added
        // nowhere, so the paragraph keeps the lines before it.
        return true;
      }
      // Split preceding lines into closed paragraph, then open table.
      final int origParaLineCount = para.lineCount;
      final int headerSourceLineIdx = origParaLineCount - 1;
      final int headerSrcLineIndex = para.firstLineIndex + headerSourceLineIdx;
      final int keptStart = para.linkDefPrefix;
      para.keepTextRange(keptStart, keptStart + lastNl);
      para.linkDefPrefix = 0;
      para.finalizedText = null;
      if (headerSourceLineIdx > 0) {
        final int prevLineIndex = headerSrcLineIndex - 1;
        final int prevEnd = lineRanges[prevLineIndex * 2 + 1];
        para.endOffset = _srcEnd(
          prevEnd < source.length ? prevEnd + 1 : prevEnd,
        );
        para.endLine = _lineNumber(prevLineIndex);
        para.lineCount--;
      }
      _popLeaf();
      final int headerLineStart = lineRanges[headerSrcLineIndex * 2];
      final int headerStartOffset = _src(headerLineStart);
      final int headerStartLine = _lineNumber(headerSrcLineIndex);
      if (reportBlockUse) {
        // When the delimiter row is unterminated, extending it can revert the
        // table back into paragraph text. When terminated, if
        // `headerSrcLineIndex` would open another block from a fresh root,
        // reparsing from `headerStartOffset` cannot reproduce this table.
        if (delimiterCursor.lineEnd >= source.length) {
          _hazards!.recordUnterminatedTableConfirmation(headerStartOffset);
        } else if (_stack.length == 1 &&
            _splitHeaderDiffersFromFreshRoot(
              headerSrcLineIndex,
              headerLineStart,
              lineRanges[headerSrcLineIndex * 2 + 1],
              headerStartOffset,
              headerStartLine,
              headerLine,
            )) {
          _hazards!.recordContextLineHazard(headerStartOffset);
        }
      }
      final _ParagraphOpenBlock table =
          _ParagraphOpenBlock(
              blockId: _nextId(),
              startOffset: headerStartOffset,
              startLine: headerStartLine,
            )
            ..table = _OpenTable(alignments, headerCells, cellSources)
            ..extendSpan(
              delimiterCursor.spanEndOffset,
              delimiterCursor.lineNumber,
            );
      _addChild(table, delimiterCursor);
      return true;
    }
  }

  /// Splits the row of [table] that is the local range [lineStart] to
  /// [lineEnd] of [source] into at most its columns, and records in its
  /// [_OpenTable.cellSources] where each cell starts in the source, a full
  /// row of entries.
  @pragma('vm:prefer-inline')
  List<String> _splitRecordedTableRow(
    _OpenTable table,
    int lineStart,
    int lineEnd,
  ) {
    final TableCellSources cellSources = table.cellSources;
    assert(cellSources.columns == table.alignments.length);
    return splitTableRowRecording(
      source,
      lineStart,
      lineEnd,
      cellSources,
      sourceMap: sourceMap,
      sourceBase: baseOffset,
    );
  }

  /// Whether a paragraph continuation line split off as a top-level table
  /// header would open a different block (indented code, Type 7 HTML, a list,
  /// or a link reference definition) if reparsed from a fresh document root.
  @pragma('vm:never-inline')
  bool _splitHeaderDiffersFromFreshRoot(
    int lineIdx,
    int lineStart,
    int lineEnd,
    int spanStartOffset,
    int lineNum,
    String headerLine,
  ) {
    final _LineCursor look = _lookaheadCursor ??= _LineCursor(source);
    look.reset(
      lineIndex: lineIdx,
      lineStart: lineStart,
      lineEnd: lineEnd,
      spanStartOffset: spanStartOffset,
      spanEndOffset: _srcEnd(lineEnd < source.length ? lineEnd + 1 : lineEnd),
      lineNumber: lineNum,
    );
    look.findNextNonSpace();
    if (look.indent >= 4) {
      return true;
    }
    final int firstCu = look.peekCodeUnitAtNonSpace();
    if (firstCu < 0) {
      return false;
    }
    if (firstCu == 0x3C &&
        _matchHtmlBlockStart(
              source,
              look.firstNonSpaceIndex,
              lineEnd,
              allowType7: true,
            ) !=
            null) {
      return true;
    }
    if (0 < budgets.maxNestingDepth &&
        (firstCu == 0x2D ||
            firstCu == 0x2B ||
            firstCu == 0x2A ||
            isAsciiDigit(firstCu)) &&
        _matchListMarker(
          look,
          interruptingParagraph: false,
          skipThematicCheck: true,
        )) {
      return true;
    }
    if (firstCu == 0x5B || firstCu >= 0x80) {
      final String trimmed = firstCu == 0x5B
          ? headerLine
          : headerLine.trimLeft();
      if (trimmed.isNotEmpty &&
          trimmed.codeUnitAt(0) == 0x5B &&
          _parseLeadingLinkDef(trimmed) != null) {
        return true;
      }
    }
    return false;
  }

  void _addChild(_OpenBlock child, _LineCursor cursor) {
    final _OpenBlock parent = _stack[_stack.length - 1];
    if (_loopLineOffset >= 0) {
      _noteLineOpen(parent, cursor.lineNumber);
    }
    if (parent is _ListItemOpenBlock) {
      if ((parent.hadBlankBeforeChild ||
              (parent.children.isNotEmpty &&
                  parent.children[parent.children.length - 1]
                      is _ListOpenBlock &&
                  parent.children[parent.children.length - 1].endsWithBlank)) &&
          parent.children.isNotEmpty) {
        parent.hasBlankBetweenChildren = true;
      }
      parent.hadBlankBeforeChild = false;
      parent.hadContentLine = true;
      parent.children.add(child);
    } else if (parent is _ListOpenBlock && child is _ListItemOpenBlock) {
      if (parent.items.isNotEmpty &&
          parent.items[parent.items.length - 1].endsWithBlank) {
        parent.tight = false;
      }
      parent.items.add(child);
    } else if (parent is _DocOpenBlock) {
      parent.children.add(child);
    } else if (parent is _BlockQuoteOpenBlock) {
      parent.children.add(child);
    } else if (parent is _FootnoteDefOpenBlock) {
      parent.children.add(child);
    }
    _stack.add(child);
    _blockCount++;
    child.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
  }

  void _removeLastChild(_OpenBlock parent) {
    if (parent is _DocOpenBlock && parent.children.isNotEmpty) {
      parent.children.removeLast();
    } else if (parent is _BlockQuoteOpenBlock && parent.children.isNotEmpty) {
      parent.children.removeLast();
    } else if (parent is _ListItemOpenBlock && parent.children.isNotEmpty) {
      parent.children.removeLast();
    } else if (parent is _FootnoteDefOpenBlock && parent.children.isNotEmpty) {
      parent.children.removeLast();
    }
  }

  _OpenBlock? _lastChildOf(_OpenBlock parent) {
    if (parent is _DocOpenBlock && parent.children.isNotEmpty) {
      return parent.children[parent.children.length - 1];
    }
    if (parent is _BlockQuoteOpenBlock && parent.children.isNotEmpty) {
      return parent.children[parent.children.length - 1];
    }
    if (parent is _ListItemOpenBlock && parent.children.isNotEmpty) {
      return parent.children[parent.children.length - 1];
    }
    if (parent is _FootnoteDefOpenBlock && parent.children.isNotEmpty) {
      return parent.children[parent.children.length - 1];
    }
    return null;
  }

  void _popLeaf() {
    if (_stack.length <= 1) {
      return;
    }
    final _OpenBlock closed = _stack.removeLast();
    _finalizeOpenBlock(closed);
    if (topCloseLog != null && _stack.length == 1) {
      _logTopClose();
    }
  }

  void _closeTopBlock() {
    if (_stack.length <= 1) {
      return;
    }
    final _OpenBlock closed = _stack.removeLast();
    _finalizeOpenBlock(closed);
    if (topCloseLog != null && _stack.length == 1) {
      _logTopClose();
    }
  }

  /// The ids the parse of the source before the document offset [offset]
  /// gives the blocks its line loop opens: those the line loop gave the
  /// top-level blocks that start before [offset], as no block opens past
  /// the close of the last of them before the next top-level block.
  /// [offset] is the start of a top-level block, or of a line in a
  /// top-level paragraph or code block, whose lines from [offset] on opened
  /// nothing. Read only for a refusal.
  int _idCountBefore(int offset) => _loopCounts(_slotsBefore(offset)).ids;

  /// The blocks the parse of the source before the document offset
  /// [offset] opens in its line loop, for an [offset] as [_idCountBefore]
  /// takes it.
  int _blockCountBefore(int offset) =>
      _blockCountStart + _loopCounts(_slotsBefore(offset)).blocks;

  /// The number of top-level blocks that start before the document offset
  /// [offset].
  int _slotsBefore(int offset) {
    final List<_OpenBlock> slots = _root.children;
    int k = slots.length;
    while (k > 0 && slots[k - 1].startOffset >= offset) {
      k--;
    }
    return k;
  }

  /// The ids and the blocks the line loop gave the first [slotCount]
  /// top-level blocks, read from them and the blocks inside them: each
  /// took one id and one block of the budget as it opened, a setext
  /// heading one more of each for the paragraph it replaced, and a table a
  /// paragraph became in place one more id when it took one
  /// ([_OpenTable.tookId]).
  ({int ids, int blocks}) _loopCounts(int slotCount) {
    int ids = 0;
    int blocks = 0;
    final List<_OpenBlock> pending = _root.children.sublist(0, slotCount);
    while (pending.isNotEmpty) {
      final _OpenBlock block = pending.removeLast();
      ids++;
      blocks++;
      switch (block) {
        case _HeadingOpenBlock(isSetext: true):
          ids++;
          blocks++;
        case _ParagraphOpenBlock(table: _OpenTable(tookId: true)):
          ids++;
        case _ListOpenBlock(:final List<_ListItemOpenBlock> items):
          pending.addAll(items);
        case _ListItemOpenBlock(:final List<_OpenBlock> children):
          pending.addAll(children);
        case _BlockQuoteOpenBlock(:final List<_OpenBlock> children):
          pending.addAll(children);
        case _FootnoteDefOpenBlock(:final List<_OpenBlock> children):
          pending.addAll(children);
        default:
          break;
      }
    }
    return (ids: ids, blocks: blocks);
  }

  void _closeStackDownTo(int targetDepth) {
    while (_stack.length - 1 > targetDepth) {
      _closeTopBlock();
    }
  }

  void _markBlankLineOnStack() {
    final _OpenBlock tip = _stack[_stack.length - 1];
    tip.endsWithBlank = true;
    if (tip is _ListItemOpenBlock) {
      if (tip.children.isNotEmpty) {
        tip.hadBlankBeforeChild = true;
      }
    } else if (tip is _ListOpenBlock) {
      if (tip.items.isNotEmpty) {
        tip.items[tip.items.length - 1].endsWithBlank = true;
      }
    } else if (tip is _FootnoteDefOpenBlock) {
      tip.hadBlankLine = true;
    }
    // Propagate blank line marker to direct list item parent if its last child
    // ended on a blank line (except inside blockquote/code/html).
    for (int i = _stack.length - 1; i >= 1; i--) {
      final _OpenBlock b = _stack[i];
      if (b is _ListItemOpenBlock && i == _stack.length - 1) {
        b.endsWithBlank = true;
      } else if (b is _ListOpenBlock && i == _stack.length - 2) {
        if (b.items.isNotEmpty) {
          b.items[b.items.length - 1].endsWithBlank = true;
        }
      }
    }
  }

  void _clearEndsWithBlankUpTo(_OpenBlock node) {
    for (int i = _stack.length - 1; i >= 1; i--) {
      _stack[i].endsWithBlank = false;
    }
  }

  void _finalizeOpenBlock(_OpenBlock block) {
    if (block is _ParagraphOpenBlock && !block.isTable) {
      block.finalizedText = _extractLinkDefsFromParagraph(block);
    } else if (block is _BlockQuoteOpenBlock) {
      // A blank line inside a blockquote (`>`) does not propagate out as a
      // blank line separating outer list items.
      block.endsWithBlank = false;
      _extendFromChildren(block, block.children);
    } else if (block is _ListItemOpenBlock) {
      _extendFromChildren(block, block.children);
      if (block.children.isNotEmpty &&
          block.children[block.children.length - 1] is _ListOpenBlock &&
          block.children[block.children.length - 1].endsWithBlank) {
        block.endsWithBlank = true;
      }
      if (block.hasBlankBetweenChildren) {
        // Parent list becomes loose when item contains >= 2 direct blocks
        // separated by a blank line.
        final _OpenBlock parent = _stack[_stack.length - 1];
        if (parent is _ListOpenBlock) {
          parent.tight = false;
        }
      }
    } else if (block is _ListOpenBlock) {
      _extendFromChildren(block, block.items);
      if (block.items.isNotEmpty &&
          block.items[block.items.length - 1].endsWithBlank) {
        block.endsWithBlank = true;
      }
      // Check item-to-item blank lines and internal child blank lines.
      for (int i = 0; i < block.items.length; i++) {
        final _ListItemOpenBlock item = block.items[i];
        if (item.hasBlankBetweenChildren) {
          block.tight = false;
          break;
        }
        if (i + 1 < block.items.length) {
          final _ListItemOpenBlock nextItem = block.items[i + 1];
          if (item.endsWithBlank ||
              (item.children.isNotEmpty &&
                  item.children[item.children.length - 1].endsWithBlank)) {
            block.tight = false;
            break;
          }
          if (item.children.isEmpty &&
              item.startLine + 1 < nextItem.startLine) {
            block.tight = false;
            break;
          }
        }
      }
    } else if (block is _FootnoteDefOpenBlock) {
      _extendFromChildren(block, block.children);
    }

    if (_stack.length > 1) {
      final _OpenBlock parent = _stack[_stack.length - 1];
      if (block.endOffset > parent.endOffset) {
        parent.endOffset = block.endOffset;
      }
      if (block.endLine > parent.endLine) {
        parent.endLine = block.endLine;
      }
    } else if (recordBoundaries &&
        _hasTopLevelFinalizeOptions &&
        (_inTopLevelDefList ||
            block is _HtmlOpenBlock ||
            (block is _ParagraphOpenBlock && block.hasDefListStarter))) {
      _onTopLevelBlockFinalized(block);
    }
  }

  /// Updates the definition-list and HTML-container state that idle
  /// boundaries read, after the top-level [block] closes.
  ///
  /// Called only while a definition list is open, for an HTML block, or for a
  /// paragraph with a definition-list starter: with no definition list open,
  /// any other block would store false into the already false
  /// [_inTopLevelDefList] and leave [_htmlContainerState] unchanged.
  void _onTopLevelBlockFinalized(_OpenBlock block) {
    assert(() {
      TopLevelFinalizeProbe.calls++;
      return true;
    }());
    if (block is _FootnoteDefOpenBlock) {
      return;
    }
    if (block is _ParagraphOpenBlock && !block.isTable) {
      if (!options.definitionLists ||
          (!block.hasDefListStarter && !_inTopLevelDefList)) {
        _inTopLevelDefList = false;
        return;
      }
      final String text = block.finalizedText ?? '';
      if (text.isEmpty) {
        return;
      }
      String? effectiveText = text;
      if (block.hasAbbrCandidate && options.abbreviations) {
        effectiveText = _previewTextAfterAbbreviationDefs(text);
        if (effectiveText == null || effectiveText.isEmpty) {
          return;
        }
      }
      if (block.hasDefListStarter && _paragraphStartsDefList(effectiveText)) {
        _inTopLevelDefList = true;
      } else if (_inTopLevelDefList && effectiveText.codeUnitAt(0) == 0x3A) {
        _inTopLevelDefList = true;
      } else {
        _inTopLevelDefList = false;
      }
      return;
    }
    if (block is _CodeOpenBlock && !block.isFenced) {
      if (!options.definitionLists || !_inTopLevelDefList) {
        _inTopLevelDefList = false;
      }
      return;
    }
    _inTopLevelDefList = false;
    if (block is _HtmlOpenBlock &&
        (options.detailsBlocks || _foldsFigures || options.alignedBlocks)) {
      if (_htmlContainerState == 0 && !_mayOpenHtmlContainerExtension(block)) {
        return;
      }
      final String literal = block.materializeLiteral(source);
      _htmlContainerState = _advanceHtmlContainerState(
        _htmlContainerState,
        literal,
      );
    }
  }

  bool _mayOpenHtmlContainerExtension(_HtmlOpenBlock block) {
    if (block.rawContiguous) {
      int pos = block.rawStart;
      final int end = block.rawEnd;
      if (pos < 0 || pos >= end) {
        return false;
      }
      while (pos < end && _isRegExpWs(source.codeUnitAt(pos))) {
        pos++;
      }
      if (pos >= end || source.codeUnitAt(pos) != 0x3C) {
        return false;
      }
      return _opensHtmlContainerExtensionAt(pos, end);
    }
    // A top-level HTML block's lines are one source run: with no container
    // around it no line starts inside a tab, and line endings are normalized
    // before parsing. The block reaches this branch only if that changes.
    // A line's spaces from a partly consumed tab are blank, so the scan
    // reads each line's source alone.
    for (int i = 0; i < block.recordedLineCount; i++) {
      int pos = block.lineStartOf(i);
      final int end = block.lineEndOf(i);
      while (pos < end && _isRegExpWs(source.codeUnitAt(pos))) {
        pos++;
      }
      if (pos >= end) {
        continue;
      }
      if (source.codeUnitAt(pos) != 0x3C) {
        return false;
      }
      return _opensHtmlContainerExtensionAt(pos, end);
    }
    return false;
  }

  /// Whether the tag at [pos] of [source], before [end], opens a container
  /// one of the HTML container extensions folds.
  bool _opensHtmlContainerExtensionAt(int pos, int end) =>
      (options.detailsBlocks &&
          _matchesAsciiIgnoreCaseSpan(source, pos, end, '<details')) ||
      (_foldsFigures &&
          _matchesAsciiIgnoreCaseSpan(source, pos, end, '<figure')) ||
      (options.alignedBlocks &&
          (_matchesAsciiIgnoreCaseSpan(source, pos, end, '<div') ||
              (options.resolveHtml &&
                  keepsHtmlElement(options, 'center') &&
                  _matchesAsciiIgnoreCaseSpan(source, pos, end, '<center'))));

  static bool _paragraphStartsDefList(String text) {
    int pos = 0;
    final int len = text.length;
    while (true) {
      final int nl = text.indexOf('\n:', pos);
      if (nl < 0) {
        return false;
      }
      final int afterColon = nl + 2;
      if (afterColon >= len || _isRegExpWs(text.codeUnitAt(afterColon))) {
        return true;
      }
      pos = afterColon;
    }
  }

  static String? _previewTextAfterAbbreviationDefs(String text) {
    final List<String> lines = text.split('\n');
    final List<String> remaining = <String>[];
    for (final String line in lines) {
      if (line.contains('*[')) {
        final RegExpMatch? m = _abbrDefPattern.firstMatch(line.trim());
        if (m != null && m.group(1)!.trim().isNotEmpty) {
          continue;
        }
      }
      remaining.add(line);
    }
    if (remaining.isEmpty) {
      return null;
    }
    return remaining.length == 1 ? remaining.first : remaining.join('\n');
  }

  int _advanceHtmlContainerState(int initialState, String literal) {
    if (!options.resolveHtml) {
      int state = initialState;
      int pos = 0;
      final int len = literal.length;
      while (pos < len) {
        switch (state) {
          case 0:
            if (options.detailsBlocks &&
                _matchesDetailsOpenSlice(literal, pos, len)) {
              return 1;
            }
            if (_foldsFigures) {
              if (_isFigureOpenSlice(literal, pos, len)) {
                return 2;
              }
              int openStart = pos;
              while (openStart < len &&
                  _isRegExpWs(literal.codeUnitAt(openStart))) {
                openStart++;
              }
              final int? tagEnd = _findHtmlOpenTagEnd(
                literal,
                openStart,
                '<figure',
              );
              if (tagEnd != null) {
                int k = tagEnd;
                while (k < len) {
                  final int cu = literal.codeUnitAt(k);
                  if (cu != 0x20 && cu != 0x09) {
                    break;
                  }
                  k++;
                }
                if (k >= len) {
                  return 2;
                }
                final int remStart = literal.codeUnitAt(k) == 0x0A ? k + 1 : k;
                final ({int start, int end}) remTrim = _trimmedSliceBounds(
                  literal,
                  remStart,
                  len,
                );
                if (remTrim.start >= remTrim.end) {
                  return 2;
                }
                state = 2;
                pos = remStart;
                continue;
              }
            }
            if (options.alignedBlocks &&
                _parseDivAlignSlice(literal, pos, len) != null) {
              return 3;
            }
            return 0;
          case 1:
            return _isClosingTagSlice(literal, pos, len, '</details>') ? 0 : 1;
          case 2:
            if (_isClosingTagSlice(literal, pos, len, '</figure>')) {
              return 0;
            }
            if (_isFigcaptionBodySlice(literal, pos, len)) {
              return 2;
            }
            int lineStart = pos;
            bool closed = false;
            int trailingStart = len;
            while (lineStart < len) {
              final int nl = literal.indexOf('\n', lineStart);
              final int lineEnd = nl == -1 ? len : nl;
              final int nextStart = nl == -1 ? len : nl + 1;
              final bool lineClosed = _matchFigureCloseLineBounds(
                literal,
                lineStart,
                lineEnd,
              ).closed;
              if (lineClosed) {
                closed = true;
                trailingStart = nextStart;
                break;
              }
              lineStart = nextStart;
            }
            if (!closed) {
              return 2;
            }
            final ({int start, int end}) trail = _trimmedSliceBounds(
              literal,
              trailingStart,
              len,
            );
            if (trail.start >= trail.end) {
              return 0;
            }
            state = 0;
            pos = trailingStart;
            continue;
          case 3:
            return _isClosingTagSlice(literal, pos, len, '</div>') ? 0 : 3;
        }
        break;
      }
      return state;
    }

    // `resolveHtml: true`: encode open container state as `(depth << 3) | kind`
    // (`kind`: 1 = `<details>`, 2 = `<figure>`, 3 = `<div align>`,
    // 4 = `<center>`).
    int state = initialState;
    int pos = 0;
    final int len = literal.length;
    while (pos < len) {
      if (state == 0) {
        if (options.detailsBlocks &&
            _matchesDetailsOpenSlice(literal, pos, len, resolveHtml: true)) {
          return (1 << 3) | 1;
        }
        if (_foldsFigures) {
          if (_isFigureOpenSlice(literal, pos, len)) {
            return (1 << 3) | 2;
          }
          int openStart = pos;
          while (openStart < len &&
              _isRegExpWs(literal.codeUnitAt(openStart))) {
            openStart++;
          }
          final int? tagEnd = _findHtmlOpenTagEnd(
            literal,
            openStart,
            '<figure',
          );
          if (tagEnd != null) {
            int k = tagEnd;
            while (k < len) {
              final int cu = literal.codeUnitAt(k);
              if (cu != 0x20 && cu != 0x09) {
                break;
              }
              k++;
            }
            if (k >= len) {
              return (1 << 3) | 2;
            }
            final int remStart = literal.codeUnitAt(k) == 0x0A ? k + 1 : k;
            final ({int start, int end}) remTrim = _trimmedSliceBounds(
              literal,
              remStart,
              len,
            );
            if (remTrim.start >= remTrim.end) {
              return (1 << 3) | 2;
            }
            state = (1 << 3) | 2;
            pos = remStart;
            continue;
          }
        }
        if (options.alignedBlocks &&
            _parseDivAlignOpenSlice(
                  literal,
                  pos,
                  len,
                  htmlTokenProfileOf(options),
                  lowercaseIds: lowercasesAuthorIds(options),
                  controlFree: githubControlSite < 0,
                ) !=
                null) {
          return (1 << 3) | 3;
        }
        if (options.alignedBlocks &&
            keepsHtmlElement(options, 'center') &&
            _parseCenterOpenSlice(
                  literal,
                  pos,
                  len,
                  htmlTokenProfileOf(options),
                  lowercaseIds: lowercasesAuthorIds(options),
                  controlFree: githubControlSite < 0,
                ) !=
                null) {
          return (1 << 3) | 4;
        }
        return 0;
      }
      final int kind = state & 7;
      final int depth = state >> 3;
      if (kind == 2) {
        if (_isClosingTagSlice(literal, pos, len, '</figure>')) {
          return 0;
        }
        if (_isFigcaptionBodySlice(literal, pos, len)) {
          return state;
        }
        int lineStart = pos;
        bool closed = false;
        int trailingStart = len;
        while (lineStart < len) {
          final int nl = literal.indexOf('\n', lineStart);
          final int lineEnd = nl == -1 ? len : nl;
          final int nextStart = nl == -1 ? len : nl + 1;
          final bool lineClosed = _matchFigureCloseLineBounds(
            literal,
            lineStart,
            lineEnd,
          ).closed;
          if (lineClosed) {
            closed = true;
            trailingStart = nextStart;
            break;
          }
          lineStart = nextStart;
        }
        if (!closed) {
          return state;
        }
        final ({int start, int end}) trail = _trimmedSliceBounds(
          literal,
          trailingStart,
          len,
        );
        if (trail.start >= trail.end) {
          return 0;
        }
        state = 0;
        pos = trailingStart;
        continue;
      }
      if (kind == 1 || kind == 3 || kind == 4) {
        // The end tag that closes the container ends it where it stands:
        // the HTML after it on the block's lines starts a new state.
        final ({int depth, int closeStart, int closeEnd}) scan =
            _scanHtmlTagClose(
              literal,
              pos,
              len,
              kind == 1
                  ? 'details'
                  : kind == 3
                  ? 'div'
                  : 'center',
              depth,
            );
        if (scan.depth > 0) {
          return (scan.depth << 3) | kind;
        }
        int trailStart = scan.closeEnd;
        while (trailStart < len &&
            (literal.codeUnitAt(trailStart) == 0x20 ||
                literal.codeUnitAt(trailStart) == 0x09)) {
          trailStart++;
        }
        if (trailStart < len && literal.codeUnitAt(trailStart) == 0x0A) {
          trailStart++;
        }
        final ({int start, int end}) trail = _trimmedSliceBounds(
          literal,
          trailStart,
          len,
        );
        if (trail.start >= trail.end) {
          return 0;
        }
        state = 0;
        pos = trailStart;
        continue;
      }
      break;
    }
    return state;
  }

  void _extendFromChildren(_OpenBlock parent, List<_OpenBlock> children) {
    if (children.isEmpty) {
      return;
    }
    final _OpenBlock last = children[children.length - 1];
    if (last.endOffset > parent.endOffset) {
      parent.endOffset = last.endOffset;
    }
    if (last.endLine > parent.endLine) {
      parent.endLine = last.endLine;
    }
  }

  String _extractLinkDefsFromParagraph(_ParagraphOpenBlock para) {
    para.linkDefPrefix = 0;
    if (para.lineCount == 0) {
      return '';
    }
    if (para.rawContiguous) {
      final int start = para.rawStart;
      final int end = para.rawEnd;
      if (start >= end) {
        return '';
      }
      final int cu0 = source.codeUnitAt(start);
      bool mayStartWithBracket = false;
      if (cu0 == 0x5B) {
        mayStartWithBracket = true;
      } else if (cu0 <= 0x20 || cu0 >= 0x80) {
        int nl = source.indexOf('\n', start);
        if (nl < 0 || nl > end) {
          nl = end;
        }
        final String trimmed = source.substring(start, nl).trimLeft();
        mayStartWithBracket =
            trimmed.isNotEmpty && trimmed.codeUnitAt(0) == 0x5B;
      }
      if (!mayStartWithBracket) {
        return trimTrailingSpacesAndTabsSlice(source, start, end);
      }
      return _consumeLinkDefsFromText(para, source.substring(start, end));
    }

    final String text = para.buildText(source);
    if (text.isEmpty) {
      return '';
    }
    bool mayStartWithBracket = false;
    final int cu0 = text.codeUnitAt(0);
    if (cu0 == 0x5B) {
      mayStartWithBracket = true;
    } else if (cu0 <= 0x20 || cu0 >= 0x80) {
      final int nl = text.indexOf('\n');
      final String trimmed = (nl < 0 ? text : text.substring(0, nl)).trimLeft();
      mayStartWithBracket = trimmed.isNotEmpty && trimmed.codeUnitAt(0) == 0x5B;
    }
    if (!mayStartWithBracket) {
      return trimTrailingSpacesAndTabs(text);
    }
    return _consumeLinkDefsFromText(para, text);
  }

  /// Records each link reference definition that leads [initialText], the
  /// text of [para], and returns the text after them, trailing spaces and
  /// tabs trimmed; [para]'s [_ParagraphOpenBlock.linkDefPrefix] is the number
  /// of units they take.
  ///
  /// A definition's span is the source of its text from its `[` to its last
  /// destination or title unit, through [para]'s map, on the lines that
  /// source runs over (the paragraph's lines are consecutive source lines).
  String _consumeLinkDefsFromText(
    _ParagraphOpenBlock para,
    String initialText,
  ) {
    String text = initialText;
    // The map of [initialText], read at the first definition recorded: the
    // source offset of its position 0, and the map itself when its text is
    // not one source run.
    int mapAt = -1;
    TextSourceMap? map;
    int consumed = 0;
    int line = para.startLine;
    while (text.isNotEmpty) {
      final _LinkDefMatch? match = _parseLeadingLinkDef(text);
      if (match == null) {
        break;
      }
      final int defStart = consumed + match.start;
      final int defEnd = consumed + match.end;
      // Only spaces lead a definition, and only spaces, tabs and its line end
      // follow it, so its lines are the line it starts on and the line ends
      // inside it.
      assert(countNewlinesSlice(initialText, consumed, defStart) == 0);
      assert(
        countNewlinesSlice(initialText, defStart, defEnd) == match.lineEnds,
      );
      final int startLine = line;
      final int endLine = startLine + match.lineEnds;
      final String norm = normalizeLinkLabel(match.label);
      Map<String, MarkdownLinkDefinition>? defs = _linkDefinitions;
      final DefinitionKeySeed? seed = keySeed;
      if (norm.isNotEmpty &&
          (seed == null
              ? (defs == null ||
                    (defs.length < _maxLinkDefinitions &&
                        !defs.containsKey(norm)))
              : _takesSeededLinkLabel(seed, defs, norm))) {
        final Map<String, MarkdownLinkDefinition> target = defs ??=
            <String, MarkdownLinkDefinition>{};
        _linkDefinitions = target;
        if (mapAt < 0) {
          final Int32List? segs = para.textMap(this, para.startOffset);
          mapAt = para.startOffset + _mapStartRel;
          if (segs != null) {
            map = TextSourceMap(para.startOffset, segs);
          }
        }
        final TextSourceMap? segMap = map;
        target[norm] = MarkdownLinkDefinition(
          label: match.label,
          normalizedLabel: norm,
          destination: match.destination,
          title: match.title,
          span: SourceSpan(
            startOffset: _mappedStartOf(segMap, mapAt, defStart),
            endOffset: _mappedEndOf(segMap, mapAt, defEnd),
            startLine: startLine,
            endLine: endLine,
          ),
        );
      }
      final int consumedEnd = consumed + match.consumedLength;
      final int nextLine =
          consumedEnd > defEnd &&
              initialText.codeUnitAt(consumedEnd - 1) == 0x0A
          ? endLine + 1
          : endLine;
      assert(
        countNewlinesSlice(initialText, defEnd, consumedEnd) ==
            nextLine - endLine,
      );
      line = nextLine;
      consumed = consumedEnd;
      text = text.substring(match.consumedLength);
    }
    para.linkDefPrefix = consumed;
    return trimTrailingSpacesAndTabs(text);
  }

  /// The number of recorded lines of [block]'s literal: all of a fenced
  /// block's, and an indented block's before its trailing blank lines.
  @pragma('vm:prefer-inline')
  int _codeLineCount(_CodeOpenBlock block) =>
      block.rawContiguous ? 1 : _recordedCodeLineCount(block);

  /// [_codeLineCount] of a block whose lines are recorded one by one.
  int _recordedCodeLineCount(_CodeOpenBlock block) {
    int n = block.recordedLineCount;
    if (!block.isFenced) {
      while (n > 0 &&
          _isBlankLineRange(
            source,
            block.lineStartOf(n - 1),
            block.lineEndOf(n - 1),
          )) {
        n--;
      }
    }
    return n;
  }

  /// The literal of [block]: its contiguous run, or its first [lineCount]
  /// recorded lines, each one's spaces from a partly consumed tab before
  /// its source, followed by a line end each; empty with no line.
  ///
  /// A contiguous run ends at its last line's end, so when the source has a
  /// line feed there the literal is one copy of the source through it.
  @pragma('vm:prefer-inline')
  String _codeLiteral(_CodeOpenBlock block, int lineCount) {
    if (block.rawContiguous) {
      final int end = block.rawEnd;
      return end < source.length && source.codeUnitAt(end) == 0x0A
          ? source.substring(block.rawStart, end + 1)
          : '${source.substring(block.rawStart, end)}\n';
    }
    return _recordedCodeLiteral(block, lineCount);
  }

  /// [_codeLiteral] of a block whose lines are recorded one by one.
  String _recordedCodeLiteral(_CodeOpenBlock block, int lineCount) {
    if (lineCount == 0) {
      return '';
    }
    return block.recordedLiteral(source, lineCount);
  }

  /// The map from the positions of [_codeLiteral] of [block] and
  /// [lineCount] to the source, as a block spanning from [relativeTo]
  /// records it: returns its [RawCodeBlock.textSegs], its
  /// [RawCodeBlock.textStartRel] in [_mapStartRel]. Each line's spaces from a
  /// partly consumed tab map to that tab, and its source and line end map to
  /// themselves.
  @pragma('vm:prefer-inline')
  Int32List? _codeLiteralMap(
    _CodeOpenBlock block,
    int lineCount,
    int relativeTo,
  ) {
    if (block.rawContiguous && sourceMap == null) {
      _mapStartRel = baseOffset + block.rawStart - relativeTo;
      return null;
    }
    return _mappedCodeLiteralMap(block, lineCount, relativeTo);
  }

  /// [_codeLiteralMap] of a block whose literal is not one source run from
  /// [baseOffset].
  Int32List? _mappedCodeLiteralMap(
    _CodeOpenBlock block,
    int lineCount,
    int relativeTo,
  ) {
    _appendLineRecords(_emptyMapBuilder(), block, lineCount);
    return _builtMap(relativeTo);
  }

  /// Appends to [builder] the source of the first [lineCount] lines of
  /// [block] (all of its contiguous run when its lines are one), each line's
  /// spaces from a partly consumed tab as a pad at that tab, then its source
  /// and its line end where the source has one. Returns the local end of the
  /// last line appended, before its line end.
  int _appendLineRecords(
    TextSourceMapBuilder builder,
    _LineRecords block,
    int lineCount,
  ) {
    final int srcLen = source.length;
    if (block.rawContiguous) {
      final int end = block.rawEnd;
      _appendSource(builder, block.rawStart, end < srcLen ? end + 1 : end);
      return end;
    }
    int end = 0;
    for (int i = 0; i < lineCount; i++) {
      final int width = block.padWidthOf(i);
      if (width > 0) {
        builder.pad(_src(block.padTabOf(i)), width);
      }
      end = block.lineEndOf(i);
      _appendSource(
        builder,
        block.lineStartOf(i),
        end < srcLen ? end + 1 : end,
      );
    }
    return end;
  }

  /// The map from the positions of [_HtmlOpenBlock.materializeLiteral] of
  /// [block] to the source, relative to [spanStart], the block's span start
  /// ([RawHtmlBlock.literalMap]): null when the literal is the source run
  /// that starts at [spanStart], which the builder's identity start alone
  /// decides. Each line's spaces from a partly consumed tab map to that
  /// tab, its source and line end to themselves, and the final line end the
  /// literal adds where the source has none to the source end.
  Int32List? _htmlLiteralMap(_HtmlOpenBlock block, int spanStart) {
    if (block.rawContiguous &&
        sourceMap == null &&
        block.rawEnd > block.rawStart &&
        baseOffset + block.rawStart == spanStart) {
      // The literal is the source run from the span start: its one copy,
      // and the final line end it adds at the source end, continue it.
      assert(_recordedHtmlLiteralMap(block, spanStart) == null);
      return null;
    }
    assert(() {
      _htmlLiteralMapBuilds.current?.count++;
      return true;
    }());
    return _recordedHtmlLiteralMap(block, spanStart);
  }

  /// [_htmlLiteralMap] read from [block]'s line records through the map
  /// builder.
  Int32List? _recordedHtmlLiteralMap(_HtmlOpenBlock block, int spanStart) {
    final int lineCount = block.rawContiguous ? 1 : block.recordedLineCount;
    if (lineCount == 0) {
      return null;
    }
    final TextSourceMapBuilder builder = _emptyMapBuilder();
    final int lastEnd = _appendLineRecords(builder, block, lineCount);
    if (lastEnd >= source.length) {
      builder.copy(_srcEnd(lastEnd), 1);
    }
    return builder.buildSegs(relativeTo: spanStart, identityBase: spanStart);
  }

  RawBlock? _buildBlock(_OpenBlock block, {required bool isTopLevel}) {
    final SourceSpan span = createUncheckedSpan(
      startOffset: block.startOffset,
      endOffset: block.endOffset < block.startOffset
          ? block.startOffset
          : block.endOffset,
      startLine: block.startLine,
      endLine: block.endLine < block.startLine
          ? block.startLine
          : block.endLine,
    );

    if (block is _ParagraphOpenBlock) {
      final _OpenTable? table = block.table;
      if (table != null) {
        return RawTable(
          blockId: block.blockId,
          span: span,
          alignments: freezeFreshList(table.alignments),
          headerCells: table.headerCells,
          rows: table.rows,
          cellSources: table.cellSources,
          endsWithBlankLine: block.endsWithBlank,
        );
      }
      final String text = block.finalizedText!;
      if (text.isEmpty) {
        return null;
      }
      // The text after the paragraph's link definitions.
      final Int32List? textSegs = block.textMap(
        this,
        span.startOffset,
        dropPrefix: block.linkDefPrefix,
      );
      final int textStartRel = _mapStartRel;
      // Check abbreviation definition `*[ABBR]: Title`.
      if (block.hasAbbrCandidate &&
          options.abbreviations &&
          isTopLevel &&
          text.contains('*[')) {
        final ({String text, Int32List? keptLines})? extracted =
            _extractAbbreviationDefs(text, span, textStartRel, textSegs);
        if (extracted == null) {
          return null;
        }
        final Int32List? keptLines = extracted.keptLines;
        if (keptLines != null) {
          final Int32List? keptSegs = _keptLinesMap(
            span.startOffset,
            textStartRel,
            textSegs,
            keptLines,
          );
          final int keptStartRel = _mapStartRel;
          return RawParagraph(
            blockId: block.blockId,
            span: span,
            rawText: extracted.text,
            textStartRel: keptStartRel,
            textSegs: keptSegs,
            hasDefListStarter: block.hasDefListStarter,
            endsWithBlankLine: block.endsWithBlank,
          );
        }
      }
      return RawParagraph(
        blockId: block.blockId,
        span: span,
        rawText: text,
        textStartRel: textStartRel,
        textSegs: textSegs,
        hasDefListStarter: block.hasDefListStarter,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _HeadingOpenBlock) {
      _hasHeading = true;
      return RawHeading(
        blockId: block.blockId,
        span: span,
        level: block.level,
        rawText: block.rawText,
        isSetext: block.isSetext,
        explicitId: block.explicitId,
        textStartRel: block.textStartRel,
        textSegs: block.textSegs,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _CodeOpenBlock) {
      final int lineCount = _codeLineCount(block);
      final String literal = _codeLiteral(block, lineCount);
      if (block.isFenced) {
        final String rawInfo = block.info;
        final String unescapedInfo;
        final String? lang;
        if (rawInfo.isEmpty) {
          unescapedInfo = '';
          lang = null;
        } else if (_isPlainSingleWordInfo(rawInfo)) {
          unescapedInfo = rawInfo;
          lang = rawInfo;
        } else {
          unescapedInfo = unescapeMarkdownString(rawInfo.trim());
          lang = _firstWordBeforeSpaceOrTab(unescapedInfo);
        }
        if (_fencedMath &&
            lang != null &&
            lang.length == 4 &&
            _startsWithAsciiIgnoreCase(lang, 0, 'math')) {
          return RawMathBlock(
            blockId: block.blockId,
            span: span,
            latex: literal.trim(),
            isFenced: true,
            endsWithBlankLine: block.endsWithBlank,
          );
        }
        final Int32List? textSegs = _codeLiteralMap(
          block,
          lineCount,
          span.startOffset,
        );
        final int textStartRel = _mapStartRel;
        return RawCodeBlock(
          blockId: block.blockId,
          span: span,
          info: unescapedInfo,
          language: lang,
          literal: literal,
          isFenced: true,
          codeUnitOffset: block.codeUnitOffset,
          fenceChar: block.fenceChar,
          fenceIndent: block.fenceIndent,
          isClosed: block.isClosed,
          textStartRel: textStartRel,
          textSegs: textSegs,
          endsWithBlankLine: block.endsWithBlank,
        );
      } else {
        final Int32List? textSegs = _codeLiteralMap(
          block,
          lineCount,
          span.startOffset,
        );
        final int textStartRel = _mapStartRel;
        return RawCodeBlock(
          blockId: block.blockId,
          span: span,
          info: '',
          language: null,
          literal: literal,
          isFenced: false,
          codeUnitOffset: block.codeUnitOffset,
          textStartRel: textStartRel,
          textSegs: textSegs,
          endsWithBlankLine: block.endsWithBlank,
        );
      }
    }

    if (block is _BlockQuoteOpenBlock) {
      List<RawBlock> children = <RawBlock>[];
      final List<_OpenBlock> quoteChildren = block.children;
      bool hasHtmlChild = false;
      for (int i = 0; i < quoteChildren.length; i++) {
        final RawBlock? built = _buildBlock(
          quoteChildren[i],
          isTopLevel: false,
        );
        if (built != null) {
          if (options.resolveHtml && built is RawHtmlBlock) {
            hasHtmlChild = true;
          }
          children.add(built);
        }
      }
      if (options.resolveHtml &&
          hasHtmlChild &&
          (options.detailsBlocks || _foldsFigures || options.alignedBlocks)) {
        children = _extractHtmlContainerExtensions(children);
      }
      if (options.alerts &&
          (isTopLevel || !_topLevelAlertsOnly) &&
          children.isNotEmpty) {
        final RawBlock first = children[0];
        if (first is RawParagraph &&
            first.rawText.length >= 4 &&
            first.rawText.codeUnitAt(0) == 0x5B &&
            first.rawText.codeUnitAt(1) == 0x21) {
          final RawAlert? alert = _tryExtractAlert(
            blockId: block.blockId,
            span: span,
            children: children,
            endsWithBlank: block.endsWithBlank,
            keepOriginalChildren: _topLevelAlertsOnly,
          );
          if (alert != null) {
            return alert;
          }
        }
      }
      return RawBlockQuote(
        blockId: block.blockId,
        span: span,
        children: children,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _ListOpenBlock) {
      final List<RawListItem> items = <RawListItem>[];
      final List<_ListItemOpenBlock> rawItems = block.items;
      for (int i = 0; i < rawItems.length; i++) {
        final RawBlock? built = _buildBlock(rawItems[i], isTopLevel: false);
        if (built is RawListItem) {
          items.add(built);
        }
      }
      return RawList(
        blockId: block.blockId,
        span: span,
        ordered: block.ordered,
        start: block.start,
        tight: block.tight,
        delimiter: block.delimiter,
        items: items,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _ListItemOpenBlock) {
      List<RawBlock> children = <RawBlock>[];
      final List<_OpenBlock> openChildren = block.children;
      bool hasHtmlChild = false;
      for (int i = 0; i < openChildren.length; i++) {
        final RawBlock? built = _buildBlock(openChildren[i], isTopLevel: false);
        if (built != null) {
          if (options.resolveHtml && built is RawHtmlBlock) {
            hasHtmlChild = true;
          }
          children.add(built);
        }
      }
      if (options.resolveHtml &&
          hasHtmlChild &&
          (options.detailsBlocks || _foldsFigures || options.alignedBlocks)) {
        children = _extractHtmlContainerExtensions(children);
      }
      int taskStateCode = -1;
      if (options.gfmTaskLists && children.isNotEmpty) {
        final RawBlock first = children[0];
        if (first is RawParagraph) {
          final ({bool checked, int restStart})? task = _extractTaskMarker(
            first.rawText,
          );
          if (task != null) {
            taskStateCode = task.checked ? 1 : 0;
            final String text = first.rawText;
            final Int32List? restSegs = _sliceParagraphMap(
              first,
              task.restStart,
              text.length,
            );
            final int restStartRel = _mapStartRel;
            children[0] = RawParagraph(
              blockId: first.blockId,
              span: first.span,
              rawText: text.substring(task.restStart),
              textStartRel: restStartRel,
              textSegs: restSegs,
              endsWithBlankLine: first.endsWithBlankLine,
            );
          }
        }
      }
      return RawListItem(
        blockId: block.blockId,
        span: span,
        taskStateCode: taskStateCode,
        children: children,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _MathOpenBlock ||
        block is _HtmlOpenBlock ||
        block is _ThematicBreakOpenBlock ||
        block is _FootnoteDefOpenBlock) {
      return _buildRareBlock(block, span);
    }

    return null;
  }

  RawBlock? _buildRareBlock(_OpenBlock block, SourceSpan span) {
    if (block is _MathOpenBlock) {
      final String latex =
          block.singleLineLatex ?? block.lines.join('\n').trim();
      return RawMathBlock(
        blockId: block.blockId,
        span: span,
        latex: latex,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _HtmlOpenBlock) {
      final String literal = block.materializeLiteral(source);
      if (options.resolveHtml && _containsHtmlHeadingTag(literal)) {
        _hasHeading = true;
      }
      return RawHtmlBlock(
        blockId: block.blockId,
        span: span,
        literal: literal,
        literalMap: _htmlLiteralMap(block, span.startOffset),
        blockType: block.blockType,
        endsWithBlankLine: block.endsWithBlank,
        listAncestry: block.listAncestry,
      );
    }

    if (block is _ThematicBreakOpenBlock) {
      return RawThematicBreak(
        blockId: block.blockId,
        span: span,
        endsWithBlankLine: block.endsWithBlank,
      );
    }

    if (block is _FootnoteDefOpenBlock) {
      List<RawBlock> children = <RawBlock>[];
      final List<_OpenBlock> openChildren = block.children;
      bool hasHtmlChild = false;
      for (int i = 0; i < openChildren.length; i++) {
        final RawBlock? built = _buildBlock(openChildren[i], isTopLevel: false);
        if (built != null) {
          if (options.resolveHtml && built is RawHtmlBlock) {
            hasHtmlChild = true;
          }
          children.add(built);
        }
      }
      if (options.resolveHtml &&
          hasHtmlChild &&
          (options.detailsBlocks || _foldsFigures || options.alignedBlocks)) {
        children = _extractHtmlContainerExtensions(children);
      }
      final String key =
          options.footnoteLabelMatching ==
              MarkdownFootnoteLabelMatching.normalized
          ? normalizeLinkLabel(block.label)
          : block.label;
      if (key.isNotEmpty) {
        final Map<String, RawFootnoteDef> fnDefs = (_footnoteDefs ??=
            <String, RawFootnoteDef>{});
        if (!fnDefs.containsKey(key)) {
          final RawFootnoteDef def = RawFootnoteDef(
            blockId: block.blockId,
            span: span,
            label: key,
            children: children,
            endsWithBlankLine: block.endsWithBlank,
          );
          if (block.mayHoistLists) {
            _rawMayHoistLists[def] = true;
            _anyDefinitionMayHoistLists = true;
          }
          fnDefs[key] = def;
        }
      }
      return null;
    }

    return null;
  }

  /// Whether a link definition of [norm] is taken under [seed], with [defs]
  /// the labels this parse took: the label is new to the document, and the
  /// document holds fewer than [_maxLinkDefinitions] labels. Every label in
  /// [defs] is new, as a label [seed] holds is never taken.
  static bool _takesSeededLinkLabel(
    DefinitionKeySeed seed,
    Map<String, MarkdownLinkDefinition>? defs,
    String norm,
  ) =>
      seed.linkLabelCount + (defs?.length ?? 0) < _maxLinkDefinitions &&
      (defs == null || !defs.containsKey(norm)) &&
      !seed.holdsLinkLabel(norm);

  /// The distinct abbreviation keys the document holds so far: the ones
  /// [keySeed] holds and the new ones this parse took.
  @pragma('vm:prefer-inline')
  int get _abbreviationKeyCount {
    final int own = _abbreviations?.length ?? 0;
    final DefinitionKeySeed? seed = keySeed;
    return seed == null
        ? own
        : seed.abbreviationKeyCount + own - _seededAbbreviationKeys;
  }

  /// Records the abbreviation definitions among the lines of [text] and
  /// returns the text of the other lines, or null when every line is one.
  /// [text] is the text of the paragraph spanning [span] whose recorded map
  /// is [textStartRel] and [textSegs] ([recordedTextSourceMap]); while
  /// [_logsAbbreviations], each definition is logged with where its line
  /// starts, read through that map, or the paragraph's start when it
  /// records none ([_abbreviationLog]).
  ///
  /// When a line was removed, `keptLines` holds the `(start, end)` positions
  /// in [text] of each kept line, line end excluded; it is null when [text]
  /// is kept whole.
  ({String text, Int32List? keptLines})? _extractAbbreviationDefs(
    String text,
    SourceSpan span,
    int textStartRel,
    Int32List? textSegs,
  ) {
    final List<String> lines = text.split('\n');
    final List<String> remaining = <String>[];
    List<int>? keptRanges;
    bool strippedAny = false;
    int lineStart = 0;
    for (int origIdx = 0; origIdx < lines.length; origIdx++) {
      final String line = lines[origIdx];
      final int start = lineStart;
      lineStart += line.length + 1;
      if (_abbreviationKeyCount < _maxAbbreviations && line.contains('*[')) {
        final RegExpMatch? m = _abbrDefPattern.firstMatch(line.trim());
        if (m != null) {
          final String abbr = m.group(1)!.trim();
          final String title = m.group(2)!.trim();
          if (abbr.isNotEmpty) {
            final Map<String, String> abbreviations = _abbreviations ??=
                <String, String>{};
            if (!abbreviations.containsKey(abbr) &&
                (keySeed?.holdsAbbreviationKey(abbr) ?? false)) {
              _seededAbbreviationKeys++;
            }
            abbreviations[abbr] = title;
            if (_logsAbbreviations) {
              (_abbreviationLog ??= <(String, String, int)>[]).add((
                abbr,
                title,
                recordedTextSourceMap(
                      span,
                      textStartRel,
                      textSegs,
                    )?.sourceStartOf(start) ??
                    span.startOffset,
              ));
            }
            if (!strippedAny) {
              strippedAny = true;
              keptRanges = <int>[];
              int keptStart = 0;
              for (final String kept in remaining) {
                keptRanges
                  ..add(keptStart)
                  ..add(keptStart + kept.length);
                keptStart += kept.length + 1;
              }
            }
            continue;
          }
        }
      }
      remaining.add(line);
      keptRanges
        ?..add(start)
        ..add(start + line.length);
    }
    if (remaining.isEmpty) {
      return null;
    }
    if (!strippedAny) {
      return (text: text, keptLines: null);
    }
    return (
      text: remaining.length == 1 ? remaining.first : remaining.join('\n'),
      keptLines: Int32List.fromList(keptRanges!),
    );
  }

  /// Marks every block of [transformed] that is not one of [built] as
  /// [rawBlockMayHoistLists]: a block the top-level folds made may hold a
  /// marked block's lists.
  void _markTransformedMayHoist(
    List<RawBlock> built,
    List<RawBlock> transformed,
  ) {
    final Set<RawBlock> kept = Set<RawBlock>.identity()..addAll(built);
    for (int i = 0; i < transformed.length; i++) {
      final RawBlock block = transformed[i];
      if (!kept.contains(block)) {
        _rawMayHoistLists[block] = true;
      }
    }
  }

  List<RawBlock> _postProcessBlocks(List<RawBlock> blocks) {
    List<RawBlock> current = blocks;
    if (options.definitionLists && _hasPotentialDefList) {
      current = _extractDefinitionLists(current);
    }
    if (_refusedOffset >= 0) {
      current = _cutAtOmittedRest(current);
    }
    if (_hasTopLevelHtmlBlock &&
        (options.detailsBlocks || _foldsFigures || options.alignedBlocks)) {
      current = _extractHtmlContainerExtensions(current);
    }
    return current;
  }

  /// Removes the top-level [blocks] that start at or after the omitted rest
  /// ([_refusedOffset]), the link reference, footnote and abbreviation
  /// definitions that start there, the blocks the line loop charged for
  /// the top-level blocks there, and the boundary records there, so the
  /// result, its block count and its records are the parse of the source
  /// before the rest. After the line loop stops, no block starts there;
  /// after a top-level slot cut, the slots past it were never built; after
  /// a refusal of the definition-list pass, the blocks the line loop built
  /// past the refused line go here, before a container extension could
  /// wrap them into a container that starts before the rest.
  ///
  /// The definition-list pass returns the charge of each block it takes
  /// that keeps a definition and keeps the charge of each other one, which
  /// the cut returns with the others at or after the rest.
  List<RawBlock> _cutAtOmittedRest(List<RawBlock> blocks) {
    final int rest = _refusedOffset;
    int kept = blocks.length;
    while (kept > 0 && blocks[kept - 1].span.startOffset >= rest) {
      kept--;
    }
    _blockCount -= _blockCountAfterLoop - _blockCountBefore(rest);
    if (recordBoundaries) {
      final Int32List? buf = _boundaryBuffer;
      int count = _boundaryCount;
      while (count > 0 &&
          (buf == null
                  ? _firstBoundaryOffset
                  : buf[(count - 1) * boundaryRecordStride]) >=
              rest) {
        count--;
      }
      _boundaryCount = count;
    }
    _linkDefinitions?.removeWhere(
      (String _, MarkdownLinkDefinition d) => d.span.startOffset >= rest,
    );
    _footnoteDefs?.removeWhere(
      (String _, RawFootnoteDef d) => d.span.startOffset >= rest,
    );
    final List<(String, String, int)>? log = _abbreviationLog;
    if (log != null && log.any(((String, String, int) e) => e.$3 >= rest)) {
      // A later definition replaces an earlier one, so the definitions
      // before the rest are taken again in order.
      Map<String, String>? abbreviations;
      int seeded = 0;
      final DefinitionKeySeed? seed = keySeed;
      for (final (String abbr, String title, int start) in log) {
        if (start < rest) {
          final Map<String, String> taken = abbreviations ??=
              <String, String>{};
          if (seed != null &&
              !taken.containsKey(abbr) &&
              seed.holdsAbbreviationKey(abbr)) {
            seeded++;
          }
          taken[abbr] = title;
        }
      }
      _abbreviations = abbreviations;
      _seededAbbreviationKeys = seeded;
      log.removeWhere(((String, String, int) e) => e.$3 >= rest);
    }
    return kept == blocks.length ? blocks : blocks.sublist(0, kept);
  }

  /// Turns each top-level paragraph whose lines after its first hold a
  /// definition (a `:` line) into a definition list, taking the indented
  /// code blocks after it (which continue its last definition's body) and
  /// the paragraphs after it that start with `:` (which add definitions).
  ///
  /// Under `budgets.maxBlocks` the list keeps a prefix of its source. The
  /// line loop charged one block for each block the pass takes; each
  /// returns that charge before its own blocks are charged. A definition
  /// after a group's first charges one block when its `:` line is read,
  /// and a body's blocks after its first are charged when it is parsed,
  /// which is after every `:` line of the group is read: the group's
  /// definitions are charged before any of its bodies, so a body that
  /// needs more than one block can find the budget spent by the
  /// definitions after it, and the list then ends at that body. A definition
  /// the budget refuses, or a body line its parse refuses, records the
  /// start of its line as the omitted rest ([_refuseAt]) and ends the list
  /// there: the definitions after it are dropped with their charges, no
  /// further block is taken, and the group ends where the parse of the
  /// source before that line ends it. The blocks after it stay in the
  /// result for [_cutAtOmittedRest], and a block it took whose definitions
  /// all start at or after that line keeps the line loop's charge.
  List<RawBlock> _extractDefinitionLists(List<RawBlock> blocks) {
    // Definition lists form at the top level of a parse, whose positions
    // are source offsets from baseOffset.
    assert(sourceMap == null);
    assert(
      _loopLineOffset < 0,
      'the definition-list pass runs after the line loop, so a refusal '
      'records no loop line',
    );
    final List<RawBlock> out = <RawBlock>[];
    int i = 0;
    while (i < blocks.length) {
      final RawBlock b = blocks[i];
      if (b is RawParagraph &&
          b.hasDefListStarter &&
          _paragraphStartsDefList(b.rawText)) {
        final List<String> lines = b.rawText.split('\n');
        int firstColonIdx = -1;
        for (int k = 1; k < lines.length; k++) {
          if (_isDefListStarterLine(lines[k])) {
            firstColonIdx = k;
            break;
          }
        }
        if (firstColonIdx >= 1) {
          final int blocksBeforeDefList = _blockCount;
          final List<RawDefGroup> groups = <RawDefGroup>[];
          final String termLines = lines.sublist(0, firstColonIdx).join('\n');
          final String term = termLines.trim();
          final int termStart = termLines.length - termLines.trimLeft().length;
          // Each definition's body as five ints: the local source position
          // after its marker, the local end of its source, the line it
          // starts on, and where the group ends when the list ends at the
          // start of the definition's line, as a document offset and line,
          // or -1 and 0 when it ends at that line's start.
          final List<int> bodies = <int>[];
          // A local source position and its line, moved forward to each
          // body start, so the group's lines are counted once.
          int linePos = b.span.startOffset - baseOffset;
          int lineAtPos = b.span.startLine;
          // Where the group ends: the end of the last block it takes, or,
          // once a refusal ends the list, where the parse of the source
          // before the refused line ends it.
          int endOffset = b.span.endOffset;
          int endLine = b.span.endLine;
          // The document offset of the start of the line a refusal ended
          // the list at, or -1.
          int refusedAt = -1;

          // Ends the list at the start of the line [lineStart] (a local
          // source position) on [line]: records it as the omitted rest,
          // and ends the group at [keptEnd] and [keptEndLine], or at the
          // line's start when [keptEnd] is negative.
          void refuseLine(
            int lineStart,
            int line,
            int keptEnd,
            int keptEndLine,
          ) {
            refusedAt = baseOffset + lineStart;
            _refuseAt(refusedAt, line);
            if (keptEnd < 0) {
              endOffset = refusedAt;
              endLine = line - 1;
            } else {
              endOffset = keptEnd;
              endLine = keptEndLine;
            }
          }

          // Reads the lines of [p] from line [from] on: each `:` line opens
          // a definition after its marker and ends the one open in [p] at
          // the end of the line before it, and [p]'s end ends the last. A
          // definition the budget refuses ends the list at its line.
          void readDefinitionLines(
            RawParagraph p,
            List<String> pLines,
            int from,
          ) {
            final TextSourceMap map = recordedTextSourceMap(
              p.span,
              p.textStartRel,
              p.textSegs,
            )!;
            int pos = 0;
            for (int k = 0; k < from; k++) {
              pos += pLines[k].length + 1;
            }
            bool open = false;
            for (int k = from; k < pLines.length; k++) {
              final String line = pLines[k];
              if (line.startsWith(':')) {
                if (open) {
                  bodies[bodies.length - 4] =
                      map.sourceEndOf(pos - 1) - baseOffset;
                  open = false;
                }
                // A `:` line that starts [p]'s text ends a list cut at it
                // where the blocks before [p] end: the parse of the source
                // before it holds only [p]'s definitions, if any, which
                // define and leave no block. Any other ends it at its
                // line's start, inside [p].
                final int cutEnd = k == 0 ? endOffset : -1;
                final int cutEndLine = k == 0 ? endLine : 0;
                if (bodies.isNotEmpty && !_canOpenBlock()) {
                  final int lineStart = _lineStartOf(
                    map.sourceStartOf(pos) - baseOffset,
                  );
                  refuseLine(
                    lineStart,
                    p.span.startLine +
                        countNewlinesSlice(
                          source,
                          p.span.startOffset - baseOffset,
                          lineStart,
                        ),
                    cutEnd,
                    cutEndLine,
                  );
                  return;
                }
                if (bodies.isNotEmpty) {
                  _blockCount++;
                }
                final int start =
                    map.sourceEndOf(pos + _colonPrefixLength(line)) -
                    baseOffset;
                lineAtPos += countNewlinesSlice(source, linePos, start);
                linePos = start;
                bodies
                  ..add(start)
                  ..add(start)
                  ..add(lineAtPos)
                  ..add(cutEnd)
                  ..add(cutEndLine);
                open = true;
              }
              pos += line.length + 1;
            }
            if (open) {
              bodies[bodies.length - 4] =
                  map.sourceEndOf(p.rawText.length) - baseOffset;
            }
          }

          readDefinitionLines(b, lines, firstColonIdx);

          // Indented blocks after the paragraph continue the last
          // definition's body; a following `:` paragraph adds definitions.
          // Each returns the block the line loop charged for it.
          int j = i + 1;
          while (refusedAt < 0 && j < blocks.length) {
            final RawBlock next = blocks[j];
            if (next is RawCodeBlock && !next.isFenced) {
              _blockCount--;
              bodies[bodies.length - 4] = next.span.endOffset - baseOffset;
              endOffset = next.span.endOffset;
              endLine = next.span.endLine;
              j++;
              continue;
            }
            if (next is RawParagraph && next.rawText.startsWith(':')) {
              _blockCount--;
              j++;
              readDefinitionLines(next, next.rawText.split('\n'), 0);
              if (refusedAt < 0) {
                endOffset = next.span.endOffset;
                endLine = next.span.endLine;
              }
              continue;
            }
            break;
          }

          final int defCount = bodies.length ~/ 5;
          final List<List<RawBlock>> frozenDefs = <List<RawBlock>>[];
          for (int d = 0; d < defCount; d++) {
            final int at = d * 5;
            final int countBefore = _blockCount;
            List<RawBlock> body = _parseDefinitionBody(
              bodies[at],
              bodies[at + 1],
              bodies[at + 2],
            );
            final int bodyRefused = _bodyRefusedOffset;
            if (bodyRefused < 0) {
              frozenDefs.add(freezeFreshList(body));
              continue;
            }
            // The body's parse refused a line, or stopped before one: the
            // list ends at the start of that line. A refusal at the body's
            // first line, where nothing of it was kept, drops this
            // definition too.
            final bool firstLine = bodyRefused == baseOffset + bodies[at];
            final int lineStart = _lineStartOf(bodyRefused - baseOffset);
            if (firstLine) {
              refuseLine(
                lineStart,
                _bodyRefusedLine,
                bodies[at + 3],
                bodies[at + 4],
              );
            } else {
              // The last block the group takes that starts before the
              // refused line holds the body's last kept line.
              final int lineOffset = baseOffset + lineStart;
              RawBlock holder = b;
              for (int k = j - 1; k > i; k--) {
                if (blocks[k].span.startOffset < lineOffset) {
                  holder = blocks[k];
                  break;
                }
              }
              // The body the parse of the source before the refused line
              // reads ends there: in a paragraph, at the end of its text
              // before that line, which leaves out any definition line it
              // removed; in a code block, at the line. It is parsed again
              // to there, with the same ids and the same charges.
              final int refusedLine = _bodyRefusedLine;
              _blockCount = countBefore;
              _subIdCounter--;
              body = _parseDefinitionBody(
                bodies[at],
                holder is RawParagraph
                    ? _textEndBefore(holder, lineOffset) - baseOffset
                    : lineStart,
                bodies[at + 2],
              );
              assert(_bodyRefusedOffset < 0);
              frozenDefs.add(freezeFreshList(body));
              // The group ends at the end of that block, or, when the block
              // reaches past the line, at the line's start, where the parse
              // of the source before it ends the block.
              if (holder.span.endOffset <= lineOffset) {
                refuseLine(
                  lineStart,
                  refusedLine,
                  holder.span.endOffset,
                  holder.span.endLine,
                );
              } else {
                refuseLine(lineStart, refusedLine, -1, 0);
              }
            }
            // The definitions after the kept ones return their charges:
            // every definition after a group's first charged one block.
            final int kept = frozenDefs.length;
            _blockCount -= defCount - (kept > 0 ? kept : 1);
            break;
          }

          if (refusedAt >= 0) {
            _returnIdsPast(refusedAt, out);
            // A block taken whose definitions all start at or after the
            // refused line keeps the charge the line loop gave it: one at
            // or after the line goes in the cut, which returns it with the
            // top-level blocks there, and a paragraph that starts before
            // it holds only link reference or abbreviation definitions
            // before it, a paragraph of its own in the parse of the source
            // before the line.
            for (int k = i + 1; k < j; k++) {
              final RawBlock taken = blocks[k];
              final int from = taken is RawParagraph
                  ? recordedTextSourceMap(
                      taken.span,
                      taken.textStartRel,
                      taken.textSegs,
                    )!.sourceStartOf(0)
                  : taken.span.startOffset;
              if (from >= refusedAt) {
                _blockCount++;
              }
            }
          }
          if (frozenDefs.isEmpty) {
            // No definition is kept: the term's lines stay a paragraph, as
            // the parse of the source before the refused line reads them.
            final String text = trimTrailingSpacesAndTabs(termLines);
            final Int32List? textSegs = _sliceParagraphMap(b, 0, text.length);
            out.add(
              RawParagraph(
                blockId: b.blockId,
                span: SourceSpan(
                  startOffset: b.span.startOffset,
                  endOffset: endOffset,
                  startLine: b.span.startLine,
                  endLine: endLine,
                ),
                rawText: text,
                textStartRel: _mapStartRel,
                textSegs: textSegs,
              ),
            );
          } else {
            final Int32List? termSegs = _sliceParagraphMap(
              b,
              termStart,
              termStart + term.length,
            );
            final int termStartRel = _mapStartRel;
            groups.add(
              RawDefGroup(
                termRaw: term,
                termStartRel: termStartRel,
                termSegs: termSegs,
                definitions: freezeFreshList(frozenDefs),
                span: SourceSpan(
                  startOffset: b.span.startOffset,
                  endOffset: endOffset,
                  startLine: b.span.startLine,
                  endLine: endLine,
                ),
              ),
            );

            // Merge consecutive RawDefinitionList groups if adjacent.
            if (out.isNotEmpty && out.last is RawDefinitionList) {
              final RawDefinitionList prevList = out.last as RawDefinitionList;
              out[out.length - 1] = RawDefinitionList(
                blockId: prevList.blockId,
                span: SourceSpan(
                  startOffset: prevList.span.startOffset,
                  endOffset: endOffset,
                  startLine: prevList.span.startLine,
                  endLine: endLine,
                ),
                groups: freezeFreshList(<RawDefGroup>[
                  ...prevList.groups,
                  ...groups,
                ]),
              );
            } else {
              out.add(
                RawDefinitionList(
                  blockId: _nextId(),
                  span: SourceSpan(
                    startOffset: b.span.startOffset,
                    endOffset: endOffset,
                    startLine: b.span.startLine,
                    endLine: endLine,
                  ),
                  groups: freezeFreshList(groups),
                ),
              );
            }
            if (reportBlockUse) {
              _noteDefListUse(out.last.span.startOffset);
            }
          }
          // The blocks the pass opened or returned net of what the line
          // loop charged; a returned block makes it negative.
          final int defListBlocks = _blockCount - blocksBeforeDefList;
          if (defListBlocks != 0) {
            _creditDefListBlocksBefore(endOffset);
            _defListBlocksAdded += defListBlocks;
          }
          if (refusedAt >= 0) {
            // Everything after the refused line goes in the cut.
            out.addAll(blocks.getRange(j, blocks.length));
            break;
          }
          i = j;
          continue;
        }
      }
      out.add(b);
      i++;
    }
    if (_defListBlocksAdded != 0) {
      _creditDefListBlocksBefore(source.length + 1);
    }
    return out;
  }

  /// The document offset where the text of [paragraph] ends before the
  /// document offset [limit]: the end of its last text line that starts
  /// before [limit], through the paragraph's map.
  int _textEndBefore(RawParagraph paragraph, int limit) {
    final TextSourceMap map = recordedTextSourceMap(
      paragraph.span,
      paragraph.textStartRel,
      paragraph.textSegs,
    )!;
    final String text = paragraph.rawText;
    int end = map.sourceStartOf(0);
    int pos = 0;
    while (pos < text.length && map.sourceStartOf(pos) < limit) {
      int lineEnd = text.indexOf('\n', pos);
      if (lineEnd < 0) {
        lineEnd = text.length;
      }
      end = map.sourceEndOf(lineEnd);
      pos = lineEnd + 1;
    }
    return end;
  }

  /// The local position where the line of [source] that holds the local
  /// position [at] starts: one past the last line end before [at].
  int _lineStartOf(int at) =>
      at == 0 ? 0 : source.lastIndexOf('\n', at - 1) + 1;

  /// Returns the ids the line loop gave the blocks it opened at or after
  /// the document offset [rest], where a refusal of the definition-list
  /// pass ends the document: the definition lists the pass built in [out]
  /// take their ids again from the count before [rest], so every block
  /// before the rest has the id the parse of the source before it gives.
  ///
  /// Building the top-level blocks takes ids of its own after the line
  /// loop's for the containers it extracts inside a quote, a list item or
  /// a footnote definition. When it took any, the count stays, so every id
  /// stays unique, and the lists keep the ids they took.
  void _returnIdsPast(int rest, List<RawBlock> out) {
    int built = 0;
    for (int k = 0; k < out.length; k++) {
      if (out[k] is RawDefinitionList) {
        built++;
      }
    }
    if (_idCounter - built != _idCountAfterLoop) {
      return;
    }
    final int before = _idCountBefore(rest);
    if (before == _idCountAfterLoop) {
      return;
    }
    _idCounter = before;
    for (int k = 0; k < out.length; k++) {
      final RawBlock block = out[k];
      if (block is RawDefinitionList) {
        out[k] = RawDefinitionList(
          blockId: _nextId(),
          span: block.span,
          groups: block.groups,
          endsWithBlankLine: block.endsWithBlankLine,
        );
      }
    }
  }

  /// Where the last [_parseDefinitionBody] parse left out the rest of its
  /// body: the document offset the body's map gives the first character of
  /// the first line it left out, or -1 when it kept the whole body.
  int _bodyRefusedOffset = -1;

  /// The document line of [_bodyRefusedOffset].
  int _bodyRefusedLine = 0;

  /// The blocks of the definition body whose source is the local positions
  /// [start] to [end] of [source], starting on line [line], parsed once
  /// through the map [_definitionBody] records, so each block spans its own
  /// source and lines. The definition's first block is already counted
  /// against the block budget, and the parse has exactly the blocks the
  /// budget leaves after it; when it leaves out the rest of the body it
  /// says where in [_bodyRefusedOffset]. A body that parses to no block
  /// (an empty one, or one of link reference definitions only) holds one
  /// empty paragraph spanning the empty range at its start.
  ///
  /// A body of one line that opens a paragraph ([_opensParagraph]) parses
  /// to that paragraph alone, its text the line and its map the line's own
  /// source run, so it is built here as the parse would build it.
  List<RawBlock> _parseDefinitionBody(int start, int end, int line) {
    _bodyRefusedOffset = -1;
    while (end > start) {
      final int cu = source.codeUnitAt(end - 1);
      if (!isSpaceOrTab(cu) && cu != 0x0A) {
        break;
      }
      end--;
    }
    final int bodyIndex = ++_subIdCounter;
    if (end > start &&
        _opensParagraph(source.codeUnitAt(start)) &&
        !_containsLineFeed(start, end)) {
      bool parseInFull = false;
      assert(() {
        final DebugStepCount? counter = _fullDefinitionBodyParses.current;
        if (counter != null) {
          counter.count++;
          parseInFull = true;
        }
        return true;
      }());
      if (!parseInFull) {
        final int at = baseOffset + start;
        return <RawBlock>[
          RawParagraph(
            blockId: _definitionBodyFirstId(idPrefix, bodyIndex),
            span: createUncheckedSpan(
              startOffset: at,
              endOffset: baseOffset + end,
              startLine: line,
              endLine: line,
            ),
            rawText: source.substring(start, end),
            textStartRel: 0,
          ),
        ];
      }
    }
    // The definition's first block is counted, so the body counts the
    // blocks before it as opened before the body, leaving that block room
    // under the budget. Each block the pass takes returned its charge
    // before this one, so the count is within the budget.
    assert(_blockCount <= budgets.maxBlocks);
    final int blocksBefore = _blockCount - 1;
    final (String text, TextSourceMap map) = _definitionBody(start, end);
    final Phase1Result sub = parseBlocks(
      text,
      _definitionBodyOptions,
      baseOffset: baseOffset + start,
      baseLine: line,
      idPrefix: _definitionBodyIdPrefix(idPrefix, bodyIndex),
      budgetsOverride: budgets,
      recordBoundaries: false,
      sourceMap: map,
      blocksBefore: blocksBefore,
    );
    if (sub.hasHeading) {
      _hasHeading = true;
    }
    if (sub.budgetExceeded) {
      _budgetExceeded = true;
    }
    _bodyRefusedOffset = sub.omittedFromOffset;
    _bodyRefusedLine = sub.omittedFromLine;
    if (sub.blocks.isEmpty) {
      final int at = baseOffset + start;
      return <RawBlock>[
        RawParagraph(
          blockId: _definitionBodyFirstId(idPrefix, bodyIndex),
          span: SourceSpan(
            startOffset: at,
            endOffset: at,
            startLine: line,
            endLine: line,
          ),
          rawText: '',
          textStartRel: 0,
        ),
      ];
    }
    final int opened = sub.totalBlockCount - blocksBefore;
    if (opened > 1) {
      _blockCount += opened - 1;
    }
    return sub.blocks;
  }

  /// Whether the local positions [start] to [end] of [source] hold a line
  /// end.
  bool _containsLineFeed(int start, int end) {
    final int nl = source.indexOf('\n', start);
    return nl >= 0 && nl < end;
  }

  /// The text of the definition body whose source is the local positions
  /// [start] to [end] of [source], which ends on neither a space, a tab nor
  /// a line end, with the map from its positions to the source: the first
  /// line as it stands after the definition's marker, and each later line
  /// without its first four columns of indentation, as the line cursor
  /// counts them, each line end mapping to itself.
  (String, TextSourceMap) _definitionBody(int start, int end) {
    final StringBuffer text = StringBuffer();
    final TextSourceMapBuilder builder = TextSourceMapBuilder();
    final _LineCursor cursor = _LineCursor(source);
    int lineStart = start;
    while (true) {
      final int nl = source.indexOf('\n', lineStart);
      final int lineEnd = nl < 0 || nl >= end ? end : nl;
      int contentStart = lineStart;
      if (lineStart != start) {
        cursor.reset(
          lineIndex: 0,
          lineStart: lineStart,
          lineEnd: lineEnd,
          spanStartOffset: 0,
          spanEndOffset: 0,
          lineNumber: 0,
        );
        cursor.advanceColumns(4);
        // Definition lists form at the top level, where a line starts at
        // column 0, so its first four columns end on a tab stop and no tab
        // is left partly consumed.
        assert(cursor.pendingTabSpaces == 0);
        contentStart = cursor.index;
      }
      text.write(source.substring(contentStart, lineEnd));
      builder.copy(baseOffset + contentStart, lineEnd - contentStart);
      if (lineEnd >= end) {
        break;
      }
      text.write('\n');
      builder.copy(baseOffset + lineEnd, 1);
      lineStart = lineEnd + 1;
    }
    return (text.toString(), builder.build(relativeTo: baseOffset + start));
  }

  List<RawBlock> _extractHtmlContainerExtensions(
    List<RawBlock> blocks, {
    int depth = 0,
  }) {
    final List<RawBlock> out = <RawBlock>[];
    final bool resolveHtml = options.resolveHtml;
    int i = 0;
    RawBlock? pendingBlock;
    while (pendingBlock != null || i < blocks.length) {
      final bool fromPending = pendingBlock != null;
      final RawBlock b = pendingBlock ?? blocks[i];
      pendingBlock = null;
      final int nextListIdx = fromPending ? i : i + 1;

      if (options.detailsBlocks && b is RawHtmlBlock) {
        final ({bool open, ({int start, int end}) summary, bool hasSummary})?
        openDetails = _parseDetailsOpen(b.literal, resolveHtml: resolveHtml);
        if (openDetails != null) {
          final bool open = openDetails.open;
          TagBodySlice summary = _tagBodyOf(b, openDetails.summary);
          bool hasSummary = openDetails.hasSummary;
          final List<RawBlock> inner = <RawBlock>[];
          int j = nextListIdx;
          bool closed = false;
          SourceSpan? closeSpan;
          RawHtmlBlock? trailingBlock;
          if (resolveHtml) {
            int nestDepth = 1;
            while (j < blocks.length) {
              final RawBlock nb = blocks[j];
              if (nb is RawHtmlBlock) {
                if (nestDepth == 1 && !hasSummary && inner.isEmpty) {
                  final ({int start, int end})? sumBody = _summaryBodyRange(
                    nb.literal,
                    0,
                    nb.literal.length,
                  );
                  if (sumBody != null) {
                    summary = _tagBodyOf(nb, sumBody);
                    hasSummary = true;
                    j++;
                    continue;
                  }
                }
                if (nestDepth == 1 && _isClosingTag(nb.literal, '</details>')) {
                  closed = true;
                  closeSpan = nb.span;
                  break;
                }
                final ({int depth, int closeStart, int closeEnd}) scan =
                    _scanHtmlTagClose(
                      nb.literal,
                      0,
                      nb.literal.length,
                      'details',
                      nestDepth,
                    );
                if (scan.depth <= 0) {
                  final _ContainerEndSplit split = _splitAtContainerEndTag(
                    nb,
                    scan.closeStart,
                    scan.closeEnd,
                  );
                  if (split.before != null) {
                    inner.add(split.before!);
                  }
                  closed = true;
                  closeSpan = split.closeSpan;
                  trailingBlock = split.after;
                  break;
                }
                nestDepth = scan.depth;
              }
              inner.add(nb);
              j++;
            }
          } else {
            while (j < blocks.length) {
              final RawBlock nb = blocks[j];
              if (nb is RawHtmlBlock &&
                  _isClosingTag(nb.literal, '</details>')) {
                closed = true;
                closeSpan = nb.span;
                break;
              }
              if (summary.text.isEmpty && nb is RawHtmlBlock) {
                final ({int start, int end})? sumBody = _tagBodyRange(
                  nb.literal,
                  0,
                  nb.literal.length,
                  '<summary>',
                  '</summary>',
                );
                if (sumBody != null) {
                  summary = _tagBodyOf(nb, sumBody);
                  j++;
                  continue;
                }
              }
              inner.add(nb);
              j++;
            }
          }
          if (closed && closeSpan != null) {
            final List<RawBlock> resolvedInner =
                resolveHtml && depth < options.maxNestingDepth
                ? _extractHtmlContainerExtensions(inner, depth: depth + 1)
                : inner;
            out.add(
              RawDetailsBlock(
                blockId: _nextId(),
                span: SourceSpan(
                  startOffset: b.span.startOffset,
                  endOffset: closeSpan.endOffset,
                  startLine: b.span.startLine,
                  endLine: closeSpan.endLine,
                ),
                summaryRaw: summary.text,
                initiallyOpen: open,
                children: freezeFreshList(
                  _topLevelAlertsOnly
                      ? _demoteInnerAlerts(resolvedInner)
                      : resolvedInner,
                ),
                hasSummaryElement: !resolveHtml || hasSummary,
                summaryBody: summary,
              ),
            );
            pendingBlock = trailingBlock;
            i = j + 1;
            continue;
          }
        }
      }

      if (_foldsFigures && b is RawHtmlBlock) {
        final _FigureParseAttempt? figureAttempt = _tryParseFigureContainer(
          b,
          blocks,
          nextListIdx: nextListIdx,
        );
        if (figureAttempt != null) {
          out.add(figureAttempt.node);
          pendingBlock = figureAttempt.trailing;
          i = figureAttempt.nextBlockIndex;
          continue;
        }
      }

      if (options.alignedBlocks && b is RawHtmlBlock) {
        if (resolveHtml) {
          final ({TableAlignment alignment, String? anchorId})? divOpen =
              _parseDivAlignOpenSlice(
                b.literal,
                0,
                b.literal.length,
                htmlTokenProfileOf(options),
                lowercaseIds: lowercasesAuthorIds(options),
                controlFree: githubControlSite < 0,
              );
          if (divOpen != null) {
            final List<RawBlock> inner = <RawBlock>[];
            int j = nextListIdx;
            int nestDepth = 1;
            SourceSpan? closeSpan;
            RawHtmlBlock? trailingBlock;
            while (j < blocks.length) {
              final RawBlock nb = blocks[j];
              if (nb is RawHtmlBlock) {
                if (nestDepth == 1 && _isClosingTag(nb.literal, '</div>')) {
                  closeSpan = nb.span;
                  break;
                }
                final ({int depth, int closeStart, int closeEnd}) scan =
                    _scanHtmlTagClose(
                      nb.literal,
                      0,
                      nb.literal.length,
                      'div',
                      nestDepth,
                    );
                if (scan.depth <= 0) {
                  final _ContainerEndSplit split = _splitAtContainerEndTag(
                    nb,
                    scan.closeStart,
                    scan.closeEnd,
                  );
                  if (split.before != null) {
                    inner.add(split.before!);
                  }
                  closeSpan = split.closeSpan;
                  trailingBlock = split.after;
                  break;
                }
                nestDepth = scan.depth;
              }
              inner.add(nb);
              j++;
            }
            if (closeSpan != null) {
              final List<RawBlock> resolvedInner =
                  depth < options.maxNestingDepth
                  ? _extractHtmlContainerExtensions(inner, depth: depth + 1)
                  : inner;
              out.add(
                RawAlignedBlock(
                  blockId: _nextId(),
                  span: SourceSpan(
                    startOffset: b.span.startOffset,
                    endOffset: closeSpan.endOffset,
                    startLine: b.span.startLine,
                    endLine: closeSpan.endLine,
                  ),
                  alignment: divOpen.alignment,
                  hasExplicitAlign: true,
                  anchorId: divOpen.anchorId,
                  children: freezeFreshList(
                    _topLevelAlertsOnly
                        ? _demoteInnerAlerts(resolvedInner)
                        : resolvedInner,
                  ),
                ),
              );
              pendingBlock = trailingBlock;
              i = j + 1;
              continue;
            }
          }
          if (keepsHtmlElement(options, 'center')) {
            final ({
              TableAlignment alignment,
              String? anchorId,
              bool hasExplicitAlign,
            })?
            centerOpen = _parseCenterOpenSlice(
              b.literal,
              0,
              b.literal.length,
              htmlTokenProfileOf(options),
              lowercaseIds: lowercasesAuthorIds(options),
              controlFree: githubControlSite < 0,
            );
            if (centerOpen != null) {
              final List<RawBlock> inner = <RawBlock>[];
              int j = nextListIdx;
              int nestDepth = 1;
              bool closed = false;
              SourceSpan? closeSpan;
              RawHtmlBlock? trailingBlock;
              while (j < blocks.length) {
                final RawBlock nb = blocks[j];
                if (nb is RawHtmlBlock) {
                  if (nestDepth == 1 &&
                      _isClosingTag(nb.literal, '</center>')) {
                    closed = true;
                    closeSpan = nb.span;
                    break;
                  }
                  final ({int depth, int closeStart, int closeEnd}) scan =
                      _scanHtmlTagClose(
                        nb.literal,
                        0,
                        nb.literal.length,
                        'center',
                        nestDepth,
                      );
                  if (scan.depth <= 0) {
                    final _ContainerEndSplit split = _splitAtContainerEndTag(
                      nb,
                      scan.closeStart,
                      scan.closeEnd,
                    );
                    if (split.before != null) {
                      inner.add(split.before!);
                    }
                    closed = true;
                    closeSpan = split.closeSpan;
                    trailingBlock = split.after;
                    break;
                  }
                  nestDepth = scan.depth;
                }
                inner.add(nb);
                j++;
              }
              if (closed && closeSpan != null) {
                final List<RawBlock> resolvedInner =
                    depth < options.maxNestingDepth
                    ? _extractHtmlContainerExtensions(inner, depth: depth + 1)
                    : inner;
                out.add(
                  RawAlignedBlock(
                    blockId: _nextId(),
                    span: SourceSpan(
                      startOffset: b.span.startOffset,
                      endOffset: closeSpan.endOffset,
                      startLine: b.span.startLine,
                      endLine: closeSpan.endLine,
                    ),
                    alignment: centerOpen.alignment,
                    anchorId: centerOpen.anchorId,
                    isCenterTag: true,
                    hasExplicitAlign: centerOpen.hasExplicitAlign,
                    children: freezeFreshList(
                      _topLevelAlertsOnly
                          ? _demoteInnerAlerts(resolvedInner)
                          : resolvedInner,
                    ),
                  ),
                );
                pendingBlock = trailingBlock;
                i = j + 1;
                continue;
              }
            }
          }
        } else {
          final TableAlignment? align = _parseDivAlign(b.literal);
          if (align != null) {
            final List<RawBlock> inner = <RawBlock>[];
            int j = nextListIdx;
            bool closed = false;
            while (j < blocks.length) {
              final RawBlock nb = blocks[j];
              if (nb is RawHtmlBlock && _isClosingTag(nb.literal, '</div>')) {
                closed = true;
                break;
              }
              inner.add(nb);
              j++;
            }
            if (closed) {
              out.add(
                RawAlignedBlock(
                  blockId: _nextId(),
                  span: SourceSpan(
                    startOffset: b.span.startOffset,
                    endOffset: blocks[j].span.endOffset,
                    startLine: b.span.startLine,
                    endLine: blocks[j].span.endLine,
                  ),
                  alignment: align,
                  hasExplicitAlign: true,
                  children: freezeFreshList(
                    _topLevelAlertsOnly ? _demoteInnerAlerts(inner) : inner,
                  ),
                ),
              );
              i = j + 1;
              continue;
            }
          }
        }
      }

      out.add(b);
      if (!fromPending) {
        i++;
      }
    }
    return out;
  }

  _FigureParseAttempt? _tryParseFigureContainer(
    RawHtmlBlock openBlock,
    List<RawBlock> blocks, {
    required int nextListIdx,
  }) {
    final ({bool matched, RawHtmlBlock? remaining}) openInfo =
        _parseFigureOpenBlock(openBlock);
    if (!openInfo.matched) {
      return null;
    }

    final List<RawBlock> inner = <RawBlock>[];
    _FigureCaption? caption;
    bool closed = false;
    SourceSpan? closeSpan;
    RawHtmlBlock? trailing;
    int nextIndex = nextListIdx;

    if (openInfo.remaining != null) {
      final _FigureChunkOutcome openOutcome = _consumeFigureHtmlBlock(
        openInfo.remaining!,
        inner,
        caption,
      );
      caption = openOutcome.caption;
      if (openOutcome.closed) {
        closed = true;
        closeSpan = openOutcome.closeSpan;
        trailing = openOutcome.trailing;
      }
    }

    if (!closed) {
      int j = nextListIdx;
      while (j < blocks.length) {
        final RawBlock nb = blocks[j];
        if (nb is RawHtmlBlock) {
          final _FigureChunkOutcome outcome = _consumeFigureHtmlBlock(
            nb,
            inner,
            caption,
          );
          caption = outcome.caption;
          if (outcome.closed) {
            closed = true;
            closeSpan = outcome.closeSpan;
            trailing = outcome.trailing;
            nextIndex = j + 1;
            break;
          }
          j++;
          continue;
        }
        inner.add(nb);
        j++;
      }
    }

    if (!closed || closeSpan == null) {
      return null;
    }

    final SourceSpan span = SourceSpan(
      startOffset: openBlock.span.startOffset,
      endOffset: closeSpan.endOffset,
      startLine: openBlock.span.startLine,
      endLine: closeSpan.endLine,
    );
    // The figure's own `dir` wraps it in one aligned block of that
    // direction, a `presentation` scope over the figure, as the HTML
    // converter wraps a figure it reads; the wrapper takes its id first.
    final String lit = openBlock.literal;
    final HtmlDirection direction = _startTagDirection(
      lit,
      _trimmedSliceBounds(lit, 0, lit.length).start,
    );
    final String? wrapperId = direction == HtmlDirection.none
        ? null
        : _nextId();
    final RawFigureBlock figure = RawFigureBlock(
      blockId: _nextId(),
      span: span,
      children: freezeFreshList(
        _topLevelAlertsOnly ? _demoteInnerAlerts(inner) : inner,
      ),
      captionRaw: caption?.body.text,
      captionIndex: caption?.index,
      captionBody: caption?.body,
      captionDirection: caption?.direction ?? HtmlDirection.none,
    );
    return _FigureParseAttempt(
      node: wrapperId == null
          ? figure
          : RawAlignedBlock(
              blockId: wrapperId,
              span: span,
              alignment: TableAlignment.none,
              children: freezeSingleton<RawBlock>(figure),
              scope: AlignedBlockScope.presentation,
              direction: direction,
            ),
      nextBlockIndex: nextIndex,
      trailing: trailing,
    );
  }

  /// The direction the `dir` of the start tag at [offset] of [literal]
  /// gives ([htmlStartTagDirection]) under `resolveHtml`, which records
  /// directions; none with it off, as the HTML converter records none.
  HtmlDirection _startTagDirection(String literal, int offset) =>
      options.resolveHtml
      ? htmlStartTagDirection(
          literal,
          offset,
          htmlTokenProfileOf(options),
          controlFree: githubControlSite < 0,
        )
      : HtmlDirection.none;

  static _FigureOpenLiteralMatch _matchFigureOpen(String lit) {
    if (_isFigureOpen(lit)) {
      return _emptyFigureOpenMatch;
    }
    final int? tagEnd = _findFigureOpenTagEnd(lit);
    if (tagEnd == null) {
      return _noFigureOpenMatch;
    }
    int k = tagEnd;
    while (k < lit.length) {
      final int cu = lit.codeUnitAt(k);
      if (cu != 0x20 && cu != 0x09) {
        break;
      }
      k++;
    }
    if (k >= lit.length) {
      return _emptyFigureOpenMatch;
    }
    int remStart = k;
    int lineShift = 0;
    if (lit.codeUnitAt(k) == 0x0A) {
      remStart = k + 1;
      lineShift = 1;
    }
    if (remStart >= lit.length) {
      return _emptyFigureOpenMatch;
    }
    final String remLit = lit.substring(remStart);
    if (remLit.trim().isEmpty) {
      return _emptyFigureOpenMatch;
    }
    return (
      matched: true,
      remaining: remLit,
      remStart: remStart,
      lineShift: lineShift,
    );
  }

  /// Whether [block]'s literal opens a figure, and the block made of what
  /// follows the `<figure>` start tag on its line and the lines after it,
  /// when anything does, its span and literal map from [block]'s through
  /// [_htmlSubBlockSpan] and [_htmlSubBlockMap].
  ({bool matched, RawHtmlBlock? remaining}) _parseFigureOpenBlock(
    RawHtmlBlock block,
  ) {
    final _FigureOpenLiteralMatch info = _matchFigureOpen(block.literal);
    if (!info.matched) {
      return const (matched: false, remaining: null);
    }
    final String? remLit = info.remaining;
    if (remLit == null) {
      return const (matched: true, remaining: null);
    }
    final SourceSpan span = _htmlSubBlockSpan(
      block,
      info.remStart,
      null,
      startLine: block.span.startLine + info.lineShift,
      endLine: block.span.endLine,
    );
    return (
      matched: true,
      remaining: RawHtmlBlock(
        blockId: block.blockId,
        span: span,
        literal: remLit,
        literalMap: _htmlSubBlockMap(
          block,
          span.startOffset,
          info.remStart,
          block.literal.length,
        ),
        blockType: block.blockType,
        endsWithBlankLine: block.endsWithBlankLine,
        listAncestry: block.listAncestry,
      ),
    );
  }

  static _FigureLineCloseMatch _matchFigureCloseLine(
    String lit,
    _HtmlLineSpan line,
  ) => _matchFigureCloseLineBounds(lit, line.start, line.end);

  static _FigureLineCloseMatch _matchFigureCloseLineBounds(
    String lit,
    int lineStart,
    int lineEnd,
  ) {
    if (_isClosingTagSlice(lit, lineStart, lineEnd, '</figure>')) {
      return const (
        closed: true,
        isStandaloneClose: true,
        trimmedStart: 0,
        beforeCloseEnd: 0,
      );
    }
    final ({int start, int end}) trimmed = _trimmedSliceBounds(
      lit,
      lineStart,
      lineEnd,
    );
    if (trimmed.end - trimmed.start > 9 &&
        _startsWithAsciiIgnoreCase(lit, trimmed.end - 9, '</figure>')) {
      int beforeCloseEnd = trimmed.end - 9;
      while (beforeCloseEnd > trimmed.start &&
          _isRegExpWs(lit.codeUnitAt(beforeCloseEnd - 1))) {
        beforeCloseEnd--;
      }
      final bool inlineClosedFigcaption =
          beforeCloseEnd - trimmed.start >= 13 &&
          _startsWithAsciiIgnoreCase(lit, beforeCloseEnd - 13, '</figcaption>');
      final bool inlineClosedTag =
          !inlineClosedFigcaption &&
          beforeCloseEnd > trimmed.start &&
          lit.codeUnitAt(trimmed.start) == 0x3C &&
          lit.codeUnitAt(beforeCloseEnd - 1) == 0x3E;
      if (inlineClosedFigcaption || inlineClosedTag) {
        return (
          closed: true,
          isStandaloneClose: false,
          trimmedStart: trimmed.start,
          beforeCloseEnd: beforeCloseEnd,
        );
      }
    }
    return const (
      closed: false,
      isStandaloneClose: false,
      trimmedStart: 0,
      beforeCloseEnd: 0,
    );
  }

  _FigureChunkOutcome _consumeFigureHtmlBlock(
    RawHtmlBlock nb,
    List<RawBlock> inner,
    _FigureCaption? currentCaption,
  ) {
    final String lit = nb.literal;
    if (_isClosingTag(lit, '</figure>')) {
      return _FigureChunkOutcome(
        closed: true,
        closeSpan: nb.span,
        trailing: null,
        caption: currentCaption,
      );
    }
    final ({int start, int end})? directCaption = _soleFigcaptionBodyRange(lit);
    if (directCaption != null) {
      if (currentCaption != null) {
        inner.add(nb);
      }
      return _FigureChunkOutcome(
        closed: false,
        closeSpan: null,
        trailing: null,
        caption:
            currentCaption ??
            (
              body: _tagBodyOf(nb, directCaption),
              index: inner.length,
              direction: _startTagDirection(
                lit,
                _trimmedSliceBounds(lit, 0, lit.length).start,
              ),
            ),
      );
    }

    final List<_HtmlLineSpan> lines = _splitHtmlLinesWithOffsets(lit);
    _FigureCaption? caption = currentCaption;
    for (int k = 0; k < lines.length; k++) {
      final _FigureLineCloseMatch closeMatch = _matchFigureCloseLine(
        lit,
        lines[k],
      );
      if (closeMatch.closed) {
        if (closeMatch.isStandaloneClose) {
          if (k > 0) {
            caption = _extractCaptionAndInnerFromHtmlLines(
              nb,
              lines,
              0,
              k - 1,
              inner,
              caption,
            );
          }
        } else {
          caption = _extractPrefixBeforeInlineFigureClose(
            nb,
            lines,
            lineIndex: k,
            trimmedLineStart: closeMatch.trimmedStart,
            beforeCloseEnd: closeMatch.beforeCloseEnd,
            inner: inner,
            currentCaption: caption,
          );
        }
        return _finishFigureCloseAtLine(nb, lines, k, caption);
      }
    }

    caption = _extractCaptionAndInnerFromHtmlLines(
      nb,
      lines,
      0,
      lines.length - 1,
      inner,
      caption,
    );
    return _FigureChunkOutcome(
      closed: false,
      closeSpan: null,
      trailing: null,
      caption: caption,
    );
  }

  _FigureChunkOutcome _finishFigureCloseAtLine(
    RawHtmlBlock nb,
    List<_HtmlLineSpan> lines,
    int closeLineIndex,
    _FigureCaption? caption,
  ) {
    final bool isLast = closeLineIndex == lines.length - 1;
    final SourceSpan closeSpan = isLast
        ? nb.span
        : _htmlLineRangeSpan(nb, lines, 0, closeLineIndex, isLastLine: false);
    final RawHtmlBlock? trailing =
        (!isLast &&
            _hasNonWhitespaceLines(
              nb.literal,
              lines,
              closeLineIndex + 1,
              lines.length - 1,
            ))
        ? _sliceHtmlSubBlock(nb, lines, closeLineIndex + 1, lines.length - 1)
        : null;
    return _FigureChunkOutcome(
      closed: true,
      closeSpan: closeSpan,
      trailing: trailing,
      caption: caption,
    );
  }

  /// Adds to [inner] the blocks, and returns the caption, held by the
  /// lines of [nb]'s literal before the `</figure>` that closes line
  /// [lineIndex] after content ending at [beforeCloseEnd], that line's
  /// content starting at [trimmedLineStart]: they form one block, its span
  /// and literal map from [nb]'s through [_htmlSubBlockSpan] and
  /// [_htmlSubBlockMap], which [_extractCaptionAndInnerFromHtmlLines]
  /// splits.
  _FigureCaption? _extractPrefixBeforeInlineFigureClose(
    RawHtmlBlock nb,
    List<_HtmlLineSpan> lines, {
    required int lineIndex,
    required int trimmedLineStart,
    required int beforeCloseEnd,
    required List<RawBlock> inner,
    required _FigureCaption? currentCaption,
  }) {
    final String lit = nb.literal;
    final int lineStart = lines[lineIndex].start;
    final int prefixStart = lineIndex == 0 ? trimmedLineStart : 0;
    final String prefixLit =
        '${lineIndex > 0 ? lit.substring(0, lineStart) : ''}'
        '${lit.substring(trimmedLineStart, beforeCloseEnd)}\n';
    final SourceSpan span = _htmlSubBlockSpan(
      nb,
      prefixStart,
      beforeCloseEnd,
      startLine: nb.span.startLine,
      endLine: nb.span.startLine + lineIndex,
    );
    final RawHtmlBlock prefixBlock = RawHtmlBlock(
      blockId: nb.blockId,
      span: span,
      literal: prefixLit,
      literalMap: _htmlSubBlockMap(
        nb,
        span.startOffset,
        prefixStart,
        beforeCloseEnd,
        skipStart: lineIndex > 0 ? lineStart : 0,
        skipEnd: lineIndex > 0 ? trimmedLineStart : 0,
        addsLineEnd: true,
      ),
      blockType: nb.blockType,
      listAncestry: nb.listAncestry,
    );
    final List<_HtmlLineSpan> prefixLines = _splitHtmlLinesWithOffsets(
      prefixLit,
    );
    if (prefixLines.isEmpty) {
      return currentCaption;
    }
    return _extractCaptionAndInnerFromHtmlLines(
      prefixBlock,
      prefixLines,
      0,
      prefixLines.length - 1,
      inner,
      currentCaption,
    );
  }

  /// Moves the lines [fromLine]..[toLine] of [nb] into [inner] as HTML
  /// sub-blocks, taking the first `<figcaption>` element of the figure as
  /// its caption: the caption is [currentCaption] when one is already taken,
  /// and a later `<figcaption>` stays in [inner] at its place.
  _FigureCaption? _extractCaptionAndInnerFromHtmlLines(
    RawHtmlBlock nb,
    List<_HtmlLineSpan> lines,
    int fromLine,
    int toLine,
    List<RawBlock> inner,
    _FigureCaption? currentCaption,
  ) {
    final String lit = nb.literal;
    _FigureCaption? caption = currentCaption;
    int pos = fromLine;
    while (pos <= toLine) {
      int capStart = -1;
      for (int p = pos; p <= toLine; p++) {
        if (_startsWithFigcaptionOpenSlice(lit, lines[p].start, lines[p].end)) {
          capStart = p;
          break;
        }
      }
      if (capStart == -1) {
        if (_hasNonWhitespaceLines(lit, lines, pos, toLine)) {
          inner.add(_sliceHtmlSubBlock(nb, lines, pos, toLine));
        }
        break;
      }
      if (capStart > pos &&
          _hasNonWhitespaceLines(lit, lines, pos, capStart - 1)) {
        inner.add(_sliceHtmlSubBlock(nb, lines, pos, capStart - 1));
      }
      int capEnd = -1;
      for (int q = capStart; q <= toLine; q++) {
        if (_endsWithFigcaptionCloseSlice(lit, lines[q].start, lines[q].end)) {
          capEnd = q;
          break;
        }
      }
      if (capEnd == -1) {
        if (_hasNonWhitespaceLines(lit, lines, capStart, toLine)) {
          inner.add(_sliceHtmlSubBlock(nb, lines, capStart, toLine));
        }
        break;
      }
      if (caption == null) {
        // The caption element ends at its own `</figcaption>`; what follows
        // it on the slice's lines (a later `<figcaption>`) stays in [inner].
        final ({({int start, int end}) body, int end})? element =
            _leadingFigcaptionElement(
              lit,
              lines[capStart].start,
              lines[capEnd].end,
            );
        if (element != null) {
          caption = (
            body: _tagBodyOf(nb, element.body),
            index: inner.length,
            direction: _startTagDirection(
              lit,
              _trimmedSliceBounds(
                lit,
                lines[capStart].start,
                lines[capEnd].end,
              ).start,
            ),
          );
          final int restStart = _trimmedSliceBounds(
            lit,
            element.end,
            lines[capEnd].end,
          ).start;
          if (restStart < lines[capEnd].end) {
            inner.add(
              _sliceHtmlSubBlock(nb, lines, capStart, capEnd, from: restStart),
            );
          }
          pos = capEnd + 1;
          continue;
        }
      }
      if (_hasNonWhitespaceLines(lit, lines, capStart, capEnd)) {
        inner.add(_sliceHtmlSubBlock(nb, lines, capStart, capEnd));
      }
      pos = capEnd + 1;
    }
    return caption;
  }

  /// The block made of the lines [fromLine] to [toLine] of [nb]'s literal,
  /// each with its line end ([RawHtmlBlock.literal] ends with one), starting
  /// at the literal offset [from] when given (an offset on one of those
  /// lines) and at the start of [fromLine] otherwise: [nb] itself for all of
  /// its literal, otherwise a block whose span and literal map come from
  /// [nb]'s through [_htmlSubBlockSpan] and [_htmlSubBlockMap].
  RawHtmlBlock _sliceHtmlSubBlock(
    RawHtmlBlock nb,
    List<_HtmlLineSpan> lines,
    int fromLine,
    int toLine, {
    int? from,
  }) {
    final String lit = nb.literal;
    assert(lit.endsWith('\n'), 'an HTML block literal ends with a line end');
    final int start = from ?? lines[fromLine].start;
    if (start == 0 && toLine == lines.length - 1) {
      return nb;
    }
    int firstLine = fromLine;
    while (firstLine < toLine && lines[firstLine].nextOffset <= start) {
      firstLine++;
    }
    final int end = lines[toLine].nextOffset;
    final bool isLastLine = toLine == lines.length - 1;
    final SourceSpan span = _htmlSubBlockSpan(
      nb,
      start,
      isLastLine ? null : end,
      startLine: nb.span.startLine + firstLine,
      endLine: isLastLine ? nb.span.endLine : nb.span.startLine + toLine,
    );
    return RawHtmlBlock(
      blockId: _nextId(),
      span: span,
      literal: lit.substring(start, end),
      literalMap: _htmlSubBlockMap(nb, span.startOffset, start, end),
      blockType: nb.blockType,
      listAncestry: nb.listAncestry,
      endsWithBlankLine: isLastLine ? nb.endsWithBlankLine : false,
    );
  }

  /// [block], an HTML block whose literal holds the end tag that closes a
  /// folded container from [closeStart] to [closeEnd], split at that tag:
  /// the HTML on the lines before it, which stays inside the container
  /// (null when blank; a line end is added when the tag shares its line);
  /// the span the container ends with, through the end tag's line; and the
  /// HTML after the end tag's line end, which follows the container (null
  /// when blank). A split part takes the next block id, the part before the
  /// tag first.
  _ContainerEndSplit _splitAtContainerEndTag(
    RawHtmlBlock block,
    int closeStart,
    int closeEnd,
  ) {
    final String lit = block.literal;
    final SourceSpan span = block.span;
    RawHtmlBlock? before;
    final ({int start, int end}) preTrim = _trimmedSliceBounds(
      lit,
      0,
      closeStart,
    );
    if (preTrim.start < preTrim.end) {
      final int lastPreNl = lit.lastIndexOf('\n', closeStart - 1);
      final bool hasFullPreLine = lastPreNl >= preTrim.end;
      final int preEnd = hasFullPreLine ? lastPreNl + 1 : preTrim.end;
      final SourceSpan preSpan = _htmlSubBlockSpan(
        block,
        0,
        preEnd,
        startLine: span.startLine,
        endLine: span.startLine + _countNewlines(lit, 0, preTrim.end),
      );
      before = RawHtmlBlock(
        blockId: _nextId(),
        span: preSpan,
        literal: hasFullPreLine
            ? lit.substring(0, preEnd)
            : '${lit.substring(0, preEnd)}\n',
        literalMap: _htmlSubBlockMap(
          block,
          preSpan.startOffset,
          0,
          preEnd,
          addsLineEnd: !hasFullPreLine,
        ),
        blockType: block.blockType,
        listAncestry: block.listAncestry,
        endsWithBlankLine: false,
      );
    }
    int trailStart = closeEnd;
    while (trailStart < lit.length &&
        (lit.codeUnitAt(trailStart) == 0x20 ||
            lit.codeUnitAt(trailStart) == 0x09)) {
      trailStart++;
    }
    if (trailStart < lit.length && lit.codeUnitAt(trailStart) == 0x0A) {
      trailStart++;
    }
    final ({int start, int end}) trailTrim = _trimmedSliceBounds(
      lit,
      trailStart,
      lit.length,
    );
    if (trailTrim.start >= trailTrim.end) {
      return (before: before, closeSpan: span, after: null);
    }
    assert(lit.endsWith('\n'), 'an HTML block literal ends with a line end');
    final SourceSpan trailSpan = _htmlSubBlockSpan(
      block,
      trailStart,
      null,
      startLine: span.startLine + _countNewlines(lit, 0, trailStart),
      endLine: span.endLine,
    );
    final RawHtmlBlock after = RawHtmlBlock(
      blockId: _nextId(),
      span: trailSpan,
      literal: lit.substring(trailStart),
      literalMap: _htmlSubBlockMap(
        block,
        trailSpan.startOffset,
        trailStart,
        lit.length,
      ),
      blockType: block.blockType,
      listAncestry: block.listAncestry,
      endsWithBlankLine: block.endsWithBlankLine,
    );
    final SourceSpan closeSpan = _htmlSubBlockSpan(
      block,
      0,
      trailStart,
      startLine: span.startLine,
      endLine: span.startLine + _countNewlines(lit, 0, closeEnd),
    );
    return (before: before, closeSpan: closeSpan, after: after);
  }

  /// [body], the positions of a tag body in [holder]'s literal, as a
  /// [TagBodySlice]: its text and the slice of [holder]'s literal map over
  /// it, or [emptyTagBodySlice] for an empty range.
  TagBodySlice _tagBodyOf(RawHtmlBlock holder, ({int start, int end}) body) {
    if (body.start >= body.end) {
      return emptyTagBodySlice;
    }
    final String text = holder.literal.substring(body.start, body.end);
    final int holderStart = holder.span.startOffset;
    final Int32List? holderMap = holder.literalMap;
    if (holderMap == null) {
      return TagBodySlice._(text, holderStart + body.start, null);
    }
    _emptyMapBuilder().sliceRecorded(
      holderStart,
      holderMap,
      body.start,
      body.end,
    );
    final Int32List? segs = _builtMap(holderStart);
    return TagBodySlice._(
      text,
      _recordedMapBase(holderStart, _mapStartRel, segs),
      segs,
    );
  }

  /// The span of a block split from [parent]: from the source of position
  /// [from] of [parent]'s literal to the end of the source of its exclusive
  /// end [to], or to [parent]'s span end when [to] is null, through
  /// [parent]'s literal map, on lines [startLine] to [endLine] (an HTML
  /// literal's lines are consecutive source lines), each clamped to
  /// [parent]'s span.
  SourceSpan _htmlSubBlockSpan(
    RawHtmlBlock parent,
    int from,
    int? to, {
    required int startLine,
    required int endLine,
  }) {
    final SourceSpan p = parent.span;
    final TextSourceMap map = TextSourceMap(p.startOffset, parent.literalMap);
    final int mappedStart = map.sourceStartOf(from);
    final int start = mappedStart > p.endOffset ? p.endOffset : mappedStart;
    final int mappedEnd = to == null ? p.endOffset : map.sourceEndOf(to);
    final int end = mappedEnd > p.endOffset ? p.endOffset : mappedEnd;
    final int first = startLine > p.endLine ? p.endLine : startLine;
    final int last = endLine > p.endLine ? p.endLine : endLine;
    return SourceSpan(
      startOffset: start,
      endOffset: end < start ? start : end,
      startLine: first,
      endLine: last < first ? first : last,
    );
  }

  /// The literal map of a block split from [parent] whose span starts at
  /// [spanStart] and whose literal is the range [from] to [to] of
  /// [parent]'s literal, less the range [skipStart] to [skipEnd] when that
  /// range is not empty, then a line end when [addsLineEnd]: the slice of
  /// [parent]'s literal map over those ranges, relative to [spanStart], or
  /// null when that text is the source run that starts at [spanStart]. The
  /// added line end has no source and maps to the end of the source of the
  /// range before it.
  Int32List? _htmlSubBlockMap(
    RawHtmlBlock parent,
    int spanStart,
    int from,
    int to, {
    int skipStart = 0,
    int skipEnd = 0,
    bool addsLineEnd = false,
  }) {
    final int base = parent.span.startOffset;
    final Int32List? segs = parent.literalMap;
    final bool skips = skipEnd > skipStart;
    if (segs == null && !skips && !addsLineEnd && base + from == spanStart) {
      return null;
    }
    final TextSourceMapBuilder builder = _emptyMapBuilder();
    if (skips) {
      builder
        ..sliceRecorded(base, segs, from, skipStart)
        ..sliceRecorded(base, segs, skipEnd, to);
    } else {
      builder.sliceRecorded(base, segs, from, to);
    }
    if (addsLineEnd) {
      builder.copy(TextSourceMap(base, segs).sourceEndOf(to), 1);
    }
    return builder.buildSegs(relativeTo: spanStart, identityBase: spanStart);
  }

  /// [_htmlSubBlockSpan] of the lines [fromLine] to [toLine] of [parent]'s
  /// literal, which end at [parent]'s span end when [isLastLine].
  SourceSpan _htmlLineRangeSpan(
    RawHtmlBlock parent,
    List<_HtmlLineSpan> lines,
    int fromLine,
    int toLine, {
    required bool isLastLine,
  }) => _htmlSubBlockSpan(
    parent,
    lines[fromLine].start,
    isLastLine ? null : lines[toLine].nextOffset,
    startLine: parent.span.startLine + fromLine,
    endLine: isLastLine ? parent.span.endLine : parent.span.startLine + toLine,
  );

  RawAlert? _tryExtractAlert({
    required String blockId,
    required SourceSpan span,
    required List<RawBlock> children,
    required bool endsWithBlank,
    bool keepOriginalChildren = false,
  }) {
    if (children.isEmpty) {
      return null;
    }
    final RawBlock first = children.first;
    if (first is! RawParagraph || !first.rawText.startsWith('[!')) {
      return null;
    }
    final int nl = first.rawText.indexOf('\n');
    final String firstLine = nl == -1
        ? first.rawText
        : first.rawText.substring(0, nl);
    final RegExpMatch? match = _alertLinePattern.firstMatch(firstLine);
    if (match == null) {
      return null;
    }
    final String upper = match.group(1)!.toUpperCase();
    final (AlertKind kind, String title) = switch (upper) {
      'NOTE' => (AlertKind.note, 'Note'),
      'TIP' => (AlertKind.tip, 'Tip'),
      'IMPORTANT' => (AlertKind.important, 'Important'),
      'WARNING' => (AlertKind.warning, 'Warning'),
      'CAUTION' => (AlertKind.caution, 'Caution'),
      _ => (AlertKind.note, 'Note'),
    };

    final List<RawBlock> bodyChildren = <RawBlock>[];
    if (nl != -1) {
      // The body keeps the first paragraph's block span; its text maps to its
      // own source, after the marker line.
      final String text = first.rawText;
      final Int32List? bodySegs = _sliceParagraphMap(
        first,
        nl + 1,
        text.length,
      );
      final int bodyStartRel = _mapStartRel;
      bodyChildren.add(
        RawParagraph(
          blockId: first.blockId,
          span: first.span,
          rawText: text.substring(nl + 1),
          textStartRel: bodyStartRel,
          textSegs: bodySegs,
          endsWithBlankLine: first.endsWithBlankLine,
        ),
      );
    }
    if (children.length > 1) {
      bodyChildren.addAll(children.sublist(1));
    }
    return RawAlert(
      blockId: blockId,
      span: span,
      kind: kind,
      title: title,
      children: freezeFreshList(bodyChildren),
      originalQuoteChildren: keepOriginalChildren
          ? freezeFreshList(children)
          : null,
      endsWithBlankLine: endsWithBlank,
    );
  }

  /// Replaces each [RawAlert] of [blocks] with the blockquote it was read
  /// from, returning [blocks] itself when it holds none.
  List<RawBlock> _demoteInnerAlerts(List<RawBlock> blocks) {
    List<RawBlock>? out;
    for (int i = 0; i < blocks.length; i++) {
      final RawBlock b = blocks[i];
      if (b is RawAlert && b.originalQuoteChildren != null) {
        out ??= List<RawBlock>.of(blocks);
        out[i] = RawBlockQuote(
          blockId: b.blockId,
          span: b.span,
          children: b.originalQuoteChildren!,
          endsWithBlankLine: b.endsWithBlankLine,
        );
      }
    }
    return out ?? blocks;
  }

  /// The state of the task marker that leads [rawText], and the position in
  /// [rawText] where the text it keeps starts, or null when [rawText] does
  /// not start with one.
  ({bool checked, int restStart})? _extractTaskMarker(String rawText) {
    if (rawText.length < 4 || rawText.codeUnitAt(0) != 0x5B) {
      return null;
    }
    final int stateCu = rawText.codeUnitAt(1);
    if (rawText.codeUnitAt(2) != 0x5D) {
      return null;
    }
    final int afterCu = rawText.codeUnitAt(3);
    if (afterCu != 0x20 && afterCu != 0x09) {
      return null;
    }
    if (stateCu == 0x20) {
      return (checked: false, restStart: 4);
    }
    if (stateCu == 0x78 || stateCu == 0x58) {
      return (checked: true, restStart: 4);
    }
    return null;
  }

  bool _matchAtxHeading(_LineCursor cursor) {
    final int base = cursor.firstNonSpaceIndex;
    final int lineEnd = cursor.lineEnd;
    int hashes = 0;
    while (base + hashes < lineEnd &&
        hashes < 7 &&
        source.codeUnitAt(base + hashes) == 0x23) {
      hashes++;
    }
    if (hashes == 0 || hashes > 6) {
      return false;
    }
    int start = base + hashes;
    if (start < lineEnd) {
      final int after = source.codeUnitAt(start);
      if (after != 0x20 && after != 0x09) {
        return false;
      }
    }
    // Strip leading spaces/tabs.
    while (start < lineEnd &&
        (source.codeUnitAt(start) == 0x20 ||
            source.codeUnitAt(start) == 0x09)) {
      start++;
    }
    // Strip trailing spaces/tabs.
    int end = lineEnd;
    while (end > start &&
        (source.codeUnitAt(end - 1) == 0x20 ||
            source.codeUnitAt(end - 1) == 0x09)) {
      end--;
    }
    // Strip optional closing sequence of `#`s preceded by space/tab or at start.
    int hashEnd = end;
    while (hashEnd > start && source.codeUnitAt(hashEnd - 1) == 0x23) {
      hashEnd--;
    }
    if (hashEnd < end) {
      if (hashEnd == start) {
        end = start;
      } else if (source.codeUnitAt(hashEnd - 1) == 0x20 ||
          source.codeUnitAt(hashEnd - 1) == 0x09) {
        end = hashEnd;
        while (end > start &&
            (source.codeUnitAt(end - 1) == 0x20 ||
                source.codeUnitAt(end - 1) == 0x09)) {
          end--;
        }
      }
    }
    final String content = start >= end ? '' : source.substring(start, end);
    _extractExplicitId(content, enabled: options.explicitHeadingIds);
    _atxLevel = hashes;
    _atxContent = _explicitText;
    _atxExplicitId = _explicitId;
    _atxContentStart = start;
    return true;
  }

  void _extractExplicitId(String content, {required bool enabled}) {
    if (!enabled || content.length < 4) {
      _explicitText = content;
      _explicitId = null;
      return;
    }
    int end = content.length;
    while (end > 0) {
      final int cu = content.codeUnitAt(end - 1);
      if (cu != 0x20 && cu != 0x09) {
        break;
      }
      end--;
    }
    if (end < 4 || content.codeUnitAt(end - 1) != 0x7D) {
      _explicitText = content;
      _explicitId = null;
      return;
    }
    final int idEnd = end - 1;
    int i = idEnd - 1;
    while (i >= 0 && _isExplicitIdChar(content.codeUnitAt(i))) {
      i--;
    }
    if (i < 1 ||
        i + 1 >= idEnd ||
        content.codeUnitAt(i) != 0x23 ||
        content.codeUnitAt(i - 1) != 0x7B) {
      _explicitText = content;
      _explicitId = null;
      return;
    }
    _explicitText = content.substring(0, i - 1).trimRight();
    _explicitId = content.substring(i + 1, idEnd);
  }

  _FenceOpenMatch? _matchFenceOpen(_LineCursor cursor) {
    final int start = cursor.firstNonSpaceIndex;
    final int end = cursor.lineEnd;
    if (end - start < 3) {
      return null;
    }
    final int fenceChar = source.codeUnitAt(start);
    if (fenceChar != 0x60 && fenceChar != 0x7E) {
      return null;
    }
    int pos = start;
    while (pos < end && source.codeUnitAt(pos) == fenceChar) {
      pos++;
    }
    final int fenceLen = pos - start;
    if (fenceLen < 3) {
      return null;
    }
    if (fenceChar == 0x60 && _spanContainsCodeUnit(source, pos, end, 0x60)) {
      return null;
    }
    int infoStart = pos;
    int infoEnd = end;
    while (infoStart < infoEnd &&
        isAsciiWhitespace(source.codeUnitAt(infoStart))) {
      infoStart++;
    }
    while (infoEnd > infoStart &&
        isAsciiWhitespace(source.codeUnitAt(infoEnd - 1))) {
      infoEnd--;
    }
    final String info = infoStart >= infoEnd
        ? ''
        : source.substring(infoStart, infoEnd);
    return _FenceOpenMatch(
      fenceChar: fenceChar,
      fenceLength: fenceLen,
      indent: cursor.indent,
      info: info,
    );
  }

  bool _matchFenceClose(
    String src,
    int start,
    int end,
    int fenceChar,
    int minLength,
  ) {
    int i = start;
    while (i < end && src.codeUnitAt(i) == fenceChar) {
      i++;
    }
    if (i - start < minLength) {
      return false;
    }
    while (i < end) {
      final int cu = src.codeUnitAt(i);
      if (cu != 0x20 && cu != 0x09) {
        return false;
      }
      i++;
    }
    return true;
  }

  _MathOpenMatch? _matchMathOpen(
    _LineCursor cursor,
    Int32List lineRanges, {
    required int activeDepth,
    required _OpenBlock currentContainer,
  }) {
    final int start = cursor.firstNonSpaceIndex;
    final int end = cursor.lineEnd;
    if (start + 1 >= end) {
      return null;
    }
    final int first = source.codeUnitAt(start);
    final int second = source.codeUnitAt(start + 1);

    if (first == 0x24 && second == 0x24) {
      int s = start + 2;
      int e = end;
      while (s < e && isAsciiWhitespace(source.codeUnitAt(s))) {
        s++;
      }
      while (e > s && isAsciiWhitespace(source.codeUnitAt(e - 1))) {
        e--;
      }
      if (s >= e) {
        return const _MathOpenMatch(
          kind: _MathDelimiterKind.dollar,
          singleLineLatex: null,
          firstLineLatex: null,
        );
      }
      if (e - s >= 2 &&
          source.codeUnitAt(e - 1) == 0x24 &&
          source.codeUnitAt(e - 2) == 0x24 &&
          _hasEvenPrecedingBackslashes(source, s, e - 2)) {
        if (_hasUnescapedPairInSpan(source, s, e - 2, 0x24, 0x24)) {
          return null;
        }
        return _MathOpenMatch(
          kind: _MathDelimiterKind.dollar,
          singleLineLatex: source.substring(s, e - 2).trim(),
          firstLineLatex: null,
        );
      }
      if (_hasUnescapedPairInSpan(source, s, e, 0x24, 0x24)) {
        return null;
      }
      if (identical(currentContainer, _failedDollarSearchContainer) &&
          cursor.lineIndex < _failedDollarSearchLimit) {
        return null;
      }
      if (!_hasClosingMathLine(
        cursor.lineIndex,
        lineRanges,
        activeDepth,
        currentContainer,
        isBracket: false,
      )) {
        return null;
      }
      return _MathOpenMatch(
        kind: _MathDelimiterKind.dollar,
        singleLineLatex: null,
        firstLineLatex: source.substring(s, e),
      );
    }

    if (first == 0x5C && second == 0x5B) {
      int s = start + 2;
      int e = end;
      while (s < e && isAsciiWhitespace(source.codeUnitAt(s))) {
        s++;
      }
      while (e > s && isAsciiWhitespace(source.codeUnitAt(e - 1))) {
        e--;
      }
      if (e - s >= 2 &&
          source.codeUnitAt(e - 2) == 0x5C &&
          source.codeUnitAt(e - 1) == 0x5D &&
          _hasEvenPrecedingBackslashes(source, s, e - 2)) {
        if (_hasUnescapedPairInSpan(source, s, e - 2, 0x5C, 0x5D)) {
          return null;
        }
        final String latex = source.substring(s, e - 2).trim();
        if (latex.isEmpty) {
          return null;
        }
        return _MathOpenMatch(
          kind: _MathDelimiterKind.bracket,
          singleLineLatex: latex,
          firstLineLatex: null,
        );
      }
      if (_hasUnescapedPairInSpan(source, s, e, 0x5C, 0x5D)) {
        return null;
      }
      if (identical(currentContainer, _failedBracketSearchContainer) &&
          cursor.lineIndex < _failedBracketSearchLimit) {
        return null;
      }
      if (!_hasClosingMathLine(
        cursor.lineIndex,
        lineRanges,
        activeDepth,
        currentContainer,
        isBracket: true,
      )) {
        return null;
      }
      return _MathOpenMatch(
        kind: _MathDelimiterKind.bracket,
        singleLineLatex: null,
        firstLineLatex: s < e ? source.substring(s, e) : null,
      );
    }

    return null;
  }

  @pragma('vm:prefer-inline')
  bool _matchesMathCloseLine(
    int nonSpaceStart,
    int lineEnd, {
    required bool isBracket,
  }) {
    int ce = lineEnd;
    while (ce > nonSpaceStart &&
        (source.codeUnitAt(ce - 1) == 0x20 ||
            source.codeUnitAt(ce - 1) == 0x09)) {
      ce--;
    }
    if (ce - nonSpaceStart < 2) {
      return false;
    }
    if (isBracket) {
      return source.codeUnitAt(ce - 2) == 0x5C &&
          source.codeUnitAt(ce - 1) == 0x5D &&
          _hasEvenPrecedingBackslashes(source, nonSpaceStart, ce - 2);
    }
    return source.codeUnitAt(ce - 2) == 0x24 &&
        source.codeUnitAt(ce - 1) == 0x24 &&
        _hasEvenPrecedingBackslashes(source, nonSpaceStart, ce - 2);
  }

  bool _hasClosingMathLine(
    int fromLineIndex,
    Int32List lineRanges,
    int activeDepth,
    _OpenBlock currentContainer, {
    required bool isBracket,
  }) {
    final _LineCursor look = _lookaheadCursor ??= _LineCursor(source);
    int inFenceChar = 0;
    int inFenceLen = 0;
    bool skippedCloseLine = false;

    final int srcLen = source.length;
    final TextSourceMap? map = sourceMap;
    final int baseOff = baseOffset;
    Int32List activeRanges = lineRanges;

    void recordFailure(int limitLine) {
      if (isBracket) {
        _failedBracketSearchContainer = currentContainer;
        _failedBracketSearchLimit = limitLine;
      } else {
        _failedDollarSearchContainer = currentContainer;
        _failedDollarSearchLimit = limitLine;
      }
      if (reportBlockUse) {
        final int mathStart = _src(lineRanges[2 * fromLineIndex]);
        final int endIdx = 2 * limitLine + 1;
        final bool atEnd =
            limitLine >= lineCount || activeRanges[endIdx] >= srcLen;
        if (atEnd) {
          _hazards!.recordUnboundedFailedMathLookahead(mathStart);
        } else {
          _hazards!.recordBoundedFailedMathLookahead(
            mathStart,
            _srcEnd(activeRanges[endIdx] + 1),
          );
        }
      }
    }

    for (int j = fromLineIndex + 1; j >= 0; j++) {
      if (j >= lineCount) {
        if (!_lazyScanningActive) {
          break;
        }
        final int step = _lazyScanStep;
        if (step < 256) {
          _lazyScanStep = step * 2;
        }
        if (!_scanMoreLines(lineCount + step)) {
          break;
        }
        activeRanges = _lazyLineRanges!;
      }
      final int pairIdx = j * 2;
      final int ls = activeRanges[pairIdx];
      final int le = activeRanges[pairIdx + 1];
      final int spanEnd = le < srcLen ? le + 1 : le;
      look.reset(
        lineIndex: j,
        lineStart: ls,
        lineEnd: le,
        spanStartOffset: _mappedStartOf(map, baseOff, ls),
        spanEndOffset: _mappedEndOf(map, baseOff, spanEnd),
        lineNumber: _lineNumber(j),
      );

      for (int d = 1; d <= activeDepth; d++) {
        final _OpenBlock container = _stack[d];
        if (!container.isContainer) {
          break;
        }
        look.findNextNonSpace();
        if (container is _BlockQuoteOpenBlock) {
          if (look.indent <= 3 && look.peekCodeUnitAtNonSpace() == 0x3E) {
            look.advanceToNextNonSpace();
            look.advanceOffset(1);
            if (!look.isAtEnd) {
              if (look.pendingTabSpaces > 0) {
                look.advanceColumns(1);
              } else {
                final int nextCu = source.codeUnitAt(look.index);
                if (nextCu == 0x20 || nextCu == 0x09) {
                  look.advanceColumns(1);
                }
              }
            }
          } else {
            recordFailure(j);
            return false;
          }
        } else if (container is _ListItemOpenBlock) {
          if (look.blank) {
            recordFailure(j);
            return false;
          } else if (look.indent >= container.contentIndent) {
            look.advanceColumns(container.contentIndent);
          } else {
            recordFailure(j);
            return false;
          }
        } else if (container is _FootnoteDefOpenBlock) {
          if (look.blank) {
            recordFailure(j);
            return false;
          } else if (look.indent >= 4) {
            look.advanceColumns(4);
          } else {
            recordFailure(j);
            return false;
          }
        }
      }

      look.findNextNonSpace();
      if (look.blank) {
        recordFailure(j);
        return false;
      }

      if (look.indent <= 3) {
        final int firstCu = look.peekCodeUnitAtNonSpace();
        if (inFenceChar == 0) {
          if (firstCu == 0x60 || firstCu == 0x7E) {
            final _FenceOpenMatch? fence = _matchFenceOpen(look);
            if (fence != null) {
              if (reportBlockUse &&
                  !skippedCloseLine &&
                  _matchesMathCloseLine(
                    look.firstNonSpaceIndex,
                    look.lineEnd,
                    isBracket: isBracket,
                  )) {
                skippedCloseLine = true;
              }
              inFenceChar = fence.fenceChar;
              inFenceLen = fence.fenceLength;
              continue;
            }
          }
        } else {
          if (firstCu == inFenceChar &&
              _matchFenceClose(
                source,
                look.firstNonSpaceIndex,
                look.lineEnd,
                inFenceChar,
                inFenceLen,
              )) {
            inFenceChar = 0;
            inFenceLen = 0;
          } else if (reportBlockUse &&
              !skippedCloseLine &&
              _matchesMathCloseLine(
                look.firstNonSpaceIndex,
                look.lineEnd,
                isBracket: isBracket,
              )) {
            skippedCloseLine = true;
          }
          continue;
        }
      } else if (inFenceChar != 0) {
        continue;
      }

      if (look.indent <= 3 &&
          _matchesMathCloseLine(
            look.firstNonSpaceIndex,
            look.lineEnd,
            isBracket: isBracket,
          )) {
        // When the confirming line is unterminated (`le >= srcLen`), extending
        // it can invalidate the confirmation and merge the opener at
        // `mathStart` back into the preceding block or container, so record an
        // unbounded hazard covering `mathStart` and everything after it.
        // Otherwise, `_hasClosingMathLine` treats fenced code blocks as opaque
        // (skipping closing delimiters on a fence opener's info string or
        // inside a fence body) whereas `_tryCloseMathBlock` closes on the first
        // line with `indent <= 3` ending in an unescaped closing delimiter;
        // when the lookahead skips such a line and confirms on a later
        // terminated line, both `mathStart` and every boundary before
        // `look.spanEndOffset` depend on that confirming line.
        if (reportBlockUse) {
          if (le >= srcLen) {
            _hazards!.recordUnterminatedConfirmedMathLookahead(
              _src(lineRanges[2 * fromLineIndex]),
            );
          } else if (skippedCloseLine) {
            _hazards!.recordConfirmPastCloseMathLookahead(
              _src(lineRanges[2 * fromLineIndex]),
              look.spanEndOffset,
            );
          }
        }
        return true;
      }
    }

    recordFailure(lineCount);
    return false;
  }

  bool _tryCloseMathBlock(_MathOpenBlock tip, _LineCursor cursor) {
    cursor.findNextNonSpace();
    if (cursor.indent > 3) {
      return false;
    }
    final int start = cursor.firstNonSpaceIndex;
    int end = cursor.lineEnd;
    while (end > start &&
        (source.codeUnitAt(end - 1) == 0x20 ||
            source.codeUnitAt(end - 1) == 0x09)) {
      end--;
    }
    if (end - start < 2) {
      return false;
    }
    final bool matchesClose = tip.kind == _MathDelimiterKind.dollar
        ? (source.codeUnitAt(end - 2) == 0x24 &&
              source.codeUnitAt(end - 1) == 0x24 &&
              _hasEvenPrecedingBackslashes(source, start, end - 2))
        : (source.codeUnitAt(end - 2) == 0x5C &&
              source.codeUnitAt(end - 1) == 0x5D &&
              _hasEvenPrecedingBackslashes(source, start, end - 2));
    if (!matchesClose) {
      return false;
    }
    if (end - 2 > start) {
      final String before = source.substring(cursor.index, end - 2).trimRight();
      if (before.isNotEmpty) {
        tip.lines.add(before);
      }
    }
    tip.extendSpan(cursor.spanEndOffset, cursor.lineNumber);
    tip.isClosed = true;
    _popLeaf();
    return true;
  }

  int? _matchSetextUnderlineSpan(String raw, int start, int end) {
    if (start >= end) {
      return null;
    }
    final int marker = raw.codeUnitAt(start);
    if (marker != 0x3D && marker != 0x2D) {
      return null;
    }
    int i = start;
    while (i < end && raw.codeUnitAt(i) == marker) {
      i++;
    }
    while (i < end) {
      final int cu = raw.codeUnitAt(i);
      if (cu != 0x20 && cu != 0x09) {
        return null;
      }
      i++;
    }
    return marker == 0x3D ? 1 : 2;
  }

  bool _matchThematicBreakSpan(String raw, int start, int end) {
    if (end - start < 3) {
      return false;
    }
    final int marker = raw.codeUnitAt(start);
    if (marker != 0x2A && marker != 0x2D && marker != 0x5F) {
      return false;
    }
    int count = 0;
    for (int i = start; i < end; i++) {
      final int cu = raw.codeUnitAt(i);
      if (cu == marker) {
        count++;
      } else if (cu != 0x20 && cu != 0x09) {
        return false;
      }
    }
    return count >= 3;
  }

  _FootnoteStartMatch? _matchFootnoteStart(_LineCursor cursor) {
    final int start = cursor.firstNonSpaceIndex;
    final int end = cursor.lineEnd;
    if (end - start < 5 ||
        source.codeUnitAt(start) != 0x5B ||
        source.codeUnitAt(start + 1) != 0x5E) {
      return null;
    }
    int i = start + 2;
    while (i < end) {
      final int cu = source.codeUnitAt(i);
      if (cu == 0x5D) {
        break;
      }
      if (cu == 0x5B || isAsciiWhitespace(cu)) {
        return null;
      }
      i++;
    }
    if (i <= start + 2 || i + 1 >= end || source.codeUnitAt(i) != 0x5D) {
      return null;
    }
    if (source.codeUnitAt(i + 1) != 0x3A) {
      return null;
    }
    final String label = source.substring(start + 2, i);
    // Consume `[^label]:` plus optional whitespace after `:`.
    int afterColon = i + 2;
    while (afterColon < end &&
        (source.codeUnitAt(afterColon) == 0x20 ||
            source.codeUnitAt(afterColon) == 0x09)) {
      afterColon++;
    }
    return _FootnoteStartMatch(label: label, consumedChars: afterColon - start);
  }

  bool _matchListMarker(
    _LineCursor cursor, {
    required bool interruptingParagraph,
    bool skipThematicCheck = false,
  }) {
    final int startIdx = cursor.firstNonSpaceIndex;
    final int end = cursor.lineEnd;
    if (startIdx >= end) {
      return false;
    }
    final int first = source.codeUnitAt(startIdx);
    bool ordered = false;
    int start = 1;
    int markerChars = 0;
    int bulletChar = 0;
    String delimiter = '';

    if (first == 0x2D || first == 0x2B || first == 0x2A) {
      // Check that `-` or `*` isn't a thematic break on this line!
      if (!skipThematicCheck &&
          _matchThematicBreakSpan(source, startIdx, end)) {
        return false;
      }
      ordered = false;
      bulletChar = first;
      delimiter = first == 0x2D ? '-' : (first == 0x2B ? '+' : '*');
      markerChars = 1;
    } else if (isAsciiDigit(first)) {
      int digits = 0;
      int val = 0;
      while (startIdx + digits < end &&
          digits < 9 &&
          isAsciiDigit(source.codeUnitAt(startIdx + digits))) {
        val = val * 10 + (source.codeUnitAt(startIdx + digits) - 0x30);
        digits++;
      }
      if (digits == 0 || startIdx + digits >= end) {
        return false;
      }
      final int delimCu = source.codeUnitAt(startIdx + digits);
      if (delimCu != 0x2E && delimCu != 0x29) {
        return false;
      }
      if (interruptingParagraph && val != 1) {
        return false;
      }
      ordered = true;
      start = val;
      delimiter = delimCu == 0x2E ? '.' : ')';
      markerChars = digits + 1;
    } else {
      return false;
    }

    // Must be followed by at least one space/tab or EOL.
    final int colAfterMarker = cursor.firstNonSpaceColumn + markerChars;
    int idx = startIdx + markerChars;
    int spaces = 0;
    int tempCol = colAfterMarker;
    while (idx < end) {
      final int cu = source.codeUnitAt(idx);
      if (cu == 0x20) {
        spaces++;
        tempCol++;
        idx++;
      } else if (cu == 0x09) {
        final int tabW = 4 - (tempCol % 4);
        spaces += tabW;
        tempCol += tabW;
        idx++;
      } else {
        break;
      }
    }

    final bool isBlankAfterMarker = idx >= end;
    if (!isBlankAfterMarker && spaces == 0) {
      return false;
    }
    if (interruptingParagraph && isBlankAfterMarker) {
      return false;
    }

    final int consumedSpaces = (isBlankAfterMarker || spaces >= 5) ? 1 : spaces;
    _listOrdered = ordered;
    _listStart = start;
    _listDelimiter = delimiter;
    _listBulletChar = bulletChar;
    _listIndent = cursor.indent;
    _listMarkerChars = markerChars;
    _listPadding = markerChars + consumedSpaces;
    _listSpacesConsumed = consumedSpaces;
    return true;
  }
}

final class _FenceOpenMatch {
  const _FenceOpenMatch({
    required this.fenceChar,
    required this.fenceLength,
    required this.indent,
    required this.info,
  });

  final int fenceChar;
  final int fenceLength;
  final int indent;
  final String info;
}

final class _MathOpenMatch {
  const _MathOpenMatch({
    required this.kind,
    required this.singleLineLatex,
    required this.firstLineLatex,
  });

  final _MathDelimiterKind kind;
  final String? singleLineLatex;
  final String? firstLineLatex;
}

bool _spanContainsCodeUnit(String source, int start, int end, int cu) {
  for (int i = start; i < end; i++) {
    if (source.codeUnitAt(i) == cu) {
      return true;
    }
  }
  return false;
}

bool _hasEvenPrecedingBackslashes(String source, int minStart, int idx) {
  int backslashes = 0;
  int k = idx - 1;
  while (k >= minStart && source.codeUnitAt(k) == 0x5C) {
    backslashes++;
    k--;
  }
  return backslashes.isEven;
}

bool _hasUnescapedPairInSpan(
  String source,
  int start,
  int end,
  int ch1,
  int ch2,
) {
  for (int i = start; i + 1 < end; i++) {
    if (source.codeUnitAt(i) == ch1 &&
        source.codeUnitAt(i + 1) == ch2 &&
        _hasEvenPrecedingBackslashes(source, start, i)) {
      return true;
    }
  }
  return false;
}

final class _FootnoteStartMatch {
  const _FootnoteStartMatch({required this.label, required this.consumedChars});

  final String label;
  final int consumedChars;
}

const int _maxLinkDefinitions = 65536;
const int _maxAbbreviations = 512;

final RegExp _abbrDefPattern = RegExp(r'^\*\[([^\]]+)\]:\s*(.+)$');
final RegExp _alertLinePattern = RegExp(
  r'^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*$',
  caseSensitive: false,
);
final RegExp _divAlignPattern = RegExp(
  r'''^<div\s+align\s*=\s*["']?(left|center|right)["']?\s*>$''',
  caseSensitive: false,
);

bool _isRegexWordChar(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) ||
    (cu >= 0x61 && cu <= 0x7A) ||
    (cu >= 0x30 && cu <= 0x39) ||
    cu == 0x5F;

bool _hasAsciiWordOpen(String s, int start, int end) {
  final int limit = end - 3;
  for (int i = start; i < limit; i++) {
    if (_startsWithAsciiIgnoreCase(s, i, 'open') &&
        (i == start || !_isRegexWordChar(s.codeUnitAt(i - 1))) &&
        (i + 4 >= end || !_isRegexWordChar(s.codeUnitAt(i + 4)))) {
      return true;
    }
  }
  return false;
}

bool _isPlainSingleWordInfo(String info) {
  final int len = info.length;
  for (int i = 0; i < len; i++) {
    final int cu = info.codeUnitAt(i);
    if (cu <= 0x20 || cu >= 0x7F || cu == 0x5C || cu == 0x26) {
      return false;
    }
  }
  return true;
}

String? _firstWordBeforeSpaceOrTab(String text) {
  if (text.isEmpty) {
    return null;
  }
  for (int i = 0; i < text.length; i++) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09) {
      return i == 0 ? '' : text.substring(0, i);
    }
  }
  return text;
}

bool _isExplicitIdChar(int cu) {
  return (cu >= 0x41 && cu <= 0x5A) ||
      (cu >= 0x61 && cu <= 0x7A) ||
      (cu >= 0x30 && cu <= 0x39) ||
      cu == 0x5F ||
      cu == 0x2E ||
      cu == 0x3A ||
      cu == 0x2D;
}

bool _isRegExpWs(int cu) {
  return cu == 0x20 ||
      cu == 0x09 ||
      cu == 0x0A ||
      cu == 0x0D ||
      cu == 0x0B ||
      cu == 0x0C;
}

bool _isDefListStarterLine(String line) {
  if (line.isEmpty || line.codeUnitAt(0) != 0x3A) {
    return false;
  }
  return line.length == 1 || _isRegExpWs(line.codeUnitAt(1));
}

/// The length of the definition marker that leads [line]: its `:` and up to
/// three whitespace units after it.
int _colonPrefixLength(String line) {
  int i = 1;
  int removedWs = 0;
  while (i < line.length && removedWs < 3 && _isRegExpWs(line.codeUnitAt(i))) {
    i++;
    removedWs++;
  }
  return i;
}

bool _startsWithAsciiIgnoreCase(String s, int offset, String lowerPrefix) {
  if (offset + lowerPrefix.length > s.length) {
    return false;
  }
  for (int i = 0; i < lowerPrefix.length; i++) {
    int cu = s.codeUnitAt(offset + i);
    if (cu >= 0x41 && cu <= 0x5A) {
      cu += 0x20;
    }
    if (cu != lowerPrefix.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

bool _isClosingTag(String literal, String lowerTag) =>
    _isClosingTagSlice(literal, 0, literal.length, lowerTag);

/// Package-internal helper counting `\n` code units in `[start, end)` of [s].
int countNewlinesSlice(String s, int start, int end) {
  int count = 0;
  for (int i = start; i < end; i++) {
    if (s.codeUnitAt(i) == 0x0A) {
      count++;
    }
  }
  return count;
}

/// An HTML block split at the end tag that closes a folded container: the
/// HTML before the tag, the span the container ends with, and the HTML
/// after the tag's line.
typedef _ContainerEndSplit = ({
  RawHtmlBlock? before,
  SourceSpan closeSpan,
  RawHtmlBlock? after,
});

/// The text between a tag pair inside an HTML literal, and the map from its
/// positions to the source.
final class TagBodySlice {
  const TagBodySlice._(this.text, this.mapBase, this.mapSegs);

  /// The body text, without the enclosing tags.
  final String text;

  /// The [TextSourceMap.base] of the map from positions of [text] to
  /// normalized-source offsets, or [noTextSourceMap] for the empty body.
  final int mapBase;

  /// The [TextSourceMap.segs] of that map: null when [text] is the source
  /// run that starts at [mapBase].
  final Int32List? mapSegs;
}

/// The empty tag body.
const TagBodySlice emptyTagBodySlice = TagBodySlice._(
  '',
  noTextSourceMap,
  null,
);

/// The positions of the body between [lowerOpen] and [lowerClose] when the
/// trimmed range [start] to [end] of [literal] is that tag pair, the body
/// trimmed; null when it is not.
({int start, int end})? _tagBodyRange(
  String literal,
  int start,
  int end,
  String lowerOpen,
  String lowerClose,
) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  final int len = t.end - t.start;
  if (len < lowerOpen.length + lowerClose.length ||
      !_startsWithAsciiIgnoreCase(literal, t.start, lowerOpen) ||
      !_startsWithAsciiIgnoreCase(
        literal,
        t.end - lowerClose.length,
        lowerClose,
      )) {
    return null;
  }
  return _trimmedSliceBounds(
    literal,
    t.start + lowerOpen.length,
    t.end - lowerClose.length,
  );
}

/// The positions of the trimmed summary body when the trimmed range [start]
/// to [end] of [literal] is a `<summary>` element, its start tag allowed
/// attributes; null when it is not.
({int start, int end})? _summaryBodyRange(String literal, int start, int end) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  final int? openEnd = _findHtmlOpenTagEnd(literal, t.start, '<summary');
  if (openEnd == null || openEnd > t.end) {
    return null;
  }
  if (t.end - openEnd < 10 ||
      !_startsWithAsciiIgnoreCase(literal, t.end - 10, '</summary>')) {
    return null;
  }
  return _trimmedSliceBounds(literal, openEnd, t.end - 10);
}

bool _matchesDetailsOpenSlice(
  String literal,
  int start,
  int end, {
  bool resolveHtml = false,
}) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  if (t.end - t.start < 9 ||
      !_startsWithAsciiIgnoreCase(literal, t.start, '<details')) {
    return false;
  }
  final int afterName = literal.codeUnitAt(t.start + 8);
  if (afterName != 0x3E && !_isRegExpWs(afterName)) {
    return false;
  }
  int gt = -1;
  for (int i = t.start + 8; i < t.end; i++) {
    if (literal.codeUnitAt(i) == 0x3E) {
      gt = i;
      break;
    }
  }
  if (gt < 0) {
    return false;
  }
  int afterGt = gt + 1;
  while (afterGt < t.end && _isRegExpWs(literal.codeUnitAt(afterGt))) {
    afterGt++;
  }
  if (afterGt >= t.end) {
    return true;
  }
  final ({int start, int end}) sumTrim = _trimmedSliceBounds(
    literal,
    afterGt,
    t.end,
  );
  if (resolveHtml) {
    final int? sumOpenEnd = _findHtmlOpenTagEnd(
      literal,
      sumTrim.start,
      '<summary',
    );
    return sumOpenEnd != null &&
        sumOpenEnd <= sumTrim.end - 10 &&
        _startsWithAsciiIgnoreCase(literal, sumTrim.end - 10, '</summary>');
  }
  return sumTrim.end - sumTrim.start >= 19 &&
      _startsWithAsciiIgnoreCase(literal, sumTrim.start, '<summary>') &&
      _startsWithAsciiIgnoreCase(literal, sumTrim.end - 10, '</summary>');
}

/// The facts of a `<details>` opener when [literal] is one: whether it
/// opens expanded, and the positions of its trimmed summary body when the
/// opener holds a summary element (`(0, 0)` and `hasSummary` false when it
/// holds nothing after the start tag); null when [literal] is not an opener.
({bool open, ({int start, int end}) summary, bool hasSummary})?
_parseDetailsOpen(String literal, {bool resolveHtml = false}) {
  final ({int start, int end}) t = _trimmedSliceBounds(
    literal,
    0,
    literal.length,
  );
  if (t.end - t.start < 9 ||
      !_startsWithAsciiIgnoreCase(literal, t.start, '<details')) {
    return null;
  }
  final int afterName = literal.codeUnitAt(t.start + 8);
  if (afterName != 0x3E && !_isRegExpWs(afterName)) {
    return null;
  }
  int gt = -1;
  for (int i = t.start + 8; i < t.end; i++) {
    if (literal.codeUnitAt(i) == 0x3E) {
      gt = i;
      break;
    }
  }
  if (gt < 0) {
    return null;
  }
  final bool open =
      gt > t.start + 8 && _hasAsciiWordOpen(literal, t.start + 8, gt);
  int afterGt = gt + 1;
  while (afterGt < t.end && _isRegExpWs(literal.codeUnitAt(afterGt))) {
    afterGt++;
  }
  if (afterGt >= t.end) {
    return (open: open, summary: (start: 0, end: 0), hasSummary: false);
  }
  final ({int start, int end})? summary = resolveHtml
      ? _summaryBodyRange(literal, afterGt, t.end)
      : _tagBodyRange(literal, afterGt, t.end, '<summary>', '</summary>');
  if (summary == null) {
    return null;
  }
  return (open: open, summary: summary, hasSummary: true);
}

bool _isFigureOpen(String literal) =>
    _isFigureOpenSlice(literal, 0, literal.length);

bool _isFigureOpenSlice(String literal, int start, int end) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  if (t.end - t.start < 8 ||
      literal.codeUnitAt(t.end - 1) != 0x3E ||
      !_startsWithAsciiIgnoreCase(literal, t.start, '<figure')) {
    return false;
  }
  final int afterName = literal.codeUnitAt(t.start + 7);
  if (afterName != 0x3E && !_isRegExpWs(afterName)) {
    return false;
  }
  for (int i = t.start + 7; i < t.end - 1; i++) {
    if (literal.codeUnitAt(i) == 0x3E) {
      return false;
    }
  }
  return true;
}

typedef _HtmlLineSpan = ({int start, int end, int nextOffset});

typedef _FigureOpenLiteralMatch = ({
  bool matched,
  String? remaining,
  int remStart,
  int lineShift,
});

const _FigureOpenLiteralMatch _noFigureOpenMatch = (
  matched: false,
  remaining: null,
  remStart: 0,
  lineShift: 0,
);

const _FigureOpenLiteralMatch _emptyFigureOpenMatch = (
  matched: true,
  remaining: null,
  remStart: 0,
  lineShift: 0,
);

typedef _FigureLineCloseMatch = ({
  bool closed,
  bool isStandaloneClose,
  int trimmedStart,
  int beforeCloseEnd,
});

final class _FigureParseAttempt {
  const _FigureParseAttempt({
    required this.node,
    required this.nextBlockIndex,
    required this.trailing,
  });

  /// The figure, or the aligned block its `dir` wraps it in.
  final RawBlock node;
  final int nextBlockIndex;
  final RawHtmlBlock? trailing;
}

final class _FigureChunkOutcome {
  const _FigureChunkOutcome({
    required this.closed,
    required this.closeSpan,
    required this.trailing,
    required this.caption,
  });

  final bool closed;
  final SourceSpan? closeSpan;
  final RawHtmlBlock? trailing;
  final _FigureCaption? caption;
}

/// A figure's caption: the body of its first `<figcaption>` element, the
/// number of the figure's blocks that come before it, and the direction its
/// start tag gives ([_BlockEngine._startTagDirection]).
typedef _FigureCaption = ({
  TagBodySlice body,
  int index,
  HtmlDirection direction,
});

int? _findHtmlOpenTagEnd(String s, int offset, String lowerTagName) {
  final int nameEnd = offset + lowerTagName.length;
  if (nameEnd >= s.length ||
      !_startsWithAsciiIgnoreCase(s, offset, lowerTagName)) {
    return null;
  }
  final int afterName = s.codeUnitAt(nameEnd);
  if (afterName == 0x3E) {
    return nameEnd + 1;
  }
  if (!_isRegExpWs(afterName)) {
    return null;
  }
  int quote = 0;
  for (int i = nameEnd + 1; i < s.length; i++) {
    final int cu = s.codeUnitAt(i);
    if (quote != 0) {
      if (cu == quote) {
        quote = 0;
      }
      continue;
    }
    if (cu == 0x22 || cu == 0x27) {
      quote = cu;
    } else if (cu == 0x3E) {
      return i + 1;
    } else if (cu == 0x0A || cu == 0x3C) {
      return null;
    }
  }
  return null;
}

int? _findFigureOpenTagEnd(String literal) {
  int i = 0;
  while (i < literal.length && _isRegExpWs(literal.codeUnitAt(i))) {
    i++;
  }
  return _findHtmlOpenTagEnd(literal, i, '<figure');
}

bool _isFigcaptionBodySlice(String literal, int start, int end) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  const int closeLen = 13;
  if (t.end - t.start < 12 + closeLen) {
    return false;
  }
  final int? openEnd = _findHtmlOpenTagEnd(literal, t.start, '<figcaption');
  return openEnd != null &&
      openEnd <= t.end - closeLen &&
      _startsWithAsciiIgnoreCase(literal, t.end - closeLen, '</figcaption>');
}

/// The end of the `<figcaption` start tag at [offset] of [s], as
/// [_findHtmlOpenTagEnd] reads it, for a figure's caption: counted in debug
/// builds by [countFigcaptionStartTagReads] when the tag ends.
int? _readFigcaptionStartTag(String s, int offset) {
  final int? end = _findHtmlOpenTagEnd(s, offset, '<figcaption');
  if (end != null) {
    _countFigcaptionStartTagRead();
  }
  return end;
}

/// The positions of the trimmed caption body when [literal], trimmed, is
/// one `<figcaption>` element, its start tag allowed attributes: it ends
/// with `</figcaption>` and holds no other `</figcaption` before that close
/// tag, the start tag's quoted attribute values included. Null when it is
/// not; one pass reads the start tag and the code units up to the close
/// tag.
({int start, int end})? _soleFigcaptionBodyRange(String literal) {
  final ({int start, int end}) t = _trimmedSliceBounds(
    literal,
    0,
    literal.length,
  );
  const int closeLen = 13; // '</figcaption>'.length
  if (t.end - t.start < 12 + closeLen) {
    return null;
  }
  final int closeStart = t.end - closeLen;
  if (!_startsWithAsciiIgnoreCase(literal, closeStart, '</figcaption>')) {
    return null;
  }
  final int? openEnd = _readFigcaptionStartTag(literal, t.start);
  if (openEnd == null || openEnd > closeStart) {
    return null;
  }
  for (int i = t.start; i < closeStart; i++) {
    if (literal.codeUnitAt(i) == 0x3C &&
        _startsWithAsciiIgnoreCase(literal, i, '</figcaption')) {
      return null;
    }
  }
  return _trimmedSliceBounds(literal, openEnd, closeStart);
}

/// The `<figcaption>` element that opens the trimmed slice of [literal]
/// from [start] to [end]: the positions of its trimmed body and the offset
/// after its first `</figcaption>` close tag, which one pass over the code
/// units after the start tag finds. Null when the start tag does not end or
/// no close tag ends within the slice.
({({int start, int end}) body, int end})? _leadingFigcaptionElement(
  String literal,
  int start,
  int end,
) {
  final int open = _trimmedSliceBounds(literal, start, end).start;
  final int? openEnd = _readFigcaptionStartTag(literal, open);
  if (openEnd == null) {
    return null;
  }
  const int closeLen = 13; // '</figcaption>'.length
  for (int i = openEnd; i + closeLen <= end; i++) {
    if (literal.codeUnitAt(i) == 0x3C &&
        _startsWithAsciiIgnoreCase(literal, i, '</figcaption>')) {
      return (
        body: _trimmedSliceBounds(literal, openEnd, i),
        end: i + closeLen,
      );
    }
  }
  return null;
}

List<_HtmlLineSpan> _splitHtmlLinesWithOffsets(String literal) {
  final List<_HtmlLineSpan> lines = <_HtmlLineSpan>[];
  int pos = 0;
  final int len = literal.length;
  while (pos < len) {
    final int nl = literal.indexOf('\n', pos);
    if (nl == -1) {
      lines.add((start: pos, end: len, nextOffset: len));
      break;
    }
    lines.add((start: pos, end: nl, nextOffset: nl + 1));
    pos = nl + 1;
  }
  return lines;
}

({int start, int end}) _trimmedSliceBounds(String s, int start, int end) {
  int a = start;
  int b = end;
  while (a < b && _isRegExpWs(s.codeUnitAt(a))) {
    a++;
  }
  while (b > a && _isRegExpWs(s.codeUnitAt(b - 1))) {
    b--;
  }
  return (start: a, end: b);
}

bool _isClosingTagSlice(String s, int start, int end, String lowerTag) {
  final ({int start, int end}) t = _trimmedSliceBounds(s, start, end);
  return t.end - t.start == lowerTag.length &&
      _startsWithAsciiIgnoreCase(s, t.start, lowerTag);
}

bool _startsWithFigcaptionOpenSlice(String s, int start, int end) {
  final ({int start, int end}) t = _trimmedSliceBounds(s, start, end);
  if (t.end - t.start < 12 ||
      !_startsWithAsciiIgnoreCase(s, t.start, '<figcaption')) {
    return false;
  }
  final int afterName = s.codeUnitAt(t.start + 11);
  return afterName == 0x3E || _isRegExpWs(afterName);
}

bool _endsWithFigcaptionCloseSlice(String s, int start, int end) {
  final ({int start, int end}) t = _trimmedSliceBounds(s, start, end);
  return t.end - t.start >= 13 &&
      _startsWithAsciiIgnoreCase(s, t.end - 13, '</figcaption>');
}

bool _hasNonWhitespaceLines(
  String s,
  List<_HtmlLineSpan> lines,
  int fromLine,
  int toLine,
) {
  for (int i = fromLine; i <= toLine; i++) {
    final ({int start, int end}) t = _trimmedSliceBounds(
      s,
      lines[i].start,
      lines[i].end,
    );
    if (t.start < t.end) {
      return true;
    }
  }
  return false;
}

TableAlignment? _parseDivAlign(String literal) =>
    _parseDivAlignSlice(literal, 0, literal.length);

TableAlignment? _parseDivAlignSlice(String literal, int start, int end) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  final int len = t.end - t.start;
  if (len < 16 ||
      len > 64 ||
      literal.codeUnitAt(t.end - 1) != 0x3E ||
      !_startsWithAsciiIgnoreCase(literal, t.start, '<div')) {
    return null;
  }
  for (int k = t.start; k < t.end; k++) {
    if (literal.codeUnitAt(k) >= 0x80) {
      final String trimmed = literal.substring(t.start, t.end).trim();
      if (trimmed.length < 16 ||
          trimmed.length > 64 ||
          !_startsWithAsciiIgnoreCase(trimmed, 0, '<div') ||
          !trimmed.endsWith('>')) {
        return null;
      }
      final RegExpMatch? m = _divAlignPattern.firstMatch(trimmed);
      if (m == null) {
        return null;
      }
      return switch (m.group(1)!.toLowerCase()) {
        'left' => TableAlignment.left,
        'center' => TableAlignment.center,
        'right' => TableAlignment.right,
        _ => null,
      };
    }
  }
  int i = t.start + 4;
  final int wsStart = i;
  while (i < t.end - 1 && _isRegExpWs(literal.codeUnitAt(i))) {
    i++;
  }
  if (i == wsStart || !_startsWithAsciiIgnoreCase(literal, i, 'align')) {
    return null;
  }
  i += 5;
  while (i < t.end - 1 && _isRegExpWs(literal.codeUnitAt(i))) {
    i++;
  }
  if (i >= t.end - 1 || literal.codeUnitAt(i) != 0x3D) {
    return null;
  }
  i++;
  while (i < t.end - 1 && _isRegExpWs(literal.codeUnitAt(i))) {
    i++;
  }
  if (i < t.end - 1) {
    final int q = literal.codeUnitAt(i);
    if (q == 0x22 || q == 0x27) {
      i++;
    }
  }
  final TableAlignment alignment;
  if (_matchesAsciiIgnoreCaseSpan(literal, i, t.end - 1, 'left')) {
    alignment = TableAlignment.left;
    i += 4;
  } else if (_matchesAsciiIgnoreCaseSpan(literal, i, t.end - 1, 'center')) {
    alignment = TableAlignment.center;
    i += 6;
  } else if (_matchesAsciiIgnoreCaseSpan(literal, i, t.end - 1, 'right')) {
    alignment = TableAlignment.right;
    i += 5;
  } else {
    return null;
  }
  if (i < t.end - 1) {
    final int q = literal.codeUnitAt(i);
    if (q == 0x22 || q == 0x27) {
      i++;
    }
  }
  while (i < t.end - 1 && _isRegExpWs(literal.codeUnitAt(i))) {
    i++;
  }
  return i == t.end - 1 ? alignment : null;
}

/// The anchor an author `id` value [attrVal], as written in the source, names:
/// decoded by [decodeRawHtmlText], then, under the html5 profile, read by
/// [githubAuthorIdOf], lowercased when [lowercaseIds] holds; under the legacy
/// profile it is trimmed. [controlFree] says the document has no control
/// site ([firstGithubControlSite]), so neither runs a control replacement.
String _authorIdOfSlice(
  String attrVal,
  HtmlTokenProfile profile, {
  required bool lowercaseIds,
  required bool controlFree,
}) {
  final String decoded = decodeRawHtmlText(
    attrVal,
    profile,
    attribute: true,
    controlFree: controlFree,
  );
  return profile == HtmlTokenProfile.html5
      ? githubAuthorIdOf(
          decoded,
          lowercase: lowercaseIds,
          controlFree: controlFree,
        )
      : decoded.trim();
}

/// Parses a single-line `<div ...>` opening tag containing a valid `align`
/// attribute (`left`, `center`, `right`, alongside arbitrary attributes such as
/// `id`) and extracts its `id`, decoded by [decodeRawHtmlText], when present.
({TableAlignment alignment, String? anchorId})? _parseDivAlignOpenSlice(
  String literal,
  int start,
  int end,
  HtmlTokenProfile profile, {
  required bool lowercaseIds,
  required bool controlFree,
}) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  final int len = t.end - t.start;
  if (len < 13 ||
      literal.codeUnitAt(t.end - 1) != 0x3E ||
      !_startsWithAsciiIgnoreCase(literal, t.start, '<div')) {
    return null;
  }
  final int afterDiv = literal.codeUnitAt(t.start + 4);
  if (!_isRegExpWs(afterDiv)) {
    return null;
  }
  int i = t.start + 4;
  final int limit = t.end - 1;
  TableAlignment? alignment;
  String? anchorId;

  while (i < limit) {
    while (i < limit && _isRegExpWs(literal.codeUnitAt(i))) {
      i++;
    }
    if (i >= limit) {
      break;
    }
    final int cu = literal.codeUnitAt(i);
    if (cu == 0x3E) {
      // Earlier `>` means multiple tags on the line; not a single opening tag.
      return null;
    }
    if (cu == 0x2F) {
      // Self-closing `<div ... />` is not an open container.
      return null;
    }
    final int attrStart = i;
    while (i < limit) {
      final int c = literal.codeUnitAt(i);
      if (_isRegExpWs(c) || c == 0x3D || c == 0x3E || c == 0x2F) {
        break;
      }
      i++;
    }
    if (i == attrStart) {
      return null;
    }
    final String attrName = literal.substring(attrStart, i).toLowerCase();
    while (i < limit && _isRegExpWs(literal.codeUnitAt(i))) {
      i++;
    }
    String? attrVal;
    if (i < limit && literal.codeUnitAt(i) == 0x3D) {
      i++;
      while (i < limit && _isRegExpWs(literal.codeUnitAt(i))) {
        i++;
      }
      if (i < limit) {
        final int q = literal.codeUnitAt(i);
        if (q == 0x22 || q == 0x27) {
          i++;
          final int valStart = i;
          while (i < limit && literal.codeUnitAt(i) != q) {
            i++;
          }
          if (i >= limit) {
            return null;
          }
          attrVal = literal.substring(valStart, i);
          i++;
        } else {
          final int valStart = i;
          while (i < limit) {
            final int c = literal.codeUnitAt(i);
            if (_isRegExpWs(c) || c == 0x3E) {
              break;
            }
            i++;
          }
          attrVal = literal.substring(valStart, i);
        }
      }
    }
    if (attrName == 'align' && attrVal != null && alignment == null) {
      switch (attrVal.trim().toLowerCase()) {
        case 'left':
          alignment = TableAlignment.left;
        case 'center':
          alignment = TableAlignment.center;
        case 'right':
          alignment = TableAlignment.right;
      }
    } else if (attrName == 'id' && attrVal != null && anchorId == null) {
      final String cleaned = _authorIdOfSlice(
        attrVal,
        profile,
        lowercaseIds: lowercaseIds,
        controlFree: controlFree,
      );
      if (cleaned.isNotEmpty) {
        anchorId = cleaned;
      }
    }
  }
  if (alignment == null) {
    return null;
  }
  return (alignment: alignment, anchorId: anchorId);
}

/// Parses a single-line `<center ...>` opening tag, reading an optional `id`,
/// decoded by [decodeRawHtmlText], and an optional explicit `align` attribute
/// (`left`, `center`, `right`, defaulting to [TableAlignment.center]).
({TableAlignment alignment, String? anchorId, bool hasExplicitAlign})?
_parseCenterOpenSlice(
  String literal,
  int start,
  int end,
  HtmlTokenProfile profile, {
  required bool lowercaseIds,
  required bool controlFree,
}) {
  final ({int start, int end}) t = _trimmedSliceBounds(literal, start, end);
  final int len = t.end - t.start;
  if (len < 8 ||
      literal.codeUnitAt(t.start) != 0x3C ||
      literal.codeUnitAt(t.end - 1) != 0x3E) {
    return null;
  }
  final int c1 = literal.codeUnitAt(t.start + 1);
  if ((c1 != 0x63 && c1 != 0x43) ||
      !_startsWithAsciiIgnoreCase(literal, t.start, '<center')) {
    return null;
  }
  final int afterCenterIdx = t.start + 7;
  if (afterCenterIdx == t.end - 1) {
    return (
      alignment: TableAlignment.center,
      anchorId: null,
      hasExplicitAlign: false,
    );
  }
  final int afterCenter = literal.codeUnitAt(afterCenterIdx);
  if (!_isRegExpWs(afterCenter)) {
    return null;
  }
  int i = afterCenterIdx;
  final int limit = t.end - 1;
  TableAlignment alignment = TableAlignment.center;
  bool hasExplicitAlign = false;
  String? anchorId;

  while (i < limit) {
    while (i < limit && _isRegExpWs(literal.codeUnitAt(i))) {
      i++;
    }
    if (i >= limit) {
      break;
    }
    final int cu = literal.codeUnitAt(i);
    if (cu == 0x3E || cu == 0x2F) {
      return null;
    }
    final int attrStart = i;
    while (i < limit) {
      final int c = literal.codeUnitAt(i);
      if (_isRegExpWs(c) || c == 0x3D || c == 0x3E || c == 0x2F) {
        break;
      }
      i++;
    }
    if (i == attrStart) {
      return null;
    }
    final String attrName = literal.substring(attrStart, i).toLowerCase();
    while (i < limit && _isRegExpWs(literal.codeUnitAt(i))) {
      i++;
    }
    String? attrVal;
    if (i < limit && literal.codeUnitAt(i) == 0x3D) {
      i++;
      while (i < limit && _isRegExpWs(literal.codeUnitAt(i))) {
        i++;
      }
      if (i < limit) {
        final int q = literal.codeUnitAt(i);
        if (q == 0x22 || q == 0x27) {
          i++;
          final int valStart = i;
          while (i < limit && literal.codeUnitAt(i) != q) {
            i++;
          }
          if (i >= limit) {
            return null;
          }
          attrVal = literal.substring(valStart, i);
          i++;
        } else {
          final int valStart = i;
          while (i < limit) {
            final int c = literal.codeUnitAt(i);
            if (_isRegExpWs(c) || c == 0x3E) {
              break;
            }
            i++;
          }
          attrVal = literal.substring(valStart, i);
        }
      }
    }
    if (attrName == 'align' && attrVal != null && !hasExplicitAlign) {
      switch (attrVal.trim().toLowerCase()) {
        case 'left':
          alignment = TableAlignment.left;
          hasExplicitAlign = true;
        case 'center':
          alignment = TableAlignment.center;
          hasExplicitAlign = true;
        case 'right':
          alignment = TableAlignment.right;
          hasExplicitAlign = true;
      }
    } else if (attrName == 'id' && attrVal != null && anchorId == null) {
      final String cleaned = _authorIdOfSlice(
        attrVal,
        profile,
        lowercaseIds: lowercaseIds,
        controlFree: controlFree,
      );
      if (cleaned.isNotEmpty) {
        anchorId = cleaned;
      }
    }
  }
  return (
    alignment: alignment,
    anchorId: anchorId,
    hasExplicitAlign: hasExplicitAlign,
  );
}

/// The depth of [lowerTag] elements open after the range [start] to [end]
/// of [literal], starting from [initialDepth], and the positions of the end
/// tag that brings it to zero (`-1` when none does); the scan stops at that
/// end tag.
({int depth, int closeStart, int closeEnd}) _scanHtmlTagClose(
  String literal,
  int start,
  int end,
  String lowerTag,
  int initialDepth,
) {
  final int tagLen = lowerTag.length;
  int depth = initialDepth;
  int i = start;
  while (i < end) {
    final int lt = literal.indexOf('<', i);
    if (lt == -1 || lt + 1 >= end) {
      break;
    }
    final int next = literal.codeUnitAt(lt + 1);
    if (next == 0x2F) {
      final int nameStart = lt + 2;
      if (nameStart + tagLen <= end &&
          _startsWithAsciiIgnoreCase(literal, nameStart, lowerTag)) {
        int after = nameStart + tagLen;
        while (after < end && _isRegExpWs(literal.codeUnitAt(after))) {
          after++;
        }
        if (after < end && literal.codeUnitAt(after) == 0x3E) {
          depth--;
          if (depth <= 0) {
            return (depth: 0, closeStart: lt, closeEnd: after + 1);
          }
          i = after + 1;
          continue;
        }
      }
    } else if (lt + 1 + tagLen < end &&
        _startsWithAsciiIgnoreCase(literal, lt + 1, lowerTag)) {
      final int afterName = literal.codeUnitAt(lt + 1 + tagLen);
      if (afterName == 0x3E || _isRegExpWs(afterName) || afterName == 0x2F) {
        int gt = lt + 1 + tagLen;
        int quote = 0;
        while (gt < end) {
          final int c = literal.codeUnitAt(gt);
          if (quote != 0) {
            if (c == quote) {
              quote = 0;
            }
          } else if (c == 0x22 || c == 0x27) {
            quote = c;
          } else if (c == 0x3E) {
            break;
          }
          gt++;
        }
        if (gt < end) {
          final bool selfClosing = literal.codeUnitAt(gt - 1) == 0x2F;
          if (!selfClosing) {
            depth++;
          }
          i = gt + 1;
          continue;
        }
      }
    }
    i = lt + 1;
  }
  return (depth: depth, closeStart: -1, closeEnd: -1);
}

int _countNewlines(String s, int start, int end) {
  int count = 0;
  for (int i = start; i < end; i++) {
    if (s.codeUnitAt(i) == 0x0A) {
      count++;
    }
  }
  return count;
}

bool _containsHtmlHeadingTag(String literal) {
  final int len = literal.length;
  int i = 0;
  while (i < len) {
    final int lt = literal.indexOf('<', i);
    if (lt == -1 || lt + 3 >= len) {
      return false;
    }
    final int h = literal.codeUnitAt(lt + 1);
    if (h == 0x68 || h == 0x48) {
      final int d = literal.codeUnitAt(lt + 2);
      if (d >= 0x31 && d <= 0x36) {
        final int after = literal.codeUnitAt(lt + 3);
        if (after == 0x3E || _isRegExpWs(after) || after == 0x2F) {
          return true;
        }
      }
    }
    i = lt + 1;
  }
  return false;
}

// =============================================================================
// HTML Block Condition Matching (CommonMark 0.31.2 Section 4.6)
// =============================================================================

const Set<String> _htmlType6Tags = <String>{
  'address',
  'article',
  'aside',
  'base',
  'basefont',
  'blockquote',
  'body',
  'caption',
  'center',
  'col',
  'colgroup',
  'dd',
  'details',
  'dialog',
  'dir',
  'div',
  'dl',
  'dt',
  'fieldset',
  'figcaption',
  'figure',
  'footer',
  'form',
  'frame',
  'frameset',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'head',
  'header',
  'hr',
  'html',
  'iframe',
  'legend',
  'li',
  'link',
  'main',
  'menu',
  'menuitem',
  'nav',
  'noframes',
  'ol',
  'optgroup',
  'option',
  'p',
  'param',
  'search',
  'section',
  'summary',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'title',
  'tr',
  'track',
  'ul',
};

bool _isHtmlTagNameStart(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _isHtmlTagNameChar(int cu) =>
    _isHtmlTagNameStart(cu) || (cu >= 0x30 && cu <= 0x39) || cu == 0x2D;

bool _isHtmlAttrNameStart(int cu) =>
    _isHtmlTagNameStart(cu) || cu == 0x5F || cu == 0x3A;

bool _isHtmlAttrNameChar(int cu) =>
    _isHtmlTagNameChar(cu) || cu == 0x5F || cu == 0x3A || cu == 0x2E;

bool _isAsciiAlphaNum(int cu) =>
    _isHtmlTagNameStart(cu) || (cu >= 0x30 && cu <= 0x39);

bool _matchesAsciiIgnoreCaseSpan(
  String source,
  int start,
  int end,
  String lowerLiteral,
) {
  if (start + lowerLiteral.length > end) {
    return false;
  }
  for (int i = 0; i < lowerLiteral.length; i++) {
    int cu = source.codeUnitAt(start + i);
    if (cu >= 0x41 && cu <= 0x5A) {
      cu += 0x20;
    }
    if (cu != lowerLiteral.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

bool _isType1Boundary(String source, int pos, int end) {
  if (pos >= end) {
    return true;
  }
  final int cu = source.codeUnitAt(pos);
  return cu == 0x20 || cu == 0x09 || cu == 0x3E;
}

bool _isHtmlType1OpenSpan(String source, int start, int end) {
  final int nameStart = start + 1;
  if (nameStart >= end) {
    return false;
  }
  int cu = source.codeUnitAt(nameStart);
  if (cu >= 0x41 && cu <= 0x5A) {
    cu += 0x20;
  }
  if (cu == 0x70) {
    return _matchesAsciiIgnoreCaseSpan(source, nameStart, end, 'pre') &&
        _isType1Boundary(source, nameStart + 3, end);
  }
  if (cu == 0x73) {
    if (_matchesAsciiIgnoreCaseSpan(source, nameStart, end, 'script') &&
        _isType1Boundary(source, nameStart + 6, end)) {
      return true;
    }
    return _matchesAsciiIgnoreCaseSpan(source, nameStart, end, 'style') &&
        _isType1Boundary(source, nameStart + 5, end);
  }
  if (cu == 0x74) {
    return _matchesAsciiIgnoreCaseSpan(source, nameStart, end, 'textarea') &&
        _isType1Boundary(source, nameStart + 8, end);
  }
  return false;
}

bool _isHtmlType6OpenSpan(String source, int start, int end) {
  int i = start + 1;
  if (i < end && source.codeUnitAt(i) == 0x2F) {
    i++;
  }
  final int tagStart = i;
  while (i < end && _isAsciiAlphaNum(source.codeUnitAt(i))) {
    i++;
  }
  final int tagLen = i - tagStart;
  if (tagLen < 1 || tagLen > 10) {
    return false;
  }
  if (i < end) {
    final int cu = source.codeUnitAt(i);
    if (cu != 0x20 &&
        cu != 0x09 &&
        cu != 0x3E &&
        !(cu == 0x2F && i + 1 < end && source.codeUnitAt(i + 1) == 0x3E)) {
      return false;
    }
  }
  return _htmlType6Tags.contains(source.substring(tagStart, i).toLowerCase());
}

/// Linear-time Type 7 HTML open/close block matcher (CommonMark 0.31.2 §4.6).
bool _isHtmlType7OpenSpan(String rest, int start, int end) {
  if (end - start < 3 || rest.codeUnitAt(start) != 0x3C) {
    return false;
  }
  int i = start + 1;
  if (rest.codeUnitAt(i) == 0x2F) {
    i++;
    if (i >= end || !_isHtmlTagNameStart(rest.codeUnitAt(i))) {
      return false;
    }
    i++;
    while (i < end && _isHtmlTagNameChar(rest.codeUnitAt(i))) {
      i++;
    }
    while (i < end &&
        (rest.codeUnitAt(i) == 0x20 || rest.codeUnitAt(i) == 0x09)) {
      i++;
    }
    if (i >= end || rest.codeUnitAt(i) != 0x3E) {
      return false;
    }
    i++;
    while (i < end) {
      final int cu = rest.codeUnitAt(i);
      if (cu != 0x20 && cu != 0x09) {
        return false;
      }
      i++;
    }
    return true;
  }

  if (!_isHtmlTagNameStart(rest.codeUnitAt(i))) {
    return false;
  }
  i++;
  while (i < end && _isHtmlTagNameChar(rest.codeUnitAt(i))) {
    i++;
  }
  while (i < end) {
    int ws = 0;
    while (i < end &&
        (rest.codeUnitAt(i) == 0x20 || rest.codeUnitAt(i) == 0x09)) {
      i++;
      ws++;
    }
    if (i >= end) {
      return false;
    }
    final int cu = rest.codeUnitAt(i);
    if (cu == 0x2F) {
      i++;
      if (i >= end || rest.codeUnitAt(i) != 0x3E) {
        return false;
      }
      i++;
      break;
    }
    if (cu == 0x3E) {
      i++;
      break;
    }
    if (ws == 0 || !_isHtmlAttrNameStart(cu)) {
      return false;
    }
    i++;
    while (i < end && _isHtmlAttrNameChar(rest.codeUnitAt(i))) {
      i++;
    }
    int eqWs = i;
    while (eqWs < end &&
        (rest.codeUnitAt(eqWs) == 0x20 || rest.codeUnitAt(eqWs) == 0x09)) {
      eqWs++;
    }
    if (eqWs < end && rest.codeUnitAt(eqWs) == 0x3D) {
      i = eqWs + 1;
      while (i < end &&
          (rest.codeUnitAt(i) == 0x20 || rest.codeUnitAt(i) == 0x09)) {
        i++;
      }
      if (i >= end) {
        return false;
      }
      final int q = rest.codeUnitAt(i);
      if (q == 0x22 || q == 0x27) {
        i++;
        while (i < end) {
          final int ch = rest.codeUnitAt(i);
          if (ch == 0x0A || ch == 0x0D) {
            return false;
          }
          if (ch == q) {
            break;
          }
          i++;
        }
        if (i >= end) {
          return false;
        }
        i++;
      } else {
        int valLen = 0;
        while (i < end) {
          final int ch = rest.codeUnitAt(i);
          if (ch == 0x20 ||
              ch == 0x09 ||
              ch == 0x0A ||
              ch == 0x0D ||
              ch == 0x22 ||
              ch == 0x27 ||
              ch == 0x3D ||
              ch == 0x3C ||
              ch == 0x3E ||
              ch == 0x60) {
            break;
          }
          i++;
          valLen++;
        }
        if (valLen == 0) {
          return false;
        }
      }
    }
  }
  if (i == start || rest.codeUnitAt(i - 1) != 0x3E) {
    return false;
  }
  while (i < end) {
    final int cu = rest.codeUnitAt(i);
    if (cu != 0x20 && cu != 0x09) {
      return false;
    }
    i++;
  }
  return true;
}

int? _matchHtmlBlockStart(
  String source,
  int start,
  int end, {
  required bool allowType7,
}) {
  if (start >= end || source.codeUnitAt(start) != 0x3C) {
    return null;
  }
  if (_isHtmlType1OpenSpan(source, start, end)) {
    return 1;
  }
  if (start + 4 <= end && source.startsWith('<!--', start)) {
    return 2;
  }
  if (start + 2 <= end && source.codeUnitAt(start + 1) == 0x3F) {
    return 3;
  }
  if (start + 3 <= end &&
      source.codeUnitAt(start + 1) == 0x21 &&
      _isHtmlTagNameStart(source.codeUnitAt(start + 2))) {
    return 4;
  }
  if (start + 9 <= end && source.startsWith('<![CDATA[', start)) {
    return 5;
  }
  if (_isHtmlType6OpenSpan(source, start, end)) {
    return 6;
  }
  if (allowType7 && _isHtmlType7OpenSpan(source, start, end)) {
    return 7;
  }
  return null;
}

bool _matchHtmlBlockEndSpan(int blockType, String source, int start, int end) {
  switch (blockType) {
    case 1:
      final int limit = end - 5;
      for (int i = start; i < limit; i++) {
        if (source.codeUnitAt(i) == 0x3C && source.codeUnitAt(i + 1) == 0x2F) {
          final int nameStart = i + 2;
          int cu = source.codeUnitAt(nameStart);
          if (cu >= 0x41 && cu <= 0x5A) {
            cu += 0x20;
          }
          if (cu == 0x70) {
            if (_matchesAsciiIgnoreCaseSpan(source, nameStart, end, 'pre>')) {
              return true;
            }
          } else if (cu == 0x73) {
            if (_matchesAsciiIgnoreCaseSpan(
                  source,
                  nameStart,
                  end,
                  'script>',
                ) ||
                _matchesAsciiIgnoreCaseSpan(source, nameStart, end, 'style>')) {
              return true;
            }
          } else if (cu == 0x74) {
            if (_matchesAsciiIgnoreCaseSpan(
              source,
              nameStart,
              end,
              'textarea>',
            )) {
              return true;
            }
          }
        }
      }
      return false;
    case 2:
      final int limit = end - 2;
      for (int i = start; i < limit; i++) {
        if (source.codeUnitAt(i) == 0x2D &&
            source.codeUnitAt(i + 1) == 0x2D &&
            source.codeUnitAt(i + 2) == 0x3E) {
          return true;
        }
      }
      return false;
    case 3:
      final int limit = end - 1;
      for (int i = start; i < limit; i++) {
        if (source.codeUnitAt(i) == 0x3F && source.codeUnitAt(i + 1) == 0x3E) {
          return true;
        }
      }
      return false;
    case 4:
      return _spanContainsCodeUnit(source, start, end, 0x3E);
    case 5:
      final int limit = end - 2;
      for (int i = start; i < limit; i++) {
        if (source.codeUnitAt(i) == 0x5D &&
            source.codeUnitAt(i + 1) == 0x5D &&
            source.codeUnitAt(i + 2) == 0x3E) {
          return true;
        }
      }
      return false;
    default:
      return false;
  }
}

// =============================================================================
// Link Reference Definition Parser (CommonMark 0.31.2 Section 4.7)
// =============================================================================

final class _LinkDefMatch {
  const _LinkDefMatch({
    required this.label,
    required this.destination,
    required this.title,
    required this.start,
    required this.end,
    required this.lineEnds,
    required this.consumedLength,
  });

  final String label;
  final String destination;
  final String? title;

  /// The position of the definition's `[` in the text it was read from.
  final int start;

  /// The position after the definition's last destination or title unit.
  final int end;

  /// The number of line ends from [start] to [end].
  final int lineEnds;

  /// The number of units the definition takes, through its line end.
  final int consumedLength;
}

/// The link reference definition that leads [text], or null when [text]
/// does not start with one.
_LinkDefMatch? _parseLeadingLinkDef(String text) {
  final int len = text.length;
  int i = 0;
  // Optional 0-3 spaces already stripped on first line of paragraph, check anyway.
  int spaces = 0;
  while (i < len && spaces < 3 && text.codeUnitAt(i) == 0x20) {
    i++;
    spaces++;
  }
  if (i >= len || text.codeUnitAt(i) != 0x5B) {
    return null;
  }
  final int start = i;
  i++;
  final int labelStart = i;
  int labelLength = 0;
  bool hasNonSpace = false;
  // Line ends between the definition's `[` and its end.
  int lineEnds = 0;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x5C && i + 1 < len) {
      final int next = text.codeUnitAt(i + 1);
      if (isAsciiPunctuation(next)) {
        labelLength += 2;
        hasNonSpace = true;
        i += 2;
        if (labelLength > 999) {
          return null;
        }
        continue;
      }
    }
    if (cu == 0x5B) {
      return null;
    }
    if (cu == 0x5D) {
      break;
    }
    if (!isAsciiWhitespace(cu)) {
      hasNonSpace = true;
    } else if (cu == 0x0A) {
      lineEnds++;
    }
    labelLength++;
    if (labelLength > 999) {
      return null;
    }
    i++;
  }
  if (i >= len || text.codeUnitAt(i) != 0x5D || !hasNonSpace) {
    return null;
  }
  final String label = text.substring(labelStart, i);
  i++;
  if (i >= len || text.codeUnitAt(i) != 0x3A) {
    return null;
  }
  i++;

  // Optional spaces/tabs and up to one newline.
  final ({int index, bool crossedNewline, bool hadWhitespace}) ws1 =
      _skipOptSpacesAndOneNewline(text, i);
  i = ws1.index;
  if (i >= len) {
    return null;
  }
  if (ws1.crossedNewline) {
    lineEnds++;
  }

  // Parse link destination.
  final ({String destination, int nextIndex})? dest = _parseLinkDestination(
    text,
    i,
  );
  if (dest == null) {
    return null;
  }
  i = dest.nextIndex;
  final int afterDestIndex = i;

  // Check if followed by whitespace/newline and optional title.
  final ({int index, bool crossedNewline, bool hadWhitespace}) ws2 =
      _skipOptSpacesAndOneNewline(text, i);

  int endWithoutTitle = afterDestIndex;
  // Verify end of line after destination if no title is parsed.
  final int? eolAfterDest = _consumeSpacesToLineEnd(text, afterDestIndex);

  String? title;
  int consumed = -1;
  int end = afterDestIndex;

  if (ws2.hadWhitespace && ws2.index < len) {
    final int tStart = ws2.index;
    final int openCu = text.codeUnitAt(tStart);
    if (openCu == 0x22 || openCu == 0x27 || openCu == 0x28) {
      final ({String title, int nextIndex, int lineEnds})? parsedTitle =
          _parseLinkTitle(text, tStart);
      if (parsedTitle != null) {
        final int? eolAfterTitle = _consumeSpacesToLineEnd(
          text,
          parsedTitle.nextIndex,
        );
        if (eolAfterTitle != null) {
          title = unescapeMarkdownString(parsedTitle.title);
          consumed = eolAfterTitle;
          end = parsedTitle.nextIndex;
          // A destination holds no line end.
          lineEnds += parsedTitle.lineEnds;
          if (ws2.crossedNewline) {
            lineEnds++;
          }
        }
      }
    }
  }

  if (consumed == -1) {
    if (eolAfterDest == null) {
      return null;
    }
    endWithoutTitle = eolAfterDest;
    consumed = endWithoutTitle;
  }

  return _LinkDefMatch(
    label: label,
    destination: unescapeMarkdownString(dest.destination),
    title: title,
    start: start,
    end: end,
    lineEnds: lineEnds,
    consumedLength: consumed,
  );
}

({int index, bool crossedNewline, bool hadWhitespace})
_skipOptSpacesAndOneNewline(String text, int start) {
  int i = start;
  bool crossed = false;
  bool hadWs = false;
  while (i < text.length) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09) {
      hadWs = true;
      i++;
    } else if (cu == 0x0A && !crossed) {
      hadWs = true;
      crossed = true;
      i++;
    } else {
      break;
    }
  }
  return (index: i, crossedNewline: crossed, hadWhitespace: hadWs);
}

int? _consumeSpacesToLineEnd(String text, int start) {
  int i = start;
  while (i < text.length) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09) {
      i++;
    } else if (cu == 0x0A) {
      return i + 1;
    } else {
      return null;
    }
  }
  return i;
}

({String destination, int nextIndex})? _parseLinkDestination(
  String text,
  int start,
) {
  final int len = text.length;
  if (start >= len) {
    return null;
  }
  if (text.codeUnitAt(start) == 0x3C) {
    int i = start + 1;
    final StringBuffer out = StringBuffer();
    while (i < len) {
      final int cu = text.codeUnitAt(i);
      if (cu == 0x0A || cu == 0x0D || cu == 0x3C) {
        return null;
      }
      if (cu == 0x5C && i + 1 < len) {
        final int next = text.codeUnitAt(i + 1);
        if (isAsciiPunctuation(next)) {
          out
            ..writeCharCode(cu)
            ..writeCharCode(next);
          i += 2;
          continue;
        }
      }
      if (cu == 0x3E) {
        return (destination: out.toString(), nextIndex: i + 1);
      }
      out.writeCharCode(cu);
      i++;
    }
    return null;
  }

  // Unbracketed destination.
  int i = start;
  int parenDepth = 0;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (isAsciiControl(cu) || cu == 0x20) {
      break;
    }
    if (cu == 0x5C && i + 1 < len) {
      final int next = text.codeUnitAt(i + 1);
      if (isAsciiPunctuation(next)) {
        i += 2;
        continue;
      }
    }
    if (cu == 0x28) {
      parenDepth++;
      if (parenDepth > 32) {
        return null;
      }
    } else if (cu == 0x29) {
      if (parenDepth == 0) {
        break;
      }
      parenDepth--;
    }
    i++;
  }
  if (i == start || parenDepth != 0) {
    return null;
  }
  return (destination: text.substring(start, i), nextIndex: i);
}

/// The link title that starts at [start] of [text], the position after it
/// and the number of line ends it holds, or null when no title starts there.
({String title, int nextIndex, int lineEnds})? _parseLinkTitle(
  String text,
  int start,
) {
  final int len = text.length;
  if (start >= len) {
    return null;
  }
  final int open = text.codeUnitAt(start);
  final int close = open == 0x28 ? 0x29 : open;
  int lineEnds = 0;
  int i = start + 1;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x5C && i + 1 < len) {
      final int next = text.codeUnitAt(i + 1);
      if (isAsciiPunctuation(next)) {
        i += 2;
        continue;
      }
    }
    if (cu == close) {
      return (
        title: text.substring(start + 1, i),
        nextIndex: i + 1,
        lineEnds: lineEnds,
      );
    }
    if (open == 0x28 && cu == 0x28) {
      return null;
    }
    if (cu == 0x0A) {
      lineEnds++;
    }
    i++;
  }
  return null;
}

// =============================================================================
// GFM Table Parsing Helpers
// =============================================================================

List<TableAlignment>? _matchTableDelimiterRowSpan(
  String raw,
  int start,
  int lineEnd, {
  required int maxColumns,
}) {
  final int end = trimTrailingSpacesAndTabsEnd(raw, start, lineEnd);
  if (end <= start) {
    return null;
  }
  int s = start;
  int e = end;
  if (raw.codeUnitAt(s) == 0x7C) {
    s++;
  }
  if (e > s && raw.codeUnitAt(e - 1) == 0x7C) {
    e--;
  }
  if (s >= e) {
    return null;
  }
  final List<TableAlignment> alignments = <TableAlignment>[];
  int i = s;
  while (i <= e) {
    i = trimLeadingSpacesAndTabsStart(raw, i, e);
    if (i >= e || raw.codeUnitAt(i) == 0x7C) {
      return null;
    }
    bool leftColon = false;
    if (raw.codeUnitAt(i) == 0x3A) {
      leftColon = true;
      i++;
    }
    final int dashStart = i;
    while (i < e && raw.codeUnitAt(i) == 0x2D) {
      i++;
    }
    if (i == dashStart) {
      return null;
    }
    bool rightColon = false;
    if (i < e && raw.codeUnitAt(i) == 0x3A) {
      rightColon = true;
      i++;
    }
    i = trimLeadingSpacesAndTabsStart(raw, i, e);
    if (i < e && raw.codeUnitAt(i) != 0x7C) {
      return null;
    }
    if (alignments.length >= maxColumns) {
      return null;
    }
    if (leftColon && rightColon) {
      alignments.add(TableAlignment.center);
    } else if (leftColon) {
      alignments.add(TableAlignment.left);
    } else if (rightColon) {
      alignments.add(TableAlignment.right);
    } else {
      alignments.add(TableAlignment.none);
    }
    if (i == e) {
      break;
    }
    i++;
    if (i == e) {
      return null;
    }
  }
  return alignments.isEmpty ? null : alignments;
}

/// Splits the table row at [lineStart] to [lineEnd] of [text] as
/// [splitTableRowSpan] does, into at most the columns of [cellSources], and
/// records in [cellSources] a full row of entries for it: where each cell
/// starts and where each `\|` its text unescapes sits, as normalized-source
/// offsets, and -1 for each cell the row lacks. [text] maps to the source
/// through [sourceMap], or is the source run from offset [sourceBase] when
/// [sourceMap] is null.
List<String> splitTableRowRecording(
  String text,
  int lineStart,
  int lineEnd,
  TableCellSources cellSources, {
  required TextSourceMap? sourceMap,
  required int sourceBase,
}) {
  final int firstCell = cellSources._cellCount;
  final List<String> cells = splitTableRowSpan(
    text,
    lineStart,
    lineEnd,
    cellSources,
    maxColumns: cellSources.columns,
    sourceMap: sourceMap,
    sourceBase: sourceBase,
  );
  cellSources._closeRow(firstCell);
  return cells;
}

/// Splits a pipe-delimited GFM table row into cells trimmed of leading and
/// trailing spaces (`U+0020`) and tabs (`U+0009`), unescaping `\|` to `|` per
/// `cmark-gfm` (`S_row_from_string`) while leaving `\\|` as `\\` + cell
/// separator. Stops once [maxColumns] cells are extracted.
///
/// Also records in [cellSources], as it splits, the normalized-source offset
/// of each cell's first unit after its leading spaces and tabs, and, for a
/// cell whose text unescapes one or more `\|`, of each such backslash. [line]
/// maps to the source through [sourceMap], or is the source run from offset
/// [sourceBase] when [sourceMap] is null.
List<String> splitTableRowSpan(
  String line,
  int lineStart,
  int lineEnd,
  TableCellSources cellSources, {
  required TextSourceMap? sourceMap,
  required int sourceBase,
  bool unescapePipes = true,
  int? maxColumns,
}) {
  int start = lineStart;
  int end = lineEnd;
  if (start < end) {
    if (line.codeUnitAt(start) <= 0x20) {
      start = trimLeadingSpacesAndTabsStart(line, start, end);
    }
    if (end > start && line.codeUnitAt(end - 1) <= 0x20) {
      end = trimTrailingSpacesAndTabsEnd(line, start, end);
    }
  }
  if (start < end && line.codeUnitAt(start) == 0x7C) {
    start++;
  }
  // Check trailing unescaped pipe.
  if (end > start && line.codeUnitAt(end - 1) == 0x7C) {
    int backslashes = 0;
    int k = end - 2;
    while (k >= start && line.codeUnitAt(k) == 0x5C) {
      backslashes++;
      k--;
    }
    if (backslashes.isEven) {
      end--;
    }
  }

  final List<String> cells = <String>[];
  int cellSliceStart = start;
  int i = start;
  while (i < end) {
    final int cu = line.codeUnitAt(i);
    if (cu == 0x7C) {
      _addTrimmedTableCell(
        cells,
        line,
        cellSliceStart,
        i,
        cellSources,
        sourceMap,
        sourceBase,
      );
      if (maxColumns != null && cells.length >= maxColumns) {
        return cells;
      }
      i++;
      cellSliceStart = i;
      continue;
    }
    if (cu == 0x5C && i + 1 < end) {
      final int next = line.codeUnitAt(i + 1);
      if (next == 0x7C || next == 0x5C) {
        _splitTableRowSpanEscaped(
          line,
          i: i,
          end: end,
          cells: cells,
          cellSliceStart: cellSliceStart,
          unescapePipes: unescapePipes,
          maxColumns: maxColumns,
          cellSources: cellSources,
          sourceMap: sourceMap,
          sourceBase: sourceBase,
        );
        return cells;
      }
    }
    i++;
  }
  if (maxColumns == null || cells.length < maxColumns) {
    _addTrimmedTableCell(
      cells,
      line,
      cellSliceStart,
      end,
      cellSources,
      sourceMap,
      sourceBase,
    );
  }
  return cells;
}

/// Adds to [cells] the text of [line] from [from] to [to] (exclusive)
/// trimmed of leading and trailing spaces and tabs, and records in
/// [cellSources] the normalized-source offset where that text starts, [line]
/// mapping to the source as [splitTableRowSpan]'s does.
@pragma('vm:prefer-inline')
void _addTrimmedTableCell(
  List<String> cells,
  String line,
  int from,
  int to,
  TableCellSources cellSources,
  TextSourceMap? sourceMap,
  int sourceBase,
) {
  final int start = trimLeadingSpacesAndTabsStart(line, from, to);
  cells.add(
    start >= to
        ? ''
        : line.substring(start, trimTrailingSpacesAndTabsEnd(line, start, to)),
  );
  cellSources._addStart(_mappedStartOf(sourceMap, sourceBase, start));
}

@pragma('vm:never-inline')
void _splitTableRowSpanEscaped(
  String line, {
  required int i,
  required int end,
  required List<String> cells,
  required int cellSliceStart,
  required bool unescapePipes,
  required int? maxColumns,
  required TableCellSources cellSources,
  required TextSourceMap? sourceMap,
  required int sourceBase,
}) {
  StringBuffer? current;
  int cellBegin = cellSliceStart;
  while (i < end) {
    final int cu = line.codeUnitAt(i);
    if (cu == 0x5C && i + 1 < end) {
      final int next = line.codeUnitAt(i + 1);
      if (next == 0x7C || next == 0x5C) {
        current ??= StringBuffer();
        if (i > cellSliceStart) {
          current.write(line.substring(cellSliceStart, i));
        }
        if (next == 0x7C) {
          if (unescapePipes) {
            current.write('|');
            cellSources._addPipe(_mappedStartOf(sourceMap, sourceBase, i));
          } else {
            current.write(r'\|');
          }
        } else {
          current.write(r'\\');
        }
        i += 2;
        cellSliceStart = i;
        continue;
      }
    }
    if (cu == 0x7C) {
      final String cellText;
      if (current == null || current.isEmpty) {
        cellText = trimSpacesAndTabsSlice(line, cellSliceStart, i);
      } else {
        if (i > cellSliceStart) {
          current.write(line.substring(cellSliceStart, i));
        }
        cellText = trimSpacesAndTabs(current.toString());
        current.clear();
      }
      cells.add(cellText);
      cellSources._addStart(
        _mappedStartOf(
          sourceMap,
          sourceBase,
          trimLeadingSpacesAndTabsStart(line, cellBegin, i),
        ),
      );
      if (maxColumns != null && cells.length >= maxColumns) {
        return;
      }
      i++;
      cellSliceStart = i;
      cellBegin = i;
      continue;
    }
    i++;
  }
  if (maxColumns == null || cells.length < maxColumns) {
    final String cellText;
    if (current == null || current.isEmpty) {
      cellText = trimSpacesAndTabsSlice(line, cellSliceStart, end);
    } else {
      if (end > cellSliceStart) {
        current.write(line.substring(cellSliceStart, end));
      }
      cellText = trimSpacesAndTabs(current.toString());
    }
    cells.add(cellText);
    cellSources._addStart(
      _mappedStartOf(
        sourceMap,
        sourceBase,
        trimLeadingSpacesAndTabsStart(line, cellBegin, end),
      ),
    );
  }
}
