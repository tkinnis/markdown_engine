import 'dart:async' show scheduleMicrotask;

import 'package:flutter/foundation.dart'
    show
        DiagnosticsNode,
        ErrorDescription,
        ErrorSummary,
        FlutterError,
        ValueListenable,
        ValueNotifier,
        visibleForTesting;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show rawPreResolvedHtmlFragment, tableHoldsBlocks;
// ignore: implementation_imports
import 'package:markdown_engine/src/stream_text_revisions.dart'
    show StreamTextRevisions;

import 'block_selection.dart';

/// Inherited scope exposing the live [SourceSpan] of the enclosing
/// [MarkdownBlockNode] as a [ValueListenable] that updates across preceding
/// edits without rebuilding the block's widget subtree.
///
/// Custom builders configured with
/// `MarkdownBuilderDelegates.buildersReadPositionsLate: true` read block
/// positions via [spanOf] or [maybeSpanOf] rather than capturing `node.span`
/// during build.
final class MarkdownBlockScope extends InheritedWidget {
  /// Creates a [MarkdownBlockScope] providing [span] to [child].
  const MarkdownBlockScope({
    super.key,
    required ValueListenable<SourceSpan> span,
    required super.child,
  }) : _explicitSpan = span,
       _handle = null;

  const MarkdownBlockScope._fromHandle(
    this._handle, {
    super.key,
    required super.child,
  }) : _explicitSpan = null;

  final ValueListenable<SourceSpan>? _explicitSpan;
  final BlockSpanHandle? _handle;

  /// Live [SourceSpan] listenable for this block scope.
  ValueListenable<SourceSpan> get span => _explicitSpan ?? _handle!.listenable;

  /// Returns the live [ValueListenable] of [SourceSpan] for the nearest
  /// enclosing [MarkdownBlockScope], or `null` when [context] has no
  /// enclosing block scope.
  ///
  /// Uses [BuildContext.getInheritedWidgetOfExactType] (falling back to the
  /// nearest enclosing top-level block host when no custom builders are
  /// active) so reading [maybeSpanOf] registers no rebuild dependency on
  /// [context] and is valid inside builder callbacks, [State.initState],
  /// [State.build], and interaction callbacks.
  static ValueListenable<SourceSpan>? maybeSpanOf(BuildContext context) {
    final MarkdownBlockScope? scope = context
        .getInheritedWidgetOfExactType<MarkdownBlockScope>();
    if (scope != null) {
      return scope.span;
    }
    final Key? selfKey = context.widget.key;
    String? lastBlockKey = selfKey is ValueKey<String> ? selfKey.value : null;
    ValueListenable<SourceSpan>? resolved;
    context.visitAncestorElements((Element element) {
      if (element is StatefulElement && element.state is BlockSpanLookupHost) {
        final BlockSpanLookupHost host = element.state as BlockSpanLookupHost;
        final String? lookupId;
        if (host.usesOwnBlockKey) {
          final Key? hostKey = element.widget.key;
          lookupId = hostKey is ValueKey<String> ? hostKey.value : lastBlockKey;
        } else {
          lookupId = lastBlockKey;
        }
        resolved = host.resolveTopLevelSpanForBlockId(lookupId);
        return false;
      }
      final Key? key = element.widget.key;
      if (key is ValueKey<String>) {
        lastBlockKey = key.value;
      }
      return true;
    });
    return resolved;
  }

  /// Returns the live [ValueListenable] of [SourceSpan] for the nearest
  /// enclosing [MarkdownBlockScope], throwing a [FlutterError] if none exists.
  ///
  /// Uses [BuildContext.getInheritedWidgetOfExactType] so reading [spanOf]
  /// registers no rebuild dependency on [context] and is valid inside builder
  /// callbacks, [State.initState], [State.build], and interaction callbacks.
  static ValueListenable<SourceSpan> spanOf(BuildContext context) {
    final ValueListenable<SourceSpan>? resolved = maybeSpanOf(context);
    if (resolved != null) {
      return resolved;
    }
    throw FlutterError.fromParts(<DiagnosticsNode>[
      ErrorSummary('No MarkdownBlockScope found in context.'),
      ErrorDescription(
        'MarkdownBlockScope.spanOf() was called with a context that does not '
        'contain a MarkdownBlockScope or an enclosing Markdown block host.',
      ),
    ]);
  }

  @override
  bool updateShouldNotify(MarkdownBlockScope oldWidget) {
    if (_handle != null || oldWidget._handle != null) {
      return !identical(_handle, oldWidget._handle);
    }
    return _explicitSpan != oldWidget._explicitSpan;
  }
}

