/// The definitions a stream holds and the answer for each label, the units
/// that read each label, and the token and expanded-byte totals before each
/// settled block.
///
/// Nothing here depends on the streaming controller: the controller feeds
/// each class what its parses report and reads back the answers.
library;

import 'dart:collection';
import 'dart:typed_data';

import 'ast.dart' show MarkdownLinkDefinition;
import 'block_parser.dart' show DefinitionKeySeed, RawFootnoteDef;
import 'resolution_log.dart';

/// The labels whose answer one replacement of the provisional layer changed
/// ([StreamDefinitionTable.replaceProvisional]), and the footnote bodies it
/// changed.
final class StreamDefinitionChanges {
  /// Creates a change set.
  const StreamDefinitionChanges({
    required this.linkLabels,
    required this.footnoteKeys,
    required this.abbreviationKeys,
    required this.newlyEffectiveAbbreviationKeys,
    required this.dirtyFootnoteBodies,
  });

  /// A change set that changes nothing.
  static const StreamDefinitionChanges none = StreamDefinitionChanges(
    linkLabels: <String>{},
    footnoteKeys: <String>{},
    abbreviationKeys: <String>{},
    newlyEffectiveAbbreviationKeys: <String>{},
    dirtyFootnoteBodies: <String>{},
  );

  /// Normalized link labels whose definition was gained or lost, or whose
  /// destination or title changed.
  final Set<String> linkLabels;

  /// Footnote keys that became defined or undefined. A body that changes
  /// does not put its key here: a citation reads whether its key is
  /// defined, not the body.
  final Set<String> footnoteKeys;

  /// Abbreviation keys that became effective or ineffective, or whose title
  /// changed.
  final Set<String> abbreviationKeys;

  /// The keys of [abbreviationKeys] that were ineffective and are now
  /// effective. No unit's log names such a key, since a resolution logs only
  /// the abbreviations it applied, so their readers are found in the text.
  final Set<String> newlyEffectiveAbbreviationKeys;

  /// Footnote keys whose body is defined and is not the body the footnote
  /// step last saw: newly defined, a different definition, or text inside
  /// it that may have changed.
  final Set<String> dirtyFootnoteBodies;

  /// Whether any label's answer changed.
  bool get changesAnswers =>
      linkLabels.isNotEmpty ||
      footnoteKeys.isNotEmpty ||
      abbreviationKeys.isNotEmpty;

  /// Whether nothing changed: no answer and no body.
  bool get isEmpty => !changesAnswers && dirtyFootnoteBodies.isEmpty;

  @override
  String toString() =>
      'StreamDefinitionChanges(links: $linkLabels, footnotes: $footnoteKeys, '
      'abbreviations: $abbreviationKeys, '
      'newly effective: $newlyEffectiveAbbreviationKeys, '
      'dirty bodies: $dirtyFootnoteBodies)';
}

/// The answer for an abbreviation key: the `title` it applies, or null
/// while it is ineffective, and the `place` of its first definition, which
/// orders the abbreviation map.
typedef _AbbreviationAnswer = ({String? title, int place});

/// The definitions the last tail parse's Phase 1 reported.
final class _ProvisionalLayer {
  _ProvisionalLayer(this.links, this.footnotes, this.abbreviationLog)
    : isEmpty = links.isEmpty && footnotes.isEmpty && abbreviationLog.isEmpty {
    for (final (String key, String title, int offset) in abbreviationLog) {
      abbreviationFirst.putIfAbsent(key, () => offset);
      abbreviationTitle[key] = title;
    }
  }

  static final _ProvisionalLayer empty = _ProvisionalLayer(
    <String, MarkdownLinkDefinition>{},
    <String, RawFootnoteDef>{},
    const <(String, String, int)>[],
  );

  /// The first definition of each normalized link label, in source order.
  final Map<String, MarkdownLinkDefinition> links;

  /// The first definition of each footnote key, in source order.
  final Map<String, RawFootnoteDef> footnotes;

  /// Every abbreviation definition taken, with the offset its line starts
  /// at, in source order.
  final List<(String, String, int)> abbreviationLog;

  /// The offset of each key's first definition, in source order.
  final Map<String, int> abbreviationFirst = <String, int>{};

  /// The title of each key's last definition.
  final Map<String, String> abbreviationTitle = <String, String>{};

  /// Whether the layer holds no definition.
  final bool isEmpty;
}

/// Every link, footnote and abbreviation definition a stream holds, in two
/// layers, and the answer for each label.
///
/// The *settled layer* holds the definitions below the stream's tail, in
/// source order: [settleThrough] moves them in from the provisional layer
/// at each settle and [truncateSettled] takes them back at a discard. The
/// *provisional layer* holds the definitions the last tail parse's Phase 1
/// reported, and [replaceProvisional] replaces it whole after every tail
/// parse. Every settled definition precedes every provisional one in the
/// source.
///
/// Each kind answers by the rule Phase 1 applies to a whole document:
///
/// - a link label by its first definition ([linkAnswer]), as Phase 1 takes
///   a link definition only while its map does not hold the label;
/// - a footnote key by its first definition ([footnoteAnswer]), as Phase 1
///   takes a footnote definition only while its map does not hold the key;
/// - an abbreviation key by the title of its last definition, in the place
///   of its first ([abbreviationTitle], [abbreviations]), as Phase 1 writes
///   each definition's title over the key's entry.
///
/// The caps on link labels and abbreviation keys are not restated here:
/// each tail parse is seeded with the settled layer ([keySeed]), so Phase 1
/// holds every layer within them.
final class StreamDefinitionTable {
  /// The first definition of each settled link label, in source order.
  final Map<String, MarkdownLinkDefinition> _settledLinks =
      <String, MarkdownLinkDefinition>{};

  /// The start offsets of [_settledLinks], in the order Phase 1 took them:
  /// each settle's after every earlier settle's, so a truncation at a
  /// settle boundary takes back a suffix.
  final List<int> _settledLinkStarts = <int>[];

  /// The labels of [_settledLinkStarts], in the same order.
  final List<String> _settledLinkLabels = <String>[];

