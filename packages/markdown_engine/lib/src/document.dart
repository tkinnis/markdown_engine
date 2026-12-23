import 'dart:collection';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart';
import 'debug_counters.dart';
import 'entities.dart' show firstGithubControlSite;
import 'html_fold.dart'
    show
        HtmlRunIndex,
        footnotesOfSectionIn,
        transferFoldSplitGroups,
        writeBackFoldBlocks;
import 'html_render_options.dart';
import 'html_renderer.dart';
import 'options.dart';
import 'rendered_text.dart';
import 'resumable_boundaries.dart' show ResumableBoundaryTable;

/// Lazy or derived [MarkdownDocument] metadata facet that can be materialized
/// eagerly inside a background isolate prior to `Isolate.exit`.
enum MarkdownDocumentFacet {
  /// Heading outline entries ([MarkdownDocument.outline]).
  outline,

  /// Deduplicated external image addresses
  /// ([MarkdownDocument.remoteImageAddresses]).
  remoteImageAddresses,

  /// Generated heading anchor slugs (`HeadingNode.slug` when
  /// [MarkdownOptions.headingSlugs] is enabled).
  headingSlugs,

  /// Unmatched `[^label]` footnote citations
  /// ([MarkdownDocument.undefinedFootnoteReferences]).
  undefinedFootnoteReferences,
}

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
    MarkdownFrontmatter? frontmatter,
    List<MarkdownOutlineItem> outline = const <MarkdownOutlineItem>[],
    List<FootnoteDefinitionNode> footnotes = const <FootnoteDefinitionNode>[],
    List<MarkdownFootnoteReference> undefinedFootnoteReferences =
        const <MarkdownFootnoteReference>[],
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
       _frontmatter = frontmatter,
       _outline = outline,
       _footnotes = footnotes,
       _undefinedFootnoteReferences = undefinedFootnoteReferences,
       _remoteImageAddresses = remoteImageAddresses,
       _linkDefinitions = linkDefinitions,
       _abbreviations = abbreviations,
       _normalizedSource = normalizedSource ?? '',
       _normDeferred = normalizedSource == null,
       _html = html,
       _idGeneration = idGeneration ?? -1,
       _githubControlSite = 0,
       _totals = null,
       _collectionsFrozen = false,
       _lazy = null;

  const MarkdownDocument._frozen({
    required String? source,
    required this.options,
    required List<MarkdownBlockNode> blocks,
    required MarkdownFrontmatter? frontmatter,
    required List<MarkdownOutlineItem> outline,
    required List<FootnoteDefinitionNode> footnotes,
    required List<MarkdownFootnoteReference> undefinedFootnoteReferences,
    required List<String> remoteImageAddresses,
    required Map<String, MarkdownLinkDefinition> linkDefinitions,
    required Map<String, String> abbreviations,
    required String? normalizedSource,
    required String? html,
    required int? idGeneration,
    required int githubControlSite,
    required _DocumentTotals? totals,
    required _DocumentLazyState? lazy,
  }) : _source = source ?? '',
       _sourceDeferred = source == null,
       _blocks = blocks,
       _frontmatter = frontmatter,
       _outline = outline,
       _footnotes = footnotes,
       _undefinedFootnoteReferences = undefinedFootnoteReferences,
       _remoteImageAddresses = remoteImageAddresses,
       _linkDefinitions = linkDefinitions,
       _abbreviations = abbreviations,
       _normalizedSource = normalizedSource ?? '',
       _normDeferred = normalizedSource == null,
       _html = html,
       _idGeneration = idGeneration ?? -1,
       _githubControlSite = githubControlSite,
       _totals = totals,
       _collectionsFrozen = true,
       _lazy = lazy;

  final String _source;
  final bool _sourceDeferred;

  /// Original Markdown source string passed to the parser.
  String get source => _sourceDeferred ? _lazy!.resolveSource() : _source;

  /// Effective [MarkdownOptions] used when parsing [source].
  final MarkdownOptions options;

  final List<MarkdownBlockNode> _blocks;
  final MarkdownFrontmatter? _frontmatter;

  /// Extracted YAML or TOML frontmatter, if present and enabled.
  MarkdownFrontmatter? get frontmatter {
    final _DocumentLazyState? lazy = _lazy;
    return lazy != null && lazy.parse != null
        ? lazy.resolveParse().frontmatter
        : _frontmatter;
  }

  final List<MarkdownOutlineItem> _outline;
  final List<FootnoteDefinitionNode> _footnotes;
  final List<MarkdownFootnoteReference> _undefinedFootnoteReferences;
  final List<String> _remoteImageAddresses;
  final Map<String, MarkdownLinkDefinition> _linkDefinitions;
  final Map<String, String> _abbreviations;
  final String _normalizedSource;
  final bool _normDeferred;
  final String? _html;
  final int _idGeneration;

  /// A control site of the normalized source ([firstGithubControlSite]): -1
  /// when the parse found none, so no final text holds a control character
  /// GitHub writes as another character, otherwise at or before the first,
  /// and 0 when the document was not read for one.
  final int _githubControlSite;

  /// The resumable boundary table and exact budget totals, or `null` for a
  /// document with no table, no budget hit, and zero totals.
  final _DocumentTotals? _totals;

  /// [_totals], or for a deferred parse ([createDeferredParseDocument]) the
  /// totals of a streaming snapshot holding that parse's omitted rest.
  _DocumentTotals? get _effectiveTotals {
    final _DocumentLazyState? lazy = _lazy;
    return lazy != null && lazy.parse != null
        ? lazy.resolveParseTotals()
        : _totals;
  }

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

  /// Unmatched `[^label]` footnote references in ascending source order.
  ///
  /// Populated only when [MarkdownOptions.footnotes] is `true` for each
  /// `[^label]` token outside code, math, autolinks, and raw HTML whose own
  /// bracket pair does not resolve as a footnote, link, or image (including
  /// unmatched `[^label]` tokens inside outer link text or image alt text);
  /// empty otherwise. Omitted from [toJson].
  List<MarkdownFootnoteReference> get undefinedFootnoteReferences =>
      _collectionsFrozen
      ? _undefinedFootnoteReferences
      : _unmodifiableList(_undefinedFootnoteReferences);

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

  /// The source `MarkdownBudgets.maxBlocks` left out of [blocks]: from the
  /// start of the first omitted line to the end of the source, or `null`
  /// when the budget refused nothing.
  ///
  /// Under `maxBlocks` the document is the parse of the source before this
  /// span: the same blocks with the same spans at every depth, so no block
  /// reaches into it. Its offsets and lines are those of every other [SourceSpan],
  /// in the normalized source (a CRLF pair read as one line feed, a leading
  /// byte-order mark counted); [sourceOffsetOf] maps them to [source]. Its
  /// start is the start of a line that holds text, or the start of a
  /// dropped frontmatter block.
  SourceSpan? get omittedRest {
    final _DocumentTotals? totals = _effectiveTotals;
    if (totals == null || totals.restOffset < 0) {
      return null;
    }
    return totals._restSpan ??= SourceSpan(
      startOffset: totals.restOffset,
      endOffset: _normDeferred
          ? normalizedOffsetOf(
              _sourceDeferred ? _lazy!.sourceLength : _source.length,
            )
          : _normalizedSource.length,
      startLine: totals.restLine,
      endLine: totals.restEndLine,
    );
  }

  /// The normalized offset [omittedRest] starts at, or -1 when it is null.
  int get _restOffset => _effectiveTotals?.restOffset ?? -1;

  static void _consumeFacet(Object? _) {}

  /// Eagerly materializes the document metadata and AST fields selected by
  /// [facets] in place on this document.
  ///
  /// When [facets] is empty, performs no work. Intended for background-isolate
  /// callers so requested lazy getters and `HeadingNode.slug` values are
  /// computed prior to `Isolate.exit` ([undefinedFootnoteReferences] is
  /// already materialized eagerly at parse time).
  void resolveFacets(Set<MarkdownDocumentFacet> facets) {
    for (final MarkdownDocumentFacet facet in facets) {
      switch (facet) {
        case MarkdownDocumentFacet.outline:
          _consumeFacet(outline);
        case MarkdownDocumentFacet.remoteImageAddresses:
          _consumeFacet(remoteImageAddresses);
        case MarkdownDocumentFacet.headingSlugs:
          final _DocumentLazyState? lazy = _lazy;
          if (lazy == null || !lazy.knownNoHeadings) {
            resolveHeadingSlugsInBlocks(
              _blocks,
              _footnotes,
              options: options,
              headingCount: lazy?._headingCount ?? -1,
            );
          }
        case MarkdownDocumentFacet.undefinedFootnoteReferences:
          // Populated and frozen eagerly during inline resolution.
          break;
      }
    }
  }

  /// Renders this document into CommonMark/GFM HTML output.
  ///
  /// [sanitizeHtml] overrides `options.sanitizeHtml` for this call, and
  /// [render] shapes heading ids, the id namespace, link filtering and the
  /// code and math hooks. Called with no arguments the output is that of
  /// [options] alone. The empty document renders `''` under every argument.
  ///
  /// When [omittedRest] is set or `MarkdownBudgets.maxOutputBytes` cut the
  /// export, the HTML ends with one omission marker,
  /// `<p class="markdown-omitted">` holding the escaped notice, after the
  /// footnote section and after every open element closes; a document that
  /// `maxBlocks: 0` left empty renders the marker alone.
  /// [MarkdownHtmlRenderOptions.omissionText] words it. The HTML budgets
  /// leave nothing out of the export, which writes raw HTML in full, so
  /// they add no marker.
  String toHtml({bool? sanitizeHtml, MarkdownHtmlRenderOptions? render}) {
    final String? cachedHtml = _html;
    if (cachedHtml != null) {
      return cachedHtml;
    }
    final bool controlFree = _githubControlSite < 0;
    final SourceSpan? rest = omittedRest;
    if (sanitizeHtml == null && render == null) {
      return documentHtmlRenderer(
        options,
        controlFree: controlFree,
      ).render(_blocks, omittedRest: rest);
    }
    final MarkdownOptions effective =
        sanitizeHtml == null || sanitizeHtml == options.sanitizeHtml
        ? options
        : options.copyWith(sanitizeHtml: sanitizeHtml);
    return documentHtmlRenderer(
      effective,
      controlFree: controlFree,
    ).renderWithResult(_blocks, render: render, omittedRest: rest).html;
  }

  /// Extracts normalized plain text from this document using [style].
  ///
  /// When [style] is [MarkdownTextStyle.rendered], leading [FrontmatterNode]
  /// blocks are included only when [showFrontmatter] is `true`, and the text
  /// leaves out the quotation marks a `<q>` draws, as a browser's copy does
  /// ([renderedTextOf] keeps them, as drawn text).
  ///
  /// Each omission notice is a paragraph of its own. Under
  /// [MarkdownTextStyle.rendered] the text carries a notice wherever a limit
  /// left content out of what it writes: after an HTML table's text, after
  /// a list's last item, after an HTML block's kept blocks, after the
  /// frontmatter when it is shown, and the document notice
  /// ([omittedRest]) last. [MarkdownTextStyle.source] writes HTML blocks as
  /// written and leaves frontmatter out, so it carries the document notice
  /// alone, last. [omissionText] words the notices in place of
  /// [MarkdownOmission.notice]. [renderedTextOf] holds no notice.
  String toPlainText({
    MarkdownTextStyle style = MarkdownTextStyle.source,
    bool showFrontmatter = true,
    MarkdownOmissionText? omissionText,
  }) {
    final SourceSpan? rest = omittedRest;
    if (style == MarkdownTextStyle.rendered) {
      return renderDocumentPlainText(
        _blocks,
        rules: renderedTextRulesOf(options),
        showFrontmatter: showFrontmatter,
        omittedRest: rest,
        omissionText: omissionText,
      );
    }
    final String text = blocksToPlainText(_blocks);
    return rest == null ? text : withDocumentRestNotice(text, omissionText);
  }

  /// Returns the rendered plain text of [block] and the map from rendered
  /// offsets to the inline nodes that produced them.
  ///
  /// Built in one walk of [block]'s subtree, in `O(nodes and text of the
  /// subtree)`, with no read of [source]; an [HtmlBlockNode] the parse left
  /// unresolved is resolved for the call and nothing is kept. Each call
  /// returns a new [MarkdownRenderedText], and the caller decides how long to
  /// keep it. A node built through a public constructor keeps the span it was
  /// given, [SourceSpan.zero] by default, which maps to no source position.
  /// `toPlainText(style: MarkdownTextStyle.rendered)` is the same walk without
  /// the map, and its text also leaves out the quotation marks a `<q>` draws,
  /// which this text keeps.
  MarkdownRenderedText renderedTextOf(MarkdownBlockNode block) =>
      buildRenderedText(block, rules: renderedTextRulesOf(options));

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
  /// Two rules correct parse-time lines:
  /// - An alert body carried on in the marker paragraph starts on the line
  ///   after the marker; the marker line resolves to the alert.
  /// - A line before a details or figure block's first child, or after its
  ///   last child (the tag, `<summary>` and `<figcaption>` lines), resolves
  ///   to the container.
  ///
  /// A definition's blocks span their own lines, so a term line resolves to
  /// its group's first definition, as any line before a block does. These
  /// cases keep parse-time lines: an alert whose quote opens with blank `>`
  /// lines before the marker maps the marker line to the body; and the
  /// blank line after a definition ending in indented code belongs to that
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
  /// the same lines, in `O(depth)`.
  int lineOf(List<MarkdownBlockNode> blockPath, [double fraction = 0.0]) =>
      resolveLineOfBlockPath(blockPath, fraction);

  /// Serializes this document metadata and AST structure into a JSON-compatible
  /// map.
  Map<String, Object?> toJson() {
    final List<MarkdownOutlineItem> resolvedOutline = outline;
    final List<String> resolvedRemoteImages = remoteImageAddresses;
    final SourceSpan? rest = omittedRest;
    return <String, Object?>{
      'blockCount': _blocks.length,
      if (rest != null)
        'omittedRest': <String, Object?>{
          'startOffset': rest.startOffset,
          'startLine': rest.startLine,
        },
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
          _listEquals(
            _undefinedFootnoteReferences,
            other._undefinedFootnoteReferences,
          ) &&
          _listEquals(remoteImageAddresses, other.remoteImageAddresses) &&
          _mapEquals(_linkDefinitions, other._linkDefinitions) &&
          _mapEquals(_abbreviations, other._abbreviations) &&
          _html == other._html &&
          _restOffset == other._restOffset;

  @override
  int get hashCode => Object.hash(
    source,
    options,
    frontmatter,
    Object.hashAll(_blocks),
    Object.hashAll(outline),
    Object.hashAll(_footnotes),
    Object.hashAll(_undefinedFootnoteReferences),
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
    _restOffset,
  );

  @override
  String toString() {
    final int len = _sourceDeferred ? _lazy!.sourceLength : _source.length;
    return 'MarkdownDocument(blocks: ${_blocks.length}, length: $len)';
  }
}

final DebugCounterSlot<DebugStepCount> _crIndexBuilds =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of lazy CRLF
/// offset index constructions performed inside [action].
@visibleForTesting
(T, int) countCrOffsetIndexBuilds<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _crIndexBuilds.run(counter, action);
  return (result, counter.count);
}