/// Package-internal constructor wrapper keeping `MarkdownBlockScope._fromHandle`
/// library-private while allowing sibling renderer libraries to mount
/// handle-backed scopes.
Widget buildHandledMarkdownBlockScope({
  Key? key,
  required BlockSpanHandle handle,
  required Widget child,
}) {
  return MarkdownBlockScope._fromHandle(handle, key: key, child: child);
}

/// The stream the blocks of a view are read from: whether it is live, which
/// it reports as a listenable, and which revision of the text each block
/// belongs to. A render context without one draws a static document.
///
/// It is immutable, so the ids a block takes under it ([streamedBlockId])
/// never change; a view hands out another one, with the same [activity], when
/// text of the stream is replaced.
@immutable
final class MarkdownStreamIdentity implements ValueListenable<bool> {
  /// Creates the identity of the stream [activity] reports on.
  const MarkdownStreamIdentity(
    this.activity, {
    this.revisions = StreamTextRevisions.initial,
  });

  /// Whether the stream is live. One stream of one view has one such object
  /// throughout.
  final ValueListenable<bool> activity;

  /// Which blocks of the stream stand in for others that were replaced.
  final StreamTextRevisions revisions;

  @override
  bool get value => activity.value;

  @override
  void addListener(VoidCallback listener) => activity.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      activity.removeListener(listener);

  /// What tells a block that starts at [offset] from one the text held there
  /// earlier: nothing while the text before it was only appended to.
  String _revisionSuffix(int offset) {
    final int revision = revisions.revisionAt(offset);
    return revision == 0 ? '' : '~$revision';
  }
}

/// The identity the view keeps [block] under in a [stream]: its type, the
/// source offset it starts at and the revision of the text there, and its
/// [MarkdownBlockNode.blockId] in a static document or without any source of
/// its own.
///
/// A streamed block keeps its start while text is appended after it, but its
/// block id changes when a block above it settles or the open tail is parsed
/// again. No two top-level blocks of one type that have source start at the
/// same offset; an empty paragraph HTML implies starts where the next block
/// does.
String streamedBlockId(
  MarkdownBlockNode block, {
  required MarkdownStreamIdentity? stream,
}) {
  if (stream == null || block.span.length == 0) {
    return block.blockId;
  }
  final int start = block.span.startOffset;
  return '${block.runtimeType}@$start${stream._revisionSuffix(start)}';
}

/// Returns the top-level host slot identity of [block], the one key every
/// host, cache and comparison of top-level blocks goes by:
/// [streamedBlockId], and [MarkdownBlockNode.blockId] for the footnote
/// section, whose start moves with the first footnote cited.
String topLevelSlotIdOf(
  MarkdownBlockNode block, {
  required MarkdownStreamIdentity? stream,
}) => streamedBlockId(
  block,
  stream: block is FootnoteSectionNode ? null : stream,
);

/// Returns the branch identity of item [index] in [list]: its slot within
/// [streamedBlockId] in a [stream], with the revision of the text the item
/// starts in, so leading items freezing, unfreezing or finishing preserve
/// scroll offset, active drags, focus and uncontrolled `<details>` open state
/// across tail-group id prefix rotations, and the item's own
/// [ListItemNode.blockId] in an edited or static document so inserted or
/// removed items above follow content.
String listItemBranchId(
  ListNode list,
  int index, {
  required MarkdownStreamIdentity? stream,
}) {
  final ListItemNode item = list.items[index];
  return stream == null
      ? item.blockId
      : '${streamedBlockId(list, stream: stream)}#$index'
            '${stream._revisionSuffix(item.span.startOffset)}';
}

/// Package-internal interface implemented by top-level block hosts so
/// [MarkdownBlockScope.maybeSpanOf] resolves top-level block spans lazily
/// without mounting `InheritedWidget`s on the default path.
abstract interface class BlockSpanLookupHost {
  /// Whether this host represents a single top-level block whose own
  /// `StatefulElement.widget.key` carries the block identifier unconditionally.
  bool get usesOwnBlockKey;

  /// Resolves or lazily creates the live [SourceSpan] listenable for [blockId].
  ValueListenable<SourceSpan>? resolveTopLevelSpanForBlockId(String? blockId);
}

/// Package-internal handle backing a [MarkdownBlockScope].
sealed class BlockSpanHandle {
  /// Returns the live [ValueListenable] of [SourceSpan], allocating its
  /// [ValueNotifier] lazily on first access.
  ValueListenable<SourceSpan> get listenable;
}

