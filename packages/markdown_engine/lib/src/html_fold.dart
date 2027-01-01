/// The document stream under `MarkdownOptions.resolveHtml`: the fold of the
/// Markdown layer (the top-level blocks the block parser and the inline
/// resolver produce) into the fold layer, through one HTML5 tree builder fed
/// the parse form cmark-gfm writes for those blocks.
library;

import 'dart:collection';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart' show blockContainsHeading;
import 'block_parser.dart' show alertMarkerOfLine;
import 'debug_counters.dart';
import 'html_block_parser.dart';
import 'list_nesting.dart' show ListAncestry;
import 'options.dart';
import 'security.dart' show githubSurfaceFacts;
import 'unicode.dart' show isHtmlAsciiWhitespace;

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
    this.lineage,
    this.converted = const <MarkdownBlockNode>[],
    this.sectionFoldOffset,
    this.oneIdInlines,
    this.holdsIds = false,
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

  /// The lineage of the run's tree ([HtmlFoldRunTree.lineage]), which a
  /// fold that walks the run again from its start keeps; `null` for a run
  /// that maps no node.
  final Object? lineage;

  /// The nodes the run's tree converted to, each of which the node at its
  /// place in the fold layer binds ([HtmlRunAttachment]).
  final List<MarkdownBlockNode> converted;

  /// The 0-based offset from [foldStart] of the first fold-layer node of
  /// this run that read, was closed by, or merged with content from the
  /// footnote section, or `null` when none did.
  final int? sectionFoldOffset;

  /// How many inlines the run's conversion admitted to
  /// `MarkdownBudgets.maxHtmlInlines` where it took one id, the run's own:
  /// each of its nodes is a Markdown block's, or the memo of a closed
  /// element gave it. `null` where it took more.
  final int? oneIdInlines;

  /// Whether a node of [converted], or one inside it, has an id of its own
  /// beside the run's, made by this conversion or by an earlier one whose
  /// memo gave the node. A conversion that reads no memo makes it again.
  final bool holdsIds;
}

/// The tree a run of the document stream maps from, with the element whose
/// children its fold-layer nodes map from: what the HTML export writes a
/// run from.
///
/// A run a stream folds again from a snapshot as more input arrives grows
/// one tree after another, each holding the closed subtrees of the one
/// before at the same places: every such tree carries the same [lineage],
/// so a document whose settled nodes carry an earlier tree of the run
/// than its later nodes is written once, from the latest tree.
@immutable
final class HtmlFoldRunTree {
  /// Creates the record of a run's tree, its home element, and its heading
  /// bindings, of the run [lineage] names.
  const HtmlFoldRunTree(
    this.tree,
    this.home,
    this.lineage, {
    this.headingBindings = const <({HtmlElement element, List<int> path})>[],
  });

  /// The run's tree.
  final HtmlTree tree;

  /// The root of [tree], or the element of the run's home container.
  final HtmlElement home;

  /// The run this tree is one of the trees of: shared by every tree a fold
  /// grows by resuming the run from a snapshot of it.
  final Object lineage;

  /// Heading element-to-path bindings produced when converting [tree],
  /// sorted in ascending `path[0]` order relative to the run's fold-layer
  /// nodes.
  final List<({HtmlElement element, List<int> path})> headingBindings;
}

/// The state of the document stream at a boundary of the Markdown layer
/// inside a run that started at the top level: the run's builder state
/// ([HtmlRunBuilderState]), where the run started, and the HTML blocks it
/// fed before the boundary. At base the stream's state is one shared fact
/// (no run is open) and no snapshot is kept.
final class HtmlFoldSnapshot {
  HtmlFoldSnapshot._({
    required this.runStart,
    required HtmlRunBuilderState? state,
    required List<HtmlBlockNode> htmlBlocks,
    required int htmlBlockCount,
    required this.lineage,
    HtmlFoldSnapshot? from,
    HtmlRunBuilderState? Function(HtmlRunBuilderState state)? via,
    HtmlResumedCopies? copies,
  }) : _state = state,
       _from = from,
       _via = via,
       _copies = copies,
       _htmlBlocks = htmlBlocks,
       _htmlBlockCount = htmlBlockCount;

  /// The Markdown-layer index of the top-level block the run started at.
  final int runStart;

  /// The run's lineage ([HtmlFoldRunTree.lineage]), which a run resumed
  /// from this snapshot keeps.
  final Object lineage;

  /// The run's builder state at the boundary, made when it is first read
  /// from the snapshot this one stands for in a later fold ([_from]), as
  /// [_via] makes it from that one's: an edit carries the snapshots of the
  /// run around it with no work for each, and one whose state the later
  /// fold cannot stand for has none ([state]).
  HtmlRunBuilderState? _state;
  HtmlFoldSnapshot? _from;
  HtmlRunBuilderState? Function(HtmlRunBuilderState state)? _via;

  /// In place of [_via], the copies a run resumed from a later boundary
  /// made, through which the state reads as that run holds it: a chain of
  /// such carries makes one state ([HtmlTreeBuilder.stateThroughCopies]).
  HtmlResumedCopies? _copies;

  /// How many folds' carrying stand between [_from]'s chain and a made
  /// state: a snapshot carried that far is made first, so a chain of
  /// unread snapshots holds no more than that many earlier folds.
  int _depth = 0;

  static const int _maxDepth = 8;

  HtmlFoldSnapshot _carry(HtmlFoldSnapshot snapshot) {
    assert(() {
      _snapshotsCarried.current?.count++;
      return true;
    }());
    if (_from != null && _depth >= _maxDepth) {
      state;
    }
    snapshot._depth = _from == null ? 1 : _depth + 1;
    return snapshot;
  }

  /// The run's builder state at the boundary, or `null` when the fold that
  /// carried the snapshot over cannot stand for it: no run resumes there.
  HtmlRunBuilderState? get state {
    final HtmlFoldSnapshot? from = _from;
    if (from != null) {
      if (_copies == null) {
        final HtmlRunBuilderState? base = from.state;
        _state = base == null ? null : _via!(base);
      } else {
        // The carries through resumed runs' copies down the chain, the
        // latest first, read in one state.
        final List<HtmlResumedCopies> chain = <HtmlResumedCopies>[];
        HtmlFoldSnapshot at = this;
        while (at._from != null && at._copies != null) {
          chain.add(at._copies!);
          at = at._from!;
        }
        final HtmlRunBuilderState? base = at.state;
        _state = base == null
            ? null
            : HtmlTreeBuilder.stateThroughCopies(
                chain.reversed.toList(growable: false),
                base,
              );
      }
      _from = null;
      _via = null;
      _copies = null;
      _depth = 0;
    }
    return _state;
  }

  /// The run's list of fed HTML blocks, which goes on growing after the
  /// boundary, and how many of them were fed before it. The blocks are at
  /// the source the run was folded from, which [state]'s offset delta
  /// moves to the document's.
  final List<HtmlBlockNode> _htmlBlocks;
  final int _htmlBlockCount;

  /// This snapshot as a later fold holds it, its state made by [via] when
  /// first read, with [htmlBlocks] as the run's list of fed HTML blocks, of
  /// which [htmlBlockCount] were fed before the boundary, and [runStart].
  HtmlFoldSnapshot _carried(
    HtmlRunBuilderState? Function(HtmlRunBuilderState state)? via, {
    HtmlResumedCopies? copies,
    required int runStart,
    required List<HtmlBlockNode> htmlBlocks,
    required int htmlBlockCount,
    required Object lineage,
  }) => _carry(
    HtmlFoldSnapshot._(
      runStart: runStart,
      state: null,
      htmlBlocks: htmlBlocks,
      htmlBlockCount: htmlBlockCount,
      lineage: lineage,
      from: this,
      via: via,
      copies: copies,
    ),
  );

  /// This snapshot in a document whose Markdown layer has [indexShift] more
  /// blocks before it and whose source has [offsetDelta] more code units
  /// and [lineDelta] more lines before it.
  HtmlFoldSnapshot _shifted(int indexShift, int offsetDelta, int lineDelta) =>
      indexShift == 0 && offsetDelta == 0 && lineDelta == 0
      ? this
      : offsetDelta == 0 && lineDelta == 0
      ? _carry(
          HtmlFoldSnapshot._(
            runStart: runStart + indexShift,
            state: null,
            htmlBlocks: _htmlBlocks,
            htmlBlockCount: _htmlBlockCount,
            lineage: lineage,
            from: this,
            via: _same,
          ),
        )
      : _carried(
          (HtmlRunBuilderState state) => state.shifted(offsetDelta, lineDelta),
          runStart: runStart + indexShift,
          htmlBlocks: _htmlBlocks,
          htmlBlockCount: _htmlBlockCount,
          lineage: lineage,
        );

  static HtmlRunBuilderState? _same(HtmlRunBuilderState state) => state;

  /// The HTML blocks the run fed before the boundary, at the document's
  /// offsets.
  List<HtmlBlockNode> _blocksBefore() {
    final int d = state!.offsetDelta;
    final int ld = state!.lineDelta;
    return <HtmlBlockNode>[
      for (int i = 0; i < _htmlBlockCount; i++)
        d == 0 && ld == 0 ? _htmlBlocks[i] : _htmlBlocks[i].shiftSpan(d, ld),
    ];
  }

  /// The HTML blocks the run fed from the boundary on, at the source moved
  /// by [offsetDelta] and [lineDelta] more.
  List<HtmlBlockNode> _blocksAfter(int offsetDelta, int lineDelta) {
    final int d = state!.offsetDelta + offsetDelta;
    final int ld = state!.lineDelta + lineDelta;
    return <HtmlBlockNode>[
      for (int i = _htmlBlockCount; i < _htmlBlocks.length; i++)
        d == 0 && ld == 0 ? _htmlBlocks[i] : _htmlBlocks[i].shiftSpan(d, ld),
    ];
  }
}

/// A stretch of the snapshot table a fold makes: the snapshots [from] to
/// [to] of [source], a run's own or a previous fold's, each key moved by
/// [keyShift] and each snapshot carried into the fold by [carry] when one
/// is given.
final class _SnapshotStretch {
  _SnapshotStretch(
    this.source,
    this.from,
    this.to, {
    this.keyShift = 0,
    this.carry,
  });

  final HtmlFoldSnapshots source;
  final int from;
  final int to;
  final int keyShift;
  final HtmlFoldSnapshot Function(HtmlFoldSnapshot snapshot)? carry;

  int get length => to - from;

  /// Whether the stretch holds a snapshot at boundary [index] that a run
  /// can resume from.
  bool resumesAt(int index) {
    final int i = source._lowerBound(index - keyShift);
    if (i < from || i >= to || source.keyAt(i) + keyShift != index) {
      return false;
    }
    final HtmlFoldSnapshot read = source._read(i);
    return (carry == null ? read : carry!(read)).state != null;
  }

  /// The table of [stretches], in order: a stretch that is a whole table
  /// as it stands is that table; otherwise a table that reads each stretch
  /// from its source, carrying a snapshot when first read, as long as no
  /// more than [HtmlFoldSnapshots._maxDepth] tables stand between it and
  /// its snapshots, and one made whole otherwise.
  static HtmlFoldSnapshots table(List<_SnapshotStretch> stretches) {
    final List<_SnapshotStretch> held = <_SnapshotStretch>[
      for (final _SnapshotStretch stretch in stretches)
        if (stretch.length > 0) stretch,
    ];
    if (held.isEmpty) {
      return HtmlFoldSnapshots.empty;
    }
    if (held.length == 1) {
      final _SnapshotStretch only = held.first;
      if (only.from == 0 &&
          only.to == only.source.length &&
          only.keyShift == 0 &&
          only.carry == null) {
        return only.source;
      }
    }
    final List<int> starts = List<int>.filled(held.length + 1, 0);
    int depth = 0;
    for (int k = 0; k < held.length; k++) {
      starts[k + 1] = starts[k] + held[k].length;
      if (held[k].source._depth > depth) {
        depth = held[k].source._depth;
      }
    }
    final HtmlFoldSnapshots lazy = HtmlFoldSnapshots._stretched(
      held,
      starts,
      depth + 1,
    );
    return lazy._depth > HtmlFoldSnapshots._maxDepth ? lazy._whole() : lazy;
  }
}

/// The snapshots of one fold of the document stream, keyed by the index of
/// the Markdown-layer block they stand before: one for each boundary
/// inside a run that started at the top level where the run can resume
/// ([HtmlTreeBuilder.captureRunState]). A boundary at base has none, and
/// neither has one where the run's tree did not stay the one the builder
/// built (a filter walked it, or the second pass read it), nor one past a
/// budget's stop: none of those is a resume point.
@immutable
final class HtmlFoldSnapshots {
  const HtmlFoldSnapshots._(List<int> keys, List<HtmlFoldSnapshot> values)
    : _keys = keys,
      _values = values,
      _stretches = null,
      _starts = null,
      _depth = 0,
      _made = null;

  HtmlFoldSnapshots._stretched(
    List<_SnapshotStretch> stretches,
    List<int> starts,
    int depth,
  ) : _keys = null,
      _values = null,
      _stretches = stretches,
      _starts = starts,
      _depth = depth,
      _made = <int, HtmlFoldSnapshot>{};

