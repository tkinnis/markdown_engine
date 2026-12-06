import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'ast.dart';
import 'budgets.dart';
import 'entities.dart';
import 'options.dart';
import 'security.dart';

/// Single parsed top-level block emitted from an [HtmlBlockNode] fragment.
@immutable
final class HtmlBlockEntry {
  /// Creates an [HtmlBlockEntry].
  const HtmlBlockEntry(this.block, {this.tableCaption});

  /// Converted AST block node.
  final MarkdownBlockNode block;

  /// Optional parsed `<caption>` inline nodes when [block] is a [TableNode].
  final List<MarkdownInlineNode>? tableCaption;
}

/// Cached result of resolving an [HtmlBlockNode] fragment in a single pass.
@immutable
final class ResolvedHtmlFragment {
  /// Creates a [ResolvedHtmlFragment].
  const ResolvedHtmlFragment({
    required this.blocks,
    this.entries,
    this.fallbackPlainText = '',
    this.hasHeadings = false,
  });

  /// Shared empty result for whitespace, comment, or stripped HTML fragments.
  static final ResolvedHtmlFragment empty = ResolvedHtmlFragment(
    blocks: emptyFrozenBlockList,
  );

  /// Frozen top-level AST blocks (`HtmlBlockNode.resolvedBlocks`).
  final List<MarkdownBlockNode> blocks;

  /// Frozen top-level entries populated solely when at least one top-level
  /// [TableNode] carries a non-empty [HtmlBlockEntry.tableCaption], or `null`
  /// when every top-level block renders directly from [blocks].
  final List<HtmlBlockEntry>? entries;

  /// Trimmed entity-decoded plain text from post-comment/post-dangerous-tag
  /// text tokens when [blocks] is empty, or `''` otherwise.
  final String fallbackPlainText;

  /// Whether [blocks] contains at least one [HeadingNode] at any depth.
  final bool hasHeadings;
}

int _debugHtmlFragmentParseCount = 0;

/// Number of [parseHtmlBlockFragment] calls executed in assert-enabled builds
/// since the most recent [debugResetHtmlFragmentParseCount] call.
@visibleForTesting
int get debugHtmlFragmentParseCount => _debugHtmlFragmentParseCount;

