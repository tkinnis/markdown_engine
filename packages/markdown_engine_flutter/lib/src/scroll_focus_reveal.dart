import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';

import 'row_stops.dart';

/// Tab and Shift+Tab through a scrolling view whose rows are built only near
/// the viewport: the stops of the rows not built yet are reached in order,
/// as a browser's Tab reaches every link of a page.
///
/// It is the scrolling view's [Actions] for [NextFocusIntent] and
/// [PreviousFocusIntent] ([actions]) and the focus node around its scroll
/// view ([node], a node that takes no focus of its own). The slivers of the
/// view that build rows lazily register their rows ([MarkdownStopRows])
/// through the [ScrollFocusRevealScope] the view puts around them.
///
/// A Tab whose next stop in the traversal order lies inside the view moves
/// there as the traversal does. A Tab from a stop of the view, or from a
/// node that holds the view, whose next stop lies outside the view (or wraps
/// back inside it) reads the document for the next row past the one it
/// leaves that may hold a stop. With none, it moves on as the traversal does
/// in the same frame, and the view does not scroll. Otherwise the view jumps
/// straight to that row, a few frames at most while the row's offset is
/// still estimated, and the row's first stop takes the focus; when the row
/// draws none after all, the next such row is tried, and when no row does,
/// the view jumps back and the focus moves on as the traversal does.
final class ScrollFocusReveal {
  /// Creates the reveal of a view; the function it is given returns the
  /// view's scroll controller.
  ScrollFocusReveal(this._controller);

  final ScrollController Function() _controller;

  /// The most jumps one row's reveal makes while its offset is estimated.
  static const int _maxJumps = 32;

