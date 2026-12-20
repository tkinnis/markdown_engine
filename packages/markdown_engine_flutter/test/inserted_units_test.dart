import 'dart:async' show unawaited;
import 'dart:typed_data' show Int32List;

import 'package:flutter/gestures.dart'
    show GestureRecognizer, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        MarkdownParagraphLeaf,
        MarkdownTextLeaf,
        RenderMarkdownParagraph,
        createMarkdownRichText,
        markdownTextLeafOf,
        selectedBaseRangeOf;
import 'package:markdown_engine_flutter/src/find_highlight.dart'
    show MarkdownFindPaint;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show
        InlineRunTables,
        InlineRunTablesBuilder,
        contentOffsetOf,
        contentTextOf,
        layoutOffsetOf;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show RenderedAlignment, alignLeavesToRenderedText;

const String _rlm = '\u200F';
const String _ph = '￼';

/// A left-to-right paragraph whose keycap has right-to-left text on both
/// sides, so the view flanks it with U+200F.
const String _flanked = 'Hello مرحبا <kbd>x</kbd> שלום';

/// [_flanked] with Latin text after the right-to-left word.
const String _flankedTail = 'Hello مرحبا <kbd>x</kbd> שלום tail';

const MarkdownFindPaint _paint = MarkdownFindPaint(
  match: Color(0xFF00AA00),
  current: Color(0xFFAA0000),
  surface: Color(0xFFFFFFFF),
);

Future<void> _pumpView(
  WidgetTester tester,
  String data, {
  MarkdownController? controller,
  double? letterSpacing,
  void Function(Rect rect)? onReveal,
}) async {
  Widget view = MarkdownView(
    data,
    controller: controller,
    options: const MarkdownOptions.github(),
    selectable: false,
  );
  if (onReveal != null) {
    view = _RevealRecorder(onReveal: onReveal, child: view);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: letterSpacing == null
          ? Scaffold(body: view)
          : MediaQuery(
              data: MediaQueryData(letterSpacingOverride: letterSpacing),
              child: Scaffold(body: view),
            ),
    ),
  );
  await tester.pump();
}

/// The one mounted content leaf whose layout text holds [needle], which
/// must be a [RenderParagraph] (the rich leaf).
RenderParagraph _richLeafHolding(WidgetTester tester, String needle) {
  final List<RenderParagraph> found = <RenderParagraph>[
    for (final RenderObject ro
        in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
      if (ro case final RenderParagraph rp
          when rp is MarkdownTextLeaf &&
              (rp as MarkdownTextLeaf).isContentLeaf &&
              _layoutText(rp).contains(needle))
        rp,
  ];
  expect(found, hasLength(1), reason: 'one rich leaf holds "$needle"');
  return found.single;
}

/// The rich text widget of a directly built rich leaf.
final Finder _richText = find.byWidgetPredicate((Widget w) => w is RichText);

String _layoutText(RenderParagraph rp) =>
    rp.text.toPlainText(includeSemanticsLabels: false);

/// The code units of [span] drawn with a background colour, in layout
/// order, read from the span's own styles.
String _paintedText(InlineSpan span) {
  final StringBuffer out = StringBuffer();
  void visit(InlineSpan s, Color? inherited) {
    if (s is PlaceholderSpan) {
      if (inherited != null) {
        out.write(_ph);
      }
      return;
    }
    if (s is! TextSpan) {
      return;
    }
    final Color? fill = s.style?.backgroundColor ?? inherited;
    final String? text = s.text;
    if (text != null && fill != null) {
      out.write(text);
    }
    for (final InlineSpan child in s.children ?? const <InlineSpan>[]) {
      visit(child, fill);
    }
  }

  visit(span, null);
  return out.toString();
}

/// Every label in the semantics tree below the root.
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

/// Records, in global coordinates, every rectangle a descendant asks to show
/// on screen.
final class _RevealRecorder extends SingleChildRenderObjectWidget {
  const _RevealRecorder({required this.onReveal, super.child});

  final void Function(Rect rect) onReveal;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRevealRecorder(onReveal);
}

final class _RenderRevealRecorder extends RenderProxyBox {
  _RenderRevealRecorder(this.onReveal);

  final void Function(Rect rect) onReveal;

  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {
    if (descendant != null && rect != null) {
      onReveal(
        MatrixUtils.transformRect(descendant.getTransformTo(null), rect),
      );
    }
    super.showOnScreen(
      descendant: descendant,
      rect: rect,
      duration: duration,
      curve: curve,
    );
  }
}

/// A fast leaf over `a`, RLI, `b`, PDI, `c`, whose isolate controls (layout
/// offsets 1 and 3) are inserted units, under a [SelectionArea] that reports
/// its copy to [onSelectionChanged].
Widget _isolatedFastLeaf({
  required ValueChanged<SelectedContent?> onSelectionChanged,
}) {
  const String layout = 'a\u2067b\u2069c';
  return MaterialApp(
    home: Scaffold(
      body: SelectionArea(
        onSelectionChanged: onSelectionChanged,
        child: Builder(
          builder: (BuildContext context) => MarkdownParagraphLeaf(
            text: const TextSpan(
              text: layout,
              style: TextStyle(fontSize: 14, color: Color(0xFF000000)),
            ),
            plainText: layout,
            textAlign: TextAlign.start,
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
            registrar: SelectionContainer.maybeOf(context),
            tables: InlineRunTables(
              insertedOffsets: Int32List.fromList(<int>[1, 3]),
            ),
          ),
        ),
      ),
    ),
  );
}

String? _copied;

/// Records what a copy writes to the clipboard in [_copied].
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

/// [data] under `MarkdownOptions.github()` in a left-to-right selection
/// focused through [focus]: a [SelectionArea] around a view that is not
/// selectable itself, or, with [renderOptions], the view's own selection.
Future<void> _pumpSelection(
  WidgetTester tester,
  FocusNode focus,
  String data, {
  double? letterSpacing,
  MarkdownRenderOptions? renderOptions,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) async {
  final Widget view = renderOptions == null
      ? SelectionArea(
          focusNode: focus,
          child: MarkdownView(
            data,
            options: const MarkdownOptions.github(),
            delegates: delegates,
            selectable: false,
          ),
        )
      : MarkdownView(
          data,
          options: const MarkdownOptions.github(),
          delegates: delegates,
          focusNode: focus,
          renderOptions: renderOptions,
        );
  final Widget page = Directionality(
    textDirection: TextDirection.ltr,
    child: Scaffold(body: view),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: letterSpacing == null
          ? page
          : MediaQuery(
              data: MediaQueryData(letterSpacingOverride: letterSpacing),
              child: page,
            ),
    ),
  );
  await tester.pump();
  focus.requestFocus();
  await tester.pump();
}

/// What a copy of the current selection writes to the clipboard.
Future<String?> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied;
}

