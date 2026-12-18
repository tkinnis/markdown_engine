/// What a recording inline resolution read from the document's definition
/// tables, with the value each read returned, and the facts about a
/// resolution that a later change of those tables is judged against.
library;

/// The flag of a recorded resolution whose text holds text that differs
/// from its source run: a character reference, a backslash escape, a smart
/// punctuation or emoji replacement, a replaced control character, or a
/// leaf whose raw HTML the HTML resolution paired. Written only where
/// abbreviations apply: it names a unit whose text an abbreviation key
/// that takes effect may match where its source does not. A tab pad or an
/// unescaped pipe, whose source is a tab or a `\|`, is not flagged: the
/// stream finds those by its settled source when a key takes effect.
const int resolutionDecodedFlag = 1;

/// The flag of a recorded resolution that refused an expanded-byte
/// expansion or stopped on the token budget.
const int resolutionRefusedFlag = 2;

/// Integers a recording resolution writes per resolved unit: its own inline
/// tokens, its own expanded bytes, and its flags.
const int resolutionUseStride = 3;

/// Slot of the unit's own inline tokens: the tokens it used, not counting
/// those used before it.
const int resolutionTokensSlot = 0;

/// Slot of the unit's own expanded bytes: the reference link and
/// abbreviation code units it consumed.
const int resolutionBytesSlot = 1;

/// Slot of the unit's flags, [resolutionDecodedFlag] and
/// [resolutionRefusedFlag].
const int resolutionFlagsSlot = 2;

/// One read of a definition table, with the value it returned, in the order
/// the resolution made it.
///
/// A resolution's output is a function of its text, its options, its seeds
/// and the values its reads returned, so a resolution whose reads return
/// the same values gives the same output. Two reads are equal when they read
/// the same label at the same place and returned the same values.
sealed class ResolutionLogEntry {
  const ResolutionLogEntry();
}

/// A reference link or image label looked up in the link definitions: the
/// normalized [label], whether a definition was [found], the [destination]
/// and [title] it consumed, and whether the expanded-byte budget [refused]
/// them.
final class LinkLabelRead extends ResolutionLogEntry {
  /// A lookup of [label] that found no definition.
  const LinkLabelRead.miss(this.label)
    : found = false,
      destination = null,
      title = null,
      refused = false;

  /// A lookup of [label] that found the definition of [destination] and
  /// [title], which the budget [refused] or took.
  const LinkLabelRead.hit(
    this.label,
    String this.destination,
    this.title, {
    required this.refused,
  }) : found = true;

  /// The label as `normalizeLinkLabel` gives it.
  final String label;

  /// Whether the link definitions held [label].
  final bool found;

  /// The destination of the definition found, or null for a miss.
  final String? destination;

  /// The title of the definition found, or null when it has none.
  final String? title;

  /// Whether the expanded-byte budget refused the definition found, leaving
  /// the brackets as text.
  final bool refused;

  @override
  bool operator ==(Object other) =>
      other is LinkLabelRead &&
      other.label == label &&
      other.found == found &&
      other.destination == destination &&
      other.title == title &&
      other.refused == refused;

  @override
  int get hashCode => Object.hash(label, found, destination, title, refused);

  @override
  String toString() => found
      ? 'link($label -> $destination${title == null ? '' : ' "$title"'}'
            '${refused ? ', refused' : ''})'
      : 'link($label: miss)';
}

/// Where a footnote citation candidate was read.
enum FootnoteGate {
  /// `![^key]`, which reads as `!` and a citation while `key` is defined,
  /// and as an image otherwise.
  bang,

  /// `[^key]`, which is a citation while `key` is defined.
  bracket,
}

/// A footnote citation candidate read at [gate]: the footnote [key] (as the
/// options match footnote labels), the source [offset] of its `[`, and what
/// the read returned. At [FootnoteGate.bang], whether the key is [defined];
/// at [FootnoteGate.bracket], for a defined key, the citation's [position]
/// in the citation order and the [number] and [occurrence] it registered
/// with.
final class FootnoteCitationRead extends ResolutionLogEntry {
  /// A read at [gate] of a key the footnote definitions do not hold.
  const FootnoteCitationRead.miss(this.gate, this.key, this.offset)
    : defined = false,
      position = -1,
      number = 0,
      occurrence = 0;

