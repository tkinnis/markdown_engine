import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/raw_inline_directive.dart'
    show maxInlineHtmlWidgetDepth;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, RenderMarkdownParagraph, debugParagraphTables;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineControlKind, InlineControlScope, InlineRunControl;
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show debugInlineHtmlStyleSteps, debugResetInlineHtmlStyleSteps;
import 'package:markdown_engine_flutter/src/shifted_runs.dart' show ShiftedRun;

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
      // inside it, then 20,000 more keys past the bound, which are not drawn
      // and whose tags are not drawn as text.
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
      expect(expected, contains(' x '));
      expect(expected, isNot(contains('<kbd')));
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
      // `parseRawInlineDirective`, or walk every open tag per node.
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

  // Mutation: compare the depth with a literal 3 in any one of the five
  // view callers, or with 33 at a raw tag's; that kind then records no
  // abbreviation title or shift below the bound, or one at it.
  group('inline scripts and abbreviations stop at the depth bound', () {
    // The white space on both sides of each tag that draws nothing is drawn
    // once.
    const List<String> drawnInLine = <String>['a 1 b'];

    /// The number of abbreviation titles the nest [view] draws that start
    /// after `a `: only the innermost abbreviation, holding ` 1 `, records
    /// one there, and only below the depth bound.
    Future<int> innerTitles(WidgetTester tester, Widget view) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: view)));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(<String>[
        for (final String text in _drawnParagraphs(tester))
          if (text.contains('1')) text,
      ], drawnInLine);
      final List<InlineRunControl> titled = <InlineRunControl>[
        for (final InlineControlScope scope
            in tester.widgetList<InlineControlScope>(
              find.byType(InlineControlScope, skipOffstage: false),
            ))
          for (final InlineRunControl control in scope.tables.controls)
            if (control.kind == InlineControlKind.abbr) control,
      ];
      expect(titled, hasLength(maxInlineHtmlWidgetDepth));
      await tester.pumpWidget(const SizedBox.shrink());
      return titled.where((InlineRunControl c) => c.start > 0).length;
    }

    Future<({int aLevels, int oneLevels, int runCount})> scriptShiftLevels(
      WidgetTester tester,
      Widget view,
    ) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: view)));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final List<String> paragraphs = <String>[
        for (final String text in _drawnParagraphs(tester))
          if (text.contains('1')) text,
      ];
      expect(paragraphs, drawnInLine);
      final RenderMarkdownParagraph leaf = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf, skipOffstage: false),
          );
      final List<ShiftedRun> runs = debugParagraphTables(leaf)!.shiftedRuns;
      int levelsAt(int offset) {
        final ShiftedRun run = runs.singleWhere(
          (ShiftedRun r) => r.start <= offset && offset < r.end,
        );
        return 1 + (run.extraTerms?.length ?? 0);
      }

      final int aLevels = levelsAt(0);
      final int oneLevels = levelsAt(2);
      final int runCount = runs.length;
      await tester.pumpWidget(const SizedBox.shrink());
      return (aLevels: aLevels, oneLevels: oneLevels, runCount: runCount);
    }

    for (final MapEntry<String, String Function(int outer)> kind
        in _rawAbbrNests.entries) {
      testWidgets(kind.key, (WidgetTester tester) async {
        Future<int> holding1(int outer) => innerTitles(
          tester,
          MarkdownView(kind.value(outer), options: const MarkdownOptions()),
        );
        expect(await holding1(maxInlineHtmlWidgetDepth - 1), 1);
        expect(await holding1(maxInlineHtmlWidgetDepth), 0);
      });
    }
    for (final MapEntry<
          String,
          MarkdownInlineNode Function(List<MarkdownInlineNode>)
        >
        kind
        in _parsedAbbrNests.entries) {
      testWidgets(kind.key, (WidgetTester tester) async {
        Future<int> holding1(int outer) => innerTitles(
          tester,
          MarkdownView.document(document: _parsedNest(kind.value, outer)),
        );
        expect(await holding1(maxInlineHtmlWidgetDepth - 1), 1);
        expect(await holding1(maxInlineHtmlWidgetDepth), 0);
      });
    }
    for (final MapEntry<String, String Function(int outer)> kind
        in _rawScriptNests.entries) {
      testWidgets(kind.key, (WidgetTester tester) async {
        final below = await scriptShiftLevels(
          tester,
          MarkdownView(
            kind.value(maxInlineHtmlWidgetDepth - 1),
            options: const MarkdownOptions(),
          ),
        );
        expect(below.aLevels, maxInlineHtmlWidgetDepth - 1);
        expect(below.oneLevels, maxInlineHtmlWidgetDepth);
        expect(below.runCount, 3);

        final atBound = await scriptShiftLevels(
          tester,
          MarkdownView(
            kind.value(maxInlineHtmlWidgetDepth),
            options: const MarkdownOptions(),
          ),
        );
        expect(atBound.aLevels, maxInlineHtmlWidgetDepth);
        expect(atBound.oneLevels, maxInlineHtmlWidgetDepth);
        expect(atBound.runCount, 1);
      });
    }
    for (final MapEntry<
          String,
          MarkdownInlineNode Function(List<MarkdownInlineNode>)
        >
        kind
        in _parsedScriptNests.entries) {
      testWidgets(kind.key, (WidgetTester tester) async {
        final below = await scriptShiftLevels(
          tester,
          MarkdownView.document(
            document: _parsedNest(kind.value, maxInlineHtmlWidgetDepth - 1),
          ),
        );
        expect(below.aLevels, maxInlineHtmlWidgetDepth - 1);
        expect(below.oneLevels, maxInlineHtmlWidgetDepth);
        expect(below.runCount, 3);

        final atBound = await scriptShiftLevels(
          tester,
          MarkdownView.document(
            document: _parsedNest(kind.value, maxInlineHtmlWidgetDepth),
          ),
        );
        expect(atBound.aLevels, maxInlineHtmlWidgetDepth);
        expect(atBound.oneLevels, maxInlineHtmlWidgetDepth);
        expect(atBound.runCount, 1);
      });
    }
  });
}