  /// The first definition of each settled footnote key, in source order.
  final Map<String, RawFootnoteDef> _settledFootnotes =
      <String, RawFootnoteDef>{};

  /// The start offsets of [_settledFootnotes], in the order Phase 1 took
  /// them, as [_settledLinkStarts].
  final List<int> _settledFootnoteStarts = <int>[];

  /// The keys of [_settledFootnoteStarts], in the same order.
  final List<String> _settledFootnoteKeys = <String>[];

  /// Every settled abbreviation definition, in source order.
  final List<(String, String, int)> _settledAbbreviationLog =
      <(String, String, int)>[];

  /// The indices into [_settledAbbreviationLog] of each settled key's
  /// definitions, ascending, in the order of the keys' first definitions.
  final Map<String, List<int>> _settledAbbreviationEntries =
      <String, List<int>>{};

  /// The offsets of each settled key's first definition, ascending.
  final List<int> _settledAbbreviationStarts = <int>[];

  _ProvisionalLayer _provisional = _ProvisionalLayer.empty;

  /// How many definitions the settled layer holds: its link labels,
  /// footnote keys and abbreviation log entries.
  int _settledCount = 0;

  /// Where the settled layer ends: every settled definition starts before
  /// it and every provisional one at or after it.
  int _settledThrough = 0;

  /// The answers the labels a truncation took a settled definition from
  /// had before it, held until the next [replaceProvisional] compares them.
  Map<String, MarkdownLinkDefinition?>? _takenLinks;
  Map<String, RawFootnoteDef?>? _takenFootnotes;
  Map<String, _AbbreviationAnswer>? _takenAbbreviations;

  Map<String, MarkdownLinkDefinition>? _linkView;
  Map<String, RawFootnoteDef>? _footnoteView;
  Map<String, String>? _abbreviationView;

  /// Where the settled layer ends.
  int get settledThrough => _settledThrough;

  /// Whether the settled layer holds no definition.
  bool get settledIsEmpty {
    assert(
      _settledCount ==
          _settledLinks.length +
              _settledFootnotes.length +
              _settledAbbreviationLog.length,
      'the settled count is not the settled layer\'s',
    );
    return _settledCount == 0;
  }

  /// Whether the table holds no definition, settled or provisional.
  bool get isEmpty => settledIsEmpty && _provisional.isEmpty;

  /// The link definition [label] (normalized) resolves to: the settled
  /// layer's first definition, or else the provisional layer's.
  MarkdownLinkDefinition? linkAnswer(String label) =>
      _linkAnswerWith(_provisional, label);

  /// The footnote definition [key] resolves to: the settled layer's first
  /// definition, or else the provisional layer's.
  RawFootnoteDef? footnoteAnswer(String key) =>
      _footnoteAnswerWith(_provisional, key);

  /// The title abbreviation [key] applies, or null while no definition
  /// takes it: the provisional layer's last title, or else the settled
  /// layer's.
  String? abbreviationTitle(String key) =>
      _abbreviationAnswerWith(_provisional, key).title;

  MarkdownLinkDefinition? _linkAnswerWith(_ProvisionalLayer p, String label) =>
      _settledLinks[label] ?? p.links[label];

  RawFootnoteDef? _footnoteAnswerWith(_ProvisionalLayer p, String key) =>
      _settledFootnotes[key] ?? p.footnotes[key];

  _AbbreviationAnswer _abbreviationAnswerWith(_ProvisionalLayer p, String key) {
    final List<int>? settled = _settledAbbreviationEntries[key];
    final String? title =
        p.abbreviationTitle[key] ??
        (settled == null ? null : _settledAbbreviationLog[settled.last].$2);
    final int place = settled != null
        ? _settledAbbreviationLog[settled.first].$3
        : (p.abbreviationFirst[key] ?? -1);
    return (title: title, place: place);
  }

  /// The link definitions, normalized label to definition, in the order of
  /// their first definitions. The map is read-only and keeps its identity
  /// until a change reaches it.
  Map<String, MarkdownLinkDefinition> get linkDefinitions =>
      _linkView ??= _buildView(
        _settledLinks.keys,
        _provisional.links.keys,
        (String label) => _linkAnswerWith(_provisional, label)!,
      );

  /// The footnote definitions, key to definition, in the order of their
  /// first definitions. The map is read-only and keeps its identity until
  /// a change reaches it.
  Map<String, RawFootnoteDef> get footnoteDefinitions =>
      _footnoteView ??= _buildView(
        _settledFootnotes.keys,
        _provisional.footnotes.keys,
        (String key) => _footnoteAnswerWith(_provisional, key)!,
      );

  /// The abbreviations, key to title, in the order of their first
  /// definitions. The map is read-only and keeps its identity until a
  /// change reaches it, so a pattern built from it can be kept with it.
  Map<String, String> get abbreviations =>
      _abbreviationView ??= _buildAbbreviationView();

  /// Each label of [settled], then each of [provisional] that [settled]
  /// does not hold, with its [answer]: the settled labels are in source
  /// order and precede every provisional one, so this is the order of the
  /// labels' first definitions.
  static Map<String, V> _buildView<V>(
    Iterable<String> settled,
    Iterable<String> provisional,
    V Function(String) answer,
  ) {
    final Map<String, V> view = <String, V>{
      for (final String label in settled) label: answer(label),
    };
    for (final String label in provisional) {
      view.putIfAbsent(label, () => answer(label));
    }
    return UnmodifiableMapView<String, V>(view);
  }

  /// Each effective key with its answer's title, ordered by its answer's
  /// place.
  Map<String, String> _buildAbbreviationView() {
    final _ProvisionalLayer p = _provisional;
    final Map<String, _AbbreviationAnswer> answers =
        <String, _AbbreviationAnswer>{
          for (final String key in _settledAbbreviationEntries.keys)
            key: _abbreviationAnswerWith(p, key),
        };
    for (final String key in p.abbreviationFirst.keys) {
      answers.putIfAbsent(key, () => _abbreviationAnswerWith(p, key));
    }
    final List<String> keys = answers.keys.toList()
      ..sort(
        (String a, String b) => answers[a]!.place.compareTo(answers[b]!.place),
      );
    return UnmodifiableMapView<String, String>(<String, String>{
      for (final String key in keys) key: answers[key]!.title!,
    });
  }