/// What Select All followed by a copy writes to the clipboard.
Future<String?> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
  return _copy(tester, focus);
}

/// What Select All followed by a copy writes to the clipboard when both
/// arrive while [rp] waits for layout, so the paragraph's delegate holds the
/// Select All until the next frame.
Future<String?> _selectAllCopyBeforeLayout(
  WidgetTester tester,
  FocusNode focus,
  RenderParagraph rp,
) async {
  rp.markNeedsLayout();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  return _copy(tester, focus);
}

/// A mouse drag from [from] to [to], in global coordinates.
Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await gesture.down(from);
  await tester.pump();
  await gesture.moveTo(to);
  await tester.pump();
  await gesture.up();
  await tester.pump();
}

/// The global point inside the glyph at layout offset [offset] of [rp], one
/// pixel from its logical start ([atStart]) or its logical end.
Offset _glyphPoint(RenderParagraph rp, int offset, {required bool atStart}) {
  final TextBox box = rp
      .getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      )
      .first;
  final bool leftEdge = (box.direction == TextDirection.ltr) == atStart;
  return rp.localToGlobal(
    Offset(leftEdge ? box.left + 1 : box.right - 1, (box.top + box.bottom) / 2),
  );
}

/// Drags over the flanked paragraph [rp] from inside `Hello` (after its
/// `H`) to the logical end of `שלום`.
Future<void> _dragHelloToEnd(WidgetTester tester, RenderParagraph rp) {
  final String layout = _layoutText(rp);
  return _drag(
    tester,
    _glyphPoint(rp, layout.indexOf('ello'), atStart: true),
    _glyphPoint(rp, layout.length - 1, atStart: false),
  );
}

/// The selectable that the rich leaf [rp] registers in its selection area.
Selectable _richSelectable(WidgetTester tester, RenderParagraph rp) => tester
    .stateList<State>(find.byType(SelectionContainer))
    .whereType<Selectable>()
    .singleWhere((Selectable s) => identical(markdownTextLeafOf(s), rp));

/// A double click at [at], in global coordinates.
Future<void> _doubleClick(WidgetTester tester, Offset at) async {
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await gesture.down(at);
  await tester.pump();
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 50));
  await gesture.down(at);
  await tester.pump();
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Expects [copied] to hold neither an engine mark nor U+FFFC.
void _expectNoInsertedUnit(String? copied) {
  expect(copied, isNotNull);
  expect(copied, isNot(contains(_rlm)));
  expect(copied, isNot(contains(_ph)));
}

