import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/flow_padding.dart';

Future<void> _pump(
  WidgetTester tester,
  String source, {
  required double width,
  TextDirection textDirection = TextDirection.ltr,
  MarkdownOptions options = const MarkdownOptions.github(),
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData(splashFactory: NoSplash.splashFactory),
    home: Directionality(
      textDirection: textDirection,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: MarkdownView(
              source,
              theme: MarkdownThemeData.light(),
              options: options,
              padding: EdgeInsets.zero,
              selectable: false,
            ),
          ),
        ),
      ),
    ),
  ),
);

Iterable<RenderMarkdownFlowPadding> _paddings(WidgetTester tester) =>
    tester.renderObjectList<RenderMarkdownFlowPadding>(
      find.byType(MarkdownFlowPadding),
    );

void main() {
  for (final TextDirection direction in TextDirection.values) {
    testWidgets(
      'no deep container answers a minimum width above the width it is laid '
      'out at once it gives up its end padding, ${direction.name}',
      (WidgetTester tester) async {
        // The width where the column leaves the text exactly the least a deep
        // container keeps for it, with every end padding given up.
        for (final (String source, double width) in <(String, double)>[
          ('> > > Hello\n', 246.0),
          ('> - > Hello\n', 254.0),
          ('- > > Hello\n', 254.0),
        ]) {
          await _pump(tester, source, width: width, textDirection: direction);
          final List<RenderMarkdownFlowPadding> paddings = _paddings(tester)
              .toList();
          expect(paddings, isNotEmpty);
          for (final RenderMarkdownFlowPadding padding in paddings) {
            expect(
              padding.getMinIntrinsicWidth(double.infinity),
              lessThanOrEqualTo(padding.size.width),
              reason: source,
            );
          }
        }
      },
    );
  }
}