  /// No snapshot.
  static const HtmlFoldSnapshots empty = HtmlFoldSnapshots._(
    <int>[],
    <HtmlFoldSnapshot>[],
  );

  /// The boundaries and snapshots of a table made whole.
  final List<int>? _keys;
  final List<HtmlFoldSnapshot>? _values;

  /// The stretches of a table that reads its snapshots from the tables
  /// before it, with where each one starts in this table, and the
  /// snapshots read from them, each carried when first read.
  final List<_SnapshotStretch>? _stretches;
  final List<int>? _starts;
  final Map<int, HtmlFoldSnapshot>? _made;

  /// How many tables stand between this one and the snapshots it reads:
  /// 0 for a table made whole.
  final int _depth;

  /// The most tables a table reads its snapshots through: a fold whose
  /// table would read through more makes its table whole, so a table holds
  /// no more than that many earlier tables.
  static const int _maxDepth = 8;

  /// How many boundaries hold a snapshot.
  int get length => _keys?.length ?? _starts!.last;

  /// The [i]th boundary that holds a snapshot.
  int keyAt(int i) {
    final List<int>? keys = _keys;
    if (keys != null) {
      return keys[i];
    }
    final int k = _stretchAt(i);
    final _SnapshotStretch stretch = _stretches![k];
    return stretch.source.keyAt(stretch.from + i - _starts![k]) +
        stretch.keyShift;
  }

  /// The snapshot at the [i]th boundary that holds one, the same each
  /// time it is asked for.
  HtmlFoldSnapshot valueAt(int i) {
    final List<HtmlFoldSnapshot>? values = _values;
    if (values != null) {
      return values[i];
    }
    return _made![i] ??= _read(i);
  }

  /// The snapshot at the [i]th boundary, read from its stretch's source
  /// and carried; a table this one reads keeps no snapshot it read for it.
  HtmlFoldSnapshot _read(int i) {
    final List<HtmlFoldSnapshot>? values = _values;
    if (values != null) {
      return values[i];
    }
    final HtmlFoldSnapshot? made = _made![i];
    if (made != null) {
      return made;
    }
    final int k = _stretchAt(i);
    final _SnapshotStretch stretch = _stretches![k];
    final HtmlFoldSnapshot read = stretch.source._read(
      stretch.from + i - _starts![k],
    );
    final HtmlFoldSnapshot Function(HtmlFoldSnapshot snapshot)? carry =
        stretch.carry;
    return carry == null ? read : carry(read);
  }

  /// The stretch that holds the [i]th boundary.
  int _stretchAt(int i) {
    final List<int> starts = _starts!;
    int lo = 0;
    int hi = starts.length - 2;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= i) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// This table made whole: every boundary and every snapshot read.
  HtmlFoldSnapshots _whole() {
    final int count = length;
    return HtmlFoldSnapshots._(
      List<int>.generate(count, keyAt, growable: false),
      List<HtmlFoldSnapshot>.generate(count, _read, growable: false),
    );
  }

  /// The snapshot at the boundary before Markdown-layer block [index], or
  /// `null`.
  HtmlFoldSnapshot? at(int index) {
    final int i = _lowerBound(index);
    if (i >= length || keyAt(i) != index) {
      return null;
    }
    final HtmlFoldSnapshot snapshot = valueAt(i);
    return snapshot.state != null ? snapshot : null;
  }

  /// The greatest boundary in ([after], [atMost]] that holds a snapshot,
  /// or -1.
  int lastIn(int after, int atMost) {
    for (int i = _lowerBound(atMost + 1) - 1; i >= 0; i--) {
      final int key = keyAt(i);
      if (key <= after) {
        return -1;
      }
      if (valueAt(i).state != null) {
        return key;
      }
    }
    return -1;
  }

  int _lowerBound(int index) {
    int lo = 0;
    int hi = length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (keyAt(mid) < index) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}

/// The runs of one fold of the document stream, in document order.
@immutable
final class HtmlRunIndex {
  const HtmlRunIndex._(
    this.runs, {
    this.convertsHeadings = false,
    this.snapshots = HtmlFoldSnapshots.empty,
  });

  /// The index of a fold that found no run: its fold layer is the Markdown
  /// layer itself.
  static const HtmlRunIndex empty = HtmlRunIndex._(<HtmlFoldRun>[]);

  /// The runs, in document order.
  final List<HtmlFoldRun> runs;

  /// Whether the fold found no run.
  bool get isEmpty => runs.isEmpty;

  /// Whether a run converted a heading element of its tree to a
  /// [HeadingNode], moved a node before its table, or took a heading into no
  /// block (`absorbsHeadings` of [HtmlRefold]): no resolution of the Markdown
  /// layer gave such a heading its slug in the fold layer's order, so the
  /// fold layer's heading slugs are recomputed in that order.
  final bool convertsHeadings;

  /// The fold's snapshots at the boundaries inside its runs, which
  /// incremental parsing resumes the fold from.
  final HtmlFoldSnapshots snapshots;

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
      snapshots: _SnapshotStretch.table(<_SnapshotStretch>[
        _SnapshotStretch(
          snapshots,
          0,
          snapshots.length,
          keyShift: count,
          carry: (HtmlFoldSnapshot snapshot) => snapshot._shifted(count, 0, 0),
        ),
      ]),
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
                  lineage: run.lineage,
                  converted: run.converted,
                  sectionFoldOffset: run.sectionFoldOffset,
                  oneIdInlines: run.oneIdInlines,
                  holdsIds: run.holdsIds,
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
                  lineage: run.lineage,
                  converted: run.converted,
                  sectionFoldOffset: run.sectionFoldOffset,
                  oneIdInlines: run.oneIdInlines,
                  holdsIds: run.holdsIds,
                ),
      ]),
    );
  }

  /// Whether the fold can go on from the boundary before Markdown-layer
  /// block [index] of a layer of [length] blocks: the stream is at base
  /// there, or a run is open there and the fold took its snapshot. A run
  /// that reaches the layer's end may be open there, and no snapshot is
  /// taken at the end, so the end is no such boundary while a run reaches
  /// it, nor while a run whose home is inside the last block ends off base:
  /// the formatting elements it leaves open go on in the block after.
  ///
  /// This is the fold's fact a stream reads of each top-level block it
  /// would settle: a block after which a fold-layer node is open where the
  /// fold took no state stays in the tail, since the fold could not go on
  /// from after it.
  bool resumesAt(int index, int length) {
    if (index >= length) {
      return _runAtEnd(length) == null;
    }
    return _topRunAround(index) == null || snapshots.at(index) != null;
  }

  /// Whether a run is open, or may be ([_runAtEnd]), at the boundary
  /// before Markdown-layer block [index] of a layer of [length] blocks: the
  /// stream is off base there.
  bool openAt(int index, int length) => index >= length
      ? _runAtEnd(length) != null
      : _topRunAround(index) != null;

  /// The run that may be open where a layer of [length] blocks ends, which
  /// blocks added there go on in: one that reaches the end, or one whose
  /// home is inside the last block and that ends off base. `null` when the
  /// stream is at base there.
  HtmlFoldRun? _runAtEnd(int length) {
    for (int i = runs.length - 1; i >= 0; i--) {
      final HtmlFoldRun run = runs[i];
      if (run.homePath.isEmpty
          ? run.markdownEnd >= length
          : run.homePath[0] >= length - 1 && !run.tree.endsAtRunBase) {
        return run;
      }
    }
    return null;
  }

  /// The run open at the boundary before Markdown-layer block [index], or
  /// `null` when the stream is at base there.
  HtmlFoldRun? runOpenAt(int index) => _topRunAround(index);

  /// The index in the fold layer of Markdown-layer block [index], a block
  /// at base at the top level.
  int foldIndexOf(int index) => _foldIndexOf(index);

  /// The run whose home is the top level and whose Markdown range holds
  /// the boundary before block [index] strictly inside, or `null` when the
  /// stream is at base there.
  HtmlFoldRun? _topRunAround(int index) {
    for (int i = runs.length - 1; i >= 0; i--) {
      final HtmlFoldRun run = runs[i];
      if (run.homePath.isEmpty &&
          run.markdownStart < index &&
          index < run.markdownEnd) {
        return run;
      }
    }
    return null;
  }

  /// The index in the fold layer of Markdown-layer block [index], a block
  /// at base at the top level.
  int _foldIndexOf(int index) {
    int fold = index;
    for (final HtmlFoldRun run in runs) {
      if (run.homePath.isEmpty && run.markdownEnd <= index) {
        fold +=
            (run.foldEnd - run.foldStart) -
            (run.markdownEnd - run.markdownStart);
      }
    }
    return fold;
  }
}

/// Whether [block] holds raw HTML: an HTML block, an open block, or the
/// first fragment of one its raw tags split, at any depth. The document
/// stream's fold reads it for blocks no parser bit covers: a stream's tail,
/// and the footnote section.
bool blockHoldsRawHtml(MarkdownBlockNode block) =>
    // A fragment can be of any kind: a stray `</li>` splits a paragraph into
    // a list and the text after it.
    startsFoldSplitGroup(block) ||
    switch (block) {
      HtmlBlockNode() => true,
      ParagraphNode() ||
      HeadingNode() ||
      TableNode() ||
      DefinitionListNode() => _HtmlFoldWalk._isOpenBlock(block),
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
///
/// With [foldStart] and [markdownStart], the same boundary at base in the
/// two layers, the answer is for the nodes from [foldStart] on, the first
/// at its index 0.
Int32List foldTopLevelOrigins(
  HtmlRunIndex runIndex,
  int foldLength, {
  int foldStart = 0,
  int markdownStart = 0,
}) {
  final Int32List out = Int32List(foldLength - foldStart);
  final Set<int> rebuilt = <int>{
    for (final HtmlFoldRun run in runIndex.runs)
      if (run.foldHomePath.isNotEmpty) run.foldHomePath[0],
  };
  final List<HtmlFoldRun> top = <HtmlFoldRun>[
    for (final HtmlFoldRun run in runIndex.runs)
      if (run.homePath.isEmpty && run.markdownStart >= markdownStart) run,
  ];
  int next = 0;
  int m = markdownStart;
  for (int k = foldStart; k < foldLength;) {
    if (next < top.length && top[next].foldStart == k) {
      final HtmlFoldRun run = top[next++];
      for (; k < run.foldEnd; k++) {
        out[k - foldStart] = -1;
      }
      m = run.markdownEnd;
      continue;
    }
    out[k - foldStart] = rebuilt.contains(k) ? -1 : m;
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
  final Map<String, FootnoteDefinitionNode> cited =
      <String, FootnoteDefinitionNode>{
        for (final FootnoteDefinitionNode held in section.definitions)
          held.label: held,
      };
  List<FootnoteDefinitionNode>? out;
  for (int i = 0; i < footnotes.length; i++) {
    final FootnoteDefinitionNode def = footnotes[i];
    final FootnoteDefinitionNode? held = cited[def.label];
    if (held != null && !identical(held, def)) {
      (out ??= List<FootnoteDefinitionNode>.of(footnotes))[i] = held;
    }
  }
  return out == null ? footnotes : freezeFreshList(out);
}

/// [markdownLayer] with each node of [foldBlocks] that lies outside every
/// run of [runIndex] written in at its Markdown-layer index, so the two
/// layers keep sharing those nodes after the fold layer's ids were
/// reconciled; [markdownLayer] itself when [runIndex] is empty (the layers
/// are one list) or nothing changed.
///
/// Each layer pairs its blocks with the previous ones by itself, so the fold
/// layer can give a block outside every run the id a block inside one holds
/// in the Markdown layer. The nodes that would change an id are then left
/// out, all of them, since each id one of them gives up another may take:
/// each layer holds an id once.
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
  List<int>? renamed;
  for (int k = 0; k < origins.length; k++) {
    final int m = origins[k];
    if (m < 0 || m >= markdownLayer.length) {
      continue;
    }
    final MarkdownBlockNode node = foldBlocks[k];
    if (identical(markdownLayer[m], node)) {
      continue;
    }
    if (holdSameBlockIds(markdownLayer[m], node)) {
      (out ??= List<MarkdownBlockNode>.of(markdownLayer))[m] = node;
    } else {
      (renamed ??= <int>[]).add(k);
    }
  }
  if (renamed != null) {
    final Set<String> given = <String>{};
    for (final int k in renamed) {
      addBlockIds(foldBlocks[k], given);
    }
    // A block outside every run that keeps its ids shares them with its fold
    // node, and the fold layer holds an id once: the blocks a run holds are
    // the ones that can hold a given id.
    final Uint8List outside = Uint8List(markdownLayer.length);
    for (final int m in origins) {
      if (m >= 0 && m < outside.length) {
        outside[m] = 1;
      }
    }
    bool free = true;
    for (int m = 0; free && m < markdownLayer.length; m++) {
      free = outside[m] != 0 || !_holdsAnyBlockId(markdownLayer[m], given);
    }
    if (free) {
      out ??= List<MarkdownBlockNode>.of(markdownLayer);
      for (final int k in renamed) {
        out[origins[k]] = foldBlocks[k];
      }
    }
  }
  return out == null ? markdownLayer : freezeFreshList(out);
}

/// Whether [a] and [b], one block in the two layers of a document, hold the
/// same ids, their own and those of the blocks nested in them.
bool holdSameBlockIds(MarkdownBlockNode a, MarkdownBlockNode b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.blockId != b.blockId) {
    return false;
  }
  final Iterator<MarkdownBlockNode> nested = _blocksWithOwnIds(b).iterator;
  for (final MarkdownBlockNode child in _blocksWithOwnIds(a)) {
    if (!nested.moveNext() || !holdSameBlockIds(child, nested.current)) {
      return false;
    }
  }
  return !nested.moveNext();
}