  /// The settled layer as a Phase 1 seed for a tail parse: the link labels
  /// and abbreviation keys defined below the tail. The seed stands for the
  /// layer as it is until the layer next changes.
  DefinitionKeySeed get keySeed => DefinitionKeySeed(
    linkLabelCount: _settledLinks.length,
    holdsLinkLabel: _settledLinks.containsKey,
    abbreviationKeyCount: _settledAbbreviationEntries.length,
    holdsAbbreviationKey: _settledAbbreviationEntries.containsKey,
  );

  /// The settled definitions before [offset] as a Phase 1 seed for a parse
  /// starting there: a label or key is held when its first settled
  /// definition starts before [offset], and the counts are those of such
  /// labels and keys. The seed stands for the layer as it is until the
  /// layer next changes.
  DefinitionKeySeed keySeedAt(int offset) => DefinitionKeySeed(
    linkLabelCount: _lowerBound(_settledLinkStarts, offset),
    holdsLinkLabel: (String label) =>
        (_settledLinks[label]?.span.startOffset ?? offset) < offset,
    abbreviationKeyCount: _lowerBound(_settledAbbreviationStarts, offset),
    holdsAbbreviationKey: (String key) {
      final List<int>? entries = _settledAbbreviationEntries[key];
      return entries != null &&
          _settledAbbreviationLog[entries.first].$3 < offset;
    },
  );

  /// How many settled link labels and abbreviation definitions start from
  /// [from] up to [to]: those a parse of that text seeded with [keySeedAt]
  /// [from] takes.
  ({int links, int abbreviations}) settledCountsIn(int from, int to) {
    int links = 0;
    for (final int start in _settledLinkStarts) {
      if (start >= from && start < to) {
        links++;
      }
    }
    int abbreviations = 0;
    for (final (String _, String _, int start) in _settledAbbreviationLog) {
      if (start >= from && start < to) {
        abbreviations++;
      }
    }
    return (links: links, abbreviations: abbreviations);
  }

  /// Replaces the provisional layer with the definitions a tail parse's
  /// Phase 1 reported, [links] and [footnotes] by its maps and
  /// [abbreviations] by its abbreviation log, and returns what changed
  /// since the last replacement.
  ///
  /// [textChangedFrom] is the lowest offset at which the text may differ
  /// from the text the last replacement's parse read: a footnote body that
  /// ends at or before it, with the same span as before, is the same body.
  StreamDefinitionChanges replaceProvisional({
    required Map<String, MarkdownLinkDefinition> links,
    required Map<String, RawFootnoteDef> footnotes,
    required List<(String, String, int)> abbreviations,
    required int textChangedFrom,
  }) {
    if (replacesNothing(
      links: links,
      footnotes: footnotes,
      abbreviations: abbreviations,
    )) {
      return StreamDefinitionChanges.none;
    }
    return _replaceProvisional(
      links: links,
      footnotes: footnotes,
      abbreviations: abbreviations,
      textChangedFrom: textChangedFrom,
    );
  }

  /// Whether [replaceProvisional] with [links], [footnotes] and
  /// [abbreviations] changes nothing: nothing was or is provisional and no
  /// settled answer was taken back.
  @pragma('vm:prefer-inline')
  bool replacesNothing({
    required Map<String, MarkdownLinkDefinition> links,
    required Map<String, RawFootnoteDef> footnotes,
    required List<(String, String, int)> abbreviations,
  }) =>
      _provisional.isEmpty &&
      links.isEmpty &&
      footnotes.isEmpty &&
      abbreviations.isEmpty &&
      _takenLinks == null &&
      _takenFootnotes == null &&
      _takenAbbreviations == null;

