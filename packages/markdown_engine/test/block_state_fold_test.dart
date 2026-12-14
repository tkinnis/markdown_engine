import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:test/test.dart';

// ListItemNode keeps its task state and its frozen-children flag in one
// private int. These tests pin that every task state the public constructor
// accepts reads back unchanged through the public getters, ==, hashCode,
// contentHash and shiftSpan, for public (const), frozen (parser-built) and
// shifted items alike.

const SourceSpan _span = SourceSpan(
  startOffset: 0,
  endOffset: 12,
  startLine: 1,
  endLine: 2,
);

const List<MarkdownBlockNode> _body = <MarkdownBlockNode>[
  ParagraphNode(
    blockId: 'p',
    children: <MarkdownInlineNode>[TextNode('body')],
    span: SourceSpan(startOffset: 2, endOffset: 6, startLine: 1, endLine: 1),
  ),
];

const List<(int, int)> _deltas = <(int, int)>[
  (0, 0),
  (1, 0),
  (0, 1),
  (9, 4),
  (1 << 40, 1 << 20),
];

/// Checks a node's frozen flag through its [children] getter: a frozen node
/// returns its list as is, any other node an unmodifiable view of it.
void _expectChildrenView(
  List<MarkdownBlockNode> children,
  List<MarkdownBlockNode> source, {
  required bool frozen,
}) {
  expect(identical(children, source), frozen);
  expect(children, equals(source));
  expect(() => children.add(_body.first), throwsUnsupportedError);
}

/// Shifts [node] by every delta and back, and checks that [read] (the folded
/// public value) and the node's equality survive each copy.
void _expectShiftsKeep<T extends MarkdownBlockNode, V>(
  T node,
  V Function(T) read,
) {
  final V value = read(node);
  final int hash = node.contentHash;
  for (final (int d, int l) in _deltas) {
    final T shifted = node.shiftSpan(d, l) as T;
    expect(read(shifted), equals(value));
    expect(shifted.contentHash, equals(hash));
    final T back = shifted.shiftSpan(-d, -l) as T;
    expect(read(back), equals(value));
    expect(back, equals(node));
    expect(back.hashCode, equals(node.hashCode));
    if (d != 0 || l != 0) {
      expect(shifted, isNot(equals(node)));
    }
  }
}

void main() {
  group('ListItemNode task state and frozen flag', () {
    test('round-trip every task state on public, frozen and shifted items', () {
      // Mutation: give the frozen factory's state the code for an unchecked
      // task when the task state is null (`_listItemStateOf`, `1` -> `2`).
      final Map<bool?, ListItemNode> publicByState = <bool?, ListItemNode>{};
      for (final bool? state in <bool?>[null, false, true]) {
        final ListItemNode public = ListItemNode(
          blockId: 'li',
          taskState: state,
          children: _body,
          span: _span,
        );
        final ListItemNode frozen = createFrozenListItemNode(
          blockId: 'li',
          taskState: state,
          children: _body,
          span: _span,
          direction: HtmlDirection.none,
        );
        publicByState[state] = public;
        for (final ListItemNode n in <ListItemNode>[public, frozen]) {
          expect(n.taskState, state);
          expect(n.isChecked, state);
          expect(n.isTaskItem, state != null);
          _expectShiftsKeep(n, (ListItemNode x) => x.taskState);
          _expectShiftsKeep(n, (ListItemNode x) => x.isTaskItem);
        }
        expect(frozen, equals(public));
        expect(frozen.hashCode, equals(public.hashCode));
        expect(frozen.contentHash, equals(public.contentHash));
        _expectChildrenView(public.children, _body, frozen: false);
        _expectChildrenView(frozen.children, _body, frozen: true);
        _expectChildrenView(
          frozen.shiftSpan(0, 0).children,
          _body,
          frozen: true,
        );
        // A shifted copy of a public item is not frozen: shifted there and
        // back, its children are still an unmodifiable view. Mutation: give
        // the shifted constructor the frozen codes (`1/3/2` -> `5/7/6`).
        _expectChildrenView(
          public.shiftSpan(3, 1).shiftSpan(-3, -1).children,
          _body,
          frozen: false,
        );
        // A shifted frozen item shifts its children instead of returning the
        // source list.
        final ListItemNode shifted = frozen.shiftSpan(3, 1);
        expect(identical(shifted.children, _body), isFalse);
        expect(shifted.children.first.span.startOffset, equals(5));
      }
      // Distinct task states stay distinct in ==, hashCode and contentHash.
      final List<ListItemNode> items = publicByState.values.toList();
      for (int i = 0; i < items.length; i++) {
        for (int j = i + 1; j < items.length; j++) {
          expect(items[i], isNot(equals(items[j])));
          expect(items[i].contentHash, isNot(equals(items[j].contentHash)));
        }
      }
    });

    test('const items stay const and canonical', () {
      // Mutation: swap the checked and unchecked codes in the public
      // constructor (`3 : 2` -> `2 : 3`).
      const ListItemNode a = ListItemNode(blockId: 'c', taskState: true);
      const ListItemNode b = ListItemNode(blockId: 'c', taskState: true);
      const ListItemNode none = ListItemNode(blockId: 'c');
      expect(identical(a, b), isTrue);
      expect(a.taskState, isTrue);
      expect(none.taskState, isNull);
      expect(a, isNot(equals(none)));
    });
  });
}