/// Adds the ids [block] and the blocks nested in it hold to [ids].
void addBlockIds(MarkdownBlockNode block, Set<String> ids) {
  ids.add(block.blockId);
  for (final MarkdownBlockNode child in _blocksWithOwnIds(block)) {
    addBlockIds(child, ids);
  }
}

bool _holdsAnyBlockId(MarkdownBlockNode block, Set<String> ids) {
  assert(() {
    _blockIdReads.current?.count++;
    return true;
  }());
  return ids.contains(block.blockId) ||
      _blocksWithOwnIds(
        block,
      ).any((MarkdownBlockNode child) => _holdsAnyBlockId(child, ids));
}

/// The blocks [block] holds, but for those an HTML block is converted to:
/// their ids are made from its own, so they are one block's when it is, and
/// a fragment left to its first reader is not read for them.
Iterable<MarkdownBlockNode> _blocksWithOwnIds(MarkdownBlockNode block) {
  if (block is HtmlBlockNode) {
    return gatheredRunBlocksOf(block) ?? const <MarkdownBlockNode>[];
  }
  return holdsChildBlockLists(block)
      ? childBlockListsOf(
          block,
        ).expand((List<MarkdownBlockNode> blocks) => blocks)
      : const <MarkdownBlockNode>[];
}

final DebugCounterSlot<DebugStepCount> _blockIdReads =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of blocks of
/// the Markdown layer, nested ones included, [writeBackFoldBlocks] read
/// inside [action] for an id a fold node would take. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countBlockIdReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _blockIdReads.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _foldWalkedBlocks =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _foldSnapshotsTaken =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _runNodeBindings =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _absorbedNodeReads =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _foldRunsBegun =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _snapshotsCarried =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _foldRunEnds =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of runs the
/// folds inside [action] ended: each one's tree finished, filtered and
/// mapped, whatever the walk fed before it. Counted in debug builds only.
@visibleForTesting
(T, int) countFoldRunEnds<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldRunEnds.run(counter, action);
  return (result, counter.count);
}

void _noteRunEnd() {
  assert(() {
    _foldRunEnds.current?.count++;
    return true;
  }());
}

/// Runs [action] and returns its result paired with the number of
/// snapshots a fold inside [action] carried from a previous fold's table
/// into its own ([HtmlFoldSnapshot]): a table reads the previous one's
/// snapshots and carries each one when it is first read. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countSnapshotsCarried<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _snapshotsCarried.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of runs the
/// folds inside [action] began from base, each with a builder fed from the
/// block that started it; a run discarded when its one block maps back to
/// its own node counts too. Counted in debug builds only.
@visibleForTesting
(T, int) countFoldRunsBegun<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldRunsBegun.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of
/// fold-layer nodes the folds inside [action] bound to their runs afresh
/// ([HtmlRunAttachment]): a node a resumed run converts to the node the
/// previous fold bound at its place keeps that binding and is not counted.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countRunNodeBindings<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _runNodeBindings.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of nodes the
/// folds inside [action] read to place the headings their runs hold outside
/// their blocks ([HtmlRunAttachment.absorbedHeadings]), a node read again for
/// another heading counted again. Counted in debug builds only.
@visibleForTesting
(T, int) countAbsorbedNodeReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _absorbedNodeReads.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of
/// snapshots ([HtmlFoldSnapshot]) the fold took inside [action]: one at
/// each boundary inside a run that started at the top level, none at base.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countFoldSnapshots<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldSnapshotsTaken.run(counter, action);
  return (result, counter.count);
}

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
/// once, when a run first needs it, or [sourceFrom] as well, which gives
/// the source from an offset on: the fold then reads the source from the
/// first block it walks on ([FoldSource.window]), and the whole only where
/// a run reads before it.
({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) foldMarkdownLayer(
  List<MarkdownBlockNode> markdownLayer, {
  required MarkdownOptions options,
  String? source,
  String Function()? sourceOf,
  String Function(int offset)? sourceFrom,
  required bool Function(int index) holdsRawHtml,
  required String Function() nextId,
  bool controlFree = false,
  bool mapRuns = true,
  @visibleForTesting bool atomicFeeding = true,
}) => _HtmlFoldWalk(
  markdownLayer,
  options: options,
  sourceOf: source != null ? () => source : sourceOf!,
  sourceFrom: sourceFrom,
  holdsRawHtml: holdsRawHtml,
  nextId: nextId,
  controlFree: controlFree,
  mapRuns: mapRuns,
  atomicFeeding: atomicFeeding,
).fold();

/// The fold of a Markdown layer an edit changed ([refoldMarkdownLayer]):
/// the fold layer and its run index, and the range of the fold layer the
/// refold built, from `foldStart` to `previousFoldEnd` in the previous
/// fold layer and to `foldEnd` in this one; the fold layer outside it is
/// the previous one, moved past the edit.
///
/// `absorbsHeadings` tells whether a run of that range took a heading into
/// the inline content of an element, as a `<summary>` does
/// ([HtmlRunAttachment.absorbedHeadings]), left one out of its blocks at a
/// budget, or dropped one whose tag it has no place for. The fold reads such
/// a heading from the Markdown layer, which does not hold the slug the
/// document gives it, so the slugs are recomputed.
typedef HtmlRefold = ({
  List<MarkdownBlockNode> blocks,
  HtmlRunIndex runIndex,
  int foldStart,
  int previousFoldEnd,
  int foldEnd,
  Map<List<MarkdownBlockNode>, KnownChildEnds>? childEnds,
  bool absorbsHeadings,
});

/// Folds [layer], the Markdown layer of a document an edit changed, from
/// the fold of the previous document ([previousBlocks], its fold layer,
/// and [previousRunIndex]), as [foldMarkdownLayer] folds it whole.
///
/// The blocks before [editIndex] are the previous ones, and so are those
/// from [convergeIndex] on, each at its previous index plus [indexShift]
/// and moved by [offsetDelta] and [lineDelta]. The fold restores the
/// previous fold's state at the last boundary at or before [editIndex]
/// that holds a snapshot inside the run around the edit
/// ([HtmlTreeBuilder.resumeRun]), or starts at base before the edit's
/// block or the run's first. It walks the new blocks from there and on
/// past [convergeIndex] until its state equals the previous fold's at the
/// corresponding previous boundary: both at base, or the same builder
/// state ([HtmlRunBuilderState.sameAs]); else to the end.
///
/// The fold layer is the previous fold's nodes before the refolded range,
/// the refolded nodes, and the previous fold's nodes after it, moved: a
/// Markdown block of [previousMarkdownLayer], the previous document's
/// Markdown layer, is taken from [layer], which holds it moved. A run
/// that converged off base takes the previous run's tree after the
/// convergence boundary ([HtmlTreeBuilder.endRunConverged]); each closed
/// unit it shares with the previous tree converts through its memo, so the
/// run is reconverted where it changed. When the converged run's builder
/// repaired its tree, the run is refolded from its start instead.
///
/// [source] is the normalized source of [layer]; a caller that holds it in
/// pieces passes [sourceOf] instead, which the fold calls once, when a run
/// first needs it, or [sourceFrom] as well ([foldMarkdownLayer]).
///
/// With [keepsBindings], a run resumed from a snapshot keeps the previous
/// fold's node at each place before its last where it converts to the
/// node that fold bound there ([_HtmlFoldWalk._attachRunNodes]): a stream
/// publishes the nodes it settled as they were, so its later folds keep
/// them. An edit binds each node afresh, as its reconcile pairs them with
/// the previous document's.
HtmlRefold refoldMarkdownLayer(
  List<MarkdownBlockNode> layer, {
  required MarkdownOptions options,
  String? source,
  String Function()? sourceOf,
  String Function(int offset)? sourceFrom,
  required bool Function(int index) holdsRawHtml,
  required String Function() nextId,
  bool controlFree = false,
  required List<MarkdownBlockNode> previousBlocks,
  required List<MarkdownBlockNode> previousMarkdownLayer,
  required HtmlRunIndex previousRunIndex,
  required int editIndex,
  required int convergeIndex,
  required int indexShift,
  required int offsetDelta,
  required int lineDelta,
  bool keepsBindings = false,
}) {
  HtmlRefold? attempt({required bool resume}) =>
      _HtmlFoldWalk(
        layer,
        options: options,
        sourceOf: source != null ? () => source : sourceOf!,
        sourceFrom: sourceFrom,
        holdsRawHtml: holdsRawHtml,
        nextId: nextId,
        controlFree: controlFree,
        mapRuns: true,
        atomicFeeding: true,
      )._refold(
        previousBlocks: previousBlocks,
        previousMarkdownLayer: previousMarkdownLayer,
        previous: previousRunIndex,
        editIndex: editIndex,
        convergeIndex: convergeIndex,
        indexShift: indexShift,
        offsetDelta: offsetDelta,
        lineDelta: lineDelta,
        resume: resume,
        keepsBindings: keepsBindings,
      );
  return attempt(resume: true) ?? attempt(resume: false)!;
}

/// The fold of a stream's Markdown layer: the layer, its fold layer and
/// the run index, whose snapshots are the stream's fold cursor.
typedef HtmlStreamFold = ({
  List<MarkdownBlockNode> layer,
  List<MarkdownBlockNode> blocks,
  HtmlRunIndex runIndex,
});

/// Folds [layer], the Markdown layer of a streamed document, from the fold
/// of the layer the stream folded last ([previous]), as [foldMarkdownLayer]
/// folds it whole.
///
/// The first [kept] blocks of [layer] are those of [previous]'s layer, and
/// so is every block after them that is the same node at the same index:
/// the fold goes on from the first block that is not, from the snapshot of
/// the run open there ([refoldMarkdownLayer]) or from base, and the fold
/// layer before it is [previous]'s. With no [previous], every block before
/// [kept] is at base, a block the fold maps to itself. A layer equal to
/// [previous]'s is [previous] itself.
///
/// [sourceOf] gives the stream's normalized source and [sourceFrom] that
/// source from an offset on, which the fold reads from the first block it
/// walks on ([foldMarkdownLayer]).
HtmlStreamFold foldStreamLayer(
  List<MarkdownBlockNode> layer, {
  required HtmlStreamFold? previous,
  required int kept,
  required MarkdownOptions options,
  required String Function() sourceOf,
  required String Function(int offset) sourceFrom,
  required bool Function(int index) holdsRawHtml,
  required String Function() nextId,
}) => walkStreamLayer(
  layer,
  previous: previous,
  kept: kept,
  options: options,
  sourceOf: sourceOf,
  sourceFrom: sourceFrom,
  holdsRawHtml: holdsRawHtml,
  nextId: nextId,
).end();

/// Has the settle loop of a stream end every run left open at the end of its
/// layer, so tests can compare the ids and the settled blocks of a stream
/// that leaves one open ([HtmlStreamWalk.endIsKnown]) with those of one that
/// ends it. Package-internal: the library exports only the controller.
@visibleForTesting
bool debugEndRunsForSettle = false;

/// Walks [layer] as [foldStreamLayer] folds it, and leaves the run open at
/// its end open. The cost of ending a run grows with the run, so where the
/// end is known without ending it ([HtmlStreamWalk.endIsKnown]) the settle
/// loop of a stream reads the walk ([HtmlStreamWalk.resumesAt]), and the
/// fold of the document the stream publishes goes on from it
/// ([HtmlStreamWalk.complete]) and ends the run once.
HtmlStreamWalk walkStreamLayer(
  List<MarkdownBlockNode> layer, {
  required HtmlStreamFold? previous,
  required int kept,
  required MarkdownOptions options,
  required String Function() sourceOf,
  required String Function(int offset) sourceFrom,
  required bool Function(int index) holdsRawHtml,
  required String Function() nextId,
}) {
  int from = kept;
  if (previous != null) {
    final List<MarkdownBlockNode> was = previous.layer;
    final int common = layer.length < was.length ? layer.length : was.length;
    while (from < common && identical(layer[from], was[from])) {
      from++;
    }
    if (from == layer.length && from == was.length) {
      return HtmlStreamWalk._(layer, previous, null, from, null);
    }
  }
  if (previous == null || previous.runIndex.isEmpty) {
    // At base where the blocks the stream holds unchanged end: the walk of
    // what follows, after those blocks as they are.
    final _HtmlFoldWalk walk = _HtmlFoldWalk(
      from == 0 ? layer : layer.sublist(from),
      options: options,
      sourceOf: sourceOf,
      sourceFrom: sourceFrom,
      holdsRawHtml: (int index) => holdsRawHtml(from + index),
      nextId: nextId,
      controlFree: false,
      mapRuns: true,
      atomicFeeding: true,
    ).._walkBlocks(0);
    return HtmlStreamWalk._(layer, previous, walk, from, null);
  }
  final _HtmlFoldWalk walk = _HtmlFoldWalk(
    layer,
    options: options,
    sourceOf: sourceOf,
    sourceFrom: sourceFrom,
    holdsRawHtml: holdsRawHtml,
    nextId: nextId,
    controlFree: false,
    mapRuns: true,
    atomicFeeding: true,
  );
  final _RefoldWindow window = walk._place(
    previousBlocks: previous.blocks,
    previous: previous.runIndex,
    editIndex: from,
    previousLength: previous.layer.length,
    resume: true,
    keepsBindings: true,
  );
  walk._walkBlocks(window.begin);
  return HtmlStreamWalk._(layer, previous, walk, 0, window);
}

/// The walk of a stream's Markdown layer up to its end, with the run open
/// there still open ([walkStreamLayer]).
final class HtmlStreamWalk {
  HtmlStreamWalk._(
    this._layer,
    this._previous,
    this._walk,
    this._base,
    this._window,
  );

  List<MarkdownBlockNode> _layer;

  /// The fold the walk went on from.
  final HtmlStreamFold? _previous;

  /// The walk, or `null` when the layer is [_previous]'s.
  final _HtmlFoldWalk? _walk;

  /// The index in the layer of the first block of [_walk]'s.
  final int _base;

  /// Where the walk began in [_previous], or `null` when it began at base
  /// after [_base] blocks no run touches.
  final _RefoldWindow? _window;

  /// How many blocks the layer holds.
  int get length => _layer.length;

  /// Whether the walk holds an open run whose end is known without ending
  /// it, but for the tree it gives: the run's conversion takes one id, no
  /// budget stops it, and the run keeps the snapshots it took
  /// ([_HtmlFoldWalk._addsNoId], [_HtmlFoldWalk._mostInlines]). The walk
  /// answers [resumesAt] and [complete] only while this holds.
  bool get endIsKnown {
    final _HtmlFoldWalk? walk = _walk;
    return walk != null &&
        !debugEndRunsForSettle &&
        walk._addsNoId &&
        walk._mostInlines <= walk.options.effectiveBudgets.maxHtmlInlines &&
        walk._builder!.opensOnlyFormatting;
  }

  /// Makes the source the walk reads, while the stream holds the text of
  /// the blocks walked. Settling them lets that text go: made after it, the
  /// source would copy the whole buffer, and the stream would keep the text
  /// of every block it settles from then on.
  void holdSource() => _walk!.source;

  /// Whether the fold can go on from the boundary before Markdown-layer
  /// block [index], as [HtmlRunIndex.resumesAt] answers for the fold of
  /// the layer. The run is open from a boundary before those the settle
  /// loop asks about, so the fold goes on from those the walk took its state
  /// at. It takes none at the layer's end, where a block after it can still
  /// change what the last one feeds, nor between the parts of a block its
  /// raw tags split, which it feeds as one.
  bool resumesAt(int index) {
    assert(holdsOpenAt(index));
    return _walk!._openRunResumesAt(index);
  }

  /// Whether the open run was open before the boundary before
  /// Markdown-layer block [index], or before the layer's end.
  bool holdsOpenAt(int index) =>
      endIsKnown && index > _window!.windowStart && index <= length;

  /// Whether [layer] starts with the blocks the walk walked, so that the
  /// walk can go on to its end.
  bool goesOnTo(List<MarkdownBlockNode> layer) {
    if (layer.length < length) {
      return false;
    }
    for (int i = 0; i < length; i++) {
      if (!identical(layer[i], _layer[i])) {
        return false;
      }
    }
    return true;
  }

  /// The fold of [layer], which the walk goes on to ([goesOnTo]), made by
  /// ending the run where [layer] ends.
  HtmlStreamFold complete(
    List<MarkdownBlockNode> layer, {
    required bool Function(int index) holdsRawHtml,
  }) {
    assert(endIsKnown && goesOnTo(layer));
    final _HtmlFoldWalk walk = _walk!;
    final int walked = length;
    if (layer.length > walked) {
      if (!walk.feedsFinalNewline) {
        // The last block walked, a top-level leaf, has another after it.
        walk._builder!.feedLineFeedAfter(_layer.last.span.endOffset);
      }
      walk
        .._takeLayer(layer, holdsRawHtml)
        .._walkBlocks(walked);
      _layer = layer;
      return end();
    }
    final HtmlStreamFold fold = end();
    assert(() {
      final _EndedRun run = walk._runs.single;
      return !run.restOmitted &&
          run.oneIdInlines != null &&
          run.oneIdInlines! <= walk._mostInlines;
    }(), 'the run ends as the walk said it would');
    return fold;
  }

  /// Ends the open run where the walk's layer ends, and gives the layer's
  /// fold.
  HtmlStreamFold end() {
    final _HtmlFoldWalk? walk = _walk;
    final HtmlStreamFold? previous = _previous;
    if (walk == null) {
      return previous!;
    }
    walk._endOpenRun();
    final _RefoldWindow? window = _window;
    if (window == null) {
      if (walk._runs.isEmpty) {
        return (layer: _layer, blocks: _layer, runIndex: HtmlRunIndex.empty);
      }
      final ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) folded =
          walk._assemble();
      return (
        layer: _layer,
        blocks: _base == 0
            ? folded.blocks
            : freezeFreshList<MarkdownBlockNode>(<MarkdownBlockNode>[
                ..._layer.take(_base),
                ...folded.blocks,
              ]),
        runIndex: folded.runIndex.shiftTopLevel(_base),
      );
    }
    final HtmlRefold refold = walk._assembleWindow(
      previousBlocks: previous!.blocks,
      previousMarkdownLayer: previous.layer,
      previous: previous.runIndex,
      windowStart: window.windowStart,
      windowEnd: _layer.length,
      foldStart: window.foldStart,
      previousFoldEnd: previous.blocks.length,
      indexShift: _layer.length - previous.layer.length,
      offsetDelta: 0,
      lineDelta: 0,
    );
    return (layer: _layer, blocks: refold.blocks, runIndex: refold.runIndex);
  }
}

