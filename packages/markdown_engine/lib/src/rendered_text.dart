import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'debug_counters.dart';
import 'drawn_inline.dart';
import 'html_block_parser.dart';
import 'options.dart';
import 'raw_inline_directive.dart';

/// Descendant block node and its non-empty rendered UTF-16 range (`start < end`)
/// within a [MarkdownRenderedText].
@immutable
final class RenderedBlockRange {
  /// Creates a [RenderedBlockRange].
  const RenderedBlockRange({
    required this.node,
    required this.start,
    required this.end,
  }) : assert(start >= 0, 'start must be non-negative'),
       assert(end > start, 'end must be > start');

  /// The descendant [MarkdownBlockNode].
  final MarkdownBlockNode node;

  /// Inclusive UTF-16 start offset within [MarkdownRenderedText.text].
  final int start;

  /// Exclusive UTF-16 end offset within [MarkdownRenderedText.text].
  final int end;
}

/// Returns the packed `(start, end, kind.index)` atom triples recorded for [r]
/// in rendered UTF-16 offsets, pre-order sorted by `(start, -end)`.
Int32List renderedAtomsOf(MarkdownRenderedText r) => r._atoms;

/// Package-internal: `text[start, end)` with every [AtomKind.quoteMark] range
/// of [atoms] left out, the text a copy under [MarkdownTextStyle.rendered]
/// holds for that range of a block's rendered text.
///
/// [atoms] holds packed `(start, end, kind.index)` triples in rendered
/// offsets of [text], sorted by start ([renderedAtomsOf] gives them). The
/// quotation marks a `<q>` draws are drawn text that a copy leaves out, as a
/// browser's copy does; every other range is kept.
String renderedCopyText(
  String text,
  List<int> atoms, {
  int start = 0,
  int? end,
}) {
  final int to = end ?? text.length;
  final int quoteMark = AtomKind.quoteMark.index;
  StringBuffer? out;
  int at = start;
  for (int i = 0; i + 2 < atoms.length; i += 3) {
    final int atomStart = atoms[i];
    if (atomStart >= to) {
      break;
    }
    if (atoms[i + 2] != quoteMark) {
      continue;
    }
    final int lo = atomStart < at ? at : atomStart;
    final int hi = atoms[i + 1] < to ? atoms[i + 1] : to;
    if (lo >= hi) {
      continue;
    }
    out ??= StringBuffer();
    out.write(text.substring(at, lo));
    at = hi;
  }
  if (out == null) {
    return start == 0 && to == text.length ? text : text.substring(start, to);
  }
  out.write(text.substring(at, to));
  return out.toString();
}

/// Returns the non-empty descendant block ranges (`start < end`) recorded for
/// [r] in pre-order.
List<RenderedBlockRange> renderedBlockRangesOf(MarkdownRenderedText r) =>
    r._blockRanges;

/// Contiguous slice of [MarkdownRenderedText.text] mapped to the
/// [MarkdownInlineNode] that produced it.
@immutable
final class MarkdownRenderedSpan {
  /// Creates a [MarkdownRenderedSpan].
  const MarkdownRenderedSpan({
    required this.renderedStart,
    required this.renderedEnd,
    this.inline,
  }) : assert(renderedStart >= 0, 'renderedStart must be non-negative'),
       assert(
         renderedEnd >= renderedStart,
         'renderedEnd must be >= renderedStart',
       );

  /// Inclusive UTF-16 start offset within [MarkdownRenderedText.text].
  final int renderedStart;

  /// Exclusive UTF-16 end offset within [MarkdownRenderedText.text].
  final int renderedEnd;

  /// Leaf [MarkdownInlineNode] that produced this slice, or `null` for block
  /// literals, synthesized alert titles, back-link arrows, `<q>` marks, the
  /// fallback `<details>` summary label, and structural separators.
  ///
  /// For a node the parser produced from source, `inline.span` is its
  /// parse-time span in document coordinates. A node built through a public
  /// constructor keeps the span it was given, [SourceSpan.zero] by default,
  /// which maps to no source position.
  final MarkdownInlineNode? inline;

  /// Length of this rendered slice in UTF-16 code units.
  int get renderedLength => renderedEnd - renderedStart;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownRenderedSpan &&
          renderedStart == other.renderedStart &&
          renderedEnd == other.renderedEnd &&
          inline == other.inline;

  @override
  int get hashCode => Object.hash(renderedStart, renderedEnd, inline);

  @override
  String toString() =>
      'MarkdownRenderedSpan(rendered: $renderedStart..$renderedEnd, '
      'inline: ${inline?.runtimeType})';
}

/// Rendered plain text of a [MarkdownBlockNode] paired with a map from
/// rendered offsets to the [MarkdownInlineNode]s that produced them.
///
/// Built from the parsed AST alone, following [MarkdownTextStyle.rendered]
/// semantics: soft breaks become spaces (or `\n` when
/// `MarkdownOptions.softBreakAsHardBreak` is `true`), alert titles are
/// included, list markers and task checkboxes are omitted, and footnote
/// back-link arrows are retained. [text] equals the block's rendered
/// `toPlainText` text.
///
/// Each call to `MarkdownDocument.renderedTextOf` builds a new instance in
/// `O(nodes and text of the block's subtree)` with no read of source,
/// resolving any unresolved [HtmlBlockNode] for the call, and keeps nothing;
/// the caller owns its lifetime.
@immutable
final class MarkdownRenderedText {
  /// Creates a [MarkdownRenderedText].
  MarkdownRenderedText({
    required this.text,
    List<MarkdownRenderedSpan> spans = const <MarkdownRenderedSpan>[],
    this.blockSpan = SourceSpan.zero,
  }) : _spans = freezeList(spans),
       _block = null,
       _atoms = _emptyInt32,
       _blockRanges = const <RenderedBlockRange>[],
       _packedBlockRanges = _emptyInt32;

