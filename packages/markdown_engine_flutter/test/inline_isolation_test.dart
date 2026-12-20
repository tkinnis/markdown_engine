import 'dart:ui' as ui show LineMetrics, TextBox;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/block_direction.dart'
    show debugDirectionScopeClosesCalls, debugResetDirectionScopeClosesCalls;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/code_tab_stops.dart'
    show codeTabMetricsOf, nextCodeTabStop;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        MarkdownTextLeaf,
        RenderMarkdownParagraph,
        debugLaidOutPlaceholderDimensions,
        debugRtlPlaceholderProbeCount,
        debugRtlPlaceholderSlots;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineRunTables;
import 'package:markdown_engine_flutter/src/rendered_alignment.dart'
    show alignLeavesToRenderedText;
import 'package:markdown_engine_flutter/src/shifted_runs.dart' show ShiftedRun;
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show
        MarkdownMirroredText,
        MarkdownTextLayout,
        collectPlaceholderOffsets,
        debugResetRtlScopeTreeBuildCount,
        debugRtlScopeTreeBuildCount;

// Inline direction scopes: a `bdi`, a `bdo` and an inline element with a
// valid `dir` isolate their text in both `resolveHtml` modes, with controls
// the view inserts and every reader of the leaves leaves out.

const String _lri = '\u2066';
const String _rli = '\u2067';
const String _pdi = '\u2069';
const String _lro = '\u202D';
const String _rlo = '\u202E';
const String _pdf = '\u202C';
const String _lrm = '\u200E';
const String _rlm = '\u200F';
const String _ph = '\uFFFC';

/// `MarkdownOptions.github()` with the engine tag set, which keeps `bdi`
/// and `bdo`.
final MarkdownOptions _engineSet = const MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

const Color _match = Color(0xFF00AA00);
const Color _current = Color(0xFFAA0000);

