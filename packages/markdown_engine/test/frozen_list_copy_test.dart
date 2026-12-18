import 'dart:collection';

import 'package:markdown_engine/src/ast.dart'
    show copyListAdding, copyListRange, freezeFreshList;
import 'package:test/test.dart';

/// A list read only by index: its iterator and `elementAt`, which a copy
/// through `sublist`, `List.of` or a spread walks, throw.
final class _IndexOnlyList<T> extends ListBase<T> {
  _IndexOnlyList(this._items);

  final List<T> _items;

  @override
  int get length => _items.length;

  @override
  set length(int value) => throw UnsupportedError('length');

  @override
  T operator [](int index) => _items[index];

  @override
  void operator []=(int index, T value) => throw UnsupportedError('[]=');

  @override
  Iterator<T> get iterator => throw StateError('iterated');

  @override
  T elementAt(int index) => throw StateError('iterated');
}

void main() {
  // A streamed block's lists are frozen views, copied as a fast path or a
  // settle replaces one element or drops a prefix: the copies read by
  // index. Mutation: copy through sublist, List.of or a spread.
  test('a frozen list copies by index', () {
    final List<String> source = _IndexOnlyList<String>(<String>['a', 'b', 'c']);
    final List<String> tail = copyListRange(source, 1);
    expect(tail, <String>['b', 'c']);
    expect(copyListRange(source, 0, 2), <String>['a', 'b']);
    expect(copyListRange(source, 3), isEmpty);
    expect(copyListAdding(source, 'd'), <String>['a', 'b', 'c', 'd']);
    expect(copyListAdding(_IndexOnlyList<String>(<String>[]), 'z'), <String>[
      'z',
    ]);

    // The copies are fresh and growable.
    tail.add('e');
    expect(tail, <String>['b', 'c', 'e']);
    final List<String> frozen = freezeFreshList(<String>['x', 'y']);
    final List<String> copied = copyListAdding(frozen, 'w')..[0] = 'v';
    expect(copied, <String>['v', 'y', 'w']);
    expect(frozen, <String>['x', 'y']);
  });
}