/// Persistent top-level span handle keyed by [topLevelSlotIdOf].
///
/// Survives widget cache clears (such as theme or environment updates) and
/// owns canonical [ChildBlockSpanHandle] instances for nested blocks inside
/// this top-level block.
final class RootBlockSpanHandle extends BlockSpanHandle {
  /// Creates a [RootBlockSpanHandle] for [node] at [blockIndex].
  RootBlockSpanHandle(MarkdownBlockNode node, {required this.blockIndex})
    : _node = node;

  MarkdownBlockNode _node;

  /// Latest index of this block in its host's visible block list.
  int blockIndex;

  bool _disposed = false;
  ValueNotifier<SourceSpan>? _notifier;
  Map<String, ChildBlockSpanHandle>? _childrenById;
  Map<String, ChildBlockSpanHandle>? _retiredChildrenById;
  bool _retireFlushScheduled = false;
  int _childScanEpoch = 0;

  /// Child handles of this root whose span notifier exists: the only nested
  /// spans anything listens to.
  int _liveChildNotifiers = 0;

  /// Latest [MarkdownBlockNode] bound to this handle.
  MarkdownBlockNode get currentNode => _node;

  /// Whether this handle has been disposed.
  bool get isDisposed => _disposed;

  /// Number of live canonical nested child handles currently tracked.
  @visibleForTesting
  int get debugChildHandleCount => _childrenById?.length ?? 0;

  @override
  ValueListenable<SourceSpan> get listenable =>
      _notifier ??= ValueNotifier<SourceSpan>(_node.span);

  /// Returns the canonical [ChildBlockSpanHandle] for nested [childBlockId],
  /// reusing the existing handle across cache clears and container rebuilds.
  ChildBlockSpanHandle childHandleFor(
    String childBlockId,
    SourceSpan initialSpan,
  ) {
    final Map<String, ChildBlockSpanHandle> map = _childrenById ??=
        <String, ChildBlockSpanHandle>{};
    final ChildBlockSpanHandle? existing = map[childBlockId];
    if (existing != null && !existing._disposed) {
      return existing;
    }
    final ChildBlockSpanHandle? revived = _retiredChildrenById?.remove(
      childBlockId,
    );
    if (revived != null && !revived._disposed) {
      revived._updateSpan(
        findNestedBlockSpanById(_node, childBlockId) ?? initialSpan,
      );
      map[childBlockId] = revived;
      return revived;
    }
    final ChildBlockSpanHandle created = ChildBlockSpanHandle._(
      this,
      childBlockId: childBlockId,
      initialSpan: initialSpan,
    );
    map[childBlockId] = created;
    return created;
  }

  /// Updates this handle and all canonical nested child handles to [next].
  ///
  /// Short-circuits only when `identical(_node, next)` so internal shifts with
  /// unchanged outer byte/line bounds always emit exact nested spans.
  ///
  /// When [next] has the stored node's `blockId` and an identical
  /// `contentIdentity`, it holds the same nested blocks under the same ids
  /// (their spans may differ), so no child handle is added or retired: only
  /// the child handles whose span notifier exists are re-resolved from
  /// [next], and a block with none reads none of [next]'s children. A child
  /// handle without a notifier resolves its span from the current node when
  /// it creates one.
  void updateNode(MarkdownBlockNode next, {int? nextBlockIndex}) {
    if (nextBlockIndex != null) {
      blockIndex = nextBlockIndex;
    }
    if (identical(_node, next)) {
      return;
    }
    final MarkdownBlockNode previous = _node;
    _node = next;
    if (_disposed) {
      return;
    }
    final ValueNotifier<SourceSpan>? notifier = _notifier;
    if (notifier != null && notifier.value != next.span) {
      notifier.value = next.span;
    }
    if (next.blockId == previous.blockId &&
        identical(next.contentIdentity, previous.contentIdentity)) {
      _updateLiveChildNotifiers(next);
      return;
    }
    final Map<String, ChildBlockSpanHandle>? retired = _retiredChildrenById;
    if (retired != null && retired.isNotEmpty) {
      final Map<String, ChildBlockSpanHandle> map = _childrenById ??=
          <String, ChildBlockSpanHandle>{};
      for (final MapEntry<String, ChildBlockSpanHandle> entry
          in retired.entries) {
        if (!entry.value._disposed) {
          map.putIfAbsent(entry.key, () => entry.value);
        }
      }
      retired.clear();
    }
    final Map<String, ChildBlockSpanHandle>? children = _childrenById;
    if (children == null || children.isEmpty) {
      return;
    }
    if (children.length == 1) {
      final MapEntry<String, ChildBlockSpanHandle> only =
          children.entries.first;
      final SourceSpan? childSpan = findNestedBlockSpanById(next, only.key);
      if (childSpan == null) {
        children.remove(only.key);
        _retireChildHandles(<ChildBlockSpanHandle>[only.value]);
      } else {
        only.value._updateSpan(childSpan);
      }
      return;
    }

    final int epoch = ++_childScanEpoch;
    _updateNestedChildHandles(next, children, epoch);
    List<String>? removedIds;
    List<ChildBlockSpanHandle>? newlyRetired;
    for (final MapEntry<String, ChildBlockSpanHandle> entry
        in children.entries) {
      if (entry.value._seenEpoch != epoch) {
        (removedIds ??= <String>[]).add(entry.key);
        (newlyRetired ??= <ChildBlockSpanHandle>[]).add(entry.value);
      }
    }
    if (removedIds != null) {
      for (final String id in removedIds) {
        children.remove(id);
      }
      _retireChildHandles(newlyRetired!);
    }
  }

