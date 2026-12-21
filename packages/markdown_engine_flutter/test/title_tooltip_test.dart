// A link's and an image's title, shown as a browser shows an element's
// `title`: the element's semantics node carries the title as its tooltip,
// and a mouse hover shows the title under the element in the tooltip a
// titled abbreviation shows.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show MarkdownTitleTooltip;

/// Delegates that give a web link an action.
final MarkdownBuilderDelegates _live = MarkdownBuilderDelegates(
  onOpenWebLink: (Uri _) {},
);

Future<void> _pump(
  WidgetTester tester,
  String source, {
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(600, 600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 400,
            height: 400,
            child: MarkdownView(
              source,
              delegates: delegates,
              selectable: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// The semantics nodes whose tooltip is [tooltip].
List<SemanticsNode> _nodesWithTooltip(WidgetTester tester, String tooltip) {
  final List<SemanticsNode> found = <SemanticsNode>[];
  void walk(SemanticsNode node) {
    if (node.getSemanticsData().tooltip == tooltip) {
      found.add(node);
    }
    node.visitChildren((SemanticsNode child) {
      walk(child);
      return true;
    });
  }

  walk(
    RendererBinding
        .instance
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!,
  );
  return found;
}

/// [node]'s rectangle in global coordinates.
Rect _globalRect(SemanticsNode node) {
  Rect rect = node.rect;
  for (SemanticsNode? at = node; at != null; at = at.parent) {
    final Matrix4? transform = at.transform;
    if (transform != null) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
  }
  return rect;
}

/// Pumps [source] and checks that one semantics node carries [title] as its
/// tooltip, a link node when [link], and that a mouse over that node shows
/// [title] and a mouse away from it hides it.
Future<void> _expectTitle(
  WidgetTester tester,
  String source,
  String title, {
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool link = false,
}) async {
  await _pump(tester, source, delegates: delegates);
  final List<SemanticsNode> nodes = _nodesWithTooltip(tester, title);
  expect(nodes, hasLength(1), reason: source);
  expect(
    nodes.single.getSemanticsData().flagsCollection.isLink,
    link,
    reason: source,
  );
  final TestGesture mouse = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await mouse.addPointer(location: const Offset(590, 590));
  await mouse.moveTo(_globalRect(nodes.single).center);
  await tester.pump();
  expect(find.text(title), findsOneWidget, reason: source);
  await mouse.moveTo(const Offset(590, 590));
  await tester.pump();
  expect(find.text(title), findsNothing, reason: source);
  await mouse.removePointer();
}

void main() {
  late SemanticsHandle semantics;
  setUp(() {
    semantics = SemanticsBinding.instance.ensureSemantics();
  });
  tearDown(() => semantics.dispose());

  // Mutation: record a live link's control without its title.
  testWidgets('a live text link carries its title on its link node', (
    WidgetTester tester,
  ) async {
    await _expectTitle(
      tester,
      'Go [to the page](https://example.org "Live title") here.',
      'Live title',
      delegates: _live,
      link: true,
    );
  });

  // Mutation: record no titled range for a link with no action.
  testWidgets('a link with no action, or one the policy blocks, carries its '
      'title on a node of its text', (WidgetTester tester) async {
    await _expectTitle(
      tester,
      'Go [to the page](https://example.org "Idle title") here.',
      'Idle title',
    );
    await _expectTitle(
      tester,
      'Go [to the page](javascript:void(0) "Blocked title") here.',
      'Blocked title',
      delegates: _live,
    );
  });

  // Mutation: show the link's title on no inline widget's link node.
  testWidgets('a live link around one image carries its title on the link '
      'node', (WidgetTester tester) async {
    await _expectTitle(
      tester,
      '[![Box](box.png)](https://example.org "Widget link title")',
      'Widget link title',
      delegates: _live,
      link: true,
    );
  });

  // Mutation: draw an image without its title.
  testWidgets('an image carries its title, inline, alone in its paragraph '
      'and inside a link', (WidgetTester tester) async {
    await _expectTitle(
      tester,
      'See ![Box](box.png "Inline title") here.',
      'Inline title',
    );
    await _expectTitle(tester, '![Box](box.png "Block title")', 'Block title');
    await _expectTitle(
      tester,
      '[See ![Box](box.png "Linked image title")](https://example.org)',
      'Linked image title',
      delegates: _live,
    );
  });

  // Mutation: give every titled image a node of its own (the decorative
  // image gains one).
  testWidgets('a decorative image shows its title on hover and adds no node', (
    WidgetTester tester,
  ) async {
    const String title = 'Decorative title';
    await _pump(tester, 'See ![](box.png "$title") here.');
    expect(_nodesWithTooltip(tester, title), isEmpty);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(590, 590));
    await mouse.moveTo(tester.getCenter(find.byType(MarkdownTitleTooltip)));
    await tester.pump();
    expect(find.text(title), findsOneWidget);
    await mouse.removePointer();
  });
}
