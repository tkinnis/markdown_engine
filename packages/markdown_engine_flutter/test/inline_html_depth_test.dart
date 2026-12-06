import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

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

Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

void main() {
  // Mutation: drop the maxHtmlInlineDepth check in the engine's inline HTML
  // pairing; the 20,000 keys then nest 20,000 deep, and building their spans
  // overflows the stack at about 1,100 levels.
  testWidgets(
    'the deepest inline nesting the budgets allow is drawn and copied',
    (WidgetTester tester) async {
      _mockClipboard();
      // Markdown emphasis to maxNestingDepth, keys to maxHtmlInlineDepth
      // inside it, then 20,000 more keys that are kept as text.
      final String source =
          '${'*a <kbd a=1>' * 70}${'<kbd a=1>' * 20000}x${'</kbd> a*' * 70}';
      const MarkdownOptions options = MarkdownOptions.githubComment();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              source,
              options: options,
              focusNode: focus,
              renderOptions: const MarkdownRenderOptions(
                copyTextStyle: MarkdownTextStyle.rendered,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final String expected = const MarkdownEngine()
          .parse(source, options: options)
          .toPlainText(style: MarkdownTextStyle.rendered);
      expect(expected, contains('<kbd a=1>x'));
      expect(await _selectAllCopy(tester, focus), expected);
      expect(tester.takeException(), isNull);
    },
  );
}
