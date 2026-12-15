import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/code_tab_stops.dart'
    show
        debugCodeTabStopArithmeticLineCount,
        debugCodeTabStopLineCacheLength,
        debugCodeTabStopLineLayoutCount,
        debugCodeTabStopMeasuredCodeUnits,
        debugCodeTabStopStyleCacheLength,
        debugForceMeasuredCodeTabStops,
        layoutCodeTabStopsText,
        nextCodeTabStop;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show RenderHorizontalOverflowBox, RenderMarkdownParagraph;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

// The test font draws every glyph, the space and the tab one em wide, so a
// 10 px code style is monospace with a 10 px glyph.
const double _glyph = 10;
const TextStyle _code = TextStyle(fontSize: 10, color: Color(0xFF000000));
const double _overrideLetterSpacing = 2;
const double _overrideWordSpacing = 4;

/// The space advance a stop interval counts eight of, with the overrides'
/// letter and word spacing when they apply.
double _unit({required bool overrides}) =>
    overrides ? _glyph + _overrideLetterSpacing + _overrideWordSpacing : _glyph;

Future<RenderParagraph> _pump(
  WidgetTester tester,
  Widget text, {
  bool overrides = false,
  TextDirection direction = TextDirection.ltr,
}) async {
  await tester.pumpWidget(
    MediaQuery(
      data: overrides
          ? const MediaQueryData(
              letterSpacingOverride: _overrideLetterSpacing,
              wordSpacingOverride: _overrideWordSpacing,
            )
          : const MediaQueryData(),
      child: Directionality(
        textDirection: direction,
        child: DefaultTextStyle(
          style: _code,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 600, child: text),
          ),
        ),
      ),
    ),
  );
  return tester.renderObject<RenderParagraph>(
    find.descendant(
      of: find.byType(MarkdownRichText),
      matching: find.byWidgetPredicate((Widget w) => w is RichText),
    ),
  );
}

double _caret(RenderParagraph p, int offset) =>
    p.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dx;

TextBox _box(RenderParagraph p, int start, int end) {
  final List<TextBox> boxes = p.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  );
  return TextBox.fromLTRBD(
    boxes
        .map((TextBox b) => b.left)
        .reduce((double a, double b) => a < b ? a : b),
    boxes.first.top,
    boxes
        .map((TextBox b) => b.right)
        .reduce((double a, double b) => a > b ? a : b),
    boxes.first.bottom,
    boxes.first.direction,
  );
}

/// The caret before [offset] in units from the paragraph's start edge.
double _unitsAt(RenderParagraph p, int offset, {required bool overrides}) =>
    _caret(p, offset) / _unit(overrides: overrides);

/// A span of a [TextSpan] subclass, which the tab stops leave as it is.
class _OpaqueSpan extends TextSpan {
  const _OpaqueSpan({super.text});
}

/// [span] laid out 600 wide in [direction], as a paragraph aligned to its
/// start.
TextPainter _layout(InlineSpan span, TextDirection direction) =>
    TextPainter(text: span, textDirection: direction)
      ..layout(minWidth: 600, maxWidth: 600);

/// Expects every tab in [painter]'s text to end at the first multiple of
/// eight [unit]s at least [halfCh] past its start, measured from the
/// paragraph's start edge, where the start of a tab that starts a line is
/// that edge.
void _expectStops(
  TextPainter painter,
  TextDirection direction, {
  required double unit,
  required double halfCh,
  required String reason,
}) {
  final String text = painter.text!.toPlainText();
  final bool ltr = direction == TextDirection.ltr;
  TextBox box(int offset) => painter
      .getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      )
      .first;
  int checked = 0;
  for (
    int tab = text.indexOf('\t');
    tab >= 0;
    tab = text.indexOf('\t', tab + 1)
  ) {
    final TextBox own = box(tab);
    final bool leads = tab == 0 || box(tab - 1).top != own.top;
    final double start = ltr
        ? (leads ? 0 : own.left)
        : painter.width - own.right;
    final double end = ltr ? own.right : painter.width - own.left;
    final double stops = end / (8 * unit);
    final String at = '$reason, tab at $tab';
    expect(stops, closeTo(stops.roundToDouble(), 1e-4), reason: at);
    expect(stops.round(), greaterThanOrEqualTo(1), reason: at);
    expect(end - start, greaterThanOrEqualTo(halfCh - 1e-3), reason: at);
    expect(end - 8 * unit - start, lessThan(halfCh + 1e-3), reason: at);
    checked++;
  }
  expect(checked, greaterThan(0), reason: reason);
}

List<double> _tabSpacings(InlineSpan span) {
  final List<double> out = <double>[];
  void walk(InlineSpan node, double? inherited) {
    if (node is! TextSpan) {
      return;
    }
    final double? own = node.style?.letterSpacing ?? inherited;
    if (node.text == '\t') {
      out.add(own ?? 0);
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      walk(child, own);
    }
  }

  walk(span, null);
  return out;
}

/// Advance of [text][start, end) laid out alone in [style].
double _advance(String text, TextStyle style, [int start = 0, int? end]) {
  final TextPainter painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  final List<TextBox> boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end ?? text.length),
  );
  painter.dispose();
  return boxes.fold(0, (double sum, TextBox b) => sum + b.right - b.left);
}

/// The first multiple of [interval] at least [gap] past [x], written out here
/// so the cases do not read the stop arithmetic they test.
double _expectedStop(double x, double interval, double gap) {
  double stop = interval;
  while (stop - x < gap - 1e-9) {
    stop += interval;
  }
  return stop;
}

Directory? _materialFonts() {
  final List<String> roots = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final String root)
      '$root/bin/cache/artifacts/material_fonts',
  ];
  Directory current = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 10; i++) {
    roots
      ..add('${current.path}/bin/cache/artifacts/material_fonts')
      ..add('${current.path}/cache/artifacts/material_fonts');
    current = current.parent;
  }
  for (final String path in roots) {
    if (Directory(path).existsSync()) {
      return Directory(path);
    }
  }
  return null;
}

Future<void> _notifySystemFontsChanged(WidgetTester tester) async {
  final Completer<void> done = Completer<void>();
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.system.name,
    SystemChannels.system.codec.encodeMessage(<String, Object>{
      'type': 'fontsChange',
    }),
    (ByteData? _) {
      if (!done.isCompleted) {
        done.complete();
      }
    },
  );
  await done.future;
}

