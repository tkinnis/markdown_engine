import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'block_direction.dart';
import 'debug_counters.dart';
import 'drawn_inline.dart';
import 'html_block_parser.dart';
import 'options.dart';
import 'slugs.dart';
import 'text_source_map.dart';

/// Package-internal mixin making a [ListBase] strictly unmodifiable across all
/// mutating operations (including `sort`, `shuffle`, and `clear`).
mixin PackageUnmodifiableListMixin<T> on ListBase<T> {
  static Never _unsupported() =>
      throw UnsupportedError('Cannot modify an unmodifiable list');

  @override
  void operator []=(int index, T value) => _unsupported();

  @override
  set length(int newLength) => _unsupported();

  @override
  void add(T element) => _unsupported();

  @override
  void addAll(Iterable<T> iterable) => _unsupported();

  @override
  void clear() => _unsupported();

  @override
  void fillRange(int start, int end, [T? fill]) => _unsupported();

  @override
  void insert(int index, T element) => _unsupported();

  @override
  void insertAll(int index, Iterable<T> iterable) => _unsupported();

  @override
  bool remove(Object? element) => _unsupported();

  @override
  T removeAt(int index) => _unsupported();

  @override
  T removeLast() => _unsupported();

  @override
  void removeRange(int start, int end) => _unsupported();

  @override
  void removeWhere(bool Function(T element) test) => _unsupported();

  @override
  void replaceRange(int start, int end, Iterable<T> newContents) =>
      _unsupported();

  @override
  void retainWhere(bool Function(T element) test) => _unsupported();

  @override
  void setAll(int index, Iterable<T> iterable) => _unsupported();

  @override
  void setRange(
    int start,
    int end,
    Iterable<T> iterable, [
    int skipCount = 0,
  ]) => _unsupported();

  @override
  void shuffle([math.Random? random]) => _unsupported();

  @override
  void sort([int Function(T a, T b)? compare]) => _unsupported();
}

/// Returns an unmodifiable view of [list] in O(1), avoiding redundant wrapping
/// when [list] is already empty or an [UnmodifiableListView].
List<T> freezeList<T>(List<T> list) {
  if (list.isEmpty) {
    return const <Never>[];
  }
  if (list is UnmodifiableListView<T>) {
    return list;
  }
  return UnmodifiableListView<T>(List<T>.of(list, growable: false));
}

/// Returns a single-element unmodifiable [List] containing [element] in one
/// small allocation.
List<T> freezeSingleton<T>(T element) => freezeFreshList<T>(<T>[element]);

/// Shared empty unmodifiable block list preserving a uniform backing list type.
final List<MarkdownBlockNode> emptyFrozenBlockList =
    UnmodifiableListView<MarkdownBlockNode>(<MarkdownBlockNode>[]);

/// Shared empty unmodifiable inline list preserving a uniform backing list type.
final List<MarkdownInlineNode> emptyFrozenInlineList =
    UnmodifiableListView<MarkdownInlineNode>(<MarkdownInlineNode>[]);

/// Shared empty unmodifiable table cell list preserving a uniform backing list type.
final List<TableCellNode> emptyFrozenTableCellList =
    UnmodifiableListView<TableCellNode>(<TableCellNode>[]);

/// Shared empty unmodifiable table row list preserving a uniform backing list type.
final List<List<TableCellNode>> emptyFrozenTableRowList =
    UnmodifiableListView<List<TableCellNode>>(<List<TableCellNode>>[]);

final List<TableAlignment> _emptyFrozenTableAlignments =
    UnmodifiableListView<TableAlignment>(<TableAlignment>[]);

/// Shared empty unmodifiable list item list preserving a uniform backing list
/// type.
final List<ListItemNode> emptyFrozenListItemList =
    UnmodifiableListView<ListItemNode>(<ListItemNode>[]);

final List<DefinitionGroup> _emptyFrozenDefGroups =
    UnmodifiableListView<DefinitionGroup>(<DefinitionGroup>[]);

final List<List<MarkdownBlockNode>> _emptyFrozenDefBodies =
    UnmodifiableListView<List<MarkdownBlockNode>>(<List<MarkdownBlockNode>>[]);

final List<FootnoteDefinitionNode> _emptyFrozenFootnoteDefs =
    UnmodifiableListView<FootnoteDefinitionNode>(<FootnoteDefinitionNode>[]);

/// Returns an unmodifiable [UnmodifiableListView] of [list], or [emptyView]
/// when it is empty. A list that is such a view already comes back as it is,
/// empty or not: an empty one can be the inline list of a block whose raw tags
/// draw nothing, which the document stream finds them by
/// ([freezeFedInlines]).
List<T> _toUniformFrozenList<T>(List<T> list, List<T> emptyView) {
  if (list is UnmodifiableListView<T>) {
    return list;
  }
  if (list.isEmpty) {
    return emptyView;
  }
  return UnmodifiableListView<T>(List<T>.of(list, growable: false));
}

/// A fresh growable list of [list]'s elements from [start] to [end] (the
/// list's end when null), read by index: a frozen list is a view, whose
/// `sublist` and spread copy through an iterator.
List<T> copyListRange<T>(List<T> list, int start, [int? end]) {
  assert(start >= 0 && start <= list.length);
  final int stop = end ?? list.length;
  if (stop <= start) {
    return <T>[];
  }
  final List<T> out = List<T>.filled(stop - start, list[start], growable: true);
  for (int i = start + 1; i < stop; i++) {
    out[i - start] = list[i];
  }
  return out;
}

/// A fresh growable list of [list]'s elements, read by index, followed by
/// [last].
List<T> copyListAdding<T>(List<T> list, T last) {
  final int n = list.length;
  final List<T> out = List<T>.filled(n + 1, last, growable: true);
  for (int i = 0; i < n; i++) {
    out[i] = list[i];
  }
  return out;
}

/// Freezes a freshly created, non-escaped [list] into an immutable [List] with
/// minimal allocation overhead.
List<T> freezeFreshList<T>(List<T> list) {
  if (list.isEmpty) {
    return const <Never>[];
  }
  return UnmodifiableListView<T>(list);
}

/// Freezes a freshly created, non-escaped [map] into an immutable [Map]
/// without copying its entries.
Map<K, V> freezeFreshMap<K, V>(Map<K, V> map) {
  if (map.isEmpty) {
    return const <Never, Never>{};
  }
  return UnmodifiableMapView<K, V>(map);
}

/// Wraps an already-fixed-length, non-escaped [fixedList] directly in an
/// [UnmodifiableListView] without allocating a duplicate copy.
List<T> wrapFixedUnmodifiableList<T>(List<T> fixedList) {
  if (fixedList.isEmpty) {
    return const <Never>[];
  }
  if (fixedList is UnmodifiableListView<T>) {
    return fixedList;
  }
  return UnmodifiableListView<T>(fixedList);
}

/// Returns an unmodifiable map view of [map] in O(1), avoiding redundant wrapping.
Map<K, V> freezeMap<K, V>(Map<K, V> map) {
  if (map.isEmpty) {
    return const <Never, Never>{};
  }
  if (map is UnmodifiableMapView<K, V>) {
    return map;
  }
  return UnmodifiableMapView<K, V>(Map<K, V>.of(map));
}

List<T> _asUnmodifiableListView<T>(List<T> list) {
  if (list.isEmpty) {
    return const <Never>[];
  }
  if (list is UnmodifiableListView<T>) {
    return list;
  }
  return UnmodifiableListView<T>(list);
}

Map<K, V> _asUnmodifiableMapView<K, V>(Map<K, V> map) {
  if (map.isEmpty) {
    return const <Never, Never>{};
  }
  if (map is UnmodifiableMapView<K, V>) {
    return map;
  }
  return UnmodifiableMapView<K, V>(map);
}

/// Shared lazy batch computing deduplicated heading anchor slugs only when
/// `HeadingNode.slug` or `MarkdownDocument.outline` is actually accessed.
final class HeadingSlugBatch {
  /// Creates a [HeadingSlugBatch], optionally seeded with `initialGenerator`
  /// or a prefix of previously settled heading texts.
  HeadingSlugBatch([
    this._initialGenerator,
    List<String>? seedHeadingTexts,
    this._seedHeadingCount = 0,
    this._style = MarkdownSlugStyle.engine,
  ]) : _seedHeadingTexts = seedHeadingTexts ?? _emptySeedTexts;

  static final List<String> _emptySeedTexts = <String>[];

  HeadingSlugGenerator? _initialGenerator;
  List<String> _seedHeadingTexts;
  final int _seedHeadingCount;
  final MarkdownSlugStyle _style;
  final List<_LazyHeadingSlug> _entries = <_LazyHeadingSlug>[];
  bool _resolved = false;

  _LazyHeadingSlug _register(String text) {
    final _LazyHeadingSlug entry = _LazyHeadingSlug(this, text);
    _entries.add(entry);
    return entry;
  }

  /// Resolves all registered heading slugs in document order once.
  void resolveAll() {
    if (_resolved) {
      return;
    }
    _resolved = true;
    final HeadingSlugGenerator gen =
        _initialGenerator ?? HeadingSlugGenerator(style: _style);
    final List<String> seedTexts = _seedHeadingTexts;
    final List<String?>? memo = _seedHeadingCount > 0 && seedTexts.isNotEmpty
        ? settledSlugBaseMemo[seedTexts]
        : null;
    if (memo != null) {
      for (int i = 0; i < _seedHeadingCount; i++) {
        while (memo.length <= i) {
          memo.add(null);
        }
        generateSlugFromBase(
          gen,
          memo[i] ??= slugifyHeadingText(seedTexts[i], style: gen.style),
        );
      }
      _seedHeadingTexts = _emptySeedTexts;
    } else if (_seedHeadingCount > 0 && seedTexts.isNotEmpty) {
      for (int i = 0; i < _seedHeadingCount; i++) {
        gen.generate(seedTexts[i]);
      }
      _seedHeadingTexts = _emptySeedTexts;
    }
    for (int i = 0; i < _entries.length; i++) {
      final _LazyHeadingSlug entry = _entries[i];
      entry._slug = gen.generate(entry._text);
    }
    _entries.clear();
    _initialGenerator = null;
  }
}

/// Streaming only: slug bases memoized per settled-heading list, keyed by
/// the list a streaming controller passes as seeds, so each settled heading
/// is slugified once however many slug batches replay it.
final Expando<List<String?>> settledSlugBaseMemo = Expando<List<String?>>();

final class _LazyHeadingSlug {
  _LazyHeadingSlug(this._batch, this._text);

  final HeadingSlugBatch _batch;
  final String _text;
  String? _slug;

  String get value {
    final String? cached = _slug;
    if (cached != null) {
      return cached;
    }
    _batch.resolveAll();
    return _slug!;
  }
}

/// UTF-16 source offset and 1-based line span for a parsed AST node.
///
/// Offsets count any skipped leading `U+FEFF` byte-order mark at offset `0`
/// of the normalized source.
@immutable
final class SourceSpan {
  /// Creates a [SourceSpan].
  const SourceSpan({
    required this.startOffset,
    required this.endOffset,
    required this.startLine,
    required this.endLine,
  }) : assert(startOffset >= 0, 'startOffset must be non-negative'),
       assert(endOffset >= startOffset, 'endOffset must be >= startOffset'),
       assert(startLine >= 0, 'startLine must be non-negative'),
       assert(endLine >= startLine, 'endLine must be >= startLine');

  const SourceSpan._unchecked({
    required this.startOffset,
    required this.endOffset,
    required this.startLine,
    required this.endLine,
  });

  /// Empty synthetic span at offset `0`, line `0`.
  ///
  /// [shift] returns this span, and any span equal to it, unchanged.
  static const SourceSpan zero = SourceSpan._unchecked(
    startOffset: 0,
    endOffset: 0,
    startLine: 0,
    endLine: 0,
  );

  /// Inclusive UTF-16 start offset within the normalized source text.
  final int startOffset;

  /// Exclusive UTF-16 end offset within the normalized source text.
  final int endOffset;

  /// 1-based start line number (or `0` for synthetic nodes).
  final int startLine;

  /// 1-based inclusive end line number (or `0` for synthetic nodes).
  final int endLine;

  /// Length of the spanned slice in UTF-16 code units.
  int get length => endOffset - startOffset;

  /// Returns a shifted copy of this span for incremental AST reuse.
  ///
  /// [SourceSpan.zero], the span of a synthetic node, and any span equal to
  /// it come back unchanged, so a synthetic node in a shifted block keeps the
  /// span a fresh parse gives it. Every other span shifts its offsets, and
  /// each line that is not `0`, by the deltas; that includes a line-`0` span
  /// with offsets.
  SourceSpan shift(int offsetDelta, int lineDelta) {
    if ((offsetDelta == 0 && lineDelta == 0) ||
        (startLine == 0 &&
            endLine == 0 &&
            startOffset == 0 &&
            endOffset == 0)) {
      return this;
    }
    return _shiftNonZero(offsetDelta, lineDelta);
  }

  /// [shift] for a delta the caller has already found non-zero.
  ///
  /// Every block `shiftSpan` returns itself for `(0, 0)` before it copies, so
  /// its copy calls this instead of [shift]: inlined there, the span
  /// arithmetic runs without a call or a second zero test. Every block copy
  /// but ListItemNode's reads its source's `contentIdentity` into a local
  /// before this allocation, with its other field reads, so the identity is
  /// not reloaded after it; ListItemNode's copy runs fewer instructions
  /// reading it last.
  ///
  /// It keeps no [SourceSpan.zero] rule: [shift] applies that before calling
  /// it. A parsed block's span starts on line `1` or later, so no block of a
  /// parsed document holds a span equal to [SourceSpan.zero]. A block built
  /// through a public constructor defaults its span to [SourceSpan.zero], and
  /// its `shiftSpan` moves that span by the deltas like any other.
  @pragma('vm:prefer-inline')
  SourceSpan _shiftNonZero(int offsetDelta, int lineDelta) => SourceSpan(
    startOffset: startOffset + offsetDelta,
    endOffset: endOffset + offsetDelta,
    startLine: startLine == 0 ? 0 : startLine + lineDelta,
    endLine: endLine == 0 ? 0 : endLine + lineDelta,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SourceSpan &&
          startOffset == other.startOffset &&
          endOffset == other.endOffset &&
          startLine == other.startLine &&
          endLine == other.endLine;

  @override
  int get hashCode => Object.hash(startOffset, endOffset, startLine, endLine);

  @override
  String toString() =>
      'SourceSpan($startOffset..$endOffset, L$startLine..L$endLine)';
}

/// GitHub-style blockquote alert categories.
enum AlertKind {
  /// Informational note (`[!NOTE]`).
  note,

  /// Helpful tip (`[!TIP]`).
  tip,

  /// Crucial information (`[!IMPORTANT]`).
  important,

  /// Warning notice (`[!WARNING]`).
  warning,

  /// Danger or caution notice (`[!CAUTION]`).
  caution,
}

/// Horizontal cell alignment for GFM tables and aligned containers.
enum TableAlignment {
  /// No explicit alignment specified.
  none,

  /// Left-aligned content (`:---`).
  left,

  /// Center-aligned content (`:---:`).
  center,

  /// Right-aligned content (`---:`).
  right,
}

/// Plain-text serialization mode for `MarkdownDocument.toPlainText` and
/// `MarkdownEngine.toPlainText`.
enum MarkdownTextStyle {
  /// Source-oriented plain text preserving soft line breaks as `'\n'`,
  /// numbered footnote prefixes (`'1. '`), thematic break `'---'` markers, and
  /// omitting frontmatter.
  source,

  /// Rendered plain text matching GitHub browser `innerText` copy semantics:
  /// soft breaks collapse to single spaces (`' '`), alert titles are included,
  /// list markers, task checkboxes, footnote ordinal prefixes, and `<hr>`
  /// rules are omitted, frontmatter is included when shown, and footnote
  /// back-link arrows (`'↩'`) are preserved.
  rendered,
}

/// The limit behind a [MarkdownOmission].
///
/// The six kinds cover every limit that leaves content out; a limit that
/// keeps content in another shape, such as an HTML depth bound or a Markdown
/// table cap, leaves nothing out and has no kind. A kind added later breaks
/// a `switch` over every kind, so such a switch should have a default arm.
enum MarkdownOmissionKind {
  /// HTML table rows past `MarkdownBudgets.maxHtmlTableRows`; counted.
  htmlTableRows,

  /// HTML table grid columns past `MarkdownBudgets.maxHtmlTableColumns`;
  /// counted.
  htmlTableColumns,

  /// HTML `<li>` elements past `MarkdownBudgets.maxHtmlListItems`; counted.
  htmlListItems,

  /// The rest of an HTML block's conversion after
  /// `MarkdownBudgets.maxHtmlBlocks` or `MarkdownBudgets.maxHtmlInlines`
  /// stopped it; not counted.
  htmlBlockRest,

  /// Frontmatter entries past the 1,024 entries a frontmatter block keeps;
  /// counted.
  frontmatterEntries,

  /// The rest of the document after `MarkdownBudgets.maxBlocks`, or the rest
  /// of an HTML export after `MarkdownBudgets.maxOutputBytes`; not counted.
  documentRest,
}

/// What a content-dropping limit left out, with the words that say so.
///
/// A node reports its omissions through [MarkdownBlockNode.omissions] in
/// drawing order. The words are English; a host that words them otherwise
/// passes a [MarkdownOmissionText].
@immutable
final class MarkdownOmission {
  /// Creates a [MarkdownOmission] of [kind] that left out [count] rows,
  /// columns, items or entries.
  const MarkdownOmission({required this.kind, this.count = 0});

  /// The limit that left the content out.
  final MarkdownOmissionKind kind;

  /// The rows, columns, items or entries left out, for the counted kinds;
  /// `0` for [MarkdownOmissionKind.htmlBlockRest] and
  /// [MarkdownOmissionKind.documentRest].
  final int count;

  /// What was left out, as a reader hears it: `2 more rows omitted`,
  /// `1 more item omitted`, `the rest of this HTML block is omitted`.
  String get description => switch (kind) {
    MarkdownOmissionKind.htmlTableRows =>
      '$count more ${count == 1 ? 'row' : 'rows'} omitted',
    MarkdownOmissionKind.htmlTableColumns =>
      '$count more ${count == 1 ? 'column' : 'columns'} omitted',
    MarkdownOmissionKind.htmlListItems =>
      '$count more ${count == 1 ? 'item' : 'items'} omitted',
    MarkdownOmissionKind.htmlBlockRest =>
      'the rest of this HTML block is omitted',
    MarkdownOmissionKind.frontmatterEntries =>
      '$count more frontmatter ${count == 1 ? 'entry' : 'entries'} omitted',
    MarkdownOmissionKind.documentRest => 'the rest of the document is omitted',
  };

  /// The notice the outputs write: an ellipsis (`U+2026`), a space and
  /// [description].
  String get notice => '\u2026 $description';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownOmission && kind == other.kind && count == other.count;

  @override
  int get hashCode => Object.hash(kind, count);

  @override
  String toString() => 'MarkdownOmission(${kind.name}, count: $count)';
}

/// Package-internal: the omissions of a node or fragment that ends where
/// `MarkdownBudgets.maxHtmlBlocks` or `MarkdownBudgets.maxHtmlInlines`
/// stopped an HTML conversion, as one unmodifiable list.
const List<MarkdownOmission> htmlBlockRestOmissions = <MarkdownOmission>[
  MarkdownOmission(kind: MarkdownOmissionKind.htmlBlockRest),
];

/// Words a host gives an [omission] in place of [MarkdownOmission.notice].
///
/// An empty string leaves that notice out of every output: plain text
/// writes no paragraph for it and the HTML export writes no
/// `<p class="markdown-omitted">` for it.
typedef MarkdownOmissionText = String Function(MarkdownOmission omission);

/// Package-internal: the text every output writes for [omission], [custom]'s
/// words when a host gives them and [MarkdownOmission.notice] otherwise, or
/// `null` when those words are empty and the output writes no notice.
@internal
String? formatOmission(
  MarkdownOmission omission,
  MarkdownOmissionText? custom,
) {
  final String words = custom != null ? custom(omission) : omission.notice;
  return words.isEmpty ? null : words;
}

/// Package-internal: the omission of the rest of a document, which
/// `MarkdownDocument.omittedRest` or `MarkdownBudgets.maxOutputBytes` leaves
/// out.
const MarkdownOmission documentRestOmission = MarkdownOmission(
  kind: MarkdownOmissionKind.documentRest,
);

/// Package-internal: a document's plain [text] with the notice of
/// [documentRestOmission] last, as a paragraph of its own, in [custom]'s
/// words when a host gives them ([formatOmission]).
@internal
String withDocumentRestNotice(String text, MarkdownOmissionText? custom) {
  final String? notice = formatOmission(documentRestOmission, custom);
  if (notice == null) {
    return text;
  }
  return text.isEmpty ? notice : '$text\n\n$notice';
}

/// Parsed document frontmatter extracted from leading YAML (`---`) or TOML
/// (`+++`) blocks.
@immutable
final class MarkdownFrontmatter {
  /// Creates a [MarkdownFrontmatter].
  const MarkdownFrontmatter({
    required this.raw,
    this.format = 'yaml',
    Map<String, Object?> entries = const <String, Object?>{},
    this.omittedEntryCount = 0,
    // ignore: prefer_initializing_formals
  }) : _entries = entries;

  /// Maximum nesting depth parsed for structured YAML and TOML frontmatter
  /// tables, mappings, arrays, and sequences before falling back to raw
  /// frontmatter text.
  static const int maxStructuredDepth = 16;

  /// Frontmatter syntax format (`'yaml'` or `'toml'`).
  final String format;

  /// Raw frontmatter body text between the opening and closing delimiters.
  final String raw;

  final Map<String, Object?> _entries;

  /// Parsed top-level structured scalar, list, and map entries.
  Map<String, Object?> get entries => _asUnmodifiableMapView(_entries);

  /// The entries left out of [entries] past the 1,024 entries one
  /// frontmatter block keeps, counted as the budget counts kept ones: a new
  /// key, a sequence or array element, and a TOML `[[table]]` element.
  ///
  /// A repeated key that replaces a kept one is no entry. `0` when every
  /// entry was kept, and when the parse fell back to no [entries] at all,
  /// since [raw] then holds the whole text.
  final int omittedEntryCount;

  /// Looks up a scalar or structured entry by [key].
  Object? operator [](String key) => _entries[key];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownFrontmatter &&
          format == other.format &&
          raw == other.raw &&
          omittedEntryCount == other.omittedEntryCount &&
          _deepMapEquals(_entries, other._entries);

  @override
  int get hashCode =>
      Object.hash(format, raw, omittedEntryCount, _deepMapHash(_entries));

  @override
  String toString() => omittedEntryCount == 0
      ? 'MarkdownFrontmatter(format: $format, entries: ${_entries.length})'
      : 'MarkdownFrontmatter(format: $format, entries: ${_entries.length}, '
            'omitted: $omittedEntryCount)';
}

/// Heading entry in a document outline with resolved anchor slug and line.
@immutable
final class MarkdownOutlineItem {
  /// Creates a [MarkdownOutlineItem].
  const MarkdownOutlineItem({
    required this.text,
    required this.level,
    required this.line,
    required this.slug,
    this.span = SourceSpan.zero,
  });

  /// Plain-text heading label.
  ///
  /// For a raw HTML heading that holds blocks, the drawn text of the whole
  /// element, with one space between two blocks.
  final String text;

  /// Heading level (`1` through `6`).
  final int level;

  /// 1-based line number where the heading begins.
  final int line;

  /// Explicit ID override or generated GitHub-style slug.
  final String slug;

  /// Source span of the heading node.
  final SourceSpan span;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownOutlineItem &&
          text == other.text &&
          level == other.level &&
          line == other.line &&
          slug == other.slug &&
          span == other.span;

  @override
  int get hashCode => Object.hash(text, level, line, slug, span);

  @override
  String toString() =>
      'MarkdownOutlineItem(H$level "$text", line: $line, slug: "$slug")';
}

/// Unmatched footnote reference (`[^label]`) whose label has no corresponding
/// footnote definition in the document.
@immutable
final class MarkdownFootnoteReference {
  /// Creates a [MarkdownFootnoteReference].
  const MarkdownFootnoteReference({
    required this.label,
    this.span = SourceSpan.zero,
  });

  /// Raw footnote label text written inside `[^...]` (with `\|` unescaped to
  /// `|` inside GFM pipe-table cells, matching footnote definition lookup).
  final String label;

  /// Exact normalized-source span of the `[^label]` token.
  final SourceSpan span;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownFootnoteReference &&
          label == other.label &&
          span == other.span;

  @override
  int get hashCode => Object.hash(label, span);

  @override
  String toString() => 'MarkdownFootnoteReference("[^$label]", span: $span)';
}

/// Resolved CommonMark link reference definition (`[label]: destination "title"`).
@immutable
final class MarkdownLinkDefinition {
  /// Creates a [MarkdownLinkDefinition].
  const MarkdownLinkDefinition({
    required this.label,
    required this.normalizedLabel,
    required this.destination,
    this.title,
    this.span = SourceSpan.zero,
  });

  /// Original label text inside brackets.
  final String label;

  /// Whitespace-collapsed and Unicode-case-folded label key.
  final String normalizedLabel;

  /// Resolved link destination URI.
  final String destination;

  /// Optional unescaped title string.
  final String? title;

  /// Source span of the link reference definition. Covers the definition
  /// from its `[` to its last destination or title character, on its own
  /// lines.
  final SourceSpan span;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownLinkDefinition &&
          label == other.label &&
          normalizedLabel == other.normalizedLabel &&
          destination == other.destination &&
          title == other.title &&
          span == other.span;

  @override
  int get hashCode =>
      Object.hash(label, normalizedLabel, destination, title, span);
}

/// The frozen-children bit of [TableCellNode._flags].
const int _tableCellFrozenBit = 1;

/// The HTML header (`<th>`) bit of [TableCellNode._flags].
const int _tableCellHtmlHeaderBit = 2;

/// Where the HTML cell's [HtmlDirection] code starts in
/// [TableCellNode._flags].
const int _tableCellDirectionShift = 2;

/// Where the cell's `rowspan` count starts in [TableCellNode._flags].
const int _tableCellRowspanShift = 4;

/// The frozen-lists bit of [TableNode._flags].
const int _tableFrozenBit = 1;

/// The bit of [TableNode._flags] recording that a cell spans more than one
/// row.
const int _tableHasRowSpansBit = 2;

/// The bit of [TableNode._flags] recording that a caption or a cell holds
/// blocks.
const int _tableHoldsBlocksBit = 4;

/// The bit of [TableNode._flags] marking a table whose row-span and
/// block facts are not recorded, so readers scan its cells.
const int _tableFactsUnrecordedBit = 8;

/// The recorded-fact bits of [TableNode._flags], which every copy of a table
/// keeps.
const int _tableFactBits =
    _tableHasRowSpansBit | _tableHoldsBlocksBit | _tableFactsUnrecordedBit;

/// Single cell within a [TableNode] header or body row.
@immutable
final class TableCellNode {
  /// Creates a [TableCellNode].
  const TableCellNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    this.alignment = TableAlignment.none,
    this.colspan = 1,
    int rowspan = 1,
    this.span = SourceSpan.zero,
    // ignore: prefer_initializing_formals
  }) : assert(colspan >= 1, 'colspan must be at least 1'),
       assert(rowspan >= 1, 'rowspan must be at least 1'),
       _children = children,
       _flags = rowspan << _tableCellRowspanShift,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [directionCode] is an [HtmlDirection] code, which only the HTML cell
  /// class passes.
  const TableCellNode._frozen({
    required List<MarkdownInlineNode> children,
    required this.alignment,
    required this.span,
    this.colspan = 1,
    int rowspan = 1,
    bool isHtmlHeaderCell = false,
    int directionCode = 0,
  }) : assert(colspan >= 1, 'colspan must be at least 1'),
       assert(rowspan >= 1, 'rowspan must be at least 1'),
       _children = children,
       _flags =
           _tableCellFrozenBit |
           (isHtmlHeaderCell ? _tableCellHtmlHeaderBit : 0) |
           (directionCode << _tableCellDirectionShift) |
           (rowspan << _tableCellRowspanShift),
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [directionCode] is an [HtmlDirection] code, which only the HTML cell
  /// class passes.
  const TableCellNode._shifted({
    required List<MarkdownInlineNode> children,
    required this.alignment,
    required this.span,
    required int childOffsetDelta,
    required int childLineDelta,
    this.colspan = 1,
    int rowspan = 1,
    bool isHtmlHeaderCell = false,
    int directionCode = 0,
  }) : assert(colspan >= 1, 'colspan must be at least 1'),
       assert(rowspan >= 1, 'rowspan must be at least 1'),
       _children = children,
       _flags =
           (isHtmlHeaderCell ? _tableCellHtmlHeaderBit : 0) |
           (directionCode << _tableCellDirectionShift) |
           (rowspan << _tableCellRowspanShift),
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta;

  final List<MarkdownInlineNode> _children;

  /// Packed cell facts:
  ///
  /// - bit 0 (value `1`): frozen-children flag;
  /// - bit 1 (value `2`): HTML `<th>` header cell flag;
  /// - bits 2-3: the HTML cell's [HtmlDirection] code, `0` on every other
  ///   cell;
  /// - bits 4 and up: positive [rowspan] count.
  final int _flags;
  final int _childOffsetDelta;
  final int _childLineDelta;

  bool get _frozen => (_flags & _tableCellFrozenBit) != 0;

  bool get _isHtmlHeaderCell => (_flags & _tableCellHtmlHeaderBit) != 0;

  /// The [HtmlDirection] code in bits 2-3 of [_flags].
  int get _directionCode => (_flags >> _tableCellDirectionShift) & 3;

  int get _flagFacts => _flags & ~_tableCellFrozenBit;

  /// Parsed inline children within this cell.
  List<MarkdownInlineNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return _movedInlines(_children, _childOffsetDelta, _childLineDelta);
  }

  /// Block-level children within this cell (`const []` for inline cells).
  List<MarkdownBlockNode> get blocks => emptyFrozenBlockList;

  /// Column alignment assigned to this cell.
  final TableAlignment alignment;

  /// Number of columns spanned by this cell (`1` for normal cells).
  ///
  /// Parser-produced [TableNode] rows are rectangular and append `colspan - 1`
  /// empty filler `TableCellNode()` slots immediately after any spanning cell.
  /// Exporters and views share one active-cell row walker that skips covered
  /// empty filler slots while still visiting non-empty, aligned, or spanning
  /// sibling cells in manually constructed unpadded rows.
  final int colspan;

  /// Number of rows spanned by this cell (`1` for normal cells).
  int get rowspan => _flags >> _tableCellRowspanShift;

  /// Source span of this cell. A cell of a parsed pipe table spans its own
  /// source, from its first unit after its padding to its last before it, on
  /// its row's line; a cell its row lacks spans nothing at the end of the
  /// cell before it.
  final SourceSpan span;

  /// Extracts normalized plain text from this cell.
  String toPlainText() => _inlinesToPlainText(_children);

  /// Returns a span-shifted copy of this cell.
  TableCellNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return TableCellNode._shifted(
      children: _children,
      alignment: alignment,
      span: span.shift(offsetDelta, lineDelta),
      childOffsetDelta: _childOffsetDelta + offsetDelta,
      childLineDelta: _childLineDelta + lineDelta,
      colspan: colspan,
      rowspan: rowspan,
      isHtmlHeaderCell: _isHtmlHeaderCell,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! TableCellNode ||
        (this is _HtmlTableCellNode) != (other is _HtmlTableCellNode) ||
        alignment != other.alignment ||
        colspan != other.colspan ||
        _flagFacts != other._flagFacts ||
        span != other.span) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownInlineNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return Object.hash(
      alignment,
      colspan,
      _flagFacts,
      span,
      Object.hashAll(resolved),
    );
  }
}

/// Package-internal [TableCellNode] subclass of an HTML `th` or `td` that
/// holds blocks or carries a direction, created through
/// [createHtmlTableCellNode].
///
/// Its direction is the cell's own `dir`, an [HtmlDirection] code in the
/// packed facts; a row's or a row group's `dir` is the table's, not the
/// cell's.
final class _HtmlTableCellNode extends TableCellNode {
  /// [directionCode] is the cell's [HtmlDirection] code.
  const _HtmlTableCellNode._frozen({
    required super.children,
    required List<MarkdownBlockNode> blocks,
    required super.alignment,
    required super.span,
    required super.directionCode,
    super.colspan = 1,
    super.rowspan = 1,
    super.isHtmlHeaderCell = false,
  }) : _blocks = blocks,
       super._frozen();

  /// [directionCode] is the cell's [HtmlDirection] code.
  const _HtmlTableCellNode._shifted({
    required super.children,
    required List<MarkdownBlockNode> blocks,
    required super.alignment,
    required super.span,
    required super.childOffsetDelta,
    required super.childLineDelta,
    required super.directionCode,
    super.colspan = 1,
    super.rowspan = 1,
    super.isHtmlHeaderCell = false,
  }) : _blocks = blocks,
       super._shifted();

  final List<MarkdownBlockNode> _blocks;

  @override
  List<MarkdownBlockNode> get blocks {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _blocks : _asUnmodifiableListView(_blocks);
    }
    return freezeFreshList(
      _shiftBlocks(_blocks, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  String toPlainText() => _children.isNotEmpty
      ? _inlinesToPlainText(_children)
      : _blocksToPlainText(_blocks);

  @override
  TableCellNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return _HtmlTableCellNode._shifted(
      children: _children,
      blocks: _blocks,
      alignment: alignment,
      span: span.shift(offsetDelta, lineDelta),
      childOffsetDelta: _childOffsetDelta + offsetDelta,
      childLineDelta: _childLineDelta + lineDelta,
      directionCode: _directionCode,
      colspan: colspan,
      rowspan: rowspan,
      isHtmlHeaderCell: _isHtmlHeaderCell,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! _HtmlTableCellNode || super != other) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_blocks, other._blocks);
    }
    return _listEquals(blocks, other.blocks);
  }

  @override
  int get hashCode {
    final List<MarkdownBlockNode> resolvedBlocks =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _blocks : blocks;
    return Object.hash(super.hashCode, Object.hashAll(resolvedBlocks));
  }
}

/// The frozen-children bit of [DefinitionGroup._flags].
const int _definitionGroupFrozenBit = 1;

/// Where the term's [HtmlDirection] code starts in [DefinitionGroup._flags].
const int _definitionTermDirectionShift = 1;

/// Term-and-definitions group within a [DefinitionListNode].
@immutable
final class DefinitionGroup {
  /// Creates a [DefinitionGroup].
  const DefinitionGroup({
    List<MarkdownInlineNode> term = const <MarkdownInlineNode>[],
    List<List<MarkdownBlockNode>> definitions =
        const <List<MarkdownBlockNode>>[],
    this.span = SourceSpan.zero,
    // ignore: prefer_initializing_formals
  }) : _term = term,
       _definitions = definitions,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = 0,
       _definitionDirections = null;

  /// [flags] is the packed [_flags] without the frozen bit, which this
  /// constructor sets.
  const DefinitionGroup._frozen({
    required List<MarkdownInlineNode> term,
    required List<List<MarkdownBlockNode>> definitions,
    required int flags,
    required Uint8List? definitionDirections,
    required this.span,
  }) : _term = term,
       _definitions = definitions,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = flags | _definitionGroupFrozenBit,
       _definitionDirections = definitionDirections;

  /// [flags] is the packed [_flags]; this constructor clears its frozen bit.
  const DefinitionGroup._shifted({
    required List<MarkdownInlineNode> term,
    required List<List<MarkdownBlockNode>> definitions,
    required int flags,
    required Uint8List? definitionDirections,
    required this.span,
    required int childOffsetDelta,
    required int childLineDelta,
  }) : _term = term,
       _definitions = definitions,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _flags = flags & ~_definitionGroupFrozenBit,
       _definitionDirections = definitionDirections;

  final List<MarkdownInlineNode> _term;
  final List<List<MarkdownBlockNode>> _definitions;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// The group's packed facts:
  ///
  /// - bit 0 (value `1`): the frozen-children flag;
  /// - bits 1-2: the term's (`dt`) [HtmlDirection] code.
  final int _flags;

  /// One [HtmlDirection] code per definition (`dd`), in order, or `null`
  /// when no definition carries a direction.
  final Uint8List? _definitionDirections;

  /// [_flags] without the frozen bit: every fact equality compares.
  int get _flagFacts => _flags & ~_definitionGroupFrozenBit;

  bool get _frozen => (_flags & _definitionGroupFrozenBit) != 0;

  /// The term's [HtmlDirection] code in bits 1-2 of [_flags].
  int get _termDirectionCode => (_flags >> _definitionTermDirectionShift) & 3;

  /// Inline nodes comprising the defined term (`<dt>`).
  List<MarkdownInlineNode> get term {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _term : _asUnmodifiableListView(_term);
    }
    return _movedInlines(_term, _childOffsetDelta, _childLineDelta);
  }

  /// Block sequences for each `: ...` definition (`<dd>`) belonging to [term].
  List<List<MarkdownBlockNode>> get definitions {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _definitions : _asUnmodifiableListView(_definitions);
    }
    return List<List<MarkdownBlockNode>>.unmodifiable(
      _definitions
          .map(
            (List<MarkdownBlockNode> d) => freezeFreshList(
              _shiftBlocks(d, _childOffsetDelta, _childLineDelta),
            ),
          )
          .toList(growable: false),
    );
  }

  /// Source span covering this term and its definitions.
  final SourceSpan span;

  /// Extracts plain text for this term and its definitions.
  String toPlainText() {
    final StringBuffer out = StringBuffer()..write(_inlinesToPlainText(_term));
    for (final List<MarkdownBlockNode> def in _definitions) {
      for (final MarkdownBlockNode block in def) {
        final String text = block.toPlainText();
        if (text.isNotEmpty) {
          out
            ..write('\n')
            ..write(text);
        }
      }
    }
    return out.toString();
  }

  /// Returns a span-shifted copy of this group.
  DefinitionGroup shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return DefinitionGroup._shifted(
      term: _term,
      definitions: _definitions,
      flags: _flags,
      definitionDirections: _definitionDirections,
      span: span.shift(offsetDelta, lineDelta),
      childOffsetDelta: _childOffsetDelta + offsetDelta,
      childLineDelta: _childLineDelta + lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DefinitionGroup ||
        span != other.span ||
        _flagFacts != other._flagFacts ||
        !_intListsEqual(_definitionDirections, other._definitionDirections)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_term, other._term) &&
          _nestedBlockListEquals(_definitions, other._definitions);
    }
    return _listEquals(term, other.term) &&
        _nestedBlockListEquals(definitions, other.definitions);
  }

  @override
  int get hashCode {
    final bool unshifted = _childOffsetDelta == 0 && _childLineDelta == 0;
    final List<MarkdownInlineNode> resolvedTerm = unshifted ? _term : term;
    final List<List<MarkdownBlockNode>> resolvedDefs = unshifted
        ? _definitions
        : definitions;
    return Object.hash(
      span,
      _flagFacts,
      _intListHash(_definitionDirections),
      Object.hashAll(resolvedTerm),
      Object.hashAll(
        resolvedDefs.map((List<MarkdownBlockNode> d) => Object.hashAll(d)),
      ),
    );
  }
}

/// Whether [a] and [b] hold the same values, a `null` list equal only to
/// another `null`.
bool _intListsEqual(List<int>? a, List<int>? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null || a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// A hash of [values] consistent with [_intListsEqual].
int _intListHash(List<int>? values) =>
    values == null ? 0 : Object.hashAll(values);

final DebugCounterSlot<DebugStepCount> _shiftedChildLists =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of child
/// block lists that shifted containers built for reads of their children
/// (`ListNode.items`, `ListItemNode.children`, `BlockQuoteNode.children` and
/// the other container getters) inside [action]. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countShiftedChildLists<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _shiftedChildLists.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countShiftedChildList() {
  assert(() {
    _shiftedChildLists.current?.count++;
    return true;
  }());
}

final DebugCounterSlot<DebugStepCount> _contentHashComputations =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _contentHashCacheTouches =
    DebugCounterSlot<DebugStepCount>();

final class _ContentHashCache {
  final Expando<int> _expando = Expando<int>();

  @pragma('vm:prefer-inline')
  int? operator [](Object identity) {
    assert(() {
      _contentHashCacheTouches.current?.count++;
      return true;
    }());
    return _expando[identity];
  }

  @pragma('vm:prefer-inline')
  void operator []=(Object identity, int hash) {
    assert(() {
      _contentHashCacheTouches.current?.count++;
      return true;
    }());
    _expando[identity] = hash;
  }
}

final _ContentHashCache _contentHashCache = _ContentHashCache();

/// Returns whether [node]'s [MarkdownBlockNode.contentIdentity] holds a cached
/// [MarkdownBlockNode.contentHash] entry in `_contentHashCache`.
@visibleForTesting
bool hasCachedBlockContentHash(MarkdownBlockNode node) =>
    _contentHashCache._expando[node.contentIdentity] != null;

/// Runs [action] and returns its result paired with the number of uncached
/// `_computeContentHash` evaluations performed inside [action].
@visibleForTesting
(T, int) countBlockContentHashComputations<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _contentHashComputations.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of
/// `_contentHashCache` lookups and writes performed inside [action].
@visibleForTesting
(T, int) countBlockContentHashCacheTouches<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _contentHashCacheTouches.run(counter, action);
  return (result, counter.count);
}

/// Kind of enclosing HTML inline wrapper carried in [HtmlWrapperEntry].
enum HtmlWrapperKind {
  bold,
  italic,
  underline,
  strikethrough,
  link,
  span,
  kbd,
  font,
  other,
}

/// One enclosing HTML inline wrapper distributed over a block node.
@immutable
final class HtmlWrapperEntry {
  const HtmlWrapperEntry({
    required this.kind,
    required this.tagName,
    this.destination,
    this.title,
    this.isBlocked = false,
    this.anchorId,
    this.anchorName,
    this.direction = HtmlDirection.none,
  });

  final HtmlWrapperKind kind;
  final String tagName;
  final String? destination;
  final String? title;
  final bool isBlocked;
  final String? anchorId;
  final String? anchorName;

  /// The direction the wrapper's `dir` gives the blocks it is distributed
  /// over, [HtmlDirection.none] when it has none. It is kept here, as an
  /// enclosing direction, and never as inline tokens inside those blocks.
  final HtmlDirection direction;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HtmlWrapperEntry &&
          kind == other.kind &&
          tagName == other.tagName &&
          destination == other.destination &&
          title == other.title &&
          isBlocked == other.isBlocked &&
          anchorId == other.anchorId &&
          anchorName == other.anchorName &&
          direction == other.direction;

  @override
  int get hashCode => Object.hash(
    kind,
    tagName,
    destination,
    title,
    isBlocked,
    anchorId,
    anchorName,
    direction,
  );
}

/// Content-keyed HTML context inherited by a block distributed from an inline
/// wrapper or heading group, marking the heading that leads such a group, or
/// carrying an admission rest omission.
@immutable
final class HtmlInheritedContext {
  const HtmlInheritedContext({
    this.wrappers = const <HtmlWrapperEntry>[],
    this.headingLevel,
    this.leadsHeadingGroup = false,
    this.endsHeadingLevel,
    this.restOmitted = false,
  });

  final List<HtmlWrapperEntry> wrappers;
  final int? headingLevel;

  /// Whether the block is the heading of an HTML heading element whose later
  /// blocks follow it, the last of them that draws ending the group
  /// ([endsHeadingLevel]). Those blocks can stand in other blocks than the
  /// one that holds the heading.
  final bool leadsHeadingGroup;

  /// The level of the heading group the block ends, which has the rule below
  /// the block, or `null` when it ends none. A block that ends several nested
  /// groups has the level nearest to 1 of theirs, and [headingLevel], the
  /// level of its text, is the innermost group's.
  final int? endsHeadingLevel;
  final bool restOmitted;

  bool get isEmpty =>
      wrappers.isEmpty &&
      headingLevel == null &&
      !leadsHeadingGroup &&
      endsHeadingLevel == null &&
      !restOmitted;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HtmlInheritedContext &&
          headingLevel == other.headingLevel &&
          leadsHeadingGroup == other.leadsHeadingGroup &&
          endsHeadingLevel == other.endsHeadingLevel &&
          restOmitted == other.restOmitted &&
          _listEquals(wrappers, other.wrappers);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(wrappers),
    headingLevel,
    leadsHeadingGroup,
    endsHeadingLevel,
    restOmitted,
  );
}

/// A Markdown heading whose place in a document is inside the inline content
/// an HTML element of a run converts to, such as a `<summary>`, and where it
/// started in the source the run was read from.
typedef AbsorbedHeading = ({int startOffset, HeadingNode heading});

/// Instance-keyed placement binding connecting a fold-layer block node to its
/// HTML run tree, child-index paths, and source-order part lookup.
@immutable
final class HtmlRunAttachment {
  const HtmlRunAttachment({
    this.runTree,
    this.startNodeIndex = 0,
    this.endNodeIndex = 0,
    this.footnoteSectionPath,
    this.footnoteSectionBack = 0,
    List<({SourceSpan span, List<int> path})>? partToPath,
    HtmlRunPartPaths? partPaths,
    this.headingBindings,
    this.absorbedHeadings,
    this.splitGroup,
    this.offsetDelta = 0,
    this.lineDelta = 0,
  }) : _partToPath = partToPath,
       _partPaths = partPaths;

  final Object? runTree;
  final int startNodeIndex;
  final int endNodeIndex;

  /// On the last node of a run that took the footnote section in, the
  /// child-index path to the section from the node that holds it, which is
  /// [footnoteSectionBack] nodes before this one in the same list: the
  /// section itself when the path is empty. A raw `</section>` inside a
  /// definition closes the section, and what follows it lands after it.
  final List<int>? footnoteSectionPath;
  final int footnoteSectionBack;
  final List<({SourceSpan span, List<int> path})>? _partToPath;

  /// The source-ordered paths to the node's Markdown parts, made when first
  /// read, standing in for [_partToPath] when the binding was made with
  /// them.
  final HtmlRunPartPaths? _partPaths;

  /// The child-index paths from the node to the Markdown parts below it,
  /// each with its span at the node's own offsets, in source order; `null`
  /// when it holds none.
  List<({SourceSpan span, List<int> path})>? get partToPath =>
      _partToPath ?? _partPaths?.paths;

  /// Whether a Markdown part below the node can be a heading
  /// ([HtmlRunPartPaths.mayHoldHeadings]): a reader looking for one reads
  /// [partToPath] only then.
  bool get partsMayHoldHeadings =>
      _partToPath != null || (_partPaths?.mayHoldHeadings ?? false);

  /// Heading element-to-path bindings for a single open Markdown block split
  /// by its own raw HTML (`convertSplitOpenBlockTree`); `null` on fold-run
  /// nodes, whose bindings live on their `HtmlFoldRunTree`.
  final List<({Object element, List<int> path})>? headingBindings;

  /// The Markdown headings below the node that no child list of it holds, in
  /// source order; `null` without one. The export writes them from
  /// [runTree], each with the slug it has here: every walk that numbers
  /// headings visits them where they stand in the source.
  final List<AbsorbedHeading>? absorbedHeadings;

  /// On the first of the blocks one open block split into, the group they
  /// are ([FoldSplitGroup]). Every copy of the block carries it, as it does
  /// the rest of the binding, so a moved or rebuilt block still names it.
  final FoldSplitGroup? splitGroup;
  final int offsetDelta;
  final int lineDelta;

  /// Returns a copy whose [offsetDelta] and [lineDelta] advance by
  /// [addOffsetDelta] and [addLineDelta] without copying [partToPath] or other
  /// tables.
  HtmlRunAttachment shift(int addOffsetDelta, int addLineDelta) {
    if (addOffsetDelta == 0 && addLineDelta == 0) {
      return this;
    }
    return _with(
      splitGroup,
      absorbedHeadings,
      offsetDelta + addOffsetDelta,
      lineDelta + addLineDelta,
    );
  }

  /// Returns a copy that starts [group].
  HtmlRunAttachment withSplitGroup(FoldSplitGroup group) =>
      _with(group, absorbedHeadings, offsetDelta, lineDelta);

  /// Returns a copy that holds [headings] as its [absorbedHeadings].
  HtmlRunAttachment withAbsorbedHeadings(List<AbsorbedHeading> headings) =>
      _with(splitGroup, headings, offsetDelta, lineDelta);

  HtmlRunAttachment _with(
    FoldSplitGroup? splitGroup,
    List<AbsorbedHeading>? absorbedHeadings,
    int offsetDelta,
    int lineDelta,
  ) => HtmlRunAttachment(
    runTree: runTree,
    startNodeIndex: startNodeIndex,
    endNodeIndex: endNodeIndex,
    footnoteSectionPath: footnoteSectionPath,
    footnoteSectionBack: footnoteSectionBack,
    partToPath: _partToPath,
    partPaths: _partPaths,
    headingBindings: headingBindings,
    absorbedHeadings: absorbedHeadings,
    splitGroup: splitGroup,
    offsetDelta: offsetDelta,
    lineDelta: lineDelta,
  );
}

/// The blocks one open block split into when the inline resolver paired its
/// raw tags alone, and the block the document stream feeds for them.
///
/// The conversion that splits the block binds the group to the first of the
/// blocks ([HtmlRunAttachment.splitGroup]).
@immutable
final class FoldSplitGroup {
  /// The group of [blocks], consecutive in their child list, that [feed]
  /// stands for.
  FoldSplitGroup(List<MarkdownBlockNode> blocks, this.feed)
    : startOffset = blocks[0].span.startOffset,
      startLine = blocks[0].span.startLine,
      fragments = List<(int, MarkdownBlockNode)>.unmodifiable(
        <(int, MarkdownBlockNode)>[
          for (final MarkdownBlockNode block in blocks)
            (block.span.startOffset - blocks[0].span.startOffset, block),
        ],
      );

  /// Each fragment as the conversion gave it, with its start against the
  /// first one's. The first is the block before the group was bound to it, so
  /// it is never the node that holds the group, only one of equal content.
  final List<(int, MarkdownBlockNode)> fragments;

  /// A node of the split block's kind over its span, holding its inline
  /// content with the raw tags as written.
  final MarkdownBlockNode feed;

  /// Where the first fragment started.
  final int startOffset;
  final int startLine;
}

final DebugCounterSlot<DebugStepCount> _runPartPathWalks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of run nodes
/// whose paths to their Markdown parts ([HtmlRunPartPaths]) were walked
/// inside [action]. Counted in debug builds only.
@visibleForTesting
(T, int) countRunPartPathWalks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _runPartPathWalks.run(counter, action);
  return (result, counter.count);
}

/// The child-index paths from a run's fold-layer node to the Markdown parts
/// below it, in source order, made from the node when a lookup first reads
/// them ([HtmlRunAttachment.partToPath]): a parse, an edit and a stream's
/// chunk read none of them.
final class HtmlRunPartPaths {
  /// The paths from `node` to the blocks below it that `isPart` names;
  /// `holdsHeading`, when given, answers whether any part can be a heading.
  HtmlRunPartPaths(this._node, this._isPart, [this._holdsHeading]);

  final MarkdownBlockNode _node;
  final bool Function(MarkdownBlockNode block) _isPart;
  final bool Function()? _holdsHeading;

  /// Whether a part below the node can be a heading: `false` only when the
  /// blocks the parts are read from hold none, so no path is walked to
  /// find one.
  bool get mayHoldHeadings => _holdsHeading?.call() ?? true;
  List<({SourceSpan span, List<int> path})>? _paths;
  bool _made = false;

  /// The paths, each with its part's span in the document the node was read
  /// from, in source order; `null` when the node holds no part.
  List<({SourceSpan span, List<int> path})>? get paths {
    if (!_made) {
      _paths = _make();
      _made = true;
    }
    return _paths;
  }

  List<({SourceSpan span, List<int> path})>? _make() {
    assert(() {
      _runPartPathWalks.current?.count++;
      return true;
    }());
    final List<({SourceSpan span, List<int> path})> out =
        <({SourceSpan span, List<int> path})>[];
    final List<int> path = <int>[];
    bool ordered = true;
    int lastStart = -1;
    // A container an edit moved holds its children where they were, with the
    // distance to add: the walk adds it on the way down.
    void walk(MarkdownBlockNode block, int offsetDelta, int lineDelta) {
      int index = 0;
      forEachChildBlockListWithDeltas(block, offsetDelta, lineDelta, (
        List<MarkdownBlockNode> list,
        int childOffsetDelta,
        int childLineDelta,
      ) {
        for (final MarkdownBlockNode child in list) {
          path.add(index++);
          if (child.span != SourceSpan.zero && _isPart(child)) {
            final SourceSpan span = child.span.shift(
              childOffsetDelta,
              childLineDelta,
            );
            if (span.startOffset <= lastStart) {
              ordered = false;
            }
            lastStart = span.startOffset;
            out.add((span: span, path: List<int>.unmodifiable(path)));
          } else {
            walk(child, childOffsetDelta, childLineDelta);
          }
          path.removeLast();
        }
      });
    }

    walk(_node, 0, 0);
    if (out.isEmpty) {
      return null;
    }
    // Tree construction can move a part before an earlier one (fostering,
    // the adoption agency); the walk's order is source order otherwise.
    if (!ordered) {
      out.sort(
        (
          ({SourceSpan span, List<int> path}) a,
          ({SourceSpan span, List<int> path}) b,
        ) => a.span.startOffset.compareTo(b.span.startOffset),
      );
    }
    return List<({SourceSpan span, List<int> path})>.unmodifiable(out);
  }
}

/// What a parse knows of a block that its public fields do not show, kept on
/// the node so that it goes wherever the document goes, to another isolate
/// too.
///
/// [context], [slugText], [outlineText] and [listNestingRebuilt] are facts of
/// the block's content: they are read from the node that is the block's
/// [MarkdownBlockNode.contentIdentity], so every copy that keeps the identity
/// shares them. [attachment] and [boundFrom] belong to the one node.
@immutable
final class _BlockFacts {
  const _BlockFacts({
    this.context,
    this.slugText,
    this.outlineText,
    this.listNestingRebuilt = false,
    this.attachment,
    this.boundFrom,
  });

  final HtmlInheritedContext? context;
  final String? slugText;
  final String? outlineText;
  final bool listNestingRebuilt;
  final HtmlRunAttachment? attachment;

  /// The node [attachment] was bound to, which the block is a copy of, when
  /// a run of the document stream bound it.
  final MarkdownBlockNode? boundFrom;
}

/// The facts holding [attachment] alone, or `null` without one.
_BlockFacts? _factsOfAttachment(HtmlRunAttachment? attachment) =>
    attachment == null ? null : _BlockFacts(attachment: attachment);

/// Package-internal reader returning the [HtmlInheritedContext] of [block]'s
/// content, or `null` when absent.
@pragma('vm:prefer-inline')
HtmlInheritedContext? htmlInheritedContextOf(MarkdownBlockNode block) =>
    block._contentFacts?.context;

/// Package-internal: whether [heading] opens an HTML heading element whose
/// later blocks follow it ([HtmlInheritedContext.leadsHeadingGroup]).
@pragma('vm:prefer-inline')
bool leadsHeadingGroup(HeadingNode heading) =>
    htmlInheritedContextOf(heading)?.leadsHeadingGroup ?? false;

/// Package-internal: whether [heading] stands inside an enclosing heading
/// element under `MarkdownOptions.resolveHtml`.
@pragma('vm:prefer-inline')
bool isNestedHeading(HeadingNode heading) =>
    htmlInheritedContextOf(heading)?.headingLevel != null;

/// Package-internal: [block] with [context] as its inherited context.
///
/// The context is part of a block's content, so a block that does not hold
/// an equal one already gives a copy that is its own
/// [MarkdownBlockNode.contentIdentity], with every other fact of [block].
/// Callers use the returned node.
@useResult
T attachHtmlInheritedContext<T extends MarkdownBlockNode>(
  T block,
  HtmlInheritedContext context,
) {
  if (context.isEmpty) {
    return block;
  }
  final _BlockFacts? held = block._contentFacts;
  if (held?.context == context) {
    return block;
  }
  return _copyWithFacts(
    block,
    null,
    _BlockFacts(
      context: context,
      slugText: held?.slugText,
      outlineText: held?.outlineText,
      listNestingRebuilt: held?.listNestingRebuilt ?? false,
      attachment: block._facts?.attachment,
      boundFrom: block._facts?.boundFrom,
    ),
  );
}

/// Package-internal reader returning the slug base text of [heading]'s
/// content, or `null` when [HeadingNode.text] is itself the slug base.
///
/// A heading group's base is the text of its whole element; under
/// [MarkdownSlugStyle.github] a heading whose text differs from what GitHub
/// slugs ([githubHeadingSlugTextOf]: an image's alt text, an emoji written as
/// a shortcode) carries GitHub's text.
@pragma('vm:prefer-inline')
String? headingSlugTextOf(HeadingNode heading) =>
    heading._contentFacts?.slugText;

/// Package-internal reader returning the readable whole-element outline label
/// of [heading]'s content, or `null` when [HeadingNode.text] is used directly.
@pragma('vm:prefer-inline')
String? headingOutlineTextOf(HeadingNode heading) =>
    heading._contentFacts?.outlineText;

/// Package-internal: [target] with the slug base and outline label of
/// [source], a heading it was made from: [target] itself when [source] has
/// neither or [target] holds the same, else a copy that is its own
/// [MarkdownBlockNode.contentIdentity]. Callers use the returned node.
@useResult
HeadingNode carryHeadingSlugText(HeadingNode source, HeadingNode target) {
  final _BlockFacts? from = source._contentFacts;
  if (from == null || (from.slugText == null && from.outlineText == null)) {
    return target;
  }
  final _BlockFacts? held = target._contentFacts;
  if (held?.slugText == from.slugText &&
      held?.outlineText == from.outlineText) {
    return target;
  }
  return _copyWithFacts(
    target,
    null,
    _BlockFacts(
      context: held?.context,
      slugText: from.slugText,
      outlineText: from.outlineText,
      listNestingRebuilt: held?.listNestingRebuilt ?? false,
      attachment: target._facts?.attachment,
      boundFrom: target._facts?.boundFrom,
    ),
  );
}

/// Package-internal: whether `applyGitHubListNesting` rebuilt the top-level
/// block [block], or the block it is a copy of.
@pragma('vm:prefer-inline')
bool holdsRebuiltListNesting(MarkdownBlockNode block) =>
    block._contentFacts?.listNestingRebuilt ?? false;

/// Package-internal: [block], a top-level block `applyGitHubListNesting`
/// rebuilt, as a copy that says so ([holdsRebuiltListNesting]).
@useResult
T markRebuiltListNesting<T extends MarkdownBlockNode>(T block) {
  final _BlockFacts? held = block._contentFacts;
  return _copyWithFacts(
    block,
    null,
    _BlockFacts(
      context: held?.context,
      slugText: held?.slugText,
      outlineText: held?.outlineText,
      listNestingRebuilt: true,
      attachment: block._facts?.attachment,
      boundFrom: block._facts?.boundFrom,
    ),
  );
}

/// Package-internal reader returning the [HtmlRunAttachment] bound to the
/// [block] instance, or `null` when absent.
@pragma('vm:prefer-inline')
HtmlRunAttachment? htmlRunAttachmentOf(MarkdownBlockNode block) {
  final HtmlRunAttachment? attachment = block._facts?.attachment;
  assert(() {
    if (attachment != null) {
      _htmlRunAttachmentReads.current?.count++;
    }
    return true;
  }());
  return attachment;
}

final DebugCounterSlot<DebugStepCount> _htmlRunAttachmentReads =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of
/// [HtmlRunAttachment]s [htmlRunAttachmentOf] gave inside [action].
/// Counted in debug builds only.
@visibleForTesting
(T, int) countHtmlRunAttachmentReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlRunAttachmentReads.run(counter, action);
  return (result, counter.count);
}

/// Package-internal: whether an [HtmlRunAttachment] is bound to [block].
@pragma('vm:prefer-inline')
bool hasHtmlRunAttachment(MarkdownBlockNode block) => block._hasRunTree;

/// Package-internal: the node a run of the document stream bound to make
/// [block], or `null` when none did or [block] is a copy of the node one
/// made.
MarkdownBlockNode? runNodeBoundFrom(MarkdownBlockNode block) =>
    block._facts?.boundFrom;

/// Package-internal: a copy of [block] that stands for it and holds
/// [attachment], with the same [MarkdownBlockNode.blockId] and span.
///
/// A node's attachment is never replaced: a document that shares the node
/// with a later one keeps the tree it was parsed with. The copy keeps
/// [block]'s [MarkdownBlockNode.contentIdentity] when that is another node's;
/// when [block] is its own identity, the copy is its own and holds the facts
/// of [block]'s content. [boundFrom] is what [runNodeBoundFrom] answers for
/// the copy. Callers use the returned node.
@useResult
T attachHtmlRunAttachment<T extends MarkdownBlockNode>(
  T block,
  HtmlRunAttachment attachment, {
  MarkdownBlockNode? boundFrom,
}) {
  final _BlockFacts? held = block._identity == null ? block._facts : null;
  return _copyWithFacts(
    block,
    block._identity,
    _BlockFacts(
      context: held?.context,
      slugText: held?.slugText,
      outlineText: held?.outlineText,
      listNestingRebuilt: held?.listNestingRebuilt ?? false,
      attachment: attachment,
      boundFrom: boundFrom,
    ),
  );
}

/// A copy of [block] with [identity] and [facts] in place of its own, every
/// other field as in [block]. A copy that holds facts of its content is its
/// own identity.
T _copyWithFacts<T extends MarkdownBlockNode>(
  T block,
  Object? identity,
  _BlockFacts? facts,
) {
  final MarkdownBlockNode copy = switch (block as MarkdownBlockNode) {
    final FrontmatterNode b => FrontmatterNode._copy(b, identity, facts),
    final HeadingNode b => HeadingNode._copy(b, identity, facts),
    final ParagraphNode b => ParagraphNode._copy(b, identity, facts),
    final CodeBlockNode b => CodeBlockNode._copy(b, identity, facts),
    final BlockQuoteNode b => BlockQuoteNode._copy(b, identity, facts),
    final AlertNode b => AlertNode._copy(b, identity, facts),
    final ListNode b => ListNode._copy(b, identity, facts),
    final ListItemNode b => ListItemNode._copy(b, identity, facts),
    final _HtmlTableNode b => _HtmlTableNode._copy(b, identity, facts),
    final TableNode b => TableNode._copy(b, identity, facts),
    final ThematicBreakNode b => ThematicBreakNode._copy(b, identity, facts),
    final HtmlBlockNode b => HtmlBlockNode._copy(b, identity, facts),
    final DetailsBlockNode b => DetailsBlockNode._copy(b, identity, facts),
    final AlignedBlockNode b => AlignedBlockNode._copy(b, identity, facts),
    final FigureBlockNode b => FigureBlockNode._copy(b, identity, facts),
    final MathBlockNode b => MathBlockNode._copy(b, identity, facts),
    final DefinitionListNode b => DefinitionListNode._copy(b, identity, facts),
    final FootnoteDefinitionNode b => FootnoteDefinitionNode._copy(
      b,
      identity,
      facts,
    ),
    final FootnoteSectionNode b => FootnoteSectionNode._copy(
      b,
      identity,
      facts,
    ),
  };
  return copy as T;
}

/// Whether [block] is the last block an HTML conversion emitted before a
/// budget stopped it ([HtmlInheritedContext.restOmitted]).
@pragma('vm:prefer-inline')
bool _carriesHtmlBlockRest(MarkdownBlockNode block) =>
    htmlInheritedContextOf(block)?.restOmitted ?? false;

@pragma('vm:prefer-inline')
bool _sameHtmlInheritedContext(MarkdownBlockNode a, MarkdownBlockNode b) =>
    htmlInheritedContextOf(a) == htmlInheritedContextOf(b);

@pragma('vm:prefer-inline')
int _mixInheritedContextHash(int baseHash, MarkdownBlockNode node) {
  final HtmlInheritedContext? ctx = htmlInheritedContextOf(node);
  return ctx == null ? baseHash : Object.hash(baseHash, ctx);
}

@pragma('vm:prefer-inline')
T _carryShiftedRunAttachment<T extends MarkdownBlockNode>(
  MarkdownBlockNode source,
  T shifted,
  int offsetDelta,
  int lineDelta,
) {
  final HtmlRunAttachment? att = htmlRunAttachmentOf(source);
  return att == null
      ? shifted
      : attachHtmlRunAttachment(shifted, att.shift(offsetDelta, lineDelta));
}

/// Package-internal helper carrying [next]'s [HtmlRunAttachment] and
/// [HtmlInheritedContext] onto [out], a node rebuilt from [next].
///
/// Returns the node that holds them: [out] when it already does or [next] has
/// neither, else a copy of it.
@useResult
@pragma('vm:prefer-inline')
T carryRunAttachment<T extends MarkdownBlockNode>(
  MarkdownBlockNode next,
  T out,
) {
  if (identical(next, out)) {
    return out;
  }
  T carried = out;
  final HtmlRunAttachment? att = htmlRunAttachmentOf(next);
  if (att != null) {
    carried = attachHtmlRunAttachment(out, att);
  }
  final HtmlInheritedContext? ctx = htmlInheritedContextOf(next);
  return ctx == null ? carried : attachHtmlInheritedContext(carried, ctx);
}

/// Package-internal: the headings below [block] that no child list of it
/// holds ([HtmlRunAttachment.absorbedHeadings]).
@pragma('vm:prefer-inline')
List<AbsorbedHeading>? absorbedHeadingsOf(MarkdownBlockNode block) =>
    block._facts?.attachment?.absorbedHeadings;

/// Debug-only verification that every block in [outputBlocks] whose
/// corresponding block in [inputBlocks] carried an [HtmlRunAttachment] or
/// [HtmlInheritedContext] preserves that attachment, but for the slugs of its
/// [HtmlRunAttachment.absorbedHeadings], and an equal context.
bool debugVerifyAttachmentsCarried(
  List<MarkdownBlockNode> inputBlocks,
  List<MarkdownBlockNode> outputBlocks,
) {
  if (!inputBlocks.any(
    (MarkdownBlockNode b) => b._hasRunTree || htmlInheritedContextOf(b) != null,
  )) {
    return true;
  }
  if (inputBlocks.length != outputBlocks.length) {
    return false;
  }
  for (int i = 0; i < inputBlocks.length; i++) {
    final MarkdownBlockNode src = inputBlocks[i];
    final MarkdownBlockNode dst = outputBlocks[i];
    final HtmlRunAttachment? srcAtt = htmlRunAttachmentOf(src);
    final HtmlRunAttachment? dstAtt = htmlRunAttachmentOf(dst);
    if (srcAtt != null &&
        !identical(dstAtt, srcAtt) &&
        (srcAtt.absorbedHeadings == null ||
            !identical(dstAtt?.runTree, srcAtt.runTree) ||
            !identical(dstAtt?._partPaths, srcAtt._partPaths))) {
      return false;
    }
    final HtmlInheritedContext? srcCtx = htmlInheritedContextOf(src);
    if (srcCtx != null && htmlInheritedContextOf(dst) != srcCtx) {
      return false;
    }
  }
  return true;
}

/// Base class for all immutable block-level Markdown AST nodes.
@immutable
sealed class MarkdownBlockNode {
  /// Creates a [MarkdownBlockNode].
  const MarkdownBlockNode({
    required this.blockId,
    this.span = SourceSpan.zero,
    Object? contentIdentity,
  }) : _identity = contentIdentity,
       _facts = null;

  /// A block that the parser builds holding [blockFacts].
  const MarkdownBlockNode._built({
    required this.blockId,
    required this.span,
    Object? contentIdentity,
    required _BlockFacts? blockFacts,
  }) : _identity = contentIdentity,
       _facts = blockFacts;

  /// A copy of [source] with [_identity] and [_facts] in place of its own.
  MarkdownBlockNode._copy(MarkdownBlockNode source, this._identity, this._facts)
    : blockId = source.blockId,
      span = source.span;

  final Object? _identity;

  /// What the parse knows of this node beside its fields, or `null` when it
  /// knows nothing more, as of any node built through a public constructor.
  final _BlockFacts? _facts;

  /// The facts of this block's content, which the node that is its
  /// [contentIdentity] holds.
  @pragma('vm:prefer-inline')
  _BlockFacts? get _contentFacts {
    final Object? identity = _identity;
    return identity is MarkdownBlockNode ? identity._facts : _facts;
  }

  /// Whether an [HtmlRunAttachment] is bound to this node.
  @pragma('vm:prefer-inline')
  bool get _hasRunTree => _facts?.attachment != null;

  /// Stable identifier for this logical block across incremental parses and
  /// `reconcileBlockIds`, even when its content changes: an edited block
  /// that fills a one-to-one gap between unchanged neighbours keeps its id,
  /// at the top level, inside a container and as a list item, and so does a
  /// partially matched container, list item or footnote definition (contrast
  /// with [contentIdentity], which identifies unchanged block content). Key a
  /// cache of anything built from a block's content on [blockId] and
  /// [contentIdentity] together.
  final String blockId;

  /// Source span covering this block node.
  final SourceSpan span;

  /// Opaque identity token representing this block's exact structural content
  /// (excluding [SourceSpan]s, source offsets, and [blockId]s).
  ///
  /// While [blockId] identifies the same logical block across edits,
  /// [contentIdentity] identifies the same content: any two nodes with
  /// `identical` [contentIdentity] have equal structural content. A fresh
  /// block is its own [contentIdentity] (`this`), shifted and rebound copies
  /// ([shiftSpan] and exact-matched `reconcileBlockIds` blocks) carry their
  /// source's [contentIdentity], and a block whose content changed but that
  /// keeps its [blockId] (paired by position with its previous version, or
  /// partially matched) takes a fresh [contentIdentity], never identical to the
  /// previous one: that of the parsed block it was made from, or itself.
  Object get contentIdentity => _identity ?? this;

  /// Lazy structural hash of this block's content, excluding [SourceSpan]s,
  /// source offsets, and [blockId]s.
  ///
  /// Computed on first access and cached in an internal [Expando] keyed by
  /// [contentIdentity], so [shiftSpan] and block rebinding reuse cached hashes
  /// automatically without touching the cache.
  int get contentHash =>
      _contentHashCache[contentIdentity] ??= _computeAndCountContentHash();

  @pragma('vm:prefer-inline')
  int _computeAndCountContentHash() {
    assert(() {
      _contentHashComputations.current?.count++;
      return true;
    }());
    final int base = _computeContentHash();
    final HtmlInheritedContext? ctx = htmlInheritedContextOf(this);
    return ctx == null ? base : _hashFinish(_hashCombine(base, ctx.hashCode));
  }

  int _computeContentHash();

  /// What the limits left out of this node, in the order the outputs draw
  /// their notices; empty when nothing was left out.
  ///
  /// A [TableNode] reports its omitted rows, then its omitted columns; a
  /// [ListNode] its omitted items; a [FrontmatterNode] its omitted entries.
  /// An [HtmlBlockNode] answers from its resolved fragment, resolving it as
  /// [HtmlBlockNode.resolvedBlocks] does. A block of any kind that is the
  /// last block an HTML conversion under `MarkdownOptions.resolveHtml`
  /// emitted before `MarkdownBudgets.maxHtmlBlocks` or
  /// `MarkdownBudgets.maxHtmlInlines` stopped it ends its list with
  /// [MarkdownOmissionKind.htmlBlockRest]. The list is unmodifiable.
  List<MarkdownOmission> get omissions => _carriesHtmlBlockRest(this)
      ? htmlBlockRestOmissions
      : const <MarkdownOmission>[];

  /// Extracts normalized plain text representation of this block.
  String toPlainText();

  /// Returns a copy with [span] shifted by [offsetDelta] and [lineDelta].
  MarkdownBlockNode shiftSpan(int offsetDelta, int lineDelta);
}

/// Leading YAML or TOML frontmatter block.
final class FrontmatterNode extends MarkdownBlockNode {
  /// Creates a [FrontmatterNode].
  const FrontmatterNode({
    required super.blockId,
    required this.frontmatter,
    super.span,
  });

  const FrontmatterNode._frozen({
    required super.blockId,
    required this.frontmatter,
    required super.span,
    super.contentIdentity,
  });

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  FrontmatterNode._copy(
    FrontmatterNode super.source,
    super.identity,
    super.facts,
  ) : frontmatter = source.frontmatter,
      super._copy();

  /// Parsed frontmatter payload.
  final MarkdownFrontmatter frontmatter;

  /// Frontmatter syntax format (`'yaml'` or `'toml'`).
  String get format => frontmatter.format;

  /// Raw frontmatter content between delimiters.
  String get raw => frontmatter.raw;

  /// Structured key/value entries extracted from frontmatter.
  Map<String, Object?> get entries => frontmatter.entries;

  /// The entries left out of [entries] past the frontmatter entry budget,
  /// as [MarkdownFrontmatter.omittedEntryCount] counts them.
  int get omittedEntryCount => frontmatter.omittedEntryCount;

  /// One [MarkdownOmissionKind.frontmatterEntries] omission when
  /// [omittedEntryCount] is not `0`.
  @override
  List<MarkdownOmission> get omissions {
    final int omitted = frontmatter.omittedEntryCount;
    return omitted == 0
        ? const <MarkdownOmission>[]
        : List<MarkdownOmission>.unmodifiable(<MarkdownOmission>[
            MarkdownOmission(
              kind: MarkdownOmissionKind.frontmatterEntries,
              count: omitted,
            ),
          ]);
  }

  @override
  int _computeContentHash() =>
      _hashFinish(_hashCombine(1, _frontmatterContentHash(frontmatter)));

  @override
  String toPlainText() => '';

  @override
  FrontmatterNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      FrontmatterNode._frozen(
        blockId: blockId,
        frontmatter: frontmatter,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FrontmatterNode &&
          blockId == other.blockId &&
          span == other.span &&
          frontmatter == other.frontmatter &&
          _sameHtmlInheritedContext(this, other);

  @override
  int get hashCode =>
      _mixInheritedContextHash(Object.hash(blockId, span, frontmatter), this);
}

/// ATX or setext heading block (`<h1>`..`<h6>`).
final class HeadingNode extends MarkdownBlockNode {
  /// Creates a [HeadingNode].
  const HeadingNode({
    required super.blockId,
    required this.level,
    required this.text,
    String? slug,
    this.explicitId,
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    this.isSetext = false,
    super.span,
    // ignore: prefer_initializing_formals
  }) : _slug = slug,
       _lazySlug = null,
       _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = false;

  const HeadingNode._frozen({
    required super.blockId,
    required this.level,
    required this.text,
    String? slug,
    _LazyHeadingSlug? lazySlug,
    required this.explicitId,
    required List<MarkdownInlineNode> children,
    required this.isSetext,
    required super.span,
    super.contentIdentity,
    super.blockFacts,
  }) : _slug = slug,
       _lazySlug = lazySlug,
       _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = true,
       super._built();

  const HeadingNode._shifted({
    required super.blockId,
    required this.level,
    required this.text,
    required String? slug,
    required _LazyHeadingSlug? lazySlug,
    required this.explicitId,
    required List<MarkdownInlineNode> children,
    required this.isSetext,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _slug = slug,
       _lazySlug = lazySlug,
       _children = children,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _frozen = false;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  HeadingNode._copy(HeadingNode super.source, super.identity, super.facts)
    : level = source.level,
      text = source.text,
      _slug = source._slug,
      _lazySlug = source._lazySlug,
      explicitId = source.explicitId,
      _children = source._children,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _frozen = source._frozen,
      isSetext = source.isSetext,
      super._copy();

  /// Heading level (`1` through `6`).
  final int level;

  /// Plain-text content of this heading.
  final String text;

  final String? _slug;
  final _LazyHeadingSlug? _lazySlug;

  /// Computed GitHub-style slug (or [explicitId]) when enabled.
  String? get slug => _slug ?? _lazySlug?.value;

  /// Explicit `{#id}` anchor attribute if present.
  final String? explicitId;

  final List<MarkdownInlineNode> _children;
  final int _childOffsetDelta;
  final int _childLineDelta;
  final bool _frozen;

  /// Parsed inline children within the heading.
  List<MarkdownInlineNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return _movedInlines(_children, _childOffsetDelta, _childLineDelta);
  }

  /// Whether this heading was parsed from a setext underline (`===` / `---`).
  final bool isSetext;

  @override
  int _computeContentHash() {
    int h = _hashCombine(2, level);
    h = _hashCombine(h, text.hashCode);
    h = _hashCombine(h, _nullableStringHash(slug));
    h = _hashCombine(h, _nullableStringHash(explicitId));
    h = _hashCombine(h, isSetext ? 1 : 0);
    h = _hashCombine(h, _inlinesContentHash(_children));
    // A slug base or outline label that differs from the heading's text is
    // part of the heading's content.
    final String? groupText = headingSlugTextOf(this);
    if (groupText != null) {
      h = _hashCombine(h, groupText.hashCode);
    }
    final String? outlineText = headingOutlineTextOf(this);
    if (outlineText != null) {
      h = _hashCombine(h, _hashCombine(0x5F17, outlineText.hashCode));
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  HeadingNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      HeadingNode._shifted(
        blockId: blockId,
        level: level,
        text: text,
        slug: _slug,
        lazySlug: _lazySlug,
        explicitId: explicitId,
        children: _children,
        isSetext: isSetext,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! HeadingNode ||
        blockId != other.blockId ||
        span != other.span ||
        level != other.level ||
        text != other.text ||
        slug != other.slug ||
        explicitId != other.explicitId ||
        isSetext != other.isSetext ||
        headingSlugTextOf(this) != headingSlugTextOf(other) ||
        headingOutlineTextOf(this) != headingOutlineTextOf(other) ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownInlineNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        level,
        text,
        slug,
        explicitId,
        isSetext,
        Object.hashAll(resolved),
      ),
      this,
    );
  }
}

/// The frozen-children bit of [ParagraphNode._flags]: the children list is
/// unmodifiable, so a read at zero deltas may return it as it is.
const int _paragraphFrozenBit = 1;

/// Where the paragraph kind code starts in [ParagraphNode._flags].
const int _paragraphKindShift = 1;

/// Plain `<p>` paragraph kind code.
const int _paragraphKindPlain = 0;

/// Anonymous block box paragraph kind code (bare inline run).
const int _paragraphKindAnonymous = 1;

/// Explicit empty `<p></p>` paragraph kind code.
const int _paragraphKindEmpty = 2;

/// Paragraph block (`<p>`).
final class ParagraphNode extends MarkdownBlockNode {
  /// Creates a [ParagraphNode].
  const ParagraphNode({
    required super.blockId,
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = 0;

  const ParagraphNode._frozen({
    required super.blockId,
    required List<MarkdownInlineNode> children,
    required super.span,
    int kind = _paragraphKindPlain,
    super.contentIdentity,
    super.blockFacts,
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = _paragraphFrozenBit | (kind << _paragraphKindShift),
       super._built();

  /// A paragraph over [children] with the child deltas given; [flags] are
  /// those of the paragraph whose children list it shares, so the frozen bit
  /// still describes that list.
  const ParagraphNode._shifted({
    required super.blockId,
    required List<MarkdownInlineNode> children,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    required int flags,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _flags = flags;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  ParagraphNode._copy(ParagraphNode super.source, super.identity, super.facts)
    : _children = source._children,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _flags = source._flags,
      super._copy();

  final List<MarkdownInlineNode> _children;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// Packed paragraph facts:
  ///
  /// - bit 0 (value `1`): frozen-children flag;
  /// - bits 1-2: kind (`0` plain, `1` anonymous, `2` empty).
  final int _flags;

  bool get _frozen => (_flags & _paragraphFrozenBit) != 0;

  int get _kindCode => (_flags >> _paragraphKindShift) & 3;

  int get _flagFacts => _flags & ~_paragraphFrozenBit;

  /// Parsed inline children within this paragraph.
  List<MarkdownInlineNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return _movedInlines(_children, _childOffsetDelta, _childLineDelta);
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(3, _inlinesContentHash(_children));
    final int kind = _kindCode;
    if (kind != 0) {
      h = _hashCombine(h, 24 + kind);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  ParagraphNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      ParagraphNode._shifted(
        blockId: blockId,
        children: _children,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        flags: _flags,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! ParagraphNode ||
        blockId != other.blockId ||
        span != other.span ||
        _flagFacts != other._flagFacts ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownInlineNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    final int base = _flagFacts == 0
        ? Object.hash(blockId, span, Object.hashAll(resolved))
        : Object.hash(blockId, span, _flagFacts, Object.hashAll(resolved));
    return _mixInheritedContextHash(base, this);
  }
}

/// Indented or fenced code block (`<pre><code>`).
final class CodeBlockNode extends MarkdownBlockNode {
  /// Creates a [CodeBlockNode].
  const CodeBlockNode({
    required super.blockId,
    required this.literal,
    this.info = '',
    this.language,
    this.isFenced = false,
    this.isFenceClosed = true,
    this.codeUnitOffset = 0,
    super.span,
  }) : _barePre = false;

  const CodeBlockNode._frozen({
    required super.blockId,
    required this.literal,
    this.info = '',
    this.language,
    this.isFenced = false,
    this.isFenceClosed = true,
    this.codeUnitOffset = 0,
    bool barePre = false,
    required super.span,
    super.contentIdentity,
  }) : _barePre = barePre;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  CodeBlockNode._copy(CodeBlockNode super.source, super.identity, super.facts)
    : info = source.info,
      language = source.language,
      literal = source.literal,
      isFenced = source.isFenced,
      isFenceClosed = source.isFenceClosed,
      codeUnitOffset = source.codeUnitOffset,
      _barePre = source._barePre,
      super._copy();

  /// Full unescaped info string from a fenced code block (or `''`).
  final String info;

  /// First whitespace-delimited language identifier from [info], if any.
  final String? language;

  /// Literal code content preserving newlines.
  final String literal;

  /// Whether this block used a backtick or tilde fence.
  final bool isFenced;

  /// Whether this block's opening fence was closed by a matching closing
  /// fence line (`true` for indented code blocks).
  final bool isFenceClosed;

  /// UTF-16 offset where [literal] starts in the normalized document source.
  final int codeUnitOffset;

  /// Whether an HTML `<pre>` element holding no `<code>` element wrote this
  /// block, read through [rawCodeBlockIsBarePre].
  final bool _barePre;

  @override
  int _computeContentHash() {
    int h = _hashCombine(4, info.hashCode);
    h = _hashCombine(h, _nullableStringHash(language));
    h = _hashCombine(h, literal.hashCode);
    h = _hashCombine(h, isFenced ? 1 : 0);
    if (!isFenceClosed) {
      h = _hashCombine(h, 1);
    }
    if (_barePre) {
      h = _hashCombine(h, 2);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() => literal.endsWith('\n')
      ? literal.substring(0, literal.length - 1)
      : literal;

  @override
  CodeBlockNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      CodeBlockNode._frozen(
        blockId: blockId,
        literal: literal,
        info: info,
        language: language,
        isFenced: isFenced,
        isFenceClosed: isFenceClosed,
        codeUnitOffset: codeUnitOffset + offsetDelta,
        barePre: _barePre,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CodeBlockNode &&
          blockId == other.blockId &&
          span == other.span &&
          info == other.info &&
          language == other.language &&
          literal == other.literal &&
          isFenced == other.isFenced &&
          isFenceClosed == other.isFenceClosed &&
          codeUnitOffset == other.codeUnitOffset &&
          _barePre == other._barePre &&
          _sameHtmlInheritedContext(this, other);

  @override
  int get hashCode => _mixInheritedContextHash(
    Object.hash(
      blockId,
      span,
      info,
      language,
      literal,
      isFenced,
      isFenceClosed,
      codeUnitOffset,
      _barePre,
    ),
    this,
  );
}

/// Blockquote container (`<blockquote>`).
final class BlockQuoteNode extends MarkdownBlockNode {
  /// Creates a [BlockQuoteNode].
  const BlockQuoteNode({
    required super.blockId,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = false;

  const BlockQuoteNode._frozen({
    required super.blockId,
    required List<MarkdownBlockNode> children,
    required super.span,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = true;

  const BlockQuoteNode._shifted({
    required super.blockId,
    required List<MarkdownBlockNode> children,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _frozen = false;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  BlockQuoteNode._copy(BlockQuoteNode super.source, super.identity, super.facts)
    : _children = source._children,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _frozen = source._frozen,
      super._copy();

  final List<MarkdownBlockNode> _children;
  final int _childOffsetDelta;
  final int _childLineDelta;
  final bool _frozen;

  /// Nested blocks inside this blockquote.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() =>
      _hashFinish(_hashCombine(5, _blocksContentHash(_children)));

  @override
  String toPlainText() => _blocksToPlainText(_children);

  @override
  BlockQuoteNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      BlockQuoteNode._shifted(
        blockId: blockId,
        children: _children,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! BlockQuoteNode ||
        blockId != other.blockId ||
        span != other.span ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownBlockNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return _mixInheritedContextHash(
      Object.hash(blockId, span, Object.hashAll(resolved)),
      this,
    );
  }
}

/// GitHub-style callout/alert container (`> [!NOTE]`, `> [!WARNING]`, etc.).
final class AlertNode extends MarkdownBlockNode {
  /// Creates an [AlertNode].
  const AlertNode({
    required super.blockId,
    required this.kind,
    required this.title,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = false;

  const AlertNode._frozen({
    required super.blockId,
    required this.kind,
    required this.title,
    required List<MarkdownBlockNode> children,
    required super.span,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = true;

  const AlertNode._shifted({
    required super.blockId,
    required this.kind,
    required this.title,
    required List<MarkdownBlockNode> children,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _frozen = false;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  AlertNode._copy(AlertNode super.source, super.identity, super.facts)
    : kind = source.kind,
      title = source.title,
      _children = source._children,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _frozen = source._frozen,
      super._copy();

  /// Alert severity/kind.
  final AlertKind kind;

  /// Human-readable alert heading (`Note`, `Tip`, `Important`, `Warning`,
  /// `Caution`).
  final String title;

  final List<MarkdownBlockNode> _children;
  final int _childOffsetDelta;
  final int _childLineDelta;
  final bool _frozen;

  /// Nested body blocks inside the alert.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(6, kind.index);
    h = _hashCombine(h, title.hashCode);
    h = _hashCombine(h, _blocksContentHash(_children));
    return _hashFinish(h);
  }

  @override
  String toPlainText() {
    final String body = _blocksToPlainText(_children);
    return body.isEmpty ? title : '$title\n$body';
  }

  @override
  AlertNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      AlertNode._shifted(
        blockId: blockId,
        kind: kind,
        title: title,
        children: _children,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! AlertNode ||
        blockId != other.blockId ||
        span != other.span ||
        kind != other.kind ||
        title != other.title ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownBlockNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return _mixInheritedContextHash(
      Object.hash(blockId, span, kind, title, Object.hashAll(resolved)),
      this,
    );
  }
}

/// The ordered bit of [ListNode._state].
const int _listOrderedBit = 1;

/// The tight bit of [ListNode._state].
const int _listTightBit = 2;

/// The frozen-items bit of [ListNode._state].
const int _listFrozenBit = 4;

/// Where the omitted item count starts in [ListNode._state].
const int _listOmittedShift = 3;

/// The packed [ListNode._state] of a list with [ordered], [tight] and
/// [omittedItemCount], its frozen bit clear.
@pragma('vm:prefer-inline')
int _listState({
  required bool ordered,
  required bool tight,
  int omittedItemCount = 0,
}) {
  assert(omittedItemCount >= 0);
  return (ordered ? _listOrderedBit : 0) |
      (tight ? _listTightBit : 0) |
      (omittedItemCount << _listOmittedShift);
}

/// Ordered or bullet list (`<ol>` / `<ul>`).
final class ListNode extends MarkdownBlockNode {
  /// Creates a [ListNode].
  const ListNode({
    required super.blockId,
    required bool ordered,
    this.start = 1,
    bool tight = true,
    this.delimiter = '-',
    List<ListItemNode> items = const <ListItemNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _state = (ordered ? _listOrderedBit : 0) | (tight ? _listTightBit : 0),
       _items = items,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [state] is a packed [_state]; this constructor sets its frozen bit.
  const ListNode._frozen({
    required super.blockId,
    required int state,
    required this.start,
    required this.delimiter,
    required List<ListItemNode> items,
    required super.span,
    super.contentIdentity,
  }) : _state = state | _listFrozenBit,
       _items = items,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [state] is the packed [_state]; this constructor clears its frozen bit.
  const ListNode._shifted({
    required super.blockId,
    required int state,
    required this.start,
    required this.delimiter,
    required List<ListItemNode> items,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _state = state & ~_listFrozenBit,
       _items = items,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  ListNode._copy(ListNode super.source, super.identity, super.facts)
    : _state = source._state,
      start = source.start,
      delimiter = source.delimiter,
      _items = source._items,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      super._copy();

  /// The list's packed facts, one field so that a copy, a comparison and a
  /// hash of the list read one field for all of them:
  ///
  /// - bit 0 (value `1`): [ordered];
  /// - bit 1 (value `2`): [tight];
  /// - bit 2 (value `4`): the frozen-items flag;
  /// - bits 3 and up: [omittedItemCount].
  ///
  /// Each omitted item is an `<li>` tag of the source, at least four code
  /// units, so the count stays below 2^28 and the value below 2^31, where
  /// the bit operations are exact on the VM and the web.
  final int _state;

  /// [_state] without the frozen bit: every fact equality compares.
  int get _stateFacts => _state & ~_listFrozenBit;

  /// Whether this is an ordered list (`<ol>`) rather than a bullet list (`<ul>`).
  bool get ordered => (_state & _listOrderedBit) != 0;

  /// Starting integer for ordered lists (`1` when omitted).
  final int start;

  /// Whether paragraphs inside direct list items should be unwrapped in HTML.
  bool get tight => (_state & _listTightBit) != 0;

  /// Marker delimiter (`'-'`, `'+'`, `'*'`, `'.'`, or `')'`).
  final String delimiter;

  final List<ListItemNode> _items;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// Whether [_items] is already frozen and is returned as is.
  bool get _frozen => (_state & _listFrozenBit) != 0;

  /// Number of HTML `<li>` elements of this list omitted past
  /// `MarkdownBudgets.maxHtmlListItems` (`0` when none were omitted).
  ///
  /// The cap counts items across one HTML fragment, so a list after one
  /// that reached it holds no [items] and counts all of its own. Content
  /// written between an omitted `<li>` and the next is omitted with it.
  /// A Markdown list never omits items.
  int get omittedItemCount => _state >> _listOmittedShift;

  /// One [MarkdownOmissionKind.htmlListItems] omission when
  /// [omittedItemCount] is not `0`, then the HTML conversion's rest when
  /// this list carries it.
  @override
  List<MarkdownOmission> get omissions {
    final bool rest = _carriesHtmlBlockRest(this);
    final int omitted = omittedItemCount;
    if (omitted == 0) {
      return rest ? htmlBlockRestOmissions : const <MarkdownOmission>[];
    }
    return List<MarkdownOmission>.unmodifiable(<MarkdownOmission>[
      MarkdownOmission(
        kind: MarkdownOmissionKind.htmlListItems,
        count: omitted,
      ),
      if (rest) htmlBlockRestOmissions.single,
    ]);
  }

  /// Ordered items belonging to this list.
  List<ListItemNode> get items {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _items : _asUnmodifiableListView(_items);
    }
    _countShiftedChildList();
    return freezeFreshList(
      _items
          .map(
            (ListItemNode item) =>
                item.shiftSpan(_childOffsetDelta, _childLineDelta),
          )
          .toList(growable: false),
    );
  }

  /// Returns the effective tightness of the item at [index], falling back to
  /// [tight] when that item's [ListItemNode.tight] is `null`.
  bool isItemTight(int index) => _items[index].tight ?? tight;

  @override
  int _computeContentHash() {
    final int state = _state;
    int h = _hashCombine(7, state & _listOrderedBit);
    h = _hashCombine(h, start);
    h = _hashCombine(h, (state & _listTightBit) >> 1);
    h = _hashCombine(h, delimiter.hashCode);
    h = _hashCombine(h, _blocksContentHash(_items));
    final int omitted = state >> _listOmittedShift;
    if (omitted != 0) {
      h = _hashCombine(h, 59 ^ omitted);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() {
    final int len = _items.length;
    if (len == 0) {
      return '';
    }
    if (len == 1) {
      return _items[0].toPlainText();
    }
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < len; i++) {
      if (i > 0) {
        out.write('\n');
      }
      out.write(_items[i].toPlainText());
    }
    return out.toString();
  }

  @override
  ListNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      ListNode._shifted(
        blockId: blockId,
        state: _state,
        start: start,
        delimiter: delimiter,
        items: _items,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! ListNode ||
        blockId != other.blockId ||
        span != other.span ||
        _stateFacts != other._stateFacts ||
        start != other.start ||
        delimiter != other.delimiter ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_items, other._items);
    }
    return _listEquals(items, other.items);
  }

  @override
  int get hashCode {
    final List<ListItemNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _items : items;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        _stateFacts,
        start,
        delimiter,
        Object.hashAll(resolved),
      ),
      this,
    );
  }
}

/// The frozen-children bit of [ListItemNode._state].
const int _listItemFrozenBit = 4;

/// Where the per-item tightness code starts in [ListItemNode._state].
const int _listItemTightShift = 3;

/// Bit mask covering the per-item tightness bits (bits 3-4) of
/// [ListItemNode._state].
const int _listItemTightMask = 3 << _listItemTightShift;

/// Where the [HtmlDirection] code starts in [ListItemNode._state].
const int _listItemDirectionShift = 5;

int _listItemTightCodeOf(bool? tight) => tight == null ? 0 : (tight ? 1 : 2);

/// The packed [ListItemNode._state] of an item with [taskState], [direction],
/// and optional per-item [tight], without the frozen bit.
int _listItemStateOf(bool? taskState, HtmlDirection direction, [bool? tight]) =>
    (taskState == null ? 1 : (taskState ? 3 : 2)) |
    (_listItemTightCodeOf(tight) << _listItemTightShift) |
    (direction.index << _listItemDirectionShift);

/// Single list item (`<li>`), optionally carrying a GFM task checkbox state.
final class ListItemNode extends MarkdownBlockNode {
  /// Creates a [ListItemNode].
  const ListItemNode({
    required super.blockId,
    bool? taskState,
    bool? tight,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _state =
           (taskState == null ? 1 : (taskState ? 3 : 2)) |
           ((tight == null ? 0 : (tight ? 1 : 2)) << _listItemTightShift),
       _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [state] is the packed [_state] without the frozen bit, which this
  /// constructor sets.
  const ListItemNode._frozen({
    required super.blockId,
    required int state,
    required List<MarkdownBlockNode> children,
    required super.span,
    super.contentIdentity,
  }) : _state = state | _listItemFrozenBit,
       _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [state] is the packed [_state]; this constructor clears its frozen bit.
  const ListItemNode._shifted({
    required super.blockId,
    required int state,
    required List<MarkdownBlockNode> children,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _state = state & ~_listItemFrozenBit,
       _children = children,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  ListItemNode._copy(ListItemNode super.source, super.identity, super.facts)
    : _state = source._state,
      _children = source._children,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      super._copy();

  /// The item's packed facts, one field so each item allocates one field for
  /// all of them:
  ///
  /// - bits 0-1: the task state (`1` none, `2` unchecked, `3` checked);
  /// - bit 2 (value `4`): the frozen-children flag;
  /// - bits 3-4: per-item tightness (`0` inherit, `1` tight, `2` loose);
  /// - bits 5-6: the item's direction, an [HtmlDirection] code.
  ///
  /// Every value lies below `128`, so the bit operations are exact on the VM
  /// and the web.
  final int _state;

  /// [_state] without the frozen bit: every fact equality compares.
  int get _stateFacts => _state & ~_listItemFrozenBit;

  /// `-1` for no task, `0` unchecked, `1` checked.
  int get _taskStateCode => (_state & 3) - 2;

  /// `0` inherit, `1` tight, `2` loose.
  int get _tightCode => (_state >> _listItemTightShift) & 3;

  /// The [HtmlDirection] code in bits 5-6 of [_state].
  int get _directionCode => (_state >> _listItemDirectionShift) & 3;

  /// Whether [_children] is already frozen and is returned as is.
  bool get _frozen => (_state & _listItemFrozenBit) != 0;

  /// GFM task checkbox state (`true` checked, `false` unchecked, `null` normal).
  bool? get taskState => _taskStateCode < 0 ? null : _taskStateCode != 0;

  /// Whether this item's paragraphs are written without `<p>`; `null` follows
  /// [ListNode.tight].
  bool? get tight {
    final int code = _tightCode;
    return code == 0 ? null : code == 1;
  }

  /// Alias for [taskState] indicating whether a task item is checked.
  bool? get isChecked => taskState;

  /// Whether this item is a GFM task list item.
  bool get isTaskItem => taskState != null;

  final List<MarkdownBlockNode> _children;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// Nested blocks inside this list item.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(8, _taskStateCode + 2);
    final int tightCode = _tightCode;
    if (tightCode != 0) {
      h = _hashCombine(h, 24 + tightCode);
    }
    final int direction = _directionCode;
    if (direction != 0) {
      h = _hashCombine(h, 16 + direction);
    }
    h = _hashCombine(h, _blocksContentHash(_children));
    return _hashFinish(h);
  }

  @override
  String toPlainText() => _blocksToPlainText(_children);

  @override
  ListItemNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return _carryShiftedRunAttachment(
      this,
      ListItemNode._shifted(
        blockId: blockId,
        state: _state,
        children: _children,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: contentIdentity,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! ListItemNode ||
        blockId != other.blockId ||
        span != other.span ||
        _stateFacts != other._stateFacts ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownBlockNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return _mixInheritedContextHash(
      Object.hash(blockId, span, _stateFacts, Object.hashAll(resolved)),
      this,
    );
  }
}

/// GFM pipe table or resolved HTML `<table>`.
///
/// Parser-produced rows are rectangular: each cell with `colspan > 1` is
/// followed by `colspan - 1` empty filler `TableCellNode()` slots so column
/// indices align across [headers], [rows], and [alignments]. Manually
/// constructed tables may either follow that rectangular filler convention or
/// omit filler slots ahead of non-empty, aligned, or spanning sibling cells;
/// `HtmlRenderer`, `toPlainText`, `renderedTextOf`, and Flutter views share
/// one row walker that handles both forms identically.
final class TableNode extends MarkdownBlockNode {
  /// Creates a [TableNode].
  const TableNode({
    required super.blockId,
    List<TableAlignment> alignments = const <TableAlignment>[],
    List<TableCellNode> headers = const <TableCellNode>[],
    List<List<TableCellNode>> rows = const <List<TableCellNode>>[],
    List<List<MarkdownBlockNode>> captions = const <List<MarkdownBlockNode>>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _alignments = alignments,
       _headers = headers,
       _rows = rows,
       _captions = captions,
       _omissions = _TableOmissions.none,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = _tableFactsUnrecordedBit;

  /// A frozen table whose [facts] record its row spans and block cells, as
  /// the [TableNode._flags] fact bits.
  const TableNode._frozen({
    required super.blockId,
    required List<TableAlignment> alignments,
    required List<TableCellNode> headers,
    required List<List<TableCellNode>> rows,
    List<List<MarkdownBlockNode>> captions = const <List<MarkdownBlockNode>>[],
    required super.span,
    required int facts,
    required _TableOmissions omissions,
    super.contentIdentity,
    super.blockFacts,
  }) : _alignments = alignments,
       _headers = headers,
       _rows = rows,
       _captions = captions,
       _omissions = omissions,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = _tableFrozenBit | facts,
       super._built();

  /// A table over the given lists with the child deltas given; [flags]
  /// carry the table's facts, and the frozen bit only when the lists are
  /// frozen ones another table shares.
  const TableNode._shifted({
    required super.blockId,
    required List<TableAlignment> alignments,
    required List<TableCellNode> headers,
    required List<List<TableCellNode>> rows,
    List<List<MarkdownBlockNode>> captions = const <List<MarkdownBlockNode>>[],
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    required int flags,
    required _TableOmissions omissions,
    super.contentIdentity,
  }) : _alignments = alignments,
       _headers = headers,
       _rows = rows,
       _captions = captions,
       _omissions = omissions,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _flags = flags;

  /// A copy of [source] with [span], child deltas and [contentIdentity]
  /// replaced. The copied fields are read after the copy is allocated, so a
  /// shift holds none of them across the allocation; the copy shares
  /// [source]'s lists and so keeps its flags, frozen bit included.
  @pragma('vm:prefer-inline')
  TableNode._shiftedCopy(
    TableNode source, {
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    required super.contentIdentity,
  }) : _alignments = source._alignments,
       _headers = source._headers,
       _rows = source._rows,
       _captions = source._captions,
       _omissions = source._omissions,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _flags = source._flags,
       super(blockId: source.blockId);

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  TableNode._copy(TableNode super.source, super.identity, super.facts)
    : _alignments = source._alignments,
      _headers = source._headers,
      _rows = source._rows,
      _captions = source._captions,
      _omissions = source._omissions,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _flags = source._flags,
      super._copy();

  final List<TableAlignment> _alignments;
  final List<TableCellNode> _headers;
  final List<List<TableCellNode>> _rows;
  final List<List<MarkdownBlockNode>> _captions;
  final _TableOmissions _omissions;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// Packed table facts:
  ///
  /// - bit 0 (value `1`): the lists are unmodifiable, so a read at zero
  ///   deltas may return them as they are;
  /// - bit 1 (value `2`): some cell spans more than one row;
  /// - bit 2 (value `4`): some caption or cell holds blocks;
  /// - bit 3 (value `8`): bits 1 and 2 are not recorded, as for a table
  ///   built through the public constructor, so readers scan the cells.
  ///
  /// Only the HTML converter records bits 1 and 2 as set; a Markdown table
  /// records both clear, and every copy keeps the bits of its source.
  final int _flags;

  bool get _frozen => (_flags & _tableFrozenBit) != 0;

  /// Number of trailing rows omitted after reaching
  /// `MarkdownBudgets.maxHtmlTableRows` (`0` when no rows were omitted).
  int get omittedRowCount => _omissions.rows;

  /// Number of grid columns omitted past `MarkdownBudgets.maxHtmlTableColumns`
  /// (`0` when none were omitted).
  ///
  /// It counts grid columns, not cells: the widest kept row's width, with
  /// each cell's `colspan` clamped by `MarkdownBudgets.maxHtmlColspan` alone
  /// and the slots a `rowspan` from an earlier row covers, less the cap.
  int get omittedColumnCount => _omissions.columns;

  /// The omitted rows, then the omitted columns, each when not `0`, then
  /// the HTML conversion's rest when this table carries it.
  @override
  List<MarkdownOmission> get omissions {
    final _TableOmissions counts = _omissions;
    final bool rest = _carriesHtmlBlockRest(this);
    if (counts.rows == 0 && counts.columns == 0) {
      return rest ? htmlBlockRestOmissions : const <MarkdownOmission>[];
    }
    return List<MarkdownOmission>.unmodifiable(<MarkdownOmission>[
      if (counts.rows != 0)
        MarkdownOmission(
          kind: MarkdownOmissionKind.htmlTableRows,
          count: counts.rows,
        ),
      if (counts.columns != 0)
        MarkdownOmission(
          kind: MarkdownOmissionKind.htmlTableColumns,
          count: counts.columns,
        ),
      if (rest) htmlBlockRestOmissions.single,
    ]);
  }

  /// Column alignment specifications from the delimiter row, one per column.
  ///
  /// Every entry is [TableAlignment.none] for a table converted from HTML,
  /// whose `align` attributes belong to single cells
  /// ([TableCellNode.alignment]).
  List<TableAlignment> get alignments =>
      _frozen ? _alignments : _asUnmodifiableListView(_alignments);

  /// Block-level `<caption>` entries attached to this table in DOM order.
  List<List<MarkdownBlockNode>> get captions {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      if (_frozen) {
        return _captions;
      }
      if (_captions.isEmpty) {
        return const <List<MarkdownBlockNode>>[];
      }
      if (_captions is UnmodifiableListView<List<MarkdownBlockNode>>) {
        return _captions;
      }
      return UnmodifiableListView<List<MarkdownBlockNode>>(
        _captions
            .map((List<MarkdownBlockNode> c) => _asUnmodifiableListView(c))
            .toList(growable: false),
      );
    }
    if (_captions.isEmpty) {
      return const <List<MarkdownBlockNode>>[];
    }
    return UnmodifiableListView<List<MarkdownBlockNode>>(
      _captions
          .map(
            (List<MarkdownBlockNode> c) => freezeFreshList(
              _shiftBlocks(c, _childOffsetDelta, _childLineDelta),
            ),
          )
          .toList(growable: false),
    );
  }

  /// Header cells (`<thead><tr><th>`).
  List<TableCellNode> get headers {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _headers : _asUnmodifiableListView(_headers);
    }
    return freezeFreshList(
      _headers
          .map(
            (TableCellNode c) =>
                c.shiftSpan(_childOffsetDelta, _childLineDelta),
          )
          .toList(growable: false),
    );
  }

  /// Body rows (`<tbody><tr><td>`).
  List<List<TableCellNode>> get rows {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      if (_frozen) {
        return _rows;
      }
      if (_rows.isEmpty) {
        return const <List<TableCellNode>>[];
      }
      if (_rows is UnmodifiableListView<List<TableCellNode>>) {
        return _rows;
      }
      return UnmodifiableListView<List<TableCellNode>>(
        _rows
            .map((List<TableCellNode> r) => _asUnmodifiableListView(r))
            .toList(growable: false),
      );
    }
    return UnmodifiableListView<List<TableCellNode>>(
      _rows
          .map(
            (List<TableCellNode> r) => freezeFreshList(
              r
                  .map(
                    (TableCellNode c) =>
                        c.shiftSpan(_childOffsetDelta, _childLineDelta),
                  )
                  .toList(growable: false),
            ),
          )
          .toList(growable: false),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(9, _alignments.length);
    for (int i = 0; i < _alignments.length; i++) {
      h = _hashCombine(h, _alignments[i].index);
    }
    final bool holdsBlocks = tableHoldsBlocks(this);
    h = _hashCombine(h, _tableRowContentHash(_headers, holdsBlocks));
    h = _hashCombine(h, _rows.length);
    for (int r = 0; r < _rows.length; r++) {
      h = _hashCombine(h, _tableRowContentHash(_rows[r], holdsBlocks));
    }
    if (_captions.isNotEmpty) {
      h = _hashCombine(h, 47 ^ _captions.length);
      for (int c = 0; c < _captions.length; c++) {
        h = _hashCombine(h, _blocksContentHash(_captions[c]));
      }
    }
    final _TableOmissions omitted = _omissions;
    if (omitted.rows != 0 || omitted.columns != 0) {
      h = _hashCombine(h, omitted.rows);
      h = _hashCombine(h, 53 ^ omitted.columns);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() {
    final StringBuffer out = StringBuffer();
    if (!tableHoldsBlocks(this) && !tableHasRowspan(this)) {
      _writeInlineTablePlainText(out, _headers, _rows);
      return out.toString();
    }
    bool wroteAny = false;
    for (int c = 0; c < _captions.length; c++) {
      final String capText = _blocksToPlainText(_captions[c]);
      if (capText.isNotEmpty) {
        if (wroteAny) {
          out.write('\n');
        }
        out.write(capText);
        wroteAny = true;
      }
    }
    void writeCell(TableCellNode cell) {
      final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
      if (cell._children.isEmpty && cellBlocks.isNotEmpty) {
        out.write(_blocksToPlainText(cellBlocks));
      } else {
        _writeInlinesPlainText(out, cell._children);
      }
    }

    if (tableHasRowspan(this)) {
      final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(this);
      for (int r = 0; r < grid.rows.length; r++) {
        if (wroteAny) {
          out.write('\n');
        }
        final List<HtmlTablePlacedCell<TableCellNode>> rowCells = grid.rows[r];
        for (int i = 0; i < rowCells.length; i++) {
          if (i > 0) {
            out.write('\t');
          }
          writeCell(rowCells[i].cell);
        }
        wroteAny = true;
      }
      return out.toString();
    }

    void writeRow(List<TableCellNode> row) {
      bool first = true;
      forEachActiveTableCell(row, (TableCellNode cell, int col, int span) {
        if (!first) {
          out.write('\t');
        }
        first = false;
        writeCell(cell);
      });
    }

    if (_headers.isNotEmpty) {
      if (wroteAny) {
        out.write('\n');
      }
      writeRow(_headers);
      wroteAny = true;
    }
    for (int r = 0; r < _rows.length; r++) {
      if (wroteAny) {
        out.write('\n');
      }
      writeRow(_rows[r]);
      wroteAny = true;
    }
    return out.toString();
  }

  @override
  TableNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return _carryShiftedRunAttachment(
      this,
      TableNode._shiftedCopy(
        this,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: contentIdentity,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! TableNode ||
        (this is _HtmlTableNode) != (other is _HtmlTableNode) ||
        blockId != other.blockId ||
        span != other.span ||
        _omissions != other._omissions ||
        !_listEquals(_alignments, other._alignments) ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_headers, other._headers) &&
          _nestedCellListEquals(_rows, other._rows) &&
          _nestedBlockListEquals(_captions, other._captions);
    }
    return _listEquals(headers, other.headers) &&
        _nestedCellListEquals(rows, other.rows) &&
        _nestedBlockListEquals(captions, other.captions);
  }

  @override
  int get hashCode {
    final bool unshifted = _childOffsetDelta == 0 && _childLineDelta == 0;
    final List<TableCellNode> resolvedHeaders = unshifted ? _headers : headers;
    final List<List<TableCellNode>> resolvedRows = unshifted ? _rows : rows;
    final List<List<MarkdownBlockNode>> resolvedCaptions = unshifted
        ? _captions
        : captions;
    final int base = Object.hash(
      blockId,
      span,
      _omissions,
      Object.hashAll(_alignments),
      Object.hashAll(resolvedHeaders),
      Object.hashAll(
        resolvedRows.map((List<TableCellNode> r) => Object.hashAll(r)),
      ),
      Object.hashAll(
        resolvedCaptions.map((List<MarkdownBlockNode> c) => Object.hashAll(c)),
      ),
    );
    return _mixInheritedContextHash(base, this);
  }
}

/// Package-internal: a [TableNode] built from an HTML `<table>`, holding
/// the direction scopes its `tr`, `thead`, `tbody` and `tfoot` elements
/// give its rows.
///
/// Built only through [createHtmlTableNode]. It overrides no getter the
/// parse and render paths read, so those calls stay devirtualized; its
/// `shiftSpan`, run-tree copy, `==`, `hashCode` and content hash carry
/// [rowScopes], and
/// every rebuild goes through [rebindFrozenTable], which keeps the class.
final class _HtmlTableNode extends TableNode {
  const _HtmlTableNode._frozen({
    required super.blockId,
    required super.alignments,
    required super.headers,
    required super.rows,
    super.captions,
    required super.span,
    required this.rowScopes,
    required super.facts,
    required super.omissions,
    super.contentIdentity,
  }) : super._frozen();

  const _HtmlTableNode._shifted({
    required super.blockId,
    required super.alignments,
    required super.headers,
    required super.rows,
    super.captions,
    required super.span,
    required super.childOffsetDelta,
    required super.childLineDelta,
    required this.rowScopes,
    required super.flags,
    required super.omissions,
    super.contentIdentity,
  }) : super._shifted();

  /// A copy of [source], row scopes included, that takes the given [span],
  /// child deltas and [contentIdentity], as [TableNode]'s shifted copy does.
  @pragma('vm:prefer-inline')
  _HtmlTableNode._shiftedCopy(
    _HtmlTableNode super.source, {
    required super.span,
    required super.childOffsetDelta,
    required super.childLineDelta,
    required super.contentIdentity,
  }) : rowScopes = source.rowScopes,
       super._shiftedCopy();

  /// A copy of [source], row scopes included, with the run-tree bit set, as
  /// [TableNode]'s run-tree copy is.
  _HtmlTableNode._copy(_HtmlTableNode super.source, super.identity, super.facts)
    : rowScopes = source.rowScopes,
      super._copy();

  /// The row direction scopes as `(firstRow, rowCount, direction)` triples
  /// in tree order, or `null` when no row group or row carries a direction.
  ///
  /// Rows count in tree order, the header row (when [headers] is not empty)
  /// first; `direction` is an [HtmlDirection] code.
  final Int32List? rowScopes;

  @override
  int _computeContentHash() {
    final int base = super._computeContentHash();
    final Int32List? scopes = rowScopes;
    return scopes == null ? base : _hashFinish(_intsContentHash(base, scopes));
  }

  @override
  TableNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return _carryShiftedRunAttachment(
      this,
      _HtmlTableNode._shiftedCopy(
        this,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: contentIdentity,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _HtmlTableNode &&
          _intListsEqual(rowScopes, other.rowScopes) &&
          super == other;

  @override
  int get hashCode => Object.hash(super.hashCode, _intListHash(rowScopes));
}

/// The row direction scopes of [table], or `null` when it is not an HTML
/// table or none of its rows carries a direction.
@pragma('vm:prefer-inline')
Int32List? _tableRowScopesOf(TableNode table) =>
    table is _HtmlTableNode ? table.rowScopes : null;

/// The rows and grid columns a [TableNode]'s HTML caps left out, held in
/// one field so that a table with neither shares [none].
@immutable
final class _TableOmissions {
  const _TableOmissions(this.rows, this.columns);

  /// The counts [rows] and [columns], [none] when both are `0`.
  factory _TableOmissions.of(int rows, int columns) {
    assert(rows >= 0 && columns >= 0);
    return rows == 0 && columns == 0 ? none : _TableOmissions(rows, columns);
  }

  /// No rows and no columns left out.
  static const _TableOmissions none = _TableOmissions(0, 0);

  /// The rows left out past `MarkdownBudgets.maxHtmlTableRows`.
  final int rows;

  /// The grid columns left out past `MarkdownBudgets.maxHtmlTableColumns`.
  final int columns;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _TableOmissions &&
          rows == other.rows &&
          columns == other.columns;

  @override
  int get hashCode => Object.hash(rows, columns);
}

/// Thematic break (`<hr />`).
final class ThematicBreakNode extends MarkdownBlockNode {
  /// Creates a [ThematicBreakNode].
  const ThematicBreakNode({required super.blockId, super.span});

  const ThematicBreakNode._frozen({
    required super.blockId,
    required super.span,
    super.contentIdentity,
  });

  @override
  int _computeContentHash() => _hashFinish(10);

  @override
  String toPlainText() => '---';

  @override
  ThematicBreakNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      ThematicBreakNode._frozen(
        blockId: blockId,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ThematicBreakNode &&
          blockId == other.blockId &&
          span == other.span &&
          _sameHtmlInheritedContext(this, other);

  @override
  int get hashCode =>
      _mixInheritedContextHash(Object.hash(blockId, span), this);

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  ThematicBreakNode._copy(
    ThematicBreakNode super.source,
    super.identity,
    super.facts,
  ) : super._copy();
}

final class _CachedHtmlFragment {
  const _CachedHtmlFragment({
    required this.blockId,
    required this.options,
    required this.span,
    required this.literal,
    required this.literalMap,
    required this.fragment,
  });

  final String blockId;
  final MarkdownOptions options;

  /// The literal of the block [fragment] was resolved for.
  final String literal;

  /// The span of the block [fragment] was resolved for, which every span in
  /// [fragment] is computed from.
  final SourceSpan span;

  /// The literal map of the block [fragment] was resolved for.
  final Int32List? literalMap;
  final ResolvedHtmlFragment fragment;
}

final Expando<_CachedHtmlFragment> _resolvedHtmlBlocksExpando =
    Expando<_CachedHtmlFragment>('HtmlBlockNode.resolvedBlocks');

final Expando<ResolvedHtmlFragment> _shiftedHtmlFragmentExpando =
    Expando<ResolvedHtmlFragment>('HtmlBlockNode._shiftedFragment');

_CachedHtmlFragment? _readResolvedHtmlExpando(Object key) {
  try {
    return _resolvedHtmlBlocksExpando[key];
  } on ArgumentError {
    return null;
  }
}

void _writeResolvedHtmlExpando(Object key, _CachedHtmlFragment value) {
  try {
    _resolvedHtmlBlocksExpando[key] = value;
  } on ArgumentError {
    // Compile-time const HtmlBlockNode instances cannot host Expando values on
    // all Dart runtimes; skip caching gracefully.
  }
}

ResolvedHtmlFragment? _readShiftedHtmlExpando(Object key) {
  try {
    return _shiftedHtmlFragmentExpando[key];
  } on ArgumentError {
    return null;
  }
}

void _writeShiftedHtmlExpando(Object key, ResolvedHtmlFragment value) {
  try {
    _shiftedHtmlFragmentExpando[key] = value;
  } on ArgumentError {
    // Compile-time const HtmlBlockNode instances cannot host Expando values on
    // all Dart runtimes; skip caching gracefully.
  }
}

bool _sameHtmlResolutionConfig(MarkdownOptions a, MarkdownOptions b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.resolveHtml != b.resolveHtml ||
      a.effectiveBudgets != b.effectiveBudgets ||
      a.sanitizeUrls != b.sanitizeUrls ||
      a.urlPolicy != b.urlPolicy) {
    return false;
  }
  if (!a.resolveHtml) {
    return true;
  }
  return a.effectiveImageUrlPolicy == b.effectiveImageUrlPolicy &&
      a.headingSlugs == b.headingSlugs &&
      a.headingSlugStyle == b.headingSlugStyle &&
      a.explicitHeadingIds == b.explicitHeadingIds &&
      a.gfmAutolinks == b.gfmAutolinks &&
      a.gfmTagFilter == b.gfmTagFilter &&
      a.emoji == b.emoji &&
      a.emojiSet == b.emojiSet &&
      a.emojiRule == b.emojiRule &&
      a.htmlTagSet == b.htmlTagSet &&
      a.githubSurface == b.githubSurface;
}

/// Package-internal check returning whether [prev] and [options] share
/// identical HTML fragment resolution budgets and URL policy settings.
bool sameHtmlResolutionOptions(HtmlBlockNode prev, MarkdownOptions options) =>
    _sameHtmlResolutionConfig(
      prev._options ?? const MarkdownOptions(),
      options,
    );

/// Package-internal accessor returning any pre-attached fragment on [node]
/// without triggering lazy HTML parsing or `Expando` lookups.
///
/// A fragment left to its first reader ([DeferredHtmlFragment]) resolves
/// here; [htmlBlockFragmentSource] reads what is known of it without that.
ResolvedHtmlFragment? rawPreResolvedHtmlFragment(HtmlBlockNode node) =>
    node._preResolved;

/// Package-internal accessor returning the fragment attached to [node]
/// resolved or not, or `null` when the parse attached none.
HtmlFragmentSource? htmlBlockFragmentSource(HtmlBlockNode node) =>
    node._fragmentSource;

/// Package-internal: whether the fragment attached to [node] holds a
/// [HeadingNode] at any depth, read without resolving it.
bool htmlBlockHoldsHeadings(HtmlBlockNode node) =>
    node._fragmentSource?.hasHeadings ?? false;

/// Package-internal accessor returning the map from positions of [node]'s
/// `literal` to source offsets, as `TextSourceMap.segs` relative to
/// [node]'s span start: null when the literal is the source run that starts
/// there, which is also what a node built through the public constructor
/// holds. The HTML converter maps every span it computes from a literal
/// offset through it.
Int32List? htmlBlockLiteralMapOf(HtmlBlockNode node) => node._literalMap;

/// Package-internal accessor returning the parse options stored on [node].
MarkdownOptions? rawHtmlBlockOptions(HtmlBlockNode node) => node._options;

/// Package-internal owner of the [MarkdownOptions] [node] resolves under:
/// [node]'s parse options, or [documentOptions] for a node built by hand.
MarkdownOptions htmlBlockResolutionOptions(
  HtmlBlockNode node,
  MarkdownOptions documentOptions,
) => node._options ?? documentOptions;

/// Package-internal resolver returning [node]'s memoized
/// [ResolvedHtmlFragment] (sharing the single cache slot with
/// [HtmlBlockNode.resolvedBlocks]).
ResolvedHtmlFragment resolveHtmlBlockFragment(HtmlBlockNode node) =>
    node._resolveFragment();

/// Package-internal `Expando` lookup returning [block]'s memoized
/// [ResolvedHtmlFragment] when its `blockId` matches and it was resolved under
/// the options [block] resolves under in a document with [documentOptions]
/// ([htmlBlockResolutionOptions]), with no parse and no write, or `null` when
/// absent or when [block] carries a fragment attached at parse time.
///
/// The memo is shared by every block with [block]'s `contentIdentity`, so its
/// spans are those of the block it was resolved for; a reader that needs
/// [block]'s own spans reads [HtmlBlockNode.resolvedBlocks].
ResolvedHtmlFragment? peekHtmlBlockFragment(
  HtmlBlockNode block,
  MarkdownOptions documentOptions,
) {
  if (block._fragmentSource != null) {
    return null;
  }
  return _validHtmlMemo(
    block,
    htmlBlockResolutionOptions(block, documentOptions),
  )?.fragment;
}

/// The one validity check of [block]'s view memo: the `Expando` entry keyed by
/// [block]'s `contentIdentity` when it was resolved for [block]'s `blockId`,
/// from [block]'s literal and its literal map (the map the containers around
/// the block write, which every span of the resolution is read through),
/// under options with the same HTML resolution config as [effectiveOptions]
/// (the tag set and the GitHub surface among them), or `null`.
_CachedHtmlFragment? _validHtmlMemo(
  HtmlBlockNode block,
  MarkdownOptions effectiveOptions,
) {
  final _CachedHtmlFragment? cached = _readResolvedHtmlExpando(
    block.contentIdentity,
  );
  if (cached != null &&
      cached.blockId == block.blockId &&
      cached.literal == block.literal &&
      literalMapsEqual(cached.literalMap, block._literalMap) &&
      _sameHtmlResolutionConfig(cached.options, effectiveOptions)) {
    return cached;
  }
  return null;
}

/// The one conversion of an [HtmlBlockNode] that has no fragment attached at
/// parse time: [block]'s literal under [options], with every span computed
/// from [block]'s own span through its literal map ([htmlBlockLiteralMapOf]),
/// or with no spans when [trackSpans] is false or [block]'s span is
/// [SourceSpan.zero].
///
/// [HtmlBlockNode.resolvedBlocks] and [resolveHtmlBlockFragmentTransient] both
/// convert through it, so a block's lazily resolved children and the ones
/// rendered text resolves for a call carry the same spans.
ResolvedHtmlFragment _convertHtmlBlock(
  HtmlBlockNode block,
  MarkdownOptions options, {
  required bool transient,
  bool trackSpans = true,
}) {
  final SourceSpan baseSpan = trackSpans ? block.span : SourceSpan.zero;
  final bool wrapsRootImages = block._fragmentSource?.wrapsRootImages ?? true;
  return transient
      ? parseHtmlBlockFragmentTransient(
          block.literal,
          parentBlockId: block.blockId,
          options: options,
          baseSpan: baseSpan,
          literalMap: block._literalMap,
          wrapsRootImages: wrapsRootImages,
        )
      : parseHtmlBlockFragment(
          block.literal,
          parentBlockId: block.blockId,
          options: options,
          baseSpan: baseSpan,
          literalMap: block._literalMap,
          wrapsRootImages: wrapsRootImages,
        );
}

/// Package-internal resolver converting [block]'s literal for one call under
/// [options] without reading or writing any memo.
///
/// Counted in [debugTransientHtmlFragmentParseCount], never in
/// [debugHtmlFragmentParseCount]. With [trackSpans], every node carries the
/// span [HtmlBlockNode.resolvedBlocks] gives it: the source of its element or
/// text, mapped from [block]'s span through [block]'s literal map. Without,
/// the conversion computes no span and every node carries [SourceSpan.zero].
ResolvedHtmlFragment resolveHtmlBlockFragmentTransient(
  HtmlBlockNode block, {
  required MarkdownOptions options,
  required bool trackSpans,
}) =>
    _convertHtmlBlock(block, options, transient: true, trackSpans: trackSpans);

/// Raw CommonMark HTML block (types 1 through 7).
final class HtmlBlockNode extends MarkdownBlockNode {
  /// Creates an [HtmlBlockNode].
  const HtmlBlockNode({
    required super.blockId,
    required this.literal,
    this.blockType = 6,
    super.span,
  }) : _options = null,
       _fragmentSource = null,
       _literalMap = null,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  const HtmlBlockNode._frozen({
    required super.blockId,
    required this.literal,
    this.blockType = 6,
    required super.span,
    required Int32List? literalMap,
    super.contentIdentity,
    MarkdownOptions? options,
    HtmlFragmentSource? preResolved,
  }) : _options = options,
       _fragmentSource = preResolved,
       _literalMap = literalMap,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  const HtmlBlockNode._shifted({
    required super.blockId,
    required this.literal,
    this.blockType = 6,
    required super.span,
    required Int32List? literalMap,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
    MarkdownOptions? options,
    HtmlFragmentSource? preResolved,
  }) : _options = options,
       _fragmentSource = preResolved,
       _literalMap = literalMap,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  HtmlBlockNode._copy(HtmlBlockNode super.source, super.identity, super.facts)
    : _options = source._options,
      _fragmentSource = source._fragmentSource,
      _literalMap = source._literalMap,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      literal = source.literal,
      blockType = source.blockType,
      super._copy();

  final MarkdownOptions? _options;

  /// The fragment the parse attached, or `null` when it attached none and
  /// the block resolves through its memo.
  final HtmlFragmentSource? _fragmentSource;

  /// The attached fragment, resolved.
  ResolvedHtmlFragment? get _preResolved => _fragmentSource?.fragment;

  /// The map from positions of [literal] to source offsets, as
  /// `TextSourceMap.segs` relative to [span]'s start offset; null when
  /// [literal] is the source run that starts there.
  final Int32List? _literalMap;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// Raw HTML block lines preserving line breaks.
  final String literal;

  /// Alias for [literal].
  String get html => literal;

  /// CommonMark HTML block condition number (`1` through `7`).
  final int blockType;

  /// Structured AST blocks parsed from [literal] under the active HTML budgets
  /// and URL policy.
  ///
  /// Computed once at parse time (including inside background isolates) when
  /// `MarkdownOptions.resolveHtml` is `true`, and lazily on first read
  /// otherwise, at most once per [contentIdentity]. Under either value every
  /// node carries the source of its element or text as a 1-based document
  /// [SourceSpan], mapped from [span]; a copy shifted by an incremental edit
  /// reads them shifted with it. A node whose [span] is [SourceSpan.zero], as
  /// one built through the public constructor has by default, resolves with
  /// [SourceSpan.zero] children. Returned as an unmodifiable list.
  List<MarkdownBlockNode> get resolvedBlocks => _resolveFragment().blocks;

  /// What the limits left out of this block's resolved fragment, resolving
  /// it as [resolvedBlocks] does: [MarkdownOmissionKind.htmlBlockRest] when
  /// [resolvedRestOmitted] is `true`.
  ///
  /// Under `MarkdownOptions.resolveHtml` the last of [resolvedBlocks]
  /// carries the same rest in its own [MarkdownBlockNode.omissions]. A
  /// consumer that draws [resolvedBlocks] reads the rest there, and one that
  /// draws this block whole reads it here, so the rest is drawn once.
  ///
  /// A conversion records its rest only on blocks it builds, and it never
  /// builds an [HtmlBlockNode], so this block's omissions are its
  /// fragment's alone.
  @override
  List<MarkdownOmission> get omissions =>
      omissionsOfFragment(_resolveFragment());

  /// Whether `MarkdownBudgets.maxHtmlBlocks` or
  /// `MarkdownBudgets.maxHtmlInlines` stopped the conversion of [literal],
  /// resolving it as [resolvedBlocks] does.
  ///
  /// When `true`, [resolvedBlocks] hold the part of the HTML before the
  /// first node a budget refused, in document order, and the rest is
  /// omitted. It is `false` when the budgets ran out exactly at the last
  /// node, or when only white space or comments followed it.
  bool get resolvedRestOmitted => _resolveFragment().restOmitted;

  ResolvedHtmlFragment _resolveFragment() {
    final ResolvedHtmlFragment? pre = _preResolved;
    if (pre != null) {
      if (_childOffsetDelta == 0 && _childLineDelta == 0) {
        return pre;
      }
      final ResolvedHtmlFragment? cached = _readShiftedHtmlExpando(this);
      if (cached != null) {
        return cached;
      }
      final ResolvedHtmlFragment shifted = shiftResolvedHtmlFragment(
        pre,
        _childOffsetDelta,
        _childLineDelta,
      );
      _writeShiftedHtmlExpando(this, shifted);
      return shifted;
    }
    final MarkdownOptions effectiveOptions =
        _options ?? const MarkdownOptions();
    final _CachedHtmlFragment? memo = _validHtmlMemo(this, effectiveOptions);
    if (memo != null) {
      final ResolvedHtmlFragment? atOwnSpan = _memoAtOwnSpan(memo);
      if (atOwnSpan != null) {
        return atOwnSpan;
      }
    }
    final ResolvedHtmlFragment parsed = _convertHtmlBlock(
      this,
      effectiveOptions,
      transient: false,
    );
    _writeResolvedHtmlExpando(
      contentIdentity,
      _CachedHtmlFragment(
        blockId: blockId,
        options: effectiveOptions,
        span: span,
        literal: literal,
        literalMap: _literalMap,
        fragment: parsed,
      ),
    );
    return parsed;
  }

  /// [memo]'s fragment at this node's spans: the fragment itself when it was
  /// resolved at this node's start offset and line, the fragment shifted by
  /// the difference (once per node) when it was resolved for a copy at
  /// another position (the memo's validity holds the literal map), or
  /// `null` when it cannot stand for a conversion of this node.
  ResolvedHtmlFragment? _memoAtOwnSpan(_CachedHtmlFragment memo) {
    final SourceSpan at = memo.span;
    final bool memoTracks = at != SourceSpan.zero;
    if (memoTracks != (span != SourceSpan.zero)) {
      return null;
    }
    if (!memoTracks) {
      return memo.fragment;
    }
    final int offsetDelta = span.startOffset - at.startOffset;
    final int lineDelta = span.startLine - at.startLine;
    if (offsetDelta == 0 && lineDelta == 0) {
      return memo.fragment;
    }
    final ResolvedHtmlFragment? cached = _readShiftedHtmlExpando(this);
    if (cached != null) {
      return cached;
    }
    final ResolvedHtmlFragment shifted = shiftResolvedHtmlFragment(
      memo.fragment,
      offsetDelta,
      lineDelta,
    );
    _writeShiftedHtmlExpando(this, shifted);
    return shifted;
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(11, blockType);
    h = _hashCombine(h, literal.hashCode);
    final HtmlFragmentSource? pre = _fragmentSource;
    if (_options?.resolveHtml ?? false) {
      // The context the block was resolved in: the map the containers
      // around it write from its literal to the source, and the lists
      // around it.
      final Int32List? map = _literalMap;
      if (map != null) {
        h = _hashCombine(h, Object.hashAll(map));
      }
      if (pre != null) {
        h = _hashCombine(h, pre.inheritedListAncestry.hashCode);
      }
    }
    if (pre != null && pre.hasHeadings) {
      h = _hashCombine(h, hashResolvedHtmlHeadingSlugs(pre.fragment));
    }
    // The blocks a run of the document stream gathers read more than the
    // literal: a link or footnote definition, or an element left open before
    // the literal.
    if (pre != null && pre.gathersRunBlocks) {
      final List<MarkdownBlockNode> blocks = pre.fragment.blocks;
      for (int i = 0; i < blocks.length; i++) {
        h = _hashCombine(h, blocks[i].contentHash);
      }
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() => _hasRunTree
      ? _blocksToPlainText(resolvedBlocks).trimRight()
      : literal.trimRight();

  @override
  HtmlBlockNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      rebindFrozenHtmlBlock(
        this,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HtmlBlockNode &&
          blockId == other.blockId &&
          span == other.span &&
          literal == other.literal &&
          literalMapsEqual(_literalMap, other._literalMap) &&
          blockType == other.blockType &&
          _sameHtmlBlockContext(this, other) &&
          _sameHtmlInheritedContext(this, other) &&
          _sameRunParts(this, other);

  @override
  int get hashCode => _mixInheritedContextHash(
    Object.hash(blockId, span, literal, blockType),
    this,
  );
}

/// Whether [a] and [b], HTML blocks with equal literals, were resolved in
/// the same context under `resolveHtml`: the same map from their literal to
/// the source, which the containers around a block write (a quote's `>`
/// markers, an item's indent), the same lists around them, and both or
/// neither at the top level of the document. A block's resolution reads all
/// three, so two blocks resolved in different contexts are never one block's
/// content.
bool _sameHtmlBlockContext(HtmlBlockNode a, HtmlBlockNode b) {
  if (!(a._options?.resolveHtml ?? false) &&
      !(b._options?.resolveHtml ?? false)) {
    return true;
  }
  return literalMapsEqual(a._literalMap, b._literalMap) &&
      a._fragmentSource?.inheritedListAncestry ==
          b._fragmentSource?.inheritedListAncestry &&
      a._fragmentSource?.wrapsRootImages == b._fragmentSource?.wrapsRootImages;
}

/// Whether [a] and [b], HTML blocks with equal literals, hold equal
/// resolved blocks where either gathers blocks of a run of the document
/// stream, which read more than its literal.
bool _sameRunParts(HtmlBlockNode a, HtmlBlockNode b) {
  if (!_gathersRunBlocks(a) && !_gathersRunBlocks(b)) {
    return true;
  }
  final ResolvedHtmlFragment? x = a._preResolved;
  final ResolvedHtmlFragment? y = b._preResolved;
  if (x == null || y == null) {
    return identical(x, y);
  }
  // A node moved by an edit reads its parts moved with it.
  return _listEquals(a.resolvedBlocks, b.resolvedBlocks);
}

/// Whether [block]'s fragment gathers blocks of a run of the document stream
/// ([HtmlFragmentSource.gathersRunBlocks]).
bool _gathersRunBlocks(HtmlBlockNode block) =>
    block._fragmentSource?.gathersRunBlocks ?? false;

/// Package-internal: the blocks of a run of the document stream [block]
/// gathers, or `null` when it gathers none. They hold Markdown blocks, whose
/// ids are not made from [block]'s, so a reconcile gives them their ids as
/// it does a container's children.
List<MarkdownBlockNode>? gatheredRunBlocksOf(MarkdownBlockNode block) =>
    block is HtmlBlockNode && _gathersRunBlocks(block)
    ? block.resolvedBlocks
    : null;

/// Package-internal: [block], which gathers blocks of a run
/// ([gatheredRunBlocksOf]), under [blockId] with [blocks] in place of those,
/// one for one.
HtmlBlockNode rebindGatheredRunBlocks(
  HtmlBlockNode block, {
  required String blockId,
  required List<MarkdownBlockNode> blocks,
  required Object? contentIdentity,
}) {
  assert(_gathersRunBlocks(block));
  return rebindFrozenHtmlBlock(
    block,
    blockId: blockId,
    childOffsetDelta: 0,
    childLineDelta: 0,
    preResolved: withResolvedHtmlFragmentBlocks(
      block._resolveFragment(),
      _toUniformFrozenList(blocks, emptyFrozenBlockList),
    ),
    contentIdentity: contentIdentity,
  );
}

/// The has-`<summary>`-element bit of [DetailsBlockNode._summaryFlags].
const int _detailsHasSummaryBit = 1;

/// Where the summary's [HtmlDirection] code starts in
/// [DetailsBlockNode._summaryFlags].
const int _detailsSummaryDirectionShift = 1;

/// The packed [DetailsBlockNode._summaryFlags] for the given facts.
int _detailsSummaryFlagsOf(bool hasSummaryElement, HtmlDirection direction) =>
    (hasSummaryElement ? _detailsHasSummaryBit : 0) |
    (direction.index << _detailsSummaryDirectionShift);

/// Collapsible `<details>` / `<summary>` disclosure block.
final class DetailsBlockNode extends MarkdownBlockNode {
  /// Creates a [DetailsBlockNode].
  const DetailsBlockNode({
    required super.blockId,
    required this.summary,
    List<MarkdownInlineNode> summaryInlines = const <MarkdownInlineNode>[],
    this.initiallyOpen = false,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _summaryInlines = summaryInlines,
       _children = children,
       _summaryFlags = _detailsHasSummaryBit,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = false;

  const DetailsBlockNode._frozen({
    required super.blockId,
    required this.summary,
    required List<MarkdownInlineNode> summaryInlines,
    required this.initiallyOpen,
    required List<MarkdownBlockNode> children,
    required int summaryFlags,
    required super.span,
    super.contentIdentity,
  }) : _summaryInlines = summaryInlines,
       _children = children,
       _summaryFlags = summaryFlags,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = true;

  const DetailsBlockNode._shifted({
    required super.blockId,
    required this.summary,
    required List<MarkdownInlineNode> summaryInlines,
    required this.initiallyOpen,
    required List<MarkdownBlockNode> children,
    required int summaryFlags,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _summaryInlines = summaryInlines,
       _children = children,
       _summaryFlags = summaryFlags,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _frozen = false;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  DetailsBlockNode._copy(
    DetailsBlockNode super.source,
    super.identity,
    super.facts,
  ) : summary = source.summary,
      _summaryInlines = source._summaryInlines,
      initiallyOpen = source.initiallyOpen,
      _children = source._children,
      _summaryFlags = source._summaryFlags,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _frozen = source._frozen,
      super._copy();

  /// Plain-text summary heading.
  final String summary;

  final List<MarkdownInlineNode> _summaryInlines;

  /// Parsed inline nodes for the summary line.
  List<MarkdownInlineNode> get summaryInlines {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen
          ? _summaryInlines
          : _asUnmodifiableListView(_summaryInlines);
    }
    return freezeFreshList(
      _shiftInlines(_summaryInlines, _childOffsetDelta, _childLineDelta),
    );
  }

  /// Whether the disclosure block carries the `open` attribute.
  final bool initiallyOpen;

  final List<MarkdownBlockNode> _children;

  /// The summary's packed facts:
  ///
  /// - bit 0 (value `1`): the block holds a `<summary>` element;
  /// - bits 1-2: the summary's [HtmlDirection] code.
  final int _summaryFlags;

  bool get _hasSummaryElement => (_summaryFlags & _detailsHasSummaryBit) != 0;

  /// The summary's [HtmlDirection] code in bits 1-2 of [_summaryFlags].
  int get _summaryDirectionCode =>
      (_summaryFlags >> _detailsSummaryDirectionShift) & 3;

  final int _childOffsetDelta;
  final int _childLineDelta;
  final bool _frozen;

  /// Nested body blocks inside `<details>`.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(12, summary.hashCode);
    h = _hashCombine(h, initiallyOpen ? 1 : 0);
    h = _hashCombine(h, _hasSummaryElement ? 1 : 0);
    h = _hashCombine(h, _inlinesContentHash(_summaryInlines));
    h = _hashCombine(h, _blocksContentHash(_children));
    final int summaryDirection = _summaryDirectionCode;
    if (summaryDirection != 0) {
      h = _hashCombine(h, 16 + summaryDirection);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() {
    final String body = _blocksToPlainText(_children);
    return body.isEmpty ? summary : '$summary\n$body';
  }

  @override
  DetailsBlockNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      DetailsBlockNode._shifted(
        blockId: blockId,
        summary: summary,
        summaryInlines: _summaryInlines,
        initiallyOpen: initiallyOpen,
        children: _children,
        summaryFlags: _summaryFlags,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DetailsBlockNode ||
        blockId != other.blockId ||
        span != other.span ||
        summary != other.summary ||
        initiallyOpen != other.initiallyOpen ||
        _summaryFlags != other._summaryFlags ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_summaryInlines, other._summaryInlines) &&
          _listEquals(_children, other._children);
    }
    return _listEquals(summaryInlines, other.summaryInlines) &&
        _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final bool unshifted = _childOffsetDelta == 0 && _childLineDelta == 0;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        summary,
        initiallyOpen,
        _summaryFlags,
        Object.hashAll(unshifted ? _summaryInlines : summaryInlines),
        Object.hashAll(unshifted ? _children : children),
      ),
      this,
    );
  }
}

/// Package-internal: which element an [AlignedBlockNode] stands for.
enum AlignedBlockScope {
  /// A `div`, or a centred block a `<center>` or an `align` attribute gives.
  div,

  /// The element of the node's one child, which carries the scope's
  /// alignment and direction.
  presentation,

  /// A kept block element with no node of its own.
  container,
}

/// The frozen-children bit of [AlignedBlockNode._flags].
const int _alignedFrozenBit = 1;

/// The `<center>` bit of [AlignedBlockNode._flags].
const int _alignedCenterBit = 2;

/// The explicit-`align` bit of [AlignedBlockNode._flags].
const int _alignedExplicitAlignBit = 4;

/// Where the [AlignedBlockScope] code starts in [AlignedBlockNode._flags].
const int _alignedScopeShift = 3;

/// Where the [HtmlDirection] code starts in [AlignedBlockNode._flags].
const int _alignedDirectionShift = 5;

/// The packed [AlignedBlockNode._flags] for the given facts, without the
/// frozen bit.
int _alignedFlagsOf({
  required bool isCenterTag,
  required bool hasExplicitAlign,
  required AlignedBlockScope scope,
  required HtmlDirection direction,
}) =>
    (isCenterTag ? _alignedCenterBit : 0) |
    (hasExplicitAlign ? _alignedExplicitAlignBit : 0) |
    (scope.index << _alignedScopeShift) |
    (direction.index << _alignedDirectionShift);

/// Explicitly aligned container block (`<div align="...">` or `<center>`).
final class AlignedBlockNode extends MarkdownBlockNode {
  /// Creates an [AlignedBlockNode].
  ///
  /// An [alignment] other than [TableAlignment.none] counts as written in an
  /// `align` attribute, so the node equals the one a parsed
  /// `<div align="…">` gives.
  const AlignedBlockNode({
    required super.blockId,
    required this.alignment,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _anchorId = null,
       _flags = alignment != TableAlignment.none ? _alignedExplicitAlignBit : 0,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [flags] is the packed [_flags] without the frozen bit, which this
  /// constructor sets.
  const AlignedBlockNode._frozen({
    required super.blockId,
    required this.alignment,
    required List<MarkdownBlockNode> children,
    required String? anchorId,
    required int flags,
    required super.span,
    super.contentIdentity,
  }) : _children = children,
       _anchorId = anchorId,
       _flags = flags | _alignedFrozenBit,
       _childOffsetDelta = 0,
       _childLineDelta = 0;

  /// [flags] is the packed [_flags]; this constructor clears its frozen bit.
  const AlignedBlockNode._shifted({
    required super.blockId,
    required this.alignment,
    required List<MarkdownBlockNode> children,
    required String? anchorId,
    required int flags,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _children = children,
       _anchorId = anchorId,
       _flags = flags & ~_alignedFrozenBit,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  AlignedBlockNode._copy(
    AlignedBlockNode super.source,
    super.identity,
    super.facts,
  ) : alignment = source.alignment,
      _children = source._children,
      _anchorId = source._anchorId,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _flags = source._flags,
      super._copy();

  /// Alignment applied to the contained blocks.
  final TableAlignment alignment;

  final List<MarkdownBlockNode> _children;
  final String? _anchorId;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// The node's packed facts:
  ///
  /// - bit 0 (value `1`): the frozen-children flag;
  /// - bit 1 (value `2`): the node stands for a `<center>` element;
  /// - bit 2 (value `4`): [alignment] comes from the element's own
  ///   attributes (its `align`, or a `text-align` style where one is read),
  ///   not from the element's kind;
  /// - bits 3-4: the [AlignedBlockScope] code (`div` is `0`);
  /// - bits 5-6: the scope's [HtmlDirection] code.
  final int _flags;

  /// [_flags] without the frozen bit: every fact equality compares.
  int get _flagFacts => _flags & ~_alignedFrozenBit;

  bool get _frozen => (_flags & _alignedFrozenBit) != 0;

  bool get _isCenterTag => (_flags & _alignedCenterBit) != 0;

  bool get _hasExplicitAlign => (_flags & _alignedExplicitAlignBit) != 0;

  /// The [AlignedBlockScope] code in bits 3-4 of [_flags].
  int get _scopeCode => (_flags >> _alignedScopeShift) & 3;

  /// The [HtmlDirection] code in bits 5-6 of [_flags].
  int get _directionCode => (_flags >> _alignedDirectionShift) & 3;

  /// Contained block nodes.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(13, alignment.index);
    h = _hashCombine(h, _nullableStringHash(_anchorId));
    if (_isCenterTag) {
      h = _hashCombine(h, 1);
    }
    if (_hasExplicitAlign) {
      h = _hashCombine(h, 2);
    }
    final int scope = _scopeCode;
    if (scope != 0) {
      h = _hashCombine(h, 8 + scope);
    }
    final int direction = _directionCode;
    if (direction != 0) {
      h = _hashCombine(h, 16 + direction);
    }
    h = _hashCombine(h, _blocksContentHash(_children));
    return _hashFinish(h);
  }

  @override
  String toPlainText() => _blocksToPlainText(_children);

  @override
  AlignedBlockNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      AlignedBlockNode._shifted(
        blockId: blockId,
        alignment: alignment,
        children: _children,
        anchorId: _anchorId,
        flags: _flags,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! AlignedBlockNode ||
        blockId != other.blockId ||
        span != other.span ||
        alignment != other.alignment ||
        _anchorId != other._anchorId ||
        _flagFacts != other._flagFacts ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownBlockNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        alignment,
        _anchorId,
        _flagFacts,
        Object.hashAll(resolved),
      ),
      this,
    );
  }
}

/// The frozen-children bit of [FigureBlockNode._flags].
const int _figureFrozenBit = 1;

/// Where the caption's [HtmlDirection] code starts in
/// [FigureBlockNode._flags].
const int _figureCaptionDirectionShift = 1;

/// Figure container (`<figure>` + optional `<figcaption>`).
///
/// The caption sits among [children] at [captionPosition], in source order.
final class FigureBlockNode extends MarkdownBlockNode {
  /// Creates a [FigureBlockNode].
  ///
  /// [captionIndex] places the caption before `children[captionIndex]`;
  /// `null`, or an index at or past the end of [children], places it after
  /// the last child.
  const FigureBlockNode({
    required super.blockId,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    this.caption,
    List<MarkdownInlineNode> captionInlines = const <MarkdownInlineNode>[],
    this.captionIndex,
    super.span,
    // ignore: prefer_initializing_formals
  }) : assert(captionIndex == null || captionIndex >= 0),
       _children = children,
       _captionInlines = captionInlines,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = 0;

  /// [flags] is the packed [_flags] without the frozen bit, which this
  /// constructor sets.
  const FigureBlockNode._frozen({
    required super.blockId,
    required List<MarkdownBlockNode> children,
    required this.caption,
    required List<MarkdownInlineNode> captionInlines,
    required this.captionIndex,
    required int flags,
    required super.span,
    super.contentIdentity,
  }) : assert(captionIndex == null || captionIndex >= 0),
       _children = children,
       _captionInlines = captionInlines,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = flags | _figureFrozenBit;

  /// [flags] is the packed [_flags]; this constructor clears its frozen bit.
  const FigureBlockNode._shifted({
    required super.blockId,
    required List<MarkdownBlockNode> children,
    required this.caption,
    required List<MarkdownInlineNode> captionInlines,
    required this.captionIndex,
    required int flags,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : assert(captionIndex == null || captionIndex >= 0),
       _children = children,
       _captionInlines = captionInlines,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _flags = flags & ~_figureFrozenBit;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  FigureBlockNode._copy(
    FigureBlockNode super.source,
    super.identity,
    super.facts,
  ) : _children = source._children,
      caption = source.caption,
      captionIndex = source.captionIndex,
      _captionInlines = source._captionInlines,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _flags = source._flags,
      super._copy();

  final List<MarkdownBlockNode> _children;

  /// Body blocks inside the figure.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  /// Plain-text figure caption, if present.
  final String? caption;

  /// Where the caption sits among [children], as written: the caption comes
  /// before `children[captionIndex]`.
  ///
  /// `null`, or an index at or past the end of [children], places the caption
  /// after the last child. Read the position through [captionPosition], which
  /// resolves both forms to one value.
  final int? captionIndex;

  /// Whether the figure has a caption: a plain-text [caption] or parsed
  /// [captionInlines].
  bool get hasCaption => caption != null || _captionInlines.isNotEmpty;

  /// The index among [children] before which the caption sits, in source
  /// order: `0` places it before the first child, `children.length` after the
  /// last. A figure without a caption ([hasCaption] false) reads
  /// `children.length`.
  int get captionPosition {
    final int count = _children.length;
    if (!hasCaption) {
      return count;
    }
    final int? index = captionIndex;
    return index == null || index >= count ? count : index;
  }

  final List<MarkdownInlineNode> _captionInlines;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// The figure's packed facts:
  ///
  /// - bit 0 (value `1`): the frozen-children flag;
  /// - bits 1-2: the caption's [HtmlDirection] code.
  final int _flags;

  /// [_flags] without the frozen bit: every fact equality compares.
  int get _flagFacts => _flags & ~_figureFrozenBit;

  bool get _frozen => (_flags & _figureFrozenBit) != 0;

  /// The caption's [HtmlDirection] code in bits 1-2 of [_flags].
  int get _captionDirectionCode => (_flags >> _figureCaptionDirectionShift) & 3;

  /// Parsed inline nodes for `<figcaption>`.
  List<MarkdownInlineNode> get captionInlines {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen
          ? _captionInlines
          : _asUnmodifiableListView(_captionInlines);
    }
    return freezeFreshList(
      _shiftInlines(_captionInlines, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(14, _nullableStringHash(caption));
    h = _hashCombine(h, _inlinesContentHash(_captionInlines));
    h = _hashCombine(h, _blocksContentHash(_children));
    final int position = captionPosition;
    if (position < _children.length) {
      h = _hashCombine(h, position);
    }
    final int captionDirection = _captionDirectionCode;
    if (captionDirection != 0) {
      h = _hashCombine(h, 16 + captionDirection);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() {
    final String? cap = caption;
    if (cap == null || cap.isEmpty) {
      return _blocksToPlainText(_children);
    }
    // The parts are written in source order: the children before
    // [captionPosition], each after a blank line, the caption after a line
    // break, then the rest, the first child that writes text after a line
    // break and each later one after a blank line.
    final List<MarkdownBlockNode> children = _children;
    final int split = captionPosition;
    final StringBuffer out = StringBuffer();
    bool written = false;
    for (int i = 0; i < split; i++) {
      if (_writeBlockPlainTextIfNonEmpty(
        out,
        children[i],
        hasWritten: written,
        separator: '\n\n',
      )) {
        written = true;
      }
    }
    if (written) {
      out.write('\n');
    }
    out.write(cap);
    bool lastWasCaption = true;
    for (int i = split; i < children.length; i++) {
      if (_writeBlockPlainTextIfNonEmpty(
        out,
        children[i],
        hasWritten: true,
        separator: lastWasCaption ? '\n' : '\n\n',
      )) {
        lastWasCaption = false;
      }
    }
    return out.toString();
  }

  @override
  FigureBlockNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      FigureBlockNode._shifted(
        blockId: blockId,
        children: _children,
        caption: caption,
        captionInlines: _captionInlines,
        captionIndex: captionIndex,
        flags: _flags,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! FigureBlockNode ||
        blockId != other.blockId ||
        span != other.span ||
        caption != other.caption ||
        captionPosition != other.captionPosition ||
        _flagFacts != other._flagFacts ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children) &&
          _listEquals(_captionInlines, other._captionInlines);
    }
    return _listEquals(children, other.children) &&
        _listEquals(captionInlines, other.captionInlines);
  }

  @override
  int get hashCode {
    final bool unshifted = _childOffsetDelta == 0 && _childLineDelta == 0;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        caption,
        captionPosition,
        _flagFacts,
        Object.hashAll(unshifted ? _children : children),
        Object.hashAll(unshifted ? _captionInlines : captionInlines),
      ),
      this,
    );
  }
}

/// Display-math block delimited by `$$ ... $$`.
final class MathBlockNode extends MarkdownBlockNode {
  /// Creates a [MathBlockNode].
  const MathBlockNode({required super.blockId, required this.latex, super.span})
    : _fenced = false;

  const MathBlockNode._frozen({
    required super.blockId,
    required this.latex,
    bool fenced = false,
    required super.span,
    super.contentIdentity,
  }) : _fenced = fenced;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  MathBlockNode._copy(MathBlockNode super.source, super.identity, super.facts)
    : latex = source.latex,
      _fenced = source._fenced,
      super._copy();

  /// Raw LaTeX expression content.
  final String latex;

  /// Whether a ```` ```math ```` fence wrote this block, read through
  /// [rawMathBlockIsFenced].
  final bool _fenced;

  @override
  int _computeContentHash() {
    int h = _hashCombine(15, latex.hashCode);
    if (_fenced) {
      h = _hashCombine(h, 1);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() => latex;

  @override
  MathBlockNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      MathBlockNode._frozen(
        blockId: blockId,
        latex: latex,
        fenced: _fenced,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MathBlockNode &&
          blockId == other.blockId &&
          span == other.span &&
          latex == other.latex &&
          _fenced == other._fenced &&
          _sameHtmlInheritedContext(this, other);

  @override
  int get hashCode => _mixInheritedContextHash(
    Object.hash(blockId, span, latex, _fenced),
    this,
  );
}

/// The frozen-children bit of [DefinitionListNode._flags].
const int _definitionListFrozenBit = 1;

/// The from-HTML bit of [DefinitionListNode._flags].
const int _definitionListFromHtmlBit = 2;

/// PHP Markdown Extra style definition list (`<dl>`).
final class DefinitionListNode extends MarkdownBlockNode {
  /// Creates a [DefinitionListNode].
  const DefinitionListNode({
    required super.blockId,
    List<DefinitionGroup> groups = const <DefinitionGroup>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _groups = groups,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = 0,
       _divScopes = null;

  /// [flags] is the packed [_flags] without the frozen bit, which this
  /// constructor sets.
  const DefinitionListNode._frozen({
    required super.blockId,
    required List<DefinitionGroup> groups,
    required int flags,
    required Int32List? divScopes,
    required super.span,
    super.contentIdentity,
  }) : _groups = groups,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _flags = flags | _definitionListFrozenBit,
       _divScopes = divScopes;

  /// [flags] is the packed [_flags]; this constructor clears its frozen bit.
  const DefinitionListNode._shifted({
    required super.blockId,
    required List<DefinitionGroup> groups,
    required int flags,
    required Int32List? divScopes,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _groups = groups,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _flags = flags & ~_definitionListFrozenBit,
       _divScopes = divScopes;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  DefinitionListNode._copy(
    DefinitionListNode super.source,
    super.identity,
    super.facts,
  ) : _groups = source._groups,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _flags = source._flags,
      _divScopes = source._divScopes,
      super._copy();

  final List<DefinitionGroup> _groups;
  final int _childOffsetDelta;
  final int _childLineDelta;

  /// The list's packed facts:
  ///
  /// - bit 0 (value `1`): the frozen-children flag;
  /// - bit 1 (value `2`): the list comes from an HTML `<dl>` element.
  final int _flags;

  /// The `div` elements directly inside an HTML `<dl>`, as
  /// `(firstGroup, groupCount, direction)` triples in tree order, or `null`
  /// when the list holds none.
  ///
  /// `firstGroup` and `groupCount` index [groups]; `direction` is an
  /// [HtmlDirection] code.
  final Int32List? _divScopes;

  /// [_flags] without the frozen bit: every fact equality compares.
  int get _flagFacts => _flags & ~_definitionListFrozenBit;

  bool get _frozen => (_flags & _definitionListFrozenBit) != 0;

  /// Term/definition groups in this definition list.
  List<DefinitionGroup> get groups {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _groups : _asUnmodifiableListView(_groups);
    }
    _countShiftedChildList();
    return freezeFreshList(
      _groups
          .map(
            (DefinitionGroup g) =>
                g.shiftSpan(_childOffsetDelta, _childLineDelta),
          )
          .toList(growable: false),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(16, _groups.length);
    for (int i = 0; i < _groups.length; i++) {
      final DefinitionGroup g = _groups[i];
      h = _hashCombine(h, _inlinesContentHash(g._term));
      h = _hashCombine(h, g._definitions.length);
      for (int j = 0; j < g._definitions.length; j++) {
        h = _hashCombine(h, _blocksContentHash(g._definitions[j]));
      }
      final int termDirection = g._termDirectionCode;
      if (termDirection != 0) {
        h = _hashCombine(h, 16 + termDirection);
      }
      final Uint8List? definitionDirections = g._definitionDirections;
      if (definitionDirections != null) {
        h = _intsContentHash(h, definitionDirections);
      }
    }
    if ((_flags & _definitionListFromHtmlBit) != 0) {
      h = _hashCombine(h, 1);
    }
    final Int32List? divScopes = _divScopes;
    if (divScopes != null) {
      h = _intsContentHash(h, divScopes);
    }
    return _hashFinish(h);
  }

  @override
  String toPlainText() {
    final int len = _groups.length;
    if (len == 0) {
      return '';
    }
    if (len == 1) {
      return _groups[0].toPlainText();
    }
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < len; i++) {
      if (i > 0) {
        out.write('\n\n');
      }
      out.write(_groups[i].toPlainText());
    }
    return out.toString();
  }

  @override
  DefinitionListNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      DefinitionListNode._shifted(
        blockId: blockId,
        groups: _groups,
        flags: _flags,
        divScopes: _divScopes,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DefinitionListNode ||
        blockId != other.blockId ||
        span != other.span ||
        _flagFacts != other._flagFacts ||
        !_intListsEqual(_divScopes, other._divScopes) ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_groups, other._groups);
    }
    return _listEquals(groups, other.groups);
  }

  @override
  int get hashCode {
    final List<DefinitionGroup> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _groups : groups;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        _flagFacts,
        _intListHash(_divScopes),
        Object.hashAll(resolved),
      ),
      this,
    );
  }
}

/// Single footnote definition (`[^label]: ...`).
final class FootnoteDefinitionNode extends MarkdownBlockNode {
  /// Creates a [FootnoteDefinitionNode].
  const FootnoteDefinitionNode({
    required super.blockId,
    required this.label,
    this.index = 0,
    List<MarkdownBlockNode> children = const <MarkdownBlockNode>[],
    this.referenceCount = 0,
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = false;

  const FootnoteDefinitionNode._frozen({
    required super.blockId,
    required this.label,
    required this.index,
    required List<MarkdownBlockNode> children,
    required this.referenceCount,
    required super.span,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = true;

  const FootnoteDefinitionNode._shifted({
    required super.blockId,
    required this.label,
    required this.index,
    required List<MarkdownBlockNode> children,
    required this.referenceCount,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _children = children,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _frozen = false;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  FootnoteDefinitionNode._copy(
    FootnoteDefinitionNode super.source,
    super.identity,
    super.facts,
  ) : label = source.label,
      index = source.index,
      referenceCount = source.referenceCount,
      _children = source._children,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _frozen = source._frozen,
      super._copy();

  /// Raw footnote identifier label.
  final String label;

  /// 1-based reference order index (`0` if unreferenced).
  final int index;

  /// Number of references pointing to this footnote (`0` if unreferenced).
  final int referenceCount;

  final List<MarkdownBlockNode> _children;
  final int _childOffsetDelta;
  final int _childLineDelta;
  final bool _frozen;

  /// Body blocks inside this footnote definition.
  List<MarkdownBlockNode> get children {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _children : _asUnmodifiableListView(_children);
    }
    return freezeFreshList(
      _shiftBlocks(_children, _childOffsetDelta, _childLineDelta),
    );
  }

  @override
  int _computeContentHash() {
    int h = _hashCombine(17, label.hashCode);
    h = _hashCombine(h, index);
    h = _hashCombine(h, referenceCount);
    h = _hashCombine(h, _blocksContentHash(_children));
    return _hashFinish(h);
  }

  @override
  String toPlainText() => _blocksToPlainText(_children);

  @override
  FootnoteDefinitionNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      FootnoteDefinitionNode._shifted(
        blockId: blockId,
        label: label,
        index: index,
        referenceCount: referenceCount,
        children: _children,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! FootnoteDefinitionNode ||
        blockId != other.blockId ||
        span != other.span ||
        label != other.label ||
        index != other.index ||
        referenceCount != other.referenceCount ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_children, other._children);
    }
    return _listEquals(children, other.children);
  }

  @override
  int get hashCode {
    final List<MarkdownBlockNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0) ? _children : children;
    return _mixInheritedContextHash(
      Object.hash(
        blockId,
        span,
        label,
        index,
        referenceCount,
        Object.hashAll(resolved),
      ),
      this,
    );
  }
}

/// Rendered footnotes footer section (`<section class="footnotes">`).
final class FootnoteSectionNode extends MarkdownBlockNode {
  /// Creates a [FootnoteSectionNode].
  const FootnoteSectionNode({
    required super.blockId,
    List<FootnoteDefinitionNode> definitions = const <FootnoteDefinitionNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _definitions = definitions,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = false;

  const FootnoteSectionNode._frozen({
    required super.blockId,
    required List<FootnoteDefinitionNode> definitions,
    required super.span,
    super.contentIdentity,
  }) : _definitions = definitions,
       _childOffsetDelta = 0,
       _childLineDelta = 0,
       _frozen = true;

  const FootnoteSectionNode._shifted({
    required super.blockId,
    required List<FootnoteDefinitionNode> definitions,
    required super.span,
    required int childOffsetDelta,
    required int childLineDelta,
    super.contentIdentity,
  }) : _definitions = definitions,
       _childOffsetDelta = childOffsetDelta,
       _childLineDelta = childLineDelta,
       _frozen = false;

  /// A copy of [source] holding other facts ([_copyWithFacts]).
  FootnoteSectionNode._copy(
    FootnoteSectionNode super.source,
    super.identity,
    super.facts,
  ) : _definitions = source._definitions,
      _childOffsetDelta = source._childOffsetDelta,
      _childLineDelta = source._childLineDelta,
      _frozen = source._frozen,
      super._copy();

  final List<FootnoteDefinitionNode> _definitions;
  final int _childOffsetDelta;
  final int _childLineDelta;
  final bool _frozen;

  /// Referenced footnote definitions ordered by first citation.
  List<FootnoteDefinitionNode> get definitions {
    if (_childOffsetDelta == 0 && _childLineDelta == 0) {
      return _frozen ? _definitions : _asUnmodifiableListView(_definitions);
    }
    _countShiftedChildList();
    return freezeFreshList(
      _definitions
          .map(
            (FootnoteDefinitionNode d) =>
                d.shiftSpan(_childOffsetDelta, _childLineDelta),
          )
          .toList(growable: false),
    );
  }

  @override
  int _computeContentHash() =>
      _hashFinish(_hashCombine(18, _blocksContentHash(_definitions)));

  @override
  String toPlainText() {
    final int len = _definitions.length;
    if (len == 0) {
      return '';
    }
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < len; i++) {
      if (i > 0) {
        out.write('\n');
      }
      final FootnoteDefinitionNode d = _definitions[i];
      out
        ..write(d.index)
        ..write('. ')
        ..write(d.toPlainText());
    }
    return out.toString();
  }

  @override
  FootnoteSectionNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    final Object id = contentIdentity;
    return _carryShiftedRunAttachment(
      this,
      FootnoteSectionNode._shifted(
        blockId: blockId,
        definitions: _definitions,
        span: span._shiftNonZero(offsetDelta, lineDelta),
        childOffsetDelta: _childOffsetDelta + offsetDelta,
        childLineDelta: _childLineDelta + lineDelta,
        contentIdentity: id,
      ),
      offsetDelta,
      lineDelta,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! FootnoteSectionNode ||
        blockId != other.blockId ||
        span != other.span ||
        !_sameHtmlInheritedContext(this, other)) {
      return false;
    }
    if (_childOffsetDelta == other._childOffsetDelta &&
        _childLineDelta == other._childLineDelta) {
      return _listEquals(_definitions, other._definitions);
    }
    return _listEquals(definitions, other.definitions);
  }

  @override
  int get hashCode {
    final List<FootnoteDefinitionNode> resolved =
        (_childOffsetDelta == 0 && _childLineDelta == 0)
        ? _definitions
        : definitions;
    return _mixInheritedContextHash(
      Object.hash(blockId, span, Object.hashAll(resolved)),
      this,
    );
  }
}

/// Base class for all immutable inline Markdown AST nodes.
@immutable
sealed class MarkdownInlineNode {
  /// Creates a [MarkdownInlineNode].
  const MarkdownInlineNode({this.span = SourceSpan.zero});

  /// The source this node was parsed from; [SourceSpan.zero] for a node
  /// built through a public constructor without a span.
  ///
  /// A parsed node in the text of a paragraph or a heading, at any depth
  /// and in a definition's body, or of a definition-list term, covers
  /// exactly the source it was built from, through container prefixes,
  /// indentation, lazy continuation lines, tabs and a consumed link reference
  /// definition, task marker or alert marker line: a text node covers its
  /// text, escapes and character references included; a delimited node
  /// covers its opener through its closer; a soft or hard break covers its
  /// line end. Its [SourceSpan.startLine] and [SourceSpan.endLine] are its
  /// block's lines. A table cell spans its own source on its row's line; its
  /// inlines follow the rule and take that line.
  ///
  /// That rule does not bind nodes built from HTML, or nodes a later pass
  /// cuts from a text (an extended autolink and its label, an abbreviation
  /// and the text around them). A node built from an HTML block spans the
  /// source of its element or text on the lines of the converted block that
  /// holds it: its paragraph or heading, the details block of a summary,
  /// the figure of a caption, the definition group of a term, or its table
  /// cell.
  final SourceSpan span;

  /// Extracts plain text content from this inline node.
  String toPlainText();

  /// Returns a copy with [span] shifted by [offsetDelta] and [lineDelta].
  MarkdownInlineNode shiftSpan(int offsetDelta, int lineDelta);
}

/// Literal inline text node.
final class TextNode extends MarkdownInlineNode {
  /// Creates a [TextNode].
  const TextNode(this.text, {super.span}) : _typed = null;

  const TextNode._typed(this.text, this._typed, {super.span});

  /// Decoded text string.
  final String text;

  /// What the text stood for as typed ([typedInlineTextOf]).
  final String? _typed;

  @override
  String toPlainText() => text;

  @override
  TextNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return TextNode._typed(
      text,
      _typed,
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TextNode && text == other.text && span == other.span;

  @override
  int get hashCode => Object.hash(text, span);
}

/// Soft line break within a paragraph or heading.
final class SoftBreakNode extends MarkdownInlineNode {
  /// Creates a [SoftBreakNode].
  const SoftBreakNode({super.span});

  @override
  String toPlainText() => '\n';

  @override
  SoftBreakNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return SoftBreakNode(span: span.shift(offsetDelta, lineDelta));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is SoftBreakNode && span == other.span;

  @override
  int get hashCode => span.hashCode;
}

/// Hard line break (`  \n` or `\\\n`).
final class HardBreakNode extends MarkdownInlineNode {
  /// Creates a [HardBreakNode].
  const HardBreakNode({super.span});

  @override
  String toPlainText() => '\n';

  @override
  HardBreakNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return HardBreakNode(span: span.shift(offsetDelta, lineDelta));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is HardBreakNode && span == other.span;

  @override
  int get hashCode => span.hashCode;
}

/// Inline code span (`<code>`).
final class CodeSpanNode extends MarkdownInlineNode {
  /// Creates a [CodeSpanNode].
  const CodeSpanNode(this.literal, {super.span});

  /// Normalized code span literal text.
  final String literal;

  /// Alias for [literal].
  String get code => literal;

  @override
  String toPlainText() => literal;

  @override
  CodeSpanNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return CodeSpanNode(literal, span: span.shift(offsetDelta, lineDelta));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CodeSpanNode && literal == other.literal && span == other.span;

  @override
  int get hashCode => Object.hash(literal, span);
}

/// Emphasis inline node (`<em>`).
final class EmphasisNode extends MarkdownInlineNode {
  /// Creates an [EmphasisNode].
  const EmphasisNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    this.delimiter = '*',
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const EmphasisNode._frozen({
    required List<MarkdownInlineNode> children,
    required this.delimiter,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Emphasized child inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  /// Delimiter character (`'*'` or `'_'`).
  final String delimiter;

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  EmphasisNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return EmphasisNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      delimiter: delimiter,
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EmphasisNode &&
          delimiter == other.delimiter &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(delimiter, span, Object.hashAll(_children));
}

/// Strong emphasis inline node (`<strong>`).
final class StrongNode extends MarkdownInlineNode {
  /// Creates a [StrongNode].
  const StrongNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    this.delimiter = '**',
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const StrongNode._frozen({
    required List<MarkdownInlineNode> children,
    required this.delimiter,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Strongly emphasized child inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  /// Delimiter marker (`'**'` or `'__'`).
  final String delimiter;

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  StrongNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return StrongNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      delimiter: delimiter,
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StrongNode &&
          delimiter == other.delimiter &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(delimiter, span, Object.hashAll(_children));
}

/// GFM strikethrough node (`<del>`).
final class StrikethroughNode extends MarkdownInlineNode {
  /// Creates a [StrikethroughNode].
  const StrikethroughNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const StrikethroughNode._frozen({
    required List<MarkdownInlineNode> children,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Struck child inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  StrikethroughNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return StrikethroughNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StrikethroughNode &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(span, Object.hashAll(_children));
}

/// Highlighted inline span (`==text==` -> `<mark>`).
final class HighlightNode extends MarkdownInlineNode {
  /// Creates a [HighlightNode].
  const HighlightNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const HighlightNode._frozen({
    required List<MarkdownInlineNode> children,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Highlighted child inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  HighlightNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return HighlightNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HighlightNode &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(span, Object.hashAll(_children));
}

/// Subscript inline span (`~text~` -> `<sub>`).
final class SubscriptNode extends MarkdownInlineNode {
  /// Creates a [SubscriptNode].
  const SubscriptNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const SubscriptNode._frozen({
    required List<MarkdownInlineNode> children,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Subscripted child inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  SubscriptNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return SubscriptNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SubscriptNode &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(span, Object.hashAll(_children));
}

/// Superscript inline span (`^text^` -> `<sup>`).
final class SuperscriptNode extends MarkdownInlineNode {
  /// Creates a [SuperscriptNode].
  const SuperscriptNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const SuperscriptNode._frozen({
    required List<MarkdownInlineNode> children,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Superscripted child inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  SuperscriptNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return SuperscriptNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SuperscriptNode &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(span, Object.hashAll(_children));
}

/// Hyperlink inline node (`<a>`).
final class LinkNode extends MarkdownInlineNode {
  /// Creates a [LinkNode].
  const LinkNode({
    required this.destination,
    String? title,
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    this.isAutolink = false,
    super.span,
    // ignore: prefer_initializing_formals
  }) : _hasTitle = title != null,
       _title = title ?? '',
       _children = children,
       _anchorId = null,
       _anchorName = null,
       _blockedDestination = false,
       _frozen = false;

  const LinkNode._frozen({
    required this.destination,
    required String? title,
    required List<MarkdownInlineNode> children,
    required this.isAutolink,
    required String? anchorId,
    required String? anchorName,
    required super.span,
  }) : _hasTitle = title != null,
       _title = title ?? '',
       _children = children,
       _anchorId = anchorId,
       _anchorName = anchorName,
       _blockedDestination = false,
       _frozen = true;

  const LinkNode._blocked({
    required String? title,
    required List<MarkdownInlineNode> children,
    required this.isAutolink,
    required String? anchorId,
    required String? anchorName,
    required super.span,
    bool frozen = false,
  }) : destination = '',
       _hasTitle = title != null,
       _title = title ?? '',
       _children = children,
       _anchorId = anchorId,
       _anchorName = anchorName,
       _blockedDestination = true,
       _frozen = frozen;

  /// Resolved link destination URI (sanitized if URL sanitization is active).
  final String destination;

  final bool _hasTitle;
  final String _title;

  /// Optional unescaped link title.
  String? get title => _hasTitle ? _title : null;

  final List<MarkdownInlineNode> _children;
  final String? _anchorId;
  final String? _anchorName;
  final bool _blockedDestination;
  final bool _frozen;

  /// Visible link label inline nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  /// Whether this link was created from a CommonMark or GFM autolink.
  final bool isAutolink;

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  LinkNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    if (_blockedDestination) {
      return LinkNode._blocked(
        title: title,
        children: _shiftInlines(_children, offsetDelta, lineDelta),
        isAutolink: isAutolink,
        anchorId: _anchorId,
        anchorName: _anchorName,
        span: span.shift(offsetDelta, lineDelta),
        frozen: true,
      );
    }
    return LinkNode._frozen(
      destination: destination,
      title: title,
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      isAutolink: isAutolink,
      anchorId: _anchorId,
      anchorName: _anchorName,
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LinkNode &&
          destination == other.destination &&
          _hasTitle == other._hasTitle &&
          _title == other._title &&
          isAutolink == other.isAutolink &&
          _anchorId == other._anchorId &&
          _anchorName == other._anchorName &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(
    destination,
    title,
    isAutolink,
    _anchorId,
    _anchorName,
    span,
    Object.hashAll(_children),
  );
}

/// Image inline node (`<img>`).
final class ImageNode extends MarkdownInlineNode {
  /// Creates an [ImageNode].
  const ImageNode({
    required this.destination,
    required this.alt,
    this.title,
    this.width,
    this.height,
    this.widthText,
    this.heightText,
    this.align,
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _blockedDestination = false,
       _frozen = false;

  const ImageNode._frozen({
    required this.destination,
    required this.alt,
    required this.title,
    required this.width,
    required this.height,
    required this.widthText,
    required this.heightText,
    required this.align,
    required List<MarkdownInlineNode> children,
    required super.span,
  }) : _children = children,
       _blockedDestination = false,
       _frozen = true;

  const ImageNode._blocked({
    required this.alt,
    required this.title,
    required this.width,
    required this.height,
    required this.widthText,
    required this.heightText,
    required this.align,
    required List<MarkdownInlineNode> children,
    required super.span,
    bool frozen = false,
  }) : destination = '',
       _children = children,
       _blockedDestination = true,
       _frozen = frozen;

  /// Image URI destination (sanitized if URL sanitization is active).
  final String destination;

  /// Normalized plain-text alternate description.
  final String alt;

  /// Optional unescaped image title.
  final String? title;

  /// Optional explicit pixel width attribute.
  final int? width;

  /// Optional explicit pixel height attribute.
  final int? height;

  /// Raw HTML `width` attribute text (such as `'50%'` or `'240'`), if present.
  final String? widthText;

  /// Raw HTML `height` attribute text (such as `'50%'` or `'120'`), if present.
  final String? heightText;

  /// The HTML `align` attribute of an `<img>`, exactly as written, or `null`
  /// when the tag has none (`''` for `align=""`).
  ///
  /// Filled only under `MarkdownOptions.resolveHtml`, from HTML blocks and
  /// paragraphs alike, with its character references decoded, each control
  /// character GitHub writes as another character written as GitHub writes
  /// it (a carriage return as a line feed, the others as U+FFFD), and no
  /// trimming or case change. The image's placement reads it through
  /// `htmlImgAlignOf`, which names one of the eleven HTML values,
  /// `baseline`, `bottom`, `top`, `texttop`, `absbottom`, `middle`, `center`,
  /// `absmiddle`, `abscenter`, `left` and `right`, matched without regard to
  /// ASCII case; any other value places the image as no value does.
  final String? align;

  final List<MarkdownInlineNode> _children;
  final bool _blockedDestination;
  final bool _frozen;

  /// Parsed inline children extracted for the image alt description.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => alt;

  @override
  ImageNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    if (_blockedDestination) {
      return ImageNode._blocked(
        alt: alt,
        title: title,
        width: width,
        height: height,
        widthText: widthText,
        heightText: heightText,
        align: align,
        children: _shiftInlines(_children, offsetDelta, lineDelta),
        span: span.shift(offsetDelta, lineDelta),
        frozen: true,
      );
    }
    return ImageNode._frozen(
      destination: destination,
      alt: alt,
      title: title,
      width: width,
      height: height,
      widthText: widthText,
      heightText: heightText,
      align: align,
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImageNode &&
          destination == other.destination &&
          alt == other.alt &&
          title == other.title &&
          width == other.width &&
          height == other.height &&
          widthText == other.widthText &&
          heightText == other.heightText &&
          align == other.align &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(
    destination,
    alt,
    title,
    width,
    height,
    widthText,
    heightText,
    align,
    span,
    Object.hashAll(_children),
  );
}

/// Inline LaTeX math node (`$...$`).
final class MathInlineNode extends MarkdownInlineNode {
  /// Creates a [MathInlineNode].
  const MathInlineNode(this.latex, {super.span});

  /// Raw LaTeX expression content.
  final String latex;

  @override
  String toPlainText() => latex;

  @override
  MathInlineNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return MathInlineNode(latex, span: span.shift(offsetDelta, lineDelta));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MathInlineNode && latex == other.latex && span == other.span;

  @override
  int get hashCode => Object.hash(latex, span);
}

/// Inline footnote citation (`[^label]`).
final class FootnoteRefNode extends MarkdownInlineNode {
  /// Creates a [FootnoteRefNode].
  const FootnoteRefNode({
    required this.label,
    required this.index,
    this.occurrenceIndex = 1,
    super.span,
  });

  /// Referenced footnote label.
  final String label;

  /// 1-based footnote number in order of first reference.
  final int index;

  /// 1-based occurrence count for this specific [label].
  final int occurrenceIndex;

  @override
  String toPlainText() => '[$index]';

  @override
  FootnoteRefNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return FootnoteRefNode(
      label: label,
      index: index,
      occurrenceIndex: occurrenceIndex,
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FootnoteRefNode &&
          label == other.label &&
          index == other.index &&
          occurrenceIndex == other.occurrenceIndex &&
          span == other.span;

  @override
  int get hashCode => Object.hash(label, index, occurrenceIndex, span);
}

/// Keyboard input inline node (`<kbd>`).
final class KbdInlineNode extends MarkdownInlineNode {
  /// Creates a [KbdInlineNode].
  const KbdInlineNode({
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _frozen = false;

  const KbdInlineNode._frozen({
    required List<MarkdownInlineNode> children,
    required super.span,
  }) : _children = children,
       _frozen = true;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Inline contents of the `<kbd>` tag.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  KbdInlineNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return KbdInlineNode._frozen(
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KbdInlineNode &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(span, Object.hashAll(_children));
}

/// Abbreviation inline node (`<abbr title="...">`).
final class AbbrInlineNode extends MarkdownInlineNode {
  /// Creates an [AbbrInlineNode].
  const AbbrInlineNode({
    required this.title,
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _typed = null,
       _frozen = false;

  const AbbrInlineNode._frozen({
    required this.title,
    required List<MarkdownInlineNode> children,
    required super.span,
    String? typed,
  }) : _children = children,
       _typed = typed,
       _frozen = true;

  /// Expanded abbreviation definition title.
  final String title;

  /// What the abbreviation stood for as typed ([typedInlineTextOf]).
  final String? _typed;

  final List<MarkdownInlineNode> _children;
  final bool _frozen;

  /// Visible abbreviation text nodes.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  AbbrInlineNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return AbbrInlineNode._frozen(
      title: title,
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      span: span.shift(offsetDelta, lineDelta),
      typed: _typed,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AbbrInlineNode &&
          title == other.title &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(title, span, Object.hashAll(_children));
}

/// Inline anchor target node (`<a id="..."></a>`, `<a name="...">...</a>`).
final class AnchorInlineNode extends MarkdownInlineNode {
  /// Creates an [AnchorInlineNode].
  const AnchorInlineNode(
    this.id, {
    this.name,
    List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
    super.span,
    // ignore: prefer_initializing_formals
  }) : _children = children,
       _hasExplicitId = true,
       _idOnTag = false,
       _frozen = false;

  const AnchorInlineNode._frozen({
    required this.id,
    required this.name,
    required List<MarkdownInlineNode> children,
    required bool hasExplicitId,
    required super.span,
    bool idOnTag = false,
  }) : _children = children,
       _hasExplicitId = hasExplicitId,
       _idOnTag = idOnTag,
       _frozen = true;

  /// Anchor identifier string.
  final String id;

  /// Optional HTML `name` anchor attribute when present alongside or instead
  /// of `id` (`<a name="...">` or `<a id="..." name="...">`).
  final String? name;

  final List<MarkdownInlineNode> _children;
  final bool _hasExplicitId;

  /// Whether this anchor stands for the `id` on the raw start tag after it
  /// ([anchorIdOnTag]), which the HTML export writes in its place.
  final bool _idOnTag;
  final bool _frozen;

  /// Inline child nodes wrapped inside `<a name="...">...</a>` or
  /// `<a id="...">...</a>`.
  List<MarkdownInlineNode> get children =>
      _frozen ? _children : _asUnmodifiableListView(_children);

  @override
  String toPlainText() => _inlinesToPlainText(_children);

  @override
  AnchorInlineNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return AnchorInlineNode._frozen(
      id: id,
      name: name,
      children: _shiftInlines(_children, offsetDelta, lineDelta),
      hasExplicitId: _hasExplicitId,
      span: span.shift(offsetDelta, lineDelta),
      idOnTag: _idOnTag,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AnchorInlineNode &&
          id == other.id &&
          name == other.name &&
          _hasExplicitId == other._hasExplicitId &&
          _idOnTag == other._idOnTag &&
          span == other.span &&
          _listEquals(_children, other._children);

  @override
  int get hashCode => Object.hash(
    id,
    name,
    _hasExplicitId,
    _idOnTag,
    span,
    Object.hashAll(_children),
  );
}

/// Theme-aware `<picture>` element with light and dark image sources.
final class PictureInlineNode extends MarkdownInlineNode {
  /// Creates a [PictureInlineNode].
  const PictureInlineNode({
    required this.lightSource,
    required this.darkSource,
    required this.alt,
    this.lightSourceSet = '',
    this.title,
    this.width,
    this.height,
    this.widthText,
    this.heightText,
    this.align,
    super.span,
  });

  /// Light-mode fallback image URL.
  final String lightSource;

  /// Dark-mode image source URL (`prefers-color-scheme: dark`).
  final String darkSource;

  /// Alternate text description.
  final String alt;

  /// Sanitized light-mode `srcset` (`prefers-color-scheme: light`), or empty
  /// when no light `<source>` element is present.
  final String lightSourceSet;

  /// Optional title from the fallback `<img>` element.
  final String? title;

  /// Optional positive pixel width from the fallback `<img>` element.
  final int? width;

  /// Optional positive pixel height from the fallback `<img>` element.
  final int? height;

  /// Raw HTML `width` attribute text from the fallback `<img>` element.
  final String? widthText;

  /// Raw HTML `height` attribute text from the fallback `<img>` element.
  final String? heightText;

  /// The HTML `align` attribute of the fallback `<img>` element, exactly as
  /// written, or `null` when it has none (`''` for `align=""`).
  ///
  /// Filled only under `MarkdownOptions.resolveHtml`, with its character
  /// references decoded, each control character GitHub writes as another
  /// character written as GitHub writes it (a carriage return as a line
  /// feed, the others as U+FFFD), and no trimming or case change. The
  /// picture's placement reads it through `htmlImgAlignOf`, which names one
  /// of the eleven HTML values, `baseline`, `bottom`, `top`, `texttop`,
  /// `absbottom`, `middle`, `center`, `absmiddle`, `abscenter`, `left` and
  /// `right`, matched without regard to ASCII case; any other value places
  /// the picture as no value does.
  final String? align;

  @override
  String toPlainText() => alt;

  @override
  PictureInlineNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return PictureInlineNode(
      lightSource: lightSource,
      darkSource: darkSource,
      alt: alt,
      lightSourceSet: lightSourceSet,
      title: title,
      width: width,
      height: height,
      widthText: widthText,
      heightText: heightText,
      align: align,
      span: span.shift(offsetDelta, lineDelta),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PictureInlineNode &&
          lightSource == other.lightSource &&
          darkSource == other.darkSource &&
          alt == other.alt &&
          lightSourceSet == other.lightSourceSet &&
          title == other.title &&
          width == other.width &&
          height == other.height &&
          widthText == other.widthText &&
          heightText == other.heightText &&
          align == other.align &&
          span == other.span;

  @override
  int get hashCode => Object.hash(
    lightSource,
    darkSource,
    alt,
    lightSourceSet,
    title,
    width,
    height,
    widthText,
    heightText,
    align,
    span,
  );
}

/// Inline line-break element (`<br />`).
final class InlineBreakNode extends MarkdownInlineNode {
  /// Creates an [InlineBreakNode].
  const InlineBreakNode({super.span});

  @override
  String toPlainText() => '\n';

  @override
  InlineBreakNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return InlineBreakNode(span: span.shift(offsetDelta, lineDelta));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is InlineBreakNode && span == other.span;

  @override
  int get hashCode => span.hashCode;
}

/// Raw inline HTML tag, comment, declaration, or processing instruction.
final class RawHtmlInlineNode extends MarkdownInlineNode {
  /// Creates a [RawHtmlInlineNode].
  const RawHtmlInlineNode(this.html, {super.span});

  /// Raw HTML token string.
  final String html;

  /// Alias for [html].
  String get literal => html;

  @override
  String toPlainText() => '';

  @override
  RawHtmlInlineNode shiftSpan(int offsetDelta, int lineDelta) {
    if (offsetDelta == 0 && lineDelta == 0) {
      return this;
    }
    return RawHtmlInlineNode(html, span: span.shift(offsetDelta, lineDelta));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RawHtmlInlineNode && html == other.html && span == other.span;

  @override
  int get hashCode => Object.hash(html, span);
}

bool _hasNonEmptyInlinePlainText(List<MarkdownInlineNode> nodes) {
  final int len = nodes.length;
  for (int i = 0; i < len; i++) {
    final MarkdownInlineNode node = nodes[i];
    switch (node) {
      case TextNode():
        if (node.text.isNotEmpty) {
          return true;
        }
      case SoftBreakNode():
      case HardBreakNode():
      case InlineBreakNode():
      case FootnoteRefNode():
        return true;
      case CodeSpanNode():
        if (node.literal.isNotEmpty) {
          return true;
        }
      case ImageNode():
        if (node.alt.isNotEmpty) {
          return true;
        }
      case MathInlineNode():
        if (node.latex.isNotEmpty) {
          return true;
        }
      case PictureInlineNode():
        if (node.alt.isNotEmpty) {
          return true;
        }
      case EmphasisNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case StrongNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case StrikethroughNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case HighlightNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case SubscriptNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case SuperscriptNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case LinkNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case KbdInlineNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case AbbrInlineNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case AnchorInlineNode():
        if (_hasNonEmptyInlinePlainText(node._children)) {
          return true;
        }
      case RawHtmlInlineNode():
        break;
    }
  }
  return false;
}

final DebugCounterSlot<DebugStepCount> _typedInlineTexts =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of typed
/// texts ([typedInlineTextOf]) recorded inside [action]. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countTypedInlineTexts<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _typedInlineTexts.run(counter, action);
  return (result, counter.count);
}

/// The text [node] stood for before emoji shortcodes and smart punctuation
/// were converted (`:rocket:`, `"`), or null when neither changed it.
///
/// A parse records it under `resolveHtml` with GitHub heading slugs, on the
/// text node the pass makes. Text the abbreviation pass then cuts into
/// several nodes is recorded whole on the first of them, the others holding
/// the empty string. A copy of the node that moves its span, and a node
/// that joins it to the text beside it, hold it too.
@pragma('vm:prefer-inline')
String? typedInlineTextOf(MarkdownInlineNode node) => switch (node) {
  TextNode() => node._typed,
  AbbrInlineNode() => node._typed,
  _ => null,
};

/// [node] recording [text] as what it stood for ([typedInlineTextOf]): a
/// copy of it, or [node] itself when it is of a kind the text passes never
/// make.
@useResult
MarkdownInlineNode withTypedInlineText(MarkdownInlineNode node, String text) {
  assert(() {
    _typedInlineTexts.current?.count++;
    return true;
  }());
  return switch (node) {
    TextNode() => TextNode._typed(node.text, text, span: node.span),
    AbbrInlineNode() => AbbrInlineNode._frozen(
      title: node.title,
      children: node.children,
      span: node.span,
      typed: text,
    ),
    _ => node,
  };
}

/// The text node reading [text] over [span] that joins the text nodes of
/// [nodes] from [start] to [end], holding what they stood for
/// ([typedInlineTextOf]) when one of them records it.
TextNode joinTextNodes(
  List<MarkdownInlineNode> nodes,
  int start,
  int end,
  String text,
  SourceSpan span,
) {
  bool any = false;
  for (int i = start; i < end && !any; i++) {
    any = (nodes[i] as TextNode)._typed != null;
  }
  if (!any) {
    return TextNode(text, span: span);
  }
  final StringBuffer out = StringBuffer();
  for (int i = start; i < end; i++) {
    final TextNode node = nodes[i] as TextNode;
    out.write(node._typed ?? node.text);
  }
  return TextNode._typed(text, out.toString(), span: span);
}

/// The text GitHub's heading slug reads from [nodes], a heading's inlines:
/// their plain text with images and pictures contributing nothing, as an
/// `img` holds no text in the element GitHub reads the slug from.
///
/// [MarkdownSlugStyle.github] slugs a heading from this text; a caller that
/// has the inlines from before the emoji pass passes those, so a shortcode
/// such as `:rocket:` contributes its name.
String githubHeadingSlugTextOf(List<MarkdownInlineNode> nodes) {
  final StringBuffer out = StringBuffer();
  writeGithubHeadingSlugInlines(out, nodes);
  return out.toString();
}

/// Appends the text GitHub's heading slug reads from [nodes] to [out] (see
/// [githubHeadingSlugTextOf]).
void writeGithubHeadingSlugInlines(
  StringBuffer out,
  List<MarkdownInlineNode> nodes,
) {
  for (int i = 0; i < nodes.length; i++) {
    writeGithubHeadingSlugInline(out, nodes[i]);
  }
}

/// Appends the text GitHub's heading slug reads from [node] to [out]: text
/// whose shortcodes and smart punctuation were converted contributes what
/// was typed ([typedInlineTextOf]).
void writeGithubHeadingSlugInline(StringBuffer out, MarkdownInlineNode node) {
  switch (node) {
    case ImageNode():
    case PictureInlineNode():
      break;
    case EmphasisNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case StrongNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case StrikethroughNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case HighlightNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case SubscriptNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case SuperscriptNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case LinkNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case KbdInlineNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case AbbrInlineNode():
      final String? typed = typedInlineTextOf(node);
      if (typed != null) {
        out.write(typed);
      } else {
        writeGithubHeadingSlugInlines(out, node._children);
      }
    case AnchorInlineNode():
      writeGithubHeadingSlugInlines(out, node._children);
    case TextNode():
      out.write(typedInlineTextOf(node) ?? node.text);
    case SoftBreakNode() ||
        HardBreakNode() ||
        InlineBreakNode() ||
        CodeSpanNode() ||
        MathInlineNode() ||
        FootnoteRefNode() ||
        RawHtmlInlineNode():
      out.write(node.toPlainText());
  }
}

void _writeInlinesPlainText(StringBuffer out, List<MarkdownInlineNode> nodes) {
  final int len = nodes.length;
  for (int i = 0; i < len; i++) {
    final MarkdownInlineNode node = nodes[i];
    switch (node) {
      case TextNode():
        out.write(node.text);
      case SoftBreakNode():
      case HardBreakNode():
      case InlineBreakNode():
        out.write('\n');
      case CodeSpanNode():
        out.write(node.literal);
      case EmphasisNode():
        _writeInlinesPlainText(out, node._children);
      case StrongNode():
        _writeInlinesPlainText(out, node._children);
      case StrikethroughNode():
        _writeInlinesPlainText(out, node._children);
      case HighlightNode():
        _writeInlinesPlainText(out, node._children);
      case SubscriptNode():
        _writeInlinesPlainText(out, node._children);
      case SuperscriptNode():
        _writeInlinesPlainText(out, node._children);
      case LinkNode():
        _writeInlinesPlainText(out, node._children);
      case ImageNode():
        out.write(node.alt);
      case MathInlineNode():
        out.write(node.latex);
      case FootnoteRefNode():
        out
          ..write('[')
          ..write(node.index)
          ..write(']');
      case KbdInlineNode():
        _writeInlinesPlainText(out, node._children);
      case AbbrInlineNode():
        _writeInlinesPlainText(out, node._children);
      case PictureInlineNode():
        out.write(node.alt);
      case AnchorInlineNode():
        _writeInlinesPlainText(out, node._children);
      case RawHtmlInlineNode():
        break;
    }
  }
}

String _inlinesToPlainText(List<MarkdownInlineNode> nodes) {
  final int len = nodes.length;
  if (len == 0) {
    return '';
  }
  if (len == 1) {
    return nodes[0].toPlainText();
  }
  final StringBuffer out = StringBuffer();
  _writeInlinesPlainText(out, nodes);
  return out.toString();
}

/// Writes [block], a table whose captions or cells hold blocks or whose
/// cells span rows, to [out] when it has text, as
/// [_writeBlockPlainTextIfNonEmpty] does.
bool _writeHtmlTablePlainTextIfNonEmpty(
  StringBuffer out,
  TableNode block, {
  required bool hasWritten,
  required String separator,
}) {
  final List<List<MarkdownBlockNode>> captions = block._captions;
  final List<TableCellNode> headers = block._headers;
  final List<List<TableCellNode>> rows = block._rows;
  bool hasCaptionText = false;
  for (int c = 0; c < captions.length; c++) {
    if (_blocksToPlainText(captions[c]).isNotEmpty) {
      hasCaptionText = true;
      break;
    }
  }
  bool cellHasText(TableCellNode cell) {
    final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
    if (cell._children.isEmpty && cellBlocks.isNotEmpty) {
      return _blocksToPlainText(cellBlocks).isNotEmpty;
    }
    return _hasNonEmptyInlinePlainText(cell._children);
  }

  void writeCell(TableCellNode cell) {
    final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
    if (cell._children.isEmpty && cellBlocks.isNotEmpty) {
      out.write(_blocksToPlainText(cellBlocks));
    } else {
      _writeInlinesPlainText(out, cell._children);
    }
  }

  if (tableHasRowspan(block)) {
    final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(block);
    final List<List<HtmlTablePlacedCell<TableCellNode>>> gridRows = grid.rows;
    bool gridRowHasText(List<HtmlTablePlacedCell<TableCellNode>> row) {
      if (row.length > 1) {
        return true;
      }
      return row.length == 1 && cellHasText(row[0].cell);
    }

    final bool nonEmpty =
        hasCaptionText ||
        gridRows.length > 1 ||
        (gridRows.length == 1 && gridRowHasText(gridRows[0]));
    if (!nonEmpty) {
      return false;
    }
    if (hasWritten) {
      out.write(separator);
    }
    bool wroteAny = false;
    for (int c = 0; c < captions.length; c++) {
      final String capText = _blocksToPlainText(captions[c]);
      if (capText.isNotEmpty) {
        if (wroteAny) {
          out.write('\n');
        }
        out.write(capText);
        wroteAny = true;
      }
    }
    for (int r = 0; r < gridRows.length; r++) {
      if (wroteAny) {
        out.write('\n');
      }
      final List<HtmlTablePlacedCell<TableCellNode>> rowCells = gridRows[r];
      for (int i = 0; i < rowCells.length; i++) {
        if (i > 0) {
          out.write('\t');
        }
        writeCell(rowCells[i].cell);
      }
      wroteAny = true;
    }
    return true;
  }

  bool rowHasText(List<TableCellNode> row) {
    int activeCells = 0;
    bool hasNonEmpty = false;
    forEachActiveTableCell(row, (TableCellNode cell, int col, int span) {
      activeCells++;
      if (!hasNonEmpty && cellHasText(cell)) {
        hasNonEmpty = true;
      }
    });
    return activeCells > 1 || hasNonEmpty;
  }

  final bool nonEmpty =
      hasCaptionText ||
      (headers.isNotEmpty && (rows.isNotEmpty || rowHasText(headers))) ||
      rows.length > 1 ||
      (rows.length == 1 && rowHasText(rows[0]));
  if (!nonEmpty) {
    return false;
  }
  if (hasWritten) {
    out.write(separator);
  }
  bool wroteAny = false;
  for (int c = 0; c < captions.length; c++) {
    final String capText = _blocksToPlainText(captions[c]);
    if (capText.isNotEmpty) {
      if (wroteAny) {
        out.write('\n');
      }
      out.write(capText);
      wroteAny = true;
    }
  }
  void writeRow(List<TableCellNode> row) {
    bool first = true;
    forEachActiveTableCell(row, (TableCellNode cell, int col, int span) {
      if (!first) {
        out.write('\t');
      }
      first = false;
      writeCell(cell);
    });
  }

  if (headers.isNotEmpty) {
    if (wroteAny) {
      out.write('\n');
    }
    writeRow(headers);
    wroteAny = true;
  }
  for (int r = 0; r < rows.length; r++) {
    if (wroteAny) {
      out.write('\n');
    }
    writeRow(rows[r]);
    wroteAny = true;
  }
  return true;
}

/// Writes the header row [headers] and the body [rows] of a table whose
/// cells hold inlines only and span one row, one line per row with the
/// active cells tab-separated.
void _writeInlineTablePlainText(
  StringBuffer out,
  List<TableCellNode> headers,
  List<List<TableCellNode>> rows,
) {
  if (headers.isNotEmpty) {
    _writeInlineTableRowPlainText(out, headers);
  }
  for (int r = 0; r < rows.length; r++) {
    if (headers.isNotEmpty || r > 0) {
      out.write('\n');
    }
    _writeInlineTableRowPlainText(out, rows[r]);
  }
}

/// Writes the active cells of [row], whose cells hold inlines only, to [out]
/// tab-separated, visiting the cells [forEachActiveTableCell] visits.
void _writeInlineTableRowPlainText(StringBuffer out, List<TableCellNode> row) {
  final int length = row.length;
  int i = 0;
  while (i < length) {
    final TableCellNode cell = row[i];
    if (i > 0) {
      out.write('\t');
    }
    _writeInlinesPlainText(out, cell._children);
    final int span = cell.colspan;
    i++;
    if (span > 1) {
      i = _afterCoveredFillers(row, i, span, length);
    }
  }
}

/// Whether [row], whose cells hold inlines only, writes plain text: it has
/// more than one active cell, or its one active cell has text.
bool _inlineTableRowHasText(List<TableCellNode> row) {
  final int length = row.length;
  if (length == 0) {
    return false;
  }
  final TableCellNode first = row[0];
  final int span = first.colspan;
  final int next = span > 1 ? _afterCoveredFillers(row, 1, span, length) : 1;
  return next < length || _hasNonEmptyInlinePlainText(first._children);
}

bool _writeBlockPlainTextIfNonEmpty(
  StringBuffer out,
  MarkdownBlockNode block, {
  required bool hasWritten,
  required String separator,
}) {
  switch (block) {
    case FrontmatterNode():
      return false;
    case ParagraphNode():
      final List<MarkdownInlineNode> inlines = block._children;
      if (!_hasNonEmptyInlinePlainText(inlines)) {
        return false;
      }
      if (hasWritten) {
        out.write(separator);
      }
      _writeInlinesPlainText(out, inlines);
      return true;
    case HeadingNode():
      final List<MarkdownInlineNode> inlines = block._children;
      if (!_hasNonEmptyInlinePlainText(inlines)) {
        return false;
      }
      if (hasWritten) {
        out.write(separator);
      }
      _writeInlinesPlainText(out, inlines);
      return true;
    case CodeBlockNode():
      final String lit = block.literal;
      final int end = lit.endsWith('\n') ? lit.length - 1 : lit.length;
      if (end <= 0) {
        return false;
      }
      if (hasWritten) {
        out.write(separator);
      }
      if (end == lit.length) {
        out.write(lit);
      } else {
        out.write(lit.substring(0, end));
      }
      return true;
    case ThematicBreakNode():
      if (hasWritten) {
        out.write(separator);
      }
      out.write('---');
      return true;
    case MathBlockNode():
      if (block.latex.isEmpty) {
        return false;
      }
      if (hasWritten) {
        out.write(separator);
      }
      out.write(block.latex);
      return true;
    case TableNode():
      if (tableHoldsBlocks(block) || tableHasRowspan(block)) {
        return _writeHtmlTablePlainTextIfNonEmpty(
          out,
          block,
          hasWritten: hasWritten,
          separator: separator,
        );
      }
      final List<TableCellNode> headers = block._headers;
      final List<List<TableCellNode>> rows = block._rows;
      final bool nonEmpty =
          (headers.isNotEmpty &&
              (rows.isNotEmpty || _inlineTableRowHasText(headers))) ||
          rows.length > 1 ||
          (rows.length == 1 && _inlineTableRowHasText(rows[0]));
      if (!nonEmpty) {
        return false;
      }
      if (hasWritten) {
        out.write(separator);
      }
      _writeInlineTablePlainText(out, headers, rows);
      return true;
    case ListNode():
      final List<ListItemNode> items = block._items;
      final int itemLen = items.length;
      if (itemLen == 0) {
        return false;
      }
      if (itemLen == 1) {
        return _writeBlockListPlainTextIfNonEmpty(
          out,
          items[0]._children,
          hasWritten: hasWritten,
          outerSeparator: separator,
        );
      }
      if (hasWritten) {
        out.write(separator);
      }
      for (int i = 0; i < itemLen; i++) {
        if (i > 0) {
          out.write('\n');
        }
        _writeBlockListPlainText(out, items[i]._children);
      }
      return true;
    case BlockQuoteNode():
      return _writeBlockListPlainTextIfNonEmpty(
        out,
        block._children,
        hasWritten: hasWritten,
        outerSeparator: separator,
      );
    case AlignedBlockNode():
      return _writeBlockListPlainTextIfNonEmpty(
        out,
        block._children,
        hasWritten: hasWritten,
        outerSeparator: separator,
      );
    case ListItemNode():
    case AlertNode():
    case HtmlBlockNode():
    case DetailsBlockNode():
    case FigureBlockNode():
    case DefinitionListNode():
    case FootnoteDefinitionNode():
    case FootnoteSectionNode():
      final String text = block.toPlainText();
      if (text.isEmpty) {
        return false;
      }
      if (hasWritten) {
        out.write(separator);
      }
      out.write(text);
      return true;
  }
}

void _writeBlockListPlainText(
  StringBuffer out,
  List<MarkdownBlockNode> blocks,
) {
  bool innerWritten = false;
  for (int i = 0; i < blocks.length; i++) {
    if (_writeBlockPlainTextIfNonEmpty(
      out,
      blocks[i],
      hasWritten: innerWritten,
      separator: '\n\n',
    )) {
      innerWritten = true;
    }
  }
}

bool _writeBlockListPlainTextIfNonEmpty(
  StringBuffer out,
  List<MarkdownBlockNode> blocks, {
  required bool hasWritten,
  required String outerSeparator,
}) {
  bool innerWritten = false;
  for (int i = 0; i < blocks.length; i++) {
    if (_writeBlockPlainTextIfNonEmpty(
      out,
      blocks[i],
      hasWritten: innerWritten ? true : hasWritten,
      separator: innerWritten ? '\n\n' : outerSeparator,
    )) {
      innerWritten = true;
    }
  }
  return innerWritten;
}

/// Package-internal single-buffer plain-text serializer for [blocks].
String blocksToPlainText(List<MarkdownBlockNode> blocks) =>
    _blocksToPlainText(blocks);

String _blocksToPlainText(List<MarkdownBlockNode> blocks) {
  final int len = blocks.length;
  if (len == 0) {
    return '';
  }
  if (len == 1) {
    return blocks[0].toPlainText();
  }
  final StringBuffer out = StringBuffer();
  _writeBlockListPlainText(out, blocks);
  return out.toString();
}

/// [inlines], the inline content a moved block, cell or definition term was
/// parsed with, as the list it hands out where it now is. The list keeps the
/// nodes the document stream feeds for the content ([freezeFedInlines]),
/// so a node rebuilt over it feeds what the moved one does.
List<MarkdownInlineNode> _movedInlines(
  List<MarkdownInlineNode> inlines,
  int offsetDelta,
  int lineDelta,
) {
  final List<MarkdownInlineNode> moved = _shiftInlines(
    inlines,
    offsetDelta,
    lineDelta,
  );
  final List<MarkdownInlineNode> feed = foldFeedInlinesOf(inlines);
  return identical(feed, inlines)
      ? freezeFreshList(moved)
      : freezeFedInlines(moved, _shiftInlines(feed, offsetDelta, lineDelta));
}

List<MarkdownInlineNode> _shiftInlines(
  List<MarkdownInlineNode> nodes,
  int offsetDelta,
  int lineDelta,
) {
  final int len = nodes.length;
  if (len == 0) {
    return emptyFrozenInlineList;
  }
  return UnmodifiableListView<MarkdownInlineNode>(
    List<MarkdownInlineNode>.generate(
      len,
      (int i) => nodes[i].shiftSpan(offsetDelta, lineDelta),
      growable: false,
    ),
  );
}

List<MarkdownBlockNode> _shiftBlocks(
  List<MarkdownBlockNode> blocks,
  int offsetDelta,
  int lineDelta,
) {
  final int len = blocks.length;
  if (len == 0) {
    return emptyFrozenBlockList;
  }
  _countShiftedChildList();
  return UnmodifiableListView<MarkdownBlockNode>(
    List<MarkdownBlockNode>.generate(
      len,
      (int i) => blocks[i].shiftSpan(offsetDelta, lineDelta),
      growable: false,
    ),
  );
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _nestedCellListEquals(
  List<List<TableCellNode>> a,
  List<List<TableCellNode>> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_listEquals(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _nestedBlockListEquals(
  List<List<MarkdownBlockNode>> a,
  List<List<MarkdownBlockNode>> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_listEquals(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _deepMapEquals(Map<Object?, Object?> a, Map<Object?, Object?> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (final MapEntry<Object?, Object?> entry in a.entries) {
    if (!b.containsKey(entry.key) ||
        !_deepValueEquals(entry.value, b[entry.key])) {
      return false;
    }
  }
  return true;
}

bool _deepValueEquals(Object? a, Object? b) {
  if (a is List<Object?> && b is List<Object?>) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!_deepValueEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  if (a is Map<Object?, Object?> && b is Map<Object?, Object?>) {
    return _deepMapEquals(a, b);
  }
  return a == b;
}

int _deepMapHash(Map<Object?, Object?> map) {
  return Object.hashAllUnordered(
    map.entries.map(
      (MapEntry<Object?, Object?> e) =>
          Object.hash(e.key, _deepValueHash(e.value)),
    ),
  );
}

int _deepValueHash(Object? value) {
  if (value is List<Object?>) {
    return Object.hashAll(value.map(_deepValueHash));
  }
  if (value is Map<Object?, Object?>) {
    return _deepMapHash(value);
  }
  return value.hashCode;
}

/// Package-internal helper constructing a [LinkNode] whose destination was
/// blocked by URL policy so HTML export omits `href`.
LinkNode createBlockedLinkNode({
  String? title,
  List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
  bool isAutolink = false,
  required String? anchorId,
  required String? anchorName,
  SourceSpan span = SourceSpan.zero,
  bool frozen = false,
}) => LinkNode._blocked(
  title: title,
  children: children,
  isAutolink: isAutolink,
  anchorId: anchorId,
  anchorName: anchorName,
  span: span,
  frozen: frozen,
);

/// Package-internal helper constructing an [ImageNode] whose destination was
/// blocked by URL policy so HTML export omits `src`.
ImageNode createBlockedImageNode({
  required String alt,
  String? title,
  int? width,
  int? height,
  required String? widthText,
  required String? heightText,
  required String? align,
  List<MarkdownInlineNode> children = const <MarkdownInlineNode>[],
  SourceSpan span = SourceSpan.zero,
  bool frozen = false,
}) => ImageNode._blocked(
  alt: alt,
  title: title,
  width: width,
  height: height,
  widthText: widthText,
  heightText: heightText,
  align: align,
  children: children,
  span: span,
  frozen: frozen,
);

/// Package-internal constructors creating AST nodes backed by already-frozen
/// lists so getters return O(1) without wrapping in [UnmodifiableListView].
FrontmatterNode createFrozenFrontmatterNode({
  required String blockId,
  required MarkdownFrontmatter frontmatter,
  required SourceSpan span,
  Object? contentIdentity,
}) => FrontmatterNode._frozen(
  blockId: blockId,
  frontmatter: frontmatter,
  span: span,
  contentIdentity: contentIdentity,
);

ParagraphNode createFrozenParagraphNode({
  required String blockId,
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
  Object? contentIdentity,
  HtmlRunAttachment? runAttachment,
}) => ParagraphNode._frozen(
  blockId: blockId,
  children: children,
  span: span,
  contentIdentity: contentIdentity,
  blockFacts: _factsOfAttachment(runAttachment),
);

/// Package-internal helper creating an anonymous-box [ParagraphNode] for a
/// bare inline run inside an HTML container.
ParagraphNode createAnonymousParagraphNode({
  required String blockId,
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
  Object? contentIdentity,
}) => ParagraphNode._frozen(
  blockId: blockId,
  children: children,
  span: span,
  kind: _paragraphKindAnonymous,
  contentIdentity: contentIdentity,
);

/// Package-internal helper creating an empty `<p></p>` [ParagraphNode].
ParagraphNode createEmptyParagraphNode({
  required String blockId,
  required SourceSpan span,
  Object? contentIdentity,
  HtmlRunAttachment? runAttachment,
}) => ParagraphNode._frozen(
  blockId: blockId,
  children: emptyFrozenInlineList,
  span: span,
  kind: _paragraphKindEmpty,
  contentIdentity: contentIdentity,
  blockFacts: _factsOfAttachment(runAttachment),
);

/// Package-internal helper copying [source] while preserving its paragraph
/// kind (plain, anonymous, or empty).
ParagraphNode rebindFrozenParagraphNode(
  ParagraphNode source, {
  String? blockId,
  List<MarkdownInlineNode>? children,
  SourceSpan? span,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  if (children == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return ParagraphNode._shifted(
      blockId: resolvedId,
      children: source._children,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      flags: source._flags,
      contentIdentity: contentIdentity,
    );
  }
  return ParagraphNode._frozen(
    blockId: resolvedId,
    children: children ?? source.children,
    span: resolvedSpan,
    kind: source._kindCode,
    contentIdentity: contentIdentity,
  );
}

/// Package-internal predicate returning whether [node] is an anonymous block
/// box paragraph created from a bare inline run.
bool isAnonymousParagraph(ParagraphNode node) =>
    node._kindCode == _paragraphKindAnonymous;

/// Package-internal predicate returning whether [node] is an explicit empty
/// `<p></p>` paragraph.
bool isEmptyParagraphNode(ParagraphNode node) =>
    node._kindCode == _paragraphKindEmpty;

/// A frozen heading. [slugText], when given, is the text its slug reads in
/// place of [text]: [slugBatch] registers it, and the heading holds it
/// ([headingSlugTextOf]) for every later slug walk. [outlineText],
/// when given, is the readable whole-element label its outline item reads.
HeadingNode createFrozenHeadingNode({
  required String blockId,
  required int level,
  required String text,
  String? slugText,
  String? outlineText,
  String? slug,
  HeadingSlugBatch? slugBatch,
  String? explicitId,
  required List<MarkdownInlineNode> children,
  required bool isSetext,
  required SourceSpan span,
  Object? contentIdentity,
  HtmlRunAttachment? runAttachment,
}) {
  // Texts that [contentIdentity] does not hold are content of a new identity.
  final Object? identity =
      contentIdentity is HeadingNode &&
          (slugText != null || outlineText != null) &&
          (headingSlugTextOf(contentIdentity) != slugText ||
              headingOutlineTextOf(contentIdentity) != outlineText)
      ? null
      : contentIdentity;
  final bool holdsTexts =
      identity == null && (slugText != null || outlineText != null);
  return HeadingNode._frozen(
    blockId: blockId,
    level: level,
    text: text,
    slug: slug,
    lazySlug: slugBatch?._register(slugText ?? text),
    explicitId: explicitId,
    children: children,
    isSetext: isSetext,
    span: span,
    contentIdentity: identity,
    blockFacts: holdsTexts
        ? _BlockFacts(
            slugText: slugText,
            outlineText: outlineText,
            attachment: runAttachment,
          )
        : _factsOfAttachment(runAttachment),
  );
}

/// Package-internal helper copying [node] while preserving its `_slug` and
/// `_lazySlug` without triggering [HeadingSlugBatch.resolveAll].
HeadingNode rebindFrozenHeadingNode(
  HeadingNode node, {
  String? blockId,
  List<MarkdownInlineNode>? children,
  SourceSpan? span,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? node.blockId;
  final SourceSpan resolvedSpan = span ?? node.span;
  if (children == null &&
      (node._childOffsetDelta != 0 || node._childLineDelta != 0)) {
    return HeadingNode._shifted(
      blockId: resolvedId,
      level: node.level,
      text: node.text,
      slug: node._slug,
      lazySlug: node._lazySlug,
      explicitId: node.explicitId,
      children: node._children,
      isSetext: node.isSetext,
      span: resolvedSpan,
      childOffsetDelta: node._childOffsetDelta,
      childLineDelta: node._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return HeadingNode._frozen(
    blockId: resolvedId,
    level: node.level,
    text: node.text,
    slug: node._slug,
    lazySlug: node._lazySlug,
    explicitId: node.explicitId,
    children: children ?? node.children,
    isSetext: node.isSetext,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

CodeBlockNode createFrozenCodeBlockNode({
  required String blockId,
  required String literal,
  String info = '',
  String? language,
  bool isFenced = false,
  bool isFenceClosed = true,
  int codeUnitOffset = 0,
  bool barePre = false,
  required SourceSpan span,
  Object? contentIdentity,
}) => CodeBlockNode._frozen(
  blockId: blockId,
  literal: literal,
  info: info,
  language: language,
  isFenced: isFenced,
  isFenceClosed: isFenceClosed,
  codeUnitOffset: codeUnitOffset,
  barePre: barePre,
  span: span,
  contentIdentity: contentIdentity,
);

ThematicBreakNode createFrozenThematicBreakNode({
  required String blockId,
  required SourceSpan span,
  Object? contentIdentity,
}) => ThematicBreakNode._frozen(
  blockId: blockId,
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal helper constructing a frozen [HtmlBlockNode] whose
/// [literalMap] maps its literal's positions to source offsets
/// ([htmlBlockLiteralMapOf]).
HtmlBlockNode createFrozenHtmlBlockNode({
  required String blockId,
  required String literal,
  int blockType = 6,
  required SourceSpan span,
  required Int32List? literalMap,
  Object? contentIdentity,
  MarkdownOptions? options,
  HtmlFragmentSource? preResolved,
}) => HtmlBlockNode._frozen(
  blockId: blockId,
  literal: literal,
  blockType: blockType,
  span: span,
  literalMap: literalMap,
  contentIdentity: contentIdentity,
  options: options,
  preResolved: preResolved,
);

/// Package-internal helper constructing a frozen or shifted [HtmlBlockNode]
/// preserving any pre-resolved child span deltas; [literalMap] is as for
/// [createFrozenHtmlBlockNode].
HtmlBlockNode createShiftedHtmlBlockNode({
  required String blockId,
  required String literal,
  int blockType = 6,
  required SourceSpan span,
  required Int32List? literalMap,
  Object? contentIdentity,
  MarkdownOptions? options,
  HtmlFragmentSource? preResolved,
  required int childOffsetDelta,
  required int childLineDelta,
}) {
  if (childOffsetDelta == 0 && childLineDelta == 0) {
    return HtmlBlockNode._frozen(
      blockId: blockId,
      literal: literal,
      blockType: blockType,
      span: span,
      literalMap: literalMap,
      contentIdentity: contentIdentity,
      options: options,
      preResolved: preResolved,
    );
  }
  return HtmlBlockNode._shifted(
    blockId: blockId,
    literal: literal,
    blockType: blockType,
    span: span,
    literalMap: literalMap,
    childOffsetDelta: childOffsetDelta,
    childLineDelta: childLineDelta,
    contentIdentity: contentIdentity,
    options: options,
    preResolved: preResolved,
  );
}

/// Package-internal helper copying every field of [node] (its literal, block
/// type, span, literal map, parse options, attached fragment and that
/// fragment's child span deltas) into a new node, replacing only the ones its
/// caller names: [blockId], [span] with [childOffsetDelta] and
/// [childLineDelta] for a shift, and the attached fragment [preResolved].
/// [contentIdentity] is the new node's, as [createShiftedHtmlBlockNode] takes
/// it.
HtmlBlockNode rebindFrozenHtmlBlock(
  HtmlBlockNode node, {
  String? blockId,
  SourceSpan? span,
  int? childOffsetDelta,
  int? childLineDelta,
  HtmlFragmentSource? preResolved,
  required Object? contentIdentity,
}) => createShiftedHtmlBlockNode(
  blockId: blockId ?? node.blockId,
  literal: node.literal,
  blockType: node.blockType,
  span: span ?? node.span,
  literalMap: node._literalMap,
  contentIdentity: contentIdentity,
  options: node._options,
  preResolved: preResolved ?? node._fragmentSource,
  childOffsetDelta: childOffsetDelta ?? node._childOffsetDelta,
  childLineDelta: childLineDelta ?? node._childLineDelta,
);

MathBlockNode createFrozenMathBlockNode({
  required String blockId,
  required String latex,
  bool fenced = false,
  required SourceSpan span,
  Object? contentIdentity,
}) => MathBlockNode._frozen(
  blockId: blockId,
  latex: latex,
  fenced: fenced,
  span: span,
  contentIdentity: contentIdentity,
);

BlockQuoteNode createFrozenBlockQuoteNode({
  required String blockId,
  required List<MarkdownBlockNode> children,
  required SourceSpan span,
  Object? contentIdentity,
}) => BlockQuoteNode._frozen(
  blockId: blockId,
  children: children,
  span: span,
  contentIdentity: contentIdentity,
);

AlertNode createFrozenAlertNode({
  required String blockId,
  required AlertKind kind,
  required String title,
  required List<MarkdownBlockNode> children,
  required SourceSpan span,
  Object? contentIdentity,
}) => AlertNode._frozen(
  blockId: blockId,
  kind: kind,
  title: title,
  children: children,
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal: builds a frozen [ListNode] over [items], which
/// [omittedItemCount] items past `MarkdownBudgets.maxHtmlListItems` follow.
///
/// A list rebuilt from another goes through [rebindFrozenListNode], which
/// keeps the source's count.
ListNode createFrozenListNode({
  required String blockId,
  required bool ordered,
  required int start,
  required bool tight,
  required String delimiter,
  required List<ListItemNode> items,
  required SourceSpan span,
  int omittedItemCount = 0,
  Object? contentIdentity,
}) => ListNode._frozen(
  blockId: blockId,
  state: _listState(
    ordered: ordered,
    tight: tight,
    omittedItemCount: omittedItemCount,
  ),
  start: start,
  delimiter: delimiter,
  items: items,
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt list keeps its marker, tightness and omitted item
/// count.
///
/// Without [items], a shifted [source] stays shifted; with them, the copy is
/// frozen over [items]. A null [contentIdentity] gives the copy its own
/// identity.
ListNode rebindFrozenListNode(
  ListNode source, {
  String? blockId,
  List<ListItemNode>? items,
  SourceSpan? span,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  if (items == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return ListNode._shifted(
      blockId: resolvedId,
      state: source._state,
      start: source.start,
      delimiter: source.delimiter,
      items: source._items,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return ListNode._frozen(
    blockId: resolvedId,
    state: source._state,
    start: source.start,
    delimiter: source.delimiter,
    items: items ?? source.items,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

const Object _unsetListItemTight = Object();

ListItemNode createFrozenListItemNode({
  required String blockId,
  required bool? taskState,
  required List<MarkdownBlockNode> children,
  required SourceSpan span,
  required HtmlDirection direction,
  bool? tight,
  Object? contentIdentity,
}) => ListItemNode._frozen(
  blockId: blockId,
  state: _listItemStateOf(taskState, direction, tight),
  children: children,
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt item keeps its task state, tightness, and direction.
///
/// Pass [tight] (`true`, `false`, or `null`) to override the item's per-item
/// tightness; omit it to keep [source]'s tightness. With [children] not given,
/// a shifted [source] stays shifted; otherwise the copy is frozen and reads
/// the children it is not given through [source]'s getter. A null
/// [contentIdentity] gives the copy its own identity.
ListItemNode rebindFrozenListItem(
  ListItemNode source, {
  List<MarkdownBlockNode>? children,
  String? blockId,
  SourceSpan? span,
  Object? tight = _unsetListItemTight,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  final int resolvedState;
  if (identical(tight, _unsetListItemTight)) {
    resolvedState = source._state;
  } else {
    assert(tight is bool?, 'tight must be bool or null');
    final bool? nextTight = tight as bool?;
    resolvedState =
        (source._state & ~_listItemTightMask) |
        (_listItemTightCodeOf(nextTight) << _listItemTightShift);
  }
  if (children == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return ListItemNode._shifted(
      blockId: resolvedId,
      state: resolvedState,
      children: source._children,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return ListItemNode._frozen(
    blockId: resolvedId,
    state: resolvedState & ~_listItemFrozenBit,
    children: children ?? source.children,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

TableCellNode createFrozenTableCellNode({
  required List<MarkdownInlineNode> children,
  required TableAlignment alignment,
  required SourceSpan span,
  int colspan = 1,
  int rowspan = 1,
  bool isHtmlHeaderCell = false,
}) => TableCellNode._frozen(
  children: children,
  alignment: alignment,
  span: span,
  colspan: colspan,
  rowspan: rowspan,
  isHtmlHeaderCell: isHtmlHeaderCell,
);

/// Package-internal factory creating a frozen [TableCellNode] of an HTML
/// `th` or `td` with optional block children and the cell's own [direction]
/// (its `dir`), backed by the HTML cell class when [blocks] is non-empty or
/// [direction] is not [HtmlDirection.none], and by the plain cell otherwise.
@internal
TableCellNode createHtmlTableCellNode({
  required List<MarkdownInlineNode> children,
  required List<MarkdownBlockNode> blocks,
  required TableAlignment alignment,
  required SourceSpan span,
  required HtmlDirection direction,
  int colspan = 1,
  int rowspan = 1,
  bool isHtmlHeaderCell = false,
}) {
  if (blocks.isEmpty && direction == HtmlDirection.none) {
    return TableCellNode._frozen(
      children: children,
      alignment: alignment,
      span: span,
      colspan: colspan,
      rowspan: rowspan,
      isHtmlHeaderCell: isHtmlHeaderCell,
    );
  }
  return _HtmlTableCellNode._frozen(
    children: children,
    blocks: blocks,
    alignment: alignment,
    span: span,
    directionCode: direction.index,
    colspan: colspan,
    rowspan: rowspan,
    isHtmlHeaderCell: isHtmlHeaderCell,
  );
}

/// Package-internal helper copying [source] while preserving its HTML header
/// flag, `colspan`, `rowspan`, block children and direction.
TableCellNode rebindFrozenTableCell(
  TableCellNode source, {
  List<MarkdownInlineNode>? children,
  List<MarkdownBlockNode>? blocks,
  TableAlignment? alignment,
  int? colspan,
  int? rowspan,
  bool? isHtmlHeaderCell,
  SourceSpan? span,
}) {
  final TableAlignment resolvedAlignment = alignment ?? source.alignment;
  final int resolvedColspan = colspan ?? source.colspan;
  final int resolvedRowspan = rowspan ?? source.rowspan;
  final bool resolvedHeader = isHtmlHeaderCell ?? source._isHtmlHeaderCell;
  final SourceSpan resolvedSpan = span ?? source.span;
  final int directionCode = source._directionCode;
  if (children == null &&
      blocks == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    if (source is _HtmlTableCellNode) {
      return _HtmlTableCellNode._shifted(
        children: source._children,
        blocks: source._blocks,
        alignment: resolvedAlignment,
        span: resolvedSpan,
        childOffsetDelta: source._childOffsetDelta,
        childLineDelta: source._childLineDelta,
        directionCode: directionCode,
        colspan: resolvedColspan,
        rowspan: resolvedRowspan,
        isHtmlHeaderCell: resolvedHeader,
      );
    }
    return TableCellNode._shifted(
      children: source._children,
      alignment: resolvedAlignment,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      colspan: resolvedColspan,
      rowspan: resolvedRowspan,
      isHtmlHeaderCell: resolvedHeader,
    );
  }
  final List<MarkdownInlineNode> resolvedChildren = children ?? source.children;
  final List<MarkdownBlockNode> resolvedBlocks = blocks ?? source.blocks;
  if (resolvedBlocks.isNotEmpty || directionCode != 0) {
    return _HtmlTableCellNode._frozen(
      children: resolvedChildren,
      blocks: resolvedBlocks,
      alignment: resolvedAlignment,
      span: resolvedSpan,
      directionCode: directionCode,
      colspan: resolvedColspan,
      rowspan: resolvedRowspan,
      isHtmlHeaderCell: resolvedHeader,
    );
  }
  return TableCellNode._frozen(
    children: resolvedChildren,
    alignment: resolvedAlignment,
    span: resolvedSpan,
    colspan: resolvedColspan,
    rowspan: resolvedRowspan,
    isHtmlHeaderCell: resolvedHeader,
  );
}

/// Package-internal: builds a frozen [TableNode] that records
/// [hasRowSpans] and [holdsBlocks] as its row-span and block facts.
///
/// A Markdown table passes neither: its cells span one row and hold inlines
/// only. The HTML converter passes what its placement found.
TableNode createFrozenTableNode({
  required String blockId,
  required List<TableAlignment> alignments,
  required List<TableCellNode> headers,
  required List<List<TableCellNode>> rows,
  List<List<MarkdownBlockNode>> captions = const <List<MarkdownBlockNode>>[],
  required SourceSpan span,
  int omittedRowCount = 0,
  int omittedColumnCount = 0,
  Object? contentIdentity,
  bool hasRowSpans = false,
  bool holdsBlocks = false,
  HtmlRunAttachment? runAttachment,
}) {
  final TableNode table = TableNode._frozen(
    blockId: blockId,
    alignments: alignments,
    headers: headers,
    rows: rows,
    captions: captions,
    span: span,
    facts: _tableFacts(hasRowSpans: hasRowSpans, holdsBlocks: holdsBlocks),
    omissions: _TableOmissions.of(omittedRowCount, omittedColumnCount),
    contentIdentity: contentIdentity,
    blockFacts: _factsOfAttachment(runAttachment),
  );
  assert(_tableFactsMatchCells(table));
  return table;
}

/// The [TableNode._flags] fact bits recording [hasRowSpans] and
/// [holdsBlocks].
@pragma('vm:prefer-inline')
int _tableFacts({required bool hasRowSpans, required bool holdsBlocks}) =>
    (hasRowSpans ? _tableHasRowSpansBit : 0) |
    (holdsBlocks ? _tableHoldsBlocksBit : 0);

/// Whether [table]'s recorded facts, when it records them, equal what a
/// scan of its captions and cells finds.
bool _tableFactsMatchCells(TableNode table) {
  final int flags = table._flags;
  if ((flags & _tableFactsUnrecordedBit) != 0) {
    return true;
  }
  return ((flags & _tableHasRowSpansBit) != 0) == _cellsHaveRowSpans(table) &&
      ((flags & _tableHoldsBlocksBit) != 0) == _cellsHoldBlocks(table);
}

/// Package-internal: builds the [TableNode] of an HTML `<table>`, the one
/// creator of the HTML table class.
///
/// [rowScopes] holds the `(firstRow, rowCount, direction)` triples the
/// table's `tr`, `thead`, `tbody` and `tfoot` directions give, in tree
/// order, counting the header row first; `null` when no row carries one.
/// The node equals only another HTML table with equal fields and the same
/// [rowScopes].
@internal
TableNode createHtmlTableNode({
  required String blockId,
  required List<TableAlignment> alignments,
  required List<TableCellNode> headers,
  required List<List<TableCellNode>> rows,
  List<List<MarkdownBlockNode>> captions = const <List<MarkdownBlockNode>>[],
  required SourceSpan span,
  required Int32List? rowScopes,
  int omittedRowCount = 0,
  int omittedColumnCount = 0,
  Object? contentIdentity,
  bool hasRowSpans = false,
  bool holdsBlocks = false,
}) {
  assert(rowScopes == null || rowScopes.length % 3 == 0);
  final TableNode table = _HtmlTableNode._frozen(
    blockId: blockId,
    alignments: alignments,
    headers: headers,
    rows: rows,
    captions: captions,
    span: span,
    rowScopes: rowScopes,
    facts: _tableFacts(hasRowSpans: hasRowSpans, holdsBlocks: holdsBlocks),
    omissions: _TableOmissions.of(omittedRowCount, omittedColumnCount),
    contentIdentity: contentIdentity,
  );
  assert(_tableFactsMatchCells(table));
  return table;
}

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt table keeps its captions, omitted row and column
/// counts and, for an HTML table, its class and row scopes.
///
/// With none of [headers], [rows], or [captions] given, a shifted [source]
/// stays shifted; otherwise the copy is frozen and reads the fields it is not
/// given through [source]'s getters. A null [contentIdentity] gives the copy
/// its own identity.
///
/// The copy keeps [source]'s row-span and block facts, so given [headers],
/// [rows] and [captions] keep [source]'s row spans and block-holding cells
/// and captions: they rebind ids, spans or inlines, never the table's shape.
TableNode rebindFrozenTable(
  TableNode source, {
  String? blockId,
  List<TableAlignment>? alignments,
  List<TableCellNode>? headers,
  List<List<TableCellNode>>? rows,
  List<List<MarkdownBlockNode>>? captions,
  SourceSpan? span,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  final int facts = source._flags & _tableFactBits;
  if (headers == null &&
      rows == null &&
      captions == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    final List<TableAlignment> resolvedAlignments =
        alignments ?? source._alignments;
    if (source is _HtmlTableNode) {
      return _HtmlTableNode._shifted(
        blockId: resolvedId,
        alignments: resolvedAlignments,
        headers: source._headers,
        rows: source._rows,
        captions: source._captions,
        span: resolvedSpan,
        childOffsetDelta: source._childOffsetDelta,
        childLineDelta: source._childLineDelta,
        rowScopes: source.rowScopes,
        flags: facts,
        omissions: source._omissions,
        contentIdentity: contentIdentity,
      );
    }
    return TableNode._shifted(
      blockId: resolvedId,
      alignments: resolvedAlignments,
      headers: source._headers,
      rows: source._rows,
      captions: source._captions,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      flags: facts,
      omissions: source._omissions,
      contentIdentity: contentIdentity,
    );
  }
  final List<TableAlignment> resolvedAlignments =
      alignments ?? source.alignments;
  final List<TableCellNode> resolvedHeaders = headers ?? source.headers;
  final List<List<TableCellNode>> resolvedRows = rows ?? source.rows;
  final List<List<MarkdownBlockNode>> resolvedCaptions =
      captions ?? source.captions;
  final TableNode table = source is _HtmlTableNode
      ? _HtmlTableNode._frozen(
          blockId: resolvedId,
          alignments: resolvedAlignments,
          headers: resolvedHeaders,
          rows: resolvedRows,
          captions: resolvedCaptions,
          span: resolvedSpan,
          rowScopes: source.rowScopes,
          facts: facts,
          omissions: source._omissions,
          contentIdentity: contentIdentity,
        )
      : TableNode._frozen(
          blockId: resolvedId,
          alignments: resolvedAlignments,
          headers: resolvedHeaders,
          rows: resolvedRows,
          captions: resolvedCaptions,
          span: resolvedSpan,
          facts: facts,
          omissions: source._omissions,
          contentIdentity: contentIdentity,
        );
  assert(_tableFactsMatchCells(table));
  return table;
}

/// Returns whether [cell] is an empty covered filler slot appended for a
/// `colspan > 1` or `rowspan > 1` cell in a rectangular [TableNode].
bool _isCoveredTableFillerCell(TableCellNode cell) =>
    cell.colspan == 1 &&
    cell.rowspan == 1 &&
    cell.alignment == TableAlignment.none &&
    cell._children.isEmpty &&
    rawTableCellBlocks(cell).isEmpty &&
    !cell._isHtmlHeaderCell;

/// Returns the index of the first slot of [row] at or after [next] that is
/// not one of the up to `span - 1` covered empty filler slots following a
/// cell spanning [span] columns, looking no further than [length].
@pragma('vm:prefer-inline')
int _afterCoveredFillers(
  List<TableCellNode> row,
  int next,
  int span,
  int length,
) {
  for (int skip = 1; skip < span && next < length; skip++) {
    if (!_isCoveredTableFillerCell(row[next])) {
      break;
    }
    next++;
  }
  return next;
}

/// Computes the logical column count of a single [TableNode] [row], accounting
/// for `colspan` cells and skipping covered empty filler slots.
int tableRowColumnCount(List<TableCellNode> row) {
  int col = 0;
  int i = 0;
  while (i < row.length) {
    final int span = row[i].colspan;
    col += span;
    i = _afterCoveredFillers(row, i + 1, span, row.length);
  }
  return col;
}

/// Returns whether any cell in [table] spans more than one row.
///
/// Reads the fact [table] records; only a table built through the public
/// constructor scans its cells.
@pragma('vm:prefer-inline')
bool tableHasRowspan(TableNode table) {
  final int flags = table._flags;
  if ((flags & _tableFactsUnrecordedBit) == 0) {
    return (flags & _tableHasRowSpansBit) != 0;
  }
  _countTableFactScan();
  return _cellsHaveRowSpans(table);
}

final DebugCounterSlot<DebugStepCount> _tableFactScans =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of scans of
/// a table's captions and cells for its row-span or block facts inside
/// [action]. Counted in debug builds only.
@visibleForTesting
(T, int) countTableFactScans<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _tableFactScans.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countTableFactScan() {
  assert(() {
    _tableFactScans.current?.count++;
    return true;
  }());
}

/// Whether a cell of [table] spans more than one row, scanning its cells.
bool _cellsHaveRowSpans(TableNode table) {
  for (int c = 0; c < table._headers.length; c++) {
    if (table._headers[c].rowspan > 1) {
      return true;
    }
  }
  for (int r = 0; r < table._rows.length; r++) {
    final List<TableCellNode> row = table._rows[r];
    for (int c = 0; c < row.length; c++) {
      if (row[c].rowspan > 1) {
        return true;
      }
    }
  }
  return false;
}

/// Computes the logical grid column count of [table] across its header and
/// body rows.
int tableColumnCount(TableNode table) {
  if (tableHasRowspan(table)) {
    return htmlTableGrid(table).columnCount;
  }
  int maxCols = tableRowColumnCount(table._headers);
  for (int r = 0; r < table._rows.length; r++) {
    final int rowCols = tableRowColumnCount(table._rows[r]);
    if (rowCols > maxCols) {
      maxCols = rowCols;
    }
  }
  return maxCols;
}

/// Returns whether any cell in [table] spans more than one column.
bool tableHasColspan(TableNode table) {
  for (int c = 0; c < table._headers.length; c++) {
    if (table._headers[c].colspan > 1) {
      return true;
    }
  }
  for (int r = 0; r < table._rows.length; r++) {
    final List<TableCellNode> row = table._rows[r];
    for (int c = 0; c < row.length; c++) {
      if (row[c].colspan > 1) {
        return true;
      }
    }
  }
  return false;
}

/// Visits every active cell of [row] in logical column order, skipping up to
/// `colspan - 1` covered empty filler slots after any spanning cell.
///
/// When [maxColumns] is non-null, stops once `col >= maxColumns` and clamps
/// each cell's reported `span` to `maxColumns - col`.
///
/// [visit] must not change [row]'s length. Without [maxColumns], the filler
/// scan runs only after a cell spanning more than one column, so a row of
/// single-column cells is one pass with no per-cell scan setup.
void forEachActiveTableCell(
  List<TableCellNode> row,
  void Function(TableCellNode cell, int col, int span) visit, {
  int? maxColumns,
}) {
  final int length = row.length;
  int col = 0;
  int i = 0;
  if (maxColumns == null) {
    while (i < length) {
      final TableCellNode cell = row[i];
      final int span = cell.colspan;
      visit(cell, col, span);
      col += span;
      i++;
      if (span > 1) {
        i = _afterCoveredFillers(row, i, span, length);
      }
    }
    return;
  }
  while (i < length && col < maxColumns) {
    final TableCellNode cell = row[i];
    final int rawSpan = cell.colspan;
    final int span = rawSpan.clamp(1, maxColumns - col);
    visit(cell, col, span);
    col += span;
    i = _afterCoveredFillers(row, i + 1, rawSpan, length);
  }
}

/// One active cell placed inside an [HtmlTableGrid].
@immutable
final class HtmlTablePlacedCell<T> {
  const HtmlTablePlacedCell({
    required this.cell,
    required this.row,
    required this.col,
    required this.colspan,
    required this.rowspan,
  });

  final T cell;
  final int row;
  final int col;
  final int colspan;
  final int rowspan;
}

/// One raw row group (`thead`, `tbody`, or `tfoot`) input to
/// [buildHtmlTableGrid].
///
/// A raw `rowspan == 0` spans to the end of its own row group per HTML5 §4.9.12.
@immutable
final class HtmlTableRawGroup<T> {
  const HtmlTableRawGroup({required this.rows});

  final List<List<({T cell, int colspan, int rowspan})>> rows;
}

/// 2D table placement grid computed under HTML5 §4.9.12 downward coverage.
@immutable
final class HtmlTableGrid<T> {
  const HtmlTableGrid({
    required this.rowCount,
    required this.columnCount,
    required this.hasRowSpans,
    required this.rows,
    this.omittedRowCount = 0,
    this.omittedColumnCount = 0,
  });

  final int rowCount;
  final int columnCount;
  final bool hasRowSpans;
  final List<List<HtmlTablePlacedCell<T>>> rows;
  final int omittedRowCount;
  final int omittedColumnCount;
}

/// Places raw HTML row groups (`thead`, `tbody`, `tfoot`) according to
/// HTML5 §4.9.12 downward coverage, clamping `rowspan` (including `0`) to each
/// cell's own row group and kept rows after [maxRows], and applying
/// [maxColumns] after placement.
HtmlTableGrid<T> buildHtmlTableGrid<T>(
  List<HtmlTableRawGroup<T>> groups, {
  int? maxRows,
  int? maxColumns,
}) {
  assert(maxRows == null || maxRows >= 0);
  assert(maxColumns == null || maxColumns >= 0);

  final List<int> keptPerGroup = List<int>.filled(
    groups.length,
    0,
    growable: false,
  );
  int remaining = maxRows ?? -1;
  int totalKeptRows = 0;
  int omittedRows = 0;
  for (int g = 0; g < groups.length; g++) {
    final int gLen = groups[g].rows.length;
    final int kept;
    if (remaining < 0) {
      kept = gLen;
    } else if (gLen <= remaining) {
      kept = gLen;
      remaining -= gLen;
    } else {
      kept = remaining;
      omittedRows += gLen - kept;
      remaining = 0;
    }
    keptPerGroup[g] = kept;
    totalKeptRows += kept;
  }

  final List<List<HtmlTablePlacedCell<T>>> placedRows =
      List<List<HtmlTablePlacedCell<T>>>.generate(
        totalKeptRows,
        (_) => <HtmlTablePlacedCell<T>>[],
        growable: false,
      );
  int globalRow = 0;
  int rawMaxCols = 0;
  bool hasRowSpans = false;

  for (int g = 0; g < groups.length; g++) {
    final int keptInGroup = keptPerGroup[g];
    if (keptInGroup == 0) {
      continue;
    }
    final List<List<({T cell, int colspan, int rowspan})>> groupRows =
        groups[g].rows;
    final List<int> coveredUntilRow = <int>[];
    for (int r = 0; r < keptInGroup; r++) {
      final List<({T cell, int colspan, int rowspan})> rawRow = groupRows[r];
      final List<HtmlTablePlacedCell<T>> rowOut = placedRows[globalRow];
      int col = 0;
      for (int i = 0; i < rawRow.length; i++) {
        while (col < coveredUntilRow.length && coveredUntilRow[col] > r) {
          col++;
        }
        final ({T cell, int colspan, int rowspan}) entry = rawRow[i];
        final int effColspan = entry.colspan < 1 ? 1 : entry.colspan;
        final int remRows = keptInGroup - r;
        final int effRowspan = entry.rowspan == 0
            ? remRows
            : (entry.rowspan < 1
                  ? 1
                  : (entry.rowspan > remRows ? remRows : entry.rowspan));
        final int endCol = col + effColspan;
        while (coveredUntilRow.length < endCol) {
          coveredUntilRow.add(0);
        }
        final int coverEndRow = r + effRowspan;
        for (int c = col; c < endCol; c++) {
          if (coverEndRow > coveredUntilRow[c]) {
            coveredUntilRow[c] = coverEndRow;
          }
        }
        if (endCol > rawMaxCols) {
          rawMaxCols = endCol;
        }
        if (maxColumns == null || col < maxColumns) {
          final int clampedColspan = maxColumns == null
              ? effColspan
              : (endCol > maxColumns ? maxColumns - col : effColspan);
          if (effRowspan > 1) {
            hasRowSpans = true;
          }
          rowOut.add(
            HtmlTablePlacedCell<T>(
              cell: entry.cell,
              row: globalRow,
              col: col,
              colspan: clampedColspan,
              rowspan: effRowspan,
            ),
          );
        }
        col = endCol;
      }
      globalRow++;
    }
  }

  final int effectiveCols = (maxColumns != null && rawMaxCols > maxColumns)
      ? maxColumns
      : rawMaxCols;
  final int omittedCols = (maxColumns != null && rawMaxCols > maxColumns)
      ? rawMaxCols - maxColumns
      : 0;
  return HtmlTableGrid<T>(
    rowCount: totalKeptRows,
    columnCount: effectiveCols,
    hasRowSpans: hasRowSpans,
    rows: placedRows,
    omittedRowCount: omittedRows,
    omittedColumnCount: omittedCols,
  );
}

/// Computes the 2D [HtmlTableGrid] of [table], placing `headers` (when
/// non-empty) as its own row group ahead of `rows`.
///
/// Rowspan-free tables fast-path onto [forEachActiveTableCell] without
/// downward-coverage tracking.
HtmlTableGrid<TableCellNode> htmlTableGrid(TableNode table, {int? maxColumns}) {
  assert(maxColumns == null || maxColumns >= 0);
  final List<TableCellNode> headers = table.headers;
  final List<List<TableCellNode>> bodyRows = table.rows;
  final bool hasHeader = headers.isNotEmpty;
  final int totalRows = (hasHeader ? 1 : 0) + bodyRows.length;
  if (totalRows == 0) {
    return const HtmlTableGrid<TableCellNode>(
      rowCount: 0,
      columnCount: 0,
      hasRowSpans: false,
      rows: <List<HtmlTablePlacedCell<TableCellNode>>>[],
    );
  }

  final List<List<HtmlTablePlacedCell<TableCellNode>>> placedRows =
      List<List<HtmlTablePlacedCell<TableCellNode>>>.generate(
        totalRows,
        (_) => <HtmlTablePlacedCell<TableCellNode>>[],
        growable: false,
      );

  if (!tableHasRowspan(table)) {
    int rawMaxCols = 0;
    int globalRow = 0;
    void placeSingleRow(List<TableCellNode> row) {
      final List<HtmlTablePlacedCell<TableCellNode>> out =
          placedRows[globalRow];
      final int rowCols = tableRowColumnCount(row);
      if (rowCols > rawMaxCols) {
        rawMaxCols = rowCols;
      }
      forEachActiveTableCell(row, (TableCellNode cell, int col, int span) {
        out.add(
          HtmlTablePlacedCell<TableCellNode>(
            cell: cell,
            row: globalRow,
            col: col,
            colspan: span,
            rowspan: 1,
          ),
        );
      }, maxColumns: maxColumns);
      globalRow++;
    }

    if (hasHeader) {
      placeSingleRow(headers);
    }
    for (int r = 0; r < bodyRows.length; r++) {
      placeSingleRow(bodyRows[r]);
    }
    final int effectiveCols = (maxColumns != null && rawMaxCols > maxColumns)
        ? maxColumns
        : rawMaxCols;
    final int omittedCols = (maxColumns != null && rawMaxCols > maxColumns)
        ? rawMaxCols - maxColumns
        : 0;
    return HtmlTableGrid<TableCellNode>(
      rowCount: totalRows,
      columnCount: effectiveCols,
      hasRowSpans: false,
      rows: placedRows,
      omittedColumnCount: omittedCols,
    );
  }

  int globalRow = 0;
  int rawMaxCols = 0;
  bool hasRowSpans = false;

  void placeGroup(List<List<TableCellNode>> groupRows) {
    final int gLen = groupRows.length;
    final List<int> coveredUntilRow = <int>[];
    for (int r = 0; r < gLen; r++) {
      final List<TableCellNode> row = groupRows[r];
      final List<HtmlTablePlacedCell<TableCellNode>> rowOut =
          placedRows[globalRow];
      int col = 0;
      int i = 0;
      while (i < row.length) {
        while (col < coveredUntilRow.length && coveredUntilRow[col] > r) {
          if (i < row.length && _isCoveredTableFillerCell(row[i])) {
            i++;
          }
          col++;
        }
        if (i >= row.length) {
          break;
        }
        final TableCellNode cell = row[i];
        final int rawColspan = cell.colspan;
        final int remRows = gLen - r;
        final int effRowspan = cell.rowspan > remRows ? remRows : cell.rowspan;
        final int endCol = col + rawColspan;
        while (coveredUntilRow.length < endCol) {
          coveredUntilRow.add(0);
        }
        final int coverEndRow = r + effRowspan;
        for (int c = col; c < endCol; c++) {
          if (coverEndRow > coveredUntilRow[c]) {
            coveredUntilRow[c] = coverEndRow;
          }
        }
        if (endCol > rawMaxCols) {
          rawMaxCols = endCol;
        }
        if (maxColumns == null || col < maxColumns) {
          final int clampedColspan = maxColumns == null
              ? rawColspan
              : (endCol > maxColumns ? maxColumns - col : rawColspan);
          if (effRowspan > 1) {
            hasRowSpans = true;
          }
          rowOut.add(
            HtmlTablePlacedCell<TableCellNode>(
              cell: cell,
              row: globalRow,
              col: col,
              colspan: clampedColspan,
              rowspan: effRowspan,
            ),
          );
        }
        col = endCol;
        i = _afterCoveredFillers(row, i + 1, rawColspan, row.length);
      }
      globalRow++;
    }
  }

  if (hasHeader) {
    placeGroup(<List<TableCellNode>>[headers]);
  }
  if (bodyRows.isNotEmpty) {
    placeGroup(bodyRows);
  }

  final int effectiveCols = (maxColumns != null && rawMaxCols > maxColumns)
      ? maxColumns
      : rawMaxCols;
  final int omittedCols = (maxColumns != null && rawMaxCols > maxColumns)
      ? rawMaxCols - maxColumns
      : 0;
  return HtmlTableGrid<TableCellNode>(
    rowCount: totalRows,
    columnCount: effectiveCols,
    hasRowSpans: hasRowSpans,
    rows: placedRows,
    omittedColumnCount: omittedCols,
  );
}

/// Visits every active cell of [table] in row-major logical order without
/// allocating an [HtmlTableGrid] when [tableHasRowspan] is `false`.
void forEachTableGridCell(
  TableNode table,
  void Function(
    TableCellNode cell,
    int row,
    int col,
    int colspan,
    int rowspan,
    bool isHeader,
  )
  visit, {
  int? maxColumns,
}) {
  final List<TableCellNode> headers = table.headers;
  final List<List<TableCellNode>> bodyRows = table.rows;
  final bool hasHeader = headers.isNotEmpty;
  if (!tableHasRowspan(table)) {
    int globalRow = 0;
    if (hasHeader) {
      forEachActiveTableCell(headers, (TableCellNode cell, int col, int span) {
        visit(cell, globalRow, col, span, 1, true);
      }, maxColumns: maxColumns);
      globalRow++;
    }
    for (int r = 0; r < bodyRows.length; r++) {
      forEachActiveTableCell(bodyRows[r], (
        TableCellNode cell,
        int col,
        int span,
      ) {
        visit(cell, globalRow, col, span, 1, false);
      }, maxColumns: maxColumns);
      globalRow++;
    }
    return;
  }
  final HtmlTableGrid<TableCellNode> grid = htmlTableGrid(
    table,
    maxColumns: maxColumns,
  );
  for (int r = 0; r < grid.rows.length; r++) {
    final bool isHeader = hasHeader && r == 0;
    final List<HtmlTablePlacedCell<TableCellNode>> rowCells = grid.rows[r];
    for (int i = 0; i < rowCells.length; i++) {
      final HtmlTablePlacedCell<TableCellNode> p = rowCells[i];
      visit(p.cell, p.row, p.col, p.colspan, p.rowspan, isHeader);
    }
  }
}

DetailsBlockNode createFrozenDetailsBlockNode({
  required String blockId,
  required String summary,
  required List<MarkdownInlineNode> summaryInlines,
  required bool initiallyOpen,
  required List<MarkdownBlockNode> children,
  required bool hasSummaryElement,
  required HtmlDirection summaryDirection,
  required SourceSpan span,
  Object? contentIdentity,
}) => DetailsBlockNode._frozen(
  blockId: blockId,
  summary: summary,
  summaryInlines: summaryInlines,
  initiallyOpen: initiallyOpen,
  children: children,
  summaryFlags: _detailsSummaryFlagsOf(hasSummaryElement, summaryDirection),
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt disclosure block keeps its summary text, its open
/// state, whether it holds a `<summary>` element and the summary's
/// direction.
///
/// With neither [children] nor [summaryInlines] given, a shifted [source]
/// stays shifted; otherwise the copy is frozen and reads the fields it is
/// not given through [source]'s getters. A null [contentIdentity] gives the
/// copy its own identity.
DetailsBlockNode rebindFrozenDetailsBlock(
  DetailsBlockNode source, {
  List<MarkdownBlockNode>? children,
  List<MarkdownInlineNode>? summaryInlines,
  String? blockId,
  SourceSpan? span,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  if (children == null &&
      summaryInlines == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return DetailsBlockNode._shifted(
      blockId: resolvedId,
      summary: source.summary,
      summaryInlines: source._summaryInlines,
      initiallyOpen: source.initiallyOpen,
      children: source._children,
      summaryFlags: source._summaryFlags,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return DetailsBlockNode._frozen(
    blockId: resolvedId,
    summary: source.summary,
    summaryInlines: summaryInlines ?? source.summaryInlines,
    initiallyOpen: source.initiallyOpen,
    children: children ?? source.children,
    summaryFlags: source._summaryFlags,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

AlignedBlockNode createFrozenAlignedBlockNode({
  required String blockId,
  required TableAlignment alignment,
  required List<MarkdownBlockNode> children,
  required String? anchorId,
  bool isCenterTag = false,
  bool hasExplicitAlign = false,
  required AlignedBlockScope scope,
  required HtmlDirection direction,
  required SourceSpan span,
  Object? contentIdentity,
}) => AlignedBlockNode._frozen(
  blockId: blockId,
  alignment: alignment,
  children: children,
  anchorId: anchorId,
  flags: _alignedFlagsOf(
    isCenterTag: isCenterTag,
    hasExplicitAlign: hasExplicitAlign,
    scope: scope,
    direction: direction,
  ),
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt aligned block keeps its alignment, anchor, `<center>`
/// and explicit-`align` facts, scope and direction.
///
/// [anchorId] replaces [source]'s anchor when given. With [children] not
/// given, a shifted [source] stays shifted; otherwise the copy is frozen and
/// reads the children it is not given through [source]'s getter. A null
/// [contentIdentity] gives the copy its own identity.
AlignedBlockNode rebindFrozenAlignedBlock(
  AlignedBlockNode source, {
  List<MarkdownBlockNode>? children,
  String? blockId,
  SourceSpan? span,
  String? anchorId,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  final String? resolvedAnchor = anchorId ?? source._anchorId;
  if (children == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return AlignedBlockNode._shifted(
      blockId: resolvedId,
      alignment: source.alignment,
      children: source._children,
      anchorId: resolvedAnchor,
      flags: source._flags,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return AlignedBlockNode._frozen(
    blockId: resolvedId,
    alignment: source.alignment,
    children: children ?? source.children,
    anchorId: resolvedAnchor,
    flags: source._flagFacts,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

FigureBlockNode createFrozenFigureBlockNode({
  required String blockId,
  required List<MarkdownBlockNode> children,
  required String? caption,
  required List<MarkdownInlineNode> captionInlines,
  required int? captionIndex,
  required HtmlDirection captionDirection,
  required SourceSpan span,
  Object? contentIdentity,
}) => FigureBlockNode._frozen(
  blockId: blockId,
  children: children,
  caption: caption,
  captionInlines: captionInlines,
  captionIndex: captionIndex,
  flags: captionDirection.index << _figureCaptionDirectionShift,
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt figure keeps its caption position and its caption's
/// direction.
///
/// With neither [children] nor [captionInlines] given, a shifted [source]
/// stays shifted; otherwise the copy is frozen and reads the fields it is not
/// given through [source]'s getters. A null [contentIdentity] gives the copy
/// its own identity.
FigureBlockNode rebindFrozenFigure(
  FigureBlockNode source, {
  List<MarkdownBlockNode>? children,
  String? blockId,
  SourceSpan? span,
  List<MarkdownInlineNode>? captionInlines,
  String? caption,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  final String? resolvedCaption = caption ?? source.caption;
  if (children == null &&
      captionInlines == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return FigureBlockNode._shifted(
      blockId: resolvedId,
      children: source._children,
      caption: resolvedCaption,
      captionInlines: source._captionInlines,
      captionIndex: source.captionIndex,
      flags: source._flags,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return FigureBlockNode._frozen(
    blockId: resolvedId,
    children: children ?? source.children,
    caption: resolvedCaption,
    captionInlines: captionInlines ?? source.captionInlines,
    captionIndex: source.captionIndex,
    flags: source._flagFacts,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

/// The caption index a parser records for a figure whose caption follows
/// [blocksBeforeCaption] of its [blockCount] children: `null` when the
/// caption follows every child, else [blocksBeforeCaption].
int? figureCaptionIndex(int blocksBeforeCaption, int blockCount) =>
    blocksBeforeCaption >= blockCount ? null : blocksBeforeCaption;

/// Package-internal: visits the parts of [figure] in source order: the
/// children before [FigureBlockNode.captionPosition], the caption, then the
/// rest of the children.
///
/// Calls [onChild] for each stored child (unshifted, as `rawFigureChildren`
/// returns them) and [onCaption] at [FigureBlockNode.captionPosition], only
/// when [FigureBlockNode.hasCaption] holds. A walk that runs for every
/// figure of an export reads the same split from
/// [FigureBlockNode.captionPosition] in its own loops, with no callback.
@pragma('vm:prefer-inline')
void forEachFigurePart(
  FigureBlockNode figure, {
  required void Function(MarkdownBlockNode child) onChild,
  required void Function() onCaption,
}) {
  final List<MarkdownBlockNode> children = figure._children;
  final int count = children.length;
  final bool hasCaption = figure.hasCaption;
  final int position = figure.captionPosition;
  for (int i = 0; i < count; i++) {
    if (hasCaption && i == position) {
      onCaption();
    }
    onChild(children[i]);
  }
  if (hasCaption && position == count) {
    onCaption();
  }
}

/// Package-internal: builds a frozen [DefinitionGroup].
///
/// [termDirection] is the `dt` element's direction. [definitionDirections]
/// holds one [HtmlDirection] code per entry of [definitions], or is `null`
/// when no `dd` element carries a direction.
DefinitionGroup createFrozenDefinitionGroup({
  required List<MarkdownInlineNode> term,
  required List<List<MarkdownBlockNode>> definitions,
  required HtmlDirection termDirection,
  required Uint8List? definitionDirections,
  required SourceSpan span,
}) {
  assert(
    definitionDirections == null ||
        (definitionDirections.length == definitions.length &&
            definitionDirections.any((int code) => code != 0)),
  );
  return DefinitionGroup._frozen(
    term: term,
    definitions: definitions,
    flags: termDirection.index << _definitionTermDirectionShift,
    definitionDirections: definitionDirections,
    span: span,
  );
}

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt group keeps its term's and its definitions'
/// directions.
///
/// With neither [term] nor [definitions] given, a shifted [source] stays
/// shifted; otherwise the copy is frozen and reads the fields it is not
/// given through [source]'s getters.
DefinitionGroup rebindFrozenDefinitionGroup(
  DefinitionGroup source, {
  List<MarkdownInlineNode>? term,
  List<List<MarkdownBlockNode>>? definitions,
  SourceSpan? span,
}) {
  final SourceSpan resolvedSpan = span ?? source.span;
  if (term == null &&
      definitions == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return DefinitionGroup._shifted(
      term: source._term,
      definitions: source._definitions,
      flags: source._flags,
      definitionDirections: source._definitionDirections,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
    );
  }
  return DefinitionGroup._frozen(
    term: term ?? source.term,
    definitions: definitions ?? source.definitions,
    flags: source._flagFacts,
    definitionDirections: source._definitionDirections,
    span: resolvedSpan,
  );
}

/// Package-internal: builds a frozen [DefinitionListNode].
///
/// [fromHtml] marks a list built from an HTML `<dl>` element. [divScopes]
/// holds the `(firstGroup, groupCount, direction)` triples of the `div`
/// elements directly inside that `<dl>`, in tree order, or is `null` when
/// it holds none.
DefinitionListNode createFrozenDefinitionListNode({
  required String blockId,
  required List<DefinitionGroup> groups,
  required bool fromHtml,
  required Int32List? divScopes,
  required SourceSpan span,
  Object? contentIdentity,
}) {
  assert(divScopes == null || divScopes.length % 3 == 0);
  return DefinitionListNode._frozen(
    blockId: blockId,
    groups: groups,
    flags: fromHtml ? _definitionListFromHtmlBit : 0,
    divScopes: divScopes,
    span: span,
    contentIdentity: contentIdentity,
  );
}

/// Package-internal helper copying [source] with every field it is not
/// given, so a rebuilt definition list keeps its HTML origin and its `div`
/// scopes.
///
/// With [groups] not given, a shifted [source] stays shifted; otherwise the
/// copy is frozen. A null [contentIdentity] gives the copy its own
/// identity.
DefinitionListNode rebindFrozenDefinitionList(
  DefinitionListNode source, {
  List<DefinitionGroup>? groups,
  String? blockId,
  SourceSpan? span,
  Object? contentIdentity,
}) {
  final String resolvedId = blockId ?? source.blockId;
  final SourceSpan resolvedSpan = span ?? source.span;
  if (groups == null &&
      (source._childOffsetDelta != 0 || source._childLineDelta != 0)) {
    return DefinitionListNode._shifted(
      blockId: resolvedId,
      groups: source._groups,
      flags: source._flags,
      divScopes: source._divScopes,
      span: resolvedSpan,
      childOffsetDelta: source._childOffsetDelta,
      childLineDelta: source._childLineDelta,
      contentIdentity: contentIdentity,
    );
  }
  return DefinitionListNode._frozen(
    blockId: resolvedId,
    groups: groups ?? source.groups,
    flags: source._flagFacts,
    divScopes: source._divScopes,
    span: resolvedSpan,
    contentIdentity: contentIdentity,
  );
}

FootnoteDefinitionNode createFrozenFootnoteDefinitionNode({
  required String blockId,
  required String label,
  required int index,
  required int referenceCount,
  required List<MarkdownBlockNode> children,
  required SourceSpan span,
  Object? contentIdentity,
}) => FootnoteDefinitionNode._frozen(
  blockId: blockId,
  label: label,
  index: index,
  referenceCount: referenceCount,
  children: children,
  span: span,
  contentIdentity: contentIdentity,
);

/// Package-internal: the [MarkdownBlockNode.contentIdentity] that [previous]
/// hands to a section of [definitions] that stands in [context], or `null`
/// when the content of the two differs.
///
/// The node that is the identity holds the section's context, so the identity
/// brings that context with it: equal definitions alone, as those of empty
/// footnotes are in any context, do not make one section's content.
Object? carriedFootnoteSectionIdentity(
  FootnoteSectionNode previous,
  List<FootnoteDefinitionNode> definitions,
  HtmlInheritedContext? context,
) {
  final List<FootnoteDefinitionNode> own = rawFootnoteSectionDefs(previous);
  if (own.length != definitions.length ||
      htmlInheritedContextOf(previous) != context) {
    return null;
  }
  for (int i = 0; i < own.length; i++) {
    if (!identical(own[i].contentIdentity, definitions[i].contentIdentity)) {
      return null;
    }
  }
  return previous.contentIdentity;
}

FootnoteSectionNode createFrozenFootnoteSectionNode({
  required String blockId,
  required List<FootnoteDefinitionNode> definitions,
  required SourceSpan span,
  Object? contentIdentity,
}) => FootnoteSectionNode._frozen(
  blockId: blockId,
  definitions: definitions,
  span: span,
  contentIdentity: contentIdentity,
);

EmphasisNode createFrozenEmphasisNode({
  required List<MarkdownInlineNode> children,
  required String delimiter,
  required SourceSpan span,
}) =>
    EmphasisNode._frozen(children: children, delimiter: delimiter, span: span);

StrongNode createFrozenStrongNode({
  required List<MarkdownInlineNode> children,
  required String delimiter,
  required SourceSpan span,
}) => StrongNode._frozen(children: children, delimiter: delimiter, span: span);

StrikethroughNode createFrozenStrikethroughNode({
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => StrikethroughNode._frozen(children: children, span: span);

HighlightNode createFrozenHighlightNode({
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => HighlightNode._frozen(children: children, span: span);

SubscriptNode createFrozenSubscriptNode({
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => SubscriptNode._frozen(children: children, span: span);

SuperscriptNode createFrozenSuperscriptNode({
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => SuperscriptNode._frozen(children: children, span: span);

LinkNode createFrozenLinkNode({
  required String destination,
  required String? title,
  required List<MarkdownInlineNode> children,
  required bool isAutolink,
  required String? anchorId,
  required String? anchorName,
  required SourceSpan span,
}) => LinkNode._frozen(
  destination: destination,
  title: title,
  children: children,
  isAutolink: isAutolink,
  anchorId: anchorId,
  anchorName: anchorName,
  span: span,
);

ImageNode createFrozenImageNode({
  required String destination,
  required String alt,
  required String? title,
  required int? width,
  required int? height,
  required String? widthText,
  required String? heightText,
  required String? align,
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => ImageNode._frozen(
  destination: destination,
  alt: alt,
  title: title,
  width: width,
  height: height,
  widthText: widthText,
  heightText: heightText,
  align: align,
  children: children,
  span: span,
);

KbdInlineNode createFrozenKbdInlineNode({
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => KbdInlineNode._frozen(children: children, span: span);

AbbrInlineNode createFrozenAbbrInlineNode({
  required String title,
  required List<MarkdownInlineNode> children,
  required SourceSpan span,
}) => AbbrInlineNode._frozen(title: title, children: children, span: span);

/// A frozen [AnchorInlineNode]; [idOnTag] makes it the navigation target of
/// the `id` on the raw start tag after it ([anchorIdOnTag]).
AnchorInlineNode createFrozenAnchorInlineNode({
  required String id,
  required String? name,
  required List<MarkdownInlineNode> children,
  required bool hasExplicitId,
  required SourceSpan span,
  bool idOnTag = false,
}) => AnchorInlineNode._frozen(
  id: id,
  name: name,
  children: children,
  hasExplicitId: hasExplicitId,
  span: span,
  idOnTag: idOnTag,
);

/// Returns whether [node]'s original destination was cleared by URL policy.
bool isBlockedLinkNode(LinkNode node) => node._blockedDestination;

/// Returns whether [node]'s original destination was cleared by URL policy.
bool isBlockedImageNode(ImageNode node) => node._blockedDestination;

/// Package-internal raw child accessors avoiding span-shift cloning when only
/// reading non-span content (HTML rendering, plain text, remote image walks).
List<MarkdownInlineNode> rawHeadingInlines(HeadingNode n) => n._children;
List<MarkdownInlineNode> rawParagraphInlines(ParagraphNode n) => n._children;
List<MarkdownBlockNode> rawBlockQuoteChildren(BlockQuoteNode n) => n._children;
List<MarkdownBlockNode> rawAlertChildren(AlertNode n) => n._children;
List<ListItemNode> rawListItems(ListNode n) => n._items;
List<MarkdownBlockNode> rawListItemChildren(ListItemNode n) => n._children;
HtmlDirection rawListItemDirection(ListItemNode n) =>
    htmlDirectionOfCode(n._directionCode);

/// The item's packed state, for tests that pin its bit layout.
int rawListItemState(ListItemNode n) => n._state;
List<TableCellNode> rawTableHeaders(TableNode n) => n._headers;
List<List<MarkdownBlockNode>> rawTableCaptions(TableNode n) => n._captions;

/// Whether [n] is the HTML table class [createHtmlTableNode] builds.
bool rawTableIsHtml(TableNode n) => n is _HtmlTableNode;
Int32List? rawTableRowScopes(TableNode n) => _tableRowScopesOf(n);
List<List<TableCellNode>> rawTableRows(TableNode n) => n._rows;
List<MarkdownInlineNode> rawTableCellInlines(TableCellNode n) => n._children;

/// Package-internal: the offset and line the inline children of [n], a
/// paragraph, heading, table cell or definition group, are moved by from the
/// list its raw accessor answers ([rawParagraphInlines], [rawHeadingInlines],
/// [rawTableCellInlines], [rawDefinitionTerm]); `(0, 0)` for any other node.
(int, int) rawInlineChildShift(Object n) => switch (n) {
  ParagraphNode() => (n._childOffsetDelta, n._childLineDelta),
  HeadingNode() => (n._childOffsetDelta, n._childLineDelta),
  TableCellNode() => (n._childOffsetDelta, n._childLineDelta),
  DefinitionGroup() => (n._childOffsetDelta, n._childLineDelta),
  _ => (0, 0),
};
List<MarkdownBlockNode> rawTableCellBlocks(TableCellNode n) =>
    n is _HtmlTableCellNode ? n._blocks : emptyFrozenBlockList;
bool rawTableCellIsHtmlHeader(TableCellNode n) => n._isHtmlHeaderCell;

/// The direction an HTML `th` or `td` cell's own `dir` gives:
/// [HtmlDirection.none] for every cell but the HTML cell class
/// [createHtmlTableCellNode] builds for a cell with a direction.
HtmlDirection rawTableCellDirection(TableCellNode n) =>
    htmlDirectionOfCode(n._directionCode);

/// Package-internal check returning whether [table] holds any block-level
/// captions or block-holding cells.
///
/// Reads the fact [table] records; only a table built through the public
/// constructor scans its captions and cells.
@pragma('vm:prefer-inline')
bool tableHoldsBlocks(TableNode table) {
  final int flags = table._flags;
  if ((flags & _tableFactsUnrecordedBit) == 0) {
    return (flags & _tableHoldsBlocksBit) != 0;
  }
  _countTableFactScan();
  return _cellsHoldBlocks(table);
}

/// Whether a caption or cell of [table] holds blocks, scanning them.
bool _cellsHoldBlocks(TableNode table) {
  for (int i = 0; i < table._captions.length; i++) {
    if (table._captions[i].isNotEmpty) {
      return true;
    }
  }
  for (int i = 0; i < table._headers.length; i++) {
    if (rawTableCellBlocks(table._headers[i]).isNotEmpty) {
      return true;
    }
  }
  for (int r = 0; r < table._rows.length; r++) {
    final List<TableCellNode> row = table._rows[r];
    for (int c = 0; c < row.length; c++) {
      if (rawTableCellBlocks(row[c]).isNotEmpty) {
        return true;
      }
    }
  }
  return false;
}

/// Package-internal test, cheaper than a visit, of whether [block] holds a
/// child block list: `false` for the leaf kinds, for a table whose captions
/// and cells hold no blocks, and for an HTML block with no pre-resolved
/// blocks.
///
/// It is the one owner of the leaf set. Every kind it does not list holds
/// child block lists, so a kind added later is visited until it is listed;
/// the leaf kinds are tested first because they are the common case. A
/// walker tests it before it builds the closure it passes to
/// [forEachChildBlockList] or [forEachChildBlockListWithDeltas], so a leaf
/// costs neither the closure nor the call, and a line lookup's descent stops
/// at exactly these blocks, which therefore never hold a footnote definition
/// the parse moved to the footnote section.
@pragma('vm:prefer-inline')
bool holdsChildBlockLists(MarkdownBlockNode block) {
  if (block is ParagraphNode ||
      block is HeadingNode ||
      block is CodeBlockNode ||
      block is ThematicBreakNode ||
      block is MathBlockNode ||
      block is FrontmatterNode) {
    return false;
  }
  if (block is TableNode) {
    return tableHoldsBlocks(block);
  }
  if (block is HtmlBlockNode) {
    final ResolvedHtmlFragment? pre = block._preResolved;
    return pre != null && pre.blocks.isNotEmpty;
  }
  return true;
}

final DebugCounterSlot<DebugStepCount> _childBlockListVisits =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of calls to
/// [forEachChildBlockList] and [forEachChildBlockListWithDeltas] inside
/// [action]. Counted in debug builds only.
@visibleForTesting
(T, int) countChildBlockListVisits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _childBlockListVisits.run(counter, action);
  return (result, counter.count);
}

@pragma('vm:prefer-inline')
void _countChildBlockListVisit() {
  assert(() {
    _childBlockListVisits.current?.count++;
    return true;
  }());
}

/// Package-internal zero-allocation visitor invoking [visit] for every direct
/// raw child block list held by [block], including [TableNode.captions],
/// active block-holding table cells, and pre-resolved [HtmlBlockNode] blocks.
void forEachChildBlockList(
  MarkdownBlockNode block,
  void Function(List<MarkdownBlockNode> children) visit,
) {
  _countChildBlockListVisit();
  switch (block) {
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return;
    case BlockQuoteNode():
      visit(block._children);
    case AlertNode():
      visit(block._children);
    case ListNode():
      visit(block._items);
    case ListItemNode():
      visit(block._children);
    case DetailsBlockNode():
      visit(block._children);
    case AlignedBlockNode():
      visit(block._children);
    case FigureBlockNode():
      visit(block._children);
    case DefinitionListNode():
      final List<DefinitionGroup> groups = block._groups;
      for (int g = 0; g < groups.length; g++) {
        final List<List<MarkdownBlockNode>> defs = groups[g]._definitions;
        for (int d = 0; d < defs.length; d++) {
          visit(defs[d]);
        }
      }
    case FootnoteDefinitionNode():
      visit(block._children);
    case FootnoteSectionNode():
      visit(block._definitions);
    case TableNode():
      if (!tableHoldsBlocks(block)) {
        return;
      }
      final List<List<MarkdownBlockNode>> captions = block._captions;
      for (int i = 0; i < captions.length; i++) {
        if (captions[i].isNotEmpty) {
          visit(captions[i]);
        }
      }
      final List<TableCellNode> headers = block._headers;
      for (int i = 0; i < headers.length; i++) {
        final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(
          headers[i],
        );
        if (cellBlocks.isNotEmpty) {
          visit(cellBlocks);
        }
      }
      final List<List<TableCellNode>> rows = block._rows;
      for (int r = 0; r < rows.length; r++) {
        final List<TableCellNode> row = rows[r];
        for (int c = 0; c < row.length; c++) {
          final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(row[c]);
          if (cellBlocks.isNotEmpty) {
            visit(cellBlocks);
          }
        }
      }
    case HtmlBlockNode():
      final ResolvedHtmlFragment? pre = block._preResolved;
      if (pre != null && pre.blocks.isNotEmpty) {
        visit(pre.blocks);
      }
  }
}

/// Package-internal delta-propagating variant of [forEachChildBlockList]
/// passing the accumulated child offset and line deltas for each visited list.
void forEachChildBlockListWithDeltas(
  MarkdownBlockNode block,
  int offsetDelta,
  int lineDelta,
  void Function(
    List<MarkdownBlockNode> children,
    int childOffsetDelta,
    int childLineDelta,
  )
  visit,
) {
  _countChildBlockListVisit();
  switch (block) {
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return;
    case BlockQuoteNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case AlertNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case ListNode():
      visit(
        block._items,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case ListItemNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case DetailsBlockNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case AlignedBlockNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case FigureBlockNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case DefinitionListNode():
      final int dlOff = offsetDelta + block._childOffsetDelta;
      final int dlLine = lineDelta + block._childLineDelta;
      final List<DefinitionGroup> groups = block._groups;
      for (int g = 0; g < groups.length; g++) {
        final DefinitionGroup group = groups[g];
        final int gOff = dlOff + group._childOffsetDelta;
        final int gLine = dlLine + group._childLineDelta;
        final List<List<MarkdownBlockNode>> defs = group._definitions;
        for (int d = 0; d < defs.length; d++) {
          visit(defs[d], gOff, gLine);
        }
      }
    case FootnoteDefinitionNode():
      visit(
        block._children,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case FootnoteSectionNode():
      visit(
        block._definitions,
        offsetDelta + block._childOffsetDelta,
        lineDelta + block._childLineDelta,
      );
    case TableNode():
      if (!tableHoldsBlocks(block)) {
        return;
      }
      final int tOff = offsetDelta + block._childOffsetDelta;
      final int tLine = lineDelta + block._childLineDelta;
      final List<List<MarkdownBlockNode>> captions = block._captions;
      for (int i = 0; i < captions.length; i++) {
        if (captions[i].isNotEmpty) {
          visit(captions[i], tOff, tLine);
        }
      }
      final List<TableCellNode> headers = block._headers;
      for (int i = 0; i < headers.length; i++) {
        final TableCellNode cell = headers[i];
        final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
        if (cellBlocks.isNotEmpty) {
          visit(
            cellBlocks,
            tOff + cell._childOffsetDelta,
            tLine + cell._childLineDelta,
          );
        }
      }
      final List<List<TableCellNode>> rows = block._rows;
      for (int r = 0; r < rows.length; r++) {
        final List<TableCellNode> row = rows[r];
        for (int c = 0; c < row.length; c++) {
          final TableCellNode cell = row[c];
          final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
          if (cellBlocks.isNotEmpty) {
            visit(
              cellBlocks,
              tOff + cell._childOffsetDelta,
              tLine + cell._childLineDelta,
            );
          }
        }
      }
    case HtmlBlockNode():
      final ResolvedHtmlFragment? pre = block._preResolved;
      if (pre != null && pre.blocks.isNotEmpty) {
        visit(
          pre.blocks,
          offsetDelta + block._childOffsetDelta,
          lineDelta + block._childLineDelta,
        );
      }
  }
}

/// Package-internal iterable yielding every direct raw child block list held by
/// [block], including [TableNode.captions], block-holding table cells, and
/// pre-resolved [HtmlBlockNode] blocks.
Iterable<List<MarkdownBlockNode>> childBlockListsOf(
  MarkdownBlockNode block,
) sync* {
  switch (block) {
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return;
    case BlockQuoteNode():
      yield block._children;
    case AlertNode():
      yield block._children;
    case ListNode():
      yield block._items;
    case ListItemNode():
      yield block._children;
    case DetailsBlockNode():
      yield block._children;
    case AlignedBlockNode():
      yield block._children;
    case FigureBlockNode():
      yield block._children;
    case DefinitionListNode():
      for (final DefinitionGroup g in block._groups) {
        for (final List<MarkdownBlockNode> def in g._definitions) {
          yield def;
        }
      }
    case FootnoteDefinitionNode():
      yield block._children;
    case FootnoteSectionNode():
      yield block._definitions;
    case TableNode():
      if (!tableHoldsBlocks(block)) {
        return;
      }
      for (final List<MarkdownBlockNode> caption in block._captions) {
        if (caption.isNotEmpty) {
          yield caption;
        }
      }
      for (final TableCellNode cell in block._headers) {
        final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
        if (cellBlocks.isNotEmpty) {
          yield cellBlocks;
        }
      }
      for (final List<TableCellNode> row in block._rows) {
        for (final TableCellNode cell in row) {
          final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
          if (cellBlocks.isNotEmpty) {
            yield cellBlocks;
          }
        }
      }
    case HtmlBlockNode():
      final ResolvedHtmlFragment? pre = block._preResolved;
      if (pre != null && pre.blocks.isNotEmpty) {
        yield pre.blocks;
      }
  }
}

({MarkdownBlockNode child, int offD, int lineD})? _childBlockAtIndex(
  MarkdownBlockNode parent,
  int index,
  int offD,
  int lineD,
) {
  if (index < 0) {
    return null;
  }
  ({MarkdownBlockNode child, int offD, int lineD})? found;
  int remaining = index;
  forEachChildBlockListWithDeltas(parent, offD, lineD, (
    List<MarkdownBlockNode> list,
    int childOffD,
    int childLineD,
  ) {
    if (found != null) {
      return;
    }
    if (remaining < list.length) {
      found = (child: list[remaining], offD: childOffD, lineD: childLineD);
    } else {
      remaining -= list.length;
    }
  });
  return found;
}

/// Package-internal: the index of the top-level block of [blocks] that is
/// or holds the document's [FootnoteSectionNode], or -1 when there is none:
/// the last block when it is the section, and otherwise the block the last
/// block's [HtmlRunAttachment] names, `footnoteSectionBack` blocks before
/// it, when a run took the section in.
int footnoteSectionHolderIndexOf(List<MarkdownBlockNode> blocks) {
  if (blocks.isEmpty) {
    return -1;
  }
  final int lastIndex = blocks.length - 1;
  final MarkdownBlockNode last = blocks[lastIndex];
  if (last is FootnoteSectionNode) {
    return lastIndex;
  }
  final HtmlRunAttachment? att = htmlRunAttachmentOf(last);
  if (att == null || att.footnoteSectionPath == null) {
    return -1;
  }
  final int holder = lastIndex - att.footnoteSectionBack;
  return holder < 0 ? -1 : holder;
}

/// Package-internal lookup locating the document's [FootnoteSectionNode] and
/// the outer-to-inner containers enclosing it, or `null` when absent.
///
/// Returns an empty `containers` list when the last top-level block is itself
/// a [FootnoteSectionNode]. When the last top-level block carries an
/// [HtmlRunAttachment] with a `footnoteSectionPath`, follows that
/// child-index path from the top-level block that holds the section
/// ([footnoteSectionHolderIndexOf]) to the [FootnoteSectionNode]; an empty
/// path names that block itself.
({FootnoteSectionNode section, List<MarkdownBlockNode> containers})?
footnoteSectionOf(List<MarkdownBlockNode> blocks) {
  final int holder = footnoteSectionHolderIndexOf(blocks);
  if (holder < 0) {
    return null;
  }
  final MarkdownBlockNode top = blocks[holder];
  if (top is FootnoteSectionNode) {
    return (section: top, containers: const <MarkdownBlockNode>[]);
  }
  final List<int> path = htmlRunAttachmentOf(
    blocks[blocks.length - 1],
  )!.footnoteSectionPath!;
  if (path.isEmpty) {
    return null;
  }
  final List<MarkdownBlockNode> containers = <MarkdownBlockNode>[];
  MarkdownBlockNode current = top;
  int offD = 0;
  int lineD = 0;
  for (int i = 0; i < path.length; i++) {
    containers.add(
      offD == 0 && lineD == 0 ? current : current.shiftSpan(offD, lineD),
    );
    final ({MarkdownBlockNode child, int offD, int lineD})? step =
        _childBlockAtIndex(current, path[i], offD, lineD);
    if (step == null) {
      return null;
    }
    current = step.child;
    offD = step.offD;
    lineD = step.lineD;
  }
  if (current is! FootnoteSectionNode) {
    return null;
  }
  final FootnoteSectionNode section = offD == 0 && lineD == 0
      ? current
      : current.shiftSpan(offD, lineD);
  return (section: section, containers: freezeFreshList(containers));
}

List<MarkdownInlineNode> rawDetailsSummaryInlines(DetailsBlockNode n) =>
    n._summaryInlines;
List<MarkdownBlockNode> rawDetailsChildren(DetailsBlockNode n) => n._children;
bool rawDetailsHasSummaryElement(DetailsBlockNode n) => n._hasSummaryElement;
HtmlDirection rawDetailsSummaryDirection(DetailsBlockNode n) =>
    htmlDirectionOfCode(n._summaryDirectionCode);

/// Default summary label drawn for a `<details>` block that has no `<summary>`
/// element under `MarkdownOptions.resolveHtml`.
const String detailsDefaultSummaryLabel = 'Details';

/// Resolves what a [DetailsBlockNode]'s summary draws under [resolveHtml]:
/// its summary inlines, an optional fallback label used when those inlines draw
/// no line, and the plain semantic label describing the disclosure.
///
/// When [inlinesDrawLine] holds for the summary inlines, the returned `label`
/// is `null` and `semanticLabel` is `node.summary`. Otherwise the summary
/// inlines stay intact (so any anchor targets they hold remain mountable) and
/// the fallback text is [detailsDefaultSummaryLabel] when [resolveHtml] is
/// `true` and [node] has no `<summary>` element, or `node.summary` otherwise;
/// `label` is `null` when that fallback is empty.
///
/// An explicit empty `<summary></summary>` element stores `'Details'` in
/// `node.summary` when converted from HTML, so `detailsSummaryOf` returns
/// `label: 'Details'` under `resolveHtml: true`. This is an intentional
/// difference from GitHub's file view, which draws an empty summary.
({List<MarkdownInlineNode> inlines, String? label, String semanticLabel})
detailsSummaryOf(DetailsBlockNode node, {required bool resolveHtml}) {
  final List<MarkdownInlineNode> inlines = rawDetailsSummaryInlines(node);
  if (inlinesDrawLine(inlines, resolveHtml: resolveHtml)) {
    return (inlines: inlines, label: null, semanticLabel: node.summary);
  }
  final String fallback = resolveHtml && !rawDetailsHasSummaryElement(node)
      ? detailsDefaultSummaryLabel
      : node.summary;
  return (
    inlines: inlines,
    label: fallback.isEmpty ? null : fallback,
    semanticLabel: fallback,
  );
}

List<MarkdownBlockNode> rawAlignedChildren(AlignedBlockNode n) => n._children;

/// Whether an HTML `<pre>` element holding no `<code>` element wrote [n].
///
/// GitHub's file view draws such a `pre` as written, and draws a `pre` that
/// holds `<code>` in the wrapper it draws indented code in.
bool rawCodeBlockIsBarePre(CodeBlockNode n) => n._barePre;

/// Whether a ```` ```math ```` fence wrote [n], rather than display math
/// written with `$$` or `\[` in a paragraph's place.
bool rawMathBlockIsFenced(MathBlockNode n) => n._fenced;
String? rawAlignedAnchorId(AlignedBlockNode n) => n._anchorId;
bool rawAlignedIsCenterTag(AlignedBlockNode n) => n._isCenterTag;
bool rawAlignedHasExplicitAlign(AlignedBlockNode n) => n._hasExplicitAlign;
AlignedBlockScope rawAlignedScope(AlignedBlockNode n) =>
    AlignedBlockScope.values[n._scopeCode];
HtmlDirection rawAlignedDirection(AlignedBlockNode n) =>
    htmlDirectionOfCode(n._directionCode);
List<MarkdownBlockNode> rawFigureChildren(FigureBlockNode n) => n._children;
List<MarkdownInlineNode> rawFigureCaptionInlines(FigureBlockNode n) =>
    n._captionInlines;
HtmlDirection rawFigureCaptionDirection(FigureBlockNode n) =>
    htmlDirectionOfCode(n._captionDirectionCode);
List<DefinitionGroup> rawDefinitionGroups(DefinitionListNode n) => n._groups;
List<MarkdownInlineNode> rawDefinitionTerm(DefinitionGroup g) => g._term;
List<List<MarkdownBlockNode>> rawDefinitionBodies(DefinitionGroup g) =>
    g._definitions;
HtmlDirection rawDefinitionTermDirection(DefinitionGroup g) =>
    htmlDirectionOfCode(g._termDirectionCode);
Uint8List? rawDefinitionDirections(DefinitionGroup g) =>
    g._definitionDirections;
bool rawDefinitionListFromHtml(DefinitionListNode n) =>
    (n._flags & _definitionListFromHtmlBit) != 0;
Int32List? rawDefinitionListDivScopes(DefinitionListNode n) => n._divScopes;
List<MarkdownBlockNode> rawFootnoteDefChildren(FootnoteDefinitionNode n) =>
    n._children;
List<FootnoteDefinitionNode> rawFootnoteSectionDefs(FootnoteSectionNode n) =>
    n._definitions;

List<MarkdownInlineNode> rawEmphasisChildren(EmphasisNode n) => n._children;
List<MarkdownInlineNode> rawStrongChildren(StrongNode n) => n._children;
List<MarkdownInlineNode> rawStrikethroughChildren(StrikethroughNode n) =>
    n._children;
List<MarkdownInlineNode> rawHighlightChildren(HighlightNode n) => n._children;
List<MarkdownInlineNode> rawSubscriptChildren(SubscriptNode n) => n._children;
List<MarkdownInlineNode> rawSuperscriptChildren(SuperscriptNode n) =>
    n._children;
List<MarkdownInlineNode> rawLinkChildren(LinkNode n) => n._children;
String? rawLinkAnchorId(LinkNode n) => n._anchorId;
String? rawLinkAnchorName(LinkNode n) => n._anchorName;
List<MarkdownInlineNode> rawKbdChildren(KbdInlineNode n) => n._children;
List<MarkdownInlineNode> rawAbbrChildren(AbbrInlineNode n) => n._children;
List<MarkdownInlineNode> rawAnchorChildren(AnchorInlineNode n) => n._children;
bool rawAnchorHasExplicitId(AnchorInlineNode n) => n._hasExplicitId;

/// Whether [n] is the navigation target of the `id` written on the raw
/// start tag after it, a kept phrasing tag the HTML export writes with that
/// `id` as GitHub does, so the export writes no element for [n].
bool anchorIdOnTag(AnchorInlineNode n) => n._idOnTag;

/// Formats GitHub-style footnote back-reference arrows (`'↩'`, `'↩ ↩2'`, ...).
String formatFootnoteBackrefs(int referenceCount) {
  final int count = referenceCount > 0 ? referenceCount : 1;
  if (count == 1) {
    return '↩';
  }
  final StringBuffer out = StringBuffer('↩');
  for (int occ = 2; occ <= count; occ++) {
    out
      ..write(' ↩')
      ..write(occ);
  }
  return out.toString();
}

/// Where a footnote definition's back-reference links sit relative to its body.
///
/// Rendered text and the Flutter renderer both read this one rule.
enum FootnoteBackrefPlacement {
  /// Appended to the definition's trailing [ParagraphNode].
  joinLastParagraph,

  /// Placed on a new line after the definition's trailing non-paragraph block.
  afterLastBlock,

  /// Rendered alone because the definition has no child blocks.
  alone,
}

/// Returns where [def]'s back-reference links sit relative to its body blocks.
FootnoteBackrefPlacement footnoteBackrefPlacement(FootnoteDefinitionNode def) {
  final List<MarkdownBlockNode> children = rawFootnoteDefChildren(def);
  if (children.isEmpty) {
    return FootnoteBackrefPlacement.alone;
  }
  return children.last is ParagraphNode
      ? FootnoteBackrefPlacement.joinLastParagraph
      : FootnoteBackrefPlacement.afterLastBlock;
}

/// Whether [def]'s back-reference run is preceded by a space separator.
///
/// Returns `true` only when [footnoteBackrefPlacement] returns
/// [FootnoteBackrefPlacement.joinLastParagraph] and the trailing paragraph's
/// inlines draw a line box under [resolveHtml] and [softBreakAsHardBreak].
bool footnoteBackrefLeadingSpace(
  FootnoteDefinitionNode def, {
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
}) {
  if (footnoteBackrefPlacement(def) !=
      FootnoteBackrefPlacement.joinLastParagraph) {
    return false;
  }
  final ParagraphNode last = rawFootnoteDefChildren(def).last as ParagraphNode;
  return inlinesDrawLine(
    rawParagraphInlines(last),
    resolveHtml: resolveHtml,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
}

/// Whether [node] is rendered as an inline-block list inside a footnote.
@internal
bool isFootnoteInlineBlockList(ListNode node, {required bool inFootnote}) =>
    !node.ordered && inFootnote;

final DebugCounterSlot<LineQueryWork> _lineQueryWork =
    DebugCounterSlot<LineQueryWork>();

/// Span reads counted by [countLineQueryWork].
@visibleForTesting
final class LineQueryWork {
  /// Reads of a block's or definition group's span, at every level of a
  /// line query.
  int childSpanReads = 0;

  /// Reads of a footnote definition's span in the footnote section's scans.
  int footnoteSpanReads = 0;

  /// Linear passes over the footnote section's definitions.
  int footnoteScans = 0;

  /// Levels of the descent whose line fell in a gap that was checked for a
  /// footnote definition.
  int footnoteGapChecks = 0;
}

/// Runs [action] and returns its result paired with the span reads the line
/// queries (`resolveBlockPathAtLine` and `resolveLineOfBlockPath`) made
/// inside [action]. Counted in debug builds only.
@visibleForTesting
(T, LineQueryWork) countLineQueryWork<T>(T Function() action) {
  final LineQueryWork work = LineQueryWork();
  final T result = _lineQueryWork.run(work, action);
  return (result, work);
}

@pragma('vm:prefer-inline')
void _countChildSpanRead() {
  assert(() {
    final LineQueryWork? work = _lineQueryWork.current;
    if (work != null) {
      work.childSpanReads++;
    }
    return true;
  }());
}

@pragma('vm:prefer-inline')
void _countFootnoteScan(int definitions) {
  assert(() {
    final LineQueryWork? work = _lineQueryWork.current;
    if (work != null) {
      work.footnoteScans++;
      work.footnoteSpanReads += definitions;
    }
    return true;
  }());
}

@pragma('vm:prefer-inline')
void _countFootnoteGapCheck() {
  assert(() {
    final LineQueryWork? work = _lineQueryWork.current;
    if (work != null) {
      work.footnoteGapChecks++;
    }
    return true;
  }());
}

int _shiftedLine(int rawLine, int lineDelta) =>
    rawLine == 0 ? 0 : rawLine + lineDelta;

/// The lines a line query uses for a direct child of [parent] whose
/// parse-time lines, in document coordinates, are [startLine] to [endLine].
/// This is the only place a line query corrects a parse-time line.
///
/// R1: a child of an [AlertNode] that starts on the alert's first line is
/// the body carried on in the marker paragraph, whose first body line is the
/// next line, so it starts one line later.
///
/// Every other child keeps its parse-time lines, a definition's blocks
/// included, since each spans its own source. A line before a container's
/// first child or after its last child resolves to the container (R2),
/// which the descent applies with these lines.
(int, int) _effectiveLines(
  MarkdownBlockNode? parent,
  int startLine,
  int endLine,
) {
  if (parent is AlertNode && startLine == parent.span.startLine) {
    assert(endLine > startLine, 'an alert body starts after its marker');
    return (startLine + 1, endLine);
  }
  return (startLine, endLine);
}

/// The effective lines of [rawChild], a direct child of [parent] stored with
/// [parent]'s child line delta [lineDelta].
@pragma('vm:prefer-inline')
(int, int) _childLines(
  MarkdownBlockNode? parent,
  MarkdownBlockNode rawChild,
  int lineDelta,
) {
  _countChildSpanRead();
  final SourceSpan s = rawChild.span;
  return _effectiveLines(
    parent,
    _shiftedLine(s.startLine, lineDelta),
    _shiftedLine(s.endLine, lineDelta),
  );
}

int _binarySearchFirstEndAtOrAfter<T extends MarkdownBlockNode>(
  MarkdownBlockNode? parent,
  List<T> items,
  int len,
  int targetLine,
  int lineDelta,
) {
  int low = 0;
  int high = len - 1;
  int found = -1;
  while (low <= high) {
    final int mid = (low + high) >>> 1;
    final (_, int endLine) = _childLines(parent, items[mid], lineDelta);
    if (endLine >= targetLine) {
      found = mid;
      high = mid - 1;
    } else {
      low = mid + 1;
    }
  }
  return found;
}

int _binarySearchFirstGroupEndAtOrAfter(
  List<DefinitionGroup> groups,
  int len,
  int targetLine,
  int lineDelta,
) {
  int low = 0;
  int high = len - 1;
  int found = -1;
  while (low <= high) {
    final int mid = (low + high) >>> 1;
    _countChildSpanRead();
    final int endLine = _shiftedLine(groups[mid].span.endLine, lineDelta);
    if (endLine >= targetLine) {
      found = mid;
      high = mid - 1;
    } else {
      low = mid + 1;
    }
  }
  return found;
}

int _binarySearchFirstDefEndAtOrAfter(
  List<List<MarkdownBlockNode>> defs,
  int targetLine,
  int lineDelta,
) {
  int low = 0;
  int high = defs.length - 1;
  int found = -1;
  while (low <= high) {
    final int mid = (low + high) >>> 1;
    int probe = mid;
    while (probe <= high && defs[probe].isEmpty) {
      probe++;
    }
    if (probe > high) {
      high = mid - 1;
      continue;
    }
    _countChildSpanRead();
    final int endLine = _shiftedLine(defs[probe].last.span.endLine, lineDelta);
    if (endLine >= targetLine) {
      found = probe;
      high = mid - 1;
    } else {
      low = probe + 1;
    }
  }
  return found;
}

/// Stateless lookups over a footnote section's definitions, each one linear
/// pass over the stored definitions reading only their line numbers.
final class _FootnoteLookupContext {
  _FootnoteLookupContext({
    required this.section,
    this.containers = const <MarkdownBlockNode>[],
  });

  final FootnoteSectionNode section;
  final List<MarkdownBlockNode> containers;

  bool mayOverlap(int minLine, int maxLine) {
    if (minLine > maxLine) {
      return false;
    }
    final SourceSpan s = section.span;
    if (s.startLine > 0) {
      return s.endLine >= minLine && s.startLine <= maxLine;
    }
    return section._definitions.isNotEmpty;
  }

  FootnoteDefinitionNode _shifted(FootnoteDefinitionNode raw) =>
      raw.shiftSpan(section._childOffsetDelta, section._childLineDelta);

  /// The innermost definition whose lines contain [targetLine].
  FootnoteDefinitionNode? findExactAt(int targetLine) {
    if (!mayOverlap(targetLine, targetLine)) {
      return null;
    }
    final List<FootnoteDefinitionNode> defs = section._definitions;
    final int lineD = section._childLineDelta;
    _countFootnoteScan(defs.length);
    final _InnermostPick pick = _InnermostPick(this);
    for (int i = 0; i < defs.length; i++) {
      final SourceSpan sp = defs[i].span;
      final int start = _shiftedLine(sp.startLine, lineD);
      final int end = _shiftedLine(sp.endLine, lineD);
      if (start <= 0 || start > targetLine || end < targetLine) {
        continue;
      }
      pick.offer(defs[i], start, end);
    }
    return pick.result;
  }

  /// The first definition starting at or after [minStartLine]: the earliest
  /// start line, then the innermost of those starting on it.
  FootnoteDefinitionNode? _firstStartingAtOrAfter(int minStartLine) {
    final List<FootnoteDefinitionNode> defs = section._definitions;
    final int lineD = section._childLineDelta;
    _countFootnoteScan(defs.length);
    final _InnermostPick pick = _InnermostPick(this);
    for (int i = 0; i < defs.length; i++) {
      final SourceSpan sp = defs[i].span;
      final int start = _shiftedLine(sp.startLine, lineD);
      if (start <= 0 || start < minStartLine) {
        continue;
      }
      if (pick.best != null && start > pick.start) {
        continue;
      }
      if (pick.best != null && start < pick.start) {
        pick.best = null;
      }
      pick.offer(defs[i], start, _shiftedLine(sp.endLine, lineD));
    }
    return pick.result;
  }

  FootnoteDefinitionNode? findFirstInRange(int minStartLine, int maxStartLine) {
    _countFootnoteGapCheck();
    if (!mayOverlap(minStartLine, maxStartLine)) {
      return null;
    }
    final FootnoteDefinitionNode? fn = _firstStartingAtOrAfter(minStartLine);
    if (fn != null && fn.span.startLine <= maxStartLine) {
      return fn;
    }
    return null;
  }

  FootnoteDefinitionNode? findFirstAtOrAfter(int minStartLine) {
    _countFootnoteGapCheck();
    final SourceSpan s = section.span;
    if (s.startLine > 0 && s.endLine < minStartLine) {
      return null;
    }
    return _firstStartingAtOrAfter(minStartLine);
  }

  /// The innermost of the definitions with the latest end line.
  FootnoteDefinitionNode? findLatest() {
    final List<FootnoteDefinitionNode> defs = section._definitions;
    final int lineD = section._childLineDelta;
    _countFootnoteScan(defs.length);
    final _InnermostPick pick = _InnermostPick(this);
    for (int i = 0; i < defs.length; i++) {
      final SourceSpan sp = defs[i].span;
      if (sp.startLine <= 0) {
        continue;
      }
      final int end = _shiftedLine(sp.endLine, lineD);
      if (pick.best != null && end < pick.end) {
        continue;
      }
      if (pick.best != null && end > pick.end) {
        pick.best = null;
      }
      pick.offer(defs[i], _shiftedLine(sp.startLine, lineD), end);
    }
    return pick.result;
  }
}

/// The innermost of the definitions one pass offers: the later start line,
/// then the earlier end line, then, of two with the same lines,
/// [_holdsContent], then the later stored.
final class _InnermostPick {
  _InnermostPick(this.ctx);

  final _FootnoteLookupContext ctx;
  FootnoteDefinitionNode? best;
  int start = 0;
  int end = 0;

  void offer(FootnoteDefinitionNode d, int s, int e) {
    final FootnoteDefinitionNode? b = best;
    if (b == null || s > start || (s == start && e < end)) {
      best = d;
      start = s;
      end = e;
      return;
    }
    if (s != start || e != end) {
      return;
    }
    final bool dHolds = _holdsContent(d);
    final bool bHolds = _holdsContent(b);
    if ((dHolds && !bHolds) ||
        (dHolds == bHolds && d.span.startOffset >= b.span.startOffset)) {
      best = d;
    }
  }

  FootnoteDefinitionNode? get result {
    final FootnoteDefinitionNode? b = best;
    return b == null ? null : ctx._shifted(b);
  }
}

/// Of two footnote definitions with the same lines, the outer one holds
/// only what the inner one was moved out of: nothing, or a single chain of
/// block quotes, lists and list items, each with one child, ending in one
/// with no children. Whether [def] holds anything else: a block of another
/// type, or a container with two or more children. Reads only child-list
/// lengths, O(depth).
bool _holdsContent(FootnoteDefinitionNode def) {
  List<MarkdownBlockNode> kids = def._children;
  while (kids.length == 1) {
    final MarkdownBlockNode b = kids.first;
    switch (b) {
      case BlockQuoteNode():
        kids = b._children;
      case ListNode():
        kids = b._items;
      case ListItemNode():
        kids = b._children;
      default:
        return true;
    }
  }
  return kids.isNotEmpty;
}

void _redirectToFootnote(
  List<MarkdownBlockNode> path,
  FootnoteDefinitionNode fn,
  _FootnoteLookupContext fnCtx,
) {
  path
    ..clear()
    ..addAll(fnCtx.containers)
    ..add(fnCtx.section)
    ..add(fn);
  _descendBlockAtLine(path, fn, fn.span.startLine, fnCtx);
}

void _descendBlockListAtLine<T extends MarkdownBlockNode>(
  List<MarkdownBlockNode> path,
  MarkdownBlockNode parent,
  List<T> rawChildren,
  int offD,
  int lineD,
  int line,
  _FootnoteLookupContext? fnCtx, {
  required bool allowLeadingGapFootnote,
  required int trailingGapMaxLine,
}) {
  if (rawChildren.isEmpty) {
    if (allowLeadingGapFootnote && fnCtx != null && trailingGapMaxLine > line) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        line + 1,
        trailingGapMaxLine,
      );
      if (gapFn != null) {
        _redirectToFootnote(path, gapFn, fnCtx);
      }
    }
    return;
  }
  final (int firstStart, _) = _childLines(parent, rawChildren.first, lineD);
  final (_, int lastEnd) = _childLines(parent, rawChildren.last, lineD);
  if (firstStart <= 0) {
    return;
  }
  if (line < firstStart) {
    final int upper = holdsChildBlockLists(rawChildren.first)
        ? firstStart
        : firstStart - 1;
    if (allowLeadingGapFootnote && fnCtx != null && upper > line) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        line + 1,
        upper,
      );
      if (gapFn != null) {
        _redirectToFootnote(path, gapFn, fnCtx);
      }
    }
    return;
  }
  if (line > lastEnd) {
    if (fnCtx != null && trailingGapMaxLine > line) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        line + 1,
        trailingGapMaxLine,
      );
      if (gapFn != null) {
        _redirectToFootnote(path, gapFn, fnCtx);
      }
    }
    return;
  }
  final int idx = _binarySearchFirstEndAtOrAfter(
    parent,
    rawChildren,
    rawChildren.length,
    line,
    lineD,
  );
  final T raw = rawChildren[idx];
  final (int childStart, int childEnd) = _childLines(parent, raw, lineD);
  if (raw is FootnoteSectionNode) {
    if (fnCtx != null) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        line + 1,
        childEnd,
      );
      if (gapFn != null) {
        _redirectToFootnote(path, gapFn, fnCtx);
      }
    }
    return;
  }
  if (fnCtx != null && childStart > line) {
    final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
      line + 1,
      holdsChildBlockLists(raw) ? childStart : childStart - 1,
    );
    if (gapFn != null) {
      _redirectToFootnote(path, gapFn, fnCtx);
      return;
    }
  }
  final MarkdownBlockNode child = raw.shiftSpan(offD, lineD);
  path.add(child);
  _descendBlockAtLine(
    path,
    child,
    childStart > line ? childStart : line,
    fnCtx,
  );
}

/// Package-internal: the node that the child-index path [partPath] of an
/// [HtmlRunAttachment.partToPath] entry reaches from [parent], the run node
/// the entry belongs to, or null when [parent] holds no such node.
MarkdownBlockNode? foldPartAtPath(
  MarkdownBlockNode parent,
  List<int> partPath,
) => _targetOfPartPath(parent, partPath);

MarkdownBlockNode? _targetOfPartPath(
  MarkdownBlockNode parent,
  List<int> partPath,
) {
  MarkdownBlockNode current = parent;
  int offD = 0;
  int lineD = 0;
  for (int i = 0; i < partPath.length; i++) {
    final ({MarkdownBlockNode child, int offD, int lineD})? step =
        _childBlockAtIndex(current, partPath[i], offD, lineD);
    if (step == null) {
      return null;
    }
    current = step.child;
    offD = step.offD;
    lineD = step.lineD;
  }
  return current;
}

bool _descendByRunAttachmentPartToPath(
  List<MarkdownBlockNode> path,
  MarkdownBlockNode parent,
  HtmlRunAttachment att,
  int line,
  _FootnoteLookupContext? fnCtx,
) {
  final List<({SourceSpan span, List<int> path})>? parts = att.partToPath;
  if (parts == null || parts.isEmpty) {
    return false;
  }
  final int delta = att.lineDelta;
  final int firstStart = _shiftedLine(parts.first.span.startLine, delta);
  final int lastEnd = _shiftedLine(parts.last.span.endLine, delta);
  if (firstStart <= 0) {
    return true;
  }
  if (line < firstStart) {
    if (fnCtx != null) {
      final MarkdownBlockNode? firstTarget = _targetOfPartPath(
        parent,
        parts.first.path,
      );
      final int upper = firstTarget != null && holdsChildBlockLists(firstTarget)
          ? firstStart
          : firstStart - 1;
      if (upper > line) {
        final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
          line + 1,
          upper,
        );
        if (gapFn != null) {
          _redirectToFootnote(path, gapFn, fnCtx);
        }
      }
    }
    return true;
  }
  if (line > lastEnd) {
    final int trailingMax = parent.span.endLine;
    if (fnCtx != null && trailingMax > line) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        line + 1,
        trailingMax,
      );
      if (gapFn != null) {
        _redirectToFootnote(path, gapFn, fnCtx);
      }
    }
    return true;
  }
  int low = 0;
  int high = parts.length - 1;
  int found = -1;
  while (low <= high) {
    final int mid = (low + high) >>> 1;
    final int endLine = _shiftedLine(parts[mid].span.endLine, delta);
    if (endLine >= line) {
      found = mid;
      high = mid - 1;
    } else {
      low = mid + 1;
    }
  }
  if (found < 0) {
    return true;
  }
  final ({SourceSpan span, List<int> path}) entry = parts[found];
  final int entryStart = _shiftedLine(entry.span.startLine, delta);
  if (fnCtx != null && entryStart > line) {
    final MarkdownBlockNode? target = _targetOfPartPath(parent, entry.path);
    final int upper = target != null && holdsChildBlockLists(target)
        ? entryStart
        : entryStart - 1;
    if (upper > line) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        line + 1,
        upper,
      );
      if (gapFn != null) {
        _redirectToFootnote(path, gapFn, fnCtx);
        return true;
      }
    }
  }
  MarkdownBlockNode current = parent;
  int offD = 0;
  int lineD = 0;
  for (int i = 0; i < entry.path.length; i++) {
    final ({MarkdownBlockNode child, int offD, int lineD})? step =
        _childBlockAtIndex(current, entry.path[i], offD, lineD);
    if (step == null) {
      return true;
    }
    current = step.child;
    offD = step.offD;
    lineD = step.lineD;
    path.add(
      offD == 0 && lineD == 0 ? current : current.shiftSpan(offD, lineD),
    );
  }
  if (entry.path.isNotEmpty) {
    final MarkdownBlockNode leaf = path.last;
    if (leaf is! FootnoteSectionNode && holdsChildBlockLists(leaf)) {
      _descendBlockAtLine(
        path,
        leaf,
        entryStart > line ? entryStart : line,
        fnCtx,
      );
    }
  }
  return true;
}

void _descendTableAtLine(
  List<MarkdownBlockNode> path,
  TableNode parent,
  int line,
  _FootnoteLookupContext? fnCtx,
) {
  List<MarkdownBlockNode>? chosenList;
  int chosenOffD = 0;
  int chosenLineD = 0;
  List<MarkdownBlockNode>? fallbackList;
  int fallbackOffD = 0;
  int fallbackLineD = 0;
  int fallbackFirstStart = 0;
  forEachChildBlockListWithDeltas(parent, 0, 0, (
    List<MarkdownBlockNode> list,
    int childOffD,
    int childLineD,
  ) {
    if (chosenList != null || list.isEmpty) {
      return;
    }
    final (int firstStart, _) = _childLines(parent, list.first, childLineD);
    final (_, int lastEnd) = _childLines(parent, list.last, childLineD);
    if (firstStart <= 0) {
      return;
    }
    if (firstStart <= line && line <= lastEnd) {
      chosenList = list;
      chosenOffD = childOffD;
      chosenLineD = childLineD;
    } else if (firstStart > line &&
        (fallbackList == null || firstStart < fallbackFirstStart)) {
      fallbackList = list;
      fallbackOffD = childOffD;
      fallbackLineD = childLineD;
      fallbackFirstStart = firstStart;
    }
  });
  final List<MarkdownBlockNode>? targetList = chosenList ?? fallbackList;
  if (targetList == null) {
    return;
  }
  _descendBlockListAtLine(
    path,
    parent,
    targetList,
    chosenList != null ? chosenOffD : fallbackOffD,
    chosenList != null ? chosenLineD : fallbackLineD,
    line,
    fnCtx,
    allowLeadingGapFootnote: false,
    trailingGapMaxLine: 0,
  );
}

void _descendBlockAtLine(
  List<MarkdownBlockNode> path,
  MarkdownBlockNode parent,
  int line,
  _FootnoteLookupContext? fnCtx,
) {
  final HtmlRunAttachment? att = htmlRunAttachmentOf(parent);
  if (att != null &&
      _descendByRunAttachmentPartToPath(path, parent, att, line, fnCtx)) {
    return;
  }
  if (!holdsChildBlockLists(parent)) {
    return;
  }
  switch (parent) {
    case BlockQuoteNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: true,
        trailingGapMaxLine: parent.span.endLine,
      );
    case AlertNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: line > parent.span.startLine,
        trailingGapMaxLine: parent.span.endLine,
      );
    case ListNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._items,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: true,
        trailingGapMaxLine: parent.span.endLine,
      );
    case ListItemNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: true,
        trailingGapMaxLine: parent.span.endLine,
      );
    case DetailsBlockNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: false,
        trailingGapMaxLine: 0,
      );
    case AlignedBlockNode():
      final bool onAlignedTagLine =
          line <= parent.span.startLine || line >= parent.span.endLine;
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: !onAlignedTagLine,
        trailingGapMaxLine: onAlignedTagLine ? 0 : parent.span.endLine - 1,
      );
    case FigureBlockNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: false,
        trailingGapMaxLine: 0,
      );
    case DefinitionListNode():
      _descendDefinitionListAtLine(path, parent, line, fnCtx);
    case FootnoteDefinitionNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._children,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        fnCtx,
        allowLeadingGapFootnote: true,
        trailingGapMaxLine: parent.span.endLine,
      );
    case TableNode():
      _descendTableAtLine(path, parent, line, fnCtx);
    case HtmlBlockNode():
      _descendBlockListAtLine(
        path,
        parent,
        parent._preResolved!.blocks,
        parent._childOffsetDelta,
        parent._childLineDelta,
        line,
        null,
        allowLeadingGapFootnote: false,
        trailingGapMaxLine: 0,
      );
    case FootnoteSectionNode():
      return;
    default:
      // [holdsChildBlockLists] owns the set of blocks that hold none; every other
      // type has its arm above.
      assert(
        !holdsChildBlockLists(parent),
        'a block that holds blocks has no arm',
      );
  }
}

void _descendDefinitionListAtLine(
  List<MarkdownBlockNode> path,
  DefinitionListNode parent,
  int line,
  _FootnoteLookupContext? fnCtx,
) {
  final List<DefinitionGroup> groups = parent._groups;
  if (groups.isEmpty) {
    return;
  }
  final int pOffD = parent._childOffsetDelta;
  final int pLineD = parent._childLineDelta;
  _countChildSpanRead();
  final int firstStart = _shiftedLine(groups.first.span.startLine, pLineD);
  _countChildSpanRead();
  final int lastEnd = _shiftedLine(groups.last.span.endLine, pLineD);
  if (firstStart <= 0 || line < firstStart || line > lastEnd) {
    return;
  }
  final int gIdx = _binarySearchFirstGroupEndAtOrAfter(
    groups,
    groups.length,
    line,
    pLineD,
  );
  final DefinitionGroup group = groups[gIdx];
  _countChildSpanRead();
  final int gStart = _shiftedLine(group.span.startLine, pLineD);
  if (fnCtx != null && gStart > line + 1) {
    final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
      line + 1,
      gStart - 1,
    );
    if (gapFn != null) {
      _redirectToFootnote(path, gapFn, fnCtx);
      return;
    }
  }
  final List<List<MarkdownBlockNode>> defs = group._definitions;
  if (defs.isEmpty) {
    return;
  }
  final int effectiveGroupLine = gStart > line ? gStart : line;
  final int totalOffD = pOffD + group._childOffsetDelta;
  final int totalLineD = pLineD + group._childLineDelta;
  int dIdx = _binarySearchFirstDefEndAtOrAfter(
    defs,
    effectiveGroupLine,
    totalLineD,
  );
  int defLookupLine = effectiveGroupLine;
  if (dIdx < 0) {
    for (int i = defs.length - 1; i >= 0; i--) {
      if (defs[i].isNotEmpty) {
        dIdx = i;
        _countChildSpanRead();
        final int de = _shiftedLine(defs[i].last.span.endLine, totalLineD);
        if (de > 0) {
          defLookupLine = de;
        }
        break;
      }
    }
  }
  if (dIdx < 0) {
    return;
  }
  final List<MarkdownBlockNode> targetDef = defs[dIdx];
  final int bIdx = _binarySearchFirstEndAtOrAfter(
    parent,
    targetDef,
    targetDef.length,
    defLookupLine,
    totalLineD,
  );
  if (bIdx < 0) {
    return;
  }
  final (int childStart, _) = _childLines(parent, targetDef[bIdx], totalLineD);
  if (fnCtx != null && (dIdx > 0 || bIdx > 0) && childStart > defLookupLine) {
    final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
      defLookupLine + 1,
      holdsChildBlockLists(targetDef[bIdx]) ? childStart : childStart - 1,
    );
    if (gapFn != null) {
      _redirectToFootnote(path, gapFn, fnCtx);
      return;
    }
  }
  final MarkdownBlockNode child = targetDef[bIdx].shiftSpan(
    totalOffD,
    totalLineD,
  );
  path.add(child);
  _descendBlockAtLine(
    path,
    child,
    childStart > defLookupLine ? childStart : defLookupLine,
    fnCtx,
  );
}

/// Package-internal walk resolving the outer-to-inner block path from [root]
/// to the block whose [MarkdownBlockNode.blockId] is [blockId], or `null`
/// when neither [root] nor a block below it has that id.
///
/// The walk descends exactly the blocks [holdsChildBlockLists] accepts, reading their
/// stored children with the offset and line deltas accumulated from [root],
/// so a visited block is never copied. Only the entries of the found path
/// are shifted, each with the deltas [resolveBlockPathAtLine] gives it, so
/// [resolveLineOfBlockPath] reads the same nodes for either path.
List<MarkdownBlockNode>? resolveBlockPathToId(
  MarkdownBlockNode root,
  String blockId,
) {
  final List<MarkdownBlockNode>? innerFirst = _pathToIdFrom(
    root,
    0,
    0,
    blockId,
  );
  if (innerFirst == null) {
    return null;
  }
  return freezeFreshList(innerFirst.reversed.toList(growable: false));
}

/// The path from [raw], stored with the deltas [offD] and [lineD], to the
/// block with [id], innermost entry first, or `null`.
List<MarkdownBlockNode>? _pathToIdFrom(
  MarkdownBlockNode raw,
  int offD,
  int lineD,
  String id,
) {
  if (raw.blockId == id) {
    return <MarkdownBlockNode>[raw.shiftSpan(offD, lineD)];
  }
  if (!holdsChildBlockLists(raw)) {
    return null;
  }
  List<MarkdownBlockNode>? found;
  forEachChildBlockListWithDeltas(raw, offD, lineD, (
    List<MarkdownBlockNode> children,
    int childOffD,
    int childLineD,
  ) {
    found ??= _pathToIdIn(children, childOffD, childLineD, id);
  });
  found?.add(raw.shiftSpan(offD, lineD));
  return found;
}

/// The first path to the block with [id] below one of [rawChildren], stored
/// with the deltas [offD] and [lineD], innermost entry first, or `null`.
List<MarkdownBlockNode>? _pathToIdIn(
  List<MarkdownBlockNode> rawChildren,
  int offD,
  int lineD,
  String id,
) {
  for (int i = 0; i < rawChildren.length; i++) {
    final List<MarkdownBlockNode>? found = _pathToIdFrom(
      rawChildren[i],
      offD,
      lineD,
      id,
    );
    if (found != null) {
      return found;
    }
  }
  return null;
}

/// Package-internal logarithmic search resolving the outer-to-inner block
/// path at 1-based normalized [line], from parse-time spans through
/// [_effectiveLines]. Keeps no state between calls.
List<MarkdownBlockNode> resolveBlockPathAtLine(
  List<MarkdownBlockNode> blocks,
  int line,
) {
  if (blocks.isEmpty) {
    return const <MarkdownBlockNode>[];
  }
  final int targetLine = line < 1 ? 1 : line;
  final int totalLen = blocks.length;
  final MarkdownBlockNode lastBlock = blocks[totalLen - 1];
  final bool hasTopLevelFnSec = lastBlock is FootnoteSectionNode;
  final int regularLen = hasTopLevelFnSec ? totalLen - 1 : totalLen;
  final ({FootnoteSectionNode section, List<MarkdownBlockNode> containers})?
  fnInfo = footnoteSectionOf(blocks);
  final FootnoteSectionNode? fnSection = fnInfo?.section;
  final _FootnoteLookupContext? fnCtx = fnInfo != null
      ? _FootnoteLookupContext(
          section: fnInfo.section,
          containers: fnInfo.containers,
        )
      : null;

  final List<MarkdownBlockNode> path = <MarkdownBlockNode>[];

  if (fnCtx != null) {
    final FootnoteDefinitionNode? exactFn = fnCtx.findExactAt(targetLine);
    if (exactFn != null) {
      path
        ..addAll(fnCtx.containers)
        ..add(fnSection!)
        ..add(exactFn);
      _descendBlockAtLine(path, exactFn, targetLine, fnCtx);
      return freezeFreshList(path);
    }
  }

  final int regIdx = regularLen > 0
      ? _binarySearchFirstEndAtOrAfter(null, blocks, regularLen, targetLine, 0)
      : -1;
  if (regIdx >= 0) {
    final MarkdownBlockNode candidate = blocks[regIdx];
    _countChildSpanRead();
    final SourceSpan cSpan = candidate.span;
    if (cSpan.startLine > 0 && targetLine >= cSpan.startLine) {
      path.add(candidate);
      _descendBlockAtLine(path, candidate, targetLine, fnCtx);
      return freezeFreshList(path);
    }
    if (fnCtx != null && cSpan.startLine > 0) {
      final FootnoteDefinitionNode? gapFn = fnCtx.findFirstInRange(
        targetLine + 1,
        holdsChildBlockLists(candidate) ? cSpan.startLine : cSpan.startLine - 1,
      );
      if (gapFn != null) {
        path
          ..addAll(fnCtx.containers)
          ..add(fnSection!)
          ..add(gapFn);
        _descendBlockAtLine(path, gapFn, gapFn.span.startLine, fnCtx);
        return freezeFreshList(path);
      }
    }
    path.add(candidate);
    final int effectiveLine = cSpan.startLine > targetLine
        ? cSpan.startLine
        : targetLine;
    _descendBlockAtLine(path, candidate, effectiveLine, fnCtx);
    return freezeFreshList(path);
  }

  if (fnCtx != null) {
    final FootnoteDefinitionNode? nextFn = fnCtx.findFirstAtOrAfter(
      targetLine + 1,
    );
    if (nextFn != null) {
      path
        ..addAll(fnCtx.containers)
        ..add(fnSection!)
        ..add(nextFn);
      _descendBlockAtLine(path, nextFn, nextFn.span.startLine, fnCtx);
      return freezeFreshList(path);
    }
    _countChildSpanRead();
    final int lastRegularEnd = regularLen > 0
        ? blocks[regularLen - 1].span.endLine
        : 0;
    final FootnoteDefinitionNode? latestFn = fnCtx.findLatest();
    if (latestFn != null && latestFn.span.endLine > lastRegularEnd) {
      path
        ..addAll(fnCtx.containers)
        ..add(fnSection!)
        ..add(latestFn);
      _descendBlockAtLine(path, latestFn, latestFn.span.endLine, fnCtx);
      return freezeFreshList(path);
    }
    if (regularLen == 0) {
      // No definition with lines: the section itself.
      path
        ..addAll(fnCtx.containers)
        ..add(fnSection!);
      return freezeFreshList(path);
    }
  }

  _countChildSpanRead();
  final MarkdownBlockNode fallback = blocks[regularLen - 1].span.endLine > 0
      ? blocks[regularLen - 1]
      : blocks[0];
  path.add(fallback);
  if (fallback.span.endLine > 0) {
    _descendBlockAtLine(path, fallback, fallback.span.endLine, fnCtx);
  }
  return freezeFreshList(path);
}

/// The lines of [blockPath] entry [i]: its own span, through
/// [_effectiveLines] for its parent entry.
(int, int) _pathEntryLines(List<MarkdownBlockNode> blockPath, int i) {
  final MarkdownBlockNode block = blockPath[i];
  _countChildSpanRead();
  final SourceSpan s = block.span;
  if (i == 0) {
    return (s.startLine, s.endLine);
  }
  return _effectiveLines(blockPath[i - 1], s.startLine, s.endLine);
}

/// Package-internal reverse mapping from [blockPath] and intra-block [fraction]
/// (`0.0..1.0`) to a 1-based normalized source line, using the same lines as
/// [resolveBlockPathAtLine].
int resolveLineOfBlockPath(List<MarkdownBlockNode> blockPath, double fraction) {
  if (blockPath.isEmpty) {
    return 1;
  }
  final double clamped = fraction.isNaN ? 0.0 : fraction.clamp(0.0, 1.0);
  for (int i = blockPath.length - 1; i >= 0; i--) {
    final (int start, int end) = _pathEntryLines(blockPath, i);
    if (start > 0) {
      return start + ((end - start) * clamped).round();
    }
  }
  return 1;
}

/// The child deltas of a lazily shifted node: the offset and line deltas its
/// children's parse-time spans still need. Every walker that reads raw
/// children reads their deltas through these accessors, one pair per node
/// kind, so it reads the field without a type switch.
int rawHeadingChildOffsetDelta(HeadingNode n) => n._childOffsetDelta;
int rawHeadingChildLineDelta(HeadingNode n) => n._childLineDelta;
int rawParagraphChildOffsetDelta(ParagraphNode n) => n._childOffsetDelta;
int rawParagraphChildLineDelta(ParagraphNode n) => n._childLineDelta;
int rawBlockQuoteChildOffsetDelta(BlockQuoteNode n) => n._childOffsetDelta;
int rawBlockQuoteChildLineDelta(BlockQuoteNode n) => n._childLineDelta;
int rawAlertChildOffsetDelta(AlertNode n) => n._childOffsetDelta;
int rawAlertChildLineDelta(AlertNode n) => n._childLineDelta;
int rawListChildOffsetDelta(ListNode n) => n._childOffsetDelta;
int rawListChildLineDelta(ListNode n) => n._childLineDelta;
int rawListItemChildOffsetDelta(ListItemNode n) => n._childOffsetDelta;
int rawListItemChildLineDelta(ListItemNode n) => n._childLineDelta;
int rawTableChildOffsetDelta(TableNode n) => n._childOffsetDelta;
int rawTableChildLineDelta(TableNode n) => n._childLineDelta;
int rawTableCellChildOffsetDelta(TableCellNode n) => n._childOffsetDelta;
int rawTableCellChildLineDelta(TableCellNode n) => n._childLineDelta;
int rawHtmlChildOffsetDelta(HtmlBlockNode n) => n._childOffsetDelta;
int rawHtmlChildLineDelta(HtmlBlockNode n) => n._childLineDelta;
int rawDetailsChildOffsetDelta(DetailsBlockNode n) => n._childOffsetDelta;
int rawDetailsChildLineDelta(DetailsBlockNode n) => n._childLineDelta;
int rawAlignedChildOffsetDelta(AlignedBlockNode n) => n._childOffsetDelta;
int rawAlignedChildLineDelta(AlignedBlockNode n) => n._childLineDelta;
int rawFigureChildOffsetDelta(FigureBlockNode n) => n._childOffsetDelta;
int rawFigureChildLineDelta(FigureBlockNode n) => n._childLineDelta;
int rawDefinitionListChildOffsetDelta(DefinitionListNode n) =>
    n._childOffsetDelta;
int rawDefinitionListChildLineDelta(DefinitionListNode n) => n._childLineDelta;
int rawDefinitionGroupOffsetDelta(DefinitionGroup g) => g._childOffsetDelta;
int rawDefinitionGroupLineDelta(DefinitionGroup g) => g._childLineDelta;
int rawFootnoteDefChildOffsetDelta(FootnoteDefinitionNode n) =>
    n._childOffsetDelta;
int rawFootnoteDefChildLineDelta(FootnoteDefinitionNode n) => n._childLineDelta;
int rawFootnoteSectionChildOffsetDelta(FootnoteSectionNode n) =>
    n._childOffsetDelta;
int rawFootnoteSectionChildLineDelta(FootnoteSectionNode n) =>
    n._childLineDelta;

SourceSpan createUncheckedSpan({
  required int startOffset,
  required int endOffset,
  required int startLine,
  required int endLine,
}) => SourceSpan._unchecked(
  startOffset: startOffset,
  endOffset: endOffset,
  startLine: startLine,
  endLine: endLine,
);

int _hashCombine(int hash, int value) {
  int h = 0x1fffffff & (hash + value);
  h = 0x1fffffff & (h + ((0x0007ffff & h) << 10));
  return h ^ (h >> 6);
}

/// [hash] combined with the length and every value of [values].
int _intsContentHash(int hash, List<int> values) {
  int h = _hashCombine(hash, values.length);
  for (int i = 0; i < values.length; i++) {
    h = _hashCombine(h, values[i]);
  }
  return h;
}

int _hashFinish(int hash) {
  int h = 0x1fffffff & (hash + ((0x03ffffff & hash) << 3));
  h = h ^ (h >> 11);
  return 0x1fffffff & (h + ((0x00003fff & h) << 15));
}

int _nullableStringHash(String? s) =>
    s == null ? 0 : _hashFinish(_hashCombine(1, s.hashCode));

int _nullableIntHash(int? n) => n == null ? 0 : _hashFinish(_hashCombine(1, n));

int _frontmatterValueHash(Object? value) {
  if (value == null) {
    return 0;
  }
  if (value is bool) {
    return value ? 2 : 1;
  }
  if (value is int) {
    return _hashFinish(_hashCombine(3, value));
  }
  if (value is double) {
    return _hashFinish(_hashCombine(4, value.hashCode));
  }
  if (value is String) {
    return _hashFinish(_hashCombine(5, value.hashCode));
  }
  if (value is List<Object?>) {
    int h = _hashCombine(6, value.length);
    for (int i = 0; i < value.length; i++) {
      h = _hashCombine(h, _frontmatterValueHash(value[i]));
    }
    return _hashFinish(h);
  }
  if (value is Map<Object?, Object?>) {
    return _frontmatterMapHash(value);
  }
  return value.hashCode;
}

int _frontmatterMapHash(Map<Object?, Object?> map) {
  int sum = 0;
  int xor = 0;
  for (final MapEntry<Object?, Object?> e in map.entries) {
    final int entryHash = _hashFinish(
      _hashCombine(
        _frontmatterValueHash(e.key),
        _frontmatterValueHash(e.value),
      ),
    );
    sum = (sum + entryHash) & 0x1fffffff;
    xor ^= entryHash;
  }
  int h = _hashCombine(map.length, sum);
  h = _hashCombine(h, xor);
  return _hashFinish(h);
}

int _frontmatterContentHash(MarkdownFrontmatter fm) {
  int h = _hashCombine(fm.format.hashCode, fm.raw.hashCode);
  h = _hashCombine(h, _frontmatterMapHash(fm._entries));
  if (fm.omittedEntryCount != 0) {
    h = _hashCombine(h, fm.omittedEntryCount);
  }
  return _hashFinish(h);
}

int _blocksContentHash(List<MarkdownBlockNode> blocks) {
  int h = blocks.length;
  for (int i = 0; i < blocks.length; i++) {
    h = _hashCombine(h, blocks[i].contentHash);
  }
  return _hashFinish(h);
}

/// The content hash of a table row's [cells]; [holdsBlocks] says whether
/// the table's cells may hold blocks, which then join the hash.
int _tableRowContentHash(List<TableCellNode> cells, bool holdsBlocks) {
  int h = cells.length;
  for (int i = 0; i < cells.length; i++) {
    final TableCellNode cell = cells[i];
    h = _hashCombine(h, cell.alignment.index);
    if (cell.colspan != 1) {
      h = _hashCombine(h, cell.colspan);
    }
    if (cell.rowspan != 1) {
      h = _hashCombine(h, 31 ^ cell.rowspan);
    }
    if (cell._isHtmlHeaderCell) {
      h = _hashCombine(h, 1);
    }
    final int direction = cell._directionCode;
    if (direction != 0) {
      h = _hashCombine(h, 16 + direction);
    }
    h = _hashCombine(h, _inlinesContentHash(cell._children));
    if (holdsBlocks) {
      final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(cell);
      if (cellBlocks.isNotEmpty) {
        h = _hashCombine(h, _blocksContentHash(cellBlocks));
      }
    }
  }
  return _hashFinish(h);
}

int _inlinesContentHash(List<MarkdownInlineNode> nodes) {
  int h = nodes.length;
  for (int i = 0; i < nodes.length; i++) {
    h = _hashCombine(h, _inlineContentHash(nodes[i]));
  }
  return _hashFinish(h);
}

int _inlineContentHash(MarkdownInlineNode node) {
  switch (node) {
    case TextNode():
      return _hashFinish(_hashCombine(101, node.text.hashCode));
    case SoftBreakNode():
      return _hashFinish(102);
    case HardBreakNode():
      return _hashFinish(103);
    case CodeSpanNode():
      return _hashFinish(_hashCombine(104, node.literal.hashCode));
    case EmphasisNode():
      int h = _hashCombine(105, node.delimiter.hashCode);
      h = _hashCombine(h, _inlinesContentHash(node._children));
      return _hashFinish(h);
    case StrongNode():
      int h = _hashCombine(106, node.delimiter.hashCode);
      h = _hashCombine(h, _inlinesContentHash(node._children));
      return _hashFinish(h);
    case StrikethroughNode():
      return _hashFinish(
        _hashCombine(107, _inlinesContentHash(node._children)),
      );
    case HighlightNode():
      return _hashFinish(
        _hashCombine(108, _inlinesContentHash(node._children)),
      );
    case SubscriptNode():
      return _hashFinish(
        _hashCombine(109, _inlinesContentHash(node._children)),
      );
    case SuperscriptNode():
      return _hashFinish(
        _hashCombine(110, _inlinesContentHash(node._children)),
      );
    case LinkNode():
      int h = _hashCombine(111, node.destination.hashCode);
      h = _hashCombine(h, node._hasTitle ? 1 : 0);
      h = _hashCombine(h, node._title.hashCode);
      h = _hashCombine(h, node.isAutolink ? 1 : 0);
      h = _hashCombine(h, node._blockedDestination ? 1 : 0);
      h = _hashCombine(h, _nullableStringHash(node._anchorId));
      h = _hashCombine(h, _nullableStringHash(node._anchorName));
      h = _hashCombine(h, _inlinesContentHash(node._children));
      return _hashFinish(h);
    case ImageNode():
      int h = _hashCombine(112, node.destination.hashCode);
      h = _hashCombine(h, node.alt.hashCode);
      h = _hashCombine(h, _nullableStringHash(node.title));
      h = _hashCombine(h, _nullableIntHash(node.width));
      h = _hashCombine(h, _nullableIntHash(node.height));
      h = _hashCombine(h, _nullableStringHash(node.widthText));
      h = _hashCombine(h, _nullableStringHash(node.heightText));
      h = _hashCombine(h, _nullableStringHash(node.align));
      h = _hashCombine(h, node._blockedDestination ? 1 : 0);
      h = _hashCombine(h, _inlinesContentHash(node._children));
      return _hashFinish(h);
    case MathInlineNode():
      return _hashFinish(_hashCombine(113, node.latex.hashCode));
    case FootnoteRefNode():
      int h = _hashCombine(114, node.label.hashCode);
      h = _hashCombine(h, node.index);
      h = _hashCombine(h, node.occurrenceIndex);
      return _hashFinish(h);
    case KbdInlineNode():
      return _hashFinish(
        _hashCombine(115, _inlinesContentHash(node._children)),
      );
    case AbbrInlineNode():
      int h = _hashCombine(116, node.title.hashCode);
      h = _hashCombine(h, _inlinesContentHash(node._children));
      return _hashFinish(h);
    case AnchorInlineNode():
      int h = _hashCombine(117, node.id.hashCode);
      h = _hashCombine(h, _nullableStringHash(node.name));
      h = _hashCombine(h, node._hasExplicitId ? 1 : 0);
      h = _hashCombine(h, node._idOnTag ? 1 : 0);
      h = _hashCombine(h, _inlinesContentHash(node._children));
      return _hashFinish(h);
    case PictureInlineNode():
      int h = _hashCombine(118, node.lightSource.hashCode);
      h = _hashCombine(h, node.darkSource.hashCode);
      h = _hashCombine(h, node.alt.hashCode);
      h = _hashCombine(h, node.lightSourceSet.hashCode);
      h = _hashCombine(h, _nullableStringHash(node.title));
      h = _hashCombine(h, _nullableIntHash(node.width));
      h = _hashCombine(h, _nullableIntHash(node.height));
      h = _hashCombine(h, _nullableStringHash(node.widthText));
      h = _hashCombine(h, _nullableStringHash(node.heightText));
      h = _hashCombine(h, _nullableStringHash(node.align));
      return _hashFinish(h);
    case InlineBreakNode():
      return _hashFinish(119);
    case RawHtmlInlineNode():
      return _hashFinish(_hashCombine(120, node.html.hashCode));
  }
}

bool _inlinesContentEqual(
  List<MarkdownInlineNode> a,
  List<MarkdownInlineNode> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_inlineContentEqual(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _inlineContentEqual(MarkdownInlineNode a, MarkdownInlineNode b) {
  if (identical(a, b)) {
    return true;
  }
  switch (a) {
    case TextNode():
      return b is TextNode && a.text == b.text;
    case SoftBreakNode():
      return b is SoftBreakNode;
    case HardBreakNode():
      return b is HardBreakNode;
    case CodeSpanNode():
      return b is CodeSpanNode && a.literal == b.literal;
    case EmphasisNode():
      return b is EmphasisNode &&
          a.delimiter == b.delimiter &&
          _inlinesContentEqual(a._children, b._children);
    case StrongNode():
      return b is StrongNode &&
          a.delimiter == b.delimiter &&
          _inlinesContentEqual(a._children, b._children);
    case StrikethroughNode():
      return b is StrikethroughNode &&
          _inlinesContentEqual(a._children, b._children);
    case HighlightNode():
      return b is HighlightNode &&
          _inlinesContentEqual(a._children, b._children);
    case SubscriptNode():
      return b is SubscriptNode &&
          _inlinesContentEqual(a._children, b._children);
    case SuperscriptNode():
      return b is SuperscriptNode &&
          _inlinesContentEqual(a._children, b._children);
    case LinkNode():
      return b is LinkNode &&
          a.destination == b.destination &&
          a._hasTitle == b._hasTitle &&
          a._title == b._title &&
          a.isAutolink == b.isAutolink &&
          a._blockedDestination == b._blockedDestination &&
          a._anchorId == b._anchorId &&
          a._anchorName == b._anchorName &&
          _inlinesContentEqual(a._children, b._children);
    case ImageNode():
      return b is ImageNode &&
          a.destination == b.destination &&
          a.alt == b.alt &&
          a.title == b.title &&
          a.width == b.width &&
          a.height == b.height &&
          a.widthText == b.widthText &&
          a.heightText == b.heightText &&
          a.align == b.align &&
          a._blockedDestination == b._blockedDestination &&
          _inlinesContentEqual(a._children, b._children);
    case MathInlineNode():
      return b is MathInlineNode && a.latex == b.latex;
    case FootnoteRefNode():
      return b is FootnoteRefNode &&
          a.label == b.label &&
          a.index == b.index &&
          a.occurrenceIndex == b.occurrenceIndex;
    case KbdInlineNode():
      return b is KbdInlineNode &&
          _inlinesContentEqual(a._children, b._children);
    case AbbrInlineNode():
      return b is AbbrInlineNode &&
          a.title == b.title &&
          _inlinesContentEqual(a._children, b._children);
    case AnchorInlineNode():
      return b is AnchorInlineNode &&
          a.id == b.id &&
          a.name == b.name &&
          a._hasExplicitId == b._hasExplicitId &&
          a._idOnTag == b._idOnTag &&
          _inlinesContentEqual(a._children, b._children);
    case PictureInlineNode():
      return b is PictureInlineNode &&
          a.lightSource == b.lightSource &&
          a.darkSource == b.darkSource &&
          a.alt == b.alt &&
          a.lightSourceSet == b.lightSourceSet &&
          a.title == b.title &&
          a.width == b.width &&
          a.height == b.height &&
          a.widthText == b.widthText &&
          a.heightText == b.heightText &&
          a.align == b.align;
    case InlineBreakNode():
      return b is InlineBreakNode;
    case RawHtmlInlineNode():
      return b is RawHtmlInlineNode && a.html == b.html;
  }
}

bool _tableRowContentEqual(
  List<TableCellNode> a,
  List<TableCellNode> b,
  bool Function(List<MarkdownBlockNode>, List<MarkdownBlockNode>) blocksEq,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    final TableCellNode ca = a[i];
    final TableCellNode cb = b[i];
    if (ca.alignment != cb.alignment ||
        ca.colspan != cb.colspan ||
        ca._flagFacts != cb._flagFacts ||
        !_inlinesContentEqual(ca._children, cb._children)) {
      return false;
    }
    final List<MarkdownBlockNode> ba = rawTableCellBlocks(ca);
    final List<MarkdownBlockNode> bb = rawTableCellBlocks(cb);
    if ((ba.isNotEmpty || bb.isNotEmpty) && !blocksEq(ba, bb)) {
      return false;
    }
  }
  return true;
}

bool _tableRowsContentEqual(
  List<List<TableCellNode>> a,
  List<List<TableCellNode>> b,
  bool Function(List<MarkdownBlockNode>, List<MarkdownBlockNode>) blocksEq,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_tableRowContentEqual(a[i], b[i], blocksEq)) {
      return false;
    }
  }
  return true;
}

bool _nestedBlockListsContentEqual(
  List<List<MarkdownBlockNode>> a,
  List<List<MarkdownBlockNode>> b,
  bool Function(List<MarkdownBlockNode>, List<MarkdownBlockNode>) blocksEq,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!blocksEq(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _defGroupsContentEqual(
  List<DefinitionGroup> a,
  List<DefinitionGroup> b,
  bool Function(List<MarkdownBlockNode>, List<MarkdownBlockNode>) blocksEq,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    final DefinitionGroup ga = a[i];
    final DefinitionGroup gb = b[i];
    if (ga._flagFacts != gb._flagFacts ||
        !_intListsEqual(ga._definitionDirections, gb._definitionDirections) ||
        !_inlinesContentEqual(ga._term, gb._term) ||
        ga._definitions.length != gb._definitions.length) {
      return false;
    }
    for (int j = 0; j < ga._definitions.length; j++) {
      if (!blocksEq(ga._definitions[j], gb._definitions[j])) {
        return false;
      }
    }
  }
  return true;
}

bool _blocksContentEqual(List<MarkdownBlockNode> a, List<MarkdownBlockNode> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!blockContentEquals(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _debugBlocksStructuralEqual(
  List<MarkdownBlockNode> a,
  List<MarkdownBlockNode> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!debugBlockStructuralContentEquals(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

/// Package-internal structural content comparison excluding [SourceSpan]s,
/// source offsets, and `blockId`s.
bool blockContentEquals(MarkdownBlockNode a, MarkdownBlockNode b) {
  if (identical(a, b) || identical(a.contentIdentity, b.contentIdentity)) {
    return true;
  }
  if (a.runtimeType != b.runtimeType || a.contentHash != b.contentHash) {
    return false;
  }
  return _blockFieldsContentEqual(a, b, _blocksContentEqual);
}

/// Package-internal structural content comparison for one-to-one block checks
/// that avoids evaluating or caching [MarkdownBlockNode.contentHash].
bool blockContentEqualsNoHash(
  MarkdownBlockNode a,
  MarkdownBlockNode b, {
  bool compareHeadingSlugs = true,
}) {
  if (identical(a, b) || identical(a.contentIdentity, b.contentIdentity)) {
    return true;
  }
  if (a.runtimeType != b.runtimeType) {
    return false;
  }
  return _blockFieldsContentEqual(
    a,
    b,
    compareHeadingSlugs
        ? _blocksContentEqualNoHash
        : _blocksContentEqualNoHashNoSlug,
    compareHeadingSlugs: compareHeadingSlugs,
  );
}

bool _blocksContentEqualNoHash(
  List<MarkdownBlockNode> a,
  List<MarkdownBlockNode> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  final ({int head, int tail})? ends = sharedChildEndsOf(a, b);
  final int from = ends?.head ?? 0;
  final int to = a.length - (ends?.tail ?? 0);
  for (int i = from; i < to; i++) {
    assert(() {
      _childPairsCompared.current?.count++;
      return true;
    }());
    if (!blockContentEqualsNoHash(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _blocksContentEqualNoHashNoSlug(
  List<MarkdownBlockNode> a,
  List<MarkdownBlockNode> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  final ({int head, int tail})? ends = sharedChildEndsOf(a, b);
  final int from = ends?.head ?? 0;
  final int to = a.length - (ends?.tail ?? 0);
  for (int i = from; i < to; i++) {
    assert(() {
      _childPairsCompared.current?.count++;
      return true;
    }());
    if (!blockContentEqualsNoHash(a[i], b[i], compareHeadingSlugs: false)) {
      return false;
    }
  }
  return true;
}

/// Verifies structural content equality of [a] and [b] across all fields and
/// descendants without short-circuiting on [MarkdownBlockNode.contentIdentity]
/// or cached [MarkdownBlockNode.contentHash] entries.
@visibleForTesting
bool debugBlockStructuralContentEquals(
  MarkdownBlockNode a,
  MarkdownBlockNode b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.runtimeType != b.runtimeType) {
    return false;
  }
  return _blockFieldsContentEqual(a, b, _debugBlocksStructuralEqual);
}

bool _blockFieldsContentEqual(
  MarkdownBlockNode a,
  MarkdownBlockNode b,
  bool Function(List<MarkdownBlockNode>, List<MarkdownBlockNode>) blocksEq, {
  bool compareHeadingSlugs = true,
}) {
  if (!_sameHtmlInheritedContext(a, b)) {
    return false;
  }
  switch (a) {
    case FrontmatterNode():
      return b is FrontmatterNode && a.frontmatter == b.frontmatter;
    case HeadingNode():
      return b is HeadingNode &&
          a.level == b.level &&
          a.text == b.text &&
          (!compareHeadingSlugs || a.slug == b.slug) &&
          a.explicitId == b.explicitId &&
          a.isSetext == b.isSetext &&
          headingSlugTextOf(a) == headingSlugTextOf(b) &&
          headingOutlineTextOf(a) == headingOutlineTextOf(b) &&
          _inlinesContentEqual(a._children, b._children);
    case ParagraphNode():
      return b is ParagraphNode &&
          a._flagFacts == b._flagFacts &&
          _inlinesContentEqual(a._children, b._children);
    case CodeBlockNode():
      return b is CodeBlockNode &&
          a.info == b.info &&
          a.language == b.language &&
          a.literal == b.literal &&
          a.isFenced == b.isFenced &&
          a.isFenceClosed == b.isFenceClosed &&
          a._barePre == b._barePre;
    case BlockQuoteNode():
      return b is BlockQuoteNode && blocksEq(a._children, b._children);
    case AlertNode():
      return b is AlertNode &&
          a.kind == b.kind &&
          a.title == b.title &&
          blocksEq(a._children, b._children);
    case ListNode():
      return b is ListNode &&
          a._stateFacts == b._stateFacts &&
          a.start == b.start &&
          a.delimiter == b.delimiter &&
          blocksEq(a._items, b._items);
    case ListItemNode():
      return b is ListItemNode &&
          a._stateFacts == b._stateFacts &&
          blocksEq(a._children, b._children);
    case TableNode():
      return b is TableNode &&
          a._omissions == b._omissions &&
          _intListsEqual(_tableRowScopesOf(a), _tableRowScopesOf(b)) &&
          _listEquals(a._alignments, b._alignments) &&
          _nestedBlockListsContentEqual(a._captions, b._captions, blocksEq) &&
          _tableRowContentEqual(a._headers, b._headers, blocksEq) &&
          _tableRowsContentEqual(a._rows, b._rows, blocksEq);
    case ThematicBreakNode():
      return b is ThematicBreakNode;
    case HtmlBlockNode():
      if (b is! HtmlBlockNode ||
          a.blockType != b.blockType ||
          a.literal != b.literal ||
          !_sameHtmlBlockContext(a, b)) {
        return false;
      }
      final HtmlFragmentSource? aPre = a._fragmentSource;
      final HtmlFragmentSource? bPre = b._fragmentSource;
      if (_gathersRunBlocks(a) || _gathersRunBlocks(b)) {
        // They read more than the literal.
        if (aPre == null || bPre == null) {
          return identical(aPre, bPre);
        }
        return blocksEq(aPre.fragment.blocks, bPre.fragment.blocks);
      }
      if (compareHeadingSlugs &&
          aPre != null &&
          bPre != null &&
          (aPre.hasHeadings || bPre.hasHeadings)) {
        return sameResolvedHtmlHeadingSlugs(aPre.fragment, bPre.fragment);
      }
      return true;
    case DetailsBlockNode():
      return b is DetailsBlockNode &&
          a.summary == b.summary &&
          a.initiallyOpen == b.initiallyOpen &&
          a._summaryFlags == b._summaryFlags &&
          _inlinesContentEqual(a._summaryInlines, b._summaryInlines) &&
          blocksEq(a._children, b._children);
    case AlignedBlockNode():
      return b is AlignedBlockNode &&
          a.alignment == b.alignment &&
          a._anchorId == b._anchorId &&
          a._flagFacts == b._flagFacts &&
          blocksEq(a._children, b._children);
    case FigureBlockNode():
      return b is FigureBlockNode &&
          a.caption == b.caption &&
          a.captionPosition == b.captionPosition &&
          a._flagFacts == b._flagFacts &&
          _inlinesContentEqual(a._captionInlines, b._captionInlines) &&
          blocksEq(a._children, b._children);
    case MathBlockNode():
      return b is MathBlockNode && a.latex == b.latex && a._fenced == b._fenced;
    case DefinitionListNode():
      return b is DefinitionListNode &&
          a._flagFacts == b._flagFacts &&
          _intListsEqual(a._divScopes, b._divScopes) &&
          _defGroupsContentEqual(a._groups, b._groups, blocksEq);
    case FootnoteDefinitionNode():
      return b is FootnoteDefinitionNode &&
          a.label == b.label &&
          a.index == b.index &&
          a.referenceCount == b.referenceCount &&
          blocksEq(a._children, b._children);
    case FootnoteSectionNode():
      return b is FootnoteSectionNode &&
          blocksEq(a._definitions, b._definitions);
  }
}

List<List<TableCellNode>> _toUniformFrozenTableRows(
  List<List<TableCellNode>> rows,
) {
  if (rows.isEmpty) {
    return emptyFrozenTableRowList;
  }
  if (rows is UnmodifiableListView<List<TableCellNode>>) {
    return rows;
  }
  return UnmodifiableListView<List<TableCellNode>>(
    List<List<TableCellNode>>.generate(
      rows.length,
      (int i) => _toUniformFrozenList(rows[i], emptyFrozenTableCellList),
      growable: false,
    ),
  );
}

List<MarkdownBlockNode> _rebindMatchedBlockList(
  List<MarkdownBlockNode> prevList,
  List<MarkdownBlockNode> nextList,
) {
  List<MarkdownBlockNode>? out;
  for (int i = 0; i < prevList.length; i++) {
    final MarkdownBlockNode p = prevList[i];
    final MarkdownBlockNode rebound = rebindMatchedBlock(p, nextList[i]);
    if (!identical(rebound, p)) {
      out ??= List<MarkdownBlockNode>.of(prevList);
      out[i] = rebound;
    }
  }
  return out == null
      ? _toUniformFrozenList(prevList, emptyFrozenBlockList)
      : _toUniformFrozenList(out, emptyFrozenBlockList);
}

bool _allChildIdentitiesPreserved(
  List<MarkdownBlockNode> prevList,
  List<MarkdownBlockNode> reboundList,
) {
  if (identical(prevList, reboundList)) {
    return true;
  }
  for (int i = 0; i < prevList.length; i++) {
    if (!identical(
      reboundList[i].contentIdentity,
      prevList[i].contentIdentity,
    )) {
      return false;
    }
  }
  return true;
}

Object _reboundContainerIdentity(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  bool childrenPreservedIdentity,
) => childrenPreservedIdentity
    ? _handedIdentity(prev, next)
    : next.contentIdentity;

/// The `contentIdentity` a rebind of [prev] onto [next], a block of equal
/// content, gives: [prev]'s, unless raw tags split the two otherwise. The
/// document stream finds the tags a block was written with by its identity
/// ([foldSplitGroupAt]), so a block written with other tags, which can read
/// the same, keeps the identity its own tags are recorded for.
Object _handedIdentity(MarkdownBlockNode prev, MarkdownBlockNode next) =>
    sharesFoldSplitGroup(prev, next)
    ? prev.contentIdentity
    : next.contentIdentity;

Object _reboundListContainerIdentity(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  List<MarkdownBlockNode> prevChildren,
  List<MarkdownBlockNode> reboundChildren,
) => _reboundContainerIdentity(
  prev,
  next,
  _allChildIdentitiesPreserved(prevChildren, reboundChildren),
);

List<List<MarkdownBlockNode>> _toUniformFrozenNestedBlocks(
  List<List<MarkdownBlockNode>> lists,
) {
  if (lists.isEmpty) {
    return _emptyFrozenDefBodies;
  }
  if (lists is UnmodifiableListView<List<MarkdownBlockNode>>) {
    return lists;
  }
  return UnmodifiableListView<List<MarkdownBlockNode>>(
    List<List<MarkdownBlockNode>>.generate(
      lists.length,
      (int i) => _toUniformFrozenList(lists[i], emptyFrozenBlockList),
      growable: false,
    ),
  );
}

({List<TableCellNode> cells, bool changed, bool identitiesPreserved})
_rebindMatchedTableCells(
  List<TableCellNode> prevCells,
  List<TableCellNode> nextCells,
) {
  List<TableCellNode>? out;
  bool identitiesPreserved = true;
  for (int i = 0; i < prevCells.length; i++) {
    final TableCellNode pCell = prevCells[i];
    final TableCellNode nCell = nextCells[i];
    final List<MarkdownBlockNode> pBlocks = pCell.blocks;
    final List<MarkdownBlockNode> nBlocks = nCell.blocks;
    if (pBlocks.isEmpty && nBlocks.isEmpty) {
      if (pCell != nCell ||
          !_sameWrittenInlines(pCell.children, nCell.children)) {
        out ??= List<TableCellNode>.of(prevCells);
        out[i] = nCell;
      }
      continue;
    }
    final List<MarkdownBlockNode> reboundBlocks = _rebindMatchedBlockList(
      pBlocks,
      nBlocks,
    );
    if (identitiesPreserved &&
        !_allChildIdentitiesPreserved(pBlocks, reboundBlocks)) {
      identitiesPreserved = false;
    }
    if (!identical(reboundBlocks, pBlocks) ||
        pCell.span != nCell.span ||
        pCell.alignment != nCell.alignment ||
        pCell.colspan != nCell.colspan ||
        pCell._flagFacts != nCell._flagFacts ||
        !_listEquals(pCell.children, nCell.children) ||
        !_sameWrittenInlines(pCell.children, nCell.children)) {
      out ??= List<TableCellNode>.of(prevCells);
      out[i] = rebindFrozenTableCell(
        nCell,
        children: _toUniformFrozenList(nCell.children, emptyFrozenInlineList),
        blocks: reboundBlocks,
      );
    }
  }
  return (
    cells: out == null
        ? _toUniformFrozenList(prevCells, emptyFrozenTableCellList)
        : _toUniformFrozenList(out, emptyFrozenTableCellList),
    changed: out != null,
    identitiesPreserved: identitiesPreserved,
  );
}

({List<TableCellNode> cells, bool changed}) _rebindTableCellBlocks(
  List<TableCellNode> cells,
  List<MarkdownBlockNode> Function(List<MarkdownBlockNode> blocks) rebind,
) {
  List<TableCellNode>? out;
  for (int i = 0; i < cells.length; i++) {
    final TableCellNode cell = cells[i];
    final List<MarkdownBlockNode> blocks = cell.blocks;
    if (blocks.isEmpty) {
      continue;
    }
    final List<MarkdownBlockNode> rebound = rebind(blocks);
    if (!identical(rebound, blocks)) {
      out ??= List<TableCellNode>.of(cells);
      out[i] = rebindFrozenTableCell(
        cell,
        children: _toUniformFrozenList(cell.children, emptyFrozenInlineList),
        blocks: rebound,
      );
    }
  }
  return (
    cells: out == null
        ? _toUniformFrozenList(cells, emptyFrozenTableCellList)
        : _toUniformFrozenList(out, emptyFrozenTableCellList),
    changed: out != null,
  );
}

/// Package-internal helper transferring [prev]'s `blockId` and, when every
/// child preserves its `contentIdentity` (and any HTML resolution config
/// matches), `contentIdentity` recursively onto [next]'s exact [SourceSpan]s
/// without touching `_contentHashCache`.
///
/// An [HtmlRunAttachment] belongs to the node instance and sets what the
/// export writes for it beyond its content, so [prev] stands for [next] only
/// when neither carries one; otherwise the result is a node of its own that
/// carries [next]'s attachment, if any. The raw tags a block was written
/// with, which its content need not show, are read by a run too, so a block
/// with other tags is a node of its own; one whose tags split it has
/// [next]'s `contentIdentity` ([sharesFoldSplitGroup]).
MarkdownBlockNode rebindMatchedBlock(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
) {
  if (identical(prev, next)) {
    return prev;
  }
  final bool hasAttachment =
      htmlRunAttachmentOf(next) != null || htmlRunAttachmentOf(prev) != null;
  if (!hasAttachment && _carriesBindingOf(next, prev)) {
    return next;
  }
  return carryRunAttachment(
    next,
    _rebindMatchedBlockBody(prev, next, hasAttachment),
  );
}

/// What a fold that converted a container's child list knows of the
/// children it shares with the list of the node it stands for in the
/// previous fold: its first `head` children are those of `headOf`, and its
/// last `tail` children each hold what rebinding the child of `tailOf` at
/// the same place from the end gives ([rebindMatchedBlockKeepsNext]).
typedef KnownChildEnds = ({
  List<MarkdownBlockNode>? headOf,
  int head,
  List<MarkdownBlockNode>? tailOf,
  int tail,
});

/// The child lists a fold converted, each with what it knows of the
/// children it shares with a previous list, while a reconcile of the fold
/// reads them ([withKnownChildEnds]); `null` otherwise.
Map<List<MarkdownBlockNode>, KnownChildEnds>? _knownChildEnds;

/// Runs [action] with [ends], the child lists a fold converted and what it
/// knows of each, read by [sharedChildEndsOf].
T withKnownChildEnds<T>(
  Map<List<MarkdownBlockNode>, KnownChildEnds>? ends,
  T Function() action,
) {
  final Map<List<MarkdownBlockNode>, KnownChildEnds>? outer = _knownChildEnds;
  _knownChildEnds = ends;
  try {
    return action();
  } finally {
    _knownChildEnds = outer;
  }
}

/// For a child list a reconcile made from a fold's converted list `from`
/// by replacing the children from `start` to `end`: the list it made
/// stands for `from` outside that range.
typedef ReplacedChildRange = ({
  List<MarkdownBlockNode> from,
  int start,
  int end,
});

final Expando<ReplacedChildRange> _replacedChildRanges =
    Expando<ReplacedChildRange>('replacedChildRange');

/// Records that [made], a child list of the same length as [from], holds
/// [from]'s children outside the range from [start] to [end].
void noteReplacedChildRange(
  List<MarkdownBlockNode> made,
  List<MarkdownBlockNode> from,
  int start,
  int end,
) {
  _replacedChildRanges[made] = (from: from, start: start, end: end);
}

/// How many children at their start [prev] and [next] share as the same
/// node, and how many at their end hold in [next] what rebinding [prev]'s
/// gives, when a fold that converted [next] knows them
/// ([withKnownChildEnds]) for [prev] or for the list [prev] was made from
/// ([noteReplacedChildRange]); `null` when it knows neither end. An end
/// the fold does not know counts as no child.
({int head, int tail})? sharedChildEndsOf(
  List<MarkdownBlockNode> prev,
  List<MarkdownBlockNode> next,
) {
  final Map<List<MarkdownBlockNode>, KnownChildEnds>? known = _knownChildEnds;
  if (known == null) {
    return null;
  }
  final KnownChildEnds? ends = known[next];
  if (ends == null) {
    return null;
  }
  int head = 0;
  int tail = 0;
  if (identical(ends.headOf, prev)) {
    head = ends.head;
  }
  if (identical(ends.tailOf, prev)) {
    tail = ends.tail;
  }
  if (head == 0 && tail == 0) {
    final ReplacedChildRange? replaced = _replacedChildRanges[prev];
    if (replaced != null) {
      if (identical(ends.headOf, replaced.from)) {
        head = ends.head < replaced.start ? ends.head : replaced.start;
      }
      if (identical(ends.tailOf, replaced.from)) {
        final int after = prev.length - replaced.end;
        tail = ends.tail < after ? ends.tail : after;
      }
    }
  }
  if (head == 0 && tail == 0) {
    return null;
  }
  final int most = prev.length < next.length ? prev.length : next.length;
  if (head > most) {
    head = most;
  }
  if (head + tail > most) {
    tail = most - head;
  }
  return (head: head, tail: tail);
}

final DebugCounterSlot<DebugStepCount> _childPairsCompared =
    DebugCounterSlot<DebugStepCount>();

/// Counts [count] pairs of children a reconcile compared or scanned, in
/// debug builds.
void noteChildPairsCompared(int count) {
  assert(() {
    _childPairsCompared.current?.count += count;
    return true;
  }());
}

/// Runs [action] and returns its result paired with the number of child
/// pairs the reconciles inside [action] compared for content or scanned
/// for the children two child lists share at their ends. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countChildPairsCompared<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _childPairsCompared.run(counter, action);
  return (result, counter.count);
}

/// Whether [rebindMatchedBlock] of [prev] and [next] gives [next] itself:
/// the same node, or a leaf of [prev]'s kind at another span holding
/// [prev]'s `blockId` and `contentIdentity`, with no [HtmlRunAttachment] on
/// either.
@pragma('vm:prefer-inline')
bool rebindMatchedBlockKeepsNext(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
) =>
    identical(prev, next) ||
    (_carriesBindingOf(next, prev) && !prev._hasRunTree && !next._hasRunTree);

/// Whether [next] already holds what rebinding [prev] onto it gives: a
/// leaf block of [prev]'s kind at another span, whose rebind takes from
/// [prev] its `blockId` and `contentIdentity` alone, holding both, as a
/// copy [MarkdownBlockNode.shiftSpan] moved does. At [prev]'s own span the
/// rebind can answer [prev] itself.
bool _carriesBindingOf(MarkdownBlockNode next, MarkdownBlockNode prev) {
  if (!identical(next.contentIdentity, prev.contentIdentity) ||
      next.blockId != prev.blockId ||
      next.span == prev.span) {
    return false;
  }
  return switch (next) {
    ParagraphNode() => prev is ParagraphNode,
    HeadingNode() => prev is HeadingNode,
    CodeBlockNode() => prev is CodeBlockNode,
    MathBlockNode() => prev is MathBlockNode,
    ThematicBreakNode() => prev is ThematicBreakNode,
    _ => false,
  };
}

MarkdownBlockNode _rebindMatchedBlockBody(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  bool hasAttachment,
) {
  switch (prev) {
    case FrontmatterNode():
      next as FrontmatterNode;
      if (!hasAttachment && prev.span == next.span) {
        return prev;
      }
      return FrontmatterNode._frozen(
        blockId: prev.blockId,
        frontmatter: next.frontmatter,
        span: next.span,
        contentIdentity: _handedIdentity(prev, next),
      );
    case HeadingNode():
      next as HeadingNode;
      if (!hasAttachment &&
          prev.span == next.span &&
          prev._childOffsetDelta == next._childOffsetDelta &&
          prev._childLineDelta == next._childLineDelta &&
          (isHeadingSlugResolved(prev) || !isHeadingSlugResolved(next)) &&
          _listEquals(prev._children, next._children) &&
          _sameWrittenInlines(prev._children, next._children)) {
        return prev;
      }
      if (next._childOffsetDelta == 0 && next._childLineDelta == 0) {
        return HeadingNode._frozen(
          blockId: prev.blockId,
          level: next.level,
          text: next.text,
          slug: next._slug,
          lazySlug: next._lazySlug,
          explicitId: next.explicitId,
          children: _toUniformFrozenList(next._children, emptyFrozenInlineList),
          isSetext: next.isSetext,
          span: next.span,
          contentIdentity: _handedIdentity(prev, next),
        );
      }
      return HeadingNode._shifted(
        blockId: prev.blockId,
        level: next.level,
        text: next.text,
        slug: next._slug,
        lazySlug: next._lazySlug,
        explicitId: next.explicitId,
        children: next._children,
        isSetext: next.isSetext,
        span: next.span,
        childOffsetDelta: next._childOffsetDelta,
        childLineDelta: next._childLineDelta,
        contentIdentity: _handedIdentity(prev, next),
      );
    case ParagraphNode():
      next as ParagraphNode;
      if (!hasAttachment &&
          prev.span == next.span &&
          prev._flagFacts == next._flagFacts &&
          prev._childOffsetDelta == next._childOffsetDelta &&
          prev._childLineDelta == next._childLineDelta &&
          _listEquals(prev._children, next._children) &&
          _sameWrittenInlines(prev._children, next._children)) {
        return prev;
      }
      if (next._childOffsetDelta == 0 && next._childLineDelta == 0) {
        return ParagraphNode._frozen(
          blockId: prev.blockId,
          children: _toUniformFrozenList(next._children, emptyFrozenInlineList),
          span: next.span,
          kind: next._kindCode,
          contentIdentity: _handedIdentity(prev, next),
        );
      }
      return ParagraphNode._shifted(
        blockId: prev.blockId,
        children: next._children,
        span: next.span,
        childOffsetDelta: next._childOffsetDelta,
        childLineDelta: next._childLineDelta,
        flags: next._flags,
        contentIdentity: _handedIdentity(prev, next),
      );
    case CodeBlockNode():
      next as CodeBlockNode;
      if (!hasAttachment &&
          prev.span == next.span &&
          prev.codeUnitOffset == next.codeUnitOffset &&
          prev.isFenceClosed == next.isFenceClosed) {
        return prev;
      }
      return CodeBlockNode._frozen(
        blockId: prev.blockId,
        literal: next.literal,
        info: next.info,
        language: next.language,
        isFenced: next.isFenced,
        isFenceClosed: next.isFenceClosed,
        codeUnitOffset: next.codeUnitOffset,
        barePre: next._barePre,
        span: next.span,
        contentIdentity: _handedIdentity(prev, next),
      );
    case BlockQuoteNode():
      next as BlockQuoteNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span) {
        return prev;
      }
      return BlockQuoteNode._frozen(
        blockId: prev.blockId,
        children: rebound,
        span: next.span,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case AlertNode():
      next as AlertNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span) {
        return prev;
      }
      return AlertNode._frozen(
        blockId: prev.blockId,
        kind: next.kind,
        title: next.title,
        children: rebound,
        span: next.span,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case ListNode():
      next as ListNode;
      final List<ListItemNode> prevItems = prev.items;
      final List<ListItemNode> nextItems = next.items;
      List<ListItemNode>? reboundItems;
      for (int i = 0; i < prevItems.length; i++) {
        final ListItemNode pItem = prevItems[i];
        final MarkdownBlockNode r = rebindMatchedBlock(pItem, nextItems[i]);
        final ListItemNode rItem = r as ListItemNode;
        if (!identical(rItem, pItem)) {
          reboundItems ??= List<ListItemNode>.of(prevItems);
          reboundItems[i] = rItem;
        }
      }
      if (!hasAttachment &&
          reboundItems == null &&
          prev.span == next.span &&
          prev._stateFacts == next._stateFacts) {
        return prev;
      }
      final List<ListItemNode> finalItems = _toUniformFrozenList(
        reboundItems ?? prevItems,
        emptyFrozenListItemList,
      );
      return ListNode._frozen(
        blockId: prev.blockId,
        state: next._state,
        start: next.start,
        delimiter: next.delimiter,
        items: finalItems,
        span: next.span,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevItems,
          finalItems,
        ),
      );
    case ListItemNode():
      next as ListItemNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span &&
          prev._stateFacts == next._stateFacts) {
        return prev;
      }
      return rebindFrozenListItem(
        next,
        blockId: prev.blockId,
        children: rebound,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case TableNode():
      next as TableNode;
      final bool hasNestedBlocks =
          tableHoldsBlocks(prev) || tableHoldsBlocks(next);
      if (!hasNestedBlocks) {
        if (!hasAttachment &&
            prev.span == next.span &&
            prev._omissions == next._omissions &&
            prev._childOffsetDelta == next._childOffsetDelta &&
            prev._childLineDelta == next._childLineDelta &&
            _intListsEqual(_tableRowScopesOf(prev), _tableRowScopesOf(next)) &&
            _listEquals(prev._headers, next._headers) &&
            _nestedCellListEquals(prev._rows, next._rows) &&
            _sameWrittenCells(prev._headers, next._headers) &&
            _sameWrittenRows(prev._rows, next._rows)) {
          return prev;
        }
        if (next._childOffsetDelta == 0 && next._childLineDelta == 0) {
          return rebindFrozenTable(
            next,
            blockId: prev.blockId,
            alignments: _toUniformFrozenList(
              next._alignments,
              _emptyFrozenTableAlignments,
            ),
            headers: _toUniformFrozenList(
              next._headers,
              emptyFrozenTableCellList,
            ),
            rows: _toUniformFrozenTableRows(next._rows),
            captions: _toUniformFrozenNestedBlocks(next._captions),
            contentIdentity: _handedIdentity(prev, next),
          );
        }
        return rebindFrozenTable(
          next,
          blockId: prev.blockId,
          contentIdentity: _handedIdentity(prev, next),
        );
      }
      bool childrenPreservedIdentity = true;
      final List<List<MarkdownBlockNode>> prevCaptions = prev.captions;
      final List<List<MarkdownBlockNode>> nextCaptions = next.captions;
      List<List<MarkdownBlockNode>>? reboundCaptions;
      for (int c = 0; c < prevCaptions.length; c++) {
        final List<MarkdownBlockNode> reboundCap = _rebindMatchedBlockList(
          prevCaptions[c],
          nextCaptions[c],
        );
        if (!identical(reboundCap, prevCaptions[c])) {
          reboundCaptions ??= List<List<MarkdownBlockNode>>.of(prevCaptions);
          reboundCaptions[c] = reboundCap;
          if (childrenPreservedIdentity &&
              !_allChildIdentitiesPreserved(prevCaptions[c], reboundCap)) {
            childrenPreservedIdentity = false;
          }
        }
      }
      final ({
        List<TableCellNode> cells,
        bool changed,
        bool identitiesPreserved,
      })
      reboundHeaders = _rebindMatchedTableCells(prev.headers, next.headers);
      if (!reboundHeaders.identitiesPreserved) {
        childrenPreservedIdentity = false;
      }
      final List<List<TableCellNode>> prevRows = prev.rows;
      final List<List<TableCellNode>> nextRows = next.rows;
      List<List<TableCellNode>>? reboundRows;
      for (int r = 0; r < prevRows.length; r++) {
        final ({
          List<TableCellNode> cells,
          bool changed,
          bool identitiesPreserved,
        })
        res = _rebindMatchedTableCells(prevRows[r], nextRows[r]);
        if (!res.identitiesPreserved) {
          childrenPreservedIdentity = false;
        }
        if (res.changed) {
          reboundRows ??= List<List<TableCellNode>>.of(prevRows);
          reboundRows[r] = res.cells;
        }
      }
      if (!hasAttachment &&
          reboundCaptions == null &&
          !reboundHeaders.changed &&
          reboundRows == null &&
          prev.span == next.span &&
          prev._omissions == next._omissions &&
          _intListsEqual(_tableRowScopesOf(prev), _tableRowScopesOf(next))) {
        return prev;
      }
      return rebindFrozenTable(
        next,
        blockId: prev.blockId,
        alignments: _toUniformFrozenList(
          next._alignments,
          _emptyFrozenTableAlignments,
        ),
        headers: reboundHeaders.cells,
        rows: _toUniformFrozenTableRows(reboundRows ?? prevRows),
        captions: _toUniformFrozenNestedBlocks(reboundCaptions ?? prevCaptions),
        contentIdentity: _reboundContainerIdentity(
          prev,
          next,
          childrenPreservedIdentity,
        ),
      );
    case ThematicBreakNode():
      next as ThematicBreakNode;
      if (!hasAttachment && prev.span == next.span) {
        return prev;
      }
      return ThematicBreakNode._frozen(
        blockId: prev.blockId,
        span: next.span,
        contentIdentity: _handedIdentity(prev, next),
      );
    case HtmlBlockNode():
      next as HtmlBlockNode;
      final bool sameConfig = _sameHtmlResolutionConfig(
        prev._options ?? const MarkdownOptions(),
        next._options ?? const MarkdownOptions(),
      );
      // Equal spans and literals leave the prefixes each literal line drops
      // free to differ, so [prev] stands for [next] only when their literal
      // maps also agree.
      final bool sameMap = literalMapsEqual(prev._literalMap, next._literalMap);
      final HtmlFragmentSource? nextSource = next._fragmentSource;
      if (nextSource != null) {
        final HtmlFragmentSource? prevSource = prev._fragmentSource;
        final bool slugsMatch =
            sameConfig &&
            prevSource != null &&
            (!prevSource.hasHeadings && !nextSource.hasHeadings ||
                sameResolvedHtmlHeadingSlugs(
                  prevSource.fragment,
                  nextSource.fragment,
                ));
        // The blocks of a run a block gathers have places of their own in the
        // source, which can differ where the block's does not.
        final List<MarkdownBlockNode>? gathered = gatheredRunBlocksOf(next);
        final List<MarkdownBlockNode>? rebound = gathered == null
            ? null
            : _rebindMatchedBlockList(prev.resolvedBlocks, gathered);
        if (!hasAttachment &&
            slugsMatch &&
            sameMap &&
            prev.span == next.span &&
            (rebound == null || identical(rebound, prev.resolvedBlocks))) {
          return prev;
        }
        if (!sameConfig &&
            prev.blockId == next.blockId &&
            prev.span == next.span) {
          return next;
        }
        final Object identity = slugsMatch
            ? _handedIdentity(prev, next)
            : next.contentIdentity;
        if (rebound != null) {
          return rebindGatheredRunBlocks(
            next,
            blockId: prev.blockId,
            blocks: rebound,
            contentIdentity: identity,
          );
        }
        return rebindFrozenHtmlBlock(
          next,
          blockId: prev.blockId,
          preResolved: nextSource.withBlockIds(next.blockId, prev.blockId),
          contentIdentity: identity,
        );
      }
      if (!hasAttachment && sameConfig && sameMap && prev.span == next.span) {
        return prev;
      }
      if (!sameConfig &&
          prev.blockId == next.blockId &&
          prev.span == next.span) {
        return next;
      }
      return rebindFrozenHtmlBlock(
        next,
        blockId: prev.blockId,
        contentIdentity: sameConfig
            ? _handedIdentity(prev, next)
            : next.contentIdentity,
      );
    case DetailsBlockNode():
      next as DetailsBlockNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      final List<MarkdownInlineNode> nextSummary = next.summaryInlines;
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span &&
          prev._summaryFlags == next._summaryFlags &&
          _listEquals(prev.summaryInlines, nextSummary)) {
        return prev;
      }
      return rebindFrozenDetailsBlock(
        next,
        blockId: prev.blockId,
        summaryInlines: _toUniformFrozenList(
          nextSummary,
          emptyFrozenInlineList,
        ),
        children: rebound,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case AlignedBlockNode():
      next as AlignedBlockNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span &&
          prev._anchorId == next._anchorId &&
          prev._flagFacts == next._flagFacts) {
        return prev;
      }
      return rebindFrozenAlignedBlock(
        next,
        blockId: prev.blockId,
        children: rebound,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case FigureBlockNode():
      next as FigureBlockNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      final List<MarkdownInlineNode> nextCaption = next.captionInlines;
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span &&
          prev.captionPosition == next.captionPosition &&
          prev._flagFacts == next._flagFacts &&
          _listEquals(prev.captionInlines, nextCaption)) {
        return prev;
      }
      return rebindFrozenFigure(
        next,
        blockId: prev.blockId,
        children: rebound,
        captionInlines: _toUniformFrozenList(
          nextCaption,
          emptyFrozenInlineList,
        ),
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case MathBlockNode():
      next as MathBlockNode;
      if (!hasAttachment && prev.span == next.span) {
        return prev;
      }
      return MathBlockNode._frozen(
        blockId: prev.blockId,
        latex: next.latex,
        fenced: next._fenced,
        span: next.span,
        contentIdentity: _handedIdentity(prev, next),
      );
    case DefinitionListNode():
      next as DefinitionListNode;
      final List<DefinitionGroup> prevGroups = prev.groups;
      final List<DefinitionGroup> nextGroups = next.groups;
      List<DefinitionGroup>? reboundGroups;
      bool childrenPreservedIdentity = true;
      for (int gi = 0; gi < prevGroups.length; gi++) {
        final DefinitionGroup pg = prevGroups[gi];
        final DefinitionGroup ng = nextGroups[gi];
        final List<List<MarkdownBlockNode>> pDefs = pg.definitions;
        final List<List<MarkdownBlockNode>> nDefs = ng.definitions;
        List<List<MarkdownBlockNode>>? reboundDefs;
        for (int di = 0; di < pDefs.length; di++) {
          final List<MarkdownBlockNode> reboundDef = _rebindMatchedBlockList(
            pDefs[di],
            nDefs[di],
          );
          if (!identical(reboundDef, pDefs[di])) {
            reboundDefs ??= List<List<MarkdownBlockNode>>.of(pDefs);
            reboundDefs[di] = reboundDef;
            if (childrenPreservedIdentity &&
                !_allChildIdentitiesPreserved(pDefs[di], reboundDef)) {
              childrenPreservedIdentity = false;
            }
          }
        }
        final List<MarkdownInlineNode> nTerm = ng.term;
        if (reboundDefs != null ||
            pg.span != ng.span ||
            pg._flagFacts != ng._flagFacts ||
            !_intListsEqual(
              pg._definitionDirections,
              ng._definitionDirections,
            ) ||
            !_listEquals(pg.term, nTerm) ||
            !_sameWrittenInlines(pg.term, nTerm)) {
          reboundGroups ??= List<DefinitionGroup>.of(prevGroups);
          final List<List<MarkdownBlockNode>> finalDefs = _toUniformFrozenList(
            reboundDefs ?? pDefs,
            _emptyFrozenDefBodies,
          );
          reboundGroups[gi] = rebindFrozenDefinitionGroup(
            ng,
            term: _toUniformFrozenList(nTerm, emptyFrozenInlineList),
            definitions: finalDefs,
          );
        }
      }
      if (!hasAttachment &&
          reboundGroups == null &&
          prev.span == next.span &&
          prev._flagFacts == next._flagFacts &&
          _intListsEqual(prev._divScopes, next._divScopes)) {
        return prev;
      }
      final List<DefinitionGroup> finalGroups = _toUniformFrozenList(
        reboundGroups ?? prevGroups,
        _emptyFrozenDefGroups,
      );
      return rebindFrozenDefinitionList(
        next,
        blockId: prev.blockId,
        groups: finalGroups,
        contentIdentity: _reboundContainerIdentity(
          prev,
          next,
          childrenPreservedIdentity,
        ),
      );
    case FootnoteDefinitionNode():
      next as FootnoteDefinitionNode;
      final List<MarkdownBlockNode> prevChildren = prev.children;
      final List<MarkdownBlockNode> rebound = _rebindMatchedBlockList(
        prevChildren,
        next.children,
      );
      if (!hasAttachment &&
          identical(rebound, prevChildren) &&
          prev.span == next.span) {
        return prev;
      }
      return FootnoteDefinitionNode._frozen(
        blockId: prev.blockId,
        label: next.label,
        index: next.index,
        referenceCount: next.referenceCount,
        children: rebound,
        span: next.span,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevChildren,
          rebound,
        ),
      );
    case FootnoteSectionNode():
      next as FootnoteSectionNode;
      final List<FootnoteDefinitionNode> prevDefs = prev.definitions;
      final List<FootnoteDefinitionNode> nextDefs = next.definitions;
      List<FootnoteDefinitionNode>? reboundDefs;
      for (int i = 0; i < prevDefs.length; i++) {
        final FootnoteDefinitionNode pd = prevDefs[i];
        final MarkdownBlockNode r = rebindMatchedBlock(pd, nextDefs[i]);
        final FootnoteDefinitionNode rd = r as FootnoteDefinitionNode;
        if (!identical(rd, pd)) {
          reboundDefs ??= List<FootnoteDefinitionNode>.of(prevDefs);
          reboundDefs[i] = rd;
        }
      }
      if (!hasAttachment && reboundDefs == null && prev.span == next.span) {
        return prev;
      }
      final List<FootnoteDefinitionNode> finalDefs = _toUniformFrozenList(
        reboundDefs ?? prevDefs,
        _emptyFrozenFootnoteDefs,
      );
      return FootnoteSectionNode._frozen(
        blockId: prev.blockId,
        definitions: finalDefs,
        span: next.span,
        contentIdentity: _reboundListContainerIdentity(
          prev,
          next,
          prevDefs,
          finalDefs,
        ),
      );
  }
}

/// Whether the document stream feeds the same nodes for [a] and [b], two
/// equal inline lists: raw tags that draw nothing leave no mark in either.
bool _sameWrittenInlines(
  List<MarkdownInlineNode> a,
  List<MarkdownInlineNode> b,
) {
  final List<MarkdownInlineNode> fedA = foldFeedInlinesOf(a);
  final List<MarkdownInlineNode> fedB = foldFeedInlinesOf(b);
  return (identical(fedA, a) && identical(fedB, b)) || _listEquals(fedA, fedB);
}

/// [_sameWrittenInlines] for the cells of two equal table rows.
bool _sameWrittenCells(List<TableCellNode> a, List<TableCellNode> b) {
  if (identical(a, b)) {
    return true;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_sameWrittenInlines(a[i].children, b[i].children)) {
      return false;
    }
  }
  return true;
}

/// [_sameWrittenInlines] for the cells of two equal lists of table rows.
bool _sameWrittenRows(
  List<List<TableCellNode>> a,
  List<List<TableCellNode>> b,
) {
  if (identical(a, b)) {
    return true;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_sameWrittenCells(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

List<MarkdownBlockNode> _rebindBlockListIds(
  List<MarkdownBlockNode> list,
  String Function(String currentId) allocateId,
) {
  List<MarkdownBlockNode>? out;
  for (int i = 0; i < list.length; i++) {
    final MarkdownBlockNode b = list[i];
    final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
      b,
      allocateId,
    );
    if (!identical(rebound, b)) {
      out ??= List<MarkdownBlockNode>.of(list);
      out[i] = rebound;
    }
  }
  return out == null
      ? _toUniformFrozenList(list, emptyFrozenBlockList)
      : _toUniformFrozenList(out, emptyFrozenBlockList);
}

/// Package-internal test of whether [node] is a leaf block, one with no
/// nested blocks of its own: frontmatter, heading, paragraph, code block,
/// block-free table, thematic break, HTML block or math block.
bool isLeafBlock(MarkdownBlockNode node) => switch (node) {
  FrontmatterNode() ||
  HeadingNode() ||
  ParagraphNode() ||
  CodeBlockNode() ||
  ThematicBreakNode() ||
  HtmlBlockNode() ||
  MathBlockNode() => true,
  TableNode() => !tableHoldsBlocks(node),
  BlockQuoteNode() ||
  AlertNode() ||
  ListNode() ||
  ListItemNode() ||
  DetailsBlockNode() ||
  AlignedBlockNode() ||
  FigureBlockNode() ||
  DefinitionListNode() ||
  FootnoteDefinitionNode() ||
  FootnoteSectionNode() => false,
};

/// Package-internal helper returning a leaf block (one with no nested
/// blocks of its own: frontmatter, heading, paragraph, code block, block-free
/// table, thematic break, HTML block, math block) under [id], with its
/// content, [SourceSpan] and `contentIdentity` unchanged, or the block itself
/// when it already has [id]; `null` for a block with nested blocks. The copy
/// of a parsed (frozen) block shares its lists, as it stands for [node]
/// itself; a block built with a public constructor has its lists frozen as
/// copies, so the copy's lists stay unmodifiable.
MarkdownBlockNode? rebindLeafBlockId(MarkdownBlockNode node, String id) =>
    _rebindLeafBlockId(node, id, shareLists: true);

MarkdownBlockNode? _rebindLeafBlockId(
  MarkdownBlockNode node,
  String assignedId, {
  bool shareLists = false,
}) {
  final MarkdownBlockNode? out = _rebindLeafBlockIdBody(
    node,
    assignedId,
    shareLists: shareLists,
  );
  return out == null ? null : carryRunAttachment(node, out);
}

MarkdownBlockNode? _rebindLeafBlockIdBody(
  MarkdownBlockNode node,
  String assignedId, {
  bool shareLists = false,
}) {
  switch (node) {
    case FrontmatterNode():
      if (assignedId == node.blockId) {
        return node;
      }
      return FrontmatterNode._frozen(
        blockId: assignedId,
        frontmatter: node.frontmatter,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case HeadingNode():
      if (assignedId == node.blockId) {
        return node;
      }
      if (node._childOffsetDelta == 0 && node._childLineDelta == 0) {
        return HeadingNode._frozen(
          blockId: assignedId,
          level: node.level,
          text: node.text,
          slug: node._slug,
          lazySlug: node._lazySlug,
          explicitId: node.explicitId,
          children: shareLists && node._frozen
              ? node._children
              : _toUniformFrozenList(node._children, emptyFrozenInlineList),
          isSetext: node.isSetext,
          span: node.span,
          contentIdentity: node.contentIdentity,
        );
      }
      return HeadingNode._shifted(
        blockId: assignedId,
        level: node.level,
        text: node.text,
        slug: node._slug,
        lazySlug: node._lazySlug,
        explicitId: node.explicitId,
        children: node._children,
        isSetext: node.isSetext,
        span: node.span,
        childOffsetDelta: node._childOffsetDelta,
        childLineDelta: node._childLineDelta,
        contentIdentity: node.contentIdentity,
      );
    case ParagraphNode():
      if (assignedId == node.blockId) {
        return node;
      }
      if (node._childOffsetDelta == 0 && node._childLineDelta == 0) {
        return ParagraphNode._frozen(
          blockId: assignedId,
          children: shareLists && node._frozen
              ? node._children
              : _toUniformFrozenList(node._children, emptyFrozenInlineList),
          span: node.span,
          kind: node._kindCode,
          contentIdentity: node.contentIdentity,
        );
      }
      return ParagraphNode._shifted(
        blockId: assignedId,
        children: node._children,
        span: node.span,
        childOffsetDelta: node._childOffsetDelta,
        childLineDelta: node._childLineDelta,
        flags: node._flags,
        contentIdentity: node.contentIdentity,
      );
    case CodeBlockNode():
      if (assignedId == node.blockId) {
        return node;
      }
      return CodeBlockNode._frozen(
        blockId: assignedId,
        literal: node.literal,
        info: node.info,
        language: node.language,
        isFenced: node.isFenced,
        isFenceClosed: node.isFenceClosed,
        codeUnitOffset: node.codeUnitOffset,
        barePre: node._barePre,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case TableNode():
      if (tableHoldsBlocks(node)) {
        return null;
      }
      if (assignedId == node.blockId) {
        return node;
      }
      if (node._childOffsetDelta == 0 && node._childLineDelta == 0) {
        return rebindFrozenTable(
          node,
          blockId: assignedId,
          alignments: shareLists && node._frozen
              ? node._alignments
              : _toUniformFrozenList(
                  node._alignments,
                  _emptyFrozenTableAlignments,
                ),
          headers: shareLists && node._frozen
              ? node._headers
              : _toUniformFrozenList(node._headers, emptyFrozenTableCellList),
          rows: shareLists && node._frozen
              ? node._rows
              : _toUniformFrozenTableRows(node._rows),
          captions: shareLists && node._frozen
              ? node._captions
              : _toUniformFrozenNestedBlocks(node._captions),
          contentIdentity: node.contentIdentity,
        );
      }
      return rebindFrozenTable(
        node,
        blockId: assignedId,
        contentIdentity: node.contentIdentity,
      );
    case ThematicBreakNode():
      if (assignedId == node.blockId) {
        return node;
      }
      return ThematicBreakNode._frozen(
        blockId: assignedId,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case HtmlBlockNode():
      if (assignedId == node.blockId) {
        return node;
      }
      return rebindFrozenHtmlBlock(
        node,
        blockId: assignedId,
        preResolved: node._fragmentSource?.withBlockIds(
          node.blockId,
          assignedId,
        ),
        contentIdentity: node.contentIdentity,
      );
    case MathBlockNode():
      if (assignedId == node.blockId) {
        return node;
      }
      return MathBlockNode._frozen(
        blockId: assignedId,
        latex: node.latex,
        fenced: node._fenced,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case BlockQuoteNode():
    case AlertNode():
    case ListNode():
    case ListItemNode():
    case DetailsBlockNode():
    case AlignedBlockNode():
    case FigureBlockNode():
    case DefinitionListNode():
    case FootnoteDefinitionNode():
    case FootnoteSectionNode():
      return null;
  }
}

/// Package-internal helper ensuring [node] and its nested block children have
/// collision-free `blockId`s via [allocateId] while keeping each node's
/// `contentIdentity` and [SourceSpan] unchanged without touching
/// `_contentHashCache`.
MarkdownBlockNode rebindBlockIdsWithAllocator(
  MarkdownBlockNode node,
  String Function(String currentId) allocateId,
) => carryRunAttachment(
  node,
  _rebindBlockIdsWithAllocatorBody(node, allocateId),
);

MarkdownBlockNode _rebindBlockIdsWithAllocatorBody(
  MarkdownBlockNode node,
  String Function(String currentId) allocateId,
) {
  final String assignedId = allocateId(node.blockId);
  switch (node) {
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return _rebindLeafBlockId(node, assignedId)!;
    case HtmlBlockNode():
      final List<MarkdownBlockNode>? gathered = gatheredRunBlocksOf(node);
      if (gathered == null) {
        return _rebindLeafBlockId(node, assignedId)!;
      }
      // The blocks made from its tags keep ids made from its own.
      final String prefix = '${node.blockId}-';
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        gathered,
        (String id) => id.startsWith(prefix)
            ? '$assignedId-${id.substring(prefix.length)}'
            : allocateId(id),
      );
      if (assignedId == node.blockId && identical(rebound, gathered)) {
        return node;
      }
      return rebindGatheredRunBlocks(
        node,
        blockId: assignedId,
        blocks: rebound,
        contentIdentity: node.contentIdentity,
      );
    case TableNode():
      if (!tableHoldsBlocks(node)) {
        return _rebindLeafBlockId(node, assignedId)!;
      }
      return _rebindTableBlocks(
        node,
        assignedId,
        (List<MarkdownBlockNode> blocks) =>
            _rebindBlockListIds(blocks, allocateId),
      );
    case BlockQuoteNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return BlockQuoteNode._frozen(
        blockId: assignedId,
        children: rebound,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case AlertNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return AlertNode._frozen(
        blockId: assignedId,
        kind: node.kind,
        title: node.title,
        children: rebound,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case ListNode():
      final List<ListItemNode> items = node.items;
      List<ListItemNode>? reboundItems;
      for (int i = 0; i < items.length; i++) {
        final ListItemNode item = items[i];
        final MarkdownBlockNode r = rebindBlockIdsWithAllocator(
          item,
          allocateId,
        );
        final ListItemNode rItem = r as ListItemNode;
        if (!identical(rItem, item)) {
          reboundItems ??= List<ListItemNode>.of(items);
          reboundItems[i] = rItem;
        }
      }
      if (assignedId == node.blockId && reboundItems == null) {
        return node;
      }
      final List<ListItemNode> finalItems = _toUniformFrozenList(
        reboundItems ?? items,
        emptyFrozenListItemList,
      );
      return ListNode._frozen(
        blockId: assignedId,
        state: node._state,
        start: node.start,
        delimiter: node.delimiter,
        items: finalItems,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case ListItemNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return rebindFrozenListItem(
        node,
        blockId: assignedId,
        children: rebound,
        contentIdentity: node.contentIdentity,
      );
    case DetailsBlockNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return rebindFrozenDetailsBlock(
        node,
        blockId: assignedId,
        summaryInlines: _toUniformFrozenList(
          node.summaryInlines,
          emptyFrozenInlineList,
        ),
        children: rebound,
        contentIdentity: node.contentIdentity,
      );
    case AlignedBlockNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return rebindFrozenAlignedBlock(
        node,
        blockId: assignedId,
        children: rebound,
        contentIdentity: node.contentIdentity,
      );
    case FigureBlockNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return rebindFrozenFigure(
        node,
        blockId: assignedId,
        children: rebound,
        captionInlines: _toUniformFrozenList(
          node.captionInlines,
          emptyFrozenInlineList,
        ),
        contentIdentity: node.contentIdentity,
      );
    case DefinitionListNode():
      return _rebindDefinitionBlocks(
        node,
        assignedId,
        (List<MarkdownBlockNode> blocks) =>
            _rebindBlockListIds(blocks, allocateId),
      );
    case FootnoteDefinitionNode():
      final List<MarkdownBlockNode> children = node.children;
      final List<MarkdownBlockNode> rebound = _rebindBlockListIds(
        children,
        allocateId,
      );
      if (assignedId == node.blockId && identical(rebound, children)) {
        return node;
      }
      return FootnoteDefinitionNode._frozen(
        blockId: assignedId,
        label: node.label,
        index: node.index,
        referenceCount: node.referenceCount,
        children: rebound,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
    case FootnoteSectionNode():
      final List<FootnoteDefinitionNode> defs = node.definitions;
      List<FootnoteDefinitionNode>? reboundDefs;
      for (int i = 0; i < defs.length; i++) {
        final FootnoteDefinitionNode d = defs[i];
        final MarkdownBlockNode r = rebindBlockIdsWithAllocator(d, allocateId);
        final FootnoteDefinitionNode rd = r as FootnoteDefinitionNode;
        if (!identical(rd, d)) {
          reboundDefs ??= List<FootnoteDefinitionNode>.of(defs);
          reboundDefs[i] = rd;
        }
      }
      if (assignedId == node.blockId && reboundDefs == null) {
        return node;
      }
      final List<FootnoteDefinitionNode> finalDefs = _toUniformFrozenList(
        reboundDefs ?? defs,
        _emptyFrozenFootnoteDefs,
      );
      return FootnoteSectionNode._frozen(
        blockId: assignedId,
        definitions: finalDefs,
        span: node.span,
        contentIdentity: node.contentIdentity,
      );
  }
}

/// [node] under [assignedId], each list of blocks its captions and cells
/// hold given by [rebind], called in the order of [_nestedBlocksOf].
TableNode _rebindTableBlocks(
  TableNode node,
  String assignedId,
  List<MarkdownBlockNode> Function(List<MarkdownBlockNode> blocks) rebind,
) {
  final List<List<MarkdownBlockNode>> captions = node.captions;
  List<List<MarkdownBlockNode>>? reboundCaptions;
  for (int c = 0; c < captions.length; c++) {
    final List<MarkdownBlockNode> rCap = rebind(captions[c]);
    if (!identical(rCap, captions[c])) {
      reboundCaptions ??= List<List<MarkdownBlockNode>>.of(captions);
      reboundCaptions[c] = rCap;
    }
  }
  final ({List<TableCellNode> cells, bool changed}) reboundHeaders =
      _rebindTableCellBlocks(node.headers, rebind);
  final List<List<TableCellNode>> rows = node.rows;
  List<List<TableCellNode>>? reboundRows;
  for (int r = 0; r < rows.length; r++) {
    final ({List<TableCellNode> cells, bool changed}) res =
        _rebindTableCellBlocks(rows[r], rebind);
    if (res.changed) {
      reboundRows ??= List<List<TableCellNode>>.of(rows);
      reboundRows[r] = res.cells;
    }
  }
  if (assignedId == node.blockId &&
      reboundCaptions == null &&
      !reboundHeaders.changed &&
      reboundRows == null) {
    return node;
  }
  return rebindFrozenTable(
    node,
    blockId: assignedId,
    alignments: _toUniformFrozenList(
      node._alignments,
      _emptyFrozenTableAlignments,
    ),
    headers: reboundHeaders.cells,
    rows: _toUniformFrozenTableRows(reboundRows ?? rows),
    captions: _toUniformFrozenNestedBlocks(reboundCaptions ?? captions),
    contentIdentity: node.contentIdentity,
  );
}

/// [node] under [assignedId], each list of blocks a definition of it holds
/// given by [rebind], called in the order of [_nestedBlocksOf].
DefinitionListNode _rebindDefinitionBlocks(
  DefinitionListNode node,
  String assignedId,
  List<MarkdownBlockNode> Function(List<MarkdownBlockNode> blocks) rebind,
) {
  final List<DefinitionGroup> groups = node.groups;
  List<DefinitionGroup>? reboundGroups;
  for (int gi = 0; gi < groups.length; gi++) {
    final DefinitionGroup g = groups[gi];
    final List<List<MarkdownBlockNode>> defs = g.definitions;
    List<List<MarkdownBlockNode>>? reboundDefs;
    for (int di = 0; di < defs.length; di++) {
      final List<MarkdownBlockNode> rDef = rebind(defs[di]);
      if (!identical(rDef, defs[di])) {
        reboundDefs ??= List<List<MarkdownBlockNode>>.of(defs);
        reboundDefs[di] = rDef;
      }
    }
    if (reboundDefs != null) {
      reboundGroups ??= List<DefinitionGroup>.of(groups);
      reboundGroups[gi] = rebindFrozenDefinitionGroup(
        g,
        term: _toUniformFrozenList(g.term, emptyFrozenInlineList),
        definitions: _toUniformFrozenList(reboundDefs, _emptyFrozenDefBodies),
      );
    }
  }
  if (assignedId == node.blockId && reboundGroups == null) {
    return node;
  }
  final List<DefinitionGroup> finalGroups = _toUniformFrozenList(
    reboundGroups ?? groups,
    _emptyFrozenDefGroups,
  );
  return rebindFrozenDefinitionList(
    node,
    blockId: assignedId,
    groups: finalGroups,
    contentIdentity: node.contentIdentity,
  );
}

/// The blocks the captions and cells of a table, or the definitions of a
/// definition list, hold, as one list in document order.
List<MarkdownBlockNode> _nestedBlocksOf(MarkdownBlockNode node) =>
    switch (node) {
      TableNode() => <MarkdownBlockNode>[
        for (final List<MarkdownBlockNode> caption in node.captions) ...caption,
        for (final TableCellNode cell in node.headers) ...cell.blocks,
        for (final List<TableCellNode> row in node.rows)
          for (final TableCellNode cell in row) ...cell.blocks,
      ],
      DefinitionListNode() => <MarkdownBlockNode>[
        for (final DefinitionGroup group in node.groups)
          for (final List<MarkdownBlockNode> definition in group.definitions)
            ...definition,
      ],
      _ => const <MarkdownBlockNode>[],
    };

/// Pairs the blocks of a changed table or definition list with those of the
/// one it replaces, those of all cells or definitions as one list, so a block
/// pairs whatever cell or definition it stands in. Answers the function that
/// gives each list of [next], in the order of [_nestedBlocksOf], its part of
/// what [children] returns.
List<MarkdownBlockNode> Function(List<MarkdownBlockNode> blocks)
_pairNestedBlockLists(
  MarkdownBlockNode prev,
  MarkdownBlockNode next,
  List<MarkdownBlockNode> Function(
    List<MarkdownBlockNode> prevChildren,
    List<MarkdownBlockNode> nextChildren,
  )
  children,
) {
  final List<MarkdownBlockNode> paired = children(
    _nestedBlocksOf(prev),
    _nestedBlocksOf(next),
  );
  int at = 0;
  return (List<MarkdownBlockNode> blocks) {
    final List<MarkdownBlockNode> part = paired.sublist(at, at + blocks.length);
    at += blocks.length;
    return _toUniformFrozenList(part, emptyFrozenBlockList);
  };
}

/// Package-internal helper pairing a changed block with the block it
/// replaces: the result has [next]'s content, [SourceSpan]s and
/// `contentIdentity` under [prev]'s `blockId`, so every cache keyed by
/// identity sees the change while the logical block keeps its id.
///
/// [prev] and [next] have the same `runtimeType`. A container whose children
/// form one block list (block quote, alert, list item, details, aligned
/// block, figure, footnote definition) takes the list [children] returns for
/// the two child lists, and so does a definition list or a block-holding
/// table for the blocks of all its definitions or cells
/// ([_pairNestedBlockLists]); a footnote section keeps [next]'s nested blocks
/// under ids from [allocateId]; a leaf keeps its own nested content. Lists
/// are paired by the reconciler's list plan, not here.
MarkdownBlockNode rebindChangedBlock(
  MarkdownBlockNode prev,
  MarkdownBlockNode next, {
  required List<MarkdownBlockNode> Function(
    List<MarkdownBlockNode> prevChildren,
    List<MarkdownBlockNode> nextChildren,
  )
  children,
  required String Function(String currentId) allocateId,
}) => carryRunAttachment(
  next,
  _rebindChangedBlockBody(
    prev,
    next,
    children: children,
    allocateId: allocateId,
  ),
);

MarkdownBlockNode _rebindChangedBlockBody(
  MarkdownBlockNode prev,
  MarkdownBlockNode next, {
  required List<MarkdownBlockNode> Function(
    List<MarkdownBlockNode> prevChildren,
    List<MarkdownBlockNode> nextChildren,
  )
  children,
  required String Function(String currentId) allocateId,
}) {
  assert(prev.runtimeType == next.runtimeType);
  assert(next is! ListNode);
  final String id = prev.blockId;
  final MarkdownBlockNode? leaf = _rebindLeafBlockId(
    next,
    id,
    shareLists: true,
  );
  if (leaf != null) {
    return leaf;
  }
  final Object identity = next.contentIdentity;
  List<MarkdownBlockNode> frozenChildren(
    List<MarkdownBlockNode> p,
    List<MarkdownBlockNode> n,
  ) => _toUniformFrozenList(children(p, n), emptyFrozenBlockList);
  switch (next) {
    case BlockQuoteNode():
      return BlockQuoteNode._frozen(
        blockId: id,
        children: frozenChildren(
          (prev as BlockQuoteNode).children,
          next.children,
        ),
        span: next.span,
        contentIdentity: identity,
      );
    case AlertNode():
      return AlertNode._frozen(
        blockId: id,
        kind: next.kind,
        title: next.title,
        children: frozenChildren((prev as AlertNode).children, next.children),
        span: next.span,
        contentIdentity: identity,
      );
    case ListItemNode():
      return rebindFrozenListItem(
        next,
        blockId: id,
        children: frozenChildren(
          (prev as ListItemNode).children,
          next.children,
        ),
        contentIdentity: identity,
      );
    case DetailsBlockNode():
      return rebindFrozenDetailsBlock(
        next,
        blockId: id,
        summaryInlines: _toUniformFrozenList(
          next.summaryInlines,
          emptyFrozenInlineList,
        ),
        children: frozenChildren(
          (prev as DetailsBlockNode).children,
          next.children,
        ),
        contentIdentity: identity,
      );
    case AlignedBlockNode():
      return rebindFrozenAlignedBlock(
        next,
        blockId: id,
        children: frozenChildren(
          (prev as AlignedBlockNode).children,
          next.children,
        ),
        contentIdentity: identity,
      );
    case FigureBlockNode():
      return rebindFrozenFigure(
        next,
        blockId: id,
        children: frozenChildren(
          (prev as FigureBlockNode).children,
          next.children,
        ),
        captionInlines: _toUniformFrozenList(
          next.captionInlines,
          emptyFrozenInlineList,
        ),
        contentIdentity: identity,
      );
    case FootnoteDefinitionNode():
      return FootnoteDefinitionNode._frozen(
        blockId: id,
        label: next.label,
        index: next.index,
        referenceCount: next.referenceCount,
        children: frozenChildren(
          (prev as FootnoteDefinitionNode).children,
          next.children,
        ),
        span: next.span,
        contentIdentity: identity,
      );
    case TableNode():
      return _rebindTableBlocks(
        next,
        id,
        _pairNestedBlockLists(prev, next, children),
      );
    case DefinitionListNode():
      return _rebindDefinitionBlocks(
        next,
        id,
        _pairNestedBlockLists(prev, next, children),
      );
    case FootnoteSectionNode():
      final String nextId = next.blockId;
      return rebindBlockIdsWithAllocator(
        next,
        (String current) => current == nextId ? id : allocateId(current),
      );
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case HtmlBlockNode():
    case MathBlockNode():
    case ListNode():
      return rebindBlockIdsWithAllocator(next, (String _) => id);
  }
}

/// Package-internal check returning whether [node]'s slug is already
/// materialized rather than awaiting lazy evaluation.
bool isHeadingSlugResolved(HeadingNode node) =>
    node._lazySlug?._slug != null || node._lazySlug == null;