/// Pumps [data] in a view 600 wide at the top left, laid out in
/// [direction].
Future<void> _pump(
  WidgetTester tester,
  String data, {
  MarkdownOptions options = const MarkdownOptions(),
  TextDirection direction = TextDirection.ltr,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  MarkdownController? controller,
  FocusNode? focus,
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 600,
              height: 600,
              child: Builder(
                builder: (BuildContext context) => MarkdownView(
                  data,
                  options: options,
                  delegates: delegates,
                  controller: controller,
                  focusNode: focus,
                  selectable: focus != null,
                  renderOptions: renderOptions,
                  theme: MarkdownThemeData.fromTheme(context).copyWith(
                    findMatchColor: _match,
                    currentFindMatchColor: _current,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// A mounted content leaf, fast or rich, read in layout offsets.
final class _Leaf {
  _Leaf(this.box);

  final RenderBox box;

  /// The leaf's layout text, the inserted units included.
  String get layout => switch (box) {
    final RenderMarkdownParagraph p => p.paintedText.toPlainText(
      includeSemanticsLabels: false,
    ),
    final RenderParagraph p => p.text.toPlainText(
      includeSemanticsLabels: false,
    ),
    _ => throw StateError('not a text leaf'),
  };

  /// The leaf's content text.
  String get content => (box as MarkdownTextLeaf).leafText;

  InlineRunTables get tables => (box as dynamic).tables as InlineRunTables;

  List<ui.TextBox> boxes(int start, int end) => switch (box) {
    final RenderMarkdownParagraph p => p.textLayout.boxesForRange(start, end),
    final RenderParagraph p => p.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
    ),
    _ => throw StateError('not a text leaf'),
  };

  ui.TextBox boxAt(int offset) => boxes(offset, offset + 1).first;

  /// The left edge of the glyph at layout offset [offset].
  double leftOf(int offset) => boxAt(offset).left;

  /// The left edge of the first code unit of [text] in the layout text.
  double leftOfText(String text) => leftOf(_indexOf(text));

  /// The leftmost and rightmost edges of [text]'s glyphs.
  (double, double) extentOf(String text) {
    final int start = _indexOf(text);
    double left = double.infinity;
    double right = double.negativeInfinity;
    for (final ui.TextBox b in boxes(start, start + text.length)) {
      left = b.left < left ? b.left : left;
      right = b.right > right ? b.right : right;
    }
    return (left, right);
  }

  int _indexOf(String text) {
    final int at = layout.indexOf(text);
    expect(at, isNonNegative, reason: '"$text" in "$layout"');
    return at;
  }

  /// The global point one pixel inside the glyph at layout offset
  /// [offset], at its logical start ([atStart]) or its logical end.
  Offset glyphPoint(int offset, {required bool atStart}) {
    final ui.TextBox b = boxAt(offset);
    final bool leftEdge = (b.direction == TextDirection.ltr) == atStart;
    return box.localToGlobal(
      Offset(leftEdge ? b.left + 1 : b.right - 1, (b.top + b.bottom) / 2),
    );
  }
}

/// The one content leaf whose layout text holds [needle].
_Leaf _leafHolding(WidgetTester tester, String needle) {
  final List<_Leaf> found = <_Leaf>[
    for (final RenderObject ro
        in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
      if (ro is RenderBox &&
          ro is MarkdownTextLeaf &&
          (ro as MarkdownTextLeaf).isContentLeaf &&
          _Leaf(ro).layout.contains(needle))
        _Leaf(ro),
  ];
  expect(found, hasLength(1), reason: 'one leaf holds "$needle"');
  return found.single;
}

/// The number of times [unit] occurs in [text].
int _count(String text, String unit) => unit.allMatches(text).length;

/// [text] with every isolate, override and pop control removed.
String _withoutControls(String text) =>
    text.replaceAll(RegExp('[\u2066-\u2069\u202A-\u202E]'), '');

/// The code units of [span] drawn with a find fill, in layout order.
String _paintedText(InlineSpan span) {
  final StringBuffer out = StringBuffer();
  void visit(InlineSpan s, bool filled) {
    if (s is PlaceholderSpan) {
      if (filled) {
        out.write(_ph);
      }
      return;
    }
    if (s is! TextSpan) {
      return;
    }
    final Color? fill = s.style?.backgroundColor;
    final bool isFilled = filled || fill == _match || fill == _current;
    final String? text = s.text;
    if (text != null && isFilled) {
      out.write(text);
    }
    for (final InlineSpan child in s.children ?? const <InlineSpan>[]) {
      visit(child, isFilled);
    }
  }

  visit(span, false);
  return out.toString();
}

/// The span a leaf paints, with its find fills.
InlineSpan _painted(_Leaf leaf) => switch (leaf.box) {
  final RenderMarkdownParagraph p => p.paintedText,
  final RenderParagraph p => p.text,
  _ => throw StateError('not a text leaf'),
};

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

Future<String?> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied;
}

Future<String?> _selectAllCopy(WidgetTester tester, FocusNode focus) async {
  focus.requestFocus();
  await tester.pump();
  Actions.invoke(
    focus.context!,
    const SelectAllTextIntent(SelectionChangedCause.keyboard),
  );
  await tester.pump();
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

/// Every semantics label below the root, depth first.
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

/// Expects [text] to hold no isolate, override or pop control.
void _expectNoControl(String? text) {
  expect(text, isNotNull);
  expect(text, isNot(matches(RegExp('[\u2066-\u2069\u202A-\u202E]'))));
}

/// The inline children of [leaf]'s rich paragraph, in logical order.
List<RenderBox> _inlineChildren(_Leaf leaf) {
  final RenderParagraph p = leaf.box as RenderParagraph;
  final List<RenderBox> out = <RenderBox>[];
  RenderBox? child = p.firstChild;
  while (child != null) {
    out.add(child);
    child = p.childAfter(child);
  }
  return out;
}

/// The global left edge of [box].
double _globalLeft(RenderBox box) => box.localToGlobal(Offset.zero).dx;

/// The global left edge of [text]'s glyphs in [leaf].
double _textGlobalLeft(_Leaf leaf, String text) =>
    leaf.box.localToGlobal(Offset(leaf.extentOf(text).$1, 0)).dx;

/// The logical indices of [leaf]'s inline children, ordered left to right.
List<int> _visualOrder(_Leaf leaf) {
  final List<RenderBox> children = _inlineChildren(leaf);
  return List<int>.generate(children.length, (int i) => i)..sort(
    (int a, int b) =>
        _globalLeft(children[a]).compareTo(_globalLeft(children[b])),
  );
}

/// The slot each logical placeholder of [p] takes: its permutation, or the
/// identity when the paragraph keeps the logical order.
List<int> _slots(RenderParagraph p, int count) =>
    debugRtlPlaceholderSlots(p).permutation ??
    List<int>.generate(count, (int i) => i);

const String _userName = 'User <bdi>إيان</bdi>: 3 posts';

void main() {
  group('isolates and overrides', () {
    // Mutation: draw the scope without controls.
    testWidgets('a bdi keeps the text after it out of its run', (
      WidgetTester tester,
    ) async {
      await _pump(tester, _userName);
      final _Leaf leaf = _leafHolding(tester, 'User');
      expect(leaf.layout, 'User $_rliإيان$_pdi: 3 posts');
      final double nameRight = leaf.extentOf('إيان').$2;
      expect(leaf.leftOfText(':'), greaterThanOrEqualTo(nameRight - 0.01));
      expect(leaf.leftOfText('3'), greaterThan(nameRight));
    });

    // Mutation: `rtl` maps to LRI.
    testWidgets('an rtl span in a left-to-right paragraph runs right to left', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        '<span dir="rtl">a, b!</span>',
        options: const MarkdownOptions.github(),
      );
      final _Leaf leaf = _leafHolding(tester, 'a, b!');
      expect(leaf.layout, '${_rli}a, b!$_pdi');
      expect(leaf.leftOfText('!'), lessThan(leaf.leftOfText('a')));
    });

    // Mutation: omit the override.
    testWidgets('a bdo overrides its letters', (WidgetTester tester) async {
      await _pump(tester, '<bdo dir="rtl">abc</bdo>');
      final _Leaf leaf = _leafHolding(tester, 'abc');
      expect(leaf.layout, '$_rli${_rlo}abc$_pdf$_pdi');
      expect(leaf.leftOfText('c'), lessThan(leaf.leftOfText('a')));
    });

    // Mutation: emit no override for `dir="auto"`.
    testWidgets('a bdo with dir auto overrides in its first strong '
        'direction', (WidgetTester tester) async {
      await _pump(
        tester,
        '<bdo dir="auto">abc مرحبا</bdo>',
        options: _engineSet,
        direction: TextDirection.rtl,
      );
      final _Leaf leaf = _leafHolding(tester, 'abc');
      expect(leaf.layout, '$_lri${_lro}abc مرحبا$_pdf$_pdi');
      expect(leaf.leftOfText('a'), lessThan(leaf.leftOfText('c')));
      expect(leaf.leftOfText('م'), lessThan(leaf.leftOfText('ا')));
    });

    // Mutation: no close at the paragraph end.
    testWidgets('an unclosed scope closes at the paragraph end', (
      WidgetTester tester,
    ) async {
      await _pump(tester, 'x <span dir="rtl">a **b** c');
      final String layout = _leafHolding(tester, 'x').layout;
      expect(_count(layout, _rli) + _count(layout, _lri), 1);
      expect(_count(layout, _pdi), 1);
      expect(layout.endsWith(_pdi), isTrue);
    });

    // Mutation: pair the tokens of each sibling list on their own.
    testWidgets('an end tag inside an emphasis ends the isolate there, for '
        'the drawing and the scan alike', (WidgetTester tester) async {
      await _pump(tester, 'x <span dir="rtl">a **b</span> c**');
      final _Leaf leaf = _leafHolding(tester, 'x');
      expect(leaf.layout, 'x ${_rli}a b$_pdi c');
      final (double, double) a = leaf.extentOf('a');
      final double isolateRight = a.$2 > leaf.extentOf('b').$2
          ? a.$2
          : leaf.extentOf('b').$2;
      expect(leaf.leftOfText('c'), greaterThan(isolateRight));

      // The scan stops at the same end tag: nothing strong is inside, so
      // the scope takes the view's direction.
      await _pump(tester, 'x <bdi>. **,</bdi> مرحبا**');
      expect(_leafHolding(tester, 'x').layout, startsWith('x $_lri. ,$_pdi'));
    });

    // Mutation: compute the pairing eagerly in `_buildInlines`.
    testWidgets('a paragraph with no scope never pairs its tokens', (
      WidgetTester tester,
    ) async {
      debugResetDirectionScopeClosesCalls();
      await _pump(tester, 'Hello <b>world</b> <span>x</span> <!-- dir -->');
      expect(_leafHolding(tester, 'Hello').layout, isNot(contains(_pdi)));
      expect(debugDirectionScopeClosesCalls, 0);
      await _pump(tester, 'Hello <bdi>x</bdi>');
      expect(debugDirectionScopeClosesCalls, greaterThan(0));
    });

    // Mutation: gate inline scopes on `resolveHtml`.
    testWidgets('an rtl span isolates in both resolveHtml modes', (
      WidgetTester tester,
    ) async {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.github(),
      ]) {
        await _pump(tester, '<span dir="rtl">a, b!</span>', options: options);
        final _Leaf leaf = _leafHolding(tester, 'a, b!');
        expect(leaf.layout, '${_rli}a, b!$_pdi', reason: '$options');
        expect(leaf.leftOfText('!'), lessThan(leaf.leftOfText('a')));
      }
    });

    // Mutation: consult `htmlTagSet` when `resolveHtml` is off.
    testWidgets('a bdi isolates under the GitHub tag set with resolveHtml '
        'off', (WidgetTester tester) async {
      await _pump(
        tester,
        _userName,
        options: const MarkdownOptions(htmlTagSet: MarkdownHtmlTagSet.github),
      );
      expect(
        _leafHolding(tester, 'User').layout,
        'User $_rliإيان$_pdi: 3 posts',
      );
    });

    // Mutations: accept only the converter's `<span dir>` tokens as
    // candidates (the Markdown paragraph); drop the scope tokens around
    // typed nodes (the HTML block).
    testWidgets('a subscript with dir isolates in the text run in a '
        'Markdown paragraph and in an HTML block', (WidgetTester tester) async {
      for (final String data in <String>[
        'x <sub dir="rtl">a, b!</sub>',
        '<p>x <sub dir="rtl">a, b!</sub></p>',
      ]) {
        await _pump(tester, data, options: const MarkdownOptions.github());
        final _Leaf leaf = _leafHolding(tester, 'a, b!');
        expect(leaf.layout, 'x ${_rli}a, b!$_pdi', reason: data);
        expect(
          leaf.leftOfText('!'),
          lessThan(leaf.leftOfText('a')),
          reason: data,
        );
        final int a = leaf.layout.indexOf('a');
        expect(
          leaf.tables.shiftedRuns.any(
            (ShiftedRun run) => run.start <= a && run.end >= a + 5,
          ),
          isTrue,
          reason: data,
        );
      }
    });
  });

  group('flanking inside scopes', () {
    // Mutation: flank against the paragraph's direction (the keycap takes
    // U+200F marks the scope's own direction makes needless).
    testWidgets('a keycap inside an rtl span sits where it sits in a '
        'right-to-left paragraph', (WidgetTester tester) async {
      Future<(_Leaf, double)> keycapIn(
        String data,
        TextDirection direction,
      ) async {
        await _pump(
          tester,
          data,
          options: const MarkdownOptions.github(),
          direction: direction,
        );
        final _Leaf leaf = _leafHolding(tester, 'مرحبا');
        return (leaf, leaf.leftOfText(_ph));
      }

      final (_Leaf scoped, double scopedKey) = await keycapIn(
        '<span dir="rtl">مرحبا <kbd>x</kbd> שלום</span>',
        TextDirection.ltr,
      );
      expect(scoped.layout, '$_rliمرحبا $_ph שלום$_pdi');
      expect(scopedKey, greaterThan(scoped.extentOf('שלום').$2));
      expect(scopedKey, lessThan(scoped.extentOf('مرحبا').$1));

      final (_Leaf paragraph, double paragraphKey) = await keycapIn(
        'مرحبا <kbd>x</kbd> שלום',
        TextDirection.rtl,
      );
      expect(paragraphKey, greaterThan(paragraph.extentOf('שלום').$2));
      expect(paragraphKey, lessThan(paragraph.extentOf('مرحبا').$1));
    });

    // Mutation: let text inside a scope set the paragraph's first strong
    // letter (the base turns right-to-left and the keycap is flanked).
    testWidgets('text inside a scope does not decide the paragraph\'s auto '
        'base', (WidgetTester tester) async {
      await _pump(
        tester,
        '<bdi>مرحبا</bdi> Hello שלום <kbd>x</kbd> end',
        options: _engineSet,
      );
      final _Leaf leaf = _leafHolding(tester, 'Hello');
      expect(leaf.layout, isNot(contains(_rlm)));
      expect(leaf.layout, isNot(contains(_lrm)));
      expect(leaf.leftOfText(_ph), greaterThan(leaf.extentOf('שלום').$2));

      await _pump(tester, 'Hello שלום <kbd>x</kbd> end', options: _engineSet);
      final _Leaf plain = _leafHolding(tester, 'Hello');
      expect(plain.leftOfText(_ph), greaterThan(plain.extentOf('שלום').$2));
    });

    // Mutation: the text inside an isolate resolves the context after an
    // atom waiting outside it (the keycap is flanked with U+200F).
    testWidgets('an isolate is one neutral to an atom before it', (
      WidgetTester tester,
    ) async {
      await _pump(tester, 'abc مرحبا <kbd>x</kbd> <bdi>שלום</bdi>');
      final _Leaf leaf = _leafHolding(tester, 'abc');
      expect(leaf.layout, 'abc مرحبا $_ph $_rliשלום$_pdi');
      expect(
        leaf.leftOfText(_ph),
        greaterThanOrEqualTo(leaf.extentOf('مرحبا').$2 - 0.01),
      );
    });

    // Mutation: keep the context the isolate's last letter gives after its
    // close (the keycap's neighbours agree right to left and it is flanked
    // with U+200F).
    testWidgets('an isolate is one neutral to an atom after it', (
      WidgetTester tester,
    ) async {
      await _pump(tester, 'abc <bdi>שלום</bdi> <kbd>x</kbd> مرحبا');
      final _Leaf leaf = _leafHolding(tester, 'abc');
      expect(leaf.layout, 'abc $_rliשלום$_pdi $_ph مرحبا');
      expect(leaf.leftOfText(_ph), lessThan(leaf.extentOf('مرحبا').$1));
    });

    // Mutation: let a keycap's text inside a scope set the paragraph's
    // first strong letter (the base turns right-to-left and the second
    // keycap is flanked).
    testWidgets('a keycap\'s text inside a scope does not decide the '
        'paragraph\'s auto base', (WidgetTester tester) async {
      await _pump(
        tester,
        '<bdi><kbd>مرحبا</kbd></bdi> Hello שלום <kbd>x</kbd> end',
      );
      final _Leaf leaf = _leafHolding(tester, 'Hello');
      expect(leaf.layout, '$_rli$_ph$_pdi Hello שלום $_ph end');
      expect(
        leaf.leftOfText('$_ph end'),
        greaterThan(leaf.extentOf('שלום').$2),
      );
    });

    // Mutation: flank an atom inside an override scope (a `bdo` sets the
    // direction of everything in it, so the keycap takes U+200E for
    // nothing).
    testWidgets('an atom inside a bdo is never flanked', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '<bdo dir="rtl">abc <kbd>x</kbd> def</bdo>');
      final _Leaf leaf = _leafHolding(tester, 'abc');
      expect(leaf.layout, '$_rli${_rlo}abc $_ph def$_pdf$_pdi');
      expect(leaf.leftOfText(_ph), lessThan(leaf.leftOfText('a')));
      expect(leaf.leftOfText(_ph), greaterThan(leaf.leftOfText('d')));
    });
  });

  group('the scope scan', () {
    // Mutation: scan into a nested scope instead of skipping it (the bdi
    // takes the Arabic letters and opens with RLI).
    testWidgets('an auto scope skips a scope nested in it', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '<bdi><span dir="rtl">مرحبا</span> abc</bdi>');
      expect(
        _leafHolding(tester, 'abc').layout,
        '$_lri$_rliمرحبا$_pdi abc$_pdi',
      );
    });

    // Mutation: skip every nested scope, a bdo with no dir included (the
    // bdi takes `abc` and opens with LRI).
    testWidgets('an auto scope reads a bdo with no dir nested in it', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '<bdi><bdo>مرحبا</bdo> abc</bdi>');
      expect(
        _leafHolding(tester, 'abc').layout,
        '$_rli$_rli$_rloمرحبا$_pdf$_pdi abc$_pdi',
      );
    });

    // Mutation: leave code spans out of the scan (the bdi takes `abc` and
    // opens with LRI).
    testWidgets('a code span decides an auto scope', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '<bdi>`مرحبا` abc</bdi>');
      expect(_leafHolding(tester, 'abc').layout, '$_rliمرحبا abc$_pdi');
    });
  });

  group('widgets inside scopes', () {
    // Mutation: build the atom's content under the paragraph's
    // Directionality.
    testWidgets('a keycap with dir lays out its text in that direction and '
        'sits where a keycap with none sits', (WidgetTester tester) async {
      Future<(RenderParagraph, double)> keycap(String data) async {
        await _pump(
          tester,
          'x $data y',
          options: const MarkdownOptions.github(),
        );
        final _Leaf leaf = _leafHolding(tester, 'x');
        final RenderParagraph inner =
            (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
                .whereType<RenderParagraph>()
                .singleWhere(
                  (RenderParagraph p) =>
                      p.text.toPlainText(includeSemanticsLabels: false) == 'ab',
                );
        // The keycap's left edge, less the advance of the isolate control
        // before it, which the test font draws with a sliver of width.
        final int key = leaf.layout.indexOf(_ph);
        final double controls = key > 0 && leaf.layout[key - 1] == _rli
            ? leaf.boxAt(key - 1).right - leaf.boxAt(key - 1).left
            : 0;
        return (inner, leaf.leftOf(key) - controls);
      }

      final (RenderParagraph scoped, double scopedAt) = await keycap(
        '<kbd dir="rtl">ab</kbd>',
      );
      expect(scoped.textDirection, TextDirection.rtl);
      final (RenderParagraph plain, double plainAt) = await keycap(
        '<kbd>ab</kbd>',
      );
      expect(plain.textDirection, TextDirection.ltr);
      expect(scopedAt, moreOrLessEquals(plainAt, epsilon: 0.01));
    });

    // Mutation: leave `WidgetSpan` children unwrapped.
    testWidgets('an image builder and an abbreviation builder inside an rtl '
        'span read its direction', (WidgetTester tester) async {
      final List<TextDirection> image = <TextDirection>[];
      final List<TextDirection> abbr = <TextDirection>[];
      await _pump(
        tester,
        'x <span dir="rtl">y ![i](i.png) <abbr title="t">z</abbr></span> '
        '![o](o.png)',
        options: _engineSet,
        delegates: MarkdownBuilderDelegates(
          imageBuilder: (BuildContext context, ImageNode node) => Builder(
            builder: (BuildContext inner) {
              if (node.destination == 'i.png') {
                image.add(Directionality.of(inner));
              }
              return const SizedBox(width: 8, height: 8);
            },
          ),
          abbrBuilder: (BuildContext context, AbbrInlineNode node, Widget c) =>
              Builder(
                builder: (BuildContext inner) {
                  abbr.add(Directionality.of(inner));
                  return c;
                },
              ),
        ),
      );
      expect(image, isNotEmpty);
      expect(image.toSet(), <TextDirection>{TextDirection.rtl});
      expect(abbr, isNotEmpty);
      expect(abbr.toSet(), <TextDirection>{TextDirection.rtl});
    });
  });

  group('readers leave the controls out', () {
    // Mutation: `assembleInlineSemantics` keeps inserted units inside a
    // control.
    testWidgets('a scope inside a link: the link is labelled with its text '
        'and takes one Tab stop', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pump(
        tester,
        '<a href="/x"><span dir="rtl">t</span></a>',
        options: const MarkdownOptions.github(),
        delegates: MarkdownBuilderDelegates(
          onTapLink: (String destination, String? title) {},
        ),
      );
      expect(_leafHolding(tester, 't').layout, '${_rli}t$_pdi');
      final List<SemanticsNode> links = <SemanticsNode>[];
      bool visit(SemanticsNode node) {
        if (node.getSemanticsData().flagsCollection.isLink) {
          links.add(node);
        }
        node.visitChildren(visit);
        return true;
      }

      tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!
          .visitChildren(visit);
      expect(links, hasLength(1));
      expect(links.single.getSemanticsData().label, 't');

      final Set<FocusNode> stops = <FocusNode>{};
      for (int i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final FocusNode? focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) {
          stops.add(focused);
        }
      }
      expect(stops, hasLength(1));
      handle.dispose();
    });

    // Mutation: `_MarkdownTextSelectable` copies `_plainText` whole.
    testWidgets('Select All and a drag over a fast leaf copy no control', (
      WidgetTester tester,
    ) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pump(tester, _userName, focus: focus);
      final _Leaf leaf = _leafHolding(tester, 'User');
      expect(leaf.box, isA<RenderMarkdownParagraph>());
      expect(leaf.layout, contains(_rli));
      expect(await _selectAllCopy(tester, focus), 'User إيان: 3 posts');
      await _drag(
        tester,
        leaf.glyphPoint(leaf.layout.indexOf('ser'), atStart: true),
        leaf.glyphPoint(leaf.layout.length - 1, atStart: false),
      );
      final String? dragged = await _copy(tester, focus);
      _expectNoControl(dragged);
      expect(dragged, 'ser إيان: 3 posts');
    });

    // Mutations: `getSelection()` reports layout offsets; `contentLength`
    // reports the layout length.
    testWidgets('a rendered-style drag over a fast leaf copies the rendered '
        'slice', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await _pump(
        tester,
        _userName,
        focus: focus,
        renderOptions: const MarkdownRenderOptions(
          copyTextStyle: MarkdownTextStyle.rendered,
        ),
      );
      final _Leaf leaf = _leafHolding(tester, 'User');
      expect(leaf.box, isA<RenderMarkdownParagraph>());
      final int end = leaf.layout.length - 1;
      focus.requestFocus();
      await tester.pump();
      await _drag(
        tester,
        leaf.glyphPoint(leaf.layout.indexOf('ser'), atStart: true),
        leaf.glyphPoint(end, atStart: false),
      );
      expect(await _copy(tester, focus), 'ser إيان: 3 posts');
      await _drag(
        tester,
        leaf.glyphPoint(leaf.layout.indexOf('يان'), atStart: true),
        leaf.glyphPoint(end, atStart: false),
      );
      expect(await _copy(tester, focus), 'يان: 3 posts');
      // A drag that ends inside the paragraph maps both of its ends.
      await _drag(
        tester,
        leaf.glyphPoint(leaf.layout.indexOf('يان'), atStart: true),
        leaf.glyphPoint(leaf.layout.indexOf('3'), atStart: false),
      );
      expect(await _copy(tester, focus), 'يان: 3');
    });

    // Mutation: `leafText` returns layout text.
    testWidgets('find across the isolate boundary paints and places', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(tester, _userName, controller: controller);
      final _Leaf leaf = _leafHolding(tester, 'User');
      expect(leaf.content, 'User إيان: 3 posts');
      final String rendered = controller.document
          .renderedTextOf(controller.document.blocks.single)
          .text;
      expect(
        alignLeavesToRenderedText(rendered, <String>[leaf.content]),
        isNotNull,
      );
      final List<MarkdownTextMatch> matches = controller.find('User إيان');
      expect(matches, hasLength(1));
      controller.setHighlights(matches);
      await tester.pump();
      await tester.pump();
      expect(_withoutControls(_paintedText(_painted(leaf))), 'User إيان');
    });

    // Mutation: split pieces at inserted offsets instead of removing them.
    testWidgets('find after a keycap and an isolate paints exactly the name', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        '<kbd>Ctrl C</kbd> <bdi>إيان</bdi>',
        controller: controller,
      );
      final _Leaf leaf = _leafHolding(tester, 'إيان');
      expect(leaf.layout, '$_ph $_rliإيان$_pdi');
      final String rendered = controller.document
          .renderedTextOf(controller.document.blocks.single)
          .text;
      expect(rendered, 'Ctrl C إيان');
      expect(
        alignLeavesToRenderedText(rendered, <String>[leaf.content]),
        isNotNull,
      );
      final List<MarkdownTextMatch> matches = controller.find('إيان');
      expect(matches, hasLength(1));
      controller.setHighlights(matches);
      await tester.pump();
      await tester.pump();
      expect(_paintedText(_painted(leaf)), 'إيان');
    });

    // Mutation: count inserted offsets as text in
    // `assembleInlineSemantics`.
    testWidgets('the semantics of a paragraph with an isolate and a footnote '
        'reference hold no control', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pump(tester, 'User <bdi>إيان</bdi>[^1] posts\n\n[^1]: note');
      expect(_leafHolding(tester, 'User').layout, contains(_rli));
      final List<String> labels = _semanticsLabels(tester);
      for (final String label in labels) {
        _expectNoControl(label);
      }
      expect(labels, contains('User إيان'));
      expect(labels.where((String l) => l.startsWith(' posts')), isNotEmpty);
      handle.dispose();
    });

    // Guard: the code-tab offsets are layout offsets, which count the
    // isolate controls. Mutation: record code-tab offsets as content
    // offsets.
    testWidgets('an inline-code tab after an isolate ends on its stop', (
      WidgetTester tester,
    ) async {
      await _pump(tester, '<bdi>إيان</bdi> `a\tb`');
      final _Leaf leaf = _leafHolding(tester, 'a\tb');
      final RenderMarkdownParagraph p = leaf.box as RenderMarkdownParagraph;
      expect(leaf.layout, '$_rliإيان$_pdi a\tb');
      final int tab = leaf.layout.indexOf('\t');
      final ui.LineMetrics line = p.textLayout.lineMetrics.first;
      final double x = leaf.leftOf(tab) - line.left;
      final ({double unit, double halfCh, double tabAdvance}) m =
          codeTabMetricsOf(
            _styleAt(p.paintedText, tab - 1),
            p.textLayout.textScaler,
          );
      final double stop = nextCodeTabStop(x, m.unit, m.halfCh);
      expect(stop % (8 * m.unit), moreOrLessEquals(0, epsilon: 0.01));
      expect(
        leaf.leftOf(tab + 1) - line.left,
        moreOrLessEquals(stop, epsilon: 0.01),
      );
    });
  });
  group('the placeholder permutation over the scope tree', () {
    // Guard: each keycap anchors on a space inside its own scope, so the
    // keycaps keep these places when the walks cross the inserted controls
    // as glyph neighbours or a placeholder after the isolate counts as
    // inside it; the case pins that the scope tree keeps them there.
    testWidgets('keycaps inside and after an ltr span of a right-to-left '
        'paragraph keep their places', (WidgetTester tester) async {
      await _pump(
        tester,
        'مرحبا <span dir="ltr">a <kbd>x</kbd> b</span> <kbd>y</kbd>',
        direction: TextDirection.rtl,
      );
      final _Leaf leaf = _leafHolding(tester, 'مرحبا');
      expect(leaf.layout, 'مرحبا ${_lri}a $_ph b$_pdi $_ph');
      final [RenderBox x, RenderBox y] = _inlineChildren(leaf);
      expect(
        _textGlobalLeft(leaf, 'مرحبا'),
        greaterThan(_textGlobalLeft(leaf, 'b')),
      );
      expect(_textGlobalLeft(leaf, 'b'), greaterThan(_globalLeft(x)));
      expect(_globalLeft(x), greaterThan(_textGlobalLeft(leaf, 'a')));
      expect(_textGlobalLeft(leaf, 'a'), greaterThan(_globalLeft(y)));
    });

    // Mutation: fall back to the paragraph's direction instead of the
    // innermost scope's. A backward walk let across the scope's start meets
    // the right-to-left space before the isolate, which never anchors a
    // left-to-right keycap, so that mutation leaves the case green.
    testWidgets('two keycaps inside an ltr span of a right-to-left '
        'paragraph run left to right', (WidgetTester tester) async {
      await _pump(
        tester,
        'مرحبا <span dir="ltr"><kbd>xxx</kbd> <kbd>y</kbd></span>',
        direction: TextDirection.rtl,
      );
      final _Leaf leaf = _leafHolding(tester, 'مرحبا');
      expect(leaf.layout, 'مرحبا $_lri$_ph $_ph$_pdi');
      final List<RenderBox> keycaps = _inlineChildren(leaf);
      final [RenderBox xxx, RenderBox y] = keycaps;
      expect(_globalLeft(xxx), lessThan(_globalLeft(y)));
      expect(_globalLeft(y), lessThan(_textGlobalLeft(leaf, 'مرحبا')));
      final RenderParagraph p = leaf.box as RenderParagraph;
      final List<int> slots = _slots(p, keycaps.length);
      final List<PlaceholderDimensions> dims =
          debugLaidOutPlaceholderDimensions(p)!;
      for (int i = 0; i < keycaps.length; i++) {
        expect(dims[slots[i]].size, keycaps[i].size, reason: 'keycap $i');
      }
    });

    // Mutation: `remLogical` runs do not break at isolate boundaries (the
    // second input's keycaps, which have no neighbour to anchor on, run as
    // one reversed run, `[3, 2, 1, 0]`; the first input's anchor on their
    // spaces).
    testWidgets('two sibling rtl spans in a left-to-right paragraph reverse '
        'each its own keycaps', (WidgetTester tester) async {
      for (final String data in <String>[
        '<span dir="rtl"><kbd>1</kbd> <kbd>2</kbd></span> '
            '<span dir="rtl"><kbd>3</kbd> <kbd>4</kbd></span>',
        '<span dir="rtl"><kbd>1</kbd><kbd>2</kbd></span> '
            '<span dir="rtl"><kbd>3</kbd><kbd>4</kbd></span>',
      ]) {
        await _pump(tester, data);
        final _Leaf leaf = _leafHolding(tester, _ph);
        expect(_count(leaf.layout, _rli), 2, reason: data);
        expect(_visualOrder(leaf), <int>[1, 0, 3, 2], reason: data);
      }
    });

    // Mutation: the permutation reads the paragraph's placeholders from the
    // object replacement characters of its layout text (red: five against
    // four keycaps, so no permutation is taken).
    testWidgets('an author-typed object replacement character leaves the '
        'keycaps of an rtl span in their order', (WidgetTester tester) async {
      Future<({List<int> order, List<int> slots})> orderOf(String data) async {
        await _pump(tester, data);
        final _Leaf leaf = _leafHolding(tester, _rli);
        final RenderParagraph p = leaf.box as RenderParagraph;
        final List<RenderBox> keycaps = _inlineChildren(leaf);
        expect(keycaps, hasLength(4), reason: data);
        final List<int> slots = _slots(p, keycaps.length);
        final List<PlaceholderDimensions> dims =
            debugLaidOutPlaceholderDimensions(p)!;
        for (int i = 0; i < keycaps.length; i++) {
          expect(dims[slots[i]].size, keycaps[i].size, reason: '$data: $i');
        }
        return (order: _visualOrder(leaf), slots: slots);
      }

      const String keycaps =
          '<span dir="rtl"><kbd>1</kbd> <kbd>22</kbd></span> '
          '<span dir="rtl"><kbd>333</kbd> <kbd>4444</kbd></span>';
      final ({List<int> order, List<int> slots}) plain = await orderOf(keycaps);
      expect(plain.order, <int>[1, 0, 3, 2]);
      final ({List<int> order, List<int> slots}) authored = await orderOf(
        '$keycaps $_ph',
      );
      expect(authored.order, plain.order);
      expect(authored.slots, plain.slots);
    });

    // Mutation: override scopes take the scan's direction instead of
    // forcing theirs (the second input's letters give the scan left to
    // right; the first input's scan falls back to the scope's direction).
    testWidgets('keycaps inside an rtl bdo in a left-to-right paragraph run '
        'right to left', (WidgetTester tester) async {
      for (final String data in <String>[
        '<bdo dir="rtl"><kbd>1</kbd><kbd>2</kbd></bdo>',
        '<bdo dir="rtl">abc <kbd>1</kbd> <kbd>2</kbd> def</bdo>',
      ]) {
        await _pump(tester, data);
        final _Leaf leaf = _leafHolding(tester, _ph);
        expect(leaf.layout, startsWith('$_rli$_rlo'), reason: data);
        final [RenderBox one, RenderBox two] = _inlineChildren(leaf);
        expect(_globalLeft(two), lessThan(_globalLeft(one)), reason: data);
      }
    });

    // Mutation: the mirror lays its copy out with the logical placeholder
    // dimensions instead of the permuted ones the paragraph painted with.
    testWidgets('the mirror places every keycap\'s placeholder where the '
        'paragraph places the keycap', (WidgetTester tester) async {
      int permuted = 0;
      for (final (String data, TextDirection direction)
          in <(String, TextDirection)>[
            (
              'مرحبا <span dir="ltr">a <kbd>xxx</kbd> b</span> <kbd>y</kbd>',
              TextDirection.rtl,
            ),
            (
              'مرحبا <span dir="ltr"><kbd>xxx</kbd> <kbd>y</kbd></span>',
              TextDirection.rtl,
            ),
            (
              '<span dir="rtl"><kbd>1</kbd> <kbd>22</kbd></span> '
                  '<span dir="rtl"><kbd>333</kbd> <kbd>4444</kbd></span>',
              TextDirection.ltr,
            ),
            (
              '<bdo dir="rtl"><kbd>1</kbd><kbd>222</kbd></bdo>',
              TextDirection.ltr,
            ),
          ]) {
        await _pump(tester, data, direction: direction);
        final _Leaf leaf = _leafHolding(tester, _ph);
        final RenderParagraph p = leaf.box as RenderParagraph;
        final List<RenderBox> keycaps = _inlineChildren(leaf);
        final List<int> slots = _slots(p, keycaps.length);
        final List<PlaceholderDimensions> dims =
            debugLaidOutPlaceholderDimensions(p)!;
        final List<int> offsets = collectPlaceholderOffsets(leaf.layout);
        final MarkdownMirroredText mirror =
            ((p as dynamic).textLayout as MarkdownTextLayout).mirror(p.text);
        for (int i = 0; i < keycaps.length; i++) {
          final int slot = slots[i];
          if (slot != i) {
            permuted++;
          }
          expect(dims[slot].size, keycaps[i].size, reason: '$data: $i');
          final ui.TextBox box = mirror
              .boxesForRange(offsets[slot], offsets[slot] + 1)
              .single;
          final Offset at = (keycaps[i].parentData! as TextParentData).offset!;
          expect(
            box.left,
            moreOrLessEquals(at.dx, epsilon: 0.01),
            reason: '$data: $i',
          );
          expect(
            box.right,
            moreOrLessEquals(at.dx + keycaps[i].size.width, epsilon: 0.01),
            reason: '$data: $i',
          );
        }
      }
      // Keycaps of different widths take permuted slots, so a mirror laid
      // out with the logical dimensions moves them.
      expect(permuted, greaterThan(0));
    });

    // Mutation: build the scope tree for every right-to-left line.
    testWidgets('a right-to-left paragraph with keycaps and no inserted '
        'control builds no scope tree', (WidgetTester tester) async {
      debugResetRtlScopeTreeBuildCount();
      await _pump(
        tester,
        'مرحبا <kbd>x</kbd> <kbd>yy</kbd>',
        direction: TextDirection.rtl,
      );
      final _Leaf plain = _leafHolding(tester, 'مرحبا');
      expect(
        debugRtlPlaceholderProbeCount(plain.box as RenderParagraph),
        greaterThan(0),
      );
      expect(debugRtlScopeTreeBuildCount, 0);

      await _pump(
        tester,
        'مرحبا <span dir="ltr"><kbd>xxx</kbd> <kbd>y</kbd></span>',
        direction: TextDirection.rtl,
      );
      expect(debugRtlScopeTreeBuildCount, greaterThan(0));
    });
  });
}

/// The effective style of the character at [offset] of [root].
TextStyle _styleAt(InlineSpan root, int offset) {
  int at = 0;
  TextStyle? found;
  bool walk(InlineSpan span, TextStyle style) {
    if (span is! TextSpan) {
      at += 1;
      return at <= offset;
    }
    final TextStyle merged = span.style == null
        ? style
        : style.merge(span.style);
    final String? text = span.text;
    if (text != null) {
      if (offset < at + text.length) {
        found = merged;
        return false;
      }
      at += text.length;
    }
    for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
      if (!walk(child, merged)) {
        return false;
      }
    }
    return true;
  }

  walk(root, const TextStyle());
  return found!;
}
