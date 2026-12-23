import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/float_flow.dart';
import 'package:markdown_engine_flutter/src/row_repaint.dart';

import 'support/png_data_url.dart';

String _float({int width = 220, int height = 80, String side = 'left'}) =>
    '<img align="$side" width="$width" height="$height" alt="" '
    'src="${pngDataUrl(0, 0, 255)}">';

final MarkdownOptions _options = const MarkdownOptions.github(
  urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
);

Future<void> _pump(WidgetTester tester, String source, {double width = 500}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: MarkdownView(source, options: _options, selectable: false),
            ),
          ),
        ),
      ),
    );

double? _laidOutBaseline(RenderBox box) {
  RenderObject.debugCheckingIntrinsics = true;
  try {
    return box.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true);
  } finally {
    RenderObject.debugCheckingIntrinsics = false;
  }
}

/// The boxes laid out beside at least one float.
List<RenderBox> _besideFloats(WidgetTester tester) => <RenderBox>[
  for (final RenderObject object
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
    if (object case final RenderBox box)
      if (box.constraints case final MarkdownFlowConstraints constraints)
        if (!constraints.exclusions.isEmpty) box,
];

/// Checks that each of [boxes] answers its size, its first baseline and its
/// last baseline from dry layouts as it was laid out.
void _expectDryMatchesLayout(Iterable<RenderBox> boxes) {
  for (final RenderBox box in boxes) {
    final BoxConstraints constraints = box.constraints;
    final String reason = '${box.runtimeType} under $constraints';
    final Size dry = box.getDryLayout(constraints);
    expect(dry.width, moreOrLessEquals(box.size.width), reason: reason);
    expect(dry.height, moreOrLessEquals(box.size.height), reason: reason);
    _expectSameLine(
      box.getDryBaseline(constraints, TextBaseline.alphabetic),
      _laidOutBaseline(box),
      'first baseline of $reason',
    );
    _expectSameLine(
      markdownDryLastBaselineOf(box, constraints),
      markdownLastBaselineOf(box),
      'last baseline of $reason',
    );
  }
}

void _expectSameLine(double? dry, double? laidOut, String reason) => expect(
  dry,
  laidOut == null ? isNull : moreOrLessEquals(laidOut),
  reason: reason,
);

/// [source] with each line after its first indented by [by].
String _indent(String source, String by) => source.split('\n').join('\n$by');

void main() {
  const String words =
      'Words beside the float that wrap into several short lines next to it';
  const String code = '```\nconst int value = 1;\n```';

  const String table =
      '| One | Column two in several words | Column three |\n'
      '| - | - | - |\n'
      '| several words | several words | several words |';

  final Map<String, String> documents = <String, String>{
    'a text item': '- $words\n- after\n',
    'a code item': '- ${_indent(code, '  ')}\n- after\n',
    'a text item above code': '- $words\n\n  ${_indent(code, '  ')}\n',
    'code in a nested list': '- - ${_indent(code, '    ')}\n',
    'code in a quote': '> ${_indent(code, '> ')}\n',
    'text in a quoted list': '> - $words\n> - after\n',
    'code in a quoted ordered list': '> 10. ${_indent(code, '>     ')}\n',
    'a table item': '- ${_indent(table, '  ')}\n- after\n',
    'a table in a nested list': '- - ${_indent(table, '    ')}\n',
    'a table in a quote': '> ${_indent(table, '> ')}\n',
    'a table in a deep quote': '> > > ${_indent(table, '> > > ')}\n',
    'a deep quote of code': '> > > ${_indent(code, '> > > ')}\n',
    'a deep quote of text': '> > > $words\n',
    'a deep list of code': '- - - - ${_indent(code, '        ')}\n',
    'an item under a small heading': '- ###### $words\n',
    'a table above text in one item': '- ${_indent(table, '  ')}\n\n  $words\n',
    'a heading item': '- # Heading that wraps beside the float\n\n  $words\n',
  };
  const List<({String name, int width, int height, String side})> floats =
      <({String name, int width, int height, String side})>[
        (name: 'a left float', width: 220, height: 80, side: 'left'),
        (name: 'a right float', width: 220, height: 80, side: 'right'),
        (name: 'a short float', width: 160, height: 56, side: 'left'),
      ];
  for (final MapEntry<String, String> document in documents.entries) {
    for (final float in floats) {
      testWidgets('${document.key} beside ${float.name} answers its dry size and '
          'baselines as it is laid out', (WidgetTester tester) async {
        await _pump(
          tester,
          '${_float(width: float.width, height: float.height, side: float.side)}'
          ' Lead.\n\n${document.value}',
        );
        final List<RenderBox> boxes = _besideFloats(tester);
        expect(boxes, isNotEmpty);
        _expectDryMatchesLayout(boxes);
      });
    }
  }

  testWidgets(
    'an item whose content avoids a float takes its marker and its height '
    'down with it',
    (WidgetTester tester) async {
      await _pump(
        tester,
        '${_float(width: 250, height: 60)} Lead.\n\n'
        '- ${_indent(table, '  ')}\n',
      );
      final RenderMarkdownItemRow row = tester
          .renderObjectList<RenderMarkdownItemRow>(find.byType(MarkdownItemRow))
          .single;
      final RenderBox marker = row.firstChild!;
      final RenderBox content = row.lastChild!;
      double topOf(RenderBox box) =>
          (box.parentData! as BoxParentData).offset.dy;
      expect(topOf(content), greaterThan(0.0));
      expect(row.size.height, topOf(content) + content.size.height);
      expect(
        topOf(marker) + _laidOutBaseline(marker)!,
        moreOrLessEquals(topOf(content) + _laidOutBaseline(content)!),
      );
    },
  );

  testWidgets(
    'an item that opens with a table answers its dry size and baselines as '
    'it is laid out without floats',
    (WidgetTester tester) async {
      for (final double width in <double>[500, 160]) {
        await _pump(tester, '- ${_indent(table, '  ')}\n', width: width);
        _expectDryMatchesLayout(
          tester.renderObjectList<RenderMarkdownItemRow>(
            find.byType(MarkdownItemRow),
          ),
        );
      }
    },
  );

  testWidgets(
    'an item whose marker sits lower than its content answers the last '
    'baseline of the content moved down to the marker',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: _FlowHost(
              child: MarkdownItemRow(
                mayReceiveFloats: true,
                children: <Widget>[
                  _LineBox(first: 25, last: 25, height: 30),
                  Expanded(child: _LineBox(first: 10, last: 32, height: 40)),
                ],
              ),
            ),
          ),
        ),
      );
      final RenderMarkdownItemRow row = tester
          .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
      expect(row.constraints, isA<MarkdownFlowConstraints>());
      expect(row.size.height, 55.0);
      expect(markdownLastBaselineOf(row), 47.0);
      _expectDryMatchesLayout(<RenderBox>[row]);
    },
  );

  // Mutation: replace `aligned?.contentDy` with `0.0` in
  // `RenderMarkdownItemRow.computeDryLastAlphabeticBaseline` so the dry last
  // baseline under plain `BoxConstraints` omits the downward content shift.
  testWidgets(
    'an item whose content sits lower than its marker under plain constraints '
    'answers its dry and laid-out baselines alike',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300.0,
              child: MarkdownItemRow(
                children: <Widget>[
                  _LineBox(first: 25, last: 25, height: 30),
                  Expanded(child: _LineBox(first: 10, last: 32, height: 40)),
                ],
              ),
            ),
          ),
        ),
      );
      final RenderMarkdownItemRow row = tester
          .renderObject<RenderMarkdownItemRow>(find.byType(MarkdownItemRow));
      expect(row.constraints, isNot(isA<MarkdownFlowConstraints>()));
      expect((row.lastChild!.parentData! as BoxParentData).offset.dy, 15.0);
      expect(row.size, const Size(300.0, 55.0));
      expect(_laidOutBaseline(row), 25.0);
      expect(
        row.getDryBaseline(row.constraints, TextBaseline.alphabetic),
        25.0,
      );
      expect(markdownLastBaselineOf(row), 47.0);
      expect(markdownDryLastBaselineOf(row, row.constraints), 47.0);
      _expectDryMatchesLayout(<RenderBox>[row]);
    },
  );

  testWidgets(
    "a leader row beside a float answers its content's line, to which its "
    'leader moves',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: _FlowHost(
              child: MarkdownBaselineLeaderRow(
                children: <Widget>[
                  _LineBox(first: 6, last: 6, height: 8),
                  Expanded(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: _LineBox(first: 10, last: 32, height: 40),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final RenderBox row = tester.renderObject<RenderBox>(
        find.byType(MarkdownBaselineLeaderRow),
      );
      expect(row.constraints, isA<MarkdownFlowConstraints>());
      // The float leaves the content 170 of the 300: 130 above its line box.
      expect(_laidOutBaseline(row), 140.0);
      expect(
        row.getDryBaseline(row.constraints, TextBaseline.alphabetic),
        140.0,
      );
    },
  );
}

/// Lays its child out 300 wide in a flow that holds one float at its end.
class _FlowHost extends SingleChildRenderObjectWidget {
  const _FlowHost({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFlowHost();
}

class _RenderFlowHost extends RenderProxyBox {
  @override
  void performLayout() {
    child!.layout(
      MarkdownFlowConstraints.from(
        const BoxConstraints.tightFor(width: 300),
        exclusions: const FloatExclusions(<FloatExclusion>[
          FloatExclusion(
            side: MarkdownFloatSide.right,
            imageRect: Rect.fromLTWH(200, 0, 100, 200),
            marginRect: Rect.fromLTWH(190, 0, 110, 200),
          ),
        ]),
      ),
      parentUsesSize: true,
    );
    size = constraints.constrain(child!.size);
  }
}

/// A box of a flow with a first and a last line at fixed baselines.
class _LineBox extends LeafRenderObjectWidget {
  const _LineBox({
    required this.first,
    required this.last,
    required this.height,
  });

  final double first;
  final double last;
  final double height;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLineBox(first, last, height);
}

class _RenderLineBox extends RenderBox
    implements MarkdownFlowBox, MarkdownLastBaselineBox {
  _RenderLineBox(this.first, this.last, this.height);

  final double first;
  final double last;
  final double height;

  @override
  FloatExclusions get placedFloats => FloatExclusions.none;

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      FloatExclusions.none;

  @override
  double get firstLineStartInset => 0.0;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.constrain(Size(20, height));

  @override
  void performLayout() => size = computeDryLayout(constraints);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => first;

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => first;

  @override
  double? get lastAlphabeticBaseline => last;

  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) => last;
}
