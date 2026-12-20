/// The document stream under `MarkdownOptions.resolveHtml`: the fold of the
/// Markdown layer (the top-level blocks the block parser and the inline
/// resolver produce) into the fold layer, through one HTML5 tree builder fed
/// the parse form cmark-gfm writes for those blocks.
library;

import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'debug_counters.dart';
import 'html_block_parser.dart';
import 'list_nesting.dart' show ListAncestry;
import 'options.dart';
import 'security.dart' show githubSurfaceFacts;

/// One run of the document stream: a maximal stretch of blocks of the
/// Markdown layer between the stream leaving base and returning to it, the
/// child list it maps in (its home), and the fold-layer nodes its tree maps
/// to there.
@immutable
final class HtmlFoldRun {
  /// Creates the record of a run.
  const HtmlFoldRun({
    required this.homePath,
    required this.foldHomePath,
    required this.markdownStart,
    required this.markdownEnd,
    required this.foldStart,
    required this.foldEnd,
    required this.tree,
    required this.restOmitted,
  });

  /// The path of the run's home in the Markdown layer: empty when the home
  /// is the top-level list, otherwise the top-level index of the block that
  /// holds it, then the index of each container below it down to the home
  /// container (an item's index in its list, a child's index in an item,
  /// block quote or alert, a definition's index in the footnote section).
  /// The home is the child list of the deepest Markdown container that
  /// holds the run's start and is intact; a list or the footnote section is
  /// never a home, since their child lists hold items or definitions.
  final List<int> homePath;

  /// The path of the same home in the fold layer, by the same steps.
  final List<int> foldHomePath;

  /// The run's range of the home's child list in the Markdown layer,
  /// [markdownStart] inclusive and [markdownEnd] exclusive.
  final int markdownStart;
  final int markdownEnd;

  /// The range of the home's child list in the fold layer the run maps to,
  /// [foldStart] inclusive and [foldEnd] exclusive.
  final int foldStart;
  final int foldEnd;

  /// The run's tree, the tree its fold-layer nodes were mapped from.
  final HtmlTree tree;

  /// Whether a budget stopped the run's conversion, so its last fold-layer
  /// node records the rest.
  final bool restOmitted;
}

/// The tree a run of the document stream maps from, with the element whose
/// children its fold-layer nodes map from: what the HTML export writes a
/// run from.
@immutable
final class HtmlFoldRunTree {
  /// Creates the record of a run's tree and its home element.
  const HtmlFoldRunTree(this.tree, this.home);

  /// The run's tree.
  final HtmlTree tree;

  /// The root of [tree], or the element of the run's home container.
  final HtmlElement home;
}

/// The runs of one fold of the document stream, in document order.
@immutable
final class HtmlRunIndex {
  const HtmlRunIndex._(this.runs, {this.convertsHeadings = false});

  /// The index of a fold that found no run: its fold layer is the Markdown
  /// layer itself.
  static const HtmlRunIndex empty = HtmlRunIndex._(<HtmlFoldRun>[]);

  /// The runs, in document order.
  final List<HtmlFoldRun> runs;

  /// Whether the fold found no run.
  bool get isEmpty => runs.isEmpty;

  /// Whether a run converted a heading element of its tree to a
  /// [HeadingNode]: a heading no resolution of the Markdown layer gave its
  /// slug in the fold layer's order, so the fold layer's heading slugs are
  /// recomputed in that order.
  final bool convertsHeadings;

  /// This index for the fold of a list that [count] blocks, outside every
  /// run and the same in both layers, come before at the top level.
  HtmlRunIndex shiftTopLevel(int count) {
    if (count == 0 || runs.isEmpty) {
      return this;
    }
    List<int> shiftPath(List<int> path) =>
        List<int>.unmodifiable(<int>[path[0] + count, ...path.skip(1)]);
    return HtmlRunIndex._(
      convertsHeadings: convertsHeadings,
      List<HtmlFoldRun>.unmodifiable(<HtmlFoldRun>[
        for (final HtmlFoldRun run in runs)
          run.homePath.isEmpty
              ? HtmlFoldRun(
                  homePath: run.homePath,
                  foldHomePath: run.foldHomePath,
                  markdownStart: run.markdownStart + count,
                  markdownEnd: run.markdownEnd + count,
                  foldStart: run.foldStart + count,
                  foldEnd: run.foldEnd + count,
                  tree: run.tree,
                  restOmitted: run.restOmitted,
                )
              : HtmlFoldRun(
                  homePath: shiftPath(run.homePath),
                  foldHomePath: shiftPath(run.foldHomePath),
                  markdownStart: run.markdownStart,
                  markdownEnd: run.markdownEnd,
                  foldStart: run.foldStart,
                  foldEnd: run.foldEnd,
                  tree: run.tree,
                  restOmitted: run.restOmitted,
                ),
      ]),
    );
  }
}

/// The blocks one open block split into when the inline resolver paired
/// its raw tags alone ([recordFoldSplitGroup]), keyed on the first of them.
final Expando<({int size, MarkdownBlockNode feed})> _foldSplitGroups =
    Expando<({int size, MarkdownBlockNode feed})>('fold split groups');

