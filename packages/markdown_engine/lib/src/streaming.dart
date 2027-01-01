import 'dart:collection';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart';
import 'block_parser.dart';
import 'budgets.dart';
import 'document.dart';
import 'engine.dart';
import 'entities.dart' show replaceGithubControlCharacters;
import 'footnote_citation_order.dart';
import 'frontmatter.dart';
import 'html_fold.dart';
import 'inline_parser.dart';
import 'options.dart';
import 'resolution_log.dart';
import 'security.dart' show foldsFigureContainers;
import 'slugs.dart';
import 'stream_definitions.dart';
import 'stream_text_revisions.dart';
import 'unicode.dart';

/// A footnote citation the main body registered: its key, its position in
/// the citation order, the source offset of its `[`, and the number and
/// occurrence it registered with.
typedef _Citation = ({
  String key,
  int position,
  int offset,
  int number,
  int occurrence,
});

/// What resolving a settled run again on its own reaches: the first
/// settled block from which the tail must parse again (the settled count
/// for the frozen open-list items, a large value for none), whether the
/// run's footnote citations moved, and, when its heading texts changed, the
/// settled heading texts before the change and the run's range in them.
typedef _RunOutcome = ({
  int reach,
  bool citationsMoved,
  List<String>? headingsWere,
  int headingsFrom,
  int headingsTo,
});

final class _PrefixedList<T extends MarkdownBlockNode> extends ListBase<T>
    with PackageUnmodifiableListMixin<T> {
  _PrefixedList(this._prefix, this._prefixLength, this._suffix);

  final List<T> _prefix;
  final int _prefixLength;
  final List<T> _suffix;

  @override
  bool get isEmpty => _prefixLength == 0 && _suffix.isEmpty;

  @override
  bool get isNotEmpty => _prefixLength > 0 || _suffix.isNotEmpty;

  @override
  int get length => _prefixLength + _suffix.length;

  @override
  T operator [](int index) {
    return index < _prefixLength
        ? _prefix[index]
        : _suffix[index - _prefixLength];
  }
}

final Uint8List _streamBlockStarterLut = _buildStreamBlockStarterLut();