/// How many fold-layer nodes of [fold] have settled once the first
/// [settled] blocks of its Markdown layer have under [options]: every node
/// before the boundary after them when the stream is at base there; when a
/// top-level run is open there, every node before the run plus those of the
/// run's leading nodes that settled input alone has permanently finalized.
///
/// Inside an unfinished open run, a node settles only when:
/// - the fold kept a snapshot state at [settled] (no repair or budget stop
///   discarded the run's snapshots, and [settled] stands before a block that
///   writes content);
/// - the node lies strictly before [HtmlFoldRun.sectionFoldOffset], the
///   first fold-layer node of the run the footnote section touches;
/// - the node starts strictly before
///   [HtmlRunBuilderState.settleBarrierOffset] (the earliest open element
///   that is not a transparent anchor-free phrasing wrapper, or offset `0`
///   outside `inBody` mode or inside an open `template`);
/// - the node ends at or before both the settled Markdown boundary and any
///   open settle barrier; and
/// - at least one closed node before that horizon that holds more than
///   white space is still held back, so pending inline content, an adjacent
///   non-unit group merge, or a budget omission notice on the last node
///   before the barrier never mutates an already settled node. White space,
///   as the line feed between two blocks that an open `<code>` keeps, does
///   not count: what follows can leave it no node, and then the node before
///   it is the run's last.
///
/// Scan work starts from [alreadySettled], the caller's existing settled
/// prefix length; when no snapshot state stands at [settled], the count is
/// `run.foldStart` and the caller retains any prefix already settled. Once
/// the stream has [finished], [settled] covers the Markdown layer and every
/// fold-layer node has settled.
int settledFoldCount(
  HtmlStreamFold fold,
  int settled, {
  required MarkdownOptions options,
  bool finished = false,
  int alreadySettled = 0,
}) {
  final HtmlRunIndex runIndex = fold.runIndex;
  if (runIndex.isEmpty) {
    return settled;
  }
  final List<MarkdownBlockNode> layer = fold.layer;
  if (finished) {
    assert(settled == layer.length, 'a finished stream settles every block');
    return fold.blocks.length;
  }
  HtmlFoldRun? run = runIndex._topRunAround(settled);
  if (run == null && settled >= layer.length) {
    for (int i = runIndex.runs.length - 1; i >= 0; i--) {
      final HtmlFoldRun reaching = runIndex.runs[i];
      if (reaching.homePath.isEmpty &&
          reaching.markdownEnd >= layer.length &&
          reaching.markdownStart < settled) {
        run = reaching;
        break;
      }
    }
  }
  if (run == null) {
    return runIndex._foldIndexOf(settled);
  }
  final HtmlRunBuilderState? state = runIndex.snapshots.at(settled)?.state;
  if (state == null) {
    return run.foldStart;
  }
  final int boundary = layer[settled - 1].span.endOffset;
  final int? openBarrier = state.settleBarrierOffset(options);
  final int horizon = openBarrier != null && openBarrier < boundary
      ? openBarrier
      : boundary;
  final int? sectionFoldOffset = run.sectionFoldOffset;
  final int limit = sectionFoldOffset != null
      ? run.foldStart + sectionFoldOffset
      : run.foldEnd;
  final int start = alreadySettled <= run.foldStart
      ? run.foldStart
      : (alreadySettled < limit ? alreadySettled : limit);
  final List<MarkdownBlockNode> blocks = fold.blocks;
  int closed = start - run.foldStart;
  int? held;
  for (int i = start; i < limit; i++) {
    final SourceSpan span = blocks[i].span;
    if (span.endOffset > horizon ||
        (openBarrier != null && span.startOffset >= openBarrier)) {
      break;
    }
    if (!_holdsWhiteSpaceAlone(blocks[i])) {
      held = closed;
    }
    closed++;
  }
  return run.foldStart + (held ?? start - run.foldStart);
}

/// Whether [block] is a paragraph, or an HTML block of paragraphs, that holds
/// white space alone, in whatever inline elements.
bool _holdsWhiteSpaceAlone(MarkdownBlockNode block) => switch (block) {
  ParagraphNode() => block.children.every(_isWhiteSpaceAlone),
  HtmlBlockNode() =>
    rawPreResolvedHtmlFragment(block)?.blocks.every(_holdsWhiteSpaceAlone) ??
        false,
  _ => false,
};

bool _isWhiteSpaceAlone(MarkdownInlineNode node) => switch (node) {
  RawHtmlInlineNode() || SoftBreakNode() => true,
  TextNode(:final String text) || CodeSpanNode(literal: final String text) =>
    text.codeUnits.every(isHtmlAsciiWhitespace),
  EmphasisNode(:final List<MarkdownInlineNode> children) ||
  StrongNode(:final List<MarkdownInlineNode> children) ||
  StrikethroughNode(:final List<MarkdownInlineNode> children) ||
  HighlightNode(:final List<MarkdownInlineNode> children) ||
  SubscriptNode(:final List<MarkdownInlineNode> children) ||
  SuperscriptNode(:final List<MarkdownInlineNode> children) ||
  LinkNode(:final List<MarkdownInlineNode> children) ||
  KbdInlineNode(:final List<MarkdownInlineNode> children) ||
  AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
  AnchorInlineNode(
    :final List<MarkdownInlineNode> children,
  ) => children.every(_isWhiteSpaceAlone),
  HardBreakNode() ||
  ImageNode() ||
  MathInlineNode() ||
  FootnoteRefNode() ||
  PictureInlineNode() ||
  InlineBreakNode() => false,
};

/// The ids of the Markdown parts the blocks of a run's range hold: each
/// leaf block, and each paragraph and heading, at any depth. The set is
/// made when a lookup first asks.
final class _RunPartIds {
  _RunPartIds(this._siblings, this._start, this._end);

  final List<MarkdownBlockNode> _siblings;
  final int _start;
  final int _end;
  Set<String>? _ids;
  bool? _holdsHeading;

  /// Whether a block of the run's range holds a heading, at any depth:
  /// read once, when a lookup first asks.
  bool holdsHeading() => _holdsHeading ??= () {
    for (int i = _start; i < _end; i++) {
      if (blockContainsHeading(_siblings[i])) {
        return true;
      }
    }
    return false;
  }();

  /// Whether [block] is one of the run's Markdown parts, by its id.
  bool holds(MarkdownBlockNode block) =>
      (_ids ??= _make()).contains(block.blockId);

  Set<String> _make() {
    final Set<String> ids = <String>{};
    void collect(MarkdownBlockNode block) {
      bool holds = false;
      for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
        holds = true;
        list.forEach(collect);
      }
      if (!holds || block is ParagraphNode || block is HeadingNode) {
        ids.add(block.blockId);
      }
    }

