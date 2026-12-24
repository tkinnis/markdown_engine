import 'dart:typed_data' show Int32List;
import 'dart:ui' as ui show LineMetrics, Paragraph, TextBox;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart' show SizedBox, WidgetSpan;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/code_tab_stops.dart'
    show codeTabMetricsOf, layoutInlineCodeTabs;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show RenderMarkdownParagraph;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/float_flow.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show InlineRunTables;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/text_layout.dart';

// BandedTextLayout driven directly with real painters, in Ahem at 16 px: one
// character is 16 px wide, so a line of a 400-px box holds 25. A platform's
// text layout answers those 16 px to a rounding error, so positions are
// compared within [_near].

const TextStyle _style = TextStyle(fontFamily: 'Ahem', fontSize: 16);
const TextStyle _code = TextStyle(
  fontFamily: 'Ahem',
  fontSize: 16,
  color: Color(0xFF1565C0),
);
const ParagraphLayoutInputs _ltr = ParagraphLayoutInputs(
  textDirection: TextDirection.ltr,
);
const ParagraphLayoutInputs _rtl = ParagraphLayoutInputs(
  textDirection: TextDirection.rtl,
);
const WidgetSpan _slot = WidgetSpan(child: SizedBox());
const String _object = '\uFFFC';

/// A left float whose margin box covers the content box from its top to
/// [bottom] and leaves [room] beside it in a box [width] wide.
FloatExclusions _leftFloat({
  required double room,
  required double bottom,
  double width = 400,
}) => FloatExclusions.none.adding(
  FloatExclusion.ofImage(
    side: MarkdownFloatSide.left,
    imageRect: Rect.fromLTRB(0, 0, width - room - 20, bottom),
    gap: 20,
  ),
);

BandedTextLayout _lay(BandedTextInput input) {
  final BandedTextLayout layout = BandedTextLayout();
  addTearDown(layout.dispose);
  layout.layout(input);
  return layout;
}

/// How far a text position may be from the whole pixel it stands for.
const double _near = 0.01;

Matcher _at(double value) => moreOrLessEquals(value, epsilon: _near);

Matcher _atOffset(Offset value) =>
    offsetMoreOrLessEquals(value, epsilon: _near);

Matcher _atRect(Rect value) => rectMoreOrLessEquals(value, epsilon: _near);

ui.TextBox _box(MarkdownTextLayout layout, int offset) =>
    layout.boxesForRange(offset, offset + 1).first;

InlineRunTables _tabs(List<int> offsets) =>
    InlineRunTables(codeTabOffsets: Int32List.fromList(offsets));

/// The fast leaf over [span], with the code tabs of [tables].
RenderMarkdownParagraph _fastLeaf(TextSpan span, InlineRunTables tables) =>
    RenderMarkdownParagraph(
      text: span,
      plainText: span.toPlainText(includeSemanticsLabels: false),
      textAlign: TextAlign.start,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      tables: tables,
    );