final class _CrOffsetIndex {
  const _CrOffsetIndex({required this.rawLength, required this.crPositions});

  static final Int32List _emptyPositions = Int32List(0);

  factory _CrOffsetIndex.empty(int rawLength) =>
      _CrOffsetIndex(rawLength: rawLength, crPositions: _emptyPositions);

  factory _CrOffsetIndex.build(String raw, {int? knownCount}) {
    assert(() {
      _crIndexBuilds.current?.count++;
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

/// Where the source a parse's `MarkdownBudgets.maxBlocks` left out starts:
/// the normalized `offset` and the 1-based `line` of the first omitted line,
/// and `lineCount`, the line of the source's last character (the end line of
/// [MarkdownDocument.omittedRest]).
typedef DocumentRestStart = ({int offset, int line, int lineCount});

/// The incremental bookkeeping of a parsed [MarkdownDocument]: its resumable
/// boundary table, its exact block, expanded-byte, and inline-token totals,
/// and where its omitted rest starts.
final class _DocumentTotals {
  _DocumentTotals({
    required this.resumableBoundaries,
    required this.budgetHit,
    required this.totalBlockCount,
    required this.expandedOutputBytes,
    required this.inlineTokenCount,
    required DocumentRestStart? omittedFrom,
  }) : restOffset = omittedFrom?.offset ?? -1,
       restLine = omittedFrom?.line ?? 0,
       restEndLine = omittedFrom?.lineCount ?? 0;

  /// The totals of a streaming snapshot, which keeps only the omitted rest
  /// it was given.
  _DocumentTotals.streamedRest(SourceSpan rest)
    : resumableBoundaries = null,
      budgetHit = false,
      totalBlockCount = 0,
      expandedOutputBytes = 0,
      inlineTokenCount = 0,
      restOffset = rest.startOffset,
      restLine = rest.startLine,
      restEndLine = rest.endLine,
      _restSpan = rest;

  final ResumableBoundaryTable? resumableBoundaries;
  final bool budgetHit;
  final int totalBlockCount;
  final int expandedOutputBytes;
  final int inlineTokenCount;

  /// The normalized offset where the omitted rest starts, or -1 when the
  /// parse omitted nothing.
  final int restOffset;

  /// The line where the omitted rest starts (0 when [restOffset] is -1).
  final int restLine;

  /// The line of the source's last character, the omitted rest's end line
  /// (0 when [restOffset] is -1).
  final int restEndLine;

  /// [MarkdownDocument.omittedRest], built on its first read.
  SourceSpan? _restSpan;
}

/// The deferred parse of a [createDeferredParseDocument] snapshot and what
/// it gave.
final class _DeferredParse {
  _DeferredParse(this.parse);

  /// The parse of the source whose blocks, frontmatter and omitted rest the
  /// document holds.
  final MarkdownDocument Function(String source) parse;
  MarkdownDocument? parsed;
  _DocumentTotals? totals;
  bool totalsResolved = false;
}

/// A document's lazily built source, outline and remote images. A streaming
/// snapshot makes one per append, so its facts share one packed field and a
/// deferred parse's state lives apart.
final class _DocumentLazyState {
  _DocumentLazyState({
    List<String>? sourceChunks,
    this.sourceChunkCount = 0,
    this.sourceLength = 0,
    this.resolution = 0,
    required bool lazyOutline,
    required bool lazyRemoteImages,
    int headingCount = -1,
    MarkdownDocument Function(String source)? parse,
  }) : sourceChunks = sourceChunks ?? _emptySourceChunks,
       _bits =
           (lazyOutline ? _lazyOutlineBit : 0) |
           (lazyRemoteImages ? _lazyRemoteImagesBit : 0) |
           ((headingCount + 1) << _headingCountShift),
       _deferred = parse == null ? null : _DeferredParse(parse);

  static final List<String> _emptySourceChunks = <String>[];

  static const int _lazyOutlineBit = 1;
  static const int _lazyRemoteImagesBit = 2;

  /// Set once [isCleanLfChunks] has scanned the chunks.
  static const int _cleanLfKnownBit = 4;

  /// The scanned chunks hold no carriage return and no NUL.
  static const int _cleanLfBit = 8;
  static const int _headingCountShift = 4;

  final List<String> sourceChunks;
  final int sourceChunkCount;
  final int sourceLength;

  /// Which reading of the text before the last append the blocks follow
  /// ([documentExtends]), or [_replacedBlocks].
  final int resolution;

  /// The [resolution] of a document whose blocks are not the ones its stream
  /// published.
  static const int _replacedBlocks = -1;

  /// The flags above, the clean line-feed scan's answer, and from
  /// [_headingCountShift] the document's heading count plus one (`0` when
  /// unknown).
  int _bits;
  final _DeferredParse? _deferred;
  String? _resolvedSource;
  List<MarkdownOutlineItem>? _resolvedOutline;
  List<String>? _resolvedRemoteImages;

  bool get lazyOutline => (_bits & _lazyOutlineBit) != 0;
  bool get lazyRemoteImages => (_bits & _lazyRemoteImagesBit) != 0;
  bool get knownNoHeadings => _headingCount == 0;

  /// For a deferred parse ([createDeferredParseDocument]), the parse of the
  /// source whose blocks, frontmatter and omitted rest the document holds;
  /// null otherwise.
  MarkdownDocument Function(String source)? get parse => _deferred?.parse;

  /// Headings in the whole document, or `-1` when unknown.
  int get _headingCount => (_bits >> _headingCountShift) - 1;

  bool isCleanLfChunks() {
    final int bits = _bits;
    if ((bits & _cleanLfKnownBit) != 0) {
      return (bits & _cleanLfBit) != 0;
    }
    final List<String> chunks = sourceChunks;
    for (int i = 0; i < sourceChunkCount; i++) {
      final String chunk = chunks[i];
      for (int j = 0; j < chunk.length; j++) {
        final int cu = chunk.codeUnitAt(j);
        if (cu == 0x0D || cu == 0x00) {
          _bits = bits | _cleanLfKnownBit;
          return false;
        }
      }
    }
    _bits = bits | _cleanLfKnownBit | _cleanLfBit;
    return true;
  }

  /// Runs [parse] on the source once.
  MarkdownDocument resolveParse() {
    final _DeferredParse deferred = _deferred!;
    return deferred.parsed ??= deferred.parse(resolveSource());
  }

  /// The totals of a streaming snapshot holding the omitted rest of
  /// [resolveParse], or null when it omitted nothing.
  _DocumentTotals? resolveParseTotals() {
    final _DeferredParse deferred = _deferred!;
    if (!deferred.totalsResolved) {
      deferred.totalsResolved = true;
      final SourceSpan? rest = resolveParse().omittedRest;
      deferred.totals = rest == null
          ? null
          : _DocumentTotals.streamedRest(rest);
    }
    return deferred.totals;
  }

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
    if (knownNoHeadings) {
      return _resolvedOutline = const <MarkdownOutlineItem>[];
    }
    if (_headingCount >= 0) {
      final List<MarkdownOutlineItem>? topLevel = collectTopLevelOutline(
        blocks,
        options: options,
        headingCount: _headingCount,
      );
      if (topLevel != null) {
        return _resolvedOutline = topLevel;
      }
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
  int resolution = 0,
  MarkdownOptions options = const MarkdownOptions(),
  List<MarkdownBlockNode>? blocks,
  MarkdownFrontmatter? frontmatter,
  List<MarkdownOutlineItem>? outline,
  int headingCount = -1,
  List<FootnoteDefinitionNode> footnotes = const <FootnoteDefinitionNode>[],
  List<MarkdownFootnoteReference> undefinedFootnoteReferences =
      const <MarkdownFootnoteReference>[],
  List<String>? remoteImageAddresses,
  Map<String, MarkdownLinkDefinition> linkDefinitions =
      const <String, MarkdownLinkDefinition>{},
  Map<String, String> abbreviations = const <String, String>{},
  String? normalizedSource,
  String? html,
  int? idGeneration,
  int githubControlSite = 0,
  ResumableBoundaryTable? resumableBoundaries,
  bool budgetHit = false,
  int totalBlockCount = 0,
  int expandedOutputBytes = 0,
  int inlineTokenCount = 0,
  required DocumentRestStart? omittedFrom,
  List<MarkdownBlockNode>? markdownLayer,
  HtmlRunIndex? runIndex,
}) {
  final List<MarkdownBlockNode> resolvedBlocks = blocks ?? emptyFrozenBlockList;
  final bool lazyOutline = outline == null && resolvedBlocks.isNotEmpty;
  final bool lazyRemoteImages =
      remoteImageAddresses == null && resolvedBlocks.isNotEmpty;
  final bool needsLazy = source == null || lazyOutline || lazyRemoteImages;
  final MarkdownDocument doc = MarkdownDocument._frozen(
    source: source,
    options: options,
    blocks: resolvedBlocks,
    frontmatter: frontmatter,
    outline: outline ?? const <MarkdownOutlineItem>[],
    footnotes: runIndex == null || runIndex.isEmpty
        ? footnotes
        : footnotesOfSectionIn(footnotes, resolvedBlocks),
    undefinedFootnoteReferences: undefinedFootnoteReferences,
    remoteImageAddresses: remoteImageAddresses ?? const <String>[],
    linkDefinitions: linkDefinitions,
    abbreviations: abbreviations,
    normalizedSource: normalizedSource,
    html: html,
    idGeneration: idGeneration,
    githubControlSite: githubControlSite,
    totals:
        resumableBoundaries == null &&
            !budgetHit &&
            totalBlockCount == 0 &&
            expandedOutputBytes == 0 &&
            inlineTokenCount == 0 &&
            omittedFrom == null
        ? null
        : _DocumentTotals(
            resumableBoundaries: resumableBoundaries,
            budgetHit: budgetHit,
            totalBlockCount: totalBlockCount,
            expandedOutputBytes: expandedOutputBytes,
            inlineTokenCount: inlineTokenCount,
            omittedFrom: omittedFrom,
          ),
    lazy: needsLazy
        ? _DocumentLazyState(
            sourceChunks: sourceChunks,
            sourceChunkCount: sourceChunkCount,
            sourceLength: sourceLength,
            resolution: resolution,
            lazyOutline: lazyOutline,
            lazyRemoteImages: lazyRemoteImages,
            headingCount: headingCount,
          )
        : null,
  );
  _storeDocumentLayers(doc, markdownLayer, runIndex);
  return doc;
}

/// Fast-path internal constructor for streaming document snapshots.
@pragma('vm:prefer-inline')
MarkdownDocument createStreamingDocument({
  String? source,
  List<String>? sourceChunks,
  int sourceChunkCount = 0,
  int sourceLength = 0,
  int resolution = 0,
  required MarkdownOptions options,
  required List<MarkdownBlockNode> blocks,
  required MarkdownFrontmatter? frontmatter,
  bool? hasBlocks,
  List<FootnoteDefinitionNode> footnotes = const <FootnoteDefinitionNode>[],
  List<MarkdownFootnoteReference> undefinedFootnoteReferences =
      const <MarkdownFootnoteReference>[],
  Map<String, MarkdownLinkDefinition> linkDefinitions =
      const <String, MarkdownLinkDefinition>{},
  Map<String, String> abbreviations = const <String, String>{},
  String? normalizedSource,
  required SourceSpan? omittedRest,
  List<MarkdownBlockNode>? markdownLayer,
  HtmlRunIndex? runIndex,
}) {
  final bool lazyMeta = hasBlocks ?? blocks.isNotEmpty;
  final MarkdownDocument doc = MarkdownDocument._frozen(
    source: source,
    options: options,
    blocks: blocks,
    frontmatter: frontmatter,
    outline: const <MarkdownOutlineItem>[],
    footnotes: runIndex == null || runIndex.isEmpty
        ? footnotes
        : footnotesOfSectionIn(footnotes, blocks),
    undefinedFootnoteReferences: undefinedFootnoteReferences,
    remoteImageAddresses: const <String>[],
    linkDefinitions: linkDefinitions,
    abbreviations: abbreviations,
    normalizedSource: normalizedSource,
    html: null,
    idGeneration: null,
    githubControlSite: 0,
    totals: omittedRest == null
        ? null
        : _DocumentTotals.streamedRest(omittedRest),
    lazy: _DocumentLazyState(
      sourceChunks: sourceChunks,
      sourceChunkCount: sourceChunkCount,
      sourceLength: sourceLength,
      resolution: resolution,
      lazyOutline: lazyMeta,
      lazyRemoteImages: lazyMeta,
    ),
  );
  if (runIndex != null) {
    _storeDocumentLayers(doc, markdownLayer, runIndex);
  }
  return doc;
}

/// Package-internal constructor creating a streaming snapshot that is
/// `MarkdownEngine.parse` of its source, the first [sourceChunkCount] of
/// [sourceChunks]: [parse] runs on that source when the document's blocks,
/// frontmatter or omitted rest are first read, so publishing it costs
/// nothing however long the source is. The parse must have no document
/// body, as for a source that frontmatter covers to its last line: the
/// snapshot's footnotes, footnote references, and link and abbreviation
/// definitions are empty, and its outline, remote images and HTML are built
/// from its blocks.
MarkdownDocument createDeferredParseDocument({
  required List<String> sourceChunks,
  required int sourceChunkCount,
  required int sourceLength,
  required MarkdownOptions options,
  String? normalizedSource,
  required MarkdownDocument Function(String source) parse,
}) {
  final _DocumentLazyState lazy = _DocumentLazyState(
    sourceChunks: sourceChunks,
    sourceChunkCount: sourceChunkCount,
    sourceLength: sourceLength,
    lazyOutline: true,
    lazyRemoteImages: true,
    parse: parse,
  );
  return MarkdownDocument._frozen(
    source: null,
    options: options,
    blocks: _DeferredParseBlocks(lazy),
    frontmatter: null,
    outline: const <MarkdownOutlineItem>[],
    footnotes: const <FootnoteDefinitionNode>[],
    undefinedFootnoteReferences: const <MarkdownFootnoteReference>[],
    remoteImageAddresses: const <String>[],
    linkDefinitions: const <String, MarkdownLinkDefinition>{},
    abbreviations: const <String, String>{},
    normalizedSource: normalizedSource,
    html: null,
    idGeneration: null,
    githubControlSite: 0,
    totals: null,
    lazy: lazy,
  );
}

/// The blocks of a deferred parse ([createDeferredParseDocument]), read
/// from the parse when first asked for.
final class _DeferredParseBlocks extends ListBase<MarkdownBlockNode>
    with PackageUnmodifiableListMixin<MarkdownBlockNode> {
  _DeferredParseBlocks(this._lazy);

  final _DocumentLazyState _lazy;

  @override
  int get length => _lazy.resolveParse()._blocks.length;

  @override
  MarkdownBlockNode operator [](int index) =>
      _lazy.resolveParse()._blocks[index];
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

/// Returns whether every [HeadingNode] in [doc] has an eagerly materialized
/// slug without triggering lazy evaluation.
@visibleForTesting
bool hasResolvedDocumentHeadingSlugs(MarkdownDocument doc) =>
    allHeadingSlugsResolved(doc._blocks, doc._footnotes);

/// Returns whether [doc]'s lazy metadata records that no headings exist.
@visibleForTesting
bool debugDocumentKnownNoHeadings(MarkdownDocument doc) =>
    doc._lazy?.knownNoHeadings ?? false;

/// Returns the heading count recorded on [doc]'s lazy metadata, or `-1` when
/// unknown or when lazy state is absent.
@visibleForTesting
int debugDocumentHeadingCount(MarkdownDocument doc) =>
    doc._lazy?._headingCount ?? -1;

/// Package-internal accessor returning [doc]'s raw source string when already
/// materialized (or empty / single-chunk), or `null` when deferred across
/// multiple chunks.
String? eagerDocumentSource(MarkdownDocument doc) {
  if (!doc._sourceDeferred) {
    return doc._source;
  }
  final _DocumentLazyState lazy = doc._lazy!;
  final String? resolved = lazy._resolvedSource;
  if (resolved != null) {
    return resolved;
  }
  if (lazy.sourceChunkCount == 0) {
    return lazy._resolvedSource = '';
  }
  if (lazy.sourceChunkCount == 1) {
    return lazy._resolvedSource = lazy.sourceChunks[0];
  }
  return null;
}

/// Package-internal accessor returning the UTF-16 length of [doc]'s raw source
/// without materializing deferred multi-chunk buffers.
int documentSourceLength(MarkdownDocument doc) =>
    doc._sourceDeferred ? doc._lazy!.sourceLength : doc._source.length;

/// Package-internal check returning whether [doc] is a snapshot of the stream
/// [earlier] is one of, taken when nothing but more text had been appended
/// and that text left the blocks before it as they were.
///
/// A stream adds each piece of text to one list its snapshots share, and
/// starts another list when it is reset or its text is replaced. It counts
/// the times appended text could give earlier blocks another reading, as a
/// link, footnote or abbreviation definition does whether or not one of them
/// reads it. The answer is `false` for a document that does not read that
/// list, such as the one a finished stream publishes, and for one whose
/// blocks were replaced ([replaceDocumentBlocks]).
bool documentExtends(MarkdownDocument doc, MarkdownDocument earlier) {
  final _DocumentLazyState? lazy = doc._lazy;
  final _DocumentLazyState? earlierLazy = earlier._lazy;
  return lazy != null &&
      earlierLazy != null &&
      earlierLazy.sourceChunkCount > 0 &&
      lazy.sourceChunkCount >= earlierLazy.sourceChunkCount &&
      lazy.resolution == earlierLazy.resolution &&
      lazy.resolution != _DocumentLazyState._replacedBlocks &&
      identical(lazy.sourceChunks, earlierLazy.sourceChunks);
}

/// Package-internal check returning whether [doc]'s deferred source chunks
/// contain neither `\r` nor `\u0000`, caching the result without concatenating
/// chunks.
bool isDeferredDocumentSourceCleanLf(MarkdownDocument doc) =>
    doc._sourceDeferred && doc._lazy!.isCleanLfChunks();

/// Returns whether [doc]'s raw [MarkdownDocument.source] string is
/// materialized rather than deferred across multiple chunks.
@visibleForTesting
bool hasMaterializedDocumentSource(MarkdownDocument doc) =>
    !doc._sourceDeferred || doc._lazy?._resolvedSource != null;

/// Package-internal accessor returning the cached normalized source string if
/// previously computed for [doc].
String? cachedNormalizedSource(MarkdownDocument doc) =>
    doc._normDeferred ? null : doc._normalizedSource;

/// Package-internal accessor returning the cached incremental ID generation
/// counter for [doc], or `null` if constructed externally.
int? cachedIdGeneration(MarkdownDocument doc) =>
    doc._idGeneration < 0 ? null : doc._idGeneration;

/// Package-internal accessor returning the control site recorded for [doc]'s
/// normalized source ([firstGithubControlSite]): -1 when it has none, 0 when
/// it was not read for one.
int documentGithubControlSite(MarkdownDocument doc) => doc._githubControlSite;

/// Package-internal accessor returning the resumable boundary table recorded
/// by the block parser for [doc].
ResumableBoundaryTable? cachedResumableBoundaries(MarkdownDocument doc) =>
    doc._effectiveTotals?.resumableBoundaries;

/// Package-internal accessor returning whether [doc] reached a block, token,
/// or expanded-output budget during parsing.
bool hasDocumentHitBudget(MarkdownDocument doc) =>
    doc._effectiveTotals?.budgetHit ?? false;

/// Package-internal accessor returning where [doc]'s omitted rest starts
/// ([MarkdownDocument.omittedRest]), or `null` when it omitted nothing.
DocumentRestStart? documentOmittedFrom(MarkdownDocument doc) {
  final _DocumentTotals? totals = doc._effectiveTotals;
  if (totals == null || totals.restOffset < 0) {
    return null;
  }
  return (
    offset: totals.restOffset,
    line: totals.restLine,
    lineCount: totals.restEndLine,
  );
}

/// Package-internal accessor returning the blocks opened in [doc], nested
/// blocks included, which is the count `MarkdownBudgets.maxBlocks` limits.
/// Incremental edits keep it exact.
int documentTotalBlockCount(MarkdownDocument doc) =>
    doc._effectiveTotals?.totalBlockCount ?? 0;

/// Package-internal accessor returning the expanded reference-link and
/// abbreviation code units in [doc]. Incremental edits keep it exact.
int documentExpandedOutputBytes(MarkdownDocument doc) =>
    doc._effectiveTotals?.expandedOutputBytes ?? 0;

/// Package-internal accessor returning the inline scanner tokens in [doc].
/// Incremental edits keep it exact.
int documentInlineTokenCount(MarkdownDocument doc) =>
    doc._effectiveTotals?.inlineTokenCount ?? 0;

/// Returns the active slice-segment count of [doc]'s resumable boundary table
/// (`0` when absent or empty, `1` when flat).
@visibleForTesting
int debugBoundarySegmentCount(MarkdownDocument doc) =>
    doc._effectiveTotals?.resumableBoundaries?.segmentCount ?? 0;

/// Package-internal accessor returning the raw top-level blocks list of [doc].
List<MarkdownBlockNode> rawDocumentBlocks(MarkdownDocument doc) => doc._blocks;

/// The Markdown layer and the run index of a document whose fold found a
/// run, keyed on the document; a document without an entry has one layer.
final Expando<({List<MarkdownBlockNode> markdownLayer, HtmlRunIndex runIndex})>
_documentLayers =
    Expando<({List<MarkdownBlockNode> markdownLayer, HtmlRunIndex runIndex})>(
      'document layers',
    );

void _storeDocumentLayers(
  MarkdownDocument doc,
  List<MarkdownBlockNode>? markdownLayer,
  HtmlRunIndex? runIndex,
) {
  if (markdownLayer == null) {
    return;
  }
  if (runIndex == null || runIndex.isEmpty) {
    // One layer: under resolveHtml the blocks a heading slug pass rebuilt
    // keep the split groups the next edit's fold feeds as one block.
    // Without it the resolution recorded none.
    if (doc.options.resolveHtml) {
      transferFoldSplitGroups(markdownLayer, doc._blocks);
    }
    return;
  }
  // Only a fold under resolveHtml finds a run, and the layer accessors read
  // an entry only for a document under it.
  assert(doc.options.resolveHtml, 'a run index stored without resolveHtml');
  _documentLayers[doc] = (markdownLayer: markdownLayer, runIndex: runIndex);
}

/// Package-internal: the Markdown layer of [doc], the top-level blocks the
/// block parser and the inline resolver made, which the document stream
/// folded into [MarkdownDocument.blocks]; the blocks themselves when the
/// fold found no run. Only a document under `resolveHtml` is folded, so
/// only one under it can hold two layers.
List<MarkdownBlockNode> documentMarkdownLayer(MarkdownDocument doc) =>
    (doc.options.resolveHtml ? _documentLayers[doc]?.markdownLayer : null) ??
    doc._blocks;

/// Package-internal: the runs the document stream's fold found in [doc],
/// empty when its blocks are its Markdown layer.
HtmlRunIndex documentRunIndex(MarkdownDocument doc) =>
    (doc.options.resolveHtml ? _documentLayers[doc]?.runIndex : null) ??
    HtmlRunIndex.empty;

/// Package-internal accessor returning the raw outline list of [doc].
List<MarkdownOutlineItem> rawDocumentOutline(MarkdownDocument doc) =>
    doc.outline;

/// Package-internal accessor returning the raw remote images list of [doc].
List<String> rawDocumentRemoteImages(MarkdownDocument doc) =>
    doc.remoteImageAddresses;

/// Package-internal accessor returning the raw undefined footnote references
/// list of [doc].
List<MarkdownFootnoteReference> rawDocumentUndefinedFootnotes(
  MarkdownDocument doc,
) => doc._undefinedFootnoteReferences;

/// Package-internal helper returning a copy of [doc] with updated [blocks]
/// (and optional [footnotes] and [idGeneration]), preserving deferred
/// [MarkdownDocument.source], [MarkdownDocument.outline], and
/// [MarkdownDocument.remoteImageAddresses] without forcing eager AST walks.
MarkdownDocument replaceDocumentBlocks(
  MarkdownDocument doc, {
  required List<MarkdownBlockNode> blocks,
  List<FootnoteDefinitionNode>? footnotes,
  int? idGeneration,
  bool preserveHeadingCounts = false,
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
    resolution: _DocumentLazyState._replacedBlocks,
    options: doc.options,
    blocks: blocks,
    frontmatter: doc.frontmatter,
    outline: resolvedOutline,
    headingCount: blocks.isEmpty
        ? 0
        : (preserveHeadingCounts ? (prevLazy?._headingCount ?? -1) : -1),
    footnotes: freezeList(nextFootnotes),
    undefinedFootnoteReferences: freezeList(doc._undefinedFootnoteReferences),
    remoteImageAddresses: resolvedRemoteImages,
    linkDefinitions: doc._linkDefinitions,
    abbreviations: doc._abbreviations,
    normalizedSource: cachedNormalizedSource(doc),
    html: doc._html,
    idGeneration: nextGen,
    githubControlSite: doc._githubControlSite,
    resumableBoundaries: doc._effectiveTotals?.resumableBoundaries,
    budgetHit: doc._effectiveTotals?.budgetHit ?? false,
    totalBlockCount: doc._effectiveTotals?.totalBlockCount ?? 0,
    expandedOutputBytes: doc._effectiveTotals?.expandedOutputBytes ?? 0,
    inlineTokenCount: doc._effectiveTotals?.inlineTokenCount ?? 0,
    omittedFrom: documentOmittedFrom(doc),
    // Reconciled blocks stand for the fold layer node for node; their
    // nodes outside every run are written into the Markdown layer. Without
    // resolveHtml the blocks are the one layer.
    markdownLayer:
        doc.options.resolveHtml && blocks.length == doc._blocks.length
        ? writeBackFoldBlocks(
            documentMarkdownLayer(doc),
            documentRunIndex(doc),
            blocks,
          )
        : null,
    runIndex: blocks.length == doc._blocks.length
        ? documentRunIndex(doc)
        : null,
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
