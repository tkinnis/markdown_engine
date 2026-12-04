import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show Selectable;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_selection.dart';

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

/// A deterministic mixed document: paragraph, heading, two-paragraph alert,
/// 2x2 table, three-item list and fenced code, repeating.
String _mixedSource(int blocks) {
  final List<String> out = <String>[];
  for (int i = 0; i < blocks; i++) {
    switch (i % 6) {
      case 0:
        out.add('Para$i text');
      case 1:
        out.add('## Head$i');
      case 2:
        out.add('> [!NOTE]\n> AlertA$i\n>\n> AlertB$i');
      case 3:
        out.add('| T${i}a | T${i}b |\n|---|---|\n| T${i}c | T${i}d |');
      case 4:
        out.add('- Item${i}a\n- Item${i}b\n- Item${i}c');
      case 5:
        out.add('```dart\ncode$i();\n```');
    }
  }
  return out.join('\n\n');
}

const MarkdownEngine _engine = MarkdownEngine();

Future<String> _referenceCopy(WidgetTester tester, String source) async {
  final FocusNode focus = FocusNode();
  addTearDown(focus.dispose);
  final MarkdownDocument doc = _engine.parse(source);
  await tester.binding.setSurfaceSize(const Size(800, 12000));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SelectionArea(
          focusNode: focus,
          child: SingleChildScrollView(
            child: MarkdownView.document(document: doc, scrollable: false),
          ),
        ),
      ),
    ),
  );
  final Rect first = tester.getRect(find.textContaining('Para0'));
  final Rect last = tester.getRect(find.textContaining('code${_lastCode(source)}'));
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(first.topLeft + const Offset(1, 5));
  await tester.pump();
  await g.moveTo(last.bottomRight - const Offset(1, 5));
  await tester.pump();
  await g.up();
  await tester.pump();
  final String copied = await _copy(tester, focus);
  await tester.pumpWidget(const SizedBox.shrink());
  return copied;
}

String _lastCode(String source) {
  final Iterable<RegExpMatch> m = RegExp(r'code(\d+)\(\)').allMatches(source);
  return '${m.last.group(1)}()';
}

/// Drags from [from] to the bottom edge, scrolling [controller] in steps so
/// blocks between the two ends are mounted only while passing the viewport.
Future<void> _dragDown(
  WidgetTester tester,
  ScrollController controller,
  Offset from,
  Offset Function() finalPoint,
) async {
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(from);
  await tester.pump();
  await g.moveTo(const Offset(300, 200));
  await tester.pump();
  int i = 0;
  while (controller.offset < controller.position.maxScrollExtent) {
    controller.jumpTo(
      (controller.offset + 250).clamp(0.0, controller.position.maxScrollExtent),
    );
    await tester.pump();
    await g.moveTo(Offset(700.0 + (i++ % 2), 390));
    await tester.pump();
  }
  await g.moveTo(finalPoint());
  await tester.pump();
  await g.up();
  await tester.pump();
}

Future<void> _dragUp(
  WidgetTester tester,
  ScrollController controller,
  Offset from,
  Offset Function() finalPoint,
) async {
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(from);
  await tester.pump();
  await g.moveTo(const Offset(300, 200));
  await tester.pump();
  int i = 0;
  while (controller.offset > 0) {
    controller.jumpTo((controller.offset - 250).clamp(0.0, double.infinity));
    await tester.pump();
    await g.moveTo(Offset(100.0 + (i++ % 2), 10));
    await tester.pump();
  }
  await g.moveTo(finalPoint());
  await tester.pump();
  await g.up();
  await tester.pump();
}

Widget _sliverApp(
  MarkdownDocument doc,
  ScrollController controller,
  FocusNode focus,
) {
  return MaterialApp(
    home: Scaffold(
      body: SelectionArea(
        focusNode: focus,
        child: CustomScrollView(
          controller: controller,
          cacheExtent: 250,
          slivers: <Widget>[SliverMarkdownDocument(document: doc)],
        ),
      ),
    ),
  );
}

/// Counts the selectables handed to it, standing in for a scroll view or
/// document-level registrar.
final class _SpyDelegate extends StaticSelectionContainerDelegate {
  int adds = 0;

  @override
  void add(Selectable selectable) {
    adds += 1;
    super.add(selectable);
  }
}