Uint8List _buildStreamBlockStarterLut() {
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

/// Disables the settle deferral for HTML container openers, definition
/// lists and HTML containers holding a definition list that
/// `StreamingMarkdownController` applies, so tests can reach the boundary
/// table's open-state fallback, which that deferral otherwise keeps
/// unreachable. Package-internal: the library exports only the controller.
@visibleForTesting
bool debugDisableStreamSettleDeferral = false;

/// Tail parses that `StreamingMarkdownController` ran since the last
/// [debugResetStreamingCounters]: every block parse of the unsettled tail on
/// `append`, `replaceText` and `finish`. Counted only while asserts are
/// enabled, so release and AOT builds do no work for it. Package-internal.
@visibleForTesting
int debugStreamingTailParses = 0;

/// Full-document parses (`MarkdownEngine.parse`) that
/// `StreamingMarkdownController` ran since the last
/// [debugResetStreamingCounters]. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingFullParses = 0;

/// Restarts at the document start that a frontmatter closer caused in
/// `StreamingMarkdownController` since the last
/// [debugResetStreamingCounters]. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingRestarts = 0;

/// The restarts counted by [debugStreamingRestarts] that an `append` ran
/// while a block-budget stop was recorded, so the restart discarded the
/// stop. Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingRestartsAfterStop = 0;

/// Code units the frontmatter closer scan of `StreamingMarkdownController`
/// searched for a line feed since the last [debugResetStreamingCounters].
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingCloserScanUnits = 0;

/// Unterminated last lines of three or more code units that the
/// frontmatter closer watch of `StreamingMarkdownController` read whole for
/// a closer since the last [debugResetStreamingCounters]; text appended to
/// a line that closes the opener is read alone and not counted. Counted
/// only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingCloserLineChecks = 0;

/// Deferred full parses that documents published by
/// `StreamingMarkdownController` while the buffer ended on a line that
/// closes a watched frontmatter opener ran when first read, since the last
/// [debugResetStreamingCounters]. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingDeferredParses = 0;

/// UTF-16 code units reparsed in Phase 1 tail parses (`_parseSeededTail`) of
/// `StreamingMarkdownController` since the last [debugResetStreamingCounters].
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingTailParseUnits = 0;

/// Completed leading `ListItemNode`s frozen into `_openListItems` by
/// `StreamingMarkdownController` since the last [debugResetStreamingCounters].
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingFrozenListItems = 0;

/// Code units the omitted-rest bookkeeping of `StreamingMarkdownController`
/// read after a block-budget stop since the last
/// [debugResetStreamingCounters]: the tail once when the stop is recorded
/// with nothing left out yet, then each chunk appended after the stop. A
/// stream with no stop reads none. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingStopRestUnits = 0;

/// Which of the blocks [controller] publishes stand in for others that a
/// reset or a replaced text took away. It is up to date whenever listeners
/// are notified. Package-internal.
StreamTextRevisions streamTextRevisionsOf(
  StreamingMarkdownController controller,
) => controller._textRevisions;

/// Whether [controller] holds omitted-rest bookkeeping, which exists only
/// while a block-budget stop is recorded. Package-internal.
@visibleForTesting
bool debugHasStopRest(StreamingMarkdownController controller) =>
    controller._stopRest != null;

/// Appends that `StreamingMarkdownController` published through its
/// open-table fast path, which resolves only the table rows the append
/// starts or extends, since the last [debugResetStreamingCounters]. Counted
/// only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingFastTableAppends = 0;

/// Appends that `StreamingMarkdownController` published through its
/// paragraph, block-quote or list-item fast path, which resolves only the
/// tail's one paragraph, since the last [debugResetStreamingCounters].
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingFastInlineAppends = 0;

/// Whether [controller] publishes the full parse of a buffer whose
/// unterminated last line closes a watched frontmatter opener, which holds
/// the frontmatter alone while the controller keeps its settled blocks and
/// frozen list items for the line as text. Package-internal.
@visibleForTesting
bool debugStreamingEndsOnFrontmatterCloser(
  StreamingMarkdownController controller,
) => controller._endsOnFrontmatterCloser;

/// Number of frozen leading `ListItemNode`s held in [controller]'s active
/// open list. Package-internal.
@visibleForTesting
int debugFrozenListItemCount(StreamingMarkdownController controller) =>
    controller._openListItems.length;

/// Discards that `StreamingMarkdownController` made because a definition
/// changed what a settled block or a frozen open-list item read, since the
/// last [debugResetStreamingCounters]: each truncation of the settled blocks
/// at a run a change reaches and cannot be written in place, and each join
/// of the frozen items back into the tail. Counted only while asserts are
/// enabled. Package-internal.
@visibleForTesting
int debugStreamingDefinitionDiscards = 0;

/// Settled runs `StreamingMarkdownController` resolved again on their own
/// because a definition changed what they read, since the last
/// [debugResetStreamingCounters]. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingReresolvedRuns = 0;

/// Code units of the settled runs counted by [debugStreamingReresolvedRuns].
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingReresolveUnits = 0;

/// Runs of [debugStreamingReresolvedRuns] whose resolution read the same
/// values and used the same budgets as before, so their blocks were kept.
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingKeptRuns = 0;

/// Runs of [debugStreamingReresolvedRuns] whose blocks were replaced in
/// place, keeping their block ids. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingReplacedRuns = 0;

/// Footnote bodies `StreamingMarkdownController`'s footnote step resolved
/// rather than kept from an earlier step, since the last
/// [debugResetStreamingCounters]. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingFootnoteBodiesResolved = 0;

/// Definition steps `StreamingMarkdownController` took since the last
/// [debugResetStreamingCounters]: each replacement of its provisional
/// definitions after a tail parse, each footnote section it resolved, each
/// fast path it resolved against its definition tables, and the first copy
/// of its text below the tail. Counted only while asserts are enabled.
/// Package-internal.
@visibleForTesting
int debugStreamingDefinitionSteps = 0;

/// Sets every streaming debug counter to 0.
@visibleForTesting
void debugResetStreamingCounters() {
  debugStreamingDefinitionDiscards = 0;
  debugStreamingReresolvedRuns = 0;
  debugStreamingReresolveUnits = 0;
  debugStreamingKeptRuns = 0;
  debugStreamingReplacedRuns = 0;
  debugStreamingFootnoteBodiesResolved = 0;
  debugStreamingDefinitionSteps = 0;
  debugStreamingTailParses = 0;
  debugStreamingFullParses = 0;
  debugStreamingRestarts = 0;
  debugStreamingRestartsAfterStop = 0;
  debugStreamingCloserScanUnits = 0;
  debugStreamingCloserLineChecks = 0;
  debugStreamingDeferredParses = 0;
  debugStreamingTailParseUnits = 0;
  debugStreamingFrozenListItems = 0;
  debugStreamingStopRestUnits = 0;
  debugStreamingFastTableAppends = 0;
  debugStreamingFastInlineAppends = 0;
}

/// The normalized text [controller] holds: the settled and frozen-item prefix,
/// read from the raw buffer through the controller's own normalization fact as
/// `replaceText` reads it, followed by the unsettled tail and the text
/// appended after a block-budget stop. It equals
/// `normalizeMarkdownSource(controller.buffer)`. Package-internal.
@visibleForTesting
String? debugStreamingNormalizedText(StreamingMarkdownController controller) {
  final String dead = controller._deadChunks.join();
  final int tailOffset = controller._tailOffset;
  if (tailOffset == 0) {
    return '${controller._tail}$dead';
  }
  final String raw = controller.buffer;
  final String source = controller._sawNormalization
      ? normalizeMarkdownSource(raw)
      : raw;
  return '${source.substring(0, tailOffset)}${controller._tail}$dead';
}

/// The code units the strings of [controller]'s settled segments hold:
/// none until a definition change first reads the settled text, and then at
/// most twice the length of the text they hold. Package-internal.
@visibleForTesting
int debugStreamingSettledTextHeld(StreamingMarkdownController controller) {
  int held = 0;
  for (final String segment in controller._segments) {
    held += segment.length;
  }
  return held;
}

/// The logs of what [controller]'s resolutions read from the definition
/// tables: one per settled block, then one per resolution the frozen
/// open-list items froze from, then one per raw block of the last tail
/// parse, each null for a block that read nothing. Package-internal.
@visibleForTesting
List<List<ResolutionLogEntry>?> debugStreamingResolutionLogs(
  StreamingMarkdownController controller,
) => <List<ResolutionLogEntry>?>[
  ...controller._settledLogs,
  for (
    int i = controller._settledLogs.length;
    i < controller._settledBlocks.length;
    i++
  )
    null,
  ...controller._frozenLogs,
  ...controller._tailLogs,
];

/// The budget use of [controller]'s document: the totals the controller
/// keeps for its settled prefix plus the last tail parse's own use, that
/// is, each parser counter at the end of that parse minus the value the
/// counter started at inside the parser. `blocksOpened` counts the blocks
/// `MarkdownBudgets.maxBlocks` limits, `topSlots` the top-level slots the
/// same budget caps, `tokens` the inline tokens `maxTokens` limits (the
/// inline scanner counts the token that crosses the budget, so a document
/// can reach `maxTokens + 1`), and `bytes` the expanded output
/// `maxOutputBytes` limits. After a block-budget stop it reports the
/// stopped parse's figures. When the last parse was a full parse (`finish`
/// through `MarkdownEngine.parse`), it reports that document's totals, with
/// its top-level block count as `topSlots`. Recorded only while asserts are
/// enabled. Package-internal.
@visibleForTesting
({int blocksOpened, int topSlots, int tokens, int bytes})
debugStreamingBudgetUse(StreamingMarkdownController controller) =>
    controller._debugBudgetUse;

/// Whether [controller]'s internal undefined-footnote buckets are completely
/// cleared (`_settledUndefinedFootnotes == null`,
/// `_openListUndefinedFootnotes == null`, and `_activeUndefinedFootnotes` is
/// the canonical empty constant). Package-internal.
@visibleForTesting
bool debugHasClearedUndefinedFootnoteBuckets(
  StreamingMarkdownController controller,
) =>
    controller._settledUndefinedFootnotes == null &&
    controller._openListUndefinedFootnotes == null &&
    identical(
      controller._activeUndefinedFootnotes,
      const <MarkdownFootnoteReference>[],
    );

/// Incremental streaming Markdown parser tailored for token-by-token feeds such
/// as LLM completions, freezing settled top-level blocks and re-parsing only
/// the active trailing slice on each chunk.
///
/// Link reference, footnote and abbreviation definitions do not stop blocks
/// from settling. Each block records the labels it looked up and the values
/// they returned, so a definition that arrives later resolves again only the
/// settled blocks that read its label, and those whose footnote numbers,
/// budget totals or heading slugs the change moves (see
/// [settledPrefixBlockCount]). Every published document equals
/// `MarkdownEngine.parse` of the buffer.
final class StreamingMarkdownController {
  /// Creates a [StreamingMarkdownController].
  StreamingMarkdownController({
    this.engine = const MarkdownEngine(),
    MarkdownOptions? options,
  }) : _options = options,
       _budget = _budgetPrefixFor(options ?? engine.defaultOptions) {
    _currentDocument = createFrozenDocument(
      source: '',
      options: effectiveOptions,
      blocks: emptyFrozenBlockList,
      outline: const <MarkdownOutlineItem>[],
      footnotes: const <FootnoteDefinitionNode>[],
      remoteImageAddresses: const <String>[],
      normalizedSource: '',
      html: '',
      omittedFrom: null,
    );
  }

  static StreamBudgetPrefix _budgetPrefixFor(MarkdownOptions options) {
    final MarkdownBudgets budgets = options.effectiveBudgets;
    return StreamBudgetPrefix(
      maxTokens: budgets.maxTokens,
      maxOutputBytes: budgets.maxOutputBytes,
    );
  }

  static const List<String> _settledIdPrefixes = <String>[
    's0-',
    's1-',
    's2-',
    's3-',
    's4-',
    's5-',
    's6-',
    's7-',
    's8-',
    's9-',
    's10-',
    's11-',
    's12-',
    's13-',
    's14-',
    's15-',
    's16-',
    's17-',
    's18-',
    's19-',
    's20-',
    's21-',
    's22-',
    's23-',
    's24-',
    's25-',
    's26-',
    's27-',
    's28-',
    's29-',
    's30-',
    's31-',
  ];

  /// Engine used for parsing active slices and final reconciliation.
  final MarkdownEngine engine;

  final MarkdownOptions? _options;

  static const int _fastNone = 0;
  static const int _fastPara = 1;
  static const int _fastCode = 2;
  static const int _fastQuote = 3;
  static const int _fastList = 4;
  static const int _fastTable = 5;

  List<String> _rawChunks = <String>[];
  int _rawLength = 0;
  String _tail = '';
  List<MarkdownBlockNode> _settledBlocks = <MarkdownBlockNode>[];
  bool _settledShared = false;
  List<MarkdownBlockNode> _settledSnapshot = emptyFrozenBlockList;
  bool _settledSnapshotDirty = false;
  List<MarkdownBlockNode> _activeBlocks = emptyFrozenBlockList;
  int _safeSettledCount = 0;

  /// Under `resolveHtml`, the fold of the Markdown layer the stream folded
  /// last: the settled blocks, then the tail's. Its run index's snapshots
  /// at the boundaries after the settled blocks are the fold cursor, from
  /// which the next fold goes on. `null` while no block the stream holds
  /// has taken the fold off base.
  HtmlStreamFold? _fold;

  /// Whether [_fold]'s layer is a list of its own, which no published
  /// document reads ([_writeFoldInPlace]).
  bool _foldOwnsLayer = false;

  /// How many leading blocks of [_fold]'s layer are settled blocks the
  /// stream still holds: the cursor stands after them. Lowered when settled
  /// blocks are discarded, so the next fold goes on from the snapshot stored
  /// with the last block kept. A run written in place is written into [_fold]
  /// too and keeps it ([_writeFoldInPlace]).
  int _foldKept = 0;

  /// How many leading Markdown-layer blocks the settled fold-layer nodes
  /// ([_foldSettled]) stand for: each was built from blocks before it, and
  /// [_fold]'s run index maps the boundaries up to it. Lowered when settled
  /// blocks are discarded alone; a run written in place keeps it, its nodes
  /// written over in place too.
  int _foldSettledEnd = 0;

  /// Under `resolveHtml`, between the settle loop and the document of the
  /// same call, the walk the loop read: the settled blocks and the tail's
  /// folded from [_fold], the run at their end still open. The fold of the
  /// published document ends it and becomes [_fold]; `null` outside such a
  /// call, and where the loop had to end the run to read its fold
  /// ([HtmlStreamWalk.endIsKnown]).
  HtmlStreamWalk? _walk;

  /// How many settled blocks the stream held when it made [_walk].
  int _walkSettledLen = 0;

  /// Under `resolveHtml`, the settled fold-layer nodes once a fold found a
  /// run: the settled prefix the controller publishes. `null` while it is
  /// [_settledBlocks] itself, every settled block mapping to itself.
  List<MarkdownBlockNode>? _foldSettled;
  bool _foldSettledShared = false;
  List<MarkdownBlockNode> _foldSettledSnapshot = emptyFrozenBlockList;
  bool _foldSettledDirty = false;

  /// Incremental slug state for headings in [_foldSettled], collecting each
  /// settled fold block's heading texts at most once up to
  /// [_foldSettledSlugsUpTo].
  HeadingSlugGenerator? _foldSettledSlugs;
  int _foldSettledSlugsUpTo = 0;

  /// The fold-layer nodes after the settled prefix in the document the
  /// controller last published from a fold, or `null` when they are
  /// [_publishedActive].
  List<MarkdownBlockNode>? _publishedFoldActive;

  /// The next id a fold of the stream gives a node a run adds.
  int _foldNextId = 0;

  /// The settled prefix (`settledPrefixBlockCount`) of the document the
  /// controller last published.
  int _publishedSettledCount = 0;

  /// Whether the current call removed a settled block below
  /// [_publishedSettledCount]. Set only by [_resetSettledBlocks] and
  /// [_truncateSettledBlocks]; [_notifyListeners] publishes the discard
  /// and clears it.
  bool _discardPending = false;

  /// Whether listeners are being told of a discard: the settled getters
  /// then report no settled blocks.
  bool _signalPhase = false;
  int _settledBlocksOffset = 0;
  int _settledBlocksLine = 1;
  bool _settledBlocksAfterBlank = true;

  /// Frozen leading items of an active top-level [ListNode], strictly
  /// append-only while shared with `_PrefixedList<ListItemNode>` snapshots.
  List<ListItemNode> _openListItems = <ListItemNode>[];
  bool _openListShared = false;
  List<ListItemNode> _openListTailItems = const <ListItemNode>[];
  bool _openListTailTight = true;
  String _openListLastTailBlockId = '';
  String _openListBlockId = '';
  bool _openListOrdered = false;
  int _openListStart = 1;
  String _openListDelimiter = '-';
  int _openListSpanStartOffset = 0;
  int _openListSpanStartLine = 1;
  int _openListHeadingsBefore = 0;
  bool _openListPrefixTight = true;
  int _openListTailOffset = 0;
  int _openListTailLine = 1;
  int _openListBlocksBefore = 0;

  /// The inline tokens the frozen open-list items used themselves, counted
  /// after every settled block's.
  int _frozenTokens = 0;

  /// The expanded bytes the frozen open-list items used themselves, counted
  /// after every settled block's.
  int _frozenBytes = 0;

  /// Undefined footnote references in settled blocks `[0, _settledBlocksOffset)`
  /// (`null` when empty).
  List<MarkdownFootnoteReference>? _settledUndefinedFootnotes;

  /// Undefined footnote references in frozen open-list items
  /// `[_settledBlocksOffset, _openListTailOffset)` (`null` when empty).
  List<MarkdownFootnoteReference>? _openListUndefinedFootnotes;

  /// Undefined footnote references in the active tail `[_tailOffset, ...)`.
  List<MarkdownFootnoteReference> _activeUndefinedFootnotes =
      const <MarkdownFootnoteReference>[];

  @pragma('vm:prefer-inline')
  int get _tailOffset =>
      _openListItems.isNotEmpty ? _openListTailOffset : _settledBlocksOffset;

  /// Whether the buffer ends on an unterminated line that closes the
  /// watched frontmatter opener ([_fmClosesFrom]). A full parse reads that
  /// line as the closer, so the whole buffer before it is frontmatter and
  /// the document has no body, while the parsing state the controller keeps
  /// reads the line as text, which it is again once more text makes it no
  /// closer. Meanwhile the controller publishes the full parse, deferred
  /// ([_publishFrontmatterCloserDocument]), and reports no settled block.
  @pragma('vm:prefer-inline')
  bool get _endsOnFrontmatterCloser =>
      _fmCheckFrom >= 0 && _fmClosesFrom == _fmCheckFrom;

  @pragma('vm:prefer-inline')
  int get _tailLine =>
      _openListItems.isNotEmpty ? _openListTailLine : _settledBlocksLine;

  @pragma('vm:prefer-inline')
  bool get _tailAfterBlank =>
      _openListItems.isEmpty && _settledBlocksAfterBlank;

  int _tailGroupId = 0;
  String _tailIdPrefix = '';
  MarkdownFrontmatter? _frontmatter;

  /// While the controller keeps blocks that a parse from the document start
  /// settled on a frontmatter opener no line has closed, the normalized
  /// offset of the first line not yet checked for a closer; -1 otherwise.
  /// That parse rejected every line before it. A closer makes everything
  /// from the document start through it frontmatter, so a terminated
  /// closer discards the kept state and parses again from the document
  /// start, and while the buffer ends on an unterminated one the full parse
  /// is published over the kept state ([_endsOnFrontmatterCloser]).
  int _fmCheckFrom = -1;

  /// The opener character (`frontmatterOpenerChar`) while [_fmCheckFrom]
  /// is set.
  int _fmOpenerChar = 0;

  /// The value of [_fmCheckFrom] whose unterminated line was read and found
  /// never to close the watched opener ([FrontmatterLastLine.neverCloses]);
  /// -1 otherwise. The line is not read again. Cleared wherever the watch
  /// is armed, since the text at an offset may differ then.
  int _fmNeverClosesFrom = -1;

  /// The value of [_fmCheckFrom] whose unterminated line, the buffer's last,
  /// closes the watched opener ([FrontmatterLastLine.closes]); -1
  /// otherwise. Text appended to that line is read alone
  /// ([readFrontmatterCloserLineGrowth]). Cleared wherever the watch is
  /// armed.
  int _fmClosesFrom = -1;

  /// While a block-budget stop is recorded and [_fmCheckFrom] lies in the
  /// text appended after it, the index in [_deadChunks] of the chunk that
  /// holds [_fmCheckFrom], and that chunk's normalized offset; -1 while
  /// [_fmCheckFrom] lies in the tail.
  int _fmDeadChunk = -1;
  int _fmDeadChunkStart = 0;

  /// The normalized offset of the line where the last tail parse stopped
  /// opening blocks at the block budget, when that line is terminated; -1
  /// while no stop is recorded.
  ///
  /// No later text changes a full parse before a terminated stop line, so
  /// while it is set an `append` parses nothing: it adds its normalized
  /// chunk to [_deadChunks] and publishes the stopped blocks with the new
  /// source. A frontmatter closer, `replaceText`, `reset` and `finish`
  /// clear it.
  int _stopOffset = -1;

  /// The normalized text appended after the recorded stop, one entry per
  /// `append`, kept apart from the tail so an `append` copies nothing.
  List<String> _deadChunks = <String>[];
  int _deadLength = 0;

  /// While a stop is recorded, what the published omitted rest reads from
  /// the text after it; null otherwise, so a stream with no stop keeps
  /// none of it.
  _StopRest? _stopRest;

  /// Where the omitted rest the last tail parse of `append` or
  /// `replaceText` reported starts (its normalized offset, -1 when that
  /// parse left nothing out, and its line), and the line of the tail's
  /// last character, which ends it. The tail parse's block parser is
  /// seeded at the tail's offset and line, so these are document
  /// coordinates. A publish reads them only after such a parse.
  int _tailRestOffset = -1;
  int _tailRestLine = 0;
  int _tailRestEndLine = 0;

  static const int _metaStride = 6;
  static const int _metaBlocksOpened = 0;
  static const int _metaTopSlots = 1;
  static const int _metaOffsetBefore = 2;
  static const int _metaLineBefore = 3;
  static const int _metaHeadingsBefore = 4;
  static const int _metaFlags = 5;
  static const int _flagAfterBlankBefore = 1;
  static const int _flagReopenableAtEnd = 2;
  static const int _flagCutBefore = 4;
  static const int _flagUnlogged = 8;

  /// Per-settled-block budget and rollback metadata (`6` integers per settled
  /// block in settled order): `blocksOpened`, `topSlots`, `offsetBefore`,
  /// `lineBefore`, `headingsBefore`, and `flags` (bit 0 `afterBlankBefore`,
  /// bit 1 `reopenableAtEnd`, bit 2 `cutBefore`: a final cut lies before the
  /// block, so it starts a settled run; bit 3 `unlogged`: its reads are not
  /// one resolution's, as in a list frozen items settled into). The inline
  /// token and expanded-byte totals are [_budget]'s. Truncated automatically
  /// with `_settledBlocks`.
  Int32List _settledMeta = Int32List(_metaStride * 64);

  /// Each settled block's own inline token and expanded-byte use, the
  /// totals before any settled block, and the settled blocks whose
  /// resolution refused an expansion or stopped on tokens, in step with
  /// [_settledBlocks].
  final StreamBudgetPrefix _budget;

  /// Whether the resolution of the open list some frozen items froze from
  /// refused an expansion or stopped on tokens.
  bool _frozenRefused = false;

  /// Scratch per-candidate cut flags and `(cutOffset, cutLine)` coordinates
  /// reused across `_settleLeadingTailBlocks` scans.
  Uint8List _cutFlags = Uint8List(64);
  Int32List _cutCoords = Int32List(128);

  /// See [debugStreamingBudgetUse]; written only while asserts are enabled.
  ({int blocksOpened, int topSlots, int tokens, int bytes}) _debugBudgetUse = (
    blocksOpened: 0,
    topSlots: 0,
    tokens: 0,
    bytes: 0,
  );
  bool _isFinished = false;

  /// Every link, footnote and abbreviation definition the stream holds, in
  /// a settled layer below the tail and the provisional layer the last
  /// tail parse reported, and the answer for each label.
  final StreamDefinitionTable _definitions = StreamDefinitionTable();

  /// The labels each settled block, by index, and each group of frozen
  /// open-list items (from [_frozenUnit] on, one unit per append that froze
  /// items) read when they resolved, and the blocks whose text
  /// differs from their source. A settled block's reads are recorded at the
  /// first block its raw block resolved into.
  final StreamDependencyIndex _readers = StreamDependencyIndex();

  /// The log of each settled block's resolution, by index: the log of the
  /// raw block it is the first block of, or null for a block that read
  /// nothing or that resolved from the raw block of the block before it.
  /// It ends after the last block that read something, so a stream whose
  /// blocks read nothing keeps it empty; a block past its end read nothing.
  /// Truncated with `_settledBlocks`.
  final List<List<ResolutionLogEntry>?> _settledLogs =
      <List<ResolutionLogEntry>?>[];

  /// The records of the last resolution of a settled run on its own
  /// ([_resolveRunAgain]), as [_tailRecords] holds the tail's.
  Int32List _sliceRecords = Int32List(0);

  /// The first unit [_readers] names frozen open-list items by: past every
  /// settled block index.
  static const int _frozenUnit = 0x3FFFFFFF;

  /// The frozen item groups [_readers] holds a unit for.
  int _frozenGroups = 0;

  /// The footnote citations of the main body: the settled blocks', the
  /// frozen items' and the tail's, which number every citation.
  final FootnoteCitationOrder _citations = FootnoteCitationOrder();

  /// The citations [_citations] holds for the settled blocks, the frozen
  /// items and the tail, each with the source offset of its `[`.
  List<_Citation> _settledCitations = <_Citation>[];
  List<_Citation> _frozenCitations = <_Citation>[];
  List<_Citation> _tailCitations = <_Citation>[];

  /// The logs of the resolutions the frozen items froze from that read a
  /// label, and whether any of them holds text that differs from its
  /// source.
  List<List<ResolutionLogEntry>?> _frozenLogs = <List<ResolutionLogEntry>?>[];
  bool _frozenDecoded = false;

  /// The logs and use of the last resolution of the tail, one entry per raw
  /// block of its Phase 1 ([ReusableBlockInlineResolver.lastLogs]).
  List<List<ResolutionLogEntry>?> _tailLogs =
      const <List<ResolutionLogEntry>?>[];
  Int32List _tailUse = _noTailUse;

  /// Whether a unit of the last resolution of the tail read a label or
  /// noted a flag ([ReusableBlockInlineResolver.lastUnitsNoted]): while it
  /// is `false`, every unit's log is null and its flags are clear.
  bool _tailNoted = false;

  static final Int32List _noTailUse = Int32List(0);

  /// The normalized text below [_settledBlocksOffset] once
  /// [_segmentsKept]: one segment per settle (two when the settle took
  /// frozen open-list items), each starting at the offset of the same index
  /// in [_segmentStarts] and holding the number of code units of the same
  /// index in [_segmentLengths] from the start of its string.
  ///
  /// A settle that leaves no more text in the tail than it settles keeps
  /// the tail parse's string whole as its segment instead of copying the
  /// settled part, so a segment's string is at most twice its length;
  /// [_segmentText] gives the segment alone.
  final List<String> _segments = <String>[];
  final List<int> _segmentStarts = <int>[];
  final List<int> _segmentLengths = <int>[];

  /// Whether [_segments] and [_frozenPieces] hold the text below
  /// [_tailOffset]. That text is read when a definition change resolves
  /// settled output again, and rarely otherwise, so a stream keeps none of
  /// it until the first read ([_keepSegments]), and a stream that never
  /// reads it copies none of its text.
  bool _segmentsKept = false;

  /// Makes [_segments] and [_frozenPieces] hold the text below
  /// [_tailOffset]: the first call since the stream started fills one
  /// settled segment and the frozen items' piece from the normalized
  /// buffer, and each settle and freeze after it adds its own.
  void _keepSegments() {
    if (_segmentsKept) {
      return;
    }
    assert(() {
      debugStreamingDefinitionSteps++;
      return true;
    }());
    _segmentsKept = true;
    assert(
      _segments.isEmpty && _frozenPieces.isEmpty,
      'text kept before the first read',
    );
    final int end = _settledBlocksOffset;
    final int frozenEnd = _openListItems.isEmpty ? end : _openListTailOffset;
    if (frozenEnd == 0) {
      return;
    }
    final String text = _normalizedBuffer();
    if (end > 0) {
      _addSegment(0, text.substring(0, end), end);
    }
    if (frozenEnd > end) {
      _frozenPieces = <String>[text.substring(end, frozenEnd)];
    }
  }

  /// Adds the settled segment of [length] code units of [text] from its
  /// start, which starts at [start].
  void _addSegment(int start, String text, int length) {
    assert(length > 0 && length <= text.length);
    assert(
      _segmentStarts.isEmpty ||
          _segmentStarts.last + _segmentLengths.last == start,
      'settled segments are contiguous',
    );
    _segmentStarts.add(start);
    _segments.add(text);
    _segmentLengths.add(length);
  }

  /// The text of settled segment [s] alone, its string cut to its length
  /// when it holds more.
  String _segmentText(int s) {
    final String text = _segments[s];
    final int length = _segmentLengths[s];
    if (text.length == length) {
      return text;
    }
    return _segments[s] = text.substring(0, length);
  }

  /// The normalized text of the frozen open-list items, from
  /// [_settledBlocksOffset] to [_openListTailOffset], once [_segmentsKept]:
  /// one piece per append that froze items, joined when read
  /// ([_frozenText]).
  List<String> _frozenPieces = <String>[];

  /// [_frozenPieces] joined, kept from this first read on.
  String get _frozenText {
    _keepSegments();
    final List<String> pieces = _frozenPieces;
    if (pieces.isEmpty) {
      return '';
    }
    if (pieces.length > 1) {
      final String joined = pieces.join();
      _frozenPieces = <String>[joined];
      return joined;
    }
    return pieces[0];
  }

  /// The lowest offset at which the text may differ from the text the last
  /// tail parse read, which the definition table judges footnote bodies by.
  int _textChangedFrom = 0;

  StreamTextRevisions _textRevisions = StreamTextRevisions.initial;

  /// How often appended text could give the blocks before it another reading:
  /// by a changed definition, or by closing frontmatter above them. A snapshot
  /// records it ([documentExtends]).
  int _resolution = 0;

  /// [_textChangedFrom] while no text changed since the last tail parse.
  static const int _noTextChange = 0x7FFFFFFF;

  /// The inline tokens and expanded bytes the main body used after the last
  /// resolution of the tail, which the footnote bodies count from.
  int _mainTokens = 0;
  int _mainBytes = 0;

  /// The footnote section and definitions the last publish resolved, and
  /// what they were resolved from ([_footnoteInputs]); null while the
  /// stream defines no footnote.
  FootnoteSectionResult? _footnoteResult;
  Object? _footnoteInputs;

  /// The footnote bodies the last footnote step resolved, which the next
  /// one reuses where nothing they show changed.
  final FootnoteBodyCache _footnoteBodies = FootnoteBodyCache();

  /// [_activeBlocks] followed by the footnote section, as published.
  List<MarkdownBlockNode> _publishedActive = emptyFrozenBlockList;

  /// Whether the raw buffer differs from its normalized text. A fact about
  /// the raw buffer: written only where the raw buffer is written.
  bool _sawNormalization = false;
  int _fastTailKind = _fastNone;
  int _fastParaRawStart = 0;
  int _fastCodeBodyStart = 0;
  int _fastCodeFenceChar = 0;
  bool _fastCodeEndedWithNl = false;
  int _fastTableLastLineStart = 0;
  bool _fastTableEndedWithNl = false;
  List<String> _settledHeadingTexts = _newSettledHeadingTexts();

  /// A fresh settled-heading list, registered with [settledSlugBaseMemo] so
  /// every slug batch seeded with it slugifies each settled heading once.
  /// The list is only ever appended to.
  static List<String> _newSettledHeadingTexts() {
    final List<String> texts = <String>[];
    settledSlugBaseMemo[texts] = <String?>[];
    return texts;
  }

  final List<void Function()> _listeners = <void Function()>[];
  bool _isDisposed = false;
  late MarkdownDocument _currentDocument;
  ReusableBlockInlineResolver? _reusableBlockResolver;
  ReusableNormalizedBlockParser? _reusableBlockParser;

  /// Effective [MarkdownOptions] used by this controller.
  MarkdownOptions get effectiveOptions => _options ?? engine.defaultOptions;

  ReusableBlockInlineResolver get _blockInlineResolver =>
      _reusableBlockResolver ??= ReusableBlockInlineResolver(effectiveOptions)
        ..recording = true;

  /// The parser and resolver of a settled run resolved again on its own,
  /// apart from the tail's, whose last results the settle reads.
  ReusableBlockInlineResolver get _sliceInlineResolver =>
      _reusableSliceResolver ??= ReusableBlockInlineResolver(effectiveOptions)
        ..recording = true;
  ReusableBlockInlineResolver? _reusableSliceResolver;

  ReusableNormalizedBlockParser get _sliceParser =>
      _reusableSliceParser ??= ReusableNormalizedBlockParser(effectiveOptions)
        ..streamRecording = true
        ..logAbbreviations = true;
  ReusableNormalizedBlockParser? _reusableSliceParser;

  ReusableNormalizedBlockParser get _blockParser =>
      _reusableBlockParser ??= ReusableNormalizedBlockParser(effectiveOptions)
        ..streamRecording = true
        ..logAbbreviations = true;

  // The boundary table of the settled prefix. Each tail parse records
  // resumable boundaries with the block parser's own rule, its budget
  // counters seeded from [_settledMeta] and open-list item seeds, so its
  // records hold blocks-, tokens- and bytes-before counts from the document
  // start; the controller copies the records the settled blocks decide, with
  // block indexes rebased onto the settled prefix.

  /// Boundary records of the settled prefix, [boundaryRecordStride] integers
  /// each, the first [_tbN] in use.
  Int32List _tb = Int32List(boundaryRecordStride * 64);
  int _tbN = 0;

  /// Whether a settled run was resolved again in place since [_tb] was
  /// last emptied, which can move the budget totals before the blocks
  /// after it that records taken earlier carry ([_tbWriteBudgetTotals]).
  bool _tbTotalsMoved = false;

  /// Whether the settled prefix's table is exact. Once cleared, it stays
  /// cleared until `_clearParsingState`, and [finish] attaches no table.
  bool _tbValid = true;

  /// Whether [replaceText] ran since the raw buffer was last emptied. A
  /// fact about the raw buffer's history, not about the parse, so clearing
  /// the parsing state keeps it, and while it is set the settled prefix's
  /// table stays invalid.
  bool _tbReplaced = false;

  /// The line start up to which the settled records decide every line; the
  /// next tail parse records only past it, or from the document start while
  /// negative.
  int _tbHorizon = -1;

  /// The last tail parse's record of each top-level block of its result,
  /// [streamBlockRecordStride] integers per block in result order, which
  /// `ReusableBlockInlineResolver.parseStreaming` writes: the inline tokens
  /// and expanded bytes used after the block, the blocks opened through and
  /// the top-level slots used by the raw block it resolved from, and that
  /// raw block's index. A raw block that splits under `resolveHtml`
  /// resolves into several blocks, so every reader of a tail block's budget
  /// use reads it here by the block's index in the result.
  Int32List _tailRecords = Int32List(64 * streamBlockRecordStride);

  /// Slot [slot] of the record of block [block] of the last tail parse's
  /// result.
  @pragma('vm:prefer-inline')
  int _tailRecord(int block, int slot) =>
      _tailRecords[streamBlockRecordStride * block + slot];

  /// Whether block [block] of the last tail parse's result of [count]
  /// blocks is the last one its raw block resolved into: only there does a
  /// cut leave the raw block whole, and do the settled totals add up to
  /// what the raw blocks before the cut used.
  @pragma('vm:prefer-inline')
  bool _tailBlockEndsRawBlock(int block, int count) =>
      block + 1 == count ||
      _tailRecord(block, streamRawBlockSlot) !=
          _tailRecord(block + 1, streamRawBlockSlot);

  /// Stores the settled metadata of tail block [block], just added to
  /// [_settledBlocks], from its record.
  @pragma('vm:prefer-inline')
  void _storeTailBlockMeta(
    int block, {
    required bool refused,
    required int offsetBefore,
    required int lineBefore,
    required int headingsBefore,
    required bool afterBlankBefore,
    required bool reopenableAtEnd,
    required bool cutBefore,
  }) {
    _storeSettledMeta(
      blocksOpened: _tailRecord(block, streamBlocksOpenedSlot),
      ownTopSlots: _tailRecord(block, streamTopSlotsSlot),
      tokens: _tailRecord(block, streamTokensAfterSlot),
      bytes: _tailRecord(block, streamBytesAfterSlot),
      refused: refused,
      offsetBefore: offsetBefore,
      lineBefore: lineBefore,
      headingsBefore: headingsBefore,
      afterBlankBefore: afterBlankBefore,
      reopenableAtEnd: reopenableAtEnd,
      cutBefore: cutBefore,
    );
  }

  void _tbReset() {
    _tbN = 0;
    _tbTotalsMoved = false;
    _tbValid = !_tbReplaced;
    _tbHorizon = -1;
  }

  /// Appends [phase1]'s records with offsets up to [limit] (all of them when
  /// [limit] is negative), their block indexes rebased onto the
  /// [settledBase] blocks settled before the tail.
  void _tbTake(Phase1Result phase1, int limit, int settledBase) {
    final Int32List? rec = phase1.boundaryRecords;
    final int count = phase1.boundaryRecordCount;
    if (rec == null) {
      return;
    }
    for (int q = 0; q < count; q++) {
      final int src = q * boundaryRecordStride;
      final int off = rec[src];
      if (limit >= 0 && off > limit) {
        break;
      }
      final int dst = _tbN * boundaryRecordStride;
      if (dst + boundaryRecordStride > _tb.length) {
        _tb = Int32List(_tb.length * 2)..setRange(0, dst, _tb);
      }
      _tb[dst] = off;
      _tb[dst + 1] = rec[src + 1];
      _tb[dst + 2] = rec[src + 2] + settledBase;
      _tb[dst + 3] = rec[src + 3];
      _tb[dst + 4] = rec[src + 4];
      _tb[dst + 5] = rec[src + 5];
      _tbN++;
    }
  }

  /// Single owner of the `0` or `1` leading [FrontmatterNode] slot count in
  /// [blocks] parsed from [parseStartOff].
  @pragma('vm:prefer-inline')
  static int _frontmatterBlockCount(
    int parseStartOff,
    List<MarkdownBlockNode> blocks,
  ) {
    return parseStartOff == 0 &&
            blocks.isNotEmpty &&
            blocks[0] is FrontmatterNode
        ? 1
        : 0;
  }

  /// Whether the top-level blocks of the last tail parse that built a block
  /// map one-to-one onto [blocks] (parsed from [parseStartOff]), no
  /// post-pass opened blocks after its last close, and it hit no state the
  /// table cannot carry; clears [_tbValid] otherwise. A paragraph of
  /// definitions only builds no block and holds no record a block index
  /// names, as in a full parse.
  bool _tbCheck(
    Phase1Result phase1,
    Phase2Result phase2,
    List<MarkdownBlockNode> blocks,
    int parseStartOff,
  ) {
    final ReusableNormalizedBlockParser bp = _blockParser;
    final int roots = bp.lastRootChildCount;
    final int fm = _frontmatterBlockCount(parseStartOff, blocks);
    if (bp.lastHadUnclosedFrontmatter ||
        phase1.budgetExceeded ||
        phase2.budgetTruncated ||
        bp.lastTopCloseCount != roots ||
        bp.lastBuiltRootCount + fm != blocks.length ||
        (roots > 0 &&
            bp.lastTopCloseLog![2 * (roots - 1)] != phase1.totalBlockCount)) {
      _tbValid = false;
    }
    return _tbValid;
  }

  /// Takes the records the first [k] settled blocks decide, up to [horizon].
  void _tbSettle(
    int parseStartOff,
    List<MarkdownBlockNode> tailBlocks,
    int k,
    int horizon,
    int settledBase,
    Phase1Result phase1,
    Phase2Result phase2,
  ) {
    if (!_tbCheck(phase1, phase2, tailBlocks, parseStartOff)) {
      return;
    }
    if (k > 0 &&
        (_blockParser.lastBlockLeavesContainerOpen(
              _tailRecord(k - 1, streamRawBlockSlot),
            ) ||
            _foldStopsAt(_settledBlocks.length))) {
      // A definition list or HTML container is still open after the last
      // settled block, so the next tail parse cannot start from the idle
      // state a full parse has there; under `resolveHtml` the fold owns
      // HTML containers, and the fold could not go on from there. The
      // settle deferral for HTML container openers and definition lists
      // keeps this unreachable; this check backs it up.
      _tbValid = false;
      return;
    }
    _tbTake(phase1, horizon, settledBase);
    _tbHorizon = horizon;
  }

  /// The settled-prefix budget total [field] ([_metaBlocksOpened] or
  /// [_metaTopSlots]) after the first [count] settled blocks: the entry of
  /// block `count - 1`, or `0` when [count] is `0`.
  @pragma('vm:prefer-inline')
  int _totalAfter(int count, int field) =>
      count == 0 ? 0 : _settledMeta[_metaStride * (count - 1) + field];

  /// The inline tokens the first [count] settled blocks used.
  int _tokensBefore(int count) {
    assert(count <= _budget.length, 'settled blocks the budget does not hold');
    return _budget.tokensBefore(count);
  }

  /// The expanded bytes the first [count] settled blocks used.
  int _bytesBefore(int count) {
    assert(count <= _budget.length, 'settled blocks the budget does not hold');
    return _budget.bytesBefore(count);
  }

  /// The inline tokens the settled blocks and the frozen open-list items
  /// used: what the tail counts from.
  @pragma('vm:prefer-inline')
  int get _tokensBeforeTail {
    assert(
      _settledBlocks.length == _budget.length,
      'the budget is not in step',
    );
    return _budget.totalTokens + _frozenTokens;
  }

  /// The expanded bytes the settled blocks and the frozen open-list items
  /// used: what the tail counts from.
  @pragma('vm:prefer-inline')
  int get _bytesBeforeTail {
    assert(
      _settledBlocks.length == _budget.length,
      'the budget is not in step',
    );
    return _budget.totalBytes + _frozenBytes;
  }

  @pragma('vm:prefer-inline')
  bool _isReopenableAtEnd(int index) =>
      (_settledMeta[_metaStride * index + _metaFlags] & _flagReopenableAtEnd) !=
      0;

  /// Writes the per-settled-block budget and rollback metadata for the last
  /// block added to [_settledBlocks], whose resolution left the inline token
  /// and expanded-byte totals at [tokens] and [bytes] and, when [refused],
  /// refused an expansion or stopped on tokens.
  void _storeSettledMeta({
    required int blocksOpened,
    required int ownTopSlots,
    required int tokens,
    required int bytes,
    required bool refused,
    required int offsetBefore,
    required int lineBefore,
    required int headingsBefore,
    required bool afterBlankBefore,
    required bool reopenableAtEnd,
    required bool cutBefore,
  }) {
    final int index = _settledBlocks.length - 1;
    final int at = _metaStride * index;
    if (at + _metaStride > _settledMeta.length) {
      _settledMeta = Int32List(_settledMeta.length * 2)
        ..setRange(0, at, _settledMeta);
    }
    _settledMeta[at + _metaBlocksOpened] = blocksOpened;
    _settledMeta[at + _metaTopSlots] =
        _totalAfter(index, _metaTopSlots) + ownTopSlots;
    assert(_budget.length == index, 'the budget is not in step');
    _budget.add(
      tokens - _budget.totalTokens,
      bytes - _budget.totalBytes,
      refused: refused,
    );
    _settledMeta[at + _metaOffsetBefore] = offsetBefore;
    _settledMeta[at + _metaLineBefore] = lineBefore;
    _settledMeta[at + _metaHeadingsBefore] = headingsBefore;
    _settledMeta[at + _metaFlags] =
        (afterBlankBefore ? _flagAfterBlankBefore : 0) |
        (reopenableAtEnd ? _flagReopenableAtEnd : 0) |
        (cutBefore ? _flagCutBefore : 0);
  }

  /// Whether the raw buffer ends with a carriage return. Normalization has
  /// already written it to the tail as a line feed, so a line feed that
  /// starts the next chunk completes that CR LF pair and adds no line.
  bool get _rawEndsWithCr {
    final List<String> chunks = _rawChunks;
    if (chunks.isEmpty) {
      return false;
    }
    final String last = chunks[chunks.length - 1];
    return last.codeUnitAt(last.length - 1) == 0x0D;
  }

  /// Raw accumulated Markdown source text received so far.
  String get buffer {
    if (_rawChunks.isEmpty) {
      return '';
    }
    if (_rawChunks.length == 1) {
      return _rawChunks[0];
    }
    return _rawChunks.join();
  }

  /// Current incremental [MarkdownDocument] snapshot.
  MarkdownDocument get currentDocument => _currentDocument;

  /// Alias for [currentDocument].
  MarkdownDocument get document => _currentDocument;

  /// Frozen top-level blocks already finalized earlier in the stream.
  ///
  /// They stay frozen until the controller discards them (see
  /// [settledPrefixBlockCount] for when it does). Empty during the
  /// notification that publishes a discard of settled blocks, and while the
  /// document holds frontmatter closed by the buffer's unterminated last
  /// line.
  List<MarkdownBlockNode> get settledBlocks =>
      _signalPhase || _endsOnFrontmatterCloser
      ? emptyFrozenBlockList
      : (_foldSettled == null ? _settledBlocksView() : _foldSettledView());

  /// Trailing active blocks currently open/re-parsed on new chunks.
  ///
  /// Every block of the document during the notification that publishes a
  /// discard of settled blocks (see [settledPrefixBlockCount]), and while
  /// the document holds frontmatter closed by the buffer's unterminated last
  /// line.
  List<MarkdownBlockNode> get activeBlocks =>
      _signalPhase || _endsOnFrontmatterCloser
      ? rawDocumentBlocks(_currentDocument)
      : (_foldSettled == null
            ? _publishedActive
            : (_publishedFoldActive ?? _publishedActive));

  /// Count of settled top-level blocks currently frozen.
  ///
  /// 0 during the notification that publishes a discard of settled blocks
  /// (see [settledPrefixBlockCount]), and while the document holds
  /// frontmatter closed by the buffer's unterminated last line.
  int get settledBlockCount =>
      _signalPhase || _endsOnFrontmatterCloser ? 0 : _settledFoldCount;

  /// How many settled top-level blocks the published document holds: under
  /// `resolveHtml` counted in fold-layer nodes, so a run's node counts once
  /// whatever number of Markdown blocks it holds.
  int get _settledFoldCount => _foldSettled?.length ?? _settledBlocks.length;

  /// Exact prefix length of `currentDocument.blocks` whose block objects are
  /// frozen and identical by reference across subsequent active-tail chunks,
  /// until the controller discards them.
  ///
  /// Returns `0` when no blocks have settled yet. When positive,
  /// `0 <= settledPrefixBlockCount <=
  /// currentDocument.blocks.length`, every index `0 <= i < settledPrefixBlockCount`
  /// satisfies `identical(currentDocument.blocks[i], settledBlocks[i])`
  /// (inclusive of any leading [FrontmatterNode] when `options.frontmatter` is
  /// enabled), and `currentDocument.blocks.sublist(settledPrefixBlockCount)`
  /// matches `activeBlocks`. After [finish] completes without a subsequent
  /// [append], [replaceText], or [reset], this equals
  /// `currentDocument.blocks.length`.
  ///
  /// Under `MarkdownOptions.resolveHtml` the prefix counts the blocks of
  /// `currentDocument`, the fold layer, where one block can stand for many
  /// Markdown blocks: a block that an open container, heading, list, removed
  /// element or anchored inline element can still change, that the unsettled
  /// footnote section touches, or that inline content left pending can still
  /// join, settles once the input that finalizes it has settled.
  ///
  /// The controller discards settled blocks only on [reset], on
  /// [replaceText] (with or without a retained prefix, including a trailing
  /// settled block that can reopen at its end — a list, an indented code
  /// block, or an open-ended block settled without a blank line after it —
  /// that it parses again), on the first [append] after [finish], on a
  /// repeated [finish], when a link, footnote or abbreviation definition that
  /// arrives later changes what a settled block read, and when a
  /// frontmatter opener closes after blocks settled, after leading list
  /// items froze, or
  /// after a block-budget stop: a terminated closer line restarts the stream
  /// at the document start, once per opener, and while the buffer's
  /// unterminated last line closes the opener the document holds the
  /// frontmatter alone and the count is `0`, until more text makes that line
  /// no closer and the blocks it kept settle again. Every discard of
  /// published settled blocks, including
  /// a truncation at the end that the same call parses again, is first
  /// published as its own notification with a count of `0`, during which
  /// [settledBlockCount] is `0`, [settledBlocks] is empty and [activeBlocks]
  /// holds every block of the call's final document; listeners are then
  /// notified again with the real count. A call whose one notification
  /// already carries a count of `0` ([reset], and a discard that leaves
  /// nothing settled) notifies once, and
  /// so does a call that discards no published settled block. Block IDs
  /// are reissued after the discard and may name different blocks. A consumer
  /// that caches per-index state for settled blocks resets it on every
  /// notification whose count is `0` or smaller than the count it cached,
  /// before any other early exit.
  ///
  /// A definition that changes what a settled block read resolves the
  /// settled run holding it again, and so does a footnote citation whose
  /// number or occurrence such a change moved, or a heading slug such a
  /// change moved. When the run's output is unchanged its blocks stay, and
  /// nothing is announced. When its blocks keep their kinds and spans they
  /// are replaced in place, keeping their block IDs, nested ones included,
  /// and a block whose content is unchanged keeps its `contentIdentity`;
  /// the replacement of a published block is announced through the same
  /// pair of notifications. Otherwise the blocks are parsed again as above,
  /// and so are the blocks from the first one a change of a run's inline
  /// token or expanded-byte use can change on: after a rise, the first whose
  /// total reaches a limit; after a fall, the first that refused an
  /// expansion or stopped on tokens.
  ///
  /// Frozen leading [ListItemNode]s inside an active top-level [ListNode] keep
  /// their identity across appends while that list stays active, are not part
  /// of [settledPrefixBlockCount], and may be replaced without a separate
  /// signal on any discard route, including a definition that arrives later;
  /// consumers detect replaced items by identity ([identical]).
  int get settledPrefixBlockCount => _signalPhase ? 0 : _settledPrefixCount();

  int _settledPrefixCount() {
    if (_endsOnFrontmatterCloser) {
      return 0;
    }
    final int docLen = rawDocumentBlocks(_currentDocument).length;
    final int settled = _settledFoldCount;
    return settled <= docLen ? settled : docLen;
  }

  /// Whether [finish] has been called without a subsequent [reset].
  bool get isFinished => _isFinished;

  /// Rendered HTML for the current document state.
  String get html => _currentDocument.toHtml();

  /// Registers a callback notified whenever [append], [replaceText], [finish],
  /// or [reset] updates the controller state.
  void addListener(void Function() listener) {
    if (_isDisposed) {
      return;
    }
    _listeners.add(listener);
  }

  /// Removes a registered [listener].
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  /// Releases registered listeners.
  void dispose() {
    _isDisposed = true;
    _listeners.clear();
  }

  /// Records the settled prefix of the document the call publishes and
  /// notifies listeners.
  ///
  /// When the call discarded settled blocks that were published and still
  /// ends with settled blocks, listeners are first notified with the same
  /// document while the settled getters report none, so a consumer that
  /// caches per settled index sees a prefix of 0 before the new prefix.
  @pragma('vm:never-inline')
  void _notifyListeners() {
    final bool discarded = _discardPending;
    _discardPending = false;
    final int prefix = _settledPrefixCount();
    _publishedSettledCount = prefix;
    if (_listeners.isEmpty) {
      return;
    }
    final List<void Function()> snapshot = List<void Function()>.of(_listeners);
    if (discarded && prefix > 0) {
      _signalPhase = true;
      try {
        for (final void Function() listener in snapshot) {
          listener();
        }
      } finally {
        _signalPhase = false;
      }
    }
    for (final void Function() listener in snapshot) {
      listener();
    }
  }

  List<MarkdownBlockNode> _settledBlocksView() {
    if (_settledSnapshotDirty) {
      _settledSnapshotDirty = false;
      _settledSnapshot = _settledBlocks.isEmpty
          ? emptyFrozenBlockList
          : freezeFreshList(List<MarkdownBlockNode>.of(_settledBlocks));
    }
    return _settledSnapshot;
  }

  /// The settled fold-layer nodes as a frozen list, while they are not
  /// [_settledBlocks] ([_foldSettled]).
  List<MarkdownBlockNode> _foldSettledView() {
    if (_foldSettledDirty) {
      _foldSettledDirty = false;
      final List<MarkdownBlockNode> nodes = _foldSettled!;
      _foldSettledSnapshot = nodes.isEmpty
          ? emptyFrozenBlockList
          : freezeFreshList(List<MarkdownBlockNode>.of(nodes));
    }
    return _foldSettledSnapshot;
  }

  /// Clears the fold cursor and the settled fold-layer nodes.
  void _clearFold() {
    _walk = null;
    _fold = null;
    _foldKept = 0;
    _foldSettledEnd = 0;
    _foldSettled = null;
    _foldSettledShared = false;
    _foldSettledSnapshot = emptyFrozenBlockList;
    _foldSettledDirty = false;
    _foldSettledSlugs = null;
    _foldSettledSlugsUpTo = 0;
    _publishedFoldActive = null;
  }

  void _resetSettledBlocks() {
    if (_settledBlocks.isNotEmpty && _publishedSettledCount > 0) {
      _discardPending = true;
    }
    _clearFold();
    _settledLogs.clear();
    _budget.clear();
    if (_settledShared) {
      _settledBlocks = <MarkdownBlockNode>[];
      _settledShared = false;
    } else {
      _settledBlocks.clear();
    }
    _settledUndefinedFootnotes = null;
  }

  void _truncateSettledBlocks(int targetLen) {
    final int foldTarget = _foldCountAt(targetLen);
    if (targetLen < _settledBlocks.length &&
        foldTarget < _publishedSettledCount) {
      _discardPending = true;
    }
    _truncateFold(targetLen, foldTarget);
    if (_settledLogs.length > targetLen) {
      _settledLogs.length = targetLen;
    }
    _budget.truncate(targetLen);
    if (_settledShared) {
      _settledBlocks = _settledBlocks.sublist(0, targetLen);
      _settledShared = false;
    } else {
      _settledBlocks.length = targetLen;
    }
  }

  /// How many settled fold-layer nodes stay when the settled blocks are cut
  /// to the first [targetLen]: every node before that boundary when the
  /// fold is at base there, else the nodes before the run open there. With
  /// no run among the settled nodes, [targetLen].
  int _foldCountAt(int targetLen) {
    final List<MarkdownBlockNode>? settled = _foldSettled;
    if (settled == null) {
      return targetLen;
    }
    final HtmlStreamFold? fold = _fold;
    // The settled nodes stand for blocks before [_foldSettledEnd] alone.
    if (fold == null || targetLen >= _foldSettledEnd) {
      return settled.length;
    }
    final HtmlRunIndex runs = fold.runIndex;
    final HtmlFoldRun? open = runs.runOpenAt(targetLen);
    final int count = open != null
        ? open.foldStart
        : runs.foldIndexOf(targetLen);
    return count < settled.length ? count : settled.length;
  }

  /// Rolls the fold cursor back to the snapshot stored with the last of
  /// the first [targetLen] settled blocks, and keeps the first [foldTarget]
  /// settled fold-layer nodes ([_foldCountAt]).
  void _truncateFold(int targetLen, int foldTarget) {
    if (targetLen < _foldKept) {
      _foldKept = targetLen;
    }
    if (targetLen < _foldSettledEnd) {
      _foldSettledEnd = targetLen;
    }
    final List<MarkdownBlockNode>? settled = _foldSettled;
    if (settled == null || foldTarget >= settled.length) {
      return;
    }
    if (foldTarget < _foldSettledSlugsUpTo) {
      _foldSettledSlugs = null;
      _foldSettledSlugsUpTo = 0;
    }
    if (_foldSettledShared) {
      _foldSettled = settled.sublist(0, foldTarget);
      _foldSettledShared = false;
    } else {
      settled.length = foldTarget;
    }
    _foldSettledDirty = true;
  }

  void _clearOpenList({required bool restoreHeadings}) {
    _openListUndefinedFootnotes = null;
    if (_openListItems.isEmpty) {
      return;
    }
    if (restoreHeadings &&
        _settledHeadingTexts.length > _openListHeadingsBefore) {
      _settledHeadingTexts = _newSettledHeadingTexts()
        ..addAll(_settledHeadingTexts.take(_openListHeadingsBefore));
    }
    if (_openListShared) {
      _openListItems = <ListItemNode>[];
      _openListShared = false;
    } else {
      _openListItems.clear();
    }
    _openListTailItems = const <ListItemNode>[];
    _openListTailTight = true;
    _openListLastTailBlockId = '';
    _openListBlockId = '';
    _openListOrdered = false;
    _openListStart = 1;
    _openListDelimiter = '-';
    _openListSpanStartOffset = 0;
    _openListSpanStartLine = 1;
    _openListHeadingsBefore = 0;
    _openListPrefixTight = true;
    _openListTailOffset = 0;
    _openListTailLine = 1;
    _openListBlocksBefore = 0;
    _frozenTokens = 0;
    _frozenBytes = 0;
    _frozenRefused = false;
  }

  /// Single owner for materializing a flat frozen [ListNode] when an active
  /// open list settles into [_settledBlocks] or finalizes in [finish].
  ListNode _materializeMergedOpenList(ListNode tailList) {
    return createFrozenListNode(
      blockId: _openListBlockId,
      ordered: _openListOrdered,
      start: _openListStart,
      tight: _openListPrefixTight && tailList.tight,
      delimiter: _openListDelimiter,
      items: freezeFreshList(
        _joinedItems(_openListItems, rawListItems(tailList)),
      ),
      span: createUncheckedSpan(
        startOffset: _openListSpanStartOffset,
        endOffset: tailList.span.endOffset,
        startLine: _openListSpanStartLine,
        endLine: tailList.span.endLine,
      ),
    );
  }

  /// A fresh list of [frozen] followed by [tail], read by index.
  static List<ListItemNode> _joinedItems(
    List<ListItemNode> frozen,
    List<ListItemNode> tail,
  ) {
    final int n = frozen.length;
    final int m = tail.length;
    if (n + m == 0) {
      return <ListItemNode>[];
    }
    final List<ListItemNode> out = List<ListItemNode>.filled(
      n + m,
      n > 0 ? frozen[0] : tail[0],
    );
    for (int i = 1; i < n; i++) {
      out[i] = frozen[i];
    }
    for (int j = 0; j < m; j++) {
      out[n + j] = tail[j];
    }
    return out;
  }

  /// Single owner for publishing an active open list into [_activeBlocks].
  void _publishActiveOpenList({
    required List<ListItemNode> tailItems,
    required bool tailTight,
    required int endOffset,
    required int endLine,
    String? rawTailBlockId,
    List<MarkdownBlockNode>? trailingBlocks,
  }) {
    _openListShared = true;
    _openListTailItems = tailItems;
    _openListTailTight = tailTight;
    if (rawTailBlockId != null) {
      _openListLastTailBlockId = rawTailBlockId;
    }
    final ListNode merged = createFrozenListNode(
      blockId: _openListBlockId,
      ordered: _openListOrdered,
      start: _openListStart,
      tight: _openListPrefixTight && tailTight,
      delimiter: _openListDelimiter,
      items: _PrefixedList<ListItemNode>(
        _openListItems,
        _openListItems.length,
        tailItems,
      ),
      span: createUncheckedSpan(
        startOffset: _openListSpanStartOffset,
        endOffset: endOffset,
        startLine: _openListSpanStartLine,
        endLine: endLine,
      ),
    );
    _activeBlocks = (trailingBlocks == null || trailingBlocks.length <= 1)
        ? freezeFreshList(<MarkdownBlockNode>[merged])
        : freezeFreshList(copyListRange(trailingBlocks, 0)..[0] = merged);
  }

  @pragma('vm:prefer-inline')
  List<MarkdownBlockNode> _buildAllBlocks() {
    final int settledLen = _settledBlocks.length;
    final List<MarkdownBlockNode> active = _publishedActive;
    _publishedMarkdownLayer = null;
    _publishedRunIndex = null;
    _publishedFoldActive = null;
    if (effectiveOptions.resolveHtml &&
        (_foldHoldsRun || _anyHoldsRawHtml(active, 0))) {
      final List<MarkdownBlockNode>? folded = _foldPublished(
        active,
        settledLen,
      );
      if (folded != null) {
        return folded;
      }
    }
    if (settledLen == 0) {
      return active;
    }
    if (active.isEmpty) {
      return _settledBlocksView();
    }
    _settledShared = true;
    return _PrefixedList<MarkdownBlockNode>(_settledBlocks, settledLen, active);
  }

  /// The Markdown layer of the document [_buildAllBlocks] built last, when
  /// its fold found a run, and that fold's run index; both `null` otherwise.
  List<MarkdownBlockNode>? _publishedMarkdownLayer;
  HtmlRunIndex? _publishedRunIndex;

  /// Whether a fold of the stream found a run that its settled blocks or
  /// its cursor still hold: the stream's fold layer is then folded on
  /// every publish.
  bool get _foldHoldsRun =>
      _foldSettled != null || (_fold != null && !_fold!.runIndex.isEmpty);

  /// Whether a block of [blocks] from [from] on holds raw HTML.
  static bool _anyHoldsRawHtml(List<MarkdownBlockNode> blocks, int from) {
    for (int i = from; i < blocks.length; i++) {
      if (blockHoldsRawHtml(blocks[i])) {
        return true;
      }
    }
    return false;
  }

  /// The Markdown layer of the stream: the first [settledLen] settled
  /// blocks, then [rest].
  List<MarkdownBlockNode> _streamLayer(
    int settledLen,
    List<MarkdownBlockNode> rest,
  ) {
    if (settledLen == 0) {
      return rest;
    }
    // The layer reads the settled list in place: it is copied before a
    // block in it is written or the list is cut, as for a published
    // document.
    _settledShared = true;
    return _PrefixedList<MarkdownBlockNode>(_settledBlocks, settledLen, rest);
  }

  /// Folds [layer], a Markdown layer of the stream whose first [settledLen]
  /// blocks are settled, from the fold cursor: the stream's last fold, from
  /// the first block of [layer] that is not the one that fold read at its
  /// index, past the settled blocks it still holds ([_foldKept]). A walk the
  /// settle loop left open ([_walk]) goes on to the end of [layer] instead,
  /// which starts with the blocks it walked. The fold becomes the cursor's.
  HtmlStreamFold _foldStream(List<MarkdownBlockNode> layer, int settledLen) {
    bool holdsRawHtml(int index) => blockHoldsRawHtml(layer[index]);
    final HtmlStreamWalk? walk = _walk;
    final HtmlStreamFold fold;
    if (walk != null) {
      final bool walked = layer.length == walk.length;
      if (!walked) {
        // The fold of the walk's own layer takes an id for its run, and the
        // fold of [layer] the next one: an id does not depend on whether
        // the settle loop had to end the run.
        _nextFoldId();
      }
      fold = walk.complete(layer, holdsRawHtml: holdsRawHtml);
      _walk = null;
      assert(
        !walked || fold.runIndex.resumesAt(settledLen, layer.length),
        'the fold goes on from where the settle loop cut',
      );
    } else {
      fold = foldStreamLayer(
        layer,
        previous: _fold,
        kept: _fold == null ? settledLen : _foldKept,
        options: effectiveOptions,
        sourceOf: _normalizedBuffer,
        sourceFrom: _normalizedFrom,
        holdsRawHtml: holdsRawHtml,
        nextId: _nextFoldId,
      );
    }
    _setFold(fold, settledLen);
    return fold;
  }

  /// Makes [fold], whose layer's first [settledLen] blocks are settled, the
  /// one the fold cursor goes on from.
  void _setFold(HtmlStreamFold fold, int settledLen) {
    _fold = fold;
    _foldOwnsLayer = false;
    _foldKept = settledLen;
    _foldSettledEnd = settledLen;
  }

  String _nextFoldId() => 'stream-h-${_foldNextId++}';

  /// Under `resolveHtml`, the fold layer of the stream: the settled
  /// fold-layer nodes, then the fold of [active] after the [settledLen]
  /// settled blocks, folded from the cursor. The nodes the settled input
  /// closed ([settledFoldCount]) join the settled nodes. Records the
  /// document's Markdown layer and run index. `null` when no run touches
  /// the stream, whose fold layer is then its Markdown layer.
  List<MarkdownBlockNode>? _foldPublished(
    List<MarkdownBlockNode> active,
    int settledLen,
  ) {
    final HtmlStreamFold fold = _foldStream(
      _streamLayer(settledLen, active),
      settledLen,
    );
    if (fold.runIndex.isEmpty && _foldSettled == null) {
      return null;
    }
    return _publishFold(fold, settledLen);
  }

  /// The fold layer of [fold] as published: the settled fold-layer nodes,
  /// grown by those [settledFoldCount] counts settled once the first
  /// [settledLen] Markdown-layer blocks have (every node once the stream
  /// [finished]), then the rest of [fold]'s nodes. A settled node keeps its
  /// identity in every later document; the nodes after it are the fold's.
  List<MarkdownBlockNode> _publishFold(
    HtmlStreamFold fold,
    int settledLen, {
    bool finished = false,
  }) {
    final List<MarkdownBlockNode> blocks = fold.blocks;
    final List<MarkdownBlockNode> settled = _foldSettled ??=
        <MarkdownBlockNode>[];
    final int had = settled.length;
    final MarkdownOptions opts = effectiveOptions;
    // A node settled once stays settled: if a later active-tail repair or
    // budget stop drops the run's snapshots, settledFoldCount returns
    // run.foldStart and the prefix retains [had].
    int count = settledFoldCount(
      fold,
      settledLen,
      options: opts,
      finished: finished,
      alreadySettled: had,
    );
    if (count < had) {
      count = had;
    }
    List<MarkdownBlockNode> after = had >= blocks.length
        ? emptyFrozenBlockList
        : (had == 0 ? blocks : freezeFreshList(copyListRange(blocks, had)));
    if (fold.runIndex.convertsHeadings) {
      after = _withFoldSlugs(after, settled);
    }
    if (count > had) {
      if (_foldSettledShared) {
        _foldSettled = List<MarkdownBlockNode>.of(settled);
        _foldSettledShared = false;
      }
      _foldSettled!.addAll(after.take(count - had));
      _foldSettledDirty = true;
    }
    final List<MarkdownBlockNode> rest = count == had
        ? after
        : freezeFreshList(copyListRange(after, count - had));
    _publishedFoldActive = rest;
    if (!fold.runIndex.isEmpty) {
      _publishedMarkdownLayer = fold.layer;
      _publishedRunIndex = fold.runIndex;
    }
    if (count == 0) {
      return rest;
    }
    if (rest.isEmpty) {
      return _foldSettledView();
    }
    _foldSettledShared = true;
    return _PrefixedList<MarkdownBlockNode>(_foldSettled!, count, rest);
  }

  /// [blocks], folded blocks of the stream whose runs converted a heading,
  /// with every heading slug recomputed in their order after the headings in
  /// [settled], collecting each settled block's heading texts at most once.
  List<MarkdownBlockNode> _withFoldSlugs(
    List<MarkdownBlockNode> blocks,
    List<MarkdownBlockNode> settled,
  ) {
    final MarkdownOptions opts = effectiveOptions;
    if (!opts.headingSlugs) {
      return blocks;
    }
    final HeadingSlugGenerator cached = _foldSettledSlugs ??=
        HeadingSlugGenerator(style: opts.headingSlugStyle);
    if (_foldSettledSlugsUpTo < settled.length) {
      final List<String> added = <String>[];
      for (int i = _foldSettledSlugsUpTo; i < settled.length; i++) {
        collectSettledHeadingTexts(settled[i], opts, added);
      }
      for (int i = 0; i < added.length; i++) {
        cached.generate(added[i]);
      }
      _foldSettledSlugsUpTo = settled.length;
    }
    return freezeFreshList(
      recomputeSlugsAndOutline(
        blocks,
        opts,
        slugGenerator: cached.clone(),
      ).blocks,
    );
  }

  /// The fold layer of a finished stream, whose blocks all settled: under
  /// `resolveHtml`, the settled fold-layer nodes and the fold, from the
  /// cursor, of the blocks that settled from [settledBase] on, every one
  /// of its nodes settled.
  List<MarkdownBlockNode> _finishedBlocks(
    int settledBase,
    MarkdownOptions opts,
  ) {
    _publishedMarkdownLayer = null;
    _publishedRunIndex = null;
    _publishedFoldActive = null;
    final List<MarkdownBlockNode> settled = _settledBlocksView();
    if (!opts.resolveHtml ||
        (!_foldHoldsRun && !_anyHoldsRawHtml(settled, settledBase))) {
      return settled;
    }
    assert(_walk == null, 'the call that settled the blocks ends its walk');
    final HtmlStreamFold fold = foldStreamLayer(
      settled,
      previous: _fold,
      kept: _fold == null
          ? settledBase
          : (_foldKept < settledBase ? _foldKept : settledBase),
      options: opts,
      sourceOf: _normalizedBuffer,
      sourceFrom: _normalizedFrom,
      holdsRawHtml: (int index) => blockHoldsRawHtml(settled[index]),
      nextId: _nextFoldId,
    );
    _setFold(fold, settled.length);
    if (fold.runIndex.isEmpty && _foldSettled == null) {
      return settled;
    }
    return _publishFold(fold, settled.length, finished: true);
  }

  /// Under `resolveHtml`, folds the Markdown layer the settle loop reads
  /// ([_foldStopsAt]): the settled blocks, then [tailBlocks], from the
  /// cursor. The run at their end stays open for the published document's
  /// fold to end ([_walk]) where the walk knows what ending it here gives,
  /// and is ended here otherwise. Nothing is folded while no block the
  /// stream holds takes the fold off base.
  void _foldForSettle(List<MarkdownBlockNode> tailBlocks) {
    assert(_walk == null, 'the call that made a walk ends it');
    if (!_foldHoldsRun && !_anyHoldsRawHtml(tailBlocks, 0)) {
      return;
    }
    final int settledLen = _settledBlocks.length;
    final List<MarkdownBlockNode> layer = _streamLayer(settledLen, tailBlocks);
    final HtmlStreamWalk walk = walkStreamLayer(
      layer,
      previous: _fold,
      kept: _fold == null ? settledLen : _foldKept,
      options: effectiveOptions,
      sourceOf: _normalizedBuffer,
      sourceFrom: _normalizedFrom,
      holdsRawHtml: (int index) => blockHoldsRawHtml(layer[index]),
      nextId: _nextFoldId,
    );
    if (walk.endIsKnown) {
      walk.holdSource();
      _walk = walk;
      _walkSettledLen = settledLen;
    } else {
      _setFold(walk.end(), settledLen);
    }
  }

  /// Ends the walk a call left open whose document no fold is published
  /// for, where its layer ends, so the next call's fold goes on from it.
  void _endWalk() {
    final HtmlStreamWalk? walk = _walk;
    if (walk == null) {
      return;
    }
    _walk = null;
    _setFold(walk.end(), _walkSettledLen);
  }

  /// Under `resolveHtml`, whether the fold could not go on from the boundary
  /// before Markdown-layer block [index]: a fold-layer node is open there
  /// and the fold took no snapshot ([HtmlRunIndex.resumesAt]). Read from the
  /// settle loop's walk while the call holds one.
  bool _foldStopsAt(int index) {
    if (!effectiveOptions.resolveHtml) {
      return false;
    }
    final HtmlStreamWalk? walk = _walk;
    if (walk != null) {
      return !walk.resumesAt(index);
    }
    final HtmlStreamFold? fold = _fold;
    return fold != null &&
        index <= fold.layer.length &&
        !fold.runIndex.resumesAt(index, fold.layer.length);
  }

  /// Whether the fold is off base at the boundary before Markdown-layer
  /// block [index], one the cursor holds: a run is open there. Read from
  /// the settle loop's walk while the call holds one.
  bool _foldOpenAt(int index) {
    final HtmlStreamWalk? walk = _walk;
    if (walk != null) {
      assert(walk.holdsOpenAt(index) && index < walk.length);
      return true;
    }
    final HtmlStreamFold? fold = _fold;
    return fold != null &&
        index <= fold.layer.length &&
        fold.runIndex.openAt(index, fold.layer.length);
  }

  @pragma('vm:never-inline')
  static Never _throwInputLimit(int nextLen, int maxLen) {
    throw RangeError.value(
      nextLen,
      'buffer.length',
      'Input exceeds maxInputLength ($maxLen).',
    );
  }

  /// Whether a fast path, which resolves the tail's one block with fresh
  /// inline counters, stays clear of the token and expanded-output budgets
  /// on a tail of [nextTailLen] code units after what settled blocks and
  /// frozen open-list items already used.
  bool _hasSafeFastBudgets(MarkdownOptions opts, int nextTailLen) {
    final MarkdownBudgets budgets = opts.effectiveBudgets;
    final int usedTokens = _tokensBeforeTail;
    final int usedBytes = _bytesBeforeTail;
    return budgets.maxTokens >= 4096 &&
        budgets.maxOutputBytes >= 16384 &&
        usedTokens + nextTailLen * 4 < budgets.maxTokens &&
        usedBytes + nextTailLen * 16 < budgets.maxOutputBytes;
  }

  static String _extractFastInlineSlice(String nextTail, int rawStart) {
    final int tailLen = nextTail.length;
    final int end =
        tailLen > rawStart && nextTail.codeUnitAt(tailLen - 1) == 0x0A
        ? tailLen - 1
        : tailLen;
    if (rawStart >= end) {
      return '';
    }
    return trimTrailingSpacesAndTabsSlice(nextTail, rawStart, end);
  }

  static bool _startsWithTablePipe(String s, int start, int end) {
    int i = start;
    int indent = 0;
    while (i < end) {
      final int cu = s.codeUnitAt(i);
      if (cu == 0x20) {
        indent++;
        if (indent > 3) {
          return false;
        }
        i++;
      } else if (cu == 0x09) {
        indent += 4 - (indent % 4);
        if (indent > 3) {
          return false;
        }
        i++;
      } else {
        return cu == 0x7C;
      }
    }
    return false;
  }

  bool _appendFastPara(
    String chunk,
    MarkdownOptions opts, {
    required bool trailingNewline,
  }) {
    final int nextLen = _tail.length + chunk.length;
    if (!_hasSafeFastBudgets(opts, nextLen)) {
      return false;
    }
    final String nextTail = '$_tail$chunk';
    _tail = nextTail;
    if (trailingNewline) {
      _fastTailKind = _fastNone;
    }
    final String rawText = _extractFastInlineSlice(nextTail, _fastParaRawStart);
    final ParagraphNode prevPara = _activeBlocks[0] as ParagraphNode;
    final SourceSpan newSpan = createUncheckedSpan(
      startOffset: prevPara.span.startOffset,
      endOffset: _tailOffset + nextLen,
      startLine: prevPara.span.startLine,
      endLine: prevPara.span.endLine,
    );
    final StreamTailDefinitions? definitions = _definitions.isEmpty
        ? null
        : _fastTailDefinitions();
    _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
      createFrozenParagraphNode(
        blockId: prevPara.blockId,
        children: _blockInlineResolver.parseParagraph(
          rawText,
          newSpan,
          contentStart: _tailOffset + _fastParaRawStart,
          definitions: definitions,
          // Without definitions the tail's logs come from its next tail
          // parse, which every settle follows.
          record: definitions != null,
        ),
        span: newSpan,
      ),
    ]);
    if (definitions != null) {
      _takeFastTailResolution();
    }
    _syncActiveUndefinedFootnotesFrom(0);
    return true;
  }

  /// The tables and totals a fast path resolves the tail's one paragraph
  /// with once the stream holds a definition, the tail's earlier citations
  /// taken out of [_citations]. Without one the paragraph resolves with no
  /// definition and fresh totals inside the budgets [_hasSafeFastBudgets]
  /// checks.
  @pragma('vm:never-inline')
  StreamTailDefinitions _fastTailDefinitions() {
    assert(() {
      debugStreamingDefinitionSteps++;
      return true;
    }());
    assert(!_definitions.isEmpty);
    _removeCitations(_tailCitations);
    _tailCitations = <_Citation>[];
    return StreamTailDefinitions(
      links: _definitions.linkDefinitions,
      footnotes: _definitions.footnoteDefinitions,
      abbreviations: _definitions.abbreviations,
      citations: _citations,
      tokensBefore: _tokensBeforeTail,
      bytesBefore: _bytesBeforeTail,
    );
  }

  /// Takes what a fast path's resolution with [_fastTailDefinitions]
  /// registered and used: its citations, which become the tail's, and the
  /// main body's totals.
  @pragma('vm:never-inline')
  void _takeFastTailResolution() {
    final ReusableBlockInlineResolver resolver = _blockInlineResolver;
    _tailLogs = resolver.lastLogs;
    _tailUse = resolver.lastInlineUse;
    _tailNoted = resolver.lastUnitsNoted;
    _collectCitations(_tailLogs, _tailCitations);
    _mainTokens = resolver.lastTotalTokens;
    _mainBytes = resolver.lastExpandedOutputBytes;
  }

  bool _tryFastQuoteAppend(String chunk, MarkdownOptions opts) {
    final int nextLen = _tail.length + chunk.length;
    if (!_hasSafeFastBudgets(opts, nextLen)) {
      return false;
    }
    final String nextTail = '$_tail$chunk';
    _tail = nextTail;
    final String rawText = _extractFastInlineSlice(nextTail, _fastParaRawStart);
    final BlockQuoteNode prevQuote = _activeBlocks[0] as BlockQuoteNode;
    final ParagraphNode prevPara =
        rawBlockQuoteChildren(prevQuote)[0] as ParagraphNode;
    final int endOff = _tailOffset + nextLen;
    final SourceSpan newQuoteSpan = createUncheckedSpan(
      startOffset: prevQuote.span.startOffset,
      endOffset: endOff,
      startLine: prevQuote.span.startLine,
      endLine: prevQuote.span.endLine,
    );
    final SourceSpan newParaSpan = createUncheckedSpan(
      startOffset: prevPara.span.startOffset,
      endOffset: endOff,
      startLine: prevPara.span.startLine,
      endLine: prevPara.span.endLine,
    );
    final StreamTailDefinitions? definitions = _definitions.isEmpty
        ? null
        : _fastTailDefinitions();
    final ParagraphNode nextPara = createFrozenParagraphNode(
      blockId: prevPara.blockId,
      children: _blockInlineResolver.parseParagraph(
        rawText,
        newParaSpan,
        contentStart: _tailOffset + _fastParaRawStart,
        definitions: definitions,
        record: definitions != null,
      ),
      span: newParaSpan,
    );
    if (definitions != null) {
      _takeFastTailResolution();
    }
    _syncActiveUndefinedFootnotesFrom(0);
    _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
      createFrozenBlockQuoteNode(
        blockId: prevQuote.blockId,
        children: freezeFreshList(<MarkdownBlockNode>[nextPara]),
        span: newQuoteSpan,
      ),
    ]);
    return true;
  }

  bool _tryFastListAppend(String chunk, MarkdownOptions opts) {
    assert(
      _definitions.isEmpty,
      'a list resolves item by item only in a tail parse once the stream '
      'holds a definition',
    );
    final int nextLen = _tail.length + chunk.length;
    if (!_hasSafeFastBudgets(opts, nextLen)) {
      return false;
    }
    final String nextTail = '$_tail$chunk';
    _tail = nextTail;
    final String rawText = _extractFastInlineSlice(nextTail, _fastParaRawStart);
    final ListNode prevList = _activeBlocks[0] as ListNode;
    final List<ListItemNode> prevTailItems = _openListItems.isNotEmpty
        ? _openListTailItems
        : rawListItems(prevList);
    final ListItemNode prevLastItem = prevTailItems[prevTailItems.length - 1];
    final List<MarkdownBlockNode> prevItemChildren = rawListItemChildren(
      prevLastItem,
    );
    final ParagraphNode prevLastPara =
        prevItemChildren[prevItemChildren.length - 1] as ParagraphNode;
    final int endOff = _tailOffset + nextLen;
    final SourceSpan newParaSpan = createUncheckedSpan(
      startOffset: prevLastPara.span.startOffset,
      endOffset: endOff,
      startLine: prevLastPara.span.startLine,
      endLine: prevLastPara.span.endLine,
    );
    final ParagraphNode nextPara = createFrozenParagraphNode(
      blockId: prevLastPara.blockId,
      children: _blockInlineResolver.parseParagraph(
        rawText,
        newParaSpan,
        contentStart: _tailOffset + _fastParaRawStart,
        // A stream without definitions keeps no log of a fast path's
        // resolution; the tail's next parse records it.
        record: false,
      ),
      span: newParaSpan,
    );
    _syncActiveUndefinedFootnotesFrom(prevLastPara.span.startOffset);
    final List<MarkdownBlockNode> nextItemChildren;
    if (prevItemChildren.length == 1) {
      nextItemChildren = freezeFreshList(<MarkdownBlockNode>[nextPara]);
    } else {
      final List<MarkdownBlockNode> copied = prevItemChildren.toList();
      copied[copied.length - 1] = nextPara;
      nextItemChildren = freezeFreshList(copied);
    }
    final SourceSpan newItemSpan = createUncheckedSpan(
      startOffset: prevLastItem.span.startOffset,
      endOffset: endOff,
      startLine: prevLastItem.span.startLine,
      endLine: prevLastItem.span.endLine,
    );
    final ListItemNode nextLastItem = rebindFrozenListItem(
      prevLastItem,
      children: nextItemChildren,
      span: newItemSpan,
    );
    final List<ListItemNode> nextTailItems;
    if (prevTailItems.length == 1) {
      nextTailItems = freezeFreshList(<ListItemNode>[nextLastItem]);
    } else {
      final List<ListItemNode> copied = prevTailItems.toList();
      copied[copied.length - 1] = nextLastItem;
      nextTailItems = freezeFreshList(copied);
    }
    if (_openListItems.isNotEmpty) {
      _publishActiveOpenList(
        tailItems: nextTailItems,
        tailTight: _openListTailTight,
        endOffset: endOff,
        endLine: prevList.span.endLine,
      );
    } else {
      final SourceSpan newListSpan = createUncheckedSpan(
        startOffset: prevList.span.startOffset,
        endOffset: endOff,
        startLine: prevList.span.startLine,
        endLine: prevList.span.endLine,
      );
      _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
        createFrozenListNode(
          blockId: prevList.blockId,
          ordered: prevList.ordered,
          start: prevList.start,
          tight: prevList.tight,
          delimiter: prevList.delimiter,
          items: nextTailItems,
          span: newListSpan,
        ),
      ]);
    }
    return true;
  }

  bool _tryFastTableAppend(
    String chunk,
    int nlCount,
    int firstNlIdx,
    MarkdownOptions opts,
  ) {
    if (nlCount > 1) {
      return false;
    }
    assert(
      _definitions.isEmpty,
      'a table resolves row by row only in a tail parse once the stream holds '
      'a definition',
    );
    final int chunkLen = chunk.length;
    final int oldTailLen = _tail.length;
    final int nextLen = oldTailLen + chunkLen;
    if (!_hasSafeFastBudgets(opts, nextLen)) {
      return false;
    }
    final TableNode prevTable = _activeBlocks[0] as TableNode;
    final List<TableAlignment> alignments = prevTable.alignments;
    final List<List<TableCellNode>> prevRows = rawTableRows(prevTable);
    final int maxRows = opts.effectiveBudgets.maxTableRows;

    if (_fastTableEndedWithNl) {
      if (nlCount == 0) {
        if (prevRows.length >= maxRows ||
            !_startsWithTablePipe(chunk, 0, chunkLen)) {
          return false;
        }
        final String nextTail = '$_tail$chunk';
        _tail = nextTail;
        _fastTableEndedWithNl = false;
        _fastTableLastLineStart = oldTailLen;
        final SourceSpan newSpan = createUncheckedSpan(
          startOffset: prevTable.span.startOffset,
          endOffset: _tailOffset + nextLen,
          startLine: prevTable.span.startLine,
          endLine: prevTable.span.endLine + 1,
        );
        final List<TableCellNode> builtRow = _resolveFastTableRow(
          nextTail,
          oldTailLen,
          nextLen,
          alignments,
          newSpan.endLine,
        );
        _syncActiveUndefinedFootnotesFrom(_tailOffset + oldTailLen);
        _publishFastTable(
          prevTable,
          alignments,
          freezeFreshList(copyListAdding(prevRows, builtRow)),
          newSpan,
        );
        return true;
      }
      if (firstNlIdx == chunkLen - 1 &&
          firstNlIdx > 0 &&
          prevRows.length < maxRows &&
          _startsWithTablePipe(chunk, 0, firstNlIdx)) {
        final String nextTail = '$_tail$chunk';
        _tail = nextTail;
        _fastTableEndedWithNl = true;
        _fastTableLastLineStart = nextLen;
        final SourceSpan newSpan = createUncheckedSpan(
          startOffset: prevTable.span.startOffset,
          endOffset: _tailOffset + nextLen,
          startLine: prevTable.span.startLine,
          endLine: prevTable.span.endLine + 1,
        );
        final List<TableCellNode> builtRow = _resolveFastTableRow(
          nextTail,
          oldTailLen,
          oldTailLen + firstNlIdx,
          alignments,
          newSpan.endLine,
        );
        _syncActiveUndefinedFootnotesFrom(_tailOffset + oldTailLen);
        _publishFastTable(
          prevTable,
          alignments,
          freezeFreshList(copyListAdding(prevRows, builtRow)),
          newSpan,
        );
        return true;
      }
      return false;
    }

    if (prevRows.isEmpty) {
      return false;
    }

    if (nlCount == 0) {
      final String nextTail = '$_tail$chunk';
      _tail = nextTail;
      final SourceSpan newSpan = createUncheckedSpan(
        startOffset: prevTable.span.startOffset,
        endOffset: _tailOffset + nextLen,
        startLine: prevTable.span.startLine,
        endLine: prevTable.span.endLine,
      );
      final List<List<TableCellNode>> nextRows = prevRows.toList();
      final List<TableCellNode> builtRow = _resolveFastTableRow(
        nextTail,
        _fastTableLastLineStart,
        nextLen,
        alignments,
        newSpan.endLine,
      );
      _syncActiveUndefinedFootnotesFrom(_tailOffset + _fastTableLastLineStart);
      nextRows[nextRows.length - 1] = builtRow;
      _publishFastTable(
        prevTable,
        alignments,
        freezeFreshList(nextRows),
        newSpan,
      );
      return true;
    }

    if (firstNlIdx == chunkLen - 1) {
      final int prevRowStart = _fastTableLastLineStart;
      final String nextTail = '$_tail$chunk';
      _tail = nextTail;
      _fastTableEndedWithNl = true;
      _fastTableLastLineStart = nextLen;
      final SourceSpan newSpan = createUncheckedSpan(
        startOffset: prevTable.span.startOffset,
        endOffset: _tailOffset + nextLen,
        startLine: prevTable.span.startLine,
        endLine: prevTable.span.endLine,
      );
      final List<List<TableCellNode>> nextRows;
      if (firstNlIdx == 0) {
        nextRows = prevRows;
      } else {
        final List<TableCellNode> builtRow = _resolveFastTableRow(
          nextTail,
          prevRowStart,
          nextLen - 1,
          alignments,
          newSpan.endLine,
        );
        _syncActiveUndefinedFootnotesFrom(_tailOffset + prevRowStart);
        final List<List<TableCellNode>> copied = prevRows.toList();
        copied[copied.length - 1] = builtRow;
        nextRows = freezeFreshList(copied);
      }
      _publishFastTable(prevTable, alignments, nextRows, newSpan);
      return true;
    }

    if (prevRows.length >= maxRows ||
        !_startsWithTablePipe(chunk, firstNlIdx + 1, chunkLen)) {
      return false;
    }
    final int prevRowStart = _fastTableLastLineStart;
    final int nlPos = oldTailLen + firstNlIdx;
    final String nextTail = '$_tail$chunk';
    _tail = nextTail;
    _fastTableEndedWithNl = false;
    _fastTableLastLineStart = nlPos + 1;
    final SourceSpan newSpan = createUncheckedSpan(
      startOffset: prevTable.span.startOffset,
      endOffset: _tailOffset + nextLen,
      startLine: prevTable.span.startLine,
      endLine: prevTable.span.endLine + 1,
    );
    final List<List<TableCellNode>> nextRows;
    if (firstNlIdx == 0) {
      final List<TableCellNode> newBuiltRow = _resolveFastTableRow(
        nextTail,
        nlPos + 1,
        nextLen,
        alignments,
        newSpan.endLine,
      );
      _syncActiveUndefinedFootnotesFrom(_tailOffset + nlPos + 1);
      nextRows = freezeFreshList(copyListAdding(prevRows, newBuiltRow));
    } else {
      final List<TableCellNode> updatedLastRow = _resolveFastTableRow(
        nextTail,
        prevRowStart,
        nlPos,
        alignments,
        newSpan.endLine - 1,
      );
      final List<TableCellNode> newBuiltRow = _resolveFastTableRow(
        nextTail,
        nlPos + 1,
        nextLen,
        alignments,
        newSpan.endLine,
        reset: false,
      );
      _syncActiveUndefinedFootnotesFrom(_tailOffset + prevRowStart);
      nextRows = freezeFreshList(<List<TableCellNode>>[
        for (int i = 0; i < prevRows.length - 1; i++) prevRows[i],
        updatedLastRow,
        newBuiltRow,
      ]);
    }
    _publishFastTable(prevTable, alignments, nextRows, newSpan);
    return true;
  }

  /// The record [_resolveFastTableRow] splits each row into, kept for the
  /// next row of a table with as many columns.
  TableCellSources? _fastTableRowSources;

  /// Resolves the cells of the row at [rowStart] to [rowEnd] of [tail], the
  /// unsettled tail, as a row on document line [line] of the table whose
  /// columns [alignments] gives: splits it, recording where each cell starts
  /// in the source, and gives each cell its own source on [line], mapping
  /// its text through that record, as the cells of a parsed table do, so a
  /// row never changes once a later row starts. Without [reset], keeps the
  /// undefined footnote references the previous row recorded.
  List<TableCellNode> _resolveFastTableRow(
    String tail,
    int rowStart,
    int rowEnd,
    List<TableAlignment> alignments,
    int line, {
    bool reset = true,
  }) {
    final int columns = alignments.length;
    TableCellSources? cellSources = _fastTableRowSources;
    if (cellSources == null || cellSources.columns != columns) {
      cellSources = _fastTableRowSources = TableCellSources(columns);
    } else {
      cellSources.clear();
    }
    final int tailOffset = _tailOffset;
    final List<String> cells = splitTableRowRecording(
      tail,
      rowStart,
      rowEnd,
      cellSources,
      sourceMap: null,
      sourceBase: tailOffset,
    );
    assert(
      _definitions.isEmpty,
      'a table resolves row by row only in a tail parse once the stream '
      'holds a definition',
    );
    return _blockInlineResolver.resolveTableRow(
      cells,
      alignments,
      line: line,
      cellSources: cellSources,
      reset: reset,
      // A stream without definitions keeps no log of a fast path's
      // resolution; the tail's next parse records it.
      record: false,
    );
  }

  void _publishFastTable(
    TableNode prevTable,
    List<TableAlignment> alignments,
    List<List<TableCellNode>> nextRows,
    SourceSpan newSpan,
  ) {
    assert(() {
      debugStreamingFastTableAppends++;
      return true;
    }());
    _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
      rebindFrozenTable(
        prevTable,
        alignments: alignments,
        headers: rawTableHeaders(prevTable),
        rows: nextRows,
        span: newSpan,
      ),
    ]);
  }

  @pragma('vm:prefer-inline')
  void _advanceTailGroup() {
    final int nextGroup = ++_tailGroupId;
    _tailIdPrefix = nextGroup < _settledIdPrefixes.length
        ? _settledIdPrefixes[nextGroup]
        : 's$nextGroup-';
  }

  @pragma('vm:never-inline')
  void _advanceSettledTailState(
    String nextTail,
    int nextSettledOffset,
    int nextSettledLine, {
    required bool nextAfterBlank,
  }) {
    _settledSnapshotDirty = true;
    _tail = nextTail;
    _settledBlocksOffset = nextSettledOffset;
    _settledBlocksLine = nextSettledLine;
    _settledBlocksAfterBlank = nextAfterBlank;
    _safeSettledCount = _settledBlocks.length;
    _advanceTailGroup();
  }

  /// Appends [chunk] to the stream buffer and incrementally updates only the
  /// unsettled trailing blocks.
  ///
  /// Completed leading items of an active top-level [ListNode] freeze in place:
  /// they keep their [ListItemNode] identity across appends while the list
  /// stays active, are not part of [settledPrefixBlockCount], and may be
  /// replaced without a separate signal on any discard route (including a
  /// definition that arrives later); consumers detect replaced items by
  /// identity ([identical]).
  ///
  /// Budgets count across the whole document, as in a full parse. Once the
  /// buffer reaches `maxBlocks` at a terminated line, the document's blocks
  /// stop growing while its `source` follows the buffer, and every append
  /// still publishes a document and notifies listeners. Each published
  /// document's `MarkdownDocument.omittedRest` is the one a full parse of
  /// the buffer gives. Inline markup past `maxTokens` is literal text from
  /// the chunk where the buffer reaches it. A frontmatter closer that
  /// arrives after blocks settled, after leading list items froze, or after
  /// such a stop restarts the stream at the document start when its line
  /// ends. While the buffer ends on an unterminated line that closes the
  /// opener, which a full parse reads as the closer, the published document
  /// is that full parse, run when the document is first read, with a
  /// settled prefix of 0; the stream keeps parsing the line as text, so the
  /// chunk that makes it no closer costs no parse of the buffer. When a
  /// restart discards published settled blocks and blocks settle again in
  /// the same call, the call notifies twice, first with a settled prefix of
  /// 0 (see [settledPrefixBlockCount]); a restart that discards no published
  /// settled block, as after a stop or frozen list items with nothing
  /// settled, or that leaves nothing settled notifies once.
  ///
  /// Throws [RangeError] without mutating internal state if appending [chunk]
  /// would exceed `effectiveOptions.maxInputLength`.
  MarkdownDocument append(String chunk) {
    if (chunk.isEmpty) {
      return _currentDocument;
    }
    final MarkdownOptions opts = effectiveOptions;
    final int nextLen = _rawLength + chunk.length;
    if (nextLen > opts.maxInputLength) {
      _throwInputLimit(nextLen, opts.maxInputLength);
    }
    final bool wasFinished = _isFinished;
    if (wasFinished) {
      _reopenAfterFinish();
    }
    final bool afterCr = _rawEndsWithCr;
    _rawChunks.add(chunk);
    _rawLength = nextLen;

    if (_stopOffset >= 0) {
      if (_appendAfterStop(chunk, opts, afterCr: afterCr)) {
        _publishAppendedDocument(opts);
      }
      _notifyAfterAppend();
      return _currentDocument;
    }

    final int chunkLen = chunk.length;
    final int appendedAt = _tailOffset + _tail.length;
    if (appendedAt < _textChangedFrom) {
      _textChangedFrom = appendedAt;
    }
    int nlCount = 0;
    int firstNlIdx = -1;
    bool needsNorm = afterCr;
    if (!needsNorm) {
      for (int i = 0; i < chunkLen; i++) {
        final int cu = chunk.codeUnitAt(i);
        if (cu <= 0x0D) {
          if (cu == 0x0A) {
            if (nlCount == 0) {
              firstNlIdx = i;
            }
            nlCount++;
          } else if (cu == 0x0D || cu == 0x00) {
            needsNorm = true;
            break;
          }
        }
      }
    }

    bool publish = true;
    bool handled = false;
    // Where the text this call adds starts in the tail, while a frontmatter
    // closer is watched for.
    final int scanFrom = _fmCheckFrom >= 0 ? _tail.length : -1;
    if (!wasFinished &&
        !needsNorm &&
        _fastTailKind != _fastNone &&
        (_fastTailKind == _fastCode || _inlineFastPathTakes(chunk, opts))) {
      final int fastKind = _fastTailKind;
      switch (fastKind) {
        case _fastPara:
          if (nlCount == 0) {
            handled = _appendFastPara(chunk, opts, trailingNewline: false);
          } else if (nlCount == 1 && firstNlIdx == chunkLen - 1) {
            handled = _appendFastPara(chunk, opts, trailingNewline: true);
          }
        case _fastCode:
          handled = _tryFastOpenCodeAppend(chunk, nlCount);
        case _fastQuote:
          if (nlCount == 0) {
            handled = _tryFastQuoteAppend(chunk, opts);
          }
        case _fastList:
          if (nlCount == 0) {
            handled = _tryFastListAppend(chunk, opts);
          }
        case _fastTable:
          handled = _tryFastTableAppend(chunk, nlCount, firstNlIdx, opts);
      }
      assert(() {
        if (handled &&
            (fastKind == _fastPara ||
                fastKind == _fastQuote ||
                fastKind == _fastList)) {
          debugStreamingFastInlineAppends++;
        }
        return true;
      }());
    }
    if (!handled) {
      if (!needsNorm) {
        _tail = _tail.isEmpty ? chunk : '$_tail$chunk';
      } else {
        _appendNormalizedChunk(chunk, afterCr: afterCr);
      }
      if (scanFrom >= 0 && _scanForFrontmatterCloser(scanFrom)) {
        _restartAtDocumentStart(_normalizedBuffer());
      }
      publish = _reparseTail(opts);
    } else if (scanFrom >= 0 && _scanForFrontmatterCloser(scanFrom)) {
      // A fast path appended a closer line without parsing it.
      _restartAtDocumentStart(_normalizedBuffer());
      publish = _reparseTail(opts);
    }
    if (publish) {
      _publishAppendedDocument(opts);
    }
    _notifyAfterAppend();
    return _currentDocument;
  }

  /// Publishes the document of an append: the full parse while the buffer
  /// ends on a line that closes the watched opener
  /// ([_endsOnFrontmatterCloser]), the parsing state's otherwise.
  void _publishAppendedDocument(MarkdownOptions opts) {
    if (_endsOnFrontmatterCloser) {
      _publishFrontmatterCloserDocument(opts);
    } else {
      _publishTailDocument(opts);
    }
  }

  /// Publishes, while the buffer ends on an unterminated line that closes
  /// the watched opener ([_endsOnFrontmatterCloser]), the document
  /// `MarkdownEngine.parse` gives for the buffer: the frontmatter, closed by
  /// that line, and no body. The parse runs when the document is first read
  /// (`createDeferredParseDocument`), so a stream that ends on such a line
  /// chunk after chunk, or on one such line after another, parses nothing
  /// it does not read.
  void _publishFrontmatterCloserDocument(
    MarkdownOptions opts, {
    String? normalizedSource,
  }) {
    _endWalk();
    final MarkdownEngine e = engine;
    _currentDocument = createDeferredParseDocument(
      sourceChunks: _rawChunks,
      sourceChunkCount: _rawChunks.length,
      sourceLength: _rawLength,
      options: opts,
      normalizedSource: normalizedSource,
      parse: (String source) {
        assert(() {
          debugStreamingDeferredParses++;
          return true;
        }());
        return e.parse(source, options: opts);
      },
    );
  }

  @pragma('vm:prefer-inline')
  void _notifyAfterAppend() {
    if (_listeners.isNotEmpty || _discardPending) {
      _notifyListeners();
    } else {
      // The prefix _notifyListeners would record: after an append the
      // published document holds every settled block, unless it is the
      // full parse of a buffer ending on a frontmatter closer.
      _publishedSettledCount = _endsOnFrontmatterCloser ? 0 : _settledFoldCount;
    }
  }

  /// `append` while a block-budget stop is recorded: no later text changes
  /// a full parse before the stop line, so [chunk] is normalized onto
  /// [_deadChunks] and nothing is parsed, unless it terminates a line that
  /// closes a watched frontmatter opener. The closer scan runs first, and
  /// such a closer restarts at the document start, which clears the stop.
  /// Returns whether the caller publishes the appended document.
  bool _appendAfterStop(
    String chunk,
    MarkdownOptions opts, {
    required bool afterCr,
  }) {
    final String added = _normalizedChunk(chunk, afterCr: afterCr);
    if (added.isEmpty) {
      return true;
    }
    _deadChunks.add(added);
    _deadLength += added.length;
    _stopRest!.track(added, _tailOffset + _tail.length + _deadLength);
    assert(() {
      debugStreamingStopRestUnits += added.length;
      return true;
    }());
    if (_fmCheckFrom >= 0 && _scanDeadChunk()) {
      _restartAtDocumentStart(_normalizedBuffer());
      return _reparseTail(opts);
    }
    return true;
  }

  @pragma('vm:never-inline')
  void _reopenAfterFinish() {
    _isFinished = false;
    _fastTailKind = _fastNone;
    if (_settledBlocks.length > _safeSettledCount) {
      _truncateSettledBlocks(_safeSettledCount);
      _settledSnapshotDirty = true;
    }
  }

  bool _tryFastOpenCodeAppend(String chunk, int nlCount) {
    final int fc = _fastCodeFenceChar;
    final int len = chunk.length;
    int newLines = 0;
    bool prevNl = _fastCodeEndedWithNl;
    if (nlCount == 0) {
      if (chunk.contains(fc == 0x60 ? '`' : '~')) {
        return false;
      }
      if (prevNl) {
        newLines = 1;
        prevNl = false;
      }
    } else {
      for (int i = 0; i < len; i++) {
        final int cu = chunk.codeUnitAt(i);
        if (cu == fc) {
          return false;
        }
        if (prevNl) {
          newLines++;
          prevNl = false;
        }
        if (cu == 0x0A) {
          prevNl = true;
        }
      }
    }
    _fastCodeEndedWithNl = prevNl;
    final String nextTail = '$_tail$chunk';
    _tail = nextTail;
    final String body = nextTail.substring(_fastCodeBodyStart);
    final String raw = body.isEmpty ? '' : (prevNl ? body : '$body\n');
    // The literal is built here from the raw tail, so it takes the final-text
    // pass the inline resolver gives a parsed code block.
    final String literal = effectiveOptions.resolveHtml
        ? replaceGithubControlCharacters(raw)
        : raw;
    final CodeBlockNode prevCode = _activeBlocks[0] as CodeBlockNode;
    final SourceSpan newSpan = createUncheckedSpan(
      startOffset: prevCode.span.startOffset,
      endOffset: _tailOffset + nextTail.length,
      startLine: prevCode.span.startLine,
      endLine: prevCode.span.endLine + newLines,
    );
    _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
      createFrozenCodeBlockNode(
        blockId: prevCode.blockId,
        info: prevCode.info,
        language: prevCode.language,
        literal: literal,
        isFenced: true,
        isFenceClosed: false,
        codeUnitOffset: prevCode.codeUnitOffset,
        span: newSpan,
      ),
    ]);
    return true;
  }

  /// Replaces the active undefined references from [startOffset] on with the
  /// ones the last fast-path inline parse collected. With none collected and
  /// none active, a stream without footnote citations does nothing here.
  void _syncActiveUndefinedFootnotesFrom(int startOffset) {
    final List<MarkdownFootnoteReference> active = _activeUndefinedFootnotes;
    if (active.isEmpty &&
        !_blockInlineResolver.hasUndefinedFootnoteReferences) {
      return;
    }
    _replaceActiveUndefinedFootnotesFrom(
      startOffset,
      _blockInlineResolver.takeUndefinedFootnoteReferences(),
    );
  }

  void _replaceActiveUndefinedFootnotesFrom(
    int startOffset,
    List<MarkdownFootnoteReference> replacement,
  ) {
    final List<MarkdownFootnoteReference> prev = _activeUndefinedFootnotes;
    if (prev.isEmpty) {
      _activeUndefinedFootnotes = replacement;
      return;
    }
    int keep = prev.length;
    while (keep > 0 && prev[keep - 1].span.startOffset >= startOffset) {
      keep--;
    }
    if (keep == 0) {
      _activeUndefinedFootnotes = replacement;
      return;
    }
    if (replacement.isEmpty) {
      if (keep == prev.length) {
        return;
      }
      _activeUndefinedFootnotes = freezeFreshList(copyListRange(prev, 0, keep));
      return;
    }
    final List<MarkdownFootnoteReference> merged = <MarkdownFootnoteReference>[
      for (int i = 0; i < keep; i++) prev[i],
      ...replacement,
    ];
    _activeUndefinedFootnotes = freezeFreshList(merged);
  }

  List<MarkdownFootnoteReference> _buildStreamingUndefinedFootnotes() {
    if (_settledUndefinedFootnotes == null &&
        _openListUndefinedFootnotes == null &&
        _activeUndefinedFootnotes.isEmpty) {
      return const <MarkdownFootnoteReference>[];
    }
    return _combineUndefinedFootnotes(_activeUndefinedFootnotes);
  }

  List<MarkdownFootnoteReference> _combineUndefinedFootnotes(
    List<MarkdownFootnoteReference> tailRefs,
  ) {
    final List<MarkdownFootnoteReference>? settled = _settledUndefinedFootnotes;
    final List<MarkdownFootnoteReference>? openList =
        _openListUndefinedFootnotes;
    final bool hasSettled = settled != null && settled.isNotEmpty;
    final bool hasOpenList = openList != null && openList.isNotEmpty;
    final bool hasTail = tailRefs.isNotEmpty;
    if (!hasSettled && !hasOpenList && !hasTail) {
      return const <MarkdownFootnoteReference>[];
    }
    if (!hasSettled && !hasOpenList) {
      return tailRefs;
    }
    final List<MarkdownFootnoteReference> out = <MarkdownFootnoteReference>[
      if (hasSettled) ...settled,
      if (hasOpenList) ...openList,
      if (hasTail) ...tailRefs,
    ];
    return freezeFreshList(out);
  }

  void _publishTailDocument(MarkdownOptions opts) {
    if (_footnoteResult == null && _definitions.isEmpty) {
      // No footnote section, no definition and no body reference: what
      // [_publishDefinitionsDocument] adds is empty.
      assert(_footnoteInputs == null && _footnoteBodies.isEmpty);
      _publishedActive = _activeBlocks;
      _currentDocument = createStreamingDocument(
        sourceChunks: _rawChunks,
        sourceChunkCount: _rawChunks.length,
        sourceLength: _rawLength,
        resolution: _resolution,
        options: opts,
        blocks: _buildAllBlocks(),
        markdownLayer: _publishedMarkdownLayer,
        runIndex: _publishedRunIndex,
        frontmatter: _frontmatter,
        hasBlocks: _settledBlocks.isNotEmpty || _activeBlocks.isNotEmpty,
        undefinedFootnoteReferences: _buildStreamingUndefinedFootnotes(),
        omittedRest: _publishedOmittedRest(),
      );
      return;
    }
    _publishDefinitionsDocument(opts);
  }

  /// [_publishTailDocument] once the stream holds a definition or resolved
  /// a footnote section: the section, the tables and the bodies'
  /// undefined references join the document.
  @pragma('vm:never-inline')
  void _publishDefinitionsDocument(MarkdownOptions opts) {
    _resolveFootnoteSection(opts);
    final bool definitions = !_definitions.isEmpty;
    _currentDocument = createStreamingDocument(
      sourceChunks: _rawChunks,
      sourceChunkCount: _rawChunks.length,
      sourceLength: _rawLength,
      resolution: _resolution,
      options: opts,
      blocks: _buildAllBlocks(),
      markdownLayer: _publishedMarkdownLayer,
      runIndex: _publishedRunIndex,
      frontmatter: _frontmatter,
      hasBlocks: _settledBlocks.isNotEmpty || _publishedActive.isNotEmpty,
      footnotes: _publishedFootnotes,
      undefinedFootnoteReferences: _withBodyReferences(
        _buildStreamingUndefinedFootnotes(),
      ),
      linkDefinitions: definitions
          ? _definitions.linkDefinitions
          : const <String, MarkdownLinkDefinition>{},
      abbreviations: definitions
          ? _definitions.abbreviations
          : const <String, String>{},
      omittedRest: _publishedOmittedRest(),
    );
  }

  /// The footnote definitions of the last [_resolveFootnotes].
  List<FootnoteDefinitionNode> get _publishedFootnotes =>
      _footnoteResult?.footnotes ?? const <FootnoteDefinitionNode>[];

  /// [mainRefs], the main body's undefined footnote references, joined in
  /// source order with those of the footnote bodies [_resolveFootnotes]
  /// resolved.
  @pragma('vm:prefer-inline')
  List<MarkdownFootnoteReference> _withBodyReferences(
    List<MarkdownFootnoteReference> mainRefs,
  ) {
    final FootnoteSectionResult? footnotes = _footnoteResult;
    if (footnotes == null || footnotes.undefinedFootnoteReferences.isEmpty) {
      return mainRefs;
    }
    return _joinBodyReferences(mainRefs, footnotes.undefinedFootnoteReferences);
  }

  /// [_withBodyReferences] once a body holds an undefined reference.
  @pragma('vm:never-inline')
  List<MarkdownFootnoteReference> _joinBodyReferences(
    List<MarkdownFootnoteReference> mainRefs,
    List<MarkdownFootnoteReference> bodyRefs,
  ) {
    if (mainRefs.isEmpty) {
      return bodyRefs;
    }
    final List<MarkdownFootnoteReference> merged =
        <MarkdownFootnoteReference>[...mainRefs, ...bodyRefs]..sort(
          (MarkdownFootnoteReference a, MarkdownFootnoteReference b) =>
              a.span.startOffset.compareTo(b.span.startOffset),
        );
    return freezeFreshList(merged);
  }

  /// Resolves the footnote section of the document a call publishes, as the
  /// footnote step of a full parse does after the main body
  /// (`ReusableBlockInlineResolver.resolveFootnoteSection`), and sets
  /// [_publishedActive]: [_activeBlocks] followed by the section when a
  /// definition is cited. A stream that defines no footnote has none. The
  /// last result is kept while every input it read is unchanged: the
  /// tables, the main body's totals and the order and reference counts of
  /// the cited keys.
  ///
  /// A stream that holds no definition and resolved no section, the common
  /// case, takes the check here alone.
  @pragma('vm:prefer-inline')
  void _resolveFootnotes(MarkdownOptions opts) {
    if (_footnoteResult == null && _definitions.isEmpty) {
      // What the empty case below leaves holds already: no section, no
      // inputs and no cached body.
      assert(_footnoteInputs == null && _footnoteBodies.isEmpty);
      _publishedActive = _activeBlocks;
      return;
    }
    _resolveFootnoteSection(opts);
  }

  /// [_resolveFootnotes] once a definition exists or a section was
  /// resolved.
  @pragma('vm:never-inline')
  void _resolveFootnoteSection(MarkdownOptions opts) {
    assert(() {
      debugStreamingDefinitionSteps++;
      return true;
    }());
    final Map<String, RawFootnoteDef> footnotes = _definitions.isEmpty
        ? const <String, RawFootnoteDef>{}
        : _definitions.footnoteDefinitions;
    if (footnotes.isEmpty) {
      _footnoteResult = null;
      _footnoteInputs = null;
      _footnoteBodies.clear();
      _publishedActive = _activeBlocks;
      return;
    }
    final Map<String, MarkdownLinkDefinition> links =
        _definitions.linkDefinitions;
    final Map<String, String> abbreviations = _definitions.abbreviations;
    final StringBuffer cited = StringBuffer();
    for (int i = 0; i < _citations.citedCount; i++) {
      final String key = _citations.keyAt(i);
      cited
        ..write(key)
        ..write('\u0000')
        ..write(_citations.referenceCount(key))
        ..write('\u0000');
    }
    final List<Object> inputs = <Object>[
      footnotes,
      links,
      abbreviations,
      _mainTokens,
      _mainBytes,
      cited.toString(),
      _headingInputs(),
    ];
    final Object? previous = _footnoteInputs;
    if (_footnoteResult == null ||
        previous is! List<Object> ||
        !_sameInputs(previous, inputs)) {
      final ReusableBlockInlineResolver resolver = _blockInlineResolver;
      FootnoteSectionResult result = resolver.resolveFootnoteSection(
        footnoteDefinitions: footnotes,
        linkDefinitions: links,
        abbreviations: abbreviations,
        citations: _citations,
        bodySource: _sourceHolding,
        tokensBefore: _mainTokens,
        bytesBefore: _mainBytes,
        bodyCache: _footnoteBodies,
      );
      assert(() {
        debugStreamingFootnoteBodiesResolved += resolver.lastResolvedBodies;
        return true;
      }());
      if (result.bodyHeadingCount > 0 && opts.headingSlugs) {
        // A heading in a body takes its slug after every main-body
        // heading's.
        final List<String> texts = _mainBodyHeadingTexts(opts);
        if (texts.isNotEmpty) {
          result = resolver.resolveFootnoteSection(
            footnoteDefinitions: footnotes,
            linkDefinitions: links,
            abbreviations: abbreviations,
            citations: _citations,
            bodySource: _sourceHolding,
            tokensBefore: _mainTokens,
            bytesBefore: _mainBytes,
            seedHeadingTexts: texts,
            seedHeadingCount: texts.length,
            bodyCache: _footnoteBodies,
          );
          assert(() {
            debugStreamingFootnoteBodiesResolved += resolver.lastResolvedBodies;
            return true;
          }());
        }
      }
      _footnoteResult = result;
      _footnoteInputs = inputs;
    }
    final FootnoteSectionNode? section = _footnoteResult!.section;
    _publishedActive = section == null
        ? _activeBlocks
        : freezeFreshList(<MarkdownBlockNode>[..._activeBlocks, section]);
  }

  /// What a footnote body's heading slug reads of the main body while a
  /// body holds a heading: the settled heading texts, by the list and its
  /// length (the list is only ever appended to), and the active blocks'
  /// heading texts; nothing while no body holds a heading.
  Object _headingInputs() {
    final FootnoteSectionResult? last = _footnoteResult;
    if (last == null || last.bodyHeadingCount == 0) {
      return 0;
    }
    // An empty heading has an empty text.
    final List<String> active = _activeHeadingTexts(effectiveOptions);
    return (
      _settledHeadingTexts,
      _settledHeadingTexts.length,
      active.length,
      active.join('\u0000'),
    );
  }

  static bool _sameInputs(List<Object> a, List<Object> b) {
    for (int i = 0; i < a.length; i++) {
      final Object x = a[i];
      final Object y = b[i];
      if (x is Map ? !identical(x, y) : x != y) {
        return false;
      }
    }
    return true;
  }

  /// The heading texts of the main body, which seed the heading slugs of the
  /// footnote bodies as a full parse's main body does: the settled heading
  /// texts, frozen open-list items included, then the active blocks'.
  List<String> _mainBodyHeadingTexts(MarkdownOptions opts) {
    final List<String> active = _activeHeadingTexts(opts);
    return active.isEmpty
        ? _settledHeadingTexts
        : <String>[..._settledHeadingTexts, ...active];
  }

  /// The heading texts of [_activeBlocks] that [_settledHeadingTexts] does
  /// not hold: every active block's, less the frozen items' that lead an
  /// open list.
  List<String> _activeHeadingTexts(MarkdownOptions opts) {
    final List<String> texts = <String>[];
    final List<MarkdownBlockNode> blocks = _activeBlocks;
    for (int i = 0; i < blocks.length; i++) {
      final MarkdownBlockNode block = blocks[i];
      if (i == 0 && _openListItems.isNotEmpty && block is ListNode) {
        final List<ListItemNode> items = rawListItems(block);
        for (int j = _openListItems.length; j < items.length; j++) {
          collectSettledHeadingTexts(items[j], opts, texts);
        }
      } else if (block is HeadingNode) {
        if (headingTakesGeneratedSlug(block, opts)) {
          texts.add(headingSlugBaseOf(block));
        }
      } else if (block is! ParagraphNode &&
          block is! CodeBlockNode &&
          block is! ThematicBreakNode &&
          block is! FrontmatterNode &&
          block is! FootnoteSectionNode &&
          blockContainsHeading(block)) {
        collectSettledHeadingTexts(block, opts, texts);
      }
    }
    return texts;
  }

  /// The normalized source holding [span], which lies in the text the
  /// controller holds: the tail, the frozen items' text or a settled
  /// segment, with the offset it starts at.
  ({String source, int base}) _sourceHolding(SourceSpan span) {
    final int start = span.startOffset;
    final int tailOffset = _tailOffset;
    if (start >= tailOffset) {
      return (source: _tail, base: tailOffset);
    }
    if (start >= _settledBlocksOffset) {
      return (source: _frozenText, base: _settledBlocksOffset);
    }
    _keepSegments();
    final int s = _segmentAt(start);
    return (source: _segments[s], base: _segmentStarts[s]);
  }

  /// The index of the settled segment holding [offset], below
  /// [_settledBlocksOffset].
  int _segmentAt(int offset) {
    int lo = 0;
    int hi = _segmentStarts.length;
    while (hi - lo > 1) {
      final int mid = (lo + hi) >> 1;
      if (_segmentStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// The omitted rest of the document a publish builds from the parsing
  /// state, as `MarkdownDocument.omittedRest` of `MarkdownEngine.parse`
  /// over the buffer gives it, or null when that parse leaves nothing out.
  ///
  /// It starts where the last tail parse's block parser refused a line or
  /// found the first line holding text past its stop. While a stop is
  /// recorded and that parse left nothing out, it starts at the start of
  /// the first line appended after the stop that holds a character other
  /// than a space or a tab, the spaces and tabs before that character
  /// included, and is null until such a line arrives. It ends at the end
  /// of the normalized buffer, on the line of its last character.
  SourceSpan? _publishedOmittedRest() {
    final _StopRest? stopRest = _stopRest;
    if (stopRest != null) {
      if (stopRest.startOffset < 0) {
        return null;
      }
      return SourceSpan(
        startOffset: stopRest.startOffset,
        endOffset: _tailOffset + _tail.length + _deadLength,
        startLine: stopRest.startLine,
        endLine: stopRest.endsWithLineFeed
            ? stopRest.lineAtEnd - 1
            : stopRest.lineAtEnd,
      );
    }
    if (_tailRestOffset < 0) {
      return null;
    }
    return SourceSpan(
      startOffset: _tailRestOffset,
      endOffset: _tailOffset + _tail.length,
      startLine: _tailRestLine,
      endLine: _tailRestEndLine,
    );
  }

  /// Replaces the entire stream text with [fullText], preserving already
  /// settled prefix blocks when [fullText] retains the exact settled prefix.
  ///
  /// Settled blocks it drops — including a trailing settled block that can
  /// reopen at its end (a list, an indented code block, or an open-ended
  /// block settled without a blank line after it, along with any preceding
  /// blocks settled with it in an atomic group) that it parses again — are
  /// published as a discard first (see [settledPrefixBlockCount]).
  MarkdownDocument replaceText(String fullText) {
    final MarkdownOptions opts = effectiveOptions;
    if (fullText.length > opts.maxInputLength) {
      throw RangeError.value(
        fullText.length,
        'buffer.length',
        'Input exceeds maxInputLength (${opts.maxInputLength}).',
      );
    }
    final String raw = buffer;
    final String baseText = _sawNormalization
        ? normalizeMarkdownSource(raw)
        : raw;
    final String settledPrefix = baseText.substring(0, _settledBlocksOffset);
    _isFinished = false;
    final String newNorm = normalizeMarkdownSource(fullText);
    _rawChunks = fullText.isEmpty ? <String>[] : <String>[fullText];
    _rawLength = fullText.length;
    _sawNormalization = !identical(newNorm, fullText);

    if (_settledBlocksOffset > 0 &&
        newNorm.length >= _settledBlocksOffset &&
        newNorm.startsWith(settledPrefix)) {
      if (_settledBlocks.length > _safeSettledCount) {
        _truncateSettledBlocks(_safeSettledCount);
        _settledSnapshotDirty = true;
      }
      _discardFrozenDefinitionState();
      _clearOpenList(restoreHeadings: true);
      _unsettleTrailingReopenable();
      _clearStop();
      _tail = newNorm.substring(_settledBlocksOffset);
      _textChangedFrom = _settledBlocksOffset;
      if (_fmCheckFrom >= 0) {
        if (_settledBlocksOffset == 0) {
          // Every settled block was trailing-reopenable: the parse from the
          // document start decides the opener itself.
          _clearParsingState();
          _tail = newNorm;
        } else {
          // Everything after the settled prefix is new text, so every line
          // of it is checked for a closer.
          _fmCheckFrom = _settledBlocksOffset;
          _fmNeverClosesFrom = -1;
          _fmClosesFrom = -1;
          if (_scanForFrontmatterCloser(0)) {
            _restartAtDocumentStart(newNorm);
          }
        }
      }
    } else {
      _clearParsingState();
      _tail = newNorm;
    }
    // A replaced text gets no assembled boundary table until the raw buffer
    // is next emptied: its first edit takes the exact full reparse.
    _tbReplaced = true;
    _tbValid = false;
    if (_rawLength == 0 ||
        (_tail.isEmpty && _settledBlocks.isEmpty && _openListItems.isEmpty)) {
      _reparseTailColdFallback(
        opts,
        fullSourceOverride: fullText,
        fullNormOverride: newNorm,
      );
    } else if (_reparseTail(opts)) {
      if (_endsOnFrontmatterCloser) {
        _publishFrontmatterCloserDocument(opts, normalizedSource: newNorm);
      } else {
        _resolveFootnotes(opts);
        _currentDocument = createStreamingDocument(
          source: fullText,
          options: opts,
          blocks: _buildAllBlocks(),
          markdownLayer: _publishedMarkdownLayer,
          runIndex: _publishedRunIndex,
          frontmatter: _frontmatter,
          hasBlocks: _settledBlocks.isNotEmpty || _publishedActive.isNotEmpty,
          footnotes: _publishedFootnotes,
          undefinedFootnoteReferences: _withBodyReferences(
            _buildStreamingUndefinedFootnotes(),
          ),
          linkDefinitions: _definitions.isEmpty
              ? const <String, MarkdownLinkDefinition>{}
              : _definitions.linkDefinitions,
          abbreviations: _definitions.isEmpty
              ? const <String, String>{}
              : _definitions.abbreviations,
          normalizedSource: newNorm,
          omittedRest: _publishedOmittedRest(),
        );
      }
    }
    _textRevisions = _textRevisions.afterReplacing(
      baseText,
      newNorm,
      _currentDocument.blocks,
    );
    _notifyListeners();
    return _currentDocument;
  }

  /// Moves trailing settled blocks that can reopen at their end (a list, an
  /// indented code block, or an open-ended block settled without a blank line
  /// after it, plus any preceding blocks settled with them in an atomic group)
  /// back into the tail so [replaceText] parses them again with the replaced
  /// text after them.
  void _unsettleTrailingReopenable() {
    int target = _settledBlocks.length;
    while (target > 0 && _isReopenableAtEnd(target - 1)) {
      target--;
    }
    if (target == _settledBlocks.length) {
      return;
    }
    _unsettleFrom(target, keepText: false);
  }

  /// Moves settled blocks from [target], the first block of a settled run,
  /// on back into the tail: the parsing state and the definition state
  /// below the tail end where the run starts. With [keepText], frozen
  /// open-list items join the tail first and the run's text and every
  /// settled text after it are put back before the tail, so the next tail
  /// parse reads them again; without it, the caller replaces the tail.
  void _unsettleFrom(int target, {required bool keepText}) {
    assert(
      target == 0 ||
          (_settledMeta[_metaStride * target + _metaFlags] & _flagCutBefore) !=
              0,
      'settled blocks unsettled from a block that starts no settled run',
    );
    final int at = _metaStride * target;
    final int offsetBefore = _settledMeta[at + _metaOffsetBefore];
    final int lineBefore = _settledMeta[at + _metaLineBefore];
    final int headingsBefore = _settledMeta[at + _metaHeadingsBefore];
    final bool afterBlankBefore =
        (_settledMeta[at + _metaFlags] & _flagAfterBlankBefore) != 0;
    if (keepText && _openListItems.isNotEmpty) {
      _unfreezeOpenList();
    }
    final String text = keepText ? _settledTextFrom(offsetBefore) : '';
    _truncateSettledBlocks(target);
    _settledSnapshotDirty = true;
    if (_safeSettledCount > target) {
      _safeSettledCount = target;
    }
    _settledBlocksOffset = offsetBefore;
    _settledBlocksLine = lineBefore;
    _settledBlocksAfterBlank = afterBlankBefore;
    if (_settledHeadingTexts.length > headingsBefore) {
      _settledHeadingTexts = _newSettledHeadingTexts()
        ..addAll(_settledHeadingTexts.take(headingsBefore));
    }
    final List<MarkdownFootnoteReference>? settledRefs =
        _settledUndefinedFootnotes;
    if (settledRefs != null && settledRefs.isNotEmpty) {
      while (settledRefs.isNotEmpty &&
          settledRefs.last.span.startOffset >= offsetBefore) {
        settledRefs.removeLast();
      }
      if (settledRefs.isEmpty) {
        _settledUndefinedFootnotes = null;
      }
    }
    _truncateDefinitionState(target, offsetBefore);
    if (keepText) {
      _tail = '$text$_tail';
      _fastTailKind = _fastNone;
      _advanceTailGroup();
    }
  }

  /// Ends the definition state below the tail at settled block [target],
  /// which starts at [offset]: the settled definitions, the readers, the
  /// citations and the settled text from there on are taken back, and the
  /// boundary records past [offset] dropped.
  void _truncateDefinitionState(int target, int offset) {
    _definitions.truncateSettled(offset);
    _readers.truncateFrom(target);
    if (_settledCitations.any((_Citation c) => c.offset >= offset)) {
      final List<_Citation> kept = <_Citation>[];
      for (final _Citation c in _settledCitations) {
        if (c.offset < offset) {
          kept.add(c);
        } else {
          _citations.remove(c.key, c.position);
        }
      }
      _settledCitations = kept;
    }
    while (_segmentStarts.isNotEmpty && _segmentStarts.last >= offset) {
      _segmentStarts.removeLast();
      _segments.removeLast();
      _segmentLengths.removeLast();
    }
    if (_segments.isNotEmpty) {
      final int last = _segments.length - 1;
      final int start = _segmentStarts[last];
      if (start + _segmentLengths[last] > offset) {
        _segments[last] = _segments[last].substring(0, offset - start);
        _segmentLengths[last] = offset - start;
      }
    }
    _tbTruncate(offset);
  }

  /// Takes the settled table back to what the settle that ended at
  /// [offset] left, or to the start of the document, so the next tail
  /// parse, which starts at [offset], records every line after it once. A
  /// parse from the document start records its first line itself.
  void _tbTruncate(int offset) {
    if (offset == 0) {
      _tbN = 0;
      _tbHorizon = -1;
    } else {
      while (_tbN > 0 && _tb[(_tbN - 1) * boundaryRecordStride] > offset) {
        _tbN--;
      }
      if (_tbHorizon > offset) {
        _tbHorizon = offset;
      }
    }
  }

  /// The settled normalized text from [offset] to [_settledBlocksOffset].
  String _settledTextFrom(int offset) {
    if (offset >= _settledBlocksOffset) {
      return '';
    }
    _keepSegments();
    final int first = _segmentAt(offset);
    final StringBuffer out = StringBuffer(
      _segments[first].substring(
        offset - _segmentStarts[first],
        _segmentLengths[first],
      ),
    );
    for (int s = first + 1; s < _segments.length; s++) {
      out.write(_segmentText(s));
    }
    return out.toString();
  }

  /// Takes each citation of [list] out of [_citations].
  void _removeCitations(List<_Citation> list) {
    for (final _Citation c in list) {
      _citations.remove(c.key, c.position);
    }
  }

  /// Adds the registered citations [logs] read to [out].
  static void _collectCitations(
    List<List<ResolutionLogEntry>?> logs,
    List<_Citation> out,
  ) {
    for (int i = 0; i < logs.length; i++) {
      final List<ResolutionLogEntry>? log = logs[i];
      if (log == null) {
        continue;
      }
      for (final ResolutionLogEntry entry in log) {
        if (entry is FootnoteCitationRead && entry.position >= 0) {
          out.add((
            key: entry.key,
            position: entry.position,
            offset: entry.offset,
            number: entry.number,
            occurrence: entry.occurrence,
          ));
        }
      }
    }
  }

  /// Moves the tail's citations before [offset] into [target], and returns
  /// [target].
  List<_Citation> _takeTailCitationsBefore(int offset, List<_Citation> target) {
    if (_tailCitations.isEmpty) {
      return target;
    }
    final List<_Citation> kept = <_Citation>[];
    for (final _Citation c in _tailCitations) {
      if (c.offset < offset) {
        target.add(c);
      } else {
        kept.add(c);
      }
    }
    _tailCitations = kept;
    return target;
  }

  /// Whether raw block [raw] of the last tail resolution holds text that
  /// differs from its source.
  bool _tailDecoded(int raw) {
    final int at = raw * resolutionUseStride + resolutionFlagsSlot;
    return at < _tailUse.length && (_tailUse[at] & resolutionDecodedFlag) != 0;
  }

  /// The log of raw block [raw] of the last tail resolution.
  List<ResolutionLogEntry>? _tailLog(int raw) =>
      raw < _tailLogs.length ? _tailLogs[raw] : null;

  /// Whether raw block [raw] of the last tail resolution refused an
  /// expansion or stopped on the token budget.
  bool _tailRefused(int raw) {
    final int at = raw * resolutionUseStride + resolutionFlagsSlot;
    return at < _tailUse.length && (_tailUse[at] & resolutionRefusedFlag) != 0;
  }

  /// Sets the log of settled block [index] ([_settledLogs]).
  @pragma('vm:prefer-inline')
  void _setSettledLog(int index, List<ResolutionLogEntry>? log) {
    if (log == null) {
      if (index < _settledLogs.length) {
        _settledLogs[index] = null;
      }
      return;
    }
    while (_settledLogs.length < index) {
      _settledLogs.add(null);
    }
    if (_settledLogs.length == index) {
      _settledLogs.add(log);
    } else {
      _settledLogs[index] = log;
    }
  }

  /// Whether settled block [block] starts a settled run.
  @pragma('vm:prefer-inline')
  bool _startsRun(int block) =>
      block == 0 ||
      (_settledMeta[_metaStride * block + _metaFlags] & _flagCutBefore) != 0;

  /// The block after the settled run that starts at [block]: the first
  /// block of the next run, or the settled count.
  int _runEndBlock(int block) {
    final int settled = _settledBlocks.length;
    int b = block + 1;
    while (b < settled && !_startsRun(b)) {
      b++;
    }
    return b;
  }

  /// The offset settled block [block], or the frozen items or the tail when
  /// [block] is the settled count, starts at.
  int _offsetBeforeBlock(int block) => block < _settledBlocks.length
      ? _settledMeta[_metaStride * block + _metaOffsetBefore]
      : _settledBlocksOffset;

  /// The settled normalized text from [start] to [end].
  String _settledText(int start, int end) {
    _keepSegments();
    int s = _segmentAt(start);
    int base = _segmentStarts[s];
    String segment = _segments[s];
    int length = _segmentLengths[s];
    if (end <= base + length) {
      return segment.substring(start - base, end - base);
    }
    final StringBuffer out = StringBuffer(
      segment.substring(start - base, length),
    );
    for (s++; s < _segments.length; s++) {
      base = _segmentStarts[s];
      segment = _segments[s];
      length = _segmentLengths[s];
      if (end <= base + length) {
        out.write(segment.substring(0, end - base));
        break;
      }
      out.write(_segmentText(s));
    }
    return out.toString();
  }

  /// The index in [_settledCitations] of the first citation at or past
  /// [offset], a settled offset at which a settled run starts: every
  /// citation of the runs before it lies before it.
  int _settledCitationAt(int offset) {
    final List<_Citation> list = _settledCitations;
    int lo = 0;
    int hi = list.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (list[mid].offset < offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Marks a settled block no run reaches.
  static const int _noReach = 0x7FFFFFFF;

  /// Resolves again, in source order, the settled runs and frozen items
  /// that read a label whose answer [changes] changed, and returns whether
  /// the tail must be parsed again.
  ///
  /// A run whose resolution reads what it read before and uses what it
  /// used is kept; one whose blocks keep their kinds and spans is written
  /// in place ([_resolveRunAgain]). A run written in place whose footnote
  /// citations moved changes the numbers or occurrences of later
  /// citations, and one whose heading texts changed may change the slugs
  /// of later headings: the runs holding them join the work
  /// ([_addRenumberedRuns], [_addResluggedRuns]), which stays in source
  /// order since each lies after the run that added it. A run whose token
  /// or expanded-byte use changed reaches the first later block a budget
  /// rule names ([StreamBudgetPrefix.replaceRun]). The runs a change
  /// reaches that cannot be written in place, every run from the first
  /// block a budget rule names on, and frozen items that read a changed
  /// label, whose citations or slugs moved or whose budget totals a rule
  /// reaches join the tail.
  ///
  /// A key that became effective was read by no unit, since a resolution
  /// logs only the abbreviations it applied, so its readers are found in
  /// the text ([_addAbbreviationCandidates]).
  bool _resolveReadersAgain(StreamDefinitionChanges changes) {
    final List<int> runs = <int>[];
    bool frozen = false;
    for (final int unit in _readers.unitsReading(changes)) {
      if (unit >= _frozenUnit) {
        frozen = true;
      } else {
        runs.add(_runStartOf(unit));
      }
    }
    for (final String key in changes.newlyEffectiveAbbreviationKeys) {
      if (_addAbbreviationCandidates(key, runs)) {
        frozen = true;
      }
    }
    if (runs.length > 1) {
      runs.sort();
    }
    int reach = _noReach;
    int last = -1;
    // The runs whose heading slugs moved: they are written again whatever
    // they read.
    final Set<int> reslugged = <int>{};
    for (int i = 0; i < runs.length; i++) {
      final int run = runs[i];
      if (run == last) {
        continue;
      }
      last = run;
      if (run >= reach) {
        break;
      }
      final _RunOutcome outcome = _resolveRunAgain(
        run,
        changes,
        slugsMoved: reslugged.contains(run),
      );
      if (outcome.reach < reach) {
        reach = outcome.reach;
      }
      if (outcome.citationsMoved && _addRenumberedRuns(run, runs, i + 1)) {
        frozen = true;
      }
      final List<String>? headingsWere = outcome.headingsWere;
      if (headingsWere != null &&
          _addResluggedRuns(
            headingsWere,
            outcome.headingsFrom,
            outcome.headingsTo,
            runs,
            i + 1,
            reslugged,
          )) {
        frozen = true;
      }
    }
    final int settled = _settledBlocks.length;
    assert(
      _settledCitationsCurrent(reach < settled ? reach : settled),
      'a settled citation shows a footnote number or occurrence it no longer '
      'has',
    );
    if (reach < settled) {
      assert(() {
        debugStreamingDefinitionDiscards++;
        return true;
      }());
      _unsettleFrom(reach, keepText: true);
      return true;
    }
    if (_openListItems.isNotEmpty && (frozen || reach == settled)) {
      assert(() {
        debugStreamingDefinitionDiscards++;
        return true;
      }());
      _unfreezeOpenList();
      return true;
    }
    return false;
  }

  /// Inserts into [runs], in order among its entries from [from] on, the
  /// first block of each settled run after settled run [run] holding a
  /// citation whose number or occurrence is no longer the one it resolved
  /// with, and returns whether a frozen item holds one.
  ///
  /// A citation's number is the rank of its key's first citation and its
  /// occurrence the count of its key's citations before it
  /// ([FootnoteCitationOrder]), so citations [run] added, removed or moved
  /// reach only the citations after its start, and those of [run] itself
  /// were registered afresh.
  bool _addRenumberedRuns(int run, List<int> runs, int from) {
    final List<_Citation> settled = _settledCitations;
    int added = -1;
    for (
      int c = _settledCitationAt(_offsetBeforeBlock(_runEndBlock(run)));
      c < settled.length;
      c++
    ) {
      final _Citation citation = settled[c];
      if (!_showsCurrentNumber(citation)) {
        final int moved = _runStartOf(_blockAt(citation.offset));
        if (moved == added) {
          continue;
        }
        added = moved;
        _insertRun(runs, from, moved);
      }
    }
    if (_openListItems.isNotEmpty) {
      for (final _Citation citation in _frozenCitations) {
        if (!_showsCurrentNumber(citation)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Inserts [run] into [runs], in order among its entries from [from] on,
  /// unless it is there.
  static void _insertRun(List<int> runs, int from, int run) {
    int lo = from;
    int hi = runs.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (runs[mid] < run) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == runs.length || runs[lo] != run) {
      runs.insert(lo, run);
    }
  }

  /// Inserts into [runs], in order among its entries from [from] on, and
  /// into [reslugged], the first block of each settled run whose heading
  /// slugs moved when the settled heading texts [from0] to [to0] of a run
  /// changed from [was] to [_settledHeadingTexts], and returns whether a
  /// frozen item holds such a heading.
  ///
  /// A slug is its heading text's base with the count of earlier slugs
  /// that took it, so the slugs are replayed over the texts, both lists
  /// together from [from0] on; the run's own headings took theirs when it
  /// was resolved.
  bool _addResluggedRuns(
    List<String> was,
    int from0,
    int to0,
    List<int> runs,
    int from,
    Set<int> reslugged,
  ) {
    final List<String> now = _settledHeadingTexts;
    assert(was.length == now.length, 'heading texts written over others');
    final MarkdownSlugStyle style = effectiveOptions.headingSlugStyle;
    final List<String?>? memo = settledSlugBaseMemo[now];
    String baseOf(List<String> texts, int i) {
      if (identical(texts, now) && memo != null) {
        while (memo.length <= i) {
          memo.add(null);
        }
        return memo[i] ??= slugifyHeadingText(texts[i], style: style);
      }
      return slugifyHeadingText(texts[i], style: style);
    }

    final HeadingSlugGenerator next = HeadingSlugGenerator(style: style);
    for (int i = 0; i < from0; i++) {
      generateSlugFromBase(next, baseOf(now, i));
    }
    final HeadingSlugGenerator prior = next.clone();
    final int settledHeadings = _openListItems.isNotEmpty
        ? _openListHeadingsBefore
        : now.length;
    bool frozen = false;
    int added = -1;
    for (int i = from0; i < now.length; i++) {
      final String before = generateSlugFromBase(
        prior,
        i < to0 ? slugifyHeadingText(was[i], style: style) : baseOf(now, i),
      );
      final String after = generateSlugFromBase(next, baseOf(now, i));
      if (i < to0 || before == after) {
        continue;
      }
      if (i >= settledHeadings) {
        frozen = true;
        break;
      }
      final int run = _runStartOf(_blockHoldingHeading(i));
      if (run == added) {
        continue;
      }
      added = run;
      reslugged.add(run);
      _insertRun(runs, from, run);
    }
    return frozen;
  }

  /// The settled block holding settled heading [heading]: the last block
  /// with no more headings before it.
  int _blockHoldingHeading(int heading) {
    int lo = 0;
    int hi = _settledBlocks.length;
    while (hi - lo > 1) {
      final int mid = (lo + hi) >> 1;
      if (_settledMeta[_metaStride * mid + _metaHeadingsBefore] <= heading) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Writes [texts], the heading texts of a settled run resolved again in
  /// place, over the settled heading texts from [from], into a new list:
  /// a slug batch keeps the list it was seeded with, so a published heading
  /// whose slug is not read yet still takes the one its document gives.
  void _writeHeadingTexts(int from, List<String> texts) {
    final List<String> was = _settledHeadingTexts;
    final List<String> now = _newSettledHeadingTexts()..addAll(was);
    final List<String?>? wasMemo = settledSlugBaseMemo[was];
    final List<String?> memo = settledSlugBaseMemo[now]!;
    if (wasMemo != null) {
      memo.addAll(wasMemo);
    }
    for (int i = 0; i < texts.length; i++) {
      final int at = from + i;
      if (now[at] != texts[i]) {
        now[at] = texts[i];
        if (at < memo.length) {
          memo[at] = null;
        }
      }
    }
    _settledHeadingTexts = now;
  }

  /// Whether [citation] holds the number and occurrence [_citations] gives
  /// it now.
  bool _showsCurrentNumber(_Citation citation) =>
      _citations.numberOf(citation.key) == citation.number &&
      _citations.occurrenceOf(citation.key, citation.position) ==
          citation.occurrence;

  /// Whether every citation of the settled blocks before block [end] holds
  /// the number and occurrence [_citations] gives it now; checked in debug
  /// builds.
  bool _settledCitationsCurrent(int end) {
    final int to = end < _settledBlocks.length
        ? _settledMeta[_metaStride * end + _metaOffsetBefore]
        : _noReach;
    for (final _Citation citation in _settledCitations) {
      if (citation.offset >= to) {
        break;
      }
      if (!_showsCurrentNumber(citation)) {
        return false;
      }
    }
    return true;
  }

  /// Adds to [runs] the first block of each settled run that may apply
  /// abbreviation [key], and returns whether the frozen items may: a run
  /// or the frozen items' text holds the key, or a block whose text
  /// differs from its source resolves to hold it: one flagged
  /// [resolutionDecodedFlag], or one whose source holds a `\|`, the source
  /// of an unescaped pipe. A key holds no line feed, so no match spans text
  /// from two runs.
  bool _addAbbreviationCandidates(String key, List<int> runs) {
    _keepSegments();
    for (int s = 0; s < _segments.length; s++) {
      final String segment = _segmentText(s);
      final int base = _segmentStarts[s];
      int from = 0;
      while (from < segment.length) {
        final int at = segment.indexOf(key, from);
        if (at < 0) {
          break;
        }
        final int run = _runStartOf(_blockAt(base + at));
        runs.add(run);
        final int next = _offsetBeforeBlock(_runEndBlock(run)) - base;
        from = next > at ? next : at + 1;
      }
      from = 0;
      while (from < segment.length) {
        final int at = _escapedPipeFrom(segment, from);
        if (at < 0) {
          break;
        }
        final int run = _runStartOf(_blockAt(base + at));
        final int end = _runEndBlock(run);
        if (_runTextHolds(run, end, key)) {
          runs.add(run);
        }
        final int next = _offsetBeforeBlock(end) - base;
        from = next > at ? next : at + 1;
      }
    }
    bool frozen = false;
    for (final int unit in _readers.decodedUnits) {
      if (unit >= _frozenUnit) {
        frozen = true;
        continue;
      }
      final int run = _runStartOf(unit);
      if (_runTextHolds(run, _runEndBlock(run), key)) {
        runs.add(run);
      }
    }
    if (frozen || _openListItems.isEmpty) {
      return frozen;
    }
    final String frozenText = _frozenText;
    return frozenText.contains(key) || _escapedPipeFrom(frozenText, 0) >= 0;
  }

  /// Whether a settled block from [run] to [end] resolved to text that
  /// holds [key].
  bool _runTextHolds(int run, int end, String key) {
    for (int b = run; b < end; b++) {
      if (_settledBlocks[b].toPlainText().contains(key)) {
        return true;
      }
    }
    return false;
  }

  /// The first offset at or after [from] in [source] of a `\|`, the source
  /// of an unescaped pipe in resolved text, or -1. A table cell's text drops
  /// the backslash, so a key holding `|` can match a cell whose source does
  /// not hold it. A tab's pad never reaches text an abbreviation applies
  /// to: it survives only in code content.
  static int _escapedPipeFrom(String source, int from) =>
      source.indexOf(r'\|', from);

  /// Resolves settled run [b0] again on its own, with the seeds a tail parse
  /// starting at it takes and the current definitions, and returns what the
  /// change reaches ([_RunOutcome]).
  ///
  /// - A resolution that read what the run read before, refused nothing
  ///   either time, used what the run used and gave its headings the
  ///   run's texts made the same blocks: the run is kept, and nothing is
  ///   announced, unless [slugsMoved] says an earlier heading moved the
  ///   slugs of the run's own.
  /// - A resolution whose top-level blocks have the kinds and spans of the
  ///   run's, and as many headings, is written in place: the blocks keep
  ///   their ids, nested ones included ([FallbackIdCarryOver.inPlace]), and
  ///   a published block that changed is announced through the discard
  ///   pair. Its use goes into [_budget], which names the first later block
  ///   a rise or a fall can change; frozen items take the same rules after
  ///   the settled blocks ([_frozenBudgetReached]). Its heading texts go
  ///   into a new settled heading list ([_writeHeadingTexts]).
  /// - Otherwise the change reaches the run itself.
  ///
  /// The citations the run registered leave the citation order before the
  /// resolution, which registers its own.
  _RunOutcome _resolveRunAgain(
    int b0,
    StreamDefinitionChanges changes, {
    required bool slugsMoved,
  }) {
    final MarkdownOptions opts = effectiveOptions;
    final int b1 = _runEndBlock(b0);
    final int at0 = _metaStride * b0;
    final int start = _settledMeta[at0 + _metaOffsetBefore];
    final int end = _offsetBeforeBlock(b1);
    final String text = _settledText(start, end);
    assert(
      text == _normalizedBuffer().substring(start, end),
      'a settled run\'s text is not the buffer\'s',
    );
    assert(() {
      debugStreamingReresolvedRuns++;
      debugStreamingReresolveUnits += text.length;
      return true;
    }());
    final int citFrom = _settledCitationAt(start);
    final int citTo = _settledCitationAt(end);
    for (int i = citFrom; i < citTo; i++) {
      final _Citation c = _settledCitations[i];
      _citations.remove(c.key, c.position);
    }

    final ReusableNormalizedBlockParser bp = _sliceParser;
    final Phase1Result phase1 = bp.parse(
      text,
      baseOffset: start,
      baseLine: _settledMeta[at0 + _metaLineBefore],
      afterBlank: (_settledMeta[at0 + _metaFlags] & _flagAfterBlankBefore) != 0,
      idPrefix: _takeSliceIdPrefix(),
      recordAfter: end,
      blocksBefore: _totalAfter(b0, _metaBlocksOpened),
      topSlotsBefore: _totalAfter(b0, _metaTopSlots),
      reportBlockUse: true,
      keySeed: _definitions.keySeedAt(start),
    );
    assert(() {
      final ({int links, int abbreviations}) settled = _definitions
          .settledCountsIn(start, end);
      return settled.links == phase1.linkDefinitions.length &&
          settled.abbreviations == bp.lastAbbreviationLog.length;
    }(), 'a settled run resolved again takes other definitions than it did');

    final List<MarkdownBlockNode> prev = _settledBlocks.sublist(b0, b1);
    bool oldRefused = false;
    bool oldLogged = true;
    for (int b = b0; b < b1; b++) {
      final int flags = _settledMeta[_metaStride * b + _metaFlags];
      oldRefused = oldRefused || _budget.isRefused(b);
      oldLogged = oldLogged && (flags & _flagUnlogged) == 0;
    }
    final int tokensBefore = _tokensBefore(b0);
    final int bytesBefore = _bytesBefore(b0);
    final int headingsBefore = _settledMeta[at0 + _metaHeadingsBefore];
    final ReusableBlockInlineResolver resolver = _sliceInlineResolver;
    final (Phase2Result phase2, Int32List records) = resolver.parseStreaming(
      phase1,
      _sliceRecords,
      blockUse: bp.lastBlockUse!,
      seedHeadingTexts: opts.headingSlugs && headingsBefore > 0
          ? _settledHeadingTexts
          : null,
      seedHeadingCount: headingsBefore,
      tokensBefore: tokensBefore,
      bytesBefore: bytesBefore,
      linkDefinitionsOverride: _definitions.linkDefinitions,
      footnoteDefinitionsOverride: _definitions.footnoteDefinitions,
      abbreviationsOverride: _definitions.abbreviations,
      citations: _citations,
      idCarryOver: FallbackIdCarryOver.inPlace(
        prevBlocks: prev,
        abbreviationsUnchanged: changes.abbreviationKeys.isEmpty,
        oldWithinBudgets: !oldRefused,
      ),
    );
    _sliceRecords = records;
    final List<List<ResolutionLogEntry>?> logs = resolver.lastLogs;
    final Int32List use = resolver.lastInlineUse;
    final List<_Citation> fresh = <_Citation>[];
    _collectCitations(logs, fresh);
    final List<MarkdownBlockNode> blocks = phase2.blocks;

    // A settle records the headings of a parse that may hold a heading under
    // slugs, so a resolution that holds none has none to compare.
    final List<String> texts = <String>[];
    if (_mayRecordHeadings(phase1, opts)) {
      for (final MarkdownBlockNode block in blocks) {
        _collectHeadingTexts(block, opts, texts);
      }
    }
    final int headingsTo = b1 < _settledBlocks.length
        ? _settledMeta[_metaStride * b1 + _metaHeadingsBefore]
        : (_openListItems.isNotEmpty
              ? _openListHeadingsBefore
              : _settledHeadingTexts.length);
    if (!_sameKindsAndSpans(prev, blocks) ||
        texts.length != headingsTo - headingsBefore ||
        (opts.resolveHtml && !_foldKeepsRunInPlace(b0, b1, blocks))) {
      // The run's old citations are out of the order; its new ones leave it
      // too, and the run joins the tail.
      _removeCitations(fresh);
      return (
        reach: b0,
        citationsMoved: false,
        headingsWere: null,
        headingsFrom: 0,
        headingsTo: 0,
      );
    }
    bool sameTexts = true;
    for (int i = 0; sameTexts && i < texts.length; i++) {
      sameTexts = texts[i] == _settledHeadingTexts[headingsBefore + i];
    }

    // Each block's own use, from the totals after it, and whether the raw
    // block it is the first block of refused, as [_budget] holds them.
    final Int32List own = Int32List(blocks.length * resolutionUseStride);
    bool sameUse = true;
    int tokensAt = tokensBefore;
    int bytesAt = bytesBefore;
    for (int k = 0; k < blocks.length; k++) {
      final int r = k * streamBlockRecordStride;
      final int o = k * resolutionUseStride;
      final int tokens = records[r + streamTokensAfterSlot];
      final int bytes = records[r + streamBytesAfterSlot];
      own[o + resolutionTokensSlot] = tokens - tokensAt;
      own[o + resolutionBytesSlot] = bytes - bytesAt;
      tokensAt = tokens;
      bytesAt = bytes;
      final int raw = records[r + streamRawBlockSlot];
      if (k == 0 ||
          records[r - streamBlockRecordStride + streamRawBlockSlot] != raw) {
        final int flags = raw * resolutionUseStride + resolutionFlagsSlot;
        if (flags < use.length && (use[flags] & resolutionRefusedFlag) != 0) {
          own[o + resolutionFlagsSlot] = resolutionRefusedFlag;
        }
      }
      if (own[o + resolutionTokensSlot] != _budget.tokensOf(b0 + k) ||
          own[o + resolutionBytesSlot] != _budget.bytesOf(b0 + k)) {
        sameUse = false;
      }
    }
    bool newRefused = false;
    for (
      int i = resolutionFlagsSlot;
      i < use.length;
      i += resolutionUseStride
    ) {
      newRefused = newRefused || (use[i] & resolutionRefusedFlag) != 0;
    }
    if (sameUse &&
        sameTexts &&
        !slugsMoved &&
        oldLogged &&
        !oldRefused &&
        !newRefused &&
        _sameReads(b0, b1, logs)) {
      assert(() {
        debugStreamingKeptRuns++;
        for (int k = 0; k < blocks.length; k++) {
          if (!blockContentEqualsNoHash(prev[k], blocks[k])) {
            return false;
          }
        }
        return true;
      }(), 'a settled run whose reads are unchanged resolved to other blocks');
      return (
        reach: _noReach,
        citationsMoved: false,
        headingsWere: null,
        headingsFrom: 0,
        headingsTo: 0,
      );
    }

    final int tokensWere = _tokensBefore(b1);
    final int bytesWere = _bytesBefore(b1);
    final int reached = _writeRunInPlace(
      b0,
      blocks,
      records,
      logs,
      use,
      own,
      phase2,
      start,
      end,
    );
    bool citationsMoved = citTo - citFrom != fresh.length;
    for (int i = 0; !citationsMoved && i < fresh.length; i++) {
      final _Citation was = _settledCitations[citFrom + i];
      citationsMoved =
          was.key != fresh[i].key || was.position != fresh[i].position;
    }
    _settledCitations.replaceRange(citFrom, citTo, fresh);
    int reach = reached >= 0 ? _runStartOf(reached) : _noReach;
    final int tokenDelta = _tokensBefore(b1) - tokensWere;
    final int byteDelta = _bytesBefore(b1) - bytesWere;
    if (_openListItems.isNotEmpty &&
        (tokenDelta != 0 || byteDelta != 0) &&
        _frozenBudgetReached(tokenDelta, byteDelta) &&
        reach == _noReach) {
      reach = _settledBlocks.length;
    }
    List<String>? headingsWere;
    if (!sameTexts) {
      headingsWere = _settledHeadingTexts;
      _writeHeadingTexts(headingsBefore, texts);
    }
    return (
      reach: reach,
      citationsMoved: citationsMoved,
      headingsWere: headingsWere,
      headingsFrom: headingsBefore,
      headingsTo: headingsTo,
    );
  }

  /// Whether [tokenDelta] and [byteDelta], the change of a settled run's
  /// use the budget prefix already holds, reach the frozen open-list items,
  /// which follow every settled block: after a fall, when their resolution
  /// refused; after a rise, when their total after them reaches a limit, as
  /// [StreamBudgetPrefix.replaceRun] judges a block.
  bool _frozenBudgetReached(int tokenDelta, int byteDelta) {
    final MarkdownBudgets budgets = effectiveOptions.effectiveBudgets;
    return ((tokenDelta < 0 || byteDelta < 0) && _frozenRefused) ||
        (tokenDelta > 0 && _tokensBeforeTail >= budgets.maxTokens) ||
        (byteDelta > 0 && _bytesBeforeTail > budgets.maxOutputBytes);
  }

  /// A fresh id prefix for the blocks a settled run resolved again on its
  /// own makes that match no previous block: a tail group of its own, so
  /// no id it gives is taken.
  String _takeSliceIdPrefix() {
    final int group = ++_tailGroupId;
    return group < _settledIdPrefixes.length
        ? _settledIdPrefixes[group]
        : 's$group-';
  }

  /// Under `resolveHtml`, whether settled run [b0] to [b1] resolved again
  /// as [blocks] can be written in place for the fold: the run refolded
  /// from the cursor's state before it leaves the state after it as it was.
  ///
  /// That holds when the stream is at base before the run and after it, no
  /// run of the fold touches it, and each of [blocks] folded from base maps
  /// back to itself. A settled run the fold holds off base is fed to the
  /// run around it, where a definition can change what it feeds (a full
  /// reference that turns into a link under an open raw `<a>` is fed as
  /// tokens), so the state after it is not kept: the run is parsed again.
  bool _foldKeepsRunInPlace(int b0, int b1, List<MarkdownBlockNode> blocks) {
    final HtmlStreamFold? fold = _fold;
    if (fold != null && !fold.runIndex.isEmpty) {
      // The cursor stands after the blocks before [_foldKept] alone.
      if (b1 > _foldKept) {
        return false;
      }
      for (final HtmlFoldRun run in fold.runIndex.runs) {
        final int top = run.homePath.isEmpty
            ? run.markdownStart
            : run.homePath[0];
        final int end = run.homePath.isEmpty ? run.markdownEnd : top + 1;
        if (top < b1 && end > b0) {
          return false;
        }
      }
    }
    if (!_anyHoldsRawHtml(blocks, 0)) {
      return true;
    }
    return foldMarkdownLayer(
      blocks,
      options: effectiveOptions,
      sourceOf: () => '',
      holdsRawHtml: (int index) => blockHoldsRawHtml(blocks[index]),
      nextId: _nextFoldId,
      mapRuns: false,
    ).runIndex.isEmpty;
  }

  /// Whether [next] holds as many blocks as [prev], each of the same kind
  /// and span as the block at its index.
  static bool _sameKindsAndSpans(
    List<MarkdownBlockNode> prev,
    List<MarkdownBlockNode> next,
  ) {
    if (prev.length != next.length) {
      return false;
    }
    for (int k = 0; k < prev.length; k++) {
      if (prev[k].runtimeType != next[k].runtimeType ||
          prev[k].span != next[k].span) {
        return false;
      }
    }
    return true;
  }

  /// Whether [logs], the reads of settled run [b0] to [b1] resolved again,
  /// are the reads the run's blocks logged, entry by entry.
  bool _sameReads(int b0, int b1, List<List<ResolutionLogEntry>?> logs) {
    final List<ResolutionLogEntry> was = <ResolutionLogEntry>[
      for (int b = b0; b < b1 && b < _settledLogs.length; b++)
        ...?_settledLogs[b],
    ];
    final List<ResolutionLogEntry> now = <ResolutionLogEntry>[
      for (final List<ResolutionLogEntry>? log in logs) ...?log,
    ];
    return resolutionLogsEqual(was, now);
  }

  /// Writes [blocks], settled run [b0] resolved again with [records],
  /// [logs] and [use] by [phase2], over the run, which spans [start] to
  /// [end]: the blocks, their flags and logs, the labels they read, the
  /// run's undefined footnote references, and each block's own use [own]
  /// into [_budget]. A published block replaced is announced through the
  /// discard pair. Returns the first later settled block the change of use
  /// can reach, or -1 ([StreamBudgetPrefix.replaceRun]).
  int _writeRunInPlace(
    int b0,
    List<MarkdownBlockNode> blocks,
    Int32List records,
    List<List<ResolutionLogEntry>?> logs,
    Int32List use,
    Int32List own,
    Phase2Result phase2,
    int start,
    int end,
  ) {
    assert(() {
      debugStreamingReplacedRuns++;
      return true;
    }());
    if (_settledShared) {
      _settledBlocks = List<MarkdownBlockNode>.of(_settledBlocks);
      _settledShared = false;
    }
    // The run is at base ([_foldKeepsRunInPlace]): each block is its own
    // fold-layer node, from the run's index in the fold layer on.
    final List<MarkdownBlockNode>? foldSettled = _foldSettled;
    final int foldAt = foldSettled == null
        ? b0
        : _fold!.runIndex.foldIndexOf(b0);
    if (foldAt < _publishedSettledCount) {
      _discardPending = true;
    }
    if (foldSettled != null && foldAt < foldSettled.length) {
      if (foldAt < _foldSettledSlugsUpTo) {
        _foldSettledSlugs = null;
        _foldSettledSlugsUpTo = 0;
      }
      final List<MarkdownBlockNode> nodes = _foldSettledShared
          ? List<MarkdownBlockNode>.of(foldSettled)
          : foldSettled;
      _foldSettled = nodes;
      _foldSettledShared = false;
      for (int k = 0; k < blocks.length && foldAt + k < nodes.length; k++) {
        nodes[foldAt + k] = blocks[k];
      }
      _foldSettledDirty = true;
    }
    _writeFoldInPlace(b0, blocks);
    _settledSnapshotDirty = true;
    for (int k = 0; k < blocks.length; k++) {
      final int index = b0 + k;
      final int r = k * streamBlockRecordStride;
      final int raw = records[r + streamRawBlockSlot];
      final bool firstOfRaw =
          k == 0 ||
          records[r - streamBlockRecordStride + streamRawBlockSlot] != raw;
      _settledBlocks[index] = blocks[k];
      final int at = _metaStride * index;
      _readers.remove(index);
      if (firstOfRaw) {
        final List<ResolutionLogEntry>? log = raw < logs.length
            ? logs[raw]
            : null;
        final int useFlags = raw * resolutionUseStride + resolutionFlagsSlot;
        final int resolved = useFlags < use.length ? use[useFlags] : 0;
        _readers.record(index, <List<ResolutionLogEntry>?>[
          log,
        ], decoded: (resolved & resolutionDecodedFlag) != 0);
        _setSettledLog(index, log);
      } else {
        _setSettledLog(index, null);
      }
      _settledMeta[at + _metaFlags] &= ~_flagUnlogged;
    }
    final List<MarkdownFootnoteReference>? settledRefs =
        _settledUndefinedFootnotes;
    final List<MarkdownFootnoteReference> runRefs =
        phase2.undefinedFootnoteReferences;
    if ((settledRefs != null && settledRefs.isNotEmpty) || runRefs.isNotEmpty) {
      final List<MarkdownFootnoteReference> refs =
          <MarkdownFootnoteReference>[];
      bool placed = false;
      for (final MarkdownFootnoteReference ref
          in settledRefs ?? const <MarkdownFootnoteReference>[]) {
        final int at = ref.span.startOffset;
        if (at >= start && !placed) {
          refs.addAll(runRefs);
          placed = true;
        }
        if (at < start || at >= end) {
          refs.add(ref);
        }
      }
      if (!placed) {
        refs.addAll(runRefs);
      }
      _settledUndefinedFootnotes = refs.isEmpty ? null : refs;
    }
    _tbTotalsMoved = true;
    return _budget.replaceRun(b0, own, blocks.length);
  }

  /// Writes [blocks] over the blocks from [b0] on in the fold cursor's
  /// Markdown layer, where no run holds them ([_foldKeepsRunInPlace]). The
  /// cursor's snapshots and the runs after them stand, so the next fold goes
  /// on from where the cursor stood: a run after them that the stream
  /// settled nodes of is not folded again into another tree.
  ///
  /// The stream publishes its settled nodes in place of the fold's own
  /// ([_publishFold]), so the fold's blocks keep the nodes written over up to
  /// there. A block past the settled nodes, one a fold settled without
  /// publishing it ([_endsOnFrontmatterCloser]), is published from the fold's
  /// blocks and is written there too.
  void _writeFoldInPlace(int b0, List<MarkdownBlockNode> blocks) {
    final HtmlStreamFold? fold = _fold;
    if (fold == null || fold.runIndex.isEmpty) {
      return;
    }
    final int foldAt = fold.runIndex.foldIndexOf(b0);
    final int settled = _foldSettled?.length ?? 0;
    final bool pastSettled = foldAt + blocks.length > settled;
    if (!_foldOwnsLayer || pastSettled) {
      _fold = (
        layer: _foldOwnsLayer
            ? fold.layer
            : List<MarkdownBlockNode>.of(fold.layer),
        blocks: pastSettled
            ? List<MarkdownBlockNode>.of(fold.blocks)
            : fold.blocks,
        runIndex: fold.runIndex,
      );
      _foldOwnsLayer = true;
    }
    _fold!.layer.setRange(b0, b0 + blocks.length, blocks);
    if (pastSettled) {
      _fold!.blocks.setRange(foldAt, foldAt + blocks.length, blocks);
    }
  }

  /// Writes the inline token and expanded-byte totals of every boundary
  /// record from [_budget]: the totals before the block the record names,
  /// one of the [mainBlocks] blocks of the main body or the end of it. A
  /// settled run resolved again in place moves the totals of the records
  /// after it, which the settles recorded before ([_tbTotalsMoved]); every
  /// other record carries the totals of the parse that took it, which
  /// equal these.
  void _tbWriteBudgetTotals(int mainBlocks) {
    for (int q = 0; q < _tbN; q++) {
      final int at = q * boundaryRecordStride;
      final int block = _tb[at + 2];
      assert(block <= mainBlocks, 'a record past the main body');
      _tb[at + boundaryTokensBeforeSlot] = _tokensBefore(block);
      _tb[at + boundaryBytesBeforeSlot] = _bytesBefore(block);
    }
  }

  /// The settled block whose run holds [offset], a settled offset: the last
  /// block that starts its run at or before it.
  int _blockAt(int offset) {
    int lo = 0;
    int hi = _settledBlocks.length;
    while (hi - lo > 1) {
      final int mid = (lo + hi) >> 1;
      if (_settledMeta[_metaStride * mid + _metaOffsetBefore] <= offset) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// The first block of the settled run holding settled block [block].
  int _runStartOf(int block) {
    int b = block;
    while (b > 0 &&
        (_settledMeta[_metaStride * b + _metaFlags] & _flagCutBefore) == 0) {
      b--;
    }
    return b;
  }

  /// Finalizes the stream, producing the exact same semantic AST and HTML as
  /// `MarkdownEngine.parse(buffer)` while preserving settled block IDs when
  /// possible.
  ///
  /// The finished document carries the resumable boundary table and budget
  /// totals a full parse records, so the first
  /// `IncrementalMarkdownParser.parseIncremental` edit of it resumes at a
  /// boundary instead of reparsing the whole document. When neither a
  /// block settled nor leading items of an open list froze, or when a
  /// frontmatter opener closes on the unterminated last line (which restarts
  /// the stream at the document start), the finished document is a full
  /// parse and carries that parse's table, whether or not [replaceText] ran.
  /// Otherwise each tail parse records boundaries with the block parser's own
  /// rule, and the controller assembles the table from them; link, footnote
  /// and abbreviation definitions do not change the route.
  /// It attaches none, and the first edit reparses the whole document
  /// exactly, when:
  ///
  /// * the document starts with a frontmatter opener that never closes;
  /// * a tail parse reached a block, token or expanded-output budget, or
  ///   the document's totals reach a budget limit;
  /// * a definition-list post-pass opened blocks in a tail parse after its
  ///   last top-level block closed, or merged top-level blocks (a closed
  ///   `<details>`, `<figure>` or aligned container, or a definition list
  ///   joining following blocks), for that tail and the rest of the stream;
  /// * a definition list or HTML container is still open where blocks
  ///   settle;
  /// * [replaceText] ran, until the parsing state is next cleared by
  ///   [reset] or [finish] on an empty buffer.
  MarkdownDocument finish() {
    _isFinished = true;
    _fastTailKind = _fastNone;
    // Every route below starts from the whole unsettled text: the seeded
    // route parses it again and stops where the stopped parse did, and a
    // later append reparses it.
    _joinDeadText();
    final MarkdownOptions opts = effectiveOptions;
    final String fullSource = buffer;
    if (fullSource.isEmpty) {
      _tbReplaced = false;
      _clearParsingState();
      _currentDocument = createFrozenDocument(
        source: fullSource,
        options: opts,
        blocks: emptyFrozenBlockList,
        outline: const <MarkdownOutlineItem>[],
        footnotes: const <FootnoteDefinitionNode>[],
        remoteImageAddresses: const <String>[],
        normalizedSource: '',
        html: '',
        omittedFrom: null,
      );
      _notifyListeners();
      return _currentDocument;
    }

    if (_endsOnFrontmatterCloser) {
      // At finish the unterminated last line that closes the opener is
      // final. With nothing settled after the restart, the full-parse route
      // below runs.
      _restartAtDocumentStart(_normalizedBuffer());
    }

    if (_settledBlocks.isEmpty && _openListItems.isEmpty) {
      assert(() {
        debugStreamingFullParses++;
        return true;
      }());
      final MarkdownDocument finalDoc = engine.parse(fullSource, options: opts);
      _debugRecordFullParse(finalDoc);
      _resetSettledBlocks();
      // The settled blocks are the Markdown layer; under `resolveHtml` the
      // fold layer the parse built is the settled fold-layer nodes, and its
      // fold the cursor.
      final List<MarkdownBlockNode> markdownLayer = documentMarkdownLayer(
        finalDoc,
      );
      _settledBlocks.addAll(markdownLayer);
      final HtmlRunIndex runIndex = documentRunIndex(finalDoc);
      if (!runIndex.isEmpty) {
        _setFold((
          layer: markdownLayer,
          blocks: finalDoc.blocks,
          runIndex: runIndex,
        ), markdownLayer.length);
        _foldSettled = List<MarkdownBlockNode>.of(finalDoc.blocks);
        _foldSettledDirty = true;
      }
      _settledSnapshotDirty = true;
      _activeBlocks = emptyFrozenBlockList;
      _publishedActive = emptyFrozenBlockList;
      _activeUndefinedFootnotes = const <MarkdownFootnoteReference>[];
      _safeSettledCount = 0;
      _settledBlocksOffset = 0;
      _settledBlocksLine = 1;
      _settledBlocksAfterBlank = true;
      _clearOpenList(restoreHeadings: false);
      _frontmatter = finalDoc.frontmatter;
      _currentDocument = finalDoc;
      _notifyListeners();
      return finalDoc;
    }

    if (_settledBlocks.length > _safeSettledCount) {
      _truncateSettledBlocks(_safeSettledCount);
    }

    final (Phase1Result phase1, Phase2Result phase2) = _parseSeededTail(
      slugs: true,
    );
    final int settledBase = _settledBlocks.length;
    final int parseStartOff = _tailOffset;

    for (int k = 0; k < phase2.blocks.length; k++) {
      final bool frozen = k == 0 && _openListItems.isNotEmpty;
      final MarkdownBlockNode block = frozen
          ? _materializeMergedOpenList(phase2.blocks[0] as ListNode)
          : phase2.blocks[k];
      final int raw = _tailRecord(k, streamRawBlockSlot);
      final bool firstOfRaw =
          k == 0 || _tailRecord(k - 1, streamRawBlockSlot) != raw;
      _settledBlocks.add(block);
      _storeTailBlockMeta(
        k,
        refused:
            (frozen && _frozenRefused) || (firstOfRaw && _tailRefused(raw)),
        offsetBefore: _settledBlocksOffset,
        lineBefore: _settledBlocksLine,
        headingsBefore: _settledHeadingTexts.length,
        afterBlankBefore: _settledBlocksAfterBlank,
        reopenableAtEnd: true,
        cutBefore: k == 0,
      );
    }
    _settledSnapshotDirty = true;
    // The final tail's blocks end the main body, and the settled heading
    // texts do not hold theirs: the footnote step reads them as active.
    _activeBlocks = settledBase == _settledBlocks.length
        ? emptyFrozenBlockList
        : freezeFreshList(_settledBlocks.sublist(settledBase));
    _resolveFootnotes(opts);
    _activeBlocks = emptyFrozenBlockList;
    _publishedActive = emptyFrozenBlockList;
    final FootnoteSectionResult? footnoteResult = _footnoteResult;
    final FootnoteSectionNode? section = footnoteResult?.section;
    if (section != null) {
      // The section follows the main body, as in a full parse, and settles
      // with the final tail.
      _settledBlocks.add(section);
      final int last = _settledBlocks.length - 2;
      _storeSettledMeta(
        blocksOpened: _settledMeta[_metaStride * last + _metaBlocksOpened],
        ownTopSlots: 0,
        tokens: footnoteResult!.totalTokens,
        bytes: footnoteResult.expandedOutputBytes,
        refused: false,
        offsetBefore: _settledBlocksOffset,
        lineBefore: _settledBlocksLine,
        headingsBefore: _settledHeadingTexts.length,
        afterBlankBefore: _settledBlocksAfterBlank,
        reopenableAtEnd: true,
        cutBefore: false,
      );
    }

    // The final tail decides every remaining record. finish() may be
    // followed by append(), so the settled table state is left as it was.
    ResumableBoundaryTable? table;
    int totBlocks = 0;
    int totTokens = 0;
    int totBytes = 0;
    final bool validBefore = _tbValid;
    if (_tbValid && _tbCheck(phase1, phase2, phase2.blocks, parseStartOff)) {
      final int savedN = _tbN;
      _tbTake(phase1, -1, settledBase);
      if (_tbTotalsMoved) {
        _tbWriteBudgetTotals(settledBase + phase2.blocks.length);
      }
      totBlocks = phase1.totalBlockCount;
      totTokens = footnoteResult?.totalTokens ?? phase2.totalTokens;
      totBytes =
          footnoteResult?.expandedOutputBytes ?? phase2.expandedOutputBytes;
      final MarkdownBudgets budgets = opts.effectiveBudgets;
      // A refused expansion leaves the totals within the limits, yet a full
      // parse of the text reports a budget hit and an edit of it parses in
      // full: a block the budget prefix holds as refused, frozen list items
      // settled here included, leaves the document without a table.
      if (totBlocks < budgets.maxBlocks &&
          totTokens < budgets.maxTokens &&
          totBytes <= budgets.maxOutputBytes &&
          _budget.refusedBlocks.isEmpty) {
        table = ResumableBoundaryTable.flat(
          Int32List.fromList(
            Int32List.sublistView(_tb, 0, _tbN * boundaryRecordStride),
          ),
          _tbN,
        );
      }
      _tbN = savedN;
    }
    // A failed check above must not outlive this finish(): the settled
    // state it guards is unchanged.
    _tbValid = validBefore;

    final List<MarkdownBlockNode> finishedBlocks = _finishedBlocks(
      settledBase,
      opts,
    );
    _currentDocument = createFrozenDocument(
      source: fullSource,
      options: opts,
      blocks: finishedBlocks,
      markdownLayer: _publishedMarkdownLayer,
      runIndex: _publishedRunIndex,
      frontmatter: _frontmatter,
      footnotes: _publishedFootnotes,
      undefinedFootnoteReferences: _withBodyReferences(
        _combineUndefinedFootnotes(phase2.undefinedFootnoteReferences),
      ),
      linkDefinitions: _definitions.isEmpty
          ? phase1.linkDefinitions
          : _definitions.linkDefinitions,
      abbreviations: _definitions.isEmpty
          ? phase1.abbreviations
          : _definitions.abbreviations,
      normalizedSource: _sawNormalization ? null : fullSource,
      idGeneration: table == null ? null : 0,
      resumableBoundaries: table,
      totalBlockCount: table == null ? 0 : totBlocks,
      inlineTokenCount: table == null ? 0 : totTokens,
      expandedOutputBytes: table == null ? 0 : totBytes,
      omittedFrom: phase1.omittedFrom,
    );
    _notifyListeners();
    return _currentDocument;
  }

  /// Clears all buffered text and settled blocks back to an empty state.
  void reset() {
    if (_rawLength > 0) {
      _textRevisions = _textRevisions.replacedFrom(0);
    }
    _rawChunks = <String>[];
    _rawLength = 0;
    _sawNormalization = false;
    _tbReplaced = false;
    _clearParsingState();
    _debugBudgetUse = (blocksOpened: 0, topSlots: 0, tokens: 0, bytes: 0);
    _isFinished = false;
    _currentDocument = createFrozenDocument(
      source: '',
      options: effectiveOptions,
      blocks: emptyFrozenBlockList,
      outline: const <MarkdownOutlineItem>[],
      footnotes: const <FootnoteDefinitionNode>[],
      remoteImageAddresses: const <String>[],
      normalizedSource: '',
      html: '',
      omittedFrom: null,
    );
    _notifyListeners();
  }

  /// Records a full parse's totals for [debugStreamingBudgetUse].
  void _debugRecordFullParse(MarkdownDocument doc) {
    assert(() {
      _debugBudgetUse = (
        blocksOpened: documentTotalBlockCount(doc),
        topSlots: rawDocumentBlocks(doc).length,
        tokens: documentInlineTokenCount(doc),
        bytes: documentExpandedOutputBytes(doc),
      );
      return true;
    }());
  }

  void _clearParsingState() {
    _tail = '';
    _clearStop();
    _resetSettledBlocks();
    _settledSnapshot = emptyFrozenBlockList;
    _settledSnapshotDirty = false;
    _activeBlocks = emptyFrozenBlockList;
    _settledUndefinedFootnotes = null;
    _openListUndefinedFootnotes = null;
    _activeUndefinedFootnotes = const <MarkdownFootnoteReference>[];
    _safeSettledCount = 0;
    _settledBlocksOffset = 0;
    _settledBlocksLine = 1;
    _settledBlocksAfterBlank = true;
    _clearOpenList(restoreHeadings: false);
    _tailGroupId = 0;
    _tailIdPrefix = '';
    _frontmatter = null;
    _fmCheckFrom = -1;
    _definitions.clear();
    _readers.clear();
    _citations.clear();
    // A list the stream left empty is kept: no other object holds it.
    if (_settledCitations.isNotEmpty) {
      _settledCitations = <_Citation>[];
    }
    if (_frozenCitations.isNotEmpty) {
      _frozenCitations = <_Citation>[];
    }
    if (_tailCitations.isNotEmpty) {
      _tailCitations = <_Citation>[];
    }
    if (_frozenLogs.isNotEmpty) {
      _frozenLogs = <List<ResolutionLogEntry>?>[];
    }
    _frozenDecoded = false;
    _frozenGroups = 0;
    _tailLogs = const <List<ResolutionLogEntry>?>[];
    _tailUse = _noTailUse;
    _tailNoted = false;
    if (_segmentsKept) {
      _segments.clear();
      _segmentStarts.clear();
      _segmentLengths.clear();
      _segmentsKept = false;
    }
    if (_frozenPieces.isNotEmpty) {
      _frozenPieces = <String>[];
    }
    _textChangedFrom = 0;
    _mainTokens = 0;
    _mainBytes = 0;
    _footnoteResult = null;
    _footnoteInputs = null;
    _footnoteBodies.clear();
    _publishedActive = emptyFrozenBlockList;
    _fastTailKind = _fastNone;
    _fastParaRawStart = 0;
    _fastTableLastLineStart = 0;
    _fastTableEndedWithNl = false;
    _settledHeadingTexts = _newSettledHeadingTexts();
    _tbReset();
  }

  /// Appends [chunk] to the tail normalized: CR LF and a lone CR become a
  /// line feed and NUL becomes U+FFFD. [afterCr] says whether the raw
  /// buffer ended in CR before [chunk], in which case a line feed that
  /// starts [chunk] completes that pair and is dropped.
  @pragma('vm:never-inline')
  void _appendNormalizedChunk(String chunk, {required bool afterCr}) {
    final String added = _normalizedChunk(chunk, afterCr: afterCr);
    if (added.isNotEmpty) {
      _tail = _tail.isEmpty ? added : '$_tail$added';
    }
  }

  /// [chunk] normalized: CR LF and a lone CR become a line feed and NUL
  /// becomes U+FFFD. [afterCr] says whether the raw buffer ended in CR
  /// before [chunk], in which case a line feed that starts [chunk]
  /// completes that pair and is dropped. Records that the raw buffer
  /// differs from its normalized text when it does.
  String _normalizedChunk(String chunk, {required bool afterCr}) {
    final int chunkStart = afterCr && chunk.codeUnitAt(0) == 0x0A ? 1 : 0;
    if (chunkStart >= chunk.length) {
      return '';
    }
    bool needsNorm = false;
    for (int i = chunkStart; i < chunk.length; i++) {
      final int cu = chunk.codeUnitAt(i);
      if (cu == 0x0D || cu == 0x00) {
        needsNorm = true;
        break;
      }
    }
    if (!needsNorm) {
      return chunkStart == 0 ? chunk : chunk.substring(chunkStart);
    }
    _sawNormalization = true;
    final StringBuffer buf = StringBuffer();
    for (int i = chunkStart; i < chunk.length; i++) {
      final int cu = chunk.codeUnitAt(i);
      if (cu == 0x0D) {
        buf.writeCharCode(0x0A);
        if (i + 1 < chunk.length && chunk.codeUnitAt(i + 1) == 0x0A) {
          i++;
        }
      } else if (cu == 0x00) {
        buf.writeCharCode(0xFFFD);
      } else {
        buf.writeCharCode(cu);
      }
    }
    return buf.toString();
  }

  /// The normalized text of the raw buffer.
  String _normalizedBuffer() {
    final String raw = buffer;
    return _sawNormalization ? normalizeMarkdownSource(raw) : raw;
  }

  /// The normalized buffer from [offset] on, read from the tail, the frozen
  /// open-list items' text and the settled text below them
  /// ([_settledTextFrom]) rather than from the whole buffer: a fold that
  /// goes on from the blocks settled since the last one reads their text
  /// and the tail's alone.
  String _normalizedFrom(int offset) {
    final int tailAt = _tailOffset;
    final String text;
    if (offset >= tailAt) {
      text = offset == tailAt ? _tail : _tail.substring(offset - tailAt);
    } else {
      final StringBuffer out = StringBuffer(_settledTextFrom(offset));
      if (_openListItems.isNotEmpty) {
        final String frozen = _frozenText;
        out.write(
          offset > _settledBlocksOffset
              ? frozen.substring(offset - _settledBlocksOffset)
              : frozen,
        );
      }
      out.write(_tail);
      text = out.toString();
    }
    assert(
      text == _normalizedBuffer().substring(offset),
      'the text from an offset is the buffer\'s',
    );
    return text;
  }

  /// Checks each line that the tail text from [addedFrom] (a tail offset)
  /// terminates, from the line at [_fmCheckFrom] on, with
  /// [isFrontmatterCloserLine], and returns whether one of them closes the
  /// watched opener. Otherwise [_fmCheckFrom] is left at the start of the
  /// tail's last, unterminated line, which [_readTailLastLine] reads.
  ///
  /// Only the added text is searched for line feeds, so each code unit is
  /// searched once over a stream however its lines are chunked. The tail
  /// is normalized, so LF, CR LF, a lone CR and a CR LF pair split between
  /// chunks each end the line where a full parse ends it.
  bool _scanForFrontmatterCloser(int addedFrom) {
    final String tail = _tail;
    int nl = tail.indexOf('\n', addedFrom);
    if (nl == -1) {
      assert(() {
        debugStreamingCloserScanUnits += tail.length - addedFrom;
        return true;
      }());
      _readTailLastLine(addedFrom);
      return false;
    }
    final int base = _tailOffset;
    int start = _fmCheckFrom - base;
    while (true) {
      if (isFrontmatterCloserLine(tail, start, nl, _fmOpenerChar)) {
        assert(() {
          debugStreamingCloserScanUnits += nl + 1 - addedFrom;
          return true;
        }());
        return true;
      }
      start = nl + 1;
      nl = tail.indexOf('\n', start);
      if (nl == -1) {
        break;
      }
    }
    assert(() {
      debugStreamingCloserScanUnits += tail.length - addedFrom;
      return true;
    }());
    _fmCheckFrom = base + start;
    _readTailLastLine(start);
    return false;
  }

  /// Reads the tail's unterminated last line, from [_fmCheckFrom], for a
  /// closer into [_fmClosesFrom] and [_fmNeverClosesFrom]. [addedFrom] is
  /// the tail offset where the text this call added to the line starts. A
  /// line that closed the opener before that text is read from there alone
  /// ([readFrontmatterCloserLineGrowth]), and a line that never closes is
  /// not read, so a line is read whole only while it holds fewer than three
  /// code units and once when it first holds three or more.
  void _readTailLastLine(int addedFrom) {
    if (_fmClosesFrom == _fmCheckFrom) {
      _recordLastLine(
        readFrontmatterCloserLineGrowth(_tail, addedFrom, _tail.length),
      );
    } else if (_fmNeverClosesFrom != _fmCheckFrom) {
      _readWholeLastLine(_tail, _fmCheckFrom - _tailOffset, _tail.length);
    }
  }

  /// Reads [source] from [start] to [end], the whole unterminated last line
  /// at [_fmCheckFrom], for a closer ([readFrontmatterLastLine]).
  void _readWholeLastLine(String source, int start, int end) {
    final FrontmatterLastLine read = readFrontmatterLastLine(
      source,
      start,
      end,
      _fmOpenerChar,
    );
    assert(() {
      if (read != FrontmatterLastLine.open) {
        debugStreamingCloserLineChecks++;
      }
      return true;
    }());
    _recordLastLine(read);
  }

  /// Records what a read of the unterminated last line at [_fmCheckFrom]
  /// found.
  void _recordLastLine(FrontmatterLastLine read) {
    switch (read) {
      case FrontmatterLastLine.open:
        break;
      case FrontmatterLastLine.closes:
        _fmClosesFrom = _fmCheckFrom;
      case FrontmatterLastLine.neverCloses:
        _fmClosesFrom = -1;
        _fmNeverClosesFrom = _fmCheckFrom;
    }
  }

  /// The closer scan for the text appended after a block-budget stop: as
  /// [_scanForFrontmatterCloser], over the last chunk of [_deadChunks],
  /// then the unterminated last line ([_readDeadLastLine]).
  ///
  /// Only that chunk is searched for line feeds. A line it terminates that
  /// started earlier, in the tail or in earlier dead chunks, is joined from
  /// its start at [_fmCheckFrom] before the check, so each line is joined
  /// once, when it ends.
  bool _scanDeadChunk() {
    final List<String> dead = _deadChunks;
    final int last = dead.length - 1;
    final String added = dead[last];
    int nl = added.indexOf('\n');
    if (nl == -1) {
      assert(() {
        debugStreamingCloserScanUnits += added.length;
        return true;
      }());
      _readDeadLastLine(0);
      return false;
    }
    final int chunkStart =
        _tailOffset + _tail.length + _deadLength - added.length;
    final int opener = _fmOpenerChar;
    final bool closes;
    if (_fmCheckFrom >= chunkStart) {
      closes = isFrontmatterCloserLine(
        added,
        _fmCheckFrom - chunkStart,
        nl,
        opener,
      );
    } else {
      final String joined = _joinDeadLine(added.substring(0, nl), last);
      closes = isFrontmatterCloserLine(joined, 0, joined.length, opener);
    }
    if (closes) {
      assert(() {
        debugStreamingCloserScanUnits += nl + 1;
        return true;
      }());
      return true;
    }
    int start = nl + 1;
    while (true) {
      nl = added.indexOf('\n', start);
      if (nl == -1) {
        break;
      }
      if (isFrontmatterCloserLine(added, start, nl, opener)) {
        assert(() {
          debugStreamingCloserScanUnits += nl + 1;
          return true;
        }());
        return true;
      }
      start = nl + 1;
    }
    assert(() {
      debugStreamingCloserScanUnits += added.length;
      return true;
    }());
    _fmCheckFrom = chunkStart + start;
    _fmDeadChunk = last;
    _fmDeadChunkStart = chunkStart;
    _readDeadLastLine(start);
    return false;
  }

  /// [_readTailLastLine] for the text after a block-budget stop, where the
  /// text this call added to the line starts at [addedFrom] in the last
  /// chunk of [_deadChunks]. A whole read joins the line from the chunks
  /// that hold it ([_joinDeadLine]).
  void _readDeadLastLine(int addedFrom) {
    final String added = _deadChunks.last;
    if (_fmClosesFrom == _fmCheckFrom) {
      _recordLastLine(
        readFrontmatterCloserLineGrowth(added, addedFrom, added.length),
      );
    } else if (_fmNeverClosesFrom != _fmCheckFrom) {
      final String joined = _joinDeadLine(
        added.substring(addedFrom),
        _deadChunks.length - 1,
      );
      _readWholeLastLine(joined, 0, joined.length);
    }
  }

  /// The line at [_fmCheckFrom], which starts in the tail or in a dead chunk
  /// before the one at index [last] of [_deadChunks], joined from its start
  /// through the chunks before [last], followed by [end], its text in that
  /// chunk. A line that starts in the chunk at [last] is [end] alone.
  String _joinDeadLine(String end, int last) {
    final List<String> dead = _deadChunks;
    final int lastStart =
        _tailOffset + _tail.length + _deadLength - dead[last].length;
    if (_fmCheckFrom >= lastStart) {
      return end;
    }
    final StringBuffer line = StringBuffer();
    int from;
    if (_fmDeadChunk < 0) {
      line.write(_tail.substring(_fmCheckFrom - _tailOffset));
      from = 0;
    } else {
      line.write(
        dead[_fmDeadChunk].substring(_fmCheckFrom - _fmDeadChunkStart),
      );
      from = _fmDeadChunk + 1;
    }
    for (int i = from; i < last; i++) {
      line.write(dead[i]);
    }
    line.write(end);
    return line.toString();
  }

  /// The omitted-rest bookkeeping for a stop the tail parse [phase1] just
  /// recorded, once the tail holds the whole unsettled text. When that
  /// parse left nothing out, every line from the stop line on holds only
  /// spaces and tabs, so the tail is read once for the line of its end and
  /// the start of its last line, which text appended later completes.
  @pragma('vm:never-inline')
  _StopRest _startStopRest(Phase1Result phase1) {
    final String tail = _tail;
    final bool endsWithLineFeed =
        tail.isNotEmpty && tail.codeUnitAt(tail.length - 1) == 0x0A;
    if (phase1.omittedFromOffset >= 0) {
      return _StopRest(
        startOffset: phase1.omittedFromOffset,
        startLine: phase1.omittedFromLine,
        lineAtEnd: endsWithLineFeed ? phase1.lineCount + 1 : phase1.lineCount,
        openLineOffset: -1,
        endsWithLineFeed: endsWithLineFeed,
      );
    }
    assert(() {
      debugStreamingStopRestUnits += tail.length;
      return true;
    }());
    int lineAtEnd = _tailLine;
    int openLine = 0;
    for (
      int nl = tail.indexOf('\n');
      nl != -1;
      nl = tail.indexOf('\n', nl + 1)
    ) {
      lineAtEnd++;
      openLine = nl + 1;
    }
    return _StopRest(
      startOffset: -1,
      startLine: 0,
      lineAtEnd: lineAtEnd,
      openLineOffset: _tailOffset + openLine,
      endsWithLineFeed: endsWithLineFeed,
    );
  }

  /// Ends a recorded block-budget stop, dropping the text appended after
  /// it; the caller replaces or rebuilds the tail.
  void _clearStop() {
    _stopOffset = -1;
    _stopRest = null;
    if (_deadLength > 0 || _deadChunks.isNotEmpty) {
      _deadChunks = <String>[];
      _deadLength = 0;
    }
    _fmDeadChunk = -1;
  }

  /// Joins the text appended after a recorded block-budget stop into the
  /// tail once and ends the stop, so the tail is again the whole unsettled
  /// normalized text.
  void _joinDeadText() {
    if (_stopOffset < 0) {
      return;
    }
    if (_deadLength > 0) {
      _tail = '$_tail${_deadChunks.join()}';
    }
    _clearStop();
  }

  /// Discards the whole parsing state, settled blocks included, and makes
  /// [normalized], the normalized text of the whole buffer, the tail, so
  /// the next tail parse starts at the document start and decides the
  /// frontmatter there. The raw buffer and its facts are kept.
  void _restartAtDocumentStart(String normalized) {
    assert(() {
      debugStreamingRestarts++;
      if (_stopOffset >= 0) {
        debugStreamingRestartsAfterStop++;
      }
      return true;
    }());
    _clearParsingState();
    _resolution++;
    _tail = normalized;
  }

  /// Parses the tail with every budget counter seeded from the totals of
  /// the settled blocks and any frozen open-list items before it, so budgets
  /// count across the whole document, and records the parse's own budget use
  /// for [debugStreamingBudgetUse]. [slugs] says whether settled heading
  /// texts seed the slugs.
  ///
  /// Phase 1 is seeded with the link labels and abbreviation keys defined
  /// below the tail, and the definitions it reports replace the provisional
  /// layer of [_definitions]. When that changes a label's answer, the
  /// settled runs and frozen items that read the label are resolved again
  /// ([_resolveReadersAgain]): kept, written in place, or joined to the
  /// tail, which is then parsed again, so every block resolves with the
  /// answers the whole document gives. Phase 2 resolves the tail against
  /// the table, its citations numbered among the ones before it.
  ///
  /// Frozen open-list items were resolved with the looseness the open list
  /// last published. Under `resolveHtml` that looseness decides how an
  /// item's paragraph resolves its tags: a tight item's as content of its
  /// `<li>`, which a block element does not split, and a loose item's as a
  /// `<p>`, which one does. A tail parse that changes the list's looseness
  /// therefore joins frozen items holding a tag back into the tail and
  /// parses it again, so every item resolves with the looseness of the
  /// whole list. A list turns loose as text arrives, and tight again only
  /// when `MarkdownBudgets.maxBlocks` leaves out the item whose blank line
  /// made it loose, so this happens rarely for a list. A caller reads
  /// [_tail] and [_tailOffset] after the call.
  (Phase1Result, Phase2Result) _parseSeededTail({required bool slugs}) {
    final (Phase1Result, Phase2Result) result = _parseSeededTailOnce(
      slugs: slugs,
    );
    if (_frozenItemsNeedResolving(result.$2)) {
      _unfreezeOpenList();
      return _parseSeededTailOnce(slugs: slugs);
    }
    return result;
  }

  /// Whether [phase2], the tail parse after frozen open-list items, gives
  /// their list a looseness other than the one the items were resolved
  /// with, and the items hold a tag that `resolveHtml` resolves. Frozen
  /// items that make the list loose keep it loose, as the tail parse
  /// continues a loose list.
  bool _frozenItemsNeedResolving(Phase2Result phase2) {
    if (_openListItems.isEmpty ||
        !_openListPrefixTight ||
        !effectiveOptions.resolveHtml) {
      return false;
    }
    final List<MarkdownBlockNode> blocks = phase2.blocks;
    if (blocks.isEmpty) {
      return false;
    }
    final MarkdownBlockNode first = blocks[0];
    if (first is! ListNode || first.tight == _openListTailTight) {
      return false;
    }
    return _readFrozenText().contains(
      '<',
      _openListSpanStartOffset - _settledBlocksOffset,
    );
  }

  /// The frozen open-list items' text: [_frozenText] once the stream keeps
  /// its text below the tail, or else read from the normalized buffer
  /// without keeping it, so a list's looseness check copies no settled text.
  String _readFrozenText() => _segmentsKept
      ? _frozenText
      : _normalizedBuffer().substring(
          _settledBlocksOffset,
          _openListTailOffset,
        );

  /// Joins the frozen open-list items back into the tail, which then starts
  /// where it did before the first of them froze, and takes back the
  /// boundary records their freezing took.
  void _unfreezeOpenList() {
    final String frozen = _readFrozenText();
    assert(
      frozen ==
          _normalizedBuffer().substring(
            _settledBlocksOffset,
            _openListTailOffset,
          ),
      'the frozen items\' text is not the buffer\'s',
    );
    _discardFrozenDefinitionState();
    _clearOpenList(restoreHeadings: true);
    _tbTruncate(_settledBlocksOffset);
    _tail = '$frozen$_tail';
    // The longer tail numbers its blocks from its own start, and a definition
    // the shorter one made can stay in the document.
    _advanceTailGroup();
    _fastTailKind = _fastNone;
  }

  /// Takes back what the frozen open-list items hold of the definition
  /// state: their definitions, readers, citations, logs and text.
  void _discardFrozenDefinitionState() {
    _definitions.truncateSettled(_settledBlocksOffset);
    _readers.truncateFrom(_frozenUnit);
    _frozenGroups = 0;
    _removeCitations(_frozenCitations);
    _frozenCitations = <_Citation>[];
    _frozenLogs = <List<ResolutionLogEntry>?>[];
    _frozenDecoded = false;
    _frozenPieces = <String>[];
  }

  (Phase1Result, Phase2Result) _parseSeededTailOnce({required bool slugs}) {
    while (true) {
      final (Phase1Result, Phase2Result)? result = _parseSeededTailAttempt(
        slugs: slugs,
      );
      if (result != null) {
        return result;
      }
    }
  }

  /// One tail parse of [_parseSeededTailOnce]: null when its Phase 1
  /// changed an answer a settled run or frozen item read, which then joined
  /// the tail.
  (Phase1Result, Phase2Result)? _parseSeededTailAttempt({required bool slugs}) {
    final int settled = _settledBlocks.length;
    assert(
      settled == _safeSettledCount,
      'a tail parse with blocks settled past the last final cut',
    );
    final String tailSlice = _tail;
    assert(() {
      debugStreamingTailParses++;
      debugStreamingTailParseUnits += tailSlice.length;
      return true;
    }());
    final bool hasOpenList = _openListItems.isNotEmpty;
    final int seedBlocks = hasOpenList
        ? _openListBlocksBefore - 1
        : _totalAfter(settled, _metaBlocksOpened);
    final int seedTopSlots = _totalAfter(settled, _metaTopSlots);
    final ReusableNormalizedBlockParser bp = _blockParser;
    final Phase1Result phase1 = bp.parse(
      tailSlice,
      baseOffset: _tailOffset,
      baseLine: _tailLine,
      afterBlank: _tailAfterBlank,
      idPrefix: _tailIdPrefix,
      recordAfter: _tbHorizon,
      blocksBefore: seedBlocks,
      topSlotsBefore: seedTopSlots,
      reportBlockUse: true,
      looseList: hasOpenList && !_openListPrefixTight,
      keySeed: _definitions.settledIsEmpty ? null : _definitions.keySeed,
    );
    final bool changesNothing = _definitions.replacesNothing(
      links: phase1.linkDefinitions,
      footnotes: phase1.footnoteDefinitions,
      abbreviations: bp.lastAbbreviationLog,
    );
    if (!changesNothing && _takeTailDefinitions(phase1)) {
      return null;
    }
    _textChangedFrom = _noTextChange;
    // A run resolved again in place may have changed the totals before the
    // tail.
    final int seedTokens = _tokensBeforeTail;
    final int seedBytes = _bytesBeforeTail;
    if (_tailCitations.isNotEmpty) {
      _removeCitations(_tailCitations);
      _tailCitations = <_Citation>[];
    }
    final bool definitions = !_definitions.isEmpty;
    final ReusableBlockInlineResolver resolver = _blockInlineResolver;
    final (Phase2Result phase2, Int32List records) = resolver.parseStreaming(
      phase1,
      _tailRecords,
      blockUse: bp.lastBlockUse!,
      trailingListMeta: bp.trailingListMeta,
      seedHeadingTexts: slugs && _settledHeadingTexts.isNotEmpty
          ? _settledHeadingTexts
          : null,
      seedHeadingCount: _settledHeadingTexts.length,
      tokensBefore: seedTokens,
      bytesBefore: seedBytes,
      linkDefinitionsOverride: definitions
          ? _definitions.linkDefinitions
          : null,
      footnoteDefinitionsOverride: definitions
          ? _definitions.footnoteDefinitions
          : null,
      abbreviationsOverride: definitions ? _definitions.abbreviations : null,
      citations: definitions ? _citations : null,
      // A settle reads the tail's flags alone; each block's use comes from
      // the records.
      unitUse: false,
    );
    _tailRecords = records;
    _tailLogs = resolver.lastLogs;
    _tailNoted = resolver.lastUnitsNoted;
    // The tail's flags are all a settle reads of its use, and a tail that
    // noted none has none to read.
    _tailUse = _tailNoted ? resolver.lastInlineUse : _noTailUse;
    if (definitions) {
      // Only a defined footnote key registers a citation.
      _collectCitations(_tailLogs, _tailCitations);
    }
    _mainTokens = phase2.totalTokens;
    _mainBytes = phase2.expandedOutputBytes;
    assert(() {
      int ownSlots = 0;
      for (int k = 0; k < phase2.blocks.length; k++) {
        ownSlots += _tailRecord(k, streamTopSlotsSlot);
      }
      _debugBudgetUse = (
        blocksOpened: phase1.totalBlockCount,
        topSlots: seedTopSlots + ownSlots,
        tokens: phase2.totalTokens,
        bytes: phase2.expandedOutputBytes,
      );
      return true;
    }());
    return (phase1, phase2);
  }

  /// Makes [phase1]'s definitions the provisional layer and resolves again
  /// the readers of each answer that changed. Returns whether a settled run
  /// or frozen item joined the tail, which the caller then parses again.
  @pragma('vm:never-inline')
  bool _takeTailDefinitions(Phase1Result phase1) {
    assert(() {
      debugStreamingDefinitionSteps++;
      return true;
    }());
    final StreamDefinitionChanges changes = _definitions.replaceProvisional(
      links: phase1.linkDefinitions,
      footnotes: phase1.footnoteDefinitions,
      abbreviations: _blockParser.lastAbbreviationLog,
      textChangedFrom: _textChangedFrom,
    );
    _textChangedFrom = _noTextChange;
    if (!changes.changesAnswers) {
      return false;
    }
    _resolution++;
    return _resolveReadersAgain(changes);
  }

  bool _reparseTail(MarkdownOptions opts) {
    assert(_stopOffset < 0, 'a tail parse while a stop is recorded');
    if (_tail.isEmpty && _settledBlocks.isEmpty && _openListItems.isEmpty) {
      _reparseTailColdFallback(opts);
      return false;
    }

    final (Phase1Result phase1, Phase2Result phase2) = _parseSeededTail(
      slugs: opts.headingSlugs,
    );
    final int settledBeforeParse = _settledBlocks.length;
    final String tailSlice = _tail;
    final int parseStartOff = _tailOffset;
    _tailRestOffset = phase1.omittedFromOffset;
    _tailRestLine = phase1.omittedFromLine;
    _tailRestEndLine = phase1.lineCount;

    if (parseStartOff == 0) {
      // A closer on the unterminated last line stops being one when the
      // line grows, so each parse from the document start decides it. Such
      // a parse also decides afresh whether a closer is watched for.
      _frontmatter = phase1.frontmatter?.frontmatter;
      _fmCheckFrom = -1;
    }

    final bool trackHeadings = _mayRecordHeadings(phase1, opts);
    final List<MarkdownBlockNode> tailBlocks = phase2.blocks;

    if (tailBlocks.length > 1 ||
        (tailBlocks.length == 1 && _holdsDefinitions(phase1))) {
      _settleLeadingTailBlocks(
        parseStartOff,
        settledBeforeParse,
        tailBlocks,
        tailSlice,
        opts,
        tailHadHeading: trackHeadings,
        phase1: phase1,
        phase2: phase2,
      );
    } else {
      _activeBlocks = tailBlocks;
    }

    // A stop at a terminated line: no later text changes a full parse
    // before it, so later appends parse nothing until a closer, replaceText,
    // reset or finish.
    final int stop = _blockParser.lastTerminatedStopOffset;
    if (stop >= 0) {
      _stopOffset = stop;
    }

    final int newlyFrozen = _freezeLeadingListItems(
      parseStartOff,
      settledBeforeParse,
      tailBlocks,
      tailSlice,
      opts,
      tailHadHeading: trackHeadings,
      phase1: phase1,
      phase2: phase2,
      stop: stop,
    );
    if (stop >= 0) {
      _stopRest = _startStopRest(phase1);
    }

    if (_openListItems.isNotEmpty) {
      final ListNode tailList = _activeBlocks[0] as ListNode;
      final List<ListItemNode> rawTail = rawListItems(tailList);
      _publishActiveOpenList(
        tailItems: newlyFrozen > 0
            ? freezeFreshList(copyListRange(rawTail, newlyFrozen))
            : rawTail,
        tailTight: tailList.tight,
        endOffset: tailList.span.endOffset,
        endLine: tailList.span.endLine,
        rawTailBlockId: tailList.blockId,
        trailingBlocks: _activeBlocks,
      );
    }

    final List<MarkdownFootnoteReference> tailUndefined =
        phase2.undefinedFootnoteReferences;
    if (tailUndefined.isEmpty) {
      _activeUndefinedFootnotes = const <MarkdownFootnoteReference>[];
    } else {
      final int activeMinOffset = _tailOffset;
      if (tailUndefined[0].span.startOffset >= activeMinOffset) {
        _activeUndefinedFootnotes = tailUndefined;
      } else {
        int firstActive = 0;
        while (firstActive < tailUndefined.length &&
            tailUndefined[firstActive].span.startOffset < activeMinOffset) {
          firstActive++;
        }
        _activeUndefinedFootnotes = firstActive >= tailUndefined.length
            ? const <MarkdownFootnoteReference>[]
            : freezeFreshList(copyListRange(tailUndefined, firstActive));
      }
    }

    if (parseStartOff == 0) {
      final int openerChar = _blockParser.lastUnclosedFrontmatterChar;
      if (openerChar != 0 &&
          (_settledBlocks.isNotEmpty ||
              _openListItems.isNotEmpty ||
              stop >= 0)) {
        // The parse from the document start found no closer on any line,
        // its last line included, and blocks settled, list items froze, or a
        // stop was recorded while the opener is open: a closer arriving later
        // must discard them.
        _fmOpenerChar = openerChar;
        _fmCheckFrom = _tailOffset + _tail.lastIndexOf('\n') + 1;
        _fmNeverClosesFrom = -1;
        _fmClosesFrom = -1;
        assert(
          tailSlice.indexOf('\n', tailSlice.indexOf('\n') + 1) != -1 ||
              stop == leadingBomOffset(tailSlice),
          'the watch armed while the second line was unterminated',
        );
      }
    }

    assert(
      _fmCheckFrom < 0 || _tailOffset <= _fmCheckFrom,
      'a settled block or frozen item passed a line not yet checked for a closer',
    );

    _fastTailKind = _fastNone;
    if (stop < 0 && !_rawEndsWithCr && _activeBlocks.length == 1) {
      _updateFastTailEligibility(phase1, opts, newlyFrozen: newlyFrozen);
    }
    return true;
  }

  @pragma('vm:never-inline')
  void _updateFastTailEligibility(
    Phase1Result phase1,
    MarkdownOptions opts, {
    required int newlyFrozen,
  }) {
    final String tail = _tail;
    final int tailLen = tail.length;
    if (tailLen == 0 || !_hasSafeFastBudgets(opts, tailLen)) {
      return;
    }
    final int baseOff = _tailOffset;
    final MarkdownBlockNode onlyBlock = _activeBlocks[0];
    if (onlyBlock.span.endOffset != baseOff + tailLen) {
      return;
    }
    // Off base, the active block is fed to the run open before it, which a
    // fast append does not refold.
    if (opts.resolveHtml && _foldOpenAt(_settledBlocks.length)) {
      return;
    }
    if (onlyBlock is! CodeBlockNode && !_inlineFastPathTakes(tail, opts)) {
      return;
    }

    if (onlyBlock is ParagraphNode) {
      if (tail.codeUnitAt(tailLen - 1) != 0x0A) {
        final int localStart = onlyBlock.span.startOffset - baseOff;
        if (localStart >= 0 &&
            localStart < tailLen &&
            tail.lastIndexOf('\n') < localStart) {
          final int safeStart = _findSafeInlineRawStart(
            tail,
            localStart,
            tailLen,
            allowShortFenceChars: true,
          );
          if (safeStart >= 0) {
            _fastParaRawStart = safeStart;
            _fastTailKind = _fastPara;
          }
        }
      }
      return;
    }

    if (onlyBlock is CodeBlockNode) {
      if (onlyBlock.isFenced && phase1.blocks.isNotEmpty) {
        final RawBlock lastRaw = phase1.blocks.last;
        if (lastRaw is RawCodeBlock &&
            lastRaw.blockId == onlyBlock.blockId &&
            lastRaw.isFenced &&
            !lastRaw.isClosed &&
            lastRaw.fenceIndent == 0) {
          final int localBodyStart = onlyBlock.codeUnitOffset - baseOff;
          if (localBodyStart > 0 &&
              localBodyStart <= tailLen &&
              tail.codeUnitAt(localBodyStart - 1) == 0x0A) {
            _fastTailKind = _fastCode;
            _fastCodeBodyStart = localBodyStart;
            _fastCodeFenceChar = lastRaw.fenceChar;
            _fastCodeEndedWithNl = tail.codeUnitAt(tailLen - 1) == 0x0A;
          }
        }
      }
      return;
    }

    if (onlyBlock is BlockQuoteNode) {
      if (tail.codeUnitAt(tailLen - 1) != 0x0A &&
          onlyBlock.span.startLine == onlyBlock.span.endLine &&
          !tail.contains('\n') &&
          phase1.blocks.isNotEmpty) {
        final List<MarkdownBlockNode> children = rawBlockQuoteChildren(
          onlyBlock,
        );
        final RawBlock lastRaw = phase1.blocks.last;
        if (children.length == 1 &&
            children[0] is ParagraphNode &&
            children[0].span.endOffset == baseOff + tailLen &&
            lastRaw is RawBlockQuote &&
            lastRaw.blockId == onlyBlock.blockId &&
            lastRaw.children.length == 1 &&
            lastRaw.children[0] is RawParagraph) {
          final String rawText = (lastRaw.children[0] as RawParagraph).rawText;
          final int trimmedEnd = _trimRightEnd(tail, 0, tailLen);
          final int rawStart = trimmedEnd - rawText.length;
          if (rawText.isNotEmpty &&
              rawStart >= 0 &&
              tail.startsWith(rawText, rawStart) &&
              _findSafeInlineRawStart(
                    tail,
                    rawStart,
                    tailLen,
                    allowShortFenceChars: false,
                  ) >=
                  0) {
            _fastParaRawStart = rawStart;
            _fastTailKind = _fastQuote;
          }
        }
      }
      return;
    }

    // A list or table fast path resolves with no definition, which a
    // stream holding one would give a different answer.
    if (onlyBlock is ListNode && _definitions.isEmpty) {
      if (tail.codeUnitAt(tailLen - 1) != 0x0A && phase1.blocks.isNotEmpty) {
        final bool hasOpenList = _openListItems.isNotEmpty;
        final List<ListItemNode> tailItems = hasOpenList
            ? _openListTailItems
            : rawListItems(onlyBlock);
        if (tailItems.isEmpty) {
          return;
        }
        final ListItemNode lastItem = tailItems[tailItems.length - 1];
        if (lastItem.span.endOffset != baseOff + tailLen) {
          return;
        }
        final List<MarkdownBlockNode> itemChildren = rawListItemChildren(
          lastItem,
        );
        if (itemChildren.isEmpty ||
            itemChildren[itemChildren.length - 1] is! ParagraphNode) {
          return;
        }
        final ParagraphNode lastPara =
            itemChildren[itemChildren.length - 1] as ParagraphNode;
        if (lastPara.span.endOffset != baseOff + tailLen ||
            lastPara.span.startLine != lastPara.span.endLine) {
          return;
        }
        final int localParaStart = lastPara.span.startOffset - baseOff;
        if (localParaStart < 0 ||
            localParaStart >= tailLen ||
            tail.lastIndexOf('\n') >= localParaStart) {
          return;
        }
        final RawBlock lastRaw = phase1.blocks.last;
        final String expectedRawId = hasOpenList
            ? _openListLastTailBlockId
            : onlyBlock.blockId;
        if (lastRaw is! RawList || lastRaw.blockId != expectedRawId) {
          return;
        }
        if (lastRaw.items.length != newlyFrozen + tailItems.length) {
          return;
        }
        final RawListItem rawLastItem = lastRaw.items[lastRaw.items.length - 1];
        if (rawLastItem.children.length != itemChildren.length ||
            rawLastItem.children[rawLastItem.children.length - 1]
                is! RawParagraph) {
          return;
        }
        final String rawText =
            (rawLastItem.children[rawLastItem.children.length - 1]
                    as RawParagraph)
                .rawText;
        final int trimmedEnd = _trimRightEnd(tail, localParaStart, tailLen);
        final int rawStart = trimmedEnd - rawText.length;
        if (rawText.isNotEmpty &&
            rawStart >= localParaStart &&
            tail.startsWith(rawText, rawStart) &&
            _findSafeInlineRawStart(
                  tail,
                  rawStart,
                  tailLen,
                  allowShortFenceChars: false,
                ) >=
                0) {
          _fastParaRawStart = rawStart;
          _fastTailKind = _fastList;
        }
      }
      return;
    }

    if (onlyBlock is TableNode && _definitions.isEmpty) {
      if (onlyBlock.alignments.isEmpty || phase1.blocks.isEmpty) {
        return;
      }
      final RawBlock lastRaw = phase1.blocks.last;
      if (lastRaw is! RawTable || lastRaw.blockId != onlyBlock.blockId) {
        return;
      }
      if (tail.codeUnitAt(tailLen - 1) == 0x0A) {
        if (tailLen >= 2 && tail.codeUnitAt(tailLen - 2) != 0x0A) {
          _fastTableEndedWithNl = true;
          _fastTableLastLineStart = tailLen;
          _fastTailKind = _fastTable;
        }
      } else if (rawTableRows(onlyBlock).isNotEmpty) {
        final int lastLineStart = tail.lastIndexOf('\n') + 1;
        if (_startsWithTablePipe(tail, lastLineStart, tailLen)) {
          _fastTableEndedWithNl = false;
          _fastTableLastLineStart = lastLineStart;
          _fastTailKind = _fastTable;
        }
      }
    }
  }

  /// Whether a fast path that resolves inline text alone (a paragraph, a
  /// block quote's or list item's paragraph, a table row) may take [text].
  ///
  /// Under `resolveHtml` a tag can resolve into blocks: a paragraph splits
  /// at a block element, and a list item or table cell holds the blocks its
  /// HTML opens. Only a tail parse builds those, so under `resolveHtml` text
  /// that holds `<` takes the tail parse.
  @pragma('vm:prefer-inline')
  static bool _inlineFastPathTakes(String text, MarkdownOptions opts) =>
      !opts.resolveHtml || !text.contains('<');

  @pragma('vm:prefer-inline')
  static int _trimRightEnd(String tail, int minIndex, int tailLen) =>
      trimTrailingSpacesAndTabsEnd(tail, minIndex, tailLen);

  static int _findSafeInlineRawStart(
    String tail,
    int localStart,
    int tailLen, {
    required bool allowShortFenceChars,
  }) {
    int firstNonSpace = localStart;
    while (firstNonSpace < tailLen &&
        (tail.codeUnitAt(firstNonSpace) == 0x20 ||
            tail.codeUnitAt(firstNonSpace) == 0x09)) {
      firstNonSpace++;
    }
    if (firstNonSpace >= tailLen) {
      return -1;
    }
    final int firstCu = tail.codeUnitAt(firstNonSpace);
    if (firstCu >= 128 || _streamBlockStarterLut[firstCu] == 0) {
      return firstNonSpace;
    }
    if (allowShortFenceChars && (firstCu == 0x60 || firstCu == 0x7E)) {
      int p = firstNonSpace + 1;
      final int limit = firstNonSpace + 3 < tailLen
          ? firstNonSpace + 3
          : tailLen;
      while (p < limit && tail.codeUnitAt(p) == firstCu) {
        p++;
      }
      if (p < limit) {
        return firstNonSpace;
      }
    }
    return -1;
  }

  static const int _cutFlagValid = 1;
  static const int _cutFlagAfterBlank = 2;
  static const int _cutFlagReopenable = 4;

  int _freezeLeadingListItems(
    int parseStartOff,
    int settledBeforeParse,
    List<MarkdownBlockNode> tailBlocks,
    String tailSlice,
    MarkdownOptions opts, {
    required bool tailHadHeading,
    required Phase1Result phase1,
    required Phase2Result phase2,
    required int stop,
  }) {
    final TrailingListMeta? meta = _blockParser.trailingListMeta;
    if (meta == null ||
        _activeBlocks.length != 1 ||
        _activeBlocks[0] is! ListNode ||
        stop >= 0 ||
        phase1.budgetExceeded) {
      return 0;
    }
    final ListNode tailList = _activeBlocks[0] as ListNode;
    final List<ListItemNode> rawTail = rawListItems(tailList);
    final int m = rawTail.length;
    final Int32List? itemInlineAfter = meta.itemInlineAfter;
    if (m < 2 ||
        meta.list.blockId != tailList.blockId ||
        meta.itemBlocksAfter.length != m ||
        itemInlineAfter == null ||
        itemInlineAfter.length != 2 * m) {
      return 0;
    }
    int k = 0;
    for (int idx = m - 1; idx >= 1; idx--) {
      final int itemStartOffset = rawTail[idx].span.startOffset;
      final int localItemStart = itemStartOffset - parseStartOff;
      if (localItemStart >= 0 &&
          tailSlice.indexOf('\n', localItemStart) >= 0 &&
          _blockParser.isFinalItemFreezeBoundary(itemStartOffset)) {
        k = idx;
        break;
      }
    }
    if (k < 1) {
      return 0;
    }
    if (opts.resolveHtml) {
      // Off base at the list's start, a run takes the list's items in.
      if (_foldOpenAt(_settledBlocks.length)) {
        return 0;
      }
      // A raw tag in an item can reach the items after it, so an item that
      // holds raw HTML is not frozen, and neither is any item after it.
      for (int j = 0; j < k; j++) {
        if (blockHoldsRawHtml(rawTail[j])) {
          k = j;
          break;
        }
      }
      if (k < 1) {
        return 0;
      }
    }
    assert(() {
      debugStreamingFrozenListItems += k;
      return true;
    }());
    // Where the items this call freezes start: past any frozen before.
    final int frozenFrom = _tailOffset;
    if (_openListItems.isEmpty) {
      _openListBlockId = tailList.blockId;
      _openListOrdered = tailList.ordered;
      _openListStart = tailList.start;
      _openListDelimiter = tailList.delimiter;
      _openListSpanStartOffset = tailList.span.startOffset;
      _openListSpanStartLine = tailList.span.startLine;
      _openListHeadingsBefore = _settledHeadingTexts.length;
      _openListPrefixTight = true;
      if (_tbValid && _tbCheck(phase1, phase2, tailBlocks, parseStartOff)) {
        if (_tbHorizon < _openListSpanStartOffset) {
          _tbTake(phase1, _openListSpanStartOffset, settledBeforeParse);
          _tbHorizon = _openListSpanStartOffset;
        }
      }
    }
    for (int j = 0; j < k; j++) {
      final ListItemNode item = rawTail[j];
      _openListItems.add(item);
      if (tailHadHeading && blockContainsHeading(item)) {
        collectSettledHeadingTexts(item, opts, _settledHeadingTexts);
      }
    }
    final int looseAt = meta.firstLooseIndex;
    if (looseAt >= 0 && looseAt < k) {
      _openListPrefixTight = false;
    }
    _openListBlocksBefore = meta.itemBlocksAfter[k - 1];
    // The items' totals after them count from every settled block's.
    _frozenTokens =
        itemInlineAfter[2 * (k - 1)] - _tokensBefore(_settledBlocks.length);
    _frozenBytes =
        itemInlineAfter[2 * (k - 1) + 1] - _bytesBefore(_settledBlocks.length);
    _openListTailOffset = rawTail[k].span.startOffset;
    _openListTailLine = rawTail[k].span.startLine;
    if (_segmentsKept) {
      _frozenPieces.add(
        tailSlice.substring(
          frozenFrom - parseStartOff,
          _openListTailOffset - parseStartOff,
        ),
      );
    }
    _definitions.settleThrough(_openListTailOffset);
    _takeTailCitationsBefore(_openListTailOffset, _frozenCitations);
    final int listRaw = _tailRecord(tailBlocks.length - 1, streamRawBlockSlot);
    // The list's resolution may have refused in the items that froze.
    _frozenRefused = _frozenRefused || _tailRefused(listRaw);
    final List<ResolutionLogEntry>? listLog = _tailLog(listRaw);
    final bool listDecoded = _tailDecoded(listRaw);
    if (listLog != null || listDecoded) {
      if (listLog != null) {
        _frozenLogs.add(listLog);
      }
      _frozenDecoded = _frozenDecoded || listDecoded;
      _readers.record(
        _frozenUnit + _frozenGroups++,
        <List<ResolutionLogEntry>?>[listLog],
        decoded: listDecoded,
      );
    }
    final List<MarkdownFootnoteReference> phase2Refs =
        phase2.undefinedFootnoteReferences;
    if (phase2Refs.isNotEmpty) {
      for (int r = 0; r < phase2Refs.length; r++) {
        final MarkdownFootnoteReference ref = phase2Refs[r];
        if (ref.span.startOffset >= _settledBlocksOffset &&
            ref.span.endOffset <= _openListTailOffset) {
          (_openListUndefinedFootnotes ??= <MarkdownFootnoteReference>[]).add(
            ref,
          );
        }
      }
    }
    _tail = tailSlice.substring(_openListTailOffset - parseStartOff);
    _advanceTailGroup();
    return k;
  }

  void _settleLeadingTailBlocks(
    int parseStartOff,
    int settledBeforeParse,
    List<MarkdownBlockNode> tailBlocks,
    String tailSlice,
    MarkdownOptions opts, {
    required bool tailHadHeading,
    required Phase1Result phase1,
    required Phase2Result phase2,
  }) {
    final int m = tailBlocks.length;
    // The tail's last block may settle too when definitions follow it: a
    // definition builds no block of the main body, so the text after the
    // last block is theirs.
    final int definitionsAt = m == 0
        ? -1
        : _definitionsAfter(
            tailBlocks[m - 1],
            parseStartOff,
            tailSlice,
            phase1,
          );
    final int pairCount = definitionsAt < 0 ? m - 1 : m;
    if (pairCount <= 0) {
      _activeBlocks = tailBlocks;
      return;
    }
    final ReusableNormalizedBlockParser bp = _blockParser;
    if (parseStartOff == 0 && bp.lastUnclosedFrontmatterChar != 0) {
      final int nl1 = tailSlice.indexOf('\n');
      if (nl1 < 0 || tailSlice.indexOf('\n', nl1 + 1) < 0) {
        _activeBlocks = tailBlocks;
        return;
      }
    }

    if (_cutFlags.length < pairCount) {
      int cap = _cutFlags.length;
      while (cap < pairCount) {
        cap *= 2;
      }
      _cutFlags = Uint8List(cap);
      _cutCoords = Int32List(cap * 2);
    }

    final int tailLen = tailSlice.length;
    int bestCount = 0;
    int bestOffset = 0;
    int bestLine = 1;
    bool bestAfterBlank = false;
    final bool closeLogReadable =
        !bp.lastHadUnclosedFrontmatter && !phase1.budgetExceeded;
    if (opts.resolveHtml) {
      _foldForSettle(tailBlocks);
    }
    final int foldBase = _settledBlocks.length;

    for (int i = 0; i < pairCount; i++) {
      _cutFlags[i] = 0;
      final MarkdownBlockNode candidate = tailBlocks[i];
      final MarkdownBlockNode? nextBlock = i + 1 < m ? tailBlocks[i + 1] : null;

      if (!debugDisableStreamSettleDeferral &&
          _mustDeferBoundary(
            i,
            candidate,
            opts,
            closeLogReadable,
            foldIndex: foldBase + i + 1,
          )) {
        break;
      }

      if (!_tailBlockEndsRawBlock(i, m)) {
        // The raw block goes on past [candidate], so no cut here leaves it
        // whole; a later block of it may still end at a cut.
        continue;
      }

      final int localEnd = candidate.span.endOffset - parseStartOff;
      final int localNextStart = nextBlock == null
          ? definitionsAt
          : nextBlock.span.startOffset - parseStartOff;
      if (candidate is! FrontmatterNode &&
          (localEnd <= 0 ||
              localEnd > localNextStart ||
              localEnd > tailLen ||
              tailSlice.codeUnitAt(localEnd - 1) != 0x0A)) {
        break;
      }

      int h = localNextStart;
      while (h > localEnd && tailSlice.codeUnitAt(h - 1) != 0x0A) {
        h--;
      }

      bool valid = false;
      int cutOffset = 0;
      int cutLine = 1;
      bool cutAfterBlank = false;
      bool cutReopenable = false;

      if (localEnd < h) {
        bool allBlankWs = true;
        int blankLines = 0;
        for (int p = localEnd; p < h; p++) {
          final int cu = tailSlice.codeUnitAt(p);
          if (cu == 0x0A) {
            blankLines++;
          } else if (!isSpaceOrTab(cu)) {
            allBlankWs = false;
            break;
          }
        }
        if (allBlankWs &&
            blankLines > 0 &&
            !(candidate is ListNode &&
                (nextBlock is ListNode ||
                    _lineCanStillBecomeListItem(tailSlice, h)))) {
          cutOffset = parseStartOff + h;
          if (bp.isFinalCutBoundary(cutOffset)) {
            valid = true;
            cutLine = candidate.span.endLine + 1 + blankLines;
            cutAfterBlank = true;
            cutReopenable =
                candidate is ListNode ||
                (candidate is CodeBlockNode && !candidate.isFenced);
          }
        }
      } else if (localEnd == h) {
        final bool selfClosed =
            candidate is FrontmatterNode ||
            candidate is HeadingNode ||
            candidate is ThematicBreakNode ||
            (candidate is CodeBlockNode && candidate.isFenced) ||
            candidate is MathBlockNode;
        bool canSettleCutB = selfClosed;
        if (!selfClosed) {
          final bool openEndedNonHtml =
              candidate is ParagraphNode ||
              candidate is TableNode ||
              candidate is BlockQuoteNode ||
              candidate is AlertNode ||
              candidate is ListNode ||
              (candidate is CodeBlockNode && !candidate.isFenced);
          if (openEndedNonHtml) {
            canSettleCutB = tailSlice.indexOf('\n', h) >= 0;
          }
        }
        if (canSettleCutB) {
          cutOffset = parseStartOff + localEnd;
          if (bp.isFinalCutBoundary(cutOffset)) {
            valid = true;
            cutLine = candidate.span.endLine + 1;
            cutAfterBlank = candidate is FrontmatterNode;
            cutReopenable = !selfClosed;
          }
        }
      }

      if (valid) {
        _cutFlags[i] =
            _cutFlagValid |
            (cutAfterBlank ? _cutFlagAfterBlank : 0) |
            (cutReopenable ? _cutFlagReopenable : 0);
        _cutCoords[2 * i] = cutOffset;
        _cutCoords[2 * i + 1] = cutLine;
        bestCount = i + 1;
        bestOffset = cutOffset;
        bestLine = cutLine;
        bestAfterBlank = cutAfterBlank;
      }
    }

    if (bestCount > 0) {
      int runningOffset = _settledBlocksOffset;
      int runningLine = _settledBlocksLine;
      bool runningAfterBlank = _settledBlocksAfterBlank;
      final String frozenText = _segmentsKept ? _frozenText : '';
      // A tail whose units read nothing and noted no flag holds no log, no
      // decoded text and no refusal for a block to take.
      final bool tailNoted = _tailNoted;

      for (int j = 0; j < bestCount; j++) {
        MarkdownBlockNode block = tailBlocks[j];
        final int flags = _cutFlags[j];
        final bool validCut = (flags & _cutFlagValid) != 0;
        final bool cutReopenable = (flags & _cutFlagReopenable) != 0;
        final bool reopenableAtEnd;
        final int headingsBefore;
        final int index = _settledBlocks.length;
        final int raw = _tailRecord(j, streamRawBlockSlot);
        final bool firstOfRaw =
            j == 0 || _tailRecord(j - 1, streamRawBlockSlot) != raw;
        int extraFlags = 0;
        bool refused = false;

        if (j == 0 && _openListItems.isNotEmpty) {
          // The frozen items settle inside the list they belong to: what
          // they read is that block's.
          _readers.truncateFrom(_frozenUnit);
          _frozenGroups = 0;
          _readers.record(index, <List<ResolutionLogEntry>?>[
            ..._frozenLogs,
            _tailLog(raw),
          ], decoded: _frozenDecoded || _tailDecoded(raw));
          _settledCitations.addAll(_frozenCitations);
          _frozenCitations = <_Citation>[];
          _setSettledLog(index, null);
          extraFlags = _flagUnlogged;
          refused = _frozenRefused || _tailRefused(raw);
          _frozenLogs = <List<ResolutionLogEntry>?>[];
          _frozenDecoded = false;
          _frozenPieces = <String>[];
          final ListNode tailList = block as ListNode;
          headingsBefore = _openListHeadingsBefore;
          block = _materializeMergedOpenList(tailList);
          if (tailHadHeading) {
            _recordSettledBlockHeadings(tailList, opts);
          }
          reopenableAtEnd = true;
          final List<MarkdownFootnoteReference>? openRefs =
              _openListUndefinedFootnotes;
          if (openRefs != null && openRefs.isNotEmpty) {
            (_settledUndefinedFootnotes ??= <MarkdownFootnoteReference>[])
                .addAll(openRefs);
          }
          _clearOpenList(restoreHeadings: false);
        } else {
          headingsBefore = _settledHeadingTexts.length;
          if (tailHadHeading) {
            _recordSettledBlockHeadings(block, opts);
          }
          reopenableAtEnd = !validCut || cutReopenable;
          if (firstOfRaw && tailNoted) {
            final List<ResolutionLogEntry>? log = _tailLog(raw);
            final bool decoded = _tailDecoded(raw);
            // A block that read nothing and whose text is its source is not
            // held, as for a later block of the same raw block.
            if (log != null || decoded) {
              _readers.record(index, <List<ResolutionLogEntry>?>[
                log,
              ], decoded: decoded);
            }
            _setSettledLog(index, log);
            refused = _tailRefused(raw);
          } else {
            _setSettledLog(index, null);
          }
        }

        // A post-pass that opens blocks inside a block charges them after all
        // lines in a full parse; a settled block's totals could not carry
        // that. The definition-list settle deferral keeps every block that
        // holds a definition list from settling.
        assert(
          debugDisableStreamSettleDeferral ||
              !opts.definitionLists ||
              !_holdsDefinitionList(block),
          'a block holding a definition list settled',
        );

        _settledBlocks.add(block);
        _storeTailBlockMeta(
          j,
          refused: refused,
          offsetBefore: runningOffset,
          lineBefore: runningLine,
          headingsBefore: headingsBefore,
          afterBlankBefore: runningAfterBlank,
          reopenableAtEnd: reopenableAtEnd,
          cutBefore: j == 0 || (_cutFlags[j - 1] & _cutFlagValid) != 0,
        );
        _settledMeta[_metaStride * index + _metaFlags] |= extraFlags;

        if (validCut) {
          runningOffset = _cutCoords[2 * j];
          runningLine = _cutCoords[2 * j + 1];
          runningAfterBlank = (flags & _cutFlagAfterBlank) != 0;
        }
      }

      if (_tbValid) {
        _tbSettle(
          parseStartOff,
          tailBlocks,
          bestCount,
          bestOffset,
          settledBeforeParse,
          phase1,
          phase2,
        );
      }
      final List<MarkdownFootnoteReference> phase2Refs =
          phase2.undefinedFootnoteReferences;
      if (phase2Refs.isNotEmpty) {
        for (int r = 0; r < phase2Refs.length; r++) {
          final MarkdownFootnoteReference ref = phase2Refs[r];
          if (ref.span.endOffset <= bestOffset) {
            (_settledUndefinedFootnotes ??= <MarkdownFootnoteReference>[]).add(
              ref,
            );
          }
        }
      }
      final int consumed = bestOffset - parseStartOff;
      _definitions.settleThrough(bestOffset);
      _takeTailCitationsBefore(bestOffset, _settledCitations);
      if (frozenText.isNotEmpty) {
        _addSegment(_settledBlocksOffset, frozenText, frozenText.length);
      }
      if (_segmentsKept && consumed > 0) {
        assert(_settledBlocksOffset + frozenText.length == parseStartOff);
        final int settledLength = consumed > tailLen ? tailLen : consumed;
        // The tail's string is kept whole while what it holds past the
        // settled part does not pass that part in length.
        _addSegment(
          parseStartOff,
          tailLen - settledLength <= settledLength
              ? tailSlice
              : tailSlice.substring(0, settledLength),
          settledLength,
        );
      }
      _advanceSettledTailState(
        consumed >= tailLen
            ? ''
            : (consumed > 0 ? tailSlice.substring(consumed) : tailSlice),
        bestOffset,
        bestLine,
        nextAfterBlank: bestAfterBlank,
      );
      _activeBlocks = bestCount == m
          ? emptyFrozenBlockList
          : m - bestCount == 1
          ? freezeFreshList(<MarkdownBlockNode>[tailBlocks[bestCount]])
          : freezeFreshList(copyListRange(tailBlocks, bestCount));
    } else {
      _activeBlocks = tailBlocks;
    }
  }

  /// Whether [phase1], a tail parse, took a link, footnote or abbreviation
  /// definition.
  @pragma('vm:prefer-inline')
  static bool _holdsDefinitions(Phase1Result phase1) =>
      phase1.linkDefinitions.isNotEmpty ||
      phase1.footnoteDefinitions.isNotEmpty ||
      phase1.abbreviations.isNotEmpty;

  /// The tail offset in [tailSlice], parsed from [parseStartOff], where the
  /// definitions after [last], the tail parse's last block, start: the first
  /// character after it that is not a space, tab or line feed, when
  /// [phase1] took a definition, left nothing out and has text there. Only a
  /// definition, which builds no block of the main body, lies past the last
  /// block of such a parse. That block can end before the raw block it was
  /// made from does, where HTML split it and dropped what came last. -1
  /// otherwise.
  static int _definitionsAfter(
    MarkdownBlockNode last,
    int parseStartOff,
    String tailSlice,
    Phase1Result phase1,
  ) {
    if (!_holdsDefinitions(phase1) ||
        phase1.budgetExceeded ||
        phase1.omittedFromOffset >= 0) {
      return -1;
    }
    final int lastEnd = last.span.endOffset;
    final int rawEnd = phase1.blocks.last.span.endOffset;
    final int end = (rawEnd > lastEnd ? rawEnd : lastEnd) - parseStartOff;
    for (int i = end < 0 ? 0 : end; i < tailSlice.length; i++) {
      final int cu = tailSlice.codeUnitAt(i);
      if (cu != 0x0A && !isSpaceOrTab(cu)) {
        return i;
      }
    }
    return -1;
  }

  /// Whether the block starting at [blockStart] in [tail] starts on the
  /// tail's last line, that line has no line ending yet, and more text can
  /// still turn it into a list item that joins the list before it.
  ///
  /// A blank line closes every block but a list: a following line that is
  /// an item of the same kind joins the list and makes it loose. While the
  /// line is unterminated, up to three spaces then one to nine digits read
  /// as a paragraph and can still become an ordered item (`2` becomes
  /// `2. two`), and a bullet marker followed by a space or tab reads as a
  /// thematic break and can still become a bullet item (`- - -` becomes
  /// `- - - x`). Any other line start has already decided whether the line
  /// is a list item, and its indentation decides whether it continues the
  /// list's last item.
  @pragma('vm:never-inline')
  static bool _lineCanStillBecomeListItem(String tail, int blockStart) {
    final int tailLen = tail.length;
    int lineStart = blockStart;
    while (lineStart > 0 && tail.codeUnitAt(lineStart - 1) != 0x0A) {
      lineStart--;
    }
    for (int i = blockStart; i < tailLen; i++) {
      if (tail.codeUnitAt(i) == 0x0A) {
        return false;
      }
    }
    int p = lineStart;
    while (p < tailLen && p - lineStart < 3 && tail.codeUnitAt(p) == 0x20) {
      p++;
    }
    if (p >= tailLen) {
      return false;
    }
    final int first = tail.codeUnitAt(p);
    if (first == 0x2D || first == 0x2A || first == 0x2B) {
      if (p + 1 >= tailLen) {
        return false;
      }
      final int next = tail.codeUnitAt(p + 1);
      return next == 0x20 || next == 0x09;
    }
    final int digitsStart = p;
    while (p < tailLen) {
      final int cu = tail.codeUnitAt(p);
      if (cu < 0x30 || cu > 0x39) {
        return false;
      }
      p++;
    }
    return p - digitsStart >= 1 && p - digitsStart <= 9;
  }

  /// Whether block [index] of the last tail parse's result, [candidate],
  /// must stay in the tail, and with it every block after it.
  ///
  /// Without `resolveHtml`, an HTML block waits while an HTML container
  /// the container post-passes fold (`<details>`, `<figure>`, `<div>`) is
  /// open after it: a closing tag arriving later folds the opener and the
  /// blocks after it into one container, which a settled opener could not
  /// join. The block parser decides that with the close log it writes as
  /// each top-level block closes
  /// (`ReusableNormalizedBlockParser.lastBlockLeavesContainerOpen`), so any
  /// other HTML block settles as a paragraph does. The log describes the
  /// document only when [closeLogReadable] (the parse ended inside the block
  /// budget with no unclosed frontmatter opener); otherwise every HTML block
  /// waits.
  ///
  /// Under `resolveHtml` the document stream's fold owns HTML containers,
  /// and the block reads the fold's fact instead ([_foldStopsAt]), at the
  /// boundary [foldIndex] after the block. A block settles while the stream
  /// is at base after it, or while the fold-layer node it belongs to is open
  /// there and the fold took its snapshot, which the fold cursor goes on
  /// from; a block after which the fold could not go on waits.
  ///
  /// A block that holds a definition list always waits
  /// ([_holdsDefinitionList]).
  @pragma('vm:never-inline')
  bool _mustDeferBoundary(
    int index,
    MarkdownBlockNode candidate,
    MarkdownOptions opts,
    bool closeLogReadable, {
    required int foldIndex,
  }) {
    if (opts.resolveHtml) {
      // The fold's fact: after the block a fold-layer node is open where
      // the fold took no state, so the fold could not go on from there.
      return _foldStopsAt(foldIndex) ||
          (opts.definitionLists && _holdsDefinitionList(candidate));
    }
    if (candidate is HtmlBlockNode) {
      if (!opts.detailsBlocks &&
          !foldsFigureContainers(opts) &&
          !opts.alignedBlocks) {
        return false;
      }
      return !closeLogReadable ||
          _blockParser.lastBlockLeavesContainerOpen(
            _tailRecord(index, streamRawBlockSlot),
          );
    }
    return opts.definitionLists && _holdsDefinitionList(candidate);
  }

  /// Whether [block] is a definition list, or a container that holds one.
  ///
  /// The definition-list post-pass builds every definition list at the top
  /// level after the last line, charging the blocks a definition opens to the
  /// block budget after every line of the parse while a settled block's totals
  /// are fixed when it settles. A block that holds a definition list therefore
  /// never settles.
  ///
  /// Only the top-level pass builds definition lists, so one sits either at the
  /// top level or inside the HTML containers (`<details>`, `<figure>`, aligned
  /// blocks) that pass wraps around top-level blocks, which can nest under
  /// `resolveHtml`. A block quote or list never holds one.
  static bool _holdsDefinitionList(MarkdownBlockNode block) {
    switch (block) {
      case DefinitionListNode():
        return true;
      case DetailsBlockNode():
        final List<MarkdownBlockNode> children = rawDetailsChildren(block);
        for (int i = 0; i < children.length; i++) {
          if (_holdsDefinitionList(children[i])) {
            return true;
          }
        }
        return false;
      case FigureBlockNode():
        final List<MarkdownBlockNode> children = rawFigureChildren(block);
        for (int i = 0; i < children.length; i++) {
          if (_holdsDefinitionList(children[i])) {
            return true;
          }
        }
        return false;
      case AlignedBlockNode():
        final List<MarkdownBlockNode> children = rawAlignedChildren(block);
        for (int i = 0; i < children.length; i++) {
          if (_holdsDefinitionList(children[i])) {
            return true;
          }
        }
        return false;
      default:
        return false;
    }
  }

  /// Whether the blocks of [phase1] may hold a heading that takes a slug in
  /// the settled headings' order: Phase 1 saw one, or raw tags make headings
  /// (`resolveHtml`), which only the resolution of the inlines around them
  /// shows.
  static bool _mayRecordHeadings(Phase1Result phase1, MarkdownOptions opts) =>
      opts.headingSlugs && (phase1.hasHeading || opts.resolveHtml);

  @pragma('vm:never-inline')
  void _recordSettledBlockHeadings(
    MarkdownBlockNode candidate,
    MarkdownOptions opts,
  ) => _collectHeadingTexts(candidate, opts, _settledHeadingTexts);

  /// Adds the texts of the headings in [candidate] that take a slug from
  /// the settled heading texts to [out].
  static void _collectHeadingTexts(
    MarkdownBlockNode candidate,
    MarkdownOptions opts,
    List<String> out,
  ) {
    if (candidate is HeadingNode) {
      if (headingTakesGeneratedSlug(candidate, opts)) {
        out.add(headingSlugBaseOf(candidate));
      }
    } else if (candidate is! ParagraphNode &&
        candidate is! CodeBlockNode &&
        candidate is! ThematicBreakNode &&
        candidate is! FrontmatterNode &&
        blockContainsHeading(candidate)) {
      collectSettledHeadingTexts(candidate, opts, out);
    }
  }

  @pragma('vm:never-inline')
  void _reparseTailColdFallback(
    MarkdownOptions opts, {
    String? fullSourceOverride,
    String? fullNormOverride,
  }) {
    _publishedActive = emptyFrozenBlockList;
    if (_rawLength == 0) {
      _activeBlocks = emptyFrozenBlockList;
      _settledUndefinedFootnotes = null;
      _openListUndefinedFootnotes = null;
      _activeUndefinedFootnotes = const <MarkdownFootnoteReference>[];
      _fastTailKind = _fastNone;
      _currentDocument = createFrozenDocument(
        source: '',
        options: opts,
        blocks: emptyFrozenBlockList,
        outline: const <MarkdownOutlineItem>[],
        footnotes: const <FootnoteDefinitionNode>[],
        remoteImageAddresses: const <String>[],
        normalizedSource: '',
        html: '',
        omittedFrom: null,
      );
      return;
    }
    _activeBlocks = emptyFrozenBlockList;
    _activeUndefinedFootnotes = const <MarkdownFootnoteReference>[];
    _fastTailKind = _fastNone;
    _currentDocument = createFrozenDocument(
      source: fullSourceOverride,
      sourceChunks: fullSourceOverride == null ? _rawChunks : null,
      sourceChunkCount: fullSourceOverride == null ? _rawChunks.length : 0,
      sourceLength: fullSourceOverride == null ? _rawLength : 0,
      options: opts,
      blocks: emptyFrozenBlockList,
      outline: const <MarkdownOutlineItem>[],
      footnotes: const <FootnoteDefinitionNode>[],
      remoteImageAddresses: const <String>[],
      normalizedSource: fullNormOverride,
      html: '',
      omittedFrom: null,
    );
  }
}

/// The omitted rest of a stream while a block-budget stop is recorded and
/// appends parse nothing: where it starts once fixed, the line of the
/// buffer's end, and while no start is fixed, the start of the line open
/// at the end of the buffer.
final class _StopRest {
  _StopRest({
    required this.startOffset,
    required this.startLine,
    required this.lineAtEnd,
    required this.openLineOffset,
    required this.endsWithLineFeed,
  });

  /// The normalized offset where the omitted rest starts, or -1 while only
  /// spaces, tabs and line feeds follow the stop.
  int startOffset;

  /// The line [startOffset] lies on (0 while it is -1).
  int startLine;

  /// The line a character appended at the end of the buffer lies on.
  int lineAtEnd;

  /// The normalized offset where the line open at the end of the buffer
  /// starts, while [startOffset] is -1.
  int openLineOffset;

  /// Whether the buffer ends with a line feed, so its last character lies
  /// on the line before [lineAtEnd].
  bool endsWithLineFeed;

  /// Reads [added], the normalized text an `append` adds after the stop,
  /// which ends at normalized offset [end]: its line feeds move the end's
  /// line on, and while no start is fixed, its first character other than
  /// a space, a tab or a line feed fixes the start at the start of the
  /// line that holds it.
  void track(String added, int end) {
    final int len = added.length;
    final int chunkStart = end - len;
    int i = 0;
    if (startOffset < 0) {
      for (; i < len; i++) {
        final int cu = added.codeUnitAt(i);
        if (cu == 0x0A) {
          lineAtEnd++;
          openLineOffset = chunkStart + i + 1;
        } else if (cu != 0x20 && cu != 0x09) {
          startOffset = openLineOffset;
          startLine = lineAtEnd;
          break;
        }
      }
    }
    for (
      int nl = added.indexOf('\n', i);
      nl != -1;
      nl = added.indexOf('\n', nl + 1)
    ) {
      lineAtEnd++;
    }
    endsWithLineFeed = added.codeUnitAt(len - 1) == 0x0A;
  }
}
