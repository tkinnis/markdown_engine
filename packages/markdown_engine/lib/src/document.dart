import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart';
import 'html_renderer.dart';
import 'options.dart';
import 'rendered_text.dart';

/// Immutable parsed Markdown document containing original source, effective
/// options, AST blocks, frontmatter, outline, footnotes, link definitions,
/// abbreviations, and export helpers.
@immutable
final class MarkdownDocument {
  /// Creates a parsed [MarkdownDocument].
  ///
  /// When [abbreviations], [normalizedSource], or [idGeneration] are supplied
  /// by the parser, incremental updates reuse them directly without
  /// re-normalizing [source] or scanning block IDs.
  const MarkdownDocument({
    required String source,
    this.options = const MarkdownOptions(),
    List<MarkdownBlockNode> blocks = const <MarkdownBlockNode>[],
    this.frontmatter,
    List<MarkdownOutlineItem> outline = const <MarkdownOutlineItem>[],
    List<FootnoteDefinitionNode> footnotes = const <FootnoteDefinitionNode>[],
    List<String> remoteImageAddresses = const <String>[],
    Map<String, MarkdownLinkDefinition> linkDefinitions =
        const <String, MarkdownLinkDefinition>{},
    Map<String, String> abbreviations = const <String, String>{},
    String? normalizedSource,
    String? html,
    int? idGeneration,
    // ignore: prefer_initializing_formals
  }) : _source = source,
       _sourceDeferred = false,
       _blocks = blocks,
       _outline = outline,
       _footnotes = footnotes,
       _remoteImageAddresses = remoteImageAddresses,
       _linkDefinitions = linkDefinitions,
       _abbreviations = abbreviations,
       _normalizedSource = normalizedSource ?? '',
       _normDeferred = normalizedSource == null,
       _html = html,
       _idGeneration = idGeneration ?? -1,
       _collectionsFrozen = false,
       _lazy = null;

  const MarkdownDocument._frozen({
    required String? source,
    required this.options,
    required List<MarkdownBlockNode> blocks,
    required this.frontmatter,
    required List<MarkdownOutlineItem> outline,
    required List<FootnoteDefinitionNode> footnotes,
    required List<String> remoteImageAddresses,
    required Map<String, MarkdownLinkDefinition> linkDefinitions,
    required Map<String, String> abbreviations,
    required String? normalizedSource,
    required String? html,
    required int? idGeneration,
    required _DocumentLazyState? lazy,
  }) : _source = source ?? '',
       _sourceDeferred = source == null,
       _blocks = blocks,
       _outline = outline,
       _footnotes = footnotes,
       _remoteImageAddresses = remoteImageAddresses,
       _linkDefinitions = linkDefinitions,
       _abbreviations = abbreviations,
       _normalizedSource = normalizedSource ?? '',
       _normDeferred = normalizedSource == null,
       _html = html,
       _idGeneration = idGeneration ?? -1,
       _collectionsFrozen = true,
       _lazy = lazy;

  final String _source;
  final bool _sourceDeferred;

  /// Original Markdown source string passed to the parser.
  String get source => _sourceDeferred ? _lazy!.resolveSource() : _source;

  /// Effective [MarkdownOptions] used when parsing [source].
  final MarkdownOptions options;

  final List<MarkdownBlockNode> _blocks;

  /// Extracted YAML or TOML frontmatter, if present and enabled.
  final MarkdownFrontmatter? frontmatter;

  final List<MarkdownOutlineItem> _outline;
  final List<FootnoteDefinitionNode> _footnotes;
  final List<String> _remoteImageAddresses;
  final Map<String, MarkdownLinkDefinition> _linkDefinitions;
  final Map<String, String> _abbreviations;
  final String _normalizedSource;
  final bool _normDeferred;
  final String? _html;
  final int _idGeneration;
  final bool _collectionsFrozen;
  final _DocumentLazyState? _lazy;

  /// Ordered top-level AST block nodes produced by parsing.
  List<MarkdownBlockNode> get blocks =>
      _collectionsFrozen ? _blocks : _unmodifiableList(_blocks);