void main() {
  // A proportional face for the measured cases.
  const String roboto = 'Roboto';
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final Directory? fonts = _materialFonts();
    expect(fonts, isNotNull, reason: 'the SDK ships Roboto with its fonts');
    final FontLoader loader = FontLoader(roboto);
    for (final String name in <String>[
      'Roboto-Regular.ttf',
      'Roboto-Bold.ttf',
    ]) {
      final Uint8List bytes = File('${fonts!.path}/$name').readAsBytesSync();
      loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  });

  tearDown(() {
    debugForceMeasuredCodeTabStops = false;
  });

  group('MarkdownRichText.codeTabStops places the text after a tab', () {
    for (final bool overrides in <bool>[false, true]) {
      final String label = overrides ? ' under spacing overrides' : '';
      final double unit = _unit(overrides: overrides);
      final double letterSpacing = overrides ? _overrideLetterSpacing : 0;
      final double letter = _glyph + letterSpacing;

      /// The stop in units the text after [chars] plain characters meets; the
      /// line starts half a letter spacing in.
      double stopAfter(int chars) =>
          _expectedStop(
            letterSpacing / 2 + chars * letter,
            8 * unit,
            _glyph / 2,
          ) /
          unit;

      testWidgets('ab<tab>c meets 8 units$label', (WidgetTester tester) async {
        // Mutations: space expansion in place of letter spacing (the text
        // loses its tab); codeTabStops ignored; the tab stops applied before
        // the spacing overrides (the override replaces the tab's spacing);
        // w0 taken as the space advance (the overrides make them differ).
        final RenderParagraph p = await _pump(
          tester,
          const MarkdownRichText('ab\tc', codeTabStops: true),
          overrides: overrides,
        );
        expect(_unitsAt(p, 3, overrides: overrides), closeTo(8, 1e-6));
        expect(p.text.toPlainText(), 'ab\tc');
      });

      testWidgets('seven, eight and eleven characters before a tab$label', (
        WidgetTester tester,
      ) async {
        // Mutation: the 0.5ch rule dropped (eight characters meet a stop with
        // no gap left).
        for (final String head in <String>[
          'abcdefg',
          'abcdefgh',
          'abcdefghij',
          'abcdefghijk',
        ]) {
          final RenderParagraph p = await _pump(
            tester,
            MarkdownRichText('$head\tx', codeTabStops: true),
            overrides: overrides,
          );
          expect(
            _unitsAt(p, head.length + 1, overrides: overrides),
            closeTo(stopAfter(head.length), 1e-6),
            reason: head,
          );
        }
        // The cases of a browser at the test font's 10 px space.
        if (!overrides) {
          expect(stopAfter(7), 8);
          expect(stopAfter(8), 16);
        } else {
          expect(stopAfter(8), 8);
          expect(stopAfter(11), 16);
        }
      });

      testWidgets('a tab that starts a line meets 8 units$label', (
        WidgetTester tester,
      ) async {
        // Mutation: the line-start spacing taken as stop - x - w0 (the line
        // moves by half the tab's spacing and x lands past 8 units).
        final RenderParagraph p = await _pump(
          tester,
          const MarkdownRichText('a\n\tx\n\t\ty', codeTabStops: true),
          overrides: overrides,
        );
        expect(_unitsAt(p, 3, overrides: overrides), closeTo(8, 1e-6));
        expect(_unitsAt(p, 7, overrides: overrides), closeTo(16, 1e-6));
        expect(_box(p, 3, 4).left / unit, closeTo(8, 1e-6));
        expect(_box(p, 7, 8).left / unit, closeTo(16, 1e-6));
        // A left-to-right line starts half its first character's letter
        // spacing in, so a tab that starts it draws from a third of the way to
        // its stop, less a third of its own advance: the tab before x takes
        // the word spacing x gives it, the first of two tabs does not.
        final double wordSpacing = overrides ? _overrideWordSpacing : 0;
        for (final (int tab, double bare) in <(int, double)>[
          (2, _glyph + wordSpacing),
          (5, _glyph),
        ]) {
          final TextBox box = _box(p, tab, tab + 1);
          expect(box.right / unit, closeTo(8, 1e-6), reason: 'tab $tab');
          expect(
            box.left,
            closeTo((8 * unit - bare) / 3, 1e-4),
            reason: 'tab $tab',
          );
          expect(_caret(p, tab), closeTo(box.left, 1e-6), reason: 'tab $tab');
        }
        expect(_box(p, 6, 7).left / unit, closeTo(8, 1e-6));
        expect(_box(p, 6, 7).right / unit, closeTo(16, 1e-6));
      });

      testWidgets('lines whose first characters differ in letter spacing meet '
          'the same stops$label', (WidgetTester tester) async {
        // Mutation: the text after a tab that starts a line placed half the
        // tab's own letter spacing past its stop.
        final RenderParagraph p = await _pump(
          tester,
          const MarkdownRichText.rich(
            TextSpan(
              children: <InlineSpan>[
                TextSpan(text: 'a\n'),
                TextSpan(text: '\tx\n', style: TextStyle(letterSpacing: 3)),
                TextSpan(text: 'ab'),
                TextSpan(
                  text: '\t\tx\nc\ty',
                  style: TextStyle(letterSpacing: 3),
                ),
              ],
            ),
            codeTabStops: true,
          ),
          overrides: overrides,
        );
        for (final (int offset, double units) in <(int, double)>[
          (3, 8),
          (9, 16),
          (13, 8),
        ]) {
          expect(
            _box(p, offset, offset + 1).left / unit,
            closeTo(units, 1e-5),
            reason: '$offset',
          );
        }
      });

      testWidgets('a<tab>b<tab>c meets 8 and 16 units$label', (
        WidgetTester tester,
      ) async {
        // Mutation: earlier tabs' extra omitted from x.
        final RenderParagraph p = await _pump(
          tester,
          const MarkdownRichText('a\tb\tc', codeTabStops: true),
          overrides: overrides,
        );
        expect(_unitsAt(p, 2, overrides: overrides), closeTo(8, 1e-6));
        expect(_unitsAt(p, 4, overrides: overrides), closeTo(16, 1e-6));
      });

      testWidgets('a measured CJK line meets 8 and 16 units$label', (
        WidgetTester tester,
      ) async {
        // Mutation: an earlier tab's full letter spacing counted as its
        // extra (the third character falls short of 16 units under the
        // overrides).
        final int layouts = debugCodeTabStopLineLayoutCount;
        final RenderParagraph p = await _pump(
          tester,
          const MarkdownRichText('あ\tい\tう', codeTabStops: true),
          overrides: overrides,
        );
        expect(debugCodeTabStopLineLayoutCount, greaterThan(layouts));
        expect(_unitsAt(p, 2, overrides: overrides), closeTo(8, 1e-6));
        expect(_unitsAt(p, 4, overrides: overrides), closeTo(16, 1e-6));
        expect(p.text.toPlainText(), 'あ\tい\tう');
      });
    }

    testWidgets('codeTabStops defaults to false', (WidgetTester tester) async {
      final RenderParagraph p = await _pump(
        tester,
        const MarkdownRichText('ab\tc'),
      );
      expect(_tabSpacings(p.text), everyElement(0));
      expect(_unitsAt(p, 3, overrides: false), closeTo(3, 1e-6));
    });
  });

  group('applyMarkdownCodeTabStops', () {
    test('nextCodeTabStop is the smallest multiple of 8 units half a 0 on', () {
      expect(nextCodeTabStop(0, 10, 5), 80);
      expect(nextCodeTabStop(75, 10, 5), 80);
      expect(nextCodeTabStop(75.5, 10, 5), 160);
      expect(nextCodeTabStop(80, 10, 5), 160);
      // A position a single-precision layout reads a hair short of half a 0
      // before a stop still meets it.
      expect(nextCodeTabStop(75 + 1e-5, 10, 5), 80);
      expect(nextCodeTabStop(80.00000762939453 - 5, 10, 5), 80);
      expect(nextCodeTabStop(4795 + 1e-3, 10, 5), 4800);
      expect(nextCodeTabStop(75.01, 10, 5), 160);
    });

    test(
      'the public library shows the function and not the stop arithmetic',
      () {
        final String barrel = File('lib/markdown_engine_flutter.dart')
            .readAsStringSync();
        expect(
          barrel,
          contains(
            "export 'src/code_tab_stops.dart' show applyMarkdownCodeTabStops;",
          ),
        );
        expect(barrel, isNot(contains('nextCodeTabStop')));
      },
    );

    testWidgets('a span with no tab is returned itself', (
      WidgetTester tester,
    ) async {
      const TextSpan span = TextSpan(
        style: _code,
        text: 'ab',
        children: <InlineSpan>[TextSpan(text: 'c d')],
      );
      expect(identical(applyMarkdownCodeTabStops(span), span), isTrue);
    });

    testWidgets('ASCII arithmetic equals measurement on the same line', (
      WidgetTester tester,
    ) async {
      for (final TextStyle style in <TextStyle>[
        _code,
        _code.copyWith(letterSpacing: 3),
        _code.copyWith(letterSpacing: 2, wordSpacing: 4),
      ]) {
        for (final TextDirection direction in TextDirection.values) {
          final TextSpan span = TextSpan(
            style: style,
            text: 'ab cd\tef\t\tg\n\tx\ty z\tw',
          );
          final int arithmetic = debugCodeTabStopArithmeticLineCount;
          final int layouts = debugCodeTabStopLineLayoutCount;
          final List<double> computed = _tabSpacings(
            applyMarkdownCodeTabStops(span, textDirection: direction),
          );
          // Mutation: no arithmetic when the root sets word spacing. A
          // right-to-left paragraph with word spacing is measured.
          if (style.wordSpacing == null || direction == TextDirection.ltr) {
            expect(debugCodeTabStopArithmeticLineCount, arithmetic + 2);
            expect(debugCodeTabStopLineLayoutCount, layouts);
          } else {
            expect(debugCodeTabStopArithmeticLineCount, arithmetic);
          }
          debugForceMeasuredCodeTabStops = true;
          final List<double> measured = _tabSpacings(
            applyMarkdownCodeTabStops(span, textDirection: direction),
          );
          debugForceMeasuredCodeTabStops = false;
          expect(computed, hasLength(6));
          for (int i = 0; i < computed.length; i++) {
            expect(
              computed[i],
              closeTo(measured[i], 1e-6),
              reason: '$style $direction tab $i',
            );
          }
        }
      }
    });

    for (final bool overrides in <bool>[false, true]) {
      final String label = overrides ? ' under spacing overrides' : '';
      final double letterSpacing = overrides ? _overrideLetterSpacing : 0;
      final double wordSpacing = overrides ? _overrideWordSpacing : 0;

      testWidgets(
        'a proportional code face places c where measurement does$label',
        (WidgetTester tester) async {
          // Mutation: the monospace check skipped (the arithmetic counts each
          // letter as a space).
          const TextStyle face = TextStyle(fontFamily: roboto, fontSize: 10);
          final TextStyle spaced = face.copyWith(
            letterSpacing: letterSpacing,
            wordSpacing: wordSpacing,
          );
          final double unit = _advance('0 0', spaced, 1, 2);
          final double halfCh = _advance('0', face) / 2;
          final double x = letterSpacing / 2 + _advance('ab', spaced);
          expect(_advance('0 0', face, 1, 2), lessThan(_advance('a', face)));
          final int layouts = debugCodeTabStopLineLayoutCount;
          final RenderParagraph p = await _pump(
            tester,
            const MarkdownRichText('ab\tc', style: face, codeTabStops: true),
            overrides: overrides,
          );
          expect(
            _caret(p, 3),
            closeTo(_expectedStop(x, 8 * unit, halfCh), 1e-3),
          );
          expect(debugCodeTabStopLineLayoutCount, greaterThan(layouts));
        },
      );

      testWidgets(
        'a bold child in a proportional face before a tab is measured$label',
        (WidgetTester tester) async {
          // Mutation: the child-style check skipped (the arithmetic counts the
          // bold letters at the root's advance).
          const TextStyle bold = TextStyle(
            fontFamily: roboto,
            fontWeight: FontWeight.bold,
          );
          final double advance = _advance(
            'WW',
            _code.merge(bold).copyWith(letterSpacing: letterSpacing),
          );
          expect(
            (advance - 2 * (_glyph + letterSpacing)).abs(),
            greaterThan(1),
          );
          final double x = letterSpacing / 2 + advance;
          final double unit = _unit(overrides: overrides);
          final RenderParagraph p = await _pump(
            tester,
            const MarkdownRichText.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(text: 'WW', style: bold),
                  TextSpan(text: '\tc'),
                ],
              ),
              codeTabStops: true,
            ),
            overrides: overrides,
          );
          expect(
            _caret(p, 3),
            closeTo(_expectedStop(x, 8 * unit, _glyph / 2), 1e-3),
          );
        },
      );

      testWidgets('a<tab>b<tab>c meets 16 units on both paths$label', (
        WidgetTester tester,
      ) async {
        for (final bool measured in <bool>[false, true]) {
          debugForceMeasuredCodeTabStops = measured;
          final RenderParagraph p = await _pump(
            tester,
            const MarkdownRichText('a\tb\tc', codeTabStops: true),
            overrides: overrides,
          );
          expect(
            _unitsAt(p, 4, overrides: overrides),
            closeTo(16, 1e-6),
            reason: measured ? 'measured' : 'arithmetic',
          );
        }
      });

      testWidgets(
        'a right-to-left paragraph places c 8 units from its start edge$label',
        (WidgetTester tester) async {
          for (final bool measured in <bool>[false, true]) {
            debugForceMeasuredCodeTabStops = measured;
            final RenderParagraph p = await _pump(
              tester,
              const MarkdownRichText('ab\tc\nd e\tf\n\tg', codeTabStops: true),
              overrides: overrides,
              direction: TextDirection.rtl,
            );
            for (final int offset in <int>[3, 9, 12]) {
              expect(
                (p.size.width - _box(p, offset, offset + 1).right) /
                    _unit(overrides: overrides),
                closeTo(8, 1e-6),
                reason: '${measured ? 'measured' : 'arithmetic'} $offset',
              );
            }
          }
        },
      );
    }

    for (final (double units, double expected) in <(double, double)>[
      (7.6, 16),
      (7.4, 8),
    ]) {
      testWidgets('a child spacing that puts a tab at $units units sends the '
          'text to $expected units', (WidgetTester tester) async {
        // Mutation: the 0.5ch rule dropped (7.6 units goes to 8).
        final double childSpacing = (units * _glyph) / 7 - _glyph;
        final RenderParagraph p = await _pump(
          tester,
          MarkdownRichText.rich(
            TextSpan(
              children: <InlineSpan>[
                TextSpan(
                  text: 'abcdefg',
                  style: TextStyle(letterSpacing: childSpacing),
                ),
                const TextSpan(text: '\tzz'),
              ],
            ),
            codeTabStops: true,
          ),
        );
        // The line starts half the child's letter spacing in.
        final double origin = _caret(p, 0);
        expect(origin, closeTo(childSpacing / 2, 1e-6));
        final double unit = _unit(overrides: false);
        expect(_caret(p, 8) / unit, closeTo(expected, 1e-6));
        expect(_box(p, 8, 9).left / unit, closeTo(expected, 1e-6));
        expect(_box(p, 8, 10).left / unit, closeTo(expected, 1e-6));
        final TextBox tab = _box(p, 7, 8);
        expect((tab.left - origin) / unit, closeTo(units, 1e-6));
        expect(tab.right / unit, closeTo(expected, 1e-6));
        if (expected == 8) {
          expect(_tabSpacings(p.text).single, lessThan(0));
        }
      });
    }

    testWidgets('a systemFonts notification clears both caches', (
      WidgetTester tester,
    ) async {
      // Mutation: the listener not registered, or clearing one cache.
      debugForceMeasuredCodeTabStops = true;
      applyMarkdownCodeTabStops(const TextSpan(style: _code, text: 'ab\tc'));
      expect(debugCodeTabStopStyleCacheLength, greaterThan(0));
      expect(debugCodeTabStopLineCacheLength, greaterThan(0));
      await _notifySystemFontsChanged(tester);
      expect(debugCodeTabStopStyleCacheLength, 0);
      expect(debugCodeTabStopLineCacheLength, 0);
    });

    testWidgets('two lines with equal text and different child styles do not '
        'share a cache entry', (WidgetTester tester) async {
      // Mutation: the line cache keyed by line text alone.
      TextSpan line(FontWeight weight) => TextSpan(
        style: _code,
        children: <InlineSpan>[
          TextSpan(
            text: 'WW',
            style: TextStyle(fontFamily: roboto, fontWeight: weight),
          ),
          const TextSpan(text: '\tc'),
        ],
      );
      await _notifySystemFontsChanged(tester);
      final List<double> boldAlone = _tabSpacings(
        applyMarkdownCodeTabStops(line(FontWeight.bold)),
      );
      await _notifySystemFontsChanged(tester);
      final List<double> regular = _tabSpacings(
        applyMarkdownCodeTabStops(line(FontWeight.normal)),
      );
      final List<double> boldAfter = _tabSpacings(
        applyMarkdownCodeTabStops(line(FontWeight.bold)),
      );
      expect(debugCodeTabStopLineCacheLength, 2);
      expect(regular.single, isNot(closeTo(boldAlone.single, 1e-3)));
      expect(boldAfter.single, closeTo(boldAlone.single, 1e-9));
    });

    testWidgets('a styled span MarkdownRichText.rich wraps sets the unit', (
      WidgetTester tester,
    ) async {
      // Mutation: the root style taken from the wrapper the widget adds,
      // without descending into the one span it wraps.
      final RenderParagraph p = await _pump(
        tester,
        const MarkdownRichText.rich(
          TextSpan(style: TextStyle(fontSize: 20), text: 'ab\tc'),
          codeTabStops: true,
        ),
      );
      expect(_box(p, 3, 4).left / 20, closeTo(8, 1e-6));
    });

    testWidgets('a tab in a TextSpan subclass keeps its advance and later '
        'tabs still meet their stops', (WidgetTester tester) async {
      // Mutation: a subclass's tab counted as spaced (the later tab's start
      // counts a stop the subclass never reaches).
      final RenderParagraph p = await _pump(
        tester,
        const MarkdownRichText.rich(
          TextSpan(
            children: <InlineSpan>[
              TextSpan(text: 'a'),
              _OpaqueSpan(text: 'b\tc'),
              TextSpan(text: 'd\te'),
            ],
          ),
          codeTabStops: true,
        ),
      );
      expect(_box(p, 2, 3).right - _box(p, 2, 3).left, closeTo(_glyph, 1e-6));
      expect(_box(p, 3, 4).left / _glyph, closeTo(3, 1e-6));
      expect(_box(p, 6, 7).left / _glyph, closeTo(8, 1e-6));
      expect(_tabSpacings(p.text), hasLength(1));
    });

    testWidgets('a carriage return or U+0085 alone does not start a line', (
      WidgetTester tester,
    ) async {
      // Mutation: a carriage return or U+0085 taken as a line break (the tab
      // after it is placed as if it started a line).
      for (final String text in <String>['a\r\tb', 'a\u0085\tb']) {
        for (final bool measured in <bool>[false, true]) {
          debugForceMeasuredCodeTabStops = measured;
          final RenderParagraph p = await _pump(
            tester,
            MarkdownRichText(text, codeTabStops: true),
          );
          expect(
            _box(p, 3, 4).left / _glyph,
            closeTo(8, 1e-6),
            reason: '${text.codeUnitAt(1)} measured $measured',
          );
        }
      }
    });

    testWidgets('a control character before a tab is measured', (
      WidgetTester tester,
    ) async {
      // Mutation: the arithmetic taken for any ASCII text.
      final int layouts = debugCodeTabStopLineLayoutCount;
      final int arithmetic = debugCodeTabStopArithmeticLineCount;
      _expectStops(
        _layout(
          applyMarkdownCodeTabStops(
            const TextSpan(style: _code, text: 'a\x01\tb'),
          ),
          TextDirection.ltr,
        ),
        TextDirection.ltr,
        unit: _glyph,
        halfCh: _glyph / 2,
        reason: 'control',
      );
      expect(debugCodeTabStopLineLayoutCount, layouts + 1);
      expect(debugCodeTabStopArithmeticLineCount, arithmetic);
    });

    group('word spacing', () {
      // Texts whose spaces and tabs take word spacing by what comes before
      // and after them: a tab that starts the paragraph or follows only white
      // space takes none, one before a space, a tab or a line feed takes none,
      // and one before a letter takes it.
      const List<String> texts = <String>[
        '\tx\n\t\ty',
        ' \n\tx\ty',
        'a\n\tx',
        'a \tb\tc d',
        'a\t b\t\tc',
        'a\t\nb\tc',
        'x\t',
        'a\r\tb',
        'ab \tc',
        'a\t\u0085b\tc',
        'あ\tい\n\tう\tえ',
        ' \n　\n\tx',
      ];
      for (final TextStyle style in <TextStyle>[
        _code.copyWith(wordSpacing: 4),
        _code.copyWith(wordSpacing: 4, letterSpacing: 2),
        _code.copyWith(wordSpacing: -3),
      ]) {
        final double unit =
            _glyph + (style.letterSpacing ?? 0) + style.wordSpacing!;
        testWidgets('each tab meets its stop, letter spacing '
            '${style.letterSpacing ?? 0}, word spacing ${style.wordSpacing}', (
          WidgetTester tester,
        ) async {
          // Mutations: the word spacing counted for every space and tab; the
          // character after the last tab left out of the measured line; the
          // text before the line left out of it.
          final List<TextSpan> spans = <TextSpan>[
            for (final String text in texts) TextSpan(style: style, text: text),
            // Runs that change only colour, as highlighted code does.
            TextSpan(
              style: style,
              children: const <InlineSpan>[
                TextSpan(text: 'a\t'),
                TextSpan(
                  text: 'b\tc ',
                  style: TextStyle(color: Color(0xFFFF0000)),
                ),
                TextSpan(text: '\td\n\t'),
                TextSpan(
                  text: 'e',
                  style: TextStyle(color: Color(0xFF00FF00)),
                ),
              ],
            ),
          ];
          for (final TextSpan span in spans) {
            final String text = span.toPlainText();
            for (final TextDirection direction in TextDirection.values) {
              for (final bool measured in <bool>[false, true]) {
                debugForceMeasuredCodeTabStops = measured;
                _expectStops(
                  _layout(
                    applyMarkdownCodeTabStops(span, textDirection: direction),
                    direction,
                  ),
                  direction,
                  unit: unit,
                  halfCh: _glyph / 2,
                  reason:
                      '${_escaped(text)} $direction '
                      '${measured ? 'measured' : 'computed'}',
                );
              }
            }
          }
        });
      }

      testWidgets('ASCII lines are computed and a growing block measures only '
          'its new line', (WidgetTester tester) async {
        // Mutation: the paragraph up to its last tab measured whole when a
        // span sets word spacing.
        await _notifySystemFontsChanged(tester);
        final TextStyle style = _code.copyWith(wordSpacing: 4);
        final StringBuffer ascii = StringBuffer();
        final StringBuffer cjk = StringBuffer();
        for (int i = 0; i < 20; i++) {
          ascii.write('x\ty\n');
          // Lines that differ, so no line shares a measurement with another.
          cjk.write('${String.fromCharCode(0x3042 + i)}\tい\n');
          final int layouts = debugCodeTabStopLineLayoutCount;
          applyMarkdownCodeTabStops(
            TextSpan(style: style, text: ascii.toString()),
          );
          expect(debugCodeTabStopLineLayoutCount, layouts, reason: 'ascii $i');
          final int units = debugCodeTabStopMeasuredCodeUnits;
          applyMarkdownCodeTabStops(
            TextSpan(style: style, text: cjk.toString()),
          );
          expect(
            debugCodeTabStopLineLayoutCount,
            layouts + 1,
            reason: 'cjk $i',
          );
          expect(
            debugCodeTabStopMeasuredCodeUnits - units,
            lessThanOrEqualTo(6),
            reason: 'cjk $i',
          );
        }
      });

      testWidgets('a growing block of symbols or emoji measures only its new '
          'line', (WidgetTester tester) async {
        // Mutation: only letters of the common scripts start a measured line,
        // so a block with none measures from the paragraph's start; an emoji
        // taken from its second code unit.
        await _notifySystemFontsChanged(tester);
        final TextStyle style = _code.copyWith(wordSpacing: 4);
        // Each line after the first is measured from the previous line's last
        // symbol, through its line feed, to the character after the tab.
        for (final (
              String label,
              String Function(int) line,
              int first,
              int rest,
            )
            in <(String, String Function(int), int, int)>[
              (
                'box drawing',
                (int i) =>
                    '${String.fromCharCode(0x2500 + i)}\t'
                    '${String.fromCharCode(0x2502)}\n',
                3,
                5,
              ),
              (
                'emoji',
                (int i) =>
                    '${String.fromCharCode(0x1F600 + i)}\t'
                    '${String.fromCharCode(0x1F603)}\n',
                5,
                8,
              ),
            ]) {
          final StringBuffer block = StringBuffer();
          for (int i = 0; i < 20; i++) {
            block.write(line(i));
            final int layouts = debugCodeTabStopLineLayoutCount;
            final int units = debugCodeTabStopMeasuredCodeUnits;
            applyMarkdownCodeTabStops(
              TextSpan(style: style, text: block.toString()),
            );
            expect(
              debugCodeTabStopLineLayoutCount,
              layouts + 1,
              reason: '$label $i',
            );
            expect(
              debugCodeTabStopMeasuredCodeUnits - units,
              i == 0 ? first : rest,
              reason: '$label $i',
            );
          }
        }
      });
    });
  });

  group('a paragraph with code tab stops holds every line', () {
    for (final bool overrides in <bool>[false, true]) {
      final String label = overrides ? ' under spacing overrides' : '';
      final double unit = _unit(overrides: overrides);
      final double letter = _glyph + (overrides ? _overrideLetterSpacing : 0);
      for (final _Host host in _Host.values) {
        testWidgets('a line that starts with a tab ends inside the paragraph '
            '${host.label}$label', (WidgetTester tester) async {
          // Mutations: the relayout at the lines' reach dropped (the width
          // stops half the tab's letter spacing short of the last glyph); the
          // max intrinsic width or the dry layout left uncorrected.
          final RenderParagraph p = await _pumpOwnWidth(
            tester,
            host,
            const MarkdownRichText('x\n\tabcdefghij', codeTabStops: true),
            overrides: overrides,
          );
          final double lastRight = _box(p, 12, 13).right;
          expect(_box(p, 3, 4).left / unit, closeTo(8, 1e-6));
          expect(lastRight, closeTo(8 * unit + 10 * letter, 1e-3));
          expect(p.size.width, closeTo(lastRight, 1e-3));
          expect(
            p.getMaxIntrinsicWidth(double.infinity),
            closeTo(lastRight, 1e-3),
          );
          expect(
            p.getDryLayout(const BoxConstraints()).width,
            closeTo(lastRight, 1e-3),
          );
          if (host == _Host.overflowBox) {
            final RenderHorizontalOverflowBox box = tester
                .renderObject<RenderHorizontalOverflowBox>(
                  find.byType(MarkdownHorizontalOverflowBox),
                );
            expect(
              box.debugMaxScrollOffset + _ownWidthViewport,
              closeTo(lastRight, 1e-3),
            );
          }
        });

        testWidgets('a right-to-left tab that starts a line runs from the '
            'start edge to its stop ${host.label}$label', (
          WidgetTester tester,
        ) async {
          // Mutations: the relayout made at the widest line's width (the
          // layout moves that line half the tab's letter spacing past the
          // start edge); the relayout without a finite width.
          final RenderParagraph p = await _pumpOwnWidth(
            tester,
            host,
            const MarkdownRichText('\tab\nxyz', codeTabStops: true),
            overrides: overrides,
            direction: TextDirection.rtl,
          );
          final double edge = p.size.width;
          final TextBox tab = _box(p, 0, 1);
          expect(tab.right, closeTo(edge, 1e-3));
          expect((edge - tab.left) / unit, closeTo(8, 1e-6));
          expect(_box(p, 6, 7).right, closeTo(edge, 1e-3));
          expect(_box(p, 1, 2).left, greaterThanOrEqualTo(0));
          expect(edge - (8 * unit + 2 * letter), inInclusiveRange(0, 0.01));
          expect(p.getMaxIntrinsicWidth(double.infinity), closeTo(edge, 1e-6));
          expect(
            p.getDryLayout(const BoxConstraints()).width,
            closeTo(edge, 1e-6),
          );
        });
      }

      testWidgets('a right-to-left paragraph that does not wrap meets its '
          'start edge in a fixed width$label', (WidgetTester tester) async {
        // Mutation: the relayout without a finite width.
        final RenderParagraph p = await _pump(
          tester,
          const MarkdownRichText(
            '\tab\nxyz',
            codeTabStops: true,
            softWrap: false,
          ),
          overrides: overrides,
          direction: TextDirection.rtl,
        );
        expect(p.size.width, 600);
        expect(_box(p, 0, 1).right, closeTo(600, 1e-3));
        expect((600 - _box(p, 0, 1).left) / unit, closeTo(8, 1e-6));
      });

      testWidgets('a right-to-left paragraph that grows from narrower than '
          'its text meets its start edge$label', (WidgetTester tester) async {
        // Mutation: the text layout not broken again before the relayout (the
        // layout made at the widest line's width while the box was narrower
        // keeps its inset at the wider width).
        Widget sized(double width) => _hosted(
          SizedBox(
            width: width,
            child: const MarkdownRichText(
              '\tab',
              codeTabStops: true,
              softWrap: false,
            ),
          ),
          overrides: overrides,
          direction: TextDirection.rtl,
        );
        await tester.pumpWidget(sized(50));
        await tester.pumpWidget(sized(300));
        final RenderParagraph p = _paragraphOf(tester);
        expect(p.size.width, 300);
        expect(_box(p, 0, 1).right, closeTo(300, 1e-3));
        expect((300 - _box(p, 0, 1).left) / unit, closeTo(8, 1e-6));
      });

      testWidgets('a right-to-left paragraph that does not wrap keeps one '
          'line in its intrinsic heights and dry layout$label', (
        WidgetTester tester,
      ) async {
        // Mutations: the intrinsic heights or the dry layout measured with the
        // finite width this layout lays the text out at (the text wraps at
        // the narrower width they ask about).
        final RenderParagraph p = await _pumpOwnWidth(
          tester,
          _Host.overflowBox,
          const MarkdownRichText('\tab', codeTabStops: true, softWrap: false),
          overrides: overrides,
          direction: TextDirection.rtl,
        );
        final double line = p.size.height;
        expect(p.getMinIntrinsicHeight(20), line);
        expect(p.getMaxIntrinsicHeight(20), line);
        expect(
          p.getDryLayout(const BoxConstraints(maxWidth: 20)),
          Size(20, line),
        );
      });

      testWidgets('a right-to-left paragraph wider than its box does not '
          'wrap$label', (WidgetTester tester) async {
        // Mutation: the relayout made without checking that the widest line
        // fits (the paragraph wraps at the box's width).
        await tester.pumpWidget(
          _hosted(
            const SizedBox(
              width: 50,
              child: MarkdownRichText(
                '\tab',
                codeTabStops: true,
                softWrap: false,
              ),
            ),
            overrides: overrides,
            direction: TextDirection.rtl,
          ),
        );
        final RenderParagraph p = _paragraphOf(tester);
        expect(p.size.width, 50);
        expect(_box(p, 2, 3).top, _box(p, 0, 1).top);
      });

      testWidgets('the min intrinsic width holds a line that starts with a '
          'tab and fits beside the longest word$label', (
        WidgetTester tester,
      ) async {
        // Mutation: the min intrinsic width left uncorrected (the tab's line
        // fits the longest word's width but reaches past it by half the tab's
        // letter spacing). The longest word is chosen so that the tab and ab
        // fit beside it on one line.
        final String word = 'abcdefghijk'.substring(0, overrides ? 10 : 9);
        final RenderParagraph p = await _pump(
          tester,
          MarkdownRichText('$word\n\tab', codeTabStops: true),
          overrides: overrides,
        );
        final double min = p.getMinIntrinsicWidth(double.infinity);
        final String text = p.text.toPlainText();
        final TextPainter painter = TextPainter(
          text: p.text,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: min);
        // The tab and ab share a line, so the text is not wrapped apart.
        expect(painter.computeLineMetrics(), hasLength(2));
        for (int i = 0; i < text.length; i++) {
          // White space that ends a wrapped line hangs past it, as the
          // layout's own min intrinsic width allows.
          if (text[i] == '\n' || text[i] == '\t') {
            continue;
          }
          final TextBox box = painter
              .getBoxesForSelection(
                TextSelection(baseOffset: i, extentOffset: i + 1),
              )
              .single;
          expect(box.right, lessThanOrEqualTo(min + 1e-3), reason: '$i');
        }
        painter.dispose();
      });
    }

    test('layoutCodeTabStopsText lays a painter out wide enough for every '
        'line', () {
      // Mutation: the relayout at the lines' reach dropped.
      for (final TextDirection direction in TextDirection.values) {
        final TextPainter painter = TextPainter(
          text: applyMarkdownCodeTabStops(
            const TextSpan(text: 'x\n\tabcdefghij', style: _code),
            textDirection: direction,
          ),
          textDirection: direction,
        );
        layoutCodeTabStopsText(painter);
        double right = 0;
        for (final TextBox box in painter.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 13),
        )) {
          right = right > box.right ? right : box.right;
        }
        expect(right, lessThanOrEqualTo(painter.width + 1e-6));
        expect(painter.width, closeTo(180, 0.01), reason: '$direction');
        painter.dispose();
      }
    });

    group('the text after a tab meets its stop from where its line starts '
        'at every alignment', () {
      // '\tab\nxy\tcd': a line that starts with a tab, and a line whose tab
      // follows two characters.
      const String text = '\tab\nxy\tcd';
      const List<(int, int, int)> lines = <(int, int, int)>[
        (0, 3, 1),
        (4, 9, 7),
      ];
      for (final (TextDirection direction, TextAlign align, _Edge edge)
          in <(TextDirection, TextAlign, _Edge)>[
            (TextDirection.ltr, TextAlign.right, _Edge.right),
            (TextDirection.ltr, TextAlign.center, _Edge.center),
            (TextDirection.ltr, TextAlign.end, _Edge.right),
            (TextDirection.rtl, TextAlign.left, _Edge.left),
            (TextDirection.rtl, TextAlign.end, _Edge.left),
          ]) {
        for (final _AlignedHost host in _AlignedHost.values) {
          for (final bool measured in <bool>[false, true]) {
            for (final bool overrides in <bool>[false, true]) {
              final String label =
                  '${direction.name} ${align.name} ${host.label}'
                  '${measured ? ', measured' : ''}'
                  '${overrides ? ' under spacing overrides' : ''}';
              testWidgets(label, (WidgetTester tester) async {
                // Mutations: the line-start spacing chosen from the direction
                // alone (a left-to-right line aligned to the right or the
                // centre, which the layout does not inset, takes two thirds
                // of its gap and its text lands short of the stop); chosen
                // from the alignment alone (a right-to-left line aligned to
                // the left takes two thirds and its text lands short);
                // MarkdownRichText not passing its alignment; a line's start
                // counted with the inset when the layout does not inset it
                // (computed or measured, the text after xy lands half a
                // letter spacing short under the overrides).
                debugForceMeasuredCodeTabStops = measured;
                final double unit = _unit(overrides: overrides);
                final double letterSpacing = overrides
                    ? _overrideLetterSpacing
                    : 0;
                final MarkdownRichText widget = MarkdownRichText(
                  text,
                  codeTabStops: true,
                  textAlign: align,
                  softWrap: host.softWrap,
                );
                await tester.pumpWidget(
                  _hosted(
                    host.width == null
                        ? SizedBox(
                            width: _ownWidthViewport,
                            child: MarkdownHorizontalOverflowBox(
                              theme: const MarkdownThemeData.light(),
                              showScrollbar: false,
                              child: widget,
                            ),
                          )
                        : host.width!.isFinite
                        ? SizedBox(width: host.width, child: widget)
                        : widget,
                    overrides: overrides,
                    direction: direction,
                  ),
                );
                final RenderParagraph p = _paragraphOf(tester);
                final double width = p.size.width;
                final double leadingSpacing = _tabSpacings(p.text).first;
                for (final (int start, int end, int after) in lines) {
                  final String at = 'line at $start';
                  final List<TextBox> boxes = p.getBoxesForSelection(
                    TextSelection(baseOffset: start, extentOffset: end),
                  );
                  final double left = boxes
                      .map((TextBox b) => b.left)
                      .reduce((double a, double b) => a < b ? a : b);
                  final double right = boxes
                      .map((TextBox b) => b.right)
                      .reduce((double a, double b) => a > b ? a : b);
                  // The text after the tab, which in a right-to-left line is a
                  // left-to-right run that meets the tab at its right end.
                  final TextBox next = _box(p, after, end);
                  final double fromStart = direction == TextDirection.ltr
                      ? next.left - left
                      : right - next.right;
                  expect(fromStart / unit, closeTo(8, 1e-4), reason: at);
                  expect(left, greaterThanOrEqualTo(-1e-3), reason: at);
                  expect(right, lessThanOrEqualTo(width + 1e-3), reason: at);
                  switch (edge) {
                    case _Edge.right:
                      expect(right, closeTo(width, 1e-2), reason: at);
                    case _Edge.center:
                      expect(
                        (left + right) / 2,
                        closeTo(width / 2, 1e-2),
                        reason: at,
                      );
                    case _Edge.left:
                      // The layout draws a line aligned to the left half its
                      // first character's letter spacing in from the left
                      // edge, in either direction.
                      expect(
                        left,
                        closeTo(
                          (start == 0 ? leadingSpacing : letterSpacing) / 2,
                          1e-2,
                        ),
                        reason: at,
                      );
                  }
                }
              });
            }
          }
        }
      }

      testWidgets('a measured line laid out at one alignment does not answer '
          'for another', (WidgetTester tester) async {
        // Mutation: the line cache keyed without whether the layout insets
        // the line's start (the right-aligned line reads the left-aligned
        // line's positions, inset included, and its text lands half a letter
        // spacing short).
        debugForceMeasuredCodeTabStops = true;
        const double unit =
            _glyph + _overrideLetterSpacing + _overrideWordSpacing;
        for (final TextAlign align in <TextAlign>[
          TextAlign.left,
          TextAlign.right,
        ]) {
          await tester.pumpWidget(
            _hosted(
              SizedBox(
                width: 300,
                child: MarkdownRichText(
                  'xy\tcd',
                  codeTabStops: true,
                  textAlign: align,
                ),
              ),
              overrides: true,
            ),
          );
          final RenderParagraph p = _paragraphOf(tester);
          final double start = align == TextAlign.left ? 0 : _box(p, 0, 1).left;
          expect(
            (_box(p, 3, 4).left - start) / unit,
            closeTo(8, 1e-4),
            reason: align.name,
          );
        }
      });

      test('layoutCodeTabStopsText and the function at an alignment', () {
        // Mutation: the function's alignment ignored (the line-start
        // spacing follows the direction alone).
        for (final (TextDirection direction, TextAlign align)
            in <(TextDirection, TextAlign)>[
              (TextDirection.ltr, TextAlign.right),
              (TextDirection.ltr, TextAlign.center),
              (TextDirection.rtl, TextAlign.left),
            ]) {
          final TextPainter painter = TextPainter(
            text: applyMarkdownCodeTabStops(
              const TextSpan(text: text, style: _code),
              textDirection: direction,
              textAlign: align,
            ),
            textDirection: direction,
            textAlign: align,
          );
          layoutCodeTabStopsText(painter);
          final TextBox tab = painter
              .getBoxesForSelection(
                const TextSelection(baseOffset: 0, extentOffset: 1),
              )
              .single;
          final TextBox next = painter
              .getBoxesForSelection(
                const TextSelection(baseOffset: 1, extentOffset: 3),
              )
              .single;
          final double fromStart = direction == TextDirection.ltr
              ? next.left - tab.left
              : tab.right - next.right;
          expect(
            fromStart / _glyph,
            closeTo(8, 1e-4),
            reason: '${direction.name} ${align.name}',
          );
          expect(
            tab.right,
            lessThanOrEqualTo(painter.width + 1e-3),
            reason: '${direction.name} ${align.name}',
          );
          painter.dispose();
        }
      });
    });

    testWidgets('a paragraph with no line that starts with a tab keeps its '
        'width', (WidgetTester tester) async {
      final RenderParagraph p = await _pumpOwnWidth(
        tester,
        _Host.loose,
        const MarkdownRichText('ab\tc', codeTabStops: true),
      );
      expect(p.size.width, closeTo(9 * _glyph, 1e-6));
    });
  });

  group('the engine draws its code text to tab stops', () {
    final double glyph = _theme.codeFontSize;
    for (final bool overrides in <bool>[false, true]) {
      final String label = overrides ? ' under spacing overrides' : '';
      final double unit =
          glyph +
          (overrides ? _overrideLetterSpacing + _overrideWordSpacing : 0);
      final double letter = glyph + (overrides ? _overrideLetterSpacing : 0);

      for (final _Site site in _Site.values) {
        testWidgets('the text after each tab in ${site.label} meets its '
            'stop$label', (WidgetTester tester) async {
          // Mutation, one per site: the code body, the canvas's code block,
          // the invalid diagram's source card, the streaming diagram preview
          // or the raw display-math fallback drawn without the tab stops (the
          // text after a tab sits one tab advance past the text before it).
          for (final String code in <String>[
            'ab\tc',
            'abcdefg\tx',
            'abcdefgh\tx',
            '\tx',
            'a\tb\tc',
          ]) {
            final _CodeText laid = await _pumpSite(
              tester,
              site,
              code,
              overrides: overrides,
            );
            final List<(int, double)> after = _afterTabs(
              code,
              glyph: glyph,
              overrides: overrides,
            );
            expect(after, isNotEmpty);
            for (final (int offset, double x) in after) {
              expect(
                laid.box(offset, offset + 1).left,
                closeTo(x, 1e-3),
                reason: '${_escaped(code)} at $offset',
              );
            }
            expect(laid.text, code);
          }
          // The cases of a browser at the test font's advance.
          if (!overrides) {
            expect(
              _afterTabs('ab\tc', glyph: glyph, overrides: false),
              <(int, double)>[(3, 8 * unit)],
            );
            expect(
              _afterTabs('abcdefgh\tx', glyph: glyph, overrides: false),
              <(int, double)>[(9, 16 * unit)],
            );
          }
        });
      }

      testWidgets('a streamed code block places each character after a tab '
          'where the code block does$label', (WidgetTester tester) async {
        // Mutation: the canvas applies the tab stops to its code text before
        // it resolves the code style (the unit and the tabs' letter spacing
        // leave out the spacing overrides).
        const String code = 'ab\tc\n\tx\nabcdefgh\ty\ta\nあ\tい';
        final _CodeText block = await _pumpSite(
          tester,
          _Site.codeBlock,
          code,
          overrides: overrides,
        );
        final List<double> blockLefts = <double>[
          for (int i = 1; i < code.length; i++)
            if (code[i - 1] == '\t' && code[i] != '\t')
              block.box(i, i + 1).left,
        ];
        final _CodeText canvas = await _pumpSite(
          tester,
          _Site.canvas,
          code,
          overrides: overrides,
        );
        final List<double> canvasLefts = <double>[
          for (int i = 1; i < code.length; i++)
            if (code[i - 1] == '\t' && code[i] != '\t')
              canvas.box(i, i + 1).left,
        ];
        expect(blockLefts, hasLength(5));
        for (int i = 0; i < blockLefts.length; i++) {
          expect(canvasLefts[i], closeTo(blockLefts[i], 1e-3), reason: '$i');
        }
        expect(blockLefts.first, closeTo(8 * unit, 1e-3));
      });

      testWidgets('a painted find match on a tab covers the whole gap to its '
          'stop$label', (WidgetTester tester) async {
        // Mutation: the highlight drops the tab leaf's letter spacing (the
        // match box is one tab advance wide).
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _viewHost(
            MarkdownView(
              '```\nab\tc\n```\n',
              controller: controller,
              theme: _theme,
            ),
            overrides: overrides,
          ),
        );
        await tester.pump();
        final List<MarkdownTextMatch> found = controller.find('\t');
        expect(found, hasLength(1));
        controller.setHighlights(found, current: found.single);
        await tester.pump();
        final RenderMarkdownParagraph leaf = _codeLeaf(tester, 'ab\tc');
        expect(leaf.hasHighlight, isTrue);
        final List<Color?> tabFills = <Color?>[];
        void visit(InlineSpan span) {
          if (span is TextSpan) {
            if (span.text == '\t') {
              tabFills.add(span.style?.backgroundColor);
            }
            span.children?.forEach(visit);
          }
        }

        visit(leaf.paintedText);
        expect(tabFills, hasLength(1));
        expect(tabFills.single, isNotNull);
        final Rect match = leaf.textRangeRect(2, 3)!;
        final double start =
            (overrides ? _overrideLetterSpacing / 2 : 0) + 2 * letter;
        expect(match.left, closeTo(start, 1e-3));
        expect(match.right, closeTo(8 * unit, 1e-3));
      });
    }

    testWidgets('a copy of a code block holding tabs keeps its tabs', (
      WidgetTester tester,
    ) async {
      // Mutation: the code body's text with its tabs expanded to spaces (the
      // drag inside the block copies spaces; Select All copies the block's
      // source, which keeps its tabs under the default copy style).
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      const String code = 'name\tvalue\tnote\na\tbb\tccc';
      await tester.pumpWidget(
        _viewHost(
          MarkdownView(
            '```text\n$code\n```\n',
            focusNode: focus,
            theme: _theme,
          ),
          overrides: false,
        ),
      );
      focus.requestFocus();
      await tester.pump();
      Actions.invoke(
        focus.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
      await tester.pump();
      expect(copied, code);

      // A drag inside the block, then the same drag across painted find
      // matches on its tabs.
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _viewHost(
          MarkdownView(
            '```text\n$code\n```\n',
            focusNode: focus,
            controller: controller,
            theme: _theme,
          ),
          overrides: false,
        ),
      );
      await tester.pump();
      RenderMarkdownParagraph body() =>
          (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
              .whereType<RenderMarkdownParagraph>()
              .where((RenderMarkdownParagraph p) => p.isContentLeaf)
              .single;
      Future<String?> dragCopy() async {
        final RenderMarkdownParagraph leaf = body();
        final Rect from = leaf.textRangeRect(5, 6)!;
        final Rect to = leaf.textRangeRect(19, 20)!;
        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await drag.down(
          leaf.localToGlobal(from.centerLeft + const Offset(1, 0)),
        );
        await tester.pump();
        await drag.moveTo(
          leaf.localToGlobal(to.centerRight - const Offset(1, 0)),
        );
        await tester.pump();
        await drag.up();
        await tester.pump();
        await drag.removePointer();
        copied = null;
        Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
        await tester.pump();
        return copied;
      }

      expect(await dragCopy(), 'value\tnote\na\tbb');
      final List<MarkdownTextMatch> tabs = controller.find('\t');
      expect(tabs, hasLength(4));
      controller.setHighlights(tabs);
      await tester.pump();
      expect(body().hasHighlight, isTrue);
      expect(await dragCopy(), 'value\tnote\na\tbb');
    });
  });

  group('a code block holds every line of its code text', () {
    final double glyph = _theme.codeFontSize;
    final MarkdownChromeMetrics chrome = _theme.chromeMetrics;
    for (final bool overrides in <bool>[false, true]) {
      final String label = overrides ? ' under spacing overrides' : '';
      final double unit =
          glyph +
          (overrides ? _overrideLetterSpacing + _overrideWordSpacing : 0);
      final double letter = glyph + (overrides ? _overrideLetterSpacing : 0);
      for (final _Site site in <_Site>[_Site.codeBlock, _Site.canvas]) {
        testWidgets('a line that starts with a tab ends inside '
            '${site.label}$label', (WidgetTester tester) async {
          // Mutation, one per layout owner: the fast leaf or the canvas's code
          // painter laid out without layoutCodeTabStopsText (the width and the
          // scroll extent stop half the tab's letter spacing short of the last
          // glyph).
          final _CodeText laid = await _pumpSite(
            tester,
            site,
            'x\n\tabcdefghij',
            overrides: overrides,
            width: 200,
          );
          final double lastRight = laid.box(12, 13).right;
          expect(laid.box(3, 4).left / unit, closeTo(8, 1e-4));
          expect(lastRight, closeTo(8 * unit + 10 * letter, 1e-3));
          expect(laid.width, closeTo(lastRight, 1e-3));
          final double extent;
          if (site == _Site.codeBlock) {
            final RenderHorizontalOverflowBox box = tester
                .renderObject<RenderHorizontalOverflowBox>(
                  find.byType(MarkdownHorizontalOverflowBox),
                );
            extent =
                box.debugMaxScrollOffset +
                box.size.width -
                2 * chrome.codeBodyPadding;
          } else {
            final region = _canvas(tester).debugHorizontalScrollRegions.single;
            extent =
                region.maxScrollOffset +
                region.blockRect.width -
                2 * (chrome.cardBorderWidth + chrome.codeBodyPadding);
          }
          expect(extent, closeTo(lastRight, 1e-3));
          expect(laid.maxIntrinsicWidth, closeTo(lastRight, 1e-3));
          expect(laid.dryWidth, closeTo(lastRight, 1e-3));
        });

        testWidgets('a right-to-left tab that starts a line runs from the '
            'start edge to its stop in ${site.label}$label', (
          WidgetTester tester,
        ) async {
          // Mutation, one per layout owner: omitting layoutCodeTabStopsText
          // for right-to-left in RenderMarkdownParagraph._layoutFor or the
          // canvas's code painter (the overflowing line keeps its inset, so
          // the tab starts past the start edge).
          final _CodeText laid = await _pumpSite(
            tester,
            site,
            '\tab\nxyz',
            overrides: overrides,
            direction: TextDirection.rtl,
            // Wide enough for the code block header row (including spacing
            // overrides) while narrower than the tabbed line so the code body
            // overflows and keeps its own width.
            width: 150,
          );
          final double edge = laid.width;
          final TextBox tab = laid.box(0, 1);
          expect(tab.right, closeTo(edge, 1e-3));
          expect((edge - tab.left) / unit, closeTo(8, 1e-4));
          expect(laid.box(6, 7).right, closeTo(edge, 1e-3));
          expect(laid.box(1, 2).left, greaterThanOrEqualTo(0));
          expect(edge - (8 * unit + 2 * letter), inInclusiveRange(0, 0.01));
          expect(laid.maxIntrinsicWidth, closeTo(edge, 1e-6));
          expect(laid.dryWidth, closeTo(edge, 1e-6));
        });

        if (site == _Site.codeBlock) {
          testWidgets('a fitting right-to-left fenced code block fills its '
              'overflow box inner width$label', (WidgetTester tester) async {
            // Mutation: dropping minChildWidth fill from
            // _UnboundedOverflowPolicy.resolve (the right-to-left code leaf
            // shrinks to its content width instead of filling the box's inner
            // width).
            final _CodeText laid = await _pumpSite(
              tester,
              site,
              '\tab\nxyz',
              overrides: overrides,
              direction: TextDirection.rtl,
            );
            final RenderHorizontalOverflowBox box = tester
                .renderObject<RenderHorizontalOverflowBox>(
                  find.byType(MarkdownHorizontalOverflowBox),
                );
            expect(
              laid.width,
              closeTo(box.size.width - 2 * chrome.codeBodyPadding, 1e-3),
            );
            expect(box.debugMaxScrollOffset, 0.0);
          });
        }
      }

      testWidgets('the min intrinsic width of a fenced code block holds a '
          'line that starts with a tab$label', (WidgetTester tester) async {
        // Mutation: the fast leaf's min intrinsic width left uncorrected (the
        // tab's line fits beside the longest word by the width the layout
        // reports, but reaches past it by half the tab's letter spacing).
        final String word = 'abcdefghij'.substring(0, overrides ? 10 : 9);
        final String code = '$word\n\tab';
        await _pumpSite(tester, _Site.codeBlock, code, overrides: overrides);
        final double reach = 8 * unit + 2 * letter;
        expect(word.length * letter, lessThan(reach));
        final double min = _codeLeaf(
          tester,
          code,
        ).getMinIntrinsicWidth(double.infinity);
        expect(min, greaterThanOrEqualTo(reach - 1e-3));
        expect(min, lessThan(reach + letter));
      });
    }
  });
}

