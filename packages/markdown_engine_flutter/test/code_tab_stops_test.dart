import 'dart:async';
import 'dart:io';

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
    show RenderHorizontalOverflowBox;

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
