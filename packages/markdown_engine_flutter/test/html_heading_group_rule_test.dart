// An HTML `<h1>` or `<h2>` round several blocks draws one rule, below its
// last block, wherever the opening tag's block ends and the blocks after it
// begin: the converter marks the heading that opens the element's group
// (`HtmlInheritedContext.leadsHeadingGroup`), and that heading leaves the
// rule to the block that ends the group.
//
// The rules are read from the pixels painted, since a heading with no text
// paints its rule itself and has no widget for it.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, markdownTextLayoutOf;
import 'package:markdown_engine_flutter/src/list_bullet.dart'
    show MarkdownListBullet;

const MarkdownOptions _github = MarkdownOptions.github();
const Key _root = Key('root');
const List<String> _tags = <String>['h1', 'h2', 'h3', 'h4', 'h5', 'h6'];

/// A theme whose rules are the only thing painted red.
final MarkdownThemeData _theme = MarkdownThemeData.light().copyWith(
  border: const Color(0xFFFF0000),
);

/// [text] with [first] before its first line and [rest] before the others.
String _in(String first, String rest, String text) =>
    first +
    text
        .split('\n')
        .join('\n$rest')
        .replaceAll(RegExp(r'[ ]+$', multiLine: true), '');

String _plain(String text) => 'Before\n\n$text\n\nAfter\n';
String _quoted(String text) => _in('> ', '> ', text);
String _item(String text) => _in('- ', '  ', text);
String _footnote(String text) =>
    'Cited[^n].\n\n[^n]:\n${_in('    ', '    ', text)}';

final Map<String, String Function(String)> _places =
    <String, String Function(String)>{
      'at the top level': _plain,
      'in a quote': _quoted,
      'in a list item': _item,
      'in a footnote': _footnote,
    };

/// What an empty `<h3>` between two paragraphs adds in each place: the space
/// above a minor heading and one more gap.
const Map<String, double> _emptyHeadingSpace = <String, double>{
  'at the top level': 16.0,
  'in a quote': 13.0,
  'in a list item': 11.8,
  'in a footnote': 13.0,
};

String _group(String tag, {String attributes = '', String lead = ''}) =>
    '<$tag$attributes>$lead\n\nFirst\n\nSecond\n\n</$tag>';

Widget _host(Widget view) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: _root,
        child: ColoredBox(
          color: Colors.white,
          child: SizedBox(width: 400.0, height: 560.0, child: view),
        ),
      ),
    ),
  ),
);

