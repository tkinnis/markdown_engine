/// The one owner of footnote numbering: the positions of every citation of
/// each defined footnote key, and the numbers and occurrences they give.
library;

/// The citations of one document's defined footnote keys, by position.
///
/// It holds, per key, the ascending positions of its citations, and the
/// ascending first positions of the cited keys. A key's number is 1 plus the
/// rank of its first position among every cited key's first position; a
/// citation's occurrence is 1 plus the number of the key's positions before
/// it. Both are read by binary search, so citations may be registered and
/// removed in any order and the answers are those of the positions held.
///
/// A main-body citation's position is its source offset, except that within
/// a details block the summary's offsets come before the children's, as the
/// summary resolves first; the inline resolver maps them. A citation inside
/// a footnote body takes [bodyPosition], after every source offset, in the
/// order the footnote step walks the bodies. A parse that resolves its main
/// body and then walks the bodies registers in ascending position, so every
/// registration is an append and the numbers are those of first citation.
final class FootnoteCitationOrder {
  /// The position of the first citation inside a footnote body: past every
  /// source offset a document can hold, and exact as an integer on every
  /// platform (2^52).
  static const int _bodyPositionBase = 0x10000000000000;

  /// The position of the citation at [ordinal] (from 0) in the footnote
  /// step's walk of the bodies.
  @pragma('vm:prefer-inline')
  static int bodyPosition(int ordinal) => _bodyPositionBase + ordinal;

  /// The ascending citation positions of each cited key.
  final Map<String, List<int>> _positions = <String, List<int>>{};

  /// The first position of each cited key, ascending.
  final List<int> _firsts = <int>[];

  /// The key whose first position is the [_firsts] entry at the same index.
  final List<String> _firstKeys = <String>[];

  /// How many keys are cited.
  int get citedCount => _firstKeys.length;

  /// The key numbered [index] + 1.
  String keyAt(int index) => _firstKeys[index];

  /// Whether [key] is cited.
  bool isCited(String key) => _positions.containsKey(key);

  /// The number of [key], or `0` when it is not cited.
  int numberOf(String key) {
    final List<int>? ps = _positions[key];
    return ps == null ? 0 : _rankOfFirst(key, ps[0]) + 1;
  }

  /// How many citations of [key] are registered.
  int referenceCount(String key) => _positions[key]?.length ?? 0;

  /// The occurrence of the citation of [key] registered at [position]: 1
  /// plus the number of the key's positions before it, or `0` when no
  /// citation of [key] is registered there.
  int occurrenceOf(String key, int position) {
    final List<int>? ps = _positions[key];
    if (ps == null) {
      return 0;
    }
    final int at = _lowerBound(ps, position);
    return at < ps.length && ps[at] == position ? at + 1 : 0;
  }

  /// Registers a citation of [key] at [position] and returns its number and
  /// occurrence. A citation at a position the key already holds counts after
  /// the ones there.
  ({int number, int occurrence}) register(String key, int position) {
    final List<int>? ps = _positions[key];
    if (ps == null) {
      _positions[key] = <int>[position];
      final int rank = _insertFirst(key, position);
      return (number: rank + 1, occurrence: 1);
    }
    final int at = _upperBound(ps, position);
    if (at == 0) {
      _removeFirst(key, ps[0]);
      ps.insert(0, position);
      final int rank = _insertFirst(key, position);
      return (number: rank + 1, occurrence: 1);
    }
    if (at == ps.length) {
      ps.add(position);
    } else {
      ps.insert(at, position);
    }
    return (number: _rankOfFirst(key, ps[0]) + 1, occurrence: at + 1);
  }

  /// Removes one citation of [key] at [position]; a key left with no
  /// citation is not cited.
  void remove(String key, int position) {
    final List<int>? ps = _positions[key];
    if (ps == null) {
      return;
    }
    final int at = _lowerBound(ps, position);
    if (at == ps.length || ps[at] != position) {
      return;
    }
    if (at != 0) {
      ps.removeAt(at);
      return;
    }
    _removeFirst(key, position);
    ps.removeAt(0);
    if (ps.isEmpty) {
      _positions.remove(key);
    } else {
      _insertFirst(key, ps[0]);
    }
  }

  /// Removes every citation at or past [position]; a key left with no
  /// citation is not cited.
  void removeFrom(int position) {
    List<String>? reaching;
    for (final MapEntry<String, List<int>> e in _positions.entries) {
      if (e.value.last >= position) {
        (reaching ??= <String>[]).add(e.key);
      }
    }
    if (reaching == null) {
      return;
    }
    for (final String key in reaching) {
      final List<int> ps = _positions[key]!;
      final int at = _lowerBound(ps, position);
      if (at == 0) {
        _removeFirst(key, ps[0]);
        _positions.remove(key);
      } else {
        ps.length = at;
      }
    }
  }

  /// Forgets every citation.
  void clear() {
    if (_positions.isEmpty) {
      return;
    }
    _positions.clear();
    _firsts.clear();
    _firstKeys.clear();
  }

  /// Inserts [key]'s first position [position] after any equal one and
  /// returns its index.
  int _insertFirst(String key, int position) {
    final int at = _upperBound(_firsts, position);
    if (at == _firsts.length) {
      _firsts.add(position);
      _firstKeys.add(key);
    } else {
      _firsts.insert(at, position);
      _firstKeys.insert(at, key);
    }
    return at;
  }

  void _removeFirst(String key, int position) {
    final int at = _rankOfFirst(key, position);
    _firsts.removeAt(at);
    _firstKeys.removeAt(at);
  }

  /// The index of [key]'s first position [first] in [_firsts].
  int _rankOfFirst(String key, int first) {
    int i = _lowerBound(_firsts, first);
    while (_firstKeys[i] != key) {
      i++;
    }
    return i;
  }

  /// The index of the first entry of [list] at or past [value].
  static int _lowerBound(List<int> list, int value) {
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

  /// The index of the first entry of [list] past [value].
  static int _upperBound(List<int> list, int value) {
    final int len = list.length;
    if (len == 0 || list[len - 1] <= value) {
      return len;
    }
    int lo = 0;
    int hi = len;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (list[mid] <= value) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}
