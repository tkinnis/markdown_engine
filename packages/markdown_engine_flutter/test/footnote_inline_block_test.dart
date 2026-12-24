import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui show LineMetrics, TextBox;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownBlockLinkTarget;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        FastTextChrome,
        MarkdownHorizontalOverflowBox,
        MarkdownTextLeaf,
        RenderHorizontalOverflowBox,
        markdownTextLayoutOf;
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show MarkdownFlowPadding, RenderMarkdownFlowPadding;
import 'package:markdown_engine_flutter/src/flow_transparent.dart'
    show isFlowTransparent;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineRunTables;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show alignLeavesToRenderedText, markdownPlaceholderCharacter;
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show
        FirstChildBaselineColumn,
        MarkdownRowPadding,
        RenderMarkdownItemRow,
        markdownDryLastBaselineOf,
        markdownLastBaselineOf;

import 'support/png_data_url.dart';

const String _arrow = '↩';

const MarkdownEngine _engine = MarkdownEngine();

/// The Chrome measurements of GitHub's footnote markup under its stylesheet.
final Map<String, Object?> _fixture = () {
  const String fromPackage =
      'test/fixtures/chrome/footnote_inline_block_chrome.json';
  File file = File(fromPackage);
  if (!file.existsSync()) {
    file = File('packages/markdown_engine_flutter/$fromPackage');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}();

Map<String, Object?> _case(String name) => (_fixture['cases']! as List<Object?>)
    .cast<Map<String, Object?>>()
    .singleWhere((Map<String, Object?> c) => c['name'] == name);

/// A rectangle of [name] in the case [c]: `boxes` or `texts`.
Rect _fx(Map<String, Object?> c, String kind, String name) {
  final List<Object?> r =
      (c[kind]! as Map<String, Object?>)[name]! as List<Object?>;
  final List<double> v = <double>[
    for (final Object? n in r) (n! as num).toDouble(),
  ];
  return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
}

const double _footnoteScale = 0.75;

/// The fixture's type: Ahem, a 16-px body, 12-px notes, its line height.
MarkdownThemeData _theme({Color? match, Color? current}) =>
    const MarkdownThemeData.light().copyWith(
      fontFamily: 'Ahem',
      codeFontFamily: 'Ahem',
      fontSize: 16.0,
      lineHeight: 1.55,
      findMatchColor: match,
      currentFindMatchColor: current,
      blockMetrics: const MarkdownBlockMetrics(
        footnoteFontScale: _footnoteScale,
      ),
    );

Future<void> _pump(
  WidgetTester tester,
  String source, {
  MarkdownController? controller,
  MarkdownThemeData? theme,
  FocusNode? focusNode,
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
  MarkdownOptions? options,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  double? width,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width ?? (_fixture['columnWidthPx']! as num).toDouble(),
            height: 1000.0,
            child: MarkdownView(
              source,
              key: UniqueKey(),
              theme: theme ?? _theme(),
              controller: controller,
              focusNode: focusNode,
              renderOptions: renderOptions,
              options: options,
              delegates: delegates,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

List<MarkdownTextLeaf> _leaves(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<MarkdownTextLeaf>()
        .where((MarkdownTextLeaf l) => l.isContentLeaf)
        .toList();

MarkdownTextLeaf _leafOf(WidgetTester tester, String text) =>
    _leaves(tester).singleWhere((MarkdownTextLeaf l) => l.leafText == text);

MarkdownTextLeaf _leafHolding(WidgetTester tester, String text) =>
    _leaves(tester)
        .singleWhere((MarkdownTextLeaf l) => l.leafText.contains(text));

/// The global rectangle of the glyph at [offset] of [leaf].
Rect _glyph(MarkdownTextLeaf leaf, int offset) {
  final Rect local = leaf.textRangeRect(offset, offset + 1)!;
  return local.shift(leaf.leafBox.localToGlobal(Offset.zero));
}

/// The paragraph whose text holds the back-link arrow.
RenderParagraph _arrowParagraph(WidgetTester tester) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<RenderParagraph>()
        .singleWhere(
          (RenderParagraph rp) => rp.text
              .toPlainText(includeSemanticsLabels: false)
              .contains(_arrow),
        );

/// The global rectangle of the back-link arrow.
Rect _arrowRect(WidgetTester tester) {
  final RenderParagraph rp = _arrowParagraph(tester);
  final int at = rp.text
      .toPlainText(includeSemanticsLabels: false)
      .indexOf(_arrow);
  final List<ui.TextBox> boxes = rp.getBoxesForSelection(
    TextSelection(baseOffset: at, extentOffset: at + 1),
  );
  return boxes.first.toRect().shift(rp.localToGlobal(Offset.zero));
}

Rect _globalRect(RenderBox box) => box.localToGlobal(Offset.zero) & box.size;

/// The global rectangles of the lists [paragraph] draws as inline boxes, in
/// placeholder order.
///
/// Each placeholder holds a chain of one-child boxes down to the inline
/// block, which places its list below its top margin: the list is the first
/// box of the chain laid out below its parent's top.
List<Rect> _inlineLists(RenderObject paragraph) {
  final List<Rect> out = <Rect>[];
  paragraph.visitChildren((RenderObject placeholder) {
    RenderObject current = placeholder;
    while (true) {
      final List<RenderObject> children = <RenderObject>[];
      current.visitChildren(children.add);
      expect(children, hasLength(1));
      final RenderBox child = children.single as RenderBox;
      final ParentData? data = child.parentData;
      if (data is BoxParentData && data.offset.dy > 0.0) {
        out.add(_globalRect(child));
        break;
      }
      current = child;
    }
  });
  return out;
}

/// Whether [ro] lies inside the placeholder of a paragraph.
bool _insidePlaceholder(RenderObject ro) {
  for (RenderObject? p = ro.parent; p != null; p = p.parent) {
    if (p is RenderParagraph) {
      return true;
    }
  }
  return false;
}

/// Whether [ro] lies inside [ancestor].
bool _inside(RenderObject ro, RenderObject ancestor) {
  for (RenderObject? p = ro.parent; p != null; p = p.parent) {
    if (identical(p, ancestor)) {
      return true;
    }
  }
  return false;
}

/// The paragraph whose placeholder holds [ro], the nearest one around it.
RenderParagraph _placeholderParagraphOf(RenderObject ro) {
  for (RenderObject? p = ro.parent; p != null; p = p.parent) {
    if (p is RenderParagraph) {
      return p;
    }
  }
  throw StateError('$ro lies in no placeholder');
}

String? _copied;

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          _copied =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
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

Future<String> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  return _copy(tester, focus);
}

Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(from);
  await tester.pump();
  await g.moveTo(to);
  await tester.pump();
  await g.up();
  await tester.pump();
}

List<String> _semanticsLabels(WidgetTester tester) {
  final List<String> labels = <String>[];
  bool visit(SemanticsNode node) {
    if (node.label.isNotEmpty) {
      labels.add(node.label);
    }
    node.visitChildren(visit);
    return true;
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return labels;
}

String _renderedFootnotes(String source) {
  final MarkdownDocument doc = _engine.parse(source);
  return doc
      .renderedTextOf(doc.blocks.whereType<FootnoteSectionNode>().single)
      .text;
}

void main() {
  test('the fixture is the type these tests render', () {
    final MarkdownThemeData theme = _theme();
    expect(_fixture['fontFamily'], theme.fontFamily);
    expect(_fixture['bodyFontSizePx'], theme.fontSize);
    expect(_fixture['footnoteFontSizePx'], theme.fontSize * _footnoteScale);
    expect(_fixture['lineHeight'], theme.lineHeight);
  });

  group('footnote bullet lists as inline boxes against Chrome', () {
    // Mutations: build a bullet list in a footnote as a block
    // (isFootnoteInlineBlockList ignored); report the first baseline from
    // the inline box.
    testWidgets(
      'a nested list starts on its parent item text line, adjacent lists sit side by side, and the back-link follows the last box after one space',
      (WidgetTester tester) async {
        final Map<String, Object?> c = _case('nested_and_adjacent');
        await _pump(tester, c['markdown']! as String);

        final MarkdownTextLeaf itemA = _leafHolding(tester, 'a');
        expect(itemA.leafText, 'a$markdownPlaceholderCharacter');
        final Rect a = _glyph(itemA, 0);
        final Rect b = _glyph(_leafOf(tester, 'b'), 0);
        final Rect cGlyph = _glyph(_leafOf(tester, 'c'), 0);
        final Rect arrow = _arrowRect(tester);
        final List<Rect> outer = _inlineLists(_arrowParagraph(tester));
        expect(outer, hasLength(2));
        final List<Rect> nested = _inlineLists(itemA as RenderObject);
        expect(nested, hasLength(1));

        final Rect fxA = _fx(c, 'texts', 'itemA');
        final Rect fxB = _fx(c, 'texts', 'itemB');
        final Rect fxC = _fx(c, 'texts', 'itemC');
        final Rect fxOuter = _fx(c, 'boxes', 'outerList');
        final Rect fxNested = _fx(c, 'boxes', 'nestedList');
        final Rect fxAdjacent = _fx(c, 'boxes', 'adjacentList');
        final Rect fxBack = _fx(c, 'boxes', 'backLink');

        // Horizontal: each box or the back-link starts one space after what
        // it follows.
        expect(
          nested.single.left - a.right,
          closeTo(fxNested.left - fxA.right, 1.0),
        );
        expect(
          outer[1].left - outer[0].right,
          closeTo(fxAdjacent.left - fxOuter.right, 1.0),
        );
        expect(
          arrow.left - outer[1].right,
          closeTo(fxBack.left - fxAdjacent.right, 1.0),
        );
        // Vertical: every item's text and the back-link share one line, and
        // the boxes after the first start lower by their top margin.
        expect(b.top - a.top, closeTo(fxB.top - fxA.top, 1.0));
        expect(cGlyph.top - a.top, closeTo(fxC.top - fxA.top, 1.0));
        expect(arrow.top - cGlyph.top, closeTo(fxBack.top - fxC.top, 1.0));
        expect(
          nested.single.top - outer[0].top,
          closeTo(fxNested.top - fxOuter.top, 1.0),
        );
        expect(
          outer[1].top - outer[0].top,
          closeTo(fxAdjacent.top - fxOuter.top, 1.0),
        );
      },
    );

    testWidgets(
      'the back-link follows a two-item list on its last line, one space after the box',
      (WidgetTester tester) async {
        final Map<String, Object?> c = _case('two_items');
        await _pump(tester, c['markdown']! as String);

        final Rect a = _glyph(_leafOf(tester, 'a'), 0);
        final Rect b = _glyph(_leafOf(tester, 'b'), 0);
        final Rect arrow = _arrowRect(tester);
        final Rect list = _inlineLists(_arrowParagraph(tester)).single;
        final Rect fxA = _fx(c, 'texts', 'itemA');
        final Rect fxB = _fx(c, 'texts', 'itemB');
        final Rect fxList = _fx(c, 'boxes', 'list');
        final Rect fxBack = _fx(c, 'boxes', 'backLink');

        expect(b.top - a.top, greaterThan(0.0));
        expect(arrow.top - b.top, closeTo(fxBack.top - fxB.top, 1.0));
        expect(
          arrow.left - list.right,
          closeTo(fxBack.left - fxList.right, 1.0),
        );
        expect(list.top - a.top, closeTo(fxList.top - fxA.top, 1.0));
      },
    );

    testWidgets(
      'a list as wide as the column puts the back-link at the start of the next line',
      (WidgetTester tester) async {
        final Map<String, Object?> c = _case('wrapping_item');
        await _pump(tester, c['markdown']! as String);

        final RenderParagraph group = _arrowParagraph(tester);
        final Rect body = _globalRect(group);
        final Rect list = _inlineLists(group).single;
        final Rect arrow = _arrowRect(tester);
        final Rect fxDefinition = _fx(c, 'boxes', 'definition');
        final Rect fxList = _fx(c, 'boxes', 'list');
        final Rect fxBack = _fx(c, 'boxes', 'backLink');

        expect(fxList.width, fxDefinition.width);
        expect(list.width, closeTo(body.width, 1.0));
        expect(
          arrow.left - body.left,
          closeTo(fxBack.left - fxDefinition.left, 1.0),
        );
        expect(fxBack.top, greaterThanOrEqualTo(fxList.bottom));
        expect(arrow.top, greaterThanOrEqualTo(list.bottom - 1.0));
      },
    );

    testWidgets(
      'a list inside a quote is an inline box and the back-link takes its own line after the quote',
      (WidgetTester tester) async {
        final Map<String, Object?> c = _case('quote_holding_list');
        await _pump(tester, c['markdown']! as String);

        final MarkdownTextLeaf q = _leafOf(tester, 'q');
        expect(_insidePlaceholder(q as RenderObject), isTrue);
        final RenderParagraph line = _arrowParagraph(tester);
        final Rect arrow = _arrowRect(tester);
        final Rect fxDefinition = _fx(c, 'boxes', 'definition');
        final Rect fxQuote = _fx(c, 'boxes', 'quote');
        final Rect fxBack = _fx(c, 'boxes', 'backLink');

        expect(
          arrow.left - _globalRect(line).left,
          closeTo(fxBack.left - fxDefinition.left, 1.0),
        );
        expect(fxBack.top, greaterThanOrEqualTo(fxQuote.bottom));
        expect(arrow.top, greaterThan(_glyph(q, 0).bottom));
      },
    );
  });

  group('find, copy and the separators', () {
    // Guard: red only if the group is built outside a placeholder the find
    // target walk can descend.
    testWidgets(
      'a find for an item inside a nested inline box paints its glyph',
      (WidgetTester tester) async {
        const Color match = Color(0xFF00CC44);
        const Color current = Color(0xFFCC4400);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await _pump(
          tester,
          _case('nested_and_adjacent')['markdown']! as String,
          controller: controller,
          theme: _theme(match: match, current: current),
        );
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        expect(_insidePlaceholder(b as RenderObject), isTrue);
        final List<MarkdownTextMatch> matches = controller.find('b');
        expect(matches, hasLength(1));
        controller.setHighlights(matches);
        await tester.pump();
        expect(b.debugFindFillAt(0), match);
        expect(
          b.debugFindTextColorAt(0),
          markdownTextOnFill(fill: match, surface: const Color(0xFFFFFFFF)),
        );
      },
    );

    // Mutation: append the nested selectables after their paragraph's
    // pieces in place of placing them with placeNestedPieces.
    testWidgets(
      'a rendered drag from inside an item to the back-link copies the rendered slice',
      (WidgetTester tester) async {
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await _pump(
          tester,
          _case('two_items')['markdown']! as String,
          focusNode: focus,
          renderOptions: const MarkdownRenderOptions(
            copyTextStyle: MarkdownTextStyle.rendered,
          ),
        );
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        final Rect arrow = _arrowRect(tester);
        await _drag(
          tester,
          _glyph(b, 0).centerLeft + const Offset(1, 0),
          arrow.centerRight + const Offset(6, 0),
        );
        expect(await _copy(tester, focus), 'b\n$_arrow');
      },
    );

    // Mutation: write the separator as a plain TextSpan(' ') without
    // insertUnit.
    testWidgets(
      'the separators are inserted units: in the layout text and its inserted offsets, and in no leaf text, copy, find text, rendered alignment or semantics label',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        _mockClipboard();
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        final String source = _case('two_items')['markdown']! as String;
        final String rendered = _renderedFootnotes(source);
        expect(rendered, 'a\nb\n$_arrow');

        await _pump(tester, source, controller: controller, focusNode: focus);
        final MarkdownTextLeaf group = _leafHolding(tester, _arrow);
        expect(group.leafText, '$markdownPlaceholderCharacter$_arrow');
        final RenderParagraph rp = _arrowParagraph(tester);
        final String layout = rp.text.toPlainText(
          includeSemanticsLabels: false,
        );
        expect(layout, '$markdownPlaceholderCharacter $_arrow');
        final InlineRunTables tables =
            (group as dynamic).tables as InlineRunTables;
        expect(tables.insertedOffsets, <int>[
          for (int i = 0; i < layout.length; i++)
            if (layout[i] == ' ') i,
        ]);
        // The leaves in reading order: the nested items' text, then the
        // group's own text after its placeholder.
        expect(
          alignLeavesToRenderedText(rendered, <String>[
            _leafOf(tester, 'a').leafText,
            _leafOf(tester, 'b').leafText,
            group.leafText,
          ]),
          isNotNull,
        );
        final String findText = controller.findTextOf(
          controller.find('b').single.blockId,
        )!;
        expect(findText, contains('a\nb'));
        expect(findText, isNot(contains(' ')));
        expect(controller.find(' '), isEmpty);
        for (final String label in _semanticsLabels(tester)) {
          expect(label, isNot(startsWith(' ')), reason: label);
          expect(label, isNot(endsWith(' ')), reason: label);
          expect(label.trim(), isNotEmpty, reason: label);
        }
        // Source copy writes the definition's number before its body and
        // leaves the back-links out.
        expect(await _selectAllCopy(tester, focus), 'Ref[1]\n\n1. a\nb');
        semantics.dispose();

        await _pump(
          tester,
          source,
          focusNode: focus,
          renderOptions: const MarkdownRenderOptions(
            copyTextStyle: MarkdownTextStyle.rendered,
          ),
        );
        expect(await _selectAllCopy(tester, focus), 'Ref[1]\n\n$rendered');
      },
    );
  });

  group('lists that stay blocks', () {
    // Mutation: join a loose item's paragraph to the list after it.
    testWidgets(
      'a loose item draws its paragraph as a block and the nested list below it',
      (WidgetTester tester) async {
        await _pump(tester, 'Ref[^1]\n\n[^1]: - a\n\n      - b\n');
        final MarkdownTextLeaf a = _leafOf(tester, 'a');
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        expect(_glyph(b, 0).top, greaterThanOrEqualTo(_glyph(a, 0).bottom));
        expect(_insidePlaceholder(b as RenderObject), isTrue);
      },
    );

    // Mutation: isFootnoteInlineBlockList true for an ordered list.
    testWidgets(
      'an ordered list in a footnote is a block and the back-link takes its own line',
      (WidgetTester tester) async {
        await _pump(tester, 'Ref[^1]\n\n[^1]: 1. a\n    2. b\n');
        final MarkdownTextLeaf a = _leafOf(tester, 'a');
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        expect(_insidePlaceholder(a as RenderObject), isFalse);
        expect(_insidePlaceholder(b as RenderObject), isFalse);
        final Rect arrow = _arrowRect(tester);
        expect(arrow.top, greaterThanOrEqualTo(_glyph(b, 0).bottom));
        expect(
          arrow.left - _globalRect(_arrowParagraph(tester)).left,
          closeTo(0.0, 0.5),
        );
      },
    );
  });

  group('lists nested three or more deep', () {
    const String deep =
        'Ref[^1]\n\n[^1]: - aa\n      - bb\n        - cc\n          - dd\n';

    // Mutations: build the list with the branch's nested inset memo; answer
    // the box's intrinsic width with the required width; drop the last
    // baseline of the box.
    testWidgets(
      'a deep list starts each nested list on its parent item line and is as wide as its text',
      (WidgetTester tester) async {
        await _pump(tester, deep);
        final List<MarkdownTextLeaf> leaves = <MarkdownTextLeaf>[
          for (final String text in <String>['aa', 'bb', 'cc'])
            _leafHolding(tester, text),
          _leafOf(tester, 'dd'),
        ];
        for (int i = 1; i < leaves.length; i++) {
          final RenderBox outer = leaves[i - 1].leafBox;
          final RenderBox inner = leaves[i].leafBox;
          expect(
            _placeholderParagraphOf(leaves[i] as RenderObject),
            same(outer),
          );
          expect(
            _glyph(leaves[i], 0).top,
            closeTo(_glyph(leaves[0], 0).top, 1.0),
            reason: 'level $i',
          );
          expect(
            _glyph(leaves[i], 0).left,
            greaterThan(_glyph(leaves[i - 1], 1).right),
            reason: 'level $i',
          );
          expect(inner.size.width, lessThan(outer.size.width));
        }
        expect(_arrowRect(tester).top, closeTo(_glyph(leaves[3], 0).top, 1.0));
        final Iterable<RenderHorizontalOverflowBox> boxes = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        for (final RenderHorizontalOverflowBox box in boxes) {
          expect(box.isOverflowing, isFalse);
        }
      },
    );

    // Mutations: never scroll an inline list (its deepest text falls below
    // the least width); let the lists inside decide again (more than one box
    // scrolls).
    testWidgets(
      'a deep list with long text in a narrow column scrolls in one box, and its deepest text keeps the least nested width',
      (WidgetTester tester) async {
        await _pump(
          tester,
          deep.replaceFirst('dd', 'dd ${'word ' * 30}'.trimRight()),
          width: 220.0,
        );
        final List<RenderHorizontalOverflowBox> scrolling = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox box) => box.isOverflowing)
            .toList();
        expect(scrolling, hasLength(1));
        final MarkdownTextLeaf dd = _leafHolding(tester, 'dd');
        expect(dd.leafBox.size.width, greaterThanOrEqualTo(150.0));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a deep inline list reports its content width as its intrinsic width rather than its required width',
      (WidgetTester tester) async {
        // 4 bullet levels * (18 + 8) = 104 px gutters; minContentW = 12 * 16 =
        // 192 -> requiredWidth = 104 + 192 = 296.
        // Content width: 104 + 11 chars ('aa ', 'bb ', 'cc ', 'dd') * 12.25
        // (12 px Ahem + 0.25 px Material letter spacing) = 104 + 134.75 =
        // 238.75 px, so the back-link sits one space (12.25 px) after 'dd'.
        await _pump(tester, deep);
        final RenderParagraph group = _arrowParagraph(tester);
        final RenderHorizontalOverflowBox overflowBox = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere((RenderHorizontalOverflowBox b) => _inside(b, group));
        expect(
          overflowBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(238.75, 2.0),
        );
        expect(overflowBox.size.width, closeTo(238.75, 2.0));
        expect(
          _arrowRect(tester).left - _glyph(_leafOf(tester, 'dd'), 1).right,
          closeTo(12.25, 1.0),
        );
      },
    );

    testWidgets(
      'a deep inline list in a non-overflowing footnote scrolls at requiredWidth rather than collapsing or expanding to max-content width',
      (WidgetTester tester) async {
        // Footnote gutter = 24 + 8 = 32, minContentW = 12 * 16 = 192 ->
        // FootnoteDefinitionNode triggerWidth = 32 + 192 = 224 <= 240, so the
        // footnote keeps its width and hands 240 - 32 = 208 px to its body.
        // 4 bullet levels * (18 + 8) = 104 -> requiredWidth = 104 + 192 = 296.
        // Leaf text 'dd ' + 16 'w' + ' ' + 16 'w' (36 chars * 12.25 = 441 px)
        // gives max-content width 104 + (9 + 36) * 12.25 = 655.25 >> 296.
        // The inline list box scrolls at 296 px (maxScrollOffset = 296 - 208 =
        // 88.0), and the deepest leaf keeps 296 - 104 = 192.0 px.
        await _pump(
          tester,
          deep.replaceFirst('dd', 'dd ${'w' * 16} ${'w' * 16}'),
          width: 240.0,
        );
        final List<RenderHorizontalOverflowBox> scrolling = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox box) => box.isOverflowing)
            .toList();
        expect(scrolling, hasLength(1));
        expect(_inside(scrolling.single, _arrowParagraph(tester)), isTrue);
        expect(scrolling.single.size.width, closeTo(208.0, 0.01));
        expect(scrolling.single.child!.size.width, closeTo(296.0, 0.01));
        expect(scrolling.single.debugMaxScrollOffset, closeTo(88.0, 0.01));
        expect(
          _leafHolding(tester, 'dd').leafBox.size.width,
          closeTo(192.0, 0.01),
        );
      },
    );

    /// The overflow boxes on screen that scroll.
    List<RenderHorizontalOverflowBox> scrollingBoxes(WidgetTester tester) =>
        tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .where((RenderHorizontalOverflowBox box) => box.isOverflowing)
            .toList();

    // Mutations: size the list's box from its own four levels only; build the
    // quotes in it without the branch's nested insets.
    testWidgets(
      'containers inside a deep inline list are part of the width its box scrolls',
      (WidgetTester tester) async {
        final String text = 'word ' * 30;
        for (final (int quotes, double width) in <(int, double)>[
          (2, 240.0),
          (16, 420.0),
        ]) {
          await _pump(
            tester,
            'Ref[^1]\n\n[^1]: - aa\n      - bb\n        - cc\n\n'
            '          ${'> ' * quotes}$text\n',
            width: width,
          );
          final List<RenderHorizontalOverflowBox> scrolling = scrollingBoxes(
            tester,
          );
          expect(scrolling, hasLength(1), reason: '$quotes quotes');
          expect(
            _inside(scrolling.single, _arrowParagraph(tester)) ||
                _inside(_arrowParagraph(tester), scrolling.single),
            isTrue,
            reason: '$quotes quotes',
          );
          expect(
            _leafHolding(tester, 'word').leafBox.size.width,
            closeTo(192.0, 0.01),
            reason: '$quotes quotes',
          );
        }
      },
    );

    // Mutation: mount the box of an inline list whenever its branch is deep.
    testWidgets(
      'an inline list of one or two levels wraps its text beside a deep container in the same footnote',
      (WidgetTester tester) async {
        final String text = 'word ' * 30;
        for (final String note in <String>[
          '- one $text\n\n    > > deep\n',
          '- aa\n        - bb $text\n',
          '> > deep\n\n    - one $text\n',
        ]) {
          await _pump(tester, 'Ref[^1]\n\n[^1]: $note', width: 230.0);
          expect(
            scrollingBoxes(tester).where(
              (RenderHorizontalOverflowBox box) =>
                  _inside(box, _arrowParagraph(tester)),
            ),
            isEmpty,
            reason: note,
          );
        }
      },
    );

    // Mutations: compare the width with the list's max-content width or with
    // the four levels plus the least nested width.
    testWidgets(
      'a deep inline list whose lines all fit wraps its nested lists instead of scrolling',
      (WidgetTester tester) async {
        // One line takes 104 + 21 characters * 12.25 = 361.25 px, and four
        // levels with the least nested width 296 px. With the nested list on
        // a line of its own the list takes 26 + 176.75 px of the 312 - 32 =
        // 280 px the footnote gives.
        await _pump(
          tester,
          'Ref[^1]\n\n[^1]: - aaaaaaaaaaaa\n        - bb\n'
          '          - cc\n            - dd\n',
          width: 312.0,
        );
        expect(scrollingBoxes(tester), isEmpty);
        final Rect column = tester.getRect(find.byType(MarkdownView));
        for (final MarkdownTextLeaf leaf in _leaves(tester)) {
          for (int i = 0; i < leaf.leafText.length; i++) {
            if (leaf.leafText[i] != markdownPlaceholderCharacter) {
              expect(_glyph(leaf, i).right, lessThanOrEqualTo(column.right));
            }
          }
        }
      },
    );

    // Mutation: let a quote in an inline list require the least nested width
    // below it whatever its text takes.
    testWidgets(
      'a quote in a deep inline list keeps its end padding while its text fits, and gives it up when the list scrolls',
      (WidgetTester tester) async {
        String note(String text) =>
            'Ref[^1]\n\n[^1]: - aa\n      - bb\n\n        > $text\n';
        List<bool> endPaddings(WidgetTester tester) => <bool>[
          for (final RenderMarkdownFlowPadding box
              in tester
                  .renderObjectList<RenderMarkdownFlowPadding>(
                    find.byType(MarkdownFlowPadding),
                  )
                  .where(
                    (RenderMarkdownFlowPadding b) =>
                        b.yieldSpec?.shrinkToFit ?? false,
                  ))
            box.size.width - box.child!.size.width > 20.0,
        ];

        await _pump(tester, note('cc'));
        expect(endPaddings(tester), <bool>[true]);
        expect(scrollingBoxes(tester), isEmpty);

        await _pump(tester, note('word ' * 30), width: 230.0);
        expect(endPaddings(tester), <bool>[false]);
        expect(scrollingBoxes(tester), hasLength(1));
      },
    );

    // Mutation: give the list the least width it can scroll at when the width
    // is unbounded, instead of its max-content width.
    testWidgets(
      "an inline list's intrinsic heights are the height it is laid out at",
      (WidgetTester tester) async {
        final String source = deep.replaceFirst('dd', 'dd ${'word ' * 30}');
        await _pump(tester, source, width: 260.0);
        final RenderObject box = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere(
              (RenderHorizontalOverflowBox b) =>
                  _inside(b, _arrowParagraph(tester)),
            )
            .parent!;
        final RenderBox block = box as RenderBox;
        for (final double width in <double>[
          120.0,
          228.0,
          400.0,
          3000.0,
          double.infinity,
        ]) {
          final double laid = block
              .getDryLayout(BoxConstraints(maxWidth: width))
              .height;
          expect(
            block.getMinIntrinsicHeight(width),
            closeTo(laid, 0.01),
            reason: '$width',
          );
          expect(
            block.getMaxIntrinsicHeight(width),
            closeTo(laid, 0.01),
            reason: '$width',
          );
        }
      },
    );

    // Mutations:
    // (a) omit `_CodeCardBox` (`MarkdownLeastWidthBox`) around `_MarkdownCodeBlock`
    //     so `markdownLeastWidthOf` falls back to `getMaxIntrinsicWidth` and
    //     mounts two horizontal scrollbars at width 280.0;
    // (b) omit the header row from `_RenderCodeCardBox.leastWidthFor` so a wide
    //     language header overflows instead of scrolling the inline list.
    testWidgets(
      'a code block in a deep inline list asks for at most what its header and '
      'scroll box need, drawing one scrollbar instead of two',
      (WidgetTester tester) async {
        const String wideCode =
            'Ref[^1]\n\n[^1]: - aa\n        - bb\n          - cc\n'
            '            - dd\n    - ```\n'
            "      const String longLine = '0123456789012345678901234567890123456789';\n"
            '      ```\n';
        await _pump(tester, wideCode, width: 280.0);
        final List<RenderHorizontalOverflowBox> scrolling = scrollingBoxes(
          tester,
        );
        expect(scrolling, hasLength(1));
        // The note's 248, less the item's 26 gutter and the card's two borders.
        expect(scrolling.single.size.width, closeTo(220.0, 0.01));
        expect(
          _inside(_leafOf(tester, 'dd').leafBox, scrolling.single),
          isFalse,
        );

        const String wideHeader =
            'Ref[^1]\n\n[^1]: - aa\n        - bb\n          - cc\n'
            '            - dd\n    - ```aaaaaaaaaaaaaaa\n'
            '      x\n'
            '      ```\n';
        await _pump(tester, wideHeader, width: 280.0);
        final List<RenderHorizontalOverflowBox> headerScrolling =
            scrollingBoxes(tester);
        expect(headerScrolling, hasLength(1));
        expect(
          _inside(_leafOf(tester, 'dd').leafBox, headerScrolling.single),
          isTrue,
        );
        expect(headerScrolling.single.size.width, closeTo(248.0, 0.01));
        // The gutter 26, the card's borders 2, the header's padding 24, and the
        // language and "Copy" in badges padded by 12 each. Each word is as
        // wide as the platform's text layout measures it.
        final double words =
            tester.getSize(find.text('aaaaaaaaaaaaaaa')).width +
            tester.getSize(find.text('Copy')).width;
        expect(
          headerScrolling.single.child!.size.width,
          closeTo(26 + 2 + 24 + 2 * 12 + words, 0.01),
        );
      },
    );

    // Mutation: return `imageWidth` without `gap` from `floatMarginWidthOf` in
    // `float_flow.dart` so `RenderMarkdownFlowText.leastWidthFor` omits the
    // float gap and leaves the inline list un-scrolled at width 240.0.
    testWidgets(
      'a floated image in a deep inline list counts its float gap toward the '
      'paragraph least width',
      (WidgetTester tester) async {
        final String source =
            'Ref[^1]\n\n[^1]: - <img align="left" width="80" height="40" '
            'alt="" src="${pngDataUrl(0, 0, 255)}"> aaaaaaaa\n'
            '        - bb\n          - cc\n            - dd\n';
        await _pump(
          tester,
          source,
          width: 240.0,
          options: const MarkdownOptions.github(
            urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          ),
        );
        final List<RenderHorizontalOverflowBox> scrolling = scrollingBoxes(
          tester,
        );
        expect(scrolling, hasLength(1));
        expect(scrolling.single.size.width, closeTo(208.0, 0.01));
        expect(scrolling.single.child!.size.width, closeTo(224.0, 0.5));
        expect(scrolling.single.debugMaxScrollOffset, closeTo(16.0, 0.5));
        final MarkdownTextLeaf text = _leafHolding(tester, 'aaaaaaaa');
        final int first = text.leafText.indexOf('aaaaaaaa');
        // The note's 32 and the item's 26, the image 80 and its gap 20.
        expect(_glyph(text, first).left, closeTo(158.0, 0.5));
        expect(
          _glyph(text, first + 7).top,
          closeTo(_glyph(text, first).top, 0.01),
        );
      },
    );
  });

  group('lists under HTML wrappers', () {
    const MarkdownOptions resolveHtml = MarkdownOptions(resolveHtml: true);
    final MarkdownBuilderDelegates linkDelegates = MarkdownBuilderDelegates(
      onTapLink: (String destination, String? title) {},
    );

    // Mutation: keep a list or an item's text that carries an HTML wrapper
    // out of the inline group.
    testWidgets(
      'a list under a text-level wrapper is an inline box, its item text and nested list share a line, and the back-link follows it',
      (WidgetTester tester) async {
        await _pump(
          tester,
          'Ref[^1]\n\n[^1]: <b>\n\n    - a\n      - b\n    - c\n\n    </b>\n',
          options: resolveHtml,
        );
        final MarkdownTextLeaf a = _leafHolding(tester, 'a');
        expect(a.leafText, 'a$markdownPlaceholderCharacter');
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        final MarkdownTextLeaf c = _leafOf(tester, 'c');
        for (final MarkdownTextLeaf leaf in <MarkdownTextLeaf>[a, b, c]) {
          expect(_insidePlaceholder(leaf as RenderObject), isTrue);
        }
        expect(_placeholderParagraphOf(b as RenderObject), same(a.leafBox));
        expect(_inlineLists(_arrowParagraph(tester)), hasLength(1));
        expect(_glyph(b, 0).top, closeTo(_glyph(a, 0).top, 1.0));
        expect(_arrowRect(tester).top, closeTo(_glyph(c, 0).top, 1.0));
      },
    );

    // Mutation: build the item's text without the paragraph's HTML context
    // around the group (its own link target and the lists' shared link).
    testWidgets(
      'a list under an <a href> is an inline box drawn inside one link target, with no target inside it, and the back-link outside it',
      (WidgetTester tester) async {
        await _pump(
          tester,
          'Ref[^1]\n\n[^1]: <a href="https://example.com">\n\n    - a\n      - b\n    - c\n\n    </a>\n',
          options: resolveHtml,
          delegates: linkDelegates,
        );
        final MarkdownTextLeaf a = _leafHolding(tester, 'a');
        expect(a.leafText, 'a$markdownPlaceholderCharacter');
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        final MarkdownTextLeaf c = _leafOf(tester, 'c');
        expect(_placeholderParagraphOf(b as RenderObject), same(a.leafBox));
        final Finder target = find.byType(MarkdownBlockLinkTarget);
        expect(target, findsOneWidget);
        final RenderObject targetBox = tester.renderObject(target);
        for (final MarkdownTextLeaf leaf in <MarkdownTextLeaf>[a, b, c]) {
          expect(_insidePlaceholder(leaf as RenderObject), isTrue);
          expect(_inside(leaf as RenderObject, targetBox), isTrue);
        }
        final RenderParagraph arrow = _arrowParagraph(tester);
        expect(_inside(arrow, targetBox), isFalse);
        expect(_inside(targetBox, arrow), isTrue);
        expect(_arrowRect(tester).top, closeTo(_glyph(c, 0).top, 1.0));
      },
    );

    // Mutation: build the group of a link run with the column's context in
    // place of the run's member context.
    testWidgets(
      'adjacent lists under one <a href> sit side by side in one group inside one link target',
      (WidgetTester tester) async {
        await _pump(
          tester,
          'Ref[^1]\n\n[^1]: <a href="https://example.com">\n\n    - a\n\n    * b\n\n    </a>\n',
          options: resolveHtml,
          delegates: linkDelegates,
        );
        final MarkdownTextLeaf a = _leafOf(tester, 'a');
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        final RenderParagraph group = _arrowParagraph(tester);
        expect(_inlineLists(group), hasLength(2));
        expect(_placeholderParagraphOf(a as RenderObject), same(group));
        expect(_placeholderParagraphOf(b as RenderObject), same(group));
        expect(_glyph(b, 0).top, closeTo(_glyph(a, 0).top, 1.0));
        expect(_glyph(b, 0).left, greaterThan(_glyph(a, 0).right));
        final Finder target = find.byType(MarkdownBlockLinkTarget);
        expect(target, findsOneWidget);
        final RenderObject targetBox = tester.renderObject(target);
        expect(_inside(a as RenderObject, targetBox), isTrue);
        expect(_inside(b as RenderObject, targetBox), isTrue);
      },
    );

    // A group is one child of its column, and a link run is drawn inside
    // one target around whole children: a list that starts a link run
    // reaching past the group starts a group of its own.
    // Mutation: extend a group across a link run's boundary.
    testWidgets(
      'a list that starts a link run with the paragraph after it starts its own group, and the run is one link target',
      (WidgetTester tester) async {
        await _pump(
          tester,
          'Ref[^1]\n\n[^1]: - a\n\n    <a href="https://example.com">\n\n    * b\n\n    Tail\n\n    </a>\n\n    End\n',
          options: resolveHtml,
          delegates: linkDelegates,
        );
        final MarkdownTextLeaf a = _leafOf(tester, 'a');
        final MarkdownTextLeaf b = _leafOf(tester, 'b');
        final MarkdownTextLeaf tail = _leafOf(tester, 'Tail');
        expect(_insidePlaceholder(a as RenderObject), isTrue);
        expect(_insidePlaceholder(b as RenderObject), isTrue);
        expect(
          _placeholderParagraphOf(b as RenderObject),
          isNot(same(_placeholderParagraphOf(a as RenderObject))),
        );
        expect(_glyph(b, 0).top, greaterThan(_glyph(a, 0).bottom));
        final Finder target = find.byType(MarkdownBlockLinkTarget);
        expect(target, findsOneWidget);
        final RenderObject targetBox = tester.renderObject(target);
        expect(_inside(a as RenderObject, targetBox), isFalse);
        expect(_inside(b as RenderObject, targetBox), isTrue);
        expect(_inside(tail as RenderObject, targetBox), isTrue);
      },
    );
  });

  group('last baselines', () {
    const TextStyle ahem20 = TextStyle(fontFamily: 'Ahem', fontSize: 20.0);

    Future<void> pumpBox(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 60.0, child: child),
          ),
        ),
      );
    }

    /// The baselines of [paragraph]'s lines, from its top.
    List<double> lineBaselines(RenderBox paragraph) => <double>[
      for (final ui.LineMetrics line in markdownTextLayoutOf(
        paragraph,
      )!.lineMetrics)
        line.baseline,
    ];

    // Mutation: drop the padding offset from the padding box's answer.
    testWidgets(
      'a padding box answers its two-line paragraph second baseline plus its top padding, for both paragraph render objects',
      (WidgetTester tester) async {
        for (final Widget paragraph in <Widget>[
          const MarkdownRichText('aaa bbb', style: ahem20),
          const FastMarkdownText(
            span: TextSpan(text: 'aaa bbb', style: ahem20),
            plainText: 'aaa bbb',
            effectiveStyle: ahem20,
            resolvedTextAlign: TextAlign.start,
            resolvedTextDirection: TextDirection.ltr,
            resolvedTextScaler: TextScaler.noScaling,
          ),
        ]) {
          await pumpBox(
            tester,
            MarkdownFlowPadding(
              padding: const EdgeInsets.only(top: 10.0),
              child: paragraph,
            ),
          );
          final RenderBox box = tester.renderObject(
            find.byType(MarkdownFlowPadding),
          );
          final RenderBox text = tester.renderObject(find.byWidget(paragraph));
          final List<double> baselines = lineBaselines(text);
          expect(baselines, hasLength(2));
          expect(markdownLastBaselineOf(text), baselines[1]);
          expect(markdownLastBaselineOf(box), 10.0 + baselines[1]);
        }
      },
    );

    // Mutation: read the first child of the column in place of its last
    // child that has a line box.
    testWidgets(
      'a block column answers the last baseline of its last child that has one',
      (WidgetTester tester) async {
        const Widget last = MarkdownRichText('b', style: ahem20);
        await pumpBox(
          tester,
          const FirstChildBaselineColumn(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              MarkdownRichText('a', style: ahem20),
              SizedBox(height: 7.0),
              last,
              SizedBox(height: 5.0),
            ],
          ),
        );
        final RenderBox column = tester.renderObject(
          find.byType(FirstChildBaselineColumn),
        );
        final RenderBox text = tester.renderObject(find.byWidget(last));
        final double top = text.localToGlobal(Offset.zero, ancestor: column).dy;
        expect(top, greaterThan(20.0));
        expect(markdownLastBaselineOf(column), top + lineBaselines(text).last);
      },
    );

    // Mutation: drop the foreground decoration rule from isFlowTransparent.
    testWidgets(
      'a block selection box and a foreground decoration answer for their child, and a background decoration answers nothing',
      (WidgetTester tester) async {
        const Widget text = MarkdownRichText('aaa bbb', style: ahem20);
        final BoxDecoration ring = BoxDecoration(border: Border.all());
        await pumpBox(
          tester,
          DecoratedBox(
            decoration: ring,
            position: DecorationPosition.foreground,
            child: text,
          ),
        );
        final RenderBox foreground = tester.renderObject(
          find.byType(DecoratedBox),
        );
        final RenderBox inner = tester.renderObject(find.byWidget(text));
        expect(isFlowTransparent(foreground), isTrue);
        expect(markdownLastBaselineOf(foreground), lineBaselines(inner).last);

        await pumpBox(tester, DecoratedBox(decoration: ring, child: text));
        final RenderBox background = tester.renderObject(
          find.byType(DecoratedBox),
        );
        expect(isFlowTransparent(background), isFalse);
        expect(markdownLastBaselineOf(background), isNull);

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: MarkdownView('- a\n- b\n'))),
        );
        await tester.pump();
        final List<RenderProxyBox> selectionBoxes = <RenderProxyBox>[
          for (final RenderObject ro in tester.allRenderObjects)
            if (ro.runtimeType.toString() == '_RenderBlockSelectionBox')
              ro as RenderProxyBox,
        ];
        expect(selectionBoxes, isNotEmpty);
        for (final RenderProxyBox box in selectionBoxes) {
          expect(isFlowTransparent(box), isTrue);
          final double? childBaseline = markdownLastBaselineOf(box.child!);
          expect(childBaseline, isNotNull);
          expect(markdownLastBaselineOf(box), childBaseline);
        }
      },
    );

    /// Expects [box]'s last baseline, laid out, to be [expected], and its
    /// dry last baseline under the constraints it was laid out with to be
    /// the same.
    void expectLastBaseline(RenderBox box, double expected) {
      expect(markdownLastBaselineOf(box), expected);
      expect(markdownDryLastBaselineOf(box, box.constraints), expected);
    }

    const Widget twoLines = MarkdownRichText('aaa bbb', style: ahem20);

    // Mutation: drop the top padding from the row box's answer.
    testWidgets(
      'a row box answers its two-line paragraph second baseline plus its top padding',
      (WidgetTester tester) async {
        await pumpBox(
          tester,
          const MarkdownRowPadding(
            padding: EdgeInsets.only(top: 9.0, bottom: 4.0),
            adaptive: false,
            child: twoLines,
          ),
        );
        final List<double> baselines = lineBaselines(
          tester.renderObject(find.byWidget(twoLines)),
        );
        expect(baselines, hasLength(2));
        expectLastBaseline(
          tester.renderObject(find.byType(MarkdownRowPadding)),
          9.0 + baselines[1],
        );
      },
    );

    // Mutation: drop the chrome above the text from the fast paragraph's
    // answer.
    testWidgets(
      'a fast paragraph with chrome above its text answers its last line below that chrome',
      (WidgetTester tester) async {
        const Widget quoted = FastMarkdownText(
          span: TextSpan(text: 'aaa bbb', style: ahem20),
          plainText: 'aaa bbb',
          effectiveStyle: ahem20,
          resolvedTextAlign: TextAlign.start,
          resolvedTextDirection: TextDirection.ltr,
          resolvedTextScaler: TextScaler.noScaling,
          chrome: FastTextChrome(topPadding: 6.0),
        );
        await pumpBox(tester, quoted);
        final RenderBox text = tester.renderObject(find.byWidget(quoted));
        final List<double> baselines = lineBaselines(text);
        expect(baselines, hasLength(2));
        expectLastBaseline(text, 6.0 + baselines[1]);
      },
    );

    // Mutation: admit none of the SDK proxy types in isFlowTransparent.
    testWidgets(
      'a padding box answers through a repaint boundary and a semantics node to its paragraph',
      (WidgetTester tester) async {
        await pumpBox(
          tester,
          MarkdownFlowPadding(
            padding: const EdgeInsets.only(top: 5.0),
            child: RepaintBoundary(
              child: Semantics(container: true, child: twoLines),
            ),
          ),
        );
        final List<double> baselines = lineBaselines(
          tester.renderObject(find.byWidget(twoLines)),
        );
        expectLastBaseline(
          tester.renderObject(find.byType(MarkdownFlowPadding)),
          5.0 + baselines[1],
        );
      },
    );

    // Mutation: report the inline box's bottom edge as its dry baseline.
    testWidgets(
      'the dry last baselines of a list match its laid-out ones, so a paragraph holding it as an inline box takes its laid-out height as its intrinsic height',
      (WidgetTester tester) async {
        await _pump(
          tester,
          _case('nested_and_adjacent')['markdown']! as String,
        );
        // The list items' rows; a footnote definition's row, whose number
        // keeps the row's top, is not a list's.
        final List<RenderMarkdownItemRow> rows = <RenderMarkdownItemRow>[
          for (final RenderObject ro in tester.allRenderObjects)
            if (ro is RenderMarkdownItemRow && ro.alignsBaselines) ro,
        ];
        expect(rows, isNotEmpty);
        for (final RenderMarkdownItemRow row in rows) {
          expectLastBaseline(row, markdownLastBaselineOf(row)!);
        }
        final RenderParagraph itemA =
            _leafHolding(tester, 'a').leafBox as RenderParagraph;
        expect(_inlineLists(itemA), hasLength(1));
        expect(
          itemA.getMaxIntrinsicHeight(itemA.size.width),
          itemA.size.height,
        );
      },
    );

    testWidgets(
      'an inline list overflow box reports its dry last baseline so its inline block and paragraph match laid-out geometry',
      (WidgetTester tester) async {
        // The box's last baseline is that of `dd`, the innermost item, where
        // the layout put it; the inline block around the box adds its 16 px
        // top margin.
        await _pump(
          tester,
          'Ref[^1]\n\n[^1]: - aa\n      - bb\n        - cc\n          - dd\n',
        );
        final RenderParagraph arrowParagraph = _arrowParagraph(tester);
        final RenderHorizontalOverflowBox overflowBox = tester
            .renderObjectList<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            )
            .singleWhere(
              (RenderHorizontalOverflowBox b) => _inside(b, arrowParagraph),
            );
        final RenderBox inlineBlock = overflowBox.parent! as RenderBox;
        final RenderBox ddBox = _leafOf(tester, 'dd').leafBox;
        final double ddBaseline = lineBaselines(ddBox).single;
        final double? laidOutLast = markdownLastBaselineOf(overflowBox);
        expect(laidOutLast, isNotNull);
        final double ddTop = ddBox
            .localToGlobal(Offset.zero, ancestor: overflowBox)
            .dy;
        expect(ddTop, greaterThan(40.0));
        expect(laidOutLast, closeTo(ddTop + ddBaseline, 0.01));
        expect(
          markdownDryLastBaselineOf(overflowBox, overflowBox.constraints),
          laidOutLast,
        );
        // Query getDryBaseline under fresh constraints (maxWidth 500 < 568)
        // so the inline block exercises computeDryBaseline through the
        // overflow box's dry last-baseline path.
        final double? dryInlineBaseline = inlineBlock.getDryBaseline(
          const BoxConstraints(maxWidth: 500.0),
          TextBaseline.alphabetic,
        );
        expect(dryInlineBaseline, closeTo(16.0 + laidOutLast!, 0.01));
        expect(dryInlineBaseline, lessThan(inlineBlock.size.height - 3.0));
        expect(
          arrowParagraph.getMaxIntrinsicHeight(500.0),
          closeTo(arrowParagraph.size.height, 0.01),
        );
      },
    );
  });
}