  /// The focus node around the scroll view, which takes no focus of its
  /// own; the stops of the view are its descendants.
  final FocusNode node = FocusNode(
    debugLabel: 'Markdown view stops',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The actions the view puts around itself, for the focus inside it.
  late final Map<Type, Action<Intent>> actions = <Type, Action<Intent>>{
    NextFocusIntent: _RevealNextFocusAction(this),
    PreviousFocusIntent: _RevealPreviousFocusAction(this),
  };

  final List<MarkdownStopRows> _rows = <MarkdownStopRows>[];

  /// Registers the rows of a sliver of the view.
  void addRows(MarkdownStopRows rows) {
    if (!_rows.contains(rows)) {
      _rows.add(rows);
    }
  }

  /// Removes rows [addRows] registered.
  void removeRows(MarkdownStopRows rows) {
    _rows.remove(rows);
  }

  /// The policy that reads the traversal order without moving the focus.
  final _OrderProbe _probe = _OrderProbe();

  /// Whether a search is moving the view.
  bool _searching = false;
  bool _disposed = false;

  /// Releases [node].
  void dispose() {
    _disposed = true;
    _rows.clear();
    node.dispose();
  }

  ScrollPosition? get _position {
    final ScrollController controller = _controller();
    return controller.positions.length == 1 ? controller.position : null;
  }

  /// The global top of the viewport, or `null` before a layout.
  double? get _viewportTop {
    final RenderObject? box = node.context?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? box.localToGlobal(Offset.zero).dy
        : null;
  }

  bool _inView(FocusNode focus) => focus.ancestors.contains(node);

  bool _traverse(FocusNode from, {required bool forward}) =>
      forward ? from.nextFocus() : from.previousFocus();

  /// Where the traversal goes from the focused node [from], read with the
  /// scope's edge taken as a closed loop so the read has no effect.
  FocusNode? _read(FocusNode from, {required bool forward}) {
    final FocusScopeNode? scope = from.nearestScope;
    if (scope == null) {
      return null;
    }
    final TraversalEdgeBehavior edge = scope.traversalEdgeBehavior;
    scope.traversalEdgeBehavior = TraversalEdgeBehavior.closedLoop;
    _probe.probed = null;
    try {
      if (forward) {
        _probe.next(from);
      } else {
        _probe.previous(from);
      }
    } finally {
      scope.traversalEdgeBehavior = edge;
    }
    return _probe.probed;
  }

  /// Moves the focus one stop [forward] or back; `true` when a node takes
  /// the focus or a search will give it one.
  bool move({required bool forward}) {
    final FocusNode? from = FocusManager.instance.primaryFocus;
    if (from == null) {
      return false;
    }
    if (_searching) {
      return true;
    }
    final bool inside = _inView(from);
    final bool holdsView = !inside && node.ancestors.contains(from);
    final ScrollPosition? position = _position;
    final bool canScroll =
        position != null &&
        position.hasContentDimensions &&
        (forward
            ? position.pixels < position.maxScrollExtent
            : position.pixels > position.minScrollExtent);
    if (!canScroll || !(inside || (holdsView && forward))) {
      return _traverse(from, forward: forward);
    }
    final FocusNode? next = _read(from, forward: forward);
    if (next != null &&
        _inView(next) &&
        (!inside || !_wraps(from, next, forward))) {
      return _traverse(from, forward: forward);
    }
    final List<MarkdownStopRows> order = _orderedRows();
    final _Place? start = inside
        ? _placeOf(from, order)
        : _placeAtViewportTop(order);
    if (start == null) {
      return _traverse(from, forward: forward);
    }
    final Iterator<_Place> candidates = _candidates(
      order,
      start,
      forward: forward,
    ).iterator;
    // The rows laid out already answer in this frame; the first one that is
    // not starts a search.
    while (candidates.moveNext()) {
      final _Place place = candidates.current;
      if (!_isLaidOut(place)) {
        final double? top = _viewportTop;
        final Rect rect = from.rect;
        unawaited(
          _search(
            from,
            position,
            place,
            candidates,
            forward: forward,
            fromLabel: inside ? from.debugLabel : null,
            fromRect: inside && top != null
                ? rect.shift(Offset(0, position.pixels - top))
                : null,
          ),
        );
        return true;
      }
      final List<FocusNode> stops = _stopsIn(place, except: from);
      if (stops.isNotEmpty) {
        _focus(_firstOf(stops, forward: forward), forward: forward);
        return true;
      }
    }
    return _traverse(from, forward: forward);
  }

  /// Whether [next], a stop of the view, lies before [from] in the
  /// direction of travel: the traversal wrapped back into the view.
  static bool _wraps(FocusNode from, FocusNode next, bool forward) {
    final Rect a = from.rect;
    final Rect b = next.rect;
    return forward ? b.bottom <= a.top : b.top >= a.bottom;
  }

  /// The registered rows that are laid out, in the order the view scrolls
  /// through them.
  List<MarkdownStopRows> _orderedRows() {
    final List<({MarkdownStopRows rows, double start})> laid =
        <({MarkdownStopRows rows, double start})>[
          for (final MarkdownStopRows rows in _rows)
            if (rows.stopRowsSliver case final RenderSliver sliver
                when sliver.attached && sliver.geometry != null)
              (rows: rows, start: sliver.constraints.precedingScrollExtent),
        ];
    laid.sort(
      (
        ({MarkdownStopRows rows, double start}) a,
        ({MarkdownStopRows rows, double start}) b,
      ) => a.start.compareTo(b.start),
    );
    return <MarkdownStopRows>[
      for (final ({MarkdownStopRows rows, double start}) entry in laid)
        entry.rows,
    ];
  }

  /// The row that draws the stop [focus], or `null` when no row does.
  static _Place? _placeOf(FocusNode focus, List<MarkdownStopRows> order) {
    final RenderObject? object = focus.context?.findRenderObject();
    if (object == null) {
      return null;
    }
    for (int i = 0; i < order.length; i++) {
      final int? row = order[i].rowDrawing(object);
      if (row != null) {
        return _Place(i, order[i], row);
      }
    }
    return null;
  }

  /// The place just before the first row drawn at or below the top of the
  /// viewport, so the candidates start with that row.
  _Place? _placeAtViewportTop(List<MarkdownStopRows> order) {
    if (order.isEmpty) {
      return null;
    }
    final double? top = _viewportTop;
    if (top == null) {
      return null;
    }
    for (int i = 0; i < order.length; i++) {
      for (final ({int row, RenderBox box}) entry in order[i].laidOutRows) {
        final RenderBox box = entry.box;
        if (box.localToGlobal(Offset(0, box.size.height)).dy > top) {
          return _Place(i, order[i], entry.row - 1);
        }
      }
    }
    return _Place(0, order.first, -1);
  }

  /// The rows past [start] in the direction of travel that may hold a stop,
  /// read from the document.
  static Iterable<_Place> _candidates(
    List<MarkdownStopRows> order,
    _Place start, {
    required bool forward,
  }) sync* {
    final int step = forward ? 1 : -1;
    for (int i = start.index; forward ? i < order.length : i >= 0; i += step) {
      final MarkdownStopRows rows = order[i];
      final int count = rows.stopRowCount;
      for (
        int row = i == start.index
            ? start.row + step
            : (forward ? 0 : count - 1);
        forward ? row < count : row >= 0;
        row += step
      ) {
        if (rows.rowMayHoldStop(row)) {
          yield _Place(i, rows, row);
        }
      }
    }
  }

  static RenderBox? _laidOutBox(_Place place) {
    for (final ({int row, RenderBox box}) entry in place.rows.laidOutRows) {
      if (entry.row == place.row) {
        return entry.box;
      }
    }
    return null;
  }

  static bool _isLaidOut(_Place place) => _laidOutBox(place) != null;

  /// The stops of the view that [place]'s row draws, but [except].
  List<FocusNode> _stopsIn(_Place place, {FocusNode? except}) {
    return <FocusNode>[
      for (final FocusNode stop in node.traversalDescendants)
        if (stop.context?.findRenderObject() case final RenderObject object
            when !identical(stop, except) &&
                place.rows.rowDrawing(object) == place.row)
          stop,
    ];
  }

  FocusNode _firstOf(List<FocusNode> stops, {required bool forward}) =>
      _probe.firstOf(stops, forward: forward);

  static void _focus(FocusNode stop, {required bool forward}) {
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      stop,
      alignmentPolicy: forward
          ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
          : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
  }

  /// Whether the search must stop: the view or its position went away.
  bool _lost(ScrollPosition position) =>
      _disposed || !identical(_position, position);

  Future<void> _search(
    FocusNode from,
    ScrollPosition position,
    _Place first,
    Iterator<_Place> candidates, {
    required bool forward,
    required String? fromLabel,
    required Rect? fromRect,
  }) async {
    _searching = true;
    try {
      final double start = position.pixels;
      _Place? place = first;
      while (place != null) {
        if (!_rows.contains(place.rows)) {
          break;
        }
        if (!_isLaidOut(place)) {
          final bool? reached = await _reach(place, position, forward: forward);
          if (reached == null) {
            return;
          }
        }
        if (_isLaidOut(place)) {
          final List<FocusNode> stops = _stopsIn(place);
          if (stops.isNotEmpty) {
            _focus(_firstOf(stops, forward: forward), forward: forward);
            return;
          }
          // Built, the row holds no stop: the next search passes it.
          place.rows.recordNoStop(place.row);
        }
        place = candidates.moveNext() ? candidates.current : null;
      }
      // No row past the one left draws a stop: back to it, and on as the
      // traversal moves.
      if (position.pixels != start) {
        position.jumpTo(start);
        await SchedulerBinding.instance.endOfFrame;
        if (_lost(position)) {
          return;
        }
      }
      final FocusNode? again = fromRect == null
          ? from
          : _stopAt(fromRect, fromLabel, position);
      if (again != null) {
        again.requestFocus();
        _traverse(again, forward: forward);
      }
    } finally {
      _searching = false;
    }
  }

  /// Jumps the view until [place]'s row is laid out: `true` once it is,
  /// `false` when the view cannot bring it in, and `null` when the view or
  /// its position went away meanwhile.
  Future<bool?> _reach(
    _Place place,
    ScrollPosition position, {
    required bool forward,
  }) async {
    for (int jump = 0; jump < _maxJumps; jump++) {
      if (_isLaidOut(place)) {
        return true;
      }
      final double? estimate = _offsetEstimate(place);
      if (estimate == null) {
        return false;
      }
      double target = estimate.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() < 0.5) {
        // The estimate is where the view stands, at an end of an extent the
        // rows not laid out still estimate: one viewport on.
        target = forward
            ? math.min(
                position.pixels + position.viewportDimension,
                position.maxScrollExtent,
              )
            : math.max(
                position.pixels - position.viewportDimension,
                position.minScrollExtent,
              );
        if ((target - position.pixels).abs() < 0.5) {
          return false;
        }
      }
      position.jumpTo(target);
      await SchedulerBinding.instance.endOfFrame;
      if (_lost(position)) {
        return null;
      }
      if (!_rows.contains(place.rows)) {
        return false;
      }
    }
    return _isLaidOut(place);
  }