  const MarkdownRenderedText._frozen({
    required this.text,
    required List<MarkdownRenderedSpan> spans,
    required this.blockSpan,
    required Int32List atoms,
    required List<RenderedBlockRange> blockRanges,
    required Int32List packedBlockRanges,
    MarkdownBlockNode? block,
  }) : _spans = spans,
       _block = block,
       _atoms = atoms,
       _blockRanges = blockRanges,
       _packedBlockRanges = packedBlockRanges;

  static final Int32List _emptyInt32 = Int32List(0);

  /// Rendered plain text of this block following [MarkdownTextStyle.rendered]
  /// semantics.
  final String text;

  /// Normalized [SourceSpan] of the block this rendered text was built for.
  final SourceSpan blockSpan;

  final List<MarkdownRenderedSpan> _spans;
  final MarkdownBlockNode? _block;
  final Int32List _atoms;
  final List<RenderedBlockRange> _blockRanges;
  final Int32List _packedBlockRanges;

  /// Returns the block nodes whose rendered range contains [renderedOffset],
  /// outermost first, or an empty list when [renderedOffset] is outside
  /// `[0, text.length)` or this instance was not built by
  /// `MarkdownDocument.renderedTextOf`. On a separator between two child
  /// blocks the path ends at their container.
  ///
  /// A match in a `<details>` summary yields a path ending at the details
  /// node; a match in its body yields a path that continues into the child
  /// block. The ranges are recorded during `MarkdownDocument.renderedTextOf`'s
  /// single subtree walk, and this call filters them without re-walking.
  List<MarkdownBlockNode> blockPathAt(int renderedOffset) {
    final MarkdownBlockNode? block = _block;
    if (block == null || renderedOffset < 0 || renderedOffset >= text.length) {
      return const <MarkdownBlockNode>[];
    }
    if (_blockRanges.isEmpty) {
      return freezeSingleton(block);
    }
    final List<MarkdownBlockNode> path = <MarkdownBlockNode>[block];
    for (final RenderedBlockRange range in _blockRanges) {
      if (range.start <= renderedOffset && renderedOffset < range.end) {
        path.add(range.node);
      }
    }
    return freezeFreshList(path);
  }

  /// Non-overlapping [MarkdownRenderedSpan]s ordered by
  /// [MarkdownRenderedSpan.renderedStart] partitioning `[0, text.length)`.
  List<MarkdownRenderedSpan> get spans => _spans;

  /// Whether [text] contains zero code units.
  bool get isEmpty => text.isEmpty;

  /// Length of [text] in UTF-16 code units.
  int get length => text.length;

  int _spanIndexAt(int renderedOffset) {
    if (renderedOffset < 0 || renderedOffset >= text.length || _spans.isEmpty) {
      return -1;
    }
    int low = 0;
    int high = _spans.length - 1;
    while (low <= high) {
      final int mid = (low + high) >>> 1;
      final MarkdownRenderedSpan span = _spans[mid];
      if (renderedOffset < span.renderedStart) {
        high = mid - 1;
      } else if (renderedOffset >= span.renderedEnd) {
        low = mid + 1;
      } else {
        return mid;
      }
    }
    return -1;
  }

  /// Binary-searches [spans] in `O(log N)` for the span covering
  /// [renderedOffset] (`0 <= renderedOffset < text.length`), returning `null`
  /// when [renderedOffset] is outside `[0, text.length)`.
  MarkdownRenderedSpan? spanAt(int renderedOffset) {
    final int idx = _spanIndexAt(renderedOffset);
    return idx < 0 ? null : _spans[idx];
  }

  /// Returns the leaf [MarkdownInlineNode] at [renderedOffset], or `null` when
  /// [renderedOffset] is out of bounds or falls on non-inline text.
  MarkdownInlineNode? inlineAt(int renderedOffset) =>
      spanAt(renderedOffset)?.inline;

  /// Returns the ordered distinct non-null [MarkdownInlineNode]s overlapping
  /// `[start, end)` in [text].
  List<MarkdownInlineNode> inlinesInRange(int start, int end) {
    final int clampedStart = start.clamp(0, text.length);
    final int clampedEnd = end.clamp(clampedStart, text.length);
    if (clampedStart >= clampedEnd || _spans.isEmpty) {
      return const <MarkdownInlineNode>[];
    }
    int low = 0;
    int high = _spans.length - 1;
    int firstIdx = _spans.length;
    while (low <= high) {
      final int mid = (low + high) >>> 1;
      if (_spans[mid].renderedEnd > clampedStart) {
        firstIdx = mid;
        high = mid - 1;
      } else {
        low = mid + 1;
      }
    }
    if (firstIdx >= _spans.length) {
      return const <MarkdownInlineNode>[];
    }
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
    MarkdownInlineNode? lastNode;
    for (int i = firstIdx; i < _spans.length; i++) {
      final MarkdownRenderedSpan s = _spans[i];
      if (s.renderedStart >= clampedEnd) {
        break;
      }
      final MarkdownInlineNode? node = s.inline;
      if (node != null && !identical(node, lastNode)) {
        out.add(node);
        lastNode = node;
      }
    }
    return freezeFreshList(out);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! MarkdownRenderedText ||
        text != other.text ||
        blockSpan != other.blockSpan ||
        _spans.length != other._spans.length ||
        _atoms.length != other._atoms.length ||
        _packedBlockRanges.length != other._packedBlockRanges.length) {
      return false;
    }
    for (int i = 0; i < _spans.length; i++) {
      if (_spans[i] != other._spans[i]) {
        return false;
      }
    }
    for (int i = 0; i < _atoms.length; i++) {
      if (_atoms[i] != other._atoms[i]) {
        return false;
      }
    }
    for (int i = 0; i < _packedBlockRanges.length; i++) {
      if (_packedBlockRanges[i] != other._packedBlockRanges[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    text,
    blockSpan,
    Object.hashAll(_spans),
    Object.hashAll(_atoms),
    Object.hashAll(_packedBlockRanges),
  );

  @override
  String toString() =>
      'MarkdownRenderedText(length: ${text.length}, spans: ${_spans.length}, '
      'blockSpan: $blockSpan)';
}

/// Package-internal carrier for the document options the rendered-text walk
/// reads; every internal function that builds rendered text takes one, and
/// [renderedTextRulesOf] is the one way to build it.
@immutable
final class RenderedTextRules {
  const RenderedTextRules._(this.options);

  /// The document's [MarkdownOptions], held by reference.
  final MarkdownOptions options;

  /// Whether [SoftBreakNode] renders as `\n` instead of a space.
  @pragma('vm:prefer-inline')
  bool get softBreakAsHardBreak => options.softBreakAsHardBreak;

  /// The document's [MarkdownOptions.resolveHtml].
  @pragma('vm:prefer-inline')
  bool get resolveHtml => options.resolveHtml;
}

/// Builds the [RenderedTextRules] for a document parsed with [options].
@pragma('vm:prefer-inline')
RenderedTextRules renderedTextRulesOf(MarkdownOptions options) =>
    RenderedTextRules._(options);

/// Package-internal rendered-style plain text of a document's top-level
/// [blocks] (`MarkdownDocument.toPlainText(style: MarkdownTextStyle.rendered)`):
/// each block's text from the rendered-text builder with its omission
/// notices and without the quotation marks a `<q>` draws, joined by blank
/// lines, then the notice for [omittedRest] when it is set. [omissionText]
/// words every notice.
String renderDocumentPlainText(
  List<MarkdownBlockNode> blocks, {
  required RenderedTextRules rules,
  bool showFrontmatter = true,
  SourceSpan? omittedRest,
  MarkdownOmissionText? omissionText,
}) {
  if (blocks.isEmpty && omittedRest == null) {
    return '';
  }
  final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
    withSpans: false,
    rules: rules,
    includeOmissions: true,
    omissionText: omissionText,
    recordsQuoteMarks: true,
  );
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode block = blocks[i];
    if (showFrontmatter || block is! FrontmatterNode) {
      builder._writeTopLevelBlock(block);
    }
  }
  final String text = builder.copyText;
  return omittedRest == null
      ? text
      : withDocumentRestNotice(text, omissionText);
}