  /// A read at [FootnoteGate.bang] of a defined key, which makes the bang a
  /// `!` before a citation.
  const FootnoteCitationRead.bang(this.key, this.offset)
    : gate = FootnoteGate.bang,
      defined = true,
      position = -1,
      number = 0,
      occurrence = 0;

  /// A citation of a defined key registered at [position] with [number] and
  /// [occurrence].
  const FootnoteCitationRead.citation(
    this.key,
    this.offset, {
    required this.position,
    required this.number,
    required this.occurrence,
  }) : gate = FootnoteGate.bracket,
       defined = true;

  /// The gate that read the candidate.
  final FootnoteGate gate;

  /// The footnote key the definitions are looked up with.
  final String key;

  /// The source offset of the candidate's `[`.
  final int offset;

  /// Whether the footnote definitions held [key].
  final bool defined;

  /// The citation's position in the citation order, or `-1` when none was
  /// registered.
  final int position;

  /// The footnote number the citation registered with, or `0`.
  final int number;

  /// The citation's occurrence among its key's citations, or `0`.
  final int occurrence;

  @override
  bool operator ==(Object other) =>
      other is FootnoteCitationRead &&
      other.gate == gate &&
      other.key == key &&
      other.offset == offset &&
      other.defined == defined &&
      other.position == position &&
      other.number == number &&
      other.occurrence == occurrence;

  @override
  int get hashCode =>
      Object.hash(gate, key, offset, defined, position, number, occurrence);

  @override
  String toString() => switch ((gate, defined)) {
    (_, false) => 'footnote.${gate.name}($key@$offset: miss)',
    (FootnoteGate.bang, true) => 'footnote.bang($key@$offset)',
    (FootnoteGate.bracket, true) =>
      'footnote.bracket($key@$offset #$number.$occurrence at $position)',
  };
}

/// An abbreviation the abbreviation pass applied: its [key], the [title]
/// it applied, and whether the expanded-byte budget [refused] the title,
/// which ends the pass over that text.
final class AbbreviationRead extends ResolutionLogEntry {
  /// The application of [key] with [title].
  const AbbreviationRead(this.key, this.title, {required this.refused});

  /// The abbreviation key matched.
  final String key;

  /// The title the abbreviations held for [key].
  final String title;

  /// Whether the expanded-byte budget refused [title].
  final bool refused;

  @override
  bool operator ==(Object other) =>
      other is AbbreviationRead &&
      other.key == key &&
      other.title == title &&
      other.refused == refused;

  @override
  int get hashCode => Object.hash(key, title, refused);

  @override
  String toString() => 'abbr($key -> "$title"${refused ? ', refused' : ''})';
}

/// Whether the logs [a] and [b] hold equal reads in the same order; a null
/// log, a unit that read nothing, equals an empty one.
bool resolutionLogsEqual(
  List<ResolutionLogEntry>? a,
  List<ResolutionLogEntry>? b,
) {
  final int n = a?.length ?? 0;
  if ((b?.length ?? 0) != n) {
    return false;
  }
  for (int i = 0; i < n; i++) {
    if (a![i] != b![i]) {
      return false;
    }
  }
  return true;
}

/// The reads and flags of the unit a recording resolution is resolving.
///
/// The log is made at the unit's first read, so a unit that reads nothing
/// allocates nothing.
final class ResolutionRecorder {
  List<ResolutionLogEntry>? _entries;

  /// The flags noted since [begin].
  int flags = 0;

  /// Starts a unit: forgets the reads and flags noted so far.
  void begin() {
    _entries = null;
    flags = 0;
  }

  /// Whether a read or a flag was noted since [begin].
  @pragma('vm:prefer-inline')
  bool get noted => flags != 0 || _entries != null;

  /// Notes [entry] as the unit's next read.
  void add(ResolutionLogEntry entry) {
    (_entries ??= <ResolutionLogEntry>[]).add(entry);
  }

  /// The unit's reads, or null when it read nothing. The recorder lets go
  /// of the list it returns, so the next unit starts a new log and nothing
  /// changes the list after it.
  List<ResolutionLogEntry>? takeEntries() {
    final List<ResolutionLogEntry>? entries = _entries;
    _entries = null;
    return entries;
  }
}
