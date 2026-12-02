import 'dart:collection';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart';
import 'block_parser.dart';
import 'budgets.dart';
import 'document.dart';
import 'engine.dart';
import 'frontmatter.dart';
import 'inline_parser.dart';
import 'options.dart';

final class _PrefixedBlockList extends ListBase<MarkdownBlockNode>
    with PackageUnmodifiableListMixin<MarkdownBlockNode> {
  _PrefixedBlockList(this._prefix, this._prefixLength, this._suffix);

  final List<MarkdownBlockNode> _prefix;
  final int _prefixLength;
  final List<MarkdownBlockNode> _suffix;

  @override
  bool get isEmpty => false;

  @override
  bool get isNotEmpty => true;

  @override
  int get length => _prefixLength + _suffix.length;

  @override
  MarkdownBlockNode operator [](int index) {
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

/// Disables the settle deferral for HTML blocks and definition lists that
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

/// Code units the frontmatter closer scan of `StreamingMarkdownController`
/// searched for a line feed since the last [debugResetStreamingCounters].
/// Counted only while asserts are enabled. Package-internal.
@visibleForTesting
int debugStreamingCloserScanUnits = 0;

/// Sets every streaming debug counter to 0.
@visibleForTesting
void debugResetStreamingCounters() {
  debugStreamingTailParses = 0;
  debugStreamingFullParses = 0;
  debugStreamingRestarts = 0;
  debugStreamingCloserScanUnits = 0;
}

/// The normalized text [controller] holds: the settled prefix, read from
/// the raw buffer through the controller's own normalization fact as
/// `replaceText` reads it, followed by the unsettled tail. Null on the
/// definitions route, where the controller parses the raw buffer itself and
/// keeps no tail. On every other route it equals
/// `normalizeMarkdownSource(controller.buffer)`. Package-internal.
@visibleForTesting
String? debugStreamingNormalizedText(StreamingMarkdownController controller) {
  if (controller._hasDefinitions) {
    return null;
  }
  final int settledOffset = controller._settledOffset;
  if (settledOffset == 0) {
    return controller._tail;
  }
  final String raw = controller.buffer;
  final String source = controller._sawNormalization
      ? normalizeMarkdownSource(raw)
      : raw;
  return '${source.substring(0, settledOffset)}${controller._tail}';
}

/// Incremental streaming Markdown parser tailored for token-by-token feeds such
/// as LLM completions, freezing settled top-level blocks and re-parsing only
/// the active trailing slice on each chunk.
final class StreamingMarkdownController {
  /// Creates a [StreamingMarkdownController].
  StreamingMarkdownController({
    this.engine = const MarkdownEngine(),
    MarkdownOptions? options,
  }) : _options = options {
    _currentDocument = createFrozenDocument(
      source: '',
      options: effectiveOptions,
      blocks: emptyFrozenBlockList,
      outline: const <MarkdownOutlineItem>[],
      footnotes: const <FootnoteDefinitionNode>[],
      remoteImageAddresses: const <String>[],
      normalizedSource: '',
      html: '',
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
  int _settledOffset = 0;
  int _settledLine = 1;

  /// Where the last settled list began: its index in [_settledBlocks]
  /// (-1 when the last settled block is not a list), the settled offset
  /// and line before it, and the settled-heading count before it.
  int _lastListIndex = -1;
  int _lastListOffset = 0;
  int _lastListLine = 1;
  int _lastListHeadingCount = 0;
  int _tailGroupId = 0;
  String _tailIdPrefix = '';
  MarkdownFrontmatter? _frontmatter;

  /// While the controller keeps blocks that a parse from the document start
  /// settled on a frontmatter opener no line has closed, the normalized
  /// offset of the first line not yet checked for a closer; -1 otherwise.
  /// That parse rejected every line before it. A closer makes everything
  /// from the document start through it frontmatter, so its arrival
  /// discards the kept state and parses again from the document start.
  int _fmCheckFrom = -1;

  /// The opener character (`frontmatterOpenerChar`) while [_fmCheckFrom]
  /// is set.
  int _fmOpenerChar = 0;
  bool _hasDefinitions = false;
  bool _isFinished = false;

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
      _reusableBlockResolver ??= ReusableBlockInlineResolver(effectiveOptions);

  ReusableNormalizedBlockParser get _blockParser =>
      _reusableBlockParser ??= ReusableNormalizedBlockParser(effectiveOptions)
        ..streamRecording = true;

  // The boundary table of the settled prefix. Each tail parse records
  // resumable boundaries with the block parser's own rule; the controller
  // copies the records the settled blocks decide, rebased onto the settled
  // prefix, and keeps the budget use before the settled offset.

  /// Boundary records of the settled prefix, [boundaryRecordStride] integers
  /// each, the first [_tbN] in use.
  Int32List _tb = Int32List(boundaryRecordStride * 64);
  int _tbN = 0;

  /// Whether the settled prefix's table is exact. Once cleared, it stays
  /// cleared until `_clearParsingState`, and [finish] attaches no table.
  bool _tbValid = true;

  /// Whether [replaceText] ran since the raw buffer was last emptied. A
  /// fact about the raw buffer's history, not about the parse, so clearing
  /// the parsing state keeps it, and while it is set the settled prefix's
  /// table stays invalid.
  bool _tbReplaced = false;

  /// Blocks opened, inline tokens used and reference bytes expanded before
  /// the settled offset.
  int _tbBlocks = 0;
  int _tbTokens = 0;
  int _tbBytes = 0;

  /// The line start up to which the settled records decide every line; the
  /// next tail parse records only past it, or from the document start while
  /// negative.
  int _tbHorizon = -1;

  /// Inline tokens and expanded bytes after each top-level block of the last
  /// tail parse, two integers per block.
  Int32List _tbAfter = Int32List(128);

  void _tbReset() {
    _tbN = 0;
    _tbValid = !_tbReplaced;
    _tbBlocks = 0;
    _tbTokens = 0;
    _tbBytes = 0;
    _tbHorizon = -1;
  }

  /// Appends [phase1]'s records with offsets up to [limit] (all of them when
  /// [limit] is negative), rebased onto the settled prefix.
  void _tbTake(
    Phase1Result phase1,
    int limit,
    int settledBase,
    List<MarkdownBlockNode> tailBlocks,
    int baseOff,
  ) {
    final Int32List? rec = phase1.boundaryRecords;
    final int count = phase1.boundaryRecordCount;
    if (rec == null) {
      return;
    }
    if (baseOff > 0 && count > 0) {
      // The block parser stores no blocks-before for its first record,
      // which is zero from the document start. A tail's first record follows
      // the tail blocks that end at or before it: take the blocks opened
      // when the last of them closed.
      final Int32List log = _blockParser.lastTopCloseLog!;
      int j = 0;
      while (j < tailBlocks.length && tailBlocks[j].span.endOffset <= rec[0]) {
        j++;
      }
      rec[boundaryBlocksBeforeSlot] = j == 0 ? 0 : log[2 * (j - 1)];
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
      _tb[dst + 3] = rec[src + 3] + _tbBlocks;
      _tb[dst + 4] = rec[src + 4] + _tbTokens;
      _tb[dst + 5] = rec[src + 5] + _tbBytes;
      _tbN++;
    }
  }

  /// Whether the last tail parse's close log maps one-to-one onto its [n]
  /// top-level blocks ([fm] of them frontmatter), no post-pass opened blocks
  /// after its last close, and it hit no state the table cannot carry;
  /// clears [_tbValid] otherwise.
  bool _tbCheck(Phase1Result phase1, Phase2Result phase2, int n, int fm) {
    final ReusableNormalizedBlockParser bp = _blockParser;
    final int roots = bp.lastRootChildCount;
    if (bp.lastHadUnclosedFrontmatter ||
        phase1.budgetExceeded ||
        phase2.budgetTruncated ||
        bp.lastTopCloseCount != roots ||
        roots + fm != n ||
        (roots > 0 &&
            bp.lastTopCloseLog![2 * (roots - 1)] != phase1.totalBlockCount)) {
      _tbValid = false;
    }
    return _tbValid;
  }

  /// Takes the records the first [k] settled blocks decide, up to the line
  /// where block [k] starts, and advances the budget base past them.
  void _tbSettle(
    String tail,
    int baseOff,
    List<MarkdownBlockNode> tailBlocks,
    int k,
    int settledBase,
    Phase1Result phase1,
    Phase2Result phase2,
  ) {
    final int n = tailBlocks.length;
    final int fm = baseOff == 0 && n > 0 && tailBlocks[0] is FrontmatterNode
        ? 1
        : 0;
    if (!_tbCheck(phase1, phase2, n, fm)) {
      return;
    }
    final Int32List log = _blockParser.lastTopCloseLog!;
    final int lastSlot = k - 1 - fm;
    if (lastSlot >= 0 && log[2 * lastSlot + 1] != 0) {
      // A definition list or HTML container is still open after the last
      // settled block, so the next tail parse cannot start from the idle
      // state a full parse has there. The settle deferral for HTML blocks and
      // definition lists keeps this unreachable; this check backs it up.
      _tbValid = false;
      return;
    }
    int h = tailBlocks[k].span.startOffset - baseOff;
    while (h > 0 && tail.codeUnitAt(h - 1) != 0x0A) {
      h--;
    }
    final int horizon = baseOff + h;
    _tbTake(phase1, horizon, settledBase, tailBlocks, baseOff);
    _tbHorizon = horizon;
    if (lastSlot >= 0) {
      _tbBlocks += log[2 * lastSlot];
    }
    _tbTokens += _tbAfter[2 * (k - 1)];
    _tbBytes += _tbAfter[2 * (k - 1) + 1];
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
  /// Empty during the notification that publishes a discard of settled
  /// blocks (see [settledPrefixBlockCount]).
  List<MarkdownBlockNode> get settledBlocks =>
      _signalPhase ? emptyFrozenBlockList : _settledBlocksView();

  /// Trailing active blocks currently open/re-parsed on new chunks.
  ///
  /// Every block of the document during the notification that publishes a
  /// discard of settled blocks (see [settledPrefixBlockCount]).
  List<MarkdownBlockNode> get activeBlocks =>
      _signalPhase ? rawDocumentBlocks(_currentDocument) : _activeBlocks;

  /// Count of settled top-level blocks currently frozen.
  ///
  /// 0 during the notification that publishes a discard of settled blocks
  /// (see [settledPrefixBlockCount]).
  int get settledBlockCount => _signalPhase ? 0 : _settledBlocks.length;

  /// Exact prefix length of `currentDocument.blocks` whose block objects are
  /// frozen and identical by reference across subsequent active-tail chunks.
  ///
  /// Returns `0` when no blocks have settled yet or when link, footnote, or
  /// abbreviation definitions force full-document reparsing during active
  /// streaming (`!isFinished`). When positive, `0 <= settledPrefixBlockCount <=
  /// currentDocument.blocks.length`, every index `0 <= i < settledPrefixBlockCount`
  /// satisfies `identical(currentDocument.blocks[i], settledBlocks[i])`
  /// (inclusive of any leading [FrontmatterNode] when `options.frontmatter` is
  /// enabled), and `currentDocument.blocks.sublist(settledPrefixBlockCount)`
  /// matches `activeBlocks`. After [finish] completes without a subsequent
  /// [append], [replaceText], or [reset], this equals
  /// `currentDocument.blocks.length`.
  int get settledPrefixBlockCount => _signalPhase ? 0 : _settledPrefixCount();

  int _settledPrefixCount() {
    if (_hasDefinitions && !_isFinished) {
      return 0;
    }
    final int docLen = rawDocumentBlocks(_currentDocument).length;
    return _settledBlocks.length <= docLen ? _settledBlocks.length : docLen;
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

  /// Removes a previously registered [listener].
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

  void _resetSettledBlocks() {
    if (_settledBlocks.isNotEmpty && _publishedSettledCount > 0) {
      _discardPending = true;
    }
    _lastListIndex = -1;
    if (_settledShared) {
      _settledBlocks = <MarkdownBlockNode>[];
      _settledShared = false;
    } else {
      _settledBlocks.clear();
    }
  }

  void _truncateSettledBlocks(int targetLen) {
    if (targetLen < _settledBlocks.length &&
        targetLen < _publishedSettledCount) {
      _discardPending = true;
    }
    if (_lastListIndex >= targetLen) {
      _lastListIndex = -1;
    }
    if (_settledShared) {
      _settledBlocks = _settledBlocks.sublist(0, targetLen);
      _settledShared = false;
    } else {
      _settledBlocks.length = targetLen;
    }
  }

  @pragma('vm:prefer-inline')
  List<MarkdownBlockNode> _buildAllBlocks() {
    final int settledLen = _settledBlocks.length;
    if (settledLen == 0) {
      return _activeBlocks;
    }
    if (_activeBlocks.isEmpty) {
      return _settledBlocksView();
    }
    _settledShared = true;
    return _PrefixedBlockList(_settledBlocks, settledLen, _activeBlocks);
  }

  @pragma('vm:never-inline')
  static Never _throwInputLimit(int nextLen, int maxLen) {
    throw RangeError.value(
      nextLen,
      'buffer.length',
      'Input exceeds maxInputLength ($maxLen).',
    );
  }

  static bool _hasSafeFastBudgets(MarkdownOptions opts, int nextTailLen) {
    final MarkdownBudgets budgets = opts.effectiveBudgets;
    return budgets.maxTokens >= 4096 &&
        budgets.maxOutputBytes >= 16384 &&
        nextTailLen * 4 < budgets.maxTokens &&
        nextTailLen * 16 < budgets.maxOutputBytes;
  }

  static String _extractFastInlineSlice(String nextTail, int rawStart) {
    final int tailLen = nextTail.length;
    if (rawStart >= tailLen) {
      return '';
    }
    final int lastCu = nextTail.codeUnitAt(tailLen - 1);
    final bool cleanEnd = lastCu > 0x20 && lastCu < 0x80;
    if (rawStart == 0 && cleanEnd) {
      return nextTail;
    }
    final String slice = rawStart == 0
        ? nextTail
        : nextTail.substring(rawStart);
    return cleanEnd ? slice : slice.trimRight();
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
      endOffset: _settledOffset + nextLen,
      startLine: prevPara.span.startLine,
      endLine: prevPara.span.endLine,
    );
    _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
      createFrozenParagraphNode(
        blockId: prevPara.blockId,
        children: _blockInlineResolver.parseParagraph(rawText, newSpan),
        span: newSpan,
      ),
    ]);
    return true;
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
    final int endOff = _settledOffset + nextLen;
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
    final ParagraphNode nextPara = createFrozenParagraphNode(
      blockId: prevPara.blockId,
      children: _blockInlineResolver.parseParagraph(rawText, newParaSpan),
      span: newParaSpan,
    );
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
    final int nextLen = _tail.length + chunk.length;
    if (!_hasSafeFastBudgets(opts, nextLen)) {
      return false;
    }
    final String nextTail = '$_tail$chunk';
    _tail = nextTail;
    final String rawText = _extractFastInlineSlice(nextTail, _fastParaRawStart);
    final ListNode prevList = _activeBlocks[0] as ListNode;
    final List<ListItemNode> prevItems = rawListItems(prevList);
    final ListItemNode prevLastItem = prevItems[prevItems.length - 1];
    final List<MarkdownBlockNode> prevItemChildren = rawListItemChildren(
      prevLastItem,
    );
    final ParagraphNode prevLastPara =
        prevItemChildren[prevItemChildren.length - 1] as ParagraphNode;
    final int endOff = _settledOffset + nextLen;
    final SourceSpan newParaSpan = createUncheckedSpan(
      startOffset: prevLastPara.span.startOffset,
      endOffset: endOff,
      startLine: prevLastPara.span.startLine,
      endLine: prevLastPara.span.endLine,
    );
    final ParagraphNode nextPara = createFrozenParagraphNode(
      blockId: prevLastPara.blockId,
      children: _blockInlineResolver.parseParagraph(rawText, newParaSpan),
      span: newParaSpan,
    );
    final List<MarkdownBlockNode> nextItemChildren;
    if (prevItemChildren.length == 1) {
      nextItemChildren = freezeFreshList(<MarkdownBlockNode>[nextPara]);
    } else {
      final List<MarkdownBlockNode> copied = List<MarkdownBlockNode>.of(
        prevItemChildren,
      );
      copied[copied.length - 1] = nextPara;
      nextItemChildren = freezeFreshList(copied);
    }
    final SourceSpan newItemSpan = createUncheckedSpan(
      startOffset: prevLastItem.span.startOffset,
      endOffset: endOff,
      startLine: prevLastItem.span.startLine,
      endLine: prevLastItem.span.endLine,
    );
    final ListItemNode nextLastItem = createFrozenListItemNode(
      blockId: prevLastItem.blockId,
      taskState: prevLastItem.taskState,
      children: nextItemChildren,
      span: newItemSpan,
    );
    final List<ListItemNode> nextItems;
    if (prevItems.length == 1) {
      nextItems = freezeFreshList(<ListItemNode>[nextLastItem]);
    } else {
      final List<ListItemNode> copied = List<ListItemNode>.of(prevItems);
      copied[copied.length - 1] = nextLastItem;
      nextItems = freezeFreshList(copied);
    }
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
        items: nextItems,
        span: newListSpan,
      ),
    ]);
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
    final int chunkLen = chunk.length;
    final int oldTailLen = _tail.length;
    final int nextLen = oldTailLen + chunkLen;
    if (!_hasSafeFastBudgets(opts, nextLen)) {
      return false;
    }
    final TableNode prevTable = _activeBlocks[0] as TableNode;
    final List<TableAlignment> alignments = prevTable.alignments;
    final int colCount = alignments.length;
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
        final List<String> cells = splitTableRowSpan(
          nextTail,
          oldTailLen,
          nextLen,
          maxColumns: colCount,
        );
        final SourceSpan newSpan = createUncheckedSpan(
          startOffset: prevTable.span.startOffset,
          endOffset: _settledOffset + nextLen,
          startLine: prevTable.span.startLine,
          endLine: prevTable.span.endLine + 1,
        );
        final List<TableCellNode> builtRow = _blockInlineResolver
            .resolveTableRow(cells, alignments, newSpan);
        _publishFastTable(
          prevTable,
          alignments,
          freezeFreshList(<List<TableCellNode>>[...prevRows, builtRow]),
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
        final List<String> cells = splitTableRowSpan(
          nextTail,
          oldTailLen,
          oldTailLen + firstNlIdx,
          maxColumns: colCount,
        );
        final SourceSpan newSpan = createUncheckedSpan(
          startOffset: prevTable.span.startOffset,
          endOffset: _settledOffset + nextLen,
          startLine: prevTable.span.startLine,
          endLine: prevTable.span.endLine + 1,
        );
        final List<TableCellNode> builtRow = _blockInlineResolver
            .resolveTableRow(cells, alignments, newSpan);
        _publishFastTable(
          prevTable,
          alignments,
          freezeFreshList(<List<TableCellNode>>[...prevRows, builtRow]),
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
      final List<String> cells = splitTableRowSpan(
        nextTail,
        _fastTableLastLineStart,
        nextLen,
        maxColumns: colCount,
      );
      final SourceSpan newSpan = createUncheckedSpan(
        startOffset: prevTable.span.startOffset,
        endOffset: _settledOffset + nextLen,
        startLine: prevTable.span.startLine,
        endLine: prevTable.span.endLine,
      );
      final List<TableCellNode> builtRow = _blockInlineResolver.resolveTableRow(
        cells,
        alignments,
        newSpan,
      );
      final List<List<TableCellNode>> nextRows = List<List<TableCellNode>>.of(
        prevRows,
      );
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
        endOffset: _settledOffset + nextLen,
        startLine: prevTable.span.startLine,
        endLine: prevTable.span.endLine,
      );
      final List<List<TableCellNode>> nextRows;
      if (firstNlIdx == 0) {
        nextRows = prevRows;
      } else {
        final List<String> cells = splitTableRowSpan(
          nextTail,
          prevRowStart,
          nextLen - 1,
          maxColumns: colCount,
        );
        final List<TableCellNode> builtRow = _blockInlineResolver
            .resolveTableRow(cells, alignments, newSpan);
        final List<List<TableCellNode>> copied = List<List<TableCellNode>>.of(
          prevRows,
        );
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
      endOffset: _settledOffset + nextLen,
      startLine: prevTable.span.startLine,
      endLine: prevTable.span.endLine + 1,
    );
    final List<List<TableCellNode>> nextRows;
    if (firstNlIdx == 0) {
      final List<String> newRowCells = splitTableRowSpan(
        nextTail,
        nlPos + 1,
        nextLen,
        maxColumns: colCount,
      );
      final List<TableCellNode> newBuiltRow = _blockInlineResolver
          .resolveTableRow(newRowCells, alignments, newSpan);
      nextRows = freezeFreshList(<List<TableCellNode>>[
        ...prevRows,
        newBuiltRow,
      ]);
    } else {
      final List<String> updatedLastCells = splitTableRowSpan(
        nextTail,
        prevRowStart,
        nlPos,
        maxColumns: colCount,
      );
      final List<String> newRowCells = splitTableRowSpan(
        nextTail,
        nlPos + 1,
        nextLen,
        maxColumns: colCount,
      );
      final List<TableCellNode> updatedLastRow = _blockInlineResolver
          .resolveTableRow(updatedLastCells, alignments, newSpan);
      final List<TableCellNode> newBuiltRow = _blockInlineResolver
          .resolveTableRow(newRowCells, alignments, newSpan, reset: false);
      nextRows = freezeFreshList(<List<TableCellNode>>[
        for (int i = 0; i < prevRows.length - 1; i++) prevRows[i],
        updatedLastRow,
        newBuiltRow,
      ]);
    }
    _publishFastTable(prevTable, alignments, nextRows, newSpan);
    return true;
  }

  void _publishFastTable(
    TableNode prevTable,
    List<TableAlignment> alignments,
    List<List<TableCellNode>> nextRows,
    SourceSpan newSpan,
  ) {
    _activeBlocks = freezeFreshList(<MarkdownBlockNode>[
      createFrozenTableNode(
        blockId: prevTable.blockId,
        alignments: alignments,
        headers: rawTableHeaders(prevTable),
        rows: nextRows,
        span: newSpan,
      ),
    ]);
  }

  @pragma('vm:never-inline')
  void _advanceSettledTailState(
    String nextTail,
    int nextSettledOffset,
    int nextSettledLine,
  ) {
    _settledSnapshotDirty = true;
    _tail = nextTail;
    _settledOffset = nextSettledOffset;
    _settledLine = nextSettledLine;
    _safeSettledCount = _settledBlocks.length;
    final int nextGroup = ++_tailGroupId;
    _tailIdPrefix = nextGroup < _settledIdPrefixes.length
        ? _settledIdPrefixes[nextGroup]
        : 's$nextGroup-';
  }

  /// Appends [chunk] to the stream buffer and incrementally updates only the
  /// unsettled trailing blocks.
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

    final int chunkLen = chunk.length;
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
    if (!wasFinished && !needsNorm && _fastTailKind != _fastNone) {
      switch (_fastTailKind) {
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
    }
    if (!handled) {
      if (_hasDefinitions) {
        _tail = '';
        _reparseTailColdFallback(opts);
        publish = false;
      } else {
        if (!needsNorm) {
          _tail = _tail.isEmpty ? chunk : '$_tail$chunk';
        } else {
          _appendNormalizedChunk(chunk, afterCr: afterCr);
        }
        if (scanFrom >= 0 && _scanForFrontmatterCloser(scanFrom)) {
          _restartAtDocumentStart(_normalizedBuffer());
        }
        publish = _reparseTail(opts);
      }
    } else if (scanFrom >= 0 && _scanForFrontmatterCloser(scanFrom)) {
      // A fast path appended a closer line without parsing it.
      _restartAtDocumentStart(_normalizedBuffer());
      publish = _reparseTail(opts);
    }
    if (publish) {
      _publishTailDocument(opts);
    }
    if (_listeners.isNotEmpty || _discardPending) {
      _notifyListeners();
    } else {
      // The prefix _notifyListeners would record: after an append the
      // published document holds every settled block, and on the
      // definitions route the settled list is empty.
      _publishedSettledCount = _settledBlocks.length;
    }
    return _currentDocument;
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
    final String literal = body.isEmpty ? '' : (prevNl ? body : '$body\n');
    final CodeBlockNode prevCode = _activeBlocks[0] as CodeBlockNode;
    final SourceSpan newSpan = createUncheckedSpan(
      startOffset: prevCode.span.startOffset,
      endOffset: _settledOffset + nextTail.length,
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
        codeUnitOffset: prevCode.codeUnitOffset,
        span: newSpan,
      ),
    ]);
    return true;
  }

  void _publishTailDocument(MarkdownOptions opts) {
    _currentDocument = createStreamingDocument(
      sourceChunks: _rawChunks,
      sourceChunkCount: _rawChunks.length,
      sourceLength: _rawLength,
      options: opts,
      blocks: _buildAllBlocks(),
      frontmatter: _frontmatter,
      hasBlocks: _settledBlocks.isNotEmpty || _activeBlocks.isNotEmpty,
    );
  }

  /// Replaces the entire stream text with [fullText], preserving already
  /// settled prefix blocks when [fullText] retains the exact settled prefix.
  MarkdownDocument replaceText(String fullText) {
    final MarkdownOptions opts = effectiveOptions;
    if (fullText.length > opts.maxInputLength) {
      throw RangeError.value(
        fullText.length,
        'buffer.length',
        'Input exceeds maxInputLength (${opts.maxInputLength}).',
      );
    }
    final String settledPrefix = _settledOffset > 0
        ? (_sawNormalization
              ? normalizeMarkdownSource(buffer).substring(0, _settledOffset)
              : buffer.substring(0, _settledOffset))
        : '';
    _isFinished = false;
    final String newNorm = normalizeMarkdownSource(fullText);
    _rawChunks = fullText.isEmpty ? <String>[] : <String>[fullText];
    _rawLength = fullText.length;
    _sawNormalization = !identical(newNorm, fullText);

    if (_settledOffset > 0 &&
        newNorm.length >= _settledOffset &&
        newNorm.startsWith(settledPrefix)) {
      if (_settledBlocks.length > _safeSettledCount) {
        _truncateSettledBlocks(_safeSettledCount);
        _settledSnapshotDirty = true;
      }
      _unsettleTrailingList();
      _tail = newNorm.substring(_settledOffset);
      if (_fmCheckFrom >= 0) {
        if (_settledOffset == 0) {
          // The only settled block was a trailing list: the parse from the
          // document start decides the opener itself.
          _clearParsingState();
          _tail = newNorm;
        } else {
          // Everything after the settled prefix is new text, so every line
          // of it is checked for a closer.
          _fmCheckFrom = _settledOffset;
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
        _hasDefinitions ||
        (_tail.isEmpty && _settledBlocks.isEmpty)) {
      _reparseTailColdFallback(
        opts,
        fullSourceOverride: fullText,
        fullNormOverride: newNorm,
      );
    } else if (_reparseTail(opts)) {
      _currentDocument = createStreamingDocument(
        source: fullText,
        options: opts,
        blocks: _buildAllBlocks(),
        frontmatter: _frontmatter,
        hasBlocks: _settledBlocks.isNotEmpty || _activeBlocks.isNotEmpty,
        normalizedSource: newNorm,
      );
    }
    _notifyListeners();
    return _currentDocument;
  }

  /// Moves a list that is the last settled block back into the tail.
  ///
  /// A list settles because the block after it cannot join it, and
  /// [replaceText] can replace that block with one that does: an item of
  /// the same kind, or a line indented into the list's last item. The list
  /// is parsed again with the replaced text after it.
  void _unsettleTrailingList() {
    final int n = _settledBlocks.length;
    if (n == 0 ||
        _lastListIndex != n - 1 ||
        _settledBlocks[n - 1] is! ListNode) {
      return;
    }
    _truncateSettledBlocks(n - 1);
    _settledSnapshotDirty = true;
    if (_safeSettledCount > n - 1) {
      _safeSettledCount = n - 1;
    }
    _settledOffset = _lastListOffset;
    _settledLine = _lastListLine;
    if (_settledHeadingTexts.length > _lastListHeadingCount) {
      _settledHeadingTexts = _newSettledHeadingTexts()
        ..addAll(_settledHeadingTexts.take(_lastListHeadingCount));
    }
    _lastListIndex = -1;
  }

  /// Finalizes the stream, producing the exact same semantic AST and HTML as
  /// `MarkdownEngine.parse(buffer)` while preserving settled block IDs when
  /// possible.
  ///
  /// The finished document carries the resumable boundary table and budget
  /// totals a full parse records, so the first
  /// `IncrementalMarkdownParser.parseIncremental` edit of it resumes at a
  /// boundary instead of reparsing the whole document. When the stream holds
  /// link reference, footnote or abbreviation definitions, or no block ever
  /// settled, the finished document is a full parse and carries that parse's
  /// table. Otherwise each tail parse records boundaries with the block
  /// parser's own rule, and the controller assembles the table from them.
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
  /// * [replaceText] ran since the parsing state was last cleared, by
  ///   [reset] or by [finish] on an empty buffer.
  MarkdownDocument finish() {
    _isFinished = true;
    _fastTailKind = _fastNone;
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
      );
      _notifyListeners();
      return _currentDocument;
    }

    if (_fmCheckFrom >= 0 &&
        !_hasDefinitions &&
        isFrontmatterCloserLine(
          _tail,
          _fmCheckFrom - _settledOffset,
          _tail.length,
          _fmOpenerChar,
        )) {
      // A full parse reads the unterminated last line as the closer. With
      // nothing settled after the restart, the full-parse route below runs.
      _restartAtDocumentStart(_normalizedBuffer());
    }

    if (_hasDefinitions || _settledBlocks.isEmpty) {
      assert(() {
        debugStreamingFullParses++;
        return true;
      }());
      final MarkdownDocument finalDoc = engine.parse(fullSource, options: opts);
      _resetSettledBlocks();
      _settledBlocks.addAll(finalDoc.blocks);
      _settledSnapshotDirty = true;
      _activeBlocks = emptyFrozenBlockList;
      _safeSettledCount = 0;
      _settledOffset = 0;
      _settledLine = 1;
      _frontmatter = finalDoc.frontmatter;
      _currentDocument = finalDoc;
      _notifyListeners();
      return finalDoc;
    }

    if (_settledBlocks.length > _safeSettledCount) {
      _truncateSettledBlocks(_safeSettledCount);
    }

    final String tailSlice = _tail;
    assert(() {
      debugStreamingTailParses++;
      return true;
    }());
    final Phase1Result phase1 = _blockParser.parse(
      tailSlice,
      baseOffset: _settledOffset,
      baseLine: _settledLine,
      idPrefix: _tailIdPrefix,
      recordAfter: _tbHorizon,
    );

    if (phase1.linkDefinitions.isNotEmpty ||
        phase1.footnoteDefinitions.isNotEmpty ||
        phase1.abbreviations.isNotEmpty) {
      _hasDefinitions = true;
      _fmCheckFrom = -1;
      assert(() {
        debugStreamingFullParses++;
        return true;
      }());
      final MarkdownDocument finalDoc = engine.parse(fullSource, options: opts);
      _resetSettledBlocks();
      _settledBlocks.addAll(finalDoc.blocks);
      _settledSnapshotDirty = true;
      _activeBlocks = emptyFrozenBlockList;
      _safeSettledCount = 0;
      _settledOffset = 0;
      _settledLine = 1;
      _frontmatter = finalDoc.frontmatter;
      _currentDocument = finalDoc;
      _notifyListeners();
      return finalDoc;
    }

    final (Phase2Result phase2, Int32List after) = _blockInlineResolver
        .parseStreaming(
          phase1,
          _tbAfter,
          seedHeadingTexts: phase1.hasHeading && _settledHeadingTexts.isNotEmpty
              ? _settledHeadingTexts
              : null,
          seedHeadingCount: _settledHeadingTexts.length,
        );
    _tbAfter = after;
    final int settledBase = _settledBlocks.length;
    _settledBlocks.addAll(phase2.blocks);
    _settledSnapshotDirty = true;
    _activeBlocks = emptyFrozenBlockList;

    // The final tail decides every remaining record. finish() may be
    // followed by append(), so the settled table state is left as it was.
    ResumableBoundaryTable? table;
    int totBlocks = 0;
    int totTokens = 0;
    int totBytes = 0;
    final int fm =
        _settledOffset == 0 &&
            phase2.blocks.isNotEmpty &&
            phase2.blocks[0] is FrontmatterNode
        ? 1
        : 0;
    final bool validBefore = _tbValid;
    if (_tbValid && _tbCheck(phase1, phase2, phase2.blocks.length, fm)) {
      final int savedN = _tbN;
      _tbTake(phase1, -1, settledBase, phase2.blocks, _settledOffset);
      totBlocks = _tbBlocks + phase1.totalBlockCount;
      totTokens = _tbTokens + phase2.totalTokens;
      totBytes = _tbBytes + phase2.expandedOutputBytes;
      final MarkdownBudgets budgets = opts.effectiveBudgets;
      if (totBlocks < budgets.maxBlocks &&
          totTokens < budgets.maxTokens &&
          totBytes <= budgets.maxOutputBytes) {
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

    _currentDocument = createFrozenDocument(
      source: fullSource,
      options: opts,
      blocks: _settledBlocksView(),
      frontmatter: _frontmatter,
      footnotes: phase2.footnotes,
      linkDefinitions: phase1.linkDefinitions,
      abbreviations: phase1.abbreviations,
      normalizedSource: _sawNormalization ? null : fullSource,
      idGeneration: table == null ? null : 0,
      resumableBoundaries: table,
      totalBlockCount: table == null ? 0 : totBlocks,
      inlineTokenCount: table == null ? 0 : totTokens,
      expandedOutputBytes: table == null ? 0 : totBytes,
    );
    _notifyListeners();
    return _currentDocument;
  }

  /// Clears all buffered text and settled blocks back to an empty state.
  void reset() {
    _rawChunks = <String>[];
    _rawLength = 0;
    _sawNormalization = false;
    _tbReplaced = false;
    _clearParsingState();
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
    );
    _notifyListeners();
  }

  void _clearParsingState() {
    _tail = '';
    _resetSettledBlocks();
    _settledSnapshot = emptyFrozenBlockList;
    _settledSnapshotDirty = false;
    _activeBlocks = emptyFrozenBlockList;
    _safeSettledCount = 0;
    _settledOffset = 0;
    _settledLine = 1;
    _tailGroupId = 0;
    _tailIdPrefix = '';
    _frontmatter = null;
    _fmCheckFrom = -1;
    _hasDefinitions = false;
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
    final int chunkStart = afterCr && chunk.codeUnitAt(0) == 0x0A ? 1 : 0;
    if (chunkStart < chunk.length) {
      bool needsNorm = false;
      for (int i = chunkStart; i < chunk.length; i++) {
        final int cu = chunk.codeUnitAt(i);
        if (cu == 0x0D || cu == 0x00) {
          needsNorm = true;
          break;
        }
      }
      if (!needsNorm) {
        final String clean = chunkStart == 0
            ? chunk
            : chunk.substring(chunkStart);
        _tail = _tail.isEmpty ? clean : '$_tail$clean';
      } else {
        _sawNormalization = true;
        final StringBuffer buf = StringBuffer(_tail);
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
        _tail = buf.toString();
      }
    }
  }

  /// The normalized text of the raw buffer.
  String _normalizedBuffer() {
    final String raw = buffer;
    return _sawNormalization ? normalizeMarkdownSource(raw) : raw;
  }

  /// Checks each line that the tail text from [addedFrom] (a tail offset)
  /// terminates, from the line at [_fmCheckFrom] on, with
  /// [isFrontmatterCloserLine]. Returns whether one of them closes the
  /// watched opener; otherwise moves [_fmCheckFrom] to the start of the
  /// tail's last, unterminated line.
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
      return false;
    }
    final int base = _settledOffset;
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
    return false;
  }

  /// Discards the whole parsing state, settled blocks included, and makes
  /// [normalized], the normalized text of the whole buffer, the tail, so
  /// the next tail parse starts at the document start and decides the
  /// frontmatter there. The raw buffer and its facts are kept.
  void _restartAtDocumentStart(String normalized) {
    assert(() {
      debugStreamingRestarts++;
      return true;
    }());
    _clearParsingState();
    _tail = normalized;
  }

  bool _reparseTail(MarkdownOptions opts) {
    final String tailSlice = _tail;
    if (tailSlice.isEmpty && _settledBlocks.isEmpty) {
      _reparseTailColdFallback(opts);
      return false;
    }

    assert(() {
      debugStreamingTailParses++;
      return true;
    }());
    final Phase1Result phase1 = _blockParser.parse(
      tailSlice,
      baseOffset: _settledOffset,
      baseLine: _settledLine,
      idPrefix: _tailIdPrefix,
      recordAfter: _tbHorizon,
    );

    if (phase1.linkDefinitions.isNotEmpty ||
        phase1.footnoteDefinitions.isNotEmpty ||
        phase1.abbreviations.isNotEmpty) {
      _hasDefinitions = true;
      _reparseTailColdFallback(opts);
      return false;
    }

    if (_settledOffset == 0) {
      // A closer on the unterminated last line stops being one when the
      // line grows, so each parse from the document start decides it. Such
      // a parse also decides afresh whether a closer is watched for.
      _frontmatter = phase1.frontmatter?.frontmatter;
      _fmCheckFrom = -1;
    }

    final bool trackHeadings = opts.headingSlugs && phase1.hasHeading;
    final (Phase2Result phase2, Int32List after) = _blockInlineResolver
        .parseStreaming(
          phase1,
          _tbAfter,
          seedHeadingTexts: trackHeadings && _settledHeadingTexts.isNotEmpty
              ? _settledHeadingTexts
              : null,
          seedHeadingCount: _settledHeadingTexts.length,
        );
    _tbAfter = after;
    final List<MarkdownBlockNode> tailBlocks = phase2.blocks;

    if (tailBlocks.length > 1) {
      _settleLeadingTailBlocks(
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

    assert(
      _fmCheckFrom < 0 || _settledOffset <= _fmCheckFrom,
      'a settled block passed a line not yet checked for a closer',
    );

    _fastTailKind = _fastNone;
    if (!_rawEndsWithCr && _activeBlocks.length == 1) {
      _updateFastTailEligibility(phase1, opts);
    }
    return true;
  }

  @pragma('vm:never-inline')
  void _updateFastTailEligibility(Phase1Result phase1, MarkdownOptions opts) {
    final String tail = _tail;
    final int tailLen = tail.length;
    if (tailLen == 0 || !_hasSafeFastBudgets(opts, tailLen)) {
      return;
    }
    final MarkdownBlockNode onlyBlock = _activeBlocks[0];
    if (onlyBlock.span.endOffset != _settledOffset + tailLen) {
      return;
    }

    if (onlyBlock is ParagraphNode) {
      if (tail.codeUnitAt(tailLen - 1) != 0x0A) {
        final int localStart = onlyBlock.span.startOffset - _settledOffset;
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
          final int localBodyStart = onlyBlock.codeUnitOffset - _settledOffset;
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
            children[0].span.endOffset == _settledOffset + tailLen &&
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

    if (onlyBlock is ListNode) {
      if (tail.codeUnitAt(tailLen - 1) != 0x0A && phase1.blocks.isNotEmpty) {
        final List<ListItemNode> items = rawListItems(onlyBlock);
        if (items.isEmpty) {
          return;
        }
        final ListItemNode lastItem = items[items.length - 1];
        if (lastItem.span.endOffset != _settledOffset + tailLen) {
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
        if (lastPara.span.endOffset != _settledOffset + tailLen ||
            lastPara.span.startLine != lastPara.span.endLine) {
          return;
        }
        final int localParaStart = lastPara.span.startOffset - _settledOffset;
        if (localParaStart < 0 ||
            localParaStart >= tailLen ||
            tail.lastIndexOf('\n') >= localParaStart) {
          return;
        }
        final RawBlock lastRaw = phase1.blocks.last;
        if (lastRaw is! RawList || lastRaw.blockId != onlyBlock.blockId) {
          return;
        }
        if (lastRaw.items.length != items.length) {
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

    if (onlyBlock is TableNode) {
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

  static int _trimRightEnd(String tail, int minIndex, int tailLen) {
    int end = tailLen;
    while (end > minIndex) {
      final int cu = tail.codeUnitAt(end - 1);
      if (cu == 0x20 || cu == 0x09) {
        end--;
      } else if (cu <= 0x20 || cu >= 0x80) {
        return minIndex + tail.substring(minIndex, end).trimRight().length;
      } else {
        break;
      }
    }
    return end;
  }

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

  void _settleLeadingTailBlocks(
    List<MarkdownBlockNode> tailBlocks,
    String tailSlice,
    MarkdownOptions opts, {
    required bool tailHadHeading,
    required Phase1Result phase1,
    required Phase2Result phase2,
  }) {
    int newlySettled = 0;
    final int baseOff = _settledOffset;
    final int tailLen = tailSlice.length;
    int nextSettledOffset = baseOff;
    int nextSettledLine = _settledLine;
    while (newlySettled + 1 < tailBlocks.length) {
      final MarkdownBlockNode candidate = tailBlocks[newlySettled];
      final MarkdownBlockNode nextBlock = tailBlocks[newlySettled + 1];
      int localEnd = candidate.span.endOffset - baseOff;
      final int localNextStart = nextBlock.span.startOffset - baseOff;
      if (candidate is! FrontmatterNode) {
        if (localEnd <= 0 ||
            localEnd >= localNextStart ||
            localEnd >= tailLen ||
            tailSlice.codeUnitAt(localEnd - 1) != 0x0A ||
            tailSlice.codeUnitAt(localEnd) != 0x0A) {
          break;
        }
        if ((candidate is ListNode &&
                (nextBlock is ListNode ||
                    _lineCanStillBecomeListItem(tailSlice, localNextStart))) ||
            ((candidate is HtmlBlockNode || candidate is DefinitionListNode) &&
                !debugDisableStreamSettleDeferral &&
                _mustDeferBoundary(candidate, opts))) {
          break;
        }
      }
      if (candidate is ListNode) {
        _lastListIndex = _settledBlocks.length;
        _lastListOffset = nextSettledOffset;
        _lastListLine = nextSettledLine;
        _lastListHeadingCount = _settledHeadingTexts.length;
      }
      _settledBlocks.add(candidate);
      if (tailHadHeading) {
        _recordSettledBlockHeadings(candidate, opts);
      }
      newlySettled++;
      int newLine = candidate.span.endLine + 1;
      final int nlLimit = localNextStart < tailLen ? localNextStart : tailLen;
      while (localEnd < nlLimit && tailSlice.codeUnitAt(localEnd) == 0x0A) {
        localEnd++;
        newLine++;
      }
      nextSettledOffset = baseOff + localEnd;
      nextSettledLine = newLine;
    }

    if (newlySettled > 0) {
      final int openerChar = _blockParser.lastUnclosedFrontmatterChar;
      if (baseOff == 0 && openerChar != 0) {
        // The parse from the document start found no closer on any line,
        // its last line included, and blocks settled while the opener is
        // open: a closer arriving later must discard them.
        _fmOpenerChar = openerChar;
        _fmCheckFrom = tailSlice.lastIndexOf('\n') + 1;
        assert(
          tailSlice.indexOf('\n', tailSlice.indexOf('\n') + 1) != -1,
          'the watch armed while the second line was unterminated',
        );
      }
      if (_tbValid) {
        _tbSettle(
          tailSlice,
          baseOff,
          tailBlocks,
          newlySettled,
          _settledBlocks.length - newlySettled,
          phase1,
          phase2,
        );
      }
      final int consumed = nextSettledOffset - baseOff;
      _advanceSettledTailState(
        consumed > 0 && consumed <= tailLen
            ? tailSlice.substring(consumed)
            : _tail,
        nextSettledOffset,
        nextSettledLine,
      );
      _activeBlocks = tailBlocks.length - newlySettled == 1
          ? freezeFreshList(<MarkdownBlockNode>[tailBlocks[newlySettled]])
          : freezeFreshList(tailBlocks.sublist(newlySettled));
    } else {
      _activeBlocks = tailBlocks;
    }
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

  @pragma('vm:never-inline')
  static bool _mustDeferBoundary(
    MarkdownBlockNode candidate,
    MarkdownOptions opts,
  ) {
    if (candidate is HtmlBlockNode) {
      return opts.detailsBlocks || opts.figureBlocks || opts.alignedBlocks;
    }
    return opts.definitionLists && candidate is DefinitionListNode;
  }

  @pragma('vm:never-inline')
  void _recordSettledBlockHeadings(
    MarkdownBlockNode candidate,
    MarkdownOptions opts,
  ) {
    if (candidate is HeadingNode) {
      if (opts.headingSlugs &&
          !(opts.explicitHeadingIds && candidate.explicitId != null)) {
        _settledHeadingTexts.add(candidate.text);
      }
    } else if (candidate is! ParagraphNode &&
        candidate is! CodeBlockNode &&
        candidate is! TableNode &&
        candidate is! ThematicBreakNode &&
        candidate is! FrontmatterNode &&
        blockContainsHeading(candidate)) {
      collectSettledHeadingTexts(candidate, opts, _settledHeadingTexts);
    }
  }

  @pragma('vm:never-inline')
  void _reparseTailColdFallback(
    MarkdownOptions opts, {
    String? fullSourceOverride,
    String? fullNormOverride,
  }) {
    if (_rawLength == 0) {
      _activeBlocks = emptyFrozenBlockList;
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
      );
      return;
    }
    if (_hasDefinitions) {
      // The definitions route parses the whole buffer on every call, so no
      // closer needs watching.
      _fmCheckFrom = -1;
      assert(() {
        debugStreamingFullParses++;
        return true;
      }());
      final String fullSource = fullSourceOverride ?? buffer;
      final MarkdownDocument doc = engine.parse(fullSource, options: opts);
      _resetSettledBlocks();
      _settledSnapshot = emptyFrozenBlockList;
      _settledSnapshotDirty = false;
      _safeSettledCount = 0;
      _activeBlocks = doc.blocks;
      _settledOffset = 0;
      _settledLine = 1;
      _frontmatter = doc.frontmatter;
      _settledHeadingTexts = _newSettledHeadingTexts();
      _fastTailKind = _fastNone;
      _currentDocument = doc;
      return;
    }
    _activeBlocks = emptyFrozenBlockList;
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
    );
  }
}