/// Package-internal rendered-style plain text of [block]: the text
/// [buildRenderedText] gives, built by the same walk without the map.
String renderBlockPlainText(
  MarkdownBlockNode block, {
  required RenderedTextRules rules,
}) {
  final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
    withSpans: false,
    rules: rules,
  );
  builder._writeBlock(block, 0, 0);
  return builder.text;
}

final DebugCounterSlot<DebugStepCount> _renderedTextVisits =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of AST nodes
/// the rendered-text builder visited inside [action]. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countRenderedTextNodeVisits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _renderedTextVisits.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countVisit() {
  assert(() {
    _renderedTextVisits.current?.count++;
    return true;
  }());
}

/// Builds the [MarkdownRenderedText] of [block] in one walk of its subtree.
MarkdownRenderedText buildRenderedText(
  MarkdownBlockNode block, {
  required RenderedTextRules rules,
}) {
  final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
    withSpans: true,
    rules: rules,
  );
  builder._writeBlock(block, 0, 0);
  return builder.finish(block.span, block: block);
}

/// The one reader of an [HtmlBlockNode]'s fragment for rendered text, returning
/// the fragment, whether it tracks spans, and the offset and line deltas to
/// write its blocks with.
({ResolvedHtmlFragment fragment, bool tracksSpans, int offD, int lineD})
_htmlFragmentForText(
  HtmlBlockNode block,
  RenderedTextRules rules, {
  required bool withSpans,
  required int offD,
  required int lineD,
}) {
  final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(block);
  if (pre != null) {
    return (
      fragment: pre,
      tracksSpans: true,
      offD: offD + rawHtmlChildOffsetDelta(block),
      lineD: lineD + rawHtmlChildLineDelta(block),
    );
  }
  if (!withSpans) {
    final ResolvedHtmlFragment? memo = peekHtmlBlockFragment(
      block,
      rules.options,
    );
    if (memo != null) {
      return (fragment: memo, tracksSpans: false, offD: offD, lineD: lineD);
    }
  }
  final MarkdownOptions effectiveOptions = htmlBlockResolutionOptions(
    block,
    rules.options,
  );
  // A walk with spans converts the block with the spans
  // `HtmlBlockNode.resolvedBlocks` gives it, so every inline leaf it writes
  // maps to source and the blocks it records equal the resolved blocks.
  return (
    fragment: resolveHtmlBlockFragmentTransient(
      block,
      options: effectiveOptions,
      trackSpans: withSpans,
    ),
    tracksSpans: withSpans && block.span != SourceSpan.zero,
    offD: offD,
    lineD: lineD,
  );
}

/// Mutable descendant block range accumulated during a `withSpans` walk.
final class _MutableBlockRange {
  _MutableBlockRange(this.node, this.start, this.depth) : end = start;
  final MarkdownBlockNode node;
  final int start;
  final int depth;
  int end;
}

/// Snapshot of all active recorder lengths on [_RenderedTextAstBuilder] for
/// rolling back a tentative separator when a body writes no text.
typedef _RenderedTextMark = ({
  int chunks,
  int spans,
  int atoms,
  int blockRanges,
  int len,
});

/// The one walk that decides the `.rendered` text of a block. With
/// [withSpans] it also records leaf inline spans, rendered atoms, and
/// non-empty descendant block ranges; without, it builds the text alone, for
/// `toPlainText`.
///
/// With [includeOmissions], which a walk with spans never sets, it also
/// writes each omission notice after the node whose content a limit left
/// out, as a paragraph of its own: the notices are text alone, with no
/// span, atom or block range, so `renderedTextOf` holds none.
final class _RenderedTextAstBuilder {
  _RenderedTextAstBuilder({
    required this.withSpans,
    required this.rules,
    this.includeOmissions = false,
    this.omissionText,
    bool recordsQuoteMarks = false,
  }) : _recordsQuoteMarks = withSpans || recordsQuoteMarks,
       assert(
         !withSpans || !includeOmissions,
         'A walk with spans writes no omission notices.',
       );

  final bool withSpans;

