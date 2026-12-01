import 'dart:collection';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';

/// The link reference definitions of a parsed document, with the span shifts
/// of incremental edits held as deltas and applied on read.
///
/// A parse wraps its first-wins definition map, in insertion order, without a
/// pass over its values ([LinkDefinitionMap.fresh]). Such a map has no deltas:
/// every accessor answers from that map directly and nothing is copied.
///
/// An incremental edit that moves the text after it calls [shiftSuffix]. The
/// result shares the parse's map and its table of base start offsets, and
/// records the shift as a run: from the first definition at or after the
/// edit's end, every definition moves by the edit's offset and line deltas.
/// A version holds at most [maxRuns] runs, as one [Int32List] of
/// `(fromIndex, offsetDelta, lineDelta)` triples that is never mutated after
/// construction. Finding where a shift starts is a binary search over the
/// current start offsets, so a keystroke costs O(log n) and allocates one
/// small map object and its runs, whatever the number of definitions.
///
/// A shift that would leave more than [maxRuns] runs folds every run into a
/// dense frame instead: one [Int32List] of current start offsets and, when
/// any definition's line moved, one of line deltas. That fold is an O(n) pass
/// over integers that allocates no definition or span, 8n bytes plus two
/// array headers, shared by every later version. Each shift adds at most one
/// run, so the fold happens at most once every [maxRuns] + 1 shifts, and its
/// amortised cost per keystroke is at most a [maxRuns]th of one fold even
/// when every keystroke lands in a new gap between definitions.
///
/// Retained memory: a version with runs keeps at most 320 bytes of its own,
/// in its map object and its runs. A fold's frame, the frame object and its
/// arrays, keeps at most 8n + 64 bytes, so a folded version keeps at most
/// 8n + 64 + 320. The allocator's page overhead for a large array, about
/// 64 bytes, is outside these figures.
///
/// A version with deltas answers [keys], [length], [isEmpty] and
/// [containsKey] from the parse's map. Its values ([operator []], [values],
/// [entries], [forEach]) are built once, on the first such read, into a map
/// in the same order whose definitions carry their shifted spans; a
/// definition whose total deltas are zero is the parse's own object. Every
/// accessor of every version equals what eagerly shifting each definition on
/// each edit gives, entry for entry and in the same order.
///
/// The parser's own lookups read only labels, destinations and titles, which
/// shifting never changes, so they go through [linkDefinitionsForLookup] and
/// never build the shifted values.
///
/// Correctness depends on start offsets being non-decreasing in insertion
/// order, which holds because definitions are inserted as their paragraph
/// closes, paragraphs close in source order, and every definition of one
/// paragraph starts at that paragraph's start. A shift selects exactly the
/// definitions that start at or after the threshold only while that order
/// holds; debug builds assert it whenever the base table is built and after
/// every shift.
final class LinkDefinitionMap
    extends UnmodifiableMapBase<String, MarkdownLinkDefinition> {
  LinkDefinitionMap._(this._origin, this._frame, this._runs);

  /// Wraps [definitions], a parse's freshly built map that nothing else
  /// mutates, without reading its values.
  factory LinkDefinitionMap.fresh(
    Map<String, MarkdownLinkDefinition> definitions,
  ) => LinkDefinitionMap._(_LinkDefinitionOrigin(definitions), null, null);

  /// The most runs a version holds before a shift folds them into a frame.
  static const int maxRuns = 16;

  final _LinkDefinitionOrigin _origin;
  final _LinkDefinitionFrame? _frame;
  final Int32List? _runs;
  Map<String, MarkdownLinkDefinition>? _materialized;

  /// The parse's map, in base coordinates and insertion order.
  Map<String, MarkdownLinkDefinition> get _base => _origin.definitions;

  /// Whether this version carries no span deltas, so its values are the
  /// parse's own.
  bool get _deltaFree => _frame == null && _runs == null;

  /// The map that answers value reads: the parse's map when there are no
  /// deltas, otherwise the shifted values, built on first use.
  Map<String, MarkdownLinkDefinition> get _resolved {
    if (_deltaFree) {
      return _base;
    }
    return _materialized ??= _materialize();
  }

  @override
  MarkdownLinkDefinition? operator [](Object? key) => _resolved[key];

  @override
  Iterable<String> get keys => _base.keys;

  @override
  int get length => _base.length;

  @override
  bool get isEmpty => _base.isEmpty;

  @override
  bool get isNotEmpty => _base.isNotEmpty;

  @override
  bool containsKey(Object? key) => _base.containsKey(key);

  @override
  bool containsValue(Object? value) => _resolved.containsValue(value);

  @override
  Iterable<MarkdownLinkDefinition> get values => _resolved.values;

  @override
  Iterable<MapEntry<String, MarkdownLinkDefinition>> get entries =>
      _resolved.entries;

  @override
  void forEach(void Function(String key, MarkdownLinkDefinition value) action) {
    _resolved.forEach(action);
  }

  /// Returns this map with every definition that currently starts at or
  /// after [threshold] moved by [offsetDelta] code units and [lineDelta]
  /// lines.
  ///
  /// Returns this map when both deltas are zero, when it is empty, or when no
  /// definition starts at or after [threshold]. Otherwise the result shares
  /// this map's parse map, base table and frame, and adds one run.
  LinkDefinitionMap shiftSuffix(int threshold, int offsetDelta, int lineDelta) {
    final int n = _base.length;
    if ((offsetDelta == 0 && lineDelta == 0) || n == 0) {
      return this;
    }
    final Int32List baseStarts = _origin.baseStarts();
    final _LinkDefinitionFrame? frame = _frame;
    final Int32List? runs = _runs;
    int lo = 0;
    int hi = n;
    while (lo < hi) {
      assert(LinkDefinitionMapProbe._step());
      final int mid = (lo + hi) >>> 1;
      final int start =
          (frame == null ? baseStarts[mid] : frame.starts[mid]) +
          _runOffsetAt(runs, mid);
      if (start >= threshold) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final int k = lo;
    if (k == n) {
      assert(LinkDefinitionMapProbe._shift(suffix: false));
      return this;
    }
    assert(LinkDefinitionMapProbe._shift(suffix: true));
    final Int32List nextRuns = _withBreakpoint(runs, k, offsetDelta, lineDelta);
    final LinkDefinitionMap next;
    if (nextRuns.length > maxRuns * 3) {
      next = LinkDefinitionMap._(
        _origin,
        _fold(baseStarts, frame, nextRuns, n),
        null,
      );
    } else {
      next = LinkDefinitionMap._(
        _origin,
        frame,
        nextRuns.isEmpty ? null : nextRuns,
      );
    }
    assert(next._currentStartsAreOrdered());
    return next;
  }

  /// The run offset delta of rank [i]: that of the last run starting at or
  /// before [i], or zero before the first run.
  static int _runOffsetAt(Int32List? runs, int i) {
    if (runs == null) {
      return 0;
    }
    int delta = 0;
    for (int r = 0; r < runs.length; r += 3) {
      if (runs[r] > i) {
        break;
      }
      delta = runs[r + 1];
    }
    return delta;
  }

  /// [runs] with a breakpoint at rank [k] and the deltas added from [k] on.
  /// A triple whose deltas equal the region before it (zero before the
  /// first triple) is dropped, so neighbours never repeat a delta.
  static Int32List _withBreakpoint(
    Int32List? runs,
    int k,
    int offsetDelta,
    int lineDelta,
  ) {
    final int count = runs == null ? 0 : runs.length;
    final Int32List out = Int32List(count + 3);
    int w = 0;
    int prevOffset = 0;
    int prevLine = 0;
    int r = 0;
    int atKOffset = 0;
    int atKLine = 0;
    while (r < count && runs![r] < k) {
      out[w] = runs[r];
      out[w + 1] = runs[r + 1];
      out[w + 2] = runs[r + 2];
      w += 3;
      prevOffset = atKOffset = runs[r + 1];
      prevLine = atKLine = runs[r + 2];
      r += 3;
    }
    if (r < count && runs![r] == k) {
      atKOffset = runs[r + 1];
      atKLine = runs[r + 2];
      r += 3;
    }
    int o = atKOffset + offsetDelta;
    int l = atKLine + lineDelta;
    if (o != prevOffset || l != prevLine) {
      out[w] = k;
      out[w + 1] = o;
      out[w + 2] = l;
      w += 3;
      prevOffset = o;
      prevLine = l;
    }
    while (r < count) {
      o = runs![r + 1] + offsetDelta;
      l = runs[r + 2] + lineDelta;
      if (o != prevOffset || l != prevLine) {
        out[w] = runs[r];
        out[w + 1] = o;
        out[w + 2] = l;
        w += 3;
        prevOffset = o;
        prevLine = l;
      }
      r += 3;
    }
    return w == out.length ? out : out.sublist(0, w);
  }

  /// Folds [frame] and [runs] into one dense frame of current starts and
  /// line deltas.
  static _LinkDefinitionFrame _fold(
    Int32List baseStarts,
    _LinkDefinitionFrame? frame,
    Int32List runs,
    int n,
  ) {
    assert(LinkDefinitionMapProbe._compaction());
    final Int32List starts = Int32List(n);
    final Int32List lines = Int32List(n);
    final Int32List? frameLines = frame?.lineDeltas;
    bool anyLine = false;
    int r = 0;
    int runOffset = 0;
    int runLine = 0;
    for (int i = 0; i < n; i++) {
      while (r < runs.length && runs[r] <= i) {
        runOffset = runs[r + 1];
        runLine = runs[r + 2];
        r += 3;
      }
      starts[i] = (frame == null ? baseStarts[i] : frame.starts[i]) + runOffset;
      final int line = (frameLines == null ? 0 : frameLines[i]) + runLine;
      lines[i] = line;
      if (line != 0) {
        anyLine = true;
      }
    }
    return _LinkDefinitionFrame(starts, anyLine ? lines : null);
  }

  /// Builds the shifted values in the parse map's order.
  Map<String, MarkdownLinkDefinition> _materialize() {
    assert(LinkDefinitionMapProbe._materialization());
    final Int32List baseStarts = _origin.baseStarts();
    final _LinkDefinitionFrame? frame = _frame;
    final Int32List? frameStarts = frame?.starts;
    final Int32List? frameLines = frame?.lineDeltas;
    final Int32List runs = _runs ?? _noRuns;
    final Map<String, MarkdownLinkDefinition> out =
        <String, MarkdownLinkDefinition>{};
    int i = 0;
    int r = 0;
    int runOffset = 0;
    int runLine = 0;
    _base.forEach((String key, MarkdownLinkDefinition def) {
      while (r < runs.length && runs[r] <= i) {
        runOffset = runs[r + 1];
        runLine = runs[r + 2];
        r += 3;
      }
      int offsetDelta = runOffset;
      int lineDelta = runLine;
      if (frameStarts != null) {
        offsetDelta += frameStarts[i] - baseStarts[i];
      }
      if (frameLines != null) {
        lineDelta += frameLines[i];
      }
      out[key] = offsetDelta == 0 && lineDelta == 0
          ? def
          : MarkdownLinkDefinition(
              label: def.label,
              normalizedLabel: def.normalizedLabel,
              destination: def.destination,
              title: def.title,
              span: def.span.shift(offsetDelta, lineDelta),
            );
      i++;
    });
    return out;
  }

  /// Whether this version's current start offsets are non-decreasing in
  /// insertion order. Used by debug assertions only.
  bool _currentStartsAreOrdered() {
    if (_deltaFree) {
      return true;
    }
    final Int32List baseStarts = _origin.baseStarts();
    final Int32List? frameStarts = _frame?.starts;
    final Int32List runs = _runs ?? _noRuns;
    int r = 0;
    int runOffset = 0;
    int previous = -1 << 31;
    for (int i = 0; i < baseStarts.length; i++) {
      while (r < runs.length && runs[r] <= i) {
        runOffset = runs[r + 1];
        r += 3;
      }
      final int start =
          (frameStarts == null ? baseStarts[i] : frameStarts[i]) + runOffset;
      if (start < previous) {
        return false;
      }
      previous = start;
    }
    return true;
  }

  static final Int32List _noRuns = Int32List(0);

  /// Shifts every definition of [definitions] that starts at or after
  /// [dirtyOldEnd] by [offsetDelta] and [lineDelta], eagerly and in one pass,
  /// for a map that is not a [LinkDefinitionMap]. Exact for any insertion
  /// order; returns [definitions] when nothing moves.
  static Map<String, MarkdownLinkDefinition> shiftPlainMap(
    Map<String, MarkdownLinkDefinition> definitions, {
    required int dirtyOldEnd,
    required int offsetDelta,
    required int lineDelta,
  }) {
    if (definitions.isEmpty || (offsetDelta == 0 && lineDelta == 0)) {
      return definitions;
    }
    bool anyNeedsShift = false;
    for (final MarkdownLinkDefinition def in definitions.values) {
      if (def.span.startOffset >= dirtyOldEnd) {
        anyNeedsShift = true;
        break;
      }
    }
    if (!anyNeedsShift) {
      return definitions;
    }
    final Map<String, MarkdownLinkDefinition> next =
        <String, MarkdownLinkDefinition>{};
    for (final MapEntry<String, MarkdownLinkDefinition> entry
        in definitions.entries) {
      final MarkdownLinkDefinition def = entry.value;
      next[entry.key] = def.span.startOffset >= dirtyOldEnd
          ? MarkdownLinkDefinition(
              label: def.label,
              normalizedLabel: def.normalizedLabel,
              destination: def.destination,
              title: def.title,
              span: def.span.shift(offsetDelta, lineDelta),
            )
          : def;
    }
    return freezeFreshMap(next);
  }
}

/// Returns the map whose labels, destinations and titles [definitions]
/// answers with, without building shifted spans: the parse's map for a
/// [LinkDefinitionMap], and [definitions] itself otherwise.
Map<String, MarkdownLinkDefinition> linkDefinitionsForLookup(
  Map<String, MarkdownLinkDefinition> definitions,
) => definitions is LinkDefinitionMap ? definitions._base : definitions;

/// A parse's definition map and the base start offsets of its definitions,
/// shared by every version derived from that parse.
final class _LinkDefinitionOrigin {
  _LinkDefinitionOrigin(this.definitions);

  final Map<String, MarkdownLinkDefinition> definitions;

  /// Each definition's base start offset in insertion order, built by the
  /// first shift of any version.
  Int32List? _starts;

  Int32List baseStarts() => _starts ??= _buildStarts();

  Int32List _buildStarts() {
    assert(LinkDefinitionMapProbe._baseStartsBuild());
    final Int32List starts = Int32List(definitions.length);
    int i = 0;
    for (final MarkdownLinkDefinition def in definitions.values) {
      starts[i++] = def.span.startOffset;
    }
    assert(() {
      for (int j = 1; j < starts.length; j++) {
        if (starts[j] < starts[j - 1]) {
          return false;
        }
      }
      return true;
    }(), 'link definition start offsets must follow insertion order');
    return starts;
  }
}

/// Every definition's current start offset, and its line delta from its
/// base span when any is nonzero, after a fold of runs.
final class _LinkDefinitionFrame {
  _LinkDefinitionFrame(this.starts, this.lineDeltas);

  final Int32List starts;
  final Int32List? lineDeltas;
}

/// Counts of [LinkDefinitionMap] work, kept by debug assertions only so
/// release builds never touch them.
@visibleForTesting
abstract final class LinkDefinitionMapProbe {
  /// Value maps built from deltas.
  static int materializations = 0;

  /// Base start tables built.
  static int baseStartsBuilds = 0;

  /// Binary-search steps taken by [LinkDefinitionMap.shiftSuffix].
  static int searchSteps = 0;

  /// Folds of runs into a frame.
  static int compactions = 0;

  /// Shifts that found a definition at or after the threshold (k < n).
  static int suffixShifts = 0;

  /// Shifts that found none (k == n) and returned the map unchanged.
  static int emptySuffixShifts = 0;

  /// Sets every count to zero.
  static void reset() {
    materializations = 0;
    baseStartsBuilds = 0;
    searchSteps = 0;
    compactions = 0;
    suffixShifts = 0;
    emptySuffixShifts = 0;
  }

  static bool _materialization() {
    materializations++;
    return true;
  }

  static bool _baseStartsBuild() {
    baseStartsBuilds++;
    return true;
  }

  static bool _step() {
    searchSteps++;
    return true;
  }

  static bool _compaction() {
    compactions++;
    return true;
  }

  static bool _shift({required bool suffix}) {
    if (suffix) {
      suffixShifts++;
    } else {
      emptySuffixShifts++;
    }
    return true;
  }
}
