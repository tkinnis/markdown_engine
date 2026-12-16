import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

const MarkdownThemeData _theme = MarkdownThemeData.light(fontSize: 16.0);

typedef _RecordedImageRequest = ({
  String alt,
  String? linkDestination,
  TextStyle? textStyle,
});

Future<Map<String, _RecordedImageRequest>> _pumpAndRecord(
  WidgetTester tester,
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
}) async {
  final Map<String, _RecordedImageRequest> recorded =
      <String, _RecordedImageRequest>{};
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView(
          source,
          options: options,
          theme: _theme,
          selectable: false,
          delegates: MarkdownBuilderDelegates(
            imageRequestBuilder:
                (BuildContext context, MarkdownImageRequest request) {
                  recorded[request.node.alt] = (
                    alt: request.node.alt,
                    linkDestination: request.linkDestination,
                    textStyle: request.textStyle,
                  );
                  return Text(request.node.alt, style: request.textStyle);
                },
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return recorded;
}

void main() {
  group('MarkdownImageRequest.textStyle on every image path', () {
    test('defaults textStyle to null when constructed outside text', () {
      const MarkdownImageRequest request = MarkdownImageRequest(
        node: ImageNode(destination: 'a.png', alt: 'direct'),
        destination: 'a.png',
      );
      expect(request.textStyle, isNull);
    });

    testWidgets(
      'passes heading style to images inside Markdown and HTML headings',
      (WidgetTester tester) async {
        // Mutation: pass null for textStyle in _buildInlineImage's unlinked
        // branch.
        final Map<String, _RecordedImageRequest> mdRecorded =
            await _pumpAndRecord(tester, '# Heading ![h1](a.png)');
        final _RecordedImageRequest h1 = mdRecorded['h1']!;
        expect(h1.linkDestination, isNull);
        expect(h1.textStyle, isNotNull);
        expect(h1.textStyle!.fontSize, equals(_theme.headingFontSize(1)));
        expect(h1.textStyle!.fontWeight, equals(_theme.headingFontWeight));
        expect(find.text('h1'), findsOneWidget);

        final Map<String, _RecordedImageRequest> htmlRecorded =
            await _pumpAndRecord(
              tester,
              '<h1>Text <img src="a.png" alt="h1html"></h1>',
              options: const MarkdownOptions.github(),
            );
        final _RecordedImageRequest h1Html = htmlRecorded['h1html']!;
        expect(h1Html.linkDestination, isNull);
        expect(h1Html.textStyle, isNotNull);
        expect(h1Html.textStyle!.fontSize, equals(_theme.headingFontSize(1)));
        expect(h1Html.textStyle!.fontWeight, equals(_theme.headingFontWeight));
        expect(find.text('h1html'), findsOneWidget);
      },
    );

    testWidgets('passes link style to an image mixed with text inside a link', (
      WidgetTester tester,
    ) async {
      // Mutation: pass null for textStyle in _buildLinkedImageWidget or
      // _requestLinkedImage.
      final Map<String, _RecordedImageRequest> recorded = await _pumpAndRecord(
        tester,
        '[See ![inlink](a.png)](https://example.org)',
      );
      final _RecordedImageRequest inLink = recorded['inlink']!;
      expect(inLink.linkDestination, equals('https://example.org'));
      expect(inLink.textStyle, isNotNull);
      expect(inLink.textStyle!.color, equals(_theme.effectiveLinkColor));
      expect(inLink.textStyle!.fontSize, equals(16.0));
      expect(find.text('inlink'), findsOneWidget);
    });

    testWidgets('passes link style to a linked image alone in a paragraph', (
      WidgetTester tester,
    ) async {
      // Mutation: pass null for textStyle in _buildLinkedImageWidget or
      // _requestLinkedImage.
      final Map<String, _RecordedImageRequest> recorded = await _pumpAndRecord(
        tester,
        '[![lone-link](a.png)](https://example.org)',
      );
      final _RecordedImageRequest loneLink = recorded['lone-link']!;
      expect(loneLink.linkDestination, equals('https://example.org'));
      expect(loneLink.textStyle, isNotNull);
      expect(loneLink.textStyle!.color, equals(_theme.effectiveLinkColor));
      expect(loneLink.textStyle!.fontSize, equals(16.0));
      expect(find.text('lone-link'), findsOneWidget);
    });

    testWidgets(
      'passes scaled link style to a linked image inside superscript',
      (WidgetTester tester) async {
        // Mutation: pass null for textStyle in _buildInlineImage's nested
        // linked branch or _requestLinkedImage.
        final Map<String, _RecordedImageRequest> recorded =
            await _pumpAndRecord(
              tester,
              '[x <sup>![sup-link](a.png)</sup>](https://example.org)',
              options: const MarkdownOptions(),
            );
        final _RecordedImageRequest supLink = recorded['sup-link']!;
        expect(supLink.linkDestination, equals('https://example.org'));
        expect(supLink.textStyle, isNotNull);
        expect(supLink.textStyle!.color, equals(_theme.effectiveLinkColor));
        expect(
          supLink.textStyle!.fontSize,
          closeTo(16.0 * _theme.chromeMetrics.scriptFontScale, 1e-6),
        );
        expect(find.text('sup-link'), findsOneWidget);
      },
    );

    testWidgets('passes body style to a standalone image paragraph', (
      WidgetTester tester,
    ) async {
      // Mutation: pass null for textStyle at the standalone ImageNode branch
      // in _buildParagraph.
      final Map<String, _RecordedImageRequest> recorded = await _pumpAndRecord(
        tester,
        '![alone](a.png)',
      );
      final _RecordedImageRequest alone = recorded['alone']!;
      expect(alone.linkDestination, isNull);
      expect(alone.textStyle, isNotNull);
      expect(alone.textStyle!.fontSize, equals(16.0));
      expect(alone.textStyle!.color, equals(_theme.foreground));
      expect(find.text('alone'), findsOneWidget);
    });

    testWidgets(
      'passes container style to standalone images in block quotes and footnotes',
      (WidgetTester tester) async {
        // Mutation: pass null for textStyle at the standalone ImageNode branch
        // in _buildParagraph.
        final Map<String, _RecordedImageRequest> quoteRecorded =
            await _pumpAndRecord(tester, '> ![quoted](a.png)');
        final _RecordedImageRequest quoted = quoteRecorded['quoted']!;
        expect(quoted.linkDestination, isNull);
        expect(quoted.textStyle, isNotNull);
        expect(
          quoted.textStyle!.color,
          equals(_theme.effectiveBlockquoteForeground),
        );
        expect(quoted.textStyle!.color, equals(_theme.muted));
        expect(quoted.textStyle!.fontSize, equals(16.0));
        expect(find.text('quoted'), findsOneWidget);

        final Map<String, _RecordedImageRequest> footnoteRecorded =
            await _pumpAndRecord(tester, 'Ref[^1]\n\n[^1]: ![note-img](a.png)');
        final _RecordedImageRequest noteImg = footnoteRecorded['note-img']!;
        expect(noteImg.linkDestination, isNull);
        expect(noteImg.textStyle, isNotNull);
        expect(
          noteImg.textStyle!.fontSize,
          closeTo(16.0 * _theme.blockMetrics.footnoteFontScale, 1e-6),
        );
        expect(
          noteImg.textStyle!.color,
          equals(_theme.effectiveFootnoteForeground),
        );
        expect(find.text('note-img'), findsOneWidget);
      },
    );

    testWidgets('passes body style to a standalone picture paragraph', (
      WidgetTester tester,
    ) async {
      // Mutation: pass null for textStyle at the standalone PictureInlineNode
      // branch in _buildParagraph.
      final Map<String, _RecordedImageRequest> recorded = await _pumpAndRecord(
        tester,
        '<picture><source media="(prefers-color-scheme: dark)" srcset="dark.png"><img src="light.png" alt="pic"></picture>',
        options: const MarkdownOptions.github(),
      );
      final _RecordedImageRequest pic = recorded['pic']!;
      expect(pic.linkDestination, isNull);
      expect(pic.textStyle, isNotNull);
      expect(pic.textStyle!.fontSize, equals(16.0));
      expect(pic.textStyle!.color, equals(_theme.foreground));
      expect(find.text('pic'), findsOneWidget);
    });
  });
}