  /// Whether the walk records the [AtomKind.quoteMark] atoms: always with
  /// [withSpans], and in a walk without spans for the plain text that leaves
  /// them out, where they are the only atoms recorded.
  final bool _recordsQuoteMarks;
  final RenderedTextRules rules;

  /// Whether the walk writes omission notices.
  final bool includeOmissions;

  /// Words the omission notices in place of [MarkdownOmission.notice].
  final MarkdownOmissionText? omissionText;

  final List<String> _chunks = <String>[];
  final List<MarkdownRenderedSpan> _spans = <MarkdownRenderedSpan>[];
  List<int>? _atoms;
  List<_MutableBlockRange>? _blockRanges;
  int _renderedLen = 0;
  int _blockDepth = 0;
  bool _inTrackedHtmlFragment = false;

  bool get inTrackedHtmlFragment => _inTrackedHtmlFragment;

  String get text => _chunks.isEmpty ? '' : _chunks.join();

  /// [text] without the quotation marks a `<q>` draws ([renderedCopyText]).
  String get copyText {
    final List<int>? atoms = _atoms;
    return atoms == null ? text : renderedCopyText(text, atoms);
  }

  MarkdownRenderedText finish(
    SourceSpan blockSpan, {
    MarkdownBlockNode? block,
  }) {
    final List<int>? rawAtoms = _atoms;
    final Int32List atoms = rawAtoms == null || rawAtoms.isEmpty
        ? MarkdownRenderedText._emptyInt32
        : Int32List.fromList(rawAtoms);
    final List<_MutableBlockRange>? rawRanges = _blockRanges;
    final List<RenderedBlockRange> blockRanges;
    final Int32List packedBlockRanges;
    if (rawRanges == null || rawRanges.isEmpty) {
      blockRanges = const <RenderedBlockRange>[];
      packedBlockRanges = MarkdownRenderedText._emptyInt32;
    } else {
      final int count = rawRanges.length;
      final List<RenderedBlockRange> ranges = List<RenderedBlockRange>.generate(
        count,
        (int i) {
          final _MutableBlockRange r = rawRanges[i];
          return RenderedBlockRange(node: r.node, start: r.start, end: r.end);
        },
        growable: false,
      );
      final Int32List packed = Int32List(count * 3);
      for (int i = 0; i < count; i++) {
        final _MutableBlockRange r = rawRanges[i];
        final int base = i * 3;
        packed[base] = r.start;
        packed[base + 1] = r.end;
        packed[base + 2] = r.depth;
      }
      blockRanges = freezeFreshList(ranges);
      packedBlockRanges = packed;
    }
    return MarkdownRenderedText._frozen(
      text: text,
      spans: freezeFreshList(_spans),
      blockSpan: blockSpan,
      atoms: atoms,
      blockRanges: blockRanges,
      packedBlockRanges: packedBlockRanges,
      block: block,
    );
  }

  /// Appends [text]; with [withSpans], maps it to [inline] shifted by the
  /// accumulated deltas (none for synthesized text).
  ///
  /// In debug builds, an [inline] written from an HTML fragment resolved with
  /// span tracking must carry a span that is not [SourceSpan.zero]: the
  /// parser built it from source, so it maps to a source position.
  void _emitRun(
    String text, [
    MarkdownInlineNode? inline,
    int offD = 0,
    int lineD = 0,
  ]) {
    assert(
      !_inTrackedHtmlFragment ||
          inline == null ||
          inline.span != SourceSpan.zero,
      'An inline written from a span-tracked HTML fragment carries '
      'SourceSpan.zero: $inline',
    );
    if (text.isEmpty) {
      return;
    }
    final int rStart = _renderedLen;
    final int rEnd = rStart + text.length;
    _chunks.add(text);
    _renderedLen = rEnd;
    if (withSpans) {
      _spans.add(
        MarkdownRenderedSpan(
          renderedStart: rStart,
          renderedEnd: rEnd,
          inline: inline?.shiftSpan(offD, lineD),
        ),
      );
    }
  }

  void _recordAtom(int start, int end, AtomKind kind) {
    (_atoms ??= <int>[])
      ..add(start)
      ..add(end)
      ..add(kind.index);
  }

  _RenderedTextMark _mark() => (
    chunks: _chunks.length,
    spans: _spans.length,
    atoms: _atoms?.length ?? 0,
    blockRanges: _blockRanges?.length ?? 0,
    len: _renderedLen,
  );

  void _rollback(_RenderedTextMark mark) {
    _chunks.length = mark.chunks;
    _spans.length = mark.spans;
    final List<int>? atoms = _atoms;
    if (atoms != null) {
      atoms.length = mark.atoms;
    }
    final List<_MutableBlockRange>? ranges = _blockRanges;
    if (ranges != null) {
      ranges.length = mark.blockRanges;
    }
    _renderedLen = mark.len;
  }

  void _writeWithTentativeSep(String sep, void Function() writeBody) {
    final _RenderedTextMark mark = _mark();
    _emitRun(sep);
    final int afterSepLen = _renderedLen;
    writeBody();
    if (_renderedLen == afterSepLen) {
      _rollback(mark);
    }
  }

  /// Writes [block] as the next top-level block of a document's text, after a
  /// blank line when an earlier block left text in [copyText]. A block that
  /// writes nothing, or only quotation marks a copy leaves out, leaves no
  /// trace.
  void _writeTopLevelBlock(MarkdownBlockNode block) {
    final _RenderedTextMark mark = _mark();
    if (_renderedLen > 0) {
      _emitRun('\n\n');
    }
    final int start = _renderedLen;
    _writeBlock(block, 0, 0);
    int kept = _renderedLen - start;
    final List<int>? atoms = _atoms;
    if (atoms != null) {
      for (int i = mark.atoms; i < atoms.length; i += 3) {
        kept -= atoms[i + 1] - atoms[i];
      }
    }
    if (kept == 0) {
      _rollback(mark);
    }
  }

