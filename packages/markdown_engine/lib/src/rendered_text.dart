import 'package:meta/meta.dart';

import 'ast.dart';
import 'debug_counters.dart';
import 'entities.dart';
import 'html_block_parser.dart';
import 'options.dart';
import 'unicode.dart';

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
  /// literals, synthesized alert titles, back-link arrows, HTML-block fallback
  /// plain text, and structural separators.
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
       _rules = null;

  const MarkdownRenderedText._frozen({
    required this.text,
    required List<MarkdownRenderedSpan> spans,
    required this.blockSpan,
    required RenderedTextRules rules,
    MarkdownBlockNode? block,
  }) : _spans = spans,
       _block = block,
       _rules = rules;

  /// Rendered plain text of this block following [MarkdownTextStyle.rendered]
  /// semantics.
  final String text;

  /// Normalized [SourceSpan] of the block this rendered text was built for.
  final SourceSpan blockSpan;

  final List<MarkdownRenderedSpan> _spans;
  final MarkdownBlockNode? _block;
  final RenderedTextRules? _rules;

  /// Returns the block nodes whose rendered range contains [renderedOffset],
  /// outermost first, or an empty list when [renderedOffset] is outside
  /// `[0, text.length)`, falls on a separator that belongs to no block, or
  /// this instance was not built by `MarkdownDocument.renderedTextOf`.
  ///
  /// A match in a `<details>` summary yields a path ending at the details
  /// node; a match in its body yields a path that continues into the child
  /// block. The ranges are produced by one walk of the block's subtree per
  /// call, so `MarkdownDocument.renderedTextOf` itself records none.
  List<MarkdownBlockNode> blockPathAt(int renderedOffset) {
    final MarkdownBlockNode? block = _block;
    final RenderedTextRules? rules = _rules;
    if (block == null ||
        rules == null ||
        renderedOffset < 0 ||
        renderedOffset >= text.length) {
      return const <MarkdownBlockNode>[];
    }
    final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
      withSpans: false,
      rules: rules,
      recordBlocks: true,
    );
    builder._writeBlock(block, 0, 0);
    final List<MarkdownBlockNode> path = <MarkdownBlockNode>[];
    for (final _BlockRange range in builder._blockRanges) {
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
        _spans.length != other._spans.length) {
      return false;
    }
    for (int i = 0; i < _spans.length; i++) {
      if (_spans[i] != other._spans[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(text, blockSpan, Object.hashAll(_spans));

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
/// each block's text from the rendered-text builder, joined by blank lines.
String renderDocumentPlainText(
  List<MarkdownBlockNode> blocks, {
  required RenderedTextRules rules,
  bool showFrontmatter = true,
}) {
  if (blocks.isEmpty) {
    return '';
  }
  final List<String> parts = <String>[];
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode block = blocks[i];
    if (!showFrontmatter && block is FrontmatterNode) {
      continue;
    }
    final String text = renderBlockPlainText(block, rules: rules);
    if (text.isNotEmpty) {
      parts.add(text);
    }
  }
  return parts.join('\n\n');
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
  final SourceSpan baseSpan = withSpans ? block.span : SourceSpan.zero;
  return (
    fragment: resolveHtmlBlockFragmentTransient(
      block,
      options: htmlBlockResolutionOptions(block, rules.options),
      baseSpan: baseSpan,
      literalMap: htmlBlockLiteralMapOf(block),
    ),
    tracksSpans: baseSpan != SourceSpan.zero,
    offD: offD,
    lineD: lineD,
  );
}

/// The rendered range of one block node, recorded by a walk that asks for it.
final class _BlockRange {
  _BlockRange(this.node, this.start) : end = start;
  final MarkdownBlockNode node;
  final int start;
  int end;
}

/// The one walk that decides the `.rendered` text of a block. With
/// [withSpans] it also records, for each run, the leaf inline node that
/// produced it; without, it builds the text alone, for `toPlainText`.
final class _RenderedTextAstBuilder {
  _RenderedTextAstBuilder({
    required this.withSpans,
    required this.rules,
    this.recordBlocks = false,
  });

  final bool withSpans;
  final RenderedTextRules rules;

  /// Whether [_writeBlock] records each block's rendered range in
  /// [_blockRanges], pre-order.
  final bool recordBlocks;
  final List<_BlockRange> _blockRanges = <_BlockRange>[];
  final List<String> _chunks = <String>[];
  final List<MarkdownRenderedSpan> _spans = <MarkdownRenderedSpan>[];
  int _renderedLen = 0;
  bool _afterLineBreak = false;
  bool _spaceBeforeDroppedHtml = false;
  bool _trailingAsciiWs = false;
  bool _inTrackedHtmlFragment = false;

  bool get inTrackedHtmlFragment => _inTrackedHtmlFragment;

  String get text => _chunks.isEmpty ? '' : _chunks.join();

  MarkdownRenderedText finish(
    SourceSpan blockSpan, {
    MarkdownBlockNode? block,
  }) => MarkdownRenderedText._frozen(
    text: text,
    spans: freezeFreshList(_spans),
    blockSpan: blockSpan,
    rules: rules,
    block: block,
  );

  /// Appends [text]; with [withSpans], maps it to [inline] shifted by the
  /// accumulated deltas (none for synthesized text).
  void _emitRun(
    String text, [
    MarkdownInlineNode? inline,
    int offD = 0,
    int lineD = 0,
  ]) {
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

  void _writeWithTentativeSep(String sep, void Function() writeBody) {
    final int savedChunks = _chunks.length;
    final int savedSpans = _spans.length;
    final int savedLen = _renderedLen;
    _emitRun(sep);
    final int afterSepLen = _renderedLen;
    writeBody();
    if (_renderedLen == afterSepLen) {
      _chunks.length = savedChunks;
      _spans.length = savedSpans;
      _renderedLen = savedLen;
    }
  }

  /// The one block-join rule: writes units `0` to `count - 1` through
  /// [writeAt], joining two units that both write text with `\n\n` and
  /// dropping the separator before a unit that writes none.
  void _writeJoined(int count, void Function(int index) writeAt) {
    bool emittedAny = false;
    for (int i = 0; i < count; i++) {
      if (!emittedAny) {
        final int before = _renderedLen;
        writeAt(i);
        if (_renderedLen > before) {
          emittedAny = true;
        }
      } else {
        _writeWithTentativeSep('\n\n', () => writeAt(i));
      }
    }
  }

  void _writeBlockList(List<MarkdownBlockNode> children, int offD, int lineD) {
    _writeJoined(
      children.length,
      (int i) => _writeBlock(children[i], offD, lineD),
    );
  }

  void _writeHtmlEntries(List<HtmlBlockEntry> entries, int offD, int lineD) {
    _writeJoined(
      entries.length,
      (int i) => _writeHtmlEntry(entries[i], offD, lineD),
    );
  }

  void _writeHtmlEntry(HtmlBlockEntry entry, int offD, int lineD) {
    final List<MarkdownInlineNode>? caption = entry.tableCaption;
    if (entry.block is TableNode && caption != null && caption.isNotEmpty) {
      final int beforeCaption = _renderedLen;
      _writeInlines(caption, offD, lineD);
      if (_renderedLen > beforeCaption) {
        _writeWithTentativeSep(
          '\n',
          () => _writeBlock(entry.block, offD, lineD),
        );
      } else {
        _writeBlock(entry.block, offD, lineD);
      }
      return;
    }
    _writeBlock(entry.block, offD, lineD);
  }

  void _writeTableRow(List<TableCellNode> cells, int offD, int lineD) {
    bool first = true;
    forEachActiveTableCell(cells, (TableCellNode cell, int col, int span) {
      if (!first) {
        _emitRun('\t');
      }
      first = false;
      _writeInlines(
        rawTableCellInlines(cell),
        offD + rawTableCellChildOffsetDelta(cell),
        lineD + rawTableCellChildLineDelta(cell),
      );
    });
  }

  void _writeBlock(MarkdownBlockNode block, int offD, int lineD) {
    if (!recordBlocks) {
      _writeBlockBody(block, offD, lineD);
      return;
    }
    final _BlockRange range = _BlockRange(block, _renderedLen);
    _blockRanges.add(range);
    _writeBlockBody(block, offD, lineD);
    range.end = _renderedLen;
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
        _emitRun(
          lit.endsWith('\n') ? lit.substring(0, lit.length - 1) : lit,
          null,
        );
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
        final List<HtmlBlockEntry>? entries = fragment.entries;
        if (entries != null) {
          final bool prevTracked = _inTrackedHtmlFragment;
          _inTrackedHtmlFragment = resolved.tracksSpans;
          _writeHtmlEntries(entries, resolved.offD, resolved.lineD);
          _inTrackedHtmlFragment = prevTracked;
        } else if (fragment.blocks.isNotEmpty) {
          final bool prevTracked = _inTrackedHtmlFragment;
          _inTrackedHtmlFragment = resolved.tracksSpans;
          _writeBlockList(fragment.blocks, resolved.offD, resolved.lineD);
          _inTrackedHtmlFragment = prevTracked;
        } else if (fragment.fallbackPlainText.isNotEmpty) {
          _emitRun(fragment.fallbackPlainText);
        }
      case MathBlockNode():
        _emitRun(block.latex);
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
        final List<TableCellNode> headers = rawTableHeaders(block);
        if (headers.isNotEmpty) {
          _writeTableRow(headers, nextOffD, nextLineD);
        }
        final List<List<TableCellNode>> rows = rawTableRows(block);
        for (int r = 0; r < rows.length; r++) {
          if (headers.isNotEmpty || r > 0) {
            _emitRun('\n');
          }
          _writeTableRow(rows[r], nextOffD, nextLineD);
        }
      case DetailsBlockNode():
        final int nextOffD = offD + rawDetailsChildOffsetDelta(block);
        final int nextLineD = lineD + rawDetailsChildLineDelta(block);
        final List<MarkdownInlineNode> sumInlines = rawDetailsSummaryInlines(
          block,
        );
        final int beforeHeader = _renderedLen;
        if (sumInlines.isNotEmpty) {
          _writeInlines(sumInlines, nextOffD, nextLineD);
        } else if (block.summary.isNotEmpty) {
          _emitRun(block.summary);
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
        if (_renderedLen == beforeBody) {
          _emitRun(backrefs);
        } else {
          final bool endsWithPara =
              children.isNotEmpty && children.last is ParagraphNode;
          _emitRun('${endsWithPara ? ' ' : '\n'}$backrefs');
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

  void _clearInlineWsState() {
    _afterLineBreak = false;
    _spaceBeforeDroppedHtml = false;
    _trailingAsciiWs = false;
  }

  void _recordDroppedRawHtml() {
    if (_trailingAsciiWs) {
      _spaceBeforeDroppedHtml = true;
    }
  }

  void _writeInlines(List<MarkdownInlineNode> nodes, int offD, int lineD) {
    _clearInlineWsState();
    _writeInlineRange(nodes, offD, lineD);
  }

  void _writeWidgetInlineRange(
    List<MarkdownInlineNode> nodes,
    int offD,
    int lineD, {
    int start = 0,
    int? end,
    Map<int, int>? rawPairCloseByOpen,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    _clearInlineWsState();
    _writeInlineRange(
      nodes,
      offD,
      lineD,
      start: start,
      end: end,
      rawPairCloseByOpen: rawPairCloseByOpen,
      inlineHtmlDepth: inlineHtmlDepth,
      kbdDepth: kbdDepth,
    );
    _clearInlineWsState();
  }

  void _writeInlineRange(
    List<MarkdownInlineNode> nodes,
    int offD,
    int lineD, {
    int start = 0,
    int? end,
    Map<int, int>? rawPairCloseByOpen,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    final int limit = end ?? nodes.length;
    for (int i = start; i < limit; i++) {
      final MarkdownInlineNode node = nodes[i];
      if (node is RawHtmlInlineNode) {
        _countVisit();
        final _RawWidgetPairDirective directive = _parseRawWidgetPairDirective(
          node.html,
          htmlTokenProfileOf(rules.options),
        );
        switch (directive.kind) {
          case _RawWidgetPairKind.openSub:
          case _RawWidgetPairKind.openSup:
            if (inlineHtmlDepth >= _maxRenderedInlineHtmlDepth) {
              _recordDroppedRawHtml();
              break;
            }
            rawPairCloseByOpen ??= _computeRawWidgetPairCloses(
              nodes,
              start,
              limit,
            );
            final int? closeIndex = rawPairCloseByOpen[i];
            if (closeIndex != null && closeIndex < limit) {
              if (i + 1 < closeIndex) {
                _writeWidgetInlineRange(
                  nodes,
                  offD,
                  lineD,
                  start: i + 1,
                  end: closeIndex,
                  rawPairCloseByOpen: rawPairCloseByOpen,
                  inlineHtmlDepth: inlineHtmlDepth + 1,
                  kbdDepth: kbdDepth,
                );
              } else {
                _recordDroppedRawHtml();
              }
              _countVisit();
              i = closeIndex;
            } else {
              _recordDroppedRawHtml();
            }
          case _RawWidgetPairKind.openAbbr:
            if (inlineHtmlDepth >= _maxRenderedInlineHtmlDepth) {
              _recordDroppedRawHtml();
              break;
            }
            rawPairCloseByOpen ??= _computeRawWidgetPairCloses(
              nodes,
              start,
              limit,
            );
            final int? closeIndex = rawPairCloseByOpen[i];
            if (closeIndex != null && closeIndex < limit) {
              if (i + 1 < closeIndex) {
                if (directive.hasNonEmptyTitle) {
                  _writeWidgetInlineRange(
                    nodes,
                    offD,
                    lineD,
                    start: i + 1,
                    end: closeIndex,
                    rawPairCloseByOpen: rawPairCloseByOpen,
                    inlineHtmlDepth: inlineHtmlDepth + 1,
                    kbdDepth: kbdDepth,
                  );
                } else {
                  _recordDroppedRawHtml();
                  _writeInlineRange(
                    nodes,
                    offD,
                    lineD,
                    start: i + 1,
                    end: closeIndex,
                    rawPairCloseByOpen: rawPairCloseByOpen,
                    inlineHtmlDepth: inlineHtmlDepth + 1,
                    kbdDepth: kbdDepth,
                  );
                  _recordDroppedRawHtml();
                }
              } else {
                _recordDroppedRawHtml();
              }
              _countVisit();
              i = closeIndex;
            } else {
              _recordDroppedRawHtml();
            }
          case _RawWidgetPairKind.closeSub:
          case _RawWidgetPairKind.closeSup:
          case _RawWidgetPairKind.closeAbbr:
          case _RawWidgetPairKind.none:
            _recordDroppedRawHtml();
        }
        continue;
      }
      _writeInline(
        node,
        offD,
        lineD,
        inlineHtmlDepth: inlineHtmlDepth,
        kbdDepth: kbdDepth,
      );
    }
  }

  void _writeInline(
    MarkdownInlineNode node,
    int offD,
    int lineD, {
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    _countVisit();
    switch (node) {
      case TextNode():
        final String text = (_afterLineBreak || _spaceBeforeDroppedHtml)
            ? _stripLeadingAsciiSpaceOrTab(node.text)
            : node.text;
        if (text.isNotEmpty) {
          _emitRun(text, node, offD, lineD);
          _afterLineBreak = false;
          _spaceBeforeDroppedHtml = false;
          _trailingAsciiWs = _endsWithAsciiSpaceOrTab(text);
        }
      case SoftBreakNode():
        if (rules.softBreakAsHardBreak) {
          _emitRun('\n', node, offD, lineD);
          _afterLineBreak = true;
          _spaceBeforeDroppedHtml = false;
          _trailingAsciiWs = false;
        } else if (!_afterLineBreak && !_spaceBeforeDroppedHtml) {
          _emitRun(' ', node, offD, lineD);
          _trailingAsciiWs = true;
        }
      case HardBreakNode():
      case InlineBreakNode():
        _emitRun('\n', node, offD, lineD);
        _afterLineBreak = true;
        _spaceBeforeDroppedHtml = false;
        _trailingAsciiWs = false;
      case CodeSpanNode():
        _emitRun(node.literal, node, offD, lineD);
        _clearInlineWsState();
      case EmphasisNode():
        _writeInlineRange(
          rawEmphasisChildren(node),
          offD,
          lineD,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
        );
      case StrongNode():
        _writeInlineRange(
          rawStrongChildren(node),
          offD,
          lineD,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
        );
      case StrikethroughNode():
        _writeInlineRange(
          rawStrikethroughChildren(node),
          offD,
          lineD,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
        );
      case HighlightNode():
        _writeInlineRange(
          rawHighlightChildren(node),
          offD,
          lineD,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
        );
      case SubscriptNode():
        if (inlineHtmlDepth >= _maxRenderedInlineHtmlDepth) {
          _writeInlineRange(
            rawSubscriptChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        } else {
          _writeWidgetInlineRange(
            rawSubscriptChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth + 1,
            kbdDepth: kbdDepth,
          );
        }
      case SuperscriptNode():
        if (inlineHtmlDepth >= _maxRenderedInlineHtmlDepth) {
          _writeInlineRange(
            rawSuperscriptChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        } else {
          _writeWidgetInlineRange(
            rawSuperscriptChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth + 1,
            kbdDepth: kbdDepth,
          );
        }
      case LinkNode():
        if (node.isAutolink) {
          final _RenderedTextAstBuilder inner = _RenderedTextAstBuilder(
            withSpans: false,
            rules: rules,
          ).._writeInlines(rawLinkChildren(node), offD, lineD);
          _emitRun(inner.text, node, offD, lineD);
          if (inner.text.isNotEmpty) {
            _afterLineBreak = false;
            _spaceBeforeDroppedHtml = false;
            _trailingAsciiWs = _endsWithAsciiSpaceOrTab(inner.text);
          }
        } else {
          _writeInlineRange(
            rawLinkChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        }
      case ImageNode():
        _emitRun(node.alt, node, offD, lineD);
        _clearInlineWsState();
      case PictureInlineNode():
        _emitRun(node.alt, node, offD, lineD);
        _clearInlineWsState();
      case MathInlineNode():
        _emitRun(node.latex, node, offD, lineD);
        _clearInlineWsState();
      case FootnoteRefNode():
        _emitRun('[${node.index}]', node, offD, lineD);
        _clearInlineWsState();
      case KbdInlineNode():
        if (kbdDepth >= _maxRenderedVisualKbdDepth) {
          _writeInlineRange(
            rawKbdChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth + 1,
          );
        } else {
          _writeWidgetInlineRange(
            rawKbdChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth + 1,
          );
        }
      case AbbrInlineNode():
        if (inlineHtmlDepth >= _maxRenderedInlineHtmlDepth) {
          _writeInlineRange(
            rawAbbrChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
        } else {
          _writeWidgetInlineRange(
            rawAbbrChildren(node),
            offD,
            lineD,
            inlineHtmlDepth: inlineHtmlDepth + 1,
            kbdDepth: kbdDepth,
          );
        }
      case AnchorInlineNode():
        _recordDroppedRawHtml();
        _writeInlineRange(
          rawAnchorChildren(node),
          offD,
          lineD,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
        );
      case RawHtmlInlineNode():
        _recordDroppedRawHtml();
    }
  }
}

const int _maxRenderedVisualKbdDepth = 2;
const int _maxRenderedInlineHtmlDepth = 32;

enum _RawWidgetPairKind {
  none,
  openSub,
  closeSub,
  openSup,
  closeSup,
  openAbbr,
  closeAbbr,
}

final class _RawWidgetPairDirective {
  const _RawWidgetPairDirective(this.kind, [this.hasNonEmptyTitle = false]);

  static const _RawWidgetPairDirective none = _RawWidgetPairDirective(
    _RawWidgetPairKind.none,
  );

  final _RawWidgetPairKind kind;
  final bool hasNonEmptyTitle;
}

_RawWidgetPairDirective _parseAbbrOpenWidgetDirective(
  String rawHtml,
  int start,
  int end,
  HtmlTokenProfile profile,
) {
  int i = start;
  String? title;
  bool selfClosing = false;

  while (i < end) {
    while (i < end && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
      i++;
    }
    if (i >= end) {
      break;
    }
    final int cu = rawHtml.codeUnitAt(i);
    if (cu == 0x2F) {
      if (i == end - 1) {
        selfClosing = true;
      }
      i++;
      continue;
    }
    final int attrNameStart = i;
    while (i < end) {
      final int c = rawHtml.codeUnitAt(i);
      if (isHtmlAsciiWhitespace(c) || c == 0x3D || c == 0x2F) {
        break;
      }
      i++;
    }
    if (i == attrNameStart) {
      i++;
      continue;
    }
    final String attrName = rawHtml.substring(attrNameStart, i).toLowerCase();
    while (i < end && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
      i++;
    }
    String rawVal = '';
    if (i < end && rawHtml.codeUnitAt(i) == 0x3D) {
      i++;
      while (i < end && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
        i++;
      }
      if (i < end) {
        final int q = rawHtml.codeUnitAt(i);
        if (q == 0x22 || q == 0x27) {
          i++;
          final int valStart = i;
          while (i < end && rawHtml.codeUnitAt(i) != q) {
            i++;
          }
          rawVal = rawHtml.substring(valStart, i);
          if (i < end && rawHtml.codeUnitAt(i) == q) {
            i++;
          }
        } else {
          final int valStart = i;
          while (i < end && !isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
            i++;
          }
          if (i == end && i > valStart && rawHtml.codeUnitAt(i - 1) == 0x2F) {
            rawVal = rawHtml.substring(valStart, i - 1);
            selfClosing = true;
          } else {
            rawVal = rawHtml.substring(valStart, i);
          }
        }
      }
    }
    if (attrName == 'title' && title == null) {
      title = decodeRawHtmlEntities(rawVal, profile, attribute: true).trim();
    }
  }

  if (selfClosing) {
    return _RawWidgetPairDirective.none;
  }
  return _RawWidgetPairDirective(
    _RawWidgetPairKind.openAbbr,
    title != null && title.isNotEmpty,
  );
}

_RawWidgetPairDirective _parseRawWidgetPairDirective(
  String rawHtml,
  HtmlTokenProfile profile,
) {
  final int len = rawHtml.length;
  if (len < 5 ||
      rawHtml.codeUnitAt(0) != 0x3C ||
      rawHtml.codeUnitAt(len - 1) != 0x3E) {
    return _RawWidgetPairDirective.none;
  }
  final bool isClosing = rawHtml.codeUnitAt(1) == 0x2F;
  final int nameStart = isClosing ? 2 : 1;
  int pos = nameStart;
  while (pos < len - 1) {
    final int cu = rawHtml.codeUnitAt(pos);
    if ((cu >= 0x41 && cu <= 0x5A) ||
        (cu >= 0x61 && cu <= 0x7A) ||
        (cu >= 0x30 && cu <= 0x39)) {
      pos++;
    } else {
      break;
    }
  }
  final int nameLen = pos - nameStart;
  if (nameLen != 3 && nameLen != 4) {
    return _RawWidgetPairDirective.none;
  }
  if (pos < len - 1) {
    final int afterCu = rawHtml.codeUnitAt(pos);
    if (!isHtmlAsciiWhitespace(afterCu) && (isClosing || afterCu != 0x2F)) {
      return _RawWidgetPairDirective.none;
    }
    if (isClosing) {
      int scan = pos;
      while (scan < len - 1) {
        if (!isHtmlAsciiWhitespace(rawHtml.codeUnitAt(scan))) {
          return _RawWidgetPairDirective.none;
        }
        scan++;
      }
    }
  }
  final String tag = rawHtml.substring(nameStart, pos).toLowerCase();
  final bool isSelfClosing = !isClosing && len >= 4 && rawHtml.endsWith('/>');
  switch (tag) {
    case 'sub':
      if (isClosing) {
        return const _RawWidgetPairDirective(_RawWidgetPairKind.closeSub);
      }
      return isSelfClosing
          ? _RawWidgetPairDirective.none
          : const _RawWidgetPairDirective(_RawWidgetPairKind.openSub);
    case 'sup':
      if (isClosing) {
        return const _RawWidgetPairDirective(_RawWidgetPairKind.closeSup);
      }
      return isSelfClosing
          ? _RawWidgetPairDirective.none
          : const _RawWidgetPairDirective(_RawWidgetPairKind.openSup);
    case 'abbr':
      if (isClosing) {
        return const _RawWidgetPairDirective(_RawWidgetPairKind.closeAbbr);
      }
      return _parseAbbrOpenWidgetDirective(rawHtml, pos, len - 1, profile);
    default:
      return _RawWidgetPairDirective.none;
  }
}

Map<int, int> _computeRawWidgetPairCloses(
  List<MarkdownInlineNode> nodes,
  int start,
  int limit,
) {
  final Map<int, int> closeByOpen = <int, int>{};
  final List<int> subStack = <int>[];
  final List<int> supStack = <int>[];
  final List<int> abbrStack = <int>[];

  for (int i = start; i < limit; i++) {
    final MarkdownInlineNode candidate = nodes[i];
    if (candidate is! RawHtmlInlineNode) {
      continue;
    }
    // Only the pairing kind is read here, which no profile changes.
    switch (_parseRawWidgetPairDirective(
      candidate.html,
      HtmlTokenProfile.legacy,
    ).kind) {
      case _RawWidgetPairKind.openSub:
        subStack.add(i);
      case _RawWidgetPairKind.closeSub:
        if (subStack.isNotEmpty) {
          closeByOpen[subStack.removeLast()] = i;
        }
      case _RawWidgetPairKind.openSup:
        supStack.add(i);
      case _RawWidgetPairKind.closeSup:
        if (supStack.isNotEmpty) {
          closeByOpen[supStack.removeLast()] = i;
        }
      case _RawWidgetPairKind.openAbbr:
        abbrStack.add(i);
      case _RawWidgetPairKind.closeAbbr:
        if (abbrStack.isNotEmpty) {
          closeByOpen[abbrStack.removeLast()] = i;
        }
      case _RawWidgetPairKind.none:
        break;
    }
  }
  return closeByOpen;
}

String _stripLeadingAsciiSpaceOrTab(String text) {
  final int len = text.length;
  int i = 0;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu != 0x20 && cu != 0x09) {
      break;
    }
    i++;
  }
  return i == 0 ? text : text.substring(i);
}

bool _endsWithAsciiSpaceOrTab(String text) {
  if (text.isEmpty) {
    return false;
  }
  final int cu = text.codeUnitAt(text.length - 1);
  return cu == 0x20 || cu == 0x09;
}