  /// The scroll offset that puts the top of [place]'s row at the top of the
  /// viewport, measured when the row is laid out and otherwise estimated
  /// from the laid-out rows nearest it and their mean height.
  static double? _offsetEstimate(_Place place) {
    final List<({int row, RenderBox box})> laid = place.rows.laidOutRows;
    if (laid.isEmpty) {
      final RenderSliver? sliver = place.rows.stopRowsSliver;
      final SliverGeometry? geometry = sliver?.geometry;
      if (sliver == null || geometry == null || !sliver.attached) {
        return null;
      }
      final int count = math.max(1, place.rows.stopRowCount);
      return sliver.constraints.precedingScrollExtent +
          geometry.scrollExtent * place.row / count;
    }
    final ({int row, RenderBox box}) first = laid.first;
    final ({int row, RenderBox box}) last = laid.last;
    final double? top = _offsetOf(first.box);
    final double? lastTop = _offsetOf(last.box);
    if (top == null || lastTop == null) {
      return null;
    }
    final double bottom = lastTop + last.box.size.height;
    final double pitch = (bottom - top) / (last.row - first.row + 1);
    if (place.row > last.row) {
      return bottom + (place.row - last.row - 1) * pitch;
    }
    if (place.row < first.row) {
      return top - (first.row - place.row) * pitch;
    }
    for (final ({int row, RenderBox box}) entry in laid) {
      if (entry.row == place.row) {
        return _offsetOf(entry.box);
      }
    }
    return null;
  }