  /// The one block-join rule: writes units `0` to `count - 1` through
  /// [writeAt], joining two units that both write text with [separator] and
  /// dropping the separator before a unit that writes none.
  void _writeJoined(
    int count,
    void Function(int index) writeAt, {
    String separator = '\n\n',
  }) {
    bool emittedAny = false;
    for (int i = 0; i < count; i++) {
      if (!emittedAny) {
        final int before = _renderedLen;
        writeAt(i);
        if (_renderedLen > before) {
          emittedAny = true;
        }
      } else {
        _writeWithTentativeSep(separator, () => writeAt(i));
      }
    }
  }

  void _writeBlockList(List<MarkdownBlockNode> children, int offD, int lineD) {
    _writeJoined(
      children.length,
      (int i) => _writeBlock(children[i], offD, lineD),
    );
  }

  /// Writes the grid of [table]: rows joined by `\n`, and one `\t` before
  /// every placed cell of a row but its first. A slot a `colspan` or
  /// `rowspan` covers holds no placed cell and writes nothing.
  void _writeTableGrid(TableNode table, int offD, int lineD) {
    if (!tableHasRowspan(table)) {
      final List<TableCellNode> headers = rawTableHeaders(table);
      final List<List<TableCellNode>> rows = rawTableRows(table);
      if (headers.isNotEmpty) {
        _writeTableRow(headers, offD, lineD);
      }
      for (int r = 0; r < rows.length; r++) {
        if (headers.isNotEmpty || r > 0) {
          _emitRun('\n');
        }
        _writeTableRow(rows[r], offD, lineD);
      }
      return;
    }
    final List<List<HtmlTablePlacedCell<TableCellNode>>> gridRows =
        htmlTableGrid(table).rows;
    for (int r = 0; r < gridRows.length; r++) {
      if (r > 0) {
        _emitRun('\n');
      }
      final List<HtmlTablePlacedCell<TableCellNode>> placed = gridRows[r];
      for (int i = 0; i < placed.length; i++) {
        if (i > 0) {
          _emitRun('\t');
        }
        _writeTableCell(placed[i].cell, offD, lineD);
      }
    }
  }

  void _writeTableRow(List<TableCellNode> cells, int offD, int lineD) {
    bool first = true;
    forEachActiveTableCell(cells, (TableCellNode cell, int col, int span) {
      if (!first) {
        _emitRun('\t');
      }
      first = false;
      _writeTableCell(cell, offD, lineD);
    });
  }

  /// Writes one table cell: a cell that holds blocks writes them joined by
  /// `\n\n` (an empty paragraph writes nothing), and any other cell writes
  /// its inlines.
  void _writeTableCell(TableCellNode cell, int offD, int lineD) {
    final int cellOffD = offD + rawTableCellChildOffsetDelta(cell);
    final int cellLineD = lineD + rawTableCellChildLineDelta(cell);
    final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
    if (cellBlocks.isNotEmpty) {
      _writeBlockList(cellBlocks, cellOffD, cellLineD);
    } else {
      _writeInlines(rawTableCellInlines(cell), cellOffD, cellLineD);
    }
  }

  /// Writes the notice of [omission] ([formatOmission]) as a paragraph of
  /// its own, after a blank line when the node it follows, which started at
  /// [nodeStart], wrote text.
  void _writeOmissionNotice(MarkdownOmission omission, int nodeStart) {
    final String? notice = formatOmission(omission, omissionText);
    if (notice == null) {
      return;
    }
    if (_renderedLen > nodeStart) {
      _emitRun('\n\n');
    }
    _emitRun(notice);
  }

  void _writeBlock(MarkdownBlockNode block, int offD, int lineD) {
    if (!withSpans) {
      if (!includeOmissions) {
        _writeBlockBody(block, offD, lineD);
        return;
      }
      final int start = _renderedLen;
      _writeBlockBody(block, offD, lineD);
      // An HTML block writes its notices from the fragment it draws.
      if (block is! HtmlBlockNode) {
        final List<MarkdownOmission> omissions = block.omissions;
        for (int i = 0; i < omissions.length; i++) {
          _writeOmissionNotice(omissions[i], start);
        }
      }
      return;
    }
    final int depth = _blockDepth;
    _blockDepth = depth + 1;
    if (depth == 0) {
      _writeBlockBody(block, offD, lineD);
      _blockDepth = 0;
      return;
    }
    final int start = _renderedLen;
    final _MutableBlockRange range = _MutableBlockRange(block, start, depth);
    final List<_MutableBlockRange> ranges = _blockRanges ??=
        <_MutableBlockRange>[];
    ranges.add(range);
    _writeBlockBody(block, offD, lineD);
    _blockDepth = depth;
    if (_renderedLen > start) {
      range.end = _renderedLen;
    } else {
      assert(identical(ranges.last, range));
      ranges.removeLast();
    }
  }

