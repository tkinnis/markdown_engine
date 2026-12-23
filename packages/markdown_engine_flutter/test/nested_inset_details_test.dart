import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart';
import 'package:markdown_engine_flutter/src/flow_padding.dart';

/// Where a view draws its texts and the boxes of it that scroll sideways.
typedef _Drawn = ({Map<String, Rect> texts, Map<Rect, double> boxes});

const String _body = 'Body of several words that need their room';

/// The body of a details block that nests 16 quotes.
final String _deepBody = '${'> ' * 16}$_body';

/// The containers a details block lies in, none deep without the body of the
/// details block.
final Map<String, String Function(String body, {bool open})>
_sources = <String, String Function(String body, {bool open})>{
  'a quote': (String body, {bool open = false}) =>
      '> <details${open ? ' open' : ''}>\n> <summary>Summary line</summary>\n'
      '>\n> $body\n>\n> </details>\n',
  'an alert': (String body, {bool open = false}) =>
      '> [!NOTE]\n> <details${open ? ' open' : ''}>\n'
      '> <summary>Summary line</summary>\n>\n> $body\n>\n> </details>\n',
  'no container': (String body, {bool open = false}) =>
      '<details${open ? ' open' : ''}>\n<summary>Summary line</summary>\n\n'
      '$body\n\n</details>\n',
  'an item beside another': (String body, {bool open = false}) =>
      '- Item\n\n  <details${open ? ' open' : ''}>\n'
      '  <summary>Summary line</summary>\n\n  $body\n\n  </details>\n- Other\n',
  'a footnote': (String body, {bool open = false}) =>
      'Ref[^1]\n\n[^1]: Note\n\n    <details${open ? ' open' : ''}>\n'
      '    <summary>Summary line</summary>\n\n    $body\n\n    </details>\n',
};

/// A list in a footnote is an inline box in the branch the footnote starts,
/// which is three levels deep with the details block closed.
String _inlineListSource(String body, {bool open = false}) =>
    'Ref[^1]\n\n[^1]: - Note\n\n      <details${open ? ' open' : ''}>\n'
    '      <summary>Summary line</summary>\n\n      $body\n\n      </details>\n';