/// For each raw abbreviation tag: `outer` nested tags of it around `a `, one
/// more holding ` 1 `, and ` b`, so the innermost one is at depth `outer`.
final Map<String, String Function(int outer)> _rawAbbrNests =
    <String, String Function(int outer)>{
      'raw titled <abbr>': (int outer) =>
          '${'<abbr title="t">' * outer}a <abbr title="t"> 1 </abbr> b'
          '${'</abbr>' * outer}',
    };

/// For each raw script tag: `outer` nested tags around `a `, one more holding
/// ` 1 `, and ` b`, so the innermost one is at depth `outer`.
final Map<String, String Function(int outer)> _rawScriptNests =
    <String, String Function(int outer)>{
      'raw <sub>': (int outer) =>
          '${'<sub>' * outer}a <sub> 1 </sub> b${'</sub>' * outer}',
      'raw <sup>': (int outer) =>
          '${'<sup>' * outer}a <sup> 1 </sup> b${'</sup>' * outer}',
    };

/// For each parsed abbreviation node, the node around `children`.
final Map<String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>
_parsedAbbrNests =
    <String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>{
      'parsed abbreviation': (List<MarkdownInlineNode> children) =>
          AbbrInlineNode(title: 't', children: children),
    };

/// For each parsed script node, the node around `children`.
final Map<String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>
_parsedScriptNests =
    <String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>{
      'parsed subscript': (List<MarkdownInlineNode> children) =>
          SubscriptNode(children: children),
      'parsed superscript': (List<MarkdownInlineNode> children) =>
          SuperscriptNode(children: children),
    };

/// A document of one paragraph that nests the parsed node [wrap] as
/// [_rawAbbrNests] nests a raw tag: [outer] nodes around `a `, one more
/// holding ` 1 ` between a raw `<span>` and `</span>`, which draw nothing,
/// and ` b`. It is built without parsing, so that the innermost node holds
/// white space and raw tags at the ends of its content as a raw pair does.
MarkdownDocument _parsedNest(
  MarkdownInlineNode Function(List<MarkdownInlineNode>) wrap,
  int outer,
) {
  List<MarkdownInlineNode> children = <MarkdownInlineNode>[
    const TextNode('a '),
    wrap(const <MarkdownInlineNode>[
      RawHtmlInlineNode('<span>'),
      TextNode(' 1 '),
      RawHtmlInlineNode('</span>'),
    ]),
    const TextNode(' b'),
  ];
  for (int i = 0; i < outer; i++) {
    children = <MarkdownInlineNode>[wrap(children)];
  }
  return MarkdownDocument(
    source: '',
    blocks: <MarkdownBlockNode>[
      ParagraphNode(blockId: 'p', children: children),
    ],
  );
}

/// The text of each drawn paragraph, a widget's own paragraph included, in
/// which an inline widget is U+FFFC.
List<String> _drawnParagraphs(WidgetTester tester) => <String>[
  for (final RenderObject ro
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
    if (ro is RenderMarkdownParagraph)
      ro.paintedText.toPlainText(includeSemanticsLabels: false)
    else if (ro is RenderParagraph)
      ro.text.toPlainText(includeSemanticsLabels: false),
];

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