  void _writeBlockBody(MarkdownBlockNode block, int offD, int lineD) {
    _countVisit();
    switch (block) {
      case FrontmatterNode():
        _emitRun(block.raw.trim());
      case HeadingNode():
        _writeInlines(
          rawHeadingInlines(block),
          offD + rawHeadingChildOffsetDelta(block),
          lineD + rawHeadingChildLineDelta(block),
        );
      case ParagraphNode():
        _writeInlines(
          rawParagraphInlines(block),
          offD + rawParagraphChildOffsetDelta(block),
          lineD + rawParagraphChildLineDelta(block),
        );
      case CodeBlockNode():
        final String lit = block.literal;
        final String text = lit.endsWith('\n')
            ? lit.substring(0, lit.length - 1)
            : lit;
        if (text.isNotEmpty) {
          final int start = _renderedLen;
          _emitRun(text, null);
          if (withSpans && isMermaidFence(block, options: rules.options)) {
            _recordAtom(
              start,
              _renderedLen,
              block.isFenced && !block.isFenceClosed
                  ? AtomKind.unclosedMermaidFence
                  : AtomKind.mermaidFence,
            );
          }
        }
      case ThematicBreakNode():
        break;
      case HtmlBlockNode():
        final ({
          ResolvedHtmlFragment fragment,
          bool tracksSpans,
          int offD,
          int lineD,
        })
        resolved = _htmlFragmentForText(
          block,
          rules,
          withSpans: withSpans,
          offD: offD,
          lineD: lineD,
        );
        final ResolvedHtmlFragment fragment = resolved.fragment;
        final int start = _renderedLen;
        if (fragment.blocks.isNotEmpty) {
          final bool prevTracked = _inTrackedHtmlFragment;
          _inTrackedHtmlFragment = resolved.tracksSpans;
          _writeBlockList(fragment.blocks, resolved.offD, resolved.lineD);
          _inTrackedHtmlFragment = prevTracked;
        }
        if (includeOmissions && htmlRestFollowsFragment(fragment)) {
          _writeOmissionNotice(htmlBlockRestOmissions.single, start);
        }
      case MathBlockNode():
        if (block.latex.isNotEmpty) {
          final int start = _renderedLen;
          _emitRun(block.latex);
          if (withSpans) {
            _recordAtom(start, _renderedLen, AtomKind.displayMath);
          }
        }
      case BlockQuoteNode():
        _writeBlockList(
          rawBlockQuoteChildren(block),
          offD + rawBlockQuoteChildOffsetDelta(block),
          lineD + rawBlockQuoteChildLineDelta(block),
        );
      case AlertNode():
        final int nextOffD = offD + rawAlertChildOffsetDelta(block);
        final int nextLineD = lineD + rawAlertChildLineDelta(block);
        final List<MarkdownBlockNode> children = rawAlertChildren(block);
        if (block.title.isEmpty) {
          _writeBlockList(children, nextOffD, nextLineD);
        } else {
          _emitRun(block.title);
          _writeWithTentativeSep(
            '\n',
            () => _writeBlockList(children, nextOffD, nextLineD),
          );
        }
      case ListNode():
        final int nextOffD = offD + rawListChildOffsetDelta(block);
        final int nextLineD = lineD + rawListChildLineDelta(block);
        final List<ListItemNode> items = rawListItems(block);
        for (int i = 0; i < items.length; i++) {
          if (i > 0) {
            _emitRun('\n');
          }
          _writeBlock(items[i], nextOffD, nextLineD);
        }
      case ListItemNode():
        _writeBlockList(
          rawListItemChildren(block),
          offD + rawListItemChildOffsetDelta(block),
          lineD + rawListItemChildLineDelta(block),
        );
      case TableNode():
        final int nextOffD = offD + rawTableChildOffsetDelta(block);
        final int nextLineD = lineD + rawTableChildLineDelta(block);
        // Each caption writes its blocks joined by `\n\n`; captions that
        // write text are joined by `\n`, and a tentative `\n` stands
        // between them and the grid.
        final List<List<MarkdownBlockNode>> captions = rawTableCaptions(block);
        final int beforeCaptions = _renderedLen;
        if (captions.isNotEmpty) {
          _writeJoined(
            captions.length,
            (int i) => _writeBlockList(captions[i], nextOffD, nextLineD),
            separator: '\n',
          );
        }
        if (_renderedLen > beforeCaptions) {
          _writeWithTentativeSep(
            '\n',
            () => _writeTableGrid(block, nextOffD, nextLineD),
          );
        } else {
          _writeTableGrid(block, nextOffD, nextLineD);
        }
      case DetailsBlockNode():
        final int nextOffD = offD + rawDetailsChildOffsetDelta(block);
        final int nextLineD = lineD + rawDetailsChildLineDelta(block);
        final ({
          List<MarkdownInlineNode> inlines,
          String? label,
          String semanticLabel,
        })
        summary = detailsSummaryOf(block, resolveHtml: rules.resolveHtml);
        final int beforeHeader = _renderedLen;
        if (summary.inlines.isNotEmpty) {
          _writeInlines(summary.inlines, nextOffD, nextLineD);
        }
        final String? label = summary.label;
        if (label != null) {
          _emitRun(label);
        }
        final List<MarkdownBlockNode> children = rawDetailsChildren(block);
        if (_renderedLen > beforeHeader) {
          _writeWithTentativeSep(
            '\n',
            () => _writeBlockList(children, nextOffD, nextLineD),
          );
        } else {
          _writeBlockList(children, nextOffD, nextLineD);
        }
      case AlignedBlockNode():
        _writeBlockList(
          rawAlignedChildren(block),
          offD + rawAlignedChildOffsetDelta(block),
          lineD + rawAlignedChildLineDelta(block),
        );
      case FigureBlockNode():
        final int nextOffD = offD + rawFigureChildOffsetDelta(block);
        final int nextLineD = lineD + rawFigureChildLineDelta(block);
        final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
          block,
        );
        final String? cap = block.caption;
        // Two adjacent parts that both write text are joined: two children
        // with `\n\n`, a child and the caption with `\n`.
        bool wroteAny = false;
        bool lastWasCaption = false;
        void writePart(void Function() write, {required bool isCaption}) {
          final int before = _renderedLen;
          if (!wroteAny) {
            write();
          } else {
            _writeWithTentativeSep(
              isCaption || lastWasCaption ? '\n' : '\n\n',
              write,
            );
          }
          if (_renderedLen > before) {
            wroteAny = true;
            lastWasCaption = isCaption;
          }
        }

        forEachFigurePart(
          block,
          onChild: (MarkdownBlockNode child) => writePart(
            () => _writeBlock(child, nextOffD, nextLineD),
            isCaption: false,
          ),
          onCaption: () => writePart(() {
            if (capInlines.isNotEmpty) {
              _writeInlines(capInlines, nextOffD, nextLineD);
            } else if (cap != null && cap.isNotEmpty) {
              _emitRun(cap);
            }
          }, isCaption: true),
        );
      case DefinitionListNode():
        final int nextOffD = offD + rawDefinitionListChildOffsetDelta(block);
        final int nextLineD = lineD + rawDefinitionListChildLineDelta(block);
        final List<DefinitionGroup> groups = rawDefinitionGroups(block);
        for (int i = 0; i < groups.length; i++) {
          if (i > 0) {
            _emitRun('\n\n');
          }
          final DefinitionGroup g = groups[i];
          final int gOffD = nextOffD + rawDefinitionGroupOffsetDelta(g);
          final int gLineD = nextLineD + rawDefinitionGroupLineDelta(g);
          _writeInlines(rawDefinitionTerm(g), gOffD, gLineD);
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(g);
          for (int d = 0; d < defs.length; d++) {
            final List<MarkdownBlockNode> defBlocks = defs[d];
            for (int b = 0; b < defBlocks.length; b++) {
              final MarkdownBlockNode defBlock = defBlocks[b];
              _writeWithTentativeSep(
                '\n',
                () => _writeBlock(defBlock, gOffD, gLineD),
              );
            }
          }
        }
      case FootnoteDefinitionNode():
        final List<MarkdownBlockNode> children = rawFootnoteDefChildren(block);
        final int beforeBody = _renderedLen;
        _writeBlockList(
          children,
          offD + rawFootnoteDefChildOffsetDelta(block),
          lineD + rawFootnoteDefChildLineDelta(block),
        );
        final String backrefs = formatFootnoteBackrefs(block.referenceCount);
        switch (footnoteBackrefPlacement(block)) {
          case FootnoteBackrefPlacement.alone:
            _emitRun(backrefs);
          case FootnoteBackrefPlacement.joinLastParagraph:
            final bool space = footnoteBackrefLeadingSpace(
              block,
              resolveHtml: rules.resolveHtml,
              softBreakAsHardBreak: rules.softBreakAsHardBreak,
            );
            _emitRun(space ? ' $backrefs' : backrefs);
          case FootnoteBackrefPlacement.afterLastBlock:
            _emitRun(_renderedLen == beforeBody ? backrefs : '\n$backrefs');
        }
      case FootnoteSectionNode():
        final int nextOffD = offD + rawFootnoteSectionChildOffsetDelta(block);
        final int nextLineD = lineD + rawFootnoteSectionChildLineDelta(block);
        final List<FootnoteDefinitionNode> defs = rawFootnoteSectionDefs(block);
        for (int i = 0; i < defs.length; i++) {
          if (i > 0) {
            _emitRun('\n');
          }
          _writeBlock(defs[i], nextOffD, nextLineD);
        }
    }
  }

  void _writeInlines(List<MarkdownInlineNode> nodes, int offD, int lineD) {
    if (nodes.isEmpty) {
      return;
    }
    final DrawnInline walker = DrawnInline(
      resolveHtml: rules.resolveHtml,
      softBreakAsHardBreak: rules.softBreakAsHardBreak,
    );
    _writeInlineRange(
      walker,
      nodes,
      0,
      nodes.length,
      offD,
      lineD,
      parentIndex: null,
    );
  }

  void _writeInlineRange(
    DrawnInline walker,
    List<MarkdownInlineNode> nodes,
    int start,
    int end,
    int offD,
    int lineD, {
    required int? parentIndex,
    bool ownContext = false,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    walker.enterList(
      nodes,
      start,
      end,
      parentIndex: parentIndex,
      ownContext: ownContext,
      inlineHtmlDepth: inlineHtmlDepth,
      kbdDepth: kbdDepth,
    );
    for (int i = start; i < end; i++) {
      final MarkdownInlineNode node = nodes[i];
      if (node is RawHtmlInlineNode) {
        _countVisit();
        final RawInlineDirective directive = walker.readRawTag(node.html);
        switch (directive.kind) {
          case RawInlineDirectiveKind.openQuote:
            walker.pushRawTag(directive);
            final int start = _renderedLen;
            _emitRun(quoteOpenMark);
            if (_recordsQuoteMarks) {
              _recordAtom(start, _renderedLen, AtomKind.quoteMark);
            }
          case RawInlineDirectiveKind.closeQuote:
            if (walker.popRawTag(directive.kind) != null) {
              final int start = _renderedLen;
              _emitRun(quoteCloseMark);
              if (_recordsQuoteMarks) {
                _recordAtom(start, _renderedLen, AtomKind.quoteMark);
              }
            }
          case RawInlineDirectiveKind.openUnderline:
          case RawInlineDirectiveKind.openStrikethrough:
          case RawInlineDirectiveKind.openStrong:
          case RawInlineDirectiveKind.openEmphasis:
          case RawInlineDirectiveKind.openCite:
          case RawInlineDirectiveKind.openDfn:
          case RawInlineDirectiveKind.openSmall:
          case RawInlineDirectiveKind.openCode:
          case RawInlineDirectiveKind.openSamp:
          case RawInlineDirectiveKind.openVar:
          case RawInlineDirectiveKind.openHighlight:
            walker.pushRawTag(directive);
          case RawInlineDirectiveKind.closeUnderline:
          case RawInlineDirectiveKind.closeStrikethrough:
          case RawInlineDirectiveKind.closeStrong:
          case RawInlineDirectiveKind.closeEmphasis:
          case RawInlineDirectiveKind.closeCite:
          case RawInlineDirectiveKind.closeDfn:
          case RawInlineDirectiveKind.closeSmall:
          case RawInlineDirectiveKind.closeCode:
          case RawInlineDirectiveKind.closeSamp:
          case RawInlineDirectiveKind.closeVar:
          case RawInlineDirectiveKind.closeHighlight:
            walker.popRawTag(directive.kind);
          case RawInlineDirectiveKind.openSubscript:
          case RawInlineDirectiveKind.openSuperscript:
          case RawInlineDirectiveKind.openAbbr:
            final int? closeIndex = walker.widgetPairCloseAt(i);
            if (closeIndex != null) {
              if (i + 1 < closeIndex) {
                _writeInlineRange(
                  walker,
                  nodes,
                  i + 1,
                  closeIndex,
                  offD,
                  lineD,
                  parentIndex: closeIndex,
                  inlineHtmlDepth: inlineHtmlDepth + 1,
                  kbdDepth: kbdDepth,
                );
              }
              _countVisit();
              i = closeIndex;
            }
          case RawInlineDirectiveKind.closeSubscript:
          case RawInlineDirectiveKind.closeSuperscript:
          case RawInlineDirectiveKind.closeAbbr:
          case RawInlineDirectiveKind.anchor:
          case RawInlineDirectiveKind.none:
            break;
        }
        continue;
      }
      _writeInline(
        walker,
        nodes,
        i,
        offD,
        lineD,
        inlineHtmlDepth: inlineHtmlDepth,
        kbdDepth: kbdDepth,
      );
    }
    if (walker.hasOpenRawTags) {
      for (final RawOpenTag closed in walker.closeOpenRawTags()) {
        if (closed.kind == RawInlineDirectiveKind.openQuote) {
          final int start = _renderedLen;
          _emitRun(quoteCloseMark);
          if (_recordsQuoteMarks) {
            _recordAtom(start, _renderedLen, AtomKind.quoteMark);
          }
        }
      }
    }
    walker.exitList();
  }

  void _writeInline(
    DrawnInline walker,
    List<MarkdownInlineNode> nodes,
    int index,
    int offD,
    int lineD, {
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    _countVisit();
    final MarkdownInlineNode node = nodes[index];
    switch (node) {
      case TextNode():
        final String drawn = walker.text(nodes, index);
        if (drawn.isNotEmpty) {
          _emitRun(drawn, node, offD, lineD);
        }
      case SoftBreakNode():
        final String drawn = walker.softBreak(nodes, index);
        if (drawn.isNotEmpty) {
          _emitRun(drawn, node, offD, lineD);
        }
      case HardBreakNode():
      case InlineBreakNode():
        if (walker.forcedBreak(nodes, index)) {
          _emitRun('\n', node, offD, lineD);
        }
      case CodeSpanNode():
        final String literal = node.literal;
        walker.atom(nonEmpty: literal.isNotEmpty);
        if (literal.isNotEmpty) {
          _emitRun(literal, node, offD, lineD);
        }
      case EmphasisNode():
        final List<MarkdownInlineNode> children = rawEmphasisChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case StrongNode():
        final List<MarkdownInlineNode> children = rawStrongChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case StrikethroughNode():
        final List<MarkdownInlineNode> children = rawStrikethroughChildren(
          node,
        );
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case HighlightNode():
        final List<MarkdownInlineNode> children = rawHighlightChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case SubscriptNode():
        final List<MarkdownInlineNode> children = rawSubscriptChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case SuperscriptNode():
        final List<MarkdownInlineNode> children = rawSuperscriptChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case LinkNode():
        final List<MarkdownInlineNode> children = rawLinkChildren(node);
        if (children.isEmpty) {
          break;
        }
        if (node.isAutolink) {
          final int startSpan = _spans.length;
          final int startLen = _renderedLen;
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (withSpans && _renderedLen > startLen) {
            _spans.length = startSpan;
            _spans.add(
              MarkdownRenderedSpan(
                renderedStart: startLen,
                renderedEnd: _renderedLen,
                inline: node.shiftSpan(offD, lineD),
              ),
            );
          }
        } else {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case ImageNode():
        final int start = _renderedLen;
        walker.mediaAtom(node.align);
        _emitRun(node.alt, node, offD, lineD);
        if (withSpans) {
          final AtomKind kind = atomKindOf(
            classify(
              node,
              resolveHtml: rules.resolveHtml,
              inlineHtmlDepth: inlineHtmlDepth,
              kbdDepth: kbdDepth,
            ),
            node,
          );
          if (kind != AtomKind.none) {
            _recordAtom(start, _renderedLen, kind);
          }
        }
      case PictureInlineNode():
        final int start = _renderedLen;
        walker.mediaAtom(node.align);
        _emitRun(node.alt, node, offD, lineD);
        if (withSpans) {
          final AtomKind kind = atomKindOf(
            classify(
              node,
              resolveHtml: rules.resolveHtml,
              inlineHtmlDepth: inlineHtmlDepth,
              kbdDepth: kbdDepth,
            ),
            node,
          );
          if (kind != AtomKind.none) {
            _recordAtom(start, _renderedLen, kind);
          }
        }
      case MathInlineNode():
        final int start = _renderedLen;
        walker.atom();
        _emitRun(node.latex, node, offD, lineD);
        if (withSpans) {
          final AtomKind kind = atomKindOf(
            classify(
              node,
              resolveHtml: rules.resolveHtml,
              inlineHtmlDepth: inlineHtmlDepth,
              kbdDepth: kbdDepth,
            ),
            node,
          );
          if (kind != AtomKind.none) {
            _recordAtom(start, _renderedLen, kind);
          }
        }
      case FootnoteRefNode():
        walker.atom();
        _emitRun('[${node.index}]', node, offD, lineD);
      case KbdInlineNode():
        final List<MarkdownInlineNode> children = rawKbdChildren(node);
        final AtomKind kind = withSpans
            ? atomKindOf(
                classify(
                  node,
                  resolveHtml: rules.resolveHtml,
                  inlineHtmlDepth: inlineHtmlDepth,
                  kbdDepth: kbdDepth,
                ),
                node,
              )
            : AtomKind.none;
        final int slot;
        if (kind != AtomKind.none) {
          final List<int> atoms = _atoms ??= <int>[];
          slot = atoms.length;
          atoms
            ..add(_renderedLen)
            ..add(_renderedLen)
            ..add(kind.index);
        } else {
          slot = -1;
        }
        _writeInlineRange(
          walker,
          children,
          0,
          children.length,
          offD,
          lineD,
          parentIndex: index,
          ownContext: kbdDepth < maxVisualKbdDepth,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth + 1,
        );
        if (slot >= 0) {
          _atoms![slot + 1] = _renderedLen;
        }
      case AbbrInlineNode():
        final List<MarkdownInlineNode> children = rawAbbrChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case AnchorInlineNode():
        final List<MarkdownInlineNode> children = rawAnchorChildren(node);
        if (children.isNotEmpty) {
          _writeInlineRange(
            walker,
            children,
            0,
            children.length,
            offD,
            lineD,
            parentIndex: index,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case RawHtmlInlineNode():
        break;
    }
  }
}
