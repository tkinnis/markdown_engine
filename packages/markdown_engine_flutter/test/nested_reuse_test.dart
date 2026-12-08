// A key in one list item rebuilds and repaints that item, not the list:
// nested blocks whose content, context and facts are unchanged are handed
// back from the row's last rebuild, items are keyed by blockId, and an item
// that its siblings' edits repaint unchanged gets a layer of its own.
//
// Each test names the mutation that fails it.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderObject, debugOnProfilePaint;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ListItemNode, ListNode, SourceSpan;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, RenderMarkdownParagraph;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show MarkdownItemRow, RenderMarkdownItemRow;

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

String _list(int n, {bool ordered = false}) => <String>[
  for (int i = 0; i < n; i++) '${ordered ? '${i + 1}.' : '-'} Item $i text',
].join('\n');

IncrementalParseResult _insert(IncrementalParseResult r, int at, String s) {
  final String src = r.document.source;
  return _parser.parseIncremental(
    src.substring(0, at) + s + src.substring(at),
    previousResult: r,
    editStartOffset: at,
    editOldEndOffset: at,
    editNewEndOffset: at + s.length,
  );
}

int _after(IncrementalParseResult r, String text) =>
    r.document.source.indexOf(text) + text.length;

Widget _host(
  MarkdownDocument doc, {
  MarkdownBuilderDelegates? delegates,
  bool scrollable = true,
  FocusNode? selectionFocus,
}) {
  Widget view = MarkdownView.document(
    document: doc,
    scrollable: scrollable,
    cacheExtent: scrollable ? 100000 : null,
    delegates: delegates ?? const MarkdownBuilderDelegates(),
    renderOptions: const MarkdownRenderOptions(virtualizeContainerItems: false),
  );
  if (!scrollable) {
    view = SingleChildScrollView(child: view);
  }
  if (selectionFocus != null) {
    view = SelectionArea(focusNode: selectionFocus, child: view);
  }
  return MaterialApp(
    home: Scaffold(body: SizedBox(width: 800, height: 600, child: view)),
  );
}

/// The text leaf widget and render object of every item, by its text.
Map<String, (Widget, RenderObject)> _leaves(
  WidgetTester tester,
) => <String, (Widget, RenderObject)>{
  for (final Element e
      in find.byType(MarkdownParagraphLeaf, skipOffstage: false).evaluate())
    (e.widget as MarkdownParagraphLeaf).plainText: (e.widget, e.renderObject!),
};

Future<Set<String>> _paintedText(Future<void> Function() frame) async {
  final Set<String> painted = <String>{};
  debugOnProfilePaint = (RenderObject o) {
    if (o is RenderMarkdownParagraph) {
      painted.add(o.leafText);
    }
  };
  try {
    await frame();
  } finally {
    debugOnProfilePaint = null;
  }
  return painted;
}

final class _CodeState extends StatefulWidget {
  const _CodeState(this.code);

  final String code;

  @override
  State<_CodeState> createState() => _CodeStateState();
}

final class _CodeStateState extends State<_CodeState> {
  late final String first = widget.code;

  @override
  Widget build(BuildContext context) => Text('state:$first');
}