    for (int i = _start; i < _end; i++) {
      collect(_siblings[i]);
    }
    return ids;
  }
}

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

  /// Whether the running run took the back references of [block], a footnote
  /// definition, with its last paragraph.
  bool fedBackrefs = false;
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
  Object? lineage,
  List<MarkdownBlockNode> converted,
  int? sectionFoldOffset,
  int? oneIdInlines,
  bool holdsIds,
});

/// Where a walk that goes on from a previous fold is placed: the first
/// Markdown-layer block it folds again and its fold-layer index, and the
/// block it walks first, past the ones a snapshot stands for.
typedef _RefoldWindow = ({int windowStart, int foldStart, int begin});

/// One fold of a Markdown layer.
final class _HtmlFoldWalk {
  _HtmlFoldWalk(
    this.layer, {
    required this.options,
    required String Function() sourceOf,
    String Function(int offset)? sourceFrom,
    required this.holdsRawHtml,
    required this.nextId,
    required this.controlFree,
    required this.mapRuns,
    required this.atomicFeeding,
  }) : _sourceFrom = sourceFrom,
       feedsFinalNewline = githubSurfaceFacts(
         options.githubSurface,
       ).feedsFinalNewline,
       _sourceOf = sourceOf;

  /// The layer, which a walk that stopped at its end can go on past
  /// ([_takeLayer]).
  List<MarkdownBlockNode> layer;
  final MarkdownOptions options;
  final String Function() _sourceOf;
  final String Function(int offset)? _sourceFrom;

  /// The first top-level block the walk walked.
  int _firstWalked = -1;

  /// The normalized source, made when a run first needs it: from the first
  /// block the walk walked on, when the caller gives the source from an
  /// offset ([_sourceFrom]), so that a fold that goes on past blocks it
  /// does not walk reads none of their text; the whole source otherwise.
  /// The block parser reads a last line with no line feed as if it had
  /// one, and an HTML block's literal holds it, so the source ends with one
  /// ([FoldSource.addedLineEnd]).
  late final FoldSource source = () {
    final String Function(int offset)? from = _sourceFrom;
    if (from != null && _firstWalked < layer.length) {
      final SourceSpan span = layer[_firstWalked].span;
      return FoldSource.window(
        from(span.startOffset),
        offset: span.startOffset,
        line: span.startLine,
        whole: _sourceOf,
      )..anchors = layer;
    }
    return FoldSource(_sourceOf())..anchors = layer;
  }();
  bool Function(int index) holdsRawHtml;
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

  /// The HTML blocks the running run fed, a list of the run's own: the
  /// run's snapshots hold it.
  List<HtmlBlockNode> _runHtmlBlocks = <HtmlBlockNode>[];

  /// The top-level index of the block the running run started at.
  int _runStart = 0;

  /// The running run's lineage ([HtmlFoldRunTree.lineage]): its own for a
  /// run the walk began, the snapshot's for a run it resumed.
  Object _lineage = Object();

  /// The lineage a run the walk begins at top-level block [_continuedFrom]
  /// takes in place of its own: the previous fold's run, when a refold
  /// walks that run again from its start.
  Object? _continuedLineage;
  int _continuedFrom = -1;

  /// The snapshots the running run took, each with the index of the block
  /// it stands before; the run keeps them when it ends with the tree its
  /// builder built and no budget stopped its conversion.
  List<int> _runSnapshotKeys = <int>[];
  List<HtmlFoldSnapshot> _runSnapshotValues = <HtmlFoldSnapshot>[];

  /// For a run resumed from a previous fold's snapshot, that fold's
  /// snapshots of the run before the one it resumed from, and those after
  /// the boundary it converged at, each carried into this fold when the
  /// fold's table is made.
  _SnapshotStretch? _runEarlier;
  _SnapshotStretch? _runLater;

  /// The builder state the running run took at the boundary the walk last
  /// stood on, or `null` when it took none there.
  HtmlRunBuilderState? _boundaryState;

  /// The snapshots of the runs that ended and kept theirs, in order.
  final List<_SnapshotStretch> _snapshotStretches = <_SnapshotStretch>[];

  /// Whether the running run was resumed from a previous parse's snapshot.
  bool _resumed = false;

  /// The previous fold layer and the range of it the run the walk resumed
  /// mapped to, while the walk is in that run, when the refold keeps the
  /// previous fold's bindings ([refoldMarkdownLayer]'s `keepsBindings`).
  ({
    List<MarkdownBlockNode> blocks,
    int start,
    int end,
    List<MarkdownBlockNode> converted,
  })?
  _resumedNodes;

  /// Whether ending the running run here would take one id, the run's own,
  /// and need no more of `MarkdownBudgets.maxHtmlBlocks` than the previous
  /// fold's end of it, which no budget stopped, since a stream goes on from
  /// no snapshot of a run one stopped. That end took one id
  /// ([HtmlFoldRun.oneIdInlines]), only formatting elements were open at
  /// the snapshot the run resumed from, none of which keeps white space
  /// ([HtmlTreeBuilder.keepsWhiteSpace]), so what is written around a
  /// container takes nothing, and every block fed since stands in the tree
  /// as an element of its own that converts to that block. Where the end
  /// holds a node whose id it made ([_heldIds]), no block fed since has raw
  /// tags: the sanitizer can unwrap an element of one, and the run's tree is
  /// then built again from new elements, which convert with no memo and make
  /// that id again.
  bool _addsNoId = false;

  /// Whether the previous fold's end of the running run holds a node whose
  /// id an end of the run made ([HtmlFoldRun.holdsIds]).
  bool _heldIds = false;

  /// While [_addsNoId] holds, the most inlines ending the running run here
  /// can admit to `MarkdownBudgets.maxHtmlInlines`: those the previous
  /// fold's end of it admitted, one for the line feed that end may have
  /// left out, and those each block fed since can take: one for the line
  /// feed after it, and those of the wrappers the open elements put around
  /// its inline content.
  int _mostInlines = 0;

  /// Asked at each top-level boundary from where the walk starts: answers
  /// `true` to stop the walk there.
  bool Function(int index)? _onBoundary;

  /// The Markdown containers the walk holds open, outermost first.
  final List<_OpenContainer> _open = <_OpenContainer>[];

  /// The index of the last top-level block that writes anything: the one
  /// after which the surface may leave out the line feed.
  int _lastFed = -1;

  /// The top-level index of the block the walk is in.
  int _top = 0;

  final List<_EndedRun> _runs = <_EndedRun>[];

  /// Whether a run's conversion bound a heading element of its tree, or moved
  /// a node before its table.
  bool _convertsHeadings = false;

  /// Whether a run the walk mapped took a heading into no block
  /// (`absorbsHeadings` of [HtmlRefold]).
  bool _absorbsHeadings = false;

  /// Whether the walk is currently feeding [FootnoteSectionNode].
  bool _walkingFootnoteSection = false;