/// Package-internal: records that [blocks], consecutive in their child list,
/// are the fragments one open block split into when its raw tags were
/// paired with the block alone, and [feed], a node of the block's kind over
/// its span whose inline content is the block's as the inline parser made
/// it, raw tags as written. The fold feeds [feed] once for the fragments,
/// and keeps the fragments when the stream is at base on both sides of
/// them.
void recordFoldSplitGroup(
  List<MarkdownBlockNode> blocks,
  MarkdownBlockNode feed,
) {
  _foldSplitGroups[blocks[0]] = (size: blocks.length, feed: feed);
}

/// Whether [block] holds raw HTML: an HTML block, or an open block, at any
/// depth. The document stream's fold reads it for blocks no parser bit
/// covers: a stream's tail, and the footnote section.
bool blockHoldsRawHtml(MarkdownBlockNode block) => switch (block) {
  HtmlBlockNode() => true,
  ParagraphNode() || HeadingNode() || TableNode() =>
    _foldSplitGroups[block] != null || _HtmlFoldWalk._isOpenBlock(block),
  ListNode() => block.items.any(
    (ListItemNode item) => item.children.any(blockHoldsRawHtml),
  ),
  ListItemNode() => block.children.any(blockHoldsRawHtml),
  BlockQuoteNode() => block.children.any(blockHoldsRawHtml),
  AlertNode() => block.children.any(blockHoldsRawHtml),
  FootnoteSectionNode() => block.definitions.any(blockHoldsRawHtml),
  FootnoteDefinitionNode() => block.children.any(blockHoldsRawHtml),
  _ => false,
};

/// For each top-level node of a fold layer [foldLength] long whose runs
/// [runIndex] lists, the index of the Markdown-layer block it is when it
/// lies outside every run (the two layers share that node), or -1 for a
/// node a run mapped or a container rebuilt around a run inside it.
Int32List foldTopLevelOrigins(HtmlRunIndex runIndex, int foldLength) {
  final Int32List out = Int32List(foldLength);
  final Set<int> rebuilt = <int>{
    for (final HtmlFoldRun run in runIndex.runs)
      if (run.foldHomePath.isNotEmpty) run.foldHomePath[0],
  };
  final List<HtmlFoldRun> top = <HtmlFoldRun>[
    for (final HtmlFoldRun run in runIndex.runs)
      if (run.homePath.isEmpty) run,
  ];
  int next = 0;
  int m = 0;
  for (int k = 0; k < foldLength;) {
    if (next < top.length && top[next].foldStart == k) {
      final HtmlFoldRun run = top[next++];
      for (; k < run.foldEnd; k++) {
        out[k] = -1;
      }
      m = run.markdownEnd;
      continue;
    }
    out[k] = rebuilt.contains(k) ? -1 : m;
    m++;
    k++;
  }
  return out;
}

/// [footnotes], a document's footnote definitions, with the definition
/// that the footnote section of [blocks] holds for a label in place of each
/// cited one of that label; [footnotes] itself when the section holds the
/// same definitions or [blocks] holds none.
///
/// A run that takes the section in, or wraps it, rebuilds its definitions
/// with the run's context, so the definitions of the fold layer's section
/// are a document's cited footnotes, and those of the Markdown layer's
/// section are the ones the resolver carries into a fallback parse.
List<FootnoteDefinitionNode> footnotesOfSectionIn(
  List<FootnoteDefinitionNode> footnotes,
  List<MarkdownBlockNode> blocks,
) {
  final FootnoteSectionNode? section = footnoteSectionOf(blocks)?.section;
  if (section == null) {
    return footnotes;
  }
  final List<FootnoteDefinitionNode> cited = section.definitions;
  List<FootnoteDefinitionNode>? out;
  for (int i = 0; i < footnotes.length; i++) {
    final FootnoteDefinitionNode def = footnotes[i];
    for (final FootnoteDefinitionNode held in cited) {
      if (held.label == def.label) {
        if (!identical(held, def)) {
          (out ??= List<FootnoteDefinitionNode>.of(footnotes))[i] = held;
        }
        break;
      }
    }
  }
  return out == null ? footnotes : freezeFreshList(out);
}

/// [markdownLayer] with each node of [foldBlocks] that lies outside every
/// run of [runIndex] written in at its Markdown-layer index, so the two
/// layers keep sharing those nodes after the fold layer's ids were
/// reconciled; [markdownLayer] itself when [runIndex] is empty (the layers
/// are one list) or nothing changed.
List<MarkdownBlockNode> writeBackFoldBlocks(
  List<MarkdownBlockNode> markdownLayer,
  HtmlRunIndex runIndex,
  List<MarkdownBlockNode> foldBlocks,
) {
  if (runIndex.isEmpty) {
    return markdownLayer;
  }
  final Int32List origins = foldTopLevelOrigins(runIndex, foldBlocks.length);
  List<MarkdownBlockNode>? out;
  for (int k = 0; k < origins.length; k++) {
    final int m = origins[k];
    if (m < 0 || m >= markdownLayer.length) {
      continue;
    }
    final MarkdownBlockNode node = foldBlocks[k];
    if (!identical(markdownLayer[m], node)) {
      (out ??= List<MarkdownBlockNode>.of(markdownLayer))[m] = node;
    }
  }
  return out == null ? markdownLayer : freezeFreshList(out);
}