const MarkdownThemeData _theme = MarkdownThemeData.light();

/// Where the engine draws code text with tab stops.
enum _Site {
  /// The body of a fenced code block.
  codeBlock('a fenced code block'),

  /// A fenced code block the streaming canvas draws.
  canvas('a streamed code block'),

  /// The source card of a diagram that does not compile.
  diagramSource("an invalid diagram's source card"),

  /// The source card of a diagram whose fence is still open while streaming.
  diagramPreview('a streaming diagram preview'),

  /// Display math drawn as its source.
  mathFallback('a raw display-math fallback');

  const _Site(this.label);

  final String label;
}

/// Code text as a site laid it out, read in its paragraph's coordinates.
final class _CodeText {
  _CodeText({
    required this.text,
    required this.boxesOf,
    required this.width,
    required this.maxIntrinsicWidth,
    required this.dryWidth,
  });

  /// The code text the paragraph holds.
  final String text;

  /// The boxes of the characters from a start to an end offset.
  final List<TextBox> Function(int start, int end) boxesOf;

  /// The width the paragraph is laid out at.
  final double width;

  /// The paragraph's max intrinsic width.
  final double maxIntrinsicWidth;

  /// The width of the paragraph's dry layout in loose constraints.
  final double dryWidth;

  /// The box around the characters of [text] from [start] to [end].
  TextBox box(int start, int end) {
    final List<TextBox> boxes = boxesOf(start, end);
    return TextBox.fromLTRBD(
      boxes
          .map((TextBox b) => b.left)
          .reduce((double a, double b) => a < b ? a : b),
      boxes.first.top,
      boxes
          .map((TextBox b) => b.right)
          .reduce((double a, double b) => a > b ? a : b),
      boxes.first.bottom,
      boxes.first.direction,
    );
  }
}