Future<void> _pump(
  WidgetTester tester,
  String source, {
  required double width,
  MarkdownController? controller,
  bool virtualize = true,
  Key? key,
}) async {
  tester.view.physicalSize = const Size(1000.0, 4000.0);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: MarkdownView(
              source,
              key: key ?? UniqueKey(),
              controller: controller,
              options: const MarkdownOptions(
                resolveHtml: true,
                htmlTagSet: MarkdownHtmlTagSet.engine,
              ),
              theme: const MarkdownThemeData.light(),
              padding: EdgeInsets.zero,
              renderOptions: MarkdownRenderOptions(
                virtualizeContainerItems: virtualize,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

_Drawn _drawn(WidgetTester tester) {
  final Map<String, Rect> texts = <String, Rect>{};
  final Map<Rect, double> boxes = <Rect, double>{};
  for (final RenderObject object
      in Set<RenderObject>.identity()..addAll(tester.allRenderObjects)) {
    if (object is MarkdownTextLeaf) {
      final MarkdownTextLeaf leaf = object as MarkdownTextLeaf;
      if (leaf.isContentLeaf) {
        texts[leaf.leafText] =
            leaf.leafBox.localToGlobal(Offset.zero) & leaf.leafBox.size;
      }
    }
    if (object is RenderHorizontalOverflowBox && object.debugIsOverflowing) {
      boxes[object.localToGlobal(Offset.zero) & object.size] =
          object.debugMaxScrollOffset;
    }
  }
  return (texts: texts, boxes: boxes);
}

void _expectDrawn(_Drawn actual, _Drawn expected, String reason) {
  expect(actual.texts, expected.texts, reason: reason);
  expect(actual.boxes, expected.boxes, reason: reason);
}

/// The block id of the one details block drawn, read from its key.
String _detailsId(WidgetTester tester) {
  const String prefix = 'details-';
  final Iterable<String> ids = tester.allWidgets
      .map((Widget widget) => widget.key)
      .whereType<ValueKey<String>>()
      .map((ValueKey<String> key) => key.value)
      .where((String value) => value.startsWith(prefix))
      .map((String value) => value.substring(prefix.length));
  return ids.toSet().single;
}

Future<void> _tapSummary(WidgetTester tester) async {
  await tester.tapAt(
    _drawn(tester).texts['Summary line']!.topLeft + const Offset(5.0, 5.0),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final MapEntry<String, String Function(String body, {bool open})> entry
      in <String, String Function(String body, {bool open})>{
        ..._sources,
        'an inline footnote list': _inlineListSource,
      }.entries) {
    testWidgets('a closed details block in ${entry.key} reserves nothing for '
        'the containers in its body, and the containers around it follow it '
        'as it opens and closes', (WidgetTester tester) async {
      for (final double width in <double>[420.0, 230.0, 200.0]) {
        for (final String owner in <String>['none', 'tap', 'call']) {
          final String at = '$width px, $owner';
          await _pump(tester, entry.value(_body), width: width);
          // Closed, the block draws the same whatever its body holds.
          final _Drawn closed = _drawn(tester);
          if (_sources.containsKey(entry.key)) {
            expect(closed.boxes, isEmpty, reason: at);
          }
          await _pump(tester, entry.value(_deepBody, open: true), width: width);
          final _Drawn open = _drawn(tester);
          expect(open.boxes, hasLength(1), reason: at);

          final MarkdownController? controller = owner == 'none'
              ? null
              : MarkdownController();
          addTearDown(() => controller?.dispose());
          await _pump(
            tester,
            entry.value(_deepBody),
            width: width,
            controller: controller,
          );
          Future<void> set({required bool isOpen}) async {
            if (owner == 'call') {
              controller!.setDetailsOpen(_detailsId(tester), isOpen);
              await tester.pumpAndSettle();
            } else {
              await _tapSummary(tester);
            }
          }

          _expectDrawn(_drawn(tester), closed, '$at, as it starts');
          for (int i = 0; i < 2; i++) {
            await set(isOpen: true);
            _expectDrawn(_drawn(tester), open, '$at, opened $i');
            await set(isOpen: false);
            _expectDrawn(_drawn(tester), closed, '$at, closed $i');
          }
        }
      }
    });
  }

  testWidgets('a deep item that holds a details block follows it in a list '
      'laid out whole as in its rows', (WidgetTester tester) async {
    final String source = _sources['an item beside another']!(_deepBody);
    await _pump(tester, source, width: 200.0);
    final _Drawn closed = _drawn(tester);
    await _tapSummary(tester);
    final _Drawn open = _drawn(tester);
    await _pump(tester, source, width: 200.0, virtualize: false);
    _expectDrawn(_drawn(tester), closed, 'closed');
    await _tapSummary(tester);
    _expectDrawn(_drawn(tester), open, 'open');
  });

  testWidgets('a details block keeps the keyboard focus as it opens and '
      'closes', (WidgetTester tester) async {
    for (final MapEntry<String, String Function(String body, {bool open})> entry
        in _sources.entries) {
      await _pump(tester, entry.value(_deepBody), width: 200.0);
      final FocusNode focus = Focus.of(
        tester.element(find.text('Summary line')),
      );
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasPrimaryFocus, isTrue, reason: entry.key);
      for (final bool isOpen in <bool>[true, false, true]) {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          _drawn(tester).texts.containsKey(_body),
          isOpen,
          reason: entry.key,
        );
        expect(focus.hasPrimaryFocus, isTrue, reason: entry.key);
      }
    }
  });

  testWidgets('a details block the reader opened or closed keeps its state as '
      'its text is edited, until its source starts it out another way', (
    WidgetTester tester,
  ) async {
    const Key key = ValueKey<String>('view');
    final String Function(String body, {bool open}) source =
        _sources['a quote']!;
    await _pump(tester, source(_deepBody), width: 200.0, key: key);
    await _tapSummary(tester);
    await _pump(tester, source('$_deepBody edited'), width: 200.0, key: key);
    expect(_drawn(tester).texts, contains('$_body edited'));
    expect(_drawn(tester).boxes, hasLength(1));
    await _tapSummary(tester);
    await _pump(tester, source(_deepBody), width: 200.0, key: key);
    expect(_drawn(tester).texts, isNot(contains(_body)));
    await _pump(tester, source(_deepBody, open: true), width: 200.0, key: key);
    expect(_drawn(tester).texts, contains(_body));
    expect(_drawn(tester).boxes, hasLength(1));
  });

  // Mutation: keep the state in `_DetailsBranchState.isOpen` when the block
  // says something else about how it starts out.
  testWidgets('a details block the reader closed starts out open again once '
      'its source said otherwise in between', (WidgetTester tester) async {
    const Key key = ValueKey<String>('view');
    final String Function(String body, {bool open}) source =
        _sources['a quote']!;
    final String open = source(_body, open: true);
    await _pump(tester, open, width: 200.0, key: key);
    await _tapSummary(tester);
    expect(_drawn(tester).texts, isNot(contains(_body)));
    await _pump(tester, source(_body), width: 200.0, key: key);
    expect(_drawn(tester).texts, isNot(contains(_body)));
    await _pump(tester, open, width: 200.0, key: key);
    expect(_drawn(tester).texts, contains(_body));
  });

  testWidgets('the intrinsic widths of a branch whose closed details block '
      'folds its deep part away are those of a shallow branch', (
    WidgetTester tester,
  ) async {
    Future<(double, double)> widths(String body) async {
      await _pump(tester, _sources['a quote']!(body), width: 200.0);
      final RenderBox branch = tester
          .renderObjectList<RenderBox>(
            find.byWidgetPredicate(
              (Widget widget) =>
                  widget is MarkdownFlowPadding ||
                  widget is MarkdownHorizontalOverflowBox,
            ),
          )
          .first;
      return (
        branch.getMinIntrinsicWidth(double.infinity),
        branch.getMaxIntrinsicWidth(double.infinity),
      );
    }

    expect(await widths(_deepBody), await widths(_body));
  });
}