  void _updateLiveChildNotifiers(MarkdownBlockNode next) {
    final Map<String, ChildBlockSpanHandle>? children = _childrenById;
    if (_liveChildNotifiers == 0 || children == null || children.isEmpty) {
      return;
    }
    if (_liveChildNotifiers == 1) {
      for (final ChildBlockSpanHandle child in children.values) {
        if (child._notifier != null) {
          final SourceSpan? span = findNestedBlockSpanById(
            next,
            child.childBlockId,
          );
          if (span != null) {
            child._updateSpan(span);
          }
          return;
        }
      }
      return;
    }
    _updateNestedChildHandles(next, children, ++_childScanEpoch);
  }

  void _retireChildHandles(List<ChildBlockSpanHandle> handles) {
    if (handles.isEmpty || _disposed) {
      return;
    }
    final Map<String, ChildBlockSpanHandle> retired = _retiredChildrenById ??=
        <String, ChildBlockSpanHandle>{};
    for (final ChildBlockSpanHandle handle in handles) {
      final ChildBlockSpanHandle? prev = retired[handle.childBlockId];
      if (prev != null && !identical(prev, handle)) {
        prev._dispose();
      }
      retired[handle.childBlockId] = handle;
    }
    if (_retireFlushScheduled) {
      return;
    }
    _retireFlushScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _retireFlushScheduled = false;
      final Map<String, ChildBlockSpanHandle>? pending = _retiredChildrenById;
      if (pending == null || pending.isEmpty) {
        return;
      }
      final List<ChildBlockSpanHandle> batch = pending.values.toList(
        growable: false,
      );
      pending.clear();
      scheduleMicrotask(() {
        for (final ChildBlockSpanHandle handle in batch) {
          final ChildBlockSpanHandle? active =
              _childrenById?[handle.childBlockId];
          if (identical(active, handle)) {
            continue;
          }
          final ChildBlockSpanHandle? reRetired =
              _retiredChildrenById?[handle.childBlockId];
          if (identical(reRetired, handle)) {
            continue;
          }
          handle._dispose();
        }
      });
    });
  }

  /// Disposes this handle's lazy notifier and all owned nested child handles.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _notifier?.dispose();
    _notifier = null;
    final Map<String, ChildBlockSpanHandle>? children = _childrenById;
    if (children != null) {
      for (final ChildBlockSpanHandle child in children.values) {
        child._dispose();
      }
      children.clear();
      _childrenById = null;
    }
    final Map<String, ChildBlockSpanHandle>? retired = _retiredChildrenById;
    if (retired != null) {
      for (final ChildBlockSpanHandle child in retired.values) {
        child._dispose();
      }
      retired.clear();
      _retiredChildrenById = null;
    }
  }
}

/// Canonical nested block span handle owned by a [RootBlockSpanHandle].
final class ChildBlockSpanHandle extends BlockSpanHandle {
  ChildBlockSpanHandle._(
    this._root, {
    required this.childBlockId,
    required SourceSpan initialSpan,
  }) : _latestSpan = initialSpan;

  final RootBlockSpanHandle _root;

  /// Nested [MarkdownBlockNode.blockId] tracked by this handle.
  final String childBlockId;

