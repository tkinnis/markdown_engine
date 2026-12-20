// Which images float, to which side, and which blocks host them.
import 'package:meta/meta.dart';

import 'ast.dart';
import 'debug_counters.dart';
import 'document.dart' show MarkdownDocument, rawDocumentBlocks;
import 'html_block_parser.dart' show ResolvedHtmlFragment, htmlImgAlignOf;
import 'options.dart' show MarkdownOptions;

/// The edge of its column an image floats to.
enum MarkdownFloatSide {
  /// The image floats to the left edge, and what follows wraps on its right.
  left,

  /// The image floats to the right edge, and what follows wraps on its left.
  right,
}

/// The side an image whose `align` attribute is [align] floats to, or `null`
/// when it does not float.
///
/// This is the one answer to whether an image floats: it floats when
/// [htmlImgAlignOf] reads [align] as `left` or `right`, in any ASCII case.
MarkdownFloatSide? floatSideOf(String? align) =>
    switch (htmlImgAlignOf(align)) {
      'left' => MarkdownFloatSide.left,
      'right' => MarkdownFloatSide.right,
      _ => null,
    };

final DebugCounterSlot<DebugStepCount> _floatHostBlockWalks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of uncached
/// block nodes walked by [floatCountOf] and table cells walked by
/// [tableCellFloatCountOf] inside [action]. Counted in debug builds only.
@visibleForTesting
(T, int) countFloatHostBlockWalks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _floatHostBlockWalks.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countFloatHostBlockWalk() {
  assert(() {
    _floatHostBlockWalks.current?.count++;
    return true;
  }());
}

final class _CachedFloatCount {
  const _CachedFloatCount(this.options, this.count);

  final MarkdownOptions options;
  final int count;
}

final Expando<_CachedFloatCount> _floatCountCache = Expando<_CachedFloatCount>(
  'floatCountOf',
);

final Expando<List<int>> _documentFloatHostsCache = Expando<List<int>>(
  'floatHostIndicesOf',
);

_CachedFloatCount? _readFloatCount(Object key) {
  try {
    return _floatCountCache[key];
  } on ArgumentError {
    return null;
  }
}

void _writeFloatCount(Object key, _CachedFloatCount value) {
  try {
    _floatCountCache[key] = value;
  } on ArgumentError {
    // Compile-time const block instances cannot host Expando values on all
    // Dart runtimes; skip caching gracefully.
  }
}

List<int>? _readDocumentFloatHosts(MarkdownDocument document) {
  try {
    return _documentFloatHostsCache[document];
  } on ArgumentError {
    return null;
  }
}

void _writeDocumentFloatHosts(MarkdownDocument document, List<int> value) {
  try {
    _documentFloatHostsCache[document] = value;
  } on ArgumentError {
    // Compile-time const MarkdownDocument instances cannot host Expando values
    // on all Dart runtimes; skip caching gracefully.
  }
}