/// The left edge, from the paragraph's left edge, of each character that
/// follows a tab in left-to-right [code] drawn in the test font at [glyph]
/// per character, worked out here so the cases do not read the arithmetic
/// they test: a line starts half the letter spacing in, and a tab ends at the
/// first multiple of eight space advances at least half a glyph on.
List<(int, double)> _afterTabs(
  String code, {
  required double glyph,
  required bool overrides,
}) {
  final double letterSpacing = overrides ? _overrideLetterSpacing : 0;
  final double unit =
      glyph + (overrides ? _overrideLetterSpacing + _overrideWordSpacing : 0);
  final List<(int, double)> out = <(int, double)>[];
  double x = letterSpacing / 2;
  for (int i = 0; i < code.length; i++) {
    if (code[i] == '\n') {
      x = letterSpacing / 2;
    } else if (code[i] == '\t') {
      x = _expectedStop(x, 8 * unit, glyph / 2);
      if (i + 1 < code.length && code[i + 1] != '\t' && code[i + 1] != '\n') {
        out.add((i + 1, x));
      }
    } else {
      x += glyph + letterSpacing;
    }
  }
  return out;
}

/// [view] in an app [width] wide, in [direction], with the spacing overrides
/// when [overrides] is true.
Widget _viewHost(
  Widget view, {
  required bool overrides,
  TextDirection direction = TextDirection.ltr,
  double width = 600,
}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery.applyTextStyleOverrides(
      lineHeightScaleFactorOverride: null,
      letterSpacingOverride: overrides ? _overrideLetterSpacing : null,
      wordSpacingOverride: overrides ? _overrideWordSpacing : null,
      paragraphSpacingOverride: null,
      child: Directionality(
        textDirection: direction,
        // The app's text theme sets a letter spacing of its own; the cases
        // count only the overrides' spacing.
        child: DefaultTextStyle.merge(
          style: const TextStyle(letterSpacing: 0, wordSpacing: 0),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, height: 600, child: view),
          ),
        ),
      ),
    ),
  ),
);

