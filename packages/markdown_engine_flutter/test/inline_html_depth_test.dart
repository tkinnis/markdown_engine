import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show debugInlineHtmlStyleSteps, debugResetInlineHtmlStyleSteps;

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

  Future<int> styleSteps(WidgetTester tester, String source) async {
    debugResetInlineHtmlStyleSteps();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownView(source, options: const MarkdownOptions()),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final int steps = debugInlineHtmlStyleSteps;
    await tester.pumpWidget(const SizedBox.shrink());
    return steps;
  }

  // Mutations, each red on the texts named:
  // - build the style of each node from every open tag, as
  //   `_InlineHtmlStyleStack.style` folding `_apply` over `_tags` (the
  //   `<b>t` run);
  // - search the stack for a closing tag with no open tag of its kind, in
  //   place of the `_openByTag` check (the `</i>` run);
  // - open tags past `defaultMaxHtmlInlineDepth` (drop the length check of
  //   `push`); each `</b>` then builds every `<i>` above it again (the
  //   `<b>` and `<i>` runs).
  final Map<String, String Function(int n)> texts =
      <String, String Function(int n)>{
        '<b>t runs': (int n) => 'x ${'<b>t ' * n}',
        '</i> after <b> runs': (int n) => 'x ${'<b>' * n}t${'</i>' * n}',
        '<b> and <i> runs closed by </b>': (int n) =>
            'x ${'<b>' * n}${'<i>' * n}t${'</b>t' * n}',
      };
  for (final MapEntry<String, String Function(int n)> text in texts.entries) {
    testWidgets('${text.key} are styled in linear steps', (
      WidgetTester tester,
    ) async {
      int? previous;
      // At most four steps per repetition, so no step walks the open tags.
      for (final int n in <int>[1000, 2000, 4000]) {
        final int steps = await styleSteps(tester, text.value(n));
        if (previous == null) {
          expect(steps, greaterThan(0));
        } else {
          expect(steps, lessThanOrEqualTo(previous * 2.2));
        }
        expect(steps, lessThanOrEqualTo(4 * n));
        previous = steps;
      }
    });
  }

  // Mutation: keep the levels above a closed tag in the styles they were
  // built with (`_styles.removeAt(i)` in place of the rebuild loop of
  // `_InlineHtmlStyleStack.pop`), so `it` stays bold.
  testWidgets('a tag closed below the top leaves the tags above it', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MarkdownView(
            'x <b><i>bi</b>it</i> end',
            options: MarkdownOptions(),
          ),
        ),
      ),
    );
    TextStyle? styleOf(String text) {
      TextStyle? found;
      final List<InlineSpan?> roots = <InlineSpan?>[
        for (final RichText w in tester.widgetList<RichText>(
          find.byType(RichText),
        ))
          w.text,
        for (final Widget w in tester.widgetList(
          find.byWidgetPredicate((Widget w) => w is Text),
        ))
          (w as Text).textSpan,
      ];
      for (final InlineSpan? root in roots) {
        root?.visitChildren((InlineSpan span) {
          if (span is TextSpan && (span.text ?? '').contains(text)) {
            found = span.style;
          }
          return found == null;
        });
      }
      return found;
    }

    expect(styleOf('bi')?.fontWeight, FontWeight.w700);
    expect(styleOf('bi')?.fontStyle, FontStyle.italic);
    expect(styleOf('it')?.fontWeight, isNot(FontWeight.w700));
    expect(styleOf('it')?.fontStyle, FontStyle.italic);
  });
}
