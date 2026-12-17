import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownParagraphLeaf,
        RenderMarkdownParagraph,
        debugRtlPlaceholderProbeCount,
        markdownTextLayoutOf;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show alignLeavesToRenderedText;

const Color _matchColor = Color(0xFF00AA00);
const Color _currentColor = Color(0xFFAA0000);

String _readCorpus(String relPath) =>
    File('../../corpus/$relPath').readAsStringSync();

String _extractHtmlTagSetCase(String name) {
  final String content = _readCorpus('extensions/html_tag_sets.md');
  final String marker = '<!-- $name -->';
  final int start = content.indexOf(marker);
  if (start < 0) {
    throw StateError('Missing case $name in html_tag_sets.md');
  }
  final int bodyStart = content.indexOf('\n', start) + 1;
  final int next = content.indexOf('<!-- ', bodyStart);
  final String slice = next < 0
      ? content.substring(bodyStart)
      : content.substring(bodyStart, next);
  return slice.trim();
}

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

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

TextStyle? _effectiveStyleOfSpan(
  InlineSpan span,
  String target,
  TextStyle inherited,
) {
  if (span is! TextSpan) {
    return null;
  }
  final TextStyle effective = span.style == null
      ? inherited
      : inherited.merge(span.style);
  final String? text = span.text;
  if (text != null && text.contains(target)) {
    return effective;
  }
  final List<InlineSpan>? children = span.children;
  if (children != null) {
    for (final InlineSpan child in children) {
      final TextStyle? found = _effectiveStyleOfSpan(child, target, effective);
      if (found != null) {
        return found;
      }
    }
  }
  return null;
}

Set<RenderObject> _uniqueRenderObjects(WidgetTester tester) =>
    Set<RenderObject>.identity()..addAll(tester.allRenderObjects);

TextStyle? _effectiveStyleOf(WidgetTester tester, String target) {
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    final InlineSpan? root = switch (ro) {
      RenderMarkdownParagraph() => ro.paintedText,
      RenderParagraph() => ro.text,
      _ => null,
    };
    if (root == null) {
      continue;
    }
    final TextStyle? found = _effectiveStyleOfSpan(
      root,
      target,
      const TextStyle(),
    );
    if (found != null) {
      return found;
    }
  }
  return null;
}

RenderParagraph _findParagraphContaining(WidgetTester tester, String target) {
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro is RenderParagraph &&
        ro.text.toPlainText(includeSemanticsLabels: false).contains(target)) {
      return ro;
    }
  }
  throw StateError('No RenderParagraph containing "$target" found');
}

List<String> _leafTexts(WidgetTester tester) {
  final List<String> out = <String>[];
  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro is RenderMarkdownParagraph) {
      out.add(ro.paintedText.toPlainText(includeSemanticsLabels: false));
    } else if (ro is RenderParagraph) {
      out.add(ro.text.toPlainText(includeSemanticsLabels: false));
    }
  }
  return out;
}

Map<Color, List<String>> _paintedHighlights(WidgetTester tester) {
  final Map<Color, List<String>> out = <Color, List<String>>{};
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      final Color? c = span.style?.backgroundColor;
      if ((c == _matchColor || c == _currentColor) && span.text != null) {
        out.putIfAbsent(c!, () => <String>[]).add(span.text!);
      }
      span.children?.forEach(visit);
    }
  }

  for (final RenderObject ro in _uniqueRenderObjects(tester)) {
    if (ro is RenderMarkdownParagraph) {
      visit(ro.paintedText);
    } else if (ro is RenderParagraph) {
      visit(ro.text);
    }
  }
  return out;
}

int _countBorderedContainers(WidgetTester tester) {
  return tester
      .widgetList<Container>(
        find.byWidgetPredicate(
          (Widget w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).border != null,
        ),
      )
      .length;
}

/// The node's rect in logical pixels of the view: every transform up the
/// semantics tree is applied, which lands in physical pixels, so the result
/// is divided by the view's device pixel ratio.
Rect _semanticsLogicalRect(WidgetTester tester, SemanticsNode node) {
  Rect rect = node.rect;
  SemanticsNode? current = node;
  while (current != null) {
    final Matrix4? transform = current.transform;
    if (transform != null) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
    current = current.parent;
  }
  final double dpr = tester.view.devicePixelRatio;
  return Rect.fromLTRB(
    rect.left / dpr,
    rect.top / dpr,
    rect.right / dpr,
    rect.bottom / dpr,
  );
}

/// One item of a paragraph as a browser recording drew it: the text (null
/// for the paragraph's one keycap), which occurrence of that text, and the
/// recorded left and right edge in px.
typedef _RecordedItem = (
  String? text,
  int occurrence,
  double left,
  double right,
);

/// The global rect spanning every box of the [occurrence]th [text] in
/// [plain], the layout text of [rp].
Rect _textRect(RenderParagraph rp, String plain, String text, int occurrence) {
  int start = -1;
  for (int i = 0; i <= occurrence; i++) {
    start = plain.indexOf(text, start + 1);
  }
  expect(start, isNonNegative, reason: 'occurrence $occurrence of $text');
  final List<TextBox> boxes = rp.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: start + text.length),
  );
  expect(boxes, isNotEmpty, reason: text);
  Rect rect = boxes.first.toRect();
  for (final TextBox box in boxes.skip(1)) {
    rect = rect.expandToInclude(box.toRect());
  }
  return rect.shift(rp.localToGlobal(Offset.zero));
}

/// Pumps [source] in a left-to-right view with [options] and checks the
/// paragraph holding the first named item of [items] against a browser
/// recording: U+200F flanks a placeholder in its layout text exactly when
/// [flanked], U+200E flanks one when [ltrFlanked] and no U+200E is written
/// otherwise, and the items follow each other from left to right as the
/// recording orders them. A null name stands for the widget whose text is
/// [atom], and a name in [widgetTexts] for the widget with that text.
Future<void> _expectRecordedParagraph(
  WidgetTester tester, {
  required String source,
  required bool flanked,
  required List<_RecordedItem> items,
  bool ltrFlanked = false,
  String? atom,
  Set<String> widgetTexts = const <String>{},
  MarkdownOptions options = const MarkdownOptions.github(),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView(source, options: options, selectable: false),
      ),
    ),
  );
  await tester.pump();

  final String needle = items
      .firstWhere(
        (_RecordedItem item) =>
            item.$1 != null && !widgetTexts.contains(item.$1),
      )
      .$1!;
  final RenderParagraph rp = _findParagraphContaining(tester, needle);
  final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
  expect(
    plain.contains('\u200F\uFFFC\u200F'),
    flanked,
    reason: '$source: U+200F flanks in the layout text',
  );
  if (ltrFlanked) {
    expect(
      plain,
      contains('\u200E\uFFFC\u200E'),
      reason: '$source: U+200E flanks in the layout text',
    );
  } else {
    expect(plain, isNot(contains('\u200E')), reason: source);
  }

  final List<_RecordedItem> recorded = List<_RecordedItem>.of(items)
    ..sort((_RecordedItem a, _RecordedItem b) => a.$3.compareTo(b.$3));
  final List<Rect> measured = <Rect>[
    for (final _RecordedItem item in recorded)
      if (item.$1 == null)
        tester.getRect(find.text(atom!))
      else if (widgetTexts.contains(item.$1))
        tester.getRect(find.text(item.$1!))
      else
        _textRect(rp, plain, item.$1!, item.$2),
  ];
  for (int i = 1; i < measured.length; i++) {
    expect(
      measured[i - 1].right,
      lessThanOrEqualTo(measured[i].left + 1.0),
      reason:
          '$source: ${recorded[i - 1].$1 ?? atom} is left of '
          '${recorded[i].$1 ?? atom} in the recording',
    );
  }
}