  /// Document heading outline entries in source order.
  List<MarkdownOutlineItem> get outline {
    final _DocumentLazyState? lazy = _lazy;
    if (lazy != null && lazy.lazyOutline) {
      return lazy.resolveOutline(_blocks, options);
    }
    return _collectionsFrozen ? _outline : _unmodifiableList(_outline);
  }

  /// Footnote definitions parsed from the document.
  List<FootnoteDefinitionNode> get footnotes =>
      _collectionsFrozen ? _footnotes : _unmodifiableList(_footnotes);

  /// Deduplicated remote or external image addresses referenced in the AST
  /// according to `isRemoteImageAddress` and [MarkdownOptions.effectiveImageUrlPolicy].
  List<String> get remoteImageAddresses {
    final _DocumentLazyState? lazy = _lazy;
    if (lazy != null && lazy.lazyRemoteImages) {
      return lazy.resolveRemoteImages(_blocks, options);
    }
    return _collectionsFrozen
        ? _remoteImageAddresses
        : _unmodifiableList(_remoteImageAddresses);
  }

  /// Resolved link reference definitions keyed by normalized label.
  Map<String, MarkdownLinkDefinition> get linkDefinitions => _collectionsFrozen
      ? _linkDefinitions
      : _unmodifiableMap(_linkDefinitions);

  /// Extracted abbreviation definitions (`*[ABBR]: Title`).
  Map<String, String> get abbreviations =>
      _collectionsFrozen ? _abbreviations : _unmodifiableMap(_abbreviations);

  /// Whether the document contains no parsed block content.
  bool get isEmpty => _blocks.isEmpty;

  /// Renders this document into CommonMark/GFM HTML output.
  String toHtml() {
    final String? cachedHtml = _html;
    if (cachedHtml != null) {
      return cachedHtml;
    }
    return HtmlRenderer(options: options).render(_blocks);
  }

  /// Extracts normalized plain text from this document using [style].
  ///
  /// When [style] is [MarkdownTextStyle.rendered], leading [FrontmatterNode]
  /// blocks are included only when [showFrontmatter] is `true`.
  String toPlainText({
    MarkdownTextStyle style = MarkdownTextStyle.source,
    bool showFrontmatter = true,
  }) {
    if (style == MarkdownTextStyle.rendered) {
      return renderDocumentPlainText(_blocks, showFrontmatter: showFrontmatter);
    }
    if (_blocks.isEmpty) {
      return '';
    }
    final List<String> parts = <String>[];
    for (int i = 0; i < _blocks.length; i++) {
      final String text = _blocks[i].toPlainText();
      if (text.isNotEmpty) {
        parts.add(text);
      }
    }
    return parts.join('\n\n');
  }

  /// Returns the rendered plain text of [block] and the map from rendered
  /// offsets to the inline nodes that produced them.
  ///
  /// Built in one walk of [block]'s subtree, in `O(nodes and text of the
  /// subtree)`, with no parse and no read of [source]. Nothing is cached:
  /// each call returns a new [MarkdownRenderedText], and the caller decides
  /// how long to keep it. `toPlainText(style: MarkdownTextStyle.rendered)`
  /// is the same walk without the map.
  MarkdownRenderedText renderedTextOf(MarkdownBlockNode block) =>
      buildRenderedText(block);

  /// Maps a UTF-16 [normalizedOffset] in the CR-normalized source text to its
  /// corresponding UTF-16 offset in raw [source], building the `\r\n` offset
  /// index lazily on first call when [source] contains CRLF pairs.
  int sourceOffsetOf(int normalizedOffset) {
    final int rawLen = _sourceDeferred ? _lazy!.sourceLength : _source.length;
    if (!_normDeferred && rawLen == _normalizedSource.length) {
      return normalizedOffset.clamp(0, rawLen);
    }
    final _CrOffsetIndex index = _resolveCrIndex();
    return index.sourceOffsetOf(normalizedOffset);
  }

  /// Inverse of [sourceOffsetOf], mapping a UTF-16 [sourceOffset] in raw
  /// [source] to its corresponding UTF-16 offset in the CR-normalized source
  /// text.
  int normalizedOffsetOf(int sourceOffset) {
    final int rawLen = _sourceDeferred ? _lazy!.sourceLength : _source.length;
    if (!_normDeferred && rawLen == _normalizedSource.length) {
      return sourceOffset.clamp(0, rawLen);
    }
    final _CrOffsetIndex index = _resolveCrIndex();
    return index.normalizedOffsetOf(sourceOffset);
  }

