import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'ast_walkers.dart'
    show
        blockContainsHeading,
        containsHeadingInBlocks,
        fixedHeadingSlug,
        headingAllowsGeneratedSlug,
        headingHasExplicitId,
        headingTakesGeneratedSlug,
        rebuildContainerBlock,
        recomputeResolvedHtmlBlockSlugs;
import 'block_direction.dart';
import 'budgets.dart';
import 'debug_counters.dart';
import 'drawn_block.dart' show blockDrawsNothing;
import 'drawn_inline.dart';
import 'emoji.dart';
import 'entities.dart';
import 'github_dollar_math.dart';
import 'html_fold.dart' show blockHoldsRawHtml;
import 'html_parse_form.dart'
    show
        HtmlParseFormEmitter,
        markdownBlockElementTagOf,
        markdownElementTags,
        markdownInlineElementTagOf,
        footnoteBackrefCount,
        writeFootnoteBackrefHtml,
        writeFootnoteBackrefsHtml,
        writeTaskCheckboxHtml;
import 'list_nesting.dart' show ListAncestry, ListPlacement, placementOf;
import 'options.dart';
import 'raw_inline_directive.dart';
import 'security.dart';
import 'slugs.dart';
import 'text_source_map.dart';
import 'unicode.dart';
import 'url_utils.dart' show percentEncodeHrefFragment, writeEscapedHtml;

export 'ast.dart' show headingOutlineTextOf, headingSlugTextOf;

/// The fragment an [HtmlBlockNode] stands for: resolved
/// ([ResolvedHtmlFragment]), or resolved when it is first read
/// ([DeferredHtmlFragment]).
sealed class HtmlFragmentSource {
  const HtmlFragmentSource();

  /// The resolved fragment.
  ResolvedHtmlFragment get fragment;

  /// Whether the fragment's blocks contain at least one [HeadingNode] at any
  /// depth, read without resolving it.
  bool get hasHeadings;

  /// The surrounding list ancestry the fragment resolves under when GitHub
  /// list nesting is active, read without resolving it.
  ListAncestry get inheritedListAncestry;

  /// Whether an image left at the root of the fragment's tree has a
  /// paragraph of its own ([wrapRootImagesInParagraphs]), read without
  /// resolving it: true for a block at the top level of the document, false
  /// for one inside a container, whose root is the container's place.
  bool get wrapsRootImages;

  /// Whether the fragment's blocks are ones a run of the document stream
  /// converted, gathered into one node: they read what the run read, as the
  /// elements left open around them, and not the block's literal alone.
  bool get gathersRunBlocks;

  /// This fragment for a block whose id is [newPrefix] in place of
  /// [oldPrefix]: each `[oldPrefix]-*` id of its blocks is `[newPrefix]-*`.
  /// One not resolved yet stays so.
  HtmlFragmentSource withBlockIds(String oldPrefix, String newPrefix);
}

/// Cached result of resolving an [HtmlBlockNode] fragment in a single pass.
@immutable
final class ResolvedHtmlFragment extends HtmlFragmentSource {
  /// Creates a [ResolvedHtmlFragment].
  const ResolvedHtmlFragment({
    required this.blocks,
    this.hasHeadings = false,
    this.maxUlDepth = 0,
    this.maxOlDepth = 0,
    this.inheritedListAncestry = ListAncestry.none,
    this.wrapsRootImages = true,
    required this.headingBindings,
    this.hasCustomHeadingSlugs = false,
    this.tree,
    this.gathersRunBlocks = false,
    required this.restOmitted,
  });

  /// Shared empty result for whitespace, comment, or stripped HTML fragments.
  static final ResolvedHtmlFragment empty = ResolvedHtmlFragment(
    blocks: emptyFrozenBlockList,
    headingBindings: const <({HtmlElement element, List<int> path})>[],
    restOmitted: false,
  );

  /// Frozen top-level AST blocks (`HtmlBlockNode.resolvedBlocks`).
  final List<MarkdownBlockNode> blocks;

  @override
  ResolvedHtmlFragment get fragment => this;

  @override
  ResolvedHtmlFragment withBlockIds(String oldPrefix, String newPrefix) =>
      rebindResolvedHtmlFragmentIds(this, oldPrefix, newPrefix);

  /// Whether [blocks] contains at least one [HeadingNode] at any depth.
  @override
  final bool hasHeadings;

  /// The deepest nesting of `ul` elements the converter read in the
  /// fragment: 1 for a `ul` inside no other `ul`, 0 when it read none.
  final int maxUlDepth;

  /// The deepest nesting of `ol` elements the converter read in the
  /// fragment, as [maxUlDepth] counts `ul` elements.
  final int maxOlDepth;

  /// The surrounding list ancestry under which this fragment was resolved
  /// when GitHub list nesting is active.
  @override
  final ListAncestry inheritedListAncestry;

  @override
  final bool wrapsRootImages;

  @override
  final bool gathersRunBlocks;

  /// Child-index paths from [blocks] to each [HeadingNode] produced from an
  /// [HtmlElement] in this fragment.
  final List<({HtmlElement element, List<int> path})> headingBindings;

  /// Whether any [HeadingNode] in [blocks] carries a whole-element heading
  /// group slug base distinct from [HeadingNode.text].
  final bool hasCustomHeadingSlugs;

  /// The resolved HTML tree produced by [resolveHtmlTree] when
  /// [MarkdownOptions.resolveHtml] is enabled, or `null` otherwise.
  final HtmlTree? tree;

  /// Whether `MarkdownBudgets.maxHtmlBlocks` or
  /// `MarkdownBudgets.maxHtmlInlines` refused a node of the fragment, so
  /// [blocks] hold the part of the fragment before that node, in document
  /// order, and the rest of the fragment is omitted.
  ///
  /// It is `false` when the budgets ran out exactly at the fragment's last
  /// node, or when only white space or comments followed it.
  final bool restOmitted;
}

/// The fragment of a top-level HTML block under
/// [MarkdownOptions.resolveHtml], resolved when it is first read, from the
/// inputs the parse that made the block gives it: every node that stands for
/// the block, at any span, shares it and so the blocks it resolves to.
///
/// It stands only for a literal that holds no heading start tag
/// ([mayHoldHtmlHeading]), since the parse numbers the slugs of a fragment's
/// headings as it resolves them, and for a block inside no list, whose list
/// ancestry is [ListAncestry.none].
final class DeferredHtmlFragment extends HtmlFragmentSource {
  /// Creates the fragment of the block [parentBlockId] at [baseSpan], whose
  /// [literal] maps to the source through [literalMap].
  DeferredHtmlFragment(
    this.literal, {
    required this.parentBlockId,
    required this.options,
    required this.baseSpan,
    required this.literalMap,
    required this.controlFree,
  }) : _source = null,
       assert(options.resolveHtml),
       assert(!mayHoldHtmlHeading(literal));

  /// The fragment of [source]'s block under the id [parentBlockId].
  DeferredHtmlFragment._withIds(
    DeferredHtmlFragment source, {
    required this.parentBlockId,
  }) : _source = source,
       literal = source.literal,
       options = source.options,
       baseSpan = source.baseSpan,
       literalMap = source.literalMap,
       controlFree = source.controlFree;

  /// The fragment the parse made, when this one stands for its block under
  /// another id: it is the one that reads [literal], and [fragment] is its
  /// blocks under the ids of this one, which keep their content identity.
  final DeferredHtmlFragment? _source;

  /// The block's literal.
  final String literal;

  /// The id the ids of the fragment's blocks start with.
  final String parentBlockId;

  /// The options the block was parsed under.
  final MarkdownOptions options;

  /// The block's span where the parse made it.
  final SourceSpan baseSpan;

  /// The map from positions of [literal] to source offsets, relative to
  /// [baseSpan]'s start offset.
  final Int32List? literalMap;

  /// Whether the document the block comes from holds no control site.
  final bool controlFree;

  ResolvedHtmlFragment? _resolved;

  /// Whether a reading of [literal] alone left the builder off base, so
  /// [resolvesToRunBase] answers for every later walk that meets the block
  /// without another.
  bool _leavesRunBase = false;

  @override
  bool get hasHeadings => false;

  @override
  ListAncestry get inheritedListAncestry => ListAncestry.none;

  @override
  bool get wrapsRootImages => true;

  @override
  bool get gathersRunBlocks => false;

  @override
  ResolvedHtmlFragment get fragment => _resolved ??=
      _source?.fragment.withBlockIds(_source.parentBlockId, parentBlockId) ??
      parseHtmlBlockFragment(
        literal,
        parentBlockId: parentBlockId,
        options: options,
        baseSpan: baseSpan,
        literalMap: literalMap,
        controlFree: controlFree,
      );

  @override
  HtmlFragmentSource withBlockIds(String oldPrefix, String newPrefix) {
    if (oldPrefix == newPrefix) {
      return this;
    }
    if (_resolved != null || parentBlockId != oldPrefix) {
      return fragment.withBlockIds(oldPrefix, newPrefix);
    }
    return DeferredHtmlFragment._withIds(
      _source ?? this,
      parentBlockId: newPrefix,
    );
  }

  /// Whether the HTML tree builder that reads [literal] alone stands at base
  /// after it ([HtmlTree.endsAtRunBase]). When it does, the tree it built is
  /// converted and kept as [fragment]; otherwise the reading stops there and
  /// that answer alone is kept.
  bool resolvesToRunBase() {
    final DeferredHtmlFragment? source = _source;
    if (source != null) {
      return source.resolvesToRunBase();
    }
    if (_leavesRunBase) {
      return false;
    }
    final ResolvedHtmlFragment? resolved = _resolved;
    if (resolved != null) {
      return resolved.tree?.endsAtRunBase ?? false;
    }
    if (literal.trim().isEmpty) {
      return false;
    }
    assert(() {
      _standaloneHtmlResolutions.current?.count++;
      return true;
    }());
    final HtmlTree? tree = _resolveHtmlTree(
      literal,
      options,
      trackLines: baseSpan != SourceSpan.zero,
      controlFree: controlFree,
      onlyAtRunBase: true,
    );
    if (tree == null) {
      _leavesRunBase = true;
      return false;
    }
    assert(() {
      _debugHtmlFragmentParseCount++;
      return true;
    }());
    _resolved = _convertHtmlLiteralTree(
      tree,
      literal,
      parentBlockId: parentBlockId,
      options: options,
      spans: _htmlLiteralSpans(
        literal,
        resolveHtml: true,
        baseSpan: baseSpan,
        literalMap: literalMap,
      ),
      controlFree: controlFree,
    );
    return true;
  }
}

/// Whether [literal] holds the start of an `h1` to `h6` start tag, without
/// regard to ASCII case: a literal that holds none resolves to no
/// [HeadingNode].
bool mayHoldHtmlHeading(String literal) {
  for (
    int at = literal.indexOf('<');
    at >= 0 && at + 2 < literal.length;
    at = literal.indexOf('<', at + 1)
  ) {
    final int level = literal.codeUnitAt(at + 2);
    if ((literal.codeUnitAt(at + 1) | 0x20) == 0x68 &&
        level >= 0x31 &&
        level <= 0x36) {
      return true;
    }
  }
  return false;
}

/// Whether a parse resolves every HTML block as it meets it, in place of
/// leaving a top-level block's fragment to its first reader. Read in debug
/// builds only.
@visibleForTesting
bool debugEagerHtmlBlockResolution = false;

/// Whether a parse under [options] leaves the fragment of a top-level HTML
/// block of [literal] to its first reader ([DeferredHtmlFragment]).
bool defersHtmlFragment(String literal, MarkdownOptions options) {
  bool eager = false;
  assert(() {
    eager = debugEagerHtmlBlockResolution;
    return true;
  }());
  return !eager && options.resolveHtml && !mayHoldHtmlHeading(literal);
}

final DebugCounterSlot<DebugStepCount> _standaloneHtmlResolutions =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of HTML block
/// literals read into a tree of their own under
/// [MarkdownOptions.resolveHtml] inside [action]. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countStandaloneHtmlResolutions<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _standaloneHtmlResolutions.run(counter, action);
  return (result, counter.count);
}

/// Package-internal: what the limits left out of [fragment] as a whole, in
/// drawing order, apart from what the fragment's own nodes report through
/// [MarkdownBlockNode.omissions].
///
/// A fragment's counted limits leave their counts on the tables and lists
/// they cut, so a fragment whose conversion ran to its end reports nothing,
/// and one whose conversion the block or inline budget stopped reports the
/// rest of the fragment as omitted ([ResolvedHtmlFragment.restOmitted]).
List<MarkdownOmission> omissionsOfFragment(ResolvedHtmlFragment fragment) =>
    fragment.restOmitted ? htmlBlockRestOmissions : const <MarkdownOmission>[];

/// Package-internal: whether the rest of [fragment]'s conversion goes after
/// its blocks.
///
/// It holds when a budget stopped the conversion ([omissionsOfFragment]) and
/// the fragment's last kept block does not carry that rest in its own
/// omissions, as it does under `MarkdownOptions.resolveHtml`; with no kept
/// block the rest always follows. It reads [fragment] alone, never
/// [HtmlBlockNode.omissions], which would resolve and keep the fragment.
bool htmlRestFollowsFragment(ResolvedHtmlFragment fragment) {
  if (omissionsOfFragment(fragment).isEmpty) {
    return false;
  }
  final List<MarkdownBlockNode> kept = fragment.blocks;
  return kept.isEmpty ||
      !(htmlInheritedContextOf(kept.last)?.restOmitted ?? false);
}

/// Follows a child-index [path] from [rootBlocks] (through
/// [childBlockListsOf]) to locate a bound [HeadingNode], or returns `null` if
/// the path does not resolve to one.
HeadingNode? resolveHeadingAtPath(
  List<MarkdownBlockNode> rootBlocks,
  List<int> path,
) {
  if (path.isEmpty) {
    return null;
  }
  final int firstIndex = path[0];
  if (firstIndex < 0 || firstIndex >= rootBlocks.length) {
    return null;
  }
  MarkdownBlockNode current = rootBlocks[firstIndex];
  for (int depth = 1; depth < path.length; depth++) {
    final int targetIndex = path[depth];
    if (targetIndex < 0) {
      return null;
    }
    int remaining = targetIndex;
    MarkdownBlockNode? next;
    for (final List<MarkdownBlockNode> list in childBlockListsOf(current)) {
      if (remaining < list.length) {
        next = list[remaining];
        break;
      }
      remaining -= list.length;
    }
    if (next == null) {
      return null;
    }
    current = next;
  }
  return current is HeadingNode ? current : null;
}

int _debugHtmlFragmentParseCount = 0;

/// Number of HTML block literals converted alone, by [parseHtmlBlockFragment]
/// or by [DeferredHtmlFragment.resolvesToRunBase], in assert-enabled builds
/// since the most recent [debugResetHtmlFragmentParseCount] call.
@visibleForTesting
int get debugHtmlFragmentParseCount => _debugHtmlFragmentParseCount;

/// Resets [debugHtmlFragmentParseCount] to `0`.
@visibleForTesting
void debugResetHtmlFragmentParseCount() {
  _debugHtmlFragmentParseCount = 0;
}

int _debugTransientHtmlFragmentParseCount = 0;

/// Number of transient HTML block fragment parses executed in assert-enabled
/// builds since the most recent [debugResetTransientHtmlFragmentParseCount]
/// call.
@visibleForTesting
int get debugTransientHtmlFragmentParseCount =>
    _debugTransientHtmlFragmentParseCount;

/// Resets [debugTransientHtmlFragmentParseCount] to `0`.
@visibleForTesting
void debugResetTransientHtmlFragmentParseCount() {
  _debugTransientHtmlFragmentParseCount = 0;
}

int _debugHtmlInlineTrimSteps = 0;

/// Number of inline nodes the trailing-space trim of resolved HTML inlines
/// copied, passed or put back in assert-enabled builds since the most recent
/// [debugResetHtmlInlineTrimSteps] call.
@visibleForTesting
int get debugHtmlInlineTrimSteps => _debugHtmlInlineTrimSteps;

/// Resets [debugHtmlInlineTrimSteps] to `0`.
@visibleForTesting
void debugResetHtmlInlineTrimSteps() {
  _debugHtmlInlineTrimSteps = 0;
}

@pragma('vm:prefer-inline')
void _countHtmlInlineTrimSteps([int delta = 1]) {
  assert(() {
    _debugHtmlInlineTrimSteps += delta;
    return true;
  }());
}

int _debugHtmlInlineListCopies = 0;
int _debugHtmlInlineWalkers = 0;
int _debugHtmlInlineDecodeLookups = 0;

/// Number of output lists the drawn-inline white-space pass of HTML inlines
/// allocated in assert-enabled builds since the most recent
/// [debugResetHtmlInlinePassCounts] call.
///
/// The pass allocates a list for a sibling list only once a node of it
/// changes; a list it keeps as built allocates none.
@visibleForTesting
int get debugHtmlInlineListCopies => _debugHtmlInlineListCopies;

/// Number of drawn-inline walkers the HTML converter created in
/// assert-enabled builds since the most recent
/// [debugResetHtmlInlinePassCounts] call: one per converter that normalizes
/// any inline list.
@visibleForTesting
int get debugHtmlInlineWalkers => _debugHtmlInlineWalkers;

/// Number of text nodes the drawn-inline white-space pass of HTML inlines
/// looked up in the converter's written-text map in assert-enabled builds
/// since the most recent [debugResetHtmlInlinePassCounts] call.
///
/// The pass looks a text up only while the map holds an entry, which only a
/// text holding a character reference adds.
@visibleForTesting
int get debugHtmlInlineDecodeLookups => _debugHtmlInlineDecodeLookups;

/// Resets [debugHtmlInlineListCopies], [debugHtmlInlineWalkers] and
/// [debugHtmlInlineDecodeLookups] to `0`.
@visibleForTesting
void debugResetHtmlInlinePassCounts() {
  _debugHtmlInlineListCopies = 0;
  _debugHtmlInlineWalkers = 0;
  _debugHtmlInlineDecodeLookups = 0;
}

@pragma('vm:prefer-inline')
void _countHtmlInlineListCopy() {
  assert(() {
    _debugHtmlInlineListCopies++;
    return true;
  }());
}

@pragma('vm:prefer-inline')
void _countHtmlInlineWalker() {
  assert(() {
    _debugHtmlInlineWalkers++;
    return true;
  }());
}

@pragma('vm:prefer-inline')
void _countHtmlInlineDecodeLookup() {
  assert(() {
    _debugHtmlInlineDecodeLookups++;
    return true;
  }());
}

int _debugHtmlConversionSteps = 0;

/// Number of nodes the HTML converter's block and inline walks stepped onto
/// in assert-enabled builds since the most recent
/// [debugResetHtmlConversionSteps] call.
@visibleForTesting
int get debugHtmlConversionSteps => _debugHtmlConversionSteps;

/// Resets [debugHtmlConversionSteps] to `0`.
@visibleForTesting
void debugResetHtmlConversionSteps() {
  _debugHtmlConversionSteps = 0;
}

@pragma('vm:prefer-inline')
void _countHtmlConversionStep() {
  assert(() {
    _debugHtmlConversionSteps++;
    return true;
  }());
}

/// Parses [rawHtml] in a single linear pass into a [ResolvedHtmlFragment]
/// scoped under [parentBlockId] and governed by [options].
///
/// [controlFree] says [rawHtml] comes from a document whose normalized
/// source has no control site ([firstGithubControlSite]), so its decoded
/// text and attribute values take no control replacement.
///
/// With a [baseSpan], [literalMap] is the map from positions of [rawHtml] to
/// source offsets, as `TextSourceMap.segs` relative to [baseSpan]'s start
/// offset: every span the converter computes from an offset in [rawHtml]
/// maps through it, and null maps each offset to [baseSpan]'s start plus
/// that offset.
ResolvedHtmlFragment parseHtmlBlockFragment(
  String rawHtml, {
  required String parentBlockId,
  MarkdownOptions options = const MarkdownOptions(),
  SourceSpan baseSpan = SourceSpan.zero,
  Int32List? literalMap,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = true,
  HeadingSlugBatch Function()? obtainSlugBatch,
  void Function()? onHeadingCreated,
  bool controlFree = false,
}) {
  assert(() {
    _debugHtmlFragmentParseCount++;
    return true;
  }());
  return _parseHtmlBlockFragmentBody(
    rawHtml,
    parentBlockId: parentBlockId,
    options: options,
    baseSpan: baseSpan,
    literalMap: literalMap,
    inheritedListAncestry: inheritedListAncestry,
    wrapsRootImages: wrapsRootImages,
    obtainSlugBatch: obtainSlugBatch,
    onHeadingCreated: onHeadingCreated,
    controlFree: controlFree,
  );
}

/// Package-internal transient HTML block fragment entry for
/// [resolveHtmlBlockFragmentTransient], counted in
/// [debugTransientHtmlFragmentParseCount] rather than
/// [debugHtmlFragmentParseCount].
///
/// [literalMap] maps positions of [rawHtml] to source offsets as for
/// [parseHtmlBlockFragment]: every span the converter computes from an
/// offset in [rawHtml] maps through it.
ResolvedHtmlFragment parseHtmlBlockFragmentTransient(
  String rawHtml, {
  required String parentBlockId,
  required MarkdownOptions options,
  required SourceSpan baseSpan,
  Int32List? literalMap,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = true,
}) {
  assert(() {
    _debugTransientHtmlFragmentParseCount++;
    return true;
  }());
  return _parseHtmlBlockFragmentBody(
    rawHtml,
    parentBlockId: parentBlockId,
    options: options,
    baseSpan: baseSpan,
    literalMap: literalMap,
    inheritedListAncestry: inheritedListAncestry,
    wrapsRootImages: wrapsRootImages,
  );
}

ResolvedHtmlFragment _parseHtmlBlockFragmentBody(
  String rawHtml, {
  required String parentBlockId,
  required MarkdownOptions options,
  required SourceSpan baseSpan,
  Int32List? literalMap,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = true,
  HeadingSlugBatch Function()? obtainSlugBatch,
  void Function()? onHeadingCreated,
  bool controlFree = false,
}) {
  final String trimmed = rawHtml.trim();
  if (trimmed.isEmpty) {
    return ResolvedHtmlFragment.empty;
  }
  final String parseSource = options.resolveHtml ? rawHtml : trimmed;
  final bool trackSpans = baseSpan != SourceSpan.zero;
  assert(() {
    if (options.resolveHtml) {
      _standaloneHtmlResolutions.current?.count++;
    }
    return true;
  }());
  // Under resolveHtml GitHub's pipeline builds and filters the tree; with it
  // off the legacy profile builds it, with no filter. Every node records its
  // literal offsets, and its lines when the fragment's spans are tracked.
  // The builder alone applies the HTML depth bounds: past them it skips
  // elements and keeps their content, so the tree holds every word.
  final HtmlTree tree = options.resolveHtml
      ? resolveHtmlTree(
          parseSource,
          options,
          trackLines: trackSpans,
          controlFree: controlFree,
          inheritedListAncestry: inheritedListAncestry,
          wrapsRootImages: wrapsRootImages,
        )
      : buildHtmlTree(
          parseSource,
          profile: HtmlTokenProfile.legacy,
          gfmTagFilter: false,
          facts: HtmlBuilderFacts.legacy,
          budgets: options.effectiveBudgets,
          surface: null,
          trackLines: trackSpans,
          controlFree: controlFree,
        );
  return _convertHtmlLiteralTree(
    tree,
    parseSource,
    parentBlockId: parentBlockId,
    options: options,
    spans: _htmlLiteralSpans(
      rawHtml,
      resolveHtml: options.resolveHtml,
      baseSpan: baseSpan,
      literalMap: literalMap,
    ),
    inheritedListAncestry: inheritedListAncestry,
    wrapsRootImages: wrapsRootImages,
    obtainSlugBatch: obtainSlugBatch,
    onHeadingCreated: onHeadingCreated,
    controlFree: controlFree,
  );
}

/// The spans of the tree nodes read from [rawHtml], a block's literal at
/// [baseSpan] that [literalMap] maps to the source, or null when [baseSpan]
/// is [SourceSpan.zero]. Under [resolveHtml] element offsets index
/// [rawHtml]; otherwise they index it trimmed.
_HtmlLiteralSpans? _htmlLiteralSpans(
  String rawHtml, {
  required bool resolveHtml,
  required SourceSpan baseSpan,
  required Int32List? literalMap,
}) {
  if (baseSpan == SourceSpan.zero) {
    return null;
  }
  if (resolveHtml) {
    final TextSourceMap map = TextSourceMap(baseSpan.startOffset, literalMap);
    // The line end the literal ends with stands for no source when it maps
    // to the unit after the block's span.
    final int end = baseSpan.endOffset;
    final bool addsLineEnd =
        rawHtml.endsWith('\n') && map.sourceEndOf(rawHtml.length) == end + 1;
    return _HtmlLiteralSpans(
      map,
      0,
      baseSpan.startLine,
      addedLineEnd: addsLineEnd ? end : null,
    );
  }
  // The trimmed literal starts [leadOffset] units into [rawHtml] and
  // [leadLines] lines below its first.
  final int leadOffset = rawHtml.length - rawHtml.trimLeft().length;
  int leadLines = 0;
  for (int i = 0; i < leadOffset; i++) {
    if (rawHtml.codeUnitAt(i) == 0x0A) {
      leadLines++;
    }
  }
  return _HtmlLiteralSpans(
    TextSourceMap(baseSpan.startOffset, literalMap),
    leadOffset,
    baseSpan.startLine + leadLines,
  );
}

/// The fragment [tree], read from [parseSource] alone, converts to, its
/// nodes at the source [spans] maps them to.
ResolvedHtmlFragment _convertHtmlLiteralTree(
  HtmlTree tree,
  String parseSource, {
  required String parentBlockId,
  required MarkdownOptions options,
  required _HtmlLiteralSpans? spans,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = true,
  HeadingSlugBatch Function()? obtainSlugBatch,
  void Function()? onHeadingCreated,
  required bool controlFree,
}) {
  if (tree.root.children.isNotEmpty) {
    final _HtmlAstBuilder builder = _HtmlAstBuilder(
      parentBlockId: parentBlockId,
      options: options,
      budgets: options.effectiveBudgets,
      literal: parseSource,
      names: tree.names,
      spans: spans,
      inheritedListAncestry: inheritedListAncestry,
      obtainSlugBatch: obtainSlugBatch,
      onHeadingCreated: onHeadingCreated,
      controlFree: controlFree,
    );
    final ResolvedHtmlFragment? converted = builder.convertRoot(
      tree.root,
      tree: options.resolveHtml ? tree : null,
      wrapsRootImages: wrapsRootImages,
    );
    if (converted != null) {
      return converted;
    }
  }
  // No content converted and nothing refused: a fragment of white space,
  // comments or removed elements.
  return options.resolveHtml
      ? ResolvedHtmlFragment(
          blocks: emptyFrozenBlockList,
          inheritedListAncestry: inheritedListAncestry,
          wrapsRootImages: wrapsRootImages,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
          tree: tree,
          restOmitted: false,
        )
      : ResolvedHtmlFragment.empty;
}

/// Whether [source] holds `&` from [start] to [end] (exclusive).
bool _holdsAmpersand(String source, int start, int end) {
  for (int i = start; i < end; i++) {
    if (source.codeUnitAt(i) == 0x26) {
      return true;
    }
  }
  return false;
}

/// The normalized source a fold reads at the offsets the nodes of its trees
/// index, ending with a line feed as an HTML block's literal does after a
/// last line that has none ([addedLineEnd]): the text from an offset on, its
/// window, which a fold that feeds the blocks from that offset on reads
/// alone; a read before the window takes the whole source once, from the
/// maker it was given.
final class FoldSource {
  /// The whole of [text].
  FoldSource(String text) : this._(text, 0, 1, null);

  /// The source from [offset] on, [text], whose first line is [line] (from
  /// 1); [whole] gives the whole source when a read needs what comes
  /// before [offset].
  FoldSource.window(
    String text, {
    required int offset,
    required int line,
    required String Function() whole,
  }) : this._(text, offset, line, whole);

  FoldSource._(String text, this._offset, this._line, this._whole)
    : _text = _endingWithLineFeed(text),
      addedLineEnd = text.endsWith('\n') ? null : _offset + text.length {
    assert(() {
      _foldSourceUnits.current?.count += _text.length;
      return true;
    }());
  }

  static String _endingWithLineFeed(String text) =>
      text.endsWith('\n') ? text : '$text\n';

  String _text;
  int _offset;
  int _line;
  final String Function()? _whole;

  /// The offset of each line start of [_text] past its first, built once
  /// the lines read have cost as many code units as building it does.
  List<int>? _lineStarts;

  /// Blocks of the source in document order: a line is counted from the
  /// start of the nearest one before it that holds text and starts a line,
  /// which is on the line its span names.
  List<MarkdownBlockNode>? anchors;

  /// The position in [_text] and the line of the last line read, from which
  /// a later one is counted.
  int _lastAt = -1;
  int _lastLine = 0;

  /// The code units counted since [_text] was last made.
  int _counted = 0;

  /// The offset just past the source and the line feed added to it.
  int get end => _offset + _text.length;

  /// The end of the source when it has no line feed of its own there: the
  /// one added to it stands for no source, and [end] is one past the text.
  final int? addedLineEnd;

  /// Makes the window the whole source, for a read before it.
  void _widen(int offset) {
    if (offset >= _offset) {
      return;
    }
    final String whole = _endingWithLineFeed(_whole!());
    assert(() {
      _foldSourceUnits.current?.count += whole.length;
      return true;
    }());
    _text = whole;
    _offset = 0;
    _line = 1;
    _lineStarts = null;
    _lastAt = -1;
    _counted = 0;
  }

  /// The source from [start] to [end].
  String substring(int start, int end) {
    _widen(start);
    return _text.substring(start - _offset, end - _offset);
  }

  /// The code unit at [index].
  int codeUnitAt(int index) {
    _widen(index);
    return _text.codeUnitAt(index - _offset);
  }

  /// Whether the source from [start] to [end] holds an `&`.
  bool holdsAmpersand(int start, int end) {
    _widen(start);
    return _holdsAmpersand(_text, start - _offset, end - _offset);
  }

  /// The source line, from 1, of [offset].
  ///
  /// The line is counted from the nearest place before [offset] whose line
  /// is known: the line read last, an anchor block's start, or the start
  /// of the text. Once the lines read have counted as many code units as
  /// the text holds, every line start is indexed and each later line is
  /// looked up.
  int lineOf(int offset) {
    _widen(offset);
    final String text = _text;
    final int at = offset - _offset;
    if (_lineStarts == null) {
      int from = 0;
      int line = _line;
      if (_lastAt >= 0 && _lastAt <= at) {
        from = _lastAt;
        line = _lastLine;
      }
      final MarkdownBlockNode? anchor = _anchorBefore(offset);
      if (anchor != null) {
        final int start = anchor.span.startOffset - _offset;
        if (start > from) {
          from = start;
          line = anchor.span.startLine;
        }
      }
      if (_counted + at - from <= text.length) {
        _counted += at - from;
        assert(() {
          _foldLineUnits.current?.count += at - from;
          return true;
        }());
        for (int i = from; i < at; i++) {
          if (text.codeUnitAt(i) == 0x0A) {
            line++;
          }
        }
        _lastAt = at;
        _lastLine = line;
        return line;
      }
    }
    final List<int> starts = _lineStarts ??= () {
      assert(() {
        _foldLineUnits.current?.count += text.length;
        return true;
      }());
      final List<int> out = <int>[0];
      for (int i = 0; i < text.length; i++) {
        if (text.codeUnitAt(i) == 0x0A) {
          out.add(i + 1);
        }
      }
      return out;
    }();
    int lo = 0;
    int hi = starts.length - 1;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= at) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return _line + lo;
  }

  /// An anchor block that starts a line at or before [offset] inside the
  /// text and holds text, found by bisection over the anchors' starts;
  /// `null` when none is found.
  MarkdownBlockNode? _anchorBefore(int offset) {
    final List<MarkdownBlockNode>? blocks = anchors;
    if (blocks == null) {
      return null;
    }
    MarkdownBlockNode? found;
    int lo = 0;
    int hi = blocks.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      final SourceSpan span = blocks[mid].span;
      if (span == SourceSpan.zero) {
        return found;
      }
      if (span.startOffset <= offset) {
        // A block whose span holds text and starts a line starts on the
        // line its span names; an empty span takes the line before.
        final int start = span.startOffset - _offset;
        if (start >= 0 &&
            span.endOffset > span.startOffset &&
            (start == 0 || _text.codeUnitAt(start - 1) == 0x0A)) {
          found = blocks[mid];
        }
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return found;
  }
}

final DebugCounterSlot<DebugStepCount> _foldSourceUnits =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _foldLineUnits =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of code
/// units the folds inside [action] read to find source lines
/// ([FoldSource.lineOf]): those counted from a known line to a line read,
/// and the whole text where its line starts were indexed. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countFoldLineUnits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldLineUnits.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of code
/// units of the source texts the folds inside [action] made: each window,
/// and the whole source where a read reached before one. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countFoldSourceUnits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldSourceUnits.run(counter, action);
  return (result, counter.count);
}

List<MarkdownBlockNode> _freezeBlocks(List<MarkdownBlockNode> list) =>
    list.isEmpty
    ? emptyFrozenBlockList
    : wrapFixedUnmodifiableList<MarkdownBlockNode>(list);

List<MarkdownInlineNode> _freezeInlines(List<MarkdownInlineNode> list) =>
    list.isEmpty
    ? emptyFrozenInlineList
    : wrapFixedUnmodifiableList<MarkdownInlineNode>(list);

List<TableCellNode> _freezeCells(List<TableCellNode> list) => list.isEmpty
    ? emptyFrozenTableCellList
    : wrapFixedUnmodifiableList<TableCellNode>(list);

List<List<TableCellNode>> _freezeRows(List<List<TableCellNode>> list) =>
    list.isEmpty
    ? emptyFrozenTableRowList
    : wrapFixedUnmodifiableList<List<TableCellNode>>(list);

final TableCellNode _emptyFrozenTableCell = createFrozenTableCellNode(
  children: emptyFrozenInlineList,
  alignment: TableAlignment.none,
  span: SourceSpan.zero,
);

enum _HtmlTokenKind { openTag, closeTag, text }

final class _HtmlToken {
  const _HtmlToken.open(this.name, this.attrs, {required this.selfClosing})
    : kind = _HtmlTokenKind.openTag,
      rawText = '';

  const _HtmlToken.close(this.name)
    : kind = _HtmlTokenKind.closeTag,
      attrs = const <String, String>{},
      selfClosing = false,
      rawText = '';

  const _HtmlToken.text(this.rawText)
    : kind = _HtmlTokenKind.text,
      name = '',
      attrs = const <String, String>{},
      selfClosing = false;

  final _HtmlTokenKind kind;
  final String name;
  final Map<String, String> attrs;
  final bool selfClosing;
  final String rawText;

  /// Source offsets and line deltas are carried only by [_SpannedHtmlToken],
  /// which the tokenizer emits when it tracks spans; every other token
  /// reports zero.
  int get startOffset => 0;
  int get endOffset => 0;
  int get startLineDelta => 0;
  int get endLineDelta => 0;

  /// The tag id of a tag whose name the element model ([_HtmlTag]) holds,
  /// read with the name, or -1: carried only by [_SpannedHtmlToken], which
  /// the tree builder reads.
  int get tagId => -1;

  /// Original Markdown inline text node (or list of nodes), or line break
  /// read as a line feed, represented by a text token fed from an open
  /// Markdown block, or `null` for raw HTML blocks.
  Object? get mdOrigin => null;
}

/// An [_HtmlToken] that records where it sits in the fragment source.
final class _SpannedHtmlToken extends _HtmlToken {
  const _SpannedHtmlToken.open(
    super.name,
    super.attrs, {
    required super.selfClosing,
    required this.startOffset,
    required this.endOffset,
    required this.startLineDelta,
    required this.endLineDelta,
    required this.tagId,
  }) : mdOrigin = null,
       super.open();

  const _SpannedHtmlToken.close(
    super.name, {
    required this.startOffset,
    required this.endOffset,
    required this.startLineDelta,
    required this.endLineDelta,
    required this.tagId,
  }) : mdOrigin = null,
       super.close();

  const _SpannedHtmlToken.text(
    super.rawText, {
    required this.startOffset,
    required this.endOffset,
    required this.startLineDelta,
    required this.endLineDelta,
    this.mdOrigin,
  }) : tagId = -1,
       super.text();

  @override
  final int startOffset;
  @override
  final int endOffset;
  @override
  final int startLineDelta;
  @override
  final int endLineDelta;
  @override
  final int tagId;
  @override
  final Object? mdOrigin;
}

_HtmlToken _htmlTextToken(
  String raw,
  bool trackSpans,
  int start,
  int end,
  int line,
  int endLine,
) => trackSpans
    ? _SpannedHtmlToken.text(
        raw,
        startOffset: start,
        endOffset: end,
        startLineDelta: line,
        endLineDelta: endLine,
      )
    : _HtmlToken.text(raw);

_HtmlToken _strayLessThanToken(bool trackSpans, int pos, int end, int line) =>
    trackSpans
    ? _SpannedHtmlToken.text(
        '<',
        startOffset: pos,
        endOffset: end,
        startLineDelta: line,
        endLineDelta: line,
      )
    : const _HtmlToken.text('<');

const Set<String> _dangerousVoidTags = <String>{
  'base',
  'embed',
  'input',
  'link',
  'meta',
};

const Set<String> _dangerousRawTextTags = <String>{
  'noembed',
  'noframes',
  'plaintext',
  'script',
  'style',
  'textarea',
  'title',
  'xmp',
};

const Set<String> _dangerousContainerTags = <String>{
  'applet',
  'button',
  'form',
  'iframe',
  'noscript',
  'object',
  'option',
  'select',
  'svg',
  'template',
};

/// HTML5's void elements, the data of [isVoidHtmlElement].
const Set<String> _voidHtmlTags = <String>{
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

bool _isDangerousContainerTag(String tag, {required bool resolveHtml}) =>
    _dangerousContainerTags.contains(tag) && !(resolveHtml && tag == 'svg');

/// Whether the token list drops the element [tag] with its content: the
/// tokenizer's step ([_HtmlTokenizer.step]) under the legacy profile, which
/// the per-block view builds its tree from with `resolveHtml` off.
///
/// The tree builder's html5 reading drops nothing: under `resolveHtml` a
/// dangerous element reaches the tree, where [sanitizeHtmlTree] or a
/// removing entry past a depth bound removes it.
bool _isDangerousTag(String tag, {required bool resolveHtml}) =>
    _dangerousVoidTags.contains(tag) ||
    _dangerousRawTextTags.contains(tag) ||
    _isDangerousContainerTag(tag, resolveHtml: resolveHtml);

bool _isAsciiAlpha(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

bool _isTagNameChar(int cu) =>
    _isAsciiAlpha(cu) || _isAsciiDigit(cu) || cu == 0x2D || cu == 0x3A;

/// Where the tag name whose second code unit is at [from] in [html] ends:
/// the first code unit at or after [from] that no tag name holds.
int _tagNameEnd(String html, int from) {
  int end = from;
  while (end < html.length && _isTagNameChar(html.codeUnitAt(end))) {
    end++;
  }
  return end;
}

/// The tag name from [start] to [end] of [html] as the tokenizer reads it,
/// HTML5's way: ASCII-lowercased, with U+0000 read as U+FFFD. A name of the
/// element model ([_HtmlTag]) is answered with that model's string,
/// compared in place, so reading it copies nothing.
String _tagNameOf(String html, int start, int end) {
  final String? shared = _sharedTagNameAt(html, start, end);
  if (shared != null) {
    return shared;
  }
  for (int k = start; k < end; k++) {
    final int cu = html.codeUnitAt(k);
    if (cu == 0 || cu >= 0x80) {
      return String.fromCharCodes(<int>[
        for (int j = start; j < end; j++)
          switch (html.codeUnitAt(j)) {
            final int c when c >= 0x41 && c <= 0x5A => c + 0x20,
            0x00 => 0xFFFD,
            final int c => c,
          },
      ]);
    }
  }
  // An ASCII name with no U+0000, which lowercasing folds only `A` to `Z`.
  return html.substring(start, end).toLowerCase();
}

/// The name of the element model ([_HtmlTag]) that the name from [start] to
/// [end] of [html] is without regard to ASCII case, or `null` when it is
/// none.
String? _sharedTagNameAt(String html, int start, int end) =>
    _knownHtmlTagAt(html, start, end)?.tagName;

/// The element of the element model ([_HtmlTag]) that the name from [start]
/// to [end] of [html] names without regard to ASCII case, or `null` when it
/// names none.
_HtmlTag? _knownHtmlTagAt(String html, int start, int end) {
  final int key = _sharedTagNameKey(html, start, end);
  return key < 0 ? null : _htmlTagsByKey[key];
}

/// The name from [start] to [end] of [html] as a number in base 37 whose
/// digits are its code units, an ASCII letter without regard to case coded
/// 1 to 26 and a digit 27 to 36; or -1 when the name is longer than
/// [_sharedTagNameMaxLength] or holds any other code unit, as no name of
/// the element model ([_HtmlTag]) does.
///
/// No digit is 0, so no two names share a number. The number is below
/// 37^10, under 2^53, and is reached by multiplying and adding alone, so a
/// JavaScript number holds each step exactly and the number is the same on
/// every platform.
int _sharedTagNameKey(String html, int start, int end) {
  if (end - start > _sharedTagNameMaxLength) {
    return -1;
  }
  int key = 0;
  for (int k = start; k < end; k++) {
    final int cu = html.codeUnitAt(k);
    final int code;
    if (cu >= 0x61 && cu <= 0x7A) {
      code = cu - 0x60;
    } else if (cu >= 0x41 && cu <= 0x5A) {
      code = cu - 0x40;
    } else if (cu >= 0x30 && cu <= 0x39) {
      code = cu - 0x30 + 27;
    } else {
      return -1;
    }
    key = key * 37 + code;
  }
  return key;
}

/// The facts the element model ([_HtmlTag]) declares for an element. Each
/// is one bit of [_HtmlTag.declared]; [_htmlTagFactsOf] answers the facts
/// the builder and the converter read, which these give.
///
/// [_p]: HTML5 phrasing content (an element HTML5 lets a paragraph hold,
/// `area`, `link` and `meta`, which it lets a paragraph hold in some
/// places, among them; `rb`, `rp`, `rt` and `rtc`, which only a `ruby`
/// holds, not), the obsolete inline elements with it. [_s]: HTML5's "special" category.
/// [_f]: HTML5's formatting elements, those the list of active formatting
/// elements holds. [_d]: a boundary of "has an element in scope", and so of
/// the list-item and button scopes. [_l]: a boundary of list-item scope
/// alone. [_b]: a boundary of button scope alone. [_t]: a boundary of table
/// scope. [_o]: an element select scope looks through (every other element
/// bounds it). [_e]: an element "generate implied end tags" pops. [_lf]: a
/// leaf block, which holds only phrasing content (`p`, `h1` to `h6`,
/// `pre`). [_r1], [_r2] and [_r3]: the content room, the levels an element
/// needs below itself before it holds flow content: 3 for `table` (row
/// group, row, cell), 2 for a row group and for `dl` (a `div` group, then
/// `dt` or `dd`), 1 for `tr`, `ul`, `ol`, `menu` and `details` (for its
/// summary), and 0 for every other element.
const int _p = 1 << 0;
const int _s = 1 << 1;
const int _f = 1 << 2;
const int _d = 1 << 3;
const int _l = 1 << 4;
const int _b = 1 << 5;
const int _t = 1 << 6;
const int _o = 1 << 7;
const int _e = 1 << 8;
const int _lf = 1 << 9;
const int _r1 = 1 << 10;
const int _r2 = 1 << 11;
const int _r3 = _r1 | _r2;

/// An element's facts as [_htmlTagFactsOf] answers them, one bit each.
///
/// [_phrasingFact], [_specialFact] and [_formattingFact] are [_p], [_s] and
/// [_f]. [_voidFact] is HTML5's void elements, read from [_voidHtmlTags].
/// [_defaultScopeFact], [_listItemScopeFact], [_buttonScopeFact],
/// [_tableScopeFact] and [_selectScopeFact] say the element bounds that
/// scope of "has an element in scope". [_impliedEndFact] is [_e].
/// [_leafBlockFact] is [_lf]. The two bits from [_contentRoomShift] hold the
/// content room [_r1], [_r2] and [_r3] declare, which [_contentRoomOf]
/// reads. [_gfmFilteredFact] says the name is one of [gfmTagFilterNames],
/// which the tokenizer reads in place of a test of the name's letters.
const int _phrasingFact = 1 << 0;
const int _specialFact = 1 << 1;
const int _formattingFact = 1 << 2;
const int _voidFact = 1 << 3;
const int _defaultScopeFact = 1 << 4;
const int _listItemScopeFact = 1 << 5;
const int _buttonScopeFact = 1 << 6;
const int _tableScopeFact = 1 << 7;
const int _selectScopeFact = 1 << 8;
const int _impliedEndFact = 1 << 9;
const int _leafBlockFact = 1 << 10;
const int _contentRoomShift = 11;
const int _gfmFilteredFact = 1 << 13;

/// The element model: every HTML element name the library knows, each
/// interned to its [index] as its tag id, with the facts HTML5 gives it.
///
/// This is the one table of tag facts: the tokenizer answers a known name
/// with its [tagName] without a copy, and the tree builder dispatches on it
/// and reads [_htmlTagFactsOf]. A name it does not hold gets an id above
/// [_HtmlTag.values] from the tree's own [HtmlTagNames], and is phrasing
/// content, as HTML5 treats an unknown element.
enum _HtmlTag {
  a('a', _p | _f),
  abbr('abbr', _p),
  acronym('acronym', _p),
  address('address', _s),
  applet('applet', _p | _s | _d),
  area('area', _p | _s),
  article('article', _s),
  aside('aside', _s),
  audio('audio', _p),
  b('b', _p | _f),
  base('base', _s),
  basefont('basefont', _s),
  bdi('bdi', _p),
  bdo('bdo', _p),
  bgsound('bgsound', _s),
  big('big', _p | _f),
  blink('blink', _p),
  blockquote('blockquote', _s),
  body('body', _s),
  br('br', _p | _s),
  button('button', _p | _s | _b),
  canvas('canvas', _p),
  caption('caption', _s | _d),
  center('center', _s),
  cite('cite', _p),
  code('code', _p | _f),
  col('col', _s),
  colgroup('colgroup', _s),
  data('data', _p),
  datalist('datalist', _p),
  dd('dd', _s | _e),
  del('del', _p),
  details('details', _s | _r1),
  dfn('dfn', _p),
  dialog('dialog', 0),
  dir('dir', _s),
  div('div', _s),
  dl('dl', _s | _r2),
  dt('dt', _s | _e),
  em('em', _p | _f),
  embed('embed', _p | _s),
  fieldset('fieldset', _s),
  figcaption('figcaption', _s),
  figure('figure', _s),
  font('font', _p | _f),
  footer('footer', _s),
  form('form', _s),
  frame('frame', _s),
  frameset('frameset', _s),
  h1('h1', _s | _lf),
  h2('h2', _s | _lf),
  h3('h3', _s | _lf),
  h4('h4', _s | _lf),
  h5('h5', _s | _lf),
  h6('h6', _s | _lf),
  head('head', _s),
  header('header', _s),
  hgroup('hgroup', _s),
  hr('hr', _s),
  html('html', _s | _d | _t),
  i('i', _p | _f),
  iframe('iframe', _p | _s),
  image('image', _p),
  img('img', _p | _s),
  input('input', _p | _s),
  ins('ins', _p),
  isindex('isindex', _p),
  kbd('kbd', _p),
  keygen('keygen', _p | _s),
  label('label', _p),
  legend('legend', 0),
  li('li', _s | _e),
  link('link', _p | _s),
  listing('listing', _s),
  main('main', _s),
  map('map', _p),
  mark('mark', _p),
  marquee('marquee', _s | _d),
  math('math', _p),
  menu('menu', _s | _r1),
  meta('meta', _p | _s),
  meter('meter', _p),
  nav('nav', _s),
  nobr('nobr', _p | _f),
  noembed('noembed', _s),
  noframes('noframes', _s),
  noscript('noscript', _p | _s),
  object('object', _p | _s | _d),
  ol('ol', _s | _l | _r1),
  optgroup('optgroup', _o | _e),
  option('option', _o | _e),
  output('output', _p),
  p('p', _s | _e | _lf),
  param('param', _s),
  picture('picture', _p),
  plaintext('plaintext', _s),
  pre('pre', _s | _lf),
  progress('progress', _p),
  q('q', _p),
  rb('rb', _e),
  rp('rp', _e),
  rt('rt', _e),
  rtc('rtc', _e),
  ruby('ruby', _p),
  s('s', _p | _f),
  samp('samp', _p),
  script('script', _p | _s),
  search('search', _s),
  section('section', _s),
  select('select', _p | _s),
  slot('slot', _p),
  small('small', _p | _f),
  source('source', _s),
  spacer('spacer', _p),
  span('span', _p),
  strike('strike', _p | _f),
  strong('strong', _p | _f),
  style('style', _s),
  sub('sub', _p),
  summary('summary', _s),
  sup('sup', _p),
  svg('svg', _p),
  table('table', _s | _d | _t | _r3),
  tbody('tbody', _s | _r2),
  td('td', _s | _d),
  template('template', _p | _s | _d | _t),
  textarea('textarea', _p | _s),
  tfoot('tfoot', _s | _r2),
  th('th', _s | _d),
  thead('thead', _s | _r2),
  time('time', _p),
  title('title', _s),
  tr('tr', _s | _r1),
  track('track', _s),
  tt('tt', _p | _f),
  u('u', _p | _f),
  ul('ul', _s | _l | _r1),
  varElement('var', _p),
  video('video', _p),
  wbr('wbr', _p | _s),
  xmp('xmp', _s);

  const _HtmlTag(this.tagName, this.declared);

  /// The element's name, lowercase.
  final String tagName;

  /// The facts the table declares for the element, as [_p] and its
  /// siblings.
  final int declared;
}

/// The length of the longest name of the element model ([_HtmlTag]).
const int _sharedTagNameMaxLength = 10;

/// The element model's elements ([_HtmlTag]) by [_sharedTagNameKey].
final Map<int, _HtmlTag> _htmlTagsByKey = () {
  final Map<int, _HtmlTag> byKey = <int, _HtmlTag>{};
  for (final _HtmlTag tag in _HtmlTag.values) {
    final String name = tag.tagName;
    final _HtmlTag shared = byKey[_sharedTagNameKey(name, 0, name.length)] ??=
        tag;
    assert(identical(shared, tag), '$name shares a key with ${shared.tagName}');
  }
  return byKey;
}();

/// The facts of each element of the element model, by tag id, as
/// [_htmlTagFactsOf] answers them.
final List<int> _htmlTagFactTable = List<int>.unmodifiable(<int>[
  for (final _HtmlTag tag in _HtmlTag.values) _factsOfDeclared(tag),
]);

/// The facts [_htmlTagFactsOf] answers for an element of the element model
/// whose declared facts are [_HtmlTag.declared].
int _factsOfDeclared(_HtmlTag tag) {
  final int declared = tag.declared;
  int facts = declared & (_p | _s | _f);
  if (_voidHtmlTags.contains(tag.tagName)) {
    facts |= _voidFact;
  }
  if (declared & _d != 0) {
    facts |= _defaultScopeFact | _listItemScopeFact | _buttonScopeFact;
  }
  if (declared & _l != 0) {
    facts |= _listItemScopeFact;
  }
  if (declared & _b != 0) {
    facts |= _buttonScopeFact;
  }
  if (declared & _t != 0) {
    facts |= _tableScopeFact;
  }
  if (declared & _o == 0) {
    facts |= _selectScopeFact;
  }
  if (declared & _e != 0) {
    facts |= _impliedEndFact;
  }
  if (declared & _lf != 0) {
    facts |= _leafBlockFact;
  }
  if (gfmTagFilterNames.contains(tag.tagName)) {
    facts |= _gfmFilteredFact;
  }
  return facts | ((declared & _r3) ~/ _r1) << _contentRoomShift;
}

/// The facts of an element whose name the element model does not hold: it
/// is phrasing content, as HTML5 treats an unknown element, and bounds
/// select scope, as every element but `optgroup` and `option` does.
const int _unknownTagFacts = _phrasingFact | _selectScopeFact;

/// The facts of the HTML element whose tag id is [tagId], one bit each
/// ([_phrasingFact] and its siblings).
int _htmlTagFactsOf(int tagId) => tagId < _htmlTagFactTable.length
    ? _htmlTagFactTable[tagId]
    : _unknownTagFacts;

/// The content room of the HTML element whose tag id is [tagId]: the levels
/// it needs below itself before it holds flow content ([_r1] and its
/// siblings), 0 for an element the element model does not hold.
int _contentRoomOf(int tagId) =>
    (_htmlTagFactsOf(tagId) >> _contentRoomShift) & 3;

/// The tag id the element model gives the element named [lowerName], a
/// lowercase name it holds: the id every tree gives that element.
int htmlModelTagIdOf(String lowerName) =>
    _knownHtmlTagAt(lowerName, 0, lowerName.length)!.index;

/// Whether the element model holds [lowerName], a lowercase name, as
/// phrasing content ([_phrasingFact]).
bool isHtmlModelPhrasingTag(String lowerName) {
  final _HtmlTag? tag = _knownHtmlTagAt(lowerName, 0, lowerName.length);
  return tag != null && _htmlTagFactsOf(tag.index) & _phrasingFact != 0;
}

/// The tag ids of the element model's elements whose facts include [fact].
List<int> _modelTagIdsWith(int fact) => List<int>.unmodifiable(<int>[
  for (final _HtmlTag tag in _HtmlTag.values)
    if (_htmlTagFactsOf(tag.index) & fact != 0) tag.index,
]);

/// The element model's facts as [_htmlTagFactsOf] answers them, each named
/// with the names of the elements that have it: `phrasing`, `special`,
/// `formatting`, `void`, `impliedEnd`, and the boundaries of `scope`,
/// `listItemScope`, `buttonScope`, `tableScope` and `selectScope`, which
/// tests hold against HTML5's lists, and `gfmFiltered`, which they hold
/// against [gfmTagFilterNames].
///
/// `select` is not among the `scope`, `listItemScope` and `buttonScope`
/// boundaries: whether it bounds them depends on how a `select` parses,
/// which is a builder fact ([HtmlBuilderFacts.selectInsertionModes]).
@visibleForTesting
Map<String, Set<String>> debugHtmlElementModelFacts() {
  const Map<String, int> facts = <String, int>{
    'phrasing': _phrasingFact,
    'special': _specialFact,
    'formatting': _formattingFact,
    'void': _voidFact,
    'impliedEnd': _impliedEndFact,
    'scope': _defaultScopeFact,
    'listItemScope': _listItemScopeFact,
    'buttonScope': _buttonScopeFact,
    'tableScope': _tableScopeFact,
    'selectScope': _selectScopeFact,
    'gfmFiltered': _gfmFilteredFact,
  };
  return <String, Set<String>>{
    for (final MapEntry<String, int> fact in facts.entries)
      fact.key: <String>{
        for (final _HtmlTag tag in _HtmlTag.values)
          if (_htmlTagFactsOf(tag.index) & fact.value != 0) tag.tagName,
      },
  };
}

bool _matchesAsciiIgnoreCase(String input, int offset, String lowerTarget) {
  final int targetLen = lowerTarget.length;
  if (offset < 0 || offset + targetLen > input.length) {
    return false;
  }
  for (int i = 0; i < targetLen; i++) {
    int cu = input.codeUnitAt(offset + i);
    if (cu >= 0x41 && cu <= 0x5A) {
      cu += 0x20;
    }
    if (cu != lowerTarget.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

int _countNewlinesInRange(String input, int start, int end) {
  int count = 0;
  for (int i = start; i < end; i++) {
    if (input.codeUnitAt(i) == 0x0A) {
      count++;
    }
  }
  return count;
}

List<_HtmlToken> _tokenizeHtml(
  String html, {
  bool resolveHtml = false,
  bool gfmTagFilter = false,
  bool trackSpans = false,
  bool controlFree = false,
}) {
  final _HtmlTokenizer tokenizer = _HtmlTokenizer(
    html,
    resolveHtml: resolveHtml,
    gfmTagFilter: gfmTagFilter,
    trackSpans: trackSpans,
    controlFree: controlFree,
  );
  int pos = 0;
  while (pos < html.length) {
    pos = tokenizer.step(pos);
  }
  return tokenizer.tokens;
}

/// Tokenization profile for raw HTML text, tags, and attributes.
enum HtmlTokenProfile {
  /// HTML5 tokenization rules, selected when `resolveHtml` is enabled:
  /// CDATA sections and processing instructions are bogus comments that end
  /// at their first `>`, and `/>` on an element that is not void is ignored.
  html5,

  /// Per-block legacy tokenization rules, selected when `resolveHtml` is
  /// disabled: CDATA sections end at `]]>`, processing instructions at `?>`,
  /// and `/>` makes any element empty.
  legacy,
}

/// Returns the [HtmlTokenProfile] for [o], determined by
/// [MarkdownOptions.resolveHtml] alone.
HtmlTokenProfile htmlTokenProfileOf(MarkdownOptions o) =>
    htmlTokenProfileFor(resolveHtml: o.resolveHtml);

/// Returns the [HtmlTokenProfile] for a document parsed with
/// `MarkdownOptions.resolveHtml` set to [resolveHtml]: [HtmlTokenProfile.html5]
/// when it is `true`, [HtmlTokenProfile.legacy] otherwise.
HtmlTokenProfile htmlTokenProfileFor({required bool resolveHtml}) =>
    resolveHtml ? HtmlTokenProfile.html5 : HtmlTokenProfile.legacy;

/// Whether [name], an ASCII-lowercased tag name, names one of HTML5's void
/// elements, which hold no content and take no end tag.
bool isVoidHtmlElement(String name) => _voidHtmlTags.contains(name);

/// Whether a start tag named [name], ASCII-lowercased, and ending with `/>`
/// as written when [selfClosingSlash], opens an element that holds nothing
/// under [profile].
///
/// This is the one rule for an element that holds nothing. A void element
/// holds nothing under both profiles. Under [HtmlTokenProfile.legacy] a tag
/// written with `/>` holds nothing as well; under [HtmlTokenProfile.html5]
/// the `/>` of an element that is not void is ignored, as HTML5 reads it, so
/// `<kbd/>y z` opens a `kbd` that holds `y z`.
bool opensEmptyElement(
  String name,
  bool selfClosingSlash,
  HtmlTokenProfile profile,
) =>
    isVoidHtmlElement(name) ||
    (selfClosingSlash && profile == HtmlTokenProfile.legacy);

/// One attribute of a tag [readHtmlTag] reads.
@immutable
final class HtmlAttribute {
  /// Creates the attribute [name] with [value].
  const HtmlAttribute(this.name, this.value, {this.hasValue = true});

  /// The attribute's name, ASCII-lowercased as a tag reader reads it; on
  /// an SVG or MathML element of an [HtmlTree], in the case HTML5's
  /// attribute adjustments give it (`viewBox`).
  final String name;

  /// The attribute's value with its character references decoded by the
  /// tag's profile, or `''` when the attribute is written with no `=`.
  final String value;

  /// Whether the attribute is written with `=` and a value, which may be
  /// empty (`title=""`), rather than as a bare name (`open`).
  final bool hasValue;

  @override
  bool operator ==(Object other) =>
      other is HtmlAttribute &&
      other.name == name &&
      other.value == value &&
      other.hasValue == hasValue;

  @override
  int get hashCode => Object.hash(name, value, hasValue);

  @override
  String toString() => hasValue
      ? 'HtmlAttribute($name, $value)'
      : 'HtmlAttribute($name, hasValue: false)';
}

/// A start or end tag as [readHtmlTag] reads it.
@immutable
final class HtmlTagRead {
  /// Creates a tag read.
  const HtmlTagRead({
    required this.name,
    required this.isEnd,
    required this.attributes,
    required this.selfClosingSlash,
    required this.end,
  });

  /// The tag's name, ASCII-lowercased.
  final String name;

  /// Whether the tag is an end tag (`</name>`).
  final bool isEnd;

  /// The start tag's attributes in source order, keeping the first of a
  /// repeated name; empty for an end tag. The list cannot be modified.
  final List<HtmlAttribute> attributes;

  /// Whether the start tag ends with `/>` as written. Whether that makes
  /// the element empty is the profile's rule, [opensEmptyElement].
  final bool selfClosingSlash;

  /// The offset just past the tag's `>`.
  final int end;
}

/// Reads the start or end tag whose `<` is at [offset] in [source] under
/// [profile], or returns `null` when no tag starts there or the tag has no
/// closing `>`.
///
/// This is the reference reading of a whole tag, as a record: the library
/// reads every tag through an [HtmlTagCursor], the one tag reader, which
/// this function reads through as well, and the tests hold each of the
/// library's readers against what it answers. A start tag is `<` and an
/// ASCII letter, its name runs over ASCII letters, digits, `-` and `:` and
/// is followed by white space, `/`, `>` or the end of [source]; its
/// attributes are read with double-quoted, single-quoted
/// and unquoted values, a `/` that does not end the tag is skipped, and the
/// values are decoded by [decodeRawHtmlText] under [profile]. An end tag
/// is `</` and an ASCII letter; under [HtmlTokenProfile.html5] what follows
/// its name is read as a start tag's attributes are, so a quoted `>` does not
/// end it, and under [HtmlTokenProfile.legacy] it ends at the first `>` after
/// its name. [HtmlTagCursor.start] answers whether a tag starts at an
/// offset whatever its end.
HtmlTagRead? readHtmlTag(String source, int offset, HtmlTokenProfile profile) {
  final HtmlTagCursor tag = HtmlTagCursor(profile);
  if (!tag.start(source, offset)) {
    return null;
  }
  if (tag.isEnd) {
    final int end = tag.end;
    if (end < 0) {
      return null;
    }
    return HtmlTagRead(
      name: tag.name,
      isEnd: true,
      attributes: const <HtmlAttribute>[],
      selfClosingSlash: false,
      end: end,
    );
  }
  final HtmlAttributeBuffer attributes = HtmlAttributeBuffer();
  tag.readAttributes(attributes);
  final int end = tag.end;
  if (end < 0) {
    return null;
  }
  return HtmlTagRead(
    name: tag.name,
    isEnd: false,
    attributes: attributes.isEmpty
        ? const <HtmlAttribute>[]
        : List<HtmlAttribute>.unmodifiable(attributes.toList()),
    selfClosingSlash: tag.selfClosingSlash,
    end: end,
  );
}

/// Reads one start or end tag in place, an attribute at a time, copying a
/// name or decoding a value only when asked to.
///
/// This is the one reading of a tag's name, attributes, slash and end, the
/// reading [readHtmlTag] describes; [readHtmlTag] reads its tags through a
/// cursor and copies what it reads. [start] places the cursor on the tag
/// whose `<` is at an offset. Each [moveNextAttribute] then reads the next
/// attribute of a start tag and answers `true`, or answers `false` once the
/// tag ends; while it answers `true`, [attributeNameIs], [attributeName],
/// [attributeHasValue] and [attributeValue] answer for the attribute it
/// read, and [readAttributes] reads the rest of them into a buffer, keeping
/// those a filter keeps. Once the tag ends, [end] is the offset just past
/// its `>`, or -1 when it has none, and [selfClosingSlash] says whether it
/// ends with `/>` as written. An end tag has no attributes: [start] reads it to its end.
/// One cursor reads any number of tags under its [profile], one after
/// another.
final class HtmlTagCursor {
  /// Creates a cursor placed on no tag, reading tags under [profile].
  HtmlTagCursor(this.profile);

  /// The profile the cursor reads and decodes tags under.
  final HtmlTokenProfile profile;

  /// Whether the tags read come from a document whose normalized source has
  /// no control site ([firstGithubControlSite]), so [attributeValue] decodes
  /// a value with no control replacement to run ([decodeRawHtmlText]). The
  /// cursor's owner sets it for each document it reads.
  bool controlFree = false;

  String _html = '';
  _HtmlScanIndex? _index;

  /// Lets go of the source the cursor last read, and its search index.
  void forgetSource() {
    _html = '';
    _index = null;
    _name = null;
    _reading = false;
  }

  /// Where the reading of the tag goes on, while [_reading].
  int _pos = 0;

  /// Whether the tag has attributes or an end left to read.
  bool _reading = false;
  int _nameStart = 0;
  int _nameEnd = 0;

  /// The tag's [name] once it is read, until the cursor is placed again.
  String? _name;
  bool _isEnd = false;
  int _attrStart = 0;
  int _attrEnd = 0;

  /// Where the value of the attribute read begins, or -1 when it has no
  /// value to decode.
  int _valueStart = -1;
  int _valueEnd = -1;
  bool _hasValue = false;
  int _end = -1;
  bool _selfClosingSlash = false;

  /// Places the cursor on the start or end tag whose `<` is at [offset] in
  /// [source] and answers whether a tag starts there, whether or not it has
  /// a closing `>`.
  bool start(String source, int offset) {
    final int nameEnd = _htmlTagNameEndAt(source, offset);
    if (nameEnd < 0) {
      _reading = false;
      return false;
    }
    final bool isEnd = source.codeUnitAt(offset + 1) == 0x2F;
    if (isEnd) {
      _end = _endTagEnd(source, nameEnd, null);
      _selfClosingSlash = false;
      _reading = false;
    } else if (nameEnd < source.length && source.codeUnitAt(nameEnd) == 0x3E) {
      // A `>` right after the name ends a start tag with no attributes.
      _end = nameEnd + 1;
      _selfClosingSlash = false;
      _reading = false;
    } else {
      _beginTail(source, nameEnd, null);
    }
    _html = source;
    _isEnd = isEnd;
    _nameStart = offset + (isEnd ? 2 : 1);
    _nameEnd = nameEnd;
    _name = null;
    return true;
  }

  /// Whether the tag is an end tag (`</name>`).
  bool get isEnd => _isEnd;

  /// The tag's name, ASCII-lowercased.
  String get name => _name ??= _tagNameOf(_html, _nameStart, _nameEnd);

  /// Whether the tag's name is [lowerName], a lowercase name, without regard
  /// to ASCII case.
  bool nameIs(String lowerName) =>
      _nameEnd - _nameStart == lowerName.length &&
      _matchesAsciiIgnoreCase(_html, _nameStart, lowerName);

  /// The offset just past the tag's `>`, or -1 when it has none, once the
  /// tag is read to its end.
  int get end => _end;

  /// Whether the start tag ends with `/>` as written, once it is read to its
  /// end. Whether that makes the element empty is the profile's rule,
  /// [opensEmptyElement].
  bool get selfClosingSlash => _selfClosingSlash;

  /// Whether the name of the attribute read is [lowerName] as
  /// [attributeName] reads it, compared in place.
  bool attributeNameIs(String lowerName) {
    final String html = _html;
    final int start = _attrStart;
    final int length = _attrEnd - start;
    final int targetLength = lowerName.length;
    for (int k = 0; k < length; k++) {
      int cu = html.codeUnitAt(start + k);
      if (cu >= 0x80) {
        // Lowercasing beyond ASCII can change a name's length.
        return attributeName == lowerName;
      }
      if (k >= targetLength) {
        return false;
      }
      if (cu >= 0x41 && cu <= 0x5A) {
        cu += 0x20;
      }
      if (cu != lowerName.codeUnitAt(k)) {
        return false;
      }
    }
    return length == targetLength;
  }

  /// The name of the attribute read, lowercased.
  String get attributeName =>
      _html.substring(_attrStart, _attrEnd).toLowerCase();

  /// Whether the attribute read is written with `=` and a value, which may
  /// be empty, rather than as a bare name.
  bool get attributeHasValue => _hasValue;

  /// The value of the attribute read with its character references decoded
  /// under [profile], or `''` when it is written with no value.
  String get attributeValue => _valueStart < 0
      ? ''
      : decodeRawHtmlText(
          _html.substring(_valueStart, _valueEnd),
          profile,
          attribute: true,
          controlFree: controlFree,
        );

  /// Reads the rest of the tag unread and answers [end].
  int skipToEnd() {
    while (moveNextAttribute()) {}
    return _end;
  }

  /// Reads the next attribute of the tag and answers `true`, or answers
  /// `false` when the tag has ended or has no `>`.
  ///
  /// An attribute name runs to white space, `=`, `>` or `/`; a value is
  /// double-quoted, single-quoted or unquoted, an unquoted one running to
  /// white space or `>`; a `/` that does not end the tag is skipped.
  bool moveNextAttribute() {
    if (!_reading) {
      return false;
    }
    final String html = _html;
    final int len = html.length;
    int i = _pos;
    while (i < len) {
      while (i < len && isHtmlAsciiWhitespace(html.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) {
        break;
      }
      final int cu = html.codeUnitAt(i);
      if (cu == 0x3E) {
        return _finish(i + 1, selfClosingSlash: false);
      }
      if (cu == 0x2F) {
        if (i + 1 < len && html.codeUnitAt(i + 1) == 0x3E) {
          return _finish(i + 2, selfClosingSlash: true);
        }
        i++;
        continue;
      }
      final int attrStart = i;
      while (i < len) {
        final int c = html.codeUnitAt(i);
        if (isHtmlAsciiWhitespace(c) || c == 0x3D || c == 0x3E || c == 0x2F) {
          break;
        }
        i++;
      }
      if (i == attrStart) {
        i++;
        continue;
      }
      _attrStart = attrStart;
      _attrEnd = i;
      while (i < len && isHtmlAsciiWhitespace(html.codeUnitAt(i))) {
        i++;
      }
      int valueStart = -1;
      int valueEnd = -1;
      bool hasValue = false;
      if (i < len && html.codeUnitAt(i) == 0x3D) {
        hasValue = true;
        i++;
        while (i < len && isHtmlAsciiWhitespace(html.codeUnitAt(i))) {
          i++;
        }
        if (i < len) {
          final int q = html.codeUnitAt(i);
          if (q == 0x22 || q == 0x27) {
            i++;
            valueStart = i;
            final _HtmlScanIndex? index = _index;
            if (index != null) {
              i = index.find(q == 0x22 ? '"' : "'", i);
              if (i == -1) {
                // The value, and the tag with it, has no end.
                return _finish(-1, selfClosingSlash: false);
              }
            } else {
              while (i < len && html.codeUnitAt(i) != q) {
                i++;
              }
            }
            valueEnd = i;
            if (i < len && html.codeUnitAt(i) == q) {
              i++;
            }
          } else {
            valueStart = i;
            while (i < len) {
              final int c = html.codeUnitAt(i);
              if (isHtmlAsciiWhitespace(c) || c == 0x3E) {
                break;
              }
              i++;
            }
            valueEnd = i;
          }
        }
      }
      _valueStart = valueStart;
      _valueEnd = valueEnd;
      _hasValue = hasValue;
      _pos = i;
      return true;
    }
    return _finish(-1, selfClosingSlash: false);
  }

  /// Ends the reading of the tag at [end] and answers `false`, as
  /// [moveNextAttribute] does once the tag ends.
  bool _finish(int end, {required bool selfClosingSlash}) {
    _end = end;
    _selfClosingSlash = selfClosingSlash;
    _reading = false;
    return false;
  }

  /// Places the cursor on the attributes of the start tag whose name ends at
  /// [nameEnd] in [html]. [index], when given, answers the searches that can
  /// read on to the end of [html].
  void _beginTail(String html, int nameEnd, _HtmlScanIndex? index) {
    _html = html;
    _index = index;
    _name = null;
    _end = -1;
    _selfClosingSlash = false;
    _reading = true;
    // With no `>` ahead the tag has no end.
    _pos = index?.endIfAbsent('>', nameEnd) ?? nameEnd;
  }

  /// The offset just past the `>` of the end tag whose name ends at
  /// [nameEnd] in [html], or -1 when it has none, as [profile] reads it (see
  /// [readHtmlTag]). [index], when given, answers the searches.
  int _endTagEnd(String html, int nameEnd, _HtmlScanIndex? index) {
    // A `>` right after the name ends the tag under both profiles.
    if (nameEnd < html.length && html.codeUnitAt(nameEnd) == 0x3E) {
      return nameEnd + 1;
    }
    if (profile == HtmlTokenProfile.html5) {
      // HTML5 reads an end tag's attributes as it reads a start tag's, and
      // then drops them.
      _beginTail(html, nameEnd, index);
      return skipToEnd();
    }
    final int gt = index?.indexOf('>', nameEnd) ?? html.indexOf('>', nameEnd);
    return gt == -1 ? -1 : gt + 1;
  }

  /// Reads the rest of the start tag's attributes into [into], which it
  /// clears first when it is a buffer, and reads the tag to its end.
  ///
  /// This is the one rule for which attributes of a tag are kept: each
  /// attribute [keep] keeps on the tag's [name], or every attribute when
  /// [keep] is `null`, the first of each name, in source order, its name
  /// lowercased and its value decoded under [profile] (`''` with no `=`).
  /// An attribute it does not keep, a repeated name among them, is read past
  /// with its value undecoded.
  void readAttributes(
    HtmlAttributeSink into, [
    bool Function(String tagName, String attributeName)? keep,
  ]) {
    into._clear();
    final String? tagName = keep == null ? null : name;
    while (moveNextAttribute()) {
      final String attributeName = this.attributeName;
      if ((tagName != null && !keep!(tagName, attributeName)) ||
          into._holds(attributeName)) {
        continue;
      }
      into._add(attributeName, attributeValue, _hasValue);
    }
  }
}

/// Where [HtmlTagCursor.readAttributes] puts the attributes it keeps of one
/// start tag: an [HtmlAttributeBuffer], or a map of names to values.
sealed class HtmlAttributeSink {
  /// Empties the sink before a reading.
  void _clear();

  /// Whether an attribute named [name] is kept.
  bool _holds(String name);

  /// Keeps the attribute [name] with [value], written with a value when
  /// [hasValue].
  void _add(String name, String value, bool hasValue);
}

/// The attributes kept of a start tag as a map of names to decoded values,
/// in source order: the map each start tag of the view tokenizer holds.
final class _HtmlAttributeMap extends HtmlAttributeSink {
  /// The map the next reading fills; a new one for each tag.
  Map<String, String> map = const <String, String>{};

  @override
  void _clear() {}

  @override
  bool _holds(String name) => map.containsKey(name);

  @override
  void _add(String name, String value, bool hasValue) {
    map[name] = value;
  }
}

/// The attributes [HtmlTagCursor.readAttributes] keeps of one start tag, in
/// source order, each with its name lowercased, its decoded value and
/// whether it is written with a value. One buffer is read into tag after
/// tag; each reading clears it.
final class HtmlAttributeBuffer extends HtmlAttributeSink {
  /// The kept attributes are the first [_length] entries of the three lists,
  /// which keep their entries past it so that a reading reuses them.
  final List<String> _names = <String>[];
  final List<String> _values = <String>[];
  final List<bool> _hasValues = <bool>[];
  int _length = 0;

  /// The names kept while more than [_scanLimit] are, which answer
  /// [_holds] in place of a scan of [_names]; made when first needed.
  Set<String>? _nameSet;

  /// How many names [_holds] compares one by one.
  static const int _scanLimit = 8;

  /// How many attributes are kept.
  int get length => _length;

  /// Whether no attribute is kept.
  bool get isEmpty => _length == 0;

  /// The lowercased name of the attribute kept at [index], below [length].
  String nameAt(int index) {
    assert(index < _length, 'index $index past $_length kept');
    return _names[index];
  }

  /// The decoded value of the attribute kept at [index], below [length], or
  /// `''` when it is written with no value.
  String valueAt(int index) {
    assert(index < _length, 'index $index past $_length kept');
    return _values[index];
  }

  /// Whether the attribute kept at [index], below [length], is written with
  /// `=` and a value, which may be empty (`title=""`), rather than as a bare
  /// name (`open`).
  bool hasValueAt(int index) {
    assert(index < _length, 'index $index past $_length kept');
    return _hasValues[index];
  }

  /// The attributes kept, as a new list.
  List<HtmlAttribute> toList() => <HtmlAttribute>[
    for (int i = 0; i < _length; i++)
      HtmlAttribute(_names[i], _values[i], hasValue: _hasValues[i]),
  ];

  @override
  void _clear() {
    if (_length > _scanLimit) {
      _nameSet!.clear();
    }
    _length = 0;
  }

  @override
  bool _holds(String name) {
    final int length = _length;
    if (length > _scanLimit) {
      return _nameSet!.contains(name);
    }
    final List<String> names = _names;
    for (int i = 0; i < length; i++) {
      if (names[i] == name) {
        return true;
      }
    }
    return false;
  }

  @override
  void _add(String name, String value, bool hasValue) {
    final int at = _length;
    if (at < _names.length) {
      _names[at] = name;
      _values[at] = value;
      _hasValues[at] = hasValue;
    } else {
      _names.add(name);
      _values.add(value);
      _hasValues.add(hasValue);
    }
    _length = at + 1;
    if (at + 1 > _scanLimit) {
      final Set<String> nameSet = _nameSet ??= <String>{};
      if (nameSet.isEmpty) {
        nameSet.addAll(_names.take(at + 1));
      } else {
        nameSet.add(name);
      }
    }
  }
}

/// The keyword the `align` attribute value [raw] of an `<img>` names,
/// lowercased, or `null` when it names none.
///
/// This is the one reading of an image's `align`: [raw] names a keyword when
/// it equals one of `baseline`, `bottom`, `top`, `texttop`, `absbottom`,
/// `middle`, `center`, `absmiddle`, `abscenter`, `left` and `right` without
/// regard to ASCII case, as HTML maps the attribute to the image's
/// placement. White space around the value is part of it, so `" middle "`,
/// `""` and `null` name none.
String? htmlImgAlignOf(String? raw) {
  if (raw == null) {
    return null;
  }
  for (final String keyword in _htmlImgAlignKeywords) {
    if (keyword.length == raw.length &&
        _matchesAsciiIgnoreCase(raw, 0, keyword)) {
      return keyword;
    }
  }
  return null;
}

/// The values [htmlImgAlignOf] names.
const List<String> _htmlImgAlignKeywords = <String>[
  'baseline',
  'bottom',
  'top',
  'texttop',
  'absbottom',
  'middle',
  'center',
  'absmiddle',
  'abscenter',
  'left',
  'right',
];

/// Whether a name of [gfmTagFilterNames] starts at [nameStart] of [html], by
/// the rule [startsGfmFilteredTagName] states, for a tag whose name as the
/// tokenizer reads it ends at [nameEnd] (-1 when none is read) and has the
/// [_sharedTagNameKey] [nameKey], naming [known].
///
/// A name of ASCII letters and digits is a filtered name exactly when it is
/// one ([_gfmFilteredFact]) and a boundary code unit or the end of [html]
/// follows it: a filtered name that only begins it is followed by a letter
/// or digit. Any other name is tested by the rule itself.
bool _startsGfmFilteredNameIn(
  String html,
  int nameStart,
  int nameEnd,
  int nameKey,
  _HtmlTag? known,
) {
  if (nameKey < 0) {
    return startsGfmFilteredTagName(html, nameStart);
  }
  return known != null &&
      _htmlTagFactsOf(known.index) & _gfmFilteredFact != 0 &&
      (nameEnd == html.length ||
          isGfmTagFilterBoundaryCodeUnit(html.codeUnitAt(nameEnd)));
}

/// Where the name of the tag whose `<` is at [offset] in [html] ends as
/// HTML5's tokenizer reads a tag name, or -1 when no tag starts there: a
/// tag starts with `<` or `</` and an ASCII letter, and its name runs to
/// the first white space, `/` or `>`, or the end of [html].
int _html5TagNameEndAt(String html, int offset) {
  final int len = html.length;
  int nameStart = offset + 1;
  if (nameStart < len && html.codeUnitAt(nameStart) == 0x2F) {
    nameStart++;
  }
  if (nameStart >= len || !_isAsciiAlpha(html.codeUnitAt(nameStart))) {
    return -1;
  }
  int end = nameStart + 1;
  while (end < len) {
    final int cu = html.codeUnitAt(end);
    if (isHtmlAsciiWhitespace(cu) || cu == 0x2F || cu == 0x3E) {
      break;
    }
    end++;
  }
  return end;
}

/// Where the name of the tag whose `<` is at [offset] in [html] ends, or -1
/// when no tag starts there (see [readHtmlTag]).
int _htmlTagNameEndAt(String html, int offset) {
  final int len = html.length;
  if (offset < 0 || offset + 1 >= len || html.codeUnitAt(offset) != 0x3C) {
    return -1;
  }
  final int next = html.codeUnitAt(offset + 1);
  if (next == 0x2F) {
    if (offset + 2 >= len || !_isAsciiAlpha(html.codeUnitAt(offset + 2))) {
      return -1;
    }
    return _tagNameEnd(html, offset + 3);
  }
  if (!_isAsciiAlpha(next)) {
    return -1;
  }
  final int nameEnd = _tagNameEnd(html, offset + 2);
  if (nameEnd < len) {
    final int after = html.codeUnitAt(nameEnd);
    if (!isHtmlAsciiWhitespace(after) && after != 0x3E && after != 0x2F) {
      return -1;
    }
  }
  return nameEnd;
}

/// The offset just past the comment, CDATA section, processing instruction
/// or other markup declaration whose `<` is at [offset] in [html] (`<!` or
/// `<?`), as [profile] reads it, or the length of [html] when it is not
/// closed.
///
/// A comment (`<!--`) ends at the next `-->`; under
/// [HtmlTokenProfile.html5] the abrupt `<!-->` and `<!--->` end it at their
/// `>`, and so does the first `--!>` that comes before a `-->`. Under
/// [HtmlTokenProfile.html5] every other `<!` and every `<?` is a
/// bogus comment that ends at its first `>`, and what follows is text, as
/// HTML5 reads them. Under [HtmlTokenProfile.legacy] a CDATA section ends at
/// `]]>` and a processing instruction at `?>`.
int htmlMarkupDeclarationEnd(
  String html,
  int offset,
  HtmlTokenProfile profile,
) {
  final int end = _markupDeclarationEnd(html, offset, profile, null);
  return end < 0 ? html.length : end;
}

/// [htmlMarkupDeclarationEnd] with -1 for a construct that is not closed,
/// its searches answered by [index] when given.
int _markupDeclarationEnd(
  String html,
  int offset,
  HtmlTokenProfile profile,
  _HtmlScanIndex? index,
) {
  final bool html5 = profile == HtmlTokenProfile.html5;
  final String closer;
  final int from;
  if (html.startsWith('<!--', offset)) {
    if (html5) {
      if (html.startsWith('<!-->', offset)) {
        return offset + 5;
      }
      if (html.startsWith('<!--->', offset)) {
        return offset + 6;
      }
      return _html5CommentEnd(html, offset + 4, index);
    }
    closer = '-->';
    from = offset + 4;
  } else if (html.codeUnitAt(offset + 1) == 0x3F) {
    closer = html5 ? '>' : '?>';
    from = offset + 2;
  } else if (html.startsWith('<![CDATA[', offset)) {
    // HTML5 reads CDATA as text inside `svg` or `math` content, which only
    // a tree builder knows: the builder's reading takes that case before it
    // comes here (`_HtmlTokenizer.cdataAsText`), so under html5 a CDATA
    // section here is a bogus comment.
    closer = html5 ? '>' : ']]>';
    from = offset + 9;
  } else {
    closer = '>';
    from = offset + 2;
  }
  final int at = index?.indexOf(closer, from) ?? html.indexOf(closer, from);
  return at == -1 ? -1 : at + closer.length;
}

/// The offset just past the `-->` or `--!>` that first ends the comment
/// whose text begins at [from] in [html], as HTML5 reads a comment, or -1
/// when neither follows.
///
/// [index], when given, answers where each closer next begins. Without
/// one, each `--` is looked at once, so the search reads no further than
/// the comment's end, where a search for each closer could read on to the
/// end of [html] for the one that does not come.
int _html5CommentEnd(String html, int from, _HtmlScanIndex? index) {
  final int len = html.length;
  if (index != null) {
    final int close = index.find('-->', from);
    final int bang = index.find('--!>', from);
    final int end = close == -1
        ? (bang == -1 ? -1 : bang + 4)
        : (bang == -1 || close < bang ? close + 3 : bang + 4);
    index.passed += (end == -1 ? len : end) - from;
    return end;
  }
  int at = from;
  while (true) {
    final int dashes = html.indexOf('--', at);
    if (dashes == -1) {
      return -1;
    }
    final int after = dashes + 2;
    if (after < len) {
      final int cu = html.codeUnitAt(after);
      if (cu == 0x3E) {
        return after + 1;
      }
      if (cu == 0x21 && after + 1 < len && html.codeUnitAt(after + 1) == 0x3E) {
        return after + 2;
      }
    }
    at = dashes + 1;
  }
}

/// Reads the tokens of one HTML text, one construct at a time.
///
/// The tokens a step reads, and where the next step begins, depend only on
/// where the step begins, so two readings of the text from different starts
/// read the same tokens from any position both reach.
final class _HtmlTokenizer {
  _HtmlTokenizer(
    this.html, {
    required this.resolveHtml,
    this.gfmTagFilter = false,
    required this.trackSpans,
    bool? countLines,
    this.controlFree = false,
    this.attributeBuffer,
  }) : profile = htmlTokenProfileFor(resolveHtml: resolveHtml),
       countLines = countLines ?? trackSpans,
       _readsHtml5 =
           attributeBuffer != null &&
           htmlTokenProfileFor(resolveHtml: resolveHtml) ==
               HtmlTokenProfile.html5 {
    _tag = HtmlTagCursor(profile)..controlFree = controlFree;
  }

  /// Places the tokenizer at the start of [html], read as the constructor
  /// reads its text under the arguments given: the tree builder's tokenizer
  /// ([attributeBuffer] set) reads fragment after fragment, keeping its
  /// lists and its tag cursor.
  void reset(
    String html, {
    required bool resolveHtml,
    required bool gfmTagFilter,
    required bool countLines,
    required bool controlFree,
  }) {
    assert(attributeBuffer != null && trackSpans);
    final HtmlTokenProfile profile = htmlTokenProfileFor(
      resolveHtml: resolveHtml,
    );
    this.html = html;
    this.resolveHtml = resolveHtml;
    this.gfmTagFilter = gfmTagFilter;
    this.countLines = countLines;
    this.controlFree = controlFree;
    _readsHtml5 = profile == HtmlTokenProfile.html5;
    if (profile != this.profile) {
      this.profile = profile;
      _tag = HtmlTagCursor(profile);
    }
    _tag.controlFree = controlFree;
    index = null;
    tokens.clear();
    cdataAsText = false;
    readCommentToken = false;
    _line = 0;
    state = HtmlTokenizerState.data;
    _rawTextName = '';
  }

  /// Lets go of the fragment, its search index and the tokens read from it,
  /// keeping the lists for the next [reset].
  void forgetFragment() {
    html = '';
    index = null;
    tokens.clear();
    _tag.forgetSource();
  }

  /// Switches the tokenizer input to [chunk] while preserving its current
  /// [state] and raw-text end-tag name across raw-HTML inline tokens of an
  /// open Markdown block.
  void setChunk(String chunk) {
    html = chunk;
    index = null;
    tokens.clear();
    readCommentToken = false;
  }

  String html;
  bool resolveHtml;
  HtmlTokenProfile profile;
  bool gfmTagFilter;

  /// Whether each token records its offsets ([_SpannedHtmlToken]).
  final bool trackSpans;

  /// Whether each token records the lines it starts and ends on, which
  /// counts the line feeds of the text; otherwise its line deltas are 0.
  bool countLines;

  /// Answers the searches that can read on to the end of [html], once set.
  _HtmlScanIndex? index;

  /// The tokens read so far.
  final List<_HtmlToken> tokens = <_HtmlToken>[];

  /// Whether [html] comes from a document whose normalized source has no
  /// control site ([firstGithubControlSite]), so the attribute values [_tag]
  /// decodes take no control replacement.
  bool controlFree;

  /// Reads each tag's attributes and end, under [profile].
  late HtmlTagCursor _tag;

  /// Fills the map of attributes of each start tag [_tag] reads.
  late final _HtmlAttributeMap _attributes = _HtmlAttributeMap();

  /// When set, the buffer each start tag's attributes are read into in
  /// place of its token's map: the tree builder's reading ([pull]), which
  /// reads the attributes of the start tag a step ends with before the next
  /// step reuses the buffer.
  final HtmlAttributeBuffer? attributeBuffer;

  /// Whether [step] reads as HTML5's tokenizer does: the tree builder's
  /// reading ([attributeBuffer] set) under [HtmlTokenProfile.html5].
  ///
  /// The token list reads a tag name as the block and inline parsers
  /// recognize one (ASCII letters, digits, `-` and `:`, then white space,
  /// `/`, `>` or the end), reads a `<` that starts no such name as text,
  /// writes a tag the text ends in as text, and drops the dangerous
  /// elements with their content. HTML5's reading reads a tag name to
  /// white space, `/` or `>` ([_html5TagNameEndAt]), reads `</>` as
  /// nothing and `</` before a code unit that is not an ASCII letter as a
  /// bogus comment, drops a tag the text ends in, lets every element reach
  /// the tree, and keeps a start tag's `/>` as written. Every other rule of
  /// [step] is the same for both.
  bool _readsHtml5;

  /// Whether [pull] reads a CDATA section as text, as HTML5's tokenizer
  /// reads one while the adjusted current node is an SVG or MathML element;
  /// the tree builder sets it before each step. Otherwise a CDATA section
  /// is read as the profile reads it ([htmlMarkupDeclarationEnd]).
  bool cdataAsText = false;

  /// Whether the last [pull] read past a construct HTML5's tokenizer reads
  /// as a comment or DOCTYPE token, which no token of [tokens] stands for:
  /// a comment, a CDATA section, a processing instruction, a declaration
  /// or a bogus comment. It comes after every token the step appended.
  bool readCommentToken = false;

  int _line = 0;

  /// Reads the construct at [pos] into [tokens] and answers where the next
  /// one begins, or the length of [html] when none does. [_readsHtml5]
  /// says which reading of a tag it takes.
  int step(int pos) {
    final int len = html.length;
    final int lt = html.indexOf('<', pos);
    if (lt == -1) {
      final int endLine = countLines
          ? _line + _countNewlinesInRange(html, pos, len)
          : 0;
      tokens.add(
        _htmlTextToken(
          html.substring(pos),
          trackSpans,
          pos,
          len,
          _line,
          endLine,
        ),
      );
      return len;
    }
    if (lt > pos) {
      final int endLine = countLines
          ? _line + _countNewlinesInRange(html, pos, lt)
          : 0;
      tokens.add(
        _htmlTextToken(
          html.substring(pos, lt),
          trackSpans,
          pos,
          lt,
          _line,
          endLine,
        ),
      );
      if (countLines) {
        _line = endLine;
      }
      pos = lt;
    }

    if (pos + 1 >= len) {
      tokens.add(_strayLessThanToken(trackSpans, pos, len, _line));
      return len;
    }

    final int nextCu = html.codeUnitAt(pos + 1);

    // Comments, CDATA sections, processing instructions and declarations,
    // each skipped to its end as the profile reads it, or to the end of the
    // text when it is not closed.
    if (nextCu == 0x21 || nextCu == 0x3F) {
      readCommentToken = true;
      final int nextPos = _markupDeclarationEnd(html, pos, profile, index);
      if (nextPos < 0) {
        return len;
      }
      if (countLines) {
        _line += _countNewlinesInRange(html, pos, nextPos);
      }
      return nextPos;
    }

    final bool closing = nextCu == 0x2F;
    final int nameStart = closing ? pos + 2 : pos + 1;
    final int nameEnd = _readsHtml5
        ? _html5TagNameEndAt(html, pos)
        : _htmlTagNameEndAt(html, pos);
    final int nameKey = nameEnd < 0
        ? -1
        : _sharedTagNameKey(html, nameStart, nameEnd);
    final _HtmlTag? known = nameKey < 0 ? null : _htmlTagsByKey[nameKey];
    if (gfmTagFilter &&
        _startsFilteredName(nameStart, nameEnd, nameKey, known)) {
      tokens.add(_strayLessThanToken(trackSpans, pos, pos + 1, _line));
      return pos + 1;
    }

    // HTML5 reads `</>` as nothing, and `</` before a code unit that is not
    // an ASCII letter as a bogus comment that ends at the first `>`.
    if (closing &&
        _readsHtml5 &&
        pos + 2 < len &&
        !_isAsciiAlpha(html.codeUnitAt(pos + 2))) {
      if (html.codeUnitAt(pos + 2) == 0x3E) {
        return pos + 3;
      }
      readCommentToken = true;
      final int gt = index?.indexOf('>', pos + 2) ?? html.indexOf('>', pos + 2);
      final int nextPos = gt < 0 ? len : gt + 1;
      if (countLines) {
        _line += _countNewlinesInRange(html, pos, nextPos);
      }
      return nextPos;
    }

    if (nameEnd < 0) {
      tokens.add(_strayLessThanToken(trackSpans, pos, pos + 1, _line));
      return pos + 1;
    }

    // Closing tag (`</tag>`).
    if (closing) {
      final int nextPos = _tag._endTagEnd(html, nameEnd, index);
      if (nextPos < 0) {
        if (_readsHtml5) {
          // HTML5 drops a tag the text ends in.
          return len;
        }
        final int endLine = countLines
            ? _line + _countNewlinesInRange(html, pos, len)
            : 0;
        tokens.add(
          _htmlTextToken(
            html.substring(pos),
            trackSpans,
            pos,
            len,
            _line,
            endLine,
          ),
        );
        return len;
      }
      final int endLine = countLines
          ? _line + _countNewlinesInRange(html, pos, nextPos)
          : 0;
      final String tagName =
          known?.tagName ?? _tagNameOf(html, pos + 2, nameEnd);
      if (_readsHtml5 || !_isDangerousTag(tagName, resolveHtml: resolveHtml)) {
        tokens.add(
          trackSpans
              ? _SpannedHtmlToken.close(
                  tagName,
                  startOffset: pos,
                  endOffset: nextPos,
                  startLineDelta: _line,
                  endLineDelta: endLine,
                  tagId: known?.index ?? -1,
                )
              : _HtmlToken.close(tagName),
        );
      }
      if (countLines) {
        _line = endLine;
      }
      return nextPos;
    }

    // Opening tag (`<tag ...>`).
    final String tagName = known?.tagName ?? _tagNameOf(html, pos + 1, nameEnd);
    final HtmlTagCursor tag = _tag.._beginTail(html, nameEnd, index);
    final HtmlAttributeBuffer? attributeBuffer = this.attributeBuffer;
    // The buffer holds a start tag's attributes in place of its token's map.
    final Map<String, String> attrs = attributeBuffer != null
        ? const <String, String>{}
        : <String, String>{};
    if (attributeBuffer != null) {
      tag.readAttributes(attributeBuffer);
    } else {
      tag.readAttributes(_attributes..map = attrs);
    }
    final bool selfClosing = tag.selfClosingSlash;
    final int? tagEnd = tag.end < 0 ? null : tag.end;

    if (tagEnd == null) {
      // HTML5 drops a tag the text ends in; the token list drops a
      // dangerous one.
      if (_readsHtml5 || _isDangerousTag(tagName, resolveHtml: resolveHtml)) {
        return len;
      }
      final int endLine = countLines
          ? _line + _countNewlinesInRange(html, pos, len)
          : 0;
      tokens.add(
        _htmlTextToken(
          html.substring(pos),
          trackSpans,
          pos,
          len,
          _line,
          endLine,
        ),
      );
      return len;
    }

    // The token list drops the dangerous elements, with their content;
    // HTML5's reading lets every element reach the tree.
    if (!_readsHtml5) {
      if (_dangerousVoidTags.contains(tagName)) {
        if (countLines) {
          _line += _countNewlinesInRange(html, pos, tagEnd);
        }
        return tagEnd;
      }
      if (_dangerousRawTextTags.contains(tagName)) {
        final int nextPos =
            index?.rawTextEnd(tagName, tagEnd) ??
            _skipDangerousElement(html, tagEnd, tagName, allowNesting: false);
        if (countLines) {
          _line += _countNewlinesInRange(html, pos, nextPos);
        }
        return nextPos;
      }
      if (_isDangerousContainerTag(tagName, resolveHtml: resolveHtml)) {
        final int nextPos = selfClosing
            ? tagEnd
            : index?.nestedEnd(tagName, tagEnd) ??
                  _skipDangerousElement(
                    html,
                    tagEnd,
                    tagName,
                    allowNesting: true,
                  );
        if (countLines) {
          _line += _countNewlinesInRange(html, pos, nextPos);
        }
        return nextPos;
      }
    }

    final int endLine = countLines
        ? _line + _countNewlinesInRange(html, pos, tagEnd)
        : 0;
    // HTML5's reading keeps the slash as written, which only foreign
    // content reads.
    final bool isVoid = _readsHtml5
        ? selfClosing
        : opensEmptyElement(tagName, selfClosing, profile);
    tokens.add(
      trackSpans
          ? _SpannedHtmlToken.open(
              tagName,
              attrs,
              selfClosing: isVoid,
              startOffset: pos,
              endOffset: tagEnd,
              startLineDelta: _line,
              endLineDelta: endLine,
              tagId: known?.index ?? -1,
            )
          : _HtmlToken.open(tagName, attrs, selfClosing: isVoid),
    );
    if (countLines) {
      _line = endLine;
    }
    return tagEnd;
  }

  /// [_startsGfmFilteredNameIn] of [html].
  bool _startsFilteredName(
    int nameStart,
    int nameEnd,
    int nameKey,
    _HtmlTag? known,
  ) => _startsGfmFilteredNameIn(html, nameStart, nameEnd, nameKey, known);

  /// The state the tree builder's reading ([pull]) reads the text after a
  /// start tag in, which the builder sets after each start tag
  /// ([enterState]); [HtmlTokenizerState.data] at the start and after the
  /// text of a raw-text element is read.
  HtmlTokenizerState state = HtmlTokenizerState.data;

  /// The name of the element whose text [state] reads, which its end tag
  /// names.
  String _rawTextName = '';

  /// Reads the text after the start tag named [name] that a step ended with
  /// in [state], as [tokenizerStateAfter] gives it for that tag, and
  /// answers whether it does: under [HtmlTokenProfile.legacy] the tokenizer
  /// has no raw-text state (it drops the raw-text elements with their
  /// content), so it answers `false` and [state] stays
  /// [HtmlTokenizerState.data].
  bool enterState(HtmlTokenizerState state, String name) {
    if (profile != HtmlTokenProfile.html5) {
      return false;
    }
    this.state = state;
    _rawTextName = name;
    return true;
  }

  /// The tree builder's reading: reads the construct at [pos] into
  /// [tokens] and answers where the next one begins, or the length of
  /// [html] when none does.
  ///
  /// In the data state a step is a [step], which appends at most a text
  /// token and a tag token after it, so the builder reads the tokens of
  /// each step, and sets [state] after a start tag, before the next. A
  /// start tag's attributes are read into [attributeBuffer], and a text
  /// token holds its text decoded by [decodeRawHtmlText] under the profile.
  /// In a raw-text state a step reads the element's text
  /// ([_pullRawText]). [readCommentToken] says whether the step read past a
  /// comment.
  int pull(int pos) {
    readCommentToken = false;
    if (state != HtmlTokenizerState.data) {
      return _pullRawText(pos);
    }
    if (cdataAsText && _readsHtml5) {
      final int lt = html.indexOf('<', pos);
      if (lt >= 0 && html.startsWith('<![CDATA[', lt)) {
        return _pullCdata(pos, lt);
      }
    }
    final int first = tokens.length;
    final int next = step(pos);
    for (int i = first; i < tokens.length; i++) {
      final _HtmlToken token = tokens[i];
      if (token.kind == _HtmlTokenKind.text) {
        tokens[i] = _htmlTextToken(
          decodeRawHtmlText(
            token.rawText,
            profile,
            attribute: false,
            controlFree: controlFree,
          ),
          trackSpans,
          token.startOffset,
          token.endOffset,
          token.startLineDelta,
          token.endLineDelta,
        );
      }
    }
    return next;
  }

  /// [pull] at [pos] when the next construct is a CDATA section at [lt]
  /// and [cdataAsText] holds: reads the text before it, decoded, or else
  /// the section's text, as written to its `]]>` or the end of [html], each
  /// control character written as [replaceGithubControlCharacters] writes
  /// it.
  int _pullCdata(int pos, int lt) {
    if (lt > pos) {
      _addText(
        decodeRawHtmlText(
          html.substring(pos, lt),
          profile,
          attribute: false,
          controlFree: controlFree,
        ),
        pos,
        lt,
      );
      return lt;
    }
    final int close = html.indexOf(']]>', lt + 9);
    final int textEnd = close < 0 ? html.length : close;
    final int end = close < 0 ? html.length : close + 3;
    if (textEnd > lt + 9) {
      final String text = html.substring(lt + 9, textEnd);
      _addText(
        controlFree ? text : replaceGithubControlCharacters(text),
        lt,
        end,
      );
    } else if (countLines) {
      _line += _countNewlinesInRange(html, lt, end);
    }
    return end;
  }

  /// Appends the text from [start] to [end] of [html] as one token holding
  /// [text], and counts its lines.
  void _addText(String text, int start, int end) {
    final int endLine = countLines
        ? _line + _countNewlinesInRange(html, start, end)
        : 0;
    tokens.add(_htmlTextToken(text, trackSpans, start, end, _line, endLine));
    if (countLines) {
      _line = endLine;
    }
  }

  /// [pull] in [state], a raw-text state: reads the text from [pos] to the
  /// end tag that ends it, as one token, and goes back to the data state, in
  /// which the next step reads that end tag. Without one the token is the
  /// text to the end of [html] and the state stays, so the next chunk
  /// ([setChunk]) reads on in the same element.
  ///
  /// The RCDATA and RAWTEXT states end at `</` and the element's name,
  /// ASCII case-insensitive, followed by white space, `/` or `>`
  /// ([_rawTextEnd]); the script data state ends there too, outside its
  /// escaped text ([_scriptDataEnd]); the PLAINTEXT state never ends. Each
  /// state reads U+0000 as U+FFFD, as HTML5 reads it. The RCDATA state's
  /// text is decoded by [decodeRawHtmlText]; the others' text is kept as
  /// written, its controls replaced by [replaceGithubControlCharacters].
  int _pullRawText(int pos) {
    final int len = html.length;
    final HtmlTokenizerState state = this.state;
    final int end = switch (state) {
      HtmlTokenizerState.plaintext => len,
      HtmlTokenizerState.scriptData => _scriptDataEnd(html, pos),
      _ => _rawTextEnd(html, pos, _rawTextName),
    };
    if (end > pos) {
      final String run = html.substring(pos, end);
      final String written = run.contains('\u0000')
          ? run.replaceAll('\u0000', '\uFFFD')
          : run;
      _addText(
        state == HtmlTokenizerState.rcdata
            ? decodeRawHtmlText(
                written,
                profile,
                attribute: false,
                controlFree: controlFree,
              )
            : controlFree
            ? written
            : replaceGithubControlCharacters(written),
        pos,
        end,
      );
    }
    if (end < len) {
      this.state = HtmlTokenizerState.data;
    }
    return end;
  }
}

/// Answers the forward searches of [_HtmlTokenizer] over one HTML text
/// that can read on to its end, from lists each built once, so readings of
/// the text from many starts read it a bounded number of times.
///
/// A list holds where its pattern occurs, in order, so it takes a word for
/// each occurrence, and a search finds the first at or after its start by
/// halving the list.
final class _HtmlScanIndex {
  _HtmlScanIndex(this.html);

  final String html;

  /// Where each pattern searched for begins.
  final Map<String, Int32List> _next = <String, Int32List>{};

  /// For each raw text element searched for, where each of its closing tags
  /// begins, and where the text after it resumes.
  final Map<String, (Int32List, Int32List)> _rawTextEnds =
      <String, (Int32List, Int32List)>{};
  final Map<String, Map<int, int>> _nestedEnds = <String, Map<int, int>>{};

  /// Code units read to build the tables and to follow nested elements.
  int read = 0;

  /// Code units the answers stepped over without reading them.
  int passed = 0;

  /// The first index at or after [from] of [pattern], or -1, as
  /// `html.indexOf(pattern, from)`.
  int indexOf(String pattern, int from) {
    final int at = find(pattern, from);
    passed += (at == -1 ? html.length : at) - from;
    return at;
  }

  /// The length of [html] when [pattern] does not occur at or after
  /// [from], or [from] when it does.
  int endIfAbsent(String pattern, int from) =>
      find(pattern, from) == -1 ? html.length : from;

  /// [indexOf] for a caller that reads the text up to the answer itself.
  int find(String pattern, int from) {
    final Int32List at = _next[pattern] ??= () {
      read += html.length;
      final List<int> found = <int>[];
      for (
        int i = html.indexOf(pattern);
        i != -1;
        i = html.indexOf(pattern, i + 1)
      ) {
        found.add(i);
      }
      return Int32List.fromList(found);
    }();
    final int first = _firstFrom(at, from);
    return first < at.length ? at[first] : -1;
  }

  /// The index of the first of [sorted] at or after [from], or its length.
  static int _firstFrom(Int32List sorted, int from) {
    int low = 0;
    int high = sorted.length;
    while (low < high) {
      final int middle = (low + high) >> 1;
      if (sorted[middle] < from) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  /// Where the reading of a [tag] element whose text begins at [start]
  /// resumes, as `_skipDangerousElement` answers it without nesting.
  int rawTextEnd(String tag, int start) {
    final int len = html.length;
    final (Int32List closers, Int32List ends) = _rawTextEnds[tag] ??= () {
      read += len;
      final List<int> closers = <int>[];
      final List<int> ends = <int>[];
      for (
        int lt = html.indexOf('</');
        lt != -1;
        lt = html.indexOf('</', lt + 1)
      ) {
        if (lt + 2 + tag.length > len ||
            !_matchesAsciiIgnoreCase(html, lt + 2, tag)) {
          continue;
        }
        int after = lt + 2 + tag.length;
        while (after < len && isHtmlAsciiWhitespace(html.codeUnitAt(after))) {
          after++;
        }
        if (after < len && html.codeUnitAt(after) == 0x3E) {
          closers.add(lt);
          ends.add(after + 1);
        }
      }
      return (Int32List.fromList(closers), Int32List.fromList(ends));
    }();
    final int first = _firstFrom(closers, start);
    final int end = first < closers.length ? ends[first] : len;
    passed += end - start;
    return end;
  }

  /// Where the reading of a [tag] element whose text begins at [start]
  /// resumes, as `_skipDangerousElement` answers it with nesting.
  ///
  /// One search answers every start it passes: the text after each opening
  /// tag of the name it reads resumes where the search leaves that tag's
  /// level, and a search that reaches such a start already answered goes
  /// on from where that one ended.
  int nestedEnd(String tag, int start) {
    final Map<int, int> ends = _nestedEnds[tag] ??= <int, int>{};
    final int end = ends[start] ?? _searchNested(tag, start, ends);
    passed += end - start;
    return end;
  }

  int _searchNested(String tag, int start, Map<int, int> ends) {
    final int len = html.length;
    final int tagLen = tag.length;
    // The start of each level the search is inside, the outermost first.
    final List<int> levels = <int>[start];
    int i = start;
    while (i < len) {
      final int lt = html.indexOf('<', i);
      read += (lt == -1 ? len : lt) - i + 1;
      if (lt == -1 || lt + 1 >= len) {
        break;
      }
      final int nextCu = html.codeUnitAt(lt + 1);
      if (nextCu == 0x2F) {
        final int nameStart = lt + 2;
        if (nameStart + tagLen <= len &&
            _matchesAsciiIgnoreCase(html, nameStart, tag)) {
          int after = nameStart + tagLen;
          while (after < len && isHtmlAsciiWhitespace(html.codeUnitAt(after))) {
            after++;
          }
          if (after < len && html.codeUnitAt(after) == 0x3E) {
            ends[levels.removeLast()] = after + 1;
            if (levels.isEmpty) {
              return after + 1;
            }
            i = after + 1;
            continue;
          }
        }
      } else if (lt + 1 + tagLen < len &&
          _matchesAsciiIgnoreCase(html, lt + 1, tag)) {
        final int afterName = html.codeUnitAt(lt + 1 + tagLen);
        if (isHtmlAsciiWhitespace(afterName) ||
            afterName == 0x3E ||
            afterName == 0x2F) {
          final int gt = find('>', lt + 1 + tagLen);
          if (gt == -1) {
            break;
          }
          i = gt + 1;
          if (html.codeUnitAt(gt - 1) != 0x2F) {
            final int? inner = ends[i];
            if (inner == null) {
              levels.add(i);
            } else if (inner >= len) {
              break;
            } else {
              i = inner;
            }
          }
          continue;
        }
      }
      i = lt + 1;
    }
    // The text ends inside every level left.
    for (final int level in levels) {
      ends[level] = len;
    }
    return len;
  }
}

int _skipDangerousElement(
  String html,
  int start,
  String tagName, {
  required bool allowNesting,
}) {
  final int len = html.length;
  final int tagLen = tagName.length;
  int depth = 1;
  int i = start;

  while (i < len) {
    final int lt = html.indexOf('<', i);
    if (lt == -1) {
      return len;
    }
    if (lt + 1 >= len) {
      return len;
    }
    final int nextCu = html.codeUnitAt(lt + 1);
    if (nextCu == 0x2F) {
      final int nameStart = lt + 2;
      if (nameStart + tagLen <= len &&
          _matchesAsciiIgnoreCase(html, nameStart, tagName)) {
        int after = nameStart + tagLen;
        while (after < len && isHtmlAsciiWhitespace(html.codeUnitAt(after))) {
          after++;
        }
        if (after < len && html.codeUnitAt(after) == 0x3E) {
          depth--;
          if (depth <= 0) {
            return after + 1;
          }
          i = after + 1;
          continue;
        }
      }
    } else if (allowNesting &&
        lt + 1 + tagLen < len &&
        _matchesAsciiIgnoreCase(html, lt + 1, tagName)) {
      final int afterName = html.codeUnitAt(lt + 1 + tagLen);
      if (isHtmlAsciiWhitespace(afterName) ||
          afterName == 0x3E ||
          afterName == 0x2F) {
        final int gt = html.indexOf('>', lt + 1 + tagLen);
        if (gt == -1) {
          return len;
        }
        final bool selfClosed = html.codeUnitAt(gt - 1) == 0x2F;
        if (!selfClosed) {
          depth++;
        }
        i = gt + 1;
        continue;
      }
    }
    i = lt + 1;
  }

  return len;
}

const Set<String> _headingTags = <String>{'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

final class _HtmlLinkContext {
  const _HtmlLinkContext({
    required this.destination,
    this.title,
    required this.isBlocked,
    this.anchorId,
    this.anchorName,
  });

  final String destination;
  final String? title;
  final bool isBlocked;
  final String? anchorId;
  final String? anchorName;
}

typedef _MappedTextRange = ({int start, int end});

typedef _BareListNode = ({HtmlNode node, List<HtmlElement> shells});

typedef _PendingListItem = ({
  HtmlElement elem,
  List<HtmlElement> shells,
  List<_BareListNode> attachedBare,
  bool hasDirectP,
});

typedef _ConvertedListItem = ({
  HtmlElement elem,
  List<MarkdownBlockNode> blocks,
  bool tight,
});

final class _ParsedCell {
  const _ParsedCell({
    required this.children,
    required this.alignment,
    required this.colspan,
    required this.rowspan,
    required this.isTh,
    required this.direction,
    this.blocks = const <MarkdownBlockNode>[],
    this.span = SourceSpan.zero,
  });

  final List<MarkdownInlineNode> children;
  final List<MarkdownBlockNode> blocks;
  final TableAlignment alignment;
  final int colspan;
  final int rowspan;
  final bool isTh;

  /// The cell's own `dir`, under resolveHtml.
  final HtmlDirection direction;
  final SourceSpan span;
}

/// A `th` or `td` element of a kept table row, with the spans the grid
/// places it by.
///
/// The converter converts the cell into [converted] only when the grid
/// places it within the column cap, so a cell past the cap costs no
/// conversion and takes no block or inline budget.
final class _TableCellEntry {
  _TableCellEntry({
    required this.element,
    required this.colspan,
    required this.rowspan,
    required this.isTh,
    required this.direction,
  });

  final HtmlElement element;
  final int colspan;
  final int rowspan;
  final bool isTh;

  /// The cell's own `dir`, under resolveHtml.
  final HtmlDirection direction;

  /// Whether the grid placed this cell within the column cap.
  bool placed = false;

  /// The cell's converted content, set for a [placed] cell.
  _ParsedCell? converted;
}

final class _ParsedRow {
  const _ParsedRow(this.cells, [this.direction = HtmlDirection.none]);

  final List<_TableCellEntry> cells;

  /// The `dir` of the row's `tr`, under resolveHtml; none for the cells a
  /// table holds outside a `tr`.
  final HtmlDirection direction;
}

/// The kept rows of one row group of an HTML table: a `thead`, `tbody` or
/// `tfoot`, or the rows a table holds outside one.
final class _ParsedRowGroup {
  const _ParsedRowGroup(this.rows, this.direction);

  final List<_ParsedRow> rows;

  /// The `dir` of the group's element, under resolveHtml; none for the rows
  /// a table holds outside a row group.
  final HtmlDirection direction;
}

/// The one mapping from ranges of an HTML block's trimmed literal to source
/// spans.
final class _HtmlLiteralSpans {
  _HtmlLiteralSpans(
    this.map,
    this.leadOffset,
    this.startLine, {
    this.addedLineEnd,
  });

  /// The block literal's map to the source, based at the block's span start.
  final TextSourceMap map;

  /// The units the trim removed from the front of the literal: a position
  /// in the trimmed literal is this many units into the literal.
  final int leadOffset;

  /// The source line of the trimmed literal's first line. The literal's
  /// lines are consecutive source lines, so a line delta adds to it.
  final int startLine;

  /// The end of the block's source when the literal's last line end stands
  /// for none of it: [map] gives that line end the unit after the source.
  final int? addedLineEnd;

  /// The spans cut at [addedLineEnd]: those of ranges that go on over the
  /// line end that stands for no source. Null when none was.
  Set<SourceSpan>? spansOverAddedLineEnd;

  /// The source span of the trimmed literal's range [start] to [end]
  /// (exclusive) on the line deltas [startDelta] to [endDelta]: its start
  /// is the source of its first unit, its end the end of its last unit's
  /// source, and an empty range sits at the source of its position.
  SourceSpan spanOf(int start, int end, int startDelta, int endDelta) =>
      spanOnLines(start, end, startLine + startDelta, startLine + endDelta);

  /// The source span of the trimmed literal's range [start] to [end]
  /// (exclusive), as [spanOf] maps it, on the source lines [firstLine] to
  /// [lastLine].
  SourceSpan spanOnLines(int start, int end, int firstLine, int lastLine) {
    final int s = leadOffset + start;
    final int? addedLineEnd = this.addedLineEnd;
    final int startOffset = _inSource(map.sourceStartOf(s), addedLineEnd);
    final int mappedEnd = end > start
        ? map.sourceEndOf(leadOffset + end)
        : startOffset;
    final SourceSpan span = createUncheckedSpan(
      startOffset: startOffset,
      endOffset: _inSource(mappedEnd, addedLineEnd),
      startLine: firstLine,
      endLine: lastLine,
    );
    if (addedLineEnd != null && mappedEnd > addedLineEnd) {
      (spansOverAddedLineEnd ??= Set<SourceSpan>.identity()).add(span);
    }
    return span;
  }
}

/// The source offset a span takes for [offset], a tree's or a literal's: the
/// source's end for the end of the line feed that was added there
/// ([FoldSource.addedLineEnd], [_HtmlLiteralSpans.addedLineEnd]), and
/// [offset] itself for any other or where none was added.
@pragma('vm:prefer-inline')
int _inSource(int offset, int? addedLineEnd) =>
    addedLineEnd != null && offset > addedLineEnd ? addedLineEnd : offset;

/// The converter of an [HtmlTree] to the blocks and inlines of the AST.
///
/// Under [MarkdownOptions.resolveHtml] it reads only trees
/// [resolveHtmlTree] made, which [sanitizeHtmlTree] has filtered: which
/// elements and attributes survive is decided there, so no element it reads
/// is one the tag set drops and no attribute one the sanitizer removes.
/// With [MarkdownOptions.resolveHtml] off it reads the tree [buildHtmlTree]
/// builds under the legacy profile, unfiltered.
///
/// The marker of a tag met past an HTML depth bound ([htmlSkippedTagOf])
/// ends the current inline run in flow content when it stands for a
/// non-phrasing element, inserts a word boundary in phrasing walks, and adds
/// nothing when it stands for a phrasing element.
final class _HtmlAstBuilder {
  _HtmlAstBuilder({
    required this.parentBlockId,
    required this.options,
    required this.budgets,
    required this.literal,
    required this.names,
    required this.spans,
    required this.inheritedListAncestry,
    this.obtainSlugBatch,
    this.onHeadingCreated,
    required this.controlFree,
    this.openBlockSpan,
    this.openBlockLineOf,
    this.primaryHeadingMeta,
  }) : sanitizeUrls = options.sanitizeUrls,
       urlPolicy = options.urlPolicy;

  final String parentBlockId;

  /// When converting the tree of an open Markdown block (a paragraph,
  /// heading or GFM table cell), the block's span. The tree's literal
  /// offsets are source offsets there, and an inline takes the block's
  /// lines.
  final SourceSpan? openBlockSpan;

  /// With [openBlockSpan], the source line of a source offset inside the
  /// open block, from which a block built from the tree takes its lines;
  /// without it such a block takes the open block's lines.
  final int Function(int offset)? openBlockLineOf;

  /// Whether the conversion attaches source spans: a block's tree with a
  /// literal map to the source, or an open block's tree.
  bool get _tracksSpans => spans != null || openBlockSpan != null;

  /// Optional metadata for the primary [HeadingNode] of a split Markdown
  /// heading, consumed once when the first heading is built.
  ({String blockId, bool isSetext, String? explicitId})? primaryHeadingMeta;

  /// The HTML the converted tree is built from, which its nodes' literal
  /// offsets index; in a fold conversion, [_foldSource] in its place.
  final String literal;

  /// The offset just past [literal].
  int get _literalEnd => _foldSource?.end ?? literal.length;

  /// [literal] from [start] to [end].
  String _literalRange(int start, int end) =>
      _foldSource?.substring(start, end) ?? literal.substring(start, end);

  /// The code unit of [literal] at [index].
  int _literalUnitAt(int index) =>
      _foldSource?.codeUnitAt(index) ?? literal.codeUnitAt(index);

  /// Whether [literal] from [start] to [end] holds an `&`.
  bool _literalHoldsAmpersand(int start, int end) =>
      _foldSource?.holdsAmpersand(start, end) ??
      _holdsAmpersand(literal, start, end);

  /// The names of the converted tree's elements by tag id.
  final HtmlTagNames names;

  /// The surrounding list ancestry for GitHub list nesting.
  final ListAncestry inheritedListAncestry;

  /// Whether the fragment comes from a document whose normalized source has
  /// no control site ([firstGithubControlSite]), so the text and author ids
  /// the builder decodes take no control replacement.
  final bool controlFree;
  final MarkdownOptions options;
  final MarkdownBudgets budgets;

  /// The one mapping from the fragment's literal to source spans, or null
  /// when the fragment tracks no spans.
  final _HtmlLiteralSpans? spans;

  /// While the inlines of one holder are built, the holder's span, whose
  /// lines every span built takes: an inline carries its block's lines, and
  /// a table cell's inline its cell's. The holder is the paragraph or
  /// heading of the inlines, the details block of a summary, the figure of
  /// a caption, the definition group of a term, or the cell. Null between
  /// such builds, where a block's span takes the lines its offsets fall on.
  SourceSpan? _inlineLines;

  /// Starts building inlines [holder] holds ([_inlineLines]); [_endInlines]
  /// ends it. Inline builds do not nest: building inlines converts no block.
  void _beginInlines(SourceSpan holder) {
    assert(_inlineLines == null, 'an inline build is already running');
    _pendingSpaceSlots = 0;
    if (_tracksSpans) {
      _inlineLines = holder;
    }
  }

  /// Ends the inline build [_beginInlines] started, dropping the slots of
  /// the white space that ends it ([_pendingSpaceSlots]).
  void _endInlines() {
    _inlineLines = null;
    _pendingSpaceSlots = 0;
  }

  final HeadingSlugBatch Function()? obtainSlugBatch;
  final void Function()? onHeadingCreated;
  final bool sanitizeUrls;
  final MarkdownUrlPolicy urlPolicy;

  bool get _resolveHtml => options.resolveHtml;
  HtmlTokenProfile get _profile => htmlTokenProfileOf(options);
  MarkdownUrlPolicy get _imageUrlPolicy => options.effectiveImageUrlPolicy;

  /// For tracked HTML blocks with a non-identity [TextSourceMap] (inside a
  /// container prefix such as a blockquote or list item), records each raw
  /// [TextNode]'s literal offsets in [literal] so leading/trailing whitespace
  /// trimming maps back through [spans]. Stays `null` for untracked blocks and
  /// top-level blocks.
  Map<TextNode, _MappedTextRange>? _mappedTextRanges;

  /// For raw [TextNode]s built from HTML text holding character references
  /// whose written slice in [literal] decodes to the node's text, maps the
  /// temporary written-form [TextNode] fed to [DrawnInline] back to its
  /// decoded text so written white space collapses while referenced white
  /// space stays decoded. Stays `null` when no text node holds `&`.
  Map<TextNode, String>? _decodedTextForWritten;

  /// Raw [TextNode]s whose pre-normalization decoded text may expand emoji
  /// shortcodes during [_normalizeInlineRange]. Stays `null` when no text
  /// holds a colon under an active emoji rule.
  Set<TextNode>? _rawEmojiCandidates;

  void _markRawEmojiCandidate(TextNode node, String decodedSlice) {
    if (!decodedSlice.contains(':')) {
      return;
    }
    if (options.emojiRule == MarkdownEmojiRule.github &&
        evalEmojiGatePiece(decodedSlice) != emojiGateOpen) {
      return;
    }
    (_rawEmojiCandidates ??= Set<TextNode>.identity()).add(node);
  }

  /// The name of [element], lowercase for an HTML element.
  String _nameOf(HtmlElement element) => htmlTagNameOf(element.tagId, names);

  HeadingSlugBatch? _localSlugBatch;
  bool _hasHeadings = false;
  bool _hasCustomHeadingSlugs = false;

  /// Whether the converter maps the tree of a run of the document stream
  /// ([convertFoldRunTree]), whose elements a Markdown block's tag opened
  /// map back to that block.
  bool _fold = false;

  /// In a fold conversion: the source the tree's literal offsets index,
  /// read in place of [literal], the HTML blocks the run fed (their block
  /// types), the run's tree, and the maker of ids for the nodes it adds at
  /// a Markdown container's level.
  FoldSource? _foldSource;

  /// In a fold conversion, the spans cut at the end of the source because
  /// their content goes on over the line feed added after it: the literal of
  /// a block that gathers a block with one of them ends with that line feed,
  /// as an HTML block's does.
  Set<SourceSpan>? _spansOverAddedLineEnd;

  /// Whether [span], made for a node of the tree, was cut at the end of the
  /// source: its content is one line end longer than it.
  bool _isOverAddedLineEnd(SourceSpan span) =>
      (_spansOverAddedLineEnd?.contains(span) ?? false) ||
      (spans?.spansOverAddedLineEnd?.contains(span) ?? false);

  /// The end of the source the tree was read from when the line feed after
  /// it was added to the source or the literal; null when none was.
  int? get _addedLineEnd => _foldSource?.addedLineEnd ?? spans?.addedLineEnd;
  List<HtmlBlockNode> _foldHtmlBlocks = const <HtmlBlockNode>[];
  HtmlTree? _foldTree;
  String Function()? _foldNextId;

  /// In a fold conversion, the elements at the top level of the run's
  /// tree, gathered when an alert first asks whether it is one of them.
  Set<HtmlElement>? _foldRootElements;

  /// In a fold conversion: the blocks that are fold-layer nodes of their
  /// own at a Markdown container's level (Markdown parts and containers,
  /// the nodes rule 4 maps, and the HTML blocks other content gathers
  /// into), and those of them that are the Markdown layer's own nodes.
  Set<MarkdownBlockNode>? _foldUnits;
  Set<MarkdownBlockNode>? _foldOriginals;

  /// The output whose blocks the inline element around the flow list being
  /// converted changes once its content is converted: it writes its id into
  /// them, by which they can change their places. A list converted into it
  /// is not recorded.
  List<MarkdownBlockNode>? _changedOut;

  /// The flow list whose conversion ended last ([_endFlowList]).
  _FlowListRun? _endedFlowRun;

  /// The child lists this conversion made that share children with the
  /// list of the node they stand for in the fold they were spliced from,
  /// each with what it knows of those children ([KnownChildEnds]); `null`
  /// while there are none.
  Map<List<MarkdownBlockNode>, KnownChildEnds>? _childEnds;

  /// In a fold conversion, for a Markdown container the run was seeded
  /// with whose children before the run hold the nodes of an earlier run,
  /// those children as the fold layer holds them.
  Map<MarkdownBlockNode, List<MarkdownBlockNode>>? _foldKeptChildren;

  /// Whether this fold conversion tracks the earliest root block touched by
  /// nodes built or closed while feeding the footnote section.
  bool _tracksFootnoteStart = false;

  /// In a fold conversion tracking [_tracksFootnoteStart], the root
  /// pre-grouping block list of [_convertFoldChildList], the earliest index
  /// in it touched by a footnote-section node, and the corresponding 0-based
  /// fold-layer index in the grouped output.
  List<MarkdownBlockNode>? _rootConverted;
  int? _sectionConvertedStart;
  int? _sectionFoldStart;
  int _footnoteTouches = 0;
  bool _firstFragmentFootnote = false;
  Map<HtmlElement, bool>? _footnoteSubtreeCache;

  bool _subtreeTouchedByFootnote(HtmlNode node) {
    if (node._footnoteFlags != 0) {
      return true;
    }
    if (node is! HtmlElement) {
      return false;
    }
    final Map<HtmlElement, bool> cache = _footnoteSubtreeCache ??=
        Map<HtmlElement, bool>.identity();
    final bool? cached = cache[node];
    if (cached != null) {
      return cached;
    }
    final List<HtmlNode> children = node.children;
    for (int i = 0; i < children.length; i++) {
      if (_subtreeTouchedByFootnote(children[i])) {
        cache[node] = true;
        return true;
      }
    }
    cache[node] = false;
    return false;
  }

  void _noteFootnoteAt(
    List<MarkdownBlockNode> out,
    int index, {
    required bool emitted,
  }) {
    _footnoteTouches++;
    if (emitted && identical(out, _rootConverted)) {
      final int? had = _sectionConvertedStart;
      if (had == null || index < had) {
        _sectionConvertedStart = index;
      }
    }
  }

  /// Converts [elem], a Markdown part or a block element at a fold list's
  /// level, through its memo when one is recorded for the context the
  /// conversion stands in, appending what it maps to to [out], and answers
  /// whether it did.
  bool _foldUnitFromMemo(HtmlElement elem, List<MarkdownBlockNode> out) {
    assert(() {
      _foldUnitReads.current?.count++;
      return true;
    }());
    final _FoldUnitMemo? memo = elem._foldMemo;
    if (memo != null && _foldMemoFits(memo)) {
      final Set<MarkdownBlockNode> units = _foldUnits ??=
          Set<MarkdownBlockNode>.identity();
      for (int k = 0; k < memo.parts.length; k++) {
        final MarkdownBlockNode part = memo.parts[k];
        out.add(part);
        if (memo.units[k]) {
          units.add(part);
        }
        if (memo.originals[k]) {
          (_foldOriginals ??= Set<MarkdownBlockNode>.identity()).add(part);
        }
        if (k >= memo.overLineEndFrom) {
          _noteOverAddedLineEnd(part);
        }
      }
      _blockCount += memo.blocks;
      _inlineCount += memo.inlines;
      _listItemCount += memo.items;
      _capsItems = _capsItems || memo.capsItems;
      if (memo.maxUlDepth > _maxUlDepth) {
        _maxUlDepth = memo.maxUlDepth;
      }
      if (memo.maxOlDepth > _maxOlDepth) {
        _maxOlDepth = memo.maxOlDepth;
      }
      if (memo.maxUlDepth > _unitMaxUl) {
        _unitMaxUl = memo.maxUlDepth;
      }
      if (memo.maxOlDepth > _unitMaxOl) {
        _unitMaxOl = memo.maxOlDepth;
      }
      if (memo.maxUlDepth > _stretchUl) {
        _stretchUl = memo.maxUlDepth;
      }
      if (memo.maxOlDepth > _stretchOl) {
        _stretchOl = memo.maxOlDepth;
      }
      if (memo.hasHeadings) {
        _hasHeadings = true;
        _unitHasHeadings = true;
        _stretchHeadings = true;
      }
      if (memo.hasCustomHeadingSlugs) {
        _hasCustomHeadingSlugs = true;
        _unitHasCustomSlugs = true;
      }
      if (memo.holdsIds) {
        _holdsIds = true;
      }
      if (memo.headingElements.isNotEmpty) {
        _stretchHeadings = true;
        final Map<Object, HtmlElement> map = _headingElementByIdentity ??=
            Map<Object, HtmlElement>.identity();
        for (final (Object identity, HtmlElement element)
            in memo.headingElements) {
          map[identity] = element;
        }
      }
      return true;
    }
    assert(() {
      _foldUnitConversions.current?.count++;
      return true;
    }());
    return false;
  }

  /// Notes [part], a block taken from an earlier conversion that made it over
  /// the line feed added after the source, as the conversion noted its span.
  void _noteOverAddedLineEnd(MarkdownBlockNode part) {
    if (part.span.endOffset == _addedLineEnd) {
      (_spansOverAddedLineEnd ??= Set<SourceSpan>.identity()).add(part.span);
    }
  }

  /// Whether [memo] stands for a conversion here: no budget refused a node,
  /// no first fragment is pending, the active inline wrappers, heading
  /// level and list nesting are the ones it was recorded under, and, when
  /// the unit admitted a node, every open container holds its slot, no
  /// white space waits for one, and the budgets have room for what it
  /// admitted.
  bool _foldMemoFits(_FoldUnitMemo memo) {
    if (_stopped ||
        (memo.admits &&
            (_admittedSlots != _openSlots.length || _pendingSpaceSlots != 0)) ||
        _foldFirstFragment != null ||
        _activeHeadingLevel != memo.headingLevel ||
        _ulDepth != memo.ulDepth ||
        _olDepth != memo.olDepth ||
        _activeWrappers.length != memo.wrappers.length ||
        _enclosingListOrdered.length != memo.enclosingListOrdered.length ||
        _blockCount + memo.blocks > budgets.maxHtmlBlocks ||
        _inlineCount + memo.inlines > budgets.maxHtmlInlines ||
        !_itemsFit(memo.items, memo.capsItems ? memo.itemsBefore : null)) {
      return false;
    }
    for (int i = 0; i < memo.wrappers.length; i++) {
      if (_activeWrappers[i] != memo.wrappers[i]) {
        return false;
      }
    }
    for (int i = 0; i < memo.enclosingListOrdered.length; i++) {
      if (_enclosingListOrdered[i] != memo.enclosingListOrdered[i]) {
        return false;
      }
    }
    return true;
  }

  /// Whether an earlier conversion that admitted [items] list items stands
  /// here under `MarkdownBudgets.maxHtmlListItems`: where the budget has room
  /// for them, or, when it refused the conversion an item after [cappedAfter]
  /// others, after as many.
  bool _itemsFit(int items, int? cappedAfter) => cappedAfter == null
      ? _listItemCount + items <= budgets.maxHtmlListItems
      : _listItemCount == cappedAfter;

  /// Starts recording the conversion of a unit that appends to [out], or
  /// answers `null` when a budget refused a node or a first fragment is
  /// pending.
  _FoldUnitRecording? _beginFoldUnit(List<MarkdownBlockNode> out) {
    if (_stopped || _foldFirstFragment != null) {
      return null;
    }
    final _FoldUnitRecording recording = _FoldUnitRecording(
      outLength: out.length,
      admittedSlots: _admittedSlots,
      pendingSpaceSlots: _pendingSpaceSlots,
      settled: _admittedSlots == _openSlots.length && _pendingSpaceSlots == 0,
      blockCount: _blockCount,
      inlineCount: _inlineCount,
      itemCount: _listItemCount,
      capsItems: _capsItems,
      headingElements: _headingElementByIdentity?.length ?? 0,
      nestedIds: _nestedIdCounter,
      nestedInMemos: _nestedInMemos,
      footnoteTouches: _footnoteTouches,
      maxUlDepth: _unitMaxUl,
      maxOlDepth: _unitMaxOl,
      hasHeadings: _unitHasHeadings,
      hasCustomHeadingSlugs: _unitHasCustomSlugs,
      holdsIds: _holdsIds,
      wrappers: List<HtmlWrapperEntry>.of(_activeWrappers),
      headingLevel: _activeHeadingLevel,
      ulDepth: _ulDepth,
      olDepth: _olDepth,
      enclosingListOrdered: List<bool>.of(_enclosingListOrdered),
    );
    // What the unit itself reaches is recorded apart from what came before.
    _unitMaxUl = _ulDepth;
    _unitMaxOl = _olDepth;
    _unitHasHeadings = false;
    _unitHasCustomSlugs = false;
    _holdsIds = false;
    _capsItems = false;
    return recording;
  }

  /// Ends [recording], the conversion of [elem], recording its memo when
  /// no budget refused a node inside it, and, when it admitted a node,
  /// every open container held its slot and no white space waited for one
  /// before it and after it.
  void _endFoldUnit(
    HtmlElement elem,
    _FoldUnitRecording recording,
    List<MarkdownBlockNode> out,
  ) {
    final int maxUl = _unitMaxUl;
    final int maxOl = _unitMaxOl;
    final bool hasHeadings = _unitHasHeadings;
    final bool hasCustom = _unitHasCustomSlugs;
    final bool holdsIds = _holdsIds;
    final bool capsItems = _capsItems;
    // The unit around this one reached what this one did.
    if (recording.maxUlDepth > _unitMaxUl) {
      _unitMaxUl = recording.maxUlDepth;
    }
    if (recording.maxOlDepth > _unitMaxOl) {
      _unitMaxOl = recording.maxOlDepth;
    }
    _unitHasHeadings = recording.hasHeadings || hasHeadings;
    _unitHasCustomSlugs = recording.hasCustomHeadingSlugs || hasCustom;
    _holdsIds = recording.holdsIds || holdsIds;
    _capsItems = recording.capsItems || capsItems;
    final bool admits =
        _blockCount != recording.blockCount ||
        _inlineCount != recording.inlineCount ||
        _admittedSlots != recording.admittedSlots ||
        _pendingSpaceSlots != recording.pendingSpaceSlots;
    if (_stopped ||
        _footnoteTouches != recording.footnoteTouches ||
        out.length < recording.outLength ||
        (admits &&
            (!recording.settled ||
                _admittedSlots != _openSlots.length ||
                _pendingSpaceSlots != 0))) {
      return;
    }
    final Map<Object, HtmlElement>? bound = _headingElementByIdentity;
    if (hasHeadings ||
        hasCustom ||
        (bound != null && bound.length > recording.headingElements)) {
      // A heading the unit converts takes its slug, and its binding to
      // the element it came from, in the conversion's order, which a memo
      // does not replay: such a unit converts again.
      return;
    }
    final List<MarkdownBlockNode> parts = List<MarkdownBlockNode>.unmodifiable(
      out.sublist(recording.outLength),
    );
    final Set<MarkdownBlockNode>? units = _foldUnits;
    final Set<MarkdownBlockNode>? originals = _foldOriginals;
    final Map<Object, HtmlElement>? headings = _headingElementByIdentity;
    final List<(Object, HtmlElement)> headingElements = headings == null
        ? const <(Object, HtmlElement)>[]
        : <(Object, HtmlElement)>[
            for (final MapEntry<Object, HtmlElement> entry
                in headings.entries.skip(recording.headingElements))
              (entry.key, entry.value),
          ];
    int overLineEndFrom = parts.length;
    while (overLineEndFrom > 0 &&
        _isOverAddedLineEnd(parts[overLineEndFrom - 1].span)) {
      overLineEndFrom--;
    }
    // A later conversion reads the unit through its memo, which makes no
    // id.
    _nestedInMemos =
        recording.nestedInMemos + _nestedIdCounter - recording.nestedIds;
    elem._foldMemo = _FoldUnitMemo(
      admits: admits,
      parts: parts,
      units: <bool>[
        for (final MarkdownBlockNode part in parts)
          units?.contains(part) ?? false,
      ],
      originals: <bool>[
        for (final MarkdownBlockNode part in parts)
          originals?.contains(part) ?? false,
      ],
      overLineEndFrom: overLineEndFrom,
      blocks: _blockCount - recording.blockCount,
      inlines: _inlineCount - recording.inlineCount,
      items: _listItemCount - recording.itemCount,
      itemsBefore: recording.itemCount,
      capsItems: capsItems,
      maxUlDepth: maxUl,
      maxOlDepth: maxOl,
      hasHeadings: hasHeadings,
      hasCustomHeadingSlugs: hasCustom,
      holdsIds: holdsIds,
      headingElements: headingElements,
      wrappers: recording.wrappers,
      headingLevel: recording.headingLevel,
      ulDepth: recording.ulDepth,
      olDepth: recording.olDepth,
      enclosingListOrdered: recording.enclosingListOrdered,
      movable: _FoldUnitMemo._movableParts(parts, headingElements),
    );
  }

  /// The children the container [mark] records held before the run, which
  /// its node keeps: as the fold layer holds them, or [own]'s first
  /// [_MarkdownBlockMark.prefixCount].
  List<MarkdownBlockNode> _foldKept(
    _MarkdownBlockMark mark,
    List<MarkdownBlockNode> own,
  ) {
    final List<MarkdownBlockNode> kept =
        _foldKeptChildren?[mark.block] ?? own.take(mark.prefixCount).toList();
    mark.keptCount = kept.length;
    return kept;
  }

  /// In a fold conversion, the tight item's paragraph whose first fragment
  /// the next paragraph of inline content is, from its marker
  /// ([_firstFragmentOf]) to the next block, or `null`.
  ParagraphNode? _foldFirstFragment;

  /// Enclosing inline wrappers currently being distributed over block children.
  final List<HtmlWrapperEntry> _activeWrappers = <HtmlWrapperEntry>[];

  /// Enclosing heading level while distributing non-leading children of an
  /// `<h1>`–`<h6>` element that contains block descendants.
  int? _activeHeadingLevel;

  /// Maps each created [HeadingNode]'s [MarkdownBlockNode.contentIdentity] to
  /// its originating [HtmlElement] so [convertRoot] can record child-index
  /// heading binding paths.
  Map<Object, HtmlElement>? _headingElementByIdentity;

  /// In a fold conversion, the Markdown headings it makes no heading of
  /// ([_absorbHeadings]), in the conversion's order, and those left out where a
  /// budget stopped it after them.
  final List<AbsorbedHeading> _absorbedHeadings = <AbsorbedHeading>[];

  /// Whether such a heading element was met, Markdown's or HTML's:
  /// the resolution of the Markdown layer numbered it among the headings,
  /// where the document the run makes may hold no heading for it.
  bool _absorbsHeadings = false;

  /// Records the heading elements of [nodes] in a fold conversion that makes no
  /// heading of them: content that converts to inlines, or that a budget for
  /// list items, table rows or table columns leaves out. A heading with a tree
  /// of its own is written from that, without an anchor.
  void _absorbHeadings(List<HtmlNode> nodes) {
    if (_fold && _recordHeadings(nodes, null)) {
      // A memo does not replay the record, so the unit converts again.
      _unitHasHeadings = true;
      _stretchHeadings = true;
    }
  }

  /// Records the headings of a fold conversion a budget stopped that
  /// [blocks], the blocks it made of the children of [home], leave out from
  /// [start], where its run starts: the export writes the whole run.
  void _recordOmittedHeadings(
    HtmlElement home,
    List<MarkdownBlockNode> blocks,
    int start,
  ) {
    final Set<int> held = <int>{
      for (final AbsorbedHeading absorbed in _absorbedHeadings)
        absorbed.startOffset,
    };
    void collect(MarkdownBlockNode node, int offsetDelta, int lineDelta) {
      if (node is HeadingNode) {
        held.add(node.span.startOffset + offsetDelta);
      } else if (holdsChildBlockLists(node)) {
        forEachChildBlockListWithDeltas(node, offsetDelta, lineDelta, (
          List<MarkdownBlockNode> children,
          int childOffsetDelta,
          int childLineDelta,
        ) {
          for (final MarkdownBlockNode child in children) {
            collect(child, childOffsetDelta, childLineDelta);
          }
        });
      }
    }

    for (final MarkdownBlockNode node in blocks) {
      collect(node, 0, 0);
    }
    _recordHeadings(
      home.children,
      (int offset) => offset >= start && !held.contains(offset),
    );
  }

  /// Records the heading elements inside [nodes], those alone that start
  /// where [wanted] says when it is given, and answers whether there is one.
  bool _recordHeadings(List<HtmlNode> nodes, bool Function(int)? wanted) {
    bool found = false;
    void block(MarkdownBlockNode node, int offsetDelta, int lineDelta) {
      if (node is HeadingNode) {
        final int startOffset = node.span.startOffset + offsetDelta;
        if (wanted == null || wanted(startOffset)) {
          found = true;
          _absorbedHeadings.add((startOffset: startOffset, heading: node));
        }
      } else if (holdsChildBlockLists(node)) {
        forEachChildBlockListWithDeltas(node, offsetDelta, lineDelta, (
          List<MarkdownBlockNode> children,
          int childOffsetDelta,
          int childLineDelta,
        ) {
          for (final MarkdownBlockNode child in children) {
            block(child, childOffsetDelta, childLineDelta);
          }
        });
      }
    }

    void walk(List<HtmlNode> nodes) {
      for (final HtmlNode node in nodes) {
        if (node is! HtmlElement) {
          continue;
        }
        final MarkdownBlockNode? whole = _wholeMarkdownBlockOf(node);
        if (whole != null) {
          block(whole, 0, 0);
          continue;
        }
        if (_isHeadingTagId(node.tagId) &&
            (wanted == null || wanted(node.literalStart))) {
          found = true;
        }
        walk(node.children);
      }
    }

    walk(nodes);
    if (found) {
      _absorbsHeadings = true;
    }
    return found;
  }

  /// Memoizes whether a non-block [HtmlElement] contains a structural block
  /// descendant so distribution checks stay linear.
  Map<HtmlElement, bool>? _containsBlockCache;

  /// The `ul` and `ol` elements open around the list being converted.
  int _ulDepth = 0;
  int _olDepth = 0;

  /// Ordered flags of enclosing HTML lists so a standalone `<li>` inherits the
  /// nearest enclosing list's kind (`false` when none).
  final List<bool> _enclosingListOrdered = <bool>[];

  /// The deepest [_ulDepth] and [_olDepth] the conversion reached
  /// ([ResolvedHtmlFragment.maxUlDepth], [ResolvedHtmlFragment.maxOlDepth]).
  int _maxUlDepth = 0;
  int _maxOlDepth = 0;

  /// What the unit being converted reached on its own
  /// ([_beginFoldUnit]): the deepest lists, and whether it made a heading
  /// or one whose slug a heading group's text gives.
  int _unitMaxUl = 0;
  int _unitMaxOl = 0;
  bool _unitHasHeadings = false;
  bool _unitHasCustomSlugs = false;

  /// Whether the unit being converted, or the conversion outside every
  /// unit, holds a node [_foldNextId] gave its id, here or in the earlier
  /// conversion a memo or a flow list's record is from.
  bool _holdsIds = false;

  /// What the conversion reached since the last mark of the flow list
  /// being recorded ([_FlowRecord]): the deepest lists it entered, and
  /// whether it made a heading.
  int _stretchUl = 0;
  int _stretchOl = 0;
  bool _stretchHeadings = false;

  /// The block and inline slots the conversion has admitted, which
  /// `MarkdownBudgets.maxHtmlBlocks` and `MarkdownBudgets.maxHtmlInlines`
  /// bound. [_admit] alone adds to them.
  int _blockCount = 0;
  int _inlineCount = 0;
  int _listItemCount = 0;

  /// Whether `MarkdownBudgets.maxHtmlListItems` refused an item since the
  /// unit being converted began, or the conversion outside every unit: what
  /// it then makes depends on how many items came before it.
  bool _capsItems = false;
  int _nestedIdCounter = 0;

  /// How many of the nested ids made ([_nestedIdCounter]) were made inside
  /// units whose memo was recorded: the rest a later conversion of the
  /// same tree makes again.
  int _nestedInMemos = 0;

  /// The nested ids a later conversion of the same tree makes again.
  int get _nestedOutsideMemos => _nestedIdCounter - _nestedInMemos;

  /// Whether a budget refused a node. Once set, every admission is refused
  /// and every walker returns, so the conversion holds the part of the
  /// fragment before the refused node, in document order.
  bool _stopped = false;

  /// The slot each container open around the node being converted takes,
  /// outermost first: `0` for a block container, the inlines an inline
  /// container takes otherwise (two for an element written as a raw tag
  /// pair).
  final List<int> _openSlots = <int>[];

  /// How many of [_openSlots], from the outermost, hold their slot. A
  /// container takes its slot when the first node inside it is admitted,
  /// just before that node, so a container that keeps nothing takes none
  /// and refuses nothing.
  int _admittedSlots = 0;

  /// The inline slots of the white space the running inline build holds
  /// with no slot yet: collapsible white-space text, and inline containers
  /// that hold only such text. The next node the build admits takes them
  /// first, as the white space then sits between drawn content; the build's
  /// end drops them, as white space that ends a build draws nothing. So
  /// white space never takes the last slot, and is never the node a budget
  /// refuses.
  int _pendingSpaceSlots = 0;

  /// Opens a container taking [slot] (as [_openSlots] records it) around
  /// the nodes converted until [_closeContainer] closes it, and returns its
  /// depth.
  int _openContainer(int slot) {
    _openSlots.add(slot);
    return _openSlots.length - 1;
  }

  /// Closes the container [_openContainer] opened at [depth], the innermost
  /// one open, and returns whether it holds its slot.
  bool _closeContainer(int depth) {
    assert(depth == _openSlots.length - 1, 'containers close innermost first');
    _openSlots.removeLast();
    if (_admittedSlots > depth) {
      _admittedSlots = depth;
      return true;
    }
    return false;
  }

  /// Admits one block: see [_admit].
  bool _admitBlock() => _admit(blocks: 1, inlines: 0);

  /// Admits [count] inlines: see [_admit].
  bool _admitInline([int count = 1]) => _admit(blocks: 0, inlines: count);

  /// Admits the open containers that hold no slot yet, outermost first,
  /// the white space before the node ([_pendingSpaceSlots]), then [blocks]
  /// blocks and [inlines] inlines of a node the caller emits once this
  /// returns `true`, and knows to be non-empty.
  ///
  /// The first slot past a budget sets [_stopped] and refuses; after that
  /// every call refuses.
  bool _admit({required int blocks, required int inlines}) {
    if (_stopped) {
      return false;
    }
    final int maxBlocks = budgets.maxHtmlBlocks;
    final int maxInlines = budgets.maxHtmlInlines;
    inlines += _pendingSpaceSlots;
    _pendingSpaceSlots = 0;
    while (_admittedSlots < _openSlots.length) {
      final int slot = _openSlots[_admittedSlots];
      if (slot == 0) {
        if (_blockCount >= maxBlocks) {
          _stopped = true;
          return false;
        }
        _blockCount++;
      } else {
        if (_inlineCount + slot > maxInlines) {
          _stopped = true;
          return false;
        }
        _inlineCount += slot;
      }
      _admittedSlots++;
    }
    if (_blockCount + blocks > maxBlocks ||
        _inlineCount + inlines > maxInlines) {
      _stopped = true;
      return false;
    }
    _blockCount += blocks;
    _inlineCount += inlines;
    return true;
  }

  /// Whether a block container that closed holding its slot when
  /// [admitted] is emitted: it is when it holds [hasContent], and, while
  /// no budget refused a node, when it is [keptEmpty]. One that is not
  /// emitted gives its slot back.
  bool _keepBlockContainer(
    bool admitted, {
    required bool hasContent,
    bool keptEmpty = false,
  }) {
    if (hasContent || (keptEmpty && !_stopped)) {
      return admitted || _admitBlock();
    }
    if (admitted) {
      _returnBlockSlot();
    }
    return false;
  }

  /// Whether an inline container taking [slot] inlines, that closed
  /// holding its slot when [admitted], is emitted: it is when it holds
  /// [hasContent], and, while no budget refused a node, when it is
  /// [keptEmpty].
  ///
  /// A container holds its slot once a node inside it is admitted, so one
  /// that holds its slot and no content had its first node refused, and
  /// one that holds content without its slot holds only white space waiting
  /// for a slot ([_pendingSpaceSlots]): unless it is drawn with no content,
  /// it waits with that white space.
  bool _keepInlineContainer(
    bool admitted,
    int slot, {
    required bool hasContent,
    bool keptEmpty = false,
  }) {
    if (admitted) {
      assert(hasContent || _stopped, 'an admitted node is kept');
      return hasContent;
    }
    if (_stopped || !(hasContent || keptEmpty)) {
      return false;
    }
    if (!keptEmpty) {
      _pendingSpaceSlots += slot;
      return true;
    }
    return _admitInline(slot);
  }

  /// Admits a text node holding [text] that the caller emits once this
  /// returns `true`. Collapsible white space ([isWhiteSpace] when the
  /// caller already knows) outside preserved code takes no slot until a
  /// later node of the inline build is admitted ([_pendingSpaceSlots]).
  bool _admitText(String text, {bool? isWhiteSpace}) {
    if (_stopped) {
      return false;
    }
    if ((isWhiteSpace ?? _isAllCollapsibleWhitespace(text)) &&
        !_hasActiveCodePreserveWrapper()) {
      _pendingSpaceSlots++;
      return true;
    }
    return _admitInline();
  }

  /// Gives back the slot of a block container that took one and emits no
  /// node of its own, while no budget has refused a node.
  void _returnBlockSlot() {
    if (!_stopped) {
      _blockCount--;
    }
  }

  /// The id of a node the run adds at a Markdown container's level.
  String _nextFoldNodeId() {
    _holdsIds = true;
    return _foldNextId!();
  }

  String _nextNestedBlockId(String prefix) {
    final int id = _nestedIdCounter++;
    return '$prefix-b$id';
  }

  SourceSpan _spanForLiteralRange(
    int start,
    int end,
    int startLineDelta,
    int endLineDelta,
  ) {
    final SourceSpan? openSpan = openBlockSpan;
    if (openSpan != null) {
      final int eOff = end >= start ? end : start;
      final SourceSpan? holder = _inlineLines;
      final int Function(int offset)? lineOf = openBlockLineOf;
      final int sLine;
      final int eLine;
      if (holder != null) {
        sLine = holder.startLine;
        eLine = holder.endLine;
      } else if (lineOf != null) {
        // A block with no source of its own is on the line of what stands
        // before it, which it ends with, whether or not a line follows.
        sLine = lineOf(
          eOff == start && start > openSpan.startOffset ? start - 1 : start,
        );
        eLine = eOff > start ? lineOf(eOff - 1) : sLine;
      } else {
        sLine = openSpan.startLine;
        eLine = openSpan.endLine;
      }
      final int first = sLine.clamp(openSpan.startLine, openSpan.endLine);
      final int last = eLine.clamp(first, openSpan.endLine);
      final int? addedLineEnd = _addedLineEnd;
      final SourceSpan span = createUncheckedSpan(
        startOffset: _inSource(start, addedLineEnd),
        endOffset: _inSource(eOff, addedLineEnd),
        startLine: first,
        endLine: last,
      );
      if (addedLineEnd != null && eOff > addedLineEnd) {
        (_spansOverAddedLineEnd ??= Set<SourceSpan>.identity()).add(span);
      }
      return span;
    }
    final _HtmlLiteralSpans? spans = this.spans;
    if (spans == null) {
      return SourceSpan.zero;
    }
    final int sOff = start;
    final int eOff = end >= sOff ? end : sOff;
    final SourceSpan? holder = _inlineLines;
    if (holder != null) {
      return spans.spanOnLines(sOff, eOff, holder.startLine, holder.endLine);
    }
    final int sLine = startLineDelta;
    final int eLine = endLineDelta >= sLine ? endLineDelta : sLine;
    return spans.spanOf(sOff, eOff, sLine, eLine);
  }

  SourceSpan _spanForElement(HtmlElement elem) => _spanForLiteralRange(
    elem.literalStart,
    elem.literalEnd,
    elem.startLineDelta,
    elem.endLineDelta,
  );

  SourceSpan _spanForTextNode(HtmlText node) => _spanForLiteralRange(
    node.literalStart,
    node.literalEnd,
    node.startLineDelta,
    node.endLineDelta,
  );

  SourceSpan _spanForNode(HtmlNode node) => _spanForLiteralRange(
    node.literalStart,
    node.literalEnd,
    node.startLineDelta,
    node.endLineDelta,
  );

  bool _isBlockLevelSkippedTag(_HtmlSkippedTag marker) =>
      (_htmlTagFactsOf(marker.tagId) & _phrasingFact) == 0;

  void _appendSkippedWordBoundary(
    _HtmlSkippedTag marker,
    List<MarkdownInlineNode> out,
  ) {
    if (!_isBlockLevelSkippedTag(marker) || out.isEmpty || _stopped) {
      return;
    }
    if (_inlineEndsWithBoundarySpace(out.last)) {
      return;
    }
    final SourceSpan markerSpan = _spanForNode(marker);
    if (!_admitText(' ', isWhiteSpace: true)) {
      return;
    }
    out.add(
      markerSpan == SourceSpan.zero
          ? const TextNode(' ')
          : TextNode(' ', span: markerSpan),
    );
  }

  TextNode _buildTextNode(
    String text,
    int literalStart,
    int literalEnd,
    int startLineDelta,
    int endLineDelta,
  ) {
    String? written;
    if (literalEnd <= _literalEnd &&
        _literalHoldsAmpersand(literalStart, literalEnd)) {
      final String candidate = _literalRange(literalStart, literalEnd);
      if (candidate != text &&
          decodeRawHtmlText(
                candidate,
                _profile,
                attribute: false,
                controlFree: controlFree,
              ) ==
              text) {
        written = candidate;
      }
    }
    final _HtmlLiteralSpans? spans = this.spans;
    final TextNode node = TextNode(
      written ?? text,
      span: !_tracksSpans
          ? SourceSpan.zero
          : _spanForLiteralRange(
              literalStart,
              literalEnd,
              startLineDelta,
              endLineDelta,
            ),
    );
    if (written != null) {
      final Map<TextNode, String> map = _decodedTextForWritten ??=
          Map<TextNode, String>.identity();
      map[node] = text;
    }
    if (spans != null && spans.map.segs != null) {
      final Map<TextNode, _MappedTextRange> ranges = _mappedTextRanges ??=
          Map<TextNode, _MappedTextRange>.identity();
      ranges[node] = (start: literalStart, end: literalEnd);
    }
    return node;
  }

  TextNode _buildTextSliceNode(
    String sliceText,
    HtmlText sourceNode,
    int sliceStart,
    int sliceEnd,
    List<int>? entityEdits,
    bool exactWrittenMatch,
  ) {
    final _HtmlLiteralSpans? spans = this.spans;
    if (!_tracksSpans && entityEdits == null) {
      return TextNode(sliceText);
    }
    final ({int start, int end, SourceSpan span}) mapped = _mapTextSlice(
      sourceNode,
      sliceStart,
      sliceEnd,
      entityEdits,
      exactWrittenMatch,
    );
    String? written;
    if (entityEdits != null &&
        exactWrittenMatch &&
        mapped.end <= _literalEnd &&
        _literalHoldsAmpersand(mapped.start, mapped.end)) {
      final String candidate = _literalRange(mapped.start, mapped.end);
      if (candidate != sliceText &&
          decodeRawHtmlText(
                candidate,
                _profile,
                attribute: false,
                controlFree: controlFree,
              ) ==
              sliceText) {
        written = candidate;
      }
    }
    final TextNode node = TextNode(written ?? sliceText, span: mapped.span);
    if (written != null) {
      final Map<TextNode, String> map = _decodedTextForWritten ??=
          Map<TextNode, String>.identity();
      map[node] = sliceText;
    }
    if (spans != null && spans.map.segs != null) {
      final Map<TextNode, _MappedTextRange> ranges = _mappedTextRanges ??=
          Map<TextNode, _MappedTextRange>.identity();
      ranges[node] = (start: mapped.start, end: mapped.end);
    }
    return node;
  }

  /// The span of the literal range [subStart] to [subEnd] (exclusive) inside
  /// [node]: during an inline build on its holder's lines, and outside one,
  /// where the range is a block's own source, on the lines the range covers.
  SourceSpan _spanForTextSubRange(HtmlText node, int subStart, int subEnd) {
    if (openBlockSpan != null) {
      return _spanForLiteralRange(subStart, subEnd, 0, 0);
    }
    final _HtmlLiteralSpans? spans = this.spans;
    if (spans == null) {
      return SourceSpan.zero;
    }
    final SourceSpan? holder = _inlineLines;
    if (holder != null) {
      return spans.spanOnLines(
        subStart,
        subEnd,
        holder.startLine,
        holder.endLine,
      );
    }
    final int nodeEndDelta = node.endLineDelta;
    int startDelta = node.startLineDelta;
    if (startDelta == nodeEndDelta) {
      return spans.spanOf(subStart, subEnd, startDelta, startDelta);
    }
    final int litLen = _literalEnd;
    for (int i = node.literalStart; i < subStart && i < litLen; i++) {
      if (_literalUnitAt(i) == 0x0A) {
        startDelta++;
      }
    }
    int endDelta = startDelta;
    final int lineEndLimit = subEnd > subStart ? subEnd - 1 : subEnd;
    for (int i = subStart; i < lineEndLimit && i < litLen; i++) {
      if (_literalUnitAt(i) == 0x0A) {
        endDelta++;
      }
    }
    if (endDelta > nodeEndDelta) {
      endDelta = nodeEndDelta;
    }
    return spans.spanOf(subStart, subEnd, startDelta, endDelta);
  }

  ({int start, int end, SourceSpan span}) _mapTextSlice(
    HtmlText sourceNode,
    int sliceStart,
    int sliceEnd,
    List<int>? entityEdits,
    bool exactWrittenMatch,
  ) {
    final int litStart = sourceNode.literalStart;
    final int litEnd = sourceNode.literalEnd;
    if (entityEdits != null && exactWrittenMatch) {
      final int subStart =
          litStart + _mapDecodedStartToWritten(sliceStart, entityEdits);
      final int subEnd =
          litStart + _mapDecodedEndToWritten(sliceEnd, entityEdits);
      return (
        start: subStart,
        end: subEnd,
        span: !_tracksSpans
            ? SourceSpan.zero
            : _spanForTextSubRange(sourceNode, subStart, subEnd),
      );
    }
    if (exactWrittenMatch && entityEdits == null) {
      final int subStart = litStart + sliceStart;
      final int subEnd = litStart + sliceEnd;
      return (
        start: subStart,
        end: subEnd,
        span: !_tracksSpans
            ? SourceSpan.zero
            : _spanForTextSubRange(sourceNode, subStart, subEnd),
      );
    }
    return (
      start: litStart,
      end: litEnd,
      span: !_tracksSpans ? SourceSpan.zero : _spanForTextNode(sourceNode),
    );
  }

  SourceSpan _spanForNodes(List<HtmlNode> nodes) {
    if (!_tracksSpans || nodes.isEmpty) {
      return SourceSpan.zero;
    }
    int firstIdx = 0;
    while (firstIdx < nodes.length) {
      final HtmlNode n = nodes[firstIdx];
      if (n is HtmlText && _isAllCollapsibleWhitespace(n.text)) {
        firstIdx++;
      } else {
        break;
      }
    }
    if (firstIdx >= nodes.length) {
      firstIdx = 0;
    }
    int lastIdx = nodes.length - 1;
    while (lastIdx > firstIdx) {
      final HtmlNode n = nodes[lastIdx];
      if (n is HtmlText && _isAllCollapsibleWhitespace(n.text)) {
        lastIdx--;
      } else {
        break;
      }
    }
    final HtmlNode first = nodes[firstIdx];
    final HtmlNode last = nodes[lastIdx];
    final int sOff = first.literalStart;
    final int eOff = last.literalEnd >= sOff ? last.literalEnd : sOff;
    final int sLine = first.startLineDelta;
    final int eLine = last.endLineDelta >= sLine ? last.endLineDelta : sLine;
    final _HtmlLiteralSpans? spans = this.spans;
    if (spans == null) {
      return _spanForLiteralRange(sOff, eOff, sLine, eLine);
    }
    return spans.spanOf(sOff, eOff, sLine, eLine);
  }

  String? _cleanAttrText(String? raw) {
    if (raw == null) {
      return null;
    }
    return _nonEmptyOrNull(raw);
  }

  /// The anchor the author `id` of [element] names under `resolveHtml`
  /// ([githubAuthorIdOf]), or `null` when it names none.
  String? _extractCleanId(HtmlElement element) =>
      _authorIdOf(element.attr('id'));

  /// The anchor the author `name` of [element], an `a`, names under
  /// `resolveHtml` ([githubAuthorIdOf]), or `null` when it names none: a
  /// browser's fragment lookup reads `name` on an `a` alone, so the view
  /// records no anchor for `name` on any other element.
  String? _extractCleanName(HtmlElement element) =>
      _authorIdOf(element.attr('name'));

  String? _authorIdOf(String? raw) {
    if (raw == null) {
      return null;
    }
    final String id = githubAuthorIdOf(
      raw,
      lowercase: lowercasesAuthorIds(options),
      controlFree: controlFree,
    );
    return id.isEmpty ? null : id;
  }

  TableAlignment _elemAlignment(HtmlElement element) =>
      _extractAlignment(element, resolveHtml: _resolveHtml);

  /// The direction a block home records for [element]: its `dir` under
  /// `resolveHtml`, and none with `resolveHtml` off, which records no
  /// direction.
  HtmlDirection _blockDirection(HtmlElement element) =>
      _resolveHtml ? _elemDirection(element) : HtmlDirection.none;

  /// The scope of the one aligned block a `p` that keeps its own `align` or
  /// `dir` wraps its [childCount] converted blocks in under
  /// `resolveHtml`: [AlignedBlockScope.presentation] over the element's one
  /// node, [AlignedBlockScope.container] over several.
  static AlignedBlockScope _presentedScope(int childCount) => childCount == 1
      ? AlignedBlockScope.presentation
      : AlignedBlockScope.container;

  /// Whether [element] is a `th` or a `td`.
  bool _isTableCellElement(HtmlElement element) {
    final String name = _nameOf(element);
    return name == 'th' || name == 'td';
  }

  /// Whether [node], a child of a `tr` that is not a `th` or `td`, is a
  /// child tree construction leaves in a row: a marker, or a text of HTML
  /// white space.
  ///
  /// HTML5's row and table insertion modes place every other node before
  /// the table, except `style`, `script`, `template`, a hidden `input` and
  /// `form`. The token list of `resolveHtml: false` drops those five with
  /// their content. Under `resolveHtml: true` the sanitizer removes or
  /// unwraps them, and an unwrap or a dropped marker in a row has the tree
  /// read a second time, which places what it leaves before the table.
  bool _isRowFiller(HtmlNode node) => switch (node) {
    _HtmlSkippedTag() => true,
    HtmlText(:final String text) => HtmlTreeBuilder._isAllHtmlWhitespace(text),
    HtmlElement() => false,
  };

  /// The aligned block an element whose own `align` (or, under
  /// `resolveHtml: false`, its `text-align` style) reads [align], or whose
  /// `dir` reads [direction], wraps [children] in, as [scope].
  ///
  /// The explicit-alignment bit is set when [align] is not none, so a `div`
  /// scope equals the public [AlignedBlockNode] of that alignment.
  AlignedBlockNode _alignedByAttribute({
    required TableAlignment align,
    required List<MarkdownBlockNode> children,
    required SourceSpan span,
    required String idPrefix,
    AlignedBlockScope scope = AlignedBlockScope.div,
    HtmlDirection direction = HtmlDirection.none,
  }) => createFrozenAlignedBlockNode(
    blockId: _nextNestedBlockId(idPrefix),
    alignment: align,
    hasExplicitAlign: align != TableAlignment.none,
    children: children,
    anchorId: null,
    span: span,
    scope: scope,
    direction: direction,
  );

  bool _containsBlockDescendant(HtmlElement elem) {
    final Map<HtmlElement, bool>? cache = _containsBlockCache;
    if (cache != null) {
      final bool? cached = cache[elem];
      if (cached != null) {
        return cached;
      }
    }
    bool found = false;
    // The children are read one at a time, so a child found early leaves
    // the children a convergence gained untaken.
    final int count = elem._childCount;
    for (int i = 0; i < count; i++) {
      final HtmlNode child = elem._childAt(i);
      if (child is HtmlElement) {
        if (_isStructuralBlockTag(child.tagId) ||
            _isFoldPart(child) ||
            _containsBlockDescendant(child)) {
          found = true;
          break;
        }
      }
    }
    (_containsBlockCache ??= Map<HtmlElement, bool>.identity())[elem] = found;
    return found;
  }

  /// In a fold conversion, whether [node] is an element a Markdown block's
  /// tag opened ([markdownBlockOfHtmlElement]): a block of its own, which
  /// maps back to that block.
  bool _isFoldPart(HtmlNode node) =>
      _fold &&
      node is HtmlElement &&
      node._isMarkdownOrigin &&
      !(node._blockMark?.firstFragment ?? true) &&
      !_isBackref(node);

  /// In a fold conversion, the tight item's paragraph whose first fragment
  /// [node] marks ([HtmlTreeBuilder._markFirstFragment]), or `null`.
  ParagraphNode? _firstFragmentOf(HtmlNode node) {
    if (!_fold || node is! HtmlElement || !node._isMarkdownOrigin) {
      return null;
    }
    final _MarkdownBlockMark? mark = node._blockMark;
    if (mark == null || !mark.firstFragment) {
      return null;
    }
    return mark.block as ParagraphNode;
  }

  bool _shouldDistributeInlineElement(HtmlElement elem) {
    if (_isStructuralBlockTag(elem.tagId) || _isFoldPart(elem)) {
      return false;
    }
    if (_resolveHtml) {
      return _containsBlockDescendant(elem);
    }
    return elem.tagId == _HtmlTag.a.index && _containsBlockDescendant(elem);
  }

  bool _hasActiveLinkWrapper() {
    for (int i = 0; i < _activeWrappers.length; i++) {
      if (_activeWrappers[i].kind == HtmlWrapperKind.link) {
        return true;
      }
    }
    return false;
  }

  /// Whether an active wrapper is an element whose content GitHub reads
  /// with no autolinks and no math. A [HtmlWrapperKind.span] entry is none:
  /// the one an `<a>` with no link adds for its direction alone stands for
  /// no link.
  bool _hasActiveSkipTagWrapper() {
    for (int i = 0; i < _activeWrappers.length; i++) {
      final HtmlWrapperEntry entry = _activeWrappers[i];
      if (entry.kind != HtmlWrapperKind.span &&
          githubAutolinkSkipTags.contains(entry.tagName)) {
        return true;
      }
    }
    return false;
  }

  bool _hasActiveCodePreserveWrapper() {
    for (int i = 0; i < _activeWrappers.length; i++) {
      final String tag = _activeWrappers[i].tagName;
      if (tag == 'code' || (_resolveHtml && tag == 'tt')) {
        return true;
      }
    }
    return false;
  }

  bool _hasActiveEmojiSkipWrapper() {
    for (int i = 0; i < _activeWrappers.length; i++) {
      if (isEmojiSkipHtmlTag(_activeWrappers[i].tagName)) {
        return true;
      }
    }
    return false;
  }

  bool _canScanRawHtmlDollarMath({required bool skipMath}) =>
      _resolveHtml &&
      options.math &&
      options.mathSyntax.readsGithubForms &&
      !skipMath &&
      !_hasActiveSkipTagWrapper();

  /// The entry [elem] adds to the active wrappers while the blocks it holds
  /// convert, and the anchor it gives them.
  ///
  /// Under `resolveHtml` every entry records the element's `dir`, and an
  /// `<a>` with a valid `dir` and no link, which adds no link entry, adds a
  /// [HtmlWrapperKind.span] entry, so the blocks it is distributed over keep
  /// its direction.
  ({HtmlWrapperEntry? entry, String? anchorId}) _wrapperInfoFor(
    HtmlElement elem,
  ) {
    final String tag = _nameOf(elem);
    final HtmlDirection direction = _blockDirection(elem);
    if (tag == 'a') {
      final String? id = _resolveHtml ? _extractCleanId(elem) : null;
      final String? name = _resolveHtml ? _extractCleanName(elem) : null;
      final String? anchorId = _resolveHtml
          ? (id ?? name)
          : _extractAnchorId(elem);
      final _HtmlLinkContext? linkCtx = _extractLinkContext(
        elem,
        anchorId: id,
        anchorName: name,
      );
      final HtmlWrapperEntry? entry = linkCtx != null
          ? HtmlWrapperEntry(
              kind: HtmlWrapperKind.link,
              tagName: 'a',
              destination: linkCtx.destination,
              title: linkCtx.title,
              isBlocked: linkCtx.isBlocked,
              direction: direction,
            )
          : direction != HtmlDirection.none
          ? HtmlWrapperEntry(
              kind: HtmlWrapperKind.span,
              tagName: 'a',
              direction: direction,
            )
          : null;
      return (entry: entry, anchorId: anchorId);
    }
    final String? anchorId = _resolveHtml ? _extractCleanId(elem) : null;
    final HtmlWrapperKind kind = switch (tag) {
      'b' || 'strong' => HtmlWrapperKind.bold,
      'i' || 'em' || 'cite' || 'dfn' => HtmlWrapperKind.italic,
      'u' || 'ins' => HtmlWrapperKind.underline,
      's' || 'del' || 'strike' => HtmlWrapperKind.strikethrough,
      'span' => HtmlWrapperKind.span,
      'kbd' => HtmlWrapperKind.kbd,
      'font' => HtmlWrapperKind.font,
      _ => HtmlWrapperKind.other,
    };
    final String? title = tag == 'abbr'
        ? _cleanAttrText(elem.attr('title'))
        : null;
    return (
      entry: HtmlWrapperEntry(
        kind: kind,
        tagName: tag,
        title: title,
        direction: direction,
      ),
      anchorId: anchorId,
    );
  }

  /// [block] under the wrappers and the heading level the conversion stands
  /// in: [block] itself when it stands in none.
  @useResult
  T _withActiveContext<T extends MarkdownBlockNode>(T block) {
    if (!_resolveHtml) {
      return block;
    }
    if (_activeWrappers.isEmpty && _activeHeadingLevel == null) {
      return block;
    }
    return _standsFor(
      block,
      attachHtmlInheritedContext(
        block,
        HtmlInheritedContext(
          wrappers: _activeWrappers.isEmpty
              ? const <HtmlWrapperEntry>[]
              : freezeFreshList<HtmlWrapperEntry>(
                  List<HtmlWrapperEntry>.of(_activeWrappers),
                ),
          headingLevel: _activeHeadingLevel,
        ),
      ),
    );
  }

  /// [copy], a copy of [block] holding other facts, in [block]'s place in
  /// what the conversion records of its nodes: the element a heading came
  /// from and the units of a fold conversion.
  T _standsFor<T extends MarkdownBlockNode>(MarkdownBlockNode block, T copy) {
    if (identical(block, copy)) {
      return copy;
    }
    if (block is HeadingNode) {
      _moveHeadingBinding(block, copy);
    }
    if (_foldUnits?.contains(block) ?? false) {
      _foldUnits!.add(copy);
    }
    return copy;
  }

  void _moveHeadingBinding(MarkdownBlockNode source, MarkdownBlockNode target) {
    final Map<Object, HtmlElement>? bindings = _headingElementByIdentity;
    if (bindings != null &&
        !identical(source.contentIdentity, target.contentIdentity)) {
      final HtmlElement? elem = bindings.remove(source.contentIdentity);
      if (elem != null) {
        bindings[target.contentIdentity] = elem;
      }
    }
  }

  void _attachActiveContextRange(List<MarkdownBlockNode> out, int startIndex) {
    if (!_resolveHtml) {
      return;
    }
    if (_activeWrappers.isEmpty && _activeHeadingLevel == null) {
      return;
    }
    for (int i = startIndex; i < out.length; i++) {
      out[i] = _withActiveContext(out[i]);
    }
  }

  void _recordHeadingBinding(HeadingNode heading, HtmlElement elem) {
    _stretchHeadings = true;
    (_headingElementByIdentity ??=
            Map<Object, HtmlElement>.identity())[heading.contentIdentity] =
        elem;
  }

  @useResult
  HeadingNode _carryHeadingMetadata(HeadingNode source, HeadingNode target) {
    final HeadingNode carried = carryHeadingSlugText(source, target);
    _moveHeadingBinding(source, carried);
    return carried;
  }

  /// Whether [prev] and [next], adjacent texts, read as one text: never a
  /// text a Markdown inline maps back to, and never two texts apart in the
  /// source where either one's written form holds a character reference,
  /// whose written spaces then stay. An open block's tree reads no literal,
  /// so only a fold conversion, which reads the document, finds that form.
  bool _canCoalesceAdjacentHtmlText(HtmlText prev, HtmlText next) {
    if (openBlockSpan != null &&
        (prev._mdOrigin != null || next._mdOrigin != null)) {
      return false;
    }
    if (prev.literalEnd == next.literalStart) {
      return true;
    }
    if (prev.literalEnd <= _literalEnd &&
        _literalHoldsAmpersand(prev.literalStart, prev.literalEnd)) {
      return false;
    }
    if (next.literalEnd <= _literalEnd &&
        _literalHoldsAmpersand(next.literalStart, next.literalEnd)) {
      return false;
    }
    return true;
  }

  List<HtmlNode> _coalesceHtmlTextNodes(List<HtmlNode> nodes) {
    if (nodes.length <= 1) {
      return nodes;
    }
    bool hasAdjacentText = false;
    for (int i = 1; i < nodes.length; i++) {
      final HtmlNode prev = nodes[i - 1];
      final HtmlNode cur = nodes[i];
      if (prev is HtmlText &&
          cur is HtmlText &&
          _canCoalesceAdjacentHtmlText(prev, cur)) {
        hasAdjacentText = true;
        break;
      }
    }
    if (!hasAdjacentText) {
      return nodes;
    }
    final List<HtmlNode> out = <HtmlNode>[];
    int i = 0;
    while (i < nodes.length) {
      final HtmlNode n = nodes[i];
      if (n is! HtmlText) {
        out.add(n);
        i++;
        continue;
      }
      int j = i + 1;
      HtmlText prev = n;
      while (j < nodes.length) {
        final HtmlNode next = nodes[j];
        if (next is! HtmlText || !_canCoalesceAdjacentHtmlText(prev, next)) {
          break;
        }
        prev = next;
        j++;
      }
      if (j == i + 1) {
        out.add(n);
      } else {
        final StringBuffer buf = StringBuffer();
        int flags = 0;
        for (int k = i; k < j; k++) {
          final HtmlText t = nodes[k] as HtmlText;
          buf.write(t.text);
          flags |= t._footnoteFlags;
        }
        final HtmlText last = nodes[j - 1] as HtmlText;
        out.add(
          HtmlText(
            buf.toString(),
            literalStart: n.literalStart,
            literalEnd: last.literalEnd,
            startLineDelta: n.startLineDelta,
            endLineDelta: last.endLineDelta,
          ).._footnoteFlags = flags,
        );
      }
      i = j;
    }
    return out;
  }

  ({List<int>? entityEdits, bool exactWrittenMatch}) _computeTextEntityMap(
    HtmlText node,
  ) {
    List<int>? entityEdits;
    bool exactWrittenMatch = false;
    if (node.literalEnd <= _literalEnd) {
      final int litLen = node.literalEnd - node.literalStart;
      if (_literalHoldsAmpersand(node.literalStart, node.literalEnd)) {
        final List<int> edits = <int>[];
        final String written = _literalRange(
          node.literalStart,
          node.literalEnd,
        );
        if (decodeRawHtmlText(
              written,
              _profile,
              attribute: false,
              controlFree: controlFree,
              edits: edits,
            ) ==
            node.text) {
          entityEdits = edits;
          exactWrittenMatch = true;
        }
      } else if (litLen == node.text.length) {
        exactWrittenMatch = true;
      }
    }
    return (entityEdits: entityEdits, exactWrittenMatch: exactWrittenMatch);
  }

  ({HtmlText textNode, GithubDollarMathMatch match, String latex})?
  _matchWholeDisplayMath(List<HtmlNode> nodes) {
    if (!_canScanRawHtmlDollarMath(skipMath: false) || nodes.isEmpty) {
      return null;
    }
    for (int i = 0; i < nodes.length; i++) {
      if (nodes[i] is! HtmlText) {
        return null;
      }
    }
    final List<HtmlNode> coalesced = _coalesceHtmlTextNodes(nodes);
    if (coalesced.length != 1) {
      return null;
    }
    final HtmlText textNode = coalesced.single as HtmlText;
    final ({GithubDollarMathMatch match, String latex})? matched =
        _matchWholeDisplayMathText(textNode.text);
    if (matched == null) {
      return null;
    }
    return (textNode: textNode, match: matched.match, latex: matched.latex);
  }

  /// Attempts to match [nodes] as a whole-element display-math `$$...$$` block
  /// (optional collapsible whitespace around a single non-empty `$$...$$` span
  /// with no other element children).
  MathBlockNode? _tryBuildWholeDisplayMath(
    List<HtmlNode> nodes, {
    required String idPrefix,
  }) {
    if (_stopped) {
      return null;
    }
    final ({HtmlText textNode, GithubDollarMathMatch match, String latex})?
    matched = _matchWholeDisplayMath(nodes);
    if (matched == null || !_admitBlock()) {
      return null;
    }
    final ({List<int>? entityEdits, bool exactWrittenMatch}) mapInfo =
        _computeTextEntityMap(matched.textNode);
    final SourceSpan mathSpan = _mapTextSlice(
      matched.textNode,
      matched.match.start,
      matched.match.end,
      mapInfo.entityEdits,
      mapInfo.exactWrittenMatch,
    ).span;
    MathBlockNode mathBlock = createFrozenMathBlockNode(
      blockId: _nextNestedBlockId(idPrefix),
      latex: matched.latex,
      span: mathSpan,
    );
    mathBlock = _withActiveContext(mathBlock);
    return mathBlock;
  }

  bool _isWholeDisplayMath(List<HtmlNode> nodes) =>
      _matchWholeDisplayMath(nodes) != null;

  /// Computes the slug base text and optional outline label of [elem], an
  /// HTML `<h1>`–`<h6>` element or open Markdown heading element.
  ///
  /// When [elem] sits on an active fold run's spine, 64-child chunks from a
  /// prior conversion are reused through [HtmlElement._flowSplice] so settled
  /// children are not walked again as new blocks stream in.
  ({String slugText, String? outlineText}) _headingElementText(
    HtmlElement elem, {
    required bool wantOutline,
  }) {
    final bool githubStyle =
        options.headingSlugStyle == MarkdownSlugStyle.github;
    // A copy with its children in the same places reads and keeps the chunks
    // of the element it stands for: a child gives the same text each time.
    // The places a splice counts are not those of a copy that moved them, so
    // such a copy is read whole.
    HtmlElement? original = elem._standsFor;
    if (original != null && _copiedChildren(original, elem) == null) {
      original = null;
    }
    final _FlowSplice? splice = elem._flowSplice ?? original?._flowSplice;
    final _HeadingTextRecord? prior = splice?.prefixFrom?._headingTextRecord;
    final int childCount = elem._childCount;
    int fullChunks = 0;
    if (prior != null && prior.wantOutline == wantOutline) {
      fullChunks = splice!.prefixLength >> 6;
      assert(
        fullChunks <= prior.chunks.length && splice.prefixLength <= childCount,
        'an element holds the children it shares with its copy',
      );
    }

    final List<_HeadingTextChunk> chunks = <_HeadingTextChunk>[
      for (int c = 0; c < fullChunks; c++) prior!.chunks[c],
    ];

    final StringBuffer slug = StringBuffer();
    final StringBuffer? outline = wantOutline ? StringBuffer() : null;
    for (int i = fullChunks << 6; i < childCount; i++) {
      assert(() {
        _headingElementTextChildWalks.current?.count++;
        return true;
      }());
      _writeHeadingTreeNode(
        elem._childAt(i),
        slug,
        outline,
        githubStyle: githubStyle,
      );
      if ((i + 1) & 63 == 0) {
        chunks.add(
          _HeadingTextChunk(
            slugText: slug.toString(),
            outlineText: outline?.toString(),
          ),
        );
        slug.clear();
        outline?.clear();
      }
    }
    if (elem._spine) {
      (original ?? elem)._headingTextRecord = _HeadingTextRecord(
        wantOutline: wantOutline,
        chunks: chunks,
      );
    }

    String slugText = slug.toString();
    String? outlineText = outline?.toString();
    if (chunks.isNotEmpty) {
      slugText = <String>[
        for (final _HeadingTextChunk chunk in chunks) chunk.slugText,
        slugText,
      ].join();
      outlineText = wantOutline
          ? <String>[
              for (final _HeadingTextChunk chunk in chunks) chunk.outlineText!,
              outlineText!,
            ].join()
          : null;
    }
    return (
      slugText: githubStyle ? slugText : slugText.trim(),
      outlineText: outlineText == null
          ? null
          : _collapseWhiteSpace(outlineText),
    );
  }

  /// Appends the text of [node], a node of a heading element, to [slugOut]
  /// and, with a space at each end of a block, to [outlineOut].
  void _writeHeadingTreeNode(
    HtmlNode node,
    StringBuffer slugOut,
    StringBuffer? outlineOut, {
    required bool githubStyle,
  }) {
    switch (node) {
      case _HtmlSkippedTag():
        if (_isBlockLevelSkippedTag(node)) {
          outlineOut?.write(' ');
        }
      case HtmlText():
        _writeHtmlTextSlug(node, slugOut);
        outlineOut?.write(node.text);
      case HtmlElement():
        if (node._isMdAtom) {
          final MarkdownInlineNode? origin = node._mdOrigin;
          if (origin != null) {
            _writeHeadingInline(
              origin,
              slugOut,
              outlineOut,
              githubStyle: githubStyle,
            );
          }
          return;
        }
        final _MarkdownBlockMark? mark = node._isMarkdownOrigin
            ? node._blockMark
            : null;
        bool breaks = false;
        if (mark != null) {
          if (mark.carrier) {
            _writeHeadingBlock(
              mark.block,
              slugOut,
              outlineOut,
              githubStyle: githubStyle,
            );
            return;
          }
          breaks = true;
          _writeHeadingBlockLead(
            mark.block,
            slugOut,
            outlineOut,
            alertMarker: mark.alertMarker,
            githubStyle: githubStyle,
          );
        } else {
          final int tagId = node.tagId;
          if (tagId == _HtmlTag.img.index) {
            final String alt = node.attr('alt') ?? '';
            if (!githubStyle) {
              slugOut.write(alt);
            }
            outlineOut?.write(alt);
            return;
          }
          breaks =
              tagId == _HtmlTag.br.index ||
              tagId == _HtmlTag.td.index ||
              tagId == _HtmlTag.th.index ||
              tagId == _HtmlTag.caption.index ||
              tagId == _HtmlTag.summary.index ||
              tagId == _HtmlTag.figcaption.index ||
              tagId == _HtmlTag.dt.index ||
              tagId == _HtmlTag.dd.index ||
              _isStructuralBlockTag(tagId);
        }
        if (breaks) {
          outlineOut?.write(' ');
        }
        final List<HtmlNode> children = node.children;
        for (int i = 0; i < children.length; i++) {
          _writeHeadingTreeNode(
            children[i],
            slugOut,
            outlineOut,
            githubStyle: githubStyle,
          );
        }
        if (breaks) {
          outlineOut?.write(' ');
        }
    }
  }

  static void _writeHeadingInline(
    MarkdownInlineNode node,
    StringBuffer slugOut,
    StringBuffer? outlineOut, {
    required bool githubStyle,
  }) {
    if (githubStyle) {
      writeGithubHeadingSlugInline(slugOut, node);
    } else {
      slugOut.write(node.toPlainText());
    }
    outlineOut?.write(node.toPlainText());
  }

  /// Appends what [node] stood for as typed ([typedInlineTextOf]) to
  /// [slugOut].
  ///
  /// A text node of the tree joins the Markdown texts it was filled from with
  /// the raw text beside them, so each Markdown text is found in it in order,
  /// one with no text as typed too, as a later one can read the same. What
  /// stands between two of them is raw text, written as it is.
  static void _writeHtmlTextSlug(HtmlText node, StringBuffer slugOut) {
    final String text = node.text;
    int written = 0;
    void write(TextNode origin) {
      final int at = text.indexOf(origin.text, written);
      if (at >= 0) {
        slugOut
          ..write(text.substring(written, at))
          ..write(typedInlineTextOf(origin) ?? origin.text);
        written = at + origin.text.length;
      }
    }

    switch (node._mdOrigin) {
      case final TextNode origin:
        write(origin);
      case final List<TextNode> origins:
        for (int i = 0; i < origins.length; i++) {
          write(origins[i]);
        }
      default:
    }
    slugOut.write(written == 0 ? text : text.substring(written));
  }

  /// Appends what is drawn before the content of [block] and is no node of
  /// it: an alert's title, or the line [alertMarker] of one that is a quote
  /// here, and under [githubStyle] a task item's marker, which GitHub's id
  /// reads.
  static void _writeHeadingBlockLead(
    MarkdownBlockNode block,
    StringBuffer slugOut,
    StringBuffer? outlineOut, {
    required AlertMarkerLine? alertMarker,
    required bool githubStyle,
  }) {
    if (block is AlertNode) {
      final String title = alertMarker?.marker ?? block.title;
      slugOut.write(title);
      outlineOut
        ?..write(title)
        ..write(' ');
    } else if (githubStyle && block is ListItemNode) {
      final bool? checked = block.taskState;
      if (checked != null) {
        slugOut.write(checked ? '[x] ' : '[ ] ');
      }
    }
  }

  /// Appends the text of [block], which an element of the tree stands for
  /// whole and so holds none of, as [_writeHeadingTreeNode] does.
  void _writeHeadingBlock(
    MarkdownBlockNode block,
    StringBuffer slugOut,
    StringBuffer? outlineOut, {
    required bool githubStyle,
  }) {
    void writeInlines(List<MarkdownInlineNode> inlines) {
      for (int i = 0; i < inlines.length; i++) {
        _writeHeadingInline(
          inlines[i],
          slugOut,
          outlineOut,
          githubStyle: githubStyle,
        );
      }
      outlineOut?.write(' ');
    }

    switch (block) {
      case HeadingNode():
        writeInlines(rawHeadingInlines(block));
      case ParagraphNode():
        writeInlines(rawParagraphInlines(block));
      case CodeBlockNode():
        slugOut.write(block.literal);
        outlineOut?.write(block.literal);
      case MathBlockNode():
        slugOut.write(block.latex);
        outlineOut?.write(block.latex);
      case TableNode():
        for (final TableCellNode cell in rawTableHeaders(block)) {
          writeInlines(rawTableCellInlines(cell));
        }
        for (final List<TableCellNode> row in rawTableRows(block)) {
          for (final TableCellNode cell in row) {
            writeInlines(rawTableCellInlines(cell));
          }
        }
      case DefinitionListNode():
        for (final DefinitionGroup group in rawDefinitionGroups(block)) {
          writeInlines(rawDefinitionTerm(group));
          for (final List<MarkdownBlockNode> body in rawDefinitionBodies(
            group,
          )) {
            for (final MarkdownBlockNode child in body) {
              _writeHeadingBlock(
                child,
                slugOut,
                outlineOut,
                githubStyle: githubStyle,
              );
            }
          }
        }
      default:
        // A container in a definition's body. The tree holds the elements of
        // one anywhere else.
        _writeHeadingBlockLead(
          block,
          slugOut,
          outlineOut,
          alertMarker: null,
          githubStyle: githubStyle,
        );
        for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
          for (final MarkdownBlockNode child in list) {
            _writeHeadingBlock(
              child,
              slugOut,
              outlineOut,
              githubStyle: githubStyle,
            );
          }
        }
    }
    outlineOut?.write(' ');
  }

  List<({HtmlElement element, List<int> path})> _collectHeadingBindings(
    List<MarkdownBlockNode> blocks,
  ) {
    final Map<Object, HtmlElement>? bindings = _headingElementByIdentity;
    if (bindings == null || bindings.isEmpty) {
      return const <({HtmlElement element, List<int> path})>[];
    }
    final List<({HtmlElement element, List<int> path})> out =
        <({HtmlElement element, List<int> path})>[];
    final List<int> path = <int>[];

    void walk(MarkdownBlockNode block) {
      if (block is HeadingNode) {
        final HtmlElement? elem = bindings[block.contentIdentity];
        if (elem != null) {
          out.add((
            element: elem,
            path: freezeFreshList<int>(List<int>.of(path)),
          ));
        }
        return;
      }
      if (!holdsChildBlockLists(block)) {
        return;
      }
      int childIdx = 0;
      for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
        for (int i = 0; i < list.length; i++) {
          path.add(childIdx++);
          walk(list[i]);
          path.removeLast();
        }
      }
    }

    for (int i = 0; i < blocks.length; i++) {
      path.add(i);
      walk(blocks[i]);
      path.removeLast();
    }
    return out.isEmpty
        ? const <({HtmlElement element, List<int> path})>[]
        : freezeFreshList<({HtmlElement element, List<int> path})>(out);
  }

  /// The fragment [root] converts to, or null when it converts to no block
  /// and no budget refused a node.
  ResolvedHtmlFragment? convertRoot(
    HtmlElement root, {
    HtmlTree? tree,
    bool wrapsRootImages = true,
  }) {
    final List<MarkdownBlockNode> rawBlocks = <MarkdownBlockNode>[];
    _collectTopLevelBlocks(root.children, out: rawBlocks);
    assert(_openSlots.isEmpty, 'every container closed');
    if (rawBlocks.isEmpty) {
      return _stopped
          ? ResolvedHtmlFragment(
              blocks: emptyFrozenBlockList,
              inheritedListAncestry: inheritedListAncestry,
              wrapsRootImages: wrapsRootImages,
              headingBindings:
                  const <({HtmlElement element, List<int> path})>[],
              tree: tree,
              restOmitted: true,
            )
          : null;
    }
    final List<MarkdownBlockNode> renamed = <MarkdownBlockNode>[
      for (int idx = 0; idx < rawBlocks.length; idx++)
        _withBlockId(rawBlocks[idx], '$parentBlockId-h$idx'),
    ];
    if (_stopped && _resolveHtml) {
      renamed.last = _withRest(renamed.last);
    }
    List<MarkdownBlockNode> blocks = _freezeBlocks(renamed);
    if (_hasCustomHeadingSlugs &&
        obtainSlugBatch == null &&
        options.headingSlugs) {
      blocks = recomputeResolvedHtmlBlockSlugs(
        blocks,
        options,
        HeadingSlugGenerator(style: options.headingSlugStyle),
        onHeadingRebuilt: _moveHeadingBinding,
      );
    }
    final List<({HtmlElement element, List<int> path})> headingBindings =
        _collectHeadingBindings(blocks);
    return ResolvedHtmlFragment(
      blocks: blocks,
      hasHeadings: _hasHeadings,
      maxUlDepth: _maxUlDepth,
      maxOlDepth: _maxOlDepth,
      inheritedListAncestry: inheritedListAncestry,
      wrapsRootImages: wrapsRootImages,
      headingBindings: headingBindings,
      hasCustomHeadingSlugs: _hasCustomHeadingSlugs,
      tree: tree,
      restOmitted: _stopped,
    );
  }

  /// [block], the last top-level block of a conversion a budget stopped,
  /// recording that the rest of the conversion is omitted, with the rest of
  /// its inherited context as it is.
  ///
  /// The rest takes part in the block's equality and content hash, and every
  /// rebuild that carries its context carries the rest. The conversion of a
  /// fragment, of a split open Markdown block and of a GFM table cell's
  /// blocks each records it so.
  @useResult
  MarkdownBlockNode _withRest(MarkdownBlockNode block) {
    final HtmlInheritedContext? prev = htmlInheritedContextOf(block);
    assert(
      !(prev?.leadsHeadingGroup ?? false),
      'a heading that leads a group has a later block of it after it',
    );
    return _standsFor(
      block,
      attachHtmlInheritedContext(
        block,
        HtmlInheritedContext(
          wrappers: prev?.wrappers ?? const <HtmlWrapperEntry>[],
          headingLevel: prev?.headingLevel,
          endsHeadingLevel: prev?.endsHeadingLevel,
          restOmitted: true,
        ),
      ),
    );
  }

  /// Converts [nodes] of a split open Markdown block's [HtmlTree] into
  /// `(block, startNodeIndex, endNodeIndex)` entries whose ranges partition
  /// `0 .. nodes.length` without overlap or duplication.
  ///
  /// The nodes convert through [_convertFlowNodes], as an HTML block's do;
  /// with [mapFirstMarkdownParagraph], a leading `<p>` the Markdown paragraph
  /// opened and that holds no block element maps back to the paragraph's
  /// inline nodes first.
  List<({MarkdownBlockNode block, int startNodeIndex, int endNodeIndex})>
  _convertOpenBlockNodesWithRanges(
    List<HtmlNode> nodes, {
    required bool isTopLevel,
    required bool mapFirstMarkdownParagraph,
    required SourceSpan blockSpan,
  }) {
    final List<
      ({MarkdownBlockNode block, int startNodeIndex, int endNodeIndex})
    >
    out = <({MarkdownBlockNode block, int startNodeIndex, int endNodeIndex})>[];
    final List<MarkdownBlockNode> blocks = <MarkdownBlockNode>[];
    int recorded = 0;
    int unclaimedStart = 0;

    void recordUpTo(int nodeEnd) {
      if (recorded == blocks.length) {
        return;
      }
      out.add((
        block: blocks[recorded],
        startNodeIndex: unclaimedStart,
        endNodeIndex: nodeEnd,
      ));
      for (int m = recorded + 1; m < blocks.length; m++) {
        out.add((
          block: blocks[m],
          startNodeIndex: nodeEnd,
          endNodeIndex: nodeEnd,
        ));
      }
      recorded = blocks.length;
      unclaimedStart = nodeEnd;
    }

    int firstFlowNode = 0;
    final HtmlNode? first = nodes.isEmpty ? null : nodes[0];
    if (mapFirstMarkdownParagraph &&
        first is HtmlElement &&
        first.namespace == HtmlNamespace.html &&
        first.tagId == _HtmlTag.p.index &&
        first._isMarkdownOrigin &&
        !_containsBlockDescendant(first) &&
        _admitBlock()) {
      final List<MarkdownInlineNode> mapped = <MarkdownInlineNode>[];
      _mapOpenBlockNodes(
        first.children,
        blockSpan: blockSpan,
        options: options,
        controlFree: controlFree,
        noSrcImgStarts: null,
        out: mapped,
        addedLineEnd: _addedLineEnd,
      );
      final List<MarkdownInlineNode> coalesced = _coalesceOpenBlockTextNodes(
        mapped,
      );
      final SourceSpan pSpan = _spanForElement(first);
      blocks.add(
        coalesced.isEmpty
            ? createEmptyParagraphNode(blockId: parentBlockId, span: pSpan)
            : createFrozenParagraphNode(
                blockId: parentBlockId,
                children: _freezeInlines(coalesced),
                span: pSpan,
              ),
      );
      recordUpTo(1);
      firstFlowNode = 1;
    }
    _convertFlowNodes(
      firstFlowNode == 0 ? nodes : nodes.sublist(firstFlowNode),
      out: blocks,
      idPrefix: parentBlockId,
      isTopLevel: isTopLevel,
      onEmitted: (int nodeEnd) => recordUpTo(firstFlowNode + nodeEnd),
    );
    if (unclaimedStart < nodes.length && out.isNotEmpty) {
      final ({MarkdownBlockNode block, int startNodeIndex, int endNodeIndex})
      last = out.last;
      out[out.length - 1] = (
        block: last.block,
        startNodeIndex: last.startNodeIndex,
        endNodeIndex: nodes.length,
      );
    }
    return out;
  }

  MarkdownBlockNode _withBlockId(MarkdownBlockNode node, String newId) {
    final MarkdownBlockNode rebuilt = switch (node) {
      ParagraphNode() => rebindFrozenParagraphNode(
        node,
        blockId: newId,
        children: node.children,
      ),
      HeadingNode() => () {
        return _carryHeadingMetadata(
          node,
          rebindFrozenHeadingNode(node, blockId: newId),
        );
      }(),
      CodeBlockNode() => createFrozenCodeBlockNode(
        blockId: newId,
        literal: node.literal,
        info: node.info,
        language: node.language,
        isFenced: node.isFenced,
        isFenceClosed: node.isFenceClosed,
        codeUnitOffset: node.codeUnitOffset,
        barePre: rawCodeBlockIsBarePre(node),
        span: node.span,
      ),
      MathBlockNode() => createFrozenMathBlockNode(
        blockId: newId,
        latex: node.latex,
        fenced: rawMathBlockIsFenced(node),
        span: node.span,
      ),
      BlockQuoteNode() => createFrozenBlockQuoteNode(
        blockId: newId,
        children: node.children,
        span: node.span,
      ),
      ListNode() => rebindFrozenListNode(
        node,
        blockId: newId,
        items: node.items,
      ),
      TableNode() => rebindFrozenTable(
        node,
        blockId: newId,
        headers: node.headers,
        rows: node.rows,
        captions: node.captions,
      ),
      ThematicBreakNode() => createFrozenThematicBreakNode(
        blockId: newId,
        span: node.span,
      ),
      DetailsBlockNode() => rebindFrozenDetailsBlock(
        node,
        blockId: newId,
        summaryInlines: node.summaryInlines,
        children: node.children,
      ),
      AlignedBlockNode() => rebindFrozenAlignedBlock(
        node,
        blockId: newId,
        children: node.children,
      ),
      FigureBlockNode() => rebindFrozenFigure(
        node,
        blockId: newId,
        children: node.children,
        captionInlines: node.captionInlines,
      ),
      DefinitionListNode() => rebindFrozenDefinitionList(
        node,
        blockId: newId,
        groups: node.groups,
      ),
      FrontmatterNode() ||
      AlertNode() ||
      ListItemNode() ||
      HtmlBlockNode() ||
      FootnoteDefinitionNode() ||
      FootnoteSectionNode() => node,
    };
    return identical(rebuilt, node)
        ? node
        : _standsFor(rebuilt, carryRunAttachment(node, rebuilt));
  }

  void _flushPendingInlinesTo(
    List<HtmlNode> pendingInlines,
    List<MarkdownBlockNode> out, {
    required String idPrefix,
  }) {
    if (pendingInlines.isEmpty || _stopped) {
      pendingInlines.clear();
      _firstFragmentFootnote = false;
      return;
    }
    bool touchedFootnote = false;
    if (_tracksFootnoteStart) {
      touchedFootnote = _firstFragmentFootnote;
      for (int i = 0; !touchedFootnote && i < pendingInlines.length; i++) {
        touchedFootnote = _subtreeTouchedByFootnote(pendingInlines[i]);
      }
    }
    _firstFragmentFootnote = false;
    if (!_hasActiveCodePreserveWrapper() &&
        _isAllCollapsibleWhitespaceText(pendingInlines)) {
      pendingInlines.clear();
      if (touchedFootnote) {
        _footnoteTouches++;
      }
      return;
    }
    final int beforeFlush = out.length;
    final ParagraphNode? fragmentOf = _foldFirstFragment;
    if (fragmentOf != null) {
      // The first fragment of a tight item's paragraph: its own node.
      _foldFirstFragment = null;
      final List<HtmlNode> nodes = List<HtmlNode>.of(pendingInlines);
      pendingInlines.clear();
      final MarkdownBlockNode paragraph = _foldParagraphOf(
        nodes,
        fragmentOf,
        end: nodes.last.literalEnd,
      );
      (_foldUnits ??= Set<MarkdownBlockNode>.identity()).add(paragraph);
      out.add(paragraph);
      if (touchedFootnote) {
        _noteFootnoteAt(out, beforeFlush, emitted: true);
      }
      return;
    }
    final List<HtmlNode> coalesced = _coalesceHtmlTextNodes(pendingInlines);
    final SourceSpan span = _spanForNodes(coalesced);
    // The paragraph takes its block slot with its first inline.
    final int paragraph = _openContainer(0);
    _beginInlines(span);
    final List<MarkdownInlineNode> normalized =
        _buildNormalizedInlinesUnwrapped(coalesced);
    _endInlines();
    pendingInlines.clear();
    final bool admitted = _closeContainer(paragraph);
    if (!_keepBlockContainer(
      admitted,
      hasContent:
          normalized.isNotEmpty &&
          (!_resolveHtml || _inlinesHoldContent(normalized)),
    )) {
      if (touchedFootnote) {
        _footnoteTouches++;
      }
      return;
    }
    final List<MarkdownInlineNode> wrapped = _applyActiveWrappers(normalized);
    ParagraphNode para = createAnonymousParagraphNode(
      blockId: _nextNestedBlockId(idPrefix),
      children: wrapped,
      span: span,
    );
    para = _withActiveContext(para);
    out.add(para);
    if (touchedFootnote) {
      _noteFootnoteAt(out, beforeFlush, emitted: true);
    }
  }

  bool _isAllCollapsibleWhitespaceText(List<HtmlNode> nodes) {
    for (int i = 0; i < nodes.length; i++) {
      final HtmlNode node = nodes[i];
      if (node is! HtmlText || !_isCollapsibleWhitespaceText(node)) {
        return false;
      }
    }
    return true;
  }

  /// Whether [node] is collapsible white space: under `resolveHtml` as it
  /// decodes, and otherwise only when written as itself, since a character
  /// reference keeps its written form there.
  bool _isCollapsibleWhitespaceText(HtmlText node) =>
      (_resolveHtml ||
          openBlockSpan != null ||
          node.literalEnd > _literalEnd ||
          !_literalHoldsAmpersand(node.literalStart, node.literalEnd)) &&
      _isAllCollapsibleWhitespace(node.text);

  /// Whether [slice], part of a text node whose character references
  /// [entityEdits] records, is collapsible white space, as
  /// [_isCollapsibleWhitespaceText] decides for a whole node.
  bool _isCollapsibleWhitespaceSlice(String slice, List<int>? entityEdits) =>
      (_resolveHtml || entityEdits == null) &&
      _isAllCollapsibleWhitespace(slice);

  bool _nodeIsBlockBoundary(HtmlNode node) => switch (node) {
    _HtmlSkippedTag() => _isBlockLevelSkippedTag(node),
    HtmlElement() =>
      _isStructuralBlockTag(node.tagId) ||
          _isFoldPart(node) ||
          _shouldDistributeInlineElement(node),
    HtmlText() => false,
  };

  bool _nodesHaveVisibleOrAnchorInline(List<HtmlNode> nodes) {
    for (int i = 0; i < nodes.length; i++) {
      final HtmlNode n = nodes[i];
      switch (n) {
        case HtmlText():
          if (n.text.trim().isNotEmpty) {
            return true;
          }
        case HtmlElement():
          if (n._isMdAtom) {
            return true;
          }
          final String tag = _nameOf(n);
          if (_extractCleanId(n) != null ||
              (tag == 'a' && _extractCleanName(n) != null) ||
              tag == 'img' ||
              tag == 'br' ||
              tag == 'picture' ||
              tag == 'q' ||
              _nodesHaveVisibleOrAnchorInline(n.children)) {
            return true;
          }
        case _HtmlSkippedTag():
          break;
      }
    }
    return false;
  }

  bool _hasFollowingInlineSibling(List<HtmlNode> nodes, int afterIndex) {
    for (int i = afterIndex + 1; i < nodes.length; i++) {
      final HtmlNode n = nodes[i];
      if (n is _HtmlSkippedTag) {
        if (_isBlockLevelSkippedTag(n)) {
          return false;
        }
        continue;
      }
      if (n is HtmlElement &&
          (_isStructuralBlockTag(n.tagId) || _isFoldPart(n))) {
        return false;
      }
      if (n is HtmlElement && _shouldDistributeInlineElement(n)) {
        final HtmlElement? lead = _extractLeadingInlineClone(
          n,
          keepAnchor: true,
        );
        return lead != null;
      }
      if (_nodesHaveVisibleOrAnchorInline(<HtmlNode>[n])) {
        return true;
      }
    }
    return false;
  }

  HtmlElement _shallowCloneElement(
    HtmlElement elem,
    List<HtmlNode> children, {
    required bool keepAnchor,
  }) {
    final List<HtmlAttribute> attrs = keepAnchor
        ? elem.attrs
        : <HtmlAttribute>[
            for (final HtmlAttribute a in elem.attrs)
              if (a.name != 'id' && a.name != 'name') a,
          ];
    final HtmlNode first = children.first;
    final HtmlNode last = children.last;
    final HtmlElement copy = HtmlElement(
      elem.tagId,
      attrs,
      namespace: elem.namespace,
      literalStart: first.literalStart,
      literalEnd: last.literalEnd,
      startLineDelta: first.startLineDelta,
      endLineDelta: last.endLineDelta,
    ).._footnoteFlags = elem._footnoteFlags & _createdInFootnoteBit;
    copy.children.addAll(children);
    return copy;
  }

  HtmlElement? _extractLeadingInlineClone(
    HtmlElement elem, {
    required bool keepAnchor,
  }) {
    final List<HtmlNode> leading = <HtmlNode>[];
    for (int i = 0; i < elem.children.length; i++) {
      final HtmlNode c = elem.children[i];
      if (c is _HtmlSkippedTag) {
        if (_isBlockLevelSkippedTag(c)) {
          break;
        }
        continue;
      }
      if (c is HtmlElement &&
          (_isStructuralBlockTag(c.tagId) || _isFoldPart(c))) {
        break;
      }
      if (c is HtmlElement && _shouldDistributeInlineElement(c)) {
        final HtmlElement? nested = _extractLeadingInlineClone(
          c,
          keepAnchor: keepAnchor,
        );
        if (nested != null) {
          leading.add(nested);
        }
        break;
      }
      leading.add(c);
    }
    if (leading.isEmpty || !_nodesHaveVisibleOrAnchorInline(leading)) {
      return null;
    }
    return _shallowCloneElement(elem, leading, keepAnchor: keepAnchor);
  }

  HtmlElement? _extractTrailingInlineClone(HtmlElement elem) {
    int lastBlock = -1;
    for (int i = elem.children.length - 1; i >= 0; i--) {
      if (_nodeIsBlockBoundary(elem.children[i])) {
        lastBlock = i;
        break;
      }
    }
    if (lastBlock < 0) {
      return null;
    }
    final List<HtmlNode> trailing = <HtmlNode>[];
    final HtmlNode boundary = elem.children[lastBlock];
    if (boundary is HtmlElement && _shouldDistributeInlineElement(boundary)) {
      final HtmlElement? nested = _extractTrailingInlineClone(boundary);
      if (nested != null) {
        trailing.add(nested);
      }
    }
    for (int i = lastBlock + 1; i < elem.children.length; i++) {
      final HtmlNode c = elem.children[i];
      if (c is! _HtmlSkippedTag) {
        trailing.add(c);
      }
    }
    if (trailing.isEmpty || !_nodesHaveVisibleOrAnchorInline(trailing)) {
      return null;
    }
    return _shallowCloneElement(elem, trailing, keepAnchor: false);
  }

  void _distributeInlineElement(
    HtmlElement node, {
    required List<HtmlNode> pendingInlines,
    required List<MarkdownBlockNode> out,
    required String idPrefix,
    required bool isTopLevel,
    required bool mergeLeading,
    required bool mergeTrailing,
    bool alreadyConsumedLeading = false,
    bool deferTrailingToParent = false,
  }) {
    final ({HtmlWrapperEntry? entry, String? anchorId}) info = _wrapperInfoFor(
      node,
    );
    bool anchorConsumed = false;
    if (alreadyConsumedLeading) {
      anchorConsumed =
          _extractLeadingInlineClone(node, keepAnchor: true) != null;
    } else if (mergeLeading) {
      final HtmlElement? leadClone = _extractLeadingInlineClone(
        node,
        keepAnchor: true,
      );
      if (leadClone != null) {
        pendingInlines.add(leadClone);
        anchorConsumed = true;
      }
      _flushPendingInlinesTo(pendingInlines, out, idPrefix: idPrefix);
    } else {
      _flushPendingInlinesTo(pendingInlines, out, idPrefix: idPrefix);
    }

    final int beforeCount = out.length;
    if (info.entry != null) {
      _activeWrappers.add(info.entry!);
    }
    // An anchor the element carries is written into the blocks after they
    // are converted, so neither they nor the blocks of an element nested in
    // it that stand in the same output are recorded.
    final bool anchors = info.anchorId != null && !anchorConsumed;
    final List<MarkdownBlockNode>? outerChanged = _changedOut;
    if (anchors) {
      _changedOut = out;
    }
    _convertFlowNodes(
      anchors ? node.children : node._flowChildren,
      out: out,
      idPrefix: idPrefix,
      isTopLevel: isTopLevel,
      skipLeadingInlines: alreadyConsumedLeading || mergeLeading,
      skipTrailingInlines: deferTrailingToParent || mergeTrailing,
      owner: anchors ? null : node,
    );
    _changedOut = outerChanged;
    if (info.entry != null) {
      _activeWrappers.removeLast();
    }
    if (info.anchorId != null && !anchorConsumed) {
      _attachAnchorToBlocks(
        out,
        startIndex: beforeCount,
        anchorId: info.anchorId!,
        idPrefix: idPrefix,
        span: _spanForElement(node),
      );
      if (_tracksFootnoteStart &&
          (node._footnoteFlags & _closedInFootnoteBit) != 0) {
        _noteFootnoteAt(out, beforeCount, emitted: out.length > beforeCount);
      }
    }
    if (mergeTrailing && !deferTrailingToParent) {
      final HtmlElement? trailClone = _extractTrailingInlineClone(node);
      if (trailClone != null) {
        pendingInlines.add(trailClone);
      }
    }
  }

  /// Converts the flow [nodes] into blocks appended to [out].
  ///
  /// After each step that may append blocks, [onEmitted] receives the index
  /// one past the last node those blocks came from, so a caller can map each
  /// block to the range of [nodes] it stands for.
  ///
  /// [contained] says that a node of [owner]'s own holds the blocks as its
  /// children ([_FlowListRun.contained]).
  void _convertFlowNodes(
    List<HtmlNode> nodes, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
    required bool isTopLevel,
    bool skipLeadingInlines = false,
    bool skipTrailingInlines = false,
    void Function(int nodeEnd)? onEmitted,
    HtmlElement? owner,
    bool contained = false,
  }) {
    if (_stopped || nodes.isEmpty) {
      return;
    }
    int startIdx = 0;
    if (skipLeadingInlines) {
      while (startIdx < nodes.length &&
          !_nodeIsBlockBoundary(nodes[startIdx])) {
        startIdx++;
      }
      if (startIdx >= nodes.length) {
        return;
      }
    }
    int endIdx = nodes.length - 1;
    if (skipTrailingInlines) {
      while (endIdx >= startIdx && !_nodeIsBlockBoundary(nodes[endIdx])) {
        endIdx--;
      }
      if (endIdx < startIdx) {
        return;
      }
    }
    final List<HtmlNode> pendingInlines = <HtmlNode>[];
    // The children of an element open on a run's spine record what they
    // convert to, and a copy of such an element takes what the children it
    // shares with it converted to ([_FlowRecord], [_FlowSplice]).
    final _FlowListRun? run =
        owner != null &&
            _fold &&
            onEmitted == null &&
            !skipLeadingInlines &&
            !skipTrailingInlines &&
            !identical(out, _changedOut) &&
            !_hasActiveCodePreserveWrapper()
        ? _beginFlowList(
            owner,
            startIdx,
            endIdx,
            isTopLevel: isTopLevel,
            contained: contained,
            outBase: out.length,
          )
        : null;
    int first = startIdx;
    if (run != null && run.splice != null) {
      first = _spliceFlowPrefix(run, out, startIdx, endIdx);
    }
    bool spliced = false;
    final int flowTouchesStart = _footnoteTouches;

    for (int i = first; i <= endIdx; i++) {
      if (_stopped) {
        break;
      }
      if (run != null &&
          _footnoteTouches == flowTouchesStart &&
          pendingInlines.isEmpty &&
          _foldFirstFragment == null &&
          _pendingSpaceSlots == 0) {
        _markFlow(run, i, out.length - run.outBase);
        if (run.splice?.suffixFrom != null &&
            _spliceFlowSuffix(run, out, i, endIdx)) {
          spliced = true;
          break;
        }
      }
      _countHtmlConversionStep();
      final HtmlNode node = nodes[i];
      switch (node) {
        case _HtmlSkippedTag():
          if (_isBlockLevelSkippedTag(node)) {
            _flushPendingInlinesTo(pendingInlines, out, idPrefix: idPrefix);
            _foldFirstFragment = null;
            _firstFragmentFootnote = false;
            onEmitted?.call(i);
          }
          if (_tracksFootnoteStart && node._footnoteFlags != 0) {
            _footnoteTouches++;
          }
          continue;
        case HtmlElement() when _firstFragmentOf(node) != null:
          _foldFirstFragment = _firstFragmentOf(node);
          _firstFragmentFootnote =
              _tracksFootnoteStart && node._footnoteFlags != 0;
          continue;
        case HtmlElement() when _isBackref(node):
          continue;
        case HtmlElement() when _isFoldPart(node):
          _flushPendingInlinesTo(pendingInlines, out, idPrefix: idPrefix);
          _foldFirstFragment = null;
          _firstFragmentFootnote = false;
          onEmitted?.call(i);
          final int beforePart = out.length;
          final bool partTouched =
              _tracksFootnoteStart && _subtreeTouchedByFootnote(node);
          _appendFoldPart(node, out: out, idPrefix: idPrefix);
          if (partTouched) {
            _noteFootnoteAt(out, beforePart, emitted: out.length > beforePart);
          }
          onEmitted?.call(i + 1);
        case HtmlElement() when _shouldDistributeInlineElement(node):
          final bool createdInFootnote =
              _tracksFootnoteStart &&
              (node._footnoteFlags & _createdInFootnoteBit) != 0;
          final int beforeDist = out.length;
          final bool consumedLeading = skipLeadingInlines && i == startIdx;
          final bool deferredTrailing = skipTrailingInlines && i == endIdx;
          final bool mergeLeading =
              !consumedLeading &&
              _nodesHaveVisibleOrAnchorInline(pendingInlines);
          final bool mergeTrailing =
              !deferredTrailing && _hasFollowingInlineSibling(nodes, i);
          _distributeInlineElement(
            node,
            pendingInlines: pendingInlines,
            out: out,
            idPrefix: idPrefix,
            isTopLevel: isTopLevel,
            mergeLeading: mergeLeading,
            mergeTrailing: mergeTrailing,
            alreadyConsumedLeading: consumedLeading,
            deferTrailingToParent: deferredTrailing,
          );
          if (createdInFootnote) {
            _noteFootnoteAt(out, beforeDist, emitted: out.length > beforeDist);
          }
          _foldFirstFragment = null;
          _firstFragmentFootnote = false;
          onEmitted?.call(i + 1);
        case HtmlElement() when _isStructuralBlockTag(node.tagId):
          _flushPendingInlinesTo(pendingInlines, out, idPrefix: idPrefix);
          _foldFirstFragment = null;
          _firstFragmentFootnote = false;
          onEmitted?.call(i);
          final int beforeBlock = out.length;
          final bool blockTouched =
              _tracksFootnoteStart && _subtreeTouchedByFootnote(node);
          final String tag = _nameOf(node);
          if (isTopLevel) {
            if (!_resolveHtml &&
                tag == 'div' &&
                _elemAlignment(node) == TableAlignment.none) {
              _collectTopLevelBlocks(node.children, out: out);
            } else if (_fold && _foldUnitFromMemo(node, out)) {
              // Converted through its memo.
            } else {
              final _FoldUnitRecording? recording = _fold
                  ? _beginFoldUnit(out)
                  : null;
              final int beforeCount = out.length;
              _appendBlockElement(node, out: out, idPrefix: idPrefix);
              if (_resolveHtml &&
                  !_headingTags.contains(tag) &&
                  tag != 'div' &&
                  !(tag == 'center' && keepsHtmlElement(options, 'center'))) {
                final String? elemId = _extractCleanId(node);
                if (elemId != null) {
                  _attachElementIdToBlocks(
                    out,
                    startIndex: beforeCount,
                    elemId: elemId,
                    idPrefix: idPrefix,
                    span: _spanForElement(node),
                  );
                }
              }
              if (_fold && _foldsToOwnNode(tag)) {
                final Set<MarkdownBlockNode> units = _foldUnits ??=
                    Set<MarkdownBlockNode>.identity();
                for (int k = beforeCount; k < out.length; k++) {
                  units.add(out[k]);
                }
              }
              if (recording != null) {
                _endFoldUnit(node, recording, out);
              }
            }
          } else {
            final bool flattenTransparent =
                ((!_resolveHtml && tag == 'div') ||
                    tag == 'section' ||
                    tag == 'article' ||
                    tag == 'header' ||
                    tag == 'footer' ||
                    tag == 'main' ||
                    tag == 'aside' ||
                    tag == 'nav' ||
                    tag == 'fieldset' ||
                    tag == 'address') &&
                _elemAlignment(node) == TableAlignment.none;
            if (flattenTransparent) {
              final String? elemId = _resolveHtml
                  ? _extractCleanId(node)
                  : null;
              final int beforeCount = out.length;
              out.addAll(
                _convertBlockChildren(node.children, idPrefix: idPrefix),
              );
              if (elemId != null) {
                _attachAnchorToBlocks(
                  out,
                  startIndex: beforeCount,
                  anchorId: elemId,
                  idPrefix: idPrefix,
                  span: _spanForElement(node),
                );
              }
            } else {
              final int beforeCount = out.length;
              _appendBlockElement(node, out: out, idPrefix: idPrefix);
              if (_resolveHtml &&
                  !_headingTags.contains(tag) &&
                  tag != 'div' &&
                  !(tag == 'center' && keepsHtmlElement(options, 'center'))) {
                final String? elemId = _extractCleanId(node);
                if (elemId != null) {
                  _attachElementIdToBlocks(
                    out,
                    startIndex: beforeCount,
                    elemId: elemId,
                    idPrefix: idPrefix,
                    span: _spanForElement(node),
                  );
                }
              }
            }
          }
          if (blockTouched) {
            _noteFootnoteAt(
              out,
              beforeBlock,
              emitted: out.length > beforeBlock,
            );
          }
          onEmitted?.call(i + 1);
        case HtmlElement():
        case HtmlText():
          pendingInlines.add(node);
      }
    }
    if (!spliced) {
      _flushPendingInlinesTo(pendingInlines, out, idPrefix: idPrefix);
    }
    // A first fragment ends with the flow it starts in.
    _foldFirstFragment = null;
    _firstFragmentFootnote = false;
    onEmitted?.call(endIdx + 1);
    if (run != null) {
      _endFlowList(
        run,
        owner!,
        out,
        spliced: spliced,
        sawFootnote: _footnoteTouches != flowTouchesStart,
      );
    }
  }

  /// Starts recording the conversion of [owner]'s children, the flow list
  /// from [startIdx] to [endIdx], when [owner] is open on a run's spine,
  /// and takes the plan of [owner], a copy a resumed run made, to read what
  /// the children it shares converted to; `null` when neither applies.
  _FlowListRun? _beginFlowList(
    HtmlElement owner,
    int startIdx,
    int endIdx, {
    required bool isTopLevel,
    required bool contained,
    required int outBase,
  }) {
    HtmlElement? original = owner._standsFor;
    (int, int)? copied;
    if (original != null) {
      copied = _copiedChildren(original, owner);
      if (copied == null) {
        // The step that copied it changed its children's places.
        owner
          .._standsFor = null
          .._spine = false;
        original = null;
      }
    }
    // A copy reads the plan of the element it stands for, which the run's
    // end lets go of ([releaseFlowSplices]).
    final _FlowSplice? splice = owner._flowSplice ?? original?._flowSplice;
    owner._flowSplice = null;
    if (splice == null && !owner._spine) {
      return null;
    }
    final _FlowListRun run = _FlowListRun(
      record: owner._spine
          ? _FlowRecord(
              startIdx: startIdx,
              endIdx: endIdx,
              isTopLevel: isTopLevel,
              wrappers: List<HtmlWrapperEntry>.of(_activeWrappers),
              headingLevel: _activeHeadingLevel,
              ulDepth: _ulDepth,
              olDepth: _olDepth,
              enclosingListOrdered: List<bool>.of(_enclosingListOrdered),
            )
          : null,
      splice: splice,
      startIdx: startIdx,
      endIdx: endIdx,
      isTopLevel: isTopLevel,
      contained: contained,
      outBase: outBase,
      blocks: _blockCount,
      inlines: _inlineCount,
      items: _listItemCount,
      nested: _nestedOutsideMemos,
      outerUl: _stretchUl,
      outerOl: _stretchOl,
      outerHeadings: _stretchHeadings,
    );
    run.convertedFrom = outBase;
    if (copied != null && copied.$1 < copied.$2 && splice != null) {
      // A child the step copied is one a later conversion reads only when
      // the step gives the same copy again, as the sanitizer does for a
      // subtree its record covers: the blocks taken from a record stand
      // before and after the children that are not those of the element
      // the record was made for.
      final HtmlElement? prefixOwner = splice.prefixFrom?._flowRecord?.owner;
      int before = 0;
      if (prefixOwner != null) {
        final int limit = prefixOwner._childCount < owner._childCount
            ? prefixOwner._childCount
            : owner._childCount;
        while (before < limit &&
            identical(owner._childAt(before), prefixOwner._childAt(before))) {
          before++;
        }
      }
      run.sharedBefore = before;
      final HtmlElement? suffixOwner = splice.suffixFrom?._flowRecord?.owner;
      int from = owner._childCount;
      if (suffixOwner != null && splice.suffixNew >= 0) {
        final int by = splice.suffixOld - splice.suffixNew;
        while (from > splice.suffixNew &&
            from - 1 + by < suffixOwner._childCount &&
            identical(
              owner._childAt(from - 1),
              suffixOwner._childAt(from - 1 + by),
            )) {
          from--;
        }
      }
      run.sharedFrom = from;
    }
    _stretchUl = 0;
    _stretchOl = 0;
    _stretchHeadings = false;
    return run;
  }

  /// For [copy], a copy a step after the builder made of [original] that
  /// holds at each place a child of the same kind and tag as [original]
  /// does there (the step left each child where it was): the range of the
  /// children the step copied, from the first to one past the last (empty
  /// when it copied none); `null` when a place holds another kind.
  static (int, int)? _copiedChildren(HtmlElement original, HtmlElement copy) {
    final int count = copy._childCount;
    if (original._childCount != count) {
      return null;
    }
    int first = count;
    int end = 0;
    for (int i = 0; i < count; i++) {
      final HtmlNode a = original._childAt(i);
      final HtmlNode b = copy._childAt(i);
      if (identical(a, b)) {
        continue;
      }
      if (a is HtmlElement) {
        if (b is! HtmlElement || a.tagId != b.tagId) {
          return null;
        }
      } else if (a.runtimeType != b.runtimeType) {
        return null;
      }
      if (i < first) {
        first = i;
      }
      end = i + 1;
    }
    return (first, end);
  }

  /// Whether [record] was converted in the context the list [run] is being
  /// converted in, over children that start where [run]'s do.
  bool _flowContextIs(_FlowRecord record, _FlowListRun run) {
    if (record.startIdx != run.startIdx ||
        record.isTopLevel != run.isTopLevel ||
        record.headingLevel != _activeHeadingLevel ||
        record.ulDepth != _ulDepth ||
        record.olDepth != _olDepth ||
        record.wrappers.length != _activeWrappers.length ||
        record.enclosingListOrdered.length != _enclosingListOrdered.length) {
      return false;
    }
    for (int i = 0; i < record.wrappers.length; i++) {
      if (record.wrappers[i] != _activeWrappers[i]) {
        return false;
      }
    }
    for (int i = 0; i < record.enclosingListOrdered.length; i++) {
      if (record.enclosingListOrdered[i] != _enclosingListOrdered[i]) {
        return false;
      }
    }
    return true;
  }

  /// Applies what a stretch of a recorded list reached, [ul] and [ol], to
  /// the conversion's deepest lists, as the units of the stretch did.
  void _reachFlow(_FlowListRun run, int ul, int ol) {
    if (ul > _maxUlDepth) {
      _maxUlDepth = ul;
    }
    if (ol > _maxOlDepth) {
      _maxOlDepth = ol;
    }
    if (ul > _unitMaxUl) {
      _unitMaxUl = ul;
    }
    if (ol > _unitMaxOl) {
      _unitMaxOl = ol;
    }
    if (ul > run.ul) {
      run.ul = ul;
    }
    if (ol > run.ol) {
      run.ol = ol;
    }
  }

  /// Takes, for the list [run] converts, what its children before the last
  /// mark of the plan's [_FlowSplice.prefixFrom] record at or before the
  /// children it shares converted to, and answers the child the conversion
  /// goes on from.
  int _spliceFlowPrefix(
    _FlowListRun run,
    List<MarkdownBlockNode> out,
    int startIdx,
    int endIdx,
  ) {
    final _FlowSplice splice = run.splice!;
    final _FlowRecord? old = splice.prefixFrom?._flowRecord;
    if (old == null || !_flowContextIs(old, run)) {
      return startIdx;
    }
    int limit = splice.prefixLength < endIdx ? splice.prefixLength : endIdx;
    if (run.sharedBefore < limit) {
      limit = run.sharedBefore;
    }
    int k = old.markAtOrBefore(limit);
    // A stretch whose conversion made a node an id of the conversion's
    // own names converts again, as a conversion with no record does: the
    // blocks taken are those before the first such stretch.
    if (k >= 0 && old.nested(k) > 0) {
      int lo = 0;
      int hi = k;
      while (lo < hi) {
        final int mid = (lo + hi) >> 1;
        if (old.nested(mid) > 0) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      k = lo - 1;
    }
    if (k < 0) {
      return startIdx;
    }
    final int at = old.index(k);
    final int admitted = old.admitted(k);
    if (at <= startIdx ||
        admitted < _admittedSlots ||
        admitted > _openSlots.length) {
      return startIdx;
    }
    final (int ul, int ol, bool headings) = old.reached(0, k + 1);
    final int blocks = old.blocks(k);
    final int inlines = old.inlines(k);
    final int items = old.items(k);
    if (headings ||
        _blockCount + blocks > budgets.maxHtmlBlocks ||
        _inlineCount + inlines > budgets.maxHtmlInlines ||
        !_itemsFit(items, old.capsItems ? old.itemsBefore : null)) {
      return startIdx;
    }
    assert(() {
      _flowSplicedParts.current?.count++;
      return true;
    }());
    final int pos = old.pos(k);
    // The blocks go in at once, the output grown once to hold them.
    out.addAll(old.out.sublist(old.outBase, old.outBase + pos));
    if (!run.contained) {
      _noteFlowParts(old, 0, pos);
    }
    // The blocks before the mark took the slots the containers open around
    // them held there.
    _admittedSlots = admitted;
    _blockCount += blocks;
    _inlineCount += inlines;
    _listItemCount += items;
    _holdsIds = _holdsIds || old.holdsIds;
    _capsItems = _capsItems || old.capsItems;
    _reachFlow(run, ul, ol);
    final _FlowRecord? record = run.record;
    if (record != null) {
      record._addMarksOf(old, 0, k + 1);
      if (old.lastFixed < pos) {
        record.lastFixed = old.lastFixed;
      } else {
        // A block before the mark that holds child blocks: the last one
        // before it.
        for (int p = pos - 1; p >= 0; p--) {
          if (_holdsChildBlocks(old.out[old.outBase + p])) {
            record.lastFixed = p;
            break;
          }
        }
      }
    }
    run
      ..convertedFrom = out.length
      ..prefixFrom = old
      ..prefixParts = pos;
    return at;
  }

  /// Marks child [at] of the list [run] converts, where its state is its
  /// context alone, with [outLength] blocks converted.
  void _markFlow(_FlowListRun run, int at, int outLength) {
    final _FlowRecord? record = run.record;
    if (record == null ||
        (record.marks > 0 && record.index(record.marks - 1) == at)) {
      return;
    }
    record._addMark(
      at,
      outLength,
      _blockCount - run.blocks,
      _inlineCount - run.inlines,
      _listItemCount - run.items,
      _nestedOutsideMemos - run.nested,
      _admittedSlots,
      _stretchUl,
      _stretchOl,
      _stretchHeadings,
    );
    if (_stretchUl > run.ul) {
      run.ul = _stretchUl;
    }
    if (_stretchOl > run.ol) {
      run.ol = _stretchOl;
    }
    run.headings = run.headings || _stretchHeadings;
    _stretchUl = 0;
    _stretchOl = 0;
    _stretchHeadings = false;
  }

  /// At child [at] of the list [run] converts, a mark from the plan's
  /// [_FlowSplice.suffixNew] on: takes what the children of the plan's
  /// [_FlowSplice.suffixFrom] from the same child on converted to, moved,
  /// when its record marks that child in the same context and state and
  /// nothing after it made a heading, a move can shift each block whole,
  /// and the budgets have room; answers whether it did.
  bool _spliceFlowSuffix(
    _FlowListRun run,
    List<MarkdownBlockNode> out,
    int at,
    int endIdx,
  ) {
    final _FlowSplice splice = run.splice!;
    if (at < splice.suffixNew || at < run.sharedFrom) {
      return false;
    }
    final _FlowRecord? old = splice.suffixFrom!._flowRecord;
    final int was = at - splice.suffixNew + splice.suffixOld;
    if (old == null ||
        old.endIdx - was != endIdx - at ||
        old.endAdmitted > _openSlots.length ||
        !(run.suffixContext ??= _flowContextIs(old, run))) {
      return false;
    }
    final int k = old.markAtOrBefore(was);
    if (k < 0 || old.index(k) != was || old.admitted(k) != _admittedSlots) {
      return false;
    }
    final int marks = old.marks;
    final (int ul, int ol, bool headings) = old.reached(k + 1, marks + 1);
    final int d = splice.offsetDelta;
    final int ld = splice.lineDelta;
    final int oldPos = old.pos(k);
    final int oldBlocks = old.blocks(k);
    final int oldInlines = old.inlines(k);
    final int oldItems = old.items(k);
    final int oldNested = old.nested(k);
    final int blocks = old.endBlocks - oldBlocks;
    final int inlines = old.endInlines - oldInlines;
    final int items = old.endItems - oldItems;
    if (headings ||
        old.sawFootnote ||
        old.endNested != oldNested ||
        ((d != 0 || ld != 0) && old.lastFixed >= oldPos) ||
        _blockCount + blocks > budgets.maxHtmlBlocks ||
        _inlineCount + inlines > budgets.maxHtmlInlines ||
        !_itemsFit(items, old.capsItems ? old.itemsBefore + oldItems : null)) {
      return false;
    }
    assert(() {
      _flowSplicedParts.current?.count++;
      return true;
    }());
    final int end = out.length;
    final int base = end - run.outBase;
    final List<MarkdownBlockNode> from = old.out;
    // The blocks from [keptFrom] on each hold what rebinding the block
    // they move gives ([rebindMatchedBlockKeepsNext]).
    int keptFrom = end;
    final HtmlMovedLayer? layer = splice.movedLayer;
    final _MovedLayerReader? moved = layer == null || (d == 0 && ld == 0)
        ? null
        : _MovedLayerReader(layer);
    final List<int> flags = old.flags;
    for (int p = old.outBase + oldPos; p < old.outBase + old.endPos; p++) {
      final MarkdownBlockNode was = from[p];
      // A node of the Markdown layer is in the new layer too, moved.
      final MarkdownBlockNode? taken =
          moved != null && flags[p - old.outBase] & 2 != 0
          ? moved.movedFrom(was)
          : null;
      assert(
        taken == null || isMovedPart(taken, was, d, ld),
        'the Markdown layer moves its blocks as the edit moves the source',
      );
      final MarkdownBlockNode part = taken ?? shiftedFoldPart(was, d, ld);
      out.add(part);
      if (!identical(part, was) && !_movedKeepsBinding(was, part)) {
        keptFrom = out.length;
      }
    }
    run.keptTailFrom = keptFrom - run.outBase;
    if (!run.contained) {
      _noteFlowParts(old, oldPos, old.endPos, into: out, at: end);
    }
    run
      ..convertedTo = end
      ..suffixFrom = old
      ..suffixPos = base
      ..suffixFromPos = oldPos;
    final _FlowRecord? record = run.record;
    if (record != null) {
      _scanFlowFixed(run, out, end);
      final int byPos = base - oldPos;
      record._addMarksOf(
        old,
        k + 1,
        marks - k - 1,
        byIndex: at - was,
        byPos: byPos,
        byBlocks: _blockCount - run.blocks - oldBlocks,
        byInlines: _inlineCount - run.inlines - oldInlines,
        byItems: _listItemCount - run.items - oldItems,
        byNested: _nestedOutsideMemos - run.nested - oldNested,
      );
      record
        ..finalUl = old.finalUl
        ..finalOl = old.finalOl
        ..finalHeadings = old.finalHeadings;
      if (old.lastFixed >= oldPos) {
        record.lastFixed = old.lastFixed + byPos;
      }
    }
    _blockCount += blocks;
    _inlineCount += inlines;
    _listItemCount += items;
    _holdsIds = _holdsIds || old.holdsIds;
    _capsItems = _capsItems || old.capsItems;
    _admittedSlots = old.endAdmitted;
    _reachFlow(run, ul, ol);
    return true;
  }

  /// Whether [part], [was] moved to another span, holds what rebinding
  /// [was] onto it gives: a leaf whose move kept its id and content
  /// identity, with no run's tree on either.
  static bool _movedKeepsBinding(
    MarkdownBlockNode was,
    MarkdownBlockNode part,
  ) {
    final bool keeps =
        (part is ParagraphNode ||
            part is HeadingNode ||
            part is CodeBlockNode ||
            part is MathBlockNode ||
            part is ThematicBreakNode) &&
        !hasHtmlRunAttachment(was) &&
        !hasHtmlRunAttachment(part) &&
        part.span != was.span;
    assert(
      keeps == rebindMatchedBlockKeepsNext(was, part),
      'a moved leaf keeps its id and content identity',
    );
    return keeps;
  }

  /// Records in [run]'s record the last block of [out] from the one the
  /// conversion made first up to [end] that holds child blocks.
  void _scanFlowFixed(_FlowListRun run, List<MarkdownBlockNode> out, int end) {
    final _FlowRecord record = run.record!;
    for (int p = end - 1; p >= run.convertedFrom; p--) {
      if (_holdsChildBlocks(out[p])) {
        record.lastFixed = p - run.outBase;
        return;
      }
    }
  }

  /// Notes the blocks of [record]'s list from [from] to [to] (places in
  /// the list's own output), which a conversion took from the record at
  /// place [at] of its output [into] (moved there; the record's own blocks
  /// with no [into]), as the units and Markdown-layer nodes they
  /// were in the conversion that recorded them ([_FlowRecord.flags]), for
  /// the lists that read them: a fold list, the memo of a unit and the
  /// record of the list around it, all of which read the output the blocks
  /// stand in. A list whose blocks a node of its own holds has no such
  /// reader ([_FlowListRun.contained]).
  void _noteFlowParts(
    _FlowRecord record,
    int from,
    int to, {
    List<MarkdownBlockNode>? into,
    int at = 0,
  }) {
    assert(() {
      _flowNotedParts.current?.count += to - from;
      return true;
    }());
    final List<int> flags = record.flags;
    final List<MarkdownBlockNode> out = record.out;
    for (int p = from; p < to; p++) {
      final int flag = flags[p];
      if (flag == 0) {
        continue;
      }
      final MarkdownBlockNode part = into == null
          ? out[record.outBase + p]
          : into[at + p - from];
      if (flag & 1 != 0) {
        (_foldUnits ??= Set<MarkdownBlockNode>.identity()).add(part);
      }
      if (flag & 2 != 0) {
        (_foldOriginals ??= Set<MarkdownBlockNode>.identity()).add(part);
      }
      if (flag & 4 != 0) {
        _noteOverAddedLineEnd(part);
      }
    }
  }

  static bool _holdsChildBlocks(MarkdownBlockNode block) {
    if (!holdsChildBlockLists(block)) {
      return false;
    }
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
      if (list.isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  /// Ends the list [run] converted into [out], [spliced] when its last
  /// children's blocks came from a record: records [owner]'s record when
  /// no budget refused a node, and gives what the list reached to the
  /// list around it.
  void _endFlowList(
    _FlowListRun run,
    HtmlElement owner,
    List<MarkdownBlockNode> out, {
    required bool spliced,
    bool sawFootnote = false,
  }) {
    final _FlowRecord? record = run.record;
    if (!spliced) {
      if (_stretchUl > run.ul) {
        run.ul = _stretchUl;
      }
      if (_stretchOl > run.ol) {
        run.ol = _stretchOl;
      }
      run.headings = run.headings || _stretchHeadings;
    }
    if (record != null) {
      if (_stopped) {
        owner._flowRecord = null;
      } else {
        if (!spliced) {
          record
            ..finalUl = _stretchUl
            ..finalOl = _stretchOl
            ..finalHeadings = _stretchHeadings;
          _scanFlowFixed(run, out, out.length);
        }
        if (sawFootnote) {
          record.sawFootnote = true;
        }
        if (record.finalUl > 0 || record.finalOl > 0 || record.finalHeadings) {
          record.reaches = true;
        }
        record
          ..flags = _flowFlags(run, out)
          ..owner = owner
          ..out = out
          ..outBase = run.outBase
          ..endPos = out.length - run.outBase
          ..endBlocks = _blockCount - run.blocks
          ..endInlines = _inlineCount - run.inlines
          ..endItems = _listItemCount - run.items
          ..endNested = _nestedOutsideMemos - run.nested
          ..endAdmitted = _admittedSlots
          ..holdsIds = _holdsIds
          ..itemsBefore = run.items
          ..capsItems = _capsItems;
        owner._flowRecord = record;
        owner._standsFor?._flowRecord = record;
      }
    }
    _stretchUl = run.ul > run.outerUl ? run.ul : run.outerUl;
    _stretchOl = run.ol > run.outerOl ? run.ol : run.outerOl;
    _stretchHeadings = run.headings || run.outerHeadings;
    _endedFlowRun = run;
  }

  /// Whether each block of the output [out] of the list [run] converted is
  /// a unit (bit 0), a node of the Markdown layer (bit 1) or one whose
  /// content goes on over the line feed added after the source (bit 2,
  /// [_isOverAddedLineEnd]): read from the
  /// records the list took blocks from, and from the sets for those it
  /// converted. A fold list's mapping reads the blocks of its own list and
  /// those of the lists of elements nested in it alike.
  List<int> _flowFlags(_FlowListRun run, List<MarkdownBlockNode> out) {
    final int count = out.length - run.outBase;
    final List<int> flags = List<int>.filled(count, 0);
    final _FlowRecord? prefix = run.prefixFrom;
    if (prefix != null) {
      flags.setRange(0, run.prefixParts, prefix.flags);
    }
    final int convertedEnd = run.convertedTo < 0 ? out.length : run.convertedTo;
    final Set<MarkdownBlockNode>? units = _foldUnits;
    final Set<MarkdownBlockNode>? originals = _foldOriginals;
    for (int p = run.convertedFrom; p < convertedEnd; p++) {
      final MarkdownBlockNode part = out[p];
      flags[p - run.outBase] =
          ((units?.contains(part) ?? false) ? 1 : 0) |
          ((originals?.contains(part) ?? false) ? 2 : 0) |
          (_isOverAddedLineEnd(part.span) ? 4 : 0);
    }
    final _FlowRecord? suffix = run.suffixFrom;
    if (suffix != null) {
      flags.setRange(run.suffixPos, count, suffix.flags, run.suffixFromPos);
    }
    return flags;
  }

  void _collectTopLevelBlocks(
    List<HtmlNode> nodes, {
    required List<MarkdownBlockNode> out,
  }) {
    if (_stopped) {
      return;
    }
    final MathBlockNode? wholeMath = _tryBuildWholeDisplayMath(
      nodes,
      idPrefix: parentBlockId,
    );
    if (wholeMath != null) {
      out.add(wholeMath);
      return;
    }
    _convertFlowNodes(
      nodes,
      out: out,
      idPrefix: parentBlockId,
      isTopLevel: true,
    );
  }

  void _attachElementIdToBlocks(
    List<MarkdownBlockNode> out, {
    required int startIndex,
    required String elemId,
    required String idPrefix,
    required SourceSpan span,
  }) {
    if (out.length == startIndex + 1) {
      final MarkdownBlockNode block = out[startIndex];
      if (block is AlignedBlockNode) {
        final String? existing = rawAlignedAnchorId(block);
        if (existing == elemId) {
          return;
        }
        if (existing == null) {
          out[startIndex] = carryRunAttachment(
            block,
            rebindFrozenAlignedBlock(
              block,
              children: block.children,
              anchorId: elemId,
            ),
          );
          return;
        }
      }
    }
    _attachAnchorToBlocks(
      out,
      startIndex: startIndex,
      anchorId: elemId,
      idPrefix: idPrefix,
      span: span,
    );
  }

  /// Converts [nodes] into a child list of its own. With an [owner], a node
  /// the caller makes for it holds the list as its children.
  List<MarkdownBlockNode> _convertBlockChildren(
    List<HtmlNode> nodes, {
    required String idPrefix,
    HtmlElement? owner,
  }) {
    if (_stopped) {
      return emptyFrozenBlockList;
    }
    final MathBlockNode? wholeMath = _tryBuildWholeDisplayMath(
      nodes,
      idPrefix: idPrefix,
    );
    if (wholeMath != null) {
      return _freezeBlocks(<MarkdownBlockNode>[wholeMath]);
    }
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    _endedFlowRun = null;
    _convertFlowNodes(
      nodes,
      out: out,
      idPrefix: idPrefix,
      isTopLevel: false,
      owner: owner,
      contained: owner != null,
    );
    final List<MarkdownBlockNode> frozen = _freezeBlocks(out);
    final _FlowListRun? run = _endedFlowRun;
    final _FlowRecord? record = run?.record;
    if (run != null &&
        record != null &&
        run.outBase == 0 &&
        identical(record.out, out)) {
      _noteChildEnds(run, record, frozen);
    }
    return frozen;
  }

  /// Records [frozen], the child list [run] converted into the output its
  /// [record] holds, as the list the record's blocks stand in, and, when
  /// the list took children from the records of the lists of the previous
  /// fold, what it shares with each ([_childEnds]): the blocks taken before
  /// the edit are that list's own, and the blocks moved after it hold what
  /// a rebind of that list's gives.
  void _noteChildEnds(
    _FlowListRun run,
    _FlowRecord record,
    List<MarkdownBlockNode> frozen,
  ) {
    record.view = frozen;
    final List<MarkdownBlockNode>? headOf = run.prefixFrom?.view;
    final List<MarkdownBlockNode>? tailOf = run.suffixFrom?.view;
    final int head = headOf == null ? 0 : run.prefixParts;
    final int tail = tailOf == null || run.keptTailFrom < 0
        ? 0
        : frozen.length - run.keptTailFrom;
    if (head > 0 || tail > 0) {
      (_childEnds ??=
          Map<List<MarkdownBlockNode>, KnownChildEnds>.identity())[frozen] = (
        headOf: headOf,
        head: head,
        tailOf: tailOf,
        tail: tail,
      );
    }
  }

  // Mapping a run of the document stream at its home: the converter's
  // rules for the elements a Markdown block's tag opened
  // ([convertFoldRunTree]).

  /// Whether the element [tag] maps to a fold-layer node of its own at a
  /// Markdown container's level: every `div` (an [AlignedBlockNode]), a
  /// `details`, and a `figure` or `center` the tag set keeps.
  bool _foldsToOwnNode(String tag) =>
      tag == 'div' ||
      tag == 'details' ||
      ((tag == 'figure' || tag == 'center') && keepsHtmlElement(options, tag));

  /// Converts [nodes], the children of the run's root or of an element a
  /// Markdown container opened, by the mapping rules: each Markdown part
  /// and container to its own node, each element [_foldsToOwnNode] names
  /// to its own node, and each maximal run of the blocks other content
  /// converts to between them to one [HtmlBlockNode] whose literal and span
  /// cover their source.
  ///
  /// At the run's [root], the last such [HtmlBlockNode] of a conversion a
  /// budget stopped records the rest in its fragment.
  List<MarkdownBlockNode> _convertFoldChildList(
    List<HtmlNode> nodes, {
    required String idPrefix,
    bool root = false,
    HtmlElement? owner,
  }) {
    final List<MarkdownBlockNode> converted = <MarkdownBlockNode>[];
    final List<MarkdownBlockNode>? outerRoot = _rootConverted;
    if (root && _tracksFootnoteStart) {
      _rootConverted = converted;
    }
    _convertFlowNodes(
      nodes,
      out: converted,
      idPrefix: idPrefix,
      isTopLevel: true,
      owner: owner,
    );
    if (root && _tracksFootnoteStart) {
      _rootConverted = outerRoot;
    }
    final Set<MarkdownBlockNode> units = _foldUnits ??=
        Set<MarkdownBlockNode>.identity();
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    final int? sec = root ? _sectionConvertedStart : null;
    int i = 0;
    while (i < converted.length) {
      if (units.contains(converted[i])) {
        if (sec != null && _sectionFoldStart == null && i >= sec) {
          _sectionFoldStart = out.length;
        }
        out.add(converted[i]);
        i++;
        continue;
      }
      int j = i + 1;
      while (j < converted.length && !units.contains(converted[j])) {
        j++;
      }
      if (sec != null && _sectionFoldStart == null && j > sec) {
        _sectionFoldStart = out.length;
      }
      out.add(
        _foldGroup(
          converted.sublist(i, j),
          idPrefix: idPrefix,
          restOmitted: root && _stopped && j == converted.length,
        ),
      );
      i = j;
    }
    return out;
  }

  /// The [HtmlBlockNode] that [converted], blocks converted from content no
  /// Markdown block's tag opened, gather into: its literal and span cover
  /// their source, its block type is that of the HTML block it starts in (7
  /// for content from inline raw tags), and its resolved blocks are
  /// [converted], those under [idPrefix] taking the node's id as theirs.
  HtmlBlockNode _foldGroup(
    List<MarkdownBlockNode> converted, {
    required String idPrefix,
    required bool restOmitted,
  }) {
    // The blocks converted from HTML take the group node's id as the prefix
    // of theirs, as an HTML block's resolved blocks do; Markdown parts keep
    // their own ids.
    final String blockId = _nextFoldNodeId();
    final List<MarkdownBlockNode> blocks = idPrefix == blockId
        ? converted
        : rebindResolvedHtmlFragmentIds(
            ResolvedHtmlFragment(
              blocks: _freezeBlocks(converted),
              headingBindings:
                  const <({HtmlElement element, List<int> path})>[],
              restOmitted: false,
            ),
            idPrefix,
            blockId,
          ).blocks;
    int start = -1;
    int end = -1;
    int startLine = 0;
    int endLine = 0;
    bool overAddedLineEnd = false;
    for (final MarkdownBlockNode block in blocks) {
      final SourceSpan span = block.span;
      if (span == SourceSpan.zero) {
        continue;
      }
      overAddedLineEnd |= _isOverAddedLineEnd(span);
      if (start < 0 || span.startOffset < start) {
        start = span.startOffset;
        startLine = span.startLine;
      }
      if (span.endOffset > end) {
        end = span.endOffset;
        endLine = span.endLine;
      }
    }
    final SourceSpan span = start < 0
        ? SourceSpan.zero
        : createUncheckedSpan(
            startOffset: start,
            endOffset: end,
            startLine: startLine,
            endLine: endLine < startLine ? startLine : endLine,
          );
    // The fed HTML blocks are in document order with disjoint spans: the
    // last one starting at or before [start] is the only one that can
    // hold it.
    int blockType = 7;
    final List<HtmlBlockNode> fed = _foldHtmlBlocks;
    int lo = 0;
    int hi = fed.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (fed[mid].span.startOffset <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo > 0 && start >= 0 && start < fed[lo - 1].span.endOffset) {
      blockType = fed[lo - 1].blockType;
    }
    final List<MarkdownBlockNode> frozen = _freezeBlocks(blocks);
    final HtmlBlockNode node = createFrozenHtmlBlockNode(
      blockId: blockId,
      literal: start < 0
          ? ''
          : _foldSource!.substring(
              start,
              overAddedLineEnd ? _foldSource!.end : end,
            ),
      blockType: blockType,
      span: span,
      literalMap: null,
      options: options,
      preResolved: ResolvedHtmlFragment(
        blocks: frozen,
        // A Markdown heading the group holds as a part is one of its
        // headings too.
        hasHeadings: containsHeadingInBlocks(frozen),
        maxUlDepth: _maxUlDepth,
        maxOlDepth: _maxOlDepth,
        headingBindings: _collectHeadingBindings(frozen),
        hasCustomHeadingSlugs: _hasCustomHeadingSlugs,
        tree: _foldTree,
        gathersRunBlocks: true,
        restOmitted: restOmitted,
      ),
    );
    (_foldUnits ??= Set<MarkdownBlockNode>.identity()).add(node);
    return node;
  }

  /// Converts [elem], an element whose start tag a Markdown block fed,
  /// appending what it maps to to [out]:
  ///
  /// - an element that stands for its block whole maps to the block (rule
  ///   2), rebuilt as a fresh instance under a wrapper chain;
  /// - a container's element maps to that container's kind with the same
  ///   block id and span start, its children by these same rules after the
  ///   children it held before the run (rule 1);
  /// - the element of an open block maps to the block's own node, its
  ///   inline content paired by the builder (rule 3).
  void _appendFoldPart(
    HtmlElement elem, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    if (_stopped) {
      return;
    }
    final _MarkdownBlockMark mark = elem._blockMark!;
    final MarkdownBlockNode block = mark.block;
    // A list reads the blocks before it, and a container the run was
    // seeded with the children it kept, so neither converts through a memo.
    final bool memoable =
        !(block is ListNode && !mark.carrier) &&
        block is! FootnoteDefinitionNode &&
        mark.prefixCount == 0 &&
        _foldKeptChildren?[block] == null;
    if (memoable && _foldUnitFromMemo(elem, out)) {
      return;
    }
    if (!memoable) {
      assert(() {
        _foldUnitConversions.current?.count++;
        _foldUnitReads.current?.count++;
        return true;
      }());
    }
    final _FoldUnitRecording? recording = memoable ? _beginFoldUnit(out) : null;
    _appendFoldPartConverted(elem, mark, block, out: out, idPrefix: idPrefix);
    if (recording != null) {
      _endFoldUnit(elem, recording, out);
    }
  }

  /// Converts [elem], a Markdown part whose [mark] records [block], with no
  /// memo: [_appendFoldPart]'s rules.
  void _appendFoldPartConverted(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    MarkdownBlockNode block, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    if (mark.isSectionList) {
      out.addAll(_convertFoldChildList(elem.children, idPrefix: idPrefix));
      return;
    }
    final List<MarkdownBlockNode> parts = <MarkdownBlockNode>[];
    if (mark.carrier) {
      parts.add(_foldLeaf(block));
    } else {
      switch (block) {
        case ListNode():
          final ListNode? list = _foldList(
            elem,
            mark,
            block,
            leading: out,
            idPrefix: idPrefix,
          );
          if (list != null) {
            parts.add(list);
          }
        case ListItemNode():
          parts.add(_foldBareItem(elem, mark, block, idPrefix: idPrefix));
        case BlockQuoteNode() || AlertNode():
          parts.add(_foldQuote(elem, mark, block, idPrefix: idPrefix));
        case FootnoteSectionNode():
          parts.add(_foldSection(elem, mark, block, idPrefix: idPrefix));
        case FootnoteDefinitionNode():
          // An item a raw end tag moved out of the section: the HTML parser
          // keeps it, so it stays a definition, with its id and back
          // references.
          parts.add(_foldDefinition(elem, mark, block, idPrefix: idPrefix));
        case ParagraphNode():
          if (_containsBlockDescendant(elem)) {
            // A tight item's paragraph whose raw tags opened blocks: its
            // first fragment is the paragraph, the blocks are the item's.
            _foldFirstFragment = block;
            parts.addAll(
              _convertFoldChildList(elem.children, idPrefix: idPrefix),
            );
          } else {
            parts.add(_foldParagraph(elem, block));
          }
        case HeadingNode():
          _foldHeading(elem, block, out: parts, idPrefix: idPrefix);
        case TableNode():
          final TableNode? table = _convertTable(elem, idPrefix: idPrefix);
          if (table != null) {
            MarkdownBlockNode bound = _withBlockId(table, block.blockId);
            bound = _withActiveContext(bound);
            parts.add(bound);
          }
        case DefinitionListNode():
          final int before = parts.length;
          _appendDefinitionList(elem, out: parts, idPrefix: idPrefix);
          for (int k = parts.length - 1; k >= before; k--) {
            if (parts[k] is DefinitionListNode) {
              parts[k] = _withBlockId(parts[k], block.blockId);
              break;
            }
          }
          _attachActiveContextRange(parts, before);
        default:
          // A leaf whose element holds its content under inline elements
          // tree construction reconstructed there (a fence under a `<b>`
          // left open): those wrap the block as an outer wrapper does.
          final int pushed = _pushInnerWrappers(elem);
          parts.add(_foldLeaf(block));
          _activeWrappers.length -= pushed;
      }
    }
    final Set<MarkdownBlockNode> units = _foldUnits ??=
        Set<MarkdownBlockNode>.identity();
    units.addAll(parts);
    out.addAll(parts);
  }

  /// Pushes onto the active wrappers the entry of each inline element on
  /// the chain of first element children from [elem] down to the first
  /// element a Markdown node opened, and answers how many it pushed.
  int _pushInnerWrappers(HtmlElement elem) {
    int pushed = 0;
    HtmlElement current = elem;
    while (true) {
      HtmlElement? next;
      for (final HtmlNode child in current.children) {
        if (child is HtmlElement) {
          next = child;
          break;
        }
      }
      if (next == null || next._isMarkdownOrigin) {
        return pushed;
      }
      final HtmlWrapperEntry? entry = _wrapperInfoFor(next).entry;
      if (entry != null) {
        _activeWrappers.add(entry);
        pushed++;
      }
      current = next;
    }
  }

  /// [block], a Markdown part, as the fold layer holds it here (rule 2):
  /// the block itself, or under a wrapper chain or heading group a fresh
  /// instance with the wrappers in its inline content and the chain in its
  /// [HtmlInheritedContext].
  MarkdownBlockNode _foldLeaf(MarkdownBlockNode block) {
    if (_activeWrappers.isEmpty && _activeHeadingLevel == null) {
      (_foldOriginals ??= Set<MarkdownBlockNode>.identity()).add(block);
      return block;
    }
    MarkdownBlockNode fresh = _freshFoldCopy(block, wrap: true);
    fresh = _withActiveContext(fresh);
    return fresh;
  }

  /// A fresh instance of [block], its own content identity and [block]'s
  /// inherited context, with the active wrappers applied to its inline
  /// content when [wrap] holds.
  MarkdownBlockNode _freshFoldCopy(
    MarkdownBlockNode block, {
    required bool wrap,
  }) {
    final MarkdownBlockNode fresh = _freshFoldContent(block, wrap: wrap);
    final HtmlInheritedContext? context = htmlInheritedContextOf(block);
    return context == null ? fresh : attachHtmlInheritedContext(fresh, context);
  }

  MarkdownBlockNode _freshFoldContent(
    MarkdownBlockNode block, {
    required bool wrap,
  }) {
    List<MarkdownInlineNode> inlines(List<MarkdownInlineNode> nodes) =>
        wrap ? _applyActiveWrappers(nodes) : nodes;
    TableCellNode cell(TableCellNode c) =>
        wrap ? rebindFrozenTableCell(c, children: inlines(c.children)) : c;
    final MarkdownBlockNode copied = switch (block) {
      ParagraphNode() => rebindFrozenParagraphNode(
        block,
        children: inlines(block.children),
      ),
      HeadingNode() => () {
        final bool hasExplicit = headingHasExplicitId(block, options);
        if (_activeHeadingLevel != null &&
            !headingAllowsGeneratedSlug(
              options,
              hasExplicitId: hasExplicit,
              isNested: true,
            )) {
          return createFrozenHeadingNode(
            blockId: block.blockId,
            level: block.level,
            text: block.text,
            outlineText: headingOutlineTextOf(block),
            slug: fixedHeadingSlug(
              options,
              explicitId: block.explicitId,
              hasExplicitId: hasExplicit,
            ),
            explicitId: block.explicitId,
            children: inlines(block.children),
            isSetext: block.isSetext,
            span: block.span,
          );
        }
        final HeadingNode next = rebindFrozenHeadingNode(
          block,
          children: inlines(block.children),
        );
        return carryHeadingSlugText(block, next);
      }(),
      CodeBlockNode() => createFrozenCodeBlockNode(
        blockId: block.blockId,
        literal: block.literal,
        info: block.info,
        language: block.language,
        isFenced: block.isFenced,
        isFenceClosed: block.isFenceClosed,
        codeUnitOffset: block.codeUnitOffset,
        barePre: rawCodeBlockIsBarePre(block),
        span: block.span,
      ),
      MathBlockNode() => createFrozenMathBlockNode(
        blockId: block.blockId,
        latex: block.latex,
        fenced: rawMathBlockIsFenced(block),
        span: block.span,
      ),
      ThematicBreakNode() => createFrozenThematicBreakNode(
        blockId: block.blockId,
        span: block.span,
      ),
      TableNode() => rebindFrozenTable(
        block,
        headers: _freezeCells(<TableCellNode>[
          for (final TableCellNode c in block.headers) cell(c),
        ]),
        rows: _freezeRows(<List<TableCellNode>>[
          for (final List<TableCellNode> row in block.rows)
            _freezeCells(<TableCellNode>[
              for (final TableCellNode c in row) cell(c),
            ]),
        ]),
        captions: block.captions,
      ),
      HtmlBlockNode() => rebindFrozenHtmlBlock(block, contentIdentity: null),
      BlockQuoteNode() => createFrozenBlockQuoteNode(
        blockId: block.blockId,
        children: block.children,
        span: block.span,
      ),
      AlertNode() => createFrozenAlertNode(
        blockId: block.blockId,
        kind: block.kind,
        title: block.title,
        children: block.children,
        span: block.span,
      ),
      ListNode() => rebindFrozenListNode(block, items: block.items),
      FootnoteSectionNode() => createFrozenFootnoteSectionNode(
        blockId: block.blockId,
        definitions: block.definitions,
        span: block.span,
      ),
      DetailsBlockNode() ||
      AlignedBlockNode() ||
      FigureBlockNode() ||
      DefinitionListNode() => _withBlockId(block, block.blockId),
      FrontmatterNode() || ListItemNode() || FootnoteDefinitionNode() => block,
    };
    if (_activeHeadingLevel != null &&
        copied is! HeadingNode &&
        blockContainsHeading(copied)) {
      return _markNestedHeadings(copied, level: _activeHeadingLevel!);
    }
    return copied;
  }

  /// Marks every [HeadingNode] inside a carried container [block] under an
  /// enclosing heading of [level] so inner headings carry [level] in their
  /// [HtmlInheritedContext] and take no generated slug.
  MarkdownBlockNode _markNestedHeadings(
    MarkdownBlockNode block, {
    required int level,
  }) {
    final List<HtmlWrapperEntry> wrappers = _activeWrappers.isEmpty
        ? const <HtmlWrapperEntry>[]
        : freezeFreshList<HtmlWrapperEntry>(
            List<HtmlWrapperEntry>.of(_activeWrappers),
          );

    late final MarkdownBlockNode Function(MarkdownBlockNode) walkBlock;

    List<MarkdownBlockNode> walkList(List<MarkdownBlockNode> blocks) {
      List<MarkdownBlockNode>? out;
      for (int i = 0; i < blocks.length; i++) {
        final MarkdownBlockNode b = blocks[i];
        final MarkdownBlockNode updated = walkBlock(b);
        if (!identical(updated, b)) {
          out ??= List<MarkdownBlockNode>.of(blocks);
          out[i] = updated;
        }
      }
      return out == null ? blocks : _freezeBlocks(out);
    }

    walkBlock = (MarkdownBlockNode node) {
      if (node is HeadingNode) {
        final bool hasExplicit = headingHasExplicitId(node, options);
        final HeadingNode created = createFrozenHeadingNode(
          blockId: node.blockId,
          level: node.level,
          text: node.text,
          outlineText: headingOutlineTextOf(node),
          slug: fixedHeadingSlug(
            options,
            explicitId: node.explicitId,
            hasExplicitId: hasExplicit,
          ),
          explicitId: node.explicitId,
          children: node.children,
          isSetext: node.isSetext,
          span: node.span,
        );
        final HeadingNode carried = carryRunAttachment(node, created);
        final HtmlInheritedContext? prev = htmlInheritedContextOf(node);
        return attachHtmlInheritedContext(
          carried,
          HtmlInheritedContext(
            wrappers: prev != null && prev.wrappers.isNotEmpty
                ? prev.wrappers
                : wrappers,
            headingLevel: level,
            leadsHeadingGroup: prev?.leadsHeadingGroup ?? false,
            endsHeadingLevel: prev?.endsHeadingLevel,
            restOmitted: prev?.restOmitted ?? false,
          ),
        );
      }
      if (node is! HtmlBlockNode) {
        return rebuildContainerBlock(node, walkBlock);
      }
      final ResolvedHtmlFragment? pre = rawPreResolvedHtmlFragment(node);
      if (pre == null || !pre.hasHeadings) {
        return node;
      }
      final List<MarkdownBlockNode> next = walkList(pre.blocks);
      return identical(next, pre.blocks)
          ? node
          : carryRunAttachment(
              node,
              rebindFrozenHtmlBlock(
                node,
                preResolved: withResolvedHtmlFragmentBlocks(pre, next),
                contentIdentity: null,
              ),
            );
    };

    return walkBlock(block);
  }

  /// Whether [a] holds the instances [b] holds, in order.
  static bool _sameBlocks(
    List<MarkdownBlockNode> a,
    List<MarkdownBlockNode> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!_isBlock(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }

  /// Whether [a] is [b]. The children of a block an edit moved are read at
  /// their new place each time they are asked for, as other instances of one
  /// content at one place.
  static bool _isBlock(MarkdownBlockNode a, MarkdownBlockNode b) =>
      identical(a, b) ||
      identical(a.contentIdentity, b.contentIdentity) &&
          a.blockId == b.blockId &&
          a.span == b.span &&
          identical(htmlInheritedContextOf(a), htmlInheritedContextOf(b)) &&
          identical(
            htmlRunAttachmentOf(a)?.runTree,
            htmlRunAttachmentOf(b)?.runTree,
          );

  /// The span of [block]'s node rebuilt from [elem]: [block]'s start, and
  /// the end of [elem]'s content (or of [kept], the last child kept from
  /// before the run, when that ends later).
  SourceSpan _foldSpanOf(
    MarkdownBlockNode block,
    HtmlElement elem, {
    MarkdownBlockNode? kept,
  }) {
    int end = elem.literalEnd;
    if (kept != null && kept.span.endOffset > end) {
      end = kept.span.endOffset;
    }
    return _foldSpanTo(block, end);
  }

  /// The span of [block]'s node rebuilt from content that ends at [end]:
  /// [block]'s start to [end].
  SourceSpan _foldSpanTo(MarkdownBlockNode block, int end) {
    final SourceSpan own = block.span;
    end = _inSource(end, _addedLineEnd);
    if (end == own.endOffset) {
      return own;
    }
    if (end < own.startOffset) {
      end = own.startOffset;
    }
    final int Function(int offset)? lineOf = openBlockLineOf;
    final int endLine = lineOf == null || end == own.startOffset
        ? own.startLine
        : lineOf(end - 1);
    return createUncheckedSpan(
      startOffset: own.startOffset,
      endOffset: end,
      startLine: own.startLine,
      endLine: endLine < own.startLine ? own.startLine : endLine,
    );
  }

  /// [node], which the fold made from the Markdown container [block], under
  /// the active wrapper chain and heading level.
  ///
  /// [node] is [block] itself when none of its children changed, as when it
  /// holds nothing: it then stands here as a leaf does ([_foldLeaf]), so the
  /// context a container holds depends on where it stands and not on whether
  /// the fold rebuilt it.
  @useResult
  MarkdownBlockNode _withFoldContext(
    MarkdownBlockNode node,
    MarkdownBlockNode block,
  ) => identical(node, block) ? _foldLeaf(block) : _withActiveContext(node);

  /// The children [elem], a block quote's or alert's element, maps to after
  /// the children [quote] held before the run (rule 1).
  MarkdownBlockNode _foldQuote(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    MarkdownBlockNode quote, {
    required String idPrefix,
  }) {
    final List<MarkdownBlockNode> own = quote is AlertNode
        ? quote.children
        : (quote as BlockQuoteNode).children;
    final List<MarkdownBlockNode> kept = _foldKept(mark, own);
    final List<MarkdownBlockNode> children = <MarkdownBlockNode>[
      ...kept,
      ..._convertFoldChildList(elem.children, idPrefix: idPrefix),
    ];
    final AlertMarkerLine? marker = mark.alertMarker;
    final MarkdownBlockNode node;
    if (marker != null &&
        !(_foldRootElements ??= _rootElementsOf(_foldTree!)).contains(elem)) {
      // GitHub draws an alert only from a blockquote its HTML leaves at the
      // top level; any other is a blockquote that starts with the marker.
      final MarkdownBlockNode? first = children.isEmpty ? null : children.first;
      if (marker.continues && first is ParagraphNode) {
        children[0] = createFrozenParagraphNode(
          blockId: first.blockId,
          children: freezeFreshList<MarkdownInlineNode>(<MarkdownInlineNode>[
            ...marker.inlines,
            ...first.children,
          ]),
          span: first.span,
        );
      } else {
        children.insert(
          0,
          createFrozenParagraphNode(
            blockId: _nextFoldNodeId(),
            children: freezeFreshList<MarkdownInlineNode>(marker.inlines),
            span: marker.lineSpan,
          ),
        );
      }
      // The quote holds the marker's paragraph, which an element holding
      // no content of its own does not reach.
      final SourceSpan span = _foldSpanOf(
        quote,
        elem,
        kept: kept.isEmpty ? null : kept.last,
      );
      final int markerEnd = children.first.span.endOffset;
      node = createFrozenBlockQuoteNode(
        blockId: quote.blockId,
        children: _freezeBlocks(children),
        span: span.endOffset < markerEnd ? _foldSpanTo(quote, markerEnd) : span,
      );
    } else if (_sameBlocks(children, own)) {
      node = quote;
    } else {
      final SourceSpan span = _foldSpanOf(
        quote,
        elem,
        kept: kept.isEmpty ? null : kept.last,
      );
      node = quote is AlertNode
          ? createFrozenAlertNode(
              blockId: quote.blockId,
              kind: quote.kind,
              title: quote.title,
              children: _freezeBlocks(children),
              span: span,
            )
          : createFrozenBlockQuoteNode(
              blockId: quote.blockId,
              children: _freezeBlocks(children),
              span: span,
            );
    }
    return _withFoldContext(node, quote);
  }

  /// The footnote section [elem] maps to: its definitions before the run,
  /// then each definition's element under the section's list (rule 1).
  MarkdownBlockNode _foldSection(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    FootnoteSectionNode section, {
    required String idPrefix,
  }) {
    final List<FootnoteDefinitionNode> own = section.definitions;
    final List<FootnoteDefinitionNode> definitions = <FootnoteDefinitionNode>[
      for (final MarkdownBlockNode kept in _foldKept(mark, own))
        kept as FootnoteDefinitionNode,
    ];
    void collect(List<HtmlNode> nodes) {
      for (final HtmlNode node in nodes) {
        if (node is! HtmlElement) {
          continue;
        }
        if (!node._isMarkdownOrigin) {
          // An inline element tree construction opened again around the
          // definitions, or the list, its wrapper on their content.
          final HtmlWrapperEntry? entry = _wrapperInfoFor(node).entry;
          if (entry != null) {
            _activeWrappers.add(entry);
          }
          collect(node.children);
          if (entry != null) {
            _activeWrappers.removeLast();
          }
          continue;
        }
        final _MarkdownBlockMark? childMark = node._blockMark;
        if (childMark == null || childMark.backref > 0) {
          continue;
        }
        if (childMark.isSectionList) {
          collect(node.children);
          continue;
        }
        final MarkdownBlockNode def = childMark.block;
        if (def is FootnoteDefinitionNode) {
          definitions.add(
            _foldDefinition(node, childMark, def, idPrefix: idPrefix),
          );
        }
      }
    }

    collect(elem.children);
    bool same = definitions.length == own.length;
    for (int i = 0; same && i < own.length; i++) {
      same = _isBlock(definitions[i], own[i]);
    }
    final MarkdownBlockNode node = same
        ? section
        : createFrozenFootnoteSectionNode(
            blockId: section.blockId,
            definitions: freezeFreshList<FootnoteDefinitionNode>(definitions),
            span: _foldSpanOf(section, elem),
          );
    return _withFoldContext(node, section);
  }

  /// The definition [elem], the element [definition]'s start tag opened,
  /// maps to: its children before the run, then its element's children
  /// (rule 1).
  FootnoteDefinitionNode _foldDefinition(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    FootnoteDefinitionNode definition, {
    required String idPrefix,
  }) {
    final List<MarkdownBlockNode> own = definition.children;
    final List<MarkdownBlockNode> kept = _foldKept(mark, own);
    final List<MarkdownBlockNode> children = <MarkdownBlockNode>[
      ...kept,
      ..._convertFoldChildList(elem.children, idPrefix: idPrefix),
    ];
    return _sameBlocks(children, own)
        ? definition
        : createFrozenFootnoteDefinitionNode(
            blockId: definition.blockId,
            label: definition.label,
            index: definition.index,
            referenceCount: definition.referenceCount,
            children: _freezeBlocks(children),
            span: _foldSpanOf(
              definition,
              elem,
              kept: kept.isEmpty ? null : kept.last,
            ),
          );
  }

  /// The one-item list a Markdown item's element [elem] maps to when no
  /// list holds it: a list of the nearest enclosing list's kind, a bullet
  /// list when there is none.
  MarkdownBlockNode _foldBareItem(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    ListItemNode item, {
    required String idPrefix,
  }) {
    final ListItemNode next = _foldItem(
      elem,
      mark,
      item,
      const <HtmlElement>[],
      const <_BareListNode>[],
      idPrefix: idPrefix,
    );
    final bool ordered =
        _enclosingListOrdered.isNotEmpty && _enclosingListOrdered.last;
    ListNode list = createFrozenListNode(
      blockId: _nextNestedBlockId(idPrefix),
      ordered: ordered,
      start: 1,
      tight: item.tight ?? true,
      delimiter: ordered ? '.' : '-',
      items: freezeFreshList<ListItemNode>(<ListItemNode>[next]),
      span: next.span,
    );
    list = _withActiveContext(list);
    return list;
  }

  /// The item a Markdown item's element [elem] maps to: its children before
  /// the run, then [elem]'s children and the [attached] content after it,
  /// converted under [shells], the inline elements that hold [elem] inside
  /// its list.
  ListItemNode _foldItem(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    ListItemNode item,
    List<HtmlElement> shells,
    List<_BareListNode> attached, {
    required String idPrefix,
  }) {
    final List<MarkdownBlockNode> own = item.children;
    final List<MarkdownBlockNode> kept = _foldKept(mark, own);
    final List<MarkdownBlockNode> children = <MarkdownBlockNode>[
      ...kept,
      ..._convertFoldUnderShells(elem.children, shells, idPrefix: idPrefix),
      ..._convertFoldBare(attached, idPrefix: idPrefix),
    ];
    if (_sameBlocks(children, own)) {
      return item;
    }
    return rebindFrozenListItem(
      item,
      children: _freezeBlocks(children),
      span: _foldSpanOf(item, elem, kept: kept.isEmpty ? null : kept.last),
    );
  }

  /// [nodes] converted as a Markdown container's children with the entry
  /// of each element of [shells] active.
  List<MarkdownBlockNode> _convertFoldUnderShells(
    List<HtmlNode> nodes,
    List<HtmlElement> shells, {
    required String idPrefix,
  }) {
    int pushed = 0;
    for (final HtmlElement shell in shells) {
      final HtmlWrapperEntry? entry = _wrapperInfoFor(shell).entry;
      if (entry != null) {
        _activeWrappers.add(entry);
        pushed++;
      }
    }
    final List<MarkdownBlockNode> converted = _convertFoldChildList(
      nodes,
      idPrefix: idPrefix,
    );
    _activeWrappers.length -= pushed;
    return converted;
  }

  /// The content of a list that sits outside its items, [bare], converted
  /// in runs that share their shells.
  List<MarkdownBlockNode> _convertFoldBare(
    List<_BareListNode> bare, {
    required String idPrefix,
  }) {
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    int i = 0;
    while (i < bare.length && !_stopped) {
      final List<HtmlElement> shells = bare[i].shells;
      final List<HtmlNode> run = <HtmlNode>[bare[i].node];
      int j = i + 1;
      while (j < bare.length && _sameShells(bare[j].shells, shells)) {
        run.add(bare[j].node);
        j++;
      }
      out.addAll(_convertFoldUnderShells(run, shells, idPrefix: idPrefix));
      i = j;
    }
    return out;
  }

  static bool _sameShells(List<HtmlElement> a, List<HtmlElement> b) {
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

  /// The list [elem], a Markdown list's element, maps to (rule 1): the
  /// items it held before the run, then each item the tree puts in it.
  /// Distribution comes first: an item under inline elements inside the
  /// list stays an item of the list, the elements' wrappers on its
  /// content. Content before the first item converts into [leading], drawn
  /// before the list; content after an item attaches to that item.
  ListNode? _foldList(
    HtmlElement elem,
    _MarkdownBlockMark mark,
    ListNode list, {
    required List<MarkdownBlockNode> leading,
    required String idPrefix,
  }) {
    final List<_BareListNode> leadingBare = <_BareListNode>[];
    final List<_PendingListItem> pendingItems = <_PendingListItem>[];

    bool holdsItem(HtmlElement container) {
      for (final HtmlNode c in container.children) {
        if (c is HtmlElement) {
          if (c.tagId == _HtmlTag.li.index) {
            return true;
          }
          if (!_isStructuralBlockTag(c.tagId) &&
              !_isFoldPart(c) &&
              holdsItem(c)) {
            return true;
          }
        }
      }
      return false;
    }

    void collect(List<HtmlNode> nodes, List<HtmlElement> shells) {
      for (final HtmlNode child in nodes) {
        if (child is HtmlElement) {
          if (child.tagId == _HtmlTag.li.index) {
            pendingItems.add((
              elem: child,
              shells: shells.isEmpty
                  ? const <HtmlElement>[]
                  : List<HtmlElement>.of(shells),
              attachedBare: <_BareListNode>[],
              hasDirectP: false,
            ));
            continue;
          }
          if (!_isStructuralBlockTag(child.tagId) &&
              !_isFoldPart(child) &&
              holdsItem(child)) {
            shells.add(child);
            collect(child.children, shells);
            shells.removeLast();
            continue;
          }
        }
        final _BareListNode entry = (
          node: child,
          shells: shells.isEmpty
              ? const <HtmlElement>[]
              : List<HtmlElement>.of(shells),
        );
        if (pendingItems.isEmpty) {
          leadingBare.add(entry);
        } else {
          pendingItems.last.attachedBare.add(entry);
        }
      }
    }

    collect(elem.children, <HtmlElement>[]);
    leading.addAll(_convertFoldBare(leadingBare, idPrefix: idPrefix));

    final List<ListItemNode> own = list.items;
    final List<ListItemNode> items = <ListItemNode>[
      for (final MarkdownBlockNode kept in _foldKept(mark, own))
        kept as ListItemNode,
    ];
    _enclosingListOrdered.add(list.ordered);
    for (final _PendingListItem pending in pendingItems) {
      if (_stopped) {
        break;
      }
      final HtmlElement li = pending.elem;
      final _MarkdownBlockMark? itemMark = li._isMarkdownOrigin
          ? li._blockMark
          : null;
      final MarkdownBlockNode? markdownItem = itemMark?.block;
      if (itemMark != null && markdownItem is ListItemNode) {
        items.add(
          _foldItem(
            li,
            itemMark,
            markdownItem,
            pending.shells,
            pending.attachedBare,
            idPrefix: idPrefix,
          ),
        );
        continue;
      }
      // An item raw HTML put into the Markdown list.
      final List<MarkdownBlockNode> children = <MarkdownBlockNode>[
        ..._convertFoldUnderShells(
          li.children,
          pending.shells,
          idPrefix: idPrefix,
        ),
        ..._convertFoldBare(pending.attachedBare, idPrefix: idPrefix),
      ];
      items.add(
        createFrozenListItemNode(
          blockId: _nextNestedBlockId(idPrefix),
          taskState: null,
          children: _freezeBlocks(children),
          span: _spanForElement(li),
          direction: _blockDirection(li),
        ),
      );
    }
    _enclosingListOrdered.removeLast();
    bool same = items.length == own.length;
    for (int i = 0; same && i < own.length; i++) {
      same = _isBlock(items[i], own[i]);
    }
    final ListNode node = same
        ? list
        : rebindFrozenListNode(
            list,
            items: freezeFreshList<ListItemNode>(items),
            span: _foldSpanOf(list, elem),
          );
    return _withFoldContext(node, list) as ListNode;
  }

  /// The paragraph an open paragraph's element [elem] maps to (rule 3): the
  /// paragraph's own node and block id, its inline content paired by the
  /// builder.
  MarkdownBlockNode _foldParagraph(HtmlElement elem, ParagraphNode block) =>
      _foldParagraphOf(elem.children, block, end: elem.literalEnd);

  /// The paragraph [nodes], the inline content of an open paragraph
  /// [block] or the first fragment of a tight item's paragraph, map to (rule
  /// 3): [block]'s own node and block id from its start to [end], its
  /// inline content paired by the builder.
  MarkdownBlockNode _foldParagraphOf(
    List<HtmlNode> nodes,
    ParagraphNode block, {
    required int end,
  }) {
    final List<MarkdownInlineNode> mapped = <MarkdownInlineNode>[];
    _mapOpenBlockNodes(
      nodes,
      blockSpan: block.span,
      options: options,
      controlFree: controlFree,
      noSrcImgStarts: null,
      out: mapped,
      addedLineEnd: _addedLineEnd,
    );
    final List<MarkdownInlineNode> inlines = _coalesceOpenBlockTextNodes(
      mapped,
    );
    final SourceSpan span = _foldSpanTo(block, end);
    ParagraphNode node = inlines.isEmpty
        ? createEmptyParagraphNode(blockId: block.blockId, span: span)
        : createFrozenParagraphNode(
            blockId: block.blockId,
            children: _applyActiveWrappers(inlines),
            span: span,
          );
    node = _withActiveContext(node);
    return node;
  }

  /// What an open heading's element [elem] maps to (rule 3): the heading's
  /// own node with its inline content paired by the builder. A heading
  /// element that holds blocks is distributed: its inline content before
  /// the first block stays the heading, and each block after it records
  /// the heading level ([_appendHeadingGroup]).
  void _foldHeading(
    HtmlElement elem,
    HeadingNode block, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    final bool hasBlocks = _containsBlockDescendant(elem);
    int split = elem.children.length;
    if (hasBlocks) {
      split = 0;
      while (split < elem.children.length &&
          !_nodeIsBlockBoundary(elem.children[split])) {
        split++;
      }
    }
    final List<MarkdownInlineNode> mapped = <MarkdownInlineNode>[];
    _mapOpenBlockNodes(
      split == elem.children.length
          ? elem.children
          : elem.children.sublist(0, split),
      blockSpan: block.span,
      options: options,
      controlFree: controlFree,
      noSrcImgStarts: null,
      out: mapped,
      addedLineEnd: _addedLineEnd,
    );
    final List<MarkdownInlineNode> inlines = _applyActiveWrappers(
      _coalesceOpenBlockTextNodes(mapped),
    );
    final ({String slugText, String? outlineText})? groupText = hasBlocks
        ? _headingElementText(elem, wantOutline: true)
        : null;
    HeadingNode heading = _buildHeadingNode(
      elem: elem,
      level: block.level,
      inlines: inlines,
      explicitId: block.explicitId,
      span: block.span,
      idPrefix: idPrefix,
      markdownHeading: block,
      wholeElementSlugText: groupText?.slugText,
      wholeElementOutlineText: groupText?.outlineText,
    );
    heading = _withActiveContext(heading);
    out.add(heading);
    if (split == elem.children.length || _stopped) {
      return;
    }
    final int? saved = _activeHeadingLevel;
    _activeHeadingLevel = block.level;
    final List<MarkdownBlockNode> rest = _convertBlockChildren(
      elem.children.sublist(split),
      idPrefix: idPrefix,
    );
    _activeHeadingLevel = saved;
    _appendHeadingGroup(
      rest,
      out: out,
      hasLead: true,
      level: block.level,
      wrappers: const <HtmlWrapperEntry>[],
    );
  }

  /// Appends [rest], the blocks of a heading element of [level] after its own
  /// heading, which is the last of [out] when [hasLead] holds.
  ///
  /// The last of them that draws ends the group, and the heading leads it.
  /// When none draws the heading is the whole of what is drawn, so it leads
  /// no group and has its own rule.
  void _appendHeadingGroup(
    List<MarkdownBlockNode> rest, {
    required List<MarkdownBlockNode> out,
    required bool hasLead,
    required int level,
    required List<HtmlWrapperEntry> wrappers,
  }) {
    int end = rest.length - 1;
    while (end >= 0 && _drawsNothing(rest[end])) {
      end--;
    }
    if (end >= 0 && hasLead) {
      out.last = _leadingHeadingGroup(out.last as HeadingNode);
    }
    for (int i = 0; i < rest.length; i++) {
      out.add(
        i == end
            ? _endingHeadingGroup(rest[i], level: level, wrappers: wrappers)
            : rest[i],
      );
    }
  }

  bool _drawsNothing(MarkdownBlockNode block) => blockDrawsNothing(
    block,
    options: options,
    anyDraws: (List<MarkdownBlockNode> blocks, _) =>
        !blocks.every(_drawsNothing),
    fragmentOf: resolveHtmlBlockFragment,
  );

  /// [heading], which the later blocks of its element follow, as a copy that
  /// records it leads their group.
  @useResult
  HeadingNode _leadingHeadingGroup(HeadingNode heading) {
    final HtmlInheritedContext? prev = htmlInheritedContextOf(heading);
    return _standsFor(
      heading,
      attachHtmlInheritedContext(
        heading,
        HtmlInheritedContext(
          wrappers: prev?.wrappers ?? const <HtmlWrapperEntry>[],
          headingLevel: prev?.headingLevel,
          leadsHeadingGroup: true,
          endsHeadingLevel: prev?.endsHeadingLevel,
          restOmitted: prev?.restOmitted ?? false,
        ),
      ),
    );
  }

  /// [block], the last block that draws in a heading element of [level] that
  /// holds blocks, as the heading's group holds it: a copy that records it ends
  /// the group, under the wrappers [block] stands in, or [wrappers] when it
  /// records none.
  ///
  /// The mark holds for the heading's content as it stands, and a unit's
  /// memo ([_FoldUnitMemo]) or a list's record ([_FlowRecord]) gives [block]
  /// itself to a conversion in which other content follows it, so [block]
  /// stays as it was.
  MarkdownBlockNode _endingHeadingGroup(
    MarkdownBlockNode block, {
    required int level,
    required List<HtmlWrapperEntry> wrappers,
  }) {
    final MarkdownBlockNode fresh = _freshFoldCopy(block, wrap: false);
    final HtmlInheritedContext? prev = htmlInheritedContextOf(block);
    assert(
      !(prev?.leadsHeadingGroup ?? false),
      'a heading that leads a group has a later block of it that draws',
    );
    final int? ended = prev?.endsHeadingLevel;
    final MarkdownBlockNode copy = attachHtmlInheritedContext(
      carryRunAttachment(
        block,
        block is HeadingNode
            ? carryHeadingSlugText(block, fresh as HeadingNode)
            : fresh,
      ),
      HtmlInheritedContext(
        wrappers: prev?.wrappers ?? wrappers,
        headingLevel: prev?.headingLevel ?? level,
        endsHeadingLevel: ended == null ? level : math.min(ended, level),
        restOmitted: prev?.restOmitted ?? false,
      ),
    );
    if (block is HeadingNode) {
      _moveHeadingBinding(block, copy);
    }
    if (_foldUnits?.contains(block) ?? false) {
      _foldUnits!.add(copy);
    }
    return copy;
  }

  ParagraphNode? _createAnchorFallbackParagraph(
    String idPrefix,
    String anchorId, {
    SourceSpan span = SourceSpan.zero,
  }) {
    if (!_admit(blocks: 1, inlines: 1)) {
      return null;
    }
    return createFrozenParagraphNode(
      blockId: _nextNestedBlockId(idPrefix),
      children: _freezeInlines(<MarkdownInlineNode>[
        createFrozenAnchorInlineNode(
          id: anchorId,
          name: null,
          children: emptyFrozenInlineList,
          hasExplicitId: true,
          span: span,
        ),
      ]),
      span: span,
    );
  }

  void _attachAnchorToBlocks(
    List<MarkdownBlockNode> out, {
    required int startIndex,
    required String anchorId,
    required String idPrefix,
    SourceSpan span = SourceSpan.zero,
  }) {
    if (_stopped) {
      return;
    }
    if (out.length > startIndex) {
      final MarkdownBlockNode? attached = _prependAnchorToBlock(
        out[startIndex],
        anchorId,
        span: span,
      );
      if (attached != null) {
        if (_admitInline()) {
          out[startIndex] = attached;
        }
        return;
      }
      final ParagraphNode? fallback = _createAnchorFallbackParagraph(
        idPrefix,
        anchorId,
        span: span,
      );
      if (fallback != null) {
        out.insert(startIndex, fallback);
      }
      return;
    }
    final ParagraphNode? fallback = _createAnchorFallbackParagraph(
      idPrefix,
      anchorId,
      span: span,
    );
    if (fallback != null) {
      out.add(fallback);
    }
  }

  /// [figure] with [anchor] before its caption's inlines, or before a text
  /// node of its plain caption when it has no caption inlines.
  FigureBlockNode _figureWithAnchorOnCaption(
    FigureBlockNode figure,
    AnchorInlineNode anchor,
  ) {
    final List<MarkdownInlineNode> capInlines = figure.captionInlines;
    return rebindFrozenFigure(
      figure,
      children: figure.children,
      captionInlines: _freezeInlines(<MarkdownInlineNode>[
        anchor,
        if (capInlines.isNotEmpty)
          ...capInlines
        else
          TextNode(figure.caption!, span: anchor.span),
      ]),
    );
  }

  MarkdownBlockNode? _prependAnchorToBlock(
    MarkdownBlockNode block,
    String anchorId, {
    SourceSpan span = SourceSpan.zero,
  }) {
    // The anchor takes the lines of the holder whose inlines it joins:
    // [block] for a paragraph, heading, figure caption or summary, the first
    // cell for a table and the first group for a definition list. The arms
    // that recurse pass [span] on.
    AnchorInlineNode anchorOn(SourceSpan holder) =>
        createFrozenAnchorInlineNode(
          id: anchorId,
          name: null,
          children: emptyFrozenInlineList,
          hasExplicitId: true,
          span: span == SourceSpan.zero || holder == SourceSpan.zero
              ? span
              : createUncheckedSpan(
                  startOffset: span.startOffset,
                  endOffset: span.endOffset,
                  startLine: holder.startLine,
                  endLine: holder.endLine,
                ),
        );
    final MarkdownBlockNode? rebuilt = switch (block) {
      ParagraphNode() => rebindFrozenParagraphNode(
        block,
        children: _freezeInlines(<MarkdownInlineNode>[
          anchorOn(block.span),
          ...block.children,
        ]),
      ),
      HeadingNode() => () {
        final HeadingNode next = rebindFrozenHeadingNode(
          block,
          children: _freezeInlines(<MarkdownInlineNode>[
            anchorOn(block.span),
            ...block.children,
          ]),
        );
        return _carryHeadingMetadata(block, next);
      }(),
      AlignedBlockNode() => () {
        final List<MarkdownBlockNode> children = block.children;
        if (children.isEmpty) {
          return null;
        }
        final MarkdownBlockNode? first = _prependAnchorToBlock(
          children.first,
          anchorId,
          span: span,
        );
        if (first == null) {
          return null;
        }
        return rebindFrozenAlignedBlock(
          block,
          children: _freezeBlocks(<MarkdownBlockNode>[
            first,
            ...children.skip(1),
          ]),
        );
      }(),
      BlockQuoteNode() => () {
        final List<MarkdownBlockNode> children = block.children;
        if (children.isEmpty) {
          return null;
        }
        final MarkdownBlockNode? first = _prependAnchorToBlock(
          children.first,
          anchorId,
          span: span,
        );
        if (first == null) {
          return null;
        }
        return createFrozenBlockQuoteNode(
          blockId: block.blockId,
          children: _freezeBlocks(<MarkdownBlockNode>[
            first,
            ...children.skip(1),
          ]),
          span: block.span,
        );
      }(),
      FigureBlockNode() => () {
        // The anchor goes on the first part in source order: the caption
        // when it leads, else the first child; the other part takes it when
        // the first cannot.
        final List<MarkdownBlockNode> children = block.children;
        final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
          block,
        );
        final String? captionText = block.caption;
        final bool captionTakesAnchor =
            capInlines.isNotEmpty ||
            (captionText != null && captionText.isNotEmpty);
        if (captionTakesAnchor && block.captionPosition == 0) {
          return _figureWithAnchorOnCaption(block, anchorOn(block.span));
        }
        if (children.isNotEmpty) {
          final MarkdownBlockNode? first = _prependAnchorToBlock(
            children.first,
            anchorId,
            span: span,
          );
          if (first != null) {
            return rebindFrozenFigure(
              block,
              children: _freezeBlocks(<MarkdownBlockNode>[
                first,
                ...children.skip(1),
              ]),
              captionInlines: capInlines,
            );
          }
        }
        return captionTakesAnchor
            ? _figureWithAnchorOnCaption(block, anchorOn(block.span))
            : null;
      }(),
      DetailsBlockNode() => rebindFrozenDetailsBlock(
        block,
        summaryInlines: _freezeInlines(<MarkdownInlineNode>[
          anchorOn(block.span),
          ...block.summaryInlines,
        ]),
        children: block.children,
      ),
      ListNode() => () {
        final List<ListItemNode> items = block.items;
        if (items.isEmpty) {
          return null;
        }
        final MarkdownBlockNode? first = _prependAnchorToBlock(
          items.first,
          anchorId,
          span: span,
        );
        if (first is! ListItemNode) {
          return null;
        }
        return rebindFrozenListNode(
          block,
          items: freezeFreshList<ListItemNode>(<ListItemNode>[
            first,
            ...items.skip(1),
          ]),
        );
      }(),
      ListItemNode() => () {
        final List<MarkdownBlockNode> children = block.children;
        if (children.isEmpty) {
          return null;
        }
        final MarkdownBlockNode? first = _prependAnchorToBlock(
          children.first,
          anchorId,
          span: span,
        );
        if (first == null) {
          return null;
        }
        return rebindFrozenListItem(
          block,
          children: _freezeBlocks(<MarkdownBlockNode>[
            first,
            ...children.skip(1),
          ]),
        );
      }(),
      TableNode() => () {
        final List<TableCellNode> headers = block.headers;
        final List<List<TableCellNode>> rows = block.rows;
        final List<List<MarkdownBlockNode>> captions = block.captions;
        if (headers.isNotEmpty) {
          final TableCellNode first = headers.first;
          return rebindFrozenTable(
            block,
            headers: _freezeCells(<TableCellNode>[
              rebindFrozenTableCell(
                first,
                children: _freezeInlines(<MarkdownInlineNode>[
                  anchorOn(first.span),
                  ...first.children,
                ]),
              ),
              ...headers.skip(1),
            ]),
            rows: rows,
            captions: captions,
          );
        }
        if (rows.isNotEmpty && rows.first.isNotEmpty) {
          final List<TableCellNode> firstRow = rows.first;
          final TableCellNode firstCell = firstRow.first;
          final List<TableCellNode> updatedRow = _freezeCells(<TableCellNode>[
            rebindFrozenTableCell(
              firstCell,
              children: _freezeInlines(<MarkdownInlineNode>[
                anchorOn(firstCell.span),
                ...firstCell.children,
              ]),
            ),
            ...firstRow.skip(1),
          ]);
          return rebindFrozenTable(
            block,
            headers: headers,
            rows: _freezeRows(<List<TableCellNode>>[
              updatedRow,
              ...rows.skip(1),
            ]),
            captions: captions,
          );
        }
        if (captions.isNotEmpty && captions.first.isNotEmpty) {
          final MarkdownBlockNode? attached = _prependAnchorToBlock(
            captions.first.first,
            anchorId,
            span: span,
          );
          if (attached != null) {
            return rebindFrozenTable(
              block,
              headers: headers,
              rows: rows,
              captions: freezeFreshList<List<MarkdownBlockNode>>(
                <List<MarkdownBlockNode>>[
                  _freezeBlocks(<MarkdownBlockNode>[
                    attached,
                    ...captions.first.skip(1),
                  ]),
                  ...captions.skip(1),
                ],
              ),
            );
          }
        }
        return null;
      }(),
      DefinitionListNode() => () {
        final List<DefinitionGroup> groups = block.groups;
        if (groups.isEmpty) {
          return null;
        }
        final DefinitionGroup first = groups.first;
        return rebindFrozenDefinitionList(
          block,
          groups: freezeFreshList<DefinitionGroup>(<DefinitionGroup>[
            rebindFrozenDefinitionGroup(
              first,
              term: _freezeInlines(<MarkdownInlineNode>[
                anchorOn(first.span),
                ...first.term,
              ]),
              definitions: first.definitions,
            ),
            ...groups.skip(1),
          ]),
        );
      }(),
      CodeBlockNode() ||
      ThematicBreakNode() ||
      FrontmatterNode() ||
      AlertNode() ||
      HtmlBlockNode() ||
      MathBlockNode() ||
      FootnoteDefinitionNode() ||
      FootnoteSectionNode() => null,
    };
    return rebuilt == null
        ? null
        : _standsFor(rebuilt, carryRunAttachment(block, rebuilt));
  }

  /// [span] of the first node of a split open block, starting where the
  /// open block starts, as the Markdown block it maps back to does.
  SourceSpan _openBlockLeadSpan(SourceSpan span) {
    final SourceSpan? open = openBlockSpan;
    if (open == null || span.startOffset <= open.startOffset) {
      return span;
    }
    return createUncheckedSpan(
      startOffset: open.startOffset,
      endOffset: span.endOffset,
      startLine: open.startLine,
      endLine: span.endLine < open.startLine ? open.startLine : span.endLine,
    );
  }

  /// The heading [elem] converts to, whose block slot the caller holds:
  /// building it registers it for its slug, so a heading the budgets
  /// refused is never built. With [markdownHeading], the heading a fold's
  /// element stands for, it keeps that block's id and the form it is
  /// written in.
  HeadingNode _buildHeadingNode({
    required HtmlElement elem,
    required int level,
    required List<MarkdownInlineNode> inlines,
    required String? explicitId,
    required SourceSpan span,
    required String idPrefix,
    HeadingNode? markdownHeading,
    String? wholeElementSlugText,
    String? wholeElementOutlineText,
  }) {
    final String plainText = inlines
        .map((MarkdownInlineNode n) => n.toPlainText())
        .join();
    final ({String blockId, bool isSetext, String? explicitId})? primaryMeta =
        primaryHeadingMeta;
    if (primaryMeta != null) {
      primaryHeadingMeta = null;
    }
    final String? effectiveExplicitId = primaryMeta != null
        ? (options.explicitHeadingIds ? primaryMeta.explicitId : null)
        : explicitId;
    final String? slug;
    final HeadingSlugBatch? slugBatch;
    final bool usesCustomSlugText;
    final bool nested = _activeHeadingLevel != null;
    final bool hasExplicit = effectiveExplicitId != null;
    String? customSlugText = wholeElementSlugText;
    if (_resolveHtml) {
      final bool takesSlug = headingAllowsGeneratedSlug(
        options,
        hasExplicitId: hasExplicit,
        isNested: nested,
      );
      if (takesSlug &&
          customSlugText == null &&
          options.headingSlugStyle == MarkdownSlugStyle.github) {
        customSlugText = _headingElementText(elem, wantOutline: false).slugText;
      }
      usesCustomSlugText =
          takesSlug && customSlugText != null && customSlugText != plainText;
      slug = takesSlug
          ? null
          : fixedHeadingSlug(
              options,
              explicitId: effectiveExplicitId,
              hasExplicitId: hasExplicit,
            );
      slugBatch = (takesSlug && !usesCustomSlugText)
          ? (obtainSlugBatch != null
                ? obtainSlugBatch!()
                : (_localSlugBatch ??= HeadingSlugBatch(
                    null,
                    null,
                    0,
                    options.headingSlugStyle,
                  )))
          : null;
      _hasHeadings = true;
      _unitHasHeadings = true;
      _stretchHeadings = true;
      onHeadingCreated?.call();
    } else {
      usesCustomSlugText = false;
      slug = null;
      slugBatch = null;
    }
    final String? resolvedSlugText = usesCustomSlugText ? customSlugText : null;
    final String? resolvedOutlineText = wholeElementOutlineText != plainText
        ? wholeElementOutlineText
        : null;
    final HeadingNode heading = createFrozenHeadingNode(
      blockId:
          markdownHeading?.blockId ??
          primaryMeta?.blockId ??
          _nextNestedBlockId(idPrefix),
      level: level,
      text: plainText,
      slugText: resolvedSlugText,
      outlineText: resolvedOutlineText,
      slug: slug,
      slugBatch: slugBatch,
      explicitId: primaryMeta != null ? primaryMeta.explicitId : explicitId,
      children: inlines,
      isSetext: markdownHeading?.isSetext ?? primaryMeta?.isSetext ?? false,
      span: primaryMeta == null ? span : _openBlockLeadSpan(span),
    );
    if (resolvedSlugText != null) {
      _hasCustomHeadingSlugs = true;
      _unitHasCustomSlugs = true;
    }
    if (_resolveHtml) {
      _recordHeadingBinding(heading, elem);
    }
    return heading;
  }

  void _appendBlockElement(
    HtmlElement elem, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    if (_stopped) {
      return;
    }
    final String tag = _nameOf(elem);
    if (_presentsOwnNode(tag)) {
      final HtmlDirection direction = _blockDirection(elem);
      if (direction != HtmlDirection.none) {
        _appendPresentedBlock(
          elem,
          tag,
          direction,
          out: out,
          idPrefix: idPrefix,
        );
        return;
      }
    }
    _appendBlockElementOf(elem, tag, out: out, idPrefix: idPrefix);
  }

  /// Whether the element [tag] names, kept under `resolveHtml`, converts to
  /// a node of its own that a `presentation` scope can stand over: the
  /// elements whose `dir` [_appendPresentedBlock] records. A `p` and a
  /// heading record theirs with their `align`, where they convert.
  bool _presentsOwnNode(String tag) => switch (tag) {
    'ul' ||
    'ol' ||
    'blockquote' ||
    'table' ||
    'pre' ||
    'details' ||
    'dl' ||
    'hr' => true,
    'figure' => keepsHtmlElement(options, 'figure'),
    _ => false,
  };

  /// Whether [node] is the node of its own that the element [tag] names, one
  /// of the elements [_presentsOwnNode] admits, converts to: a list or a
  /// definition list holding no item converts to its bare content instead.
  static bool _isOwnNode(String tag, MarkdownBlockNode node) => switch (tag) {
    'ul' || 'ol' => node is ListNode,
    'blockquote' => node is BlockQuoteNode,
    'table' => node is TableNode,
    'pre' => node is CodeBlockNode,
    'details' => node is DetailsBlockNode,
    'dl' => node is DefinitionListNode,
    'hr' => node is ThematicBreakNode,
    'figure' => node is FigureBlockNode,
    _ => false,
  };

  /// Whether the `pre` element [elem] holds a `code` element among its
  /// children.
  bool _holdsCodeElement(HtmlElement elem) {
    for (final HtmlNode child in elem.children) {
      if (child is HtmlElement && _nameOf(child) == 'code') {
        return true;
      }
    }
    return false;
  }

  /// Appends to [out] the element [elem], named [tag], whose `dir` reads
  /// [direction], wrapped in one aligned block of that direction with no
  /// alignment: a `presentation` scope over the element's own node when it
  /// converts to that node alone, or a `container` scope over the nodes it
  /// converts to otherwise (bare content beside or in place of a list's
  /// items).
  ///
  /// The wrapper opens its block slot around the element, as an `align`
  /// wrapper does, and takes it before the element's first kept node.
  void _appendPresentedBlock(
    HtmlElement elem,
    String tag,
    HtmlDirection direction, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    final int slot = _openContainer(0);
    final List<MarkdownBlockNode> converted = <MarkdownBlockNode>[];
    _appendBlockElementOf(elem, tag, out: converted, idPrefix: idPrefix);
    if (!_keepBlockContainer(
      _closeContainer(slot),
      hasContent: converted.isNotEmpty,
    )) {
      return;
    }
    AlignedBlockNode wrapper = _alignedByAttribute(
      align: TableAlignment.none,
      children: _freezeBlocks(converted),
      span: _spanForElement(elem),
      idPrefix: idPrefix,
      scope: converted.length == 1 && _isOwnNode(tag, converted.single)
          ? AlignedBlockScope.presentation
          : AlignedBlockScope.container,
      direction: direction,
    );
    wrapper = _withActiveContext(wrapper);
    out.add(wrapper);
  }

  void _appendBlockElementOf(
    HtmlElement elem,
    String tag, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    final SourceSpan elemSpan = _spanForElement(elem);

    if (tag == 'hr') {
      if (!_admitBlock()) {
        return;
      }
      ThematicBreakNode hr = createFrozenThematicBreakNode(
        blockId: _nextNestedBlockId(idPrefix),
        span: elemSpan,
      );
      hr = _withActiveContext(hr);
      out.add(hr);
      return;
    }

    if (tag == 'pre') {
      _absorbHeadings(elem.children);
      // Under resolveHtml the sanitizer has dropped `class` while retaining
      // `lang`, so `_extractPreLanguage` reads `<pre lang="...">` there and
      // `language-`/`lang-` classes before `lang` when `resolveHtml` is false.
      final String? language = _extractPreLanguage(elem);
      final String literal = _extractVerbatimPreText(
        elem,
        writtenIn: _resolveHtml ? null : this.literal,
      );
      if (!_admitBlock()) {
        return;
      }
      CodeBlockNode code = createFrozenCodeBlockNode(
        blockId: _nextNestedBlockId(idPrefix),
        literal: literal,
        info: language ?? '',
        language: language,
        barePre: !_holdsCodeElement(elem),
        span: elemSpan,
      );
      code = _withActiveContext(code);
      out.add(code);
      return;
    }

    if (tag == 'table') {
      TableNode? table = _convertTable(elem, idPrefix: idPrefix);
      if (table != null) {
        table = _withActiveContext(table);
        out.add(table);
      }
      return;
    }

    if (tag == 'dl') {
      final int before = out.length;
      _appendDefinitionList(elem, out: out, idPrefix: idPrefix);
      _attachActiveContextRange(out, before);
      return;
    }

    if (tag == 'ul' || tag == 'ol') {
      final int before = out.length;
      _appendList(elem, out: out, idPrefix: idPrefix);
      _attachActiveContextRange(out, before);
      return;
    }

    if (tag == 'li') {
      ListNode? list = _convertStandaloneListItem(elem, idPrefix: idPrefix);
      if (list != null) {
        list = _withActiveContext(list);
        out.add(list);
      }
      return;
    }

    if (tag == 'blockquote') {
      final int quote = _openContainer(0);
      final List<MarkdownBlockNode> children = _convertBlockChildren(
        elem.children,
        idPrefix: idPrefix,
      );
      if (!_keepBlockContainer(
        _closeContainer(quote),
        hasContent: children.isNotEmpty,
      )) {
        return;
      }
      BlockQuoteNode quoteNode = createFrozenBlockQuoteNode(
        blockId: _nextNestedBlockId(idPrefix),
        children: children,
        span: elemSpan,
      );
      quoteNode = _withActiveContext(quoteNode);
      out.add(quoteNode);
      return;
    }

    if (tag == 'details') {
      DetailsBlockNode? details = _convertDetails(elem, idPrefix: idPrefix);
      if (details != null) {
        details = _withActiveContext(details);
        out.add(details);
      }
      return;
    }

    if (tag == 'figure') {
      if (!_resolveHtml || keepsHtmlElement(options, 'figure')) {
        FigureBlockNode? figure = _convertFigure(elem, idPrefix: idPrefix);
        if (figure != null) {
          figure = _withActiveContext(figure);
          out.add(figure);
        }
        return;
      }
      out.addAll(_convertBlockChildren(elem.children, idPrefix: idPrefix));
      return;
    }

    if (_headingTags.contains(tag)) {
      final int level = int.parse(tag.substring(1));
      final String? explicitId = _resolveHtml
          ? _extractCleanId(elem)
          : _nonEmptyOrNull(elem.attr('id'));
      final TableAlignment align = _elemAlignment(elem);
      final HtmlDirection direction = _blockDirection(elem);
      // The block an `align` or a `dir` attribute wraps the heading in opens
      // around it.
      final int? alignSlot =
          align == TableAlignment.none && direction == HtmlDirection.none
          ? null
          : _openContainer(0);

      if (_resolveHtml && _containsBlockDescendant(elem)) {
        final ({String slugText, String? outlineText}) headingText =
            _headingElementText(elem, wantOutline: true);
        int splitIndex = 0;
        while (splitIndex < elem.children.length) {
          final HtmlNode c = elem.children[splitIndex];
          if (c is HtmlElement &&
              (_isStructuralBlockTag(c.tagId) ||
                  _shouldDistributeInlineElement(c))) {
            break;
          }
          splitIndex++;
        }
        final List<MarkdownBlockNode> groupBlocks = <MarkdownBlockNode>[];
        List<MarkdownInlineNode> headingInlines = emptyFrozenInlineList;
        SourceSpan headingSpan = elemSpan;
        final int heading = _openContainer(0);
        if (splitIndex > 0) {
          final List<HtmlNode> leadingNodes = _coalesceHtmlTextNodes(
            elem.children.sublist(0, splitIndex),
          );
          final SourceSpan leadingSpan = leadingNodes.isNotEmpty
              ? _spanForNodes(leadingNodes)
              : elemSpan;
          _beginInlines(leadingSpan);
          final List<MarkdownInlineNode> leadingNormalized =
              _buildNormalizedInlinesUnwrapped(leadingNodes);
          _endInlines();
          final bool keepLeading =
              leadingNormalized.isNotEmpty &&
              _inlinesHoldContent(leadingNormalized);
          if (keepLeading) {
            headingInlines = _applyActiveWrappers(leadingNormalized);
            headingSpan = leadingSpan;
          }
        }
        if (_keepBlockContainer(
          _closeContainer(heading),
          hasContent: headingInlines.isNotEmpty,
          keptEmpty: true,
        )) {
          HeadingNode headingNode = _buildHeadingNode(
            elem: elem,
            level: level,
            inlines: headingInlines,
            explicitId: explicitId,
            span: headingSpan,
            idPrefix: idPrefix,
            wholeElementSlugText: headingText.slugText,
            wholeElementOutlineText: headingText.outlineText,
          );
          headingNode = _withActiveContext(headingNode);
          groupBlocks.add(headingNode);
        }
        final List<HtmlNode> restNodes = elem.children.sublist(splitIndex);
        if (restNodes.isNotEmpty && !_stopped) {
          final int? savedHeadingLevel = _activeHeadingLevel;
          _activeHeadingLevel = level;
          final List<MarkdownBlockNode> restBlocks = _convertBlockChildren(
            restNodes,
            idPrefix: idPrefix,
          );
          _activeHeadingLevel = savedHeadingLevel;
          _appendHeadingGroup(
            restBlocks,
            out: groupBlocks,
            hasLead: groupBlocks.isNotEmpty,
            level: level,
            wrappers: _activeWrappers.isEmpty
                ? const <HtmlWrapperEntry>[]
                : freezeFreshList<HtmlWrapperEntry>(
                    List<HtmlWrapperEntry>.of(_activeWrappers),
                  ),
          );
        }
        if (alignSlot != null) {
          if (!_keepBlockContainer(
            _closeContainer(alignSlot),
            hasContent: groupBlocks.isNotEmpty,
          )) {
            return;
          }
          // The group is a kept element with no node of its own.
          AlignedBlockNode aligned = _alignedByAttribute(
            align: align,
            children: _freezeBlocks(groupBlocks),
            span: elemSpan,
            idPrefix: idPrefix,
            scope: AlignedBlockScope.container,
            direction: direction,
          );
          aligned = _withActiveContext(aligned);
          out.add(aligned);
          return;
        }
        out.addAll(groupBlocks);
        return;
      }

      final int heading = _openContainer(0);
      _beginInlines(elemSpan);
      final List<MarkdownInlineNode> inlines = _buildNormalizedInlines(
        elem.children,
      );
      _endInlines();
      HeadingNode? headingNode;
      if (_keepBlockContainer(
        _closeContainer(heading),
        hasContent: inlines.isNotEmpty,
        keptEmpty: true,
      )) {
        headingNode = _buildHeadingNode(
          elem: elem,
          level: level,
          inlines: inlines,
          explicitId: explicitId,
          span: elemSpan,
          idPrefix: idPrefix,
        );
        headingNode = _withActiveContext(headingNode);
      }
      if (alignSlot != null) {
        if (!_keepBlockContainer(
          _closeContainer(alignSlot),
          hasContent: headingNode != null,
        )) {
          return;
        }
        AlignedBlockNode aligned = _alignedByAttribute(
          align: align,
          children: _freezeBlocks(<MarkdownBlockNode>[headingNode!]),
          span: elemSpan,
          idPrefix: idPrefix,
          scope: _resolveHtml
              ? AlignedBlockScope.presentation
              : AlignedBlockScope.div,
          direction: direction,
        );
        aligned = _withActiveContext(aligned);
        out.add(aligned);
        return;
      }
      if (headingNode != null) {
        out.add(headingNode);
      }
      return;
    }

    if (tag == 'p') {
      final TableAlignment align = _elemAlignment(elem);
      final HtmlDirection direction = _blockDirection(elem);
      // The block an `align` or a `dir` attribute wraps the paragraph in
      // opens around it.
      final int? alignSlot =
          align == TableAlignment.none && direction == HtmlDirection.none
          ? null
          : _openContainer(0);
      final List<MarkdownBlockNode> converted;
      final MathBlockNode? wholeMath = _tryBuildWholeDisplayMath(
        elem.children,
        idPrefix: idPrefix,
      );
      if (wholeMath != null) {
        converted = _freezeBlocks(<MarkdownBlockNode>[wholeMath]);
      } else if (elem.children.any(
        (HtmlNode c) =>
            c is HtmlElement &&
            (_isStructuralBlockTag(c.tagId) ||
                _shouldDistributeInlineElement(c)),
      )) {
        final List<MarkdownBlockNode> children = _convertBlockChildren(
          elem.children,
          idPrefix: idPrefix,
        );
        // An unaligned paragraph element holding several blocks wraps them
        // in a block of its own, known only once they are built: it takes
        // its slot after them, and they stay bare when it gets none.
        if (alignSlot == null && children.length > 1 && _admitBlock()) {
          AlignedBlockNode aligned = createFrozenAlignedBlockNode(
            blockId: _nextNestedBlockId(idPrefix),
            alignment: TableAlignment.left,
            children: children,
            anchorId: null,
            span: elemSpan,
            scope: AlignedBlockScope.div,
            direction: HtmlDirection.none,
          );
          aligned = _withActiveContext(aligned);
          converted = _freezeBlocks(<MarkdownBlockNode>[aligned]);
        } else {
          converted = children;
        }
      } else if (!_resolveHtml &&
          !_hasActiveCodePreserveWrapper() &&
          _isAllCollapsibleWhitespaceText(elem.children)) {
        // White space alone converts to no paragraph with resolveHtml off.
        converted = emptyFrozenBlockList;
      } else {
        final int paragraph = _openContainer(0);
        _beginInlines(elemSpan);
        final List<MarkdownInlineNode> normalized =
            _buildNormalizedInlinesUnwrapped(
              _coalesceHtmlTextNodes(elem.children),
            );
        _endInlines();
        if (_keepBlockContainer(
          _closeContainer(paragraph),
          hasContent: normalized.isNotEmpty,
          keptEmpty: _resolveHtml,
        )) {
          ParagraphNode para = normalized.isEmpty
              ? createEmptyParagraphNode(
                  blockId: _nextNestedBlockId(idPrefix),
                  span: elemSpan,
                )
              : createFrozenParagraphNode(
                  blockId: _nextNestedBlockId(idPrefix),
                  children: _applyActiveWrappers(normalized),
                  span: elemSpan,
                );
          para = _withActiveContext(para);
          converted = _freezeBlocks(<MarkdownBlockNode>[para]);
        } else {
          converted = emptyFrozenBlockList;
        }
      }
      if (alignSlot != null) {
        if (!_keepBlockContainer(
          _closeContainer(alignSlot),
          hasContent: converted.isNotEmpty,
        )) {
          return;
        }
        AlignedBlockNode aligned = _alignedByAttribute(
          align: align,
          children: converted,
          span: elemSpan,
          idPrefix: idPrefix,
          scope: _resolveHtml
              ? _presentedScope(converted.length)
              : AlignedBlockScope.div,
          direction: direction,
        );
        aligned = _withActiveContext(aligned);
        out.add(aligned);
        return;
      }
      out.addAll(converted);
      return;
    }

    if (tag == 'center') {
      if (!_resolveHtml || keepsHtmlElement(options, 'center')) {
        final String? anchorId = _resolveHtml ? _extractCleanId(elem) : null;
        final int center = _openContainer(0);
        final List<MarkdownBlockNode> children = _convertBlockChildren(
          elem.children,
          idPrefix: idPrefix,
        );
        if (!_keepBlockContainer(
          _closeContainer(center),
          hasContent: children.isNotEmpty,
          keptEmpty: anchorId != null,
        )) {
          return;
        }
        AlignedBlockNode aligned = createFrozenAlignedBlockNode(
          blockId: _nextNestedBlockId(idPrefix),
          alignment: TableAlignment.center,
          isCenterTag: true,
          children: children,
          anchorId: anchorId,
          span: elemSpan,
          // Under resolveHtml the element is kept with no node of its own.
          scope: _resolveHtml
              ? AlignedBlockScope.container
              : AlignedBlockScope.div,
          direction: _blockDirection(elem),
        );
        aligned = _withActiveContext(aligned);
        out.add(aligned);
        return;
      }
      out.addAll(_convertBlockChildren(elem.children, idPrefix: idPrefix));
      return;
    }

    if (_resolveHtml && tag == 'div') {
      final TableAlignment align = _elemAlignment(elem);
      final String? anchorId = _extractCleanId(elem);
      final int div = _openContainer(0);
      final List<MarkdownBlockNode> children = _convertBlockChildren(
        elem._flowChildren,
        idPrefix: idPrefix,
        owner: elem,
      );
      if (!_keepBlockContainer(
        _closeContainer(div),
        hasContent: children.isNotEmpty,
        keptEmpty: true,
      )) {
        return;
      }
      AlignedBlockNode divBlock = createFrozenAlignedBlockNode(
        blockId: _nextNestedBlockId(idPrefix),
        alignment: align,
        hasExplicitAlign: align != TableAlignment.none,
        anchorId: anchorId,
        isCenterTag: false,
        scope: AlignedBlockScope.div,
        direction: _blockDirection(elem),
        span: elemSpan,
        children: children,
      );
      divBlock = _withActiveContext(divBlock);
      out.add(divBlock);
      return;
    }

    // `div` under `!_resolveHtml`, and transparent block wrappers (`section`,
    // `article`, `header`, `footer`, `main`, `aside`, `nav`, `fieldset`,
    // `address`).
    final TableAlignment align = _elemAlignment(elem);
    if (align != TableAlignment.none) {
      final int aligned = _openContainer(0);
      final List<MarkdownBlockNode> children = _convertBlockChildren(
        elem.children,
        idPrefix: idPrefix,
      );
      if (!_keepBlockContainer(
        _closeContainer(aligned),
        hasContent: children.isNotEmpty,
      )) {
        return;
      }
      AlignedBlockNode alignedNode = _alignedByAttribute(
        align: align,
        children: children,
        span: elemSpan,
        idPrefix: idPrefix,
      );
      alignedNode = _withActiveContext(alignedNode);
      out.add(alignedNode);
      return;
    }
    final List<MarkdownBlockNode> children = _convertBlockChildren(
      elem.children,
      idPrefix: idPrefix,
    );
    if (children.isEmpty) {
      return;
    }
    if (_resolveHtml || children.length == 1) {
      out.addAll(children);
      return;
    }
    // Several blocks share one unaligned block, known only once they are
    // built: it takes its slot after them, and they stay bare when it gets
    // none.
    if (!_admitBlock()) {
      out.addAll(children);
      return;
    }
    out.add(
      createFrozenAlignedBlockNode(
        blockId: _nextNestedBlockId(idPrefix),
        alignment: TableAlignment.none,
        children: children,
        anchorId: null,
        span: elemSpan,
        scope: AlignedBlockScope.div,
        direction: HtmlDirection.none,
      ),
    );
  }

  DetailsBlockNode? _convertDetails(
    HtmlElement elem, {
    required String idPrefix,
  }) {
    if (_stopped) {
      return null;
    }
    final int details = _openContainer(0);
    final bool initiallyOpen = elem.attr('open') != null;
    final SourceSpan span = _spanForElement(elem);
    List<MarkdownInlineNode> summaryInlines = emptyFrozenInlineList;
    final List<HtmlNode> beforeSummary = <HtmlNode>[];
    final List<HtmlNode> afterSummary = <HtmlNode>[];
    bool foundSummary = false;
    HtmlDirection summaryDirection = HtmlDirection.none;

    for (final HtmlNode child in elem.children) {
      if (!foundSummary &&
          child is HtmlElement &&
          _nameOf(child) == 'summary') {
        foundSummary = true;
        summaryDirection = _blockDirection(child);
        _beginInlines(span);
        summaryInlines = _buildNormalizedInlines(child.children);
        _endInlines();
        _absorbHeadings(child.children);
      } else if (foundSummary) {
        afterSummary.add(child);
      } else {
        beforeSummary.add(child);
      }
    }

    final String summaryText = summaryInlines
        .map((MarkdownInlineNode n) => n.toPlainText())
        .join()
        .trim();
    final List<MarkdownBlockNode> blocksBefore = beforeSummary.isEmpty
        ? emptyFrozenBlockList
        : _convertBlockChildren(beforeSummary, idPrefix: idPrefix);
    final List<MarkdownBlockNode> blocksAfter = afterSummary.isEmpty
        ? emptyFrozenBlockList
        : _convertBlockChildren(afterSummary, idPrefix: idPrefix);
    final List<MarkdownBlockNode> bodyBlocks = blocksAfter.isEmpty
        ? blocksBefore
        : blocksBefore.isEmpty
        ? blocksAfter
        : _freezeBlocks(<MarkdownBlockNode>[...blocksBefore, ...blocksAfter]);
    if (!_keepBlockContainer(
      _closeContainer(details),
      hasContent: summaryInlines.isNotEmpty || bodyBlocks.isNotEmpty,
      keptEmpty: true,
    )) {
      return null;
    }
    return createFrozenDetailsBlockNode(
      blockId: _nextNestedBlockId(idPrefix),
      summary: summaryText.isEmpty
          ? (_resolveHtml && !foundSummary ? '' : detailsDefaultSummaryLabel)
          : summaryText,
      summaryInlines: summaryInlines,
      initiallyOpen: initiallyOpen,
      children: bodyBlocks,
      hasSummaryElement: !_resolveHtml || foundSummary,
      summaryDirection: summaryDirection,
      span: span,
    );
  }

  FigureBlockNode? _convertFigure(
    HtmlElement elem, {
    required String idPrefix,
  }) {
    if (_stopped) {
      return null;
    }
    final int figure = _openContainer(0);
    final SourceSpan span = _spanForElement(elem);
    List<MarkdownInlineNode> captionInlines = emptyFrozenInlineList;
    // The first `<figcaption>` child is the caption; the children before and
    // after it convert as two runs, in source order, so the caption keeps its
    // place and a later `<figcaption>` stays content where it is written.
    // The three convert in that order, so a budget that stops inside the
    // figure keeps what comes before the stop.
    final List<HtmlNode> beforeCaption = <HtmlNode>[];
    final List<HtmlNode> afterCaption = <HtmlNode>[];
    HtmlElement? captionElement;

    for (final HtmlNode child in elem.children) {
      if (captionElement == null &&
          child is HtmlElement &&
          _nameOf(child) == 'figcaption') {
        captionElement = child;
      } else if (captionElement != null) {
        afterCaption.add(child);
      } else {
        beforeCaption.add(child);
      }
    }
    final bool foundCaption = captionElement != null;

    final List<MarkdownBlockNode> blocksBefore = _convertBlockChildren(
      beforeCaption,
      idPrefix: idPrefix,
    );
    if (captionElement != null && !_stopped) {
      _beginInlines(span);
      captionInlines = _buildNormalizedInlines(captionElement.children);
      _endInlines();
      _absorbHeadings(captionElement.children);
    }
    final List<MarkdownBlockNode> blocksAfter = afterCaption.isEmpty
        ? emptyFrozenBlockList
        : _convertBlockChildren(afterCaption, idPrefix: idPrefix);
    final List<MarkdownBlockNode> bodyBlocks = blocksAfter.isEmpty
        ? blocksBefore
        : blocksBefore.isEmpty
        ? blocksAfter
        : _freezeBlocks(<MarkdownBlockNode>[...blocksBefore, ...blocksAfter]);
    final String captionText = captionInlines
        .map((MarkdownInlineNode n) => n.toPlainText())
        .join()
        .trim();
    if (!_keepBlockContainer(
      _closeContainer(figure),
      hasContent: captionInlines.isNotEmpty || bodyBlocks.isNotEmpty,
      keptEmpty: true,
    )) {
      return null;
    }
    return createFrozenFigureBlockNode(
      blockId: _nextNestedBlockId(idPrefix),
      children: bodyBlocks,
      caption: captionText.isEmpty ? null : captionText,
      captionInlines: captionInlines,
      captionIndex: foundCaption
          ? figureCaptionIndex(blocksBefore.length, bodyBlocks.length)
          : null,
      span: span,
      captionDirection: captionElement == null
          ? HtmlDirection.none
          : _blockDirection(captionElement),
    );
  }

  ListNode? _convertStandaloneListItem(
    HtmlElement elem, {
    required String idPrefix,
  }) {
    if (_stopped) {
      return null;
    }
    final bool ordered =
        _enclosingListOrdered.isNotEmpty && _enclosingListOrdered.last;
    if (_listItemCount >= budgets.maxHtmlListItems) {
      _capsItems = true;
      // The item is past the fragment's cap: its one-item list keeps the
      // count with no item, and the item's content is not converted.
      _absorbHeadings(elem.children);
      if (!_admitBlock()) {
        return null;
      }
      return createFrozenListNode(
        blockId: _nextNestedBlockId(idPrefix),
        ordered: ordered,
        start: 1,
        tight: true,
        delimiter: ordered ? '.' : '-',
        items: emptyFrozenListItemList,
        span: _spanForElement(elem),
        omittedItemCount: 1,
      );
    }
    if (ordered) {
      if (++_olDepth > _maxOlDepth) {
        _maxOlDepth = _olDepth;
      }
      if (_olDepth > _unitMaxOl) {
        _unitMaxOl = _olDepth;
      }
      if (_olDepth > _stretchOl) {
        _stretchOl = _olDepth;
      }
    } else {
      if (++_ulDepth > _maxUlDepth) {
        _maxUlDepth = _ulDepth;
      }
      if (_ulDepth > _unitMaxUl) {
        _unitMaxUl = _ulDepth;
      }
      if (_ulDepth > _stretchUl) {
        _stretchUl = _ulDepth;
      }
    }
    _enclosingListOrdered.add(ordered);
    _listItemCount++;
    final bool itemTight = !elem.children.any(
      (HtmlNode c) => c is HtmlElement && _nameOf(c) == 'p',
    );
    // The list, then its one item, each take their slot before the item's
    // first kept block.
    final int list = _openContainer(0);
    final int itemSlot = _openContainer(0);
    final List<MarkdownBlockNode> itemBlocks = _convertBlockChildren(
      elem.children,
      idPrefix: idPrefix,
    );
    _enclosingListOrdered.removeLast();
    if (ordered) {
      _olDepth--;
    } else {
      _ulDepth--;
    }
    final bool itemKept = _keepBlockContainer(
      _closeContainer(itemSlot),
      hasContent: itemBlocks.isNotEmpty,
      keptEmpty: true,
    );
    if (!_keepBlockContainer(_closeContainer(list), hasContent: itemKept)) {
      return null;
    }
    final SourceSpan elemSpan = _spanForElement(elem);
    final ListItemNode item = createFrozenListItemNode(
      blockId: _nextNestedBlockId(idPrefix),
      taskState: null,
      children: itemBlocks,
      span: elemSpan,
      direction: _blockDirection(elem),
    );
    return createFrozenListNode(
      blockId: _nextNestedBlockId(idPrefix),
      ordered: ordered,
      start: 1,
      tight: itemTight,
      delimiter: ordered ? '.' : '-',
      items: freezeFreshList<ListItemNode>(<ListItemNode>[item]),
      span: elemSpan,
    );
  }

  static bool _isListItemTag(int tagId) => tagId == _HtmlTag.li.index;

  static bool _isDefinitionPartTag(int tagId) =>
      tagId == _HtmlTag.dt.index || tagId == _HtmlTag.dd.index;

  /// Whether [element], a child of a list's element, is a shell: an element
  /// that is not itself structure and stands between the list and one of its
  /// parts, as an inline element left open in one part does around the next.
  /// [isPart] tells the tags of the list's parts.
  static bool _isShellOf(HtmlElement element, bool Function(int tagId) isPart) {
    if (isPart(element.tagId) || _isStructuralBlockTag(element.tagId)) {
      return false;
    }
    for (final HtmlNode child in element.children) {
      if (child is HtmlElement &&
          (isPart(child.tagId) || _isShellOf(child, isPart))) {
        return true;
      }
    }
    return false;
  }

  /// Adds the wrapper of each of [shells] to the active ones, and returns
  /// how many it added and the anchors of the shells not yet in [anchored].
  ({int pushed, List<({HtmlElement shell, String anchorId})> anchors})
  _enterShells(List<HtmlElement> shells, Set<HtmlElement> anchored) {
    final List<({HtmlElement shell, String anchorId})> anchors =
        <({HtmlElement shell, String anchorId})>[];
    int pushed = 0;
    for (int i = 0; i < shells.length; i++) {
      final HtmlElement shell = shells[i];
      final ({HtmlWrapperEntry? entry, String? anchorId}) info =
          _wrapperInfoFor(shell);
      if (info.entry != null) {
        _activeWrappers.add(info.entry!);
        pushed++;
      }
      if (info.anchorId != null && !anchored.contains(shell)) {
        anchors.add((shell: shell, anchorId: info.anchorId!));
      }
    }
    return (pushed: pushed, anchors: anchors);
  }

  void _leaveShells(int pushed) {
    for (int i = 0; i < pushed; i++) {
      _activeWrappers.removeLast();
    }
  }

  /// The blocks of [nodes], the content of a list's part, inside [shells],
  /// the shells that stand around it. The first content of a shell takes the
  /// shell's anchor, which [anchored] then records; [emitAnchorIfEmpty] says
  /// whether content with no block takes it too.
  List<MarkdownBlockNode> _convertUnderShells(
    List<HtmlNode> nodes,
    List<HtmlElement> shells, {
    required Set<HtmlElement> anchored,
    required String idPrefix,
    required bool emitAnchorIfEmpty,
  }) {
    if (shells.isEmpty) {
      return _convertBlockChildren(nodes, idPrefix: idPrefix);
    }
    final (:int pushed, :List<({HtmlElement shell, String anchorId})> anchors) =
        _enterShells(shells, anchored);
    final List<MarkdownBlockNode> converted = _convertBlockChildren(
      nodes,
      idPrefix: idPrefix,
    );
    _leaveShells(pushed);
    if (anchors.isEmpty || (converted.isEmpty && !emitAnchorIfEmpty)) {
      return converted;
    }
    final List<MarkdownBlockNode> mutable = List<MarkdownBlockNode>.of(
      converted,
    );
    for (int i = anchors.length - 1; i >= 0; i--) {
      final ({HtmlElement shell, String anchorId}) anchor = anchors[i];
      anchored.add(anchor.shell);
      _attachAnchorToBlocks(
        mutable,
        startIndex: 0,
        anchorId: anchor.anchorId,
        idPrefix: idPrefix,
        span: _spanForElement(anchor.shell),
      );
    }
    return _freezeBlocks(mutable);
  }

  /// The blocks of [bare], content that stands between a list's parts, each
  /// run of nodes inside the same shells converted together.
  List<MarkdownBlockNode> _convertBareUnderShells(
    List<_BareListNode> bare, {
    required Set<HtmlElement> anchored,
    required String idPrefix,
    required bool emitAnchorIfEmpty,
  }) {
    if (bare.isEmpty || _stopped) {
      return emptyFrozenBlockList;
    }
    bool sameShells(List<HtmlElement> a, List<HtmlElement> b) {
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

    final List<MarkdownBlockNode> result = <MarkdownBlockNode>[];
    int i = 0;
    while (i < bare.length && !_stopped) {
      final List<HtmlElement> shells = bare[i].shells;
      final List<HtmlNode> nodes = <HtmlNode>[bare[i].node];
      int j = i + 1;
      while (j < bare.length && sameShells(bare[j].shells, shells)) {
        nodes.add(bare[j].node);
        j++;
      }
      result.addAll(
        _convertUnderShells(
          nodes,
          shells,
          anchored: anchored,
          idPrefix: idPrefix,
          emitAnchorIfEmpty: emitAnchorIfEmpty,
        ),
      );
      i = j;
    }
    return result.isEmpty ? emptyFrozenBlockList : _freezeBlocks(result);
  }

  /// The inlines of the definition term [dt], which take the lines of
  /// [holder], inside [shells], as [_convertUnderShells] converts blocks.
  List<MarkdownInlineNode> _termUnderShells(
    HtmlElement dt,
    List<HtmlElement> shells, {
    required Set<HtmlElement> anchored,
    required SourceSpan? holder,
  }) {
    if (shells.isEmpty) {
      return _buildNormalizedInlines(dt.children);
    }
    final (:int pushed, :List<({HtmlElement shell, String anchorId})> anchors) =
        _enterShells(shells, anchored);
    final List<MarkdownInlineNode> inlines = _buildNormalizedInlines(
      dt.children,
    );
    _leaveShells(pushed);
    if (anchors.isEmpty) {
      return inlines;
    }
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
    for (int i = 0; i < anchors.length; i++) {
      if (!_admitInline()) {
        break;
      }
      final HtmlElement shell = anchors[i].shell;
      anchored.add(shell);
      final SourceSpan span = _spanForElement(shell);
      out.add(
        createFrozenAnchorInlineNode(
          id: anchors[i].anchorId,
          name: null,
          children: emptyFrozenInlineList,
          hasExplicitId: true,
          span: span == SourceSpan.zero || holder == null
              ? span
              : createUncheckedSpan(
                  startOffset: span.startOffset,
                  endOffset: span.endOffset,
                  startLine: holder.startLine,
                  endLine: holder.endLine,
                ),
        ),
      );
    }
    return _freezeInlines(out..addAll(inlines));
  }

  void _appendList(
    HtmlElement elem, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    if (_stopped) {
      return;
    }
    final bool ordered = _nameOf(elem) == 'ol';
    final int start = ordered
        ? (_parseHtmlInteger(elem.attr('start')) ?? 1)
        : 1;

    final List<_BareListNode> leadingBare = <_BareListNode>[];
    final List<_PendingListItem> pendingItems = <_PendingListItem>[];

    void addBareNode(HtmlNode bareNode, List<HtmlElement> shells) {
      final _BareListNode entry = (
        node: bareNode,
        shells: shells.isEmpty
            ? const <HtmlElement>[]
            : List<HtmlElement>.of(shells),
      );
      if (pendingItems.isEmpty) {
        leadingBare.add(entry);
      } else {
        final _PendingListItem last = pendingItems.last;
        last.attachedBare.add(entry);
        if (!last.hasDirectP &&
            bareNode is HtmlElement &&
            _nameOf(bareNode) == 'p') {
          pendingItems[pendingItems.length - 1] = (
            elem: last.elem,
            shells: last.shells,
            attachedBare: last.attachedBare,
            hasDirectP: true,
          );
        }
      }
    }

    void collectListNodes(List<HtmlNode> nodes, List<HtmlElement> shells) {
      for (final HtmlNode child in nodes) {
        if (child is HtmlElement) {
          if (child.tagId == _HtmlTag.li.index) {
            final bool hasP = child.children.any(
              (HtmlNode c) => c is HtmlElement && _nameOf(c) == 'p',
            );
            pendingItems.add((
              elem: child,
              shells: shells.isEmpty
                  ? const <HtmlElement>[]
                  : List<HtmlElement>.of(shells),
              attachedBare: <_BareListNode>[],
              hasDirectP: hasP,
            ));
            continue;
          }
          if (_isShellOf(child, _isListItemTag)) {
            shells.add(child);
            collectListNodes(child.children, shells);
            shells.removeLast();
            continue;
          }
        }
        addBareNode(child, shells);
      }
    }

    collectListNodes(elem.children, <HtmlElement>[]);

    final Set<HtmlElement> anchoredShells = Set<HtmlElement>.identity();

    if (leadingBare.isNotEmpty) {
      final List<MarkdownBlockNode> leadingBlocks = _convertBareUnderShells(
        leadingBare,
        anchored: anchoredShells,
        idPrefix: idPrefix,
        emitAnchorIfEmpty: pendingItems.isEmpty,
      );
      if (leadingBlocks.isNotEmpty) {
        out.addAll(leadingBlocks);
      }
    }

    if (pendingItems.isEmpty || _stopped) {
      return;
    }

    // The list takes its slot before the first block of its first kept
    // item, and each item before its own first block.
    final int list = _openContainer(0);
    if (ordered) {
      if (++_olDepth > _maxOlDepth) {
        _maxOlDepth = _olDepth;
      }
      if (_olDepth > _unitMaxOl) {
        _unitMaxOl = _olDepth;
      }
      if (_olDepth > _stretchOl) {
        _stretchOl = _olDepth;
      }
    } else {
      if (++_ulDepth > _maxUlDepth) {
        _maxUlDepth = _ulDepth;
      }
      if (_ulDepth > _unitMaxUl) {
        _unitMaxUl = _ulDepth;
      }
      if (_ulDepth > _stretchUl) {
        _stretchUl = _ulDepth;
      }
    }
    _enclosingListOrdered.add(ordered);

    final List<_ConvertedListItem> convertedItems = <_ConvertedListItem>[];
    bool allTight = true;
    int omittedItemCount = 0;

    for (int p = 0; p < pendingItems.length; p++) {
      final _PendingListItem rawItem = pendingItems[p];
      if (_listItemCount >= budgets.maxHtmlListItems) {
        // The cap counts items across the fragment. Each item past it is
        // counted and not converted, nor is the bare content attached to it.
        omittedItemCount = pendingItems.length - p;
        _capsItems = true;
        for (final _PendingListItem omitted in pendingItems.skip(p)) {
          _absorbHeadings(omitted.elem.children);
          _absorbHeadings(<HtmlNode>[
            for (final _BareListNode bare in omitted.attachedBare) bare.node,
          ]);
        }
        break;
      }
      if (_stopped) {
        break;
      }
      _listItemCount++;
      final int itemSlot = _openContainer(0);
      List<MarkdownBlockNode> itemBlocks = _convertUnderShells(
        rawItem.elem.children,
        rawItem.shells,
        anchored: anchoredShells,
        idPrefix: idPrefix,
        emitAnchorIfEmpty: true,
      );
      if (rawItem.attachedBare.isNotEmpty && !_stopped) {
        final List<MarkdownBlockNode> attached = _convertBareUnderShells(
          rawItem.attachedBare,
          anchored: anchoredShells,
          idPrefix: idPrefix,
          emitAnchorIfEmpty: true,
        );
        if (attached.isNotEmpty) {
          itemBlocks = itemBlocks.isEmpty
              ? attached
              : _freezeBlocks(<MarkdownBlockNode>[...itemBlocks, ...attached]);
        }
      }
      if (!_keepBlockContainer(
        _closeContainer(itemSlot),
        hasContent: itemBlocks.isNotEmpty,
        keptEmpty: true,
      )) {
        break;
      }
      final bool itemTight = !rawItem.hasDirectP;
      if (!itemTight) {
        allTight = false;
      }
      convertedItems.add((
        elem: rawItem.elem,
        blocks: itemBlocks,
        tight: itemTight,
      ));
    }

    _enclosingListOrdered.removeLast();
    if (ordered) {
      _olDepth--;
    } else {
      _ulDepth--;
    }

    // A list whose items were all omitted is kept with no item, so its
    // count has a node to stay on.
    if (!_keepBlockContainer(
      _closeContainer(list),
      hasContent: convertedItems.isNotEmpty || omittedItemCount != 0,
    )) {
      return;
    }

    final List<ListItemNode> finalItems = <ListItemNode>[];
    for (int i = 0; i < convertedItems.length; i++) {
      final entry = convertedItems[i];
      finalItems.add(
        createFrozenListItemNode(
          blockId: _nextNestedBlockId(idPrefix),
          taskState: null,
          children: entry.blocks,
          span: _spanForElement(entry.elem),
          tight: entry.tight == allTight ? null : entry.tight,
          direction: _blockDirection(entry.elem),
        ),
      );
    }

    out.add(
      createFrozenListNode(
        blockId: _nextNestedBlockId(idPrefix),
        ordered: ordered,
        start: start,
        tight: allTight,
        delimiter: ordered ? '.' : '-',
        items: finalItems.isEmpty
            ? emptyFrozenListItemList
            : freezeFreshList<ListItemNode>(finalItems),
        span: _spanForElement(elem),
        omittedItemCount: omittedItemCount,
      ),
    );
  }

  void _appendDefinitionList(
    HtmlElement elem, {
    required List<MarkdownBlockNode> out,
    required String idPrefix,
  }) {
    if (_stopped) {
      return;
    }
    final List<_BareListNode> leadingBare = <_BareListNode>[];
    final Set<HtmlElement> anchoredShells = Set<HtmlElement>.identity();
    // The shells open around the node the visit below reads, outermost
    // first, and where each stands: its siblings and its index among them.
    final List<HtmlElement> shells = <HtmlElement>[];
    final List<({List<HtmlNode> siblings, int index})> shellPlaces =
        <({List<HtmlNode> siblings, int index})>[];
    final List<DefinitionGroup> groups = <DefinitionGroup>[];
    // The depth of the list's container once its first group opens: the
    // bare content before that group converts first, as blocks before the
    // list, and the list then takes its slot before its first kept node.
    int? list;

    // Opens the list's container before the first `dt` or `dd`, converting
    // the bare content before it first.
    void openList() {
      if (list != null) {
        return;
      }
      if (leadingBare.isNotEmpty) {
        out.addAll(
          _convertBareUnderShells(
            leadingBare,
            anchored: anchoredShells,
            idPrefix: idPrefix,
            emitAnchorIfEmpty: false,
          ),
        );
        leadingBare.clear();
      }
      list = _openContainer(0);
    }

    List<MarkdownInlineNode>? currentTerm;
    List<List<MarkdownBlockNode>> currentDefs = <List<MarkdownBlockNode>>[];
    // The open group's term direction and one [HtmlDirection] code per entry
    // of [currentDefs], under resolveHtml.
    HtmlDirection currentTermDirection = HtmlDirection.none;
    List<int> currentDefDirections = <int>[];
    // The groups opened so far: the group opened [n]th is the list's group
    // [n], as each group flushes before the next opens and only a budget
    // stop drops one, the last.
    int groupsOpened = 0;
    // The `(firstGroup, groupCount, direction)` triple of each `div` the
    // walk enters, in tree order, under resolveHtml; a `div` that opens no
    // group keeps a count of `0` and is dropped at the end.
    List<int>? divScopes;
    final List<_BareListNode> pendingBare = <_BareListNode>[];
    HtmlNode? groupFirstNode;
    HtmlNode? groupLastNode;
    HtmlElement? groupWrapperDiv;
    // The span of the open group when a `dt` opened it, read before its
    // term's inlines are built so they take the group's lines; null for a
    // group a `dd` or other node opened, whose term holds no inline.
    SourceSpan? termGroupSpan;

    SourceSpan groupSpanOf(
      HtmlNode? first,
      HtmlNode? last,
      HtmlElement? wrapperDiv,
    ) {
      if (wrapperDiv != null) {
        return _spanForElement(wrapperDiv);
      }
      if (first != null && last != null) {
        return _spanForLiteralRange(
          first.literalStart,
          last.literalEnd,
          first.startLineDelta,
          last.endLineDelta,
        );
      }
      return SourceSpan.zero;
    }

    // The one of [node] and [last], the group's last node before it, that ends
    // later: an inline element a definition leaves open stands again after it,
    // empty, and can end before the definition's own content does.
    HtmlNode laterEnding(HtmlNode? last, HtmlNode node) =>
        last != null && last.literalEnd > node.literalEnd ? last : node;

    // The last node of the group the `dt` at [termIndex] of [children] opens,
    // as the visit below records it: the last `dd`, or other node that is not
    // white space, before the next `dt`, reading each `div` and shell in
    // place and then what follows the shells around the `dt`. A `dt` inside
    // a `div` takes that `div` as its group's extent and never reads this.
    HtmlNode termGroupLastNode(List<HtmlNode> children, int termIndex) {
      HtmlNode last = children[termIndex];
      bool read(List<HtmlNode> nodes, int from) {
        for (int i = from; i < nodes.length; i++) {
          final HtmlNode node = nodes[i];
          if (node is HtmlElement) {
            final String tag = _nameOf(node);
            if (tag == 'dt') {
              return false;
            }
            if (tag == 'div' || _isShellOf(node, _isDefinitionPartTag)) {
              if (!read(node.children, 0)) {
                return false;
              }
              continue;
            }
          }
          if (node is! HtmlText || !_isAllCollapsibleWhitespace(node.text)) {
            last = laterEnding(last, node);
          }
        }
        return true;
      }

      bool open = read(children, termIndex + 1);
      for (int i = shellPlaces.length - 1; open && i >= 0; i--) {
        open = read(shellPlaces[i].siblings, shellPlaces[i].index + 1);
      }
      return last;
    }

    void flushPendingBareIntoGroup() {
      if (pendingBare.isEmpty) {
        return;
      }
      final List<MarkdownBlockNode> bareBlocks = _convertBareUnderShells(
        pendingBare,
        anchored: anchoredShells,
        idPrefix: idPrefix,
        emitAnchorIfEmpty: true,
      );
      pendingBare.clear();
      if (bareBlocks.isEmpty) {
        return;
      }
      if (currentDefs.isNotEmpty) {
        final List<MarkdownBlockNode> merged = _freezeBlocks(
          <MarkdownBlockNode>[...currentDefs.last, ...bareBlocks],
        );
        currentDefs[currentDefs.length - 1] = merged;
      } else {
        currentDefs.add(bareBlocks);
        currentDefDirections.add(0);
      }
    }

    void flushGroup() {
      final List<MarkdownInlineNode>? term = currentTerm;
      if (term == null) {
        return;
      }
      flushPendingBareIntoGroup();
      // A group the stop left with nothing is not kept.
      if (!_stopped || term.isNotEmpty || currentDefs.isNotEmpty) {
        final SourceSpan groupSpan =
            termGroupSpan ??
            groupSpanOf(groupFirstNode, groupLastNode, groupWrapperDiv);
        // A visit a budget stopped ends its group early, so only a complete
        // visit has to agree with the span its term read.
        assert(
          termGroupSpan == null ||
              _stopped ||
              termGroupSpan ==
                  groupSpanOf(groupFirstNode, groupLastNode, groupWrapperDiv),
          'a term read the span its group ends with',
        );
        groups.add(
          createFrozenDefinitionGroup(
            term: term,
            definitions: freezeFreshList<List<MarkdownBlockNode>>(currentDefs),
            termDirection: currentTermDirection,
            definitionDirections: currentDefDirections.any((int d) => d != 0)
                ? Uint8List.fromList(currentDefDirections)
                : null,
            span: groupSpan,
          ),
        );
      }
      currentTerm = null;
      currentDefs = <List<MarkdownBlockNode>>[];
      currentTermDirection = HtmlDirection.none;
      currentDefDirections = <int>[];
      groupFirstNode = null;
      groupLastNode = null;
      groupWrapperDiv = null;
      termGroupSpan = null;
    }

    void visitDlChildren(List<HtmlNode> children, HtmlElement? wrapperDiv) {
      for (int i = 0; i < children.length; i++) {
        final HtmlNode child = children[i];
        if (_stopped) {
          return;
        }
        if (child is HtmlElement) {
          final String childTag = _nameOf(child);
          if (childTag == 'div') {
            final int groupsBefore = groups.length;
            final bool hadOpenTerm = currentTerm != null;
            final int openedBefore = groupsOpened;
            final List<int>? scopes = _resolveHtml
                ? (divScopes ??= <int>[])
                : null;
            final int scopeAt = scopes?.length ?? 0;
            if (scopes != null) {
              // A `div` with no valid `dir` is auto, as GitHub marks it.
              final HtmlDirection direction = _elemDirection(child);
              scopes.addAll(<int>[
                openedBefore,
                0,
                (direction == HtmlDirection.none
                        ? HtmlDirection.auto
                        : direction)
                    .index,
              ]);
            }
            visitDlChildren(child.children, child);
            if (!hadOpenTerm &&
                currentTerm != null &&
                groups.length == groupsBefore) {
              groupWrapperDiv = child;
              flushGroup();
            }
            if (scopes != null) {
              scopes[scopeAt + 1] = groupsOpened - openedBefore;
            }
            continue;
          }
          if (childTag == 'dt') {
            openList();
            flushGroup();
            groupsOpened++;
            currentTermDirection = _blockDirection(child);
            groupFirstNode = child;
            groupLastNode = child;
            groupWrapperDiv = wrapperDiv;
            if (_tracksSpans) {
              final SourceSpan termSpan = groupSpanOf(
                child,
                wrapperDiv == null ? termGroupLastNode(children, i) : null,
                wrapperDiv,
              );
              termGroupSpan = termSpan;
              _beginInlines(termSpan);
            }
            currentTerm = _termUnderShells(
              child,
              shells,
              anchored: anchoredShells,
              holder: termGroupSpan,
            );
            _endInlines();
            _absorbHeadings(child.children);
            continue;
          }
          if (childTag == 'dd') {
            openList();
            if (currentTerm == null) {
              groupsOpened++;
              currentTerm = emptyFrozenInlineList;
              groupFirstNode = child;
              groupWrapperDiv = wrapperDiv;
            } else {
              flushPendingBareIntoGroup();
            }
            groupLastNode = laterEnding(groupLastNode, child);
            final List<MarkdownBlockNode> defBlocks = _convertUnderShells(
              child.children,
              shells,
              anchored: anchoredShells,
              idPrefix: idPrefix,
              emitAnchorIfEmpty: true,
            );
            if (defBlocks.isNotEmpty) {
              currentDefs.add(defBlocks);
              currentDefDirections.add(_blockDirection(child).index);
            }
            continue;
          }
          if (_isShellOf(child, _isDefinitionPartTag)) {
            shells.add(child);
            shellPlaces.add((siblings: children, index: i));
            visitDlChildren(child.children, wrapperDiv);
            shells.removeLast();
            shellPlaces.removeLast();
            continue;
          }
        }
        final _BareListNode bare = (
          node: child,
          shells: shells.isEmpty
              ? const <HtmlElement>[]
              : List<HtmlElement>.of(shells),
        );
        if (currentTerm == null && groups.isEmpty) {
          leadingBare.add(bare);
        } else {
          final bool isWs =
              child is HtmlText && _isAllCollapsibleWhitespace(child.text);
          if (!isWs) {
            if (currentTerm == null) {
              groupsOpened++;
              currentTerm = emptyFrozenInlineList;
            }
            groupFirstNode ??= child;
            groupLastNode = laterEnding(groupLastNode, child);
          }
          if (!isWs || currentTerm != null) {
            pendingBare.add(bare);
          }
        }
      }
    }

    visitDlChildren(elem.children, null);
    flushGroup();

    final int? listDepth = list;
    if (listDepth == null) {
      // No `dt` or `dd`: the content converts as bare blocks alone.
      if (leadingBare.isNotEmpty) {
        out.addAll(
          _convertBareUnderShells(
            leadingBare,
            anchored: anchoredShells,
            idPrefix: idPrefix,
            emitAnchorIfEmpty: true,
          ),
        );
      }
      return;
    }
    if (!_keepBlockContainer(
      _closeContainer(listDepth),
      hasContent: groups.isNotEmpty,
    )) {
      return;
    }
    out.add(
      createFrozenDefinitionListNode(
        blockId: _nextNestedBlockId(idPrefix),
        groups: freezeFreshList<DefinitionGroup>(groups),
        fromHtml: true,
        divScopes: _keptScopes(divScopes, groups.length),
        span: _spanForElement(elem),
      ),
    );
  }

  /// The `(first, count, direction)` triples of [scopes] that reach into the
  /// [kept] entries a conversion kept, each clamped to them, or `null` when
  /// none does: a triple with no entry, or past the kept ones, is dropped.
  static Int32List? _keptScopes(List<int>? scopes, int kept) {
    if (scopes == null) {
      return null;
    }
    final List<int> out = <int>[];
    for (int i = 0; i + 2 < scopes.length; i += 3) {
      final int first = scopes[i];
      final int count = scopes[i + 1];
      if (count == 0 || first >= kept) {
        continue;
      }
      out
        ..add(first)
        ..add(first + count > kept ? kept - first : count)
        ..add(scopes[i + 2]);
    }
    return out.isEmpty ? null : Int32List.fromList(out);
  }

  bool _containsBlockElement(List<HtmlNode> nodes) {
    for (final HtmlNode node in nodes) {
      if (node is HtmlElement) {
        if (_isBlockElement(node)) {
          return true;
        }
        if (node.children.isNotEmpty && _containsBlockElement(node.children)) {
          return true;
        }
      }
    }
    return false;
  }

  List<MarkdownBlockNode> _boldBlockCellBlocks(
    List<MarkdownBlockNode> blocks,
    SourceSpan fallbackSpan,
  ) {
    bool changed = false;
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    for (final MarkdownBlockNode block in blocks) {
      if (block is ParagraphNode && block.children.isNotEmpty) {
        changed = true;
        final SourceSpan paraSpan = block.span == SourceSpan.zero
            ? fallbackSpan
            : block.span;
        out.add(
          carryRunAttachment(
            block,
            rebindFrozenParagraphNode(
              block,
              children: _freezeInlines(<MarkdownInlineNode>[
                createFrozenStrongNode(
                  children: block.children,
                  delimiter: '**',
                  span: paraSpan,
                ),
              ]),
            ),
          ),
        );
      } else {
        out.add(block);
      }
    }
    return changed ? _freezeBlocks(out) : blocks;
  }

  TableNode? _convertTable(HtmlElement tableElem, {required String idPrefix}) {
    if (_stopped) {
      return null;
    }
    final int table = _openContainer(0);

    final int maxRows = budgets.maxHtmlTableRows;
    final int maxColsBudget = budgets.maxHtmlTableColumns;
    final int maxColspan = budgets.maxHtmlColspan;
    final bool keepCaptions =
        !_resolveHtml || keepsHtmlElement(options, 'caption');
    final List<List<MarkdownBlockNode>> captions = <List<MarkdownBlockNode>>[];
    final List<_ParsedRowGroup> theadGroups = <_ParsedRowGroup>[];
    final List<_ParsedRowGroup> bodyGroups = <_ParsedRowGroup>[];
    final List<_ParsedRowGroup> tfootGroups = <_ParsedRowGroup>[];
    final List<_ParsedRow> implicitBodyRows = <_ParsedRow>[];
    final List<_TableCellEntry> looseCells = <_TableCellEntry>[];
    // The captions and kept cells in tree order: each is converted in this
    // order once the grid has placed the cells, a caption when [cell] is
    // null and a cell only when the grid placed it.
    final List<({HtmlElement element, _TableCellEntry? cell})> conversions =
        <({HtmlElement element, _TableCellEntry? cell})>[];

    int totalRows = 0;
    int omittedRowCount = 0;
    bool pendingOmittedLooseCells = false;

    void flushLooseCells(List<_ParsedRow> target) {
      if (looseCells.isNotEmpty) {
        if (totalRows < maxRows) {
          target.add(_ParsedRow(List<_TableCellEntry>.of(looseCells)));
          totalRows++;
        } else {
          omittedRowCount++;
        }
        looseCells.clear();
      }
      if (pendingOmittedLooseCells) {
        omittedRowCount++;
        pendingOmittedLooseCells = false;
      }
    }

    void flushImplicitBodyGroup() {
      flushLooseCells(implicitBodyRows);
      if (implicitBodyRows.isNotEmpty) {
        bodyGroups.add(
          _ParsedRowGroup(
            List<_ParsedRow>.of(implicitBodyRows),
            HtmlDirection.none,
          ),
        );
        implicitBodyRows.clear();
      }
    }

    // A cell of a kept row, recorded for the grid and queued for conversion
    // in tree order.
    _TableCellEntry recordCell(HtmlElement cellElem) {
      final _TableCellEntry entry = _TableCellEntry(
        element: cellElem,
        colspan: _parseColspan(
          cellElem.attr('colspan'),
          remainingCols: maxColspan,
          maxColspan: maxColspan,
        ),
        rowspan: _parseRowspan(cellElem.attr('rowspan')),
        isTh: _nameOf(cellElem) == 'th',
        direction: _blockDirection(cellElem),
      );
      conversions.add((element: cellElem, cell: entry));
      return entry;
    }

    _ParsedCell convertCell(_TableCellEntry entry) {
      final HtmlElement cellElem = entry.element;
      final List<HtmlNode> cellNodes = cellElem.children;
      final SourceSpan span = _spanForElement(cellElem);
      final List<MarkdownBlockNode> blocks =
          (_containsBlockElement(cellNodes) || _isWholeDisplayMath(cellNodes))
          ? _convertBlockChildren(cellNodes, idPrefix: idPrefix)
          : emptyFrozenBlockList;
      _beginInlines(span);
      final List<MarkdownInlineNode> inlines = _buildNormalizedInlineCell(
        cellNodes,
      );
      _endInlines();
      return _ParsedCell(
        children: inlines,
        blocks: blocks,
        alignment: _elemAlignment(cellElem),
        colspan: entry.colspan,
        rowspan: entry.rowspan,
        isTh: entry.isTh,
        direction: entry.direction,
        span: span,
      );
    }

    // A `tr` of the tree holds `th` and `td` elements and fillers alone
    // ([_isRowFiller]), so the row walk converts each cell where it meets it
    // and skips every other child.
    bool trWouldProduceRow(HtmlElement trElem) {
      for (final HtmlNode child in trElem.children) {
        if (child is HtmlElement && _isTableCellElement(child)) {
          return true;
        }
        assert(_isRowFiller(child), 'a row holds cells and fillers alone');
      }
      return false;
    }

    // Every cell of the row is recorded, past the column cap too: the grid
    // places the cells, rowspans from earlier rows included, before the cap
    // applies, and the widest placed row gives the omitted column count.
    _ParsedRow? parseTr(HtmlElement trElem) {
      final List<_TableCellEntry> cells = <_TableCellEntry>[];
      for (final HtmlNode child in trElem.children) {
        if (child is! HtmlElement || !_isTableCellElement(child)) {
          assert(_isRowFiller(child), 'a row holds cells and fillers alone');
          continue;
        }
        cells.add(recordCell(child));
      }
      return cells.isEmpty ? null : _ParsedRow(cells, _blockDirection(trElem));
    }

    void collectSectionRows(
      HtmlElement section,
      List<_ParsedRowGroup> groupList,
    ) {
      final List<_ParsedRow> sectionRows = <_ParsedRow>[];
      for (final HtmlNode child in section.children) {
        if (child is! HtmlElement) {
          continue;
        }
        if (_nameOf(child) == 'tr') {
          flushLooseCells(sectionRows);
          if (totalRows < maxRows) {
            final _ParsedRow? row = parseTr(child);
            if (row != null) {
              sectionRows.add(row);
              totalRows++;
            }
          } else if (trWouldProduceRow(child)) {
            omittedRowCount++;
            _absorbHeadings(child.children);
          }
        } else if (_nameOf(child) == 'th' || _nameOf(child) == 'td') {
          if (totalRows < maxRows) {
            looseCells.add(recordCell(child));
          } else {
            pendingOmittedLooseCells = true;
          }
        }
      }
      flushLooseCells(sectionRows);
      if (sectionRows.isNotEmpty) {
        groupList.add(_ParsedRowGroup(sectionRows, _blockDirection(section)));
      }
    }

    void walkTableChildren(List<HtmlNode> children) {
      for (final HtmlNode child in children) {
        if (child is! HtmlElement) {
          continue;
        }
        switch (_nameOf(child)) {
          case 'caption':
            if (keepCaptions) {
              conversions.add((element: child, cell: null));
            }
          case 'colgroup':
          case 'col':
          case 'table':
            break;
          case 'thead':
            flushImplicitBodyGroup();
            collectSectionRows(child, theadGroups);
          case 'tbody':
            flushImplicitBodyGroup();
            collectSectionRows(child, bodyGroups);
          case 'tfoot':
            flushImplicitBodyGroup();
            collectSectionRows(child, tfootGroups);
          case 'tr':
            flushLooseCells(implicitBodyRows);
            if (totalRows < maxRows) {
              final _ParsedRow? row = parseTr(child);
              if (row != null) {
                implicitBodyRows.add(row);
                totalRows++;
              }
            } else if (trWouldProduceRow(child)) {
              omittedRowCount++;
            }
          case 'th':
          case 'td':
            if (totalRows < maxRows) {
              looseCells.add(recordCell(child));
            } else {
              pendingOmittedLooseCells = true;
            }
          default:
            walkTableChildren(child.children);
        }
      }
    }

    walkTableChildren(tableElem.children);
    flushImplicitBodyGroup();

    int theadRowCount = 0;
    for (final _ParsedRowGroup g in theadGroups) {
      theadRowCount += g.rows.length;
    }
    final List<_ParsedRowGroup> rowGroups = <_ParsedRowGroup>[
      ...theadGroups,
      ...bodyGroups,
      ...tfootGroups,
    ];

    final List<HtmlTableRawGroup<_TableCellEntry>> rawGroups =
        <HtmlTableRawGroup<_TableCellEntry>>[
          for (final _ParsedRowGroup group in rowGroups)
            HtmlTableRawGroup<_TableCellEntry>(
              rows: <List<({_TableCellEntry cell, int colspan, int rowspan})>>[
                for (final _ParsedRow row in group.rows)
                  <({_TableCellEntry cell, int colspan, int rowspan})>[
                    for (final _TableCellEntry cell in row.cells)
                      (
                        cell: cell,
                        colspan: cell.colspan,
                        rowspan: cell.rowspan,
                      ),
                  ],
              ],
            ),
        ];

    final HtmlTableGrid<_TableCellEntry> grid =
        buildHtmlTableGrid<_TableCellEntry>(
          rawGroups,
          maxColumns: maxColsBudget,
        );
    final int maxCols = grid.columnCount;
    final int omittedColumnCount = grid.omittedColumnCount;
    for (final List<HtmlTablePlacedCell<_TableCellEntry>> placedRow
        in grid.rows) {
      for (final HtmlTablePlacedCell<_TableCellEntry> p in placedRow) {
        p.cell.placed = true;
      }
    }
    for (final ({HtmlElement element, _TableCellEntry? cell}) conversion
        in conversions) {
      if (_stopped) {
        break;
      }
      final _TableCellEntry? cell = conversion.cell;
      if (cell == null) {
        final HtmlElement captionElem = conversion.element;
        final HtmlDirection direction = _blockDirection(captionElem);
        if (direction == HtmlDirection.none) {
          final List<MarkdownBlockNode> capBlocks = _convertBlockChildren(
            captionElem.children,
            idPrefix: idPrefix,
          );
          if (capBlocks.isNotEmpty) {
            captions.add(capBlocks);
          }
          continue;
        }
        // A caption with `dir` is a kept element with no node of its own:
        // one aligned block of that direction holds its blocks.
        final int slot = _openContainer(0);
        final List<MarkdownBlockNode> capBlocks = _convertBlockChildren(
          captionElem.children,
          idPrefix: idPrefix,
        );
        if (_keepBlockContainer(
          _closeContainer(slot),
          hasContent: capBlocks.isNotEmpty,
        )) {
          AlignedBlockNode wrapper = _alignedByAttribute(
            align: TableAlignment.none,
            children: capBlocks,
            span: _spanForElement(captionElem),
            idPrefix: idPrefix,
            scope: AlignedBlockScope.container,
            direction: direction,
          );
          wrapper = _withActiveContext(wrapper);
          captions.add(_freezeBlocks(<MarkdownBlockNode>[wrapper]));
        }
      } else if (cell.placed) {
        final _ParsedCell converted = convertCell(cell);
        // A cell the stop cut before its first node is left with the rest.
        if (!_stopped ||
            converted.children.isNotEmpty ||
            converted.blocks.isNotEmpty) {
          cell.converted = converted;
        }
      } else {
        _absorbHeadings(cell.element.children);
      }
    }
    final List<List<MarkdownBlockNode>> frozenCaptions = captions.isEmpty
        ? const <List<MarkdownBlockNode>>[]
        : freezeFreshList<List<MarkdownBlockNode>>(captions);

    bool captionsHoldBlocks = false;
    for (int c = 0; c < frozenCaptions.length; c++) {
      if (frozenCaptions[c].isNotEmpty) {
        captionsHoldBlocks = true;
        break;
      }
    }

    final bool admitted = _closeContainer(table);
    // The rows the table keeps: none when its column cap leaves no column,
    // else every row up to the last one holding a converted cell after a
    // budget stop. A cell the stop cut before its first node, or after the
    // stop, is left empty in a kept row.
    int keptRowCount = maxCols == 0 ? 0 : grid.rows.length;
    if (_stopped) {
      while (keptRowCount > 0 &&
          !grid.rows[keptRowCount - 1].any(
            (HtmlTablePlacedCell<_TableCellEntry> p) =>
                p.cell.converted != null,
          )) {
        keptRowCount--;
      }
    }
    final Int32List? rowScopes = _resolveHtml
        ? _tableRowScopes(rowGroups, keptRowCount)
        : null;

    if (keptRowCount == 0) {
      // A table whose caps or stop leave no cell keeps its captions and
      // counts; one with neither is no table.
      if (!_keepBlockContainer(
        admitted,
        hasContent:
            frozenCaptions.isNotEmpty ||
            omittedRowCount > 0 ||
            omittedColumnCount > 0,
      )) {
        return null;
      }
      return _resolveHtml
          ? createHtmlTableNode(
              blockId: _nextNestedBlockId(idPrefix),
              alignments: const <TableAlignment>[],
              headers: emptyFrozenTableCellList,
              rows: emptyFrozenTableRowList,
              captions: frozenCaptions,
              span: _spanForElement(tableElem),
              rowScopes: rowScopes,
              omittedRowCount: omittedRowCount,
              omittedColumnCount: omittedColumnCount,
              holdsBlocks: captionsHoldBlocks,
            )
          : createFrozenTableNode(
              blockId: _nextNestedBlockId(idPrefix),
              alignments: const <TableAlignment>[],
              headers: emptyFrozenTableCellList,
              rows: emptyFrozenTableRowList,
              captions: frozenCaptions,
              span: _spanForElement(tableElem),
              omittedRowCount: omittedRowCount,
              omittedColumnCount: omittedColumnCount,
              holdsBlocks: captionsHoldBlocks,
            );
    }
    if (!_keepBlockContainer(admitted, hasContent: true)) {
      return null;
    }

    final bool promoteFirstRowToHeaders;
    if (theadRowCount > 0) {
      promoteFirstRowToHeaders = true;
    } else if (grid.rows.isNotEmpty) {
      final List<HtmlTablePlacedCell<_TableCellEntry>> firstRow =
          grid.rows.first;
      promoteFirstRowToHeaders =
          firstRow.isNotEmpty &&
          firstRow.every(
            (HtmlTablePlacedCell<_TableCellEntry> p) =>
                p.cell.isTh && p.rowspan == 1,
          );
    } else {
      promoteFirstRowToHeaders = false;
    }

    bool hasRowSpans = false;
    bool holdsBlocks = captionsHoldBlocks;
    // [rowIndex] is the row's index in the grid; a rowspan reaches no
    // further than the kept rows.
    List<TableCellNode> materializeRow(
      List<HtmlTablePlacedCell<_TableCellEntry>> placedRow, {
      required int rowIndex,
      required bool boldTh,
      required bool forceHeaderFlag,
      required bool clampRowspanToOne,
    }) {
      final List<TableCellNode> rowCells = List<TableCellNode>.filled(
        maxCols,
        _emptyFrozenTableCell,
      );
      final int rowsLeft = keptRowCount - rowIndex;
      for (final HtmlTablePlacedCell<_TableCellEntry> p in placedRow) {
        final _ParsedCell? cell = p.cell.converted;
        if (cell == null) {
          // A cell after the stop.
          continue;
        }
        final bool isHeaderCell = forceHeaderFlag || cell.isTh;
        final int effectiveRowspan = clampRowspanToOne
            ? 1
            : (p.rowspan < rowsLeft ? p.rowspan : rowsLeft);
        if (effectiveRowspan > 1) {
          hasRowSpans = true;
        }
        final List<MarkdownInlineNode> children =
            (boldTh && isHeaderCell && cell.children.isNotEmpty)
            ? _freezeInlines(<MarkdownInlineNode>[
                createFrozenStrongNode(
                  children: cell.children,
                  delimiter: '**',
                  span: cell.span,
                ),
              ])
            : cell.children;
        if (cell.blocks.isNotEmpty || cell.direction != HtmlDirection.none) {
          final List<MarkdownBlockNode> cellBlocks;
          if (cell.blocks.isEmpty) {
            cellBlocks = cell.blocks;
          } else {
            holdsBlocks = true;
            cellBlocks = (boldTh && isHeaderCell)
                ? _boldBlockCellBlocks(cell.blocks, cell.span)
                : cell.blocks;
          }
          rowCells[p.col] = createHtmlTableCellNode(
            children: children,
            blocks: cellBlocks,
            alignment: cell.alignment,
            span: cell.span,
            direction: cell.direction,
            colspan: p.colspan,
            rowspan: effectiveRowspan,
            isHtmlHeaderCell: isHeaderCell,
          );
        } else {
          rowCells[p.col] = createFrozenTableCellNode(
            children: children,
            alignment: cell.alignment,
            span: cell.span,
            colspan: p.colspan,
            rowspan: effectiveRowspan,
            isHtmlHeaderCell: isHeaderCell,
          );
        }
      }
      return _freezeCells(rowCells);
    }

    final List<TableCellNode> finalHeaders = promoteFirstRowToHeaders
        ? materializeRow(
            grid.rows.first,
            rowIndex: 0,
            boldTh: false,
            forceHeaderFlag: theadRowCount > 0,
            clampRowspanToOne: true,
          )
        : emptyFrozenTableCellList;

    final int bodyStartRow = promoteFirstRowToHeaders ? 1 : 0;
    final List<List<TableCellNode>> finalRows =
        _freezeRows(<List<TableCellNode>>[
          for (int r = bodyStartRow; r < keptRowCount; r++)
            materializeRow(
              grid.rows[r],
              rowIndex: r,
              boldTh: true,
              forceHeaderFlag: r < theadRowCount,
              clampRowspanToOne: false,
            ),
        ]);

    // An `align` belongs to the cell that carries it: an HTML table has no
    // delimiter row to align a whole column.
    final List<TableAlignment> alignments = freezeFreshList<TableAlignment>(
      List<TableAlignment>.filled(maxCols, TableAlignment.none),
    );

    if (_resolveHtml) {
      return createHtmlTableNode(
        blockId: _nextNestedBlockId(idPrefix),
        alignments: alignments,
        headers: finalHeaders,
        rows: finalRows,
        captions: frozenCaptions,
        span: _spanForElement(tableElem),
        rowScopes: rowScopes,
        omittedRowCount: omittedRowCount,
        omittedColumnCount: omittedColumnCount,
        hasRowSpans: hasRowSpans,
        holdsBlocks: holdsBlocks,
      );
    }
    return createFrozenTableNode(
      blockId: _nextNestedBlockId(idPrefix),
      alignments: alignments,
      headers: finalHeaders,
      rows: finalRows,
      captions: frozenCaptions,
      span: _spanForElement(tableElem),
      omittedRowCount: omittedRowCount,
      omittedColumnCount: omittedColumnCount,
      hasRowSpans: hasRowSpans,
      holdsBlocks: holdsBlocks,
    );
  }

  /// The row direction scopes of a table whose row groups are [groups], in
  /// grid order, and whose first [keptRows] grid rows are kept: one
  /// `(firstRow, rowCount, direction)` triple per group with a direction,
  /// then one per row of it with a direction, in grid row indices (the
  /// header row, when there is one, is row `0`), each clamped to the kept
  /// rows; `null` when none is left.
  static Int32List? _tableRowScopes(
    List<_ParsedRowGroup> groups,
    int keptRows,
  ) {
    List<int>? scopes;
    int first = 0;
    for (final _ParsedRowGroup group in groups) {
      final List<_ParsedRow> rows = group.rows;
      if (group.direction != HtmlDirection.none) {
        (scopes ??= <int>[]).addAll(<int>[
          first,
          rows.length,
          group.direction.index,
        ]);
      }
      for (int r = 0; r < rows.length; r++) {
        final HtmlDirection direction = rows[r].direction;
        if (direction != HtmlDirection.none) {
          (scopes ??= <int>[]).addAll(<int>[first + r, 1, direction.index]);
        }
      }
      first += rows.length;
    }
    return _keptScopes(scopes, keptRows);
  }

  List<MarkdownInlineNode> _buildNormalizedInlineCell(List<HtmlNode> nodes) {
    final List<MarkdownInlineNode> raw = <MarkdownInlineNode>[];
    final bool skipLinks =
        _hasActiveLinkWrapper() || _hasActiveSkipTagWrapper();
    final bool skipMath = _hasActiveSkipTagWrapper();
    final bool skipEmoji = _hasActiveEmojiSkipWrapper();
    _appendCellInlines(
      _coalesceHtmlTextNodes(nodes),
      out: raw,
      activeLink: null,
      skipAutolinks: skipLinks,
      skipMath: skipMath,
      skipEmoji: skipEmoji,
    );
    return _applyActiveWrappers(_normalizeHtmlInlines(raw));
  }

  void _appendCellInlines(
    List<HtmlNode> nodes, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    bool skipAutolinks = false,
    bool skipMath = false,
    bool skipEmoji = false,
  }) {
    for (int i = 0; i < nodes.length; i++) {
      if (_stopped) {
        break;
      }
      final HtmlNode node = nodes[i];
      switch (node) {
        case _HtmlSkippedTag():
          _appendSkippedWordBoundary(node, out);
          continue;
        case HtmlText():
          _appendInlineNode(
            node,
            out: out,
            activeLink: activeLink,
            skipAutolinks: skipAutolinks,
            skipMath: skipMath,
            skipEmoji: skipEmoji,
          );
          continue;
        case HtmlElement():
          break;
      }
      final bool wholeBlock = _wholeMarkdownBlockOf(node) != null;
      if (!wholeBlock && _nameOf(node) == 'pre') {
        final String text = _extractVerbatimPreText(
          node,
          writtenIn: _resolveHtml ? null : literal,
        );
        if (text.isNotEmpty && _admitInline()) {
          final SourceSpan preSpan = _spanForElement(node);
          final CodeSpanNode code = CodeSpanNode(text, span: preSpan);
          out.add(
            activeLink == null
                ? code
                : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                    code,
                  ], span: preSpan),
          );
        }
      } else if (!wholeBlock && _nameOf(node) == 'table') {
        // Flatten nested tables inside a cell for the inline projection.
        final List<MarkdownInlineNode> nested = _flattenTableInlines(
          node,
          activeLink: activeLink,
          skipAutolinks: skipAutolinks,
          skipMath: skipMath,
          skipEmoji: skipEmoji,
        );
        if (nested.isNotEmpty) {
          if (out.isNotEmpty && out.last is! InlineBreakNode) {
            final SourceSpan brSpan = _spanForElement(node);
            out.add(
              brSpan == SourceSpan.zero
                  ? const InlineBreakNode()
                  : InlineBreakNode(span: brSpan),
            );
          }
          out.addAll(nested);
        }
      } else if (_isBlockElement(node) && _nameOf(node) != 'a') {
        final SourceSpan blockSpan = _spanForElement(node);
        if (out.isNotEmpty && out.last is! InlineBreakNode) {
          out.add(
            blockSpan == SourceSpan.zero
                ? const InlineBreakNode()
                : InlineBreakNode(span: blockSpan),
          );
        }
        if (wholeBlock) {
          _appendInlineNode(node, out: out, activeLink: activeLink);
        } else {
          _appendCellInlines(
            _coalesceHtmlTextNodes(node.children),
            out: out,
            activeLink: activeLink,
            skipAutolinks: skipAutolinks,
            skipMath: skipMath,
            skipEmoji: skipEmoji,
          );
        }
        if (i + 1 < nodes.length &&
            !_stopped &&
            out.isNotEmpty &&
            out.last is! InlineBreakNode) {
          out.add(
            blockSpan == SourceSpan.zero
                ? const InlineBreakNode()
                : InlineBreakNode(span: blockSpan),
          );
        }
      } else {
        _appendInlineNode(
          node,
          out: out,
          activeLink: activeLink,
          skipAutolinks: skipAutolinks,
          skipMath: skipMath,
          skipEmoji: skipEmoji,
        );
      }
    }
  }

  List<MarkdownInlineNode> _flattenTableInlines(
    HtmlElement tableElem, {
    required _HtmlLinkContext? activeLink,
    bool skipAutolinks = false,
    bool skipMath = false,
    bool skipEmoji = false,
  }) {
    if (_stopped) {
      return emptyFrozenInlineList;
    }
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];

    void walk(List<HtmlNode> nodes, {required bool localSkipEmoji}) {
      final List<HtmlNode> coalesced = _coalesceHtmlTextNodes(nodes);
      for (final HtmlNode n in coalesced) {
        if (_stopped) {
          return;
        }
        switch (n) {
          case _HtmlSkippedTag():
            _appendSkippedWordBoundary(n, out);
            continue;
          case HtmlText():
            _appendInlineNode(
              n,
              out: out,
              activeLink: activeLink,
              skipAutolinks: skipAutolinks,
              skipMath: skipMath,
              skipEmoji: localSkipEmoji,
            );
            continue;
          case HtmlElement():
            break;
        }
        final String childTag = _nameOf(n);
        final bool nextSkipEmoji =
            localSkipEmoji ||
            isEmojiSkipHtmlTag(childTag) ||
            childTag == 'svg' ||
            childTag == 'math' ||
            n.namespace != HtmlNamespace.html;
        if (childTag == 'td' || childTag == 'th') {
          if (out.isNotEmpty && out.last is! InlineBreakNode) {
            final SourceSpan sepSpan = _spanForElement(n);
            out.add(
              sepSpan == SourceSpan.zero
                  ? const TextNode(' ')
                  : TextNode(' ', span: sepSpan),
            );
          }
          walk(n.children, localSkipEmoji: nextSkipEmoji);
        } else if (childTag == 'tr') {
          if (out.isNotEmpty && out.last is! InlineBreakNode) {
            final SourceSpan rowSpan = _spanForElement(n);
            out.add(
              rowSpan == SourceSpan.zero
                  ? const InlineBreakNode()
                  : InlineBreakNode(span: rowSpan),
            );
          }
          walk(n.children, localSkipEmoji: nextSkipEmoji);
        } else {
          walk(n.children, localSkipEmoji: nextSkipEmoji);
        }
      }
    }

    walk(tableElem.children, localSkipEmoji: skipEmoji);
    return out;
  }

  List<MarkdownInlineNode> _buildNormalizedInlinesUnwrapped(
    List<HtmlNode> nodes,
  ) {
    final List<MarkdownInlineNode> raw = <MarkdownInlineNode>[];
    final bool skipAutolinks =
        _hasActiveLinkWrapper() || _hasActiveSkipTagWrapper();
    final bool skipMath = _hasActiveSkipTagWrapper();
    final bool skipEmoji = _hasActiveEmojiSkipWrapper();
    final List<HtmlNode> coalesced = _coalesceHtmlTextNodes(nodes);
    for (final HtmlNode node in coalesced) {
      if (_stopped) {
        break;
      }
      _appendInlineNode(
        node,
        out: raw,
        activeLink: null,
        skipAutolinks: skipAutolinks,
        skipMath: skipMath,
        skipEmoji: skipEmoji,
      );
    }
    return _normalizeHtmlInlines(raw);
  }

  List<MarkdownInlineNode> _buildNormalizedInlines(List<HtmlNode> nodes) =>
      _applyActiveWrappers(_buildNormalizedInlinesUnwrapped(nodes));

  /// Whether [nodes], read under `resolveHtml`, hold content a paragraph or
  /// heading keeps: they draw a line box, hold an anchor target, or hold a
  /// floated image or picture, which draws no line box of its own and is
  /// drawn beside the lines around it.
  bool _inlinesHoldContent(List<MarkdownInlineNode> nodes) =>
      inlinesDrawLine(
        nodes,
        resolveHtml: true,
        softBreakAsHardBreak: options.softBreakAsHardBreak,
      ) ||
      _inlinesHaveAnchorOrFloat(nodes);

  /// Whether [nodes] hold an anchor target or an out-of-flow floated image or
  /// picture under `resolveHtml`, at any inline depth.
  bool _inlinesHaveAnchorOrFloat(List<MarkdownInlineNode> nodes) {
    for (int i = 0; i < nodes.length; i++) {
      final MarkdownInlineNode n = nodes[i];
      switch (n) {
        case AnchorInlineNode():
          return true;
        case LinkNode():
          if (rawLinkAnchorId(n) != null ||
              rawLinkAnchorName(n) != null ||
              _inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case EmphasisNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case StrongNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case StrikethroughNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case HighlightNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case SubscriptNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case SuperscriptNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case KbdInlineNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case AbbrInlineNode():
          if (_inlinesHaveAnchorOrFloat(n.children)) {
            return true;
          }
        case ImageNode():
        case PictureInlineNode():
          if (classify(n, resolveHtml: true) == InlineStepClass.outOfFlow) {
            return true;
          }
        case TextNode():
        case CodeSpanNode():
        case SoftBreakNode():
        case HardBreakNode():
        case InlineBreakNode():
        case RawHtmlInlineNode():
        case MathInlineNode():
        case FootnoteRefNode():
          break;
      }
    }
    return false;
  }

  /// [nodes] inside the active wrappers, innermost first. A wrapper takes
  /// its inline slots once [nodes] are built, so one the inline budget
  /// refuses leaves [nodes] inside the wrappers within it.
  List<MarkdownInlineNode> _applyActiveWrappers(
    List<MarkdownInlineNode> nodes,
  ) {
    if (_activeWrappers.isEmpty || nodes.isEmpty) {
      return _freezeInlines(nodes);
    }
    List<MarkdownInlineNode> current = _freezeInlines(nodes);
    for (int i = _activeWrappers.length - 1; i >= 0; i--) {
      final HtmlWrapperEntry entry = _activeWrappers[i];
      if (current.isEmpty) {
        return emptyFrozenInlineList;
      }
      final SourceSpan span = _unionInlineListSpan(current);
      switch (entry.kind) {
        case HtmlWrapperKind.bold:
          if (!_admitInline()) {
            return current;
          }
          current = _freezeInlines(<MarkdownInlineNode>[
            createFrozenStrongNode(
              children: current,
              delimiter: '**',
              span: span,
            ),
          ]);
        case HtmlWrapperKind.italic:
          if (!_admitInline()) {
            return current;
          }
          current = _freezeInlines(<MarkdownInlineNode>[
            createFrozenEmphasisNode(
              children: current,
              delimiter: '*',
              span: span,
            ),
          ]);
        case HtmlWrapperKind.strikethrough:
          if (!_admitInline()) {
            return current;
          }
          current = _freezeInlines(<MarkdownInlineNode>[
            createFrozenStrikethroughNode(children: current, span: span),
          ]);
        case HtmlWrapperKind.underline:
          if (!_admitInline(2)) {
            return current;
          }
          current = _freezeInlines(<MarkdownInlineNode>[
            RawHtmlInlineNode('<${entry.tagName}>', span: span),
            ...current,
            RawHtmlInlineNode('</${entry.tagName}>', span: span),
          ]);
        case HtmlWrapperKind.kbd:
          if (!_admitInline()) {
            return current;
          }
          current = _freezeInlines(<MarkdownInlineNode>[
            createFrozenKbdInlineNode(children: current, span: span),
          ]);
        case HtmlWrapperKind.link:
          final String? dest = entry.destination;
          if (dest != null || entry.isBlocked) {
            current = _applyActiveLink(
              current,
              _HtmlLinkContext(
                destination: dest ?? '',
                title: entry.title,
                isBlocked: entry.isBlocked,
                anchorId: entry.anchorId,
                anchorName: entry.anchorName,
              ),
            );
          }
        case HtmlWrapperKind.span:
        case HtmlWrapperKind.font:
          break;
        case HtmlWrapperKind.other:
          switch (entry.tagName) {
            case 'mark':
              if (!_admitInline()) {
                return current;
              }
              current = _freezeInlines(<MarkdownInlineNode>[
                createFrozenHighlightNode(children: current, span: span),
              ]);
            case 'sub':
              if (!_admitInline()) {
                return current;
              }
              current = _freezeInlines(<MarkdownInlineNode>[
                createFrozenSubscriptNode(children: current, span: span),
              ]);
            case 'sup':
              if (!_admitInline()) {
                return current;
              }
              current = _freezeInlines(<MarkdownInlineNode>[
                createFrozenSuperscriptNode(children: current, span: span),
              ]);
            case 'abbr':
              if (entry.title != null && entry.title!.isNotEmpty) {
                if (!_admitInline()) {
                  return current;
                }
                current = _freezeInlines(<MarkdownInlineNode>[
                  createFrozenAbbrInlineNode(
                    title: entry.title!,
                    children: current,
                    span: span,
                  ),
                ]);
              }
            case 'small':
            case 'q':
            case 'samp':
            case 'var':
            case 'code':
            case 'tt':
              if (!_admitInline(2)) {
                return current;
              }
              current = _freezeInlines(<MarkdownInlineNode>[
                RawHtmlInlineNode('<${entry.tagName}>', span: span),
                ...current,
                RawHtmlInlineNode('</${entry.tagName}>', span: span),
              ]);
            default:
              break;
          }
      }
    }
    return current;
  }

  List<MarkdownInlineNode> _applyActiveLink(
    List<MarkdownInlineNode> nodes,
    _HtmlLinkContext? activeLink,
  ) {
    if (activeLink == null || nodes.isEmpty) {
      return _freezeInlines(nodes);
    }
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
    final List<MarkdownInlineNode> run = <MarkdownInlineNode>[];

    void flushRun() {
      if (run.isEmpty) {
        return;
      }
      if (!_admitInline()) {
        // The budget refused the link: its content stays, unlinked.
        out.addAll(run);
        run.clear();
        return;
      }
      out.add(
        _buildHtmlLinkNode(
          activeLink,
          List<MarkdownInlineNode>.of(run),
          span: _unionInlineListSpan(run),
        ),
      );
      run.clear();
    }

    for (final MarkdownInlineNode node in nodes) {
      if (node is LinkNode || node is AnchorInlineNode) {
        flushRun();
        out.add(node);
      } else {
        run.add(node);
      }
    }
    flushRun();
    return _freezeInlines(out);
  }

  void _emitAutolinkedTextRange(
    HtmlText node,
    int rangeStart,
    int rangeEnd,
    List<TextAutolinkMatch> links, {
    required ({List<int>? entityEdits, bool exactWrittenMatch}) mapInfo,
    required List<MarkdownInlineNode> out,
    required bool scanEmoji,
  }) {
    final String text = node.text;
    int cursor = rangeStart;
    for (final TextAutolinkMatch link in links) {
      final int linkStart = rangeStart + link.start;
      final int linkEnd = rangeStart + link.end;
      if (linkStart > cursor) {
        final String piece = text.substring(cursor, linkStart);
        if (!_admitText(
          piece,
          isWhiteSpace: _isCollapsibleWhitespaceSlice(
            piece,
            mapInfo.entityEdits,
          ),
        )) {
          return;
        }
        final TextNode sliceNode = _buildTextSliceNode(
          piece,
          node,
          cursor,
          linkStart,
          mapInfo.entityEdits,
          mapInfo.exactWrittenMatch,
        );
        if (scanEmoji) {
          _markRawEmojiCandidate(sliceNode, piece);
        }
        out.add(sliceNode);
      }
      final SourceSpan linkSpan = _mapTextSlice(
        node,
        linkStart,
        linkEnd,
        mapInfo.entityEdits,
        mapInfo.exactWrittenMatch,
      ).span;
      if (!_admitInline()) {
        return;
      }
      out.add(
        createFrozenLinkNode(
          destination: link.href,
          title: null,
          children: _freezeInlines(<MarkdownInlineNode>[
            TextNode(link.label, span: linkSpan),
          ]),
          isAutolink: true,
          anchorId: null,
          anchorName: null,
          span: linkSpan,
        ),
      );
      cursor = linkEnd;
    }
    if (cursor >= rangeEnd) {
      return;
    }
    final String tail = text.substring(cursor, rangeEnd);
    if (_admitText(
      tail,
      isWhiteSpace: _isCollapsibleWhitespaceSlice(tail, mapInfo.entityEdits),
    )) {
      final TextNode tailNode = _buildTextSliceNode(
        tail,
        node,
        cursor,
        rangeEnd,
        mapInfo.entityEdits,
        mapInfo.exactWrittenMatch,
      );
      if (scanEmoji) {
        _markRawEmojiCandidate(tailNode, tail);
      }
      out.add(tailNode);
    }
  }

  void _appendTextSubrange(
    HtmlText node,
    int rangeStart,
    int rangeEnd, {
    required ({List<int>? entityEdits, bool exactWrittenMatch}) mapInfo,
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    required bool scanAutolinks,
    required bool scanEmoji,
  }) {
    if (rangeEnd <= rangeStart || _stopped) {
      return;
    }
    final String sub = node.text.substring(rangeStart, rangeEnd);
    if (scanAutolinks) {
      final List<TextAutolinkMatch> links = findGithubRawHtmlTextAutolinks(
        sub,
        sanitizeUrls: sanitizeUrls,
        urlPolicy: urlPolicy,
      );
      if (links.isNotEmpty) {
        _emitAutolinkedTextRange(
          node,
          rangeStart,
          rangeEnd,
          links,
          mapInfo: mapInfo,
          out: out,
          scanEmoji: scanEmoji,
        );
        return;
      }
    }
    if (!_admitText(
      sub,
      isWhiteSpace: _isCollapsibleWhitespaceSlice(sub, mapInfo.entityEdits),
    )) {
      return;
    }
    final TextNode sliceNode = _buildTextSliceNode(
      sub,
      node,
      rangeStart,
      rangeEnd,
      mapInfo.entityEdits,
      mapInfo.exactWrittenMatch,
    );
    if (scanEmoji) {
      _markRawEmojiCandidate(sliceNode, sub);
    }
    out.add(
      activeLink == null
          ? sliceNode
          : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
              sliceNode,
            ], span: sliceNode.span),
    );
  }

  /// Adds what [block], a Markdown block in a place that holds inline content
  /// only, says there: the inline nodes of a paragraph or a heading, and the
  /// text of any other block. The line end between two blocks is a text of
  /// the tree, so it stands between them here.
  void _appendBlockInlines(
    MarkdownBlockNode block,
    List<MarkdownInlineNode> out,
  ) {
    final List<MarkdownInlineNode> nodes = switch (block) {
      ParagraphNode() => block.children,
      HeadingNode() => block.children,
      _ => <MarkdownInlineNode>[
        TextNode(block.toPlainText(), span: block.span),
      ],
    };
    for (final MarkdownInlineNode node in nodes) {
      final bool admitted = node is TextNode
          ? _admitText(node.text)
          : _admitInline();
      if (!admitted) {
        return;
      }
      out.add(node);
    }
  }

  void _appendInlineNode(
    HtmlNode node, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    bool skipAutolinks = false,
    bool skipMath = false,
    bool skipEmoji = false,
  }) {
    if (_stopped) {
      return;
    }
    _countHtmlConversionStep();
    switch (node) {
      case _HtmlSkippedTag():
        _appendSkippedWordBoundary(node, out);
        return;
      case HtmlElement():
        break;
      case HtmlText():
        // In a run of the document stream, text from raw HTML takes the
        // raw-HTML text passes as an HTML block's text does.
        if (openBlockSpan != null && !(_fold && node._mdOrigin == null)) {
          final Object? mdOrigin = node._mdOrigin;
          if (mdOrigin is TextNode) {
            if (!_admitText(mdOrigin.text)) {
              return;
            }
            out.add(
              activeLink == null
                  ? mdOrigin
                  : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                      mdOrigin,
                    ], span: mdOrigin.span),
            );
            return;
          }
          if (mdOrigin is List<TextNode>) {
            for (int i = 0; i < mdOrigin.length; i++) {
              final TextNode t = mdOrigin[i];
              if (!_admitText(t.text)) {
                break;
              }
              out.add(
                activeLink == null
                    ? t
                    : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                        t,
                      ], span: t.span),
              );
            }
            return;
          }
          final String text = node.text;
          if (text.isEmpty || !_admitText(text)) {
            return;
          }
          final SourceSpan textSpan = _spanForTextNode(node);
          final TextNode textNode = TextNode(text, span: textSpan);
          out.add(
            activeLink == null
                ? textNode
                : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                    textNode,
                  ], span: textSpan),
          );
          return;
        }
        final String text = node.text;
        if (text.isEmpty) {
          return;
        }
        final bool canMath = _canScanRawHtmlDollarMath(skipMath: skipMath);
        final bool canAutolink =
            _resolveHtml &&
            options.gfmAutolinks &&
            githubSurfaceFacts(options.githubSurface).autolinksRawHtmlText &&
            activeLink == null &&
            !skipAutolinks &&
            !_hasActiveLinkWrapper() &&
            !_hasActiveSkipTagWrapper();
        final bool canEmoji = _resolveHtml && options.emoji && !skipEmoji;
        if (canMath) {
          final List<GithubDollarMathMatch> mathMatches =
              findGithubRawHtmlDollarMath(text);
          if (mathMatches.isNotEmpty) {
            final ({List<int>? entityEdits, bool exactWrittenMatch}) mapInfo =
                _computeTextEntityMap(node);
            int cursor = 0;
            for (final GithubDollarMathMatch m in mathMatches) {
              if (m.start > cursor) {
                _appendTextSubrange(
                  node,
                  cursor,
                  m.start,
                  mapInfo: mapInfo,
                  out: out,
                  activeLink: activeLink,
                  scanAutolinks: canAutolink,
                  scanEmoji: canEmoji,
                );
              }
              if (!_admitInline()) {
                return;
              }
              final SourceSpan mathSpan = _mapTextSlice(
                node,
                m.start,
                m.end,
                mapInfo.entityEdits,
                mapInfo.exactWrittenMatch,
              ).span;
              final MathInlineNode mathNode = MathInlineNode(
                text.substring(m.latexStart, m.latexEnd),
                span: mathSpan,
              );
              out.add(
                activeLink == null
                    ? mathNode
                    : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                        mathNode,
                      ], span: mathSpan),
              );
              cursor = m.end;
            }
            if (cursor < text.length) {
              _appendTextSubrange(
                node,
                cursor,
                text.length,
                mapInfo: mapInfo,
                out: out,
                activeLink: activeLink,
                scanAutolinks: canAutolink,
                scanEmoji: canEmoji,
              );
            }
            return;
          }
        }
        if (canAutolink) {
          final List<TextAutolinkMatch> links = findGithubRawHtmlTextAutolinks(
            text,
            sanitizeUrls: sanitizeUrls,
            urlPolicy: urlPolicy,
          );
          if (links.isNotEmpty) {
            final ({List<int>? entityEdits, bool exactWrittenMatch}) mapInfo =
                _computeTextEntityMap(node);
            _emitAutolinkedTextRange(
              node,
              0,
              text.length,
              links,
              mapInfo: mapInfo,
              out: out,
              scanEmoji: canEmoji,
            );
            return;
          }
        }
        if (!_admitText(
          text,
          isWhiteSpace: _isCollapsibleWhitespaceText(node),
        )) {
          return;
        }
        final TextNode textNode = _buildTextNode(
          text,
          node.literalStart,
          node.literalEnd,
          node.startLineDelta,
          node.endLineDelta,
        );
        if (canEmoji) {
          _markRawEmojiCandidate(textNode, text);
        }
        out.add(
          activeLink == null
              ? textNode
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                  textNode,
                ], span: textNode.span),
        );
        return;
    }
    final MarkdownBlockNode? block = _wholeMarkdownBlockOf(node);
    if (block != null) {
      _appendBlockInlines(block, out);
      return;
    }
    if (openBlockSpan != null && node._mdOrigin != null) {
      final MarkdownInlineNode mdOrigin = node._mdOrigin!;
      if (node._isMdAtom) {
        if (!_admitInline()) {
          return;
        }
        out.add(
          activeLink == null
              ? mdOrigin
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                  mdOrigin,
                ], span: mdOrigin.span),
        );
        return;
      }
      // A Markdown container the element maps back to takes its slot
      // before its first child.
      final bool rebuilds = switch (mdOrigin) {
        StrongNode() ||
        EmphasisNode() ||
        StrikethroughNode() ||
        HighlightNode() ||
        SubscriptNode() ||
        SuperscriptNode() ||
        LinkNode() => true,
        _ => false,
      };
      final int? container = rebuilds ? _openContainer(1) : null;
      final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
      final _HtmlLinkContext? childLink = mdOrigin is LinkNode
          ? null
          : activeLink;
      for (final HtmlNode child in node.children) {
        if (_stopped) {
          break;
        }
        _appendInlineNode(
          child,
          out: inner,
          activeLink: childLink,
          skipAutolinks: true,
          skipMath: true,
          skipEmoji: true,
        );
      }
      if (container == null) {
        out.addAll(inner);
        return;
      }
      // An element with no start tag of its own (one the tree builder
      // reopened) and no content is no node.
      if (!_keepInlineContainer(
        _closeContainer(container),
        1,
        hasContent: inner.isNotEmpty,
        keptEmpty: node.literalStart != node._startTagEnd,
      )) {
        return;
      }
      final List<MarkdownInlineNode> frozen = inner.isEmpty
          ? emptyFrozenInlineList
          : _freezeInlines(inner);
      final MarkdownInlineNode rebuilt = switch (mdOrigin) {
        StrongNode() => createFrozenStrongNode(
          children: frozen,
          delimiter: mdOrigin.delimiter,
          span: mdOrigin.span,
        ),
        EmphasisNode() => createFrozenEmphasisNode(
          children: frozen,
          delimiter: mdOrigin.delimiter,
          span: mdOrigin.span,
        ),
        StrikethroughNode() => createFrozenStrikethroughNode(
          children: frozen,
          span: mdOrigin.span,
        ),
        HighlightNode() => createFrozenHighlightNode(
          children: frozen,
          span: mdOrigin.span,
        ),
        SubscriptNode() => createFrozenSubscriptNode(
          children: frozen,
          span: mdOrigin.span,
        ),
        SuperscriptNode() => createFrozenSuperscriptNode(
          children: frozen,
          span: mdOrigin.span,
        ),
        LinkNode() => _rebuildOpenBlockLinkNode(mdOrigin, frozen),
        _ => throw StateError('no rebuild for ${mdOrigin.runtimeType}'),
      };
      out.add(
        activeLink == null || rebuilt is LinkNode
            ? rebuilt
            : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                rebuilt,
              ], span: rebuilt.span),
      );
      return;
    }
    final String tag = _nameOf(node);
    if (_resolveHtml && tag != 'a') {
      _appendElementIdAnchor(node, out);
      if (_stopped) {
        return;
      }
    }

    if (tag == 'br') {
      if (!_admitInline()) {
        return;
      }
      final SourceSpan brSpan = _spanForElement(node);
      out.add(
        brSpan == SourceSpan.zero
            ? const InlineBreakNode()
            : InlineBreakNode(span: brSpan),
      );
      return;
    }

    if (tag == 'img') {
      final SourceSpan imgSpan = _spanForElement(node);
      final ImageNode? img = _parseImageElement(
        node.attr,
        resolveHtml: _resolveHtml,
        sanitizeUrls: sanitizeUrls,
        imageUrlPolicy: _imageUrlPolicy,
        span: imgSpan,
      );
      if (img != null && _admitInline()) {
        out.add(
          activeLink == null
              ? img
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                  img,
                ], span: imgSpan),
        );
      }
      return;
    }

    if (tag == 'picture') {
      final SourceSpan picSpan = _spanForElement(node);
      final MarkdownInlineNode? pic = _parsePictureElement(
        node,
        resolveHtml: _resolveHtml,
        sanitizeUrls: sanitizeUrls,
        imageUrlPolicy: _imageUrlPolicy,
        span: picSpan,
      );
      if (pic != null && _admitInline()) {
        out.add(
          activeLink == null
              ? pic
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                  pic,
                ], span: picSpan),
        );
      }
      return;
    }

    // The direction scope tokens around the node or nodes the element
    // becomes, which take two inline slots beside the element's own.
    final (RawHtmlInlineNode, RawHtmlInlineNode)? scope = _inlineScopeOf(
      node,
      tag,
    );
    final int scopeSlots = scope == null ? 0 : 2;

    if (tag == 'code' || (_resolveHtml && tag == 'tt')) {
      final SourceSpan codeSpan = _spanForElement(node);
      if (_containsOnlySimpleCodeChildren(node.children)) {
        if (!_admitInline(1 + scopeSlots)) {
          return;
        }
        final String codeText = _extractCodeLiteral(node.children);
        final CodeSpanNode span = CodeSpanNode(codeText, span: codeSpan);
        if (scope != null) {
          _emitScoped(
            scope,
            <MarkdownInlineNode>[span],
            out: out,
            activeLink: activeLink,
            span: codeSpan,
          );
          return;
        }
        out.add(
          activeLink == null
              ? span
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
                  span,
                ], span: codeSpan),
        );
      } else {
        // The raw tag pair takes its two slots before the first child.
        final int container = _openContainer(2 + scopeSlots);
        final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
        for (final HtmlNode child in _coalesceHtmlTextNodes(node.children)) {
          if (_stopped) {
            break;
          }
          _appendInlineNode(
            child,
            out: inner,
            activeLink: activeLink,
            skipAutolinks: true,
            skipMath: true,
            skipEmoji: true,
          );
        }
        if (_keepInlineContainer(
          _closeContainer(container),
          2 + scopeSlots,
          hasContent: inner.isNotEmpty,
        )) {
          final List<MarkdownInlineNode> pair = <MarkdownInlineNode>[
            RawHtmlInlineNode('<$tag>', span: codeSpan),
            ...inner,
            RawHtmlInlineNode('</$tag>', span: codeSpan),
          ];
          if (scope == null) {
            out.addAll(pair);
          } else {
            _emitScoped(
              scope,
              pair,
              out: out,
              activeLink: null,
              span: codeSpan,
            );
          }
        }
      }
      return;
    }

    if (tag == 'a') {
      final SourceSpan aSpan = _spanForElement(node);
      if (_resolveHtml) {
        final String? id = _extractCleanId(node);
        final String? name = _extractCleanName(node);
        final _HtmlLinkContext? ownLink = _extractLinkContext(
          node,
          anchorId: id,
          anchorName: name,
        );
        final bool namesAnchor = id != null || name != null;
        // The link or anchor the element becomes, which takes its slot
        // before the first child: a link the element names, an anchor
        // for its `id` or `name`, a blocked link, or the active link
        // around it. An element that names an anchor is kept with no
        // content.
        final bool ownsNode =
            ownLink != null || namesAnchor || activeLink != null;
        final int slots = (ownsNode ? 1 : 0) + scopeSlots;
        final int? container = slots == 0 ? null : _openContainer(slots);
        final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
        for (final HtmlNode child in _coalesceHtmlTextNodes(node.children)) {
          if (_stopped) {
            break;
          }
          _appendInlineNode(
            child,
            out: inner,
            activeLink: null,
            skipAutolinks: true,
            skipMath: true,
            skipEmoji: skipEmoji,
          );
        }
        if (container == null) {
          out.addAll(inner);
          return;
        }
        if (!_keepInlineContainer(
          _closeContainer(container),
          slots,
          hasContent: inner.isNotEmpty,
          keptEmpty: namesAnchor,
        )) {
          return;
        }
        final MarkdownInlineNode? built;
        if (!ownsNode) {
          built = null;
        } else if (ownLink != null && !ownLink.isBlocked) {
          built = _buildHtmlLinkNode(ownLink, inner, span: aSpan);
        } else if (namesAnchor) {
          built = createFrozenAnchorInlineNode(
            id: id ?? name!,
            name: name,
            children: _freezeInlines(inner),
            hasExplicitId: id != null,
            span: aSpan,
          );
        } else {
          built = _buildHtmlLinkNode(
            ownLink ?? activeLink!,
            inner,
            span: aSpan,
          );
        }
        final List<MarkdownInlineNode> nodes = built == null
            ? inner
            : <MarkdownInlineNode>[built];
        if (scope == null) {
          out.addAll(nodes);
        } else {
          _emitScoped(scope, nodes, out: out, activeLink: null, span: aSpan);
        }
        return;
      }
      _appendWrittenAnchor(node, out, aSpan);
      if (_stopped) {
        return;
      }
      final _HtmlLinkContext? linkCtx = _extractLinkContext(node) ?? activeLink;
      final int slots = (linkCtx == null ? 0 : 1) + scopeSlots;
      final int? container = slots == 0 ? null : _openContainer(slots);
      final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
      for (final HtmlNode child in node.children) {
        if (_stopped) {
          break;
        }
        _appendInlineNode(
          child,
          out: inner,
          activeLink: null,
          skipAutolinks: true,
          skipEmoji: skipEmoji,
        );
      }
      if (container == null) {
        out.addAll(inner);
        return;
      }
      if (_keepInlineContainer(
        _closeContainer(container),
        slots,
        hasContent: inner.isNotEmpty,
      )) {
        final List<MarkdownInlineNode> nodes = linkCtx == null
            ? inner
            : <MarkdownInlineNode>[
                _buildHtmlLinkNode(linkCtx, inner, span: aSpan),
              ];
        if (scope == null) {
          out.addAll(nodes);
        } else {
          _emitScoped(scope, nodes, out: out, activeLink: null, span: aSpan);
        }
      }
      return;
    }

    final bool childSkipAutolinks =
        skipAutolinks || githubAutolinkSkipTags.contains(tag);
    final bool childSkipMath =
        skipMath ||
        childSkipAutolinks ||
        tag == 'svg' ||
        tag == 'math' ||
        node.namespace != HtmlNamespace.html;
    final bool childSkipEmoji =
        skipEmoji ||
        isEmojiSkipHtmlTag(tag) ||
        tag == 'svg' ||
        tag == 'math' ||
        node.namespace != HtmlNamespace.html;
    final SourceSpan elemSpan = _spanForElement(node);
    final String abbrTitle = tag == 'abbr'
        ? (node.attr('title') ?? '').trim()
        : '';
    // Under resolveHtml the sanitizer has kept every element left in the
    // tree: every kept non-`a` inline element already emitted its `id`
    // anchor above, and a `center` met in inline content or a `video` the
    // comment view keeps is transparent, its content drawn as ordinary
    // content.
    final bool transparent =
        _resolveHtml && (tag == 'center' || tag == 'video');
    // The inline slots of the node the element becomes, taken before its
    // first child: one for a formatting node, two for an element written as
    // a raw tag pair, none for an element whose content stands alone.
    final int slots = transparent
        ? 0
        : switch (tag) {
            'kbd' ||
            'strong' ||
            'b' ||
            'em' ||
            'i' ||
            'cite' ||
            'dfn' ||
            'del' ||
            's' ||
            'strike' ||
            'mark' ||
            'sub' ||
            'sup' => 1,
            'u' || 'ins' || 'small' || 'q' || 'samp' || 'var' => 2,
            'abbr' => abbrTitle.isEmpty ? 0 : 1,
            _ => 0,
          };
    // With resolveHtml off, an element that becomes no node of its own
    // keeps its anchor before its content.
    if (!_resolveHtml && slots == 0 && tag != 'abbr') {
      _appendWrittenAnchor(node, out, elemSpan);
      if (_stopped) {
        return;
      }
    }
    final int total = slots + scopeSlots;
    final int? container = total == 0 ? null : _openContainer(total);
    final List<MarkdownInlineNode> children = <MarkdownInlineNode>[];
    for (final HtmlNode child in _coalesceHtmlTextNodes(node.children)) {
      if (_stopped) {
        break;
      }
      _appendInlineNode(
        child,
        out: children,
        activeLink: null,
        skipAutolinks: childSkipAutolinks,
        skipMath: childSkipMath,
        skipEmoji: childSkipEmoji,
      );
    }

    if (container == null) {
      // An `abbr` with no title passes its content on even when it holds
      // none; any other element with none adds nothing.
      if (tag == 'abbr' || children.isNotEmpty) {
        _wrapOrAddInlines(
          _freezeInlines(children),
          out: out,
          activeLink: activeLink,
          span: elemSpan,
        );
      }
      return;
    }
    if (slots == 0) {
      // Content that stands alone inside its scope, which is kept with no
      // content only as the raw tag pairs are.
      if (_keepInlineContainer(
        _closeContainer(container),
        scopeSlots,
        hasContent: children.isNotEmpty,
      )) {
        _emitScoped(
          scope!,
          children,
          out: out,
          activeLink: activeLink,
          span: elemSpan,
        );
      }
      return;
    }
    // A `kbd`, a titled `abbr` and a `q` are kept with no content.
    final bool keptEmpty = tag == 'kbd' || tag == 'abbr' || tag == 'q';
    if (!_keepInlineContainer(
      _closeContainer(container),
      total,
      hasContent: children.isNotEmpty,
      keptEmpty: keptEmpty,
    )) {
      // With resolveHtml off, an empty element keeps its anchor.
      if (!_resolveHtml && !keptEmpty) {
        _appendWrittenAnchor(node, out, elemSpan);
      }
      return;
    }
    final List<MarkdownInlineNode> frozen = _freezeInlines(children);
    final MarkdownInlineNode? converted = switch (tag) {
      'kbd' => createFrozenKbdInlineNode(children: frozen, span: elemSpan),
      'abbr' => createFrozenAbbrInlineNode(
        title: abbrTitle,
        children: frozen,
        span: elemSpan,
      ),
      'strong' || 'b' => createFrozenStrongNode(
        children: frozen,
        delimiter: '**',
        span: elemSpan,
      ),
      'em' || 'i' || 'cite' || 'dfn' => createFrozenEmphasisNode(
        children: frozen,
        delimiter: '*',
        span: elemSpan,
      ),
      'del' || 's' || 'strike' => createFrozenStrikethroughNode(
        children: frozen,
        span: elemSpan,
      ),
      'mark' => createFrozenHighlightNode(children: frozen, span: elemSpan),
      'sub' => createFrozenSubscriptNode(children: frozen, span: elemSpan),
      'sup' => createFrozenSuperscriptNode(children: frozen, span: elemSpan),
      // `u`, `ins`, `small`, `q`, `samp` and `var`, written as a raw tag
      // pair.
      _ => null,
    };
    if (scope != null) {
      _emitScoped(
        scope,
        converted == null
            ? <MarkdownInlineNode>[
                RawHtmlInlineNode('<$tag>', span: elemSpan),
                ...frozen,
                RawHtmlInlineNode('</$tag>', span: elemSpan),
              ]
            : <MarkdownInlineNode>[converted],
        out: out,
        activeLink: activeLink,
        span: elemSpan,
      );
    } else if (converted != null) {
      _wrapOrAddInline(converted, out: out, activeLink: activeLink);
    } else {
      _emitRawTagPair(
        open: '<$tag>',
        close: '</$tag>',
        children: frozen,
        out: out,
        activeLink: activeLink,
        span: elemSpan,
      );
    }
  }

  /// The direction scope tokens of the inline element [node], named [tag]
  /// ([_htmlDirectionScopeTokens]), or `null` when it is no scope.
  ///
  /// A `bdi` or `bdo` is a scope wherever the walk meets it, which is
  /// wherever it is kept: under `resolveHtml` the sanitizer removes it
  /// outside the engine tag set, and with `resolveHtml` off the tag set is
  /// not read. Any other element is a scope when its `dir` is valid and it
  /// is kept: under `resolveHtml` every element the walk meets is, and with
  /// `resolveHtml` off, an element the engine tag set keeps, which are the
  /// tags a paragraph keeps in that mode.
  ///
  /// The tokens take the element's lines, as every inline does, which an
  /// inline build replaces with its holder's ([_inlineLines]).
  (RawHtmlInlineNode, RawHtmlInlineNode)? _inlineScopeOf(
    HtmlElement node,
    String tag,
  ) {
    final HtmlDirection direction = _elemDirection(node);
    final String? ownOpenTag;
    if (_isOwnDirectionScope(tag)) {
      ownOpenTag = _resolveHtml
          ? _formatSanitizedOpenBlockTag(
              tag,
              node.attrs,
              options: options,
              controlFree: controlFree,
              omitId: true,
            )
          : direction == HtmlDirection.none
          ? '<$tag>'
          : '<$tag dir="${direction.name}">';
    } else if (direction == HtmlDirection.none ||
        (!_resolveHtml &&
            !isResolvedHtmlTagAllowed(tag, MarkdownHtmlTagSet.engine))) {
      return null;
    } else {
      ownOpenTag = null;
    }
    final int start = node.literalStart;
    final int startTagEnd = node._startTagEnd;
    final int end = node.literalEnd;
    final int endTagStart = node._endTagStart;
    final int startLine = node.startLineDelta;
    final int endLine = node.endLineDelta;
    return _htmlDirectionScopeTokens(
      tag,
      direction,
      openSpan: _spanForLiteralRange(start, startTagEnd, startLine, endLine),
      closeSpan: _spanForLiteralRange(
        endTagStart >= 0 ? endTagStart : end,
        end,
        startLine,
        endLine,
      ),
      ownOpenTag: ownOpenTag,
    );
  }

  /// Adds [nodes] inside the direction [scope] tokens to [out], all inside
  /// [activeLink] when there is one.
  void _emitScoped(
    (RawHtmlInlineNode, RawHtmlInlineNode) scope,
    List<MarkdownInlineNode> nodes, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    required SourceSpan span,
  }) {
    _wrapOrAddInlines(
      <MarkdownInlineNode>[scope.$1, ...nodes, scope.$2],
      out: out,
      activeLink: activeLink,
      span: span,
    );
  }

  /// The converter's one drawn-inline walker, reset before each inline list
  /// [_normalizeHtmlInlines] walks; the walk never reenters itself.
  DrawnInline? _drawnInline;

  /// [_decodedTextForWritten] while [_normalizeHtmlInlines] walks a list and
  /// the map holds an entry; `null` otherwise, so a list whose texts hold no
  /// character reference looks none of them up.
  Map<TextNode, String>? _drawnDecodedText;

  /// [_rawEmojiCandidates] while [_normalizeHtmlInlines] walks a list and the
  /// set holds an entry; `null` otherwise.
  Set<TextNode>? _drawnEmojiCandidates;

  /// Normalizes white space, drops empty inline nodes and containers, and
  /// coalesces adjacent text nodes across one block inline list in a single
  /// forward pass driven by [DrawnInline] and [RawTagScope].
  ///
  /// Returns [raw] itself when the pass changes none of its nodes.
  List<MarkdownInlineNode> _normalizeHtmlInlines(List<MarkdownInlineNode> raw) {
    if (raw.isEmpty) {
      _rawEmojiCandidates?.clear();
      return emptyFrozenInlineList;
    }
    final DrawnInline walker = _drawnInline ??= _createDrawnInline();
    walker.reset();
    final Map<TextNode, String>? decoded = _decodedTextForWritten;
    _drawnDecodedText = decoded == null || decoded.isEmpty ? null : decoded;
    final Set<TextNode>? emojiCandidates = _rawEmojiCandidates;
    _drawnEmojiCandidates = emojiCandidates == null || emojiCandidates.isEmpty
        ? null
        : emojiCandidates;
    final List<MarkdownInlineNode>? out;
    if (_hasActiveCodePreserveWrapper()) {
      walker.enterList(const <MarkdownInlineNode>[], 0, 0, parentIndex: null);
      walker.pushRawTag(
        const RawInlineDirective(RawInlineDirectiveKind.openCode),
      );
      out = _normalizeInlineRange(walker, raw, 0, raw.length, parentIndex: 0);
      walker.closeOpenRawTags();
      walker.exitList();
    } else {
      out = _normalizeInlineRange(
        walker,
        raw,
        0,
        raw.length,
        parentIndex: null,
      );
    }
    _drawnDecodedText = null;
    _drawnEmojiCandidates = null;
    _mappedTextRanges?.clear();
    decoded?.clear();
    emojiCandidates?.clear();
    return out ?? raw;
  }

  DrawnInline _createDrawnInline() {
    _countHtmlInlineWalker();
    return DrawnInline(
      resolveHtml: _resolveHtml,
      softBreakAsHardBreak: options.softBreakAsHardBreak,
    );
  }

  /// A growable copy of `nodes[start, end)`, the output so far of a sibling
  /// list whose first changed node is at [end].
  List<MarkdownInlineNode> _copyInlinePrefix(
    List<MarkdownInlineNode> nodes,
    int start,
    int end,
  ) {
    _countHtmlInlineListCopy();
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
    for (int k = start; k < end; k++) {
      out.add(nodes[k]);
    }
    return out;
  }

  /// Walks `nodes[start, end)` and returns its drawn list, or `null` when
  /// that list is `nodes[start, end)` node for node.
  ///
  /// The output list is allocated at the first node that changes: until then
  /// the output so far is the walked prefix itself. A container whose
  /// children all stay is kept as built.
  List<MarkdownInlineNode>? _normalizeInlineRange(
    DrawnInline walker,
    List<MarkdownInlineNode> nodes,
    int start,
    int end, {
    required int? parentIndex,
    bool ownContext = false,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
  }) {
    walker.enterList(
      nodes,
      start,
      end,
      parentIndex: parentIndex,
      ownContext: ownContext,
      inlineHtmlDepth: inlineHtmlDepth,
      kbdDepth: kbdDepth,
    );
    final Map<TextNode, String>? decoded = _drawnDecodedText;
    final Set<TextNode>? emojiCandidates = _drawnEmojiCandidates;
    List<MarkdownInlineNode>? out;
    for (int i = start; i < end; i++) {
      _countHtmlInlineTrimSteps();
      final MarkdownInlineNode node = nodes[i];
      switch (node) {
        case TextNode():
          final String raw = node.text;
          final String drawn = walker.text(nodes, i);
          if (drawn.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          String? preDecoded;
          if (decoded != null) {
            _countHtmlInlineDecodeLookup();
            preDecoded = decoded[node];
          }
          final bool checkEmoji =
              emojiCandidates != null && emojiCandidates.contains(node);
          if (!checkEmoji && preDecoded == null && identical(drawn, raw)) {
            if (out != null) {
              _appendNormalizedText(out, node);
            } else if (i > start && nodes[i - 1] is TextNode) {
              _appendNormalizedText(
                out = _copyInlinePrefix(nodes, start, i),
                node,
              );
            }
            continue;
          }
          String finalText;
          if (preDecoded != null) {
            finalText = identical(drawn, raw)
                ? preDecoded
                : decodeRawHtmlText(
                    drawn,
                    _profile,
                    attribute: false,
                    controlFree: controlFree,
                  );
          } else {
            finalText = drawn;
          }
          final ({String text, List<int>? edits})? expanded = checkEmoji
              ? expandEmojiShortcodes(
                  finalText,
                  options.emojiSet,
                  rule: options.emojiRule,
                  gateAlreadyOpen: true,
                )
              : null;
          if (expanded == null && preDecoded == null && identical(drawn, raw)) {
            if (out != null) {
              _appendNormalizedText(out, node);
            } else if (i > start && nodes[i - 1] is TextNode) {
              _appendNormalizedText(
                out = _copyInlinePrefix(nodes, start, i),
                node,
              );
            }
            continue;
          }
          if (expanded != null) {
            finalText = expanded.text;
          }
          _appendNormalizedText(
            out ??= _copyInlinePrefix(nodes, start, i),
            TextNode(
              finalText,
              span: identical(drawn, raw)
                  ? node.span
                  : _trimmedTextSpan(
                      node,
                      raw,
                      drawn,
                      isWritten: preDecoded != null,
                    ),
            ),
          );
        case SoftBreakNode():
          final String drawn = walker.softBreak(nodes, i);
          if (drawn == '\n') {
            out?.add(node);
          } else {
            out ??= _copyInlinePrefix(nodes, start, i);
            if (drawn.isNotEmpty) {
              _appendNormalizedText(out, TextNode(drawn, span: node.span));
            }
          }
        case HardBreakNode():
        case InlineBreakNode():
          walker.forcedBreak(nodes, i);
          out?.add(node);
        case CodeSpanNode():
          walker.atom(nonEmpty: node.literal.isNotEmpty);
          out?.add(node);
        case ImageNode():
          walker.mediaAtom(node.align);
          out?.add(node);
        case PictureInlineNode():
          walker.mediaAtom(node.align);
          out?.add(node);
        case MathInlineNode():
        case FootnoteRefNode():
          walker.atom();
          out?.add(node);
        case KbdInlineNode():
          final List<MarkdownInlineNode> rawChildren = rawKbdChildren(node);
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            ownContext: kbdDepth < maxVisualKbdDepth,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth + 1,
          );
          if (normChildren == null) {
            out?.add(node);
          } else {
            (out ??= _copyInlinePrefix(nodes, start, i)).add(
              createFrozenKbdInlineNode(
                children: _freezeInlines(normChildren),
                span: node.span,
              ),
            );
          }
        case AbbrInlineNode():
          final List<MarkdownInlineNode> rawChildren = rawAbbrChildren(node);
          final List<MarkdownInlineNode>? normChildren = rawChildren.isEmpty
              ? null
              : _normalizeInlineRange(
                  walker,
                  rawChildren,
                  0,
                  rawChildren.length,
                  parentIndex: i,
                  inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                      ? inlineHtmlDepth + 1
                      : inlineHtmlDepth,
                  kbdDepth: kbdDepth,
                );
          if (normChildren == null) {
            out?.add(node);
          } else {
            (out ??= _copyInlinePrefix(nodes, start, i)).add(
              createFrozenAbbrInlineNode(
                title: node.title,
                children: _freezeInlines(normChildren),
                span: node.span,
              ),
            );
          }
        case AnchorInlineNode():
          final List<MarkdownInlineNode> rawChildren = rawAnchorChildren(node);
          final List<MarkdownInlineNode>? normChildren = rawChildren.isEmpty
              ? null
              : _normalizeInlineRange(
                  walker,
                  rawChildren,
                  0,
                  rawChildren.length,
                  parentIndex: i,
                  inlineHtmlDepth: inlineHtmlDepth,
                  kbdDepth: kbdDepth,
                );
          if (normChildren == null) {
            out?.add(node);
          } else {
            (out ??= _copyInlinePrefix(nodes, start, i)).add(
              createFrozenAnchorInlineNode(
                id: node.id,
                name: node.name,
                children: _freezeInlines(normChildren),
                hasExplicitId: rawAnchorHasExplicitId(node),
                span: node.span,
              ),
            );
          }
        case StrongNode():
          final List<MarkdownInlineNode> rawChildren = rawStrongChildren(node);
          if (rawChildren.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty) {
            out.add(
              createFrozenStrongNode(
                children: _freezeInlines(normChildren),
                delimiter: node.delimiter,
                span: node.span,
              ),
            );
          }
        case EmphasisNode():
          final List<MarkdownInlineNode> rawChildren = rawEmphasisChildren(
            node,
          );
          if (rawChildren.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty) {
            out.add(
              createFrozenEmphasisNode(
                children: _freezeInlines(normChildren),
                delimiter: node.delimiter,
                span: node.span,
              ),
            );
          }
        case StrikethroughNode():
          final List<MarkdownInlineNode> rawChildren = rawStrikethroughChildren(
            node,
          );
          if (rawChildren.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty) {
            out.add(
              createFrozenStrikethroughNode(
                children: _freezeInlines(normChildren),
                span: node.span,
              ),
            );
          }
        case HighlightNode():
          final List<MarkdownInlineNode> rawChildren = rawHighlightChildren(
            node,
          );
          if (rawChildren.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty) {
            out.add(
              createFrozenHighlightNode(
                children: _freezeInlines(normChildren),
                span: node.span,
              ),
            );
          }
        case SubscriptNode():
          final List<MarkdownInlineNode> rawChildren = rawSubscriptChildren(
            node,
          );
          if (rawChildren.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty) {
            out.add(
              createFrozenSubscriptNode(
                children: _freezeInlines(normChildren),
                span: node.span,
              ),
            );
          }
        case SuperscriptNode():
          final List<MarkdownInlineNode> rawChildren = rawSuperscriptChildren(
            node,
          );
          if (rawChildren.isEmpty) {
            out ??= _copyInlinePrefix(nodes, start, i);
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth < maxInlineHtmlWidgetDepth
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty) {
            out.add(
              createFrozenSuperscriptNode(
                children: _freezeInlines(normChildren),
                span: node.span,
              ),
            );
          }
        case LinkNode():
          final bool hasAnchor =
              rawLinkAnchorId(node) != null || rawLinkAnchorName(node) != null;
          final List<MarkdownInlineNode> rawChildren = rawLinkChildren(node);
          if (rawChildren.isEmpty) {
            if (hasAnchor) {
              out?.add(node);
            } else {
              out ??= _copyInlinePrefix(nodes, start, i);
            }
            continue;
          }
          final List<MarkdownInlineNode>? normChildren = _normalizeInlineRange(
            walker,
            rawChildren,
            0,
            rawChildren.length,
            parentIndex: i,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          );
          if (normChildren == null) {
            out?.add(node);
            continue;
          }
          out ??= _copyInlinePrefix(nodes, start, i);
          if (normChildren.isNotEmpty || hasAnchor) {
            out.add(_rebuildLinkNode(node, normChildren));
          }
        case RawHtmlInlineNode():
          final RawInlineDirective directive = walker.readRawTag(node.html);
          switch (directive.kind) {
            case RawInlineDirectiveKind.openUnderline:
            case RawInlineDirectiveKind.openStrikethrough:
            case RawInlineDirectiveKind.openStrong:
            case RawInlineDirectiveKind.openEmphasis:
            case RawInlineDirectiveKind.openCite:
            case RawInlineDirectiveKind.openDfn:
            case RawInlineDirectiveKind.openSmall:
            case RawInlineDirectiveKind.openQuote:
            case RawInlineDirectiveKind.openCode:
            case RawInlineDirectiveKind.openSamp:
            case RawInlineDirectiveKind.openVar:
            case RawInlineDirectiveKind.openHighlight:
              walker.pushRawTag(directive);
              out?.add(node);
            case RawInlineDirectiveKind.closeUnderline:
            case RawInlineDirectiveKind.closeStrikethrough:
            case RawInlineDirectiveKind.closeStrong:
            case RawInlineDirectiveKind.closeEmphasis:
            case RawInlineDirectiveKind.closeCite:
            case RawInlineDirectiveKind.closeDfn:
            case RawInlineDirectiveKind.closeSmall:
            case RawInlineDirectiveKind.closeQuote:
            case RawInlineDirectiveKind.closeCode:
            case RawInlineDirectiveKind.closeSamp:
            case RawInlineDirectiveKind.closeVar:
            case RawInlineDirectiveKind.closeHighlight:
              walker.popRawTag(directive.kind);
              final MarkdownInlineNode? previous = out != null
                  ? (out.isEmpty ? null : out.last)
                  : (i > start ? nodes[i - 1] : null);
              if (directive.kind != RawInlineDirectiveKind.closeQuote &&
                  node.html.startsWith('</') &&
                  previous is RawHtmlInlineNode &&
                  previous.html == '<${node.html.substring(2)}') {
                (out ??= _copyInlinePrefix(nodes, start, i)).removeLast();
              } else {
                out?.add(node);
              }
            case RawInlineDirectiveKind.openSubscript:
            case RawInlineDirectiveKind.openSuperscript:
            case RawInlineDirectiveKind.openAbbr:
              final int? closeIndex = walker.widgetPairCloseAt(i);
              if (closeIndex == null) {
                out?.add(node);
              } else if (i + 1 < closeIndex) {
                final List<MarkdownInlineNode>? inner = _normalizeInlineRange(
                  walker,
                  nodes,
                  i + 1,
                  closeIndex,
                  parentIndex: closeIndex,
                  inlineHtmlDepth: inlineHtmlDepth + 1,
                  kbdDepth: kbdDepth,
                );
                if (inner == null) {
                  if (out != null) {
                    for (int k = i; k <= closeIndex; k++) {
                      out.add(nodes[k]);
                    }
                  }
                } else {
                  out ??= _copyInlinePrefix(nodes, start, i);
                  if (inner.isNotEmpty) {
                    out
                      ..add(node)
                      ..addAll(inner)
                      ..add(nodes[closeIndex]);
                  }
                }
                i = closeIndex;
              } else {
                out ??= _copyInlinePrefix(nodes, start, i);
                i = closeIndex;
              }
            case RawInlineDirectiveKind.closeSubscript:
            case RawInlineDirectiveKind.closeSuperscript:
            case RawInlineDirectiveKind.closeAbbr:
            case RawInlineDirectiveKind.anchor:
            case RawInlineDirectiveKind.none:
              out?.add(node);
          }
      }
    }
    if (walker.hasOpenRawTags) {
      walker.closeOpenRawTags();
    }
    walker.exitList();
    return out;
  }

  void _appendNormalizedText(List<MarkdownInlineNode> out, TextNode next) {
    if (out.isNotEmpty && out.last is TextNode) {
      final TextNode prev = out.last as TextNode;
      out[out.length - 1] = TextNode(
        prev.text + next.text,
        span: _unionSpans(prev.span, next.span),
      );
    } else {
      out.add(next);
    }
  }

  SourceSpan _trimmedTextSpan(
    TextNode node,
    String raw,
    String drawn, {
    required bool isWritten,
  }) {
    final SourceSpan span = node.span;
    if (span == SourceSpan.zero) {
      return SourceSpan.zero;
    }
    int leadRaw = 0;
    while (leadRaw < raw.length &&
        isCollapsibleInlineWhitespace(raw.codeUnitAt(leadRaw))) {
      leadRaw++;
    }
    int trailRaw = 0;
    while (trailRaw < raw.length - leadRaw &&
        isCollapsibleInlineWhitespace(
          raw.codeUnitAt(raw.length - 1 - trailRaw),
        )) {
      trailRaw++;
    }
    final int startAdvance = leadRaw == 0
        ? 0
        : (drawn.codeUnitAt(0) == 0x20 ? leadRaw - 1 : leadRaw);
    final int endRetract = trailRaw == 0
        ? 0
        : (drawn.codeUnitAt(drawn.length - 1) == 0x20
              ? trailRaw - 1
              : trailRaw);
    if (startAdvance == 0 && endRetract == 0) {
      return span;
    }
    // A trimmed text keeps the lines of the text it trims: its holder's.
    final _MappedTextRange? mapped = _mappedTextRanges?[node];
    final _HtmlLiteralSpans? spans = this.spans;
    if (mapped != null && spans != null) {
      final int litStart = mapped.start;
      final int litEnd = mapped.end;
      if (litEnd <= _literalEnd &&
          litEnd - litStart == raw.length &&
          (isWritten || !_literalHoldsAmpersand(litStart, litEnd))) {
        final int newLitStart = litStart + startAdvance;
        final int newLitEnd = litEnd - endRetract;
        if (newLitStart < newLitEnd) {
          return spans.spanOnLines(
            newLitStart,
            newLitEnd,
            span.startLine,
            span.endLine,
          );
        }
      }
      return span;
    }
    // The span of a text over an added line end leaves that line end out.
    // The text alone does not tell: its last line end can also stand for a
    // space a container took off the source's end.
    final int rawEnd = span.startOffset + raw.length;
    if (rawEnd == span.endOffset + (_isOverAddedLineEnd(span) ? 1 : 0)) {
      final int newStart = span.startOffset + startAdvance;
      final int newEnd = _inSource(rawEnd - endRetract, _addedLineEnd);
      if (newStart < newEnd) {
        return createUncheckedSpan(
          startOffset: newStart,
          endOffset: newEnd,
          startLine: span.startLine,
          endLine: span.endLine,
        );
      }
    }
    return span;
  }

  /// Adds an anchor for [node]'s clean `id`, when it has one, to [out].
  void _appendElementIdAnchor(HtmlElement node, List<MarkdownInlineNode> out) {
    final String? anchorId = _extractCleanId(node);
    if (anchorId != null && _admitInline()) {
      out.add(
        createFrozenAnchorInlineNode(
          id: anchorId,
          name: null,
          children: emptyFrozenInlineList,
          hasExplicitId: true,
          span: _spanForElement(node),
        ),
      );
    }
  }

  /// Adds an anchor for the `id` or `name` written on [node], when it has
  /// one, to [out] over [span]: how an element keeps its anchor with
  /// resolveHtml off.
  void _appendWrittenAnchor(
    HtmlElement node,
    List<MarkdownInlineNode> out,
    SourceSpan span,
  ) {
    final String? anchorId = _extractAnchorId(node);
    if (anchorId != null && _admitInline()) {
      out.add(
        createFrozenAnchorInlineNode(
          id: anchorId,
          name: null,
          children: emptyFrozenInlineList,
          hasExplicitId: true,
          span: span,
        ),
      );
    }
  }

  void _wrapOrAddInline(
    MarkdownInlineNode node, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
  }) {
    if (activeLink == null) {
      out.add(node);
    } else {
      out.add(
        _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[
          node,
        ], span: node.span),
      );
    }
  }

  void _wrapOrAddInlines(
    List<MarkdownInlineNode> nodes, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    SourceSpan span = SourceSpan.zero,
  }) {
    if (activeLink == null) {
      out.addAll(nodes);
    } else {
      out.add(_buildHtmlLinkNode(activeLink, nodes, span: span));
    }
  }

  void _emitRawTagPair({
    required String open,
    required String close,
    required List<MarkdownInlineNode> children,
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    required SourceSpan span,
  }) {
    final List<MarkdownInlineNode> wrapped = <MarkdownInlineNode>[
      RawHtmlInlineNode(open, span: span),
      ...children,
      RawHtmlInlineNode(close, span: span),
    ];
    _wrapOrAddInlines(wrapped, out: out, activeLink: activeLink, span: span);
  }

  _HtmlLinkContext? _extractLinkContext(
    HtmlElement element, {
    String? anchorId,
    String? anchorName,
  }) {
    final String? rawHref = element.attr('href');
    if (rawHref == null) {
      return null;
    }
    final String href = rawHref.trim();
    if (href.isEmpty) {
      return null;
    }
    final bool allowed = !sanitizeUrls || urlPolicy.isAllowed(href);
    return _HtmlLinkContext(
      destination: allowed ? href : '',
      title: _cleanAttrText(element.attr('title')),
      isBlocked: !allowed,
      anchorId: anchorId,
      anchorName: anchorName,
    );
  }
}

LinkNode _buildHtmlLinkNode(
  _HtmlLinkContext ctx,
  List<MarkdownInlineNode> children, {
  SourceSpan span = SourceSpan.zero,
}) {
  final List<MarkdownInlineNode> frozen = _freezeInlines(children);
  if (ctx.isBlocked) {
    return createBlockedLinkNode(
      title: ctx.title,
      children: frozen,
      anchorId: ctx.anchorId,
      anchorName: ctx.anchorName,
      span: span,
      frozen: true,
    );
  }
  return createFrozenLinkNode(
    destination: ctx.destination,
    title: ctx.title,
    children: frozen,
    isAutolink: false,
    anchorId: ctx.anchorId,
    anchorName: ctx.anchorName,
    span: span,
  );
}

LinkNode _rebuildLinkNode(
  LinkNode original,
  List<MarkdownInlineNode> children,
) {
  final List<MarkdownInlineNode> frozen = _freezeInlines(children);
  if (isBlockedLinkNode(original)) {
    return createBlockedLinkNode(
      title: original.title,
      children: frozen,
      isAutolink: original.isAutolink,
      anchorId: rawLinkAnchorId(original),
      anchorName: rawLinkAnchorName(original),
      span: original.span,
      frozen: true,
    );
  }
  return createFrozenLinkNode(
    destination: original.destination,
    title: original.title,
    children: frozen,
    isAutolink: original.isAutolink,
    anchorId: rawLinkAnchorId(original),
    anchorName: rawLinkAnchorName(original),
    span: original.span,
  );
}

/// The element of the element model whose tag id is [tagId], or `null` for
/// a name the model does not hold.
_HtmlTag? _modelTagOf(int tagId) =>
    tagId < _HtmlTag.values.length ? _HtmlTag.values[tagId] : null;

/// Whether [node] is an element of the element model's [tag].
bool _isElementOf(HtmlNode node, _HtmlTag tag) =>
    node is HtmlElement && node.tagId == tag.index;

bool _isStructuralBlockTag(int tagId) => switch (_modelTagOf(tagId)) {
  _HtmlTag.address ||
  _HtmlTag.article ||
  _HtmlTag.aside ||
  _HtmlTag.blockquote ||
  _HtmlTag.center ||
  _HtmlTag.details ||
  _HtmlTag.div ||
  _HtmlTag.dl ||
  _HtmlTag.fieldset ||
  _HtmlTag.figure ||
  _HtmlTag.footer ||
  _HtmlTag.h1 ||
  _HtmlTag.h2 ||
  _HtmlTag.h3 ||
  _HtmlTag.h4 ||
  _HtmlTag.h5 ||
  _HtmlTag.h6 ||
  _HtmlTag.header ||
  _HtmlTag.hr ||
  _HtmlTag.li ||
  _HtmlTag.main ||
  _HtmlTag.nav ||
  _HtmlTag.ol ||
  _HtmlTag.p ||
  _HtmlTag.pre ||
  _HtmlTag.section ||
  _HtmlTag.table ||
  _HtmlTag.ul => true,
  _ => false,
};

bool _isBlockElement(HtmlElement elem) =>
    _isStructuralBlockTag(elem.tagId) ||
    (elem.tagId == _HtmlTag.a.index &&
        elem.children.any(
          (HtmlNode child) => child is HtmlElement && _isBlockElement(child),
        ));

TableAlignment _extractAlignment(
  HtmlElement element, {
  bool resolveHtml = false,
}) {
  final String? alignAttr = element.attr('align');
  if (alignAttr != null) {
    final TableAlignment? parsed = parseHtmlAlignValue(alignAttr);
    if (parsed != null) {
      return parsed;
    }
  }
  if (!resolveHtml) {
    final String? styleAttr = element.attr('style');
    if (styleAttr != null && styleAttr.isNotEmpty) {
      final TableAlignment parsed = _parseTextAlignFromStyle(styleAttr);
      if (parsed != TableAlignment.none) {
        return parsed;
      }
    }
  }
  return TableAlignment.none;
}

TableAlignment _parseTextAlignFromStyle(String style) {
  int start = 0;
  final int len = style.length;
  while (start < len) {
    int end = style.indexOf(';', start);
    if (end == -1) {
      end = len;
    }
    final int colon = style.indexOf(':', start);
    if (colon != -1 && colon < end) {
      final String prop = style.substring(start, colon).trim().toLowerCase();
      if (prop == 'text-align') {
        String val = style.substring(colon + 1, end).trim().toLowerCase();
        if (val.endsWith('!important')) {
          val = val.substring(0, val.length - 10).trim();
        }
        final TableAlignment? parsed = parseHtmlAlignValue(val);
        if (parsed != null) {
          return parsed;
        }
      }
    }
    start = end + 1;
  }
  return TableAlignment.none;
}

int _parseColspan(
  String? raw, {
  required int remainingCols,
  required int maxColspan,
}) {
  if (remainingCols <= 1 || maxColspan <= 1 || raw == null || raw.isEmpty) {
    return 1;
  }
  final int cap = maxColspan < remainingCols ? maxColspan : remainingCols;
  final int len = raw.length;
  int i = 0;
  while (i < len && isHtmlAsciiWhitespace(raw.codeUnitAt(i))) {
    i++;
  }
  if (i < len && raw.codeUnitAt(i) == 0x2B) {
    i++;
  }
  final int digitsStart = i;
  int value = 0;
  while (i < len) {
    final int cu = raw.codeUnitAt(i);
    if (!_isAsciiDigit(cu)) {
      break;
    }
    if (value <= cap) {
      value = value * 10 + (cu - 0x30);
    }
    i++;
  }
  if (i == digitsStart || value <= 1) {
    return 1;
  }
  return value > cap ? cap : value;
}

/// Parses an HTML5 `rowspan` attribute value per HTML5 §4.9.11: returns `0`
/// for explicit zero ("span to end of row group"), a positive integer clamped
/// to the HTML5 `65534` cap, or `1` when missing, negative, or non-numeric.
int _parseRowspan(String? raw) {
  if (raw == null || raw.isEmpty) {
    return 1;
  }
  const int maxHtml5Rowspan = 65534;
  final int len = raw.length;
  int i = 0;
  while (i < len && isHtmlAsciiWhitespace(raw.codeUnitAt(i))) {
    i++;
  }
  if (i < len && raw.codeUnitAt(i) == 0x2B) {
    i++;
  }
  final int digitsStart = i;
  int value = 0;
  while (i < len) {
    final int cu = raw.codeUnitAt(i);
    if (!_isAsciiDigit(cu)) {
      break;
    }
    if (value <= maxHtml5Rowspan) {
      value = value * 10 + (cu - 0x30);
    }
    i++;
  }
  if (i == digitsStart) {
    return 1;
  }
  if (value == 0) {
    return 0;
  }
  return value > maxHtml5Rowspan ? maxHtml5Rowspan : value;
}

bool _inlineEndsWithBoundarySpace(MarkdownInlineNode node) {
  switch (node) {
    case InlineBreakNode():
    case HardBreakNode():
    case SoftBreakNode():
      return true;
    case TextNode():
      final String t = node.text;
      return t.isNotEmpty &&
          isCollapsibleInlineWhitespace(t.codeUnitAt(t.length - 1));
    default:
      return false;
  }
}

/// Parses a signed integer from the leading ASCII digits of [raw] per HTML5
/// §2.3.4.1, skipping leading ASCII whitespace, accepting an optional `+` or
/// `-` sign, and ignoring trailing non-digits.
int? _parseHtmlInteger(String? raw) {
  if (raw == null) {
    return null;
  }
  final int len = raw.length;
  int i = 0;
  while (i < len && isHtmlAsciiWhitespace(raw.codeUnitAt(i))) {
    i++;
  }
  if (i >= len) {
    return null;
  }
  final int signStart = i;
  final int first = raw.codeUnitAt(i);
  if (first == 0x2B || first == 0x2D) {
    i++;
  }
  final int digitsStart = i;
  while (i < len && _isAsciiDigit(raw.codeUnitAt(i))) {
    i++;
  }
  if (i == digitsStart) {
    return null;
  }
  return int.tryParse(raw.substring(signStart, i));
}

String? _extractAnchorId(HtmlElement element) =>
    _nonEmptyOrNull(element.attr('id')) ??
    _nonEmptyOrNull(element.attr('name'));

String? _nonEmptyOrNull(String? value) {
  if (value == null) {
    return null;
  }
  final String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _parseHtmlDimension(String? raw) {
  if (raw == null) {
    return null;
  }
  String s = raw.trim().toLowerCase();
  if (s.endsWith('px')) {
    s = s.substring(0, s.length - 2).trim();
  }
  final int? parsed = int.tryParse(s);
  if (parsed == null || parsed <= 0) {
    return null;
  }
  return parsed;
}

/// Reads the value of an element's attribute named by its lowercase name,
/// or `null` when the element has none: [HtmlElement.attr], or a lookup in
/// a token's attributes.
typedef _AttributeReader = String? Function(String lowerName);

/// The source of the `<img>` element whose attributes [img] reads, or `''`
/// when it has none and gives no image.
String _imageElementSource(_AttributeReader img) => (img('src') ?? '').trim();

/// The image an `<img>` whose attributes [img] reads draws, or `null` for
/// none.
///
/// With [resolveHtml] off an `<img>` with no source draws none. Under
/// [resolveHtml] the element comes from a sanitized tree, where it is an
/// image whatever its source, as GitHub writes it: one whose `src` the URL
/// policy dropped is a blocked image keeping its alt (`<img alt>`), and an
/// empty `src`, as GitHub writes for one holding a tab, gives an image with
/// no address.
ImageNode? _parseImageElement(
  _AttributeReader img, {
  bool resolveHtml = false,
  bool sanitizeUrls = false,
  MarkdownUrlPolicy imageUrlPolicy = const MarkdownUrlPolicy(),
  SourceSpan span = SourceSpan.zero,
}) {
  final String src = _imageElementSource(img);
  if (src.isEmpty && !resolveHtml) {
    return null;
  }
  if (!resolveHtml) {
    return createFrozenImageNode(
      destination: src,
      alt: img('alt') ?? '',
      title: img('title'),
      width: _parseHtmlDimension(img('width')),
      height: _parseHtmlDimension(img('height')),
      widthText: null,
      heightText: null,
      align: null,
      children: emptyFrozenInlineList,
      span: span,
    );
  }
  final String? widthText = _nonEmptyOrNull(img('width'));
  final String? heightText = _nonEmptyOrNull(img('height'));
  final String? align = img('align');
  final String? title = img('title');
  final String alt = img('alt') ?? '';
  final int? width = _parseHtmlDimension(widthText);
  final int? height = _parseHtmlDimension(heightText);
  // A src holding a tab gives no image address; the image keeps its alt.
  final bool dropsSource = src.isEmpty || githubDropsImageSource(src);
  if (img('src') == null ||
      (!dropsSource && sanitizeUrls && !imageUrlPolicy.isAllowed(src))) {
    return createBlockedImageNode(
      alt: alt,
      title: title,
      width: width,
      height: height,
      widthText: widthText,
      heightText: heightText,
      align: align,
      children: emptyFrozenInlineList,
      span: span,
      frozen: true,
    );
  }
  return createFrozenImageNode(
    destination: dropsSource ? '' : src,
    alt: alt,
    title: title,
    width: width,
    height: height,
    widthText: widthText,
    heightText: heightText,
    align: align,
    children: emptyFrozenInlineList,
    span: span,
  );
}

MarkdownInlineNode? _parsePictureElement(
  HtmlElement picture, {
  bool resolveHtml = false,
  bool sanitizeUrls = false,
  MarkdownUrlPolicy imageUrlPolicy = const MarkdownUrlPolicy(),
  SourceSpan span = SourceSpan.zero,
}) {
  if (!resolveHtml) {
    String darkSource = '';
    String lightFallback = '';
    ImageNode? fallbackImg;

    for (final HtmlNode child in picture.children) {
      if (child is! HtmlElement) {
        continue;
      }
      if (child.tagId == _HtmlTag.source.index) {
        final String media = (child.attr('media') ?? '').toLowerCase();
        final String candidate = _extractFirstSrcsetUrl(
          child.attr('srcset') ?? '',
        );
        if (candidate.isEmpty) {
          continue;
        }
        if (_mediaTargetsColorScheme(media, 'dark') && darkSource.isEmpty) {
          darkSource = candidate;
        } else if (_mediaTargetsColorScheme(media, 'light') &&
            lightFallback.isEmpty) {
          lightFallback = candidate;
        }
      } else if (child.tagId == _HtmlTag.img.index && fallbackImg == null) {
        fallbackImg = _parseImageElement(child.attr, span: span);
      }
    }

    final String lightSource = fallbackImg?.destination ?? lightFallback;
    if (darkSource.isNotEmpty) {
      final String effectiveLight = lightSource.isNotEmpty
          ? lightSource
          : darkSource;
      return PictureInlineNode(
        lightSource: effectiveLight,
        darkSource: darkSource,
        alt: fallbackImg?.alt ?? '',
        span: span,
      );
    }
    return fallbackImg;
  }

  return _PictureSources.of(
    picture.children,
    sanitizeUrls: sanitizeUrls,
    imageUrlPolicy: imageUrlPolicy,
  ).toNode(
    sanitizeUrls: sanitizeUrls,
    imageUrlPolicy: imageUrlPolicy,
    span: span,
  );
}

/// What the children of a `<picture>` element read under `resolveHtml`
/// give its node: the first `<source>` for each color scheme with a
/// non-empty source set, and the first `<img>` with a source.
///
/// Each is the first of its kind, so what a list of children gives is what
/// its first child gives followed by what the rest give ([after]).
final class _PictureSources {
  const _PictureSources(this.darkSource, this.lightSourceSet, this.image);

  /// What children with none of the three give.
  static const _PictureSources none = _PictureSources('', '', null);

  final String darkSource;
  final String lightSourceSet;

  /// The attributes of the first `<img>` with a source.
  final _AttributeReader? image;

  /// What [children], the children of a `picture` element, give.
  static _PictureSources of(
    List<HtmlNode> children, {
    required bool sanitizeUrls,
    required MarkdownUrlPolicy imageUrlPolicy,
  }) {
    _PictureSources sources = none;
    for (int i = children.length - 1; i >= 0; i--) {
      final HtmlNode child = children[i];
      if (child is! HtmlElement) {
        continue;
      }
      sources = sources.after(
        _modelTagOf(child.tagId)?.tagName ?? '',
        child.attr,
        sanitizeUrls: sanitizeUrls,
        imageUrlPolicy: imageUrlPolicy,
      );
    }
    return sources;
  }

  /// What a child element named [tag], whose attributes [attrs] reads,
  /// followed by the children that give this one gives.
  _PictureSources after(
    String tag,
    _AttributeReader attrs, {
    required bool sanitizeUrls,
    required MarkdownUrlPolicy imageUrlPolicy,
  }) {
    if (tag == 'source') {
      final String media = (attrs('media') ?? '').toLowerCase();
      final String rawSrcset = (attrs('srcset') ?? '').trim();
      if (rawSrcset.isEmpty) {
        return this;
      }
      final String sanitized = sanitizeUrls
          ? sanitizeSrcset(rawSrcset, imageUrlPolicy)
          : rawSrcset;
      if (sanitized.isEmpty) {
        return this;
      }
      if (_mediaTargetsColorScheme(media, 'dark')) {
        return _PictureSources(sanitized, lightSourceSet, image);
      }
      if (_mediaTargetsColorScheme(media, 'light')) {
        return _PictureSources(darkSource, sanitized, image);
      }
      return this;
    }
    if (tag == 'img' && _imageElementSource(attrs).isNotEmpty) {
      return _PictureSources(darkSource, lightSourceSet, attrs);
    }
    return this;
  }

  /// The node a picture whose children give this draws, at [span].
  MarkdownInlineNode? toNode({
    required bool sanitizeUrls,
    required MarkdownUrlPolicy imageUrlPolicy,
    required SourceSpan span,
  }) {
    final _AttributeReader? image = this.image;
    final ImageNode? fallbackImg = image == null
        ? null
        : _parseImageElement(
            image,
            resolveHtml: true,
            sanitizeUrls: sanitizeUrls,
            imageUrlPolicy: imageUrlPolicy,
            span: span,
          );
    final String fallbackSrc =
        (fallbackImg != null && !isBlockedImageNode(fallbackImg))
        ? fallbackImg.destination
        : '';
    if (darkSource.isNotEmpty || lightSourceSet.isNotEmpty) {
      final String effectiveLight = fallbackSrc.isNotEmpty
          ? fallbackSrc
          : (lightSourceSet.isNotEmpty
                ? _extractFirstSrcsetUrl(lightSourceSet)
                : _extractFirstSrcsetUrl(darkSource));
      return PictureInlineNode(
        lightSource: effectiveLight,
        darkSource: darkSource,
        alt: fallbackImg?.alt ?? '',
        lightSourceSet: lightSourceSet,
        title: fallbackImg?.title,
        width: fallbackImg?.width,
        height: fallbackImg?.height,
        widthText: fallbackImg?.widthText,
        heightText: fallbackImg?.heightText,
        align: fallbackImg?.align,
        span: span,
      );
    }
    return fallbackImg;
  }
}

bool _mediaTargetsColorScheme(String mediaLower, String scheme) {
  final int idx = mediaLower.indexOf('prefers-color-scheme');
  if (idx == -1) {
    return false;
  }
  final int colon = mediaLower.indexOf(':', idx);
  if (colon == -1) {
    return false;
  }
  int p = colon + 1;
  while (p < mediaLower.length &&
      isHtmlAsciiWhitespace(mediaLower.codeUnitAt(p))) {
    p++;
  }
  return mediaLower.startsWith(scheme, p);
}

String _extractFirstSrcsetUrl(String srcset) {
  final String trimmed = srcset.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  if (_matchesAsciiIgnoreCase(trimmed, 0, 'data:')) {
    for (int i = 0; i < trimmed.length; i++) {
      if (isHtmlAsciiWhitespace(trimmed.codeUnitAt(i))) {
        return trimmed.substring(0, i);
      }
    }
    return trimmed;
  }
  final int comma = trimmed.indexOf(',');
  final String firstEntry = comma == -1
      ? trimmed
      : trimmed.substring(0, comma).trim();
  for (int i = 0; i < firstEntry.length; i++) {
    if (isHtmlAsciiWhitespace(firstEntry.codeUnitAt(i))) {
      return firstEntry.substring(0, i);
    }
  }
  return firstEntry;
}

/// The language named by the `class` of [preElem] or of a `code` child, or by
/// [preElem]'s `lang` attribute.
///
/// Under `resolveHtml` the sanitizer drops `class` before conversion while
/// retaining `lang` on `<pre>`, so only `<pre lang="...">` names a language
/// there. A `lang` attribute on a child `<code>` is never read.
String? _extractPreLanguage(HtmlElement preElem) {
  final String? onPre = _extractLanguageClass(preElem.attr('class'));
  if (onPre != null) {
    return onPre;
  }
  for (final HtmlNode child in preElem.children) {
    if (_isElementOf(child, _HtmlTag.code)) {
      final String? onCode = _extractLanguageClass(
        (child as HtmlElement).attr('class'),
      );
      if (onCode != null) {
        return onCode;
      }
    }
  }
  final String? preLang = preElem.attr('lang');
  if (preLang != null && preLang.isNotEmpty) {
    return preLang;
  }
  return null;
}

String? _extractLanguageClass(String? classAttr) {
  if (classAttr == null || classAttr.trim().isEmpty) {
    return null;
  }
  int start = 0;
  final int len = classAttr.length;
  while (start < len) {
    while (start < len && isHtmlAsciiWhitespace(classAttr.codeUnitAt(start))) {
      start++;
    }
    if (start >= len) {
      break;
    }
    int end = start;
    while (end < len && !isHtmlAsciiWhitespace(classAttr.codeUnitAt(end))) {
      end++;
    }
    final String token = classAttr.substring(start, end);
    final String lower = token.toLowerCase();
    if (lower.startsWith('language-') && token.length > 9) {
      return token.substring(9);
    }
    if (lower.startsWith('lang-') && token.length > 5) {
      return token.substring(5);
    }
    start = end + 1;
  }
  return null;
}

/// The text of the `pre` element [preElem] as the view draws it: its
/// texts in order, a `br` as a line feed, and the line feed a reader drops
/// at the start of the first text.
///
/// Under `resolveHtml` GitHub's builder has dropped up to three leading
/// line feeds already, so five give `\nline` as a browser draws GitHub's
/// `<pre>\n\nline`; with it off the builder drops none, as 0.2.1's view.
///
/// With [writtenIn], the literal the tree's offsets index, the line feed is
/// dropped only where it is written there, so one a character reference
/// writes (`&#10;`) stays, as 0.2.1's view keeps it; without it, as under
/// `resolveHtml`, where GitHub writes the text out and a reader drops the
/// line feed whatever wrote it.
String _extractVerbatimPreText(HtmlElement preElem, {String? writtenIn}) {
  final StringBuffer out = StringBuffer();
  int lastCu = -1;
  bool pendingWordBoundary = false;

  void writeText(String text) {
    if (text.isEmpty) {
      return;
    }
    if (pendingWordBoundary) {
      if (lastCu >= 0 &&
          !isCollapsibleInlineWhitespace(lastCu) &&
          !isCollapsibleInlineWhitespace(text.codeUnitAt(0))) {
        out.write(' ');
      }
      pendingWordBoundary = false;
    }
    out.write(text);
    lastCu = text.codeUnitAt(text.length - 1);
  }

  final List<HtmlNode> topChildren = preElem.children;
  int startIndex = 0;
  if (topChildren.isNotEmpty && topChildren.first is HtmlText) {
    final HtmlText firstText = topChildren.first as HtmlText;
    final String first = firstText.text;
    final int at = firstText.literalStart;
    if (writtenIn != null &&
        !writtenIn.startsWith('\n', at) &&
        !writtenIn.startsWith('\r', at)) {
      writeText(first);
    } else if (first.startsWith('\r\n')) {
      writeText(first.substring(2));
    } else if (first.startsWith('\n') || first.startsWith('\r')) {
      writeText(first.substring(1));
    } else {
      writeText(first);
    }
    startIndex = 1;
  }

  void walk(List<HtmlNode> nodes, int start) {
    for (int i = start; i < nodes.length; i++) {
      final HtmlNode node = nodes[i];
      switch (node) {
        case HtmlText():
          writeText(node.text);
        case HtmlElement():
          final MarkdownBlockNode? block = _wholeMarkdownBlockOf(node);
          if (block != null) {
            writeText(block.toPlainText());
          } else if (node.tagId == _HtmlTag.br.index) {
            out.write('\n');
            lastCu = 0x0A;
            pendingWordBoundary = false;
          } else {
            walk(node.children, 0);
          }
        case _HtmlSkippedTag():
          if ((_htmlTagFactsOf(node.tagId) & _phrasingFact) == 0 &&
              lastCu >= 0) {
            pendingWordBoundary = true;
          }
      }
    }
  }

  walk(topChildren, startIndex);
  return out.toString();
}

/// Whether [nodes] hold only text, `br` elements and markers, which a code
/// span takes as its literal.
bool _containsOnlySimpleCodeChildren(List<HtmlNode> nodes) {
  for (final HtmlNode node in nodes) {
    switch (node) {
      case HtmlElement():
        if (node.tagId != _HtmlTag.br.index) {
          return false;
        }
      case HtmlText():
      case _HtmlSkippedTag():
        break;
    }
  }
  return true;
}

/// The literal of a code span holding [nodes]: their texts, a `br` as a
/// line feed, and a space between words separated by a skipped block tag.
String _extractCodeLiteral(List<HtmlNode> nodes) {
  final StringBuffer out = StringBuffer();
  int lastCu = -1;
  bool pendingWordBoundary = false;
  for (final HtmlNode node in nodes) {
    switch (node) {
      case HtmlText():
        final String text = node.text;
        if (text.isEmpty) {
          continue;
        }
        if (pendingWordBoundary) {
          if (lastCu >= 0 &&
              !isCollapsibleInlineWhitespace(lastCu) &&
              !isCollapsibleInlineWhitespace(text.codeUnitAt(0))) {
            out.write(' ');
          }
          pendingWordBoundary = false;
        }
        out.write(text);
        lastCu = text.codeUnitAt(text.length - 1);
      case HtmlElement():
        if (node.tagId == _HtmlTag.br.index) {
          out.write('\n');
          lastCu = 0x0A;
          pendingWordBoundary = false;
        }
      case _HtmlSkippedTag():
        if ((_htmlTagFactsOf(node.tagId) & _phrasingFact) == 0 && lastCu >= 0) {
          pendingWordBoundary = true;
        }
    }
  }
  return out.toString();
}

bool _isAllCollapsibleWhitespace(String input) {
  for (int i = 0; i < input.length; i++) {
    if (!isCollapsibleInlineWhitespace(input.codeUnitAt(i))) {
      return false;
    }
  }
  return true;
}

/// Maps a decoded-text start offset [dPos] to its start offset in the
/// pre-decode string using [edits] triples `(srcStart, srcEnd, decodedLen)`.
int _mapDecodedStartToWritten(int dPos, List<int> edits) {
  int decodedCursor = 0;
  int writtenCursor = 0;
  for (int i = 0; i < edits.length; i += 3) {
    final int srcStart = edits[i];
    final int srcEnd = edits[i + 1];
    final int decLen = edits[i + 2];
    final int gap = srcStart - writtenCursor;
    if (dPos < decodedCursor + gap) {
      return writtenCursor + (dPos - decodedCursor);
    }
    decodedCursor += gap;
    writtenCursor = srcStart;
    if (dPos < decodedCursor + decLen) {
      return srcStart;
    }
    decodedCursor += decLen;
    writtenCursor = srcEnd;
  }
  return writtenCursor + (dPos - decodedCursor);
}

/// Maps a decoded-text exclusive end offset [dEnd] to its exclusive end
/// offset in the pre-decode string using [edits] triples
/// `(srcStart, srcEnd, decodedLen)`.
int _mapDecodedEndToWritten(int dEnd, List<int> edits) {
  int decodedCursor = 0;
  int writtenCursor = 0;
  for (int i = 0; i < edits.length; i += 3) {
    final int srcStart = edits[i];
    final int srcEnd = edits[i + 1];
    final int decLen = edits[i + 2];
    final int gap = srcStart - writtenCursor;
    if (dEnd <= decodedCursor + gap) {
      return writtenCursor + (dEnd - decodedCursor);
    }
    decodedCursor += gap;
    writtenCursor = srcStart;
    if (dEnd <= decodedCursor + decLen) {
      return srcEnd;
    }
    decodedCursor += decLen;
    writtenCursor = srcEnd;
  }
  return writtenCursor + (dEnd - decodedCursor);
}

SourceSpan _unionSpans(SourceSpan a, SourceSpan b) {
  if (a == SourceSpan.zero) {
    return b;
  }
  if (b == SourceSpan.zero) {
    return a;
  }
  final int startOffset = a.startOffset <= b.startOffset
      ? a.startOffset
      : b.startOffset;
  final int endOffset = a.endOffset >= b.endOffset ? a.endOffset : b.endOffset;
  final int startLine = a.startLine <= b.startLine ? a.startLine : b.startLine;
  final int endLine = a.endLine >= b.endLine ? a.endLine : b.endLine;
  return createUncheckedSpan(
    startOffset: startOffset,
    endOffset: endOffset,
    startLine: startLine,
    endLine: endLine,
  );
}

SourceSpan _unionInlineListSpan(List<MarkdownInlineNode> nodes) {
  SourceSpan acc = SourceSpan.zero;
  for (final MarkdownInlineNode n in nodes) {
    acc = _unionSpans(acc, n.span);
  }
  return acc;
}

/// Shifts all block and caption spans inside [fragment] by
/// ([offsetDelta], [lineDelta]) without re-parsing HTML or evaluating lazy
/// heading slugs.
ResolvedHtmlFragment shiftResolvedHtmlFragment(
  ResolvedHtmlFragment fragment,
  int offsetDelta,
  int lineDelta,
) {
  if ((offsetDelta == 0 && lineDelta == 0) || fragment.blocks.isEmpty) {
    return fragment;
  }
  final List<MarkdownBlockNode> blocks = fragment.blocks;
  final List<MarkdownBlockNode> shiftedBlocks = List<MarkdownBlockNode>.filled(
    blocks.length,
    blocks[0],
  );
  for (int i = 0; i < blocks.length; i++) {
    shiftedBlocks[i] = blocks[i].shiftSpan(offsetDelta, lineDelta);
  }
  final List<MarkdownBlockNode> frozenBlocks = _freezeBlocks(shiftedBlocks);
  return ResolvedHtmlFragment(
    blocks: frozenBlocks,
    hasHeadings: fragment.hasHeadings,
    maxUlDepth: fragment.maxUlDepth,
    maxOlDepth: fragment.maxOlDepth,
    inheritedListAncestry: fragment.inheritedListAncestry,
    wrapsRootImages: fragment.wrapsRootImages,
    headingBindings: fragment.headingBindings,
    hasCustomHeadingSlugs: fragment.hasCustomHeadingSlugs,
    tree: fragment.tree,
    gathersRunBlocks: fragment.gathersRunBlocks,
    restOmitted: fragment.restOmitted,
  );
}

/// [fragment] holding [blocks] in place of its own blocks, one for one, with
/// every other field kept: the heading flag, the list depths, the inherited
/// list ancestry, whether root images are wrapped, the heading binding paths,
/// the custom-heading-slug flag, the resolved HTML tree and the omitted rest.
ResolvedHtmlFragment withResolvedHtmlFragmentBlocks(
  ResolvedHtmlFragment fragment,
  List<MarkdownBlockNode> blocks,
) {
  assert(blocks.length == fragment.blocks.length);
  return ResolvedHtmlFragment(
    blocks: blocks,
    hasHeadings: fragment.hasHeadings,
    maxUlDepth: fragment.maxUlDepth,
    maxOlDepth: fragment.maxOlDepth,
    inheritedListAncestry: fragment.inheritedListAncestry,
    wrapsRootImages: fragment.wrapsRootImages,
    headingBindings: fragment.headingBindings,
    hasCustomHeadingSlugs: fragment.hasCustomHeadingSlugs,
    tree: fragment.tree,
    gathersRunBlocks: fragment.gathersRunBlocks,
    restOmitted: fragment.restOmitted,
  );
}

/// Rebinds every child `blockId` inside [fragment] from `[oldPrefix]-*` to
/// `[newPrefix]-*` without re-parsing HTML or evaluating lazy heading slugs.
ResolvedHtmlFragment rebindResolvedHtmlFragmentIds(
  ResolvedHtmlFragment fragment,
  String oldPrefix,
  String newPrefix,
) {
  if (oldPrefix == newPrefix || fragment.blocks.isEmpty) {
    return fragment;
  }
  final String oldDash = '$oldPrefix-';
  final int oldDashLen = oldDash.length;
  String mapId(String id) =>
      id.startsWith(oldDash) ? '$newPrefix-${id.substring(oldDashLen)}' : id;

  final List<MarkdownBlockNode> blocks = fragment.blocks;
  List<MarkdownBlockNode>? out;
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode b = blocks[i];
    final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(b, mapId);
    if (!identical(rebound, b)) {
      out ??= List<MarkdownBlockNode>.of(blocks);
      out[i] = rebound;
    }
  }
  if (out == null) {
    return fragment;
  }
  return withResolvedHtmlFragmentBlocks(fragment, _freezeBlocks(out));
}

/// Re-registers carried non-explicit HTML headings inside [fragment] onto the
/// new parse's lazy [HeadingSlugBatch] and notifies [onHeadingCreated] for
/// every carried heading without re-parsing HTML or resolving slugs early.
({ResolvedHtmlFragment fragment, bool allHeadingsSlugSafe})
rebindCarriedHtmlFragmentHeadings(
  ResolvedHtmlFragment fragment, {
  required MarkdownOptions options,
  required bool headingsStable,
  required HeadingSlugBatch Function() obtainSlugBatch,
  required void Function() onHeadingCreated,
}) {
  if (!fragment.hasHeadings || fragment.blocks.isEmpty) {
    return (fragment: fragment, allHeadingsSlugSafe: true);
  }
  bool allSafe = true;

  late final MarkdownBlockNode Function(MarkdownBlockNode) walkBlock;

  List<MarkdownBlockNode> walkList(List<MarkdownBlockNode> blocks) {
    List<MarkdownBlockNode>? out;
    for (int i = 0; i < blocks.length; i++) {
      final MarkdownBlockNode b = blocks[i];
      final MarkdownBlockNode updated = walkBlock(b);
      if (!identical(updated, b)) {
        out ??= List<MarkdownBlockNode>.of(blocks);
        out[i] = updated;
      }
    }
    return out == null ? blocks : _freezeBlocks(out);
  }

  walkBlock = (MarkdownBlockNode block) {
    if (block is! HeadingNode) {
      return switch (block) {
        HtmlBlockNode() ||
        FootnoteDefinitionNode() ||
        FootnoteSectionNode() => block,
        _ => rebuildContainerBlock(block, walkBlock),
      };
    }
    final HeadingNode updated = () {
      onHeadingCreated();
      final bool hasExplicit = headingHasExplicitId(block, options);
      if (hasExplicit) {
        return block;
      }
      if (!headingTakesGeneratedSlug(block, options)) {
        final String? slug = fixedHeadingSlug(
          options,
          explicitId: block.explicitId,
          hasExplicitId: false,
        );
        if (isHeadingSlugResolved(block) && block.slug == slug) {
          return block;
        }
        final HeadingNode rebound = createFrozenHeadingNode(
          blockId: block.blockId,
          level: block.level,
          text: block.text,
          slug: slug,
          explicitId: block.explicitId,
          children: block.children,
          isSetext: block.isSetext,
          span: block.span,
          contentIdentity: block.contentIdentity,
        );
        return carryHeadingSlugText(block, rebound);
      }
      if (!headingsStable) {
        allSafe = false;
      }
      final String? customSlugText = headingSlugTextOf(block);
      final HeadingNode rebound = createFrozenHeadingNode(
        blockId: block.blockId,
        level: block.level,
        text: block.text,
        slugBatch: customSlugText == null ? obtainSlugBatch() : null,
        explicitId: block.explicitId,
        children: block.children,
        isSetext: block.isSetext,
        span: block.span,
        contentIdentity: headingsStable ? block.contentIdentity : null,
      );
      return carryHeadingSlugText(block, rebound);
    }();
    return identical(updated, block)
        ? block
        : carryRunAttachment(block, updated);
  };

  final List<MarkdownBlockNode> updatedBlocks = walkList(fragment.blocks);
  if (identical(updatedBlocks, fragment.blocks)) {
    return (fragment: fragment, allHeadingsSlugSafe: allSafe);
  }
  return (
    fragment: withResolvedHtmlFragmentBlocks(fragment, updatedBlocks),
    allHeadingsSlugSafe: allSafe,
  );
}

/// Collects the ordered [HeadingNode.slug] values from [fragment] in document
/// order. Evaluates lazy heading slugs only when called.
List<String?> collectResolvedHtmlHeadingSlugs(ResolvedHtmlFragment? fragment) {
  if (fragment == null || !fragment.hasHeadings || fragment.blocks.isEmpty) {
    return const <String?>[];
  }
  final List<String?> out = <String?>[];
  void walk(List<MarkdownBlockNode> blocks) {
    for (int i = 0; i < blocks.length; i++) {
      final MarkdownBlockNode b = blocks[i];
      if (b is HeadingNode) {
        out.add(b.slug);
        continue;
      }
      if (!holdsChildBlockLists(b)) {
        continue;
      }
      for (final List<MarkdownBlockNode> list in childBlockListsOf(b)) {
        walk(list);
      }
    }
  }

  walk(fragment.blocks);
  return out;
}

/// Computes a structural hash over the ordered [HeadingNode.slug] values inside
/// [fragment].
int hashResolvedHtmlHeadingSlugs(ResolvedHtmlFragment fragment) {
  final List<String?> slugs = collectResolvedHtmlHeadingSlugs(fragment);
  return Object.hashAll(slugs);
}

/// Compares the ordered [HeadingNode.slug] values of two pre-resolved HTML
/// fragments, short-circuiting without touching lazy slugs when neither
/// fragment contains headings.
bool sameResolvedHtmlHeadingSlugs(
  ResolvedHtmlFragment? a,
  ResolvedHtmlFragment? b,
) {
  final bool aHas = a != null && a.hasHeadings;
  final bool bHas = b != null && b.hasHeadings;
  if (!aHas && !bHas) {
    return true;
  }
  if (aHas != bHas) {
    return false;
  }
  final List<String?> aSlugs = collectResolvedHtmlHeadingSlugs(a);
  final List<String?> bSlugs = collectResolvedHtmlHeadingSlugs(b);
  if (aSlugs.length != bSlugs.length) {
    return false;
  }
  for (int i = 0; i < aSlugs.length; i++) {
    if (aSlugs[i] != bSlugs[i]) {
      return false;
    }
  }
  return true;
}

/// Whether the end tag of the raw-text element named [lowerName] begins
/// at [lt] of [html]: `</`, [lowerName] without regard to ASCII case, and
/// white space, `/` or `>`, as HTML5's "appropriate end tag" ends a
/// raw-text state.
bool _isRawTextEndTagAt(String html, int lt, String lowerName) {
  final int after = lt + 2 + lowerName.length;
  if (after >= html.length ||
      html.codeUnitAt(lt + 1) != 0x2F ||
      !_matchesAsciiIgnoreCase(html, lt + 2, lowerName)) {
    return false;
  }
  final int cu = html.codeUnitAt(after);
  return isHtmlAsciiWhitespace(cu) || cu == 0x2F || cu == 0x3E;
}

/// Where the RCDATA or RAWTEXT text of the element named [lowerName] that
/// begins at [from] of [html] ends: at the `<` of its end tag
/// ([_isRawTextEndTagAt]), or the end of [html].
int _rawTextEnd(String html, int from, String lowerName) {
  int lt = html.indexOf('</', from);
  while (lt != -1) {
    if (_isRawTextEndTagAt(html, lt, lowerName)) {
      return lt;
    }
    lt = html.indexOf('</', lt + 2);
  }
  return html.length;
}

/// The states of HTML5's script data reading that [_scriptDataEnd] tells
/// apart: the script data state; its escaped state with the escaped dash
/// and escaped dash dash states; and its double escaped state with the
/// double escaped dash, dash dash and less-than sign states.
const int _scriptData = 0;
const int _scriptEscaped = 1;
const int _scriptEscapedDash = 2;
const int _scriptEscapedDashDash = 3;
const int _scriptDoubleEscaped = 4;
const int _scriptDoubleEscapedDash = 5;
const int _scriptDoubleEscapedDashDash = 6;
const int _scriptDoubleEscapedLessThan = 7;

/// Where the script data that begins at [from] of [html] ends: at the `<`
/// of the first `</script` followed by white space, `/` or `>` that HTML5's
/// script data states reach outside double escaped text, or the end of
/// [html].
///
/// `<!--` escapes the text, and in escaped text `<script` followed by white
/// space, `/` or `>` double escapes it, so a `</script>` there is text,
/// until `</script` followed by white space, `/` or `>` ends the double
/// escape and `-->` the escape.
int _scriptDataEnd(String html, int from) {
  const String name = 'script';
  final int len = html.length;
  int state = _scriptData;
  int i = from;
  while (i < len) {
    final int cu = html.codeUnitAt(i);
    switch (state) {
      case _scriptData:
        if (cu == 0x3C) {
          if (_isRawTextEndTagAt(html, i, name)) {
            return i;
          }
          if (html.startsWith('<!--', i)) {
            state = _scriptEscapedDashDash;
            i += 4;
            continue;
          }
        }
        i++;
      case _scriptEscaped || _scriptEscapedDash || _scriptEscapedDashDash:
        if (cu == 0x2D) {
          state = state == _scriptEscaped
              ? _scriptEscapedDash
              : _scriptEscapedDashDash;
          i++;
        } else if (cu == 0x3C) {
          if (_isRawTextEndTagAt(html, i, name)) {
            return i;
          }
          final (int next, bool doubled) = _scriptEscapeNameAt(html, i + 1);
          state = doubled ? _scriptDoubleEscaped : _scriptEscaped;
          i = next;
        } else {
          state = cu == 0x3E && state == _scriptEscapedDashDash
              ? _scriptData
              : _scriptEscaped;
          i++;
        }
      case _scriptDoubleEscaped ||
          _scriptDoubleEscapedDash ||
          _scriptDoubleEscapedDashDash:
        if (cu == 0x2D) {
          state = state == _scriptDoubleEscaped
              ? _scriptDoubleEscapedDash
              : _scriptDoubleEscapedDashDash;
        } else if (cu == 0x3C) {
          state = _scriptDoubleEscapedLessThan;
        } else {
          state = cu == 0x3E && state == _scriptDoubleEscapedDashDash
              ? _scriptData
              : _scriptDoubleEscaped;
        }
        i++;
      default:
        // The double escaped less-than sign state.
        if (cu == 0x2F) {
          final (int next, bool named) = _scriptEscapeNameAt(html, i + 1);
          state = named ? _scriptEscaped : _scriptDoubleEscaped;
          i = next;
        } else {
          state = _scriptDoubleEscaped;
        }
    }
  }
  return len;
}

/// Reads the ASCII letters from [from] of [html], after a `<` in escaped
/// script data or a `</` in double escaped script data, and answers where
/// the reading goes on and whether they spell `script` (without regard to
/// ASCII case) followed by white space, `/` or `>`, which HTML5 reads
/// past. With no letter there, the reading goes on at [from].
(int, bool) _scriptEscapeNameAt(String html, int from) {
  final int len = html.length;
  int end = from;
  while (end < len && _isAsciiAlpha(html.codeUnitAt(end))) {
    end++;
  }
  if (end == from || end >= len) {
    return (end, false);
  }
  final int cu = html.codeUnitAt(end);
  if (isHtmlAsciiWhitespace(cu) || cu == 0x2F || cu == 0x3E) {
    return (
      end + 1,
      end - from == 6 && _matchesAsciiIgnoreCase(html, from, 'script'),
    );
  }
  return (end, false);
}

/// The state of HTML5's tokenizer that the text after a start tag is read
/// in.
enum HtmlTokenizerState {
  /// Markup: tags, comments and character references.
  data,

  /// Text with character references, to the element's end tag (`textarea`,
  /// `title`).
  rcdata,

  /// Text as written, to the element's end tag (`style`, `xmp`, `iframe`,
  /// `noembed`, `noframes`).
  rawtext,

  /// A script's text, to its end tag outside escaped text.
  scriptData,

  /// Text as written, to the end of the input (`plaintext`).
  plaintext,
}

/// The tokenizer state a start tag of the HTML element whose tag id is
/// [tagId] switches to: the one answer, read wherever the tree builder
/// takes a start tag.
///
/// `textarea` and `title` switch to [HtmlTokenizerState.rcdata]; `style`,
/// `xmp`, `iframe`, `noembed` and `noframes` to
/// [HtmlTokenizerState.rawtext]; `script` to
/// [HtmlTokenizerState.scriptData]; `plaintext` to
/// [HtmlTokenizerState.plaintext]. Scripting is off, so `noscript` holds
/// markup. In foreign content ([inForeignContent]) and for every other tag
/// the state stays [HtmlTokenizerState.data].
HtmlTokenizerState tokenizerStateAfter(
  int tagId, {
  required bool inForeignContent,
}) {
  if (inForeignContent || tagId >= _HtmlTag.values.length) {
    return HtmlTokenizerState.data;
  }
  return switch (_HtmlTag.values[tagId]) {
    _HtmlTag.textarea || _HtmlTag.title => HtmlTokenizerState.rcdata,
    _HtmlTag.style ||
    _HtmlTag.xmp ||
    _HtmlTag.iframe ||
    _HtmlTag.noembed ||
    _HtmlTag.noframes => HtmlTokenizerState.rawtext,
    _HtmlTag.script => HtmlTokenizerState.scriptData,
    _HtmlTag.plaintext => HtmlTokenizerState.plaintext,
    _ => HtmlTokenizerState.data,
  };
}

/// The SVG and MathML names the tree builder reads ([HtmlTreeBuilder]),
/// which the element model does not hold: each has the same id in every
/// table, the one after the model's ids at its place in this list.
const List<String> _builderForeignNames = <String>[
  'foreignObject',
  'desc',
  'mi',
  'mo',
  'mn',
  'ms',
  'mtext',
  'annotation-xml',
  'mglyph',
  'malignmark',
  'selectedcontent',
];

/// The ids of [_builderForeignNames], by name.
final Map<String, int> _builderForeignIds = <String, int>{
  for (int i = 0; i < _builderForeignNames.length; i++)
    _builderForeignNames[i]: _HtmlTag.values.length + i,
};

/// The id of the first name a table interns: past the element model's and
/// [_builderForeignNames]'.
final int _firstInternedTagId =
    _HtmlTag.values.length + _builderForeignNames.length;

/// The ids of the names of [_builderForeignNames], which the tree builder
/// compares tag ids with.
final int _foreignObjectId = _builderForeignIds['foreignObject']!;
final int _descId = _builderForeignIds['desc']!;
final int _miId = _builderForeignIds['mi']!;
final int _moId = _builderForeignIds['mo']!;
final int _mnId = _builderForeignIds['mn']!;
final int _msId = _builderForeignIds['ms']!;
final int _mtextId = _builderForeignIds['mtext']!;
final int _annotationXmlId = _builderForeignIds['annotation-xml']!;
final int _mglyphId = _builderForeignIds['mglyph']!;
final int _malignmarkId = _builderForeignIds['malignmark']!;
final int _selectedcontentId = _builderForeignIds['selectedcontent']!;

/// The names of the elements of one [HtmlTree] by tag id: the element
/// model's names, the SVG and MathML names the tree builder reads
/// ([_builderForeignNames]), each at an id every table shares, and the
/// other names, each interned to an id above those the first time the
/// tree meets it.
///
/// Each tree carries its own table, so a parse interns nothing another
/// parse sees; a table that meets no other name allocates nothing.
final class HtmlTagNames {
  /// Creates a table holding only the element model's names and
  /// [_builderForeignNames].
  HtmlTagNames();

  Map<String, int>? _unknownIds;
  List<String>? _unknownNames;

  /// The tag id of the element named [lowerName], a name as the tokenizer
  /// reads it, interning it when neither the element model nor
  /// [_builderForeignNames] holds it.
  int idOf(String lowerName) {
    assert(() {
      _htmlTagNameLookups.current?.count++;
      return true;
    }());
    final _HtmlTag? known = _knownHtmlTagAt(lowerName, 0, lowerName.length);
    if (known != null) {
      return known.index;
    }
    final int? foreign = _builderForeignIds[lowerName];
    if (foreign != null) {
      return foreign;
    }
    final List<String> unknownNames = _unknownNames ??= <String>[];
    return (_unknownIds ??= <String, int>{})[lowerName] ??= () {
      unknownNames.add(lowerName);
      return _firstInternedTagId + unknownNames.length - 1;
    }();
  }

  /// The name of the element whose tag id is [tagId].
  String nameOf(int tagId) {
    final int known = _HtmlTag.values.length;
    if (tagId < known) {
      return _HtmlTag.values[tagId].tagName;
    }
    final int interned = tagId - _firstInternedTagId;
    return interned < 0
        ? _builderForeignNames[tagId - known]
        : _unknownNames![interned];
  }

  /// How many names the table interned: those neither the element model
  /// nor [_builderForeignNames] holds.
  @visibleForTesting
  int get debugInternedCount => _unknownNames?.length ?? 0;
}

final DebugCounterSlot<DebugStepCount> _htmlTagNameLookups =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of tag
/// names looked up by name ([HtmlTagNames.idOf]) inside [action]: the tree
/// builder takes the id of a name of the element model from its token, so
/// it looks up only the names the model does not hold. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countHtmlTagNameLookups<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlTagNameLookups.run(counter, action);
  return (result, counter.count);
}

/// The name of the element whose tag id is [tagId] in [names], the table of
/// the tree that holds it.
String htmlTagNameOf(int tagId, HtmlTagNames names) => names.nameOf(tagId);

/// The namespace of an [HtmlElement].
enum HtmlNamespace {
  /// An HTML element.
  html,

  /// An element of SVG content.
  svg,

  /// An element of MathML content.
  mathml,
}

/// The bit of a node's footnote flags set when the node was created (or had text
/// appended to it) while feeding the footnote section.
const int _createdInFootnoteBit = 1;

/// The bit of a node's footnote flags set when an element opened before the
/// footnote section was popped or closed while feeding the footnote section.
const int _closedInFootnoteBit = 2;

/// Copies the footnote-origin flags of [from] onto [to].
void copyHtmlFootnoteFlags(HtmlNode from, HtmlNode to) {
  to._footnoteFlags = from._footnoteFlags;
}

/// A node of the tree [buildHtmlTree] builds: an [HtmlElement], an
/// [HtmlText], or the marker of a tag met past one of the HTML depth bounds
/// ([debugHtmlSkippedTagOf] reads one), which stands in the children of the
/// element that holds it, in document order with the other nodes.
///
/// [literalStart] and [literalEnd] are offsets into the HTML text the tree
/// is built from, the block's literal, and [startLineDelta] and
/// [endLineDelta] the lines of the literal they are on; a node's span in the
/// source maps through these offsets. They are recorded when the tree is
/// built with `trackSpans`, and are zero otherwise.
sealed class HtmlNode {
  HtmlNode({
    required this.literalStart,
    required this.literalEnd,
    required this.startLineDelta,
    required this.endLineDelta,
  });

  /// The offset in the literal where the node begins.
  final int literalStart;

  /// The offset in the literal just past the node.
  int literalEnd;

  /// The line of the literal the node begins on.
  final int startLineDelta;

  /// The line of the literal the node ends on.
  int endLineDelta;

  /// Footnote-section provenance bits ([_createdInFootnoteBit],
  /// [_closedInFootnoteBit]).
  int _footnoteFlags = 0;

  /// The element whose [HtmlElement.children] hold the node, while one
  /// does, or will once the foster list that holds it is spliced.
  HtmlElement? _parent;

  /// The open `table` whose foster list holds the node, while one does: the
  /// node goes into [_parent]'s children just before that table when the
  /// list is spliced.
  HtmlElement? _fosteredBefore;
}

/// An element of an [HtmlTree].
///
/// The children of a `template` element are its template contents.
final class HtmlElement extends HtmlNode {
  HtmlElement(
    this.tagId,
    this.attrs, {
    this.namespace = HtmlNamespace.html,
    super.literalStart = 0,
    super.literalEnd = 0,
    super.startLineDelta = 0,
    super.endLineDelta = 0,
    int? startTagEnd,
    bool isMarkdownOrigin = false,
    MarkdownInlineNode? mdOrigin,
    bool isMdAtom = false,
  }) : _startTagEnd = startTagEnd ?? literalEnd,
       _isMarkdownOrigin = isMarkdownOrigin,
       _mdOrigin = mdOrigin,
       _isMdAtom = isMdAtom;

  /// The element's tag id, whose name [htmlTagNameOf] answers through the
  /// tree's [HtmlTree.names]. The name of an SVG element is in the case
  /// HTML5's SVG tag-name adjustments give it (`foreignObject`).
  final int tagId;

  /// The element's attributes in source order, the first of a repeated name
  /// kept, as [readHtmlTag] reads them; on an SVG or MathML element, with
  /// the names HTML5's SVG and MathML attribute adjustments give them
  /// (`viewBox`, `definitionURL`). [sanitizeHtmlTree] sets the attributes
  /// it keeps in their place.
  List<HtmlAttribute> attrs;

  /// The element's namespace.
  final HtmlNamespace namespace;

  /// End offset of the opening start tag (equal to [literalStart] when the
  /// element was reconstructed without a source start tag).
  final int _startTagEnd;

  /// Start offset of the explicit source closing tag, or `-1` when closed
  /// implicitly by an enclosing tag or block end.
  int _endTagStart = -1;

  /// Whether this element represents a Markdown-origin block/inline node
  /// rather than a raw HTML tag (exempt from HTML depth caps).
  final bool _isMarkdownOrigin;

  /// Original Markdown inline AST node represented by this element when built
  /// from an open Markdown block, or `null` for raw HTML elements.
  final MarkdownInlineNode? _mdOrigin;

  /// Whether this element is an atomic Markdown inline leaf carrier.
  final bool _isMdAtom;

  /// The element's children in document order.
  List<HtmlNode> get children {
    if (_pendingChildren) {
      if (_movedFrom != null) {
        _takeMovedChildren();
      } else {
        _takeTail();
      }
    }
    return _children;
  }

  /// Whether children no reader has asked for yet are pending, from
  /// [_movedFrom] or [_tailFrom].
  bool _pendingChildren = false;

  /// How many children the element holds, with no child taken.
  int get _childCount {
    final HtmlElement? moved = _movedFrom;
    return moved != null ? moved._childCount : _children.length + _tailCount;
  }

  /// The child at [index], taking from the children gained after a
  /// convergence ([_tailFrom]) that one child alone, the same node each
  /// time it is asked for.
  HtmlNode _childAt(int index) {
    if (_movedFrom != null) {
      return children[index];
    }
    final int own = _children.length;
    if (index < own || _tailFrom == null) {
      return _children[index];
    }
    final int at = index - own;
    final Map<int, HtmlNode> taken = _tailTaken ??= <int, HtmlNode>{};
    return taken[at] ??= _tailNode(at);
  }

  /// The children as a flow list reads them: [children], or, while the
  /// children gained after a convergence are not taken, a view that takes
  /// each one a reader asks for ([_childAt]).
  List<HtmlNode> get _flowChildren =>
      _tailFrom == null ? children : _TailedChildren(this);

  /// The children the element holds; a resumed run's copy of an open
  /// element takes a list of its own made at once ([HtmlTreeBuilder.resumeRun]).
  List<HtmlNode> _children = <HtmlNode>[];

  /// What the element a Markdown block's parse-form tag opened in a run
  /// records ([_MarkdownBlockMark]), or `null` for any other element.
  _MarkdownBlockMark? _blockMark;

  /// The memo a fold conversion recorded for the element, a unit of a
  /// run's tree ([_FoldUnitMemo]).
  _FoldUnitMemo? _foldMemo;

  /// What a sanitizer walk that writes no node made of the element's
  /// children ([carryHtmlFilterRecord]), read and written through
  /// [htmlFilterRecordOf] and [setHtmlFilterRecord].
  Object? _filterRecord;

  /// For an element whose flow a run's conversion records ([_ElementFlow]):
  /// the list ancestry under which the list nesting left it as it is
  /// ([nestResolvedHtmlLists]), or `null`.
  ListAncestry? get _nestedAs => _flowFacts?.nestedAs;
  set _nestedAs(ListAncestry? value) => _flowFacts?.nestedAs = value;

  /// For a moved copy of a closed element ([_shiftedSubtreeCopy]) whose
  /// children no reader has asked for yet: the element whose children the
  /// copy's are, moved by [_movedBy] and [_movedLines]. The copy's children
  /// are made the first time they are read, so a moved subtree nobody
  /// descends into costs one node.
  HtmlElement? _movedFrom;
  int _movedBy = 0;
  int _movedLines = 0;

  /// For such a copy of an element of a tree a sanitizer walk under this
  /// sanitizer's rules left as it is, the sanitizer: the copies of the
  /// children are left as they are too ([_shiftedSubtreeCopy]).
  HtmlInsertionSanitizer? _movedClean;

  /// Whether the element was open at a boundary where its run's builder
  /// took a state ([HtmlTreeBuilder.captureRunState]): a later run resumed
  /// from that state holds a copy of it that shares its children, so the
  /// conversion of its children records what they converted to
  /// ([_FlowRecord]).
  bool get _spine => _flowFacts?.spine ?? false;
  set _spine(bool value) {
    if (value || _flowFacts != null) {
      (_flowFacts ??= _ElementFlow()).spine = value;
    }
  }

  /// [_spine], [_flowRecord], [_flowSplice] and [_standsFor], which few
  /// elements hold, kept apart so an element holds one field for them.
  _ElementFlow? _flowFacts;

  /// What the conversion of the element's children as one flow list
  /// recorded, for a [_spine] element.
  _FlowRecord? get _flowRecord => _flowFacts?.record;
  set _flowRecord(_FlowRecord? value) {
    if (value != null || _flowFacts != null) {
      (_flowFacts ??= _ElementFlow()).record = value;
    }
  }

  /// For a copy a resumed run made of an element open in its state: which
  /// of its children are those of the element it copies, and of the
  /// element whose children it took after a convergence, so its conversion
  /// reads what those converted to ([_FlowSplice]). The conversion takes it.
  _FlowSplice? get _flowSplice => _flowFacts?.splice;
  set _flowSplice(_FlowSplice? value) {
    if (value != null || _flowFacts != null) {
      (_flowFacts ??= _ElementFlow()).splice = value;
    }
  }

  /// For a copy a step after the builder made of an element open on a
  /// run's spine (the list nesting, the root image wrap), with the same
  /// number of children: that element, whose record the copy's conversion
  /// records too, as a later run resumed from a state holding that element
  /// reads it.
  HtmlElement? get _standsFor => _flowFacts?.standsFor;
  set _standsFor(HtmlElement? value) {
    if (value != null || _flowFacts != null) {
      (_flowFacts ??= _ElementFlow()).standsFor = value;
    }
  }

  /// Cached 64-child heading text chunks recorded on a [_spine] heading.
  _HeadingTextRecord? get _headingTextRecord => _flowFacts?.headingText;
  set _headingTextRecord(_HeadingTextRecord? value) {
    if (value != null || _flowFacts != null) {
      (_flowFacts ??= _ElementFlow()).headingText = value;
    }
  }

  /// For an element a run that converged ended with
  /// ([HtmlTreeBuilder.endRunConverged]): the element of the previous run
  /// whose children from [_tailStart] on, [_tailCount] of them, come after
  /// the element's own, moved by [_tailBy] and [_tailLines] (copies with
  /// [_tailClean] as [_shiftedSubtreeCopy] makes them, or the same nodes
  /// with no move), until a reader asks for them: a subtree the conversion
  /// and the sanitizer take from records is never read.
  HtmlElement? get _tailFrom => _tail?.from;
  set _tailFrom(HtmlElement? value) => _tailFacts.from = value;
  int get _tailStart => _tail?.start ?? 0;
  set _tailStart(int value) => _tailFacts.start = value;
  int get _tailCount => _tail?.count ?? 0;
  set _tailCount(int value) => _tailFacts.count = value;
  int get _tailBy => _tail?.by ?? 0;
  set _tailBy(int value) => _tailFacts.by = value;
  int get _tailLines => _tail?.lines ?? 0;
  set _tailLines(int value) => _tailFacts.lines = value;
  HtmlInsertionSanitizer? get _tailClean => _tail?.clean;
  set _tailClean(HtmlInsertionSanitizer? value) => _tailFacts.clean = value;

  /// The facts of [_tailFrom], kept apart so an element holds one field
  /// for them.
  _ChildTail? _tail;
  _ChildTail get _tailFacts => _tail ??= _ChildTail();

  /// The children of [_tailFrom] a reader asked for one at a time, by
  /// their place after the element's own.
  Map<int, HtmlNode>? get _tailTaken => _tail?.taken;
  set _tailTaken(Map<int, HtmlNode>? value) => _tailFacts.taken = value;

  /// How many elements, this one's [_tailFrom] among them, stand between
  /// this one and an element that holds the children it reads.
  int get _tailDepth => _tail?.depth ?? 0;
  set _tailDepth(int value) => _tailFacts.depth = value;

  HtmlNode _tailNode(int at) {
    final HtmlNode child = _tailFrom!._childAt(_tailStart + at);
    final HtmlNode moved = _tailBy == 0 && _tailLines == 0
        ? child
        : _shiftedSubtreeCopy(child, _tailBy, _tailLines, clean: _tailClean);
    moved._parent = this;
    return moved;
  }

  static const int _maxTailDepth = 8;

  void _takeTail() {
    final Map<int, HtmlNode>? taken = _tailTaken;
    for (int at = 0; at < _tailCount; at++) {
      _children.add(taken?[at] ?? _tailNode(at));
    }
    _tail = null;
    _pendingChildren = false;
  }

  void _takeMovedChildren() {
    final HtmlElement from = _movedFrom!;
    _movedFrom = null;
    _pendingChildren = false;
    final HtmlInsertionSanitizer? clean = _movedClean;
    _movedClean = null;
    for (final HtmlNode child in from.children) {
      final HtmlNode copy = _shiftedSubtreeCopy(
        child,
        _movedBy,
        _movedLines,
        clean: clean,
      );
      copy._parent = this;
      _children.add(copy);
    }
  }

  /// Whether the element is on the builder's stack of open elements.
  bool _open = false;

  /// While [HtmlTreeBuilder.resumeRun] copies the elements open in a state
  /// it places, the copy it made of this element, which it reads for each
  /// child it copies; `null` otherwise.
  HtmlElement? _resumeCopy;

  /// The element's place in the order of the builder's stack of open
  /// elements, which the entries past the depth bounds share: an entry
  /// above another has a greater number, and a copy the adoption agency
  /// puts next to an element takes that element's number.
  int _seq = 0;

  /// For an open `table`, the nodes fostered before it, in order, which
  /// the builder splices into the table's parent in one step.
  List<HtmlNode>? _fostered;

  /// The value of the attribute named [lowerName], or `null` when the
  /// element has none.
  String? attr(String lowerName) {
    for (final HtmlAttribute attribute in attrs) {
      if (attribute.name == lowerName) {
        return attribute.value;
      }
    }
    return null;
  }
}

/// A run of text of an [HtmlTree]: the characters HTML5 inserts one after
/// another into the same place, merged into one node as "insert a
/// character" merges them.
final class HtmlText extends HtmlNode {
  HtmlText(
    String text, {
    super.literalStart = 0,
    super.literalEnd = 0,
    super.startLineDelta = 0,
    super.endLineDelta = 0,
    Object? mdOrigin,
  }) : _text = text,
       _mdOrigin = mdOrigin;

  String _text;

  /// Original [TextNode] (or `List<TextNode>` when text nodes were joined)
  /// carried by an open-block tree; `null` for raw HTML blocks.
  Object? _mdOrigin;

  /// The text appended since [text] was last read, which [text] joins once.
  StringBuffer? _more;

  /// The node's text, decoded.
  String get text {
    final StringBuffer? more = _more;
    if (more != null) {
      _text = more.toString();
      _more = null;
    }
    return _text;
  }

  void _append(String more) {
    (_more ??= StringBuffer(_text)).write(more);
  }
}

/// Package-internal: writes the opening of [alert] as the HTML export
/// writes it, up to and including its title paragraph and the line feed
/// after it.
void writeAlertStartHtml(StringBuffer out, AlertNode alert) {
  out
    ..write('<div class="markdown-alert markdown-alert-')
    ..write(alert.kind.name)
    ..write('">\n<p class="markdown-alert-title">');
  writeEscapedHtml(out, alert.title);
  out.write('</p>\n');
}

/// The elements [tree]'s root holds: the top level GitHub draws an alert
/// at. An element's parent link is no guide, since the sanitizer shares
/// the children of an element it unwraps with the tree it returns.
Set<HtmlElement> _rootElementsOf(HtmlTree tree) =>
    Set<HtmlElement>.identity()
      ..addAll(tree.root.children.whereType<HtmlElement>());

/// The marker line of an alert under [MarkdownAlertPlacement.topLevel],
/// which the alert's parse form leaves out: GitHub draws an alert only from
/// a blockquote its HTML leaves at the top level, and any other keeps the
/// line as the text its first paragraph starts with.
@immutable
final class AlertMarkerLine {
  /// Creates the record of an alert's marker line.
  const AlertMarkerLine({
    required this.marker,
    required this.hardBreak,
    required this.continues,
    required this.markerSpan,
    required this.lineSpan,
  });

  /// The marker as written (`[!note]`).
  final String marker;

  /// Whether two or more spaces end the marker line, so the break after it
  /// is a hard one.
  final bool hardBreak;

  /// Whether the alert's first child is the paragraph the marker line
  /// starts, so the marker and its line break lead that paragraph's
  /// content; otherwise the marker is a paragraph of its own.
  final bool continues;

  /// The span of the marker, and of its whole line.
  final SourceSpan markerSpan;
  final SourceSpan lineSpan;

  /// The inline nodes the blockquote's first paragraph starts with: the
  /// marker as text, then the line break after it when [continues], which
  /// spans the line feed ending [lineSpan], as a break the inline parser
  /// reads does.
  List<MarkdownInlineNode> get inlines {
    final TextNode text = TextNode(marker, span: markerSpan);
    if (!continues) {
      return <MarkdownInlineNode>[text];
    }
    final SourceSpan lineFeed = createUncheckedSpan(
      startOffset: lineSpan.endOffset - 1,
      endOffset: lineSpan.endOffset,
      startLine: lineSpan.startLine,
      endLine: lineSpan.startLine,
    );
    return <MarkdownInlineNode>[
      text,
      if (hardBreak)
        HardBreakNode(span: lineFeed)
      else
        SoftBreakNode(span: lineFeed),
    ];
  }

  /// This record in a source with [offsetDelta] more code units and
  /// [lineDelta] more lines before it.
  AlertMarkerLine shifted(int offsetDelta, int lineDelta) =>
      offsetDelta == 0 && lineDelta == 0
      ? this
      : AlertMarkerLine(
          marker: marker,
          hardBreak: hardBreak,
          continues: continues,
          markerSpan: markerSpan.shift(offsetDelta, lineDelta),
          lineSpan: lineSpan.shift(offsetDelta, lineDelta),
        );
}

/// Whether [element] stands for a back reference of a footnote definition
/// ([_MarkdownBlockMark.backref]), which no node of the tree's conversion
/// holds: the definition's node counts them.
bool _isBackref(HtmlElement element) => (element._blockMark?.backref ?? 0) > 0;

/// The Markdown block [element] stands for whole
/// ([_MarkdownBlockMark.carrier]), whose content the element does not hold;
/// `null` for any other element.
MarkdownBlockNode? _wholeMarkdownBlockOf(HtmlElement element) {
  final _MarkdownBlockMark? mark = element._isMarkdownOrigin
      ? element._blockMark
      : null;
  return mark != null && mark.carrier ? mark.block : null;
}

/// What an element a Markdown block's parse-form tag opened in a run of the
/// document stream records: the block, and how the element maps back to it
/// ([convertFoldRunTree]).
final class _MarkdownBlockMark {
  _MarkdownBlockMark(
    this.block, {
    this.carrier = false,
    this.prefixCount = 0,
    this.seededIn,
    this.isSectionList = false,
    this.firstFragment = false,
    this.leadsWithLineFeed = false,
    this.alertMarker,
    this.backref = 0,
    this.leadsWithSpace = false,
    this.endsDefinition,
  });

  /// The Markdown block the element's start tag came from.
  final MarkdownBlockNode block;

  /// Whether something the block fed closed the element before the block's
  /// own end tag (a raw `<div>` inside a paragraph closes its `p`): the
  /// content fed after that went elsewhere, so the element holds only part
  /// of the block and does not stand for it whole.
  bool closedBeforeEnd = false;

  /// Whether [block]'s own node reads its raw tags as the document does
  /// ([HtmlTreeBuilder._feedLeafContent]).
  bool readsAlone = true;

  /// Whether the element stands for [block] whole: an atomic element token,
  /// or a block whose fed content holds nothing but its own Markdown nodes,
  /// so the element keeps none of it.
  bool carrier;

  /// For a container the run was seeded with, how many of its children come
  /// before the child that holds the run's start: they were never fed, and
  /// the container's node keeps them as they are.
  final int prefixCount;

  /// For a container the run was seeded with, the record of the container
  /// around it, which the run was seeded with too; `null` for the outermost
  /// one, and for any element the run was not seeded with. The elements do
  /// not say: a filter that gives a tree new elements leaves
  /// [HtmlElement._parent] to the tree it read.
  final _MarkdownBlockMark? seededIn;

  /// How many of the first children of the container's node come from before
  /// the run: [prefixCount], or fewer or more when they hold the nodes of an
  /// earlier run, each of which may stand for several of the blocks. The
  /// conversion that makes the node writes it, and the export reads it.
  late int keptCount = prefixCount;

  /// Whether the element is the list a footnote section writes around its
  /// definitions.
  final bool isSectionList;

  /// For a Markdown container's element, whether the parse form wrote a
  /// line feed right after its start tag, as cmark-gfm writes one after
  /// every container's tag but a tight item's whose first child is a
  /// paragraph: the export writes that line feed with the container's own
  /// tag when the container holds a run. A run that starts inside a
  /// container builds that container's element itself, and a run resumed
  /// from a state maps at the root, so the element the export reads this
  /// from is never a moved copy ([_shiftedSubtreeCopy]); a moved copy
  /// carries it with the rest of the mark.
  final bool leadsWithLineFeed;

  /// For an alert's element under [MarkdownAlertPlacement.topLevel], the
  /// marker line its parse form leaves out, which the blockquote it is
  /// where the tree does not leave it at the top level starts with.
  final AlertMarkerLine? alertMarker;

  /// Whether the element is the empty one that marks where the first
  /// fragment of [block], a tight item's paragraph whose content left the
  /// node it started in, starts: no block of its own, the inline content
  /// after it up to the next block maps to [block]'s own node.
  final bool firstFragment;

  /// For the empty `a` that stands for a back reference of [block], a
  /// footnote definition, the number of the reference it leads to, from 1;
  /// 0 for any other element. GitHub's tree construction reads the back
  /// references with the definition's content, so a raw tag the definition
  /// leaves open takes them too.
  final int backref;

  /// Whether the export writes a space before the back reference the
  /// element stands for.
  final bool leadsWithSpace;

  /// For the last paragraph of a footnote definition, the definition, whose
  /// back references a carrier writes after the paragraph's content: it
  /// holds no children, so not the element that stands for them.
  final FootnoteDefinitionNode? endsDefinition;
}

/// What the conversion of one unit of a run's tree (a Markdown part, or a
/// block element at a fold list's level) appended and what it changed,
/// recorded on the unit's element, which never changes once closed: a
/// later conversion of a tree that shares the element, in the same
/// context, appends the same parts ([_HtmlAstBuilder._foldUnitFromMemo]).
///
/// The context is the active inline-wrapper chain, the heading level a
/// heading group gives, and the list nesting around the unit; a list
/// item's tightness is the tree's own, written into the element the unit
/// is.
@immutable
final class _FoldUnitMemo {
  const _FoldUnitMemo({
    required this.admits,
    required this.parts,
    required this.units,
    required this.originals,
    required this.overLineEndFrom,
    required this.blocks,
    required this.inlines,
    required this.items,
    required this.itemsBefore,
    required this.capsItems,
    required this.maxUlDepth,
    required this.maxOlDepth,
    required this.hasHeadings,
    required this.hasCustomHeadingSlugs,
    required this.holdsIds,
    required this.headingElements,
    required this.wrappers,
    required this.headingLevel,
    required this.ulDepth,
    required this.olDepth,
    required this.enclosingListOrdered,
    required bool movable,
  }) : _movable = movable;

  /// Whether the unit admitted a node against the HTML budgets: only then
  /// does its memo stand where every open container holds its slot.
  final bool admits;
  final List<MarkdownBlockNode> parts;
  final List<bool> units;
  final List<bool> originals;

  /// The first of the last [parts] whose content goes on over the line feed
  /// added after the source ([_HtmlAstBuilder._isOverAddedLineEnd]); their
  /// number when none does.
  final int overLineEndFrom;
  final int blocks;
  final int inlines;

  /// The list items the unit admitted, after [itemsBefore] others.
  final int items;
  final int itemsBefore;

  /// Whether the list-item budget refused the unit one
  /// ([_HtmlAstBuilder._capsItems]).
  final bool capsItems;
  final int maxUlDepth;
  final int maxOlDepth;
  final bool hasHeadings;
  final bool hasCustomHeadingSlugs;

  /// Whether the unit holds a node whose id a conversion made, which a
  /// conversion that does not read this memo makes again.
  final bool holdsIds;
  final List<(Object, HtmlElement)> headingElements;
  final List<HtmlWrapperEntry> wrappers;
  final int? headingLevel;
  final int ulDepth;
  final int olDepth;
  final List<bool> enclosingListOrdered;

  /// Whether the memo stands for a moved copy of its unit: its parts are
  /// leaf blocks, which a move shifts whole. A part that holds blocks reads
  /// them, and the paths to the Markdown parts among them, at the offsets it
  /// was built at, so a moved copy of a unit that made one converts again.
  final bool _movable;

  /// Whether a memo of [parts] and [headingElements] stands for a moved
  /// copy of its unit ([_movable]).
  static bool _movableParts(
    List<MarkdownBlockNode> parts,
    List<(Object, HtmlElement)> headingElements,
  ) {
    // A heading element the unit bound is an element of the unit's subtree,
    // which a moved copy holds a copy of.
    if (headingElements.isNotEmpty) {
      return false;
    }
    for (final MarkdownBlockNode part in parts) {
      for (final List<MarkdownBlockNode> list in childBlockListsOf(part)) {
        if (list.isNotEmpty) {
          return false;
        }
      }
    }
    return true;
  }

  /// This memo for a copy of its unit moved by [offsetDelta] and
  /// [lineDelta]. Its parts are moved as the Markdown layer moves a block,
  /// their inline children read through the move.
  _FoldUnitMemo _shifted(int offsetDelta, int lineDelta) => _FoldUnitMemo(
    admits: admits,
    parts: List<MarkdownBlockNode>.unmodifiable(<MarkdownBlockNode>[
      for (final MarkdownBlockNode part in parts)
        part.shiftSpan(offsetDelta, lineDelta),
    ]),
    units: units,
    originals: originals,
    overLineEndFrom: overLineEndFrom,
    blocks: blocks,
    inlines: inlines,
    items: items,
    itemsBefore: itemsBefore,
    capsItems: capsItems,
    maxUlDepth: maxUlDepth,
    maxOlDepth: maxOlDepth,
    hasHeadings: hasHeadings,
    hasCustomHeadingSlugs: hasCustomHeadingSlugs,
    holdsIds: holdsIds,
    headingElements: headingElements,
    wrappers: wrappers,
    headingLevel: headingLevel,
    ulDepth: ulDepth,
    olDepth: olDepth,
    enclosingListOrdered: enclosingListOrdered,
    movable: true,
  );
}

/// The converter's state when the conversion of a unit began, which its
/// memo is recorded against ([_HtmlAstBuilder._endFoldUnit]).
final class _FoldUnitRecording {
  _FoldUnitRecording({
    required this.nestedIds,
    required this.nestedInMemos,
    required this.footnoteTouches,
    required this.outLength,
    required this.admittedSlots,
    required this.pendingSpaceSlots,
    required this.settled,
    required this.blockCount,
    required this.inlineCount,
    required this.itemCount,
    required this.capsItems,
    required this.headingElements,
    required this.maxUlDepth,
    required this.maxOlDepth,
    required this.hasHeadings,
    required this.hasCustomHeadingSlugs,
    required this.holdsIds,
    required this.wrappers,
    required this.headingLevel,
    required this.ulDepth,
    required this.olDepth,
    required this.enclosingListOrdered,
  });

  /// The nested ids made, and those made inside units whose memo was
  /// recorded, when the unit began.
  final int nestedIds;
  final int nestedInMemos;
  final int footnoteTouches;
  final int outLength;
  final int admittedSlots;
  final int pendingSpaceSlots;
  final bool settled;
  final int blockCount;
  final int inlineCount;
  final int itemCount;
  final bool capsItems;
  final int headingElements;
  final int maxUlDepth;
  final int maxOlDepth;
  final bool hasHeadings;
  final bool hasCustomHeadingSlugs;
  final bool holdsIds;
  final List<HtmlWrapperEntry> wrappers;
  final int? headingLevel;
  final int ulDepth;
  final int olDepth;
  final List<bool> enclosingListOrdered;
}

/// The facts of an [HtmlElement] open on a run's spine
/// ([HtmlElement._spine]).
final class _ElementFlow {
  bool spine = false;
  _FlowRecord? record;
  _FlowSplice? splice;
  HtmlElement? standsFor;
  ListAncestry? nestedAs;
  _HeadingTextRecord? headingText;

  /// How many of the element's children were read to tell whether it draws
  /// something, and the last of them: those before it draw nothing
  /// ([HtmlTreeBuilder._drawsInline]).
  int drawnRead = 0;
  HtmlNode? drawnLast;

  /// For an element a resumed run copied ([HtmlTreeBuilder.resumeRun]), the
  /// element it stands for: the element of the run the copy was made from,
  /// or that element's own origin.
  HtmlElement? origin;
}

/// [text] with each run of white space one space, and none at either end.
///
/// [text] is text of the tree, which reads a carriage return as a line feed.
String _collapseWhiteSpace(String text) {
  final StringBuffer out = StringBuffer();
  bool space = false;
  for (int i = 0; i < text.length; i++) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0C) {
      space = true;
    } else {
      if (space && out.isNotEmpty) {
        out.writeCharCode(0x20);
      }
      space = false;
      out.writeCharCode(cu);
    }
  }
  return out.toString();
}

/// The texts of 64 children of a heading element, side by side.
@immutable
final class _HeadingTextChunk {
  const _HeadingTextChunk({required this.slugText, required this.outlineText});

  final String slugText;
  final String? outlineText;
}

@immutable
final class _HeadingTextRecord {
  const _HeadingTextRecord({required this.wantOutline, required this.chunks});

  /// Whether each chunk holds an outline text.
  final bool wantOutline;
  final List<_HeadingTextChunk> chunks;
}

/// The facts of the children an [HtmlElement] takes from another after a
/// convergence ([HtmlElement._tailFrom]).
final class _ChildTail {
  HtmlElement? from;
  int start = 0;
  int count = 0;
  int by = 0;
  int lines = 0;
  HtmlInsertionSanitizer? clean;
  Map<int, HtmlNode>? taken;
  int depth = 0;
}

/// The children of an element whose children gained after a convergence
/// are not taken yet ([HtmlElement._tailFrom]), read one at a time.
final class _TailedChildren extends ListBase<HtmlNode> {
  _TailedChildren(this._element);

  final HtmlElement _element;

  @override
  int get length => _element._childCount;

  @override
  set length(int value) => throw UnsupportedError('the children are read only');

  @override
  HtmlNode operator [](int index) => _element._childAt(index);

  @override
  void operator []=(int index, HtmlNode value) =>
      throw UnsupportedError('the children are read only');
}

/// For [element], whose children after its own are those of an element of
/// a previous run not taken yet ([HtmlElement._tailFrom]): its own
/// children, that element, and the sanitizer whose walk left that
/// element's tree as it is, when there is one; `null` for any other
/// element.
///
/// When a resumed run copied [element] from another element and holds
/// that element's first children as they are ([_FlowSplice]), that element
/// and how many: `sharedFrom` and `shared`.
({
  List<HtmlNode> own,
  HtmlElement from,
  HtmlInsertionSanitizer? clean,
  HtmlElement? sharedFrom,
  int shared,
})?
htmlPendingTailOf(HtmlElement element) {
  final HtmlElement? from = element._tailFrom;
  if (from == null) {
    return null;
  }
  final _FlowSplice? splice = element._flowSplice;
  return (
    own: element._children,
    from: from,
    clean: element._tailClean,
    sharedFrom: splice?.prefixFrom,
    shared: splice?.prefixLength ?? 0,
  );
}

/// For [element], a copy a resumed run made of an open element whose
/// first children it holds as they are ([_FlowSplice]): that element and
/// how many of its children the copy shares; `null` for any other element.
({HtmlElement from, int shared})? htmlSharedPrefixOf(HtmlElement element) {
  final HtmlElement? from = element._flowSplice?.prefixFrom;
  if (from == null || element._tailFrom != null) {
    return null;
  }
  return (from: from, shared: element._flowSplice!.prefixLength);
}

/// How many children [element] holds, with no child taken.
int htmlChildCountOf(HtmlElement element) => element._childCount;

/// Makes [copy], a copy a step after the builder made of [element] with
/// children at the same places, stand for [element] in the conversion of
/// a run's tree ([HtmlElement._standsFor]).
void copyHtmlFlowFacts(HtmlElement element, HtmlElement copy) {
  if (!element._spine) {
    return;
  }
  copy
    .._spine = true
    .._standsFor = element._standsFor ?? element;
}

/// What the conversion of the children of an element open on a run's
/// spine as one flow list recorded ([_HtmlAstBuilder._convertFlowNodes]),
/// so that the conversion of a copy of the element that shares children
/// with it takes what those converted to in place of converting them again
/// ([_FlowSplice]).
///
/// A mark stands before a child where the converter's state is the list's
/// context alone: no inline content waits, no first fragment is pending,
/// every open container holds its slot, no white space waits for one, and
/// no budget refused a node. From a mark on, what the list converts to
/// depends on the children from the mark on, the context and the budgets'
/// room alone. Each mark holds the child's index, how many blocks the list
/// held there, and the budget, list-item and id counters the list used
/// from its start; each stretch before a mark, and the one after the last,
/// holds the deepest lists it entered and whether it made a heading.
final class _FlowRecord {
  _FlowRecord({
    required this.startIdx,
    required this.endIdx,
    required this.isTopLevel,
    required this.wrappers,
    required this.headingLevel,
    required this.ulDepth,
    required this.olDepth,
    required this.enclosingListOrdered,
  });

  /// The children the list read: from [startIdx] to [endIdx] inclusive.
  final int startIdx;
  final int endIdx;

  /// The context the list was converted in.
  final bool isTopLevel;
  final List<HtmlWrapperEntry> wrappers;
  final int? headingLevel;
  final int ulDepth;
  final int olDepth;
  final List<bool> enclosingListOrdered;

  /// The marks, as stretches of the marks of this record and of the
  /// records it took marks from ([_FlowMarks]), in child order: a list
  /// that takes another's children before and after the children it
  /// converted holds that list's marks there by reference.
  final List<_FlowMarks> _parts = <_FlowMarks>[];

  /// The marks of this record's own, read through a part of [_parts].
  final List<int> _index = <int>[];
  final List<int> _pos = <int>[];
  final List<int> _blocks = <int>[];
  final List<int> _inlines = <int>[];
  final List<int> _items = <int>[];
  final List<int> _nested = <int>[];
  final List<int> _admitted = <int>[];
  final List<int> _ul = <int>[];
  final List<int> _ol = <int>[];
  final List<bool> _headings = <bool>[];

  /// How many marks the record holds.
  int marks = 0;

  /// How many records stand between this one and the marks it holds by
  /// reference, at most.
  int _depth = 0;

  static const int _maxDepth = 8;

  /// What the stretch after the last mark reached.
  int finalUl = 0;
  int finalOl = 0;
  bool finalHeadings = false;

  /// Whether a stretch entered a list or made a heading.
  bool reaches = false;

  /// Whether any child in the recorded list was touched by the footnote
  /// section.
  bool sawFootnote = false;

  /// The element whose children the marks index.
  HtmlElement? owner;

  /// What the list converted to: the blocks of [out] from [outBase] on,
  /// [endPos] of them; and the counters at its end.
  List<MarkdownBlockNode> out = const <MarkdownBlockNode>[];
  int outBase = 0;
  int endPos = 0;

  /// The child list a node holds of [out]'s blocks, when the list is a
  /// container's children whole ([_HtmlAstBuilder._noteChildEnds]).
  List<MarkdownBlockNode>? view;

  /// Whether each of the list's blocks is a unit (bit 0), a node of the
  /// Markdown layer (bit 1) or one over the line feed added after the source
  /// (bit 2) ([_HtmlAstBuilder._flowFlags]).
  List<int> flags = const <int>[];
  int endBlocks = 0;
  int endInlines = 0;
  int endItems = 0;
  int endNested = 0;
  int endAdmitted = 0;

  /// Whether the unit the list is in held, by the list's end, a node whose
  /// id a conversion made ([_HtmlAstBuilder._holdsIds]).
  bool holdsIds = false;

  /// The list items admitted before the list, and whether the unit the list
  /// is in was, by the list's end, refused one
  /// ([_HtmlAstBuilder._capsItems]).
  int itemsBefore = 0;
  bool capsItems = false;

  /// The greatest index of [out] whose block holds child blocks, which a
  /// move does not shift whole ([_FoldUnitMemo._movable]); -1 for none.
  int lastFixed = -1;

  _FlowMarks _partOf(int m) {
    final List<_FlowMarks> parts = _parts;
    for (int i = parts.length - 1; i > 0; i--) {
      if (parts[i].first <= m) {
        return parts[i];
      }
    }
    return parts[0];
  }

  int index(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _index[part.from + m - part.first]
        : source.index(part.from + m - part.first) + part.byIndex;
  }

  int pos(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _pos[part.from + m - part.first]
        : source.pos(part.from + m - part.first) + part.byPos;
  }

  int blocks(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _blocks[part.from + m - part.first]
        : source.blocks(part.from + m - part.first) + part.byBlocks;
  }

  int inlines(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _inlines[part.from + m - part.first]
        : source.inlines(part.from + m - part.first) + part.byInlines;
  }

  int items(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _items[part.from + m - part.first]
        : source.items(part.from + m - part.first) + part.byItems;
  }

  int nested(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _nested[part.from + m - part.first]
        : source.nested(part.from + m - part.first) + part.byNested;
  }

  int admitted(int m) {
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    return source == null
        ? _admitted[part.from + m - part.first]
        : source.admitted(part.from + m - part.first);
  }

  /// What the stretch before mark [m] reached, or the one after the last
  /// mark for [m] equal to [marks].
  (int, int, bool) stretch(int m) {
    if (m == marks) {
      return (finalUl, finalOl, finalHeadings);
    }
    final _FlowMarks part = _partOf(m);
    final _FlowRecord? source = part.source;
    if (source != null) {
      return source.stretch(part.from + m - part.first);
    }
    final int at = part.from + m - part.first;
    return (_ul[at], _ol[at], _headings[at]);
  }

  /// The last mark at or before child [at], or -1.
  int markAtOrBefore(int at) {
    int lo = 0;
    int hi = marks;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (index(mid) <= at) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
  }

  void _addMark(
    int at,
    int outPos,
    int blockCount,
    int inlineCount,
    int itemCount,
    int nestedCount,
    int admittedSlots,
    int ul,
    int ol,
    bool headings,
  ) {
    final List<_FlowMarks> parts = _parts;
    if (parts.isEmpty || parts.last.source != null) {
      parts.add(_FlowMarks(first: marks, from: _index.length));
    }
    parts.last.count++;
    _index.add(at);
    _pos.add(outPos);
    _blocks.add(blockCount);
    _inlines.add(inlineCount);
    _items.add(itemCount);
    _nested.add(nestedCount);
    _admitted.add(admittedSlots);
    _ul.add(ul);
    _ol.add(ol);
    _headings.add(headings);
    marks++;
    if (ul > 0 || ol > 0 || headings) {
      reaches = true;
    }
  }

  /// Takes [count] marks of [source] from mark [from] on by reference, each
  /// child index, block count and counter moved by the deltas given.
  void _addMarksOf(
    _FlowRecord source,
    int from,
    int count, {
    int byIndex = 0,
    int byPos = 0,
    int byBlocks = 0,
    int byInlines = 0,
    int byItems = 0,
    int byNested = 0,
  }) {
    if (count <= 0) {
      return;
    }
    if (source._depth >= _maxDepth) {
      source._flatten();
    }
    _parts.add(
      _FlowMarks(
        first: marks,
        from: from,
        source: source,
        byIndex: byIndex,
        byPos: byPos,
        byBlocks: byBlocks,
        byInlines: byInlines,
        byItems: byItems,
        byNested: byNested,
      )..count = count,
    );
    marks += count;
    if (source._depth + 1 > _depth) {
      _depth = source._depth + 1;
    }
    if (source.reaches) {
      reaches = true;
    }
  }

  /// Holds every mark as its own.
  void _flatten() {
    final int count = marks;
    final List<int> index = <int>[
      for (int m = 0; m < count; m++) this.index(m),
    ];
    final List<int> pos = <int>[for (int m = 0; m < count; m++) this.pos(m)];
    final List<int> blocks = <int>[
      for (int m = 0; m < count; m++) this.blocks(m),
    ];
    final List<int> inlines = <int>[
      for (int m = 0; m < count; m++) this.inlines(m),
    ];
    final List<int> items = <int>[
      for (int m = 0; m < count; m++) this.items(m),
    ];
    final List<int> nested = <int>[
      for (int m = 0; m < count; m++) this.nested(m),
    ];
    final List<int> admitted = <int>[
      for (int m = 0; m < count; m++) this.admitted(m),
    ];
    final List<(int, int, bool)> stretches = <(int, int, bool)>[
      for (int m = 0; m < count; m++) stretch(m),
    ];
    _parts
      ..clear()
      ..add(_FlowMarks(first: 0, from: 0)..count = count);
    _index
      ..clear()
      ..addAll(index);
    _pos
      ..clear()
      ..addAll(pos);
    _blocks
      ..clear()
      ..addAll(blocks);
    _inlines
      ..clear()
      ..addAll(inlines);
    _items
      ..clear()
      ..addAll(items);
    _nested
      ..clear()
      ..addAll(nested);
    _admitted
      ..clear()
      ..addAll(admitted);
    _ul.clear();
    _ol.clear();
    _headings.clear();
    for (final (int ul, int ol, bool headings) in stretches) {
      _ul.add(ul);
      _ol.add(ol);
      _headings.add(headings);
    }
    _depth = 0;
  }

  /// The deepest lists the stretches from [from] to [to] (exclusive)
  /// entered, and whether one made a heading.
  (int, int, bool) reached(int from, int to) {
    if (!reaches) {
      return (0, 0, false);
    }
    int ul = 0;
    int ol = 0;
    bool headings = false;
    for (int k = from; k < to; k++) {
      final (int u, int o, bool h) = stretch(k);
      if (u > ul) {
        ul = u;
      }
      if (o > ol) {
        ol = o;
      }
      headings = headings || h;
    }
    return (ul, ol, headings);
  }
}

/// A stretch of the marks of a [_FlowRecord]: [count] marks from its mark
/// [first] on, which are the marks of [source] from [from] on moved by the
/// deltas, or, with no [source], the record's own from [from] on.
final class _FlowMarks {
  _FlowMarks({
    required this.first,
    required this.from,
    this.source,
    this.byIndex = 0,
    this.byPos = 0,
    this.byBlocks = 0,
    this.byInlines = 0,
    this.byItems = 0,
    this.byNested = 0,
  });

  final int first;
  final int from;
  final _FlowRecord? source;
  final int byIndex;
  final int byPos;
  final int byBlocks;
  final int byInlines;
  final int byItems;
  final int byNested;
  int count = 0;
}

/// Which children of an element a resumed run copied it with are those of
/// the element it copies ([prefixFrom]'s first [prefixLength]), and, once
/// the run converged ([HtmlTreeBuilder.endRunConverged]), which are those
/// [suffixFrom] gained after the boundary: its children from [suffixNew]
/// on are [suffixFrom]'s from [suffixOld] on, moved by [offsetDelta] and
/// [lineDelta]. The conversion of the element's children reads what those
/// converted to from their [_FlowRecord].
final class _FlowSplice {
  _FlowSplice({this.prefixFrom, this.prefixLength = 0});

  final HtmlElement? prefixFrom;
  int prefixLength;
  HtmlElement? suffixFrom;
  int suffixOld = 0;
  int suffixNew = -1;
  int offsetDelta = 0;
  int lineDelta = 0;

  /// The Markdown layer the children gained after the boundary were fed
  /// from and the one that holds its blocks moved by the deltas, or `null`
  /// when the deltas are not those the layer's blocks moved by.
  HtmlMovedLayer? movedLayer;
}

/// The Markdown layers of a document before an edit (`from`) and after it
/// (`to`): each block of `from` from place `first` on is in `to`, moved with
/// the source, `indexShift` places on.
typedef HtmlMovedLayer = ({
  List<MarkdownBlockNode> from,
  List<MarkdownBlockNode> to,
  int first,
  int indexShift,
});

/// Finds, for blocks of a [HtmlMovedLayer]'s `from` asked for in source
/// order, the same blocks in its `to`. It searches for the place of the
/// first one and goes on from there, so reading a list's blocks costs at
/// most the blocks between the first and the last of them.
final class _MovedLayerReader {
  _MovedLayerReader(this._layer) : _end = _layer.from.length;

  final HtmlMovedLayer _layer;

  /// The length of the layer's `from`.
  final int _end;

  /// The place in the layer's `from` the next block is looked for at, or
  /// -1 before the first.
  int _at = -1;

  /// The node of `to` that is [block] moved, or `null` when `from` does not
  /// hold [block] at or after the place of the last one.
  MarkdownBlockNode? movedFrom(MarkdownBlockNode block) {
    final List<MarkdownBlockNode> from = _layer.from;
    for (int at = _at < 0 ? _placeOf(block) : _at; at < _end; at++) {
      final MarkdownBlockNode held = from[at];
      if (identical(held, block)) {
        _at = at + 1;
        return _layer.to[at + _layer.indexShift];
      }
      if (held.span.startOffset >= block.span.startOffset) {
        _at = at;
        return null;
      }
    }
    _at = _end;
    return null;
  }

  /// The first place of `from`, from the layer's `first` on, whose block
  /// starts where [block] does or after it.
  int _placeOf(MarkdownBlockNode block) {
    final List<MarkdownBlockNode> from = _layer.from;
    final int start = block.span.startOffset;
    int low = _layer.first;
    int high = _end;
    while (low < high) {
      final int middle = (low + high) >> 1;
      if (from[middle].span.startOffset < start) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }
}

/// Whether [part] is what moving [was] by [offsetDelta] and [lineDelta]
/// gives ([shiftedFoldPart]).
bool isMovedPart(
  MarkdownBlockNode part,
  MarkdownBlockNode was,
  int offsetDelta,
  int lineDelta,
) =>
    part == was.shiftSpan(offsetDelta, lineDelta) &&
    part.blockId == was.blockId &&
    identical(part.contentIdentity, was.contentIdentity);

/// The conversion of one flow list that records or reads a [_FlowRecord]:
/// the record it makes, the plan it reads, the children it reads, the
/// counters when it began, what the enclosing list's stretch had reached
/// then, and what this list reached in the stretches it marked.
final class _FlowListRun {
  _FlowListRun({
    required this.record,
    required this.splice,
    required this.startIdx,
    required this.endIdx,
    required this.isTopLevel,
    required this.contained,
    required this.outBase,
    required this.blocks,
    required this.inlines,
    required this.items,
    required this.nested,
    required this.outerUl,
    required this.outerOl,
    required this.outerHeadings,
  });

  final _FlowRecord? record;
  final _FlowSplice? splice;
  final int startIdx;
  final int endIdx;
  final bool isTopLevel;

  /// Whether a node of the owner's own holds the list's blocks as its
  /// children, so that no list around it holds them: which of them are
  /// units is read from the list's record alone.
  final bool contained;

  /// How many blocks the output held when the list began: the list's own
  /// are those after them.
  final int outBase;
  final int blocks;
  final int inlines;
  final int items;
  final int nested;
  final int outerUl;
  final int outerOl;
  final bool outerHeadings;
  int ul = 0;
  int ol = 0;
  bool headings = false;

  /// For a copy a step after the builder made, the children before
  /// [sharedBefore] and from [sharedFrom] on are those of the element it
  /// stands for; every child for any other element.
  int sharedBefore = 1 << 62;
  int sharedFrom = 0;

  /// The first block of the output the list converted itself, and the one
  /// after the last, as places in the output.
  int convertedFrom = 0;
  int convertedTo = -1;

  /// Where the list's flags came from a record: the first [prefixParts]
  /// blocks from [prefixFrom]'s, and those from [suffixPos] on from
  /// [suffixFrom]'s from [suffixFromPos] on.
  _FlowRecord? prefixFrom;
  int prefixParts = 0;
  _FlowRecord? suffixFrom;
  int suffixPos = 0;
  int suffixFromPos = 0;

  /// The place in the list's own output from which every block the list
  /// took from [suffixFrom]'s holds what rebinding the block it moves
  /// gives; -1 while the list took none.
  int keptTailFrom = -1;

  /// Whether the plan's suffix record was converted in this context, once
  /// asked.
  bool? suffixContext;
}

final DebugCounterSlot<DebugStepCount> _headingElementTextChildWalks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of direct
/// heading children walked by raw-heading text extraction inside [action].
/// Counted in debug builds only.
@visibleForTesting
(T, int) countHeadingElementTextChildWalks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _headingElementTextChildWalks.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _flowSplicedParts =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of times a
/// conversion inside [action] took a stretch of a flow list's blocks from
/// the record of the element whose children it shares ([_FlowRecord]).
/// Counted in debug builds only.
@visibleForTesting
(T, int) countFlowSplices<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _flowSplicedParts.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _flowNotedParts =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of blocks a
/// conversion inside [action] took from a record and looked up the kind of
/// for the lists around the one it converted
/// ([_HtmlAstBuilder._noteFlowParts]). Counted in debug builds only.
@visibleForTesting
(T, int) countNotedFlowParts<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _flowNotedParts.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _foldUnitReads =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of units of
/// runs' trees (a Markdown part, or a block element at a fold list's level)
/// the fold conversions inside [action] converted, through a memo or not.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countFoldUnitReads<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldUnitReads.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _shiftedFoldParts =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of blocks of
/// the fold layer an edit inside [action] moved itself ([shiftedFoldPart]),
/// where the Markdown layer holds no moved node for them: those a conversion
/// took from a record, and those outside the run it converted. Counted in
/// debug builds only.
@visibleForTesting
(T, int) countShiftedFoldParts<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _shiftedFoldParts.run(counter, action);
  return (result, counter.count);
}

/// Lets go of the [_FlowSplice] plans [elements] hold, which
/// [HtmlTreeBuilder.takeFlowSplices] gave for a run's tree, once the tree
/// was converted.
void releaseFlowSplices(List<HtmlElement> elements) {
  for (final HtmlElement element in elements) {
    element._flowSplice = null;
  }
}

/// [part], a block of the fold layer, moved by [offsetDelta] and
/// [lineDelta] as the Markdown layer moves a block: its inline children are
/// read through the move.
MarkdownBlockNode shiftedFoldPart(
  MarkdownBlockNode part,
  int offsetDelta,
  int lineDelta,
) {
  if (offsetDelta == 0 && lineDelta == 0) {
    return part;
  }
  assert(() {
    _shiftedFoldParts.current?.count++;
    return true;
  }());
  return part.shiftSpan(offsetDelta, lineDelta);
}

final DebugCounterSlot<DebugStepCount> _foldUnitConversions =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _inlineDrawChecks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of children
/// of inline elements read inside [action] to tell whether the element draws
/// something ([HtmlTreeBuilder.captureRunState]). Counted in debug builds
/// only.
@visibleForTesting
(T, int) countInlineDrawChecks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _inlineDrawChecks.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of units of
/// runs' trees (Markdown parts, and block elements at a fold list's level)
/// the converter converted inside [action] with no memo. Counted in debug
/// builds only.
@visibleForTesting
(T, int) countFoldUnitConversions<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _foldUnitConversions.run(counter, action);
  return (result, counter.count);
}

/// Package-internal: the record a sanitizer walk left on [element]
/// ([setHtmlFilterRecord]), or `null`.
Object? htmlFilterRecordOf(HtmlElement element) => element._filterRecord;

/// Package-internal: records what a sanitizer walk that writes no node made
/// of [element]'s children.
void setHtmlFilterRecord(HtmlElement element, Object record) {
  element._filterRecord = record;
}

/// Package-internal: the Markdown block whose parse-form tag opened
/// [element] in a run of the document stream, and whether [element] stands
/// for that block whole, or `null` for any other element.
({MarkdownBlockNode block, bool carrier})? markdownBlockOfHtmlElement(
  HtmlElement element,
) {
  if (!element._isMarkdownOrigin) {
    return null;
  }
  final _MarkdownBlockMark? mark = element._blockMark;
  return mark == null || mark.firstFragment
      ? null
      : (block: mark.block, carrier: mark.carrier);
}

/// Appends [nextOrigin] (a [TextNode] or `List<TextNode>`) onto [into]'s
/// `HtmlText._mdOrigin` when either text node carries open-block text-node
/// origins. [into] holds a list of its own: a later append into it writes
/// no list another text holds.
void _appendTextOrigin(HtmlText into, Object? nextOrigin) {
  final Object? existing = into._mdOrigin;
  if (existing == null && nextOrigin == null) {
    return;
  }
  if (existing == null) {
    into._mdOrigin = nextOrigin is List<TextNode>
        ? List<TextNode>.of(nextOrigin)
        : nextOrigin;
    return;
  }
  if (nextOrigin == null) {
    return;
  }
  final List<TextNode> list;
  if (existing is List<TextNode>) {
    list = existing;
  } else {
    list = <TextNode>[existing as TextNode];
    into._mdOrigin = list;
  }
  if (nextOrigin is List<TextNode>) {
    list.addAll(nextOrigin);
  } else {
    list.add(nextOrigin as TextNode);
  }
}

/// Joins [next], the text that follows [into] once a filter has taken away
/// what stood between them, to [into], as HTML5's "insert a character"
/// joins a run to the text before it: [into] holds both texts and ends
/// where [next] ends.
void joinHtmlTexts(HtmlText into, HtmlText next) {
  _appendTextOrigin(into, next._mdOrigin);
  into._append(next.text);
  into._footnoteFlags |= next._footnoteFlags;
  if (next.literalEnd > into.literalEnd) {
    into.literalEnd = next.literalEnd;
  }
  if (next.endLineDelta > into.endLineDelta) {
    into.endLineDelta = next.endLineDelta;
  }
}

/// A copy of [text] at its offsets and lines that holds its own list of
/// Markdown origins, so that [joinHtmlTexts] into the copy writes neither
/// [text] nor a list [text] holds.
HtmlText ownedHtmlTextCopy(HtmlText text) {
  final Object? origin = text._mdOrigin;
  return HtmlText(
    text.text,
    literalStart: text.literalStart,
    literalEnd: text.literalEnd,
    startLineDelta: text.startLineDelta,
    endLineDelta: text.endLineDelta,
    mdOrigin: origin is List<TextNode> ? List<TextNode>.of(origin) : origin,
  ).._footnoteFlags = text._footnoteFlags;
}

/// A copy of [element] holding [attrs] and [children] in place of its own,
/// with every fact of [element] a reader of a run's tree reads: its
/// offsets and lines, the end of its start tag and the start of its end
/// tag, its Markdown origin and the mark of the Markdown block that opened
/// it. [element] and [children] are not written: a child keeps the parent
/// it has.
HtmlElement copyHtmlElementWith(
  HtmlElement element,
  List<HtmlAttribute> attrs,
  List<HtmlNode> children,
) {
  final HtmlElement copy =
      HtmlElement(
          element.tagId,
          attrs,
          namespace: element.namespace,
          literalStart: element.literalStart,
          literalEnd: element.literalEnd,
          startLineDelta: element.startLineDelta,
          endLineDelta: element.endLineDelta,
          startTagEnd: element._startTagEnd,
          isMarkdownOrigin: element._isMarkdownOrigin,
          mdOrigin: element._mdOrigin,
          isMdAtom: element._isMdAtom,
        )
        .._endTagStart = element._endTagStart
        .._seq = element._seq
        .._footnoteFlags = element._footnoteFlags;
  copy.children.addAll(children);
  final _MarkdownBlockMark? mark = element._blockMark;
  if (mark != null) {
    copy._blockMark = mark;
  }
  copyHtmlFlowFacts(element, copy);
  return copy;
}

/// Whether the tag id [tagId] names an element of the element model, whose
/// name is lowercase.
bool isHtmlModelTagId(int tagId) => tagId < _HtmlTag.values.length;

/// The tag ids of the elements whose unwrapping can move a node in a second
/// reading of the tree whatever their content: those whose start tag reads
/// or sets the insertion mode or the head of the stack in a way their
/// absence changes (the headings, the table parts, `select` and its
/// options, `form`, the elements a tokenizer state or a line-feed drop
/// follows, the ruby elements), and the document elements.
final Set<int> _unwrapMovesTagIds = <int>{
  for (final String name
      in ('h1 h2 h3 h4 h5 h6 table caption colgroup col tbody thead tfoot tr td '
              'th select option optgroup form html body head frameset frame pre '
              'listing textarea plaintext image noscript iframe xmp noembed noframes '
              'script style title math svg input keygen ruby rb rp rt rtc template')
          .split(' '))
    htmlModelTagIdOf(name),
};

/// The tag ids of the elements that cannot take the children of an element
/// unwrapped inside them without a second reading: those whose rules read
/// the current node (a heading closes a heading, an option an option), the
/// table parts, whose modes foster text and elements, `select`, `template`
/// and the ruby elements.
final Set<int> _unwrapReceiverMovesTagIds = <int>{
  for (final String name
      in ('h1 h2 h3 h4 h5 h6 table caption colgroup tbody thead tfoot tr select '
              'option optgroup template ruby rb rp rt rtc')
          .split(' '))
    htmlModelTagIdOf(name),
};

/// The tag ids of `rb`, `rp`, `rt` and `rtc`, whose start tags generate
/// implied end tags from the current node.
final Set<int> _rubyTextTagIds = <int>{
  for (final String name in const <String>['rb', 'rp', 'rt', 'rtc'])
    htmlModelTagIdOf(name),
};

/// The tag ids of `li`, `dd` and `dt`, whose start tags walk the stack of
/// open elements to the first special element other than `address`, `div`
/// and `p`.
final Set<int> _listItemTagIds = <int>{
  for (final String name in const <String>['li', 'dd', 'dt'])
    htmlModelTagIdOf(name),
};

/// The tag ids of `address`, `div` and `p`, the special elements the `li`,
/// `dd` and `dt` start tags' walk passes.
final Set<int> _walkPassesTagIds = <int>{
  for (final String name in const <String>['address', 'div', 'p'])
    htmlModelTagIdOf(name),
};

/// Whether unwrapping [element], whose children [sanitizeHtmlTree] has
/// filtered into [children] (its own children when the filter wrote them
/// in place), into [receiver], the element that takes its children, can
/// change where the tree builder places a node when it reads the tree
/// again ([HtmlTree.replayCanChange] gives the rule this answers).
bool htmlUnwrapCanMoveNodes(
  HtmlElement element,
  HtmlElement receiver, [
  List<HtmlNode>? children,
]) {
  final List<HtmlNode> filtered = children ?? element.children;
  if (element.namespace != HtmlNamespace.html ||
      receiver.namespace != HtmlNamespace.html) {
    return true;
  }
  final int tagId = element.tagId;
  final int facts = _htmlTagFactsOf(tagId);
  if (facts &
              (_formattingFact |
                  _defaultScopeFact |
                  _listItemScopeFact |
                  _buttonScopeFact |
                  _tableScopeFact |
                  _impliedEndFact) !=
          0 ||
      _unwrapMovesTagIds.contains(tagId) ||
      _unwrapReceiverMovesTagIds.contains(receiver.tagId)) {
    return true;
  }
  for (final HtmlNode child in filtered) {
    if (child is HtmlElement &&
        child.namespace == HtmlNamespace.html &&
        _rubyTextTagIds.contains(child.tagId)) {
      return true;
    }
  }
  if (_holdsMarker(filtered)) {
    return true;
  }
  return facts & _specialFact != 0 &&
      !_walkPassesTagIds.contains(tagId) &&
      _listItemWalkReaches(filtered);
}

/// Whether [nodes] or their content hold a marker ([_HtmlSkippedTag]).
bool _holdsMarker(List<HtmlNode> nodes) {
  for (final HtmlNode node in nodes) {
    if (node is _HtmlSkippedTag) {
      return true;
    }
    if (node is HtmlElement &&
        node.children.isNotEmpty &&
        _holdsMarker(node.children)) {
      return true;
    }
  }
  return false;
}

/// Whether [nodes] hold an `li`, `dd` or `dt` that the walk of its start
/// tag would reach their parent from: one with no special element other
/// than `address`, `div` and `p` between.
bool _listItemWalkReaches(List<HtmlNode> nodes) {
  for (final HtmlNode node in nodes) {
    if (node is! HtmlElement) {
      continue;
    }
    if (node.namespace == HtmlNamespace.html) {
      final int tagId = node.tagId;
      if (_listItemTagIds.contains(tagId)) {
        return true;
      }
      if (_htmlTagFactsOf(tagId) & _specialFact != 0 &&
          !_walkPassesTagIds.contains(tagId)) {
        continue;
      }
    }
    if (_listItemWalkReaches(node.children)) {
      return true;
    }
  }
  return false;
}

/// The marker of a start or end tag the tree builder met past one of the
/// HTML depth bounds ([MarkdownBudgets.maxHtmlBlockDepth] and
/// [MarkdownBudgets.maxHtmlInlineDepth]): the tag creates no element, and
/// its marker stands where its element would begin or end, in the children
/// of the deepest open element.
///
/// An end marker the builder writes for an entry closed by anything but its
/// own end tag ([isEnd]) is zero-width, at the start of the token that
/// closes the entry or at the end of the fragment, and holds no attributes.
final class _HtmlSkippedTag extends HtmlNode {
  _HtmlSkippedTag(
    this.tagId,
    this.attrs, {
    required this.isEnd,
    super.literalStart = 0,
    super.literalEnd = 0,
    super.startLineDelta = 0,
    super.endLineDelta = 0,
  });

  /// Whether the marker stands for an end tag.
  final bool isEnd;

  /// The tag's id, whose name [htmlTagNameOf] answers through the tree's
  /// [HtmlTree.names].
  final int tagId;

  /// The start tag's attributes, as an element of the tag would hold them;
  /// none on an end marker.
  final List<HtmlAttribute> attrs;
}

/// The fields of [node] when it is the marker of a tag met past an HTML
/// depth bound, or `null` for an element or a text.
@visibleForTesting
({
  bool isEnd,
  int tagId,
  List<HtmlAttribute> attrs,
  int literalStart,
  int literalEnd,
})?
debugHtmlSkippedTagOf(HtmlNode node) => node is _HtmlSkippedTag
    ? (
        isEnd: node.isEnd,
        tagId: node.tagId,
        attrs: node.attrs,
        literalStart: node.literalStart,
        literalEnd: node.literalEnd,
      )
    : null;

/// The tag of [node] when it is the marker of a tag met past an HTML depth
/// bound: its tag id, whether it stands for an end tag, and its start tag's
/// attributes; `null` for an element or a text.
({bool isEnd, int tagId, List<HtmlAttribute> attrs})? htmlSkippedTagOf(
  HtmlNode node,
) => node is _HtmlSkippedTag
    ? (isEnd: node.isEnd, tagId: node.tagId, attrs: node.attrs)
    : null;

/// A marker of the tag [marker] stands for, at its offsets and lines,
/// holding [attrs] in place of its attributes: the copy [sanitizeHtmlTree]
/// makes of a marker it keeps. [marker] is a marker ([htmlSkippedTagOf]
/// answers it).
HtmlNode copyHtmlSkippedTag(HtmlNode marker, List<HtmlAttribute> attrs) {
  final _HtmlSkippedTag source = marker as _HtmlSkippedTag;
  return _HtmlSkippedTag(
    source.tagId,
    attrs,
    isEnd: source.isEnd,
    literalStart: source.literalStart,
    literalEnd: source.literalEnd,
    startLineDelta: source.startLineDelta,
    endLineDelta: source.endLineDelta,
  ).._footnoteFlags = source._footnoteFlags;
}

/// A run of consecutive entries of one tag on [HtmlTreeBuilder]'s stack of
/// open elements that the builder met past an HTML depth bound: it stands
/// on the stack as [count] elements of its tag would, and creates none.
///
/// [block] says the tag is not phrasing content. A [removing] entry is one
/// whose element is removed together with its content
/// ([htmlRemovesWithContent]); a [discarded] entry is one met inside a
/// removing entry. Neither writes a marker, and while a removing entry is
/// open every text, element and marker is discarded. The other runs write
/// a start marker for each entry pushed and an end marker for each popped,
/// into one place, where the run's first start marker went ([place]).
final class _SkippedRun extends HtmlElement {
  _SkippedRun(
    super.tagId,
    super.attrs, {
    required super.namespace,
    required this.block,
    required this.removing,
    required this.discarded,
  });

  final bool block;
  final bool removing;
  final bool discarded;

  /// How many entries the run holds.
  int count = 1;

  /// Where the run's content and its markers go: in the open element
  /// `parent`, or in the foster list of the open `table` they wait before
  /// (`before`). `null` while the run writes no markers. Both are elements
  /// of the run's own tree: a marker is a closed node, which the tree of a
  /// later parse can share or copy moved.
  ({HtmlElement? before, HtmlElement parent})? place;

  /// Whether the run's entries write markers.
  bool get writesMarkers => !removing && !discarded;
}

/// The element [element] stands for across parses: the element a resumed
/// run's copy was made from, through every copy, or [element] itself. Two
/// states of a run hold the same open elements when their origins are the
/// same.
HtmlElement htmlElementOrigin(HtmlElement element) =>
    element._flowFacts?.origin ?? element;

/// A copy of [node] and its subtree moved by [offsetDelta] and [lineDelta]:
/// a closed subtree of a previous parse's run tree at the offsets of the
/// source a resumed run is folded from. The copy's elements record the
/// marks and memos of the elements they copy, moved with them, so the
/// copy converts as the subtree did ([_FoldUnitMemo]), and the record of
/// a sanitizer walk that left the subtree as it is, so a later walk reads
/// the record in place of the subtree.
///
/// An element's copy takes the element's children when a reader first asks
/// for them ([HtmlElement._movedFrom]): a subtree that converts through its
/// memo and that the sanitizer leaves through its record is one node. With
/// [clean], the sanitizer whose rules a walk of [node]'s tree left that
/// tree as it is under, each element copy holds the record of a walk that
/// leaves its children as they are.
HtmlNode _shiftedSubtreeCopy(
  HtmlNode node,
  int offsetDelta,
  int lineDelta, {
  HtmlInsertionSanitizer? clean,
}) {
  assert(() {
    _movedHtmlNodes.current?.count++;
    return true;
  }());
  switch (node) {
    case HtmlText():
      return HtmlText(
        node.text,
        literalStart: node.literalStart + offsetDelta,
        literalEnd: node.literalEnd + offsetDelta,
        startLineDelta: node.startLineDelta,
        endLineDelta: node.endLineDelta,
        mdOrigin: switch (node._mdOrigin) {
          null => null,
          final List<TextNode> list => <TextNode>[
            for (final TextNode text in list)
              text.shiftSpan(offsetDelta, lineDelta),
          ],
          final Object single => (single as TextNode).shiftSpan(
            offsetDelta,
            lineDelta,
          ),
        },
      ).._footnoteFlags = node._footnoteFlags;
    case _HtmlSkippedTag():
      return _HtmlSkippedTag(
        node.tagId,
        node.attrs,
        isEnd: node.isEnd,
        literalStart: node.literalStart + offsetDelta,
        literalEnd: node.literalEnd + offsetDelta,
        startLineDelta: node.startLineDelta,
        endLineDelta: node.endLineDelta,
      ).._footnoteFlags = node._footnoteFlags;
    case HtmlElement():
      final HtmlElement copy = HtmlElement(
        node.tagId,
        node.attrs,
        namespace: node.namespace,
        literalStart: node.literalStart + offsetDelta,
        literalEnd: node.literalEnd + offsetDelta,
        startLineDelta: node.startLineDelta,
        endLineDelta: node.endLineDelta,
        startTagEnd: node._startTagEnd + offsetDelta,
        isMarkdownOrigin: node._isMarkdownOrigin,
        mdOrigin: node._mdOrigin?.shiftSpan(offsetDelta, lineDelta),
        isMdAtom: node._isMdAtom,
      );
      copy
        .._endTagStart = node._endTagStart < 0
            ? -1
            : node._endTagStart + offsetDelta
        .._seq = node._seq
        .._footnoteFlags = node._footnoteFlags;
      final HtmlElement? pending = node._movedFrom;
      if (pending != null) {
        // A copy whose children were never read moves the same children
        // on, by both moves.
        copy
          .._movedFrom = pending
          .._pendingChildren = true
          .._movedBy = node._movedBy + offsetDelta
          .._movedLines = node._movedLines + lineDelta
          .._movedClean = clean ?? node._movedClean;
      } else if (node._children.isNotEmpty) {
        copy
          .._movedFrom = node
          .._pendingChildren = true
          .._movedBy = offsetDelta
          .._movedLines = lineDelta
          .._movedClean = clean;
      }
      final _MarkdownBlockMark? mark = node._blockMark;
      if (mark != null) {
        copy._blockMark = _MarkdownBlockMark(
          mark.block.shiftSpan(offsetDelta, lineDelta),
          carrier: mark.carrier,
          prefixCount: mark.prefixCount,
          seededIn: mark.seededIn,
          isSectionList: mark.isSectionList,
          firstFragment: mark.firstFragment,
          leadsWithLineFeed: mark.leadsWithLineFeed,
          alertMarker: mark.alertMarker?.shifted(offsetDelta, lineDelta),
          backref: mark.backref,
          leadsWithSpace: mark.leadsWithSpace,
          endsDefinition: mark.endsDefinition?.shiftSpan(
            offsetDelta,
            lineDelta,
          ),
        )..keptCount = mark.keptCount;
      }
      final _FoldUnitMemo? memo = node._foldMemo;
      if (memo != null && memo._movable) {
        copy._foldMemo = memo._shifted(offsetDelta, lineDelta);
      }
      // A walk reads a record for an element with children only.
      if (copy._movedFrom == null) {
        return copy;
      }
      if (clean != null && htmlFilterRecordOf(node) == null) {
        setCleanHtmlFilterRecord(clean, copy);
      } else {
        carryHtmlFilterRecord(node, copy);
      }
      return copy;
  }
}

final DebugCounterSlot<DebugStepCount> _movedHtmlNodes =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of nodes of
/// runs' trees copied moved ([_shiftedSubtreeCopy]) inside [action],
/// counting each child a moved copy takes when a reader first asks for it.
/// Counted in debug builds only.
@visibleForTesting
(T, int) countMovedHtmlNodes<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _movedHtmlNodes.run(counter, action);
  return (result, counter.count);
}

/// One open element of a run's state ([HtmlRunBuilderState]): the element,
/// and what of it a later feed reads that changes after the state is
/// taken.
@immutable
final class _OpenEntryState {
  const _OpenEntryState(
    this.element, {
    required this.attrs,
    required this.childCount,
    required this.literalEnd,
    this.skippedCount = 0,
    this.skippedParent,
    this.text,
    this.textLength = 0,
    this.textEnd = 0,
    this.textOrigins = 0,
  });

  /// The element, or the skipped run, as the run's stack held it.
  final HtmlElement element;

  /// Its attributes as the builder read them, before the sanitizer filtered
  /// them.
  final List<HtmlAttribute> attrs;

  /// How many children it held.
  final int childCount;

  /// Where it ended.
  final int literalEnd;

  /// For a skipped run, how many entries it held and the element of the
  /// state its content and markers go into, `null` when it writes no
  /// markers.
  final int skippedCount;
  final HtmlElement? skippedParent;

  /// Its last child when that child was a text, with the length, end and
  /// count of origins (`-1` for one origin held alone) the text had then:
  /// "insert a character" appends to it.
  final HtmlText? text;
  final int textLength;
  final int textEnd;
  final int textOrigins;
}

/// The state of a run of the document stream at a block boundary of the
/// Markdown layer ([HtmlTreeBuilder.captureRunState]): the stack of open
/// elements with each element's children as they were, its skipped entries
/// (whose position indexes a resumed run rebuilds from the stack in its
/// order), the insertion modes, the pending table text, the list of active
/// formatting elements, the counters, and whether anonymous inline content
/// is pending. A run resumes from it ([HtmlTreeBuilder.resumeRun]).
@immutable
final class HtmlRunBuilderState {
  const HtmlRunBuilderState._({
    required List<_OpenEntryState> entries,
    required List<HtmlElement?> formatting,
    required List<List<HtmlAttribute>?> formattingAttrs,
    required List<bool> formattingOpen,
    required List<HtmlElement?> containers,
    required _HtmlInsertionMode mode,
    required _HtmlInsertionMode originalMode,
    required List<_HtmlInsertionMode> templateModes,
    required List<(String, _HtmlToken)> pendingTableText,
    required HtmlTagNames names,
    required int nextSeq,
    required int htmlBlockDepth,
    required int htmlInlineDepth,
    required int skippedBlockUnits,
    required int removingUnits,
    required int realPops,
    required int repairs,
    required int elementKinds,
    required int lineFeedsToDrop,
    required int at,
    required int openBlockEnd,
    required bool framesetOk,
    required bool sawAbbrElement,
    required bool sawImgWithoutSrc,
    required bool pendingInline,
    required this.offsetDelta,
    required this.lineDelta,
  }) : _entries = entries,
       _formatting = formatting,
       _formattingAttrs = formattingAttrs,
       _formattingOpen = formattingOpen,
       _containers = containers,
       _mode = mode,
       _originalMode = originalMode,
       _templateModes = templateModes,
       _pendingTableText = pendingTableText,
       _names = names,
       _nextSeq = nextSeq,
       _htmlBlockDepth = htmlBlockDepth,
       _htmlInlineDepth = htmlInlineDepth,
       _skippedBlockUnits = skippedBlockUnits,
       _removingUnits = removingUnits,
       _realPops = realPops,
       _repairs = repairs,
       _elementKinds = elementKinds,
       _lineFeedsToDrop = lineFeedsToDrop,
       _at = at,
       _openBlockEnd = openBlockEnd,
       _framesetOk = framesetOk,
       _sawAbbrElement = sawAbbrElement,
       _sawImgWithoutSrc = sawImgWithoutSrc,
       _pendingInline = pendingInline;

  final List<_OpenEntryState> _entries;
  final List<HtmlElement?> _formatting;
  final List<List<HtmlAttribute>?> _formattingAttrs;

  /// Whether each entry of [_formatting] was on the stack of open elements:
  /// an element's own flag changes once it closes, the state's does not.
  final List<bool> _formattingOpen;
  final List<HtmlElement?> _containers;
  final _HtmlInsertionMode _mode;
  final _HtmlInsertionMode _originalMode;
  final List<_HtmlInsertionMode> _templateModes;
  final List<(String, _HtmlToken)> _pendingTableText;
  final HtmlTagNames _names;
  final int _nextSeq;
  final int _htmlBlockDepth;
  final int _htmlInlineDepth;
  final int _skippedBlockUnits;
  final int _removingUnits;
  final int _realPops;
  final int _repairs;
  final int _elementKinds;
  final int _lineFeedsToDrop;
  final int _at;
  final int _openBlockEnd;
  final bool _framesetOk;
  final bool _sawAbbrElement;
  final bool _sawImgWithoutSrc;
  final bool _pendingInline;

  /// The offset and line the state's elements are moved by to reach the
  /// source of the document that holds the state: an edit before the run
  /// moves every state of the run without copying it.
  final int offsetDelta;
  final int lineDelta;

  /// How many entries the stack of open elements holds.
  int get depth => _entries.length;

  /// Whether a skipped entry is open in the state.
  bool get holdsSkippedEntries =>
      _entries.any((_OpenEntryState entry) => entry.element is _SkippedRun);

  /// Whether the list of active formatting elements holds an entry.
  bool get holdsFormatting => _formatting.isNotEmpty;

  /// Whether character tokens wait in the table text: the builder inserts
  /// them after the boundary, at the offsets they were read at before it.
  bool get holdsPendingTableText => _pendingTableText.isNotEmpty;

  /// The earliest normalized-source offset in this state from which an open
  /// element or parser state can still change earlier converted output, or
  /// `null` when every open element on the stack is a transparent phrasing
  /// wrapper.
  int? settleBarrierOffset(MarkdownOptions options) {
    assert(
      !holdsPendingTableText || _mode == _HtmlInsertionMode.inTableText,
      'table text waits only where the builder reads it',
    );
    if (_mode != _HtmlInsertionMode.inBody || _templateModes.isNotEmpty) {
      return 0;
    }
    for (int i = 1; i < _entries.length; i++) {
      final _OpenEntryState entry = _entries[i];
      if (!_isTransparentSettleWrapper(entry.element, entry.attrs, options)) {
        return entry.element.literalStart + offsetDelta;
      }
    }
    return null;
  }

  /// Whether [element], open with [attrs], is a phrasing element around
  /// whose content the converted blocks before the boundary stand as they
  /// are however it closes.
  ///
  /// A Markdown container is a special element, and foreign content stands
  /// inside a `math` or an `svg`, whose unwrapping moves nodes, so neither
  /// is one.
  static bool _isTransparentSettleWrapper(
    HtmlElement element,
    List<HtmlAttribute> attrs,
    MarkdownOptions options,
  ) {
    final int tagId = element.tagId;
    if (element is _SkippedRun ||
        (_htmlTagFactsOf(tagId) & (_phrasingFact | _specialFact)) !=
            _phrasingFact ||
        _unwrapMovesTagIds.contains(tagId) ||
        tagId == _HtmlTag.picture.index) {
      return false;
    }
    if (attrs.isNotEmpty) {
      final bool lowercase = lowercasesAuthorIds(options);
      final bool isAnchor = tagId == _HtmlTag.a.index;
      for (int i = 0; i < attrs.length; i++) {
        final HtmlAttribute attr = attrs[i];
        final String name = attr.name;
        if ((name == 'id' || (isAnchor && name == 'name')) &&
            githubAuthorIdOf(attr.value, lowercase: lowercase).isNotEmpty) {
          return false;
        }
      }
    }
    return true;
  }

  /// This state moved by [offsetDelta] and [lineDelta] more.
  HtmlRunBuilderState shifted(int offsetDelta, int lineDelta) =>
      offsetDelta == 0 && lineDelta == 0
      ? this
      : _copy(
          offsetDelta: this.offsetDelta + offsetDelta,
          lineDelta: this.lineDelta + lineDelta,
        );

  HtmlRunBuilderState _copy({
    List<_OpenEntryState>? entries,
    List<HtmlElement?>? formatting,
    List<HtmlElement?>? containers,
    required int offsetDelta,
    required int lineDelta,
  }) => HtmlRunBuilderState._(
    entries: entries ?? _entries,
    formatting: formatting ?? _formatting,
    formattingAttrs: _formattingAttrs,
    formattingOpen: _formattingOpen,
    containers: containers ?? _containers,
    mode: _mode,
    originalMode: _originalMode,
    templateModes: _templateModes,
    pendingTableText: _pendingTableText,
    names: _names,
    nextSeq: _nextSeq,
    htmlBlockDepth: _htmlBlockDepth,
    htmlInlineDepth: _htmlInlineDepth,
    skippedBlockUnits: _skippedBlockUnits,
    removingUnits: _removingUnits,
    realPops: _realPops,
    repairs: _repairs,
    elementKinds: _elementKinds,
    lineFeedsToDrop: _lineFeedsToDrop,
    at: _at,
    openBlockEnd: _openBlockEnd,
    framesetOk: _framesetOk,
    sawAbbrElement: _sawAbbrElement,
    sawImgWithoutSrc: _sawImgWithoutSrc,
    pendingInline: _pendingInline,
    offsetDelta: offsetDelta,
    lineDelta: lineDelta,
  );

  /// Whether [other] is the same state as this one: the same open elements
  /// ([htmlElementOrigin]) in the same order with the same skipped entries,
  /// each ending in a text or not as this one's does, and in one with origins
  /// or not, as a tight item's paragraph after the boundary has no element of
  /// its own where its text joins such a text, the same active formatting
  /// entries and markers, Markdown containers, modes, pending
  /// table text and counters, and pending inline content alike. It compares
  /// element identities and kinds, never the tree's contents, so it costs
  /// the depth of the stack and the length of the list of active
  /// formatting elements.
  bool sameAs(HtmlRunBuilderState other) {
    if (identical(this, other)) {
      return true;
    }
    final List<_OpenEntryState> a = _entries;
    final List<_OpenEntryState> b = other._entries;
    if (a.length != b.length ||
        _mode != other._mode ||
        _originalMode != other._originalMode ||
        _pendingInline != other._pendingInline ||
        _htmlBlockDepth != other._htmlBlockDepth ||
        _htmlInlineDepth != other._htmlInlineDepth ||
        _skippedBlockUnits != other._skippedBlockUnits ||
        _removingUnits != other._removingUnits ||
        _lineFeedsToDrop != other._lineFeedsToDrop ||
        _framesetOk != other._framesetOk ||
        _formatting.length != other._formatting.length ||
        _containers.length != other._containers.length ||
        _templateModes.length != other._templateModes.length ||
        _pendingTableText.length != other._pendingTableText.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      final _OpenEntryState x = a[i];
      final _OpenEntryState y = b[i];
      if (!identical(
            htmlElementOrigin(x.element),
            htmlElementOrigin(y.element),
          ) ||
          x.skippedCount != y.skippedCount ||
          (x.text == null) != (y.text == null) ||
          (x.textOrigins == 0) != (y.textOrigins == 0)) {
        return false;
      }
    }
    for (int i = 0; i < _formatting.length; i++) {
      final HtmlElement? x = _formatting[i];
      final HtmlElement? y = other._formatting[i];
      if (x == null || y == null) {
        if (x != y) {
          return false;
        }
        continue;
      }
      if (!identical(htmlElementOrigin(x), htmlElementOrigin(y)) ||
          _formattingOpen[i] != other._formattingOpen[i]) {
        return false;
      }
    }
    for (int i = 0; i < _containers.length; i++) {
      final HtmlElement? x = _containers[i];
      final HtmlElement? y = other._containers[i];
      if (x == null || y == null) {
        if (x != y) {
          return false;
        }
        continue;
      }
      if (!identical(htmlElementOrigin(x), htmlElementOrigin(y))) {
        return false;
      }
    }
    for (int i = 0; i < _templateModes.length; i++) {
      if (_templateModes[i] != other._templateModes[i]) {
        return false;
      }
    }
    for (int i = 0; i < _pendingTableText.length; i++) {
      if (_pendingTableText[i].$1 != other._pendingTableText[i].$1) {
        return false;
      }
    }
    return true;
  }
}

/// The copies a run [HtmlTreeBuilder.resumeRun] placed with no offset
/// delta made of the elements open in its state and of their last texts
/// ([HtmlTreeBuilder.resumedCopies]).
final class HtmlResumedCopies {
  HtmlResumedCopies._(this._elements, this._texts);

  final Map<HtmlElement, HtmlElement> _elements;
  final Map<HtmlText, HtmlText> _texts;
}

/// How the elements of a run's state at its convergence boundary went into
/// the run that converged ([HtmlTreeBuilder.endRunConverged]), so that the
/// states the previous run took after that boundary can stand for the
/// converged run ([translate]).
final class HtmlRunConvergence {
  HtmlRunConvergence._(
    this._into,
    this._formatting,
    this._boundary,
    this._offsetDelta,
    this._stateOffsetDelta,
    this._stateLineDelta,
  );

  /// For each element open at the boundary: the element that took its
  /// children, how many more children that element held there, the text
  /// the boundary's last text went on in with how much longer it was there
  /// and where each ended, and where each element ended there.
  final Map<HtmlElement, _ConvergedEntry> _into;

  /// The previous run's active formatting entries at the boundary, each
  /// with the entry the converged run held for it.
  final Map<HtmlElement, HtmlElement> _formatting;

  /// The boundary in the offsets of the previous run's tree.
  final int _boundary;

  /// The offset the previous run's nodes after the boundary are moved by to
  /// reach the converged run's source.
  final int _offsetDelta;

  /// The offset and line the previous run's states were moved by, which
  /// every state of that run shares.
  final int _stateOffsetDelta;
  final int _stateLineDelta;

  /// [state], a state the previous run took at a boundary after the
  /// convergence boundary, as the converged run holds it; `null` when an
  /// element open or an active formatting entry in it was made after the
  /// convergence boundary (the converged run holds it at the previous
  /// source's offsets), or when the text the boundary's last text went on
  /// in carries Markdown origins.
  HtmlRunBuilderState? translate(HtmlRunBuilderState state) {
    if (state.offsetDelta != _stateOffsetDelta ||
        state.lineDelta != _stateLineDelta) {
      return null;
    }
    final List<_OpenEntryState> entries = <_OpenEntryState>[];
    for (final _OpenEntryState entry in state._entries) {
      final HtmlElement element = entry.element;
      final _ConvergedEntry? into = _into[element];
      if (into == null ||
          (entry.literalEnd > into.literalEnd &&
              entry.literalEnd < _boundary)) {
        // An end the element took from content before the boundary is the
        // previous source's.
        return null;
      }
      if (element is _SkippedRun) {
        entries.add(
          _OpenEntryState(
            into.into,
            attrs: entry.attrs,
            childCount: 0,
            literalEnd: entry.literalEnd,
            skippedCount: entry.skippedCount,
            skippedParent: _into[entry.skippedParent]?.into,
          ),
        );
        continue;
      }
      final HtmlText? text = entry.text;
      final bool continued = text != null && identical(text, into.fromText);
      if (continued && (into.textHasOrigins || entry.textOrigins != 0)) {
        return null;
      }
      final HtmlNode? copied = text == null || continued
          ? null
          : into.gainedAt(entry.childCount - 1);
      entries.add(
        _OpenEntryState(
          into.into,
          attrs: entry.attrs,
          childCount: entry.childCount + into.childOffset,
          literalEnd: entry.literalEnd <= into.literalEnd
              ? into.intoLiteralEnd
              : entry.literalEnd + _offsetDelta,
          text: continued ? into.intoText : (copied as HtmlText?) ?? text,
          textLength: continued
              ? entry.textLength + into.textOffset
              : entry.textLength,
          textEnd: !continued
              ? (copied == null ? entry.textEnd : entry.textEnd + _offsetDelta)
              : entry.textEnd > into.fromTextEnd
              ? entry.textEnd + _offsetDelta
              : into.intoTextEnd,
          textOrigins: continued ? 0 : entry.textOrigins,
        ),
      );
    }
    final List<HtmlElement?> formatting = <HtmlElement?>[];
    for (final HtmlElement? entry in state._formatting) {
      if (entry == null) {
        formatting.add(null);
        continue;
      }
      final HtmlElement? mapped = _formatting[entry] ?? _into[entry]?.into;
      if (mapped == null) {
        return null;
      }
      formatting.add(mapped);
    }
    final List<HtmlElement?> containers = <HtmlElement?>[
      for (final HtmlElement? container in state._containers)
        container == null ? null : (_into[container]?.into ?? container),
    ];
    return state._copy(
      entries: entries,
      formatting: formatting,
      containers: containers,
      offsetDelta: 0,
      lineDelta: 0,
    );
  }
}

/// How one element open at a run's convergence boundary went into the run
/// that converged ([HtmlRunConvergence]).
@immutable
final class _ConvergedEntry {
  const _ConvergedEntry({
    required this.into,
    required this.childOffset,
    required this.literalEnd,
    required this.intoLiteralEnd,
    this.fromText,
    this.intoText,
    this.textOffset = 0,
    this.fromTextEnd = 0,
    this.intoTextEnd = 0,
    this.textHasOrigins = false,
    this.gainedFrom = 0,
    this.movesGained = false,
  });

  final HtmlElement into;
  final int childOffset;
  final int literalEnd;
  final int intoLiteralEnd;
  final HtmlText? fromText;
  final HtmlText? intoText;
  final int textOffset;
  final int fromTextEnd;
  final int intoTextEnd;
  final bool textHasOrigins;

  /// The index of the first child the element gained after the boundary,
  /// and whether [into] holds moved copies of those children.
  final int gainedFrom;
  final bool movesGained;

  /// The moved copy [into] holds of the child at [index] of the element,
  /// one it gained after the boundary; `null` when that child is not one,
  /// or [into] holds it as it is.
  HtmlNode? gainedAt(int index) => movesGained && index >= gainedFrom
      ? into._childAt(index + childOffset)
      : null;
}

/// The tree [buildHtmlTree] builds from one HTML fragment, or a tree made
/// from one: [sanitizeHtmlTree]'s, [replayHtmlTree]'s and
/// [wrapRootImagesInParagraphs]'s.
final class HtmlTree {
  HtmlTree._(this.root, this.names, this.repairs, this.elementKinds)
    : filteredElements = false,
      replayCanChange = false;

  /// A tree whose nodes are made from another tree's, or are another
  /// tree's, named through that tree's [names]: [repairs] and
  /// [elementKinds] are those of the built tree it comes from,
  /// [filteredElements] says whether the sanitizer that made it unwrapped or
  /// removed an element, and [replayCanChange] whether it did so where a
  /// second reading can place a node elsewhere.
  HtmlTree.derived(
    this.root,
    this.names, {
    required this.repairs,
    required this.elementKinds,
    required this.filteredElements,
    required this.replayCanChange,
  });

  /// The fragment's root, the `html` element HTML5's fragment parsing
  /// builds under, whose children are the fragment's nodes.
  final HtmlElement root;

  /// The names of the tree's elements by tag id.
  final HtmlTagNames names;

  /// The repairs the builder made while building the tree, one bit each:
  /// [fosteredRepair], [furthestBlockRepair] and
  /// [tableClosedByTableRepair]; 0 when it made none.
  final int repairs;

  /// The bit of [repairs] for a node fostered: inserted, as HTML5's foster
  /// parenting inserts it, before the open `table` it was met in rather
  /// than inside it.
  static const int fosteredRepair = 1 << 0;

  /// The bit of [repairs] for the adoption agency's furthest-block step,
  /// which moves a furthest block out of the formatting element it was
  /// opened in.
  static const int furthestBlockRepair = 1 << 1;

  /// The bit of [repairs] for a `table` closed by a `<table>` start tag met
  /// while it was open.
  static const int tableClosedByTableRepair = 1 << 2;

  /// The kinds of element the builder created while building the tree, one
  /// bit each: [listElements], [imageElements], [footnoteSectionNodes] and
  /// [footnoteBackrefs], with [droppedHeadings] for those it did not; 0 when
  /// it created none. A clear bit says the tree holds no element of that kind,
  /// since every other node of a tree is the
  /// builder's element or a copy of one; a set bit says only that the builder
  /// created one, which a filter may have removed since.
  final int elementKinds;

  /// The bit of [elementKinds] for an HTML `ul` or `ol`.
  static const int listElements = 1 << 0;

  /// The bit of [elementKinds] for an image ([isHtmlImage]).
  static const int imageElements = 1 << 1;

  /// The bit of [elementKinds] for a node built or closed while feeding a
  /// footnote section.
  static const int footnoteSectionNodes = 1 << 2;

  /// The bit of [elementKinds] for the back references of a footnote
  /// definition: an element that stands for them, or the definition's last
  /// paragraph.
  static const int footnoteBackrefs = 1 << 3;

  /// The bit of [elementKinds] for a Markdown block that holds a heading and
  /// has no element, its tag past a depth bound or out of place.
  static const int droppedHeadings = 1 << 4;

  /// Whether [sanitizeHtmlTree] unwrapped or removed an element, or dropped
  /// the marker of a tag it unwraps, when it made this tree; `false` for a
  /// tree the builder built.
  final bool filteredElements;

  /// Whether [sanitizeHtmlTree], when it made this tree, filtered it where
  /// the tree builder, reading the tree again ([replayHtmlTree]), can place
  /// a node elsewhere than the tree holds it; `false` for a tree the builder
  /// built.
  ///
  /// Each filter the sanitizer makes is one of:
  /// - an element removed with its content, which leaves the nodes around
  ///   it as the builder placed them;
  /// - an element unwrapped that bounds no scope, is no formatting element,
  ///   is closed by no implied end tag and sets no insertion mode, whose
  ///   content holds no marker, whose parent is none of the elements whose
  ///   current-node rules or table modes read their children, whose direct
  ///   children are no `rb`, `rp`, `rt` or `rtc`, and, for a special
  ///   element other than `address`, `div` and `p`, which stops the `li`,
  ///   `dd` and `dt` start tags' walk, whose content holds no `li`, `dd` or
  ///   `dt` that walk reaches;
  /// - any other: an `a` unwrapped, a marker dropped, an element unwrapped
  ///   that is none of the above.
  ///
  /// The first two leave every node where the second reading places it,
  /// once texts the filter brings together are joined as "insert a
  /// character" joins them, which the sanitizer does; the third sets this.
  final bool replayCanChange;

  /// Whether the builder that read the tree's fragment ([resolveHtmlTree])
  /// stood at base once it had taken the whole fragment, before the end of
  /// the input closed anything ([HtmlTreeBuilder.isAtRunBase]): a run of the
  /// document stream that feeds the fragment from base at the top level is
  /// at base after it, and the fragment maps back to its own block. For a
  /// run's tree, whether the run ended at base ([HtmlTreeBuilder.endRun]).
  /// `false` for a tree neither marked.
  bool get endsAtRunBase => _endsAtRunBase;
  bool _endsAtRunBase = false;
}

/// The facts on which the tree builder's rows differ: GitHub's parser, the
/// legacy profile, and the HTML5 specification, which the conformance
/// suite runs on.
enum HtmlBuilderFacts {
  /// GitHub's parser, under the html5 profile.
  github(preLineFeeds: 3, copiesAnchors: false, selectInsertionModes: true),

  /// The legacy profile: the `a` rule as GitHub's, `select` as the
  /// specification parses it (the legacy tokenizer drops a `select` with
  /// its content, so no `select` start tag reaches the builder), and no
  /// line feed dropped after a `pre` (the converter drops one, as 0.2.1's
  /// view does).
  legacy(preLineFeeds: 0, copiesAnchors: false, selectInsertionModes: false),

  /// The HTML5 specification.
  specification(
    preLineFeeds: 1,
    copiesAnchors: true,
    selectInsertionModes: false,
  );

  const HtmlBuilderFacts({
    required this.preLineFeeds,
    required this.copiesAnchors,
    required this.selectInsertionModes,
  });

  /// How many leading line feeds the builder drops, one at a time, from the
  /// text right after a `pre`, `listing` or `textarea` start tag; any other
  /// character, a space among them, stops the drop.
  final int preLineFeeds;

  /// Whether the builder creates an `a` element other than for an `<a>`
  /// start tag: a copy of an `a` in the adoption agency's furthest-block
  /// step and inner loop, and an `a` from "reconstruct the active formatting
  /// elements". HTML5 creates each; GitHub creates none, while it creates
  /// every other formatting element where HTML5 does.
  final bool copiesAnchors;

  /// Whether a `select` start tag switches the builder to the "in select"
  /// and "in select in table" insertion modes, in which a `select` holds
  /// text and `option`, `optgroup`, `hr`, `script` and `template` elements
  /// and every other tag is ignored, as GitHub's parser builds it.
  ///
  /// Otherwise the builder parses a `select` as the specification that the
  /// pinned html5lib tree-construction data follows parses it: it holds
  /// markup as any element does, bounds "has an element in scope", a
  /// `select`, `input` or end tag of its own closes it, and when its
  /// selected `option` (its last `option` with a `selected` attribute, else
  /// its first) closes, that option's children are copied into its
  /// `selectedcontent` elements: the `selectedcontent` steps the pinned
  /// data exercises, and no others.
  final bool selectInsertionModes;
}

/// Builds the tree of the HTML fragment [html] in a `body` context: the
/// tree builder's entry.
///
/// [profile] is the tokenizer's ([HtmlTokenProfile]); [gfmTagFilter]
/// escapes the tags the GFM tag filter names before they open; [facts] is
/// the builder's row; [budgets] gives the two HTML depth bounds
/// ([MarkdownBudgets.maxHtmlBlockDepth] and
/// [MarkdownBudgets.maxHtmlInlineDepth]) the past-limit rule reads;
/// [surface] is the GitHub surface whose remove-with-content set applies
/// past those bounds ([htmlRemovesWithContent]), `null` where no surface
/// applies; every node records its literal offsets, and [trackLines] the
/// lines it starts and ends on, 0 otherwise; [controlFree] says [html]
/// comes from a document whose normalized source has no control site
/// ([firstGithubControlSite]), so its decoded text and attribute values
/// take no control replacement.
HtmlTree buildHtmlTree(
  String html, {
  required HtmlTokenProfile profile,
  required bool gfmTagFilter,
  required HtmlBuilderFacts facts,
  required MarkdownBudgets budgets,
  required MarkdownGithubSurface? surface,
  bool trackLines = false,
  bool controlFree = false,
}) {
  final HtmlTreeBuilder builder = HtmlTreeBuilder._obtain()
    ..reset(
      html,
      profile: profile,
      gfmTagFilter: gfmTagFilter,
      facts: facts,
      budgets: budgets,
      surface: surface,
      trackLines: trackLines,
      controlFree: controlFree,
    );
  final HtmlTree tree = builder.build();
  builder._release();
  return tree;
}

/// The second pass: [sanitized], a tree [sanitizeHtmlTree] returned or
/// one it returns unchanged, fed back through the tree builder
/// ([HtmlTreeBuilder]) under [facts], [budgets] and [surface] as tokens in
/// document order, with no serialization between.
///
/// Each element is taken as its start tag, its children and its end tag (a
/// void element as its start tag alone), each text as one character token
/// with no re-tokenizing and no character reference decoded, and each
/// marker as the start or end tag it stands for, so the past-limit rule
/// meets it at its depth and writes its marker again. The builder drops no
/// leading line feed after a `pre`, `listing` or `textarea` start tag: that
/// drop is the first pass's, taken from the tokens the author wrote. Every
/// node the replay builds in the place of one keeps that node's literal
/// offsets and lines.
///
/// Where the first tree was built with no repair and nothing was filtered
/// from it, the replay builds the same tree: the tree is a fixed point of
/// the round trip. So is a tree the sanitizer filtered only where no
/// element's place can change ([HtmlTree.replayCanChange]), so
/// [resolveHtmlTree] replays only a tree that needs it.
HtmlTree replayHtmlTree(
  HtmlTree sanitized, {
  required HtmlBuilderFacts facts,
  required MarkdownBudgets budgets,
  required MarkdownGithubSurface? surface,
  required bool softBreakAsHardBreak,
}) {
  assert(() {
    _htmlTreeReplays.current?.count++;
    return true;
  }());
  final HtmlTreeBuilder builder = HtmlTreeBuilder._obtain()
    ..reset(
      '',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: facts,
      budgets: budgets,
      surface: surface,
      trackLines: true,
      controlFree: false,
      names: sanitized.names,
    );
  final HtmlTree tree = builder._replay(
    sanitized,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  builder._release();
  return tree;
}

final DebugCounterSlot<DebugStepCount> _htmlTreeReplays =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _htmlTreeBuilderCreations =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _openBlockRawHtmlTokenizings =
    DebugCounterSlot<DebugStepCount>();

final DebugCounterSlot<DebugStepCount> _atomicBlockFeeds =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of Markdown
/// blocks a run of the document stream fed as one atomic element token
/// inside [action] ([HtmlTreeBuilder.feedClosedBlock]). Counted in debug
/// builds only.
@visibleForTesting
(T, int) countAtomicBlockFeeds<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _atomicBlockFeeds.run(counter, action);
  return (result, counter.count);
}

/// Where the nodes of a block the document stream is about to feed go: the
/// current node, how many children it holds, the depth of the stack of open
/// elements, how many over-deep lists the run has started, and the text the block's first text may join (its length, end
/// and Markdown origin before the block).
typedef _BlockStart = ({
  HtmlElement parent,
  int before,
  int depth,
  int overDeepLists,
  HtmlText? lastText,
  int lastTextLength,
  int lastTextEnd,
  Object? lastTextOrigin,
  int lastTextFootnoteFlags,
});

/// By tag id, whether the element is one Markdown inline content writes
/// that HTML5 counts as a formatting element: [markdownElementTags] and
/// HTML5's formatting elements share `em`, `strong` and `code`, and `a`,
/// which an atomic block feed refuses on its own, is left out.
final List<bool> _markdownFormattingTagIds = () {
  final List<bool> ids = List<bool>.filled(_HtmlTag.values.length, false);
  for (final String tag in markdownElementTags) {
    final _HtmlTag? known = _knownHtmlTagAt(tag, 0, tag.length);
    if (known != null &&
        known != _HtmlTag.a &&
        _htmlTagFactsOf(known.index) & _formattingFact != 0) {
      ids[known.index] = true;
    }
  }
  return List<bool>.unmodifiable(ids);
}();

/// Runs [action] and returns its result paired with the number of raw HTML
/// inline nodes of open Markdown blocks the tree builder took through its
/// tokenizer inside [action]: each node other than one whole start or end
/// tag. Counted in debug builds only.
@visibleForTesting
(T, int) countOpenBlockRawHtmlTokenizings<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _openBlockRawHtmlTokenizings.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _htmlTreeBuilderStackVisits =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of stack
/// entries the tree builds inside [action] read in their searches of the
/// stack of open elements: each element and skipped run a scope check, an
/// end tag's search, the reset of the insertion mode, foster parenting or
/// the adoption agency reads, and each entry of the skipped-run indexes
/// those searches read. Counted in debug builds only.
@visibleForTesting
(T, int) countHtmlTreeBuilderStackVisits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlTreeBuilderStackVisits.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of second
/// passes ([replayHtmlTree]) run inside [action]. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countHtmlTreeReplays<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlTreeReplays.run(counter, action);
  return (result, counter.count);
}

/// Runs [action] and returns its result paired with the number of tree
/// builders ([HtmlTreeBuilder]) created inside [action]: the builds and
/// replays one after another reuse one builder. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countHtmlTreeBuilderCreations<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _htmlTreeBuilderCreations.run(counter, action);
  return (result, counter.count);
}

/// What the spare tree builder ([HtmlTreeBuilder]) holds of the last tree
/// it built, by the name of each holding: the entries of each list and map,
/// the code units of each copy of the fragment, and 1 for a root or a table
/// of names that is the tree's. Each is 0 once a build has given the
/// builder back; the map is empty while no builder is spare.
@visibleForTesting
Map<String, int> debugHtmlTreeBuilderSpareHoldings() =>
    HtmlTreeBuilder._spare?._holdings() ?? const <String, int>{};

/// The tree of the raw HTML fragment [html] under [options] with
/// [MarkdownOptions.resolveHtml] on: GitHub's pipeline, in order.
///
/// 1. Pass 1: [buildHtmlTree] under the html5 profile and GitHub's builder
///    row, with [MarkdownOptions.gfmTagFilter], [MarkdownOptions.budgets]
///    and [MarkdownOptions.githubSurface].
/// 2. [sanitizeHtmlTree] under [MarkdownOptions.htmlTagSet] and the
///    surface.
/// 3. Pass 2, only when pass 1 recorded a repair ([HtmlTree.repairs]) or
///    the sanitizer filtered the tree where a second reading can place a
///    node elsewhere ([HtmlTree.replayCanChange]): [replayHtmlTree], then
///    [sanitizeHtmlTree] again, which sanitizing's idempotence makes the
///    last filter. A tree filtered only where no node's place can change
///    is the tree pass 2 would build, so it skips pass 2. The first filter
///    joins the texts it brings together, as pass 2's builder would; the
///    filter after pass 2 leaves them two texts, as GitHub's sanitizer
///    leaves its last tree.
/// 4. [wrapRootImagesInParagraphs], when [wrapsRootImages]: the root is the
///    top level of the document, not the place of a block in a container.
/// 5. [nestResolvedHtmlLists] when `options.listNesting == MarkdownListNesting.github`.
///
/// [trackLines] records the lines of each node in pass 1, which pass 2
/// keeps; [controlFree] is [buildHtmlTree]'s; [inheritedListAncestry] carries
/// the enclosing list depth when GitHub list nesting is active.
HtmlTree resolveHtmlTree(
  String html,
  MarkdownOptions options, {
  bool trackLines = false,
  bool controlFree = false,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = true,
}) => _resolveHtmlTree(
  html,
  options,
  trackLines: trackLines,
  controlFree: controlFree,
  inheritedListAncestry: inheritedListAncestry,
  wrapsRootImages: wrapsRootImages,
)!;

/// [resolveHtmlTree], or, with [onlyAtRunBase], null when the builder does
/// not stand at base once it has read [html] ([HtmlTree.endsAtRunBase]): the
/// steps after pass 1 then run for no tree.
HtmlTree? _resolveHtmlTree(
  String html,
  MarkdownOptions options, {
  required bool trackLines,
  required bool controlFree,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = true,
  bool onlyAtRunBase = false,
}) {
  final MarkdownGithubSurface surface = options.githubSurface;
  final HtmlTreeBuilder builder = HtmlTreeBuilder._obtain()
    ..reset(
      html,
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: options.gfmTagFilter,
      facts: HtmlBuilderFacts.github,
      budgets: options.budgets,
      surface: surface,
      trackLines: trackLines,
      controlFree: controlFree,
    );
  builder._takeInput();
  final bool endsAtRunBase = builder.isAtRunBase();
  if (onlyAtRunBase && !endsAtRunBase) {
    builder._release();
    return null;
  }
  builder._endOfFile();
  final HtmlTree built = HtmlTree._(
    builder.root,
    builder.names,
    builder._repairs,
    builder._elementKinds,
  );
  builder._release();
  HtmlTree tree = sanitizeHtmlTree(
    built,
    tagSet: options.htmlTagSet,
    surface: surface,
    options: options,
  );
  if (built.repairs != 0 || tree.replayCanChange) {
    tree = sanitizeHtmlTree(
      replayHtmlTree(
        tree,
        facts: HtmlBuilderFacts.github,
        budgets: options.budgets,
        surface: surface,
        softBreakAsHardBreak: options.softBreakAsHardBreak,
      ),
      tagSet: options.htmlTagSet,
      surface: surface,
      options: options,
      joinTexts: false,
    );
  } else {
    assert(
      !tree.filteredElements || _replaysToItself(tree, options),
      'a tree filtered where no node can move replays to itself',
    );
  }
  if (wrapsRootImages) {
    tree = wrapRootImagesInParagraphs(tree);
  }
  if (options.listNesting == MarkdownListNesting.github) {
    tree = nestResolvedHtmlLists(
      tree,
      options: options,
      budgets: options.budgets,
      inheritedListAncestry: inheritedListAncestry,
    );
  }
  // Every step of the pipeline gives a tree of this reading's own, or the
  // one it was given.
  tree._endsAtRunBase = endsAtRunBase;
  return tree;
}

final DebugCounterSlot<DebugStepCount> _resolvedListNestingWalks =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of trees
/// [nestResolvedHtmlLists] walked inside [action]. Counted in debug builds
/// only.
@visibleForTesting
(T, int) countResolvedListNestingWalks<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _resolvedListNestingWalks.run(counter, action);
  return (result, counter.count);
}

final DebugCounterSlot<DebugStepCount> _listNestingVisits =
    DebugCounterSlot<DebugStepCount>();

/// Runs [action] and returns its result paired with the number of elements
/// [nestResolvedHtmlLists] read the children of inside [action]. Counted in
/// debug builds only.
@visibleForTesting
(T, int) countListNestingVisits<T>(T Function() action) {
  final DebugStepCount counter = DebugStepCount();
  final T result = _listNestingVisits.run(counter, action);
  return (result, counter.count);
}

/// Applies GitHub's list-nesting depth cap to [tree]: the tags of a `ul` or
/// `ol` inside [ListAncestry.limit] lists of its own kind are taken out, and
/// what is left is read again by HTML5's rules ([replayHtmlTree]), as GitHub
/// parses what its filter leaves. Those rules place the items: a `<li>`
/// start tag closes the item around it through formatting elements, `div`,
/// `p` and `address`, so the items join the outer list and what followed
/// the inner list stands in the outer list, while inside any other element,
/// a heading or a `blockquote`, an item stays with no list around it.
/// Returns [tree] itself when it holds no over-deep list, with no walk when
/// its builder created no list ([HtmlTree.listElements]).
///
/// Counts open `ul` and `ol` elements separately from [inheritedListAncestry],
/// resetting the count inside `table`, `td`, `th`, `caption`, and `dl`. Two
/// over-deep lists stay: a Markdown list no item holds directly
/// ([ListPlacement.keepAsHost]), and a raw list with nothing but the root
/// around it that keeps its items where they are, whose place in an outer
/// item [tree] does not hold.
///
/// [options] and [budgets] are those [tree] was built and sanitized under.
HtmlTree nestResolvedHtmlLists(
  HtmlTree tree, {
  required MarkdownOptions options,
  required MarkdownBudgets budgets,
  ListAncestry inheritedListAncestry = ListAncestry.none,
}) {
  if ((tree.elementKinds & HtmlTree.listElements) == 0) {
    return tree;
  }
  assert(() {
    _resolvedListNestingWalks.current?.count++;
    return true;
  }());
  final HtmlElement root = tree.root;
  final HtmlElement nested = _withoutOverDeepLists(
    root,
    inheritedListAncestry,
    _ListHost.root,
  );
  if (identical(nested, root)) {
    return tree;
  }
  final MarkdownGithubSurface surface = options.githubSurface;
  return sanitizeHtmlTree(
    replayHtmlTree(
      HtmlTree.derived(
        nested,
        tree.names,
        repairs: tree.repairs,
        elementKinds: tree.elementKinds,
        filteredElements: tree.filteredElements,
        replayCanChange: tree.replayCanChange,
      ),
      facts: HtmlBuilderFacts.github,
      budgets: budgets,
      surface: surface,
      softBreakAsHardBreak: options.softBreakAsHardBreak,
    ),
    tagSet: options.htmlTagSet,
    surface: surface,
    options: options,
    joinTexts: false,
  );
}

/// The element a `<li>` start tag's walk of the open elements stops at from
/// where a list stands: an item, which the tag closes, the root of the tree,
/// or another special element, in which the item stays.
enum _ListHost { item, root, other }

bool _isHtmlListTag(HtmlElement element) =>
    element.namespace == HtmlNamespace.html &&
    (element.tagId == _HtmlTag.ul.index || element.tagId == _HtmlTag.ol.index);

/// Whether [list] is a `ul` or `ol` that loses its tags
/// ([nestResolvedHtmlLists]) with [ancestry] around it and [host] the
/// element that takes its items.
bool _dropsListTags(HtmlElement list, ListAncestry ancestry, _ListHost host) {
  if (!_isHtmlListTag(list) ||
      !ancestry.overDeep(ordered: list.tagId == _HtmlTag.ol.index)) {
    return false;
  }
  return list._isMarkdownOrigin
      ? placementOf(parentIsItem: host == _ListHost.item) ==
            ListPlacement.spliceIntoParentList
      : host != _ListHost.root;
}

/// [element] with the tags of each over-deep list below it taken out, or
/// [element] itself when it holds none. [ancestry] counts the lists around
/// [element] and [host] is what a list standing where [element] stands has
/// around it. No node of [element]'s tree is written but for the record
/// below.
///
/// An element whose flow a run records ([_ElementFlow]) that holds no such
/// list under an ancestry holds none in a later walk under the same one,
/// its subtree being the same: a walk records the ancestry on the element
/// and a later one reads it. A copy a resumed run made of such an element
/// shares that element's first children, which hold none either.
HtmlElement _withoutOverDeepLists(
  HtmlElement element,
  ListAncestry ancestry,
  _ListHost host,
) {
  if (element._nestedAs == ancestry) {
    return element;
  }
  assert(() {
    _listNestingVisits.current?.count++;
    return true;
  }());
  final List<HtmlNode> children = element.children;
  if (children.isEmpty) {
    return element;
  }
  final int tagId = element.tagId;
  ListAncestry inside = ancestry;
  _ListHost innerHost = host;
  if (element.namespace == HtmlNamespace.html) {
    if (_isHtmlListTag(element)) {
      inside = ancestry.enter(ordered: tagId == _HtmlTag.ol.index);
    } else if (_resetsListAncestryTagIds.contains(tagId)) {
      inside = ListAncestry.none;
    }
    if (tagId == _HtmlTag.li.index) {
      innerHost = _ListHost.item;
    } else if (tagId != _HtmlTag.html.index &&
        _htmlTagFactsOf(tagId) & _specialFact != 0 &&
        !_walkPassesTagIds.contains(tagId)) {
      innerHost = _ListHost.other;
    }
  }
  final ({HtmlElement from, int shared})? prefix = htmlSharedPrefixOf(element);
  final int shared =
      prefix != null &&
          prefix.from._nestedAs == ancestry &&
          prefix.shared <= children.length
      ? prefix.shared
      : 0;
  List<HtmlNode>? out;
  for (int i = shared; i < children.length; i++) {
    final HtmlNode child = children[i];
    if (child is! HtmlElement) {
      out?.add(child);
      continue;
    }
    if (_dropsListTags(child, inside, innerHost)) {
      out ??= List<HtmlNode>.of(children.sublist(0, i));
      _appendListContent(child, inside, innerHost, out);
      continue;
    }
    final HtmlElement kept = _withoutOverDeepLists(child, inside, innerHost);
    if (out == null && !identical(kept, child)) {
      out = List<HtmlNode>.of(children.sublist(0, i));
    }
    out?.add(kept);
  }
  if (out == null) {
    element._nestedAs = ancestry;
    return element;
  }
  return copyHtmlElementWith(element, element.attrs, out);
}

/// Appends to [out] what is inside [list], a list that loses its tags, with
/// the tags of each over-deep list below it taken out.
void _appendListContent(
  HtmlElement list,
  ListAncestry ancestry,
  _ListHost host,
  List<HtmlNode> out,
) {
  for (final HtmlNode node in list.children) {
    if (node is! HtmlElement) {
      out.add(node);
    } else if (_dropsListTags(node, ancestry, host)) {
      _appendListContent(node, ancestry, host, out);
    } else {
      out.add(_withoutOverDeepLists(node, ancestry, host));
    }
  }
}

/// The tag ids of the elements inside which lists count from none again.
final Set<int> _resetsListAncestryTagIds = <int>{
  for (final String name in const <String>[
    'table',
    'td',
    'th',
    'caption',
    'dl',
  ])
    htmlModelTagIdOf(name),
};

/// Callback writing a Markdown-origin inline element carried inside an
/// open-block [HtmlTree], invoking [writeChildren] to serialize its tree
/// children in place when it is a container. Pass `inAnchor: true` when the
/// callback writes an `<a>` element around [writeChildren].
typedef OpenBlockMarkdownInlineWriter =
    void Function(
      StringBuffer out,
      MarkdownInlineNode node,
      void Function({bool inAnchor})? writeChildren,
    );

/// Whether [tree] is a single-container open-block HTML tree produced by
/// [resolveOpenBlockInlines] (a single Markdown-origin `<p>`, `<li>`, or
/// `<h1..h6>` element under `tree.root`).
bool isOpenBlockHtmlTree(HtmlTree tree) {
  final List<HtmlNode> children = tree.root.children;
  if (children.length != 1) {
    return false;
  }
  final HtmlNode first = children[0];
  return first is HtmlElement && first._isMarkdownOrigin;
}

bool _elementHasStructuralBlockDescendant(HtmlElement elem) {
  for (int i = 0; i < elem.children.length; i++) {
    final HtmlNode child = elem.children[i];
    if (child is HtmlElement) {
      if (_isStructuralBlockTag(child.tagId) ||
          _elementHasStructuralBlockDescendant(child)) {
        return true;
      }
    }
  }
  return false;
}

/// Whether [tree] is a split tight-list-item open-block tree (a single
/// Markdown-origin `<li>` under `tree.root` holding at least one structural
/// block descendant).
bool isOpenBlockSplitListItemTree(HtmlTree tree) {
  final List<HtmlNode> children = tree.root.children;
  if (children.length != 1) {
    return false;
  }
  final HtmlNode first = children[0];
  return first is HtmlElement &&
      first._isMarkdownOrigin &&
      first.namespace == HtmlNamespace.html &&
      first.tagId == _HtmlTag.li.index &&
      _elementHasStructuralBlockDescendant(first);
}

/// Whether [tree] is an open-block heading-group tree (a single
/// Markdown-origin `<h1>`–`<h6>` under `tree.root` holding at least one
/// structural block descendant).
bool isOpenBlockHeadingGroupTree(HtmlTree tree) {
  final List<HtmlNode> children = tree.root.children;
  if (children.length != 1) {
    return false;
  }
  final HtmlNode first = children[0];
  if (first is! HtmlElement ||
      !first._isMarkdownOrigin ||
      first.namespace != HtmlNamespace.html) {
    return false;
  }
  final int id = first.tagId;
  final bool isHeading =
      id == _HtmlTag.h1.index ||
      id == _HtmlTag.h2.index ||
      id == _HtmlTag.h3.index ||
      id == _HtmlTag.h4.index ||
      id == _HtmlTag.h5.index ||
      id == _HtmlTag.h6.index;
  return isHeading && _elementHasStructuralBlockDescendant(first);
}

/// Whether an open Markdown block's resolved [tree] requires block-level
/// conversion (either its wrapper element split into multiple root children or
/// its surviving wrapper contains a structural block descendant).
bool openBlockTreeNeedsSplit(HtmlTree tree, {required int containerTagId}) {
  final List<HtmlNode> rootChildren = tree.root.children;
  if (rootChildren.length != 1) {
    return true;
  }
  final HtmlNode first = rootChildren[0];
  if (first is! HtmlElement ||
      first.namespace != HtmlNamespace.html ||
      first.tagId != containerTagId ||
      !first._isMarkdownOrigin) {
    return true;
  }
  return _elementHasStructuralBlockDescendant(first);
}

/// Serializes the direct children of [container] inside a resolved open-block
/// [tree] to HTML, delegating Markdown-origin inline nodes to
/// [writeMarkdownInline] without re-running raw-HTML dollar math or raw-HTML
/// text autolinking on Markdown text.
String serializeResolvedHtmlChildren(
  HtmlTree tree,
  HtmlElement container, {
  required MarkdownOptions options,
  List<MarkdownBlockNode> blocks = const <MarkdownBlockNode>[],
  List<({HtmlElement element, List<int> path})> headingBindings =
      const <({HtmlElement element, List<int> path})>[],
  String idPrefix = userContentIdPrefix,
  MarkdownLinkFilter? linkFilter,
  bool injectHeadingSlugIds = false,
  bool injectExplicitHeadingIds = false,
  bool controlFree = false,
  bool inAnchor = false,
  OpenBlockMarkdownInlineWriter? writeMarkdownInline,
}) => serializeResolvedHtmlChildrenRange(
  tree,
  container,
  0,
  container.children.length,
  options: options,
  blocks: blocks,
  headingBindings: headingBindings,
  idPrefix: idPrefix,
  linkFilter: linkFilter,
  injectHeadingSlugIds: injectHeadingSlugIds,
  injectExplicitHeadingIds: injectExplicitHeadingIds,
  controlFree: controlFree,
  inAnchor: inAnchor,
  writeMarkdownInline: writeMarkdownInline,
);

/// Serializes the child slice `[startNodeIndex, endNodeIndex)` of [container]
/// inside a resolved open-block [tree] to HTML.
String serializeResolvedHtmlChildrenRange(
  HtmlTree tree,
  HtmlElement container,
  int startNodeIndex,
  int endNodeIndex, {
  required MarkdownOptions options,
  List<MarkdownBlockNode> blocks = const <MarkdownBlockNode>[],
  List<({HtmlElement element, List<int> path})> headingBindings =
      const <({HtmlElement element, List<int> path})>[],
  String idPrefix = userContentIdPrefix,
  MarkdownLinkFilter? linkFilter,
  bool injectHeadingSlugIds = false,
  bool injectExplicitHeadingIds = false,
  bool controlFree = false,
  bool inAnchor = false,
  OpenBlockMarkdownInlineWriter? writeMarkdownInline,
}) {
  final List<HtmlNode> children = container.children;
  final int start = startNodeIndex < 0 ? 0 : startNodeIndex;
  final int end = endNodeIndex > children.length
      ? children.length
      : endNodeIndex;
  return _serializeResolvedHtmlNodes(
    tree,
    children,
    start,
    end,
    options: options,
    blocks: blocks,
    headingBindings: headingBindings,
    idPrefix: idPrefix,
    linkFilter: linkFilter,
    injectHeadingSlugIds: injectHeadingSlugIds,
    injectExplicitHeadingIds: injectExplicitHeadingIds,
    controlFree: controlFree,
    rawHtmlTextTransforms: false,
    trimAllAsciiWs: false,
    inAnchor: inAnchor,
    writeMarkdownInline: writeMarkdownInline,
  );
}

/// Serializes a resolved [HtmlTree] (or the root child slice
/// `[startNodeIndex, endNodeIndex)`) to HTML matching GitHub's export pipeline.
///
/// A heading element (`h1`..`h6`) with no author `id` attribute takes its id
/// from the [HeadingNode] bound to it in [headingBindings], read against
/// [blocks] via [resolveHeadingAtPath], wherever the element stands, table
/// cells and captions included: the heading's own `{#id}` under
/// [MarkdownOptions.explicitHeadingIds] when [injectExplicitHeadingIds] is set,
/// otherwise its deduplicated slug when [injectHeadingSlugIds] is set. A
/// heading inside another heading takes no slug. Elements without
/// an explicit `<summary>` inside `<details>` receive the default
/// [detailsDefaultSummaryLabel] summary. Text nodes run the raw-HTML dollar
/// math pass before escaped-form GFM autolinking on surfaces where raw-HTML
/// text autolinking is active. Past-limit skipped-tag markers write their
/// sanitized start and end tags verbatim in document order.
String serializeResolvedHtml(
  HtmlTree tree, {
  required MarkdownOptions options,
  List<MarkdownBlockNode> blocks = const <MarkdownBlockNode>[],
  List<({HtmlElement element, List<int> path})> headingBindings =
      const <({HtmlElement element, List<int> path})>[],
  String idPrefix = userContentIdPrefix,
  MarkdownLinkFilter? linkFilter,
  bool injectHeadingSlugIds = true,
  bool injectExplicitHeadingIds = true,
  bool controlFree = false,
  int startNodeIndex = 0,
  int? endNodeIndex,
}) {
  final List<HtmlNode> rootChildren = tree.root.children;
  final int start = startNodeIndex < 0 ? 0 : startNodeIndex;
  final int end = endNodeIndex == null || endNodeIndex > rootChildren.length
      ? rootChildren.length
      : endNodeIndex;
  return _serializeResolvedHtmlNodes(
    tree,
    rootChildren,
    start,
    end,
    options: options,
    blocks: blocks,
    headingBindings: headingBindings,
    idPrefix: idPrefix,
    linkFilter: linkFilter,
    injectHeadingSlugIds: injectHeadingSlugIds,
    injectExplicitHeadingIds: injectExplicitHeadingIds,
    controlFree: controlFree,
    rawHtmlTextTransforms: true,
    trimAllAsciiWs: true,
    inAnchor: false,
    writeMarkdownInline: null,
  );
}

/// Writes the HTML of a Markdown leaf block that a run of the document
/// stream holds whole ([serializeFoldRunChildren]): [bare] for the
/// paragraph of a tight item, written without its `<p>`.
typedef FoldMarkdownBlockWriter =
    void Function(StringBuffer out, MarkdownBlockNode block, bool bare);

/// Writes the first [count] children (a list's items) of [container], a
/// Markdown container's node in the fold layer, as the export writes them
/// inside that container, the last one's line feed included: [tight] for a
/// tight item, whose paragraphs are written without their `<p>`.
typedef FoldKeptChildrenWriter =
    void Function(
      StringBuffer out,
      MarkdownBlockNode container,
      int count, {
      required bool tight,
    });

/// Whether [mark] records a Markdown leaf block, not a container.
bool _isFoldLeafMark(_MarkdownBlockMark mark) => switch (mark.block) {
  ListNode() ||
  ListItemNode() ||
  BlockQuoteNode() ||
  AlertNode() ||
  FootnoteSectionNode() ||
  FootnoteDefinitionNode() => false,
  _ => true,
};

/// Package-internal: serializes the children `[startNodeIndex,
/// endNodeIndex)` of [home], an element of [tree], the tree of a run of
/// the document stream, as the HTML export writes a run: raw HTML through
/// the sanitizer's output as [serializeResolvedHtml] writes it, each
/// Markdown leaf block the run holds whole through [writeMarkdownBlock],
/// and each Markdown inline node fed as its parse form through
/// [writeMarkdownInline].
///
/// A [home] below the root is a Markdown container the run was seeded
/// with, whose start tag the export writes itself, with the line feed the
/// parse form wrote after it: a range from its first child leaves that
/// line feed out, so the run starts on the line after the block before it.
String serializeFoldRunChildren(
  HtmlTree tree,
  HtmlElement home,
  int startNodeIndex,
  int endNodeIndex, {
  required MarkdownOptions options,
  required FoldMarkdownBlockWriter writeMarkdownBlock,
  required FoldKeptChildrenWriter writeKeptChildren,
  required OpenBlockMarkdownInlineWriter writeMarkdownInline,
  List<MarkdownBlockNode> blocks = const <MarkdownBlockNode>[],
  List<({HtmlElement element, List<int> path})> headingBindings =
      const <({HtmlElement element, List<int> path})>[],
  String idPrefix = userContentIdPrefix,
  MarkdownLinkFilter? linkFilter,
  bool injectHeadingSlugIds = true,
  bool injectExplicitHeadingIds = true,
  bool controlFree = false,
  bool inAnchor = false,
}) {
  final List<HtmlNode> children = home.children;
  final int start = startNodeIndex < 0 ? 0 : startNodeIndex;
  return _serializeResolvedHtmlNodes(
    tree,
    children,
    start,
    endNodeIndex > children.length ? children.length : endNodeIndex,
    options: options,
    blocks: blocks,
    headingBindings: headingBindings,
    idPrefix: idPrefix,
    linkFilter: linkFilter,
    injectHeadingSlugIds: injectHeadingSlugIds,
    injectExplicitHeadingIds: injectExplicitHeadingIds,
    controlFree: controlFree,
    rawHtmlTextTransforms: true,
    trimAllAsciiWs: true,
    inAnchor: inAnchor,
    writeMarkdownInline: writeMarkdownInline,
    writeMarkdownBlock: writeMarkdownBlock,
    writeKeptChildren: writeKeptChildren,
    foldHome: home._blockMark,
    dropsLeadingLineFeed:
        start == 0 &&
        !identical(home, tree.root) &&
        (home._blockMark?.leadsWithLineFeed ?? false),
  );
}

String _serializeResolvedHtmlNodes(
  HtmlTree tree,
  List<HtmlNode> nodes,
  int start,
  int end, {
  FoldMarkdownBlockWriter? writeMarkdownBlock,
  FoldKeptChildrenWriter? writeKeptChildren,
  _MarkdownBlockMark? foldHome,
  required MarkdownOptions options,
  required List<MarkdownBlockNode> blocks,
  required List<({HtmlElement element, List<int> path})> headingBindings,
  required String idPrefix,
  required MarkdownLinkFilter? linkFilter,
  required bool injectHeadingSlugIds,
  required bool injectExplicitHeadingIds,
  required bool controlFree,
  required bool rawHtmlTextTransforms,
  required bool trimAllAsciiWs,
  required bool inAnchor,
  required OpenBlockMarkdownInlineWriter? writeMarkdownInline,
  bool dropsLeadingLineFeed = false,
}) {
  if (start >= end) {
    return '';
  }

  Map<HtmlElement, HeadingNode>? headingByElement;
  if (headingBindings.isNotEmpty && blocks.isNotEmpty) {
    headingByElement = Map<HtmlElement, HeadingNode>.identity();
    for (final ({HtmlElement element, List<int> path}) binding
        in headingBindings) {
      final HeadingNode? resolved = resolveHeadingAtPath(blocks, binding.path);
      if (resolved != null) {
        headingByElement[binding.element] = resolved;
      }
    }
  }

  final HtmlTagNames names = tree.names;
  final MarkdownUrlPolicy urlPolicy = options.urlPolicy;
  final MarkdownUrlPolicy imagePolicy = options.effectiveImageUrlPolicy;
  final bool lowercaseIds = lowercasesAuthorIds(options);
  final bool canAutolink =
      rawHtmlTextTransforms &&
      options.gfmAutolinks &&
      githubSurfaceFacts(options.githubSurface).autolinksRawHtmlText;
  final bool canMath =
      rawHtmlTextTransforms &&
      options.math &&
      options.mathSyntax.readsGithubForms;
  final bool canEmoji = rawHtmlTextTransforms && options.emoji;
  final bool engineCaptionKept =
      options.htmlTagSet == MarkdownHtmlTagSet.engine &&
      engineHtmlBlockTags.contains('caption');

  final StringBuffer out = StringBuffer();
  int autolinkSkipDepth = 0;
  int emojiSkipDepth = 0;
  int foreignDepth = 0;
  int anchorDepth = inAnchor ? 1 : 0;

  bool isWholeDisplayMathContainerTagId(int tagId) =>
      tagId == _HtmlTag.p.index ||
      tagId == _HtmlTag.div.index ||
      tagId == _HtmlTag.td.index ||
      tagId == _HtmlTag.th.index ||
      tagId == _HtmlTag.li.index ||
      tagId == _HtmlTag.blockquote.index ||
      tagId == _HtmlTag.dd.index ||
      tagId == _HtmlTag.center.index ||
      tagId == _HtmlTag.caption.index;

  int firstDirectChildTagIndex(List<HtmlNode> children, int tagId) {
    for (int i = 0; i < children.length; i++) {
      final HtmlNode child = children[i];
      if (child is HtmlElement &&
          child.namespace == HtmlNamespace.html &&
          child.tagId == tagId) {
        return i;
      }
    }
    return -1;
  }

  void writeDisplayMath(String latex) {
    out.write('<div class="math math-display">\$\$\n');
    writeEscapedHtml(out, latex);
    out.write('\n\$\$</div>');
  }

  String? cleanedIdAttrOf(List<HtmlAttribute> attrs) {
    for (int i = 0; i < attrs.length; i++) {
      final HtmlAttribute attr = attrs[i];
      if (!attr.hasValue || attr.name.toLowerCase() != 'id') {
        continue;
      }
      final String cleaned = githubAuthorIdOf(
        attr.value,
        lowercase: lowercaseIds,
        controlFree: controlFree,
      );
      return cleaned.isEmpty ? null : cleaned;
    }
    return null;
  }

  bool writeAttrs(
    String lowerTag,
    List<HtmlAttribute> attrs, {
    required bool isKeptCaption,
    bool omitId = false,
  }) {
    bool emittedIdAttr = false;
    for (int i = 0; i < attrs.length; i++) {
      final HtmlAttribute attr = attrs[i];
      final String name = attr.name;
      final String lowerName = name.toLowerCase();
      if (omitId && lowerName == 'id') {
        continue;
      }
      if (!attr.hasValue) {
        if (isKeptCaption && (lowerName == 'id' || lowerName == 'name')) {
          continue;
        }
        if (githubBooleanHtmlAttrs.contains(lowerName)) {
          out
            ..write(' ')
            ..write(name)
            ..write('=""');
        } else {
          out
            ..write(' ')
            ..write(name);
          if (lowerName == 'id') {
            emittedIdAttr = true;
          }
        }
        continue;
      }
      if (isGithubHtmlUrlAttribute(lowerName)) {
        final String? url = githubHtmlUrlAttributeValue(
          lowerTag,
          lowerName,
          attr.value,
          sanitizeUrls: options.sanitizeUrls,
          urlPolicy: urlPolicy,
          imagePolicy: imagePolicy,
          linkFilter: linkFilter,
        );
        if (url == null) {
          continue;
        }
        out
          ..write(' ')
          ..write(name)
          ..write('="');
        writeEscapedHtml(out, url);
        out.write('"');
        continue;
      }
      if (lowerName == 'id' || lowerName == 'name') {
        final String cleanedId = githubAuthorIdOf(
          attr.value,
          lowercase: lowercaseIds,
          controlFree: controlFree,
        );
        if (cleanedId.isEmpty || isKeptCaption) {
          continue;
        }
        out
          ..write(' ')
          ..write(name)
          ..write('="');
        writeEscapedHtml(out, ensureIdPrefix(cleanedId, idPrefix));
        out.write('"');
        if (lowerName == 'id') {
          emittedIdAttr = true;
        }
        continue;
      }
      out
        ..write(' ')
        ..write(name)
        ..write('="');
      writeEscapedHtml(out, attr.value);
      out.write('"');
    }
    return emittedIdAttr;
  }

  void writeRawPlainSlice(String slice) {
    if (slice.isEmpty) {
      return;
    }
    if (canEmoji && emojiSkipDepth == 0 && foreignDepth == 0) {
      final ({String text, List<int>? edits})? expanded = expandEmojiShortcodes(
        slice,
        options.emojiSet,
        rule: options.emojiRule,
      );
      if (expanded != null) {
        _writeEscapedHtmlText(out, expanded.text);
        return;
      }
    }
    _writeEscapedHtmlText(out, slice);
  }

  void writeTextSlice(String slice) {
    if (slice.isEmpty) {
      return;
    }
    if (!canAutolink ||
        autolinkSkipDepth > 0 ||
        foreignDepth > 0 ||
        _isAllHtmlAsciiWs(slice)) {
      writeRawPlainSlice(slice);
      return;
    }
    final List<TextAutolinkMatch> links = findGithubRawHtmlTextAutolinks(
      slice,
      sanitizeUrls: options.sanitizeUrls,
      urlPolicy: urlPolicy,
      linkFilter: linkFilter,
    );
    if (links.isEmpty) {
      writeRawPlainSlice(slice);
      return;
    }
    int cursor = 0;
    for (final TextAutolinkMatch link in links) {
      if (link.start > cursor) {
        writeRawPlainSlice(slice.substring(cursor, link.start));
      }
      out.write('<a href="');
      writeEscapedHtml(out, link.href);
      out.write('">');
      _writeEscapedHtmlText(out, slice.substring(link.start, link.end));
      out.write('</a>');
      cursor = link.end;
    }
    if (cursor < slice.length) {
      writeRawPlainSlice(slice.substring(cursor));
    }
  }

  void writeTextNode(HtmlText node) {
    final String text = node.text;
    if (text.isEmpty) {
      return;
    }
    if (node._mdOrigin != null) {
      // The Markdown text passes read this text, so the raw HTML ones,
      // which would link the text of a Markdown autolink again, do not.
      _writeEscapedHtmlText(out, text);
      return;
    }
    if (canMath && autolinkSkipDepth == 0 && foreignDepth == 0) {
      final List<GithubDollarMathMatch> mathMatches =
          findGithubRawHtmlDollarMath(text);
      if (mathMatches.isNotEmpty) {
        int cursor = 0;
        for (final GithubDollarMathMatch m in mathMatches) {
          if (m.start > cursor) {
            writeTextSlice(text.substring(cursor, m.start));
          }
          out.write(r'<span class="math math-inline">$');
          writeEscapedHtml(out, text.substring(m.latexStart, m.latexEnd));
          out.write(r'$</span>');
          cursor = m.end;
        }
        if (cursor < text.length) {
          writeTextSlice(text.substring(cursor));
        }
        return;
      }
    }
    writeTextSlice(text);
  }

  late void Function(HtmlNode node) writeNode;

  void writeChildrenRange(
    List<HtmlNode> children,
    int rangeStart,
    int rangeEnd, {
    required bool allowWholeDisplayMath,
  }) {
    if (rangeStart >= rangeEnd) {
      return;
    }
    if (allowWholeDisplayMath &&
        canMath &&
        autolinkSkipDepth == 0 &&
        foreignDepth == 0) {
      final String? displayLatex = _matchWholeDisplayMathNodes(
        children,
        rangeStart,
        rangeEnd,
      );
      if (displayLatex != null) {
        writeDisplayMath(displayLatex);
        return;
      }
    }
    for (int i = rangeStart; i < rangeEnd; i++) {
      writeNode(children[i]);
    }
  }

  // The node in [blocks] of the Markdown container [mark] records, which the
  // run was seeded with, or `null` when the conversion made none. The
  // containers a run is seeded with are nested ([_MarkdownBlockMark.seededIn]),
  // each the first thing the one around it holds after the children from
  // before the run, and no raw tag moves them, as every raw tag of the run
  // is inside the innermost. A place and not a block id finds the node: the
  // pairing of two documents' blocks gives a top-level node another id.
  MarkdownBlockNode? seededNodeOf(_MarkdownBlockMark mark) {
    final _MarkdownBlockMark? around = mark.seededIn;
    final MarkdownBlockNode? found;
    if (around == null || identical(around, foldHome)) {
      found = blocks.isEmpty ? null : blocks.first;
    } else {
      final MarkdownBlockNode? container = seededNodeOf(around);
      final List<MarkdownBlockNode> children = container == null
          ? const <MarkdownBlockNode>[]
          : childBlockListsOf(container).first;
      found = around.keptCount < children.length
          ? children[around.keptCount]
          : null;
    }
    return found.runtimeType == mark.block.runtimeType ? found : null;
  }

  // The children a Markdown container a run was seeded with, which [mark]
  // records, keeps from before the run: never fed, so not in the tree, and
  // written from the container's node in the fold layer, where they hold the
  // nodes of the runs before this one. A container whose node a budget left
  // out of the fold layer has them in the Markdown layer alone. Writes
  // nothing for a container the run entered itself.
  void writeFoldPrefix(_MarkdownBlockMark mark) {
    if (mark.prefixCount == 0) {
      return;
    }
    // The item a run was seeded with is the one after those its list keeps.
    final _MarkdownBlockMark? around = mark.seededIn;
    final MarkdownBlockNode? list = around?.block;
    final MarkdownBlockNode? held = seededNodeOf(mark);
    writeKeptChildren!(
      out,
      held ?? mark.block,
      held == null ? mark.prefixCount : mark.keptCount,
      tight: list is ListNode && list.isItemTight(around!.prefixCount),
    );
  }

  // Where the content of the Markdown container [mark] records starts in
  // [children], its element's children, past the line feed the parse form
  // writes after the start tag: the index of the first child after the text
  // that starts with it, and the rest of that text. `null` when the parse
  // form writes none, as for a tight item that starts with a paragraph: a
  // line feed that comes first there is the content's own.
  ({int next, String rest})? afterStartLineFeed(
    _MarkdownBlockMark mark,
    List<HtmlNode> children,
  ) {
    final HtmlNode? lead = children.isEmpty || !mark.leadsWithLineFeed
        ? null
        : children.first;
    return lead is HtmlText && lead.text.startsWith('\n')
        ? (next: 1, rest: lead.text.substring(1))
        : null;
  }

  // The paragraph whose start tag the checkbox of the item being written
  // follows, and the checkbox's state.
  HtmlElement? taskParagraph;
  bool taskChecked = false;

  // The checkbox of [item], a task item whose start tag was just written:
  // first in the paragraph that starts the item, else first in the item.
  void startTaskItem(
    _MarkdownBlockMark mark,
    ListItemNode item,
    List<HtmlNode> children,
  ) {
    final int i = afterStartLineFeed(mark, children)?.next ?? 0;
    final HtmlNode? first = i < children.length ? children[i] : null;
    if (first is HtmlElement &&
        first.tagId == _HtmlTag.p.index &&
        first._isMarkdownOrigin) {
      taskParagraph = first;
      taskChecked = item.taskState!;
      return;
    }
    writeTaskCheckboxHtml(out, checked: item.taskState!);
    out.write(' ');
  }

  // The children of [node], a container's element [mark] records, with the
  // children [kept]'s node keeps from before the run after the line feed the
  // parse form starts them with.
  void writeFoldContent(
    HtmlElement node,
    _MarkdownBlockMark mark, {
    required _MarkdownBlockMark kept,
  }) {
    final List<HtmlNode> children = node.children;
    final ({int next, String rest})? content = afterStartLineFeed(
      mark,
      children,
    );
    if (content != null) {
      out.write('\n');
    }
    writeFoldPrefix(kept);
    if (content != null) {
      writeTextNode(HtmlText(content.rest));
    }
    for (int i = content?.next ?? 0; i < children.length; i++) {
      writeNode(children[i]);
    }
  }

  // A Markdown container a run was seeded with: its start tag, the children
  // its node keeps from before the run (never fed, so not in the tree),
  // then what the run put in it.
  void writeFoldContainerWithPrefix(HtmlElement node, _MarkdownBlockMark mark) {
    final String tag = htmlTagNameOf(node.tagId, names);
    out
      ..write('<')
      ..write(tag);
    writeAttrs(tag, node.attrs, isKeptCaption: false);
    out.write('>');
    writeFoldContent(node, mark, kept: mark);
    out
      ..write('</')
      ..write(tag)
      ..write('>');
  }

  // An alert a run's tree holds, written as the node it maps to
  // ([_HtmlAstBuilder._foldQuote]): as the export writes an alert, with the
  // children its node keeps from before the run and then its content from
  // the tree. Under [MarkdownAlertPlacement.topLevel], which records the
  // marker line, only the tree's top level holds an alert, and any other is
  // the blockquote GitHub draws, whose first paragraph starts with that
  // line. The line feed after the parse form's start tag is the one each
  // form writes after its own opening.
  Set<HtmlElement>? rootElements;
  void writeFoldAlert(HtmlElement node, _MarkdownBlockMark mark) {
    final AlertMarkerLine? marker = mark.alertMarker;
    final List<HtmlNode> children = node.children;
    final ({int next, String rest})? content = afterStartLineFeed(
      mark,
      children,
    );
    final HtmlText rest = HtmlText(content?.rest ?? '');
    int i = content?.next ?? 0;
    if (marker == null ||
        (rootElements ??= _rootElementsOf(tree)).contains(node)) {
      writeAlertStartHtml(out, mark.block as AlertNode);
      writeFoldPrefix(mark);
      writeTextNode(rest);
      for (; i < children.length; i++) {
        writeNode(children[i]);
      }
      out.write('</div>');
      return;
    }
    // Only a top-level blockquote is an alert here, so a run seeded inside
    // one holds its element at the tree's top level.
    assert(
      mark.prefixCount == 0,
      'an alert that seeds a run stays at the top level of its tree',
    );
    out.write('<blockquote>\n<p>');
    for (final MarkdownInlineNode inline in marker.inlines) {
      writeMarkdownInline!(out, inline, null);
    }
    final HtmlNode? first = i < children.length ? children[i] : null;
    if (marker.continues &&
        first is HtmlElement &&
        first.tagId == _HtmlTag.p.index) {
      final _MarkdownBlockMark? firstMark = first._blockMark;
      if (firstMark != null && firstMark.carrier) {
        writeMarkdownBlock!(out, firstMark.block, true);
      } else {
        for (final HtmlNode child in first.children) {
          writeNode(child);
        }
      }
      i++;
      out.write('</p>');
    } else {
      out.write('</p>\n');
      writeTextNode(rest);
    }
    for (; i < children.length; i++) {
      writeNode(children[i]);
    }
    out.write('</blockquote>');
  }

  void writeBackrefs(FootnoteDefinitionNode definition) =>
      writeFootnoteBackrefsHtml(
        out,
        definition,
        percentEncodeHrefFragment(definition.label),
      );

  // The record of the footnote section being written, whose list writes the
  // definitions the section keeps from before the run.
  _MarkdownBlockMark? openSection;

  // Writes [node] when it is an element of a footnote section a run's tree
  // holds: with the tags and ids the export gives the section, its list and
  // its definitions, wherever a raw tag left them, and the content the tree
  // gives them.
  bool writeFootnotePart(HtmlElement node, _MarkdownBlockMark mark) {
    switch (mark.block) {
      case final FootnoteSectionNode _ when mark.isSectionList:
        out.write('<ol>');
        writeFoldContent(node, openSection ?? mark, kept: openSection ?? mark);
        out.write('</ol>');
      case FootnoteSectionNode():
        openSection = mark;
        out.write('<section class="footnotes" data-footnotes>');
        for (int i = 0; i < node.children.length; i++) {
          writeNode(node.children[i]);
        }
        out.write('</section>');
        openSection = null;
      case final FootnoteDefinitionNode definition:
        if (mark.backref > 0) {
          if (mark.leadsWithSpace) {
            out.write(' ');
          }
          writeFootnoteBackrefHtml(
            out,
            definition,
            percentEncodeHrefFragment(definition.label),
            mark.backref,
          );
          return true;
        }
        out
          ..write('<li id="fn-')
          ..write(percentEncodeHrefFragment(definition.label))
          ..write('">');
        writeFoldContent(node, mark, kept: mark);
        out.write('</li>');
      default:
        return false;
    }
    return true;
  }

  writeNode = (HtmlNode node) {
    switch (node) {
      case HtmlText():
        writeTextNode(node);
      case _HtmlSkippedTag():
        final String tag = htmlTagNameOf(node.tagId, names);
        final String lowerTag = tag.toLowerCase();
        if (node.isEnd) {
          if (!isVoidHtmlElement(lowerTag)) {
            out
              ..write('</')
              ..write(tag)
              ..write('>');
            if (autolinkSkipDepth > 0 &&
                githubAutolinkSkipTags.contains(lowerTag)) {
              autolinkSkipDepth--;
            }
            if (emojiSkipDepth > 0 && isEmojiSkipHtmlTag(lowerTag)) {
              emojiSkipDepth--;
            }
            if (anchorDepth > 0 && lowerTag == 'a') {
              anchorDepth--;
            }
          }
          return;
        }
        final bool isKeptCaption = engineCaptionKept && lowerTag == 'caption';
        out
          ..write('<')
          ..write(tag);
        writeAttrs(lowerTag, node.attrs, isKeptCaption: isKeptCaption);
        out.write('>');
        if (!isVoidHtmlElement(lowerTag)) {
          if (githubAutolinkSkipTags.contains(lowerTag)) {
            autolinkSkipDepth++;
          }
          if (isEmojiSkipHtmlTag(lowerTag)) {
            emojiSkipDepth++;
          }
          if (lowerTag == 'a') {
            anchorDepth++;
          }
        }
      case HtmlElement():
        if (writeMarkdownBlock != null && node._isMarkdownOrigin) {
          final _MarkdownBlockMark? blockMark = node._blockMark;
          if (blockMark != null && blockMark.firstFragment) {
            return;
          }
          if (blockMark != null && _isFoldLeafMark(blockMark)) {
            // A carrier stands for its block whole; the element a tight
            // item's paragraph's content is gathered under writes no tag.
            final bool bare = node.tagId == _HtmlTag.span.index;
            if (blockMark.carrier) {
              if (identical(node, taskParagraph)) {
                taskParagraph = null;
                out.write('<p>');
                writeTaskCheckboxHtml(out, checked: taskChecked);
                out.write(' ');
                writeMarkdownBlock(out, blockMark.block, true);
                out.write('</p>');
                return;
              }
              final FootnoteDefinitionNode? ended = blockMark.endsDefinition;
              if (ended != null) {
                out.write('<p>');
                writeMarkdownBlock(out, blockMark.block, true);
                out.write(' ');
                writeBackrefs(ended);
                out.write('</p>');
                return;
              }
              writeMarkdownBlock(out, blockMark.block, bare);
              return;
            }
            if (bare) {
              for (int i = 0; i < node.children.length; i++) {
                writeNode(node.children[i]);
              }
              return;
            }
          }
          if (blockMark != null && blockMark.block is AlertNode) {
            writeFoldAlert(node, blockMark);
            return;
          }
          if (blockMark != null && writeFootnotePart(node, blockMark)) {
            return;
          }
          if (blockMark != null &&
              blockMark.prefixCount > 0 &&
              !_isFoldLeafMark(blockMark)) {
            writeFoldContainerWithPrefix(node, blockMark);
            return;
          }
        }
        final MarkdownInlineNode? mdOrigin = node._mdOrigin;
        if (mdOrigin != null && writeMarkdownInline != null) {
          writeMarkdownInline(
            out,
            mdOrigin,
            node._isMdAtom
                ? null
                : ({bool inAnchor = false}) {
                    final int savedAnchor = anchorDepth;
                    if (inAnchor) {
                      anchorDepth++;
                    }
                    for (int i = 0; i < node.children.length; i++) {
                      writeNode(node.children[i]);
                    }
                    anchorDepth = savedAnchor;
                  },
          );
          return;
        }
        final String tag = htmlTagNameOf(node.tagId, names);
        final bool isHtml = node.namespace == HtmlNamespace.html;
        final String lowerTag = isHtml ? tag : tag.toLowerCase();
        final bool isKeptCaption =
            isHtml && engineCaptionKept && node.tagId == _HtmlTag.caption.index;

        if (isHtml &&
            canMath &&
            autolinkSkipDepth == 0 &&
            foreignDepth == 0 &&
            isWholeDisplayMathContainerTagId(node.tagId)) {
          final String? displayLatex = _matchWholeDisplayMathNodes(
            node.children,
            0,
            node.children.length,
          );
          if (displayLatex != null) {
            final bool unwrapParagraph =
                node.tagId == _HtmlTag.p.index && node.attrs.isEmpty;
            if (!unwrapParagraph) {
              out
                ..write('<')
                ..write(tag);
              writeAttrs(lowerTag, node.attrs, isKeptCaption: isKeptCaption);
              out.write('>');
            }
            writeDisplayMath(displayLatex);
            if (!unwrapParagraph) {
              out
                ..write('</')
                ..write(tag)
                ..write('>');
            }
            return;
          }
        }

        String? splitAnchorId;
        if (writeMarkdownInline != null &&
            isHtml &&
            options.htmlTagSet == MarkdownHtmlTagSet.engine &&
            engineHtmlPhrasingTags.contains(lowerTag)) {
          splitAnchorId = cleanedIdAttrOf(node.attrs);
        }
        if (splitAnchorId != null) {
          final String anchorTag = anchorDepth > 0 ? 'span' : 'a';
          out
            ..write('<')
            ..write(anchorTag)
            ..write(' id="');
          writeEscapedHtml(out, ensureIdPrefix(splitAnchorId, idPrefix));
          out
            ..write('"></')
            ..write(anchorTag)
            ..write('>');
        }
        out
          ..write('<')
          ..write(tag);
        final bool emittedIdAttr = writeAttrs(
          lowerTag,
          node.attrs,
          isKeptCaption: isKeptCaption,
          omitId: splitAnchorId != null,
        );
        if (isHtml && _isHeadingTagId(node.tagId) && !emittedIdAttr) {
          final HeadingNode? boundHeading = headingByElement?[node];
          final bool hasExplicit =
              boundHeading != null &&
              options.explicitHeadingIds &&
              boundHeading.explicitId != null &&
              injectExplicitHeadingIds;
          final String? resolvedId = hasExplicit
              ? boundHeading.explicitId
              : (injectHeadingSlugIds && options.headingSlugs
                    ? boundHeading?.slug
                    : null);
          if (resolvedId != null && resolvedId.isNotEmpty) {
            out.write(' id="');
            writeEscapedHtml(out, ensureIdPrefix(resolvedId, idPrefix));
            out.write('"');
          }
        }
        out.write('>');
        if (isHtml && isVoidHtmlElement(lowerTag)) {
          return;
        }
        if (identical(node, taskParagraph)) {
          taskParagraph = null;
          writeTaskCheckboxHtml(out, checked: taskChecked);
          out.write(' ');
        } else if (writeMarkdownBlock != null &&
            isHtml &&
            node.tagId == _HtmlTag.li.index &&
            node._isMarkdownOrigin) {
          final _MarkdownBlockMark? mark = node._blockMark;
          final MarkdownBlockNode? item = mark?.block;
          if (item is ListItemNode && item.taskState != null) {
            startTaskItem(mark!, item, node.children);
          }
        }
        final int detailsSummaryIndex =
            isHtml && node.tagId == _HtmlTag.details.index
            ? firstDirectChildTagIndex(node.children, _HtmlTag.summary.index)
            : -1;
        if (isHtml &&
            node.tagId == _HtmlTag.details.index &&
            detailsSummaryIndex < 0) {
          out.write('<summary>');
          _writeEscapedHtmlText(out, detailsDefaultSummaryLabel);
          out.write('</summary>');
        }

        final int savedSkip = autolinkSkipDepth;
        final int savedEmojiSkip = emojiSkipDepth;
        final int savedForeign = foreignDepth;
        final int savedAnchor = anchorDepth;
        if (!isHtml) {
          foreignDepth++;
        } else {
          if (githubAutolinkSkipTags.contains(lowerTag)) {
            autolinkSkipDepth++;
          }
          if (isEmojiSkipHtmlTag(lowerTag)) {
            emojiSkipDepth++;
          }
          if (node.tagId == _HtmlTag.a.index) {
            anchorDepth++;
          }
        }
        if (isHtml && node.tagId == _HtmlTag.details.index) {
          if (detailsSummaryIndex < 0) {
            writeChildrenRange(
              node.children,
              0,
              node.children.length,
              allowWholeDisplayMath: true,
            );
          } else {
            writeChildrenRange(
              node.children,
              0,
              detailsSummaryIndex,
              allowWholeDisplayMath: true,
            );
            writeNode(node.children[detailsSummaryIndex]);
            writeChildrenRange(
              node.children,
              detailsSummaryIndex + 1,
              node.children.length,
              allowWholeDisplayMath: true,
            );
          }
        } else if (isHtml && node.tagId == _HtmlTag.figure.index) {
          final int captionIndex = firstDirectChildTagIndex(
            node.children,
            _HtmlTag.figcaption.index,
          );
          if (captionIndex < 0) {
            writeChildrenRange(
              node.children,
              0,
              node.children.length,
              allowWholeDisplayMath: true,
            );
          } else {
            writeChildrenRange(
              node.children,
              0,
              captionIndex,
              allowWholeDisplayMath: true,
            );
            writeNode(node.children[captionIndex]);
            writeChildrenRange(
              node.children,
              captionIndex + 1,
              node.children.length,
              allowWholeDisplayMath: true,
            );
          }
        } else {
          for (int i = 0; i < node.children.length; i++) {
            writeNode(node.children[i]);
          }
        }
        autolinkSkipDepth = savedSkip;
        emojiSkipDepth = savedEmojiSkip;
        foreignDepth = savedForeign;
        anchorDepth = savedAnchor;
        out
          ..write('</')
          ..write(tag)
          ..write('>');
    }
  };

  int from = start;
  if (dropsLeadingLineFeed) {
    final HtmlNode first = nodes[start];
    if (first is HtmlText && first.text.startsWith('\n')) {
      // The line feed after the home container's start tag, which the
      // export writes with the tag.
      if (first.text.length > 1) {
        writeTextNode(HtmlText(first.text.substring(1)));
      }
      from++;
    }
  }
  writeChildrenRange(
    nodes,
    from,
    end,
    allowWholeDisplayMath: rawHtmlTextTransforms,
  );
  final String result = out.toString();
  return trimAllAsciiWs && _isAllHtmlAsciiWs(result) ? '' : result;
}

({GithubDollarMathMatch match, String latex})? _matchWholeDisplayMathText(
  String text,
) {
  int tStart = 0;
  int tEnd = text.length;
  while (tStart < tEnd && isHtmlAsciiWhitespace(text.codeUnitAt(tStart))) {
    tStart++;
  }
  while (tEnd > tStart && isHtmlAsciiWhitespace(text.codeUnitAt(tEnd - 1))) {
    tEnd--;
  }
  if (tEnd - tStart < 5 ||
      text.codeUnitAt(tStart) != 0x24 ||
      text.codeUnitAt(tStart + 1) != 0x24 ||
      text.codeUnitAt(tEnd - 2) != 0x24 ||
      text.codeUnitAt(tEnd - 1) != 0x24) {
    return null;
  }
  final List<GithubDollarMathMatch> matches = findGithubRawHtmlDollarMath(text);
  if (matches.length != 1) {
    return null;
  }
  final GithubDollarMathMatch m = matches.single;
  if (!m.isDoubleDollar || m.start != tStart || m.end != tEnd) {
    return null;
  }
  final String latex = text.substring(m.latexStart, m.latexEnd).trim();
  if (latex.isEmpty) {
    return null;
  }
  return (match: m, latex: latex);
}

String? _matchWholeDisplayMathNodes(List<HtmlNode> nodes, int start, int end) {
  if (start >= end) {
    return null;
  }
  final String text;
  if (end - start == 1) {
    final HtmlNode only = nodes[start];
    if (only is! HtmlText) {
      return null;
    }
    text = only.text;
  } else {
    final StringBuffer buf = StringBuffer();
    for (int i = start; i < end; i++) {
      final HtmlNode n = nodes[i];
      if (n is! HtmlText) {
        return null;
      }
      buf.write(n.text);
    }
    text = buf.toString();
  }
  return _matchWholeDisplayMathText(text)?.latex;
}

void _writeEscapedHtmlText(StringBuffer out, String text) {
  int start = 0;
  for (int i = 0; i < text.length; i++) {
    final int cu = text.codeUnitAt(i);
    final String? esc = switch (cu) {
      0x26 => '&amp;',
      0x3C => '&lt;',
      0x3E => '&gt;',
      _ => null,
    };
    if (esc != null) {
      if (i > start) {
        out.write(text.substring(start, i));
      }
      out.write(esc);
      start = i + 1;
    }
  }
  if (start == 0) {
    out.write(text);
  } else if (start < text.length) {
    out.write(text.substring(start));
  }
}

bool _isAllHtmlAsciiWs(String s) {
  for (int i = 0; i < s.length; i++) {
    if (!isHtmlAsciiWhitespace(s.codeUnitAt(i))) {
      return false;
    }
  }
  return true;
}

/// Whether pass 2 and the filter after it give [tree] back, node for node,
/// offsets and lines included: the check, in debug builds, that a tree
/// [resolveHtmlTree] does not replay is the tree the replay would give.
/// The replay it runs is not counted ([countHtmlTreeReplays]).
bool _replaysToItself(HtmlTree tree, MarkdownOptions options) {
  final MarkdownGithubSurface surface = options.githubSurface;
  final HtmlTree again = _htmlTreeReplays.run(
    DebugStepCount(),
    () => sanitizeHtmlTree(
      replayHtmlTree(
        tree,
        facts: HtmlBuilderFacts.github,
        budgets: options.budgets,
        surface: surface,
        softBreakAsHardBreak: options.softBreakAsHardBreak,
      ),
      tagSet: options.htmlTagSet,
      surface: surface,
      options: options,
      joinTexts: false,
    ),
  );
  return _sameHtmlNodes(tree.root.children, again.root.children);
}

/// Whether [a] and [b] hold the same nodes in order: the same texts, the
/// same elements (tag id, namespace, attributes, children) and the same
/// markers, each at the same offsets and lines.
bool _sameHtmlNodes(List<HtmlNode> a, List<HtmlNode> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    final HtmlNode x = a[i];
    final HtmlNode y = b[i];
    if (x.runtimeType != y.runtimeType ||
        x.literalStart != y.literalStart ||
        x.literalEnd != y.literalEnd ||
        x.startLineDelta != y.startLineDelta ||
        x.endLineDelta != y.endLineDelta) {
      return false;
    }
    switch (x) {
      case HtmlText():
        if (x.text != (y as HtmlText).text) {
          return false;
        }
      case _HtmlSkippedTag():
        final _HtmlSkippedTag z = y as _HtmlSkippedTag;
        if (x.isEnd != z.isEnd ||
            x.tagId != z.tagId ||
            !_sameHtmlAttributes(x.attrs, z.attrs)) {
          return false;
        }
      case HtmlElement():
        final HtmlElement z = y as HtmlElement;
        if (x.tagId != z.tagId ||
            x.namespace != z.namespace ||
            !_sameHtmlAttributes(x.attrs, z.attrs) ||
            !_sameHtmlNodes(x.children, z.children)) {
          return false;
        }
    }
  }
  return true;
}

bool _sameHtmlAttributes(List<HtmlAttribute> a, List<HtmlAttribute> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i].name != b[i].name ||
        a[i].value != b[i].value ||
        a[i].hasValue != b[i].hasValue) {
      return false;
    }
  }
  return true;
}

/// The insertion modes of [HtmlTreeBuilder]: the ones HTML5 reaches from
/// a fragment in a `body` context.
enum _HtmlInsertionMode {
  inBody,
  text,
  inTable,
  inTableText,
  inCaption,
  inColumnGroup,
  inTableBody,
  inRow,
  inCell,
  inSelect,
  inSelectInTable,
  inTemplate,
}

/// A start or end tag as [HtmlTreeBuilder] takes it from the tokenizer.
final class _BuilderTag {
  _BuilderTag(
    this.tagId,
    this.attrs, {
    required this.selfClosing,
    required this.start,
    required this.end,
    required this.startLine,
    required this.endLine,
    int? startTagEnd,
    this.syntheticEnd = false,
    this.isMarkdownOrigin = false,
    this.mdOrigin,
    this.mdMark,
  }) : startTagEnd = startTagEnd ?? end;

  final int tagId;
  final List<HtmlAttribute> attrs;

  /// Under [HtmlTokenProfile.html5], whether the start tag ends with `/>`
  /// as written; under [HtmlTokenProfile.legacy], whether the profile makes
  /// the element empty ([opensEmptyElement]).
  final bool selfClosing;
  final int start;
  final int end;
  final int startLine;
  final int endLine;
  final int startTagEnd;
  final bool syntheticEnd;
  final bool isMarkdownOrigin;
  final MarkdownInlineNode? mdOrigin;

  /// The Markdown block whose parse-form tag this is, on a tag the document
  /// stream feeds ([HtmlTreeBuilder.feedMarkdownContainerStart]): the
  /// element it opens records it.
  final _MarkdownBlockMark? mdMark;
}

/// The SVG element names HTML5's tag-name adjustment writes in mixed case,
/// by the lowercase name the tokenizer reads.
const Map<String, String> _svgTagNameAdjustments = <String, String>{
  'altglyph': 'altGlyph',
  'altglyphdef': 'altGlyphDef',
  'altglyphitem': 'altGlyphItem',
  'animatecolor': 'animateColor',
  'animatemotion': 'animateMotion',
  'animatetransform': 'animateTransform',
  'clippath': 'clipPath',
  'feblend': 'feBlend',
  'fecolormatrix': 'feColorMatrix',
  'fecomponenttransfer': 'feComponentTransfer',
  'fecomposite': 'feComposite',
  'feconvolvematrix': 'feConvolveMatrix',
  'fediffuselighting': 'feDiffuseLighting',
  'fedisplacementmap': 'feDisplacementMap',
  'fedistantlight': 'feDistantLight',
  'fedropshadow': 'feDropShadow',
  'feflood': 'feFlood',
  'fefunca': 'feFuncA',
  'fefuncb': 'feFuncB',
  'fefuncg': 'feFuncG',
  'fefuncr': 'feFuncR',
  'fegaussianblur': 'feGaussianBlur',
  'feimage': 'feImage',
  'femerge': 'feMerge',
  'femergenode': 'feMergeNode',
  'femorphology': 'feMorphology',
  'feoffset': 'feOffset',
  'fepointlight': 'fePointLight',
  'fespecularlighting': 'feSpecularLighting',
  'fespotlight': 'feSpotLight',
  'fetile': 'feTile',
  'feturbulence': 'feTurbulence',
  'foreignobject': 'foreignObject',
  'glyphref': 'glyphRef',
  'lineargradient': 'linearGradient',
  'radialgradient': 'radialGradient',
  'textpath': 'textPath',
};

/// The SVG attribute names HTML5's attribute adjustment writes in mixed
/// case, by the lowercase name the tokenizer reads.
const Map<String, String> _svgAttributeAdjustments = <String, String>{
  'attributename': 'attributeName',
  'attributetype': 'attributeType',
  'basefrequency': 'baseFrequency',
  'baseprofile': 'baseProfile',
  'calcmode': 'calcMode',
  'clippathunits': 'clipPathUnits',
  'diffuseconstant': 'diffuseConstant',
  'edgemode': 'edgeMode',
  'filterunits': 'filterUnits',
  'glyphref': 'glyphRef',
  'gradienttransform': 'gradientTransform',
  'gradientunits': 'gradientUnits',
  'kernelmatrix': 'kernelMatrix',
  'kernelunitlength': 'kernelUnitLength',
  'keypoints': 'keyPoints',
  'keysplines': 'keySplines',
  'keytimes': 'keyTimes',
  'lengthadjust': 'lengthAdjust',
  'limitingconeangle': 'limitingConeAngle',
  'markerheight': 'markerHeight',
  'markerunits': 'markerUnits',
  'markerwidth': 'markerWidth',
  'maskcontentunits': 'maskContentUnits',
  'maskunits': 'maskUnits',
  'numoctaves': 'numOctaves',
  'pathlength': 'pathLength',
  'patterncontentunits': 'patternContentUnits',
  'patterntransform': 'patternTransform',
  'patternunits': 'patternUnits',
  'pointsatx': 'pointsAtX',
  'pointsaty': 'pointsAtY',
  'pointsatz': 'pointsAtZ',
  'preservealpha': 'preserveAlpha',
  'preserveaspectratio': 'preserveAspectRatio',
  'primitiveunits': 'primitiveUnits',
  'refx': 'refX',
  'refy': 'refY',
  'repeatcount': 'repeatCount',
  'repeatdur': 'repeatDur',
  'requiredextensions': 'requiredExtensions',
  'requiredfeatures': 'requiredFeatures',
  'specularconstant': 'specularConstant',
  'specularexponent': 'specularExponent',
  'spreadmethod': 'spreadMethod',
  'startoffset': 'startOffset',
  'stddeviation': 'stdDeviation',
  'stitchtiles': 'stitchTiles',
  'surfacescale': 'surfaceScale',
  'systemlanguage': 'systemLanguage',
  'tablevalues': 'tableValues',
  'targetx': 'targetX',
  'targety': 'targetY',
  'textlength': 'textLength',
  'viewbox': 'viewBox',
  'viewtarget': 'viewTarget',
  'xchannelselector': 'xChannelSelector',
  'ychannelselector': 'yChannelSelector',
  'zoomandpan': 'zoomAndPan',
};

/// The start tags that end foreign content: met in SVG or MathML content
/// outside an integration point, each pops the foreign elements and is
/// taken in HTML content (a `font` start tag only with a `color`, `face` or
/// `size` attribute).
const Set<_HtmlTag> _foreignBreakoutTags = <_HtmlTag>{
  _HtmlTag.b,
  _HtmlTag.big,
  _HtmlTag.blockquote,
  _HtmlTag.body,
  _HtmlTag.br,
  _HtmlTag.center,
  _HtmlTag.code,
  _HtmlTag.dd,
  _HtmlTag.div,
  _HtmlTag.dl,
  _HtmlTag.dt,
  _HtmlTag.em,
  _HtmlTag.embed,
  _HtmlTag.h1,
  _HtmlTag.h2,
  _HtmlTag.h3,
  _HtmlTag.h4,
  _HtmlTag.h5,
  _HtmlTag.h6,
  _HtmlTag.head,
  _HtmlTag.hr,
  _HtmlTag.i,
  _HtmlTag.img,
  _HtmlTag.li,
  _HtmlTag.listing,
  _HtmlTag.menu,
  _HtmlTag.meta,
  _HtmlTag.nobr,
  _HtmlTag.ol,
  _HtmlTag.p,
  _HtmlTag.pre,
  _HtmlTag.ruby,
  _HtmlTag.s,
  _HtmlTag.small,
  _HtmlTag.span,
  _HtmlTag.strong,
  _HtmlTag.strike,
  _HtmlTag.sub,
  _HtmlTag.sup,
  _HtmlTag.table,
  _HtmlTag.tt,
  _HtmlTag.u,
  _HtmlTag.ul,
  _HtmlTag.varElement,
};

/// HTML5's tree construction for a fragment in a `body` context: an `html`
/// root, the context `body`, and the insertion mode "in body".
///
/// The builder pulls tokens from the tokenizer ([_HtmlTokenizer.pull]) and,
/// after each start tag that inserts an element, sets the tokenizer's state
/// from [tokenizerStateAfter], and before each step tells the tokenizer
/// whether the current node is foreign, where a CDATA section is text. It
/// implements every insertion mode a `body` fragment reaches: "in body" and
/// "text"; "in table", "in table text", "in caption", "in column group",
/// "in table body", "in row" and "in cell"; "in select" and "in select in
/// table" (under [HtmlBuilderFacts.selectInsertionModes]); "in template"
/// with its stack of template insertion modes; and the rules for tokens in
/// SVG and MathML content, with their tag-name and attribute adjustments,
/// the tags that break out of it, and the HTML and MathML text integration
/// points. `head` and `frameset` start tags take their "in body" handling,
/// which in a fragment ignores them.
///
/// The stack of open elements keeps a count of open elements per tag id, so
/// "has an element in scope" (and the table and select scopes) answers at
/// once when no element of its target is open and otherwise walks only the
/// elements to the first boundary, the skipped entries answered by their
/// index; dispatch is a switch on tag ids; the table modes run
/// only while a `table` (or a `template`) is open. The list of active
/// formatting elements has its markers, Noah's Ark, "reconstruct the active
/// formatting elements" and the adoption agency algorithm, whose outer
/// loop runs at most 8 times and whose inner loop keeps a node's entry for
/// at most 3 passes. [facts] gives the row's leading line feeds after
/// `pre`, `listing` and `textarea`, whether an `a` is copied
/// ([_createsCopyOf]) and how a `select` parses.
///
/// Foster parenting keeps one foster list per open `table`: a node fostered
/// while the table is open is appended to its list, and the list is spliced
/// into the table's parent, just before the table, in one step when the
/// table leaves the stack of open elements, as every open element does
/// when the parse ends, so each fostered node costs a constant. The tree is the one HTML5's insert-before builds.
///
/// [HtmlTree.repairs] records the repairs that change the tree from the
/// one its tags nest to: a fostered node, the adoption agency's
/// furthest-block step, and a `table` closed by a `<table>` start tag.
///
/// The past-limit rule bounds the tree by the two HTML depth bounds of its
/// [MarkdownBudgets]: an element opens only where it has room
/// ([_hasRoomFor]), and a tag past a bound is a skipped entry on the stack
/// of open elements, which acts as an element of its tag and writes
/// markers in the children of the deepest open element, or, for an
/// element [htmlRemovesWithContent] names under [surface], a removing
/// entry whose content is discarded (see the section "The past-limit
/// rule" below).
final class HtmlTreeBuilder {
  HtmlTreeBuilder._() {
    assert(() {
      _htmlTreeBuilderCreations.current?.count++;
      return true;
    }());
  }

  /// The builder [buildHtmlTree] and [replayHtmlTree] reuse, while none of
  /// them holds it: one builder, its lists, its tokenizer and its attribute
  /// buffer serve fragment after fragment, each placed by [reset].
  static HtmlTreeBuilder? _spare;

  /// The spare builder, taken so that a build that starts while it is in
  /// use makes its own, or a new one when there is none.
  static HtmlTreeBuilder _obtain() {
    final HtmlTreeBuilder? spare = _spare;
    if (spare != null) {
      _spare = null;
      return spare;
    }
    return HtmlTreeBuilder._();
  }

  /// Gives this builder back as the spare once its tree is built, holding
  /// none of the tree's nodes, its table of names, the fragment or the
  /// tokens read from it.
  void _release() {
    assert(() {
      _htmlTreeBuilderStackVisits.current?.count += _stackVisits;
      return true;
    }());
    _stackVisits = 0;
    _clearOpenElements();
    _formatting.clear();
    _pendingTableText.clear();
    _templateModes.clear();
    _skippedRuns.clear();
    _skippedByTag = null;
    _skippedHtml.clear();
    if (_skippedForeignByName.isNotEmpty) {
      _skippedForeignByName.clear();
    }
    _skippedForeignBoundaries.clear();
    _skippedSelectBounds.clear();
    if (_selectedOptions.isNotEmpty) {
      _selectedOptions.clear();
    }
    if (_selectedContents.isNotEmpty) {
      _selectedContents.clear();
    }
    _form = null;
    _lastInserted = null;
    _lastSkipped = null;
    _rawTextSkipped = null;
    _sawAbbrElement = false;
    _sawPreElement = false;
    _overDeepLists = 0;
    _sawImgWithoutSrc = false;
    _openBlockEnd = -1;
    _insertionSanitizer = null;
    _runOptions = null;
    _resumedFrom = null;
    inFootnoteSection = false;
    _runContainers.clear();
    _openDefinitionBodies = 0;
    root = _placeholderRoot;
    names = _placeholderNames;
    html = '';
    _tokenizer.forgetFragment();
    _spare = this;
  }

  /// The root a builder holds while no fragment is placed.
  static final HtmlElement _placeholderRoot = HtmlElement(
    _HtmlTag.html.index,
    const <HtmlAttribute>[],
  );

  /// The table of names a builder holds while no fragment is placed, which
  /// no builder writes: [reset] places the fragment's own.
  static final HtmlTagNames _placeholderNames = HtmlTagNames();

  /// [debugHtmlTreeBuilderSpareHoldings] of this builder.
  Map<String, int> _holdings() => <String, int>{
    'stack': _stack.length,
    'openReal': _openReal.length,
    'formatting': _formatting.length,
    'openCounts': _openCounts.fold(0, (int sum, int count) => sum + count),
    'pendingTableText': _pendingTableText.length,
    'templateModes': _templateModes.length,
    'skippedRuns': _skippedRuns.length,
    'skippedByTag': _skippedByTag?.length ?? 0,
    'skippedHtml': _skippedHtml.length,
    'skippedForeignByName': _skippedForeignByName.length,
    'skippedForeignBoundaries': _skippedForeignBoundaries.length,
    'skippedSelectBounds': _skippedSelectBounds.length,
    'selectedOptions': _selectedOptions.length,
    'selectedContents': _selectedContents.length,
    'form': _form == null ? 0 : 1,
    'lastInserted': _lastInserted == null ? 0 : 1,
    'lastSkipped': _lastSkipped == null ? 0 : 1,
    'rawTextSkipped': _rawTextSkipped == null ? 0 : 1,
    'insertionSanitizer': _insertionSanitizer == null ? 0 : 1,
    'root': identical(root, _placeholderRoot) ? 0 : 1,
    'names': identical(names, _placeholderNames) ? 0 : 1,
    'html': html.length,
    'tokenizerHtml': _tokenizer.html.length,
    'tokenizerIndex': _tokenizer.index == null ? 0 : 1,
    'tokens': _tokenizer.tokens.length,
    'tagCursorHtml': _tokenizer._tag._html.length,
    'tagCursorIndex': _tokenizer._tag._index == null ? 0 : 1,
  };

  /// Places the builder at the start of the fragment [html], with an empty
  /// tree; [build] builds the fragment's tree, and a replay
  /// ([replayHtmlTree]) a tree's.
  ///
  /// [profile] is the tokenizer's ([HtmlTokenProfile]); [gfmTagFilter]
  /// escapes the tags the GFM tag filter names before they open; [facts] is
  /// the builder's row; [budgets] gives the two HTML depth bounds; [surface]
  /// is the GitHub surface whose remove-with-content set applies past them,
  /// or `null`; [trackLines] records the lines each node starts and ends
  /// on, as every node records its literal offsets; [controlFree] says
  /// [html] comes from a document whose normalized source has no control
  /// site; [names] is the table of the tree's names, a new one when `null`.
  void reset(
    String html, {
    required HtmlTokenProfile profile,
    required bool gfmTagFilter,
    required HtmlBuilderFacts facts,
    required MarkdownBudgets budgets,
    required MarkdownGithubSurface? surface,
    required bool trackLines,
    required bool controlFree,
    HtmlTagNames? names,
  }) {
    this.html = html;
    this.profile = profile;
    this.gfmTagFilter = gfmTagFilter;
    this.facts = facts;
    this.surface = surface;
    this.trackLines = trackLines;
    this.controlFree = controlFree;
    this.names = names ?? HtmlTagNames();
    _maxBlockDepth = budgets.maxHtmlBlockDepth;
    _maxInlineDepth = budgets.maxHtmlInlineDepth;
    _selectBoundsScopes = facts.selectInsertionModes
        ? 0
        : _defaultScopeFact | _listItemScopeFact | _buttonScopeFact;
    _tokenizer.reset(
      html,
      resolveHtml: profile == HtmlTokenProfile.html5,
      gfmTagFilter: gfmTagFilter,
      countLines: trackLines,
      controlFree: controlFree,
    );
    _clearOpenElements();
    _nextSeq = 0;
    _htmlBlockDepth = 0;
    _htmlInlineDepth = 0;
    _skippedRuns.clear();
    _skippedByTag = null;
    _skippedHtml.clear();
    if (_skippedForeignByName.isNotEmpty) {
      _skippedForeignByName.clear();
    }
    _skippedForeignBoundaries.clear();
    _skippedSelectBounds.clear();
    _skippedBlockUnits = 0;
    _removingUnits = 0;
    _lastSkipped = null;
    _rawTextSkipped = null;
    _realPops = 0;
    _formatting.clear();
    _templateModes.clear();
    _pendingTableText.clear();
    _form = null;
    _framesetOk = true;
    _fosterParenting = false;
    _repairs = 0;
    _elementKinds = 0;
    _mode = _HtmlInsertionMode.inBody;
    _originalMode = _HtmlInsertionMode.inBody;
    _lineFeedsToDrop = 0;
    _lastInserted = null;
    if (_selectedOptions.isNotEmpty) {
      _selectedOptions.clear();
    }
    if (_selectedContents.isNotEmpty) {
      _selectedContents.clear();
    }
    _at = 0;
    _atLine = 0;
    _fragmentEndLineCount = null;
    _sawAbbrElement = false;
    _sawPreElement = false;
    _overDeepLists = 0;
    _sawImgWithoutSrc = false;
    _openBlockEnd = -1;
    _insertionSanitizer = null;
    inFootnoteSection = false;
    root = HtmlElement(_HtmlTag.html.index, const <HtmlAttribute>[]);
    _push(root);
  }

  /// The fragment.
  String html = '';

  /// The tokenizer's profile.
  HtmlTokenProfile profile = HtmlTokenProfile.html5;

  /// Whether the tags the GFM tag filter names are escaped before they
  /// open.
  bool gfmTagFilter = false;

  /// The builder's row.
  HtmlBuilderFacts facts = HtmlBuilderFacts.github;

  /// The GitHub surface whose remove-with-content set applies past the
  /// depth bounds ([htmlRemovesWithContent]), or `null`.
  MarkdownGithubSurface? surface;

  /// Whether nodes record the lines they start and end on; every node
  /// records its literal offsets.
  bool trackLines = false;

  /// Whether [html] comes from a document whose normalized source has no
  /// control site ([firstGithubControlSite]), so the tokenizer replaces no
  /// control in the text and attribute values it decodes.
  bool controlFree = false;

  /// [MarkdownBudgets.maxHtmlBlockDepth] and
  /// [MarkdownBudgets.maxHtmlInlineDepth].
  int _maxBlockDepth = 0;
  int _maxInlineDepth = 0;

  /// The names of the tree's elements: a table of its own, or, for a
  /// replay ([replayHtmlTree]), the table of the tree it replays, whose tag
  /// ids the replayed nodes carry.
  HtmlTagNames names = HtmlTagNames();

  /// The `html` element the fragment is built under.
  HtmlElement root = _placeholderRoot;

  final HtmlAttributeBuffer _attributes = HtmlAttributeBuffer();

  late final _HtmlTokenizer _tokenizer = _HtmlTokenizer(
    '',
    resolveHtml: true,
    trackSpans: true,
    countLines: false,
    attributeBuffer: _attributes,
  );

  /// The scopes a `select` bounds besides select scope, by
  /// [HtmlBuilderFacts.selectInsertionModes]: none under the "in select"
  /// modes, which leave a `select` open only where a `template` or a table
  /// element bounds those scopes first, and otherwise "has an element in
  /// scope" and with it the list-item and button scopes.
  int _selectBoundsScopes = 0;

  /// The stack of open elements, [root] first: the elements, and the runs
  /// of entries past a depth bound ([_SkippedRun]) in their order among
  /// them.
  final List<HtmlElement> _stack = <HtmlElement>[];

  /// The elements of [_stack], in its order, without its skipped runs.
  final List<HtmlElement> _openReal = <HtmlElement>[];

  /// The next number of the stack's order ([HtmlElement._seq]).
  int _nextSeq = 0;

  /// The past-limit rule's two counters: the open elements that are not
  /// phrasing content, and the open phrasing elements (an SVG or MathML
  /// element among them), [root] not counted.
  int _htmlBlockDepth = 0;
  int _htmlInlineDepth = 0;

  /// The stack entries this build's searches of the stack of open elements
  /// and of the skipped-run indexes have read
  /// ([countHtmlTreeBuilderStackVisits]).
  int _stackVisits = 0;

  // The position indexes of the open skipped runs, each in the stack's
  // order; [_indexSkipped] alone adds a run to them and removes it.

  /// The skipped runs of [_stack].
  final List<_SkippedRun> _skippedRuns = <_SkippedRun>[];

  /// While a skipped run is open, the open skipped runs of each HTML tag
  /// id, the index that answers "is a target open above every stop?"
  /// without walking the skipped entries; `null` while none is open.
  Map<int, List<_SkippedRun>>? _skippedByTag;

  /// The open skipped runs of HTML elements.
  final List<_SkippedRun> _skippedHtml = <_SkippedRun>[];

  /// The open skipped runs of SVG and MathML elements by lowercased name
  /// ([_foreignNameOf]), which an end tag in foreign content matches.
  final Map<String, List<_SkippedRun>> _skippedForeignByName =
      <String, List<_SkippedRun>>{};

  /// The open skipped runs of the SVG and MathML elements that bound the
  /// default, list-item and button scopes and are special
  /// ([_isForeignBoundary]).
  final List<_SkippedRun> _skippedForeignBoundaries = <_SkippedRun>[];

  /// The open skipped runs that bound select scope by themselves: all but
  /// those of an HTML `optgroup` or `option`.
  final List<_SkippedRun> _skippedSelectBounds = <_SkippedRun>[];

  /// How many open skipped entries are not phrasing content (skipped block
  /// entries), and how many are removing entries.
  int _skippedBlockUnits = 0;
  int _removingUnits = 0;

  /// The skipped run the last start tag pushed or added to, if any.
  _SkippedRun? _lastSkipped;

  /// The skipped run whose start tag put the tokenizer in a raw-text state
  /// its end tag ends.
  _SkippedRun? _rawTextSkipped;

  /// How many elements have left the stack: the past-limit steps reset the
  /// insertion mode when theirs closes one.
  int _realPops = 0;

  /// How many HTML elements of each tag id are open, by tag id: the counts
  /// that let the scope checks and the `template`, `select` and `form`
  /// tests answer at once, each of which looks for an HTML element, so an
  /// SVG or MathML element of the same name is not counted. Each count is
  /// the number of [_openReal]'s elements of its tag id, so the counts are
  /// cleared by the elements open ([_clearOpenElements]), and every other
  /// entry stays 0.
  final List<int> _openCounts = List<int>.filled(
    _HtmlTag.values.length,
    0,
    growable: true,
  );

  /// How many SVG and MathML elements are open: the foreign content a
  /// Markdown block fed as one element token must not meet
  /// ([canFeedAtomically]).
  int _openForeignCount = 0;

  /// The list of active formatting elements; `null` is a marker.
  final List<HtmlElement?> _formatting = <HtmlElement?>[];

  /// The stack of template insertion modes.
  final List<_HtmlInsertionMode> _templateModes = <_HtmlInsertionMode>[];

  /// The pending table character tokens of "in table text".
  final List<(String, _HtmlToken)> _pendingTableText = <(String, _HtmlToken)>[];

  /// HTML5's form element pointer.
  HtmlElement? _form;

  /// Whether pass 1 created any non-Markdown `<abbr>` element (used by
  /// open-block abbreviation suppression before `sanitizeHtmlTree` can unwrap it).
  bool _sawAbbrElement = false;

  /// Whether pass 1 created any non-Markdown `<pre>` element (used by
  /// open-block emoji suppression). [resolveOpenBlockInlines] alone reads it,
  /// after the one build it makes.
  bool _sawPreElement = false;

  /// How many lists started inside [ListAncestry.limit] lists of their kind,
  /// counting the ones a table in between keeps out of GitHub's nesting rule.
  int _overDeepLists = 0;

  /// Whether the run holds a list GitHub's nesting rule may take the tags of
  /// ([nestResolvedHtmlLists]), so that a block's place in the run's tree and
  /// its own node differ.
  bool get holdsOverDeepList =>
      _overDeepLists != 0 &&
      _runOptions!.listNesting == MarkdownListNesting.github;

  /// Whether the block fed since [start] started such a list.
  bool _startedOverDeepList(_BlockStart start) =>
      _overDeepLists != start.overDeepLists && holdsOverDeepList;

  /// Whether pass 1 created any non-Markdown `<img>` element without a `src`
  /// attribute (used by open-block map-back to distinguish source `<img>` tags
  /// lacking `src` from those whose `src` was dropped by the URL policy).
  bool _sawImgWithoutSrc = false;

  /// Whether the last Markdown leaf fed stands in the tree as one element
  /// that maps to one node with the block's own id and takes nothing from
  /// an HTML budget but for the wrappers around it: the element records the
  /// block whole, or it holds a paragraph's inline content, all of it HTML's,
  /// and the paragraph left what is open as it was.
  bool get leafStandsWhole => _leafStandsWhole;
  bool _leafStandsWhole = false;

  /// HTML5's frameset-ok flag.
  bool _framesetOk = true;

  /// Whether foster parenting is enabled: while "in table" hands a token to
  /// "in body".
  bool _fosterParenting = false;

  /// The bits of [HtmlTree.repairs] set so far.
  int _repairs = 0;

  /// The bits of [HtmlTree.elementKinds] set so far: [_elementFor], which
  /// creates every element a start tag opens, is the one that sets them.
  int _elementKinds = 0;

  _HtmlInsertionMode _mode = _HtmlInsertionMode.inBody;
  _HtmlInsertionMode _originalMode = _HtmlInsertionMode.inBody;

  /// How many more leading line feeds the next text drops ([facts]).
  int _lineFeedsToDrop = 0;

  /// The element the last start tag's handling inserted for that tag, if
  /// any.
  HtmlElement? _lastInserted;

  /// Under the specification's select parsing, the selected `option` of
  /// each `select` that has one, and the `selectedcontent` elements of each
  /// `select` that holds one.
  final Map<HtmlElement, HtmlElement> _selectedOptions =
      <HtmlElement, HtmlElement>{};
  final Map<HtmlElement, List<HtmlElement>> _selectedContents =
      <HtmlElement, List<HtmlElement>>{};

  /// Where the token the builder takes begins, for the elements it creates
  /// that no tag of theirs begins.
  int _at = 0;
  int _atLine = 0;

  /// Where the fragment ends, and on which line of it: the end markers of
  /// the skipped entries open at the end of the parse sit there.
  int get _fragmentEnd => _openBlockEnd >= 0 ? _openBlockEnd : html.length;
  int _openBlockEnd = -1;

  int get _fragmentEndLine => _fragmentEndLineCount ??= trackLines
      ? _countNewlinesInRange(html, 0, html.length)
      : 0;
  int? _fragmentEndLineCount;

  /// The filter an open block's tree meets as the builder creates its
  /// elements ([HtmlInsertionSanitizer]), or `null` for a tree
  /// [sanitizeHtmlTree] walks.
  HtmlInsertionSanitizer? _insertionSanitizer;

  /// Whether the document stream's fold walk is feeding the footnote section
  /// into this builder.
  bool inFootnoteSection = false;

  void _noteCreatedInFootnote(HtmlNode node) {
    if (inFootnoteSection) {
      node._footnoteFlags |= _createdInFootnoteBit;
      _elementKinds |= HtmlTree.footnoteSectionNodes;
    }
  }

  /// Builds the fragment's tree.
  HtmlTree build() {
    _takeInput();
    _endOfFile();
    return HtmlTree._(root, names, _repairs, _elementKinds);
  }

  /// Takes every token of the input, with no end of input after them.
  void _takeInput() {
    int pos = 0;
    final List<_HtmlToken> tokens = _tokenizer.tokens;
    while (pos < html.length) {
      _tokenizer.cdataAsText = _current.namespace != HtmlNamespace.html;
      pos = _tokenizer.pull(pos);
      for (final _HtmlToken token in tokens) {
        _take(token);
      }
      tokens.clear();
      if (_tokenizer.readCommentToken) {
        _takeComment();
      }
    }
  }

  /// Takes a comment or DOCTYPE token, which the tree does not hold: like
  /// any token, it ends the leading line feeds a `pre`, `listing` or
  /// `textarea` start tag drops, which HTML5 drops only from the token
  /// right after the start tag and GitHub from the character tokens that
  /// follow it, and the pending table character tokens.
  void _takeComment() {
    _lineFeedsToDrop = 0;
    _flushTableText();
  }

  /// Takes one token from the tokenizer.
  ///
  /// A text token holds every character from where the step began to the
  /// next construct, so the leading line feeds to drop go on into the next
  /// text token only when no token came between them, as after `</>`,
  /// which HTML5 reads as nothing.
  void _take(_HtmlToken token) {
    _at = token.startOffset;
    _atLine = token.startLineDelta;
    final int drop = _lineFeedsToDrop;
    _lineFeedsToDrop = 0;
    switch (token.kind) {
      case _HtmlTokenKind.text:
        String text = token.rawText;
        if (drop > 0) {
          int dropped = 0;
          while (dropped < drop &&
              dropped < text.length &&
              text.codeUnitAt(dropped) == 0x0A) {
            dropped++;
          }
          if (dropped == text.length) {
            _lineFeedsToDrop = drop - dropped;
          }
          text = text.substring(dropped);
        }
        if (text.isNotEmpty) {
          _text(text, token);
        }
      case _HtmlTokenKind.openTag:
        _takeStartTag(_tagOf(token, _readAttributes()), token.name);
      case _HtmlTokenKind.closeTag:
        _flushTableText();
        _endTag(_tagOf(token, const <HtmlAttribute>[]));
    }
  }

  /// The attributes the tokenizer's tag cursor read of the start tag last
  /// read, as the element it starts holds them.
  List<HtmlAttribute> _readAttributes() => _attributes.isEmpty
      ? const <HtmlAttribute>[]
      : List<HtmlAttribute>.unmodifiable(_attributes.toList());

  /// Takes the start tag [tag], named [name] as the tokenizer reads it, and
  /// sets the state the tokenizer reads the text after it in.
  void _takeStartTag(_BuilderTag tag, String name) {
    _flushTableText();
    _lastInserted = null;
    _lastSkipped = null;
    _startTag(tag);
    final _SkippedRun? skipped = _lastSkipped;
    if (skipped != null &&
        identical(_stack.last, skipped) &&
        (skipped.namespace != HtmlNamespace.html ||
            skipped.tagId == tag.tagId)) {
      if (_legacyEmpty(tag)) {
        // A skipped entry holds nothing after `/>` as its element would.
        _popSkippedAtEndOf(tag);
        return;
      }
      // A tag past a bound keeps its tokenizer state: the state belongs to
      // the tag, so a skipped `script` body is text to its end tag.
      final HtmlTokenizerState state = tokenizerStateAfter(
        tag.tagId,
        inForeignContent: skipped.namespace != HtmlNamespace.html,
      );
      if (state != HtmlTokenizerState.data &&
          _tokenizer.enterState(state, name) &&
          state != HtmlTokenizerState.plaintext) {
        _rawTextSkipped = skipped;
      }
      return;
    }
    final HtmlElement? inserted = _lastInserted;
    if (inserted == null || !inserted._open || inserted.tagId != tag.tagId) {
      return;
    }
    if (_legacyEmpty(tag)) {
      // "In body" inserts the element empty itself, and any other mode pops
      // it here.
      while (!identical(_pop(), inserted)) {}
      _resetInsertionMode();
      return;
    }
    final HtmlTokenizerState state = tokenizerStateAfter(
      tag.tagId,
      inForeignContent: inserted.namespace != HtmlNamespace.html,
    );
    if (state != HtmlTokenizerState.data &&
        _tokenizer.enterState(state, name) &&
        state != HtmlTokenizerState.plaintext) {
      _originalMode = _mode;
      _mode = _HtmlInsertionMode.text;
    }
  }

  /// Whether [tag] opens an element that is not void and holds nothing,
  /// which happens under the legacy profile alone ([opensEmptyElement],
  /// which [_BuilderTag.selfClosing] carries there): its element, or the
  /// skipped entry that takes its place, closes at the tag's end.
  bool _legacyEmpty(_BuilderTag tag) =>
      tag.selfClosing &&
      profile == HtmlTokenProfile.legacy &&
      _htmlTagFactsOf(tag.tagId) & _voidFact == 0;

  /// The tag [token] reads, holding [attrs]: its id is the token's, read
  /// with its name, unless the element model does not hold the name.
  _BuilderTag _tagOf(_HtmlToken token, List<HtmlAttribute> attrs) =>
      _BuilderTag(
        token.tagId >= 0 ? token.tagId : names.idOf(token.name),
        attrs,
        selfClosing: token.selfClosing,
        start: token.startOffset,
        end: token.endOffset,
        startLine: token.startLineDelta,
        endLine: token.endLineDelta,
      );

  // The replay: a tree's nodes taken as tokens ([replayHtmlTree]).

  /// Builds the tree of [tree]'s nodes taken as tokens in document order,
  /// in place of the tokenizer's: an element as its start tag, its
  /// children and its end tag (a void element as its start tag alone), a
  /// text as one character token, its text as it stands, and a marker as
  /// the start or end tag it stands for. No leading line feed is dropped
  /// after a `pre`, `listing` or `textarea`: the text is what the first
  /// tree holds. Each token carries its node's offsets and lines, so a
  /// node the replay builds in the place of one keeps them.
  ///
  /// [tree] is one [sanitizeHtmlTree] returned, or one it returns
  /// unchanged: each of its elements and markers is of the element model,
  /// so its tag id is the one the tokenizer gives its name, and none puts
  /// the tokenizer in a raw-text state, since those are removed with their
  /// content. Each element's children hold balanced markers, so every
  /// skipped entry the replay opens is closed by the end marker the tree
  /// holds for it, at that marker's offsets.
  HtmlTree _replay(HtmlTree tree, {required bool softBreakAsHardBreak}) {
    _replaysSoftBreakAsTag = softBreakAsHardBreak;
    _replayNodes(tree.root.children);
    _endOfFile();
    return HtmlTree._(root, names, _repairs, _elementKinds);
  }

  void _replayNodes(List<HtmlNode> nodes) {
    for (final HtmlNode node in nodes) {
      final bool prevFootnote = inFootnoteSection;
      if ((node._footnoteFlags & _createdInFootnoteBit) != 0) {
        inFootnoteSection = true;
      }
      try {
        switch (node) {
          case HtmlText():
            _replayText(node);
          case _HtmlSkippedTag():
            final _BuilderTag tag = _replayTagOf(
              node.tagId,
              node.attrs,
              start: node.literalStart,
              end: node.literalEnd,
              startLine: node.startLineDelta,
              endLine: node.endLineDelta,
            );
            if (node.isEnd) {
              _replayEndTag(tag);
            } else {
              _replayStartTag(tag);
            }
          case HtmlElement():
            if (node._isMdAtom) {
              _replayMdAtom(node);
              break;
            }
            _replayStartTag(
              _replayTagOf(
                node.tagId,
                node.attrs,
                start: node.literalStart,
                end: node.literalEnd,
                startLine: node.startLineDelta,
                endLine: node.endLineDelta,
                startTagEnd: node._startTagEnd,
                isMarkdownOrigin: node._isMarkdownOrigin,
                mdOrigin: node._mdOrigin,
                mdMark: node._isMarkdownOrigin ? node._blockMark : null,
              ),
            );
            if (node.namespace == HtmlNamespace.html &&
                _htmlTagFactsOf(node.tagId) & _voidFact != 0) {
              break;
            }
            _replayNodes(node.children);
            if ((node._footnoteFlags & _closedInFootnoteBit) != 0) {
              inFootnoteSection = true;
            }
            _replayEndTag(
              _replayTagOf(
                node.tagId,
                const <HtmlAttribute>[],
                start: node._endTagStart >= 0
                    ? node._endTagStart
                    : node.literalEnd,
                end: node.literalEnd,
                startLine: node.endLineDelta,
                endLine: node.endLineDelta,
                syntheticEnd: node._endTagStart < 0,
                isMarkdownOrigin: node._isMarkdownOrigin,
              ),
            );
        }
      } finally {
        inFootnoteSection = prevFootnote;
      }
    }
  }

  /// Whether a soft line break of the tree [_replay] reads is written as a
  /// `br` tag.
  bool _replaysSoftBreakAsTag = false;

  /// Takes an atom of the tree read again where [_takeAtom] puts it.
  void _replayMdAtom(HtmlElement node) {
    _at = node.literalStart;
    _atLine = node.startLineDelta;
    _lineFeedsToDrop = 0;
    if (_removingUnits > 0) {
      return;
    }
    _takeAtom(
      _atomOf(
        node._mdOrigin!,
        start: node.literalStart,
        end: node.literalEnd,
        startLine: node.startLineDelta,
        endLine: node.endLineDelta,
      ),
      softBreakAsHardBreak: _replaysSoftBreakAsTag,
    );
  }

  /// The tag of a replayed node of [tagId], spanning [start] to [end].
  _BuilderTag _replayTagOf(
    int tagId,
    List<HtmlAttribute> attrs, {
    required int start,
    required int end,
    required int startLine,
    required int endLine,
    int? startTagEnd,
    bool syntheticEnd = false,
    bool isMarkdownOrigin = false,
    MarkdownInlineNode? mdOrigin,
    _MarkdownBlockMark? mdMark,
  }) => _BuilderTag(
    tagId,
    attrs,
    selfClosing: false,
    start: start,
    end: end,
    startLine: startLine,
    endLine: endLine,
    startTagEnd: startTagEnd,
    syntheticEnd: syntheticEnd,
    isMarkdownOrigin: isMarkdownOrigin,
    mdOrigin: mdOrigin,
    mdMark: mdMark,
  );

  /// Takes a replayed start tag as [_take] takes a start tag.
  void _replayStartTag(_BuilderTag tag) {
    _at = tag.start;
    _atLine = tag.startLine;
    _flushTableText();
    _startTag(tag);
    _lineFeedsToDrop = 0;
  }

  void _replayEndTag(_BuilderTag tag) {
    _at = tag.start;
    _atLine = tag.startLine;
    _lineFeedsToDrop = 0;
    _flushTableText();
    _endTag(tag);
  }

  void _replayText(HtmlText node) {
    _at = node.literalStart;
    _atLine = node.startLineDelta;
    _lineFeedsToDrop = 0;
    final String text = node.text;
    if (text.isEmpty) {
      return;
    }
    final Object? origin = node._mdOrigin;
    _text(
      text,
      _SpannedHtmlToken.text(
        text,
        startOffset: node.literalStart,
        endOffset: node.literalEnd,
        startLineDelta: node.startLineDelta,
        endLineDelta: node.endLineDelta,
        // The replayed text holds its own list, so the texts joined to it
        // write none of the tree read: a run's tree shares its texts.
        mdOrigin: origin is List<TextNode> ? List<TextNode>.of(origin) : origin,
      ),
    );
  }

  /// A start tag of [tag] with no attributes, as HTML5 inserts for a tag
  /// it implies, at the start of [at].
  _BuilderTag _impliedTag(_HtmlTag tag, _BuilderTag at) => _BuilderTag(
    tag.index,
    const <HtmlAttribute>[],
    selfClosing: false,
    start: at.start,
    end: at.start,
    startLine: at.startLine,
    endLine: at.startLine,
  );

  /// Whether the builder creates a copy of [formatting], an element on the
  /// list of active formatting elements, where HTML5 creates one: in the
  /// adoption agency's furthest-block step and inner loop, and in
  /// "reconstruct the active formatting elements". It does for every
  /// element but an `a`, and for an `a` only under a row that copies
  /// anchors ([HtmlBuilderFacts.copiesAnchors]).
  bool _createsCopyOf(HtmlElement formatting) =>
      facts.copiesAnchors || formatting.tagId != _HtmlTag.a.index;

  // The stack of open elements.

  /// The current node: the top of the stack, a skipped run among them,
  /// which acts as an element of its tag.
  HtmlElement get _current => _stack.last;

  void _push(HtmlElement element) {
    _stack.add(element);
    _openReal.add(element);
    element._seq = _nextSeq++;
    element._open = true;
    _countOpen(element, 1);
  }

  /// Empties the stack of open elements, with the counts its elements hold
  /// ([_openCounts]): the one entry of each of their tag ids, not the list.
  void _clearOpenElements() {
    final List<HtmlElement> open = _openReal;
    for (int i = 0; i < open.length; i++) {
      final HtmlElement element = open[i];
      if (element.namespace == HtmlNamespace.html) {
        _openCounts[element.tagId] = 0;
      }
    }
    _stack.clear();
    open.clear();
    _openForeignCount = 0;
  }

  void _countOpen(HtmlElement element, int delta) {
    if (!identical(element, root) && !element._isMarkdownOrigin) {
      if (_isPhrasingEntry(element)) {
        _htmlInlineDepth += delta;
      } else {
        _htmlBlockDepth += delta;
      }
    }
    if (element.namespace != HtmlNamespace.html) {
      _openForeignCount += delta;
      return;
    }
    final int tagId = element.tagId;
    while (tagId >= _openCounts.length) {
      _openCounts.add(0);
    }
    _openCounts[tagId] += delta;
  }

  /// Whether [element], an element or a skipped run, is phrasing content
  /// for the past-limit rule: an HTML element the element model classes as
  /// phrasing (an unknown element among them), or an SVG or MathML element.
  static bool _isPhrasingEntry(HtmlElement element) =>
      element.namespace != HtmlNamespace.html ||
      _htmlTagFactsOf(element.tagId) & _phrasingFact != 0;

  int _openCount(int tagId) =>
      tagId < _openCounts.length ? _openCounts[tagId] : 0;

  /// Whether [element] is the HTML element [tag].
  static bool _isHtml(HtmlElement element, _HtmlTag tag) =>
      element.tagId == tag.index && element.namespace == HtmlNamespace.html;

  /// Pops the current node. [endTag], when given, is the end tag that
  /// closes it, which ends its span; otherwise its span ends with its last
  /// child.
  HtmlElement _pop([_BuilderTag? endTag]) {
    final HtmlElement top = _stack.last;
    if (top is _SkippedRun) {
      _popSkippedUnit(top, endTag: endTag);
      return top;
    }
    final HtmlElement element = _stack.removeLast();
    _openReal.removeLast();
    _closed(element);
    if (endTag != null && !endTag.syntheticEnd) {
      element._endTagStart = endTag.start;
      _extend(element, endTag.end, endTag.endLine);
    } else if (element.children.isNotEmpty) {
      final HtmlNode last = element.children.last;
      _extend(element, last.literalEnd, last.endLineDelta);
    }
    final HtmlElement? parent = element._parent;
    if (parent != null) {
      _extend(parent, element.literalEnd, element.endLineDelta);
    }
    return element;
  }

  /// The steps for [element] leaving the stack of open elements: its foster
  /// list is spliced, and under the specification's select parsing a
  /// selected `option`'s children are copied into its `select`'s
  /// `selectedcontent` elements.
  void _closed(HtmlElement element) {
    element._open = false;
    if (inFootnoteSection) {
      element._footnoteFlags |= _closedInFootnoteBit;
      _elementKinds |= HtmlTree.footnoteSectionNodes;
    }
    _realPops++;
    _countOpen(element, -1);
    if (element._fostered != null) {
      _spliceFostered(element);
    }
    if (_selectedContents.isNotEmpty && _isHtml(element, _HtmlTag.option)) {
      _optionChildrenParsed(element);
    }
  }

  /// Removes [element] from the stack wherever it is.
  ///
  /// The skipped runs above it whose content goes into it close first, each
  /// entry with a zero-width end marker: their content would otherwise keep
  /// going into an element that has left the stack, deeper than the
  /// counters see.
  void _removeFromStack(HtmlElement element) {
    final int index = _stack.lastIndexOf(element);
    _stackVisits += _stack.length - index;
    for (int i = _stack.length - 1; i > index && index > 0; i--) {
      _stackVisits++;
      final HtmlElement entry = _stack[i];
      if (entry is _SkippedRun &&
          entry.writesMarkers &&
          identical(entry.place!.parent, element)) {
        while (entry._open) {
          _popSkippedUnit(entry);
        }
      }
    }
    if (index > 0) {
      _stack.removeAt(index);
      _openReal.removeAt(_openReal.lastIndexOf(element));
      _closed(element);
    }
  }

  /// Pops elements until an HTML element with [tagId] is popped; [endTag]
  /// is the end tag that closes it.
  void _popUntil(int tagId, [_BuilderTag? endTag]) {
    while (_stack.length > 1) {
      final HtmlElement element = _current;
      final bool found =
          element.tagId == tagId && element.namespace == HtmlNamespace.html;
      _pop(found ? endTag : null);
      if (found) {
        return;
      }
    }
  }

  /// Whether [element] bounds the scope [scopeFact] names: an HTML element
  /// by its facts, a `select` also by [_selectBoundsScopes]; an SVG or MathML element bounds select scope, and the
  /// default, list-item and button scopes when it is one of HTML5's foreign
  /// scope boundaries.
  bool _bounds(HtmlElement element, int scopeFact) {
    if (element.namespace == HtmlNamespace.html) {
      return _htmlTagFactsOf(element.tagId) & scopeFact != 0 ||
          (element.tagId == _HtmlTag.select.index &&
              _selectBoundsScopes & scopeFact != 0);
    }
    if (scopeFact == _selectScopeFact) {
      return true;
    }
    return scopeFact != _tableScopeFact && _isForeignBoundary(element);
  }

  /// Whether [element], an SVG or MathML element, is one HTML5 lists among
  /// the scope boundaries and the special elements: MathML `mi`, `mo`,
  /// `mn`, `ms`, `mtext` and `annotation-xml`, and SVG `foreignObject`,
  /// `desc` and `title`.
  bool _isForeignBoundary(HtmlElement element) => switch (element.namespace) {
    HtmlNamespace.html => false,
    HtmlNamespace.mathml =>
      _isMathTextIntegrationPoint(element) || element.tagId == _annotationXmlId,
    HtmlNamespace.svg =>
      element.tagId == _foreignObjectId ||
          element.tagId == _descId ||
          element.tagId == _HtmlTag.title.index,
  };

  /// Whether [element] is a MathML text integration point.
  bool _isMathTextIntegrationPoint(HtmlElement element) {
    if (element.namespace != HtmlNamespace.mathml) {
      return false;
    }
    final int tagId = element.tagId;
    return tagId == _miId ||
        tagId == _moId ||
        tagId == _mnId ||
        tagId == _msId ||
        tagId == _mtextId;
  }

  /// Whether [element] is an HTML integration point: SVG `foreignObject`,
  /// `desc` and `title`, and a MathML `annotation-xml` whose `encoding` is
  /// `text/html` or `application/xhtml+xml`, ASCII case-insensitive.
  bool _isHtmlIntegrationPoint(HtmlElement element) {
    switch (element.namespace) {
      case HtmlNamespace.html:
        return false;
      case HtmlNamespace.svg:
        return _isForeignBoundary(element);
      case HtmlNamespace.mathml:
        if (element.tagId != _annotationXmlId) {
          return false;
        }
        final String? encoding = element.attr('encoding');
        return encoding != null &&
            ((encoding.length == 9 &&
                    _matchesAsciiIgnoreCase(encoding, 0, 'text/html')) ||
                (encoding.length == 21 &&
                    _matchesAsciiIgnoreCase(
                      encoding,
                      0,
                      'application/xhtml+xml',
                    )));
    }
  }

  /// Whether an HTML element with [tagId] is in the scope [scopeFact]
  /// bounds: HTML5's "has an element in scope" and its list-item, button,
  /// table and select variants.
  bool _inScope(int tagId, int scopeFact) {
    if (_openCount(tagId) == 0 && !_skippedOpen(tagId)) {
      return false;
    }
    bool accepts(HtmlElement element) =>
        (element.tagId == tagId && element.namespace == HtmlNamespace.html) ||
        _bounds(element, scopeFact);
    final HtmlElement? nearest = _nearestOpen(
      accepts,
      _skippedRuns.isEmpty
          ? null
          : scopeFact == _selectScopeFact
          ? _topSkippedInSelectScope(tagId)
          : _topSkippedAmong(
              _scopeStopTagIds(scopeFact),
              foreignStops: scopeFact != _tableScopeFact,
              target: tagId,
              stop: _selectStopFor(scopeFact),
            ),
    );
    return nearest != null &&
        nearest.tagId == tagId &&
        nearest.namespace == HtmlNamespace.html;
  }

  // The order of the stack past the depth bounds.
  //
  // The scope searches and the end tags of foreign content answer from the
  // elements, at most the two depth bounds and a leaf block of them, and
  // from the position indexes of the skipped runs ([_indexSkipped]): the
  // nearest skipped run that a search accepts is the one of greatest order
  // among the last open run of each tag, name or kind it accepts, so a
  // search costs the tags it names and the elements, never the skipped
  // entries between them.

  /// Whether a skipped run of the HTML tag [tagId] is open.
  bool _skippedOpen(int tagId) => _skippedByTag?[tagId]?.isNotEmpty ?? false;

  /// The nearest open entry that [accepts] takes, walking the stack from
  /// the top: an element, or [skipped], the nearest skipped run [accepts]
  /// takes, when it stands above the element.
  HtmlElement? _nearestOpen(
    bool Function(HtmlElement element) accepts,
    _SkippedRun? skipped,
  ) {
    for (int i = _openReal.length - 1; i >= 0; i--) {
      _stackVisits++;
      final HtmlElement element = _openReal[i];
      if (skipped != null && skipped._seq > element._seq) {
        return skipped;
      }
      if (accepts(element)) {
        return element;
      }
    }
    return skipped;
  }

  /// The nearest open skipped run of an HTML tag of [stops], [targets],
  /// [target] or [stop] (each id that is not -1), or, when [foreignStops]
  /// holds, of an SVG or MathML element that bounds scope
  /// ([_isForeignBoundary]): the search a default, list-item, button or
  /// special-element scope makes, where table scope stops at no SVG or
  /// MathML element.
  _SkippedRun? _topSkippedAmong(
    List<int> stops, {
    required bool foreignStops,
    List<int> targets = const <int>[],
    int target = -1,
    int stop = -1,
  }) {
    _SkippedRun? top;
    final Map<int, List<_SkippedRun>>? index = _skippedByTag;
    if (index != null) {
      void consider(int tagId) {
        _stackVisits++;
        final List<_SkippedRun>? runs = index[tagId];
        if (runs != null &&
            runs.isNotEmpty &&
            (top == null || runs.last._seq > top!._seq)) {
          top = runs.last;
        }
      }

      stops.forEach(consider);
      targets.forEach(consider);
      if (target >= 0) {
        consider(target);
      }
      if (stop >= 0) {
        consider(stop);
      }
    }
    if (foreignStops && _skippedForeignBoundaries.isNotEmpty) {
      _stackVisits++;
      final _SkippedRun run = _skippedForeignBoundaries.last;
      if (top == null || run._seq > top!._seq) {
        top = run;
      }
    }
    return top;
  }

  /// The nearest open skipped run a select-scope search for [tagId] takes:
  /// one of [tagId], or any but an `optgroup` or `option`, which alone do
  /// not bound select scope.
  _SkippedRun? _topSkippedInSelectScope(int tagId) {
    _stackVisits += 2;
    _SkippedRun? top = _skippedSelectBounds.isEmpty
        ? null
        : _skippedSelectBounds.last;
    final List<_SkippedRun>? runs = _skippedByTag?[tagId];
    if (runs != null &&
        runs.isNotEmpty &&
        (top == null || runs.last._seq > top._seq)) {
      top = runs.last;
    }
    return top;
  }

  /// The tag ids of the element model's elements that bound the scope
  /// [scopeFact] names, one of the default, list-item, button and table
  /// scopes; [_selectStopFor] adds the `select` the builder's row lets
  /// bound it.
  static List<int> _scopeStopTagIds(int scopeFact) => switch (scopeFact) {
    _defaultScopeFact => _defaultScopeStopTagIds,
    _listItemScopeFact => _listItemScopeStopTagIds,
    _buttonScopeFact => _buttonScopeStopTagIds,
    _ => _tableScopeStopTagIds,
  };

  static final List<int> _defaultScopeStopTagIds = _modelTagIdsWith(
    _defaultScopeFact,
  );
  static final List<int> _listItemScopeStopTagIds = _modelTagIdsWith(
    _listItemScopeFact,
  );
  static final List<int> _buttonScopeStopTagIds = _modelTagIdsWith(
    _buttonScopeFact,
  );
  static final List<int> _tableScopeStopTagIds = _modelTagIdsWith(
    _tableScopeFact,
  );

  /// The tag id of `select` when it bounds the scope [scopeFact] names
  /// ([_selectBoundsScopes]), or -1.
  int _selectStopFor(int scopeFact) =>
      _selectBoundsScopes & scopeFact != 0 ? _HtmlTag.select.index : -1;

  /// The tag ids of the element model's special elements, and of those but
  /// `address`, `div` and `p`.
  static final List<int> _specialTagIds = _modelTagIdsWith(_specialFact);
  static final List<int> _listItemStopTagIds = List<int>.unmodifiable(<int>[
    for (final int tagId in _specialTagIds)
      if (tagId != _HtmlTag.address.index &&
          tagId != _HtmlTag.div.index &&
          tagId != _HtmlTag.p.index)
        tagId,
  ]);

  bool _inTableScope(_HtmlTag tag) => _inScope(tag.index, _tableScopeFact);

  /// Whether a heading element (`h1` to `h6`) is in scope.
  bool _headingInScope() {
    int open = 0;
    for (final _HtmlTag heading in _headingTagIds) {
      open += _openCount(heading.index);
      if (_skippedOpen(heading.index)) {
        open++;
      }
    }
    if (open == 0) {
      return false;
    }
    final HtmlElement? nearest = _nearestOpen(
      (HtmlElement element) =>
          _isHeading(element) || _bounds(element, _defaultScopeFact),
      _skippedRuns.isEmpty
          ? null
          : _topSkippedAmong(
              _defaultScopeStopTagIds,
              foreignStops: true,
              targets: _headingTagIndexes,
              stop: _selectStopFor(_defaultScopeFact),
            ),
    );
    return nearest != null && _isHeading(nearest);
  }

  /// Whether [target], an element, is in scope.
  bool _elementInScope(HtmlElement target) => identical(
    _nearestOpen(
      (HtmlElement element) =>
          identical(element, target) || _bounds(element, _defaultScopeFact),
      _skippedRuns.isEmpty
          ? null
          : _topSkippedAmong(
              _defaultScopeStopTagIds,
              foreignStops: true,
              stop: _selectStopFor(_defaultScopeFact),
            ),
    ),
    target,
  );

  static const List<_HtmlTag> _headingTagIds = <_HtmlTag>[
    _HtmlTag.h1,
    _HtmlTag.h2,
    _HtmlTag.h3,
    _HtmlTag.h4,
    _HtmlTag.h5,
    _HtmlTag.h6,
  ];

  static final List<int> _headingTagIndexes = List<int>.unmodifiable(<int>[
    for (final _HtmlTag heading in _headingTagIds) heading.index,
  ]);

  static bool _isHeading(HtmlElement element) =>
      element.namespace == HtmlNamespace.html &&
      element.tagId >= _HtmlTag.h1.index &&
      element.tagId <= _HtmlTag.h6.index;

  bool _isSpecial(HtmlElement element) =>
      element.namespace == HtmlNamespace.html
      ? _htmlTagFactsOf(element.tagId) & _specialFact != 0
      : _isForeignBoundary(element);

  /// HTML5's "generate implied end tags", popping no element with
  /// [exceptTagId].
  void _generateImpliedEndTags([int exceptTagId = -1]) {
    while (_stack.length > 1) {
      final HtmlElement element = _current;
      if (element.tagId == exceptTagId ||
          element.namespace != HtmlNamespace.html ||
          _htmlTagFactsOf(element.tagId) & _impliedEndFact == 0) {
        return;
      }
      _pop();
    }
  }

  /// HTML5's "close a p element".
  void _closeParagraph([_BuilderTag? endTag]) {
    _generateImpliedEndTags(_HtmlTag.p.index);
    _popUntil(_HtmlTag.p.index, endTag);
  }

  void _closeParagraphInButtonScope() {
    if (_inScope(_HtmlTag.p.index, _buttonScopeFact)) {
      _closeParagraph();
    }
  }

  /// Pops elements while the current node is not an HTML element of
  /// [stops] or the root: HTML5's "clear the stack back to" a table, table
  /// body or table row context.
  void _clearStackBackTo(List<_HtmlTag> stops) {
    while (_stack.length > 1) {
      final HtmlElement element = _current;
      if (element.namespace == HtmlNamespace.html &&
          stops.any((_HtmlTag stop) => stop.index == element.tagId)) {
        return;
      }
      _pop();
    }
  }

  static const List<_HtmlTag> _tableContext = <_HtmlTag>[
    _HtmlTag.table,
    _HtmlTag.template,
  ];

  static const List<_HtmlTag> _tableBodyContext = <_HtmlTag>[
    _HtmlTag.tbody,
    _HtmlTag.tfoot,
    _HtmlTag.thead,
    _HtmlTag.template,
  ];

  static const List<_HtmlTag> _tableRowContext = <_HtmlTag>[
    _HtmlTag.tr,
    _HtmlTag.template,
  ];

  /// HTML5's "reset the insertion mode appropriately" for a fragment whose
  /// context is a `body`.
  void _resetInsertionMode() {
    for (int i = _openReal.length - 1; i > 0; i--) {
      _stackVisits++;
      final HtmlElement node = _openReal[i];
      if (node.namespace != HtmlNamespace.html ||
          node.tagId >= _HtmlTag.values.length) {
        continue;
      }
      switch (_HtmlTag.values[node.tagId]) {
        case _HtmlTag.select when facts.selectInsertionModes:
          for (int j = i - 1; j > 0; j--) {
            _stackVisits++;
            final HtmlElement ancestor = _openReal[j];
            if (_isHtml(ancestor, _HtmlTag.template)) {
              break;
            }
            if (_isHtml(ancestor, _HtmlTag.table)) {
              _mode = _HtmlInsertionMode.inSelectInTable;
              return;
            }
          }
          _mode = _HtmlInsertionMode.inSelect;
          return;
        case _HtmlTag.td || _HtmlTag.th:
          _mode = _HtmlInsertionMode.inCell;
          return;
        case _HtmlTag.tr:
          _mode = _HtmlInsertionMode.inRow;
          return;
        case _HtmlTag.tbody || _HtmlTag.thead || _HtmlTag.tfoot:
          _mode = _HtmlInsertionMode.inTableBody;
          return;
        case _HtmlTag.caption:
          _mode = _HtmlInsertionMode.inCaption;
          return;
        case _HtmlTag.colgroup:
          _mode = _HtmlInsertionMode.inColumnGroup;
          return;
        case _HtmlTag.table:
          _mode = _HtmlInsertionMode.inTable;
          return;
        case _HtmlTag.template:
          _mode = _templateModes.last;
          return;
        default:
          break;
      }
    }
    _mode = _HtmlInsertionMode.inBody;
  }

  // Inserting nodes.

  void _extend(HtmlNode node, int end, int endLine) {
    if (end > node.literalEnd) {
      node.literalEnd = end;
    }
    if (endLine > node.endLineDelta) {
      node.endLineDelta = endLine;
    }
  }

  /// Takes [node] from where it is: its parent's children or the foster
  /// list that holds it.
  void _detach(HtmlNode node) {
    final HtmlElement? table = node._fosteredBefore;
    if (table != null) {
      table._fostered!.remove(node);
      node._fosteredBefore = null;
      node._parent = null;
      return;
    }
    final HtmlElement? from = node._parent;
    if (from != null) {
      from.children.removeAt(from.children.lastIndexOf(node));
      node._parent = null;
    }
  }

  /// Appends [node] to [parent]'s children, taking it from where it is.
  ///
  /// [node] holds no foster list: only an open `table` holds one, and the
  /// adoption agency, the one step that moves a node, never moves an open
  /// `table`, which bounds the scope its formatting element must be in.
  void _appendChild(HtmlElement parent, HtmlNode node) {
    assert(node is! HtmlElement || node._fostered == null);
    _detach(node);
    parent.children.add(node);
    node._parent = parent;
    _extend(parent, node.literalEnd, node.endLineDelta);
  }

  /// Whether a node inserted into [target] while foster parenting is
  /// enabled is fostered: a `table`, `tbody`, `tfoot`, `thead` or `tr`.
  static bool _isFosterTarget(HtmlElement target) {
    if (target.namespace != HtmlNamespace.html) {
      return false;
    }
    final int tagId = target.tagId;
    return tagId == _HtmlTag.table.index ||
        tagId == _HtmlTag.tbody.index ||
        tagId == _HtmlTag.tfoot.index ||
        tagId == _HtmlTag.thead.index ||
        tagId == _HtmlTag.tr.index;
  }

  /// The place HTML5's foster parenting inserts a node: the open `table`
  /// whose foster list takes it (`before`), or the element to append it to
  /// (`parent`) when the last `template` is open inside the last `table`,
  /// the table has no parent, or no table is open.
  ({HtmlElement? before, HtmlElement parent}) _fosterPlace() {
    _repairs |= HtmlTree.fosteredRepair;
    for (int i = _openReal.length - 1; i > 0; i--) {
      _stackVisits++;
      final HtmlElement element = _openReal[i];
      if (_isHtml(element, _HtmlTag.template)) {
        return (before: null, parent: element);
      }
      if (_isHtml(element, _HtmlTag.table)) {
        final HtmlElement? parent = element._parent;
        return parent == null
            ? (before: null, parent: _openReal[i - 1])
            : (before: element, parent: parent);
      }
    }
    return (before: null, parent: root);
  }

  /// Adds [node] to the foster list of [table], to go into [parent] before
  /// it.
  static void _foster(HtmlNode node, HtmlElement table, HtmlElement parent) {
    (table._fostered ??= <HtmlNode>[]).add(node);
    node._parent = parent;
    node._fosteredBefore = table;
  }

  /// Inserts [node] at HTML5's "appropriate place for inserting a node",
  /// [target] or the current node, fostering it when foster parenting is
  /// enabled and the target is a table element.
  ///
  /// A skipped run, as the current node or as [target] (the adoption
  /// agency's common ancestor, when a formatting element was reconstructed
  /// above a skipped entry), places [node] where the run's content goes.
  void _place(HtmlNode node, {HtmlElement? target}) {
    _noteCreatedInFootnote(node);
    final HtmlElement into = target ?? _current;
    if (into is _SkippedRun) {
      final ({HtmlElement? before, HtmlElement parent}) place = into.place!;
      final HtmlElement? table = place.before;
      if (table == null) {
        _appendChild(place.parent, node);
      } else {
        _detach(node);
        _foster(node, table, place.parent);
      }
      return;
    }
    if (_fosterParenting && _isFosterTarget(into)) {
      final ({HtmlElement? before, HtmlElement parent}) place = _fosterPlace();
      final HtmlElement? table = place.before;
      if (table == null) {
        _appendChild(place.parent, node);
        return;
      }
      assert(node is! HtmlElement || node._fostered == null);
      _detach(node);
      _foster(node, table, place.parent);
      return;
    }
    _appendChild(into, node);
  }

  /// Splices [table]'s foster list into the table's parent, just before
  /// the table, joining a fostered text at its start to a text before the
  /// table, as HTML5's "insert a character" joins it.
  void _spliceFostered(HtmlElement table) {
    final List<HtmlNode> fostered = table._fostered!;
    table._fostered = null;
    if (fostered.isEmpty) {
      return;
    }
    final HtmlElement parent = fostered.first._parent!;
    final List<HtmlNode> children = parent.children;
    final int at = children.lastIndexOf(table);
    for (final HtmlNode node in fostered) {
      node._fosteredBefore = null;
    }
    int from = 0;
    final HtmlNode first = fostered.first;
    if (at > 0 && first is HtmlText) {
      final HtmlNode last = children[at - 1];
      if (last is HtmlText) {
        final HtmlText before = _ownedTextAt(parent, at - 1, last);
        _appendTextOrigin(before, first._mdOrigin);
        before._append(first.text);
        before._footnoteFlags |= first._footnoteFlags;
        _extend(before, first.literalEnd, first.endLineDelta);
        from = 1;
      }
    }
    children.insertAll(
      at < 0 ? children.length : at,
      from == 0 ? fostered : fostered.sublist(from),
    );
  }

  /// [text], the child of [parent] at [index], or, in a run that shares the
  /// closed nodes before its boundary with the tree it was resumed from
  /// ([resumeRun]), a copy that takes its place: the run may write the
  /// answer, and the other tree keeps its text. [parent] then shares only
  /// the children before it ([_FlowSplice.prefixLength]).
  HtmlText _ownedTextAt(HtmlElement parent, int index, HtmlText text) {
    final Map<HtmlText, HtmlText>? copied = _resumedFrom?.texts;
    if (copied == null || copied.containsValue(text)) {
      return text;
    }
    final HtmlText own = ownedHtmlTextCopy(text).._parent = parent;
    parent.children[index] = own;
    final _FlowSplice? splice = parent._flowSplice;
    if (splice != null && splice.prefixLength > index) {
      splice.prefixLength = index;
    }
    return own;
  }

  /// Creates the element [tag] starts, recording its kind in
  /// [_elementKinds].
  HtmlElement _elementFor(_BuilderTag tag) {
    final int tagId = tag.tagId;
    if (tagId == _HtmlTag.ul.index || tagId == _HtmlTag.ol.index) {
      _elementKinds |= HtmlTree.listElements;
    } else if (tagId == _HtmlTag.img.index) {
      _elementKinds |= HtmlTree.imageElements;
    }
    final HtmlElement element = HtmlElement(
      tagId,
      tag.attrs,
      literalStart: tag.start,
      literalEnd: tag.end,
      startLineDelta: tag.startLine,
      endLineDelta: tag.endLine,
      startTagEnd: tag.startTagEnd,
      isMarkdownOrigin: tag.isMarkdownOrigin,
      mdOrigin: tag.mdOrigin,
    );
    final _MarkdownBlockMark? mark = tag.mdMark;
    if (mark != null) {
      element._blockMark = mark;
      if (mark.endsDefinition != null) {
        _elementKinds |= HtmlTree.footnoteBackrefs;
      }
    }
    _insertionSanitizer?.noteElement(element);
    return element;
  }

  /// Creates an element for the token [element] was created for, which
  /// begins where the token the builder takes begins.
  HtmlElement _copyOf(HtmlElement element) {
    final HtmlElement copy = HtmlElement(
      element.tagId,
      element.attrs,
      namespace: element.namespace,
      literalStart: _at,
      literalEnd: _at,
      startLineDelta: _atLine,
      endLineDelta: _atLine,
      startTagEnd: _at,
      isMarkdownOrigin: element._isMarkdownOrigin,
      mdOrigin: element._mdOrigin,
    ).._footnoteFlags = element._footnoteFlags & _createdInFootnoteBit;
    _insertionSanitizer?.noteElement(copy);
    return copy;
  }

  /// HTML5's "insert an HTML element": inserts [element] at the
  /// appropriate place and pushes it.
  HtmlElement _insert(HtmlElement element) {
    _place(element);
    _push(element);
    return element;
  }

  /// Inserts the element [tag] starts, the element of the tag the builder
  /// takes ([_lastInserted]), when the past-limit rule opens it
  /// ([_hasRoomFor]). Otherwise the tag becomes a skipped entry ([_skip]),
  /// or, inside a removing entry, a discarded one, and the answer is
  /// `null`: the caller then takes none of the steps that follow the
  /// element's insertion, so a tag past a bound changes no insertion mode.
  HtmlElement? _insertTag(_BuilderTag tag) {
    _lastSkipped = null;
    if (_removingUnits > 0) {
      _discard(tag.tagId);
      return null;
    }
    if (!tag.isMarkdownOrigin && !_hasRoomFor(tag.tagId, HtmlNamespace.html)) {
      _skip(tag, tag.tagId, HtmlNamespace.html);
      return null;
    }
    if ((tag.tagId == _HtmlTag.ul.index || tag.tagId == _HtmlTag.ol.index) &&
        _openCount(tag.tagId) >= ListAncestry.limit) {
      _overDeepLists++;
    }
    if (!tag.isMarkdownOrigin) {
      if (tag.tagId == _HtmlTag.abbr.index) {
        _sawAbbrElement = true;
      } else if (tag.tagId == _HtmlTag.pre.index) {
        _sawPreElement = true;
      } else if (tag.tagId == _HtmlTag.img.index &&
          !_hasSrcAttribute(tag.attrs)) {
        _sawImgWithoutSrc = true;
      }
    }
    final HtmlElement element = _insert(_elementFor(tag));
    _lastInserted = element;
    if (!facts.selectInsertionModes && _openCount(_HtmlTag.select.index) > 0) {
      _selectChildInserted(element);
    }
    return element;
  }

  /// Inserts the element [tag] starts and pops it at once; a skipped entry
  /// that takes its place is closed at the tag's end.
  void _insertEmpty(_BuilderTag tag) {
    if (_insertTag(tag) != null) {
      _pop();
      return;
    }
    _popSkippedAtEndOf(tag);
  }

  /// Pops the skipped entry the start tag [tag] just pushed, if any, with a
  /// zero-width end marker at the tag's end: a start tag that closes its own
  /// element at once.
  void _popSkippedAtEndOf(_BuilderTag tag) {
    final _SkippedRun? skipped = _lastSkipped;
    if (skipped != null && identical(_current, skipped)) {
      _popSkippedUnit(
        skipped,
        endTag: _BuilderTag(
          skipped.tagId,
          const <HtmlAttribute>[],
          selfClosing: false,
          start: tag.end,
          end: tag.end,
          startLine: tag.endLine,
          endLine: tag.endLine,
        ),
      );
    }
  }

  Object? _textOriginFor(String text, _HtmlToken token) {
    final Object? origin = token.mdOrigin;
    if (origin == null) {
      return null;
    }
    if (origin is TextNode) {
      return text == origin.text ? origin : TextNode(text, span: origin.span);
    }
    if (origin is SoftBreakNode) {
      return TextNode(text, span: origin.span);
    }
    return origin;
  }

  /// HTML5's "insert a character", for a run of characters: appends [text]
  /// at the appropriate place, to the text before it when there is one, or
  /// as a new text node.
  void _insertText(String text, _HtmlToken token) {
    final Object? origin = _textOriginFor(text, token);
    final HtmlElement current = _current;
    HtmlElement parent = current;
    List<HtmlNode> before = current.children;
    final ({HtmlElement? before, HtmlElement parent})? place =
        current is _SkippedRun
        ? current.place
        : _fosterParenting && _isFosterTarget(current)
        ? _fosterPlace()
        : null;
    if (place != null) {
      parent = place.parent;
      final HtmlElement? table = place.before;
      if (table != null) {
        final List<HtmlNode> fostered = table._fostered ??= <HtmlNode>[];
        final HtmlNode? last = fostered.isEmpty ? null : fostered.last;
        if (last is HtmlText) {
          _appendTextOrigin(last, origin);
          last._append(text);
          _noteCreatedInFootnote(last);
          _extend(last, token.endOffset, token.endLineDelta);
          return;
        }
        final HtmlText node = _textNode(text, token, origin);
        _noteCreatedInFootnote(node);
        _foster(node, table, parent);
        return;
      }
      before = parent.children;
    }
    final HtmlNode? last = before.isEmpty ? null : before.last;
    if (last is HtmlText) {
      _appendTextOrigin(last, origin);
      last._append(text);
      _noteCreatedInFootnote(last);
      _extend(last, token.endOffset, token.endLineDelta);
      _extend(parent, token.endOffset, token.endLineDelta);
      return;
    }
    final HtmlText node = _textNode(text, token, origin);
    _noteCreatedInFootnote(node);
    _appendChild(parent, node);
  }

  HtmlText _textNode(String text, _HtmlToken token, Object? origin) => HtmlText(
    text,
    literalStart: token.startOffset,
    literalEnd: token.endOffset,
    startLineDelta: token.startLineDelta,
    endLineDelta: token.endLineDelta,
    mdOrigin: origin,
  );

  // The past-limit rule.
  //
  // Two counters, [_htmlBlockDepth] and [_htmlInlineDepth], count the open
  // elements, not the root. A start tag's implied closes run first; then
  // [_hasRoomFor] decides whether its element opens. A tag that does not
  // open is skipped: it creates no element, a marker
  // ([_HtmlSkippedTag]) stands for it in the deepest open element, and an
  // entry of its tag goes on the one ordered stack, where it acts as an
  // element of its tag for implied closes, scope and end tags. While a
  // skipped entry that is not phrasing content (a skipped block entry) is
  // open, a start tag is taken by the rule before the insertion modes
  // ([_skippedRegionStartTag]), so no insertion mode changes inside the
  // skipped region. An element removed together with its content
  // ([htmlRemovesWithContent]) met past a bound is a removing entry: while
  // it is open, everything inside it is discarded, its tags still taking
  // their places on the stack.

  /// Whether an element of [tagId] in [namespace] opens at the current
  /// depths: a void element at any depth; a phrasing element (an SVG or
  /// MathML element among them) while [_htmlInlineDepth] is below
  /// [MarkdownBudgets.maxHtmlInlineDepth]; a leaf block (`p`, `h1` to `h6`,
  /// `pre`) while [_htmlBlockDepth] is below one past
  /// [MarkdownBudgets.maxHtmlBlockDepth], inside a skipped region too; any
  /// other element while no skipped block entry is open and
  /// [_htmlBlockDepth] plus the levels its content needs ([_contentRoomOf])
  /// is below [MarkdownBudgets.maxHtmlBlockDepth].
  bool _hasRoomFor(int tagId, HtmlNamespace namespace) {
    if (namespace != HtmlNamespace.html) {
      return _htmlInlineDepth < _maxInlineDepth;
    }
    final int tagFacts = _htmlTagFactsOf(tagId);
    if (tagFacts & _voidFact != 0) {
      return true;
    }
    if (tagFacts & _phrasingFact != 0) {
      return _htmlInlineDepth < _maxInlineDepth;
    }
    if (tagFacts & _leafBlockFact != 0) {
      return _htmlBlockDepth < _maxBlockDepth + 1;
    }
    // While a skipped block entry is open such a tag becomes a skipped
    // entry before it gets here ([_skippedRegionStartTag]); the first clause
    // states the rule where the room is decided, so no caller depends on
    // that routing.
    return _skippedBlockUnits == 0 &&
        _htmlBlockDepth + _contentRoomOf(tagId) < _maxBlockDepth;
  }

  /// Takes the start tag [tag], whose element of [tagId] in [namespace]
  /// does not open, as a skipped entry.
  ///
  /// A skipped block entry is never pushed directly above an open phrasing
  /// entry: the phrasing entries above the nearest entry that is not
  /// phrasing are popped first, as a `<p>` close pops them, down to one
  /// that bounds the default scope (`applet`, `object`, `template`, and
  /// the SVG and MathML elements that bound it), whose own tags close it:
  /// popping one would end it at a tag that cannot end its element, and
  /// move an integration point's HTML content out of its SVG or MathML
  /// element. The formatting elements among them stay on the list
  /// of active formatting elements, so phrasing content after the tag
  /// reconstructs them above the entry. An element removed together with
  /// its content ([htmlRemovesWithContent], by tag name in any namespace)
  /// is a removing entry, which writes no marker.
  void _skip(_BuilderTag tag, int tagId, HtmlNamespace namespace) {
    final bool block =
        namespace == HtmlNamespace.html &&
        _htmlTagFactsOf(tagId) & _phrasingFact == 0;
    if (block) {
      final int pops = _realPops;
      while (_stack.length > 1) {
        final HtmlElement top = _current;
        if (!_isPhrasingEntry(top) || _bounds(top, _defaultScopeFact)) {
          break;
        }
        _pop();
      }
      if (_realPops != pops) {
        _resetInsertionMode();
      }
    }
    final bool removing = htmlRemovesWithContent(tagId, surface);
    _HtmlSkippedTag? marker;
    if (!removing) {
      _insertionSanitizer?.noteWalk();
      marker = _HtmlSkippedTag(
        tagId,
        tag.attrs,
        isEnd: false,
        literalStart: tag.start,
        literalEnd: tag.end,
        startLineDelta: tag.startLine,
        endLineDelta: tag.endLine,
      );
      _place(marker);
    }
    final _SkippedRun run = _pushRun(
      tagId,
      tag.attrs,
      namespace,
      block: block,
      removing: removing,
      discarded: false,
    );
    if (marker != null) {
      // Every entry above a skipped run is popped before it, so its content
      // and its end markers go where its start marker went.
      run.place ??= (before: marker._fosteredBefore, parent: marker._parent!);
    }
  }

  /// Takes a start tag of [tagId] met inside a removing entry: an entry
  /// whose output is discarded, so its end tag closes it and not the
  /// removing entry; a void element leaves nothing.
  void _discard(int tagId) {
    final int tagFacts = _htmlTagFactsOf(tagId);
    if (tagFacts & _voidFact != 0) {
      return;
    }
    _pushRun(
      tagId,
      const <HtmlAttribute>[],
      HtmlNamespace.html,
      block: tagFacts & _phrasingFact == 0,
      removing: false,
      discarded: true,
    );
  }

  /// Pushes a skipped entry of [tagId] in [namespace], adding it to the run
  /// at the top of the stack when that run is of the same HTML tag and
  /// kind.
  _SkippedRun _pushRun(
    int tagId,
    List<HtmlAttribute> attrs,
    HtmlNamespace namespace, {
    required bool block,
    required bool removing,
    required bool discarded,
  }) {
    final HtmlElement top = _current;
    final _SkippedRun run;
    if (top is _SkippedRun &&
        namespace == HtmlNamespace.html &&
        top.namespace == HtmlNamespace.html &&
        top.tagId == tagId &&
        top.removing == removing &&
        top.discarded == discarded) {
      top.count++;
      run = top;
    } else {
      run = _SkippedRun(
        tagId,
        attrs,
        namespace: namespace,
        block: block,
        removing: removing,
        discarded: discarded,
      );
      run
        .._seq = _nextSeq++
        .._open = true;
      _stack.add(run);
      _indexSkipped(run, open: true);
    }
    if (block && !discarded) {
      _skippedBlockUnits++;
    }
    if (removing) {
      _removingUnits++;
    }
    _lastSkipped = run;
    return run;
  }

  /// Pops one entry of [run]: with its end marker, which [endTag] spans
  /// when its own end tag (or a tag that ends it at once) closes it, and
  /// which is otherwise zero-width at [at] (on [atLine]), by default the
  /// start of the token the builder takes.
  void _popSkippedUnit(
    _SkippedRun run, {
    _BuilderTag? endTag,
    int? at,
    int? atLine,
  }) {
    if (run.writesMarkers) {
      _insertionSanitizer?.noteWalk();
      final int start = endTag?.start ?? at ?? _at;
      final int startLine = endTag?.startLine ?? atLine ?? _atLine;
      final _HtmlSkippedTag marker = _HtmlSkippedTag(
        run.tagId,
        const <HtmlAttribute>[],
        isEnd: true,
        literalStart: start,
        literalEnd: endTag?.end ?? start,
        startLineDelta: startLine,
        endLineDelta: endTag?.endLine ?? startLine,
      );
      _noteCreatedInFootnote(marker);
      final ({HtmlElement? before, HtmlElement parent}) place = run.place!;
      final HtmlElement? table = place.before;
      if (table == null) {
        _appendChild(place.parent, marker);
      } else {
        _foster(marker, table, place.parent);
      }
    }
    if (run.block && !run.discarded) {
      _skippedBlockUnits--;
    }
    if (run.removing) {
      _removingUnits--;
    }
    run.count--;
    if (run.count > 0) {
      return;
    }
    run._open = false;
    if (identical(_stack.last, run)) {
      _stack.removeLast();
    } else {
      final int at = _stack.lastIndexOf(run);
      _stackVisits += _stack.length - at;
      _stack.removeAt(at);
    }
    _indexSkipped(run, open: false);
    if (identical(_rawTextSkipped, run)) {
      _rawTextSkipped = null;
    }
  }

  /// Adds [run], a skipped run just pushed, to the position indexes of the
  /// open skipped runs, or, when [open] is `false`, removes it from them as
  /// its last entry leaves the stack.
  void _indexSkipped(_SkippedRun run, {required bool open}) {
    void update(List<_SkippedRun> runs) {
      if (open) {
        runs.add(run);
      } else {
        _removeLast(runs, run);
      }
    }

    update(_skippedRuns);
    if (run.namespace == HtmlNamespace.html) {
      update(
        (_skippedByTag ??= <int, List<_SkippedRun>>{})[run.tagId] ??=
            <_SkippedRun>[],
      );
      update(_skippedHtml);
      if (run.tagId != _HtmlTag.optgroup.index &&
          run.tagId != _HtmlTag.option.index) {
        update(_skippedSelectBounds);
      }
    } else {
      update(_skippedForeignByName[_foreignNameOf(run)] ??= <_SkippedRun>[]);
      update(_skippedSelectBounds);
      if (_isForeignBoundary(run)) {
        update(_skippedForeignBoundaries);
      }
    }
    if (_skippedRuns.isEmpty) {
      _skippedByTag = null;
    }
  }

  /// The name an end tag in foreign content matches [element] by: its tag
  /// name, lowercased, as the tokenizer lowercases the end tag's.
  String _foreignNameOf(HtmlElement element) =>
      names.nameOf(element.tagId).toLowerCase();

  /// Removes [run] from [runs], where it is the last more often than not.
  void _removeLast(List<_SkippedRun> runs, _SkippedRun run) {
    if (identical(runs.last, run)) {
      runs.removeLast();
    } else {
      final int at = runs.lastIndexOf(run);
      _stackVisits += runs.length - at;
      runs.removeAt(at);
    }
  }

  /// Takes a start tag while a skipped block entry is open, before the
  /// insertion modes: its implied closes come from the element model's
  /// close table ([_skippedRegionCloses]); a void element, a phrasing
  /// element, a leaf block and an SVG or MathML element then take their
  /// insertion mode's steps, which open them where the counters let them,
  /// and every other tag becomes a skipped entry. When the closes end the
  /// skipped region, the tag takes its insertion mode's steps.
  void _skippedRegionStartTag(_BuilderTag tag) {
    final int tagFacts = _htmlTagFactsOf(tag.tagId);
    if (tagFacts & (_voidFact | _phrasingFact | _leafBlockFact) != 0 ||
        (_isForeignFor(startTagId: tag.tagId) &&
            !_foreignBreakoutTags.contains(_known(tag)))) {
      _dispatchStartTag(tag);
      return;
    }
    final int pops = _realPops;
    _skippedRegionCloses(tag);
    if (_skippedBlockUnits == 0) {
      _resetInsertionMode();
      _dispatchStartTag(tag);
      return;
    }
    if (_realPops != pops) {
      _resetInsertionMode();
    }
    _lastSkipped = null;
    _skip(tag, tag.tagId, HtmlNamespace.html);
  }

  /// The element model's close table: the implied closes a start tag runs
  /// inside a skipped region, on the one ordered stack, where a skipped
  /// entry acts as an element of its tag. They are "in body"'s, and for
  /// the table parts, which "in body" ignores, the closes of the table
  /// modes: a cell, a row and a row group close the cell, row and row group
  /// open in table scope that their own element would close.
  void _skippedRegionCloses(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.td || _HtmlTag.th:
        _closeSkippedTableParts(const <_HtmlTag>[_HtmlTag.td, _HtmlTag.th]);
      case _HtmlTag.tr:
        _closeSkippedTableParts(const <_HtmlTag>[
          _HtmlTag.td,
          _HtmlTag.th,
          _HtmlTag.tr,
        ]);
      case _HtmlTag.tbody ||
          _HtmlTag.thead ||
          _HtmlTag.tfoot ||
          _HtmlTag.caption ||
          _HtmlTag.colgroup:
        _closeSkippedTableParts(const <_HtmlTag>[
          _HtmlTag.td,
          _HtmlTag.th,
          _HtmlTag.tr,
          _HtmlTag.tbody,
          _HtmlTag.thead,
          _HtmlTag.tfoot,
          _HtmlTag.caption,
          _HtmlTag.colgroup,
        ]);
      case _HtmlTag.li:
        _closeListItem(const <_HtmlTag>[_HtmlTag.li]);
      case _HtmlTag.dd || _HtmlTag.dt:
        _closeListItem(const <_HtmlTag>[_HtmlTag.dd, _HtmlTag.dt]);
      case _HtmlTag.option || _HtmlTag.optgroup:
        if (_isHtml(_current, _HtmlTag.option)) {
          _pop();
        }
      case _HtmlTag.rb || _HtmlTag.rtc:
        if (_inScope(_HtmlTag.ruby.index, _defaultScopeFact)) {
          _generateImpliedEndTags();
        }
      case _HtmlTag.rp || _HtmlTag.rt:
        if (_inScope(_HtmlTag.ruby.index, _defaultScopeFact)) {
          _generateImpliedEndTags(_HtmlTag.rtc.index);
        }
      case _HtmlTag.address ||
          _HtmlTag.article ||
          _HtmlTag.aside ||
          _HtmlTag.blockquote ||
          _HtmlTag.center ||
          _HtmlTag.details ||
          _HtmlTag.dialog ||
          _HtmlTag.dir ||
          _HtmlTag.div ||
          _HtmlTag.dl ||
          _HtmlTag.fieldset ||
          _HtmlTag.figcaption ||
          _HtmlTag.figure ||
          _HtmlTag.footer ||
          _HtmlTag.form ||
          _HtmlTag.header ||
          _HtmlTag.hgroup ||
          _HtmlTag.listing ||
          _HtmlTag.main ||
          _HtmlTag.menu ||
          _HtmlTag.nav ||
          _HtmlTag.ol ||
          _HtmlTag.plaintext ||
          _HtmlTag.search ||
          _HtmlTag.section ||
          _HtmlTag.summary ||
          _HtmlTag.table ||
          _HtmlTag.ul ||
          _HtmlTag.xmp:
        _closeParagraphInButtonScope();
      default:
        break;
    }
  }

  /// Closes, in turn, the nearest open entry of [closes] in table scope
  /// while it is a skipped entry; at an element of [closes] it pops the
  /// entries above it and stops, leaving the element to its insertion
  /// mode's steps.
  void _closeSkippedTableParts(List<_HtmlTag> closes) {
    bool isClose(HtmlElement element) =>
        element.namespace == HtmlNamespace.html &&
        closes.any((_HtmlTag close) => close.index == element.tagId);
    final List<int> closeIds = <int>[
      for (final _HtmlTag close in closes) close.index,
    ];
    while (true) {
      final HtmlElement? nearest = _nearestOpen(
        (HtmlElement element) =>
            isClose(element) || _bounds(element, _tableScopeFact),
        _skippedRuns.isEmpty
            ? null
            : _topSkippedAmong(
                _tableScopeStopTagIds,
                foreignStops: false,
                targets: closeIds,
              ),
      );
      if (nearest == null || !isClose(nearest)) {
        return;
      }
      while (!identical(_current, nearest)) {
        _pop();
      }
      if (nearest is! _SkippedRun) {
        return;
      }
      _pop();
    }
  }

  /// Takes an end tag whose nearest open entry of its tag is a skipped
  /// entry, for the tags whose insertion-mode steps keep state about their
  /// element (the list of active formatting elements, the insertion mode,
  /// the template modes, the form pointer): the entry is closed as its
  /// element's end tag closes it, in the scope that tag reads, and the
  /// state is left as it is. Answers whether it took [tag].
  bool _endsSkippedEntry(_BuilderTag tag) {
    final int tagId = tag.tagId;
    final List<_SkippedRun>? runs = _skippedByTag?[tagId];
    if (runs == null || runs.isEmpty) {
      return false;
    }
    final int scope;
    switch (_known(tag)) {
      case _HtmlTag.td ||
          _HtmlTag.th ||
          _HtmlTag.tr ||
          _HtmlTag.tbody ||
          _HtmlTag.thead ||
          _HtmlTag.tfoot ||
          _HtmlTag.table ||
          _HtmlTag.caption ||
          _HtmlTag.colgroup:
        scope = _tableScopeFact;
      case _HtmlTag.select:
        scope = facts.selectInsertionModes
            ? _selectScopeFact
            : _defaultScopeFact;
      case _HtmlTag.applet ||
          _HtmlTag.marquee ||
          _HtmlTag.object ||
          _HtmlTag.form:
        scope = _defaultScopeFact;
      case _HtmlTag.template:
        scope = 0;
      default:
        return false;
    }
    final _SkippedRun run = runs.last;
    for (int i = _openReal.length - 1; i > 0; i--) {
      _stackVisits++;
      final HtmlElement element = _openReal[i];
      if (element._seq < run._seq) {
        break;
      }
      if (element.tagId == tagId && element.namespace == HtmlNamespace.html) {
        return false;
      }
    }
    if (scope != 0 && !_inScope(tagId, scope)) {
      return true;
    }
    final int pops = _realPops;
    _generateImpliedEndTags();
    _popUntil(tagId, tag);
    if (_realPops != pops) {
      _resetInsertionMode();
    }
    return true;
  }

  // The list of active formatting elements.

  /// Pushes [element] onto the list of active formatting elements, first
  /// removing the earliest of three entries after the last marker with its
  /// tag, namespace and attributes (Noah's Ark).
  void _pushFormatting(HtmlElement element) {
    int same = 0;
    int earliest = -1;
    for (int i = _formatting.length - 1; i >= 0; i--) {
      final HtmlElement? entry = _formatting[i];
      if (entry == null) {
        break;
      }
      if (entry.tagId == element.tagId &&
          entry.namespace == element.namespace &&
          _sameAttributes(entry.attrs, element.attrs)) {
        same++;
        earliest = i;
      }
    }
    if (same >= 3) {
      _formatting.removeAt(earliest);
    }
    _formatting.add(element);
  }

  /// Pushes [element] onto the list of active formatting elements when the
  /// tag opened one; a formatting tag past the inline bound is a skipped
  /// entry, which the list never holds.
  void _pushFormattingOf(HtmlElement? element) {
    if (element != null) {
      _pushFormatting(element);
    }
  }

  static bool _sameAttributes(List<HtmlAttribute> a, List<HtmlAttribute> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final HtmlAttribute attribute in a) {
      bool found = false;
      for (final HtmlAttribute other in b) {
        if (other.name == attribute.name) {
          found = other.value == attribute.value;
          break;
        }
      }
      if (!found) {
        return false;
      }
    }
    return true;
  }

  /// HTML5's "clear the list of active formatting elements up to the last
  /// marker".
  void _clearFormattingToMarker() {
    while (_formatting.isNotEmpty) {
      if (_formatting.removeLast() == null) {
        return;
      }
    }
  }

  /// The index of the last element with [tagId] after the last marker on
  /// the list of active formatting elements, or -1.
  int _lastFormattingAfterMarker(int tagId) {
    for (int i = _formatting.length - 1; i >= 0; i--) {
      final HtmlElement? entry = _formatting[i];
      if (entry == null) {
        return -1;
      }
      if (entry.tagId == tagId && entry.namespace == HtmlNamespace.html) {
        return i;
      }
    }
    return -1;
  }

  /// HTML5's "reconstruct the active formatting elements": creates an
  /// element for each entry after the last entry that is a marker or open,
  /// in order, and opens it. An entry the builder does not copy
  /// ([_createsCopyOf]) creates no element and leaves the list.
  ///
  /// Reconstruction creates no element past the inline bound: an entry it
  /// reaches there leaves the list and becomes a skipped entry of its tag,
  /// with a zero-width start marker. Inside a removing entry it creates
  /// nothing.
  void _reconstructFormatting() {
    final List<HtmlElement?> list = _formatting;
    if (list.isEmpty || _removingUnits > 0) {
      return;
    }
    final HtmlElement? last = list.last;
    if (last == null || last._open) {
      return;
    }
    int i = list.length - 1;
    while (i > 0) {
      final HtmlElement? before = list[i - 1];
      if (before == null || before._open) {
        break;
      }
      i--;
    }
    List<HtmlElement>? replacedMd;
    while (i < list.length) {
      final HtmlElement entry = list[i]!;
      if (!_createsCopyOf(entry)) {
        list.removeAt(i);
        continue;
      }
      if (!entry._isMarkdownOrigin &&
          !_hasRoomFor(entry.tagId, entry.namespace)) {
        list.removeAt(i);
        _skip(
          _BuilderTag(
            entry.tagId,
            entry.attrs,
            selfClosing: false,
            start: _at,
            end: _at,
            startLine: _atLine,
            endLine: _atLine,
          ),
          entry.tagId,
          entry.namespace,
        );
        continue;
      }
      if (entry._isMarkdownOrigin && entry._mdOrigin != null) {
        (replacedMd ??= <HtmlElement>[]).add(entry);
      }
      list[i] = _insert(_copyOf(entry));
      i++;
    }
    if (replacedMd != null) {
      for (int k = replacedMd.length - 1; k >= 0; k--) {
        final HtmlElement orig = replacedMd[k];
        if (orig.children.isNotEmpty || orig._fosteredBefore != null) {
          continue;
        }
        final HtmlElement? parent = orig._parent;
        if (parent != null && parent.children.remove(orig)) {
          orig._parent = null;
          _recomputeImplicitEnd(parent);
        }
      }
    }
  }

  /// Recomputes [element]'s end offset and line from its start tag and
  /// remaining children when [element] was closed implicitly and an empty
  /// reconstructed Markdown formatting element was detached from it.
  static void _recomputeImplicitEnd(HtmlElement element) {
    HtmlElement? cur = element;
    while (cur != null && cur._endTagStart < 0 && !cur._open) {
      int end = cur._startTagEnd;
      int endLine = cur.startLineDelta;
      final List<HtmlNode> ch = cur.children;
      for (int j = 0; j < ch.length; j++) {
        final HtmlNode child = ch[j];
        if (child.literalEnd > end) {
          end = child.literalEnd;
        }
        if (child.endLineDelta > endLine) {
          endLine = child.endLineDelta;
        }
      }
      cur.literalEnd = end;
      cur.endLineDelta = endLine;
      cur = cur._parent;
    }
  }

  /// HTML5's adoption agency algorithm for the tag with [subject]; answers
  /// `false` when the token is to be handled as "any other end tag".
  /// [endTag] is the end tag the algorithm runs for, if any.
  ///
  /// A skipped entry is never on the list of active formatting elements and
  /// is never a furthest block: one at the top of the stack with
  /// [subject]'s tag is popped by the first step, and a skipped phrasing
  /// entry between the formatting element and the top of the stack is
  /// popped or removed with its end marker, as HTML5 pops a phrasing
  /// element there.
  bool _adoptionAgency(int subject, [_BuilderTag? endTag]) {
    final HtmlElement current = _current;
    if (current.tagId == subject &&
        current.namespace == HtmlNamespace.html &&
        !_formatting.contains(current)) {
      _pop(endTag);
      return true;
    }
    for (int outer = 0; outer < 8; outer++) {
      final int formattingIndex = _lastFormattingAfterMarker(subject);
      if (formattingIndex < 0) {
        return false;
      }
      final HtmlElement formatting = _formatting[formattingIndex]!;
      if (!formatting._open) {
        _formatting.removeAt(formattingIndex);
        return true;
      }
      if (!_elementInScope(formatting)) {
        return true;
      }
      final int formattingAt = _stack.lastIndexOf(formatting);
      _stackVisits += _stack.length - formattingAt;
      int furthestAt = -1;
      for (int i = formattingAt + 1; i < _stack.length; i++) {
        _stackVisits++;
        final HtmlElement entry = _stack[i];
        if (entry is! _SkippedRun && _isSpecial(entry)) {
          furthestAt = i;
          break;
        }
      }
      if (furthestAt < 0) {
        while (true) {
          final bool matched = identical(_stack.last, formatting);
          final HtmlElement popped = _pop(matched ? endTag : null);
          if (identical(popped, formatting)) {
            break;
          }
        }
        _formatting.remove(formatting);
        return true;
      }
      _repairs |= HtmlTree.furthestBlockRepair;
      final HtmlElement furthest = _stack[furthestAt];
      final HtmlElement commonAncestor = _stack[formattingAt - 1];
      int bookmark = formattingIndex;
      HtmlElement lastNode = furthest;
      int nodeAt = furthestAt;
      for (int inner = 1; ; inner++) {
        nodeAt--;
        final HtmlElement node = _stack[nodeAt];
        if (identical(node, formatting)) {
          break;
        }
        if (node is _SkippedRun) {
          // Each entry of the run is a node the step removes.
          inner += node.count - 1;
          while (node._open) {
            _popSkippedUnit(node);
          }
          continue;
        }
        int entry = _formatting.indexOf(node);
        if (entry >= 0 && (inner > 3 || !_createsCopyOf(node))) {
          _formatting.removeAt(entry);
          if (entry < bookmark) {
            bookmark--;
          }
          entry = -1;
        }
        if (entry < 0) {
          _stack.removeAt(nodeAt);
          _openReal.removeAt(_openReal.lastIndexOf(node));
          _closed(node);
          continue;
        }
        final HtmlElement copy = _copyOf(node);
        _formatting[entry] = copy;
        _stack[nodeAt] = copy;
        _openReal[_openReal.lastIndexOf(node)] = copy;
        copy._seq = node._seq;
        node._open = false;
        copy._open = true;
        if (identical(lastNode, furthest)) {
          bookmark = entry + 1;
        }
        _appendChild(copy, lastNode);
        lastNode = copy;
      }
      _place(lastNode, target: commonAncestor);
      if (!_createsCopyOf(formatting)) {
        _formatting.remove(formatting);
        _removeFromStack(formatting);
        return true;
      }
      final HtmlElement copy = _copyOf(formatting);
      for (final HtmlNode child in furthest.children) {
        assert(child is! HtmlElement || child._fostered == null);
        copy.children.add(child);
        child._parent = copy;
      }
      furthest.children.clear();
      // The markers of a skipped run that stood in the furthest block went
      // with its children, and the run's content follows them.
      for (int i = _skippedRuns.length - 1; i >= 0; i--) {
        _stackVisits++;
        final _SkippedRun run = _skippedRuns[i];
        if (run._seq < furthest._seq) {
          break;
        }
        final ({HtmlElement? before, HtmlElement parent})? place = run.place;
        if (place != null && identical(place.parent, furthest)) {
          run.place = (before: place.before, parent: copy);
        }
      }
      _appendChild(furthest, copy);
      final int formattingEntry = _formatting.indexOf(formatting);
      _formatting.removeAt(formattingEntry);
      if (formattingEntry < bookmark) {
        bookmark--;
      }
      _formatting.insert(bookmark, copy);
      _removeFromStack(formatting);
      _stack.insert(_stack.lastIndexOf(furthest) + 1, copy);
      _openReal.insert(_openReal.lastIndexOf(furthest) + 1, copy);
      copy._seq = furthest._seq;
      copy._open = true;
      _countOpen(copy, 1);
    }
    return true;
  }

  // The tree construction dispatcher.

  /// Whether a token goes to the rules for foreign content rather than the
  /// current insertion mode: the current node is an SVG or MathML element,
  /// other than an integration point the token is taken at in HTML content.
  /// [startTagId] is a start tag's id, or -1 for any other token, and
  /// [text] says whether the token is characters.
  bool _isForeignFor({int startTagId = -1, bool text = false}) {
    final HtmlElement node = _current;
    if (node.namespace == HtmlNamespace.html) {
      return false;
    }
    final bool start = startTagId >= 0;
    if (_isMathTextIntegrationPoint(node) &&
        (text ||
            (start &&
                startTagId != _mglyphId &&
                startTagId != _malignmarkId))) {
      return false;
    }
    if (start &&
        startTagId == _HtmlTag.svg.index &&
        node.namespace == HtmlNamespace.mathml &&
        node.tagId == _annotationXmlId) {
      return false;
    }
    return !((start || text) && _isHtmlIntegrationPoint(node));
  }

  /// Takes a run of characters; inside a removing entry it is discarded.
  void _text(String text, _HtmlToken token) {
    if (_removingUnits > 0) {
      return;
    }
    switch (_mode) {
      case _HtmlInsertionMode.text:
        _insertText(text, token);
        return;
      case _HtmlInsertionMode.inTableText:
        _pendingTableText.add((text, token));
        return;
      default:
        break;
    }
    if (_isForeignFor(text: true)) {
      final String kept = text.contains('\u0000')
          ? text.replaceAll('\u0000', '�')
          : text;
      _insertText(kept, token);
      if (_framesetOk && !_isAllHtmlWhitespace(kept)) {
        _framesetOk = false;
      }
      return;
    }
    _htmlText(text, token);
  }

  /// Takes a run of characters in the current insertion mode.
  void _htmlText(String text, _HtmlToken token) {
    switch (_mode) {
      case _HtmlInsertionMode.inTable ||
          _HtmlInsertionMode.inTableBody ||
          _HtmlInsertionMode.inRow:
        if (_takesTableText(_current)) {
          _originalMode = _mode;
          _mode = _HtmlInsertionMode.inTableText;
          _pendingTableText.add((text, token));
          return;
        }
        _fosterParenting = true;
        _bodyText(text, token);
        _fosterParenting = false;
      case _HtmlInsertionMode.inColumnGroup:
        int spaces = 0;
        while (spaces < text.length &&
            isHtmlAsciiWhitespace(text.codeUnitAt(spaces))) {
          spaces++;
        }
        if (spaces > 0) {
          _insertText(text.substring(0, spaces), token);
        }
        if (spaces == text.length) {
          return;
        }
        if (!_isHtml(_current, _HtmlTag.colgroup)) {
          // Each character is ignored and each space inserted.
          final String kept = text
              .substring(spaces)
              .split('')
              .where((String c) => isHtmlAsciiWhitespace(c.codeUnitAt(0)))
              .join();
          if (kept.isNotEmpty) {
            _insertText(kept, token);
          }
          return;
        }
        _pop();
        _mode = _HtmlInsertionMode.inTable;
        _text(text.substring(spaces), token);
      case _HtmlInsertionMode.inSelect || _HtmlInsertionMode.inSelectInTable:
        final String kept = text.contains('\u0000')
            ? text.replaceAll('\u0000', '')
            : text;
        if (kept.isNotEmpty) {
          _insertText(kept, token);
        }
      default:
        _bodyText(text, token);
    }
  }

  /// Whether the characters that follow in [current], in a table's insertion
  /// modes, are read by "in table text".
  static bool _takesTableText(HtmlElement current) =>
      _isFosterTarget(current) || _isHtml(current, _HtmlTag.template);

  /// Ends "in table text": inserts the pending characters, fostered when
  /// any is not white space, and goes back to the original insertion mode.
  void _flushTableText() {
    if (_mode != _HtmlInsertionMode.inTableText) {
      return;
    }
    _mode = _originalMode;
    bool spaceOnly = true;
    for (final (String text, _) in _pendingTableText) {
      if (!_isAllHtmlWhitespace(text.replaceAll('\u0000', ''))) {
        spaceOnly = false;
        break;
      }
    }
    for (final (String text, _HtmlToken token) in _pendingTableText) {
      if (spaceOnly) {
        final String kept = text.replaceAll('\u0000', '');
        if (kept.isNotEmpty) {
          _insertText(kept, token);
        }
      } else if (token.mdOrigin case final MarkdownInlineNode node
          when node is! TextNode) {
        _fosterAtom(
          _atomOf(
            node,
            start: token.startOffset,
            end: token.endOffset,
            startLine: token.startLineDelta,
            endLine: token.endLineDelta,
          ),
        );
      } else {
        _fosterParenting = true;
        _bodyText(text, token);
        _fosterParenting = false;
      }
    }
    _pendingTableText.clear();
  }

  static bool _isAllHtmlWhitespace(String text) {
    for (int i = 0; i < text.length; i++) {
      if (!isHtmlAsciiWhitespace(text.codeUnitAt(i))) {
        return false;
      }
    }
    return true;
  }

  /// Takes the end of the input.
  void _endOfFile() {
    _flushTableText();
    if (_mode == _HtmlInsertionMode.text) {
      _pop();
      _mode = _originalMode;
    }
    while (_templateModes.isNotEmpty &&
        _openCount(_HtmlTag.template.index) > 0) {
      HtmlElement template = root;
      for (int i = _openReal.length - 1; i > 0; i--) {
        if (_isHtml(_openReal[i], _HtmlTag.template)) {
          template = _openReal[i];
          break;
        }
      }
      while (!identical(_pop(), template)) {}
      _clearFormattingToMarker();
      _templateModes.removeLast();
      _resetInsertionMode();
    }
    // Parsing stops: every open element leaves the stack, the current node
    // first, and every skipped entry closes with an end marker at the end
    // of the fragment.
    for (int i = _stack.length - 1; i > 0; i--) {
      final HtmlElement entry = _stack[i];
      if (entry is _SkippedRun) {
        while (entry._open) {
          _popSkippedUnit(entry, at: _fragmentEnd, atLine: _fragmentEndLine);
        }
      } else {
        _closed(entry);
      }
    }
    for (int i = _openReal.length - 1; i > 0; i--) {
      final HtmlElement element = _openReal[i];
      if (element.children.isNotEmpty) {
        final HtmlNode last = element.children.last;
        _extend(element, last.literalEnd, last.endLineDelta);
      }
      _extend(_openReal[i - 1], element.literalEnd, element.endLineDelta);
    }
  }

  /// Takes a start tag: inside a removing entry as a discarded entry,
  /// inside a skipped region by the past-limit rule
  /// ([_skippedRegionStartTag]), and otherwise in the current insertion
  /// mode or foreign content.
  void _startTag(_BuilderTag tag) {
    if (_removingUnits > 0) {
      _discard(tag.tagId);
      return;
    }
    if (_skippedBlockUnits > 0) {
      _skippedRegionStartTag(tag);
      return;
    }
    _dispatchStartTag(tag);
  }

  /// Takes a start tag in foreign content or the current insertion mode.
  void _dispatchStartTag(_BuilderTag tag) {
    if (_isForeignFor(startTagId: tag.tagId)) {
      _foreignStartTag(tag);
    } else {
      _htmlStartTag(tag);
    }
  }

  /// Takes an end tag.
  void _endTag(_BuilderTag tag) {
    final _SkippedRun? rawText = _rawTextSkipped;
    if (rawText != null) {
      // The tokenizer leaves a raw-text state only at the element's end
      // tag, which closes the skipped entry that set the state.
      _rawTextSkipped = null;
      if (identical(_current, rawText)) {
        _pop(tag);
      }
      return;
    }
    if (_mode == _HtmlInsertionMode.text) {
      _pop(tag);
      _mode = _originalMode;
      return;
    }
    if (_endsSkippedEntry(tag)) {
      return;
    }
    if (_isForeignFor()) {
      _foreignEndTag(tag);
    } else {
      _htmlEndTag(tag);
    }
  }

  /// Takes a start tag in the current insertion mode.
  void _htmlStartTag(_BuilderTag tag) {
    switch (_mode) {
      case _HtmlInsertionMode.inTable:
        _tableStartTag(tag);
      case _HtmlInsertionMode.inCaption:
        _captionStartTag(tag);
      case _HtmlInsertionMode.inColumnGroup:
        _columnGroupStartTag(tag);
      case _HtmlInsertionMode.inTableBody:
        _tableBodyStartTag(tag);
      case _HtmlInsertionMode.inRow:
        _rowStartTag(tag);
      case _HtmlInsertionMode.inCell:
        _cellStartTag(tag);
      case _HtmlInsertionMode.inSelect:
        _selectStartTag(tag);
      case _HtmlInsertionMode.inSelectInTable:
        _selectInTableStartTag(tag);
      case _HtmlInsertionMode.inTemplate:
        _templateStartTag(tag);
      default:
        _bodyStartTag(tag);
    }
  }

  /// Takes an end tag in the current insertion mode.
  void _htmlEndTag(_BuilderTag tag) {
    switch (_mode) {
      case _HtmlInsertionMode.inTable:
        _tableEndTag(tag);
      case _HtmlInsertionMode.inCaption:
        _captionEndTag(tag);
      case _HtmlInsertionMode.inColumnGroup:
        _columnGroupEndTag(tag);
      case _HtmlInsertionMode.inTableBody:
        _tableBodyEndTag(tag);
      case _HtmlInsertionMode.inRow:
        _rowEndTag(tag);
      case _HtmlInsertionMode.inCell:
        _cellEndTag(tag);
      case _HtmlInsertionMode.inSelect:
        _selectEndTag(tag);
      case _HtmlInsertionMode.inSelectInTable:
        _selectInTableEndTag(tag);
      case _HtmlInsertionMode.inTemplate:
        if (_isHtmlTag(tag, _HtmlTag.template)) {
          _templateEndTag(tag);
        }
      default:
        _bodyEndTag(tag);
    }
  }

  static _HtmlTag? _known(_BuilderTag tag) =>
      tag.tagId < _HtmlTag.values.length ? _HtmlTag.values[tag.tagId] : null;

  static bool _isHtmlTag(_BuilderTag tag, _HtmlTag known) =>
      tag.tagId == known.index;

  // "In body".

  /// Takes a run of characters in "in body".
  void _bodyText(String text, _HtmlToken token) {
    // "In body" ignores U+0000.
    final String kept = text.contains('\u0000')
        ? text.replaceAll('\u0000', '')
        : text;
    if (kept.isEmpty) {
      return;
    }
    _reconstructFormatting();
    _insertText(kept, token);
    if (_framesetOk && !_isAllHtmlWhitespace(kept)) {
      _framesetOk = false;
    }
  }

  /// Takes a start tag in "in body".
  void _bodyStartTag(_BuilderTag tag) {
    final int tagId = tag.tagId;
    if (_legacyEmpty(tag)) {
      _reconstructFormatting();
      _insertEmpty(tag);
      return;
    }
    switch (_known(tag)) {
      case _HtmlTag.html:
        if (_openCount(_HtmlTag.template.index) == 0) {
          for (final HtmlAttribute attribute in tag.attrs) {
            if (root.attr(attribute.name) == null) {
              root.attrs = <HtmlAttribute>[...root.attrs, attribute];
            }
          }
        }
      case _HtmlTag.base ||
          _HtmlTag.basefont ||
          _HtmlTag.bgsound ||
          _HtmlTag.link ||
          _HtmlTag.meta ||
          _HtmlTag.title ||
          _HtmlTag.noframes ||
          _HtmlTag.style ||
          _HtmlTag.script ||
          _HtmlTag.template:
        _headStartTag(tag);
      case _HtmlTag.body || _HtmlTag.frameset:
        // The stack of a fragment never holds a `body`, so a `<body>` and a
        // `<frameset>` are ignored.
        break;
      case _HtmlTag.address ||
          _HtmlTag.article ||
          _HtmlTag.aside ||
          _HtmlTag.blockquote ||
          _HtmlTag.center ||
          _HtmlTag.details ||
          _HtmlTag.dialog ||
          _HtmlTag.dir ||
          _HtmlTag.div ||
          _HtmlTag.dl ||
          _HtmlTag.fieldset ||
          _HtmlTag.figcaption ||
          _HtmlTag.figure ||
          _HtmlTag.footer ||
          _HtmlTag.header ||
          _HtmlTag.hgroup ||
          _HtmlTag.main ||
          _HtmlTag.menu ||
          _HtmlTag.nav ||
          _HtmlTag.ol ||
          _HtmlTag.p ||
          _HtmlTag.search ||
          _HtmlTag.section ||
          _HtmlTag.summary ||
          _HtmlTag.ul:
        _closeParagraphInButtonScope();
        _insertTag(tag);
      case _HtmlTag.h1 ||
          _HtmlTag.h2 ||
          _HtmlTag.h3 ||
          _HtmlTag.h4 ||
          _HtmlTag.h5 ||
          _HtmlTag.h6:
        _closeParagraphInButtonScope();
        if (_isHeading(_current)) {
          _pop();
        }
        _insertTag(tag);
      case _HtmlTag.pre || _HtmlTag.listing:
        _closeParagraphInButtonScope();
        if (_insertTag(tag) != null) {
          _lineFeedsToDrop = facts.preLineFeeds;
          _framesetOk = false;
        }
      case _HtmlTag.form:
        final bool templateOpen = _openCount(_HtmlTag.template.index) > 0;
        if (_form != null && !templateOpen) {
          break;
        }
        _closeParagraphInButtonScope();
        final HtmlElement? form = _insertTag(tag);
        if (form != null && !templateOpen) {
          _form = form;
        }
      case _HtmlTag.li:
        _closeListItem(const <_HtmlTag>[_HtmlTag.li]);
        _insertTag(tag);
      case _HtmlTag.dd || _HtmlTag.dt:
        _closeListItem(const <_HtmlTag>[_HtmlTag.dd, _HtmlTag.dt]);
        _insertTag(tag);
      case _HtmlTag.plaintext:
        _closeParagraphInButtonScope();
        _insertTag(tag);
      case _HtmlTag.button:
        if (_inScope(tagId, _defaultScopeFact)) {
          _generateImpliedEndTags();
          _popUntil(tagId);
        }
        _reconstructFormatting();
        _insertTag(tag);
        _framesetOk = false;
      case _HtmlTag.a:
        final int open = _lastFormattingAfterMarker(tagId);
        if (open >= 0) {
          final HtmlElement anchor = _formatting[open]!;
          _adoptionAgency(tagId);
          _formatting.remove(anchor);
          _removeFromStack(anchor);
        }
        _reconstructFormatting();
        _pushFormattingOf(_insertTag(tag));
      case _HtmlTag.b ||
          _HtmlTag.big ||
          _HtmlTag.code ||
          _HtmlTag.em ||
          _HtmlTag.font ||
          _HtmlTag.i ||
          _HtmlTag.s ||
          _HtmlTag.small ||
          _HtmlTag.strike ||
          _HtmlTag.strong ||
          _HtmlTag.tt ||
          _HtmlTag.u:
        _reconstructFormatting();
        _pushFormattingOf(_insertTag(tag));
      case _HtmlTag.nobr:
        _reconstructFormatting();
        if (_inScope(tagId, _defaultScopeFact)) {
          if (!_adoptionAgency(tagId)) {
            _otherEndTag(tag);
          }
          _reconstructFormatting();
        }
        _pushFormattingOf(_insertTag(tag));
      case _HtmlTag.applet || _HtmlTag.marquee || _HtmlTag.object:
        _reconstructFormatting();
        if (_insertTag(tag) != null) {
          _formatting.add(null);
          _framesetOk = false;
        }
      case _HtmlTag.table:
        // A fragment is parsed in no-quirks mode.
        _closeParagraphInButtonScope();
        if (_insertTag(tag) != null) {
          _framesetOk = false;
          _mode = _HtmlInsertionMode.inTable;
        }
      case _HtmlTag.area ||
          _HtmlTag.br ||
          _HtmlTag.embed ||
          _HtmlTag.img ||
          _HtmlTag.keygen ||
          _HtmlTag.wbr:
        _reconstructFormatting();
        _insertEmpty(tag);
        _framesetOk = false;
      case _HtmlTag.input:
        if (_closesSelect()) {
          _popUntil(_HtmlTag.select.index);
        }
        _reconstructFormatting();
        _insertEmpty(tag);
        if (!_isHiddenInput(tag)) {
          _framesetOk = false;
        }
      case _HtmlTag.param || _HtmlTag.source || _HtmlTag.track:
        _insertEmpty(tag);
      case _HtmlTag.hr:
        _closeParagraphInButtonScope();
        if (_closesSelect()) {
          _generateImpliedEndTags();
        }
        _insertEmpty(tag);
        _framesetOk = false;
      case _HtmlTag.image:
        _startTag(
          _BuilderTag(
            _HtmlTag.img.index,
            tag.attrs,
            selfClosing: tag.selfClosing,
            start: tag.start,
            end: tag.end,
            startLine: tag.startLine,
            endLine: tag.endLine,
          ),
        );
      case _HtmlTag.textarea:
        if (_insertTag(tag) != null) {
          _lineFeedsToDrop = facts.preLineFeeds;
          _framesetOk = false;
        }
      case _HtmlTag.xmp:
        _closeParagraphInButtonScope();
        _reconstructFormatting();
        _framesetOk = false;
        _insertTag(tag);
      case _HtmlTag.iframe:
        _framesetOk = false;
        _insertTag(tag);
      case _HtmlTag.noembed:
        _insertTag(tag);
      case _HtmlTag.select:
        _bodySelectStartTag(tag);
      case _HtmlTag.option:
        if (_closesSelect()) {
          _generateImpliedEndTags(_HtmlTag.optgroup.index);
        } else if (_isHtml(_current, _HtmlTag.option)) {
          _pop();
        }
        _reconstructFormatting();
        _insertTag(tag);
      case _HtmlTag.optgroup:
        if (_closesSelect()) {
          _generateImpliedEndTags();
        } else if (_isHtml(_current, _HtmlTag.option)) {
          _pop();
        }
        _reconstructFormatting();
        _insertTag(tag);
      case _HtmlTag.rb || _HtmlTag.rtc:
        if (_inScope(_HtmlTag.ruby.index, _defaultScopeFact)) {
          _generateImpliedEndTags();
        }
        _insertTag(tag);
      case _HtmlTag.rp || _HtmlTag.rt:
        if (_inScope(_HtmlTag.ruby.index, _defaultScopeFact)) {
          _generateImpliedEndTags(_HtmlTag.rtc.index);
        }
        _insertTag(tag);
      case _HtmlTag.math:
        _reconstructFormatting();
        _insertForeign(tag, tag.tagId, HtmlNamespace.mathml);
      case _HtmlTag.svg:
        _reconstructFormatting();
        _insertForeign(tag, tag.tagId, HtmlNamespace.svg);
      case _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.frame ||
          _HtmlTag.head ||
          _HtmlTag.tbody ||
          _HtmlTag.td ||
          _HtmlTag.tfoot ||
          _HtmlTag.th ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        // "In body" ignores these.
        break;
      default:
        // "Any other start tag".
        _reconstructFormatting();
        _insertTag(tag);
    }
  }

  static bool _isHiddenInput(_BuilderTag tag) {
    for (final HtmlAttribute attribute in tag.attrs) {
      if (attribute.name == 'type') {
        final String type = attribute.value;
        return type.length == 6 && _matchesAsciiIgnoreCase(type, 0, 'hidden');
      }
    }
    return false;
  }

  /// Whether a `select` is in scope under the specification's select
  /// parsing, where the start tags of `input`, `hr`, `option` and
  /// `optgroup` treat an open `select` apart.
  bool _closesSelect() =>
      !facts.selectInsertionModes &&
      _inScope(_HtmlTag.select.index, _defaultScopeFact);

  /// A `select` start tag in "in body".
  void _bodySelectStartTag(_BuilderTag tag) {
    if (facts.selectInsertionModes) {
      _reconstructFormatting();
      if (_insertTag(tag) == null) {
        return;
      }
      _framesetOk = false;
      _mode = switch (_mode) {
        _HtmlInsertionMode.inTable ||
        _HtmlInsertionMode.inCaption ||
        _HtmlInsertionMode.inTableBody ||
        _HtmlInsertionMode.inRow ||
        _HtmlInsertionMode.inCell => _HtmlInsertionMode.inSelectInTable,
        _ => _HtmlInsertionMode.inSelect,
      };
      return;
    }
    if (_inScope(_HtmlTag.select.index, _defaultScopeFact)) {
      _popUntil(_HtmlTag.select.index);
      return;
    }
    _reconstructFormatting();
    _insertTag(tag);
    _framesetOk = false;
  }

  /// The steps of an `li`, `dd` or `dt` start tag before its element is
  /// inserted: closes the nearest open element of [closes] that no special
  /// element but `address`, `div` and `p` stands above, then a `p` in
  /// button scope.
  void _closeListItem(List<_HtmlTag> closes) {
    _framesetOk = false;
    bool isClose(HtmlElement element) =>
        element.namespace == HtmlNamespace.html &&
        closes.any((_HtmlTag close) => close.index == element.tagId);
    bool stops(HtmlElement element) =>
        _isSpecial(element) &&
        !(element.namespace == HtmlNamespace.html &&
            (element.tagId == _HtmlTag.address.index ||
                element.tagId == _HtmlTag.div.index ||
                element.tagId == _HtmlTag.p.index));
    final HtmlElement? node = _nearestOpen(
      (HtmlElement element) => isClose(element) || stops(element),
      _skippedRuns.isEmpty
          ? null
          : _topSkippedAmong(
              _listItemStopTagIds,
              foreignStops: true,
              targets: <int>[for (final _HtmlTag close in closes) close.index],
            ),
    );
    if (node != null && !identical(node, root) && isClose(node)) {
      _generateImpliedEndTags(node.tagId);
      _popUntil(node.tagId);
    }
    _closeParagraphInButtonScope();
  }

  /// Takes an end tag in "in body".
  void _bodyEndTag(_BuilderTag tag) {
    final int tagId = tag.tagId;
    switch (_known(tag)) {
      case _HtmlTag.body || _HtmlTag.html:
        // A fragment's stack never holds a `body` in scope.
        break;
      case _HtmlTag.template:
        _templateEndTag(tag);
      case _HtmlTag.select when facts.selectInsertionModes:
        _otherEndTag(tag);
      case _HtmlTag.address ||
          _HtmlTag.article ||
          _HtmlTag.aside ||
          _HtmlTag.blockquote ||
          _HtmlTag.button ||
          _HtmlTag.center ||
          _HtmlTag.details ||
          _HtmlTag.dialog ||
          _HtmlTag.dir ||
          _HtmlTag.div ||
          _HtmlTag.dl ||
          _HtmlTag.fieldset ||
          _HtmlTag.figcaption ||
          _HtmlTag.figure ||
          _HtmlTag.footer ||
          _HtmlTag.header ||
          _HtmlTag.hgroup ||
          _HtmlTag.listing ||
          _HtmlTag.main ||
          _HtmlTag.menu ||
          _HtmlTag.nav ||
          _HtmlTag.ol ||
          _HtmlTag.pre ||
          _HtmlTag.search ||
          _HtmlTag.section ||
          _HtmlTag.select ||
          _HtmlTag.summary ||
          _HtmlTag.ul:
        if (_inScope(tagId, _defaultScopeFact)) {
          _generateImpliedEndTags();
          _popUntil(tagId, tag);
        }
      case _HtmlTag.form:
        if (_openCount(_HtmlTag.template.index) > 0) {
          if (_inScope(tagId, _defaultScopeFact)) {
            _generateImpliedEndTags();
            _popUntil(tagId, tag);
          }
          break;
        }
        final HtmlElement? form = _form;
        _form = null;
        if (form == null || !_elementInScope(form)) {
          break;
        }
        _generateImpliedEndTags();
        if (identical(_current, form)) {
          _pop(tag);
        } else {
          _removeFromStack(form);
        }
      case _HtmlTag.p:
        if (!_inScope(tagId, _buttonScopeFact)) {
          _insertTag(_impliedTag(_HtmlTag.p, tag));
        }
        _closeParagraph(tag);
      case _HtmlTag.li:
        if (_inScope(tagId, _listItemScopeFact)) {
          _generateImpliedEndTags(tagId);
          _popUntil(tagId, tag);
        }
      case _HtmlTag.dd || _HtmlTag.dt:
        if (_inScope(tagId, _defaultScopeFact)) {
          _generateImpliedEndTags(tagId);
          _popUntil(tagId, tag);
        }
      case _HtmlTag.h1 ||
          _HtmlTag.h2 ||
          _HtmlTag.h3 ||
          _HtmlTag.h4 ||
          _HtmlTag.h5 ||
          _HtmlTag.h6:
        if (_headingInScope()) {
          _generateImpliedEndTags();
          while (_stack.length > 1) {
            final HtmlElement element = _current;
            _pop(element.tagId == tagId ? tag : null);
            if (_isHeading(element)) {
              break;
            }
          }
        }
      case _ when _htmlTagFactsOf(tagId) & _formattingFact != 0:
        if (!_adoptionAgency(tagId, tag)) {
          _otherEndTag(tag);
        }
      case _HtmlTag.applet || _HtmlTag.marquee || _HtmlTag.object:
        if (_inScope(tagId, _defaultScopeFact)) {
          _generateImpliedEndTags();
          _popUntil(tagId, tag);
          _clearFormattingToMarker();
        }
      case _HtmlTag.br:
        // `</br>` is taken as `<br>`.
        _bodyStartTag(
          _BuilderTag(
            tagId,
            const <HtmlAttribute>[],
            selfClosing: false,
            start: tag.start,
            end: tag.end,
            startLine: tag.startLine,
            endLine: tag.endLine,
          ),
        );
      default:
        _otherEndTag(tag);
    }
  }

  /// "Any other end tag": closes the nearest open element with the tag's
  /// name, unless a special element stands above it.
  void _otherEndTag(_BuilderTag tag) {
    final int tagId = tag.tagId;
    if (_openCount(tagId) == 0 &&
        (_skippedByTag == null || (_skippedByTag![tagId]?.isEmpty ?? true))) {
      return;
    }
    bool isTarget(HtmlElement element) =>
        element.tagId == tagId && element.namespace == HtmlNamespace.html;
    final HtmlElement? node = _nearestOpen(
      (HtmlElement element) => isTarget(element) || _isSpecial(element),
      _skippedRuns.isEmpty
          ? null
          : _topSkippedAmong(_specialTagIds, foreignStops: true, target: tagId),
    );
    if (node == null || identical(node, root) || !isTarget(node)) {
      return;
    }
    _generateImpliedEndTags(tagId);
    while (!identical(_current, node)) {
      _pop();
    }
    _pop(tag);
  }

  // "In head", for the start tags "in body" and the table modes hand it.

  void _headStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.base ||
          _HtmlTag.basefont ||
          _HtmlTag.bgsound ||
          _HtmlTag.link ||
          _HtmlTag.meta:
        _insertEmpty(tag);
      case _HtmlTag.template:
        if (_insertTag(tag) != null) {
          _formatting.add(null);
          _framesetOk = false;
          _mode = _HtmlInsertionMode.inTemplate;
          _templateModes.add(_HtmlInsertionMode.inTemplate);
        }
      default:
        // `title`, `noframes`, `style` and `script`, whose text the
        // tokenizer's state reads.
        _insertTag(tag);
    }
  }

  void _templateEndTag(_BuilderTag tag) {
    if (_openCount(_HtmlTag.template.index) == 0) {
      return;
    }
    // HTML5 generates all implied end tags thoroughly first; every element
    // that pops is above the `template`, which popping to it pops alike.
    _popUntil(_HtmlTag.template.index, tag);
    _clearFormattingToMarker();
    if (_templateModes.isNotEmpty) {
      _templateModes.removeLast();
    }
    _resetInsertionMode();
  }

  // "In table".

  void _tableStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.caption:
        _clearStackBackTo(_tableContext);
        if (_insertTag(tag) != null) {
          _formatting.add(null);
          _mode = _HtmlInsertionMode.inCaption;
        }
      case _HtmlTag.colgroup:
        _clearStackBackTo(_tableContext);
        if (_insertTag(tag) != null) {
          _mode = _HtmlInsertionMode.inColumnGroup;
        }
      case _HtmlTag.col:
        // A table's room ([_contentRoomOf]) holds the elements its parts
        // imply, so the implied element opens; were it skipped, the `col`,
        // a void element, would leave nothing inside it.
        _clearStackBackTo(_tableContext);
        if (_insertTag(_impliedTag(_HtmlTag.colgroup, tag)) == null) {
          break;
        }
        _mode = _HtmlInsertionMode.inColumnGroup;
        _startTag(tag);
      case _HtmlTag.tbody || _HtmlTag.tfoot || _HtmlTag.thead:
        _clearStackBackTo(_tableContext);
        if (_insertTag(tag) != null) {
          _mode = _HtmlInsertionMode.inTableBody;
        }
      case _HtmlTag.td || _HtmlTag.th || _HtmlTag.tr:
        _clearStackBackTo(_tableContext);
        if (_insertTag(_impliedTag(_HtmlTag.tbody, tag)) != null) {
          _mode = _HtmlInsertionMode.inTableBody;
        }
        _startTag(tag);
      case _HtmlTag.table:
        if (!_inTableScope(_HtmlTag.table)) {
          break;
        }
        _repairs |= HtmlTree.tableClosedByTableRepair;
        _popUntil(_HtmlTag.table.index);
        _resetInsertionMode();
        _startTag(tag);
      case _HtmlTag.style || _HtmlTag.script || _HtmlTag.template:
        _headStartTag(tag);
      case _HtmlTag.input when _isHiddenInput(tag):
        _insertEmpty(tag);
      case _HtmlTag.form:
        final bool templateOpen = _openCount(_HtmlTag.template.index) > 0;
        if (_form != null && !templateOpen) {
          break;
        }
        final HtmlElement? form = _insertTag(tag);
        if (form == null) {
          _popSkippedAtEndOf(tag);
          break;
        }
        if (!templateOpen) {
          _form = form;
        }
        _pop();
      default:
        _fosterParenting = true;
        _bodyStartTag(tag);
        _fosterParenting = false;
    }
  }

  void _tableEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.table:
        if (_inTableScope(_HtmlTag.table)) {
          _popUntil(_HtmlTag.table.index, tag);
          _resetInsertionMode();
        }
      case _HtmlTag.body ||
          _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.html ||
          _HtmlTag.tbody ||
          _HtmlTag.td ||
          _HtmlTag.tfoot ||
          _HtmlTag.th ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        break;
      case _HtmlTag.template:
        _templateEndTag(tag);
      default:
        _fosterParenting = true;
        _bodyEndTag(tag);
        _fosterParenting = false;
    }
  }

  // "In caption".

  /// Closes the open `caption` and answers whether one was in table scope.
  bool _closeCaption([_BuilderTag? endTag]) {
    if (!_inTableScope(_HtmlTag.caption)) {
      return false;
    }
    _generateImpliedEndTags();
    _popUntil(_HtmlTag.caption.index, endTag);
    _clearFormattingToMarker();
    _mode = _HtmlInsertionMode.inTable;
    return true;
  }

  void _captionStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.tbody ||
          _HtmlTag.td ||
          _HtmlTag.tfoot ||
          _HtmlTag.th ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        if (_closeCaption()) {
          _startTag(tag);
        }
      default:
        _bodyStartTag(tag);
    }
  }

  void _captionEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.caption:
        _closeCaption(tag);
      case _HtmlTag.table:
        if (_closeCaption()) {
          _endTag(tag);
        }
      case _HtmlTag.body ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.html ||
          _HtmlTag.tbody ||
          _HtmlTag.td ||
          _HtmlTag.tfoot ||
          _HtmlTag.th ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        break;
      default:
        _bodyEndTag(tag);
    }
  }

  // "In column group".

  void _columnGroupStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.html:
        _bodyStartTag(tag);
      case _HtmlTag.col:
        _insertEmpty(tag);
      case _HtmlTag.template:
        _headStartTag(tag);
      default:
        if (_leaveColumnGroup()) {
          _startTag(tag);
        }
    }
  }

  void _columnGroupEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.colgroup:
        if (_isHtml(_current, _HtmlTag.colgroup)) {
          _pop(tag);
          _mode = _HtmlInsertionMode.inTable;
        }
      case _HtmlTag.col:
        break;
      case _HtmlTag.template:
        _templateEndTag(tag);
      default:
        if (_leaveColumnGroup()) {
          _endTag(tag);
        }
    }
  }

  /// "Anything else" in "in column group": pops the current `colgroup` and
  /// answers `true`, so the token is taken again "in table", or answers
  /// `false` to ignore it when the current node is not a `colgroup`.
  bool _leaveColumnGroup() {
    if (!_isHtml(_current, _HtmlTag.colgroup)) {
      return false;
    }
    _pop();
    _mode = _HtmlInsertionMode.inTable;
    return true;
  }

  // "In table body".

  bool _tableSectionInScope() =>
      _inTableScope(_HtmlTag.tbody) ||
      _inTableScope(_HtmlTag.thead) ||
      _inTableScope(_HtmlTag.tfoot);

  /// Pops the open table section and answers whether one was in table
  /// scope.
  bool _closeTableSection([_BuilderTag? endTag]) {
    if (!_tableSectionInScope()) {
      return false;
    }
    _clearStackBackTo(_tableBodyContext);
    _pop(endTag);
    _mode = _HtmlInsertionMode.inTable;
    return true;
  }

  void _tableBodyStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.tr:
        _clearStackBackTo(_tableBodyContext);
        if (_insertTag(tag) != null) {
          _mode = _HtmlInsertionMode.inRow;
        }
      case _HtmlTag.th || _HtmlTag.td:
        _clearStackBackTo(_tableBodyContext);
        if (_insertTag(_impliedTag(_HtmlTag.tr, tag)) != null) {
          _mode = _HtmlInsertionMode.inRow;
        }
        _startTag(tag);
      case _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.tbody ||
          _HtmlTag.tfoot ||
          _HtmlTag.thead:
        if (_closeTableSection()) {
          _startTag(tag);
        }
      default:
        _tableStartTag(tag);
    }
  }

  void _tableBodyEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.tbody || _HtmlTag.tfoot || _HtmlTag.thead:
        if (_inScope(tag.tagId, _tableScopeFact)) {
          _clearStackBackTo(_tableBodyContext);
          _pop(tag);
          _mode = _HtmlInsertionMode.inTable;
        }
      case _HtmlTag.table:
        if (_closeTableSection()) {
          _endTag(tag);
        }
      case _HtmlTag.body ||
          _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.html ||
          _HtmlTag.td ||
          _HtmlTag.th ||
          _HtmlTag.tr:
        break;
      default:
        _tableEndTag(tag);
    }
  }

  // "In row".

  /// Pops the open `tr` and answers whether one was in table scope.
  bool _closeRow([_BuilderTag? endTag]) {
    if (!_inTableScope(_HtmlTag.tr)) {
      return false;
    }
    _clearStackBackTo(_tableRowContext);
    _pop(endTag);
    _mode = _HtmlInsertionMode.inTableBody;
    return true;
  }

  void _rowStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.th || _HtmlTag.td:
        _clearStackBackTo(_tableRowContext);
        if (_insertTag(tag) != null) {
          _mode = _HtmlInsertionMode.inCell;
          _formatting.add(null);
        }
      case _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.tbody ||
          _HtmlTag.tfoot ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        if (_closeRow()) {
          _startTag(tag);
        }
      default:
        _tableStartTag(tag);
    }
  }

  void _rowEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.tr:
        _closeRow(tag);
      case _HtmlTag.table:
        if (_closeRow()) {
          _endTag(tag);
        }
      case _HtmlTag.tbody || _HtmlTag.tfoot || _HtmlTag.thead:
        if (_inScope(tag.tagId, _tableScopeFact) && _closeRow()) {
          _endTag(tag);
        }
      case _HtmlTag.body ||
          _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.html ||
          _HtmlTag.td ||
          _HtmlTag.th:
        break;
      default:
        _tableEndTag(tag);
    }
  }

  // "In cell".

  /// HTML5's "close the cell".
  void _closeCell() {
    _generateImpliedEndTags();
    while (_stack.length > 1) {
      final HtmlElement element = _pop();
      if (_isHtml(element, _HtmlTag.td) || _isHtml(element, _HtmlTag.th)) {
        break;
      }
    }
    _clearFormattingToMarker();
    _mode = _HtmlInsertionMode.inRow;
  }

  void _cellStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.tbody ||
          _HtmlTag.td ||
          _HtmlTag.tfoot ||
          _HtmlTag.th ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        if (_inTableScope(_HtmlTag.td) || _inTableScope(_HtmlTag.th)) {
          _closeCell();
          _startTag(tag);
        }
      default:
        _bodyStartTag(tag);
    }
  }

  void _cellEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.td || _HtmlTag.th:
        if (_inScope(tag.tagId, _tableScopeFact)) {
          _generateImpliedEndTags();
          _popUntil(tag.tagId, tag);
          _clearFormattingToMarker();
          _mode = _HtmlInsertionMode.inRow;
        }
      case _HtmlTag.body ||
          _HtmlTag.caption ||
          _HtmlTag.col ||
          _HtmlTag.colgroup ||
          _HtmlTag.html:
        break;
      case _HtmlTag.table ||
          _HtmlTag.tbody ||
          _HtmlTag.tfoot ||
          _HtmlTag.thead ||
          _HtmlTag.tr:
        if (_inScope(tag.tagId, _tableScopeFact)) {
          _closeCell();
          _endTag(tag);
        }
      default:
        _bodyEndTag(tag);
    }
  }

  // "In select" and "in select in table", under
  // [HtmlBuilderFacts.selectInsertionModes].

  /// Pops the open `select` and answers whether one was in select scope.
  bool _closeSelect([_BuilderTag? endTag]) {
    if (!_inScope(_HtmlTag.select.index, _selectScopeFact)) {
      return false;
    }
    _popUntil(_HtmlTag.select.index, endTag);
    _resetInsertionMode();
    return true;
  }

  void _selectStartTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.html:
        _bodyStartTag(tag);
      case _HtmlTag.option:
        if (_isHtml(_current, _HtmlTag.option)) {
          _pop();
        }
        _insertTag(tag);
      case _HtmlTag.optgroup || _HtmlTag.hr:
        if (_isHtml(_current, _HtmlTag.option)) {
          _pop();
        }
        if (_isHtml(_current, _HtmlTag.optgroup)) {
          _pop();
        }
        if (_isHtmlTag(tag, _HtmlTag.hr)) {
          _insertEmpty(tag);
        } else {
          _insertTag(tag);
        }
      case _HtmlTag.select:
        _closeSelect();
      case _HtmlTag.input || _HtmlTag.keygen || _HtmlTag.textarea:
        if (_closeSelect()) {
          _startTag(tag);
        }
      case _HtmlTag.script || _HtmlTag.template:
        _headStartTag(tag);
      default:
        // "In select" ignores every other start tag.
        break;
    }
  }

  void _selectEndTag(_BuilderTag tag) {
    switch (_known(tag)) {
      case _HtmlTag.optgroup:
        if (_isHtml(_current, _HtmlTag.option) &&
            _stack.length > 2 &&
            _isHtml(_stack[_stack.length - 2], _HtmlTag.optgroup)) {
          _pop();
        }
        if (_isHtml(_current, _HtmlTag.optgroup)) {
          _pop(tag);
        }
      case _HtmlTag.option:
        if (_isHtml(_current, _HtmlTag.option)) {
          _pop(tag);
        }
      case _HtmlTag.select:
        _closeSelect(tag);
      case _HtmlTag.template:
        _templateEndTag(tag);
      default:
        break;
    }
  }

  static const Set<_HtmlTag> _tableTagsClosingSelect = <_HtmlTag>{
    _HtmlTag.caption,
    _HtmlTag.table,
    _HtmlTag.tbody,
    _HtmlTag.tfoot,
    _HtmlTag.thead,
    _HtmlTag.tr,
    _HtmlTag.td,
    _HtmlTag.th,
  };

  void _selectInTableStartTag(_BuilderTag tag) {
    if (_tableTagsClosingSelect.contains(_known(tag))) {
      _popUntil(_HtmlTag.select.index);
      _resetInsertionMode();
      _startTag(tag);
      return;
    }
    _selectStartTag(tag);
  }

  void _selectInTableEndTag(_BuilderTag tag) {
    if (_tableTagsClosingSelect.contains(_known(tag))) {
      if (_inScope(tag.tagId, _tableScopeFact)) {
        _popUntil(_HtmlTag.select.index);
        _resetInsertionMode();
        _endTag(tag);
      }
      return;
    }
    _selectEndTag(tag);
  }

  // "In template".

  void _templateStartTag(_BuilderTag tag) {
    final _HtmlInsertionMode mode;
    switch (_known(tag)) {
      case _HtmlTag.base ||
          _HtmlTag.basefont ||
          _HtmlTag.bgsound ||
          _HtmlTag.link ||
          _HtmlTag.meta ||
          _HtmlTag.noframes ||
          _HtmlTag.script ||
          _HtmlTag.style ||
          _HtmlTag.template ||
          _HtmlTag.title:
        _headStartTag(tag);
        return;
      case _HtmlTag.caption ||
          _HtmlTag.colgroup ||
          _HtmlTag.tbody ||
          _HtmlTag.tfoot ||
          _HtmlTag.thead:
        mode = _HtmlInsertionMode.inTable;
      case _HtmlTag.col:
        mode = _HtmlInsertionMode.inColumnGroup;
      case _HtmlTag.tr:
        mode = _HtmlInsertionMode.inTableBody;
      case _HtmlTag.td || _HtmlTag.th:
        mode = _HtmlInsertionMode.inRow;
      default:
        mode = _HtmlInsertionMode.inBody;
    }
    _setTemplateMode(mode);
    _startTag(tag);
  }

  /// Reads the content of the open `template` that follows in [mode].
  void _setTemplateMode(_HtmlInsertionMode mode) {
    _templateModes
      ..removeLast()
      ..add(mode);
    _mode = mode;
  }

  // Foreign content.

  /// Takes a start tag in SVG or MathML content.
  void _foreignStartTag(_BuilderTag tag) {
    final _HtmlTag? known = _known(tag);
    if (_foreignBreakoutTags.contains(known) ||
        (known == _HtmlTag.font &&
            tag.attrs.any(
              (HtmlAttribute a) =>
                  a.name == 'color' || a.name == 'face' || a.name == 'size',
            ))) {
      _popForeign();
      _startTag(tag);
      return;
    }
    final HtmlNamespace namespace = _current.namespace;
    int tagId = tag.tagId;
    if (namespace == HtmlNamespace.svg) {
      final String? adjusted = _svgTagNameAdjustments[names.nameOf(tagId)];
      if (adjusted != null) {
        tagId = names.idOf(adjusted);
      }
    }
    _insertForeign(tag, tagId, namespace);
  }

  /// Pops the current node until it is an HTML element or an integration
  /// point: the foreign elements a breakout tag ends.
  void _popForeign() {
    while (_stack.length > 1) {
      final HtmlElement node = _current;
      if (node.namespace == HtmlNamespace.html ||
          _isMathTextIntegrationPoint(node) ||
          _isHtmlIntegrationPoint(node)) {
        return;
      }
      _pop();
    }
  }

  /// HTML5's "insert a foreign element" for [tag] in [namespace], named by
  /// [tagId], its attributes adjusted; a start tag written `/>` pops it.
  void _insertForeign(_BuilderTag tag, int tagId, HtmlNamespace namespace) {
    _lastSkipped = null;
    if (!_hasRoomFor(tagId, namespace)) {
      _skip(tag, tagId, namespace);
      if (tag.selfClosing) {
        _popSkippedAtEndOf(tag);
      }
      return;
    }
    List<HtmlAttribute> attrs = tag.attrs;
    if (attrs.isNotEmpty) {
      attrs = <HtmlAttribute>[
        for (final HtmlAttribute a in attrs)
          switch (namespace) {
            HtmlNamespace.svg
                when _svgAttributeAdjustments.containsKey(a.name) =>
              HtmlAttribute(
                _svgAttributeAdjustments[a.name]!,
                a.value,
                hasValue: a.hasValue,
              ),
            HtmlNamespace.mathml when a.name == 'definitionurl' =>
              HtmlAttribute('definitionURL', a.value, hasValue: a.hasValue),
            _ => a,
          },
      ];
    }
    // A back reference stands for its link wherever the tree puts it.
    final bool isBackref = (tag.mdMark?.backref ?? 0) > 0;
    final HtmlElement foreign = HtmlElement(
      tagId,
      attrs,
      namespace: namespace,
      literalStart: tag.start,
      literalEnd: tag.end,
      startLineDelta: tag.startLine,
      endLineDelta: tag.endLine,
      isMarkdownOrigin: isBackref,
    );
    if (isBackref) {
      foreign._blockMark = tag.mdMark;
    }
    _insertionSanitizer?.noteElement(foreign);
    final HtmlElement element = _insert(foreign);
    _lastInserted = element;
    if (tag.selfClosing) {
      _pop();
    }
  }

  /// Takes an end tag in SVG or MathML content.
  void _foreignEndTag(_BuilderTag tag) {
    final _HtmlTag? known = _known(tag);
    if (known == _HtmlTag.br || known == _HtmlTag.p) {
      // HTML5 takes the tag in HTML content once the foreign elements above
      // an integration point or an HTML element are popped.
      _popForeign();
      _htmlEndTag(tag);
      return;
    }
    // HTML5 walks down from the current node, which it matches whatever its
    // namespace, through the SVG and MathML entries below it, and takes the
    // tag in HTML content at the first HTML entry. The entries that walk
    // reaches lie above the nearest HTML entry below the current node (its
    // floor): a few elements, within the depth bounds, and skipped runs,
    // which the name index answers for.
    final String name = names.nameOf(tag.tagId);
    final HtmlElement current = _current;
    HtmlElement? match;
    if (_foreignNameOf(current) == name) {
      match = current;
    } else {
      int floor = -1;
      for (int i = _openReal.length - 1; i >= 0; i--) {
        _stackVisits++;
        final HtmlElement element = _openReal[i];
        if (!identical(element, current) &&
            element.namespace == HtmlNamespace.html) {
          floor = element._seq;
          break;
        }
      }
      for (int i = _skippedHtml.length - 1; i >= 0; i--) {
        _stackVisits++;
        final _SkippedRun run = _skippedHtml[i];
        if (!identical(run, current)) {
          if (run._seq > floor) {
            floor = run._seq;
          }
          break;
        }
      }
      for (int i = _openReal.length - 1; i >= 0; i--) {
        _stackVisits++;
        final HtmlElement element = _openReal[i];
        if (element._seq <= floor) {
          break;
        }
        if (_foreignNameOf(element) == name) {
          match = element;
          break;
        }
      }
      final List<_SkippedRun>? runs = _skippedForeignByName[name];
      if (runs != null && runs.isNotEmpty) {
        final _SkippedRun run = runs.last;
        if (run._seq > floor &&
            !identical(run, current) &&
            (match == null || run._seq > match._seq)) {
          match = run;
        }
      }
    }
    if (match == null) {
      _htmlEndTag(tag);
      return;
    }
    while (!identical(_current, match)) {
      _pop();
    }
    _pop(tag);
  }

  // The specification's select parsing: `selectedcontent`.
  //
  // The builder runs the `selectedcontent` steps the pinned html5lib data
  // exercises, and no others: a `select`'s selected `option` is its last
  // `option` with a `selected` attribute, else its first `option`; when
  // that `option` leaves the stack of open elements, its children are
  // deep-copied into each `selectedcontent` its `select` holds by then,
  // replacing theirs. An `option` and a `selectedcontent` belong to their
  // nearest ancestor `select`.

  /// Records [element], an element inserted while a `select` is open under
  /// the specification's select parsing, when it is an `option` or a
  /// `selectedcontent` inside a `select`.
  void _selectChildInserted(HtmlElement element) {
    if (element.namespace != HtmlNamespace.html) {
      return;
    }
    final bool selectedcontent = element.tagId == _selectedcontentId;
    if (!selectedcontent && element.tagId != _HtmlTag.option.index) {
      return;
    }
    final HtmlElement? select = _selectOf(element);
    if (select == null) {
      return;
    }
    if (selectedcontent) {
      (_selectedContents[select] ??= <HtmlElement>[]).add(element);
    } else if (element.attr('selected') != null) {
      _selectedOptions[select] = element;
    } else {
      _selectedOptions.putIfAbsent(select, () => element);
    }
  }

  /// The nearest ancestor `select` of [element], if any.
  static HtmlElement? _selectOf(HtmlElement element) {
    for (HtmlElement? at = element._parent; at != null; at = at._parent) {
      if (_isHtml(at, _HtmlTag.select)) {
        return at;
      }
    }
    return null;
  }

  /// The steps for [option] leaving the stack of open elements: when it is
  /// its `select`'s selected option, its children are copied into each of
  /// the select's `selectedcontent` elements, replacing theirs.
  void _optionChildrenParsed(HtmlElement option) {
    final HtmlElement? select = _selectOf(option);
    if (select == null || !identical(_selectedOptions[select], option)) {
      return;
    }
    final List<HtmlElement>? contents = _selectedContents[select];
    if (contents == null) {
      return;
    }
    for (final HtmlElement content in contents) {
      for (final HtmlNode child in content.children) {
        child._parent = null;
      }
      content.children.clear();
      for (final HtmlNode child in option.children) {
        _insertionSanitizer?.noteWalk();
        final HtmlNode copy = _deepCopy(child);
        content.children.add(copy);
        copy._parent = content;
      }
    }
  }

  /// A deep copy of [node].
  static HtmlNode _deepCopy(HtmlNode node) {
    switch (node) {
      case HtmlText():
        return HtmlText(
          node.text,
          literalStart: node.literalStart,
          literalEnd: node.literalEnd,
          startLineDelta: node.startLineDelta,
          endLineDelta: node.endLineDelta,
        ).._footnoteFlags = node._footnoteFlags;
      case HtmlElement():
        final HtmlElement copy = HtmlElement(
          node.tagId,
          node.attrs,
          namespace: node.namespace,
          literalStart: node.literalStart,
          literalEnd: node.literalEnd,
          startLineDelta: node.startLineDelta,
          endLineDelta: node.endLineDelta,
        ).._footnoteFlags = node._footnoteFlags;
        for (final HtmlNode child in node.children) {
          final HtmlNode childCopy = _deepCopy(child);
          copy.children.add(childCopy);
          childCopy._parent = copy;
        }
        return copy;
      case _HtmlSkippedTag():
        return _HtmlSkippedTag(
          node.tagId,
          node.attrs,
          isEnd: node.isEnd,
          literalStart: node.literalStart,
          literalEnd: node.literalEnd,
          startLineDelta: node.startLineDelta,
          endLineDelta: node.endLineDelta,
        ).._footnoteFlags = node._footnoteFlags;
    }
  }

  /// Feeds [nodes] of an open Markdown block (wrapped in [containerTagId], e.g.
  /// `<p>`, `<li>`, `<hN>`, `<td>`, or `<th>`) into this builder, preserving
  /// Markdown container/leaf origins and exact scanner [SourceSpan]s across
  /// HTML5 tree construction.
  HtmlTree _buildOpenBlock(
    List<MarkdownInlineNode> nodes, {
    required int containerTagId,
    required SourceSpan blockSpan,
    required MarkdownOptions options,
    void Function([int count])? onStep,
  }) {
    if (containerTagId == _HtmlTag.td.index ||
        containerTagId == _HtmlTag.th.index) {
      return _buildOpenTableCell(
        nodes,
        isHeader: containerTagId == _HtmlTag.th.index,
        cellSpan: blockSpan,
        options: options,
        onStep: onStep,
      );
    }
    _openBlockEnd = blockSpan.endOffset;
    _at = blockSpan.startOffset;
    _atLine = 0;
    _startTag(
      _BuilderTag(
        containerTagId,
        const <HtmlAttribute>[],
        selfClosing: false,
        start: blockSpan.startOffset,
        end: blockSpan.startOffset,
        startLine: 0,
        endLine: 0,
        isMarkdownOrigin: true,
      ),
    );
    _feedOpenBlockList(
      nodes,
      blockSpan: blockSpan,
      options: options,
      onStep: onStep,
    );
    _at = blockSpan.endOffset;
    _atLine = 0;
    _flushTableText();
    _endTag(
      _BuilderTag(
        containerTagId,
        const <HtmlAttribute>[],
        selfClosing: false,
        start: blockSpan.endOffset,
        end: blockSpan.endOffset,
        startLine: 0,
        endLine: 0,
        syntheticEnd: true,
        isMarkdownOrigin: true,
      ),
    );
    _endOfFile();
    return HtmlTree._(root, names, _repairs, _elementKinds);
  }

  HtmlTree _buildOpenTableCell(
    List<MarkdownInlineNode> nodes, {
    required bool isHeader,
    required SourceSpan cellSpan,
    required MarkdownOptions options,
    void Function([int count])? onStep,
  }) {
    final int sectionTagId = isHeader
        ? _HtmlTag.thead.index
        : _HtmlTag.tbody.index;
    final int cellTagId = isHeader ? _HtmlTag.th.index : _HtmlTag.td.index;
    _openBlockEnd = cellSpan.endOffset;
    _at = cellSpan.startOffset;
    _atLine = 0;
    void openSynthetic(int tagId) {
      _startTag(
        _BuilderTag(
          tagId,
          const <HtmlAttribute>[],
          selfClosing: false,
          start: cellSpan.startOffset,
          end: cellSpan.startOffset,
          startLine: 0,
          endLine: 0,
          isMarkdownOrigin: true,
        ),
      );
    }

    void closeSynthetic(int tagId) {
      _endTag(
        _BuilderTag(
          tagId,
          const <HtmlAttribute>[],
          selfClosing: false,
          start: cellSpan.endOffset,
          end: cellSpan.endOffset,
          startLine: 0,
          endLine: 0,
          syntheticEnd: true,
          isMarkdownOrigin: true,
        ),
      );
    }

    openSynthetic(_HtmlTag.table.index);
    openSynthetic(sectionTagId);
    openSynthetic(_HtmlTag.tr.index);
    openSynthetic(cellTagId);
    _feedOpenBlockList(
      nodes,
      blockSpan: cellSpan,
      options: options,
      onStep: onStep,
    );
    _at = cellSpan.endOffset;
    _atLine = 0;
    _flushTableText();
    closeSynthetic(cellTagId);
    closeSynthetic(_HtmlTag.tr.index);
    closeSynthetic(sectionTagId);
    closeSynthetic(_HtmlTag.table.index);
    _endOfFile();
    return HtmlTree._(root, names, _repairs, _elementKinds);
  }

  void _feedOpenBlockList(
    List<MarkdownInlineNode> list, {
    required SourceSpan blockSpan,
    required MarkdownOptions options,
    void Function([int count])? onStep,
  }) {
    final List<MarkdownInlineNode> nodes = foldFeedInlinesOf(list);
    final bool keepMark = keepsHtmlElement(options, 'mark');
    for (int i = 0; i < nodes.length; i++) {
      onStep?.call();
      final MarkdownInlineNode node = nodes[i];
      switch (node) {
        case RawHtmlInlineNode():
          _feedOpenBlockRawHtml(node, blockSpan: blockSpan);
        case TextNode():
          if (node.text.isNotEmpty) {
            _at = node.span.startOffset;
            _atLine = 0;
            _lineFeedsToDrop = 0;
            _text(
              node.text,
              _SpannedHtmlToken.text(
                node.text,
                startOffset: node.span.startOffset,
                endOffset: node.span.endOffset,
                startLineDelta: 0,
                endLineDelta: 0,
                mdOrigin: node,
              ),
            );
          }
        case StrongNode():
          _feedOpenBlockContainer(
            node,
            tagId: _HtmlTag.strong.index,
            attrs: const <HtmlAttribute>[],
            children: rawStrongChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case EmphasisNode():
          _feedOpenBlockContainer(
            node,
            tagId: _HtmlTag.em.index,
            attrs: const <HtmlAttribute>[],
            children: rawEmphasisChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case StrikethroughNode():
          _feedOpenBlockContainer(
            node,
            tagId: _HtmlTag.del.index,
            attrs: const <HtmlAttribute>[],
            children: rawStrikethroughChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case HighlightNode():
          _feedOpenBlockContainer(
            node,
            tagId: keepMark ? _HtmlTag.mark.index : _HtmlTag.span.index,
            attrs: const <HtmlAttribute>[],
            children: rawHighlightChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case SubscriptNode():
          _feedOpenBlockContainer(
            node,
            tagId: _HtmlTag.sub.index,
            attrs: const <HtmlAttribute>[],
            children: rawSubscriptChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case SuperscriptNode():
          _feedOpenBlockContainer(
            node,
            tagId: _HtmlTag.sup.index,
            attrs: const <HtmlAttribute>[],
            children: rawSuperscriptChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case LinkNode():
          _feedOpenBlockContainer(
            node,
            tagId: _HtmlTag.a.index,
            attrs: const <HtmlAttribute>[HtmlAttribute('href', '')],
            children: rawLinkChildren(node),
            blockSpan: blockSpan,
            options: options,
            onStep: onStep,
          );
        case SoftBreakNode() ||
            HardBreakNode() ||
            CodeSpanNode() ||
            ImageNode() ||
            MathInlineNode() ||
            FootnoteRefNode() ||
            AbbrInlineNode() ||
            InlineBreakNode() ||
            AnchorInlineNode() ||
            KbdInlineNode() ||
            PictureInlineNode():
          _feedOpenBlockAtom(node, options: options);
      }
    }
  }

  void _feedOpenBlockRawHtml(
    RawHtmlInlineNode node, {
    required SourceSpan blockSpan,
  }) {
    final String raw = node.html;
    if (raw.isEmpty || _feedScannedTag(node)) {
      return;
    }
    assert(() {
      _openBlockRawHtmlTokenizings.current?.count++;
      return true;
    }());
    final int baseStart = node.span.startOffset;
    final int baseEnd = node.span.endOffset;
    _feedRawTokens(raw, (_HtmlToken tok) {
      int s;
      int e;
      if (tok.kind != _HtmlTokenKind.text &&
          tok.startOffset == 0 &&
          tok.endOffset == raw.length) {
        s = baseStart;
        e = baseEnd;
      } else {
        s = baseStart + tok.startOffset;
        if (s > baseEnd) {
          s = baseEnd;
        }
        e = baseStart + tok.endOffset;
        if (e > baseEnd) {
          e = baseEnd;
        }
        if (e < s) {
          e = s;
        }
      }
      return _spannedTokenOf(
        tok,
        s,
        e,
        textOrigin: tok.kind == _HtmlTokenKind.text
            ? TextNode(
                tok.rawText,
                span: SourceSpan(
                  startOffset: s,
                  endOffset: e,
                  startLine: blockSpan.startLine,
                  endLine: blockSpan.endLine,
                ),
              )
            : null,
      );
    });
  }

  /// Feeds [raw] through the tokenizer, the tokenizer's state kept from the
  /// chunk before, each token taken as [spanned] gives it with its source
  /// offsets, and each comment the tokenizer reads taken in its place: the
  /// one pull loop of raw HTML met inside Markdown content.
  void _feedRawTokens(String raw, _HtmlToken Function(_HtmlToken) spanned) {
    _tokenizer.setChunk(raw);
    final List<_HtmlToken> tokens = _tokenizer.tokens;
    int pos = 0;
    while (pos < raw.length) {
      _tokenizer.cdataAsText = _current.namespace != HtmlNamespace.html;
      pos = _tokenizer.pull(pos);
      for (int i = 0; i < tokens.length; i++) {
        _take(spanned(tokens[i]));
      }
      tokens.clear();
      if (_tokenizer.readCommentToken) {
        _takeComment();
      }
    }
  }

  /// [tok], a token the tokenizer read of raw HTML, as the token the builder
  /// takes at source offsets [s] to [e], a text token recording
  /// [textOrigin].
  static _HtmlToken _spannedTokenOf(
    _HtmlToken tok,
    int s,
    int e, {
    TextNode? textOrigin,
  }) => switch (tok.kind) {
    _HtmlTokenKind.text => _SpannedHtmlToken.text(
      tok.rawText,
      startOffset: s,
      endOffset: e,
      startLineDelta: 0,
      endLineDelta: 0,
      mdOrigin: textOrigin,
    ),
    _HtmlTokenKind.openTag => _SpannedHtmlToken.open(
      tok.name,
      tok.attrs,
      selfClosing: tok.selfClosing,
      startOffset: s,
      endOffset: e,
      startLineDelta: 0,
      endLineDelta: 0,
      tagId: tok.tagId,
    ),
    _HtmlTokenKind.closeTag => _SpannedHtmlToken.close(
      tok.name,
      startOffset: s,
      endOffset: e,
      startLineDelta: 0,
      endLineDelta: 0,
      tagId: tok.tagId,
    ),
  };

  /// Takes [node]'s raw HTML when it is one whole start or end tag, as the
  /// inline scanner matches a raw tag, and answers whether it did. The
  /// tokenizer's tag cursor reads the tag once, into the tag it starts, at
  /// [node]'s span: the tag the tokenizer reads of [node]'s text alone, with
  /// no token made. Anything else is left to the tokenizer: a comment, a
  /// declaration or text, a tag the GFM tag filter escapes, a tag that ends
  /// before [node]'s text does, and any raw HTML met while the tokenizer
  /// reads the text of a raw-text element.
  bool _feedScannedTag(RawHtmlInlineNode node) {
    final _HtmlTokenizer tokenizer = _tokenizer;
    if (tokenizer.state != HtmlTokenizerState.data || !tokenizer._readsHtml5) {
      return false;
    }
    final String raw = node.html;
    if (raw.codeUnitAt(0) != 0x3C) {
      return false;
    }
    final int nameEnd = _html5TagNameEndAt(raw, 0);
    if (nameEnd < 0) {
      return false;
    }
    final bool closing = raw.codeUnitAt(1) == 0x2F;
    final int nameStart = closing ? 2 : 1;
    final int nameKey = _sharedTagNameKey(raw, nameStart, nameEnd);
    final _HtmlTag? known = nameKey < 0 ? null : _htmlTagsByKey[nameKey];
    if (gfmTagFilter &&
        _startsGfmFilteredNameIn(raw, nameStart, nameEnd, nameKey, known)) {
      return false;
    }
    final HtmlTagCursor cursor = tokenizer._tag;
    final int start = node.span.startOffset;
    final int end = node.span.endOffset;
    if (closing) {
      if (cursor._endTagEnd(raw, nameEnd, null) != raw.length) {
        return false;
      }
      _at = start;
      _atLine = 0;
      _lineFeedsToDrop = 0;
      _flushTableText();
      _endTag(
        _BuilderTag(
          known?.index ?? names.idOf(_tagNameOf(raw, nameStart, nameEnd)),
          const <HtmlAttribute>[],
          selfClosing: false,
          start: start,
          end: end,
          startLine: 0,
          endLine: 0,
        ),
      );
      return true;
    }
    cursor
      .._beginTail(raw, nameEnd, null)
      ..readAttributes(_attributes);
    if (cursor.end != raw.length) {
      return false;
    }
    _at = start;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    final String name = known?.tagName ?? _tagNameOf(raw, nameStart, nameEnd);
    _takeStartTag(
      _BuilderTag(
        known?.index ?? names.idOf(name),
        _readAttributes(),
        selfClosing: cursor.selfClosingSlash,
        start: start,
        end: end,
        startLine: 0,
        endLine: 0,
      ),
      name,
    );
    return true;
  }

  /// Feeds [node], a Markdown inline node with [children], as the element
  /// [tagId] cmark-gfm writes for it. While a raw-text element is open its
  /// tags are text, so an element opened in one that closes within [children]
  /// leaves its end tag to act on what is open around the raw-text element.
  void _feedOpenBlockContainer(
    MarkdownInlineNode node, {
    required int tagId,
    required List<HtmlAttribute> attrs,
    required List<MarkdownInlineNode> children,
    required SourceSpan blockSpan,
    required MarkdownOptions options,
    void Function([int count])? onStep,
  }) {
    if (_readsRawText) {
      _feedPartStart(tagId, node.span.startOffset);
    } else {
      _at = node.span.startOffset;
      _atLine = 0;
      _lineFeedsToDrop = 0;
      _flushTableText();
      _startTag(
        _BuilderTag(
          tagId,
          attrs,
          selfClosing: false,
          start: node.span.startOffset,
          end: node.span.endOffset,
          startLine: 0,
          endLine: 0,
          isMarkdownOrigin: true,
          mdOrigin: node,
        ),
      );
    }
    _feedOpenBlockList(
      children,
      blockSpan: blockSpan,
      options: options,
      onStep: onStep,
    );
    if (_readsRawText) {
      _feedPartEnd(tagId, node.span.endOffset);
      return;
    }
    _at = node.span.endOffset;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    _flushTableText();
    _endTag(
      _BuilderTag(
        tagId,
        const <HtmlAttribute>[],
        selfClosing: false,
        start: node.span.endOffset,
        end: node.span.endOffset,
        startLine: 0,
        endLine: 0,
        syntheticEnd: true,
        isMarkdownOrigin: true,
      ),
    );
  }

  /// Takes an inline [node] that holds no nodes of its own for the builder
  /// (a line break, a code span, an image): as one element where HTML5 puts
  /// the tag [node] is written with, or, for a line break written as a line
  /// feed, where it puts that character.
  void _feedOpenBlockAtom(
    MarkdownInlineNode node, {
    required MarkdownOptions options,
  }) {
    if (_removingUnits > 0) {
      return;
    }
    if (_mode == _HtmlInsertionMode.text) {
      final String? text = switch (node) {
        SoftBreakNode() || HardBreakNode() => '\n',
        CodeSpanNode() => node.literal,
        AbbrInlineNode() => node.toPlainText(),
        _ => null,
      };
      if (text != null && text.isNotEmpty) {
        _at = node.span.startOffset;
        _atLine = 0;
        _text(
          text,
          _SpannedHtmlToken.text(
            text,
            startOffset: node.span.startOffset,
            endOffset: node.span.endOffset,
            startLineDelta: 0,
            endLineDelta: 0,
            mdOrigin: TextNode(text, span: node.span),
          ),
        );
      }
      return;
    }
    _at = node.span.startOffset;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    _takeAtom(
      _atomOf(
        node,
        start: node.span.startOffset,
        end: node.span.endOffset,
        startLine: 0,
        endLine: 0,
      ),
      softBreakAsHardBreak: options.softBreakAsHardBreak,
    );
  }

  /// The element that stands for [node] in the tree.
  HtmlElement _atomOf(
    MarkdownInlineNode node, {
    required int start,
    required int end,
    required int startLine,
    required int endLine,
  }) {
    if (node is ImageNode) {
      _elementKinds |= HtmlTree.imageElements;
    }
    return HtmlElement(
      _HtmlTag.span.index,
      const <HtmlAttribute>[],
      literalStart: start,
      literalEnd: end,
      startLineDelta: startLine,
      endLineDelta: endLine,
      startTagEnd: end,
      isMarkdownOrigin: true,
      mdOrigin: node,
      isMdAtom: true,
    );
  }

  /// Puts [atom] where HTML5 puts what its Markdown node is written as: a
  /// tag, or characters for a line break written as a line feed and for a
  /// formula, whose dollars GitHub reads after the HTML.
  void _takeAtom(HtmlElement atom, {required bool softBreakAsHardBreak}) {
    final MarkdownInlineNode node = atom._mdOrigin!;
    final String? tag = node is MathInlineNode
        ? null
        : markdownInlineElementTagOf(
            node,
            softBreakAsHardBreak: softBreakAsHardBreak,
          );
    if (tag == null && _readsTableText()) {
      // All a table reads of a formula is that it is no white space.
      _text(node is SoftBreakNode ? '\n' : r'$', _atomToken(atom, node));
      return;
    }
    _flushTableText();
    if (_mode == _HtmlInsertionMode.inTemplate && tag != null) {
      _setTemplateMode(_HtmlInsertionMode.inBody);
    }
    switch (_mode) {
      case _HtmlInsertionMode.inColumnGroup:
        if (_leaveColumnGroup()) {
          _fosterAtom(atom);
        }
      case _HtmlInsertionMode.inTable ||
          _HtmlInsertionMode.inTableBody ||
          _HtmlInsertionMode.inRow:
        _fosterAtom(atom);
      case _HtmlInsertionMode.inSelect || _HtmlInsertionMode.inSelectInTable:
        _placeAtomInSelect(atom, node);
      default:
        _reconstructFormatting();
        _placeAtom(atom);
    }
  }

  /// The characters [atom], which stands for [node], is read as.
  static _SpannedHtmlToken _atomToken(HtmlElement atom, Object node) =>
      _SpannedHtmlToken.text(
        '',
        startOffset: atom.literalStart,
        endOffset: atom.literalEnd,
        startLineDelta: atom.startLineDelta,
        endLineDelta: atom.endLineDelta,
        mdOrigin: node,
      );

  /// Whether the next character is one of a table's own: read by "in table
  /// text", or by "in column group", which keeps white space.
  bool _readsTableText() => switch (_mode) {
    _HtmlInsertionMode.inTableText || _HtmlInsertionMode.inColumnGroup => true,
    _HtmlInsertionMode.inTable ||
    _HtmlInsertionMode.inTableBody ||
    _HtmlInsertionMode.inRow => _takesTableText(_current),
    _ => false,
  };

  /// Places [atom] as "in table" places what is no part of a table: in front
  /// of the table while the current node is of the table.
  void _fosterAtom(HtmlElement atom) {
    _fosterParenting = true;
    _reconstructFormatting();
    _placeAtom(atom);
    _fosterParenting = false;
  }

  /// Takes [atom], which stands for [node], as "in select" takes it: the tag
  /// is ignored and the characters it holds are inserted.
  void _placeAtomInSelect(HtmlElement atom, MarkdownInlineNode node) {
    final String text;
    switch (node) {
      case CodeSpanNode():
        text = node.literal;
      case AbbrInlineNode() || KbdInlineNode():
        text = node.toPlainText();
      case FootnoteRefNode():
        text = '${node.index}';
      case SoftBreakNode() || HardBreakNode():
        text = '\n';
      case ImageNode() || PictureInlineNode() || InlineBreakNode():
        return;
      default:
        _placeAtom(atom);
        return;
    }
    if (text.isNotEmpty) {
      _insertText(text, _atomToken(atom, TextNode(text, span: node.span)));
    }
  }

  /// Places [atom] at the current insertion place.
  void _placeAtom(HtmlElement atom) {
    _insertionSanitizer?.noteElement(atom);
    _place(atom);
  }

  // The document stream's Markdown block feed: the blocks of one run of
  // the stream, from [beginRun] to [endRun], each as the tags and text
  // cmark-gfm writes for it (its parse form), every field of the builder
  // kept from block to block.

  /// The options of the run [beginRun] placed, or `null` while none is.
  MarkdownOptions? _runOptions;

  /// The parse-form elements of the Markdown containers the run holds open,
  /// outermost first: `null` for one whose start tag opened no element.
  final List<HtmlElement?> _runContainers = <HtmlElement?>[];

  /// How many definition bodies are being fed: their blocks lie inside a leaf
  /// block, so the stream is not at base between them whatever its tags
  /// closed.
  int _openDefinitionBodies = 0;

  /// Places a run of the document stream under [options], with an empty
  /// tree under a `body` context: the builder [feedMarkdownContainerStart],
  /// [feedHtmlBlock], [feedOpenBlock] and [feedClosedBlock] then feed, and
  /// [endRun] (or [discardRun]) gives back.
  ///
  /// A run that starts inside Markdown containers is seeded by feeding
  /// their start tags first, outermost first, each with the count of its
  /// children that come before the run.
  static HtmlTreeBuilder beginRun({
    required MarkdownOptions options,
    required bool controlFree,
  }) {
    final MarkdownGithubSurface surface = options.githubSurface;
    final HtmlTreeBuilder builder = HtmlTreeBuilder._obtain()
      ..reset(
        '',
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: options.gfmTagFilter,
        facts: HtmlBuilderFacts.github,
        budgets: options.effectiveBudgets,
        surface: surface,
        trackLines: false,
        controlFree: controlFree,
      );
    builder
      .._insertionSanitizer = HtmlInsertionSanitizer(
        builder.names,
        tagSet: options.htmlTagSet,
        surface: surface,
        options: options,
        keepsTree: true,
      )
      .._runOptions = options
      .._openBlockEnd = 0
      .._flowSpliced = null;
    return builder;
  }

  /// Ends the run: takes the end of the input, then gives the tree through
  /// the pipeline [resolveHtmlTree] runs (the sanitizer, the second pass
  /// where the tree needs it, root images in paragraphs, GitHub's list
  /// nesting), and gives the builder back.
  ///
  /// No step of the pipeline writes a node of the tree the builder built:
  /// the sanitizer's walk shares each node it leaves as it is and copies
  /// the rest ([HtmlInsertionSanitizer.keepsTree]), the second pass builds
  /// a tree of its own, and the image and list steps copy what they move.
  /// `kept` says the builder repaired nothing ([HtmlTree.repairs]): its
  /// tree only grew at its open elements, so the run's states
  /// ([captureRunState]) describe it whatever the pipeline made of it, and
  /// a later parse that resumes from one and ends its run through the same
  /// pipeline gives the tree a parse from the run's start gives. A repair
  /// (fostering, the adoption agency's furthest-block step, a table closed
  /// by `<table>`) can move nodes a state counted.
  ({HtmlTree tree, bool kept}) endRun() {
    final MarkdownOptions options = _runOptions!;
    final HtmlInsertionSanitizer sanitizer = _insertionSanitizer!;
    final bool endsAtRunBase = isAtRunBase();
    _flushTableText();
    _endOfFile();
    final HtmlTree built = HtmlTree._(root, names, _repairs, _elementKinds);
    _release();
    final ({HtmlTree tree, bool kept}) ended = _finishRunTree(
      built,
      sanitizer,
      options,
    );
    ended.tree._endsAtRunBase = endsAtRunBase;
    return ended;
  }

  /// [built], a run's tree as the builder built it, through the pipeline
  /// [endRun] names. The tree given carries [built]'s repairs and element
  /// kinds with its own, which a run that converges with this one reads as
  /// those of the tree its builder built ([endRunConverged]).
  static ({HtmlTree tree, bool kept}) _finishRunTree(
    HtmlTree built,
    HtmlInsertionSanitizer sanitizer,
    MarkdownOptions options,
  ) {
    final MarkdownGithubSurface surface = options.githubSurface;
    HtmlTree tree = sanitizer.finish(built);
    if (built.repairs != 0 || tree.replayCanChange) {
      tree = sanitizeHtmlTree(
        replayHtmlTree(
          tree,
          facts: HtmlBuilderFacts.github,
          budgets: options.effectiveBudgets,
          surface: surface,
          softBreakAsHardBreak: options.softBreakAsHardBreak,
        ),
        tagSet: options.htmlTagSet,
        surface: surface,
        options: options,
        joinTexts: false,
      );
    }
    tree = wrapRootImagesInParagraphs(tree);
    if (options.listNesting == MarkdownListNesting.github) {
      tree = nestResolvedHtmlLists(
        tree,
        options: options,
        budgets: options.effectiveBudgets,
      );
    }
    final int repairs = tree.repairs | built.repairs;
    final int elementKinds = tree.elementKinds | built.elementKinds;
    final bool kept = built.repairs == 0;
    if (repairs == tree.repairs && elementKinds == tree.elementKinds) {
      return (tree: tree, kept: kept);
    }
    return (
      tree: HtmlTree.derived(
        tree.root,
        tree.names,
        repairs: repairs,
        elementKinds: elementKinds,
        filteredElements: tree.filteredElements,
        replayCanChange: tree.replayCanChange,
      ),
      kept: kept,
    );
  }

  /// How many formatting elements wrap the next leaf at most while
  /// [opensOnlyFormatting] holds: those open and those it reconstructs.
  int get formattingDepth {
    int depth = _stack.length - 1;
    for (final HtmlElement? entry in _formatting) {
      if (entry != null && !entry._open) {
        depth++;
      }
    }
    return depth;
  }

  /// Whether every element open inside the run is one HTML5 formatting
  /// element inside another, the builder has repaired nothing, and nothing
  /// waits in a table, a template or a raw-text element: ending the run
  /// here closes those elements and does nothing else.
  bool get opensOnlyFormatting {
    if (_mode != _HtmlInsertionMode.inBody ||
        _repairs != 0 ||
        _readsRawText ||
        _templateModes.isNotEmpty ||
        _pendingTableText.isNotEmpty) {
      return false;
    }
    for (int i = 1; i < _stack.length; i++) {
      final HtmlElement element = _stack[i];
      if (element is _SkippedRun ||
          element.namespace != HtmlNamespace.html ||
          _htmlTagFactsOf(element.tagId) & _formattingFact == 0) {
        return false;
      }
    }
    return true;
  }

  /// Whether an element that keeps white space, a `code` or a `tt`, is
  /// open: the line feeds the Markdown layer writes around its containers
  /// and between its blocks then stand in the tree as text of their own,
  /// each a paragraph with the wrappers of every open element, where they
  /// otherwise take nothing. Where [opensOnlyFormatting] holds between two
  /// blocks, the line feed after the first has reconstructed every
  /// formatting element, so none waits outside the open ones.
  bool get keepsWhiteSpace {
    bool keeps(HtmlElement element) =>
        element.namespace == HtmlNamespace.html &&
        (element.tagId == _HtmlTag.code.index ||
            element.tagId == _HtmlTag.tt.index);
    assert(
      !opensOnlyFormatting ||
          _formatting.every(
            (HtmlElement? entry) =>
                entry == null || entry._open || !keeps(entry),
          ),
      'no element that keeps white space waits to be reconstructed',
    );
    for (int i = 1; i < _stack.length; i++) {
      if (keeps(_stack[i])) {
        return true;
      }
    }
    return false;
  }

  /// Gives the builder back with no tree: a run whose one block mapped back
  /// to its own node.
  void discardRun() {
    _release();
  }

  // The run's state at a block boundary of the Markdown layer, and a run
  // resumed from it: what incremental parsing reads to refold a run from
  // the boundary before an edit rather than from the run's start.

  /// The state of the running run at the block boundary the walk stands
  /// on, every field of the builder that a later feed reads, or `null` when
  /// the run cannot resume there: the tokenizer reads a raw-text element, a
  /// `form` or a selected `option` is recorded, a table holds a foster
  /// list, an open element is not the last child of an open parent, a
  /// skipped entry writes markers outside an open element, or a Markdown
  /// formatting element waits to be reconstructed.
  ///
  /// The state holds the open elements as references with how many
  /// children each held and the text its last child held, since a run's
  /// tree only grows at its open elements: a closed subtree never changes
  /// again, so the elements' children up to those counts stay as they were
  /// when the state was taken.
  HtmlRunBuilderState? captureRunState() {
    if (_readsRawText ||
        _form != null ||
        _selectedOptions.isNotEmpty ||
        _selectedContents.isNotEmpty ||
        _fosterParenting ||
        _rawTextSkipped != null) {
      return null;
    }
    final List<HtmlElement> stack = _stack;
    final Set<HtmlElement> below = Set<HtmlElement>.identity();
    final List<_OpenEntryState> entries = <_OpenEntryState>[];
    for (int i = 0; i < stack.length; i++) {
      final HtmlElement element = stack[i];
      if (element is _SkippedRun) {
        final ({HtmlElement? before, HtmlElement parent})? place =
            element.place;
        if (place != null &&
            (place.before != null || !below.contains(place.parent))) {
          return null;
        }
        entries.add(
          _OpenEntryState(
            element,
            attrs: element.attrs,
            childCount: 0,
            literalEnd: element.literalEnd,
            skippedCount: element.count,
            skippedParent: place?.parent,
          ),
        );
        continue;
      }
      below.add(element);
      if (element._fostered != null && element._fostered!.isNotEmpty) {
        return null;
      }
      if (i > 0) {
        final HtmlElement? parent = element._parent;
        if (parent == null ||
            !parent._open ||
            parent.children.isEmpty ||
            !identical(parent.children.last, element)) {
          return null;
        }
      }
      element._spine = true;
      final List<HtmlNode> children = element.children;
      final HtmlNode? last = children.isEmpty ? null : children.last;
      HtmlText? text;
      int textOrigins = 0;
      if (last is HtmlText) {
        text = last;
        final Object? origin = last._mdOrigin;
        textOrigins = origin == null
            ? 0
            : origin is List<TextNode>
            ? origin.length
            : -1;
      }
      entries.add(
        _OpenEntryState(
          element,
          attrs: element.attrs,
          childCount: children.length,
          literalEnd: element.literalEnd,
          text: text,
          textLength: text?.text.length ?? 0,
          textEnd: text?.literalEnd ?? 0,
          textOrigins: textOrigins,
        ),
      );
    }
    final List<HtmlElement?> formatting = <HtmlElement?>[];
    final List<List<HtmlAttribute>?> formattingAttrs = <List<HtmlAttribute>?>[];
    final List<bool> formattingOpen = <bool>[];
    for (final HtmlElement? entry in _formatting) {
      if (entry != null && !entry._open) {
        if (entry._isMarkdownOrigin && entry._mdOrigin != null) {
          // Its reconstruction takes it out of the tree it sits in.
          return null;
        }
      }
      formatting.add(entry);
      formattingAttrs.add(entry?.attrs);
      formattingOpen.add(entry?._open ?? false);
    }
    final List<HtmlElement?> containers = List<HtmlElement?>.of(_runContainers);
    return HtmlRunBuilderState._(
      entries: entries,
      formatting: formatting,
      formattingAttrs: formattingAttrs,
      formattingOpen: formattingOpen,
      containers: containers,
      mode: _mode,
      originalMode: _originalMode,
      templateModes: List<_HtmlInsertionMode>.of(_templateModes),
      pendingTableText: List<(String, _HtmlToken)>.of(_pendingTableText),
      names: names,
      nextSeq: _nextSeq,
      htmlBlockDepth: _htmlBlockDepth,
      htmlInlineDepth: _htmlInlineDepth,
      skippedBlockUnits: _skippedBlockUnits,
      removingUnits: _removingUnits,
      realPops: _realPops,
      repairs: _repairs,
      elementKinds: _elementKinds,
      lineFeedsToDrop: _lineFeedsToDrop,
      at: _at,
      openBlockEnd: _openBlockEnd,
      framesetOk: _framesetOk,
      sawAbbrElement: _sawAbbrElement,
      sawImgWithoutSrc: _sawImgWithoutSrc,
      // The next check for the base reads every element open here but the
      // containers', once it closes ([isAtRunBase]).
      pendingInline: _holdsPendingInline(
        _runContainers.isEmpty
            ? _stack.first
            : _runContainers.last ?? _stack.first,
        atRoot: _runContainers.isEmpty,
      ),
      offsetDelta: 0,
      lineDelta: 0,
    );
  }

  /// Places a run of the document stream under [options] in [state], a
  /// state [captureRunState] took, as [beginRun] places one at its start:
  /// the feeds that follow build what they would have built had the run
  /// gone on from where [state] was taken.
  ///
  /// The open elements are copies, each holding the children its element
  /// held then (a last text copied at the length it had), so the tree the
  /// state was taken from is never written. When [state]'s offset delta
  /// moves them, the closed children are copied moved too
  /// ([_shiftedSubtreeCopy]), so every node of the run's tree is at the
  /// offsets of the source it is folded from. Answers `null` when [state]
  /// cannot be placed moved: a moved open element records a Markdown block
  /// or inline node.
  static HtmlTreeBuilder? resumeRun(
    HtmlRunBuilderState state, {
    required MarkdownOptions options,
    required bool controlFree,
  }) {
    final int d = state.offsetDelta;
    final int ld = state.lineDelta;
    if (d != 0 || ld != 0) {
      for (final _OpenEntryState entry in state._entries) {
        final HtmlElement element = entry.element;
        if (element._isMarkdownOrigin || element._mdOrigin != null) {
          return null;
        }
        final HtmlText? text = entry.text;
        if (text != null && text._mdOrigin != null) {
          return null;
        }
      }
      for (final HtmlElement? entry in state._formatting) {
        if (entry != null &&
            (entry._isMarkdownOrigin || entry._mdOrigin != null)) {
          return null;
        }
      }
    }
    final HtmlTreeBuilder builder = beginRun(
      options: options,
      controlFree: controlFree,
    );
    builder.names = state._names;
    builder._clearOpenElements();
    final Map<HtmlElement, HtmlElement> copies =
        Map<HtmlElement, HtmlElement>.identity();
    final Map<HtmlText, HtmlText> textCopies =
        Map<HtmlText, HtmlText>.identity();
    final List<_OpenEntryState> entries = state._entries;
    final List<HtmlElement> made = <HtmlElement>[];
    for (final _OpenEntryState entry in entries) {
      final HtmlElement element = entry.element;
      final HtmlElement copy;
      if (element is _SkippedRun) {
        // The element the run's content goes into is open below it, so its
        // copy is made.
        final HtmlElement? parent = entry.skippedParent;
        copy =
            _SkippedRun(
                element.tagId,
                entry.attrs,
                namespace: element.namespace,
                block: element.block,
                removing: element.removing,
                discarded: element.discarded,
              )
              ..count = entry.skippedCount
              ..place = parent == null
                  ? null
                  : (before: null, parent: copies[parent]!);
      } else {
        copy = HtmlElement(
          element.tagId,
          entry.attrs,
          namespace: element.namespace,
          literalStart: element.literalStart + d,
          literalEnd: entry.literalEnd + d,
          startLineDelta: element.startLineDelta,
          endLineDelta: element.endLineDelta,
          startTagEnd: element._startTagEnd + d,
          isMarkdownOrigin: element._isMarkdownOrigin,
          mdOrigin: element._mdOrigin,
          isMdAtom: element._isMdAtom,
        );
      }
      copy
        .._seq = element._seq
        .._open = true;
      final _MarkdownBlockMark? mark = element._blockMark;
      if (mark != null) {
        copy._blockMark = mark;
      }
      (copy._flowFacts ??= _ElementFlow()).origin = htmlElementOrigin(element);
      copies[element] = copy;
      element._resumeCopy = copy;
      made.add(copy);
    }
    try {
      for (int i = 0; i < entries.length; i++) {
        final _OpenEntryState entry = entries[i];
        final HtmlElement element = entry.element;
        if (element is _SkippedRun) {
          continue;
        }
        final HtmlElement copy = element._resumeCopy!;
        final List<HtmlNode> children = element.children;
        final int count = entry.childCount;
        if (d == 0 && ld == 0) {
          // The children before the last are the element's own; the last,
          // an open element or the text a later feed appends to, is a copy.
          final HtmlNode? last = count == 0 ? null : children[count - 1];
          final bool lastCopied =
              entry.text != null ||
              (last is HtmlElement && last._resumeCopy != null);
          copy._flowSplice = _FlowSplice(
            prefixFrom: element,
            prefixLength: lastCopied ? count - 1 : count,
          );
          (builder._flowSpliced ??= <HtmlElement>[]).add(copy);
        }
        if (count == 0) {
          continue;
        }
        // The copy's children are made at once, with room for those the run
        // goes on to add, so adding them copies the list no second time.
        final List<HtmlNode> into = copy._children = List<HtmlNode>.filled(
          count + _resumedChildRoom,
          children[0],
          growable: true,
        )..length = count;
        for (int c = 0; c < count; c++) {
          HtmlNode child = children[c];
          // An open element's copy, read from the element itself.
          final HtmlElement? open = child is HtmlElement
              ? child._resumeCopy
              : null;
          if (open != null) {
            into[c] = open;
            open._parent = copy;
            continue;
          }
          if (c == count - 1 && entry.text != null) {
            // The text a later feed appends to is the builder's own copy.
            final HtmlText text = _textCopyAt(entry, d);
            textCopies[entry.text!] = text;
            child = text;
          } else if (d != 0 || ld != 0) {
            child = _shiftedSubtreeCopy(child, d, ld);
          }
          into[c] = child;
          child._parent = copy;
          child._fosteredBefore = null;
        }
      }
    } finally {
      for (final _OpenEntryState entry in entries) {
        entry.element._resumeCopy = null;
      }
    }
    final HtmlElement root = made.first;
    builder.root = root;
    // The closed nodes the run shares with the tree [state] was taken from
    // went through that tree's walk, which wrote none of them, or through
    // none: the run's tree is walked, each shared subtree through the
    // record its last walk left.
    builder._insertionSanitizer!.noteSharedTree();
    for (final HtmlElement copy in made) {
      builder._stack.add(copy);
      if (copy is _SkippedRun) {
        builder._indexSkipped(copy, open: true);
      } else {
        builder._openReal.add(copy);
        builder._countOpen(copy, 1);
      }
    }
    builder
      .._nextSeq = state._nextSeq
      .._htmlBlockDepth = state._htmlBlockDepth
      .._htmlInlineDepth = state._htmlInlineDepth
      .._skippedBlockUnits = state._skippedBlockUnits
      .._removingUnits = state._removingUnits
      .._realPops = state._realPops
      .._repairs = state._repairs
      .._elementKinds = state._elementKinds
      .._lineFeedsToDrop = state._lineFeedsToDrop
      .._at = state._at + d
      .._openBlockEnd = state._openBlockEnd < 0 ? -1 : state._openBlockEnd + d
      .._framesetOk = state._framesetOk
      .._sawAbbrElement = state._sawAbbrElement
      .._sawImgWithoutSrc = state._sawImgWithoutSrc
      .._mode = state._mode
      .._originalMode = state._originalMode;
    builder._templateModes.addAll(state._templateModes);
    for (final (String text, _HtmlToken token) in state._pendingTableText) {
      builder._pendingTableText.add((
        text,
        d == 0 && ld == 0 ? token : _shiftedTextToken(token, d),
      ));
    }
    for (int i = 0; i < state._formatting.length; i++) {
      final HtmlElement? entry = state._formatting[i];
      if (entry == null) {
        builder._formatting.add(null);
        continue;
      }
      final HtmlElement? open = state._formattingOpen[i] ? copies[entry] : null;
      if (open != null) {
        builder._formatting.add(open);
        continue;
      }
      // An entry off the stack is read for its tag, attributes and place,
      // and copied when reconstructed: a detached copy stands for it.
      final HtmlElement detached =
          HtmlElement(
              entry.tagId,
              state._formattingAttrs[i]!,
              namespace: entry.namespace,
              literalStart: entry.literalStart + d,
              literalEnd: entry.literalEnd + d,
              startLineDelta: entry.startLineDelta,
              endLineDelta: entry.endLineDelta,
              startTagEnd: entry._startTagEnd + d,
              isMarkdownOrigin: entry._isMarkdownOrigin,
              mdOrigin: entry._mdOrigin,
              isMdAtom: entry._isMdAtom,
            )
            .._seq = entry._seq
            .._open = false;
      (detached._flowFacts ??= _ElementFlow()).origin = htmlElementOrigin(
        entry,
      );
      builder._formatting.add(detached);
    }
    for (final HtmlElement? container in state._containers) {
      builder._runContainers.add(
        container == null ? null : (copies[container] ?? container),
      );
    }
    if (d == 0 && ld == 0) {
      builder._resumedFrom = (elements: copies, texts: textCopies);
    }
    return builder;
  }

  /// For a run [resumeRun] placed with no offset delta, the copy it made of
  /// each element open in its state, and of each element's last text: the
  /// other nodes before the boundary are the state's own, shared.
  ({Map<HtmlElement, HtmlElement> elements, Map<HtmlText, HtmlText> texts})?
  _resumedFrom;

  /// The elements of the running run that hold a [_FlowSplice] plan.
  List<HtmlElement>? _flowSpliced;

  /// The elements of the run that ended last that hold a [_FlowSplice]
  /// plan for the conversion of its tree, which the caller lets go of once
  /// it has converted the tree ([releaseFlowSplices]).
  List<HtmlElement> takeFlowSplices() {
    final List<HtmlElement> taken = _flowSpliced ?? const <HtmlElement>[];
    _flowSpliced = null;
    return taken;
  }

  /// The copies this run made of the elements open in the state
  /// [resumeRun] placed it in, and of their last texts, which hold what
  /// they read past the run's end; `null` for a run [resumeRun] did not
  /// place with no offset delta.
  HtmlResumedCopies? resumedCopies() {
    final ({
      Map<HtmlElement, HtmlElement> elements,
      Map<HtmlText, HtmlText> texts,
    })?
    from = _resumedFrom;
    return from == null ? null : HtmlResumedCopies._(from.elements, from.texts);
  }

  /// [state], a state a run took at a boundary before the one each run of
  /// [chain] resumed from in turn (the earliest first), as the last of them
  /// holds it: each element open then that is still open is the copy the
  /// runs made of it, its last text too when it is the text the copy
  /// holds; every other node is shared. One state is made for the whole
  /// chain. `null` when [state] was moved by an offset delta, whose copies
  /// no run follows.
  static HtmlRunBuilderState? stateThroughCopies(
    List<HtmlResumedCopies> chain,
    HtmlRunBuilderState state,
  ) {
    if (state.offsetDelta != 0 || state.lineDelta != 0) {
      return null;
    }
    HtmlElement element(HtmlElement element) {
      HtmlElement at = element;
      for (final HtmlResumedCopies copies in chain) {
        at = copies._elements[at] ?? at;
      }
      return at;
    }

    HtmlText text(HtmlText text) {
      HtmlText at = text;
      for (final HtmlResumedCopies copies in chain) {
        at = copies._texts[at] ?? at;
      }
      return at;
    }

    return state._copy(
      entries: <_OpenEntryState>[
        for (final _OpenEntryState entry in state._entries)
          _OpenEntryState(
            element(entry.element),
            attrs: entry.attrs,
            childCount: entry.childCount,
            literalEnd: entry.literalEnd,
            skippedCount: entry.skippedCount,
            skippedParent: entry.skippedParent == null
                ? null
                : element(entry.skippedParent!),
            text: entry.text == null ? null : text(entry.text!),
            textLength: entry.textLength,
            textEnd: entry.textEnd,
            textOrigins: entry.textOrigins,
          ),
      ],
      formatting: <HtmlElement?>[
        for (int i = 0; i < state._formatting.length; i++)
          state._formatting[i] == null
              ? null
              : state._formattingOpen[i]
              ? element(state._formatting[i]!)
              : state._formatting[i],
      ],
      containers: <HtmlElement?>[
        for (final HtmlElement? container in state._containers)
          container == null ? null : element(container),
      ],
      offsetDelta: 0,
      lineDelta: 0,
    );
  }

  /// A copy of the last text child [entry] records, at the length it had
  /// then, moved by [d].
  static HtmlText _textCopyAt(_OpenEntryState entry, int d) {
    final HtmlText text = entry.text!;
    final Object? origin = text._mdOrigin;
    final Object? originAt = switch (entry.textOrigins) {
      0 => null,
      -1 => origin is List<TextNode> ? origin.first : origin,
      final int count => List<TextNode>.of(
        (origin! as List<TextNode>).take(count),
      ),
    };
    return HtmlText(
      text.text.substring(0, entry.textLength),
      literalStart: text.literalStart + d,
      literalEnd: entry.textEnd + d,
      startLineDelta: text.startLineDelta,
      endLineDelta: text.endLineDelta,
      mdOrigin: originAt,
    );
  }

  /// How many children a resumed run's copy of an open element takes before
  /// its list grows: more than the blocks an edit usually writes.
  static const int _resumedChildRoom = 16;

  /// [token], a pending table character token, moved by [d].
  static _HtmlToken _shiftedTextToken(_HtmlToken token, int d) =>
      _SpannedHtmlToken.text(
        token.rawText,
        startOffset: token.startOffset + d,
        endOffset: token.endOffset + d,
        startLineDelta: token.startLineDelta,
        endLineDelta: token.endLineDelta,
        mdOrigin: token.mdOrigin,
      );

  /// Ends a run resumed with [resumeRun] whose state equals [converged], the
  /// state the previous parse's run was in at the boundary the walk stands
  /// on, with what that run built after the boundary: each open element
  /// takes the children its counterpart in [converged] gained after it
  /// (copies moved by [offsetDelta] and [lineDelta] past [converged]'s own
  /// delta, when those move them: [_shiftedSubtreeCopy]), its last text the
  /// text that counterpart's gained, and its counterpart's end. The
  /// previous run's tree is not written.
  ///
  /// [boundaryOffset] is where the boundary is in the previous document's
  /// source: what the previous run built after it lies at or past it, but
  /// for an element's end, which can be its last content's before it.
  ///
  /// [movedLayer] names the Markdown blocks after the boundary in both
  /// documents, moved by [offsetDelta] and [lineDelta] between them, which
  /// the conversion takes in place of moving the previous run's.
  ///
  /// [previousTree] is the tree the previous run ended with ([endRun]),
  /// whose repairs and element kinds include those of the tree its builder
  /// built. Answers the tree through the pipeline [endRun] names, whether
  /// the run's states describe it ([endRun]'s `kept`; the caller refolds
  /// the run from its start when they do not), and how the boundary's
  /// elements went into it ([HtmlRunConvergence]).
  ({HtmlTree tree, bool kept, HtmlRunConvergence convergence}) endRunConverged(
    HtmlRunBuilderState converged,
    HtmlTree previousTree, {
    required int offsetDelta,
    required int lineDelta,
    required int boundaryOffset,
    required HtmlMovedLayer movedLayer,
  }) {
    final MarkdownOptions options = _runOptions!;
    final HtmlInsertionSanitizer sanitizer = _insertionSanitizer!;
    final List<_OpenEntryState> old = converged._entries;
    // The boundary in the offsets of the previous run's tree.
    final int boundary = boundaryOffset - converged.offsetDelta;
    assert(old.length == _stack.length, 'converged states hold one stack');
    final int d = offsetDelta + converged.offsetDelta;
    final int ld = lineDelta + converged.lineDelta;
    // The previous run's sanitizer walk left its tree as it is when the tree
    // it gave keeps the builder's root: no element of it was copied.
    final HtmlInsertionSanitizer? clean =
        old.isNotEmpty && identical(previousTree.root, old.first.element)
        ? sanitizer
        : null;
    final Map<HtmlElement, _ConvergedEntry> into =
        Map<HtmlElement, _ConvergedEntry>.identity();
    for (int i = 0; i < old.length; i++) {
      final _OpenEntryState entry = old[i];
      final HtmlElement element = entry.element;
      final HtmlElement target = _stack[i];
      if (element is _SkippedRun) {
        into[element] = _ConvergedEntry(
          into: target,
          childOffset: 0,
          literalEnd: entry.literalEnd,
          intoLiteralEnd: target.literalEnd,
        );
        continue;
      }
      final int ownCount = target.children.length;
      final int intoLiteralEnd = target.literalEnd;
      final HtmlText? text = entry.text;
      HtmlText? intoText;
      int textOffset = 0;
      int intoTextEnd = 0;
      bool textHasOrigins = false;
      if (text != null) {
        final HtmlText own = target.children.last as HtmlText;
        intoText = own;
        textOffset = own.text.length - entry.textLength;
        intoTextEnd = own.literalEnd;
        textHasOrigins = own._mdOrigin != null || text._mdOrigin != null;
        final String all = text.text;
        if (all.length > entry.textLength) {
          // The run's own last text, which no other tree holds, goes on with
          // the text the previous run's gained, as "insert a character"
          // appended it; the states the walk took hold it.
          _appendTextOrigin(own, _gainedOrigins(text._mdOrigin, entry, d, ld));
          own._append(all.substring(entry.textLength));
          own._footnoteFlags |= text._footnoteFlags;
          own.literalEnd = text.literalEnd >= boundary
              ? text.literalEnd + d
              : text.literalEnd;
        }
      }
      target._footnoteFlags |= element._footnoteFlags & _closedInFootnoteBit;
      into[element] = _ConvergedEntry(
        into: target,
        childOffset: ownCount - entry.childCount,
        literalEnd: entry.literalEnd,
        intoLiteralEnd: intoLiteralEnd,
        fromText: text,
        intoText: intoText,
        textOffset: textOffset,
        fromTextEnd: entry.textEnd,
        intoTextEnd: intoTextEnd,
        textHasOrigins: textHasOrigins,
        gainedFrom: entry.childCount,
        movesGained: d != 0 || ld != 0,
      );
      _FlowSplice? splice = target._flowSplice;
      if (splice == null) {
        splice = target._flowSplice = _FlowSplice();
        (_flowSpliced ??= <HtmlElement>[]).add(target);
      }
      splice
        ..suffixFrom = element
        ..suffixOld = entry.childCount
        ..suffixNew = ownCount
        ..offsetDelta = d
        ..lineDelta = ld
        ..movedLayer = converged.offsetDelta == 0 && converged.lineDelta == 0
            ? movedLayer
            : null;
      // The children gained after the boundary are taken when a reader
      // first asks for them ([HtmlElement._tailFrom]).
      final int gainedCount = element._childCount - entry.childCount;
      if (gainedCount > 0) {
        target._tailCount = gainedCount;
        final HtmlElement? further = element._tailFrom;
        final int own = element._children.length;
        if (further != null && entry.childCount >= own) {
          // They are children [element] itself has not taken: taken from
          // where its own come from, the moves added.
          target
            .._tailFrom = further
            .._pendingChildren = true
            .._tailStart = element._tailStart + entry.childCount - own
            .._tailBy = element._tailBy + d
            .._tailLines = element._tailLines + ld
            .._tailClean = clean ?? element._tailClean
            .._tailDepth = element._tailDepth;
        } else {
          if (further != null &&
              element._tailDepth >= HtmlElement._maxTailDepth) {
            // A chain of elements each taking the children of the one
            // before stays short: the earliest takes its own.
            element.children;
          }
          target
            .._tailFrom = element
            .._pendingChildren = true
            .._tailStart = entry.childCount
            .._tailBy = d
            .._tailLines = ld
            .._tailClean = clean
            .._tailDepth = element._tailFrom == null
                ? 1
                : element._tailDepth + 1;
        }
      }
      if (element.endLineDelta > target.endLineDelta) {
        target.endLineDelta = element.endLineDelta;
      }
    }
    // Each element closes as its counterpart did, the innermost first: at
    // its end tag, which came after the boundary, or where its content
    // ends, its last child as this run holds it, as a pop without an end
    // tag ends it.
    for (int i = old.length - 1; i >= 0; i--) {
      final HtmlElement element = old[i].element;
      final HtmlElement target = _stack[i];
      if (element is _SkippedRun) {
        continue;
      }
      if (element._endTagStart >= 0) {
        target._endTagStart = element._endTagStart + d;
        target.literalEnd = element.literalEnd + d;
        continue;
      }
      if (element.literalEnd >= boundary) {
        if (element.literalEnd + d > target.literalEnd) {
          target.literalEnd = element.literalEnd + d;
        }
      } else if (target._childCount > 0 &&
          target._childAt(target._childCount - 1).literalEnd >
              target.literalEnd) {
        // It ended where its content before the boundary did, which this
        // run holds as it is here.
        target.literalEnd = target._childAt(target._childCount - 1).literalEnd;
      }
    }
    final Map<HtmlElement, HtmlElement> formatting =
        Map<HtmlElement, HtmlElement>.identity();
    for (int i = 0; i < converged._formatting.length; i++) {
      final HtmlElement? from = converged._formatting[i];
      final HtmlElement? to = i < _formatting.length ? _formatting[i] : null;
      if (from != null && to != null) {
        formatting[from] = to;
      }
    }
    // Every open element closes as the previous run's did.
    for (final HtmlElement entry in _stack) {
      entry._open = false;
    }
    final HtmlTree built = HtmlTree._(
      root,
      names,
      _repairs | previousTree.repairs,
      _elementKinds | previousTree.elementKinds,
    );
    _release();
    final ({HtmlTree tree, bool kept}) finished = _finishRunTree(
      built,
      sanitizer,
      options,
    );
    return (
      tree: finished.tree,
      kept: finished.kept,
      convergence: HtmlRunConvergence._(
        into,
        formatting,
        boundary,
        d,
        converged.offsetDelta,
        converged.lineDelta,
      ),
    );
  }

  /// The origins [entry]'s last text gained after the boundary from
  /// [previous], shifted by [offsetDelta] and [lineDelta].
  static Object? _gainedOrigins(
    Object? previous,
    _OpenEntryState entry,
    int offsetDelta,
    int lineDelta,
  ) {
    final bool shifts = offsetDelta != 0 || lineDelta != 0;
    switch (previous) {
      case null:
        return null;
      case final List<TextNode> list:
        final int start = entry.textOrigins < 0 ? 1 : entry.textOrigins;
        if (start >= list.length) {
          return null;
        }
        if (!shifts) {
          return list.sublist(start);
        }
        return <TextNode>[
          for (int i = start; i < list.length; i++)
            list[i].shiftSpan(offsetDelta, lineDelta),
        ];
      case final Object single:
        if (entry.textOrigins != 0) {
          return null;
        }
        final TextNode node = single as TextNode;
        return shifts ? node.shiftSpan(offsetDelta, lineDelta) : node;
    }
  }

  /// Whether the tokenizer reads the text of a raw-text element, where the
  /// parse form is characters until that element's end tag.
  bool get _readsRawText => _tokenizer.state != HtmlTokenizerState.data;

  /// Whether the closed Markdown block the run meets next may be fed as one
  /// element token, processed as its outer start tag and then its outer end
  /// tag:
  ///
  /// 1. the insertion mode is "in body", "in cell" or "in caption", and the
  ///    tokenizer reads no raw-text element;
  /// 2. no SVG or MathML element is open;
  /// 3. no entry of the list of active formatting elements after its last
  ///    marker is an `a`, and every such entry is on the stack of open
  ///    elements, so text inside the block would reconstruct nothing;
  /// 4. no such entry is an element Markdown inline content writes that
  ///    HTML5 counts as a formatting element (`em`, `strong` and `code`):
  ///    Noah's Ark compares the entries after the last marker, so the
  ///    block's own entries would evict one of them.
  ///
  /// This getter reads conditions 1, 2, 4 and the `a` half of 3. The
  /// on-the-stack half of condition 3 is read once, after the block's outer
  /// start tag is taken ([_feedAtomicBlock]), since that tag's own steps
  /// can pop formatting elements: an entry off the stack before the tag is
  /// still off it after.
  ///
  /// Under these the block's content is processed the same whatever is
  /// open outside its element. Each check reads a count or the entries
  /// after the last marker, so the answer costs at most the length of that
  /// part of the list.
  bool get canFeedAtomically {
    final _HtmlInsertionMode mode = _mode;
    if ((mode != _HtmlInsertionMode.inBody &&
            mode != _HtmlInsertionMode.inCell &&
            mode != _HtmlInsertionMode.inCaption) ||
        _readsRawText) {
      return false;
    }
    if (_openForeignCount != 0) {
      return false;
    }
    final List<HtmlElement?> list = _formatting;
    for (int i = list.length - 1; i >= 0; i--) {
      final HtmlElement? entry = list[i];
      if (entry == null) {
        break;
      }
      if (_isHtml(entry, _HtmlTag.a)) {
        return false;
      }
      if (entry.namespace == HtmlNamespace.html &&
          entry.tagId < _markdownFormattingTagIds.length &&
          _markdownFormattingTagIds[entry.tagId]) {
        return false;
      }
    }
    return true;
  }

  /// Whether the stream is at base: the open elements are exactly the
  /// parse-form elements of the Markdown containers the run holds open, no
  /// active formatting entry is open or waits to be reconstructed, nothing
  /// is pending in a table, a template or a raw-text element, no anonymous
  /// inline content waits for a block to end it, and no definition body is
  /// being fed.
  bool isAtRunBase() {
    if (_openDefinitionBodies != 0 ||
        _mode != _HtmlInsertionMode.inBody ||
        _formatting.isNotEmpty ||
        _templateModes.isNotEmpty ||
        _pendingTableText.isNotEmpty ||
        _readsRawText) {
      return false;
    }
    final List<HtmlElement?> containers = _runContainers;
    if (_stack.length != containers.length + 1) {
      return false;
    }
    for (int i = 0; i < containers.length; i++) {
      if (!identical(_stack[i + 1], containers[i])) {
        return false;
      }
    }
    return !_holdsPendingInline(_current, atRoot: containers.isEmpty);
  }

  /// Whether [parent] ends with anonymous inline content a block has not
  /// ended yet: text that is not white space, or an inline element that
  /// draws something, after the last block among its children. White
  /// space, and inline elements that hold only white space (a reconstructed
  /// `<i>\n</i>`), keep nothing pending. When [parent] is the tree's root
  /// ([atRoot]), an image child is passed over as white space is: the last
  /// step of the pipeline gives each image left at the root a paragraph of
  /// its own ([wrapRootImagesInParagraphs]), so no later block joins it.
  static bool _holdsPendingInline(HtmlElement parent, {required bool atRoot}) {
    final List<HtmlNode> children = parent.children;
    for (int i = children.length - 1; i >= 0; i--) {
      final HtmlNode node = children[i];
      switch (node) {
        case HtmlText():
          if (!_isAllHtmlWhitespace(node.text)) {
            return true;
          }
        case _HtmlSkippedTag():
          if (_htmlTagFactsOf(node.tagId) & _phrasingFact == 0) {
            return false;
          }
        case HtmlElement() when atRoot && isHtmlImage(node):
          continue;
        case HtmlElement():
          final _MarkdownBlockMark? mark = node._isMarkdownOrigin
              ? node._blockMark
              : null;
          if (mark != null) {
            if (mark.firstFragment) {
              continue;
            }
            return false;
          }
          if (node.namespace == HtmlNamespace.html &&
              _htmlTagFactsOf(node.tagId) & _phrasingFact == 0) {
            return false;
          }
          if (_drawsInline(node)) {
            return true;
          }
      }
    }
    return false;
  }

  /// Whether the inline element [element] draws something: SVG or MathML
  /// content, a Markdown inline leaf, a void element such as `img` or
  /// `br`, or a descendant that does or that holds text other than white
  /// space.
  static bool _drawsInline(HtmlElement element) {
    if (element.namespace != HtmlNamespace.html || element._isMdAtom) {
      return true;
    }
    if (element.children.isEmpty) {
      return _htmlTagFactsOf(element.tagId) & _voidFact != 0;
    }
    // An open element is asked again at each boundary of its run, and gains
    // children at its end: those before the last one read draw nothing still.
    // The last can have gained content, and a child put in before it, or the
    // children taken away, leave another node in its place.
    final List<HtmlNode> children = element.children;
    final _ElementFlow? flow = element._flowFacts;
    final int read = flow?.drawnRead ?? 0;
    int i =
        read > 0 &&
            read <= children.length &&
            identical(children[read - 1], flow!.drawnLast)
        ? read - 1
        : 0;
    bool draws = false;
    for (; !draws && i < children.length; i++) {
      assert(() {
        _inlineDrawChecks.current?.count++;
        return true;
      }());
      final HtmlNode child = children[i];
      draws = switch (child) {
        HtmlText() => !_isAllHtmlWhitespace(child.text),
        HtmlElement() => _drawsInline(child),
        _ => false,
      };
    }
    if (flow != null && i > 0) {
      flow
        ..drawnRead = i
        ..drawnLast = children[i - 1];
    }
    return draws;
  }

  /// The tag id of the element cmark-gfm writes around [block]
  /// ([markdownBlockElementTagOf]), or `null` for a block it writes bare.
  ///
  /// The element takes its own name whatever the run's tag set drops, since
  /// an end tag closes an element by its name (a raw `</div>` inside a
  /// footnote definition leaves the `section` around it open), and the
  /// sanitizer keeps every element a Markdown block opened
  /// ([isMarkdownOriginHtmlElement]).
  int? _markdownTagIdOf(
    MarkdownBlockNode block, {
    bool tightItemParagraph = false,
  }) {
    final String? tag = markdownBlockElementTagOf(
      block,
      tightItemParagraph: tightItemParagraph,
    );
    if (tag == null) {
      return null;
    }
    return _knownHtmlTagAt(tag, 0, tag.length)!.index;
  }

  /// Feeds the start tag [tagId] of a Markdown block at [at], recording
  /// [mark] on the element it opens, and answers that element, or `null`
  /// when the tag opened none.
  HtmlElement? _feedMarkdownStartTag(
    int tagId,
    int at, {
    _MarkdownBlockMark? mark,
    int end = -1,
    List<HtmlAttribute> attrs = const <HtmlAttribute>[],
  }) {
    _at = at;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    _flushTableText();
    _lastInserted = null;
    _startTag(
      _BuilderTag(
        tagId,
        attrs,
        selfClosing: false,
        start: at,
        end: end < 0 ? at : end,
        startLine: 0,
        endLine: 0,
        isMarkdownOrigin: true,
        mdMark: mark,
      ),
    );
    _lineFeedsToDrop = 0;
    final HtmlElement? inserted = _lastInserted;
    if (inserted != null &&
        inserted.tagId == tagId &&
        inserted._isMarkdownOrigin) {
      return inserted;
    }
    if (mark != null && blockContainsHeading(mark.block)) {
      _elementKinds |= HtmlTree.droppedHeadings;
    }
    return null;
  }

  /// Feeds the end tag [tagId] of a Markdown block at [at].
  void _feedMarkdownEndTag(int tagId, int at) {
    _at = at;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    _flushTableText();
    _endTag(
      _BuilderTag(
        tagId,
        const <HtmlAttribute>[],
        selfClosing: false,
        start: at,
        end: at,
        startLine: 0,
        endLine: 0,
        syntheticEnd: true,
        isMarkdownOrigin: true,
      ),
    );
  }

  /// Feeds [text], the text of a Markdown block spanning [span], as one
  /// character token.
  void _feedMarkdownText(String text, SourceSpan span) {
    if (text.isEmpty) {
      return;
    }
    _at = span.startOffset;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    _text(
      text,
      _SpannedHtmlToken.text(
        text,
        startOffset: span.startOffset,
        endOffset: span.endOffset,
        startLineDelta: 0,
        endLineDelta: 0,
        mdOrigin: TextNode(text, span: span),
      ),
    );
  }

  /// Feeds the line feed after the last leaf block fed, which ends at [at]
  /// and was fed without it.
  void feedLineFeedAfter(int at) => _feedNewline(at);

  /// Feeds the line feed cmark-gfm writes after a block, at [at].
  void _feedNewline(int at) => _feedWhitespace('\n', at);

  /// Feeds [whitespace], which cmark-gfm writes between the blocks and tags of
  /// its output and no source stands for, at [at].
  void _feedWhitespace(String whitespace, int at) {
    if (_readsRawText) {
      _feedParseFormText(whitespace, at);
      return;
    }
    _at = at;
    _atLine = 0;
    _lineFeedsToDrop = 0;
    _text(
      whitespace,
      _SpannedHtmlToken.text(
        whitespace,
        startOffset: at,
        endOffset: at,
        startLineDelta: 0,
        endLineDelta: 0,
      ),
    );
  }

  /// Feeds [html], a parse form written as text, through the tokenizer, each
  /// token at [at]: the parse form of a block or tag the tokenizer meets
  /// inside a raw-text element.
  void _feedParseFormText(String html, int at) {
    _feedRawChunk(html, TextSourceMap(at, null), collapseTo: at);
  }

  /// Feeds [raw] through the tokenizer, the tokenizer's state kept from the
  /// chunk before, each token's offsets mapped to the source through [map],
  /// or set to [collapseTo] when it is given.
  void _feedRawChunk(String raw, TextSourceMap map, {int collapseTo = -1}) {
    if (raw.isEmpty) {
      return;
    }
    _feedRawTokens(raw, (_HtmlToken tok) {
      if (collapseTo >= 0) {
        return _spannedTokenOf(tok, collapseTo, collapseTo);
      }
      final int s = map.sourceStartOf(tok.startOffset);
      final int end = tok.endOffset > tok.startOffset
          ? map.sourceEndOf(tok.endOffset)
          : s;
      return _spannedTokenOf(tok, s, end < s ? s : end);
    });
  }

  /// Feeds the start tag of [block], a Markdown container the run enters (a
  /// list, an item, a block quote or alert, the footnote section or one of
  /// its definitions), and the line feed cmark-gfm writes after it unless
  /// [bareStart]: an item whose content starts with the inline content of a
  /// tight paragraph, or holds nothing.
  ///
  /// [prefixCount] is, for a container the run is seeded with, how many of
  /// its children come before the run; the container's node keeps them as
  /// they are. [seeded] says the run is seeded with [block]. Set
  /// [trackRunContainer] to `false` when feeding a container nested inside a
  /// leaf block (such as a [DefinitionListNode] body) so `_runContainers`
  /// continues to hold only containers the fold driver holds open.
  void feedMarkdownContainerStart(
    MarkdownBlockNode block, {
    bool seeded = false,
    int prefixCount = 0,
    bool bareStart = false,
    AlertMarkerLine? alertMarker,
    bool trackRunContainer = true,
  }) {
    final int at = block.span.startOffset;
    final bool section = block is FootnoteSectionNode;
    if (_readsRawText) {
      final String tag = markdownBlockElementTagOf(block)!;
      _feedParseFormText(
        section ? '<$tag>\n<ol>\n' : (bareStart ? '<$tag>' : '<$tag>\n'),
        at,
      );
      if (trackRunContainer) {
        _runContainers.add(null);
        if (section) {
          _runContainers.add(null);
        }
      }
      return;
    }
    final HtmlElement? outer = _feedMarkdownStartTag(
      _markdownTagIdOf(block)!,
      at,
      mark: _MarkdownBlockMark(
        block,
        prefixCount: prefixCount,
        seededIn: seeded ? _innermostContainerMark() : null,
        leadsWithLineFeed: !bareStart,
        alertMarker: alertMarker,
      ),
      attrs: block is ListNode && block.ordered && block.start != 1
          ? <HtmlAttribute>[HtmlAttribute('start', '${block.start}')]
          : const <HtmlAttribute>[],
    );
    if (trackRunContainer) {
      _runContainers.add(outer);
    }
    if (section) {
      _feedNewline(at);
      final HtmlElement? list = _feedMarkdownStartTag(
        _HtmlTag.ol.index,
        at,
        mark: _MarkdownBlockMark(block, isSectionList: true),
      );
      if (trackRunContainer) {
        _runContainers.add(list);
      }
    }
    if (!bareStart) {
      _feedNewline(at);
    }
  }

  /// The record of the innermost Markdown container the run holds open, or
  /// `null` when it holds none open.
  _MarkdownBlockMark? _innermostContainerMark() {
    for (int i = _runContainers.length - 1; i >= 0; i--) {
      final _MarkdownBlockMark? mark = _runContainers[i]?._blockMark;
      if (mark != null && !mark.isSectionList) {
        return mark;
      }
    }
    return null;
  }

  /// Feeds the end tag of [block], the Markdown container the run leaves,
  /// and the line feed after it when [trailingNewline] holds.
  ///
  /// Answers whether the container is intact: its start tag opened its
  /// element, nothing closed that element before this end tag, and this
  /// end tag closed it. A raw end tag that closed it early, an open element
  /// that keeps this end tag out of scope, and an earlier end tag of its
  /// name that closed it in another container's place each leave it not
  /// intact. Pass `trackRunContainer: false` matching the paired
  /// [feedMarkdownContainerStart] for a container nested inside a leaf block.
  ///
  /// Pass [fedBackrefs] for a footnote definition whose last paragraph was
  /// fed with its back references ([feedOpenBlock]'s `endsDefinition`); any
  /// other definition's are fed here, on a line of their own.
  bool feedMarkdownContainerEnd(
    MarkdownBlockNode block, {
    required bool trailingNewline,
    bool trackRunContainer = true,
    bool fedBackrefs = false,
  }) {
    final int at = block.span.endOffset;
    final bool section = block is FootnoteSectionNode;
    if (trackRunContainer && section) {
      _runContainers.removeLast();
    }
    final HtmlElement? element = trackRunContainer
        ? _runContainers.removeLast()
        : null;
    final bool openBefore = element != null && element._open;
    _openBlockEnd = at;
    if (_readsRawText) {
      final String tag = markdownBlockElementTagOf(block)!;
      _feedParseFormText(
        '${section ? '</ol>\n' : ''}</$tag>${trailingNewline ? '\n' : ''}',
        at,
      );
      return false;
    }
    if (block is FootnoteDefinitionNode && !fedBackrefs) {
      _feedBackrefs(block, at);
      _feedNewline(at);
    }
    if (section) {
      _feedMarkdownEndTag(_HtmlTag.ol.index, at);
      _feedNewline(at);
    }
    _feedMarkdownEndTag(_markdownTagIdOf(block)!, at);
    final bool intact = openBefore && !element._open;
    if (trailingNewline) {
      _feedNewline(at);
    }
    return intact;
  }

  /// Feeds the back references of [definition] at [at], as cmark-gfm writes
  /// them with the definition's content: [inParagraph] at the end of its
  /// last paragraph, after a space, or else on a line of their own. Each is
  /// an empty `a` that stands for it. A `select` takes their characters
  /// alone. A raw-text element left open reads them as text, and holds none.
  ///
  /// The space before a back reference is part of the element, and no text
  /// of the paragraph, unless it goes elsewhere than the element: an open
  /// table keeps white space where it is and moves the element before
  /// itself, and an open link ends at the element's tag.
  void _feedBackrefs(
    FootnoteDefinitionNode definition,
    int at, {
    bool inParagraph = false,
  }) {
    _elementKinds |= HtmlTree.footnoteBackrefs;
    if (_readsRawText) {
      return;
    }
    final int count = footnoteBackrefCount(definition);
    if (_mode == _HtmlInsertionMode.inSelect ||
        _mode == _HtmlInsertionMode.inSelectInTable) {
      _feedWhitespace(
        '${inParagraph ? ' ' : ''}${formatFootnoteBackrefs(count)}',
        at,
      );
      return;
    }
    for (int backref = 1; backref <= count; backref++) {
      final bool spaced = inParagraph || backref > 1;
      final bool feedsSpace =
          spaced &&
          (_mode == _HtmlInsertionMode.inColumnGroup ||
              _isFosterTarget(_current) ||
              _lastFormattingAfterMarker(_HtmlTag.a.index) >= 0);
      if (feedsSpace) {
        _feedWhitespace(' ', at);
      }
      _feedMarkdownStartTag(
        _HtmlTag.a.index,
        at,
        mark: _MarkdownBlockMark(
          definition,
          backref: backref,
          leadsWithSpace: spaced && !feedsSpace,
        ),
      );
      _feedMarkdownEndTag(_HtmlTag.a.index, at);
    }
  }

  /// Feeds [block], an HTML block of the Markdown layer: its literal's
  /// tokens, each token's offsets mapped to the source through the block's
  /// literal map ([htmlBlockLiteralMapOf]), then the line feed cmark-gfm
  /// writes after it when [trailingNewline] holds.
  ///
  /// Answers whether the block maps back to its own node: the stream was at
  /// base before it and is at base after it, with its nodes where it put
  /// them, which one element standing for the block then replaces. A block
  /// with a list GitHub moves out of the item around it never does.
  bool feedHtmlBlock(HtmlBlockNode block, {required bool trailingNewline}) {
    final SourceSpan span = block.span;
    final bool baseBefore = isAtRunBase();
    final _BlockStart start = _blockStart();
    String raw = block.literal;
    final bool endsWithLineFeed = raw.endsWith('\n');
    if (!trailingNewline && endsWithLineFeed) {
      raw = raw.substring(0, raw.length - 1);
    }
    _feedRawChunk(
      raw,
      TextSourceMap(span.startOffset, htmlBlockLiteralMapOf(block)),
    );
    bool own = false;
    if (baseBefore && isAtRunBase() && !_startedOverDeepList(start)) {
      final List<HtmlNode>? nodes = _detachBlockNodes(start);
      if (nodes != null) {
        _appendBlockCarrier(start.parent, block, nodes, carrier: true);
        own = true;
      }
    }
    if (trailingNewline && !endsWithLineFeed) {
      _feedNewline(span.endOffset);
    }
    _openBlockEnd = span.endOffset;
    return own;
  }

  /// Feeds [block], an open Markdown block (a paragraph, heading or GFM
  /// table whose inline content holds raw tags): its parse-form tags (none
  /// for the paragraph of a tight item, [tightParagraph]) around its inline
  /// nodes, raw tags taken as tokens, then the line feed after it when
  /// [trailingNewline] holds.
  ///
  /// The back references of [endsDefinition], the footnote definition whose
  /// last paragraph [block] is, are fed after its content.
  ///
  /// Answers whether the block maps back to its own node, as
  /// [feedHtmlBlock] does.
  bool feedOpenBlock(
    MarkdownBlockNode block, {
    required bool tightParagraph,
    required bool trailingNewline,
    FootnoteDefinitionNode? endsDefinition,
  }) => _feedLeafBlock(
    block,
    tightParagraph: tightParagraph,
    trailingNewline: trailingNewline,
    atomic: false,
    endsDefinition: endsDefinition,
  );

  /// Feeds [block], a closed Markdown leaf block: one atomic element token
  /// when [atomic] allows it and [canFeedAtomically] holds, its full parse
  /// form otherwise (every tag cmark-gfm writes for it, its text as
  /// character tokens), then the line feed after it when [trailingNewline]
  /// holds. [endsDefinition] is as [feedOpenBlock] takes it.
  void feedClosedBlock(
    MarkdownBlockNode block, {
    required bool tightParagraph,
    required bool trailingNewline,
    bool atomic = true,
    FootnoteDefinitionNode? endsDefinition,
  }) {
    if (block is FrontmatterNode) {
      return;
    }
    _feedLeafBlock(
      block,
      tightParagraph: tightParagraph,
      trailingNewline: trailingNewline,
      atomic: atomic,
      endsDefinition: endsDefinition,
    );
  }

  bool _feedLeafBlock(
    MarkdownBlockNode block, {
    required bool tightParagraph,
    required bool trailingNewline,
    required bool atomic,
    FootnoteDefinitionNode? endsDefinition,
  }) {
    final SourceSpan span = block.span;
    _openBlockEnd = span.endOffset;
    _leafStandsWhole = false;
    if (_readsRawText) {
      if (block is TableNode || block is DefinitionListNode) {
        // Part by part: the raw-text element can end inside one of them.
        final int tagId = _markdownTagIdOf(block)!;
        _feedPartStart(tagId, span.startOffset);
        _feedLeafContent(block);
        _feedPartEnd(tagId, span.endOffset);
        if (trailingNewline) {
          _feedNewline(span.endOffset);
        }
        _openBlockEnd = span.endOffset;
        return false;
      }
      _feedParseFormText(
        HtmlParseFormEmitter(options: _runOptions!).emitBlock(
          block,
          includeTrailingNewline: trailingNewline,
          tightItemParagraph: tightParagraph,
        ),
        span.startOffset,
      );
      return false;
    }
    final bool baseBefore = isAtRunBase();
    final _BlockStart start = _blockStart();
    HtmlElement? element;
    if (tightParagraph && block is ParagraphNode) {
      _feedOpenBlockList(
        foldFeedInlinesOfHolder(block),
        blockSpan: span,
        options: _runOptions!,
      );
      element = _wrapTightParagraph(start, block);
    } else {
      final int? tagId = _markdownTagIdOf(block);
      if (tagId != null) {
        if (atomic && canFeedAtomically) {
          element = _feedAtomicBlock(block, tagId, endsDefinition);
        } else {
          element = _feedLeafTokens(block, tagId, endsDefinition);
        }
      }
    }
    final bool own =
        element != null && _settleLeaf(start, element, baseBefore: baseBefore);
    _leafStandsWhole =
        own ||
        (element != null &&
            block is ParagraphNode &&
            !element._blockMark!.closedBeforeEnd &&
            _aloneSince(start, element) &&
            !_reconstructsAfterLastMarker() &&
            !_holdsBlockElement(element) &&
            !_holdsForeignElement(element));
    if (trailingNewline) {
      _feedNewline(span.endOffset);
    }
    _openBlockEnd = span.endOffset;
    return own;
  }

  /// Feeds [block] as one atomic element token: its outer start tag
  /// [tagId], then (for an element that is not void) its outer end tag, so
  /// a block start still closes an open `p`, a heading an open heading and
  /// a `table` an open table, with the block itself recorded on the element
  /// in place of its content.
  ///
  /// The start tag's own steps can pop formatting elements (an open `p` it
  /// closes holds a `b`), whose entries the block's text would then
  /// reconstruct: when an entry after the last marker is off the stack once
  /// the start tag is taken, the block's content is fed as its parse form
  /// instead, and the element records the block as a token-fed one.
  HtmlElement? _feedAtomicBlock(
    MarkdownBlockNode block,
    int tagId,
    FootnoteDefinitionNode? endsDefinition,
  ) {
    final _MarkdownBlockMark mark = _MarkdownBlockMark(
      block,
      carrier: true,
      endsDefinition: endsDefinition,
    );
    final HtmlElement? element = _feedMarkdownStartTag(
      tagId,
      block.span.startOffset,
      mark: mark,
    );
    if (element != null &&
        tagId != _HtmlTag.hr.index &&
        _reconstructsAfterLastMarker()) {
      mark.carrier = false;
      _feedLeafContent(block);
      if (endsDefinition != null) {
        _feedBackrefs(endsDefinition, _inlinesEnd(block), inParagraph: true);
      }
    } else {
      assert(() {
        _atomicBlockFeeds.current?.count++;
        return true;
      }());
    }
    _feedLeafEnd(block, tagId);
    if (element != null && mark.carrier) {
      _endCarrierAtBlockEnd(element, block);
    }
    return element;
  }

  /// Whether an entry of the list of active formatting elements after its
  /// last marker is off the stack of open elements, so the next text
  /// reconstructs it.
  bool _reconstructsAfterLastMarker() {
    final List<HtmlElement?> list = _formatting;
    for (int i = list.length - 1; i >= 0; i--) {
      final HtmlElement? entry = list[i];
      if (entry == null) {
        return false;
      }
      if (!entry._open) {
        return true;
      }
    }
    return false;
  }

  /// Extends [element], which stands for [block] whole, and the element
  /// that holds it to [block]'s end, as far as the block's source goes.
  void _endCarrierAtBlockEnd(HtmlElement element, MarkdownBlockNode block) {
    final int end = block.span.endOffset;
    _extend(element, end, 0);
    final HtmlElement? parent = element._parent;
    if (parent != null) {
      _extend(parent, end, 0);
    }
  }

  /// Feeds [block], a leaf block whose outer element is [tagId], as its full
  /// parse form and answers the element its outer start tag opened, which
  /// records the block, or `null` when that tag opened none.
  HtmlElement? _feedLeafTokens(
    MarkdownBlockNode block,
    int tagId,
    FootnoteDefinitionNode? endsDefinition,
  ) {
    final _MarkdownBlockMark mark = _MarkdownBlockMark(
      block,
      endsDefinition: endsDefinition,
    );
    final HtmlElement? element = _feedMarkdownStartTag(
      tagId,
      block.span.startOffset,
      mark: mark,
    );
    mark.readsAlone = _feedLeafContent(block);
    if (element != null && !element._open && tagId != _HtmlTag.hr.index) {
      mark.closedBeforeEnd = true;
    }
    if (endsDefinition != null) {
      _feedBackrefs(endsDefinition, _inlinesEnd(block), inParagraph: true);
    }
    _feedLeafEnd(block, tagId);
    return element;
  }

  /// Where the inline content of [block], a paragraph, ends: before the
  /// white space the paragraph's own span can end in.
  static int _inlinesEnd(MarkdownBlockNode block) =>
      (foldFeedInlinesOfHolder(block).lastOrNull?.span ?? block.span).endOffset;

  /// Feeds the outer end tag [tagId] of [block], a leaf block, unless its
  /// element is void.
  void _feedLeafEnd(MarkdownBlockNode block, int tagId) {
    if (tagId != _HtmlTag.hr.index) {
      _feedPartEnd(tagId, block.span.endOffset);
    }
  }

  /// Feeds what cmark-gfm writes inside the outer element of [block], a
  /// paragraph, heading, code block, math block, GFM table or definition
  /// list: inline nodes as their parse-form tags around their text, text as
  /// character tokens, and nested blocks of a definition body through the
  /// shared fold block walk.
  ///
  /// Answers whether [block]'s own node reads its raw tags as the document
  /// does. The inline parser pairs the raw tags of one inline list, so the
  /// node of a block with several (a table's cells, a definition list's
  /// terms and definitions) misses a tag that acts past its own list: in a
  /// table one that closes the cell it is in or a raw-text element an earlier
  /// cell opened, and in a definition list any raw tag, which can also close
  /// the part it is in.
  bool _feedLeafContent(MarkdownBlockNode block) {
    final MarkdownOptions options = _runOptions!;
    final SourceSpan span = block.span;
    final int start = span.startOffset;
    final int end = span.endOffset;
    switch (block) {
      case ParagraphNode():
        _feedOpenBlockList(
          foldFeedInlinesOfHolder(block),
          blockSpan: span,
          options: options,
        );
      case HeadingNode():
        _feedOpenBlockList(
          foldFeedInlinesOfHolder(block),
          blockSpan: span,
          options: options,
        );
      case CodeBlockNode():
        _feedMarkdownStartTag(_HtmlTag.code.index, start);
        _feedMarkdownText(block.literal, span);
        _feedMarkdownEndTag(_HtmlTag.code.index, end);
      case MathBlockNode():
        // The `<math-renderer>` cmark-gfm writes is an ordinary element, as
        // a `span` is to tree construction.
        _feedMarkdownStartTag(_HtmlTag.span.index, start);
        _feedMarkdownText('\$\$\n${block.latex}\n\$\$', span);
        _feedMarkdownEndTag(_HtmlTag.span.index, end);
      case TableNode():
        _feedNewline(start);
        bool whole = true;
        void feedRow(List<TableCellNode> cells, int cellTagId) {
          _feedPartStart(_HtmlTag.tr.index, start);
          _feedNewline(start);
          for (final TableCellNode cell in cells) {
            final SourceSpan cellSpan = cell.span;
            _feedPartStart(
              cellTagId,
              cellSpan.startOffset,
              attrs: cell.alignment == TableAlignment.none
                  ? const <HtmlAttribute>[]
                  : <HtmlAttribute>[
                      HtmlAttribute('align', cell.alignment.name),
                    ],
            );
            final HtmlElement opened = _current;
            _feedPartInlines(
              foldFeedInlinesOfHolder(cell),
              blockSpan: cellSpan,
              options: options,
            );
            whole = whole && _stack.contains(opened);
            _feedPartEnd(cellTagId, cellSpan.endOffset);
            _feedNewline(cellSpan.endOffset);
          }
          _feedPartEnd(_HtmlTag.tr.index, start);
          _feedNewline(start);
        }

        if (block.headers.isNotEmpty) {
          _feedPartStart(_HtmlTag.thead.index, start);
          _feedNewline(start);
          feedRow(block.headers, _HtmlTag.th.index);
          _feedPartEnd(_HtmlTag.thead.index, start);
          _feedNewline(start);
        }
        if (block.rows.isNotEmpty) {
          _feedPartStart(_HtmlTag.tbody.index, start);
          _feedNewline(start);
          for (final List<TableCellNode> row in block.rows) {
            feedRow(row, _HtmlTag.td.index);
          }
          _feedPartEnd(_HtmlTag.tbody.index, end);
          _feedNewline(end);
        }
        return whole;
      case DefinitionListNode():
        _feedNewline(start);
        for (final DefinitionGroup group in block.groups) {
          final SourceSpan groupSpan = group.span;
          final List<MarkdownInlineNode> term = foldFeedInlinesOfHolder(group);
          int dtStart = groupSpan.startOffset;
          int dtEnd = dtStart;
          if (term.isNotEmpty) {
            final SourceSpan firstSpan = term.first.span;
            if (firstSpan != SourceSpan.zero) {
              dtStart = firstSpan.startOffset;
            }
            dtEnd = dtStart;
            for (int t = 0; t < term.length; t++) {
              final SourceSpan s = term[t].span;
              if (s != SourceSpan.zero && s.endOffset > dtEnd) {
                dtEnd = s.endOffset;
              }
            }
          }
          _feedPartStart(_HtmlTag.dt.index, dtStart);
          _feedPartInlines(term, blockSpan: groupSpan, options: options);
          _feedPartEnd(_HtmlTag.dt.index, dtEnd);
          _feedNewline(dtEnd);
          for (final List<MarkdownBlockNode> def in group.definitions) {
            final ParagraphNode? para = foldOnlyParagraphOf(def);
            if (para != null) {
              final SourceSpan paraSpan = para.span;
              _feedPartStart(_HtmlTag.dd.index, paraSpan.startOffset);
              _feedPartInlines(
                foldFeedInlinesOfHolder(para),
                blockSpan: paraSpan,
                options: options,
              );
              _feedPartEnd(_HtmlTag.dd.index, paraSpan.endOffset);
              _feedNewline(paraSpan.endOffset);
            } else {
              final int ddStart = def.isEmpty
                  ? dtEnd
                  : def.first.span.startOffset;
              final int ddEnd = def.isEmpty ? ddStart : def.last.span.endOffset;
              _feedPartStart(_HtmlTag.dd.index, ddStart);
              _feedNewline(ddStart);
              _feedNestedBlockList(def);
              _feedPartEnd(_HtmlTag.dd.index, ddEnd);
              _feedNewline(ddEnd);
            }
          }
        }
        return !blockHoldsRawHtml(block);
      default:
        break;
    }
    return true;
  }

  /// Feeds the start tag [tagId] of a leaf block or of a part of one, a cell
  /// or row of a table or a term or definition of a definition list, at
  /// [at]: as text while a raw-text element opened before it is open. That
  /// text leaves out [attrs], since no output shows a raw-text element's
  /// content.
  void _feedPartStart(
    int tagId,
    int at, {
    List<HtmlAttribute> attrs = const <HtmlAttribute>[],
  }) {
    if (_readsRawText) {
      _feedParseFormText('<${names.nameOf(tagId)}>', at);
    } else {
      _feedMarkdownStartTag(tagId, at, attrs: attrs);
    }
  }

  /// Feeds [inlines], the inline content of a part of a leaf block, under
  /// [_feedPartStart]'s rule.
  void _feedPartInlines(
    List<MarkdownInlineNode> inlines, {
    required SourceSpan blockSpan,
    required MarkdownOptions options,
  }) {
    if (_readsRawText) {
      _feedParseFormText(
        HtmlParseFormEmitter(options: options).emitInlines(inlines),
        blockSpan.startOffset,
      );
    } else {
      _feedOpenBlockList(inlines, blockSpan: blockSpan, options: options);
    }
  }

  /// Feeds the end tag [tagId] of a part of a leaf block at [at], under
  /// [_feedPartStart]'s rule.
  void _feedPartEnd(int tagId, int at) {
    if (_readsRawText) {
      _feedParseFormText('</${names.nameOf(tagId)}>', at);
    } else {
      _feedMarkdownEndTag(tagId, at);
    }
  }

  /// Feeds [blocks], a sequence of Markdown blocks nested inside a leaf
  /// block's element (a [DefinitionListNode] definition body), through
  /// [walkFoldBlock] without touching `_runContainers`.
  void _feedNestedBlockList(List<MarkdownBlockNode> blocks) {
    _openDefinitionBodies++;
    for (int k = 0; k < blocks.length;) {
      final MarkdownBlockNode child = blocks[k];
      final ({int size, MarkdownBlockNode feed})? group = foldSplitGroupAt(
        blocks,
        k,
      );
      walkFoldBlock(
        child,
        trailingNewline: true,
        group: group,
        onEnter: (MarkdownBlockNode container, {bool bareStart = false}) {
          feedMarkdownContainerStart(
            container,
            bareStart: bareStart,
            trackRunContainer: false,
          );
        },
        onExit: (MarkdownBlockNode container, {required bool trailingNewline}) {
          feedMarkdownContainerEnd(
            container,
            trailingNewline: trailingNewline,
            trackRunContainer: false,
          );
        },
        onLeaf:
            (
              MarkdownBlockNode leaf, {
              required bool trailingNewline,
              required bool tightParagraph,
              required ({int size, MarkdownBlockNode feed})? group,
            }) {
              final MarkdownBlockNode block = group?.feed ?? leaf;
              if (block is FrontmatterNode) {
                return;
              }
              if (block is HtmlBlockNode) {
                feedHtmlBlock(block, trailingNewline: trailingNewline);
                return;
              }
              _feedLeafBlock(
                block,
                tightParagraph: tightParagraph,
                trailingNewline: trailingNewline,
                atomic: false,
              );
            },
      );
      k += group?.size ?? 1;
    }
    _openDefinitionBodies--;
  }

  /// Where the nodes of the block about to be fed go: the current node,
  /// how many children it holds, the depth of the stack, and the text the
  /// block's first text may join.
  _BlockStart _blockStart() {
    final HtmlElement parent = _current;
    final List<HtmlNode> children = parent.children;
    final HtmlNode? last = children.isEmpty ? null : children.last;
    final HtmlText? lastText = last is HtmlText ? last : null;
    return (
      parent: parent,
      before: children.length,
      depth: _stack.length,
      overDeepLists: _overDeepLists,
      lastText: lastText,
      lastTextLength: lastText?.text.length ?? 0,
      lastTextEnd: lastText?.literalEnd ?? 0,
      lastTextOrigin: lastText?._mdOrigin,
      lastTextFootnoteFlags: lastText?._footnoteFlags ?? 0,
    );
  }

  /// Takes out of the tree the nodes a block fed since [start] put into the
  /// current node, the text it joined to the text before it split off, and
  /// answers them; `null` when the block left the current node or the stack
  /// changed, or its text joined text that came from Markdown.
  List<HtmlNode>? _detachBlockNodes(_BlockStart start) {
    final HtmlElement parent = start.parent;
    if (!identical(_current, parent) ||
        _stack.length != start.depth ||
        parent.children.length < start.before) {
      return null;
    }
    final HtmlText? joined = start.lastText;
    final bool split =
        joined != null && joined.text.length > start.lastTextLength;
    if (split && start.lastTextOrigin != null) {
      return null;
    }
    final List<HtmlNode> children = parent.children;
    final List<HtmlNode> taken = children.sublist(start.before);
    children.length = start.before;
    if (split) {
      final String all = joined.text;
      final HtmlText head =
          HtmlText(
              all.substring(start.lastTextLength),
              literalStart: start.lastTextEnd,
              literalEnd: joined.literalEnd,
              mdOrigin: joined._mdOrigin,
            )
            .._footnoteFlags = inFootnoteSection
                ? (joined._footnoteFlags | _createdInFootnoteBit)
                : joined._footnoteFlags;
      joined
        .._text = all.substring(0, start.lastTextLength)
        .._mdOrigin = null
        .._footnoteFlags = start.lastTextFootnoteFlags
        ..literalEnd = start.lastTextEnd;
      taken.insert(0, head);
    }
    for (final HtmlNode node in taken) {
      node._parent = null;
    }
    return taken;
  }

  /// Appends to [parent] an element standing for [block]: one that holds
  /// [nodes] (the content of a tight item's paragraph, whose parse form
  /// writes no element) or, as a [carrier], one that holds nothing.
  HtmlElement _appendBlockCarrier(
    HtmlElement parent,
    MarkdownBlockNode block,
    List<HtmlNode> nodes, {
    required bool carrier,
  }) {
    final SourceSpan span = block.span;
    final HtmlElement element = HtmlElement(
      _HtmlTag.span.index,
      const <HtmlAttribute>[],
      literalStart: span.startOffset,
      literalEnd: span.endOffset,
      startTagEnd: span.startOffset,
      isMarkdownOrigin: true,
    );
    element._blockMark = _MarkdownBlockMark(block, carrier: carrier);
    int flags = inFootnoteSection ? _createdInFootnoteBit : 0;
    if (!carrier) {
      for (final HtmlNode node in nodes) {
        flags |= node._footnoteFlags & _createdInFootnoteBit;
        element.children.add(node);
        node._parent = element;
      }
    }
    if (flags != 0) {
      element._footnoteFlags = flags;
      _elementKinds |= HtmlTree.footnoteSectionNodes;
    }
    parent.children.add(element);
    element._parent = parent;
    _extend(parent, element.literalEnd, element.endLineDelta);
    return element;
  }

  /// Gathers the inline content a tight item's paragraph [block] just put
  /// into the current node under one element that records the block, and
  /// answers it; `null` when the content left the current node, which then
  /// holds an element marking where the paragraph's first fragment starts
  /// ([_markFirstFragment]).
  HtmlElement? _wrapTightParagraph(_BlockStart start, ParagraphNode block) {
    final List<HtmlNode>? nodes = _detachBlockNodes(start);
    if (nodes == null) {
      _markFirstFragment(start, block);
      return null;
    }
    return _appendBlockCarrier(start.parent, block, nodes, carrier: false);
  }

  /// Whether [element]'s subtree holds an element that maps to a block.
  static bool _holdsBlockElement(HtmlElement element) {
    for (final HtmlNode child in element.children) {
      if (child is HtmlElement &&
          (_isStructuralBlockTag(child.tagId) || _holdsBlockElement(child))) {
        return true;
      }
    }
    return false;
  }

  /// Whether [element]'s subtree holds an element of another namespace than
  /// HTML's. Once the sanitizer unwraps one, the tags in it are read as
  /// HTML's, and a `summary` or a `figcaption` there ends the paragraph
  /// around it.
  static bool _holdsForeignElement(HtmlElement element) {
    for (final HtmlNode child in element.children) {
      if (child is HtmlElement &&
          (child.namespace != HtmlNamespace.html ||
              _holdsForeignElement(child))) {
        return true;
      }
    }
    return false;
  }

  /// Puts an empty element that records [block], a tight item's paragraph
  /// whose content left the node it started in (an element it opened is
  /// still open, or a tag in it closed the node), before the first node the
  /// paragraph put there, so the converter maps the paragraph's first
  /// fragment, the inline content from that place to the next block, to
  /// the paragraph's own node. The element goes in after the paragraph is
  /// fed, never as the last child, so no step of tree construction reads it.
  /// Nothing is marked when the paragraph put nothing there, or when its
  /// first text joined text that came from Markdown.
  void _markFirstFragment(_BlockStart start, ParagraphNode block) {
    final HtmlElement parent = start.parent;
    final List<HtmlNode> children = parent.children;
    final int at = start.before;
    final HtmlText? joined = start.lastText;
    final bool split =
        joined != null &&
        joined.text.length > start.lastTextLength &&
        at > 0 &&
        children.length >= at &&
        identical(children[at - 1], joined);
    if (!split && children.length <= at) {
      return;
    }
    if (split) {
      if (start.lastTextOrigin != null) {
        return;
      }
      final String all = joined.text;
      final HtmlText tail =
          HtmlText(
              all.substring(start.lastTextLength),
              literalStart: start.lastTextEnd,
              literalEnd: joined.literalEnd,
              mdOrigin: joined._mdOrigin,
            )
            .._footnoteFlags = inFootnoteSection
                ? (joined._footnoteFlags | _createdInFootnoteBit)
                : joined._footnoteFlags;
      joined
        .._text = all.substring(0, start.lastTextLength)
        .._mdOrigin = null
        .._footnoteFlags = start.lastTextFootnoteFlags
        ..literalEnd = start.lastTextEnd;
      tail._parent = parent;
      children.insert(at, tail);
    }
    final int offset = block.span.startOffset;
    final HtmlElement marker = HtmlElement(
      _HtmlTag.span.index,
      const <HtmlAttribute>[],
      literalStart: offset,
      literalEnd: offset,
      startTagEnd: offset,
      isMarkdownOrigin: true,
    );
    _noteCreatedInFootnote(marker);
    marker._blockMark = _MarkdownBlockMark(block, firstFragment: true);
    marker._parent = parent;
    children.insert(at, marker);
  }

  /// Makes [element], the element a leaf block fed since [start] opened,
  /// stand for its block whole when the block maps back to itself: when its
  /// content holds nothing but the block's own Markdown nodes and nothing
  /// closed it before the block's end tag, or when the
  /// stream was at base before the block ([baseBefore]) and is at base
  /// after it with the element the one node the block put there. A block
  /// whose own node misreads its raw tags ([_MarkdownBlockMark.readsAlone])
  /// never does, nor does a paragraph or heading that holds blocks, which its
  /// own node, holding inlines alone, can't. A list in a table or definition
  /// list starts GitHub's nesting count again, so one there stays in its item.
  /// Answers whether it does.
  bool _settleLeaf(
    _BlockStart start,
    HtmlElement element, {
    required bool baseBefore,
  }) {
    final _MarkdownBlockMark? mark = element._blockMark;
    if (mark == null) {
      return false;
    }
    if (mark.carrier) {
      return true;
    }
    if (!mark.readsAlone) {
      return false;
    }
    if ((mark.closedBeforeEnd || !_holdsOnlyMarkdown(element)) &&
        !(baseBefore && isAtRunBase() && _aloneSince(start, element))) {
      return false;
    }
    if ((mark.block is ParagraphNode || mark.block is HeadingNode) &&
        _holdsBlockElement(element)) {
      return false;
    }
    final FootnoteDefinitionNode? ended = mark.endsDefinition;
    if (ended != null && !_endsInBackrefs(element)) {
      return false;
    }
    for (final HtmlNode child in element.children) {
      child._parent = null;
    }
    element.children.clear();
    mark.carrier = true;
    // It ends where its block ends, as an atomic element token does.
    _endCarrierAtBlockEnd(element, mark.block);
    return true;
  }

  /// Whether the back references of the definition [element], its last
  /// paragraph, ends are its last children, each after its own space, which
  /// is where the export writes them for a paragraph that stands for its
  /// block whole. They are fed together, so the last one tells for all.
  static bool _endsInBackrefs(HtmlElement element) {
    final HtmlNode? last = element.children.lastOrNull;
    return last is HtmlElement &&
        _isBackref(last) &&
        last._blockMark!.leadsWithSpace;
  }

  /// Whether [element] is the one node the block fed since [start] put
  /// into the current node, white space aside, with the stack as it was.
  bool _aloneSince(_BlockStart start, HtmlElement element) {
    final HtmlElement parent = start.parent;
    if (!identical(_current, parent) ||
        _stack.length != start.depth ||
        !identical(element._parent, parent)) {
      return false;
    }
    final List<HtmlNode> children = parent.children;
    for (int i = start.before; i < children.length; i++) {
      final HtmlNode node = children[i];
      if (identical(node, element) ||
          (node is HtmlText && _isAllHtmlWhitespace(node.text))) {
        continue;
      }
      return false;
    }
    return true;
  }

  /// Whether [element]'s subtree holds nothing but Markdown nodes: elements
  /// a Markdown block or inline node opened, text from Markdown, and white
  /// space.
  static bool _holdsOnlyMarkdown(HtmlElement element) {
    for (final HtmlNode child in element.children) {
      switch (child) {
        case HtmlText():
          if (child._mdOrigin == null && !_isAllHtmlWhitespace(child.text)) {
            return false;
          }
        case HtmlElement():
          if (!child._isMarkdownOrigin || !_holdsOnlyMarkdown(child)) {
            return false;
          }
        case _HtmlSkippedTag():
          return false;
      }
    }
    return true;
  }
}

/// Package-internal: whether [element] is one a Markdown block or inline
/// node opened in a run of the document stream, as cmark-gfm writes it,
/// rather than one raw HTML opened. The sanitizer keeps such an element
/// whatever the tag set says, as GitHub's pipeline keeps the elements its
/// own Markdown renderer writes.
bool isMarkdownOriginHtmlElement(HtmlElement element) =>
    element._isMarkdownOrigin;

/// Package-internal: whether [node] is an image: an HTML `img`, or the
/// element that stands for a Markdown image.
bool isHtmlImage(HtmlNode node) =>
    node is HtmlElement &&
    (node._isMdAtom
        ? node._mdOrigin is ImageNode
        : node.tagId == _HtmlTag.img.index &&
              node.namespace == HtmlNamespace.html);

/// Tag id of `<p>` in [HtmlTreeBuilder], for open-block paragraph pairing.
final int htmlParagraphTagId = _HtmlTag.p.index;

/// Tag id of `<li>` in [HtmlTreeBuilder], for tight list-item paragraph pairing.
final int htmlListItemTagId = _HtmlTag.li.index;

/// Tag id of `<td>` in [HtmlTreeBuilder], for GFM body table-cell pairing.
final int htmlTableDataTagId = _HtmlTag.td.index;

/// Tag id of `<th>` in [HtmlTreeBuilder], for GFM header table-cell pairing.
final int htmlTableHeaderTagId = _HtmlTag.th.index;

/// Whether [tagId] is the one of `h1` to `h6`.
bool _isHeadingTagId(int tagId) =>
    tagId == _HtmlTag.h1.index ||
    tagId == _HtmlTag.h2.index ||
    tagId == _HtmlTag.h3.index ||
    tagId == _HtmlTag.h4.index ||
    tagId == _HtmlTag.h5.index ||
    tagId == _HtmlTag.h6.index;

/// Tag id of `<h1..h6>` in [HtmlTreeBuilder] for [level], clamped to `1..6`.
int htmlHeadingTagIdOf(int level) => switch (level) {
  <= 1 => _HtmlTag.h1.index,
  2 => _HtmlTag.h2.index,
  3 => _HtmlTag.h3.index,
  4 => _HtmlTag.h4.index,
  5 => _HtmlTag.h5.index,
  _ => _HtmlTag.h6.index,
};

/// Result of pairing an open Markdown block's inline list through
/// [HtmlTreeBuilder] and [sanitizeHtmlTree].
typedef OpenBlockInlineResolution = ({
  List<MarkdownInlineNode> inlines,
  HtmlTree? tree,
  Set<TextNode>? noAbbrTextNodes,
  Set<TextNode>? noEmojiTextNodes,
});

/// The close tag each element of the element model in
/// [_openBlockPhrasingTags] maps back to, by tag id, or `null` for any other
/// element.
final List<String?> _openBlockPhrasingCloses = <String?>[
  for (final _HtmlTag tag in _HtmlTag.values)
    _openBlockPhrasingTags.contains(tag.tagName) ? '</${tag.tagName}>' : null,
];

/// The open tag with no attributes each element of the element model in
/// [_openBlockPhrasingTags] maps back to, by tag id, or `null` for any other
/// element.
final List<String?> _openBlockPhrasingOpens = <String?>[
  for (final _HtmlTag tag in _HtmlTag.values)
    _openBlockPhrasingTags.contains(tag.tagName) ? '<${tag.tagName}>' : null,
];

/// The direction the `dir` of [element] gives ([parseHtmlDirValue]),
/// [HtmlDirection.none] when it has no attribute: the converter's one
/// reading of `dir`, which reads no attribute of an element that has none.
HtmlDirection _elemDirection(HtmlElement element) => element.attrs.isEmpty
    ? HtmlDirection.none
    : parseHtmlDirValue(element.attr('dir') ?? '');

/// Whether [tag] names an element that is its own direction scope: a kept
/// `bdi` or `bdo`.
bool _isOwnDirectionScope(String tag) => tag == 'bdi' || tag == 'bdo';

/// The open scope token of each [HtmlDirection] other than none, by index.
const List<String> _directionScopeOpens = <String>[
  '',
  '<span dir="ltr">',
  '<span dir="rtl">',
  '<span dir="auto">',
];

/// The pair of direction scope tokens both converter walks write around the
/// converted content of an inline element [tag] whose `dir` gives
/// [direction], or around the content of a kept `bdi` or `bdo`.
///
/// A `bdi` or `bdo` is its own scope: its tokens are [ownOpenTag], the
/// element's sanitized start tag, and its end tag. Any other element is
/// scoped by `<span dir="…">`, the [direction] keyword in lower case, and
/// `</span>` around the node it converts to, which is unchanged. The open
/// token spans [openSpan], the start tag it stands for; the close token
/// spans [closeSpan], the end tag, or the zero-length span at the element's
/// end when it has none.
(RawHtmlInlineNode open, RawHtmlInlineNode close) _htmlDirectionScopeTokens(
  String tag,
  HtmlDirection direction, {
  required SourceSpan openSpan,
  required SourceSpan closeSpan,
  String? ownOpenTag,
}) {
  if (_isOwnDirectionScope(tag)) {
    return (
      RawHtmlInlineNode(ownOpenTag ?? '<$tag>', span: openSpan),
      RawHtmlInlineNode('</$tag>', span: closeSpan),
    );
  }
  assert(direction != HtmlDirection.none, 'an element with no dir is no scope');
  return (
    RawHtmlInlineNode(_directionScopeOpens[direction.index], span: openSpan),
    RawHtmlInlineNode('</span>', span: closeSpan),
  );
}

/// Phrasing tags mapped back as flat `RawHtmlInlineNode` pairs in open
/// blocks, each an element of the element model ([_HtmlTag]).
const Set<String> _openBlockPhrasingTags = <String>{
  'b',
  'strong',
  'i',
  'em',
  's',
  'strike',
  'del',
  'ins',
  'sub',
  'sup',
  'code',
  'tt',
  'samp',
  'var',
  'mark',
  'q',
  'span',
  'ruby',
  'rt',
  'rp',
  ...engineHtmlPhrasingTags,
};

/// Collects every [TextNode] inside a raw element of [root] with [tagId], so
/// a text pass skips them even when the paired inlines keep no tag of the
/// element: `sanitizeHtmlTree` unwraps `<abbr>` under
/// [MarkdownHtmlTagSet.github], and a `<pre>` maps to a code block.
Set<TextNode> _collectTextNodesInside(HtmlElement root, int tagId) {
  final Set<TextNode> out = Set<TextNode>.identity();
  void collect(HtmlNode node, bool inside) {
    switch (node) {
      case HtmlText():
        if (!inside) {
          return;
        }
        final Object? origin = node._mdOrigin;
        if (origin is TextNode) {
          out.add(origin);
        } else if (origin is List<TextNode>) {
          out.addAll(origin);
        }
      case HtmlElement():
        final bool nextInside =
            inside ||
            (!node._isMarkdownOrigin &&
                node.namespace == HtmlNamespace.html &&
                node.tagId == tagId);
        for (int i = 0; i < node.children.length; i++) {
          collect(node.children[i], nextInside);
        }
      case _HtmlSkippedTag():
        break;
    }
  }

  collect(root, false);
  return out;
}

bool _hasSrcAttribute(List<HtmlAttribute> attrs) {
  for (int i = 0; i < attrs.length; i++) {
    if (attrs[i].name == 'src') {
      return true;
    }
  }
  return false;
}

/// Collects the `literalStart` offsets of every raw `<img>` element in [root]
/// that lacked a `src` attribute before `sanitizeHtmlTree` ran.
Set<int> _collectNoSrcImgStarts(HtmlElement root) {
  final Set<int> out = <int>{};
  void collect(HtmlNode node) {
    if (node is! HtmlElement) {
      return;
    }
    if (!node._isMarkdownOrigin &&
        node.namespace == HtmlNamespace.html &&
        node.tagId == _HtmlTag.img.index &&
        node.attr('src') == null) {
      out.add(node.literalStart);
      return;
    }
    for (int i = 0; i < node.children.length; i++) {
      collect(node.children[i]);
    }
  }

  collect(root);
  return out;
}

/// Extracts the surviving Markdown-origin `<th>` or `<td>` element from an
/// open GFM table-cell [HtmlTree], or `null` when raw HTML broke the synthetic
/// table wrapper.
HtmlElement? _extractOpenTableCellElement(
  HtmlTree tree, {
  required bool isHeader,
}) {
  final List<HtmlNode> rootChildren = tree.root.children;
  if (rootChildren.length != 1) {
    return null;
  }
  final HtmlNode tableNode = rootChildren[0];
  if (tableNode is! HtmlElement ||
      tableNode.namespace != HtmlNamespace.html ||
      tableNode.tagId != _HtmlTag.table.index ||
      !tableNode._isMarkdownOrigin ||
      tableNode.children.length != 1) {
    return null;
  }
  final HtmlNode sectionNode = tableNode.children[0];
  final int expectedSection = isHeader
      ? _HtmlTag.thead.index
      : _HtmlTag.tbody.index;
  if (sectionNode is! HtmlElement ||
      sectionNode.namespace != HtmlNamespace.html ||
      sectionNode.tagId != expectedSection ||
      !sectionNode._isMarkdownOrigin ||
      sectionNode.children.length != 1) {
    return null;
  }
  final HtmlNode trNode = sectionNode.children[0];
  if (trNode is! HtmlElement ||
      trNode.namespace != HtmlNamespace.html ||
      trNode.tagId != _HtmlTag.tr.index ||
      !trNode._isMarkdownOrigin ||
      trNode.children.length != 1) {
    return null;
  }
  final HtmlNode cellNode = trNode.children[0];
  final int expectedCell = isHeader ? _HtmlTag.th.index : _HtmlTag.td.index;
  if (cellNode is! HtmlElement ||
      cellNode.namespace != HtmlNamespace.html ||
      cellNode.tagId != expectedCell ||
      !cellNode._isMarkdownOrigin) {
    return null;
  }
  return cellNode;
}

/// Pairs an open Markdown block's inline list [nodes] (for a paragraph, tight
/// list-item paragraph, heading, or GFM table cell identified by
/// [containerTagId]) through [HtmlTreeBuilder], whose elements meet
/// [sanitizeHtmlTree]'s filter as they are created
/// ([HtmlInsertionSanitizer]), and conditional [replayHtmlTree], then maps
/// the surviving children back to inline AST nodes without collapsing
/// whitespace.
///
/// [wrapsRootImages] says the block stands at the top level of the document,
/// where an image a tag leaves beside it has a paragraph of its own
/// ([wrapRootImagesInParagraphs]).
OpenBlockInlineResolution resolveOpenBlockInlines(
  List<MarkdownInlineNode> nodes, {
  required int containerTagId,
  required SourceSpan blockSpan,
  required MarkdownOptions options,
  required bool controlFree,
  required bool trackAbbrSuppression,
  required bool trackEmojiSuppression,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  bool wrapsRootImages = false,
  void Function([int count])? onStep,
}) {
  final MarkdownBudgets budgets = options.effectiveBudgets;
  final MarkdownGithubSurface surface = options.githubSurface;
  final HtmlTreeBuilder builder = HtmlTreeBuilder._obtain()
    ..reset(
      '',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: options.gfmTagFilter,
      facts: HtmlBuilderFacts.github,
      budgets: budgets,
      surface: surface,
      trackLines: false,
      controlFree: controlFree,
    );
  final HtmlInsertionSanitizer sanitizer = HtmlInsertionSanitizer(
    builder.names,
    tagSet: options.htmlTagSet,
    surface: surface,
    options: options,
  );
  builder._insertionSanitizer = sanitizer;
  final HtmlTree built = builder._buildOpenBlock(
    nodes,
    containerTagId: containerTagId,
    blockSpan: blockSpan,
    options: options,
    onStep: onStep,
  );
  final bool sawAbbr = builder._sawAbbrElement;
  final bool sawPre = builder._sawPreElement;
  final bool sawImgWithoutSrc = builder._sawImgWithoutSrc;
  builder._release();

  Set<TextNode>? noAbbrTextNodes;
  if (trackAbbrSuppression && sawAbbr) {
    final Set<TextNode> collected = _collectTextNodesInside(
      built.root,
      _HtmlTag.abbr.index,
    );
    if (collected.isNotEmpty) {
      noAbbrTextNodes = collected;
    }
  }
  Set<TextNode>? noEmojiTextNodes;
  if (trackEmojiSuppression && sawPre) {
    final Set<TextNode> collected = _collectTextNodesInside(
      built.root,
      _HtmlTag.pre.index,
    );
    if (collected.isNotEmpty) {
      noEmojiTextNodes = collected;
    }
  }

  Set<int>? noSrcImgStarts;
  if (sawImgWithoutSrc) {
    final Set<int> collected = _collectNoSrcImgStarts(built.root);
    if (collected.isNotEmpty) {
      noSrcImgStarts = collected;
    }
  }

  HtmlTree tree = sanitizer.finish(built);
  if (built.repairs != 0 || tree.replayCanChange) {
    tree = sanitizeHtmlTree(
      replayHtmlTree(
        tree,
        facts: HtmlBuilderFacts.github,
        budgets: budgets,
        surface: surface,
        softBreakAsHardBreak: options.softBreakAsHardBreak,
      ),
      tagSet: options.htmlTagSet,
      surface: surface,
      options: options,
      joinTexts: false,
    );
  }

  final bool isTableCell =
      containerTagId == htmlTableDataTagId ||
      containerTagId == htmlTableHeaderTagId;
  if (wrapsRootImages) {
    tree = wrapRootImagesInParagraphs(tree);
  }
  if (options.listNesting == MarkdownListNesting.github) {
    tree = nestResolvedHtmlLists(
      tree,
      options: options,
      budgets: options.budgets,
      inheritedListAncestry: inheritedListAncestry,
    );
  }

  if (isTableCell) {
    final HtmlElement? cellElem = _extractOpenTableCellElement(
      tree,
      isHeader: containerTagId == htmlTableHeaderTagId,
    );
    final List<MarkdownInlineNode> mapped = <MarkdownInlineNode>[];
    _mapOpenBlockNodes(
      cellElem != null ? cellElem.children : tree.root.children,
      blockSpan: blockSpan,
      options: options,
      controlFree: controlFree,
      noSrcImgStarts: noSrcImgStarts,
      out: mapped,
      onStep: onStep,
    );
    return (
      inlines: mapped,
      tree: cellElem != null ? tree : null,
      noAbbrTextNodes: noAbbrTextNodes,
      noEmojiTextNodes: noEmojiTextNodes,
    );
  }

  final List<HtmlNode> rootChildren = tree.root.children;
  final bool survived =
      rootChildren.length == 1 &&
      rootChildren[0] is HtmlElement &&
      (rootChildren[0] as HtmlElement).namespace == HtmlNamespace.html &&
      (rootChildren[0] as HtmlElement).tagId == containerTagId;
  final List<MarkdownInlineNode> mapped = <MarkdownInlineNode>[];
  _mapOpenBlockNodes(
    survived ? (rootChildren[0] as HtmlElement).children : rootChildren,
    blockSpan: blockSpan,
    options: options,
    controlFree: controlFree,
    noSrcImgStarts: noSrcImgStarts,
    out: mapped,
    onStep: onStep,
  );
  return (
    inlines: mapped,
    tree: tree,
    noAbbrTextNodes: noAbbrTextNodes,
    noEmojiTextNodes: noEmojiTextNodes,
  );
}

List<MarkdownInlineNode> _coalesceOpenBlockTextNodes(
  List<MarkdownInlineNode> nodes,
) {
  if (nodes.length <= 1) {
    return nodes;
  }
  bool hasAdjacent = false;
  for (int i = 1; i < nodes.length; i++) {
    if (nodes[i - 1] is TextNode && nodes[i] is TextNode) {
      hasAdjacent = true;
      break;
    }
  }
  if (!hasAdjacent) {
    return nodes;
  }
  final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
  int i = 0;
  while (i < nodes.length) {
    final MarkdownInlineNode n = nodes[i];
    if (n is! TextNode) {
      out.add(n);
      i++;
      continue;
    }
    int j = i + 1;
    if (j >= nodes.length || nodes[j] is! TextNode) {
      out.add(n);
      i++;
      continue;
    }
    final StringBuffer sb = StringBuffer()..write(n.text);
    final SourceSpan firstSpan = n.span;
    SourceSpan lastSpan = firstSpan;
    while (j < nodes.length && nodes[j] is TextNode) {
      final TextNode next = nodes[j] as TextNode;
      sb.write(next.text);
      lastSpan = next.span;
      j++;
    }
    final TextNode joined = TextNode(
      sb.toString(),
      span: SourceSpan(
        startOffset: firstSpan.startOffset,
        endOffset: lastSpan.endOffset >= firstSpan.startOffset
            ? lastSpan.endOffset
            : firstSpan.startOffset,
        startLine: firstSpan.startLine,
        endLine: lastSpan.endLine >= firstSpan.startLine
            ? lastSpan.endLine
            : firstSpan.startLine,
      ),
    );
    out.add(joined);
    i = j;
  }
  return out;
}

/// Converts a split open Markdown block's post-pass-synchronized [tree] into
/// its sequence of [MarkdownBlockNode]s, attaching [HtmlRunAttachment] ranges
/// and heading bindings to each emitted block.
///
/// [feed] is a node of the split block's kind over its span whose inline
/// content is the block's as the inline parser made it, raw tags as written.
/// The first block emitted starts the group of them all ([FoldSplitGroup]):
/// the fold feeds [feed] once for the group, and keeps the blocks when the
/// stream is at base on both sides of them.
({
  List<MarkdownBlockNode> blocks,
  bool hasCustomHeadingSlugs,
  bool createdHeadings,
})
convertSplitOpenBlockTree(
  HtmlTree tree, {
  required int containerTagId,
  required String rawBlockId,
  required SourceSpan blockSpan,
  required MarkdownBlockNode feed,
  required MarkdownOptions options,
  required bool controlFree,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  HeadingSlugBatch Function()? obtainSlugBatch,
  void Function()? onHeadingCreated,
  bool isSetext = false,
  String? explicitId,
  int Function(int offset)? lineOf,
}) {
  final bool isTightItem =
      containerTagId == htmlListItemTagId && isOpenBlockSplitListItemTree(tree);
  final bool isHeading =
      containerTagId == _HtmlTag.h1.index ||
      containerTagId == _HtmlTag.h2.index ||
      containerTagId == _HtmlTag.h3.index ||
      containerTagId == _HtmlTag.h4.index ||
      containerTagId == _HtmlTag.h5.index ||
      containerTagId == _HtmlTag.h6.index;
  final _HtmlAstBuilder astBuilder = _HtmlAstBuilder(
    parentBlockId: rawBlockId,
    options: options,
    budgets: options.effectiveBudgets,
    literal: '',
    names: tree.names,
    spans: null,
    inheritedListAncestry: inheritedListAncestry,
    obtainSlugBatch: obtainSlugBatch,
    onHeadingCreated: onHeadingCreated,
    controlFree: controlFree,
    openBlockSpan: blockSpan,
    openBlockLineOf: lineOf,
    primaryHeadingMeta: isHeading
        ? (blockId: rawBlockId, isSetext: isSetext, explicitId: explicitId)
        : null,
  );
  final List<HtmlNode> sourceNodes = isTightItem
      ? (tree.root.children[0] as HtmlElement).children
      : tree.root.children;
  final List<({MarkdownBlockNode block, int startNodeIndex, int endNodeIndex})>
  entries = astBuilder._convertOpenBlockNodesWithRanges(
    sourceNodes,
    isTopLevel: !isTightItem,
    mapFirstMarkdownParagraph: containerTagId == htmlParagraphTagId,
    blockSpan: blockSpan,
  );
  if (entries.isEmpty) {
    MarkdownBlockNode fallback = createEmptyParagraphNode(
      blockId: rawBlockId,
      span: blockSpan,
      runAttachment: HtmlRunAttachment(
        runTree: tree,
        startNodeIndex: 0,
        endNodeIndex: sourceNodes.length,
      ),
    );
    if (astBuilder._stopped) {
      fallback = astBuilder._withRest(fallback);
    }
    return (
      blocks: _startingSplitGroup(<MarkdownBlockNode>[fallback], feed),
      hasCustomHeadingSlugs: astBuilder._hasCustomHeadingSlugs,
      createdHeadings: astBuilder._hasHeadings,
    );
  }
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  for (int idx = 0; idx < entries.length; idx++) {
    final ({MarkdownBlockNode block, int startNodeIndex, int endNodeIndex}) e =
        entries[idx];
    final String desiredId = idx == 0 ? rawBlockId : '$rawBlockId-s$idx';
    MarkdownBlockNode block = e.block.blockId == desiredId
        ? e.block
        : astBuilder._withBlockId(e.block, desiredId);
    // The last block of a conversion a budget stopped carries the rest.
    if (idx == entries.length - 1 && astBuilder._stopped) {
      block = astBuilder._withRest(block);
    }
    final List<({HtmlElement element, List<int> path})> bindings = astBuilder
        ._collectHeadingBindings(<MarkdownBlockNode>[block]);
    out.add(
      attachHtmlRunAttachment(
        block,
        HtmlRunAttachment(
          runTree: tree,
          startNodeIndex: e.startNodeIndex,
          endNodeIndex: e.endNodeIndex,
          headingBindings: bindings.isEmpty ? null : bindings,
        ),
      ),
    );
  }
  return (
    blocks: _startingSplitGroup(out, feed),
    hasCustomHeadingSlugs: astBuilder._hasCustomHeadingSlugs,
    createdHeadings: astBuilder._hasHeadings,
  );
}

/// [blocks], the fragments one open block split into, each with its binding,
/// where the first starts the group of them all, for which the fold feeds
/// [feed].
List<MarkdownBlockNode> _startingSplitGroup(
  List<MarkdownBlockNode> blocks,
  MarkdownBlockNode feed,
) {
  final FoldSplitGroup group = FoldSplitGroup(blocks, feed);
  blocks[0] = attachHtmlRunAttachment(
    blocks[0],
    htmlRunAttachmentOf(blocks[0])!.withSplitGroup(group),
  );
  return blocks;
}

/// The inline list of an open block whose raw tags are paired, holding the
/// block's inline nodes with its raw tags as [written].
final class _FedInlineList extends UnmodifiableListView<MarkdownInlineNode> {
  _FedInlineList(super.paired, this.written);

  final List<MarkdownInlineNode> written;
}

/// Package-internal: freezes [paired], the fresh inline list an open block
/// holds once its raw tags are paired, as a list that holds [original] too,
/// the block's inline nodes with its raw tags as written and its text as the
/// text passes left it. The document stream feeds the block from them
/// ([foldFeedInlinesOf]). A block whose raw tags draw nothing holds an empty
/// list of its own, so that they are found by it too.
List<MarkdownInlineNode> freezeFedInlines(
  List<MarkdownInlineNode> paired,
  List<MarkdownInlineNode> original,
) => original.isEmpty || identical(paired, original)
    ? freezeFreshList(paired)
    : _FedInlineList(paired, original);

/// Package-internal: the inline nodes the document stream feeds for the
/// inline content of [holder], a paragraph, heading, table cell or
/// definition group: its nodes with raw tags as written when
/// the list holds them ([freezeFedInlines]), moved with [holder] when a later
/// parse shifted it, else its children.
List<MarkdownInlineNode> foldFeedInlinesOfHolder(Object holder) {
  final List<MarkdownInlineNode> own = switch (holder) {
    ParagraphNode() => rawParagraphInlines(holder),
    HeadingNode() => rawHeadingInlines(holder),
    TableCellNode() => rawTableCellInlines(holder),
    DefinitionGroup() => rawDefinitionTerm(holder),
    _ => const <MarkdownInlineNode>[],
  };
  final (int offsetDelta, int lineDelta) = rawInlineChildShift(holder);
  final List<MarkdownInlineNode> written = foldFeedInlinesOf(own);
  if (offsetDelta == 0 && lineDelta == 0) {
    return written;
  }
  return <MarkdownInlineNode>[
    for (final MarkdownInlineNode node in written)
      node.shiftSpan(offsetDelta, lineDelta),
  ];
}

/// The split group [block] starts, or the fragment it is a copy of started.
FoldSplitGroup? _foldSplitGroupStartedBy(MarkdownBlockNode block) =>
    htmlRunAttachmentOf(block)?.splitGroup;

/// Package-internal: whether [block], or the fragment it is a moved copy of,
/// starts a recorded split group.
bool startsFoldSplitGroup(MarkdownBlockNode block) =>
    _foldSplitGroupStartedBy(block) != null;

/// Package-internal: whether [a] and [b] start the same recorded split
/// group, or neither starts one. Two groups are different ones even when
/// their fragments read the same: the tags that split them can differ, or
/// stand elsewhere in the source.
bool sharesFoldSplitGroup(MarkdownBlockNode a, MarkdownBlockNode b) =>
    identical(_foldSplitGroupStartedBy(a), _foldSplitGroupStartedBy(b));

/// Package-internal: the split group whose first fragment is
/// `siblings[index]`, with the block to feed moved where the fragments are,
/// or `null`: moved copies of a group's fragments, or fragments rebuilt for
/// their ids, are one when the blocks from [index] on start where the
/// fragments did against the first and hold their content.
({int size, MarkdownBlockNode feed})? foldSplitGroupAt(
  List<MarkdownBlockNode> siblings,
  int index,
) {
  final MarkdownBlockNode first = siblings[index];
  final FoldSplitGroup? group = _foldSplitGroupStartedBy(first);
  if (group == null) {
    return null;
  }
  final int size = group.fragments.length;
  if (index + size > siblings.length) {
    return null;
  }
  for (int k = 0; k < size; k++) {
    final MarkdownBlockNode fragment = siblings[index + k];
    final (int at, MarkdownBlockNode recorded) = group.fragments[k];
    if (fragment.span.startOffset - first.span.startOffset != at ||
        !blockContentEqualsNoHash(
          fragment,
          recorded,
          compareHeadingSlugs: false,
        )) {
      return null;
    }
  }
  final int offsetDelta = first.span.startOffset - group.startOffset;
  final int lineDelta = first.span.startLine - group.startLine;
  return (size: size, feed: group.feed.shiftSpan(offsetDelta, lineDelta));
}

/// Package-internal: the paragraph that is all a definition body [blocks]
/// holds, which its `<dd>` takes without a `<p>`, or `null` when the body
/// holds anything else. A paragraph its raw tags split ([foldSplitGroupAt])
/// is the one that was split.
ParagraphNode? foldOnlyParagraphOf(List<MarkdownBlockNode> blocks) {
  if (blocks.isEmpty) {
    return null;
  }
  final ({int size, MarkdownBlockNode feed})? group = foldSplitGroupAt(
    blocks,
    0,
  );
  final MarkdownBlockNode only = group?.feed ?? blocks.first;
  return blocks.length == (group?.size ?? 1) && only is ParagraphNode
      ? only
      : null;
}

/// Package-internal: whether cmark-gfm writes no line feed after the `<li>`
/// of an item that holds [children]: the item is empty, or it is [tight] and
/// its first block is a paragraph. A paragraph its raw tags split
/// ([foldSplitGroupAt]) counts as the paragraph, whatever its first fragment
/// is.
bool foldItemStartsBare(
  List<MarkdownBlockNode> children, {
  required bool tight,
}) =>
    children.isEmpty ||
    (tight &&
        (foldSplitGroupAt(children, 0)?.feed ?? children.first)
            is ParagraphNode);

/// Package-internal: walks [block] in the container-and-leaf order cmark-gfm
/// writes its parse form — entering and exiting each Markdown container
/// (`ListNode`, `ListItemNode`, `BlockQuoteNode`, `AlertNode`,
/// `FootnoteSectionNode`, `FootnoteDefinitionNode`) through [onEnter] and
/// [onExit], and visiting every other block through [onLeaf].
///
/// Both the fold driver (`_HtmlFoldWalk` in `html_fold.dart`) and
/// [HtmlTreeBuilder] (when feeding the blocks of a [DefinitionListNode]
/// body) walk blocks through this single owner, so list, item, quote, alert
/// and footnote feeding live in one place.
void walkFoldBlock(
  MarkdownBlockNode block, {
  required bool trailingNewline,
  required void Function(MarkdownBlockNode container, {bool bareStart}) onEnter,
  required void Function(
    MarkdownBlockNode container, {
    required bool trailingNewline,
  })
  onExit,
  required void Function(
    MarkdownBlockNode block, {
    required bool trailingNewline,
    required bool tightParagraph,
    required ({int size, MarkdownBlockNode feed})? group,
  })
  onLeaf,
  void Function(int index)? onChildIndex,
  bool tightParagraph = false,
  ({int size, MarkdownBlockNode feed})? group,
}) {
  if (group != null) {
    onLeaf(
      block,
      trailingNewline: trailingNewline,
      tightParagraph: tightParagraph,
      group: group,
    );
    return;
  }

  void walkChildren(List<MarkdownBlockNode> children, {bool tight = false}) {
    for (int k = 0; k < children.length;) {
      onChildIndex?.call(k);
      final MarkdownBlockNode child = children[k];
      final ({int size, MarkdownBlockNode feed})? childGroup = foldSplitGroupAt(
        children,
        k,
      );
      final int last = k + (childGroup?.size ?? 1) - 1;
      final bool isTightPara =
          tight && (childGroup?.feed ?? child) is ParagraphNode;
      walkFoldBlock(
        child,
        trailingNewline: !isTightPara || last < children.length - 1,
        tightParagraph: isTightPara,
        group: childGroup,
        onEnter: onEnter,
        onExit: onExit,
        onLeaf: onLeaf,
        onChildIndex: onChildIndex,
      );
      k = last + 1;
    }
  }

  switch (block) {
    case ListNode():
      onEnter(block);
      final List<ListItemNode> items = block.items;
      for (int k = 0; k < items.length; k++) {
        onChildIndex?.call(k);
        final ListItemNode item = items[k];
        final bool tight = block.isItemTight(k);
        final List<MarkdownBlockNode> children = item.children;
        onEnter(item, bareStart: foldItemStartsBare(children, tight: tight));
        walkChildren(children, tight: tight);
        onExit(item, trailingNewline: true);
      }
      onExit(block, trailingNewline: trailingNewline);
    case ListItemNode():
      final bool tight = block.tight ?? false;
      final List<MarkdownBlockNode> children = block.children;
      onEnter(block, bareStart: foldItemStartsBare(children, tight: tight));
      walkChildren(children, tight: tight);
      onExit(block, trailingNewline: trailingNewline);
    case BlockQuoteNode() || AlertNode():
      onEnter(block);
      walkChildren(
        block is AlertNode
            ? block.children
            : (block as BlockQuoteNode).children,
      );
      onExit(block, trailingNewline: trailingNewline);
    case FootnoteSectionNode():
      onEnter(block);
      final List<FootnoteDefinitionNode> definitions = block.definitions;
      for (int k = 0; k < definitions.length; k++) {
        onChildIndex?.call(k);
        final FootnoteDefinitionNode definition = definitions[k];
        onEnter(definition);
        walkChildren(definition.children);
        onExit(definition, trailingNewline: true);
      }
      onExit(block, trailingNewline: trailingNewline);
    case FootnoteDefinitionNode():
      onEnter(block);
      walkChildren(block.children);
      onExit(block, trailingNewline: trailingNewline);
    default:
      onLeaf(
        block,
        trailingNewline: trailingNewline,
        tightParagraph: tightParagraph,
        group: null,
      );
  }
}

/// Package-internal: the inline nodes the document stream feeds for
/// [nodes], an open block's inline content: the nodes [freezeFedInlines]
/// recorded, their raw tags as written and their text as the text passes left
/// it, else [nodes].
@pragma('vm:prefer-inline')
List<MarkdownInlineNode> foldFeedInlinesOf(List<MarkdownInlineNode> nodes) =>
    nodes is _FedInlineList ? nodes.written : nodes;

/// Package-internal: maps [tree], the tree of one run of the document
/// stream ([HtmlTreeBuilder.endRun]), to the fold-layer nodes that take the
/// place of the run's Markdown blocks, by the converter's mapping rules:
///
/// 0. an inline element that holds blocks is distributed first, each block
///    recording the wrapper chain, and a heading element that holds blocks
///    keeps its inline content as the heading;
/// 1. an element a Markdown container's start tag opened maps to that
///    container's kind with the same block id and span start, after the
///    children it held before the run, its children by these same rules;
/// 2. a Markdown part maps to itself, and under a wrapper chain to a fresh
///    instance with the wrappers in its inline content and the chain in its
///    [HtmlInheritedContext];
/// 3. an open block whose element survived maps to its own node, its
///    inline content paired by the builder, and the paragraph of a tight
///    item whose content left its node maps its first fragment there;
/// 4. every `div` maps to an [AlignedBlockNode], a `details` to a
///    [DetailsBlockNode], and a `figure` or `center` the tag set keeps to
///    its node;
/// 5. each maximal run of the other children of the run's root, or of a
///    Markdown container's element, maps to one [HtmlBlockNode] whose
///    literal and span cover its source.
///
/// The run's home is the child list of the last of [homeBlocks], the
/// Markdown containers from the top level down to it, each intact and so
/// the parent of the next one's element in [tree]; with none, the home is
/// the top level and the run maps from the tree's root. The nodes answered
/// take the place of the run's blocks in that child list. A container
/// inside the home that the run was seeded with keeps the children it held
/// before the run: those [keptChildren] gives for it, where an earlier
/// run's nodes are among them, and its own first children otherwise.
///
/// The tree's literal offsets are offsets into [source], the document, so
/// every span maps through the one span helper with no literal map, its
/// lines read through [lineOf]; [runSpan] covers the run. [htmlBlocks] are
/// the HTML blocks the run fed, whose block types an [HtmlBlockNode] of
/// rule 5 takes. [nextId] gives the id of each node the run adds at a
/// Markdown container's level, and once the prefix of the ids of the nodes
/// nested in them.
///
/// A run is one fragment for the HTML budgets: the first refusal stops the
/// conversion, what was built is kept, and the run's last top-level node
/// records the rest ([HtmlInheritedContext.restOmitted]), a run cut to
/// nothing mapping to one [HtmlBlockNode] over the run that carries it. The
/// inlines the budget admitted are counted in the answer, which tells too
/// whether a node of it has an id of its own, given by [nextId] in this
/// conversion or an earlier one.
///
/// Each unit of the tree (a Markdown part, or a block element at a fold
/// list's level) converts through the memo an earlier conversion recorded
/// on its element when one stands for the context it is in, so a closed
/// subtree a resumed run shares with a previous parse's tree, or copies
/// from it at the source's offsets, is not converted again.
({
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
convertFoldRunTree(
  HtmlTree tree, {
  required MarkdownOptions options,
  required FoldSource source,
  required SourceSpan runSpan,
  required int Function(int offset) lineOf,
  required String Function() nextId,
  required List<HtmlBlockNode> htmlBlocks,
  List<MarkdownBlockNode> homeBlocks = const <MarkdownBlockNode>[],
  Map<MarkdownBlockNode, List<MarkdownBlockNode>>? keptChildren,
  bool controlFree = false,
}) {
  final String runId = nextId();
  final _HtmlAstBuilder builder =
      _HtmlAstBuilder(
          parentBlockId: runId,
          options: options,
          budgets: options.effectiveBudgets,
          literal: '',
          names: tree.names,
          spans: null,
          inheritedListAncestry: ListAncestry.none,
          controlFree: controlFree,
          openBlockSpan: runSpan,
          openBlockLineOf: lineOf,
        )
        .._fold = true
        .._foldSource = source
        .._foldHtmlBlocks = htmlBlocks
        .._foldTree = tree
        .._foldNextId = nextId
        .._foldKeptChildren = keptChildren
        .._tracksFootnoteStart =
            homeBlocks.isEmpty &&
            (tree.elementKinds & HtmlTree.footnoteSectionNodes) != 0;
  HtmlElement home = tree.root;
  for (final MarkdownBlockNode container in homeBlocks) {
    home = _foldHomeChild(home, container);
    if (container is ListNode) {
      builder._enclosingListOrdered.add(container.ordered);
    }
  }
  List<MarkdownBlockNode> blocks = builder._convertFoldChildList(
    home._flowChildren,
    idPrefix: runId,
    root: true,
    owner: home,
  );
  assert(builder._openSlots.isEmpty, 'every container closed');
  if (builder._stopped) {
    if (blocks.isEmpty) {
      final HtmlBlockNode rest = createFrozenHtmlBlockNode(
        blockId: nextId(),
        literal: source.substring(runSpan.startOffset, runSpan.endOffset),
        span: runSpan,
        literalMap: null,
        options: options,
        preResolved: ResolvedHtmlFragment(
          blocks: emptyFrozenBlockList,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
          tree: tree,
          gathersRunBlocks: true,
          restOmitted: true,
        ),
      );
      blocks = <MarkdownBlockNode>[builder._withRest(rest)];
    } else {
      blocks = List<MarkdownBlockNode>.of(blocks);
      MarkdownBlockNode last = blocks.last;
      // The rest is content of the node that carries it: a node of the
      // Markdown layer is copied first, so its own identity stays as it was.
      if ((builder._foldOriginals?.contains(last) ?? false) ||
          (builder._foldUnits?.contains(last) ?? false)) {
        last = builder._standsFor(
          last,
          builder._freshFoldCopy(last, wrap: false),
        );
      }
      blocks[blocks.length - 1] = builder._withRest(last);
    }
  }
  final List<MarkdownBlockNode> frozen = _freezeBlocks(blocks);
  if (builder._stopped) {
    builder._recordOmittedHeadings(home, frozen, runSpan.startOffset);
  }
  final int? sectionFoldStart =
      builder._sectionFoldStart ??
      (builder._stopped && builder._footnoteTouches > 0 ? 0 : null);
  return (
    blocks: frozen,
    restOmitted: builder._stopped,
    headingBindings: builder._collectHeadingBindings(frozen),
    absorbedHeadings: builder._absorbedHeadings,
    absorbsHeadings: builder._absorbsHeadings,
    childEnds: builder._childEnds,
    inlines: builder._inlineCount,
    holdsIds: builder._holdsIds,
    sectionFoldStart: sectionFoldStart,
  );
}

/// Package-internal: the element of [tree], the tree of a run of the
/// document stream, whose children the run's nodes map from: the root, or
/// the element of the last of [homeBlocks], the intact Markdown containers
/// from the top level down to the run's home.
HtmlElement foldRunHomeElement(
  HtmlTree tree,
  List<MarkdownBlockNode> homeBlocks,
) {
  HtmlElement home = tree.root;
  for (final MarkdownBlockNode container in homeBlocks) {
    home = _foldHomeChild(home, container);
  }
  return home;
}

/// The element of [container], a Markdown container intact in a run's
/// tree, among the children of [parent], its parent container's element
/// (looking through the list a footnote section writes around its
/// definitions).
HtmlElement _foldHomeChild(HtmlElement parent, MarkdownBlockNode container) {
  for (final HtmlNode node in parent.children) {
    if (node is! HtmlElement || !node._isMarkdownOrigin) {
      continue;
    }
    final _MarkdownBlockMark? mark = node._blockMark;
    if (mark == null) {
      continue;
    }
    if (mark.isSectionList) {
      return _foldHomeChild(node, container);
    }
    if (identical(mark.block, container)) {
      return node;
    }
  }
  throw StateError('an intact container holds its element in the run tree');
}

/// The resolved tree of a GFM pipe-table cell that holds raw HTML, its `<td>`
/// or `<th>` element, and the headings of its [TableCellNode.blocks] with the
/// elements they were made from, each path starting at a block of the cell.
typedef GfmTableCellTree = ({
  HtmlTree tree,
  HtmlElement cell,
  List<({HtmlElement element, List<int> path})> headingBindings,
});

/// The resolved trees of the cells of one GFM pipe table that hold raw HTML,
/// carried as the table's [HtmlRunAttachment.runTree] so the HTML export
/// writes each such cell's content from the tree the view's cell came from.
///
/// Row 0 is the header row and row `r + 1` is body row `r`; a cell without
/// raw HTML has no entry.
final class GfmTableCellTrees {
  /// Creates an empty record for a table of [rowCount] rows (the header row
  /// included) and [columnCount] columns.
  GfmTableCellTrees(this.rowCount, this.columnCount)
    : _cells = List<GfmTableCellTree?>.filled(rowCount * columnCount, null);

  /// Number of rows, the header row included.
  final int rowCount;

  /// Number of columns.
  final int columnCount;

  final List<GfmTableCellTree?> _cells;

  /// Records [cellTree] for the cell at [row] and [column].
  void record(int row, int column, GfmTableCellTree cellTree) {
    if (row < 0 || row >= rowCount || column < 0 || column >= columnCount) {
      return;
    }
    _cells[row * columnCount + column] = cellTree;
  }

  /// The tree recorded for the cell at [row] and [column], or null when that
  /// cell holds no raw HTML.
  GfmTableCellTree? cellAt(int row, int column) {
    if (row < 0 || row >= rowCount || column < 0 || column >= columnCount) {
      return null;
    }
    return _cells[row * columnCount + column];
  }
}

/// Converts the resolved [tree] of a GFM pipe-table cell holding raw HTML
/// into its [TableCellNode]: a block cell when the cell element holds a block
/// element or whole-element display math, whose [TableCellNode.blocks] come
/// from the HTML converter (inline runs between blocks becoming anonymous
/// paragraphs) and whose children are the converter's inline projection;
/// otherwise an inline cell holding [inlines]. Also returns the cell's tree for
/// the export, null when raw HTML broke the cell out of its table, in which
/// case the cell holds [inlines], and whether a budget stopped the cell's conversion before
/// it kept a block, so that no block of the cell can carry the rest
/// ([HtmlInheritedContext.restOmitted]) and the table carries it.
({
  TableCellNode cell,
  GfmTableCellTree? cellTree,
  bool holdsBlocks,
  bool hasCustomHeadingSlugs,
  bool restOmitted,
})
resolveOpenTableCellFromTree(
  HtmlTree tree, {
  required List<MarkdownInlineNode> inlines,
  required TableAlignment alignment,
  required SourceSpan cellSpan,
  required bool isHeader,
  required String cellIdPrefix,
  required MarkdownOptions options,
  required bool controlFree,
  ListAncestry inheritedListAncestry = ListAncestry.none,
  HeadingSlugBatch Function()? obtainSlugBatch,
  void Function()? onHeadingCreated,
}) {
  final HtmlElement? cellElem = _extractOpenTableCellElement(
    tree,
    isHeader: isHeader,
  );
  TableCellNode inlineCell() => createFrozenTableCellNode(
    children: inlines,
    alignment: alignment,
    span: cellSpan,
  );
  if (cellElem == null) {
    return (
      cell: inlineCell(),
      cellTree: null,
      holdsBlocks: false,
      hasCustomHeadingSlugs: false,
      restOmitted: false,
    );
  }
  final _HtmlAstBuilder astBuilder = _HtmlAstBuilder(
    parentBlockId: cellIdPrefix,
    options: options,
    budgets: options.effectiveBudgets,
    literal: '',
    names: tree.names,
    spans: null,
    inheritedListAncestry: inheritedListAncestry,
    obtainSlugBatch: obtainSlugBatch,
    onHeadingCreated: onHeadingCreated,
    controlFree: controlFree,
    openBlockSpan: cellSpan,
  );
  if (!astBuilder._containsBlockElement(cellElem.children) &&
      !astBuilder._isWholeDisplayMath(cellElem.children)) {
    return (
      cell: inlineCell(),
      cellTree: (
        tree: tree,
        cell: cellElem,
        headingBindings: const <({HtmlElement element, List<int> path})>[],
      ),
      holdsBlocks: false,
      hasCustomHeadingSlugs: false,
      restOmitted: false,
    );
  }
  List<MarkdownBlockNode> cellBlocks = astBuilder._convertBlockChildren(
    cellElem.children,
    idPrefix: cellIdPrefix,
  );
  // The cell's last block carries the rest of a conversion a budget
  // stopped.
  if (astBuilder._stopped && cellBlocks.isNotEmpty) {
    cellBlocks = _freezeBlocks(<MarkdownBlockNode>[
      ...cellBlocks.take(cellBlocks.length - 1),
      astBuilder._withRest(cellBlocks.last),
    ]);
  }
  astBuilder._beginInlines(cellSpan);
  final List<MarkdownInlineNode> inlineProjection = astBuilder
      ._buildNormalizedInlineCell(cellElem.children);
  astBuilder._endInlines();
  return (
    cell: createHtmlTableCellNode(
      // The projection has no blocks, so the document stream feeds the cell
      // from the nodes it was read from.
      children: freezeFedInlines(inlineProjection, foldFeedInlinesOf(inlines)),
      blocks: cellBlocks,
      alignment: alignment,
      span: cellSpan,
      direction: HtmlDirection.none,
    ),
    cellTree: (
      tree: tree,
      cell: cellElem,
      headingBindings: astBuilder._collectHeadingBindings(cellBlocks),
    ),
    holdsBlocks: cellBlocks.isNotEmpty,
    hasCustomHeadingSlugs: astBuilder._hasCustomHeadingSlugs,
    restOmitted: astBuilder._stopped && cellBlocks.isEmpty,
  );
}

void _mapOpenBlockNodes(
  List<HtmlNode> nodes, {
  required SourceSpan blockSpan,
  required MarkdownOptions options,
  required bool controlFree,
  required Set<int>? noSrcImgStarts,
  required List<MarkdownInlineNode> out,
  int? addedLineEnd,
  void Function([int count])? onStep,
}) {
  final bool engineTagSet = options.htmlTagSet == MarkdownHtmlTagSet.engine;
  final bool lowercaseIds = lowercasesAuthorIds(options);
  final MarkdownUrlPolicy imagePolicy = options.effectiveImageUrlPolicy;

  SourceSpan spanOf(int start, int end) => SourceSpan(
    startOffset: _inSource(start, addedLineEnd),
    endOffset: _inSource(end < start ? start : end, addedLineEnd),
    startLine: blockSpan.startLine,
    endLine: blockSpan.endLine,
  );

  String? cleanAttrId(List<HtmlAttribute> attrs, String attrName) {
    for (final HtmlAttribute attr in attrs) {
      if (attr.name != attrName) {
        continue;
      }
      if (!attr.hasValue) {
        return null;
      }
      final String cleaned = githubAuthorIdOf(
        attr.value,
        lowercase: lowercaseIds,
        controlFree: controlFree,
      );
      return cleaned.isEmpty ? null : cleaned;
    }
    return null;
  }

  // Adds [nodes], the conversion of the element [node] named [tag], to
  // [target], inside direction scope tokens when its `dir` is valid.
  void addScoped(
    HtmlElement node,
    String tag,
    List<MarkdownInlineNode> nodes,
    List<MarkdownInlineNode> target,
  ) {
    final HtmlDirection direction = _elemDirection(node);
    if (direction == HtmlDirection.none) {
      target.addAll(nodes);
      return;
    }
    final (
      RawHtmlInlineNode open,
      RawHtmlInlineNode close,
    ) = _htmlDirectionScopeTokens(
      tag,
      direction,
      openSpan: spanOf(node.literalStart, node._startTagEnd),
      closeSpan: node._endTagStart >= 0
          ? spanOf(node._endTagStart, node.literalEnd)
          : spanOf(node.literalEnd, node.literalEnd),
    );
    target
      ..add(open)
      ..addAll(nodes)
      ..add(close);
  }

  void walkList(List<HtmlNode> list, List<MarkdownInlineNode> target) {
    for (int i = 0; i < list.length; i++) {
      final HtmlNode node = list[i];
      switch (node) {
        case _HtmlSkippedTag():
          continue;
        case HtmlText():
          final Object? origin = node._mdOrigin;
          if (origin is TextNode) {
            target.add(origin);
          } else if (origin is List<TextNode>) {
            target.addAll(origin);
          } else if (node.text.isNotEmpty) {
            target.add(
              TextNode(
                node.text,
                span: spanOf(node.literalStart, node.literalEnd),
              ),
            );
          }
        case HtmlElement():
          final MarkdownInlineNode? mdOrigin = node._mdOrigin;
          if (mdOrigin != null) {
            if (node._isMdAtom) {
              if (mdOrigin is ImageNode &&
                  _inlinesContainRawHtml(mdOrigin.children)) {
                final OpenBlockInlineResolution nested =
                    resolveOpenBlockInlines(
                      mdOrigin.children,
                      containerTagId: htmlParagraphTagId,
                      blockSpan: blockSpan,
                      options: options,
                      controlFree: controlFree,
                      trackAbbrSuppression: false,
                      trackEmojiSuppression: false,
                      onStep: onStep,
                    );
                final List<MarkdownInlineNode> alt = nested.inlines;
                final List<MarkdownInlineNode> nestedFrozen = alt.isEmpty
                    ? emptyFrozenInlineList
                    : _freezeInlines(alt);
                target.add(_rebuildOpenBlockImageNode(mdOrigin, nestedFrozen));
              } else {
                target.add(mdOrigin);
              }
              continue;
            }
            final List<MarkdownInlineNode> ch = <MarkdownInlineNode>[];
            walkList(node.children, ch);
            if (node.literalStart == node._startTagEnd && ch.isEmpty) {
              continue;
            }
            final List<MarkdownInlineNode> frozen = ch.isEmpty
                ? emptyFrozenInlineList
                : _freezeInlines(ch);
            switch (mdOrigin) {
              case StrongNode():
                target.add(
                  createFrozenStrongNode(
                    children: frozen,
                    delimiter: mdOrigin.delimiter,
                    span: mdOrigin.span,
                  ),
                );
              case EmphasisNode():
                target.add(
                  createFrozenEmphasisNode(
                    children: frozen,
                    delimiter: mdOrigin.delimiter,
                    span: mdOrigin.span,
                  ),
                );
              case StrikethroughNode():
                target.add(
                  createFrozenStrikethroughNode(
                    children: frozen,
                    span: mdOrigin.span,
                  ),
                );
              case HighlightNode():
                target.add(
                  createFrozenHighlightNode(
                    children: frozen,
                    span: mdOrigin.span,
                  ),
                );
              case SubscriptNode():
                target.add(
                  createFrozenSubscriptNode(
                    children: frozen,
                    span: mdOrigin.span,
                  ),
                );
              case SuperscriptNode():
                target.add(
                  createFrozenSuperscriptNode(
                    children: frozen,
                    span: mdOrigin.span,
                  ),
                );
              case LinkNode():
                target.add(_rebuildOpenBlockLinkNode(mdOrigin, frozen));
              default:
                target.addAll(ch);
            }
            continue;
          }

          if (node.namespace != HtmlNamespace.html) {
            walkList(node.children, target);
            continue;
          }
          final int tagId = node.tagId;
          if (!isHtmlModelTagId(tagId)) {
            // No arm below names an element outside the element model.
            walkList(node.children, target);
            continue;
          }
          final _HtmlTag tag = _HtmlTag.values[tagId];
          final String? phrasingClose = _openBlockPhrasingCloses[tagId];
          if (phrasingClose != null) {
            final int before = target.length;
            final String tagName = tag.tagName;
            final SourceSpan openSpan = spanOf(
              node.literalStart,
              node._startTagEnd,
            );
            final SourceSpan closeSpan = node._endTagStart >= 0
                ? spanOf(node._endTagStart, node.literalEnd)
                : spanOf(node.literalStart, node.literalEnd);
            final String sanitizedOpen;
            if (node.attrs.isEmpty) {
              sanitizedOpen = _openBlockPhrasingOpens[tagId]!;
            } else {
              // An `id` on a kept tag is a navigation target, as an element's
              // `id` is in an HTML block. A tag GitHub keeps holds its `id`
              // in the export, as GitHub writes it; a tag only the engine set
              // keeps gives it to an empty anchor before the tag.
              final bool splitsId =
                  engineTagSet && engineHtmlPhrasingTags.contains(tagName);
              final String? anchorId = cleanAttrId(node.attrs, 'id');
              if (anchorId != null) {
                target.add(
                  createFrozenAnchorInlineNode(
                    id: anchorId,
                    name: null,
                    children: emptyFrozenInlineList,
                    hasExplicitId: true,
                    span: openSpan,
                    idOnTag: !splitsId,
                  ),
                );
              }
              sanitizedOpen = _formatSanitizedOpenBlockTag(
                tagName,
                node.attrs,
                options: options,
                controlFree: controlFree,
                omitId: splitsId,
              );
            }
            target.add(RawHtmlInlineNode(sanitizedOpen, span: openSpan));
            final int content = target.length;
            walkList(node.children, target);
            // An element the tree builder reopened around back references
            // alone is no node, as they are none.
            if (target.length == content &&
                node.children.isNotEmpty &&
                node.literalStart == node._startTagEnd) {
              target.length = before;
              continue;
            }
            target.add(RawHtmlInlineNode(phrasingClose, span: closeSpan));
            continue;
          }
          final SourceSpan elemSpan = spanOf(
            node.literalStart,
            node.literalEnd,
          );

          if (tag == _HtmlTag.br) {
            target.add(
              options.inlineBreaks
                  ? InlineBreakNode(span: elemSpan)
                  : RawHtmlInlineNode('<br>', span: elemSpan),
            );
            continue;
          }
          if (tag == _HtmlTag.hr) {
            target.add(RawHtmlInlineNode('<hr>', span: elemSpan));
            continue;
          }
          if (tag == _HtmlTag.img) {
            if (node.attr('src') == null &&
                noSrcImgStarts != null &&
                noSrcImgStarts.contains(node.literalStart)) {
              continue;
            }
            final ImageNode? img = _parseImageElement(
              node.attr,
              resolveHtml: true,
              sanitizeUrls: options.sanitizeUrls,
              imageUrlPolicy: imagePolicy,
              span: elemSpan,
            );
            if (img != null) {
              target.add(img);
            }
            continue;
          }
          if (tag == _HtmlTag.picture) {
            final MarkdownInlineNode? pic = _parsePictureElement(
              node,
              resolveHtml: true,
              sanitizeUrls: options.sanitizeUrls,
              imageUrlPolicy: imagePolicy,
              span: elemSpan,
            );
            if (pic != null) {
              target.add(pic);
            } else {
              walkList(node.children, target);
            }
            continue;
          }
          if (tag == _HtmlTag.a) {
            String? rawHref;
            String? title;
            for (final HtmlAttribute attr in node.attrs) {
              if (!attr.hasValue) {
                continue;
              }
              switch (attr.name) {
                case 'href':
                  rawHref ??= attr.value;
                case 'title':
                  title ??= attr.value;
              }
            }
            final String? anchorId = cleanAttrId(node.attrs, 'id');
            final String? anchorName = cleanAttrId(node.attrs, 'name');
            final String? trimmedHref = rawHref?.trim();
            final bool hasHref = trimmedHref != null && trimmedHref.isNotEmpty;
            final bool isBlocked =
                hasHref &&
                options.sanitizeUrls &&
                !options.urlPolicy.isAllowed(trimmedHref);
            final bool hasAnchor = anchorId != null || anchorName != null;
            final List<MarkdownInlineNode> ch = <MarkdownInlineNode>[];
            walkList(node.children, ch);
            final List<MarkdownInlineNode> frozen = ch.isEmpty
                ? emptyFrozenInlineList
                : _freezeInlines(ch);
            final MarkdownInlineNode? built;
            if (hasHref && !isBlocked) {
              built = frozen.isNotEmpty || hasAnchor
                  ? createFrozenLinkNode(
                      destination: trimmedHref,
                      title: title,
                      children: frozen,
                      isAutolink: false,
                      anchorId: anchorId,
                      anchorName: anchorName,
                      span: elemSpan,
                    )
                  : null;
            } else if (hasAnchor) {
              built = createFrozenAnchorInlineNode(
                id: anchorId ?? anchorName!,
                name: anchorName,
                children: frozen,
                hasExplicitId: anchorId != null,
                span: elemSpan,
              );
            } else if (hasHref && isBlocked) {
              built = frozen.isNotEmpty
                  ? createBlockedLinkNode(
                      title: title,
                      children: frozen,
                      isAutolink: false,
                      anchorId: null,
                      anchorName: null,
                      span: elemSpan,
                      frozen: true,
                    )
                  : null;
            } else {
              // Content that stands alone.
              if (ch.isNotEmpty) {
                addScoped(node, 'a', ch, target);
              }
              continue;
            }
            if (built != null) {
              addScoped(node, 'a', <MarkdownInlineNode>[built], target);
            }
            continue;
          }
          if (tag == _HtmlTag.kbd) {
            final List<MarkdownInlineNode> ch = <MarkdownInlineNode>[];
            walkList(node.children, ch);
            addScoped(node, 'kbd', <MarkdownInlineNode>[
              createFrozenKbdInlineNode(
                children: ch.isEmpty
                    ? emptyFrozenInlineList
                    : _freezeInlines(ch),
                span: elemSpan,
              ),
            ], target);
            continue;
          }
          walkList(node.children, target);
      }
    }
  }

  walkList(nodes, out);
}

LinkNode _rebuildOpenBlockLinkNode(
  LinkNode existing,
  List<MarkdownInlineNode> frozenChildren,
) {
  if (isBlockedLinkNode(existing)) {
    return createBlockedLinkNode(
      title: existing.title,
      children: frozenChildren,
      isAutolink: existing.isAutolink,
      anchorId: rawLinkAnchorId(existing),
      anchorName: rawLinkAnchorName(existing),
      span: existing.span,
      frozen: true,
    );
  }
  return createFrozenLinkNode(
    destination: existing.destination,
    title: existing.title,
    children: frozenChildren,
    isAutolink: existing.isAutolink,
    anchorId: rawLinkAnchorId(existing),
    anchorName: rawLinkAnchorName(existing),
    span: existing.span,
  );
}

bool _inlinesContainRawHtml(List<MarkdownInlineNode> nodes) {
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode n = nodes[i];
    switch (n) {
      case RawHtmlInlineNode():
        return true;
      case EmphasisNode():
        if (_inlinesContainRawHtml(rawEmphasisChildren(n))) {
          return true;
        }
      case StrongNode():
        if (_inlinesContainRawHtml(rawStrongChildren(n))) {
          return true;
        }
      case StrikethroughNode():
        if (_inlinesContainRawHtml(rawStrikethroughChildren(n))) {
          return true;
        }
      case HighlightNode():
        if (_inlinesContainRawHtml(rawHighlightChildren(n))) {
          return true;
        }
      case SubscriptNode():
        if (_inlinesContainRawHtml(rawSubscriptChildren(n))) {
          return true;
        }
      case SuperscriptNode():
        if (_inlinesContainRawHtml(rawSuperscriptChildren(n))) {
          return true;
        }
      case LinkNode():
        if (_inlinesContainRawHtml(rawLinkChildren(n))) {
          return true;
        }
      case ImageNode():
        if (_inlinesContainRawHtml(n.children)) {
          return true;
        }
      case KbdInlineNode():
        if (_inlinesContainRawHtml(rawKbdChildren(n))) {
          return true;
        }
      case AbbrInlineNode():
        if (_inlinesContainRawHtml(rawAbbrChildren(n))) {
          return true;
        }
      case AnchorInlineNode():
        if (_inlinesContainRawHtml(rawAnchorChildren(n))) {
          return true;
        }
      case TextNode() ||
          SoftBreakNode() ||
          HardBreakNode() ||
          CodeSpanNode() ||
          MathInlineNode() ||
          FootnoteRefNode() ||
          InlineBreakNode() ||
          PictureInlineNode():
        break;
    }
  }
  return false;
}

ImageNode _rebuildOpenBlockImageNode(
  ImageNode existing,
  List<MarkdownInlineNode> frozenChildren,
) {
  if (isBlockedImageNode(existing)) {
    return createBlockedImageNode(
      alt: existing.alt,
      title: existing.title,
      width: existing.width,
      height: existing.height,
      widthText: existing.widthText,
      heightText: existing.heightText,
      align: existing.align,
      children: frozenChildren,
      span: existing.span,
      frozen: true,
    );
  }
  return createFrozenImageNode(
    destination: existing.destination,
    alt: existing.alt,
    title: existing.title,
    width: existing.width,
    height: existing.height,
    widthText: existing.widthText,
    heightText: existing.heightText,
    align: existing.align,
    children: frozenChildren,
    span: existing.span,
  );
}

String _formatSanitizedOpenBlockTag(
  String tagName,
  List<HtmlAttribute> attrs, {
  required MarkdownOptions options,
  required bool controlFree,
  bool omitId = false,
}) {
  if (attrs.isEmpty) {
    return '<$tagName>';
  }
  final bool lowercaseIds = lowercasesAuthorIds(options);
  final StringBuffer out = StringBuffer()
    ..write('<')
    ..write(tagName);
  for (final HtmlAttribute attr in attrs) {
    final String lowerName = attr.name.toLowerCase();
    if (omitId && lowerName == 'id') {
      continue;
    }
    if (!attr.hasValue) {
      if (githubBooleanHtmlAttrs.contains(lowerName)) {
        out
          ..write(' ')
          ..write(lowerName)
          ..write('=""');
      } else {
        out
          ..write(' ')
          ..write(lowerName);
      }
      continue;
    }
    final String decoded = attr.value;
    if (lowerName == 'cite') {
      final String trimmedUrl = decoded.trim();
      if (trimmedUrl.isEmpty ||
          (options.sanitizeUrls && !options.urlPolicy.isAllowed(trimmedUrl))) {
        continue;
      }
      out.write(' cite="');
      writeEscapedHtml(out, trimmedUrl);
      out.write('"');
      continue;
    }
    if (lowerName == 'id') {
      final String cleanedId = githubAuthorIdOf(
        decoded,
        lowercase: lowercaseIds,
        controlFree: controlFree,
      );
      if (cleanedId.isEmpty) {
        continue;
      }
      out.write(' id="');
      writeEscapedHtml(out, ensureUserContentPrefix(cleanedId));
      out.write('"');
      continue;
    }
    out
      ..write(' ')
      ..write(lowerName)
      ..write('="');
    writeEscapedHtml(out, decoded);
    out.write('"');
  }
  out.write('>');
  return out.toString();
}

/// Synchronizes an open-block [HtmlTree] in place after post-passes
/// (`_applyGfmAutolinks`, `_applyEmojiShortcodes`, `_applySmartPunctuation`,
/// `_applyAbbreviations`) rewrote one or more mapped-back [TextNode]s.
void syncOpenBlockHtmlTree(
  HtmlTree tree,
  Map<TextNode, List<MarkdownInlineNode>> replacements,
) {
  void expand(MarkdownInlineNode node, List<HtmlNode> out) {
    if (node is TextNode) {
      final List<MarkdownInlineNode>? next = replacements[node];
      if (next != null) {
        for (int i = 0; i < next.length; i++) {
          expand(next[i], out);
        }
      } else if (node.text.isNotEmpty) {
        out.add(
          HtmlText(
            node.text,
            literalStart: node.span.startOffset,
            literalEnd: node.span.endOffset,
            mdOrigin: node,
          ),
        );
      }
      return;
    }
    out.add(
      HtmlElement(
        _HtmlTag.span.index,
        const <HtmlAttribute>[],
        literalStart: node.span.startOffset,
        literalEnd: node.span.endOffset,
        startTagEnd: node.span.endOffset,
        isMarkdownOrigin: true,
        mdOrigin: node,
        isMdAtom: true,
      ),
    );
  }

  void walk(HtmlElement parent) {
    final List<HtmlNode> children = parent.children;
    List<HtmlNode>? rewritten;
    for (int i = 0; i < children.length; i++) {
      final HtmlNode child = children[i];
      if (child is HtmlElement) {
        if (!child._isMdAtom && child.children.isNotEmpty) {
          walk(child);
        }
        rewritten?.add(child);
        continue;
      }
      if (child is HtmlText) {
        final Object? origin = child._mdOrigin;
        if (origin is TextNode && replacements.containsKey(origin)) {
          rewritten ??= children.sublist(0, i);
          expand(origin, rewritten);
          continue;
        }
        if (origin is List<TextNode>) {
          bool anyChanged = false;
          for (int k = 0; k < origin.length; k++) {
            if (replacements.containsKey(origin[k])) {
              anyChanged = true;
              break;
            }
          }
          if (anyChanged) {
            rewritten ??= children.sublist(0, i);
            for (int k = 0; k < origin.length; k++) {
              expand(origin[k], rewritten);
            }
            continue;
          }
        }
      }
      rewritten?.add(child);
    }
    if (rewritten != null) {
      children
        ..clear()
        ..addAll(rewritten);
    }
  }

  walk(tree.root);
}

/// The tokens of [html] under [profile], each described as `<name a="v">`
/// (with ` /` before the `>` when the token's `selfClosing` holds),
/// `</name>` or `"text"`: those the tree builder's reading
/// ([_HtmlTokenizer.pull]) reads when [builder] holds, entering after each
/// start tag the state [tokenizerStateAfter] gives it outside foreign
/// content, as the builder does, and those `_tokenizeHtml`, the view's
/// token list, reads otherwise. Tests compare the two readings.
@visibleForTesting
List<String> debugHtmlTokenReadings(
  String html, {
  required HtmlTokenProfile profile,
  required bool builder,
}) {
  String describe(
    _HtmlToken token,
    Iterable<(String, String)> attrs,
  ) => switch (token.kind) {
    _HtmlTokenKind.text => '"${token.rawText}"',
    _HtmlTokenKind.closeTag => '</${token.name}>',
    _HtmlTokenKind.openTag =>
      '<${token.name}'
          '${attrs.map(((String, String) a) => ' ${a.$1}="${a.$2}"').join()}'
          '${token.selfClosing ? ' /' : ''}>',
  };
  if (!builder) {
    return <String>[
      for (final _HtmlToken token in _tokenizeHtml(
        html,
        resolveHtml: profile == HtmlTokenProfile.html5,
      ))
        describe(token, <(String, String)>[
          for (final MapEntry<String, String> a in token.attrs.entries)
            (a.key, a.value),
        ]),
    ];
  }
  final HtmlAttributeBuffer attributes = HtmlAttributeBuffer();
  final HtmlTagNames names = HtmlTagNames();
  final _HtmlTokenizer tokenizer = _HtmlTokenizer(
    html,
    resolveHtml: profile == HtmlTokenProfile.html5,
    trackSpans: false,
    attributeBuffer: attributes,
  );
  final List<String> readings = <String>[];
  int pos = 0;
  while (pos < html.length) {
    pos = tokenizer.pull(pos);
    for (final _HtmlToken token in tokenizer.tokens) {
      if (token.kind != _HtmlTokenKind.openTag) {
        readings.add(describe(token, const <(String, String)>[]));
        continue;
      }
      readings.add(
        describe(token, <(String, String)>[
          for (final HtmlAttribute a in attributes.toList()) (a.name, a.value),
        ]),
      );
      final HtmlTokenizerState state = tokenizerStateAfter(
        names.idOf(token.name),
        inForeignContent: false,
      );
      if (state != HtmlTokenizerState.data) {
        tokenizer.enterState(state, token.name);
      }
    }
    tokenizer.tokens.clear();
  }
  return readings;
}