  /// [replaceProvisional] where a layer holds a definition or a settled
  /// answer was taken back.
  @pragma('vm:never-inline')
  StreamDefinitionChanges _replaceProvisional({
    required Map<String, MarkdownLinkDefinition> links,
    required Map<String, RawFootnoteDef> footnotes,
    required List<(String, String, int)> abbreviations,
    required int textChangedFrom,
  }) {
    final _ProvisionalLayer old = _provisional;
    final Map<String, MarkdownLinkDefinition?>? takenLinks = _takenLinks;
    final Map<String, RawFootnoteDef?>? takenFootnotes = _takenFootnotes;
    final Map<String, _AbbreviationAnswer>? takenAbbreviations =
        _takenAbbreviations;
    _takenLinks = null;
    _takenFootnotes = null;
    _takenAbbreviations = null;

    final Map<String, MarkdownLinkDefinition> nextLinks =
        <String, MarkdownLinkDefinition>{};
    for (final MapEntry<String, MarkdownLinkDefinition> e in links.entries) {
      // An equal definition keeps its object, so the view need not change.
      final MarkdownLinkDefinition? before =
          old.links[e.key] ?? takenLinks?[e.key];
      nextLinks[e.key] = before != null && before == e.value ? before : e.value;
    }
    final Map<String, RawFootnoteDef> nextFootnotes =
        <String, RawFootnoteDef>{};
    for (final MapEntry<String, RawFootnoteDef> e in footnotes.entries) {
      final RawFootnoteDef? before =
          old.footnotes[e.key] ?? takenFootnotes?[e.key];
      nextFootnotes[e.key] =
          before != null &&
              before.span == e.value.span &&
              before.span.endOffset <= textChangedFrom
          ? before
          : e.value;
    }
    final _ProvisionalLayer next = _ProvisionalLayer(
      nextLinks,
      nextFootnotes,
      List<(String, String, int)>.of(abbreviations, growable: false),
    );
    assert(_startsAtOrAfter(next, _settledThrough));
    if (old.isEmpty &&
        next.isEmpty &&
        takenLinks == null &&
        takenFootnotes == null &&
        takenAbbreviations == null) {
      return StreamDefinitionChanges.none;
    }
    _provisional = next;

    Set<String>? changedLinks;
    bool linkViewStale = false;
    void compareLink(String label) {
      final MarkdownLinkDefinition? before =
          takenLinks != null && takenLinks.containsKey(label)
          ? takenLinks[label]
          : _linkAnswerWith(old, label);
      final MarkdownLinkDefinition? after = _linkAnswerWith(next, label);
      if (identical(before, after)) {
        return;
      }
      linkViewStale = true;
      if (before == null ||
          after == null ||
          before.destination != after.destination ||
          before.title != after.title) {
        (changedLinks ??= <String>{}).add(label);
      }
    }

    _forEachNamed(old.links.keys, next.links, takenLinks?.keys, compareLink);

    Set<String>? changedFootnotes;
    Set<String>? dirtyBodies;
    bool footnoteViewStale = false;
    void compareFootnote(String key) {
      final RawFootnoteDef? before =
          takenFootnotes != null && takenFootnotes.containsKey(key)
          ? takenFootnotes[key]
          : _footnoteAnswerWith(old, key);
      final RawFootnoteDef? after = _footnoteAnswerWith(next, key);
      if (identical(before, after)) {
        return;
      }
      footnoteViewStale = true;
      if ((before == null) != (after == null)) {
        (changedFootnotes ??= <String>{}).add(key);
      }
      if (after != null) {
        (dirtyBodies ??= <String>{}).add(key);
      }
    }

    _forEachNamed(
      old.footnotes.keys,
      next.footnotes,
      takenFootnotes?.keys,
      compareFootnote,
    );

    Set<String>? changedAbbreviations;
    Set<String>? newlyEffective;
    bool abbreviationViewStale = false;
    void compareAbbreviation(String key) {
      final _AbbreviationAnswer before =
          takenAbbreviations?[key] ?? _abbreviationAnswerWith(old, key);
      final _AbbreviationAnswer after = _abbreviationAnswerWith(next, key);
      if (before.title != after.title) {
        abbreviationViewStale = true;
        (changedAbbreviations ??= <String>{}).add(key);
        if (before.title == null) {
          (newlyEffective ??= <String>{}).add(key);
        }
      } else if (before.place != after.place) {
        abbreviationViewStale = true;
      }
    }

    _forEachNamed(
      old.abbreviationFirst.keys,
      next.abbreviationFirst,
      takenAbbreviations?.keys,
      compareAbbreviation,
    );

    if (linkViewStale) {
      _linkView = null;
    }
    if (footnoteViewStale) {
      _footnoteView = null;
    }
    if (abbreviationViewStale) {
      _abbreviationView = null;
    }
    if (changedLinks == null &&
        changedFootnotes == null &&
        changedAbbreviations == null &&
        dirtyBodies == null) {
      return StreamDefinitionChanges.none;
    }
    return StreamDefinitionChanges(
      linkLabels: changedLinks ?? const <String>{},
      footnoteKeys: changedFootnotes ?? const <String>{},
      abbreviationKeys: changedAbbreviations ?? const <String>{},
      newlyEffectiveAbbreviationKeys: newlyEffective ?? const <String>{},
      dirtyFootnoteBodies: dirtyBodies ?? const <String>{},
    );
  }

  /// Calls [visit] once for each label of [oldKeys], [next] and [taken].
  static void _forEachNamed(
    Iterable<String> oldKeys,
    Map<String, Object?> next,
    Iterable<String>? taken,
    void Function(String) visit,
  ) {
    if (oldKeys.isEmpty && next.isEmpty && taken == null) {
      return;
    }
    final Set<String> seen = <String>{};
    for (final String label in oldKeys) {
      if (seen.add(label)) {
        visit(label);
      }
    }
    for (final String label in next.keys) {
      if (seen.add(label)) {
        visit(label);
      }
    }
    if (taken != null) {
      for (final String label in taken) {
        if (seen.add(label)) {
          visit(label);
        }
      }
    }
  }

  /// Whether every definition of [p] starts at or after [offset].
  static bool _startsAtOrAfter(_ProvisionalLayer p, int offset) {
    for (final MarkdownLinkDefinition d in p.links.values) {
      if (d.span.startOffset < offset) {
        return false;
      }
    }
    for (final RawFootnoteDef d in p.footnotes.values) {
      if (d.span.startOffset < offset) {
        return false;
      }
    }
    for (final (String _, String _, int start) in p.abbreviationLog) {
      if (start < offset) {
        return false;
      }
    }
    return true;
  }

  /// Moves the provisional definitions that start before [offset] into the
  /// settled layer, which then ends at [offset]; the ones at or after it
  /// stay provisional. No answer changes: the same definitions keep the
  /// same order.
  void settleThrough(int offset) {
    assert(offset >= _settledThrough, 'the settled layer only grows here');
    final int from = _settledThrough;
    _settledThrough = offset;
    final _ProvisionalLayer p = _provisional;
    if (p.isEmpty) {
      return;
    }
    Map<String, MarkdownLinkDefinition>? keptLinks;
    for (final MapEntry<String, MarkdownLinkDefinition> e in p.links.entries) {
      final int start = e.value.span.startOffset;
      if (start >= offset) {
        (keptLinks ??= <String, MarkdownLinkDefinition>{})[e.key] = e.value;
      } else if (!_settledLinks.containsKey(e.key)) {
        assert(start >= from);
        _settledLinks[e.key] = e.value;
        _settledLinkStarts.add(start);
        _settledLinkLabels.add(e.key);
        _settledCount++;
      }
    }
    Map<String, RawFootnoteDef>? keptFootnotes;
    for (final MapEntry<String, RawFootnoteDef> e in p.footnotes.entries) {
      final int start = e.value.span.startOffset;
      if (start >= offset) {
        (keptFootnotes ??= <String, RawFootnoteDef>{})[e.key] = e.value;
      } else if (!_settledFootnotes.containsKey(e.key)) {
        assert(start >= from);
        _settledFootnotes[e.key] = e.value;
        _settledFootnoteStarts.add(start);
        _settledFootnoteKeys.add(e.key);
        _settledCount++;
      }
    }
    List<(String, String, int)>? keptAbbreviations;
    for (final (String key, String title, int start) in p.abbreviationLog) {
      if (start >= offset) {
        (keptAbbreviations ??= <(String, String, int)>[]).add((
          key,
          title,
          start,
        ));
        continue;
      }
      assert(
        _settledAbbreviationLog.isEmpty ||
            _settledAbbreviationLog.last.$3 <= start,
      );
      final List<int>? entries = _settledAbbreviationEntries[key];
      if (entries == null) {
        _settledAbbreviationEntries[key] = <int>[
          _settledAbbreviationLog.length,
        ];
        _settledAbbreviationStarts.add(start);
      } else {
        entries.add(_settledAbbreviationLog.length);
      }
      _settledAbbreviationLog.add((key, title, start));
      _settledCount++;
    }
    _provisional =
        keptLinks == null && keptFootnotes == null && keptAbbreviations == null
        ? _ProvisionalLayer.empty
        : _ProvisionalLayer(
            keptLinks ?? <String, MarkdownLinkDefinition>{},
            keptFootnotes ?? <String, RawFootnoteDef>{},
            keptAbbreviations ?? const <(String, String, int)>[],
          );
  }

