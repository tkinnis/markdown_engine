import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_selection.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf;

const Color _match = Color(0xFF00AA00);
const Color _current = Color(0xFFAA0000);

String _corpus(String name) =>
    File('../../corpus/github/inputs/$name.md').readAsStringSync();

String? _copied;

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          final Map<Object?, Object?> args =
              call.arguments as Map<Object?, Object?>;
          _copied = args['text'] as String?;
        }
        return null;
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
}

Future<String> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

Future<void> _pump(
  WidgetTester tester,
  String source, {
  MarkdownController? controller,
  FocusNode? focusNode,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => MarkdownView(
            source,
            controller: controller,
            focusNode: focusNode,
            theme: MarkdownThemeData.fromTheme(
              context,
            ).copyWith(findMatchColor: _match, currentFindMatchColor: _current),
          ),
        ),
      ),
    ),
  );
  for (int i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

List<MarkdownTextLeaf> _leaves(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<MarkdownTextLeaf>()
        .toList();

/// The one mounted text leaf whose content text is [text].
MarkdownTextLeaf _leafOf(WidgetTester tester, String text) =>
    _leaves(tester).singleWhere((MarkdownTextLeaf l) => l.leafText == text);

/// The global rectangle of [start]..[end] in [leaf].
Rect _globalRect(MarkdownTextLeaf leaf, int start, int end) {
  final Rect local = leaf.textRangeRect(start, end)!;
  return MatrixUtils.transformRect(leaf.leafBox.getTransformTo(null), local);
}

/// The global rectangle of the horizontal flex that holds [leaf].
Rect _headerRowOf(MarkdownTextLeaf leaf) {
  RenderObject? node = leaf.leafBox.parent;
  while (node != null &&
      !(node is RenderFlex && node.direction == Axis.horizontal)) {
    node = node.parent;
  }
  final RenderFlex row = node! as RenderFlex;
  return MatrixUtils.transformRect(
    row.getTransformTo(null),
    Offset.zero & row.size,
  );
}

Future<MarkdownRevealResult> _reveal(
  WidgetTester tester,
  Future<MarkdownRevealResult> future,
) async {
  MarkdownRevealResult? result;
  unawaited(future.then((MarkdownRevealResult r) => result = r));
  for (int i = 0; i < 60 && result == null; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(result, isNotNull, reason: 'the reveal did not finish');
  return result!;
}

void main() {
  group("an alert's title", () {
    testWidgets('is found, painted and shown by reveal on the drawn title', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: build the title leaf with
      // `findable: false` (no highlight on the title; reveal reaches only the
      // block).
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        _corpus('copy-alert-title-and-list-markers'),
        controller: controller,
      );
      final List<MarkdownTextMatch> found = controller.find('Tip');
      expect(found, hasLength(1));
      expect(found.single.start, 0);
      controller.setHighlights(found);
      await tester.pump();
      final MarkdownTextLeaf title = _leafOf(tester, 'Tip');
      expect(title.debugFindFillAt(0), isNotNull);
      expect(<Color?>[_match, _current], contains(title.debugFindFillAt(0)));
      final Rect drawn = _globalRect(title, 0, 3);
      final Rect header = _headerRowOf(title);
      expect(header.contains(drawn.topLeft), isTrue);
      expect(header.contains(drawn.bottomRight - const Offset(1, 1)), isTrue);
      expect(
        await _reveal(
          tester,
          controller.revealMatch(found.single, duration: Duration.zero),
        ),
        MarkdownRevealResult.matchShown,
      );
    });

    testWidgets('equal to the body text paints in each leaf', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: build the title leaf with
      // `findable: false` (only the body's leaf is painted).
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(tester, '> [!NOTE]\n> Note\n', controller: controller);
      final List<MarkdownTextMatch> found = controller.find('Note');
      expect(found, hasLength(2));
      controller.setHighlights(found);
      await tester.pump();
      final List<MarkdownTextLeaf> painted = _leaves(tester)
          .where((MarkdownTextLeaf l) => l.hasHighlight)
          .toList();
      expect(painted, hasLength(2));
      for (final MarkdownTextLeaf leaf in painted) {
        expect(leaf.leafText, 'Note');
        expect(leaf.debugFindFillAt(0), isNotNull);
      }
    });

    testWidgets('is selected by a drag into the body', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: build the title leaf with no selection
      // registrar, as an unselectable title (the copy holds only the body).
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pump(
        tester,
        _corpus('copy-alert-title-and-list-markers'),
        focusNode: focus,
      );
      final MarkdownTextLeaf title = _leafOf(tester, 'Tip');
      final MarkdownTextLeaf body = _leafOf(tester, 'Useful alert advice.');
      final Rect from = _globalRect(title, 0, 1);
      final Rect to = _globalRect(body, 7, 12);
      final TestGesture g = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await g.down(from.centerLeft + const Offset(1, 0));
      await tester.pump();
      await g.moveTo(to.centerRight);
      await tester.pump();
      await g.up();
      await tester.pump();
      final String copied = await _copy(tester, focus);
      expect(copied, startsWith('Tip'));
      expect(copied, contains('Useful alert'));
      expect(copied, isNot(contains('advice')));
    });

    testWidgets('is read once, in the label that names the alert', (
      WidgetTester tester,
    ) async {
      // Mutation that fails this test: move the title leaf out of
      // `ExcludeSemantics` (the title is read twice).
      final SemanticsHandle semantics = tester.ensureSemantics();
      await _pump(tester, _corpus('copy-alert-title-and-list-markers'));
      final SemanticsNode alert = tester.getSemantics(
        find.bySemanticsLabel(RegExp('^Tip alert')),
      );
      final StringBuffer read = StringBuffer();
      void collect(SemanticsNode node) {
        read
          ..write(node.label)
          ..write('\n');
        node.visitChildren((SemanticsNode child) {
          collect(child);
          return true;
        });
      }

      collect(alert);
      final String text = read.toString();
      expect(alert.label, startsWith('Tip alert'));
      expect(text, contains('Useful alert advice.'));
      expect(RegExp('Tip').allMatches(text), hasLength(1));
      final Iterable<RenderParagraph> badge =
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderParagraph>()
              .where((RenderParagraph p) => p.text.toPlainText() == '✦');
      expect(badge, hasLength(1));
      expect(badge.single.registrar, isNull);
      semantics.dispose();
    });

    testWidgets('gives a titled alert with a body its own selection '
        'container', (WidgetTester tester) async {
      // Mutation that fails this test: leave the alert arm of
      // `blockNeedsOwnSelectionContainer` counting only the body (the
      // one-paragraph alert registers two selectables with the enclosing
      // registrar).
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pump(tester, '> [!NOTE]\n> one\n', focusNode: focus);
      final List<MarkdownBlockSelectionHost> hosts = tester
          .widgetList<MarkdownBlockSelectionHost>(
            find.byType(MarkdownBlockSelectionHost),
          )
          .toList();
      expect(hosts, hasLength(1));
      expect(hosts.single.delegate.selectables, hasLength(2));

      await _pump(tester, '> [!NOTE]\n', focusNode: focus);
      final MarkdownDocument titleOnly = const MarkdownEngine().parse(
        '> [!NOTE]\n',
      );
      expect(titleOnly.blocks.single, isA<AlertNode>());
      expect((titleOnly.blocks.single as AlertNode).children, isEmpty);
      expect(find.byType(MarkdownBlockSelectionHost), findsNothing);
      expect(_leafOf(tester, 'Note').leafText, 'Note');
    });
  });
}
