import 'dart:math' as math;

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
  // - build the style of each node from every open tag, folding `_apply`
  //   over the open levels in `_InlineHtmlStyleStack.style` (the `<b>t`
  //   run);
  // - drop the `built == level.style` stop of `_rebuild`; each `</mark>`
  //   then builds every `<code>` after it again (the `<code><mark>` run);
  // - check each open level in `_firstChanging` in place of each kind
  //   (build the style of every level of the kind opened after `from`);
  //   each `</small>` then builds every `<b>` after it (the `<small>` run);
  // - skip no kind in `_firstChanging` for having no open level before
  //   `next` (drop the `_latestOpenBefore` check); each `</mark>` then
  //   builds the style of the `<b>` and `<code>` runs after it (the
  //   `<code><mark>` and `<small>` runs).
  final Map<String, String Function(int n)> texts =
      <String, String Function(int n)>{
        '<b>t runs': (int n) => 'x ${'<b>t ' * n}',
        '</i> after <b> runs': (int n) => 'x ${'<b>' * n}t${'</i>' * n}',
        '<b> and <i> runs closed by </b>': (int n) =>
            'x ${'<b>' * n}${'<i>' * n}t${'</b>t' * n}',
        '<b> runs before <i>yy</i>': (int n) => 'x ${'<b>' * n}<i>yy</i> z',
        '<small> and <b> runs closed by </small>': (int n) =>
            'x ${'<small>' * n}${'<b>' * n}t${'</small>t' * n}',
        '<code><mark> and <b> runs closed by </mark>': (int n) =>
            'x ${'<code><mark>' * n}${'<b>' * n}t${'</mark>t' * n}',
      };
  for (final MapEntry<String, String Function(int n)> text in texts.entries) {
    testWidgets('${text.key} are styled in linear steps', (
      WidgetTester tester,
    ) async {
      int? previous;
      // At most six steps per tag, so no step walks the open tags.
      for (final int n in <int>[1000, 2000, 4000]) {
        final String source = text.value(n);
        final int tags = '<'.allMatches(source).length;
        final int steps = await styleSteps(tester, source);
        if (previous == null) {
          expect(steps, greaterThan(0));
        } else {
          expect(steps, lessThanOrEqualTo(previous * 2.2));
        }
        expect(steps, lessThanOrEqualTo(6 * tags));
        previous = steps;
      }
    });
  }

  // Mutation: open no tag in `push` once 64 tags are open; the <i> after
  // 64 <b> then draws upright.
  testWidgets('a tag opened after many open tags is drawn in its style', (
    WidgetTester tester,
  ) async {
    for (final int n in <int>[63, 64, 65, 1000]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              'x ${'<b>' * n}<i>yy</i> z',
              options: const MarkdownOptions(),
            ),
          ),
        ),
      );
      final TextStyle plain = _styleOf(tester, 'x ')!;
      // Each open tag's style applied to the paragraph's, in order.
      TextStyle bold = plain;
      for (int i = 0; i < n; i++) {
        bold = bold.copyWith(fontWeight: FontWeight.w700);
      }
      expect(
        _styleOf(tester, 'yy'),
        bold.copyWith(fontStyle: FontStyle.italic),
      );
      expect(_styleOf(tester, ' z'), bold);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  // Mutation: keep the levels after a closed tag in the styles they were
  // built with (return from `pop` without `_rebuild`), so `it` stays bold.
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
    expect(_styleOf(tester, 'bi')?.fontWeight, FontWeight.w700);
    expect(_styleOf(tester, 'bi')?.fontStyle, FontStyle.italic);
    expect(_styleOf(tester, 'it')?.fontWeight, isNot(FontWeight.w700));
    expect(_styleOf(tester, 'it')?.fontStyle, FontStyle.italic);
  });

  // Each word of a run of style tags opened and closed in random order is
  // drawn in the style the same word takes after its open tags alone, each
  // opened in turn, which no closing tag rebuilds.
  //
  // Mutations, each red here: take the first kind that changes the style
  // in `_firstChanging` in place of the earliest level; skip a kind there
  // when its earliest open level (`open.first`) in place of its latest is
  // opened before `from`, or when its levels run past `next` without
  // asking `_latestOpenBefore` (the pinned run); give a level that comes
  // to keep a style in `_rebuild` the latest level of each kind in
  // `before` in place of the latest opened before it.
  testWidgets('runs of style tags draw each word as its open tags do', (
    WidgetTester tester,
  ) async {
    const List<String> tags = <String>[
      'u', 'ins', 's', 'del', 'b', 'strong', 'i', 'em', 'small', 'q', //
      'code', 'samp', 'var', 'mark',
    ];
    // The <mark> of the second and third themes sets what other tags set,
    // so closing one can make a tag after it change the style it left as it
    // was, and a tag before it no longer show.
    final List<MarkdownThemeData?> themes = <MarkdownThemeData?>[
      null,
      const MarkdownThemeData.light().copyWith(
        highlightStyle: const TextStyle(
          fontWeight: FontWeight.w700,
          fontStyle: FontStyle.italic,
          fontSize: 20,
          decoration: TextDecoration.lineThrough,
        ),
      ),
      const MarkdownThemeData.light().copyWith(
        highlightStyle: const TextStyle(
          fontWeight: FontWeight.w400,
          fontStyle: FontStyle.normal,
          decoration: TextDecoration.underline,
        ),
      ),
    ];
    // Tags and words (`w`) in order.
    final List<List<String>> runs = <List<String>>[
      // Under the <mark> of the second theme the first <b> keeps no style
      // and <small> keeps one; `</mark>` makes the first <b> keep one, and
      // the second <b>, after <small>, is closed after it.
      <String>['<mark>', '<b>', '<small>', '<b>', '</mark>', 'w', '</b>', 'w'],
    ];
    final math.Random random = math.Random(7);
    for (int round = 0; round < 120; round++) {
      final List<String> run = <String>[];
      for (int step = 0; step < 40; step++) {
        final String tag = tags[random.nextInt(tags.length)];
        // A word follows a tag, so no two words join into one text.
        final int roll = random.nextInt(
          run.isNotEmpty && run.last == 'w' ? 8 : 10,
        );
        run.add(
          roll < 5
              ? '<$tag>'
              : roll < 8
              ? '</$tag>'
              : 'w',
        );
      }
      runs.add(run);
    }
    const Map<String, String> kinds = <String, String>{
      'ins': 'u', 'del': 's', 'strong': 'b', 'em': 'i', //
    };
    for (int r = 0; r < runs.length; r++) {
      final StringBuffer text = StringBuffer('x ');
      final List<String> open = <String>[];
      final List<String> words = <String>[];
      final List<String> alone = <String>[];
      for (final String item in runs[r]) {
        text.write(item == 'w' ? 'w${r}k${words.length}z' : item);
        if (item == 'w') {
          words.add('${r}k${words.length}z');
          alone.add('x ${open.map((String k) => '<$k>').join()}v${words.last}');
        } else {
          final bool closing = item.startsWith('</');
          final String tag = item.substring(closing ? 2 : 1, item.length - 1);
          final String kind = kinds[tag] ?? tag;
          if (!closing) {
            open.add(kind);
          } else if (open.contains(kind)) {
            open.removeAt(open.lastIndexOf(kind));
          }
        }
      }
      for (final MarkdownThemeData? theme in themes) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$text\n\n${alone.join('\n\n')}\n',
                options: const MarkdownOptions(),
                theme: theme,
              ),
            ),
          ),
        );
        for (final String word in words) {
          final TextStyle? drawn = _styleOf(tester, 'w$word');
          expect(drawn, isNotNull, reason: word);
          expect(drawn, _styleOf(tester, 'v$word'), reason: '$word in $text');
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }
  });

  for (final String tag in <String>['cite', 'dfn']) {
    testWidgets('<$tag> runs are styled in linear steps', (
      WidgetTester tester,
    ) async {
      // Mutation: omit `<cite>` or `<dfn>` from `_InlineHtmlStyleTag` /
      // `_parseRawHtmlDirective`, or walk every open tag per node.
      int? previous;
      for (final int n in <int>[1000, 2000, 4000]) {
        final String source = 'x ${'<$tag>t ' * n}';
        final int tags = '<'.allMatches(source).length;
        final int steps = await styleSteps(tester, source);
        if (previous == null) {
          expect(steps, greaterThan(0));
        } else {
          expect(steps, lessThanOrEqualTo(previous * 2.2));
        }
        expect(steps, lessThanOrEqualTo(6 * tags));
        previous = steps;
      }
    });
  }
}

/// The style of the first drawn text span that holds [text].
TextStyle? _styleOf(WidgetTester tester, String text) {
  TextStyle? found;
  final List<InlineSpan?> roots = <InlineSpan?>[
    for (final RichText w in tester.widgetList<RichText>(find.byType(RichText)))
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
