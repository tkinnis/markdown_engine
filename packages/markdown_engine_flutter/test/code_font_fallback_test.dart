import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

/// Flattens [span] into its text leaves, each carrying the style it inherits
/// from its ancestors merged with its own.
List<TextSpan> _leafTextSpans(InlineSpan? span) {
  final List<TextSpan> leaves = <TextSpan>[];
  void walk(InlineSpan? node, TextStyle? inherited) {
    if (node is! TextSpan) {
      return;
    }
    final TextStyle? merged = inherited == null
        ? node.style
        : (node.style == null ? inherited : inherited.merge(node.style));
    if (node.text != null && node.text!.isNotEmpty) {
      leaves.add(TextSpan(text: node.text, style: merged));
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      walk(child, merged);
    }
  }

  walk(span, null);
  return leaves;
}

/// The leaf of the pumped widget tree whose text contains [needle].
TextSpan _widgetLeafContaining(WidgetTester tester, String needle) {
  final List<InlineSpan?> roots = <InlineSpan?>[
    for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
      find.byType(FastMarkdownText),
    ))
      w.textSpan,
    for (final RichText w in tester.widgetList<RichText>(
      find.byWidgetPredicate((Widget w) => w is RichText),
    ))
      w.text,
  ];
  for (final InlineSpan? root in roots) {
    for (final TextSpan leaf in _leafTextSpans(root)) {
      if ((leaf.text ?? '').contains(needle)) {
        return leaf;
      }
    }
  }
  fail('No text leaf containing "$needle" found.');
}

/// The leaf of the streaming canvas's text runs whose text contains [needle].
TextSpan _canvasLeafContaining(
  RenderMarkdownStreamingCanvas canvas,
  String needle,
) {
  for (final run in canvas.debugTextRuns) {
    for (final TextSpan leaf in _leafTextSpans(run.span)) {
      if ((leaf.text ?? '').contains(needle)) {
        return leaf;
      }
    }
  }
  fail('No canvas text leaf containing "$needle" found.');
}

/// The families of the `font-family` declaration in the CSS rule whose
/// selector is exactly [selector].
List<String> _cssFontFamilies(String css, String selector) {
  final List<String> lines = css.split('\n');
  final int open = lines.indexOf('$selector {');
  expect(open, isNot(-1), reason: 'no "$selector" rule in the stylesheet');
  for (int i = open + 1; i < lines.length && lines[i] != '}'; i++) {
    final String line = lines[i].trim();
    const String prefix = 'font-family: ';
    if (line.startsWith(prefix) && line.endsWith(';')) {
      return <String>[
        for (final String part
            in line.substring(prefix.length, line.length - 1).split(','))
          part.trim().replaceAll('"', ''),
      ];
    }
  }
  fail('The "$selector" rule declares no font-family.');
}

void _expectCodeChain(List<String>? chain, String site) {
  expect(chain, isNotNull, reason: '$site has no fallback chain');
  expect(chain, isNot(contains('Courier New')), reason: site);
  expect(chain!.last, 'monospace', reason: site);
}

void main() {
  const String document =
      'Text with `spancode` inline.\n\n```\nblockcode\n```\n';

  group('the code font fallback chain', () {
    test(
      'defaultCodeFontFallback lists the code faces and ends in monospace',
      () {
        expect(MarkdownThemeData.defaultCodeFontFallback, const <String>[
          'SF Mono',
          'Menlo',
          'Consolas',
          'Roboto Mono',
          'monospace',
        ]);
      },
    );

    testWidgets('a code span and a fenced code block in the view use it', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: MarkdownView(document))),
      );
      await tester.pump();

      final TextStyle? span = _widgetLeafContaining(tester, 'spancode').style;
      _expectCodeChain(span?.fontFamilyFallback, 'code span');
      expect(
        span?.fontFamilyFallback,
        MarkdownThemeData.defaultCodeFontFallback,
      );

      final TextStyle? block = _widgetLeafContaining(tester, 'blockcode').style;
      _expectCodeChain(block?.fontFamilyFallback, 'fenced code block');
      expect(
        block?.fontFamilyFallback,
        MarkdownThemeData.defaultCodeFontFallback,
      );
    });

    testWidgets(
      'the streaming canvas draws code spans and code blocks with it',
      (WidgetTester tester) async {
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append(document);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );

        final TextStyle? span = _canvasLeafContaining(canvas, 'spancode').style;
        _expectCodeChain(span?.fontFamilyFallback, 'canvas code span');
        expect(
          span?.fontFamilyFallback,
          MarkdownThemeData.defaultCodeFontFallback,
        );

        final TextStyle? block = _canvasLeafContaining(
          canvas,
          'blockcode',
        ).style;
        _expectCodeChain(block?.fontFamilyFallback, 'canvas code block');
        expect(
          block?.fontFamilyFallback,
          MarkdownThemeData.defaultCodeFontFallback,
        );
      },
    );

    test('toCss writes it as the code font-family', () {
      final List<String> families = _cssFontFamilies(
        const MarkdownThemeData.light().toCss(),
        'code, tt, samp',
      );
      _expectCodeChain(families, 'toCss code rule');
      expect(
        families.sublist(
          families.length - MarkdownThemeData.defaultCodeFontFallback.length,
        ),
        MarkdownThemeData.defaultCodeFontFallback,
      );
    });
  });
}