  SourceSpan _latestSpan;
  bool _disposed = false;
  int _seenEpoch = 0;
  ValueNotifier<SourceSpan>? _notifier;

  @override
  ValueListenable<SourceSpan> get listenable {
    final ValueNotifier<SourceSpan>? existing = _notifier;
    if (existing != null) {
      return existing;
    }
    final SourceSpan resolved =
        findNestedBlockSpanById(_root.currentNode, childBlockId) ?? _latestSpan;
    _latestSpan = resolved;
    if (!_disposed) {
      _root._liveChildNotifiers++;
    }
    return _notifier = ValueNotifier<SourceSpan>(resolved);
  }

  void _updateSpan(SourceSpan nextSpan) {
    if (_disposed) {
      return;
    }
    _latestSpan = nextSpan;
    final ValueNotifier<SourceSpan>? notifier = _notifier;
    if (notifier != null && notifier.value != nextSpan) {
      notifier.value = nextSpan;
    }
  }

  void _dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final ValueNotifier<SourceSpan>? notifier = _notifier;
    if (notifier != null) {
      _root._liveChildNotifiers--;
      notifier.dispose();
    }
    _notifier = null;
  }
}

/// Finds the [SourceSpan] of the nested block matching [targetId] inside
/// [root], or returns `null` when absent.
SourceSpan? findNestedBlockSpanById(MarkdownBlockNode root, String targetId) {
  switch (root) {
    case BlockQuoteNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case AlertNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case ListNode():
      for (final ListItemNode item in root.items) {
        if (item.blockId == targetId) {
          return item.span;
        }
        final SourceSpan? nested = _findNestedSpanInBlockList(
          item.children,
          targetId,
        );
        if (nested != null) {
          return nested;
        }
      }
      return null;
    case ListItemNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case DetailsBlockNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case AlignedBlockNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case FigureBlockNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case DefinitionListNode():
      for (final DefinitionGroup group in root.groups) {
        for (final List<MarkdownBlockNode> def in group.definitions) {
          final SourceSpan? nested = _findNestedSpanInBlockList(def, targetId);
          if (nested != null) {
            return nested;
          }
        }
      }
      return null;
    case FootnoteDefinitionNode():
      return _findNestedSpanInBlockList(root.children, targetId);
    case FootnoteSectionNode():
      for (final FootnoteDefinitionNode def in root.definitions) {
        if (def.blockId == targetId) {
          return def.span;
        }
        final SourceSpan? nested = _findNestedSpanInBlockList(
          def.children,
          targetId,
        );
        if (nested != null) {
          return nested;
        }
      }
      return null;
    case TableNode():
      if (!tableHoldsBlocks(root)) {
        return null;
      }
      for (final List<MarkdownBlockNode> caption in root.captions) {
        final SourceSpan? nested = _findNestedSpanInBlockList(
          caption,
          targetId,
        );
        if (nested != null) {
          return nested;
        }
      }
      for (final TableCellNode cell in root.headers) {
        final List<MarkdownBlockNode> cellBlocks = cell.blocks;
        if (cellBlocks.isNotEmpty) {
          final SourceSpan? nested = _findNestedSpanInBlockList(
            cellBlocks,
            targetId,
          );
          if (nested != null) {
            return nested;
          }
        }
      }
      for (final List<TableCellNode> row in root.rows) {
        for (final TableCellNode cell in row) {
          final List<MarkdownBlockNode> cellBlocks = cell.blocks;
          if (cellBlocks.isNotEmpty) {
            final SourceSpan? nested = _findNestedSpanInBlockList(
              cellBlocks,
              targetId,
            );
            if (nested != null) {
              return nested;
            }
          }
        }
      }
      return null;
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return null;
    case HtmlBlockNode():
      if (rawPreResolvedHtmlFragment(root) == null) {
        return null;
      }
      return _findNestedSpanInBlockList(root.resolvedBlocks, targetId);
  }
}

SourceSpan? _findNestedSpanInBlockList(
  List<MarkdownBlockNode> blocks,
  String targetId,
) {
  for (final MarkdownBlockNode block in blocks) {
    if (block.blockId == targetId) {
      return block.span;
    }
    final SourceSpan? nested = findNestedBlockSpanById(block, targetId);
    if (nested != null) {
      return nested;
    }
  }
  return null;
}

