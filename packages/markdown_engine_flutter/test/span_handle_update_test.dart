// An edit updates the span handles of the blocks after it without walking
// their nested blocks: a moved block with the same blockId and an identical
// contentIdentity holds the same nested ids, so only the nested spans
// something listens to are re-resolved.
//
// Each test names the mutation that fails it.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show BlockQuoteNode, ListItemNode, ListNode, ParagraphNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart' show countShiftedChildLists;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_scope.dart'
    show ChildBlockSpanHandle, RootBlockSpanHandle;

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

/// 200 lists, each item holding a fenced code block.
String _listsSource() {
  final StringBuffer b = StringBuffer('lead paragraph\n\n');
  for (int i = 0; i < 200; i++) {
    b
      ..writeln('- item $i')
      ..writeln()
      ..writeln('  ```')
      ..writeln('  code $i')
      ..writeln('  ```')
      ..writeln()
      ..writeln('para $i')
      ..writeln();
  }
  return b.toString();
}

Widget _host(MarkdownDocument doc, MarkdownBuilderDelegates delegates) =>
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 800,
          height: 600,
          child: MarkdownView.document(
            document: doc,
            delegates: delegates,
            cacheExtent: 1000000,
          ),
        ),
      ),
    );

ListItemNode _firstItem(MarkdownBlockNode list) => (list as ListNode).items[0];

/// Builds, lays out and paints one frame of [widget] synchronously, as
/// `pumpWidget` does, so a debug counter can wrap the whole frame.
void _frameSync(WidgetTester tester, Widget widget) {
  final TestWidgetsFlutterBinding binding = tester.binding;
  binding.attachRootWidget(binding.wrapWithDefaultView(widget));
  binding.scheduleFrame();
  binding.handleBeginFrame(null);
  binding.handleDrawFrame();
}