final class _RecordingCanvas implements Canvas {
  final List<Offset> paragraphs = <Offset>[];

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {
    paragraphs.add(offset);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('a float that does not fit beside its line goes to the line\'s '
      'bottom, and the line keeps its glyphs', () {
    const String before = 'aaaa bbbb cccc dd';
    const String after = 'dd eeee ffff gggg hhhh iiii jjjj kkkk llll';
    final BandedTextLayout layout = _lay(
      const BandedTextInput(
        text: TextSpan(
          style: _style,
          children: <InlineSpan>[
            TextSpan(text: before),
            _slot,
            TextSpan(text: after),
          ],
        ),
        paragraph: _ltr,
        contentWidth: 400,
        floats: <FlowFloat>[
          FlowFloat(
            anchor: before.length,
            side: MarkdownFloatSide.left,
            imageSize: Size(200, 40),
          ),
        ],
        floatGap: 20,
      ),
    );
    expect(layout.textLength, before.length + 1 + after.length);
    // 272 px of text precede the anchor, and a 220-px margin box leaves 180
    // beside it: the float goes to the first line's bottom.
    final FloatExclusion float = layout.floats.single;
    expect(float.imageRect, _atRect(const Rect.fromLTWH(0, 16, 200, 40)));
    // The first line is laid out as the unsplit text lays it out.
    final TextPainter unsplit = TextPainter(
      text: const TextSpan(style: _style, text: before + after),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 400);
    addTearDown(unsplit.dispose);
    for (int p = 0; p < 24; p++) {
      final int logical = p < before.length ? p : p + 1;
      expect(
        _box(layout, logical),
        unsplit
            .getBoxesForSelection(
              TextSelection(baseOffset: p, extentOffset: p + 1),
            )
            .first,
        reason: 'character $p of the first line',
      );
    }
    // The lines beside the float start at its margin box, and the text
    // below it returns to the content box.
    final int f = before.length + 1 + 'dd eeee '.length;
    expect(_box(layout, f).left, _at(220));
    expect(_box(layout, f).top, _at(16));
    final List<ui.LineMetrics> lines = layout.lineMetrics;
    expect(lines.last.left, 0);
    expect(lines.last.baseline, greaterThan(56));
    expect(layout.bands, hasLength(3));
    expect(layout.debugBandLayouts, lessThanOrEqualTo(2 * 1 + 1));
    // Mutation that fails this test: restart the band at the line's start
    // for a bottom placement (the line is laid out twice, four bands).
  });

  group('a line that does not fit its band', () {
    BandedTextLayout layOut(
      InlineSpan text, {
      List<PlaceholderDimensions>? dims,
    }) => _lay(
      BandedTextInput(
        text: text,
        paragraph: _ltr,
        contentWidth: 400,
        exclusions: _leftFloat(room: 120, bottom: 200),
        placeholderDimensions: dims ?? const <PlaceholderDimensions>[],
      ),
    );

    test('Chinese text stays beside the float, broken between ideographs', () {
      final BandedTextLayout layout = layOut(
        const TextSpan(style: _style, text: '中文中文中文中文中文中文'),
      );
      expect(_box(layout, 0).left, _at(280));
      expect(_box(layout, 0).top, 0);
      expect(_box(layout, 7).left, _at(280));
      expect(_box(layout, 7).top, _at(16));
      expect(layout.debugProbes, greaterThan(0));
      // Mutation that fails this test: read the line's word boundary in
      // place of the probe.
    });

    test('a URL whose first piece is wider than the band moves below', () {
      const String url =
          'https://example.com/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      expect(url, hasLength(60));
      final BandedTextLayout layout = layOut(
        const TextSpan(style: _style, text: url),
      );
      expect(_box(layout, 0).left, 0);
      expect(_box(layout, 0).top, _at(200));
      expect(layout.debugProbes, greaterThan(0));
      // Mutation that fails this test: no probe (an emergency break is kept
      // beside the float).
    });

    test('a hyphenated word breaks at its hyphen beside the float', () {
      final BandedTextLayout layout = layOut(
        const TextSpan(style: _style, text: 'well-known'),
      );
      expect(_box(layout, 0).left, _at(280));
      expect(_box(layout, 0).top, 0);
      expect(_box(layout, 5).left, _at(280));
      expect(_box(layout, 5).top, _at(16));
    });

    test('an unbreakable 200-px unit ended by a forced break moves below', () {
      final BandedTextLayout layout = layOut(
        const TextSpan(
          style: _style,
          children: <InlineSpan>[
            _slot,
            TextSpan(text: '\nabc'),
          ],
        ),
        dims: const <PlaceholderDimensions>[
          PlaceholderDimensions(
            size: Size(200, 16),
            alignment: PlaceholderAlignment.bottom,
          ),
        ],
      );
      expect(layout.placeholderBoxes.single.top, _at(200));
      expect(layout.placeholderBoxes.single.left, 0);
      expect(_box(layout, 2).top, _at(216));
      expect(layout.debugProbes, 0);
      // Mutation that fails this test: accept a line wider than its band.
    });

    test('lines ended by forced breaks are not probed', () {
      final BandedTextLayout layout = layOut(
        const TextSpan(style: _style, text: 'ab\ncd\nef\ngh'),
      );
      expect(_box(layout, 0).left, _at(280));
      expect(_box(layout, 9).left, _at(280));
      expect(_box(layout, 9).top, _at(48));
      expect(layout.debugProbes, 0);
      // Mutation that fails this test: probe every line.
    });
  });

  test('a first line taller than the band is laid out beside every float '
      'it crosses', () {
    final FloatExclusions floats = FloatExclusions(<FloatExclusion>[
      FloatExclusion.ofImage(
        side: MarkdownFloatSide.left,
        imageRect: const Rect.fromLTWH(0, 0, 80, 20),
        gap: 20,
      ),
      FloatExclusion.ofImage(
        side: MarkdownFloatSide.right,
        imageRect: const Rect.fromLTWH(320, 30, 80, 50),
        gap: 20,
      ),
    ]);
    final BandedTextLayout layout = _lay(
      BandedTextInput(
        text: const TextSpan(
          style: _style,
          children: <InlineSpan>[
            _slot,
            TextSpan(text: ' abc def ghi jkl mno pqr stu vwx'),
          ],
        ),
        paragraph: _ltr,
        contentWidth: 400,
        exclusions: floats,
        placeholderDimensions: const <PlaceholderDimensions>[
          PlaceholderDimensions(
            size: Size(60, 60),
            alignment: PlaceholderAlignment.bottom,
          ),
        ],
      ),
    );
    final ui.LineMetrics first = layout.lineMetrics.first;
    expect(first.height, greaterThanOrEqualTo(60));
    expect(layout.bands.first.keptRect.left, _at(100));
    expect(layout.bands.first.keptRect.right, _at(300));
    expect(first.left + first.width, lessThanOrEqualTo(300.5));
    expect(layout.debugBandLayouts, lessThan(8));
    // Mutation that fails this test: the band's height from the style's line
    // height only (the line runs under the right float).
  });

  test('a right-to-left paragraph cut inside `abc, (def)` keeps the bidi '
      'order of the unsplit paragraph', () {
    const String text = 'wxyz abc, (def) ghi jkl';
    final BandedTextLayout layout = _lay(
      BandedTextInput(
        text: const TextSpan(style: _style, text: text),
        paragraph: _rtl,
        contentWidth: 400,
        exclusions: _leftFloat(room: 160, bottom: 16),
      ),
    );
    final int open = text.indexOf('(');
    expect(layout.bands, hasLength(2));
    expect(layout.bands[1].start, open);
    final TextPainter unsplit = TextPainter(
      text: const TextSpan(style: _style, text: text),
      textDirection: TextDirection.rtl,
    )..layout(maxWidth: 160);
    addTearDown(unsplit.dispose);
    ui.TextBox unsplitBox(int i) => unsplit
        .getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1))
        .first;
    for (int i = open; i < open + 5; i++) {
      expect(
        _box(layout, i).direction,
        unsplitBox(i).direction,
        reason: 'direction of ${text[i]}',
      );
    }
    expect(unsplitBox(open).direction, TextDirection.ltr);
    // `(` stands left of `d` in both, as one left-to-right run.
    expect(unsplitBox(open).left, lessThan(unsplitBox(open + 1).left));
    expect(_box(layout, open).left, lessThan(_box(layout, open + 1).left));
    expect(
      _box(layout, open + 4).left,
      greaterThan(_box(layout, open + 3).left),
    );
    // The band starts with a left-to-right mark, for the `c` before it.
    expect(layout.bands[1].painterText.codeUnitAt(0), 0x200E);
    // Mutation that fails this test: no context mark (the brackets take the
    // paragraph's direction).
  });

  test('float anchors are left out of the painters', () {
    for (final double width in <double>[32, 40, 48, 64, 100, 400]) {
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: const TextSpan(
            style: _style,
            children: <InlineSpan>[
              TextSpan(text: 'a'),
              _slot,
              TextSpan(text: 'b'),
            ],
          ),
          paragraph: _ltr,
          contentWidth: width,
          floats: const <FlowFloat>[
            FlowFloat(
              anchor: 1,
              side: MarkdownFloatSide.left,
              imageSize: Size(10, 10),
            ),
          ],
          floatGap: 20,
        ),
      );
      for (final TextBand band in layout.bands) {
        expect(band.painterText, isNot(contains(_object)));
      }
      expect(layout.bands.first.painterText, 'ab', reason: 'width $width');
      expect(_box(layout, 0).top, _box(layout, 2).top, reason: 'width $width');
      expect(layout.textLength, 3);
    }
    final BandedTextLayout spaced = _lay(
      const BandedTextInput(
        text: TextSpan(
          style: _style,
          children: <InlineSpan>[
            TextSpan(text: 'a '),
            _slot,
            TextSpan(text: 'b'),
          ],
        ),
        paragraph: _ltr,
        contentWidth: 400,
        floats: <FlowFloat>[
          FlowFloat(
            anchor: 2,
            side: MarkdownFloatSide.left,
            imageSize: Size(10, 10),
          ),
        ],
        floatGap: 20,
      ),
    );
    expect(spaced.bands.first.painterText, 'a b');
    // Mutation that fails this test: keep the anchor in the painter text.
  });

  group('code tabs on every painter', () {
    late double unit;
    setUp(() {
      unit = codeTabMetricsOf(_code, TextScaler.noScaling).unit;
    });

    test('one band with no float spaces the tab as the fast leaf does', () {
      const TextSpan span = TextSpan(
        style: _style,
        children: <InlineSpan>[
          TextSpan(text: 'a\tb', style: _code),
          TextSpan(text: ' '),
          _slot,
        ],
      );
      const List<PlaceholderDimensions> dims = <PlaceholderDimensions>[
        PlaceholderDimensions(
          size: Size(20, 16),
          alignment: PlaceholderAlignment.bottom,
        ),
      ];
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: span,
          paragraph: _ltr,
          contentWidth: 400,
          tables: _tabs(<int>[1]),
          placeholderDimensions: dims,
        ),
      );
      expect(layout.bands, hasLength(1));
      expect(_box(layout, 2).left, moreOrLessEquals(8 * unit, epsilon: 0.01));
      final TextPainter reference = TextPainter(
        text: span,
        textDirection: TextDirection.ltr,
      )..setPlaceholderDimensions(dims);
      addTearDown(reference.dispose);
      layoutInlineCodeTabs(
        reference,
        content: span,
        tabOffsets: Int32List.fromList(<int>[1]),
        minWidth: 0,
        maxWidth: 400,
      );
      expect(
        _box(layout, 2),
        reference
            .getBoxesForSelection(
              const TextSelection(baseOffset: 2, extentOffset: 3),
            )
            .first,
      );
      final RenderMarkdownParagraph leaf = _fastLeaf(
        const TextSpan(
          style: _style,
          children: <InlineSpan>[TextSpan(text: 'a\tb', style: _code)],
        ),
        _tabs(<int>[1]),
      )..layout(const BoxConstraints(maxWidth: 400));
      expect(_box(layout, 2).left, _box(leaf.textLayout, 2).left);
      // Mutation that fails this test: skip the pass on the one band (the
      // tab draws its own glyph).
    });

    test('the intrinsic widths are the fast leaf\'s', () {
      const TextSpan span = TextSpan(
        style: _style,
        children: <InlineSpan>[
          TextSpan(text: 'a\tb', style: _code),
          TextSpan(text: ' xyz'),
        ],
      );
      final BandedTextLayout layout = BandedTextLayout();
      addTearDown(layout.dispose);
      final BandedTextInput input = BandedTextInput(
        text: span,
        paragraph: _ltr,
        contentWidth: 400,
        tables: _tabs(<int>[1]),
      );
      final RenderMarkdownParagraph leaf = _fastLeaf(span, _tabs(<int>[1]));
      expect(
        layout.maxIntrinsicWidth(input),
        moreOrLessEquals(
          leaf.getMaxIntrinsicWidth(double.infinity),
          epsilon: 0.01,
        ),
      );
      expect(
        layout.maxIntrinsicWidth(input),
        moreOrLessEquals(8 * unit + 5 * 16, epsilon: 0.01),
      );
      expect(
        layout.minIntrinsicWidth(input),
        moreOrLessEquals(
          leaf.getMinIntrinsicWidth(double.infinity),
          epsilon: 0.01,
        ),
      );
      // Mutation that fails this test: measure the intrinsic widths on the
      // unsplit painter without the pass.
    });

    test('the dry layout is the layout, with and without a float', () {
      // The stop after `abcdef` is 32 px on, so the spaced text is 256 px
      // wide and `zzzzzzzz` wraps on a 250-px line; with the tab's own
      // 16 px it is 240 px wide, one line.
      const TextSpan plain = TextSpan(
        style: _style,
        children: <InlineSpan>[
          TextSpan(text: 'abcdef\tzzzzzzzz', style: _code),
        ],
      );
      final BandedTextInput noFloat = BandedTextInput(
        text: plain,
        paragraph: _ltr,
        contentWidth: 250,
        tables: _tabs(<int>[6]),
      );
      final BandedTextLayout layout = _lay(noFloat);
      expect(layout.lineMetrics, hasLength(2));
      expect(layout.dryLayout(noFloat).size, layout.size);
      expect(layout.dryLayout(noFloat).placed.floats, isEmpty);
      const TextSpan floated = TextSpan(
        style: _style,
        children: <InlineSpan>[
          _slot,
          TextSpan(text: 'abcdef\tzzzzzzzz', style: _code),
        ],
      );
      final BandedTextInput withFloat = BandedTextInput(
        text: floated,
        paragraph: _ltr,
        contentWidth: 250,
        tables: _tabs(<int>[7]),
        floats: const <FlowFloat>[
          FlowFloat(
            anchor: 0,
            side: MarkdownFloatSide.left,
            imageSize: Size(10, 40),
          ),
        ],
        floatGap: 20,
      );
      final BandedTextLayout floatLayout = _lay(withFloat);
      final ({Size size, FloatExclusions placed}) dry = floatLayout.dryLayout(
        withFloat,
      );
      expect(dry.size, floatLayout.size);
      expect(dry.placed.floats, floatLayout.placedFloats.floats);
      expect(floatLayout.debugBandLayouts, greaterThan(0));
      // Mutation that fails this test: the dry layout without the pass on
      // its scratch painters.
    });

    test('a band narrowed by a float measures stops from the paragraph\'s '
        'starting content edge', () {
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: const TextSpan(
            style: _style,
            children: <InlineSpan>[
              _slot,
              TextSpan(text: 'a\tb', style: _code),
            ],
          ),
          paragraph: _ltr,
          contentWidth: 400,
          tables: _tabs(<int>[2]),
          floats: const <FlowFloat>[
            FlowFloat(
              anchor: 0,
              side: MarkdownFloatSide.left,
              imageSize: Size(120, 50),
            ),
          ],
          floatGap: 20,
        ),
      );
      expect(layout.floats.single.marginRect.right, _at(140));
      expect(_box(layout, 1).left, _at(140));
      final double b = _box(layout, 3).left;
      expect(b % (8 * unit), moreOrLessEquals(0, epsilon: 0.01));
      expect(b, moreOrLessEquals(16 * unit, epsilon: 0.01));
      // Mutation that fails this test: pass 0 as the origin (the stop moves
      // by the margin box's width, to 268).
    });
  });

  test('a line that starts a rounding error above a float\'s bottom is below '
      'the float', () {
    // Text layout answers single-precision heights, so a line 16 px tall may
    // end a hair above a float bottom at 16.
    final BandedTextLayout layout = _lay(
      BandedTextInput(
        text: const TextSpan(style: _style, text: 'aaaa bbbb cccc dddd'),
        paragraph: _ltr,
        contentWidth: 400,
        exclusions: _leftFloat(room: 160, bottom: 16.000002),
      ),
    );
    expect(layout.bands, hasLength(2));
    expect(layout.bands[0].origin.dx, _at(240));
    expect(layout.bands[1].origin.dx, 0);
    expect(layout.bands[1].start, 10);
    // Mutation that fails this test: compare the float's edges with the
    // band's exactly in `FloatExclusions` (the second line stays beside the
    // float).
  });

  test('each band has its own mirror, drawn and measured at its place', () {
    TextSpan text(Color color) => TextSpan(
      style: _style.copyWith(color: color),
      text: 'aaaa bbbb cccc dddd',
    );
    final TextSpan laidOut = text(const Color(0xFF000000));
    final BandedTextLayout layout = _lay(
      BandedTextInput(
        text: laidOut,
        paragraph: _ltr,
        contentWidth: 400,
        exclusions: _leftFloat(room: 160, bottom: 16),
      ),
    );
    expect(layout.bands, hasLength(2));
    expect(layout.bands[0].origin, _atOffset(const Offset(240, 0)));
    expect(layout.bands[1].origin, _atOffset(const Offset(0, 16)));
    final MarkdownMirroredText mirror = layout.mirror(
      text(const Color(0xFFFF0000)),
    );
    expect(mirror.debugBandCount, 2);
    for (int i = 0; i < 19; i++) {
      expect(
        mirror.boxesForRange(i, i + 1),
        layout.boxesForRange(i, i + 1),
        reason: 'character $i',
      );
    }
    final _RecordingCanvas canvas = _RecordingCanvas();
    mirror.paint(canvas, const Offset(5, 7));
    expect(canvas.paragraphs, <Matcher>[
      _atOffset(const Offset(245, 7)),
      _atOffset(const Offset(5, 23)),
    ]);
    layout.releaseMirror();
    expect(mirror.debugDisposed, isTrue);
    // Mutation that fails this test: one mirror over the unsplit text.
  });

  group('a float wider than the room beside it', () {
    test('a placed float puts the first line at its bottom', () {
      final BandedTextLayout layout = _lay(
        const BandedTextInput(
          text: TextSpan(
            style: _style,
            children: <InlineSpan>[
              _slot,
              TextSpan(text: 'aaaa bbbb cccc'),
            ],
          ),
          paragraph: _ltr,
          contentWidth: 400,
          floats: <FlowFloat>[
            FlowFloat(
              anchor: 0,
              side: MarkdownFloatSide.left,
              imageSize: Size(390, 100),
            ),
          ],
          floatGap: 20,
        ),
      );
      expect(
        layout.floats.single.imageRect,
        const Rect.fromLTWH(0, 0, 390, 100),
      );
      expect(
        _box(layout, 1).toRect(),
        _atRect(const Rect.fromLTRB(0, 100, 16, 116)),
      );
      expect(layout.bands.single.origin, const Offset(0, 100));
      expect(
        layout.bands.single.keptRect,
        _atRect(const Rect.fromLTRB(0, 100, 400, 116)),
      );
      expect(layout.size.width, _at(400));
      expect(layout.size.height, _at(116));
      // Mutation that fails this test: ignore band.top (the line is drawn
      // over the image, at y = 0).
    });

    test('an incoming exclusion puts the first line at its bottom', () {
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: const TextSpan(style: _style, text: 'aaaa bbbb cccc'),
          paragraph: _ltr,
          contentWidth: 400,
          exclusions: _leftFloat(room: -10, bottom: 50),
        ),
      );
      expect(_box(layout, 0).top, _at(50));
      expect(_box(layout, 0).left, _at(0));
      expect(layout.size.width, _at(400));
      expect(layout.size.height, _at(66));
      // Mutation that fails this test: ignore band.top.
    });
  });

  group('the seam answers in logical offsets', () {
    Offset centre(ui.TextBox box) => box.toRect().center;

    test('in a band after a cut, behind its context mark', () {
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: const TextSpan(style: _style, text: 'aaaa bbbb cccc dddd'),
          paragraph: _ltr,
          contentWidth: 400,
          exclusions: _leftFloat(room: 160, bottom: 16),
        ),
      );
      expect(layout.bands, hasLength(2));
      expect(layout.bands[1].start, 10);
      expect(layout.bands[1].mark, hasLength(1));
      const int c = 11;
      final ui.TextBox box = _box(layout, c);
      expect(box.top, _at(16));
      expect(layout.positionForOffset(centre(box)).offset, anyOf(c, c + 1));
      expect(
        layout.positionForOffset(Offset(box.left + 2, box.top + 8)).offset,
        c,
      );
      // Mutation that fails this: positionForOffset returns the painter
      // offset.
      expect(
        layout.glyphAt(centre(box))!.graphemeClusterCodeUnitRange,
        const TextRange(start: c, end: c + 1),
      );
      // Mutation that fails this: glyphAt returns the painter range start.
      expect(
        layout.caretOffset(const TextPosition(offset: c)),
        _atOffset(Offset(box.left, box.top)),
      );
      expect(layout.caretHeight(const TextPosition(offset: c)), _at(16));
      // Mutation that fails this: caretOffset passes the logical offset to
      // the painter.
    });

    test('after a float anchor the painter leaves out', () {
      final BandedTextLayout layout = _lay(
        const BandedTextInput(
          text: TextSpan(
            style: _style,
            children: <InlineSpan>[
              TextSpan(text: 'ab'),
              _slot,
              TextSpan(text: 'cd'),
            ],
          ),
          paragraph: _ltr,
          contentWidth: 400,
          floats: <FlowFloat>[
            FlowFloat(
              anchor: 2,
              side: MarkdownFloatSide.left,
              imageSize: Size(10, 10),
            ),
          ],
          floatGap: 20,
        ),
      );
      expect(layout.bands.single.painterText, 'abcd');
      const int c = 3;
      final ui.TextBox box = _box(layout, c);
      expect(box.left, _at(30 + 32));
      // The caret before `c` stands before the anchor; after `c` it is 4.
      expect(
        layout.positionForOffset(Offset(box.left + 2, box.top + 8)).offset,
        2,
      );
      expect(
        layout.positionForOffset(Offset(box.right - 2, box.top + 8)).offset,
        c + 1,
      );
      expect(
        layout.glyphAt(centre(box))!.graphemeClusterCodeUnitRange,
        const TextRange(start: c, end: c + 1),
      );
      expect(
        layout.caretOffset(const TextPosition(offset: c)),
        _atOffset(Offset(box.left, box.top)),
      );
      // Mutations that fail this test: positionForOffset answers in painter
      // offsets; glyphAt maps its range start as a caret position, before
      // the anchor; caretOffset passes the logical offset to the painter.
    });

    test('the first line\'s start inset is the margin box beside it', () {
      final BandedTextLayout left = _lay(
        BandedTextInput(
          text: const TextSpan(style: _style, text: 'aaaa bbbb cccc dddd'),
          paragraph: _ltr,
          contentWidth: 400,
          exclusions: _leftFloat(room: 160, bottom: 16),
        ),
      );
      expect(left.firstLineStartInset, _at(240));
      final BandedTextLayout right = _lay(
        BandedTextInput(
          text: const TextSpan(style: _style, text: 'aaaa bbbb cccc dddd'),
          paragraph: _rtl,
          contentWidth: 400,
          exclusions: FloatExclusions.none.adding(
            FloatExclusion.ofImage(
              side: MarkdownFloatSide.right,
              imageRect: const Rect.fromLTRB(180, 0, 400, 16),
              gap: 20,
            ),
          ),
        ),
      );
      expect(right.bands.first.keptRect.right, _at(160));
      expect(right.firstLineStartInset, _at(240));
      // Mutation that fails this test: firstLineStartInset returns 0.
    });
  });

  test('a band after a cut that opens with an inline box wider than the '
      'content box draws the box on its first line', () {
    final BandedTextLayout layout = _lay(
      BandedTextInput(
        text: const TextSpan(
          style: _style,
          children: <InlineSpan>[
            TextSpan(text: 'aaaa bbbb '),
            _slot,
          ],
        ),
        paragraph: _ltr,
        contentWidth: 400,
        exclusions: _leftFloat(room: 160, bottom: 16),
        placeholderDimensions: const <PlaceholderDimensions>[
          PlaceholderDimensions(
            size: Size(500, 16),
            alignment: PlaceholderAlignment.bottom,
          ),
        ],
      ),
    );
    expect(layout.bands, hasLength(2));
    expect(layout.bands[1].start, 10);
    expect(layout.bands[1].mark, isEmpty);
    expect(layout.placeholderBoxes.single.top, _at(16));
    expect(layout.size.height, _at(32));
    // Mutation that fails this test: give the band its context mark (the
    // paragraph layout breaks before the box, so a line holding only the
    // mark comes first).
  });

  group('the probe', () {
    test('a band that starts with a closing bracket in an unbreakable unit '
        'moves below the float', () {
      final String text = '${'a' * 25})bbbbbbb';
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: TextSpan(style: _style, text: text),
          paragraph: _ltr,
          contentWidth: 400,
          exclusions: FloatExclusions.none.adding(
            FloatExclusion.ofImage(
              side: MarkdownFloatSide.left,
              imageRect: const Rect.fromLTWH(0, 16, 260, 100),
              gap: 20,
            ),
          ),
        ),
      );
      expect(_box(layout, 0).top, 0);
      expect(_box(layout, 25).top, _at(116));
      expect(_box(layout, 25).left, 0);
      expect(layout.debugProbes, greaterThan(0));
      // Mutation that fails this test: probe the slice after a short word
      // and a space (no break before `)` follows a space, so the unit reads
      // as breakable).
    });

    test('prose whose lines end at spaces beside a float runs no probe', () {
      final BandedTextLayout layout = _lay(
        BandedTextInput(
          text: const TextSpan(style: _style, text: 'aaaa bbbb cccc dddd'),
          paragraph: _ltr,
          contentWidth: 400,
          exclusions: _leftFloat(room: 120, bottom: 200),
        ),
      );
      expect(_box(layout, 15).top, _at(48));
      expect(_box(layout, 15).left, _at(280));
      expect(layout.debugProbes, 0);
      // Mutation that fails this test: probe lines that end at a space.
    });
  });
}