  /// Takes back the settled definitions that start at or after [offset]; the
  /// settled layer then ends at [offset]. The labels they defined are
  /// compared at the next [replaceProvisional] with the answers they had
  /// before.
  void truncateSettled(int offset) {
    if (offset >= _settledThrough) {
      return;
    }
    _settledThrough = offset;
    final _ProvisionalLayer p = _provisional;
    if (_settledLinkStarts.isNotEmpty && _settledLinkStarts.last >= offset) {
      final Map<String, MarkdownLinkDefinition?> taken = _takenLinks ??=
          <String, MarkdownLinkDefinition?>{};
      while (_settledLinkStarts.isNotEmpty &&
          _settledLinkStarts.last >= offset) {
        final String label = _settledLinkLabels.removeLast();
        _settledLinkStarts.removeLast();
        if (!taken.containsKey(label)) {
          taken[label] = _linkAnswerWith(p, label);
        }
        _settledLinks.remove(label);
        _settledCount--;
      }
      _linkView = null;
    }
    if (_settledFootnoteStarts.isNotEmpty &&
        _settledFootnoteStarts.last >= offset) {
      final Map<String, RawFootnoteDef?> taken = _takenFootnotes ??=
          <String, RawFootnoteDef?>{};
      while (_settledFootnoteStarts.isNotEmpty &&
          _settledFootnoteStarts.last >= offset) {
        final String key = _settledFootnoteKeys.removeLast();
        _settledFootnoteStarts.removeLast();
        if (!taken.containsKey(key)) {
          taken[key] = _footnoteAnswerWith(p, key);
        }
        _settledFootnotes.remove(key);
        _settledCount--;
      }
      _footnoteView = null;
    }
    final List<(String, String, int)> log = _settledAbbreviationLog;
    if (log.isNotEmpty && log.last.$3 >= offset) {
      final Map<String, _AbbreviationAnswer> taken = _takenAbbreviations ??=
          <String, _AbbreviationAnswer>{};
      for (int i = log.length - 1; i >= 0 && log[i].$3 >= offset; i--) {
        final String key = log[i].$1;
        if (!taken.containsKey(key)) {
          taken[key] = _abbreviationAnswerWith(p, key);
        }
      }
      while (log.isNotEmpty && log.last.$3 >= offset) {
        final String key = log.removeLast().$1;
        _settledCount--;
        final List<int> entries = _settledAbbreviationEntries[key]!;
        entries.removeLast();
        if (entries.isEmpty) {
          _settledAbbreviationEntries.remove(key);
          _settledAbbreviationStarts.removeLast();
        }
      }
      _abbreviationView = null;
    }
  }

  /// Forgets every definition, settled and provisional.
  void clear() {
    _settledThrough = 0;
    if (_settledCount == 0 &&
        identical(_provisional, _ProvisionalLayer.empty) &&
        _takenLinks == null &&
        _takenFootnotes == null &&
        _takenAbbreviations == null &&
        _linkView == null &&
        _footnoteView == null &&
        _abbreviationView == null) {
      // Nothing was defined, taken back or read since the last clear.
      return;
    }
    _settledLinks.clear();
    _settledLinkStarts.clear();
    _settledLinkLabels.clear();
    _settledFootnotes.clear();
    _settledFootnoteStarts.clear();
    _settledFootnoteKeys.clear();
    _settledAbbreviationLog.clear();
    _settledAbbreviationEntries.clear();
    _settledAbbreviationStarts.clear();
    _settledCount = 0;
    _provisional = _ProvisionalLayer.empty;
    _takenLinks = null;
    _takenFootnotes = null;
    _takenAbbreviations = null;
    _linkView = null;
    _footnoteView = null;
    _abbreviationView = null;
  }
}

/// The reads of one unit, by namespace.
final class _UnitReads {
  _UnitReads(this.links, this.footnotes, this.abbreviations, this.decoded);

  final List<String> links;
  final List<String> footnotes;
  final List<String> abbreviations;
  final bool decoded;
}

/// Which units read each label, and which labels each unit read.
///
/// A unit is a piece of settled output a stream resolves again on its own,
/// named by an integer that orders units as their source does (a settled
/// run by its start offset, for one). Its reads come from the logs of a
/// recording resolution ([ResolutionLogEntry]): link labels, footnote keys
/// and abbreviation keys are three namespaces. Each label maps to the
/// ascending units that read it.
final class StreamDependencyIndex {
  final Map<String, List<int>> _linkReaders = <String, List<int>>{};
  final Map<String, List<int>> _footnoteReaders = <String, List<int>>{};
  final Map<String, List<int>> _abbreviationReaders = <String, List<int>>{};
  final Map<int, _UnitReads> _reads = <int, _UnitReads>{};

  /// The units the index holds, ascending.
  final List<int> _units = <int>[];

  /// The units whose text differs from their source, ascending.
  final List<int> _decoded = <int>[];

  /// How many units read a label or are [decodedUnits].
  int get unitCount => _units.length;