  _CrOffsetIndex _resolveCrIndex() {
    final _CrOffsetIndex? cached = _readCrIndexExpando(this);
    if (cached != null) {
      return cached;
    }
    final String raw = source;
    final int? knownCount = _normDeferred
        ? null
        : raw.length - _normalizedSource.length;
    final _CrOffsetIndex built = _CrOffsetIndex.build(
      raw,
      knownCount: knownCount,
    );
    _writeCrIndexExpando(this, built);
    return built;
  }

  /// Returns the outer-to-inner [MarkdownBlockNode] path of the blocks
  /// containing 1-based normalized source [line], by binary searches over
  /// parse-time spans, with no parse and no state kept between calls.
  ///
  /// A line inside no block (a blank line between blocks, a line before the
  /// first block, or a line past the last) resolves to the first block
  /// ending at or after it, or else to the last block; a [line] of `0` or
  /// less resolves as line `1`. Returns an empty list only when [blocks] is
  /// empty.
  ///
  /// Three rules correct parse-time lines:
  /// - An alert body carried on in the marker paragraph starts on the line
  ///   after the marker; the marker line resolves to the alert.
  /// - The definitions carved from one paragraph get one line each, aligned
  ///   to the paragraph's last lines; a term line resolves to its first
  ///   definition.
  /// - A line before a details or figure block's first child, or after its
  ///   last child (the tag, `<summary>` and `<figcaption>` lines), resolves
  ///   to the container.
  ///
  /// These cases keep parse-time lines: an alert whose quote opens with
  /// blank `>` lines before the marker maps the marker line to the body; in
  /// a definition paragraph, lines other than the `:` lines after a
  /// definition (continuation lines, link reference or abbreviation
  /// definitions) shift the definitions before them; and the blank line
  /// after a definition ending in indented code belongs to that
  /// definition's group. When footnote definitions nest on one line and
  /// share all their lines, and the innermost holds nothing (no children,
  /// or only empty block quotes, lists and items), the later-cited one
  /// answers.
  ///
  /// A line that holds a footnote definition resolves to that definition,
  /// the innermost when definitions nest, even inside a container whose
  /// first line it is; so for such a container [lineOf] gives a line whose
  /// path is the footnote's. A gap line resolves to the first footnote
  /// definition starting after it when that comes before the next block,
  /// or on the first line of a next block that holds blocks (a definition
  /// the parse moved out of it), choosing among definitions on one line the
  /// innermost, as that line itself does; this does not apply before a
  /// details or figure block's first child or after its last. A footnote
  /// definition's lines are found by linear passes over [footnotes]: one for
  /// [line] itself and one for each gap the descent crosses that a
  /// definition could start in, so a call costs `O(log N)` plus `O(F)` per
  /// pass for `F` definitions, plus an `O(depth)` walk of each candidate in
  /// a full tie.
  ///
  /// The innermost of nested footnote definitions is the one with the later
  /// start line, then the earlier end line. Of definitions sharing all their
  /// lines, it is the one holding something besides the chain of block
  /// quotes, lists and items (or nothing) that the inner definition was
  /// moved out of.
  List<MarkdownBlockNode> blockPathAtLine(int line) =>
      resolveBlockPathAtLine(_blocks, line);

  /// Reverse of [blockPathAtLine], mapping [blockPath] and an intra-block
  /// [fraction] (`0.0` to `1.0`) to a 1-based normalized source line, using
  /// the same lines, in `O(depth)`, plus `O(log G + log K + m)` for `G`
  /// groups and `K` definitions when the last entry is a definition's first
  /// child in a run of `m` definitions sharing one paragraph.
  int lineOf(List<MarkdownBlockNode> blockPath, [double fraction = 0.0]) =>
      resolveLineOfBlockPath(blockPath, fraction);

