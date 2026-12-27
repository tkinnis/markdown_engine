// What an HTML element gives the blocks it holds reaches the paragraph that
// ends a footnote definition, which the definition's back-links follow in its
// text run, as it reaches any other paragraph.
//
// Each test names the mutation of `block_renderer.dart` that fails it.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ParagraphNode, SourceSpan, TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, markdownTextLayoutOf;

const MarkdownOptions _github = MarkdownOptions.github();
const String _address = 'https://example.com/wrapped';
const String _arrow = '↩';

/// A document that cites, [references] times, the one note that holds [body].
String _note(String body, {int references = 1}) =>
    'Cited${'[^n]' * references}.\n\n[^n]:\n'
    '${body.split('\n').map((String line) => line.isEmpty ? line : '    $line').join('\n')}\n';

Widget _host(MarkdownDocument document, {List<String>? taps}) => MaterialApp(
  home: Scaffold(
    body: MarkdownView.document(
      document: document,
      selectable: false,
      delegates: MarkdownBuilderDelegates(
        onTapLink: taps == null
            ? null
            : (String destination, String? _) => taps.add(destination),
      ),
    ),
  ),
);

Future<void> _pump(
  WidgetTester tester,
  String source, {
  List<String>? taps,
}) async {
  await tester.pumpWidget(
    KeyedSubtree(
      key: UniqueKey(),
      child: _host(
        const MarkdownEngine().parse(source, options: _github),
        taps: taps,
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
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

/// Where [text] is drawn, the box of the paragraph it is drawn in, and the
/// style of its run.
({Rect at, Rect paragraph, TextStyle style}) _drawn(
  WidgetTester tester,
  String text,
) {
  for (final (RenderBox paragraph, InlineSpan drawn) in _paragraphs(tester)) {
    final int start = drawn.toPlainText().indexOf(text);
    if (start < 0) {
      continue;
    }
    TextStyle? style;
    int offset = 0;
    void walk(InlineSpan span, TextStyle inherited) {
      if (span is! TextSpan) {
        offset++;
        return;
      }
      final TextStyle own = inherited.merge(span.style);
      final int length = span.text?.length ?? 0;
      if (start >= offset && start < offset + length) {
        style = own;
      }
      offset += length;
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        walk(child, own);
      }
    }

    walk(drawn, const TextStyle());
    final Offset origin = paragraph.localToGlobal(Offset.zero);
    return (
      at: markdownTextLayoutOf(paragraph)!
          .boxesForRange(start, start + text.length)
          .first
          .toRect()
          .shift(origin),
      paragraph: origin & paragraph.size,
      style: style!,
    );
  }
  fail('"$text" is not drawn');
}

/// The space between the paragraph of [above] and the one of [below].
double _gap(WidgetTester tester, String above, String below) =>
    _drawn(tester, below).paragraph.top -
    _drawn(tester, above).paragraph.bottom;

/// Expects the note's one back-link after [text], followed by a tap on it and
/// by the action a screen reader takes.
Future<void> _expectBackLink(
  WidgetTester tester,
  List<String> taps,
  String text,
) async {
  final Rect arrow = _drawn(tester, _arrow).at;
  final Rect before = _drawn(tester, text).at;
  expect(
    arrow.left >= before.right || arrow.top >= before.bottom,
    isTrue,
    reason: 'the arrow at $arrow is after the text at $before',
  );
  taps.clear();
  await tester.tapAt(arrow.center);
  await tester.pumpAndSettle();
  expect(taps, <String>['#fnref-n'], reason: 'a tap on the arrow');

  final FinderBase<SemanticsNode> read = find.semantics.byLabel(
    'Back to footnote reference 1',
  );
  expect(read, findsOne);
  expect(read.evaluate().single, isSemantics(isLink: true, hasTapAction: true));
  taps.clear();
  tester.semantics.tap(read);
  await tester.pumpAndSettle();
  expect(taps, <String>['#fnref-n'], reason: 'a tap of the screen reader');
}

void main() {
  /// Runs [body] for a note whose element holds two paragraphs, of which
  /// `Text` is the last, and for one whose element holds `Text` alone.
  void testLastAndOnly(
    String element,
    String open,
    String close,
    Future<void> Function(WidgetTester tester, List<String> taps, bool only)
    body,
  ) {
    for (final bool only in <bool>[false, true]) {
      testWidgets(
        '$element round ${only ? 'the only paragraph' : 'the last paragraph'} '
        'of a note reaches it',
        (WidgetTester tester) async {
          final SemanticsHandle semantics = tester.ensureSemantics();
          final List<String> taps = <String>[];
          await _pump(
            tester,
            _note('$open\n\n${only ? '' : 'First\n\n'}Text\n\n$close'),
            taps: taps,
          );
          await body(tester, taps, only);
          await _expectBackLink(tester, taps, 'Text');
          semantics.dispose();
        },
      );
    }
  }

  // Mutation: build the paragraph with the context of the column in place of
  // the one its inherited context resolves to (`renderContext` for
  // `childRenderContext` in the `ParagraphNode` case).
  testLastAndOnly('a heading', '<h1>', '</h1>', (
    WidgetTester tester,
    List<String> _,
    bool only,
  ) async {
    final TextStyle text = _drawn(tester, 'Text').style;
    final TextStyle cited = _drawn(tester, 'Cited').style;
    expect(text.fontSize, greaterThan(cited.fontSize! * 1.5));
    expect(text.fontWeight!.value, greaterThanOrEqualTo(FontWeight.w600.value));
    if (!only) {
      final TextStyle first = _drawn(tester, 'First').style;
      expect(text.fontSize, first.fontSize);
    }
  });

  // The back-links follow an aligned element on a line of their own, so its
  // last paragraph is one like the others.
  //
  // Mutation: build the element as a plain column (`_buildBlockColumn` with
  // `childRenderContext` for `_buildAlignedBlock`).
  testLastAndOnly('an aligned element', '<div align="center">', '</div>', (
    WidgetTester tester,
    List<String> _,
    bool only,
  ) async {
    for (final String text in <String>[if (!only) 'First', 'Text']) {
      final ({Rect at, Rect paragraph, TextStyle style}) drawn = _drawn(
        tester,
        text,
      );
      expect(drawn.at.left, greaterThan(200.0));
      expect(
        drawn.at.center.dx,
        moreOrLessEquals(drawn.paragraph.center.dx, epsilon: 1.0),
      );
    }
  });

  // Mutation: leave the link out of what wraps a paragraph that back-links
  // follow (red: the only paragraph), or leave the last block out of the
  // blocks `_blockLinkRuns` reads (red: the last one, whose element is two
  // links).
  testLastAndOnly('a link', '<a href="$_address">', '</a>', (
    WidgetTester tester,
    List<String> taps,
    bool only,
  ) async {
    final Rect paragraph = _drawn(tester, 'Text').paragraph;
    final List<Offset> beside = <Offset>[
      paragraph.centerRight - const Offset(8.0, 0.0),
      // The space between the two paragraphs is the link's too.
      if (!only) paragraph.topCenter - const Offset(0.0, 3.0),
    ];
    for (final Offset at in beside) {
      taps.clear();
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(taps, <String>[_address], reason: 'a tap at $at');
    }
  });

  // Mutation: draw the paragraph's text with none of its nodes' own styles
  // (its `StrongNode`s replaced by their children).
  testLastAndOnly('a bold element', '<b>', '</b>', (
    WidgetTester tester,
    List<String> _,
    bool only,
  ) async {
    for (final String text in <String>[if (!only) 'First', 'Text']) {
      expect(
        _drawn(tester, text).style.fontWeight!.value,
        greaterThanOrEqualTo(FontWeight.w600.value),
      );
    }
  });

  // Mutation: draw no heading rule for a paragraph that back-links follow
  // (`emitHeadingRule: trailingBackLinks == null`).
  testWidgets('the paragraphs of a heading in a note are spaced as two '
      'paragraphs, with the heading rule below the last', (
    WidgetTester tester,
  ) async {
    await _pump(tester, _note('First\n\nText'));
    final double plain = _gap(tester, 'First', 'Text');
    expect(plain, greaterThan(0.0));
    await _pump(
      tester,
      _note('<h1>\n\nLead\n\nFirst\n\nText\n\n</h1>\n\nAfter'),
    );
    final double inOrdinary = _gap(tester, 'First', 'Text');
    await _pump(tester, _note('<h1>\n\nFirst\n\nText\n\n</h1>'));
    expect(_gap(tester, 'First', 'Text'), inOrdinary);
    expect(inOrdinary, plain);

    final double ruleTop = tester
        .getTopLeft(
          find
              .byWidgetPredicate(
                (Widget widget) =>
                    widget is ColoredBox || widget is DecoratedBox,
              )
              .last,
        )
        .dy;
    expect(ruleTop, greaterThan(_drawn(tester, 'Text').paragraph.bottom));
  });

  // Mutation: read the last block of the column as any other
  // (`lastDraws: false`), so a paragraph with no text of its own takes no
  // space above the line its back-links draw.
  testWidgets('back-links after a paragraph with no text stand below the '
      'paragraph before it as text does', (WidgetTester tester) async {
    await _pump(tester, _note('First\n\nText'));
    final double plain = _gap(tester, 'First', 'Text');
    await _pump(tester, _note('First\n\n[](https://example.com)'));
    expect(_gap(tester, 'First', _arrow), plain);
  });

  // Mutation: leave the back-links out of the facts the reused paragraph is
  // compared by (`backLinks?.drawnFacts`).
  testWidgets('a note whose blocks stay the same draws a back-link for each '
      'reference it gains', (WidgetTester tester) async {
    const List<MarkdownBlockNode> blocks = <MarkdownBlockNode>[
      ParagraphNode(
        blockId: 'first',
        children: <MarkdownInlineNode>[TextNode('First')],
        span: SourceSpan(
          startLine: 1,
          endLine: 1,
          startOffset: 10,
          endOffset: 15,
        ),
      ),
      ParagraphNode(
        blockId: 'text',
        children: <MarkdownInlineNode>[TextNode('Text')],
        span: SourceSpan(
          startLine: 3,
          endLine: 3,
          startOffset: 17,
          endOffset: 21,
        ),
      ),
    ];
    for (int references = 1; references <= 4; references++) {
      await tester.pumpWidget(
        _host(
          MarkdownDocument(
            source: _note('First\n\nText', references: references),
            options: _github,
            blocks: <MarkdownBlockNode>[
              FootnoteSectionNode(
                blockId: 'notes',
                definitions: <FootnoteDefinitionNode>[
                  FootnoteDefinitionNode(
                    blockId: 'note',
                    label: 'n',
                    index: 1,
                    referenceCount: references,
                    children: blocks,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      expect(
        <int>[
          for (final (_, InlineSpan text) in _paragraphs(tester))
            _arrow.allMatches(text.toPlainText()).length,
        ].reduce((int a, int b) => a + b),
        references,
      );
    }
  });
}