Future<void> _pump(
  WidgetTester tester,
  MarkdownDocument document, {
  bool scrollable = true,
}) async {
  final Widget view = MarkdownView.document(
    key: UniqueKey(),
    document: document,
    theme: _theme,
    selectable: false,
    scrollable: scrollable,
  );
  await tester.pumpWidget(
    _host(scrollable ? view : SingleChildScrollView(child: view)),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

MarkdownDocument _parse(String source) =>
    const MarkdownEngine().parse(source, options: _github);

/// The top of every rule painted for a heading, read down a line near the
/// right edge that no text reaches. A footnote section draws a line of its own
/// above its notes, which is left out.
Future<List<double>> _rules(WidgetTester tester) async {
  final RenderRepaintBoundary root = tester.renderObject(find.byKey(_root));
  final (ByteData bytes, int width, int height) = (await tester.runAsync(
    () async {
      final ui.Image image = await root.toImage();
      final ByteData? data = await image.toByteData();
      final (ByteData, int, int) read = (data!, image.width, image.height);
      image.dispose();
      return read;
    },
  ))!;
  final List<double> out = <double>[];
  bool onRule = false;
  for (int y = 0; y < height; y++) {
    final int at = (y * width + 370) * 4;
    final bool red = bytes.getUint8(at) - bytes.getUint8(at + 1) > 60;
    if (red && !onRule) {
      out.add(y.toDouble());
    }
    onRule = red;
  }
  return _lineOrNull(tester, 'Cited') == null ? out : out.sublist(1);
}

/// The box of the line that draws [text].
Rect _line(WidgetTester tester, String text) =>
    _lineOrNull(tester, text) ?? fail('"$text" is not drawn');

Rect? _lineOrNull(WidgetTester tester, String text) {
  for (final Element element in tester.allElements) {
    if (element.widget
        case RichText(text: final InlineSpan span) ||
            MarkdownParagraphLeaf(text: final InlineSpan span)) {
      final int start = span.toPlainText().indexOf(text);
      if (start < 0) {
        continue;
      }
      final RenderBox box = element.renderObject! as RenderBox;
      return markdownTextLayoutOf(box)!
          .boxesForRange(start, start + text.length)
          .first
          .toRect()
          .shift(box.localToGlobal(Offset.zero));
    }
  }
  return null;
}

Future<void> _expectOneRuleBelow(WidgetTester tester, String text) async {
  final List<double> rules = await _rules(tester);
  expect(rules, hasLength(1), reason: 'rules at $rules');
  final double bottom = _line(tester, text).bottom;
  expect(rules.single, inInclusiveRange(bottom - 1.0, bottom + 12.0));
}

void main() {
  for (final MapEntry<String, String Function(String)> place
      in _places.entries) {
    // Mutations: leave the heading that opens a group unmarked in
    // `_appendBlockElement`'s heading branch, or draw its rule although it
    // is marked in `_buildHeading` (red: every test of this group, with a
    // rule above "First").
    group('an HTML heading round two paragraphs ${place.key}', () {
      for (final bool scrollable in <bool>[true, false]) {
        final String view = scrollable ? 'scrolling' : 'laid out whole';
        for (final String tag in <String>['h1', 'h2']) {
          testWidgets('<$tag> draws one rule, below the last, $view', (
            WidgetTester tester,
          ) async {
            await _pump(
              tester,
              _parse(place.value(_group(tag))),
              scrollable: scrollable,
            );
            await _expectOneRuleBelow(tester, 'Second');
          });
        }

        testWidgets('a heading with text before them draws one rule, $view', (
          WidgetTester tester,
        ) async {
          await _pump(
            tester,
            _parse(place.value(_group('h2', lead: 'Lead'))),
            scrollable: scrollable,
          );
          await _expectOneRuleBelow(tester, 'Second');
        });

        // Mutations: give the heading that opens the group the gap of any
        // heading in `blockGap` (red: "First" stands lower than in the
        // aligned form at every level), or only at some levels in
        // `endsInHeadingOpening` (red: the others).
        for (final String tag in _tags) {
          testWidgets('<$tag> takes the space of the aligned form, $view', (
            WidgetTester tester,
          ) async {
            await _pump(
              tester,
              _parse(place.value(_group(tag, attributes: ' align="left"'))),
              scrollable: scrollable,
            );
            final double aligned = _line(tester, 'First').top;
            await _pump(
              tester,
              _parse(place.value(_group(tag))),
              scrollable: scrollable,
            );
            expect(_line(tester, 'First').top, moreOrLessEquals(aligned));
          });
        }
      }
    });

    testWidgets('an empty <h2> ${place.key} keeps its rule', (
      WidgetTester tester,
    ) async {
      // Mutation: mark every HTML heading, not only one that blocks follow
      // (red: no rule).
      for (final String empty in <String>['<h2></h2>', '<h2>\n\n</h2>']) {
        await _pump(tester, _parse(place.value('$empty\n\nBody')));
        final List<double> rules = await _rules(tester);
        expect(rules, hasLength(1), reason: '$empty, rules at $rules');
        expect(
          rules.single,
          lessThan(_line(tester, 'Body').top),
          reason: empty,
        );
      }
    });

    // Mutation: mark every HTML heading, not only one that blocks follow (red:
    // "Body" stands higher).
    testWidgets('an empty <h3> ${place.key} keeps its space', (
      WidgetTester tester,
    ) async {
      double space() => _line(tester, 'Body').top - _line(tester, 'Top').bottom;
      await _pump(tester, _parse(place.value('Top\n\nBody')));
      final double without = space();
      for (final String empty in <String>['<h3></h3>', '<h3>\n\n</h3>']) {
        await _pump(tester, _parse(place.value('Top\n\n$empty\n\nBody')));
        expect(
          space() - without,
          moreOrLessEquals(_emptyHeadingSpace[place.key]!, epsilon: 0.01),
          reason: empty,
        );
      }
    });

    testWidgets('an <h3> round two paragraphs ${place.key} draws no rule', (
      WidgetTester tester,
    ) async {
      await _pump(tester, _parse(place.value(_group('h3'))));
      expect(await _rules(tester), isEmpty);
    });
  }

  // Mutations: draw the rule of a heading that leads a group in
  // `_buildHeading` (red: two rules), or space such a heading as any other in
  // `topLevelBlockBottomSpacing` (red: the block of a heading
  // with no text of its own stands lower than in an `<h1>` on one line).
  testWidgets('a Markdown heading that holds an HTML block at the top level '
      'draws one rule, below the block', (WidgetTester tester) async {
    await _pump(tester, _parse('Before\n\n# Lead <div>First</div>\n'));
    await _expectOneRuleBelow(tester, 'First');

    await _pump(tester, _parse('Before\n\n<h1><div>First</div></h1>\n'));
    final double inOneBlock = _line(tester, 'First').top;
    await _pump(tester, _parse('Before\n\n# <div>First</div>\n'));
    await _expectOneRuleBelow(tester, 'First');
    expect(_line(tester, 'First').top, moreOrLessEquals(inOneBlock));
  });

  // Mutation: count the opening tag's block as the item's first line in
  // `_ColumnFacts._drawsNoLineBeforeHeadingAt` (red: the bullet stands above
  // the heading's first line).
  for (final String tag in _tags) {
    for (final String before in <String>['', '<p></p>\n\n']) {
      testWidgets('the bullet of an item that holds an <$tag> stands where the '
          'aligned form puts it'
          '${before.isEmpty ? '' : ', after an empty paragraph'}', (
        WidgetTester tester,
      ) async {
        double bullet() =>
            tester.getTopLeft(find.byType(MarkdownListBullet)).dy;
        await _pump(
          tester,
          _parse(_item(before + _group(tag, attributes: ' align="left"'))),
        );
        final double aligned = bullet();
        await _pump(tester, _parse(_item(before + _group(tag))));
        expect(bullet(), moreOrLessEquals(aligned));
      });
    }
  }

  // Mutation: read a heading with no text as one that leads no group (red:
  // the opening tag's block keeps the rule it drew alone).
  for (final String member in <String>['First', '![](a.png)\n\nFirst']) {
    testWidgets('a streamed <h2> hands its rule to the last paragraph as '
        '"${member.split('\n').first}" arrives, before its end tag', (
      WidgetTester tester,
    ) async {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: _github);
      addTearDown(controller.dispose);
      controller.append('Before\n\n<h2>\n\n');
      await tester.pumpWidget(
        _host(
          MarkdownView.streaming(
            controller: controller,
            theme: _theme,
            selectable: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(await _rules(tester), hasLength(1), reason: 'the tag alone');

      Future<void> append(String text) async {
        controller.append(text);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await append(member);
      await _expectOneRuleBelow(tester, 'First');
      await append('\n\nSec');
      await _expectOneRuleBelow(tester, 'Sec');
      await append('ond\n\n</h2>\n\nAfter\n');
      await _expectOneRuleBelow(tester, 'Second');

      final double streamed = _line(tester, 'First').top;
      await _pump(tester, controller.document);
      expect(_line(tester, 'First').top, moreOrLessEquals(streamed));
    });
  }

  // Mutation: limit `endsInHeadingOpening` to the levels that draw a rule (red).
  testWidgets('a streamed <h3> stands where the aligned form does before its '
      'end tag', (WidgetTester tester) async {
    await _pump(
      tester,
      _parse('Before\n\n<h3 align="left">\n\nFirst\n\nSec\n\n</h3>\n'),
    );
    final double aligned = _line(tester, 'First').top;

    final StreamingMarkdownController controller = StreamingMarkdownController(
      options: _github,
    );
    addTearDown(controller.dispose);
    controller.append('Before\n\n<h3>\n\n');
    await tester.pumpWidget(
      _host(
        MarkdownView.streaming(
          controller: controller,
          theme: _theme,
          selectable: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final String text in <String>['First', '\n\nSec']) {
      controller.append(text);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_line(tester, 'First').top, moreOrLessEquals(aligned));
    }
  });

  // Mutation: draw the rule of the level the last block's text has, not of the
  // one the block ends (red: the `<h2>` round an `<h3>`).
  for (final String source in <String>[
    '<h3><b><h2>\n\nLead\n\nFirst\n\n</h2></b></h3>',
    '<h3><b><h2>Lead<p>First</p></h2></b></h3>',
    '<h2>Lead<b><h3><p>First</p></h3></b></h2>',
    '<h1>Lead<b><h2><p>First</p></h2></b></h1>',
  ]) {
    testWidgets('${source.replaceAll('\n', r'\n')} draws one rule, below the '
        'last block', (WidgetTester tester) async {
      await _pump(tester, _parse(source));
      await _expectOneRuleBelow(tester, 'First');
    });
  }

  // Mutation: ask in `_drawsNoLineBeforeHeadingAt` only whether the block ends
  // in the opening of a heading, not whether that is all it draws (red: the
  // bullet stands beside "First").
  testWidgets('the bullet of an item stands beside the paragraph written '
      'before the opening tag of a heading', (WidgetTester tester) async {
    double bullet() => tester.getTopLeft(find.byType(MarkdownListBullet)).dy;
    await _pump(tester, _parse('- <p>x</p>'));
    final double alone = bullet();
    await _pump(tester, _parse(_item('<p>x</p>${_group('h2')}')));
    expect(_line(tester, 'First').top, greaterThan(_line(tester, 'x').bottom));
    expect(bullet(), moreOrLessEquals(alone));
  });

  // Mutation: leave out `inlinesDrawLine` in `isLinelessLeadHeadingAt` (red:
  // the space above a heading stands between "Lead" and "First").
  testWidgets('a heading with text of its own has the same gap below it in one '
      'HTML block and before a Markdown paragraph', (
    WidgetTester tester,
  ) async {
    double gap() => _line(tester, 'First').top - _line(tester, 'Lead').bottom;
    await _pump(tester, _parse(_plain('<h2>Lead\n\nFirst\n\n</h2>')));
    final double apart = gap();
    await _pump(tester, _parse(_plain('<h2>Lead<p>First</p></h2>')));
    expect(gap(), moreOrLessEquals(apart));
  });

  // Mutation: give the opening of a heading the gap of any heading when the
  // next block does not record the heading's level (red: a list or quote that
  // holds nothing records none).
  for (final String first in <String>['-', '>']) {
    testWidgets('a heading that starts with an empty "$first" takes the space '
        'of the aligned form', (WidgetTester tester) async {
      String source(String attributes) =>
          _quoted('<h3$attributes>\n\n$first\n\nFirst\n\n</h3>');
      await _pump(tester, _parse(source(' align="left"')));
      final double aligned = _line(tester, 'First').top;
      await _pump(tester, _parse(source('')));
      expect(_line(tester, 'First').top, moreOrLessEquals(aligned));
    });
  }

  // Mutation: let a heading lead a group in which no later block draws (red:
  // "After" stands one gap higher and the rule is gone).
  testWidgets('a heading round nothing but an empty paragraph is an empty '
      'heading', (WidgetTester tester) async {
    await _pump(tester, _parse(_plain('<h2></h2>')));
    final double after = _line(tester, 'After').top;
    final List<double> rules = await _rules(tester);
    expect(rules, hasLength(1));
    await _pump(tester, _parse(_plain('<h2>\n\n<p></p>\n\n</h2>')));
    expect(_line(tester, 'After').top, moreOrLessEquals(after));
    expect(await _rules(tester), rules);
  });

  // Mutation: leave out the next visible block in `isLinelessLeadHeadingAt`
  // (red: the space above the heading is lost).
  testWidgets('a heading opened after a paragraph of the same HTML block keeps '
      'the space above it', (WidgetTester tester) async {
    await _pump(
      tester,
      _parse('<p>x</p>${_group('h2', attributes: ' align="left"')}'),
    );
    final double aligned = _line(tester, 'First').top;
    await _pump(tester, _parse('<p>x</p>${_group('h2')}'));
    expect(_line(tester, 'First').top, moreOrLessEquals(aligned));
  });

  // Mutation: end a heading's group on its last block though that draws
  // nothing (red: the rule stands one gap lower).
  for (final (String empty, String without) in <(String, String)>[
    ('<h2>\n\nFirst\n\n<p></p>\n\n</h2>', '<h2>\n\nFirst\n\n</h2>'),
    ('<h2>First\n\n<a id="x"></a>\n\n</h2>', '<h2>First</h2>'),
    ('# First <div></div>', '# First'),
  ]) {
    testWidgets('${empty.replaceAll('\n', r'\n')} draws its rule where the '
        'heading without the empty blocks does', (WidgetTester tester) async {
      await _pump(tester, _parse(_plain(without)));
      final List<double> expected = await _rules(tester);
      expect(expected, hasLength(1));
      await _pump(tester, _parse(_plain(empty)));
      expect(await _rules(tester), expected);
    });
  }

  // Mutation: leave the inherited context out of the copy a budget's cut makes
  // of the last block, `_freshFoldCopy` in the converter (red: no rule).
  testWidgets('a heading that a budget cuts inside a quote draws one rule', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      const MarkdownEngine().parse(
        '<h2>\n\nFirst\n\n> <p>a</p><p>b</p><p>c</p>\n\n</h2>',
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlBlocks: 3),
        ),
      ),
    );
    expect(await _rules(tester), hasLength(1));
  });

  // Mutation: keep the mark of a heading that leads a group in an `Expando`,
  // which belongs to the isolate that wrote it (red: a rule above "First").
  testWidgets('a document parsed in the background draws one rule', (
    WidgetTester tester,
  ) async {
    final MarkdownDocumentReader reader = MarkdownDocumentReader();
    addTearDown(reader.dispose);
    final String source =
        '${_group('h2')}\n\n<!-- ${'filler ' * 700}-->\n\nLast.\n';
    await tester.runAsync(() => reader.update(source, options: _github));
    expect(reader.backgroundParseCount, 1);
    await _pump(tester, reader.document);
    await _expectOneRuleBelow(tester, 'Second');
  });
}