String _sectionSource(int sections, {String item0 = 'Item 0', int items = 4}) {
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < sections; i++) {
    b
      ..writeln('# Heading $i\n')
      ..writeln('Paragraph $i text.\n')
      ..writeln('> [!NOTE]\n> Alert $i first\n>\n> Alert $i second\n')
      ..writeln('| A$i | B$i | C$i |\n|---|---|---|')
      ..writeln('| a$i | b$i | c$i |\n| d$i | e$i | f$i |\n');
    for (int k = 0; k < items; k++) {
      b.writeln('- ${k == 0 ? item0 : 'Item $k'}');
    }
    b.writeln('\n```dart\ncode$i();\n```\n');
  }
  return b.toString();
}

void main() {
  group('virtualised drag over unbuilt blocks', () {
    testWidgets('plain paragraphs: downward drag copies every block', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = <String>[
        for (int i = 0; i < 120; i++) 'Block $i text',
      ].join('\n\n');
      final MarkdownDocument doc = _engine.parse(source);
      final ScrollController sc = ScrollController();
      final FocusNode focus = FocusNode();
      addTearDown(sc.dispose);
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_sliverApp(doc, sc, focus));
      await _dragDown(
        tester,
        sc,
        tester.getTopLeft(find.text('Block 0 text')) + const Offset(1, 5),
        () =>
            tester.getBottomRight(find.text('Block 119 text')) -
            const Offset(1, 5),
      );
      final String copied = await _copy(tester, focus);
      expect(copied, <String>[
        for (int i = 0; i < 120; i++) 'Block $i text',
      ].join());
    });

    testWidgets('mixed blocks: downward and upward drags match the reference', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final String source = _mixedSource(120);
      final String reference = await _referenceCopy(tester, source);
      expect(reference, startsWith('Para0 text'));
      expect(reference, contains('T117d'));
      expect(reference, contains('AlertB116'));
      expect(reference, contains('code119'));
      final MarkdownDocument doc = _engine.parse(source);
      final ScrollController sc = ScrollController();
      final FocusNode focus = FocusNode();
      addTearDown(sc.dispose);
      addTearDown(focus.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_sliverApp(doc, sc, focus));
      expect(find.textContaining('code${_lastCode(source)}'), findsNothing);
      await _dragDown(
        tester,
        sc,
        tester.getTopLeft(find.textContaining('Para0')) + const Offset(1, 5),
        () =>
            tester.getBottomRight(
              find.textContaining('code${_lastCode(source)}'),
            ) -
            const Offset(1, 5),
      );
      expect(await _copy(tester, focus), reference);

      // From the bottom, with block 0 unbuilt, the upward drag yields the same text.
      await tester.tapAt(const Offset(799, 399));
      await tester.pump();
      sc.jumpTo(sc.position.maxScrollExtent);
      await tester.pump();
      expect(find.textContaining('Para0'), findsNothing);
      await _dragUp(
        tester,
        sc,
        tester.getBottomRight(find.textContaining('code${_lastCode(source)}')) -
            const Offset(1, 5),
        () => tester.getTopLeft(find.textContaining('Para0')) +
            const Offset(1, 5),
      );
      expect(await _copy(tester, focus), reference);
    });
  });

  group('per-block selection containers', () {
    testWidgets('a block registers one selectable with the enclosing registrar', (
      WidgetTester tester,
    ) async {
      const int sections = 30;
      final MarkdownDocument doc = _engine.parse(_sectionSource(sections));
      expect(doc.blocks.length, sections * 6);
      final _SpyDelegate spy = _SpyDelegate();
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              child: SingleChildScrollView(
                child: SelectionContainer(
                  delegate: spy,
                  child: MarkdownView.document(
                    document: doc,
                    scrollable: false,
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(spy.selectables.length, doc.blocks.length);
      // Alert, table and list blocks hold their leaves in their own container.
      final Iterable<MarkdownBlockSelectionHost> hosts = tester
          .widgetList<MarkdownBlockSelectionHost>(
            find.byType(MarkdownBlockSelectionHost),
          );
      expect(hosts.length, sections * 3);
      for (final MarkdownBlockSelectionHost host in hosts) {
        expect(host.delegate.selectables.length, greaterThan(1));
      }
    });
  });
}