  /// The units recorded as holding text that differs from its source
  /// ([resolutionDecodedFlag]), ascending: an abbreviation key that becomes
  /// effective may match their resolved text where it does not match the
  /// source.
  List<int> get decodedUnits => UnmodifiableListView<int>(_decoded);

  /// The units that looked up the normalized link [label], ascending.
  List<int> linkReaders(String label) => _readers(_linkReaders, label);

  /// The units that read a footnote candidate of [key], ascending.
  List<int> footnoteReaders(String key) => _readers(_footnoteReaders, key);

  /// The units that applied the abbreviation [key], ascending.
  List<int> abbreviationReaders(String key) =>
      _readers(_abbreviationReaders, key);

  static List<int> _readers(Map<String, List<int>> map, String label) {
    final List<int>? units = map[label];
    return units == null ? const <int>[] : UnmodifiableListView<int>(units);
  }

  /// Records what [unit] read: the entries of [logs], and whether its text
  /// is [decoded]. Any earlier record of [unit] is replaced. A unit that
  /// read nothing and is not decoded is not held.
  void record(
    int unit,
    Iterable<List<ResolutionLogEntry>?> logs, {
    bool decoded = false,
  }) {
    remove(unit);
    Set<String>? links;
    Set<String>? footnotes;
    Set<String>? abbreviations;
    for (final List<ResolutionLogEntry>? log in logs) {
      if (log == null) {
        continue;
      }
      for (final ResolutionLogEntry entry in log) {
        switch (entry) {
          case LinkLabelRead(:final String label):
            (links ??= <String>{}).add(label);
          case FootnoteCitationRead(:final String key):
            (footnotes ??= <String>{}).add(key);
          case AbbreviationRead(:final String key):
            (abbreviations ??= <String>{}).add(key);
        }
      }
    }
    if (links == null && footnotes == null && abbreviations == null) {
      if (!decoded) {
        return;
      }
    }
    final _UnitReads reads = _UnitReads(
      links?.toList(growable: false) ?? const <String>[],
      footnotes?.toList(growable: false) ?? const <String>[],
      abbreviations?.toList(growable: false) ?? const <String>[],
      decoded,
    );
    _reads[unit] = reads;
    _insert(_units, unit);
    for (final String label in reads.links) {
      _insert(_linkReaders.putIfAbsent(label, () => <int>[]), unit);
    }
    for (final String key in reads.footnotes) {
      _insert(_footnoteReaders.putIfAbsent(key, () => <int>[]), unit);
    }
    for (final String key in reads.abbreviations) {
      _insert(_abbreviationReaders.putIfAbsent(key, () => <int>[]), unit);
    }
    if (decoded) {
      _insert(_decoded, unit);
    }
  }

  /// Forgets [unit].
  void remove(int unit) {
    final _UnitReads? reads = _reads.remove(unit);
    if (reads == null) {
      return;
    }
    _delete(_units, unit);
    for (final String label in reads.links) {
      _deleteReader(_linkReaders, label, unit);
    }
    for (final String key in reads.footnotes) {
      _deleteReader(_footnoteReaders, key, unit);
    }
    for (final String key in reads.abbreviations) {
      _deleteReader(_abbreviationReaders, key, unit);
    }
    if (reads.decoded) {
      _delete(_decoded, unit);
    }
  }

  /// Forgets every unit at or after [unit].
  void truncateFrom(int unit) {
    while (_units.isNotEmpty && _units.last >= unit) {
      remove(_units.last);
    }
  }

  /// Forgets every unit.
  void clear() {
    if (_units.isEmpty) {
      // A unit the index holds read a label or is decoded; with none, every
      // map is empty.
      return;
    }
    _linkReaders.clear();
    _footnoteReaders.clear();
    _abbreviationReaders.clear();
    _reads.clear();
    _units.clear();
    _decoded.clear();
  }

  /// The units that read a label [changes] names, each once, ascending.
  List<int> unitsReading(StreamDefinitionChanges changes) {
    final List<int> units = <int>[];
    for (final String label in changes.linkLabels) {
      units.addAll(_linkReaders[label] ?? const <int>[]);
    }
    for (final String key in changes.footnoteKeys) {
      units.addAll(_footnoteReaders[key] ?? const <int>[]);
    }
    for (final String key in changes.abbreviationKeys) {
      units.addAll(_abbreviationReaders[key] ?? const <int>[]);
    }
    if (units.length < 2) {
      return units;
    }
    units.sort();
    int kept = 1;
    for (int i = 1; i < units.length; i++) {
      if (units[i] != units[kept - 1]) {
        units[kept++] = units[i];
      }
    }
    units.length = kept;
    return units;
  }

  static void _deleteReader(
    Map<String, List<int>> map,
    String label,
    int unit,
  ) {
    final List<int> units = map[label]!;
    _delete(units, unit);
    if (units.isEmpty) {
      map.remove(label);
    }
  }

  static void _insert(List<int> sorted, int value) {
    if (sorted.isEmpty || sorted.last < value) {
      sorted.add(value);
      return;
    }
    final int at = _lowerBound(sorted, value);
    if (at < sorted.length && sorted[at] == value) {
      return;
    }
    sorted.insert(at, value);
  }

  static void _delete(List<int> sorted, int value) {
    if (sorted.isNotEmpty && sorted.last == value) {
      sorted.removeLast();
      return;
    }
    final int at = _lowerBound(sorted, value);
    if (at < sorted.length && sorted[at] == value) {
      sorted.removeAt(at);
    }
  }
}