void _updateNestedChildHandles(
  MarkdownBlockNode root,
  Map<String, ChildBlockSpanHandle> children,
  int epoch,
) {
  switch (root) {
    case BlockQuoteNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case AlertNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case ListNode():
      for (final ListItemNode item in root.items) {
        final ChildBlockSpanHandle? itemHandle = children[item.blockId];
        if (itemHandle != null) {
          itemHandle._seenEpoch = epoch;
          itemHandle._updateSpan(item.span);
        }
        _updateNestedChildHandlesInList(item.children, children, epoch);
      }
    case ListItemNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case DetailsBlockNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case AlignedBlockNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case FigureBlockNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case DefinitionListNode():
      for (final DefinitionGroup group in root.groups) {
        for (final List<MarkdownBlockNode> def in group.definitions) {
          _updateNestedChildHandlesInList(def, children, epoch);
        }
      }
    case FootnoteDefinitionNode():
      _updateNestedChildHandlesInList(root.children, children, epoch);
    case FootnoteSectionNode():
      for (final FootnoteDefinitionNode def in root.definitions) {
        final ChildBlockSpanHandle? defHandle = children[def.blockId];
        if (defHandle != null) {
          defHandle._seenEpoch = epoch;
          defHandle._updateSpan(def.span);
        }
        _updateNestedChildHandlesInList(def.children, children, epoch);
      }
    case TableNode():
      if (!tableHoldsBlocks(root)) {
        break;
      }
      for (final List<MarkdownBlockNode> caption in root.captions) {
        _updateNestedChildHandlesInList(caption, children, epoch);
      }
      for (final TableCellNode cell in root.headers) {
        final List<MarkdownBlockNode> cellBlocks = cell.blocks;
        if (cellBlocks.isNotEmpty) {
          _updateNestedChildHandlesInList(cellBlocks, children, epoch);
        }
      }
      for (final List<TableCellNode> row in root.rows) {
        for (final TableCellNode cell in row) {
          final List<MarkdownBlockNode> cellBlocks = cell.blocks;
          if (cellBlocks.isNotEmpty) {
            _updateNestedChildHandlesInList(cellBlocks, children, epoch);
          }
        }
      }
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      break;
    case HtmlBlockNode():
      if (rawPreResolvedHtmlFragment(root) != null) {
        _updateNestedChildHandlesInList(root.resolvedBlocks, children, epoch);
      }
  }
}

void _updateNestedChildHandlesInList(
  List<MarkdownBlockNode> blocks,
  Map<String, ChildBlockSpanHandle> children,
  int epoch,
) {
  for (final MarkdownBlockNode block in blocks) {
    final ChildBlockSpanHandle? handle = children[block.blockId];
    if (handle != null) {
      handle._seenEpoch = epoch;
      handle._updateSpan(block.span);
    }
    _updateNestedChildHandles(block, children, epoch);
  }
}

