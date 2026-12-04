import 'dart:async';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'html_block_parser.dart';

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
  /// literals, synthesized alert titles, back-link arrows, and structural
  /// separators. Its `span` is the node's parse-time span in document
  /// coordinates.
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
/// `O(nodes and text of the block's subtree)` and keeps nothing; the caller
/// owns its lifetime.
@immutable
final class MarkdownRenderedText {
  /// Creates a [MarkdownRenderedText].
  MarkdownRenderedText({
    required this.text,
    List<MarkdownRenderedSpan> spans = const <MarkdownRenderedSpan>[],
    this.blockSpan = SourceSpan.zero,
  }) : _spans = freezeList(spans),
       _block = null,
       _softBreakAsHardBreak = false;

  const MarkdownRenderedText._frozen({
    required this.text,
    required List<MarkdownRenderedSpan> spans,
    required this.blockSpan,
    MarkdownBlockNode? block,
    bool softBreakAsHardBreak = false,
  }) : _spans = spans,
       _block = block,
       _softBreakAsHardBreak = softBreakAsHardBreak;

  /// Rendered plain text of this block following [MarkdownTextStyle.rendered]
  /// semantics.
  final String text;

  /// Normalized [SourceSpan] of the block this rendered text was built for.
  final SourceSpan blockSpan;

  final List<MarkdownRenderedSpan> _spans;
  final MarkdownBlockNode? _block;
  final bool _softBreakAsHardBreak;