void main() {
  group('nested <kbd> cap and non-compounding font size', () {
    // Mutations:
    // (a) multiply `baseSize * chrome.kbdFontScale` when `kbdDepth > 0`
    //     -> fails `fontSize >= 15.0 * 0.82 - 0.01`;
    // (b) emit a `WidgetSpan` + bordered `Container` when `kbdDepth >= 2`
    //     -> overflows/crushes inner width at 420 px.
    for (final double viewportWidth in <double>[900.0, 420.0]) {
      testWidgets(
        'renders inline_html_nesting.md legibly within $viewportWidth px',
        (WidgetTester tester) async {
          const MarkdownThemeData theme = MarkdownThemeData.light(
            fontSize: 15.0,
          );
          final double expectedMinFontSize =
              theme.fontSize * theme.chromeMetrics.kbdFontScale - 0.01;
          final String fixture = _readCorpus('security/inline_html_nesting.md');

          await tester.binding.setSurfaceSize(Size(viewportWidth, 2400.0));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: viewportWidth,
                  child: SingleChildScrollView(
                    child: MarkdownView(
                      fixture,
                      options: const MarkdownOptions.githubComment(),
                      theme: theme,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          for (final (String paragraphNeedle, String spanNeedle)
              in const <(String, String)>[('key', 'key'), ('deep', 'deep')]) {
            final RenderParagraph rp = _findParagraphContaining(
              tester,
              paragraphNeedle,
            );
            final TextStyle? style = _effectiveStyleOfSpan(
              rp.text,
              spanNeedle,
              const TextStyle(),
            );
            expect(
              style,
              isNotNull,
              reason: 'missing style for $spanNeedle in $paragraphNeedle',
            );
            expect(
              style!.fontSize,
              greaterThanOrEqualTo(expectedMinFontSize),
              reason: '$spanNeedle shrank at $viewportWidth px',
            );
            final Rect rect = rp.localToGlobal(Offset.zero) & rp.size;
            expect(rect.left, greaterThanOrEqualTo(0.0), reason: spanNeedle);
            expect(
              rect.right,
              lessThanOrEqualTo(viewportWidth + 0.01),
              reason: spanNeedle,
            );
            expect(rect.width, greaterThan(0.0), reason: spanNeedle);
            expect(rect.height, greaterThan(0.0), reason: spanNeedle);
          }
          // Past maxHtmlInlineDepth an element is not drawn and its tags
          // are not drawn as text.
          for (final RenderObject ro in _uniqueRenderObjects(tester)) {
            if (ro is RenderParagraph) {
              expect(
                ro.text.toPlainText(includeSemanticsLabels: false),
                isNot(contains('<kbd')),
              );
            }
          }
        },
      );
    }

    // Mutations:
    // (a) cap visual keycap boxes at 1 instead of 2 -> fails 2-level combo
    //     `<kbd><kbd>Ctrl</kbd>+<kbd>C</kbd></kbd>` container count;
    // (b) leave visual keycap boxes uncapped -> 3-level nesting mounts 3
    //     bordered containers instead of 2.
    testWidgets(
      '[difference: kbd-box-cap] preserves two-level keycap combos and caps deeper nesting at two boxes',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light(fontSize: 15.0);
        final double expectedFontSize =
            theme.fontSize * theme.chromeMetrics.kbdFontScale;

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<kbd><kbd>Ctrl</kbd>+<kbd>C</kbd></kbd>',
                options: MarkdownOptions.github(),
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(_countBorderedContainers(tester), 3);
        expect(
          _effectiveStyleOf(tester, 'Ctrl')?.fontSize,
          closeTo(expectedFontSize, 0.01),
        );
        expect(
          _effectiveStyleOf(tester, 'C')?.fontSize,
          closeTo(expectedFontSize, 0.01),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<kbd><kbd><kbd>X</kbd></kbd></kbd>',
                options: MarkdownOptions.github(),
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(_countBorderedContainers(tester), 2);
        expect(
          _effectiveStyleOf(tester, 'X')?.fontSize,
          closeTo(expectedFontSize, 0.01),
        );

        // Mutation: gate `<kbd>` box cap or single-level font scale on
        // `resolveHtml: true` -> HTML-block nested `<kbd>` under default
        // `const MarkdownOptions()` fails container count or font size.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<div><kbd><kbd>Ctrl</kbd>+<kbd>C</kbd></kbd></div>',
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(_countBorderedContainers(tester), 3);
        expect(
          _effectiveStyleOf(tester, 'Ctrl')?.fontSize,
          closeTo(expectedFontSize, 0.01),
        );
        expect(
          _effectiveStyleOf(tester, 'C')?.fontSize,
          closeTo(expectedFontSize, 0.01),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<div><kbd><kbd><kbd>X</kbd></kbd></kbd></div>',
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(_countBorderedContainers(tester), 2);
        expect(
          _effectiveStyleOf(tester, 'X')?.fontSize,
          closeTo(expectedFontSize, 0.01),
        );
      },
    );
  });

  group('opposing-run WidgetSpan bidi flanking', () {
    // Mutation: omit `\u200F` flanking on opposing RTL runs in LTR paragraphs
    // -> `[1]` jumps to the visual right of `نص`.
    testWidgets(
      'rtl-footnote-backlink-gap keeps [1] left of preceding Arabic word, highlights period, and copies cleanly',
      (WidgetTester tester) async {
        _mockClipboard();
        final String fixture = _readCorpus(
          'github/inputs/rtl-footnote-backlink-gap.md',
        );
        final MarkdownController controller = MarkdownController();
        final FocusNode focus = FocusNode();
        addTearDown(() {
          controller.dispose();
          focus.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                controller: controller,
                focusNode: focus,
                theme: const MarkdownThemeData.light().copyWith(
                  findMatchColor: _matchColor,
                  currentFindMatchColor: _currentColor,
                ),
                renderOptions: const MarkdownRenderOptions(
                  copyTextStyle: MarkdownTextStyle.rendered,
                ),
              ),
            ),
          ),
        );
        await _settle(tester);

        final RenderParagraph rp = _findParagraphContaining(
          tester,
          'نص عربي مع مرجع',
        );
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int wordStart = plain.indexOf('مرجع');
        final TextBox wordBox = rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: wordStart,
                extentOffset: wordStart + 'مرجع'.length,
              ),
            )
            .first;
        final double wordLeftGlobal = rp
            .localToGlobal(Offset(wordBox.left, 0.0))
            .dx;
        final Rect badgeRect = _textRect(rp, plain, '[1]', 0);
        expect(badgeRect.right, lessThanOrEqualTo(wordLeftGlobal + 2.0));

        final List<MarkdownTextMatch> dots = controller.find('.');
        expect(dots, isNotEmpty);
        controller.setHighlights(<MarkdownTextMatch>[dots.first]);
        await _settle(tester);
        expect(_paintedHighlights(tester)[_matchColor], <String>['.']);

        final String copied = await _selectAllCopy(tester, focus);
        expect(copied, contains('نص عربي مع مرجع[1].'));
        expect(copied, isNot(contains('\u200F')));
        expect(copied, isNot(contains('\u200E')));
      },
    );

    // Mutations:
    // (a) omit `\u200F` flanking on second adjacent badge -> `[2]` jumps away;
    // (b) greedy or off-by-one flank consumption in `alignLeavesToRenderedText`
    //     -> returns null on `'مرجع[^1][^2].'` and fails to highlight `.`.
    testWidgets(
      'keeps adjacent and multi-badge RTL footnote references ordered and aligned',
      (WidgetTester tester) async {
        const String separateSource =
            'مرجع[^1] مرجع[^2].\n\n[^1]: One\n\n[^2]: Two\n';
        final MarkdownDocument separateDoc = const MarkdownEngine().parse(
          separateSource,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(
                document: separateDoc,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph sepRp = _findParagraphContaining(tester, 'مرجع');
        final String sepPlain = sepRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int firstStart = sepPlain.indexOf('مرجع');
        final int secondStart = sepPlain.indexOf('مرجع', firstStart + 4);
        final double firstLeft = sepRp
            .localToGlobal(
              Offset(
                sepRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: firstStart,
                        extentOffset: firstStart + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        final double secondLeft = sepRp
            .localToGlobal(
              Offset(
                sepRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: secondStart,
                        extentOffset: secondStart + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        expect(
          _textRect(sepRp, sepPlain, '[1]', 0).right,
          lessThanOrEqualTo(firstLeft + 2.0),
        );
        expect(
          _textRect(sepRp, sepPlain, '[2]', 0).right,
          lessThanOrEqualTo(secondLeft + 2.0),
        );
        expect(
          alignLeavesToRenderedText(
            separateDoc.renderedTextOf(separateDoc.blocks.first).text,
            <String>[sepPlain],
          ),
          isNotNull,
        );

        const String adjacentSource =
            'مرجع[^1][^2].\n\n[^1]: One\n\n[^2]: Two\n';
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                adjacentSource,
                controller: controller,
                theme: const MarkdownThemeData.light().copyWith(
                  findMatchColor: _matchColor,
                  currentFindMatchColor: _currentColor,
                ),
                selectable: false,
              ),
            ),
          ),
        );
        await _settle(tester);

        final RenderParagraph adjRp = _findParagraphContaining(tester, 'مرجع');
        final String adjPlain = adjRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int wordStart = adjPlain.indexOf('مرجع');
        final double wordLeft = adjRp
            .localToGlobal(
              Offset(
                adjRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: wordStart,
                        extentOffset: wordStart + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        final Rect badge1 = _textRect(adjRp, adjPlain, '[1]', 0);
        final Rect badge2 = _textRect(adjRp, adjPlain, '[2]', 0);
        expect(badge1.right, lessThanOrEqualTo(wordLeft + 2.0));
        expect(badge2.right, lessThanOrEqualTo(badge1.left + 2.0));

        final MarkdownDocument adjDoc = const MarkdownEngine().parse(
          adjacentSource,
        );
        expect(
          alignLeavesToRenderedText(
            adjDoc.renderedTextOf(adjDoc.blocks.first).text,
            <String>[adjPlain],
          ),
          isNotNull,
        );

        final List<MarkdownTextMatch> dots = controller.find('.');
        expect(dots, hasLength(1));
        controller.setHighlights(dots);
        await _settle(tester);
        expect(_paintedHighlights(tester)[_matchColor], <String>['.']);
      },
    );

    // Mutation: omit `\u200E` flanking on opposing LTR runs in RTL paragraphs
    // -> `[1]` jumps to the visual left of `Definition`.
    testWidgets(
      'keeps [1] immediately right of Latin run inside TextDirection.rtl',
      (WidgetTester tester) async {
        const String source =
            'Term Label\n'
            ': Definition body indented from the right edge[^1].\n\n'
            '[^1]: Note\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: MarkdownView(source, selectable: false)),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rp = _findParagraphContaining(
          tester,
          'Definition body indented from the right edge',
        );
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int edgeStart = plain.indexOf('edge');
        final TextBox edgeBox = rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: edgeStart,
                extentOffset: edgeStart + 'edge'.length,
              ),
            )
            .first;
        final double edgeRightGlobal = rp
            .localToGlobal(Offset(edgeBox.right, 0.0))
            .dx;
        final Rect badgeRect = _textRect(rp, plain, '[1]', 0);
        expect(badgeRect.left, greaterThanOrEqualTo(edgeRightGlobal - 2.0));
      },
    );

    // An Arabic-led paragraph is right to left under GitHub's `dir="auto"`,
    // so each label sits left of the Arabic word before it, with Latin text
    // after it too (Chromium with GitHub's CSS draws `مرجع<kbd>K</kbd> end.`
    // with the keycap at 553-570 px, the word at 570-600 and `end` at
    // 522-549 in a 600 px article).
    //
    // The abbreviation rows set an `abbrBuilder`, whose widget is an atomic
    // placeholder flanked as a keycap is; without one an abbreviation is
    // text in the run and takes no flank.
    //
    // Mutation: share the outer `_InlineBuildAccumulator` when building nested
    // `<kbd>` or `abbrBuilder` children -> inner Latin `'K'`/`'A'` becomes the
    // context before the outer `WidgetSpan`, which agrees with the Latin `end`
    // after it, so the rows ending in ` end.` lose their flank and the label
    // moves right of the word.
    testWidgets(
      'flanks <kbd> and abbrBuilder placeholders with Latin labels after RTL word in TextDirection.ltr and places inline <sup> to the left in TextDirection.rtl',
      (WidgetTester tester) async {
        for (final (String source, String label) in const <(String, String)>[
          ('مرجع<kbd>K</kbd>.', 'K'),
          ('مرجع<abbr title="t">A</abbr>.', 'A'),
          ('مرجع<kbd>K</kbd> end.', 'K'),
          ('مرجع<abbr title="t">A</abbr> end.', 'A'),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  key: UniqueKey(),
                  delegates: MarkdownBuilderDelegates(
                    abbrBuilder: (
                      BuildContext _,
                      AbbrInlineNode _,
                      Widget child,
                    ) => child,
                  ),
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final RenderParagraph rp = _findParagraphContaining(tester, 'مرجع');
          final String plain = rp.text.toPlainText(
            includeSemanticsLabels: false,
          );
          final int wordStart = plain.indexOf('مرجع');
          final double wordLeft = rp
              .localToGlobal(
                Offset(
                  rp
                      .getBoxesForSelection(
                        TextSelection(
                          baseOffset: wordStart,
                          extentOffset: wordStart + 4,
                        ),
                      )
                      .first
                      .left,
                  0.0,
                ),
              )
              .dx;
          expect(
            tester.getRect(find.text(label)).right,
            lessThanOrEqualTo(wordLeft + 2.0),
            reason: source,
          );
        }

        // Inline <sup> stays in the paragraph text run with zero bidi flank
        // marks and places shifted 'S' to the left of 'مرجع' in RTL.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Directionality(
                textDirection: TextDirection.rtl,
                child: MarkdownView('مرجع<sup>S</sup>.', selectable: false),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderMarkdownParagraph leaf = tester
            .renderObject<RenderMarkdownParagraph>(
              find.byType(MarkdownParagraphLeaf),
            );
        expect(leaf.leafText, 'مرجعS.');
        expect(leaf.leafText.contains('\u200E'), isFalse);
        expect(leaf.leafText.contains('\u200F'), isFalse);
        expect(leaf.leafText.contains('\uFFFC'), isFalse);
        final Rect wordRect = leaf.textRangeRect(0, 4)!;
        final Rect sRect = leaf.textRangeRect(4, 5)!;
        final TextBox unshiftedS = markdownTextLayoutOf(leaf)!
            .boxesForRange(4, 5)
            .single;
        expect(sRect.right, lessThanOrEqualTo(wordRect.left + 2.0));
        expect(sRect.top, lessThan(unshiftedS.top));
      },
    );

    // Each row is one paragraph as Chromium draws it with GitHub's CSS in a
    // 600 px article: the left and right edge of each named item, in px
    // from the article's left edge, a null name standing for the keycap. A
    // row recorded under `dir="auto"` that GitHub lays out right to left (an
    // Arabic-led paragraph) holds where the engine's left-to-right layout
    // must put the keycap relative to its neighbours: inside their
    // right-to-left run, which the flank marks do.
    //
    // Mutations:
    // (a) an Arabic number gives the neutral context 0 (before the keycap,
    //     or after it) -> the first row, or the second, loses its U+200F
    //     flank;
    // (b) a European number counts as R whatever strong letter precedes it
    //     -> the third row gains a flank and its keycap moves right of the
    //     Hebrew word;
    // (c) the flank reads the context before the keycap alone -> the fifth
    //     and sixth rows gain a flank and the keycap moves left of the
    //     right-to-left word or digits before it;
    // (d) the paragraph direction is the laid-out direction rather than the
    //     first strong letter -> the two Arabic-led rows lose their flank and
    //     the keycap moves right of the Arabic word;
    // (e) a European number after the keycap resolves by the paragraph
    //     direction rather than by the strong letter before it (rule W7)
    //     -> the `123` row loses its flank;
    // (f) rule W7 reads no strong letter from an earlier text, here the
    //     emphasis before the digits -> the `**שלום**` row loses its flank;
    // (g) a line break leaves the keycaps waiting before it to the text
    //     after it -> the first line-break row gains a flank from the next
    //     line's Hebrew and its keycap moves left of the Hebrew word;
    // (h) a line break keeps the context before it -> the second
    //     line-break row's keycap, at the line start, takes the Hebrew of
    //     the line before as its context, gains a flank and moves right of
    //     the Hebrew word after it;
    // (i) a line break keeps the last strong letter -> the `123` at the
    //     start of the third line-break row takes the Hebrew of the line
    //     before by rule W7, so the keycap after it gains a flank and moves
    //     right of the Hebrew word after it.
    testWidgets(
      'flanks a keycap when its two neighbours resolve it by rule N1, Arabic '
      'numbers counting as right-to-left and European numbers by rule W7, '
      'against the laid-out direction',
      (WidgetTester tester) async {
        for (final (String source, bool flanked, List<_RecordedItem> items)
            in const <(String, bool, List<_RecordedItem>)>[
              (
                'Hello ١٢٣ <kbd>x</kbd> שלום',
                true,
                <_RecordedItem>[
                  ('שלום', 0, 41, 73),
                  (null, 0, 77, 94),
                  ('١٢٣', 0, 99, 124),
                ],
              ),
              (
                'Hello שלום <kbd>x</kbd> ١٢٣',
                true,
                <_RecordedItem>[
                  ('١٢٣', 0, 41, 66),
                  (null, 0, 71, 87),
                  ('שלום', 0, 92, 124),
                ],
              ),
              (
                'Hello ۱۲۳ <kbd>x</kbd> שלום',
                false,
                <_RecordedItem>[
                  ('۱۲۳', 0, 41, 66),
                  (null, 0, 71, 87),
                  ('שלום', 0, 92, 124),
                ],
              ),
              (
                'שלום ۱۲۳ <kbd>x</kbd> שלום',
                true,
                <_RecordedItem>[
                  ('שלום', 1, 0, 32),
                  (null, 0, 37, 53),
                  ('۱۲۳', 0, 58, 83),
                  ('שלום', 0, 87, 120),
                ],
              ),
              (
                'Hello שלום <kbd>x</kbd>',
                false,
                <_RecordedItem>[('שלום', 0, 41, 73), (null, 0, 77, 94)],
              ),
              (
                'Hello ١٢٣ <kbd>x</kbd>',
                false,
                <_RecordedItem>[('١٢٣', 0, 41, 66), (null, 0, 71, 87)],
              ),
              (
                '۱۲۳ <kbd>x</kbd>',
                false,
                <_RecordedItem>[('۱۲۳', 0, 0, 25), (null, 0, 30, 47)],
              ),
              (
                'مرحبا <kbd>x</kbd>',
                true,
                <_RecordedItem>[(null, 0, 549, 565), ('مرحبا', 0, 570, 600)],
              ),
              (
                'مرحبا ۱۲۳ <kbd>x</kbd>',
                true,
                <_RecordedItem>[
                  (null, 0, 519, 536),
                  ('۱۲۳', 0, 540, 565),
                  ('مرحبا', 0, 570, 600),
                ],
              ),
              (
                'Hello שלום <kbd>x</kbd> 123',
                true,
                <_RecordedItem>[
                  ('123', 0, 41, 68),
                  (null, 0, 72, 89),
                  ('שלום', 0, 93, 125),
                ],
              ),
              (
                'Hello **שלום** ۱۲۳ <kbd>x</kbd> שלום',
                true,
                <_RecordedItem>[
                  ('שלום', 1, 41, 73),
                  (null, 0, 77, 94),
                  ('۱۲۳', 0, 99, 124),
                  ('שלום', 0, 128, 162),
                ],
              ),
              // Two lines: the items listed are those of the keycap's line.
              (
                'Hello שלום <kbd>x</kbd>\\\nשלום',
                false,
                <_RecordedItem>[('שלום', 0, 41, 73), (null, 0, 77, 94)],
              ),
              (
                'Hello שלום\\\n<kbd>x</kbd> שלום',
                false,
                <_RecordedItem>[(null, 0, 0, 17), ('שלום', 1, 21, 53)],
              ),
              (
                'Hello שלום\\\n123 <kbd>x</kbd> שלום',
                false,
                <_RecordedItem>[
                  ('123', 0, 0, 27),
                  (null, 0, 31, 48),
                  ('שלום', 1, 52, 84),
                ],
              ),
            ]) {
          await _expectRecordedParagraph(
            tester,
            source: source,
            flanked: flanked,
            items: items,
            atom: 'x',
          );
        }
      },
    );

    // A keycap led by a Latin label decides the paragraph direction as
    // GitHub's `dir="auto"` reads it, from the text inside the `kbd`:
    // Chromium with GitHub's CSS in a 600 px `dir="auto"` article lays the
    // paragraph out left to right, with the keycap after the Arabic word on
    // its right.
    //
    // Mutation: recordAtomContent ignores the child's first strong letter
    // -> the Arabic word decides a right-to-left paragraph, both keycaps
    // gain a U+200F flank and the second one moves left of the Arabic word.
    testWidgets(
      'reads the paragraph direction from the first strong letter inside a '
      'keycap',
      (WidgetTester tester) async {
        await _expectRecordedParagraph(
          tester,
          source: '<kbd>K</kbd> مرحبا <kbd>x</kbd>',
          flanked: false,
          items: const <_RecordedItem>[
            ('K', 0, 0, 17),
            ('مرحبا', 0, 21, 51),
            ('x', 0, 56, 73),
          ],
          widgetTexts: const <String>{'K', 'x'},
        );
      },
    );

    // GitHub draws a footnote reference as `<sup><a>1</a></sup>`, whose
    // label is a European number in the text run: rule W7 leaves it a
    // number after a right-to-left letter, so it sits in that letter's
    // right-to-left run, left of the word, whatever follows it, and makes it
    // left to right after a Latin letter or with no strong letter before it
    // in a left-to-right paragraph, even with Arabic digits between.
    // Because footnote references live directly in the paragraph text run,
    // pure-reference rows carry no placeholder U+FFFC and no U+200F/U+200E
    // flanking marks, while `<kbd>` placeholders beside a reference still
    // resolve their bidi context from the reference's real text characters.
    // Each row's rects are Chromium's with GitHub's CSS in a 600 px
    // `dir="auto"` article, `[1]` standing for the reference.
    //
    // Mutations:
    // (a) emit FootnoteRefNode as a WidgetSpan -> pure-reference rows carry
    //     U+FFFC (and flanking marks) in `plain`;
    // (b) skip `acc.recordText('[1]')` on FootnoteRefNode -> the `<kbd>` in
    //     `'Hello שלום <kbd>x</kbd>[^1] world'` takes `'world'` as its
    //     after-context, drops its U+200F flank, and moves right of `שלום`.
    testWidgets(
      'orders in-run footnote references as European numbers without flanking marks',
      (WidgetTester tester) async {
        for (final (String source, bool flanked, List<_RecordedItem> items)
            in const <(String, bool, List<_RecordedItem>)>[
              (
                'Alpha مرجع[^1].\n\n[^1]: Note\n',
                false,
                <_RecordedItem>[
                  ('Alpha', 0, 0, 41),
                  ('[1]', 0, 45, 59),
                  ('مرجع', 0, 59, 89),
                  ('.', 0, 89, 93),
                ],
              ),
              (
                'Hello שלום[^1] world\n\n[^1]: Note\n',
                false,
                <_RecordedItem>[
                  ('Hello', 0, 0, 36),
                  ('[1]', 0, 41, 54),
                  ('שלום', 0, 54, 86),
                  ('world', 0, 91, 129),
                ],
              ),
              (
                'Hello שלום <kbd>x</kbd>[^1] world\n\n[^1]: Note\n',
                true,
                <_RecordedItem>[
                  ('Hello', 0, 0, 36),
                  ('[1]', 0, 41, 54),
                  ('x', 0, 54, 71),
                  ('שלום', 0, 76, 108),
                  ('world', 0, 112, 150),
                ],
              ),
              (
                'Hello ١٢٣[^1] שלום\n\n[^1]: Note\n',
                false,
                <_RecordedItem>[
                  ('Hello', 0, 0, 36),
                  ('١٢٣', 0, 41, 66),
                  ('[1]', 0, 66, 80),
                  ('שלום', 0, 84, 116),
                ],
              ),
              (
                'Hello ١٢٣ <kbd>x</kbd>[^1] שלום\n\n[^1]: Note\n',
                false,
                <_RecordedItem>[
                  ('Hello', 0, 0, 36),
                  ('١٢٣', 0, 41, 66),
                  ('x', 0, 71, 87),
                  ('[1]', 0, 87, 101),
                  ('שלום', 0, 105, 137),
                ],
              ),
              // Two lines: the items listed are those of the reference's
              // line.
              (
                'Hello\\\n١٢٣[^1] שלום\n\n[^1]: Note\n',
                false,
                <_RecordedItem>[
                  ('١٢٣', 0, 0, 25),
                  ('[1]', 0, 25, 39),
                  ('שלום', 0, 43, 75),
                ],
              ),
              (
                '١٢٣[^1] ١٢٣\n\n[^1]: Note\n',
                false,
                <_RecordedItem>[
                  ('١٢٣', 0, 0, 25),
                  ('[1]', 0, 25, 39),
                  ('١٢٣', 1, 43, 68),
                ],
              ),
            ]) {
          await _expectRecordedParagraph(
            tester,
            source: source,
            flanked: flanked,
            ltrFlanked: false,
            items: items,
            widgetTexts: const <String>{'x'},
          );
          if (!source.contains('<kbd>')) {
            final RenderParagraph rp = _findParagraphContaining(tester, '[1]');
            final String plain = rp.text.toPlainText(
              includeSemanticsLabels: false,
            );
            expect(plain, isNot(contains('\uFFFC')), reason: source);
            expect(plain, isNot(contains('\u200F')), reason: source);
            expect(plain, isNot(contains('\u200E')), reason: source);
          }
        }
      },
    );
  });

  group('RTL multi-WidgetSpan placement', () {
    // Chromium with GitHub's CSS in a 600 px article draws each row's digits,
    // two keycaps and Hebrew word at these px edges: rule W7 makes the
    // European digits after `Hello` left to right, so both keycaps, between
    // them and the Hebrew word, take the paragraph direction and keep their
    // logical order. In the last row the European digits follow the keycaps
    // and Arabic digits precede them: rule W7 reads the strong letter before
    // the keycaps, `Hello`, not the Arabic number, so the digits after them
    // are left to right, the keycaps' neighbours disagree and they take the
    // paragraph direction.
    //
    // Mutations:
    // (a) the permutation's backward scan counts a European number as R
    //     -> it resolves both keycaps of the first row right to left and
    //     swaps their slots;
    // (b) the forward scan counts a European number as R, or (c) resolves
    //     it by the context before the keycap (the Arabic number) rather
    //     than by the strong letter -> both keycaps of the last row resolve
    //     right to left and swap their slots.
    testWidgets(
      'keeps two keycaps next to European digits that a Latin word makes '
      'left to right in logical order by rule W7',
      (WidgetTester tester) async {
        for (final (String source, List<_RecordedItem> items)
            in const <(String, List<_RecordedItem>)>[
              (
                'Hello ۱۲۳ <kbd>x</kbd> <kbd>y</kbd> שלום',
                <_RecordedItem>[
                  ('۱۲۳', 0, 41, 66),
                  ('x', 0, 71, 87),
                  ('y', 0, 92, 109),
                  ('שלום', 0, 113, 145),
                ],
              ),
              (
                'Hello 123 <kbd>x</kbd> <kbd>y</kbd> שלום',
                <_RecordedItem>[
                  ('123', 0, 41, 68),
                  ('x', 0, 72, 89),
                  ('y', 0, 93, 110),
                  ('שלום', 0, 115, 147),
                ],
              ),
              (
                'Hello ١٢٣ <kbd>x</kbd> <kbd>y</kbd> 456',
                <_RecordedItem>[
                  ('١٢٣', 0, 41, 66),
                  ('x', 0, 71, 87),
                  ('y', 0, 92, 109),
                  ('456', 0, 113, 140),
                ],
              ),
            ]) {
          await _expectRecordedParagraph(
            tester,
            source: source,
            flanked: false,
            items: items,
            widgetTexts: const <String>{'x', 'y'},
          );
        }
      },
    );

    // Mutation: skip `_remapRtlInlineChildren` in `_SafeRenderParagraph.performLayout`
    // -> `[1]` and `[2]` swap slots, failing `badge1.left >= secondRight - 2.0`,
    // `badge2.right <= secondLeft + 2.0`, `getBoxesForSelection` agreement, and
    // tap hit-testing on each badge.
    testWidgets(
      'places two badges in an RTL paragraph next to their logical words and hit-tests them accurately',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        const String source = 'مرجع[^1] مرجع[^2].\n\n[^1]: One\n\n[^2]: Two\n';
        final List<String> tapped = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  source,
                  selectable: false,
                  scrollable: false,
                  delegates: MarkdownBuilderDelegates(
                    onTapLink: (String destination, String? title) {
                      tapped.add(destination);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rp = _findParagraphContaining(tester, 'مرجع');
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int firstStart = plain.indexOf('مرجع');
        final int secondStart = plain.indexOf('مرجع', firstStart + 4);
        final TextBox firstWordBox = rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: firstStart,
                extentOffset: firstStart + 4,
              ),
            )
            .first;
        final TextBox secondWordBox = rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: secondStart,
                extentOffset: secondStart + 4,
              ),
            )
            .first;
        final double firstLeft = rp
            .localToGlobal(Offset(firstWordBox.left, 0.0))
            .dx;
        final double secondLeft = rp
            .localToGlobal(Offset(secondWordBox.left, 0.0))
            .dx;
        final double secondRight = rp
            .localToGlobal(Offset(secondWordBox.right, 0.0))
            .dx;

        final Rect badge1 = _textRect(rp, plain, '[1]', 0);
        final Rect badge2 = _textRect(rp, plain, '[2]', 0);
        expect(plain, isNot(contains('\uFFFC')));
        expect(badge1.right, lessThanOrEqualTo(firstLeft + 2.0));
        expect(badge1.left, greaterThanOrEqualTo(secondRight - 2.0));
        expect(badge2.right, lessThanOrEqualTo(secondLeft + 2.0));
        expect(badge2.right, lessThanOrEqualTo(badge1.left));

        await tester.tapAt(badge1.center);
        await tester.pump();
        await tester.tapAt(badge2.center);
        await tester.pump();
        expect(tapped, <String>['#fn-1', '#fn-2']);

        final Rect sem1 = _semanticsLogicalRect(
          tester,
          find.semantics.byLabel('Footnote 1').evaluate().single,
        );
        final Rect sem2 = _semanticsLogicalRect(
          tester,
          find.semantics.byLabel('Footnote 2').evaluate().single,
        );
        expect(sem1.center.dx, closeTo(badge1.center.dx, 2.0));
        expect(sem2.center.dx, closeTo(badge2.center.dx, 2.0));
        expect(sem2.center.dx, lessThan(sem1.center.dx));
        semantics.dispose();
      },
    );

    // Mutations:
    // (a) skip `_remapRtlInlineChildren` -> `[1]` and `[2]` swap on line 1,
    //     failing `badge2.right <= word2Left + 2.0`;
    // (b) reverse all placeholders across the paragraph instead of per line ->
    //     `[1]` and `[3]` swap across lines, failing vertical line checks.
    testWidgets(
      'orders three RTL badges across a line wrap without mixing lines',
      (WidgetTester tester) async {
        const String source =
            'مرجع[^1] مرجع[^2] مرجع[^3].\n\n'
            '[^1]: One\n\n[^2]: Two\n\n[^3]: Three\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SizedBox(
                  width: 260.0,
                  child: MarkdownView(
                    source,
                    selectable: false,
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rp = _findParagraphContaining(tester, 'مرجع');
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int w1 = plain.indexOf('مرجع');
        final int w2 = plain.indexOf('مرجع', w1 + 4);
        final int w3 = plain.indexOf('مرجع', w2 + 4);
        final TextBox w1Box = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: w1, extentOffset: w1 + 4),
            )
            .first;
        final TextBox w2Box = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: w2, extentOffset: w2 + 4),
            )
            .first;
        final TextBox w3Box = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: w3, extentOffset: w3 + 4),
            )
            .first;

        final double w1Left = rp.localToGlobal(Offset(w1Box.left, 0.0)).dx;
        final double w2Left = rp.localToGlobal(Offset(w2Box.left, 0.0)).dx;
        final double w2Right = rp.localToGlobal(Offset(w2Box.right, 0.0)).dx;
        final double w3Left = rp.localToGlobal(Offset(w3Box.left, 0.0)).dx;

        final Rect badge1 = _textRect(rp, plain, '[1]', 0);
        final Rect badge2 = _textRect(rp, plain, '[2]', 0);
        final Rect badge3 = _textRect(rp, plain, '[3]', 0);

        expect((badge1.top - badge2.top).abs(), lessThan(4.0));
        expect(badge3.top, greaterThan(badge1.bottom - 2.0));
        expect(badge1.right, lessThanOrEqualTo(w1Left + 2.0));
        expect(badge1.left, greaterThanOrEqualTo(w2Right - 2.0));
        expect(badge2.right, lessThanOrEqualTo(w2Left + 2.0));
        expect(badge2.right, lessThanOrEqualTo(badge1.left));
        expect(badge3.right, lessThanOrEqualTo(w3Left + 2.0));
      },
    );

    // Mutations:
    // (a) skip placeholder remapping in `_SafeRenderParagraph.performLayout` ->
    //     `<kbd>2</kbd>` and `<kbd>3</kbd>` swap in the LTR paragraph's RTL
    //     run, and `<kbd>1</kbd>` and `<kbd>2</kbd>` swap in the RTL paragraph;
    // (b) reverse all placeholders on any line containing RTL -> `<kbd>1</kbd>`
    //     jumps past `'مرجع'` in the LTR paragraph, failing
    //     `ltrKbd1.right <= ltrKbd3.left + 2.0`.
    testWidgets(
      'places LTR and RTL badges accurately on a mixed LTR/RTL line',
      (WidgetTester tester) async {
        const String ltrMixed =
            'Alpha[^1] مرجع[^2] مرجع[^3].\n\n'
            '[^1]: One\n\n[^2]: Two\n\n[^3]: Three\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                ltrMixed,
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph ltrRp = _findParagraphContaining(tester, 'Alpha');
        final String ltrPlain = ltrRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int alphaStart = ltrPlain.indexOf('Alpha');
        final int ar1Start = ltrPlain.indexOf('مرجع');
        final int ar2Start = ltrPlain.indexOf('مرجع', ar1Start + 4);
        final double alphaRight = ltrRp
            .localToGlobal(
              Offset(
                ltrRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: alphaStart,
                        extentOffset: alphaStart + 5,
                      ),
                    )
                    .first
                    .right,
                0.0,
              ),
            )
            .dx;
        final double ar1Left = ltrRp
            .localToGlobal(
              Offset(
                ltrRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: ar1Start,
                        extentOffset: ar1Start + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        final TextBox ar2Box = ltrRp
            .getBoxesForSelection(
              TextSelection(baseOffset: ar2Start, extentOffset: ar2Start + 4),
            )
            .first;
        final double ar2Left = ltrRp.localToGlobal(Offset(ar2Box.left, 0.0)).dx;
        final double ar2Right = ltrRp
            .localToGlobal(Offset(ar2Box.right, 0.0))
            .dx;

        final Rect ltrBadge1 = _textRect(ltrRp, ltrPlain, '[1]', 0);
        final Rect ltrBadge2 = _textRect(ltrRp, ltrPlain, '[2]', 0);
        final Rect ltrBadge3 = _textRect(ltrRp, ltrPlain, '[3]', 0);
        expect(ltrBadge1.left, greaterThanOrEqualTo(alphaRight - 2.0));
        expect(ltrBadge1.right, lessThanOrEqualTo(ltrBadge3.left + 2.0));
        expect(ltrBadge2.right, lessThanOrEqualTo(ar1Left + 2.0));
        expect(ltrBadge2.left, greaterThanOrEqualTo(ar2Right - 2.0));
        expect(ltrBadge3.right, lessThanOrEqualTo(ar2Left + 2.0));
        expect(ltrBadge3.right, lessThanOrEqualTo(ltrBadge2.left));

        const String rtlMixed =
            'Alpha[^1] مرجع[^2].\n\n[^1]: One\n\n[^2]: Two\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  rtlMixed,
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rtlRp = _findParagraphContaining(tester, 'Alpha');
        final String rtlPlain = rtlRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int rtlAlphaStart = rtlPlain.indexOf('Alpha');
        final int rtlArStart = rtlPlain.indexOf('مرجع');
        final double rtlAlphaRight = rtlRp
            .localToGlobal(
              Offset(
                rtlRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: rtlAlphaStart,
                        extentOffset: rtlAlphaStart + 5,
                      ),
                    )
                    .first
                    .right,
                0.0,
              ),
            )
            .dx;
        final double rtlArLeft = rtlRp
            .localToGlobal(
              Offset(
                rtlRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: rtlArStart,
                        extentOffset: rtlArStart + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;

        final Rect rtlBadge1 = _textRect(rtlRp, rtlPlain, '[1]', 0);
        final Rect rtlBadge2 = _textRect(rtlRp, rtlPlain, '[2]', 0);
        expect(rtlBadge1.left, greaterThanOrEqualTo(rtlAlphaRight - 2.0));
        expect(rtlBadge2.right, lessThanOrEqualTo(rtlArLeft + 2.0));
        expect(rtlBadge2.right, lessThanOrEqualTo(rtlBadge1.left));

        // WidgetSpan variants exercising computeRtlPlaceholderPermutation.
        Rect kbdRect(String label) => tester.getRect(
          find
              .ancestor(of: find.text(label), matching: find.byType(Container))
              .first,
        );

        // `&rlm;` closes the RTL run after `<kbd>3</kbd>` so the trailing
        // neutral `U+FFFC` placeholder resolves RTL under UBA rule N1 rather
        // than falling back to the LTR paragraph direction before `.`.
        const String ltrMixedKbd =
            'Alpha<kbd>1</kbd> مرجع<kbd>2</kbd> مرجع<kbd>3</kbd>&rlm;.';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                ltrMixedKbd,
                key: UniqueKey(),
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph ltrKbdRp = _findParagraphContaining(
          tester,
          'Alpha',
        );
        final String ltrKbdPlain = ltrKbdRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(ltrKbdPlain, contains('\uFFFC'));
        expect(debugRtlPlaceholderProbeCount(ltrKbdRp), greaterThan(0));
        final int kbdAlphaStart = ltrKbdPlain.indexOf('Alpha');
        final int kbdAr1Start = ltrKbdPlain.indexOf('مرجع');
        final int kbdAr2Start = ltrKbdPlain.indexOf('مرجع', kbdAr1Start + 4);
        final double kbdAlphaRight = ltrKbdRp
            .localToGlobal(
              Offset(
                ltrKbdRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: kbdAlphaStart,
                        extentOffset: kbdAlphaStart + 5,
                      ),
                    )
                    .first
                    .right,
                0.0,
              ),
            )
            .dx;
        final double kbdAr1Left = ltrKbdRp
            .localToGlobal(
              Offset(
                ltrKbdRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: kbdAr1Start,
                        extentOffset: kbdAr1Start + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        final TextBox kbdAr2Box = ltrKbdRp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: kbdAr2Start,
                extentOffset: kbdAr2Start + 4,
              ),
            )
            .first;
        final double kbdAr2Left = ltrKbdRp
            .localToGlobal(Offset(kbdAr2Box.left, 0.0))
            .dx;
        final double kbdAr2Right = ltrKbdRp
            .localToGlobal(Offset(kbdAr2Box.right, 0.0))
            .dx;

        final Rect ltrKbd1 = kbdRect('1');
        final Rect ltrKbd2 = kbdRect('2');
        final Rect ltrKbd3 = kbdRect('3');
        expect(ltrKbd1.left, greaterThanOrEqualTo(kbdAlphaRight - 2.0));
        expect(ltrKbd1.right, lessThanOrEqualTo(ltrKbd3.left + 2.0));
        expect(ltrKbd2.right, lessThanOrEqualTo(kbdAr1Left + 2.0));
        expect(ltrKbd2.left, greaterThanOrEqualTo(kbdAr2Right - 2.0));
        expect(ltrKbd3.right, lessThanOrEqualTo(kbdAr2Left + 2.0));
        expect(ltrKbd3.right, lessThanOrEqualTo(ltrKbd2.left));

        const String rtlMixedKbd = 'Alpha<kbd>1</kbd> مرجع<kbd>2</kbd>.';
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  rtlMixedKbd,
                  key: UniqueKey(),
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rtlKbdRp = _findParagraphContaining(
          tester,
          'Alpha',
        );
        final String rtlKbdPlain = rtlKbdRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(rtlKbdPlain, contains('\uFFFC'));
        expect(debugRtlPlaceholderProbeCount(rtlKbdRp), greaterThan(0));
        final int rtlKbdAlphaStart = rtlKbdPlain.indexOf('Alpha');
        final int rtlKbdArStart = rtlKbdPlain.indexOf('مرجع');
        final double rtlKbdAlphaRight = rtlKbdRp
            .localToGlobal(
              Offset(
                rtlKbdRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: rtlKbdAlphaStart,
                        extentOffset: rtlKbdAlphaStart + 5,
                      ),
                    )
                    .first
                    .right,
                0.0,
              ),
            )
            .dx;
        final double rtlKbdArLeft = rtlKbdRp
            .localToGlobal(
              Offset(
                rtlKbdRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: rtlKbdArStart,
                        extentOffset: rtlKbdArStart + 4,
                      ),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;

        final Rect rtlKbd1 = kbdRect('1');
        final Rect rtlKbd2 = kbdRect('2');
        expect(rtlKbd1.left, greaterThanOrEqualTo(rtlKbdAlphaRight - 2.0));
        expect(rtlKbd2.right, lessThanOrEqualTo(rtlKbdArLeft + 2.0));
        expect(rtlKbd2.right, lessThanOrEqualTo(rtlKbd1.left));
      },
    );

    // Mutation: drop the RTL early-out in `_remapRtlInlineChildren` and reverse
    // all multi-placeholder lines -> `[3]` moves left of `[1]`, failing
    // `badge1.left >= firstRight - 2.0` and `badge1.right <= badge2.left`.
    testWidgets(
      'leaves multi-badge LTR paragraphs in logical left-to-right order',
      (WidgetTester tester) async {
        const String source =
            'First[^1] second[^2] third[^3].\n\n'
            '[^1]: One\n\n[^2]: Two\n\n[^3]: Three\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(source, selectable: false, scrollable: false),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rp = _findParagraphContaining(tester, 'First');
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int w1 = plain.indexOf('First');
        final int w2 = plain.indexOf('second');
        final int w3 = plain.indexOf('third');
        final TextBox w1Box = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: w1, extentOffset: w1 + 5),
            )
            .first;
        final TextBox w2Box = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: w2, extentOffset: w2 + 6),
            )
            .first;
        final TextBox w3Box = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: w3, extentOffset: w3 + 5),
            )
            .first;

        final double w1Right = rp.localToGlobal(Offset(w1Box.right, 0.0)).dx;
        final double w2Left = rp.localToGlobal(Offset(w2Box.left, 0.0)).dx;
        final double w2Right = rp.localToGlobal(Offset(w2Box.right, 0.0)).dx;
        final double w3Left = rp.localToGlobal(Offset(w3Box.left, 0.0)).dx;
        final double w3Right = rp.localToGlobal(Offset(w3Box.right, 0.0)).dx;

        final Rect badge1 = _textRect(rp, plain, '[1]', 0);
        final Rect badge2 = _textRect(rp, plain, '[2]', 0);
        final Rect badge3 = _textRect(rp, plain, '[3]', 0);
        expect(badge1.left, greaterThanOrEqualTo(w1Right - 2.0));
        expect(badge1.right, lessThanOrEqualTo(w2Left + 2.0));
        expect(badge2.left, greaterThanOrEqualTo(w2Right - 2.0));
        expect(badge2.right, lessThanOrEqualTo(w3Left + 2.0));
        expect(badge3.left, greaterThanOrEqualTo(w3Right - 2.0));
        expect(badge1.right, lessThanOrEqualTo(badge2.left));
        expect(badge2.right, lessThanOrEqualTo(badge3.left));
      },
    );

    // Mutations:
    // (a) pass unpermuted `logicalDims` to SkParagraph before moving children
    //     -> wide `<kbd>Control+Shift</kbd>` lands in narrow `<kbd>C</kbd>`'s
    //     slot, painting over `'أو'` (`ctrlBox.right > orLeft + 2.0`), and
    //     `<kbd>C</kbd>` leaves a wide gap before `' '`;
    // (b) omit `_DimensionAlignedWidgetSpan` alignment forwarding -> mixed
    //     `baseline`/`middle` widgets either assert on `baseline: null` or
    //     swap vertical offsets (`wideRect.bottom <= pressBottom + 4.0`);
    // (c) drop surrounding text slices or later placeholders in
    //     `getBoxesForSelection` -> full-range box check fails.
    testWidgets(
      'lays out unequal-width and mixed-alignment inline widgets in RTL without overlap or shifted baselines',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light(fontSize: 15.0);
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  child: MarkdownView(
                    'اضغط<kbd>C</kbd> أو<kbd>Control+Shift</kbd>.',
                    theme: theme,
                    selectable: false,
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rp = _findParagraphContaining(tester, 'اضغط');
        final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
        final int pressStart = plain.indexOf('اضغط');
        final int ph0 = plain.indexOf('\uFFFC');
        final int spaceStart = ph0 + 1;
        final int orStart = plain.indexOf('أو');
        final int ph1 = plain.indexOf('\uFFFC', ph0 + 1);
        final int dotStart = plain.indexOf('.');

        final TextBox pressBox = rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: pressStart,
                extentOffset: pressStart + 4,
              ),
            )
            .first;
        final TextBox spaceBox = rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: spaceStart,
                extentOffset: spaceStart + 1,
              ),
            )
            .first;
        final TextBox orBox = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: orStart, extentOffset: orStart + 2),
            )
            .first;
        final TextBox dotBox = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: dotStart, extentOffset: dotStart + 1),
            )
            .first;

        final double pressLeft = rp
            .localToGlobal(Offset(pressBox.left, 0.0))
            .dx;
        final double spaceRight = rp
            .localToGlobal(Offset(spaceBox.right, 0.0))
            .dx;
        final double orLeft = rp.localToGlobal(Offset(orBox.left, 0.0)).dx;
        final double orRight = rp.localToGlobal(Offset(orBox.right, 0.0)).dx;
        final double dotRight = rp.localToGlobal(Offset(dotBox.right, 0.0)).dx;

        final Rect cBox = tester.getRect(
          find
              .ancestor(of: find.text('C'), matching: find.byType(Container))
              .first,
        );
        final Rect ctrlBox = tester.getRect(
          find
              .ancestor(
                of: find.text('Control+Shift'),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(ctrlBox.width, greaterThan(cBox.width + 40.0));
        expect((cBox.right - pressLeft).abs(), lessThanOrEqualTo(2.0));
        expect((cBox.left - spaceRight).abs(), lessThanOrEqualTo(2.0));
        expect(cBox.left, greaterThanOrEqualTo(orRight - 2.0));
        expect((ctrlBox.right - orLeft).abs(), lessThanOrEqualTo(2.0));
        expect((ctrlBox.left - dotRight).abs(), lessThanOrEqualTo(2.0));

        final TextBox phBox0 = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: ph0, extentOffset: ph0 + 1),
            )
            .first;
        final TextBox phBox1 = rp
            .getBoxesForSelection(
              TextSelection(baseOffset: ph1, extentOffset: ph1 + 1),
            )
            .first;
        expect(
          rp.localToGlobal(Offset(phBox0.left, 0.0)).dx,
          closeTo(cBox.left, 1.0),
        );
        expect(
          rp.localToGlobal(Offset(phBox0.right, 0.0)).dx,
          closeTo(cBox.right, 1.0),
        );
        expect(
          rp.localToGlobal(Offset(phBox1.left, 0.0)).dx,
          closeTo(ctrlBox.left, 1.0),
        );
        expect(
          rp.localToGlobal(Offset(phBox1.right, 0.0)).dx,
          closeTo(ctrlBox.right, 1.0),
        );

        final List<TextBox> fullBoxes = rp.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: plain.length),
        );
        expect(fullBoxes.length, greaterThanOrEqualTo(4));
        expect(
          fullBoxes.any((TextBox b) {
            final double globalLeft = rp.localToGlobal(Offset(b.left, 0.0)).dx;
            return (globalLeft - cBox.left).abs() < 1.0 &&
                ((b.right - b.left) - cBox.width).abs() < 1.0;
          }),
          isTrue,
        );
        expect(
          fullBoxes.any((TextBox b) {
            final double globalLeft = rp.localToGlobal(Offset(b.left, 0.0)).dx;
            return (globalLeft - ctrlBox.left).abs() < 1.0 &&
                ((b.right - b.left) - ctrlBox.width).abs() < 1.0;
          }),
          isTrue,
        );

        // Mixed PlaceholderAlignment.baseline and PlaceholderAlignment.middle
        // with unequal widths and heights on a single RTL line.
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  child: MarkdownRichText.rich(
                    TextSpan(
                      style: TextStyle(fontSize: 16.0),
                      children: <InlineSpan>[
                        TextSpan(text: 'اضغط'),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: SizedBox(
                            key: Key('rtl-narrow-baseline'),
                            width: 24.0,
                            height: 14.0,
                          ),
                        ),
                        TextSpan(text: ' أو'),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: SizedBox(
                            key: Key('rtl-wide-middle'),
                            width: 96.0,
                            height: 44.0,
                          ),
                        ),
                        TextSpan(text: '.'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderParagraph mixRp = _findParagraphContaining(tester, 'اضغط');
        final String mixPlain = mixRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int mixPh0 = mixPlain.indexOf('\uFFFC');
        final int mixPh1 = mixPlain.indexOf('\uFFFC', mixPh0 + 1);
        final int mixOrStart = mixPlain.indexOf('أو');
        final int mixDotStart = mixPlain.indexOf('.');
        final TextBox mixPressBox = mixRp
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 4),
            )
            .first;
        final TextBox mixOrBox = mixRp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: mixOrStart,
                extentOffset: mixOrStart + 2,
              ),
            )
            .first;
        final TextBox mixDotBox = mixRp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: mixDotStart,
                extentOffset: mixDotStart + 1,
              ),
            )
            .first;

        final double mixPressLeft = mixRp
            .localToGlobal(Offset(mixPressBox.left, 0.0))
            .dx;
        final double mixPressBottom = mixRp
            .localToGlobal(Offset(0.0, mixPressBox.bottom))
            .dy;
        final double mixOrLeft = mixRp
            .localToGlobal(Offset(mixOrBox.left, 0.0))
            .dx;
        final double mixOrRight = mixRp
            .localToGlobal(Offset(mixOrBox.right, 0.0))
            .dx;
        final double mixDotRight = mixRp
            .localToGlobal(Offset(mixDotBox.right, 0.0))
            .dx;

        final Rect narrowRect = tester.getRect(
          find.byKey(const Key('rtl-narrow-baseline')),
        );
        final Rect wideRect = tester.getRect(
          find.byKey(const Key('rtl-wide-middle')),
        );
        expect((narrowRect.right - mixPressLeft).abs(), lessThanOrEqualTo(2.0));
        expect(narrowRect.left, greaterThanOrEqualTo(mixOrRight - 2.0));
        expect((wideRect.right - mixOrLeft).abs(), lessThanOrEqualTo(2.0));
        expect((wideRect.left - mixDotRight).abs(), lessThanOrEqualTo(2.0));
        expect(wideRect.bottom, greaterThan(mixPressBottom + 4.0));
        expect(narrowRect.bottom, lessThanOrEqualTo(mixPressBottom + 2.0));
        expect(narrowRect.top, greaterThan(wideRect.top + 4.0));

        final TextBox mixPhBox0 = mixRp
            .getBoxesForSelection(
              TextSelection(baseOffset: mixPh0, extentOffset: mixPh0 + 1),
            )
            .first;
        final TextBox mixPhBox1 = mixRp
            .getBoxesForSelection(
              TextSelection(baseOffset: mixPh1, extentOffset: mixPh1 + 1),
            )
            .first;
        expect(
          mixRp.localToGlobal(Offset(0.0, mixPhBox0.top)).dy,
          closeTo(narrowRect.top, 1.0),
        );
        expect(
          mixRp.localToGlobal(Offset(0.0, mixPhBox1.top)).dy,
          closeTo(wideRect.top, 1.0),
        );

        // Unequal widths across a line wrap.
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SizedBox(
                  width: 380.0,
                  child: MarkdownView(
                    'مرجع<kbd>C</kbd> مرجع<kbd>Control+Shift</kbd> مرجع<kbd>X</kbd>.',
                    theme: theme,
                    selectable: false,
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph wrapRp = _findParagraphContaining(tester, 'مرجع');
        final String wrapPlain = wrapRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int w1 = wrapPlain.indexOf('مرجع');
        final int w2 = wrapPlain.indexOf('مرجع', w1 + 4);
        final int w3 = wrapPlain.indexOf('مرجع', w2 + 4);
        final TextBox w1Box = wrapRp
            .getBoxesForSelection(
              TextSelection(baseOffset: w1, extentOffset: w1 + 4),
            )
            .first;
        final TextBox w2Box = wrapRp
            .getBoxesForSelection(
              TextSelection(baseOffset: w2, extentOffset: w2 + 4),
            )
            .first;
        final TextBox w3Box = wrapRp
            .getBoxesForSelection(
              TextSelection(baseOffset: w3, extentOffset: w3 + 4),
            )
            .first;
        final double w1Left = wrapRp.localToGlobal(Offset(w1Box.left, 0.0)).dx;
        final double w2Left = wrapRp.localToGlobal(Offset(w2Box.left, 0.0)).dx;
        final double w2Right = wrapRp
            .localToGlobal(Offset(w2Box.right, 0.0))
            .dx;
        final double w3Left = wrapRp.localToGlobal(Offset(w3Box.left, 0.0)).dx;

        final Rect wrapC = tester.getRect(
          find
              .ancestor(of: find.text('C'), matching: find.byType(Container))
              .first,
        );
        final Rect wrapCtrl = tester.getRect(
          find
              .ancestor(
                of: find.text('Control+Shift'),
                matching: find.byType(Container),
              )
              .first,
        );
        final Rect wrapX = tester.getRect(
          find
              .ancestor(of: find.text('X'), matching: find.byType(Container))
              .first,
        );
        expect((wrapC.top - wrapCtrl.top).abs(), lessThan(4.0));
        expect(wrapX.top, greaterThan(wrapC.bottom - 2.0));
        expect((wrapC.right - w1Left).abs(), lessThanOrEqualTo(2.0));
        expect(wrapC.left, greaterThanOrEqualTo(w2Right - 2.0));
        expect((wrapCtrl.right - w2Left).abs(), lessThanOrEqualTo(2.0));
        expect((wrapX.right - w3Left).abs(), lessThanOrEqualTo(2.0));
      },
    );

    // Mutations:
    // (a) merge separate RTL runs across `' and '` in the fallback -> swaps
    //     `<kbd>1</kbd>` and `<kbd>2</kbd>` on `'&rlm;<kbd>1</kbd> and &rlm;<kbd>2</kbd>.'`
    //     (and also on `'مرجع 1<kbd>1</kbd> and عربي 2<kbd>2</kbd>.'` when
    //     level-2 LTR digits are rejected as RTL neighbours), failing
    //     `rlmKbd1.right <= rlmKbdAndLeft + 2.0` and
    //     `rlmKbd2.left >= rlmKbdAndRight - 2.0`;
    // (b) skip placeholder remapping on `'مرجع 12<kbd>1</kbd> مرجع 34<kbd>2</kbd>.'`
    //     -> swaps `<kbd>1</kbd>` and `<kbd>2</kbd>`, failing multi-digit
    //     adjacency.
    testWidgets(
      'keeps separate RTL runs on an LTR line in logical order after digits and RLM marks',
      (WidgetTester tester) async {
        const String separateDigits =
            'مرجع 1[^1] and عربي 2[^2].\n\n[^1]: One\n\n[^2]: Two\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                separateDigits,
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph digRp = _findParagraphContaining(tester, 'and');
        final String digPlain = digRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int d1 = digPlain.indexOf('1');
        final int andStart = digPlain.indexOf('and');
        final int d2 = digPlain.indexOf('2');
        final TextBox d1Box = digRp
            .getBoxesForSelection(
              TextSelection(baseOffset: d1, extentOffset: d1 + 1),
            )
            .first;
        final TextBox andBox = digRp
            .getBoxesForSelection(
              TextSelection(baseOffset: andStart, extentOffset: andStart + 3),
            )
            .first;
        final TextBox d2Box = digRp
            .getBoxesForSelection(
              TextSelection(baseOffset: d2, extentOffset: d2 + 1),
            )
            .first;
        final double d1Left = digRp.localToGlobal(Offset(d1Box.left, 0.0)).dx;
        final double andLeft = digRp.localToGlobal(Offset(andBox.left, 0.0)).dx;
        final double andRight = digRp
            .localToGlobal(Offset(andBox.right, 0.0))
            .dx;
        final double d2Left = digRp.localToGlobal(Offset(d2Box.left, 0.0)).dx;

        final Rect digBadge1 = _textRect(digRp, digPlain, '[1]', 0);
        final Rect digBadge2 = _textRect(digRp, digPlain, '[2]', 0);
        expect(digBadge1.right, lessThanOrEqualTo(d1Left + 2.0));
        expect(digBadge1.right, lessThan(andLeft));
        expect(digBadge2.left, greaterThan(andRight));
        expect(digBadge2.right, lessThanOrEqualTo(d2Left + 2.0));

        const String separateRlm =
            '&rlm;[^1] and &rlm;[^2].\n\n[^1]: One\n\n[^2]: Two\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                separateRlm,
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rlmRp = _findParagraphContaining(tester, 'and');
        final String rlmPlain = rlmRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int rlmAndStart = rlmPlain.indexOf('and');
        final TextBox rlmAndBox = rlmRp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: rlmAndStart,
                extentOffset: rlmAndStart + 3,
              ),
            )
            .first;
        final double rlmAndLeft = rlmRp
            .localToGlobal(Offset(rlmAndBox.left, 0.0))
            .dx;
        final double rlmAndRight = rlmRp
            .localToGlobal(Offset(rlmAndBox.right, 0.0))
            .dx;
        final Rect rlmBadge1 = _textRect(rlmRp, rlmPlain, '[1]', 0);
        final Rect rlmBadge2 = _textRect(rlmRp, rlmPlain, '[2]', 0);
        expect(rlmBadge1.right, lessThanOrEqualTo(rlmAndLeft + 2.0));
        expect(rlmBadge2.left, greaterThanOrEqualTo(rlmAndRight - 2.0));

        const String multiDigitRtl =
            'مرجع 12[^1] مرجع 34[^2].\n\n[^1]: One\n\n[^2]: Two\n';
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  multiDigitRtl,
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph mdRp = _findParagraphContaining(tester, '12');
        final String mdPlain = mdRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int n12 = mdPlain.indexOf('12');
        final int n34 = mdPlain.indexOf('34');
        final double n12LeftLocal = mdRp
            .getBoxesForSelection(
              TextSelection(baseOffset: n12, extentOffset: n12 + 2),
            )
            .map((TextBox b) => b.left)
            .reduce(math.min);
        final double n34LeftLocal = mdRp
            .getBoxesForSelection(
              TextSelection(baseOffset: n34, extentOffset: n34 + 2),
            )
            .map((TextBox b) => b.left)
            .reduce(math.min);
        final double n12Left = mdRp.localToGlobal(Offset(n12LeftLocal, 0.0)).dx;
        final double n34Left = mdRp.localToGlobal(Offset(n34LeftLocal, 0.0)).dx;
        final Rect mdBadge1 = _textRect(mdRp, mdPlain, '[1]', 0);
        final Rect mdBadge2 = _textRect(mdRp, mdPlain, '[2]', 0);
        expect((mdBadge1.right - n12Left).abs(), lessThanOrEqualTo(2.0));
        expect((mdBadge2.right - n34Left).abs(), lessThanOrEqualTo(2.0));
        expect(mdBadge2.right, lessThanOrEqualTo(mdBadge1.left));

        // WidgetSpan variants exercising computeRtlPlaceholderPermutation.
        Rect kbdRect(String label) => tester.getRect(
          find
              .ancestor(of: find.text(label), matching: find.byType(Container))
              .first,
        );

        const String separateDigitsKbd =
            'مرجع 1<kbd>1</kbd> and عربي 2<kbd>2</kbd>.';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                separateDigitsKbd,
                key: UniqueKey(),
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph digKbdRp = _findParagraphContaining(
          tester,
          'and',
        );
        final String digKbdPlain = digKbdRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(digKbdPlain, contains('\uFFFC'));
        expect(debugRtlPlaceholderProbeCount(digKbdRp), greaterThan(0));
        final int kbdD1 = digKbdPlain.indexOf('1');
        final int kbdAndStart = digKbdPlain.indexOf('and');
        final int kbdD2 = digKbdPlain.indexOf('2');
        final TextBox kbdD1Box = digKbdRp
            .getBoxesForSelection(
              TextSelection(baseOffset: kbdD1, extentOffset: kbdD1 + 1),
            )
            .first;
        final TextBox kbdAndBox = digKbdRp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: kbdAndStart,
                extentOffset: kbdAndStart + 3,
              ),
            )
            .first;
        final TextBox kbdD2Box = digKbdRp
            .getBoxesForSelection(
              TextSelection(baseOffset: kbdD2, extentOffset: kbdD2 + 1),
            )
            .first;
        final double kbdD1Left = digKbdRp
            .localToGlobal(Offset(kbdD1Box.left, 0.0))
            .dx;
        final double kbdAndLeft = digKbdRp
            .localToGlobal(Offset(kbdAndBox.left, 0.0))
            .dx;
        final double kbdAndRight = digKbdRp
            .localToGlobal(Offset(kbdAndBox.right, 0.0))
            .dx;
        final double kbdD2Left = digKbdRp
            .localToGlobal(Offset(kbdD2Box.left, 0.0))
            .dx;

        final Rect digKbd1 = kbdRect('1');
        final Rect digKbd2 = kbdRect('2');
        expect(digKbd1.right, lessThanOrEqualTo(kbdD1Left + 2.0));
        expect(digKbd1.right, lessThan(kbdAndLeft));
        expect(digKbd2.left, greaterThan(kbdAndRight));
        expect(digKbd2.right, lessThanOrEqualTo(kbdD2Left + 2.0));

        const String separateRlmKbd =
            '&rlm;<kbd>1</kbd> and &rlm;<kbd>2</kbd>.';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                separateRlmKbd,
                key: UniqueKey(),
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph rlmKbdRp = _findParagraphContaining(
          tester,
          'and',
        );
        final String rlmKbdPlain = rlmKbdRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(rlmKbdPlain, contains('\uFFFC'));
        expect(debugRtlPlaceholderProbeCount(rlmKbdRp), greaterThan(0));
        final int rlmKbdAndStart = rlmKbdPlain.indexOf('and');
        final TextBox rlmKbdAndBox = rlmKbdRp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: rlmKbdAndStart,
                extentOffset: rlmKbdAndStart + 3,
              ),
            )
            .first;
        final double rlmKbdAndLeft = rlmKbdRp
            .localToGlobal(Offset(rlmKbdAndBox.left, 0.0))
            .dx;
        final double rlmKbdAndRight = rlmKbdRp
            .localToGlobal(Offset(rlmKbdAndBox.right, 0.0))
            .dx;
        final Rect rlmKbd1 = kbdRect('1');
        final Rect rlmKbd2 = kbdRect('2');
        expect(rlmKbd1.right, lessThanOrEqualTo(rlmKbdAndLeft + 2.0));
        expect(rlmKbd2.left, greaterThanOrEqualTo(rlmKbdAndRight - 2.0));

        const String multiDigitRtlKbd =
            'مرجع 12<kbd>1</kbd> مرجع 34<kbd>2</kbd>.';
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  multiDigitRtlKbd,
                  key: UniqueKey(),
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph mdKbdRp = _findParagraphContaining(tester, '12');
        final String mdKbdPlain = mdKbdRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(mdKbdPlain, contains('\uFFFC'));
        expect(debugRtlPlaceholderProbeCount(mdKbdRp), greaterThan(0));
        final int kbdN12 = mdKbdPlain.indexOf('12');
        final int kbdN34 = mdKbdPlain.indexOf('34');
        final double kbdN12LeftLocal = mdKbdRp
            .getBoxesForSelection(
              TextSelection(baseOffset: kbdN12, extentOffset: kbdN12 + 2),
            )
            .map((TextBox b) => b.left)
            .reduce(math.min);
        final double kbdN34LeftLocal = mdKbdRp
            .getBoxesForSelection(
              TextSelection(baseOffset: kbdN34, extentOffset: kbdN34 + 2),
            )
            .map((TextBox b) => b.left)
            .reduce(math.min);
        final double kbdN12Left = mdKbdRp
            .localToGlobal(Offset(kbdN12LeftLocal, 0.0))
            .dx;
        final double kbdN34Left = mdKbdRp
            .localToGlobal(Offset(kbdN34LeftLocal, 0.0))
            .dx;
        final Rect mdKbd1 = kbdRect('1');
        final Rect mdKbd2 = kbdRect('2');
        expect((mdKbd1.right - kbdN12Left).abs(), lessThanOrEqualTo(2.0));
        expect((mdKbd2.right - kbdN34Left).abs(), lessThanOrEqualTo(2.0));
        expect(mdKbd2.right, lessThanOrEqualTo(mdKbd1.left));
      },
    );

    // Mutations:
    // (a) omit permutation caching or clear the cache in `markNeedsLayout` ->
    //     relayout with unchanged text/width increments
    //     `debugRtlPlaceholderProbeCount`;
    // (b) omit the `< 2` per-hard-line or LTR early-out -> builds a probe on
    //     LTR or `<br>`-separated single-badge lines;
    // (c) drop `set textAlign` override on `_SafeRenderParagraph` -> dynamic
    //     `TextAlign.center` leaves badges at `TextAlign.start` coordinates;
    // (d) drop backward adjacent-placeholder propagation or L2 fallback
    //     reversal -> `'<kbd>1</kbd><kbd>2</kbd>مرجع.'` or `'<kbd>1</kbd><kbd>2</kbd>'`
    //     swaps `1` and `2`;
    // (e) omit `textScaler: textScaler` on the probe `TextPainter` -> scaled
    //     3-badge wrap at `width: 380.0` stays single-line in the probe and
    //     swaps badge 1 onto line 2.
    testWidgets(
      'caches RTL permutation across unchanged relayouts, skips probe on LTR and single-badge lines, and handles dynamic textAlign and scaled backward chains',
      (WidgetTester tester) async {
        final ValueNotifier<double> width = ValueNotifier<double>(400.0);
        addTearDown(width.dispose);
        const String rtlSource = 'مرجع<kbd>1</kbd> مرجع<kbd>2</kbd>.';
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: ValueListenableBuilder<double>(
                  valueListenable: width,
                  builder: (BuildContext context, double w, Widget? child) =>
                      SizedBox(width: w, child: child),
                  child: const MarkdownView(
                    rtlSource,
                    selectable: false,
                    scrollable: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph cachedRp = _findParagraphContaining(
          tester,
          'مرجع',
        );
        expect(debugRtlPlaceholderProbeCount(cachedRp), 1);

        cachedRp.markNeedsLayout();
        await tester.pump();
        expect(debugRtlPlaceholderProbeCount(cachedRp), 1);

        width.value = 240.0;
        await tester.pump();
        expect(debugRtlPlaceholderProbeCount(cachedRp), 2);

        cachedRp.markNeedsLayout();
        await tester.pump();
        expect(debugRtlPlaceholderProbeCount(cachedRp), 2);

        // In-run footnote references emit zero WidgetSpans and run zero RTL
        // placeholder probes.
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  'مرجع[^1] مرجع[^2].\n\n[^1]: One\n\n[^2]: Two\n',
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          debugRtlPlaceholderProbeCount(
            _findParagraphContaining(tester, 'مرجع'),
          ),
          0,
        );

        // Early-out on pure LTR multi-placeholder paragraph.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'First<kbd>1</kbd> second<kbd>2</kbd>.',
                selectable: false,
                scrollable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          debugRtlPlaceholderProbeCount(
            _findParagraphContaining(tester, 'First'),
          ),
          0,
        );

        // Early-out when hard `<br>` lines each hold at most one placeholder.
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  'مرجع<kbd>1</kbd><br>مرجع<kbd>2</kbd>.',
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          debugRtlPlaceholderProbeCount(
            _findParagraphContaining(tester, 'مرجع'),
          ),
          0,
        );

        // Dynamic `textAlign` update keeps remapped badges aligned.
        final ValueNotifier<TextAlign> align = ValueNotifier<TextAlign>(
          TextAlign.start,
        );
        addTearDown(align.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SizedBox(
                  width: 500.0,
                  child: ValueListenableBuilder<TextAlign>(
                    valueListenable: align,
                    builder: (BuildContext context, TextAlign a, Widget? _) {
                      return MarkdownRichText.rich(
                        const TextSpan(
                          style: TextStyle(fontSize: 16.0),
                          children: <InlineSpan>[
                            TextSpan(text: 'مرجع'),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.baseline,
                              baseline: TextBaseline.alphabetic,
                              child: SizedBox(
                                key: Key('ta-badge-1'),
                                width: 24.0,
                                height: 14.0,
                              ),
                            ),
                            TextSpan(text: ' مرجع'),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.baseline,
                              baseline: TextBaseline.alphabetic,
                              child: SizedBox(
                                key: Key('ta-badge-2'),
                                width: 24.0,
                                height: 14.0,
                              ),
                            ),
                            TextSpan(text: '.'),
                          ],
                        ),
                        textAlign: a,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final double startLeft = tester
            .getRect(find.byKey(const Key('ta-badge-1')))
            .left;
        align.value = TextAlign.center;
        await tester.pump();

        final RenderParagraph alignRp = _findParagraphContaining(
          tester,
          'مرجع',
        );
        final String alignPlain = alignRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int aW1 = alignPlain.indexOf('مرجع');
        final int aW2 = alignPlain.indexOf('مرجع', aW1 + 4);
        final double aW1Left = alignRp
            .localToGlobal(
              Offset(
                alignRp
                    .getBoxesForSelection(
                      TextSelection(baseOffset: aW1, extentOffset: aW1 + 4),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        final double aW2Left = alignRp
            .localToGlobal(
              Offset(
                alignRp
                    .getBoxesForSelection(
                      TextSelection(baseOffset: aW2, extentOffset: aW2 + 4),
                    )
                    .first
                    .left,
                0.0,
              ),
            )
            .dx;
        final Rect centered1 = tester.getRect(
          find.byKey(const Key('ta-badge-1')),
        );
        final Rect centered2 = tester.getRect(
          find.byKey(const Key('ta-badge-2')),
        );
        expect(centered1.left, lessThan(startLeft - 40.0));
        expect((centered1.right - aW1Left).abs(), lessThanOrEqualTo(2.0));
        expect((centered2.right - aW2Left).abs(), lessThanOrEqualTo(2.0));

        // Backward adjacent propagation under non-unit `textScaler`.
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                final MediaQueryData mq = MediaQuery.of(context);
                return MediaQuery(
                  data: mq.copyWith(textScaler: const TextScaler.linear(1.5)),
                  child: const Directionality(
                    textDirection: TextDirection.rtl,
                    child: Scaffold(
                      body: MarkdownView(
                        '<kbd>1</kbd><kbd>2</kbd>مرجع.',
                        selectable: false,
                        scrollable: false,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump();

        final RenderParagraph backRp = _findParagraphContaining(tester, 'مرجع');
        final String backPlain = backRp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int backWord = backPlain.indexOf('مرجع');
        final double backWordRight = backRp
            .localToGlobal(
              Offset(
                backRp
                    .getBoxesForSelection(
                      TextSelection(
                        baseOffset: backWord,
                        extentOffset: backWord + 4,
                      ),
                    )
                    .first
                    .right,
                0.0,
              ),
            )
            .dx;
        final Rect backBadge1 = tester.getRect(find.text('1'));
        final Rect backBadge2 = tester.getRect(find.text('2'));
        expect(backBadge2.left, greaterThanOrEqualTo(backWordRight - 2.0));
        expect(backBadge1.left, greaterThanOrEqualTo(backBadge2.right - 2.0));

        // Standalone RTL placeholders with no visible glyphs exercise the
        // UAX #9 L2 fallback reversal directly.
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: MarkdownView(
                  '<kbd>1</kbd><kbd>2</kbd>',
                  selectable: false,
                  scrollable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final Rect fallbackBadge1 = tester.getRect(find.text('1'));
        final Rect fallbackBadge2 = tester.getRect(find.text('2'));
        expect(
          fallbackBadge1.left,
          greaterThanOrEqualTo(fallbackBadge2.right - 2.0),
        );

        // Non-unit `textScaler` line wrap (fits on one line at 1.0x = 330 px,
        // wraps onto two lines at 1.5x = 276 px + 150 px).
        await tester.pumpWidget(
          const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SizedBox(
                  width: 380.0,
                  child: MarkdownRichText.rich(
                    TextSpan(
                      style: TextStyle(fontSize: 16.0),
                      children: <InlineSpan>[
                        TextSpan(text: 'مرجع'),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: SizedBox(
                            key: Key('scaled-badge-1'),
                            width: 20.0,
                            height: 14.0,
                          ),
                        ),
                        TextSpan(text: ' مرجع'),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: SizedBox(
                            key: Key('scaled-badge-2'),
                            width: 20.0,
                            height: 14.0,
                          ),
                        ),
                        TextSpan(text: ' مرجع'),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: SizedBox(
                            key: Key('scaled-badge-3'),
                            width: 20.0,
                            height: 14.0,
                          ),
                        ),
                        TextSpan(text: '.'),
                      ],
                    ),
                    textScaler: TextScaler.linear(1.5),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final Rect scaledB1 = tester.getRect(
          find.byKey(const Key('scaled-badge-1')),
        );
        final Rect scaledB2 = tester.getRect(
          find.byKey(const Key('scaled-badge-2')),
        );
        final Rect scaledB3 = tester.getRect(
          find.byKey(const Key('scaled-badge-3')),
        );
        expect((scaledB1.top - scaledB2.top).abs(), lessThan(4.0));
        expect(scaledB3.top, greaterThan(scaledB1.bottom - 2.0));
        expect(scaledB2.right, lessThanOrEqualTo(scaledB1.left));
      },
    );
  });

  group('<cite> and <dfn> inline italic parity', () {
    // Mutations:
    // (a) omit `'cite'` / `'dfn'` from `parseRawInlineDirective` -> `c` and `d`
    //     draw upright in `paragraph-phrasing` while italic in `block-phrasing`;
    // (b) alias `'cite'` to `closeEmphasis` -> `<em>a </cite> b</em>` draws
    //     `b` upright.
    testWidgets(
      'matches paragraph and HTML block italic styling across default, engine, and github options',
      (WidgetTester tester) async {
        final String paragraphCase = _extractHtmlTagSetCase(
          'paragraph-phrasing',
        );
        final String blockCase = _extractHtmlTagSetCase('block-phrasing');

        const List<(MarkdownOptions, bool)> optionCases =
            <(MarkdownOptions, bool)>[
              (MarkdownOptions(), true),
              (
                MarkdownOptions(
                  resolveHtml: true,
                  htmlTagSet: MarkdownHtmlTagSet.engine,
                ),
                true,
              ),
              (MarkdownOptions.github(), false),
            ];
        for (final (MarkdownOptions options, bool expectItalic)
            in optionCases) {
          for (final String source in <String>[paragraphCase, blockCase]) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    source,
                    options: options,
                    selectable: false,
                  ),
                ),
              ),
            );
            await tester.pump();

            final FontStyle? cStyle = _effectiveStyleOf(tester, 'c')?.fontStyle;
            final FontStyle? dStyle = _effectiveStyleOf(tester, 'd')?.fontStyle;
            if (expectItalic) {
              expect(cStyle, FontStyle.italic, reason: '$options / $source');
              expect(dStyle, FontStyle.italic, reason: '$options / $source');
            } else {
              expect(
                cStyle,
                isNot(FontStyle.italic),
                reason: '$options / $source',
              );
              expect(
                dStyle,
                isNot(FontStyle.italic),
                reason: '$options / $source',
              );
            }
          }
        }
      },
    );

    testWidgets(
      'closing </cite> or </dfn> closes only its own tag and preserves <em>',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '<em>a </cite> beta</em>\n\n'
                '<em>a <cite>mid</cite> gamma</em>\n\n'
                '<cite>a </dfn> delta</cite>\n',
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(_effectiveStyleOf(tester, 'beta')?.fontStyle, FontStyle.italic);
        expect(_effectiveStyleOf(tester, 'gamma')?.fontStyle, FontStyle.italic);
        expect(_effectiveStyleOf(tester, 'delta')?.fontStyle, FontStyle.italic);
      },
    );
  });

  group('raw style tags in one sibling list', () {
    // Mutation: the style stack decides pops itself and pops the top. The
    // `</b>` then closes the `<i>` opened after it, so `z` draws bold and
    // upright.
    testWidgets('a closing tag closes the latest open tag of its own kind', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              '<b>x<i>y</b>z</i>\n',
              options: MarkdownOptions(),
              selectable: false,
            ),
          ),
        ),
      );
      await tester.pump();

      final TextStyle? x = _effectiveStyleOf(tester, 'x');
      final TextStyle? y = _effectiveStyleOf(tester, 'y');
      final TextStyle? z = _effectiveStyleOf(tester, 'z');
      expect(x?.fontWeight, FontWeight.w700);
      expect(x?.fontStyle, isNot(FontStyle.italic));
      expect(y?.fontWeight, FontWeight.w700);
      expect(y?.fontStyle, FontStyle.italic);
      expect(z?.fontWeight, isNot(FontWeight.w700));
      expect(z?.fontStyle, FontStyle.italic);
    });
  });

  group('inline whitespace collapse and find highlight alignment', () {
    // Mutations:
    // (a) omit `spaceBeforeDroppedHtml` in `inline_renderer.dart` -> leaf text
    //     keeps `'Inline  and'`;
    // (b) omit matching collapse in `rendered_text.dart` ->
    //     `alignLeavesToRenderedText` returns null and `find` paints nothing.
    testWidgets(
      'collapses spaces around dropped inline HTML and paints find highlights',
      (WidgetTester tester) async {
        final String fixture = _readCorpus(
          'github/inputs/inline-pi-decl-cdata.md',
        );
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                controller: controller,
                theme: const MarkdownThemeData.light().copyWith(
                  findMatchColor: _matchColor,
                  currentFindMatchColor: _currentColor,
                ),
                selectable: false,
              ),
            ),
          ),
        );
        await _settle(tester);

        expect(
          _leafTexts(tester),
          contains('Inline and and in one paragraph.'),
        );

        final List<MarkdownTextMatch> matches = controller.find(
          'in one paragraph.',
        );
        expect(matches, hasLength(1));
        controller.setHighlights(matches);
        await _settle(tester);
        expect(_paintedHighlights(tester)[_matchColor], <String>[
          'in one paragraph.',
        ]);
      },
    );

    // Mutations:
    // (a) omit `DrawnInline` collapsing in `buildFastSimpleInlineSpan` or
    //     `_buildInline` -> leaf text keeps `'\n break.'` or `'keep  two'`;
    // (b) omit matching collapse in `rendered_text.dart` -> `find('break.')`
    //     fails to align and paints nothing.
    testWidgets(
      'strips leading spaces after <br> across fast and rich paths and collapses plain double spaces',
      (WidgetTester tester) async {
        final MarkdownController fastController = MarkdownController();
        addTearDown(fastController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'Line with<br> break.\n\nkeep  two\n',
                controller: fastController,
                theme: const MarkdownThemeData.light().copyWith(
                  findMatchColor: _matchColor,
                  currentFindMatchColor: _currentColor,
                ),
                selectable: false,
              ),
            ),
          ),
        );
        await _settle(tester);

        final List<String> fastLeaves = _leafTexts(tester);
        expect(fastLeaves, contains('Line with\nbreak.'));
        expect(fastLeaves, contains('keep two'));

        final List<MarkdownTextMatch> fastBreak = fastController.find('break.');
        expect(fastBreak, hasLength(1));
        fastController.setHighlights(fastBreak);
        await _settle(tester);
        expect(_paintedHighlights(tester)[_matchColor], <String>['break.']);

        final String commentFixture = _readCorpus(
          'github/inputs/comment-extensions-alerts-math-details-kbd.md',
        );
        final MarkdownController richController = MarkdownController();
        addTearDown(richController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                commentFixture,
                options: const MarkdownOptions.githubComment(),
                controller: richController,
                theme: const MarkdownThemeData.light().copyWith(
                  findMatchColor: _matchColor,
                  currentFindMatchColor: _currentColor,
                ),
                selectable: false,
              ),
            ),
          ),
        );
        await _settle(tester);

        final List<String> richLeaves = _leafTexts(tester);
        expect(
          richLeaves.any((String t) => t.endsWith(', and\nbreak.')),
          isTrue,
          reason: 'Expected collapsed break leaf in $richLeaves',
        );
        expect(richLeaves.any((String t) => t.contains('\n break.')), isFalse);

        final List<MarkdownTextMatch> richBreak = richController.find('break.');
        expect(richBreak, hasLength(1));
        richController.setHighlights(richBreak);
        await _settle(tester);
        expect(_paintedHighlights(tester)[_matchColor], <String>['break.']);
      },
    );

    // Mutations:
    // (a) fail to isolate paired raw `<sup>`/`<sub>`/`<abbr title="...">` as
    //     widget atoms in `rendered_text.dart` -> `alignLeavesToRenderedText`
    //     returns null and `setHighlights` paints nothing on `'tail'`;
    // (b) isolate `<kbd>` at `kbdDepth >= 2` in `rendered_text.dart` ->
    //     `renderedTextOf` diverges from the Flutter `<kbd>` leaf `'a\ntail'`;
    // (c) collapse non-breaking space or strip `CodeSpanNode.literal` spaces
    //     in `DrawnInline` -> NBSP or code-span leading spaces disappear from
    //     `_leafTexts`.
    testWidgets(
      'aligns find highlights across raw sup/sub/titled abbr, depth-2 kbd, code spans after breaks, and NBSP',
      (WidgetTester tester) async {
        for (final String source in const <String>[
          'a <sup>1\t</sup> tail',
          'a <sup>x<br></sup> tail',
          'a <sub>1 </sub> tail',
          'a <abbr title="Hypertext">H </abbr> tail',
        ]) {
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  source,
                  controller: controller,
                  theme: const MarkdownThemeData.light().copyWith(
                    findMatchColor: _matchColor,
                    currentFindMatchColor: _currentColor,
                  ),
                  selectable: false,
                ),
              ),
            ),
          );
          await _settle(tester);

          final List<MarkdownTextMatch> matches = controller.find('tail');
          expect(matches, hasLength(1), reason: source);
          controller.setHighlights(matches);
          await _settle(tester);
          expect(_paintedHighlights(tester)[_matchColor], <String>[
            'tail',
          ], reason: source);
        }

        const String depth2Kbd = '<kbd><kbd>a<br><kbd> tail</kbd></kbd></kbd>';
        final MarkdownDocument kbdDoc = const MarkdownEngine().parse(
          depth2Kbd,
          options: const MarkdownOptions.github(),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.document(document: kbdDoc, selectable: false),
            ),
          ),
        );
        await tester.pump();
        final String kbdRendered = kbdDoc
            .renderedTextOf(kbdDoc.blocks.single)
            .text;
        expect(kbdRendered, 'a\ntail');
        expect(_leafTexts(tester), contains('a\ntail'));
        expect(
          alignLeavesToRenderedText(kbdRendered, const <String>['a\ntail']),
          isNotNull,
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                'a<br>\u00A0nb\n\na<br>`  code`\n\na <!--c-->`  code`\n',
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final List<String> preservedLeaves = _leafTexts(tester);
        expect(preservedLeaves, contains('a\n\u00A0nb'));
        expect(preservedLeaves, contains('a\n  code'));
        expect(preservedLeaves, contains('a   code'));
      },
    );
  });
}
