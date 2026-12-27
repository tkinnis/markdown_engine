// A document `MarkdownDocumentReader` parses in a background isolate reads
// and draws as the same source parsed here: what an HTML element gives the
// blocks it holds goes with the document from one isolate to another.
//
// Mutation: keep the inherited context of a block in an `Expando`, which
// belongs to the isolate that wrote it (red: every test below). Lose only the
// wrappers with a destination (red: every link and the document sent on), or
// only the `<b>` ones (red: every bold case and the document sent on).
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/src/ast.dart'
    show HtmlInheritedContext, childBlockListsOf, htmlInheritedContextOf;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf;
import 'package:tex_math_flutter/tex_math_flutter.dart' show TexMath;

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
const String _address = 'https://example.com/wrapped';

/// Paragraphs, and the blocks an element gives what it does through their
/// inherited context alone: a paragraph's and a table cell's text holds the
/// link or the bold itself, a code block's and a formula's holds nothing.
const String _blocks =
    'First\n\n```\ncode\n```\n\n$_dollars\nx^2\n$_dollars\n\n'
    '| A | B |\n| - | - |\n| cell | d |\n\nSecond';
const String _dollars = r'$$';
const String _twoParagraphs = 'First\n\nSecond';

String _link(String body) => '<a href="$_address">\n\n$body\n\n</a>';
String _bold(String body) => '<b>\n\n$body\n\n</b>';
String _heading(String body) => '<h1>\n\n$body\n\n</h1>';

/// [text] with [first] before its first line and [rest] before the others.
String _in(String first, String rest, String text) =>
    first +
    text
        .split('\n')
        .join('\n$rest')
        .replaceAll(RegExp(r'[ ]+$', multiLine: true), '');

String _quoted(String text) => _in('> ', '> ', text);
String _item(String text) => _in('- ', '  ', text);
String _footnote(String text) =>
    'Cited[^n].\n\n[^n]:\n${_in('    ', '    ', text)}';

/// The element round its blocks at the top level and in each container.
final Map<String, String> _cases = <String, String>{
  'a link': _link(_blocks),
  'a heading': _heading(_twoParagraphs),
  'bold': _bold(_blocks),
  'a link of paragraphs on one line':
      '<div><a href="$_address"><p>First</p><p>Second</p></a></div>',
  'a link in a quote': _quoted(_link(_blocks)),
  'a heading in a quote': _quoted(_heading(_twoParagraphs)),
  'bold in a quote': _quoted(_bold(_blocks)),
  'a link in a list item': _item(_link(_blocks)),
  'a heading in a list item': _item(_heading(_twoParagraphs)),
  'bold in a list item': _item(_bold(_blocks)),
  'a link in a footnote': _footnote(_link(_blocks)),
  'a heading in a footnote': _footnote(_heading(_twoParagraphs)),
  'bold in a footnote': _footnote(_bold(_blocks)),
};

String _long(String source) =>
    '$source\n\n<!-- ${'filler ' * 700}-->\n\nLast paragraph.\n\n';

/// The inherited context of every block of [document], in reading order.
List<HtmlInheritedContext?> _contexts(MarkdownDocument document) {
  final List<HtmlInheritedContext?> out = <HtmlInheritedContext?>[];
  void walk(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      out.add(htmlInheritedContextOf(block));
      childBlockListsOf(block).forEach(walk);
    }
  }

  walk(document.blocks);
  return out;
}

