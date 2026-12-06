// The nested-block anchor registry: identity-checked registration, and the
// anchor widget moving its registration when its id or registry changes.
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_anchor_registry.dart';
import 'package:markdown_engine_flutter/src/controller.dart'
    show debugControllerAnchorRegistryCount;

void main() {
  test('unregistering one anchor keeps the others under its id', () {
    final MarkdownBlockAnchorRegistry registry = MarkdownBlockAnchorRegistry();
    final RenderBox a = RenderConstrainedBox(
      additionalConstraints: const BoxConstraints(),
    );
    final RenderBox b = RenderConstrainedBox(
      additionalConstraints: const BoxConstraints(),
    );
    registry
      ..register('x', a)
      ..register('x', b)
      ..register('x', b);
    expect(registry.debugAnchorsFor('x'), <RenderBox>[a, b]);
    expect(registry.firstAnchor('x', (RenderBox r) => true), same(a));
    expect(registry.firstAnchor('x', (RenderBox r) => r == b), same(b));
    registry.unregister('x', a);
    expect(registry.firstAnchor('x', (RenderBox r) => true), same(b));
    registry.unregister('x', a);
    expect(registry.debugAnchorsFor('x'), <RenderBox>[b]);
    registry.unregister('x', b);
    expect(registry.debugAnchorsFor('x'), isEmpty);
    expect(registry.debugRegisteredIds, isEmpty);
    expect(registry.firstAnchor('x', (RenderBox r) => true), isNull);
    // Mutation that fails this test: `unregister` removing the id's whole
    // entry instead of the one anchor.
  });

  testWidgets('a rebuilt anchor moves to its new id and its new registry', (
    WidgetTester tester,
  ) async {
    final MarkdownBlockAnchorRegistry first = MarkdownBlockAnchorRegistry();
    final MarkdownBlockAnchorRegistry second = MarkdownBlockAnchorRegistry();
    Widget anchor(MarkdownBlockAnchorRegistry registry, String id) =>
        Directionality(
          textDirection: TextDirection.ltr,
          child: MarkdownBlockAnchor(
            registry: registry,
            blockId: id,
            child: const SizedBox(width: 10.0, height: 10.0),
          ),
        );

    await tester.pumpWidget(anchor(first, 'old'));
    final RenderBox box = tester.renderObject<RenderBox>(
      find.byType(MarkdownBlockAnchor),
    );
    expect(first.debugAnchorsFor('old'), <RenderBox>[box]);

    await tester.pumpWidget(anchor(first, 'new'));
    expect(
      tester.renderObject<RenderBox>(find.byType(MarkdownBlockAnchor)),
      same(box),
    );
    expect(first.debugAnchorsFor('old'), isEmpty);
    expect(first.debugAnchorsFor('new'), <RenderBox>[box]);

    await tester.pumpWidget(anchor(second, 'new'));
    expect(first.debugRegisteredIds, isEmpty);
    expect(second.debugAnchorsFor('new'), <RenderBox>[box]);

    await tester.pumpWidget(const SizedBox());
    expect(second.debugRegisteredIds, isEmpty);
    // Mutation that fails this test: `updateRenderObject` ignoring a
    // registry change (the box stays in the first registry).
  });

  testWidgets('disposing a host releases its registry and registration', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument doc = const MarkdownEngine().parse(
      '> Para.\n>\n> ## Heading\n',
    );
    final MarkdownController controller = MarkdownController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MarkdownView.document(
          document: doc,
          controller: controller,
          renderOptions: const MarkdownRenderOptions(alignNestedBlocks: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final BlockAnchorHostDebug host = tester.allStates
        .whereType<BlockAnchorHostDebug>()
        .single;
    expect(host.debugAnchorRegistryCount, 1);
    expect(debugControllerAnchorRegistryCount(controller), 1);
    await tester.pumpWidget(const SizedBox());
    expect(host.debugAnchorRegistryCount, 0);
    expect(debugControllerAnchorRegistryCount(controller), 0);
    // Mutation that fails this test: the host's `dispose` not removing its
    // registration from the controller.
  });
}