/// The one owner of a stream's token and expanded-byte totals: each settled
/// block's own use, the totals before any block, and the blocks whose
/// resolution refused an expansion or stopped on tokens.
///
/// Two Fenwick (binary indexed) trees over the uses give the totals before
/// a block and take a change of one block's use in `O(log n)` for `n`
/// blocks. An added block enters the trees when a total before an earlier
/// block, a replaced run or a truncation first reads them, so a stream
/// that only adds blocks and reads the totals after the last one keeps no
/// tree. [replaceRun] writes a run's new use and says which later block,
/// if any, the change can reach:
///
/// - after a *fall* in either total, the first refused block after the run:
///   a resolution with less spent before it may take what it refused, and
///   every block between refused nothing and still fits;
/// - after a *rise* in tokens, the first block after the run whose total
///   after it reaches [maxTokens]; after a rise in expanded bytes, the
///   first whose total after it passes [maxOutputBytes]. Every block before
///   it took only what still fits, and refused what it refused, since no
///   total before it fell.
final class StreamBudgetPrefix {
  /// Creates an empty prefix for a stream whose limits are [maxTokens] and
  /// [maxOutputBytes].
  StreamBudgetPrefix({required this.maxTokens, required this.maxOutputBytes});

  /// The inline token limit: resolution stops once the total reaches it.
  final int maxTokens;

  /// The expanded-byte limit: an expansion that would pass it is refused.
  final int maxOutputBytes;

  /// [_stride] integers per block: its own tokens, its own expanded bytes,
  /// and `1` when it refused an expansion or stopped on tokens, else `0`.
  /// Its capacity doubles as blocks are added and is kept when blocks are
  /// taken back, so a stream reset and run again grows it no more. The
  /// totals fit in 32 bits, as the stream's settled records hold them.
  Int32List _use = Int32List(_initialBlocks * _stride);

  /// Fenwick trees over the tokens and the expanded bytes, indexed from 1
  /// (slot 0 unused), with the capacity of [_use]. They cover the first
  /// [_treeLength] blocks; [_extendTrees] takes in the rest.
  Int32List _tokenTree = Int32List(_initialBlocks + 1);
  Int32List _byteTree = Int32List(_initialBlocks + 1);

  /// How many blocks the prefix holds.
  int _length = 0;

  /// How many blocks the trees cover, at most [_length].
  int _treeLength = 0;

  /// The refused blocks, ascending.
  final List<int> _refused = <int>[];

  /// The sums of every block's tokens and expanded bytes: what
  /// [totalTokens] and [totalBytes] read, so a stream that adds a block and
  /// reads the totals after it walks no tree for either.
  int _totalTokens = 0;
  int _totalBytes = 0;

  static const int _stride = 3;
  static const int _initialBlocks = 16;

  /// How many blocks the prefix holds.
  int get length => _length;

  /// The inline tokens [block] used itself.
  int tokensOf(int block) {
    RangeError.checkValidIndex(block, this, 'block', _length);
    return _use[block * _stride];
  }

  /// The expanded bytes [block] used itself.
  int bytesOf(int block) {
    RangeError.checkValidIndex(block, this, 'block', _length);
    return _use[block * _stride + 1];
  }

  /// Whether [block]'s resolution refused an expansion or stopped on
  /// tokens.
  bool isRefused(int block) {
    RangeError.checkValidIndex(block, this, 'block', _length);
    return _use[block * _stride + 2] != 0;
  }

  /// The refused blocks, ascending.
  List<int> get refusedBlocks => UnmodifiableListView<int>(_refused);

  /// The inline tokens used before [block].
  int tokensBefore(int block) {
    assert(block >= 0 && block <= _length);
    if (block == _length) {
      return _totalTokens;
    }
    _extendTrees();
    return _sum(_tokenTree, block);
  }

  /// The expanded bytes used before [block].
  int bytesBefore(int block) {
    assert(block >= 0 && block <= _length);
    if (block == _length) {
      return _totalBytes;
    }
    _extendTrees();
    return _sum(_byteTree, block);
  }

  /// The inline tokens used through [block].
  int tokensAfter(int block) => tokensBefore(block + 1);

  /// The expanded bytes used through [block].
  int bytesAfter(int block) => bytesBefore(block + 1);

  /// The inline tokens every block used.
  @pragma('vm:prefer-inline')
  int get totalTokens => _totalTokens;

  /// The expanded bytes every block used.
  @pragma('vm:prefer-inline')
  int get totalBytes => _totalBytes;

  /// Whether the totals are the sums of every block's use.
  ///
  /// It reads every block, so an assertion asks it where the uses change in
  /// bulk or their capacity doubles, and never for one added block or a read.
  bool _totalsMatchUses() =>
      _totalTokens == _ownSum(0) && _totalBytes == _ownSum(1);

  /// The sum of slot [slot] of every block's use, read from [_use] alone.
  int _ownSum(int slot) {
    int s = 0;
    for (int at = slot; at < _length * _stride; at += _stride) {
      s += _use[at];
    }
    return s;
  }

  /// Appends a block that used [tokens] and [bytes] and, when [refused],
  /// refused an expansion or stopped on tokens.
  @pragma('vm:prefer-inline')
  void add(int tokens, int bytes, {required bool refused}) {
    assert(tokens >= 0 && bytes >= 0);
    assert(
      _totalTokens + tokens < 1 << 31 && _totalBytes + bytes < 1 << 31,
      'totals past 32 bits',
    );
    final int block = _length;
    if ((block + 1) * _stride > _use.length) {
      _grow();
    }
    final int at = block * _stride;
    _use[at] = tokens;
    _use[at + 1] = bytes;
    _use[at + 2] = refused ? 1 : 0;
    _length = block + 1;
    _totalTokens += tokens;
    _totalBytes += bytes;
    if (refused) {
      _refused.add(block);
    }
  }

  /// Doubles the capacity of [_use] and the trees.
  void _grow() {
    assert(_totalsMatchUses(), 'the totals are not the sums of the uses');
    final int blocks = (_tokenTree.length - 1) * 2;
    _use = Int32List(blocks * _stride)..setRange(0, _length * _stride, _use);
    _tokenTree = Int32List(blocks + 1)
      ..setRange(0, _treeLength + 1, _tokenTree);
    _byteTree = Int32List(blocks + 1)..setRange(0, _treeLength + 1, _byteTree);
  }

  /// Takes the blocks added since the trees were last read into them.
  @pragma('vm:prefer-inline')
  void _extendTrees() {
    if (_treeLength < _length) {
      _extendTreesFrom(_treeLength);
    }
  }