final DebugCounterSlot<DebugStepCount> _foldWalkedBlocks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of
/// top-level blocks of the Markdown layer the fold walked inside [action]:
/// the blocks that hold raw HTML met at base, and every block of a run.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countFoldWalkedBlocks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldWalkedBlocks.run(counter, action);
  return (result, counter.count);
}

/// Folds [markdownLayer], the top-level blocks of [source] as the block
/// parser and the inline resolver produce them under [options], into the
/// fold layer, and answers it with the index of its runs.
///
/// The walk goes through the Markdown layer in document order; the
/// footnote section, which the block parser puts last, comes after the
/// main body, as cmark-gfm writes it, so an element left open takes the
/// section in. The stream starts at base: the open elements are exactly
/// the Markdown containers the walk holds open, no active formatting entry
/// is open or waits to be reconstructed, and no anonymous inline content
/// waits for a block to end it. At base:
///
/// - a top-level block whose [holdsRawHtml] bit is clear is not walked;
/// - a closed block or a container tag is not fed;
/// - an HTML block or an open block (a paragraph, heading or GFM table whose
///   inline content holds raw tags) is fed with the builder seeded with the
///   Markdown containers open around it, and when the stream is at base
///   again after it with the block's structure intact, the block maps back
///   to its own node.
///
/// Otherwise a run starts. Every block after it is fed, a closed block as
/// one atomic element token where [HtmlTreeBuilder.canFeedAtomically]
/// allows it and as its full parse form otherwise (always the full parse
/// form when [atomicFeeding] is off), each container's start and end tag
/// as the walk enters and leaves it. The run ends at the first block
/// boundary (after a block, or after a container's end tag) where the
/// stream is at base again, the walk holds open no container the run
/// entered, and the run's home is a container the walk still holds open or
/// the one whose end tag it just fed; or where the document ends.
///
/// The home is the child list of the deepest Markdown container that holds
/// the run's start and is intact: a container the walk still holds open at
/// the run's end (at base, its element is open), or the one whose end tag
/// the run fed last, when that end tag closed exactly its own element and
/// nothing closed it earlier ([HtmlTreeBuilder.feedMarkdownContainerEnd]).
/// A list or the footnote section is never a home, its child list holding
/// items or definitions, and neither is a container with ten lists of one
/// kind around its content, where GitHub's list nesting moves items out of
/// it; the home is then the child list of the container around it. The
/// run's tree maps at its home ([convertFoldRunTree]): each container
/// inside it whose element the tree holds maps back to its own kind and
/// block id, rebuilt from the tree, and the containers on the path to the
/// home keep their nodes' fields with that one child list changed.
///
/// Link-reference, abbreviation and footnote definitions are no blocks of
/// the Markdown layer, so they feed nothing. [nextId] gives the id of each
/// node a run adds. With no run, the fold layer is [markdownLayer] itself
/// and the index is [HtmlRunIndex.empty].
///
/// [source] is the normalized source the blocks' spans index; a caller
/// that holds it in pieces passes [sourceOf] instead, which the fold calls
/// once, when a run first needs it.
({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) foldMarkdownLayer(
  List<MarkdownBlockNode> markdownLayer, {
  required MarkdownOptions options,
  String? source,
  String Function()? sourceOf,
  required bool Function(int index) holdsRawHtml,
  required String Function() nextId,
  bool controlFree = false,
  bool mapRuns = true,
  @visibleForTesting bool atomicFeeding = true,
}) => _HtmlFoldWalk(
  markdownLayer,
  options: options,
  sourceOf: source != null ? () => source : sourceOf!,
  holdsRawHtml: holdsRawHtml,
  nextId: nextId,
  controlFree: controlFree,
  mapRuns: mapRuns,
  atomicFeeding: atomicFeeding,
).fold();

/// A Markdown container the walk holds open, the index of its child the
/// walk is at, and, once a run left it, whether it is intact.
final class _OpenContainer {
  _OpenContainer(this.block, this.runsBefore);

  final MarkdownBlockNode block;
  int childIndex = 0;

  /// How many runs had ended when the walk entered it: the runs after
  /// those, while it is open, are runs inside it.
  final int runsBefore;

  /// Whether the end tag a run fed for it closed exactly its own element,
  /// with nothing closing that element earlier.
  bool intact = false;
}

/// A run the walk ended: its home, its range of the home's child list in
/// the Markdown layer, and its nodes.
typedef _EndedRun = ({
  List<int> homePath,
  int start,
  int end,
  List<MarkdownBlockNode> nodes,
  HtmlTree tree,
  bool restOmitted,
});

/// One fold of a Markdown layer.
final class _HtmlFoldWalk {
  _HtmlFoldWalk(
    this.layer, {
    required this.options,
    required String Function() sourceOf,
    required this.holdsRawHtml,
    required this.nextId,
    required this.controlFree,
    required this.mapRuns,
    required this.atomicFeeding,
  }) : feedsFinalNewline = githubSurfaceFacts(
         options.githubSurface,
       ).feedsFinalNewline,
       _sourceOf = sourceOf;

  final List<MarkdownBlockNode> layer;
  final MarkdownOptions options;
  final String Function() _sourceOf;

  /// The normalized source, read when a run first needs it. The block
  /// parser reads a last line with no line feed as if it had one, and the
  /// blocks' spans count it, so the source here ends with one.
  late final String source = () {
    final String text = _sourceOf();
    return text.endsWith('\n') ? text : '$text\n';
  }();
  final bool Function(int index) holdsRawHtml;
  final String Function() nextId;
  final bool controlFree;
  final bool atomicFeeding;

  /// Whether each run's tree is mapped to fold-layer nodes; without it the
  /// walk finds the runs alone, each mapped to no node, and reads no
  /// source.
  final bool mapRuns;

  /// Whether cmark-gfm's line feed after the last block reaches the HTML
  /// stage on the surface the options name.
  final bool feedsFinalNewline;

  /// The run's builder while one is placed.
  HtmlTreeBuilder? _builder;

  /// Whether the walk is inside a run, past the block that started it.
  bool _running = false;

  /// The Markdown containers the walk held open when the running run
  /// started, outermost first.
  List<_OpenContainer> _seed = const <_OpenContainer>[];

  /// Where the running run started: the top-level index, then each seeded
  /// container's child index at that point.
  List<int> _startPath = const <int>[];

  /// How many of the seeded containers the walk still holds open: the walk
  /// holds open no container the run entered while it holds exactly these.
  int _floor = 0;

  /// The container whose end tag was the last thing the run fed, or `null`.
  _OpenContainer? _lastExited;

  /// The HTML blocks the running run fed.
  final List<HtmlBlockNode> _runHtmlBlocks = <HtmlBlockNode>[];

  /// The Markdown containers the walk holds open, outermost first.
  final List<_OpenContainer> _open = <_OpenContainer>[];

  /// The index of the last top-level block that writes anything: the one
  /// after which the surface may leave out the line feed.
  int _lastFed = -1;

  /// The top-level index of the block the walk is in.
  int _top = 0;

  final List<_EndedRun> _runs = <_EndedRun>[];

  /// Whether a run's conversion bound a heading element of its tree.
  bool _convertsHeadings = false;

  List<int>? _lineStarts;

  ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) fold() {
    final int count = layer.length;
    assert(() {
      for (int i = 0; i < count - 1; i++) {
        if (layer[i] is FootnoteSectionNode) {
          return false;
        }
      }
      return true;
    }(), 'the block parser puts the footnote section last');
    for (int i = count - 1; i >= 0; i--) {
      if (!_writesNothing(layer[i])) {
        _lastFed = i;
        break;
      }
    }
    for (int i = 0; i < count; i = _top + 1) {
      _top = i;
      if (!_running && !holdsRawHtml(i)) {
        continue;
      }
      assert(() {
        _foldWalkedBlocks.current?.count++;
        return true;
      }());
      final int last = i + _groupSize(layer[i]) - 1;
      _walk(layer[i], trailingNewline: last != _lastFed || feedsFinalNewline);
    }
    if (_running) {
      _endRun(atDocumentEnd: true);
    }
    return _assemble();
  }

  static bool _writesNothing(MarkdownBlockNode block) =>
      block is FrontmatterNode ||
      (block is HtmlBlockNode && block.literal.isEmpty);

  /// Walks [block] and what it holds, feeding it while a run is running.
  void _walk(
    MarkdownBlockNode block, {
    required bool trailingNewline,
    bool tightParagraph = false,
  }) {
    switch (block) {
      case ListNode():
        _enter(block);
        final List<ListItemNode> items = block.items;
        for (int k = 0; k < items.length; k++) {
          _open.last.childIndex = k;
          _walkItem(items[k], tight: block.isItemTight(k));
        }
        _exit(block, trailingNewline: trailingNewline);
      case BlockQuoteNode() || AlertNode():
        _enter(block);
        final List<MarkdownBlockNode> children = block is AlertNode
            ? block.children
            : (block as BlockQuoteNode).children;
        for (int k = 0; k < children.length; k = _open.last.childIndex + 1) {
          _open.last.childIndex = k;
          _walk(children[k], trailingNewline: true);
        }
        _exit(block, trailingNewline: trailingNewline);
      case FootnoteSectionNode():
        _enter(block);
        final List<FootnoteDefinitionNode> definitions = block.definitions;
        for (int k = 0; k < definitions.length; k++) {
          _open.last.childIndex = k;
          final FootnoteDefinitionNode definition = definitions[k];
          _enter(definition);
          final List<MarkdownBlockNode> children = definition.children;
          for (int c = 0; c < children.length; c = _open.last.childIndex + 1) {
            _open.last.childIndex = c;
            _walk(children[c], trailingNewline: true);
          }
          _exit(definition, trailingNewline: true);
        }
        _exit(block, trailingNewline: trailingNewline);
      default:
        _leaf(
          block,
          trailingNewline: trailingNewline,
          tightParagraph: tightParagraph,
        );
    }
  }

  /// Walks [item], an item of a list whose items are [tight] or loose.
  void _walkItem(ListItemNode item, {required bool tight}) {
    final List<MarkdownBlockNode> children = item.children;
    _enter(
      item,
      bareStart: children.isEmpty || (tight && children.first is ParagraphNode),
    );
    for (int c = 0; c < children.length; c = _open.last.childIndex + 1) {
      _open.last.childIndex = c;
      final MarkdownBlockNode child = children[c];
      final bool tightParagraph = tight && child is ParagraphNode;
      final int last = c + _groupSize(child) - 1;
      _walk(
        child,
        tightParagraph: tightParagraph,
        // A tight item writes its last paragraph's inline content up to its
        // end tag.
        trailingNewline: !tightParagraph || last < children.length - 1,
      );
    }
    _exit(item, trailingNewline: true);
  }

  void _enter(MarkdownBlockNode container, {bool bareStart = false}) {
    if (_running) {
      _builder!.feedMarkdownContainerStart(container, bareStart: bareStart);
      _lastExited = null;
    }
    _open.add(_OpenContainer(container, _runs.length));
  }

  void _exit(MarkdownBlockNode container, {required bool trailingNewline}) {
    final _OpenContainer left = _open.removeLast();
    if (!_running) {
      return;
    }
    left.intact = _builder!.feedMarkdownContainerEnd(
      container,
      trailingNewline: trailingNewline,
    );
    if (_open.length < _floor) {
      _floor = _open.length;
    }
    _lastExited = left;
    _atBoundary();
  }

  /// How many blocks of its child list [block] stands for with the blocks
  /// after it: the fragments of one open block the inline resolver split
  /// ([recordFoldSplitGroup]), or 1.
  static int _groupSize(MarkdownBlockNode block) =>
      _foldSplitGroups[block]?.size ?? 1;

  /// Walks [first], a leaf block, or the first of the fragments one open
  /// block split into, which the walk feeds as that block and steps over.
  void _leaf(
    MarkdownBlockNode first, {
    required bool trailingNewline,
    required bool tightParagraph,
  }) {
    final ({int size, MarkdownBlockNode feed})? group = _foldSplitGroups[first];
    final MarkdownBlockNode block = group?.feed ?? first;
    final bool isHtml = block is HtmlBlockNode;
    final bool isOpen = group != null || (!isHtml && _isOpenBlock(block));
    if (!_running) {
      if (!isHtml && !isOpen) {
        return;
      }
      _beginRun();
    }
    if (group != null) {
      // The walk stands on the group's last fragment from here on.
      if (_open.isEmpty) {
        _top += group.size - 1;
      } else {
        _open.last.childIndex += group.size - 1;
      }
    }
    final HtmlTreeBuilder builder = _builder!;
    final bool own;
    if (block is HtmlBlockNode) {
      _runHtmlBlocks.add(block);
      own = builder.feedHtmlBlock(block, trailingNewline: trailingNewline);
    } else if (isOpen) {
      own = builder.feedOpenBlock(
        block,
        tightParagraph: tightParagraph,
        trailingNewline: trailingNewline,
      );
    } else {
      builder.feedClosedBlock(
        block,
        tightParagraph: tightParagraph,
        trailingNewline: trailingNewline,
        atomic: atomicFeeding,
      );
      own = false;
    }
    _lastExited = null;
    if (!_running) {
      if ((own || group != null) && builder.isAtRunBase()) {
        // At base again with its structure intact: the block keeps its own
        // node, and no run started. The fragments of a block whose raw tags
        // split it, fed from base and back at base after it, keep the
        // reading of the block alone, which is the inline resolver's. Off
        // base, the block starts a run whatever its own element holds.
        _discardRun();
        return;
      }
      _running = true;
    }
    _atBoundary();
  }

  /// Places a run's builder, seeded with the Markdown containers the walk
  /// holds open: each one's start tag, with the count of its children that
  /// come before the run.
  void _beginRun() {
    final HtmlTreeBuilder builder = _builder = HtmlTreeBuilder.beginRun(
      options: options,
      controlFree: controlFree,
    );
    _seed = List<_OpenContainer>.of(_open);
    _startPath = <int>[
      _top,
      for (final _OpenContainer open in _open) open.childIndex,
    ];
    _floor = _open.length;
    _lastExited = null;
    _runHtmlBlocks.clear();
    for (int i = 0; i < _open.length; i++) {
      final _OpenContainer open = _open[i];
      final MarkdownBlockNode block = open.block;
      bool bareStart = false;
      if (block is ListItemNode && i > 0) {
        final MarkdownBlockNode list = _open[i - 1].block;
        final List<MarkdownBlockNode> children = block.children;
        bareStart =
            children.isEmpty ||
            (list is ListNode &&
                list.isItemTight(_open[i - 1].childIndex) &&
                children.first is ParagraphNode);
      }
      builder.feedMarkdownContainerStart(
        block,
        prefixCount: open.childIndex,
        bareStart: bareStart,
      );
    }
  }

  void _discardRun() {
    _builder!.discardRun();
    _builder = null;
    _runHtmlBlocks.clear();
  }

  /// Ends the running run at this block boundary when the stream is at base
  /// again, the walk holds open no container the run entered, and the
  /// run's home holds the whole run.
  void _atBoundary() {
    if (_running &&
        _open.length == _floor &&
        _homeDepth() >= _open.length &&
        _builder!.isAtRunBase()) {
      _endRun(atDocumentEnd: false);
    }
  }

  /// How many of the seeded containers lead down to the running run's
  /// home, were the run to end here: the containers the walk still holds
  /// open, and the one whose end tag the run fed last when it is intact,
  /// less those that cannot be a home.
  int _homeDepth() {
    int depth = _open.length;
    final _OpenContainer? exited = _lastExited;
    if (exited != null &&
        depth < _seed.length &&
        identical(_seed[depth], exited) &&
        exited.intact) {
      depth++;
    }
    // GitHub's list nesting moves the items of a list inside ten lists of
    // its kind out of the item that holds it, so no container from such an
    // item down holds its element's content in place.
    ListAncestry lists = ListAncestry.none;
    for (int i = 0; i < depth; i++) {
      final MarkdownBlockNode block = _seed[i].block;
      if (lists.overDeep(ordered: false) || lists.overDeep(ordered: true)) {
        depth = i;
        break;
      }
      if (block is ListNode) {
        lists = lists.enter(ordered: block.ordered);
      } else if (block is FootnoteSectionNode) {
        lists = lists.enter(ordered: true);
      }
    }
    while (depth > 0 && !_holdsBlocks(_seed[depth - 1].block)) {
      depth--;
    }
    return depth;
  }

  /// Whether [container]'s child list holds blocks, so it can be a home.
  static bool _holdsBlocks(MarkdownBlockNode container) =>
      container is ListItemNode ||
      container is BlockQuoteNode ||
      container is AlertNode ||
      container is FootnoteDefinitionNode;

  /// The child list a home container holds in the Markdown layer.
  static List<MarkdownBlockNode> _childrenOf(MarkdownBlockNode container) =>
      switch (container) {
        ListNode() => container.items,
        ListItemNode() => container.children,
        BlockQuoteNode() => container.children,
        AlertNode() => container.children,
        FootnoteSectionNode() => container.definitions,
        FootnoteDefinitionNode() => container.children,
        _ => const <MarkdownBlockNode>[],
      };

  /// Ends the running run, at a block boundary or where the document ends
  /// ([atDocumentEnd]), and maps its tree at its home.
  void _endRun({required bool atDocumentEnd}) {
    final HtmlTree tree = _builder!.endRun();
    _builder = null;
    _running = false;
    final int depth = _homeDepth();
    final List<MarkdownBlockNode> siblings = depth == 0
        ? layer
        : _childrenOf(_seed[depth - 1].block);
    final int start = _startPath[depth];
    final int end;
    if (atDocumentEnd) {
      end = siblings.length;
    } else if (depth <= _open.length) {
      end = (depth == 0 ? _top : _open[depth - 1].childIndex) + 1;
    } else {
      end = siblings.length;
    }
    if (!mapRuns) {
      _runHtmlBlocks.clear();
      _lastExited = null;
      _runs.add((
        homePath: List<int>.unmodifiable(_startPath.sublist(0, depth)),
        start: start,
        end: end,
        nodes: const <MarkdownBlockNode>[],
        tree: tree,
        restOmitted: false,
      ));
      return;
    }
    final SourceSpan first = siblings[start].span;
    SourceSpan last = siblings[end - 1].span;
    for (int i = start; i < end; i++) {
      if (siblings[i].span.endOffset > last.endOffset) {
        last = siblings[i].span;
      }
    }
    final ({
      List<MarkdownBlockNode> blocks,
      bool restOmitted,
      List<({HtmlElement element, List<int> path})> headingBindings,
    })
    converted = convertFoldRunTree(
      tree,
      options: options,
      source: source,
      runSpan: createUncheckedSpan(
        startOffset: first.startOffset,
        endOffset: last.endOffset,
        startLine: first.startLine,
        endLine: last.endLine,
      ),
      lineOf: _lineOf,
      nextId: nextId,
      htmlBlocks: List<HtmlBlockNode>.of(_runHtmlBlocks),
      homeBlocks: <MarkdownBlockNode>[
        for (int i = 0; i < depth; i++) _seed[i].block,
      ],
      keptChildren: _keptChildrenBelow(depth),
      controlFree: controlFree,
    );
    _runHtmlBlocks.clear();
    _lastExited = null;
    if (converted.headingBindings.isNotEmpty) {
      _convertsHeadings = true;
    }
    _runs.add((
      homePath: List<int>.unmodifiable(_startPath.sublist(0, depth)),
      start: start,
      end: end,
      nodes: _attachRunNodes(
        converted.blocks,
        tree,
        foldRunHomeElement(tree, <MarkdownBlockNode>[
          for (int i = 0; i < depth; i++) _seed[i].block,
        ]),
        headingBindings: converted.headingBindings,
        parts: siblings.sublist(start, end),
      ),
      tree: tree,
      restOmitted: converted.restOmitted,
    ));
  }

  /// [nodes], the fold-layer nodes of one run, each bound to its
  /// [HtmlRunAttachment]: the run's tree and [home], the element whose
  /// children the nodes map from (the first node's range takes in all of
  /// them, so the export writes the run once from its tree; every later
  /// node's range is empty at their end), the heading bindings of each
  /// node, the source-ordered paths to the Markdown parts [parts] hold, and
  /// on the last node the path to a footnote section the run took in.
  static List<MarkdownBlockNode> _attachRunNodes(
    List<MarkdownBlockNode> nodes,
    HtmlTree tree,
    HtmlElement home, {
    required List<({HtmlElement element, List<int> path})> headingBindings,
    required List<MarkdownBlockNode> parts,
  }) {
    if (nodes.isEmpty) {
      return nodes;
    }
    final Set<String> partIds = <String>{};
    void collect(MarkdownBlockNode block) {
      bool holds = false;
      for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
        holds = true;
        list.forEach(collect);
      }
      if (!holds || block is ParagraphNode || block is HeadingNode) {
        partIds.add(block.blockId);
      }
    }

    parts.forEach(collect);
    final HtmlFoldRunTree runTree = HtmlFoldRunTree(tree, home);
    final int count = home.children.length;
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    for (int i = 0; i < nodes.length; i++) {
      final MarkdownBlockNode node = nodes[i];
      final List<({Object element, List<int> path})> bindings =
          <({Object element, List<int> path})>[
            for (final ({HtmlElement element, List<int> path}) binding
                in headingBindings)
              if (binding.path.isNotEmpty && binding.path[0] == i)
                (element: binding.element, path: binding.path),
          ];
      final List<({SourceSpan span, List<int> path})> partPaths = _partPathsOf(
        node,
        partIds,
      );
      out.add(
        attachHtmlRunAttachment(
          node,
          HtmlRunAttachment(
            runTree: runTree,
            startNodeIndex: i == 0 ? 0 : count,
            endNodeIndex: count,
            headingBindings: bindings.isEmpty ? null : bindings,
            partToPath: partPaths.isEmpty ? null : partPaths,
            footnoteSectionPath: i == nodes.length - 1
                ? _footnoteSectionPathIn(node)
                : null,
          ),
        ),
      );
    }
    return out;
  }

  /// The child-index paths from [node] to the Markdown parts below it whose
  /// ids [partIds] holds, in source order.
  static List<({SourceSpan span, List<int> path})> _partPathsOf(
    MarkdownBlockNode node,
    Set<String> partIds,
  ) {
    final List<({SourceSpan span, List<int> path})> out =
        <({SourceSpan span, List<int> path})>[];
    final List<int> path = <int>[];
    void walk(MarkdownBlockNode block) {
      int index = 0;
      for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
        for (final MarkdownBlockNode child in list) {
          path.add(index++);
          if (partIds.contains(child.blockId) &&
              child.span != SourceSpan.zero) {
            out.add((span: child.span, path: List<int>.unmodifiable(path)));
          } else {
            walk(child);
          }
          path.removeLast();
        }
      }
    }

    walk(node);
    out.sort(
      (
        ({SourceSpan span, List<int> path}) a,
        ({SourceSpan span, List<int> path}) b,
      ) => a.span.startOffset.compareTo(b.span.startOffset),
    );
    return out;
  }

  /// The child-index path from [node] to a footnote section it holds, or
  /// `null` when it holds none.
  static List<int>? _footnoteSectionPathIn(MarkdownBlockNode node) {
    final List<int> path = <int>[];
    bool walk(MarkdownBlockNode block) {
      int index = 0;
      for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
        for (final MarkdownBlockNode child in list) {
          path.add(index++);
          if (child is FootnoteSectionNode || walk(child)) {
            return true;
          }
          path.removeLast();
        }
      }
      return false;
    }

    return walk(node) ? List<int>.unmodifiable(path) : null;
  }

  /// For each container the running run was seeded with below its home
  /// ([depth] containers down) whose children before the run hold an
  /// earlier run's home, those children with the earlier runs' nodes in
  /// place, as the fold layer holds them; `null` when there is none. Such
  /// an earlier run is enclosed: its nodes reach the fold layer through the
  /// children this run's node for the container keeps.
  Map<MarkdownBlockNode, List<MarkdownBlockNode>>? _keptChildrenBelow(
    int depth,
  ) {
    Map<MarkdownBlockNode, List<MarkdownBlockNode>>? kept;
    for (int j = depth; j < _seed.length; j++) {
      final _OpenContainer open = _seed[j];
      if (open.runsBefore == _runs.length) {
        continue;
      }
      final int prefix = _startPath[j + 1];
      (kept ??= Map<MarkdownBlockNode, List<MarkdownBlockNode>>.identity())[open
          .block] = _rebuildList(
        _childrenOf(open.block).sublist(0, prefix),
        <int>[for (int r = open.runsBefore; r < _runs.length; r++) r],
        level: j + 1,
        foldPath: const <int>[],
        into: List<HtmlFoldRun?>.filled(_runs.length, null),
      );
    }
    return kept;
  }

  /// The source line, from 1, of [offset] in [source].
  int _lineOf(int offset) {
    final List<int> starts = _lineStarts ??= () {
      final List<int> out = <int>[0];
      for (int i = 0; i < source.length; i++) {
        if (source.codeUnitAt(i) == 0x0A) {
          out.add(i + 1);
        }
      }
      return out;
    }();
    int lo = 0;
    int hi = starts.length - 1;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo + 1;
  }

  /// The fold layer: [layer] with each run's range of its home's child list
  /// given to its nodes, every container on the path to a home rebuilt
  /// with its changed child list, or [layer] itself when no run was found.
  ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) _assemble() {
    if (_runs.isEmpty) {
      return (blocks: layer, runIndex: HtmlRunIndex.empty);
    }
    final List<HtmlFoldRun?> runs = List<HtmlFoldRun?>.filled(
      _runs.length,
      null,
    );
    final List<MarkdownBlockNode> blocks = _rebuildList(
      layer,
      <int>[for (int r = 0; r < _runs.length; r++) r],
      level: 0,
      foldPath: const <int>[],
      into: runs,
    );
    return (
      blocks: freezeFreshList<MarkdownBlockNode>(blocks),
      // An enclosed run is not listed: its nodes are among the children a
      // later run's node keeps ([_keptChildrenBelow]).
      runIndex: HtmlRunIndex._(
        convertsHeadings: _convertsHeadings,
        List<HtmlFoldRun>.unmodifiable(<HtmlFoldRun>[
          for (final HtmlFoldRun? run in runs) ?run,
        ]),
      ),
    );
  }

  /// [children], a child list at [level] of the Markdown layer reached by
  /// [foldPath] in the fold layer, with the runs [runIndexes] whose homes
  /// are at or below it applied, each recorded in [into]. A run whose range
  /// takes in a child that holds earlier runs' homes encloses them: they
  /// are applied through the children it keeps, and not recorded.
  List<MarkdownBlockNode> _rebuildList(
    List<MarkdownBlockNode> children,
    List<int> runIndexes, {
    required int level,
    required List<int> foldPath,
    required List<HtmlFoldRun?> into,
  }) {
    final List<int> here = <int>[];
    final Map<int, List<int>> below = <int, List<int>>{};
    for (final int r in runIndexes) {
      final List<int> path = _runs[r].homePath;
      if (path.length == level) {
        here.add(r);
      } else {
        (below[path[level]] ??= <int>[]).add(r);
      }
    }
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    int next = 0;
    for (int c = 0; c < children.length;) {
      if (next < here.length && _runs[here[next]].start == c) {
        final int r = here[next++];
        final _EndedRun run = _runs[r];
        final int foldStart = out.length;
        out.addAll(run.nodes);
        into[r] = HtmlFoldRun(
          homePath: run.homePath,
          foldHomePath: List<int>.unmodifiable(foldPath),
          markdownStart: run.start,
          markdownEnd: run.end,
          foldStart: foldStart,
          foldEnd: out.length,
          tree: run.tree,
          restOmitted: run.restOmitted,
        );
        c = run.end;
        continue;
      }
      final List<int>? inside = below[c];
      out.add(
        inside == null
            ? children[c]
            : _rebuildContainer(
                children[c],
                inside,
                level: level + 1,
                foldPath: <int>[...foldPath, out.length],
                into: into,
              ),
      );
      c++;
    }
    return out;
  }

  /// [container] with the runs [runIndexes] whose homes are inside it
  /// applied to its child list, its other fields as they are.
  MarkdownBlockNode _rebuildContainer(
    MarkdownBlockNode container,
    List<int> runIndexes, {
    required int level,
    required List<int> foldPath,
    required List<HtmlFoldRun?> into,
  }) {
    final List<MarkdownBlockNode> children = _rebuildList(
      _childrenOf(container),
      runIndexes,
      level: level,
      foldPath: foldPath,
      into: into,
    );
    return switch (container) {
      ListNode() => rebindFrozenListNode(
        container,
        items: freezeFreshList<ListItemNode>(<ListItemNode>[
          for (final MarkdownBlockNode item in children) item as ListItemNode,
        ]),
      ),
      ListItemNode() => rebindFrozenListItem(
        container,
        children: freezeFreshList<MarkdownBlockNode>(children),
      ),
      BlockQuoteNode() => createFrozenBlockQuoteNode(
        blockId: container.blockId,
        children: freezeFreshList<MarkdownBlockNode>(children),
        span: container.span,
      ),
      AlertNode() => createFrozenAlertNode(
        blockId: container.blockId,
        kind: container.kind,
        title: container.title,
        children: freezeFreshList<MarkdownBlockNode>(children),
        span: container.span,
      ),
      FootnoteSectionNode() => createFrozenFootnoteSectionNode(
        blockId: container.blockId,
        definitions:
            freezeFreshList<FootnoteDefinitionNode>(<FootnoteDefinitionNode>[
              for (final MarkdownBlockNode definition in children)
                definition as FootnoteDefinitionNode,
            ]),
        span: container.span,
      ),
      FootnoteDefinitionNode() => createFrozenFootnoteDefinitionNode(
        blockId: container.blockId,
        label: container.label,
        index: container.index,
        referenceCount: container.referenceCount,
        children: freezeFreshList<MarkdownBlockNode>(children),
        span: container.span,
      ),
      _ => container,
    };
  }

  /// Whether [block] is an open block: a paragraph, heading or GFM table
  /// whose inline content holds a raw tag.
  static bool _isOpenBlock(MarkdownBlockNode block) => switch (block) {
    ParagraphNode() => _holdsRawInline(block.children),
    HeadingNode() => _holdsRawInline(block.children),
    TableNode() =>
      block.headers.any(
            (TableCellNode cell) => _holdsRawInline(cell.children),
          ) ||
          block.rows.any(
            (List<TableCellNode> row) =>
                row.any((TableCellNode cell) => _holdsRawInline(cell.children)),
          ),
    _ => false,
  };

  static bool _holdsRawInline(List<MarkdownInlineNode> list) {
    for (final MarkdownInlineNode node in foldFeedInlinesOf(list)) {
      if (node is RawHtmlInlineNode) {
        return true;
      }
      final List<MarkdownInlineNode>? children = switch (node) {
        EmphasisNode() => node.children,
        StrongNode() => node.children,
        StrikethroughNode() => node.children,
        HighlightNode() => node.children,
        SubscriptNode() => node.children,
        SuperscriptNode() => node.children,
        LinkNode() => node.children,
        _ => null,
      };
      if (children != null && _holdsRawInline(children)) {
        return true;
      }
    }
    return false;
  }
}