/// Number of floated [ImageNode] and [PictureInlineNode] elements hosted by
/// [block] at any depth under its effective options (the block's own parse
/// options for a parsed [HtmlBlockNode], or [fallbackOptions] otherwise),
/// excluding table cells (which contain their own floats and never project
/// floats into outer sibling blocks).
///
/// Returns `0` without walking or touching any cache when the effective
/// options have `resolveHtml` set to `false` or [block] is a kind that cannot
/// host an outer float ([FrontmatterNode], [CodeBlockNode],
/// [ThematicBreakNode], [MathBlockNode], or [TableNode]). Cached per
/// `block.contentIdentity` together with the effective options so blocks
/// reused across incremental parses and streaming snapshots are walked once.
int floatCountOf(
  MarkdownBlockNode block, {
  required MarkdownOptions fallbackOptions,
}) {
  final MarkdownOptions eff = block is HtmlBlockNode
      ? htmlBlockResolutionOptions(block, fallbackOptions)
      : fallbackOptions;
  if (!eff.resolveHtml ||
      block is FrontmatterNode ||
      block is CodeBlockNode ||
      block is ThematicBreakNode ||
      block is MathBlockNode ||
      block is TableNode) {
    return 0;
  }
  final Object identity = block.contentIdentity;
  final _CachedFloatCount? cached = _readFloatCount(identity);
  if (cached != null &&
      (identical(cached.options, eff) || cached.options == eff)) {
    return cached.count;
  }
  _countFloatHostBlockWalk();
  final int count = switch (block) {
    FrontmatterNode() ||
    CodeBlockNode() ||
    ThematicBreakNode() ||
    MathBlockNode() ||
    TableNode() => 0,
    ParagraphNode() => _countInlineFloats(rawParagraphInlines(block)),
    HeadingNode() => _countInlineFloats(rawHeadingInlines(block)),
    HtmlBlockNode() => _countHtmlBlockFloats(block, eff),
    BlockQuoteNode() => _sumBlockFloats(rawBlockQuoteChildren(block), eff),
    AlertNode() => _sumBlockFloats(rawAlertChildren(block), eff),
    ListNode() => _sumBlockFloats(rawListItems(block), eff),
    ListItemNode() => _sumBlockFloats(rawListItemChildren(block), eff),
    DetailsBlockNode() =>
      _countInlineFloats(rawDetailsSummaryInlines(block)) +
          _sumBlockFloats(rawDetailsChildren(block), eff),
    AlignedBlockNode() => _sumBlockFloats(rawAlignedChildren(block), eff),
    FigureBlockNode() =>
      _countInlineFloats(rawFigureCaptionInlines(block)) +
          _sumBlockFloats(rawFigureChildren(block), eff),
    DefinitionListNode() => _countDefinitionListFloats(block, eff),
    FootnoteDefinitionNode() => _sumBlockFloats(
      rawFootnoteDefChildren(block),
      eff,
    ),
    FootnoteSectionNode() => _sumBlockFloats(
      rawFootnoteSectionDefs(block),
      eff,
    ),
  };
  _writeFloatCount(identity, _CachedFloatCount(eff, count));
  return count;
}

final Expando<_CachedFloatCount> _cellFloatCountCache =
    Expando<_CachedFloatCount>('tableCellFloatCountOf');

/// Number of floated [ImageNode] and [PictureInlineNode] elements a table
/// [cell]'s own content holds, at any depth, under [fallbackOptions]: those
/// of its blocks when it holds blocks, otherwise those of its inline
/// children, counted by the same walks as [floatCountOf].
///
/// A table cell contains its floats, so this count tells whether the cell
/// lays its content out as a flow of its own; [floatCountOf] keeps answering
/// `0` for the [TableNode] that holds it.
///
/// Returns `0` without walking or touching any cache when [fallbackOptions]
/// has `resolveHtml` set to `false`, or when the cell holds nothing. Cached
/// per cell content together with the options, so a cell moved by an
/// incremental parse is walked once.
int tableCellFloatCountOf(
  TableCellNode cell, {
  required MarkdownOptions fallbackOptions,
}) {
  if (!fallbackOptions.resolveHtml) {
    return 0;
  }
  final List<MarkdownBlockNode> blocks = rawTableCellBlocks(cell);
  final List<MarkdownInlineNode> inlines = rawTableCellInlines(cell);
  if (blocks.isEmpty && inlines.isEmpty) {
    return 0;
  }
  final Object content = blocks.isNotEmpty ? blocks : inlines;
  _CachedFloatCount? cached;
  try {
    cached = _cellFloatCountCache[content];
  } on ArgumentError {
    cached = null;
  }
  if (cached != null &&
      (identical(cached.options, fallbackOptions) ||
          cached.options == fallbackOptions)) {
    return cached.count;
  }
  _countFloatHostBlockWalk();
  final int count = blocks.isNotEmpty
      ? _sumBlockFloats(blocks, fallbackOptions)
      : _countInlineFloats(inlines);
  try {
    _cellFloatCountCache[content] = _CachedFloatCount(fallbackOptions, count);
  } on ArgumentError {
    // A compile-time const list cannot host Expando values on all Dart
    // runtimes; skip caching gracefully.
  }
  return count;
}

