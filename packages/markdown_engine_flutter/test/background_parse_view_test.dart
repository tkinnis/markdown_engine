// A document `MarkdownDocumentReader` parses in a background isolate reads
// and draws as the same source parsed here: what an HTML element gives the
// blocks it holds goes with the document from one isolate to another.
//
// Mutation: keep the inherited context of a block in an `Expando`, which
// belongs to the isolate that wrote it (red: every case).
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/src/ast.dart'
    show HtmlInheritedContext, childBlockListsOf, htmlInheritedContextOf;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf;

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
const String _address = 'https://example.com/wrapped';

/// Each document's element holds the paragraphs `First` and `Second`.
const Map<String, String> _cases = <String, String>{
  'a link round two paragraphs':
      '<a href="$_address">\n\nFirst\n\nSecond\n\n</a>\n',
  'a heading round two paragraphs': '<h1>\n\nFirst\n\nSecond\n\n</h1>\n',
  'a link of paragraphs on one line':
      '<div><a href="$_address"><p>First</p><p>Second</p></a></div>\n',
  'bold round two paragraphs': '<b>\n\nFirst\n\nSecond\n\n</b>\n',
  'a link in a quote':
      '> <a href="$_address">\n>\n> First\n>\n> Second\n>\n> </a>\n',
  'a heading in a quote': '> <h1>\n>\n> First\n>\n> Second\n>\n> </h1>\n',
  'bold in a quote': '> <b>\n>\n> First\n>\n> Second\n>\n> </b>\n',
  'a link in a list item':
      '- <a href="$_address">\n\n  First\n\n  Second\n\n  </a>\n',
  'a heading in a list item': '- <h1>\n\n  First\n\n  Second\n\n  </h1>\n',
  'bold in a list item': '- <b>\n\n  First\n\n  Second\n\n  </b>\n',
  'a link in a footnote':
      'Cited[^n].\n\n[^n]:\n    <a href="$_address">\n\n    First\n\n'
      '    Second\n\n    </a>\n',
  'a heading in a footnote':
      'Cited[^n].\n\n[^n]:\n    <h1>\n\n    First\n\n    Second\n\n    </h1>\n',
  'bold in a footnote':
      'Cited[^n].\n\n[^n]:\n    <b>\n\n    First\n\n    Second\n\n    </b>\n',
};

/// [source] made long enough for a background parse by an HTML comment,
/// which draws nothing, so that every block of it is on screen.
String _long(String source) =>
    '$source\n<!-- ${'filler ' * 700}-->\n\nLast paragraph.\n';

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
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView.document(
          key: UniqueKey(),
          document: document,
          selectable: false,
          delegates: MarkdownBuilderDelegates(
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

  /// What the wrapper named in [name] gives `First` and `Second`.
  Future<void> expectWrapped(
    WidgetTester tester,
    MarkdownDocument document,
    String name,
  ) async {
    final List<String> taps = <String>[];
    await _pump(tester, document, onTap: taps.add);
    final (_, TextStyle plain) = _drawing(tester, 'Last paragraph.');
    for (final String text in <String>[
      'First',
      // The paragraph that ends a footnote is drawn with the footnote's
      // back links, as body text under a heading too.
      if (name != 'a heading in a footnote') 'Second',
    ]) {
      final (RenderBox box, TextStyle style) = _drawing(tester, text);
      if (name.contains('link')) {
        taps.clear();
        await tester.tapAt(box.localToGlobal(Offset(4.0, box.size.height / 2)));
        await tester.pumpAndSettle();
        expect(taps, <String>[_address], reason: text);
        expect(style.color, isNot(plain.color), reason: text);
      } else {
        expect(
          style.fontWeight!.value,
          greaterThanOrEqualTo(FontWeight.w600.value),
          reason: text,
        );
        if (name.contains('heading')) {
          expect(style.fontSize, greaterThan(plain.fontSize!), reason: text);
        }
      }
    }
  }

  for (final MapEntry<String, String> entry in _cases.entries) {
    testWidgets('${entry.key} draws after a background parse as after one '
        'here', (WidgetTester tester) async {
      final String source = _long(entry.value);
      final MarkdownDocumentReader reader = await _read(tester, source);
      final MarkdownDocument here = _engine.parse(source, options: _github);
      await expectSame(tester, reader.document, here);
      await expectWrapped(tester, reader.document, entry.key);
    });

    testWidgets('${entry.key} keeps its style through an edit of a document '
        'read in the background', (WidgetTester tester) async {
      final String source = _long(entry.value);
      final MarkdownDocumentReader reader = await _read(tester, source);
      const String added = 'Added.\n\n';
      final String edited = '$added$source';
      await tester.runAsync(
        () => reader.update(
          edited,
          options: _github,
          edit: const MarkdownTextEdit.lengths(
            startOffset: 0,
            deletedLength: 0,
            insertedLength: added.length,
          ),
        ),
      );
      final MarkdownDocument here = _engine.parse(edited, options: _github);
      await expectSame(tester, reader.document, here);
      await expectWrapped(tester, reader.document, entry.key);

      // An edit inside the element.
      final int at = edited.indexOf('Second');
      final String inside = edited.replaceRange(at, at, 'New ');
      await tester.runAsync(
        () => reader.update(
          inside,
          options: _github,
          edit: MarkdownTextEdit.lengths(
            startOffset: at,
            deletedLength: 0,
            insertedLength: 4,
          ),
        ),
      );
      await expectSame(
        tester,
        reader.document,
        _engine.parse(inside, options: _github),
      );
    });
  }

  testWidgets('a document read in the background and sent on to another '
      'isolate draws as one parsed here', (WidgetTester tester) async {
    final String source = _long(_cases.values.take(4).join('\n'));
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