RenderMarkdownStreamingCanvas _canvas(WidgetTester tester) =>
    tester.renderObject<RenderMarkdownStreamingCanvas>(
      find.byType(MarkdownStreamingCanvasLeaf),
    );

RenderMarkdownParagraph _codeLeaf(WidgetTester tester, String code) =>
    (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
        .whereType<RenderMarkdownParagraph>()
        .where((RenderMarkdownParagraph p) => p.leafText == code)
        .single;

/// Pumps [code] at [site] in a view [width] wide and reads it back.
Future<_CodeText> _pumpSite(
  WidgetTester tester,
  _Site site,
  String code, {
  required bool overrides,
  TextDirection direction = TextDirection.ltr,
  double width = 600,
}) async {
  Future<void> pump(Widget view) => tester.pumpWidget(
    _viewHost(view, overrides: overrides, direction: direction, width: width),
  );
  StreamingMarkdownController stream(String source) {
    final StreamingMarkdownController controller =
        StreamingMarkdownController();
    addTearDown(controller.dispose);
    controller.append(source);
    return controller;
  }

  switch (site) {
    case _Site.codeBlock:
      await pump(MarkdownView('```\n$code\n```\n', theme: _theme));
      await tester.pump();
      final RenderMarkdownParagraph leaf = _codeLeaf(tester, code);
      return _CodeText(
        text: leaf.leafText,
        boxesOf: (int start, int end) {
          final Rect rect = leaf.textRangeRect(start, end)!;
          return <TextBox>[
            TextBox.fromLTRBD(
              rect.left,
              rect.top,
              rect.right,
              rect.bottom,
              direction,
            ),
          ];
        },
        width: leaf.size.width,
        maxIntrinsicWidth: leaf.getMaxIntrinsicWidth(double.infinity),
        dryWidth: leaf.getDryLayout(const BoxConstraints()).width,
      );
    case _Site.canvas:
      await pump(
        MarkdownView.streaming(
          // A view of one block is not drawn on the canvas.
          controller: stream('Code:\n\n```\n$code\n```\n'),
          theme: _theme,
        ),
      );
      await tester.pump();
      final ({
        String plainText,
        InlineSpan? span,
        Offset offset,
        double width,
        int lineCount,
      })
      run = _canvas(tester).debugTextRuns
          .where((r) => r.plainText == code)
          .single;
      // The canvas paints its code painter at the width it is laid out at.
      final TextPainter painter = TextPainter(
        text: run.span,
        textDirection: direction,
      )..layout(minWidth: run.width, maxWidth: run.width);
      addTearDown(painter.dispose);
      return _CodeText(
        text: run.span!.toPlainText(),
        boxesOf: (int start, int end) => painter.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        ),
        width: run.width,
        maxIntrinsicWidth: run.width,
        dryWidth: run.width,
      );
    case _Site.diagramSource:
      await pump(MarkdownView('```mermaid\n$code\n```\n', theme: _theme));
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      return _paragraphText(tester, code);
    case _Site.diagramPreview:
      await pump(
        MarkdownView.streaming(
          controller: stream('```mermaid\n$code\n'),
          theme: _theme,
        ),
      );
      await tester.pump();
      expect(find.text('Mermaid diagram preview'), findsOneWidget);
      return _paragraphText(tester, code);
    case _Site.mathFallback:
      await pump(
        MarkdownView(
          // Display math drops the white space around its source, so the
          // code starts the source's second line.
          '\$\$\nm\n$code\n\$\$\n',
          theme: _theme,
          delegates: const MarkdownBuilderDelegates(enableBuiltInMath: false),
        ),
      );
      await tester.pump();
      return _paragraphText(tester, code);
  }
}