Future<void> _pump(
  WidgetTester tester,
  MarkdownDocument document, {
  void Function(String destination)? onTap,
  MarkdownMathBlockBuilder? mathBlockBuilder,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView.document(
          key: UniqueKey(),
          document: document,
          selectable: false,
          delegates: MarkdownBuilderDelegates(
            mathBlockBuilder: mathBlockBuilder,
            onTapLink: (String destination, String? _) =>
                onTap?.call(destination),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Every paragraph drawn: its render box and the text it paints.
List<(RenderBox, InlineSpan)> _paragraphs(WidgetTester tester) =>
    <(RenderBox, InlineSpan)>[
      for (final Element element in tester.allElements)
        if (element.widget
            case RichText(:final InlineSpan text) ||
                MarkdownParagraphLeaf(:final InlineSpan text))
          (element.renderObject! as RenderBox, text),
    ];

/// Calls [visit] for each run of [span] with its text and whole style.
void _eachRun(
  InlineSpan span,
  void Function(String text, TextStyle style) visit,
) {
  void walk(InlineSpan span, TextStyle inherited) {
    if (span is TextSpan) {
      final TextStyle style = inherited.merge(span.style);
      if (span.text != null) {
        visit(span.text!, style);
      }
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        walk(child, style);
      }
    }
  }

  walk(span, const TextStyle());
}

/// Every text drawn, with its place and the style of each run.
List<String> _drawn(WidgetTester tester) {
  final List<String> out = <String>[];
  for (final (RenderBox box, InlineSpan span) in _paragraphs(tester)) {
    final StringBuffer line = StringBuffer(
      '${box.localToGlobal(Offset.zero)} ${box.size}',
    );
    _eachRun(span, (String text, TextStyle style) {
      line.write(
        ' "$text" ${style.fontSize} ${style.fontWeight} ${style.fontStyle} '
        '${style.color} ${style.decoration}',
      );
    });
    out.add('$line');
  }
  return out;
}

/// The paragraph that draws [text], and the style of its run.
(RenderBox, TextStyle) _drawing(WidgetTester tester, String text) {
  for (final (RenderBox box, InlineSpan span) in _paragraphs(tester)) {
    TextStyle? found;
    _eachRun(span, (String run, TextStyle style) {
      if (run == text) {
        found ??= style;
      }
    });
    if (found != null) {
      return (box, found!);
    }
  }
  fail('"$text" is not drawn');
}

Future<MarkdownDocumentReader> _read(WidgetTester tester, String source) async {
  final MarkdownDocumentReader reader = MarkdownDocumentReader();
  addTearDown(reader.dispose);
  expect(
    source.length,
    greaterThan(MarkdownDocumentReader.defaultSyncThreshold),
  );
  await tester.runAsync(() => reader.update(source, options: _github));
  expect(reader.backgroundParseCount, 1);
  return reader;
}

void main() {
  Future<void> expectSame(
    WidgetTester tester,
    MarkdownDocument read,
    MarkdownDocument here,
  ) async {
    expect(read.toHtml(), here.toHtml());
    expect(_contexts(read), _contexts(here));
    await _pump(tester, here);
    final List<String> drawnHere = _drawn(tester);
    expect(drawnHere, isNotEmpty);
    await _pump(tester, read);
    expect(_drawn(tester), drawnHere);
  }

  Future<void> expectTapFollows(
    WidgetTester tester,
    List<String> taps,
    Offset at,
    String what,
  ) async {
    taps.clear();
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(taps, <String>[_address], reason: 'a tap on $what');
  }

  /// What the wrapper named in [name] gives the blocks it holds.
  Future<void> expectWrapped(
    WidgetTester tester,
    MarkdownDocument document,
    String name,
  ) async {
    final List<String> taps = <String>[];
    await _pump(tester, document, onTap: taps.add);
    final (_, TextStyle plain) = _drawing(tester, 'Last paragraph.');
    final bool hasBlocks = _cases[name]!.contains(_dollars);
    void expectBold(String text) {
      expect(
        _drawing(tester, text).$2.fontWeight?.value ?? 400,
        greaterThanOrEqualTo(FontWeight.w600.value),
        reason: text,
      );
    }

    for (final String text in <String>[
      'First',
      // The paragraph that ends a footnote is drawn with the footnote's
      // back links, as body text under a heading too.
      if (name != 'a heading in a footnote') 'Second',
    ]) {
      final (RenderBox box, TextStyle style) = _drawing(tester, text);
      if (name.contains('link')) {
        await expectTapFollows(
          tester,
          taps,
          box.localToGlobal(Offset(4.0, box.size.height / 2)),
          text,
        );
        expect(style.color, isNot(plain.color), reason: text);
      } else {
        expectBold(text);
        if (name.contains('heading')) {
          expect(style.fontSize, greaterThan(plain.fontSize!), reason: text);
        }
      }
    }
    if (hasBlocks && name.contains('link')) {
      final (RenderBox code, _) = _drawing(tester, 'code');
      await expectTapFollows(
        tester,
        taps,
        code.localToGlobal(Offset(4.0, code.size.height / 2)),
        'the code block',
      );
      await expectTapFollows(
        tester,
        taps,
        tester.getCenter(find.byType(TexMath)),
        'the formula',
      );
      // Beside the cell's text, which is a link of its own.
      final (RenderBox cell, _) = _drawing(tester, 'cell');
      await expectTapFollows(
        tester,
        taps,
        cell.localToGlobal(Offset(-6.0, cell.size.height / 2)),
        'the table',
      );
    }
    if (hasBlocks && name.contains('bold')) {
      expectBold('code');
      expectBold('cell');
      // The built-in formula has one weight; a host's takes the element's.
      await _pump(
        tester,
        document,
        mathBlockBuilder: (BuildContext _, MathBlockNode node) =>
            Text('host ${node.latex.trim()}'),
      );
      expectBold('host x^2');
    }
  }

  for (final MapEntry<String, String> entry in _cases.entries) {
    final String name = entry.key;
    testWidgets('$name round blocks draws after a background parse as after '
        'one here', (WidgetTester tester) async {
      final String source = _long(entry.value);
      final MarkdownDocumentReader reader = await _read(tester, source);
      final MarkdownDocument here = _engine.parse(source, options: _github);
      await expectSame(tester, reader.document, here);
      await expectWrapped(tester, reader.document, name);
    });

    // Mutation: read a block's inherited context from the node alone, not
    // from the one that is its `contentIdentity` (red: the edit above the
    // element).
    testWidgets('$name round blocks draws as after a parse here once a '
        'document read in the background is edited', (
      WidgetTester tester,
    ) async {
      String text = _long(entry.value);
      final MarkdownDocumentReader reader = await _read(tester, text);
      await expectSame(
        tester,
        reader.document,
        _engine.parse(text, options: _github),
      );

      Future<void> insert(int at, String added) async {
        text = text.replaceRange(at, at, added);
        await tester.runAsync(
          () => reader.update(
            text,
            options: _github,
            edit: MarkdownTextEdit.lengths(
              startOffset: at,
              deletedLength: 0,
              insertedLength: added.length,
            ),
          ),
        );
        await expectSame(
          tester,
          reader.document,
          _engine.parse(text, options: _github),
        );
      }

      // Below the element and above it: its blocks are the ones the other
      // isolate parsed, in place and then moved.
      Object identityOf(int index) =>
          reader.document.blocks[index].contentIdentity;
      final Object read = identityOf(0);
      await insert(text.length, 'End.\n');
      expect(identityOf(0), same(read));
      await insert(0, 'Added.\n\n');
      if (!name.contains('heading')) {
        // An edit above a heading gives its slug again, in a new block.
        expect(identityOf(1), same(read));
      }
      await expectWrapped(tester, reader.document, name);
      // Inside the element.
      await insert(text.indexOf('Second'), 'New ');
    });
  }

  testWidgets('a document read in the background and sent on to another '
      'isolate draws as one parsed here', (WidgetTester tester) async {
    final String source = _long(_cases.values.take(4).join('\n\n'));
    final MarkdownDocumentReader reader = await _read(tester, source);
    final MarkdownDocument read = reader.document;
    final (String html, MarkdownDocument back) = (await tester.runAsync(
      () => _sendOn(read),
    ))!;
    final MarkdownDocument here = _engine.parse(source, options: _github);
    expect(html, here.toHtml());
    await expectSame(tester, back, here);
  });
}

/// [document] as another isolate exports it, and as it comes back.
Future<(String, MarkdownDocument)> _sendOn(MarkdownDocument document) =>
    Isolate.run(() => (document.toHtml(), document));