  @pragma('vm:never-inline')
  void _extendTreesFrom(int from) {
    for (int block = from; block < _length; block++) {
      final int at = block * _stride;
      _append(_tokenTree, block + 1, _use[at]);
      _append(_byteTree, block + 1, _use[at + 1]);
    }
    _treeLength = _length;
  }

  /// Appends [count] blocks whose uses [use] holds from unit [from] on, in
  /// [resolutionUseStride] integers per block.
  void addRun(List<int> use, int count, {int from = 0}) {
    for (int i = 0; i < count; i++) {
      final int at = (from + i) * resolutionUseStride;
      add(
        use[at + resolutionTokensSlot],
        use[at + resolutionBytesSlot],
        refused: use[at + resolutionFlagsSlot] & resolutionRefusedFlag != 0,
      );
    }
  }

  /// Writes the uses [use] holds from unit [from] on, in
  /// [resolutionUseStride] integers per block, over the [count] blocks from
  /// [start], and returns the first block after them whose resolution the
  /// change can reach, or -1 when it reaches none.
  int replaceRun(int start, List<int> use, int count, {int from = 0}) {
    assert(start >= 0 && start + count <= length);
    _extendTrees();
    int tokenDelta = 0;
    int byteDelta = 0;
    for (int i = 0; i < count; i++) {
      final int block = start + i;
      final int at = (from + i) * resolutionUseStride;
      final int own = block * _stride;
      final int tokens = use[at + resolutionTokensSlot];
      final int bytes = use[at + resolutionBytesSlot];
      final bool refused =
          use[at + resolutionFlagsSlot] & resolutionRefusedFlag != 0;
      assert(tokens >= 0 && bytes >= 0);
      final int dt = tokens - _use[own];
      if (dt != 0) {
        _use[own] = tokens;
        _update(_tokenTree, _length, block, dt);
        tokenDelta += dt;
      }
      final int db = bytes - _use[own + 1];
      if (db != 0) {
        _use[own + 1] = bytes;
        _update(_byteTree, _length, block, db);
        byteDelta += db;
      }
      if (refused != (_use[own + 2] != 0)) {
        _use[own + 2] = refused ? 1 : 0;
        if (refused) {
          StreamDependencyIndex._insert(_refused, block);
        } else {
          StreamDependencyIndex._delete(_refused, block);
        }
      }
    }
    _totalTokens += tokenDelta;
    _totalBytes += byteDelta;
    assert(_totalsMatchUses(), 'the totals are not the sums of the uses');
    final int end = start + count;
    int reached = -1;
    if (tokenDelta < 0 || byteDelta < 0) {
      reached = _earlier(reached, firstRefusedFrom(end));
    }
    if (tokenDelta > 0) {
      reached = _earlier(
        reached,
        _firstPastFrom(_tokenTree, _length, end, maxTokens, inclusive: true),
      );
    }
    if (byteDelta > 0) {
      reached = _earlier(
        reached,
        _firstPastFrom(
          _byteTree,
          _length,
          end,
          maxOutputBytes,
          inclusive: false,
        ),
      );
    }
    return reached;
  }

  /// The first refused block at or after [block], or -1.
  int firstRefusedFrom(int block) {
    final int at = _lowerBound(_refused, block);
    return at < _refused.length ? _refused[at] : -1;
  }

  /// Keeps the first [length] blocks.
  void truncate(int length) {
    if (length >= _length) {
      return;
    }
    while (_refused.isNotEmpty && _refused.last >= length) {
      _refused.removeLast();
    }
    if (length == 0) {
      _totalTokens = 0;
      _totalBytes = 0;
    } else {
      _extendTrees();
      _totalTokens = _sum(_tokenTree, length);
      _totalBytes = _sum(_byteTree, length);
    }
    _length = length;
    if (_treeLength > length) {
      _treeLength = length;
    }
    assert(_totalsMatchUses(), 'the totals are not the sums of the uses');
  }

  /// Forgets every block.
  void clear() => truncate(0);

  static int _earlier(int a, int b) => a < 0 ? b : (b < 0 || a < b ? a : b);

  /// The sum of the first [count] values of [tree].
  static int _sum(Int32List tree, int count) {
    int s = 0;
    for (int k = count; k > 0; k -= k & -k) {
      s += tree[k];
    }
    return s;
  }

  /// Writes [value] as block `k - 1`, the last of the first [k] blocks of
  /// [tree]: its node sums the value and the nodes that cover the blocks of
  /// its range before it.
  static void _append(Int32List tree, int k, int value) {
    final int low = k - (k & -k);
    int node = value;
    for (int j = k - 1; j > low; j -= j & -j) {
      node += tree[j];
    }
    tree[k] = node;
  }

  /// Adds [delta] to [block] of the first [n] blocks of [tree].
  static void _update(Int32List tree, int n, int block, int delta) {
    for (int k = block + 1; k <= n; k += k & -k) {
      tree[k] += delta;
    }
  }

  /// The first block at or after [block] of the first [n] blocks of [tree]
  /// whose total after it reaches [limit] ([inclusive]) or passes it, or
  /// -1. The totals never fall from one block to the next, so the search
  /// descends the tree once.
  static int _firstPastFrom(
    Int32List tree,
    int n,
    int block,
    int limit, {
    required bool inclusive,
  }) {
    if (block >= n) {
      return -1;
    }
    // The fewest blocks whose sum reaches or passes the limit.
    int count;
    if (inclusive ? limit <= 0 : limit < 0) {
      count = 0;
    } else {
      int pos = 0;
      int rest = limit;
      int step = 1;
      while (step * 2 <= n) {
        step *= 2;
      }
      for (; step > 0; step >>= 1) {
        final int next = pos + step;
        if (next <= n && (inclusive ? tree[next] < rest : tree[next] <= rest)) {
          pos = next;
          rest -= tree[next];
        }
      }
      count = pos + 1;
      if (count > n) {
        return -1;
      }
    }
    final int found = count - 1;
    return found < block ? block : found;
  }
}

/// The index of the first entry of the ascending [list] at or past [value].
int _lowerBound(List<int> list, int value) {
  int lo = 0;
  int hi = list.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (list[mid] < value) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}