  /// Returns the block nodes whose rendered range contains [renderedOffset],
  /// outermost first, or an empty list when [renderedOffset] is outside
  /// `[0, text.length)`, falls on a separator that belongs to no block, or
  /// this instance was not built by `MarkdownDocument.renderedTextOf`.
  ///
  /// A match in a `<details>` summary yields a path ending at the details
  /// node; a match in its body yields a path that continues into the child
  /// block. The ranges are produced by one walk of the block's subtree per
  /// call, so [MarkdownDocument.renderedTextOf] itself records none.
  List<MarkdownBlockNode> blockPathAt(int renderedOffset) {
    final MarkdownBlockNode? block = _block;
    if (block == null || renderedOffset < 0 || renderedOffset >= text.length) {
      return const <MarkdownBlockNode>[];
    }
    final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
      withSpans: false,
      softBreakAsHardBreak: _softBreakAsHardBreak,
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

/// Package-internal rendered-style plain text of a document's top-level
/// [blocks] (`MarkdownDocument.toPlainText(style: MarkdownTextStyle.rendered)`):
/// each block's text from the rendered-text builder, joined by blank lines.
String renderDocumentPlainText(
  List<MarkdownBlockNode> blocks, {
  bool showFrontmatter = true,
  bool softBreakAsHardBreak = false,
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
    final String text = renderBlockPlainText(
      block,
      softBreakAsHardBreak: softBreakAsHardBreak,
    );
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
  bool softBreakAsHardBreak = false,
}) {
  final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
    withSpans: false,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  builder._writeBlock(block, 0, 0);
  return builder.text;
}

final Object _renderedTextVisitZoneKey = Object();

final class _RenderedTextVisits {
  int count = 0;
}

/// Runs [action] and returns its result paired with the number of AST nodes
/// the rendered-text builder visited inside [action]. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countRenderedTextNodeVisits<T>(T Function() action) {
  final _RenderedTextVisits counter = _RenderedTextVisits();
  final T result = runZoned<T>(
    action,
    zoneValues: <Object?, Object?>{_renderedTextVisitZoneKey: counter},
  );
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countVisit() {
  assert(() {
    final _RenderedTextVisits? counter =
        Zone.current[_renderedTextVisitZoneKey] as _RenderedTextVisits?;
    if (counter != null) {
      counter.count++;
    }
    return true;
  }());
}

/// Builds the [MarkdownRenderedText] of [block] in one walk of its subtree.
/// Inline nodes in the map carry document-coordinate spans.
MarkdownRenderedText buildRenderedText(
  MarkdownBlockNode block, {
  bool softBreakAsHardBreak = false,
}) {
  final _RenderedTextAstBuilder builder = _RenderedTextAstBuilder(
    withSpans: true,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  builder._writeBlock(block, 0, 0);
  return builder.finish(
    block.span,
    block: block,
    softBreakAsHardBreak: softBreakAsHardBreak,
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
    bool softBreakAsHardBreak = false,
    this.recordBlocks = false,
  }) : _softBreakAsHardBreak = softBreakAsHardBreak;

  final bool withSpans;

  /// Whether [_writeBlock] records each block's rendered range in
  /// [_blockRanges], pre-order.
  final bool recordBlocks;
  final List<_BlockRange> _blockRanges = <_BlockRange>[];
  final bool _softBreakAsHardBreak;
  final List<String> _chunks = <String>[];
  final List<MarkdownRenderedSpan> _spans = <MarkdownRenderedSpan>[];
  int _renderedLen = 0;

  String get text => _chunks.isEmpty ? '' : _chunks.join();

  MarkdownRenderedText finish(
    SourceSpan blockSpan, {
    MarkdownBlockNode? block,
    bool softBreakAsHardBreak = false,
  }) => MarkdownRenderedText._frozen(
    text: text,
    spans: freezeFreshList(_spans),
    blockSpan: blockSpan,
    block: block,
    softBreakAsHardBreak: softBreakAsHardBreak,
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

  void _writeBlockList(List<MarkdownBlockNode> children, int offD, int lineD) {
    bool emittedAny = false;
    for (int i = 0; i < children.length; i++) {
      final MarkdownBlockNode child = children[i];
      if (!emittedAny) {
        final int before = _renderedLen;
        _writeBlock(child, offD, lineD);
        if (_renderedLen > before) {
          emittedAny = true;
        }
      } else {
        _writeWithTentativeSep('\n\n', () => _writeBlock(child, offD, lineD));
      }
    }
  }

  void _writeTableRow(List<TableCellNode> cells, int offD, int lineD) {
    for (int c = 0; c < cells.length; c++) {
      if (c > 0) {
        _emitRun('\t');
      }
      final TableCellNode cell = cells[c];
      _writeInlines(
        rawTableCellInlines(cell),
        offD + rawTableCellChildOffsetDelta(cell),
        lineD + rawTableCellChildLineDelta(cell),
      );
    }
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
        final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(block);
        if (pre != null) {
          if (pre.blocks.isNotEmpty) {
            _writeBlockList(
              pre.blocks,
              offD + rawHtmlChildOffsetDelta(block),
              lineD + rawHtmlChildLineDelta(block),
            );
          } else if (pre.fallbackPlainText.isNotEmpty) {
            _emitRun(pre.fallbackPlainText);
          }
        } else {
          _emitRun(block.literal.trimRight());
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
        _writeTableRow(rawTableHeaders(block), nextOffD, nextLineD);
        final List<List<TableCellNode>> rows = rawTableRows(block);
        for (int r = 0; r < rows.length; r++) {
          _emitRun('\n');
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
        final int beforeBody = _renderedLen;
        _writeBlockList(rawFigureChildren(block), nextOffD, nextLineD);
        final bool hadBody = _renderedLen > beforeBody;
        final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
          block,
        );
        final String? cap = block.caption;
        if (capInlines.isNotEmpty || (cap != null && cap.isNotEmpty)) {
          void writeCaption() {
            if (capInlines.isNotEmpty) {
              _writeInlines(capInlines, nextOffD, nextLineD);
            } else {
              _emitRun(cap!);
            }
          }

          if (hadBody) {
            _writeWithTentativeSep('\n', writeCaption);
          } else {
            writeCaption();
          }
        }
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

  void _writeInlines(List<MarkdownInlineNode> nodes, int offD, int lineD) {
    for (int i = 0; i < nodes.length; i++) {
      _writeInline(nodes[i], offD, lineD);
    }
  }

  void _writeInline(MarkdownInlineNode node, int offD, int lineD) {
    _countVisit();
    switch (node) {
      case TextNode():
        _emitRun(node.text, node, offD, lineD);
      case SoftBreakNode():
        _emitRun(_softBreakAsHardBreak ? '\n' : ' ', node, offD, lineD);
      case HardBreakNode():
      case InlineBreakNode():
        _emitRun('\n', node, offD, lineD);
      case CodeSpanNode():
        _emitRun(node.literal, node, offD, lineD);
      case EmphasisNode():
        _writeInlines(rawEmphasisChildren(node), offD, lineD);
      case StrongNode():
        _writeInlines(rawStrongChildren(node), offD, lineD);
      case StrikethroughNode():
        _writeInlines(rawStrikethroughChildren(node), offD, lineD);
      case HighlightNode():
        _writeInlines(rawHighlightChildren(node), offD, lineD);
      case SubscriptNode():
        _writeInlines(rawSubscriptChildren(node), offD, lineD);
      case SuperscriptNode():
        _writeInlines(rawSuperscriptChildren(node), offD, lineD);
      case LinkNode():
        if (node.isAutolink) {
          final _RenderedTextAstBuilder inner = _RenderedTextAstBuilder(
            withSpans: false,
            softBreakAsHardBreak: _softBreakAsHardBreak,
          ).._writeInlines(rawLinkChildren(node), offD, lineD);
          _emitRun(inner.text, node, offD, lineD);
        } else {
          _writeInlines(rawLinkChildren(node), offD, lineD);
        }
      case ImageNode():
        _emitRun(node.alt, node, offD, lineD);
      case PictureInlineNode():
        _emitRun(node.alt, node, offD, lineD);
      case MathInlineNode():
        _emitRun(node.latex, node, offD, lineD);
      case FootnoteRefNode():
        _emitRun('[${node.index}]', node, offD, lineD);
      case KbdInlineNode():
        _writeInlines(rawKbdChildren(node), offD, lineD);
      case AbbrInlineNode():
        _writeInlines(rawAbbrChildren(node), offD, lineD);
      case AnchorInlineNode():
        _writeInlines(rawAnchorChildren(node), offD, lineD);
      case RawHtmlInlineNode():
        break;
    }
  }
}