/// Resets [debugHtmlFragmentParseCount] to `0`.
@visibleForTesting
void debugResetHtmlFragmentParseCount() {
  _debugHtmlFragmentParseCount = 0;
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

/// Parses [rawHtml] in a single linear pass into a [ResolvedHtmlFragment]
/// scoped under [parentBlockId] and governed by [options].
ResolvedHtmlFragment parseHtmlBlockFragment(
  String rawHtml, {
  required String parentBlockId,
  MarkdownOptions options = const MarkdownOptions(),
  SourceSpan baseSpan = SourceSpan.zero,
  HeadingSlugBatch Function()? obtainSlugBatch,
  void Function()? onHeadingCreated,
}) {
  assert(() {
    _debugHtmlFragmentParseCount++;
    return true;
  }());
  final String trimmed = rawHtml.trim();
  if (trimmed.isEmpty) {
    return ResolvedHtmlFragment.empty;
  }
  SourceSpan effectiveBaseSpan = baseSpan;
  if (baseSpan != SourceSpan.zero) {
    final String leftTrimmed = rawHtml.trimLeft();
    final int leadOffset = rawHtml.length - leftTrimmed.length;
    if (leadOffset > 0) {
      int leadLines = 0;
      for (int i = 0; i < leadOffset; i++) {
        if (rawHtml.codeUnitAt(i) == 0x0A) {
          leadLines++;
        }
      }
      effectiveBaseSpan = createUncheckedSpan(
        startOffset: baseSpan.startOffset + leadOffset,
        endOffset: baseSpan.endOffset,
        startLine: baseSpan.startLine + leadLines,
        endLine: baseSpan.endLine,
      );
    }
  }
  final bool trackSpans = effectiveBaseSpan != SourceSpan.zero;
  final List<_HtmlToken> tokens = _tokenizeHtml(
    trimmed,
    resolveHtml: options.resolveHtml,
    trackSpans: trackSpans,
  );
  if (tokens.isEmpty) {
    return ResolvedHtmlFragment.empty;
  }
  final MarkdownBudgets budgets = options.effectiveBudgets;
  if (budgets.maxHtmlBlockDepth > 0 && budgets.maxHtmlBlocks > 0) {
    final _HtmlElement root = _buildHtmlTree(
      tokens,
      maxDepth: budgets.maxHtmlBlockDepth,
      resolveHtml: options.resolveHtml,
    );
    final _HtmlAstBuilder builder = _HtmlAstBuilder(
      parentBlockId: parentBlockId,
      options: options,
      budgets: budgets,
      baseSpan: effectiveBaseSpan,
      obtainSlugBatch: obtainSlugBatch,
      onHeadingCreated: onHeadingCreated,
    );
    final ResolvedHtmlFragment? converted = builder.convertRoot(root);
    if (converted != null) {
      return converted;
    }
  }
  final String plain = _extractPlainTextFromTokens(tokens);
  return plain.isEmpty
      ? ResolvedHtmlFragment.empty
      : ResolvedHtmlFragment(
          blocks: emptyFrozenBlockList,
          fallbackPlainText: plain,
        );
}

/// Parses an inline `<picture>...</picture>` HTML slice into a
/// [PictureInlineNode] or fallback [ImageNode] using the shared HTML fragment
/// parser without incrementing [debugHtmlFragmentParseCount]: the first
/// `picture` element at the top of the slice gives the node, or null when
/// there is none.
MarkdownInlineNode? parseInlinePictureFragment(
  String html,
  SourceSpan span, {
  required MarkdownOptions options,
}) {
  final String trimmed = html.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  return InlinePictureRun(trimmed, options: options).parseAt(0, span);
}

/// [parseInlinePictureFragment] from the tree of the whole of [html], read
/// to its end: what each reading of an [InlinePictureRun] gives.
@visibleForTesting
MarkdownInlineNode? debugParseWholePictureFragment(
  String html,
  SourceSpan span, {
  required MarkdownOptions options,
}) {
  final String trimmed = html.trim();
  final _HtmlElement root = _buildHtmlTree(
    _tokenizeHtml(trimmed, resolveHtml: options.resolveHtml),
    maxDepth: options.effectiveBudgets.maxHtmlBlockDepth,
    resolveHtml: options.resolveHtml,
  );
  for (final _HtmlNode child in root.children) {
    if (child is _HtmlElement && child.tag == 'picture') {
      final MarkdownUrlPolicy imageUrlPolicy = options.effectiveImageUrlPolicy;
      return _PictureSources.of(
        child.children,
        sanitizeUrls: options.sanitizeUrls,
        imageUrlPolicy: imageUrlPolicy,
      ).toNode(
        sanitizeUrls: options.sanitizeUrls,
        imageUrlPolicy: imageUrlPolicy,
        span: span,
      );
    }
  }
  return null;
}

/// The inline `<picture>` fragments that end at one closing `</picture>`:
/// each is the text of the run from an opener to its end, and
/// [parseAt] reads it as [parseInlinePictureFragment] reads it alone.
///
/// The fragments of a run share their text, so a reading of one that comes
/// to a position with open elements of the same tags as a reading of
/// another had there goes on as that one did: from there the picture each
/// reads gets the same children. Each reading stops at the first such
/// position and takes what the other's picture got after it, the tokens
/// read from each position are kept, and the searches that can read on to
/// the end of the text are answered from tables, so the readings of a run
/// of openers before one closer read its text a bounded number of times.
///
/// A reading also stops once its picture can get no more children, or
/// before it has one, once the root can get no more: an element gets a
/// child only while it is the last open element, so once no tag left in
/// the text can lead to the element opened in it being closed
/// ([_heldAfter]), what it holds is all it gets. It stops past the last tag
/// that can open an `<img>` or `<source>`, as no other child gives the
/// picture's node anything.
///
/// While a reading has more open elements than its picture it keeps no
/// node, so it reads only the steps whose tag changes its open elements
/// ([_nextChange]): an opening tag that adds one, and a closing tag or an
/// opening tag's search that closes one. Each name and search is looked up
/// along the chain of steps the reading is on ([_TagChain]), so a reading
/// whose elements fill to `maxHtmlBlockDepth` goes to the first closing
/// tag that closes one of them at once.
///
/// A reading with more open elements than its picture also follows an
/// earlier reading whose elements above some index had the same tags at
/// the same position ([_follow]): those change as the earlier one's did
/// until a tag closes an element at or below the index in either, so it
/// takes the earlier one's elements above the index there. A reading
/// records, with its state, the elements above the fewest it had since it
/// recorded before, and keeps the steps that change its elements while such
/// a record is open, so readings whose own first elements differ share the
/// steps above them.
///
/// The states recorded, the entries of open elements and the steps the
/// trails keep are each capped at a constant times the length of the text.
final class InlinePictureRun {
  /// Creates the run whose text is [html], read under [options], holding
  /// at most [debugCap] recorded states, entries and trail steps each when
  /// set.
  InlinePictureRun(
    this.html, {
    required MarkdownOptions options,
    @visibleForTesting int? debugCap,
  }) : _recordCap = debugCap ?? _recordsPerUnit * html.length + _capSlack,
       _entryCap = debugCap ?? _entriesPerUnit * html.length + _capSlack,
       _maxDepth = options.effectiveBudgets.maxHtmlBlockDepth,
       _resolveHtml = options.resolveHtml,
       _sanitizeUrls = options.sanitizeUrls,
       _imageUrlPolicy = options.effectiveImageUrlPolicy,
       _index = _HtmlScanIndex(html) {
    _tokenizer = _HtmlTokenizer(
      html,
      resolveHtml: _resolveHtml,
      trackSpans: false,
      index: _index,
    );
  }

  /// The text of the run.
  final String html;

  /// The most states the readings record, and the most entries of open
  /// elements they intern and steps their trails hold, per code unit of the
  /// text, beyond [_capSlack].
  ///
  /// Past these a reading records nothing more, a record whose trail is
  /// full ends there, and a reading whose open elements would need an entry
  /// reads on without one: step by step, as the fragment parser reads, with
  /// no state to meet an earlier reading's.
  static const int _recordsPerUnit = 2;
  static const int _entriesPerUnit = 8;
  static const int _capSlack = 64;

  final int _recordCap;
  final int _entryCap;

  final int _maxDepth;
  final bool _resolveHtml;
  final bool _sanitizeUrls;
  final MarkdownUrlPolicy _imageUrlPolicy;
  final _HtmlScanIndex _index;
  late final _HtmlTokenizer _tokenizer;

  /// For each position a step of the tokenizer read from, where its tokens
  /// begin and end in the tokenizer's list and where the next step begins;
  /// the next step of a position not read from is 0.
  late final Int32List _stepTokens = Int32List(html.length);
  late final Int32List _stepTokensEnd = Int32List(html.length);
  late final Int32List _stepNext = Int32List(html.length);

  /// The tags of open elements, entry 0 the root alone.
  final List<_OpenTags> _stacks = <_OpenTags>[_OpenTags(-1, '#root', 0, 0)];

  /// By tag, the entry with one more element of that tag above each entry.
  final Map<String, Map<int, int>> _above = <String, Map<int, int>>{};

  /// Where each tag that can close an element begins, once a reading opened
  /// an element in its picture.
  late final _HtmlTagIndex _tags = _HtmlTagIndex(
    html,
    _index,
    resolveHtml: _resolveHtml,
  );

  /// A reading records where it is once in this many positions it reads.
  ///
  /// A reading that comes to a position with the open elements an earlier
  /// one had there reads on as that one did, so it comes to a position the
  /// earlier one recorded within this many positions, and the records take
  /// this fraction of the positions read.
  static const int _recordEvery = 8;

  /// Some of the readings that came to each position, by the entry of their
  /// open elements, twice that plus one once they hold the picture.
  final Map<int, Map<int, (_PictureReading, int)>> _states =
      <int, Map<int, (_PictureReading, int)>>{};

  /// Steps the readings took outside [_index].
  int _work = 0;

  /// Steps the readings of the run took: tokens added, code units read, and
  /// positions and open elements looked up.
  int get debugSteps => _work + _index.read;

  /// The states the readings recorded: a position and the open elements a
  /// reading had there, and the elements above the fewest it had since it
  /// recorded before, at one position in [_recordEvery] it read.
  int get debugStates => _recorded;

  int _recorded = 0;

  /// The steps the readings' trails hold, at most as many as the entries.
  int get debugTrail => _trailed;

  int _trailed = 0;

  /// The lists of open element tags the readings and their analysis met.
  int get debugEntries => _stacks.length;

  /// The node the fragment from [start] to the end of the run gives, at
  /// [span].
  MarkdownInlineNode? parseAt(int start, SourceSpan span) {
    final _PictureSources? sources = _read(start).sources;
    return sources?.toNode(
      sanitizeUrls: _sanitizeUrls,
      imageUrlPolicy: _imageUrlPolicy,
      span: span,
    );
  }

  _PictureReading _read(int start) {
    final _PictureReading reading = _PictureReading(this);
    // A reading reads the children of the root and of its picture alone.
    final _HtmlTreeBuilder builder = _HtmlTreeBuilder(
      maxDepth: _maxDepth,
      resolveHtml: _resolveHtml,
      keptLevels: 2,
    );
    final List<_HtmlElement> stack = builder.stack;
    final List<_HtmlElement> elements = <_HtmlElement>[builder.root];
    final List<int> entries = <int>[0];
    final List<_HtmlToken> tokens = _tokenizer.tokens;
    int pos = start;
    // Positions this reading reads before it records the next one. No
    // other reading begins at its first.
    int unrecorded = 1;
    // The fewest open elements since the reading last recorded.
    int fewest = 1;
    reading:
    while (pos < html.length) {
      final _HtmlElement? picture = reading.picture;
      _work++;
      // A reading whose open elements have no entry reads every step.
      final int entry = entries.last;
      if (stack.length > 2 && entry != -1) {
        // No node is kept above the picture, so the steps up to the next
        // tag that changes the open elements read nothing the reading keeps.
        pos = _nextChange(pos, entry, full: stack.length >= _maxDepth);
      }
      // No child the picture can still get gives its node anything, or the
      // picture, or before it the root, gets no more children.
      if (pos > _lastSourceTag ||
          (entry != -1 && pos > _heldAfter(entry, picture == null ? 1 : 2))) {
        break;
      }
      final int state = entry * 2 + (picture == null ? 0 : 1);
      final (_PictureReading, int)? earlier = entry == -1
          ? null
          : _states[pos]?[state];
      if (earlier != null) {
        reading.end(pos);
        reading.join(earlier.$1, earlier.$2);
        return reading;
      }
      if (stack.length > 2 && entry != -1) {
        final int next = _follow(pos, reading, stack, elements, entries);
        if (next != pos) {
          pos = next;
          fewest = stack.length;
          continue;
        }
      }
      if (unrecorded == 0 && entry != -1 && _recorded < _recordCap) {
        (_states[pos] ??= <int, (_PictureReading, int)>{})[state] = (
          reading,
          picture?.children.length ?? 0,
        );
        _recorded++;
        if (fewest > 2 && stack.length > 2 && _recorded < _recordCap) {
          final _Aboves aboves = _aboves[pos] ??= _Aboves();
          final int size = stack.length - fewest;
          final int key = size * _hashPrime + _upperHash(entries, fewest - 1);
          if (!aboves.byKey.containsKey(key)) {
            final _Above above = _Above(
              reading,
              fewest - 1,
              entries[fewest - 1],
              stack.length,
              entries.last,
              reading.trailAt.length,
            );
            aboves.byKey[key] = above;
            if (!aboves.sizes.contains(size)) {
              aboves.sizes.add(size);
            }
            reading.open.add(above);
            _recorded++;
          }
        }
      }
      if (unrecorded == 0) {
        fewest = stack.length;
        unrecorded = _recordEvery;
      }
      unrecorded--;
      if (_stepNext[pos] == 0) {
        _step(pos);
      }
      final int before = entries.last;
      for (int t = _stepTokens[pos]; t < _stepTokensEnd[pos]; t++) {
        final int rootChildren = builder.root.children.length;
        builder.add(tokens[t]);
        _work++;
        if (reading.picture == null &&
            builder.root.children.length > rootChildren) {
          final _HtmlNode added = builder.root.children.last;
          if (added is _HtmlElement && added.tag == 'picture') {
            reading.picture = added;
          }
        }
        // The elements below the last one both lists share are the same.
        int shared = elements.length < stack.length
            ? elements.length
            : stack.length;
        while (!identical(elements[shared - 1], stack[shared - 1])) {
          _work++;
          shared--;
        }
        if (shared < fewest) {
          fewest = shared;
        }
        reading.close(shared, pos);
        elements.length = shared;
        entries.length = shared;
        for (int i = shared; i < stack.length; i++) {
          _work++;
          final _HtmlElement element = stack[i];
          elements.add(element);
          entries.add(_entryAbove(entries[i - 1], element.tag));
        }
        final _HtmlElement? held = reading.picture;
        if (held != null && (stack.length < 2 || !identical(stack[1], held))) {
          // The picture is closed, or opened no level.
          break reading;
        }
      }
      reading.reach(stack.length);
      if (entries.last != before && reading.open.isNotEmpty) {
        if (entries.last == -1 || _trailed >= _entryCap) {
          // The trail cannot hold the open elements from here.
          reading.end(pos);
        } else {
          reading.trailAt.add(pos);
          reading.trailEntry.add(entries.last);
          _trailed++;
        }
      }
      pos = _stepNext[pos];
    }
    reading.end(pos);
    reading.finish();
    return reading;
  }

  /// Some of the readings that came to each position with more open
  /// elements than the picture: the elements above the fewest each had
  /// since it recorded before.
  final Map<int, _Aboves> _aboves = <int, _Aboves>{};

  /// The powers of [_hashBase] modulo [_hashPrime], from the 0th up.
  final List<int> _powers = <int>[1];

  /// The hash of the tags of the elements above index [kept] of the open
  /// elements whose entries are [entries], as [_OpenTags.hash] reads them
  /// from the element above [kept].
  int _upperHash(List<int> entries, int kept) {
    final int size = entries.length - 1 - kept;
    while (_powers.length <= size) {
      _powers.add(_powers.last * _hashBase % _hashPrime);
    }
    final int hash =
        (_stacks[entries.last].hash -
            _stacks[entries[kept]].hash * _powers[size] % _hashPrime) %
        _hashPrime;
    return hash < 0 ? hash + _hashPrime : hash;
  }

  /// Where the reading at [pos] whose open elements are [stack] goes on to
  /// when an earlier reading came to [pos] with as many open elements, and
  /// with the elements above some index of the same tags: [pos] when none
  /// did.
  ///
  /// The tags above that index change as the earlier reading's did, and
  /// the elements at and below it stay, until a tag closes one of them, in
  /// the earlier reading or by the names and searches that close one in
  /// this one, or the earlier reading stopped. Up to there neither reading
  /// keeps a node, so this one takes the earlier one's elements above the
  /// index there, with [elements] and [entries] to match.
  int _follow(
    int pos,
    _PictureReading reading,
    List<_HtmlElement> stack,
    List<_HtmlElement> elements,
    List<int> entries,
  ) {
    final _Aboves? aboves = _aboves[pos];
    if (aboves == null) {
      return pos;
    }
    // The match that reads furthest.
    _Above? best;
    int bestKept = 0;
    int furthest = pos;
    for (final int size in aboves.sizes) {
      _work++;
      // The elements above the index are as many in both readings, so this
      // reading's index is as far below its last element.
      final int kept = stack.length - 1 - size;
      if (kept < 2) {
        continue;
      }
      final _Above? above =
          aboves.byKey[size * _hashPrime + _upperHash(entries, kept)];
      if (above == null || !_sameAbove(above, kept, stack)) {
        continue;
      }
      // With more or fewer elements below, the readings open the same
      // elements while neither holds as many as it can: the most the
      // earlier one held while the record was open bounds both.
      if (kept != above.index &&
          above.most + math.max(0, kept - above.index) >= _maxDepth) {
        continue;
      }
      // A tag that closes one of this reading's elements at or below the
      // index closes one of the earlier reading's too, and so ends what it
      // follows, unless its name or search closes none of the earlier one's:
      // those are looked up on their own.
      final int lower = entries[kept];
      final Set<String> closed = _closingNameSet(above.lower);
      final int until = _firstClosing(
        _chainAt(pos),
        pos,
        above.until,
        _closingNames(lower).where((String name) {
          _work++;
          return !closed.contains(name);
        }),
        _searchedRules(lower) & ~_searchedRules(above.lower),
      );
      if (until > furthest) {
        best = above;
        furthest = until;
        bestKept = kept;
      }
    }
    if (best == null) {
      return pos;
    }
    final int kept = bestKept;
    final int there =
        best.reading.entryBefore(furthest, best.trail) ?? best.entry;
    if (there == -1) {
      return pos;
    }
    final List<String> tags = <String>[];
    for (
      int at = there;
      _stacks[at].depth > best.index;
      at = _stacks[at].parent
    ) {
      _work++;
      tags.add(_stacks[at].tag);
    }
    // A record of this reading whose index is at or below the one followed
    // goes on through what it follows: no tag closes those elements there.
    reading.close(kept + 1, pos);
    reading.reach(best.most + kept - best.index);
    if (reading.open.isNotEmpty && _trailed >= _entryCap) {
      reading.end(pos);
    }
    if (reading.open.isNotEmpty) {
      _trailed++;
      reading.trailAt.add(pos);
      reading.trailEntry.add(-1 - reading.followed.length);
      reading.followed.add((best, entries[kept], furthest));
    }
    stack.length = kept + 1;
    elements.length = kept + 1;
    entries.length = kept + 1;
    for (int i = tags.length - 1; i >= 0; i--) {
      _work++;
      final _HtmlElement element = _HtmlElement(
        tags[i],
        const <String, String>{},
      );
      stack.add(element);
      elements.add(element);
      entries.add(_entryAbove(entries.last, element.tag));
    }
    return furthest;
  }

  /// Whether the tags of [stack] above [kept] are those of [above] above
  /// its index.
  bool _sameAbove(_Above above, int kept, List<_HtmlElement> stack) {
    int at = above.entry;
    for (int i = stack.length - 1; i > kept; i--) {
      _work++;
      if (stack[i].tag != _stacks[at].tag) {
        return false;
      }
      at = _stacks[at].parent;
    }
    return true;
  }

  /// Where the last tag begins that can open an `<img>` or `<source>`, the
  /// only children of a picture that give its node anything, or -1.
  late final int _lastSourceTag = () {
    _work += html.length;
    for (
      int lt = html.lastIndexOf('<');
      lt != -1;
      lt = lt == 0 ? -1 : html.lastIndexOf('<', lt - 1)
    ) {
      for (final String name in const <String>['img', 'source']) {
        final int end = lt + 1 + name.length;
        if (_matchesAsciiIgnoreCase(html, lt + 1, name) &&
            (end == html.length || !_isTagNameChar(html.codeUnitAt(end)))) {
          return lt;
        }
      }
    }
    return -1;
  }();

  /// The chain of steps each position read from lies on, or -1.
  late final Int32List _chainOf = Int32List(html.length)
    ..fillRange(0, html.length, -1);
  final List<_TagChain> _chains = <_TagChain>[];

  /// For each position a chain lists, the first position from it on the
  /// chain where a step reads an opening tag that adds an element, and where
  /// a step reads a closing tag or an opening tag that searches the open
  /// elements; the length of the text when there is none.
  late final Int32List _nextOpening = Int32List(html.length);
  late final Int32List _nextSearching = Int32List(html.length);

  /// The chain of steps from [pos], listed from there to the first position
  /// a chain already lists.
  int _chainAt(int pos) {
    final int known = _chainOf[pos];
    if (known != -1) {
      return known;
    }
    final int id = _chains.length;
    final _TagChain chain = _TagChain();
    _chains.add(chain);
    final List<int> listed = <int>[];
    int at = pos;
    while (at < html.length && _chainOf[at] == -1) {
      _work++;
      _chainOf[at] = id;
      listed.add(at);
      if (_stepNext[at] == 0) {
        _step(at);
      }
      final _HtmlToken? tag = _tagAt(at);
      if (tag != null && tag.kind == _HtmlTokenKind.openTag) {
        if (!tag.selfClosing) {
          _nextOpening[at] = at;
        }
        final int searches = _closeRuleListIndex(
          _openingCloseRulesOf(tag.name, resolveHtml: _resolveHtml),
        );
        if (searches != -1) {
          _nextSearching[at] = at;
          (chain.searching[searches] ??= <int>[]).add(at);
        }
      } else if (tag != null) {
        _nextSearching[at] = at;
        (chain.closing[tag.name] ??= <int>[]).add(at);
      }
      at = _stepNext[at];
    }
    chain.end = at;
    chain.next = at < html.length ? _chainOf[at] : -1;
    int opening = at < html.length ? _nextOpening[at] : html.length;
    int searching = at < html.length ? _nextSearching[at] : html.length;
    for (int i = listed.length - 1; i >= 0; i--) {
      _work++;
      final int step = listed[i];
      if (_nextOpening[step] != step) {
        _nextOpening[step] = opening;
      }
      opening = _nextOpening[step];
      if (_nextSearching[step] != step) {
        _nextSearching[step] = searching;
      }
      searching = _nextSearching[step];
    }
    return id;
  }

  /// The tag the step from [pos] reads, or null: a step reads at most one,
  /// after the text before it.
  _HtmlToken? _tagAt(int pos) {
    final int end = _stepTokensEnd[pos];
    if (end == _stepTokens[pos]) {
      return null;
    }
    final _HtmlToken last = _tokenizer.tokens[end - 1];
    return last.kind == _HtmlTokenKind.text ? null : last;
  }

  /// The first position from [pos] on the chain [chain] that [list] gives
  /// for a chain, or the length of the text.
  int _firstOf(int chain, int pos, List<int>? Function(_TagChain) list) {
    for (int at = chain, from = pos; ;) {
      _work++;
      final _TagChain listed = _chains[at];
      final List<int>? positions = list(listed);
      if (positions != null && positions.isNotEmpty && positions.last >= from) {
        int low = 0;
        int high = positions.length - 1;
        while (low < high) {
          _work++;
          final int middle = (low + high) >> 1;
          if (positions[middle] < from) {
            low = middle + 1;
          } else {
            high = middle;
          }
        }
        return positions[low];
      }
      if (listed.next == -1) {
        return html.length;
      }
      from = listed.end;
      at = listed.next;
    }
  }

  /// Whether the tag the step from [pos] reads closes an element of
  /// [entry].
  bool _closesIn(int pos, int entry) {
    final _HtmlToken tag = _tagAt(pos)!;
    if (tag.kind == _HtmlTokenKind.closeTag) {
      return _closingNameSet(entry).contains(tag.name);
    }
    final int list = _closeRuleListIndex(
      _openingCloseRulesOf(tag.name, resolveHtml: _resolveHtml),
    );
    return list != -1 && _searchedRules(entry) & _closeRuleListBits[list] != 0;
  }

  /// The first position from [pos] where a step reads a tag that changes
  /// the open elements of [entry], [full] when no opening tag can add one:
  /// an opening tag that adds one, or a closing tag or an opening tag's
  /// search that closes one.
  int _nextChange(int pos, int entry, {required bool full}) {
    final int chain = _chainAt(pos);
    final int next = full ? html.length : _nextOpening[pos];
    final int searching = _nextSearching[pos];
    if (searching >= next) {
      return next;
    }
    if (_closesIn(searching, entry)) {
      return searching;
    }
    // A tag that closes nothing comes first: each name and list of searches
    // that closes an element is looked up on its own.
    return _firstClosing(
      chain,
      pos,
      next,
      _closingNames(entry),
      _searchedRules(entry),
    );
  }

  /// The first position from [pos] on the chain [chain], before [bound],
  /// where a step reads a closing tag of one of [names] or an opening tag
  /// with one of the searches [rules] has a bit for; [bound] when there is
  /// none.
  int _firstClosing(
    int chain,
    int pos,
    int bound,
    Iterable<String> names,
    int rules,
  ) {
    int first = bound;
    for (final String name in names) {
      first = math.min(
        first,
        _firstOf(chain, pos, (_TagChain listed) => listed.closing[name]),
      );
    }
    for (int list = 0; list < _closeRuleLists.length; list++) {
      if (rules & _closeRuleListBits[list] != 0) {
        first = math.min(
          first,
          _firstOf(chain, pos, (_TagChain listed) => listed.searching[list]),
        );
      }
    }
    return first;
  }

  /// The names of the closing tags that close an element of [entry]: the
  /// name of its last element, and each name that closes one of the entry
  /// below unless the last element stops its search.
  List<String> _closingNames(int entry) {
    final List<int> pending = <int>[];
    for (int at = entry; _stacks[at].closingNames == null;) {
      pending.add(at);
      at = _stacks[at].parent;
    }
    for (int i = pending.length - 1; i >= 0; i--) {
      final _OpenTags open = _stacks[pending[i]];
      final List<String> below = _stacks[open.parent].closingNames!;
      final List<String> names = <String>[open.tag];
      for (final String name in below) {
        _work++;
        if (name != open.tag && !_closingTagStops(name).contains(open.tag)) {
          names.add(name);
        }
      }
      open.closingNames = names;
    }
    return _stacks[entry].closingNames!;
  }

  /// [_closingNames] of [entry] as a set.
  Set<String> _closingNameSet(int entry) =>
      _stacks[entry].closingNameSet ??= _closingNames(entry).toSet();

  /// A bit for each search of [_closeRules] that closes an element of
  /// [entry] ([_searched]).
  int _searchedRules(int entry) {
    final _OpenTags open = _stacks[entry];
    if (open.searchedRules == -1) {
      final Int32List closes = _searched(entry);
      int bits = 0;
      for (int r = 0; r < closes.length; r++) {
        if (closes[r] != -1) {
          bits |= 1 << r;
        }
      }
      _work += closes.length;
      open.searchedRules = bits;
    }
    return open.searchedRules;
  }

  void _step(int pos) {
    _stepTokens[pos] = _tokenizer.tokens.length;
    final int passed = _index.passed;
    final int next = _tokenizer.step(pos);
    _work += 1 + next - pos - (_index.passed - passed);
    _stepTokensEnd[pos] = _tokenizer.tokens.length;
    _stepNext[pos] = next;
  }

  /// The entry of the open elements of [below] with one more of [tag] above
  /// them, or -1 once [_entryCap] entries are interned or for no [below].
  int _entryAbove(int below, String tag) {
    if (below == -1) {
      return -1;
    }
    final Map<int, int> byBelow = _above[tag] ??= <int, int>{};
    final int? known = byBelow[below];
    if (known != null) {
      return known;
    }
    if (_stacks.length >= _entryCap) {
      return -1;
    }
    return byBelow[below] = () {
      _work++;
      _stacks.add(
        _OpenTags(
          below,
          tag,
          _stacks[below].depth + 1,
          (_stacks[below].hash * _hashBase + tag.hashCode % _hashPrime) %
              _hashPrime,
        ),
      );
      return _stacks.length - 1;
    }();
  }

  /// The last position where a tag begins that can lead to a child of the
  /// element at index `lowest - 1` of the open elements of [entry], or the
  /// length of the text while that element is the last one: past it, that
  /// element holds every child it gets.
  ///
  /// That element gets a child only once a tag closes the element at index
  /// [lowest]: a closing tag of its name, or an opening tag whose search
  /// comes to it ([_HtmlCloseRule]). So each search a tag left in the text
  /// can make is followed over these elements: one that closes the element
  /// at [lowest] leads to a child at once; one that closes a higher element
  /// leaves the elements below it, with the element the tag opens in its
  /// place when it opens one, and leads to a child wherever those elements
  /// lead to one after it; and one that stops at or passes every element
  /// from [lowest] up changes none of them. Replacing the last element by
  /// another of the same depth can lead back to it, so those entries take
  /// the least positions that hold for all of them.
  int _heldAfter(int entry, int lowest) {
    final _OpenTags open = _stacks[entry];
    final int known = open.heldAfter(lowest);
    if (known != _OpenTags.unknown) {
      return known;
    }
    if (open.depth < lowest) {
      open.hold(lowest, html.length);
      return html.length;
    }
    final Map<int, int> group = <int, int>{entry: -1};
    for (bool changed = true; changed;) {
      changed = false;
      final int size = group.length;
      for (final int member in group.keys.toList()) {
        final int reach = _reachFrom(member, lowest, group);
        if (reach > group[member]!) {
          group[member] = reach;
          changed = true;
        }
      }
      changed = changed || group.length != size;
    }
    group.forEach((int member, int reach) {
      _stacks[member].hold(lowest, reach);
    });
    return group[entry]!;
  }

  /// [_heldAfter] for [entry], with the entries of its depth in [group] at
  /// their positions so far; an entry of that depth not yet known joins the
  /// group.
  int _reachFrom(int entry, int lowest, Map<int, int> group) {
    final _HtmlTagIndex tags = _tags;
    final int depth = _stacks[entry].depth;
    int reach = -1;
    // Where the open elements lead after a tag at or before [last] leaves
    // those of [kept], the tag [opened] after them if set.
    void leave(int last, int kept, String? opened) {
      if (last <= reach) {
        return;
      }
      final int next = opened == null ? kept : _entryAbove(kept, opened);
      if (next == -1) {
        // With no entry to follow it on, the change may lead to a child.
        reach = math.max(reach, last);
        return;
      }
      if (next == entry) {
        return;
      }
      final int after;
      if (_stacks[next].depth == depth) {
        final int known = _stacks[next].heldAfter(lowest);
        after = known != _OpenTags.unknown ? known : (group[next] ??= -1);
      } else {
        after = _heldAfter(next, lowest);
      }
      reach = math.max(reach, math.min(last, after));
    }

    for (final _HtmlOpeners openers in tags.openers) {
      final List<int> rules = openers.rules;
      // The first search acts on these elements, or a higher element stops
      // it and only the second one comes to them.
      for (int first = 0; first < rules.length; first++) {
        int kept = entry;
        bool closesLowest = false;
        for (int r = first; r < rules.length; r++) {
          _work++;
          final int closed = _searched(kept)[rules[r]];
          if (closed == -1) {
            continue;
          }
          final int at = _stacks[closed].depth;
          if (at == lowest) {
            closesLowest = true;
            break;
          }
          if (at > lowest) {
            kept = _stacks[closed].parent;
          }
        }
        if (closesLowest) {
          reach = math.max(reach, openers.last);
        } else if (kept != entry) {
          for (final (String name, int opening, int closing) in openers.names) {
            if (opening >= 0) {
              leave(opening, kept, name);
            }
            if (closing >= 0) {
              leave(closing, kept, null);
            }
          }
        }
      }
    }
    // A closing tag closes the highest element of its name, unless an
    // element it stops at is higher.
    final Set<String> higher = <String>{};
    for (int at = entry; _stacks[at].depth >= lowest; at = _stacks[at].parent) {
      _work++;
      final _OpenTags element = _stacks[at];
      final String tag = element.tag;
      final int last = tags.lastClose(tag);
      if (last > reach &&
          !higher.contains(tag) &&
          !_closingTagStops(tag).any(higher.contains)) {
        if (element.depth == lowest) {
          reach = math.max(reach, last);
        } else {
          leave(last, element.parent, null);
        }
      }
      higher.add(tag);
    }
    return reach;
  }

  /// For each search of [_closeRules] from the last element of
  /// [entry] down, the entry whose last element it closes, or -1 when it
  /// closes none.
  Int32List _searched(int entry) {
    final Int32List? known = _stacks[entry].closes;
    if (known != null) {
      return known;
    }
    final List<_HtmlCloseRule> rules = _closeRules;
    // The entries whose searches are not yet known, the highest first.
    final List<int> pending = <int>[];
    for (int at = entry; at != -1 && _stacks[at].closes == null;) {
      pending.add(at);
      at = _stacks[at].parent;
    }
    for (int i = pending.length - 1; i >= 0; i--) {
      final int at = pending[i];
      final _OpenTags open = _stacks[at];
      final Int32List closes = open.closes = Int32List(rules.length);
      for (int r = 0; r < rules.length; r++) {
        closes[r] = rules[r].targets.contains(open.tag)
            ? at
            : rules[r].stopAt.contains(open.tag) || open.parent == -1
            ? -1
            : _stacks[open.parent].closes![r];
      }
      _work += 1 + rules.length;
    }
    return _stacks[entry].closes!;
  }
}

/// An entry of the open elements of a reading: the tags of a list of open
/// elements, the root first, interned as the last tag above the entry of
/// the elements below it.
final class _OpenTags {
  _OpenTags(this.parent, this.tag, this.depth, this.hash);

  /// A position of [heldAfter] not yet known.
  static const int unknown = -2;

  /// The entry of the elements below the last one, or -1 for the root.
  final int parent;

  /// The tag of the last element.
  final String tag;

  /// The index of the last element; the root alone is 0.
  final int depth;

  /// A hash of the tags from the root up, each the one below times
  /// [_hashBase] plus the last tag's, modulo [_hashPrime].
  final int hash;

  int _heldAfterRoot = unknown;
  int _heldAfterPicture = unknown;

  /// [InlinePictureRun._heldAfter] for the element at index `lowest - 1`,
  /// or [unknown].
  int heldAfter(int lowest) => lowest == 1 ? _heldAfterRoot : _heldAfterPicture;

  /// Records [InlinePictureRun._heldAfter] for the element at index
  /// `lowest - 1`.
  void hold(int lowest, int position) {
    if (lowest == 1) {
      _heldAfterRoot = position;
    } else {
      _heldAfterPicture = position;
    }
  }

  /// [InlinePictureRun._searched], once known.
  Int32List? closes;

  /// [InlinePictureRun._closingNames], once known; none for the root, which
  /// no search reads.
  late List<String>? closingNames = parent == -1 ? const <String>[] : null;

  /// [InlinePictureRun._closingNameSet], once known.
  Set<String>? closingNameSet;

  /// [InlinePictureRun._searchedRules], once known, or -1.
  int searchedRules = -1;
}

/// The steps from a position, listed by the tags they read, up to the
/// first position another chain lists, where this one goes on as that one.
///
/// The steps from a position are the same for every reading that comes to
/// it, so the readings of a run take their steps along chains that join
/// where two come to one position.
final class _TagChain {
  /// The first position past the steps listed here.
  int end = 0;

  /// The chain that lists the steps from [end], or -1 at the end of the
  /// text.
  int next = -1;

  /// Where a step reads an opening tag, by its searches in
  /// [_closeRuleLists].
  final List<List<int>?> searching = List<List<int>?>.filled(
    _closeRuleLists.length,
    null,
  );

  /// Where a step reads a closing tag, by its name.
  final Map<String, List<int>> closing = <String, List<int>>{};
}

/// The records of the readings that came to one position: by the number
/// of elements above their index and the hash of their tags.
final class _Aboves {
  /// The numbers of elements above the index the records hold.
  final List<int> sizes = <int>[];

  /// The records by their number of elements above the index times
  /// [_hashPrime] plus the hash of their tags.
  final Map<int, _Above> byKey = <int, _Above>{};
}

/// The prime and base of [_OpenTags.hash]; products of the two stay within
/// the integers a double holds exactly.
const int _hashPrime = 33554393;
const int _hashBase = 1048573;

/// A reading's open elements above [index] at a position it came to, kept
/// until a tag closes one at or below [index], or the reading stops.
final class _Above {
  _Above(
    this.reading,
    this.index,
    this.lower,
    this.depth,
    this.entry,
    this.trail,
  ) : most = depth;

  final _PictureReading reading;

  /// The index of the highest element the part above leaves out.
  final int index;

  /// The entry of the elements through [index].
  final int lower;

  /// The number of open elements.
  final int depth;

  /// The entry of the open elements.
  final int entry;

  /// The length of the reading's trail when it came there.
  final int trail;

  /// The first position from which a step closed an element at or below
  /// [index], or the reading read no further.
  int until = -1;

  /// The most open elements the reading had from there to [until].
  int most;
}

/// Each list of searches [_openingTagCloseRules] holds, once.
final List<List<_HtmlCloseRule>> _closeRuleLists = () {
  final List<List<_HtmlCloseRule>> lists = <List<_HtmlCloseRule>>[];
  for (final List<_HtmlCloseRule> rules in _openingTagCloseRules.values) {
    if (!lists.any((List<_HtmlCloseRule> list) => identical(list, rules))) {
      lists.add(rules);
    }
  }
  return lists;
}();

/// Each search [_closeRuleLists] holds, once.
final List<_HtmlCloseRule> _closeRules =
    <_HtmlCloseRule>[
      for (final List<_HtmlCloseRule> rules in _closeRuleLists) ...rules,
    ].fold(<_HtmlCloseRule>[], (
      List<_HtmlCloseRule> rules,
      _HtmlCloseRule rule,
    ) {
      if (!rules.any((_HtmlCloseRule known) => identical(known, rule))) {
        rules.add(rule);
      }
      return rules;
    });

/// For each list of [_closeRuleLists], a bit for each of its searches in
/// [_closeRules].
final List<int> _closeRuleListBits = <int>[
  for (final List<_HtmlCloseRule> rules in _closeRuleLists)
    rules.fold(
      0,
      (int bits, _HtmlCloseRule rule) =>
          bits |
          1 <<
              _closeRules.indexWhere(
                (_HtmlCloseRule known) => identical(known, rule),
              ),
    ),
];

/// The index of [rules] in [_closeRuleLists], or -1 for no searches.
int _closeRuleListIndex(List<_HtmlCloseRule> rules) => rules.isEmpty
    ? -1
    : _closeRuleLists.indexWhere(
        (List<_HtmlCloseRule> list) => identical(list, rules),
      );

/// The opening tags of one list of searches ([_openingTagCloseRules]) that
/// begin in a text: by name, where the last one begins that opens its
/// element and where the last one begins that may close it at once, or -1.
final class _HtmlOpeners {
  _HtmlOpeners(this.rules);

  /// The searches, by their index in [_closeRules].
  final List<int> rules;
  final List<(String, int, int)> names = <(String, int, int)>[];

  /// Where the last of them begins.
  int last = -1;
}

/// Where the tags of an HTML text that can close an element begin.
///
/// A tag reads as a token only where a reading of the text comes to it, so
/// each tag the text could hold is counted wherever it begins: an opening
/// tag, and a closing tag unless it ends the text, as no token after it can
/// add a child.
final class _HtmlTagIndex {
  _HtmlTagIndex(
    String html,
    _HtmlScanIndex index, {
    required bool resolveHtml,
  }) {
    final Map<String, int> lastOpen = <String, int>{};
    final Map<String, int> lastSelfClosing = <String, int>{};
    final int len = html.length;
    for (int lt = html.indexOf('<'); lt != -1; lt = html.indexOf('<', lt + 1)) {
      final bool closing = lt + 1 < len && html.codeUnitAt(lt + 1) == 0x2F;
      final int nameStart = closing ? lt + 2 : lt + 1;
      if (nameStart >= len || !_isAsciiAlpha(html.codeUnitAt(nameStart))) {
        continue;
      }
      int nameEnd = nameStart + 1;
      while (nameEnd < len && _isTagNameChar(html.codeUnitAt(nameEnd))) {
        nameEnd++;
      }
      final String name = html.substring(nameStart, nameEnd).toLowerCase();
      final int gt = index.find('>', nameEnd);
      if (closing) {
        if (gt != -1 && gt != len - 1) {
          _lastClose[name] = lt;
        }
        continue;
      }
      lastOpen[name] = lt;
      if (gt == -1) {
        continue;
      }
      // Without a quote before it the first `>` ends the tag, and a `/`
      // before it may close the element at once.
      final int doubleQuote = index.find('"', nameEnd);
      final int singleQuote = index.find("'", nameEnd);
      if (html.codeUnitAt(gt - 1) == 0x2F ||
          (doubleQuote != -1 && doubleQuote < gt) ||
          (singleQuote != -1 && singleQuote < gt)) {
        lastSelfClosing[name] = lt;
      }
    }
    index.read += len;
    final Map<List<_HtmlCloseRule>, _HtmlOpeners> byRules =
        Map<List<_HtmlCloseRule>, _HtmlOpeners>.identity();
    lastOpen.forEach((String name, int last) {
      final List<_HtmlCloseRule> rules = _openingCloseRulesOf(
        name,
        resolveHtml: resolveHtml,
      );
      if (rules.isEmpty) {
        return;
      }
      final _HtmlOpeners openers = byRules[rules] ??= _HtmlOpeners(<int>[
        for (final _HtmlCloseRule rule in rules)
          _closeRules.indexWhere(
            (_HtmlCloseRule known) => identical(known, rule),
          ),
      ]);
      final bool isVoid = _voidHtmlTags.contains(name);
      openers.names.add((
        name,
        isVoid ? -1 : last,
        isVoid ? last : lastSelfClosing[name] ?? -1,
      ));
      openers.last = math.max(openers.last, last);
    });
    openers = byRules.values.toList();
  }

  final Map<String, int> _lastClose = <String, int>{};

  /// The opening tags that search the open elements, by their searches.
  late final List<_HtmlOpeners> openers;

  /// Where the last closing tag of [tag] begins, or -1.
  int lastClose(String tag) => _lastClose[tag] ?? -1;
}

/// One reading of an [InlinePictureRun] from an opener: the first picture
/// element at its top, and the children that picture gets.
final class _PictureReading {
  _PictureReading(this.run);

  final InlinePictureRun run;

  /// The records of this reading's elements above an index that no tag
  /// has closed yet, the lowest index first.
  final List<_Above> open = <_Above>[];

  /// Where a step changed the open elements while a record was open, and
  /// the entry of the open elements after it, or where the reading
  /// followed another and -1 minus the index of that in [followed].
  final List<int> trailAt = <int>[];
  final List<int> trailEntry = <int>[];

  /// What the reading followed where its trail holds -1 minus the index
  /// here: the record, the entry of the reading's elements through its
  /// index, and where the reading went on to.
  final List<(_Above, int, int)> followed = <(_Above, int, int)>[];

  /// Ends the records whose elements at or below their index a step at
  /// [pos] closed, leaving [kept] open elements.
  void close(int kept, int pos) {
    while (open.isNotEmpty && open.last.index >= kept) {
      final _Above above = open.removeLast()..until = pos;
      if (open.isNotEmpty && above.most > open.last.most) {
        // The record below was open for all this one was.
        open.last.most = above.most;
      }
    }
  }

  /// Notes that the reading had [depth] open elements.
  void reach(int depth) {
    if (open.isNotEmpty && depth > open.last.most) {
      open.last.most = depth;
    }
  }

  /// Ends every open record where the reading stops reading at [pos].
  void end(int pos) {
    close(0, pos);
  }

  /// The index in the trail of the first step from [from] on that begins at
  /// or after [pos].
  int _stepsBefore(int pos, int from) {
    int low = from;
    int high = trailAt.length;
    while (low < high) {
      run._work++;
      final int middle = (low + high) >> 1;
      if (trailAt[middle] < pos) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  /// The entry of the open elements before the step at [pos], from the
  /// trail from [from] on, null when no step changed them there, or -1 when
  /// the entries the run holds leave none for them.
  int? entryBefore(int pos, int from) {
    // Where the reading followed another, the elements above the index it
    // followed are the other's up to where it went on to, on the reading's
    // own elements through that index.
    final List<(_Above, int)> followedAbove = <(_Above, int)>[];
    _PictureReading reading = this;
    int at = pos;
    int start = from;
    int entry;
    while (true) {
      final int steps = reading._stepsBefore(at, start);
      if (steps == start) {
        if (followedAbove.isEmpty) {
          return null;
        }
        entry = followedAbove.last.$1.entry;
        break;
      }
      final int step = reading.trailEntry[steps - 1];
      if (step >= 0) {
        entry = step;
        break;
      }
      final (_Above above, int lower, int until) = reading.followed[-1 - step];
      followedAbove.add((above, lower));
      at = math.min(at, until);
      start = above.trail;
      reading = above.reading;
    }
    for (int i = followedAbove.length - 1; i >= 0; i--) {
      final (_Above above, int lower) = followedAbove[i];
      final List<String> tags = <String>[];
      for (
        int at = entry;
        run._stacks[at].depth > above.index;
        at = run._stacks[at].parent
      ) {
        run._work++;
        tags.add(run._stacks[at].tag);
      }
      entry = lower;
      for (int t = tags.length - 1; t >= 0 && entry != -1; t--) {
        entry = run._entryAbove(entry, tags[t]);
      }
      if (entry == -1) {
        return -1;
      }
    }
    return entry;
  }

  /// The first picture element at the top of the fragment, once read.
  _HtmlElement? picture;

  /// What the children of [picture] give, once the reading has ended, or
  /// null when the fragment has no picture at its top.
  _PictureSources? sources;

  /// What the children [picture] gets after the reading stopped give.
  _PictureSources _rest = _PictureSources.none;

  /// What the children of [picture] give from each index, from the last.
  List<_PictureSources>? _from;

  /// Ends the reading at the end of the fragment, or where its picture
  /// closed.
  void finish() {
    final _HtmlElement? picture = this.picture;
    sources = picture == null ? null : _sourcesFrom(0);
  }

  /// Ends the reading where it came to the open elements [earlier] had
  /// when its picture held [index] children, or, before either read a
  /// picture, where [earlier] read the same.
  void join(_PictureReading earlier, int index) {
    if (picture == null) {
      sources = earlier.sources;
      return;
    }
    _rest = earlier._sourcesFrom(index);
    sources = _sourcesFrom(0);
  }

  _PictureSources _sourcesFrom(int index) {
    final List<_HtmlNode> children = picture!.children;
    final List<_PictureSources> from = _from ??= () {
      final List<_PictureSources> sums = List<_PictureSources>.filled(
        children.length + 1,
        _rest,
      );
      for (int i = children.length - 1; i >= 0; i--) {
        sums[i] = sums[i + 1].after(
          children[i],
          sanitizeUrls: run._sanitizeUrls,
          imageUrlPolicy: run._imageUrlPolicy,
        );
      }
      run._work += children.length + 1;
      return sums;
    }();
    return from[index];
  }
}

String _extractPlainTextFromTokens(List<_HtmlToken> tokens) {
  StringBuffer? out;
  for (int i = 0; i < tokens.length; i++) {
    final _HtmlToken token = tokens[i];
    if (token.kind == _HtmlTokenKind.text) {
      (out ??= StringBuffer()).write(decodeHtmlEntities(token.rawText));
    }
  }
  return out == null ? '' : out.toString().trim();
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
  }) : super.open();

  const _SpannedHtmlToken.close(
    super.name, {
    required this.startOffset,
    required this.endOffset,
    required this.startLineDelta,
    required this.endLineDelta,
  }) : super.close();

  const _SpannedHtmlToken.text(
    super.rawText, {
    required this.startOffset,
    required this.endOffset,
    required this.startLineDelta,
    required this.endLineDelta,
  }) : super.text();

  @override
  final int startOffset;
  @override
  final int endOffset;
  @override
  final int startLineDelta;
  @override
  final int endLineDelta;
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

bool _isDangerousTag(String tag, {required bool resolveHtml}) =>
    _dangerousVoidTags.contains(tag) ||
    _dangerousRawTextTags.contains(tag) ||
    _isDangerousContainerTag(tag, resolveHtml: resolveHtml);

bool _isAsciiWhitespace(int cu) =>
    cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0C || cu == 0x0D;

bool _isAsciiAlpha(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

bool _isTagNameChar(int cu) =>
    _isAsciiAlpha(cu) || _isAsciiDigit(cu) || cu == 0x2D || cu == 0x3A;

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
  bool trackSpans = false,
}) {
  final _HtmlTokenizer tokenizer = _HtmlTokenizer(
    html,
    resolveHtml: resolveHtml,
    trackSpans: trackSpans,
  );
  int pos = 0;
  while (pos < html.length) {
    pos = tokenizer.step(pos);
  }
  return tokenizer.tokens;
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
    required this.trackSpans,
    this.index,
  });

  final String html;
  final bool resolveHtml;
  final bool trackSpans;

  /// Answers the searches that can read on to the end of [html], when set.
  final _HtmlScanIndex? index;

  /// The tokens read so far.
  final List<_HtmlToken> tokens = <_HtmlToken>[];

  int _line = 0;

  int _indexOf(String pattern, int from) =>
      index?.indexOf(pattern, from) ?? html.indexOf(pattern, from);

  /// Reads the construct at [pos] into [tokens] and answers where the next
  /// one begins, or the length of [html] when none does.
  int step(int pos) {
    final int len = html.length;
    final int lt = html.indexOf('<', pos);
    if (lt == -1) {
      final int endLine = trackSpans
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
      final int endLine = trackSpans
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
      if (trackSpans) {
        _line = endLine;
      }
      pos = lt;
    }

    if (pos + 1 >= len) {
      tokens.add(_strayLessThanToken(trackSpans, pos, len, _line));
      return len;
    }

    // HTML comment (`<!-- ... -->`, or unclosed to EOF).
    if (html.startsWith('<!--', pos)) {
      final int endComment = _indexOf('-->', pos + 4);
      if (endComment == -1) {
        return len;
      }
      final int nextPos = endComment + 3;
      if (trackSpans) {
        _line += _countNewlinesInRange(html, pos, nextPos);
      }
      return nextPos;
    }

    final int nextCu = html.codeUnitAt(pos + 1);

    // Declarations / processing instructions (`<!...>`, `<?...>`).
    if (nextCu == 0x21 || nextCu == 0x3F) {
      final int gt = _indexOf('>', pos + 2);
      if (gt == -1) {
        return len;
      }
      final int nextPos = gt + 1;
      if (trackSpans) {
        _line += _countNewlinesInRange(html, pos, nextPos);
      }
      return nextPos;
    }

    // Closing tag (`</tag>`).
    if (nextCu == 0x2F) {
      if (pos + 2 >= len || !_isAsciiAlpha(html.codeUnitAt(pos + 2))) {
        tokens.add(_strayLessThanToken(trackSpans, pos, pos + 1, _line));
        return pos + 1;
      }
      int nameEnd = pos + 3;
      while (nameEnd < len && _isTagNameChar(html.codeUnitAt(nameEnd))) {
        nameEnd++;
      }
      int scan = nameEnd;
      while (scan < len && _isAsciiWhitespace(html.codeUnitAt(scan))) {
        scan++;
      }
      final int gt = _indexOf('>', scan);
      if (gt == -1) {
        final int endLine = trackSpans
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
      final int nextPos = gt + 1;
      final int endLine = trackSpans
          ? _line + _countNewlinesInRange(html, pos, nextPos)
          : 0;
      final String tagName = html.substring(pos + 2, nameEnd).toLowerCase();
      if (!_isDangerousTag(tagName, resolveHtml: resolveHtml)) {
        tokens.add(
          trackSpans
              ? _SpannedHtmlToken.close(
                  tagName,
                  startOffset: pos,
                  endOffset: nextPos,
                  startLineDelta: _line,
                  endLineDelta: endLine,
                )
              : _HtmlToken.close(tagName),
        );
      }
      if (trackSpans) {
        _line = endLine;
      }
      return nextPos;
    }

    // Opening tag (`<tag ...>`).
    if (!_isAsciiAlpha(nextCu)) {
      tokens.add(_strayLessThanToken(trackSpans, pos, pos + 1, _line));
      return pos + 1;
    }

    int nameEnd = pos + 2;
    while (nameEnd < len && _isTagNameChar(html.codeUnitAt(nameEnd))) {
      nameEnd++;
    }
    if (nameEnd < len) {
      final int afterCu = html.codeUnitAt(nameEnd);
      if (!_isAsciiWhitespace(afterCu) && afterCu != 0x3E && afterCu != 0x2F) {
        tokens.add(_strayLessThanToken(trackSpans, pos, pos + 1, _line));
        return pos + 1;
      }
    }

    final String tagName = html.substring(pos + 1, nameEnd).toLowerCase();
    final Map<String, String> attrs = <String, String>{};
    bool selfClosing = false;
    int? tagEnd;
    // With no `>` ahead the tag has no end.
    int i = index?.endIfAbsent('>', nameEnd) ?? nameEnd;

    while (i < len) {
      while (i < len && _isAsciiWhitespace(html.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) {
        break;
      }
      final int cu = html.codeUnitAt(i);
      if (cu == 0x3E) {
        tagEnd = i + 1;
        break;
      }
      if (cu == 0x2F) {
        if (i + 1 < len && html.codeUnitAt(i + 1) == 0x3E) {
          selfClosing = true;
          tagEnd = i + 2;
          break;
        }
        i++;
        continue;
      }
      final int attrStart = i;
      while (i < len) {
        final int c = html.codeUnitAt(i);
        if (_isAsciiWhitespace(c) || c == 0x3D || c == 0x3E || c == 0x2F) {
          break;
        }
        i++;
      }
      if (i == attrStart) {
        i++;
        continue;
      }
      final String attrName = html.substring(attrStart, i).toLowerCase();
      while (i < len && _isAsciiWhitespace(html.codeUnitAt(i))) {
        i++;
      }
      String attrValue = '';
      if (i < len && html.codeUnitAt(i) == 0x3D) {
        i++;
        while (i < len && _isAsciiWhitespace(html.codeUnitAt(i))) {
          i++;
        }
        if (i < len) {
          final int q = html.codeUnitAt(i);
          if (q == 0x22 || q == 0x27) {
            i++;
            final int valStart = i;
            final _HtmlScanIndex? index = this.index;
            if (index != null) {
              i = index.find(q == 0x22 ? '"' : "'", i);
              if (i == -1) {
                // The value, and the tag with it, has no end.
                break;
              }
            } else {
              while (i < len && html.codeUnitAt(i) != q) {
                i++;
              }
            }
            attrValue = decodeHtmlEntities(html.substring(valStart, i));
            if (i < len && html.codeUnitAt(i) == q) {
              i++;
            }
          } else {
            final int valStart = i;
            while (i < len) {
              final int c = html.codeUnitAt(i);
              if (_isAsciiWhitespace(c) || c == 0x3E) {
                break;
              }
              i++;
            }
            attrValue = decodeHtmlEntities(html.substring(valStart, i));
          }
        }
      }
      if (!attrs.containsKey(attrName)) {
        attrs[attrName] = attrValue;
      }
    }

    if (tagEnd == null) {
      if (_isDangerousTag(tagName, resolveHtml: resolveHtml)) {
        return len;
      }
      final int endLine = trackSpans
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

    if (_dangerousVoidTags.contains(tagName)) {
      if (trackSpans) {
        _line += _countNewlinesInRange(html, pos, tagEnd);
      }
      return tagEnd;
    }
    if (_dangerousRawTextTags.contains(tagName)) {
      final int nextPos =
          index?.rawTextEnd(tagName, tagEnd) ??
          _skipDangerousElement(html, tagEnd, tagName, allowNesting: false);
      if (trackSpans) {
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
      if (trackSpans) {
        _line += _countNewlinesInRange(html, pos, nextPos);
      }
      return nextPos;
    }

    final int endLine = trackSpans
        ? _line + _countNewlinesInRange(html, pos, tagEnd)
        : 0;
    final bool isVoid = selfClosing || _voidHtmlTags.contains(tagName);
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
            )
          : _HtmlToken.open(tagName, attrs, selfClosing: isVoid),
    );
    if (trackSpans) {
      _line = endLine;
    }
    return tagEnd;
  }
}

/// Answers the forward searches of [_HtmlTokenizer] over one HTML text
/// that can read on to its end, from tables each built once, so readings of
/// the text from many starts read it a bounded number of times.
final class _HtmlScanIndex {
  _HtmlScanIndex(this.html);

  final String html;

  final Map<String, Int32List> _next = <String, Int32List>{};
  final Map<String, Int32List> _rawTextEnds = <String, Int32List>{};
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
  int find(String pattern, int from) => (_next[pattern] ??= _table(
    (int at) => html.startsWith(pattern, at) ? at : null,
    -1,
  ))[from];

  /// Where the reading of a [tag] element whose text begins at [start]
  /// resumes, as `_skipDangerousElement` answers it without nesting.
  int rawTextEnd(String tag, int start) {
    final int len = html.length;
    final Int32List ends = _rawTextEnds[tag] ??= _table((int lt) {
      if (html.codeUnitAt(lt) != 0x3C ||
          lt + 2 + tag.length > len ||
          html.codeUnitAt(lt + 1) != 0x2F ||
          !_matchesAsciiIgnoreCase(html, lt + 2, tag)) {
        return null;
      }
      int after = lt + 2 + tag.length;
      while (after < len && _isAsciiWhitespace(html.codeUnitAt(after))) {
        after++;
      }
      return after < len && html.codeUnitAt(after) == 0x3E ? after + 1 : null;
    }, len);
    final int end = ends[start];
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
          while (after < len && _isAsciiWhitespace(html.codeUnitAt(after))) {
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
        if (_isAsciiWhitespace(afterName) ||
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

  /// A table of what [at] answers at each index of [html], or, where it
  /// answers null, what the table holds at the next index; [none] past the
  /// end.
  Int32List _table(int? Function(int at) at, int none) {
    final int len = html.length;
    read += len;
    final Int32List table = Int32List(len + 1)..[len] = none;
    for (int i = len - 1; i >= 0; i--) {
      table[i] = at(i) ?? table[i + 1];
    }
    return table;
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
        while (after < len && _isAsciiWhitespace(html.codeUnitAt(after))) {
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
      if (_isAsciiWhitespace(afterName) ||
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

sealed class _HtmlNode {
  _HtmlNode({
    this.startOffset = 0,
    this.endOffset = 0,
    this.startLineDelta = 0,
    this.endLineDelta = 0,
  });

  final int startOffset;
  int endOffset;
  final int startLineDelta;
  int endLineDelta;
}

final class _HtmlText extends _HtmlNode {
  _HtmlText(
    this.rawText, {
    super.startOffset,
    super.endOffset,
    super.startLineDelta,
    super.endLineDelta,
  });

  final String rawText;
}

final class _HtmlElement extends _HtmlNode {
  _HtmlElement(
    this.tag,
    this.attrs, {
    super.startOffset,
    super.endOffset,
    super.startLineDelta,
    super.endLineDelta,
  });

  final String tag;
  final Map<String, String> attrs;
  final List<_HtmlNode> children = <_HtmlNode>[];
}

const Set<String> _headingTags = <String>{'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

const Set<String> _tableScopeBoundaryTags = <String>{
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'th',
  'td',
  'caption',
};

const Set<String> _containerScopeBoundaryTags = <String>{
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'th',
  'td',
  'caption',
  'ul',
  'ol',
  'li',
  'dl',
  'dt',
  'dd',
  'blockquote',
  'details',
  'figure',
};

/// A search of the open elements a tag makes, from the last one down: the
/// first element of one of [targets] closes with every element after it,
/// unless an element of one of [stopAt] comes first.
final class _HtmlCloseRule {
  const _HtmlCloseRule(this.targets, this.stopAt);

  final Set<String> targets;
  final Set<String> stopAt;
}

const List<_HtmlCloseRule> _closesParagraph = <_HtmlCloseRule>[
  _HtmlCloseRule(<String>{'p'}, _containerScopeBoundaryTags),
];

const List<_HtmlCloseRule> _closesParagraphAndHeading = <_HtmlCloseRule>[
  _HtmlCloseRule(<String>{'p'}, _containerScopeBoundaryTags),
  _HtmlCloseRule(_headingTags, _containerScopeBoundaryTags),
];

const List<_HtmlCloseRule> _closesDefinition = <_HtmlCloseRule>[
  _HtmlCloseRule(
    <String>{'dt', 'dd'},
    <String>{'dl', 'table', 'td', 'th', 'ul', 'ol'},
  ),
];

const List<_HtmlCloseRule> _closesCell = <_HtmlCloseRule>[
  _HtmlCloseRule(
    <String>{'td', 'th'},
    <String>{'tr', 'thead', 'tbody', 'tfoot', 'table'},
  ),
];

const List<_HtmlCloseRule> _closesTableSection = <_HtmlCloseRule>[
  _HtmlCloseRule(
    <String>{
      'thead',
      'tbody',
      'tfoot',
      'caption',
      'colgroup',
      'tr',
      'td',
      'th',
    },
    <String>{'table'},
  ),
];

/// The searches an opening tag of each name makes, in order, before its
/// element is added; an opening tag of any other name makes none, and `a`
/// makes its search only under `resolveHtml`.
const Map<String, List<_HtmlCloseRule>> _openingTagCloseRules =
    <String, List<_HtmlCloseRule>>{
      'a': <_HtmlCloseRule>[
        _HtmlCloseRule(<String>{'a'}, _containerScopeBoundaryTags),
      ],
      'li': <_HtmlCloseRule>[
        _HtmlCloseRule(
          <String>{'li'},
          <String>{'ul', 'ol', 'table', 'td', 'th', 'dl'},
        ),
      ],
      'dt': _closesDefinition,
      'dd': _closesDefinition,
      'td': _closesCell,
      'th': _closesCell,
      'tr': <_HtmlCloseRule>[
        _HtmlCloseRule(
          <String>{'tr', 'td', 'th'},
          <String>{'thead', 'tbody', 'tfoot', 'table'},
        ),
      ],
      'thead': _closesTableSection,
      'tbody': _closesTableSection,
      'tfoot': _closesTableSection,
      'caption': _closesTableSection,
      'colgroup': _closesTableSection,
      'address': _closesParagraph,
      'article': _closesParagraph,
      'aside': _closesParagraph,
      'blockquote': _closesParagraph,
      'center': _closesParagraph,
      'details': _closesParagraph,
      'div': _closesParagraph,
      'dl': _closesParagraph,
      'fieldset': _closesParagraph,
      'figure': _closesParagraph,
      'footer': _closesParagraph,
      'h1': _closesParagraphAndHeading,
      'h2': _closesParagraphAndHeading,
      'h3': _closesParagraphAndHeading,
      'h4': _closesParagraphAndHeading,
      'h5': _closesParagraphAndHeading,
      'h6': _closesParagraphAndHeading,
      'header': _closesParagraph,
      'hr': _closesParagraph,
      'main': _closesParagraph,
      'nav': _closesParagraph,
      'ol': _closesParagraph,
      'p': _closesParagraph,
      'pre': _closesParagraph,
      'section': _closesParagraph,
      'table': _closesParagraph,
      'ul': _closesParagraph,
    };

/// The searches of [_openingTagCloseRules] that an opening tag named [tag]
/// makes, under [resolveHtml].
List<_HtmlCloseRule> _openingCloseRulesOf(
  String tag, {
  required bool resolveHtml,
}) => !resolveHtml && tag == 'a'
    ? const <_HtmlCloseRule>[]
    : _openingTagCloseRules[tag] ?? const <_HtmlCloseRule>[];

/// The open elements a closing tag named [tag] does not search past for an
/// element of its own name, the only one it closes.
Set<String> _closingTagStops(String tag) => switch (tag) {
  'table' => const <String>{},
  'thead' ||
  'tbody' ||
  'tfoot' ||
  'caption' ||
  'colgroup' => const <String>{'table'},
  'tr' => const <String>{'thead', 'tbody', 'tfoot', 'table'},
  'td' || 'th' => const <String>{'tr', 'table'},
  'ul' || 'ol' => const <String>{'table', 'td', 'th', 'dl'},
  'li' => const <String>{'ul', 'ol', 'table', 'td', 'th'},
  'dl' => const <String>{'table', 'td', 'th', 'ul', 'ol'},
  'dt' || 'dd' => const <String>{'dl', 'table', 'td', 'th'},
  _ => _tableScopeBoundaryTags,
};

_HtmlElement _buildHtmlTree(
  List<_HtmlToken> tokens, {
  required int maxDepth,
  bool resolveHtml = false,
}) {
  final _HtmlTreeBuilder builder = _HtmlTreeBuilder(
    maxDepth: maxDepth,
    resolveHtml: resolveHtml,
  );
  for (final _HtmlToken token in tokens) {
    builder.add(token);
  }
  return builder.finish();
}

/// Builds the element tree of a token stream, one token at a time.
///
/// What a token does depends only on the token and the tags of [stack], so
/// two builders whose stacks hold the same tags build the same elements from
/// the same tokens.
final class _HtmlTreeBuilder {
  _HtmlTreeBuilder({
    required this.maxDepth,
    required this.resolveHtml,
    int? keptLevels,
  }) : keptLevels = keptLevels ?? maxDepth {
    stack.add(root);
  }

  final int maxDepth;
  final bool resolveHtml;

  /// The open elements, from [root] up, whose children are kept: a node
  /// added under a higher one is read but left out of the tree.
  final int keptLevels;

  /// The element every node of the fragment is under.
  final _HtmlElement root = _HtmlElement('#root', const <String, String>{});

  /// The open elements, [root] first.
  final List<_HtmlElement> stack = <_HtmlElement>[];

  void _extendEnd(_HtmlElement elem, int endOffset, int endLineDelta) {
    if (endOffset > elem.endOffset) {
      elem.endOffset = endOffset;
    }
    if (endLineDelta > elem.endLineDelta) {
      elem.endLineDelta = endLineDelta;
    }
  }

  void _popDownTo(int targetIndex, {int endOffset = 0, int endLineDelta = 0}) {
    while (stack.length - 1 >= targetIndex && stack.length > 1) {
      final _HtmlElement popped = stack.removeLast();
      if (endOffset > 0) {
        _extendEnd(popped, endOffset, endLineDelta);
      } else if (popped.children.isNotEmpty) {
        final _HtmlNode lastChild = popped.children.last;
        _extendEnd(popped, lastChild.endOffset, lastChild.endLineDelta);
      }
      _extendEnd(stack.last, popped.endOffset, popped.endLineDelta);
    }
  }

  void _closeIfOpenWithin(Set<String> targets, {required Set<String> stopAt}) {
    for (int i = stack.length - 1; i >= 1; i--) {
      final String t = stack[i].tag;
      if (targets.contains(t)) {
        _popDownTo(i);
        return;
      }
      if (stopAt.contains(t)) {
        return;
      }
    }
  }

  /// Adds [token] to the tree.
  void add(_HtmlToken token) {
    switch (token.kind) {
      case _HtmlTokenKind.text:
        if (stack.length <= keptLevels) {
          stack.last.children.add(
            _HtmlText(
              token.rawText,
              startOffset: token.startOffset,
              endOffset: token.endOffset,
              startLineDelta: token.startLineDelta,
              endLineDelta: token.endLineDelta,
            ),
          );
        }
        _extendEnd(stack.last, token.endOffset, token.endLineDelta);
      case _HtmlTokenKind.openTag:
        final String tag = token.name;
        for (final _HtmlCloseRule rule in _openingCloseRulesOf(
          tag,
          resolveHtml: resolveHtml,
        )) {
          _closeIfOpenWithin(rule.targets, stopAt: rule.stopAt);
        }

        final _HtmlElement elem = _HtmlElement(
          tag,
          token.attrs,
          startOffset: token.startOffset,
          endOffset: token.endOffset,
          startLineDelta: token.startLineDelta,
          endLineDelta: token.endLineDelta,
        );
        if (stack.length <= keptLevels) {
          stack.last.children.add(elem);
        }
        _extendEnd(stack.last, token.endOffset, token.endLineDelta);
        if (!token.selfClosing && stack.length < maxDepth) {
          stack.add(elem);
        }
      case _HtmlTokenKind.closeTag:
        final String tag = token.name;
        final Set<String> stopAt = _closingTagStops(tag);
        for (int i = stack.length - 1; i >= 1; i--) {
          final String t = stack[i].tag;
          if (t == tag) {
            _popDownTo(
              i,
              endOffset: token.endOffset,
              endLineDelta: token.endLineDelta,
            );
            break;
          }
          if (stopAt.contains(t)) {
            break;
          }
        }
    }
  }

  /// Closes every open element and answers [root].
  _HtmlElement finish() {
    _popDownTo(1);
    return root;
  }
}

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

final class _ParsedCell {
  const _ParsedCell({
    required this.children,
    required this.alignment,
    required this.colspan,
    required this.isTh,
  });

  final List<MarkdownInlineNode> children;
  final TableAlignment alignment;
  final int colspan;
  final bool isTh;
}

final class _ParsedRow {
  const _ParsedRow(this.cells);

  final List<_ParsedCell> cells;
}

final class _HtmlAstBuilder {
  _HtmlAstBuilder({
    required this.parentBlockId,
    required this.options,
    required this.budgets,
    required this.baseSpan,
    this.obtainSlugBatch,
    this.onHeadingCreated,
  }) : sanitizeUrls = options.sanitizeUrls,
       urlPolicy = options.urlPolicy;

  final String parentBlockId;
  final MarkdownOptions options;
  final MarkdownBudgets budgets;
  final SourceSpan baseSpan;
  final HeadingSlugBatch Function()? obtainSlugBatch;
  final void Function()? onHeadingCreated;
  final bool sanitizeUrls;
  final MarkdownUrlPolicy urlPolicy;

  bool get _resolveHtml => options.resolveHtml;
  MarkdownUrlPolicy get _imageUrlPolicy => options.effectiveImageUrlPolicy;

  HeadingSlugBatch? _localSlugBatch;
  bool _hasHeadings = false;

  int _blockCount = 0;
  int _inlineCount = 0;
  int _listItemCount = 0;
  int _nestedIdCounter = 0;

  bool get _canAddBlock => _blockCount < budgets.maxHtmlBlocks;
  bool get _canAddInline => _inlineCount < budgets.maxHtmlInlines;

  String _nextNestedBlockId(String prefix) {
    final int id = _nestedIdCounter++;
    return '$prefix-b$id';
  }

  SourceSpan _spanForElement(_HtmlElement elem) {
    if (baseSpan == SourceSpan.zero) {
      return SourceSpan.zero;
    }
    final int sOff = elem.startOffset;
    final int eOff = elem.endOffset >= sOff ? elem.endOffset : sOff;
    final int sLine = elem.startLineDelta;
    final int eLine = elem.endLineDelta >= sLine ? elem.endLineDelta : sLine;
    return createUncheckedSpan(
      startOffset: baseSpan.startOffset + sOff,
      endOffset: baseSpan.startOffset + eOff,
      startLine: baseSpan.startLine + sLine,
      endLine: baseSpan.startLine + eLine,
    );
  }

  SourceSpan _spanForNodes(List<_HtmlNode> nodes) {
    if (baseSpan == SourceSpan.zero || nodes.isEmpty) {
      return SourceSpan.zero;
    }
    int firstIdx = 0;
    while (firstIdx < nodes.length) {
      final _HtmlNode n = nodes[firstIdx];
      if (n is _HtmlText && _isAllAsciiWhitespace(n.rawText)) {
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
      final _HtmlNode n = nodes[lastIdx];
      if (n is _HtmlText && _isAllAsciiWhitespace(n.rawText)) {
        lastIdx--;
      } else {
        break;
      }
    }
    final _HtmlNode first = nodes[firstIdx];
    final _HtmlNode last = nodes[lastIdx];
    final int sOff = first.startOffset;
    final int eOff = last.endOffset >= sOff ? last.endOffset : sOff;
    final int sLine = first.startLineDelta;
    final int eLine = last.endLineDelta >= sLine ? last.endLineDelta : sLine;
    return createUncheckedSpan(
      startOffset: baseSpan.startOffset + sOff,
      endOffset: baseSpan.startOffset + eOff,
      startLine: baseSpan.startLine + sLine,
      endLine: baseSpan.startLine + eLine,
    );
  }

  String? _cleanAttrText(String? raw) {
    if (raw == null) {
      return null;
    }
    final String cleaned = _resolveHtml ? truncateAtC0Control(raw) : raw;
    return _nonEmptyOrNull(cleaned);
  }

  String? _extractCleanId(Map<String, String> attrs) =>
      _cleanAttrText(attrs['id']);

  String? _extractCleanName(Map<String, String> attrs) =>
      _cleanAttrText(attrs['name']);

  TableAlignment _elemAlignment(Map<String, String> attrs) =>
      _extractAlignment(attrs, resolveHtml: _resolveHtml);

  ResolvedHtmlFragment? convertRoot(_HtmlElement root) {
    final List<HtmlBlockEntry> rawEntries = <HtmlBlockEntry>[];
    _collectTopLevelEntries(
      root.children,
      out: rawEntries,
      activeLink: null,
      depth: 0,
    );
    if (rawEntries.isEmpty) {
      return null;
    }
    bool hasAnyTopCaption = false;
    final List<MarkdownBlockNode> blocks = <MarkdownBlockNode>[];
    for (int idx = 0; idx < rawEntries.length; idx++) {
      final HtmlBlockEntry entry = rawEntries[idx];
      final String topId = '$parentBlockId-h$idx';
      final MarkdownBlockNode rebound = _withBlockId(entry.block, topId);
      blocks.add(rebound);
      if (!hasAnyTopCaption &&
          rebound is TableNode &&
          entry.tableCaption != null &&
          entry.tableCaption!.isNotEmpty) {
        hasAnyTopCaption = true;
      }
    }
    final List<MarkdownBlockNode> frozenBlocks = _freezeBlocks(blocks);
    if (!hasAnyTopCaption) {
      return ResolvedHtmlFragment(
        blocks: frozenBlocks,
        hasHeadings: _hasHeadings,
      );
    }
    final List<HtmlBlockEntry> indexed = <HtmlBlockEntry>[
      for (int idx = 0; idx < rawEntries.length; idx++)
        HtmlBlockEntry(
          frozenBlocks[idx],
          tableCaption: rawEntries[idx].tableCaption,
        ),
    ];
    return ResolvedHtmlFragment(
      blocks: frozenBlocks,
      entries: freezeFreshList<HtmlBlockEntry>(indexed),
      hasHeadings: _hasHeadings,
    );
  }

  MarkdownBlockNode _withBlockId(MarkdownBlockNode node, String newId) {
    switch (node) {
      case ParagraphNode():
        return createFrozenParagraphNode(
          blockId: newId,
          children: rawParagraphInlines(node),
          span: node.span,
        );
      case HeadingNode():
        return rebindFrozenHeadingNode(node, blockId: newId);
      case CodeBlockNode():
        return createFrozenCodeBlockNode(
          blockId: newId,
          literal: node.literal,
          info: node.info,
          language: node.language,
          isFenced: node.isFenced,
          isFenceClosed: node.isFenceClosed,
          codeUnitOffset: node.codeUnitOffset,
          span: node.span,
        );
      case BlockQuoteNode():
        return createFrozenBlockQuoteNode(
          blockId: newId,
          children: rawBlockQuoteChildren(node),
          span: node.span,
        );
      case ListNode():
        return createFrozenListNode(
          blockId: newId,
          ordered: node.ordered,
          start: node.start,
          tight: node.tight,
          delimiter: node.delimiter,
          items: rawListItems(node),
          span: node.span,
        );
      case TableNode():
        return createFrozenTableNode(
          blockId: newId,
          alignments: node.alignments,
          headers: rawTableHeaders(node),
          rows: rawTableRows(node),
          span: node.span,
        );
      case ThematicBreakNode():
        return createFrozenThematicBreakNode(blockId: newId, span: node.span);
      case DetailsBlockNode():
        return createFrozenDetailsBlockNode(
          blockId: newId,
          summary: node.summary,
          summaryInlines: rawDetailsSummaryInlines(node),
          initiallyOpen: node.initiallyOpen,
          children: rawDetailsChildren(node),
          hasSummaryElement: rawDetailsHasSummaryElement(node),
          span: node.span,
        );
      case AlignedBlockNode():
        return createFrozenAlignedBlockNode(
          blockId: newId,
          alignment: node.alignment,
          children: rawAlignedChildren(node),
          anchorId: rawAlignedAnchorId(node),
          span: node.span,
        );
      case FigureBlockNode():
        return createFrozenFigureBlockNode(
          blockId: newId,
          children: rawFigureChildren(node),
          caption: node.caption,
          captionInlines: rawFigureCaptionInlines(node),
          span: node.span,
        );
      case DefinitionListNode():
        return createFrozenDefinitionListNode(
          blockId: newId,
          groups: rawDefinitionGroups(node),
          span: node.span,
        );
      case FrontmatterNode():
      case AlertNode():
      case ListItemNode():
      case HtmlBlockNode():
      case MathBlockNode():
      case FootnoteDefinitionNode():
      case FootnoteSectionNode():
        return node;
    }
  }

  void _collectTopLevelEntries(
    List<_HtmlNode> nodes, {
    required List<HtmlBlockEntry> out,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddBlock) {
      return;
    }
    final List<_HtmlNode> pendingInlines = <_HtmlNode>[];

    void flushPendingInlines() {
      if (pendingInlines.isEmpty || !_canAddBlock) {
        pendingInlines.clear();
        return;
      }
      final SourceSpan span = _spanForNodes(pendingInlines);
      final List<MarkdownInlineNode> inlines = _buildNormalizedInlines(
        pendingInlines,
        activeLink: activeLink,
        depth: depth + 1,
      );
      pendingInlines.clear();
      if (inlines.isNotEmpty) {
        _blockCount++;
        out.add(
          HtmlBlockEntry(
            createFrozenParagraphNode(
              blockId: _nextNestedBlockId(parentBlockId),
              children: inlines,
              span: span,
            ),
          ),
        );
      }
    }

    for (final _HtmlNode node in nodes) {
      if (!_canAddBlock) {
        break;
      }
      if (node is _HtmlElement && _isBlockElement(node)) {
        flushPendingInlines();
        if ((node.tag == 'div' || (_resolveHtml && node.tag == 'center')) &&
            _elemAlignment(node.attrs) == TableAlignment.none) {
          final String? elemId = _resolveHtml
              ? _extractCleanId(node.attrs)
              : null;
          final int beforeCount = out.length;
          _collectTopLevelEntries(
            node.children,
            out: out,
            activeLink: activeLink,
            depth: depth + 1,
          );
          if (elemId != null) {
            _attachAnchorToEntries(
              out,
              startIndex: beforeCount,
              anchorId: elemId,
              idPrefix: parentBlockId,
              span: _spanForElement(node),
            );
          }
        } else if (node.tag == 'a') {
          final _HtmlLinkContext? childLink =
              _extractLinkContext(node.attrs) ?? activeLink;
          final String? anchorId = _resolveHtml
              ? (_extractCleanId(node.attrs) ?? _extractCleanName(node.attrs))
              : _extractAnchorId(node.attrs);
          final int beforeCount = out.length;
          _collectTopLevelEntries(
            node.children,
            out: out,
            activeLink: childLink,
            depth: depth + 1,
          );
          if (anchorId != null) {
            _attachAnchorToEntries(
              out,
              startIndex: beforeCount,
              anchorId: anchorId,
              idPrefix: parentBlockId,
              span: _spanForElement(node),
            );
          }
        } else {
          final int beforeCount = out.length;
          if (_resolveHtml && node.tag == 'table') {
            _emitTableTopEntries(
              node,
              out: out,
              idPrefix: parentBlockId,
              activeLink: activeLink,
              depth: depth + 1,
            );
          } else {
            final HtmlBlockEntry? entry = _convertBlockElement(
              node,
              idPrefix: parentBlockId,
              activeLink: activeLink,
              depth: depth + 1,
            );
            if (entry != null) {
              out.add(entry);
            }
          }
          if (_resolveHtml && !_headingTags.contains(node.tag)) {
            final String? elemId = _extractCleanId(node.attrs);
            if (elemId != null) {
              _attachElementIdToEntries(
                out,
                startIndex: beforeCount,
                elemId: elemId,
                idPrefix: parentBlockId,
                span: _spanForElement(node),
              );
            }
          }
        }
      } else {
        pendingInlines.add(node);
      }
    }
    flushPendingInlines();
  }

  void _attachElementIdToEntries(
    List<HtmlBlockEntry> out, {
    required int startIndex,
    required String elemId,
    required String idPrefix,
    required SourceSpan span,
  }) {
    if (out.length == startIndex + 1) {
      final HtmlBlockEntry only = out[startIndex];
      final MarkdownBlockNode block = only.block;
      if (block is AlignedBlockNode && rawAlignedAnchorId(block) == null) {
        out[startIndex] = HtmlBlockEntry(
          createFrozenAlignedBlockNode(
            blockId: block.blockId,
            alignment: block.alignment,
            children: rawAlignedChildren(block),
            anchorId: elemId,
            span: block.span,
          ),
          tableCaption: only.tableCaption,
        );
        return;
      }
    }
    _attachAnchorToEntries(
      out,
      startIndex: startIndex,
      anchorId: elemId,
      idPrefix: idPrefix,
      span: span,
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
      if (block is AlignedBlockNode && rawAlignedAnchorId(block) == null) {
        out[startIndex] = createFrozenAlignedBlockNode(
          blockId: block.blockId,
          alignment: block.alignment,
          children: rawAlignedChildren(block),
          anchorId: elemId,
          span: block.span,
        );
        return;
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

  List<MarkdownBlockNode> _convertBlockChildren(
    List<_HtmlNode> nodes, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddBlock) {
      return emptyFrozenBlockList;
    }
    final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
    final List<_HtmlNode> pendingInlines = <_HtmlNode>[];

    void flushPendingInlines() {
      if (pendingInlines.isEmpty || !_canAddBlock) {
        pendingInlines.clear();
        return;
      }
      final SourceSpan span = _spanForNodes(pendingInlines);
      final List<MarkdownInlineNode> inlines = _buildNormalizedInlines(
        pendingInlines,
        activeLink: activeLink,
        depth: depth + 1,
      );
      pendingInlines.clear();
      if (inlines.isNotEmpty) {
        _blockCount++;
        out.add(
          createFrozenParagraphNode(
            blockId: _nextNestedBlockId(idPrefix),
            children: inlines,
            span: span,
          ),
        );
      }
    }

    for (final _HtmlNode node in nodes) {
      if (!_canAddBlock) {
        break;
      }
      if (node is _HtmlElement && _isBlockElement(node)) {
        flushPendingInlines();
        if ((node.tag == 'div' ||
                node.tag == 'section' ||
                node.tag == 'article' ||
                node.tag == 'header' ||
                node.tag == 'footer' ||
                node.tag == 'main' ||
                node.tag == 'aside' ||
                node.tag == 'nav' ||
                node.tag == 'fieldset' ||
                node.tag == 'address' ||
                (_resolveHtml && node.tag == 'center')) &&
            _elemAlignment(node.attrs) == TableAlignment.none) {
          final String? elemId = _resolveHtml
              ? _extractCleanId(node.attrs)
              : null;
          final int beforeCount = out.length;
          out.addAll(
            _convertBlockChildren(
              node.children,
              idPrefix: idPrefix,
              activeLink: activeLink,
              depth: depth + 1,
            ),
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
        } else if (node.tag == 'a') {
          final _HtmlLinkContext? childLink =
              _extractLinkContext(node.attrs) ?? activeLink;
          final String? anchorId = _resolveHtml
              ? (_extractCleanId(node.attrs) ?? _extractCleanName(node.attrs))
              : _extractAnchorId(node.attrs);
          final int beforeCount = out.length;
          out.addAll(
            _convertBlockChildren(
              node.children,
              idPrefix: idPrefix,
              activeLink: childLink,
              depth: depth + 1,
            ),
          );
          if (anchorId != null) {
            _attachAnchorToBlocks(
              out,
              startIndex: beforeCount,
              anchorId: anchorId,
              idPrefix: idPrefix,
              span: _spanForElement(node),
            );
          }
        } else {
          final int beforeCount = out.length;
          final HtmlBlockEntry? entry = _convertBlockElement(
            node,
            idPrefix: idPrefix,
            activeLink: activeLink,
            depth: depth + 1,
          );
          if (entry != null) {
            if (entry.block is TableNode &&
                entry.tableCaption != null &&
                entry.tableCaption!.isNotEmpty &&
                _canAddBlock) {
              _blockCount++;
              if (_resolveHtml) {
                out.add(
                  createFrozenParagraphNode(
                    blockId: _nextNestedBlockId(idPrefix),
                    children: entry.tableCaption!,
                    span: entry.block.span,
                  ),
                );
              } else {
                out.add(
                  createFrozenAlignedBlockNode(
                    blockId: _nextNestedBlockId(idPrefix),
                    alignment: TableAlignment.center,
                    children: _freezeBlocks(<MarkdownBlockNode>[
                      createFrozenParagraphNode(
                        blockId: _nextNestedBlockId(idPrefix),
                        children: entry.tableCaption!,
                        span: SourceSpan.zero,
                      ),
                    ]),
                    anchorId: null,
                    span: SourceSpan.zero,
                  ),
                );
              }
            }
            out.add(entry.block);
          }
          if (_resolveHtml && !_headingTags.contains(node.tag)) {
            final String? elemId = _extractCleanId(node.attrs);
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
      } else {
        pendingInlines.add(node);
      }
    }
    flushPendingInlines();
    return _freezeBlocks(out);
  }

  ParagraphNode? _createAnchorFallbackParagraph(
    String idPrefix,
    String anchorId, {
    SourceSpan span = SourceSpan.zero,
  }) {
    if (!_canAddBlock) {
      return null;
    }
    _blockCount++;
    _inlineCount++;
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

  void _attachAnchorToEntries(
    List<HtmlBlockEntry> out, {
    required int startIndex,
    required String anchorId,
    required String idPrefix,
    SourceSpan span = SourceSpan.zero,
  }) {
    if (!_canAddInline) {
      return;
    }
    if (out.length > startIndex) {
      final HtmlBlockEntry firstEntry = out[startIndex];
      final MarkdownBlockNode? attached = _prependAnchorToBlock(
        firstEntry.block,
        anchorId,
        span: span,
      );
      if (attached != null) {
        _inlineCount++;
        out[startIndex] = HtmlBlockEntry(
          attached,
          tableCaption: firstEntry.tableCaption,
        );
        return;
      }
      final ParagraphNode? fallback = _createAnchorFallbackParagraph(
        idPrefix,
        anchorId,
        span: span,
      );
      if (fallback != null) {
        out.insert(startIndex, HtmlBlockEntry(fallback));
      }
      return;
    }
    final ParagraphNode? fallback = _createAnchorFallbackParagraph(
      idPrefix,
      anchorId,
      span: span,
    );
    if (fallback != null) {
      out.add(HtmlBlockEntry(fallback));
    }
  }

  void _attachAnchorToBlocks(
    List<MarkdownBlockNode> out, {
    required int startIndex,
    required String anchorId,
    required String idPrefix,
    SourceSpan span = SourceSpan.zero,
  }) {
    if (!_canAddInline) {
      return;
    }
    if (out.length > startIndex) {
      final MarkdownBlockNode? attached = _prependAnchorToBlock(
        out[startIndex],
        anchorId,
        span: span,
      );
      if (attached != null) {
        _inlineCount++;
        out[startIndex] = attached;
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

  MarkdownBlockNode? _prependAnchorToBlock(
    MarkdownBlockNode block,
    String anchorId, {
    SourceSpan span = SourceSpan.zero,
  }) {
    final AnchorInlineNode anchor = createFrozenAnchorInlineNode(
      id: anchorId,
      name: null,
      children: emptyFrozenInlineList,
      hasExplicitId: true,
      span: span,
    );
    switch (block) {
      case ParagraphNode():
        return createFrozenParagraphNode(
          blockId: block.blockId,
          children: _freezeInlines(<MarkdownInlineNode>[
            anchor,
            ...rawParagraphInlines(block),
          ]),
          span: block.span,
        );
      case HeadingNode():
        return rebindFrozenHeadingNode(
          block,
          children: _freezeInlines(<MarkdownInlineNode>[
            anchor,
            ...rawHeadingInlines(block),
          ]),
        );
      case AlignedBlockNode():
        final List<MarkdownBlockNode> children = rawAlignedChildren(block);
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
        return createFrozenAlignedBlockNode(
          blockId: block.blockId,
          alignment: block.alignment,
          children: _freezeBlocks(<MarkdownBlockNode>[
            first,
            ...children.skip(1),
          ]),
          anchorId: rawAlignedAnchorId(block),
          span: block.span,
        );
      case BlockQuoteNode():
        final List<MarkdownBlockNode> children = rawBlockQuoteChildren(block);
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
      case FigureBlockNode():
        final List<MarkdownBlockNode> children = rawFigureChildren(block);
        final List<MarkdownInlineNode> capInlines = rawFigureCaptionInlines(
          block,
        );
        if (children.isNotEmpty) {
          final MarkdownBlockNode? first = _prependAnchorToBlock(
            children.first,
            anchorId,
            span: span,
          );
          if (first != null) {
            return createFrozenFigureBlockNode(
              blockId: block.blockId,
              children: _freezeBlocks(<MarkdownBlockNode>[
                first,
                ...children.skip(1),
              ]),
              caption: block.caption,
              captionInlines: capInlines,
              span: block.span,
            );
          }
        }
        if (capInlines.isNotEmpty ||
            (block.caption != null && block.caption!.isNotEmpty)) {
          final List<MarkdownInlineNode> caption = capInlines.isNotEmpty
              ? capInlines
              : <MarkdownInlineNode>[TextNode(block.caption!)];
          return createFrozenFigureBlockNode(
            blockId: block.blockId,
            children: children,
            caption: block.caption,
            captionInlines: _freezeInlines(<MarkdownInlineNode>[
              anchor,
              ...caption,
            ]),
            span: block.span,
          );
        }
        return null;
      case DetailsBlockNode():
        final List<MarkdownInlineNode> rawSummary = rawDetailsSummaryInlines(
          block,
        );
        final List<MarkdownInlineNode> summary = rawSummary.isNotEmpty
            ? rawSummary
            : <MarkdownInlineNode>[TextNode(block.summary)];
        return createFrozenDetailsBlockNode(
          blockId: block.blockId,
          summary: block.summary,
          summaryInlines: _freezeInlines(<MarkdownInlineNode>[
            anchor,
            ...summary,
          ]),
          initiallyOpen: block.initiallyOpen,
          children: rawDetailsChildren(block),
          hasSummaryElement: rawDetailsHasSummaryElement(block),
          span: block.span,
        );
      case ListNode():
        final List<ListItemNode> items = rawListItems(block);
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
        return createFrozenListNode(
          blockId: block.blockId,
          ordered: block.ordered,
          start: block.start,
          tight: block.tight,
          delimiter: block.delimiter,
          items: freezeFreshList<ListItemNode>(<ListItemNode>[
            first,
            ...items.skip(1),
          ]),
          span: block.span,
        );
      case ListItemNode():
        final List<MarkdownBlockNode> children = rawListItemChildren(block);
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
        return createFrozenListItemNode(
          blockId: block.blockId,
          taskState: block.taskState,
          children: _freezeBlocks(<MarkdownBlockNode>[
            first,
            ...children.skip(1),
          ]),
          span: block.span,
        );
      case TableNode():
        final List<TableCellNode> headers = rawTableHeaders(block);
        final List<List<TableCellNode>> rows = rawTableRows(block);
        if (headers.isNotEmpty) {
          final TableCellNode first = headers.first;
          return createFrozenTableNode(
            blockId: block.blockId,
            alignments: block.alignments,
            headers: _freezeCells(<TableCellNode>[
              createFrozenTableCellNode(
                children: _freezeInlines(<MarkdownInlineNode>[
                  anchor,
                  ...rawTableCellInlines(first),
                ]),
                alignment: first.alignment,
                span: first.span,
              ),
              ...headers.skip(1),
            ]),
            rows: rows,
            span: block.span,
          );
        }
        if (rows.isNotEmpty && rows.first.isNotEmpty) {
          final List<TableCellNode> firstRow = rows.first;
          final TableCellNode firstCell = firstRow.first;
          final List<TableCellNode> updatedRow = _freezeCells(<TableCellNode>[
            createFrozenTableCellNode(
              children: _freezeInlines(<MarkdownInlineNode>[
                anchor,
                ...rawTableCellInlines(firstCell),
              ]),
              alignment: firstCell.alignment,
              span: firstCell.span,
            ),
            ...firstRow.skip(1),
          ]);
          return createFrozenTableNode(
            blockId: block.blockId,
            alignments: block.alignments,
            headers: headers,
            rows: _freezeRows(<List<TableCellNode>>[
              updatedRow,
              ...rows.skip(1),
            ]),
            span: block.span,
          );
        }
        return null;
      case DefinitionListNode():
        final List<DefinitionGroup> groups = rawDefinitionGroups(block);
        if (groups.isEmpty) {
          return null;
        }
        final DefinitionGroup first = groups.first;
        return createFrozenDefinitionListNode(
          blockId: block.blockId,
          groups: freezeFreshList<DefinitionGroup>(<DefinitionGroup>[
            createFrozenDefinitionGroup(
              term: _freezeInlines(<MarkdownInlineNode>[
                anchor,
                ...rawDefinitionTerm(first),
              ]),
              definitions: rawDefinitionBodies(first),
              span: first.span,
            ),
            ...groups.skip(1),
          ]),
          span: block.span,
        );
      case CodeBlockNode():
      case ThematicBreakNode():
      case FrontmatterNode():
      case AlertNode():
      case HtmlBlockNode():
      case MathBlockNode():
      case FootnoteDefinitionNode():
      case FootnoteSectionNode():
        return null;
    }
  }

  void _emitTableTopEntries(
    _HtmlElement tableElem, {
    required List<HtmlBlockEntry> out,
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    final HtmlBlockEntry? entry = _convertTable(
      tableElem,
      idPrefix: idPrefix,
      activeLink: activeLink,
      depth: depth,
    );
    if (entry == null) {
      return;
    }
    if (entry.block is TableNode &&
        entry.tableCaption != null &&
        entry.tableCaption!.isNotEmpty &&
        _canAddBlock) {
      _blockCount++;
      out.add(
        HtmlBlockEntry(
          createFrozenParagraphNode(
            blockId: _nextNestedBlockId(idPrefix),
            children: entry.tableCaption!,
            span: entry.block.span,
          ),
        ),
      );
      out.add(HtmlBlockEntry(entry.block));
      return;
    }
    out.add(entry);
  }

  HtmlBlockEntry? _convertBlockElement(
    _HtmlElement elem, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddBlock) {
      return null;
    }
    final String tag = elem.tag;
    final SourceSpan elemSpan = _spanForElement(elem);

    if (tag == 'hr') {
      _blockCount++;
      return HtmlBlockEntry(
        createFrozenThematicBreakNode(
          blockId: _nextNestedBlockId(idPrefix),
          span: elemSpan,
        ),
      );
    }

    if (tag == 'pre') {
      final String? language = _extractPreLanguage(elem);
      final String literal = _extractVerbatimPreText(
        elem,
        maxDepth: budgets.maxHtmlBlockDepth,
      );
      _blockCount++;
      return HtmlBlockEntry(
        createFrozenCodeBlockNode(
          blockId: _nextNestedBlockId(idPrefix),
          literal: literal,
          info: language ?? '',
          language: language,
          span: elemSpan,
        ),
      );
    }

    if (tag == 'table') {
      return _convertTable(
        elem,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth,
      );
    }

    if (tag == 'dl') {
      final DefinitionListNode? dl = _convertDefinitionList(
        elem,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth,
      );
      return dl == null ? null : HtmlBlockEntry(dl);
    }

    if (tag == 'ul' || tag == 'ol') {
      final ListNode? list = _convertList(
        elem,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth,
      );
      return list == null ? null : HtmlBlockEntry(list);
    }

    if (tag == 'blockquote') {
      final List<MarkdownBlockNode> children = _convertBlockChildren(
        elem.children,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth + 1,
      );
      if (children.isEmpty || !_canAddBlock) {
        return null;
      }
      _blockCount++;
      return HtmlBlockEntry(
        createFrozenBlockQuoteNode(
          blockId: _nextNestedBlockId(idPrefix),
          children: children,
          span: elemSpan,
        ),
      );
    }

    if (tag == 'details') {
      return _convertDetails(
        elem,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth,
      );
    }

    if (tag == 'figure') {
      return _convertFigure(
        elem,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth,
      );
    }

    if (_headingTags.contains(tag)) {
      final int level = int.parse(tag.substring(1));
      final List<MarkdownInlineNode> inlines = _buildNormalizedInlines(
        elem.children,
        activeLink: activeLink,
        depth: depth + 1,
      );
      if (!_canAddBlock) {
        return null;
      }
      final String? explicitId = _resolveHtml
          ? _extractCleanId(elem.attrs)
          : _nonEmptyOrNull(elem.attrs['id']);
      final String plainText = inlines
          .map((MarkdownInlineNode n) => n.toPlainText())
          .join();
      _blockCount++;
      final String? slug;
      final HeadingSlugBatch? slugBatch;
      if (_resolveHtml) {
        final bool hasExplicit =
            options.explicitHeadingIds && explicitId != null;
        slug = hasExplicit ? explicitId : null;
        slugBatch = (!hasExplicit && options.headingSlugs)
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
        onHeadingCreated?.call();
      } else {
        slug = null;
        slugBatch = null;
      }
      final HeadingNode heading = createFrozenHeadingNode(
        blockId: _nextNestedBlockId(idPrefix),
        level: level,
        text: plainText,
        slug: slug,
        slugBatch: slugBatch,
        explicitId: explicitId,
        children: inlines,
        isSetext: false,
        span: elemSpan,
      );
      final TableAlignment align = _elemAlignment(elem.attrs);
      if (align != TableAlignment.none && _canAddBlock) {
        _blockCount++;
        return HtmlBlockEntry(
          createFrozenAlignedBlockNode(
            blockId: _nextNestedBlockId(idPrefix),
            alignment: align,
            children: _freezeBlocks(<MarkdownBlockNode>[heading]),
            anchorId: null,
            span: elemSpan,
          ),
        );
      }
      return HtmlBlockEntry(heading);
    }

    if (tag == 'p') {
      final TableAlignment align = _elemAlignment(elem.attrs);
      if (elem.children.any(
        (_HtmlNode c) => c is _HtmlElement && _isBlockElement(c),
      )) {
        final List<MarkdownBlockNode> children = _convertBlockChildren(
          elem.children,
          idPrefix: idPrefix,
          activeLink: activeLink,
          depth: depth + 1,
        );
        if (children.isEmpty || !_canAddBlock) {
          return null;
        }
        if (align != TableAlignment.none) {
          _blockCount++;
          return HtmlBlockEntry(
            createFrozenAlignedBlockNode(
              blockId: _nextNestedBlockId(idPrefix),
              alignment: align,
              children: children,
              anchorId: null,
              span: elemSpan,
            ),
          );
        }
        if (children.length == 1) {
          return HtmlBlockEntry(children.first);
        }
        _blockCount++;
        return HtmlBlockEntry(
          createFrozenAlignedBlockNode(
            blockId: _nextNestedBlockId(idPrefix),
            alignment: TableAlignment.left,
            children: children,
            anchorId: null,
            span: elemSpan,
          ),
        );
      }
      final List<MarkdownInlineNode> inlines = _buildNormalizedInlines(
        elem.children,
        activeLink: activeLink,
        depth: depth + 1,
      );
      if (inlines.isEmpty || !_canAddBlock) {
        return null;
      }
      _blockCount++;
      final ParagraphNode para = createFrozenParagraphNode(
        blockId: _nextNestedBlockId(idPrefix),
        children: inlines,
        span: elemSpan,
      );
      if (align != TableAlignment.none && _canAddBlock) {
        _blockCount++;
        return HtmlBlockEntry(
          createFrozenAlignedBlockNode(
            blockId: _nextNestedBlockId(idPrefix),
            alignment: align,
            children: _freezeBlocks(<MarkdownBlockNode>[para]),
            anchorId: null,
            span: elemSpan,
          ),
        );
      }
      return HtmlBlockEntry(para);
    }

    if (tag == 'center' && !_resolveHtml) {
      final List<MarkdownBlockNode> children = _convertBlockChildren(
        elem.children,
        idPrefix: idPrefix,
        activeLink: activeLink,
        depth: depth + 1,
      );
      if (children.isEmpty || !_canAddBlock) {
        return null;
      }
      _blockCount++;
      return HtmlBlockEntry(
        createFrozenAlignedBlockNode(
          blockId: _nextNestedBlockId(idPrefix),
          alignment: TableAlignment.center,
          children: children,
          anchorId: null,
          span: elemSpan,
        ),
      );
    }

    // `div`, `section`, `article`, `header`, `footer`, `main`, `aside`, etc.
    final TableAlignment align = _elemAlignment(elem.attrs);
    final List<MarkdownBlockNode> children = _convertBlockChildren(
      elem.children,
      idPrefix: idPrefix,
      activeLink: activeLink,
      depth: depth + 1,
    );
    if (children.isEmpty || !_canAddBlock) {
      return null;
    }
    if (align != TableAlignment.none) {
      _blockCount++;
      return HtmlBlockEntry(
        createFrozenAlignedBlockNode(
          blockId: _nextNestedBlockId(idPrefix),
          alignment: align,
          children: children,
          anchorId: null,
          span: elemSpan,
        ),
      );
    }
    if (children.length == 1) {
      return HtmlBlockEntry(children.first);
    }
    _blockCount++;
    return HtmlBlockEntry(
      createFrozenAlignedBlockNode(
        blockId: _nextNestedBlockId(idPrefix),
        alignment: TableAlignment.none,
        children: children,
        anchorId: null,
        span: elemSpan,
      ),
    );
  }

  HtmlBlockEntry? _convertDetails(
    _HtmlElement elem, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (!_canAddBlock) {
      return null;
    }
    final bool initiallyOpen = elem.attrs.containsKey('open');
    List<MarkdownInlineNode> summaryInlines = emptyFrozenInlineList;
    final List<_HtmlNode> bodyNodes = <_HtmlNode>[];
    bool foundSummary = false;

    for (final _HtmlNode child in elem.children) {
      if (!foundSummary && child is _HtmlElement && child.tag == 'summary') {
        foundSummary = true;
        summaryInlines = _buildNormalizedInlines(
          child.children,
          activeLink: activeLink,
          depth: depth + 1,
        );
      } else {
        bodyNodes.add(child);
      }
    }

    final String summaryText = summaryInlines
        .map((MarkdownInlineNode n) => n.toPlainText())
        .join()
        .trim();
    final List<MarkdownBlockNode> bodyBlocks = _convertBlockChildren(
      bodyNodes,
      idPrefix: idPrefix,
      activeLink: activeLink,
      depth: depth + 1,
    );
    _blockCount++;
    return HtmlBlockEntry(
      createFrozenDetailsBlockNode(
        blockId: _nextNestedBlockId(idPrefix),
        summary: summaryText.isEmpty
            ? (_resolveHtml && !foundSummary ? '' : 'Details')
            : summaryText,
        summaryInlines: summaryInlines,
        initiallyOpen: initiallyOpen,
        children: bodyBlocks,
        hasSummaryElement: !_resolveHtml || foundSummary,
        span: _spanForElement(elem),
      ),
    );
  }

  HtmlBlockEntry? _convertFigure(
    _HtmlElement elem, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (!_canAddBlock) {
      return null;
    }
    List<MarkdownInlineNode> captionInlines = emptyFrozenInlineList;
    final List<_HtmlNode> bodyNodes = <_HtmlNode>[];
    bool foundCaption = false;

    for (final _HtmlNode child in elem.children) {
      if (!foundCaption && child is _HtmlElement && child.tag == 'figcaption') {
        foundCaption = true;
        captionInlines = _buildNormalizedInlines(
          child.children,
          activeLink: activeLink,
          depth: depth + 1,
        );
      } else {
        bodyNodes.add(child);
      }
    }

    final List<MarkdownBlockNode> bodyBlocks = _convertBlockChildren(
      bodyNodes,
      idPrefix: idPrefix,
      activeLink: activeLink,
      depth: depth + 1,
    );
    final String captionText = captionInlines
        .map((MarkdownInlineNode n) => n.toPlainText())
        .join()
        .trim();
    _blockCount++;
    return HtmlBlockEntry(
      createFrozenFigureBlockNode(
        blockId: _nextNestedBlockId(idPrefix),
        children: bodyBlocks,
        caption: captionText.isEmpty ? null : captionText,
        captionInlines: captionInlines,
        span: _spanForElement(elem),
      ),
    );
  }

  ListNode? _convertList(
    _HtmlElement elem, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddBlock) {
      return null;
    }
    final bool ordered = elem.tag == 'ol';
    final int start = ordered
        ? (_parseHtmlInteger(elem.attrs['start']) ?? 1)
        : 1;
    final List<ListItemNode> items = <ListItemNode>[];
    bool tight = true;

    for (final _HtmlNode child in elem.children) {
      if (_listItemCount >= budgets.maxHtmlListItems || !_canAddBlock) {
        break;
      }
      if (child is _HtmlText) {
        if (_isAllAsciiWhitespace(child.rawText)) {
          continue;
        }
        final List<MarkdownInlineNode> looseInlines = _buildNormalizedInlines(
          <_HtmlNode>[child],
          activeLink: activeLink,
          depth: depth + 1,
        );
        if (looseInlines.isNotEmpty && _canAddBlock) {
          _listItemCount++;
          _blockCount++;
          final SourceSpan looseSpan = _spanForNodes(<_HtmlNode>[child]);
          items.add(
            createFrozenListItemNode(
              blockId: _nextNestedBlockId(idPrefix),
              taskState: null,
              children: _freezeBlocks(<MarkdownBlockNode>[
                createFrozenParagraphNode(
                  blockId: _nextNestedBlockId(idPrefix),
                  children: looseInlines,
                  span: looseSpan,
                ),
              ]),
              span: looseSpan,
            ),
          );
        }
        continue;
      }
      if (child is _HtmlElement && child.tag == 'li') {
        _listItemCount++;
        if (child.children.any(
          (_HtmlNode c) => c is _HtmlElement && c.tag == 'p',
        )) {
          tight = false;
        }
        final List<MarkdownBlockNode> itemBlocks = _convertBlockChildren(
          child.children,
          idPrefix: idPrefix,
          activeLink: activeLink,
          depth: depth + 1,
        );
        if (!_canAddBlock) {
          break;
        }
        _blockCount++;
        items.add(
          createFrozenListItemNode(
            blockId: _nextNestedBlockId(idPrefix),
            taskState: null,
            children: itemBlocks,
            span: _spanForElement(child),
          ),
        );
      }
    }

    if (items.isEmpty || !_canAddBlock) {
      return null;
    }
    _blockCount++;
    return createFrozenListNode(
      blockId: _nextNestedBlockId(idPrefix),
      ordered: ordered,
      start: start,
      tight: tight,
      delimiter: ordered ? '.' : '-',
      items: freezeFreshList<ListItemNode>(items),
      span: _spanForElement(elem),
    );
  }

  DefinitionListNode? _convertDefinitionList(
    _HtmlElement elem, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddBlock) {
      return null;
    }
    final List<DefinitionGroup> groups = <DefinitionGroup>[];
    List<MarkdownInlineNode>? currentTerm;
    List<List<MarkdownBlockNode>> currentDefs = <List<MarkdownBlockNode>>[];

    void flushGroup() {
      if (currentTerm != null) {
        groups.add(
          createFrozenDefinitionGroup(
            term: currentTerm!,
            definitions: freezeFreshList<List<MarkdownBlockNode>>(currentDefs),
            span: SourceSpan.zero,
          ),
        );
        currentTerm = null;
        currentDefs = <List<MarkdownBlockNode>>[];
      }
    }

    void visitDlChildren(List<_HtmlNode> children, int currentDepth) {
      if (currentDepth >= budgets.maxHtmlBlockDepth) {
        return;
      }
      for (final _HtmlNode child in children) {
        if (!_canAddBlock) {
          return;
        }
        if (child is! _HtmlElement) {
          continue;
        }
        if (child.tag == 'div') {
          visitDlChildren(child.children, currentDepth + 1);
        } else if (child.tag == 'dt') {
          flushGroup();
          currentTerm = _buildNormalizedInlines(
            child.children,
            activeLink: activeLink,
            depth: currentDepth + 1,
          );
        } else if (child.tag == 'dd') {
          currentTerm ??= emptyFrozenInlineList;
          final List<MarkdownBlockNode> defBlocks = _convertBlockChildren(
            child.children,
            idPrefix: idPrefix,
            activeLink: activeLink,
            depth: currentDepth + 1,
          );
          if (defBlocks.isNotEmpty) {
            currentDefs.add(defBlocks);
          }
        }
      }
    }

    visitDlChildren(elem.children, depth + 1);
    flushGroup();

    if (groups.isEmpty || !_canAddBlock) {
      return null;
    }
    _blockCount++;
    return createFrozenDefinitionListNode(
      blockId: _nextNestedBlockId(idPrefix),
      groups: freezeFreshList<DefinitionGroup>(groups),
      span: _spanForElement(elem),
    );
  }

  HtmlBlockEntry? _convertTable(
    _HtmlElement tableElem, {
    required String idPrefix,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddBlock) {
      return null;
    }
    final int maxRows = budgets.maxHtmlTableRows;
    final int maxColsBudget = budgets.maxHtmlTableColumns;
    final int maxColspan = budgets.maxHtmlColspan;
    List<MarkdownInlineNode>? captionInlines;
    final List<_ParsedRow> theadRows = <_ParsedRow>[];
    final List<_ParsedRow> bodyRows = <_ParsedRow>[];
    final List<_ParsedRow> tfootRows = <_ParsedRow>[];
    final List<_ParsedCell> looseCells = <_ParsedCell>[];

    int totalRows = 0;

    void flushLooseCells(List<_ParsedRow> target) {
      if (looseCells.isNotEmpty && totalRows < maxRows) {
        target.add(_ParsedRow(List<_ParsedCell>.of(looseCells)));
        totalRows++;
      }
      looseCells.clear();
    }

    _ParsedRow? parseTr(_HtmlElement trElem) {
      final List<_ParsedCell> cells = <_ParsedCell>[];
      final List<_HtmlNode> strayNodes = <_HtmlNode>[];
      int rowColCount = 0;

      for (final _HtmlNode child in trElem.children) {
        if (child is _HtmlElement && (child.tag == 'th' || child.tag == 'td')) {
          if (rowColCount >= maxColsBudget) {
            continue;
          }
          final int colspan = _parseColspan(
            child.attrs['colspan'],
            remainingCols: maxColsBudget - rowColCount,
            maxColspan: maxColspan,
          );
          final List<MarkdownInlineNode> cellInlines =
              _buildNormalizedInlineCell(
                child.children,
                activeLink: activeLink,
                depth: depth + 2,
              );
          cells.add(
            _ParsedCell(
              children: cellInlines,
              alignment: _elemAlignment(child.attrs),
              colspan: colspan,
              isTh: child.tag == 'th',
            ),
          );
          rowColCount += colspan;
        } else {
          strayNodes.add(child);
        }
      }

      if (cells.isEmpty &&
          strayNodes.isNotEmpty &&
          rowColCount < maxColsBudget) {
        final List<MarkdownInlineNode> fallbackInlines =
            _buildNormalizedInlineCell(
              strayNodes,
              activeLink: activeLink,
              depth: depth + 2,
            );
        if (fallbackInlines.isNotEmpty) {
          cells.add(
            _ParsedCell(
              children: fallbackInlines,
              alignment: TableAlignment.none,
              colspan: 1,
              isTh: false,
            ),
          );
        }
      }

      return cells.isEmpty ? null : _ParsedRow(cells);
    }

    void collectSectionRows(List<_HtmlNode> children, List<_ParsedRow> target) {
      for (final _HtmlNode child in children) {
        if (totalRows >= maxRows) {
          break;
        }
        if (child is! _HtmlElement) {
          continue;
        }
        if (child.tag == 'tr') {
          flushLooseCells(target);
          final _ParsedRow? row = parseTr(child);
          if (row != null) {
            target.add(row);
            totalRows++;
          }
        } else if (child.tag == 'th' || child.tag == 'td') {
          if (looseCells.length < maxColsBudget) {
            looseCells.add(
              _ParsedCell(
                children: _buildNormalizedInlineCell(
                  child.children,
                  activeLink: activeLink,
                  depth: depth + 2,
                ),
                alignment: _elemAlignment(child.attrs),
                colspan: _parseColspan(
                  child.attrs['colspan'],
                  remainingCols: maxColsBudget,
                  maxColspan: maxColspan,
                ),
                isTh: child.tag == 'th',
              ),
            );
          }
        }
      }
      flushLooseCells(target);
    }

    for (final _HtmlNode child in tableElem.children) {
      if (child is! _HtmlElement) {
        continue;
      }
      switch (child.tag) {
        case 'caption':
          if (captionInlines == null) {
            final List<MarkdownInlineNode> parsedCap = _buildNormalizedInlines(
              child.children,
              activeLink: activeLink,
              depth: depth + 1,
            );
            if (parsedCap.isNotEmpty) {
              captionInlines = parsedCap;
            }
          }
        case 'colgroup':
        case 'col':
          break;
        case 'thead':
          collectSectionRows(child.children, theadRows);
        case 'tbody':
          collectSectionRows(child.children, bodyRows);
        case 'tfoot':
          collectSectionRows(child.children, tfootRows);
        case 'tr':
          if (totalRows < maxRows) {
            flushLooseCells(bodyRows);
            final _ParsedRow? row = parseTr(child);
            if (row != null) {
              bodyRows.add(row);
              totalRows++;
            }
          }
        case 'th':
        case 'td':
          if (looseCells.length < maxColsBudget) {
            looseCells.add(
              _ParsedCell(
                children: _buildNormalizedInlineCell(
                  child.children,
                  activeLink: activeLink,
                  depth: depth + 2,
                ),
                alignment: _elemAlignment(child.attrs),
                colspan: _parseColspan(
                  child.attrs['colspan'],
                  remainingCols: maxColsBudget,
                  maxColspan: maxColspan,
                ),
                isTh: child.tag == 'th',
              ),
            );
          }
        default:
          break;
      }
    }
    flushLooseCells(bodyRows);

    final List<_ParsedRow> nonHeaderPool = <_ParsedRow>[
      ...bodyRows,
      ...tfootRows,
    ];

    _ParsedRow? promotedHeaderRow;
    final List<_ParsedRow> remainingRows = <_ParsedRow>[];

    if (theadRows.isNotEmpty) {
      promotedHeaderRow = theadRows.first;
      for (int i = 1; i < theadRows.length; i++) {
        // Extra <thead> rows render in body with bolded cells.
        remainingRows.add(
          _ParsedRow(<_ParsedCell>[
            for (final _ParsedCell c in theadRows[i].cells)
              _ParsedCell(
                children: c.children,
                alignment: c.alignment,
                colspan: c.colspan,
                isTh: true,
              ),
          ]),
        );
      }
      remainingRows.addAll(nonHeaderPool);
    } else if (nonHeaderPool.isNotEmpty) {
      final _ParsedRow first = nonHeaderPool.first;
      final bool isLeadingAllTh =
          first.cells.isNotEmpty &&
          first.cells.every((_ParsedCell cell) => cell.isTh);
      if (isLeadingAllTh) {
        promotedHeaderRow = first;
        remainingRows.addAll(nonHeaderPool.skip(1));
      } else {
        remainingRows.addAll(nonHeaderPool);
      }
    }

    List<TableCellNode> expandRow(_ParsedRow row, {required bool boldTh}) {
      final List<TableCellNode> expanded = <TableCellNode>[];
      for (final _ParsedCell cell in row.cells) {
        if (expanded.length >= maxColsBudget) {
          break;
        }
        final int span = cell.colspan.clamp(1, maxColsBudget - expanded.length);
        final List<MarkdownInlineNode> children =
            (boldTh && cell.isTh && cell.children.isNotEmpty)
            ? _freezeInlines(<MarkdownInlineNode>[
                createFrozenStrongNode(
                  children: cell.children,
                  delimiter: '**',
                  span: SourceSpan.zero,
                ),
              ])
            : cell.children;
        expanded.add(
          createFrozenTableCellNode(
            children: children,
            alignment: cell.alignment,
            span: SourceSpan.zero,
          ),
        );
        for (int p = 1; p < span; p++) {
          expanded.add(
            createFrozenTableCellNode(
              children: emptyFrozenInlineList,
              alignment: cell.alignment,
              span: SourceSpan.zero,
            ),
          );
        }
      }
      return expanded;
    }

    final List<TableCellNode> expandedHeaders = promotedHeaderRow == null
        ? const <TableCellNode>[]
        : expandRow(promotedHeaderRow, boldTh: false);

    final List<List<TableCellNode>> expandedRows = <List<TableCellNode>>[
      for (final _ParsedRow row in remainingRows) expandRow(row, boldTh: true),
    ];

    int maxCols = expandedHeaders.length;
    for (final List<TableCellNode> row in expandedRows) {
      if (row.length > maxCols) {
        maxCols = row.length;
      }
    }

    if (maxCols == 0) {
      if (captionInlines != null && captionInlines.isNotEmpty && _canAddBlock) {
        _blockCount++;
        final SourceSpan tSpan = _spanForElement(tableElem);
        if (_resolveHtml) {
          return HtmlBlockEntry(
            createFrozenParagraphNode(
              blockId: _nextNestedBlockId(idPrefix),
              children: captionInlines,
              span: tSpan,
            ),
          );
        }
        return HtmlBlockEntry(
          createFrozenAlignedBlockNode(
            blockId: _nextNestedBlockId(idPrefix),
            alignment: TableAlignment.center,
            children: _freezeBlocks(<MarkdownBlockNode>[
              createFrozenParagraphNode(
                blockId: _nextNestedBlockId(idPrefix),
                children: captionInlines,
                span: SourceSpan.zero,
              ),
            ]),
            anchorId: null,
            span: SourceSpan.zero,
          ),
        );
      }
      return null;
    }

    List<TableCellNode> padRow(List<TableCellNode> row) {
      if (row.length >= maxCols) {
        return _freezeCells(row);
      }
      return _freezeCells(<TableCellNode>[
        ...row,
        for (int c = row.length; c < maxCols; c++) _emptyFrozenTableCell,
      ]);
    }

    final List<TableCellNode> finalHeaders = expandedHeaders.isEmpty
        ? emptyFrozenTableCellList
        : padRow(expandedHeaders);
    final List<List<TableCellNode>> finalRows = _freezeRows(
      <List<TableCellNode>>[
        for (final List<TableCellNode> row in expandedRows) padRow(row),
      ],
    );

    final List<TableAlignment> alignments =
        freezeFreshList<TableAlignment>(<TableAlignment>[
          for (int c = 0; c < maxCols; c++)
            c < finalHeaders.length
                ? finalHeaders[c].alignment
                : TableAlignment.none,
        ]);

    if (!_canAddBlock) {
      return null;
    }
    _blockCount++;
    return HtmlBlockEntry(
      createFrozenTableNode(
        blockId: _nextNestedBlockId(idPrefix),
        alignments: alignments,
        headers: finalHeaders,
        rows: finalRows,
        span: _spanForElement(tableElem),
      ),
      tableCaption: captionInlines,
    );
  }

  List<MarkdownInlineNode> _buildNormalizedInlineCell(
    List<_HtmlNode> nodes, {
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    final List<MarkdownInlineNode> raw = <MarkdownInlineNode>[];
    _appendCellInlines(nodes, out: raw, activeLink: null, depth: depth);
    return _applyActiveLink(_normalizeInlineList(raw), activeLink);
  }

  void _appendCellInlines(
    List<_HtmlNode> nodes, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddInline) {
      return;
    }
    for (int i = 0; i < nodes.length; i++) {
      if (!_canAddInline) {
        break;
      }
      final _HtmlNode node = nodes[i];
      if (node is _HtmlText) {
        _appendInlineNode(node, out: out, activeLink: activeLink, depth: depth);
        continue;
      }
      if (node is _HtmlElement) {
        if (node.tag == 'pre') {
          final String text = _extractVerbatimPreText(
            node,
            maxDepth: budgets.maxHtmlBlockDepth,
          );
          if (text.isNotEmpty) {
            final CodeSpanNode code = CodeSpanNode(text);
            out.add(
              activeLink == null
                  ? code
                  : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[code]),
            );
            _inlineCount++;
          }
        } else if (node.tag == 'table') {
          // Flatten nested tables inside a cell safely without recursion blowup.
          final List<MarkdownInlineNode> nested = _flattenTableInlines(
            node,
            activeLink: activeLink,
            depth: depth + 1,
          );
          if (nested.isNotEmpty) {
            if (out.isNotEmpty && out.last is! InlineBreakNode) {
              out.add(const InlineBreakNode());
            }
            out.addAll(nested);
          }
        } else if (_isBlockElement(node) && node.tag != 'a') {
          if (out.isNotEmpty && out.last is! InlineBreakNode) {
            out.add(const InlineBreakNode());
          }
          _appendCellInlines(
            node.children,
            out: out,
            activeLink: activeLink,
            depth: depth + 1,
          );
          if (i + 1 < nodes.length &&
              out.isNotEmpty &&
              out.last is! InlineBreakNode) {
            out.add(const InlineBreakNode());
          }
        } else {
          _appendInlineNode(
            node,
            out: out,
            activeLink: activeLink,
            depth: depth,
          );
        }
      }
    }
  }

  List<MarkdownInlineNode> _flattenTableInlines(
    _HtmlElement tableElem, {
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddInline) {
      return emptyFrozenInlineList;
    }
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];

    void walk(List<_HtmlNode> nodes, int d) {
      if (d >= budgets.maxHtmlBlockDepth || !_canAddInline) {
        return;
      }
      for (final _HtmlNode n in nodes) {
        if (!_canAddInline) {
          return;
        }
        if (n is _HtmlText) {
          _appendInlineNode(n, out: out, activeLink: activeLink, depth: d);
        } else if (n is _HtmlElement) {
          if (n.tag == 'td' || n.tag == 'th') {
            if (out.isNotEmpty && out.last is! InlineBreakNode) {
              out.add(const TextNode(' '));
            }
            walk(n.children, d + 1);
          } else if (n.tag == 'tr') {
            if (out.isNotEmpty && out.last is! InlineBreakNode) {
              out.add(const InlineBreakNode());
            }
            walk(n.children, d + 1);
          } else {
            walk(n.children, d + 1);
          }
        }
      }
    }

    walk(tableElem.children, depth);
    return out;
  }

  List<MarkdownInlineNode> _buildNormalizedInlines(
    List<_HtmlNode> nodes, {
    required _HtmlLinkContext? activeLink,
    required int depth,
  }) {
    final List<MarkdownInlineNode> raw = <MarkdownInlineNode>[];
    for (final _HtmlNode node in nodes) {
      if (!_canAddInline) {
        break;
      }
      _appendInlineNode(node, out: raw, activeLink: null, depth: depth);
    }
    return _applyActiveLink(_normalizeInlineList(raw), activeLink);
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
      _inlineCount++;
      out.add(_buildHtmlLinkNode(activeLink, List<MarkdownInlineNode>.of(run)));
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

  void _appendInlineNode(
    _HtmlNode node, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
    required int depth,
    bool preserveWhitespace = false,
  }) {
    if (depth >= budgets.maxHtmlBlockDepth || !_canAddInline) {
      return;
    }
    if (node is _HtmlText) {
      final String collapsed = preserveWhitespace
          ? node.rawText
          : _collapseAsciiWhitespace(node.rawText);
      final String text = decodeHtmlEntities(collapsed);
      if (text.isEmpty) {
        return;
      }
      if (_resolveHtml &&
          options.gfmAutolinks &&
          activeLink == null &&
          !preserveWhitespace) {
        final List<TextAutolinkMatch> links = findGithubTextAutolinks(
          text,
          sanitizeUrls: sanitizeUrls,
          urlPolicy: urlPolicy,
        );
        if (links.isNotEmpty) {
          int cursor = 0;
          for (final TextAutolinkMatch link in links) {
            if (!_canAddInline) {
              break;
            }
            if (link.start > cursor) {
              _inlineCount++;
              out.add(TextNode(text.substring(cursor, link.start)));
            }
            _inlineCount++;
            out.add(
              createFrozenLinkNode(
                destination: link.href,
                title: null,
                children: _freezeInlines(<MarkdownInlineNode>[
                  TextNode(link.label),
                ]),
                isAutolink: true,
                anchorId: null,
                anchorName: null,
                span: SourceSpan.zero,
              ),
            );
            cursor = link.end;
          }
          if (cursor < text.length && _canAddInline) {
            _inlineCount++;
            out.add(TextNode(text.substring(cursor)));
          }
          return;
        }
      }
      final TextNode textNode = TextNode(text);
      _inlineCount++;
      out.add(
        activeLink == null
            ? textNode
            : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[textNode]),
      );
      return;
    }

    if (node is! _HtmlElement) {
      return;
    }
    final String tag = node.tag;

    if (tag == 'br') {
      _inlineCount++;
      out.add(const InlineBreakNode());
      return;
    }

    if (tag == 'img') {
      final ImageNode? img = _parseImageElement(
        node,
        resolveHtml: _resolveHtml,
        sanitizeUrls: sanitizeUrls,
        imageUrlPolicy: _imageUrlPolicy,
        span: _spanForElement(node),
      );
      if (img != null) {
        _inlineCount++;
        out.add(
          activeLink == null
              ? img
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[img]),
        );
      }
      return;
    }

    if (tag == 'picture') {
      final MarkdownInlineNode? pic = _parsePictureElement(
        node,
        resolveHtml: _resolveHtml,
        sanitizeUrls: sanitizeUrls,
        imageUrlPolicy: _imageUrlPolicy,
        span: _spanForElement(node),
      );
      if (pic != null) {
        _inlineCount++;
        out.add(
          activeLink == null
              ? pic
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[pic]),
        );
      }
      return;
    }

    if (tag == 'code' || (_resolveHtml && tag == 'tt')) {
      if (_containsOnlySimpleCodeChildren(node.children)) {
        final String codeText = _extractCodeLiteral(node.children);
        final CodeSpanNode span = CodeSpanNode(codeText);
        _inlineCount++;
        out.add(
          activeLink == null
              ? span
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[span]),
        );
      } else {
        final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
        for (final _HtmlNode child in node.children) {
          _appendInlineNode(
            child,
            out: inner,
            activeLink: activeLink,
            depth: depth + 1,
            preserveWhitespace: true,
          );
        }
        if (inner.isNotEmpty) {
          out
            ..add(RawHtmlInlineNode('<$tag>'))
            ..addAll(inner)
            ..add(RawHtmlInlineNode('</$tag>'));
          _inlineCount += 2;
        }
      }
      return;
    }

    if (tag == 'a') {
      if (_resolveHtml) {
        final String? id = _extractCleanId(node.attrs);
        final String? name = _extractCleanName(node.attrs);
        final _HtmlLinkContext? ownLink = _extractLinkContext(
          node.attrs,
          anchorId: id,
          anchorName: name,
        );
        final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
        for (final _HtmlNode child in node.children) {
          _appendInlineNode(
            child,
            out: inner,
            activeLink: null,
            depth: depth + 1,
            preserveWhitespace: preserveWhitespace,
          );
        }
        final SourceSpan aSpan = _spanForElement(node);
        if (ownLink != null && !ownLink.isBlocked) {
          if (inner.isNotEmpty || id != null || name != null) {
            _inlineCount++;
            out.add(_buildHtmlLinkNode(ownLink, inner, span: aSpan));
          }
          return;
        }
        if (id != null || name != null) {
          _inlineCount++;
          out.add(
            createFrozenAnchorInlineNode(
              id: id ?? name!,
              name: name,
              children: _freezeInlines(inner),
              hasExplicitId: id != null,
              span: aSpan,
            ),
          );
          return;
        }
        if (ownLink != null && ownLink.isBlocked) {
          if (inner.isNotEmpty) {
            _inlineCount++;
            out.add(_buildHtmlLinkNode(ownLink, inner, span: aSpan));
          }
          return;
        }
        if (inner.isEmpty) {
          return;
        }
        if (activeLink != null) {
          _inlineCount++;
          out.add(_buildHtmlLinkNode(activeLink, inner, span: aSpan));
        } else {
          out.addAll(inner);
        }
        return;
      }
      final String? anchorId = _extractAnchorId(node.attrs);
      if (anchorId != null) {
        _inlineCount++;
        out.add(
          createFrozenAnchorInlineNode(
            id: anchorId,
            name: null,
            children: emptyFrozenInlineList,
            hasExplicitId: true,
            span: SourceSpan.zero,
          ),
        );
      }
      final _HtmlLinkContext? linkCtx =
          _extractLinkContext(node.attrs) ?? activeLink;
      final List<MarkdownInlineNode> inner = <MarkdownInlineNode>[];
      for (final _HtmlNode child in node.children) {
        _appendInlineNode(
          child,
          out: inner,
          activeLink: null,
          depth: depth + 1,
          preserveWhitespace: preserveWhitespace,
        );
      }
      if (inner.isEmpty) {
        return;
      }
      if (linkCtx != null) {
        _inlineCount++;
        out.add(_buildHtmlLinkNode(linkCtx, inner));
      } else {
        out.addAll(inner);
      }
      return;
    }

    final List<MarkdownInlineNode> children = <MarkdownInlineNode>[];
    for (final _HtmlNode child in node.children) {
      if (!_canAddInline) {
        break;
      }
      _appendInlineNode(
        child,
        out: children,
        activeLink: null,
        depth: depth + 1,
        preserveWhitespace: preserveWhitespace,
      );
    }

    if (tag == 'kbd') {
      final List<MarkdownInlineNode> normalized = _freezeInlines(
        _normalizeInlineList(children),
      );
      _inlineCount++;
      final KbdInlineNode kbd = createFrozenKbdInlineNode(
        children: normalized,
        span: SourceSpan.zero,
      );
      out.add(
        activeLink == null
            ? kbd
            : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[kbd]),
      );
      return;
    }

    if (tag == 'abbr') {
      final List<MarkdownInlineNode> normalized = _freezeInlines(
        _normalizeInlineList(children),
      );
      if (_resolveHtml) {
        _wrapOrAddInlines(normalized, out: out, activeLink: activeLink);
        return;
      }
      final String title = (node.attrs['title'] ?? '').trim();
      if (title.isNotEmpty) {
        _inlineCount++;
        final AbbrInlineNode abbr = createFrozenAbbrInlineNode(
          title: title,
          children: normalized,
          span: SourceSpan.zero,
        );
        out.add(
          activeLink == null
              ? abbr
              : _buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[abbr]),
        );
      } else {
        _wrapOrAddInlines(normalized, out: out, activeLink: activeLink);
      }
      return;
    }

    if (children.isEmpty) {
      final String? anchorId = _resolveHtml
          ? _extractCleanId(node.attrs)
          : _extractAnchorId(node.attrs);
      if (anchorId != null) {
        _inlineCount++;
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
      return;
    }

    if (_resolveHtml &&
        (tag == 'cite' ||
            tag == 'dfn' ||
            tag == 'u' ||
            tag == 'center' ||
            tag == 'fieldset' ||
            tag == 'legend' ||
            tag == 'label' ||
            tag == 'video' ||
            tag == 'svg' ||
            tag == 'text')) {
      final String? anchorId = _extractCleanId(node.attrs);
      if (anchorId != null) {
        _inlineCount++;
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
      _wrapOrAddInlines(children, out: out, activeLink: activeLink);
      return;
    }

    switch (tag) {
      case 'strong':
      case 'b':
        _inlineCount++;
        final StrongNode strong = createFrozenStrongNode(
          children: _freezeInlines(children),
          delimiter: '**',
          span: SourceSpan.zero,
        );
        _wrapOrAddInline(strong, out: out, activeLink: activeLink);
      case 'em':
      case 'i':
      case 'cite':
      case 'dfn':
        _inlineCount++;
        final EmphasisNode em = createFrozenEmphasisNode(
          children: _freezeInlines(children),
          delimiter: '*',
          span: SourceSpan.zero,
        );
        _wrapOrAddInline(em, out: out, activeLink: activeLink);
      case 'del':
      case 's':
      case 'strike':
        _inlineCount++;
        final StrikethroughNode del = createFrozenStrikethroughNode(
          children: _freezeInlines(children),
          span: SourceSpan.zero,
        );
        _wrapOrAddInline(del, out: out, activeLink: activeLink);
      case 'mark':
        _inlineCount++;
        final HighlightNode mark = createFrozenHighlightNode(
          children: _freezeInlines(children),
          span: SourceSpan.zero,
        );
        _wrapOrAddInline(mark, out: out, activeLink: activeLink);
      case 'sub':
        _inlineCount++;
        final SubscriptNode sub = createFrozenSubscriptNode(
          children: _freezeInlines(children),
          span: SourceSpan.zero,
        );
        _wrapOrAddInline(sub, out: out, activeLink: activeLink);
      case 'sup':
        _inlineCount++;
        final SuperscriptNode sup = createFrozenSuperscriptNode(
          children: _freezeInlines(children),
          span: SourceSpan.zero,
        );
        _wrapOrAddInline(sup, out: out, activeLink: activeLink);
      case 'u':
      case 'ins':
        _emitRawTagPair(
          open: '<$tag>',
          close: '</$tag>',
          children: children,
          out: out,
          activeLink: activeLink,
        );
      case 'small':
        _emitRawTagPair(
          open: '<small>',
          close: '</small>',
          children: children,
          out: out,
          activeLink: activeLink,
        );
      case 'q':
        _emitRawTagPair(
          open: '<q>',
          close: '</q>',
          children: children,
          out: out,
          activeLink: activeLink,
        );
      case 'samp':
        _emitRawTagPair(
          open: '<samp>',
          close: '</samp>',
          children: children,
          out: out,
          activeLink: activeLink,
        );
      case 'var':
        _emitRawTagPair(
          open: '<var>',
          close: '</var>',
          children: children,
          out: out,
          activeLink: activeLink,
        );
      default:
        final String? anchorId = _resolveHtml
            ? _extractCleanId(node.attrs)
            : _extractAnchorId(node.attrs);
        if (anchorId != null) {
          _inlineCount++;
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
        _wrapOrAddInlines(children, out: out, activeLink: activeLink);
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
      out.add(_buildHtmlLinkNode(activeLink, <MarkdownInlineNode>[node]));
    }
  }

  void _wrapOrAddInlines(
    List<MarkdownInlineNode> nodes, {
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
  }) {
    if (activeLink == null) {
      out.addAll(nodes);
    } else {
      out.add(_buildHtmlLinkNode(activeLink, nodes));
    }
  }

  void _emitRawTagPair({
    required String open,
    required String close,
    required List<MarkdownInlineNode> children,
    required List<MarkdownInlineNode> out,
    required _HtmlLinkContext? activeLink,
  }) {
    _inlineCount += 2;
    final List<MarkdownInlineNode> wrapped = <MarkdownInlineNode>[
      RawHtmlInlineNode(open),
      ...children,
      RawHtmlInlineNode(close),
    ];
    _wrapOrAddInlines(wrapped, out: out, activeLink: activeLink);
  }

  _HtmlLinkContext? _extractLinkContext(
    Map<String, String> attrs, {
    String? anchorId,
    String? anchorName,
  }) {
    final String? rawHref = attrs['href'];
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
      title: _cleanAttrText(attrs['title']),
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

bool _isBlockElement(_HtmlElement elem) {
  switch (elem.tag) {
    case 'address':
    case 'article':
    case 'aside':
    case 'blockquote':
    case 'center':
    case 'details':
    case 'div':
    case 'dl':
    case 'fieldset':
    case 'figure':
    case 'footer':
    case 'h1':
    case 'h2':
    case 'h3':
    case 'h4':
    case 'h5':
    case 'h6':
    case 'header':
    case 'hr':
    case 'main':
    case 'nav':
    case 'ol':
    case 'p':
    case 'pre':
    case 'section':
    case 'table':
    case 'ul':
      return true;
    case 'a':
      return elem.children.any(
        (_HtmlNode child) => child is _HtmlElement && _isBlockElement(child),
      );
    default:
      return false;
  }
}

TableAlignment _extractAlignment(
  Map<String, String> attrs, {
  bool resolveHtml = false,
}) {
  final String? alignAttr = attrs['align'];
  if (alignAttr != null) {
    final TableAlignment parsed = _parseAlignmentKeyword(alignAttr);
    if (parsed != TableAlignment.none) {
      return parsed;
    }
  }
  if (!resolveHtml) {
    final String? styleAttr = attrs['style'];
    if (styleAttr != null && styleAttr.isNotEmpty) {
      final TableAlignment parsed = _parseTextAlignFromStyle(styleAttr);
      if (parsed != TableAlignment.none) {
        return parsed;
      }
    }
  }
  return TableAlignment.none;
}

TableAlignment _parseAlignmentKeyword(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'center':
      return TableAlignment.center;
    case 'right':
    case 'end':
      return TableAlignment.right;
    case 'left':
    case 'start':
      return TableAlignment.left;
    default:
      return TableAlignment.none;
  }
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
        final TableAlignment parsed = _parseAlignmentKeyword(val);
        if (parsed != TableAlignment.none) {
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
  final int? parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed <= 1) {
    return 1;
  }
  final int bounded = parsed > maxColspan ? maxColspan : parsed;
  return bounded > remainingCols ? remainingCols : bounded;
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
  while (i < len && _isAsciiWhitespace(raw.codeUnitAt(i))) {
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

String? _extractAnchorId(Map<String, String> attrs) =>
    _nonEmptyOrNull(attrs['id']) ?? _nonEmptyOrNull(attrs['name']);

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

String? _normalizeHtmlAlignAttr(String? raw) {
  if (raw == null) {
    return null;
  }
  switch (raw.trim().toLowerCase()) {
    case 'left':
      return 'left';
    case 'right':
      return 'right';
    case 'center':
      return 'center';
    default:
      return null;
  }
}

/// The source of the `<img>` element [img], or `''` when it has none and
/// gives no image.
String _imageElementSource(_HtmlElement img) => (img.attrs['src'] ?? '').trim();

ImageNode? _parseImageElement(
  _HtmlElement img, {
  bool resolveHtml = false,
  bool sanitizeUrls = false,
  MarkdownUrlPolicy imageUrlPolicy = const MarkdownUrlPolicy(),
  SourceSpan span = SourceSpan.zero,
}) {
  final String src = _imageElementSource(img);
  if (src.isEmpty) {
    return null;
  }
  if (!resolveHtml) {
    return createFrozenImageNode(
      destination: src,
      alt: img.attrs['alt'] ?? '',
      title: img.attrs['title'],
      width: _parseHtmlDimension(img.attrs['width']),
      height: _parseHtmlDimension(img.attrs['height']),
      widthText: null,
      heightText: null,
      align: null,
      children: emptyFrozenInlineList,
      span: SourceSpan.zero,
    );
  }
  final String? widthText = _nonEmptyOrNull(img.attrs['width']);
  final String? heightText = _nonEmptyOrNull(img.attrs['height']);
  final String? align = _normalizeHtmlAlignAttr(img.attrs['align']);
  final String? rawTitle = img.attrs['title'];
  final String? title = rawTitle == null ? null : truncateAtC0Control(rawTitle);
  final String alt = truncateAtC0Control(img.attrs['alt'] ?? '');
  final int? width = _parseHtmlDimension(widthText);
  final int? height = _parseHtmlDimension(heightText);
  if (sanitizeUrls && !imageUrlPolicy.isAllowed(src)) {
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
    destination: src,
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
  _HtmlElement picture, {
  bool resolveHtml = false,
  bool sanitizeUrls = false,
  MarkdownUrlPolicy imageUrlPolicy = const MarkdownUrlPolicy(),
  SourceSpan span = SourceSpan.zero,
}) {
  if (!resolveHtml) {
    String darkSource = '';
    String lightFallback = '';
    ImageNode? fallbackImg;

    for (final _HtmlNode child in picture.children) {
      if (child is! _HtmlElement) {
        continue;
      }
      if (child.tag == 'source') {
        final String media = (child.attrs['media'] ?? '').toLowerCase();
        final String candidate = _extractFirstSrcsetUrl(
          child.attrs['srcset'] ?? '',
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
      } else if (child.tag == 'img' && fallbackImg == null) {
        fallbackImg = _parseImageElement(child);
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
  final _HtmlElement? image;

  /// What [children] give.
  static _PictureSources of(
    List<_HtmlNode> children, {
    required bool sanitizeUrls,
    required MarkdownUrlPolicy imageUrlPolicy,
  }) {
    _PictureSources sources = none;
    for (int i = children.length - 1; i >= 0; i--) {
      sources = sources.after(
        children[i],
        sanitizeUrls: sanitizeUrls,
        imageUrlPolicy: imageUrlPolicy,
      );
    }
    return sources;
  }

  /// What [child] followed by the children that give this one gives.
  _PictureSources after(
    _HtmlNode child, {
    required bool sanitizeUrls,
    required MarkdownUrlPolicy imageUrlPolicy,
  }) {
    if (child is! _HtmlElement) {
      return this;
    }
    if (child.tag == 'source') {
      final String media = (child.attrs['media'] ?? '').toLowerCase();
      final String rawSrcset = (child.attrs['srcset'] ?? '').trim();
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
    if (child.tag == 'img' && _imageElementSource(child).isNotEmpty) {
      return _PictureSources(darkSource, lightSourceSet, child);
    }
    return this;
  }

  /// The node a picture whose children give this draws, at [span].
  MarkdownInlineNode? toNode({
    required bool sanitizeUrls,
    required MarkdownUrlPolicy imageUrlPolicy,
    required SourceSpan span,
  }) {
    final _HtmlElement? image = this.image;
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
      _isAsciiWhitespace(mediaLower.codeUnitAt(p))) {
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
      if (_isAsciiWhitespace(trimmed.codeUnitAt(i))) {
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
    if (_isAsciiWhitespace(firstEntry.codeUnitAt(i))) {
      return firstEntry.substring(0, i);
    }
  }
  return firstEntry;
}

String? _extractPreLanguage(_HtmlElement preElem) {
  final String? onPre = _extractLanguageClass(preElem.attrs['class']);
  if (onPre != null) {
    return onPre;
  }
  for (final _HtmlNode child in preElem.children) {
    if (child is _HtmlElement && child.tag == 'code') {
      final String? onCode = _extractLanguageClass(child.attrs['class']);
      if (onCode != null) {
        return onCode;
      }
    }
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
    while (start < len && _isAsciiWhitespace(classAttr.codeUnitAt(start))) {
      start++;
    }
    if (start >= len) {
      break;
    }
    int end = start;
    while (end < len && !_isAsciiWhitespace(classAttr.codeUnitAt(end))) {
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

String _extractVerbatimPreText(_HtmlElement preElem, {required int maxDepth}) {
  if (maxDepth <= 0) {
    return '';
  }
  final StringBuffer out = StringBuffer();
  final List<_HtmlNode> topChildren = preElem.children;
  int startIndex = 0;
  if (topChildren.isNotEmpty && topChildren.first is _HtmlText) {
    String firstRaw = (topChildren.first as _HtmlText).rawText;
    if (firstRaw.startsWith('\r\n')) {
      firstRaw = firstRaw.substring(2);
    } else if (firstRaw.startsWith('\n') || firstRaw.startsWith('\r')) {
      firstRaw = firstRaw.substring(1);
    }
    out.write(decodeHtmlEntities(firstRaw));
    startIndex = 1;
  }

  void walk(List<_HtmlNode> nodes, int start, int depth) {
    if (depth >= maxDepth) {
      return;
    }
    for (int i = start; i < nodes.length; i++) {
      final _HtmlNode node = nodes[i];
      if (node is _HtmlText) {
        out.write(decodeHtmlEntities(node.rawText));
      } else if (node is _HtmlElement) {
        if (node.tag == 'br') {
          out.write('\n');
        } else {
          walk(node.children, 0, depth + 1);
        }
      }
    }
  }

  walk(topChildren, startIndex, 0);
  return out.toString();
}

bool _containsOnlySimpleCodeChildren(List<_HtmlNode> nodes) {
  for (final _HtmlNode node in nodes) {
    if (node is _HtmlElement) {
      if (node.tag == 'br') {
        continue;
      }
      return false;
    }
  }
  return true;
}

String _extractCodeLiteral(List<_HtmlNode> nodes) {
  final StringBuffer out = StringBuffer();
  for (final _HtmlNode node in nodes) {
    if (node is _HtmlText) {
      out.write(decodeHtmlEntities(node.rawText));
    } else if (node is _HtmlElement && node.tag == 'br') {
      out.write('\n');
    }
  }
  return out.toString();
}

bool _isAllAsciiWhitespace(String input) {
  for (int i = 0; i < input.length; i++) {
    if (!_isAsciiWhitespace(input.codeUnitAt(i))) {
      return false;
    }
  }
  return true;
}

String _collapseAsciiWhitespace(String input) {
  StringBuffer? out;
  int last = 0;
  int i = 0;
  final int len = input.length;

  while (i < len) {
    final int cu = input.codeUnitAt(i);
    if (!_isAsciiWhitespace(cu)) {
      i++;
      continue;
    }
    int end = i + 1;
    while (end < len && _isAsciiWhitespace(input.codeUnitAt(end))) {
      end++;
    }
    if (end - i > 1 || cu != 0x20) {
      out ??= StringBuffer();
      if (i > last) {
        out.write(input.substring(last, i));
      }
      out.writeCharCode(0x20);
      last = end;
    }
    i = end;
  }

  if (out == null) {
    return input;
  }
  if (last < len) {
    out.write(input.substring(last));
  }
  return out.toString();
}

List<MarkdownInlineNode> _normalizeInlineList(List<MarkdownInlineNode> raw) {
  if (raw.isEmpty) {
    return emptyFrozenInlineList;
  }
  final _InlineSpaceNormalizer normalizer = _InlineSpaceNormalizer();
  final List<MarkdownInlineNode> pass1 = normalizer.normalizeList(raw);
  return _trimTrailingSpaces(pass1);
}

final class _InlineSpaceNormalizer {
  bool atStartOrAfterSpace = true;

  List<MarkdownInlineNode> normalizeList(List<MarkdownInlineNode> nodes) {
    final List<MarkdownInlineNode> out = <MarkdownInlineNode>[];
    for (final MarkdownInlineNode node in nodes) {
      final MarkdownInlineNode? normalized = _normalizeNode(node);
      if (normalized == null) {
        continue;
      }
      if (normalized is InlineBreakNode || normalized is HardBreakNode) {
        _trimTrailingSpacesInPlace(out);
        out.add(normalized);
        continue;
      }
      if (normalized is RawHtmlInlineNode &&
          normalized.html.startsWith('</') &&
          out.isNotEmpty &&
          out.last is RawHtmlInlineNode &&
          (out.last as RawHtmlInlineNode).html ==
              '<${normalized.html.substring(2)}') {
        out.removeLast();
        continue;
      }
      if (normalized is TextNode && out.isNotEmpty && out.last is TextNode) {
        final TextNode prev = out.last as TextNode;
        out[out.length - 1] = TextNode(prev.text + normalized.text);
      } else {
        out.add(normalized);
      }
    }
    return out;
  }

  MarkdownInlineNode? _normalizeNode(MarkdownInlineNode node) {
    switch (node) {
      case TextNode():
        String s = node.text;
        if (atStartOrAfterSpace && s.startsWith(' ')) {
          s = s.substring(1);
        }
        if (s.isEmpty) {
          return null;
        }
        atStartOrAfterSpace = s.endsWith(' ');
        return TextNode(s);
      case InlineBreakNode():
      case HardBreakNode():
        atStartOrAfterSpace = true;
        return node;
      case SoftBreakNode():
        if (atStartOrAfterSpace) {
          return null;
        }
        atStartOrAfterSpace = true;
        return const TextNode(' ');
      case CodeSpanNode():
      case ImageNode():
      case PictureInlineNode():
      case MathInlineNode():
      case FootnoteRefNode():
      case KbdInlineNode():
      case AbbrInlineNode():
        atStartOrAfterSpace = false;
        return node;
      case AnchorInlineNode():
        final List<MarkdownInlineNode> rawChildren = rawAnchorChildren(node);
        if (rawChildren.isEmpty) {
          return node;
        }
        final List<MarkdownInlineNode> children = normalizeList(rawChildren);
        return createFrozenAnchorInlineNode(
          id: node.id,
          name: node.name,
          children: _freezeInlines(children),
          hasExplicitId: rawAnchorHasExplicitId(node),
          span: node.span,
        );
      case RawHtmlInlineNode():
        if (node.html == '<q>') {
          atStartOrAfterSpace = true;
        } else if (node.html == '</q>') {
          atStartOrAfterSpace = false;
        }
        return node;
      case StrongNode():
        final List<MarkdownInlineNode> children = normalizeList(
          rawStrongChildren(node),
        );
        return children.isEmpty
            ? null
            : createFrozenStrongNode(
                children: _freezeInlines(children),
                delimiter: node.delimiter,
                span: node.span,
              );
      case EmphasisNode():
        final List<MarkdownInlineNode> children = normalizeList(
          rawEmphasisChildren(node),
        );
        return children.isEmpty
            ? null
            : createFrozenEmphasisNode(
                children: _freezeInlines(children),
                delimiter: node.delimiter,
                span: node.span,
              );
      case StrikethroughNode():
        final List<MarkdownInlineNode> children = normalizeList(
          rawStrikethroughChildren(node),
        );
        return children.isEmpty
            ? null
            : createFrozenStrikethroughNode(
                children: _freezeInlines(children),
                span: node.span,
              );
      case HighlightNode():
        final List<MarkdownInlineNode> children = normalizeList(
          rawHighlightChildren(node),
        );
        return children.isEmpty
            ? null
            : createFrozenHighlightNode(
                children: _freezeInlines(children),
                span: node.span,
              );
      case SubscriptNode():
        final List<MarkdownInlineNode> children = normalizeList(
          rawSubscriptChildren(node),
        );
        return children.isEmpty
            ? null
            : createFrozenSubscriptNode(
                children: _freezeInlines(children),
                span: node.span,
              );
      case SuperscriptNode():
        final List<MarkdownInlineNode> children = normalizeList(
          rawSuperscriptChildren(node),
        );
        return children.isEmpty
            ? null
            : createFrozenSuperscriptNode(
                children: _freezeInlines(children),
                span: node.span,
              );
      case LinkNode():
        final bool hasAnchor =
            rawLinkAnchorId(node) != null || rawLinkAnchorName(node) != null;
        final List<MarkdownInlineNode> rawChildren = rawLinkChildren(node);
        if (rawChildren.isEmpty) {
          return hasAnchor ? node : null;
        }
        final List<MarkdownInlineNode> children = normalizeList(rawChildren);
        if (children.isEmpty && !hasAnchor) {
          return null;
        }
        return _rebuildLinkNode(node, children);
    }
  }
}

List<MarkdownInlineNode> _trimTrailingSpaces(List<MarkdownInlineNode> nodes) {
  if (nodes.isEmpty) {
    return emptyFrozenInlineList;
  }
  _countHtmlInlineTrimSteps(nodes.length);
  final List<MarkdownInlineNode> copy = List<MarkdownInlineNode>.of(nodes);
  _trimTrailingSpacesInPlace(copy);
  return _freezeInlines(copy);
}

/// Removes the trailing space of [copy]'s last text, in place, looking
/// through the containers that end it.
///
/// An anchor, an empty link that names an anchor, and a raw tag (other than
/// `</q>`) at the end, when something stands before it, are set aside while
/// the rest is trimmed and are put back after it, a raw tag only when
/// something is left before it. The run of such nodes is walked once, so
/// the work grows with the nodes the trim passes, however long the run.
void _trimTrailingSpacesInPlace(List<MarkdownInlineNode> copy) {
  // Nodes set aside, the last node of the list first.
  List<MarkdownInlineNode>? setAside;
  while (copy.isNotEmpty) {
    _countHtmlInlineTrimSteps();
    final MarkdownInlineNode last = copy.last;
    if (last is TextNode) {
      final String trimmed = last.text.endsWith(' ')
          ? last.text.substring(0, last.text.length - 1)
          : last.text;
      if (trimmed.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = TextNode(trimmed);
      break;
    }
    if (last is StrongNode) {
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawStrongChildren(last),
      );
      if (inner.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = createFrozenStrongNode(
        children: _freezeInlines(inner),
        delimiter: last.delimiter,
        span: last.span,
      );
      break;
    }
    if (last is EmphasisNode) {
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawEmphasisChildren(last),
      );
      if (inner.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = createFrozenEmphasisNode(
        children: _freezeInlines(inner),
        delimiter: last.delimiter,
        span: last.span,
      );
      break;
    }
    if (last is StrikethroughNode) {
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawStrikethroughChildren(last),
      );
      if (inner.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = createFrozenStrikethroughNode(
        children: _freezeInlines(inner),
        span: last.span,
      );
      break;
    }
    if (last is HighlightNode) {
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawHighlightChildren(last),
      );
      if (inner.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = createFrozenHighlightNode(
        children: _freezeInlines(inner),
        span: last.span,
      );
      break;
    }
    if (last is SubscriptNode) {
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawSubscriptChildren(last),
      );
      if (inner.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = createFrozenSubscriptNode(
        children: _freezeInlines(inner),
        span: last.span,
      );
      break;
    }
    if (last is SuperscriptNode) {
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawSuperscriptChildren(last),
      );
      if (inner.isEmpty) {
        copy.removeLast();
        continue;
      }
      copy[copy.length - 1] = createFrozenSuperscriptNode(
        children: _freezeInlines(inner),
        span: last.span,
      );
      break;
    }
    if (last is AnchorInlineNode) {
      final List<MarkdownInlineNode> rawChildren = rawAnchorChildren(last);
      if (rawChildren.isEmpty) {
        if (copy.length >= 2) {
          (setAside ??= <MarkdownInlineNode>[]).add(copy.removeLast());
          continue;
        }
        break;
      }
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(rawChildren);
      final AnchorInlineNode updated = createFrozenAnchorInlineNode(
        id: last.id,
        name: last.name,
        children: _freezeInlines(inner),
        hasExplicitId: rawAnchorHasExplicitId(last),
        span: last.span,
      );
      if (inner.isEmpty && copy.length >= 2) {
        copy.removeLast();
        (setAside ??= <MarkdownInlineNode>[]).add(updated);
        continue;
      }
      copy[copy.length - 1] = updated;
      break;
    }
    if (last is LinkNode) {
      final bool hasAnchor =
          rawLinkAnchorId(last) != null || rawLinkAnchorName(last) != null;
      final List<MarkdownInlineNode> inner = _trimTrailingSpaces(
        rawLinkChildren(last),
      );
      if (inner.isEmpty) {
        if (!hasAnchor) {
          copy.removeLast();
          continue;
        }
        final LinkNode emptyLink = _rebuildLinkNode(
          last,
          emptyFrozenInlineList,
        );
        if (copy.length >= 2) {
          copy.removeLast();
          (setAside ??= <MarkdownInlineNode>[]).add(emptyLink);
          continue;
        }
        copy[copy.length - 1] = emptyLink;
        break;
      }
      copy[copy.length - 1] = _rebuildLinkNode(last, inner);
      break;
    }
    if (last is RawHtmlInlineNode && last.html != '</q>') {
      // Trim trailing space inside transparent wrapper tags (e.g. `<u>hi </u>`),
      // but keep the raw tag token itself.
      if (copy.length >= 2) {
        (setAside ??= <MarkdownInlineNode>[]).add(copy.removeLast());
        continue;
      }
    }
    break;
  }
  if (setAside == null) {
    return;
  }
  _countHtmlInlineTrimSteps(setAside.length);
  for (int i = setAside.length - 1; i >= 0; i--) {
    final MarkdownInlineNode node = setAside[i];
    if (copy.isEmpty && node is RawHtmlInlineNode) {
      continue;
    }
    copy.add(node);
  }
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
  final List<HtmlBlockEntry>? rawEntries = fragment.entries;
  List<HtmlBlockEntry>? shiftedEntries;
  if (rawEntries != null) {
    final List<HtmlBlockEntry> list = <HtmlBlockEntry>[
      for (int i = 0; i < rawEntries.length; i++)
        HtmlBlockEntry(
          frozenBlocks[i],
          tableCaption: rawEntries[i].tableCaption == null
              ? null
              : _freezeInlines(<MarkdownInlineNode>[
                  for (final MarkdownInlineNode n
                      in rawEntries[i].tableCaption!)
                    n.shiftSpan(offsetDelta, lineDelta),
                ]),
        ),
    ];
    shiftedEntries = freezeFreshList<HtmlBlockEntry>(list);
  }
  return ResolvedHtmlFragment(
    blocks: frozenBlocks,
    entries: shiftedEntries,
    fallbackPlainText: fragment.fallbackPlainText,
    hasHeadings: fragment.hasHeadings,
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
  final List<MarkdownBlockNode> frozenBlocks = _freezeBlocks(out);
  final List<HtmlBlockEntry>? rawEntries = fragment.entries;
  final List<HtmlBlockEntry>? reboundEntries = rawEntries == null
      ? null
      : freezeFreshList<HtmlBlockEntry>(<HtmlBlockEntry>[
          for (int i = 0; i < rawEntries.length; i++)
            HtmlBlockEntry(
              frozenBlocks[i],
              tableCaption: rawEntries[i].tableCaption,
            ),
        ]);
  return ResolvedHtmlFragment(
    blocks: frozenBlocks,
    entries: reboundEntries,
    fallbackPlainText: fragment.fallbackPlainText,
    hasHeadings: fragment.hasHeadings,
  );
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
    switch (block) {
      case HeadingNode():
        onHeadingCreated();
        final bool hasExplicit =
            options.explicitHeadingIds && block.explicitId != null;
        if (hasExplicit) {
          return block;
        }
        if (!options.headingSlugs) {
          return createFrozenHeadingNode(
            blockId: block.blockId,
            level: block.level,
            text: block.text,
            slug: null,
            explicitId: block.explicitId,
            children: rawHeadingInlines(block),
            isSetext: block.isSetext,
            span: block.span,
            contentIdentity: block.contentIdentity,
          );
        }
        if (!headingsStable) {
          allSafe = false;
        }
        return createFrozenHeadingNode(
          blockId: block.blockId,
          level: block.level,
          text: block.text,
          slugBatch: obtainSlugBatch(),
          explicitId: block.explicitId,
          children: rawHeadingInlines(block),
          isSetext: block.isSetext,
          span: block.span,
          contentIdentity: headingsStable ? block.contentIdentity : null,
        );
      case BlockQuoteNode():
        final List<MarkdownBlockNode> children = rawBlockQuoteChildren(block);
        final List<MarkdownBlockNode> updated = walkList(children);
        if (identical(updated, children)) {
          return block;
        }
        return createFrozenBlockQuoteNode(
          blockId: block.blockId,
          children: updated,
          span: block.span,
        );
      case AlertNode():
        final List<MarkdownBlockNode> children = rawAlertChildren(block);
        final List<MarkdownBlockNode> updated = walkList(children);
        if (identical(updated, children)) {
          return block;
        }
        return createFrozenAlertNode(
          blockId: block.blockId,
          kind: block.kind,
          title: block.title,
          children: updated,
          span: block.span,
        );
      case ListNode():
        final List<ListItemNode> items = rawListItems(block);
        List<ListItemNode>? outItems;
        for (int i = 0; i < items.length; i++) {
          final ListItemNode item = items[i];
          final ListItemNode updatedItem = walkBlock(item) as ListItemNode;
          if (!identical(updatedItem, item)) {
            outItems ??= List<ListItemNode>.of(items);
            outItems[i] = updatedItem;
          }
        }
        if (outItems == null) {
          return block;
        }
        return createFrozenListNode(
          blockId: block.blockId,
          ordered: block.ordered,
          start: block.start,
          tight: block.tight,
          delimiter: block.delimiter,
          items: freezeFreshList<ListItemNode>(outItems),
          span: block.span,
        );
      case ListItemNode():
        final List<MarkdownBlockNode> children = rawListItemChildren(block);
        final List<MarkdownBlockNode> updated = walkList(children);
        if (identical(updated, children)) {
          return block;
        }
        return createFrozenListItemNode(
          blockId: block.blockId,
          taskState: block.taskState,
          children: updated,
          span: block.span,
        );
      case DetailsBlockNode():
        final List<MarkdownBlockNode> children = rawDetailsChildren(block);
        final List<MarkdownBlockNode> updated = walkList(children);
        if (identical(updated, children)) {
          return block;
        }
        return createFrozenDetailsBlockNode(
          blockId: block.blockId,
          summary: block.summary,
          summaryInlines: rawDetailsSummaryInlines(block),
          initiallyOpen: block.initiallyOpen,
          children: updated,
          hasSummaryElement: rawDetailsHasSummaryElement(block),
          span: block.span,
        );
      case AlignedBlockNode():
        final List<MarkdownBlockNode> children = rawAlignedChildren(block);
        final List<MarkdownBlockNode> updated = walkList(children);
        if (identical(updated, children)) {
          return block;
        }
        return createFrozenAlignedBlockNode(
          blockId: block.blockId,
          alignment: block.alignment,
          children: updated,
          anchorId: rawAlignedAnchorId(block),
          span: block.span,
        );
      case FigureBlockNode():
        final List<MarkdownBlockNode> children = rawFigureChildren(block);
        final List<MarkdownBlockNode> updated = walkList(children);
        if (identical(updated, children)) {
          return block;
        }
        return createFrozenFigureBlockNode(
          blockId: block.blockId,
          children: updated,
          caption: block.caption,
          captionInlines: rawFigureCaptionInlines(block),
          span: block.span,
        );
      case DefinitionListNode():
        final List<DefinitionGroup> groups = rawDefinitionGroups(block);
        List<DefinitionGroup>? outGroups;
        for (int g = 0; g < groups.length; g++) {
          final DefinitionGroup group = groups[g];
          final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(group);
          List<List<MarkdownBlockNode>>? outDefs;
          for (int d = 0; d < defs.length; d++) {
            final List<MarkdownBlockNode> updated = walkList(defs[d]);
            if (!identical(updated, defs[d])) {
              outDefs ??= List<List<MarkdownBlockNode>>.of(defs);
              outDefs[d] = updated;
            }
          }
          if (outDefs != null) {
            outGroups ??= List<DefinitionGroup>.of(groups);
            outGroups[g] = createFrozenDefinitionGroup(
              term: rawDefinitionTerm(group),
              definitions: freezeFreshList<List<MarkdownBlockNode>>(outDefs),
              span: group.span,
            );
          }
        }
        if (outGroups == null) {
          return block;
        }
        return createFrozenDefinitionListNode(
          blockId: block.blockId,
          groups: freezeFreshList<DefinitionGroup>(outGroups),
          span: block.span,
        );
      case FrontmatterNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
      case FootnoteDefinitionNode():
      case FootnoteSectionNode():
        return block;
    }
  };

  final List<MarkdownBlockNode> updatedBlocks = walkList(fragment.blocks);
  if (identical(updatedBlocks, fragment.blocks)) {
    return (fragment: fragment, allHeadingsSlugSafe: allSafe);
  }
  final List<HtmlBlockEntry>? rawEntries = fragment.entries;
  final List<HtmlBlockEntry>? updatedEntries = rawEntries == null
      ? null
      : freezeFreshList<HtmlBlockEntry>(<HtmlBlockEntry>[
          for (int i = 0; i < rawEntries.length; i++)
            HtmlBlockEntry(
              updatedBlocks[i],
              tableCaption: rawEntries[i].tableCaption,
            ),
        ]);
  return (
    fragment: ResolvedHtmlFragment(
      blocks: updatedBlocks,
      entries: updatedEntries,
      fallbackPlainText: fragment.fallbackPlainText,
      hasHeadings: fragment.hasHeadings,
    ),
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
      switch (b) {
        case HeadingNode():
          out.add(b.slug);
        case BlockQuoteNode():
          walk(rawBlockQuoteChildren(b));
        case AlertNode():
          walk(rawAlertChildren(b));
        case ListNode():
          final List<ListItemNode> items = rawListItems(b);
          for (int j = 0; j < items.length; j++) {
            walk(rawListItemChildren(items[j]));
          }
        case ListItemNode():
          walk(rawListItemChildren(b));
        case DetailsBlockNode():
          walk(rawDetailsChildren(b));
        case AlignedBlockNode():
          walk(rawAlignedChildren(b));
        case FigureBlockNode():
          walk(rawFigureChildren(b));
        case DefinitionListNode():
          final List<DefinitionGroup> groups = rawDefinitionGroups(b);
          for (int g = 0; g < groups.length; g++) {
            final List<List<MarkdownBlockNode>> defs = rawDefinitionBodies(
              groups[g],
            );
            for (int d = 0; d < defs.length; d++) {
              walk(defs[d]);
            }
          }
        case FrontmatterNode():
        case ParagraphNode():
        case CodeBlockNode():
        case TableNode():
        case ThematicBreakNode():
        case HtmlBlockNode():
        case MathBlockNode():
        case FootnoteDefinitionNode():
        case FootnoteSectionNode():
          break;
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