void main() {
  // Mutations: build every nested block anew (return `build()` from
  // `_buildNestedBlock`); reuse on blockId alone (drop the contentIdentity
  // term of `reusableBuiltBlock`), which keeps item 40's old text.
  testWidgets('after a warm-up key, a key in item 40 of 71 rebuilds only item '
      '40', (WidgetTester tester) async {
    IncrementalParseResult r = _parser.parseIncremental(_list(71));
    await tester.pumpWidget(_host(r.document));
    r = _insert(r, _after(r, 'Item 40'), 'a');
    await tester.pumpWidget(_host(r.document));
    final Map<String, (Widget, RenderObject)> before = _leaves(tester);
    r = _insert(r, _after(r, 'Item 40a'), 'b');
    await tester.pumpWidget(_host(r.document));
    final Map<String, (Widget, RenderObject)> after = _leaves(tester);
    expect(after.keys, contains('Item 40ab text'));
    expect(after.keys, isNot(contains('Item 40a text')));
    for (int i = 0; i < 71; i++) {
      if (i == 40) {
        continue;
      }
      final String text = 'Item $i text';
      expect(
        identical(after[text]!.$1, before[text]!.$1),
        isTrue,
        reason: text,
      );
      expect(
        identical(after[text]!.$2, before[text]!.$2),
        isTrue,
        reason: text,
      );
    }
  });

  // Mutation: drop the item key (`MarkdownItemRow` without
  // `ValueKey(blockId)`), so items after the new one are matched by position.
  testWidgets('Enter in item 40 mounts only the new item, and an item '
      'inserted at the top keeps every consumer State with its own item', (
    WidgetTester tester,
  ) async {
    IncrementalParseResult r = _parser.parseIncremental(_list(71));
    await tester.pumpWidget(_host(r.document));
    r = _insert(r, _after(r, 'Item 40'), 'a');
    await tester.pumpWidget(_host(r.document));
    final Map<String, (Widget, RenderObject)> before = _leaves(tester);
    r = _insert(r, _after(r, 'Item 40a text'), '\n- New item');
    await tester.pumpWidget(_host(r.document));
    final Map<String, (Widget, RenderObject)> after = _leaves(tester);
    expect(after.keys, contains('New item'));
    for (int i = 0; i < 71; i++) {
      final String text = i == 40 ? 'Item 40a text' : 'Item $i text';
      expect(
        identical(after[text]!.$2, before[text]!.$2),
        isTrue,
        reason: text,
      );
    }

    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      buildersReadPositionsLate: true,
      codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
          _CodeState(node.literal.trim()),
    );
    String fenced(int n) => <String>[
      for (int i = 0; i < n; i++) '- item $i\n\n  ```\n  code $i\n  ```',
    ].join('\n');
    IncrementalParseResult c = _parser.parseIncremental(fenced(5));
    await tester.pumpWidget(_host(c.document, delegates: delegates));
    c = _insert(c, _after(c, 'item 2'), 'x');
    await tester.pumpWidget(_host(c.document, delegates: delegates));
    c = _insert(c, 0, '- item new\n\n  ```\n  code new\n  ```\n');
    await tester.pumpWidget(_host(c.document, delegates: delegates));
    for (int i = 0; i < 5; i++) {
      expect(find.text('state:code $i'), findsOneWidget, reason: 'code $i');
    }
    expect(find.text('state:code new'), findsOneWidget);
  });

  // Mutations: drop the index term of an ordered item's facts; drop the
  // marker width from the list facts.
  testWidgets('an ordered list renumbers on an insert at the top and widens '
      'its markers at 10', (WidgetTester tester) async {
    IncrementalParseResult r = _parser.parseIncremental(
      _list(5, ordered: true),
    );
    await tester.pumpWidget(_host(r.document));
    r = _insert(r, _after(r, 'Item 2'), 'a');
    await tester.pumpWidget(_host(r.document));
    r = _insert(r, 0, '1. First\n');
    await tester.pumpWidget(_host(r.document));
    for (int i = 1; i <= 6; i++) {
      expect(find.text('$i.'), findsOneWidget, reason: '$i.');
    }

    IncrementalParseResult nine = _parser.parseIncremental(
      _list(9, ordered: true),
    );
    await tester.pumpWidget(_host(nine.document));
    nine = _insert(nine, _after(nine, 'Item 4'), 'a');
    await tester.pumpWidget(_host(nine.document));
    final double left9 = tester.getTopLeft(find.text('Item 0 text')).dx;
    nine = _insert(nine, nine.document.source.length, '\n10. Ten');
    await tester.pumpWidget(_host(nine.document));
    final double left10 = tester.getTopLeft(find.text('Ten')).dx;
    expect(left10, greaterThan(left9));
    expect(tester.getTopLeft(find.text('Item 0 text')).dx, left10);
  });

  // Mutation: drop the render context term of `reusableBuiltBlock`, so an
  // item kept from a one-item list registers with the wrong selection
  // container.
  testWidgets('a list going from two items to one and back copies every '
      'item', (WidgetTester tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final FocusNode focus = FocusNode();
    addTearDown(focus.dispose);
    IncrementalParseResult r = _parser.parseIncremental(
      'lead\n\n- one\n- two\n\nend\n',
    );
    Future<void> show() =>
        tester.pumpWidget(_host(r.document, selectionFocus: focus));
    await show();
    r = _insert(r, _after(r, 'one'), 'a');
    await show();
    final int at = r.document.source.indexOf('\n- two');
    r = _parser.parseIncremental(
      r.document.source.replaceFirst('\n- two', ''),
      previousResult: r,
      editStartOffset: at,
      editOldEndOffset: at + 6,
      editNewEndOffset: at,
    );
    await show();
    r = _insert(r, _after(r, 'onea'), '\n- two');
    await show();
    r = _insert(r, _after(r, 'two'), 'b');
    await show();
    final TestGesture g = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await g.down(tester.getTopLeft(find.text('lead')) + const Offset(1, 5));
    await tester.pump();
    await g.moveTo(
      tester.getBottomRight(find.text('end')) - const Offset(1, 5),
    );
    await tester.pump();
    await g.up();
    await tester.pump();
    copied = null;
    Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
    await tester.pump();
    expect(copied, contains('onea'));
    expect(copied, contains('twob'));
  });

  // Mutation: hand back no nested block below the top level (skip reuse when
  // `renderContext.listDepth > 0`).
  testWidgets('a key in a nested item keeps the other items of both lists', (
    WidgetTester tester,
  ) async {
    final String src = <String>[
      for (int i = 0; i < 6; i++)
        '- Outer $i\n${<String>[for (int j = 0; j < 4; j++) '  - Inner $i.$j'].join('\n')}',
    ].join('\n');
    IncrementalParseResult r = _parser.parseIncremental(
      '$src\n\n> - Quoted 0\n> - Quoted 1\n> - Quoted 2\n',
    );
    await tester.pumpWidget(_host(r.document));
    for (final String target in <String>['Inner 3.2', 'Quoted 1']) {
      r = _insert(r, _after(r, target), 'a');
      await tester.pumpWidget(_host(r.document));
      final Map<String, (Widget, RenderObject)> before = _leaves(tester);
      r = _insert(r, _after(r, '${target}a'), 'b');
      await tester.pumpWidget(_host(r.document));
      final Map<String, (Widget, RenderObject)> after = _leaves(tester);
      int kept = 0;
      for (final String text in before.keys) {
        if (text.startsWith(target)) {
          continue;
        }
        expect(
          identical(after[text]?.$1, before[text]!.$1),
          isTrue,
          reason: '$target: $text',
        );
        kept++;
      }
      expect(kept, greaterThan(5));
    }
  });

  // Mutation: rebuild an item row of a list built item by item without its
  // last rebuild's nested blocks (`buildInner()` in place of
  // `_nestedReuse.rebuild(itemId, buildInner)` in `_virtualRowBuilder`).
  testWidgets('in a long list built item by item, the default, a key in one '
      'nested block of an item keeps its other nested blocks', (
    WidgetTester tester,
  ) async {
    Widget host(MarkdownDocument doc) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 800,
          height: 600,
          child: MarkdownView.document(document: doc, cacheExtent: 100000),
        ),
      ),
    );
    IncrementalParseResult r = _parser.parseIncremental(
      <String>[
        for (int i = 0; i < 71; i++) '- Item $i first\n\n  Item $i second',
      ].join('\n\n'),
    );
    expect(const MarkdownRenderOptions().virtualizeContainerItems, isTrue);
    await tester.pumpWidget(host(r.document));
    r = _insert(r, _after(r, 'Item 40 second'), 'a');
    await tester.pumpWidget(host(r.document));
    final Map<String, (Widget, RenderObject)> before = _leaves(tester);
    r = _insert(r, _after(r, 'Item 40 seconda'), 'b');
    await tester.pumpWidget(host(r.document));
    final Map<String, (Widget, RenderObject)> after = _leaves(tester);
    expect(after.keys, contains('Item 40 secondab'));
    for (final String text in <String>['Item 40 first', 'Item 39 second']) {
      expect(
        identical(after[text]!.$1, before[text]!.$1),
        isTrue,
        reason: text,
      );
      expect(
        identical(after[text]!.$2, before[text]!.$2),
        isTrue,
        reason: text,
      );
    }
  });

  // Mutation: compare no render context when handing back a nested block
  // (`sameContext: true` in `_buildNestedBlock`), so the items kept from
  // the rebuild before the span root existed have no span scope.
  testWidgets('a span root created between two keys reaches the items the '
      'second key keeps', (WidgetTester tester) async {
    IncrementalParseResult r = _parser.parseIncremental(
      'lead\n\n- one\n- two\n- three\n\nend\n',
    );
    Element leafOf(String text) => tester.element(
      find.byWidgetPredicate(
        (Widget w) => w is MarkdownParagraphLeaf && w.plainText == text,
      ),
    );
    await tester.pumpWidget(_host(r.document));
    r = _insert(r, _after(r, 'two'), 'x');
    await tester.pumpWidget(_host(r.document));
    // A lookup from inside the list, with no consumer builder, creates the
    // list's span root lazily.
    final SourceSpan? before = MarkdownBlockScope.maybeSpanOf(leafOf('one'))
        ?.value;
    expect(before, (r.document.blocks[1] as ListNode).span);
    r = _insert(r, _after(r, 'twox'), 'y');
    await tester.pumpWidget(_host(r.document));
    final ListItemNode one = (r.document.blocks[1] as ListNode).items[0];
    final SourceSpan? after = MarkdownBlockScope.maybeSpanOf(leafOf('one'))
        ?.value;
    expect(after, isNotNull);
    expect(after!.startOffset, greaterThanOrEqualTo(one.span.startOffset));
    expect(after.endOffset, lessThanOrEqualTo(one.span.endOffset));
  });

  // Mutation: drop the consumer-position term of `reusableBuiltBlock`.
  testWidgets('a consumer builder that reads node.span while building sees '
      'the span shifted by an edit in an earlier item', (
    WidgetTester tester,
  ) async {
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
          Text('at:${node.span.startOffset}'),
    );
    IncrementalParseResult r = _parser.parseIncremental(
      'lead\n\n- a\n- b\n\n  ```\n  x\n  ```\n',
    );
    await tester.pumpWidget(_host(r.document, delegates: delegates));
    for (final String s in <String>['c', 'd', 'e']) {
      r = _insert(r, _after(r, '- a'), s);
      await tester.pumpWidget(_host(r.document, delegates: delegates));
      final ListNode list = r.document.blocks[1] as ListNode;
      final int start = list.items[1].children[1].span.startOffset;
      expect(find.text('at:$start'), findsOneWidget, reason: s);
    }
  });

  // Mutation: promote no item (return early from
  // `RenderMarkdownItemRow._promote`).
  testWidgets('after three warm-up keys a key in item 40 of 71 paints only '
      'item 40', (WidgetTester tester) async {
    IncrementalParseResult r = _parser.parseIncremental(_list(71));
    await tester.pumpWidget(_host(r.document));
    for (final String s in <String>['a', 'b', 'c']) {
      r = _insert(r, _after(r, 'Item 40'), s);
      await tester.pumpWidget(_host(r.document));
    }
    r = _insert(r, _after(r, 'Item 40'), 'd');
    final Set<String> painted = await _paintedText(
      () => tester.pumpWidget(_host(r.document)),
    );
    expect(painted, <String>{'Item 40dcba text'});
  });

  // Mutation: count every paint without an own change (drop the
  // `outer == true` term in `RenderMarkdownItemRow.paint`), so scrolling
  // promotes items.
  testWidgets('scrolling lists, flat and nested, in a sliver and in a column, '
      'promotes no item', (WidgetTester tester) async {
    final String nested = <String>[
      for (int i = 0; i < 20; i++) '- Outer $i\n  - Mid $i\n    - Deep $i',
    ].join('\n');
    for (final bool scrollable in <bool>[true, false]) {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '${_list(71)}\n\nbreak\n\n$nested\n',
      );
      await tester.pumpWidget(_host(doc, scrollable: scrollable));
      final ScrollableState scroll = tester.state(find.byType(Scrollable));
      for (int i = 0; i < 10; i++) {
        scroll.position.jumpTo(5.0 * (i + 1));
        await tester.pump();
      }
      final Iterable<RenderMarkdownItemRow> items = tester
          .renderObjectList(find.byType(MarkdownItemRow, skipOffstage: false))
          .whereType<RenderMarkdownItemRow>();
      expect(items, isNotEmpty);
      expect(
        items.where((RenderMarkdownItemRow b) => b.isPromoted),
        isEmpty,
        reason: 'scrollable: $scrollable',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