/// Returns whether two block lists contain `identical` node references at
/// every index.
bool blockListsIdentical(List<MarkdownBlockNode> a, List<MarkdownBlockNode> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

/// Cached per-block build entry keyed by [topLevelSlotIdOf].
final class CachedBlockEntry {
  /// Creates a [CachedBlockEntry].
  CachedBlockEntry({
    required this.node,
    required this.blockIndex,
    this.inner,
    this.top,
    required this.hasBottomSpacing,
    required this.usesConsumerNodeBuilder,
    required this.hasBlockScope,
    this.hasSelectionContainer = false,
    this.builtSelectionEpoch = 0,
    this.mayReceiveFloats = false,
  });

  /// Latest [MarkdownBlockNode] matched to this entry.
  MarkdownBlockNode node;

  /// Latest visible index of [node].
  int blockIndex;

  /// Cached inner block widget.
  Widget? inner;

  /// Cached top-level block widget.
  Widget? top;

  /// Whether [top] includes trailing `blockSpacing`.
  bool hasBottomSpacing;

  /// Whether [node] invokes a custom consumer node builder.
  bool usesConsumerNodeBuilder;

  /// Whether [top] was wrapped in a [MarkdownBlockScope].
  bool hasBlockScope;

  /// Whether [inner] was built against its own block selection container.
  bool hasSelectionContainer;

  /// Selection reorder epoch baked into [top].
  int builtSelectionEpoch;

  /// Whether [inner] was built to receive floats, which a build of the
  /// block with the other answer does not reuse.
  final bool mayReceiveFloats;
}

/// Tracks retired top-level [RootBlockSpanHandle]s until a post-frame
/// microtask disposes unrevived handles, allowing same-frame restoration of
/// removed `blockId`s to reuse their undisposed handles.
final class RetiredSpanHandleTracker {
  final Map<String, RootBlockSpanHandle> _pending =
      <String, RootBlockSpanHandle>{};
  bool _flushScheduled = false;
  bool _disposed = false;

  /// Whether no handles are currently pending disposal.
  bool get isEmpty => _pending.isEmpty;

  /// Whether any handles are pending disposal.
  bool get isNotEmpty => _pending.isNotEmpty;

  /// Pending retired handles keyed by [topLevelSlotIdOf].
  Iterable<MapEntry<String, RootBlockSpanHandle>> get entries =>
      _pending.entries;

  /// Revives and removes the pending undisposed handle for [blockId], if any.
  RootBlockSpanHandle? take(String blockId) {
    final RootBlockSpanHandle? handle = _pending.remove(blockId);
    if (handle != null && !handle.isDisposed) {
      return handle;
    }
    return null;
  }

  /// Retires [retired] handles keyed by [topLevelSlotIdOf] and schedules one
  /// post-frame snapshot flush into a microtask so unmounting child widgets finish
  /// removing listeners before `ValueNotifier.dispose` runs.
  void retireAll(
    Iterable<MapEntry<String, RootBlockSpanHandle>> retired, {
    required Map<String, RootBlockSpanHandle>? activeHandles,
  }) {
    if (_disposed) {
      for (final MapEntry<String, RootBlockSpanHandle> entry in retired) {
        entry.value.dispose();
      }
      return;
    }
    bool added = false;
    for (final MapEntry<String, RootBlockSpanHandle> entry in retired) {
      final RootBlockSpanHandle? prev = _pending[entry.key];
      if (prev != null && !identical(prev, entry.value)) {
        prev.dispose();
      }
      _pending[entry.key] = entry.value;
      added = true;
    }
    if (!added || _flushScheduled) {
      return;
    }
    _flushScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _flushScheduled = false;
      if (_pending.isEmpty) {
        return;
      }
      final List<(String, RootBlockSpanHandle)> batch =
          <(String, RootBlockSpanHandle)>[
            for (final MapEntry<String, RootBlockSpanHandle> entry
                in _pending.entries)
              (entry.key, entry.value),
          ];
      _pending.clear();
      scheduleMicrotask(() {
        for (final (String id, RootBlockSpanHandle handle) in batch) {
          if (identical(activeHandles?[id], handle)) {
            continue;
          }
          if (identical(_pending[id], handle)) {
            continue;
          }
          handle.dispose();
        }
      });
    });
  }

  /// Disposes every pending retired handle immediately.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final RootBlockSpanHandle handle in _pending.values) {
      handle.dispose();
    }
    _pending.clear();
  }
}