  /// The child lists the runs' conversions made that share children with
  /// the lists of the previous fold, with what each knows of them
  /// ([KnownChildEnds]); `null` while there are none.
  Map<List<MarkdownBlockNode>, KnownChildEnds>? _childEnds;

  ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) fold() {
    _walkFrom(0);
    return _assemble();
  }

  /// Walks the top-level blocks from [start], ending the running run where
  /// the document ends, unless [_onBoundary] stops the walk first.
  void _walkFrom(int start) {
    if (_walkBlocks(start)) {
      _endOpenRun();
    }
  }

  /// Ends the running run, when there is one, where the document ends.
  void _endOpenRun() {
    if (_running) {
      _endRun(atDocumentEnd: true);
    }
  }

  /// Gives a walk that stopped at the end of its layer [next], a layer that
  /// starts with the blocks it walked, and what to ask of [next]'s blocks.
  void _takeLayer(
    List<MarkdownBlockNode> next,
    bool Function(int index) nextHoldsRawHtml,
  ) {
    layer = next;
    holdsRawHtml = nextHoldsRawHtml;
    source.anchors = next;
  }

  /// Walks the top-level blocks from [start], the end of the last walk or
  /// where the first one begins, and leaves the running run open: whether
  /// the walk reached the document's end, [_onBoundary] not stopping it.
  bool _walkBlocks(int start) {
    if (_firstWalked < 0) {
      _firstWalked = start;
    }
    final int count = layer.length;
    assert(() {
      for (int i = 0; i < count - 1; i++) {
        if (layer[i] is FootnoteSectionNode) {
          return false;
        }
      }
      return true;
    }(), 'the block parser puts the footnote section last');
    _lastFed = _lastWritingBlock();
    for (int i = start; i < count; i = _top + 1) {
      _top = i;
      _boundaryState = null;
      if (_running) {
        _snapshotBoundary(i);
      }
      final bool Function(int index)? stop = _onBoundary;
      if (stop != null && stop(i)) {
        return false;
      }
      // The fragments of an open block its raw tags split hold raw HTML
      // whatever bit their blocks carry.
      final ({int size, MarkdownBlockNode feed})? group = foldSplitGroupAt(
        layer,
        i,
      );
      if (!_running && group == null && !holdsRawHtml(i)) {
        continue;
      }
      assert(() {
        _foldWalkedBlocks.current?.count++;
        return true;
      }());
      final int last = i + (group?.size ?? 1) - 1;
      _walk(
        layer[i],
        trailingNewline: last != _lastFed || feedsFinalNewline,
        group: group,
      );
    }
    return true;
  }

  /// Whether the running run took a snapshot at the boundary before
  /// top-level block [index] that a longer layer's fold can go on from.
  bool _openRunResumesAt(int index) {
    final List<int> keys = _runSnapshotKeys;
    int lo = 0;
    int hi = keys.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (keys[mid] < index) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return (lo < keys.length && keys[lo] == index) ||
        (_runEarlier?.resumesAt(index) ?? false);
  }

  /// Takes the running run's snapshot at the boundary before top-level
  /// block [index], when the run started at the top level, the walk holds
  /// no container open, a block that writes something comes after the
  /// boundary (so the blocks before it were fed as they are in any longer
  /// document), and the run can resume there.
  void _snapshotBoundary(int index) {
    if (!mapRuns || _open.isNotEmpty || _seed.isNotEmpty || index > _lastFed) {
      return;
    }
    final HtmlRunBuilderState? state = _builder!.captureRunState();
    if (state == null) {
      return;
    }
    assert(() {
      _foldSnapshotsTaken.current?.count++;
      return true;
    }());
    _boundaryState = state;
    _runSnapshotKeys.add(index);
    _runSnapshotValues.add(
      HtmlFoldSnapshot._(
        runStart: _runStart,
        state: state,
        htmlBlocks: _runHtmlBlocks,
        htmlBlockCount: _runHtmlBlocks.length,
        lineage: _lineage,
      ),
    );
  }

  /// Places the walk of [layer] where it goes on from the fold [previous]
  /// of a layer of [previousLength] blocks, whose fold layer is
  /// [previousBlocks], the blocks before [editIndex] unchanged: in the run
  /// around [editIndex], resumed from a snapshot when [resume] holds and
  /// one stands, or at base before that run or the block.
  _RefoldWindow _place({
    required List<MarkdownBlockNode> previousBlocks,
    required HtmlRunIndex previous,
    required int editIndex,
    required int previousLength,
    required bool resume,
    required bool keepsBindings,
  }) {
    HtmlFoldRun? around = editIndex < previousLength
        ? previous._topRunAround(editIndex)
        : previous._runAtEnd(previousLength);
    final int windowStart;
    final int foldStart;
    if (around != null && around.homePath.isNotEmpty) {
      // The run goes on past its home, so the block that holds its home is
      // walked again, from base before it.
      windowStart = around.homePath[0];
      foldStart = around.foldHomePath[0];
      around = null;
    } else {
      windowStart = around?.markdownStart ?? editIndex;
      foldStart = around?.foldStart ?? previous._foldIndexOf(editIndex);
    }
    // A run walked again from its start goes on being the previous fold's
    // run.
    _continuedLineage = around?.lineage;
    _continuedFrom = windowStart;
    final HtmlFoldSnapshots previousSnapshots = previous.snapshots;
    int begin = windowStart;
    if (around != null && resume) {
      // The blocks before a resume point were fed as blocks with a block
      // after them that writes something, so that point is one where this
      // document has such a block too.
      final int lastWriting = _lastWritingBlock();
      final int key = previousSnapshots.lastIn(
        windowStart,
        editIndex < lastWriting ? editIndex : lastWriting,
      );
      final HtmlFoldSnapshot? from = key < 0 ? null : previousSnapshots.at(key);
      final HtmlTreeBuilder? builder = from == null
          ? null
          : HtmlTreeBuilder.resumeRun(
              from.state!,
              options: options,
              controlFree: controlFree,
            );
      if (from != null && builder != null) {
        begin = key;
        _builder = builder;
        _running = true;
        _resumed = true;
        final int? inlines = around.oneIdInlines;
        _addsNoId =
            inlines != null &&
            builder.opensOnlyFormatting &&
            !builder.keepsWhiteSpace;
        _heldIds = around.holdsIds;
        _mostInlines = (inlines ?? 0) + 1;
        _resumedNodes = !keepsBindings
            ? null
            : (
                blocks: previousBlocks,
                start: around.foldStart,
                end: around.foldEnd,
                converted: around.converted,
              );
        _seed = const <_OpenContainer>[];
        _startPath = <int>[windowStart];
        _floor = 0;
        _lastExited = null;
        _runStart = windowStart;
        _lineage = from.lineage;
        _continuedLineage = null;
        _runHtmlBlocks = from._blocksBefore();
        // The run's earlier snapshots stand for this run's tree, its copies
        // in place of the elements still open at [key], each state made
        // when first read; the walk takes the snapshot at [key] itself.
        _runSnapshotKeys = <int>[];
        _runSnapshotValues = <HtmlFoldSnapshot>[];
        _runLater = null;
        final HtmlResumedCopies? copies = builder.resumedCopies();
        if (copies != null) {
          final List<HtmlBlockNode> htmlBlocks = _runHtmlBlocks;
          final Object lineage = _lineage;
          _runEarlier = _SnapshotStretch(
            previousSnapshots,
            previousSnapshots._lowerBound(windowStart + 1),
            previousSnapshots._lowerBound(key),
            carry: (HtmlFoldSnapshot earlier) => earlier._carried(
              null,
              copies: copies,
              runStart: earlier.runStart,
              htmlBlocks: htmlBlocks,
              htmlBlockCount: earlier._htmlBlockCount,
              lineage: lineage,
            ),
          );
        } else {
          _runEarlier = null;
        }
      }
    }
    return (windowStart: windowStart, foldStart: foldStart, begin: begin);
  }

  /// [refoldMarkdownLayer]'s walk, resuming the run around the edit from a
  /// snapshot when [resume] holds; `null` when the resumed run cannot end
  /// from the snapshot's tree.
  HtmlRefold? _refold({
    required List<MarkdownBlockNode> previousBlocks,
    required List<MarkdownBlockNode> previousMarkdownLayer,
    required HtmlRunIndex previous,
    required int editIndex,
    required int convergeIndex,
    required int indexShift,
    required int offsetDelta,
    required int lineDelta,
    required bool resume,
    required bool keepsBindings,
  }) {
    final (:int windowStart, :int foldStart, :int begin) = _place(
      previousBlocks: previousBlocks,
      previous: previous,
      editIndex: editIndex,
      previousLength: layer.length - indexShift,
      resume: resume,
      keepsBindings: keepsBindings,
    );
    final HtmlFoldSnapshots previousSnapshots = previous.snapshots;
    int convergedAt = -1;
    HtmlFoldSnapshot? convergedFrom;
    _onBoundary = (int index) {
      if (index < convergeIndex) {
        return false;
      }
      final int old = index - indexShift;
      if (!_running) {
        if (previous._topRunAround(old) == null) {
          convergedAt = index;
          return true;
        }
        return false;
      }
      final HtmlRunBuilderState? state = _boundaryState;
      // Table text waiting at the boundary goes into the tree after it at
      // offsets before it, which the previous run's tree holds unmoved.
      if (!_resumed || state == null || state.holdsPendingTableText) {
        return false;
      }
      final HtmlFoldSnapshot? was = previousSnapshots.at(old);
      if (was == null ||
          was.runStart != _runStart ||
          !state.sameAs(was.state!)) {
        return false;
      }
      convergedAt = index;
      convergedFrom = was;
      return true;
    };
    int windowEnd;
    int previousFoldEnd;
    try {
      _walkFrom(begin);
      _onBoundary = null;
      final HtmlFoldSnapshot? was = convergedFrom;
      if (was != null) {
        final HtmlFoldRun run = previous._topRunAround(
          convergedAt - indexShift,
        )!;
        _noteRunEnd();
        final ({HtmlTree tree, bool kept, HtmlRunConvergence convergence})
        ended = _builder!.endRunConverged(
          was.state!,
          run.tree,
          offsetDelta: offsetDelta,
          lineDelta: lineDelta,
          boundaryOffset: layer[convergedAt].span.startOffset - offsetDelta,
          movedLayer: (
            from: previousMarkdownLayer,
            to: layer,
            first: convergedAt - indexShift,
            indexShift: indexShift,
          ),
        );
        final List<HtmlElement> spliced = _builder!.takeFlowSplices();
        _builder = null;
        _running = false;
        if (!ended.kept) {
          return null;
        }
        windowEnd = run.markdownEnd + indexShift;
        previousFoldEnd = run.foldEnd;
        // The run's one list of fed HTML blocks, which its snapshots hold,
        // goes on with the previous run's.
        final int fedAtBoundary = _runHtmlBlocks.length;
        final List<HtmlBlockNode> blocks = _runHtmlBlocks
          ..addAll(was._blocksAfter(offsetDelta, lineDelta));
        // The previous run's states after the boundary stand for this run's,
        // its elements there being this run's.
        // Each state is made when first read.
        final HtmlRunConvergence convergence = ended.convergence;
        final int runStart = _runStart;
        final Object lineage = _lineage;
        final int wasCount = was._htmlBlockCount;
        _runLater = _SnapshotStretch(
          previousSnapshots,
          previousSnapshots._lowerBound(convergedAt - indexShift + 1),
          previousSnapshots._lowerBound(run.markdownEnd),
          keyShift: indexShift,
          carry: (HtmlFoldSnapshot later) => later._carried(
            convergence.translate,
            runStart: runStart,
            htmlBlocks: blocks,
            htmlBlockCount: fedAtBoundary + later._htmlBlockCount - wasCount,
            lineage: lineage,
          ),
        );
        _top = windowEnd - 1;
        _mapRun(
          ended.tree,
          depth: 0,
          siblings: layer,
          start: windowStart,
          end: windowEnd,
          kept: true,
        );
        releaseFlowSplices(spliced);
      } else if (convergedAt >= 0) {
        windowEnd = convergedAt;
        previousFoldEnd = previous._foldIndexOf(convergedAt - indexShift);
      } else {
        windowEnd = layer.length;
        previousFoldEnd = previousBlocks.length;
      }
    } finally {
      _onBoundary = null;
    }
    return _assembleWindow(
      previousBlocks: previousBlocks,
      previousMarkdownLayer: previousMarkdownLayer,
      previous: previous,
      windowStart: windowStart,
      windowEnd: windowEnd,
      foldStart: foldStart,
      previousFoldEnd: previousFoldEnd,
      indexShift: indexShift,
      offsetDelta: offsetDelta,
      lineDelta: lineDelta,
    );
  }

  /// The fold of [layer] from the fold [previous]: its fold layer
  /// [previousBlocks] before [foldStart], the walk's runs over [layer]'s
  /// blocks from [windowStart] to [windowEnd], and [previousBlocks] from
  /// [previousFoldEnd] on, moved.
  HtmlRefold _assembleWindow({
    required List<MarkdownBlockNode> previousBlocks,
    required List<MarkdownBlockNode> previousMarkdownLayer,
    required HtmlRunIndex previous,
    required int windowStart,
    required int windowEnd,
    required int foldStart,
    required int previousFoldEnd,
    required int indexShift,
    required int offsetDelta,
    required int lineDelta,
  }) {
    final HtmlFoldSnapshots previousSnapshots = previous.snapshots;
    final List<HtmlFoldRun?> refolded = List<HtmlFoldRun?>.filled(
      _runs.length,
      null,
    );
    final List<MarkdownBlockNode> window = _rebuildList(
      layer,
      <int>[for (int r = 0; r < _runs.length; r++) r],
      level: 0,
      foldPath: const <int>[],
      into: refolded,
      from: windowStart,
      to: windowEnd,
      foldBase: foldStart,
    );
    final int foldEnd = foldStart + window.length;
    final int foldShift = foldEnd - previousFoldEnd;
    final int previousEnd = windowEnd - indexShift;
    final List<MarkdownBlockNode> blocks = <MarkdownBlockNode>[
      ...previousBlocks.take(foldStart),
      ...window,
      ..._movedAfterWindow(
        previousBlocks,
        previousMarkdownLayer,
        previous,
        foldStart: previousFoldEnd,
        markdownStart: previousEnd,
        indexShift: indexShift,
        offsetDelta: offsetDelta,
        lineDelta: lineDelta,
      ),
    ];
    List<int> shiftPath(List<int> path, int by) => by == 0
        ? path
        : List<int>.unmodifiable(<int>[path[0] + by, ...path.skip(1)]);
    final List<HtmlFoldRun> runs = <HtmlFoldRun>[
      for (final HtmlFoldRun run in previous.runs)
        if (run.homePath.isEmpty
            ? run.markdownEnd <= windowStart
            : run.homePath[0] < windowStart)
          run,
      for (final HtmlFoldRun? run in refolded) ?run,
      for (final HtmlFoldRun run in previous.runs)
        if (run.homePath.isEmpty
            ? run.markdownStart >= previousEnd
            : run.homePath[0] >= previousEnd)
          run.homePath.isEmpty
              ? HtmlFoldRun(
                  homePath: run.homePath,
                  foldHomePath: run.foldHomePath,
                  markdownStart: run.markdownStart + indexShift,
                  markdownEnd: run.markdownEnd + indexShift,
                  foldStart: run.foldStart + foldShift,
                  foldEnd: run.foldEnd + foldShift,
                  tree: run.tree,
                  restOmitted: run.restOmitted,
                  lineage: run.lineage,
                  converted: run.converted,
                  sectionFoldOffset: run.sectionFoldOffset,
                  oneIdInlines: run.oneIdInlines,
                  holdsIds: run.holdsIds,
                )
              : HtmlFoldRun(
                  homePath: shiftPath(run.homePath, indexShift),
                  foldHomePath: shiftPath(run.foldHomePath, foldShift),
                  markdownStart: run.markdownStart,
                  markdownEnd: run.markdownEnd,
                  foldStart: run.foldStart,
                  foldEnd: run.foldEnd,
                  tree: run.tree,
                  restOmitted: run.restOmitted,
                  lineage: run.lineage,
                  converted: run.converted,
                  sectionFoldOffset: run.sectionFoldOffset,
                  oneIdInlines: run.oneIdInlines,
                  holdsIds: run.holdsIds,
                ),
    ];
    // The previous snapshots before the window, the window's, and the
    // previous ones after it, shifted.
    final bool moved = indexShift != 0 || offsetDelta != 0 || lineDelta != 0;
    final HtmlFoldSnapshots table = _SnapshotStretch.table(<_SnapshotStretch>[
      _SnapshotStretch(
        previousSnapshots,
        0,
        previousSnapshots._lowerBound(windowStart),
      ),
      ..._snapshotStretches,
      _SnapshotStretch(
        previousSnapshots,
        previousSnapshots._lowerBound(previousEnd),
        previousSnapshots.length,
        keyShift: indexShift,
        carry: moved
            ? (HtmlFoldSnapshot snapshot) =>
                  snapshot._shifted(indexShift, offsetDelta, lineDelta)
            : null,
      ),
    ]);
    return (
      // With no run left, the headings outside the window are still the
      // previous fold layer's, which hold the slugs a slug pass gave them;
      // the Markdown layer's can lack them.
      blocks: freezeFreshList<MarkdownBlockNode>(blocks),
      runIndex: runs.isEmpty
          ? HtmlRunIndex.empty
          : HtmlRunIndex._(
              List<HtmlFoldRun>.unmodifiable(runs),
              convertsHeadings: previous.convertsHeadings || _convertsHeadings,
              snapshots: table,
            ),
      foldStart: foldStart,
      previousFoldEnd: previousFoldEnd,
      foldEnd: foldEnd,
      childEnds: _childEnds,
      absorbsHeadings: _absorbsHeadings,
    );
  }

  /// The nodes of [previousBlocks] from [foldStart] on, a boundary at base
  /// that stands before block [markdownStart] of [previousMarkdownLayer],
  /// moved by [offsetDelta] and [lineDelta]. A node the two layers share is
  /// in [layer] moved, [indexShift] places on from its place there, and is
  /// taken from it; a run's node, a container rebuilt around a run and a
  /// heading a slug pass rebuilt are the fold layer's own.
  List<MarkdownBlockNode> _movedAfterWindow(
    List<MarkdownBlockNode> previousBlocks,
    List<MarkdownBlockNode> previousMarkdownLayer,
    HtmlRunIndex previous, {
    required int foldStart,
    required int markdownStart,
    required int indexShift,
    required int offsetDelta,
    required int lineDelta,
  }) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return previousBlocks.sublist(foldStart);
    }
    final Int32List origins = foldTopLevelOrigins(
      previous,
      previousBlocks.length,
      foldStart: foldStart,
      markdownStart: markdownStart,
    );
    MarkdownBlockNode movedAt(int k) {
      final MarkdownBlockNode node = previousBlocks[foldStart + k];
      final int m = origins[k];
      if (m < 0 || !identical(node, previousMarkdownLayer[m])) {
        return shiftedFoldPart(node, offsetDelta, lineDelta);
      }
      final MarkdownBlockNode taken = layer[m + indexShift];
      assert(
        isMovedPart(taken, node, offsetDelta, lineDelta),
        'the Markdown layer moves its blocks as the edit moves the source',
      );
      return taken;
    }

    return <MarkdownBlockNode>[
      for (int k = 0; k < origins.length; k++) movedAt(k),
    ];
  }

  /// The index of the last top-level block that writes anything, or -1.
  int _lastWritingBlock() {
    for (int i = layer.length - 1; i >= 0; i--) {
      if (!_writesNothing(layer[i])) {
        return i;
      }
    }
    return -1;
  }

  static bool _writesNothing(MarkdownBlockNode block) =>
      block is FrontmatterNode ||
      (block is HtmlBlockNode && block.literal.isEmpty);

  /// Walks [block] and what it holds through [walkFoldBlock], feeding it
  /// while a run is running.
  void _walk(
    MarkdownBlockNode block, {
    required bool trailingNewline,
    bool tightParagraph = false,
    ({int size, MarkdownBlockNode feed})? group,
  }) {
    final bool section = block is FootnoteSectionNode;
    if (section) {
      _walkingFootnoteSection = true;
      _builder?.inFootnoteSection = true;
    }
    try {
      walkFoldBlock(
        block,
        trailingNewline: trailingNewline,
        tightParagraph: tightParagraph,
        group: group,
        onEnter: _enter,
        onExit: _exit,
        onLeaf: _leaf,
        onChildIndex: (int index) {
          _open.last.childIndex = index;
        },
      );
    } finally {
      if (section) {
        _walkingFootnoteSection = false;
        _builder?.inFootnoteSection = false;
      }
    }
  }

  void _enter(MarkdownBlockNode container, {bool bareStart = false}) {
    if (_running) {
      if (container is AlertNode) {
        // Inside an element its marker line can take a paragraph.
        _addsNoId = false;
      }
      _builder!.feedMarkdownContainerStart(
        container,
        bareStart: bareStart,
        alertMarker: _alertMarkerOf(container),
      );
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
      fedBackrefs: left.fedBackrefs,
    );
    if (_open.length < _floor) {
      _floor = _open.length;
    }
    _lastExited = left;
    _atBoundary();
  }

  /// The most inlines one wrapper around the inline content of [block] can
  /// take: two nodes around each inline list that holds any, and for a link,
  /// which wraps each stretch between the links of a list, one more for each
  /// of those, a raw tag counting as one.
  static int _mostWrapperSlots(MarkdownBlockNode block) {
    int slots = 0;
    void add(List<MarkdownInlineNode> list) {
      if (list.isEmpty) {
        return;
      }
      slots += 2;
      for (final MarkdownInlineNode node in list) {
        if (node is LinkNode ||
            node is AnchorInlineNode ||
            node is RawHtmlInlineNode) {
          slots++;
        }
      }
    }

    switch (block) {
      case ParagraphNode():
        add(block.children);
      case HeadingNode():
        add(block.children);
      case TableNode():
        for (final TableCellNode cell in block.headers) {
          add(cell.children);
        }
        for (final List<TableCellNode> row in block.rows) {
          for (final TableCellNode cell in row) {
            add(cell.children);
          }
        }
      default:
        break;
    }
    return slots;
  }

  /// Walks [first], a leaf block, or the first of the fragments one open
  /// block split into ([group], [foldSplitGroupAt]), which the walk feeds as
  /// that block and steps over.
  void _leaf(
    MarkdownBlockNode first, {
    required bool trailingNewline,
    required bool tightParagraph,
    ({int size, MarkdownBlockNode feed})? group,
  }) {
    final MarkdownBlockNode block = group?.feed ?? first;
    final bool isHtml = block is HtmlBlockNode;
    final bool isOpen = group != null || (!isHtml && _isOpenBlock(block));
    if (!_running) {
      if (!isHtml && !isOpen) {
        return;
      }
      if (group == null &&
          _open.isEmpty &&
          _mapsBackAlone(block, trailingNewline: trailingNewline)) {
        // Fed from base at the top level it would be at base after it, and
        // map back to its own node: no run starts there.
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
    if (_addsNoId) {
      _mostInlines += 1 + builder.formattingDepth * _mostWrapperSlots(block);
      if (isOpen) {
        // Its content converts from its elements: every text, tag and scope
        // that takes an inline is written with a character of its own.
        _mostInlines += 2 * (block.span.endOffset - block.span.startOffset);
      }
    }
    // The footnote definition [block] is the last paragraph of, whose back
    // references are fed with its content.
    final MarkdownBlockNode? holder = _open.isEmpty ? null : _open.last.block;
    final FootnoteDefinitionNode? endsDefinition =
        block is ParagraphNode &&
            holder is FootnoteDefinitionNode &&
            _open.last.childIndex == holder.children.length - 1
        ? holder
        : null;
    if (endsDefinition != null) {
      _open.last.fedBackrefs = true;
    }
    final bool own;
    if (block is HtmlBlockNode) {
      _runHtmlBlocks.add(block);
      own = builder.feedHtmlBlock(block, trailingNewline: trailingNewline);
    } else if (isOpen) {
      own = builder.feedOpenBlock(
        block,
        tightParagraph: tightParagraph,
        trailingNewline: trailingNewline,
        endsDefinition: endsDefinition,
      );
    } else {
      builder.feedClosedBlock(
        block,
        tightParagraph: tightParagraph,
        trailingNewline: trailingNewline,
        atomic: atomicFeeding,
        endsDefinition: endsDefinition,
      );
      own = false;
    }
    _addsNoId =
        _addsNoId &&
        !isHtml &&
        !(isOpen && _heldIds) &&
        builder.leafStandsWhole;
    _lastExited = null;
    if (!_running) {
      if ((own || (group != null && endsDefinition == null)) &&
          builder.isAtRunBase() &&
          !builder.holdsOverDeepList) {
        // At base again with its structure intact: the block keeps its own
        // node, and no run started. The fragments of a block whose raw tags
        // split it, fed from base and back at base after it, keep the
        // reading of the block alone, which is the inline resolver's. Off
        // base, the block starts a run whatever its own element holds, and
        // so does one with a list GitHub moves out of the item around it. A
        // footnote definition's last paragraph that split is a run too: its
        // tree says which of the fragments takes the back references.
        if (block is HtmlBlockNode) {
          htmlBlockFragmentSource(block)?.fragment;
        }
        _discardRun();
        return;
      }
      _running = true;
    }
    _atBoundary();
  }

  /// Whether [block], a top-level block, maps back to its own node fed
  /// alone from base: an HTML block whose own resolution reads its literal
  /// to base ([_resolveAloneAtBase]), as a run's builder seeded with no
  /// container reads it. A run feeds the literal whole when the line feed
  /// after the block is fed ([trailingNewline]) or the literal ends without
  /// one; otherwise it feeds the literal without its last line feed, which
  /// the tokenizer can read differently (`</` then the end of the input is
  /// text, `</` then a line feed a comment), so the block is fed.
  static bool _mapsBackAlone(
    MarkdownBlockNode block, {
    required bool trailingNewline,
  }) =>
      block is HtmlBlockNode &&
      (trailingNewline || !block.literal.endsWith('\n')) &&
      _resolveAloneAtBase(block);

  /// Whether [block]'s own resolution reads its literal to base. A fragment
  /// left to its first reader resolves here when it does, since the block
  /// then stands in the fold layer as its own node; when it does not, a run
  /// takes the block in and nothing resolves it alone.
  static bool _resolveAloneAtBase(HtmlBlockNode block) =>
      switch (htmlBlockFragmentSource(block)) {
        final DeferredHtmlFragment source => source.resolvesToRunBase(),
        final ResolvedHtmlFragment fragment =>
          fragment.tree?.endsAtRunBase ?? false,
        null => false,
      };

  /// Places a run's builder, seeded with the Markdown containers the walk
  /// holds open: each one's start tag, with the count of its children that
  /// come before the run.
  void _beginRun() {
    assert(() {
      _foldRunsBegun.current?.count++;
      return true;
    }());
    final HtmlTreeBuilder builder = _builder = HtmlTreeBuilder.beginRun(
      options: options,
      controlFree: controlFree,
    )..inFootnoteSection = _walkingFootnoteSection;
    _seed = List<_OpenContainer>.of(_open);
    _startPath = <int>[
      _top,
      for (final _OpenContainer open in _open) open.childIndex,
    ];
    _floor = _open.length;
    _lastExited = null;
    _runHtmlBlocks = <HtmlBlockNode>[];
    _runStart = _top;
    final Object? continued = _continuedLineage;
    _lineage = continued != null && _top == _continuedFrom
        ? continued
        : Object();
    _continuedLineage = null;
    _runSnapshotKeys = <int>[];
    _runSnapshotValues = <HtmlFoldSnapshot>[];
    _runEarlier = null;
    _runLater = null;
    _resumed = false;
    for (int i = 0; i < _open.length; i++) {
      final _OpenContainer open = _open[i];
      final MarkdownBlockNode block = open.block;
      bool bareStart = false;
      if (block is ListItemNode && i > 0) {
        final MarkdownBlockNode list = _open[i - 1].block;
        bareStart = foldItemStartsBare(
          block.children,
          tight: list is ListNode && list.isItemTight(_open[i - 1].childIndex),
        );
      }
      builder.feedMarkdownContainerStart(
        block,
        seeded: true,
        prefixCount: open.childIndex,
        bareStart: bareStart,
        alertMarker: _alertMarkerOf(block),
      );
    }
  }

  void _discardRun() {
    _builder!.discardRun();
    _builder = null;
    _runHtmlBlocks = <HtmlBlockNode>[];
    _runSnapshotKeys = <int>[];
    _runSnapshotValues = <HtmlFoldSnapshot>[];
    _runEarlier = null;
    _runLater = null;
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
    _noteRunEnd();
    final HtmlTreeBuilder builder = _builder!;
    final ({HtmlTree tree, bool kept}) ended = builder.endRun();
    final List<HtmlElement> spliced = builder.takeFlowSplices();
    final HtmlTree tree = ended.tree;
    _builder = null;
    _running = false;
    _addsNoId = false;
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
      releaseFlowSplices(spliced);
      _runHtmlBlocks = <HtmlBlockNode>[];
      _lastExited = null;
      _runs.add((
        homePath: List<int>.unmodifiable(_startPath.sublist(0, depth)),
        start: start,
        end: end,
        nodes: const <MarkdownBlockNode>[],
        tree: tree,
        restOmitted: false,
        lineage: null,
        converted: const <MarkdownBlockNode>[],
        sectionFoldOffset: null,
        oneIdInlines: null,
        holdsIds: false,
      ));
      return;
    }
    _mapRun(
      tree,
      depth: depth,
      siblings: siblings,
      start: start,
      end: end,
      kept: ended.kept,
    );
    releaseFlowSplices(spliced);
  }

  /// Maps [tree], the tree of the run that just ended at home depth
  /// [depth] over [siblings]' range [start] to [end], and records the run;
  /// keeps the run's snapshots when they describe the tree its builder
  /// built ([kept]) and no budget stopped its conversion.
  void _mapRun(
    HtmlTree tree, {
    required int depth,
    required List<MarkdownBlockNode> siblings,
    required int start,
    required int end,
    required bool kept,
  }) {
    final SourceSpan first = siblings[start].span;
    SourceSpan last = siblings[end - 1].span;
    for (int i = start; i < end; i++) {
      if (siblings[i].span.endOffset > last.endOffset) {
        last = siblings[i].span;
      }
    }
    int ids = 0;
    final ({
      List<MarkdownBlockNode> blocks,
      bool restOmitted,
      List<({HtmlElement element, List<int> path})> headingBindings,
      List<AbsorbedHeading> absorbedHeadings,
      bool absorbsHeadings,
      Map<List<MarkdownBlockNode>, KnownChildEnds>? childEnds,
      int inlines,
      bool holdsIds,
      int? sectionFoldStart,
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
      nextId: () {
        ids++;
        return nextId();
      },
      htmlBlocks: List<HtmlBlockNode>.of(_runHtmlBlocks),
      homeBlocks: <MarkdownBlockNode>[
        for (int i = 0; i < depth; i++) _seed[i].block,
      ],
      keptChildren: _keptChildrenBelow(depth),
      controlFree: controlFree,
    );
    if (kept && !converted.restOmitted && depth == 0) {
      final _SnapshotStretch? earlier = _runEarlier;
      if (earlier != null && earlier.length > 0) {
        _snapshotStretches.add(earlier);
      }
      if (_runSnapshotKeys.isNotEmpty) {
        _snapshotStretches.add(
          _SnapshotStretch(
            HtmlFoldSnapshots._(_runSnapshotKeys, _runSnapshotValues),
            0,
            _runSnapshotKeys.length,
          ),
        );
      }
      final _SnapshotStretch? later = _runLater;
      if (later != null && later.length > 0) {
        _snapshotStretches.add(later);
      }
    }
    _runSnapshotKeys = <int>[];
    _runSnapshotValues = <HtmlFoldSnapshot>[];
    _runEarlier = null;
    _runLater = null;
    _runHtmlBlocks = <HtmlBlockNode>[];
    final Map<List<MarkdownBlockNode>, KnownChildEnds>? childEnds =
        converted.childEnds;
    if (childEnds != null) {
      final Map<List<MarkdownBlockNode>, KnownChildEnds>? had = _childEnds;
      if (had == null) {
        _childEnds = childEnds;
      } else {
        had.addAll(childEnds);
      }
    }
    final ({
      List<MarkdownBlockNode> blocks,
      int start,
      int end,
      List<MarkdownBlockNode> converted,
    })?
    previous = _resumed ? _resumedNodes : null;
    _resumed = false;
    _resumedNodes = null;
    _lastExited = null;
    // A node fostered before its table can be a heading, or stand before one,
    // so the source's order is not the order they are drawn in.
    final bool absorbsHeadings =
        converted.absorbsHeadings ||
        tree.elementKinds & HtmlTree.droppedHeadings != 0;
    if (absorbsHeadings) {
      _absorbsHeadings = true;
    }
    if (converted.headingBindings.isNotEmpty ||
        absorbsHeadings ||
        tree.repairs & HtmlTree.fosteredRepair != 0) {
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
        lineage: _lineage,
        headingBindings: converted.headingBindings,
        absorbedHeadings: converted.absorbedHeadings,
        siblings: siblings,
        start: start,
        end: end,
        previous: previous,
      ),
      tree: tree,
      restOmitted: converted.restOmitted,
      lineage: _lineage,
      converted: converted.blocks,
      sectionFoldOffset: converted.sectionFoldStart,
      oneIdInlines: ids == 1 ? converted.inlines : null,
      holdsIds: converted.holdsIds,
    ));
  }

  /// [nodes], the fold-layer nodes of one run, each bound to its
  /// [HtmlRunAttachment]: the run's [HtmlFoldRunTree] (carrying [tree],
  /// [home], [lineage], and [headingBindings]) where the first node's range
  /// takes in all of [home]'s children so the export writes the run once
  /// from its tree and every later node's range is empty at their end, the
  /// source-ordered paths to the Markdown parts the blocks of [siblings]
  /// from [start] to [end] hold, made when a lookup first reads them
  /// ([HtmlRunPartPaths]), and on the last node the path to a footnote
  /// section the run took in, from the node that holds it: the section is
  /// fed last, but a raw `</section>` inside a definition closes it, and
  /// what follows lands in nodes after it.
  ///
  /// A run resumed from a previous fold's snapshot shares the closed
  /// subtrees before it with that fold's run, and converts each of them
  /// through its memo to the node it converted to then: each node but the
  /// last that is the node the previous run bound at the same place
  /// ([previous]) keeps that binding, whose tree is one of the run's lineage
  /// and whose range stands as the export reads a lineage's nodes. The last
  /// node always binds the latest [HtmlFoldRunTree] with its full
  /// [headingBindings].
  static List<MarkdownBlockNode> _attachRunNodes(
    List<MarkdownBlockNode> nodes,
    HtmlTree tree,
    HtmlElement home, {
    required Object lineage,
    required List<({HtmlElement element, List<int> path})> headingBindings,
    required List<AbsorbedHeading> absorbedHeadings,
    required List<MarkdownBlockNode> siblings,
    required int start,
    required int end,
    ({
      List<MarkdownBlockNode> blocks,
      int start,
      int end,
      List<MarkdownBlockNode> converted,
    })?
    previous,
  }) {
    if (nodes.isEmpty) {
      return nodes;
    }
    final _RunPartIds partIds = _RunPartIds(siblings, start, end);
    // The block parser puts the footnote section last, so a run takes one
    // in only as the last block of its range at the top level.
    final bool takesSection = siblings[end - 1] is FootnoteSectionNode;
    final HtmlFoldRunTree runTree = HtmlFoldRunTree(
      tree,
      home,
      lineage,
      headingBindings: headingBindings,
    );
    final int count = htmlChildCountOf(home);
    List<int>? sectionPath;
    int sectionBack = 0;
    if (takesSection) {
      for (int i = nodes.length - 1; i >= 0 && sectionPath == null; i--) {
        final MarkdownBlockNode node = nodes[i];
        sectionPath = node is FootnoteSectionNode
            ? const <int>[]
            : _footnoteSectionPathIn(node);
        sectionBack = nodes.length - 1 - i;
      }
    }
    final Map<int, List<AbsorbedHeading>>? absorbed = absorbedHeadings.isEmpty
        ? null
        : _absorbedByNode(
            nodes,
            absorbedHeadings,
            section: switch (siblings[end - 1]) {
              final FootnoteSectionNode section => section,
              _ => null,
            },
            sectionNode: sectionPath == null
                ? nodes.length - 1
                : nodes.length - 1 - sectionBack,
          );
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    for (int i = 0; i < nodes.length; i++) {
      final MarkdownBlockNode node = nodes[i];
      if (previous != null &&
          i < nodes.length - 1 &&
          previous.start + i < previous.end) {
        final MarkdownBlockNode bound = previous.blocks[previous.start + i];
        final List<MarkdownBlockNode> was = previous.converted;
        if (i < was.length
            ? identical(was[i], node)
            : identical(runNodeBoundFrom(bound), node)) {
          assert(identical(runNodeBoundFrom(bound), node));
          out.add(bound);
          continue;
        }
      }
      assert(() {
        _runNodeBindings.current?.count++;
        return true;
      }());
      final MarkdownBlockNode bound = attachHtmlRunAttachment(
        node,
        HtmlRunAttachment(
          runTree: runTree,
          startNodeIndex: i == 0 ? 0 : count,
          endNodeIndex: count,
          partPaths: HtmlRunPartPaths(
            node,
            partIds.holds,
            partIds.holdsHeading,
          ),
          absorbedHeadings: absorbed?[i],
          footnoteSectionPath: i == nodes.length - 1 ? sectionPath : null,
          footnoteSectionBack: i == nodes.length - 1 ? sectionBack : 0,
        ),
        boundFrom: node,
      );
      out.add(bound);
    }
    return out;
  }

  /// The headings of [absorbed] below each of [nodes], the nodes of one run,
  /// by its index, in source order: those that start in its span, the first
  /// node's where spans overlap. One that starts in no span goes with the last
  /// node, and one in a definition of [section], the footnote section the run
  /// took in, which is drawn after the source it was written in, with a node
  /// from [sectionNode] on.
  static Map<int, List<AbsorbedHeading>> _absorbedByNode(
    List<MarkdownBlockNode> nodes,
    List<AbsorbedHeading> absorbed, {
    required FootnoteSectionNode? section,
    required int sectionNode,
  }) {
    final Map<int, List<AbsorbedHeading>> out = <int, List<AbsorbedHeading>>{};
    final _SpansByOffset inRun = _SpansByOffset(nodes, 0);
    late final _SpansByOffset fromSection = _SpansByOffset(nodes, sectionNode);
    final _SpansByOffset definitions = _SpansByOffset(
      section?.definitions ?? const <FootnoteDefinitionNode>[],
      0,
    );
    for (final AbsorbedHeading held
        in List<AbsorbedHeading>.of(absorbed)..sort(
          (AbsorbedHeading a, AbsorbedHeading b) =>
              a.startOffset.compareTo(b.startOffset),
        )) {
      final int offset = held.startOffset;
      final _SpansByOffset holders = definitions.firstHolding(offset) == null
          ? inRun
          : fromSection;
      final int at = holders.firstHolding(offset) ?? nodes.length - 1;
      (out[at] ??= <AbsorbedHeading>[]).add(held);
    }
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
  int _lineOf(int offset) => source.lineOf(offset);

  /// The marker line of [container] when it is an alert that only the top
  /// level keeps ([MarkdownAlertPlacement.topLevel]): the first line of
  /// its quote that holds more than the quote marker and white space.
  AlertMarkerLine? _alertMarkerOf(MarkdownBlockNode container) {
    if (container is! AlertNode ||
        options.alertPlacement != MarkdownAlertPlacement.topLevel) {
      return null;
    }
    final FoldSource text = source;
    final int end = container.span.endOffset < text.end
        ? container.span.endOffset
        : text.end;
    int lineStart = container.span.startOffset;
    while (lineStart < end) {
      int lineEnd = lineStart;
      while (lineEnd < end && text.codeUnitAt(lineEnd) != 0x0A) {
        lineEnd++;
      }
      // The quote marker: up to three spaces of indentation, then `>`.
      int at = lineStart;
      while (at < lineEnd && text.codeUnitAt(at) == 0x20) {
        at++;
      }
      if (at < lineEnd && text.codeUnitAt(at) == 0x3E) {
        at++;
      }
      while (at < lineEnd &&
          (text.codeUnitAt(at) == 0x20 || text.codeUnitAt(at) == 0x09)) {
        at++;
      }
      int contentEnd = lineEnd;
      if (contentEnd > at && text.codeUnitAt(contentEnd - 1) == 0x0D) {
        contentEnd--;
      }
      if (at < contentEnd) {
        final ({String marker, bool hardBreak})? read = alertMarkerOfLine(
          text.substring(at, contentEnd),
        );
        if (read == null) {
          return null;
        }
        final int line = _lineOf(lineStart);
        final List<MarkdownBlockNode> children = container.children;
        return AlertMarkerLine(
          marker: read.marker,
          hardBreak: read.hardBreak,
          continues:
              children.isNotEmpty &&
              children.first is ParagraphNode &&
              children.first.span.startLine == line,
          markerSpan: createUncheckedSpan(
            startOffset: at,
            endOffset: at + read.marker.length,
            startLine: line,
            endLine: line,
          ),
          lineSpan: createUncheckedSpan(
            startOffset: lineStart,
            endOffset: lineEnd < end ? lineEnd + 1 : lineEnd,
            startLine: line,
            endLine: line,
          ),
        );
      }
      lineStart = lineEnd + 1;
    }
    return null;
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
        snapshots: _SnapshotStretch.table(_snapshotStretches),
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
    int from = 0,
    int? to,
    int foldBase = 0,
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
    final int end = to ?? children.length;
    for (int c = from; c < end;) {
      if (next < here.length && _runs[here[next]].start == c) {
        final int r = here[next++];
        final _EndedRun run = _runs[r];
        final int foldStart = foldBase + out.length;
        out.addAll(run.nodes);
        into[r] = HtmlFoldRun(
          homePath: run.homePath,
          foldHomePath: List<int>.unmodifiable(foldPath),
          markdownStart: run.start,
          markdownEnd: run.end,
          foldStart: foldStart,
          foldEnd: foldBase + out.length,
          tree: run.tree,
          restOmitted: run.restOmitted,
          lineage: run.lineage,
          converted: run.converted,
          sectionFoldOffset: run.sectionFoldOffset,
          oneIdInlines: run.oneIdInlines,
          holdsIds: run.holdsIds,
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
                foldPath: <int>[...foldPath, foldBase + out.length],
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
  /// whose inline content holds a raw tag, or a definition list one of
  /// whose terms or bodies holds raw HTML.
  static bool _isOpenBlock(MarkdownBlockNode block) => switch (block) {
    ParagraphNode() ||
    HeadingNode() => _holdsRawInline(foldFeedInlinesOfHolder(block)),
    TableNode() =>
      block.headers.any(
            (TableCellNode cell) =>
                _holdsRawInline(foldFeedInlinesOfHolder(cell)),
          ) ||
          block.rows.any(
            (List<TableCellNode> row) => row.any(
              (TableCellNode cell) =>
                  _holdsRawInline(foldFeedInlinesOfHolder(cell)),
            ),
          ),
    DefinitionListNode() => block.groups.any(
      (DefinitionGroup group) =>
          _holdsRawInline(foldFeedInlinesOfHolder(group)) ||
          group.definitions.any(
            (List<MarkdownBlockNode> body) => body.any(blockHoldsRawHtml),
          ),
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

/// The blocks of a list whose spans hold an offset, asked for offsets that only
/// grow. The blocks need not stand in source order, as content a table puts
/// before itself does not: each is taken up once, where its span starts, and
/// dropped once, where it ends.
final class _SpansByOffset {
  _SpansByOffset(this._blocks, int from)
    : _byStart = <int>[for (int i = from; i < _blocks.length; i++) i]
        ..sort(
          (int a, int b) => _blocks[a].span.startOffset.compareTo(
            _blocks[b].span.startOffset,
          ),
        );

  final List<MarkdownBlockNode> _blocks;

  /// The indexes of the blocks in the order their spans start, those before
  /// [_next] taken up.
  final List<int> _byStart;
  int _next = 0;

  /// The indexes of the blocks taken up and not dropped.
  final SplayTreeSet<int> _begun = SplayTreeSet<int>();

  /// The index of the first block whose span holds [offset], or `null`.
  int? firstHolding(int offset) {
    while (_next < _byStart.length &&
        _spanAt(_byStart[_next]).startOffset <= offset) {
      _begun.add(_byStart[_next++]);
    }
    while (_begun.isNotEmpty) {
      final int first = _begun.first;
      if (offset < _spanAt(first).endOffset) {
        return first;
      }
      _begun.remove(first);
    }
    return null;
  }

  SourceSpan _spanAt(int index) {
    assert(() {
      _absorbedNodeReads.current?.count++;
      return true;
    }());
    return _blocks[index].span;
  }
}