void main() {
  group('offset maps', () {
    // Layout text U a b U c d U: units at the start, in the middle and at the
    // end; content text `abcd`.
    final InlineRunTables tables = InlineRunTables(
      insertedOffsets: Int32List.fromList(<int>[0, 3, 6]),
    );

    // Mutations: count `o <= layout` in contentOffsetOf (layout 0 maps to
    // -1); ignore `afterInserted` in layoutOffsetOf (content 0 lands on the
    // unit at layout 0).
    test('contentOffsetOf and layoutOffsetOf round-trip every content '
        'offset, landing before or after a unit at that position', () {
      expect(
        <int>[for (int l = 0; l <= 7; l++) contentOffsetOf(tables, l)],
        <int>[0, 0, 1, 2, 2, 3, 4, 4],
      );
      expect(
        <int>[for (int c = 0; c <= 4; c++) layoutOffsetOf(tables, c)],
        <int>[0, 2, 3, 5, 6],
      );
      expect(
        <int>[
          for (int c = 0; c <= 4; c++)
            layoutOffsetOf(tables, c, afterInserted: true),
        ],
        <int>[1, 2, 4, 5, 7],
      );
      for (int c = 0; c <= 4; c++) {
        expect(contentOffsetOf(tables, layoutOffsetOf(tables, c)), c);
        expect(
          contentOffsetOf(
            tables,
            layoutOffsetOf(tables, c, afterInserted: true),
          ),
          c,
        );
      }
      expect(contentTextOf(tables, '\u2067ab\u2069cd\u200E'), 'abcd');
      const String plain = 'plain';
      expect(
        identical(contentTextOf(InlineRunTables.empty, plain), plain),
        isTrue,
      );
      expect(layoutOffsetOf(InlineRunTables.empty, 3, afterInserted: true), 3);
      expect(contentOffsetOf(InlineRunTables.empty, 3), 3);
    });

    // Mutation: drop `sameInserted` from `==` (a mounted leaf then keeps the
    // offsets of the text before an edit).
    test('tables that differ only in their inserted offsets are unequal and '
        'hash apart', () {
      final InlineRunTables moved = InlineRunTables(
        insertedOffsets: Int32List.fromList(<int>[0, 4, 6]),
      );
      final InlineRunTables same = InlineRunTables(
        insertedOffsets: Int32List.fromList(<int>[0, 3, 6]),
      );
      expect(tables.sameInserted(same), isTrue);
      expect(tables, same);
      expect(tables.hashCode, same.hashCode);
      expect(tables.sameInserted(moved), isFalse);
      expect(tables == moved, isFalse);
      expect(tables.hashCode, isNot(moved.hashCode));
      expect(tables == InlineRunTables.empty, isFalse);
      expect(tables.hashCode, isNot(InlineRunTables.empty.hashCode));
    });
  });

  group('InlineRunTablesBuilder.insertUnit', () {
    // Mutation: give the inserted span `semanticsLabel: ''`.
    test('records ascending layout offsets through resolve and writes a '
        'span with no semantics label and no recognizer', () {
      final InlineRunTablesBuilder builder = InlineRunTablesBuilder();
      // Created out of layout order: resolve records where each one stands.
      final TextSpan last = builder.insertUnit(0x200F);
      final TextSpan first = builder.insertUnit(0x2067);
      final TextSpan middle = builder.insertUnit(0x2069);
      final TextSpan again = builder.insertUnit(0x200F);
      expect(identical(last, again), isFalse);
      final InlineRunTables tables = builder.resolve(
        TextSpan(
          children: <InlineSpan>[
            first,
            const TextSpan(text: 'ab'),
            middle,
            const WidgetSpan(child: SizedBox(width: 4, height: 4)),
            last,
            const TextSpan(text: 'c'),
            again,
          ],
        ),
      );
      expect(tables.insertedOffsets, <int>[0, 3, 5, 7]);
      expect(tables.hasInsertedUnits, isTrue);
      expect(tables.isEmpty, isTrue);
      for (final TextSpan unit in <TextSpan>[first, middle, last, again]) {
        expect(unit.text, hasLength(1));
        expect(unit.semanticsLabel, isNull);
        expect(unit.recognizer, isNull);
        expect(unit.style, isNull);
      }
      expect(first.text, '\u2067');
      expect(last.text, _rlm);
      const TextStyle style = TextStyle(fontSize: 3);
      expect(
        InlineRunTablesBuilder().insertUnit(0x200E, style: style).style,
        same(style),
      );
      expect(
        InlineRunTablesBuilder().resolve(const TextSpan(text: 'x')),
        same(InlineRunTables.empty),
      );
    });

    // Mutation: record each placeholder's layout offset instead of its
    // content offset (red: `[2, 4]`).
    test('resolve records the content offset of each placeholder, and an '
        'object replacement character in text is not one', () {
      const WidgetSpan widget = WidgetSpan(
        child: SizedBox(width: 4, height: 4),
      );
      final InlineRunTablesBuilder builder = InlineRunTablesBuilder();
      final InlineRunTables tables = builder.resolve(
        TextSpan(
          children: <InlineSpan>[
            const TextSpan(text: 'a'),
            builder.insertUnit(0x200F),
            widget,
            const TextSpan(text: _ph),
            widget,
          ],
        ),
        holdsPlaceholders: true,
      );
      expect(tables.placeholderOffsets, <int>[1, 3]);
      expect(tables.hasPlaceholders, isTrue);

      // A run whose only record is a placeholder is resolved too, and one
      // that holds none records no column.
      const TextSpan onlyWidget = TextSpan(
        children: <InlineSpan>[
          TextSpan(text: 'x$_ph'),
          widget,
        ],
      );
      final InlineRunTables widgetOnly = InlineRunTablesBuilder().resolve(
        onlyWidget,
        holdsPlaceholders: true,
      );
      expect(widgetOnly.placeholderOffsets, <int>[2]);
      expect(widgetOnly, isNot(InlineRunTables.empty));
      expect(
        InlineRunTablesBuilder().resolve(
          const TextSpan(text: 'x$_ph'),
          holdsPlaceholders: true,
        ),
        same(InlineRunTables.empty),
      );
      expect(
        InlineRunTables(placeholderOffsets: Int32List.fromList(<int>[2])),
        isNot(
          InlineRunTables(placeholderOffsets: Int32List.fromList(<int>[3])),
        ),
      );
    });
  });

  group('rich leaf', () {
    // Mutation: `leafText` returns layout text.
    testWidgets('leafText of a flanked paragraph is content text, and a '
        'content range paints exactly its word', (WidgetTester tester) async {
      await _pumpView(tester, _flanked);
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      final MarkdownTextLeaf leaf = rp as MarkdownTextLeaf;
      const String content = 'Hello مرحبا $_ph שלום';
      expect(leaf.leafText, content);
      final int start = content.indexOf('שלום');
      leaf.setHighlightRanges(<(int, int)>[(start, start + 4)], 0, _paint);
      expect(_paintedText(rp.text), 'שלום');
      for (int o = 0; o < content.length; o++) {
        final bool inWord = o >= start && o < start + 4;
        expect(
          leaf.debugFindFillAt(o),
          inWord ? _paint.current : isNull,
          reason: 'fill at $o',
        );
        expect(
          leaf.debugFindTextColorAt(o),
          inWord ? isNotNull : isNull,
          reason: 'text at $o',
        );
      }
      await tester.pump();
      final int layoutStart = _layoutText(rp).indexOf('שלום');
      expect(
        leaf.textRangeRect(start, start + 4),
        rp
            .getBoxesForSelection(
              TextSelection(
                baseOffset: layoutStart,
                extentOffset: layoutStart + 4,
              ),
            )
            .first
            .toRect(),
      );

      // Mutations: convert range ends with `afterInserted` (the range before
      // the keycap paints its leading mark, and the keycap's rect is the
      // trailing mark's sliver); convert textRangeRect's start without
      // `afterInserted` (the rect after the keycap takes its trailing mark).
      final int before = content.indexOf('مرحبا ');
      leaf.setHighlightRanges(<(int, int)>[(before, before + 6)], 0, _paint);
      expect(_paintedText(rp.text), 'مرحبا ');
      await tester.pump();
      final String layout = _layoutText(rp);
      for (final String word in <String>['مرحبا ', _ph, ' שלום']) {
        final int c = content.indexOf(word);
        final int l = layout.indexOf(word);
        expect(
          leaf.textRangeRect(c, c + word.length),
          rp
              .getBoxesForSelection(
                TextSelection(baseOffset: l, extentOffset: l + word.length),
              )
              .first
              .toRect(),
          reason: word,
        );
      }
      leaf.clearHighlightRanges();
      expect(leaf.leafText, content);
    });

    // Mutations: drop `sameInserted` from `InlineRunTables.==` (the mounted
    // leaf keeps the offsets of the text before the edit); drop the inserted
    // offsets from the rich leaf's semantics refresh.
    testWidgets('an edit that moves the keycap carries the new inserted '
        'offsets into the mounted leaf', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpView(tester, _flanked, controller: controller);
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));

      const String edited = 'Hello there مرحبا <kbd>x</kbd> שלום';
      await _pumpView(tester, edited, controller: controller);
      expect(
        identical(_richLeafHolding(tester, 'Hello there'), rp),
        isTrue,
        reason: 'the edit updates the mounted leaf',
      );
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      final MarkdownTextLeaf leaf = rp as MarkdownTextLeaf;
      expect(leaf.leafText, 'Hello there مرحبا $_ph שלום');

      for (final String word in <String>['مرحبا', ' שלום']) {
        final List<MarkdownTextMatch> matches = controller.find(word);
        expect(matches, hasLength(1), reason: word);
        controller.setHighlights(matches);
        await tester.pump();
        await tester.pump();
        expect(_paintedText(rp.text), word);
      }
      controller.setHighlights(const <MarkdownTextMatch>[]);
      await tester.pump();

      final List<String> labels = _semanticsLabels(tester);
      expect(
        labels.where((String l) => l.contains('Hello there مرحبا')),
        isNotEmpty,
        reason: '$labels',
      );
      for (final String label in labels) {
        expect(label, isNot(contains(_rlm)), reason: label);
      }
      handle.dispose();
    });

    // Mutation: count inserted offsets as text in `assembleInlineSemantics`.
    testWidgets('the semantics labels of a flanked paragraph hold no '
        'inserted unit', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pumpView(tester, _flanked);
      expect(
        _layoutText(_richLeafHolding(tester, 'Hello')),
        contains('$_rlm$_ph$_rlm'),
      );
      final List<String> labels = _semanticsLabels(tester);
      expect(labels.where((String l) => l.contains('Hello')), isNotEmpty);
      expect(labels.where((String l) => l.contains('שלום')), isNotEmpty);
      for (final String label in labels) {
        expect(label, isNot(contains(_rlm)), reason: label);
      }
      handle.dispose();
    });

    // Mutation: strip every directional control code unit from leaf text.
    testWidgets('an author-typed U+200F stays in leaf text', (
      WidgetTester tester,
    ) async {
      await _pumpView(tester, 'Hello $_rlm world');
      final List<MarkdownTextLeaf> fast = <MarkdownTextLeaf>[
        for (final RenderObject ro
            in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
          if (ro is RenderMarkdownParagraph && ro.leafText.contains('Hello'))
            ro,
      ];
      expect(fast, hasLength(1));
      expect(fast.single.leafText, 'Hello $_rlm world');

      await _pumpView(tester, 'Hello $_rlm مرحبا <kbd>x</kbd> שלום');
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      expect((rp as MarkdownTextLeaf).leafText, 'Hello $_rlm مرحبا $_ph שלום');
    });

    // Mutation: find inserted units by span identity when the leaf reads its
    // text (the spacing override rebuilds every span).
    testWidgets('a letter-spacing override that rebuilds every span keeps '
        'content text and exact highlights', (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpView(
        tester,
        _flankedTail,
        controller: controller,
        letterSpacing: 1,
      );
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      expect(rp.text.style?.letterSpacing, 1);
      expect((rp as MarkdownTextLeaf).leafText, 'Hello مرحبا $_ph שלום tail');
      controller.setHighlights(controller.find('tail'));
      await tester.pump();
      await tester.pump();
      expect(_paintedText(rp.text), 'tail');
    });
  });

  group('rich delegate copy', () {
    // Mutation: the delegate returns `super.getSelectedContent()`.
    testWidgets('Select All and a drag across a flanked keycap copy no '
        'inserted mark', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, _flanked);
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));

      expect(await _selectAllCopy(tester, focus), 'Hello مرحبا x שלום');

      await _dragHelloToEnd(tester, rp);
      final String? dragged = await _copy(tester, focus);
      _expectNoInsertedUnit(dragged);
      expect(dragged, startsWith('ello مرحبا '));
      expect(dragged, endsWith(' שלום'));
    });

    // Mutation: the Select All branch returns
    // `toPlainText(includeSemanticsLabels: false)`.
    testWidgets('Select All held until layout copies the keycap text with no '
        'U+FFFC', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, 'a <kbd>x</kbd> b');
      final RenderParagraph rp = _richLeafHolding(tester, 'a ');
      expect(_layoutText(rp), 'a $_ph b');
      expect(await _selectAllCopy(tester, focus), 'a x b');
      expect(await _selectAllCopyBeforeLayout(tester, focus, rp), 'a x b');

      await _pumpSelection(tester, focus, _flanked);
      final RenderParagraph flanked = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(flanked), contains('$_rlm$_ph$_rlm'));
      expect(
        await _selectAllCopyBeforeLayout(tester, focus, flanked),
        'Hello مرحبا x שלום',
      );
    });

    // Mutations: the delegate reads a paragraph's placeholders from the
    // object replacement characters of its content text (red: the keycap's
    // text takes the author's character's place, `a x b  c`, and its range
    // is `(2, 3)`); the copy keeps the paragraph's own runs apart (red: the
    // copy after layout drops the author's character, `a  b x c`).
    testWidgets('an author-typed object replacement character beside a '
        'keycap is copied as text and the keycap at its own placeholder', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, 'a $_ph b <kbd>x</kbd> c');
      final RenderParagraph rp = _richLeafHolding(tester, 'a ');
      const String content = 'a $_ph b $_ph c';
      expect((rp as MarkdownTextLeaf).leafText, content);
      expect(await _selectAllCopy(tester, focus), 'a $_ph b x c');
      expect(
        await _selectAllCopyBeforeLayout(tester, focus, rp),
        'a $_ph b x c',
      );

      await tester.pump();
      final RenderBox keycap = rp.firstChild!;
      await _doubleClick(
        tester,
        keycap.localToGlobal(keycap.size.center(Offset.zero)),
      );
      expect(await _copy(tester, focus), 'x');
      expect(selectedBaseRangeOf(_richSelectable(tester, rp)), (6, 7));
    });

    // Mutations: the copy leaves out the object replacement characters the
    // delegate finds the selection holding (red: `a x c` for the first case
    // after layout); the selection's extent leaves out its recorded edges
    // (red: ` x c` for the third case after layout).
    testWidgets('Select All copies an author-typed object replacement '
        'character against an inline widget or at either end of its '
        'paragraph, after layout as held until layout', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      for (final (String data, String copied) in <(String, String)>[
        ('a $_ph<kbd>x</kbd> c', 'a ${_ph}x c'),
        ('a <kbd>x</kbd>$_ph c', 'a x$_ph c'),
        ('$_ph <kbd>x</kbd> c', '$_ph x c'),
        ('a <kbd>x</kbd> $_ph', 'a x $_ph'),
      ]) {
        await _pumpSelection(tester, focus, data);
        final RenderParagraph rp = _richLeafHolding(tester, ' ');
        final int length = (rp as MarkdownTextLeaf).leafText.length;
        expect(await _selectAllCopy(tester, focus), copied, reason: data);
        expect(selectedBaseRangeOf(_richSelectable(tester, rp)), (
          0,
          length,
        ), reason: data);
        expect(
          await _selectAllCopyBeforeLayout(tester, focus, rp),
          copied,
          reason: data,
        );
        await tester.pump();
      }
    });

    // Mutations: a drag's edges are not recorded where they fall (red: the
    // drag from before the character copies ` ab`); a word selection that
    // moves the selection keeps the edges of the selection before it (red:
    // `${_ph}x`); a word selection forgets the edges when it leaves the
    // selection as it was (red: ` ab x`).
    testWidgets('a selection holds an author-typed object replacement '
        'character at its paragraph\'s start only when it starts before '
        'that character', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, '$_ph ab <kbd>x</kbd>');
      final RenderParagraph rp = _richLeafHolding(tester, 'ab');
      final String layout = _layoutText(rp);
      final Offset end = _glyphPoint(rp, layout.indexOf('b'), atStart: false);

      await _drag(tester, _glyphPoint(rp, 0, atStart: true), end);
      expect(await _copy(tester, focus), '$_ph ab');
      expect(selectedBaseRangeOf(_richSelectable(tester, rp)), (0, 4));
      await _drag(tester, _glyphPoint(rp, 1, atStart: true), end);
      expect(await _copy(tester, focus), ' ab');

      // A long press selects the word under it with no tap before it: one
      // inside the selection leaves it as it was, and one on the keycap
      // selects the keycap alone.
      expect(await _selectAllCopy(tester, focus), '$_ph ab x');
      await tester.longPressAt(
        _glyphPoint(rp, layout.indexOf('a'), atStart: true),
      );
      await tester.pump();
      expect(await _copy(tester, focus), '$_ph ab x');
      await _drag(tester, _glyphPoint(rp, 0, atStart: true), end);
      final RenderBox keycap = rp.firstChild!;
      await tester.longPressAt(
        keycap.localToGlobal(keycap.size.center(Offset.zero)),
      );
      await tester.pump();
      expect(await _copy(tester, focus), 'x');
    });

    // Mutations: return layout offsets; read a fragment's selection as
    // offsets in its own run.
    testWidgets('selectedBaseRange reports the selection in content '
        'offsets', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, _flanked);
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      final Selectable selectable = _richSelectable(tester, rp);
      const String content = 'Hello مرحبا $_ph שלום';
      expect((rp as MarkdownTextLeaf).leafText, content);
      expect(selectedBaseRangeOf(selectable), isNull);

      // From inside `Hello` to the end: no flank mark is counted.
      await _dragHelloToEnd(tester, rp);
      expect(selectedBaseRangeOf(selectable), (1, content.length));

      // The keycap alone: its placeholder and one past it.
      final RenderBox keycap = rp.firstChild!;
      await _doubleClick(
        tester,
        keycap.localToGlobal(keycap.size.center(Offset.zero)),
      );
      expect(await _copy(tester, focus), 'x');
      final int placeholder = content.indexOf(_ph);
      expect(selectedBaseRangeOf(selectable), (placeholder, placeholder + 1));

      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      expect(selectedBaseRangeOf(selectable), (0, content.length));

      // A drag that starts in the run after the keycap.
      await _pumpSelection(tester, focus, 'a <kbd>x</kbd> bcd');
      final RenderParagraph second = _richLeafHolding(tester, 'bcd');
      final String layout = _layoutText(second);
      expect(layout, 'a $_ph bcd');
      await _drag(
        tester,
        _glyphPoint(second, layout.indexOf('c'), atStart: true),
        _glyphPoint(second, layout.length - 1, atStart: false),
      );
      expect(await _copy(tester, focus), 'cd');
      expect(selectedBaseRangeOf(_richSelectable(tester, second)), (
        layout.indexOf('c'),
        layout.length,
      ));
    });

    // Mutation: a nested selectable whose selection is collapsed gives its
    // placeholder as the range's start.
    testWidgets('a drag that ends at a keycap\'s start or starts at its end '
        'leaves the keycap out of selectedBaseRange', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, 'ab <kbd>x</kbd> cd');
      final RenderParagraph rp = _richLeafHolding(tester, 'ab');
      final RenderParagraph keycap = _richLeafHolding(tester, 'x');
      const String content = 'ab $_ph cd';
      expect((rp as MarkdownTextLeaf).leafText, content);
      final Selectable selectable = _richSelectable(tester, rp);
      final int placeholder = content.indexOf(_ph);

      // From `b` to the start of the keycap's text and back, which leave the
      // keycap unselected.
      await _drag(
        tester,
        _glyphPoint(rp, 1, atStart: true),
        _glyphPoint(keycap, 0, atStart: true),
      );
      expect(await _copy(tester, focus), 'b ');
      expect(selectedBaseRangeOf(selectable), (1, placeholder));
      await _drag(
        tester,
        _glyphPoint(keycap, 0, atStart: true),
        _glyphPoint(rp, 1, atStart: true),
      );
      expect(await _copy(tester, focus), 'b ');
      expect(selectedBaseRangeOf(selectable), (1, placeholder));

      // From the end of the keycap's text, where the keycap reports a
      // collapsed selection, to the end of `cd`.
      await _drag(
        tester,
        _glyphPoint(keycap, 0, atStart: false),
        _glyphPoint(rp, _layoutText(rp).length - 1, atStart: false),
      );
      expect(await _copy(tester, focus), ' cd');
      expect(selectedBaseRangeOf(selectable), (
        placeholder + 1,
        content.length,
      ));
    });

    // Mutation: the composer finds no placeholder for a selectable that owns
    // no render object (the text of the builder's bare `RichText` is then
    // copied after the paragraph's own text, and its placeholder drops out of
    // the range).
    testWidgets('the text a builder\'s inline widgets draw copies in their '
        'places and selects at their placeholders', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      // A `Text` registers the selectable of its own selection container; a
      // bare `RichText` registers its text's fragments, which own no render
      // object.
      await _pumpSelection(
        tester,
        focus,
        r'ab $y$ cd $z$ ef',
        delegates: MarkdownBuilderDelegates(
          mathInlineBuilder:
              (
                BuildContext _,
                MathInlineNode node,
                TextStyle style,
                GestureRecognizer? _,
              ) => WidgetSpan(
                child: node.latex == 'y'
                    ? Text('formula', style: style)
                    : Builder(
                        builder: (BuildContext context) => RichText(
                          text: TextSpan(text: 'bare', style: style),
                          selectionRegistrar: SelectionContainer.maybeOf(
                            context,
                          ),
                          selectionColor: const Color(0x6600AAFF),
                        ),
                      ),
              ),
        ),
      );
      final RenderParagraph rp = _richLeafHolding(tester, 'ab');
      const String content = 'ab $_ph cd $_ph ef';
      expect((rp as MarkdownTextLeaf).leafText, content);
      final RenderParagraph formula = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text('formula'), matching: _richText),
      );
      final RenderParagraph bare = tester.renderObject<RenderParagraph>(
        find.text('bare', findRichText: true),
      );
      expect(formula, isNot(isA<MarkdownTextLeaf>()));
      expect(bare, isNot(isA<MarkdownTextLeaf>()));
      final Selectable selectable = _richSelectable(tester, rp);

      expect(await _selectAllCopy(tester, focus), 'ab formula cd bare ef');

      // From inside the `Text` to the end of `ef`.
      await _drag(
        tester,
        _glyphPoint(formula, 1, atStart: true),
        _glyphPoint(rp, _layoutText(rp).length - 1, atStart: false),
      );
      expect(await _copy(tester, focus), 'ormula cd bare ef');
      expect(selectedBaseRangeOf(selectable), (
        content.indexOf(_ph),
        content.length,
      ));

      // From inside the bare `RichText` to the end of `ef`.
      await _drag(
        tester,
        _glyphPoint(bare, 1, atStart: true),
        _glyphPoint(rp, _layoutText(rp).length - 1, atStart: false),
      );
      expect(await _copy(tester, focus), 'are ef');
      expect(selectedBaseRangeOf(selectable), (
        content.lastIndexOf(_ph),
        content.length,
      ));
    });

    // Mutation: a held Select All reads a nested fast leaf's selected text
    // instead of its content text.
    testWidgets('Select All held until layout copies a nested fast leaf\'s '
        'text', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      const TextStyle style = TextStyle(fontSize: 14);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              focusNode: focus,
              child: MarkdownRichText.rich(
                TextSpan(
                  style: style,
                  children: <InlineSpan>[
                    const TextSpan(text: 'ab '),
                    WidgetSpan(
                      child: Builder(
                        builder: (BuildContext context) => FastMarkdownText(
                          span: const TextSpan(text: 'fast', style: style),
                          plainText: 'fast',
                          effectiveStyle: style,
                          resolvedTextAlign: TextAlign.start,
                          resolvedTextDirection: TextDirection.ltr,
                          resolvedTextScaler: TextScaler.noScaling,
                          selectionRegistrar: SelectionContainer.maybeOf(
                            context,
                          ),
                        ),
                      ),
                    ),
                    const TextSpan(text: ' cd'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      focus.requestFocus();
      await tester.pump();
      final RenderParagraph rp = _richLeafHolding(tester, 'ab');
      expect(
        (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
            .whereType<RenderMarkdownParagraph>(),
        hasLength(1),
      );
      expect(await _selectAllCopy(tester, focus), 'ab fast cd');
      expect(await _selectAllCopyBeforeLayout(tester, focus, rp), 'ab fast cd');
    });

    // Mutation: the held Select All reports the length of the layout text.
    testWidgets('selectedBaseRange spans the content text while a Select All '
        'is held until layout', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, _flanked);
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      final Selectable selectable = _richSelectable(tester, rp);
      final String content = (rp as MarkdownTextLeaf).leafText;
      expect(content, isNot(contains(_rlm)));

      rp.markNeedsLayout();
      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      expect(rp.debugNeedsLayout, isTrue);
      expect(selectedBaseRangeOf(selectable), (0, content.length));
      await tester.pump();
      expect(selectedBaseRangeOf(selectable), (0, content.length));
    });

    // Mutation: find inserted units by span identity when composing the copy
    // (the spacing override rebuilds every span).
    testWidgets('a letter-spacing override that rebuilds every span copies '
        'no inserted unit', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, _flanked, letterSpacing: 1);
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      expect(rp.text.style?.letterSpacing, 1);

      expect(await _selectAllCopy(tester, focus), 'Hello مرحبا x שלום');
      expect(
        await _selectAllCopyBeforeLayout(tester, focus, rp),
        'Hello مرحبا x שלום',
      );
      await tester.pump();
      await _dragHelloToEnd(tester, rp);
      _expectNoInsertedUnit(await _copy(tester, focus));
    });

    // Mutation: strip every directional control code unit from the copy.
    testWidgets('an author-typed U+200F stays in the copy', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(tester, focus, 'a $_rlm b <kbd>x</kbd>');
      final RenderParagraph rp = _richLeafHolding(tester, 'a ');
      expect(_layoutText(rp), 'a $_rlm b $_ph');
      expect(await _selectAllCopy(tester, focus), 'a $_rlm b x');
      expect(
        await _selectAllCopyBeforeLayout(tester, focus, rp),
        'a $_rlm b x',
      );

      await _pumpSelection(
        tester,
        focus,
        'Hello $_rlm مرحبا <kbd>x</kbd> שלום',
      );
      final RenderParagraph flanked = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(flanked), contains('$_rlm$_ph$_rlm'));
      expect(await _selectAllCopy(tester, focus), 'Hello $_rlm مرحبا x שלום');
    });

    // Mutation: the delegate returns `super.getSelectedContent()`.
    testWidgets('a rendered-style copy across a flanked keycap holds no '
        'inserted mark', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pumpSelection(
        tester,
        focus,
        _flanked,
        renderOptions: const MarkdownRenderOptions(
          copyTextStyle: MarkdownTextStyle.rendered,
        ),
      );
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      expect(_layoutText(rp), contains('$_rlm$_ph$_rlm'));
      await _dragHelloToEnd(tester, rp);
      final String? dragged = await _copy(tester, focus);
      _expectNoInsertedUnit(dragged);
      expect(dragged, startsWith('ello مرحبا'));
    });
  });

  group('placement and find', () {
    // Mutations: convert the placed ranges through layoutOffsetOf before the
    // leaf converts them (the paint shifts by the two marks); convert range
    // starts without `afterInserted` (the match after the keycap starts on
    // the trailing mark).
    testWidgets('find paints and reveals exactly the match after a flanked '
        'keycap', (WidgetTester tester) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      final List<Rect> revealed = <Rect>[];
      await _pumpView(
        tester,
        _flankedTail,
        controller: controller,
        onReveal: revealed.add,
      );
      final RenderParagraph rp = _richLeafHolding(tester, 'Hello');
      final String layout = _layoutText(rp);
      expect(layout, contains('$_rlm$_ph$_rlm'));
      final MarkdownTextLeaf leaf = rp as MarkdownTextLeaf;

      final MarkdownBlockNode block = controller.document.blocks.single;
      final String rendered = controller.document.renderedTextOf(block).text;
      final RenderedAlignment? alignment = alignLeavesToRenderedText(
        rendered,
        <String>[leaf.leafText],
      );
      expect(alignment, isNotNull);
      final int afterKeycap = leaf.leafText.indexOf(' שלום');
      expect(
        alignment!.toRendered(0, afterKeycap, isEnd: false),
        rendered.indexOf(' שלום'),
      );

      final List<MarkdownTextMatch> tail = controller.find('tail');
      expect(tail, hasLength(1));
      controller.setHighlights(tail);
      await tester.pump();
      await tester.pump();
      expect(_paintedText(rp.text), 'tail');

      revealed.clear();
      expect(
        await _reveal(
          tester,
          controller.revealMatch(tail.single, duration: Duration.zero),
        ),
        MarkdownRevealResult.matchShown,
      );
      expect(revealed, isNotEmpty);
      final int tailAt = layout.indexOf('tail');
      final Rect expected = rp
          .getBoxesForSelection(
            TextSelection(baseOffset: tailAt, extentOffset: tailAt + 4),
          )
          .first
          .toRect()
          .shift(rp.localToGlobal(Offset.zero));
      final Rect shown = revealed.last;
      expect(shown.left, moreOrLessEquals(expected.left, epsilon: 0.01));
      expect(shown.right, moreOrLessEquals(expected.right, epsilon: 0.01));
      expect(shown.top, moreOrLessEquals(expected.top, epsilon: 0.01));
      expect(shown.bottom, moreOrLessEquals(expected.bottom, epsilon: 0.01));

      final List<MarkdownTextMatch> afterMark = controller.find(' שלום');
      expect(afterMark, hasLength(1));
      controller.setHighlights(afterMark);
      await tester.pump();
      await tester.pump();
      expect(_paintedText(rp.text), ' שלום');
    });
  });

  group('fast leaf', () {
    // Mutation: label the fast leaf from its layout text.
    testWidgets('a fast leaf with inserted units is labelled with content '
        'text', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _isolatedFastLeaf(onSelectionChanged: (SelectedContent? _) {}),
      );
      expect(
        tester.getSemantics(find.byType(MarkdownParagraphLeaf)).label,
        'abc',
      );
      handle.dispose();
    });

    // Mutations: getSelectedContent copies the layout text whole;
    // contentLength reports the layout length; getSelection reports layout
    // offsets.
    testWidgets('the fast selectable works in content offsets', (
      WidgetTester tester,
    ) async {
      String? copied;
      await tester.pumpWidget(
        _isolatedFastLeaf(
          onSelectionChanged: (SelectedContent? content) {
            copied = content?.plainText;
          },
        ),
      );
      final RenderMarkdownParagraph box = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          );
      expect(box.leafText, 'abc');
      final Selectable selectable = box.debugSelectable!;
      expect(selectable.contentLength, 3);
      tester
          .state<SelectableRegionState>(find.byType(SelectableRegion))
          .selectAll(SelectionChangedCause.keyboard);
      await tester.pump();
      expect(copied, 'abc');
      expect(selectable.getSelectedContent()?.plainText, 'abc');
      final SelectedContentRange? range = selectable.getSelection();
      expect(range, isNotNull);
      expect((range!.startOffset, range.endOffset), (0, 3));
    });
  });

  group('tables update', () {
    const String layout = 'a\u2067b\u2069c';
    const TextSpan span = TextSpan(
      text: layout,
      style: TextStyle(fontSize: 14, color: Color(0xFF000000)),
    );
    final InlineRunTables isolated = InlineRunTables(
      insertedOffsets: Int32List.fromList(<int>[1, 3]),
    );

    Future<void> pumpLeaf(WidgetTester tester, Widget leaf) =>
        tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(child: leaf),
          ),
        );

    // Mutation: drop the inserted offsets from the rich leaf's semantics
    // refresh when its tables change.
    testWidgets('the rich leaf relabels when only its inserted offsets '
        'change', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpLeaf(tester, createMarkdownRichText(span, tables: isolated));
      final RenderParagraph rp = tester.renderObject<RenderParagraph>(
        _richText,
      );
      expect(_semanticsLabels(tester), <String>['abc']);
      expect((rp as MarkdownTextLeaf).leafText, 'abc');

      await pumpLeaf(
        tester,
        createMarkdownRichText(span, tables: InlineRunTables.empty),
      );
      expect(
        identical(tester.renderObject<RenderParagraph>(_richText), rp),
        isTrue,
      );
      expect(_semanticsLabels(tester), <String>[layout]);
      expect((rp as MarkdownTextLeaf).leafText, layout);
      handle.dispose();
    });

    // Mutation: drop the semantics refresh from the fast leaf's tables
    // setter when its inserted offsets change.
    testWidgets('the fast leaf relabels when only its inserted offsets '
        'change', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      Widget leaf(InlineRunTables tables) => MarkdownParagraphLeaf(
        text: span,
        plainText: layout,
        textAlign: TextAlign.start,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
        tables: tables,
      );
      await pumpLeaf(tester, leaf(isolated));
      final RenderMarkdownParagraph box = tester
          .renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          );
      expect(
        tester.getSemantics(find.byType(MarkdownParagraphLeaf)).label,
        'abc',
      );

      await pumpLeaf(tester, leaf(InlineRunTables.empty));
      expect(
        identical(
          tester.renderObject<RenderMarkdownParagraph>(
            find.byType(MarkdownParagraphLeaf),
          ),
          box,
        ),
        isTrue,
      );
      expect(
        tester.getSemantics(find.byType(MarkdownParagraphLeaf)).label,
        layout,
      );
      expect(box.leafText, layout);
      handle.dispose();
    });
  });
}