void main() {
  // Mutation: remove the same-identity branch of
  // `RootBlockSpanHandle.updateNode`, so every moved list walks its items.
  testWidgets('an edit at the top reads no children of the moved blocks when '
      'no nested span is listened to', (WidgetTester tester) async {
    int built = 0;
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      buildersReadPositionsLate: true,
      codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
        built++;
        return Text(node.literal);
      },
    );
    final String src = _listsSource();
    final IncrementalParseResult r0 = _parser.parseIncremental(src);
    await tester.pumpWidget(_host(r0.document, delegates));
    expect(built, 200);
    final IncrementalParseResult r1 = _parser.parseIncremental(
      'x$src',
      previousResult: r0,
      editStartOffset: 0,
      editOldEndOffset: 0,
      editNewEndOffset: 1,
    );
    final (_, int reads) = countShiftedChildLists(
      () => _frameSync(tester, _host(r1.document, delegates)),
    );
    await tester.pump();
    expect(built, 200);
    expect(reads, 0);
  });

  // Mutation: skip the live child notifiers in the same-identity branch
  // (return before `_updateLiveChildNotifiers`).
  testWidgets('a nested span listened to after the edit is shifted in the '
      'same frame', (WidgetTester tester) async {
    final Map<String, ValueListenable<SourceSpan>> spans =
        <String, ValueListenable<SourceSpan>>{};
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      buildersReadPositionsLate: true,
      codeBlockBuilder: (BuildContext context, CodeBlockNode node) => Builder(
        builder: (BuildContext inner) {
          spans[node.literal.trim()] = MarkdownBlockScope.spanOf(inner);
          return Text(node.literal);
        },
      ),
    );
    final String src = _listsSource();
    final IncrementalParseResult r0 = _parser.parseIncremental(src);
    await tester.pumpWidget(_host(r0.document, delegates));
    final ValueListenable<SourceSpan> span = spans['code 150']!;
    final int before = span.value.startOffset;
    final List<int> seen = <int>[];
    void listener() => seen.add(span.value.startOffset);
    span.addListener(listener);
    addTearDown(() => span.removeListener(listener));

    final IncrementalParseResult r1 = _parser.parseIncremental(
      'xy$src',
      previousResult: r0,
      editStartOffset: 0,
      editOldEndOffset: 0,
      editNewEndOffset: 2,
    );
    await tester.pumpWidget(_host(r1.document, delegates));
    expect(seen, <int>[before + 2]);
    final CodeBlockNode code =
        _firstItem(r1.document.blocks[1 + 2 * 150]).children[1]
            as CodeBlockNode;
    expect(span.value, code.span);
  });

  group('RootBlockSpanHandle.updateNode', () {
    // Mutation: in the same-identity branch, shift the live child spans by
    // the root's own offset and line delta instead of reading them from the
    // new node.
    test('a same-identity update whose nested span moves alone reports the '
        'exact nested span', () {
      final MarkdownDocument a = _engine.parse('>  a\n');
      final MarkdownDocument b = reconcileBlockIds(a, _engine.parse('> a\n'));
      final MarkdownBlockNode qa = a.blocks.single;
      final MarkdownBlockNode qb = b.blocks.single;
      expect(qb.blockId, qa.blockId);
      expect(identical(qb.contentIdentity, qa.contentIdentity), isTrue);
      final ParagraphNode pa =
          (qa as BlockQuoteNode).children.single as ParagraphNode;
      final ParagraphNode pb =
          (qb as BlockQuoteNode).children.single as ParagraphNode;
      expect(pb.span.endOffset, pa.span.endOffset - 1);
      expect(qb.span.startOffset, qa.span.startOffset);

      final RootBlockSpanHandle root = RootBlockSpanHandle(qa, blockIndex: 0);
      addTearDown(root.dispose);
      final ValueListenable<SourceSpan> child = root
          .childHandleFor(pa.blockId, pa.span)
          .listenable;
      root.updateNode(qb);
      expect(child.value, pb.span);
    });

    // Mutation: resolve a new notifier from the handle's last stored span
    // (`_latestSpan`) instead of the root's current node.
    test('a nested span read for the first time after ten same-identity '
        'updates is the current one', () {
      final MarkdownBlockNode list = _engine
          .parse('- a\n\n  ```\n  x\n  ```\n')
          .blocks
          .single;
      final MarkdownBlockNode code = _firstItem(list).children[1];
      final RootBlockSpanHandle root = RootBlockSpanHandle(list, blockIndex: 0);
      addTearDown(root.dispose);
      final ChildBlockSpanHandle child = root.childHandleFor(
        code.blockId,
        code.span,
      );
      MarkdownBlockNode moved = list;
      for (int i = 0; i < 10; i++) {
        moved = moved.shiftSpan(3, 1);
        root.updateNode(moved);
      }
      expect(child.listenable.value, _firstItem(moved).children[1].span);
      expect(child.listenable.value.startOffset, code.span.startOffset + 30);
    });

    // Mutation: take the same-identity branch for a changed block too (test
    // `blockId` alone), so a removed nested block keeps its handle.
    test('an edit that removes a nested block retires its child handle, and '
        'an undo in the same frame revives it', () {
      final IncrementalParseResult r0 = _parser.parseIncremental(
        'lead\n\n- a\n- b\n\nend\n',
      );
      final ListNode list = r0.document.blocks[1] as ListNode;
      final RootBlockSpanHandle root = RootBlockSpanHandle(list, blockIndex: 1);
      addTearDown(root.dispose);
      final ChildBlockSpanHandle a = root.childHandleFor(
        list.items[0].blockId,
        list.items[0].span,
      );
      final ChildBlockSpanHandle b = root.childHandleFor(
        list.items[1].blockId,
        list.items[1].span,
      );
      expect(root.debugChildHandleCount, 2);

      final String src = r0.document.source;
      final int at = src.indexOf('- b\n');
      final IncrementalParseResult r1 = _parser.parseIncremental(
        src.substring(0, at) + src.substring(at + 4),
        previousResult: r0,
        editStartOffset: at,
        editOldEndOffset: at + 4,
        editNewEndOffset: at,
      );
      final MarkdownBlockNode shorter = r1.document.blocks[1];
      expect(shorter.blockId, list.blockId);
      root.updateNode(shorter);
      expect(root.debugChildHandleCount, 1);

      root.updateNode(list);
      expect(root.debugChildHandleCount, 2);
      expect(
        identical(
          root.childHandleFor(list.items[1].blockId, list.items[1].span),
          b,
        ),
        isTrue,
      );
      expect(
        identical(
          root.childHandleFor(list.items[0].blockId, list.items[0].span),
          a,
        ),
        isTrue,
      );
    });
  });
}
