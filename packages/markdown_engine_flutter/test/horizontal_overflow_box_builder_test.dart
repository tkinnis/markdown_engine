import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

const double _viewWidth = 300.0;
const Key _lineKey = ValueKey<String>('builder-line');
const String _wideLine =
    'word word word word word word word word word word word word word word '
    'word word word word word word word word word word word word word word '
    'word word word word word word word word word word word word word word '
    'word word word word word word word word word word word word word word '
    'word word word word word word word word word word word word word word '
    'word word word word word word word word word word ';

final MarkdownThemeData _theme = const MarkdownThemeData.light().copyWith(
  scrollbarThumbColor: const Color(0xFF12AB34),
);

final Finder _box = find.byType(MarkdownHorizontalOverflowBox);
final Finder _line = find.byKey(_lineKey);

/// Pumps a narrow [MarkdownView] whose code block builder draws [line] in the
/// public overflow box with the view's theme, hosted by a [WidgetsApp] so the
/// view selects through a `SelectableRegion`, under a focus scope that takes
/// focus so Tab traverses from inside the app's shortcuts.
Future<void> _pumpBuilderView(
  WidgetTester tester,
  ValueNotifier<String> line,
) async {
  Widget codeBlock(BuildContext context, CodeBlockNode node) {
    return MarkdownHorizontalOverflowBox(
      theme: _theme,
      showScrollbar: true,
      child: ValueListenableBuilder<String>(
        valueListenable: line,
        builder: (BuildContext context, String text, Widget? _) =>
            MarkdownRichText(text, key: _lineKey),
      ),
    );
  }

  await tester.pumpWidget(
    WidgetsApp(
      color: const Color(0xFF000000),
      builder: (BuildContext context, Widget? _) => Overlay(
        initialEntries: <OverlayEntry>[
          OverlayEntry(
            builder: (BuildContext context) => FocusScope(
              autofocus: true,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _viewWidth,
                  height: 400.0,
                  child: MarkdownView(
                    'Before the code.\n\n```\nbody\n```\n\nAfter the code.\n',
                    theme: _theme,
                    delegates: MarkdownBuilderDelegates(
                      codeBlockBuilder: codeBlock,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  await tester.pump();
}

/// How far the line is scrolled: the box's left edge minus the line's.
double _scrolledBy(WidgetTester tester) =>
    tester.getTopLeft(_box).dx - tester.getTopLeft(_line).dx;

void main() {
  group(
    'a builder draws content wider than its column in the exported box',
    () {
      testWidgets(
        'the box overflows, reserves clearance below the line and paints the '
        "view theme's scrollbar thumb in it, with horizontal scroll semantics",
        (WidgetTester tester) async {
          // Mutation: remove MarkdownHorizontalOverflowBox from the barrel's
          // fast_text.dart show list -> this file does not compile.
          final SemanticsHandle semantics = tester.ensureSemantics();
          final ValueNotifier<String> line = ValueNotifier<String>(_wideLine);
          addTearDown(line.dispose);
          await _pumpBuilderView(tester, line);

          expect(_box, findsOneWidget);
          final Rect boxRect = tester.getRect(_box);
          final Rect lineRect = tester.getRect(_line);
          expect(boxRect.width, closeTo(_viewWidth, 0.01));
          expect(lineRect.width, greaterThan(boxRect.width * 4));
          expect(boxRect.height, greaterThan(lineRect.height));

          final Color thumb = _theme.resolveScrollbarThumbColor();
          expect(
            _box,
            paints..something((Symbol method, List<dynamic> arguments) {
              if (method != #drawRRect) {
                return false;
              }
              final RRect rrect = arguments[0] as RRect;
              final Paint paint = arguments[1] as Paint;
              return paint.color.toARGB32() == thumb.toARGB32() &&
                  rrect.top >= lineRect.height - 0.01 &&
                  rrect.bottom <= boxRect.height + 0.01;
            }),
          );

          expect(
            tester.getSemantics(_box),
            isSemantics(hasScrollLeftAction: true, hasScrollRightAction: false),
          );
          semantics.dispose();
        },
      );

      testWidgets('the box takes focus on Tab, then ArrowRight scrolls it', (
        WidgetTester tester,
      ) async {
        final ValueNotifier<String> line = ValueNotifier<String>(_wideLine);
        addTearDown(line.dispose);
        await _pumpBuilderView(tester, line);

        bool boxHasFocus() =>
            FocusManager.instance.primaryFocus?.context?.widget
                is MarkdownHorizontalOverflowBox;
        for (int i = 0; i < 6 && !boxHasFocus(); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(boxHasFocus(), isTrue);
        expect(_scrolledBy(tester), 0.0);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(
          _scrolledBy(tester),
          closeTo(_theme.chromeMetrics.scrollbarKeyboardStep, 0.01),
        );
      });

      testWidgets("showOnScreen of a rectangle near the line's end scrolls it "
          'into the box', (WidgetTester tester) async {
        final ValueNotifier<String> line = ValueNotifier<String>(_wideLine);
        addTearDown(line.dispose);
        await _pumpBuilderView(tester, line);

        final RenderBox lineBox = tester.renderObject<RenderBox>(_line);
        final Rect target = Rect.fromLTWH(
          lineBox.size.width - 30.0,
          0.0,
          20.0,
          lineBox.size.height,
        );
        lineBox.showOnScreen(rect: target);
        await tester.pump();

        expect(_scrolledBy(tester), greaterThan(0.0));
        final Rect boxRect = tester.getRect(_box);
        final Offset targetLeft = lineBox.localToGlobal(target.topLeft);
        final Offset targetRight = lineBox.localToGlobal(target.topRight);
        expect(targetLeft.dx, greaterThanOrEqualTo(boxRect.left - 0.01));
        expect(targetRight.dx, lessThanOrEqualTo(boxRect.right + 0.01));
      });

      testWidgets('a drag selection past the right edge autoscrolls the box', (
        WidgetTester tester,
      ) async {
        final ValueNotifier<String> line = ValueNotifier<String>(_wideLine);
        addTearDown(line.dispose);
        await _pumpBuilderView(tester, line);

        final Rect boxRect = tester.getRect(_box);
        final double y = tester.getCenter(_line).dy;
        final TestGesture drag = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(drag.removePointer);
        await drag.down(Offset(boxRect.left + 6.0, y));
        await tester.pump();
        for (final double x in <double>[100.0, 200.0, 280.0, 340.0, 420.0]) {
          await drag.moveTo(Offset(x, y));
          await tester.pump();
        }

        expect(_scrolledBy(tester), greaterThan(0.0));
        await drag.up();
        await tester.pump();
      });

      testWidgets(
        'when the content narrows, the scroll offset clamps to the new '
        'extent',
        (WidgetTester tester) async {
          // Mutation: drop the clamp of _scrollOffset to maxScroll in
          // _updateOverflowMetrics -> the narrower line keeps the wide line's
          // offset and ends left of the box's right edge.
          final ValueNotifier<String> line = ValueNotifier<String>(_wideLine);
          addTearDown(line.dispose);
          await _pumpBuilderView(tester, line);

          final RenderBox lineBox = tester.renderObject<RenderBox>(_line);
          lineBox.showOnScreen(
            rect: Rect.fromLTWH(
              lineBox.size.width - 10.0,
              0.0,
              10.0,
              lineBox.size.height,
            ),
          );
          await tester.pump();
          final double wideScroll = _scrolledBy(tester);
          expect(
            tester.getRect(_line).right,
            closeTo(tester.getRect(_box).right, 0.01),
          );

          line.value =
              'word word word word word word word word word word word word';
          await tester.pump();
          final Rect narrowerLine = tester.getRect(_line);
          final Rect boxRect = tester.getRect(_box);
          expect(narrowerLine.width, greaterThan(boxRect.width));
          expect(_scrolledBy(tester), lessThan(wideScroll));
          expect(narrowerLine.right, closeTo(boxRect.right, 0.01));

          line.value = 'word';
          await tester.pump();
          expect(_scrolledBy(tester), 0.0);
        },
      );
    },
  );
}