int _sumBlockFloats(
  List<MarkdownBlockNode> blocks,
  MarkdownOptions fallbackOptions,
) {
  int sum = 0;
  for (int i = 0; i < blocks.length; i++) {
    sum += floatCountOf(blocks[i], fallbackOptions: fallbackOptions);
  }
  return sum;
}

int _countDefinitionListFloats(
  DefinitionListNode block,
  MarkdownOptions fallbackOptions,
) {
  int sum = 0;
  final List<DefinitionGroup> groups = rawDefinitionGroups(block);
  for (int i = 0; i < groups.length; i++) {
    final DefinitionGroup group = groups[i];
    sum += _countInlineFloats(rawDefinitionTerm(group));
    final List<List<MarkdownBlockNode>> bodies = rawDefinitionBodies(group);
    for (int j = 0; j < bodies.length; j++) {
      sum += _sumBlockFloats(bodies[j], fallbackOptions);
    }
  }
  return sum;
}

int _countHtmlBlockFloats(HtmlBlockNode block, MarkdownOptions eff) {
  final ResolvedHtmlFragment fragment =
      rawPreResolvedHtmlFragment(block) ??
      peekHtmlBlockFragment(block, eff) ??
      resolveHtmlBlockFragmentTransient(block, options: eff, trackSpans: false);
  return _sumBlockFloats(fragment.blocks, eff);
}

int _countInlineFloats(List<MarkdownInlineNode> nodes) {
  int sum = 0;
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    sum += switch (node) {
      ImageNode() => floatSideOf(node.align) != null ? 1 : 0,
      PictureInlineNode() => floatSideOf(node.align) != null ? 1 : 0,
      EmphasisNode() => _countInlineFloats(rawEmphasisChildren(node)),
      StrongNode() => _countInlineFloats(rawStrongChildren(node)),
      StrikethroughNode() => _countInlineFloats(rawStrikethroughChildren(node)),
      HighlightNode() => _countInlineFloats(rawHighlightChildren(node)),
      SubscriptNode() => _countInlineFloats(rawSubscriptChildren(node)),
      SuperscriptNode() => _countInlineFloats(rawSuperscriptChildren(node)),
      LinkNode() => _countInlineFloats(rawLinkChildren(node)),
      KbdInlineNode() => _countInlineFloats(rawKbdChildren(node)),
      AbbrInlineNode() => _countInlineFloats(rawAbbrChildren(node)),
      AnchorInlineNode() => _countInlineFloats(rawAnchorChildren(node)),
      TextNode() ||
      SoftBreakNode() ||
      HardBreakNode() ||
      InlineBreakNode() ||
      CodeSpanNode() ||
      MathInlineNode() ||
      FootnoteRefNode() ||
      RawHtmlInlineNode() => 0,
    };
  }
  return sum;
}

/// Ascending top-level block indices of [document] whose block hosts at least
/// one floated image.
///
/// Returns a shared empty list without touching any cache or iterating
/// `document.blocks` when `document.options.resolveHtml` is `false`. Cached per
/// [document] instance so repeated queries do no work.
List<int> floatHostIndicesOf(MarkdownDocument document) {
  final MarkdownOptions options = document.options;
  if (!options.resolveHtml) {
    return const <int>[];
  }
  final List<int>? cached = _readDocumentFloatHosts(document);
  if (cached != null) {
    return cached;
  }
  final List<MarkdownBlockNode> blocks = rawDocumentBlocks(document);
  List<int>? indices;
  for (int i = 0; i < blocks.length; i++) {
    if (floatCountOf(blocks[i], fallbackOptions: options) > 0) {
      (indices ??= <int>[]).add(i);
    }
  }
  final List<int> result = indices == null
      ? const <int>[]
      : List<int>.unmodifiable(indices);
  _writeDocumentFloatHosts(document, result);
  return result;
}

/// Whether [document] contains any top-level block hosting a floated image.
bool hasFloatHosts(MarkdownDocument document) =>
    floatHostIndicesOf(document).isNotEmpty;