  /// The scroll offset that puts the top of [box] at the top of its
  /// viewport.
  static double? _offsetOf(RenderBox box) {
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      box,
    );
    if (viewport == null || !box.hasSize) {
      return null;
    }
    final double offset = viewport.getOffsetToReveal(box, 0.0).offset;
    return offset.isFinite ? offset : null;
  }

  /// The stop of the view drawn at [rect], a rectangle in content
  /// coordinates, named [label].
  FocusNode? _stopAt(Rect rect, String? label, ScrollPosition position) {
    final double? top = _viewportTop;
    if (top == null) {
      return null;
    }
    final Offset shift = Offset(0, position.pixels - top);
    for (final FocusNode stop in node.traversalDescendants) {
      final Rect at = stop.rect.shift(shift);
      if (stop.debugLabel == label &&
          (at.top - rect.top).abs() < 0.5 &&
          (at.left - rect.left).abs() < 0.5) {
        return stop;
      }
    }
    return null;
  }
}

/// A policy used only to read the traversal order: its focus request records
/// the node instead of focusing it, so a read moves no focus. The order it
/// reads is the scope's own, each group sorted by its own policy.
final class _OrderProbe extends ReadingOrderTraversalPolicy {
  _OrderProbe() : this._(_Probed());

  _OrderProbe._(this._probed)
    : super(
        requestFocusCallback:
            (
              FocusNode node, {
              ScrollPositionAlignmentPolicy? alignmentPolicy,
              double? alignment,
              Duration? duration,
              Curve? curve,
            }) {
              _probed.node = node;
            },
      );

  final _Probed _probed;

  /// The node the last read would have focused.
  FocusNode? get probed => _probed.node;
  set probed(FocusNode? node) => _probed.node = node;

  /// The first of [stops], the stops of one row, in the traversal order
  /// [forward] or back: the first in reading order, then, when it belongs
  /// to a traversal group, the first of that group's stops in the group's
  /// own order.
  FocusNode firstOf(List<FocusNode> stops, {required bool forward}) {
    FocusNode pick(Iterable<FocusNode> sorted) =>
        forward ? sorted.first : sorted.last;
    final FocusNode first = pick(sortDescendants(stops, stops.first));
    final FocusTraversalPolicy? policy = FocusTraversalGroup.maybeOfNode(first);
    if (policy == null) {
      return first;
    }
    final List<FocusNode> group = <FocusNode>[
      for (final FocusNode stop in stops)
        if (identical(FocusTraversalGroup.maybeOfNode(stop), policy)) stop,
    ];
    return group.length < 2
        ? first
        : pick(policy.sortDescendants(group, first));
  }
}

/// The node an [_OrderProbe]'s last read would have focused.
final class _Probed {
  FocusNode? node;
}

/// One row of the rows at [index] of a view's ordered rows.
final class _Place {
  const _Place(this.index, this.rows, this.row);

  final int index;
  final MarkdownStopRows rows;
  final int row;
}

/// The scope through which the lazily built slivers of a scrolling view
/// register their rows with the view's [ScrollFocusReveal].
final class ScrollFocusRevealScope extends InheritedWidget {
  /// Creates the scope of [reveal] above [child].
  const ScrollFocusRevealScope({
    super.key,
    required this.reveal,
    required super.child,
  });

  /// The reveal the slivers below register with.
  final ScrollFocusReveal reveal;

  /// The reveal of the nearest scope above [context], or `null`.
  static ScrollFocusReveal? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ScrollFocusRevealScope>()
      ?.reveal;

  @override
  bool updateShouldNotify(ScrollFocusRevealScope oldWidget) =>
      !identical(reveal, oldWidget.reveal);
}

final class _RevealNextFocusAction extends NextFocusAction {
  _RevealNextFocusAction(this._reveal);

  final ScrollFocusReveal _reveal;

  @override
  bool invoke(NextFocusIntent intent) => _reveal.move(forward: true);
}

final class _RevealPreviousFocusAction extends PreviousFocusAction {
  _RevealPreviousFocusAction(this._reveal);

  final ScrollFocusReveal _reveal;

  @override
  bool invoke(PreviousFocusIntent intent) => _reveal.move(forward: false);
}