/// Reconciles materialized [cachedBlockNodes], active [spanHandles], and
/// same-frame [retiredSpanHandles] from [prevBlocks] to [nextBlocks] in
/// `O(mounted)` without full-document allocations.
void reconcileCachedBlocksAndSpanHandles({
  required List<MarkdownBlockNode> prevBlocks,
  required List<MarkdownBlockNode> nextBlocks,
  required Map<String, CachedBlockEntry> cachedBlockNodes,
  required Map<String, RootBlockSpanHandle>? spanHandles,
  required RetiredSpanHandleTracker? retiredSpanHandles,
  MarkdownBlockSelectionBook? selectionBook,
  MarkdownStreamIdentity? stream,
}) {
  final bool hasHandles = spanHandles != null && spanHandles.isNotEmpty;
  final bool hasRetired =
      retiredSpanHandles != null && retiredSpanHandles.isNotEmpty;
  final bool hasSelection = selectionBook != null && !selectionBook.isEmpty;
  if (cachedBlockNodes.isEmpty && !hasHandles && !hasRetired && !hasSelection) {
    return;
  }

  String slotIdOf(MarkdownBlockNode block) =>
      topLevelSlotIdOf(block, stream: stream);

  final int prevLen = prevBlocks.length;
  final int nextLen = nextBlocks.length;
  final int minLen = prevLen < nextLen ? prevLen : nextLen;
  int prefix = 0;
  while (prefix < minLen &&
      slotIdOf(prevBlocks[prefix]) == slotIdOf(nextBlocks[prefix])) {
    prefix++;
  }
  int prevDirtyEnd = prevLen;
  int nextDirtyEnd = nextLen;
  while (prevDirtyEnd > prefix &&
      nextDirtyEnd > prefix &&
      slotIdOf(prevBlocks[prevDirtyEnd - 1]) ==
          slotIdOf(nextBlocks[nextDirtyEnd - 1])) {
    prevDirtyEnd--;
    nextDirtyEnd--;
  }
  final int suffixDelta = nextLen - prevLen;

  Map<String, int>? dirtyNextIndex;
  int? resolveNewIndex(String id, int oldIdx) {
    if (oldIdx >= 0 && oldIdx < prefix && slotIdOf(nextBlocks[oldIdx]) == id) {
      return oldIdx;
    }
    if (oldIdx >= prevDirtyEnd && oldIdx < prevLen) {
      final int shifted = oldIdx + suffixDelta;
      if (shifted >= nextDirtyEnd &&
          shifted < nextLen &&
          slotIdOf(nextBlocks[shifted]) == id) {
        return shifted;
      }
    }
    final int dirtyLen = nextDirtyEnd - prefix;
    if (dirtyLen <= 0) {
      return null;
    }
    if (dirtyLen <= 8) {
      for (int i = prefix; i < nextDirtyEnd; i++) {
        if (slotIdOf(nextBlocks[i]) == id) {
          return i;
        }
      }
      return null;
    }
    final Map<String, int> map = dirtyNextIndex ??= <String, int>{
      for (int i = prefix; i < nextDirtyEnd; i++) slotIdOf(nextBlocks[i]): i,
    };
    return map[id];
  }

  if (hasSelection) {
    selectionBook.reconcile(
      resolveNewIndex: resolveNewIndex,
      prefix: prefix,
      prevDirtyEnd: prevDirtyEnd,
      nextDirtyEnd: nextDirtyEnd,
    );
  }

  if (cachedBlockNodes.isNotEmpty) {
    List<String>? removedCacheIds;
    for (final MapEntry<String, CachedBlockEntry> entry
        in cachedBlockNodes.entries) {
      final int? newIdx = resolveNewIndex(entry.key, entry.value.blockIndex);
      if (newIdx == null) {
        (removedCacheIds ??= <String>[]).add(entry.key);
      } else {
        entry.value.blockIndex = newIdx;
      }
    }
    if (removedCacheIds != null) {
      for (final String id in removedCacheIds) {
        cachedBlockNodes.remove(id);
      }
    }
  }

  List<(RootBlockSpanHandle, MarkdownBlockNode, int)>? updates;
  List<MapEntry<String, RootBlockSpanHandle>>? retired;

  if (hasHandles) {
    List<String>? removedHandleIds;
    for (final MapEntry<String, RootBlockSpanHandle> entry
        in spanHandles.entries) {
      final int? newIdx = resolveNewIndex(entry.key, entry.value.blockIndex);
      if (newIdx == null) {
        (removedHandleIds ??= <String>[]).add(entry.key);
        (retired ??= <MapEntry<String, RootBlockSpanHandle>>[]).add(entry);
      } else {
        (updates ??= <(RootBlockSpanHandle, MarkdownBlockNode, int)>[]).add((
          entry.value,
          nextBlocks[newIdx],
          newIdx,
        ));
      }
    }
    if (removedHandleIds != null) {
      for (final String id in removedHandleIds) {
        spanHandles.remove(id);
      }
    }
  }

  if (hasRetired && spanHandles != null) {
    List<String>? revivedIds;
    for (final MapEntry<String, RootBlockSpanHandle> entry
        in retiredSpanHandles.entries) {
      if (entry.value.isDisposed || spanHandles.containsKey(entry.key)) {
        continue;
      }
      final int? newIdx = resolveNewIndex(entry.key, entry.value.blockIndex);
      if (newIdx != null) {
        (revivedIds ??= <String>[]).add(entry.key);
        spanHandles[entry.key] = entry.value;
        (updates ??= <(RootBlockSpanHandle, MarkdownBlockNode, int)>[]).add((
          entry.value,
          nextBlocks[newIdx],
          newIdx,
        ));
      }
    }
    if (revivedIds != null) {
      for (final String id in revivedIds) {
        retiredSpanHandles.take(id);
      }
    }
  }

  if (retired != null) {
    if (retiredSpanHandles != null) {
      retiredSpanHandles.retireAll(retired, activeHandles: spanHandles);
    } else {
      for (final MapEntry<String, RootBlockSpanHandle> entry in retired) {
        entry.value.dispose();
      }
    }
  }

  if (updates != null) {
    for (final (RootBlockSpanHandle handle, MarkdownBlockNode node, int idx)
        in updates) {
      handle.updateNode(node, nextBlockIndex: idx);
    }
  }
}