/// The paragraph whose text holds [code] at the start of a line, read from
/// [code]'s start.
_CodeText _paragraphText(WidgetTester tester, String code) {
  final RenderParagraph p =
      (Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
          .whereType<RenderParagraph>()
          .where((RenderParagraph p) => p.text.toPlainText().contains(code))
          .single;
  final String text = p.text.toPlainText();
  final int base = text.indexOf(code);
  expect(base == 0 || text[base - 1] == '\n', isTrue);
  return _CodeText(
    text: text.substring(base, base + code.length),
    boxesOf: (int start, int end) => p.getBoxesForSelection(
      TextSelection(baseOffset: base + start, extentOffset: base + end),
    ),
    width: p.size.width,
    maxIntrinsicWidth: p.getMaxIntrinsicWidth(double.infinity),
    dryWidth: p.getDryLayout(const BoxConstraints()).width,
  );
}

/// The edge a paragraph's lines meet.
enum _Edge { left, right, center }

/// Where a paragraph with an alignment of its own is laid out.
enum _AlignedHost {
  /// An unbounded horizontal overflow box, as code blocks use.
  overflowBox('in an overflow box', null, true),

  /// Loose constraints, not wrapping.
  loose('in loose constraints', double.infinity, false),

  /// A fixed width wider than the text, wrapping.
  bounded('in a fixed width', 300, true),

  /// A fixed width wider than the text, not wrapping.
  boundedNoWrap('in a fixed width without wrapping', 300, false);

  const _AlignedHost(this.label, this.width, this.softWrap);

  final String label;
  final double? width;
  final bool softWrap;
}

/// The width of the box an overflow-box host scrolls inside.
const double _ownWidthViewport = 100;

/// Where a paragraph is laid out at its own width.
enum _Host {
  /// An unbounded horizontal overflow box, as code blocks use.
  overflowBox('in an overflow box'),

  /// Loose constraints, the paragraph not wrapping.
  loose('in loose constraints');

  const _Host(this.label);

  final String label;
}

Widget _hosted(
  Widget child, {
  bool overrides = false,
  TextDirection direction = TextDirection.ltr,
}) => MediaQuery(
  data: overrides
      ? const MediaQueryData(
          letterSpacingOverride: _overrideLetterSpacing,
          wordSpacingOverride: _overrideWordSpacing,
        )
      : const MediaQueryData(),
  child: Directionality(
    textDirection: direction,
    child: DefaultTextStyle(
      style: _code,
      child: Align(alignment: Alignment.topLeft, child: child),
    ),
  ),
);

RenderParagraph _paragraphOf(WidgetTester tester) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(MarkdownRichText),
        matching: find.byWidgetPredicate((Widget w) => w is RichText),
      ),
    );

/// [text] laid out at its own width in [host].
Future<RenderParagraph> _pumpOwnWidth(
  WidgetTester tester,
  _Host host,
  MarkdownRichText text, {
  bool overrides = false,
  TextDirection direction = TextDirection.ltr,
}) async {
  await tester.pumpWidget(
    _hosted(
      switch (host) {
        _Host.overflowBox => SizedBox(
          width: _ownWidthViewport,
          child: MarkdownHorizontalOverflowBox(
            theme: const MarkdownThemeData.light(),
            showScrollbar: false,
            child: text,
          ),
        ),
        _Host.loose => DefaultTextStyle.merge(softWrap: false, child: text),
      },
      overrides: overrides,
      direction: direction,
    ),
  );
  return _paragraphOf(tester);
}

String _escaped(String text) => text
    .replaceAll('\t', r'\t')
    .replaceAll('\n', r'\n')
    .replaceAll('\r', r'\r');