  /// Serializes this document metadata and AST structure into a JSON-compatible
  /// map.
  Map<String, Object?> toJson() {
    final List<MarkdownOutlineItem> resolvedOutline = outline;
    final List<String> resolvedRemoteImages = remoteImageAddresses;
    return <String, Object?>{
      'blockCount': _blocks.length,
      if (frontmatter != null)
        'frontmatter': <String, Object?>{
          'format': frontmatter!.format,
          'entries': frontmatter!.entries,
        },
      'outline': resolvedOutline
          .map(
            (MarkdownOutlineItem item) => <String, Object?>{
              'text': item.text,
              'level': item.level,
              'line': item.line,
              'slug': item.slug,
            },
          )
          .toList(growable: false),
      'footnotes': _footnotes
          .map(
            (FootnoteDefinitionNode fn) => <String, Object?>{
              'label': fn.label,
              'index': fn.index,
              'referenceCount': fn.referenceCount,
            },
          )
          .toList(growable: false),
      'remoteImageAddresses': resolvedRemoteImages,
      'html': toHtml(),
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownDocument &&
          source == other.source &&
          options == other.options &&
          frontmatter == other.frontmatter &&
          _listEquals(_blocks, other._blocks) &&
          _listEquals(outline, other.outline) &&
          _listEquals(_footnotes, other._footnotes) &&
          _listEquals(remoteImageAddresses, other.remoteImageAddresses) &&
          _mapEquals(_linkDefinitions, other._linkDefinitions) &&
          _mapEquals(_abbreviations, other._abbreviations) &&
          _html == other._html;

  @override
  int get hashCode => Object.hash(
    source,
    options,
    frontmatter,
    Object.hashAll(_blocks),
    Object.hashAll(outline),
    Object.hashAll(_footnotes),
    Object.hashAll(remoteImageAddresses),
    Object.hashAllUnordered(
      _linkDefinitions.entries.map(
        (MapEntry<String, MarkdownLinkDefinition> e) =>
            Object.hash(e.key, e.value),
      ),
    ),
    Object.hashAllUnordered(
      _abbreviations.entries.map(
        (MapEntry<String, String> e) => Object.hash(e.key, e.value),
      ),
    ),
    _html,
  );

  @override
  String toString() {
    final int len = _sourceDeferred ? _lazy!.sourceLength : _source.length;
    return 'MarkdownDocument(blocks: ${_blocks.length}, length: $len)';
  }
}

final Object _crIndexBuildCounterZoneKey = Object();

final class _CrIndexBuildCounter {
  int count = 0;
}

/// Runs [action] and returns its result paired with the number of lazy CRLF
/// offset index constructions performed inside [action].
@visibleForTesting
(T, int) countCrOffsetIndexBuilds<T>(T Function() action) {
  final _CrIndexBuildCounter counter = _CrIndexBuildCounter();
  final T result = runZoned<T>(
    action,
    zoneValues: <Object?, Object?>{_crIndexBuildCounterZoneKey: counter},
  );
  return (result, counter.count);
}

final class _CrOffsetIndex {
  const _CrOffsetIndex({required this.rawLength, required this.crPositions});

  static final Int32List _emptyPositions = Int32List(0);

  factory _CrOffsetIndex.empty(int rawLength) =>
      _CrOffsetIndex(rawLength: rawLength, crPositions: _emptyPositions);

  factory _CrOffsetIndex.build(String raw, {int? knownCount}) {
    assert(() {
      final _CrIndexBuildCounter? counter =
          Zone.current[_crIndexBuildCounterZoneKey] as _CrIndexBuildCounter?;
      if (counter != null) {
        counter.count++;
      }
      return true;
    }());

    final int rawLen = raw.length;
    final int limit = rawLen - 1;
    if (knownCount != null) {
      if (knownCount <= 0) {
        return _CrOffsetIndex.empty(rawLen);
      }
      final Int32List positions = Int32List(knownCount);
      int k = 0;
      for (int i = 0; i < limit; i++) {
        if (raw.codeUnitAt(i) == 0x0D && raw.codeUnitAt(i + 1) == 0x0A) {
          if (k < knownCount) {
            positions[k] = i;
          }
          k++;
          i++;
        }
      }
      if (k == knownCount) {
        return _CrOffsetIndex(rawLength: rawLen, crPositions: positions);
      }
      if (k < knownCount) {
        return _CrOffsetIndex(
          rawLength: rawLen,
          crPositions: Int32List.sublistView(positions, 0, k),
        );
      }
    }

    int count = 0;
    for (int i = 0; i < limit; i++) {
      if (raw.codeUnitAt(i) == 0x0D && raw.codeUnitAt(i + 1) == 0x0A) {
        count++;
        i++;
      }
    }
    if (count == 0) {
      return _CrOffsetIndex.empty(rawLen);
    }
    final Int32List positions = Int32List(count);
    int k = 0;
    for (int i = 0; i < limit; i++) {
      if (raw.codeUnitAt(i) == 0x0D && raw.codeUnitAt(i + 1) == 0x0A) {
        positions[k++] = i;
        i++;
      }
    }
    return _CrOffsetIndex(rawLength: rawLen, crPositions: positions);
  }

  final int rawLength;
  final Int32List crPositions;

  int get normalizedLength => rawLength - crPositions.length;

  int sourceOffsetOf(int normalizedOffset) {
    final int n = normalizedOffset.clamp(0, normalizedLength);
    final int count = crPositions.length;
    if (count == 0) {
      return n;
    }
    int low = 0;
    int high = count;
    while (low < high) {
      final int mid = (low + high) >>> 1;
      if (crPositions[mid] - mid < n) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return n + low;
  }

  int normalizedOffsetOf(int sourceOffset) {
    final int s = sourceOffset.clamp(0, rawLength);
    final int count = crPositions.length;
    if (count == 0) {
      return s;
    }
    int low = 0;
    int high = count;
    while (low < high) {
      final int mid = (low + high) >>> 1;
      if (crPositions[mid] < s) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return s - low;
  }
}

final Expando<_CrOffsetIndex> _crIndexExpando = Expando<_CrOffsetIndex>(
  'MarkdownCrOffsetIndex',
);

_CrOffsetIndex? _readCrIndexExpando(MarkdownDocument doc) {
  try {
    return _crIndexExpando[doc];
  } on ArgumentError {
    return null;
  }
}

void _writeCrIndexExpando(MarkdownDocument doc, _CrOffsetIndex index) {
  try {
    _crIndexExpando[doc] = index;
  } on ArgumentError {
    // Compile-time const MarkdownDocument instances cannot host Expando values
    // on all Dart runtimes; skip caching gracefully.
  }
}

final class _DocumentLazyState {
  _DocumentLazyState({
    List<String>? sourceChunks,
    this.sourceChunkCount = 0,
    this.sourceLength = 0,
    required this.lazyOutline,
    required this.lazyRemoteImages,
  }) : sourceChunks = sourceChunks ?? _emptySourceChunks;

  static final List<String> _emptySourceChunks = <String>[];

  final List<String> sourceChunks;
  final int sourceChunkCount;
  final int sourceLength;
  final bool lazyOutline;
  final bool lazyRemoteImages;
  String? _resolvedSource;
  List<MarkdownOutlineItem>? _resolvedOutline;
  List<String>? _resolvedRemoteImages;

  String resolveSource() {
    final String? cached = _resolvedSource;
    if (cached != null) {
      return cached;
    }
    if (sourceChunkCount == 0) {
      return _resolvedSource = '';
    }
    final List<String> chunks = sourceChunks;
    if (sourceChunkCount == 1) {
      return _resolvedSource = chunks[0];
    }
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < sourceChunkCount; i++) {
      out.write(chunks[i]);
    }
    return _resolvedSource = out.toString();
  }

  List<MarkdownOutlineItem> resolveOutline(
    List<MarkdownBlockNode> blocks,
    MarkdownOptions options,
  ) {
    final List<MarkdownOutlineItem>? cached = _resolvedOutline;
    if (cached != null) {
      return cached;
    }
    return _resolvedOutline = collectOutlineFromBlocks(
      blocks,
      options: options,
    );
  }

  List<String> resolveRemoteImages(
    List<MarkdownBlockNode> blocks,
    MarkdownOptions options,
  ) {
    final List<String>? cached = _resolvedRemoteImages;
    if (cached != null) {
      return cached;
    }
    return _resolvedRemoteImages = collectRemoteImagesFromBlocks(
      blocks,
      options: options,
    );
  }
}

/// Package-internal constructor creating a frozen [MarkdownDocument] with
/// optional lazy [source], [outline], and [remoteImageAddresses] computation.
MarkdownDocument createFrozenDocument({
  String? source,
  List<String>? sourceChunks,
  int sourceChunkCount = 0,
  int sourceLength = 0,
  MarkdownOptions options = const MarkdownOptions(),
  List<MarkdownBlockNode>? blocks,
  MarkdownFrontmatter? frontmatter,
  List<MarkdownOutlineItem>? outline,
  List<FootnoteDefinitionNode> footnotes = const <FootnoteDefinitionNode>[],
  List<String>? remoteImageAddresses,
  Map<String, MarkdownLinkDefinition> linkDefinitions =
      const <String, MarkdownLinkDefinition>{},
  Map<String, String> abbreviations = const <String, String>{},
  String? normalizedSource,
  String? html,
  int? idGeneration,
}) {
  final List<MarkdownBlockNode> resolvedBlocks = blocks ?? emptyFrozenBlockList;
  final bool lazyOutline = outline == null && resolvedBlocks.isNotEmpty;
  final bool lazyRemoteImages =
      remoteImageAddresses == null && resolvedBlocks.isNotEmpty;
  final bool needsLazy = source == null || lazyOutline || lazyRemoteImages;
  return MarkdownDocument._frozen(
    source: source,
    options: options,
    blocks: resolvedBlocks,
    frontmatter: frontmatter,
    outline: outline ?? const <MarkdownOutlineItem>[],
    footnotes: footnotes,
    remoteImageAddresses: remoteImageAddresses ?? const <String>[],
    linkDefinitions: linkDefinitions,
    abbreviations: abbreviations,
    normalizedSource: normalizedSource,
    html: html,
    idGeneration: idGeneration,
    lazy: needsLazy
        ? _DocumentLazyState(
            sourceChunks: sourceChunks,
            sourceChunkCount: sourceChunkCount,
            sourceLength: sourceLength,
            lazyOutline: lazyOutline,
            lazyRemoteImages: lazyRemoteImages,
          )
        : null,
  );
}

/// Fast-path internal constructor for streaming document snapshots.
@pragma('vm:prefer-inline')
MarkdownDocument createStreamingDocument({
  String? source,
  List<String>? sourceChunks,
  int sourceChunkCount = 0,
  int sourceLength = 0,
  required MarkdownOptions options,
  required List<MarkdownBlockNode> blocks,
  required MarkdownFrontmatter? frontmatter,
  bool? hasBlocks,
  List<FootnoteDefinitionNode> footnotes = const <FootnoteDefinitionNode>[],
  Map<String, MarkdownLinkDefinition> linkDefinitions =
      const <String, MarkdownLinkDefinition>{},
  Map<String, String> abbreviations = const <String, String>{},
  String? normalizedSource,
}) {
  final bool lazyMeta = hasBlocks ?? blocks.isNotEmpty;
  return MarkdownDocument._frozen(
    source: source,
    options: options,
    blocks: blocks,
    frontmatter: frontmatter,
    outline: const <MarkdownOutlineItem>[],
    footnotes: footnotes,
    remoteImageAddresses: const <String>[],
    linkDefinitions: linkDefinitions,
    abbreviations: abbreviations,
    normalizedSource: normalizedSource,
    html: null,
    idGeneration: null,
    lazy: _DocumentLazyState(
      sourceChunks: sourceChunks,
      sourceChunkCount: sourceChunkCount,
      sourceLength: sourceLength,
      lazyOutline: lazyMeta,
      lazyRemoteImages: lazyMeta,
    ),
  );
}

/// Returns whether [doc]'s outline has already been eagerly or lazily resolved.
bool hasResolvedDocumentOutline(MarkdownDocument doc) {
  final _DocumentLazyState? lazy = doc._lazy;
  return lazy == null || !lazy.lazyOutline || lazy._resolvedOutline != null;
}

/// Returns whether [doc]'s remote image list has already been resolved.
bool hasResolvedDocumentRemoteImages(MarkdownDocument doc) {
  final _DocumentLazyState? lazy = doc._lazy;
  return lazy == null ||
      !lazy.lazyRemoteImages ||
      lazy._resolvedRemoteImages != null;
}

/// Package-internal accessor returning the cached normalized source string if
/// previously computed for [doc].
String? cachedNormalizedSource(MarkdownDocument doc) =>
    doc._normDeferred ? null : doc._normalizedSource;

/// Package-internal accessor returning the cached incremental ID generation
/// counter for [doc], or `null` if constructed externally.
int? cachedIdGeneration(MarkdownDocument doc) =>
    doc._idGeneration < 0 ? null : doc._idGeneration;

/// Package-internal accessor returning the raw top-level blocks list of [doc].
List<MarkdownBlockNode> rawDocumentBlocks(MarkdownDocument doc) => doc._blocks;

/// Package-internal accessor returning the raw outline list of [doc].
List<MarkdownOutlineItem> rawDocumentOutline(MarkdownDocument doc) =>
    doc.outline;

/// Package-internal accessor returning the raw remote images list of [doc].
List<String> rawDocumentRemoteImages(MarkdownDocument doc) =>
    doc.remoteImageAddresses;

/// Package-internal helper returning a copy of [doc] with updated [blocks]
/// (and optional [footnotes] and [idGeneration]), preserving deferred
/// [MarkdownDocument.source], [MarkdownDocument.outline], and
/// [MarkdownDocument.remoteImageAddresses] without forcing eager AST walks.
MarkdownDocument replaceDocumentBlocks(
  MarkdownDocument doc, {
  required List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode>? footnotes,
  int? idGeneration,
}) {
  final List<FootnoteDefinitionNode> nextFootnotes =
      footnotes ?? doc._footnotes;
  final int? currentGen = cachedIdGeneration(doc);
  final int? nextGen = idGeneration ?? currentGen;
  if (identical(blocks, doc._blocks) &&
      identical(nextFootnotes, doc._footnotes) &&
      nextGen == currentGen) {
    return doc;
  }

  final _DocumentLazyState? prevLazy = doc._lazy;
  final String? explicitSource;
  final List<String>? sourceChunks;
  final int sourceChunkCount;
  final int sourceLength;
  if (!doc._sourceDeferred) {
    explicitSource = doc._source;
    sourceChunks = null;
    sourceChunkCount = 0;
    sourceLength = 0;
  } else if (prevLazy != null && prevLazy._resolvedSource != null) {
    explicitSource = prevLazy._resolvedSource;
    sourceChunks = null;
    sourceChunkCount = 0;
    sourceLength = 0;
  } else {
    explicitSource = null;
    sourceChunks = prevLazy?.sourceChunks;
    sourceChunkCount = prevLazy?.sourceChunkCount ?? 0;
    sourceLength = prevLazy?.sourceLength ?? 0;
  }

  final List<MarkdownOutlineItem>? resolvedOutline =
      hasResolvedDocumentOutline(doc) ? doc.outline : null;
  final List<String>? resolvedRemoteImages =
      hasResolvedDocumentRemoteImages(doc) ? doc.remoteImageAddresses : null;

  return createFrozenDocument(
    source: explicitSource,
    sourceChunks: sourceChunks,
    sourceChunkCount: sourceChunkCount,
    sourceLength: sourceLength,
    options: doc.options,
    blocks: blocks,
    frontmatter: doc.frontmatter,
    outline: resolvedOutline,
    footnotes: freezeList(nextFootnotes),
    remoteImageAddresses: resolvedRemoteImages,
    linkDefinitions: doc._linkDefinitions,
    abbreviations: doc._abbreviations,
    normalizedSource: cachedNormalizedSource(doc),
    html: doc._html,
    idGeneration: nextGen,
  );
}

List<T> _unmodifiableList<T>(List<T> list) {
  if (list.isEmpty) {
    return const <Never>[];
  }
  if (list is UnmodifiableListView<T>) {
    return list;
  }
  return UnmodifiableListView<T>(list);
}

Map<K, V> _unmodifiableMap<K, V>(Map<K, V> map) {
  if (map.isEmpty) {
    return const <Never, Never>{};
  }
  if (map is UnmodifiableMapView<K, V>) {
    return map;
  }
  return UnmodifiableMapView<K, V>(map);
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

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (final MapEntry<K, V> entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}
